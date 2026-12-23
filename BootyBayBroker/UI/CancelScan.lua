-- UI/CancelScan.lua — the cancel-scan section: the player's own listings a sweep has
-- judged, ranked by what is at risk, cancelled one confirmation at a time. Every row is
-- its OWN validated cancel task (a plan's, or the lane's `local:cancel`), so it may show
-- the player's own price, and the rows the model licenses the live lowest with its age
-- (two; on Retail and WoW Forever every proposal besides); `riskCopper` is never
-- rendered, so no other row's lowest can be reconstructed.
-- Selection is selection, never a batch; no timer advances anything; every value region
-- is CLEARED, not merely hidden; only the visible mount arms; no Blizzard frame is
-- touched; one measured UI.Stack and one action bar.

local _, BBB = ...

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

-- ── Client and shell reads, each feature-detected and pcall'd ───────────────

-- The task surfaces' shared scaffold (UI/Surface.lua).
local Surface = UI.Surface
local call, ask = Surface.call, Surface.ask
local themeRow, themeSpace = Surface.themeRow, Surface.themeSpace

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

-- The head states the RESULT: where the host already names the section, its title is
-- what the scan found.
function TEXT.headCount(count)
    return BBB.FormatLabel("AUC_CANCEL_SELECTED", "%d to cancel", count)
end

function TEXT.headNone()
    return label("AUC_CANCEL_HEAD_NONE", "Nothing to cancel")
end

-- Nothing proposed while some listings could not be checked: never "nothing to cancel".
function TEXT.headUnchecked(count)
    return BBB.FormatLabel("AUC_CANCEL_HEAD_UNCHECKED", "%d unchecked", count)
end

-- The state view's titles and next steps, one per state that shows no rows.
function TEXT.unscannedTitle()
    return label("AUC_CANCEL_TITLE_UNSCANNED", "Not checked yet")
end

-- Over a press this auction house refuses outright (a neutral house): Shopping's word for
-- the same refusal.
function TEXT.notHereTitle()
    return label("AUC_CANCEL_TITLE_NOT_HERE", "Not at this house")
end

-- A sweep that gave its search way before it checked anything; the press under it starts
-- it again.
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

-- The bar's title while a sweep runs (a wait title read as stuck); the wait titles stay
-- for a held press and a search past the bound.
function TEXT.scanningTitle()
    return label("AUC_CANCEL_BAR_SCANNING", "Scanning")
end

-- What cancelling costs, as a labelled figure: a bid's fee in money, the legacy house's
-- deposit in words (the deposit paid is not readable back from an owned row).
function TEXT.costLabel()
    return label("AUC_CANCEL_COST_LABEL", "Cancel fee")
end

function TEXT.costBid()
    return label("AUC_CANCEL_COST_BID", "this auction has a bid")
end

function TEXT.costDeposit()
    return label("AUC_CANCEL_COST_DEPOSIT", "your deposit")
end

-- A legacy listing with a bid: the fee's figure, and the deposit goes with it.
function TEXT.costBidDeposit()
    return label("AUC_CANCEL_COST_BID_DEPOSIT", "plus your deposit: this auction has a bid")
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

-- The same where the cancel cost a fee (a bid's, on Retail and WoW Forever): the fee the
-- lane booked for it.
function TEXT.doneFee(name, count, coins)
    return BBB.FormatLabel("AUC_CANCEL_DONE_NAMED_FEE",
        "Cancelled %s ×%d, which comes back to you in the mail. The cancel fee was %s.",
        name, count, coins)
end

-- The bar's line over a listing the player picked that the head does not count, after its
-- Reason word as the title: the press beside it cancels that listing.
function TEXT.anyway(name, count)
    return BBB.FormatLabel("AUC_CANCEL_ANYWAY", "cancel %s ×%d anyway?", name, count)
end

-- The same over a listing with a bid, naming the fee the game quotes for cancelling it.
function TEXT.feeNamed(name, count, coins)
    return BBB.FormatLabel("AUC_CANCEL_FEE_NAMED", "cancelling %s ×%d will cost %s.", name, count,
        coins)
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

-- A cancel the game never answered: its listing left the queue at the press, so the
-- press moves on to the others, and a Rescan reads whether it went.
function TEXT.unknown()
    return label("AUC_CANCEL_UNKNOWN", "The game never said whether that listing was"
        .. " cancelled. Press Rescan to read your listings again.")
end

-- A refusal that left the listing up, in the lane's words, and the two ways on: two
-- sentences after the bar's title, so the lane's lower-case clause opens on a capital.
function TEXT.failedNext(words)
    if type(UI.OpenOnCapital) == "function" then
        local ok, raised = pcall(UI.OpenOnCapital, words)
        if ok and type(raised) == "string" then words = raised end
    end
    return BBB.FormatLabel("AUC_CANCEL_FAILED_NEXT",
        "%s. Skip it, or press Rescan to read your listings again.", words)
end

-- A cancel press stopped on a market reading too old to cancel on: the listing's market
-- is read again, and the press comes back over what that reading finds. The posting
-- surface's own sentence for its re-price.
function TEXT.repricing()
    return label("AUC_STATE_REPRICE", "re-checking the price.")
end

-- The guided row over a market reading too old to cancel on: the instruction waits for
-- the player's own press of Check the price, after "Numbers out of date".
function TEXT.guidedAged()
    return label("AUC_CANCEL_GUIDED_AGED",
        "press Check the price before you cancel this listing.")
end

-- The guided row's move while its Enable Cancel next stands offered (Retail and WoW
-- Forever): that press and then Cancel next, by their own captions, and not the house's tab
-- beside them.
function TEXT.guidedTry()
    local cancel = UI.ConfirmCaption("CANCEL_NEXT")
    return BBB.FormatLabel("AUC_CANCEL_GUIDED_TRY",
        "to cancel this listing, press \"%s\", then \"%s\".", UI.TryButtonText(cancel), cancel)
end

-- Under "Lowest each" on a row marked Lowest: the lowest is the player's own. A next
-- seller's price the row may show is named the next lowest on its hover.
function TEXT.lowestYours()
    return label("AUC_CANCEL_LOWEST_YOURS", "yours")
end

-- The same where others ask that very price as well; how many units they list there is on the
-- row's hover (TEXT.othersSamePrice).
function TEXT.lowestTied()
    return label("AUC_CANCEL_LOWEST_TIED", "tied")
end

function TEXT.othersSamePrice()
    return label("AUC_CANCEL_OTHERS_SAME_PRICE", "Others at your price")
end

function TEXT.nextLowest()
    return label("AUC_CANCEL_NEXT_LOWEST", "Next lowest")
end

-- What a reading's bait rule skipped (AHCancel.lua passedNote), in the words the Sell tab
-- and Auctioning say it in; nil off Retail and WoW Forever and where it skipped none.
function TEXT.passed(model)
    local note = BBB.FIRST_OPEN == true and type(model) == "table" and model.passed or nil
    if type(note) ~= "table" or tonumber(note.units) == nil or tonumber(note.percent) == nil then
        return nil
    end
    return BBB.FormatLabel("AUC_BAIT_PASSED", "skipped %s listed %s%% lower",
        tostring(note.units), tostring(note.percent))
end

-- A re-read that took the listing out of the proposals, after the title "Left alone",
-- naming the listing: the bar's context already shows the next one.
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

-- A legacy row "Check the new numbers" could not find again on the owner list: never
-- pointed at another listing, so the way on is a rescan.
function TEXT.moved()
    return label("AUC_CANCEL_MOVED_RESCAN",
        "that listing moved on your list, so press Rescan to check it again.")
end

-- The captions this surface's own buttons carry, as resolvers (the shape test_locales
-- reads) for the (key, fallback) pairs the widgets take. `RESCAN` and `SKIP` are the
-- shared catalog's (`UI.ButtonCaption`).
local CAPTION = {
    START = function() return label("AUC_CANCEL_START", "Scan my auctions") end,
    STOP = function() return label("AUC_CANCEL_STOP", "Stop") end,
}

-- The two column heads this surface mints. Everything else reads out of the SHARED
-- catalog, because one Qty column reads "Qty" in every section in every language.
local COLUMN_TEXT = {
    item = function() return UI.ColumnLabel("ITEM") end,
    qty = function() return UI.ColumnLabel("QTY") end,
    timeLeft = function() return UI.ColumnLabel("TIME_LEFT") end,
    verdict = function() return UI.ColumnLabel("REASON") end,
    yourPrice = function() return label("AUC_COL_YOUR_PRICE", "Your price") end,
    lowest = function() return label("AUC_COL_LOWEST", "Lowest") end,
    cheaper = function() return label("AUC_COL_CHEAPER", "Cheaper") end,
}

-- The verdict column's words, each { tone, word }: the lane's verdict as one short word
-- under its glyph (its whole sentence is a clause a narrow cell would cut). The three
-- verdicts pane 1 of the auctioning section shows use the same keys. Short on purpose:
-- the column is as wide as its widest word.
local VERDICT_BADGE = {
    propose = { "warn", function() return label("AUC_OWNED_UNDERCUT", "Undercut") end },
    expiring = { "warn", function() return label("AUC_OWNED_EXPIRING", "Expiring") end },
    top_listed = { "ok", function() return label("AUC_OWNED_LOWEST", "Lowest") end },
    within_threshold = { "muted", function() return label("AUC_VERDICT_CLOSE", "Near lowest") end },
    above_min = { "muted", function() return label("AUC_VERDICT_AT_FLOOR", "At min price") end },
    not_expiring = { "muted",
        function() return label("AUC_VERDICT_NOT_EXPIRING", "Not expiring") end },
    -- MUTED, the tone pane 1 of the Auctioning section gives a listing nothing checked (in a
    -- word of its own): a listing the sweep could not check is a gap in the reading, not a
    -- fault the player caused.
    unavailable = { "muted", function() return label("AUC_VERDICT_UNCHECKED", "Unchecked") end },
    skipped = { "muted", function() return label("AUC_CANCEL_SKIPPED", "Left alone") end },
    -- The only cheaper listings bring less than a vendor pays (AHCancel.lua pastVendor).
    left_alone = { "muted", function() return label("AUC_CANCEL_SKIPPED", "Left alone") end },
    moved = { "muted", function() return label("AUC_CANCEL_MOVED", "Moved") end },
    has_bid = { "muted", function() return label("AUC_VERDICT_HAS_BID", "Has a bid") end },
}

-- The verdict words alone, for the column's width sample.
local VERDICT_WORD = {}
for verdict, badge in pairs(VERDICT_BADGE) do VERDICT_WORD[verdict] = badge[2] end

-- A proposal whose listing carries a bid, on Retail and WoW Forever: cancelling it costs a
-- fee and it may still sell, so it is armed only where the player picks it.
local function bidHeld(model)
    return BBB.FIRST_OPEN == true and type(model) == "table" and model.bid == true
        and model.verdict == "propose"
end

-- The verdict column's token for one queue row. A proposal the `expiring` rule made
-- reads "expiring", the word pane 1 gives the same listing; "undercut" there would say
-- the market moved when the listing is only running out of time.
local function verdictToken(model)
    if model.moved then return "moved" end
    if bidHeld(model) then return "has_bid" end
    if model.verdict == "propose" and model.ruleKind == "expiring" then return "expiring" end
    return model.verdict
end

-- Where this client's Long band ends (`OwnedAuctions.lua` AuctionLongBandEdgeHours):
-- 8 h on Classic Era, 12 h everywhere else. Looked up at call time.
local function longBandEdgeHours()
    local edgeHours = BBB.AuctionLongBandEdgeHours
    if type(edgeHours) ~= "function" then return 12 end
    local ok, hours = pcall(edgeHours)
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

-- A figure inside a bar sentence: the client's coins at the small face's own size.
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

-- What a cancel loses on Retail and WoW Forever, where the deposit goes with every one: the
-- deposit itself where the addon's own record of the post settles it (AHCancelCostNotice).
function TEXT.losesDeposit(copper)
    copper = tonumber(copper)
    local coins = copper ~= nil and copper > 0 and coinsText(copper) or nil
    if coins ~= nil then
        return BBB.FormatLabel("AUC_CANCEL_LOSES_DEPOSIT_OF", "cancelling loses the %s deposit",
            coins)
    end
    return label("AUC_CANCEL_LOSES_DEPOSIT", "cancelling loses the deposit")
end

