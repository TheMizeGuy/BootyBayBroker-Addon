-- UI/ViewDashboard.lua — the shell's Dashboard section: what a player sees first
-- when they open the window, redesigned for the local-first overhaul (owner
-- 2026-09-25: "the dashbaord looks like shit needs a huge quality upgrade").
--
-- THE PAGE, top to bottom, all of it driven by one range (1, 3, 7 or 30 days) and
-- one scope (every character on this game version, or one of them):
--
--   header      "Dashboard", the four range chips and the scope picker
--   KPI strip   gold now · change over the range · profit · item value
--   gold        the balance over the range: an area with its top edge, gridlines
--               at whole-gold marks, time labels and a hover readout
--   flow | top  sales up and spending down from a zero line, the range's sold,
--               spent and fees under it | the items that made the most
--   recent      the newest sales and purchases, with the item's own icon
--   auctions | to do | prices and sync
--   characters  every character's gold, mailbox gold, item value and when it was
--               last seen; a row's hover names each part's age
--
-- IT RENDERS ONE MODEL. Every figure comes from `BBB:DashboardModel` (Dashboard.lua),
-- the same read `/bbb dashboard` prints, so chat and window cannot disagree. This
-- file draws; it reads no store of its own.
--
-- PRICES, AND ONLY FOR WHAT THE PLAYER HOLDS (owner decision 2 of 2026-09-25). The
-- item value, the characters' item column and the largest holdings come through the
-- quote reads the model makes (`BBB:ValueItemCounts`, `BBB:ItemUnitValue`), each
-- figure beside its source and age (`BBB:PriceAgeText`). While those figures are on
-- screen one retraction is armed at the price window's end (`UI.ArmPriceRetraction`),
-- which repaints rather than blanks, and the kill switch empties them at the next
-- paint. Gold, profit, the ledger lines and the characters' balances are the player's
-- own money and read no price at all. The file names no reader below the quote tier
-- (tests/support/price_fence.lua).
--
-- FOUR PROPERTIES THE PREVIOUS PAGE EARNED AND THIS ONE KEEPS:
--
--   1. EVERY WIDGET IS BUILT ONCE. Pools are sized at build (the week of hours is 168
--      columns, the widest a chart draws) and a paint only writes into them. WoW
--      frames cannot be destroyed, so a pool that grew with the data would be a leak.
--   2. NOTHING TICKS UNLESS THE CURSOR IS OVER A CHART. The hover installs OnUpdate
--      on enter and takes it down on leave; every repaint is an event or a press.
--   3. A GAP IS NOT A ZERO. A bucket nobody observed draws nothing, and an absence
--      is a sentence, never a 0 that reads like a fact.
--   4. EVERY CLIENT CALL IS FEATURE-DETECTED AND PCALL'D, and the optional ones
--      degrade locally: no `CreateLine` draws the edge as caps on the columns, no
--      `SetColorTexture` paints through the vertex colour, no cursor arms no hover.
--
-- Handles are kept on the canvas AND mirrored on the container (non-underscore keys),
-- which is what puts every region in front of the derived frame walk the price fence
-- runs: a region reachable only through a closure is invisible to it.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION at load and resolved at CALL time: every `UI/*.lua` loads
-- before `Locales\enUS.lua`, so a string captured here would be nil for the session.
local label = BBB.LocaleLabel

local SECTION_ID = "dashboard"

-- ── Geometry ────────────────────────────────────────────────────────────────

local GAP = 8            -- between cards
local PAD = 10           -- inside a card
local HEADER_H = 26
local KPI_H = 74
local TITLE_H = 18
local ROW_H = 20
local LINE_H = 18
local GOLD_PLOT_H = 128
local FLOW_PLOT_H = 96
local XLABEL_H = 16
-- The flow card: its plot, the time labels under it, then Sold / Spent / Fees.
local PAIR_H = PAD + TITLE_H + 6 + FLOW_PLOT_H + 4 + 3 * LINE_H + 4 + PAD
local GOLD_H = PAD + TITLE_H + 6 + GOLD_PLOT_H + 4 + XLABEL_H + PAD
local RECENT_ROWS = 6
local TOP_ROWS = 5
local TODO_ROWS = 5
local CHAR_ROWS = 10
local SCOPE_ROWS = 16
local TRIO_LINES = 4
local TRIO_H = PAD + TITLE_H + 8 + TODO_ROWS * ROW_H + LINE_H + PAD
-- Under this canvas width the page is one column: the KPIs go two by two and every
-- card takes the whole width (the in-game overhaul spec's 600-unit rule).
local ONE_COLUMN_BELOW = 600

-- The pools: the widest series each chart draws. The gold chart's week of hours is
-- 168 buckets; the flow chart's widest is one bar a day for thirty days, or one an
-- hour for a day, whichever is more.
local GOLD_COLUMNS = 168
local FLOW_BARS = 30
local GRID_LINES = 5
local X_LABELS = 7

local HOVER_THROTTLE = 0.05
local NOTIFY_DEBOUNCE = 1
local RESIZE_DEBOUNCE = 0.1
local SCROLL_WHEEL_ROWS = 3
local WHITE_TEXTURE = "Interface\\Buttons\\WHITE8X8"

-- ── The words, each a resolver holding its literal key and fallback ──────────
--
-- One-line functions rather than values: the locale table does not exist when this
-- file loads, and test_locales' scanner reads a literal key beside its literal
-- fallback at a resolver call.

local TEXT = {
    title = function() return label("UI_NAV_DASHBOARD", "Dashboard") end,
    scopeAll = function() return label("UI_DASH_SCOPE_ALL", "All characters") end,
    kpiGold = function() return label("UI_DASH_GOLD", "Gold") end,
    kpiChange = function() return label("UI_DASH_KPI_CHANGE", "Change") end,
    kpiProfit = function() return label("UI_DASH_KPI_PROFIT", "Profit") end,
    kpiValue = function() return label("UI_DASH_KPI_VALUE", "Item value") end,
    noHistory = function() return label("UI_DASH_KPI_NO_HISTORY", "no history yet") end,
    valueOff = function() return label("UI_DASH_VALUE_OFF", "item values are off") end,
    valueClosed = function() return label("UI_DASH_VALUE_CLOSED", "no prices open right now") end,
    valueClosedScan = function()
        return label("UI_DASH_VALUE_CLOSED_SCAN", "no prices open — scan the auction house")
    end,
    valueEmpty = function() return label("UI_DASH_VALUE_EMPTY", "nothing counted yet") end,
    valueNoPool = function() return label("UI_DASH_VALUE_NO_POOL", "no prices for this realm") end,
    valueNotHere = function()
        return label("UI_DASH_VALUE_NOT_HERE", "not priced at this auction house")
    end,
    unreadable = function() return label("UI_DASH_BLOCK_UNREADABLE", "could not be read") end,
    ledgerUnrecorded = function()
        return label("UI_DASH_LEDGER_UNRECORDED", "recorded once the desktop app is connected")
    end,
    ledgerOff = function() return label("UI_DASH_LEDGER_OFF", "transaction recording is off") end,
    ledgerUnplayed = function()
        return label("UI_DASH_LEDGER_UNPLAYED", "shown after you next play this character")
    end,
    ledgerUnreadable = function()
        return label("UI_LEDGER_STORE_UNREADABLE", "this character's ledger could not be read.")
    end,
    auctionsPartial = function() return label("UI_DASH_AUC_PARTIAL", "part of the list") end,
    scopeFirst = function() return label("UI_DASH_SCOPE_FIRST", "Back to the first") end,
    goldCard = function() return label("UI_DASH_GOLD", "Gold") end,
    goldNone = function()
        return label("UI_DASH_GOLD_NONE",
            "Your gold history starts the first time your gold changes.")
    end,
    flowTitle = function() return label("UI_DASH_FLOW_TITLE", "Sales and purchases") end,
    flowNone = function()
        return label("UI_DASH_FLOW_NONE", "No sales or purchases in this range.")
    end,
    sold = function() return label("UI_DASH_SOLD", "Sold") end,
    spent = function() return label("UI_DASH_SPENT", "Spent") end,
    fees = function() return label("UI_DASH_FEES", "Fees") end,
    topTitle = function() return label("UI_DASH_TOP_TITLE", "Top items") end,
    topNone = function()
        return label("UI_DASH_TOP_NONE", "The items you sell and buy are ranked here.")
    end,
    topPartial = function()
        return label("UI_DASH_TOP_PARTIAL",
            "Another character's oldest rows are not in this list.")
    end,
    recentTitle = function() return label("UI_DASH_RECENT_TITLE", "Recent sales and purchases") end,
    recentNone = function()
        return label("UI_DASH_RECENT_NONE",
            "A sale is booked when you open your mailbox; a purchase when you buy.")
    end,
    openLedger = function() return label("UI_DASH_OPEN_LEDGER", "Open ledger") end,
    auctionsTitle = function() return label("UI_DASH_AUCTIONS_TITLE", "Your auctions") end,
    listed = function() return label("UI_DASH_AUC_LISTED", "Listed") end,
    asked = function() return label("UI_DASH_AUCTIONS_ASKED", "Total buyout") end,
    soldRange = function() return label("UI_DASH_AUC_SOLD", "Sold in range") end,
    endingSoon = function() return label("UI_DASH_AUC_SHORT", "Ending soon") end,
    auctionsPending = function()
        return label("UI_DASH_AUCTIONS_PENDING",
            "nothing has been read from your auction house yet — open it once.")
    end,
    auctionsClient = function()
        return label("UI_DASH_AUCTIONS_NO_CLIENT",
            "auctions are not tracked in this version of WoW.")
    end,
    todoTitle = function() return label("UI_DASH_TODO_TITLE", "To do") end,
    todoNone = function()
        return label("UI_DASH_TODO_NONE", "Nothing is waiting in your lists, queues or rules.")
    end,
    statusTitle = function() return label("UI_DASH_STATUS_TITLE", "Prices and sync") end,
    prices = function() return label("UI_DASH_STATUS_PRICES", "Prices") end,
    lastScan = function() return label("UI_DASH_STATUS_SCAN", "Last scan") end,
    app = function() return label("UI_DASH_STATUS_APP", "Desktop app") end,
    taskList = function() return label("UI_DASH_STATUS_TASKS", "Task list") end,
    noneOpen = function() return label("UI_DASH_STATUS_NONE_OPEN", "none open") end,
    off = function() return label("UI_DASH_STATUS_OFF", "off") end,
    notConnected = function() return label("UI_DASH_STATUS_NO_APP", "not connected") end,
    connected = function() return label("UI_DASH_STATUS_APP_ON", "connected") end,
    taskExpired = function() return label("UI_DASH_STATUS_TASKS_EXPIRED", "expired") end,
    charsTitle = function() return label("UI_DASH_CHARS_TITLE", "Characters") end,
    colCharacter = function() return label("UI_DASH_COL_CHARACTER", "Character") end,
    colGold = function() return label("UI_DASH_GOLD", "Gold") end,
    colMail = function() return label("UI_DASH_COL_MAIL", "Mail") end,
    colItems = function() return label("UI_DASH_COL_ITEMS", "Items") end,
    colSeen = function() return label("UI_DASH_COL_SEEN", "Last seen") end,
    total = function() return label("UI_DASH_CHARS_TOTAL", "Total") end,
    colWhen = function() return UI.ColumnLabel("WHEN") end,
    colItem = function() return UI.ColumnLabel("ITEM") end,
    colKind = function() return UI.ColumnLabel("KIND") end,
    colQty = function() return UI.ColumnLabel("QTY") end,
    colAmount = function() return UI.ColumnLabel("AMOUNT") end,
    partBags = function() return label("UI_DASH_PART_BAGS", "Bags") end,
    partBank = function() return label("UI_DASH_PART_BANK", "Bank") end,
    partAuctions = function() return label("UI_DASH_PART_AUCTIONS", "Auctions") end,
    partMail = function() return label("UI_DASH_PART_MAIL", "Mailbox") end,
    topHoldings = function() return label("UI_DASH_VALUE_TOP", "Largest holdings") end,
    dash = function() return "—" end,
}

local function charsText(n)
    return BBB.FormatLabel("UI_DASH_KPI_CHARS", "%d character(s)", n)
end

-- A percentage change: one decimal, or two when one would round a real move to 0.0.
local function pctText(pct)
    local magnitude = pct < 0 and -pct or pct
    if magnitude > 0 and magnitude < 0.05 then return ("%+.2f%%"):format(pct) end
    return ("%+.1f%%"):format(pct)
end

-- An amount inside a sentence, in plain text and short: "3g", "12g 50s" — the zero
-- denominations dropped, the gold grouped. A figure standing on its own is money
-- in the number face (moneyString); one a sentence carries reads as words.
local function plainMoney(copper)
    if type(BBB.FormatMoney) ~= "function" then return nil end
    local ok, text = pcall(BBB.FormatMoney, BBB, copper)
    if not ok or type(text) ~= "string" then return nil end
    local kept = {}
    local last = nil
    for token in text:gmatch("%S+") do
        last = token
        local digits = token:match("^(%d+)")
        if digits and tonumber(digits) > 0 then
            if #kept == 0 and type(BBB.GroupDigits) == "function" then
                local grouped = BBB.GroupDigits(digits)
                if type(grouped) == "string" then token = grouped .. token:sub(#digits + 1) end
            end
            kept[#kept + 1] = token
        end
    end
    if #kept == 0 then return last end
    return table.concat(kept, " ")
end

local function mailShareText(money)
    return BBB.FormatLabel("UI_DASH_KPI_MAIL", "incl. %s in mail", money)
end

local function sinceText(pct, day)
    return BBB.FormatLabel("UI_DASH_KPI_SINCE", "%s since %s", pct, day)
end

local function sincePlainText(day)
    return BBB.FormatLabel("UI_DASH_KPI_SINCE_PLAIN", "since %s", day)
end

local function tradesText(sold, bought)
    return BBB.FormatLabel("UI_DASH_KPI_TRADES", "%d sold · %d bought", sold, bought)
end

local function todoMoreText(n)
    return BBB.FormatLabel("UI_DASH_TODO_MORE", "… and %d more", n)
end

local function readText(age)
    return BBB.FormatLabel("UI_DASH_AUC_READ", "read %s", age)
end

local function unpricedText(n)
    return BBB.FormatLabel("UI_DASH_KPI_UNPRICED", "%d unpriced", n)
end

local function notHereText(n)
    return BBB.FormatLabel("UI_DASH_VALUE_NOT_HERE_N", "%d character(s) not priced here", n)
end

local function oldestText(age)
    return BBB.FormatLabel("UI_DASH_VALUE_OLDEST", "oldest price: %s", age)
end

local function mixedText(age)
    return BBB.FormatLabel("UI_DASH_VALUE_MIXED", "mixed sources · oldest price: %s", age)
end

local function scopeMoreText(n)
    return BBB.FormatLabel("UI_DASH_SCOPE_MORE", "… %d more", n)
end

local function moreText(n)
    return BBB.FormatLabel("UI_DASH_ROSTER_MORE", "… and %d more character(s)", n)
end

local function planText(sequence, deadline)
    return BBB.FormatLabel("UI_DASH_SYNC_PLAN", "task list #%d, good until %s",
        sequence, deadline)
end

local function planPlainText(sequence)
    return BBB.FormatLabel("UI_DASH_SYNC_PLAN_PLAIN", "task list #%d", sequence)
end

local function appText(version)
    return BBB.FormatLabel("AH_TAB_APP_VERSION", "desktop app v%s", version)
end

local function dayUtcText(day)
    return BBB.FormatLabel("UI_DASH_DAY_UTC", "%s UTC", day)
end

-- The Ledger section's own Type words, read under the same keys so one kind reads
-- one way on both surfaces.
local KIND_TEXT = {
    sale_invoice_observed = function() return label("UI_LEDGER_KIND_SALE", "Sold") end,
    purchase_observed = function() return label("UI_LEDGER_KIND_PURCHASE", "Bought") end,
    vendor_sale_observed = function() return label("UI_LEDGER_KIND_VENDOR_SALE", "Vendored") end,
    vendor_purchase_observed = function()
        return label("UI_LEDGER_KIND_VENDOR_PURCHASE", "Bought from a vendor")
    end,
}

local function buyerKindText() return label("UI_LEDGER_KIND_SALE_BUYER", "Bought at auction") end

local RANGES = {
    { id = "1d", text = function() return label("UI_DASH_RANGE_1D", "1 day") end },
    { id = "3d", text = function() return label("UI_DASH_RANGE_3D", "3 days") end },
    { id = "7d", text = function() return label("UI_DASH_RANGE_7D", "7 days") end },
    { id = "30d", text = function() return label("UI_DASH_RANGE_30D", "30 days") end },
}
local RANGE_BY_ID = {}
for i = 1, #RANGES do RANGE_BY_ID[RANGES[i].id] = RANGES[i] end

-- A day in the player's own language (#164): each month is a locale key holding the
-- whole short date, day included, since every translation puts the day first.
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

-- ── Small helpers ───────────────────────────────────────────────────────────

local view = {}

local function call(object, method, a, b, c, d, e)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, a, b, c, d, e)
    if not ok then return false end
    return true, result
end

local function themeColor(token)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.color) ~= "function" then return nil end
    local ok, r, g, b, a = pcall(t.color, token)
    if not ok or type(r) ~= "number" then return nil end
    return r, g, b, a
end

local function stateColor(id)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.state) ~= "function" then return nil end
    local ok, d = pcall(t.state, id)
    if not ok or type(d) ~= "table" then return nil end
    return d.r, d.g, d.b, d.hex
