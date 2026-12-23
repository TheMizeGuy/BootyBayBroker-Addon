-- The cancel-scan section: the player's own listings a sweep judged, ranked by what is at risk and
-- cancelled one press at a time. `riskCopper` is never rendered: with the player's own price it
-- gives away the market lowest of rows the lane does not license.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local label = BBB.LocaleLabel

local SECTION_ID = "cancel"

-- ── Named quantities ────────────────────────────────────────────────────────

-- The least height, used until the section's own height is known: the header and six rows.
UI.CANCEL_SCAN_LIST_HEIGHT = 142

-- Two detail rows, the action bar's two rows and the gaps above each (8 + 40 + 4 + 48).
UI.CANCEL_SCAN_CONFIRM_HEIGHT = 100

UI.CANCEL_SCAN_DETAIL_HEIGHT = 20

-- Used where the dock has not published `UI.DOCK_COMPACT_CONTENT_WIDTH`.
UI.CANCEL_SCAN_COMPACT_WIDTH = 356

local Surface = UI.Surface
local call, ask = Surface.call, Surface.ask
local themeRow, themeSpace = Surface.themeRow, Surface.themeSpace

-- ── The sentences ───────────────────────────────────────────────────────────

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

function TEXT.headCount(count)
    return BBB.FormatLabel("AUC_CANCEL_SELECTED", "%d to cancel", count)
end

function TEXT.headNone()
    return label("AUC_CANCEL_HEAD_NONE", "Nothing to cancel")
end

function TEXT.headUnchecked(count)
    return BBB.FormatLabel("AUC_CANCEL_HEAD_UNCHECKED", "%d unchecked", count)
end

function TEXT.unscannedTitle()
    return label("AUC_CANCEL_TITLE_UNSCANNED", "Not checked yet")
end

function TEXT.notHereTitle()
    return label("AUC_CANCEL_TITLE_NOT_HERE", "Not at this house")
end

function TEXT.yielded()
    return label("AUC_CANCEL_YIELDED",
        "Another search interrupted your scan; press Scan my auctions again.")
end

function TEXT.noListingsTitle()
    return label("AUC_CANCEL_TITLE_NO_LISTINGS", "Nothing listed")
end

function TEXT.noListingsNext()
    return label("AUC_CANCEL_NO_LISTINGS_NEXT",
        "You have no auctions up. Post some on the Auctioning tab.")
end

function TEXT.wrongScopeTitle()
    return label("AUC_CANCEL_TITLE_WRONG_SCOPE", "Not for this character")
end

function TEXT.offTitle()
    return label("AUC_CANCEL_TITLE_OFF", "Switched off")
end

function TEXT.closedNext()
    return label("AUC_CANCEL_CLOSED_NEXT",
        "Scan your auctions at an auctioneer.")
end

-- A count and nothing more, so the section never reads as waiting for a task list.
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

function TEXT.scanningTitle()
    return label("AUC_CANCEL_BAR_SCANNING", "Scanning")
end

-- The legacy house's deposit is named in words: the client does not give back what was paid.
function TEXT.costLabel()
    return label("AUC_CANCEL_COST_LABEL", "Cancel fee")
end

function TEXT.costBid()
    return label("AUC_CANCEL_COST_BID", "this auction has a bid")
end

function TEXT.costDeposit()
    return label("AUC_CANCEL_COST_DEPOSIT", "your deposit")
end

function TEXT.costBidDeposit()
    return label("AUC_CANCEL_COST_BID_DEPOSIT", "plus your deposit: this auction has a bid")
end

-- Spliced after a title and a colon, so it stays lower case. `AUC_STATE_READING` stands on a line
-- of its own and opens on a capital, so the two cannot share a key.
function TEXT.reading()
    return label("AUC_CANCEL_READING", "reading your auctions.")
end

function TEXT.checkingTitle()
    return label("AUC_CANCEL_TITLE_SCANNING", "Checking your listings")
end

-- The shell's own word for a read, asked at each draw; without the shell, the sweep's title.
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

-- Names no direction: the list is above the bar in every mount.
function TEXT.pick()
    return label("AUC_CANCEL_PICK", "pick a listing to cancel it.")
end

function TEXT.scanning()
    return label("AUC_CANCEL_SCANNING", "checking the market.")
end

-- The auction house mails a cancelled item back on every client.
function TEXT.done()
    return label("AUC_CANCEL_DONE",
        "cancelled; the item comes back to you in the mail.")
end

-- Names the listing because the bar already shows the next one, which "cancelled" alone would seem
-- to describe.
function TEXT.doneNamed(name, count)
    return BBB.FormatLabel("AUC_CANCEL_DONE_NAMED",
        "cancelled %s ×%d, which comes back to you in the mail.", name, count)
end

function TEXT.doneFee(name, count, coins)
    return BBB.FormatLabel("AUC_CANCEL_DONE_NAMED_FEE",
        "Cancelled %s ×%d, which comes back to you in the mail. The cancel fee was %s.",
        name, count, coins)
end

-- Over a listing the player picked that the head does not count.
function TEXT.anyway(name, count)
    return BBB.FormatLabel("AUC_CANCEL_ANYWAY", "cancel %s ×%d anyway?", name, count)
end

function TEXT.feeNamed(name, count, coins)
    return BBB.FormatLabel("AUC_CANCEL_FEE_NAMED", "cancelling %s ×%d will cost %s.", name, count,
        coins)
end

function TEXT.itemFallback(itemId)
    return BBB.FormatLabel("AUC_CANCEL_ITEM_FALLBACK", "Item %d", itemId)
end

-- A refused Rescan leaves the checked rows on screen and armed, so the bar says why it did not run.
function TEXT.rescanRefusedTitle()
    return label("AUC_CANCEL_RESCAN_REFUSED_TITLE", "Rescan did not run")
end

-- Every listing the scan checked is cancelled or gone.
function TEXT.clearedTitle()
    return label("AUC_CANCEL_TITLE_CLEARED", "Nothing left to cancel")
end

function TEXT.cleared()
    return label("AUC_CANCEL_CLEARED",
        "The listings this scan checked are cancelled or gone.")
end

-- The game never answered. The listing left the queue at the press, so only a Rescan can tell.
function TEXT.unknown()
    return label("AUC_CANCEL_UNKNOWN", "The game never said whether that listing was"
        .. " cancelled. Press Rescan to read your listings again.")
end

-- The lane's words are lower case for splicing; here they open a sentence.
function TEXT.failedNext(words)
    if type(UI.OpenOnCapital) == "function" then
        local ok, raised = pcall(UI.OpenOnCapital, words)
        if ok and type(raised) == "string" then words = raised end
    end
    return BBB.FormatLabel("AUC_CANCEL_FAILED_NEXT",
        "%s. Skip it, or press Rescan to read your listings again.", words)
end

-- A press stopped on a market reading too old to cancel on, and the price is being read again.
function TEXT.repricing()
    return label("AUC_STATE_REPRICE", "re-checking the price.")
end

function TEXT.guidedAged()
    return label("AUC_CANCEL_GUIDED_AGED",
        "press Check the price before you cancel this listing.")
end

-- Names the two presses by their own captions, not the auction house's tab.
function TEXT.guidedTry()
    local cancel = UI.ConfirmCaption("CANCEL_NEXT")
    return BBB.FormatLabel("AUC_CANCEL_GUIDED_TRY",
        "to cancel this listing, press \"%s\", then \"%s\".", UI.TryButtonText(cancel), cancel)
end

-- Under "Lowest each" on a row marked Lowest: the lowest price is the player's own.
function TEXT.lowestYours()
    return label("AUC_CANCEL_LOWEST_YOURS", "yours")
end

-- Others ask the same price; the row's hover says how many units they list.
function TEXT.lowestTied()
    return label("AUC_CANCEL_LOWEST_TIED", "tied")
end

function TEXT.othersSamePrice()
    return label("AUC_CANCEL_OTHERS_SAME_PRICE", "Others at your price")
end

function TEXT.nextLowest()
    return label("AUC_CANCEL_NEXT_LOWEST", "Next lowest")
end

-- What the bait rule skipped in this reading; nil where it skipped nothing.
function TEXT.passed(model)
    local note = BBB.FIRST_OPEN == true and type(model) == "table" and model.passed or nil
    if type(note) ~= "table" or tonumber(note.units) == nil or tonumber(note.percent) == nil then
        return nil
    end
    return BBB.FormatLabel("AUC_BAIT_PASSED", "skipped %s listed %s%% lower",
        tostring(note.units), tostring(note.percent))
end

-- Names the listing, because the bar already shows the next one.
function TEXT.leftAloneTitle()
    return label("AUC_CANCEL_SKIPPED", "Left alone")
end

function TEXT.recheckLed(verdict, name)
    if verdict == "top_listed" then
        return BBB.FormatLabel("AUC_CANCEL_RECHECK_LOWEST",
            "the price was checked again, and your %s is the lowest now.", name)
    end
    return BBB.FormatLabel("AUC_CANCEL_RECHECK_LEFT",
        "the price was checked again, and your %s is no longer on the list to cancel.", name)
end

-- The owner list no longer holds this legacy row where it stood. It is never pointed at another
-- listing, so the way on is a rescan.
function TEXT.moved()
    return label("AUC_CANCEL_MOVED_RESCAN",
        "that listing moved on your list, so press Rescan to check it again.")
end

local CAPTION = {
    START = function() return label("AUC_CANCEL_START", "Scan my auctions") end,
    STOP = function() return label("AUC_CANCEL_STOP", "Stop") end,
}

local COLUMN_TEXT = {
    item = function() return UI.ColumnLabel("ITEM") end,
    qty = function() return UI.ColumnLabel("QTY") end,
    timeLeft = function() return UI.ColumnLabel("TIME_LEFT") end,
    verdict = function() return UI.ColumnLabel("REASON") end,
    yourPrice = function() return label("AUC_COL_YOUR_PRICE", "Your price") end,
    lowest = function() return label("AUC_COL_LOWEST", "Lowest") end,
    cheaper = function() return label("AUC_COL_CHEAPER", "Cheaper") end,
}

-- Each { tone, word }. Keep the words short: the column is as wide as its widest one.
local VERDICT_BADGE = {
    propose = { "warn", function() return label("AUC_OWNED_UNDERCUT", "Undercut") end },
    expiring = { "warn", function() return label("AUC_OWNED_EXPIRING", "Expiring") end },
    top_listed = { "ok", function() return label("AUC_OWNED_LOWEST", "Lowest") end },
    within_threshold = { "muted", function() return label("AUC_VERDICT_CLOSE", "Near lowest") end },
    above_min = { "muted", function() return label("AUC_VERDICT_AT_FLOOR", "At min price") end },
    not_expiring = { "muted",
        function() return label("AUC_VERDICT_NOT_EXPIRING", "Not expiring") end },
    -- Muted, because an unchecked listing is a gap in the reading and not the player's fault.
    unavailable = { "muted", function() return label("AUC_VERDICT_UNCHECKED", "Unchecked") end },
    skipped = { "muted", function() return label("AUC_CANCEL_SKIPPED", "Left alone") end },
    -- The only cheaper listings bring less than a vendor pays.
    left_alone = { "muted", function() return label("AUC_CANCEL_SKIPPED", "Left alone") end },
    moved = { "muted", function() return label("AUC_CANCEL_MOVED", "Moved") end },
    has_bid = { "muted", function() return label("AUC_VERDICT_HAS_BID", "Has a bid") end },
}

local VERDICT_WORD = {}
for verdict, badge in pairs(VERDICT_BADGE) do VERDICT_WORD[verdict] = badge[2] end

-- Cancelling a listing with a bid costs a fee and it may still sell, so it is armed only when the
-- player picks it.
local function bidHeld(model)
    return BBB.FIRST_OPEN == true and type(model) == "table" and model.bid == true
        and model.verdict == "propose"
end

-- A proposal of the `expiring` rule reads "Expiring": "Undercut" would claim the market moved.
local function verdictToken(model)
    if model.moved then return "moved" end
    if bidHeld(model) then return "has_bid" end
    if model.verdict == "propose" and model.ruleKind == "expiring" then return "expiring" end
    return model.verdict
end

-- Where the client's Long band ends: 8 h on Classic Era, 12 h elsewhere.
local function longBandEdgeHours()
    local edgeHours = BBB.AuctionLongBandEdgeHours
    if type(edgeHours) ~= "function" then return 12 end
    local ok, hours = pcall(edgeHours)
    return (ok and tonumber(hours)) or 12
end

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

local function cancelledText(count)
    return BBB.FormatLabel("AUC_CANCEL_CANCELLED_COUNT", "%d cancelled", count)
end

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

-- The client's coins, sized for the small face.
local function coinsText(copper)
    local ok, coins = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if not ok or type(coins) ~= "string" then return nil end
    if type(UI.CompactMoney) == "function" then
        local fine, face = pcall(function() return UI.Theme.font("small") end)
        coins = UI.CompactMoney(coins, fine and type(face) == "table" and tonumber(face.size)
            or nil) or coins
    end
    return coins
end

-- On Retail and WoW Forever every cancel loses the deposit; the figure is known only where the
-- addon recorded the post.
function TEXT.losesDeposit(copper)
    copper = tonumber(copper)
    local coins = copper ~= nil and copper > 0 and coinsText(copper) or nil
    if coins ~= nil then
        return BBB.FormatLabel("AUC_CANCEL_LOSES_DEPOSIT_OF", "cancelling loses the %s deposit",
            coins)
    end
    return label("AUC_CANCEL_LOSES_DEPOSIT", "cancelling loses the deposit")
end

-- The clock the lane stamps `lowestAt` with. `BBB:ServerNow()` is a wall clock, so an age taken
-- across the two is meaningless.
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

-- Prefers `GetTime`, the opposite of `frameNow`: `ctx.asOf` is compared with `GetTime` in
-- Confirm.lua, and an instant from the precise clock would make the press stale.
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

-- Refusal words are lower case with no full stop, for splicing after a title.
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

-- Measures text before the client lays a region out. One probe label per face, read through one
-- slot so that no closure is built per measurement; one table, because the main chunk is near Lua's
-- limit on locals.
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
-- Shared by both mounts and never saved: a sweep is a reading of one visit.
local selected = nil
local skipped = {}
local views = {}

-- On Retail and WoW Forever a listing is left alone by its auction number until logout or /reload;
-- elsewhere by its place in the list, for this visit.
local function leftAlone(model)
    if type(model) ~= "table" then return false end
    if model.auctionId ~= nil and ask("UndercutSkipped", model.auctionId) == true then
        return true
    end
    return skipped[model.index] == true
end

-- `cancelWatch` is the cancel the game has yet to answer, with the lane's last outcome at the
-- press: the lane has no "observing" flag, so a new outcome is how the paint learns of the answer.
-- `cancelReconcile` is an unknown the press's own deadline settled first.
local cancelWatch = nil
local cancelReconcile = nil
-- How the last cancel ended: { press, result, code, index }, and `itemId` and `count` when
-- confirmed. If the listing left the queue, the next proposal is armed under these words; if it is
-- still up, they stay until the player moves on.
local lastEnding = nil
local endingState
-- Set when a stop comes down: { press, from, index, at }, the last two once the next listing is
-- armed. That listing takes a click only after it stood on screen for `UI.CONFIRM_SETTLE_SECONDS`.
local afterStop = nil
local rescanRefused = false
-- The re-read of one listing's market. `current` is { index, pending, refusal, led, itemId }:
-- `refusal` says why nothing was read, `led` is the verdict that took the listing out of the
-- proposals.
local rereads = { current = nil }
local readiness = {}
-- The search a repaint is already booked for, so a stalled search is reported without polling.
local stallBooked = nil

-- Kept from this file's own events: neither published "auction house open" predicate is right on
-- every client.
local visitOpen = false

local sweepWatch = {}
local function isVisitOpen() return visitOpen end

-- PLAYER_REGEN_DISABLED fires before `InCombatLockdown()` answers true.
local fighting = false

-- On Retail and WoW Forever this read-only check starts itself when the section shows.
-- - `wanted`: a check is owed. `stopped`: until Rescan or the next visit.
-- - `fresh`: the frame the house opens, before the lane has heard of it.
-- - `unseen`: a check asked for out of view, which still runs.
-- - `pick`: the auction My auctions opened the section for.
-- - `selectedId`: the selection's auction number; `selected` is a key of one run only.
local check = { wanted = false, stopped = false, fresh = false, unseen = false }

local displayedItems = {}

local syncDataEvents = nil

-- Every other state carries no rows at all: hiding the list would leave the last visit's money on
-- it.
local ROW_BEARING_STATES = { ready = true, partial_scan = true }