-- The FRAME clock, in AHCoordinator.lua's feature-detection order, nil where neither
-- exists: the clock the lane stamps `lowestAt` with. `BBB:ServerNow()` is a wall epoch and
-- `GetTime()` session uptime, so an age taken across them is no age.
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

-- THE SECOND CLOCK, in the OPPOSITE order on purpose: an instant handed to Confirm.lua's
-- freshness belt as `ctx.asOf` must be on `GetTime`, the series the belt reads, or the
-- press arms stale (UI/Shopping.lua's `frameNow` keeps the same rule); the precise clock
-- is only the fallback.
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

-- A shared fragment drawn as a sentence of its own: refusal words are lower case and
-- unstopped for splicing after a title, so the state view raises the first letter at the
-- draw (`UI.OpenOnCapital`) and ends it on a full stop.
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

-- Whether the player left this row's listing alone: on Retail and WoW Forever by its auction
-- number, until logout or a /reload (Undercuts.lua), elsewhere by its place, for the visit.
local function leftAlone(model)
    if type(model) ~= "table" then return false end
    if model.auctionId ~= nil and ask("UndercutSkipped", model.auctionId) == true then
        return true
    end
    return skipped[model.index] == true
end

-- The one cancel a press is waiting on the game for, with the lane's last outcome as it
-- stood at the press: the lane publishes no "observing" flag, so a NEW outcome tells the
-- paint the window closed on this attempt. And an unknown the press's own deadline
-- settled first.
local cancelWatch = nil
local cancelReconcile = nil
-- How the last cancel a press made ENDED, as the press reported it ({ press, result,
-- code, index }). An ending whose listing left the queue (confirmed, unknown, a failure
-- the server answered for a listing gone) hands the press on to the next proposal and
-- its words stay on the bar over it; a failure that left its listing up stays on the
-- bar, in its own words, until the player moves on. A confirmed ending also carries
-- the item and the count the lane observed going (`itemId`, `count`), which the bar's
-- "Done" names.
local lastEnding = nil
-- The bar's kind and model for an ending (defined with the bar's "Done", below).
local endingState
-- A press whose stop came down, and the listing the stop was about: the next listing the
-- press is armed on acts only once it has stood on screen (UI.CONFIRM_SETTLE_SECONDS, the
-- context's `shownAt`). { press, from, index, at }; `index` and `at` once armed.
local afterStop = nil
-- Whether the player's last Rescan press started nothing while checked rows were on
-- screen: the bar says why until the player does something else.
local rescanRefused = false
-- THE RE-READ of one listing's market (AHCancelRecheck), this file's private table for
-- it. `current` is the listing a stale cancel press, or the guided row's Check the price,
-- asked the market again for: { index, pending, refusal, led, itemId }, the refusal word
-- where the re-read did not go out or read nothing, and the verdict a reading that took
-- the listing out of the proposals reached. The bar says either until the player does
-- something else.
local rereads = { current = nil }
-- Cancel next's readiness on Retail and WoW Forever (defined with the press, below).
local readiness = {}
-- The sweep search a repaint is already booked for at the stall bound, so a search the
-- game holds is said without anything polling (CancelScanState).
local stallBooked = nil

-- THE VISIT, LATCHED HERE, for the reason UI/Auctioning.lua gives: neither published
-- predicate is right on every client, so this file takes both edges on its own frame.
local visitOpen = false

-- The market sweep's watch (UI.SweepHold.watch) and the latch it reads.
local sweepWatch = {}
local function isVisitOpen() return visitOpen end

-- A fight, from PLAYER_REGEN_DISABLED, which fires before the lockdown answers true.
local fighting = false

-- THE CHECK THAT STARTS ITSELF (Retail and WoW Forever): Undercuts coming into view at an open
-- house checks the player's own auctions with no press, unless what the last check found still
-- stands. It reads; every cancel is still the player's own press. `wanted` while one is owed;
-- `stopped` once the player pressed Stop, for the visit or until Rescan; `fresh` in the frame the
-- house opens, before the lane has heard of it; `unseen` for a check asked for out of view
-- (/bbb cancelscan), which runs there. `pick` is the auction My auctions opened the section for
-- (CancelScanPick), until the check has listed it; `selectedId` the auction the player's selection
-- is, whose key (`selected`) is one run's alone.
local check = { wanted = false, stopped = false, fresh = false, unseen = false }

-- The item ids the list shows right now, refilled in place.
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
--
-- The scope filter is the one the choke's gate 4 asks before AHCancel sweeps, so the
-- section shows exactly the rows it sweeps.
local planCancelTasks, notePlanSequence = Surface.planTasks("cancel_scan")

-- `list` without the tasks past their own validUntil, read at call time (the memo above
-- lives as long as the plan): the choke's gate 1 refuses such a task whatever its list's
-- window, an unanswering clock included, and the first task in scope is the one the scan
-- press starts, so a stale one would hold the press off the player's own listings.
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

--- The cancel-scan tasks this character may work, in the plan's own display order.
function BBB:CancelScanTasks()
    local _, scoped = cancelTasks()
    local out = {}
    for index, task in ipairs(scoped) do out[index] = task end
    return out
end

-- Whether the plan's choke refuses `uid` at THIS house for being a neutral one: every
-- auction task names a faction market (`neutral_house`). Asked only where the house reads
-- neutral.
local function neutralRefused(uid)
    if type(uid) ~= "string" or uid == BBB.AH_CANCEL_LOCAL_UID then return false end
    if ask("IsNeutralAuctionHouse") ~= true then return false end
    local choke = BBB.WorkflowActionTask
    if type(choke) ~= "function" then return false end
    local ok, block, _, _, cause = pcall(choke, BBB, uid)
    return ok and block == nil and cause == "neutral_house"
end

-- The task a scan press starts: the first task in scope, else the lane's own over the
-- player's own listings, which passes no scope gate (WorkflowPlan.lua `LocalActionTask`)
-- and so also stands in where a neutral house refuses the first. One task at a time by
-- construction — the wire bounds a plan at four cancel-scan tasks and a sweep holds the
-- one query slot.
local function startTaskUid()
    local own = type(BBB.AH_CANCEL_LOCAL_UID) == "string" and BBB.AH_CANCEL_LOCAL_UID or nil
    local first = BBB:CancelScanTasks()[1]
    if first and not (own ~= nil and neutralRefused(first.taskUid)) then return first.taskUid end
    return own
end

-- The task the surface works: the last sweep's own, whose rows the queue holds, else the
-- one a scan press would start.
local function currentTaskUid()
    local state = ask("AHCancelScanState")
    if type(state) == "table" and type(state.taskUid) == "string" then
        return state.taskUid
    end
    return startTaskUid()
end

-- How many of the player's own listings the owned read holds (a sold row is money in
-- the mail, not a listing), or nil where this visit's read has not answered. None is
-- said only over a whole read with nothing newer coming, as pane 1 says it
-- (UI/Auctioning.lua MyAuctionsState).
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

-- How many rows the lane's queue holds, from its state (no row is copied for a count).
local function queuedCount(lane)
    local count = tonumber(type(lane) == "table" and lane.queued or nil)
    if count ~= nil then return count end
    return #queueRows()
end

-- Whether the market sweep stopped this section's sweep or refused its press
-- (AHCancel.lua `scan_running`, which the lane lets go once the hold ends): the bar names
-- the sweep and offers the player's pause (UI/Auctioning.lua `UI.SweepHold`).
local function sweepHeld(lane)
    return type(UI.SweepHold) == "table"
        and (lane.reason == "scan_running" or lane.startRefusal == "scan_running"
            or lane.holding == "scan")
end

local function sweepLine()
    return ask("AHSweepHoldText", UI.SweepHold.which() or "held") or ""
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
    local running = lane.running == true or lane.holding ~= nil
    local idle = not running
    local ready, reason = ask("AHReady", "cancel", idle)
    if ready ~= true then
        if reason == "adapter_disabled" then return "adapter_disabled" end
        if reason == "unsupported_client" or reason == "generation_unknown" then
            return "adapter_unsupported"
        end
        -- A fight keeps the list the sweep found, its presses greyed under the bar's
        -- combat line as Shopping's and Auctioning's are; only a section with nothing
        -- read yet says the fight in place of the list.
        if reason == "combat" and queuedCount(lane) == 0 then return "in_combat" end
        if reason == "ah_closed" then return "ah_closed" end
    end

    -- A sweep in flight is SCANNING whatever the pacer says: its own query shuts the gate
    -- after every search and the sweep waits it out (AHCancel.lua awaitGate). Past
    -- BBB.AH_CANCEL_SEARCH_STALL the gate is somebody else's or the game's, and the
    -- section says so; the sweep resumes when the gate reopens.
    local state = lane
    if running then
        -- The player's own check on Retail and WoW Forever lists what it finds as it finds it.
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
    -- (Under a task list the read is copied only when the lane holds no listing at all.)
    -- The player's own check whose listings all left by another hand has nothing behind it either.
    local queued = queuedCount(state)
    local left = state.yields == true and queued == 0 and (tonumber(state.cancelled) or 0) == 0
    if (state.taskUid == nil or left)
        and (#scoped == 0 or (tonumber(state.ownedListed) or 0) == 0) then
        local listed = listedCount()
        if #scoped == 0 and listed == nil then return "reading" end
        if listed == 0 then
            if #scoped == 0 and #all > 0 then return "wrong_scope" end
            return "no_listings"
        end
    end
    local why = state.reason
    if why == "owned_stale" or why == "visit_query" then return "reading" end
    -- A sweep the visit's searches or the game's gate cut short still found what it
    -- found: its checked rows are shown and armed, and the head says how far it got.
    -- Showing none of them left every proposal it had reached unreachable.
    if (why == "budget_spent" or why == "throttled" or why == "scan_running")
        and queued > 0 then
        return "partial_scan"
    end
    -- Held before it checked anything: the press is what to do once the hold lifts, and
    -- the bar says what holds it.
    if why == "scan_running" then return "unscanned" end
    if why == "budget_spent" then return "budget_spent" end
    if why == "throttled" then return "throttled" end
    if why == "adapter_disabled" then return "adapter_disabled" end
    if why == "adapter_unsupported" then return "adapter_unsupported" end

    -- An older state's word: an empty queue after a lane threw it away was a sweep to run
    -- again (the lane now keeps its queue).
    if queued == 0 and why == "rescan_required" then return "rescan" end
    -- A sweep that YIELDED its search to another (a purchase, a post, the player's
    -- own focus) before it checked anything: the press is what to do, not a claim
    -- that nothing is undercut. With rows checked it is a partial scan like any other.
    if queued == 0 and ask("AHSearchPreempted", why) == true then return "unscanned" end
    -- A press that started nothing at all (a refusal no state above names): the press
    -- is still what to do, and the empty view says why this one did not run
    -- (stateResolver) rather than claiming nothing is undercut.
    if queued == 0 and state.startRefused == true then return "unscanned" end
    -- No sweep behind an empty list yet, or one stopped before its first answer: the press is
    -- what to do, not a claim that nothing is undercut.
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

-- ── The refresh economy (spec 2026-09-22 D11) ───────────────────────────────
--
-- As UI/Auctioning.lua: one repaint on the next frame per event burst, hidden mounts
-- marked dirty, item data repainting only an item on screen.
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

-- Whether a check is owed and would be the player's own: a website cancel task writes receipts
-- and moves a cursor, so it keeps its press.
function check.owed()
    return check.wanted and check.on() and visitOpen and not check.stopped
        and startTaskUid() == BBB.AH_CANCEL_LOCAL_UID
end

-- Start the check that is owed, where the section is in view and no fight is on. One that still
-- stands is left as it is, and goes on where it waited. With nothing listed it stays owed, for
-- the first auction put up.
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
    -- Rows a market scan keeps from being checked again are checked once it is through, and the
    -- first auction put up once the list holds it.
    check.wanted = started ~= true and (why == "scan_running" or why == "no_items")
    return true
end

-- ── The presses ─────────────────────────────────────────────────────────────

-- The listing the player picked (its owned-list index), or nil. Not the list's drawn
-- selection: with nothing picked the list draws the armed default proposal.
BBB._seams.CancelScanSelection = function() return selected end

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
    -- The second click of the double-click that opened the section picks nothing else.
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

--- Undercuts opened with one of the player's auctions picked, for a click on its Undercut row
--- elsewhere: the check, one the player stopped too, reads that one first and it is picked as the
--- list shows it, in place of an older pick. Answers whether the section opened. Retail and WoW
--- Forever.
function BBB:CancelScanPick(auctionId)
    if not check.on() or auctionId == nil or type(UI.ShowSection) ~= "function" then return false end
    local stopped, before = check.stopped, selected
    check.pick, check.pickAt, check.stopped, selected = auctionId, beltNow(), false, nil
    -- Before the section shows: its first repaint sends the next lookup.
    ask("AHCancelScanReorder")
    if UI.ShowSection("cancel") ~= true then
        check.pick, check.pickAt, check.stopped, selected = nil, nil, stopped, before
        return false
    end
    BBB:CancelScanRefresh()
    return true
end

--- The auction that click named, while the check has yet to list it.
function BBB:CancelScanPicked() return check.pick end

-- What the surface remembers of the last check's rows, let go as a new one starts.
function check.forget()
    selected, lastEnding, afterStop, rereads.current = nil, nil, nil, nil
    check.rested = nil
    standDownPresses()
end

-- The player's scan press: `Rescan` re-runs the sweep from the top. Answers whether it
-- started, or the lane's refusal word. A RESCAN IS THE RE-READ AN UNKNOWN WAITS FOR (a
-- cancelled listing is not on the owned list), so the unknown latch is released here.
function BBB:CancelScanRescan()
    -- Not the last sweep's task: a list that ran out or was replaced since no longer
    -- offers it, and the choke would refuse every press over it until a /reload.
    local uid = startTaskUid()
    if uid == nil then
        BBB:CancelScanRefresh()
        return false, "plan_stale"
    end
    -- A sweep already in flight is STOPPED first: the lane refuses a second start
    -- while one is running, and a rescan press that answered `in_flight` would be a
    -- button that does nothing.
    if laneState().running == true then ask("AHCancelScanStop", "stopped") end
    check.wanted, check.stopped, check.unseen = false, false, not check.seen()
    local started, reason = ask("AHCancelScanStart", uid)
    local lane = laneState()
    if started or lane.pending then
        if type(UI.ClearUnknownLatch) == "function" then pcall(UI.ClearUnknownLatch, uid) end
        skipped = {}
        check.forget()
    end
    -- A press the lane refused over rows it had already checked leaves those rows on
    -- screen and armed (AHCancel.lua's state keeps the finished sweep's reason), so the
    -- section's own state says nothing about it: the bar does (paintView).
    rescanRefused = not started and not lane.pending and queuedCount(lane) > 0
    BBB:CancelScanRefresh()
    if started ~= true then return false, reason end
    return true, nil
