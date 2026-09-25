-- UI/ViewDashboard.lua — the shell's Dashboard section. This file is the RENDERER
-- half (ES-LED-24): the recycled column pool that draws THIS CHARACTER's gold
-- balance over time and the thirty-day net trend beside it. The eight blocks that
-- surround them — own auctions, recent rows, pending tasks, sync and consent, last
-- scan — are ES-LED-25's and land in this file behind this half.
--
-- WHAT IT RENDERS, AND WHY THAT IS NOT A PRICE SURFACE. Every figure here is a
-- balance the PLAYER's own client observed on the player's own characters, or the
-- net of the player's own transactions. CONTEXT invariant 4 states it plainly —
-- "the player's OWN money/transactions (ledger, gold graph, dashboard) are not
-- market data and may render freely" — and the enforcing test is assertion class
-- N-own: a planted market value under an open delivery window renders nowhere in
-- this tree, and none of the addon's public price accessors is so much as called
-- while the section paints. This file therefore names no part of the price index
-- and reads no price source.
--
-- IT IS THIS CHARACTER'S GOLD AND IT SAYS SO. The series lives in
-- `BootyBayBrokerCharDB`, a per-character SavedVariables FILE, so what this section
-- can see is one character plus whatever a character rotation left behind — never
-- the account. The heading says that in a sentence rather than leaving the player to
-- infer it from a total that looks too small, and the account-wide, cross-version
-- view is the site's.
--
-- SIX PROPERTIES DECIDE EVERY SHAPE BELOW.
--
--   1. A RECYCLED TEXTURE COLUMN POOL, BOUNDED PER SERIES. Spec 06 §9.7 names the
--      alternatives it rejects and why: `CreateLine` alone (its presence per flavour
--      is [H], and an unfilled line reads poorly at ninety points in a 120-pixel
--      plot), rotated texture segments (per-segment trigonometry and `SetTexCoord`
--      juggling every redraw), and a pre-rendered atlas (cannot represent data). The
--      gold plot's pool is the widest range it draws — a week of hours, 168 — so one
--      pool covers all four ranges and never grows; the net trend's stays at ninety.
--
--   2. THE POOL IS BUILT ONCE AND NEVER AGAIN. Every widget this renderer will ever
--      own is created while the section is built; a redraw only moves, sizes, fades
--      and shows what is already there. The harness assertion is deterministic
--      rather than timing-based — ZERO `CreateTexture`/`CreateFontString`/
--      `CreateFrame` calls across a hundred redraws — because a Lua harness cannot
--      honestly measure the client's own 2 ms turn budget.
--
--   3. NOTHING TICKS UNLESS THE CURSOR IS OVER THE PLOT. `OnUpdate` is installed by
--      `OnEnter` and removed by `OnLeave`, and by nothing else: that is
--      `AuctionTab.lua`'s "no idle timers" property applied to a chart. The four
--      redraw triggers are the view being shown, a range chip, a debounced series
--      notification and a debounced resize — every one of them an event or a player
--      action, never a poll.
--
--   4. A GAP IS NOT A ZERO. `-1` is the store's not-observed sentinel and copper is
--      non-negative, so the column HIDES: an hour nobody played must not draw a
--      balance of nothing. A CARRIED bucket — one whose total leans on a reading
--      carried forward from an earlier bucket, which is how a roll-up survives an
--      alt going quiet — draws at half alpha, and the rider line states the rule in
--      words rather than leaving the faintness to be guessed at.
--
--   5. EVERY CLIENT CALL IS FEATURE-DETECTED AND PCALL'D, and the three this
--      renderer would like are all optional. `Frame:CreateLine` is [H] per flavour,
--      so the line overlay is drawn when it exists and nothing depends on it;
--      `SetColorTexture` has an older sibling (`SetTexture` + `SetVertexColor`) and
--      the choice is made ONCE at construction; `GetCursorPosition` absent means the
--      hover arms no tick at all, because there is nothing for a tick to read.
--
--   6. THE SECOND SERIES IS FED THROUGH A PUBLISHED SEAM. `BBB:SetDashboardSeries`
--      is how the blocks half (ES-LED-25) will hand this renderer the daily net it
--      computes from the local ledger. Until then the net plot says the class is not
--      recorded yet — never a flat zero, which would claim the client looked.
--
-- Handles are kept on the CONTAINER and on the graph frames (non-underscore keys),
-- which is what makes this tree visible to the derived frame walk every price fence
-- in this program runs: a region reachable only through a closure would be invisible
-- to the fence that exists to read it.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION at load and resolved to a string at CALL time: every
-- `UI/*.lua` file loads before `Locales\enUS.lua` in every TOC, so a label
-- captured here would be nil for the whole session.
local label = BBB.LocaleLabel

local SECTION_ID = "dashboard"

-- ── The pool's dimensions ───────────────────────────────────────────────────
--
-- File-local for the reason GoldSeries.lua keeps its own caps there: a ceiling
-- published on `BBB` is a ceiling a desktop-written `AppData.lua` could raise, and
-- this one bounds how many widgets a section builds. One pool per plot, each the
-- widest series that plot draws: the gold graph's 7-day range is a week of hours
-- (`BBB:GoldSeriesRanges`, and `test_dashboard_view.lua` holds the two equal), the
-- net trend is thirty days on the ninety-column pool it has always had. A plot's
-- line pool is one shorter than its column pool.
local GOLD_PLOT_COLUMNS = 168
local NET_PLOT_COLUMNS = 90
local PLOT_HEIGHT = 120
local PLOT_WIDTH = 360

-- The hover tick's interval, and the two debounces. 0.05 s is four rendered frames
-- at 60 fps: fast enough that the readout follows the cursor, slow enough that a
-- column derivation is not run on every one.
local HOVER_THROTTLE = 0.05
local SERIES_DEBOUNCE = 1
local RESIZE_DEBOUNCE = 0.1
local SCROLL_WHEEL_ROWS = 3

-- The client's own flat white, for the paint route that has no `SetColorTexture`.
local WHITE_TEXTURE = "Interface\\Buttons\\WHITE8X8"

-- The axis beside each plot: three money rows and the word that carries a sign, and
-- the gutter the plot stands after — the money column, a two-unit gap, the sign
-- word's column and six units clear of the plot.
local AXIS_NAMES = { "Max", "Mid", "Min" }
local AXIS_SIGN_WIDTH = 40

local function axisGutter(pad, axisWidth)
    return pad + axisWidth + 2 + AXIS_SIGN_WIDTH + 6
end

-- Under this many units of well the status column stands UNDER the money column
-- instead of beside it (spec 2026-09-22 section 3.1): at the minimum window's
-- 528-unit well, a 268-unit status column beside the plots left the gold graph a
-- plot too narrow to read.
local ONE_COLUMN_BELOW = 600

-- The money column's regions, top to bottom, by their handle on the canvas —
-- "items" names the top-items block, which lives in the block table.
local LEFT_PANELS = { "scope", "graph", "netGraph", "items" }

-- The store's not-observed sentinel, read from the module that owns it rather than
-- transcribed: a chart that hardcoded it would drift the day the store moved it.
local function gapValue()
    local sentinel = BBB.GOLD_SERIES_GAP
    if type(sentinel) ~= "number" then return -1 end
    return sentinel
end

-- ── The vocabularies, each declared once as a resolver ──────────────────────
--
-- One-line functions rather than values, for the reason every vocabulary in
-- `UI/Widgets.lua` is one: the locale table does not exist when this file loads, and
-- `test_locales`' scanner reads a literal key beside its literal fallback at a
-- resolver call. A key handed to a widget through a `(key, fallback)` opts field is
-- invisible to that scanner and would ship orphaned.

local function goldTitleText()
    return label("UI_DASH_GOLD_TITLE", "Your gold")
end

-- The gold block's scope line, in two versions over one capability. Both say whose
-- balance this is; neither says where an account-wide history lives (owner
-- 2026-09-25). On a client with no character ingest endpoint the second adds the
-- lane fact, as `Collectors.lua`'s no-record ladder states it. The capability
-- predicate folds the GAME VERSION and the REGION into one answer, and on every client a shipped
-- manifest loads the closed shape is the REGION: each of their game versions has a
-- lane in some region (plain Era and Hardcore through `SoD-`), so a Retail client on a
-- realm whose region has no lane, or a plain-Era realm, is closed by the region alone.
-- The third line this block carried, for a game version with no lane on any realm,
-- answered only a 3.x or 4.x build and went with those retired manifests (Wrath's on
-- 2026-09-24, owner: China only, not supported). `Collectors.lua`'s
-- `payloadLanesClosedText` names the same axis the same way.
local function scopeText()
    local fn = BBB.IsCharacterUploadSupported
    if type(fn) == "function" then
        local ok, supported = pcall(fn, BBB)
        if ok and supported ~= true then
            return label("UI_DASH_SCOPE_LOCAL_REGION",
                "this character's own balance, kept on this computer. This"
                .. " realm's region uploads nothing.")
        end
    end
    return label("UI_DASH_SCOPE", "this character's own balance, kept on this computer.")
end

local function goldEmptyText()
    return label("UI_DASH_GOLD_EMPTY",
        "gold history is not recorded yet — the series fills as this character's"
        .. " balance changes.")
end

local function netTitleText()
    return label("UI_DASH_NET_TITLE", "Your net, day by day")
end

local function netEmptyText()
    return label("UI_DASH_NET_EMPTY",
        "a daily net is not recorded yet — it arrives with the ledger summary.")
end

-- The gold graph's four ranges and their chip captions (owner 2026-09-25: "it should
-- have 1d 3d 7d and 30d"). The ids are GoldSeries.lua's own range vocabulary
-- (`BBB:GoldSeriesRanges`), which says what scale and how many buckets each one reads;
-- this file holds only the caption beside each id, and `test_dashboard_view.lua`
-- holds the two lists equal. `RANGES` carries the same resolver the chip's own label
-- reads, because `UI.Button` resolves a caption through its own `(key, fallback)`
-- fields and the locale scanner cannot see those.
local function range1dText() return label("UI_DASH_RANGE_1D", "1 day") end
local function range3dText() return label("UI_DASH_RANGE_3D", "3 days") end
local function range7dText() return label("UI_DASH_RANGE_7D", "7 days") end
local function range30dText() return label("UI_DASH_RANGE_30D", "30 days") end

local RANGES = {
    { id = "1d", text = range1dText },
    { id = "3d", text = range3dText },
    { id = "7d", text = range7dText },
    { id = "30d", text = range30dText },
}

local DEFAULT_RANGE = "7d"

local RANGE_BY_ID = {}
for i = 1, #RANGES do RANGE_BY_ID[RANGES[i].id] = RANGES[i] end

-- The two windows the graph offered before the ranges, as a stored choice still
-- names them (`db.profile.dashboard.scale`), and the range each one now opens on:
-- the 48 hours on the one-day range, the 90 days on the month.
local RETIRED_SCALE_RANGE = { hour = "1d", day = "30d" }

-- The carry rider. It states the RULE rather than the count, because the rule is
-- what makes a faint column readable: a character with no reading in a bucket keeps
-- contributing its last one for a bounded number of buckets and then leaves the
-- total altogether.
local function carryRiderText(buckets)
    return BBB.FormatLabel("UI_DASH_CARRY",
        "a character with no reading in a bucket has its last one carried forward"
        .. " for up to %d of them; those columns are drawn faint.", buckets)
end

-- The one figure that can be negative. `BBB:FormatMoney` refuses a negative by
-- contract, so the sign is a WORD beside the number rather than a minus faked into
-- it: a money string that lost its sign would read as a profit.
local function axisDownText() return label("UI_DASH_AXIS_DOWN", "down") end

-- ── The blocks' vocabularies (ES-LED-25) ────────────────────────────────────
--
-- Declared exactly the way the graph's are and for the same reason: `test_locales`'
-- scanner reads a literal key beside its literal fallback at a resolver CALL, and a
-- key handed to a widget through a `(key, fallback)` opts field is invisible to it
-- and would ship orphaned with its fallback unchecked against the shipped value.

local function rosterTitleText()
    return label("UI_DASH_ROSTER_TITLE", "Gold across characters")
end

local function rosterScopeText()
    return label("UI_DASH_ROSTER_SCOPE",
        "every character this computer holds a record for; the total below counts"
        .. " the ones on this game version.")
end

local function rosterEmptyText()
    return label("UI_DASH_ROSTER_EMPTY",
        "no character has been recorded on this computer yet.")
end

local function rosterTotalText()
    return label("UI_DASH_ROSTER_TOTAL", "This game version")
end

local function rosterMoreText(count)
    return BBB.FormatLabel("UI_DASH_ROSTER_MORE", "… and %d more character(s)", count)
end

local function auctionsTitleText()
    return label("UI_DASH_AUCTIONS_TITLE", "Your auctions")
end

local function auctionsAskedText()
    return label("UI_DASH_AUCTIONS_ASKED", "Total buyout")
end

-- The two absences, and they are DIFFERENT facts (spec 06 §9.8 block 2, review
-- finding R24). `OwnedAuctions.lua` is in every TOC, so the first answers only a
-- build whose collector did not load, where nothing could have been captured;
-- everywhere else the characters lane's consent decides whether the field is ever
-- written. Neither is ever a `0`, which would be this addon claiming the player has
-- no listings.
local function auctionsNoClientText()
    return label("UI_DASH_AUCTIONS_NO_CLIENT",
        "auctions are not tracked in this version of WoW.")
end

local function auctionsConsentOffText()
    return label("UI_DASH_AUCTIONS_CONSENT_OFF",
        "auction tracking is off for this character — turn character sharing on in"
        .. " the desktop app.")
end

-- The absence that names no switch, and it has to be its own sentence: on a realm
-- whose game version and region carry no character lane, the consent line above is a
-- false instruction, because the toggle it points at is already on and cannot open
-- anything. Both axes are named because both close the lane on their own — a
-- plain-region Classic Era realm and a Retail region the lane does not serve — and
-- naming only the version would repeat the error this sentence exists to fix.
local function auctionsUnsupportedText()
    return label("UI_DASH_AUCTIONS_UNSUPPORTED",
        "this game version and region have no auction lane — nothing is recorded"
        .. " here, and no setting opens it.")
end

local function auctionsPendingText()
    return label("UI_DASH_AUCTIONS_PENDING",
        "nothing has been read from your auction house yet — open it once.")
end

local function itemsTitleText()
    return label("UI_DASH_ITEMS_TITLE", "Top items by net, last 7 days")
end

local function itemsEmptyText()
    return label("UI_DASH_ITEMS_EMPTY",
        "no item of yours has moved in the last seven days.")
end

local function recentTitleText()
    return label("UI_DASH_RECENT_TITLE", "Recent sales and purchases")
end

local function recentEmptyText()
    return label("UI_DASH_RECENT_EMPTY",
        "nothing has been recorded on this character yet.")
end

local function tasksTitleText()
    return label("UI_DASH_TASKS_TITLE", "Tasks waiting")
end

local function tasksCountText(count)
    return BBB.FormatLabel("UI_DASH_TASKS_COUNT", "%d task(s) on this device", count)
end

local function tasksNoneText()
    return label("UI_DASH_TASKS_NONE",
        "no task list is on this device — create one at bootybaybroker.com.")
end

local function tasksExpiredText()
    return label("UI_DASH_TASKS_EXPIRED",
        "your task list has expired — the desktop app fetches a fresh one.")
end

local function tasksNoClockText()
    return label("UI_DASH_TASKS_NO_CLOCK",
        "the game has not given a time yet, so the task list cannot be shown.")
end

local function syncTitleText()
    return label("UI_DASH_SYNC_TITLE", "Sync and consent")
end

-- Two spellings of one line, because the deadline is a CLIENT call away: `date()` is
-- a global like any other and a client with a stripped environment answers nothing,
-- so the sequence is stated on its own rather than beside the word "nil".
local function syncPlanText(sequence, deadline)
    return BBB.FormatLabel("UI_DASH_SYNC_PLAN", "task list #%d, good until %s",
        sequence, deadline)
end

local function syncPlanPlainText(sequence)
    return BBB.FormatLabel("UI_DASH_SYNC_PLAN_PLAIN", "task list #%d", sequence)
end

local function syncNoPlanText()
    return label("UI_DASH_SYNC_NO_PLAN", "no task list has been delivered.")
end

-- The desktop's own heartbeat. `lastSync` is deliberately NOT rendered as an age:
-- `AuctionTab.lua`'s own version cell records why — the helper documents it as PRICE
-- freshness and carries the previous file's value forward through a policy-only
-- rewrite, so an age read off it lies during exactly the consent change a player is
-- trying to diagnose. The VERSION is the one honest fact, and it is reused rather
-- than respelled so two surfaces cannot word it differently.
local function syncAppText(version)
    return BBB.FormatLabel("AH_TAB_APP_VERSION", "desktop app v%s", version)
end

local function syncNoAppText()
    return label("UI_DASH_SYNC_NO_APP",
        "the desktop app has not written to this install yet.")
end

local function laneOnText() return label("UI_DASH_LANE_ON", "on") end
local function laneOffText() return label("UI_DASH_LANE_OFF", "off") end
-- The third token: consent is granted and this client has nowhere to send the data.
-- `off` was a lie about the player's own setting, and it stood over a roster the same
-- page had just written.
local function laneNoLaneText() return label("UI_DASH_LANE_NO_LANE", "no lane here") end