-- Must match the scope check that runs before a sweep, so the section shows exactly the tasks it
-- can sweep.
local planCancelTasks, notePlanSequence = Surface.planTasks("cancel_scan")

-- Drops tasks past their `validUntil`, on every call because the memo lives as long as the plan.
-- The scan press starts the first task, and an expired one would be refused in place of the
-- player's own listings.
local function liveTasks(list)
    local now, out = nil, nil
    for index, task in ipairs(list) do
        local stale = false
        if task.validUntil ~= nil then
            if now == nil then now = ask("ServerNow") or false end
            stale = type(now) ~= "number" or now ~= now or now >= task.validUntil
        end
        if stale and out == nil then
            out = {}
            for kept = 1, index - 1 do out[kept] = list[kept] end
        elseif not stale and out ~= nil then
            out[#out + 1] = task
        end
    end
    return out or list
end

local function cancelTasks()
    local all, scoped = planCancelTasks()
    return liveTasks(all), liveTasks(scoped)
end

function BBB:CancelScanTasks()
    local _, scoped = cancelTasks()
    local out = {}
    for index, task in ipairs(scoped) do out[index] = task end
    return out
end

-- Every auction task names a faction market, so a neutral house refuses it.
local function neutralRefused(uid)
    if type(uid) ~= "string" or uid == BBB.AH_CANCEL_LOCAL_UID then return false end
    if ask("IsNeutralAuctionHouse") ~= true then return false end
    local choke = BBB.WorkflowActionTask
    if type(choke) ~= "function" then return false end
    local ok, block, _, _, cause = pcall(choke, BBB, uid)
    return ok and block == nil and cause == "neutral_house"
end

-- The first task in scope, else the lane's own over the player's listings, also where a neutral
-- house refuses the first.
local function startTaskUid()
    local own = type(BBB.AH_CANCEL_LOCAL_UID) == "string" and BBB.AH_CANCEL_LOCAL_UID or nil
    local first = BBB:CancelScanTasks()[1]
    if first and not (own ~= nil and neutralRefused(first.taskUid)) then return first.taskUid end
    return own
end

-- The last sweep's task, whose rows the queue holds, else the one a scan press would start.
local function currentTaskUid()
    local state = ask("AHCancelScanState")
    if type(state) == "table" and type(state.taskUid) == "string" then
        return state.taskUid
    end
    return startTaskUid()
end

-- nil until this visit's read has answered. A sold row is money in the mail, not a listing. Zero is
-- answered only from a whole read with nothing newer pending.
local function listedCount()
    local snapshot = ask("AHOwnedSnapshot")
    if type(snapshot) ~= "table" or type(snapshot.rows) ~= "table" then return nil end
    if snapshot.current == false then return nil end
    local count = 0
    for _, row in ipairs(snapshot.rows) do
        if row.saleStatus ~= 1 then count = count + 1 end
    end
    if count == 0 and (snapshot.truncated or snapshot.incomplete or snapshot.pending
        or snapshot.soldUnread) then
        return nil
    end
    return count
end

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

-- From the lane's state, because `queueRows` copies every row.
local function queuedCount(lane)
    local count = tonumber(type(lane) == "table" and lane.queued or nil)
    if count ~= nil then return count end
    return #queueRows()
end

-- Whether the market sweep stopped this section's sweep or refused its press.
local function sweepHeld(lane)
    return type(UI.SweepHold) == "table"
        and (lane.reason == "scan_running" or lane.startRefusal == "scan_running"
            or lane.holding == "scan")
end

local function sweepLine()
    return ask("AHSweepHoldText", UI.SweepHold.which() or "held") or ""
end

function BBB:CancelScanState()
    if not visitOpen then return "ah_closed" end
    -- With no work the ladder is asked without the pacer: this tab's own owned read shuts the query
    -- gate, and an idle section would say "throttling" instead of its own state.
    local all, scoped = cancelTasks()
    local lane = laneState()
    local running = lane.running == true or lane.holding ~= nil
    local idle = not running
    local ready, reason = ask("AHReady", "cancel", idle)
    if ready ~= true then
        if reason == "adapter_disabled" then return "adapter_disabled" end
        if reason == "unsupported_client" or reason == "generation_unknown" then
            return "adapter_unsupported"
        end
        -- In a fight a found list stays, its presses greyed; the fight is the state only when there
        -- are no rows.
        if reason == "combat" and queuedCount(lane) == 0 then return "in_combat" end
        if reason == "ah_closed" then return "ah_closed" end
    end

    -- The sweep's own searches shut the gate, so it reads as scanning until
    -- `BBB.AH_CANCEL_SEARCH_STALL`; past that something else holds the gate.
    local state = lane
    if running then
        -- The check that starts itself lists what it finds as it goes.
        if state.yields == true and queuedCount(state) > 0 then return "partial_scan" end
        local stall = tonumber(BBB.AH_CANCEL_SEARCH_STALL) or 10
        if ready ~= true and reason == "throttled"
            and (tonumber(state.searchWait) or 0) >= stall then
            return "throttled"
        end
        return "scanning"
    end
    if ready ~= true and reason == "throttled" then return "throttled" end
    -- With no sweep behind the section it reads the player's own listings first, and
    -- with nothing listed there is nothing to scan, whatever task a list holds. With no
    -- plan task in scope the section works those listings, so it waits on their read.
    -- (Under a task list the read is copied only when the lane holds no listing at all.) One that
    -- is not coming leaves the press (AHCancel.lua AHOwnedReadLost).
    -- The player's own check whose listings all left by another hand has nothing behind it either.
    local queued = queuedCount(state)
    local left = state.yields == true and queued == 0 and (tonumber(state.cancelled) or 0) == 0
    if (state.taskUid == nil or left)
        and (#scoped == 0 or (tonumber(state.ownedListed) or 0) == 0) then
        local listed = listedCount()
        if #scoped == 0 and listed == nil and ask("AHOwnedReadLost") ~= true then return "reading" end
        if listed == 0 then
            if #scoped == 0 and #all > 0 then return "wrong_scope" end
            return "no_listings"
        end
    end
    local why = state.reason
    if why == "owned_stale" or why == "visit_query" then return "reading" end
    -- A sweep cut short still shows and arms what it checked.
    if (why == "budget_spent" or why == "throttled" or why == "scan_running")
        and queued > 0 then
        return "partial_scan"
    end
    -- Held before it checked anything; the bar says what holds it.
    if why == "scan_running" then return "unscanned" end
    if why == "budget_spent" then return "budget_spent" end
    if why == "throttled" then return "throttled" end
    if why == "adapter_disabled" then return "adapter_disabled" end
    if why == "adapter_unsupported" then return "adapter_unsupported" end

    if queued == 0 and why == "rescan_required" then return "rescan" end
    -- The sweep gave its search way before it checked anything, so the press is what to do next.
    if queued == 0 and ask("AHSearchPreempted", why) == true then return "unscanned" end
    -- The press started nothing; `stateResolver` says why.
    if queued == 0 and state.startRefused == true then return "unscanned" end
    -- No sweep yet, or one stopped before its first answer: not a claim that nothing is undercut.
    local scanned = tonumber(state.scanned) or 0
    if queued == 0 and ((tonumber(state.total) or 0) == 0
            and (why == nil or why == "house_closed" or why == "stopped")
        or why == "stopped" and scanned == 0 and (tonumber(state.cancelled) or 0) == 0) then
        return "unscanned"
    end
    if queued == 0 then return "empty" end
    local total = tonumber(state.total) or 0
    if total > 0 and scanned < total then return "partial_scan" end
    return "ready"
end

-- One repaint on the next frame per burst of events; a hidden mount is only marked dirty.
local scheduleRefresh = Surface.refreshScheduler(function()
    check.fresh = false
    return BBB:CancelScanRefresh()
end)

function check.on()
    return BBB.FIRST_OPEN == true and type(BBB.AHCancelScanAdvance) == "function"
end

function check.seen()
    for _, view in ipairs(views) do
        if Surface.viewIsVisible(view) then return true end
    end
    return false
end

-- A website cancel task writes receipts and moves a cursor, so it never starts without a press.
function check.owed()
    return check.wanted and check.on() and visitOpen and not check.stopped
        and startTaskUid() == BBB.AH_CANCEL_LOCAL_UID
end

-- With nothing listed the check stays owed, for the first auction put up.
function check.begin()
    local lane = laneState()
    if check.on() and (tonumber(lane.ownedListed) or 0) == 0 and listedCount() == 0 then
        check.wanted = true
        return false
    end
    if check.fresh or not check.owed() or not check.seen() then return false end
    if fighting or BBB.ActionKit.inCombat("open") then return false end
    check.wanted = false
    if lane.pending == true then return false end
    if lane.taskUid ~= nil and lane.taskUid ~= BBB.AH_CANCEL_LOCAL_UID then return false end
    if ask("AHCancelScanStands") == true then return false end
    check.forget()
    local started, why = ask("AHCancelScanStart", BBB.AH_CANCEL_LOCAL_UID)
    -- Tried again once the market scan is through, or once the list holds the first auction.
    check.wanted = started ~= true and (why == "scan_running" or why == "no_items")
    return true
end

-- ── The presses ─────────────────────────────────────────────────────────────

-- Not the row the list highlights: with nothing picked, that is the armed default proposal.
BBB._seams.CancelScanSelection = function() return selected end

-- Stands down a press that ended or was armed for the old listing, never one in flight.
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
    -- The second click of the double-click that opened the section must not pick another row.
    if fromList and check.settling(check.pickAt) then
        BBB:CancelScanRefresh()
        return false
    end
    check.pick = nil
    if at ~= selected then
        standDownPresses()
        rescanRefused = false
        rereads.current = nil
    end
    selected, check.selectedId, check.selectedToCancel = at, nil, nil
    for _, row in ipairs(at ~= nil and queueRows() or {}) do
        if row.index == at then
            check.selectedId, check.selectedToCancel = row.auctionId, row.verdict == "propose"
        end
    end
    for _, view in ipairs(views) do view.mirror = not fromList end
    readiness.picked = fromList and at or nil
    BBB:CancelScanRefresh()
    readiness.picked = nil
    return true
end

--- --- Opens Undercuts with one of the player's auctions read first and picked once the list shows
--- it. Answers whether the section opened. Retail and WoW Forever only.
function BBB:CancelScanPick(auctionId)
    if not check.on() or auctionId == nil or type(UI.ShowSection) ~= "function" then return false end
    local stopped, before = check.stopped, selected
    check.pick, check.pickAt, check.stopped, selected = auctionId, beltNow(), false, nil
    -- Before the section shows, because its first repaint sends the next lookup.
    ask("AHCancelScanReorder")
    if UI.ShowSection("cancel") ~= true then
        check.pick, check.pickAt, check.stopped, selected = nil, nil, stopped, before
        return false
    end
    BBB:CancelScanRefresh()
    return true
end

function BBB:CancelScanPicked() return check.pick end

function check.forget()
    selected, lastEnding, afterStop, rereads.current = nil, nil, nil, nil
    check.rested = nil
    standDownPresses()
end

-- The player's scan press: `Rescan` re-runs the sweep from the top. Answers whether it
-- started, or the lane's refusal word. A RESCAN IS THE RE-READ AN UNKNOWN WAITS FOR (a
-- cancelled listing is not on the owned list), so the unknown latch is released here, and
-- on Retail and WoW Forever it looks every item up anew (AHCancelScanStart).
function BBB:CancelScanRescan()
    -- Not the last sweep's task: its list may have run out or been replaced, and every press over
    -- it would be refused until a /reload.
    local uid = startTaskUid()
    if uid == nil then
        BBB:CancelScanRefresh()
        return false, "plan_stale"
    end
    -- The lane refuses a second start while a sweep runs.
    if laneState().running == true then ask("AHCancelScanStop", "stopped") end
    check.wanted, check.stopped, check.unseen = false, false, not check.seen()
    local started, reason = ask("AHCancelScanStart", uid, true)
    local lane = laneState()
    if started or lane.pending then
        if type(UI.ClearUnknownLatch) == "function" then pcall(UI.ClearUnknownLatch, uid) end
        skipped = {}
        check.forget()
    end
    -- The refused press left the checked rows armed, so the state says nothing of it and the bar
    -- must.
    rescanRefused = not started and not lane.pending and queuedCount(lane) > 0
    BBB:CancelScanRefresh()
    if started ~= true then return false, reason end
    return true, nil
end

function BBB:CancelScanStop()
    check.wanted, check.stopped = false, true
    local stopped = ask("AHCancelScanStop", "stopped")
    BBB:CancelScanRefresh()
    return stopped == true
end

-- A receipt needs the resident plan's own sequence and task revision, or the server cannot place
-- it.
local function planStamps(taskUid)
    local stamps = ask("WorkflowReceiptStamps", taskUid)
    if type(stamps) ~= "table" then return nil end
    local tasks = ask("WorkflowTasks")
    if type(tasks) ~= "table" then return nil end
    for _, task in ipairs(tasks) do
        if task.taskUid == taskUid then
            stamps.taskRevision = task.revision
            return stamps
        end
    end
    return nil
end

-- Leaves one listing alone and cancels nothing. Answers whether the receipt was recorded.
function BBB:CancelScanSkip(index, auctionId)
    local at = tonumber(index or selected)
    if at == nil then return false end
    for _, row in ipairs(auctionId == nil and queueRows() or {}) do
        if row.index == at then auctionId = row.auctionId end
    end
    if auctionId == nil or ask("UndercutSkip", auctionId) ~= true then
        skipped[at] = true
    else
        -- No event announces a skip, so Auctioning's list is refreshed by hand.
        ask("AuctioningRefresh")
    end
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

function BBB:CancelScanIsSkipped(index)
    local at = tonumber(index)
    if at == nil then return false end
    if skipped[at] == true then return true end
    if BBB.FIRST_OPEN ~= true then return false end
    for _, row in ipairs(queueRows()) do
        if row.index == at then return leftAlone(row) end
    end
    return false
end

-- `priority` is the drop order in a narrow list, the highest first; the item takes the width that
-- is left. `sample` measures every word a column can show, so its width does not move between
-- refreshes.
local COLUMNS = {
    -- Below this width a name such as "Bolt of Woolen Cloth" is cut to make room for Qty.
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 112,
      sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 40, priority = 2,
      sortable = false, justify = "RIGHT" },
    -- Both prices are per item, though the listings are stacks.
    { key = "yourPrice", cell = "money", titleKey = "AUC_CANCEL_COL_PRICE_EACH",
      titleFallback = "Yours each", sortable = false },
    { key = "lowest", cell = "money", titleKey = "AUC_CANCEL_COL_LOWEST_EACH",
      titleFallback = "Lowest each", priority = 3, sortable = false },
    { key = "timeLeft", cell = "text", titleId = "TIME_LEFT", width = 60, priority = 4,
      sortable = false, lead = true,
      sample = function() return widestWord(TIME_LEFT_TEXT, "body") end },
    { key = "verdict", cell = "badge", titleId = "REASON", width = 48,
      sortable = false,
      sample = function() return widestWord(VERDICT_WORD, "body") end },
}

-- Uses the list's own arithmetic, so the two cannot disagree on the width.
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

-- The real time left on Retail and WoW Forever, else the client's band in words.
local function timeLeftWords(model, now)
    local text = nil
    if BBB.FIRST_OPEN == true and type(BBB.AuctionTimeLeftText) == "function" then
        text = BBB.AuctionTimeLeftText(model.endsAt, now)
    end
    if text ~= nil then return text end
    local resolver = TIME_LEFT_TEXT[tonumber(model.timeLeftBand) or 0]
    return resolver and resolver() or ""
end

-- Adds the Cheaper column on Retail and WoW Forever. Decided at the first build, because
-- FirstOpen.lua loads after this file.
function provider.fitClient()
    if BBB.FIRST_OPEN ~= true or provider.fitted then return end
    provider.fitted = true
    for index, column in ipairs(COLUMNS) do
        if column.key == "timeLeft" then
            column.priority, column.yields, column.sample = 5, "words", function()
                if type(BBB.AuctionTimeLeftText) ~= "function" then
                    return widestWord(TIME_LEFT_TEXT, "body")
                end
                return widestWord({
                    function() return BBB.AuctionTimeLeftText(23 * 3600 + 59 * 60, 0) or "" end,
                    function() return BBB.AuctionTimeLeftText(47 * 3600, 0) or "" end,
                }, "body")
            end
            table.insert(COLUMNS, index, { key = "cheaper", cell = "num", width = 44,
                titleKey = "AUC_COL_CHEAPER", titleFallback = "Cheaper", priority = 4,
                sortable = false, justify = "RIGHT", sample = "9999+", inset = 4,
                hint = function()
                    return label("AUC_COL_CHEAPER_TIP", "Units listed for less than yours.")
                end })
            break
        end
    end
    provider.cache = (type(UI.RowCache) == "function") and UI.RowCache(COLUMNS) or nil
