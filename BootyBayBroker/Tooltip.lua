-- Tooltip.lua — the price block on item tooltips. The modern data API (Retail and WoW
-- Forever: TooltipDataProcessor post-calls) is feature-detected; every Classic flavor
-- takes the legacy OnTooltipSetItem hook.
--
-- The block draws only from sources that are still OPEN, each through its own choke
-- (Bridge's expiry check for delivered prices, Scanner's window for the player's own
-- sweep, PeerPrices for a guildmate's scan), and BBB.IN_GAME_PRICE_DELIVERY_ENABLED is a
-- kill switch over all of them. Which source an item's min buyout comes from is settled
-- in Bridge's shared accessors, so this file and the bag total cannot disagree; the age
-- row names the source. The hook always runs, because it also feeds the public item
-- id->name index the desktop reads (`noteItemName`), which is collection, not price.

local _, BBB = ...

-- Locale labels resolved at CALL time (Locales\enUS.lua loads after this file), through
-- Constants.lua's type-guarded BBB.LocaleLabel: a corrupt locale value concatenated
-- inside a tooltip hook would raise on every hover.
local function label(key, fallback)
    local resolve = BBB.LocaleLabel
    if not resolve then return fallback end
    return resolve(key, fallback)
end

-- THE BLOCK'S SHAPE, on every client: rows set as the game sets its own, flush left and each
-- opening on a capital. The first is in gold and holds the answer: what to do with a carried
-- stack, where something is to be done, and the price that leads. Label and figure pairs
-- follow, grey and white; one that is not the item's own live price is in the dimmest grey.
-- The last row of everything the addon draws, the crate, recipe and max price rows and the list
-- of variants included, is the closing row: our name, the source and age of the figure that
-- leads, and the auction count at its right. With two sources the name stands on the leading
-- figure's own age row and the delivered rows' age closes; with no age to state it opens the
-- first row instead. Colours come from the window's palette at call time; the words carry every
-- fact, the colours only rank them.
local layout = { NAME = "BootyBayBroker" }

local function ink(token, r, g, b)
    if type(BBB.PaletteRGB) == "function" then return BBB.PaletteRGB("token", token, r, g, b) end
    return r, g, b
end

function layout.labelColor() return ink("text.mid", 0.73, 0.71, 0.66) end
function layout.dimColor() return ink("text.low", 0.58, 0.56, 0.52) end
-- What is still to buy for a need, over a merchant's goods: the figures' white.
function layout.wordColor() return 1, 1, 1 end
-- The item lock's line, in the hue a refusal's reason takes.
function layout.heldColor() return ink("tip.reason", 0.88, 0.64, 0.24) end

-- A row's words opened on a capital (UI/Widgets.lua raises every shipped alphabet): elsewhere
-- they are fragments, spliced after others.
function layout.opened(text)
    local ui = BBB.UI
    local raise = type(ui) == "table" and ui.OpenOnCapital or nil
    return type(raise) == "function" and raise(text) or text
end

-- `text` behind our name, for the closing row and for a row that stands with none under it.
function layout.named(text) return layout.NAME .. BBB.JoinSeparator() .. text end

-- `text` behind `side`, where one is given.
function layout.sided(text, side)
    return side and side .. BBB.JoinSeparator() .. text or text
end

-- The draw in progress, one table refilled at every fill (a hover is filled five times a
-- second). `first`: no row of the block has drawn. `closes`: a row with our name or the closing
-- one will, so the first leaves the name to it. `word`: "Auction it", waiting for the price row it
-- opens. `words` and `right`: the closing row's age and what stands at its right, the auction count
-- (`counted`: it drew) or `ends`, how long the prices still stand. `seen`: a sighting leads; `own`:
-- the min buyout on screen is the hovered item's, and `led` its unit where it is not the one the
-- player holds. `made`: what the piece gives disenchanted. `weak`: the sales estimate is a weak one.
-- The rest is what was read of the fill: the item, its link and variant, the slot it was filled from
-- with its count and whether it is bound or worth nothing to a merchant, whether the long form is
-- asked for, and the figure that leads with its instant.
local draw = {}

local function beginDraw(tooltip, itemId)
    for key in pairs(draw) do draw[key] = nil end
    draw.tooltip, draw.itemId, draw.first = tooltip, itemId, true
end

-- One row: `text`, and a white `figure` at its right, both in the dimmest grey for `dim`. The
-- first of the block is gold, a dim figure staying dim.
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

-- A price row, opened by the word that waits for it.
local function addPriceRow(tooltip, text, money, dim)
    if draw.word then
        text = draw.word .. BBB.JoinSeparator() .. text
        draw.word = nil
    end
    addRow(tooltip, text, money, dim)
end

-- An age row: the dimmest grey; `right`, where given, in the same ink: the auction count that row
-- dates, or how long the prices still stand (`draw.ends`).
local function addAgeRow(tooltip, text, right)
    local r, g, b = layout.dimColor()
    if right then
        tooltip:AddDoubleLine(layout.opened(text), right, r, g, b, r, g, b)
        draw.counted = right ~= draw.ends
        return
    end
    tooltip:AddLine(layout.opened(text), r, g, b)
end

-- Money renders through Bridge.lua's BBB:FormatMoneyIcons, never GetCoinTextureString,
-- which drops zero denominations.

-- How close the delivered window must be to closing before the closing row counts down at its right,
-- in the count's place. No lower floor: the countdown runs to the close, and "prices end in 1 m" is
-- the one fact that matters in the last minute.
local WINDOW_SOON_SECONDS = 30 * 60

-- How old a STAMP is, in /bbb status's shared phrasing, or nil when it cannot be stated:
-- absent, non-numeric, NaN (it passes every comparison) or dated ahead of the clock. An
-- unstateable age says nothing. The two stamps (observation and download) are validated
-- separately, since a chunk can carry a good one beside a corrupt one. It also notes when the
-- age it states will read differently (`noteWordsChange`, from Core's ScanAgeChangesAt) for
-- the pinned window.
local wordsChangeAt = nil  -- the earliest such instant the draw in progress noted

local function noteWordsChange(at)
    if type(at) ~= "number" or at ~= at then return end
    if wordsChangeAt == nil or at < wordsChangeAt then wordsChangeAt = at end
end

local function priceAge(stamp)
    local now = BBB:ServerNow()
    if type(BBB.ScanAgeText) ~= "function" or type(now) ~= "number" then return nil end
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 then return nil end
    -- Noted before the future-stamp refusal: such a stamp becomes stateable at its own
    -- instant, and the row reads differently from then on.
    if type(BBB.ScanAgeChangesAt) == "function" then noteWordsChange(BBB:ScanAgeChangesAt(stamp)) end
    if stamp > now then return nil end
    return BBB:ScanAgeText(stamp)
end

-- A continuous Forever row is attributed to one item's observation instant. At most one bounded
-- updater per tooltip rewrites the row that states it, on the minute its words change; a clear, a
-- hide or a new item ends it. One state table a tooltip, refilled: the client refills a hovered
-- slot five times a second, and a refill of the same reading leaves the pending wake alone.
local itemAges = {}

local function stopItemAge(tooltip)
    local state = itemAges[tooltip]
    if state then state.active = false end
end

-- The item each tooltip's last draw put the auction count of on its closing row, and the hovers
-- whose last draw has a long form (drawn again as its key goes down and up).
local countShown, unfolds = {}, {}

-- THE PINNED ITEM WINDOW'S RETRACTION. ItemRefTooltip is filled once and stays up, so a
-- price row there must not outlive its window: a priced fill arms ONE callback at the
-- surface's close (`PriceSurfaceExpiresAt`, the bag line's deadline); an open-ended surface
-- arms nothing. C_Timer.After cannot be cancelled, so the callback is kept and REUSED by a
-- refill whose close is the same or later; only an earlier close arms another.
local activeRefRetraction = {}

local function stopRefRetraction(tooltip)
    local state = activeRefRetraction[tooltip]
    if state then state.live = false end
end

-- THE PINNED ITEM WINDOW'S WORDS: a priced fill also arms ONE refill at the next instant a
-- row's words change, kept and reused like the retraction. A continuous row has its ticker.
local activeRefWords = {}

local function stopRefWords(tooltip)
    local state = activeRefWords[tooltip]
    if state then state.live = false end
end

-- Patch 12 can mark a string-shaped value secret, and string operations on it raise, so
-- the public secret guard is probed first where the client exports it.
local function readableString(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" then return nil end
    return value
end

-- `value`, or nil where the client handed it back as a secret: `type` answers a secret's
-- real type, and any comparison, arithmetic or truth test of one raises, so the
-- predicate is asked before anything else reads a client value.
local function plainValue(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    return value
end

-- A number that is not NaN, or nil.
local function readableNumber(value)
    value = plainValue(value)
    if type(value) ~= "number" or value ~= value then return nil end
    return value
end

-- File-local readers rather than a closure per call: the hooks run five times a second.
local function fieldOf(object, key) return object[key] end

-- A function-valued field of a client object, or nil, read inside a containment: another
-- addon's frame can carry a raising __index.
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

-- A continuous row's age in BBB:PriceAgeText's one short form ("2 m ago", "just now", "your
-- scan · 2 m ago", "age unknown"), through one query table refilled per call. It counts minutes
-- at most, so nothing moves while a row is read.
local ageQuery = { source = "continuous" }

local function itemAgeText(stamp, fromScan)
    ageQuery.asOf = stamp
    ageQuery.fromScan = fromScan and true or false
    return BBB:PriceAgeText(ageQuery, nil, true, true)
end

-- When a continuous age next reads differently, or nil where it states none: minutes, then
-- days and hours past a day.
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

-- A WoW Forever link naming one price variant (Containers.PriceVariantOf) is priced at
-- that variant wherever the delivery holds its row, under the plain labels, and else says
-- no price is held for it above the item's figures, labelled any variant's
-- (addUnpricedLead). Any other variant link draws its base item's figure, the cheapest of
-- ANY variant, and the labels say so. A link names a variant when its own id is `itemId`
-- and it carries a nonzero suffix (field 7) or any bonus id (field 13's count), save on
-- WoW Forever for an item the shipped suffix table does not list, which comes in no
-- variants (foreverPlainItem). The link format every client shares:
-- item:id:enchant:gem1:gem2:gem3:gem4:suffix:unique:level:spec:modifiers:context:numBonusIDs
-- Field `n` (1-based) of a colon-separated body, as a number or nil, by position: no
-- table and no substring per field.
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

-- The link the tooltip shows, or nil.
local function shownLink(tooltip)
    local getItem = methodOf(tooltip, "GetItem")
    if not getItem then return nil end
    local ok, _, link = pcall(getItem, tooltip)
    return ok and readableString(link) or nil
end

-- The WoW Forever price variant `link` names for `itemId`, or nil.
local function priceVariantOf(link, itemId)
    local containers = BBB.Containers
    local read = type(containers) == "table" and containers.PriceVariantOf or nil
    if not link or type(read) ~= "function" then return nil end
    local ok, variant, linkId = pcall(read, link)
    if ok and linkId == itemId then return variant end
    return nil
end

-- Re-fill the pinned window from its own link, drawing what the sources answer NOW; only
-- while it is still up showing `itemId` and its price variant `variant` (any item for
-- nil). Answers whether it ran.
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

-- The retraction's work: the refill, which draws no row once the window has closed. With
-- no refill route the window is closed rather than left showing a closed price.
local function retractRefPrice(state)
    local tooltip = state.tooltip
    if refillPinned(tooltip, state.itemId, state.variant) ~= false then return end
    if type(tooltip.Hide) == "function" then pcall(tooltip.Hide, tooltip) end
end

-- The pinned window when a SOURCE changed under it (Bags.lua's OnScanSnapshotChanged
-- forwards the player's sweep being adopted, withdrawn or re-keyed): refilled through the
-- item hook, deferred to the next frame and coalesced, only while it shows an item.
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

--- The same one retraction for rows another file draws on the pinned window through a
--- post-call of its own (WaylaidTooltip.lua, which reads the tooltip data's own lines): at
--- the price surface's close the window is refilled from its link, as after a priced fill here.
function BBB:ArmPinnedRetraction(tooltip, itemId)
    armRefRetraction(tooltip, itemId, priceVariantOf(shownLink(tooltip), itemId))
end

-- Arm the refill at the next instant the words just drawn change, on the pinned window
-- only; the retraction still takes it down at the close.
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

-- How wide the age row's words draw, and whether the font string measured them: its own
-- measure of its whole text where it offers a readable one, else their length.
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

-- Wake `state` when its words next change, by one timer a tooltip: a wake already due sooner
-- looks again then, and one armed over a later one leaves that one nothing to do.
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
    -- The count on the row's right was placed against the words drawn with it: words wider
    -- than any yet shown lay the tooltip out again, so they never run under the count.
    if state.counted then
        local width, measured = ageWidth(state.line, text)
        -- A width in the other unit says nothing against the widest: it starts again.
        if measured ~= state.measured or width > state.widest then
            state.widest, state.measured = width, measured
            local show = methodOf(tooltip, "Show")
            if show then pcall(show, tooltip) end
        end
    end
    armItemAge(state)
end

-- The row that states the leading figure's age with our name before it, just drawn as the
-- tooltip's last line, moves on with the minute where that age is an item's own reading.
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

-- The leading figure's age on a row of our name.
local function addNamedRow(tooltip, right, side)
    local text = layout.named(layout.sided(draw.words, side))
    addAgeRow(tooltip, text, right)
    followItemAge(tooltip, text, side)
end

-- The last row of everything the addon drew on the tooltip, and the layout over all of it: on
-- Classic the vendor price is a MoneyFrame anchored to the LAST line when it was attached, so
-- appended rows could overlap it. Show() is idempotent and does not re-fire OnTooltipSetItem;
-- a no-op on Retail.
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

-- The player's OWN scan in its own form, "your scan · 2 h ago": where the figure came from and
-- when. No countdown beside it: the scan window is measured forward from the reading, so its
-- age and its remainder are one fact.
local scanQuery = { source = "scan", fromScan = true }

local function scanAgeWords(scanAt)
    if not priceAge(scanAt) then return nil end
    scanQuery.asOf = scanAt
    return BBB:PriceAgeText(scanQuery, nil, true, true)
end

-- A guildmate's or groupmate's scan (PeerPrices.lua) names whose scan and its age.
local peerQuery = { source = "peer" }

local function peerAgeWords(peerAt, peerFrom)
    if not priceAge(peerAt) then return nil end
    peerQuery.asOf, peerQuery.peerFrom = peerAt, peerFrom
    return BBB:PriceAgeText(peerQuery, nil, true, true)
end

-- A finite delivery's age, worded as the FETCH's ("delivered 2 h ago") where only that is
-- known: `observedAt` (when the market was read) where it validates, else `downloadTime` (when
-- the chunk arrived, which says nothing about how old its rows are); nil when neither is
-- stateable. In that order, so a valid observation instant notes only its own rungs.
local function deliveredAgeWords(observedAt, downloadTime)
    local observed = priceAge(observedAt)
    if observed then return observed end
    local fetched = priceAge(downloadTime)
    if fetched then return BBB.FormatLabel("TOOLTIP_DELIVERY_FETCHED_AGED", "delivered %s", fetched) end
    return nil
end

-- The delivered rows' own age where another source leads: it closes the block and names what it
-- dates: "market", "trend" (the sales and trend rows) or "both". Unstateable draws nothing.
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

-- Whether a guildmate's scan outlives the delivered close for this item, as the player's
-- own sweep can.
local function peerOutlivesTheClose(itemId, peerEndsAt, expiresAt)
    if type(peerEndsAt) ~= "number" or peerEndsAt <= expiresAt then return false end
    if type(BBB.OpenPeerPrices) ~= "function" then return false end
    local ok, map = pcall(BBB.OpenPeerPrices, BBB)
    return ok and type(map) == "table" and map[itemId] ~= nil
end

-- A finite delivery's age words where its figure leads, whether they state an age, which the count
-- beside them needs, and inside WINDOW_SOON_SECONDS of the close the countdown: "2 h ago", true,
-- "prices end in 12 m"; the countdown alone, for the words, where no age can be stated.
-- `observedAt` is a payload-level max, so for one item it can understate the age; the lanes sweep
-- a realm uniformly.
local function deliveredLeadWords(itemId, expiresAt, downloadTime, observedAt, scanEndsAt,
    scanContinuous, peerEndsAt)
    local now = BBB:ServerNow()
    -- The expiry is unreachable as anything but a number from a draw (a delivered leading
    -- figure implies an open window), but everything below does arithmetic on it.
    if type(now) ~= "number" or type(expiresAt) ~= "number" then return nil, false end
    local age = deliveredAgeWords(observedAt, downloadTime)
    local remaining = expiresAt - now
    if remaining >= WINDOW_SOON_SECONDS then
        -- The words next change where the countdown band begins: the first whole second with
        -- LESS than half an hour left.
        noteWordsChange(math.floor(expiresAt - WINDOW_SOON_SECONDS) + 1)
        return age, age ~= nil
    end
    -- THE COUNTDOWN IS ABOUT THE SURFACE, NOT ONE SOURCE: where the player's sweep (open
    -- past the close, continuous on WoW Forever) or a guildmate's scan outlives the
    -- delivered close AND lists this item, the figures do not go at the close, so the age
    -- stands alone. Asked only inside the countdown band.
    if (scanContinuous or (type(scanEndsAt) == "number" and scanEndsAt > expiresAt))
        and type(BBB.ScanPriceFor) == "function" and BBB:ScanPriceFor(itemId) ~= nil
        or peerOutlivesTheClose(itemId, peerEndsAt, expiresAt) then
        return age, age ~= nil
    end
    -- The phrasing comes from the subsystem that owns it; nil where the window closed since
    -- the clock read above, and then the age stands alone.
    local left = BBB:PriceWindowText()
    if not left then return age, age ~= nil end
    -- Whole minutes rounded UP, so the words next change at the minute below.
    local minutesLeft = math.ceil(remaining / 60)
    if minutesLeft > 1 then noteWordsChange(expiresAt - 60 * (minutesLeft - 1)) end
    local ends = BBB.FormatLabel("TOOLTIP_WINDOW_SOON", "prices end in %s", left)
    if not age then return ends, false end
    return age, true, ends
end

-- Set the first time a price row is DRAWN this session and cleared by the cue below: no
-- draw, no cue. Reachable on every flavor that loads this file. File-local: it describes
-- this session's rendering.
local windowSeen = false

-- The once-per-session sentence for a player whose tooltips went quiet, only where they
-- were seeing prices. Two sentences: where a sweep renews the prices (an install the
-- desktop app does not deliver with no scan, or a market no delivery reaches), naming
-- the scan helps; an install the app delivers with no scan is told the delivery brings
-- them back. The discriminator is `StartScan` (a scanner at all) and a sweep that
-- renews the prices: IsScanUploadSupported (a lane to upload on) or RetailOwnScanMarket
-- where the app does not deliver with no scan (Bridge.lua PricesDeliveredWithoutScan), or
-- LocalSweepOnlyMarket; consent is not a term, since it can flip mid-session.
local function noteWindowClosed()
    if not windowSeen then return end
    if not BBB.Print then return end
    -- A sentence naming a realm the client cannot name would be worse than none.
    local realm = BBB:GetUploadRealmName()
    if not realm then return end
    -- Consumed here, past the guards: spent on a hover that said nothing, the explanation
    -- would be owed for the rest of the session.
    windowSeen = false
    local okLocal, sweepsLocally = pcall(BBB.LocalSweepOnlyMarket, BBB)
    local okAlone, alone = pcall(BBB.IsStandalone, BBB)
    local connected = okAlone and alone == false
    local okDelivered, delivered = pcall(BBB.PricesDeliveredWithoutScan, BBB)
    local okRetail, retailOwn = pcall(BBB.RetailOwnScanMarket, BBB)
    local renewable = BBB.StartScan and ((okLocal and sweepsLocally == true)
        or (not (okDelivered and delivered == true)
            and (BBB:IsScanUploadSupported() or (okRetail and retailOwn == true))))
    -- Spelled as the player spells it (the display name, as /bbb status does), with no
    -- faction suffix: one faction is live per session. Below the consumed latch, which is
    -- safe only because GetDisplayRealmName is total; anything added here must not raise.
    local spelled = BBB.GetDisplayRealmName and BBB:GetDisplayRealmName() or realm
    if renewable then
        BBB:Print(BBB.FormatLabel("TOOLTIP_WINDOW_CLOSED_RENEWABLE",
            "Your in-game prices for %s have ended; scan again to bring them back.", spelled))
        return
    end
    -- A delivered window returns only with the desktop app's next delivery, which it
    -- makes only while running; a standalone install has no app to name.
    if connected then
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

-- While a goblin's auction house stands open, the side whose house every held price is from, in the
-- game's own word, for the row that closes the block; else nil. WoW Forever, whose goblin houses
-- are markets of their own.
function layout.homeSide()
    if type(BBB.IsNeutralAuctionHouse) ~= "function" or gameVersion(BBB) ~= "forever" then return nil end
    local ok, goblin = pcall(BBB.IsNeutralAuctionHouse, BBB)
    if not ok or goblin ~= true then return nil end
    local okSide, side = pcall(BBB.GetUploadFaction, BBB)
    if not okSide or (side ~= "Alliance" and side ~= "Horde") then return nil end
    return readableString(rawget(_G, "FACTION_" .. side:upper())) or side
end

--- Whether this client's deliveries say how sure each sales estimate is, so the sold per day
--- row's confidence switches are offered: WoW Forever. Elsewhere every estimate draws.
function BBB:TooltipSoldTiersOffered()
    return gameVersion(self) == "forever"
end

-- THE MIN BUYOUT AND MARKET VALUE ROWS on Retail and WoW Forever: each switch is a plain
-- show or hide, the market value leading where the min buyout is hidden. On every other
-- client the min buyout always draws and the market switch hides only the row under it.
function BBB:TooltipBuyoutOffered()
    return retailOrForever(self)
end

-- The player's tooltip switches, read into one table: `enabled` (the price line; the others only
-- hide within it), the stack, market, price change (`trend`) and sold per day rows, the
-- change's `span`, `plain` (both figure rows are plain switches: TooltipBuyoutOffered), the
-- list of `variants`, the min `buyout` row, the sold row's three confidence switches (all on
-- where TooltipSoldTiersOffered is false) and its `range`, off until asked for, the auction
-- count with the sell advice (`sell`, TooltipSellOffered), what the auction house showed the
-- player (`seen`, TooltipSeenOffered) and what a merchant asks (`merchant`, TooltipMerchantOffered).
-- `kept` is the player's key up with the min buyout kept: that row and the closing one alone draw,
-- with no word, which on some goods and not on others would read as no advice.
-- `enabled` is false for every way the preference cannot be read: Bridge:ProfileTable contains
-- AceDB's raising section read and the index, and the containment at the call covers the cell
-- dereferences. An unset stack, market, trend, buyout, confidence, sell or seen cell is on, an
-- unset sold cell follows the trend cell, which once switched both rows, and an unset variants
-- cell is off, as the Settings page reads them.
local switch = { enabled = false }

local function readSwitches(addon)
    switch.enabled = false
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    if not preference or not preference.enabled then return end
    local version = gameVersion(addon)
    local plain = version == "retail" or version == "forever"
    local untiered = version ~= "forever"
    switch.plain, switch.span = plain, preference.change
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
    switch.seen = preference.seen ~= false
    switch.merchant = plain and addon:TooltipNewLineOn("merchant")
    switch.kept = plain and switch.buyout and preference.keep == true and not addon:TooltipKeyHeld()
    if switch.kept then
        switch.stack, switch.market, switch.trend, switch.sold = false, false, false, false
        switch.variants, switch.merchant = false, false
    end
    switch.enabled = true
end

-- LINES THAT CAME AFTER THE OTHERS: each starts on, but off for a player who had switched one of the
-- `earlier` cells off by the login it came with, and where its own `startsOff` says so. That
-- login, once every addon has loaded, writes the answer, so what the player hides later never
-- moves it.
local newLines = { cells = { merchant = false }, earlier = { "buyout", "stack", "market", "sold", "trend",
    "soldLow", "soldMedium", "soldHigh", "sell", "seen", "recipe", "crates" } }

--- Name `cell` of the tooltip's settings as such a line; `startsOff`, optional, a function that
--- answers true where it starts off for another reason. Called as a file loads.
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

--- Whether that line is on: the player's own choice, or as it starts.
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

-- Whether the price line is on, `switch` then holding the rest as they stand.
local function switchedOn()
    return pcall(readSwitches, BBB) and switch.enabled
end

-- ── Only while a key is held (Retail and WoW Forever) ───────────────────────
--
-- The player can keep the block off item tooltips until Shift, Ctrl or Alt is held (the
-- cell `key`, unset for always). It only hides, read after the Prices switch; the item
-- lock's line and the name index are no prices and never wait for it.
local KEY_READERS = { shift = "IsShiftKeyDown", ctrl = "IsControlKeyDown", alt = "IsAltKeyDown" }

--- Whether this client offers the choice of a key: Retail and WoW Forever.
function BBB:TooltipKeyOffered()
    return retailOrForever(self)
end

-- The key the player chose, or nil for always. Asked only where the choice is offered, so a
-- profile carried to a Classic manifest draws the block as before.
local function chosenKey(addon)
    if not retailOrForever(addon) then return nil end
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    local key = type(preference) == "table" and preference.key or nil
    if type(key) ~= "string" or KEY_READERS[key] == nil then return nil end
    return key
end

-- Whether that key is down. A reader the client lacks, one that raises and a secret answer read as up.
local function keyDown(key)
    local read = rawget(_G, KEY_READERS[key])
    if type(read) ~= "function" then return false end
    local ok, down = pcall(read)
    return ok and plainValue(down) and true or false
end

--- Whether the block may draw as far as the player's key goes: always where none is chosen,
--- else while that key is held. A preference that cannot be read keeps it shut.
function BBB:TooltipKeyHeld()
    local ok, key = pcall(chosenKey, self)
    return ok and (key == nil or keyDown(key))
end

-- THE LONG FORM, what a held Shift adds to the block: what a stack brings each way, a piece's
-- materials, where each holder keeps his, every variant of a long list. A player who shows the prices
-- themselves with Shift asked for those alone, so there it takes Alt with it. One answer for every row
-- that has such a form, read once a draw.
local function longForm()
    if draw.long == nil then
        local ok, key = pcall(chosenKey, BBB)
        draw.long = keyDown("shift") and (not ok or key ~= "shift" or keyDown("alt"))
    end
    return draw.long
end

--- Its keys as the player's language writes them, for a text that names them.
function BBB:TooltipLongFormKeys()
    local ok, key = pcall(chosenKey, self)
    if ok and key == "shift" then return label("TOOLTIP_DETAIL_KEYS", "Shift+Alt") end
    return label("TOOLTIP_DETAIL_KEY", "Shift")
end

--- Whether an item tooltip holds the min buyout and its age alone, the player's key being up and
--- that figure kept: what its other rows would say, nothing under the pointer says now.
function BBB:TooltipKeepsBuyout()
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED and switchedOn() and switch.kept == true
end

-- ── The stack the tooltip is showing ────────────────────────────────────────
--
-- Every figure row is PER UNIT; directly under the leading figure a muted row states it
-- times the stack, when the tooltip shows a stack of two or more AND the count is read off
-- the very slot the tooltip was filled from:
--   * MODERN: the post-call runs inside TooltipDataHandler's processing of
--     `{ getterName = "GetBagItem", getterArgs = { bag, slot } }`, so
--     GetProcessingTooltipInfo() is this dispatch's info (GetPrimaryTooltipInfo the
--     fallback).
--   * LEGACY: OnTooltipSetItem fires inside SetBagItem, so the slot is read off the
--     tooltip's OWNER: (1) a Blizzard container or main-bank button, or one naming its
--     bag (`GetBagID`) — a frame's id defaults to 0, hence the restriction; (2) Bagnon's
--     live button (`GetSlot`, unless `IsCached`); (3) any other owner: the last slot fill
--     it made, recorded by post-hooks on SetBagItem and SetInventoryItem and read by the
--     client's 0.2 s UpdateTooltip refill, for the same owner within SLOT_FILL_TTL.
-- Anything else (a chat link, the auction house, mail, loot) draws no stack row. Cheap:
-- the modern post-call re-dispatches several times a second.

-- Bounds on what a slot may claim, matching Bags.lua's walk, small enough that a copper
-- figure times the count stays an exact integer.
local MAX_SLOT_INDEX = 400
local MAX_TOOLTIP_STACK = 10000

-- `fn(object)`'s first answer, or nil when there is no function or it raised.
local function answerOf(fn, object)
    if not fn then return nil end
    local ok, value = pcall(fn, object)
    if not ok then return nil end
    return value
end

-- An integer in [low, high], or nil; a Patch 12 secret is probed first.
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

-- The client call the modern tooltip was filled by ("GetBagItem") and its info, or nil.
local function modernFill(tooltip)
    local info = answerOf(methodOf(tooltip, "GetProcessingTooltipInfo"), tooltip)
    if info == nil then info = answerOf(methodOf(tooltip, "GetPrimaryTooltipInfo"), tooltip) end
    if type(info) ~= "table" then return nil end
    local okName, getter = pcall(fieldOf, info, "getterName")
    return okName and readableString(getter) or nil, info
end

-- The (bag, slot) the modern tooltip was filled from, or nil.
local function modernSlot(tooltip)
    local getter, info = modernFill(tooltip)
    if getter ~= "GetBagItem" then return nil end
    local okArgs, args = pcall(fieldOf, info, "getterArgs")
    if not okArgs or type(args) ~= "table" then return nil end
    return rawget(args, 1), rawget(args, 2)
end

-- Is `parent` a Blizzard frame whose id is the container of `owner`'s slot?
local function blizzardSlotParent(parent, owner)
    if type(parent) ~= "table" then return false end
    if parent == rawget(_G, "BankSlotsFrame") or parent == rawget(_G, "BankFrame") then
        -- The bank's BAG-slot buttons show the bag itself, not a bank slot.
        local ok, isBag = pcall(fieldOf, owner, "isBag")
        return ok and not isBag
    end
    local name = readableString(answerOf(methodOf(parent, "GetName"), parent))
    if not name or not name:match("^ContainerFrame%d+$") then return false end
    return rawget(_G, name) == parent
end

-- ── Legacy rule 3: the slot fill an owner last made ─────────────────────────
--
-- ONE record rewritten in place (the hooks run five times a second). SLOT_FILL_TTL is
-- five refresh periods: a slow frame keeps the row, a button re-used for a link does not.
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

-- GameTooltip:SetBagItem(bag, slot), after the client ran it. The arguments are kept
-- raw: shownStack validates whatever it is handed, secret values included.
local function onSetBagItem(tooltip, bag, slot)
    noteSlotFill(tooltip, bag, slot)
end

-- The main-bank slot a `SetInventoryItem("player", invSlot)` fill showed, or nil, recovered
-- through BankButtonIDToInvSlotID's round trip rather than an assumed offset.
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

-- GameTooltip:SetInventoryItem(unit, invSlot), after the client ran it. A fill that is
-- not a main-bank slot still replaces the record, so it cannot outlive the fill.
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

-- The (bag, slot) the legacy tooltip was filled from, or nil (rules 1-3 above).
local function legacySlot(tooltip)
    local owner = plainValue(answerOf(methodOf(tooltip, "GetOwner"), tooltip))
    if type(owner) ~= "table" then return nil end
    -- A button showing a CACHED copy was filled from a link, whatever slot it names.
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
    -- Rule 2: only with the IsCached answer above, so a live copy is positively said.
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

-- The slot the tooltip was filled from as `bag, slot`, each a whole number the client could
-- hold, or nil: never for the pinned window, which shows a link.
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

-- What that slot holds, read once a draw and only for a row that asks: `count, bound, noValue`
-- (whether no merchant buys it), through Containers.lua's slotItem as Bags.lua's total reads it, or
-- nil where it is not the hovered item.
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

-- The row under the leading figure: that per-unit figure times the stack on show, where it is
-- two or more and can be sold; refused unless the product is an exact integer.
local function addStackRow(tooltip, unit)
    if not switch.stack or type(unit) ~= "number" or unit ~= unit or unit < 0 then return end
    local count, bound = shownStack()
    if not count or count < 2 or bound then return end
    local total = unit * count
    if total >= 2 ^ 53 then return end
    local text = BBB:FormatMoneyIcons(total)
    if not text then return end
    addRow(tooltip, BBB.FormatLabel("TOOLTIP_STACK_TOTAL", "stack of %d", count), text)
end

-- A delivered column by NAME, the last occurrence winning, as the bucket's map does.
local function columnOf(fields, wanted)
    local column
    for i, name in ipairs(fields) do
        if name == wanted then column = i end
    end
    return column
end

-- WoW Forever's last-seen line. An item the house's newest complete sweep did not list
-- (valueFlags bit 32) may carry the buyout the last scan that listed it saw
-- (`lastSeenBuyout`); it is drawn muted under the promoted market value, which the closing row
-- dates with it, and the quote's `lastSeen` field is its one other reader, under the same rule.
-- Fail closed: a row carrying the column without the verdict, without a confidence above zero, or
-- with a figure under one copper draws nothing extra, and an age that cannot be stated drops the
-- line.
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

-- THE SALES AND TREND ROWS (Retail and WoW Forever). Seven optional delivered columns, read
-- by name off the row the draw already holds: `soldPerDay` and its `soldPerDayLow` and
-- `soldPerDayHigh` in hundredths of a unit, `soldPerDayTier`, how sure that estimate is
-- (1 low, 2 medium, 3 high), and `trend1d`, `trend3d`, `trend7d`, the price now as permille
-- of the price that long ago. Display only: the quote carries the sales and trend cells
-- for the Market's band, and no accessor, total, mark or decision reads them. A cell that
-- is not a whole number in range is absent and costs only its row.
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

-- The client's decimal mark, else "."; a value carrying a digit is not a mark.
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

-- Units a day from hundredths, as a whole number, grouped: nobody sells part of an item.
-- A positive figure that rounds to none is "<1", never a 0.
local function perDayText(hundredths)
    local whole = math.floor((hundredths + 50) / 100)
    if whole == 0 and hundredths > 0 then return "<1" end
    return groupedWhole(whole)
end

-- A signed percentage from permille: one decimal under 100, whole from 100 up.
local function changeText(permille)
    local delta = permille - 1000
    if delta == 0 then return "0%" end
    local sign = delta > 0 and "+" or "-"
    local size = delta > 0 and delta or -delta
    if size >= 1000 then return sign .. groupedWhole(math.floor((size + 5) / 10)) .. "%" end
    return ("%s%d%s%d%%"):format(sign, math.floor(size / 10), decimalMark(), size % 10)
end

-- The sales row's figure, or nil: drawn only with a positive high end and the point inside
-- its range, since three zeros mean "not known". `plain` draws the estimate without its
-- range.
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

-- The player's span for the change row (the tooltip's own setting), 3 days where unread.
local function playerSpan(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    return type(preference) == "table" and preference.change or nil
end

--- THE SALES AND TREND ROWS' WORDS, the one place they are made: the tooltip's rows and the
--- Market's band both draw these. From the six delivered cells as the row carries them
--- (any value; one that is not a whole number in range is absent) and the change row's
--- span ("1d", "7d", else 3 days; nil reads the player's own setting) and `plain`, which
--- draws the estimate without its range (the tooltip's own switch): the sales row's
--- label and figure, then the change row's label and figure, each figure nil where its
--- cells draw nothing and each label given whatever the figures. All nil on a client
--- without the rows (TooltipTrendOffered).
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

-- Whether the player's confidence switches (`low`, `medium`, `high`) show an estimate of
-- the delivered `tier`. A figure that names no tier is drawn while Medium or High is on:
-- a delivery that names none carries no low estimate.
local function soldTierShown(tier, low, medium, high)
    if tier == 1 then return low end
    if tier == 2 then return medium end
    if tier == 3 then return high end
    return medium or high
end

-- The sold per day cell's words, under the switches tooltipSwitches reads but whatever the
-- Prices switch says: that switch is the item tooltip's, and a list row is not one.
local function soldCellText(addon, quote)
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    if type(preference) ~= "table" then return nil end
    local sold = preference.sold
    if sold == nil then sold = preference.trend ~= false end
    local untiered = gameVersion(addon) ~= "forever"
    if sold ~= true or not soldTierShown(quote.soldPerDayTier,
        untiered or preference.soldLow ~= false, untiered or preference.soldMedium ~= false,
        untiered or preference.soldHigh ~= false) then
        return nil
    end
    return soldPerDayText(quote.soldPerDay, quote.soldPerDayLow, quote.soldPerDayHigh, true)
end

--- A LIST ROW'S SOLD PER DAY CELL (the Recipes and Auctioning rows): the quote's delivered
--- estimate as the tooltip's sales row draws it, a whole number marked as an estimate
--- ("~2", "~1,234"; "<1" for a positive one that rounds to none) and never its range,
--- under the tooltip's Sold per day switch and its three confidence switches. A string, or
--- nil off Retail and WoW Forever, under the kill switch, for anything but a table, where
--- the switches cannot be read or hide it, and where the cells draw nothing. Reads the
--- quote's four sales cells and nothing else. `named` true: the figure stands beside the
--- tooltip's own term, which already calls it an estimate, so it is drawn unmarked ("13").
function BBB:SoldPerDayCell(quote, named)
    if type(quote) ~= "table" or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED
        or not self:TooltipTrendOffered() then
        return nil
    end
    local ok, text = pcall(soldCellText, self, quote)
    if not ok or type(text) ~= "string" then return nil end
    -- Under a list's short head a bare number would read as a count of sales.
    if named ~= true and text:find("^%d") then return "~" .. text end
    return text
end

-- Both rows off the delivered row, each independent and each under its own switch (the sales row
-- with its three confidence switches and the estimate's range beside it); nothing on a client
-- without the feature. An estimate the data itself calls weak is dim (`draw.weak`).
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
-- Under the shipped rows of a weapon or armor piece: each variant the delivery holds a
-- figure for (BBB:PriceVariantIds), one row a variant (its suffix, then its min buyout,
-- else its market value), the hovered one first and marked, the rest cheapest first.
-- Every figure is read through the quote, so the list shows nothing the quote would not;
-- it is drawn text, and nothing reads it back. A hover folds a long list; the pinned
-- window and the long form show it whole.
BBB.TOOLTIP_VARIANT_ROWS = BBB.TOOLTIP_VARIANT_ROWS or 10
BBB.TOOLTIP_VARIANT_MIN_HIDDEN = BBB.TOOLTIP_VARIANT_MIN_HIDDEN or 3

--- Whether this client draws the list of variants and offers its switch: WoW Forever,
--- where the shipped suffix names load.
function BBB:TooltipVariantsOffered()
    local getVersion = self.GetGameVersion
    if type(getVersion) ~= "function" or type(self.ItemSuffixName) ~= "function" then
        return false
    end
    local ok, version = pcall(getVersion, self)
    return ok and version == "forever"
end

-- One table reused across draws: the held ids, a quote per position and the drawn order
-- (held positions, the hovered one left out).
local variantScratch = { ids = {}, quotes = {}, order = {} }

-- Every buyout before the rows priced by their market value alone, each cheapest first,
-- ties by variant id.
local function variantBefore(a, b)
    local qa, qb = variantScratch.quotes[a], variantScratch.quotes[b]
    if (qa.buyout ~= nil) ~= (qb.buyout ~= nil) then return qa.buyout ~= nil end
    local fa, fb = qa.buyout or qa.market, qb.buyout or qb.market
    if fa ~= fb then return fa < fb end
    return variantScratch.ids[a] < variantScratch.ids[b]
end

-- A variant's suffix in the game's locale (English where the client ships no text of its
-- own). A bonus list the shipped table does not know is named by the game's own name for
-- it, past the item's name (before it on koKR), else neutrally.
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

-- `leadStamp` is the instant the row with our name states of the figure that leads, where it does,
-- and `leadScan` whether that is the player's own scan.
-- A figure the player's row switches hide is no figure here either: a variant left with
-- none is not listed, nor the hovered one with none where the leading row (`saidNoPrice`)
-- already said so, nor where a listing the player has seen since leads: its older price has left.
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
    -- One held row that is the hovered variant says nothing the leading row does not.
    if held == 0 then return end
    table.sort(order, variantBefore)
    local lead = (priceVariant ~= nil and not (saidNoPrice and hoveredAt == nil)) and 1 or 0
    local rows = held + lead
    local shown = rows
    local foldable = tooltip ~= rawget(_G, "ItemRefTooltip")
        and rows - BBB.TOOLTIP_VARIANT_ROWS >= BBB.TOOLTIP_VARIANT_MIN_HIDDEN
    if foldable then unfolds[tooltip] = true end
    if foldable and not longForm() then shown = BBB.TOOLTIP_VARIANT_ROWS end
    -- The shown rows' ages, whether one row can date them all, and whether the closing
    -- row already dates that instant.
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
        -- Under a hidden min buyout every row is a market value, as the leading row says.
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
        -- White is the hovered piece's own price; its siblings' stand in the labels' grey.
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

-- A WoW Forever link naming a variant the read holds no figure of its own for: the first row
-- says only that, since a delivered row can count a variant it gives no figure, and a newer
-- scan or a guildmate's price can lead the item's figure. The item's figures follow in the
-- dimmest grey, labelled any variant's. Where the delivery names the min buyout the variant was
-- last seen at (BBB:PriceVariantLastSeen, display only), the row's right side says that, and the
-- row beneath says when: dim as "no price" is, since it is not a live figure, and never a word
-- on whether the variant is listed now. The age on a row of its own and in one unit keeps the
-- first inside the width the translations allow; `own` where an earlier scan of the player's saw it,
-- which that row then says.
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

-- The last price seen of the item, or of the hovered variant (WoW Forever): its money and the words
-- that say when, and that it was the player's own scan where it was; nil where none can be drawn.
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
-- The listing the player last looked at for the hovered item this session (AHSeen.lua,
-- memory only), past any bait: where it is newer than the figure the block would lead with and
-- at another price, it leads in that figure's place, which leaves. A page-by-page scan's figure
-- (BrowseWalk.lua) has a row of its own where it is newer than what leads, never alone and never
-- more than the bait step under the figure it sits beside. Display only: nothing outside this
-- block reads either, and both hide with the min buyout, being one.
function BBB:TooltipSeenOffered()
    if not retailOrForever(self) then return false end
    return (self.AH_SEEN_ENABLED == true and type(self.AHSeenPrice) == "function")
        or (self.AH_WALK_ENABLED ~= false and type(self.PageScanPrice) == "function")
end

-- A stamp the block can date a figure by, else nil.
local function statedStamp(stamp)
    if type(stamp) ~= "number" or stamp ~= stamp or stamp <= 0 then return nil end
    return stamp
end

-- `read`'s reading of the hovered item worth drawing: copper a unit and the instant it
-- answered, or nil. `leadAt` is the instant of the figure the block leads with, nil where
-- none leads or its age cannot be stated (older than any reading); `leadCopper` that
-- figure where a min buyout leads, which a reading must differ from.
local function houseReading(read, leadAt, leadCopper)
    if type(read) ~= "function" then return nil end
    local ok, unit, at = pcall(read, BBB, draw.itemId, draw.variant)
    if not ok or type(unit) ~= "number" or type(at) ~= "number" then return nil end
    if (leadAt ~= nil and at <= leadAt) or unit == leadCopper then return nil end
    return unit, at
end

-- How long ago `at` was, in one unit, or nil where it cannot be stated.
local function shortAge(at)
    if type(at) ~= "number" then return nil end
    local now = BBB:ServerNow()
    if type(now) ~= "number" or at > now then return nil end
    return BBB.AgeAgoText(now - at, LEAD_SEEN_AGE)
end

-- The listing the player last looked at, where it leads: `unit, at`, or nil. Both its price and
-- its age must be drawable.
local function seenLead(leadAt, leadCopper)
    if not (switch.seen and switch.buyout) then return nil end
    local unit, at = houseReading(BBB.AHSeenPrice, leadAt, leadCopper)
    if not unit or type(shortAge(at)) ~= "string" or not BBB:FormatMoneyIcons(unit) then return nil end
    return unit, at
end

-- A page figure more than the bait step under the figure it would sit beside is what a bait
-- looks like, and a browse row has no depth to tell one by.
local function pageFarUnder(unit, figure)
    if type(BBB.BaitPercent) ~= "function" then return false end
    local ok, percent = pcall(BBB.BaitPercent, BBB)
    if not ok or type(percent) ~= "number" then return false end
    return unit * 100 < figure * (100 - percent)
end

-- The page scan's row, beside `figure`, a judged one of the hovered item's own that leads.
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
-- One switch for the word and the auction count. The delivered row's auction count (listings,
-- not units) stands at the right of the row that dates that row, so it adds no row, and only
-- where the row is the hovered item's own. The word for a stack in the carried bags is
-- BagHighlight.lua's StackSellAdvice, asked only once a figure row draws.
function BBB:TooltipSellOffered()
    return retailOrForever(self) and type(self.StackSellAdvice) == "function"
end

--- Whether the sell word and the auction count draw: the client offers them, the kill
--- switch leaves prices on, and the player's price line and sell switch are on.
function BBB:TooltipSellShown()
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED and self:TooltipSellOffered() and switchedOn()
        and switch.sell == true
end

-- The row's auction count in words, or `own`, how many the player's own scan read of the
-- hovered variant; nil where neither is held.
local function auctionsText(fields, row, own)
    local n = own
    if type(fields) == "table" and type(row) == "table" then n = cellOf(fields, row, "numAuctions") end
    if type(n) ~= "number" or n ~= n or n < 1 or n >= 2 ^ 31 or n ~= math.floor(n) then
        return nil
    end
    if n == 1 then return label("TOOLTIP_AUCTIONS_ONE", "1 auction") end
    return BBB.FormatLabel("TOOLTIP_AUCTIONS", "%s auctions", groupedWhole(n))
end

-- What `total` copper of auctions brings once the house took its cut.
local function afterCut(total)
    return total - math.floor(total * (BBB:AHPostVendorCutBps() or 0) / 10000)
end

-- The word for the bag slot the tooltip was filled from, "auction", "vendor", "disenchant" or
-- "keep", or nil, and beside "vendor" why: a vendor pays more than every auction figure on hand, or,
-- for grey goods, how little more the auction house brings. On a WoW Forever version with no price
-- of its own only "auction" can come: the bag ring's own test, on the cheapest of any version. A
-- price that leads in the place of the one the player holds, at `leadUnit` (a listing he saw since,
-- or a guildmate's), must leave the word true too, or there is none.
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
    if not count or bound then return word end
    local okFigures, vendor, figures, pays = pcall(BBB.StackSaleFigures, BBB, draw.itemId, draw.link, count,
        noValue)
    if not okFigures or type(figures) ~= "table" then return word end
    if leadPays and pays == true then
        return word, label("AUC_SOURCE_VENDOR_MORE_CUT", "vendor pays more after cut")
    end
    local net = leadUnit and afterCut(leadUnit * count) or figures.buyoutNet or figures.marketNet
    local more = net and vendor and net - vendor or 0
    local money = more >= 1 and BBB:FormatMoneyIcons(more)
    return word, money and BBB.FormatLabel("TOOLTIP_SELL_VENDOR_LITTLE", "only %s more at auction", money) or nil
end

-- A merchant who sells the item without limit for less than `buyout`, the min buyout on screen
-- (MerchantGoods.lua): his price for one, and how long ago one of the player's characters read it.
-- Never over his own goods, which say it themselves.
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

--- Whether this client can say what a merchant asks: Retail and WoW Forever.
function BBB:TooltipMerchantOffered()
    return retailOrForever(self) and type(self.MerchantPriceFor) == "function"
end

-- What the character still needs of the item, in the sell word's place, or nil (Needs.lua).
local function keepText(itemId)
    if type(BBB.NeedCount) ~= "function" then return nil end
    local ok, _, text = pcall(BBB.NeedCount, BBB, itemId)
    return ok and text or nil
end

-- Over a merchant's goods, how many of the item are still to buy for what needs it, or nil.
local function buyText(tooltip, itemId)
    if type(BBB.NeedToBuy) ~= "function" or modernFill(tooltip) ~= "GetMerchantItem"
        or not BBB:TooltipSellShown() then
        return nil
    end
    local ok, _, text = pcall(BBB.NeedToBuy, BBB, itemId)
    return ok and text or nil
end

-- The game's padlock, written inline before the player's lock where the client draws it.
BBB.ITEM_LOCK_ATLAS = "communities-icon-lock"

--- `words` as a line about a stack the player locked: led by the game's padlock where the
--- client draws that atlas, so it never reads as the game's own "Locked" of a lockbox; else
--- the words alone.
function BBB.ItemLockMark(words)
    if type(words) ~= "string" then return words end
    local textures = rawget(_G, "C_Texture")
    local read = type(textures) == "table" and textures.GetAtlasInfo or nil
    if type(read) ~= "function" then return words end
    local ok, info = pcall(read, BBB.ITEM_LOCK_ATLAS)
    if not ok or type(info) ~= "table" then return words end
    return ("|A:%s:12:10|a %s"):format(BBB.ITEM_LOCK_ATLAS, words)
end

-- The item lock's line where the bag slot the tooltip was filled from holds a stack the
-- player locked (BBB.Containers.playerHeld), else nil.
local function heldLine(bag, slot)
    local held = bag and BBB.Containers.playerHeld
    if type(held) ~= "function" or held(bag, slot) ~= true then return nil end
    return BBB.ItemLockMark(label("TOOLTIP_ITEM_LOCK", "Locked"))
end

--- Whether `tooltip`'s last draw has a long form.
function BBB:TooltipFoldsOut(tooltip) return tooltip ~= nil and unfolds[tooltip] == true end

--- Whether GameTooltip's last draw put the auction count of `itemId`'s own row (no
--- variant's) on it: the Market's row hover then leaves its own count out.
function BBB:TooltipCountsAuctions(itemId)
    local tooltip = rawget(_G, "GameTooltip")
    return itemId ~= nil and tooltip ~= nil and countShown[tooltip] == itemId
end

-- Whether the frame that owns the tooltip asked for the item alone: a row of a list built
-- with `itemHover = "bare"` (UI/List.lua lists them on BBB.TooltipBareOwners).
local function bareOwner(tooltip)
    local bare = BBB.TooltipBareOwners
    if type(bare) ~= "table" then return false end
    local owner = plainValue(answerOf(methodOf(tooltip, "GetOwner"), tooltip))
    if type(owner) ~= "table" then return false end
    local ok, listed = pcall(rawget, bare, owner)
    return ok and listed == true
end

--- Whether `tooltip`'s owner asked for the item alone: a file that adds rows of its own to
--- an item tooltip adds none then (the item finder's rows must carry no price).
function BBB:TooltipOwnerIsBare(tooltip) return bareOwner(tooltip) end

-- " · 3 h ago" behind a figure read before the one that dates the block, at `leadAt`, and by
-- enough to say so; else "".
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
-- For a character who can disenchant it, the materials of a piece of gear and what they bring on
-- average after the auction house's cut (Disenchant.lua's DisenchantFigures; no `net` where one
-- has no price); none for a piece in the bags whose slot alone says the game refuses it, by its own
-- line or at a press this session. A refill of the same piece within the second keeps the answer.
local materials = { link = nil, bag = nil, slot = nil, at = nil, made = nil }

local function readMaterials(itemId, link)
    if BBB:CanDisenchant(itemId, link) ~= true then return nil end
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

-- Whether the player's own scan is what read the oldest of those materials.
local function scanDatesMaterials(made)
    if type(BBB.ScanPriceFor) ~= "function" then return false end
    for _, part in ipairs(made.parts) do
        local ok, _, at = pcall(BBB.ScanPriceFor, BBB, part.itemId)
        if ok and at ~= nil and at == made.at then return true end
    end
    return false
end

-- What the piece brings disenchanted, `money`, or that one of its materials has no price; behind the
-- label the age of the oldest of them, where it is not the block's own.
local function addDisenchantRow(tooltip, made, money, leadAt)
    addRow(tooltip, label("TOOLTIP_DISENCHANT", "disenchant") .. olderAge(made.at, leadAt),
        money and BBB.FormatLabel("TOOLTIP_ABOUT", "about %s", money)
            or label("TOOLTIP_VARIANT_UNPRICED", "no price"), not money)
end

-- What to do with the stack, first of all. A way that is not the auction house has a row of its
-- own, with `why` or how much at its right; "Auction it" waits for the price row it opens. `made`
-- and `money`: what the piece's materials bring, `leadAt` the instant the block is dated by.
local function addWord(tooltip, word, why, made, money, leadAt)
    if word == "auction" then
        draw.word = label("TOOLTIP_SELL_AUCTION", "Auction it")
    elseif word == "vendor" then
        addRow(tooltip, label("TOOLTIP_SELL_VENDOR", "Vendor it"), why, true)
    elseif word == "disenchant" then
        addRow(tooltip, label("TOOLTIP_SELL_DISENCHANT", "Disenchant it")
            .. (money and olderAge(made.at, leadAt) or ""),
            money and BBB.FormatLabel("TOOLTIP_ABOUT", "about %s", money) or nil)
    elseif word == "keep" then
        local text = keepText(draw.itemId)
        if text then addRow(tooltip, text) end
    end
end

-- The block where no price row stands, nothing pricing the item or the switches hiding all that does:
-- the last price seen of it, dim like every figure that is not live, and what the piece's materials
-- bring, which waits for no key there. The closing row dates the first, else the second. Answers
-- whether either is held.
local function addUnpricedBlock(tooltip, made, bring, heads)
    local word, why, money, words
    if bring then word, why = sellAdvice() end
    if switch.buyout then money, words = lastSighting() end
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
    return draw.priced
end

-- Whether nothing supports the min buyout, and the market value, as what the item is worth: the
-- quote's own verdict (BBB:ItemPriceQuote), which rests on the flags of a WoW Forever row, so a row
-- that has none set is not quoted.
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

-- The min buyout with the stack's total, then the market value; `named`, under the first of
-- them, the leading figure's own age row where the delivered rows have another. Any variant's
-- figures under a variant with no price of its own are dim: white is the item's own live price. So
-- is a figure nothing supports, and with one source a trusted market value leads over it; neither
-- has a total.
local function addPriceRows(tooltip, unit, money, marketUnit, marketMoney, named, fields, row)
    local buyoutLabel = draw.own and label("TOOLTIP_LABEL", "min buyout each")
        or label("TOOLTIP_ANY_VARIANT_MIN_BUYOUT", "min buyout each, any variant")
    local marketLabel = draw.any
        and label("TOOLTIP_MARKET_LABEL_ANY_VARIANT", "market value each, any variant")
        or label("TOOLTIP_MARKET_LABEL", "market value each")
    local unsure, marketUnsure = draw.unpriced and not draw.seen, draw.unpriced
    if not draw.unpriced then
        unsure, marketUnsure = unsupportedFigures(fields, row)
        -- The row's doubt is of its own listing: one seen since under the market value is another.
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
        -- Promoted, the market value is the figure the stack's total multiplies.
        if not (money or marketUnsure) then addStackRow(tooltip, marketUnit) end
    end
end

-- Draws the price block's own rows and leaves what the rows after them need in `draw`: whether the
-- list of variants hangs and the instant it is measured by, and the instant the block is dated by
-- (`at`). closeBlock ends it.
local function addPriceLine(tooltip, itemId, slotOf)
    if not itemId then return end
    -- A modern tooltip can be refilled with another item with no clear dispatch: stop any
    -- prior ticker, retraction and refill before deciding this fill's row.
    stopItemAge(tooltip)
    stopRefRetraction(tooltip)
    stopRefWords(tooltip)
    wordsChangeAt = nil
    countShown[tooltip] = nil
    unfolds[tooltip] = nil
    -- The item lock's line is no price: it stands above the price rows and before every
    -- gate on them.
    local bag, slot = filledSlot(tooltip, slotOf)
    local held = heldLine(bag, slot)
    if held then
        local r, g, b = layout.heldColor()
        tooltip:AddLine(held, r, g, b)
    end
    -- KILL SWITCH, read at call time. It grants nothing: the resolution below answers nil
    -- unless a source is open.
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    -- The item finder's rows: a price there would be a lookup by name.
    if bareOwner(tooltip) then return end
    -- The player's switches, resolved whole inside one containment; unreadable fails closed.
    if not switchedOn() then return end
    -- The player's key, where one is chosen: the block waits for it, but for a min buyout he keeps.
    if not (switch.kept or BBB:TooltipKeyHeld()) then return end
    -- The hovered link, the WoW Forever price variant it names, and the slot.
    draw.link = shownLink(tooltip)
    draw.variant = priceVariantOf(draw.link, itemId)
    draw.bag, draw.slot = bag, slot
    -- ONE bucket resolution for the whole draw: per figure, a window closing between them
    -- drew the buyout row and dropped the market row, and Retail re-dispatches about ten
    -- times a second.
    local row, fields, expiresAt, downloadTime, observedAt,
        buyout, fromScan, scanAt, scanEndsAt, deliveredOpen, scanOpen,
        itemObservedAt, deliveredContinuous, scanContinuous,
        fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom, _, _, variantExact, _, _, ownAuctions =
        BBB:GetPriceRow(itemId, draw.variant)
    -- MARKET VALUE IS DELIVERED-ONLY (one sweep cannot honestly produce an aggregate), read
    -- off the delivered row by name with the last occurrence winning, as the bucket's column
    -- map does. The min buyout arrives already arbitrated and validated by Bridge. Each goes
    -- through the shared validator; then a zero is no more a price than an absent cell, on
    -- either figure (Bridge's marketCopper and ItemPriceQuote hold the same rule, so the bag
    -- line agrees).
    local minBuyout = type(buyout) == "number" and buyout >= 1 and BBB:FormatMoneyIcons(buyout) or nil
    local marketCol = row and fields and columnOf(fields, "marketValue")
    local marketValue = marketCol and BBB:FormatMoneyIcons(row[marketCol]) or nil
    local marketUnit = marketValue and math.floor(tonumber(row[marketCol]) or 0)
    if not (marketUnit and marketUnit >= 1) then marketValue = nil end
    local priced = minBuyout ~= nil or marketValue ~= nil
    -- A hidden min buyout takes the sweep's and the guildmate's halves with it: every row
    -- left is the delivery's, so the block has that one provenance and its close.
    if not switch.buyout then
        minBuyout = nil
        scanContinuous, scanEndsAt, peerEndsAt = false, nil, nil
    end
    if not minBuyout then fromScan, fromPeer = false, false end
    -- Where both rows are plain switches the market row is the player's to show or hide
    -- wherever it would draw; elsewhere a market value with no buyout above it is the only
    -- figure and stays.
    if marketValue and not switch.market and (switch.plain or minBuyout) then marketValue = nil end
    -- A WoW Forever variant (PriceVariantOf answers on that client alone) the read holds no
    -- figure of its own for: the figures are the item's, any variant's, and its stack total,
    -- sales, trend and last sighting would read as this variant's, so they are not drawn.
    draw.unpriced = priced and draw.variant ~= nil and not variantExact
    local lastCopper, lastAt, lastOwn
    -- A last-seen figure is a buyout, so it hides with that row.
    if draw.unpriced and switch.buyout then
        lastCopper, lastAt, lastOwn = BBB:PriceVariantLastSeen(itemId, draw.variant)
    end
    -- The instant the row with our name states: the source's that leads.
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
    -- The instant and value of the figure the block leads with: an unpriced variant's last
    -- sighting, else the min buyout's, else the delivered rows' instant alone.
    local leadAt, leadCopper
    if draw.unpriced then
        leadAt, leadCopper = statedStamp(lastAt), lastCopper
    elseif priced then
        leadAt, leadCopper = datedAt, minBuyout and buyout or nil
    end
    local seenUnit, seenAt = seenLead(leadAt, leadCopper)
    if seenUnit then
        draw.seen, minBuyout, buyout = true, BBB:FormatMoneyIcons(seenUnit), seenUnit
        datedAt, leadAt, leadCopper = seenAt, seenAt, seenUnit
        fromScan, fromPeer = false, false
    end
    -- The delivered row's sales and trend figures.
    local soldLabel, sold, changeLabel, change
    if priced and (switch.trend or switch.sold) and row and not draw.unpriced then
        soldLabel, sold, changeLabel, change = trendRows(fields, row)
    end
    -- What its materials bring, for a character who can disenchant the piece. No row that is switched
    -- on gives its place to it, and with no key held the block is no taller for it than 0.97.0's: it
    -- has the row "Auction it" gave up by opening the price row, or waits for the long form, where it
    -- stands over the materials.
    local sells = switch.sell and BBB:TooltipSellOffered()
    local made = sells and not switch.kept and materialsOf(itemId, draw.link) or nil
    local bring = made and made.net and BBB:FormatMoneyIcons(made.net) or nil
    local heads = made ~= nil and longForm()
    draw.made = made
    if not (minBuyout or marketValue or sold or change) then
        -- The stamps come back whenever a source is OPEN, item or not, which separates
        -- "nothing open" from "nothing priced for this item" for the once-per-session cue: the
        -- line that the prices ended, left for the first hover with nothing on it.
        if not (addUnpricedBlock(tooltip, made, bring, heads) or deliveredOpen or scanOpen or peerOpen) then
            noteWindowClosed()
        end
        return
    end
    -- Any other variant link priced at its base item (Retail's bonus ids, a Classic random
    -- suffix, a WoW Forever green's link the variant reader cannot read) says so in its
    -- leading row; an exact variant figure is that variant's, under the plain labels.
    draw.any = draw.unpriced or (not variantExact and namesVariantOf(draw.link, itemId))
    -- A listing the player saw of the hovered variant is that variant's own.
    draw.own = not draw.any or (draw.seen and draw.variant ~= nil) or false
    draw.led = draw.own and (draw.seen or fromPeer) and buyout or nil
    -- The count speaks only of the hovered item's own row.
    local count = sells and not draw.any and auctionsText(fields, row, ownAuctions) or nil
    -- Two provenances (another source leads, the delivered rows under it): the name stands on the
    -- leading figure's own age row, and the delivered rows' closes. With one, the name closes.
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
    local word, why
    if sells and not switch.kept then word, why = sellAdvice(seenUnit or fromPeer and buyout or nil) end
    addWord(tooltip, word, why, made, bring, datedAt)
    -- A variant the player saw a listing of has that for its price.
    local saidNoPrice = draw.seen
        or draw.unpriced and not switch.kept and addUnpricedLead(tooltip, lastCopper, lastAt, lastOwn) or nil
    addPriceRows(tooltip, buyout, minBuyout, marketUnit, marketValue, twoSources, fields, row)
    -- Only with no min buyout above it: a buyout that leads (the player's or a guildmate's newer
    -- scan) is itself the listing the line would deny. It is a buyout, so it hides with that row.
    if not (minBuyout or draw.unpriced) and marketValue and switch.buyout then
        addLastSeenLine(tooltip, fields, row, itemObservedAt)
    end
    -- With no price row for it to open, the word stands alone, on the row it always had.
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
    -- The list's rows are the figures the two switches show, so it hangs only under one.
    draw.list = switch.variants and (minBuyout or marketValue) and true
    draw.listAt = fromScan and scanAt or delivered and deliveredContinuous and itemObservedAt or nil
    draw.listScan = fromScan and true or false
    draw.saidNoPrice, draw.at = saidNoPrice, datedAt
    -- What closes the block, once every other row has drawn.
    if twoSources then
        draw.words = deliveredRowsAge(observedAt, downloadTime, itemObservedAt, deliveredContinuous,
            not marketValue and "trend" or (sold or change) and "both" or "market")
        draw.closes, draw.right, draw.stamp = draw.words and "dated" or nil, count, nil
    elseif (delivered or (fromScan and ownAuctions ~= nil)) and dated then
        draw.right = draw.ends or count
    end
    -- A held price really drew, so this player has a window to be told about the end of.
    if priced then windowSeen = true end
    draw.priced = true
end

-- ── Rows other files hang in the block (Retail and WoW Forever) ─────────────
--
-- A file adds rows of its own to GameTooltip's block through BBB:RegisterTooltipRows, never a
-- post-call of its own, in one of three places: "detail", right under the price block's own rows
-- and on the pinned window too, "rows", under everything else, and "last", right over the closing
-- row. The block's gates (the kill switch, the Prices switch, a bare owner, a readable item) are
-- asked once here. Each hook writes through one writer in the block's shape, into a buffer that
-- draws only when the hook returns and every figure it wrote has an age row after it (a detail's
-- are the block's own, dated by the closing row); a hook that faults costs its own rows and no one
-- else's. The one exception, WaylaidTooltip.lua, reads the tooltip data's own lines and draws on
-- the pinned window too: it draws itself, through BBB:RegisterTooltipBlock, and arms that window's
-- retraction through BBB:ArmPinnedRetraction.
local MAX_ROW_HOOKS = 4
local rowHooks, rowBlocks = { detail = {}, rows = {}, last = {} }, {}
local hookRows = { n = 0, kinds = {}, texts = {}, money = {}, dim = {}, open = false }
local hookWriter = {}

-- What a hook may read of the fill it hangs in: the item's link, the WoW Forever variant it names,
-- the bag slot it was filled from (nil for anything else), the instant the block is dated by, what the
-- piece's materials bring (nil for a character who cannot have them), whether the `long` form is asked
-- for, how many lines the tooltip had before ours, `stack()` for the count and whether it is soulbound,
-- `ways()` for what that stack brings at auction after the cut and at a vendor, `older(at)`, " · 3 h
-- ago" for a figure read before the block's own, and `words`, the closing row's own source and age.
local fill = { stack = shownStack, older = function(at) return olderAge(at, draw.at) end }

-- The closing row's own source and age, for a row over it that would say the same again; nil where
-- there is none or it dates the delivered rows alone.
local function closingWords() return draw.closes == "named" and draw.words or nil end

-- What the bag stack brings after the house's cut and what a vendor pays for it, each nil where that
-- way is shut or its figure is not the stack's own. Where another price of its own leads in the place
-- of the one the player holds (`draw.led`), that is what the auction brings, one held or not.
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

local function readFill(tooltip)
    fill.link, fill.variant, fill.bag, fill.slot = draw.link, draw.variant, draw.bag, draw.slot
    fill.at, fill.lines = draw.at, draw.lines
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

--- The writer's rows, each answering whether it took the row: `figure(text, copper)`, a label and
--- a whole, non-negative copper figure in the block's coins; `pair(text, right)`, a label and
--- words at its right; `note(text)`, a label with nothing there; `age(text)`, the age row that
--- dates the figures above it, taken only under a row of the same hook's, and `dated()` in its
--- place where the closing row's `words` say the same. `dim` true: the row in the muted ink.
--- `foldsOut()` says what this hook draws has a long form, so the hover is built again as that
--- form's key goes down and up.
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

-- Whether the buffered rows may draw: every figure has an age row after it.
local function hookRowsDated()
    local undated = false
    for i = 1, hookRows.n do
        local kind = hookRows.kinds[i]
        if kind == "figure" then undated = true elseif kind ~= "note" then undated = false end
    end
    return not undated
end

-- The buffer onto the tooltip.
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

--- Hang `fn(tooltip, itemId, write, fill)` in every GameTooltip item fill on a client with the
--- modern tooltip (Retail and WoW Forever), at `place` (above; "rows" where none is named). True
--- once taken (a second registration of the same function changes nothing), false for anything but
--- a function, for no such place and past four hooks in one. A hook that adds rows a bare owner
--- must not carry asks TooltipOwnerIsBare itself too.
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

--- Let `fn(tooltip, data, words)` draw rows of its own, on the hover and the pinned window alike,
--- over the closing row: `data` is the item's tooltip data, `words` what a hook's `fill.words` is. It
--- asks every gate itself, and sets each row's words through BBB:TooltipRowText.
function BBB:RegisterTooltipBlock(fn)
    if type(fn) ~= "function" then return false end
    rowBlocks[#rowBlocks + 1] = fn
    return true
end

--- `text` as the next row such a file draws: opened on a capital, and with our name only where the
--- row is the block's first, since the closing row says it for every other.
function BBB:TooltipRowText(text)
    if type(text) ~= "string" then return text end
    local alone = draw.first and not draw.closes
    draw.first = false
    local lead = layout.named("")
    if text:sub(1, #lead) == lead then text = text:sub(#lead + 1) end
    return alone and layout.named(text) or layout.opened(text)
end

local function addHookedRows(tooltip, itemId, place)
    local hooks = rowHooks[place]
    if #hooks == 0 or not itemId then return end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    if (tooltip ~= GameTooltip and place ~= "detail") or bareOwner(tooltip) then return end
    if not switchedOn() or not BBB:TooltipKeyHeld() then return end
    readFill(tooltip)
    for i = 1, #hooks do
        if runRowHook(hooks[i], tooltip, itemId, place) then flushHookRows(tooltip) end
    end
    hookRows.n = 0
end

-- ── The player's own max price (Retail and WoW Forever) ─────────────────────
--
-- An item on one of the player's Shopping lists carries one row: the max price of the first
-- line holding it in the lists' own order (a line of gear only for its own version, a line
-- naming none only for a link naming none), or "Any price" where that line has none. The
-- player's own figure, not market data, so it names no source or age; it draws under the
-- Prices switch whatever the price windows say, never on a bare owner. The lines are read
-- through ShoppingLists.lua's accessor, once a write. Over a merchant's goods how many are still
-- to buy (buyText) stands there, in place of "Any price". An item on no list and not to buy here
-- returns before anything is built, since Retail re-dispatches the post-call many times a second
-- while a tooltip is up.
local listIndex = { generation = false, byItem = nil }

local function listLines(itemId)
    local read, generation = BBB.ShoppingLocalLists, nil
    if type(read) ~= "function" then return nil end
    if type(BBB.ShoppingLocalGeneration) == "function" then
        generation = BBB:ShoppingLocalGeneration()
    end
    if listIndex.byItem == nil or listIndex.generation ~= generation then
        local byItem = {}
        for _, list in ipairs(read(BBB) or {}) do
            for _, line in ipairs(type(list) == "table" and list.lines or {}) do
                local id = tonumber(line.itemId)
                if id ~= nil then
                    byItem[id] = byItem[id] or {}
                    byItem[id][#byItem[id] + 1] = line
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
        if suffix == nil or suffix == 0 then
            if variant == nil then return line end
        elseif variant ~= nil and type(BBB.ItemSuffixBonus) == "function"
            and BBB:ItemSuffixBonus(itemId, suffix) == variant then
            return line
        end
    end
    return nil
end

-- The player's own max price for the item, and over a merchant's goods what is still to buy.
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

-- Every row of ours on one fill, top to bottom.
local function drawRows(tooltip, itemId, slotOf, data)
    draw.lines = readableNumber(answerOf(methodOf(tooltip, "NumLines"), tooltip))
    addPriceLine(tooltip, itemId, slotOf)
    if data ~= nil then
        addHookedRows(tooltip, itemId, "detail")
        if draw.list then
            addVariantRows(tooltip, itemId, draw.variant, draw.listAt, draw.listScan, switch.buyout,
                switch.market, draw.saidNoPrice)
        end
        addListRow(tooltip, itemId)
        addHookedRows(tooltip, itemId, "rows")
        for i = 1, #rowBlocks do pcall(rowBlocks[i], tooltip, data, closingWords()) end
        addHookedRows(tooltip, itemId, "last")
    end
    closeBlock(tooltip)
end

-- A fill one of our rows sets off itself draws nothing: the draw in progress is the outer one's.
-- `data` is the modern tooltip's, nil on the legacy one, which has the price block alone.
local function drawBlock(tooltip, itemId, slotOf, data)
    if draw.busy then return end
    beginDraw(tooltip, itemId)
    draw.busy = true
    local ok, err = pcall(drawRows, tooltip, itemId, slotOf, data)
    draw.busy = nil
    if not ok then error(err, 0) end
end

-- The item's public id->name mapping for the desktop's name index (Names.lua); a showing
-- tooltip has the item cached, so GetItemInfo resolves at once.
local function noteItemName(itemId)
    -- Callability, not presence: a truthy non-function would raise in the hook.
    if itemId and type(BBB.RecordItemName) == "function" then BBB:RecordItemName(itemId) end
end

-- Modern (Retail and WoW Forever)
local function onTooltipItem_Modern(tooltip, data)
    -- data.id is the id this post-call is about (the info being PROCESSED), where
    -- TooltipUtil.GetDisplayedItem reads the primary info and costs two item calls per
    -- dispatch. It is documented nilable, so the fallback stays. A secret id is no id: it
    -- would raise wherever it is compared, here or in the name index.
    local itemId, secretId = nil, false
    if type(data) == "table" then
        local okId, id = pcall(fieldOf, data, "id")
        itemId = okId and plainValue(id) or nil
        secretId = okId and id ~= nil and itemId == nil
    end
    -- The primary info's item is not the one a secret id stood for.
    if not itemId and not secretId and TooltipUtil and TooltipUtil.GetDisplayedItem then
        local okShown, _, _, id = pcall(TooltipUtil.GetDisplayedItem, tooltip)
        itemId = okShown and plainValue(id) or nil
    end
    -- The name index wants every frame that shows an item; only the PRICE line is
    -- restricted to the frames the player is reading.
    noteItemName(itemId)
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
    drawBlock(tooltip, itemId, modernSlot, type(data) == "table" and data or {})
end

-- Legacy (every Classic flavor: Era/TBC/Mists)
local function onTooltipItem_Legacy(self)
    local itemId = tooltipItemId(self)
    if not itemId then return end
    noteItemName(itemId)
    -- Some Classic frames dispatch OnTooltipSetItem twice per fill; the stamp, cleared by
    -- OnTooltipCleared before every refill, keeps the price line single. noteItemName stays
    -- above it, so the name index loses nothing.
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

-- One script hooked on a frame that takes it, contained: another addon can replace any of
-- these globals, and a raise would cost every hook after it.
local function hookScript(frame, script, fn)
    if type(frame) ~= "table" or type(frame.HookScript) ~= "function" then return false end
    return (pcall(frame.HookScript, frame, script, fn))
end

local function hookTooltipLifecycle(tooltip)
    hookScript(tooltip, "OnTooltipCleared", onTooltipCleared)
    hookScript(tooltip, "OnHide", onTooltipHidden)
end

-- Name capture ONLY, for the frames the player is not reading (on Classic the comparison
-- frames run their own OnTooltipSetItem; Retail's post-call already covers them). Never a
-- price line there, so it is stateless and a double dispatch is free.
local function onTooltipName_Legacy(self)
    noteItemName(tooltipItemId(self))
end

-- THE KEY'S REFILL. As the chosen key goes down or up (MODIFIER_STATE_CHANGED names the
-- left or right one), a hover showing an item is built again from the info it was filled
-- from, as the client builds it again when an item's data arrives, so the block comes and
-- goes with the pointer still; the pinned window refills from its link where its item has a
-- price. The long form's key does the same for a tooltip that has one. Never an item
-- finder's row. The client's rebuild clears every line and builds again from the info alone,
-- so only a tooltip whose every line came from its info is built again: a line its owner wrote
-- after the fill (the mailbox's COD amount, another addon's rows) would go. A hover the client
-- refills itself is left to it; any other waits for its next build with the key held.
local KEY_EVENTS = { LSHIFT = "shift", RSHIFT = "shift", LCTRL = "ctrl", RCTRL = "ctrl",
    LALT = "alt", RALT = "alt" }

-- The line count GameTooltip and the pinned window held as the client finished each build
-- from its info (a post-hook on ProcessInfo, which the Set* calls and the rebuild both go
-- through), or false where it vouches for none (an info that is not now the tooltip's primary
-- one built nothing or was appended), and the owner whose fill it was: the client keeps the
-- info until the tooltip hides, so a frame that takes it and writes text leaves the old item
-- named. A clear or a SetOwner forgets both. The addon's own weak tables: nothing is written
-- onto the frame.
local builtLines = setmetatable({}, { __mode = "k" })
local builtOwner = setmetatable({}, { __mode = "k" })

local function lineCount(tooltip)
    return readableNumber(answerOf(methodOf(tooltip, "NumLines"), tooltip))
end

local function ownerOf(tooltip)
    return plainValue(answerOf(methodOf(tooltip, "GetOwner"), tooltip))
end

-- Whether a processed info stood first. An appended one (AppendInfo) can follow lines the
-- owner wrote between the two, which a rebuild of both would drop and no count can see.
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

-- Whether the client refills the hover itself: GameTooltip_OnUpdate calls the owner's
-- UpdateTooltip, else the tooltip's, every 0.2 s, and that fill runs the owner's lines too.
local function refilledByClient(tooltip, owner)
    if methodOf(tooltip, "UpdateTooltip") then return true end
    return type(owner) == "table" and methodOf(owner, "UpdateTooltip") ~= nil
end

-- Whether every line `tooltip` holds came from its last build: that build's count, for its owner.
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

-- The pinned window on a key move, under the hover's rule: refilled from its link only where
-- every line it holds came from its last build and the sources price its item. A source
-- change, a setting and the price close refill it through their own paths.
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

-- The key only hides, so with the kill switch or the Prices switch off it brings nothing.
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

function BBB:InitTooltip()
    -- OnEnable can run again across a disable/enable; a second registration would double
    -- every line.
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
        listen()
    else
        hookScript(GameTooltip, "OnTooltipSetItem", onTooltipItem_Legacy)
        -- The slot-fill record behind legacy rule 3 (see legacySlot). GameTooltip
        -- only: ItemRefTooltip shows links, which never have a stack.
        installSlotFillHooks(GameTooltip)
        hookScript(ItemRefTooltip, "OnTooltipSetItem", onTooltipItem_Legacy)
        -- Built by explicit append: a nil hole in an array literal would truncate ipairs.
        local nameOnly = {}
        nameOnly[#nameOnly + 1] = _G.ShoppingTooltip1
        nameOnly[#nameOnly + 1] = _G.ShoppingTooltip2
        nameOnly[#nameOnly + 1] = _G.ItemRefShoppingTooltip1
        nameOnly[#nameOnly + 1] = _G.ItemRefShoppingTooltip2
        -- Type-checked at every depth: EmbeddedItemTooltip is a global another addon can
        -- replace, and indexing a non-table would cost every hook below.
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