end

--- The player's stop press. The check that starts itself then waits for Rescan or the next visit.
function BBB:CancelScanStop()
    check.wanted, check.stopped = false, true
    local stopped = ask("AHCancelScanStop", "stopped")
    BBB:CancelScanRefresh()
    return stopped == true
end

-- The plan stamps every receipt row needs, read the way AHPost.lua reads them: a
-- row minted without the resident plan's own sequence is a row the server cannot
-- place, and a uid whose revision this plan does not carry is not this plan's task.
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

-- `[ Skip ]`: the player leaving one listing alone. Records
-- `task_skipped(player_skipped)` and cancels nothing. `auctionId` is the auction shown, where
-- the caller shows one. Answers whether it was recorded.
function BBB:CancelScanSkip(index, auctionId)
    local at = tonumber(index or selected)
    if at == nil then return false end
    for _, row in ipairs(auctionId == nil and queueRows() or {}) do
        if row.index == at then auctionId = row.auctionId end
    end
    if auctionId == nil or ask("UndercutSkip", auctionId) ~= true then
        skipped[at] = true
    else
        -- No event says it: Auctioning's own list calls it Left alone as it shows again.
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

--- Whether the player has left this listing alone (leftAlone).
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

-- ── The provider ────────────────────────────────────────────────────────────

-- The columns and their drop order (spec 2026-09-22 section 3.5): the item takes what the
-- others leave; the time left goes first, then the market's lowest and the count (the
-- detail still carries both, and the count follows the item's name once its column has
-- gone, `paintRowCount`). The player's own price and the verdict never drop. Money columns
-- take the one measured money width. A word column after a figure keeps a LEAD
-- (`UI.LIST_FIGURE_LEAD`), so a muted dash and "2 – 12 h" never read as a range. The two
-- word columns are as wide as their widest word (`sample`, measured over EVERY word so
-- they do not move between refreshes), the declared width their floor.
local COLUMNS = {
    -- The name's floor is what keeps Qty from coming back into the dock's 356 units
    -- at the name's expense: under it, "Bolt of Woolen Cloth" is cut for a count.
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 112,
      sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 40, priority = 2,
      sortable = false, justify = "RIGHT" },
    -- The list's two prices are per item, against stacks of any size; the heads say so
    -- (the detail's labels name the one listing beside its Qty).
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

-- The list's own horizontal rhythm over the declared columns at their widest, through the
-- list's own arithmetic (`UI.ListDeclaredWidth`), so this section and the list cannot
-- disagree. The compact width is the floor without the list.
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

-- How long a listing still runs: on Retail and WoW Forever the real time ("19 h 20 m"), else the
-- client's band in words.
local function timeLeftWords(model, now)
    local text = nil
    if BBB.FIRST_OPEN == true and type(BBB.AuctionTimeLeftText) == "function" then
        text = BBB.AuctionTimeLeftText(model.endsAt, now)
    end
    if text ~= nil then return text end
    local resolver = TIME_LEFT_TEXT[tonumber(model.timeLeftBand) or 0]
    return resolver and resolver() or ""
end

-- RETAIL AND WOW FOREVER SAY HOW MANY UNITS STAND CHEAPER, one or five hundred: a column of a
-- fixed width beside the lowest. Time left gives way before it, and before a name is cut beside
-- it, and is as wide as the longest real time. Decided at the first build, since FirstOpen.lua
-- loads after this file.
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

-- The widest name the queue's item cells draw: the Item column's `want`, so the coins'
-- spaces give way before a listing's name is cut (UI/List.lua).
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

-- A count's words, one resolver per count: a scroll that hands a pooled cell another
-- count builds nothing.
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

-- The stack's count where the list has no Qty column (the dock): after the item's own
-- name, as the bar and the detail write it. Never on the icon, which a count of two
-- digits covered. It costs the name nothing while the two fit the item's column and the
-- blank the price beside it leaves before its figure (`free`); past that the name gives
-- up the rest. A stack of one carries none. The row holds the region, which may stand
-- past the cell. Latched on the count, the name, the column and the blank.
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
    -- The name as drawn: whole, or cut at its own column's edge.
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

-- The item string of the version a listing is, for its hover: a WoW Forever variant's own
-- (its house suffix), else nil for the item's id.
local function versionLink(itemId, houseSuffix)
    local suffix = tonumber(houseSuffix)
    if itemId == nil or suffix == nil or suffix <= 0 then return nil end
    local link = ask("ItemVersionString", itemId, suffix)
    return type(link) == "string" and link or nil
end

-- That version's whole name ("Short Bastard Sword of the Bear") and the end that tells it from
-- another, or nil for an item of one version and while the client has not named it.
local function versionName(itemId, houseSuffix)
    if versionLink(itemId, houseSuffix) == nil then return nil end
    local name, _, tail = ask("ItemVersionName", itemId, tonumber(houseSuffix))
    if type(name) ~= "string" or name == "" then return nil end
    return name, tail
end

-- A listing's item in `cell`: a version by its whole name, whose end is never cut.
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

-- Whether a row's Reason reads Lowest, on Retail and WoW Forever: its Lowest each then
-- says the lowest is the player's own, never a dash and never a next seller's higher price.
local function leadsRow(model)
    return BBB.FIRST_OPEN == true and type(model) == "table" and not leftAlone(model)
        and verdictToken(model) == "top_listed"
end

-- One listing's Lowest each, in the list's cell or the detail's: the lowest it was judged by,
-- the muted glyph where the lane licenses none, and on a row marked Lowest the word: the
-- player's own, or shared with others who ask the same.
local function paintLowest(region, model)
    if leadsRow(model) and type(region.SetResolver) == "function" then
        -- The glyph first, so the word wears the muted ink a cell with no figure wears.
        region:SetCopper(nil)
        region:SetResolver((tonumber(model.tied) or 0) > 0 and TEXT.lowestTied
            or TEXT.lowestYours)
        return
    end
    region:SetCopper(model.lowestCopper)
end

-- How many units other sellers ask less for, or "" for none.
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
    -- The player's OWN price, on every row: their own money, not the market's.
    if cells.yourPrice ~= nil and type(cells.yourPrice.SetCopper) == "function" then
        cells.yourPrice:SetCopper(model.ownUnitCopper)
    end
    -- After the price, whose blank before its figure the count may stand in.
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
    -- RULE 2. `lowestCopper` is nil on every row outside the ones the lane licenses,
    -- so this cell renders the muted glyph there — and `riskCopper` is not read at
    -- all, on any row, because it and the own price together are the market lowest.
    if cells.lowest ~= nil and type(cells.lowest.SetCopper) == "function" then
        paintLowest(cells.lowest, model)
    end
    -- Blank where nobody asks less, and "500+" where the house showed only part of them.
    if cells.cheaper ~= nil and type(cells.cheaper.SetRaw) == "function" then
        cells.cheaper:SetRaw(provider.cheaperText(model))
    end
    -- Written even while the column is dropped, so the word is current the moment
    -- the width brings it back.
    if cells.timeLeft ~= nil and type(cells.timeLeft.SetUntrusted) == "function" then
        cells.timeLeft:SetUntrusted(self.cache:Get(index, "timeLeft") or "")
    end
    -- The badge latches on (state, key), so re-binding the same row costs nothing.
    if cells.verdict ~= nil and type(cells.verdict.SetState) == "function" then
        local token = leftAlone(model) and "skipped" or verdictToken(model)
        local badge = VERDICT_BADGE[token] or VERDICT_BADGE.unavailable
        cells.verdict:SetState(badge[1], badge[2])
    end
end

-- A reading's words as a line of their own, on a capital.
local function onCapital(words)
    if type(words) ~= "string" or type(UI.OpenOnCapital) ~= "function" then return words end
    local ok, raised = pcall(UI.OpenOnCapital, words)
    return ok and type(raised) == "string" and raised or words
end

-- A row's lowest says when it was read, on Retail and WoW Forever; a proposal past the
-- listings the lane licenses reads its verdict with no lowest beside it, and its hover
-- says how to read that figure. A row marked Lowest names a next seller's price the next
-- lowest, but for one others match, whose next price is the player's own: it says how many do and
-- when that was read. A reading held past a bait says what it skipped. The units standing cheaper
-- are said where the list has no column for them, those at the player's own price always; one only
-- a price under a vendor's undercuts gives that price and why it is left alone.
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
        -- Spelled as the cell spells it, at the tooltip line's size.
        local coins = coinsText(model.lowestCopper)
        if seconds == nil or coins == nil then return end
        local vendor = model.verdict == "left_alone" and tonumber(model.vendorCopper) or nil
        write:Pair(leadsRow(model) and TEXT.nextLowest() or COLUMN_TEXT.lowest(), coins)
        write:Age(lowestAgeText(seconds))
        if vendor ~= nil then
            write:Text(onCapital(model.lowestCopper < vendor
                and label("AUC_SOURCE_VENDOR_MORE", "vendor pays more")
                or label("AUC_SOURCE_VENDOR_MORE_CUT", "vendor pays more after cut")))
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
        -- A selected listing that left the queue is no longer a choice, nor is one picked as
        -- one to cancel that the lane calls anything else by now: the press falls back to the
        -- queue's own next proposal.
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
        -- A band's words stand while the band does; the real time is worded again each minute.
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

-- Whether the head counts this row: a proposal nobody left alone, with no bid held back.
-- Only such a row is armed without the player's pick.
-- The tab's own number counts by the same rule (Undercuts.lua UndercutCounts).
local function headCounts(model)
    if model.moved or leftAlone(model) then return false end
    if type(BBB.UndercutCounts) == "function" then return BBB:UndercutCounts(model) == true end
    return model.verdict == "propose" and not bidHeld(model)
end

-- Pick the auction My auctions opened the section for once the list holds it as one to cancel; let
-- it go where the check called it anything else, or is over without it. One whose item the client
-- has yet to load is not judged yet.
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

-- The row the surface would arm: the player's selection where they made one, else
-- the highest-ranked row the head counts. Ranking is the lane's — margin at risk
-- descending, out of its own private array — and this only picks the first row of it
-- that is still counted. None while the auction the player clicked elsewhere is still to be read.
local function armableRow()
    if check.pick ~= nil then return nil end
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
        if headCounts(model) then return model end
    end
    return nil
end

-- A PRESS CANCELS A ROW THE HEAD DOES NOT COUNT ONLY AFTER THE BAR NAMED IT: the player's
-- pick arms the press on any row, so over such a row the bar's line, titled with the row's
-- Reason word, names the listing, and over a bid the fee the game quotes for it. Answers
-- that line's model and whether it names the fee, or nil.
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

-- Whether the player's selection is a row the lane could not find again.
local function selectedMoved()
    if selected == nil then return false end
    for _, model in ipairs(provider.rows) do
        if model.index == selected then return model.moved == true end
    end
    return false
end

-- Ask the market again for the listing at owned-list index `at`. `press` is the cancel
-- press a stale stop came from, whose next listing acts only once it has stood on screen
-- (settleFor); nil for the guided row's own press. `auctionId` is the auction that press shows.
-- The record is made first: the lane may answer inside the call.
function rereads.ask(press, uid, at, auctionId)
    -- One out at a time: its own answer settles it.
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

-- The lane's answer to a re-read, however it ended (a timer included, which no event
-- repaints on). A picked listing the answer took out of the proposals is let go, so no
-- press arms on a listing the reading found needs no cancel; an answer that read nothing
-- says so, and the press is the way to ask again.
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