local function scanTitleText()
    return label("UI_DASH_SCAN_TITLE", "Last scan")
end

local function scanNeverText()
    return label("UI_DASH_SCAN_NEVER",
        "this realm has not been scanned on this computer yet.")
end

-- A day bucket that is a UTC day rather than the player's own says so. Both day
-- series bucket on the player's local day and say so (`labelUtc`), so this is the
-- label of a series that could not: a bare "Sep 04" under a UTC day would put an
-- evening sale in the Americas on the next day's bar with nothing to say why.
local function dayUtcText(day)
    return BBB.FormatLabel("UI_DASH_DAY_UTC", "%s UTC", day)
end

-- The Ledger section's own sentence for a store it cannot read, reused rather than
-- respelled: two surfaces reading one store must not word its failure twice.
local function storeUnreadableText()
    return label("UI_LEDGER_STORE_UNREADABLE",
        "this character's ledger could not be read.")
end

-- ── The view's state ────────────────────────────────────────────────────────

local view = { plots = {} }

local function widgetsReady()
    return type(UI.Frame) == "function" and type(UI.Label) == "function"
        and type(UI.MoneyText) == "function" and type(UI.Panel) == "function"
        and type(UI.Button) == "function"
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

local function themeColor(token)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.color) ~= "function" then return nil end
    local ok, r, g, b, a = pcall(t.color, token)
    if not ok or type(r) ~= "number" then return nil end
    return r, g, b, a
end

-- One optional method call, with the callability check and the pcall this file's
-- rule 5 demands. Nothing here builds a table, so it is safe inside the draw loop.
local function call(object, method, a, b, c, d, e)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, a, b, c, d, e)
    if not ok then return false end
    return true, result
end

local function put(region, method, value)
    if type(region) ~= "table" then return false end
    local fn = region[method]
    if type(fn) ~= "function" then return false end
    return (pcall(fn, region, value))
end

local function clear(region)
    -- CLEARED, not merely hidden. The frame walk every price fence runs reads a
    -- region's text whether it is shown or not, so a hidden region still holding a
    -- figure is a figure this surface is still rendering.
    return put(region, "SetUntrusted", nil)
end

-- ── The measured layout ─────────────────────────────────────────────────────
--
-- THE SEVENTH PROPERTY, and it is the one this file shipped without.
--
-- Every offset below used to be a THEME STEP times a small integer: the panel's
-- description sat one `compact` row under its title, the first data row sat two
-- under it, and the footnote sat one under the last. That arithmetic is exactly
-- right for single-line cells and wrong for every WRAPPING one, because the number
-- of lines a sentence folds into is decided by the client's own font file at the
-- region's own width — a number no constant in this addon can know. At the shipped
-- column width the roster's own description folds into THREE lines on a client
-- whose face runs wider than the one the steps were tuned on, so the first
-- character row was drawn through the description's second line; the sync block's
-- footnote and the app-version line under it overprinted each other the same way;
-- and the gold graph's carry rider ran through the panel's bottom border. The
-- owner's WoW Forever screenshot shows all three at once (2026-09-18).
--
-- So the section MEASURES. `UI.TextHeight` is the toolkit's one measured metric and
-- answers 0 for a cleared region, which is what makes a block collapse to what it
-- actually shows rather than to the pool it was built with. Nothing here creates a
-- widget, concatenates a string or builds a table — the reflow runs on the same
-- redraw path as the plot and inherits its budget.

-- One region's occupied height. `minimum` is the height a caller would otherwise
-- have assumed, and it is what an unmeasurable region answers.
local function textHeight(region, minimum)
    if type(UI.TextHeight) ~= "function" then
        -- A build whose widget catalog predates the metric: every caller's own floor,
        -- which is the layout this file had before it measured anything.
        if type(region) ~= "table" then return 0 end
        return minimum or 0
    end
    local ok, value = pcall(UI.TextHeight, region, minimum)
    if not ok or type(value) ~= "number" or value ~= value then return minimum or 0 end
    return value
end

-- Re-anchor one region at a measured offset, and SKIP the call when it is already
-- there. A reflow that re-anchored every region on every redraw would spend a point
-- tuple per region per repaint, which is the allocation budget rule 2 protects; the
-- steady state is a chart whose text did not change, and that state must be free.
local function place(region, point, parent, x, y)
    if type(region) ~= "table" then return false end
    if region._flowX == x and region._flowY == y and region._flowPoint == point then
        return true
    end
    region._flowX, region._flowY, region._flowPoint = x, y, point
    call(region, "ClearAllPoints")
    return (call(region, "SetPoint", point, parent, point, x, -y))
end