end

-- The Item column's `want`: spaces between coins give way before a name is cut.
for i = 1, #COLUMNS do
    if COLUMNS[i].key == "item" then
        COLUMNS[i].want = function(measure)
            local best, widest = nil, -1
            for _, model in ipairs(provider.rows) do
                local name = provider.nameOf(model)
                if type(name) == "string" and name ~= "" and measure(name) > widest then
                    best, widest = name, measure(name)
                end
            end
            return best
        end
    end
end

function provider:count() return #self.rows end

function provider:idFor(index)
    local row = self.rows[index]
    if row == nil then return nil end
    return tostring(row.index or index)
end

-- One resolver per count, so scrolling builds nothing.
local COUNT_WORDS, countWords = {}, 0

local function countResolver(n)
    local fn = COUNT_WORDS[n]
    if fn == nil then
        if countWords >= 256 then COUNT_WORDS, countWords = {}, 0 end
        local text = BBB.FormatLabel("LOGISTICS_CONTEXT_QTY", "×%d", n)
        fn = function() return text end
        COUNT_WORDS[n], countWords = fn, countWords + 1
    end
    return fn
end

-- Writes the count after the item's name where the list has no Qty column. `free` is the blank
-- before the price's figure, which the count may use before the name is narrowed.
local function paintRowCount(row, cell, count, column, free)
    local n = tonumber(count)
    if n ~= nil then n = math.floor(n) end
    if n ~= nil and n <= 1 then n = nil end
    column, free = tonumber(column), tonumber(free) or 0
    local name = n ~= nil and call(cell.text, "GetText") or nil
    if cell._cancelCountSet and cell._cancelCount == n and cell._cancelColumn == column
        and cell._cancelName == name and cell._cancelFree == free then
        return
    end
    cell._cancelCountSet, cell._cancelCount, cell._cancelColumn = true, n, column
    cell._cancelName, cell._cancelFree = name, free
    local region = cell.countText
    if region == nil then
        if n == nil then return end
        region = UI.Label(row, { font = "small", color = "text.mid" })
        if region == nil then return end
        cell.countText = region
    end
    local sized = column ~= nil and type(cell.SetCellWidth) == "function"
        and type(cell.NameInset) == "function"
    if n == nil or not sized then
        clearLabel(region)
        call(region, "Hide")
        if sized and cell._cancelNarrow then
            cell._cancelNarrow = nil
            cell:SetCellWidth(column)
        end
        return
    end
    setResolver(region, countResolver(n))
    call(region, "Show")
    local gap = themeSpace("sm", 4)
    local inset = cell:NameInset()
    -- The name as drawn: whole, or cut at its column's edge.
    local words = math.min(math.ceil(UI.TextWidth(cell.text, 0)), math.max(column - inset, 0))
    local over = inset + words + gap + math.ceil(UI.TextWidth(region, 0)) - column
    if free > 0 then over = over - free end
    if over > 0 then
        words = math.max(words - over, 0)
        cell._cancelNarrow = true
        cell:SetCellWidth(inset + words)
    elseif cell._cancelNarrow then
        cell._cancelNarrow = nil
        cell:SetCellWidth(column)
    end
    call(region, "ClearAllPoints")
    call(region, "SetPoint", "LEFT", cell, "LEFT", inset + words + gap, 0)
end

-- The item string of a WoW Forever variant (its house suffix), or nil where the item id is enough.
local function versionLink(itemId, houseSuffix)
    local suffix = tonumber(houseSuffix)
    if itemId == nil or suffix == nil or suffix <= 0 then return nil end
    local link = ask("ItemVersionString", itemId, suffix)
    return type(link) == "string" and link or nil
end

-- The variant's whole name ("Short Bastard Sword of the Bear") and the ending that tells it apart;
-- nil for a plain item or one the client has not named yet.
local function versionName(itemId, houseSuffix)
    if versionLink(itemId, houseSuffix) == nil then return nil end
    local name, _, tail = ask("ItemVersionName", itemId, tonumber(houseSuffix))
    if type(name) ~= "string" or name == "" then return nil end
    return name, tail
end

-- A variant's ending is never cut, because it is what tells it apart.
local function drawItem(cell, itemId, houseSuffix)
    if type(cell) ~= "table" or type(cell.SetItem) ~= "function" then return end
    local link, name, tail = versionLink(itemId, houseSuffix), versionName(itemId, houseSuffix)
    if name == nil or type(cell.BindItem) ~= "function" then
        cell:SetItem(itemId)
        call(cell, "SetExactLink", link)
        return
    end
    local ns = rawget(_G, "C_Item")
    local read = type(ns) == "table" and ns.GetItemQualityByID or nil
    local ok, quality = false, nil
    if type(read) == "function" then ok, quality = pcall(read, itemId) end
    cell:BindItem(itemId, name, ok and tonumber(quality) or nil, link, tail)
end

function provider.nameOf(model)
    return versionName(model.itemId, model.houseSuffix)
        or (type(UI.ItemName) == "function" and UI.ItemName(model.itemId) or nil)
end

-- On a row marked Lowest, "Lowest each" says the lowest is the player's own.
local function leadsRow(model)
    return BBB.FIRST_OPEN == true and type(model) == "table" and not leftAlone(model)
        and verdictToken(model) == "top_listed"
end

local function paintLowest(region, model)
    if leadsRow(model) and type(region.SetResolver) == "function" then
        -- The glyph first, so the word takes its muted ink.
        region:SetCopper(nil)
        region:SetResolver((tonumber(model.tied) or 0) > 0 and TEXT.lowestTied
            or TEXT.lowestYours)
        return
    end
    region:SetCopper(model.lowestCopper)
end

function provider.cheaperText(model)
    local units = tonumber(model.cheaper)
    if units == nil or units < 1 then return "" end
    return ("%.0f"):format(units) .. (model.cheaperMore and "+" or "")
end

function provider:bind(row, index)
    local cells = row.cells
    local model = self.rows[index]
    if type(cells) ~= "table" or model == nil then return end
    self.drawnBy = row._list
    drawItem(cells.item, model.itemId, model.houseSuffix)
    if cells.qty ~= nil and type(cells.qty.SetNumber) == "function" then
        cells.qty:SetNumber(model.count)
    end
    if cells.yourPrice ~= nil and type(cells.yourPrice.SetCopper) == "function" then
        cells.yourPrice:SetCopper(model.ownUnitCopper)
    end
    -- After the price, whose blank the count may use.
    local list = row._list
    if cells.item ~= nil and type(list) == "table" and type(list.ColumnShown) == "function"
        and type(list.ColumnWidth) == "function" then
        local count = (not list:ColumnShown("qty")) and model.count or nil
        local free = nil
        if count ~= nil and cells.yourPrice ~= nil then
            free = (tonumber(list:ColumnWidth("yourPrice")) or 0)
                - math.ceil(UI.TextWidth(cells.yourPrice, 0))
        end
        paintRowCount(row, cells.item, count, list:ColumnWidth("item"), free)
    end
    -- `lowestCopper` is nil on rows the lane does not license. Never read `riskCopper` here: with
    -- the own price it gives the market lowest.
    if cells.lowest ~= nil and type(cells.lowest.SetCopper) == "function" then
        paintLowest(cells.lowest, model)
    end
    -- Blank where nobody asks less; "500+" where the house showed only part of them.
    if cells.cheaper ~= nil and type(cells.cheaper.SetRaw) == "function" then
        cells.cheaper:SetRaw(provider.cheaperText(model))
    end
    -- Written while the column is dropped too, so it is current when the width brings it back.
    if cells.timeLeft ~= nil and type(cells.timeLeft.SetUntrusted) == "function" then
        cells.timeLeft:SetUntrusted(self.cache:Get(index, "timeLeft") or "")
    end
    if cells.verdict ~= nil and type(cells.verdict.SetState) == "function" then
        local token = leftAlone(model) and "skipped" or verdictToken(model)
        local badge = VERDICT_BADGE[token] or VERDICT_BADGE.unavailable
        cells.verdict:SetState(badge[1], badge[2])
    end
end

local function onCapital(words)
    if type(words) ~= "string" or type(UI.OpenOnCapital) ~= "function" then return words end
    local ok, raised = pcall(UI.OpenOnCapital, words)
    return ok and type(raised) == "string" and raised or words
end

-- Says when the lowest was read, what the bait rule skipped, and the cheaper units where the list
-- has no column for them. Where others match the player's price, the next price is the player's
-- own, so it says how many do instead.
function provider:hoverLines(_, index, write)
    local model = self.rows[index]
    if type(model) ~= "table" then return end
    local passed = TEXT.passed(model)
    local tied = BBB.FIRST_OPEN == true and tonumber(model.tied) or 0
    local function others()
        local list, cheaper = self.drawnBy, provider.cheaperText(model)
        if BBB.FIRST_OPEN == true and cheaper ~= "" and type(list) == "table"
            and type(list.ColumnShown) == "function" and not list:ColumnShown("cheaper") then
            write:Pair(COLUMN_TEXT.cheaper(), cheaper)
        end
        if tied > 0 then write:Pair(TEXT.othersSamePrice(), ("%.0f"):format(tied)) end
    end
    if tied > 0 and leadsRow(model) then
        others()
        local at, now = tonumber(model.checkedAt), tonumber((ask("ServerNow")))
        if at ~= nil and now ~= nil then write:Age(lowestAgeText(now - at)) end
        if passed ~= nil then write:Text(onCapital(passed)) end
        return
    end
    if model.lowestCopper ~= nil then
        local seconds = BBB.FIRST_OPEN == true and BBB:CancelScanLowestAge(model.index) or nil
        local coins = coinsText(model.lowestCopper)
        if seconds == nil or coins == nil then return end
        local vendor = model.verdict == "left_alone" and tonumber(model.vendorCopper) or nil
        write:Pair(leadsRow(model) and TEXT.nextLowest() or COLUMN_TEXT.lowest(), coins)
        write:Age(lowestAgeText(seconds))
        if vendor ~= nil then
            write:Text(onCapital(model.lowestCopper < vendor
                and label("AUC_SOURCE_VENDOR_MORE", "a vendor pays more")
                or label("AUC_SOURCE_VENDOR_MORE_CUT", "a vendor pays more after the cut")))
        elseif passed ~= nil then
            write:Text(onCapital(passed))
        end
        others()
        return
    end
    others()
    if passed ~= nil then
        write:Text(onCapital(passed))
        return
    end
    if model.verdict ~= "propose" or model.moved then return end
    write:Text(label("AUC_CANCEL_PICK_FOR_LOWEST", "Pick this listing to read its lowest price."))
end

local function refill()
    if provider.cache == nil and type(UI.RowCache) == "function" then
        provider.cache = UI.RowCache(COLUMNS)
    end
    if provider.cache == nil then return provider end
    local rows = {}
    if ROW_BEARING_STATES[BBB:CancelScanState()] then
        rows = queueRows()
        -- Drops a selection that left the queue, or that was picked to cancel and is no longer
        -- proposed.
        if selected ~= nil then
            local present = false
            for _, model in ipairs(rows) do
                if model.index == selected and (check.selectedId == nil
                    or model.auctionId == check.selectedId) then
                    present = model.verdict == "propose" or not check.selectedToCancel
                    break
                end
            end
            if not present then selected = nil end
        end
    end
    provider.rows = rows
    local clock = BBB.FIRST_OPEN == true and ask("ServerNow") or nil
    for index, model in ipairs(rows) do
        -- A band's words last as long as the band; a real time is worded again each minute.
        local band = clock ~= nil and model.endsAt ~= nil and timeLeftWords(model, clock)
            or tonumber(model.timeLeftBand) or 0
        local held = provider.memo[index]
        if held == nil or held.band ~= band then
            provider.memo[index] = { band = band }
            provider.cache:Set(index, "timeLeft", timeLeftWords(model, clock))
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

-- Only a counted row is armed without the player's pick. The tab's number must follow the same rule
-- (`UndercutCounts`).
local function headCounts(model)
    if model.moved or leftAlone(model) then return false end
    if type(BBB.UndercutCounts) == "function" then return BBB:UndercutCounts(model) == true end
    return model.verdict == "propose" and not bidHeld(model)
end

-- Picks the auction My auctions opened the section for once it is listed as one to cancel, and lets
-- it go if the check judged it otherwise or ended without it. `waits` means the client has not
-- loaded its item yet.
function check.takePick()
    if check.pick == nil then return end
    for _, model in ipairs(provider.rows) do
        if model.auctionId == check.pick and headCounts(model) then
            check.pick, check.askedAt = nil, frameNow()
            if selected ~= model.index then
                standDownPresses()
                rescanRefused, rereads.current = false, nil
                selected, check.selectedId, check.selectedToCancel = model.index, model.auctionId, true
                for _, view in ipairs(views) do view.mirror = true end
            end
            return
        end
    end
    local seen = (ask("AHCancelVerdicts") or {})[check.pick]
    if (seen ~= nil and not seen.waits and ask("UndercutCounts", seen) ~= true)
        or (not check.busy(laneState()) and not check.owed()) then
        check.pick = nil
    end
end

-- The player's selection, else the first counted row in the lane's ranking. None while the auction
-- the player clicked elsewhere is still to be read.
local function armableRow()
    if check.pick ~= nil then return nil end
    local rows = provider.rows
    if selected ~= nil then
        for _, model in ipairs(rows) do
            -- A row the lane could not find again is never armed: its listing may be anywhere on
            -- the list, or gone.
            if model.index == selected then return (not model.moved) and model or nil end
        end
        return nil
    end
    for _, model in ipairs(rows) do
        if headCounts(model) then return model end
    end
    return nil
end

-- Over a picked row the head does not count, the bar must name the listing, and the fee over a bid,
-- before a press can cancel it. Answers that line's model and whether it names the fee.
local function caution(model, notice)
    if type(model) ~= "table" or headCounts(model) then return nil end
    local token = leftAlone(model) and "skipped" or verdictToken(model)
    local badge = VERDICT_BADGE[token] or VERDICT_BADGE.unavailable
    local itemId, count = tonumber(model.itemId), math.floor(tonumber(model.count) or 0)
    local fee = BBB.FIRST_OPEN == true and type(notice) == "table" and notice.kind == "cost"
        and tonumber(notice.copper) or nil
    local coins = fee ~= nil and fee > 0 and coinsText(fee) or nil
    local function name()
        local text = versionName(itemId, model.houseSuffix) or (itemId ~= nil
            and type(UI.ItemName) == "function" and UI.ItemName(itemId, scheduleRefresh)) or nil
        if type(text) ~= "string" or text == "" then
            text = itemId ~= nil and TEXT.itemFallback(itemId) or ""
        end
        return text
    end
    return { titleResolver = badge[2], tone = "warn", becauseResolver = function()
        if coins ~= nil then return TEXT.feeNamed(name(), count, coins) end
        return TEXT.anyway(name(), count)
    end }, coins ~= nil
end

local function selectedMoved()
    if selected == nil then return false end
    for _, model in ipairs(provider.rows) do
        if model.index == selected then return model.moved == true end
    end
    return false
end

-- Asks the market again for one listing. `press` is the cancel press a stale stop came from, nil
-- for the guided row's own.
function rereads.ask(press, uid, at, auctionId)
    -- Only one out at a time.
    local previous = rereads.current
    if previous ~= nil and previous.pending then
        if press ~= nil then afterStop = { press = press } end
        return false
    end
    local asking = { index = at, pending = true }
    for _, row in ipairs(queueRows()) do
        if row.index == at then asking.itemId = row.itemId end
    end
    rereads.current = asking
    local asked, why = ask("AHCancelRecheck", uid, at, function(read, flipped)
        rereads.settled(asking, read, flipped)
    end, auctionId)
    if asked ~= true then
        asking.pending = nil
        asking.refusal = why or asking.refusal or "throttled"
    end
    if press ~= nil then afterStop = { press = press } end
    return asked == true
end

-- May come from a timer, which no event repaints on. A picked listing that needs no cancel any more
-- is let go, so no press arms on it.
function rereads.settled(asking, read, flipped)
    asking.pending = nil
    flipped = type(flipped) == "table" and flipped or {}
    if selected ~= nil and flipped[selected] ~= nil then selected = nil end
    if rereads.current == asking then
        if read ~= true then
            if asking.refusal == nil then asking.refusal = "price_unread" end
        elseif flipped[asking.index] ~= nil then
            asking.led = flipped[asking.index]
        end
    end
    scheduleRefresh()
end