-- The "Left alone" sentence for the listing the last re-read took out of the proposals.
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
    -- A reading held past a bait says what it skipped, as a sentence of its own.
    for _, model in ipairs(provider.rows) do
        if model.index == current.index then
            local passed = TEXT.passed(model)
            if passed ~= nil then said = said .. " " .. onCapital(passed) .. "." end
            break
        end
    end
    return said
end

-- THE GUIDED ROW IS NEVER AN INSTRUCTION TO CANCEL OVER A READING PAST THE PRESS'S
-- WINDOW (AHCancelReadingMaxAge): there the bar holds Check the price in the slot Cancel
-- next takes, and the market is read again only on the player's press of it, so a window
-- left open spends no search. Answers that press, or nil.
function rereads.guidedCheck(bar, press, model, reviewing)
    if model == nil or reviewing or type(bar) ~= "table" or bar.check == nil then return nil end
    if call(press, "Mechanism") ~= "player-executes" then return nil end
    if ask("AHCancelReadingAged", currentTaskUid(), model.index) ~= true then return nil end
    return bar.check
end

-- The guided row's own press: one search for the listing it stands on.
function rereads.check()
    local armed = BBB:CancelScanArmable()
    local uid = currentTaskUid()
    if armed ~= nil and not armed.rechecking
        and ask("AHCancelReadingAged", uid, armed.index) == true then
        rereads.ask(nil, uid, armed.index, armed.auctionId)
    end
    BBB:CancelScanRefresh()
end

-- One repaint booked for the instant the reading behind the press ages past its window: the
-- guided row's instruction steps down and Cancel next reads Refresh, with nothing polling. From
-- that instant a click cancels nothing, so the timer repaints itself, ahead of the next frame,
-- and is late only by what the two clocks may differ in one (REPAINT_LAG).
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

-- How old the licensed row's market reading is, in whole seconds, for the row at the
-- owned-list index, or nil. Published because the detail line renders it and a fence
-- must be able to derive it.
function BBB:CancelScanLowestAge(index)
    -- The rows this refresh already copied (refill), so a paint copies the queue once;
    -- the lane's own copy only for a listing they do not hold.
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

-- The instant the OWNED-LIST READ behind this bar landed, on the belt's clock:
-- UI.ConfirmButton ages a context from `ctx.asOf` (else from its arm, which every repaint
-- resets). DERIVED, never stamped: `BBB:AHOwnedAge()` is a difference inside the lane's
-- clock, so subtracting it from the belt clock names the same moment, and `asOf` stands
-- still across repaints. nil where there is no read or no frame clock (the belt then
-- measures the arm).
local function ownedReadingAsOf()
    local age = ask("AHOwnedAge")
    if type(age) ~= "number" or age ~= age or age < 0 then return nil end
    local now = beltNow()
    if now == nil then return nil end
    return now - age
end

--- The row a confirmation would act on, as a fresh copy, or nil. REFILLED FIRST: the
--- sweep re-orders its queue on every resolved listing.
function BBB:CancelScanArmable()
    refill()
    local model = armableRow()
    if model == nil then return nil end
    local out = {}
    for key, value in pairs(model) do out[key] = value end
    return out
end

-- A STOP IS ABOUT THE LISTING IT STOPPED ON: while a press shows one, the list's
-- highlight, the bar's item and the detail stay on that row (or on nothing once it left
-- the queue). Answers whether the press stands on a stop, and the row.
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

-- `[ Skip ]` on the bar leaves the ARMED listing alone (the player's selection, else the
-- queue's first proposal). A stop's Skip leaves the stopped listing alone and takes the
-- stop down (a listing that left the queue has nothing to record); the listing the queue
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
    -- Over a press that ENDED on this listing (refused, say), Skip is the player moving
    -- on: the ending comes down with it, so the next listing arms.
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

-- Two outcome records compared on every field the lane writes (it hands out copies): a
-- NEW outcome is how the paint learns the window closed. Each is numbered, so two alike
-- cancels are two outcomes; an identical record is no news, leaving the press to its own
-- deadline, the safe direction.
local OUTCOME_FIELDS = { "serial", "outcome", "reasonCode", "basis", "taskUid", "itemId",
    "count", "totalCopper", "cancelCostCopper", "refundedDepositCopper" }

local function sameOutcome(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for _, key in ipairs(OUTCOME_FIELDS) do
        if a[key] ~= b[key] then return false end
    end
    return true
end

-- "CHECK THE NEW NUMBERS", the stopped press's own next click (UI.ConfirmButton
-- `onReview`): the player takes the numbers the stop showed (AHCancelAcceptNumbers), the
-- list is read again and the row's record becomes them, so the next, separate click
-- agrees to the numbers on screen and still proves them inside its own click. It never
-- arms a listing the player has not seen. Answers a difference to stop on, or nil:
--   * cells that moved again since the stop was drawn are not taken: the press stops on
--     them;
--   * a listing that left the list: the press stops on "that listing is no longer there"
--     under "Show the next listing", and its next click hands the queue on, armed by the
--     next paint and acting only once shown (settleFor);
--   * numbers taken: the press stays on the reviewed row whatever its new rank; a legacy
--     row the list no longer accounts for stays selected, unarmed, under TEXT.moved.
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

-- A PRESS HANDED ON AFTER A STOP ACTS ONLY ONCE THE PLAYER HAS SEEN IT ARMED: the paint
-- arms the next proposal a frame after the click that took the stop down, on the very spot
-- clicked, so the instant it was first armed rides the context as `shownAt` and
-- UI.ConfirmButton lets a click act only after UI.CONFIRM_SETTLE_SECONDS (no timer acts).
-- The listing the stop was about is not a hand-on. Answers that instant, or nil.
local function settleFor(press, model, phase)
    local pending = afterStop
    if type(pending) ~= "table" or pending.press ~= press or model == nil then return nil end
    if phase == "review" then return nil end
    if pending.index == nil then
        if model.index == pending.from then
            -- After a stop, the listing it was about is the player's own review; after a
            -- cancel or Skip (`keepFrom`) a paint still showing that listing is no hand-on,
            -- but the next listing is.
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

-- The cancel affordance, BUILT FROM THE MECHANISM RECORD AND REBUILT WHEN IT MOVES
-- (`onMechanismChanged`, and the guided row's try press back); the old control is
-- disarmed and hidden, never destroyed. The confirm widget's own click, never a bare
-- commit binder: its `perform` is `AHCancelConfirm`, which arms and commits through the
-- registry inside the lane's checks, attempt receipt and observation window (the final
-- revalidation).
-- The try press's words over the game's refusal of Cancel next: the guided row shows it
-- greyed with them (UI.TryMechanismRow) until the visit ends, as Shopping's and
-- Auctioning's do.
local TRY_REFUSED = { key = "AUC_CANCEL_TRY_REFUSED", fallback = "The game refused Cancel next"
    .. " on this visit; cancel in the auction house's own window." }
-- Enable Cancel next's hover on Retail and WoW Forever: what the press turns on, before what
-- a refusal looks like.
local TRY_TIP = { key = "AUC_CANCEL_TRY_TIP", fallback = "This turns on Cancel next, which"
    .. " cancels the highlighted listing in one click. If the game blocks Cancel next, you get a"
    .. " blocked-action message and nothing is cancelled." }

-- A failed press in the lane's own words (AHCancelBlockText), asked before the arm
-- registry's, which has none for the lane's refusals. A refusal that leaves the listing
-- up and armable says the two ways on; the lane's other words carry their own.
local REFUSALS_MOVING_ON = { client_refused = true }

local function failureWords(code)
    local words = ask("AHCancelBlockText", code)
    if type(words) ~= "string" or words == "" then return nil end
    if REFUSALS_MOVING_ON[code] then return TEXT.failedNext(words) end
    return words
end

-- Whether Enable Cancel next takes Cancel next's slot: on Retail and WoW Forever, wherever
-- the bar can hold that slot beside Skip and the scan press, which the separate window's
-- column cannot.
local function tryInSlot(view)
    return BBB.FIRST_OPEN == true and view.mode ~= "compact"
end

local function tryWords() return UI.TryButtonText(UI.ConfirmCaption("CANCEL_NEXT")) end

-- The primary slot at one width under every word the press wears. Where Enable Cancel next
-- takes the slot (tryInSlot), also the other mechanism's words (Check the price, Enable
-- Cancel next), so a press that changes mechanism stands where the last one stood.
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
            -- A guided press measures as no caption, so its family names Cancel next's
            -- words.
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

-- The second click of a double-click on Enable Cancel next: where the slot is not shared
-- the row that click re-laid can stand Skip, the pause or the scan press where it landed,
-- and it acts on none of them.
local function settling(view)
    return not tryInSlot(view) and type(UI.ConfirmJustClimbed) == "function"
        and UI.ConfirmJustClimbed("cancel") == true
end

-- ── Cancel next's readiness (Retail and WoW Forever) ───────────────────────
--
-- THE PRESS STANDS WHERE IT IS, DRAWN NOT READY, while the game's message gate reads shut
-- and inside the dwell after the listing it acts on changed (UI/Confirm.lua `drawSettle`,
-- `figuresOf`); it is drawn ready again by itself, and nothing takes its place. A hold on
-- the gate is named on the bar only past readiness.QUIET_WAIT seconds.
readiness.QUIET_WAIT = 2
readiness.GATE_EVENTS = { "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" }

function readiness.on()
    return ask("AHVisitUncounted") == true
end

function readiness.figuresOf(ctx)
    return type(ctx) == "table" and ctx.figures or nil
end