end

local function hexOf(r, g, b)
    return ("%02x%02x%02x"):format(math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5),
        math.floor(b * 255 + 0.5))
end

local function paint(texture, r, g, b, a)
    if r == nil then return false end
    if type(texture) == "table" and type(texture.SetColorTexture) == "function" then
        return (call(texture, "SetColorTexture", r, g, b, a or 1))
    end
    call(texture, "SetTexture", WHITE_TEXTURE)
    return (call(texture, "SetVertexColor", r, g, b, a or 1))
end

local function newTexture(frame, layer)
    if type(frame) ~= "table" or type(frame.CreateTexture) ~= "function" then return nil end
    local ok, texture = pcall(frame.CreateTexture, frame, nil, layer or "ARTWORK")
    if not ok or type(texture) ~= "table" then return nil end
    call(texture, "Hide")
    return texture
end

-- Place one region at (x, y) from its parent's top-left, and SKIP the call when it is
-- already there: a steady repaint moves nothing and costs no anchor tuple.
local function place(region, parent, x, y, w, h)
    if type(region) ~= "table" then return false end
    if region._px ~= x or region._py ~= y or region._pp ~= parent then
        region._px, region._py, region._pp = x, y, parent
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "TOPLEFT", parent, "TOPLEFT", x, -y)
    end
    if w ~= nil and region._pw ~= w then
        region._pw = w
        call(region, "SetWidth", w)
    end
    if h ~= nil and region._ph ~= h then
        region._ph = h
        call(region, "SetHeight", h)
    end
    return true
end

local function show(region, shown)
    if type(region) ~= "table" then return end
    if shown then call(region, "Show") else call(region, "Hide") end
end

local function setText(region, resolver)
    if type(region) ~= "table" then return false end
    if resolver == nil then
        if type(region.Clear) == "function" then return (pcall(region.Clear, region)) end
        return false
    end
    if type(region.SetResolver) ~= "function" then return false end
    return (pcall(region.SetResolver, region, resolver))
end

-- Off-disk text (a character's name, its realm): through the sanitizing sink.
local function setUntrusted(region, text)
    if type(region) ~= "table" or type(region.SetUntrusted) ~= "function" then return false end
    return (pcall(region.SetUntrusted, region, text))
end

local function setValue(region, text)
    if text == nil then return setText(region, nil) end
    return setText(region, function() return text end)
end

local function textWidth(region)
    local ok, w = call(region, "GetStringWidth")
    if not ok or type(w) ~= "number" or w ~= w or w < 0 then return 0 end
    return w
end

local function textHeight(region)
    local ok, h = call(region, "GetStringHeight")
    if not ok or type(h) ~= "number" or h ~= h or h < 0 then return 0 end
    return h
end

local function ageText(at)
    local stamp = tonumber(at)
    if stamp == nil or stamp ~= stamp or stamp <= 0 then return nil end
    if type(BBB.ScanAgeText) ~= "function" then return nil end
    local ok, text = pcall(BBB.ScanAgeText, BBB, stamp)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- ── Money ───────────────────────────────────────────────────────────────────

local function numberSize(token)
    local t = UI.Theme
    if type(t) == "table" and type(t.font) == "function" then
        local ok, d = pcall(t.font, token or "num")
        if ok and type(d) == "table" and type(d.size) == "number" then return d.size end
    end
    return 12
end

-- The magnitude in table money (grouped gold, icons sized to the digits, every
-- denomination kept: owner directive 2026-08-20), or nil for an amount the one
-- formatter refuses.
local function moneyString(copper, size)
    if type(copper) ~= "number" or type(BBB.FormatMoneyIcons) ~= "function" then return nil end
    local magnitude = copper < 0 and -copper or copper
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, magnitude)
    if not ok or type(text) ~= "string" then return nil end
    if type(UI.CompactMoney) == "function" then
        text = UI.CompactMoney(text, size) or text
    end
    return text
end

-- A SIGNED amount: the magnitude with a "+" or "-" in front, the sign coloured with
-- the theme's ok / danger state (dichromat-safe through Theme.state) and carried by
-- the CHARACTER as well, so the sign never depends on colour alone. The one
-- formatter refuses a negative by contract, which is why the sign is composed here
-- rather than faked into the number.
local function signedString(copper, size)
    local text = moneyString(copper, size)
    if text == nil then return nil end
    if copper == 0 then return text end
    local r, g, b = stateColor(copper > 0 and "ok" or "danger")
    local sign = copper > 0 and "+" or "-"
    if r == nil then return sign .. text end
    return "|cff" .. hexOf(r, g, b) .. sign .. "|r" .. text
end

local function setMoney(region, copper, size)
    local text = moneyString(copper, size)
    if text == nil then return setText(region, nil) end
    return setValue(region, text)
end

local function setSigned(region, copper, size)
    local text = signedString(copper, size)
    if text == nil then return setText(region, nil) end
    return setValue(region, text)
end

-- A whole-gold scale mark for a chart axis, "1,100g": the gold figure of the one
-- formatter's own string, grouped the way every money column groups. Axis marks are
-- the one place a figure is not given to the copper — they mark a scale, and the
-- exact balance is the hover readout's.
local function goldMark(copper)
    if type(BBB.FormatMoney) ~= "function" then return nil end
    local magnitude = copper < 0 and -copper or copper
    local whole = math.floor(magnitude / 10000 + 0.5) * 10000
    local ok, text = pcall(BBB.FormatMoney, BBB, whole)
    if not ok or type(text) ~= "string" then return nil end
    local gold = text:match("^(%S+)")
    if gold == nil then return nil end
    if type(BBB.GroupDigits) == "function" then gold = BBB.GroupDigits(gold) end
    if copper < 0 then gold = "-" .. gold end
    return gold
end

-- ── Dates ───────────────────────────────────────────────────────────────────

local function formatDate(format, epoch)
    local fn = _G.date
    if type(fn) ~= "function" then return nil end
    local ok, text = pcall(fn, format, epoch)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- A short date: `utc` for a day bucket (its index already IS the local day, formatted
-- in UTC to read back the same date), local time for an instant.
local function shortDate(epoch, utc)
    local prefix = utc and "!" or ""
    local month = tonumber(formatDate(prefix .. "%m", epoch))
    local day = formatDate(prefix .. "%d", epoch)
    local render = month and MONTH_DAY[month]
    if render and day then return render(day) end
    return ageText(epoch)
end

local function clock(epoch)
    return formatDate("%H:%M", epoch)
end

-- The label of one bucket of a series, compact enough for an axis: an hour reads as
-- its clock on a one-day range and as its date on a longer one; a day as its date.
local function bucketLabel(series, index, span)
    local seconds = series and tonumber(series.seconds) or nil
    if seconds == nil then return nil end
    local epoch = index * seconds
    if seconds < 86400 then
        if (span or 0) <= 24 then return clock(epoch) end
        return shortDate(epoch, false)
    end
    local day = shortDate(epoch, true)
    if day and not series.labelUtc then return dayUtcText(day) end
    return day
end

-- The hover's own reading of a bucket: the date and, for an hour, the clock.
local function bucketStamp(series, index)
    local seconds = series and tonumber(series.seconds) or nil
    if seconds == nil then return nil end
    local epoch = index * seconds
    if seconds < 86400 then
        local day, time = shortDate(epoch, false), clock(epoch)
        if day and time then return day .. " " .. time end
        return time or day
    end
    return shortDate(epoch, true)
end

-- An instant on the player's own clock, compact: the clock for today, the date else.
local function whenText(at, now)
    if type(at) ~= "number" then return nil end
    if type(now) == "number" and now - at < 86400 and shortDate(at, false) == shortDate(now, false) then
        return clock(at) or shortDate(at, false)
    end
    return shortDate(at, false)
end

-- ── Building blocks ─────────────────────────────────────────────────────────

-- Defined with the tooltips below; the characters table hooks it at build.
local charTooltip

local function newLabel(parent, font, color, justify, extra)
    local opts = { font = font or "body", color = color or "text.hi", justify = justify or "LEFT" }
    if type(extra) == "table" then
        for k, v in pairs(extra) do opts[k] = v end
    end
    return UI.Label(parent, opts)
end

-- A card: a panel, its title, and whatever the caller hangs off it.
local function newCard(parent, titleResolver)
    local card = UI.Panel(parent, { width = 200, height = 100 })
    if card == nil then return nil end
    card.title = newLabel(card, "head", "text.hi", "LEFT")
    setText(card.title, titleResolver)
    place(card.title, card, PAD, PAD)
    return card
end

local function hookTooltip(frame, build)
    if type(frame) ~= "table" then return end
    call(frame, "EnableMouse", true)
    call(frame, "SetScript", "OnEnter", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function" then return end
        pcall(tip.SetOwner, tip, self, "ANCHOR_BOTTOMRIGHT")
        local ok, shown = pcall(build, tip)
        if ok and shown and type(tip.Show) == "function" then
            pcall(tip.Show, tip)
        elseif type(tip.Hide) == "function" then
            pcall(tip.Hide, tip)
        end
    end)
    call(frame, "SetScript", "OnLeave", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" then return end
        if type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            if ok and owner ~= nil and owner ~= self then return end
        end
        if type(tip.Hide) == "function" then pcall(tip.Hide, tip) end
    end)
end

local function tipLine(tip, left, right)
    if right ~= nil and type(tip.AddDoubleLine) == "function" then
        pcall(tip.AddDoubleLine, tip, left, right, 0.73, 0.71, 0.66, 1, 1, 1)
    elseif type(tip.AddLine) == "function" then
        pcall(tip.AddLine, tip, left, 1, 1, 1, true)
    end
end

-- ── The header ──────────────────────────────────────────────────────────────

local function selectWindowSection(id)
    local win = view.window
    if type(win) ~= "table" or type(win.Select) ~= "function" then return false end
    return (pcall(win.Select, win, id, true))
end

local function buildHeader(surface)
    local header = UI.Frame(surface, { width = 600, height = HEADER_H })
    if header == nil then return nil end
    header.title = newLabel(header, "title", "text.hi", "LEFT")
    setText(header.title, TEXT.title)
    header.chips = {}
    for i = 1, #RANGES do
        local spec = RANGES[i]
        local chip = UI.Button(header, {
            kind = "ghost", width = 56, height = 22,
            onClick = function() BBB:SetDashboardRange(spec.id) end,
        })
        if chip ~= nil then
            chip.text = newLabel(chip, "body", "text.hi", "CENTER", { width = 56 })
            call(chip.text, "SetPoint", "CENTER", chip, "CENTER", 0, 0)
            setText(chip.text, spec.text)
            chip.selection = newTexture(chip, "BACKGROUND")
            if chip.selection ~= nil then
                call(chip.selection, "SetAllPoints", chip)
                paint(chip.selection, themeColor("bg.active"))
            end
            chip.rangeId = spec.id
            header.chips[i] = chip
            header["range" .. i] = chip
        end
    end
    -- The scope picker: a button naming the scope, and a popup of pooled rows. Built
    -- here rather than through UI.Dropdown, whose rows are fixed at build: the
    -- characters on this computer change as the player logs new ones in.
    header.scope = UI.Button(header, {
        kind = "secondary", width = 150, height = 22,
        onClick = function() BBB:ToggleDashboardScopePicker() end,
    })
    if header.scope ~= nil then
        header.scope.text = newLabel(header.scope, "body", "text.hi", "LEFT", { width = 132 })
        call(header.scope.text, "SetPoint", "LEFT", header.scope, "LEFT", 8, 0)
    end
    local popup = UI.Frame(surface, {
        width = 180, height = SCOPE_ROWS * ROW_H + 8, bg = "bg.panel", border = "line.hard",
        strata = "DIALOG",
    })
    header.popup = popup
    if popup ~= nil then
        call(popup, "Hide")
        popup.rows = {}
        for i = 1, SCOPE_ROWS do
            local row = UI.Button(popup, {
                kind = "ghost", width = 172, height = ROW_H,
                onClick = function(self)
                    if self.pageTo ~= nil then
                        BBB:PageDashboardScopePicker(self.pageTo)
                        return
                    end
                    BBB:SetDashboardScope(self.scopeKey)
                end,
            })
            if row ~= nil then
                row.text = newLabel(row, "body", "text.hi", "LEFT", { width = 160 })
                call(row.text, "SetPoint", "LEFT", row, "LEFT", 8, 0)
                place(row, popup, 4, 4 + (i - 1) * ROW_H)
                call(row, "Hide")
                popup.rows[i] = row
                popup["row" .. i] = row
            end
        end
    end
    return header