function rereads.ledText()
    local current = rereads.current
    if current == nil or current.led == nil then return "" end
    local itemId = tonumber(current.itemId)
    local name = itemId ~= nil and type(UI.ItemName) == "function"
        and UI.ItemName(itemId, scheduleRefresh) or nil
    if type(name) ~= "string" or name == "" then
        name = itemId ~= nil and TEXT.itemFallback(itemId) or ""
    end
    local said = TEXT.recheckLed(current.led, name)
    for _, model in ipairs(provider.rows) do
        if model.index == current.index then
            local passed = TEXT.passed(model)
            if passed ~= nil then said = said .. " " .. onCapital(passed) .. "." end
            break
        end
    end
    return said
end

-- Past the press's window the guided row offers Check the price instead of telling the player to
-- cancel. The market is read only on that press, so a window left open spends no search.
function rereads.guidedCheck(bar, press, model, reviewing)
    if model == nil or reviewing or type(bar) ~= "table" or bar.check == nil then return nil end
    if call(press, "Mechanism") ~= "player-executes" then return nil end
    if ask("AHCancelReadingAged", currentTaskUid(), model.index) ~= true then return nil end
    return bar.check
end

function rereads.check()
    local armed = BBB:CancelScanArmable()
    local uid = currentTaskUid()
    if armed ~= nil and not armed.rechecking
        and ask("AHCancelReadingAged", uid, armed.index) == true then
        rereads.ask(nil, uid, armed.index, armed.auctionId)
    end
    BBB:CancelScanRefresh()
end

-- Repaints once when the reading behind the press goes stale, without polling. `REPAINT_LAG` covers
-- the difference between the two clocks.
rereads.REPAINT_LAG = 0.1

function rereads.bookAge(view, model)
    local at, now = tonumber(model.lowestAt), frameNow()
    local window = ask("AHCancelReadingMaxAge")
    local timer = _G.C_Timer
    if at == nil or now == nil or now < at or type(window) ~= "number" or type(timer) ~= "table"
        or type(timer.After) ~= "function" then
        return false
    end
    local key = tostring(model.index) .. ":" .. tostring(at)
    if view.ageBooked == key then return false end
    view.ageBooked = key
    pcall(timer.After, math.max(0, at + window - now) + rereads.REPAINT_LAG, function()
        BBB:CancelScanRefresh()
    end)
    return true
end

-- In whole seconds, or nil.
function BBB:CancelScanLowestAge(index)
    -- Reads the rows this refresh already copied; the lane's queue is copied again only for a
    -- listing they lack.
    local at, found = nil, false
    for _, row in ipairs(provider.rows) do
        if row.index == index then at, found = tonumber(row.lowestAt), true end
    end
    if not found then
        for _, row in ipairs(queueRows()) do
            if row.index == index then at = tonumber(row.lowestAt) end
        end
    end
    if at == nil then return nil end
    local now = frameNow()
    if now == nil or now < at then return nil end
    return math.floor(now - at)
end

-- When the owned list was read, on the clock Confirm.lua ages a press by. Taken from the read's age
-- rather than stamped, so repaints do not make an old reading look new.
local function ownedReadingAsOf()
    local age = ask("AHOwnedAge")
    if type(age) ~= "number" or age ~= age or age < 0 then return nil end
    local now = beltNow()
    if now == nil then return nil end
    return now - age
end

--- --- A copy of the row a press would act on, or nil. Refills first, because the sweep re-orders
--- its queue with every listing it judges.
function BBB:CancelScanArmable()
    refill()
    local model = armableRow()
    if model == nil then return nil end
    local out = {}
    for key, value in pairs(model) do out[key] = value end
    return out
end

-- While a press shows a stop, the highlight, the item and the detail stay on the listing it stopped
-- on. Answers whether it stands on a stop, and the row.
local function reviewedRow(bar)
    local press = type(bar) == "table" and bar.cancel or nil
    local ctx = call(press, "Phase") == "review" and call(press, "Context") or nil
    local index = type(ctx) == "table" and ctx.index or nil
    if index == nil then return false, nil end
    for _, model in ipairs(provider.rows) do
        if model.index == index and (ctx.auctionId == nil or model.auctionId == ctx.auctionId) then
            return true, model
        end
    end
    return true, nil
end

-- Leaves the armed listing alone, or the one a stop is about, and takes the stop down.
local function skipArmed(view)
    local reviewing, model = reviewedRow(type(view) == "table" and view.bar or nil)
    if not reviewing then model = armableRow() end
    if reviewing then standDownPresses() end
    if model == nil then
        if reviewing then scheduleRefresh() end
        return false
    end
    -- The next proposal arms under the pointer that just clicked, so it waits out the dwell
    -- (`settleFor`).
    local press = type(view) == "table" and type(view.bar) == "table" and view.bar.cancel or nil
    if not reviewing and press ~= nil then
        afterStop = { press = press, from = model.index, keepFrom = true }
    end
    -- After a press that ended on this listing, the ending comes down too, so the next listing
    -- arms.
    local ended = not reviewing and call(press, "Phase") == "done"
    local stored = BBB:CancelScanSkip(model.index, model.auctionId)
    if ended then
        lastEnding = nil
        standDownPresses()
        BBB:CancelScanRefresh()
    end
    return stored
end

-- ── One view ────────────────────────────────────────────────────────────────

local inFlight = Surface.inFlight

-- The lane hands out copies, so outcomes are compared by field; `serial` tells two alike cancels
-- apart.
local OUTCOME_FIELDS = { "serial", "outcome", "reasonCode", "basis", "taskUid", "itemId",
    "count", "totalCopper", "cancelCostCopper", "refundedDepositCopper" }