-- How old what the press stands on may be, on Retail and WoW Forever (nil elsewhere, for the
-- kit's own bound): the click proves the listing against the client's list again, so only the
-- market reading ages it, as the lane's own check does (AHCancelConfirm check 3b).
function readiness.window()
    return readiness.on() and tonumber(ask("AHCancelReadingMaxAge")) or nil
end

-- The instant the armed press ages from: there, the market reading its verdict stands on, on
-- the belt's clock and held, so the press reads Refresh exactly where the lane would stop it;
-- else the read of the player's own list.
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

-- What a click cancels, as the row shows it: the listing and its own figures, and the cost
-- the bar shows. nil off Retail and WoW Forever.
function readiness.figuresKey(model, shownCost)
    if not readiness.on() then return nil end
    return table.concat({ tostring(model.index), tostring(model.auctionId),
        tostring(model.itemId), tostring(model.houseSuffix), tostring(model.count),
        tostring(model.ownUnitCopper), tostring(model.verdict), tostring(shownCost),
        tostring(model.bid) }, "\1")
end

-- `readiness.shuts` from the first time it was seen shut.
function readiness.gateShut()
    local shut = readiness.on() and ask("AHPostGateOpen") == false
    if shut then readiness.shuts = true end
    return shut
end

-- While a press is held for the gate the gate is read again each second, a repaint only:
-- the client may reopen it with no event to say so.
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

-- What stands on offer in the bar's primary slot and sends a message on its click: Cancel next
-- on the plain call, armed (a cancel) or stale (a read of the list), and the guided row's Check
-- the price (a read of the market) while its own re-read is not out and no fight greys it. None
-- is taken over a shut gate. A stop's own click ("Check the new numbers", "Show the next
-- listing") sends nothing and is never held.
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

-- Check the price drawn not ready in place, saying so on its hover, read as the pointer comes.
function readiness.notReadyText() return UI.NotReadyText("cancel") end

function readiness.holdCheck(press)
    call(press, "SetReason", "UI_CONFIRM_NOT_READY", readiness.notReadyText)
end

-- Draws the press not ready while the gate reads shut or a bid's fee is being read.
-- `view.gateSince` dates the hold, for the bar (readiness.named).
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

-- A message of anybody's shut the gate: the press on offer is drawn not ready in this very
-- event, and the repaint the event asks for draws the rest (readiness.hold).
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

-- How soon the check looks again while the pointer is on Cancel next.
check.POINTER_LOOK = 0.5

--- The auction key met Cancel next while it waits: the player wants it, so the check gives way
--- for as long as after a cancel and the key's next press finds it ready.
function BBB:CancelScanDeadPress()
    if not check.on() or not visitOpen or not check.seen() or armableRow() == nil then return false end
    check.askedAt = frameNow()
    return true
end

--- Why this surface holds the next search of the player's own check, and in how many seconds to
--- look again (AHCancel.lua standAside): a section out of view waits to be shown again; with a listing
--- ready to cancel it leaves the game's one message at a time to the player, while the pointer
--- is on Cancel next and for some seconds after each cancel, after a key's press on it while it
--- waits and once an auction clicked on My auctions is read; and once a check when the last one
--- the held prices call undercut is read (with none held, the first one found) and the press can
--- be ready, so a player who only looks sees it light where a lookup greys it (readiness.shuts).
--- Nil where nothing holds it.
function BBB:CancelScanHoldsCheck()
    local seen = false
    -- Over the lane's queue as it stands now: what the last answer found counts already.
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

-- Why Cancel next stands greyed with nothing to cancel, by the section's state: a reason key and
-- its words, said on its hover.
check.WHY = {
    no_listings = { "AUC_CANCEL_TITLE_NO_LISTINGS", "Nothing listed" },
    wrong_scope = { "AUC_CANCEL_TITLE_WRONG_SCOPE", "Not for this character" },
    reading = { "AUC_CANCEL_READING", "reading your auctions." },
    checking = { "AUC_CANCEL_SCANNING", "checking the market." },
    unchecked = { "AUC_CANCEL_TITLE_UNSCANNED", "Not checked yet" },
    none = { "AUC_CANCEL_HEAD_NONE", "Nothing to cancel" },
}
-- The states in which nothing was checked and no check is under way: the scan press leads.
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

-- Whether the bar leaves a wait to the head and the list, which name the player's own check: its
-- line comes only over a read of the list that takes long (and over the game's own throttling).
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

-- The times left and the ages are worded by the minute: one repaint-only timer while rows show.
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

-- Whether `at` is less than the kit's settle time ago: a click then was on its way to what
-- stood there before.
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
        -- The ONE fallback the ladder can land on, declared at build (a refused cancel
        -- degrades to guided manual, and a button without this block would not build).
        -- Deliberately NO `secure` block: the only forward this family could name clicks
        -- Blizzard's own cancel button, which acts on the owner-list SELECTION this addon
        -- never writes, bypassing `AHCancelConfirm`. The catalog's generic instruction,
        -- since `UI.GuidedText` owns the shipped instruction keys; on Retail and WoW Forever
        -- Enable Cancel next, while it stands offered, is the move named instead.
        guided = { instructionId = "GENERIC",
            tryInstruction = BBB.FIRST_OPEN == true and TEXT.guidedTry or nil },
        tryRefused = TRY_REFUSED,
        tryTip = BBB.FIRST_OPEN == true and TRY_TIP or nil,
        failureSentence = failureWords,
        -- The dwell is drawn on the press that cancels; a stop's own click takes numbers and
        -- is not held (UI/Confirm.lua enterReview).
        drawSettle = function()
            return readiness.on() and call(press, "Phase") == "armed"
        end,
        freshnessMax = readiness.window,
        figuresOf = readiness.figuresOf,
        -- A stop's next click takes the new numbers (takeNewNumbers) rather than
        -- re-running the cancel against the numbers the stop just refused.
        onReview = function(ctx, diff)
            local shown = type(ctx) == "table" and ctx or {}
            return takeNewNumbers(tonumber(shown.index), diff, shown.auctionId)
        end,
        -- `attempted` opens the watch the paint settles from; every ENDING is kept on the
        -- bar until the player moves on; a review is a stop, and ends the last "Done".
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
            -- A stop is the player's next step: the last "Done" gives way to it, and any
            -- other listing armed once it comes down stands on screen before it acts.
            if result == "blocked" then
                lastEnding = nil
                afterStop = { press = press,
                    from = type(ctx) == "table" and ctx.index or nil }
                -- The detail is repainted for the stop: it prices the listing the stop
                -- shows (paintView).
                scheduleRefresh()
                return
            end
            -- A MARKET READING TOO OLD TO CANCEL ON IS A STOP, NOT AN ENDING (AHCancel.lua
            -- AHCancelConfirm check 3b): nothing was called. The press stands down, the
            -- listing's market is read again, and the press comes back over the verdict
            -- that reading reaches, standing on screen before it acts (settleFor).
            if result == "failed" and code == "price_stale" then
                local shown = type(ctx) == "table" and ctx or {}
                rereads.ask(press, currentTaskUid(), shown.index, shown.auctionId)
                if cancelWatch ~= nil and cancelWatch.press == press then cancelWatch = nil end
                call(press, "Disarm")
                scheduleRefresh()
                return
            end
            local index = type(ctx) == "table" and ctx.index or nil
            -- Whether the game was handed the cancel that failed, as the bar just drew it:
            -- the ending keeps that register when the paint says it again (endingState).
            local drawn = result == "failed" and call(bar, "Model") or nil
            lastEnding = { press = press, result = result, code = code, index = index,
                handed = type(drawn) == "table" and drawn.failed == true or nil }
            -- AN UNKNOWN HOLDS ITS LISTING, NOT THE SWEEP. The kit latches the task, and
            -- every row of a sweep is one task, so one unanswered cancel greyed Cancel
            -- next on every other listing. The listing itself left the queue at the press
            -- (AHCancel.lua AHCancelConfirm) and no press can reach it until a read finds
            -- it listed again, so the latch is let go and the bar names the way to that
            -- read.
            if result == "unknown" then
                local uid = type(ctx) == "table" and ctx.taskUid or nil
                if uid ~= nil and type(UI.ClearUnknownLatch) == "function" then
                    pcall(UI.ClearUnknownLatch, uid)
                end
                bar:SetState(endingState(lastEnding))
            end
            -- A cancel that ended with its listing off the queue (confirmed, unknown)
            -- hands the press on to the next proposal as the lane settles, possibly
            -- inside a double-click: the next listing waits out the same dwell; the one
            -- the press ended on is not a hand-on.
            if result == "confirmed" or result == "unknown" or result == "failed" then
                afterStop = { press = press, keepFrom = true, from = index }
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
        -- CLICK (`AHCancelIdentity`): by auction id on the modern house, by index and
        -- identity tuple on the legacy one, never by the age of the last read. A listing
        -- that moved stops the press with what moved. The auction this bar shows goes with the
        -- click by its own number (`ctx.auctionId`), and nothing acts on any other.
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
        -- A stale press's click asks the client for the list again, and the answer's
        -- own event re-arms the press on the new read. A market reading past the
        -- cancel's own window is asked for in the same click, so the press comes back
        -- over both, standing on screen before it acts.
        onRefresh = function(ctx)
            ask("AHOwnedRead", { force = true })
            local uid, shown = currentTaskUid(), type(ctx) == "table" and ctx or {}
            if ask("AHCancelReadingAged", uid, shown.index) == true then
                rereads.ask(press, uid, shown.index, shown.auctionId)
            end
            -- The press answers what a refused Rescan left on the bar.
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
            -- The repaint waits a frame: it runs after the widget has entered its
            -- pending window, so it can never re-arm the press this click made.
            scheduleRefresh()
            if ok == true then return true end
            local diff = type(detail) == "table" and detail.diff or nil
            if reason == "revalidation_diff" and type(diff) == "table"
                and diff.field == "cancelCost" and diff.now == nil then
                -- The lane asked for the bid. Keep this press for the answer's repaint.
                if cancelWatch ~= nil and cancelWatch.press == press then cancelWatch = nil end
                return false, reason, nil, true
            end
            return false, (type(reason) == "string" and reason) or "client_error"
        end,
    })
    bar.cancel = press
    -- The separate window's column has no room for what a cancel loses: Cancel next says it there.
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

-- Why the last press started nothing, in the words of the lane, the coordinator and the
-- choke (the order `/bbb cancelscan` reads them), then the arm registry's for the choke's
-- arm-time words (`no_clock`), or nil. A NEUTRAL HOUSE FIRST, in Bridge's own sentence;
-- the arm registry's catch-all ("press the button again") is never taken as an answer.
local REFUSAL_RESOLVERS = { "AHCancelRefusalText", "AHReadyText", "ActionReasonText",
    "ActionArmRefusalText" }

-- Would the scan press be refused at THIS house? Only where the task it would start is a
-- plan task the neutral house refuses: the press starts the lane's own task there wherever
-- that task exists (startTaskUid).
local function refusedAtThisHouse(lane)
    if lane.running == true then return false end
    return neutralRefused(startTaskUid())
end

local function startRefusalText()
    local lane = laneState()
    local word = lane.startRefusal or lane.reason
    if lane.startRefused ~= true or type(word) ~= "string" then
        -- At a house that refuses every press, said BEFORE the press (which stands greyed
        -- under the same words).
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

-- Why the re-read a stale cancel stop asked for did not go out or read nothing, in its
-- home's words: the re-read's own, the lane's, the coordinator's, else the write half's.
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

-- Is the press's refusal THIS house being a neutral one (said before or after a press)?
local function refusedNeutral()
    local lane = laneState()
    local word = lane.startRefusal or lane.reason
    if lane.startRefused == true and word == "neutral_house" then return true end
    return lane.startRefused ~= true and refusedAtThisHouse(lane)
end