end

-- ── The KPI strip ───────────────────────────────────────────────────────────

local function buildTile(surface, captionResolver)
    local tile = UI.Panel(surface, { width = 160, height = KPI_H })
    if tile == nil then return nil end
    tile.caption = newLabel(tile, "small", "text.mid", "LEFT")
    setText(tile.caption, captionResolver)
    place(tile.caption, tile, PAD, 8)
    tile.figure = newLabel(tile, "numLarge", "text.hi", "LEFT")
    place(tile.figure, tile, PAD, 24)
    -- Two lines at most: a translated "since" line or a sentence saying why no figure
    -- stands runs past one line of a quarter-width tile.
    tile.sub = newLabel(tile, "small", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    place(tile.sub, tile, PAD, 46)
    return tile
end

-- ── The gold chart ──────────────────────────────────────────────────────────

local function buildGoldCard(surface)
    local card = newCard(surface, TEXT.goldCard)
    if card == nil then return nil end
    card.readout = newLabel(card, "small", "text.mid", "RIGHT")
    card.plot = UI.Frame(card, { width = 400, height = GOLD_PLOT_H })
    local plot = card.plot
    if plot == nil then return card end
    local ar, ag, ab = themeColor("accent")
    local sr, sg, sb = themeColor("line.soft")
    plot.grid, plot.marks, plot.columns, plot.caps = {}, {}, {}, {}
    for i = 1, GRID_LINES do
        local line = newTexture(plot, "BACKGROUND")
        paint(line, sr, sg, sb, 1)
        plot.grid[i] = line
        local mark = newLabel(card, "small", "text.low", "RIGHT", { width = 60 })
        place(mark, card, PAD, PAD)
        plot.marks[i] = mark
        card["mark" .. i] = mark
    end
    for i = 1, GOLD_COLUMNS do
        local column = newTexture(plot, "ARTWORK")
        paint(column, ar, ag, ab, 0.28)
        plot.columns[i] = column
    end
    -- The top edge: segments where the client publishes CreateLine, and a two-unit
    -- cap on each column where it does not. Either way the pool is built here.
    plot.segments = nil
    if type(plot.CreateLine) == "function" then
        local segments = {}
        for i = 1, GOLD_COLUMNS - 1 do
            local ok, line = pcall(plot.CreateLine, plot, nil, "OVERLAY")
            if not ok or type(line) ~= "table" then break end
            call(line, "SetThickness", 2)
            paint(line, ar, ag, ab, 1)
            call(line, "Hide")
            segments[i] = line
        end
        if #segments > 0 then plot.segments = segments end
    end
    if plot.segments == nil then
        for i = 1, GOLD_COLUMNS do
            local cap = newTexture(plot, "OVERLAY")
            paint(cap, ar, ag, ab, 1)
            plot.caps[i] = cap
        end
    end
    plot.cursor = newTexture(plot, "OVERLAY")
    paint(plot.cursor, themeColor("text.mid"))
    card.xlabels = {}
    for i = 1, X_LABELS do
        local x = newLabel(card, "small", "text.low", "CENTER", { width = 80 })
        place(x, card, PAD, PAD)
        card.xlabels[i] = x
        card["x" .. i] = x
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    card.hover = UI.Frame(card, {})
    if card.hover ~= nil then
        call(card.hover, "SetAllPoints", plot)
        call(card.hover, "EnableMouse", true)
        card.hover.chart = "gold"
    end
    return card
end

-- ── The flow chart and the top items ────────────────────────────────────────

local function buildFlowCard(surface)
    local card = newCard(surface, TEXT.flowTitle)
    if card == nil then return nil end
    card.plot = UI.Frame(card, { width = 300, height = FLOW_PLOT_H })
    local plot = card.plot
    if plot ~= nil then
        local gr, gg, gb = stateColor("ok")
        local rr, rg, rb = stateColor("danger")
        plot.up, plot.down = {}, {}
        for i = 1, FLOW_BARS do
            local up = newTexture(plot, "ARTWORK")
            paint(up, gr, gg, gb, 0.85)
            plot.up[i] = up
            local down = newTexture(plot, "ARTWORK")
            paint(down, rr, rg, rb, 0.85)
            plot.down[i] = down
        end
        plot.zero = newTexture(plot, "OVERLAY")
        paint(plot.zero, themeColor("line.hard"))
        plot.cursor = newTexture(plot, "BACKGROUND")
        paint(plot.cursor, themeColor("bg.hover"))
    end
    card.markUp = newLabel(card, "small", "text.low", "RIGHT", { width = 44 })
    card.markDown = newLabel(card, "small", "text.low", "RIGHT", { width = 44 })
    card.readout = newLabel(card, "small", "text.mid", "RIGHT")
    card.xlabels = {}
    for i = 1, X_LABELS do
        local x = newLabel(card, "small", "text.low", "CENTER", { width = 80 })
        place(x, card, PAD, PAD)
        card.xlabels[i] = x
        card["x" .. i] = x
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    card.soldLabel = newLabel(card, "small", "text.mid", "LEFT")
    setText(card.soldLabel, TEXT.sold)
    card.soldValue = newLabel(card, "num", "text.hi", "LEFT")
    card.spentLabel = newLabel(card, "small", "text.mid", "LEFT")
    setText(card.spentLabel, TEXT.spent)
    card.spentValue = newLabel(card, "num", "text.hi", "LEFT")
    card.feesLabel = newLabel(card, "small", "text.mid", "LEFT")
    setText(card.feesLabel, TEXT.fees)
    card.feesValue = newLabel(card, "num", "text.hi", "LEFT")
    card.hover = UI.Frame(card, {})
    if card.hover ~= nil and plot ~= nil then
        call(card.hover, "SetAllPoints", plot)
        call(card.hover, "EnableMouse", true)
        card.hover.chart = "flow"
    end
    return card
end

local function buildTopCard(surface)
    local card = newCard(surface, TEXT.topTitle)
    if card == nil then return nil end
    card.rows = {}
    for i = 1, TOP_ROWS do
        local row = {}
        row.item = UI.ItemCell(card, { size = 16, width = 160, height = ROW_H,
            onClick = function() selectWindowSection("ledger") end })
        row.qty = newLabel(card, "num", "text.mid", "RIGHT", { width = 44 })
        row.value = newLabel(card, "num", "text.hi", "RIGHT", { width = 120 })
        card.rows[i] = row
        card["item" .. i] = row.item
        card["qty" .. i] = row.qty
        card["net" .. i] = row.value
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    card.note = newLabel(card, "small", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    return card
end

-- ── The recent rows ─────────────────────────────────────────────────────────

local function buildRecentCard(surface)
    local card = newCard(surface, TEXT.recentTitle)
    if card == nil then return nil end
    card.open = UI.Button(card, { kind = "ghost", width = 96, height = 20,
        onClick = function() selectWindowSection("ledger") end })
    if card.open ~= nil then
        card.open.text = newLabel(card.open, "small", "text.mid", "RIGHT", { width = 92 })
        call(card.open.text, "SetPoint", "RIGHT", card.open, "RIGHT", -2, 0)
        setText(card.open.text, TEXT.openLedger)
    end
    card.heads = {
        when = newLabel(card, "small", "text.mid", "LEFT"),
        item = newLabel(card, "small", "text.mid", "LEFT"),
        kind = newLabel(card, "small", "text.mid", "LEFT"),
        qty = newLabel(card, "small", "text.mid", "RIGHT"),
        amount = newLabel(card, "small", "text.mid", "RIGHT"),
    }
    setText(card.heads.when, TEXT.colWhen)
    setText(card.heads.item, TEXT.colItem)
    setText(card.heads.kind, TEXT.colKind)
    setText(card.heads.qty, TEXT.colQty)
    setText(card.heads.amount, TEXT.colAmount)
    card.headWhen, card.headItem, card.headKind = card.heads.when, card.heads.item, card.heads.kind
    card.headQty, card.headAmount = card.heads.qty, card.heads.amount
    card.rule = newTexture(card, "ARTWORK")
    paint(card.rule, themeColor("line.soft"))
    card.rows = {}
    for i = 1, RECENT_ROWS do
        local row = {}
        row.stripe = newTexture(card, "BACKGROUND")
        paint(row.stripe, themeColor(i % 2 == 0 and "bg.rowAlt" or "bg.row"))
        row.when = newLabel(card, "small", "text.mid", "LEFT", { width = 72 })
        row.item = UI.ItemCell(card, { size = 16, width = 200, height = ROW_H,
            onClick = function() selectWindowSection("ledger") end })
        row.kind = newLabel(card, "small", "text.mid", "LEFT", { width = 90 })
        row.qty = newLabel(card, "num", "text.mid", "RIGHT", { width = 40 })
        row.amount = newLabel(card, "num", "text.hi", "RIGHT", { width = 120 })
        card.rows[i] = row
        card["when" .. i], card["item" .. i], card["kind" .. i] = row.when, row.item, row.kind
        card["qty" .. i], card["amount" .. i] = row.qty, row.amount
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    return card
end

-- ── The three status cards ──────────────────────────────────────────────────

-- `wrapValues`: a value may run to two lines (a price's source-and-age sentence, whose
-- WoW Forever form is the longest), and the lines under it move down by what it drew.
local function buildLines(card, count, valueFont, wrapValues)
    card.lines = {}
    for i = 1, count do
        local line = {
            name = newLabel(card, "body", "text.mid", "LEFT"),
            value = newLabel(card, valueFont or "num", "text.hi", "RIGHT",
                wrapValues and { wrap = true, maxLines = 2 } or nil),
        }
        card.lines[i] = line
        card["name" .. i], card["value" .. i] = line.name, line.value
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 3 })
    card.foot = newLabel(card, "small", "text.low", "LEFT", { wrap = true, maxLines = 2 })
end

local function buildTodoCard(surface)
    local card = newCard(surface, TEXT.todoTitle)
    if card == nil then return nil end
    card.rows = {}
    for i = 1, TODO_ROWS do
        local row = UI.Button(card, { kind = "ghost", width = 180, height = ROW_H,
            onClick = function(self)
                if self.section then selectWindowSection(self.section) end
            end })
        if row ~= nil then
            row.glyph = newLabel(row, "small", "text.hi", "LEFT", { width = 14 })
            call(row.glyph, "SetPoint", "LEFT", row, "LEFT", 0, 0)
            row.name = newLabel(row, "body", "text.mid", "LEFT")
            call(row.name, "SetPoint", "LEFT", row, "LEFT", 16, 0)
            row.count = newLabel(row, "num", "text.hi", "RIGHT", { width = 40 })
            call(row.count, "SetPoint", "RIGHT", row, "RIGHT", 0, 0)
            call(row, "Hide")
            card.rows[i] = row
            card["row" .. i] = row
        end
    end
    card.empty = newLabel(card, "body", "text.low", "LEFT", { wrap = true, maxLines = 3 })
    card.foot = newLabel(card, "small", "text.low", "LEFT", { wrap = true, maxLines = 2 })
    return card
end

-- ── The characters table ────────────────────────────────────────────────────

local function buildCharsCard(surface)
    local card = newCard(surface, TEXT.charsTitle)
    if card == nil then return nil end
    card.heads = {
        name = newLabel(card, "small", "text.mid", "LEFT"),
        gold = newLabel(card, "small", "text.mid", "RIGHT"),
        mail = newLabel(card, "small", "text.mid", "RIGHT"),
        items = newLabel(card, "small", "text.mid", "RIGHT"),
        updated = newLabel(card, "small", "text.mid", "RIGHT"),
    }
    setText(card.heads.name, TEXT.colCharacter)
    setText(card.heads.gold, TEXT.colGold)
    setText(card.heads.mail, TEXT.colMail)
    setText(card.heads.items, TEXT.colItems)
    -- "Last seen" and not "Updated": the column is when the character was last read
    -- (the balance it left), and an item value beside it has ages of its own, which
    -- the row's tooltip names part by part.
    setText(card.heads.updated, TEXT.colSeen)
    card.headName, card.headGold, card.headMail = card.heads.name, card.heads.gold, card.heads.mail
    card.headItems, card.headUpdated = card.heads.items, card.heads.updated
    card.rule = newTexture(card, "ARTWORK")
    paint(card.rule, themeColor("line.soft"))
    card.rows = {}
    for i = 1, CHAR_ROWS + 1 do
        local row = {}
        row.button = UI.Button(card, { kind = "ghost", width = 200, height = ROW_H,
            onClick = function(self)
                if self.scopeKey then BBB:SetDashboardScope(self.scopeKey) end
            end })
        if i <= CHAR_ROWS then
            local index = i
            hookTooltip(row.button, function(tip) return charTooltip(tip, index) end)
        end
        row.stripe = newTexture(card, "BACKGROUND")
        paint(row.stripe, themeColor(i % 2 == 0 and "bg.rowAlt" or "bg.row"))
        row.name = newLabel(card, "body", "text.hi", "LEFT")
        row.gold = newLabel(card, "num", "text.hi", "RIGHT")
        row.mail = newLabel(card, "num", "text.mid", "RIGHT")
        row.items = newLabel(card, "num", "text.hi", "RIGHT")
        row.updated = newLabel(card, "small", "text.low", "RIGHT")
        card.rows[i] = row
        card["name" .. i], card["gold" .. i], card["mail" .. i] = row.name, row.gold, row.mail
        card["items" .. i], card["updated" .. i] = row.items, row.updated
        card["pick" .. i] = row.button
    end
    card.more = newLabel(card, "small", "text.low", "LEFT")
    return card
end

-- ── Painting ────────────────────────────────────────────────────────────────

-- Defined with the layout below: the gold chart re-lays its own card once its axis
-- marks are written, because the axis column is as wide as the widest of them.
local layoutGold