local function sameOutcome(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for _, key in ipairs(OUTCOME_FIELDS) do
        if a[key] ~= b[key] then return false end
    end
    return true
end

-- The next click of a press that stopped on changed numbers. It takes the numbers shown and cancels
-- nothing: a separate click agrees to them. Answers a difference to stop on again, or nil.
-- - Numbers that moved since the stop was drawn are not taken.
-- - A listing that is gone stops once more under "Show the next listing".
-- - A legacy row the list cannot place stays selected and unarmed.
local function takeNewNumbers(index, diff, auctionId)
    rescanRefused = false
    local taken, why, again = ask("AHCancelAcceptNumbers", currentTaskUid(), index, diff,
        auctionId)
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

-- The next proposal arms a frame after a click, on the spot just clicked. The returned instant goes
-- into the context as `shownAt`, and `UI.ConfirmButton` ignores a click until
-- `UI.CONFIRM_SETTLE_SECONDS` later.
local function settleFor(press, model, phase)
    local pending = afterStop
    if type(pending) ~= "table" or pending.press ~= press or model == nil then return nil end
    if phase == "review" then return nil end
    if pending.index == nil then
        if model.index == pending.from then
            -- After a stop, the same listing is the player's own review. After a cancel or Skip
            -- (`keepFrom`) it is a paint that has not moved on yet.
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

local function barOf(press)
    for _, view in ipairs(views) do
        local bar = view.bar
        if type(bar) == "table" and bar.cancel == press then return bar end
    end
    return nil
end

-- Said on the greyed try press once the game refused Cancel next, until the visit ends.
local TRY_REFUSED = { key = "AUC_CANCEL_TRY_REFUSED", fallback = "The game refused Cancel next"
    .. " on this visit; cancel in the auction house's own window." }
local TRY_TIP = { key = "AUC_CANCEL_TRY_TIP", fallback = "This turns on Cancel next, which"
    .. " cancels the highlighted listing in one click. If the game blocks Cancel next, you get a"
    .. " blocked-action message and nothing is cancelled." }

-- The lane's own words come first, because the arm registry has none for its refusals. A refusal
-- that leaves the listing up adds the two ways on.
local REFUSALS_MOVING_ON = { client_refused = true }

local function failureWords(code)
    local words = ask("AHCancelBlockText", code)
    if type(words) ~= "string" or words == "" then return nil end
    if REFUSALS_MOVING_ON[code] then return TEXT.failedNext(words) end
    return words
end

-- Not in the separate window, whose column cannot hold this slot beside Skip and the scan press.
local function tryInSlot(view)
    return BBB.FIRST_OPEN == true and view.mode ~= "compact"
end

local function tryWords() return UI.TryButtonText(UI.ConfirmCaption("CANCEL_NEXT")) end

-- One width for every word the slot can show, so the press stays put when its caption or mechanism
-- changes.
local function fitPrimarySlot(view)
    local bar = view.bar
    if type(bar) ~= "table" then return end
    local press = bar.cancel
    local family
    if press ~= nil then
        local guided = call(press, "Mechanism") == "player-executes"
        if not tryInSlot(view) then
            family = { press }
            if guided and bar.check ~= nil then
                family = { bar.check, "CANCEL_NEXT", UI.DiffReviewCaption,
                    UI.DiffNextListingCaption }
            end
        else
            -- A guided press measures as no caption, so its family names Cancel next's words.
            family = guided
                and { "CANCEL_NEXT", UI.DiffReviewCaption, UI.DiffNextListingCaption }
                or { press }
            family[#family + 1] = tryWords
            if bar.check ~= nil then family[#family + 1] = bar.check end
        end
    end
    view.slotTry = tryInSlot(view)
    call(bar, "SetPrimaryFamily", family)
end

-- The click on Enable Cancel next re-lays the row, so a double-click's second click could land on
-- Skip, the pause or the scan press.
local function settling(view)
    return not tryInSlot(view) and type(UI.ConfirmJustClimbed) == "function"
        and UI.ConfirmJustClimbed("cancel") == true
end

-- ── Cancel next's readiness (Retail and WoW Forever) ───────────────────────
-- While the game's message gate is shut, or just after its listing changed, the press stays in
-- place drawn not ready. The bar names the wait only past `QUIET_WAIT` seconds.
readiness.QUIET_WAIT = 2
readiness.GATE_EVENTS = { "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" }

function readiness.on()
    return ask("AHVisitUncounted") == true
end

function readiness.figuresOf(ctx)
    return type(ctx) == "table" and ctx.figures or nil
end

-- The click proves the listing against the client's list again, so only the market reading ages
-- here. Must match the age check in `AHCancelConfirm`; nil uses the kit's own bound.
function readiness.window()
    return readiness.on() and tonumber(ask("AHCancelReadingMaxAge")) or nil
end

-- For an undercut, the instant of the market reading on the clock Confirm.lua reads, held so that
-- it does not drift between repaints; else the read of the owned list.
function readiness.asOf(view, model)
    local at = tonumber(model.lowestAt)
    if not readiness.on() or model.ruleKind ~= "undercut" or at == nil then
        return ownedReadingAsOf()
    end
    local held = view.readAsOf
    if held == nil or held.at ~= at then
        local now, belt = frameNow(), beltNow()
        if now == nil or belt == nil then return ownedReadingAsOf() end
        held = { at = at, asOf = belt - (now - at) }
        view.readAsOf = held
    end
    return held.asOf
end

-- Everything a click agrees to, as one key: a change of any of it starts the dwell again.
function readiness.figuresKey(model, shownCost)
    if not readiness.on() then return nil end
    return table.concat({ tostring(model.index), tostring(model.auctionId),
        tostring(model.itemId), tostring(model.houseSuffix), tostring(model.count),
        tostring(model.ownUnitCopper), tostring(model.verdict), tostring(shownCost),
        tostring(model.bid) }, "\1")
end

-- `shuts` stays true once the gate has been seen shut.
function readiness.gateShut()
    local shut = readiness.on() and ask("AHPostGateOpen") == false
    if shut then readiness.shuts = true end
    return shut
end

-- The client may reopen the gate with no event, so it is read again each second while a press is
-- held.
function readiness.poll()
    if readiness.polling or type(BBB.ClientAfter) ~= "function" then return end
    readiness.polling = true
    if not BBB.ClientAfter(1, function()
        readiness.polling = nil
        if visitOpen then scheduleRefresh() end
    end) then
        readiness.polling = nil
    end
end

-- Whether the primary press would send the game a message on its click, which a shut gate must
-- hold. A stop's own click sends nothing and is never held.
function readiness.offered(bar, primary)
    if type(bar) ~= "table" or primary == nil then return false end
    if primary == bar.check then
        if fighting or BBB.ActionKit.inCombat("open") then return false end
        local armed = BBB:CancelScanArmable()
        return not (type(armed) == "table" and armed.rechecking == true)
    end
    local phase = call(primary, "Phase")
    return primary == bar.cancel and not inFlight(primary)
        and (phase == "armed" or phase == "stale")
        and call(primary, "Mechanism") == "insecure-call"
end

function readiness.notReadyText() return UI.NotReadyText("cancel") end

function readiness.holdCheck(press)
    call(press, "SetReason", "UI_CONFIRM_NOT_READY", readiness.notReadyText)
end

-- Draws the press not ready while the gate is shut or a bid's fee is being read. `gateSince` dates
-- the hold for the bar.
function readiness.hold(view, press, primary, readingBid)
    local held = readiness.offered(view.bar, primary) and (readingBid or readiness.gateShut())
    if press ~= nil then call(press, "SetNotReady", held and press == primary) end
    if not held then
        view.gateSince = nil
        return false
    end
    readiness.poll()
    if view.gateSince == nil then
        view.gateSince = frameNow()
        if type(BBB.ClientAfter) == "function" then
            BBB.ClientAfter(readiness.QUIET_WAIT + 0.05, scheduleRefresh)
        end
    end
    return true
end

function readiness.named(view)
    local since, now = view.gateSince, frameNow()
    return since ~= nil and now ~= nil and now - since >= readiness.QUIET_WAIT
end

function readiness.waitText()
    return ask("AHReadyText", "throttled") or ""
end

-- Greys the press inside the event that shut the gate, ahead of the repaint.
function readiness.gateSent()
    if not readiness.gateShut() then return end
    for _, view in ipairs(views) do
        local bar = view.bar
        local primary = type(bar) == "table" and bar:Primary() or nil
        if readiness.offered(bar, primary) then
            if primary == bar.check then
                readiness.holdCheck(primary)
            else
                call(primary, "SetNotReady", true)
            end
        end
    end
end

-- ── What the check that starts itself leaves to the player ─────────────────

-- Seconds before the check looks again while the pointer is on Cancel next.
check.POINTER_LOOK = 0.5

--- --- The auction key met Cancel next while it waits, so the check gives way and the key's next
--- press finds it ready.
function BBB:CancelScanDeadPress()
    if not check.on() or not visitOpen or not check.seen() or armableRow() == nil then return false end
    check.askedAt = frameNow()
    return true
end

--- --- Why the check's next search must wait, and in how many seconds to look again; nil to go on.
--- The game takes one message at a time, so a ready listing leaves it to the player: while the
--- pointer is on Cancel next, for some seconds after a cancel, a waiting key press or an auction
--- clicked on My auctions, and once per check when the first proposals are in.
function BBB:CancelScanHoldsCheck()
    local seen = false
    -- Counts what the last answer found.
    refill()
    check.takePick()
    local ready = armableRow() ~= nil
    for _, view in ipairs(views) do
        if Surface.viewIsVisible(view) then
            seen = true
            local press = type(view.bar) == "table" and view.bar.cancel or nil
            if ready and press ~= nil and view.bar:Primary() == press
                and call(press, "Mechanism") == "insecure-call"
                and BBB.PlainValue(call(press, "IsMouseOver")) == true then
                return "pointer", check.POINTER_LOOK
            end
        end
    end
    if #views > 0 and not seen and not check.unseen then return "hidden" end
    local since, now = ask("AHCancelSincePress"), frameNow()
    if ready and not check.rested and not fighting and not readiness.gateShut() and readiness.shuts
        and (tonumber(laneState().known) or 0) == 0 then
        check.rested, check.askedAt = true, now
    end
    local asked = check.askedAt ~= nil and now ~= nil and now - check.askedAt or nil
    if asked ~= nil and asked >= 0 and (since == nil or asked < since) then since = asked end
    local rest = tonumber(BBB.AH_CANCEL_CHECK_REST_SECONDS) or 5
    if ready and type(since) == "number" and since < rest then return "rest", rest - since end
    return nil
end

-- A reason key and its words, for the hover of a greyed Cancel next.
check.WHY = {
    no_listings = { "AUC_CANCEL_TITLE_NO_LISTINGS", "Nothing listed" },
    wrong_scope = { "AUC_CANCEL_TITLE_WRONG_SCOPE", "Not for this character" },
    reading = { "AUC_CANCEL_READING", "reading your auctions." },
    checking = { "AUC_CANCEL_SCANNING", "checking the market." },
    unchecked = { "AUC_CANCEL_TITLE_UNSCANNED", "Not checked yet" },
    none = { "AUC_CANCEL_HEAD_NONE", "Nothing to cancel" },
}
-- Nothing was checked and no check is under way, so the scan press leads.
check.UNCHECKED = { unscanned = true, rescan = true, budget_spent = true }

function check.busy(lane)
    return lane.running == true or lane.holding ~= nil or lane.pending == true
end

function check.grey(press, state, lane)
    local why = check.WHY[state]
    if state ~= "no_listings" and state ~= "wrong_scope" then
        if fighting or BBB.ActionKit.inCombat("open") then
            if press._reasonId ~= "IN_COMBAT" or call(press, "IsUIEnabled") ~= false then
                call(press, "SetReason", "IN_COMBAT")
            end
            return
        end
        why = ((lane.pending == true or state == "reading") and check.WHY.reading)
            or (check.busy(lane) and check.WHY.checking)
            or (check.UNCHECKED[state] and check.WHY.unchecked) or check.WHY.none
    end
    if press._reasonKey ~= why[1] or call(press, "IsUIEnabled") ~= false then
        call(press, "SetReason", why[1], why[2])
    end
end

-- The head and the list already name the check that starts itself, so the bar speaks only over a
-- slow read of the list or the game's throttling.
function check.quiet(view, state, lane)
    local own = check.on() and (lane.yields == true or lane.pending == true or check.owed())
    if state ~= "reading" then view.readingSince = nil end
    if not own or state == "throttled" then return false end
    if state ~= "reading" then return true end
    local now = frameNow()
    if view.readingSince == nil then
        view.readingSince = now
        if type(BBB.ClientAfter) == "function" then
            BBB.ClientAfter(readiness.QUIET_WAIT + 0.05, scheduleRefresh)
        end
    end
    return now == nil or view.readingSince == nil
        or now - view.readingSince < readiness.QUIET_WAIT
end

-- Times left and ages are worded by the minute.
function check.minute()
    if check.ticking or not check.on() or #provider.rows == 0
        or type(BBB.ClientAfter) ~= "function" then
        return
    end
    check.ticking = true
    if not BBB.ClientAfter(60, function()
        check.ticking = nil
        if visitOpen and check.seen() then scheduleRefresh() end
    end) then
        check.ticking = nil
    end
end

-- Whether `at` is so recent that a click now was aimed at what stood there before.
function check.settling(at)
    local now = beltNow()
    return check.on() and at ~= nil and now ~= nil
        and now - at < (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4)
end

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
        -- Required at build: a refused cancel falls back to guided manual. No `secure` block,
        -- because the only button to forward to is Blizzard's own cancel, which acts on the
        -- owner-list selection this addon never writes and skips the checks in `AHCancelConfirm`.
        guided = { instructionId = "GENERIC",
            tryInstruction = BBB.FIRST_OPEN == true and TEXT.guidedTry or nil },
        tryRefused = TRY_REFUSED,
        tryTip = BBB.FIRST_OPEN == true and TRY_TIP or nil,
        failureSentence = failureWords,
        -- A stop's own click only takes numbers, so it is not held.
        drawSettle = function()
            return readiness.on() and call(press, "Phase") == "armed"
        end,
        freshnessMax = readiness.window,
        figuresOf = readiness.figuresOf,
        -- Takes the new numbers rather than running the cancel against the ones the stop refused.
        onReview = function(ctx, diff)
            local shown = type(ctx) == "table" and ctx or {}
            return takeNewNumbers(tonumber(shown.index), diff, shown.auctionId)
        end,
        -- `attempted` opens the watch the paint settles from; an ending stays on the bar until the
        -- player moves on.
        outcome = function(ctx, result, code)
            if result == "attempted" then
                afterStop = nil
                rescanRefused = false
                rereads.current = nil
                if call(press, "Mechanism") == "insecure-call" then
                    cancelWatch = { press = press, before = ask("AHCancelOutcome"),
                        index = type(ctx) == "table" and ctx.index or nil }
                end
                return
            end
            if result == "blocked" then
                lastEnding = nil
                afterStop = { press = press,
                    from = type(ctx) == "table" and ctx.index or nil }
                -- The detail must price the listing the stop shows.
                scheduleRefresh()
                return
            end
            -- Nothing was called: the reading was too old. The listing's market is read again and
            -- the press comes back over the new verdict.
            if result == "failed" and code == "price_stale" then
                local shown = type(ctx) == "table" and ctx or {}
                rereads.ask(press, currentTaskUid(), shown.index, shown.auctionId)
                if cancelWatch ~= nil and cancelWatch.press == press then cancelWatch = nil end
                call(press, "Disarm")
                scheduleRefresh()
                return
            end
            local index = type(ctx) == "table" and ctx.index or nil
            -- Whether the game was handed the cancel that failed; the repainted ending keeps saying
            -- so.
            local drawn = result == "failed" and call(bar, "Model") or nil
            lastEnding = { press = press, result = result, code = code, index = index,
                handed = type(drawn) == "table" and drawn.failed == true or nil }
            -- The kit latches the whole task on an unknown, which would grey Cancel next for every
            -- other listing of the sweep. This listing already left the queue and no press reaches
            -- it until a read finds it again, so the latch can go.
            if result == "unknown" then
                local uid = type(ctx) == "table" and ctx.taskUid or nil
                if uid ~= nil and type(UI.ClearUnknownLatch) == "function" then
                    pcall(UI.ClearUnknownLatch, uid)
                end
                bar:SetState(endingState(lastEnding))
            end
            -- The next proposal may arm under a double-click, so it waits out the dwell first.
            if result == "confirmed" or result == "unknown" or result == "failed" then
                afterStop = { press = press, keepFrom = true, from = index }
            end
            -- The widget's deadline can pass before the lane's window closes, so this unknown is
            -- checked against what the lane saw.
            if result == "unknown" and cancelWatch ~= nil and cancelWatch.press == press then
                cancelReconcile = { press = press, before = cancelWatch.before,
                    taskUid = type(ctx) == "table" and ctx.taskUid or nil, tries = 0 }
            end
            if cancelWatch ~= nil and cancelWatch.press == press then cancelWatch = nil end
            scheduleRefresh()
        end,
        -- Reads the client's own list again inside this click: by auction id on the modern house,
        -- by index and identity on the legacy one. Only the auction the bar shows may be cancelled.
        revalidate = function(ctx)
            local shown = type(ctx) == "table" and ctx or {}
            local held, diff = ask("AHCancelIdentity", currentTaskUid(), shown.index,
                shown.auctionId)
            if held ~= true then
                return false, type(diff) == "table" and diff or { reason = "identity_unprovable" }
            end
            local model = BBB:CancelScanArmable()
            if model == nil or (shown.index ~= nil and model.index ~= shown.index)
                or model.auctionId ~= shown.auctionId then
                return false, { reason = "listing_gone" }
            end
            return true
        end,
        -- Reads the owned list again, and the market too where that reading aged out; the press
        -- re-arms on the answers.
        onRefresh = function(ctx)
            ask("AHOwnedRead", { force = true })
            local uid, shown = currentTaskUid(), type(ctx) == "table" and ctx or {}
            if ask("AHCancelReadingAged", uid, shown.index) == true then
                rereads.ask(press, uid, shown.index, shown.auctionId)
            end
            rescanRefused = false
            scheduleRefresh()
        end,
        perform = function(ctx)
            local uid = currentTaskUid()
            local ok, reason, detail = ask("AHCancelConfirm", uid, {
                index = ctx and ctx.index or nil,
                auctionId = ctx and ctx.auctionId or nil,
                shownCostCopper = ctx and ctx.shownCostCopper or nil,
            })
            -- A frame later, after the widget has entered its pending window, so the repaint cannot
            -- re-arm the press this click made.
            scheduleRefresh()
            if ok == true then return true end
            local diff = type(detail) == "table" and detail.diff or nil
            if reason == "revalidation_diff" and type(diff) == "table"
                and diff.field == "cancelCost" and diff.now == nil then
                -- The lane asked the game for the bid; keep this press for the repaint its answer
                -- brings.
                if cancelWatch ~= nil and cancelWatch.press == press then cancelWatch = nil end
                return false, reason, nil, true
            end
            return false, (type(reason) == "string" and reason) or "client_error"
        end,
    })
    bar.cancel = press
    -- The separate window has no room for what a cancel loses, so the press's hover says it.
    if press ~= nil then
        press._hintFn = function()
            if view.mode ~= "compact" or view.loses == nil or call(press, "Phase") ~= "armed" then
                return nil
            end
            return onCapital(view.loses())
        end
    end
    if press ~= nil then call(press, "Hide") end
    if bar:Primary() ~= nil and bar:Primary() ~= press then bar:SetPrimary(nil) end
    fitPrimarySlot(view)
    return press ~= nil
end

-- Tried in this order. A neutral house is answered first with its own sentence, and the arm
-- registry's catch-all ("press the button again") never counts as an answer.
local REFUSAL_RESOLVERS = { "AHCancelRefusalText", "AHReadyText", "ActionReasonText",
    "ActionArmRefusalText" }

-- Whether the scan press would start a plan task that this neutral house refuses.
local function refusedAtThisHouse(lane)
    if lane.running == true then return false end
    return neutralRefused(startTaskUid())
end

local function startRefusalText()
    local lane = laneState()
    local word = lane.startRefusal or lane.reason
    if lane.startRefused ~= true or type(word) ~= "string" then
        -- Said before the press, which stands greyed under the same words.
        if not refusedAtThisHouse(lane) then return nil end
        word = "neutral_house"
    end
    if word == "neutral_house" then
        local text = ask("WorkflowNeutralHouseText")
        if type(text) == "string" and text ~= "" then return text end
    end
    -- The registry's catch-all, obtained with a word no registry owns.
    local catchAll = ask("ActionArmRefusalText", "\1")
    for _, resolver in ipairs(REFUSAL_RESOLVERS) do
        local text = ask(resolver, word)
        if type(text) == "string" and text ~= "" and text ~= catchAll then return text end
    end
    return nil
end

-- Why the re-read did not go out or read nothing.
local function recheckRefusalText()
    local current = rereads.current
    local word = current ~= nil and current.refusal or nil
    if type(word) ~= "string" then return "" end
    for _, resolver in ipairs({ "AHCancelRecheckText", "AHCancelRefusalText", "AHReadyText",
        "AHCancelBlockText" }) do
        local text = ask(resolver, word)
        if type(text) == "string" and text ~= "" then return text end
    end
    return ask("AHReadyText", "throttled") or ""
end

local function refusedNeutral()
    local lane = laneState()
    local word = lane.startRefusal or lane.reason
    if lane.startRefused == true and word == "neutral_house" then return true end
    return lane.startRefused ~= true and refusedAtThisHouse(lane)
end

-- The last sweep gave its search way before it checked anything.
local function yieldedUnread()
    local lane = laneState()
    return queuedCount(lane) == 0 and ask("AHSearchPreempted", lane.reason) == true
end

local function stateResolver(state)
    if state == "no_listings" then return TEXT.noListings end
    if state == "unscanned" then
        return function()
            local refusal = startRefusalText()
            if refusal == nil and yieldedUnread() then return TEXT.yielded() end
            return refusal or TEXT.unscanned()
        end
    end
    if state == "wrong_scope" then return TEXT.wrongScope end
    if state == "empty" then
        return function()
            if (tonumber(laneState().cancelled) or 0) > 0 then return TEXT.cleared() end
            return TEXT.empty()
        end
    end
    if state == "scanning" then return TEXT.scanning end
    -- Each refusal has one sentence, in the module that owns the word: a second wording would read
    -- as a different state.
    return function()
        local sentence = ask("AHCancelRefusalText", laneState().reason)
        if type(sentence) == "string" then return sentence end
        -- No refusal here: the section waits on the read of the player's listings, not on the query
        -- gate.
        if state == "reading" then return TEXT.reading() end
        local _, reason = ask("AHReady", "cancel")
        sentence = ask("AHReadyText", reason)
        if type(sentence) == "string" then return sentence end
        return TEXT.pick()
    end
end

-- One model per state that shows no rows, built once; every resolver reads the lane when drawn.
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
    -- The bar says the sentence, so the view carries only a title and the progress.
    working = { "working", {
        titleResolver = TEXT.checkingTitle,
        progress = {},
    } },
    -- The read before any press. A press held for the list keeps the check's title (`paintState`).
    read = { "working", {
        titleResolver = TEXT.readingTitle,
        progress = {},
    } },
    -- A refusal's own words say what to do, so "press Scan my auctions" is left out.
    unscanned = { "empty", {
        -- "Not checked yet" would promise a check this house refuses.
        titleResolver = function()
            if refusedNeutral() then return TEXT.notHereTitle() end
            return TEXT.unscannedTitle()
        end,
        becauseResolver = function()
            -- The bar says the market sweep's hold, beside its pause press.
            if sweepHeld(laneState()) then return "" end
            local refusal = startRefusalText()
            if refusal == nil and yieldedUnread() then return TEXT.yielded() end
            return asSentence(refusal or "")
        end,
        nextResolver = function()
            if sweepHeld(laneState()) or startRefusalText() ~= nil or yieldedUnread() then
                return ""
            end
            return TEXT.unscanned()
        end,
    } },
    -- The bar says why, and offers the press.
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

-- The auction house's pane: the head carries a state's title, so the list's well does not move, and
-- the bar stays even over a state the scan cannot run in.
local paneMount = { models = {} }

function paneMount.on(view)
    return call(view.host, "Mode") == "pane"
end

-- Without its title, which the head draws. Shares the original's `progress` table, which the paint
-- updates.
function paneMount.model(key, model)
    local copy = paneMount.models[key]
    if copy == nil then
        copy = {}
        for field, value in pairs(model) do
            if field ~= "titleResolver" then copy[field] = value end
        end
        paneMount.models[key] = copy
    end
    return copy
end

-- Hands the press back to a fight's or the house's own reason when the state moves on.
function paneMount.grey(press, state)
    if state == "no_listings" or state == "wrong_scope" then
        if press._paneGreyed == state and call(press, "IsUIEnabled") ~= true then return end
        press._paneGreyed = state
        if state == "no_listings" then
            call(press, "SetReason", "AUC_CANCEL_TITLE_NO_LISTINGS", "Nothing listed")
        else
            call(press, "SetReason", "AUC_CANCEL_TITLE_WRONG_SCOPE", "Not for this character")
        end
    elseif press._paneGreyed ~= nil then
        press._paneGreyed = nil
        if press._fightGreyed == true then
            call(press, "SetReason", "IN_COMBAT")
        elseif press._houseRefused == true then
            call(press, "SetReason", "AH_TASK_NEUTRAL_HOUSE", ask("WorkflowNeutralHouseText") or "")
        else
            call(press, "SetReason", nil)
        end
    end
end

-- The list draws the state inside its own card; a state laid over the list would cross the empty
-- card.
local function paintState(view, state, lane)
    local list = type(view.pane) == "table" and view.pane.list or nil
    if type(list) ~= "table" or type(list.SetState) ~= "function" then return false end
    local key = STATE_MODEL_FOR[state] or state
    if key == "read" and (lane.pending == true or check.owed()) then key = "working" end
    local entry = (not ROW_BEARING_STATES[state]) and STATE_MODELS[key] or nil
    view.stateTitle = nil
    if entry == nil then
        if view.stateShown ~= nil then
            view.stateShown = nil
            -- Cleared as well as hidden: a hidden view keeps its last words.
            local shown = list.stateView
            if type(shown) == "table" and type(shown.Set) == "function" then
                shown:Set("empty", nil)
            end
            list:SetState(nil)
        end
        return false
    end
    local variant, model = entry[1], entry[2]
    if model.progress ~= nil then
        -- No count until the first listing is checked, so the view shows its wait mark and not an
        -- empty track.
        local total = tonumber(lane.total) or 0
        local done = tonumber(lane.scanned) or 0
        local counted = total > 0 and done > 0
        model.progress.done = counted and done or nil
        model.progress.total = counted and total or nil
    end
    view.stateShown = state
    -- In the pane the head says the title. The first read has none, because the bar names it; on
    -- Retail and WoW Forever the head then says "Not checked yet".
    if paneMount.on(view) then
        if key ~= "read" then
            view.stateTitle = model.titleResolver
        elseif BBB.FIRST_OPEN == true then
            view.stateTitle = STATE_MODELS.unscanned[2].titleResolver
        end
        model = paneMount.model(key, model)
    end
    list:SetState(variant, model)
    return true
end

-- Rows with this verdict that were not left alone; with no verdict, the rows the head counts to
-- cancel.
local function proposalCount(verdict)
    local count = 0
    for _, row in ipairs(provider.rows) do
        if verdict == nil then
            if headCounts(row) then count = count + 1 end
        elseif row.verdict == verdict and not row.moved and not leftAlone(row) then
            count = count + 1
        end
    end
    return count
end

local function buildView(container, host)
    provider.fitClient()
    local view = { container = container, host = host, mode = nil, dirty = true,
        headText = {} }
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

    -- `keepRow` holds the row while the head has no words, so the list does not jump when the first
    -- count arrives.
    local head = UI.SectionHeader(stackHost, { keepRow = true })
    view.head = head
    if head ~= nil then
        view.headTitleFn = function() return view.headText.title or "" end
        view.headMetaFn = function() return view.headText.meta or "" end
        -- A frame of its own, because a text region takes no pointer.
        view.metaHover = UI.Frame(head, {})
        if view.metaHover ~= nil then
            call(view.metaHover, "EnableMouse", true)
            UI.AttachTooltip(view.metaHover, { bodyFn = function()
                return label("AUC_CANCEL_BUDGET_TIP",
                    "The addon looks up at most this many items on each visit to the auction house. Reopening the auction house starts a new count.")
            end })
            call(view.metaHover, "Hide")
        end
    end

    -- Tests reach the list through `container.pane`.
    local pane = UI.Frame(stackHost, {})
    if pane == nil then return nil end
    view.pane = pane
    container.pane = pane
    -- Reached through the pane alone: tests walk the tree and record a region under the first path
    -- they find.
    pane.title = head and head.title or nil
    pane.progress = head and head.meta or nil
    pane.countsHover = view.metaHover

    -- Empty on purpose: `paintState` hands the list the section's own states.
    pane.list = UI.List(pane, {
        height = UI.CANCEL_SCAN_LIST_HEIGHT,
        emptyState = {},
        stateFill = true,
        point = {
            { "TOPLEFT", pane, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 },
        },
        -- The list passes itself, not the ids. The ids are stringified owned-list indices; the lane
        -- takes numbers.
        onSelectionChanged = function(list)
            -- Drawing the default proposal is not the player's choice.
            if view.drawingSelection then return end
            local id
            if type(list) == "table" and type(list.Selection) == "function" then
                local ok, ids = pcall(list.Selection, list)
                if ok and type(ids) == "table" then id = ids[1] end
            end
            local at = id ~= nil and tonumber(id) or nil
            -- A click that took the drawn default off the list changed nothing the press is armed
            -- for, so the default is drawn again.
            if at == selected then
                if at == nil then scheduleRefresh() end
                return
            end
            selectRow(at, true)
        end,
    })
    -- Called by the stack: the pane takes the height the head and the foot leave.
    function pane:SetListSize(width, height)
        local h = tonumber(height)
        if h ~= nil then call(self, "SetHeight", h) end
        if self.list ~= nil and h ~= nil then
            call(self.list, "SetListSize", width, h)
        end
    end

    -- The armed listing's detail:
    -- - row 1: its item and count
    -- - row 2: the player's price, the market's lowest and that reading's age
    -- - row 3: what cancelling costs, where it does not fit on row 2
    local row = UI.CANCEL_SCAN_DETAIL_HEIGHT
    -- Built first so that it draws under the rows; `applyCardPad` places it.
    view.detailCard = UI.Frame(stackHost, { material = "card" })
    call(view.detailCard, "Hide")
    local detail = UI.Frame(stackHost, { height = 2 * row })
    view.detail = detail
    pane.detail = detail
    -- Siblings on one frame level draw in no promised order, so the card goes a level below.
    local level = tonumber((call(detail, "GetFrameLevel")))
    if view.detailCard ~= nil and level ~= nil and level > 0 then
        call(view.detailCard, "SetFrameLevel", level - 1)
    end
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
            size = row, font = "head",
            point = {
                { "LEFT", detail, "TOPLEFT", gutter, -row / 2 },
                { "RIGHT", detail.qtyLabel or detail, detail.qtyLabel and "LEFT" or "TOPRIGHT",
                    -themeSpace("md", 8), 0 },
            },
        })
        -- Sized to their own text: cells as wide as the widest money string would push the second
        -- figure off the dock.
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

    -- The difference panel gets no `onSkip`: a stop is taken or skipped with the bar's own presses.
    local bar = UI.ActionBar(stackHost, {
        family = "cancel",
        -- `layout` takes this back in the separate window, whose column has no room for it.
        tryAtPrimary = BBB.FIRST_OPEN == true,
        -- Over a guided row no Cancel next comes back after the fight, so the kit's own line
        -- stands.
        combatSentence = function()
            local press = type(view.bar) == "table" and view.bar.cancel or nil
            if call(press, "Mechanism") == "player-executes" then return UI.CombatText() end
            return label("AUC_CANCEL_COMBAT_BECAUSE",
                "Cancel next works again when the fight ends.")
        end,
    })
    view.bar = bar
    pane.confirm = bar
    if bar ~= nil then
        local slots = type(bar.slots) == "table" and bar.slots or {}
        -- Plain buttons: neither a rescan nor a skip does anything that needs confirming.
        bar.rescan = UI.Button(slots.secondary or bar, {
            kind = "secondary", width = 120,
            key = "AUC_CANCEL_START", fallback = "Scan my auctions",
            onClick = function()
                if settling(view) then return end
                local lane = laneState()
                if lane.running == true or (check.on() and lane.pending == true) then
                    if not check.settling(bar.rescan._stopAt) then BBB:CancelScanStop() end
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
            onClick = function()
                if not settling(view) then skipArmed(view) end
            end,
        })
        call(bar.skip, "Refresh")
        call(bar.skip, "Hide")
        -- The player's pause of the market sweep that holds the searches.
        if type(UI.SweepHold) == "table" then
            bar.pause = UI.SweepHold.press(slots.tertiary or bar,
                function() return not settling(view) end, scheduleRefresh)
        end
        -- Takes Cancel next's slot on a guided row whose market reading aged out. It only searches,
        -- so it is a plain button.
        bar.check = UI.Button(slots.primary or bar, {
            kind = "primary", width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
            key = "AUC_CANCEL_CHECK_PRICE", fallback = "Check the price",
            onClick = function() rereads.check() end,
        })
        call(bar.check, "Refresh")
        call(bar.check, "Hide")
        mountCancelConfirm(view)
        -- The bar's height follows what it shows, and the list takes what it gives back.
        call(bar, "OnHeight", function() call(view.stack, "Reflow") end)
    end

    if head ~= nil then stack:Add(head, { measure = true }) end
    view.listSpec = { fill = true, min = UI.CANCEL_SCAN_LIST_HEIGHT, gap = "sm" }
    stack:Add(pane, view.listSpec)
    if detail ~= nil then
        view.detailSpec = { height = 2 * row, gap = "md" }
        stack:Add(detail, view.detailSpec)
    end
    view.barSpec = { measure = true, gap = "sm" }
    if bar ~= nil then stack:Add(bar, view.barSpec) end

    -- Showing repaints what moved while hidden; hiding releases the task an armed press holds.
    local hook = type(container.HookScript) == "function" and container.HookScript or nil
    if hook ~= nil then
        pcall(hook, container, "OnShow", function()
            check.wanted, check.unseen = true, false
            if view.dirty or check.owed() then BBB:CancelScanRefresh() end
        end)
        pcall(hook, container, "OnHide", function()
            local press = type(view.bar) == "table" and view.bar.cancel or nil
            if not inFlight(press) and call(press, "Phase") == "armed" then
                call(press, "Disarm")
            end
            -- The wait is dated afresh when the tab shows again.
            view.gateSince = nil
        end)
    end
    views[#views + 1] = view
    if syncDataEvents ~= nil then syncDataEvents() end
    return view
end

-- ── The paint ───────────────────────────────────────────────────────────────

local viewIsVisible = Surface.viewIsVisible

-- nil before the client has laid the stack out.
local function innerWidth(view)
    local stack = view.stack
    local w = type(stack) == "table" and tonumber(stack:Width()) or nil
    if w == nil or w <= 0 then return nil end
    return w
end

-- Whether the list, else the bar, draws money in its tight form; nil before either has a width.
local function paneTight(view)
    local pane = view.pane
    for _, source in ipairs({ type(pane) == "table" and pane.list or false, view.bar or false }) do
        if type(source) == "table" and type(source.MoneyTight) == "function"
            and (tonumber((call(source, "GetWidth"))) or 0) > 0 then
            local ok, tight = pcall(source.MoneyTight, source)
            if ok and type(tight) == "boolean" then return tight end
        end
    end
    return nil
end

-- In the window the head is the section's title. Elsewhere the host's tab names the section, so the
-- head is a smaller heading.
local function headFont(view)
    return view.mode ~= nil and "head" or "title"
end

-- `Theme.applyFont` keeps the region registered, so a change of scale dresses it again.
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
    if type(theme.color) == "function" then
        local r, g, b, a = theme.color(font == "head" and "text.head" or "text.hi")
        if r ~= nil then call(region, "SetTextColor", r, g, b, a) end
    end
    return true
end

local function paintHead(view, title, meta)
    local head = view.head
    if type(head) ~= "table" then return false end
    title, meta = title or "", meta or ""
    local under = false
    local band = innerWidth(view)
    if title ~= "" and meta ~= "" and band ~= nil then
        -- Whole units and one to spare, so a rounded width never cuts the line.
        under = math.ceil(textWidthIn(headFont(view), title)) + themeSpace("md", 8)
            + math.ceil(textWidthIn("small", meta)) + 1 > band
    end
    local text = view.headText
    if text.title == title and text.meta == meta and text.under == under then
        return false
    end
    text.title, text.meta, text.under = title, meta, under
    -- Shown even without words: an empty head holds its row (`keepRow`).
    call(head, "Show")
    head:SetTitleResolver(view.headTitleFn)
    head:SetMeta((not under) and view.headMetaFn or nil)
    head:SetHint(under and view.headMetaFn or nil)
    -- Tests read the progress from whichever line carries it.
    if type(view.pane) == "table" then
        view.pane.progress = under and head.hint or head.meta
    end
    -- Follows the counts, and shows only while they say how many searches are left.
    local hover = view.metaHover
    if hover ~= nil then
        local _, _, remaining = ask("WorkflowSearchBudget")
        local line = under and head.hint or head.meta
        call(hover, "ClearAllPoints")
        if type(remaining) == "number" and meta ~= "" and line ~= nil then
            call(hover, "SetPoint", "TOPLEFT", line, "TOPLEFT", 0, 0)
            call(hover, "SetPoint", "BOTTOMRIGHT", line, "BOTTOMRIGHT", 0, 0)
            call(hover, "Show")
        else
            call(hover, "Hide")
        end
    end
    return true
end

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

local function cardPad(mode)
    if mode == "wide" then return 0 end
    return themeSpace("md", 8)
end

-- The card reaches a pad past the detail, so the gaps around the detail grow by it. The legacy
-- auction frame's fixed height has no room for a card.
local function applyCardPad(view)
    local card, detail = view.detailCard, view.detail
    if card == nil or type(detail) ~= "table" then return false end
    local pad = cardPad(view.mode)
    local shown = pad > 0 and call(detail, "IsShown") == true
    if call(card, "IsShown") ~= shown then call(card, shown and "Show" or "Hide") end
    -- A hidden detail takes no room.
    if type(view.barSpec) == "table" then
        view.barSpec.gap = themeSpace("sm", 4) + (shown and pad or 0)
    end
    if view.cardPad == pad then return false end
    view.cardPad = pad
    call(card, "ClearAllPoints")
    call(card, "SetPoint", "TOPLEFT", detail, "TOPLEFT", 0, pad)
    call(card, "SetPoint", "BOTTOMRIGHT", detail, "BOTTOMRIGHT", 0, -pad)
    -- With no card the detail keeps the bar's small gap, and the list gets the rest.
    if type(view.detailSpec) == "table" then
        view.detailSpec.gap = (pad > 0 and themeSpace("md", 8) or themeSpace("sm", 4)) + pad
    end
    return true
end

-- `place` is "row2", "row3" or "none". The age and the note move to a row of their own rather than
-- be cut, and the figure and its label are never cut. `bare` means words with no label before them.
local function placeCost(view, place, hasFigure, ageDown, noteDown, bare)
    local detail = view.detail
    if type(detail) ~= "table" then return end
    local key = tostring(place) .. (hasFigure and "+" or "-") .. (ageDown and "v" or "")
        .. (noteDown and "n" or "") .. (bare and "b" or "")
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
        if noteDown then
            call(detail.costNote, "SetPoint", "LEFT", detail, "TOPLEFT", gutter, -3.5 * row)
            call(detail.costNote, "SetPoint", "RIGHT", detail, "TOPRIGHT", -gutter, -3.5 * row)
            return
        end
        call(detail.costNote, "SetPoint", "LEFT", after, "RIGHT", hasFigure and md or sm, 0)
        call(detail.costNote, "SetPoint", "RIGHT", detail, "TOPRIGHT", -gutter, -2.5 * row)
        return
    end
    call(detail.age, "SetPoint", "LEFT", detail.lowest or detail, "RIGHT", md, 0)
    if place == "row2" then
        -- Anchored right to left from the row's end; the age takes what is left.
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
        if bare then
            call(detail.costNote, "SetPoint", "LEFT", detail, "TOPLEFT", gutter, -2.5 * row)
            call(detail.costNote, "SetPoint", "RIGHT", detail, "TOPRIGHT", -gutter, -2.5 * row)
            return
        end
        local after = detail.costLabel
        if hasFigure then
            call(detail.cost, "SetPoint", "LEFT", detail.costLabel, "RIGHT", sm, 0)
            after = detail.cost
        end
        if noteDown then
            call(detail.costNote, "SetPoint", "LEFT", detail, "TOPLEFT", gutter, -3.5 * row)
            call(detail.costNote, "SetPoint", "RIGHT", detail, "TOPRIGHT", -gutter, -3.5 * row)
            return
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

-- Cleared as well as hidden, so no region keeps a listing the bar is not armed for.
local function paintDetailItem(detail, itemId, count, houseSuffix)
    if itemId ~= nil then
        drawItem(detail.item, itemId, houseSuffix)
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

-- `gone` is a listing that left the queue under a stop: its item and count, with no figure.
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
        paintDetailItem(detail, gone.itemId, gone.count, gone.houseSuffix)
        clearPrices(detail)
        clearCost(detail)
        for _, region in ipairs({ detail.yourPriceLabel, detail.yourPrice,
            detail.lowestLabel, detail.lowest, detail.age }) do
            call(region, "Hide")
        end
        view.detailRows = 1
        return
    end
    paintDetailItem(detail, model.itemId, model.count, model.houseSuffix)
    for _, region in ipairs({ detail.yourPriceLabel, detail.yourPrice,
        detail.lowestLabel, detail.lowest, detail.age }) do
        call(region, "Show")
    end
    -- The detail draws money in the same form as the rows above it.
    local tight = paneTight(view)
    if tight == nil then
        local laid = innerWidth(view)
        tight = laid ~= nil and type(UI.ListMoneyTight) == "function"
            and UI.ListMoneyTight(COLUMNS, laid) == true
    end
    if view.tightMoney ~= tight then
        view.tightMoney = tight
        for _, region in ipairs({ detail.yourPrice, detail.lowest, detail.cost }) do
            if type(region) == "table" and type(region.SetTight) == "function" then
                region:SetTight(tight)
            end
        end
    end
    setResolver(detail.yourPriceLabel, COLUMN_TEXT.yourPrice)
    if type(detail.yourPrice) == "table" then detail.yourPrice:SetCopper(model.ownUnitCopper) end
    setResolver(detail.lowestLabel, COLUMN_TEXT.lowest)
    if type(detail.lowest) == "table" and type(detail.lowest.SetCopper) == "function" then
        paintLowest(detail.lowest, model)
    end
    local seconds = BBB:CancelScanLowestAge(model.index)
    local function ageLine()
        if seconds == nil then return "" end
        local passed = TEXT.passed(model)
        if passed == nil then return lowestAgeText(seconds) end
        return metaText(lowestAgeText(seconds), passed)
    end
    local ageText = ageLine()
    setResolver(detail.age, ageLine)
    -- The age moves down a row where it does not fit after the two prices.
    local sm, md = themeSpace("sm", 4), themeSpace("md", 8)
    local ageWidth = textWidthIn("small", ageText)
    local prices = UI.TextWidth(detail.yourPriceLabel, 0) + sm
        + UI.TextWidth(detail.yourPrice, 0) + md + UI.TextWidth(detail.lowestLabel, 0) + sm
        + UI.TextWidth(detail.lowest, 0)
    local width = innerWidth(view)
    local room = width ~= nil and (width - 2 * (tonumber(UI.LIST_LEFT_GUTTER) or 8)) or 0
    local ageDown = room > 0 and ageWidth > 0 and (prices + md + ageWidth) > room

    -- A bid's fee is a figure; a legacy deposit is words, because the client does not give back
    -- what was paid.
    local kind = type(notice) == "table" and notice.kind or "none"
    -- The lost deposit goes at the free end of the price row. The separate window has no room
    -- there, so the press's hover says it.
    local bare = kind == "deposit" and view.mode ~= "compact"
    if kind ~= "cost" and kind ~= "forfeit" and not bare then
        clearCost(detail)
        placeCost(view, ageDown and "none" or "row3", false, ageDown)
        view.detailRows = ageDown and 3 or 2
        return
    end
    local hasFigure = kind == "cost"
    if bare then
        clearLabel(detail.costLabel)
    else
        setResolver(detail.costLabel, TEXT.costLabel)
    end
    call(detail.costLabel, bare and "Hide" or "Show")
    if hasFigure then
        detail.cost:SetCopper(notice.copper)
        call(detail.cost, "Show")
    else
        clearMoney(detail.cost)
        call(detail.cost, "Hide")
    end
    local note = TEXT.costDeposit
    if hasFigure then
        note = (notice.forfeit == true or notice.loses == true) and TEXT.costBidDeposit
            or TEXT.costBid
    elseif bare then
        note = function() return TEXT.losesDeposit(notice.deposit) end
    end
    setResolver(detail.costNote, note)
    call(detail.costNote, "Show")
    -- On the legacy house the words are the cost itself, so they take a figure's color; in one
    -- color label and value ran together.
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.color) == "function" then
        local r, g, b, a = theme.color((hasFigure or bare) and "text.mid" or "text.hi")
        if r ~= nil then call(detail.costNote.text, "SetTextColor", r, g, b, a) end
    end
    -- The cost shares the price row only where every part fits.
    local need = prices + md + ageWidth + md
        + UI.TextWidth(detail.costLabel, 0) + sm
        + (hasFigure and (UI.TextWidth(detail.cost, 0) + md) or 0)
        + textWidthIn("small", note())
    local onRow2 = (not ageDown) and room > 0 and need <= room
    -- Whole units and one to spare: a note measured to fit by half a unit was cut.
    local lower = math.ceil((ageDown and (math.ceil(ageWidth) + 1 + md) or 0)
        + UI.TextWidth(detail.costLabel, 0) + sm
        + (hasFigure and (UI.TextWidth(detail.cost, 0) + md) or 0)
        + textWidthIn("small", note())) + 1
    local noteDown = (not onRow2) and room > 0 and lower > room
    -- Words that open a row start with a capital.
    if bare and not onRow2 and (noteDown or not ageDown) then
        local words = note
        note = function() return onCapital(words()) end
        setResolver(detail.costNote, note)
    end
    placeCost(view, onRow2 and "row2" or "row3", hasFigure, ageDown, noteDown, bare)
    -- Anchored on one side only, so each needs its own width.
    if onRow2 then
        call(detail.costNote, "SetWidth", math.ceil(textWidthIn("small", note())) + 1)
    end
    if ageDown then call(detail.age, "SetWidth", math.ceil(ageWidth) + 1) end
    view.detailRows = onRow2 and 2 or (noteDown and 4 or 3)
