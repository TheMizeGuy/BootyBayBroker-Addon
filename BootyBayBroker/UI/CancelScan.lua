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
--    `BBB:AHCancelQueue()` carries `lowestCopper` and `riskCopper` on at most
--    `AH_LOWEST_VISIBLE_ROWS` rows (the listing the press stands on and the one it
--    would hand on to, which the surface tells the lane through `AHCancelFocus`, else
--    the queue's first ranks) and on no other.
--    `riskCopper` is never rendered anywhere at all, because `lowest = ownUnitCopper −
--    riskCopper` — the queue RANKS by margin at risk out of the lane's own private
--    array without ever showing it. So for every row outside the two licensed ones no
--    pair of rendered values reconstructs that row's `lowestCopper`.
--
-- 3. SELECTION IS SELECTION, NEVER A BATCH. The list's own selection chooses what
--    the queue works through next and orders nothing else; one confirmation cancels
--    one auction, and `[ Skip ]` records `task_skipped(player_skipped)` for one row.
--    No timer advances anything, and the cancel call sits inside the OnClick the
--    player generated.
--
-- 4. EVERY VALUE REGION IS CLEARED, NOT MERELY HIDDEN. A hidden FontString keeps the
--    last string it was given, and the fences here walk FRAMES rather than screens:
--    the detail's rows and the state view are cleared as they leave the screen. The
--    action bar's context line names the listing (item and count, never a figure)
--    only where the bar would otherwise leave its row 1 empty (`paintBarContext`),
--    and is cleared through `SetContext(nil)` everywhere else.
--
-- 5. TWO MOUNTS, ONE STATE. The surface registers as a shell SECTION and as a dock
--    SURFACE over one module-level selection, and only the VISIBLE mount arms — or is
--    painted at all: a hidden mount is marked dirty and repainted when it shows.
--
-- 6. NO BLIZZARD-OWNED FRAME IS TOUCHED. Every frame here is built under the
--    container this surface was handed.
--
-- 7. ONE MEASURED STACK, ONE ACTION BAR (spec 2026-09-22 sections 2.1, 2.4, 3.5).
--    The head (the kit's section header: the result, and how far the sweep got), the
--    list (the stack's one fill, with the section's own state view over its body when
--    it holds no rows), the armed listing's detail (its item and count, its prices
--    and the lowest's age, what cancelling costs) and the action bar are the children
--    of one `UI.Stack`: nothing sits on a hand-typed offset, so no state sentence
--    draws over the list and no press over the prices. The bar carries the primary
--    press, the scan press, the one Skip, and the outcome the lane observed — a cancel
--    the player made settles "Done" rather than turning "Not confirmed" ten seconds
--    later.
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

-- The foot of the stack under the list: the armed listing's two detail rows (its
-- item and count, then its prices and age), the action bar's two rows and the gaps
-- above each (8 + 40 + 4 + 48).
UI.CANCEL_SCAN_CONFIRM_HEIGHT = 100

-- One detail row's height.
UI.CANCEL_SCAN_DETAIL_HEIGHT = 20

-- The dock's companion content width (spec 2026-09-22 section 2.8), for a compact
-- mount where the dock has not published its own `UI.DOCK_COMPACT_CONTENT_WIDTH`.
UI.CANCEL_SCAN_COMPACT_WIDTH = 356

-- What a standing difference adds to the action bar: one field row of the diff panel.
-- The panel has no head row of its own here (the stop's one review press is the
-- primary and its one skip the bar's Skip, cancel-9), and the 20 units its head took
-- pay for the detail's third row, the cost of cancelling (cancel-6).
UI.CANCEL_SCAN_DIFF_RESERVE = 20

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
    return label("AUC_CANCEL_NOTHING", "None of your listings is undercut.")
end

function TEXT.noListings()
    return label("AUC_CANCEL_NO_LISTINGS",
        "You have nothing listed here. Post from your"
        .. " bags on the Auctioning tab, then scan.")
end

function TEXT.unscanned()
    return label("AUC_CANCEL_UNSCANNED",
        "Press Scan my auctions to check your listings against the market.")
end

-- THE HEAD STATES THE RESULT (cancel-5). Where the host already names the section (the
-- dock's tab, the legacy tab's sub-tab) the head's title is what the scan found, not
-- the section's name a third time.
function TEXT.headCount(count)
    return BBB.FormatLabel("AUC_CANCEL_SELECTED", "%d to cancel", count)
end

function TEXT.headNone()
    return label("AUC_CANCEL_HEAD_NONE", "Nothing to cancel")
end

-- The state view's titles and next steps, one per state that shows no rows (cancel-10):
-- what this is, why, and what to do next, each a sentence of its own.
function TEXT.unscannedTitle()
    return label("AUC_CANCEL_TITLE_UNSCANNED", "Not checked yet")
end

function TEXT.noListingsTitle()
    return label("AUC_CANCEL_TITLE_NO_LISTINGS", "Nothing listed")
end

function TEXT.noListingsNext()
    return label("AUC_CANCEL_NO_LISTINGS_NEXT",
        "Post from your bags on the Auctioning tab, then scan them here.")
end

function TEXT.wrongScopeTitle()
    return label("AUC_CANCEL_TITLE_WRONG_SCOPE", "Not for this character")
end

function TEXT.offTitle()
    return label("AUC_CANCEL_TITLE_OFF", "Switched off")
end

function TEXT.closedNext()
    return label("AUC_CANCEL_CLOSED_NEXT",
        "Visit an auctioneer, then press Scan my auctions.")
end

-- The cancel tasks a task list holds for this character, as a count and nothing else:
-- the section works the player's own listings without one, so it never reads as
-- waiting for a list.
function TEXT.tasksWaiting(count)
    if count == 1 then
        return BBB.FormatLabel("AUC_CANCEL_TASKS_WAITING_ONE",
            "%d cancel task on your task list is waiting.", count)
    end
    return BBB.FormatLabel("AUC_CANCEL_TASKS_WAITING",
        "%d cancel tasks on your task list are waiting.", count)
end

function TEXT.rescanNext()
    return label("AUC_CANCEL_RESCAN_NEXT", "Press Rescan to check again.")
end

-- The bar's title while a sweep runs: "Waiting for the game" read as a sweep that was
-- stuck (cancel-4). The wait titles stay for a held press and a search past the bound.
function TEXT.scanningTitle()
    return label("AUC_CANCEL_BAR_SCANNING", "Scanning")
end

-- What cancelling costs, as a labelled figure beside the other two (cancel-6): the
-- modern house's fee in money, the legacy house's in words, because the deposit paid
-- is not readable back from an owned row.
function TEXT.costLabel()
    return label("AUC_CANCEL_COST_LABEL", "Cancel fee")
end

function TEXT.costBid()
    return label("AUC_CANCEL_COST_BID", "this auction has a bid")
end

function TEXT.costDeposit()
    return label("AUC_CANCEL_COST_DEPOSIT", "your deposit")
end

-- The bar's fragment while the player's own listings are read, spliced after its title
-- ("Waiting for the game: reading your auctions."). A KEY OF ITS OWN: the Auctioning
-- section's AUC_STATE_READING is a sentence pane 1 draws on a line of its own, and one
-- key cannot open on a capital there and keep its lower case after this bar's colon.
function TEXT.reading()
    return label("AUC_CANCEL_READING", "reading your auctions.")
end

-- The working view's title while a sweep checks the listings against the market.
function TEXT.checkingTitle()
    return label("AUC_CANCEL_TITLE_SCANNING", "Checking your listings")
end

-- The title of the read that comes before it: the shell's own word for a read
-- (`UI.StateModel`, Window.lua), asked for at the draw so this section follows it and
-- mints no second spelling. Without the shell the sweep's title stands in.
function TEXT.readingTitle()
    if type(UI.StateModel) == "function" then
        local ok, model = pcall(UI.StateModel, "loading", SECTION_ID)
        if ok and type(model) == "table" and type(model.titleResolver) == "function" then
            local fine, text = pcall(model.titleResolver)
            if fine and type(text) == "string" and text ~= "" then return text end
        end
    end
    return TEXT.checkingTitle()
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
        "cancelled; the item comes back to you in the mail.")
end

-- The same, NAMING THE LISTING IT CANCELLED: the press hands on to the next proposal
-- while the bar still says the last cancel is done, so "cancelled" under the next
-- listing's name and count read as that listing having gone.
function TEXT.doneNamed(name, count)
    return BBB.FormatLabel("AUC_CANCEL_DONE_NAMED",
        "cancelled %s ×%d, which comes back to you in the mail.", name, count)
end

-- An item the client has not named yet, in the sentence above.
function TEXT.itemFallback(itemId)
    return BBB.FormatLabel("AUC_CANCEL_ITEM_FALLBACK", "Item %d", itemId)
end

-- A Rescan the shared search rule refused while checked rows are on screen: the rows
-- stay armed, and the bar says why the press did not scan again.
function TEXT.rescanRefusedTitle()
    return label("AUC_CANCEL_RESCAN_REFUSED_TITLE", "Rescan did not run")
end

-- A queue the player's own cancels emptied: every listing the scan checked is
-- cancelled or gone. "Nothing here yet" over "scanned 0 of 4" read as a scan that
-- never checked anything.
function TEXT.clearedTitle()
    return label("AUC_CANCEL_TITLE_CLEARED", "Nothing left to cancel")
end

function TEXT.cleared()
    return label("AUC_CANCEL_CLEARED",
        "The listings this scan checked are cancelled or gone.")
end

-- A legacy row "Check the new numbers" could not find again on the owner list: it is
-- never pointed at another listing, so the way on is a rescan.
function TEXT.moved()
    return label("AUC_CANCEL_MOVED_RESCAN",
        "that listing moved on your list, so press Rescan to check it again.")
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
-- clauses, and a narrow cell that cut one short would say half of a reason. The two
-- words pane 1 of the auctioning section already shows for the same two verdicts are
-- the same keys here, so one listing reads the same in both sections. SHORT ON
-- PURPOSE (flags-1): the column is as wide as its widest word, and every unit it
-- takes is a unit the item name in the 356-unit dock does not get.
local VERDICT_WORD = {
    propose = function() return label("AUC_OWNED_UNDERCUT", "Undercut") end,
    expiring = function() return label("AUC_OWNED_EXPIRING", "Expiring") end,
    top_listed = function() return label("AUC_OWNED_LOWEST", "Lowest") end,
    within_threshold = function() return label("AUC_VERDICT_CLOSE", "Near lowest") end,
    above_min = function() return label("AUC_VERDICT_AT_FLOOR", "At min price") end,
    not_expiring = function() return label("AUC_VERDICT_NOT_EXPIRING", "Not expiring") end,
    unavailable = function() return label("AUC_VERDICT_UNCHECKED", "Unchecked") end,
    skipped = function() return label("AUC_CANCEL_SKIPPED", "Left alone") end,
    moved = function() return label("AUC_CANCEL_MOVED", "Moved") end,
}

local VERDICT_BADGE = {
    propose = { "warn", "AUC_OWNED_UNDERCUT", "Undercut" },
    expiring = { "warn", "AUC_OWNED_EXPIRING", "Expiring" },
    top_listed = { "ok", "AUC_OWNED_LOWEST", "Lowest" },
    within_threshold = { "muted", "AUC_VERDICT_CLOSE", "Near lowest" },
    above_min = { "muted", "AUC_VERDICT_AT_FLOOR", "At min price" },
    not_expiring = { "muted", "AUC_VERDICT_NOT_EXPIRING", "Not expiring" },
    -- MUTED, as pane 1 of the Auctioning section draws the same word: a listing the
    -- sweep could not check is a gap in the reading, not a fault the player caused.
    unavailable = { "muted", "AUC_VERDICT_UNCHECKED", "Unchecked" },
    skipped = { "muted", "AUC_CANCEL_SKIPPED", "Left alone" },
    moved = { "muted", "AUC_CANCEL_MOVED", "Moved" },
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
    if model.moved then return "moved" end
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

-- How many listings the player cancelled on this visit, for the head.
local function cancelledText(count)
    return BBB.FormatLabel("AUC_CANCEL_CANCELLED_COUNT", "%d cancelled", count)
end

-- How old the licensed lowest is, in the ONE age formatter every age in the addon
-- takes (BBB.AgeAgoText, Constants.lua): "just now" under a minute, then the client's
-- own unit letters. The verb stays, so the age still reads as the lowest's reading
-- rather than as the cost beside it.
local function ageWords(seconds)
    local n = math.floor(tonumber(seconds) or 0)
    if n < 0 then n = 0 end
    if type(BBB.AgeAgoText) == "function" then
        local ok, text = pcall(BBB.AgeAgoText, n)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return BBB.FormatLabel("UI_AGE_AGO", "%s ago", tostring(n))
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

-- A SHARED FRAGMENT DRAWN AS A SENTENCE OF ITS OWN. The lane's, the coordinator's and
-- the choke's refusal words are written lower case and unstopped, because the bar
-- splices them after its title ("Not done: open the auction house first"); the state
-- view draws them on a line of their own, where they open on a capital and end on a
-- full stop. Raised at the draw, never in the copy, through the kit's one raise
-- (`UI.OpenOnCapital`, the tooltip reason line's): an ASCII letter, a Latin-1 accented
-- one and a Cyrillic one, which covers every language this addon ships.
local function asSentence(text)
    if type(text) ~= "string" or text == "" then return text end
    if type(UI.OpenOnCapital) == "function" then
        local ok, raised = pcall(UI.OpenOnCapital, text)
        if ok and type(raised) == "string" then text = raised end
    end
    local last = text:sub(-1)
    if last ~= "." and last ~= "!" and last ~= "?" then text = text .. "." end
    return text
end

-- ONE PROBE PER FACE, for the widths this file measures before the client lays a
-- region out (a column's widest word, a line's natural width beside the room it has).
-- A probe label is written through a resolver that reads one file-level slot, so no
-- closure is built per measurement. Grouped in one table: the main chunk's locals are
-- a counted budget.
local probe = { host = nil, labels = {}, text = "" }
local function probeText() return probe.text end

local function textWidthIn(font, text)
    if type(text) ~= "string" or text == "" then return 0 end
    if probe.host == nil then
        probe.host = false
        local create = _G.CreateFrame
        if type(create) == "function" then
            local ok, host = pcall(create, "Frame")
            if ok and type(host) == "table" then
                call(host, "Hide")
                probe.host = host
            end
        end
    end
    if not probe.host then return 0 end
    local region = probe.labels[font]
    if region == nil then
        region = UI.Label(probe.host, { font = font }) or false
        probe.labels[font] = region
    end
    if not region then return 0 end
    probe.text = text
    region:SetResolver(probeText)
    probe.text = ""
    return UI.TextWidth(region, 0)
end

-- The widest of a set of resolver words, in the face they render in, as the word
-- itself: what a list column's `sample` answers.
local function widestWord(words, font)
    local best, bestWidth = "", -1
    for _, word in pairs(words) do
        local ok, text = pcall(word)
        if ok and type(text) == "string" then
            local w = textWidthIn(font, text)
            if w > bestWidth then best, bestWidth = text, w end
        end
    end
    return best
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
-- How the last cancel a press made ENDED, as the press reported it. Only a confirmed
-- ending hands the press on to the next proposal: a failure or an unknown stays on the
-- bar, in its own words, until the player moves on. A confirmed ending also carries
-- the item and the count the lane observed going (`itemId`, `count`), which the bar's
-- "Done" names.
local lastEnding = nil
-- A press whose stop came down, and the listing that stop was about: the next listing
-- the press is armed on after it is one the player has not been shown armed, and it
-- acts only once it has stood on screen (`UI.CONFIRM_SETTLE_SECONDS`, the press
-- context's `shownAt`). { press, from, index, at } — `index` and `at` once it is armed.
local afterStop = nil
-- Whether the player's last Rescan press started nothing while checked rows were on
-- screen: the bar says why until the player does something else.
local rescanRefused = false
-- The sweep search a repaint is already booked for at the stall bound, so a search the
-- game holds is said without anything polling (CancelScanState).
local stallBooked = nil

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

    -- A sweep in flight is SCANNING whatever the pacer says: its own query shuts the
    -- gate after every search and the sweep waits that out itself (AHCancel.lua
    -- awaitGate), so asking the pacer here painted a healthy sweep "the auction house
    -- is throttling — waiting for a turn" for most of its run, which reads as stuck.
    -- UNTIL A SEARCH HAS WAITED PAST THE BOUND (BBB.AH_CANCEL_SEARCH_STALL): the modern
    -- gate reopens on a client event, and a client that never sent it held the section
    -- on "checking the market" for as long as the player waited. Past the bound the
    -- gate is somebody else's traffic or the game's, and the section says so; the
    -- sweep still resumes the moment the gate reopens, and Stop is on the bar.
    local state = lane
    if state.running == true then
        local stall = tonumber(BBB.AH_CANCEL_SEARCH_STALL) or 10
        if ready ~= true and reason == "throttled"
            and (tonumber(state.searchWait) or 0) >= stall then
            return "throttled"
        end
        return "scanning"
    end
    if ready ~= true and reason == "throttled" then return "throttled" end
    -- With no plan task in scope the section works the player's own listings: it
    -- reads them first, and with nothing listed there is nothing to scan.
    if #scoped == 0 and state.taskUid == nil then
        local listed = listedCount()
        if listed == nil then return "reading" end
        if listed == 0 then return #all > 0 and "wrong_scope" or "no_listings" end
    end
    local why = state.reason
    if why == "owned_stale" or why == "visit_query" then return "reading" end
    local rows = queueRows()
    -- A sweep the visit's searches or the game's gate cut short still found what it
    -- found: its checked rows are shown and armed, and the head says how far it got.
    -- Showing none of them left every proposal it had reached unreachable.
    if (why == "budget_spent" or why == "throttled") and #rows > 0 then
        return "partial_scan"
    end
    if why == "budget_spent" then return "budget_spent" end
    if why == "throttled" then return "throttled" end
    if why == "adapter_disabled" then return "adapter_disabled" end
    if why == "adapter_unsupported" then return "adapter_unsupported" end

    -- A lane that threw its queue away after a cancel said so with this word, and an
    -- empty queue after one was a sweep to run again. The lane now keeps the queue (it
    -- finds each row again after a cancel), so the word is only ever an older state.
    if #rows == 0 and why == "rescan_required" then return "rescan" end
    -- A sweep that YIELDED its search to another (a purchase, a post, the player's
    -- own focus) before it checked anything: the press is what to do, not a claim
    -- that nothing is undercut. With rows checked it is a partial scan like any other.
    if #rows == 0 and ask("AHSearchPreempted", why) == true then return "unscanned" end
    -- A press that started nothing at all (a refusal no state above names): the press
    -- is still what to do, and the empty view says why this one did not run
    -- (stateResolver) rather than claiming nothing is undercut.
    if #rows == 0 and state.startRefused == true then return "unscanned" end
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
    if at ~= selected then
        standDownPresses()
        rescanRefused = false
    end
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
    lastEnding = nil
    afterStop = nil
    standDownPresses()
    local started, reason = ask("AHCancelScanStart", uid)
    -- A press the lane refused over rows it had already checked leaves those rows on
    -- screen and armed (AHCancel.lua's state keeps the finished sweep's reason), so the
    -- section's own state says nothing about it: the bar does (paintView).
    rescanRefused = started ~= true and #queueRows() > 0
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
    rescanRefused = false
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
-- market's lowest and the count — both of which the armed listing's detail still
-- carries, and the count rides each row's icon once its column has gone
-- (`paintIconCount`). The player's own price and the verdict never drop: they are
-- what the list is for. Money columns take the one measured money width (A8-5).
--
-- A word column after a figure keeps a LEAD (`UI.LIST_FIGURE_LEAD`, which the list
-- gives every column that does not declare `lead = false`): the market's lowest ends
-- flush right and the time left starts flush left, and at the shared 4-px gap the
-- muted dash of an unlicensed lowest and "2 – 12 h" read as a negative range. The
-- verdict keeps the lead too, wherever a figure stands before it: in the 356-px dock
-- the time left and the market's lowest drop, the verdict moves up beside the
-- player's own price, and the lead keeps "Your price" and "Reason" from reading as one
-- heading (design-11). Beside the time left it keeps the plain gap.
--
-- THE TWO WORD COLUMNS ARE AS WIDE AS THEIR WIDEST WORD (`sample`, measured by the
-- list in the cell's own face, again on a scale broadcast), never a hand-typed width:
-- a fixed 110-unit verdict column held "undercut" in 44 and cut every longer item name
-- in the dock (flags-1), and a fixed 82-unit time left cut "under 30 min" in a longer
-- translation. The declared width is each one's floor. Measured over EVERY word, not
-- the queue's, so the columns do not move between two refreshes.
local COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 100,
      sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 40, priority = 2,
      sortable = false, justify = "RIGHT" },
    { key = "yourPrice", cell = "money", titleKey = "AUC_COL_YOUR_PRICE",
      titleFallback = "Your price", sortable = false },
    { key = "lowest", cell = "money", titleKey = "AUC_COL_LOWEST",
      titleFallback = "Lowest", priority = 3, sortable = false },
    { key = "timeLeft", cell = "text", titleId = "TIME_LEFT", width = 60, priority = 4,
      sortable = false, lead = true,
      sample = function() return widestWord(TIME_LEFT_TEXT, "body") end },
    { key = "verdict", cell = "badge", titleId = "REASON", width = 48,
      sortable = false,
      sample = function() return widestWord(VERDICT_WORD, "body") end },
}

-- The list's own horizontal rhythm over the declared columns at their widest: what
-- the section asks for where nothing has told it to be compact. The LIST'S OWN
-- arithmetic (`UI.ListDeclaredWidth`: every sampled column measured as the list
-- measures it, the leads, the gutters and the scrollbar), so this section and the
-- list it sizes cannot come to disagree about one column (R9). It held a copy of the
-- sample measure and of that sum. The compact column's width is the floor for a build
-- without the list.
local function declaredListWidth(columns)
    if type(UI.ListDeclaredWidth) == "function" then
        local ok, width = pcall(UI.ListDeclaredWidth, columns)
        if ok and type(width) == "number" and width == width and width > 0 then
            return width
        end
    end
    return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.CANCEL_SCAN_COMPACT_WIDTH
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

-- THE STACK'S COUNT ON ITS ICON, where the list has no room for the Qty column (the
-- 356-unit dock drops it): two stacks of one item at one price read as one row twice
-- without it (cancel-3). The client's own bag idiom, a count in the icon's corner,
-- costs the name none of its width, and a stack of one carries no count, as a bag
-- slot's does not. Built once per pooled cell and latched on the count, so a re-bind
-- of an unchanged row costs nothing.
local function paintIconCount(cell, count)
    local n = tonumber(count)
    if n ~= nil then n = math.floor(n) end
    if n ~= nil and n <= 1 then n = nil end
    if cell._cancelCountSet and cell._cancelCount == n then return end
    cell._cancelCountSet, cell._cancelCount = true, n
    local region = cell.countText
    if region == nil then
        if n == nil then return end
        -- The number face a bag slot's count is drawn in, with a dark shadow under it
        -- so pale item art does not wash a near-white count out (the theme clears the
        -- face's outline, so the shadow does that work). Its foot sits a unit up the
        -- icon: the number face's line box is taller than its digits, and anchored flush
        -- it hung a unit under the row.
        region = UI.Label(cell, { font = "num", color = "text.hi", justify = "RIGHT" })
        if region == nil then return end
        call(region, "SetShadowColor", 0, 0, 0, 1)
        call(region, "SetShadowOffset", 1, -1)
        call(region, "SetPoint", "BOTTOMRIGHT", cell.icon or cell,
            cell.icon and "BOTTOMRIGHT" or "BOTTOMLEFT", 0, 1)
        cell.countText = region
    end
    if n == nil then
        clearLabel(region)
        call(region, "Hide")
        return
    end
    setResolver(region, function() return tostring(n) end)
    call(region, "Show")
end

function provider:bind(row, index)
    local cells = row.cells
    local model = self.rows[index]
    if type(cells) ~= "table" or model == nil then return end
    if cells.item ~= nil and type(cells.item.SetItem) == "function" then
        cells.item:SetItem(model.itemId)
        local list = row._list
        local qtyShown = type(list) == "table" and type(list.ColumnShown) == "function"
            and list:ColumnShown("qty")
        paintIconCount(cells.item, (not qtyShown) and model.count or nil)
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
    if ROW_BEARING_STATES[BBB:CancelScanState()] then
        rows = queueRows()
        -- A selected listing that left the queue (the lane follows the player's own
        -- list, AHCancel.lua reconcileQueue) is no longer a choice: the press falls
        -- back to the queue's own next proposal rather than arming nothing.
        if selected ~= nil then
            local present = false
            for _, model in ipairs(rows) do
                if model.index == selected then present = true break end
            end
            if not present then selected = nil end
        end
    end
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
            -- A row the lane could not find again is never armed: its listing may be
            -- anywhere on the list, or gone (TEXT.moved says to rescan).
            if model.index == selected then return (not model.moved) and model or nil end
        end
        return nil
    end
    for _, model in ipairs(rows) do
        if model.verdict == "propose" and not model.moved
            and not BBB:CancelScanIsSkipped(model.index) then
            return model
        end
    end
    return nil
end

-- Whether the player's selection is a row the lane could not find again.
local function selectedMoved()
    if selected == nil then return false end
    for _, model in ipairs(provider.rows) do
        if model.index == selected then return model.moved == true end
    end
    return false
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

-- A STOP IS ABOUT THE LISTING IT STOPPED ON. While a bar's press shows one, the list's
-- highlight, the bar's item and the detail stay on that row, or on nothing once it has
-- left the queue: the queue's next proposal, drawn under "that listing is no longer
-- there", read as the listing the stop meant (round 4, 2026-09-29). Answers whether the
-- press stands on a stop, and the row it is about.
local function reviewedRow(bar)
    local press = type(bar) == "table" and bar.cancel or nil
    local ctx = call(press, "Phase") == "review" and call(press, "Context") or nil
    local index = type(ctx) == "table" and ctx.index or nil
    if index == nil then return false, nil end
    for _, model in ipairs(provider.rows) do
        if model.index == index then return true, model end
    end
    return true, nil
end

-- `[ Skip ]` on the bar leaves the ARMED listing alone: the player's selection where
-- they made one, the queue's own first proposal where they did not. Skipping by the
-- selection alone did nothing at all over the default proposal, which is the row the
-- bar was showing.
--
-- A STOP'S SKIP ("Skip this task") leaves the stopped listing alone and takes the stop
-- down; a stop about a listing that has left the queue has nothing to record, and the
-- queue moves on at the next paint. It used to skip whatever the queue would arm next,
-- and left the stop standing over the row it skipped (round 4). The listing the queue
-- moves on to acts only once it has stood on screen (settleFor).
local function skipArmed(view)
    local reviewing, model = reviewedRow(type(view) == "table" and view.bar or nil)
    if not reviewing then model = armableRow() end
    if reviewing then standDownPresses() end
    if model == nil then
        if reviewing then scheduleRefresh() end
        return false
    end
    -- The bar's own Skip hands the press on too: the next proposal arms a frame later
    -- on the spot the player just clicked, so it waits out the dwell (settleFor). A
    -- stop's Skip already carries the marker its stop left.
    local press = type(view) == "table" and type(view.bar) == "table" and view.bar.cancel or nil
    if not reviewing and press ~= nil then
        afterStop = { press = press, from = model.index, keepFrom = true }
    end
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
-- learns the window closed on the attempt a press made. The lane numbers each one, so
-- two identical stacks cancelled one after the other are two outcomes; a record with
-- every field the same is read as no news, which leaves the press to its own pending
-- deadline: the safe direction.
local OUTCOME_FIELDS = { "serial", "outcome", "reasonCode", "basis", "taskUid", "itemId",
    "count", "totalCopper", "cancelCostCopper", "refundedDepositCopper" }

local function sameOutcome(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for _, key in ipairs(OUTCOME_FIELDS) do
        if a[key] ~= b[key] then return false end
    end
    return true
end

-- "CHECK THE NEW NUMBERS": the player takes the numbers a stop showed
-- (AHCancelAcceptNumbers, handed the stop's own difference). The list is read again,
-- and the row's record and its shown figures both become the ones the stop showed, so
-- the next press — a separate click — is the player agreeing to the numbers on screen,
-- and it still proves every one of them again inside its own click.
--
-- IT IS THE STOPPED PRESS'S OWN NEXT CLICK (UI.ConfirmButton `onReview`). Its caption
-- was "Review this action" and its click re-ran a path whose record the stop had left
-- unchanged, so it stopped on the same difference, press after press, on both houses
-- (round-2 review, 2026-09-29).
--
-- IT NEVER ARMS A LISTING THE PLAYER HAS NOT SEEN (round 4). Answers a difference for
-- the press to stop on, or nil once it has acted:
--   * cells that moved again since the stop was drawn (a second bid) are not taken:
--     the press stops on them, and its next click checks those;
--   * the reviewed listing left the list: the press stops on "that listing is no longer
--     there", armed on nothing, under "Show the next listing", and its next click hands
--     the queue on — to be armed by the next paint, never inside the click that saw it
--     gone, and acting only once it has stood on screen (settleFor);
--   * the numbers taken: the press stays on the row the player reviewed, whatever the
--     new numbers do to its rank (a press armed on the queue's default moved to
--     whichever proposal now led, and the next click cancelled a listing nobody
--     reviewed), and a legacy row the list no longer accounts for stays selected,
--     unarmed, with the sentence that says to rescan (TEXT.moved).
local function takeNewNumbers(index, diff)
    rescanRefused = false
    local taken, why, again = ask("AHCancelAcceptNumbers", currentTaskUid(), index, diff)
    if taken ~= true and type(again) == "table" then return again end
    local told = type(diff) == "table" and diff.reason == "listing_gone"
    if taken ~= true and why == "listing_gone" and not told then
        return { reason = "listing_gone" }
    end
    standDownPresses()
    if index ~= nil and (taken == true or why == "listing_moved") then
        selectRow(index, false)
        return nil
    end
    scheduleRefresh()
    return nil
end

-- A PRESS HANDED ON AFTER A STOP ACTS ONLY ONCE THE PLAYER HAS SEEN IT ARMED. A stop
-- comes down on the player's own click — "Show the next listing" over a listing that
-- has left, "Skip this task" — and the paint arms the queue's next proposal one frame
-- later, on the very spot the player just clicked: the second click of a double-click
-- on the stop then cancelled a listing nobody had been shown armed (round-5 verifier,
-- 2026-09-29, 0.02 to 0.25 s apart on both houses). The instant that listing was first
-- armed rides the press context as `shownAt`, and `UI.ConfirmButton` lets a click act
-- only once the press has stood there UI.CONFIRM_SETTLE_SECONDS: a click before does
-- nothing, and no timer acts in its place. The listing the stop was about is not a
-- hand-on: the player was shown it armed before the stop, and its review is what the
-- stop asked for. Answers that instant, or nil.
local function settleFor(press, model, phase)
    local pending = afterStop
    if type(pending) ~= "table" or pending.press ~= press or model == nil then return nil end
    if phase == "review" then return nil end
    if pending.index == nil then
        if model.index == pending.from then
            -- After a stop, the listing the stop was about is the player's own review.
            -- After a cancel or the bar's Skip (`keepFrom`), a paint that still shows
            -- that listing is not a hand-on either, but the next listing still is.
            if not pending.keepFrom then afterStop = nil end
            return nil
        end
        pending.index, pending.at = model.index, beltNow()
    end
    if pending.index ~= model.index then
        afterStop = nil
        return nil
    end
    return pending.at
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
        -- A stop's next click takes the new numbers (takeNewNumbers) rather than
        -- re-running the cancel against the numbers the stop just refused.
        onReview = function(ctx, diff)
            return takeNewNumbers(type(ctx) == "table" and tonumber(ctx.index) or nil, diff)
        end,
        -- `attempted` opens the watch the paint settles from, remembering the lane's
        -- outcome as it stood; every ENDING is kept on the bar until the player moves
        -- on; a review is a stop the bar already shows, and it ends the last "Done".
        outcome = function(ctx, result)
            if result == "attempted" then
                afterStop = nil
                rescanRefused = false
                if call(press, "Mechanism") == "insecure-call" then
                    cancelWatch = { press = press, before = ask("AHCancelOutcome"),
                        index = type(ctx) == "table" and ctx.index or nil }
                end
                return
            end
            -- A stop is the player's next step: the last cancel's "Done" gives way to it
            -- and does not come back over the listing the stop was about. And whatever
            -- listing the press is armed on once the stop comes down, other than that
            -- one, has to stand on screen before it acts (settleFor).
            if result == "blocked" then
                lastEnding = nil
                afterStop = { press = press,
                    from = type(ctx) == "table" and ctx.index or nil }
                return
            end
            lastEnding = { press = press, result = result }
            -- A CONFIRMED cancel hands the press on to the next proposal the moment the
            -- lane settles, and the server's answer can land inside a double-click: the
            -- second click then cancelled a listing nobody had been shown armed (round-5
            -- verifier, 2026-09-29, all four flavors). The next listing waits out the
            -- same dwell a stop's hand-on does; the one just cancelled is not a hand-on.
            if result == "confirmed" then
                afterStop = { press = press, keepFrom = true,
                    from = type(ctx) == "table" and ctx.index or nil }
            end
            -- The widget's own deadline can beat the lane's window: an unknown on a
            -- watched press is reconciled against what the lane saw once it closes.
            if result == "unknown" and cancelWatch ~= nil and cancelWatch.press == press then
                cancelReconcile = { press = press, before = cancelWatch.before,
                    taskUid = type(ctx) == "table" and ctx.taskUid or nil, tries = 0 }
            end
            if cancelWatch ~= nil and cancelWatch.press == press then cancelWatch = nil end
            scheduleRefresh()
        end,
        -- THE LISTING IS PROVEN AGAINST THE CLIENT'S OWN LIST, READ AGAIN INSIDE THIS
        -- CLICK (`AHCancelIdentity`): by its auction id on the modern house, by its
        -- index and identity tuple on the legacy one. It used to be proven against the
        -- AGE of the last owned read, and refused anything past two seconds as "the
        -- game cannot say which listing that row is" — so a press made at a reading
        -- pace never cancelled, and "Check the new numbers" re-armed a window no
        -- player's next click landed in (owner report 2026-09-29). A listing that
        -- moved still stops the press, now with what moved.
        revalidate = function(ctx)
            local index = type(ctx) == "table" and ctx.index or nil
            local held, diff = ask("AHCancelIdentity", currentTaskUid(), index)
            if held ~= true then
                return false, type(diff) == "table" and diff or { reason = "identity_unprovable" }
            end
            local model = BBB:CancelScanArmable()
            if model == nil then return false, { reason = "listing_gone" } end
            if index ~= nil and model.index ~= index then
                return false, { reason = "listing_gone" }
            end
            return true
        end,
        -- A press past the confirmation belt stands stale over an owned read nobody
        -- refreshed. Its click asks the client for the list again, and the answer's
        -- own event re-arms the press on the new read: without this the stale press
        -- was a dead end until something else happened to read the list.
        onRefresh = function()
            ask("AHOwnedRead", { force = true })
            scheduleRefresh()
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

-- Why the last press started nothing, in the words of the homes the lane's own
-- comment names (the lane's, the coordinator's, the choke's — the order the
-- `/bbb cancelscan` arm reads them in), then the arm registry's for the choke's
-- arm-time words (`no_clock`), or nil. None of them is re-spelled here.
--
-- A NEUTRAL HOUSE FIRST. The choke refuses a task there with the scope's wire word,
-- and the lane keeps the cause beside it (`neutral_house`): the player is standing in
-- a goblin house, and Bridge's own sentence says so. And the arm registry answers
-- every word it does not own with its catch-all ("press the button again to try it"),
-- which at a house where the press can never work is a false instruction, so the
-- catch-all is not taken as an answer.
local REFUSAL_RESOLVERS = { "AHCancelRefusalText", "AHReadyText", "ActionReasonText",
    "ActionArmRefusalText" }

-- Would the scan press be refused at THIS house, before it is pressed and after? At a
-- NEUTRAL goblin house the plan's choke refuses every auction task (gate 4's fourth
-- answer, `neutral_house`), so a plan task's sweep cannot start there however often
-- the press is made. The lane's own task over the player's own listings passes no
-- scope gate (Bridge.lua `LocalActionTask`) and DOES run at a neutral house, so the
-- scanner's neutral reading alone answers nothing: the choke is asked about the task
-- the press would start, and only at a house that reads neutral (it hands out a copy
-- of the block it validates, which an ordinary house's paint has no reason to buy).
local function refusedAtThisHouse(lane)
    if lane.running == true then return false end
    if ask("IsNeutralAuctionHouse") ~= true then return false end
    local uid = currentTaskUid()
    if type(uid) ~= "string" or uid == BBB.AH_CANCEL_LOCAL_UID then return false end
    local choke = BBB.WorkflowActionTask
    if type(choke) ~= "function" then return false end
    local ok, block, _, _, cause = pcall(choke, BBB, uid)
    return ok and block == nil and cause == "neutral_house"
end

local function startRefusalText()
    local lane = laneState()
    local word = lane.startRefusal or lane.reason
    if lane.startRefused ~= true or type(word) ~= "string" then
        -- No press refused yet, at a house that refuses every press: said BEFORE the
        -- press, which stands greyed under the same words (paintView), rather than
        -- after a press the player was offered and could never make work.
        if not refusedAtThisHouse(lane) then return nil end
        word = "neutral_house"
    end
    if word == "neutral_house" then
        local text = ask("WorkflowNeutralHouseText")
        if type(text) == "string" and text ~= "" then return text end
    end
    -- The registry's catch-all, read the way it is produced: a word no registry owns.
    local catchAll = ask("ActionArmRefusalText", "\1")
    for _, resolver in ipairs(REFUSAL_RESOLVERS) do
        local text = ask(resolver, word)
        if type(text) == "string" and text ~= "" and text ~= catchAll then return text end
    end
    return nil
end

-- The sentence the action bar says for a state, resolved when the bar draws it.
local function stateResolver(state)
    if state == "no_listings" then return TEXT.noListings end
    if state == "unscanned" then
        return function() return startRefusalText() or TEXT.unscanned() end
    end
    if state == "wrong_scope" then return TEXT.wrongScope end
    if state == "empty" then
        return function()
            if (tonumber(laneState().cancelled) or 0) > 0 then return TEXT.cleared() end
            return TEXT.empty()
        end
    end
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

-- THE STATE VIEW, one model per state that shows no rows (cancel-10). Each says three
-- things in sentences of their own: what this is (the title), why (the reason), what
-- to do next. The sweep's own waits take the `working` view, with a bar that counts
-- where the sweep knows how far it has to go, instead of an empty list under a lone
-- mark (cancel-4); the bar under it moves only on the lane's own events. Built once:
-- every resolver reads the lane when the view draws it.
local function laneRefusal(word)
    return function() return asSentence(ask("AHCancelRefusalText", word) or "") end
end

local function clearedOrEmpty(cleared, empty)
    return function()
        if (tonumber(laneState().cancelled) or 0) > 0 then return cleared() end
        return empty()
    end
end

local STATE_MODELS = {
    ah_closed = { "empty", {
        titleResolver = function() return label("AUC_TITLE_CLOSED", "Auction house closed") end,
        becauseResolver = function()
            local _, scoped = cancelTasks()
            if #scoped > 0 then return TEXT.tasksWaiting(#scoped) end
            return ""
        end,
        nextResolver = TEXT.closedNext,
    } },
    no_listings = { "empty", {
        titleResolver = TEXT.noListingsTitle,
        nextResolver = TEXT.noListingsNext,
    } },
    wrong_scope = { "empty", {
        titleResolver = TEXT.wrongScopeTitle,
        becauseResolver = function() return asSentence(TEXT.wrongScope()) end,
    } },
    adapter_disabled = { "unsupported", {
        titleResolver = TEXT.offTitle,
        becauseResolver = laneRefusal("adapter_disabled"),
    } },
    adapter_unsupported = { "unsupported", {
        titleResolver = function()
            return label("UI_STATE_UNSUPPORTED_TITLE", "Not available in this version of WoW")
        end,
        becauseResolver = laneRefusal("adapter_unsupported"),
    } },
    in_combat = { "empty", {
        titleResolver = function() return UI.ActionTitle("combat") end,
        becauseResolver = function() return asSentence(UI.CombatText()) end,
    } },
    -- The waits: the bar says the sentence, so the view carries its title and the
    -- sweep's bar alone (BAR_SPEAKS).
    working = { "working", {
        titleResolver = TEXT.checkingTitle,
        progress = {},
    } },
    -- The player's own auctions being read before any press: a read, under the title
    -- every read in the window carries. "Checking your listings" over it gave way to
    -- "Not checked yet" the moment the list landed, two opposite claims a second apart;
    -- the bar says what is read. A press HELD for the list is the check the player
    -- asked for, already under way, and keeps the check's title (`paintState`).
    read = { "working", {
        titleResolver = TEXT.readingTitle,
        progress = {},
    } },
    -- A press that started nothing says why, and then no "press Scan my auctions":
    -- the refusal's own words say what to do (wait, or nothing at a neutral house).
    unscanned = { "empty", {
        titleResolver = TEXT.unscannedTitle,
        becauseResolver = function() return asSentence(startRefusalText() or "") end,
        nextResolver = function()
            if startRefusalText() ~= nil then return "" end
            return TEXT.unscanned()
        end,
    } },
    -- Searches spent before anything was checked, and the older "scan again" word: the
    -- bar says why and offers the press.
    stood = { "empty", {
        titleResolver = TEXT.unscannedTitle,
    } },
    empty = { "empty", {
        titleResolver = clearedOrEmpty(TEXT.clearedTitle, TEXT.headNone),
        becauseResolver = clearedOrEmpty(TEXT.cleared, TEXT.empty),
        nextResolver = clearedOrEmpty(TEXT.rescanNext, BLANK),
    } },
}

local STATE_MODEL_FOR = { reading = "read", scanning = "working", throttled = "working",
    budget_spent = "stood", rescan = "stood", partial_scan = "stood" }

-- The states whose sentence the ACTION BAR already says (paintView's state line).
local BAR_SPEAKS = { reading = true, scanning = true, throttled = true,
    budget_spent = true, rescan = true }

-- Paint the state view for a state that shows no rows, or clear and hide it.
local function paintState(view, state, lane)
    local stateView = type(view.pane) == "table" and view.pane.state or nil
    if type(stateView) ~= "table" then return false end
    local key = STATE_MODEL_FOR[state] or state
    if key == "read" and lane.pending == true then key = "working" end
    local entry = (not ROW_BEARING_STATES[state]) and STATE_MODELS[key] or nil
    if entry == nil then
        if view.stateShown ~= nil then
            view.stateShown = nil
            -- Cleared, not merely hidden (rule 4): a hidden view keeps its last words.
            stateView:Set("empty", nil)
        end
        call(stateView, "Hide")
        return false
    end
    local variant, model = entry[1], entry[2]
    if model.progress ~= nil then
        local total = tonumber(lane.total) or 0
        model.progress.done = total > 0 and (tonumber(lane.scanned) or 0) or nil
        model.progress.total = total > 0 and total or nil
    end
    view.stateShown = state
    stateView:Set(variant, model)
    call(stateView, "Show")
    return true
end

-- The proposals the player has not left alone: the head's count.
local function proposalCount()
    local count = 0
    for _, row in ipairs(provider.rows) do
        if row.verdict == "propose" and not row.moved
            and not BBB:CancelScanIsSkipped(row.index) then
            count = count + 1
        end
    end
    return count
end

local function buildView(container, host)
    local view = { container = container, host = host, mode = nil, dirty = true,
        headText = {} }
    local rowHeight = themeRow("nav", 24)
    local gutter = tonumber(UI.LIST_LEFT_GUTTER) or 8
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

    -- THE HEAD, the kit's one section header band. Where the host names the section
    -- already (the dock's tab, the legacy tab's sub-tab) its title is the scan's result
    -- ("3 to cancel"); in the window, the section's name, with the result first in its
    -- meta line (cancel-5). The counts take the line under the title where they do not
    -- fit beside it (`paintHead`).
    --
    -- THE ROW IS HELD while the head has no words (`keepRow`, R6). The dock's head
    -- speaks only once a sweep has a result, so it used to come and go with the state:
    -- the list under it moved a row down as the first count arrived and back up when
    -- the visit's state lost it. Held, the list stands where it is through a sweep.
    local head = UI.SectionHeader(stackHost, { keepRow = true })
    view.head = head
    if head ~= nil then
        view.headTitleFn = function() return view.headText.title or "" end
        view.headMetaFn = function() return view.headText.meta or "" end
    end

    -- The section is one PANE: its list, reached from the container through the one
    -- handle the fences follow.
    local pane = UI.Frame(stackHost, {})
    if pane == nil then return nil end
    view.pane = pane
    container.pane = pane
    -- The head's two lines are reached through the pane, the one handle the fences
    -- follow, and through no second path: a region a walk could reach two ways would
    -- be recorded under whichever it met first.
    pane.title = head and head.title or nil
    pane.progress = head and head.meta or nil

    -- An EMPTY model is the stated choice the list's contract asks for: the section's
    -- own state view stands in for the rows (`pane.state`), with the states' own
    -- titles, reasons, next steps and the sweep's working bar.
    pane.list = UI.List(pane, {
        height = UI.CANCEL_SCAN_LIST_HEIGHT,
        emptyState = {},
        point = {
            { "TOPLEFT", pane, "TOPLEFT", 0, 0 },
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
    -- The state view over the list's body, in place of the rows. A child of the body,
    -- so it draws over the body's ground.
    local body = pane.list and pane.list.body or pane.list or pane
    pane.state = UI.StateView(body, {
        placement = "center",
        point = { { "TOPLEFT", body, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0 } },
    })
    call(pane.state, "Hide")
    -- THE STACK'S FILL: the pane takes the height the head and the foot leave.
    function pane:SetListSize(width, height)
        local h = tonumber(height)
        if h ~= nil then call(self, "SetHeight", h) end
        if self.list ~= nil and h ~= nil then
            call(self.list, "SetListSize", width, h)
        end
    end

    -- THE ARMED LISTING'S DETAIL, on the list's grid (inset by the list's own gutter,
    -- so its item stands under the Item column) in every mount (cancel-11):
    --
    --   row 1  the armed listing: its item and its count, labelled. It used to ride the
    --          bar's context line in the wide mounts, BELOW the prices it owns, with its
    --          count unlabelled; the item now leads, as spec 3.5's wireframe has it.
    --   row 2  the player's own price and the market's lowest, each labelled, and how
    --          old the lowest is: the age decision 1 requires beside it.
    --   row 3  what cancelling costs, as a labelled figure, where it does not fit at the
    --          end of row 2 (the 356-unit dock): it is never squeezed into the age's
    --          line, a stop included (cancel-6).
    local row = UI.CANCEL_SCAN_DETAIL_HEIGHT
    local detail = UI.Frame(stackHost, { height = 2 * row })
    view.detail = detail
    pane.detail = detail
    if detail ~= nil then
        detail.qty = UI.Label(detail, {
            font = "small", color = "text.hi",
            point = { "RIGHT", detail, "TOPRIGHT", -gutter, -row / 2 },
        })
        detail.qtyLabel = UI.Label(detail, {
            font = "small", color = "text.mid",
            point = { "RIGHT", detail.qty or detail, detail.qty and "LEFT" or "TOPRIGHT",
                -themeSpace("sm", 4), 0 },
        })
        detail.item = UI.ItemCell(detail, {
            size = themeRow("compact", 16), interactive = false, mouse = false,
            point = {
                { "LEFT", detail, "TOPLEFT", gutter, -row / 2 },
                { "RIGHT", detail.qtyLabel or detail, detail.qtyLabel and "LEFT" or "TOPRIGHT",
                    -themeSpace("md", 8), 0 },
            },
        })
        -- The two figures are sized to their own text rather than to the measured
        -- column width: this is a line, not a table, and a cell reserving room for the
        -- widest money string would push the second figure off a 356-px dock.
        detail.yourPriceLabel = UI.Label(detail, {
            font = "small", color = "text.mid",
            point = { "LEFT", detail, "TOPLEFT", gutter, -1.5 * row },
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
                { "RIGHT", detail, "TOPRIGHT", -gutter, -1.5 * row },
            },
        })
        detail.costLabel = UI.Label(detail, { font = "small", color = "text.mid" })
        detail.cost = UI.MoneyText(detail, { mode = "table", justify = "LEFT" })
        detail.costNote = UI.TextBlock(detail, {
            maxLines = 1, font = "small", color = "text.mid",
        })
        call(detail, "Hide")
    end

    -- The action bar. A stop's ONE review press is the primary itself, captioned
    -- "Check the new numbers" (takeNewNumbers), and its ONE skip is the bar's own
    -- Skip: the bar's difference panel offers no press of its own (no `onSkip`), so a
    -- stop never shows "Skip this task" beside "Skip" for one act, and a stop that
    -- moved no field draws no empty panel (cancel-9).
    local bar = UI.ActionBar(stackHost, { family = "cancel" })
    view.bar = bar
    pane.confirm = bar
    if bar ~= nil then
        local slots = type(bar.slots) == "table" and bar.slots or {}
        -- Two real affordances, both plain `UI.Button`s: a rescan is search and
        -- ranking, which the assisted-execution boundary makes automatic, and a skip
        -- records that the player left a listing alone. Neither is economically
        -- consequential, so a confirmation shape over either would read as a second
        -- cancel affordance. The scan press is as wide as the widest of its three words
        -- (paintScanPress), so it neither cuts one nor jumps between them; Skip is as
        -- wide as its own.
        bar.rescan = UI.Button(slots.secondary or bar, {
            kind = "secondary", width = 120,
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
            kind = "ghost", fit = true,
            key = "UI_BTN_SKIP", fallback = "Skip",
            onClick = function() skipArmed(view) end,
        })
        call(bar.skip, "Refresh")
        call(bar.skip, "Hide")
        mountCancelConfirm(view)
    end

    if head ~= nil then stack:Add(head, { measure = true }) end
    view.listSpec = { fill = true, min = UI.CANCEL_SCAN_LIST_HEIGHT, gap = "sm" }
    stack:Add(pane, view.listSpec)
    if detail ~= nil then
        view.detailSpec = { height = 2 * row, gap = "md" }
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

-- The width the stack lays its children out at, or nil before the client laid it out.
local function innerWidth(view)
    local stack = view.stack
    local w = type(stack) == "table" and tonumber(stack:Width()) or nil
    if w == nil or w <= 0 then return nil end
    return w
end

-- The head: its title and its meta, laid out beside each other or the meta under the
-- title where the two do not fit on one line (the shape Auctioning.lua's
-- `fitQueueHead` gives pane 2's counters): a meta cut to "…56 sear…" said nothing, and
-- the title keeps its whole words. Re-laid only when a word or the shape moved.
-- The head's type step, by mount (final review design-8). In the window the head
-- names the SECTION, at the title step every section header there takes. In a dock or
-- the legacy sub-tab the host's own tab names the section, and the head's title is the
-- scan's count ("4 to cancel"): a heading under that tab, at the head step, as
-- Auctioning's "My auctions" beside it is. At the title step it was the largest text
-- in the 356-unit dock.
local function headFont(view)
    return view.mode ~= nil and "head" or "title"
end

-- Put the head's title on its step for the view's mount. Through the theme's own door
-- (`Theme.applyFont`), which keeps the region in its registry so a scale broadcast
-- re-dresses it at the step it asked for.
local function applyHeadFont(view)
    local head = view.head
    local region = type(head) == "table" and head.title or nil
    local theme = UI.Theme
    if region == nil or type(theme) ~= "table" or type(theme.applyFont) ~= "function" then
        return false
    end
    local font = headFont(view)
    if view.headFont == font then return false end
    view.headFont = font
    pcall(theme.applyFont, region, font)
    return true
end

local function paintHead(view, title, meta)
    local head = view.head
    if type(head) ~= "table" then return false end
    title, meta = title or "", meta or ""
    local under = false
    local band = innerWidth(view)
    if title ~= "" and meta ~= "" and band ~= nil then
        -- Whole units, as the band bounds its meta, and one to spare: a title that
        -- fits by a fraction is drawn cut by the band's rounding. Measured in the
        -- step it is drawn in.
        under = math.ceil(textWidthIn(headFont(view), title)) + themeSpace("md", 8)
            + math.ceil(textWidthIn("small", meta)) + 1 > band
    end
    local text = view.headText
    if text.title == title and text.meta == meta and text.under == under then
        return false
    end
    text.title, text.meta, text.under = title, meta, under
    -- Shown with or without words: an empty head holds its row (`keepRow`).
    call(head, "Show")
    head:SetTitleResolver(view.headTitleFn)
    head:SetMeta((not under) and view.headMetaFn or nil)
    head:SetHint(under and view.headMetaFn or nil)
    -- The handle the harness reads the progress from follows the line that carries it.
    if type(view.pane) == "table" then
        view.pane.progress = under and head.hint or head.meta
    end
    return true
end

-- The detail's rows: two, a third where the cost of cancelling has one of its own,
-- one where a stop stands on a listing that has left (its item and count alone).
local function detailHeight(rows)
    return (tonumber(rows) or 2) * UI.CANCEL_SCAN_DETAIL_HEIGHT
end

local function applyDetailHeight(view)
    if type(view.detailSpec) ~= "table" then return false end
    local height = detailHeight(view.detailRows)
    if view.detailSpec.height == height then return false end
    view.detailSpec.height = height
    return true
end

-- Where the cost goes: at the end of the price row, right-aligned, when the whole row
-- fits the detail's width, else on a row of its own under it. Re-anchored only when
-- the place moved.
--
-- AND THE LOWEST'S AGE, which decision 1 keeps readable beside the lowest: where even
-- it does not fit after the two prices (a 1.4 text scale in the 356-unit dock cut it
-- to "read …"), it leads the row under them (`ageDown`), and the cost follows it there,
-- its note taking what is left. The figure and its label are never the part cut.
local function placeCost(view, place, hasFigure, ageDown)
    local detail = view.detail
    if type(detail) ~= "table" then return end
    local key = tostring(place) .. (hasFigure and "+" or "-") .. (ageDown and "v" or "")
    if view.costPlace == key then return end
    view.costPlace = key
    local gutter = tonumber(UI.LIST_LEFT_GUTTER) or 8
    local sm, md = themeSpace("sm", 4), themeSpace("md", 8)
    local row = UI.CANCEL_SCAN_DETAIL_HEIGHT
    for _, region in ipairs({ detail.costLabel, detail.cost, detail.costNote, detail.age }) do
        call(region, "ClearAllPoints")
    end
    if ageDown then
        call(detail.age, "SetPoint", "LEFT", detail, "TOPLEFT", gutter, -2.5 * row)
        if place == "none" then
            call(detail.age, "SetPoint", "RIGHT", detail, "TOPRIGHT", -gutter, -2.5 * row)
            return
        end
        call(detail.costLabel, "SetPoint", "LEFT", detail.age, "RIGHT", md, 0)
        local after = detail.costLabel
        if hasFigure then
            call(detail.cost, "SetPoint", "LEFT", detail.costLabel, "RIGHT", sm, 0)
            after = detail.cost
        end
        call(detail.costNote, "SetPoint", "LEFT", after, "RIGHT", hasFigure and md or sm, 0)
        call(detail.costNote, "SetPoint", "RIGHT", detail, "TOPRIGHT", -gutter, -2.5 * row)
        return
    end
    call(detail.age, "SetPoint", "LEFT", detail.lowest or detail, "RIGHT", md, 0)
    if place == "row2" then
        -- Right to left from the row's end: the note, the figure, the label, and the
        -- age taking what is left before them.
        call(detail.costNote, "SetPoint", "RIGHT", detail, "TOPRIGHT", -gutter, -1.5 * row)
        local before = detail.costNote
        if hasFigure then
            call(detail.cost, "SetPoint", "RIGHT", detail.costNote, "LEFT", -md, 0)
            before = detail.cost
        end
        call(detail.costLabel, "SetPoint", "RIGHT", before, "LEFT", -sm, 0)
        call(detail.age, "SetPoint", "RIGHT", detail.costLabel, "LEFT", -md, 0)
    else
        call(detail.age, "SetPoint", "RIGHT", detail, "TOPRIGHT", -gutter, -1.5 * row)
        call(detail.costLabel, "SetPoint", "LEFT", detail, "TOPLEFT", gutter, -2.5 * row)
        local after = detail.costLabel
        if hasFigure then
            call(detail.cost, "SetPoint", "LEFT", detail.costLabel, "RIGHT", sm, 0)
            after = detail.cost
        end
        call(detail.costNote, "SetPoint", "LEFT", after, "RIGHT", hasFigure and md or sm, 0)
        call(detail.costNote, "SetPoint", "RIGHT", detail, "TOPRIGHT", -gutter, -2.5 * row)
    end
end

local function clearCost(detail)
    clearLabel(detail.costLabel)
    clearMoney(detail.cost)
    call(detail.costNote, "Clear")
    call(detail.costLabel, "Hide")
    call(detail.cost, "Hide")
    call(detail.costNote, "Hide")
end

local function clearPrices(detail)
    clearLabel(detail.yourPriceLabel)
    clearMoney(detail.yourPrice)
    clearLabel(detail.lowestLabel)
    clearMoney(detail.lowest)
    call(detail.age, "Clear")
end

-- The armed listing's own row: its item and its count, in the words the list's own
-- Qty column uses. Cleared rather than hidden alone, like every other region here,
-- so a walk of the tree never reads a listing the bar is not armed for.
local function paintDetailItem(detail, itemId, count)
    if itemId ~= nil then
        if type(detail.item) == "table" and type(detail.item.SetItem) == "function" then
            detail.item:SetItem(itemId)
        end
        setResolver(detail.qtyLabel, COLUMN_TEXT.qty)
        local n = math.floor(tonumber(count) or 0)
        setResolver(detail.qty, function() return tostring(n) end)
    else
        if type(detail.item) == "table" and type(detail.item.SetItem) == "function" then
            detail.item:SetItem(nil)
        end
        clearLabel(detail.qtyLabel)
        clearLabel(detail.qty)
    end
    local method = itemId ~= nil and "Show" or "Hide"
    call(detail.item, method)
    call(detail.qtyLabel, method)
    call(detail.qty, method)
end

-- The detail for the armed listing (`model`), for the listing a stop stands on after it
-- left the queue (`gone`: its item and count, and no figure), or for nothing.
local function paintDetail(view, model, notice, gone)
    local detail = view.detail
    if type(detail) ~= "table" then return end
    if model == nil and gone == nil then
        paintDetailItem(detail, nil)
        clearPrices(detail)
        clearCost(detail)
        call(detail, "Hide")
        view.detailRows = 2
        return
    end
    call(detail, "Show")
    if model == nil then
        paintDetailItem(detail, gone.itemId, gone.count)
        clearPrices(detail)
        clearCost(detail)
        for _, region in ipairs({ detail.yourPriceLabel, detail.yourPrice,
            detail.lowestLabel, detail.lowest, detail.age }) do
            call(region, "Hide")
        end
        view.detailRows = 1
        return
    end
    paintDetailItem(detail, model.itemId, model.count)
    for _, region in ipairs({ detail.yourPriceLabel, detail.yourPrice,
        detail.lowestLabel, detail.lowest, detail.age }) do
        call(region, "Show")
    end
    setResolver(detail.yourPriceLabel, COLUMN_TEXT.yourPrice)
    if type(detail.yourPrice) == "table" then detail.yourPrice:SetCopper(model.ownUnitCopper) end
    -- The armed row's market lowest, with its age: section 4.2's cancel exception, on
    -- the rows the lane licenses (AHCancel.lua rebuildQueue, the focus the surface
    -- tells it in `BBB:CancelScanRefresh`).
    setResolver(detail.lowestLabel, COLUMN_TEXT.lowest)
    if type(detail.lowest) == "table" then detail.lowest:SetCopper(model.lowestCopper) end
    local seconds = BBB:CancelScanLowestAge(model.index)
    local ageText = seconds ~= nil and lowestAgeText(seconds) or ""
    setResolver(detail.age, function()
        if seconds == nil then return "" end
        return lowestAgeText(seconds)
    end)
    -- The price row, measured: the two prices, then the age where it fits after them.
    local sm, md = themeSpace("sm", 4), themeSpace("md", 8)
    local ageWidth = textWidthIn("small", ageText)
    local prices = UI.TextWidth(detail.yourPriceLabel, 0) + sm
        + UI.TextWidth(detail.yourPrice, 0) + md + UI.TextWidth(detail.lowestLabel, 0) + sm
        + UI.TextWidth(detail.lowest, 0)
    local width = innerWidth(view)
    local room = width ~= nil and (width - 2 * (tonumber(UI.LIST_LEFT_GUTTER) or 8)) or 0
    local ageDown = room > 0 and ageWidth > 0 and (prices + md + ageWidth) > room

    -- What cancelling COSTS, in the client's own terms: a bid-backed fee on a modern
    -- house (a figure), the deposit on a legacy one (words: the deposit paid is not
    -- readable back), nothing where the client will not say.
    local kind = type(notice) == "table" and notice.kind or "none"
    if kind ~= "cost" and kind ~= "forfeit" then
        clearCost(detail)
        placeCost(view, ageDown and "none" or "row3", false, ageDown)
        view.detailRows = ageDown and 3 or 2
        return
    end
    local hasFigure = kind == "cost"
    setResolver(detail.costLabel, TEXT.costLabel)
    call(detail.costLabel, "Show")
    if hasFigure then
        detail.cost:SetCopper(notice.copper)
        call(detail.cost, "Show")
    else
        clearMoney(detail.cost)
        call(detail.cost, "Hide")
    end
    local note = hasFigure and TEXT.costBid or TEXT.costDeposit
    setResolver(detail.costNote, note)
    call(detail.costNote, "Show")
    -- On the legacy house the words ARE the cost ("your deposit"), so they take a
    -- figure's register and "Cancel fee" reads as their label; beside a figure they
    -- stay a note. In one register the label and its value ran together as one phrase.
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.color) == "function" then
        local r, g, b, a = theme.color(hasFigure and "text.mid" or "text.hi")
        if r ~= nil then call(detail.costNote.text, "SetTextColor", r, g, b, a) end
    end
    -- The whole price row, measured: the cost shares it only where every part fits.
    local need = prices + md + ageWidth + md
        + UI.TextWidth(detail.costLabel, 0) + sm
        + (hasFigure and (UI.TextWidth(detail.cost, 0) + md) or 0)
        + textWidthIn("small", note())
    local onRow2 = (not ageDown) and room > 0 and need <= room
    placeCost(view, onRow2 and "row2" or "row3", hasFigure, ageDown)
    -- At the row's end the note is anchored on its right alone, so it takes its own
    -- width; on a row of its own it runs to the detail's edge and cuts there. An age
    -- that leads the lower row is anchored on its left alone, at its own width.
    if onRow2 then
        call(detail.costNote, "SetWidth", math.ceil(textWidthIn("small", note())) + 1)
    end
    if ageDown then call(detail.age, "SetWidth", math.ceil(ageWidth) + 1) end
    view.detailRows = onRow2 and 2 or 3
end

-- THE BAR NAMES THE LISTING ONLY WHERE ITS ROW 1 WOULD OTHERWISE STAND EMPTY. The
-- detail names the armed listing in every mount, so the bar's context line stays unset
-- (cancel-8, cancel-11). But the kit's bar keeps the context's minimum free on row 1
-- whether or not a context is live, so in the 356-unit dock a guided row's try press
-- ("Enable Cancel next") drops to row 2 beside Skip and row 1 is the scan press beside
-- a 235-unit hole. Where the bar answers that its try press went down (`TryPressRow`),
-- the listing's item and count fill that row, as they did before the detail named it;
-- where the bar keeps its presses on row 1, nothing is set. The bar is asked without a
-- context each paint, so the line steps aside by itself the moment the bar no longer
-- needs it. Item and count only: never a figure. Answers whether the line came or went.
local function paintBarContext(view, listing)
    local bar = view.bar
    if type(bar) ~= "table" or type(bar.SetContext) ~= "function" then return false end
    local had = view.barContext ~= nil
    if had then
        bar:SetContext(nil)
        view.barContext = nil
    end
    if type(listing) ~= "table" or listing.itemId == nil
        or type(bar.TryPressRow) ~= "function" or bar:TryPressRow() ~= 2 then
        return had
    end
    local count = math.floor(tonumber(listing.count) or 0)
    bar:SetContext({ item = listing.itemId,
        qtyResolver = count > 0 and function() return tostring(count) end or nil })
    view.barContext = listing
    return not had
end

-- The scan press carries THREE captions over one button, because they are three
-- different offers: a sweep nobody has run yet, one in flight the player may stop,
-- and one that finished and can be run again. A press HELD for the owned list keeps
-- its word: a second press there asks the client for the list again (a query the
-- client dropped is answered that way), and a double-click on "Scan my auctions" must
-- not stop the scan it just started. The working view and the bar say the press was
-- taken.
-- `Rescan` is the shared catalog's word (`UI.ButtonCaption`), which is why this file
-- mints only the other two. The press is as wide as the widest of the three in the
-- face it draws in, so it neither cuts a word nor jumps as the words change (cancel-8).
local function paintScanPress(bar, lane, rows)
    local press = bar.rescan
    if type(press) ~= "table" or type(press.SetKey) ~= "function" then return false end
    if lane.running == true then
        press:SetKey("AUC_CANCEL_STOP", "Stop")
    elseif #rows == 0 and lane.reason ~= "rescan_required"
        and (tonumber(lane.cancelled) or 0) == 0 then
        press:SetKey("AUC_CANCEL_START", "Scan my auctions")
    else
        press:SetKey("UI_BTN_RESCAN", "Rescan")
    end
    local font = press._font or "body"
    local widest = math.max(textWidthIn(font, CAPTION.START()), textWidthIn(font, CAPTION.STOP()),
        textWidthIn(font, UI.ButtonCaption("RESCAN") or ""))
    local width = math.ceil(widest + 2 * themeSpace("lg", 12))
    local floor = tonumber(UI.BUTTON_FIT_FLOOR) or 64
    if width < floor then width = floor end
    if press._scanWidth ~= width then
        press._scanWidth = width
        call(press, "SetWidth", width)
        -- The bar keeps the width it read when the press was mounted.
        if bar:Secondary() == press then bar:SetSecondary(press) end
    end
    return true
end

-- Grey the scan press at a house that refuses its sweep, under the choke's own key
-- (Bridge.lua `WorkflowNeutralHouseText`, whose resolved sentence is the fallback, so
-- no word of it is spelled here), and offer it again when the house no longer does.
-- Latched: nothing else greys this press, and the reason is set once per refusal.
local function greyAtThisHouse(press, refused)
    if type(press) ~= "table" then return false end
    if refused then
        if press._houseRefused ~= true then
            press._houseRefused = true
            call(press, "SetReason", "AH_TASK_NEUTRAL_HOUSE",
                ask("WorkflowNeutralHouseText") or "")
        end
    elseif press._houseRefused == true then
        press._houseRefused = nil
        call(press, "SetReason", nil)
    end
    return true
end

-- The bar's "Done" sentence for the last confirmed cancel, resolved when the bar draws
-- it: the listing's item and count where the lane observed them, the bare sentence
-- where it did not. An item the client has not named yet repaints when it arrives.
local function doneText()
    local ending = lastEnding
    local itemId = type(ending) == "table" and tonumber(ending.itemId) or nil
    local count = type(ending) == "table" and tonumber(ending.count) or nil
    if itemId == nil or count == nil then return TEXT.done() end
    local name = type(UI.ItemName) == "function" and UI.ItemName(itemId, scheduleRefresh) or nil
    if type(name) ~= "string" or name == "" then name = TEXT.itemFallback(itemId) end
    return TEXT.doneNamed(name, math.floor(count))
end

-- Remember what a confirmed cancel took off the list, for `doneText`.
local function noteDone(press, outcome)
    lastEnding = { press = press, result = "confirmed",
        itemId = type(outcome) == "table" and outcome.itemId or nil,
        count = type(outcome) == "table" and outcome.count or nil }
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
        noteDone(press, now)
        if bar ~= nil then bar:SetState("done", { becauseResolver = doneText }) end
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
        noteDone(pending.press, now)
        if bar ~= nil then bar:SetState("done", { becauseResolver = doneText }) end
    elseif now.outcome == "failed" then
        if clear ~= nil and pending.taskUid ~= nil then pcall(clear, pending.taskUid) end
    end
    return true
end

local WAIT_STATES = { reading = true, scanning = true, throttled = true }

-- The head's words for this paint: the title (the section's name in the window, the
-- scan's result where the host names the section) and the meta (how far the sweep got,
-- the cancels the player made, what is left of the visit's searches; in the window the
-- result leads it). Counts only, never a figure.
local function headWords(view, state, lane)
    local rowBearing = ROW_BEARING_STATES[state]
    local headline = nil
    if rowBearing then
        local count = proposalCount()
        if count > 0 then
            headline = TEXT.headCount(count)
        elseif (tonumber(lane.cancelled) or 0) > 0 then
            headline = TEXT.clearedTitle()
        else
            headline = TEXT.headNone()
        end
    end
    -- The head counts WHILE the sweep runs too, once it knows how many listings it is
    -- checking: the rows are held back until the sweep settles, and a head left blank
    -- beside them was the one place a player could have watched it move. AND THE
    -- CANCELS THE PLAYER MADE ON THIS VISIT: a head that counted only what is left read
    -- "scanned 0 of 4" once the last proposal was cancelled.
    local sweeping = lane.running == true and (tonumber(lane.total) or 0) > 0
    local cancelled = tonumber(lane.cancelled) or 0
    local meta = nil
    if rowBearing or state == "rescan" or sweeping or state == "empty" then
        local scanned = tonumber(lane.scanned) or 0
        local total = tonumber(lane.total) or 0
        local _, _, remaining = ask("WorkflowSearchBudget")
        if total > 0 then meta = scannedText(scanned, total) end
        if cancelled > 0 then
            local part = cancelledText(cancelled)
            meta = meta ~= nil and metaText(meta, part) or part
        end
        if type(remaining) == "number" then
            local part = budgetText(remaining)
            meta = meta ~= nil and metaText(meta, part) or part
        end
    end
    -- Every other state renders its own sentence (the state view) and NO value of any
    -- kind: a section with no evaluated listing behind it has nothing to attribute a
    -- figure to, which is workflow-plans-design section 4.2 property 2 in its
    -- executable form.
    if view.mode == nil then
        if headline ~= nil then
            meta = meta ~= nil and metaText(headline, meta) or headline
        end
        return TEXT.title(), meta
    end
    return headline, meta
end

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

    call(pane.list, "SetProvider", provider)
    paintState(view, state, lane)

    -- A search the sweep is waiting on is looked at again once, at the stall bound, so
    -- a search the game never lets through is said (CancelScanState) without a poll.
    local serial, waited = lane.searchSerial, tonumber(lane.searchWait)
    if lane.running == true and serial ~= nil and waited ~= nil and stallBooked ~= serial then
        local bound = tonumber(BBB.AH_CANCEL_SEARCH_STALL) or 10
        local timer = _G.C_Timer
        if waited < bound and type(timer) == "table" and type(timer.After) == "function" then
            stallBooked = serial
            pcall(timer.After, bound - waited + 0.05, scheduleRefresh)
        end
    end

    -- The surface's own selection, drawn on the list once when it came from outside.
    -- AND THE ROW THE PRESS IS ARMED FOR WHEN NOBODY PICKED ONE: an unselected queue
    -- arms its own first proposal, and a list that highlighted nothing left "Cancel
    -- next" pointing at a listing the player could not see. Drawn only: the player's
    -- selection (`selected`) stays nil, so a skip or a rescan moves the default on.
    local list = pane.list
    local reviewing, reviewed = reviewedRow(bar)
    if type(list) == "table" and type(list.SetSelection) == "function" then
        local ids = list:Selection()
        local want = selected ~= nil and tostring(selected) or nil
        if want == nil and ROW_BEARING_STATES[state] then
            local default = reviewed
            if not reviewing then default = armableRow() end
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

    if type(bar) ~= "table" then
        paintHead(view, headWords(view, state, lane))
        return true
    end
    settleCancel()
    reconcileCancel()

    -- The presses. The scan press is offered wherever a sweep could run, which
    -- includes the states that render no row at all: `empty` and `rescan` are
    -- exactly when a player wants to scan again.
    local hard = state == "ah_closed" or state == "no_listings" or state == "wrong_scope"
        or state == "adapter_disabled" or state == "adapter_unsupported"
        or state == "in_combat"
    local secondary = (not hard) and bar.rescan or nil
    if bar:Secondary() ~= secondary then bar:SetSecondary(secondary) end
    if not hard then paintScanPress(bar, lane, provider.rows) end
    -- AT A HOUSE THAT REFUSES THE SWEEP the press greys under the choke's own sentence
    -- (`refusedAtThisHouse`), as the Status band's Scan now greys at a neutral house:
    -- offered, it read the player's listings and then said the house was neutral, on
    -- every press. The section's state view says the same words (startRefusalText).
    local refusedHere = secondary ~= nil and refusedAtThisHouse(lane)
    if secondary ~= nil then greyAtThisHouse(bar.rescan, refusedHere) end
    if secondary ~= nil then call(bar.rescan, "Refresh") end

    local rowBearing = ROW_BEARING_STATES[state]
    local model = rowBearing and armableRow() or nil
    if reviewing then model = reviewed end
    local press = bar.cancel
    local phase = call(press, "Phase")
    local confirmedLast = type(lastEnding) == "table" and lastEnding.press == press
        and lastEnding.result == "confirmed"
    -- A cancel that ENDED CONFIRMED hands the press on to the next proposal: the
    -- cancelled listing left the queue (AHCancel.lua keeps the rest), so the row the
    -- press would arm is another listing, and the player's next click is what cancels
    -- it. Any other ending stays on the bar until the player moves on.
    local handOn = phase == "done" and model ~= nil and confirmedLast
    -- THE LIST IS CLEAR (cancel-7): the last cancel went through and nothing is left
    -- to arm. The press stood on as a greyed "Cancel next" over nothing; it steps off
    -- the bar, and the bar says the last cancel is done in its own words. Its phase is
    -- left as it ended, so the next sweep's first proposal hands on from it.
    local cleared = phase == "done" and model == nil and confirmedLast and not reviewing
    -- The primary: the cancel press while there is a listing to arm it for, while it
    -- waits on the game, while it still says how the last cancel ended, and while it
    -- stands on a stop, even one about a listing that has left the queue.
    local primary = nil
    if press ~= nil and not cleared and (model ~= nil or inFlight(press) or phase == "done"
        or (reviewing and not hard)) then
        primary = press
    end
    if primary == nil and not cleared and press ~= nil and phase ~= "idle"
        and not inFlight(press) then
        call(press, "Disarm")
    end
    if bar:Primary() ~= primary then bar:SetPrimary(primary) end
    -- THE SCAN PRESS LEADS WHERE IT IS THE NEXT STEP (cancel-10). Before the first
    -- sweep, over a list with nothing to cancel and once the list is clear, "Scan my
    -- auctions" or "Rescan" is the bar's one action, and it stood in the secondary's
    -- dark fill beside an empty primary slot. It takes the primary's kind there and
    -- steps back to the secondary's when a cancel press joins the bar, on the same
    -- button and the same click (`UI.Button:SetKind`). NEVER over work the player has
    -- already started or a house has already refused: "Stop" over a sweep in flight, a
    -- press held for this visit's owned read, and a press greyed at a house that
    -- refuses it are not the call to action, and a gold one said they were.
    if secondary ~= nil and type(bar.rescan.SetKind) == "function" then
        local leads = primary == nil and lane.running ~= true and lane.pending ~= true
            and not refusedHere
        pcall(bar.rescan.SetKind, bar.rescan, leads and "primary" or "secondary")
    end
    -- Skip leaves the armed listing alone, and a stop's own listing: the one skip
    -- press a stop offers (cancel-9).
    local tertiary = (model ~= nil and bar.skip ~= nil) and bar.skip or nil
    local current = bar:Tertiaries()
    if current[1] ~= tertiary or #current > 1 then
        bar:SetTertiary(tertiary ~= nil and { tertiary } or nil)
    end
    if tertiary ~= nil then call(bar.skip, "Refresh") end

    -- The detail, for the armed listing alone; while a stop stands on a listing that
    -- has left the queue, that listing's item and count (never a figure), so the stop
    -- still names what it is about. The detail names the listing in every mount; the
    -- bar's context line only fills a row 1 the bar would leave empty (paintBarContext).
    local notice = nil
    if model ~= nil then
        notice = ask("AHCancelCostNotice", model)
        view.armedListing = { index = model.index, itemId = model.itemId, count = model.count }
    end
    -- The figure this paint puts in front of the player is the most the press may
    -- pay: it rides the press context below, and the lane refuses a cost above it.
    view.shownCostCopper = (type(notice) == "table" and notice.kind == "cost"
        and tonumber(notice.copper)) or 0
    local gone = nil
    if model == nil and reviewing and type(view.armedListing) == "table" then
        local ctx = call(press, "Context")
        if type(ctx) == "table" and ctx.index == view.armedListing.index then
            gone = view.armedListing
        end
    end
    if model == nil and gone == nil then view.armedListing = nil end
    paintDetail(view, model, notice, gone)

    -- Arm the press on the mount the player is looking at, against the owned read
    -- this bar is showing (never the arm: the belt bounds the read's age).
    if model ~= nil and press ~= nil and not inFlight(press) and (phase ~= "done" or handOn) then
        local asOf = ownedReadingAsOf()
        local ctx = call(press, "Context")
        local shownCost = view.shownCostCopper or 0
        local shownAt = settleFor(press, model, phase)
        local fresh = not handOn and type(ctx) == "table" and ctx.index == model.index
            and ctx.asOf == asOf and ctx.shownCostCopper == shownCost
            and ctx.shownAt == shownAt and phase == "armed"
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
                -- When a listing handed on after a stop was first shown armed, so the
                -- press acts only once it has stood on screen (settleFor).
                shownAt = shownAt,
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
        local why = lane.reason
        if WAIT_STATES[state] then
            -- A healthy sweep is SCANNING, under a title of its own: the wait's "Waiting
            -- for the game" read as a sweep that was stuck (cancel-4). The wait title
            -- stays for a press held for the owned list and a search past the bound.
            bar:SetState("pending", { becauseResolver = stateResolver(state),
                titleResolver = state == "scanning" and TEXT.scanningTitle or nil })
        elseif rescanRefused and rowBearing and startRefusalText() ~= nil then
            -- A Rescan the lane refused over the rows it already checked: those rows
            -- stay armed, and the bar says why the press did not scan again rather
            -- than looking as if it had never been pressed.
            bar:SetState("disarmed", { titleResolver = TEXT.rescanRefusedTitle,
                becauseResolver = startRefusalText })
        elseif cleared or (primary == press and now == "armed" and confirmedLast) then
            -- The last cancel went through: the bar keeps saying it is done, naming the
            -- listing it cancelled (not the one now armed), until the player presses
            -- again, so neither the hand-on nor a cleared list swallows the outcome.
            bar:SetState("done", { becauseResolver = doneText })
        elseif state == "budget_spent" or state == "rescan" then
            bar:SetState("disarmed", { becauseResolver = stateResolver(state) })
        elseif rowBearing and model == nil and selectedMoved() then
            bar:SetState("disarmed", { becauseResolver = TEXT.moved })
        elseif rowBearing and model == nil and (why == "budget_spent" or why == "throttled") then
            -- The rows a cut-short sweep checked hold nothing to cancel: the bar says
            -- why the rest were not checked.
            bar:SetState("disarmed", { becauseResolver = stateResolver(why) })
        else
            bar:SetState(primary ~= nil and "ready" or "idle")
        end
    end
    if now ~= "review" and bar.diffPanel ~= nil and bar.diffPanel:Diff() ~= nil then
        bar:ClearDiff()
    end

    -- The head and the detail measure against the width the stack lays them out at, so
    -- they are fitted after a first reflow and the stack re-flows if either moved.
    applyDetailHeight(view)
    view.listSpec.min = (view.stack:Height() or 0) > 0
        and (themeRow("header", 22) + 3 * themeRow(nil, 20))
        or UI.CANCEL_SCAN_LIST_HEIGHT
    view.stack:Reflow()
    local moved = paintHead(view, headWords(view, state, lane))
    if model ~= nil and type(notice) == "table" then
        paintDetail(view, model, notice, nil)
        if applyDetailHeight(view) then moved = true end
    end
    if paintBarContext(view, model or gone) then moved = true end
    if moved then view.stack:Reflow() end
    return true
end

-- THE LICENSED LOWEST FOLLOWS THE ARMED LISTING (cancel-2). The lane licenses the
-- market lowest on two rows of its queue (AHCancel.lua rebuildQueue), by rank, so a row
-- the player picked further down, or the default after two skips, was armed under
-- "Lowest -" beside its own "! undercut". The surface tells the lane which listing the
-- press stands on (a stop's own listing while one stands, else the row it would arm)
-- and which it would hand on to (the first proposal the player has not left alone,
-- other than that one): section 4.2's pair, "the row in flight and the row next to
-- confirm". The lane licenses those two, answers whether the licence moved, and the
-- queue is read again. A lane without `AHCancelFocus` keeps its ranks, and nothing
-- here reads `riskCopper` or reconstructs a lowest either way.
local function nextProposal(except)
    for _, model in ipairs(provider.rows) do
        if model.index ~= except and model.verdict == "propose" and not model.moved
            and not BBB:CancelScanIsSkipped(model.index) then
            return model
        end
    end
    return nil
end

local function tellFocus()
    if type(BBB.AHCancelFocus) ~= "function" then return false end
    local model = nil
    if ROW_BEARING_STATES[BBB:CancelScanState()] then
        for _, view in ipairs(views) do
            if viewIsVisible(view) then
                local reviewing, reviewed = reviewedRow(view.bar)
                if reviewing and reviewed ~= nil then model = reviewed break end
            end
        end
        if model == nil then model = armableRow() end
    end
    local after = model ~= nil and nextProposal(model.index) or nil
    local ok, moved = pcall(BBB.AHCancelFocus, BBB, model and model.index or nil,
        after and after.index or nil)
    return ok and moved == true
end

--- Repaint every mounted view. Called by this file's own presses, by the events
--- below (coalesced to one per frame) and by the harness; nothing polls.
function BBB:CancelScanRefresh()
    notePlanSequence()
    refill()
    if tellFocus() then refill() end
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

-- The inset the legacy well's mount takes inside dock.content's card (cancel-11): the
-- wide mount sat edge to edge on it, so its head, its detail and its bar touched the
-- card's border while the list's own columns stood a gutter inside it.
local function wellInset(mode)
    if mode == "wide" then return themeSpace("md", 8) end
    return 0
end

-- What the compact stack needs, measured the way `buildView` stacks it: the head, the
-- list's header and three rows (the floor `paintView` gives the list), the armed
-- listing's detail at its three rows (the cost of cancelling has the third), and the
-- action bar at the larger of what it measures now and its two rows with a standing
-- difference and a sentence that wraps.
local function compactNeed(container)
    local view = viewFor(container)
    local headHeight = UI.SECTION_TITLE_ROW or 24
    local head = view ~= nil and view.head or nil
    if type(head) == "table" and type(head.Height) == "function" then
        local ok, h = pcall(head.Height, head)
        if ok and type(h) == "number" and h > headHeight then headHeight = h end
    end
    local listFloor = headHeight + themeSpace("sm", 4) + themeRow("header", 22)
        + 3 * themeRow(nil, 20)
    -- The state sentence's own reserve beside the difference's: the bar grows in place
    -- for a sentence that wraps (UI.ActionBar), and the dock does not refit for that
    -- either.
    local barHeight = 2 * themeRow("bar", 24) + UI.CANCEL_SCAN_DIFF_RESERVE
        + (UI.ACTION_BAR_SENTENCE_RESERVE or 0)
    local bar = view ~= nil and view.bar or nil
    if type(bar) == "table" and type(bar.Height) == "function" then
        local ok, h = pcall(bar.Height, bar)
        if ok and type(h) == "number" and h > barHeight then barHeight = h end
    end
    return listFloor + themeSpace("md", 8) + detailHeight(3)
        + themeSpace("sm", 4) + barHeight
end

local entry = {
    contentWidth = function(container, mode)
        mode = modeFor(container, mode)
        if mode == "compact" then
            return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.CANCEL_SCAN_COMPACT_WIDTH
        end
        return declaredListWidth(COLUMNS) + 2 * wellInset(mode)
    end,
    contentHeight = function(container, mode)
        mode = modeFor(container, mode)
        if mode == "compact" then return compactNeed(container) end
        return (UI.SECTION_TITLE_ROW or 24) + themeSpace("sm", 4)
            + UI.CANCEL_SCAN_LIST_HEIGHT + UI.CANCEL_SCAN_CONFIRM_HEIGHT
            + 2 * wellInset(mode)
    end,
    contentMinimum = true,
    build = function(container, host)
        local view = buildView(container, host)
        if view == nil then return false end
        BBB:CancelScanRefresh()
        return true
    end,
    -- The dock's say on the shape: after the build and on every refit. The head's
    -- title, the state view's placement and the well's inset follow the mode, so the
    -- mount is painted again for it.
    layout = function(container, mode)
        local view = viewFor(container)
        if view == nil then return false end
        if mode ~= "compact" and mode ~= "wide" then mode = nil end
        view.mode = mode
        applyHeadFont(view)
        local inset = wellInset(mode)
        if view.stack ~= nil and view.inset ~= inset then
            view.inset = inset
            call(view.stack, "ClearAllPoints")
            call(view.stack, "SetPoint", "TOPLEFT", container, "TOPLEFT", inset, -inset)
            call(view.stack, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", -inset, inset)
        end
        -- THE STATE STANDS IN FOR THE LIST IN EVERY MOUNT, so it takes the list's own
        -- centred placement in the compact dock too, as Shopping's beside it does. The
        -- dock used the pane's top-left one, whose reason keeps two lines: a German
        -- sentence at a 1.4 text scale was cut after them ("…Auktionshaus deiner …")
        -- over 150 units of empty list, where the centred block takes three.
        local state = type(view.pane) == "table" and view.pane.state or nil
        if type(state) == "table" and type(state.SetPlacement) == "function" then
            state:SetPlacement("center")
        end
        view.headText = {}
        view.costPlace = nil
        pcall(paintView, view)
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
            lastEnding = nil
            afterStop = nil
            rescanRefused = false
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