-- The ticks one chart's time axis carries: `{ index, text }` with index 0-based into
-- the drawn buckets. Hours: every 1, 2, 3, 4, 6 or 12 hours on the player's own clock
-- for a range of a day, else each local midnight (every few, if they are many), named
-- by its date. Days: every k-th day counted back from today, named by its date. A
-- client with no date() gets evenly spaced buckets instead.
local function timeTicks(series, n, maxLabels)
    local ticks = {}
    local seconds = series and tonumber(series.seconds) or nil
    local first = series and tonumber(series.firstBucket) or nil
    if seconds == nil or first == nil or n < 1 then return ticks end
    if seconds < 86400 then
        local function hourOf(i) return tonumber(formatDate("%H", (first + i) * seconds)) end
        if n <= 30 then
            local step = 12
            for _, candidate in ipairs({ 1, 2, 3, 4, 6, 12 }) do
                if math.ceil(n / candidate) <= maxLabels then
                    step = candidate
                    break
                end
            end
            for i = 0, n - 1 do
                local h = hourOf(i)
                if h and h % step == 0 then
                    ticks[#ticks + 1] = { index = i, text = clock((first + i) * seconds) }
                end
            end
        else
            local days = math.ceil(n / 24)
            local every = 1
            while math.ceil(days / every) > maxLabels do every = every + 1 end
            local seen = 0
            for i = 0, n - 1 do
                if hourOf(i) == 0 then
                    if seen % every == 0 then
                        ticks[#ticks + 1] = { index = i,
                            text = shortDate((first + i) * seconds, false) }
                    end
                    seen = seen + 1
                end
            end
        end
    else
        local every = 1
        while math.ceil(n / every) > maxLabels do every = every + 1 end
        for i = n - 1, 0, -every do
            table.insert(ticks, 1, { index = i, text = bucketLabel(series, first + i, n * 24) })
        end
    end
    if #ticks == 0 then
        for k = 0, maxLabels - 1 do
            local i = math.floor(k * (n - 1) / math.max(1, maxLabels - 1) + 0.5)
            ticks[#ticks + 1] = { index = i, text = bucketLabel(series, first + i, n) }
        end
    end
    return ticks
end

-- The time labels under a plot `width` wide whose `n` buckets start at `left`: each
-- centred on its bucket, pulled inside the plot at either end, and one that would
-- touch the label before it left out. Measured by its own text, not by the widget
-- box, so a short date at the left edge does not crowd out the next midnight.
-- Answers how many labels were placed.
local function placeTimeLabels(card, labels, series, n, left, top, width)
    for i = 1, #labels do setText(labels[i], nil) end
    if n < 1 or width <= 0 then return 0 end
    local colW = width / n
    local ticks = timeTicks(series, n, math.max(2, math.floor(width / 90) + 1))
    local used, lastRight = 0, nil
    for _, tick in ipairs(ticks) do
        local xl = labels[used + 1]
        if xl == nil then break end
        setValue(xl, tick.text)
        local w = textWidth(xl)
        if w <= 0 or w > 80 then w = 80 end
        local center = left + (tick.index + 0.5) * colW
        local lo, hi, x, justify = center - w / 2, center + w / 2, center - 40, "CENTER"
        if lo < left then
            lo, hi, x, justify = left, left + w, left, "LEFT"
        elseif hi > left + width then
            lo, hi, x, justify = left + width - w, left + width, left + width - 80, "RIGHT"
        end
        if lastRight == nil or lo >= lastRight + 8 then
            used = used + 1
            call(xl, "SetJustifyH", justify)
            place(xl, card, math.floor(x), top, 80)
            lastRight = hi
        else
            setText(xl, nil)
        end
    end
    return used
end

local function flavorScans()
    return type(BBB.GetLastScanAt) == "function"
end

local function scopeCaption(model)
    if model.scope == "all" then return nil end
    for _, c in ipairs(model.characters or {}) do
        if c.key == model.scope then return c.name end
    end
    return nil
end

local function paintHeader(model)
    local header = view.header
    if header == nil then return end
    for _, chip in ipairs(header.chips or {}) do
        show(chip.selection, chip.rangeId == model.range.id)
    end
    local scope = header.scope
    if scope ~= nil then
        local name = scopeCaption(model)
        if name ~= nil then setUntrusted(scope.text, name) else setText(scope.text, TEXT.scopeAll) end
    end
end

-- One price's source-and-age sentence, in the tooltip's own words.
local function quoteAge(quote)
    if type(quote) ~= "table" or type(BBB.PriceAgeText) ~= "function" then return nil end
    local ok, text = pcall(BBB.PriceAgeText, BBB, quote)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- A VALUE's source and age: its OLDEST price's sentence (the model picks it), and
-- when the prices it sums were not all read at one instant, or came from more than
-- one source, it says so — the age a total states is one no price in it is older
-- than, never its freshest item's.
local function valueAgeText(block)
    if type(block) ~= "table" then return nil end
    local age = quoteAge(block.quote)
    if age == nil then return nil end
    if block.mixed then return mixedText(age) end
    if block.spread then return oldestText(age) end
    return age
end

-- The sentence a ledger that records nothing here says in place of its figures, or
-- nil where its figures stand. A zero there would read as the player's trading.
local LEDGER_REASON = {
    unrecorded = TEXT.ledgerUnrecorded, off = TEXT.ledgerOff,
    unplayed = TEXT.ledgerUnplayed, unreadable = TEXT.ledgerUnreadable,
}

local function ledgerReason(ledger)
    if type(ledger) ~= "table" or ledger.state == "error" then return TEXT.ledgerUnreadable end
    if ledger.status == nil or ledger.status == "ok" then return nil end
    return LEDGER_REASON[ledger.status] or TEXT.ledgerUnreadable
end

-- Why the item value stands without a figure, in the words its state calls for. A
-- closed window on a realm that has prices to open says what opens one in game,
-- where this client can scan; a realm with no price source at all (plain Classic
-- Era, Hardcore) says so instead, because a scan there opens nothing.
local function valueReason(items)
    local state = items.state
    if state == "off" then return TEXT.valueOff end
    if state == "closed" then
        if items.pool == false then return TEXT.valueNoPool end
        if flavorScans() then return TEXT.valueClosedScan end
        return TEXT.valueClosed
    end
    if state == "elsewhere" then return TEXT.valueNotHere end
    if state == "error" then return TEXT.unreadable end
    return TEXT.valueEmpty
end

local function paintKpis(model)
    local tiles = view.tiles
    if tiles == nil then return end
    local gold = type(model.gold) == "table" and model.gold or {}
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    local items = type(model.items) == "table" and model.items or {}
    -- The coins a little smaller than the digits, so the headline reads as a number.
    local big = math.floor(numberSize("numLarge") * 0.8 + 0.5)

    -- Gold now.
    if tiles.gold then
        if type(gold.now) == "number" then
            setMoney(tiles.gold.figure, gold.now, big)
        else
            setText(tiles.gold.figure, TEXT.dash)
        end
        -- Gold now counts the mailbox's gold too, so the tile says how much of it is
        -- there: the Characters table beside it keeps the two in separate columns.
        local mail = gold.state ~= "error" and tonumber(gold.mail) or 0
        local mailText = mail > 0 and plainMoney(mail) or nil
        local share = mailText and mailShareText(mailText) or nil
        if gold.state == "error" then
            setText(tiles.gold.sub, TEXT.unreadable)
        elseif model.scope == "all" then
            local chars = charsText(#(model.characters or {}))
            setValue(tiles.gold.sub, share and (chars .. " · " .. share) or chars)
        else
            -- A character's name came off disk: alone it goes through the label's own
            -- untrusted path, and beside the share (which this file composed) through
            -- the one escaping helper, so no pipe in it can open an escape.
            local name = scopeCaption(model)
            if name and share and type(BBB.SafeEcho) == "function" then
                setValue(tiles.gold.sub, BBB.SafeEcho(name, 64) .. " · " .. share)
            elseif name then
                setUntrusted(tiles.gold.sub, name)
            else
                setValue(tiles.gold.sub, share)
            end
        end
    end
    -- The change over the range.
    if tiles.change then
        if type(gold.change) == "number" then
            setSigned(tiles.change.figure, gold.change, big)
            local day = gold.startBucket and bucketStamp(gold.series, gold.startBucket) or nil
            if day and type(gold.pct) == "number" then
                setValue(tiles.change.sub, sinceText(pctText(gold.pct), day))
            elseif day then
                setValue(tiles.change.sub, sincePlainText(day))
            else
                setText(tiles.change.sub, nil)
            end
        else
            setText(tiles.change.figure, TEXT.dash)
            setText(tiles.change.sub, gold.state == "error" and TEXT.unreadable or TEXT.noHistory)
        end
    end
    -- Profit: sales less purchases less fees, the ledger's own arithmetic — or, where
    -- no ledger is recorded here, the sentence saying why, never a 0 that reads as
    -- "nothing sold".
    if tiles.profit then
        local reason = ledgerReason(ledger)
        if reason == nil and type(ledger.net) == "number" then
            setSigned(tiles.profit.figure, ledger.net, big)
            setValue(tiles.profit.sub, tradesText(ledger.soldCount or 0, ledger.boughtCount or 0))
        else
            setText(tiles.profit.figure, TEXT.dash)
            setText(tiles.profit.sub, reason)
        end
    end
    -- The item value, with its source and age, or the sentence saying why not.
    if tiles.value then
        if items.state == "ok" and type(items.total) == "number" then
            setMoney(tiles.value.figure, items.total, big)
            local parts = {}
            parts[#parts + 1] = valueAgeText(items)
            local unpriced = tonumber(items.unpriced) or 0
            if unpriced > 0 then parts[#parts + 1] = unpricedText(unpriced) end
            local notHere = tonumber(items.elsewhere) or 0
            if notHere > 0 then parts[#parts + 1] = notHereText(notHere) end
            setValue(tiles.value.sub, #parts > 0 and table.concat(parts, " · ") or nil)
        else
            setText(tiles.value.figure, TEXT.dash)
            setText(tiles.value.sub, valueReason(items))
        end
    end
end

-- A "nice" step for a scale: 1, 2 or 5 times a power of ten, in whole gold at least.
local function niceStep(span, parts)
    local raw = span / parts
    if raw < 10000 then return 10000 end
    local magnitude = 10 ^ math.floor(math.log10(raw))
    local lead = raw / magnitude
    local step
    if lead <= 1 then step = 1 elseif lead <= 2 then step = 2 elseif lead <= 5 then step = 5 else step = 10 end
    return step * magnitude
end

-- The gold chart: an area of columns from the axis floor, its top edge, gridlines at
-- whole-gold marks, and labels under it.
local function paintGold(model)
    local card = view.gold
    if card == nil or card.plot == nil then return end
    local plot = card.plot
    local record = view.plots.gold
    record.redraws = record.redraws + 1
    local gold = type(model.gold) == "table" and model.gold or {}
    local series = gold.series
    local values = type(series) == "table" and series.values or {}
    local gap = BBB.GOLD_SERIES_GAP or -1
    local n = #values
    local low, high, shown = nil, nil, 0
    for i = 1, n do
        local v = values[i]
        if type(v) == "number" and v ~= gap then
            if low == nil or v < low then low = v end
            if high == nil or v > high then high = v end
        end
    end
    record.series, record.points, record.min, record.max = series, n, low, high

    local function blank()
        for i = 1, #plot.columns do show(plot.columns[i], false) end
        for i = 1, #plot.caps do show(plot.caps[i], false) end
        for i = 1, #(plot.segments or {}) do show(plot.segments[i], false) end
        for i = 1, #plot.grid do
            show(plot.grid[i], false)
            setText(plot.marks[i], nil)
        end
        for i = 1, #card.xlabels do setText(card.xlabels[i], nil) end
        record.shown, record.hidden, record.segmentsDrawn = 0, n, 0
    end

    view.goldEmpty = low == nil
    show(plot, low ~= nil)
    show(card.hover, low ~= nil)
    if low == nil then
        blank()
        record.deferred = false
        setText(card.empty, TEXT.goldNone)
        show(card.empty, true)
        if card._pw then layoutGold(card, card._pw) end
        return
    end
    setText(card.empty, nil)
    show(card.empty, false)

    -- The scale: nice whole-gold marks around the range the series moves in, with a
    -- little room above and below so the edge never runs along the frame.
    local span = high - low
    if span <= 0 then span = math.max(high * 0.1, 10000) end
    -- A step whose marks, floor to ceiling, fit the gridline pool: the top mark then
    -- always stands at the plot's top edge rather than above it.
    local step = niceStep(span, GRID_LINES - 2)
    local floor, ceiling
    for _ = 1, 8 do
        floor = math.floor((low - span * 0.05) / step) * step
        if floor < 0 and low >= 0 then floor = 0 end
        ceiling = math.ceil((high + span * 0.05) / step) * step
        if ceiling <= floor then ceiling = floor + step end
        if (ceiling - floor) / step + 1 <= GRID_LINES then break end
        step = niceStep(step * 1.01 * (GRID_LINES - 2), GRID_LINES - 2)
    end
    record.axisMin, record.axisMax, record.step = floor, ceiling, step

    -- THE MARKS FIRST, then the geometry: the axis column is as wide as its widest
    -- mark, and the plot beside it takes what is left, so the plot cannot be sized
    -- until the marks are written.
    local marks = 0
    local v = floor
    while marks < GRID_LINES and v <= ceiling + 0.5 do
        marks = marks + 1
        setValue(plot.marks[marks], goldMark(v))
        v = v + step
    end
    for i = marks + 1, GRID_LINES do
        show(plot.grid[i], false)
        setText(plot.marks[i], nil)
    end
    if card._pw then layoutGold(card, card._pw) end
    local width = plot._pw or 0
    local height = plot._ph or GOLD_PLOT_H
    record.width = width
    if width <= 0 then
        blank()
        record.deferred = true
        return
    end
    record.deferred = false
    local scale = height / (ceiling - floor)
    for i = 1, marks do
        local y = math.floor(height - (floor + (i - 1) * step - floor) * scale + 0.5)
        if y > height - 1 then y = height - 1 end
        place(plot.grid[i], plot, 0, y, width, 1)
        show(plot.grid[i], true)
        place(plot.marks[i], card, PAD, card._plotTop + y - 7, (card._axisW or 56) - 6)
    end

    -- The columns: one per bucket, spanning the plot. Each overlaps its neighbour by
    -- half a unit so no seam shows between two, and the last ends on the plot's edge.
    local colW = width / n
    record.columnWidth = colW
    local tops = record.tops or {}
    record.tops = tops
    for i = 1, #plot.columns do
        local column = plot.columns[i]
        local value = i <= n and values[i] or nil
        if type(value) == "number" and value ~= gap then
            local h = math.max(1, (value - floor) * scale)
            local x = (i - 1) * colW
            -- Exactly its share: an overlap would draw the translucent area twice
            -- where two columns meet, and the fill would read as stripes.
            local w = (i < n) and colW or (width - x)
            call(column, "ClearAllPoints")
            call(column, "SetPoint", "BOTTOMLEFT", plot, "BOTTOMLEFT", x, 0)
            call(column, "SetSize", w, h)
            show(column, true)
            tops[i] = h
            shown = shown + 1
            local cap = plot.caps[i]
            if cap ~= nil then
                call(cap, "ClearAllPoints")
                call(cap, "SetPoint", "BOTTOMLEFT", plot, "BOTTOMLEFT", x, math.max(0, h - 2))
                call(cap, "SetSize", w, math.min(2, h))
                show(cap, true)
            end
        else
            show(column, false)
            tops[i] = nil
            if plot.caps[i] ~= nil then show(plot.caps[i], false) end
        end
    end
    for i = n + 1, #plot.caps do show(plot.caps[i], false) end
    local segments = plot.segments
    local drawn = 0
    if segments ~= nil then
        for i = 1, #segments do
            local a, b = tops[i], tops[i + 1]
            local line = segments[i]
            if i < n and a ~= nil and b ~= nil then
                call(line, "SetStartPoint", "BOTTOMLEFT", plot, (i - 0.5) * colW, a)
                call(line, "SetEndPoint", "BOTTOMLEFT", plot, (i + 0.5) * colW, b)
                show(line, true)
                drawn = drawn + 1
            else
                show(line, false)
            end
        end
    end
    record.segmentsDrawn = drawn
    record.shown, record.hidden = shown, n - shown

    -- The time labels, at ROUND times: whole clock hours on a day, local midnights
    -- on a longer range of hours, every few days on the month.
    record.labels = placeTimeLabels(card, card.xlabels, series, n, card._plotLeft,
        card._plotTop + height + 4, width)
end

-- The flow chart: one bar pair per bucket of the range's flow scale.
local function paintFlow(model)
    local card = view.flow
    if card == nil then return end
    local plot = card.plot
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    local flow = ledger.flow
    local record = view.plots.flow
    record.redraws = record.redraws + 1
    local sales = flow and flow.sales or {}
    local spent = flow and flow.spent or {}
    local n = #sales
    local maxUp, maxDown = 0, 0
    for i = 1, n do
        if (sales[i] or 0) > maxUp then maxUp = sales[i] end
        if (spent[i] or 0) > maxDown then maxDown = spent[i] end
    end
    record.points, record.maxUp, record.maxDown = n, maxUp, maxDown
    record.series = flow
    local reason = ledgerReason(ledger)
    setSigned(card.soldValue, ledger.sales or 0, numberSize("num"))
    setSigned(card.spentValue, -(ledger.purchases or 0), numberSize("num"))
    setSigned(card.feesValue, -(ledger.fees or 0), numberSize("num"))
    if reason ~= nil or type(ledger.net) ~= "number" then
        setText(card.soldValue, TEXT.dash)
        setText(card.spentValue, TEXT.dash)
        setText(card.feesValue, TEXT.dash)
    end
    if plot == nil then return end
    local width, height = plot._pw or 0, plot._ph or FLOW_PLOT_H
    if reason ~= nil or n == 0 or (maxUp == 0 and maxDown == 0) or width <= 0 then
        for i = 1, FLOW_BARS do show(plot.up[i], false); show(plot.down[i], false) end
        show(plot.zero, false)
        setText(card.markUp, nil)
        setText(card.markDown, nil)
        for i = 1, #card.xlabels do setText(card.xlabels[i], nil) end
        setText(card.empty, reason or TEXT.flowNone)
        show(card.empty, true)
        record.shown, record.labels = 0, 0
        return
    end
    setText(card.empty, nil)
    show(card.empty, false)
    -- The zero line sits where the two directions' largest bars share the plot, so an
    -- up-only range stands on the floor and a spend-only one hangs from the top.
    local total = maxUp + maxDown
    local zeroY = math.floor(height * maxUp / total + 0.5)
    if maxUp > 0 and zeroY < 6 then zeroY = 6 end
    if maxDown > 0 and zeroY > height - 6 then zeroY = height - 6 end
    -- The line is one unit tall and stays inside the plot, on its floor at the most.
    if zeroY > height - 1 then zeroY = height - 1 end
    local upRoom, downRoom = zeroY, height - zeroY - 1
    place(plot.zero, plot, 0, zeroY, width, 1)
    show(plot.zero, true)
    record.zeroY = zeroY
    local slot = width / n
    local barW = math.max(1, math.floor(slot * 0.7))
    local shown = 0
    for i = 1, FLOW_BARS do
        local up, down = plot.up[i], plot.down[i]
        if i <= n then
            local x = (i - 1) * slot + (slot - barW) / 2
            local s = sales[i] or 0
            if s > 0 and maxUp > 0 then
                local h = math.max(1, s / maxUp * upRoom)
                call(up, "ClearAllPoints")
                call(up, "SetPoint", "TOPLEFT", plot, "TOPLEFT", x, -(zeroY - h))
                call(up, "SetSize", barW, h)
                show(up, true)
                shown = shown + 1
            else
                show(up, false)
            end
            local d = spent[i] or 0
            if d > 0 and maxDown > 0 then
                local h = math.max(1, d / maxDown * downRoom)
                call(down, "ClearAllPoints")
                call(down, "SetPoint", "TOPLEFT", plot, "TOPLEFT", x, -(zeroY + 1))
                call(down, "SetSize", barW, h)
                show(down, true)
                shown = shown + 1
            else
                show(down, false)
            end
        else
            show(up, false)
            show(down, false)
        end
    end
    record.shown = shown
    record.slot = slot
    setValue(card.markUp, maxUp > 0 and goldMark(maxUp) or nil)
    setValue(card.markDown, maxDown > 0 and goldMark(-maxDown) or nil)
    -- The bars partition the range in time, so the gold chart's round times stand
    -- under them at their own instants, whatever each bar spans.
    local per = tonumber(flow.per) or 1
    local axis = { seconds = flow.seconds, firstBucket = flow.starts and flow.starts[1],
        labelUtc = flow.labelUtc }
    record.labels = placeTimeLabels(card, card.xlabels, axis, tonumber(flow.buckets) or n * per,
        card._plotLeft or 0, (card._plotTop or 0) + height + 3, width)
end

local function kindText(row)
    if row.kind == "sale_invoice_observed" and row.buyer then return buyerKindText() end
    local resolver = KIND_TEXT[row.kind]
    if resolver == nil then return nil end
    local ok, text = pcall(resolver)
    if ok then return text end
    return nil
end

local function paintTop(model)
    local card = view.top
    if card == nil then return end
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    -- A ledger that records nothing here lists nothing either: another character's
    -- summarised rows beside "recorded once the desktop app is connected" would be
    -- the page contradicting itself.
    local reason = ledgerReason(ledger)
    local top = reason == nil and ledger.top or {}
    local shown = 0
    for i = 1, TOP_ROWS do
        local row = card.rows[i]
        local item = top[i]
        if item ~= nil then
            shown = shown + 1
            if row.item then
                pcall(row.item.SetItem, row.item, item.itemId)
                show(row.item, true)
            end
            local qty = (item.soldQty or 0) > 0 and item.soldQty or item.boughtQty
            setValue(row.qty, (qty and qty > 0) and ("x" .. math.floor(qty)) or nil)
            setSigned(row.value, item.net or 0, numberSize("num"))
        else
            show(row.item, false)
            setText(row.qty, nil)
            setText(row.value, nil)
        end
    end
    view.topShown = shown
    setText(card.empty, shown == 0 and (reason or TEXT.topNone) or nil)
    show(card.empty, shown == 0)
    setText(card.note, (shown > 0 and ledger.partial) and TEXT.topPartial or nil)
end

local function paintRecent(model)
    local card = view.recent
    if card == nil then return end
    local ledger = type(model.ledger) == "table" and model.ledger or {}
    local reason = ledgerReason(ledger)
    local rows = reason == nil and ledger.recent or {}
    local shown = 0
    for i = 1, RECENT_ROWS do
        local row = card.rows[i]
        local entry = rows[i]
        for _, region in ipairs({ row.when, row.kind, row.qty, row.amount, row.stripe }) do
            show(region, entry ~= nil)
        end
        if entry ~= nil then
            shown = shown + 1
            setValue(row.when, whenText(entry.at, model.now))
            if row.item then
                pcall(row.item.SetItem, row.item, entry.itemId)
                show(row.item, true)
            end
            setValue(row.kind, kindText(entry))
            setValue(row.qty, entry.qty and tostring(math.floor(entry.qty)) or nil)
            setSigned(row.amount, entry.signedNet or 0, numberSize("num"))
            show(row.stripe, true)
        else
            setText(row.when, nil)
            show(row.item, false)
            setText(row.kind, nil)
            setText(row.qty, nil)
            setText(row.amount, nil)
            show(row.stripe, false)
        end
    end
    view.recentShown = shown
    -- "A sale is booked when you open your mailbox" is an instruction; where no
    -- ledger is recorded here it would send the player to a mailbox that books
    -- nothing, so the card says why instead.
    setText(card.empty, shown == 0 and (reason or TEXT.recentNone) or nil)
    show(card.empty, shown == 0)
    for _, head in pairs(card.heads) do show(head, shown > 0) end
    show(card.rule, shown > 0)
end

local function paintLine(card, i, nameResolver, valueText, money)
    local line = card.lines[i]
    if line == nil then return end
    setText(line.name, nameResolver)
    if money ~= nil then
        setMoney(line.value, money, numberSize("num"))
    else
        setValue(line.value, valueText)
    end
end

local function clearLines(card, from)
    for i = from, #card.lines do
        setText(card.lines[i].name, nil)
        setText(card.lines[i].value, nil)
    end
end

local function paintAuctions(model)
    local card = view.auctions
    if card == nil then return end
    local a = type(model.auctions) == "table" and model.auctions or {}
    if a.state == "numbers" then
        setText(card.empty, nil)
        paintLine(card, 1, TEXT.listed, tostring(a.count or 0))
        paintLine(card, 2, TEXT.asked, nil, a.asked or 0)
        paintLine(card, 3, TEXT.soldRange, tostring(a.sold or 0))
        paintLine(card, 4, TEXT.endingSoon, tostring(a.short or 0))
        local age = ageText(a.at)
        local foot = age and readText(age) or nil
        if a.partial then
            foot = (foot and (foot .. " · ") or "") .. TEXT.auctionsPartial()
        end
        setValue(card.foot, foot)
    else
        clearLines(card, 1)
        setText(card.foot, nil)
        setText(card.empty, a.state == "client" and TEXT.auctionsClient or TEXT.auctionsPending)
    end
end

local function stateGlyph(state)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.state) ~= "function" then return "-" end
    local ok, d = pcall(t.state, state)
    if not ok or type(d) ~= "table" then return "-" end
    local glyph = d.glyphText or "-"
    return "|cff" .. (d.hex or "#ffffff"):gsub("#", "") .. glyph .. "|r"
end

local function paintTodo(model)
    local card = view.todo
    if card == nil then return end
    local todo = type(model.todo) == "table" and model.todo or {}
    local rows = todo.rows or {}
    local shown = 0
    -- More sections waiting than rows: the last row says how many more.
    local overflow = #rows > TODO_ROWS and (#rows - TODO_ROWS + 1) or 0
    for i = 1, TODO_ROWS do
        local row = card.rows[i]
        local item = rows[i]
        if row ~= nil then
            if overflow > 0 and i == TODO_ROWS then
                shown = shown + 1
                row.section = nil
                setText(row.glyph, nil)
                setValue(row.name, todoMoreText(overflow))
                setText(row.count, nil)
                show(row, true)
            elseif item ~= nil then
                shown = shown + 1
                row.section = item.section
                setValue(row.glyph, stateGlyph(item.state))
                setValue(row.name, UI.SectionLabel and UI.SectionLabel(item.section) or item.section)
                setValue(row.count, item.count and tostring(item.count) or nil)
                show(row, true)
            else
                row.section = nil
                show(row, false)
            end
        end
    end
    view.todoShown = shown
    setText(card.empty, shown == 0 and TEXT.todoNone or nil)
    show(card.empty, shown == 0)
    -- The website task list, when one is on this device: one quiet line under the
    -- local work, never the card's only content.
    local plan = todo.plan or {}
    if plan.status == "active" and plan.sequence then
        local deadline = plan.expiresAt and shortDate(plan.expiresAt, false) or nil
        setValue(card.foot, deadline and planText(plan.sequence, deadline) or planPlainText(plan.sequence))
    elseif plan.status == "expired" then
        setValue(card.foot, TEXT.taskList() .. ": " .. TEXT.taskExpired())
    else
        setText(card.foot, nil)
    end
end

local function paintStatus(model)
    local card = view.status
    if card == nil then return end
    local status = type(model.status) == "table" and model.status or {}
    local items = type(model.items) == "table" and model.items or {}
    local prices
    if items.state == "off" then
        prices = TEXT.off()
    elseif items.state == "closed" then
        prices = items.pool == false and TEXT.valueNoPool() or TEXT.noneOpen()
    else
        -- The OLDEST price's own sentence: no price on the page is older, which is the
        -- claim this row makes. The item value tile beside it says, in full, whether
        -- the prices differ in age or source.
        prices = quoteAge(items.quote)
    end
    local i = 1
    paintLine(card, i, TEXT.prices, prices or TEXT.dash())
    i = i + 1
    if status.scanner then
        paintLine(card, i, TEXT.lastScan, ageText(status.lastScanAt) or label("STATUS_AGE_NEVER", "never"))
        i = i + 1
    end
    local app
    if status.app then
        app = appText(status.app)
    elseif status.appWritten then
        app = TEXT.connected()
    else
        app = TEXT.notConnected()
    end
    paintLine(card, i, TEXT.app, app)
    -- The website task list is the To do card's foot, not a line here.
    clearLines(card, i + 1)
    setText(card.empty, nil)
    setText(card.foot, nil)
end

local function paintChars(model)
    local card = view.chars
    if card == nil then return end
    local chars = model.characters or {}
    local items = type(model.items) == "table" and model.items or {}
    local priced = items.state == "ok"
    local num = numberSize("num")
    local shown = 0
    local sumGold, sumMail, sumItems = 0, 0, 0
    local anyMail = false
    for i = 1, CHAR_ROWS do
        local row = card.rows[i]
        local c = chars[i]
        row.used = c ~= nil
        show(row.name, row.used)
        if c ~= nil then
            shown = shown + 1
            local name = c.name or c.key
            if c.realm then name = tostring(name) .. " · " .. tostring(c.realm) end
            setUntrusted(row.name, name)
            if type(c.gold) == "number" then setMoney(row.gold, c.gold, num) else setText(row.gold, TEXT.dash) end
            if type(c.mail) == "number" then
                setMoney(row.mail, c.mail, num)
                anyMail = true
            else
                setText(row.mail, TEXT.dash)
            end
            if priced and type(c.value) == "number" then
                setMoney(row.items, c.value, num)
            else
                setText(row.items, TEXT.dash)
            end
            setValue(row.updated, ageText(c.at))
            if row.button then row.button.scopeKey = c.key end
            show(row.button, true)
            show(row.stripe, true)
        else
            setText(row.name, nil)
            setText(row.gold, nil)
            setText(row.mail, nil)
            setText(row.items, nil)
            setText(row.updated, nil)
            show(row.button, false)
            show(row.stripe, false)
        end
    end
    for _, c in ipairs(chars) do
        sumGold = sumGold + (c.gold or 0)
        sumMail = sumMail + (c.mail or 0)
        if priced and type(c.value) == "number" then sumItems = sumItems + c.value end
    end
    -- The total row: only where there is more than one character to add up.
    local totalRow = card.rows[CHAR_ROWS + 1]
    local showTotal = #chars > 1
    totalRow.used = showTotal
    show(totalRow.name, showTotal)
    if showTotal then
        setText(totalRow.name, TEXT.total)
        setMoney(totalRow.gold, sumGold, num)
        if anyMail then setMoney(totalRow.mail, sumMail, num) else setText(totalRow.mail, TEXT.dash) end
        if priced then setMoney(totalRow.items, sumItems, num) else setText(totalRow.items, TEXT.dash) end
        setText(totalRow.updated, nil)
    else
        setText(totalRow.name, nil)
        setText(totalRow.gold, nil)
        setText(totalRow.mail, nil)
        setText(totalRow.items, nil)
        setText(totalRow.updated, nil)
    end
    show(totalRow.button, false)
    show(totalRow.stripe, false)
    view.charsShown, view.charsTotal = shown, showTotal
    if #chars > CHAR_ROWS then
        setValue(card.more, moreText(#chars - CHAR_ROWS))
    else
        setText(card.more, nil)
    end
end

-- ── Layout ──────────────────────────────────────────────────────────────────

local function measuredWidth(frame)
    local ok, w = call(frame, "GetWidth")
    if not ok or type(w) ~= "number" or w ~= w or w <= 0 then return nil end
    return w
end

local function measuredHeight(frame)
    local ok, h = call(frame, "GetHeight")
    if not ok or type(h) ~= "number" or h ~= h or h <= 0 then return nil end
    return h
end

local function wellWidth()
    return view.heardWidth or measuredWidth(view.container)
end

local function wellHeight()
    return view.heardHeight or measuredHeight(view.container)
end

local function scrollbarBand()
    if view.scrollBar == nil then return 0 end
    return tonumber(UI.SCROLLBAR_WIDTH) or 12
end

local function moneyColumn()
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, w = pcall(UI.MoneyColumnWidth)
        if ok and type(w) == "number" and w > 0 then return w end
    end
    return 110
end

local function setScrollOffset(offset)
    local maximum = tonumber(view.scrollMax) or 0
    if maximum ~= maximum or maximum < 0 then maximum = 0 end
    local wanted = tonumber(offset) or 0
    if wanted ~= wanted or wanted < 0 then wanted = 0 end
    if wanted > maximum then wanted = maximum end
    if view.scrollOffset == wanted then return wanted end
    if view.scrollFrame ~= nil and not call(view.scrollFrame, "SetVerticalScroll", wanted) then
        return view.scrollOffset or 0
    end
    view.scrollOffset = wanted
    if view.scrollBar ~= nil and type(view.scrollBar.SetOffset) == "function" then
        pcall(view.scrollBar.SetOffset, view.scrollBar, wanted)
    end
    return wanted
end

-- One row of a table card: the cells placed across `inner`, right to left, each at
-- its own width; the flexible first column takes what is left.
local function layoutTop(card, width)
    local inner = width - 2 * PAD
    local valueW = moneyColumn() + 10
    local qtyW = 44
    local nameW = inner - valueW - qtyW - 8
    local y = PAD + TITLE_H + 8
    for i = 1, TOP_ROWS do
        local row = card.rows[i]
        if row.item then
            place(row.item, card, PAD, y, nameW, ROW_H)
            if type(row.item.SetCellWidth) == "function" then pcall(row.item.SetCellWidth, row.item, nameW) end
        end
        place(row.qty, card, PAD + nameW + 4, y + 3, qtyW)
        place(row.value, card, width - PAD - valueW, y + 3, valueW)
        y = y + ROW_H
    end
    place(card.empty, card, PAD, PAD + TITLE_H + 10, inner)
    place(card.note, card, PAD, PAIR_H - PAD - 2 * LINE_H, inner)
end

local function layoutFlow(card, width)
    local markW = 44
    local plotLeft = PAD + markW + 4
    local plotW = width - plotLeft - PAD
    local plotTop = PAD + TITLE_H + 6
    card._plotLeft, card._plotTop = plotLeft, plotTop
    if card.plot then place(card.plot, card, plotLeft, plotTop, plotW, FLOW_PLOT_H) end
    place(card.markUp, card, PAD, plotTop, markW)
    place(card.markDown, card, PAD, plotTop + FLOW_PLOT_H - 12, markW)
    place(card.readout, card, PAD, PAD + 2, width - 2 * PAD)
    place(card.empty, card, plotLeft, plotTop + FLOW_PLOT_H / 2 - 10, plotW)
    -- The footer, under the time labels: three columns, each its word over its
    -- figure, so a figure has the whole third to itself.
    local footY = plotTop + FLOW_PLOT_H + 4 + LINE_H + 4
    local third = math.floor((width - 2 * PAD) / 3)
    local pairs3 = {
        { card.soldLabel, card.soldValue }, { card.spentLabel, card.spentValue },
        { card.feesLabel, card.feesValue },
    }
    for i, pair in ipairs(pairs3) do
        local x = PAD + (i - 1) * third
        place(pair[1], card, x, footY, third - 4)
        place(pair[2], card, x, footY + LINE_H - 2, third - 4)
    end
end

layoutGold = function(card, width)
    -- The axis column is as wide as its widest mark, measured after the marks are in.
    local axisW = 0
    for i = 1, GRID_LINES do
        local w = textWidth(card.plot and card.plot.marks[i])
        if w > axisW then axisW = w end
    end
    axisW = math.max(40, math.ceil(axisW) + 8)
    card._axisW = axisW
    local plotLeft = PAD + axisW
    local plotW = width - plotLeft - PAD
    local plotTop = PAD + TITLE_H + 6
    card._plotLeft, card._plotTop = plotLeft, plotTop
    if card.plot then place(card.plot, card, plotLeft, plotTop, plotW, GOLD_PLOT_H) end
    place(card.readout, card, width - PAD - 320, PAD + 2, 320)
    place(card.empty, card, PAD, PAD + TITLE_H + 8, width - 2 * PAD)
end

local function layoutRecent(card, width, narrow)
    local inner = width - 2 * PAD
    local whenW, kindW, qtyW = 72, narrow and 76 or 110, 40
    local amountW = moneyColumn() + 10
    local itemW = inner - whenW - kindW - qtyW - amountW - 16
    if card.open then place(card.open, card, width - PAD - 96, PAD - 2, 96, 20) end
    local headY = PAD + TITLE_H + 6
    local x = PAD
    local cols = {
        { "when", whenW }, { "item", itemW }, { "kind", kindW }, { "qty", qtyW }, { "amount", amountW },
    }
    local xs = {}
    for _, col in ipairs(cols) do
        xs[col[1]] = x
        x = x + col[2] + 4
    end
    for _, col in ipairs(cols) do
        place(card.heads[col[1]], card, xs[col[1]], headY, col[2])
    end
    place(card.rule, card, PAD, headY + 15, inner, 1)
    local y = headY + 18
    for i = 1, RECENT_ROWS do
        local row = card.rows[i]
        place(row.stripe, card, PAD - 4, y, inner + 8, ROW_H)
        place(row.when, card, xs.when, y + 4, whenW)
        if row.item then
            place(row.item, card, xs.item, y, itemW, ROW_H)
            if type(row.item.SetCellWidth) == "function" then pcall(row.item.SetCellWidth, row.item, itemW) end
        end
        place(row.kind, card, xs.kind, y + 4, kindW)
        place(row.qty, card, xs.qty, y + 3, qtyW)
        place(row.amount, card, xs.amount, y + 3, amountW)
        y = y + ROW_H
    end
    place(card.empty, card, PAD, PAD + TITLE_H + 10, inner)
    return y + PAD
end

local function layoutLines(card, width)
    local inner = width - 2 * PAD
    local y = PAD + TITLE_H + 8
    for i = 1, #card.lines do
        local line = card.lines[i]
        local valueW = math.floor(inner * 0.62)
        place(line.name, card, PAD, y + 1, inner - valueW - 4)
        place(line.value, card, PAD + inner - valueW, y, valueW)
        -- A value that wrapped pushes the next line down by the height it drew past
        -- one line; a one-line value keeps the card's steady rhythm.
        local drawn = textHeight(line.value)
        y = y + LINE_H + ((drawn > LINE_H) and (math.ceil(drawn) - LINE_H + 4) or 0)
    end
    place(card.empty, card, PAD, PAD + TITLE_H + 8, inner)
    place(card.foot, card, PAD, y + 2, inner)
end

local function layoutTodo(card, width)
    local inner = width - 2 * PAD
    local y = PAD + TITLE_H + 8
    for i = 1, TODO_ROWS do
        local row = card.rows[i]
        if row ~= nil then
            place(row, card, PAD, y, inner, ROW_H)
            if row.name then call(row.name, "SetWidth", inner - 16 - 44) end
        end
        y = y + ROW_H
    end
    place(card.empty, card, PAD, PAD + TITLE_H + 8, inner)
    place(card.foot, card, PAD, TRIO_H - PAD - LINE_H, inner)
end

local function layoutChars(card, width, narrow)
    local inner = width - 2 * PAD
    local money = moneyColumn() + 6
    local updatedW = 70
    local showMail, showUpdated = not narrow, not narrow
    local right = PAD + inner
    local cols = {}
    local function col(id, w, shown)
        if shown then
            right = right - w
            cols[id] = { x = right, w = w }
            right = right - 6
        else
            cols[id] = nil
        end
    end
    col("updated", updatedW, showUpdated)
    col("items", money, true)
    col("mail", money, showMail)
    col("gold", money, true)
    local nameW = right - PAD
    local headY = PAD + TITLE_H + 6
    place(card.heads.name, card, PAD, headY, nameW)
    for _, id in ipairs({ "gold", "mail", "items", "updated" }) do
        local c = cols[id]
        show(card.heads[id], c ~= nil)
        if c then place(card.heads[id], card, c.x, headY, c.w) end
    end
    place(card.rule, card, PAD, headY + 15, inner, 1)
    local y = headY + 18
    local rows = (view.charsShown or 0) + (view.charsTotal and 1 or 0)
    for i = 1, CHAR_ROWS + 1 do
        local row = card.rows[i]
        local rowY = y + (i - 1) * ROW_H
        if i == CHAR_ROWS + 1 then rowY = y + (view.charsShown or 0) * ROW_H end
        place(row.stripe, card, PAD - 4, rowY, inner + 8, ROW_H)
        if row.button then place(row.button, card, PAD - 4, rowY, inner + 8, ROW_H) end
        place(row.name, card, PAD, rowY + 4, nameW)
        for _, id in ipairs({ "gold", "mail", "items", "updated" }) do
            local c = cols[id]
            show(row[id], c ~= nil and row.used == true)
            if c then place(row[id], card, c.x, rowY + 3, c.w) end
        end
    end
    local bottom = y + rows * ROW_H
    place(card.more, card, PAD, bottom + 2, inner)
    local moreH = 0
    if card.more and textWidth(card.more) > 0 then moreH = LINE_H end
    return bottom + moreH + PAD
end

-- The whole page for one canvas width. Answers the content height.
local function layout()
    local surface = view.surface
    if surface == nil then return 0 end
    local well = wellWidth()
    local width = (well and (well - scrollbarBand())) or 676
    if width < 200 then width = 200 end
    if view.canvasWidth ~= width and view.scrollCanvas ~= nil then
        call(view.scrollCanvas, "SetWidth", width)
        view.canvasWidth = width
    end
    local narrow = width < ONE_COLUMN_BELOW
    view.columns = narrow and 1 or 2
    local y = 0

    -- The header: title left; the chips and the scope picker right.
    local header = view.header
    if header ~= nil then
        place(header, surface, 0, y, width, HEADER_H)
        place(header.title, header, 0, 4)
        local x = width
        if header.scope then
            x = x - 150
            place(header.scope, header, x, 2, 150, 22)
            if header.popup then place(header.popup, surface, x - 30, HEADER_H, 180) end
        end
        x = x - 10
        for i = #RANGES, 1, -1 do
            local chip = header.chips[i]
            if chip then
                local w = math.max(44, math.ceil(textWidth(chip.text)) + 16)
                x = x - w
                place(chip, header, x, 2, w, 22)
                call(chip.text, "SetWidth", w)
                x = x - 2
            end
        end
    end
    y = y + HEADER_H + GAP

    -- The KPI strip: four across, or two by two.
    local tiles = view.tiles or {}
    local order = { tiles.gold, tiles.change, tiles.profit, tiles.value }
    local perRow = narrow and 2 or 4
    local tileW = math.floor((width - (perRow - 1) * GAP) / perRow)
    for i, tile in ipairs(order) do
        local col = (i - 1) % perRow
        local rowIndex = math.floor((i - 1) / perRow)
        place(tile, surface, col * (tileW + GAP), y + rowIndex * (KPI_H + GAP), tileW, KPI_H)
        if tile then
            call(tile.figure, "SetWidth", tileW - 2 * PAD)
            call(tile.sub, "SetWidth", tileW - 2 * PAD)
            call(tile.caption, "SetWidth", tileW - 2 * PAD)
        end
    end
    y = y + (narrow and 2 or 1) * (KPI_H + GAP)

    -- The gold chart, the whole width.
    if view.gold then
        -- A chart with no history is a sentence, not an empty frame of plot.
        local goldH = view.goldEmpty and (PAD + TITLE_H + 8 + 2 * LINE_H + PAD) or GOLD_H
        place(view.gold, surface, 0, y, width, goldH)
        layoutGold(view.gold, width)
        y = y + goldH + GAP
    end

    -- Flow and top items: side by side, or one above the other.
    local half = narrow and width or math.floor((width - GAP) / 2)
    if view.flow then
        place(view.flow, surface, 0, y, half, PAIR_H)
        layoutFlow(view.flow, half)
    end
    if view.top then
        if narrow then
            place(view.top, surface, 0, y + PAIR_H + GAP, half, PAIR_H)
        else
            place(view.top, surface, width - half, y, half, PAIR_H)
        end
        layoutTop(view.top, half)
    end
    y = y + (narrow and 2 or 1) * (PAIR_H + GAP)

    -- Recent sales and purchases.
    if view.recent then
        -- As tall as the rows it is showing; the empty sentence takes two lines.
        local rows = view.recentShown or 0
        local recentH = PAD + TITLE_H + 6 + 18 + math.max(rows, 1) * ROW_H + PAD
        if rows == 0 then recentH = PAD + TITLE_H + 10 + 2 * LINE_H + PAD end
        place(view.recent, surface, 0, y, width, recentH)
        layoutRecent(view.recent, width, narrow)
        y = y + recentH + GAP
    end

    -- The trio: auctions, to do, prices and sync.
    local trio = { view.auctions, view.todo, view.status }
    local third = narrow and width or math.floor((width - 2 * GAP) / 3)
    for i, card in ipairs(trio) do
        if card then
            if narrow then
                place(card, surface, 0, y + (i - 1) * (TRIO_H + GAP), width, TRIO_H)
            else
                local x = (i - 1) * (third + GAP)
                if i == 3 then x = width - third end
                place(card, surface, x, y, third, TRIO_H)
            end
        end
    end
    if view.auctions then layoutLines(view.auctions, third) end
    if view.todo then layoutTodo(view.todo, third) end
    if view.status then layoutLines(view.status, third) end
    y = y + (narrow and 3 or 1) * (TRIO_H + GAP)

    -- The characters.
    if view.chars then
        local charsH = layoutChars(view.chars, width, narrow)
        place(view.chars, surface, 0, y, width, charsH)
        y = y + charsH
    end

    -- The canvas and the scrollbar follow what the page needs against the well.
    local host = wellHeight()
    local canvasH = y
    if host ~= nil and host > canvasH then canvasH = host end
    if view.scrollCanvas ~= nil and view.canvasHeight ~= canvasH then
        call(view.scrollCanvas, "SetHeight", canvasH)
        view.canvasHeight = canvasH
    end
    view.scrollMax = (view.scrollFrame ~= nil and host ~= nil and y > host) and (y - host) or 0
    local bar = view.scrollBar
    if bar ~= nil then
        if host ~= nil then
            pcall(bar.SetTrackHeight, bar, host)
            pcall(bar.SetRange, bar, math.floor(y + 0.5), math.floor(host))
        else
            pcall(bar.SetRange, bar, 0, 0)
        end
    end
    setScrollOffset(view.scrollOffset or 0)
    view.content = { height = y, host = host, width = width, columns = view.columns,
        scrollMax = view.scrollMax, scrollOffset = view.scrollOffset or 0 }
    return y
end

-- ── The hover ───────────────────────────────────────────────────────────────

local function cursorX(frame)
    local fn = _G.GetCursorPosition
    if type(fn) ~= "function" then return nil end
    local ok, x = pcall(fn)
    if not ok or type(x) ~= "number" or x ~= x then return nil end
    local scale = 1
    local okScale, s = call(frame, "GetEffectiveScale")
    if okScale and type(s) == "number" and s > 0 then scale = s end
    local okLeft, left = call(frame, "GetLeft")
    if not okLeft or type(left) ~= "number" then return nil end
    return x / scale - left
end

local function clearHover()
    view.hover = nil
    local gold = view.gold
    if gold then
        setText(gold.readout, nil)
        if gold.plot then show(gold.plot.cursor, false) end
    end
    local flow = view.flow
    if flow then
        setText(flow.readout, nil)
        show(flow.title, true)
        if flow.plot then show(flow.plot.cursor, false) end
    end
end

local function hoverGold(index)
    local card = view.gold
    local record = view.plots.gold
    local series = record.series
    if card == nil or type(series) ~= "table" then return end
    local value = series.values[index]
    local gap = BBB.GOLD_SERIES_GAP or -1
    local colW = record.columnWidth or 1
    local plot = card.plot
    if type(value) ~= "number" or value == gap then
        view.hover = { chart = "gold", index = index }
        setText(card.readout, nil)
        show(plot.cursor, false)
        return
    end
    view.hover = { chart = "gold", index = index, copper = value }
    place(plot.cursor, plot, math.floor((index - 0.5) * colW), 0, 1, plot._ph or GOLD_PLOT_H)
    show(plot.cursor, true)
    local stamp = bucketStamp(series, series.firstBucket + index - 1)
    local money = moneyString(value, numberSize("small"))
    setValue(card.readout, (stamp and (stamp .. "   ") or "") .. (money or ""))
end

local function hoverFlow(index)
    local card = view.flow
    local record = view.plots.flow
    local flow = record.series
    if card == nil or type(flow) ~= "table" then return end
    local plot = card.plot
    local slot = record.slot or 1
    view.hover = { chart = "flow", index = index }
    place(plot.cursor, plot, math.floor((index - 1) * slot), 0, math.max(1, math.floor(slot)), plot._ph or FLOW_PLOT_H)
    show(plot.cursor, true)
    local stamp = flow.starts and flow.starts[index] and bucketStamp(flow, flow.starts[index]) or nil
    local size = numberSize("small")
    local up = signedString(flow.sales[index] or 0, size)
    local down = signedString(-(flow.spent[index] or 0), size)
    -- A half-width card has no room for its title and a readout side by side, so
    -- the title gives way while a bar is read, and comes back when the cursor leaves.
    show(card.title, false)
    setValue(card.readout, (stamp or "") .. "   " .. (up or "") .. "  " .. (down or ""))
end

local function hoverTick(frame, elapsed)
    frame._since = (frame._since or 0) + (tonumber(elapsed) or 0)
    if frame._since < HOVER_THROTTLE then return end
    frame._since = 0
    local x = cursorX(frame)
    if x == nil then return end
    if frame.chart == "gold" then
        local record = view.plots.gold
        local colW = record.columnWidth
        if type(colW) ~= "number" or colW <= 0 or (record.points or 0) <= 0 then return end
        local index = math.floor(x / colW) + 1
        if index < 1 or index > record.points then return end
        if view.hover and view.hover.chart == "gold" and view.hover.index == index then return end
        hoverGold(index)
    else
        local record = view.plots.flow
        local slot = record.slot
        if type(slot) ~= "number" or slot <= 0 or (record.points or 0) <= 0 then return end
        local index = math.floor(x / slot) + 1
        if index < 1 or index > record.points then return end
        if view.hover and view.hover.chart == "flow" and view.hover.index == index then return end
        hoverFlow(index)
    end
end

local function hoverEnter(frame)
    if type(_G.GetCursorPosition) ~= "function" then return end
    frame._since = HOVER_THROTTLE
    view.hover = nil
    call(frame, "SetScript", "OnUpdate", hoverTick)
end

local function hoverLeave(frame)
    call(frame, "SetScript", "OnUpdate", nil)
    frame._since = nil
    clearHover()
end

-- ── Tooltips ────────────────────────────────────────────────────────────────

local function goldTooltip(tip)
    local model = view.model
    if type(model) ~= "table" then return false end
    tipLine(tip, TEXT.kpiGold())
    local size = numberSize("small")
    for _, c in ipairs(model.characters or {}) do
        if type(c.gold) == "number" then
            local name = BBB.SafeEcho and BBB.SafeEcho(c.name or c.key, 64) or nil
            if type(name) == "string" then
                local age = (not c.current) and ageText(c.at) or nil
                if age then name = name .. " (" .. age .. ")" end
                tipLine(tip, name, moneyString(c.gold + (c.mail or 0), size))
            end
        end
    end
    return true
end

local PART_TEXT = { bags = TEXT.partBags, bank = TEXT.partBank, auctions = TEXT.partAuctions,
    mail = TEXT.partMail }

local function valueTooltip(tip)
    local model = view.model
    local items = type(model) == "table" and model.items or nil
    if type(items) ~= "table" or items.state ~= "ok" then return false end
    tipLine(tip, TEXT.kpiValue())
    local size = numberSize("small")
    for _, part in ipairs({ "bags", "bank", "auctions", "mail" }) do
        local info = items.parts and items.parts[part]
        if info ~= nil then
            local name = PART_TEXT[part]()
            local age = ageText(info.oldest or info.at)
            if age then name = name .. " (" .. age .. ")" end
            tipLine(tip, name, moneyString(info.value or 0, size))
        end
    end
    if #(items.top or {}) > 0 then
        tipLine(tip, " ")
        tipLine(tip, TEXT.topHoldings())
        for _, held in ipairs(items.top) do
            local name = nil
            local getter = (type(_G.C_Item) == "table" and _G.C_Item.GetItemInfo) or _G.GetItemInfo
            if type(getter) == "function" then
                local ok, itemName = pcall(getter, held.itemId)
                if ok and type(itemName) == "string" then name = itemName end
            end
            name = (name or ("#" .. tostring(held.itemId))) .. " x" .. tostring(held.count)
            tipLine(tip, name, moneyString(held.value, size))
            -- Each holding's own price age, where the prices differ: from one
            -- delivery read at one instant, the value's own line below says it once.
            local age = (items.spread or items.mixed) and quoteAge(held.quote) or nil
            if age then tipLine(tip, "   " .. age) end
        end
    end
    local age = valueAgeText(items)
    local notHere = tonumber(items.elsewhere) or 0
    if age or notHere > 0 then tipLine(tip, " ") end
    if age then tipLine(tip, age) end
    if notHere > 0 then tipLine(tip, notHereText(notHere)) end
    return true
end

-- One character's row, in full: its balance and when it was read, its mailbox, and
-- its item value part by part, each part with the age of its own reading and the
-- value with its oldest price's. A character whose items are priced at another
-- auction house says so rather than carrying this house's figure.
charTooltip = function(tip, index)
    local model = view.model
    if type(model) ~= "table" then return false end
    local c = (model.characters or {})[index]
    if type(c) ~= "table" or type(BBB.SafeEcho) ~= "function" then return false end
    local name = BBB.SafeEcho(tostring(c.name or c.key), 64)
    if type(name) ~= "string" then return false end
    if c.realm then
        local realm = BBB.SafeEcho(tostring(c.realm), 64)
        if type(realm) == "string" then name = name .. " · " .. realm end
    end
    tipLine(tip, name)
    local size = numberSize("small")
    if type(c.gold) == "number" then
        local age = ageText(c.at)
        tipLine(tip, TEXT.colGold() .. (age and (" (" .. age .. ")") or ""),
            moneyString(c.gold, size))
    end
    if type(c.mail) == "number" then tipLine(tip, TEXT.colMail(), moneyString(c.mail, size)) end
    local items = type(model.items) == "table" and model.items or {}
    local detail = type(items.perCharacter) == "table" and items.perCharacter[c.key] or nil
    if type(detail) ~= "table" then return true end
    local priced = detail.market == "here" and items.state == "ok" and type(c.value) == "number"
    if detail.market ~= "here" then
        tipLine(tip, TEXT.colItems(), TEXT.valueNotHere())
    elseif priced then
        tipLine(tip, TEXT.colItems(), moneyString(c.value, size))
    else
        tipLine(tip, TEXT.colItems(), valueReason(items)())
    end
    for _, part in ipairs({ "bags", "bank", "auctions", "mail" }) do
        local info = detail.parts and detail.parts[part]
        if info ~= nil then
            local line = "   " .. PART_TEXT[part]()
            local age = ageText(info.at)
            if age then line = line .. " (" .. age .. ")" end
            tipLine(tip, line, (priced and info.value) and moneyString(info.value, size) or nil)
        end
    end
    local age = priced and valueAgeText(detail) or nil
    if age then tipLine(tip, "   " .. age) end
    return true
end

-- ── Building the section ────────────────────────────────────────────────────

local function widgetsReady()
    return type(UI.Frame) == "function" and type(UI.Label) == "function"
        and type(UI.Panel) == "function" and type(UI.Button) == "function"
end

local themeListener = {
    OnThemeChanged = function()
        if view.container == nil then return end
        BBB:RefreshDashboardView()
    end,
}

local function newPlotRecord(id)
    return { id = id, redraws = 0, points = 0, shown = 0, hidden = 0 }
end

local function buildSection(container, win)
    view.container, view.window = container, win
    view.heardWidth, view.heardHeight = nil, nil
    view.scrollFrame, view.scrollCanvas, view.scrollBar = nil, nil, nil
    view.canvasWidth, view.canvasHeight = nil, nil
    view.scrollMax, view.scrollOffset = 0, nil
    view.pending = {}
    view.hover = nil
    view.model = nil
    view.plots = { gold = newPlotRecord("gold"), flow = newPlotRecord("flow") }
    local stored = type(BBB.DashboardStoredView) == "function" and BBB:DashboardStoredView() or {}
    view.range = RANGE_BY_ID[stored.range or ""] and stored.range or "7d"
    view.scope = type(stored.scope) == "string" and stored.scope or "all"
    if not widgetsReady() then return true end

    -- The shell owns `container`; this section owns the scroll frame inside it, so a
    -- short window scrolls the whole page rather than painting its tail over the
    -- game world. The bar's band is reserved whether or not it shows.
    local surface = container
    local band = type(UI.ScrollBar) == "function" and (tonumber(UI.SCROLLBAR_WIDTH) or 12) or 0
    local scroll = UI.Frame(container, {
        kind = "ScrollFrame",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", -band, 0 } },
    })
    local canvas = scroll and UI.Frame(scroll, { point = { "TOPLEFT", scroll, "TOPLEFT", 0, 0 } }) or nil
    if scroll ~= nil and canvas ~= nil and type(scroll.SetScrollChild) == "function"
        and type(scroll.SetVerticalScroll) == "function"
        and call(scroll, "SetScrollChild", canvas) then
        surface = canvas
        view.scrollFrame, view.scrollCanvas = scroll, canvas
        container.scrollFrame, container.scrollCanvas = scroll, canvas
        scroll.scrollCanvas = canvas
        call(scroll, "SetClipsChildren", true)
        if band > 0 then
            view.scrollBar = UI.ScrollBar(container, {
                width = band,
                point = { { "TOPRIGHT", container, "TOPRIGHT", 0, 0 },
                    { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
                onChange = function(offset) setScrollOffset(offset) end,
            })
            container.scrollBar = view.scrollBar
        end
        call(scroll, "EnableMouseWheel", true)
        call(scroll, "SetScript", "OnMouseWheel", function(_, delta)
            local step = ROW_H * SCROLL_WHEEL_ROWS
            setScrollOffset((view.scrollOffset or 0) - (tonumber(delta) or 0) * step)
        end)
    else
        call(scroll, "Hide")
        call(canvas, "Hide")
    end
    view.surface = surface

    view.header = buildHeader(surface)
    view.tiles = {
        gold = buildTile(surface, TEXT.kpiGold),
        change = buildTile(surface, TEXT.kpiChange),
        profit = buildTile(surface, TEXT.kpiProfit),
        value = buildTile(surface, TEXT.kpiValue),
    }
    hookTooltip(view.tiles.gold, goldTooltip)
    hookTooltip(view.tiles.value, valueTooltip)
    view.gold = buildGoldCard(surface)
    view.flow = buildFlowCard(surface)
    view.top = buildTopCard(surface)
    view.recent = buildRecentCard(surface)
    view.auctions = newCard(surface, TEXT.auctionsTitle)
    if view.auctions then buildLines(view.auctions, TRIO_LINES) end
    view.todo = buildTodoCard(surface)
    view.status = newCard(surface, TEXT.statusTitle)
    if view.status then buildLines(view.status, TRIO_LINES, "body", true) end
    view.chars = buildCharsCard(surface)

    for _, card in ipairs({ view.gold, view.flow }) do
        if card and card.hover then
            call(card.hover, "SetScript", "OnEnter", hoverEnter)
            call(card.hover, "SetScript", "OnLeave", hoverLeave)
        end
    end

    -- Handles for the frame walk, on the canvas and mirrored on the container.
    local handles = {
        header = view.header, goldTile = view.tiles.gold, changeTile = view.tiles.change,
        profitTile = view.tiles.profit, valueTile = view.tiles.value, graph = view.gold,
        flowCard = view.flow, topCard = view.top, recentCard = view.recent,
        auctionsCard = view.auctions, todoCard = view.todo, statusCard = view.status,
        charsCard = view.chars,
    }
    for key, frame in pairs(handles) do
        surface[key] = frame
        container[key] = frame
    end
    container.scopePopup = view.header and view.header.popup or nil

    -- A resize is heard on the container, which is pinned to the shell's well, and the
    -- size it is handed is kept: the client's layout pass answers a pass behind it.
    call(container, "SetScript", "OnSizeChanged", function(_, width, height)
        if view.container ~= container then return end
        local w, h = tonumber(width), tonumber(height)
        view.heardWidth = (w and w > 0 and w == w) and w or nil
        view.heardHeight = (h and h > 0 and h == h) and h or nil
        BBB:ScheduleDashboardRefresh("resize", RESIZE_DEBOUNCE, true)
    end)
    if type(UI.OnThemeChange) == "function" then pcall(UI.OnThemeChange, themeListener) end
    return true
end

-- ── Painting the whole page ─────────────────────────────────────────────────

local function paintAll(model)
    view.model = model
    paintHeader(model)
    paintKpis(model)
    paintFlow(model)
    paintTop(model)
    paintRecent(model)
    paintAuctions(model)
    paintTodo(model)
    paintStatus(model)
    paintChars(model)
    -- Layout AFTER the text is in (a column follows its widest mark) and the charts
    -- after the layout (a plot draws across the width the layout gave it).
    layout()
    paintGold(model)
    paintFlow(model)
    layout()
end

-- The retraction: while item values are on screen, one repaint is armed at the price
-- window's end. It RECOMPUTES — the repaint draws whatever the sources answer then —
-- and stands down when the section is hidden or stops drawing prices.
local function armRetraction(model)
    local container = view.container
    if container == nil then return end
    local items = type(model.items) == "table" and model.items or {}
    if items.state == "ok" and type(UI.ArmPriceRetraction) == "function" then
        -- Armed only where a window can close: an open-ended source (WoW Forever's
        -- continuous delivery) has no deadline and arms nothing.
        local ok, armed = pcall(UI.ArmPriceRetraction, container,
            function() BBB:RefreshDashboardView() end)
        view.retractionArmed = ok and armed == true
    else
        if type(UI.StandDownPriceRetraction) == "function" then
            pcall(UI.StandDownPriceRetraction, container)
        end
        view.retractionArmed = false
    end
end

-- ── The published surface ───────────────────────────────────────────────────

--- Repaint the whole page from a fresh model. The one repaint every trigger ends in.
function BBB:RefreshDashboardView()
    if view.container == nil then return false end
    if type(self.DashboardModel) ~= "function" then return false end
    local ok, model = pcall(self.DashboardModel, self, view.range, view.scope)
    if not ok or type(model) ~= "table" then return false end
    view.scope = model.scope
    local painted = pcall(paintAll, model)
    armRetraction(model)
    view.paints = (view.paints or 0) + 1
    return painted
end

--- Collapse every notice that arrives inside `delay` into ONE repaint. A client with
--- no timer repaints now: a stale page is a worse answer than an eager one. `layoutOnly`
--- re-lays the page without re-reading the stores (a resize changes no figure).
function BBB:ScheduleDashboardRefresh(slot, delay, layoutOnly)
    if view.container == nil then return false end
    local function run()
        if view.container == nil then return end
        if layoutOnly and view.model ~= nil then
            pcall(layout)
            pcall(paintGold, view.model)
            pcall(paintFlow, view.model)
            pcall(layout)
        else
            BBB:RefreshDashboardView()
        end
    end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
        run()
        return true
    end
    if view.pending[slot] then return false end
    view.pending[slot] = true
    local ok = pcall(timer.After, delay, function()
        view.pending[slot] = nil
        run()
    end)
    if not ok then
        view.pending[slot] = nil
        run()
    end
    return true
end

-- Whether the section is on screen: a hidden page is marked dirty and repaints when
-- it is next shown, rather than repainting for nobody.
local function visible()
    local ok, shown = call(view.container, "IsVisible")
    return ok and shown == true
end

local function notice(slot)
    if view.container == nil then return false end
    if not visible() then
        view.dirty = true
        return false
    end
    return BBB:ScheduleDashboardRefresh(slot, NOTIFY_DEBOUNCE)
end

--- A gold balance was recorded (GoldSeries.lua).
function BBB:NotifyDashboardSeries() return notice("series") end
--- A ledger row was admitted (Ledger.lua).
function BBB:NotifyDashboardLedger() return notice("ledger") end
--- An item reading changed (Dashboard.lua).
function BBB:NotifyDashboardItems() return notice("items") end

--- The player pressed a range chip. Stored as their choice, and the page repaints.
function BBB:SetDashboardRange(id)
    if type(id) ~= "string" or RANGE_BY_ID[id] == nil then return false end
    if view.range == id then return false end
    view.range = id
    if type(self.StoreDashboardView) == "function" then self:StoreDashboardView("range", id) end
    if view.container ~= nil then self:RefreshDashboardView() end
    return true
end

--- The player picked a scope: "all" or one character.
function BBB:SetDashboardScope(key)
    if type(key) ~= "string" or key == "" then return false end
    local popup = view.header and view.header.popup
    if popup then call(popup, "Hide") end
    if view.scope == key then return false end
    view.scope = key
    if type(self.StoreDashboardView) == "function" then self:StoreDashboardView("scope", key) end
    if view.container ~= nil then self:RefreshDashboardView() end
    return true
end

-- Fill the picker's pooled rows from `first` (1-based into the character list).
-- "All characters" is always the first row. When the characters outnumber the rows
-- left, the last row PAGES instead of picking — "… N more", then "Back to the first"
-- — so every character on this computer can be picked, however long the list: the
-- roll-up keeps up to fifty, and the poorest (the bank and mule alts) sort last.
local function fillScopePicker(popup, chars, first)
    local rows = popup.rows or {}
    local slots = #rows - 1
    local paging = #chars > slots
    local perPage = paging and (slots - 1) or slots
    if first < 1 or first > #chars then first = 1 end
    popup.first = first
    local used = 0
    for i = 1, #rows do
        local row = rows[i]
        row.pageTo = nil
        if i == 1 then
            row.scopeKey = "all"
            setText(row.text, TEXT.scopeAll)
            call(row, "Show")
            used = 1
        elseif paging and i == #rows then
            row.scopeKey = nil
            local after = #chars - (first + perPage - 1)
            if after > 0 then
                row.pageTo = first + perPage
                setValue(row.text, scopeMoreText(after))
            else
                row.pageTo = 1
                setText(row.text, TEXT.scopeFirst)
            end
            call(row, "Show")
            used = i
        else
            local c = chars[first + i - 2]
            if c ~= nil and i - 1 <= perPage then
                row.scopeKey = c.key
                local name = tostring(c.name or c.key)
                if c.realm then name = name .. " · " .. tostring(c.realm) end
                setUntrusted(row.text, name)
                call(row, "Show")
                used = i
            else
                row.scopeKey = nil
                call(row, "Hide")
            end
        end
    end
    call(popup, "SetHeight", used * ROW_H + 8)
end

--- Open or close the scope picker, filled with the characters in this economy.
function BBB:ToggleDashboardScopePicker()
    local popup = view.header and view.header.popup
    if popup == nil then return false end
    local ok, open = call(popup, "IsShown")
    if ok and open then
        call(popup, "Hide")
        return false
    end
    local chars = type(self.DashboardCharacters) == "function" and self:DashboardCharacters() or {}
    fillScopePicker(popup, chars, 1)
    call(popup, "Show")
    return true
end

--- Turn the open picker to the page starting at character `first`: the paging row's
--- press, which keeps the picker open.
function BBB:PageDashboardScopePicker(first)
    local popup = view.header and view.header.popup
    if popup == nil then return false end
    local chars = type(self.DashboardCharacters) == "function" and self:DashboardCharacters() or {}
    fillScopePicker(popup, chars, tonumber(first) or 1)
    return true
end

function BBB:DashboardViewFrame()
    return view.container
end

--- Scroll the page to `offset` units from its top, clamped to what it holds: the
--- wheel's and the bar's own route, published for a sibling surface and the suites.
function BBB:ScrollDashboardTo(offset)
    if view.container == nil then return nil end
    return setScrollOffset(offset)
end

--- The model the page last painted, for the suites and for nothing else.
function BBB:DashboardPaintedModel()
    return view.model
end

function BBB:DashboardPlotIds()
    return { "gold", "flow" }
end

--- What one chart's last draw did. It names no market figure: the gold chart is the
--- player's own balance and the flow chart their own sales and spending.
function BBB:DashboardPlotState(id)
    local record = view.plots and view.plots[id]
    if record == nil then return nil end
    local card = id == "gold" and view.gold or view.flow
    local plot = card and card.plot
    return {
        points = record.points or 0, shown = record.shown or 0, hidden = record.hidden or 0,
        redraws = record.redraws or 0, min = record.min, max = record.max,
        axisMin = record.axisMin, axisMax = record.axisMax, step = record.step,
        width = plot and plot._pw or nil, columnWidth = record.columnWidth,
        deferred = record.deferred == true, labels = record.labels,
        segments = record.segmentsDrawn, zeroY = record.zeroY,
        maxUp = record.maxUp, maxDown = record.maxDown,
        pool = plot and plot.columns and #plot.columns or (plot and plot.up and #plot.up) or 0,
        lines = plot and plot.segments and #plot.segments or 0,
    }
end

function BBB:DashboardHoverState()
    local hover = view.hover
    if type(hover) ~= "table" then return {} end
    return { chart = hover.chart, index = hover.index, copper = hover.copper }
end

function BBB:DashboardViewState()
    local content = view.content
    return {
        range = view.range, scope = view.scope, paints = view.paints or 0,
        hovering = view.hover ~= nil, retraction = view.retractionArmed == true,
        content = content and {
            height = content.height, host = content.host, width = content.width,
            columns = content.columns, scrollMax = content.scrollMax or 0,
            scrollOffset = content.scrollOffset or 0,
            fits = content.host == nil or content.height <= content.host,
        } or nil,
    }
end

function BBB:DashboardRangeIds()
    local out = {}
    for i = 1, #RANGES do out[i] = RANGES[i].id end
    return out
end

function BBB:DashboardRangeText(id)
    local range = type(id) == "string" and RANGE_BY_ID[id] or nil
    if range == nil then return nil end
    local ok, text = pcall(range.text)
    if ok and type(text) == "string" then return text end
    return nil
end

-- The page's blocks, declared: each is a card or a tile the section builds.
local BLOCK_IDS = { "gold", "change", "profit", "value", "flow", "top", "recent", "auctions",
    "todo", "sync", "characters" }

function BBB:DashboardBlockIds()
    local out = {}
    for i = 1, #BLOCK_IDS do out[i] = BLOCK_IDS[i] end
    return out
end

--- One block's read-out from the last paint. Counts and the player's own money; the
--- item value block names its state and never a figure.
function BBB:DashboardBlockState(id)
    local model = view.model or {}
    if id == "gold" then
        local gold = type(model.gold) == "table" and model.gold or {}
        return { present = view.tiles ~= nil and view.tiles.gold ~= nil, now = gold.now,
            characters = #(model.characters or {}) }
    elseif id == "change" then
        local gold = type(model.gold) == "table" and model.gold or {}
        return { present = view.tiles ~= nil, change = gold.change, pct = gold.pct }
    elseif id == "profit" then
        local ledger = type(model.ledger) == "table" and model.ledger or {}
        return { present = view.tiles ~= nil, net = ledger.net, sales = ledger.sales,
            purchases = ledger.purchases, fees = ledger.fees }
    elseif id == "value" then
        local items = type(model.items) == "table" and model.items or {}
        return { present = view.tiles ~= nil, state = items.state,
            unpriced = items.unpriced, counted = items.counted }
    elseif id == "flow" then
        return { present = view.flow ~= nil, bars = view.plots and view.plots.flow.points or 0 }
    elseif id == "top" then
        return { present = view.top ~= nil, rows = view.topShown or 0 }
    elseif id == "recent" then
        return { present = view.recent ~= nil, rows = view.recentShown or 0 }
    elseif id == "auctions" then
        local a = type(model.auctions) == "table" and model.auctions or {}
        return { present = view.auctions ~= nil, state = a.state, captured = a.state == "numbers",
            count = a.count, asked = a.asked, sold = a.sold, short = a.short }
    elseif id == "todo" then
        return { present = view.todo ~= nil, rows = view.todoShown or 0 }
    elseif id == "sync" then
        local status = type(model.status) == "table" and model.status or {}
        return { present = view.status ~= nil, app = status.app ~= nil,
            lastScanAt = status.lastScanAt }
    elseif id == "characters" then
        return { present = view.chars ~= nil, rows = view.charsShown or 0,
            total = view.charsTotal == true }
    end
    return nil
end

-- ── The registration seam ───────────────────────────────────────────────────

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
    if view.gold == nil or view.tiles == nil then
        pinState("error")
        return false
    end
    view.dirty = false
    return BBB:RefreshDashboardView()
end

entry.deactivate = function()
    for _, card in ipairs({ view.gold, view.flow }) do
        if card and card.hover then hoverLeave(card.hover) end
    end
    local popup = view.header and view.header.popup
    if popup then call(popup, "Hide") end
    if view.container ~= nil and type(UI.StandDownPriceRetraction) == "function" then
        pcall(UI.StandDownPriceRetraction, view.container)
    end
    view.retractionArmed = false
    return true
end

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end