end

-- Names the listing only where the try press went down to row 2 and row 1 would stand empty. The
-- bar is asked without a context, so the line steps aside by itself. Answers whether the line came
-- or went.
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

-- A press held for the owned list keeps its caption, so a double-click cannot stop the scan it
-- started. As wide as the widest of its three captions.
local function paintScanPress(bar, lane, rows)
    local press = bar.rescan
    if type(press) ~= "table" or type(press.SetKey) ~= "function" then return false end
    -- A check that started itself shows Stop while it waits for the list too.
    local stops = lane.running == true or (check.on() and lane.pending == true)
    press._stopAt = stops and (press._stopAt or beltNow()) or nil
    if stops then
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
        -- The bar keeps the width it read at mount, so the press is mounted again.
        if bar:Secondary() == press then bar:SetSecondary(press, { mayDrop = check.on() }) end
    end
    return true
end

-- After the fight the press goes back to the house's refusal where one stands.
local function greyInCombat(press, inFight)
    if type(press) ~= "table" then return false end
    if inFight then
        if press._fightGreyed ~= true then
            press._fightGreyed = true
            call(press, "SetReason", "IN_COMBAT")
        end
    elseif press._fightGreyed == true then
        press._fightGreyed = nil
        if press._houseRefused == true then
            call(press, "SetReason", "AH_TASK_NEUTRAL_HOUSE",
                ask("WorkflowNeutralHouseText") or "")
        else
            call(press, "SetReason", nil)
        end
    end
    return true