-- Did the last sweep give its search way (a purchase, a post, the player's own search)
-- before it checked anything? Then the section says so, rather than reading as a press
-- never made.
local function yieldedUnread()
    local lane = laneState()
    return queuedCount(lane) == 0 and ask("AHSearchPreempted", lane.reason) == true
end

-- The sentence the action bar says for a state, resolved when the bar draws it.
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

-- THE STATE VIEW, one model per state that shows no rows: what this is, why, and what to
-- do next. The sweep's own waits take the `working` view with a bar that counts where the
-- sweep knows its total, moved only on the lane's events. Built once: every resolver reads
-- the lane when drawn.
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
    -- sweep's bar alone.
    working = { "working", {
        titleResolver = TEXT.checkingTitle,
        progress = {},
    } },
    -- The player's own auctions being read before any press, under the title every read
    -- carries (the bar says what is read); a press HELD for the list keeps the check's
    -- title (`paintState`).
    read = { "working", {
        titleResolver = TEXT.readingTitle,
        progress = {},
    } },
    -- A press that started nothing says why, and then no "press Scan my auctions":
    -- the refusal's own words say what to do (wait, or nothing at a neutral house).
    unscanned = { "empty", {
        -- A house that refuses the task outright is not a check still to come.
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

-- THE AUCTION HOUSE'S PANE (UI/AHPane.lua): the head names a state with no rows as it
-- names the count, its title drawn there and not over the state's view, so the list's
-- well stands where it stands under a count; and the bar keeps the foot over a state the
-- scan cannot run in.
local paneMount = { models = {} }

function paneMount.on(view)
    return call(view.host, "Mode") == "pane"
end

-- A state's model with its title left to the head: one copy per state, sharing the
-- original's progress, which the paint moves.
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

-- The scan press greyed over a state it cannot run in, under that state's own title, and
-- handed back to whatever greys it otherwise once the state moves on.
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

-- Hand the list the state that shows no rows, drawn in its own view inside its card
-- (UI.List SetState), or hand the list's own states back. A state laid over the list's
-- body stood under or across the empty card the list drew round its own blank view.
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
            -- Cleared, not merely hidden (rule 4): a hidden view keeps its last words.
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
        -- No count until the first listing is checked: the view turns its wait mark
        -- rather than an empty track (the head already says "0 of N").
        local total = tonumber(lane.total) or 0
        local done = tonumber(lane.scanned) or 0
        local counted = total > 0 and done > 0
        model.progress.done = counted and done or nil
        model.progress.total = counted and total or nil
    end
    view.stateShown = state
    -- In the pane the head says the title; the read before any press says it nowhere,
    -- since the bar's line already names the read. On Retail and WoW Forever the head says
    -- "Not checked yet" over it, as once the list lands, where only a press starts the check
    -- (a website task, or after Stop).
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

-- The rows with this verdict the player has not left alone, or by default the rows the
-- head counts to cancel: the head's counts.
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

    -- THE HEAD, the kit's section header band: where the host names the section its title
    -- is the scan's result ("3 to cancel"); in the window, the section's name with the
    -- result in its meta. The counts move under the title where they do not fit
    -- (`paintHead`). The row is HELD while the head has no words (`keepRow`), so the list
    -- does not jump as the first count arrives.
    local head = UI.SectionHeader(stackHost, { keepRow = true })
    view.head = head
    if head ~= nil then
        view.headTitleFn = function() return view.headText.title or "" end
        view.headMetaFn = function() return view.headText.meta or "" end
        -- The counts' hover, over the line that carries them: what "searches left"
        -- counts. A frame of its own, since a text region takes no pointer.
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
    pane.countsHover = view.metaHover

    -- An EMPTY model is the stated choice the list's contract asks for: the section's
    -- own states stand in for the rows in the list's own view, inside its card
    -- (`paintState`, UI.List SetState), with their titles, reasons, next steps and the
    -- sweep's working bar.
    pane.list = UI.List(pane, {
        height = UI.CANCEL_SCAN_LIST_HEIGHT,
        emptyState = {},
        -- A section state is the pane: it stands centred in the well, not at its top.
        stateFill = true,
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
    -- THE STACK'S FILL: the pane takes the height the head and the foot leave.
    function pane:SetListSize(width, height)
        local h = tonumber(height)
        if h ~= nil then call(self, "SetHeight", h) end
        if self.list ~= nil and h ~= nil then
            call(self.list, "SetListSize", width, h)
        end
    end

    -- THE ARMED LISTING'S DETAIL, on the list's grid (inset by the list's gutter):
    --   row 1  the armed listing: its item and its count, labelled;
    --   row 2  the player's own price and the market's lowest, labelled, and the lowest's
    --          age beside it;
    --   row 3  what cancelling costs, labelled, where it does not fit at the end of row 2.
    local row = UI.CANCEL_SCAN_DETAIL_HEIGHT
    -- The rows stand on a card reaching a pad past them over and under (applyCardPad),
    -- built first so it draws under them.
    view.detailCard = UI.Frame(stackHost, { material = "card" })
    call(view.detailCard, "Hide")
    local detail = UI.Frame(stackHost, { height = 2 * row })
    view.detail = detail
    pane.detail = detail
    -- Siblings of one level draw in no promised order: the card stands a level under.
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
        -- The armed listing heads its rows as Shopping's detail heads its item: the
        -- row's whole height of icon and the name at the nested-head step.
        detail.item = UI.ItemCell(detail, {
            size = row, font = "head",
            point = {
                { "LEFT", detail, "TOPLEFT", gutter, -row / 2 },
                { "RIGHT", detail.qtyLabel or detail, detail.qtyLabel and "LEFT" or "TOPRIGHT",
                    -themeSpace("md", 8), 0 },
            },
        })
        -- The two figures are sized to their own text: a line, not a table, and a cell
        -- reserving the widest money string would push the second off the dock.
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

    -- The action bar. A stop's ONE review press is the primary itself ("Check the new
    -- numbers", takeNewNumbers) and its ONE skip the bar's Skip, so the difference panel
    -- offers no press (no `onSkip`) and a stop moving no field draws no empty panel.
    local bar = UI.ActionBar(stackHost, {
        family = "cancel",
        -- Enable Cancel next stands where Cancel next stands once it is enabled (tryInSlot;
        -- the mount's layout takes this back in the separate window's column).
        tryAtPrimary = BBB.FIRST_OPEN == true,
        -- Not over a guided row: no Cancel next comes back after the fight there, so the
        -- kit's own line stands.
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
        -- Two plain `UI.Button`s: a rescan is search and ranking, a skip records that the
        -- player left a listing alone; neither is consequential, so neither is a
        -- confirmation shape. The scan press is as wide as the widest of its three words
        -- (paintScanPress); Skip as wide as its own.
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
        -- The player's pause over the market sweep's hold (paintView), left of the scan
        -- press, which it never stands under.
        if type(UI.SweepHold) == "table" then
            bar.pause = UI.SweepHold.press(slots.tertiary or bar,
                function() return not settling(view) end, scheduleRefresh)
        end
        -- The guided row's re-read of an aged market (rereads.guidedCheck), in the slot
        -- Cancel next takes: a search on the player's press, so a plain button.
        bar.check = UI.Button(slots.primary or bar, {
            kind = "primary", width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
            key = "AUC_CANCEL_CHECK_PRICE", fallback = "Check the price",
            onClick = function() rereads.check() end,
        })
        call(bar.check, "Refresh")
        call(bar.check, "Hide")
        mountCancelConfirm(view)
        -- The bar keeps the stack's foot and hugs what it shows; the list above takes
        -- what it gives back, in the stack's own reflow.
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

    -- A mount hidden while the data moved repaints the moment it shows (D11), and
    -- one that hides lets go of the task its armed press was holding.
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
            -- A hold the tab saw begin is not the one it may meet when it shows again.
            view.gateSince = nil
        end)
    end
    views[#views + 1] = view
    if syncDataEvents ~= nil then syncDataEvents() end
    return view
end

-- ── The paint ───────────────────────────────────────────────────────────────

local viewIsVisible = Surface.viewIsVisible

-- The width the stack lays its children out at, or nil before the client laid it out.
local function innerWidth(view)
    local stack = view.stack
    local w = type(stack) == "table" and tonumber(stack:Width()) or nil
    if w == nil or w <= 0 then return nil end
    return w
end

-- The money form the pane's list draws, else its bar's, once either has a width to have
-- decided it at; nil while neither can say.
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

-- The head: title and meta side by side, or the meta under the title where both do not fit
-- (as Auctioning.lua's `fitQueueHead`). The head's type step by mount: in the window it
-- names the SECTION at the title step; in a dock or the legacy sub-tab the host's tab names
-- the section and the head's count is a heading at the head step.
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
    -- A heading under the host's tab wears the heading register; the window's page
    -- title keeps the title's own ink.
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
        -- Whole units and one to spare, measured in the step it is drawn in.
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
    -- The counts' hover follows them, while they say how many searches are left.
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

-- How far the detail's card reaches past its rows over and under them: the theme's md
-- step (the rows already stand the list's gutter in from its sides), and no card in the
-- legacy auction frame's fixed well, whose height holds no pad.
local function cardPad(mode)
    if mode == "wide" then return 0 end
    return themeSpace("md", 8)
end

-- The card follows the detail on screen, and the gaps over and under the detail grow by
-- its pad so the card keeps the list's and the bar's distance. Latched.
local function applyCardPad(view)
    local card, detail = view.detailCard, view.detail
    if card == nil or type(detail) ~= "table" then return false end
    local pad = cardPad(view.mode)
    local shown = pad > 0 and call(detail, "IsShown") == true
    if call(card, "IsShown") ~= shown then call(card, shown and "Show" or "Hide") end
    -- A hidden detail takes no room, and the bar keeps its own gap under the list.
    if type(view.barSpec) == "table" then
        view.barSpec.gap = themeSpace("sm", 4) + (shown and pad or 0)
    end
    if view.cardPad == pad then return false end
    view.cardPad = pad
    call(card, "ClearAllPoints")
    call(card, "SetPoint", "TOPLEFT", detail, "TOPLEFT", 0, pad)
    call(card, "SetPoint", "BOTTOMRIGHT", detail, "BOTTOMRIGHT", 0, -pad)
    -- With no card (the legacy well) the detail keeps the bar's gap: the rest is the list's,
    -- which draws only whole rows.
    if type(view.detailSpec) == "table" then
        view.detailSpec.gap = (pad > 0 and themeSpace("md", 8) or themeSpace("sm", 4)) + pad
    end
    return true
end

-- Where the cost goes: at the end of the price row, right-aligned, when the row fits,
-- else a row of its own under it. The lowest's AGE stays readable: where it does not fit
-- after the two prices it leads the row under them (`ageDown`), the cost following it.
-- The figure and its label are never the part cut. A note that does not fit after them
-- (`noteDown`, a longer translation) takes the row under them, whole, rather than being
-- cut beside the fee. Re-anchored only when the place moved.
-- `bare`: words with no label before them.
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

-- The armed listing's own row: its item and its count, in the words the list's own
-- Qty column uses. Cleared rather than hidden alone, like every other region here,
-- so a walk of the tree never reads a listing the bar is not armed for.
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
    -- One pane spells money one way: the detail's figures take the form the rows over
    -- them draw (the list's, else the bar's), and before either has laid out the form the
    -- list's own rule gives its columns at the pane's width.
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
    -- The armed row's market lowest, with its age: section 4.2's cancel exception, on
    -- the rows the lane licenses (AHCancel.lua rebuildQueue, the focus the surface
    -- tells it in `BBB:CancelScanRefresh`).
    setResolver(detail.lowestLabel, COLUMN_TEXT.lowest)
    if type(detail.lowest) == "table" and type(detail.lowest.SetCopper) == "function" then
        paintLowest(detail.lowest, model)
    end
    local seconds = BBB:CancelScanLowestAge(model.index)
    -- The age, then what a reading held past a bait skipped.
    local function ageLine()
        if seconds == nil then return "" end
        local passed = TEXT.passed(model)
        if passed == nil then return lowestAgeText(seconds) end
        return metaText(lowestAgeText(seconds), passed)
    end
    local ageText = ageLine()
    setResolver(detail.age, ageLine)
    -- The price row, measured: the two prices, then the age where it fits after them.
    local sm, md = themeSpace("sm", 4), themeSpace("md", 8)
    local ageWidth = textWidthIn("small", ageText)
    local prices = UI.TextWidth(detail.yourPriceLabel, 0) + sm
        + UI.TextWidth(detail.yourPrice, 0) + md + UI.TextWidth(detail.lowestLabel, 0) + sm
        + UI.TextWidth(detail.lowest, 0)
    local width = innerWidth(view)
    local room = width ~= nil and (width - 2 * (tonumber(UI.LIST_LEFT_GUTTER) or 8)) or 0
    local ageDown = room > 0 and ageWidth > 0 and (prices + md + ageWidth) > room

    -- What cancelling COSTS, in the client's own terms: a bid-backed fee (a figure), the
    -- deposit on a legacy house (words: the deposit paid is not readable back), both
    -- for a legacy listing with a bid, nothing where the client will not say.
    local kind = type(notice) == "table" and notice.kind or "none"
    -- The deposit every cancel loses on Retail and WoW Forever, in words of their own at the free
    -- end of the price row. The separate window's column has none, so the press says it there.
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
    -- On the legacy house the words ARE the cost ("your deposit"), so they take a
    -- figure's register and "Cancel fee" reads as their label; beside a figure they
    -- stay a note. In one register the label and its value ran together as one phrase.
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.color) == "function" then
        local r, g, b, a = theme.color((hasFigure or bare) and "text.mid" or "text.hi")
        if r ~= nil then call(detail.costNote.text, "SetTextColor", r, g, b, a) end
    end
    -- The whole price row, measured: the cost shares it only where every part fits.
    local need = prices + md + ageWidth + md
        + UI.TextWidth(detail.costLabel, 0) + sm
        + (hasFigure and (UI.TextWidth(detail.cost, 0) + md) or 0)
        + textWidthIn("small", note())
    local onRow2 = (not ageDown) and room > 0 and need <= room
    -- Off row 2, the cost's own row: the note goes under it where it would be cut. The
    -- age leading it takes the width it is laid at (below), and the sum is held in whole
    -- units and one to spare: a note measured to fit by half a unit was cut by it.
    local lower = math.ceil((ageDown and (math.ceil(ageWidth) + 1 + md) or 0)
        + UI.TextWidth(detail.costLabel, 0) + sm
        + (hasFigure and (UI.TextWidth(detail.cost, 0) + md) or 0)
        + textWidthIn("small", note())) + 1
    local noteDown = (not onRow2) and room > 0 and lower > room
    -- Words that open a row of their own open it as a sentence does.
    if bare and not onRow2 and (noteDown or not ageDown) then
        local words = note
        note = function() return onCapital(words()) end
        setResolver(detail.costNote, note)
    end
    placeCost(view, onRow2 and "row2" or "row3", hasFigure, ageDown, noteDown, bare)
    -- At the row's end the note is anchored on its right alone, so it takes its own
    -- width; on a row of its own it runs to the detail's edge and cuts there. An age
    -- that leads the lower row is anchored on its left alone, at its own width.
    if onRow2 then
        call(detail.costNote, "SetWidth", math.ceil(textWidthIn("small", note())) + 1)
    end
    if ageDown then call(detail.age, "SetWidth", math.ceil(ageWidth) + 1) end
    view.detailRows = onRow2 and 2 or (noteDown and 4 or 3)
end

-- THE BAR NAMES THE LISTING ONLY WHERE ITS ROW 1 WOULD OTHERWISE STAND EMPTY: the detail
-- names the armed listing in every mount, but where the bar answers that its try press
-- went down to row 2 (`TryPressRow`), the listing's item and count fill row 1. The bar is
-- asked without a context each paint, so the line steps aside by itself. Item and count
-- only, never a figure. Answers whether the line came or went.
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

-- The scan press carries THREE captions for three offers: a sweep nobody ran, one in
-- flight to stop, one finished to run again. A press HELD for the owned list keeps its
-- word (a second press asks for the list again; a double-click must not stop the scan it
-- started). `Rescan` is the shared catalog's word. As wide as the widest of the three.
local function paintScanPress(bar, lane, rows)
    local press = bar.rescan
    if type(press) ~= "table" or type(press.SetKey) ~= "function" then return false end
    -- On Retail and WoW Forever the check waits for the list under Stop too: it started itself.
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
        -- The bar keeps the width it read when the press was mounted.
        if bar:Secondary() == press then bar:SetSecondary(press, { mayDrop = check.on() }) end
    end
    return true
end

-- Grey the scan press through a fight under the fight's own reason, and hand it back
-- (to the house's refusal where one stands) when the fight ends. Latched.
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

-- Grey the scan press at a house that refuses its sweep, under the choke's own key
-- (WorkflowPlan.lua `WorkflowNeutralHouseText`), and offer it again when the house no
-- longer does. Latched.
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
    local fee = BBB.FIRST_OPEN == true and tonumber(ending.fee) or nil
    local feeCoins = fee ~= nil and fee > 0 and coinsText(fee) or nil
    if feeCoins ~= nil then return TEXT.doneFee(name, math.floor(count), feeCoins) end
    return TEXT.doneNamed(name, math.floor(count))
end

-- Remember what a confirmed cancel took off the list and the fee the lane booked for it,
-- for `doneText`.
local function noteDone(press, outcome)
    lastEnding = { press = press, result = "confirmed",
        itemId = type(outcome) == "table" and outcome.itemId or nil,
        count = type(outcome) == "table" and outcome.count or nil,
        fee = type(outcome) == "table" and outcome.cancelCostCopper or nil }
end

endingState = function(ending)
    local result = type(ending) == "table" and ending.result or nil
    if result == "confirmed" then return "done", { becauseResolver = doneText } end
    if result == "unknown" then return "unknown", { becauseResolver = TEXT.unknown } end
    local code = ending and ending.code
    return "disarmed", { becauseResolver = function()
        return failureWords(code) or UI.DisarmedText()
    end, failed = ending and ending.handed or nil }
end

-- Whether the press's last ending hands it on to the next proposal: its listing is off
-- the queue, so arming the next one can never re-arm the listing that just ended.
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

-- Settle the press a cancel waits on, from the lane's observation window (its outcome
-- moved since the press): the client naming the auction confirms it; the listing leaving
-- the owned list confirms it for the player (the receipt stays `unknown`); a refusal
-- fails; silence stays unknown.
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
        -- In the lane's word (`item_absent`, `client_refused`), which the bar says in the
        -- lane's own sentence (failureWords).
        call(press, "Settle", "failed", now.blockReason or now.reasonCode or "client_error")
    else
        call(press, "Settle", "unknown", "no_outcome_observed")
    end
    return true
end

-- An unknown the press's own deadline settled while the lane was still observing: a
-- listing gone from the player's list clears the latch and the bar says Done; a refusal
-- clears it too; silence keeps it. An open window is looked at again, a bounded number of
-- times.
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

-- The detail's cost notice where the bar's own line names the fee.
local NO_COST = { kind = "none" }

-- The head's words for this paint: the title (the section's name in the window, the
-- scan's result where the host names the section) and the meta (how far the sweep got,
-- the cancels the player made, what is left of the visit's searches; in the window the
-- result leads it). Counts only, never a figure.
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
    -- The head counts WHILE the sweep runs too, once it knows how many it checks, and
    -- counts the cancels the player made this visit.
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

    -- A search the sweep is waiting on is looked at again once, at the stall bound, so
    -- a search the game never lets through is said (CancelScanState) without a poll.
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

    -- The presses. The scan press is offered wherever a sweep could run, which
    -- includes the states that render no row at all: `empty` and `rescan` are
    -- exactly when a player wants to scan again.
    local hard = state == "ah_closed" or state == "no_listings" or state == "wrong_scope"
        or state == "adapter_disabled" or state == "adapter_unsupported"
        or state == "in_combat"
    -- In the pane the bar keeps the foot wherever the client cancels at all: over a state
    -- the scan cannot run in, its press stands greyed (paneMount.grey, greyInCombat).
    local footed = hard and (state == "no_listings" or state == "wrong_scope"
        or state == "in_combat") and paneMount.on(view)
    local secondary = ((not hard) or footed) and bar.rescan or nil
    if bar:Secondary() ~= secondary then
        bar:SetSecondary(secondary, { mayDrop = check.on() })
    end
    if secondary ~= nil then paintScanPress(bar, lane, provider.rows) end
    -- At a house that refuses the sweep the press greys under the choke's sentence
    -- (`refusedAtThisHouse`), as the state view says (startRefusalText).
    local refusedHere = secondary ~= nil and refusedAtThisHouse(lane)
    if secondary ~= nil then greyAtThisHouse(bar.rescan, refusedHere) end
    -- A fight over the kept list greys the scan press with the fight's reason (a
    -- running sweep's Stop stays offered; the player's own check waits the fight out).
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
    -- A cancel that ENDED WITH ITS LISTING OFF THE QUEUE hands the press on to the next
    -- proposal (AHCancel.lua keeps the rest), so the row the press would arm is another
    -- listing, and the player's next click is what cancels it. A failure that left its
    -- listing up stays on the bar until the player moves on.
    local movedOn = endingHandsOn(press)
    local handOn = phase == "done" and model ~= nil and movedOn
    -- THE LIST IS CLEAR: the last cancel went through and nothing is left to arm, so the
    -- press steps off the bar and the bar says it is done. Its phase is left as it ended. (On
    -- Retail and WoW Forever it stands down in its place instead, below.)
    local cleared = (phase == "done" or (check.on() and phase == "idle")) and model == nil
        and confirmedLast and not reviewing
    -- The primary: the cancel press while there is a listing to arm it for, while it
    -- waits on the game, while it still says how the last cancel ended, and while it
    -- stands on a stop, even one about a listing that has left the queue.
    local primary = nil
    if press ~= nil and not cleared and (model ~= nil or inFlight(press) or phase == "done"
        or (reviewing and not hard)) then
        primary = press
    end
    if checking ~= nil then primary = checking end
    -- CANCEL NEXT'S PLACE IS ITS OWN (Retail and WoW Forever): with nothing to cancel it stands
    -- there greyed and says why on its hover, the scan press always to its left, so a listing
    -- found never lights it where another press stood.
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
    -- THE SCAN PRESS LEADS WHERE IT IS THE NEXT STEP (before the first sweep, over nothing
    -- to cancel, once the list is clear): it takes the primary's kind and steps back when a
    -- cancel press joins (`UI.Button:SetKind`). Never over a sweep in flight, a press held
    -- for this visit's read, or a press greyed at a refusing house.
    -- Over the market sweep's hold the way past is the player's pause, left of the scan
    -- press, which steps back beside it (a press now would meet the same hold).
    local held = not hard and sweepHeld(lane)
    local pause = held and UI.SweepHold.offer(bar.pause) or nil
    if secondary ~= nil and type(bar.rescan.SetKind) == "function" then
        local leads = primary == nil
        if check.on() then leads = model == nil and check.UNCHECKED[state] == true end
        leads = leads and lane.running ~= true and lane.pending ~= true
            and not refusedHere and pause == nil and not footed
        pcall(bar.rescan.SetKind, bar.rescan, leads and "primary" or "secondary")
    end
    -- Skip leaves the armed listing (and a stop's own) alone.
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

    -- The detail, for the armed listing alone; while a stop stands on a listing that
    -- has left the queue, that listing's item and count (never a figure), so the stop
    -- still names what it is about. The detail names the listing in every mount; the
    -- bar's context line only fills a row 1 the bar would leave empty (paintBarContext).
    local notice = nil
    if model ~= nil then
        -- A STOP IS PRICED BY THE LISTING IT SHOWS (the difference's own tuple), not the
        -- sweep's record: a bid that landed on a legacy listing brings a fee the record's
        -- bid does not, and the stop exists so the player reads it before taking it.
        local shown = reviewing and bar.diffPanel ~= nil and bar.diffPanel:Diff() or nil
        shown = type(shown) == "table" and type(shown.listing) == "table" and shown.listing
            or nil
        notice = ask("AHCancelCostNotice", shown or model)
        view.armedListing = { index = model.index, itemId = model.itemId, count = model.count,
            houseSuffix = model.houseSuffix }
    end
    -- The figure this paint puts in front of the player is the most the press may
    -- pay: it rides the press context below, and the lane refuses a cost above it.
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

    -- Arm the press on the mount the player is looking at, against the owned read
    -- this bar is showing (never the arm: the belt bounds the read's age). Never over a
    -- listing whose market is being read again: its verdict is not settled yet.
    local rechecking = model ~= nil and model.rechecking == true
    if rechecking and phase == "armed" then call(press, "Disarm") end
    -- Greyed while its price is read again, on Retail and WoW Forever: a click then does nothing.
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
            -- A press the game's gate holds is drawn not ready before it is armed, so the arm
            -- never offers it for an instant inside the repaint (readiness.hold decides the rest).
            if press == primary and readiness.gateShut()
                and call(press, "Mechanism") == "insecure-call" then
                call(press, "SetNotReady", true)
            end
            pcall(press.SetContext, press, {
                taskUid = currentTaskUid(),
                index = model.index,
                auctionId = model.auctionId,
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
                figures = figures,
                -- The player's own pick of the row acts at once (confirmKit.noteStood).
                picked = (readiness.picked ~= nil and readiness.picked == model.index) or nil,
            })
        end
        local guided = call(press, "Mechanism") == "player-executes"
        if guided then call(press, "Refresh") end
        if guided or readiness.on() then rereads.bookAge(view, model) end
    end

    local readingBid = type(notice) == "table" and notice.kind == "pending" and primary == press
    local gateHeld = readiness.hold(view, press, primary, readingBid)
    -- The gate the player's own check shuts with its lookups is not named as the house's wait,
    -- unless the house holds one past the bound or it is our own market scan that shuts it.
    local ownWait = lane.yields == true and check.busy(lane) and lane.holding ~= "scan"
        and (tonumber(lane.searchWait) or 0) < (tonumber(BBB.AH_CANCEL_SEARCH_STALL) or 10)
    local gateNamed = gateHeld and not ownWait and readiness.named(view)

    -- The state line, for whatever the press is not saying itself. A stale press the gate has
    -- held past the quiet wait has the wait named over it, as an armed one has.
    local speaking = false
    local now = call(press, "Phase")
    -- Where its last click was refused (a price to read again, a Rescan), the bar says why.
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
    -- Over a reading too old to cancel on, a press only asks for a re-read
    -- (AHCancelConfirm check 3b): a refused re-read says why instead. A refused Rescan says
    -- why over any reading, until the next pick or press clears it.
    if warned ~= nil and ((ask("AHCancelReadingAged", currentTaskUid(), model.index) == true
            and rereads.current ~= nil and rereads.current.index == model.index
            and rereads.current.refusal ~= nil)
        or (rescanRefused and startRefusalText() ~= nil)) then
        warned, warnsFee = nil, false
    end
    if not speaking then
        local why = lane.reason
        if WAIT_STATES[state] and not check.quiet(view, state, lane) then
            -- A healthy sweep is SCANNING, under its own title; the wait title is for a
            -- held press and a search past the bound.
            bar:SetState("pending", { becauseResolver = stateResolver(state),
                titleResolver = state == "scanning" and TEXT.scanningTitle or nil })
        elseif gateHeld and readingBid then
            bar:SetState("pending", { becauseResolver = TEXT.reading })
        elseif gateNamed then
            bar:SetState("pending", { titleResolver = held and UI.SweepHold.title or nil,
                becauseResolver = held and sweepLine or readiness.waitText })
        elseif rowBearing and rechecking then
            -- The posting surface's own register for the same stop (UI/Auctioning.lua's
            -- `armed_stale`).
            bar:SetState("stale", { becauseResolver = TEXT.repricing })
        elseif warned ~= nil then
            bar:SetState("disarmed", warned)
            feeOnBar = warnsFee
        elseif rowBearing and model ~= nil and rereads.current ~= nil
            and rereads.current.index == model.index and rereads.current.refusal ~= nil then
            -- The re-read did not go out or read nothing: the press is the player's way to
            -- ask again.
            bar:SetState("disarmed", { becauseResolver = recheckRefusalText })
        elseif rowBearing and rereads.current ~= nil and rereads.current.led ~= nil then
            bar:SetState("disarmed", { titleResolver = TEXT.leftAloneTitle,
                becauseResolver = rereads.ledText, tone = "info" })
        elseif checking ~= nil then
            bar:SetState("stale", { becauseResolver = TEXT.guidedAged })
        elseif rescanRefused and rowBearing and startRefusalText() ~= nil then
            -- A Rescan the lane refused over the rows it already checked: those rows
            -- stay armed, and the bar says why the press did not scan again rather
            -- than looking as if it had never been pressed.
            bar:SetState("disarmed", { titleResolver = TEXT.rescanRefusedTitle,
                becauseResolver = startRefusalText })
        elseif cleared or (primary == press and now == "armed" and movedOn) then
            -- The last cancel ended: the bar keeps saying how, naming the listing it
            -- cancelled (not the one now armed) or that the game never said, until the
            -- player presses again, so neither the hand-on nor a cleared list swallows
            -- the outcome.
            bar:SetState(endingState(lastEnding))
        elseif state == "budget_spent" or state == "rescan" then
            bar:SetState("disarmed", { becauseResolver = stateResolver(state) })
        elseif rowBearing and model == nil and selectedMoved() then
            bar:SetState("disarmed", { becauseResolver = TEXT.moved })
        elseif held and model == nil then
            -- The market sweep holds the searches: under its own title, never the game's
            -- wait, its pause beside the line.
            bar:SetState("pending", { titleResolver = UI.SweepHold.title,
                becauseResolver = sweepLine })
        elseif rowBearing and model == nil and (why == "budget_spent" or why == "throttled") then
            -- The rows a cut-short sweep checked hold nothing to cancel: the bar says
            -- why the rest were not checked.
            bar:SetState("disarmed", { becauseResolver = stateResolver(why) })
        else
            bar:SetState((primary ~= nil and not waits) and "ready" or "idle")
        end
    end
    if now ~= "review" and bar.diffPanel ~= nil and bar.diffPanel:Diff() ~= nil then
        bar:ClearDiff()
    end
    -- A guided bar in a fight says the fight, and its try press steps off: no press of
    -- ours, nor the one that would make one, belongs to a fight.
    if primary == press and call(press, "Mechanism") == "player-executes" then
        if fighting or BBB.ActionKit.inCombat("open") then
            call(press.tryMechanism, "Hide")
            bar:SetState("combat", {})
        else
            call(press.tryMechanism, "Show")
            -- The guided row says its instruction again once the fight is over.
            if call(bar, "State") == "combat" then call(press, "RenderGuided") end
        end
    elseif primary == press and not speaking
        and (fighting or BBB.ActionKit.inCombat("open")) then
        -- The plain press greyed for the fight over the kept list says the fight too,
        -- as Shopping's and Auctioning's bars do.
        bar:SetState("combat", {})
        feeOnBar = false
    end
    -- Check the price stands where it stood through its re-read, greyed while one is out
    -- and through a fight.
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

    -- The head and the detail measure against the width the stack lays them out at, so
    -- they are fitted after a first reflow and the stack re-flows if either moved.
    applyDetailHeight(view)
    applyCardPad(view)
    view.listSpec.min = (view.stack:Height() or 0) > 0
        and (themeRow("header", 22) + 3 * themeRow(nil, 20))
        or UI.CANCEL_SCAN_LIST_HEIGHT
    view.stack:Reflow()
    local moved = paintHead(view, headWords(view, state, lane))
    if model ~= nil and type(notice) == "table" then
        -- A fee the bar's line names is not said again beside the prices; what else the cancel
        -- loses still is.
        local rest = notice.loses == true and { kind = "deposit", deposit = notice.deposit }
            or NO_COST
        paintDetail(view, model, feeOnBar and rest or notice, nil)
        if applyDetailHeight(view) then moved = true end
    end
    if paintBarContext(view, model or gone) then moved = true end
    if moved then view.stack:Reflow() end
    return true
end

-- THE LICENSED LOWEST FOLLOWS THE ARMED LISTING: the lane licenses the market lowest on two
-- rows (AHCancel.lua rebuildQueue), so the surface tells it which listing the press stands
-- on (a stop's own while one stands, else the row it would arm) and which it would hand
-- on to: section 4.2's "the row in flight and the row next to confirm". The lane answers
-- whether the licence moved. Nothing here reads `riskCopper` or reconstructs a lowest.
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

--- Repaint every mounted view. Called by this file's own presses, by the events
--- below (coalesced to one per frame) and by the harness; nothing polls.
function BBB:CancelScanRefresh()
    notePlanSequence()
    -- A section nobody is looking at is marked dirty and left: every page of a search
    -- or a crawl schedules this refresh, and each refill copies the whole queue. Its
    -- OnShow repaints it in full, the licence (tellFocus) included. A visit that ended
    -- still empties the rows a hidden list was handed, so no figure outlives it.
    local shown = false
    for _, view in ipairs(views) do
        if viewIsVisible(view) then shown = true else view.dirty = true end
    end
    if not shown then
        if not visitOpen and #provider.rows > 0 then refill() end
        return #views
    end
    -- The check owed starts, and one that waited goes on, before the paint, which then draws the
    -- press as the search it sends leaves it.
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

-- The mode a measurement is for: the one the dock passes, else the one this mount
-- was last laid out in.
local function modeFor(container, mode)
    if mode == "compact" or mode == "wide" then return mode end
    local view = viewFor(container)
    return view ~= nil and view.mode or nil
end

-- The inset the legacy well's mount takes inside dock.content's card, so head, detail and
-- bar stand a gutter inside the border as the list's columns do. The modern house's pane
-- already stands every surface the dock's own inset inside its well: none is added there.
local function wellInset(mode, view)
    if mode ~= "wide" or (view ~= nil and call(view.host, "Mode") == "pane") then return 0 end
    return themeSpace("md", 8)
end

-- What the compact stack needs, measured as `buildView` stacks it: the head, the list's
-- header and three rows, the detail at its three rows, and the action bar at the larger of
-- its measure now and its two rows with a difference and a wrapping sentence.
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
    -- The bar at its most, two press rows over a one-field difference and a sentence
    -- that wraps: it grows in place (UI.ActionBar), and the dock does not refit for that.
    local barHeight = UI.ActionBarMostHeight(UI.CANCEL_SCAN_COMPACT_WIDTH, 2, 1, false)
    local bar = view ~= nil and view.bar or nil
    if type(bar) == "table" and type(bar.Height) == "function" then
        local ok, h = pcall(bar.Height, bar)
        if ok and type(h) == "number" and h > barHeight then barHeight = h end
    end
    -- Three detail rows, or four where the cost's note took a row of its own, and the
    -- card's pad over and under them.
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
    -- The dock's say on the shape: after the build and on every refit. The head's
    -- title, the state view's placement and the well's inset follow the mode, so the
    -- mount is painted again for it.
    layout = function(container, mode)
        local view = viewFor(container)
        if view == nil then return false end
        if mode ~= "compact" and mode ~= "wide" then mode = nil end
        view.mode = mode
        call(view.bar, "SetTryAtPrimary", tryInSlot(view))
        if view.slotTry ~= tryInSlot(view) then fitPrimarySlot(view) end
        applyHeadFont(view)
        -- The legacy well's height is fixed: its bar stands at its least there, closed
        -- up, since every unit it gives back is a row of the list's.
        call(view.bar, "SetFixed", mode == "wide")
        call(view.bar, "SetSnug", mode == "wide")
        local inset = wellInset(mode, view)
        if view.stack ~= nil and view.inset ~= inset then
            view.inset = inset
            call(view.stack, "ClearAllPoints")
            call(view.stack, "SetPoint", "TOPLEFT", container, "TOPLEFT", inset, -inset)
            call(view.stack, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", -inset, inset)
        end
        -- A bar folded to nothing keeps the place its stack first gave it, which a stack
        -- moved or resized since no longer holds: it is stood in the stack again.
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
-- OUR OWN FRAME, never the AceEvent registry (a bare AUCTION_HOUSE_CLOSED there would take
-- the event from the fan-out the scanner's close rides), each registration its own
-- pcall. The search-result events because the sweep resolves on them, AUCTION_CANCELED
-- and PLAYER_MONEY because the observation window closes on them (a cancel's fee can show
-- in the purse after its listing has left); every one repaints on the NEXT frame. Two
-- sets, as UI/Auctioning.lua: the visit's edges from load, the rest only while a visit is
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
    -- On Retail and WoW Forever Cancel next follows the game's gate: every message shutting
    -- it and the reopen (readiness.hold).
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
            -- The lane may hear this event after this frame: the check then starts on the next one.
            check.fresh = check.on() and ask("AHVisitOpen") ~= true
            syncDataEvents()
            pcall(BBB.CancelScanRefresh, BBB)
            if check.fresh then scheduleRefresh() end
            return
        elseif event == "AUCTION_HOUSE_CLOSED" then
            -- The visit ended, so every verdict describes a market nobody is
            -- looking at any more. The lane drops its own queue (told here as well:
            -- where it reads the visit through the scanner it hears no close, and the
            -- next visit's repaint may run before its own start); the surface drops
            -- its selection and the visit's skips, and repaints NOW so no figure
            -- outlives the visit.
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
            -- The game's refusal of Cancel next was this visit's: the next one offers the
            -- try press again.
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
                -- An auction was judged anew: the bar stands on what holds now before a click can land.
                pcall(BBB.CancelScanRefresh, BBB)
                return
            end
            if not displayedItems[id] then return end
        elseif event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
            -- The fight's own edge, ahead of the lockdown: the guided bar says it.
            fighting = event == "PLAYER_REGEN_DISABLED"
            if not visitOpen then return end
            -- At the fight's end the kit offers Cancel next again in this same event: the bar
            -- names what it stands on before a click can land.
            if not fighting then
                pcall(BBB.CancelScanRefresh, BBB)
                return
            end
        elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
            -- Drawn not ready in this very event, so no click lands on it before the repaint.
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

-- A verdict reached under another bait setting is read again by the guided row
-- (AHCancelReadingAged): the surface repaints when the setting moves.
if type(BBB.OnPreferenceChanged) == "function" then
    pcall(BBB.OnPreferenceChanged, BBB, function(id)
        if id == nil or id == "sell.bait" or id == "sell.bait.percent" then scheduleRefresh() end
    end)
end