-- The same, for a region hung off the parent's TOPRIGHT: `x` is the inset from that
-- edge and is applied as a negative offset, so every caller states a positive gutter.
local function placeRight(region, parent, inset, y)
    if type(region) ~= "table" then return false end
    if region._flowX == -inset and region._flowY == y
        and region._flowPoint == "TOPRIGHT" then
        return true
    end
    region._flowX, region._flowY, region._flowPoint = -inset, y, "TOPRIGHT"
    call(region, "ClearAllPoints")
    return (call(region, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", -inset, -y))
end

-- A region pinned on BOTH edges, which is how every full-width cell in this section
-- gets its width: the panel is as wide as the window the player dragged, so a
-- sentence spanning it has no width of its own to state.
local function placeSpan(region, parent, left, right, y)
    if type(region) ~= "table" then return false end
    if region._flowPoint == "SPAN" and region._flowX == left
        and region._flowRight == right and region._flowY == y then
        return true
    end
    region._flowPoint, region._flowX, region._flowRight, region._flowY =
        "SPAN", left, right, y
    call(region, "ClearAllPoints")
    call(region, "SetPoint", "TOPLEFT", parent, "TOPLEFT", left, -y)
    return (call(region, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", -right, -y))
end

-- One region's rendered text width, or 0 for a region carrying nothing. This is
-- what lets a column take what it NEEDS rather than what somebody reserved for it.
local function stringWidth(region)
    local ok, value = call(region, "GetStringWidth")
    if not ok or type(value) ~= "number" or value ~= value or value < 0 then return 0 end
    return value
end

-- Set one region's width, skipping the call when it is already that wide — the same
-- steady-state rule `place` follows.
local function setWidth(region, width)
    if type(region) ~= "table" then return false end
    if region._flowWidth == width then return true end
    region._flowWidth = width
    return (call(region, "SetWidth", width))
end

-- The range chips, left to right, each as wide as its own caption plus the theme's
-- padding and never under CHIP_MIN_WIDTH — `UI/ViewLedger.lua`'s `layoutChips` rule
-- for its own range row. Measured rather than fixed because a caption is a
-- translation: "30 giorni" is wider than "30 days", and four chips at the 96 units
-- the two old ones took do not fit the gold panel at the narrowest two-column
-- window. Latched through `place` and `setWidth`, so a steady redraw moves nothing.
local CHIP_MIN_WIDTH = 48

local function layoutChips(chips)
    if type(chips) ~= "table" or type(chips.buttons) ~= "table" then return false end
    local gap = themeSpace("sm", 4)
    local pad = themeSpace("md", 8)
    local x = 0
    for i = 1, #RANGES do
        local chip = chips.buttons[RANGES[i].id]
        if chip ~= nil then
            local w = math.ceil(stringWidth(chip.text)) + 2 * pad
            if w < CHIP_MIN_WIDTH then w = CHIP_MIN_WIDTH end
            setWidth(chip, w)
            setWidth(chip.text, w)
            place(chip, "TOPLEFT", chips, x, 0)
            x = x + w + gap
        end
    end
    return true
end

-- A frame's own measured width, or nil where the client has not laid it out yet.
-- Nil is a real answer and every caller treats it as one: a frame sized by ANCHORS
-- has no width until the client's first layout pass, and a plot that computed its
-- column geometry from a zero would draw ninety one-pixel columns in the corner.
local function measuredWidth(frame)
    local ok, value = call(frame, "GetWidth")
    if not ok or type(value) ~= "number" or value ~= value or value <= 0 then
        return nil
    end
    return value
end

-- The same for a frame's height. The content host is pinned on all four edges, so
-- this is how tall the shell's window actually leaves this section.
local function measuredHeight(frame)
    local ok, value = call(frame, "GetHeight")
    if not ok or type(value) ~= "number" or value ~= value or value <= 0 then
        return nil
    end
    return value
end

-- One side of a size the container's OnSizeChanged was handed, or nil where the
-- handler was handed nothing usable.
local function heardSide(value)
    if type(value) ~= "number" or value ~= value or value <= 0 or value == math.huge then
        return nil
    end
    return value
end

-- The well this section lays itself out in: the size the container's OnSizeChanged
-- was last HANDED, and a measurement only where nothing has been heard. The handler's
-- arguments are the client's own statement of the new size, while GetWidth and
-- GetHeight answer from a layout pass that runs a pass behind it at the first open
-- and through a drag, and has not run at all before the first — so a section that
-- only measured kept two columns, drew its plot at the shipped width past its own
-- panel and had no host to scroll against, whatever the well actually was.
local function wellWidth()
    return view.heardWidth or measuredWidth(view.container)
end

local function wellHeight()
    return view.heardHeight or measuredHeight(view.container)
end

-- Keep the ScrollFrame's offset inside the content measured by the latest reflow.
-- The offset is ours rather than inferred from pixels: every supported client has
-- the longstanding ScrollFrame calls, but an unavailable call still leaves the
-- complete section at its top instead of raising while the window opens.
local function setScrollOffset(offset)
    local maximum = tonumber(view.scrollMax) or 0
    if maximum ~= maximum or maximum < 0 then maximum = 0 end
    local wanted = tonumber(offset) or 0
    if wanted ~= wanted or wanted < 0 then wanted = 0 end
    if wanted > maximum then wanted = maximum end
    if view.scrollOffset == wanted then return wanted end
    if view.scrollFrame ~= nil
        and not call(view.scrollFrame, "SetVerticalScroll", wanted) then
        return view.scrollOffset or 0
    end
    view.scrollOffset = wanted
    -- The thumb follows whatever moved the section — the wheel, a reflow's clamp —
    -- and `SetOffset` moves it without announcing, so the bar cannot echo the move
    -- back in here.
    if view.scrollBar ~= nil and type(view.scrollBar.SetOffset) == "function" then
        pcall(view.scrollBar.SetOffset, view.scrollBar, wanted)
    end
    return wanted
end

-- The scrollbar's band, RESERVED whether or not the bar shows, so the section's
-- columns do not jump sideways the moment its content outgrows the well.
local function scrollbarBand()
    if view.scrollBar == nil then return 0 end
    return tonumber(UI.SCROLLBAR_WIDTH) or 12
end

-- The canvas is the well less that band. `width` is the WELL's width.
local function sizeScrollCanvas(width)
    local canvas = view.scrollCanvas
    if canvas == nil or canvas == view.container then return false end
    local well = tonumber(width) or wellWidth()
    if type(well) ~= "number" or well ~= well or well <= 0 then return false end
    local wanted = well - scrollbarBand()
    if wanted <= 0 then return false end
    if view.scrollCanvasWidth == wanted then return true end
    if not call(canvas, "SetWidth", wanted) then return false end
    view.scrollCanvasWidth = wanted
    return true
end

-- ── The persisted choice ────────────────────────────────────────────────────
--
-- `db.profile.dashboard` is this section's OWN sub-table and is created on the first
-- PLAYER change, never on open — the same rule `UI/Window.lua` states for
-- `db.profile.ui`, and for the same reason: a section that wrote on open would have
-- rewritten a player's stored choice before they touched anything.
local function storedTable()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "dashboard")
    if ok and type(section) == "table" then return section end
    return nil
end

-- The range the section opens on: the stored range, else the range a RETIRED scale
-- choice maps to, else the week. The retired key is READ here and never rewritten on
-- open — by the rule above, only the player's next choice replaces it.
local function storedRange()
    local section = storedTable()
    if section == nil then return DEFAULT_RANGE end
    local id = section.range
    if type(id) == "string" and RANGE_BY_ID[id] ~= nil then return id end
    local retired = section.scale
    if type(retired) == "string" and RETIRED_SCALE_RANGE[retired] ~= nil then
        return RETIRED_SCALE_RANGE[retired]
    end
    return DEFAULT_RANGE
end

local function storeRange(id)
    local section = storedTable()
    if section == nil then
        local db = BBB.db
        if type(db) ~= "table" then return false end
        if not pcall(function() db.profile.dashboard = {} end) then return false end
        section = storedTable()
        if section == nil then return false end
    end
    section.range = id
    -- The retired scale key goes with the player's first range choice: two stored
    -- answers to one question would leave the next reader to guess which one won.
    section.scale = nil
    return true
end

-- ── Reading the series ──────────────────────────────────────────────────────

--- The roll-up for the range on screen, or nil on a client whose store holds
--- nothing this generation. Feature-detected and pcall'd like every other read this
--- file makes: `GoldSeries.lua` loads in every TOC, but a build whose series
--- predates the ranges must degrade rather than raise.
local function goldTotals(rangeId)
    if type(BBB.GoldSeriesRangeTotals) ~= "function" then return nil end
    local ok, totals = pcall(BBB.GoldSeriesRangeTotals, BBB, rangeId)
    if not ok or type(totals) ~= "table" then return nil end
    return totals
end

--- The one game version this client's own file is about. A per-character file
--- belongs to one character on one client, so the roll-up's version map holds one
--- key in the ordinary case; the fallbacks exist for a file a character rotation
--- left mixed, where the CURRENT client's version is the honest pick and a single
--- resident version is the next-best one.
local function versionSeries(totals)
    local versions = totals.versions
    if type(versions) ~= "table" then return nil end
    local mine = nil
    if type(BBB.GetGameVersion) == "function" then
        local ok, gv = pcall(BBB.GetGameVersion, BBB)
        if ok and type(gv) == "string" then mine = gv end
    end
    if mine ~= nil and type(versions[mine]) == "table" then return versions[mine] end
    local only, count = nil, 0
    for _, entry in pairs(versions) do
        if type(entry) == "table" then
            count = count + 1
            only = entry
        end
    end
    if count == 1 then return only end
    return nil
end

--- The gold series as this renderer's own series record, or nil when there is
--- nothing observed to draw. `carried` is a parallel boolean array rather than the
--- roll-up's per-class counts: a bucket whose total leans on ANY carried reading is
--- an inference about that bucket, and that is what the faint column says.
local function goldSeries(rangeId)
    local totals = goldTotals(rangeId)
    if totals == nil then return nil end
    local bucketSeries = versionSeries(totals)
    if bucketSeries == nil or type(bucketSeries.values) ~= "table" then return nil end
    local gap = gapValue()
    local values, carried = {}, {}
    local observed = 0
    for i = 1, #bucketSeries.values do
        local value = bucketSeries.values[i]
        values[i] = value
        local leaning = tonumber(bucketSeries.carried and bucketSeries.carried[i]) or 0
        carried[i] = value ~= gap and leaning > 0
        if value ~= gap then observed = observed + 1 end
    end
    if observed == 0 then return nil end
    return {
        values = values, carried = carried,
        firstBucket = totals.firstBucket, lastBucket = totals.lastBucket,
        seconds = totals.seconds, carry = totals.carry,
        -- The roll-up's own word for how a DAY index names its date (A4-6): true
        -- where the index already is the player's local day.
        labelUtc = totals.labelUtc,
    }
end

-- ── The clock a label reads ─────────────────────────────────────────────────
--
-- `date()` is a client global like any other: absent on a client running with a
-- stripped environment, and a time label that raised would take the whole section
-- with it. The degraded answer is the shared relative-age ladder
-- (`BBB:ScanAgeText`), which needs no client call — so the label degrades from an
-- absolute stamp to a relative one rather than to an empty cell.
--
-- TWO KINDS OF TIME, and they read on different clocks (A4-6).
--
--   * A BUCKET's label names the bucket. An hour is absolute and every whole-hour
--     zone shares it, so it reads on the player's own clock. A DAY's index is
--     formatted in UTC ("!"): where the store buckets on the player's local day and
--     says so (`labelUtc`: GoldSeries.lua's roll-up, and the ledger's daily net
--     through the same derivation) that IS the local date, and formatted in local
--     time it read yesterday's date everywhere west of UTC. A day series that could
--     only bucket on the UTC day says "UTC" beside it, because its bars are not the
--     player's days.
--   * An INSTANT — a sale, a deadline — reads on the player's own clock: it is the
--     moment it happened, not a bucket.
local DAY_BUCKET_SECONDS = 86400

-- The stamp, and whether it IS one: the relative-age fallback is an age, and an age
-- is on nobody's clock.
local function formatDate(format, epoch)
    local fn = _G.date
    if type(fn) == "function" then
        local ok, text = pcall(fn, format, epoch)
        if ok and type(text) == "string" and text ~= "" then return text, true end
    end
    if type(BBB.ScanAgeText) == "function" then
        local ok, text = pcall(BBB.ScanAgeText, BBB, epoch)
        if ok and type(text) == "string" then return text, false end
    end
    return nil, false
end

-- A DAY in the player's own language (#164): "Sep 04" on enUS, "04. Sep." on deDE,
-- "04 сент." on ruRU. `date("%b")` cannot give it: the client's C runtime names the
-- months in English on every locale. Nor can the client's own strings: its month
-- globals (MONTH_JANUARY …, FULLDATE_MONTH_JANUARY …) are FULL names, too wide for a
-- chart corner or a ledger row, and it publishes no abbreviation. So each month is a
-- locale key holding the whole short date — the abbreviation AND where the day goes,
-- since all seven translations put the day first — with one %s for the two-digit day
-- `date("%d")` answers. A function per month so each key sits beside its fallback,
-- where test_locales reads the pair.
local MONTH_DAY = {
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JAN", "Jan %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_FEB", "Feb %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_MAR", "Mar %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_APR", "Apr %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_MAY", "May %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JUN", "Jun %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JUL", "Jul %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_AUG", "Aug %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_SEP", "Sep %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_OCT", "Oct %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_NOV", "Nov %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_DEC", "Dec %s", day) end,
}

-- The short date of `epoch` on the player's calendar, or on UTC's when `utc` is set,
-- and whether it IS a date: the month and the day are asked for as NUMBERS and named
-- here. A client without date() gets the relative age formatDate falls back to.
local function shortDateText(epoch, utc)
    local prefix = utc and "!" or ""
    local month, absolute = formatDate(prefix .. "%m", epoch)
    if absolute then
        local day, dayAbsolute = formatDate(prefix .. "%d", epoch)
        local render = MONTH_DAY[tonumber(month) or 0]
        if render and dayAbsolute then return render(day), true end
    end
    return formatDate(prefix .. "%b %d", epoch)
end

local function instantDayText(epoch)
    return (shortDateText(epoch, false))
end

-- The label for bucket `index` of `series` (an absolute bucket index, which is how
-- every series here addresses its cells).
--
-- An HOUR names its day as well wherever the series spans more than one: at both
-- ends of the 3- and 7-day ranges a bare "16:00" says which hour and not which of
-- the days, so those labels read "Sep 18 16:00". The one-day range keeps the bare
-- clock, which is all twenty-four hours need. A clock that fell back to a relative
-- age is left alone — an age already says how long ago.
local function bucketText(series, index)
    local seconds = series and tonumber(series.seconds) or nil
    if seconds == nil or type(index) ~= "number" then return nil end
    local epoch = index * seconds
    if seconds < DAY_BUCKET_SECONDS then
        local clock, absolute = formatDate("%H:%M", epoch)
        local cells = type(series.values) == "table" and #series.values or 0
        if clock ~= nil and absolute and cells * seconds > DAY_BUCKET_SECONDS then
            local day, dated = shortDateText(epoch, false)
            if day ~= nil and dated then return day .. " " .. clock end
        end
        return clock
    end
    local day, absolute = shortDateText(epoch, true)
    if day ~= nil and absolute and not series.labelUtc then return dayUtcText(day) end
    return day
end

-- ── The plot ────────────────────────────────────────────────────────────────

--- Paint one pooled region with the accent colour, through whichever route this
--- client publishes. The route is decided ONCE, at construction, from the first
--- texture the pool built — a per-column feature detection would ask the same
--- question ninety times per redraw and answer it the same way every time.
local function paintRegion(region, mode, r, g, b, a)
    if mode == "color" then
        return (call(region, "SetColorTexture", r, g, b, a))
    end
    -- The older route, and both halves belong to construction: a texture with no
    -- file renders nothing whatever its vertex colour says.
    call(region, "SetTexture", WHITE_TEXTURE)
    return (call(region, "SetVertexColor", r, g, b, a))
end

--- Build one plot: the frame, its column pool and — where the client publishes
--- `CreateLine` — the segment pool that joins the column tops. Everything this plot
--- will ever own is created here.
local function buildPlot(parent, opts)
    local plot = UI.Frame(parent, {
        width = opts.width or PLOT_WIDTH, height = opts.height or PLOT_HEIGHT,
        point = opts.point,
    })
    if plot == nil then return nil end

    -- THE HOST AND ITS GUTTERS, so the plot can re-derive its own width from the
    -- panel it stands in. The panel is sized by ANCHORS — it is as wide as the
    -- section's left column, which is as wide as the window the player dragged — and
    -- the plot used to be a fixed 360 units inside it. At the shipped window width
    -- that is ~110 units WIDER than the space the panel has, so the newest columns
    -- of a 48-bucket series were painted outside the panel and over the status column
    -- beside it: one stray gold bar standing across "Your auctions" with an empty
    -- chart to its left, which is exactly what the owner's Forever screenshot shows.
    plot._host = parent
    plot._leftInset = opts.leftInset or 0
    plot._rightInset = opts.rightInset or 0
    plot._fallbackWidth = opts.width or PLOT_WIDTH

    local r, g, b = themeColor(opts.color or "accent")
    if r == nil then r, g, b = 1, 1, 1 end

    -- The pool's size is the widest series THIS plot draws (the pool constants
    -- above); every later pass reads it back as `#plot.columns`, the pool as built.
    local capacity = opts.columns or NET_PLOT_COLUMNS
    plot.columns = {}
    local mode = nil
    for i = 1, capacity do
        local ok, texture = false, nil
        if type(plot.CreateTexture) == "function" then
            ok, texture = pcall(plot.CreateTexture, plot, nil, "ARTWORK")
        end
        if not ok or type(texture) ~= "table" then break end
        if mode == nil then
            -- The one detection, on the first pooled texture: `SetColorTexture` is
            -- the direct route and `SetTexture` + `SetVertexColor` the older one,
            -- and a client that publishes neither keeps an unpainted column rather
            -- than losing the plot.
            mode = type(texture.SetColorTexture) == "function" and "color" or "vertex"
        end
        -- Painted ONCE, here: the colour of a column never changes, only its
        -- height, its place and — for a carried bucket — its alpha. That is four
        -- calls per column per redraw against §9.7's five, and no allocation.
        paintRegion(texture, mode, r, g, b, 1)
        call(texture, "Hide")
        plot.columns[i] = texture
    end
    plot.paintMode = mode or "none"

    -- The optional overlay. `Frame:CreateLine` is [H] per flavour, so its absence is
    -- the DEFAULT path and the columns stand alone; nothing below reads a line back.
    plot.segments = nil
    if type(plot.CreateLine) == "function" then
        local segments = {}
        for i = 1, capacity - 1 do
            local ok, line = pcall(plot.CreateLine, plot, nil, "OVERLAY")
            if not ok or type(line) ~= "table" then break end
            call(line, "SetThickness", 1)
            paintRegion(line, mode or "vertex", r, g, b, 0.8)
            call(line, "Hide")
            segments[i] = line
        end
        if #segments > 0 then plot.segments = segments end
    end

    return plot
end

-- The width this plot may draw across, RE-DERIVED from its host panel every redraw
-- and written back onto the frame so the geometry and the arithmetic cannot
-- disagree. Three arms in falling order of confidence: the host's measured width
-- minus the gutters the plot stands between, then whatever the plot was last sized
-- to, then the shipped constant. A host the client has not laid out yet answers
-- nothing at all, which is the case `redrawPlot` defers on rather than drawing into.
local function resolvePlotWidth(plot)
    local width
    -- The width the section's column geometry ASSIGNED the host, where it has one
    -- (`sizeColumns`), ahead of a measurement: the host is re-anchored by the reflow
    -- that runs after the plots draw, so a measurement taken now answers the width
    -- the panel had before a one- or two-column switch.
    local host = type(plot._host) == "table" and plot._host._columnWidth or nil
    if host == nil then host = measuredWidth(plot._host) end
    if host ~= nil then
        width = host - (plot._leftInset or 0) - (plot._rightInset or 0)
    else
        width = measuredWidth(plot) or plot._fallbackWidth or PLOT_WIDTH
    end
    if type(width) ~= "number" or width ~= width then width = 0 end
    if width < 0 then width = 0 end
    if plot._sizedWidth ~= width then
        plot._sizedWidth = width
        call(plot, "SetWidth", width)
    end
    return width
end

--- One plot's descriptor: the frame, the series on it and what the last redraw did.
--- Held here rather than on the frame so a reader cannot confuse the renderer's
--- bookkeeping with the client's own.
local function newPlotRecord(id, frame)
    return {
        id = id, frame = frame, series = nil, redraws = 0,
        points = 0, shown = 0, hidden = 0, carried = 0, min = nil, max = nil,
    }
end

--- The window of a series this plot draws, fitted to its width. Answers the column
--- count, the offset of the first bucket drawn, the buckets each column stands for
--- and the buckets drawn in all.
---
--- The POOL bounds the buckets: a series longer than the widest one this plot was
--- built for (a seam fed more than it declared) keeps its NEWEST cells, so the chart
--- still ends on the balance the player has now. The WIDTH bounds the columns, and a
--- plot with fewer whole units than the range has buckets DOWNSAMPLES rather than
--- dropping any: `ceil(n / fit)` buckets a column, so the "7 days" chip draws seven
--- days in the narrowest window too. Dropping the oldest hours there left the chip
--- selected over a chart that showed less than a week (review 2026-09-25).
local function windowOf(record, width)
    local series = record.series
    if type(series) ~= "table" or type(series.values) ~= "table" then
        return 0, 0, 1, 0
    end
    local n = #series.values
    local buckets = n
    local columns = record.frame and record.frame.columns
    local capacity = type(columns) == "table" and #columns or 0
    if buckets > capacity then buckets = capacity end
    local per = 1
    if type(width) == "number" and width > 0 and width == width then
        local fit = math.floor(width)
        if fit < 1 then fit = 1 end
        if buckets > fit then per = math.ceil(buckets / fit) end
    end
    return math.ceil(buckets / per), n - buckets, per, buckets
end

--- The cells of the drawn series that column `i` stands for, as indices into its
--- `values`. The groups are counted back from the NEWEST bucket, so the last column
--- always closes on the balance of now; where the buckets do not divide evenly the
--- short group is the OLDEST column.
local function columnSpan(record, i)
    local per = record.per or 1
    local offset = record.offset or 0
    local hi = offset + (record.buckets or 0) - ((record.points or 0) - i) * per
    local lo = hi - per + 1
    if lo < offset + 1 then lo = offset + 1 end
    return lo, hi
end

--- One column's reading: its CLOSING balance — the newest of its buckets that
--- carries a reading, the way a day's cell in the store is the last balance written
--- that day — the cell that reading came from, and whether ANY of its buckets leans
--- on a carried reading, which is what draws the column faint. A column none of whose
--- buckets was observed is a gap. Answered as values, not a table: the redraw calls
--- this once per column per pass and builds nothing.
local function columnReading(record, series, i, gap)
    local lo, hi = columnSpan(record, i)
    local values, carried = series.values, series.carried
    local value, at, leaning = nil, nil, false
    for k = hi, lo, -1 do
        if value == nil then
            local v = tonumber(values[k])
            if v ~= nil and v ~= gap and v == v then value, at = v, k end
        end
        if carried ~= nil and carried[k] == true then leaning = true end
    end
    return value, at, leaning
end

--- Redraw one plot from the series it holds. No table is built, no string is
--- concatenated and no closure is created inside the loop; every widget it touches
--- was made when the section was.
local function redrawPlot(record)
    record.redraws = record.redraws + 1
    local plot = record.frame
    local columns = plot and plot.columns
    if columns == nil then return false end

    -- The width FIRST: how many buckets a column stands for is decided by it, and
    -- the axis, the hover and the time labels all read the window this pass settles
    -- on (`record.drawn`, `record.offset`, `record.per`, `record.buckets`), never a
    -- second derivation of it.
    local width = resolvePlotWidth(plot)
    local series = record.series
    local count, offset, per, buckets = windowOf(record, width)
    record.drawn, record.offset, record.per, record.buckets = series, offset, per, buckets
    record.points, record.shown, record.hidden, record.carried = count, 0, 0, 0
    record.min, record.max = nil, nil

    -- The axis spans what the COLUMNS show: a downsampled column is its closing
    -- balance, so a lower balance inside its span that no column draws does not
    -- stretch the scale under it.
    local gap = gapValue()
    local low, high
    for i = 1, count do
        local value = columnReading(record, series, i, gap)
        if value ~= nil then
            if low == nil or value < low then low = value end
            if high == nil or value > high then high = value end
        end
    end
    record.min, record.max = low, high

    local height = PLOT_HEIGHT
    local okH, measuredH = call(plot, "GetHeight")
    if okH and type(measuredH) == "number" and measuredH > 0 then height = measuredH end

    -- A PLOT WITH NO ROOM DEFERS, IT DOES NOT DRAW. A host the client has not laid
    -- out yet, or one the player has dragged narrower than the axis gutter, gives
    -- this plot nothing to spread its columns across — and a column pool drawn at a
    -- width of zero does not vanish, it stacks every bar in the corner.
    -- The columns come down, the record says WHY, and the next `OnSizeChanged` or
    -- `OnShow` brings the chart back with a real measurement behind it.
    if width <= 0 then
        for i = 1, #columns do call(columns[i], "Hide") end
        local parked = plot.segments
        if parked ~= nil then
            for i = 1, #parked do call(parked[i], "Hide") end
            record.segmentsDrawn = 0
        end
        record.deferred = true
        record.columnWidth = 0
        record.hidden = count
        return false
    end
    record.deferred = false

    -- The columns SPAN the plot. A whole-unit floor left a week of hours 168 units
    -- wide in a ~235-unit plot, a third of the chart empty and its last label
    -- standing past its last column; the window above gives every column at least
    -- one unit, downsampling where it has to, so the fractional width is never a
    -- hairline.
    local colW = count > 0 and (width / count) or 0
    record.columnWidth = colW
    -- A span of zero is a flat series, and dividing by it would put every column at
    -- the same place with a NaN height: a one-copper span draws them all at the
    -- floor, which is what a flat series looks like.
    local span = (low ~= nil and high ~= nil) and (high - low) or 0
    if span <= 0 then span = 1 end

    for i = 1, count do
        local texture = columns[i]
        if texture ~= nil then
            local value, _, leaning = columnReading(record, series, i, gap)
            -- A COLUMN THAT WOULD NOT LAND INSIDE THE PLOT IS HIDDEN, whatever it
            -- holds: a column past the plot's own right edge stands on whatever is
            -- beside it — the failure that once put a gold bar across the status
            -- column. The window already fits the width, so this is the guard for
            -- the arithmetic's last thousandth of a unit, not a way to lose a bucket.
            if (i - 1) * colW + colW > width + 0.001 then
                value = nil
            end
            if value == nil then
                call(texture, "Hide")
                -- The marker the segment pass reads, cleared with the column: a
                -- stale top would draw a line to a bucket that is not on screen.
                texture._plotTop = nil
                record.hidden = record.hidden + 1
            else
                local h = 1 + math.floor((value - low) / span * (height - 1))
                call(texture, "ClearAllPoints")
                call(texture, "SetPoint", "BOTTOMLEFT", plot, "BOTTOMLEFT",
                    (i - 1) * colW, 0)
                call(texture, "SetSize", colW, h)
                call(texture, "SetAlpha", leaning and 0.5 or 1)
                call(texture, "Show")
                record.shown = record.shown + 1
                if leaning then record.carried = record.carried + 1 end
                -- The column's top, kept for the optional segment overlay so the
                -- line pass does not repeat the arithmetic.
                texture._plotTop = h
                texture._plotX = (i - 1) * colW + colW / 2
            end
        end
    end
    for i = count + 1, #columns do call(columns[i], "Hide") end

    -- The optional overlay, drawn between CONSECUTIVE observed columns: a segment
    -- across a gap would draw a balance nobody observed straight through the hour
    -- that says so.
    local segments = plot.segments
    if segments ~= nil then
        local drawn = 0
        for i = 1, count - 1 do
            local a, b = columns[i], columns[i + 1]
            local line = segments[i]
            if line ~= nil then
                -- `_plotTop` is the draw loop's own marker: a number on a column it
                -- just placed, nil on one it hid. Reading it rather than asking the
                -- client `IsShown` keeps the pass free of a call per column and
                -- cannot disagree with what was actually drawn.
                local aTop = a ~= nil and a._plotTop or nil
                local bTop = b ~= nil and b._plotTop or nil
                if aTop ~= nil and bTop ~= nil then
                    call(line, "SetStartPoint", "BOTTOMLEFT", plot, a._plotX, a._plotTop)
                    call(line, "SetEndPoint", "BOTTOMLEFT", plot, b._plotX, b._plotTop)
                    call(line, "Show")
                    drawn = drawn + 1
                else
                    call(line, "Hide")
                end
            end
        end
        for i = math.max(1, count), #segments do call(segments[i], "Hide") end
        record.segmentsDrawn = drawn
    end
    return true
end

-- ── The axis, the rider and the empty line ──────────────────────────────────

--- One money row: the magnitude, and the word that carries the sign beside it.
local function putMoney(cell, sign, copper)
    if type(copper) ~= "number" then
        clear(cell)
        clear(sign)
        return false
    end
    if copper < 0 then
        put(cell, "SetCopper", -copper)
        put(sign, "SetResolver", axisDownText)
        return true
    end
    put(cell, "SetCopper", copper)
    clear(sign)
    return true
end

-- THE TIME LABELS NEVER COLLIDE. The first stands at the plot's left edge and the
-- last at its right, each as wide as its own text, so the two meet only where the
-- plot is narrower than both stamps and a gap — which the dated stamps of a
-- multi-day range of hours ("Sep 18 16:00" … "Sep 25 15:00") reach in the narrowest
-- two-column windows. There the FIRST label goes: the newest bucket is the one the
-- chart is about, and the chip above it already names how far back the chart reaches
-- — exactly as far, now that a narrow plot downsamples rather than dropping hours.
-- Measured after both texts are in, because a stamp is a translation and a date
-- format the client decides.
local function thinTimeLabels(graph, record)
    record.thinned = false
    local plot = record.frame
    local width = type(plot) == "table" and plot._sizedWidth or nil
    if type(width) ~= "number" or width <= 0 then return false end
    local firstW = stringWidth(graph.timeFirst)
    if firstW <= 0 then return false end
    if firstW + themeSpace("md", 8) + stringWidth(graph.timeLast) <= width then
        return false
    end
    clear(graph.timeFirst)
    record.thinned = true
    return true
end

local function paintAxis(graph, record)
    -- A client whose widget catalog refused the panel leaves a record with no graph.
    -- Nothing to paint is not an error here: the section's own `activate` is what
    -- turns that into the shell's visible refusal state.
    if type(graph) ~= "table" then return false end
    local low, high = record.min, record.max
    local mid = nil
    if type(low) == "number" and type(high) == "number" then
        mid = math.floor((low + high) / 2)
    end
    putMoney(graph.axisMax, graph.axisMaxSign, high)
    putMoney(graph.axisMid, graph.axisMidSign, mid)
    putMoney(graph.axisMin, graph.axisMinSign, low)

    -- The window the last redraw drew, so the labels name the buckets on screen: the
    -- first is the oldest bucket its first column stands for and the last the
    -- newest, however many buckets a column holds.
    local series = record.drawn
    local count, offset = record.points or 0, record.offset or 0
    local buckets = record.buckets or count
    if count > 0 and type(series) == "table" and type(series.firstBucket) == "number"
        and type(series.seconds) == "number" then
        -- Labelled from the SERIES' own bucket width, never from the gold graph's
        -- range chip: the net trend is a daily series whatever that chip says, and
        -- under the old 48-hour chip it used to label thirty days "00:00".
        put(graph.timeFirst, "SetUntrusted",
            bucketText(series, series.firstBucket + offset))
        put(graph.timeLast, "SetUntrusted",
            bucketText(series, series.firstBucket + offset + buckets - 1))
        thinTimeLabels(graph, record)
    else
        clear(graph.timeFirst)
        clear(graph.timeLast)
    end

    if count == 0 then
        put(graph.empty, "SetResolver", graph.emptyText)
    else
        clear(graph.empty)
    end

    if graph.rider ~= nil then
        local carry = series and tonumber(series.carry) or nil
        if carry ~= nil and carry > 0 then
            put(graph.rider, "SetUntrusted", carryRiderText(carry))
        else
            clear(graph.rider)
        end
    end
    return true
end

-- ── The hover ───────────────────────────────────────────────────────────────
--
-- The whole of this section's `OnUpdate` budget, and it exists only while the
-- cursor is over the plot.

--- The cursor in the plot's own units, or nil on a client that cannot answer.
--- `GetCursorPosition` reports screen pixels and a frame's edges are in UI units,
--- so an undivided reading would subtract one coordinate system from another.
local function cursorOffset(plot)
    local fn = _G.GetCursorPosition
    if type(fn) ~= "function" then return nil end
    local ok, x = pcall(fn)
    if not ok or type(x) ~= "number" or x ~= x then return nil end
    local scale = 1
    local okScale, value = call(plot, "GetEffectiveScale")
    if okScale and type(value) == "number" and value > 0 and value == value then
        scale = value
    end
    local okLeft, left = call(plot, "GetLeft")
    if not okLeft or type(left) ~= "number" or left ~= left then return nil end
    return (x / scale) - left
end

local function hoverIndex(record)
    local plot = record.frame
    local offset = cursorOffset(plot)
    if offset == nil then return nil end
    local colW = record.columnWidth
    if type(colW) ~= "number" or colW < 1 then return nil end
    if record.points <= 0 then return nil end
    local index = math.floor(offset / colW) + 1
    if index < 1 or index > record.points then return nil end
    return index
end

local function clearHover(graph)
    view.hover = nil
    call(graph.highlight, "Hide")
    clear(graph.hoverWhen)
    clear(graph.hoverValue)
    return true
end

local function paintHover(graph, record, index)
    -- What is ON SCREEN: the series and window the last redraw drew. A series notice
    -- swaps `record.series` a debounce ahead of the redraw, and a readout taken from
    -- it would name a balance no column under the cursor shows.
    local series = record.drawn
    local count = record.points or 0
    if index == nil or index > count or type(series) ~= "table" then
        return clearHover(graph)
    end
    -- The column's closing balance, named by the bucket it was read in: one hour of a
    -- downsampled column is a real reading at a real time, where the column's span
    -- would be a time nobody's balance was read at.
    local value, at = columnReading(record, series, index, gapValue())
    if at == nil then
        local _, hi = columnSpan(record, index)
        at = hi
    end
    if value == nil then
        -- A bucket nobody observed reads as the gap it is, with no figure beside it.
        view.hover = { index = index, copper = nil }
        call(graph.highlight, "Hide")
        clear(graph.hoverValue)
    else
        view.hover = { index = index, copper = value }
        local colW = record.columnWidth or 1
        call(graph.highlight, "ClearAllPoints")
        call(graph.highlight, "SetPoint", "BOTTOMLEFT", record.frame, "BOTTOMLEFT",
            (index - 1) * colW, 0)
        call(graph.highlight, "SetSize", colW, PLOT_HEIGHT)
        call(graph.highlight, "Show")
        putMoney(graph.hoverValue, nil, value)
    end
    if type(series.firstBucket) == "number" and type(series.seconds) == "number" then
        put(graph.hoverWhen, "SetUntrusted",
            bucketText(series, series.firstBucket + at - 1))
    else
        clear(graph.hoverWhen)
    end
    return true
end

local function hoverTick(frame, elapsed)
    local graph = frame.graph
    if graph == nil then return end
    local record = view.plots[graph.plotId]
    if record == nil then return end
    frame._sinceTick = (frame._sinceTick or 0) + (tonumber(elapsed) or 0)
    if frame._sinceTick < HOVER_THROTTLE then return end
    frame._sinceTick = 0
    local index = hoverIndex(record)
    -- Only when the column CHANGED: the readout is repainted four times a second at
    -- most, and not at all while the cursor sits still inside one column.
    if view.hover ~= nil and view.hover.index == index then return end
    paintHover(graph, record, index)
end

local function hoverEnter(frame)
    local graph = frame.graph
    if graph == nil then return end
    -- A cursor nothing can read arms no tick: there would be nothing for it to do
    -- but burn a frame, which is the property this file's rule 3 is about.
    if type(_G.GetCursorPosition) ~= "function" then return end
    -- The throttle starts CLOSED, so the first fiftieth of a second of a hover
    -- derives nothing: a cursor crossing the plot on its way somewhere else costs
    -- no column arithmetic at all.
    frame._sinceTick = 0
    view.hover = nil
    call(frame, "SetScript", "OnUpdate", hoverTick)
end

local function hoverLeave(frame)
    local graph = frame.graph
    call(frame, "SetScript", "OnUpdate", nil)
    frame._sinceTick = nil
    if graph ~= nil then clearHover(graph) end
end

-- ── The redraw triggers ─────────────────────────────────────────────────────
--
-- Four, and only four. Each is an event or a player action; none is a poll.

-- Declared here and defined below the block builders it measures: every redraw
-- trigger ends in a reflow, because the strings a redraw writes are what decide how
-- tall the regions holding them are.
local reflowSection
-- Declared here and defined beside the graph builder: the axis column follows the
-- measured money width, and it has to move before the plot beside it draws.
local refreshAxisColumn
-- Declared here and defined beside the reflow: the column geometry — the canvas, the
-- one- or two-column decision and every panel's width — is set BEFORE the plots
-- draw, because a plot's width is derived from its panel's, and a panel sized after
-- the plot drew leaves a chart drawn for the width it used to have.
local sizeColumns

local function redrawAll()
    local painted = false
    if sizeColumns ~= nil then sizeColumns() end
    for i = 1, #view.order do
        local record = view.plots[view.order[i]]
        if record ~= nil then
            if refreshAxisColumn ~= nil then refreshAxisColumn(record.graph) end
            redrawPlot(record)
            paintAxis(record.graph, record)
            painted = true
        end
    end
    -- LAST, and on every trigger. `paintAxis` above is what writes the empty
    -- sentence and the carry rider, and both of them wrap — so the height of the
    -- panel holding them is not knowable until the text is in it.
    if reflowSection ~= nil then reflowSection() end
    return painted
end

--- Schedule one redraw `delay` seconds from now, collapsing every notice that
--- arrives inside the window into it. A client with no `C_Timer` cannot debounce at
--- all, so it repaints NOW: a stale chart is a worse answer than an eager one.
local function debounce(slot, delay)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
        return redrawAll()
    end
    if view.pending[slot] then return false end
    view.pending[slot] = true
    local ok = pcall(timer.After, delay, function()
        view.pending[slot] = nil
        if view.container == nil then return end
        redrawAll()
    end)
    if not ok then
        view.pending[slot] = nil
        return redrawAll()
    end
    return true
end

-- ── The blocks (ES-LED-25) ──────────────────────────────────────────────────
--
-- Spec 06 §9.8 names eight. Two of them ARE the plots above — the gold graph and
-- the net trend — and the other six are panels beside them. Three properties decide
-- every shape below, and each is a rule the renderer half already lives under:
--
--   1. EVERY WIDGET IS BUILT ONCE. A block's rows are a bounded pool created while
--      the section is built; a paint only writes into them. WoW frames cannot be
--      destroyed, so a pool that grew with the data would be a leak whose only
--      symptom is memory that never comes back.
--
--   2. AN ABSENCE IS A SENTENCE, NEVER A ZERO. Three different things can be
--      missing from this section — a file that is not in this flavour's TOC, a
--      consent that is off, and a capture that has not happened yet — and each says
--      which. `0 listings` under any of them would be this addon claiming a fact
--      about the player's account that it does not have (§9.8 block 2, R24).
--
--   3. A BLOCK THE BUILD CANNOT CARRY IS ABSENT, NOT EMPTY. `Scanner.lua` does not
--      load on Retail, so the last-scan block is not built at all there — derived
--      from the collector's own published symbol, never from a flavour table
--      (CONTEXT invariant 9's rule applied to a file list).

-- The eight ids, in spec 06 §9.8's own order.
local BLOCK_IDS = {
    "gold", "auctions", "net", "items", "recent", "tasks", "sync", "scan",
}

-- The right-hand column, and the bounded pools. `RECENT_ROWS` is §9.8 block 5's
-- eight and `ITEM_ROWS` is block 4's five; `ROSTER_ROWS` is four plus an overflow
-- line, which covers an account file after a rotation without letting a long roster
-- push the block off the section.
local COLUMN_WIDTH = 268
local ROSTER_ROWS = 4
local ITEM_ROWS = 5
local RECENT_ROWS = 8
local ITEM_WINDOW_DAYS = 7
local DAY_SECONDS = 86400

-- D-B.2's six consent lanes plus the local gold tier, each named beside the predicate
-- that answers for it. Read through the SAME predicates the collectors obey rather
-- than re-derived from `BBB.appInfo`: two readings of one policy is how two surfaces
-- come to disagree about whether a lane is on. A lane whose predicate this build does
-- not ship reads `off`, which is the honest answer — nothing records on a lane that is
-- not here.
--
-- `capability`, where a row carries one, is the predicate that decides whether the
-- lane can exist on this client AT ALL. It is asked separately from consent and gives
-- the row a THIRD token rather than a second way to say `off`: a section titled "Sync
-- and consent" that reads `Characters: off` over a roster the same page has just
-- written is describing neither the setting nor the client.
local LANES = {
    -- `ScanCollectionAllowed`, not the raw `MarketCollectionConsented` bit behind
    -- it: the raw bit is consent alone, while the scanner obeys consent AND
    -- `IsScanUploadSupported`. Reading the bit made this row say "on" on Retail,
    -- Wrath and Cataclysm, where no scan can upload at all — a sentence that
    -- contradicts "Scan = Classic only. Retail is never crowdsourced". Its two
    -- sibling lanes below already fold their own support check in the same way.
    { id = "scan", accessor = "ScanCollectionAllowed",
        text = function() return label("UI_DASH_LANE_SCAN", "Auction scans") end },
    -- The one row where the folding was wrong, and it was wrong because something DOES
    -- record here: on plain Era and Hardcore the local gold tier below writes the
    -- roster this very page renders, so the consent half is read raw and capability
    -- carries its own token.
    { id = "characters", accessor = "CharacterCollectionConsented",
        capability = "IsCharacterUploadSupported",
        text = function() return label("UI_DASH_LANE_CHARACTERS", "Characters") end },
    { id = "bmah", accessor = "BmahCollectionAllowed",
        text = function() return label("UI_DASH_LANE_BMAH", "Black market") end },
    { id = "tasks", accessor = "TaskSyncAllowed",
        text = function() return label("UI_DASH_LANE_TASKS", "Task receipts") end },
    { id = "ledger", accessor = "LedgerSyncAllowed",
        text = function() return label("UI_DASH_LANE_LEDGER", "Transactions") end },
    { id = "professions", accessor = "ProfessionsSyncAllowed",
        text = function() return label("UI_DASH_LANE_PROFESSIONS", "Professions") end },
    -- THE SEVENTH ROW, and the reason the block could not describe this client before:
    -- feature F2's local gold tier is the lane that actually records on plain Era
    -- and Hardcore, and it had no row here at all. It uploads
    -- nothing and is deliberately flavor-agnostic, so it carries no capability half.
    { id = "localGold", accessor = "LocalGoldCaptureAllowed",
        text = function() return label("UI_DASH_LANE_LOCAL_GOLD", "Gold on this computer") end },
}

-- ── Reading, without trusting ───────────────────────────────────────────────

--- A copper figure off disk. Non-negative, finite and integral, because `%d` on a
--- NaN diverges between LuaJIT and the client's own PUC 5.1 and an infinity summed
--- into a roster total makes every figure in the block read as one absurdity.
local function copperOf(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n >= 2 ^ 53 then return nil end
    return math.floor(n)
end

--- The shared relative-age ladder, or nil. `BBB:ScanAgeText` is Core's promoted
--- formatter and reads the client clock, so it is feature-detected and pcall'd like
--- every other call this file makes.
local function ageText(at)
    local stamp = tonumber(at)
    if stamp == nil or stamp ~= stamp or stamp <= 0 then return nil end
    if type(BBB.ScanAgeText) ~= "function" then return nil end
    local ok, text = pcall(BBB.ScanAgeText, BBB, stamp)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

--- `db.global.characters`, guarded at every depth. AceDB raises while `db.global`
--- itself is being evaluated on a partially recovered file, which is one call too
--- early for a type check on the result — so the read itself is pcall'd, exactly as
--- Core's own status arm does it.
local function characterTable()
    local db = BBB.db
    if type(db) ~= "table" then return nil end
    local ok, chars = pcall(function() return db.global.characters end)
    if not ok or type(chars) ~= "table" then return nil end
    return chars
end

local function currentCharacterEntry()
    local chars = characterTable()
    if chars == nil or type(BBB.GetCharacterKey) ~= "function" then return nil end
    local ok, key = pcall(BBB.GetCharacterKey, BBB)
    if not ok or type(key) ~= "string" then return nil end
    local entry = chars[key]
    if type(entry) ~= "table" then return nil end
    return entry
end

--- The roster this block renders, ordered by what each character is worth, plus the
--- total for the game version this client is running.
---
--- THE ROSTER IS ACCOUNT-WIDE AND THE GRAPH IS NOT, and the two are different
--- stores on purpose: `db.global.characters` is the account file every collector
--- writes, while the gold SERIES lives in the per-character file, which holds one
--- character plus whatever a rotation left behind (ES-LED-22 FINDING-1). So this
--- block lists characters and the graph above it stays labelled as this one's.
local function rosterRows()
    local chars = characterTable()
    if chars == nil then return {}, nil end
    local mine = nil
    if type(BBB.GetGameVersion) == "function" then
        local ok, version = pcall(BBB.GetGameVersion, BBB)
        if ok and type(version) == "string" then mine = version end
    end
    local rows, total = {}, nil
    for key, entry in pairs(chars) do
        if type(key) == "string" and type(entry) == "table" then
            local gold = copperOf(entry.gold)
            local mail = copperOf(entry.mailGold)
            local name = type(entry.name) == "string" and entry.name or key
            rows[#rows + 1] = {
                name = name,
                realm = type(entry.realm) == "string" and entry.realm or nil,
                gold = gold, mail = mail,
                at = copperOf(entry.goldAt) or copperOf(entry.capturedAt),
                worth = (gold or 0) + (mail or 0),
            }
            if mine ~= nil and entry.gameVersion == mine then
                total = (total or 0) + (gold or 0) + (mail or 0)
            end
        end
    end
    table.sort(rows, function(a, b)
        if a.worth ~= b.worth then return a.worth > b.worth end
        return a.name < b.name
    end)
    return rows, total
end

--- Whether this client could carry a characters lane AT ALL, independent of what
--- the player consented to.
---
--- `CharacterCollectionAllowed` ANDs the consent bit with
--- `IsCharacterUploadSupported`, a (game version x REGION) predicate that is false on
--- every plain-region Classic Era realm and in the regions the lane does not serve.
--- A client in that state has never written `entry.auctions` and never will, so the
--- consent sentence would send the player to a switch that is already on and that
--- cannot change the answer — the mistake `Collectors.lua`'s own capability qualifier
--- exists to stop making.
---
--- An unreadable predicate answers false, which keeps the shipped consent reading
--- rather than inventing a capability absence out of an accessor it could not ask.
local function characterLaneAbsent()
    local fn = BBB.IsCharacterUploadSupported
    if type(fn) ~= "function" then return false end
    local ok, supported = pcall(fn, BBB)
    if not ok then return false end
    return supported ~= true
end

--- The own-auctions block's state, and its figures where it has any. Four states,
--- in the order the three absences have to be told apart: a client that never
--- tracked them, then a client whose realm has no lane to track them on, then a lane
--- the player closed, then the capture itself.
local function ownAuctions()
    -- The collector's own published writer. `OwnedAuctions.lua` is in every TOC, so
    -- a missing writer is a build whose collector did not load — asked of the symbol,
    -- never of a flavour-to-capability table.
    if type(BBB.StoreOwnedAuctions) ~= "function" then return "client", nil end
    if type(BBB.CharacterCollectionAllowed) == "function" then
        local ok, allowed = pcall(BBB.CharacterCollectionAllowed, BBB)
        -- `entry.auctions` is written under `EnsureCharacterEntry()` with no
        -- local-only flag, so with the characters lane off the field is never
        -- written and is cleared on a downgrade: the honest answer is that tracking
        -- is off, not that the player has no listings.
        --
        -- WHICH absence it is comes first, because only one of the two is something
        -- the player can act on. Capability wins the tie deliberately: with the lane
        -- unavailable, the consent switch is irrelevant whichever way it is set.
        if not ok or allowed ~= true then
            if characterLaneAbsent() then return "unsupported", nil end
            return "consent", nil
        end
    end
    local entry = currentCharacterEntry()
    local auctions = type(entry) == "table" and entry.auctions or nil
    if type(auctions) ~= "table" or type(auctions.entries) ~= "table" then
        return "numbers", nil
    end
    local count, asked = 0, 0
    for i = 1, #auctions.entries do
        local row = auctions.entries[i]
        if type(row) == "table" then
            count = count + 1
            -- Cell 3 of the stored 6-tuple {itemId, quantity, buyoutCopper,
            -- bidCopper, timeLeftBand, status}: the figure the player is ASKING,
            -- which nobody has paid and which is therefore their own number rather
            -- than a market one.
            asked = asked + (copperOf(row[3]) or 0)
        end
    end
    return "numbers", { count = count, asked = asked, auctions = auctions }
end

--- The ledger summary, or nil where the store is not on this build. One call, one
--- walk: `BBB:LedgerSummary` unpacks every packed row, so the two money blocks share
--- the whole-store answer and only the seven-day rollup pays for a second walk.
local function ledgerSummary(filter)
    if type(BBB.LedgerSummary) ~= "function" then return nil end
    local ok, summary = pcall(BBB.LedgerSummary, BBB, filter)
    if not ok or type(summary) ~= "table" then return nil end
    return summary
end

local function serverNow()
    if type(BBB.ServerNow) ~= "function" then return nil end
    local ok, now = pcall(BBB.ServerNow, BBB)
    if ok and type(now) == "number" and now == now and now > 0 then return now end
    return nil
end

--- The seven-day window the top-items rollup covers (spec 06 §9.8 block 4), or nil
--- on a client whose clock cannot be read. Nil means "the whole store", which is the
--- honest degrade: a client that cannot say when today is cannot narrow to a week,
--- and a rollup over everything is a true statement about the player's own rows.
local function itemWindowFilter()
    local now = serverNow()
    if now == nil then return nil end
    return { since = now - ITEM_WINDOW_DAYS * DAY_SECONDS }
end

--- The completeness cell, through the PROMOTED formatter `/bbb characters` and the
--- auction panel already render — one state, one spelling.
local function completenessText(auctions)
    if type(BBB.AuctionCompletenessText) ~= "function" then return nil end
    local ok, text = pcall(BBB.AuctionCompletenessText, BBB, auctions)
    if ok and type(text) == "string" then return text end
    return nil
end

-- ── Building one block ──────────────────────────────────────────────────────

-- The money column's CEILING, measured: the worst case a money cell must hold,
-- 99,999g 99s 99c in table form in the number face (UI.MoneyColumnWidth, spec
-- 2026-09-22 section 2.3). The 92 it replaced cut a thousand-gold figure on a face
-- a little wider than the one it was picked on; 92 is what a catalog that cannot
-- measure keeps. Cached by the widget and dropped on a scale broadcast, so this is a
-- lookup on the reflow path.
local function moneyCeiling()
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, width = pcall(UI.MoneyColumnWidth)
        if ok and type(width) == "number" and width > 0 then return width end
    end
    return 92
end

-- How many lines a block's sentences may fold into before they are cut. Every one of
-- them is measured and stacked, so the only thing a line cap decides is where a
-- sentence stops growing the block: two lines (the widget default) cut the roster's
-- own description, which folds into three at the status column's width.
local NOTE_LINES = 4
local FOOT_LINES = 3

--- A titled panel, a note line, a bounded row pool and two footer lines. Every row
--- carries the same four cells so one clear path serves every block; a block that
--- needs three of them leaves the fourth cleared.
---
--- The row regions are created ON THE PANEL rather than on per-row frames, which is
--- what puts them in the panel's own `_regions` and therefore in front of the
--- derived frame walk every price fence in this program runs.
local function buildBlock(parent, opts)
    local panel = UI.Panel(parent, {
        width = opts.width, height = opts.height, point = opts.point,
    })
    if panel == nil then return nil end
    local pad = themeSpace("md", 8)
    local rowH = themeRow("compact", 18)
    local width = opts.width or COLUMN_WIDTH
    local inner = width - 2 * pad
    -- THE VALUE COLUMN IS DECLARED BY THE BLOCK, not shared by all of them. A money
    -- figure needs the measured money width; a consent lane's answer is the word
    -- "on". Reserving the money width plus the tag width on every block left the sync
    -- lanes 112 units for a label — so "Characters" and "Gold on this computer"
    -- shipped ellipsised on a client whose face runs wider than the one the number was
    -- picked on, with 136 units of empty column beside them (the owner's Forever
    -- screenshot). `reflowBlock` measures each side column and these are CEILINGS.
    local moneyWidth = opts.moneyWidth or moneyCeiling()
    local tagWidth = opts.tagWidth or 44
    panel._pad, panel._inner = pad, inner
    panel._moneyWidth, panel._tagWidth = moneyWidth, tagWidth

    panel.title = UI.Label(panel, {
        font = "head", color = "text.hi", wrap = true, maxLines = 2, width = inner,
        point = { "TOPLEFT", panel, "TOPLEFT", pad, -pad },
    })
    put(panel.title, "SetResolver", opts.titleText)

    panel.note = UI.Label(panel, {
        font = "small", color = "text.low", wrap = true, maxLines = NOTE_LINES,
        width = inner, point = { "TOPLEFT", panel, "TOPLEFT", pad, -(pad + rowH) },
    })

    local rows = opts.rows or 0
    local top = pad + 2 * rowH
    panel.rows = {}
    for i = 1, rows do
        local y = -(top + (i - 1) * rowH)
        local row = {}
        -- A label that runs out of room FOLDS rather than cutting: `reflowBlock` gives
        -- a row whose label will not fit beside its figures a line of its own.
        row.name = UI.Label(panel, {
            font = "body", color = "text.mid", wrap = true, maxLines = 2,
            width = inner - moneyWidth - tagWidth - 4,
            point = { "TOPLEFT", panel, "TOPLEFT", pad, y },
        })
        row.tag = UI.Label(panel, {
            font = "small", color = "text.low", justify = "RIGHT", width = tagWidth,
            point = { "TOPRIGHT", panel, "TOPRIGHT", -(pad + moneyWidth + 2), y },
        })
        row.value = UI.MoneyText(panel, {
            mode = "table", width = moneyWidth,
            point = { "TOPRIGHT", panel, "TOPRIGHT", -pad, y },
        })
        if opts.second then
            -- Quiet by its colour, in the number face like every money cell: table
            -- money sizes its coins to that face, so a smaller face here would draw
            -- serif digits beside coins sized for the column next to it.
            row.second = UI.MoneyText(panel, {
                mode = "table", color = "text.low", width = moneyWidth,
                point = { "TOPRIGHT", panel, "TOPRIGHT",
                    -(pad + moneyWidth + tagWidth + 4), y },
            })
        end
        panel.rows[i] = row
    end

    local footY = -(top + rows * rowH)
    panel.foot = UI.Label(panel, {
        font = "small", color = "text.low", wrap = true, maxLines = FOOT_LINES,
        width = inner - moneyWidth - 4,
        point = { "TOPLEFT", panel, "TOPLEFT", pad, footY },
    })
    panel.footValue = UI.MoneyText(panel, {
        mode = "table", width = moneyWidth,
        point = { "TOPRIGHT", panel, "TOPRIGHT", -pad, footY },
    })
    panel.more = UI.Label(panel, {
        font = "small", color = "text.low", wrap = true, maxLines = FOOT_LINES,
        width = inner, point = { "TOPLEFT", panel, "TOPLEFT", pad, footY - rowH },
    })
    return panel
end

--- The height a block of `rows` rows occupies at BUILD time, before a single string
--- is in it: every region on one theme row, which is the most a block can need
--- before it knows what it will say. `reflowBlock` replaces it with the measurement
--- as soon as the section paints, and the two answer the same number for a block of
--- single-line cells with nothing cleared.
local function blockHeight(rows)
    return themeSpace("md", 8) * 2 + (rows + 4) * themeRow("compact", 18)
end

-- One block, laid out from what it is ACTUALLY showing. Returns the height it needs.
--
-- Every region is placed under the measured bottom of the one before it, and a
-- region carrying no text takes no space at all — which is what collapses a block
-- of eight recent-sale rows to its title and its one sentence on a character who
-- has sold nothing, instead of reserving eight rows of nothing and pushing the
-- panels below it off the window.
local function reflowBlock(panel)
    if type(panel) ~= "table" then return 0 end
    local pad = panel._pad or themeSpace("md", 8)
    local rowH = themeRow("compact", 18)
    -- The width the column geometry assigned the panel, else its MEASURED width
    -- where the client has laid it out, else its declared one: the status column's
    -- panels state a width, and the top-items block in the left column is pinned on
    -- both edges and is as wide as the window makes it.
    local measured = panel._columnWidth or measuredWidth(panel)
    local inner = measured and (measured - 2 * pad) or panel._inner
        or (COLUMN_WIDTH - 2 * pad)
    local money = moneyCeiling()
    local y = pad

    -- A REGION CARRYING NOTHING IS PARKED INSIDE THE BLOCK. It takes no space, but
    -- it keeps whatever anchor it last had, and a cleared row that last stood below
    -- a block that has since shrunk would stand outside it — nothing to draw, but a
    -- box outside its panel all the same, and the layout census cannot tell that
    -- from a real one.
    local function park(region, right)
        if right then return placeRight(region, panel, pad, pad) end
        return place(region, "TOPLEFT", panel, pad, pad)
    end

    -- Every sentence folds at the block's own width, so each is SIZED before it is
    -- measured: a block that moved to the one-column layout is twice as wide as the
    -- one its sentences were built for.
    setWidth(panel.title, inner)
    y = y + textHeight(panel.title, rowH)
    setWidth(panel.note, inner)
    local noteH = textHeight(panel.note, 0)
    if noteH > 0 then
        place(panel.note, "TOPLEFT", panel, pad, y)
        y = y + noteH
    else
        park(panel.note)
    end

    -- THE SIDE COLUMNS TAKE WHAT THEY NEED; THE LABEL COLUMN TAKES THE REST.
    --
    -- Every row used to reserve the money width AND the tag width whatever it was
    -- carrying, so a consent lane answering "on" held 136 of a 252-unit block for two
    -- letters and left its label 112 — enough for "Black market" on the face the
    -- number was picked on, and not enough for "Gold on this computer" on a face that
    -- runs wider. Measured, the same lane takes ~14 units and the label takes 230.
    -- The declared widths survive as CEILINGS: a money cell may not exceed its
    -- column, and no side cell may eat more than a third of the block, so one absurd
    -- string cannot squeeze the labels out.
    local rows = panel.rows or {}
    local valueW, tagW, secondW = 0, 0, 0
    for i = 1, #rows do
        local row = rows[i]
        local w = stringWidth(row.value)
        if w > valueW then valueW = w end
        w = stringWidth(row.tag)
        if w > tagW then tagW = w end
        w = stringWidth(row.second)
        if w > secondW then secondW = w end
    end
    local footWidth = stringWidth(panel.footValue)
    if footWidth > valueW then valueW = footWidth end
    local share = math.floor(inner / 3)
    if valueW > money then valueW = money end
    if secondW > money then secondW = money end
    if tagW > share then tagW = share end
    valueW, tagW, secondW = math.ceil(valueW), math.ceil(tagW), math.ceil(secondW)

    -- ONE ARITHMETIC FOR THE OFFSETS AND THE LABEL'S WIDTH. Each side column is
    -- stated as an INSET from the block's inner right edge, and the label takes
    -- whatever is left of the same running total — so the number the label is sized
    -- to and the place the leftmost figure is anchored at cannot disagree. A column
    -- carrying nothing costs nothing, its separator included; every column that does
    -- carry something stands exactly four units clear of its neighbour.
    local used = 0
    if valueW > 0 then used = valueW + 4 end
    local tagInset = used
    if tagW > 0 then used = used + tagW + 4 end
    local secondInset = used
    if secondW > 0 then used = used + secondW + 4 end
    local nameW = inner - used

    -- A LABEL THAT WILL NOT FIT BESIDE ITS FIGURES TAKES A LINE OF ITS OWN (below),
    -- so the side columns keep the width their figures NEED. They used to give room
    -- back until the label had a third of the block, which cut the figures instead: a
    -- roster row's mail money shipped as "5g 1…" and a recent sale as "Sep 02 · Bolt
    -- of Linen C…" in the owner's own render. What is left of the old rule is the
    -- case where the side columns ALONE outgrow the block — figures that would stand
    -- outside it — and there the room still comes back widest-column-last: the last
    -- cell to lose it is the money figure, the one cell a player reads a number out
    -- of. The insets are re-derived, because a width that changed after the offsets
    -- were taken is two strings drawn through each other.
    if nameW < 0 then
        local owed = -nameW
        local taken = (owed < secondW) and owed or secondW
        secondW, owed = secondW - taken, owed - taken
        taken = (owed < tagW) and owed or tagW
        tagW, owed = tagW - taken, owed - taken
        taken = (owed < valueW) and owed or valueW
        valueW = valueW - taken
        used = 0
        if valueW > 0 then used = valueW + 4 end
        tagInset = used
        if tagW > 0 then used = used + tagW + 4 end
        secondInset = used
        if secondW > 0 then used = used + secondW + 4 end
        nameW = inner - used
    end
    panel._columns = { name = nameW, value = valueW, tag = tagW, second = secondW,
        used = used, inner = inner }

    -- A ROW THAT CARRIES SOMETHING IS NEVER SHORTER THAN A THEME ROW, and the floor
    -- rides on the MEASUREMENT rather than on the answer, because those are two
    -- different facts. `GetStringHeight` is optional on a region and a supported
    -- client answers 0 for a string its layout engine has not folded yet —
    -- Blizzard's own Camelot layout code guards that same call with `math.max(1, ...)`
    -- for this reason. Floored afterwards, such a row measured 0, skipped the whole
    -- placement below, and cost the block nothing: the next row was anchored on top
    -- of it and the player read two characters' gold through each other, which is the
    -- defect this pass exists to end rather than a new way to reach it. Floored
    -- inside the measurement, the row falls back to the theme row the section
    -- assumed before it measured anything, which is the worst case by construction.
    --
    -- An EMPTY cell still measures 0 against any floor (`UI.TextHeight` answers on
    -- the text, not on the minimum), so a cleared row still collapses and a pooled
    -- block still shrinks to what it is carrying.
    --
    -- A ROW WHOSE LABEL WILL NOT FIT BESIDE ITS FIGURES STACKS: the label on a line of
    -- its own at the block's full width (folding to two lines at most), the figures
    -- right-aligned on the line under it. One line or two, and never a cut figure or
    -- a cut name.
    for i = 1, #rows do
        local row = rows[i]
        -- Never NARROWER than one unit: an empty column is empty, not unbounded, and
        -- a region of width 0 is one the client lets run as wide as its text.
        setWidth(row.value, valueW > 1 and valueW or 1)
        setWidth(row.tag, tagW > 1 and tagW or 1)
        setWidth(row.second, secondW > 1 and secondW or 1)
        local figuresH = textHeight(row.value, rowH)
        local secondH = textHeight(row.second, rowH)
        if secondH > figuresH then figuresH = secondH end
        if textHeight(row.tag, rowH) > 0 and figuresH < rowH then figuresH = rowH end
        local labelW = stringWidth(row.name)
        local stacked = labelW > 0 and labelW > nameW
        setWidth(row.name, stacked and inner or (nameW > 1 and nameW or 1))
        local nameH = textHeight(row.name, rowH)
        if nameH <= 0 and figuresH <= 0 then
            park(row.name)
            park(row.value, true)
            park(row.tag, true)
            park(row.second, true)
        elseif stacked then
            place(row.name, "TOPLEFT", panel, pad, y)
            y = y + nameH
            if figuresH > 0 then
                placeRight(row.value, panel, pad, y)
                placeRight(row.tag, panel, pad + tagInset, y)
                placeRight(row.second, panel, pad + secondInset, y)
                y = y + figuresH
            else
                park(row.value, true)
                park(row.tag, true)
                park(row.second, true)
            end
        else
            local h = nameH > figuresH and nameH or figuresH
            place(row.name, "TOPLEFT", panel, pad, y)
            placeRight(row.value, panel, pad, y)
            placeRight(row.tag, panel, pad + tagInset, y)
            placeRight(row.second, panel, pad + secondInset, y)
            y = y + h
        end
    end

    setWidth(panel.foot, inner - valueW - (valueW > 0 and 4 or 0))
    setWidth(panel.footValue, valueW > 1 and valueW or 1)
    local footH = textHeight(panel.foot, 0)
    local footValueH = textHeight(panel.footValue, 0)
    if footValueH > footH then footH = footValueH end
    if footH > 0 then
        place(panel.foot, "TOPLEFT", panel, pad, y)
        placeRight(panel.footValue, panel, pad, y)
        y = y + footH
    else
        park(panel.foot)
        park(panel.footValue, true)
    end

    setWidth(panel.more, inner)
    local moreH = textHeight(panel.more, 0)
    if moreH > 0 then
        place(panel.more, "TOPLEFT", panel, pad, y)
        y = y + moreH
    else
        park(panel.more)
    end

    y = y + pad
    panel._contentHeight = y
    call(panel, "SetHeight", y)
    return y
end

local function clearRow(row)
    clear(row.name)
    clear(row.tag)
    clear(row.value)
    if row.second ~= nil then clear(row.second) end
end

local function clearRows(panel, from)
    for i = from, #panel.rows do clearRow(panel.rows[i]) end
end

--- One money cell with the word that carries its sign beside it, which is how every
--- signed figure on this section is rendered: `BBB:FormatMoney` refuses a negative
--- by contract, so a money string that quietly lost its sign would read as a profit.
local function putSigned(row, copper)
    if type(copper) ~= "number" then
        clear(row.value)
        clear(row.tag)
        return false
    end
    if copper < 0 then
        put(row.value, "SetCopper", -copper)
        put(row.tag, "SetResolver", axisDownText)
        return true
    end
    put(row.value, "SetCopper", copper)
    clear(row.tag)
    return true
end

-- ── Painting the blocks ─────────────────────────────────────────────────────

local function rosterName(entry)
    if entry.realm == nil then return entry.name end
    return entry.name .. " · " .. entry.realm
end

local function paintRoster()
    local panel = view.blocks.gold
    if panel == nil then return false end
    local rows, total = rosterRows()
    view.roster = { roster = #rows, rows = 0, total = total }
    local shown = 0
    for i = 1, #panel.rows do
        local entry = rows[i]
        if entry == nil then
            clearRow(panel.rows[i])
        else
            shown = shown + 1
            local row = panel.rows[i]
            put(row.name, "SetUntrusted", rosterName(entry))
            put(row.tag, "SetUntrusted", ageText(entry.at))
            if entry.gold ~= nil then
                put(row.value, "SetCopper", entry.gold)
            else
                clear(row.value)
            end
            if entry.mail ~= nil then
                put(row.second, "SetCopper", entry.mail)
            else
                clear(row.second)
            end
        end
    end
    view.roster.rows = shown
    if #rows == 0 then
        put(panel.note, "SetResolver", rosterEmptyText)
        clear(panel.foot)
        clear(panel.footValue)
    else
        put(panel.note, "SetResolver", rosterScopeText)
        if total ~= nil then
            put(panel.foot, "SetResolver", rosterTotalText)
            put(panel.footValue, "SetCopper", total)
        else
            clear(panel.foot)
            clear(panel.footValue)
        end
    end
    if #rows > #panel.rows then
        put(panel.more, "SetUntrusted", rosterMoreText(#rows - #panel.rows))
    else
        clear(panel.more)
    end
    return true
end

local function paintAuctions()
    local panel = view.blocks.auctions
    if panel == nil then return false end
    local state, figures = ownAuctions()
    view.auctions = { state = state, captured = figures ~= nil }
    local row = panel.rows[1]
    if state == "client" then
        put(panel.note, "SetResolver", auctionsNoClientText)
    elseif state == "unsupported" then
        put(panel.note, "SetResolver", auctionsUnsupportedText)
    elseif state == "consent" then
        put(panel.note, "SetResolver", auctionsConsentOffText)
    elseif figures == nil then
        put(panel.note, "SetResolver", auctionsPendingText)
    else
        view.auctions.count = figures.count
        view.auctions.asked = figures.asked
        put(panel.note, "SetUntrusted", completenessText(figures.auctions))
    end
    if row ~= nil then
        if figures == nil then
            clearRow(row)
        else
            put(row.name, "SetResolver", auctionsAskedText)
            putSigned(row, figures.asked)
        end
    end
    return true
end

-- A summary of nil is a store the addon could not read (spec section 3.16's error
-- cell), and it says so: "nothing has moved" over an unreadable store is the silent
-- failure invariant 9 forbids.
local function paintItems(summary)
    local panel = view.blocks.items
    if panel == nil then return false end
    local items = summary and summary.items or {}
    view.items = { rows = 0, window = ITEM_WINDOW_DAYS, stored = #items }
    local shown = 0
    for i = 1, #panel.rows do
        local item = items[i]
        if item == nil then
            clearRow(panel.rows[i])
        else
            shown = shown + 1
            put(panel.rows[i].name, "SetUntrusted", item.key)
            putSigned(panel.rows[i], item.net)
        end
    end
    view.items.rows = shown
    if summary == nil then
        put(panel.note, "SetResolver", storeUnreadableText)
    elseif shown == 0 then
        put(panel.note, "SetResolver", itemsEmptyText)
    else
        clear(panel.note)
    end
    return true
end

local function paintRecent(summary)
    local panel = view.blocks.recent
    if panel == nil then return false end
    local rows = summary and summary.rows or {}
    view.recent = { rows = 0, stored = #rows }
    -- NEWEST FIRST: the summary hands rows back oldest first, so the walk runs
    -- backwards rather than sorting a copy of them.
    local shown = 0
    for i = 1, #panel.rows do
        local entry = rows[#rows - i + 1]
        if entry == nil then
            clearRow(panel.rows[i])
        else
            shown = shown + 1
            -- The sale's own moment, on the player's own clock.
            local when = instantDayText(entry.at)
            local what = entry.itemKey
            local text = what
            if when ~= nil and what ~= nil then
                text = when .. " · " .. what
            elseif when ~= nil then
                text = when
            end
            put(panel.rows[i].name, "SetUntrusted", text)
            -- The SIGNED net, which is what says whether a row was a sale or a
            -- purchase. The Ledger section owns the Type vocabulary and this block
            -- does not respell it: one word for one kind, in one place.
            putSigned(panel.rows[i], entry.signedNet)
        end
    end
    view.recent.rows = shown
    if summary == nil then
        put(panel.note, "SetResolver", storeUnreadableText)
    elseif shown == 0 then
        put(panel.note, "SetResolver", recentEmptyText)
    else
        clear(panel.note)
    end
    return true
end

local function paintTasks()
    local panel = view.blocks.tasks
    if panel == nil then return false end
    view.tasks = { status = "none", tasks = 0, next = false }
    local state = nil
    if type(BBB.WorkflowPlanState) == "function" then
        local ok, answer = pcall(BBB.WorkflowPlanState, BBB)
        if ok and type(answer) == "table" then state = answer end
    end
    local status = state and state.status or "none"
    view.tasks.status = status
    local count = tonumber(state and state.taskCount) or 0
    view.tasks.tasks = count
    local row = panel.rows[1]
    if status == "active" then
        put(panel.note, "SetUntrusted", tasksCountText(count))
        local title = nil
        if type(BBB.WorkflowTasks) == "function" then
            local ok, tasks = pcall(BBB.WorkflowTasks, BBB)
            if ok and type(tasks) == "table" and type(tasks[1]) == "table" then
                title = tasks[1].title
            end
        end
        if row ~= nil then
            -- The title is WEBSITE-authored text off disk, so it takes the
            -- sanitizing sink like every other file-borne string on this section.
            if type(title) == "string" then
                view.tasks.next = true
                put(row.name, "SetUntrusted", title)
            else
                clear(row.name)
            end
            clear(row.tag)
            clear(row.value)
        end
    else
        if status == "expired" then
            put(panel.note, "SetResolver", tasksExpiredText)
        elseif status == "clockless" then
            put(panel.note, "SetResolver", tasksNoClockText)
        else
            put(panel.note, "SetResolver", tasksNoneText)
        end
        if row ~= nil then clearRow(row) end
    end
    return true
end

--- The desktop's version, sanitized. FAIL CLOSED where the sanitizer is missing,
--- exactly as `AuctionTab.lua`'s own version cell does: a co-resident addon can
--- overwrite a namespace field, and "the sanitizer is gone" is the one state in
--- which rendering the raw value is worst.
---
--- AND ONLY ONCE THE APP HAS WRITTEN (A3-6). `AppData.lua` is preserved across every
--- addon update, so an install the desktop app never wrote can still be carrying an
--- old packaged placeholder that named `appVersion="0.1.0"` — and this cell rendered
--- it as "desktop app v0.1.0", the app talking to this install, while every consent
--- surface said it had not written yet. The discriminator is Bridge's own
--- `CollectionPolicyUnwritten`; an addon whose Bridge cannot answer renders no
--- version, because a version it cannot vouch for is the claim this gate exists to
--- stop.
local function appVersion()
    local unwritten = BBB.CollectionPolicyUnwritten
    if type(unwritten) ~= "function" then return nil end
    local okPolicy, never = pcall(unwritten, BBB)
    if not okPolicy or never ~= false then return nil end
    local info = BBB.appInfo
    if type(info) ~= "table" then return nil end
    local version = info.appVersion
    if type(version) ~= "string" or version == "" then return nil end
    if type(BBB.SafeEcho) ~= "function" then return nil end
    local ok, safe = pcall(BBB.SafeEcho, version)
    if not ok or type(safe) ~= "string" or safe == "" then return nil end
    return safe
end

local function paintSync()
    local panel = view.blocks.sync
    if panel == nil then return false end
    local on = 0
    for i = 1, #LANES do
        local lane = LANES[i]
        local row = panel.rows[i]
        if row ~= nil then
            put(row.name, "SetResolver", lane.text)
            local granted = false
            local fn = BBB[lane.accessor]
            if type(fn) == "function" then
                local ok, answer = pcall(fn, BBB)
                granted = ok and answer == true
            end
            -- The capability half, asked only where the row declares one and only
            -- where consent is already granted: "you have not switched this on" and
            -- "this client has nowhere to send it" are different facts, and a row that
            -- said `off` for the second was contradicting the roster above it. An
            -- absent or raising predicate leaves the row on its consent answer rather
            -- than inventing a capability verdict.
            local capable = true
            if granted and lane.capability then
                local check = BBB[lane.capability]
                if type(check) == "function" then
                    local ok, answer = pcall(check, BBB)
                    if ok then capable = answer == true end
                end
            end
            if granted and capable then on = on + 1 end
            local tag = laneOffText
            if granted then tag = capable and laneOnText or laneNoLaneText end
            put(row.tag, "SetResolver", tag)
            clear(row.value)
        end
    end
    clearRows(panel, #LANES + 1)
    view.sync = { lanes = #LANES, on = on }

    local state = nil
    if type(BBB.WorkflowPlanState) == "function" then
        local ok, answer = pcall(BBB.WorkflowPlanState, BBB)
        if ok and type(answer) == "table" then state = answer end
    end
    local sequence = tonumber(state and state.planSequence)
    if sequence ~= nil and sequence == math.floor(sequence) then
        view.sync.planSequence = sequence
        local expires = tonumber(state.expiresAt)
        view.sync.expiresAt = expires
        local deadline = expires and instantDayText(expires) or nil
        if deadline ~= nil then
            put(panel.foot, "SetUntrusted", syncPlanText(sequence, deadline))
        else
            put(panel.foot, "SetUntrusted", syncPlanPlainText(sequence))
        end
    else
        put(panel.foot, "SetResolver", syncNoPlanText)
    end
    clear(panel.footValue)

    local version = appVersion()
    view.sync.app = version ~= nil
    if version ~= nil then
        put(panel.more, "SetUntrusted", syncAppText(version))
    else
        put(panel.more, "SetResolver", syncNoAppText)
    end
    return true
end

local function paintScan()
    local panel = view.blocks.scan
    if panel == nil then return false end
    view.scan = { at = nil }
    local at = nil
    if type(BBB.GetLastScanAt) == "function" then
        local ok, answer = pcall(BBB.GetLastScanAt, BBB)
        -- `false` is this accessor's own "unreadable", distinct from nil's "never".
        if ok and type(answer) == "number" then at = answer end
    end
    local text = ageText(at)
    if text ~= nil then
        view.scan.at = at
        put(panel.note, "SetUntrusted", text)
    else
        put(panel.note, "SetResolver", scanNeverText)
    end
    return true
end

--- Every block, from the stores as they read RIGHT NOW. Two ledger walks and no
--- more: the whole-store summary feeds the net trend and the recent rows, and the
--- seven-day one feeds the top-items rollup, which is a different window rather than
--- a subset a caller could take without a second fold.
local function paintBlocks()
    if view.blocks == nil then return false end
    paintRoster()
    paintAuctions()
    local summary = ledgerSummary()
    paintRecent(summary)
    paintItems(ledgerSummary(itemWindowFilter()))
    -- The renderer's own published seam (spec 06 §9.7 property 6), which is how the
    -- blocks half hands the plot the series it computed. A store with no day inside
    -- the window hands over nothing, and the plot says the class is not recorded yet
    -- rather than drawing thirty flat zeros.
    local daily = summary and summary.daily or nil
    view.netDays = (daily and #daily.values) or 0
    -- The net trend's own empty line follows the same fact: an unreadable store is
    -- not a trend that has not arrived yet.
    local net = view.plots.net and view.plots.net.graph or nil
    if net ~= nil then
        net.emptyText = summary == nil and storeUnreadableText or netEmptyText
    end
    BBB:SetDashboardSeries("net", daily)
    paintTasks()
    paintSync()
    paintScan()
    return true
end

-- ── The published surface ───────────────────────────────────────────────────

--- Repaint every plot and every block from the stores as they read RIGHT NOW.
--- Trigger 1: the view was shown. One walk of the gold series per paint, and the
--- two ledger walks `paintBlocks` states.
function BBB:RefreshDashboardView()
    if view.container == nil then return false end
    local gold = view.plots.gold
    if gold ~= nil then gold.series = goldSeries(view.range) end
    paintBlocks()
    return redrawAll()
end

--- Trigger 2: the player pressed a range chip. A PLAYER write, which is what makes
--- the stored choice worth keeping — nothing restores a range through here, and a
--- retired scale id ("hour", "day") is refused: only a stored choice may carry one.
function BBB:SetDashboardRange(id)
    if type(id) ~= "string" or RANGE_BY_ID[id] == nil then return false end
    if view.range == id then return false end
    view.range = id
    storeRange(id)
    local graph = view.plots.gold and view.plots.gold.graph or nil
    if graph ~= nil then graph.rangeId = id end
    if view.chips ~= nil then
        for i = 1, #RANGES do
            local chip = view.chips.buttons[RANGES[i].id]
            if chip ~= nil and type(chip.selection) == "table" then
                pcall(RANGES[i].id == id and chip.selection.Show or chip.selection.Hide,
                    chip.selection)
            end
        end
    end
    self:RefreshDashboardView()
    return true
end

--- Trigger 3: something told the view its series moved. Debounced, because the
--- notice arrives from a capture path that can fire several times in one turn.
---
--- The GOLD series and nothing else: the notice comes from a balance capture, which
--- says nothing about the ledger, so the blocks are left where the last full refresh
--- put them rather than paying for two more walks of the transaction store.
function BBB:NotifyDashboardSeries()
    if view.container == nil then return false end
    local gold = view.plots.gold
    if gold ~= nil then gold.series = goldSeries(view.range) end
    return debounce("series", SERIES_DEBOUNCE)
end

--- The seam the blocks half feeds the net trend through: a bounded array of the
--- player's own daily net, with the bucket the first cell belongs to. It draws on
--- its own pool, so a ceiling measured on one plot says nothing about the other.
function BBB:SetDashboardSeries(id, series)
    local record = view.plots[id]
    if record == nil then return false end
    if type(series) ~= "table" or type(series.values) ~= "table" then
        record.series = nil
    else
        record.series = series
    end
    redrawPlot(record)
    paintAxis(record.graph, record)
    return true
end

--- The section's own frames, for a sibling surface and for the frame walk.
function BBB:DashboardViewFrame()
    return view.container
end

--- The plots this build carries, in the order they are drawn.
function BBB:DashboardPlotIds()
    local out = {}
    for i = 1, #view.order do out[i] = view.order[i] end
    return out
end

--- What one plot's last redraw did. Read by the suite and by `/bbb dashboard`
--- (ES-LED-26); it names no market number and nothing a price could hide in.
function BBB:DashboardPlotState(id)
    local record = view.plots[id]
    if record == nil then return nil end
    local plot = record.frame
    return {
        points = record.points, shown = record.shown, hidden = record.hidden,
        carried = record.carried, redraws = record.redraws,
        min = record.min, max = record.max,
        pool = plot and plot.columns and #plot.columns or 0,
        lines = plot and plot.segments and #plot.segments or 0,
        paint = plot and plot.paintMode or nil,
        -- The plot's own geometry, as the last redraw resolved it. `deferred` is the
        -- state a plot with no room stands in: a chart that could not be drawn is a
        -- different fact from one with nothing to draw, and only one of them comes
        -- back on the next resize.
        width = plot and plot._sizedWidth or nil,
        columnWidth = record.columnWidth,
        deferred = record.deferred == true,
        -- How the window met the width: the buckets drawn, how many of them each
        -- column stands for (1 unless the plot has fewer whole units than buckets),
        -- and whether the first time label gave way to the last.
        buckets = record.buckets or 0,
        perColumn = record.per or 1,
        labelsThinned = record.thinned == true,
    }
end


--- What the cursor is over, or an empty answer when it is over nothing.
function BBB:DashboardHoverState()
    local hover = view.hover
    if type(hover) ~= "table" then return {} end
    return { index = hover.index, copper = hover.copper }
end

--- What the view last read: the range and the row counts. No market figure.
function BBB:DashboardViewState()
    -- `content` is what the last reflow MEASURED the section to need beside what the
    -- shell actually gave it. The scroll fields describe the bounded part below the
    -- fold without publishing any of the money rendered inside it.
    local content = view.content
    return {
        range = view.range,
        plots = #view.order,
        hovering = view.hover ~= nil,
        content = content and {
            left = content.left, right = content.right,
            height = content.height, host = content.host,
            fits = content.host == nil or content.height <= content.host,
            scrollMax = view.scrollMax or 0, scrollOffset = view.scrollOffset or 0,
            columns = content.columns,
        } or nil,
    }
end

--- The gold graph's ranges, in the order the chips offer them.
function BBB:DashboardRangeIds()
    local out = {}
    for i = 1, #RANGES do out[i] = RANGES[i].id end
    return out
end

--- The eight blocks spec 06 §9.8 declares, in its order. DECLARED, not built: a
--- build that cannot carry one still names it, and `BBB:DashboardBlockState` says
--- which of the eight this client actually stands.
function BBB:DashboardBlockIds()
    local out = {}
    for i = 1, #BLOCK_IDS do out[i] = BLOCK_IDS[i] end
    return out
end

--- One block's own read-out, or nil for an id this build does not declare. Read by
--- the suite and by `/bbb dashboard` (ES-LED-26); every figure in it is the player's
--- own money, a count of their own rows or a consent state, and there is nothing a
--- market number could hide in.
function BBB:DashboardBlockState(id)
    if type(id) ~= "string" then return nil end
    local blocks = view.blocks or {}
    if id == "gold" then
        local roster = view.roster or {}
        return {
            present = blocks.gold ~= nil,
            roster = roster.roster or 0, rows = roster.rows or 0,
            total = roster.total,
        }
    elseif id == "auctions" then
        local auctions = view.auctions or {}
        return {
            present = blocks.auctions ~= nil,
            state = auctions.state, captured = auctions.captured == true,
            count = auctions.count, asked = auctions.asked,
        }
    elseif id == "net" then
        return { present = view.plots.net ~= nil, days = view.netDays or 0 }
    elseif id == "items" then
        local items = view.items or {}
        return {
            present = blocks.items ~= nil, rows = items.rows or 0,
            stored = items.stored or 0, window = ITEM_WINDOW_DAYS,
        }
    elseif id == "recent" then
        local recent = view.recent or {}
        return {
            present = blocks.recent ~= nil,
            rows = recent.rows or 0, stored = recent.stored or 0,
        }
    elseif id == "tasks" then
        local tasks = view.tasks or {}
        return {
            present = blocks.tasks ~= nil, status = tasks.status or "none",
            tasks = tasks.tasks or 0, next = tasks.next == true,
        }
    elseif id == "sync" then
        local sync = view.sync or {}
        return {
            present = blocks.sync ~= nil, lanes = sync.lanes or 0, on = sync.on or 0,
            planSequence = sync.planSequence, expiresAt = sync.expiresAt,
            app = sync.app == true,
        }
    elseif id == "scan" then
        return { present = blocks.scan ~= nil, at = view.scan and view.scan.at or nil }
    end
    return nil
end

--- The text one range id renders, or nil for an id this build does not carry.
function BBB:DashboardRangeText(id)
    local range = type(id) == "string" and RANGE_BY_ID[id] or nil
    if range == nil then return nil end
    local ok, text = pcall(range.text)
    if ok and type(text) == "string" then return text end
    return nil
end

-- ── Building the section ────────────────────────────────────────────────────

--- One highlight texture on a frame, painted from the theme and hidden. Every step
--- is feature-detected and pcall'd: `CreateTexture` is a client call like any other
--- and a client that refuses it must cost the highlight, not the section.
local function fillTexture(frame, token, alpha)
    if type(frame) ~= "table" or type(frame.CreateTexture) ~= "function" then
        return nil
    end
    local ok, texture = pcall(frame.CreateTexture, frame, nil, "BACKGROUND")
    if not ok or type(texture) ~= "table" then return nil end
    local r, g, b, a = themeColor(token)
    if r ~= nil then
        local mode = type(texture.SetColorTexture) == "function" and "color" or "vertex"
        paintRegion(texture, mode, r, g, b, alpha or a)
    end
    pcall(texture.Hide, texture)
    return texture
end

local function buildChips(graph, top)
    local chips = UI.Frame(graph, {
        height = themeRow("nav", 24),
        point = { { "TOPLEFT", graph, "TOPLEFT", 0, -top },
            { "TOPRIGHT", graph, "TOPRIGHT", 0, -top } },
    })
    if chips == nil then return nil end
    chips.buttons = {}
    local gap = themeSpace("sm", 4)
    -- The BUILD width, which `layoutChips` replaces with each caption's own on the
    -- first reflow: four chips at the 96 units two used to take are wider than the
    -- gold panel at the narrowest two-column window.
    local width = CHIP_MIN_WIDTH
    for i = 1, #RANGES do
        local spec = RANGES[i]
        local chip = UI.Button(chips, {
            kind = "ghost", width = width, height = themeRow("nav", 24),
            point = { "TOPLEFT", chips, "TOPLEFT", (i - 1) * (width + gap), 0 },
            onClick = function() BBB:SetDashboardRange(spec.id) end,
        })
        if chip ~= nil then
            -- The caption is a LABEL child with its own resolver rather than the
            -- button's own `(key, fallback)` opts, which is `UI/Window.lua`'s nav-row
            -- pattern: a key handed through an opts field is invisible to the locale
            -- scanner and would ship orphaned with its fallback unchecked.
            chip.text = UI.Label(chip, {
                font = "body", color = "text.hi", justify = "CENTER", width = width,
                point = { "CENTER", chip, "CENTER", 0, 0 },
            })
            put(chip.text, "SetResolver", spec.text)
            chip.selection = fillTexture(chip, "bg.active", nil)
            if chip.selection ~= nil then
                pcall(chip.selection.SetAllPoints, chip.selection, chip)
                if spec.id == view.range then
                    pcall(chip.selection.Show, chip.selection)
                end
            end
            chips.buttons[spec.id] = chip
            -- A HANDLE on the frame as well as in the array, so the derived frame
            -- walk reaches the chip's caption: the walk follows non-underscore keys
            -- and an array under `buttons` is one table too deep for it.
            chips["range" .. i] = chip
        end
    end
    return chips
end

--- One graph: a titled panel holding the plot, its axis, its time labels, its hover
--- overlay and the sentence it shows when there is nothing to draw.
local function buildGraph(container, opts)
    local graph = UI.Panel(container, {
        width = opts.width, height = opts.height,
        point = opts.point,
    })
    if graph == nil then return nil end
    graph.plotId = opts.id
    graph.rangeId = view.range
    graph.emptyText = opts.emptyText

    local pad = themeSpace("md", 8)
    local rowH = themeRow("compact", 18)

    graph.title = UI.Label(graph, {
        font = "head", color = "text.hi",
        point = { "TOPLEFT", graph, "TOPLEFT", pad, -pad },
    })
    put(graph.title, "SetResolver", opts.titleText)

    local top = pad + rowH + (opts.headerRows or 0) * themeRow("nav", 24)

    -- The three axis rows, each a magnitude plus the word that carries its sign. The
    -- magnitude column is the MEASURED money width (table money, spec section 2.3):
    -- a hand-typed 96 cut a thousand-gold balance on a face a little wider than the
    -- one it was picked on.
    local axisWidth = moneyCeiling()
    for i = 1, #AXIS_NAMES do
        local y = -(top + (i - 1) * rowH)
        graph["axis" .. AXIS_NAMES[i]] = UI.MoneyText(graph, {
            mode = "table", width = axisWidth, justify = "RIGHT",
            point = { "TOPLEFT", graph, "TOPLEFT", pad, y },
        })
        graph["axis" .. AXIS_NAMES[i] .. "Sign"] = UI.Label(graph, {
            font = "small", color = "text.low", width = AXIS_SIGN_WIDTH,
            point = { "TOPLEFT", graph, "TOPLEFT", pad + axisWidth + 2, y },
        })
    end

    -- The gutters the plot stands between, recorded so the reflow can hand the plot
    -- the width the panel actually has rather than the constant it was built at.
    graph._axisWidth = axisWidth
    graph._plotGutter = axisGutter(pad, axisWidth)
    graph.plot = buildPlot(graph, {
        width = opts.plotWidth or PLOT_WIDTH, height = PLOT_HEIGHT,
        color = opts.color, columns = opts.columns,
        leftInset = graph._plotGutter, rightInset = pad,
        point = { "TOPLEFT", graph, "TOPLEFT", graph._plotGutter, -top },
    })

    -- The hover overlay: one mouse-enabled frame over the plot, carrying the
    -- highlight and nothing else. It is a SEPARATE frame so the plot's own widget
    -- tally is the column pool and nothing but the column pool, which is what makes
    -- the zero-creation assertion readable.
    if graph.plot ~= nil then
        -- Pinned by SetAllPoints ALONE: a single point set first and then covered by
        -- SetAllPoints is one frame placed two ways, and which of the two a reader
        -- takes depends on which it asks first.
        graph.hover = UI.Frame(graph, {})
        if graph.hover ~= nil then
            call(graph.hover, "SetAllPoints", graph.plot)
            call(graph.hover, "EnableMouse", true)
            graph.hover.graph = graph
            graph.highlight = fillTexture(graph.hover, "bg.active", 0.5)
            call(graph.hover, "SetScript", "OnEnter", hoverEnter)
            call(graph.hover, "SetScript", "OnLeave", hoverLeave)
        end
    end

    local below = top + PLOT_HEIGHT + 4
    graph.timeFirst = UI.Label(graph, {
        font = "small", color = "text.low", width = 96,
        point = { "TOPLEFT", graph, "TOPLEFT", pad + axisWidth + 48, -below },
    })
    graph.timeLast = UI.Label(graph, {
        font = "small", color = "text.low", justify = "RIGHT", width = 96,
        point = { "TOPRIGHT", graph, "TOPRIGHT", -pad, -below },
    })
    graph.hoverWhen = UI.Label(graph, {
        font = "small", color = "text.mid", width = 120,
        point = { "TOPLEFT", graph, "TOPLEFT", pad, -(below + rowH) },
    })
    graph.hoverValue = UI.MoneyText(graph, {
        mode = "table", width = axisWidth, justify = "LEFT",
        point = { "TOPLEFT", graph, "TOPLEFT", pad + 124, -(below + rowH) },
    })
    graph.empty = UI.Label(graph, {
        font = "small", color = "text.low", wrap = true, maxLines = FOOT_LINES,
        point = { { "TOPLEFT", graph, "TOPLEFT", pad, -(below + 2 * rowH) },
            { "TOPRIGHT", graph, "TOPRIGHT", -pad, -(below + 2 * rowH) } },
    })
    if opts.rider then
        graph.rider = UI.Label(graph, {
            font = "small", color = "text.low", wrap = true, maxLines = FOOT_LINES,
            point = { { "TOPLEFT", graph, "TOPLEFT", pad, -(below + 3 * rowH) },
                { "TOPRIGHT", graph, "TOPRIGHT", -pad, -(below + 3 * rowH) } },
        })
    end
    return graph
end

-- The axis column follows the measured money width, which a scale broadcast can
-- move (the legibility floor may raise the number face). Latched: a redraw whose
-- width did not move touches nothing, and one whose width did re-sizes the three
-- figures and moves the plot's gutter BEFORE the plot draws, so the columns and the
-- axis beside them are measured against one width.
refreshAxisColumn = function(graph)
    if type(graph) ~= "table" then return false end
    local width = moneyCeiling()
    if graph._axisWidth == width then return false end
    local pad = themeSpace("md", 8)
    graph._axisWidth = width
    graph._plotGutter = axisGutter(pad, width)
    for i = 1, #AXIS_NAMES do
        setWidth(graph["axis" .. AXIS_NAMES[i]], width)
    end
    setWidth(graph.hoverValue, width)
    if type(graph.plot) == "table" then graph.plot._leftInset = graph._plotGutter end
    return true
end

-- One graph, laid out from what it is showing. Returns the height it needs.
--
-- Two things move that the build could not know. The RIDER and the empty sentence
-- wrap, so the panel's own bottom is wherever they end — at the shipped step
-- arithmetic the rider's second line ran straight through the panel's bottom border.
-- And the THREE AXIS ROWS belong beside the values they name: stacked one theme row
-- apart from the plot's top they sat bunched in its upper third, which reads as
-- three numbers in a corner rather than as a scale (both visible in the owner's
-- Forever screenshot). Max sits at the plot's top edge, Min at its bottom, Mid
-- halfway between, all derived from the plot's own measured height.
local function reflowGraph(graph)
    if type(graph) ~= "table" then return 0 end
    local pad = themeSpace("md", 8)
    local rowH = themeRow("compact", 18)
    local gutter = graph._plotGutter or (pad + 96 + 48)
    local axisWidth = graph._axisWidth or 96
    local y = pad

    y = y + textHeight(graph.title, rowH)
    if graph.ranges ~= nil then
        placeSpan(graph.ranges, graph, 0, 0, y)
        layoutChips(graph.ranges)
        y = y + themeRow("nav", 24)
    end

    local plotTop = y
    local plotHeight = PLOT_HEIGHT
    local ok, measured = call(graph.plot, "GetHeight")
    if ok and type(measured) == "number" and measured > 0 then plotHeight = measured end
    place(graph.plot, "TOPLEFT", graph, gutter, plotTop)

    local axisRows = {
        { "axisMax", plotTop },
        { "axisMid", plotTop + math.floor((plotHeight - rowH) / 2) },
        { "axisMin", plotTop + plotHeight - rowH },
    }
    for i = 1, #axisRows do
        local name, at = axisRows[i][1], axisRows[i][2]
        if at < plotTop then at = plotTop end
        place(graph[name], "TOPLEFT", graph, pad, at)
        place(graph[name .. "Sign"], "TOPLEFT", graph, pad + axisWidth + 2, at)
    end

    y = plotTop + plotHeight + 4
    place(graph.timeFirst, "TOPLEFT", graph, gutter, y)
    placeRight(graph.timeLast, graph, pad, y)
    y = y + rowH
    place(graph.hoverWhen, "TOPLEFT", graph, pad, y)
    place(graph.hoverValue, "TOPLEFT", graph, pad + 124, y)
    y = y + rowH

    local emptyHeight = textHeight(graph.empty, 0)
    if emptyHeight > 0 then
        placeSpan(graph.empty, graph, pad, pad, y)
        y = y + emptyHeight
    end
    local riderHeight = textHeight(graph.rider, 0)
    if riderHeight > 0 then
        placeSpan(graph.rider, graph, pad, pad, y)
        y = y + riderHeight
    end

    y = y + pad
    graph._contentHeight = y
    call(graph, "SetHeight", y)
    return y
end

--- The six panels that stack down the right-hand column, built ONCE. The seventh
--- panel — the top-items rollup — is built beside the plots in the LEFT column by
--- `buildSection`, because it is the one block that reads as a continuation of the
--- money trend above it rather than as a status card.
---
--- The pixel FIT of this column is not asserted anywhere and cannot be: a Lua
--- harness has no layout engine. What is asserted is the structure — every widget
--- built once, every block reachable by the frame walk — plus the STACK, which is
--- arithmetic over measured heights and is a thing a harness can hold. The
--- appearance stays the owner's in-client checklist.
local function buildBlocks(container)
    view.blocks = {}
    view.column = {}
    local gap = themeSpace("sm", 4)
    local y = 0

    local function stack(id, opts)
        opts.width = COLUMN_WIDTH
        opts.height = blockHeight(opts.rows or 0)
        opts.point = { "TOPRIGHT", container, "TOPRIGHT", 0, -y }
        local panel = buildBlock(container, opts)
        if panel == nil then return nil end
        view.blocks[id] = panel
        -- The stacking ORDER, recorded as it is built: the reflow re-stacks this
        -- column from measured heights and must walk it in the same order, and a
        -- second hand-kept list is a second place for the order to be wrong.
        view.column[#view.column + 1] = id
        -- A HANDLE on the container, which is what puts the block in front of the
        -- derived frame walk every price fence in this program runs: a panel
        -- reachable only through `view` would be invisible to the fence that exists
        -- to read it.
        container[id .. "Block"] = panel
        y = y + opts.height + gap
        return panel
    end

    stack("gold", { titleText = rosterTitleText, rows = ROSTER_ROWS, second = true })
    stack("auctions", { titleText = auctionsTitleText, rows = 1 })
    stack("recent", { titleText = recentTitleText, rows = RECENT_ROWS })
    stack("tasks", { titleText = tasksTitleText, rows = 1 })
    stack("sync", { titleText = syncTitleText, rows = #LANES })
    -- Spec 06 §9.8 block 8: "present only where `Scanner.lua` is loaded". Derived
    -- from the collector's own published accessor, so the block is absent on
    -- Retail without this file naming a single flavour.
    if type(BBB.GetLastScanAt) == "function" then
        stack("scan", { titleText = scanTitleText, rows = 0 })
    end
    return true
end

-- Held by this file, because the broadcast registry holds its listeners weakly. One
-- redraw per broadcast however many kinds arrive together.
local themeListener = {
    OnThemeChanged = function()
        if view.container == nil then return end
        debounce("theme", 0)
    end,
}

local function buildSection(container, win)
    view.container, view.window = container, win
    -- A new container has heard nothing yet, whatever the last one was handed.
    view.heardWidth, view.heardHeight = nil, nil
    view.scrollFrame, view.scrollCanvas, view.scrollBar = nil, nil, nil
    view.scrollCanvasWidth, view.scrollCanvasHeight = nil, nil
    view.scrollMax, view.scrollOffset = 0, nil
    view.columns = nil
    view.range = storedRange()
    view.plots = {}
    view.order = {}
    view.pending = {}
    view.hover = nil
    view.blocks = nil
    view.roster, view.auctions, view.items = nil, nil, nil
    view.recent, view.tasks, view.sync, view.scan = nil, nil, nil, nil
    view.netDays = 0
    if not widgetsReady() then return true end

    -- The shell owns `container`; this section owns the clipping frame inside it.
    -- Building the existing tree on one scroll child keeps every block together, so
    -- a short window reveals the same measured stack instead of painting its tail
    -- over the game world. ScrollFrame predates every supported client. The guarded
    -- fallback keeps the former direct layout if a client refuses that frame type or
    -- its two essential methods.
    local surface = container
    -- THE SCROLLBAR'S BAND is the well's right edge (spec section 3.1: a 12-unit
    -- UI.ScrollBar at the well's right edge), reserved whether or not the bar shows,
    -- so the section's columns do not jump when its content outgrows the well.
    local band = type(UI.ScrollBar) == "function"
        and (tonumber(UI.SCROLLBAR_WIDTH) or 12) or 0
    local scroll = UI.Frame(container, {
        kind = "ScrollFrame",
        point = {
            { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", -band, 0 },
        },
    })
    local canvas = scroll and UI.Frame(scroll, {
        point = { "TOPLEFT", scroll, "TOPLEFT", 0, 0 },
    }) or nil
    if scroll ~= nil and canvas ~= nil
        and type(scroll.SetScrollChild) == "function"
        and type(scroll.SetVerticalScroll) == "function"
        and call(scroll, "SetScrollChild", canvas) then
        surface = canvas
        view.scrollFrame, view.scrollCanvas = scroll, canvas
        container.scrollFrame, container.scrollCanvas = scroll, canvas
        scroll.scrollCanvas = canvas
        -- A ScrollFrame clips its scroll child on every client; saying so where the
        -- client publishes the call is what lets the layout census see it.
        call(scroll, "SetClipsChildren", true)
        -- The bar a player can see and drag (A8-13's twin on this section): the wheel
        -- was the only way down, and nothing said there WAS a down. Its units are
        -- pixels, its drag is the client's own Slider, and it installs no OnUpdate.
        if band > 0 then
            view.scrollBar = UI.ScrollBar(container, {
                width = band,
                point = { { "TOPRIGHT", container, "TOPRIGHT", 0, 0 },
                    { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
                onChange = function(offset) setScrollOffset(offset) end,
            })
            container.scrollBar = view.scrollBar
        end
        sizeScrollCanvas()
        call(scroll, "EnableMouseWheel", true)
        call(scroll, "SetScript", "OnMouseWheel", function(_, delta)
            local step = themeRow("nav", 24) * SCROLL_WHEEL_ROWS
            setScrollOffset((view.scrollOffset or 0) - (tonumber(delta) or 0) * step)
        end)
    else
        call(scroll, "Hide")
        call(canvas, "Hide")
    end

    -- The section is TWO COLUMNS from ES-LED-25 on: the money that moves over time
    -- on the left (the heading, the two plots and the seven-day rollup under them)
    -- and the status cards on the right. The graphs keep the handles and the
    -- structure the renderer half gave them and gain one thing — a right INSET, so
    -- the column beside them has somewhere to stand.
    local rightInset = COLUMN_WIDTH + themeSpace("md", 8)
    view.rightInset = rightInset

    surface.heading = UI.Label(surface, {
        font = "head", color = "text.hi",
        point = { "TOPLEFT", surface, "TOPLEFT", 0, 0 },
    })
    put(surface.heading, "SetResolver", goldTitleText)

    surface.scope = UI.Label(surface, {
        font = "small", color = "text.mid", wrap = true, maxLines = FOOT_LINES,
        point = { { "TOPLEFT", surface, "TOPLEFT", 0, -themeRow("nav", 24) },
            { "TOPRIGHT", surface, "TOPRIGHT", -rightInset, -themeRow("nav", 24) } },
    })
    put(surface.scope, "SetResolver", scopeText)

    local top = 3 * themeRow("nav", 24)
    surface.graph = buildGraph(surface, {
        id = "gold", titleText = goldTitleText, emptyText = goldEmptyText,
        color = "accent", rider = true, headerRows = 1, columns = GOLD_PLOT_COLUMNS,
        height = PLOT_HEIGHT + 8 * themeRow("compact", 18),
        point = { { "TOPLEFT", surface, "TOPLEFT", 0, -top },
            { "TOPRIGHT", surface, "TOPRIGHT", -rightInset, -top } },
    })
    if surface.graph ~= nil then
        surface.graph.ranges = buildChips(surface.graph, themeSpace("md", 8)
            + themeRow("compact", 18))
        view.chips = surface.graph.ranges
        local record = newPlotRecord("gold", surface.graph.plot)
        record.graph = surface.graph
        view.plots.gold = record
        view.order[#view.order + 1] = "gold"
    end

    local netTop = top + PLOT_HEIGHT + 9 * themeRow("compact", 18)
    surface.netGraph = buildGraph(surface, {
        id = "net", titleText = netTitleText, emptyText = netEmptyText,
        color = "accent.dim", headerRows = 0, columns = NET_PLOT_COLUMNS,
        height = PLOT_HEIGHT + 6 * themeRow("compact", 18),
        point = { { "TOPLEFT", surface, "TOPLEFT", 0, -netTop },
            { "TOPRIGHT", surface, "TOPRIGHT", -rightInset, -netTop } },
    })
    if surface.netGraph ~= nil then
        local record = newPlotRecord("net", surface.netGraph.plot)
        record.graph = surface.netGraph
        view.plots.net = record
        view.order[#view.order + 1] = "net"
    end

    -- Block 4 sits under the trend it drills into rather than in the status column:
    -- "which items made that line" is the next question the net trend raises, and
    -- an answer three cards away in another column is an answer nobody connects.
    local itemsTop = netTop + PLOT_HEIGHT + 7 * themeRow("compact", 18)
    local items = buildBlock(surface, {
        titleText = itemsTitleText, rows = ITEM_ROWS,
        width = PLOT_WIDTH + 96, height = blockHeight(ITEM_ROWS),
        point = { { "TOPLEFT", surface, "TOPLEFT", 0, -itemsTop },
            { "TOPRIGHT", surface, "TOPRIGHT", -rightInset, -itemsTop } },
    })

    buildBlocks(surface)
    if items ~= nil then
        view.blocks.items = items
        surface.itemsBlock = items
    end

    -- Preserve the section's published handles while the real parent of every
    -- region is the scroll canvas. Sibling surfaces and the derived frame walks can
    -- keep treating DashboardViewFrame() as the shell-owned section root.
    container.heading, container.scope = surface.heading, surface.scope
    container.graph, container.netGraph = surface.graph, surface.netGraph
    container.itemsBlock = surface.itemsBlock
    for i = 1, #BLOCK_IDS do
        local id = BLOCK_IDS[i]
        container[id .. "Block"] = surface[id .. "Block"]
    end

    -- TRIGGER 4 LIVES ON THE CONTAINER, and the plot's own copy below it cannot
    -- replace it. The container is pinned on all four corners of the shell's content
    -- well, which is pinned inside the window, so it is the one frame in this section
    -- whose size actually follows the player's drag. The plot's `OnSizeChanged` fires
    -- only when the PLOT's size changes — and since the reflow is what sets that
    -- width, the plot's handler is an echo of a pass that has already run, never the
    -- thing that starts one. Without this the whole section kept the geometry of the
    -- window width it was built at: a player who widened the window got a chart still
    -- drawn for the narrow one, and the panel rows still folded at the old column.
    --
    -- Debounced on the same slot as the plot's, because the client fires this on
    -- every pixel of a drag and the two must collapse into ONE repaint.
    --
    -- The size it is handed is KEPT, and the reflow lays out to it (`wellWidth`,
    -- `wellHeight`): the handler runs ahead of the layout pass GetWidth answers from.
    -- A call handed nothing usable forgets it, so the reflow measures instead.
    call(container, "SetScript", "OnSizeChanged", function(_, width, height)
        if view.container ~= container then return end
        view.heardWidth, view.heardHeight = heardSide(width), heardSide(height)
        sizeScrollCanvas(width)
        debounce("resize", RESIZE_DEBOUNCE)
    end)
    -- THE THEME BROADCAST (A8-17): a scale change re-dresses every font and moves the
    -- measured money width, so the section redraws and re-measures itself rather
    -- than keeping the geometry of the face it was built in until a /reload.
    if type(UI.OnThemeChange) == "function" then
        pcall(UI.OnThemeChange, themeListener)
    end
    return true
end

-- ── The section's own reflow ────────────────────────────────────────────────
--
-- The assignment of the forward declaration above `redrawAll`. It runs at the end of
-- EVERY redraw, because the redraw is what writes the strings whose heights decide
-- where the next region goes, and it is arithmetic over measurements — no widget is
-- created, no table is built inside a loop, and a region already where the
-- measurement puts it is not re-anchored at all.
--
-- It also RECORDS what the section needs. `view.content` is the taller of the two
-- columns, and `BBB:DashboardContentHeight` publishes it: the shell's window carries
-- a fixed content host, so a section that needs more than the host has is the one
-- fact a player can see (their panels drawn over the game world) and the surface
-- could not state.
-- ONE COLUMN UNDER 600 (spec section 3.1): the status blocks stand under the money
-- column, each as wide as the canvas. Where the client has not said how wide the
-- well is, the section keeps the two columns it ships at. Every panel's width is
-- STATED where it is known: the panels are pinned on both edges and follow the
-- canvas on a client, and stating it as well is what lets every sentence and plot
-- inside them be sized before it is measured. Latched, so a steady redraw moves
-- nothing. Answers the geometry the reflow places by.
sizeColumns = function()
    local container = view.container
    if type(container) ~= "table" then return nil end
    local surface = view.scrollCanvas or container
    local well = wellWidth()
    sizeScrollCanvas(well)
    local pad = themeSpace("md", 8)
    local oneColumn = well ~= nil and well < ONE_COLUMN_BELOW
    view.columns = oneColumn and 1 or 2
    local canvasW = well and (well - scrollbarBand()) or nil
    local inset = oneColumn and 0 or (view.rightInset or (COLUMN_WIDTH + pad))
    local leftW = canvasW and (canvasW - inset) or nil
    -- Each panel's ASSIGNED width is recorded as well as stated: the plots and the
    -- block reflow read it ahead of a measurement, because a panel's anchors move in
    -- the reflow that runs after the plots have drawn.
    local items = view.blocks and view.blocks.items or nil
    for _, panel in ipairs(LEFT_PANELS) do
        local region = panel == "items" and items or surface[panel]
        if type(region) == "table" then
            region._columnWidth = leftW
            if leftW ~= nil then setWidth(region, leftW) end
        end
    end
    local order = view.column or {}
    for i = 1, #order do
        local panel = view.blocks and view.blocks[order[i]] or nil
        if panel ~= nil then
            if not oneColumn then
                panel._columnWidth = COLUMN_WIDTH
                setWidth(panel, COLUMN_WIDTH)
            else
                panel._columnWidth = canvasW
                if canvasW ~= nil then setWidth(panel, canvasW) end
            end
        end
    end
    return oneColumn, inset
end

reflowSection = function()
    local container = view.container
    if type(container) ~= "table" then return false end
    local surface = view.scrollCanvas or container
    local oneColumn, inset = sizeColumns()
    local gap = themeSpace("sm", 4)
    local navH = themeRow("nav", 24)

    local left = 0
    left = left + textHeight(surface.heading, navH)
    local scopeHeight = textHeight(surface.scope, 0)
    if scopeHeight > 0 then
        placeSpan(surface.scope, surface, 0, inset, left)
        left = left + scopeHeight
    end
    left = left + gap

    if surface.graph ~= nil then
        placeSpan(surface.graph, surface, 0, inset, left)
        left = left + reflowGraph(surface.graph) + gap
    end
    if surface.netGraph ~= nil then
        placeSpan(surface.netGraph, surface, 0, inset, left)
        left = left + reflowGraph(surface.netGraph) + gap
    end
    local items = view.blocks and view.blocks.items or nil
    if items ~= nil then
        placeSpan(items, surface, 0, inset, left)
        left = left + reflowBlock(items) + gap
    end
    if left > 0 then left = left - gap end

    local columnTop = oneColumn and (left + gap) or 0
    local y = columnTop
    local order = view.column or {}
    for i = 1, #order do
        local panel = view.blocks and view.blocks[order[i]] or nil
        if panel ~= nil then
            if oneColumn then
                placeSpan(panel, surface, 0, 0, y)
            else
                place(panel, "TOPRIGHT", surface, 0, y)
            end
            y = y + reflowBlock(panel) + gap
        end
    end
    local right = y - columnTop
    if right > 0 then right = right - gap end

    local height
    if oneColumn then
        height = right > 0 and (columnTop + right) or left
    else
        height = left > right and left or right
    end
    local host = wellHeight()
    local canvasHeight = height
    if host ~= nil and host > canvasHeight then canvasHeight = host end
    if view.scrollCanvas ~= nil and view.scrollCanvasHeight ~= canvasHeight
        and call(view.scrollCanvas, "SetHeight", canvasHeight) then
        view.scrollCanvasHeight = canvasHeight
    end
    view.scrollMax = (view.scrollFrame ~= nil and host ~= nil and height > host)
        and (height - host) or 0
    -- The scrollbar speaks the section's pixels: the content against the well, and
    -- it hides itself while everything fits.
    local bar = view.scrollBar
    if bar ~= nil then
        if host ~= nil then
            pcall(bar.SetTrackHeight, bar, host)
            pcall(bar.SetRange, bar, math.floor(height + 0.5), math.floor(host))
        else
            pcall(bar.SetRange, bar, 0, 0)
        end
    end
    setScrollOffset(view.scrollOffset or 0)
    view.content = {
        left = left, right = right, height = height, host = host,
        scrollMax = view.scrollMax, scrollOffset = view.scrollOffset or 0,
        columns = view.columns,
    }
    return true
end

-- ── The registration seam ───────────────────────────────────────────────────
--
-- File scope, the way `UI/ViewLedger.lua` registers: the seam is order-tolerant in
-- both directions, so a registration made before the player ever opens the window is
-- held and applied on the selection that builds the host. It answers nil under the
-- shell's kill switch and false on an entry it cannot use; neither raises and
-- neither is worth a chat line.
local entry = {}

entry.build = function(container, win)
    return buildSection(container, win)
end

local function pinState(variant)
    local win = view.window
    if win == nil or type(win.SetSectionState) ~= "function" then return false end
    local ok, pinned = pcall(win.SetSectionState, win, SECTION_ID, variant)
    return ok and pinned or false
end

entry.activate = function()
    -- A client whose widget catalog refused to build the plot. An empty pane here
    -- would read as "you have no gold history", which is the silent failure
    -- invariant 9 forbids; the shell's own refusal state says what happened.
    if view.plots.gold == nil or view.plots.gold.frame == nil then
        pinState("error")
        return false
    end
    return BBB:RefreshDashboardView()
end

entry.deactivate = function()
    -- The hover's tick comes down with the section. A script left installed on a
    -- hidden frame is exactly the idle timer this file's rule 3 forbids.
    local graph = view.plots.gold and view.plots.gold.graph or nil
    if graph ~= nil and graph.hover ~= nil then hoverLeave(graph.hover) end
    return true
end

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end