end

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

-- An item the client has not named yet repaints when its name arrives.
local function doneText()
    local ending = lastEnding
    local itemId = type(ending) == "table" and tonumber(ending.itemId) or nil
    local count = type(ending) == "table" and tonumber(ending.count) or nil
    if itemId == nil or count == nil then return TEXT.done() end
    local name = type(UI.ItemName) == "function" and UI.ItemName(itemId, scheduleRefresh) or nil
    if type(name) ~= "string" or name == "" then name = TEXT.itemFallback(itemId) end
    local fee = BBB.FIRST_OPEN == true and tonumber(ending.fee) or nil
    local feeCoins = fee ~= nil and fee > 0 and coinsText(fee) or nil
    if feeCoins ~= nil then return TEXT.doneFee(name, math.floor(count), feeCoins) end
    return TEXT.doneNamed(name, math.floor(count))
end

-- The same line once several are cancelled and nothing is left to cancel: how many went, in place
-- of the last one's name. A last cancel that cost a fee keeps the line that names it.
function check.doneAll()
    local count = tonumber(laneState().cancelled) or 0
    local fee = type(lastEnding) == "table" and tonumber(lastEnding.fee) or 0
    if not check.on() or count < 2 or fee > 0 then return doneText() end
    return BBB.FormatLabel("AUC_CANCEL_DONE_ALL", "%d cancelled. They come back in the mail.", count)
end

local function noteDone(press, outcome)
    lastEnding = { press = press, result = "confirmed",
        itemId = type(outcome) == "table" and outcome.itemId or nil,
        count = type(outcome) == "table" and outcome.count or nil,
        fee = type(outcome) == "table" and outcome.cancelCostCopper or nil }
end

-- `cleared`: nothing is left to cancel (check.doneAll).
endingState = function(ending, cleared)
    local result = type(ending) == "table" and ending.result or nil
    if result == "confirmed" then
        return "done", { becauseResolver = cleared and check.doneAll or doneText }
    end
    if result == "unknown" then return "unknown", { becauseResolver = TEXT.unknown } end
    local code = ending and ending.code
    return "disarmed", { becauseResolver = function()
        return failureWords(code) or UI.DisarmedText()
    end, failed = ending and ending.handed or nil }
end

-- Whether the next proposal may be armed: only when the listing that ended is off the queue, so it
-- can never be armed again by accident.
local function endingHandsOn(press)
    local ending = lastEnding
    if type(ending) ~= "table" or ending.press ~= press then return false end
    if ending.result == "confirmed" or ending.result == "unknown" then return true end
    if ending.result ~= "failed" or ending.index == nil then return false end
    for _, model in ipairs(provider.rows) do
        if model.index == ending.index then return false end
    end
    return true
end

-- Settles a waiting press from the lane's new outcome. A listing that left the owned list counts as
-- cancelled for the player, though its receipt stays `unknown`.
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
        call(press, "Settle", "failed", now.blockReason or now.reasonCode or "client_error")
    else
        call(press, "Settle", "unknown", "no_outcome_observed")
    end
    return true
end

-- Settles an unknown that came from the press's own deadline while the lane was still observing.
-- Silence keeps it unknown.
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

-- Used where the bar's own line names the fee.
local NO_COST = { kind = "none" }

