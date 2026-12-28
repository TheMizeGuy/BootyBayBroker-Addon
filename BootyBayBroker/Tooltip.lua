-- The price block on item tooltips. Retail and WoW Forever draw it from `TooltipDataProcessor`
-- post-calls, Classic from the `OnTooltipSetItem` hook. The hook runs with prices off too, because
-- it also feeds the item name index.

local _, BBB = ...

-- Resolved at call time: the locale files load after this one, and a corrupt locale value would
-- raise inside a tooltip hook on every hover.
local function label(key, fallback)
    local resolve = BBB.LocaleLabel
    if not resolve then return fallback end
    return resolve(key, fallback)
end

-- The first row is gold and holds the answer: what to do with a carried stack, and the leading
-- price. Pairs of label and figure follow; one that is not the item's own live price is dim. The
-- closing row has our name, the leading figure's source and age, and the auction count. With two
-- sources our name stands on the leading figure's age row and the delivered rows' age closes; with
-- no age to state it opens the first row.
local layout = { NAME = "BootyBayBroker" }

local function ink(token, r, g, b)
    if type(BBB.PaletteRGB) == "function" then return BBB.PaletteRGB("token", token, r, g, b) end
    return r, g, b
end

function layout.labelColor() return ink("text.mid", 0.73, 0.71, 0.66) end
function layout.dimColor() return ink("text.low", 0.58, 0.56, 0.52) end
-- What is still to buy, over a merchant's goods.
function layout.wordColor() return 1, 1, 1 end
-- The line on a stack the player locked.
function layout.heldColor() return ink("tip.reason", 0.88, 0.64, 0.24) end

-- Shipped words are fragments that are also spliced after others, so a row raises its own first
-- letter.
function layout.opened(text)
    local ui = BBB.UI
    local raise = type(ui) == "table" and ui.OpenOnCapital or nil
    return type(raise) == "function" and raise(text) or text
end

function layout.named(text) return layout.NAME .. BBB.JoinSeparator() .. text end

function layout.sided(text, side)
    return side and side .. BBB.JoinSeparator() .. text or text
end

-- The draw in progress, one table refilled at every fill. `first`: no row has drawn yet. `closes`:
-- a later row will carry our name. `word`: "Auction it", waiting for the price row it opens.
-- `seen`: a listing the player saw leads. `own`: the min buyout shown is the hovered item's, and
-- `led` is its unit price where it is not the one the player's data holds. `ends`: how long the
-- prices still stand. `counted`: the auction count drew. `never`: no listing can take this copy,
-- and with `shut` its auction prices wait for the long form. `pays`: what a vendor gives for the
-- stack. `held`: the player locked it.
local draw = {}

local function beginDraw(tooltip, itemId)
    for key in pairs(draw) do draw[key] = nil end
    draw.tooltip, draw.itemId, draw.first = tooltip, itemId, true
end

-- The block's first row is gold, but a dim figure stays dim.
local function addRow(tooltip, text, figure, dim)
    local r, g, b = layout.labelColor()
    if dim then r, g, b = layout.dimColor() end
    if draw.first then
        draw.first = false
        r, g, b = 1, 0.82, 0
        if not draw.closes then text = layout.named(text) end
    end
    text = layout.opened(text)
    if figure == nil then
        tooltip:AddLine(text, r, g, b)
        return
    end
    local fr, fg, fb = 1, 1, 1
    if dim then fr, fg, fb = layout.dimColor() end
    tooltip:AddDoubleLine(text, figure, r, g, b, fr, fg, fb)
end

local function addPriceRow(tooltip, text, money, dim)
    if draw.word then
        text = draw.word .. BBB.JoinSeparator() .. text
        draw.word = nil
    end
    addRow(tooltip, text, money, dim)
end

-- `right` is the auction count or, as `draw.ends`, how long the prices still stand.
local function addAgeRow(tooltip, text, right)
    local r, g, b = layout.dimColor()
    if right then
        tooltip:AddDoubleLine(layout.opened(text), right, r, g, b, r, g, b)
        draw.counted = right ~= draw.ends
        return
    end
    tooltip:AddLine(layout.opened(text), r, g, b)
end

-- Money goes through `BBB:FormatMoneyIcons`: `GetCoinTextureString` drops zero denominations.

-- From this long before the delivered prices end, the closing row counts down in place of the
-- auction count.
local WINDOW_SOON_SECONDS = 30 * 60

-- The age of a stamp in words, or nil when it cannot be stated: absent, corrupt or ahead of the
-- clock. Also notes when those words will change, for the pinned window.
local wordsChangeAt = nil  -- the earliest such instant the draw in progress noted

local function noteWordsChange(at)
    if type(at) ~= "number" or at ~= at then return end
    if wordsChangeAt == nil or at < wordsChangeAt then wordsChangeAt = at end
end

local function priceAge(stamp)
    local now = BBB:ServerNow()
    if type(BBB.ScanAgeText) ~= "function" or type(now) ~= "number" then return nil end
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 then return nil end
    -- Noted before a future stamp is refused: the row can state its age once the clock reaches it.
    if type(BBB.ScanAgeChangesAt) == "function" then noteWordsChange(BBB:ScanAgeChangesAt(stamp)) end
    if stamp > now then return nil end
    return BBB:ScanAgeText(stamp)
end

-- One ticker a tooltip rewrites its age row when the words change. The client refills a hovered
-- slot five times a second, so a refill of the same reading leaves the pending wake alone.
local itemAges = {}

local function stopItemAge(tooltip)
    local state = itemAges[tooltip]
    if state then state.active = false end
end

-- Per tooltip: the item whose auction count the last draw shows, and whether that draw has a long
-- form.
local countShown, unfolds = {}, {}

-- The pinned window (`ItemRefTooltip`) is filled once and stays up, so one callback takes its
-- prices down when they end. `C_Timer.After` cannot be cancelled, so a refill reuses the pending
-- callback unless its own end is earlier.
local activeRefRetraction = {}

local function stopRefRetraction(tooltip)
    local state = activeRefRetraction[tooltip]
    if state then state.live = false end
end

-- The same for the next instant the pinned window's words change.
local activeRefWords = {}

local function stopRefWords(tooltip)
    local state = activeRefWords[tooltip]
    if state then state.live = false end
end

