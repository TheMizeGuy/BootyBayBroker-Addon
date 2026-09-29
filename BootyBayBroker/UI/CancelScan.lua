-- UI/CancelScan.lua — the cancel-scan dock section: the player's own listings that
-- a sweep has judged, ranked by what is at risk, cancelled one confirmation at a
-- time.
--
-- SEVEN RULES DECIDE EVERY SHAPE IN THIS FILE.
--
-- 1. THE EXCEPTION SECTION 4.2 GRANTS, STATED AS A LAYOUT. Every row of this queue
--    is its OWN validated cancel task — a plan's, or with no plan task in scope the
--    lane's own `local:cancel` over the player's listings and posting rules (owner
--    2026-09-25: the menus work on their own) — so each row may show the player's own
--    price and — on the two rows the model licenses — the live lowest competing
--    listing with its age and the undercut verdict. `ownUnitCopper` renders on EVERY
--    row: it is the player's own money, which CONTEXT §2 item 4 carves out by name.
--
-- 2. THE MARKET LOWEST IS BOUNDED BY THE MODEL, NOT BY THIS RENDERER.
--    `BBB:AHCancelQueue()` carries `lowestCopper` and `riskCopper` on exactly the
--    first `AH_LOWEST_VISIBLE_ROWS` rows and on no other. `riskCopper` is never
--    rendered anywhere at all, because `lowest = ownUnitCopper − riskCopper` — the
--    queue RANKS by margin at risk out of the lane's own private array without ever
--    showing it. So for every row outside the two licensed ones no pair of rendered
--    values reconstructs that row's `lowestCopper`.
--
-- 3. SELECTION IS SELECTION, NEVER A BATCH. The list's own selection chooses what
--    the queue works through next and orders nothing else; one confirmation cancels
--    one auction, and `[ Skip ]` records `task_skipped(player_skipped)` for one row.
--    No timer advances anything, and the cancel call sits inside the OnClick the
--    player generated.
--
-- 4. EVERY VALUE REGION IS CLEARED, NOT MERELY HIDDEN. A hidden FontString keeps the
--    last string it was given, and the fences here walk FRAMES rather than screens —
--    the action bar's context line included, which only HIDES what a context leaves
--    unset.
--
-- 5. TWO MOUNTS, ONE STATE. The surface registers as a shell SECTION and as a dock
--    SURFACE over one module-level selection, and only the VISIBLE mount arms — or is
--    painted at all: a hidden mount is marked dirty and repainted when it shows.
--
-- 6. NO BLIZZARD-OWNED FRAME IS TOUCHED. Every frame here is built under the
--    container this surface was handed.
--
-- 7. ONE MEASURED STACK, ONE ACTION BAR (spec 2026-09-22 sections 2.1, 2.4, 3.5).
--    The head row, the list (the stack's one fill), the armed row's detail line and
--    the action bar are the children of one `UI.Stack`: nothing sits on a
--    hand-typed offset, so no state sentence draws over the list and no press over
--    the prices. The bar carries the primary press, the scan press, Skip, the
--    cost of cancelling, and the outcome the lane observed — a cancel the player
--    made settles "Done" rather than turning "Not confirmed" ten seconds later.
--
-- LOAD POSITION. Inside the UI block — after `UI\Window.lua`, whose section and dock
-- registries it registers into, and BEFORE `Locales\enUS.lua`.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local label = BBB.LocaleLabel

local SECTION_ID = "cancel"

-- ── Named quantities ────────────────────────────────────────────────────────

-- The list's floor where the section's height is not known yet: the header and six
-- rows. With a height it takes whatever the stack leaves it.
UI.CANCEL_SCAN_LIST_HEIGHT = 142

-- The foot of the stack under the list: the armed row's detail line, the action
-- bar's two rows and the gaps above each (8 + 20 + 4 + 48).
UI.CANCEL_SCAN_CONFIRM_HEIGHT = 80

-- The detail line's own height.
UI.CANCEL_SCAN_DETAIL_HEIGHT = 20

-- The dock's companion content width (spec 2026-09-22 section 2.8), for a compact
-- mount where the dock has not published its own `UI.DOCK_COMPACT_CONTENT_WIDTH`.
UI.CANCEL_SCAN_COMPACT_WIDTH = 356

-- What a standing difference adds to the action bar: the diff panel's head and one
-- field row. A cancel stop draws its reason under the head; the row is budgeted so a
-- stop that names a field still keeps the bar inside the compact need.
UI.CANCEL_SCAN_DIFF_RESERVE = 40

-- The six columns, in the order the wireframe fixes them.
UI.CANCEL_SCAN_COLUMNS = {
    "item", "qty", "yourPrice", "lowest", "timeLeft", "verdict",
}

-- Every section state this surface can be in. CLOSED, because an unenumerated
-- `reason` string is how invariant 9's fail-visible rule becomes a blank panel.
--
-- NO STATE WAITS FOR A PLAN (owner 2026-09-25, "Work on there own and on the
-- website"). With no cancel task in scope the section scans the player's own
-- listings under their own posting rules (AHCancel.lua's `local:cancel`), so the old
-- `no_plan` state — whose sentence sent the player to the website — is gone:
-- `unscanned` says what to press, `no_listings` that there is nothing listed to
-- check, and `wrong_scope` is said only where a plan's tasks belong elsewhere AND
-- nothing of this character's is listed.
UI.CANCEL_SCAN_STATES = {
    "ah_closed", "no_listings", "wrong_scope", "adapter_disabled", "adapter_unsupported",
    "in_combat", "reading", "scanning", "partial_scan", "budget_spent", "throttled",
    "ready", "unscanned", "empty", "rescan",
}

-- ── Client and shell reads, each feature-detected and pcall'd ───────────────

local function call(object, method, a, b, c, d, e)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, a, b, c, d, e)
    if not ok then return false end
    if value == nil then return true end
    return value
end

local function ask(name, a, b, c)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value, second, third = pcall(fn, BBB, a, b, c)
    if not ok then return nil end
    return value, second, third
end

local function themeRow(token, fallback)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.row) ~= "function" then return fallback end
    local ok, value = pcall(t.row, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

local function themeSpace(token, fallback)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.space) ~= "function" then return fallback end
    local ok, value = pcall(t.space, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

-- ── The sentences, one home each ────────────────────────────────────────────

local TEXT = {}

function TEXT.title()
    return label("AUC_CANCEL_TITLE", "Cancel scan")
end

function TEXT.empty()
    return label("AUC_CANCEL_NOTHING", "nothing of yours is undercut on this list.")
end

function TEXT.noListings()
    return label("AUC_CANCEL_NO_LISTINGS",
        "you have nothing listed here — post from your bags on the Auctioning tab, then"
        .. " scan.")
end

function TEXT.unscanned()
    return label("AUC_CANCEL_UNSCANNED",
        "press Scan my auctions to check your listings against the market.")
end

function TEXT.reading()
    return label("AUC_STATE_READING", "reading your auctions.")
end

function TEXT.wrongScope()
    return label("AUC_CANCEL_WRONG_SCOPE",
        "these cancel tasks belong to another character or realm.")
end

-- No direction: the list is ABOVE the bar in every mount, never to its left.
function TEXT.pick()
    return label("AUC_CANCEL_PICK", "pick a listing to cancel it.")
end

function TEXT.scanning()
    return label("AUC_CANCEL_SCANNING", "checking the market.")
end

-- What a settled cancel did, in the player's terms: the auction house mails a
-- cancelled item back on every client this addon runs on.
function TEXT.done()
    return label("AUC_CANCEL_DONE",
        "cancelled — the item comes back to you in the mail.")
end

-- The captions this surface's own buttons carry. Both spellings are needed and
-- neither is redundant: the widget's `Refresh` resolves the (key, fallback) pair at
-- call time, and the resolver here is the shape `test_locales.lua`'s scanner reads.
-- `RESCAN` and `SKIP` are NOT here: their words already live in the shared widget
-- catalog (`UI.ButtonCaption`), and minting a second spelling for one press is a
-- second thing a translator has to keep in step.
local CAPTION = {
    START = function() return label("AUC_CANCEL_START", "Scan my auctions") end,
    STOP = function() return label("AUC_CANCEL_STOP", "Stop") end,
}

--- The caption a button on this surface carries, or nil for an id this build does
--- not ship.
function UI.CancelScanCaption(id)
    local entry = type(id) == "string" and CAPTION[id] or nil
    if not entry then return nil end
    return entry()
end

-- The two column heads this surface mints. Everything else reads out of the SHARED
-- catalog, because one Qty column reads "Qty" in every section in every language.
local COLUMN_TEXT = {
    item = function() return UI.ColumnLabel("ITEM") end,
    qty = function() return UI.ColumnLabel("QTY") end,
    timeLeft = function() return UI.ColumnLabel("TIME_LEFT") end,
    verdict = function() return UI.ColumnLabel("REASON") end,
    yourPrice = function() return label("AUC_COL_YOUR_PRICE", "Your price") end,
    lowest = function() return label("AUC_COL_LOWEST", "Lowest") end,
}

--- The header a column carries, or nil for a token this build does not ship.
function UI.CancelScanColumnLabel(token)
    local entry = type(token) == "string" and COLUMN_TEXT[token] or nil
    if not entry then return nil end
    return entry()
end

-- The verdict column's words: the lane's verdict as one short word under its glyph.
-- The lane's own sentences ("undercut by less than your threshold") are whole
-- clauses, and a 110-px cell that cut one short would say half of a reason. The two
-- words pane 1 of the auctioning section already shows for the same two verdicts are
-- the same keys here, so one listing reads the same in both sections.
local VERDICT_WORD = {
    propose = function() return label("AUC_OWNED_UNDERCUT", "undercut") end,
    expiring = function() return label("AUC_OWNED_EXPIRING", "expiring") end,
    top_listed = function() return label("AUC_OWNED_LOWEST", "lowest") end,
    within_threshold = function() return label("AUC_VERDICT_CLOSE", "within threshold") end,
    above_min = function() return label("AUC_VERDICT_AT_FLOOR", "at your floor") end,
    not_expiring = function() return label("AUC_VERDICT_NOT_EXPIRING", "not expiring") end,
    unavailable = function() return label("AUC_VERDICT_UNCHECKED", "not checked") end,
    skipped = function() return label("AUC_CANCEL_SKIPPED", "left alone") end,
}

local VERDICT_BADGE = {
    propose = { "warn", "AUC_OWNED_UNDERCUT", "undercut" },
    expiring = { "warn", "AUC_OWNED_EXPIRING", "expiring" },
    top_listed = { "ok", "AUC_OWNED_LOWEST", "lowest" },
    within_threshold = { "muted", "AUC_VERDICT_CLOSE", "within threshold" },
    above_min = { "muted", "AUC_VERDICT_AT_FLOOR", "at your floor" },
    not_expiring = { "muted", "AUC_VERDICT_NOT_EXPIRING", "not expiring" },
    -- MUTED, as pane 1 of the Auctioning section draws the same word: a listing the
    -- sweep could not check is a gap in the reading, not a fault the player caused.
    unavailable = { "muted", "AUC_VERDICT_UNCHECKED", "not checked" },
    skipped = { "muted", "AUC_CANCEL_SKIPPED", "left alone" },
}

--- The word a verdict (or `skipped`) renders as in the verdict column, or nil.
function UI.CancelScanVerdictWord(verdict)
    local entry = type(verdict) == "string" and VERDICT_WORD[verdict] or nil
    if not entry then return nil end
    return entry()
end

-- The verdict column's token for one queue row. A proposal the `expiring` rule made
-- reads "expiring", the word pane 1 gives the same listing; "undercut" there would say
-- the market moved when the listing is only running out of time.
local function verdictToken(model)
    if model.verdict == "propose" and model.ruleKind == "expiring" then return "expiring" end
    return model.verdict
end

-- Where this client's Long band ends (`OwnedAuctions.lua` AuctionLongBandEdgeHours):
-- 8 h on Classic Era, 12 h everywhere else. Looked up at call time.
local function longBandEdgeHours()
    local ask = BBB.AuctionLongBandEdgeHours
    if type(ask) ~= "function" then return 12 end
    local ok, hours = pcall(ask)
    return (ok and tonumber(hours)) or 12
end

-- The time-left words pane 1 of the Auctioning section renders, the same keys.
local TIME_LEFT_TEXT = {
    function() return label("AUC_TIME_SHORT", "under 30 min") end,
    function() return label("AUC_TIME_MEDIUM", "30 min – 2 h") end,
    function()
        return BBB.FormatLabel("AUC_TIME_LONG", "2 – %d h", longBandEdgeHours())
    end,
    function()
        return BBB.FormatLabel("AUC_TIME_VERY_LONG", "over %d h", longBandEdgeHours())
    end,
}

local function scannedText(done, total)
    return BBB.FormatLabel("AUC_STATUS_SCANNED", "scanned %d of %d", done, total)
end

local function budgetText(remaining)
    if remaining == 1 then
        return BBB.FormatLabel("AUC_STATUS_BUDGET_LEFT_ONE", "%d search left", remaining)
    end
    return BBB.FormatLabel("AUC_STATUS_BUDGET_LEFT", "%d searches left", remaining)
end

local function selectedText(count)
    return BBB.FormatLabel("AUC_CANCEL_SELECTED", "%d to cancel", count)
end

-- How old the licensed lowest is, in the words every age on the auctioning surfaces
-- takes: the same three keys and the same breaks as UI/Auctioning.lua's `ageWords`,
-- so "0 s ago" here and on the row beside it in pane 2 are one spelling, not two
-- ("read 0s ago" against "0 s ago"). The verb stays, so the age still reads as the
-- lowest's reading rather than as the cost notice's beside it.
local function ageWords(seconds)
    local n = math.floor(tonumber(seconds) or 0)
    if n < 0 then n = 0 end
    if n < 60 then return BBB.FormatLabel("AUC_AGE_SECONDS", "%d s ago", n) end
    if n < 3600 then
        return BBB.FormatLabel("AUC_AGE_MINUTES", "%d min ago", math.floor(n / 60))
    end
    return BBB.FormatLabel("AUC_AGE_HOURS", "%d h ago", math.floor(n / 3600))
end

local function lowestAgeText(seconds)
    return BBB.FormatLabel("AUC_CANCEL_LOWEST_AGE", "read %s", ageWords(seconds))
end

local function metaText(first, second)
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", first, second)
end

-- The FRAME clock, feature-detected in the order `AHCoordinator.lua` uses it, and nil
-- where the client publishes neither. It is the clock the lane stamps `lowestAt` with,
-- and the two must be the same one: `BBB:ServerNow()` is a wall epoch and
-- `GetTime()` is seconds since the client started, so a difference taken across them
-- is not an age — it is the number of seconds since 1970 minus a session's uptime,
-- which renders as "lowest read 29142721m ago".
local function frameNow()
    local precise = _G.GetTimePreciseSec
    if type(precise) == "function" then
        local ok, value = pcall(precise)
        if ok and type(value) == "number" then return value end
    end
    local get = _G.GetTime
    if type(get) == "function" then
        local ok, value = pcall(get)
        if ok and type(value) == "number" then return value end
    end
    return nil
end

-- THE SECOND CLOCK, AND THE ORDER IS THE OPPOSITE ONE ON PURPOSE. `frameNow` above
-- is matched to the LANE's stamp (`AHCancel.lua`'s own `frameClock`, precise first),
-- because everything it feeds is a difference taken inside one series. This one
-- CROSSES A FILE BOUNDARY: `UI/Widgets.lua`'s freshness belt reads `GetTime` and
-- nothing else, so an instant handed to it as `ctx.asOf` has to be on that series or
-- the subtraction compares two epochs — which on a client publishing both would arm
-- the cancel press stale for the whole session. `UI/Shopping.lua` states the same
-- rule at length over its own `frameNow`; the precise clock stays here only as the
-- fallback for a client that publishes no `GetTime` at all, where the widget's own
-- reading is nil too and nothing compares these numbers.
local function beltNow()
    local get = _G.GetTime
    if type(get) == "function" then
        local ok, value = pcall(get)
        if ok and type(value) == "number" then return value end
    end
    local precise = _G.GetTimePreciseSec
    if type(precise) == "function" then
        local ok, value = pcall(precise)
        if ok and type(value) == "number" then return value end
    end
    return nil
end

-- ── The blank resolver ──────────────────────────────────────────────────────

local BLANK = function() return "" end

local function clearLabel(region)
    if type(region) ~= "table" or type(region.SetResolver) ~= "function" then
        return false
    end
    return region:SetResolver(BLANK) and true or false
end

local function setResolver(region, fn)
    if type(region) ~= "table" or type(region.SetResolver) ~= "function" then
        return false
    end
    return region:SetResolver(fn) and true or false
end

local function clearMoney(region)
    if type(region) ~= "table" or type(region.SetCopper) ~= "function" then
        return false
    end
    region:SetCopper(nil)
    return true
end

-- ── Module state ────────────────────────────────────────────────────────────
--
-- One selection for the whole session, shared by both mounts (rule 5), plus the
-- rows the player has skipped on this visit. Nothing here is written to
-- SavedVariables: a sweep is a reading of one visit.
local selected = nil
local skipped = {}
local views = {}

-- The one cancel a press is waiting on the game for, with the lane's last outcome
-- as it stood when the press was made: the lane publishes no "observing" flag, so a
-- NEW outcome is how the paint knows the window closed on this attempt. And the
-- unknown the press's own deadline settled before the lane's window closed.
local cancelWatch = nil
local cancelReconcile = nil

-- THE VISIT, LATCHED HERE AND NOWHERE ELSE, for the reason UI/Auctioning.lua states
-- in full: `BBB:AHVisitOpen()` falls through to Blizzard's own frame, which is
-- constructed before the player has visited anything, and the coordinator's
-- `auctionHouseOpen` never turns FALSE on the clients where `Scanner.lua` owns
-- `AUCTION_HOUSE_CLOSED` through the Collectors fan-out (ES-SHOP-13 F-1). So this
-- file takes both edges on its own frame.
local visitOpen = false

-- The item ids the list shows right now, refilled in place (A8-19).
local displayedItems = {}

-- Registers the data events while a visit is open and a mount exists, and drops them
-- otherwise (defined with the listener, at the foot of the file).
local syncDataEvents = nil

-- The two states that RENDER THE QUEUE'S ROWS. In every other state the section
-- carries no row at all — a list that kept the last visit's rows would leave their
-- money on the tree behind a hidden state view, and the fences here read a hidden
-- region exactly as they read a visible one.
local ROW_BEARING_STATES = { ready = true, partial_scan = true }

-- ── The plan's cancel tasks, memoized per PLAN ──────────────────────────────

local taskCache = nil
local scopedCache = nil
local planSequenceSeen = nil

local function invalidateTasks()
    taskCache, scopedCache = nil, nil
end

-- Whether this character may work this task at all. FAIL CLOSED on a scope
-- vocabulary this build does not know.
--
-- The scope is read by Bridge's `MatchesWorkflowScope`, the predicate the choke's
-- gate 4 asks before AHCancel sweeps anything, so the section presents exactly the
-- rows it will sweep: a realm-faction key in its three readings (the market key
-- `<Realm>-<Faction>` the site's scope set is built from, the data key, and the
-- site's DISPLAY spelling of a realm whose name carries a space, as the WoW Forever
-- beta's `Classic Beta PvP 2` does), a character key, a game version.
local function inScope(task)
    if type(task) ~= "table" or task.kind ~= "cancel_scan" then return false end
    if ask("MatchesWorkflowScope", task.scopeKind, task.scopeValue,
        task.scopeGameVersion) ~= true then
        return false
    end
    if task.assignedCharacter ~= nil then
        local name = ask("GetPlayerName")
        if type(name) ~= "string" or name ~= task.assignedCharacter then return false end
    end
    return true
end

local function notePlanSequence()
    local state = ask("WorkflowPlanState")
    local sequence = type(state) == "table" and state.planSequence or nil
    if sequence == planSequenceSeen then return false end
    planSequenceSeen = sequence
    invalidateTasks()
    return true
end

local function cancelTasks()
    if taskCache ~= nil then return taskCache, scopedCache end
    local all, scoped = {}, {}
    local tasks = ask("WorkflowTasks")
    if type(tasks) == "table" then
        for _, task in ipairs(tasks) do
            if type(task) == "table" and task.kind == "cancel_scan" then
                all[#all + 1] = task
                if inScope(task) then scoped[#scoped + 1] = task end
            end
        end
        table.sort(scoped, function(a, b)
            if a.displayOrder ~= b.displayOrder then
                return (a.displayOrder or 0) < (b.displayOrder or 0)
            end
            return tostring(a.taskUid) < tostring(b.taskUid)
        end)
    end
    taskCache, scopedCache = all, scoped
    return all, scoped
end

--- The cancel-scan tasks this character may work, in the plan's own display order.
function BBB:CancelScanTasks()
    local _, scoped = cancelTasks()
    local out = {}
    for index, task in ipairs(scoped) do out[index] = task end
    return out
end

-- The task the surface works: the sweep's own if one is running, else the first
-- task in scope. One task at a time by construction — the wire bounds a plan at
-- four cancel-scan tasks and a sweep holds the one query slot.
local function currentTaskUid()
    local state = ask("AHCancelScanState")
    if type(state) == "table" and type(state.taskUid) == "string" then
        return state.taskUid
    end
    local tasks = BBB:CancelScanTasks()
    local first = tasks[1]
    if first then return first.taskUid end
    -- No plan task in scope: the lane's own, over the player's own listings.
    return type(BBB.AH_CANCEL_LOCAL_UID) == "string" and BBB.AH_CANCEL_LOCAL_UID or nil
end

-- How many of the player's own listings the owned read holds (a sold row is money in
-- the mail, not a listing), or nil where the read has not answered.
local function listedCount()
    local snapshot = ask("AHOwnedSnapshot")
    if type(snapshot) ~= "table" or type(snapshot.rows) ~= "table" then return nil end
    local count = 0
    for _, row in ipairs(snapshot.rows) do
        if row.saleStatus ~= 1 then count = count + 1 end
    end
    return count
end

--- The uid the section is working, for the harness and `/bbb verify`.
function BBB:CancelScanTaskUid() return currentTaskUid() end

-- ── The lane reads ──────────────────────────────────────────────────────────

local function laneState()
    local state = ask("AHCancelScanState")
    if type(state) ~= "table" then
        return { enabled = false, running = false, total = 0, scanned = 0 }
    end
    return state
end

local function queueRows()
    local rows = ask("AHCancelQueue")
    if type(rows) ~= "table" then return {} end
    return rows
end

-- ── The section state ladder ────────────────────────────────────────────────

--- Which of the closed set the section is in right now.
function BBB:CancelScanState()
    if not visitOpen then return "ah_closed" end
    -- The pacer only speaks for a section with work: the query gate is shut behind
    -- this tab's own owned read on activation, and a section with nothing to scan
    -- that asked it said "throttling" instead of its own sentence. A section with no
    -- work asks the readiness ladder without the pacer, so it arms no wait either.
    local all, scoped = cancelTasks()
    local lane = laneState()
    -- WORK is a sweep in flight: a section that has not asked for one speaks for
    -- itself rather than for the shut gate behind somebody else's query.
    local idle = lane.running ~= true
    local ready, reason = ask("AHReady", "cancel", idle)
    if ready ~= true then
        if reason == "adapter_disabled" then return "adapter_disabled" end
        if reason == "unsupported_client" or reason == "generation_unknown" then
            return "adapter_unsupported"
        end
        if reason == "combat" then return "in_combat" end
        if reason == "ah_closed" then return "ah_closed" end
    end

    if ready ~= true and reason == "throttled" then return "throttled" end

    local state = lane
    if state.running == true then return "scanning" end
    -- With no plan task in scope the section works the player's own listings: it
    -- reads them first, and with nothing listed there is nothing to scan.
    if #scoped == 0 and state.taskUid == nil then
        local listed = listedCount()
        if listed == nil then return "reading" end
        if listed == 0 then return #all > 0 and "wrong_scope" or "no_listings" end
    end
    local why = state.reason
    if why == "owned_stale" or why == "visit_query" then return "reading" end
    if why == "budget_spent" then return "budget_spent" end
    if why == "throttled" then return "throttled" end
    if why == "adapter_disabled" then return "adapter_disabled" end
    if why == "adapter_unsupported" then return "adapter_unsupported" end

    local rows = queueRows()
    -- A cancel ABANDONS the queue (every later owner index moved), so an empty
    -- queue after one is not "nothing is undercut": it is a sweep that has to run
    -- again for the rest, and the lane says exactly that.
    if #rows == 0 and why == "rescan_required" then return "rescan" end
    -- A sweep that YIELDED its search to another (a purchase, a post, the player's
    -- own focus) before it checked anything: the press is what to do, not a claim
    -- that nothing is undercut. With rows checked it is a partial scan like any other.
    if #rows == 0 and ask("AHSearchPreempted", why) == true then return "unscanned" end
    -- No sweep behind an empty list yet: the press is what to do, not a claim that
    -- nothing is undercut.
    if #rows == 0 and (tonumber(state.total) or 0) == 0
        and (why == nil or why == "house_closed" or why == "stopped") then
        return "unscanned"
    end
    if #rows == 0 then return "empty" end
    local scanned = tonumber(state.scanned) or 0
    local total = tonumber(state.total) or 0
    if total > 0 and scanned < total then return "partial_scan" end
    return "ready"
end

--- A read-only view of the section, for the harness, `/bbb verify` and ES-AUC-13.
function BBB:CancelScanStatus()
    local state = laneState()
    local all, scoped = cancelTasks()
    local rows = queueRows()
    local _, ceiling, remaining = ask("WorkflowSearchBudget")
    return {
        state = BBB:CancelScanState(),
        taskUid = currentTaskUid(),
        selection = selected,
        generation = ask("AHPostGeneration"),
        tasks = #all,
        scoped = #scoped,
        scanned = tonumber(state.scanned) or 0,
        total = tonumber(state.total) or 0,
        searched = tonumber(state.searched) or 0,
        proposed = tonumber(state.proposed) or 0,
        rows = #rows,
        waiting = math.max(0, (tonumber(state.total) or 0) - (tonumber(state.scanned) or 0)),
        reason = state.reason,
        searchBudget = remaining,
        searchCeiling = ceiling,
        views = #views,
    }
end

-- ── The refresh economy (spec 2026-09-22 D11, A8-19) ────────────────────────
--
-- The same shape UI/Auctioning.lua states in full: an event asks for ONE repaint on
-- the next frame, a hidden mount is marked dirty rather than painted, and an item's
-- data arriving repaints only for an item on screen.
local refreshArmed = false

local function refreshNow()
    refreshArmed = false
    return BBB:CancelScanRefresh()
end

local function scheduleRefresh()
    if refreshArmed then return true end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
        refreshNow()
        return true
    end
    if not pcall(timer.After, 0, refreshNow) then
        refreshNow()
        return true
    end
    refreshArmed = true
    return true
end

-- ── The presses ─────────────────────────────────────────────────────────────

--- The selected row's owned-list index, or nil.
function BBB:CancelScanSelection() return selected end

-- The cancel press a new selection stands down: an ended press stops describing a
-- listing the player has left, and one armed for the old listing stops holding the
-- task. Never one in flight.
local function standDownPresses()
    for _, view in ipairs(views) do
        local press = type(view.bar) == "table" and view.bar.cancel or nil
        local phase = call(press, "Phase")
        if phase ~= "pending" and phase ~= "blizzard_confirm" and phase ~= "idle" then
            call(press, "Disarm")
        end
    end
end

local function selectRow(index, fromList)
    local at = tonumber(index)
    if index ~= nil and at == nil then return false end
    if at ~= selected then standDownPresses() end
    selected = at
    for _, view in ipairs(views) do view.mirror = not fromList end
    BBB:CancelScanRefresh()
    return true
end

--- Select a row. Selection is what the queue works through next and NOTHING else:
--- it batches no action, and one confirmation still cancels one auction. A selection
--- made outside the list (a slash arm, a Tasks jump) is drawn on it.
function BBB:CancelScanSelect(index)
    return selectRow(index, false)
end

-- The player's scan press. `Rescan` re-runs the sweep from the top. Answers whether
-- a sweep started, and on a refusal the lane's own word for why it did not.
--
-- A RESCAN IS THE RE-READ AN UNKNOWN WAITS FOR: it reads the owned list again, and a
-- listing that was cancelled is not on it. So the unknown latch a press set on this
-- task is released here and nowhere earlier.
function BBB:CancelScanRescan()
    local uid = currentTaskUid()
    if uid == nil then
        BBB:CancelScanRefresh()
        return false, "plan_stale"
    end
    -- A sweep already in flight is STOPPED first: the lane refuses a second start
    -- while one is running, and a rescan press that answered `in_flight` would be a
    -- button that does nothing.
    if laneState().running == true then ask("AHCancelScanStop", "stopped") end
    if type(UI.ClearUnknownLatch) == "function" then pcall(UI.ClearUnknownLatch, uid) end
    skipped = {}
    selected = nil
    standDownPresses()
    local started, reason = ask("AHCancelScanStart", uid)
    BBB:CancelScanRefresh()
    if started ~= true then return false, reason end
    return true, nil
end

--- The player's stop press.
function BBB:CancelScanStop()
    local stopped = ask("AHCancelScanStop", "stopped")
    BBB:CancelScanRefresh()
    return stopped == true
end

-- The plan stamps every receipt row needs, read the way AHPost.lua reads them: a
-- row minted without the resident plan's own sequence is a row the server cannot
-- place, and a uid whose revision this plan does not carry is not this plan's task.
local function planStamps(taskUid)
    local state = ask("WorkflowPlanState")
    if type(state) ~= "table" or state.planSequence == nil then return nil end
    local tasks = ask("WorkflowTasks")
    if type(tasks) ~= "table" then return nil end
    for _, task in ipairs(tasks) do
        if task.taskUid == taskUid then
            return {
                planSequence = state.planSequence,
                deviceRef = state.deviceRef,
                taskUid = taskUid,
                taskRevision = task.revision,
            }
        end
    end
    return nil
end

-- `[ Skip ]`: the player leaving one listing alone. It records
-- `task_skipped(player_skipped)` — the shipped vocabulary's own word for exactly
-- this fact — and cancels nothing. Answers whether the skip was recorded.
function BBB:CancelScanSkip(index)
    local at = tonumber(index or selected)
    if at == nil then return false end
    skipped[at] = true
    if selected == at then
        selected = nil
        standDownPresses()
    end
    local details = planStamps(currentTaskUid())
    local stored = false
    if details ~= nil and type(BBB.StoreWorkflowReceipt) == "function" then
        details.reasonCode = "player_skipped"
        local ok, wrote = pcall(BBB.StoreWorkflowReceipt, BBB, "task_skipped", details)
        stored = ok and wrote == true
    end
    BBB:CancelScanRefresh()
    return stored
end

--- Whether the player has left this listing alone on this visit.
function BBB:CancelScanIsSkipped(index)
    local at = tonumber(index)
    return at ~= nil and skipped[at] == true
end

-- ── The provider ────────────────────────────────────────────────────────────

-- The columns and their drop order (spec 2026-09-22 section 3.5): the item takes the
-- width the others leave, and as it runs out the time left goes first, then the
-- market's lowest and the count — both of which the armed row's detail line and the
-- action bar still carry. The player's own price and the verdict never drop: they
-- are what the list is for. Money columns take the one measured money width (A8-5).
--
-- The time left keeps a LEAD after a figure (`UI.LIST_FIGURE_LEAD`): the market's
-- lowest ends flush right and the time left starts flush left, and at the shared 4-px
-- gap the muted dash of an unlicensed lowest and "2 – 12 h" read as a negative range.
-- The verdict takes none: it opens on its own coloured glyph, and in the 356-px column
-- the item is already at its floor, so eight more units there would push the verdict
-- past the row's edge.
local COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 100,
      sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 40, priority = 2,
      sortable = false, justify = "RIGHT" },
    { key = "yourPrice", cell = "money", titleKey = "AUC_COL_YOUR_PRICE",
      titleFallback = "Your price", sortable = false },
    { key = "lowest", cell = "money", titleKey = "AUC_COL_LOWEST",
      titleFallback = "Lowest", priority = 3, sortable = false },
    { key = "timeLeft", cell = "text", titleId = "TIME_LEFT", width = 82, priority = 4,
      sortable = false, lead = true },
    { key = "verdict", cell = "badge", titleId = "REASON", width = 110,
      sortable = false },
}

-- THE TIME-LEFT COLUMN IS AS WIDE AS ITS WIDEST WORD, measured in the cell's own font
-- the way UI.MoneyColumnWidth measures the money columns: a fixed 82 px cut "under 30
-- min" on a client whose strings run longer (a translation, a larger font). The
-- declared width is the floor. Measured when a mount is built, before its list first
-- lays the columns out.
local TIME_LEFT_FLOOR = 82
local timeLeftProbe = nil

local function sizeTimeLeftColumn()
    if timeLeftProbe == nil then
        timeLeftProbe = false
        local create = _G.CreateFrame
        if type(create) == "function" then
            local ok, host = pcall(create, "Frame")
            if ok and type(host) == "table" then
                call(host, "Hide")
                timeLeftProbe = UI.Label(host, {}) or false
            end
        end
    end
    local width = TIME_LEFT_FLOOR
    if timeLeftProbe then
        local widest = 0
        for _, word in ipairs(TIME_LEFT_TEXT) do
            timeLeftProbe:SetResolver(word)
            local measured = UI.TextWidth(timeLeftProbe, 0)
            if measured > widest then widest = measured end
        end
        local need = math.ceil(widest + 2 * themeSpace("sm", 4))
        if need > width then width = need end
    end
    for _, column in ipairs(COLUMNS) do
        if column.key == "timeLeft" then column.width = width end
    end
    return width
end

-- The list's own horizontal rhythm over the declared columns at their widest: what
-- the section asks for where nothing has told it to be compact.
local function declaredListWidth(columns)
    local gutter = tonumber(UI.LIST_LEFT_GUTTER) or 8
    local gap = tonumber(UI.LIST_COLUMN_GAP) or 4
    local width = gutter
    local lead = type(UI.ListColumnLead) == "function" and UI.ListColumnLead or nil
    for index, column in ipairs(columns) do
        local w = column.width
        if w == nil and column.flex then w = column.min end
        if w == nil and column.cell == "money" and type(UI.MoneyColumnWidth) == "function" then
            w = UI.MoneyColumnWidth()
        end
        if index > 1 then
            width = width + gap
            if lead ~= nil then width = width + lead(column, columns[index - 1]) end
        end
        width = width + (tonumber(w) or 0)
    end
    return width + (tonumber(UI.LIST_RIGHT_GUTTER) or 8)
        + (tonumber(UI.SCROLLBAR_WIDTH) or 12)
end

local provider = {
    columns = COLUMNS,
    cache = (type(UI.RowCache) == "function") and UI.RowCache(COLUMNS) or nil,
    rows = {},
    memo = {},
    memoCount = 0,
}

function provider:count() return #self.rows end

function provider:idFor(index)
    local row = self.rows[index]
    if row == nil then return nil end
    return tostring(row.index or index)
end

function provider:bind(row, index)
    local cells = row.cells
    local model = self.rows[index]
    if type(cells) ~= "table" or model == nil then return end
    if cells.item ~= nil and type(cells.item.SetItem) == "function" then
        cells.item:SetItem(model.itemId)
    end
    if cells.qty ~= nil and type(cells.qty.SetNumber) == "function" then
        cells.qty:SetNumber(model.count)
    end
    -- The player's OWN price, on every row: their own money, not the market's.
    if cells.yourPrice ~= nil and type(cells.yourPrice.SetCopper) == "function" then
        cells.yourPrice:SetCopper(model.ownUnitCopper)
    end
    -- RULE 2. `lowestCopper` is nil on every row outside the two the lane licenses,
    -- so this cell renders the muted glyph there — and `riskCopper` is not read at
    -- all, on any row, because it and the own price together are the market lowest.
    if cells.lowest ~= nil and type(cells.lowest.SetCopper) == "function" then
        cells.lowest:SetCopper(model.lowestCopper)
    end
    -- Written even while the column is dropped, so the word is current the moment
    -- the width brings it back.
    if cells.timeLeft ~= nil and type(cells.timeLeft.SetUntrusted) == "function" then
        cells.timeLeft:SetUntrusted(self.cache:Get(index, "timeLeft") or "")
    end
    -- The badge latches on (state, key), so re-binding the same row costs nothing.
    if cells.verdict ~= nil and type(cells.verdict.SetState) == "function" then
        local token = skipped[model.index] and "skipped" or verdictToken(model)
        local badge = VERDICT_BADGE[token] or VERDICT_BADGE.unavailable
        cells.verdict:SetState(badge[1], badge[2], badge[3])
    end
end

local function refill()
    if provider.cache == nil and type(UI.RowCache) == "function" then
        provider.cache = UI.RowCache(COLUMNS)
    end
    if provider.cache == nil then return provider end
    local rows = {}
    if ROW_BEARING_STATES[BBB:CancelScanState()] then rows = queueRows() end
    provider.rows = rows
    for index, model in ipairs(rows) do
        local band = tonumber(model.timeLeftBand) or 0
        local held = provider.memo[index]
        if held == nil or held.band ~= band then
            provider.memo[index] = { band = band }
            local resolver = TIME_LEFT_TEXT[band]
            provider.cache:Set(index, "timeLeft", (resolver and resolver()) or "")
        end
    end
    for index = #rows + 1, (provider.memoCount or 0) do
        provider.cache:InvalidateRow(index)
        provider.memo[index] = nil
    end
    provider.memoCount = #rows
    for id in pairs(displayedItems) do displayedItems[id] = nil end
    for _, model in ipairs(rows) do
        if model.itemId ~= nil then displayedItems[model.itemId] = true end
    end
    return provider
end

--- The persistent provider, for the harness and for the list.
function BBB:CancelScanProvider() return refill() end

-- The row the surface would arm: the player's selection where they made one, else
-- the highest-ranked proposal nobody has skipped. Ranking is the lane's — margin at
-- risk descending, out of its own private array — and this only picks the first
-- row of it that is still a proposal.
local function armableRow()
    local rows = provider.rows
    if selected ~= nil then
        for _, model in ipairs(rows) do
            if model.index == selected then return model end
        end
        return nil
    end
    for _, model in ipairs(rows) do
        if model.verdict == "propose" and not BBB:CancelScanIsSkipped(model.index) then
            return model
        end
    end
    return nil
end

-- How old the licensed row's market reading is, in whole seconds, for the row at
-- the given owned-list index — or nil where that row has no reading.
--
-- Published rather than computed inline because it is what the detail line renders
-- and what a fence has to be able to derive: a figure a test cannot ask for is a
-- figure a classifier has to transcribe.
function BBB:CancelScanLowestAge(index)
    local at = nil
    for _, row in ipairs(queueRows()) do
        if row.index == index then at = tonumber(row.lowestAt) end
    end
    if at == nil then return nil end
    local now = frameNow()
    if now == nil or now < at then return nil end
    return math.floor(now - at)
end

-- The instant the OWNED-LIST READ behind this bar landed, on the clock the
-- confirmation's freshness belt measures. `UI.ConfirmButton` step 4 ages a context
-- from `ctx.asOf` where one is declared and from the ARM where none is, and the arm
-- is the wrong instant here: every repaint re-arms, so a bar sitting over a read
-- nobody has refreshed would reset its own belt each time the surface redrew.
--
-- DERIVED RATHER THAN STAMPED, and that is what makes it exact. `BBB:AHOwnedAge()`
-- is a difference taken inside the LANE's own clock series, so it is a count of
-- seconds rather than an instant, and subtracting it from this file's belt clock
-- names the same real moment on the series the widget compares against. It also
-- carries the property the arm cannot: the age grows as the read ages, so `asOf`
-- stands still across repaints instead of following them.
--
-- nil for the two absences `AHOwnedAge` already separates — no read at all, and a
-- client that publishes no frame clock — and the belt then measures the arm, which
-- is the latest instant such a client can honestly claim.
local function ownedReadingAsOf()
    local age = ask("AHOwnedAge")
    if type(age) ~= "number" or age ~= age or age < 0 then return nil end
    local now = beltNow()
    if now == nil then return nil end
    return now - age
end

--- The row a confirmation would act on, as a fresh copy, or nil.
---
--- REFILLED FIRST, because the sweep rebuilds and re-ORDERS its queue on every
--- resolved listing: a reader that answered out of the provider's last paint would
--- name a row the queue has since moved, and this accessor is what the harness and
--- `/bbb verify` ask "which one would the button take".
function BBB:CancelScanArmable()
    refill()
    local model = armableRow()
    if model == nil then return nil end
    local out = {}
    for key, value in pairs(model) do out[key] = value end
    return out
end

-- `[ Skip ]` on the bar leaves the ARMED listing alone: the player's selection where
-- they made one, the queue's own first proposal where they did not. Skipping by the
-- selection alone did nothing at all over the default proposal, which is the row the
-- bar was showing.
local function skipArmed()
    local model = armableRow()
    if model == nil then return false end
    return BBB:CancelScanSkip(model.index)
end

-- ── One view ────────────────────────────────────────────────────────────────

-- Is this press waiting on the game? Such a press is never re-armed, disarmed,
-- hidden or replaced: its observation window is what turns the attempt into an
-- outcome.
local function inFlight(press)
    local phase = call(press, "Phase")
    return phase == "pending" or phase == "blizzard_confirm"
end

-- Two outcome records the lane handed out, compared on every field it writes: the
-- lane hands out copies, so identity says nothing, and a NEW outcome is how the paint
-- learns the window closed on the attempt a press made. An identical record — the
-- same listing cancelled twice to the same end — is read as no news, which leaves the
-- press to its own pending deadline: the safe direction.
local OUTCOME_FIELDS = { "outcome", "reasonCode", "basis", "taskUid", "itemId", "count",
    "totalCopper", "cancelCostCopper", "refundedDepositCopper" }

local function sameOutcome(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for _, key in ipairs(OUTCOME_FIELDS) do
        if a[key] ~= b[key] then return false end
    end
    return true
end

-- The bar a press is mounted on, or nil.
local function barOf(press)
    for _, view in ipairs(views) do
        local bar = view.bar
        if type(bar) == "table" and bar.cancel == press then return bar end
    end
    return nil
end

-- The cancel affordance, BUILT FROM THE MECHANISM RECORD AND REBUILT WHEN IT MOVES.
-- `UI.ConfirmButton` is what makes the protected call happen inside the player's own
-- click and nowhere else; `AHCancelConfirm` runs the lane's own checks again inside
-- `perform`, which is what a *final* revalidation means.
--
-- WHY IT IS A FUNCTION rather than a block inside the view build. The mechanism is
-- read once, when the control is created — so a client that refuses `CancelAuction`
-- mid-session used to leave a clickable Cancel-next button standing for the rest of
-- it, every press dead-ending in the registry's arm gate. `onMechanismChanged` calls
-- this again, and the guided row's own try-again press calls it back the other way.
-- The old control is disarmed and hidden rather than destroyed: WoW frames cannot be
-- destroyed, and this runs at most twice per family per session.
--
-- THE CONFIRM WIDGET'S OWN CLICK, NEVER A BARE BINDER. A commit binder (the shape
-- the logistics families bind through) sets a button's OnClick to a bare
-- `CommitAction` of a token armed beforehand; this press's OnClick is the confirm
-- widget's own (freshness belt, unknown latch, revalidate, pending window), and its
-- `perform` is `AHCancelConfirm`, which already arms and commits through the registry
-- INSIDE the lane's own checks, its attempt receipt and its observation window. A
-- binder over this button would bypass every one of them.
local function mountCancelConfirm(view)
    local bar = type(view) == "table" and view.bar or nil
    if type(bar) ~= "table" then return false end

    local previous = bar.cancel
    if previous ~= nil then
        call(previous, "Disarm")
        call(previous, "Hide")
    end
    local slot = bar.slots and bar.slots.primary or bar

    local press
    press = UI.ConfirmButton(slot, {
        family = "cancel",
        mechanism = (type(UI.ConfirmMechanism) == "function"
            and UI.ConfirmMechanism("cancel")) or "insecure-call",
        caption = "CANCEL_NEXT",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        actionBar = bar,
        onMechanismChanged = function()
            mountCancelConfirm(view)
            BBB:CancelScanRefresh()
        end,
        -- The ONE fallback the mechanism ladder can land on here, declared at build
        -- because the ladder is a RUNTIME answer per (family, flavor, generation): a
        -- client whose cancel call refuses degrades to guided manual, and a button
        -- built without the guided block would then refuse to build at all rather
        -- than degrade.
        --
        -- There is deliberately NO `secure` block (BBB-430-95). The only forward
        -- this family could declare clicks Blizzard's own cancel button, which acts
        -- on the owner-list SELECTION rather than on an index we hand it — a
        -- selection this addon never writes and `revalidate` below cannot see. The
        -- press would then cancel whichever row the player last clicked in
        -- Blizzard's Auctions tab, skipping `AHCancelConfirm` and every guard in it.
        -- The registry declares `cancel`'s `tryMechanism` as the plain call for the
        -- same reason, so the ladder has no secure rung to land on and this family's
        -- degrade lands on the guided row.
        --
        -- The guided sentence is the CATALOG's generic one rather than a key of this
        -- file's own: `UI.GuidedText` owns four instructions and a fifth spelled here
        -- would be invisible to the locale scanner (a key handed to a widget through
        -- an opts field is not a resolver call), which is how an orphan key ships.
        guided = { instructionId = "GENERIC" },
        -- `attempted` opens the watch the paint settles from, remembering the lane's
        -- outcome as it stood; every ENDING is kept on the bar until the player moves
        -- on; a review is a stop the bar already shows.
        outcome = function(ctx, result)
            if result == "attempted" then
                if call(press, "Mechanism") == "insecure-call" then
                    cancelWatch = { press = press, before = ask("AHCancelOutcome"),
                        index = type(ctx) == "table" and ctx.index or nil }
                end
                return
            end
            if result == "blocked" then return end
            -- The widget's own deadline can beat the lane's window: an unknown on a
            -- watched press is reconciled against what the lane saw once it closes.
            if result == "unknown" and cancelWatch ~= nil and cancelWatch.press == press then
                cancelReconcile = { press = press, before = cancelWatch.before,
                    taskUid = type(ctx) == "table" and ctx.taskUid or nil, tries = 0 }
            end
            if cancelWatch ~= nil and cancelWatch.press == press then cancelWatch = nil end
            scheduleRefresh()
        end,
        revalidate = function(ctx)
            local model = BBB:CancelScanArmable()
            if model == nil then return false, { reason = "listing_gone" } end
            if ctx ~= nil and ctx.index ~= nil and model.index ~= ctx.index then
                return false, { reason = "listing_gone" }
            end
            -- An owned read older than the lane's own ceiling cannot PROVE this index
            -- is that listing any more (the list may have moved under it), which is
            -- the identity stop, not a vanished listing: the Review press reads the
            -- list again and the next press cancels against it.
            local age = ask("AHOwnedAge")
            local ceiling = math.max(0, tonumber(BBB.AH_OWNED_REVALIDATE_MAX_AGE) or 2)
            if age == nil or age > ceiling then
                return false, { reason = "identity_unprovable" }
            end
            return true
        end,
        perform = function(ctx)
            local uid = currentTaskUid()
            local ok, reason = ask("AHCancelConfirm", uid, {
                index = ctx and ctx.index or nil,
                shownCostCopper = ctx and ctx.shownCostCopper or nil,
            })
            -- The repaint waits a frame: it runs after the widget has entered its
            -- pending window, so it can never re-arm the press this click made.
            scheduleRefresh()
            if ok == true then return true end
            return false, (type(reason) == "string" and reason) or "client_error"
        end,
    })
    bar.cancel = press
    if press ~= nil then call(press, "Hide") end
    if bar:Primary() ~= nil and bar:Primary() ~= press then bar:SetPrimary(nil) end
    return press ~= nil
end

-- The list's empty sentence is whatever state the section is in, resolved when the
-- list paints its empty view.
local function stateResolver(state)
    if state == "no_listings" then return TEXT.noListings end
    if state == "unscanned" then return TEXT.unscanned end
    if state == "wrong_scope" then return TEXT.wrongScope end
    if state == "empty" then return TEXT.empty end
    if state == "scanning" then return TEXT.scanning end
    -- The lane's OWN refusal words have sentences in `AHCancel.lua` and the
    -- coordinator's in `AHCoordinator.lua`; three homes for one refusal is how a
    -- player comes to believe two of them are different states, so only the words
    -- neither of them owns are spelled here.
    return function()
        local sentence = ask("AHCancelRefusalText", laneState().reason)
        if type(sentence) == "string" then return sentence end
        -- The player's own listings being read, with no refusal behind the wait: the
        -- section waits on the read, not on the query gate behind it.
        if state == "reading" then return TEXT.reading() end
        local _, reason = ask("AHReady", "cancel")
        sentence = ask("AHReadyText", reason)
        if type(sentence) == "string" then return sentence end
        return TEXT.pick()
    end
end

-- The states whose sentence the ACTION BAR already says (paintView's state line): the
-- waits, and the two that stand the press down. The list's empty view carries its
-- title alone there, so one sentence is not drawn twice, one pane apart.
local BAR_SPEAKS = { reading = true, scanning = true, throttled = true,
    budget_spent = true, rescan = true }

local function listEmptyText(view)
    local state = BBB:CancelScanState()
    if BAR_SPEAKS[state] and type(view) == "table" and type(view.bar) == "table" then
        return ""
    end
    local fn = stateResolver(state)
    local ok, text = pcall(fn)
    if ok and type(text) == "string" then return text end
    return ""
end

-- The empty view's TITLE, which it lacked: a lone muted glyph over a sentence read as
-- a surface that failed to draw. Every word here already exists for the same state on
-- another surface, bar the sweep's own.
local function listEmptyTitle()
    local state = BBB:CancelScanState()
    if state == "ah_closed" then return label("AUC_TITLE_CLOSED", "Auction house closed") end
    if state == "scanning" or state == "throttled" then
        return label("AUC_CANCEL_TITLE_SCANNING", "Checking your listings")
    end
    if state == "reading" then return label("UI_STATE_LOADING_TITLE", "Reading") end
    return label("UI_STATE_EMPTY_TITLE", "Nothing here yet")
end

local function buildView(container, host)
    local view = { container = container, host = host, mode = nil, dirty = true }
    sizeTimeLeftColumn()
    local rowHeight = themeRow("nav", 24)
    local stack = UI.Stack(container, {
        gap = 0,
        point = {
            { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 },
        },
    })
    if stack == nil then return nil end
    view.stack = stack
    local stackHost = stack:Host()

    -- The section is one PANE: its head row, its list and its foot, reached from the
    -- container through the one handle the fences follow.
    local pane = UI.Frame(stackHost, {})
    if pane == nil then return nil end
    view.pane = pane
    container.pane = pane

    pane.title = UI.Label(pane, {
        font = "body", color = "text.hi",
        point = { "LEFT", pane, "TOPLEFT", 0, -rowHeight / 2 },
    })
    setResolver(pane.title, TEXT.title)
    pane.progress = UI.TextBlock(pane, {
        maxLines = 1, font = "small", color = "text.mid", justify = "RIGHT",
        point = {
            { "LEFT", pane.title or pane, pane.title and "RIGHT" or "TOPLEFT",
                themeSpace("md", 8), 0 },
            { "RIGHT", pane, "TOPRIGHT", 0, -rowHeight / 2 },
        },
    })

    pane.list = UI.List(pane, {
        height = UI.CANCEL_SCAN_LIST_HEIGHT,
        emptyState = {
            titleResolver = listEmptyTitle,
            becauseResolver = function() return listEmptyText(view) end,
        },
        point = {
            { "TOPLEFT", pane, "TOPLEFT", 0, -rowHeight },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 },
        },
        -- The list announces a selection by handing back ITSELF, so the ids are read
        -- off it rather than expected as an argument — a callback reading its
        -- argument as the array would index the LIST FRAME, get nil, and clear the
        -- selection on every click. The ids are `provider:idFor`'s stringified
        -- owned-list indices, which the lane takes back as numbers.
        onSelectionChanged = function(list)
            -- The paint drawing the queue's own default proposal is not a choice.
            if view.drawingSelection then return end
            local id
            if type(list) == "table" and type(list.Selection) == "function" then
                local ok, ids = pcall(list.Selection, list)
                if ok and type(ids) == "table" then id = ids[1] end
            end
            local at = id ~= nil and tonumber(id) or nil
            -- The mirror below re-states a selection the list already shows. A click
            -- that took the drawn default off the list changed nothing the press is
            -- armed for, so the default is drawn again on the next frame.
            if at == selected then
                if at == nil then scheduleRefresh() end
                return
            end
            selectRow(at, true)
        end,
    })
    -- THE STACK'S FILL: the pane takes the height the head and the foot leave, and
    -- hands its list the part under its head.
    function pane:SetListSize(width, height)
        local h = tonumber(height)
        if h ~= nil then call(self, "SetHeight", h) end
        if self.list ~= nil and h ~= nil then
            local listHeight = h - rowHeight
            if listHeight < 0 then listHeight = 0 end
            call(self.list, "SetListSize", width, listHeight)
        end
    end

    -- The armed row's detail line: the player's own price and the market's lowest,
    -- each under its own label, and how old the lowest is. Labelled, where the
    -- action bar's context line is not: two unlabelled prices side by side are prices
    -- the player has to guess the owner of.
    --
    -- TWO ROWS IN THE COMPACT MOUNT. The 356-px dock's list cuts item names short and
    -- drops its Qty column, and its action bar has no room left for the context that
    -- names the item: the armed press there never said which listing it would cancel.
    -- So the compact detail LEADS with the armed listing — its item and its count — on
    -- a row of its own above the prices (`paintDetailItem`). The price row hangs off the
    -- detail's BOTTOM, so it sits where it always did in the one-row wide mount.
    local detail = UI.Frame(stackHost, { height = UI.CANCEL_SCAN_DETAIL_HEIGHT })
    view.detail = detail
    pane.detail = detail
    if detail ~= nil then
        local row = UI.CANCEL_SCAN_DETAIL_HEIGHT
        detail.qty = UI.Label(detail, {
            font = "small", color = "text.hi",
            point = { "RIGHT", detail, "TOPRIGHT", 0, -row / 2 },
        })
        detail.qtyLabel = UI.Label(detail, {
            font = "small", color = "text.mid",
            point = { "RIGHT", detail.qty or detail, detail.qty and "LEFT" or "TOPRIGHT",
                -themeSpace("sm", 4), 0 },
        })
        detail.item = UI.ItemCell(detail, {
            size = themeRow("compact", 16), interactive = false, mouse = false,
            point = {
                { "LEFT", detail, "TOPLEFT", 0, -row / 2 },
                { "RIGHT", detail.qtyLabel or detail, detail.qtyLabel and "LEFT" or "TOPRIGHT",
                    -themeSpace("md", 8), 0 },
            },
        })
        call(detail.item, "Hide")
        call(detail.qtyLabel, "Hide")
        call(detail.qty, "Hide")
        -- The two figures are sized to their own text rather than to the measured
        -- column width: this is a line, not a table, and a cell reserving room for the
        -- widest money string would push the second figure off a 356-px dock.
        detail.yourPriceLabel = UI.Label(detail, {
            font = "small", color = "text.mid",
            point = { "LEFT", detail, "BOTTOMLEFT", 0, row / 2 },
        })
        detail.yourPrice = UI.MoneyText(detail, {
            mode = "table", justify = "LEFT",
            point = { "LEFT", detail.yourPriceLabel or detail, "RIGHT",
                themeSpace("sm", 4), 0 },
        })
        detail.lowestLabel = UI.Label(detail, {
            font = "small", color = "text.mid",
            point = { "LEFT", detail.yourPrice or detail, "RIGHT", themeSpace("md", 8), 0 },
        })
        detail.lowest = UI.MoneyText(detail, {
            mode = "table", justify = "LEFT",
            point = { "LEFT", detail.lowestLabel or detail, "RIGHT", themeSpace("sm", 4), 0 },
        })
        detail.age = UI.TextBlock(detail, {
            maxLines = 1, font = "small", color = "text.mid",
            point = {
                { "LEFT", detail.lowest or detail, "RIGHT", themeSpace("md", 8), 0 },
                { "RIGHT", detail, "BOTTOMRIGHT", 0, UI.CANCEL_SCAN_DETAIL_HEIGHT / 2 },
            },
        })
    end

    -- The action bar. "Check the new numbers" READS THE OWNED LIST AGAIN: the stop an
    -- old read produces is only answered by a fresh one, and the press that cancels
    -- is the bar's primary, a separate click after the read has landed. The default —
    -- re-running the primary's click — would re-check the same old read.
    local bar = UI.ActionBar(stackHost, {
        family = "cancel",
        onReview = function()
            standDownPresses()
            ask("AHOwnedRead", { force = true })
            BBB:CancelScanRefresh()
        end,
        onSkip = function() skipArmed() end,
    })
    view.bar = bar
    pane.confirm = bar
    if bar ~= nil then
        local slots = type(bar.slots) == "table" and bar.slots or {}
        -- Two real affordances, both plain `UI.Button`s: a rescan is search and
        -- ranking, which the assisted-execution boundary makes automatic, and a skip
        -- records that the player left a listing alone. Neither is economically
        -- consequential, so a confirmation shape over either would read as a second
        -- cancel affordance.
        bar.rescan = UI.Button(slots.secondary or bar, {
            kind = "secondary", width = 150,
            key = "AUC_CANCEL_START", fallback = "Scan my auctions",
            onClick = function()
                if laneState().running == true then
                    BBB:CancelScanStop()
                else
                    BBB:CancelScanRescan()
                end
            end,
        })
        call(bar.rescan, "Refresh")
        call(bar.rescan, "Hide")
        bar.skip = UI.Button(slots.tertiary or bar, {
            kind = "ghost", width = 90,
            key = "UI_BTN_SKIP", fallback = "Skip",
            onClick = function() skipArmed() end,
        })
        call(bar.skip, "Refresh")
        call(bar.skip, "Hide")
        mountCancelConfirm(view)
    end

    view.listSpec = { fill = true, min = rowHeight + UI.CANCEL_SCAN_LIST_HEIGHT }
    stack:Add(pane, view.listSpec)
    if detail ~= nil then
        view.detailSpec = { height = UI.CANCEL_SCAN_DETAIL_HEIGHT, gap = "md" }
        stack:Add(detail, view.detailSpec)
    end
    if bar ~= nil then stack:Add(bar, { measure = true, gap = "sm" }) end

    -- A mount hidden while the data moved repaints the moment it shows (D11), and
    -- one that hides lets go of the task its armed press was holding.
    local hook = type(container.HookScript) == "function" and container.HookScript or nil
    if hook ~= nil then
        pcall(hook, container, "OnShow", function()
            if view.dirty then BBB:CancelScanRefresh() end
        end)
        pcall(hook, container, "OnHide", function()
            local press = type(view.bar) == "table" and view.bar.cancel or nil
            if not inFlight(press) and call(press, "Phase") == "armed" then
                call(press, "Disarm")
            end
        end)
    end
    views[#views + 1] = view
    if syncDataEvents ~= nil then syncDataEvents() end
    return view
end

-- ── The paint ───────────────────────────────────────────────────────────────

local function viewIsVisible(view)
    local container = view.container
    if type(container) ~= "table" then return true end
    if type(container.IsVisible) == "function" then
        local ok, shown = pcall(container.IsVisible, container)
        if ok then return shown and true or false end
    end
    if type(container.IsShown) == "function" then
        local ok, shown = pcall(container.IsShown, container)
        if ok then return shown and true or false end
    end
    return true
end

-- Rule 4 for the action bar: `ClearContext` only HIDES what it no longer shows.
local function clearBarContext(bar)
    if type(bar) ~= "table" then return end
    call(bar, "ClearContext")
    if type(bar.contextItem) == "table" and type(bar.contextItem.SetItem) == "function" then
        bar.contextItem:SetItem(nil)
    end
    clearLabel(bar.contextQty)
    clearMoney(bar.contextUnit)
    clearMoney(bar.contextTotal)
    call(bar.contextNote, "Clear")
end

-- The detail line's height for a mount: its price row, and in the compact mount the
-- armed listing's own row above it (see the detail's construction in `buildView`).
local function detailHeight(mode)
    local row = UI.CANCEL_SCAN_DETAIL_HEIGHT
    if mode == "compact" then return 2 * row end
    return row
end

local function applyDetailHeight(view)
    if type(view.detailSpec) ~= "table" then return false end
    local height = detailHeight(view.mode)
    if view.detailSpec.height == height then return false end
    view.detailSpec.height = height
    return true
end

-- The armed listing's own row, compact mount only: its item and its count, in the
-- words the list's own Qty column uses. Cleared rather than hidden alone, like every
-- other region here, so a walk of the tree never reads a listing the bar is not armed
-- for.
local function paintDetailItem(view, model)
    local detail = view.detail
    if type(detail) ~= "table" then return end
    local shown = model ~= nil and view.mode == "compact"
    if shown then
        if type(detail.item) == "table" and type(detail.item.SetItem) == "function" then
            detail.item:SetItem(model.itemId)
        end
        setResolver(detail.qtyLabel, COLUMN_TEXT.qty)
        local count = math.floor(tonumber(model.count) or 0)
        setResolver(detail.qty, function() return tostring(count) end)
    else
        if type(detail.item) == "table" and type(detail.item.SetItem) == "function" then
            detail.item:SetItem(nil)
        end
        clearLabel(detail.qtyLabel)
        clearLabel(detail.qty)
    end
    local method = shown and "Show" or "Hide"
    call(detail.item, method)
    call(detail.qtyLabel, method)
    call(detail.qty, method)
end

local function clearDetail(detail)
    if type(detail) ~= "table" then return end
    clearLabel(detail.yourPriceLabel)
    clearMoney(detail.yourPrice)
    clearLabel(detail.lowestLabel)
    clearMoney(detail.lowest)
    call(detail.age, "Clear")
    call(detail, "Hide")
end

-- The scan press carries THREE captions over one button, because they are three
-- different offers: a sweep nobody has run yet, one in flight the player may stop,
-- and one that finished and can be run again. `Rescan` is the shared catalog's word
-- (`UI.ButtonCaption`), which is why this file mints only the other two.
local function paintScanPress(bar, lane, rows)
    if type(bar.rescan) ~= "table" or type(bar.rescan.SetKey) ~= "function" then
        return false
    end
    if lane.running == true then
        bar.rescan:SetKey("AUC_CANCEL_STOP", "Stop")
    elseif #rows == 0 and lane.reason ~= "rescan_required" then
        bar.rescan:SetKey("AUC_CANCEL_START", "Scan my auctions")
    else
        bar.rescan:SetKey("UI_BTN_RESCAN", "Rescan")
    end
    return true
end

-- Settle the press a cancel is waiting on, from the lane's own observation window:
-- the lane's outcome moved since the press was made, so the window closed on this
-- attempt. The client naming the auction confirms it; the listing leaving the owned
-- list confirms it for the player (the lane keeps the receipt at `unknown`, the
-- honest attribution); a refusal fails; silence stays unknown.
local function settleCancel()
    local watch = cancelWatch
    if watch == nil then return false end
    if not inFlight(watch.press) then
        cancelWatch = nil
        return false
    end
    local now = ask("AHCancelOutcome")
    if type(now) ~= "table" or sameOutcome(now, watch.before) then return false end
    cancelWatch = nil
    local press = watch.press
    local bar = barOf(press)
    if now.outcome == "confirmed" or now.basis == "confirm_time_unverified" then
        call(press, "Settle", "confirmed")
        if bar ~= nil then bar:SetState("done", { becauseResolver = TEXT.done }) end
    elseif now.outcome == "failed" then
        call(press, "Settle", "failed", now.reasonCode or "client_error")
    else
        call(press, "Settle", "unknown", "no_outcome_observed")
    end
    return true
end

-- An unknown the press's own deadline settled while the lane was still observing,
-- decided by what the lane saw once its window closed: a listing gone from the
-- player's list is the observation the unknown latch waits for, so the task is
-- released and the bar says Done; a refusal releases it too; silence keeps it. A
-- window still open is looked at again, a bounded number of times.
local RECONCILE_TRIES = 3

local function reconcileCancel()
    local pending = cancelReconcile
    if pending == nil then return false end
    local now = ask("AHCancelOutcome")
    if type(now) ~= "table" or sameOutcome(now, pending.before) then
        pending.tries = (pending.tries or 0) + 1
        if pending.tries > RECONCILE_TRIES then
            cancelReconcile = nil
            return false
        end
        local timer = _G.C_Timer
        if type(timer) == "table" and type(timer.After) == "function" then
            pcall(timer.After, 1, scheduleRefresh)
        end
        return false
    end
    cancelReconcile = nil
    local bar = barOf(pending.press)
    local clear = type(UI.ClearUnknownLatch) == "function" and UI.ClearUnknownLatch or nil
    if now.outcome == "confirmed" or now.basis == "confirm_time_unverified" then
        if clear ~= nil and pending.taskUid ~= nil then pcall(clear, pending.taskUid) end
        if bar ~= nil then bar:SetState("done", { becauseResolver = TEXT.done }) end
    elseif now.outcome == "failed" then
        if clear ~= nil and pending.taskUid ~= nil then pcall(clear, pending.taskUid) end
    end
    return true
end

local WAIT_STATES = { reading = true, scanning = true, throttled = true }

local function paintView(view)
    if not viewIsVisible(view) then
        view.dirty = true
        return false
    end
    view.dirty = false
    local pane = view.pane
    if type(pane) ~= "table" then return false end
    local bar = view.bar
    local state = BBB:CancelScanState()
    local lane = laneState()

    -- The head: how far the sweep got and what is left of the visit's searches. WHILE
    -- it runs too, once it knows how many listings it is checking: the rows are held
    -- back until the sweep settles, and a head left blank beside them was the one
    -- place a player could have watched it move.
    local sweeping = lane.running == true and (tonumber(lane.total) or 0) > 0
    if ROW_BEARING_STATES[state] or state == "rescan" or sweeping then
        local scanned = tonumber(lane.scanned) or 0
        local total = tonumber(lane.total) or 0
        local _, _, remaining = ask("WorkflowSearchBudget")
        if type(remaining) == "number" then
            setResolver(pane.progress, function()
                return metaText(scannedText(scanned, total), budgetText(remaining))
            end)
        else
            setResolver(pane.progress, function() return scannedText(scanned, total) end)
        end
    else
        -- Every other state renders its own sentence (the list's empty view) and NO
        -- value of any kind: a section with no evaluated listing behind it has
        -- nothing to attribute a figure to, which is workflow-plans-design section
        -- 4.2 property 2 in its executable form.
        call(pane.progress, "Clear")
    end
    call(pane.list, "SetProvider", provider)

    -- The surface's own selection, drawn on the list once when it came from outside.
    -- AND THE ROW THE PRESS IS ARMED FOR WHEN NOBODY PICKED ONE: an unselected queue
    -- arms its own first proposal, and a list that highlighted nothing left "Cancel
    -- next" pointing at a listing the player could not see. Drawn only: the player's
    -- selection (`selected`) stays nil, so a skip or a rescan moves the default on.
    local list = pane.list
    if type(list) == "table" and type(list.SetSelection) == "function" then
        local ids = list:Selection()
        local want = selected ~= nil and tostring(selected) or nil
        if want == nil and ROW_BEARING_STATES[state] then
            local default = armableRow()
            if default ~= nil then want = tostring(default.index) end
        end
        if ids[1] ~= want or #ids > (want ~= nil and 1 or 0) then
            view.drawingSelection = true
            pcall(list.SetSelection, list, want ~= nil and { want } or {})
            view.drawingSelection = false
        end
        if view.mirror and want ~= nil then
            local index = nil
            for i, model in ipairs(provider.rows) do
                if model.index == selected then index = i break end
            end
            local first, last = list:VisibleRange()
            if index ~= nil and (first == nil or index < first or index > last) then
                list:ScrollToId(want)
            end
        end
    end
    view.mirror = false

    if type(bar) ~= "table" then return true end
    settleCancel()
    reconcileCancel()

    -- The presses. The scan press is offered wherever a sweep could run, which
    -- includes the states that render no row at all: `empty` and `rescan` are
    -- exactly when a player wants to scan again.
    local hard = state == "ah_closed" or state == "no_listings" or state == "wrong_scope"
        or state == "adapter_disabled" or state == "adapter_unsupported"
        or state == "in_combat"
    local secondary = (not hard) and bar.rescan or nil
    if not hard then paintScanPress(bar, lane, provider.rows) end
    if bar:Secondary() ~= secondary then bar:SetSecondary(secondary) end
    if secondary ~= nil then call(bar.rescan, "Refresh") end

    local rowBearing = ROW_BEARING_STATES[state]
    local model = rowBearing and armableRow() or nil
    local press = bar.cancel
    local phase = call(press, "Phase")
    -- The primary: the cancel press while there is a listing to arm it for, while it
    -- waits on the game, and while it still says how the last cancel ended.
    local primary = nil
    if press ~= nil and (model ~= nil or inFlight(press) or phase == "done") then
        primary = press
    end
    if primary == nil and press ~= nil and phase ~= "idle" and not inFlight(press) then
        call(press, "Disarm")
    end
    if bar:Primary() ~= primary then bar:SetPrimary(primary) end
    local tertiary = (model ~= nil and bar.skip ~= nil) and bar.skip or nil
    local current = bar:Tertiaries()
    if current[1] ~= tertiary or #current > 1 then
        bar:SetTertiary(tertiary ~= nil and { tertiary } or nil)
    end
    if tertiary ~= nil then call(bar.skip, "Refresh") end

    -- The context line and the detail line, for the armed listing alone.
    local detail = view.detail
    if model ~= nil then
        -- What cancelling COSTS, in the client's own terms: a forfeited deposit on a
        -- legacy house, a bid-backed cancellation fee on a modern one, nothing where
        -- the client will not say. It LEADS the detail line rather than riding the
        -- bar's context note: the one consequence of a destructive press is not a
        -- note the bar squeezes behind three presses (the legacy well cut it to
        -- "cancelling forfe…").
        local notice = ask("AHCancelCostNotice", model)
        local noteText = type(notice) == "table" and type(notice.sentence) == "string"
            and notice.sentence or nil
        -- The figure this paint puts in front of the player is the most the press may
        -- pay: it rides the press context below, and the lane refuses a cost above it.
        view.shownCostCopper = (type(notice) == "table" and notice.kind == "cost"
            and tonumber(notice.copper)) or 0
        local count = model.count
        local key = table.concat({ tostring(model.index), tostring(model.itemId),
            tostring(count) }, "\1")
        if view.contextKey ~= key then
            view.contextKey = key
            clearBarContext(bar)
            bar:SetContext({
                item = model.itemId,
                qtyResolver = function() return tostring(math.floor(tonumber(count) or 0)) end,
            })
        end
        if type(detail) == "table" then
            call(detail, "Show")
            paintDetailItem(view, model)
            setResolver(detail.yourPriceLabel, COLUMN_TEXT.yourPrice)
            if type(detail.yourPrice) == "table" then
                detail.yourPrice:SetCopper(model.ownUnitCopper)
            end
            -- The armed row is one of the licensed rows by construction — it is the
            -- row in flight or the one next to confirm — so its market lowest is
            -- exactly the figure section 4.2's cancel exception permits, with its age.
            setResolver(detail.lowestLabel, COLUMN_TEXT.lowest)
            if type(detail.lowest) == "table" then detail.lowest:SetCopper(model.lowestCopper) end
            local seconds = BBB:CancelScanLowestAge(model.index)
            local proposals = 0
            for _, row in ipairs(provider.rows) do
                if row.verdict == "propose" and not BBB:CancelScanIsSkipped(row.index) then
                    proposals = proposals + 1
                end
            end
            setResolver(detail.age, function()
                local tail = selectedText(proposals)
                if seconds ~= nil then tail = metaText(lowestAgeText(seconds), tail) end
                if noteText ~= nil then return metaText(noteText, tail) end
                return tail
            end)
        end
    else
        if view.contextKey ~= nil then
            view.contextKey = nil
            clearBarContext(bar)
        end
        paintDetailItem(view, nil)
        clearDetail(detail)
    end

    -- Arm the press on the mount the player is looking at, against the owned read
    -- this bar is showing (never the arm: the belt bounds the read's age).
    if model ~= nil and press ~= nil and not inFlight(press) and phase ~= "done" then
        local asOf = ownedReadingAsOf()
        local ctx = call(press, "Context")
        local shownCost = view.shownCostCopper or 0
        local fresh = type(ctx) == "table" and ctx.index == model.index
            and ctx.asOf == asOf and ctx.shownCostCopper == shownCost and phase == "armed"
        if fresh and asOf ~= nil then
            local now = beltNow()
            if now ~= nil and (now - asOf) > (UI.CONFIRM_FRESHNESS_MAX or 30) then
                fresh = false
            end
        end
        if not fresh then
            pcall(press.SetContext, press, {
                taskUid = currentTaskUid(),
                index = model.index,
                -- THE READING THIS BAR IS SHOWING, not the instant it armed: the
                -- owned-list read is what makes this index that listing, so its age
                -- is the age of the action the press is about to take.
                asOf = asOf,
                -- The cancel cost this bar is showing, so a bid landing after the paint
                -- stops the press instead of charging a figure nobody saw.
                shownCostCopper = shownCost,
            })
        end
        if call(press, "Mechanism") == "player-executes" then call(press, "Refresh") end
    end

    -- The state line, for whatever the press is not saying itself.
    local speaking = false
    local now = call(press, "Phase")
    if primary ~= nil and (now == "pending" or now == "blizzard_confirm" or now == "review"
        or now == "stale" or now == "done") then
        speaking = true
    end
    if primary ~= nil and now == "armed" and call(press, "Mechanism") == "player-executes" then
        speaking = true
    end
    if not speaking then
        if WAIT_STATES[state] then
            bar:SetState("pending", { becauseResolver = stateResolver(state) })
        elseif state == "budget_spent" or state == "rescan" then
            bar:SetState("disarmed", { becauseResolver = stateResolver(state) })
        else
            bar:SetState(primary ~= nil and "ready" or "idle")
        end
    end
    if now ~= "review" and bar.diffPanel ~= nil and bar.diffPanel:Diff() ~= nil then
        bar:ClearDiff()
    end

    applyDetailHeight(view)
    view.listSpec.min = themeRow("nav", 24) + ((view.stack:Height() or 0) > 0
        and (themeRow("header", 22) + 3 * themeRow(nil, 20))
        or UI.CANCEL_SCAN_LIST_HEIGHT)
    view.stack:Reflow()
    return true
end

--- Repaint every mounted view. Called by this file's own presses, by the events
--- below (coalesced to one per frame) and by the harness; nothing polls.
function BBB:CancelScanRefresh()
    notePlanSequence()
    refill()
    for _, view in ipairs(views) do
        pcall(paintView, view)
    end
    return #views
end

--- The mounted views, for the harness.
function UI.CancelScanViews() return views end

-- ── The registration ────────────────────────────────────────────────────────

local function viewFor(container)
    for _, view in ipairs(views) do
        if view.container == container then return view end
    end
    return nil
end

-- The mode a measurement is for: the one the dock passes, else the one this mount
-- was last laid out in.
local function modeFor(container, mode)
    if mode == "compact" or mode == "wide" then return mode end
    local view = viewFor(container)
    return view ~= nil and view.mode or nil
end

-- What the compact stack needs, measured the way `buildView` stacks it: the pane at
-- its head, its header and three rows (the floor `paintView` gives the list), the
-- armed row's detail line, and the action bar at the larger of what it measures now
-- and its two rows with a standing difference.
local function compactNeed(container)
    local listFloor = themeRow("nav", 24) + themeRow("header", 22) + 3 * themeRow(nil, 20)
    -- The state sentence's own reserve beside the difference's: the bar grows in place
    -- for a sentence that wraps (UI.ActionBar), and the dock does not refit for that
    -- either.
    local barHeight = 2 * themeRow("bar", 24) + UI.CANCEL_SCAN_DIFF_RESERVE
        + (UI.ACTION_BAR_SENTENCE_RESERVE or 0)
    local view = viewFor(container)
    local bar = view ~= nil and view.bar or nil
    if type(bar) == "table" and type(bar.Height) == "function" then
        local ok, h = pcall(bar.Height, bar)
        if ok and type(h) == "number" and h > barHeight then barHeight = h end
    end
    return listFloor + themeSpace("md", 8) + detailHeight("compact")
        + themeSpace("sm", 4) + barHeight
end

local entry = {
    contentWidth = function(container, mode)
        if modeFor(container, mode) == "compact" then
            return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.CANCEL_SCAN_COMPACT_WIDTH
        end
        return declaredListWidth(COLUMNS)
    end,
    contentHeight = function(container, mode)
        if modeFor(container, mode) == "compact" then return compactNeed(container) end
        return themeRow("nav", 24) + UI.CANCEL_SCAN_LIST_HEIGHT + UI.CANCEL_SCAN_CONFIRM_HEIGHT
    end,
    contentMinimum = true,
    build = function(container, host)
        local view = buildView(container, host)
        if view == nil then return false end
        BBB:CancelScanRefresh()
        return true
    end,
    -- The dock's say on the shape: after the build and on every refit.
    layout = function(container, mode)
        local view = viewFor(container)
        if view == nil then return false end
        if mode ~= "compact" and mode ~= "wide" then mode = nil end
        view.mode = mode
        applyDetailHeight(view)
        if view.stack ~= nil then view.stack:Reflow() end
        return true
    end,
    activate = function()
        -- The owned read is ASKED FOR on activation and never polled: a section
        -- nobody is looking at must not spend the visit's one query slot.
        ask("AHOwnedRead", {})
        BBB:CancelScanRefresh()
        return true
    end,
    tabKey = "UI_NAV_CANCEL",
    tabFallback = "Cancel scan",
}

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end
if type(UI.RegisterDockSurface) == "function" then
    pcall(UI.RegisterDockSurface, SECTION_ID, entry)
end

-- ── The events this surface listens to ──────────────────────────────────────
--
-- OUR OWN FRAME, not the addon's AceEvent registry: on the three Classic flavors
-- `Scanner.lua` owns `AUCTION_HOUSE_CLOSED` through the Collectors fan-out. Each
-- registration is its own pcall: `RegisterEvent` RAISES on an event this client does
-- not publish.
--
-- The search-result events are here because the sweep resolves on them, and
-- `AUCTION_CANCELED` because the observation window closes on it; every one of them
-- repaints on the NEXT frame, after the lanes' own handlers for the same event.
--
-- TWO SETS, for the reason UI/Auctioning.lua gives: the visit's edges are held from
-- load so the latch sees every open, and the rest only while a visit is open and a
-- mount exists to show it.
local LIFECYCLE_EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" }
local DATA_EVENTS = {
    "AUCTION_OWNED_LIST_UPDATE", "OWNED_AUCTIONS_UPDATED",
    "GET_ITEM_INFO_RECEIVED",
    "AUCTION_ITEM_LIST_UPDATE", "ITEM_SEARCH_RESULTS_UPDATED",
    "COMMODITY_SEARCH_RESULTS_UPDATED", "AUCTION_CANCELED",
}

local listener = nil
local dataRegistered = false

syncDataEvents = function()
    local frame = listener
    if frame == nil then return false end
    local want = visitOpen and #views > 0
    if want == dataRegistered then return want end
    local method = want and frame.RegisterEvent or frame.UnregisterEvent
    if type(method) ~= "function" then return dataRegistered end
    for _, event in ipairs(DATA_EVENTS) do
        pcall(method, frame, event)
    end
    dataRegistered = want
    return want
end

local function ensureListener()
    if listener ~= nil then return listener end
    if type(_G.CreateFrame) ~= "function" then return nil end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    if type(frame.RegisterEvent) ~= "function"
        or type(frame.SetScript) ~= "function" then
        return nil
    end
    frame:SetScript("OnEvent", function(_frame, event, first)
        if event == "AUCTION_HOUSE_SHOW" then
            visitOpen = true
            syncDataEvents()
            pcall(BBB.CancelScanRefresh, BBB)
            return
        elseif event == "AUCTION_HOUSE_CLOSED" then
            -- The visit ended, so every verdict describes a market nobody is
            -- looking at any more. The lane drops its own queue; the surface drops
            -- its selection and the visit's skips, and repaints NOW so no figure
            -- outlives the visit.
            visitOpen = false
            syncDataEvents()
            selected = nil
            skipped = {}
            standDownPresses()
            pcall(BBB.CancelScanRefresh, BBB)
            return
        elseif event == "GET_ITEM_INFO_RECEIVED" then
            local id = tonumber(first)
            if id == nil or not displayedItems[id] then return end
        end
        scheduleRefresh()
    end)
    for _, event in ipairs(LIFECYCLE_EVENTS) do
        pcall(frame.RegisterEvent, frame, event)
    end
    listener = frame
    syncDataEvents()
    return frame
end

ensureListener()

--- The listener frame, for the harness.
function UI.CancelScanListener() return listener end