-- The head's title and meta: counts only, never a figure.
local function headWords(view, state, lane)
    local rowBearing = ROW_BEARING_STATES[state]
    local headline = nil
    if rowBearing then
        local count, unchecked = proposalCount(), proposalCount("unavailable")
        if count > 0 then
            headline = TEXT.headCount(count)
        elseif lane.yields == true and check.busy(lane) then
            headline = TEXT.checkingTitle()
        elseif unchecked > 0 then
            headline = TEXT.headUnchecked(unchecked)
        elseif (tonumber(lane.cancelled) or 0) > 0 then
            headline = TEXT.clearedTitle()
        else
            headline = TEXT.headNone()
        end
    end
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
    -- Every other state says its own sentence and shows no value: with no judged listing there is
    -- nothing a figure could describe.
    if view.mode == nil then
        if headline ~= nil then
            meta = meta ~= nil and metaText(headline, meta) or headline
        end
        return TEXT.title(), meta
    end
    if headline == nil and view.stateTitle ~= nil then headline = view.stateTitle() end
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

    -- Repaints once at the stall bound, so a search the game never lets through is reported without
    -- a poll.
    local serial, waited = lane.searchSerial, tonumber(lane.searchWait)
    if serial ~= nil and lane.holding ~= nil then serial = serial .. lane.holding end
    if lane.running == true and serial ~= nil and waited ~= nil and stallBooked ~= serial then
        local bound = tonumber(BBB.AH_CANCEL_SEARCH_STALL) or 10
        local timer = _G.C_Timer
        if waited < bound and type(timer) == "table" and type(timer.After) == "function" then
            stallBooked = serial
            pcall(timer.After, bound - waited + 0.05, scheduleRefresh)
        end
    end

    -- Highlights the row the press is armed for even when nobody picked one, so Cancel next never
    -- points at a listing the player cannot see. `selected` stays nil, so a skip or a rescan moves
    -- the default on.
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
        if want ~= nil and (view.mirror or ids[1] ~= want) then
            call(list, "RevealId", want)
        end
    end
    view.mirror = false

    if type(bar) ~= "table" then
        paintHead(view, headWords(view, state, lane))
        return true
    end
    settleCancel()
    reconcileCancel()

    -- The scan press is also offered over `empty` and `rescan`, which render no row.
    local hard = state == "ah_closed" or state == "no_listings" or state == "wrong_scope"
        or state == "adapter_disabled" or state == "adapter_unsupported"
        or state == "in_combat"
    -- In the pane the bar stays over a state the scan cannot run in, its press greyed.
    local footed = hard and (state == "no_listings" or state == "wrong_scope"
        or state == "in_combat") and paneMount.on(view)
    local secondary = ((not hard) or footed) and bar.rescan or nil
    if bar:Secondary() ~= secondary then
        bar:SetSecondary(secondary, { mayDrop = check.on() })
    end
    if secondary ~= nil then paintScanPress(bar, lane, provider.rows) end
    local refusedHere = secondary ~= nil and refusedAtThisHouse(lane)
    if secondary ~= nil then greyAtThisHouse(bar.rescan, refusedHere) end
    -- A running sweep's Stop stays offered in a fight; the check that starts itself waits the fight
    -- out.
    if secondary ~= nil then
        local _, why = ask("AHReady", "cancel", true)
        greyInCombat(bar.rescan, why == "combat"
            and (lane.running ~= true or lane.yields == true))
        paneMount.grey(bar.rescan, footed and state or nil)
    end
    if secondary ~= nil then call(bar.rescan, "Refresh") end

    local rowBearing = ROW_BEARING_STATES[state]
    local model = rowBearing and armableRow() or nil
    if reviewing then model = reviewed end
    local press = bar.cancel
    local phase = call(press, "Phase")
    local checking = rereads.guidedCheck(bar, press, model, reviewing)
    local confirmedLast = type(lastEnding) == "table" and lastEnding.press == press
        and lastEnding.result == "confirmed"
    -- The row to arm is now another listing, and only the player's next click cancels it.
    local movedOn = endingHandsOn(press)
    local handOn = phase == "done" and model ~= nil and movedOn
    -- The last cancel went through and nothing is left to arm, so the press leaves the bar. Where
    -- the check starts itself it stays in place, greyed.
    local cleared = (phase == "done" or (check.on() and phase == "idle")) and model == nil
        and confirmedLast and not reviewing
    -- Also while the press waits on the game, says how it ended, or stands on a stop, even over a
    -- listing that has left.
    local primary = nil
    if press ~= nil and not cleared and (model ~= nil or inFlight(press) or phase == "done"
        or (reviewing and not hard)) then
        primary = press
    end
    if checking ~= nil then primary = checking end
    -- On Retail and WoW Forever Cancel next keeps its place, greyed, with nothing to cancel, so it
    -- never lights up where another press stood.
    local plain = check.on() and call(press, "Mechanism") == "insecure-call"
    local waits = primary == nil and plain and secondary ~= nil
    if waits then primary = press end
    if (primary == nil or primary == checking or waits) and (waits or not cleared)
        and press ~= nil and phase ~= "idle" and not inFlight(press) then
        call(press, "Disarm")
    end
    call(bar, "HoldPrimaryPlace", check.on() and (plain or tryInSlot(view)))
    if bar:Primary() ~= primary then bar:SetPrimary(primary) end
    if waits then check.grey(press, state, lane) end
    -- The scan press looks primary where it is the next step: not over a sweep in flight, a held
    -- press or a refusing house. Under the market sweep's hold the pause is the way on.
    local held = not hard and sweepHeld(lane)
    local pause = held and UI.SweepHold.offer(bar.pause) or nil
    if secondary ~= nil and type(bar.rescan.SetKind) == "function" then
        local leads = primary == nil
        if check.on() then leads = model == nil and check.UNCHECKED[state] == true end
        leads = leads and lane.running ~= true and lane.pending ~= true
            and not refusedHere and pause == nil and not footed
        pcall(bar.rescan.SetKind, bar.rescan, leads and "primary" or "secondary")
    end
    local tertiary = (model ~= nil and bar.skip ~= nil) and bar.skip or nil
    local current = bar:Tertiaries()
    local wanted = { pause, tertiary }
    if pause == nil then wanted = { tertiary } end
    if current[1] ~= wanted[1] or current[2] ~= wanted[2] or #current > #wanted then
        bar:SetTertiary(#wanted > 0 and wanted or nil)
    end
    if tertiary ~= nil then call(bar.skip, "Refresh") end
    if pause ~= nil then
        call(pause, "Refresh")
        UI.SweepHold.watch(sweepWatch, scheduleRefresh, isVisitOpen)
    else
        sweepWatch.shown = nil
    end

    -- A stop on a listing that left the queue still names its item and count, never a figure.
    local notice = nil
    if model ~= nil then
        -- A stop is priced by the listing it shows: a new bid brings a fee the sweep's record does
        -- not know.
        local shown = reviewing and bar.diffPanel ~= nil and bar.diffPanel:Diff() or nil
        shown = type(shown) == "table" and type(shown.listing) == "table" and shown.listing
            or nil
        notice = ask("AHCancelCostNotice", shown or model)
        view.armedListing = { index = model.index, itemId = model.itemId, count = model.count,
            houseSuffix = model.houseSuffix }
    end
    -- The most the press may pay: it goes into the press context, and the lane refuses a higher
    -- cost.
    view.shownCostCopper = (type(notice) == "table" and notice.kind == "cost"
        and tonumber(notice.copper)) or 0
    view.loses = type(notice) == "table" and (notice.kind == "deposit" or notice.loses == true)
        and function() return TEXT.losesDeposit(notice.deposit) end or nil
    local gone = nil
    if model == nil and reviewing and type(view.armedListing) == "table" then
        local ctx = call(press, "Context")
        if type(ctx) == "table" and ctx.index == view.armedListing.index then
            gone = view.armedListing
        end
    end
    if model == nil and gone == nil then view.armedListing = nil end
    paintDetail(view, model, notice, gone)

    -- Never armed over a listing whose market is being read again: its verdict is not settled.
    local rechecking = model ~= nil and model.rechecking == true
    if rechecking and phase == "armed" then call(press, "Disarm") end
    -- Greyed while its price is read again, so a click does nothing.
    if rechecking and plain and primary == press and call(press, "Phase") == "idle"
        and press._reasonKey ~= "AH_POST_DEFER_PRICE_STALE" then
        call(press, "SetReason", "AH_POST_DEFER_PRICE_STALE", "re-checking the price")
    end
    if model ~= nil and press ~= nil and not inFlight(press) and (phase ~= "done" or handOn)
        and not rechecking and checking == nil then
        local asOf = readiness.asOf(view, model)
        local ctx = call(press, "Context")
        local shownCost = view.shownCostCopper or 0
        local shownAt = settleFor(press, model, phase)
        local figures = readiness.figuresKey(model, shownCost)
        local fresh = not handOn and type(ctx) == "table" and ctx.index == model.index
            and ctx.auctionId == model.auctionId
            and ctx.asOf == asOf and ctx.shownCostCopper == shownCost
            and ctx.shownAt == shownAt and ctx.figures == figures and phase == "armed"
        if fresh and asOf ~= nil then
            local now = beltNow()
            if now ~= nil
                and (now - asOf) > (readiness.window() or UI.CONFIRM_FRESHNESS_MAX or 30) then
                fresh = false
            end
        end
        if not fresh then
            -- Drawn not ready before it is armed, so a shut gate never leaves it lit for an
            -- instant.
            if press == primary and readiness.gateShut()
                and call(press, "Mechanism") == "insecure-call" then
                call(press, "SetNotReady", true)
            end
            pcall(press.SetContext, press, {
                taskUid = currentTaskUid(),
                index = model.index,
                auctionId = model.auctionId,
                -- When the owned list was read, not when the press armed: that read is what makes
                -- this index this listing.
                asOf = asOf,
                -- A bid that lands after the paint then stops the press instead of charging a fee
                -- nobody saw.
                shownCostCopper = shownCost,
                -- When a listing handed on was first shown armed (`settleFor`).
                shownAt = shownAt,
                figures = figures,
                -- The player's own pick acts at once, without the dwell.
                picked = (readiness.picked ~= nil and readiness.picked == model.index) or nil,
            })
        end
        local guided = call(press, "Mechanism") == "player-executes"
        if guided then call(press, "Refresh") end
        if guided or readiness.on() then rereads.bookAge(view, model) end
    end

    local readingBid = type(notice) == "table" and notice.kind == "pending" and primary == press
    local gateHeld = readiness.hold(view, press, primary, readingBid)
    -- The gate our own check shuts is not named as the game's wait, unless it stays shut past the
    -- stall bound or a market scan holds it.
    local ownWait = lane.yields == true and check.busy(lane) and lane.holding ~= "scan"
        and (tonumber(lane.searchWait) or 0) < (tonumber(BBB.AH_CANCEL_SEARCH_STALL) or 10)
    local gateNamed = gateHeld and not ownWait and readiness.named(view)

    -- Whether the press itself speaks on the bar. A stale press gives way to a named wait.
    local speaking = false
    local now = call(press, "Phase")
    -- Where the last click was refused, the bar says why instead.
    local refused = readiness.on() and model ~= nil and ((rereads.current ~= nil
            and rereads.current.index == model.index and rereads.current.refusal ~= nil)
        or (rescanRefused and startRefusalText() ~= nil))
    if primary ~= nil and (now == "pending" or now == "blizzard_confirm" or now == "review"
        or (now == "stale" and not gateNamed and not refused) or now == "done") then
        speaking = true
    end
    if primary ~= nil and now == "armed" and call(press, "Mechanism") == "player-executes" then
        speaking = true
    end
    local warned, warnsFee, feeOnBar = nil, false, false
    if not speaking and rowBearing and primary == press and now == "armed" and not reviewing
        and call(press, "Mechanism") == "insecure-call" then
        warned, warnsFee = caution(model, notice)
    end
    -- Over a reading too old to cancel on, a press only asks for a re-read, so a refused re-read is
    -- said in place of the caution. So is a refused Rescan, over any reading.
    if warned ~= nil and ((ask("AHCancelReadingAged", currentTaskUid(), model.index) == true
            and rereads.current ~= nil and rereads.current.index == model.index
            and rereads.current.refusal ~= nil)
        or (rescanRefused and startRefusalText() ~= nil)) then
        warned, warnsFee = nil, false
    end
    if not speaking then
        local why = lane.reason
        if WAIT_STATES[state] and not check.quiet(view, state, lane) then
            -- The wait title is only for a held press and a search past the stall bound.
            bar:SetState("pending", { becauseResolver = stateResolver(state),
                titleResolver = state == "scanning" and TEXT.scanningTitle or nil })
        elseif gateHeld and readingBid then
            bar:SetState("pending", { becauseResolver = TEXT.reading })
        elseif gateNamed then
            bar:SetState("pending", { titleResolver = held and UI.SweepHold.title or nil,
                becauseResolver = held and sweepLine or readiness.waitText })
        elseif rowBearing and rechecking then
            bar:SetState("stale", { becauseResolver = TEXT.repricing })
        elseif warned ~= nil then
            bar:SetState("disarmed", warned)
            feeOnBar = warnsFee
        elseif rowBearing and model ~= nil and rereads.current ~= nil
            and rereads.current.index == model.index and rereads.current.refusal ~= nil then
            bar:SetState("disarmed", { becauseResolver = recheckRefusalText })
        elseif rowBearing and rereads.current ~= nil and rereads.current.led ~= nil then
            bar:SetState("disarmed", { titleResolver = TEXT.leftAloneTitle,
                becauseResolver = rereads.ledText, tone = "info" })
        elseif checking ~= nil then
            bar:SetState("stale", { becauseResolver = TEXT.guidedAged })
        elseif rescanRefused and rowBearing and startRefusalText() ~= nil then
            bar:SetState("disarmed", { titleResolver = TEXT.rescanRefusedTitle,
                becauseResolver = startRefusalText })
        elseif cleared or (primary == press and now == "armed" and movedOn) then
            -- Says how the last cancel ended, over the listing now armed, until the player presses
            -- again.
            bar:SetState(endingState(lastEnding, cleared))
        elseif state == "budget_spent" or state == "rescan" then
            bar:SetState("disarmed", { becauseResolver = stateResolver(state) })
        elseif rowBearing and model == nil and selectedMoved() then
            bar:SetState("disarmed", { becauseResolver = TEXT.moved })
        elseif held and model == nil then
            -- The market sweep holds the searches, so its own title stands and not the game's wait.
            bar:SetState("pending", { titleResolver = UI.SweepHold.title,
                becauseResolver = sweepLine })
        elseif rowBearing and model == nil and (why == "budget_spent" or why == "throttled") then
            -- Nothing to cancel among the rows checked: say why the rest were not.
            bar:SetState("disarmed", { becauseResolver = stateResolver(why) })
        else
            bar:SetState((primary ~= nil and not waits) and "ready" or "idle")
        end
    end
    if now ~= "review" and bar.diffPanel ~= nil and bar.diffPanel:Diff() ~= nil then
        bar:ClearDiff()
    end
    -- In a fight the guided row's try press is hidden too.
    if primary == press and call(press, "Mechanism") == "player-executes" then
        if fighting or BBB.ActionKit.inCombat("open") then
            call(press.tryMechanism, "Hide")
            bar:SetState("combat", {})
        else
            call(press.tryMechanism, "Show")
            -- The guided row draws its instruction again after the fight.
            if call(bar, "State") == "combat" then call(press, "RenderGuided") end
        end
    elseif primary == press and not speaking
        and (fighting or BBB.ActionKit.inCombat("open")) then
        bar:SetState("combat", {})
        feeOnBar = false
    end
    -- Check the price keeps its place, greyed, through its re-read and through a fight.
    if checking ~= nil then
        if fighting or BBB.ActionKit.inCombat("open") then
            call(checking, "SetReason", "IN_COMBAT")
            bar:SetState("combat", {})
        elseif rechecking then
            call(checking, "SetReason", "AH_POST_DEFER_PRICE_STALE", "re-checking the price")
        elseif gateHeld then
            readiness.holdCheck(checking)
        else
            call(checking, "SetReason", nil)
        end
        call(checking, "Refresh")
    end

    -- The head and the detail measure against the laid-out width, so they are fitted after a first
    -- reflow and the stack reflows if either moved.
    applyDetailHeight(view)
    applyCardPad(view)
    view.listSpec.min = (view.stack:Height() or 0) > 0
        and (themeRow("header", 22) + 3 * themeRow(nil, 20))
        or UI.CANCEL_SCAN_LIST_HEIGHT
    view.stack:Reflow()
    local moved = paintHead(view, headWords(view, state, lane))
    if model ~= nil and type(notice) == "table" then
        -- A fee the bar already names is not repeated here; a lost deposit still is.
        local rest = notice.loses == true and { kind = "deposit", deposit = notice.deposit }
            or NO_COST
        paintDetail(view, model, feeOnBar and rest or notice, nil)
        if applyDetailHeight(view) then moved = true end
    end
    if paintBarContext(view, model or gone) then moved = true end
    if moved then view.stack:Reflow() end
    return true
end

-- The lane gives the market lowest to the armed listing and the next one, so it must be told which
-- they are. On Retail and WoW Forever every proposal carries its own besides. Answers whether any
-- row's figures changed.
local function nextProposal(except)
    for _, model in ipairs(provider.rows) do
        if model.index ~= except and headCounts(model) then return model end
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

function BBB:CancelScanRefresh()
    notePlanSequence()
    -- A hidden section is only marked dirty: every page of a search schedules this refresh, and
    -- each refill copies the queue. When the visit has ended the rows are emptied anyway, so no
    -- figure outlives it.
    local shown = false
    for _, view in ipairs(views) do
        if viewIsVisible(view) then shown = true else view.dirty = true end
    end
    if not shown then
        if not visitOpen and #provider.rows > 0 then refill() end
        return #views
    end
    -- Before the paint, which then draws the press as the search just sent leaves it.
    if not check.begin() and check.on() then
        if not check.stopped then ask("AHCancelScanTakeNew") end
        ask("AHCancelScanAdvance")
    end
    refill()
    check.takePick()
    if tellFocus() then refill() end
    for _, view in ipairs(views) do
        pcall(paintView, view)
    end
    check.minute()
    if type(BBB.UndercutsChanged) == "function" then pcall(BBB.UndercutsChanged, BBB) end
    return #views
end

-- ── The registration ────────────────────────────────────────────────────────

local function viewFor(container)
    for _, view in ipairs(views) do
        if view.container == container then return view end
    end
    return nil
end

local function modeFor(container, mode)
    if mode == "compact" or mode == "wide" then return mode end
    local view = viewFor(container)
    return view ~= nil and view.mode or nil
end

-- The legacy well needs a gutter inside its card's border; the modern pane already has one.
local function wellInset(mode, view)
    if mode ~= "wide" or (view ~= nil and call(view.host, "Mode") == "pane") then return 0 end
    return themeSpace("md", 8)
end

-- The height the compact stack needs, summed as `buildView` stacks it.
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
    -- The bar at its tallest, because it grows in place and the dock does not refit for that.
    local barHeight = UI.ActionBarMostHeight(UI.CANCEL_SCAN_COMPACT_WIDTH, 2, 1, false)
    local bar = view ~= nil and view.bar or nil
    if type(bar) == "table" and type(bar.Height) == "function" then
        local ok, h = pcall(bar.Height, bar)
        if ok and type(h) == "number" and h > barHeight then barHeight = h end
    end
    local detailRows = math.max(3, tonumber(view ~= nil and view.detailRows) or 3)
    return listFloor + themeSpace("md", 8) + detailHeight(detailRows)
        + 2 * cardPad("compact") + themeSpace("sm", 4) + barHeight
end

local entry = {
    contentWidth = function(container, mode)
        mode = modeFor(container, mode)
        if mode == "compact" then
            return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.CANCEL_SCAN_COMPACT_WIDTH
        end
        return declaredListWidth(COLUMNS) + 2 * wellInset(mode, viewFor(container))
    end,
    contentHeight = function(container, mode)
        mode = modeFor(container, mode)
        if mode == "compact" then return compactNeed(container) end
        return (UI.SECTION_TITLE_ROW or 24) + themeSpace("sm", 4)
            + UI.CANCEL_SCAN_LIST_HEIGHT + UI.CANCEL_SCAN_CONFIRM_HEIGHT
            + 2 * wellInset(mode, viewFor(container))
    end,
    contentMinimum = true,
    build = function(container, host)
        local view = buildView(container, host)
        if view == nil then return false end
        BBB:CancelScanRefresh()
        return true
    end,
    -- Called by the dock after the build and on every refit.
    layout = function(container, mode)
        local view = viewFor(container)
        if view == nil then return false end
        if mode ~= "compact" and mode ~= "wide" then mode = nil end
        view.mode = mode
        call(view.bar, "SetTryAtPrimary", tryInSlot(view))
        if view.slotTry ~= tryInSlot(view) then fitPrimarySlot(view) end
        applyHeadFont(view)
        -- The legacy well's height is fixed, so the bar is kept at its least and the list gets the
        -- rest.
        call(view.bar, "SetFixed", mode == "wide")
        call(view.bar, "SetSnug", mode == "wide")
        local inset = wellInset(mode, view)
        if view.stack ~= nil and view.inset ~= inset then
            view.inset = inset
            call(view.stack, "ClearAllPoints")
            call(view.stack, "SetPoint", "TOPLEFT", container, "TOPLEFT", inset, -inset)
            call(view.stack, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", -inset, inset)
        end
        -- A bar folded to nothing keeps its old place when the stack moves, so it is added again.
        local bar = view.bar
        if view.stack ~= nil and bar ~= nil and call(bar, "IsEmptyFolded") == true then
            view.stack:Remove(bar)
            view.stack:Add(bar, view.barSpec)
        end
        view.headText = {}
        view.costPlace = nil
        pcall(paintView, view)
        applyDetailHeight(view)
        applyCardPad(view)
        if view.stack ~= nil then view.stack:Reflow() end
        return true
    end,
    activate = function()
        -- Asked for on activation and never polled: the visit has one query slot.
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
-- A frame of our own: registering AUCTION_HOUSE_CLOSED through AceEvent would take the event from
-- the scanner. AUCTION_CANCELED and PLAYER_MONEY close the observation window; a cancel's fee can
-- leave the purse after its listing has gone. The data events are registered only while a visit is
-- open and a mount exists.
local LIFECYCLE_EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED",
    "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }
local DATA_EVENTS = {
    "AUCTION_OWNED_LIST_UPDATE", "OWNED_AUCTIONS_UPDATED",
    "GET_ITEM_INFO_RECEIVED",
    "AUCTION_ITEM_LIST_UPDATE", "ITEM_SEARCH_RESULTS_UPDATED",
    "COMMODITY_SEARCH_RESULTS_UPDATED", "AUCTION_CANCELED", "PLAYER_MONEY",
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
    -- Cancel next follows the game's message gate on Retail and WoW Forever.
    local gate = want and readiness.on()
    if gate or readiness.listening then
        for _, event in ipairs(readiness.GATE_EVENTS) do pcall(method, frame, event) end
        readiness.listening = gate or nil
    end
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
            check.wanted, check.stopped, check.unseen = true, false, false
            -- The lane may hear this event after this frame, so the check starts on the next one.
            check.fresh = check.on() and ask("AHVisitOpen") ~= true
            syncDataEvents()
            pcall(BBB.CancelScanRefresh, BBB)
            if check.fresh then scheduleRefresh() end
            return
        elseif event == "AUCTION_HOUSE_CLOSED" then
            -- The lane is told here too, because it may hear no close of its own. Repaints now, so
            -- no figure outlives the visit.
            visitOpen = false
            check.wanted, check.stopped, check.unseen = false, false, false
            check.pick, check.pickAt, check.askedAt = nil, nil, nil
            sweepWatch.shown = nil
            syncDataEvents()
            ask("AHCancelVisitEnded")
            selected = nil
            skipped = {}
            lastEnding = nil
            afterStop = nil
            rescanRefused = false
            rereads.current = nil
            for _, view in ipairs(views) do
                view.gateSince, view.readingSince, view.readAsOf = nil, nil, nil
            end
            -- The game's refusal of Cancel next holds for one visit; the next offers the try press
            -- again.
            if type(UI.ForgetMechanismRefusal) == "function" then
                UI.ForgetMechanismRefusal("cancel")
            end
            standDownPresses()
            pcall(BBB.CancelScanRefresh, BBB)
            return
        elseif event == "GET_ITEM_INFO_RECEIVED" then
            local id = tonumber(first)
            if id == nil then return end
            if ask("AHCancelItemLoaded", id) == true then
                -- Repaints now, so the bar names the newly judged listing before a click can land.
                pcall(BBB.CancelScanRefresh, BBB)
                return
            end
            if not displayedItems[id] then return end
        elseif event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
            -- Arrives before `InCombatLockdown()` answers true.
            fighting = event == "PLAYER_REGEN_DISABLED"
            if not visitOpen then return end
            -- The kit offers Cancel next again in this same event, so the bar must name its listing
            -- before a click can land.
            if not fighting then
                pcall(BBB.CancelScanRefresh, BBB)
                return
            end
        elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
            -- In this very event, so no click lands before the repaint.
            readiness.gateSent()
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

-- A verdict reached under another bait setting counts as aged.
if type(BBB.OnPreferenceChanged) == "function" then
    pcall(BBB.OnPreferenceChanged, BBB, function(id)
        if id == nil or id == "sell.bait" or id == "sell.bait.percent" then scheduleRefresh() end
    end)
end