-- A secret can look like a string, and string operations on it raise.
local function readableString(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" then return nil end
    return value
end

-- Nil for a secret. `type` answers a secret's real type, but any comparison, arithmetic or truth
-- test of one raises.
local function plainValue(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    return value
end

local function readableNumber(value)
    value = plainValue(value)
    if type(value) ~= "number" or value ~= value then return nil end
    return value
end

-- A named function, not a closure per call: the hooks run five times a second.
local function fieldOf(object, key) return object[key] end

-- Contained, because another addon's frame can carry an `__index` that raises.
local function methodOf(object, key)
    if object == nil then return nil end
    local ok, value = pcall(fieldOf, object, key)
    if ok and type(value) == "function" then return value end
    return nil
end

local function linkItemId(link) return tonumber(link:match("item:(%d+)")) end

local function itemIdFromLink(value)
    local link = readableString(value)
    if not link then return nil end
    local ok, id = pcall(linkItemId, link)
    if not ok then return nil end
    return id
end

local function tooltipItemId(tooltip)
    local getItem = methodOf(tooltip, "GetItem")
    if not getItem then return nil end
    local ok, _, link = pcall(getItem, tooltip)
    if not ok then return nil end
    return itemIdFromLink(link)
end

-- In minutes at the finest, so nothing moves while a row is read.
local ageQuery = { source = "continuous" }

local function itemAgeText(stamp, fromScan)
    ageQuery.asOf = stamp
    ageQuery.fromScan = fromScan and true or false
    return BBB:PriceAgeText(ageQuery, nil, true, true)
end

-- When that age next reads differently: each minute, and past a day each hour. Nil when it states
-- none.
local function itemAgeChangesAt(stamp, now)
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 or type(now) ~= "number"
        or stamp > now then
        return nil
    end
    local age = now - stamp
    local step = age >= 86400 and 3600 or 60
    return stamp + step * (math.floor(age / step) + 1)
end

local function noteStillAgeChange(stamp)
    noteWordsChange(itemAgeChangesAt(stamp, BBB:ServerNow()))
end

local function displayedItemId(tooltip)
    return tooltipItemId(tooltip)
end

-- Field `n` (from 1) of an item link's body, read by position without building a table. The body is
--   id:enchant:gem1:gem2:gem3:gem4:suffix:unique:level:spec:modifiers:context:numBonusIDs
-- and a link names a variant by a nonzero suffix (7) or any bonus id (13). On WoW Forever an item
-- missing from the shipped suffix table comes in no variants, whatever its link says.
local function bodyField(body, n)
    local at = 1
    for _ = 2, n do
        local colon = body:find(":", at, true)
        if not colon then return nil end
        at = colon + 1
    end
    local stop = body:find(":", at, true)
    return tonumber(body:sub(at, (stop or #body + 1) - 1))
end

local function linkNamesVariantOf(link, itemId)
    local body = link:match("item:([%-%d:]+)")
    if not body then return false end
    if bodyField(body, 1) ~= itemId then return false end
    local suffix = bodyField(body, 7)
    if suffix and suffix ~= 0 then return true end
    local bonusCount = bodyField(body, 13)
    return bonusCount ~= nil and bonusCount > 0
end

local function foreverPlainItem(itemId)
    local rolls, getVersion = BBB.ItemRollsSuffixes, BBB.GetGameVersion
    if type(rolls) ~= "function" or type(getVersion) ~= "function" then return false end
    local okVersion, version = pcall(getVersion, BBB)
    if not okVersion or version ~= "forever" then return false end
    local ok, listed = pcall(rolls, BBB, itemId)
    return ok and listed == false
end

local function namesVariantOf(link, itemId)
    if not link then return false end
    local parsed, variant = pcall(linkNamesVariantOf, link, itemId)
    return parsed and variant == true and not foreverPlainItem(itemId)
end

local function shownLink(tooltip)
    local getItem = methodOf(tooltip, "GetItem")
    if not getItem then return nil end
    local ok, _, link = pcall(getItem, tooltip)
    return ok and readableString(link) or nil
end

local function priceVariantOf(link, itemId)
    if type(BBB.RetailVariantKey) == "function" then
        local key, id = BBB.RetailVariantKey(link)
        if id == itemId then return key end
        return nil
    end
    local containers = BBB.Containers
    local read = type(containers) == "table" and containers.PriceVariantOf or nil
    if not link or type(read) ~= "function" then return nil end
    local ok, variant, linkId = pcall(read, link)
    if ok and linkId == itemId then return variant end
    return nil
end

-- Refills the pinned window from its own link, only while it still shows this item and variant (any
-- item for nil). Returns nil when it no longer does, false when the refill failed.
local function refillPinned(tooltip, itemId, variant)
    local shown = tooltip and tooltip.IsShown
    local okShown, isShown = false, false
    if type(shown) == "function" then okShown, isShown = pcall(shown, tooltip) end
    if not okShown or not plainValue(isShown) then return nil end
    local displayed = displayedItemId(tooltip)
    if displayed == nil or (itemId ~= nil and displayed ~= itemId) then return nil end
    local link = shownLink(tooltip)
    if itemId ~= nil and priceVariantOf(link, itemId) ~= variant then return nil end
    local refill = tooltip.SetHyperlink
    return link ~= nil and type(refill) == "function" and pcall(refill, tooltip, link)
end

-- A window that cannot be refilled is closed, not left showing a price that has ended.
local function retractRefPrice(state)
    local tooltip = state.tooltip
    if refillPinned(tooltip, state.itemId, state.variant) ~= false then return end
    if type(tooltip.Hide) == "function" then pcall(tooltip.Hide, tooltip) end
end

-- For a source that changed under the pinned window, such as a new scan. Deferred a frame, so
-- several changes cost one refill.
local pinnedRefillPending = false

function BBB:RefreshPinnedItemWindow()
    if pinnedRefillPending then return end
    local tooltip = rawget(_G, "ItemRefTooltip")
    if type(tooltip) ~= "table" or type(tooltip.IsShown) ~= "function" then return end
    local okShown, isShown = pcall(tooltip.IsShown, tooltip)
    if not okShown or not plainValue(isShown) or displayedItemId(tooltip) == nil then return end
    pinnedRefillPending = BBB.ClientAfter(0, function()
        pinnedRefillPending = false
        refillPinned(tooltip, nil)
    end)
end

local function armRefRetraction(tooltip, itemId, variant)
    if tooltip == nil or tooltip ~= rawget(_G, "ItemRefTooltip") then return end
    if type(BBB.PriceSurfaceExpiresAt) ~= "function" then return end
    local okDeadline, deadline, openEnded = pcall(BBB.PriceSurfaceExpiresAt, BBB)
    if not okDeadline or openEnded or type(deadline) ~= "number" then return end
    local now = BBB:ServerNow()
    if type(now) ~= "number" then return end
    local delay = deadline - now
    if delay ~= delay or delay <= 0 then return end
    local pending = activeRefRetraction[tooltip]
    if pending and pending.deadline <= deadline then
        pending.live, pending.itemId, pending.variant = true, itemId, variant
        return
    end
    local state = { tooltip = tooltip, itemId = itemId, variant = variant, deadline = deadline,
        live = true }
    if BBB.ClientAfter(delay, function()
        -- Spent whether or not it was live, so no later fill revives it.
        if activeRefRetraction[tooltip] == state then activeRefRetraction[tooltip] = nil end
        if not state.live then return end
        state.live = false
        retractRefPrice(state)
    end) then
        stopRefRetraction(tooltip)
        activeRefRetraction[tooltip] = state
    end
end

--- The same single retraction, for rows another file draws on the pinned window itself.
function BBB:ArmPinnedRetraction(tooltip, itemId)
    armRefRetraction(tooltip, itemId, priceVariantOf(shownLink(tooltip), itemId))
end

local function armRefWords(tooltip, itemId, variant)
    local at = wordsChangeAt
    if at == nil or tooltip == nil or tooltip ~= rawget(_G, "ItemRefTooltip") then return end
    local now = BBB:ServerNow()
    if type(now) ~= "number" then return end
    local delay = at - now
    if delay ~= delay or delay <= 0 then return end
    local pending = activeRefWords[tooltip]
    if pending and pending.at <= at then
        pending.live, pending.itemId, pending.variant = true, itemId, variant
        return
    end
    local state = { tooltip = tooltip, itemId = itemId, variant = variant, at = at, live = true }
    if BBB.ClientAfter(delay, function()
        if activeRefWords[tooltip] == state then activeRefWords[tooltip] = nil end
        if not state.live then return end
        state.live = false
        refillPinned(state.tooltip, state.itemId, state.variant)
    end) then
        stopRefWords(tooltip)
        activeRefWords[tooltip] = state
    end
end

local function metadataFontString(tooltip)
    local getName, numLines = methodOf(tooltip, "GetName"), methodOf(tooltip, "NumLines")
    if not getName or not numLines then return nil end
    local okName, name = pcall(getName, tooltip)
    local okLines, lines = pcall(numLines, tooltip)
    name = okName and readableString(name) or nil
    lines = okLines and tonumber(plainValue(lines)) or nil
    if not name or not lines or lines ~= math.floor(lines) or lines < 1 then
        return nil
    end
    local okLine, line = pcall(rawget, _G, name .. "TextLeft" .. lines)
    if not okLine or type(line) ~= "table" then return nil end
    if not methodOf(line, "SetText") then return nil end
    return line
end

-- ── The closing row ─────────────────────────────────────────────────────────

-- The drawn width of the age row's words, or their length when the font string gives no readable
-- measure; the second value says which.
local function ageWidth(line, text)
    local measure = methodOf(line, "GetUnboundedStringWidth") or methodOf(line, "GetStringWidth")
    if measure then
        local ok, width = pcall(measure, line)
        width = ok and readableNumber(width) or nil
        if width then return width, true end
    end
    return #text, false
end

local refreshItemAge

-- One timer a tooltip: a wake already due sooner stands and looks again then, and a later one is
-- superseded.
local function armItemAge(state)
    if not state.active then return end
    local now = BBB:ServerNow()
    local due = itemAgeChangesAt(state.stamp, now)
    if due == nil or (state.due ~= nil and state.due <= due) then return end
    local turn = (state.turn or 0) + 1
    state.turn, state.due = turn, due
    if not BBB.ClientAfter(math.max(1, due - now), function()
        if state.turn ~= turn then return end
        state.due = nil
        refreshItemAge(state)
    end) then
        state.due = nil
    end
end

refreshItemAge = function(state)
    if not state.active then return end
    local tooltip = state.tooltip
    local shown = tooltip.IsShown
    local okShown, isShown = false, false
    if type(shown) == "function" then okShown, isShown = pcall(shown, tooltip) end
    if not okShown or not plainValue(isShown) or displayedItemId(tooltip) ~= state.itemId
        or priceVariantOf(shownLink(tooltip), state.itemId) ~= state.variant then
        stopItemAge(tooltip)
        return
    end
    local text = layout.named(layout.sided(itemAgeText(state.stamp, state.fromScan), state.side))
    if not pcall(state.line.SetText, state.line, text) then
        stopItemAge(tooltip)
        return
    end
    -- The count at the row's right was placed against the old words, so wider ones would run under
    -- it until the tooltip is laid out again.
    if state.counted then
        local width, measured = ageWidth(state.line, text)
        -- Pixels and letters do not compare, so a change of unit starts again.
        if measured ~= state.measured or width > state.widest then
            state.widest, state.measured = width, measured
            local show = methodOf(tooltip, "Show")
            if show then pcall(show, tooltip) end
        end
    end
    armItemAge(state)
end

-- Keeps the age on our named row moving by the minute, where it is an item's own reading.
local function followItemAge(tooltip, text, side)
    if not draw.stamp or itemAgeChangesAt(draw.stamp, BBB:ServerNow()) == nil then return end
    local line = metadataFontString(tooltip)
    if not line then return end
    local state = itemAges[tooltip]
    if state == nil then
        state = { tooltip = tooltip }
        itemAges[tooltip] = state
    end
    state.active, state.line = true, line
    state.itemId, state.variant = draw.itemId, draw.variant
    state.stamp, state.fromScan, state.side = draw.stamp, draw.fromScan == true, side
    state.counted = draw.counted == true
    state.widest, state.measured = ageWidth(line, text)
    armItemAge(state)
end

local function addNamedRow(tooltip, right, side)
    local text = layout.named(layout.sided(draw.words, side))
    addAgeRow(tooltip, text, right)
    followItemAge(tooltip, text, side)
end

-- On Classic the vendor price is a MoneyFrame anchored to the line that was last when it was
-- attached, so rows added later overlap it until `Show()`, which does not fire `OnTooltipSetItem`
-- again.
local function closeBlock(tooltip)
    if draw.closes == "named" then
        addNamedRow(tooltip, draw.right, layout.homeSide())
    elseif draw.closes then
        addAgeRow(tooltip, draw.words, draw.right)
    end
    if draw.counted and draw.variant == nil then countShown[tooltip] = draw.itemId end
    if (draw.closes or not draw.first) and type(tooltip.Show) == "function" then tooltip:Show() end
    if draw.priced then
        armRefRetraction(tooltip, draw.itemId, draw.variant)
        armRefWords(tooltip, draw.itemId, draw.variant)
    end
end

-- No countdown: a scan's window runs from the reading, so it would only repeat the age.
local scanQuery = { source = "scan", fromScan = true }

local function scanAgeWords(scanAt)
    if not priceAge(scanAt) then return nil end
    scanQuery.asOf = scanAt
    return BBB:PriceAgeText(scanQuery, nil, true, true)
end

local peerQuery = { source = "peer" }

local function peerAgeWords(peerAt, peerFrom)
    if not priceAge(peerAt) then return nil end
    peerQuery.asOf, peerQuery.peerFrom = peerAt, peerFrom
    return BBB:PriceAgeText(peerQuery, nil, true, true)
end

-- `observedAt` is when the market was read. `downloadTime` only says when the data arrived, so that
-- age is worded as the delivery's.
local function deliveredAgeWords(observedAt, downloadTime)
    local observed = priceAge(observedAt)
    if observed then return observed end
    local fetched = priceAge(downloadTime)
    if fetched then return BBB.FormatLabel("TOOLTIP_DELIVERY_FETCHED_AGED", "delivered %s", fetched) end
    return nil
end

-- The delivered rows' age where another source leads. `dates` says which rows it covers: "market",
-- "trend" (sales and trend) or "both".
local function deliveredRowsAge(observedAt, downloadTime, itemObservedAt, deliveredContinuous, dates)
    local age
    if deliveredContinuous then
        age = itemAgeText(itemObservedAt, false)
        noteStillAgeChange(itemObservedAt)
    else
        age = deliveredAgeWords(observedAt, downloadTime)
    end
    if type(age) ~= "string" then return nil end
    age = layout.sided(age, layout.homeSide())
    if dates == "both" then
        return BBB.FormatLabel("TOOLTIP_MARKET_TREND_AGED", "market value, sales and trend · %s", age)
    elseif dates == "trend" then
        return BBB.FormatLabel("TOOLTIP_TREND_AGED", "sales and trend · %s", age)
    end
    return BBB.FormatLabel("TOOLTIP_MARKET_AGED", "market value · %s", age)
end

local function peerOutlivesTheClose(itemId, peerEndsAt, expiresAt)
    if type(peerEndsAt) ~= "number" or peerEndsAt <= expiresAt then return false end
    if type(BBB.OpenPeerPrices) ~= "function" then return false end
    local ok, map = pcall(BBB.OpenPeerPrices, BBB)
    return ok and type(map) == "table" and map[itemId] ~= nil
end

-- Returns the age words, whether they state an age (the auction count needs one beside it), and
-- near the end of the prices the countdown, which takes the words' place where no age is known.
-- `observedAt` is the newest reading in the whole delivery, so it can understate one item's age.
local function deliveredLeadWords(itemId, expiresAt, downloadTime, observedAt, scanEndsAt,
    scanContinuous, peerEndsAt)
    local now = BBB:ServerNow()
    if type(now) ~= "number" or type(expiresAt) ~= "number" then return nil, false end
    local age = deliveredAgeWords(observedAt, downloadTime)
    local remaining = expiresAt - now
    if remaining >= WINDOW_SOON_SECONDS then
        -- The words next change where the countdown begins, at the first whole second with less
        -- than half an hour left.
        noteWordsChange(math.floor(expiresAt - WINDOW_SOON_SECONDS) + 1)
        return age, age ~= nil
    end
    -- Where the player's or a guildmate's scan of this item outlives the delivery, a price stays on
    -- screen after the delivered ones end, so there is no countdown.
    if (scanContinuous or (type(scanEndsAt) == "number" and scanEndsAt > expiresAt))
        and type(BBB.ScanPriceFor) == "function" and BBB:ScanPriceFor(itemId) ~= nil
        or peerOutlivesTheClose(itemId, peerEndsAt, expiresAt) then
        return age, age ~= nil
    end
    -- Nil when the prices ended since the clock was read above.
    local left = BBB:PriceWindowText()
    if not left then return age, age ~= nil end
    -- Whole minutes are rounded up, so the words change at the minute below.
    local minutesLeft = math.ceil(remaining / 60)
    if minutesLeft > 1 then noteWordsChange(expiresAt - 60 * (minutesLeft - 1)) end
    local ends = BBB.FormatLabel("TOOLTIP_WINDOW_SOON", "prices end in %s", left)
    if not age then return ends, false end
    return age, true, ends
end

-- Set once a price row has drawn since the notice below was last said: it is only for a player who was
-- seeing prices.
local windowSeen = false

-- The sentence for a player whose tooltips went quiet, once each time the prices they were seeing
-- end, with what brings them back as /bbb status says it: the desktop app's next delivery where it
-- delivers with no scan (Bridge.lua PricesDeliveredWithoutScan), else a scan where one can run
-- (ScanSweepAllowed), else neither, for a Classic player signed out of the app.
local function noteWindowClosed()
    if not windowSeen then return end
    if not BBB.Print then return end
    -- Say nothing rather than name a realm the client cannot name.
    local realm = BBB:GetUploadRealmName()
    if not realm then return end
    -- Cleared only past the guards, so a hover that printed nothing does not use up the notice.
    windowSeen = false
    local okDelivered, delivered = pcall(BBB.PricesDeliveredWithoutScan, BBB)
    delivered = okDelivered and delivered == true
    local okSweep, sweeps = pcall(BBB.ScanSweepAllowed, BBB)
    local renewable = BBB.StartScan and not delivered and okSweep and sweeps == true
    -- The notice is already used up here, so nothing below may raise.
    local spelled = BBB.GetDisplayRealmName and BBB:GetDisplayRealmName() or realm
    if renewable then
        BBB:Print(BBB.FormatLabel("TOOLTIP_WINDOW_CLOSED_RENEWABLE",
            "Your in-game prices for %s have ended; scan again to bring them back.", spelled))
        return
    end
    -- A delivered window returns only with the desktop app's next delivery, which it
    -- makes only while running.
    if delivered then
        BBB:Print(BBB.FormatLabel("TOOLTIP_WINDOW_CLOSED_DELIVERED",
            "Your in-game prices for %s have ended until the desktop app's next delivery.",
            spelled))
        return
    end
    BBB:Print(BBB.FormatLabel("TOOLTIP_WINDOW_CLOSED",
        "Your in-game prices for %s have ended.", spelled))
end

local function gameVersion(addon)
    local getVersion = addon.GetGameVersion
    if type(getVersion) ~= "function" then return nil end
    local ok, version = pcall(getVersion, addon)
    return ok and version or nil
end

local function retailOrForever(addon)
    local version = gameVersion(addon)
    return version == "retail" or version == "forever"
end

local function answersTrue(name)
    local ok, answer = pcall(BBB[name], BBB)
    return ok and answer == true
end

-- At an open auction house on WoW Forever that may not be the player's own, the faction whose house every
-- held price is from: a goblin house is a market of its own, and one the addon cannot name may be one,
-- unless this visit's list shows that it is his. Nil otherwise.
function layout.homeSide()
    if gameVersion(BBB) ~= "forever" then return nil end
    if not answersTrue("IsNeutralAuctionHouse")
        and (not answersTrue("IsUnidentifiedAuctionHouse") or answersTrue("OwnListAtHome")) then
        return nil
    end
    local okSide, side = pcall(BBB.GetUploadFaction, BBB)
    if not okSide or (side ~= "Alliance" and side ~= "Horde") then return nil end
    return readableString(rawget(_G, "FACTION_" .. side:upper())) or side
end

--- A Retail app can still deliver sales without a confidence column.
function BBB:TooltipSoldTiersOffered()
    local game = gameVersion(self)
    return game == "forever" or (game == "retail" and answersTrue("RetailSoldTiersHeld"))
end

-- On Retail and WoW Forever the min buyout and market rows each have a plain switch. Elsewhere the
-- min buyout always draws.
function BBB:TooltipBuyoutOffered()
    return retailOrForever(self)
end

-- The player's tooltip switches; `enabled` stays false when the preference cannot be read. An unset
-- cell is on, except `variants`, `soldRange`, `keep` and `bound` (auction prices over a copy that
-- cannot be listed), and an unset `sold` follows `trend`, which once switched both rows. `kept`:
-- the chosen key is up and only the min buyout and closing rows draw, with no sell word, since a
-- word on some goods only would read as no advice on the rest.
local switch = { enabled = false }

local function readSwitches(addon)
    switch.enabled = false
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    if not preference or not preference.enabled then return end
    local version = gameVersion(addon)
    local plain = version == "retail" or version == "forever"
    local untiered = version ~= "forever" and not (version == "retail" and answersTrue("RetailSoldTiersHeld"))
    switch.plain, switch.forever, switch.span = plain, version == "forever", preference.change
    switch.stack, switch.market = preference.stack ~= false, preference.market ~= false
    switch.trend = preference.trend ~= false
    if preference.sold == nil then
        switch.sold = switch.trend
    else
        switch.sold = preference.sold == true
    end
    switch.variants = preference.variants == true
    switch.buyout = not plain or preference.buyout ~= false
    switch.soldLow = untiered or preference.soldLow ~= false
    switch.soldMedium = untiered or preference.soldMedium ~= false
    switch.soldHigh = untiered or preference.soldHigh ~= false
    switch.range, switch.sell = preference.soldRange == true, preference.sell ~= false
    switch.seen, switch.bound = preference.seen ~= false, preference.bound == true
    switch.merchant = plain and addon:TooltipNewLineOn("merchant")
    switch.kept = plain and switch.buyout and preference.keep == true and not addon:TooltipKeyHeld()
    if switch.kept then
        switch.stack, switch.market, switch.trend, switch.sold = false, false, false, false
        switch.variants, switch.merchant = false, false
    end
    switch.enabled = true
end

-- Lines added after the others start on, but off for a player who had already hidden one of the
-- `earlier` ones. The answer is saved at login, so what the player hides later never moves it.
local newLines = { cells = { merchant = false }, earlier = { "buyout", "stack", "market", "sold", "trend",
    "soldLow", "soldMedium", "soldHigh", "sell", "seen", "recipe", "crates" } }

--- `startsOff` is an optional function that answers true where the line starts off for another
--- reason. Call this as a file loads, before `PLAYER_LOGIN`.
function BBB:AddTooltipLine(cell, startsOff) newLines.cells[cell] = startsOff or false end

function newLines.startsOn(preference, cell)
    for _, line in ipairs(newLines.earlier) do
        if preference[line] == false then return false end
    end
    local startsOff = newLines.cells[cell]
    if type(startsOff) ~= "function" then return true end
    local ok, off = pcall(startsOff)
    return ok and off ~= true
end

function BBB:TooltipNewLineOn(cell)
    local preference = self.ProfileTable and self:ProfileTable("tooltip")
    if type(preference) ~= "table" then return false end
    if preference[cell] ~= nil then return preference[cell] == true end
    return newLines.startsOn(preference, cell)
end

function newLines.settle()
    local preference = retailOrForever(BBB) and BBB.ProfileTable and BBB:ProfileTable("tooltip")
    if type(preference) ~= "table" then return end
    for cell in pairs(newLines.cells) do
        if preference[cell] == nil then preference[cell] = newLines.startsOn(preference, cell) end
    end
end

-- Also refills `switch`.
local function switchedOn()
    return pcall(readSwitches, BBB) and switch.enabled
end

-- ── Only while a key is held (Retail and WoW Forever) ───────────────────────
--
-- The player can hide the block until Shift, Ctrl or Alt is held. The item lock's line and the name
-- index never wait for the key.
local KEY_READERS = { shift = "IsShiftKeyDown", ctrl = "IsControlKeyDown", alt = "IsAltKeyDown" }

function BBB:TooltipKeyOffered()
    return retailOrForever(self)
end

-- Nil on Classic, where the choice is not offered, so a profile carried over there still draws the
-- block.
local function chosenKey(addon)
    if not retailOrForever(addon) then return nil end
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    local key = type(preference) == "table" and preference.key or nil
    if type(key) ~= "string" or KEY_READERS[key] == nil then return nil end
    return key
end

-- A reader that is missing, raises or answers with a secret counts as up.
local function keyDown(key)
    local read = rawget(_G, KEY_READERS[key])
    if type(read) ~= "function" then return false end
    local ok, down = pcall(read)
    return ok and plainValue(down) and true or false
end

--- A preference that cannot be read keeps the block hidden.
function BBB:TooltipKeyHeld()
    local ok, key = pcall(chosenKey, self)
    return ok and (key == nil or keyDown(key))
end

-- The long form is what a held Shift adds: what a stack brings each way, a piece's materials, where
-- each holder keeps his, every variant. Where Shift is the key that shows the prices, it takes Alt
-- as well.
local function longForm()
    if draw.long == nil then
        local ok, key = pcall(chosenKey, BBB)
        draw.long = keyDown("shift") and (not ok or key ~= "shift" or keyDown("alt"))
    end
    return draw.long
end

function BBB:TooltipLongFormKeys()
    local ok, key = pcall(chosenKey, self)
    if ok and key == "shift" then return label("TOOLTIP_DETAIL_KEYS", "Shift+Alt") end
    return label("TOOLTIP_DETAIL_KEY", "Shift")
end

--- True while the player's key is up and the min buyout is kept: the block then holds that figure
--- and its age alone.
function BBB:TooltipKeepsBuyout()
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED and switchedOn() and switch.kept == true
end

-- ── The stack the tooltip is showing ────────────────────────────────────────
--
-- The stack total needs the count from the very bag slot the tooltip was filled from. A chat link,
-- the auction house, mail or loot has no such slot and draws no total.

-- Small enough that a copper figure times the count stays an exact integer.
local MAX_SLOT_INDEX = 400
local MAX_TOOLTIP_STACK = 10000

local function answerOf(fn, object)
    if not fn then return nil end
    local ok, value = pcall(fn, object)
    if not ok then return nil end
    return value
end

local function readableInteger(value, low, high)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "number" or value ~= value or value ~= math.floor(value) then
        return nil
    end
    if value < low or value > high then return nil end
    return value
end

-- The client call that filled the modern tooltip, such as "GetBagItem", and its info.
local function modernFill(tooltip)
    local info = answerOf(methodOf(tooltip, "GetProcessingTooltipInfo"), tooltip)
    if info == nil then info = answerOf(methodOf(tooltip, "GetPrimaryTooltipInfo"), tooltip) end
    if type(info) ~= "table" then return nil end
    local okName, getter = pcall(fieldOf, info, "getterName")
    return okName and readableString(getter) or nil, info
end

local function modernSlot(tooltip)
    local getter, info = modernFill(tooltip)
    if getter ~= "GetBagItem" then return nil end
    local okArgs, args = pcall(fieldOf, info, "getterArgs")
    if not okArgs or type(args) ~= "table" then return nil end
    return rawget(args, 1), rawget(args, 2)
end

-- Whether `parent` is a Blizzard frame whose id is the bag that holds `owner`'s slot.
local function blizzardSlotParent(parent, owner)
    if type(parent) ~= "table" then return false end
    if parent == rawget(_G, "BankSlotsFrame") or parent == rawget(_G, "BankFrame") then
        -- The bank's bag-slot buttons show the bag itself, not a bank slot.
        local ok, isBag = pcall(fieldOf, owner, "isBag")
        return ok and not isBag
    end
    local name = readableString(answerOf(methodOf(parent, "GetName"), parent))
    if not name or not name:match("^ContainerFrame%d+$") then return false end
    return rawget(_G, name) == parent
end

-- ── Classic: the slot fill an owner last made ───────────────────────────────
--
-- One record rewritten in place. The limit is five of the client's 0.2 s refreshes: a slow frame
-- keeps its total, a button reused for a link does not.
local SLOT_FILL_TTL = 1
local lastSlotFill = { tooltip = nil, owner = nil, bag = nil, slot = nil, at = nil }

local function frameClock()
    local getTime = rawget(_G, "GetTime")
    if type(getTime) ~= "function" then return nil end
    local ok, now = pcall(getTime)
    if not ok or type(now) ~= "number" or now ~= now then return nil end
    return now
end

local function noteSlotFill(tooltip, bag, slot)
    lastSlotFill.tooltip = tooltip
    lastSlotFill.owner = plainValue(answerOf(methodOf(tooltip, "GetOwner"), tooltip))
    lastSlotFill.bag, lastSlotFill.slot = bag, slot
    lastSlotFill.at = frameClock()
end

-- Kept raw, secrets included: `filledSlot` validates them.
local function onSetBagItem(tooltip, bag, slot)
    noteSlotFill(tooltip, bag, slot)
end

-- The main-bank slot an inventory fill showed, or nil. `BankButtonIDToInvSlotID` confirms it both
-- ways, so no offset is assumed.
local function bankSlotOf(unit, invSlot)
    if readableString(unit) ~= "player" then return nil end
    local toInv = rawget(_G, "BankButtonIDToInvSlotID")
    local bank = rawget(_G, "BANK_CONTAINER")
    if type(toInv) ~= "function" or type(bank) ~= "number" then return nil end
    local inv = readableInteger(invSlot, 1, 1000)
    if not inv then return nil end
    local okFirst, first = pcall(toInv, 1)
    first = okFirst and readableInteger(first, 1, 1000) or nil
    if not first then return nil end
    local slot = inv - first + 1
    if slot < 1 or slot > MAX_SLOT_INDEX then return nil end
    local okBack, back = pcall(toInv, slot)
    if not okBack or back ~= inv then return nil end
    return bank, slot
end

-- A fill that is not a main-bank slot still replaces the record, so an old slot cannot outlive it.
local function onSetInventoryItem(tooltip, unit, invSlot)
    local okSlot, bag, slot = pcall(bankSlotOf, unit, invSlot)
    if not okSlot then bag, slot = nil, nil end
    noteSlotFill(tooltip, bag, slot)
end

local function installSlotFillHooks(tooltip)
    local hook = rawget(_G, "hooksecurefunc")
    if type(hook) ~= "function" or type(tooltip) ~= "table" then return end
    if methodOf(tooltip, "SetBagItem") then pcall(hook, tooltip, "SetBagItem", onSetBagItem) end
    if methodOf(tooltip, "SetInventoryItem") then
        pcall(hook, tooltip, "SetInventoryItem", onSetInventoryItem)
    end
end

-- Classic names no slot, so it is read off the tooltip's owner:
-- 1. a Blizzard container or main-bank button, or one with `GetBagID`; a frame's id defaults to 0,
--    so no other id is trusted
-- 2. a Bagnon button, by `GetSlot`
-- 3. the last slot fill the same owner made, which the client's 0.2 s refill needs
local function legacySlot(tooltip)
    local owner = plainValue(answerOf(methodOf(tooltip, "GetOwner"), tooltip))
    if type(owner) ~= "table" then return nil end
    -- A cached copy was filled from a link, whatever slot the button names.
    local isCached = methodOf(owner, "IsCached")
    if isCached then
        local okCached, cached = pcall(isCached, owner)
        if not okCached or cached then return nil end
    end
    local slot = answerOf(methodOf(owner, "GetID"), owner)
    local getBag = methodOf(owner, "GetBagID")
    if getBag then return answerOf(getBag, owner), slot end
    local parent = answerOf(methodOf(owner, "GetParent"), owner)
    if blizzardSlotParent(parent, owner) then
        return answerOf(methodOf(parent, "GetID"), parent), slot
    end
    -- Rule 2, only for a button that said above that it is not a cached copy.
    local getSlot = methodOf(owner, "GetSlot")
    if getSlot and isCached then
        local okSlot, bag, bagSlot = pcall(getSlot, owner)
        if okSlot then return bag, bagSlot end
    end
    -- Rule 3.
    if rawequal(lastSlotFill.tooltip, tooltip) and rawequal(lastSlotFill.owner, owner) then
        local now, at = frameClock(), lastSlotFill.at
        if now and at and now >= at and now - at <= SLOT_FILL_TTL then
            return lastSlotFill.bag, lastSlotFill.slot
        end
    end
    return nil
end

-- The pinned window shows a link, so it never has a slot.
local function filledSlot(tooltip, slotOf)
    local containers = BBB.Containers
    if not slotOf or tooltip == rawget(_G, "ItemRefTooltip") or type(containers) ~= "table" then
        return nil
    end
    local okSlot, rawBag, rawSlot = pcall(slotOf, tooltip)
    if not okSlot then return nil end
    local bag = readableInteger(rawBag, tonumber(containers.MIN_CONTAINER_INDEX) or -1,
        tonumber(containers.MAX_CONTAINER_INDEX) or 32)
    local slot = readableInteger(rawSlot, 1, MAX_SLOT_INDEX)
    if not (bag and slot) then return nil end
    return bag, slot
end

-- The slot's count, whether it is bound and whether no merchant buys it, read once a draw. Nil when
-- it does not hold the hovered item.
local function shownStack()
    if draw.read or not draw.bag then return draw.count, draw.bound, draw.noValue end
    draw.read = true
    local read = BBB.Containers.slotItem
    if type(read) ~= "function" then return nil end
    local ok, held, count, bound, noValue = pcall(read, draw.bag, draw.slot)
    if not ok or readableInteger(held, 1, 2 ^ 31) ~= draw.itemId then return nil end
    draw.count, draw.bound = readableInteger(count, 1, MAX_TOOLTIP_STACK), plainValue(bound) == true
    draw.noValue = plainValue(noValue)
    return draw.count, draw.bound, draw.noValue
end

-- A bound stack cannot be sold, and past 2^53 the total would not be exact.
local function addStackRow(tooltip, unit)
    if not switch.stack or type(unit) ~= "number" or unit ~= unit or unit < 0 then return end
    local count, bound = shownStack()
    if not count or count < 2 or bound or draw.never then return end
    local total = unit * count
    if total >= 2 ^ 53 then return end
    local text = BBB:FormatMoneyIcons(total)
    if not text then return end
    addRow(tooltip, BBB.FormatLabel("TOOLTIP_STACK_TOTAL", "stack of %d", count), text)
end

-- The last occurrence wins, as in the delivery's own column map.
local function columnOf(fields, wanted)
    local column
    for i, name in ipairs(fields) do
        if name == wanted then column = i end
    end
    return column
end

-- On WoW Forever an item the newest complete scan did not list (flag 32 of `valueFlags`) may carry
-- the buyout it was last seen at. It draws dim under the market value, and not at all without that
-- flag, some confidence and an age that can be stated.
local function notListedNow(fields, row)
    local column = columnOf(fields, "valueFlags")
    local flags = column and row[column]
    return type(flags) == "number" and flags >= 0 and flags < 2 ^ 31
        and flags == math.floor(flags) and math.floor(flags / 32) % 2 == 1
end

local function addLastSeenLine(tooltip, fields, row, itemObservedAt)
    if type(fields) ~= "table" or type(row) ~= "table" then return end
    local column = columnOf(fields, "lastSeenBuyout")
    local seen = column and tonumber(row[column])
    if not seen or seen ~= seen or seen < 1 or not notListedNow(fields, row) then return end
    local confidenceColumn = columnOf(fields, "confidence")
    local confidence = confidenceColumn and row[confidenceColumn]
    if not (type(confidence) == "number" and confidence > 0) then return end
    local now = BBB:ServerNow()
    if type(itemObservedAt) ~= "number" or type(now) ~= "number" or itemObservedAt > now then
        return
    end
    local money = BBB:FormatMoneyIcons(seen)
    if not money then return end
    addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_LAST_SEEN", "last seen %s", money) .. BBB.JoinSeparator()
        .. label("TOOLTIP_NOT_IN_NEWEST_SCAN", "not in the newest scan"))
end

-- ── Sales and trend (Retail and WoW Forever) ────────────────────────────────
--
-- Optional delivered cells, for display only. `soldPerDay`, `soldPerDayLow` and `soldPerDayHigh`
-- are hundredths of a unit, `soldPerDayTier` is 1 low, 2 medium or 3 high, and `trend1d`, `trend3d`
-- and `trend7d` are the price now in permille of the price that long ago.
function BBB:TooltipTrendOffered()
    return retailOrForever(self)
end

local MAX_TREND_PERMILLE = 100000

local function wholeNumber(value)
    if type(value) ~= "number" or value ~= value or value < 0 or value >= 2 ^ 53
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function cellOf(fields, row, name)
    local column = columnOf(fields, name)
    return column and row[column]
end

-- A value with a digit in it is not a decimal mark.
local function decimalMark()
    local mark = rawget(_G, "DECIMAL_SEPERATOR")
    if type(mark) ~= "string" or mark == "" or #mark > 4 or mark:find("%d") then return "." end
    return mark
end

local function groupedWhole(n)
    local text = ("%.0f"):format(n)
    if type(BBB.GroupDigits) ~= "function" then return text end
    local ok, grouped = pcall(BBB.GroupDigits, text)
    if ok and type(grouped) == "string" then return grouped end
    return text
end

-- Whole units, since nobody sells part of an item. A positive figure that rounds to none is "<1",
-- never 0.
local function perDayText(hundredths)
    local whole = math.floor((hundredths + 50) / 100)
    if whole == 0 and hundredths > 0 then return "<1" end
    return groupedWhole(whole)
end

local function changeText(permille)
    local delta = permille - 1000
    if delta == 0 then return "0%" end
    local sign = delta > 0 and "+" or "-"
    local size = delta > 0 and delta or -delta
    if size >= 1000 then return sign .. groupedWhole(math.floor((size + 5) / 10)) .. "%" end
    return ("%s%d%s%d%%"):format(sign, math.floor(size / 10), decimalMark(), size % 10)
end

-- Three zeros mean "not known", so this needs a positive high end and a point inside its range.
-- `plain` leaves the range out.
local function soldPerDayText(point, low, high, plain)
    high = wholeNumber(high)
    if not high or high <= 0 then return nil end
    point, low = wholeNumber(point), wholeNumber(low)
    if not (point and low) or low > point or point > high then return nil end
    local pointText = perDayText(point)
    if plain then return pointText end
    local lowText, highText = perDayText(low), perDayText(high)
    if lowText == pointText and highText == pointText then return pointText end
    return BBB.FormatLabel("TOOLTIP_SOLD_PER_DAY_RANGE", "%s (%s-%s)", pointText, lowText,
        highText)
end

local function playerSpan(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    return type(preference) == "table" and preference.change or nil
end

--- The words of the sales and trend rows, for the tooltip and the Market's band. Takes the
--- delivered cells as they are and returns two pairs of label and figure; a figure is nil when its
--- cells are unusable, and all four are nil on Classic. `span` is "1d" or "7d", else 3 days; nil
--- reads the player's setting.
function BBB:SalesTrendRows(point, low, high, trend1d, trend3d, trend7d, span, plain)
    if not self:TooltipTrendOffered() then return nil end
    if span == nil then
        local ok, read = pcall(playerSpan, self)
        span = ok and read or nil
    end
    local permille, changeLabel
    if span == "1d" then
        permille = trend1d
        changeLabel = label("TOOLTIP_CHANGE_1D", "price change, 24 hours")
    elseif span == "7d" then
        permille = trend7d
        changeLabel = label("TOOLTIP_CHANGE_7D", "price change, 7 days")
    else
        permille = trend3d
        changeLabel = label("TOOLTIP_CHANGE_3D", "price change, 3 days")
    end
    permille = wholeNumber(permille)
    local change = nil
    if permille and permille > 0 and permille <= MAX_TREND_PERMILLE then
        change = changeText(permille)
    end
    return label("TOOLTIP_SOLD_PER_DAY", "est. sold per day"),
        soldPerDayText(point, low, high, plain), changeLabel, change
end

-- A delivery that names no tier carries no low estimate, so its figures draw while Medium or High
-- is on.
local function soldTierShown(tier, low, medium, high)
    if tier == 1 then return low end
    if tier == 2 then return medium end
    if tier == 3 then return high end
    return medium or high
end

-- The Prices switch is not asked: it is the item tooltip's, and a list row is not one.
local function soldCellText(addon, quote)
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    if type(preference) ~= "table" then return nil end
    local sold = preference.sold
    if sold == nil then sold = preference.trend ~= false end
    local untiered = not addon:TooltipSoldTiersOffered()
    if sold ~= true or not soldTierShown(quote.soldPerDayTier,
        untiered or preference.soldLow ~= false, untiered or preference.soldMedium ~= false,
        untiered or preference.soldHigh ~= false) then
        return nil
    end
    return soldPerDayText(quote.soldPerDay, quote.soldPerDayLow, quote.soldPerDayHigh, true)
end

--- The sold per day cell of a list row, or nil where the switches hide it or nothing is known. "~"
--- marks it as an estimate; `named` leaves that off, for a place whose own label says so.
function BBB:SoldPerDayCell(quote, named)
    if type(quote) ~= "table" or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED
        or not self:TooltipTrendOffered() then
        return nil
    end
    local ok, text = pcall(soldCellText, self, quote)
    if not ok or type(text) ~= "string" then return nil end
    -- Under a list's short heading a bare number would read as a count of sales.
    if named ~= true and text:find("^%d") then return "~" .. text end
    return text
end

-- An estimate the data itself calls weak draws dim (`draw.weak`).
local function trendRows(fields, row)
    if type(fields) ~= "table" or type(row) ~= "table" then return nil end
    local point, lowEnd, highEnd, trend1d, trend3d, trend7d
    local tier = cellOf(fields, row, "soldPerDayTier")
    draw.weak = tier == 1
    if switch.sold and soldTierShown(tier, switch.soldLow, switch.soldMedium, switch.soldHigh) then
        point, lowEnd, highEnd = cellOf(fields, row, "soldPerDay"),
            cellOf(fields, row, "soldPerDayLow"), cellOf(fields, row, "soldPerDayHigh")
    end
    if switch.trend then
        trend1d, trend3d, trend7d = cellOf(fields, row, "trend1d"),
            cellOf(fields, row, "trend3d"), cellOf(fields, row, "trend7d")
    end
    return BBB:SalesTrendRows(point, lowEnd, highEnd, trend1d, trend3d, trend7d,
        switch.span or "3d", not switch.range)
end

-- ── Every held variant (WoW Forever) ────────────────────────────────────────
--
-- One row for each variant of a weapon or armor piece the delivery has a figure for: the hovered
-- one first, the rest cheapest first. Figures come through the quote, so the list shows nothing the
-- quote would not. A hover folds a long list; the pinned window and the long form do not.
BBB.TOOLTIP_VARIANT_ROWS = BBB.TOOLTIP_VARIANT_ROWS or 10
BBB.TOOLTIP_VARIANT_MIN_HIDDEN = BBB.TOOLTIP_VARIANT_MIN_HIDDEN or 3

--- The suffix names ship on WoW Forever alone.
function BBB:TooltipVariantsOffered()
    local getVersion = self.GetGameVersion
    if type(getVersion) ~= "function" or type(self.ItemSuffixName) ~= "function" then
        return false
    end
    local ok, version = pcall(getVersion, self)
    return ok and version == "forever"
end

-- Reused across draws. `order` holds positions in `ids`, without the hovered variant's.
local variantScratch = { ids = {}, quotes = {}, order = {} }

-- Rows with a min buyout stand before those with only a market value.
local function variantBefore(a, b)
    local qa, qb = variantScratch.quotes[a], variantScratch.quotes[b]
    if (qa.buyout ~= nil) ~= (qb.buyout ~= nil) then return qa.buyout ~= nil end
    local fa, fb = qa.buyout or qa.market, qb.buyout or qb.market
    if fa ~= fb then return fa < fb end
    return variantScratch.ids[a] < variantScratch.ids[b]
end

-- A bonus the shipped table does not know is named by what the client adds to the item's name:
-- after it, or before it on koKR.
local function variantName(itemId, variant)
    local suffix = BBB:ItemSuffixOfBonus(variant)
    local name = suffix and BBB:ItemSuffixName(suffix)
    if name then return name end
    local items = rawget(_G, "C_Item")
    local byId = type(items) == "table" and items.GetItemNameByID or nil
    if type(byId) == "function" then
        local okFull, full = pcall(byId, ("item:%d::::::::::::1:%d"):format(itemId, variant))
        local okBase, base = pcall(byId, itemId)
        full, base = okFull and readableString(full), okBase and readableString(base)
        if full and base and #full > #base + 1 then
            local getLocale = rawget(_G, "GetLocale")
            local okLocale, locale = false, nil
            if type(getLocale) == "function" then okLocale, locale = pcall(getLocale) end
            if okLocale and locale == "koKR" then
                if full:sub(-#base - 1) == " " .. base then return full:sub(1, #full - #base - 1) end
            elseif full:sub(1, #base + 1) == base .. " " then
                return full:sub(#base + 2)
            end
        end
    end
    return label("TOOLTIP_VARIANT_UNNAMED", "unnamed variant")
end

-- `leadStamp` and `leadScan` are what our named row already dates, so the list need not repeat it.
-- A variant whose figures the switches hide is not listed. Nor is the hovered one where the leading
-- row already said it has no price, or where a listing the player saw since leads.
local function addVariantRows(tooltip, itemId, priceVariant, leadStamp, leadScan, showBuyout,
    showMarket, saidNoPrice)
    if not BBB:TooltipVariantsOffered() or foreverPlainItem(itemId) then return end
    local scratch = variantScratch
    local ids, quotes, order = scratch.ids, scratch.quotes, scratch.order
    local n = BBB:PriceVariantIds(itemId, ids)
    if n == 0 then return end
    local held, hoveredAt = 0, nil
    for i = 1, n do
        local quote = quotes[i]
        if quote == nil then
            quote = {}
            quotes[i] = quote
        end
        local read = BBB:ItemPriceQuote(itemId, quote, ids[i])
        if read then
            if not showBuyout then read.buyout = nil end
            if not showMarket then read.market = nil end
        end
        if read and read.variantExact and (read.buyout or read.market) then
            if ids[i] == priceVariant then
                if not draw.seen then hoveredAt = i end
            else
                held = held + 1
                order[held] = i
            end
        end
    end
    for i = #order, held + 1, -1 do order[i] = nil end
    -- The hovered variant alone would only repeat the leading row.
    if held == 0 then return end
    table.sort(order, variantBefore)
    local lead = (priceVariant ~= nil and not (saidNoPrice and hoveredAt == nil)) and 1 or 0
    local rows = held + lead
    local shown = rows
    local foldable = tooltip ~= rawget(_G, "ItemRefTooltip")
        and rows - BBB.TOOLTIP_VARIANT_ROWS >= BBB.TOOLTIP_VARIANT_MIN_HIDDEN
    if foldable then unfolds[tooltip] = true end
    if foldable and not longForm() then shown = BBB.TOOLTIP_VARIANT_ROWS end
    -- Whether one age row can date every row shown, and whether the closing row already does.
    local shared, same, stated = nil, true, leadStamp ~= nil
    for k = 1, shown do
        local at = k > lead and order[k - lead] or hoveredAt
        local quote = at and quotes[at]
        if quote then
            local stamp = quote.buyout and quote.asOf or quote.marketAsOf
            local ownScan = quote.fromScan and quote.buyout ~= nil
            local age = itemAgeText(stamp, ownScan)
            noteStillAgeChange(stamp)
            if shared == nil then shared = age elseif age ~= shared then same = false end
            if stamp ~= leadStamp or (ownScan or false) ~= leadScan or quote.fromPeer then stated = false end
        end
    end
    local labelR, labelG, labelB = layout.labelColor()
    for k = 1, shown do
        local at = k > lead and order[k - lead] or hoveredAt
        local quote = at and quotes[at]
        local text = variantName(itemId, at and ids[at] or priceVariant)
        -- With the min buyout hidden every row is a market value, so none is labelled as one.
        if quote and not quote.buyout and showBuyout then
            text = BBB.FormatLabel("TOOLTIP_VARIANT_MARKET", "%s · market value", text)
        end
        if k <= lead then
            text = BBB.FormatLabel("TOOLTIP_VARIANT_THIS", "%s · this one", text)
        end
        if quote and not same then
            ageQuery.asOf = quote.buyout and quote.asOf or quote.marketAsOf
            ageQuery.fromScan = quote.fromScan and quote.buyout ~= nil
            local age = BBB:PriceAgeText(ageQuery, nil, true, true)
            if type(age) == "string" then text = text .. BBB.JoinSeparator() .. age end
        end
        -- White is for the hovered piece's own price.
        local r, g, b, fr, fg, fb = labelR, labelG, labelB, labelR, labelG, labelB
        if k <= lead then r, g, b, fr, fg, fb = 1, 0.82, 0, 1, 1, 1 end
        if quote then
            tooltip:AddDoubleLine(layout.opened(text),
                BBB:FormatMoneyIcons(quote.buyout or quote.market), r, g, b, fr, fg, fb)
        else
            local mr, mg, mb = layout.dimColor()
            tooltip:AddDoubleLine(layout.opened(text), "—", r, g, b, mr, mg, mb)
        end
    end
    if same and not stated and type(shared) == "string" then
        addAgeRow(tooltip, label("PREF_TOOLTIP_VARIANTS_LABEL", "Variants") .. BBB.JoinSeparator() .. shared)
    end
    if shown < rows then
        addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_VARIANTS_FOLDED",
            "%d of %d variants · hold %s for all", shown, rows, BBB:TooltipLongFormKeys()))
    end
end

-- The first row for a variant with no price of its own: "no price", or what it was last seen at.
-- Dim, since neither is a live figure, and never a word on whether the variant is listed now. The
-- age has a row of its own, in one unit, so that translations fit. Returns true only when it said
-- "no price".
local LEAD_SEEN_AGE = { units = 1 }

local function addUnpricedLead(tooltip, seenCopper, seenAt, own)
    local now = BBB:ServerNow()
    local money, age
    if type(seenCopper) == "number" and type(seenAt) == "number" and type(now) == "number"
        and seenAt <= now then
        money = BBB:FormatMoneyIcons(seenCopper)
        age = BBB.AgeAgoText(now - seenAt, LEAD_SEEN_AGE)
    end
    local this = label("TOOLTIP_VARIANT_UNPRICED_LABEL", "this variant")
    if not money or type(age) ~= "string" then
        addPriceRow(tooltip, this, label("TOOLTIP_VARIANT_UNPRICED", "no price"), true)
        return true
    end
    noteStillAgeChange(seenAt)
    addPriceRow(tooltip, this, BBB.FormatLabel("TOOLTIP_LAST_SEEN", "last seen %s", money), true)
    addAgeRow(tooltip, own and itemAgeText(seenAt, true) or BBB.FormatLabel("TOOLTIP_SEEN_AGED", "seen %s", age))
end

-- The last price seen of the hovered item or variant, and the words that date it.
local function lastSighting()
    local copper, at, own = BBB:PriceVariantLastSeen(draw.itemId, draw.variant)
    local now = BBB:ServerNow()
    if type(copper) ~= "number" or type(at) ~= "number" or type(now) ~= "number" or at > now then return nil end
    local money, age = BBB:FormatMoneyIcons(copper), BBB.AgeAgoText(now - at, LEAD_SEEN_AGE)
    if type(money) ~= "string" or type(age) ~= "string" then return nil end
    noteStillAgeChange(at)
    return money, own and itemAgeText(at, true) or BBB.FormatLabel("TOOLTIP_SEEN_AGED", "seen %s", age)
end

-- ── What the auction house showed the player (Retail and WoW Forever) ───────
--
-- A listing the player looked at this session leads when it is newer than the leading figure and at
-- another price. A newer page scan only adds a row beside the leading figure. Both are for display
-- only, and both hide with the min buyout.
function BBB:TooltipSeenOffered()
    if not retailOrForever(self) then return false end
    return (self.AH_SEEN_ENABLED == true and type(self.AHSeenPrice) == "function")
        or (self.AH_WALK_ENABLED ~= false and type(self.PageScanPrice) == "function")
end

local function statedStamp(stamp)
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 then return nil end
    return stamp
end

-- `leadAt` and `leadCopper` belong to the figure the block leads with: a reading must be newer and
-- at another price. A nil `leadAt` counts as older than any reading.
local function houseReading(read, leadAt, leadCopper)
    if type(read) ~= "function" then return nil end
    local ok, unit, at = pcall(read, BBB, draw.itemId, draw.variant)
    if not ok or type(unit) ~= "number" or type(at) ~= "number" then return nil end
    if (leadAt ~= nil and at <= leadAt) or unit == leadCopper then return nil end
    return unit, at
end

local function shortAge(at)
    if type(at) ~= "number" then return nil end
    local now = BBB:ServerNow()
    if type(now) ~= "number" or at > now then return nil end
    return BBB.AgeAgoText(now - at, LEAD_SEEN_AGE)
end

-- Leads only when both its price and its age can be drawn.
local function seenLead(leadAt, leadCopper)
    if not (switch.seen and switch.buyout) then return nil end
    local unit, at = houseReading(BBB.AHSeenPrice, leadAt, leadCopper)
    if not unit or type(shortAge(at)) ~= "string" or not BBB:FormatMoneyIcons(unit) then return nil end
    return unit, at
end

-- A price this far under the figure beside it looks like bait, and a browse row has no depth to
-- tell by.
local function pageFarUnder(unit, figure)
    if type(BBB.BaitPercent) ~= "function" then return false end
    local ok, percent = pcall(BBB.BaitPercent, BBB)
    if not ok or type(percent) ~= "number" then return false end
    return unit * 100 < figure * (100 - percent)
end

-- `figure` is the leading figure, nil when it is not the hovered item's own.
local function addPageRow(tooltip, leadAt, leadCopper, figure)
    if type(figure) ~= "number" or switch.kept or not (switch.seen and switch.buyout) then return end
    local unit, at = houseReading(BBB.PageScanPrice, leadAt, leadCopper)
    if not unit or pageFarUnder(unit, figure) then return end
    local age, money = shortAge(at), BBB:FormatMoneyIcons(unit)
    if type(age) ~= "string" or type(money) ~= "string" then return end
    noteStillAgeChange(at)
    addRow(tooltip, BBB.FormatLabel("TOOLTIP_PAGE_SCAN", "your page scan · %s", age), money)
end

-- ── What to do with it (Retail and WoW Forever) ─────────────────────────────
--
-- One switch covers the sell word and the auction count. The count is of listings, not units.
function BBB:TooltipSellOffered()
    return retailOrForever(self) and type(self.StackSellAdvice) == "function"
end

function BBB:TooltipSellShown()
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED and self:TooltipSellOffered() and switchedOn()
        and switch.sell == true
end

-- `own` is the count from the player's own scan, for when there is no delivered row.
local function auctionsText(fields, row, own)
    local n = own
    if type(fields) == "table" and type(row) == "table" then n = cellOf(fields, row, "numAuctions") end
    if type(n) ~= "number" or n ~= n or n < 1 or n >= 2 ^ 31 or n ~= math.floor(n) then
        return nil
    end
    if n == 1 then return label("TOOLTIP_AUCTIONS_ONE", "1 auction") end
    return BBB.FormatLabel("TOOLTIP_AUCTIONS", "%s auctions", groupedWhole(n))
end

local function afterCut(total)
    return total - math.floor(total * (BBB:AHPostVendorCutBps() or 0) / 10000)
end

-- ── The copy under the pointer (Retail and WoW Forever) ─────────────────────

local copy = { listable = {} }

-- Whether no listing can take the very stack the tooltip was filled from, in the bags or in the bank
-- (BBB:SlotNeverListable): on a plain yes alone, a bound flag kept secret being none.
function copy.neverListed()
    if not (draw.bag and switch.plain) or type(BBB.SlotNeverListable) ~= "function" then return false end
    local count, bound = shownStack()
    if not count then return false end
    -- Asked anew at every draw: an item still loading is answered for by its slot alone.
    for id in pairs(copy.listable) do copy.listable[id] = nil end
    return BBB:SlotNeverListable(draw.bag, draw.slot, draw.itemId, bound, copy.listable)
end

-- Whether what such a copy costs at auction waits for the long form, as it does until the player asks for
-- it always. Asked only where there is a price to hold back or, on WoW Forever, a word that rests on none:
-- an item with neither reads no slot.
function copy.shut()
    if draw.never == nil then draw.never = copy.neverListed() end
    local waits = draw.never and not switch.bound
    -- In the long form too, since those prices go with the key.
    if waits then unfolds[draw.tooltip] = true end
    draw.shut = waits and not longForm()
    return draw.shut
end

-- Whether the player's Keep is what holds the stack back from every word: one he carries of an item he
-- keeps (BagSpace.lua). A stack he locked has a line of its own.
function copy.kept()
    if draw.held or not draw.bag or type(BBB.BagSpaceKeeps) ~= "function"
        or BBB:BagSpaceKeeps(draw.itemId) ~= true or not shownStack() then
        return false
    end
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        if bag == draw.bag then return true end
    end
    return false
end

-- The word for the bag slot the tooltip was filled from, "auction", "vendor", "disenchant" or
-- "keep", or nil. Beside "vendor", what he pays for the stack (`draw.pays`) and why: more than every
-- auction figure on hand, or, for grey goods, how little more the auction house brings; over a copy no
-- listing can take there is nothing to weigh. On a WoW Forever version with no price of its own only
-- "auction" can come: the bag ring's own test, on the cheapest of any version. A price that leads in the
-- place of the one the player holds, at `leadUnit` (a listing he saw since, or a guildmate's), must leave
-- the word true too, or there is none.
local function sellAdvice(leadUnit)
    if not draw.bag then return nil end
    local ok, word = pcall(BBB.StackSellAdvice, BBB, draw.itemId, draw.bag, draw.slot)
    if not ok or type(word) ~= "string" then return nil end
    local leadPays = true
    if leadUnit and word ~= "keep" then
        if type(BBB.SellAdviceHolds) ~= "function" then return nil end
        local okHolds, holds, pays = pcall(BBB.SellAdviceHolds, BBB, word, draw.itemId, draw.bag,
            draw.slot, leadUnit)
        if not okHolds or holds ~= true then return nil end
        leadPays = pays == true
    end
    if word ~= "vendor" then return word end
    local count, bound, noValue = shownStack()
    if not count then return word end
    if bound then
        local okUnit, unit = pcall(BBB.VendorSellValue, BBB, draw.itemId, draw.link, noValue)
        draw.pays = okUnit and type(unit) == "number" and BBB:FormatMoneyIcons(unit * count) or nil
        return word
    end
    local okFigures, vendor, figures, pays = pcall(BBB.StackSaleFigures, BBB, draw.itemId, draw.link, count,
        noValue)
    if not okFigures or type(figures) ~= "table" then return word end
    draw.pays = type(vendor) == "number" and vendor >= 1 and BBB:FormatMoneyIcons(vendor) or nil
    if leadPays and pays == true then
        return word, label("AUC_SOURCE_VENDOR_MORE_CUT", "a vendor pays more after the cut")
    end
    local net = leadUnit and afterCut(leadUnit * count) or figures.buyoutNet or figures.marketNet
    local more = net and vendor and net - vendor or 0
    local money = more >= 1 and BBB:FormatMoneyIcons(more)
    return word, money and BBB.FormatLabel("TOOLTIP_SELL_VENDOR_LITTLE", "only %s more at auction", money) or nil
end

-- A merchant who sells it for less than the min buyout. Not over his own goods, which already show
-- his price.
local function addMerchantRow(tooltip, buyout)
    if not (buyout and switch.merchant) or type(BBB.MerchantPriceFor) ~= "function"
        or modernFill(tooltip) == "GetMerchantItem" then
        return
    end
    local ok, copper, at = pcall(BBB.MerchantPriceFor, BBB, draw.itemId)
    if not ok or type(copper) ~= "number" or copper >= buyout then return end
    local money, age = BBB:FormatMoneyIcons(copper), shortAge(at)
    if type(money) ~= "string" then return end
    noteStillAgeChange(at)
    local text = label("TOOLTIP_MERCHANT", "a merchant sells it")
    if age then text = text .. BBB.JoinSeparator() .. BBB.FormatLabel("TOOLTIP_SEEN_AGED", "seen %s", age) end
    addRow(tooltip, text, money)
end

function BBB:TooltipMerchantOffered()
    return retailOrForever(self) and type(self.MerchantPriceFor) == "function"
end

-- What keeps the item in the bags, a need or a Warehouse rule, in the sell word's place, or nil (Needs.lua).
local function keepText(itemId, link)
    if type(BBB.LevelingKeepText) ~= "function" then return nil end
    local ok, text = pcall(BBB.LevelingKeepText, BBB, itemId, link)
    return ok and text or nil
end

local function buyText(tooltip, itemId)
    if type(BBB.NeedAtMerchant) ~= "function" or modernFill(tooltip) ~= "GetMerchantItem"
        or not BBB:TooltipSellShown() then
        return nil
    end
    local ok, _, text = pcall(BBB.NeedAtMerchant, BBB, itemId)
    return ok and text or nil
end

BBB.ITEM_LOCK_ATLAS = "communities-icon-lock"

--- The padlock keeps the line from reading as the game's own "Locked" on a lockbox. Where the
--- client lacks the atlas the words stand alone.
function BBB.ItemLockMark(words)
    if type(words) ~= "string" then return words end
    local textures = rawget(_G, "C_Texture")
    local read = type(textures) == "table" and textures.GetAtlasInfo or nil
    if type(read) ~= "function" then return words end
    local ok, info = pcall(read, BBB.ITEM_LOCK_ATLAS)
    if not ok or type(info) ~= "table" then return words end
    return ("|A:%s:12:10|a %s"):format(BBB.ITEM_LOCK_ATLAS, words)
end

local function heldLine(bag, slot)
    local held = bag and BBB.Containers.playerHeld
    if type(held) ~= "function" or held(bag, slot) ~= true then return nil end
    return BBB.ItemLockMark(label("TOOLTIP_ITEM_LOCK", "Locked"))
end

--- Only a count of the plain item, not of a variant. It lets the Market's row hover leave out its
--- own.
function BBB:TooltipCountsAuctions(itemId)
    local tooltip = rawget(_G, "GameTooltip")
    return itemId ~= nil and tooltip ~= nil and countShown[tooltip] == itemId
end

-- Whether the tooltip's owner is a list row that shows the item without prices (`itemHover =
-- "bare"` in UI/List.lua).
local function bareOwner(tooltip)
    local bare = BBB.TooltipBareOwners
    if type(bare) ~= "table" then return false end
    local owner = plainValue(answerOf(methodOf(tooltip, "GetOwner"), tooltip))
    if type(owner) ~= "table" then return false end
    local ok, listed = pcall(rawget, bare, owner)
    return ok and listed == true
end

--- A file that adds rows of its own to an item tooltip must add none when this is true: the item
--- finder's rows must carry no price.
function BBB:TooltipOwnerIsBare(tooltip) return bareOwner(tooltip) end

-- " · 3 h ago" for a figure older than the instant that dates the block; empty where both would
-- read the same.
local function olderAge(at, leadAt)
    local age = statedStamp(at) and shortAge(at)
    if type(age) ~= "string" or (leadAt ~= nil and (at >= leadAt or age == shortAge(leadAt))) then
        return ""
    end
    noteStillAgeChange(at)
    return BBB.JoinSeparator() .. age
end

-- ── What a piece brings disenchanted (WoW Forever) ──────────────────────────
--
-- What the materials bring on average after the auction house's cut, for a character who can
-- disenchant the piece. `net` is nil where one of them has no price. A refill of the same piece
-- within a second keeps the answer.
local materials = { link = nil, bag = nil, slot = nil, at = nil, made = nil }

local function readMaterials(itemId, link)
    if BBB:CanDisenchant() ~= true then return nil end
    local made = BBB:DisenchantFigures(itemId, link)
    if type(made) ~= "table" then return nil end
    local page = draw.bag and BBB.DestroyLocal
    if type(page) == "table" and type(page.slotRefused) == "function"
        and page.slotRefused(draw.bag, draw.slot) then
        return nil
    end
    return made
end

local function materialsOf(itemId, link)
    if link == nil or type(BBB.DisenchantFigures) ~= "function"
        or type(BBB.CanDisenchant) ~= "function" then
        return nil
    end
    local now = frameClock()
    if materials.link == link and materials.bag == draw.bag and materials.slot == draw.slot
        and materials.at ~= nil and now ~= nil and now >= materials.at and now - materials.at < 1 then
        return materials.made
    end
    local ok, made = pcall(readMaterials, itemId, link)
    materials.link, materials.bag, materials.slot = link, draw.bag, draw.slot
    materials.at, materials.made = now, ok and made or nil
    return materials.made
end

-- Whether the oldest price among the materials is from the player's own scan.
local function scanDatesMaterials(made)
    if type(BBB.ScanPriceFor) ~= "function" then return false end
    for _, part in ipairs(made.parts) do
        local ok, _, at = pcall(BBB.ScanPriceFor, BBB, part.itemId)
        if ok and at ~= nil and at == made.at then return true end
    end
    return false
end

-- A nil `money` means one of the materials has no price.
local function addDisenchantRow(tooltip, made, money, leadAt)
    addRow(tooltip, label("TOOLTIP_DISENCHANT", "disenchant") .. olderAge(made.at, leadAt),
        money and BBB.FormatLabel("TOOLTIP_ABOUT", "about %s", money)
            or label("TOOLTIP_VARIANT_UNPRICED", "no price"), not money)
end

-- What to do with the stack, first of all. A way that is not the auction house has a row of its
-- own, with how much, and `why`, at its right; "Auction it" waits for the price row it opens; "kept" is
-- the player's own word for it. `made` and `money`: what the piece's materials bring, `leadAt` the
-- instant the block is dated by.
local function addWord(tooltip, word, why, made, money, leadAt)
    if word == "auction" then
        draw.word = label("TOOLTIP_SELL_AUCTION", "Auction it")
    elseif word == "vendor" then
        local pays = draw.pays and why and draw.pays .. BBB.JoinSeparator() .. why or draw.pays
        addRow(tooltip, label("TOOLTIP_SELL_VENDOR", "Vendor it"), pays or why, not pays)
    elseif word == "disenchant" then
        addRow(tooltip, label("TOOLTIP_SELL_DISENCHANT", "Disenchant it")
            .. (money and olderAge(made.at, leadAt) or ""),
            money and BBB.FormatLabel("TOOLTIP_ABOUT", "about %s", money) or nil)
    elseif word == "kept" then
        addRow(tooltip, label("BAG_SPACE_KEEP", "Keep"))
    elseif word == "keep" then
        local text = keepText(draw.itemId, draw.link)
        if text then addRow(tooltip, text) end
    end
end

-- The block where no price row stands, nothing pricing the item, the switches hiding all that does, or
-- the copy being one no listing can take: the last price seen of it, but not of such a copy, dim like
-- every figure that is not live, and what the piece's materials bring, which waits for no key there.
-- The closing row dates the first, else the second. Answers whether anything stands on it.
local function addUnpricedBlock(tooltip, made, bring, heads, word, why)
    local money, words
    if switch.buyout and not draw.shut then money, words = lastSighting() end
    local at = bring and not money and statedStamp(made.at) or nil
    if at then
        draw.stamp, draw.fromScan = at, scanDatesMaterials(made)
        words = itemAgeText(at, draw.fromScan)
    end
    draw.words, draw.closes, draw.at = words, words and "named" or nil, at
    draw.priced = money ~= nil or bring ~= nil
    addWord(tooltip, word, why, made, bring, at)
    if money then
        addPriceRow(tooltip, draw.variant and label("TOOLTIP_VARIANT_UNPRICED_LABEL", "this variant")
            or label("TOOLTIP_LABEL", "min buyout each"),
            BBB.FormatLabel("TOOLTIP_LAST_SEEN", "last seen %s", money), true)
    end
    if draw.word then
        addRow(tooltip, draw.word)
        draw.word = nil
    end
    if (bring or heads) and word ~= "disenchant" then addDisenchantRow(tooltip, made, bring, at) end
    return not draw.first
end

-- Whether nothing supports the min buyout, and the market value, as what the item is worth. The
-- quote decides from `valueFlags`, so a row with none set is not quoted.
local leadQuote = {}

local function unsupportedFigures(fields, row)
    if type(fields) ~= "table" or type(row) ~= "table" or gameVersion(BBB) ~= "forever" then
        return false, false
    end
    local flags = cellOf(fields, row, "valueFlags")
    if type(flags) ~= "number" or flags == 0 then return false, false end
    local ok, quote = pcall(BBB.ItemPriceQuote, BBB, draw.itemId, leadQuote, draw.variant)
    if not ok or type(quote) ~= "table" then return false, false end
    return quote.buyoutUnsupported == true, quote.marketUnsupported == true
end

-- White is for the item's own live price. A figure nothing supports, and any variant's figure under
-- a variant with no price of its own, is dim and gets no stack total. With one source, a trusted
-- market value leads over an unsupported min buyout.
local function addPriceRows(tooltip, unit, money, marketUnit, marketMoney, named, fields, row)
    local buyoutLabel = draw.own and label("TOOLTIP_LABEL", "min buyout each")
        or label("TOOLTIP_ANY_VARIANT_MIN_BUYOUT", "min buyout each, any variant")
    local marketLabel = draw.any
        and label("TOOLTIP_MARKET_LABEL_ANY_VARIANT", "market value each, any variant")
        or label("TOOLTIP_MARKET_LABEL", "market value each")
    local unsure, marketUnsure = draw.unpriced and not draw.seen, draw.unpriced
    if not draw.unpriced then
        unsure, marketUnsure = unsupportedFigures(fields, row)
        -- The doubt is about the delivered listing, not about a cheaper one the player has seen
        -- since.
        if unsure and draw.seen and marketUnit and unit < marketUnit then unsure = false end
    end
    if money and marketMoney and unsure and not marketUnsure and not named then
        addPriceRow(tooltip, marketLabel, marketMoney)
        addStackRow(tooltip, marketUnit)
        addRow(tooltip, buyoutLabel, money, true)
        return
    end
    if money then
        addPriceRow(tooltip, buyoutLabel, money, unsure)
        if not unsure then addStackRow(tooltip, unit) end
        if named and draw.words then addNamedRow(tooltip) end
    end
    if marketMoney then
        addPriceRow(tooltip, marketLabel, marketMoney, marketUnsure)
        -- With no min buyout above it, the stack total is of the market value.
        if not (money or marketUnsure) then addStackRow(tooltip, marketUnit) end
    end
end

-- Leaves in `draw` what the rows after it need; `closeBlock` ends the block.
local function addPriceLine(tooltip, itemId, slotOf)
    if not itemId then return end
    -- A modern tooltip can be refilled with another item without a clear event, so whatever is
    -- pending for the last one stops first.
    stopItemAge(tooltip)
    stopRefRetraction(tooltip)
    stopRefWords(tooltip)
    wordsChangeAt = nil
    countShown[tooltip] = nil
    unfolds[tooltip] = nil
    -- The player's lock is no price, so its line comes before every gate on prices.
    local bag, slot = filledSlot(tooltip, slotOf)
    local held = heldLine(bag, slot)
    if held then
        local r, g, b = layout.heldColor()
        tooltip:AddLine(held, r, g, b)
        draw.held = true
    end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    -- The item finder's rows carry no price, or it would be a price lookup by name.
    if bareOwner(tooltip) then return end
    if not switchedOn() then return end
    -- A min buyout the player keeps does not wait for the key.
    if not (switch.kept or BBB:TooltipKeyHeld()) then return end
    draw.link = shownLink(tooltip)
    draw.variant = priceVariantOf(draw.link, itemId)
    draw.bag, draw.slot = bag, slot
    -- One read for the whole draw: with a read per figure, prices ending in between would draw one
    -- row and drop the other.
    local row, fields, expiresAt, downloadTime, observedAt,
        buyout, fromScan, scanAt, scanEndsAt, deliveredOpen, scanOpen,
        itemObservedAt, deliveredContinuous, scanContinuous,
        fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom, _, _, variantExact, _, _, ownAuctions =
        BBB:GetPriceRow(itemId, draw.variant)
    -- A base row may describe other versions for comparison only. Keep it out of quotes.
    if type(draw.variant) == "string" and not variantExact then
        row, fields, expiresAt, downloadTime, observedAt, buyout, fromScan, scanAt, scanEndsAt,
            deliveredOpen, scanOpen, itemObservedAt, deliveredContinuous, scanContinuous, fromPeer,
            peerAt, peerEndsAt, peerOpen, peerFrom = BBB:GetPriceRow(itemId)
    end
    if not deliveredContinuous and itemObservedAt then observedAt = itemObservedAt end
    -- A market value only ever comes delivered, since one scan cannot produce it. A zero is no
    -- price, here as in Bridge.lua, so the bag total agrees with this block.
    local minBuyout = type(buyout) == "number" and buyout >= 1 and BBB:FormatMoneyIcons(buyout) or nil
    local marketCol = row and fields and columnOf(fields, "marketValue")
    local marketValue = marketCol and BBB:FormatMoneyIcons(row[marketCol]) or nil
    local marketUnit = marketValue and math.floor(tonumber(row[marketCol]) or 0)
    if not (marketUnit and marketUnit >= 1) then marketValue = nil end
    if not deliveredContinuous and BBB.RetailVariantKey and row and fields and notListedNow(fields, row) then
        marketValue = nil
    end
    local priced = minBuyout ~= nil or marketValue ~= nil
    -- What the item costs at auction says nothing of a copy no listing can take.
    local known = priced
    if (known or switch.forever) and copy.shut() then minBuyout, marketValue, priced = nil, nil, false end
    -- A hidden min buyout takes the scans' part with it: every row left is the delivery's.
    if not switch.buyout then
        minBuyout = nil
        scanContinuous, scanEndsAt, peerEndsAt = false, nil, nil
    end
    if not minBuyout then fromScan, fromPeer = false, false end
    -- On Classic a market value with no buyout above it is the only figure, so the switch does not
    -- hide it.
    if marketValue and not switch.market and (switch.plain or minBuyout) then marketValue = nil end
    -- A variant with no figure of its own: the figures are any variant's, so the rows that would
    -- read as this one's (stack total, sales, trend, last seen) are not drawn from them.
    draw.unpriced = priced and draw.variant ~= nil and not variantExact
    local lastCopper, lastAt, lastOwn
    -- A last-seen price is a buyout, so it hides with that row.
    if draw.unpriced and switch.buyout then
        lastCopper, lastAt, lastOwn = BBB:PriceVariantLastSeen(itemId, draw.variant)
    end
    -- The instant our named row states: that of the source that leads.
    local datedAt
    if fromPeer then
        datedAt = statedStamp(peerAt)
    elseif fromScan then
        datedAt = statedStamp(scanAt)
    elseif deliveredContinuous then
        datedAt = statedStamp(itemObservedAt)
    else
        datedAt = statedStamp(observedAt) or statedStamp(downloadTime)
    end
    -- What the block leads with: an unpriced variant's last sighting, else the min buyout, else
    -- only the delivered rows' instant.
    local leadAt, leadCopper
    if draw.unpriced then
        leadAt, leadCopper = statedStamp(lastAt), lastCopper
    elseif priced then
        leadAt, leadCopper = datedAt, minBuyout and buyout or nil
    end
    local seenUnit, seenAt
    if not draw.shut then seenUnit, seenAt = seenLead(leadAt, leadCopper) end
    -- Where nothing else prices the item, that listing is the price to hold back.
    if seenUnit and copy.shut() then seenUnit = nil end
    if seenUnit then
        draw.seen, minBuyout, buyout = true, BBB:FormatMoneyIcons(seenUnit), seenUnit
        datedAt, leadAt, leadCopper = seenAt, seenAt, seenUnit
        fromScan, fromPeer = false, false
    end
    local soldLabel, sold, changeLabel, change
    if priced and (switch.trend or switch.sold) and row and not draw.unpriced then
        soldLabel, sold, changeLabel, change = trendRows(fields, row)
    end
    -- The word: asked where a figure stands for it to be weighed against, and of a copy no listing can
    -- take, whose word rests on none. What is still needed is said of an item with a price alone, and the
    -- player's Keep where there is no other word.
    local sells = switch.sell and BBB:TooltipSellOffered()
    local speaks = sells and not switch.kept
    local figures = minBuyout or marketValue or sold or change
    local word, why
    if speaks and (figures or draw.never) then
        word, why = sellAdvice(seenUnit or fromPeer and buyout or nil)
    end
    -- The disenchant row never takes the place of a row that is switched on. Without the long form
    -- it draws only in the line "Auction it" gave up by opening the price row, so the block grows
    -- no taller.
    local made = speaks and materialsOf(itemId, draw.link) or nil
    local bring = made and made.net and BBB:FormatMoneyIcons(made.net) or nil
    local heads = made ~= nil and longForm()
    draw.made = made
    if bring and not (figures or draw.never) then word, why = sellAdvice() end
    if word == "keep" and not (known or figures or bring) then word = nil end
    if speaks and word == nil and copy.kept() then word = "kept" end
    if not figures then
        -- The notice that prices ended is due only when no source is open, not when an open one
        -- lacks this item.
        if not (addUnpricedBlock(tooltip, made, bring, heads, word, why)
            or deliveredOpen or scanOpen or peerOpen) then
            noteWindowClosed()
        end
        return
    end
    -- Another variant link priced at its base item, such as Retail's bonus ids or a Classic random
    -- suffix, says "any variant" in its leading row.
    draw.any = draw.unpriced or (not variantExact and namesVariantOf(draw.link, itemId))
    -- A listing the player saw of the hovered variant is that variant's own price.
    draw.own = not draw.any or (draw.seen and draw.variant ~= nil) or false
    draw.led = draw.own and (draw.seen or fromPeer) and buyout or nil
    -- The count is only ever of the hovered item's own row.
    local count = sells and not draw.any and auctionsText(fields, row, ownAuctions) or nil
    -- Two sources: our name goes on the leading figure's age row, and the delivered rows' age
    -- closes the block.
    local delivered = not (fromScan or fromPeer or draw.seen)
    local twoSources = not delivered and minBuyout and (marketValue or sold or change) and true or false
    local dated = true
    if draw.seen then
        draw.words = BBB.FormatLabel("TOOLTIP_YOU_SAW_AGED", "you saw it %s", shortAge(seenAt))
        noteStillAgeChange(seenAt)
    elseif fromPeer then
        draw.words = peerAgeWords(peerAt, peerFrom)
    elseif fromScan and scanContinuous then
        draw.words, draw.stamp, draw.fromScan = itemAgeText(scanAt, true), scanAt, true
    elseif fromScan then
        draw.words = scanAgeWords(scanAt)
    elseif deliveredContinuous then
        draw.words, draw.stamp = itemAgeText(itemObservedAt, false), itemObservedAt
    else
        draw.words, dated, draw.ends = deliveredLeadWords(itemId, expiresAt, downloadTime, observedAt,
            scanEndsAt, scanContinuous, peerEndsAt)
    end
    draw.closes = draw.words and "named" or nil
    addWord(tooltip, word, why, made, bring, datedAt)
    -- A variant the player saw listed has that for its price.
    local saidNoPrice = draw.seen
        or draw.unpriced and not switch.kept and addUnpricedLead(tooltip, lastCopper, lastAt, lastOwn) or nil
    addPriceRows(tooltip, buyout, minBuyout, marketUnit, marketValue, twoSources, fields, row)
    -- A min buyout above it is itself the listing this line would deny.
    if not (minBuyout or draw.unpriced) and marketValue and switch.buyout then
        addLastSeenLine(tooltip, fields, row, itemObservedAt)
    end
    -- With no price row to open, the word gets a row of its own.
    local gaveUp = word == "auction" and not (draw.word or draw.unpriced)
    if draw.word then
        addRow(tooltip, draw.word)
        draw.word = nil
    end
    if gaveUp and bring and not heads then addDisenchantRow(tooltip, made, bring, datedAt) end
    addMerchantRow(tooltip, minBuyout and buyout)
    if sold then addRow(tooltip, soldLabel, sold, draw.weak) end
    if change then addRow(tooltip, changeLabel, change) end
    addPageRow(tooltip, leadAt, leadCopper,
        priced and not draw.unpriced and (minBuyout and buyout or marketValue and marketUnit) or nil)
    -- "Disenchant it" has said it already.
    if heads and word ~= "disenchant" then addDisenchantRow(tooltip, made, bring, datedAt) end
    -- The list shows the figures of these two switches, so it needs one of them.
    draw.list = switch.variants and (minBuyout or marketValue) and true
    draw.listAt = fromScan and scanAt or delivered and deliveredContinuous and itemObservedAt or nil
    draw.listScan = fromScan and true or false
    draw.saidNoPrice, draw.at = saidNoPrice, datedAt
    if twoSources then
        draw.words = deliveredRowsAge(observedAt, downloadTime, itemObservedAt, deliveredContinuous,
            not marketValue and "trend" or (sold or change) and "both" or "market")
        draw.closes, draw.right, draw.stamp = draw.words and "dated" or nil, count, nil
    elseif (delivered or (fromScan and ownAuctions ~= nil)) and dated then
        draw.right = draw.ends or count
    end
    -- A held price drew, so this player is owed the notice when prices end.
    if priced then windowSeen = true end
    draw.priced = true
end

-- ── Rows other files hang in the block (Retail and WoW Forever) ─────────────
-- A file adds rows to GameTooltip's block through `BBB:RegisterTooltipRows`, never through a
-- post-call of its own: "detail" under the price rows and in the pinned window too, "rows" under
-- everything else, "last" over the closing row. The block's gates are asked once, here. A hook's
-- rows are drawn only when it returns and each of its figures has an age, so one that fails costs
-- its own rows alone. WaylaidTooltip.lua draws a block of its own instead
-- (`BBB:RegisterTooltipBlock`).
local MAX_ROW_HOOKS = 4
local rowHooks, rowBlocks = { detail = {}, rows = {}, last = {} }, {}
local hookRows = { n = 0, kinds = {}, texts = {}, money = {}, dim = {}, open = false }
local hookWriter = {}

-- What a hook may read of the fill. `lines`: how many the tooltip had before ours, and `data` what the
-- game filled its own of them with. `ways()`: what the stack brings at auction after the cut, and at a
-- vendor. `older(at)`: " · 3 h ago" for an older figure, else empty. `words`: the closing row's source
-- and age.
local fill = { older = function(at) return olderAge(at, draw.at) end }

-- Nil where the closing row dates the delivered rows alone.
local function closingWords() return draw.closes == "named" and draw.words or nil end

-- What the stack brings at auction after the cut, and at a vendor. Nil where that way is shut or
-- the figure is not the stack's own. A newer price that leads (`draw.led`) is what the auction
-- brings.
local function stackWays()
    local count, bound, noValue = shownStack()
    if not count or fill.bag == nil then return nil, nil end
    local vendor, auction
    if count == 1 then
        local ways = BBB:GearOutlets(draw.itemId, fill.link, fill.bag, fill.slot) or {}
        vendor, auction = ways.vendor, ways.auction
    else
        local figures
        vendor, figures = BBB:StackSaleFigures(draw.itemId, fill.link, count, noValue)
        auction = type(figures) == "table" and (figures.buyoutNet or figures.marketNet) or nil
    end
    if draw.led then auction = afterCut(draw.led * count) end
    if auction and BBB:SlotNeverListable(fill.bag, fill.slot, draw.itemId, bound, {}) ~= false then
        auction = nil
    end
    -- A vendor pays less for a worn piece than its item says.
    if BBB:VendorStackDamaged(fill.bag, fill.slot) ~= false then vendor = nil end
    return wholeNumber(auction), wholeNumber(vendor)
end

function fill.ways()
    local ok, auction, vendor = pcall(stackWays)
    if not ok then return nil, nil end
    return auction and auction >= 1 and auction or nil, vendor and vendor >= 1 and vendor or nil
end

local function readFill(data)
    fill.link, fill.bag, fill.slot = draw.link, draw.bag, draw.slot
    fill.lines, fill.data = draw.lines, data
    fill.words = closingWords()
    fill.materials = draw.made
    fill.long = longForm()
end

local function bufferRow(kind, text, money, dim)
    local n = hookRows.n + 1
    hookRows.n = n
    hookRows.kinds[n], hookRows.texts[n], hookRows.money[n] = kind, text, money
    hookRows.dim[n] = dim == true
    return true
end

local function writable(text)
    return hookRows.open and type(text) == "string" and text ~= ""
end

--- Each call returns whether it took the row. `figure` takes whole copper. `age` dates the figures
--- above it, and `dated()` stands in its place where the closing row's `words` already say it.
--- `foldsOut()` says the hook has a long form, so the hover is rebuilt as that form's key moves.
function hookWriter.figure(text, copper, dim)
    if not writable(text) then return false end
    copper = wholeNumber(copper)
    local money = copper and BBB:FormatMoneyIcons(copper)
    if type(money) ~= "string" then return false end
    return bufferRow("figure", text, money, dim)
end

function hookWriter.pair(text, right, dim)
    if not writable(text) or type(right) ~= "string" then return false end
    return bufferRow("note", text, right, dim)
end

function hookWriter.note(text, dim)
    if not writable(text) then return false end
    return bufferRow("note", text, nil, dim)
end

function hookWriter.foldsOut()
    if hookRows.open then unfolds[draw.tooltip] = true end
end

function hookWriter.dated()
    if not hookRows.open or hookRows.n == 0 then return false end
    return bufferRow("dated")
end

function hookWriter.age(text)
    if not writable(text) or hookRows.n == 0 then return false end
    return bufferRow("age", text)
end

local function hookRowsDated()
    local undated = false
    for i = 1, hookRows.n do
        local kind = hookRows.kinds[i]
        if kind == "figure" then undated = true elseif kind ~= "note" then undated = false end
    end
    return not undated
end

local function flushHookRows(tooltip)
    for i = 1, hookRows.n do
        if hookRows.kinds[i] == "age" then
            addAgeRow(tooltip, hookRows.texts[i])
        elseif hookRows.kinds[i] ~= "dated" then
            addRow(tooltip, hookRows.texts[i], hookRows.money[i], hookRows.dim[i])
        end
    end
end

local function runRowHook(hook, tooltip, itemId, place)
    hookRows.n, hookRows.open = 0, true
    local ok = pcall(hook, tooltip, itemId, hookWriter, fill)
    hookRows.open = false
    return ok and (place == "detail" or hookRowsDated())
end

--- The way for another file to add rows to the block, on the modern tooltip only. `place` is
--- "detail" (under the price rows, on the pinned window too), "rows" (under everything else, the
--- default) or "last" (just above the closing row). The price gates are asked before `fn` runs. A
--- hook's rows are dropped whole when it raises or leaves a figure without an age row after it; a
--- detail needs none, since the closing row dates it.
function BBB:RegisterTooltipRows(fn, place)
    local hooks = rowHooks[place or "rows"]
    if type(fn) ~= "function" or hooks == nil then return false end
    for i = 1, #hooks do
        if hooks[i] == fn then return true end
    end
    if #hooks >= MAX_ROW_HOOKS then return false end
    hooks[#hooks + 1] = fn
    return true
end

--- For a file that draws its own rows, on the hover and the pinned window, above the closing row.
--- `fn(tooltip, data, words)` must ask every price gate itself and pass each row's text through
--- `BBB:TooltipRowText`.
function BBB:RegisterTooltipBlock(fn)
    if type(fn) ~= "function" then return false end
    rowBlocks[#rowBlocks + 1] = fn
    return true
end

--- Our name stands only on the block's first row, and only when no closing row will carry it.
function BBB:TooltipRowText(text)
    if type(text) ~= "string" then return text end
    local alone = draw.first and not draw.closes
    draw.first = false
    local lead = layout.named("")
    if text:sub(1, #lead) == lead then text = text:sub(#lead + 1) end
    return alone and layout.named(text) or layout.opened(text)
end

local function addHookedRows(tooltip, itemId, place, data)
    local hooks = rowHooks[place]
    if #hooks == 0 or not itemId then return end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    if (tooltip ~= GameTooltip and place ~= "detail") or bareOwner(tooltip) then return end
    if not switchedOn() or not BBB:TooltipKeyHeld() then return end
    readFill(data)
    for i = 1, #hooks do
        if runRowHook(hooks[i], tooltip, itemId, place) then flushHookRows(tooltip) end
    end
    hookRows.n = 0
end

-- ── The player's own max price (Retail and WoW Forever) ─────────────────────
--
-- The max price of the first Shopping line that holds the item, or "Any price". It is the player's
-- own figure, so it has no source or age and stays when prices end. An item on no list returns
-- before anything is built, since Retail runs this many times a second.
local listIndex = { generation = false, byItem = nil }

local function listLines(itemId)
    local read, generation = BBB.ShoppingLocalLists, nil
    if type(read) ~= "function" then return nil end
    if type(BBB.ShoppingLocalGeneration) == "function" then
        generation = BBB:ShoppingLocalGeneration()
    end
    if listIndex.byItem == nil or listIndex.generation ~= generation then
        local byItem, lists = {}, read(BBB) or {}
        -- What another character's press wrote stands behind every line of the player's own here.
        for pass = 1, 2 do
            for _, list in ipairs(lists) do
                for _, line in ipairs((list.others == true) == (pass == 2) and list.lines or {}) do
                    local id = tonumber(line.itemId)
                    if id ~= nil then
                        byItem[id] = byItem[id] or {}
                        byItem[id][#byItem[id] + 1] = line
                    end
                end
            end
        end
        listIndex.generation, listIndex.byItem = generation, byItem
    end
    return listIndex.byItem[itemId]
end

local function listLineFor(lines, itemId, variant)
    for _, line in ipairs(lines) do
        local suffix = tonumber(line.suffix)
        if line.retailKey then
            if line.retailKey == variant then return line end
        elseif suffix == nil or suffix == 0 then
            if variant == nil then return line end
        elseif variant ~= nil and type(BBB.ItemSuffixBonus) == "function"
            and BBB:ItemSuffixBonus(itemId, suffix) == variant then
            return line
        end
    end
    return nil
end

local function addListRow(tooltip, itemId)
    if not itemId or tooltip ~= GameTooltip or not retailOrForever(BBB) then return end
    local lines, buy = listLines(itemId), buyText(tooltip, itemId)
    if (lines == nil and buy == nil) or bareOwner(tooltip) then return end
    if not switchedOn() or not BBB:TooltipKeyHeld() then return end
    local line = lines and listLineFor(lines, itemId, priceVariantOf(shownLink(tooltip), itemId))
    local cap = line and wholeNumber(line.capCopper)
    local figure = cap and BBB:FormatMoneyIcons(cap)
        or line and not buy and label("SHOP_WATCH_ANY_PRICE", "Any price")
    if type(figure) == "string" then
        addRow(tooltip, label("TOOLTIP_SHOP_MAX", "your max price each"), figure)
    end
    if buy and draw.first then
        addRow(tooltip, buy)
    elseif buy then
        local r, g, b = layout.wordColor()
        tooltip:AddLine(layout.opened(buy), r, g, b)
    end
end

local function drawRows(tooltip, itemId, slotOf, data)
    draw.lines = readableNumber(answerOf(methodOf(tooltip, "NumLines"), tooltip))
    addPriceLine(tooltip, itemId, slotOf)
    if data ~= nil then
        addHookedRows(tooltip, itemId, "detail", data)
        if draw.list then
            addVariantRows(tooltip, itemId, draw.variant, draw.listAt, draw.listScan, switch.buyout,
                switch.market, draw.saidNoPrice)
        end
        addListRow(tooltip, itemId)
        addHookedRows(tooltip, itemId, "rows", data)
        for i = 1, #rowBlocks do pcall(rowBlocks[i], tooltip, data, closingWords()) end
        addHookedRows(tooltip, itemId, "last", data)
    end
    closeBlock(tooltip)
end

-- A fill that one of our own rows sets off draws nothing, since `draw` belongs to the outer one.
-- `data` is nil on Classic, which has the price block alone.
local function drawBlock(tooltip, itemId, slotOf, data)
    if draw.busy then return end
    beginDraw(tooltip, itemId)
    draw.busy = true
    local ok, err = pcall(drawRows, tooltip, itemId, slotOf, data)
    draw.busy = nil
    if not ok then error(err, 0) end
end

-- Feeds the public id-to-name index the desktop app reads.
local function noteItemName(itemId)
    if itemId and type(BBB.RecordItemName) == "function" then BBB:RecordItemName(itemId) end
end

-- Modern (Retail and WoW Forever)
local function onTooltipItem_Modern(tooltip, data)
    -- The item this call is about. `GetDisplayedItem` reads the tooltip's primary info and costs
    -- more, so it is only the fallback. A secret id counts as none, because comparing it raises.
    local itemId, secretId = nil, false
    data = plainValue(data)
    if type(data) == "table" then
        local okId, id = pcall(fieldOf, data, "id")
        itemId = okId and plainValue(id) or nil
        secretId = okId and type(id) ~= "nil" and itemId == nil
    end
    -- Behind a secret id the primary info may be another item, so it is not asked.
    if not itemId and not secretId and TooltipUtil and TooltipUtil.GetDisplayedItem then
        local okShown, _, _, id = pcall(TooltipUtil.GetDisplayedItem, tooltip)
        itemId = okShown and plainValue(id) or nil
    end
    -- The name index takes every frame that shows an item; prices go only to the two the player
    -- reads.
    noteItemName(itemId)
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
    drawBlock(tooltip, itemId, modernSlot, type(data) == "table" and data or {})
end

-- Legacy (every Classic flavor: Era/TBC/Mists)
local function onTooltipItem_Legacy(self)
    local itemId = tooltipItemId(self)
    if not itemId then return end
    noteItemName(itemId)
    -- Some Classic frames fire `OnTooltipSetItem` twice a fill. This mark, cleared by
    -- `OnTooltipCleared` before every refill, keeps the block single.
    if itemId and self.bbbPricedItem == itemId then return end
    self.bbbPricedItem = itemId
    drawBlock(self, itemId, legacySlot)
end

local function onTooltipCleared(self)
    stopItemAge(self)
    stopRefRetraction(self)
    stopRefWords(self)
    countShown[self] = nil
    unfolds[self] = nil
    self.bbbPricedItem = nil
end

local function onTooltipHidden(self)
    stopItemAge(self)
    stopRefRetraction(self)
    stopRefWords(self)
    countShown[self] = nil
    unfolds[self] = nil
end

-- Contained: another addon can replace these globals, and a raise would cost every hook after it.
local function hookScript(frame, script, fn)
    if type(frame) ~= "table" or type(frame.HookScript) ~= "function" then return false end
    return (pcall(frame.HookScript, frame, script, fn))
end

local function hookTooltipLifecycle(tooltip)
    hookScript(tooltip, "OnTooltipCleared", onTooltipCleared)
    hookScript(tooltip, "OnHide", onTooltipHidden)
end

-- Names only, never a price: Classic's comparison frames fire their own `OnTooltipSetItem`.
local function onTooltipName_Legacy(self)
    noteItemName(tooltipItemId(self))
end

-- As the key moves, a hover is rebuilt from the info the client filled it from, so the block comes
-- and goes with the pointer still. That rebuild drops every line the info does not hold, such as
-- the mailbox's COD amount or another addon's rows, so only a tooltip made of its info alone is
-- rebuilt. A hover the client refills itself is left to it.
local KEY_EVENTS = { LSHIFT = "shift", RSHIFT = "shift", LCTRL = "ctrl", RCTRL = "ctrl",
    LALT = "alt", RALT = "alt" }

-- Each tooltip's line count as its last build from an info ended (false where that proves nothing),
-- and the owner it was built for. The client keeps the info until the tooltip hides, so a frame
-- that takes the tooltip for text of its own still has the old item named. Our own weak tables:
-- nothing is written onto the frame.
local builtLines = setmetatable({}, { __mode = "k" })
local builtOwner = setmetatable({}, { __mode = "k" })

local function lineCount(tooltip)
    return readableNumber(answerOf(methodOf(tooltip, "NumLines"), tooltip))
end

local function ownerOf(tooltip)
    return plainValue(answerOf(methodOf(tooltip, "GetOwner"), tooltip))
end

-- An appended info can follow lines the owner wrote in between, which a rebuild would drop and no
-- count can see.
local function infoStandsFirst(info)
    if type(info) ~= "table" then return false end
    local ok, append = pcall(fieldOf, info, "append")
    if not ok then return false end
    if type(append) == "nil" then return true end
    return plainValue(append) == false
end

local function noteBuilt(tooltip, info)
    local primary = plainValue(answerOf(methodOf(tooltip, "GetPrimaryTooltipInfo"), tooltip))
    local count = infoStandsFirst(info) and rawequal(primary, plainValue(info))
        and lineCount(tooltip) or nil
    builtLines[tooltip] = count or false
    builtOwner[tooltip] = count and ownerOf(tooltip) or nil
end

local function onProcessInfo(tooltip, info) pcall(noteBuilt, tooltip, info) end

local function forgetBuilt(tooltip)
    builtLines[tooltip] = nil
    builtOwner[tooltip] = nil
end

local function recordBuilds(tooltip)
    local hook = rawget(_G, "hooksecurefunc")
    if type(hook) ~= "function" or not methodOf(tooltip, "ProcessInfo") then return end
    if pcall(hook, tooltip, "ProcessInfo", onProcessInfo) then
        hookScript(tooltip, "OnTooltipCleared", forgetBuilt)
        if methodOf(tooltip, "SetOwner") then pcall(hook, tooltip, "SetOwner", forgetBuilt) end
    end
end

-- `GameTooltip_OnUpdate` calls the owner's `UpdateTooltip`, else the tooltip's, every 0.2 s, and
-- that fill writes the owner's lines too.
local function refilledByClient(tooltip, owner)
    if methodOf(tooltip, "UpdateTooltip") then return true end
    return type(owner) == "table" and methodOf(owner, "UpdateTooltip") ~= nil
end

local function holdsItsBuildAlone(tooltip, owner)
    local built = builtLines[tooltip]
    return built and owner == builtOwner[tooltip] and lineCount(tooltip) == built
end

local function refillHover(tooltip)
    local rebuild, shown = methodOf(tooltip, "RebuildFromTooltipInfo"), methodOf(tooltip, "IsShown")
    if not (rebuild and shown) then return end
    local okShown, isShown = pcall(shown, tooltip)
    if not (okShown and plainValue(isShown)) or displayedItemId(tooltip) == nil
        or bareOwner(tooltip) then
        return
    end
    local owner = ownerOf(tooltip)
    if refilledByClient(tooltip, owner) or not holdsItsBuildAlone(tooltip, owner) then return end
    pcall(rebuild, tooltip)
end

-- The pinned window follows the hover's rule, and is refilled only when it has a long form or a
-- price to show.
local pinnedQuote = {}

local function refillPinnedForKey(folds)
    local tooltip = rawget(_G, "ItemRefTooltip")
    local shown = methodOf(tooltip, "IsShown")
    if not shown then return end
    local okShown, isShown = pcall(shown, tooltip)
    if not (okShown and plainValue(isShown)) then return end
    local itemId = displayedItemId(tooltip)
    if itemId == nil or not holdsItsBuildAlone(tooltip, ownerOf(tooltip)) then return end
    local ok, quote = pcall(BBB.ItemPriceQuote, BBB, itemId, pinnedQuote,
        priceVariantOf(shownLink(tooltip), itemId))
    if folds or ok and type(quote) == "table" and (quote.buyout or quote.market) then
        BBB:RefreshPinnedItemWindow()
    end
end

-- With prices switched off the key has nothing to show.
local function onModifierChanged(_, _, key)
    key = plainValue(key)
    local which = type(key) == "string" and KEY_EVENTS[key] or nil
    if which == nil or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    if not switchedOn() then return end
    local ok, chosen = pcall(chosenKey, BBB)
    if not ok then chosen = nil end
    -- The key that adds the long form to a block already shown.
    local adds = chosen == "shift" and "alt" or "shift"
    local tooltip = rawget(_G, "GameTooltip")
    if which == chosen or (which == adds and unfolds[tooltip]) then refillHover(tooltip) end
    local folds = (which == "shift" or which == adds) and unfolds[rawget(_G, "ItemRefTooltip")] == true
    if which == chosen or folds then refillPinnedForKey(folds) end
end

local function onEvent(frame, event, ...)
    if event == "PLAYER_LOGIN" then newLines.settle() else onModifierChanged(frame, event, ...) end
end

local function listen()
    local create = rawget(_G, "CreateFrame")
    if type(create) ~= "function" then return end
    local ok, frame = pcall(create, "Frame")
    local setScript, register = methodOf(frame, "SetScript"), methodOf(frame, "RegisterEvent")
    if not ok or not (setScript and register) then return end
    pcall(setScript, frame, "OnEvent", function(...) pcall(onEvent, ...) end)
    pcall(register, frame, "MODIFIER_STATE_CHANGED")
    pcall(register, frame, "PLAYER_LOGIN")
end

-- Blizzard draws cages in a separate frame. Its six pet parameters identify the species, level,
-- quality and sometimes a stat pair, never the exact breed. This comparison is display only.
function layout.petText(state)
    if not (BBB.IN_GAME_PRICE_DELIVERY_ENABLED and switchedOn() and switch.buyout
        and (switch.kept or BBB:TooltipKeyHeld())) then return nil end
    local best, at
    for breed = state.first, state.last, state.step do
        local key = BBB.RetailPetKey(state.species, state.level, state.quality, breed)
        local unit, stamp = BBB.GetRetailVariantPrice(key)
        if unit and (not best or unit < best) then best, at = unit, stamp end
    end
    local money, age = best and BBB:FormatMoneyIcons(best), at and shortAge(at)
    if not money or not age then return nil end
    local price = label("SHOP_ANY_VARIANT_MIN_BUYOUT", "Min buyout, any variant")
    return layout.named(age) .. "\n" .. price .. BBB.JoinSeparator() .. money, at
end

-- Repaint only our own line. The client returns it to a pool when the pet changes.
function layout.refreshPet(state)
    local frame, line = state.frame, state.line
    if not line then return end
    if not plainValue(frame:IsShown()) or plainValue(frame.speciesID) ~= state.species
        or plainValue(line:GetText()) ~= state.text then
        state.line = nil
        return
    end
    local text, at = layout.petText(state)
    local now, deadline = BBB:ServerNow(), BBB:PriceSurfaceExpiresAt()
    local due = at and itemAgeChangesAt(at, now)
    if due and type(deadline) == "number" then due = math.min(due, deadline) end
    if not due or due <= now then text = nil end
    if text ~= state.text then line:SetText(text or "") state.text = text end
    if not text then state.line = nil return end
    if state.due and state.due <= due then return end
    state.due = due
    if not BBB.ClientAfter(due - now, function()
        if state.due ~= due then return end
        state.due = nil
        pcall(layout.refreshPet, state)
    end) then
        state.line, state.due = nil, nil
        line:SetText("")
    end
end

function layout.petShown(state, species, level, quality, health, power, speed)
    state.line = nil
    species, level, quality = plainValue(species), plainValue(level), plainValue(quality)
    health, power, speed = plainValue(health), plainValue(power), plainValue(speed)
    local frame = state.frame
    if not readableInteger(species, 1, 4294967295) or not readableInteger(level, 1, 25)
        or not readableInteger(quality, 0, 6) or not readableInteger(health, 1, 65535)
        or not readableInteger(power, 1, 65535) or not readableInteger(speed, 1, 65535)
        or not plainValue(frame:IsShown()) or plainValue(frame.speciesID) ~= species then return end
    local first, last = BBB.RetailPetStatPair(species, level, quality, health, power, speed)
    state.species, state.level, state.quality = species, level, quality
    state.first, state.last, state.step = first or 3, last or 22, first and 10 or 1
    local text = layout.petText(state)
    if not text then return end
    local r, g, b = layout.labelColor()
    frame:AddLine(text, r, g, b, true)
    state.text, state.line = text, plainValue(frame.textLineAnchor)
    layout.refreshPet(state)
end

function layout.hookPet(name, frameName)
    local hook, frame = rawget(_G, "hooksecurefunc"), rawget(_G, frameName)
    if not BBB.RetailPetStatPair or type(hook) ~= "function" or type(rawget(_G, name)) ~= "function"
        or not methodOf(frame, "AddLine") or not methodOf(frame, "IsShown") then return end
    local state = { frame = frame }
    if not pcall(hook, name, function(...) pcall(layout.petShown, state, ...) end) then return end
    local function refresh() pcall(layout.refreshPet, state) end
    BBB:RegisterPriceSourcesListener(refresh)
    if BBB.RegisterScanSnapshotListener then BBB:RegisterScanSnapshotListener(refresh) end
end

function BBB:InitTooltip()
    -- `OnEnable` can run again, and a second registration would double every line.
    if self._tooltipInited then return end
    self._tooltipInited = true
    hookTooltipLifecycle(GameTooltip)
    hookTooltipLifecycle(ItemRefTooltip)
    if BBB.HAS_MODERN_TOOLTIP then
        local processor, enum = rawget(_G, "TooltipDataProcessor"), rawget(_G, "Enum")
        local types = type(enum) == "table" and enum.TooltipDataType or nil
        if type(processor) == "table" and type(processor.AddTooltipPostCall) == "function"
            and type(types) == "table" then
            pcall(processor.AddTooltipPostCall, types.Item, onTooltipItem_Modern)
        end
        recordBuilds(GameTooltip)
        recordBuilds(ItemRefTooltip)
        layout.hookPet("BattlePetToolTip_Show", "BattlePetTooltip")
        layout.hookPet("FloatingBattlePet_Show", "FloatingBattlePetTooltip")
        listen()
    else
        hookScript(GameTooltip, "OnTooltipSetItem", onTooltipItem_Legacy)
        -- For rule 3 of `legacySlot`. `ItemRefTooltip` shows links, which have no stack.
        installSlotFillHooks(GameTooltip)
        hookScript(ItemRefTooltip, "OnTooltipSetItem", onTooltipItem_Legacy)
        -- Appended one by one: a nil in an array literal would cut the loop below short.
        local nameOnly = {}
        nameOnly[#nameOnly + 1] = _G.ShoppingTooltip1
        nameOnly[#nameOnly + 1] = _G.ShoppingTooltip2
        nameOnly[#nameOnly + 1] = _G.ItemRefShoppingTooltip1
        nameOnly[#nameOnly + 1] = _G.ItemRefShoppingTooltip2
        -- Another addon can replace `EmbeddedItemTooltip`, and indexing a non-table would cost
        -- every hook below.
        local embedded = _G.EmbeddedItemTooltip
        local embeddedItem = type(embedded) == "table" and embedded.ItemTooltip or nil
        nameOnly[#nameOnly + 1] = type(embeddedItem) == "table" and embeddedItem.Tooltip
            or nil
        for _, frame in ipairs(nameOnly) do
            if type(frame) == "table" and type(frame.GetItem) == "function" then
                hookScript(frame, "OnTooltipSetItem", onTooltipName_Legacy)
            end
        end
    end
end
