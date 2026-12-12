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

-- THE BLOCK'S SHAPE: label and figure pairs under one branded row, ages as notes. Indents
-- are layout and live here, not in a locale value: block rows one step, the stack row a
-- step further. Colours come from the window's palette at call time: the branded label
-- gold, figures white, secondary labels grey, ages the dimmest grey. The words carry
-- every fact; the colours only rank them.
local layout = { block = "  ", nested = "    " }

local function ink(token, r, g, b)
    if type(BBB.PaletteRGB) == "function" then return BBB.PaletteRGB("token", token, r, g, b) end
    return r, g, b
end

function layout.labelColor() return ink("text.mid", 0.73, 0.71, 0.66) end
function layout.ageColor() return ink("text.low", 0.58, 0.56, 0.52) end
-- The sell word ranks with the figures it sums up: their white, whichever word it is.
function layout.wordColor() return 1, 1, 1 end
-- The item lock's line, in the hue a refusal's reason takes.
function layout.heldColor() return ink("tip.reason", 0.88, 0.64, 0.24) end

-- Whether the draw in progress put the auction count on an age row.
local countDrawn = false

-- An age row: the block's indent, the dimmest grey; `right`, where given, the auction count
-- that row dates, on its right in the same ink.
local function addAgeRow(tooltip, text, right)
    local r, g, b = layout.ageColor()
    if right then
        tooltip:AddDoubleLine(layout.block .. text, right, r, g, b, r, g, b)
        countDrawn = true
        return
    end
    tooltip:AddLine(layout.block .. text, r, g, b)
end

-- A secondary label and figure pair: grey label, white figure.
local function addFigureRow(tooltip, indent, text, money)
    local r, g, b = layout.labelColor()
    tooltip:AddDoubleLine(indent .. text, money, r, g, b, 1, 1, 1)
end

-- Money renders through Bridge.lua's BBB:FormatMoneyIcons, never GetCoinTextureString,
-- which drops zero denominations.

-- How close the delivered window must be to closing before the row counts down instead
-- of stating the age. No lower floor: the countdown runs to the close, and "prices end
-- in 1m" is the one fact that matters in the last minute.
local WINDOW_SOON_SECONDS = 30 * 60

-- How old a STAMP is, in /bbb status's shared phrasing, or nil when it cannot be stated:
-- absent, non-numeric, NaN (it passes every comparison) or dated ahead of the clock.
-- "updated unknown" would read as a fault, so an unstateable age draws no row. The two
-- stamps (observation and download) are validated separately, since a chunk can carry
-- a good one beside a corrupt one. It also notes when the age it states will read
-- differently (`noteWordsChange`, from Core's ScanAgeChangesAt) for the pinned window.
local wordsChangeAt = nil  -- the earliest such instant the draw in progress noted

local function noteWordsChange(at)
    if type(at) ~= "number" or at ~= at then return end
    if wordsChangeAt == nil or at < wordsChangeAt then wordsChangeAt = at end
end

local function priceAge(stamp, now)
    if type(BBB.ScanAgeText) ~= "function" then return nil end
    if type(stamp) ~= "number" or stamp ~= stamp then return nil end
    if stamp <= 0 then return nil end
    -- Noted before the future-stamp refusal: such a stamp becomes stateable at its own
    -- instant, and the row reads differently from then on.
    if type(BBB.ScanAgeChangesAt) == "function" then noteWordsChange(BBB:ScanAgeChangesAt(stamp)) end
    if stamp > now then return nil end
    return BBB:ScanAgeText(stamp)
end

-- A continuous Forever row is attributed to one item's observation instant. At most one
-- bounded updater per tooltip edits its row in place; a clear, hide or new item ends it.
local activeItemAge = {}
-- The updater a clear or hide last stood down, per tooltip: the client refills a hovered
-- slot five times a second (clear, then fill), and a refill of the same item at the same
-- stamp takes it back with its pending callback instead of building and arming another.
local retiredItemAge = {}

local function stopItemAge(tooltip)
    local state = activeItemAge[tooltip]
    if state then
        state.active = false
        retiredItemAge[tooltip] = state
    end
    activeItemAge[tooltip] = nil
end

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

-- A continuous row's ticking age in BBB:PriceAgeText's shared wording, through one query
-- table refilled per call (this runs once a second while a tooltip is up). `still` is a
-- row painted once: minutes at most, no seconds to freeze beside a ticking row.
local ageQuery = { source = "continuous" }

local function itemAgeText(stamp, fromScan, still)
    ageQuery.asOf = stamp
    ageQuery.fromScan = fromScan and true or false
    return BBB:PriceAgeText(ageQuery, nil, still)
end

-- A still continuous age (minutes, then days and hours past a day) next reads
-- differently at its next whole step, noted for the pinned window's refill.
local function noteStillAgeChange(stamp)
    local now = BBB:ServerNow()
    if type(stamp) ~= "number" or type(now) ~= "number" or stamp > now then return end
    local age = now - stamp
    local step = age >= 86400 and 3600 or 60
    noteWordsChange(stamp + step * (math.floor(age / step) + 1))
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

local refreshItemAge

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

local function armItemAge(state)
    if not state.active or state.armed or activeItemAge[state.tooltip] ~= state then return end
    local after = BBB.ClientAfter
    if type(after) ~= "function" then return end
    state.armed = true
    local wake = state.wake
    if not wake then
        wake = function()
            state.armed = false
            refreshItemAge(state)
        end
        state.wake = wake
    end
    local ok, armed = pcall(after, 1, wake)
    if not ok or not armed then state.armed = false end
end

refreshItemAge = function(state)
    if not state.active or activeItemAge[state.tooltip] ~= state then return end
    local shown = state.tooltip and state.tooltip.IsShown
    local okShown, isShown = false, false
    if type(shown) == "function" then okShown, isShown = pcall(shown, state.tooltip) end
    if not okShown or not plainValue(isShown) or displayedItemId(state.tooltip) ~= state.itemId
        or priceVariantOf(shownLink(state.tooltip), state.itemId) ~= state.variant then
        stopItemAge(state.tooltip)
        return
    end
    local text, tickable = itemAgeText(state.stamp, state.fromScan)
    if not tickable then
        stopItemAge(state.tooltip)
        return
    end
    local okSet = pcall(state.line.SetText, state.line, layout.block .. text)
    if not okSet then
        stopItemAge(state.tooltip)
        return
    end
    -- The count on the row's right was placed against the words drawn with it: words wider
    -- than any yet shown lay the tooltip out again, so they never run under the count.
    if state.counted then
        local width, measured = ageWidth(state.line, text)
        -- A width in the other unit says nothing against the widest: it starts again.
        if measured ~= state.measured or width > state.widest then
            state.widest, state.measured = width, measured
            local show = methodOf(state.tooltip, "Show")
            if show then pcall(show, state.tooltip) end
        end
    end
    armItemAge(state)
end

local function addContinuousItemMetadataLine(tooltip, itemId, stamp, fromScan, variant, right)
    local text, tickable = itemAgeText(stamp, fromScan)
    addAgeRow(tooltip, text, right)
    if not tickable then return nil end
    local line = metadataFontString(tooltip)
    if not line then return nil end
    fromScan = fromScan and true or false
    local state = retiredItemAge[tooltip]
    retiredItemAge[tooltip] = nil
    if state and state.itemId == itemId and state.variant == variant and state.stamp == stamp
        and state.fromScan == fromScan then
        state.active, state.line = true, line
    else
        state = {
            active = true,
            tooltip = tooltip,
            itemId = itemId,
            variant = variant,
            stamp = stamp,
            fromScan = fromScan,
            line = line,
        }
    end
    state.counted = right ~= nil
    state.widest, state.measured = ageWidth(line, text)
    activeItemAge[tooltip] = state
    return state
end

-- The player's OWN scan has its own form, "your scan · updated 2h ago": where the
-- figure came from and when. No countdown beside it: the scan window is measured forward
-- from the reading, so its age and its remainder are one fact. The age goes through
-- priceAge like every stamp.
local function addScanMetadataLine(tooltip, scanAt, now)
    local age = priceAge(scanAt, now)
    if not age then return end
    addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_SCAN_AGED", "your scan · updated %s", age))
end

-- A guildmate's or groupmate's scan (PeerPrices.lua) names whose scan and its age, in
-- BBB:PriceAgeText's words.
local peerQuery = { source = "peer" }

local function addPeerMetadataLine(tooltip, peerAt, peerFrom, now)
    if not priceAge(peerAt, now) then return end
    peerQuery.asOf, peerQuery.peerFrom = peerAt, peerFrom
    local text = BBB:PriceAgeText(peerQuery)
    if type(text) == "string" then addAgeRow(tooltip, text) end
end

-- A finite delivery's age and whether it is only the FETCH's: `observedAt` (when the
-- market was read) where it validates, else `downloadTime` (when the chunk arrived,
-- which says nothing about how old its rows are); nil when neither is stateable. In that
-- order, so a valid observation instant notes only its own rungs.
local function deliveredAge(observedAt, downloadTime, now)
    local observed = priceAge(observedAt, now)
    if observed then return observed, false end
    local fetched = priceAge(downloadTime, now)
    if fetched then return fetched, true end
    return nil
end

local function deliveredAgeText(age, fetched)
    if fetched then return BBB.FormatLabel("TOOLTIP_DELIVERY_FETCHED_AGED", "delivered %s", age) end
    return BBB.FormatLabel("TOOLTIP_DELIVERY_AGED", "updated %s", age)
end

-- The delivered market value's own age, when the leading figure came from the player's
-- sweep: the two figures have different sources and ages. In the delivered forms' words,
-- static (the tooltip's one ticker belongs to the leading row); unstateable draws nothing.
-- `dates` names the rows it dates: "market", "trend" (the sales and trend rows) or "both";
-- `right` is the delivered row's auction count, or nil.
local function addMarketAgeLine(tooltip, observedAt, downloadTime, itemObservedAt,
    deliveredContinuous, dates, right)
    local age
    if deliveredContinuous then
        age = itemAgeText(itemObservedAt, false, true)
        noteStillAgeChange(itemObservedAt)
    else
        local now = BBB:ServerNow()
        if type(now) ~= "number" then return end
        local stamp, fetched = deliveredAge(observedAt, downloadTime, now)
        if not stamp then return end
        age = deliveredAgeText(stamp, fetched)
    end
    if type(age) ~= "string" then return end
    if dates == "both" then
        addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_MARKET_TREND_AGED",
            "market value, sales and trend · %s", age), right)
    elseif dates == "trend" then
        addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_TREND_AGED", "sales and trend · %s", age),
            right)
    else
        addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_MARKET_AGED", "market value · %s", age),
            right)
    end
end

-- Whether a guildmate's scan outlives the delivered close for this item, as the player's
-- own sweep can.
local function peerOutlivesTheClose(itemId, peerEndsAt, expiresAt)
    if type(peerEndsAt) ~= "number" or peerEndsAt <= expiresAt then return false end
    if type(BBB.OpenPeerPrices) ~= "function" then return false end
    local ok, map = pcall(BBB.OpenPeerPrices, BBB)
    return ok and type(map) == "table" and map[itemId] ~= nil
end

-- The age row for the LEADING figure, said on every draw: a figure with no stamp is read
-- as fresh. ONE row at most: the age alone at or past WINDOW_SOON_SECONDS, the countdown
-- inside it, and nothing where no age is stateable. The stamp is `deliveredAge`'s, and a
-- fetch-only stamp is worded as the delivery's arrival. `observedAt` is a payload-level
-- max, so for one item it can understate the age; the lanes sweep a realm uniformly, and
-- the verb stays "updated", never "priced". `right`, the delivered row's auction count,
-- stands only on a delivered row's age.
local function addMetadataLine(tooltip, itemId, expiresAt, downloadTime, observedAt,
    fromScan, scanAt, scanEndsAt, itemObservedAt, deliveredContinuous, scanContinuous,
    fromPeer, peerAt, peerFrom, peerEndsAt, variant, right)
    local now = BBB:ServerNow()
    if type(now) ~= "number" then return end
    if fromPeer then return addPeerMetadataLine(tooltip, peerAt, peerFrom, now) end
    -- The row is about the LEADING figure: a buyout from the player's sweep gets the scan
    -- form even over a delivered market value.
    if fromScan then
        if scanContinuous then
            return addContinuousItemMetadataLine(tooltip, itemId, scanAt, true, variant)
        end
        return addScanMetadataLine(tooltip, scanAt, now)
    end
    if deliveredContinuous then
        return addContinuousItemMetadataLine(tooltip, itemId, itemObservedAt, false, variant,
            right)
    end
    -- Unreachable from a draw (a non-scan leading figure implies an open window), but
    -- everything below does arithmetic on this stamp.
    if type(expiresAt) ~= "number" then return end
    local age, fetched = deliveredAge(observedAt, downloadTime, now)
    local remaining = expiresAt - now
    -- THE COUNTDOWN IS ABOUT THE SURFACE, NOT ONE SOURCE: where the player's sweep (open
    -- past the close, continuous on WoW Forever) or a guildmate's scan outlives the
    -- delivered close AND lists this item, the figures do not go at the close, so the row
    -- states the age instead. Asked only inside the countdown band.
    local outlivesTheClose = remaining < WINDOW_SOON_SECONDS
        and ((scanContinuous or (type(scanEndsAt) == "number" and scanEndsAt > expiresAt))
                and type(BBB.ScanPriceFor) == "function" and BBB:ScanPriceFor(itemId) ~= nil
            or peerOutlivesTheClose(itemId, peerEndsAt, expiresAt))
    if remaining >= WINDOW_SOON_SECONDS or outlivesTheClose then
        -- No countdown is due, so the row is the age alone. Its words next change where
        -- the countdown band begins: the first whole second with LESS than half an hour
        -- left.
        if remaining >= WINDOW_SOON_SECONDS then
            noteWordsChange(math.floor(expiresAt - WINDOW_SOON_SECONDS) + 1)
        end
        if not age then return end
        addAgeRow(tooltip, deliveredAgeText(age, fetched), right)
        return
    end
    -- The phrasing comes from the subsystem that owns it, and this is also the guard for a
    -- window that closed since the clock read above: PriceWindowText re-resolves through
    -- currentBucket and answers nil, so the draw ends here.
    local left = BBB:PriceWindowText()
    if not left then return end
    local text
    if age and fetched then
        text = BBB.FormatLabel("TOOLTIP_WINDOW_SOON_FETCHED_AGED",
            "prices end in %s · delivered %s", left, age)
    elseif age then
        text = BBB.FormatLabel("TOOLTIP_WINDOW_SOON_AGED", "prices end in %s · updated %s",
            left, age)
    else
        text = BBB.FormatLabel("TOOLTIP_WINDOW_SOON", "prices end in %s", left)
    end
    -- "prices end in" alone states no age, so the count it would leave undated goes too.
    addAgeRow(tooltip, text, age and right or nil)
    -- Whole minutes rounded UP, so the words next change at the minute below.
    local minutesLeft = math.ceil(remaining / 60)
    if minutesLeft > 1 then noteWordsChange(expiresAt - 60 * (minutesLeft - 1)) end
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

-- The player's tooltip switches: the price line, then the stack row, the market row and
-- the price change row, which only hide within it, the change's span, whether both
-- figure rows are plain switches (TooltipBuyoutOffered), the list of variants, the min
-- buyout row and the sold per day row, which only hide within it too, that row's three
-- confidence switches (low, medium, high; all on where TooltipSoldTiersOffered is false),
-- whether it draws the estimate's range, which is off until asked for, the auction count
-- with the sell advice (TooltipSellOffered), and the row for what the auction house showed
-- the player (TooltipSeenOffered).
-- All false for every way the preference
-- cannot be read: Bridge:ProfileTable contains AceDB's raising section read and the
-- index, and the containment at the call covers the cell dereferences. An unset stack,
-- market, trend, buyout, confidence, sell or seen cell is on, an unset sold cell follows the
-- trend cell, which once switched both rows, and an unset variants cell is off, as the
-- Settings page reads them. A file-local function, so the containment allocates nothing on
-- Retail's re-dispatch path.
local function tooltipSwitches(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    if not preference or not preference.enabled then return false, false, false, false end
    local version = gameVersion(addon)
    local plain = version == "retail" or version == "forever"
    local untiered = version ~= "forever"
    local trend = preference.trend ~= false
    local sold = preference.sold
    if sold == nil then sold = trend end
    return true, preference.stack ~= false, preference.market ~= false,
        trend, preference.change, plain,
        preference.variants == true, not plain or preference.buyout ~= false,
        sold == true, untiered or preference.soldLow ~= false,
        untiered or preference.soldMedium ~= false, untiered or preference.soldHigh ~= false,
        preference.soldRange == true, preference.sell ~= false, preference.seen ~= false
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

--- Whether the block may draw as far as the player's key goes: always where none is chosen,
--- else while that key is held. A reader the client lacks, one that raises, a secret answer
--- and a preference that cannot be read all keep it shut.
function BBB:TooltipKeyHeld()
    local ok, key = pcall(chosenKey, self)
    if not ok then return false end
    if key == nil then return true end
    local read = rawget(_G, KEY_READERS[key])
    if type(read) ~= "function" then return false end
    local okDown, down = pcall(read)
    return okDown and plainValue(down) and true or false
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

-- The (bag, slot) the modern tooltip was filled from, or nil.
local function modernSlot(tooltip)
    local info = answerOf(methodOf(tooltip, "GetProcessingTooltipInfo"), tooltip)
    if info == nil then info = answerOf(methodOf(tooltip, "GetPrimaryTooltipInfo"), tooltip) end
    if type(info) ~= "table" then return nil end
    local okName, getter = pcall(fieldOf, info, "getterName")
    if not okName or readableString(getter) ~= "GetBagItem" then return nil end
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

-- How many of `itemId` the tooltip shows, when a stack of two or more read off its own
-- slot; nil otherwise.
local function shownStack(tooltip, itemId, slotOf)
    if not slotOf or tooltip == rawget(_G, "ItemRefTooltip") then return nil end
    local okSlot, rawBag, rawSlot = pcall(slotOf, tooltip)
    if not okSlot then return nil end
    -- Containers.lua's slotItem, the read Bags.lua's total uses.
    local containers = BBB.Containers
    if type(containers) ~= "table" then return nil end
    local read = containers.slotItem
    if type(read) ~= "function" then return nil end
    local bag = readableInteger(rawBag, tonumber(containers.MIN_CONTAINER_INDEX) or -1,
        tonumber(containers.MAX_CONTAINER_INDEX) or 32)
    local slot = readableInteger(rawSlot, 1, MAX_SLOT_INDEX)
    if not (bag and slot) then return nil end
    local ok, slotItemId, count = pcall(read, bag, slot)
    if not ok or readableInteger(slotItemId, 1, 2 ^ 31) ~= itemId then return nil end
    count = readableInteger(count, 2, MAX_TOOLTIP_STACK)
    return count
end

-- The row under the leading figure: that per-unit figure times the stack, refused unless
-- the product is an exact integer.
local function addStackLine(tooltip, unit, count)
    if not count or type(unit) ~= "number" or unit ~= unit or unit < 0 then return end
    local total = unit * count
    if total >= 2 ^ 53 then return end
    local text = BBB:FormatMoneyIcons(total)
    if not text then return end
    -- Nested one step under the figure it multiplies.
    addFigureRow(tooltip, layout.nested,
        BBB.FormatLabel("TOOLTIP_STACK_TOTAL", "stack of %d", count), text)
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
-- (`lastSeenBuyout`); it is drawn muted under the promoted market value with the row's own
-- age, and the quote's `lastSeen` field is its one other reader, under the same rule. Fail
-- closed: a row carrying the column without the
-- verdict, without a confidence above zero, or with a figure under one copper draws
-- nothing extra, and an age that cannot be stated drops the line.
local LAST_SEEN_AGE = { units = 2 }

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
    local age = BBB.AgeAgoText(now - itemObservedAt, LAST_SEEN_AGE)
    local money = BBB:FormatMoneyIcons(seen)
    if type(age) ~= "string" or not money then return end
    noteStillAgeChange(itemObservedAt)
    local join = BBB.JoinSeparator()
    addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_LAST_SEEN", "last seen %s", money) .. join
        .. age .. join .. label("TOOLTIP_NOT_IN_NEWEST_SCAN", "not in the newest scan"))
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

-- Both rows off the delivered row, each independent and each under its own switch
-- (`showSold`, with the three confidence switches and `range`, the estimate's range beside
-- it, and `showChange`); nothing on a client without the feature.
local function trendRows(fields, row, span, showSold, showChange, low, medium, high, range)
    if type(fields) ~= "table" or type(row) ~= "table" then return nil end
    local point, lowEnd, highEnd, trend1d, trend3d, trend7d
    if showSold and soldTierShown(cellOf(fields, row, "soldPerDayTier"), low, medium, high) then
        point, lowEnd, highEnd = cellOf(fields, row, "soldPerDay"),
            cellOf(fields, row, "soldPerDayLow"), cellOf(fields, row, "soldPerDayHigh")
    end
    if showChange then
        trend1d, trend3d, trend7d = cellOf(fields, row, "trend1d"),
            cellOf(fields, row, "trend3d"), cellOf(fields, row, "trend7d")
    end
    return BBB:SalesTrendRows(point, lowEnd, highEnd, trend1d, trend3d, trend7d, span or "3d",
        not range)
end

-- `lead`: no figure row drew above them, so the first carries the brand and the leading
-- row's palette, as a leading figure does.
local function addTrendRow(tooltip, lead, text, figure)
    if lead then
        tooltip:AddDoubleLine("BootyBayBroker" .. BBB.JoinSeparator() .. text, figure, 1, 0.82,
            0, 1, 1, 1)
    else
        addFigureRow(tooltip, layout.block, text, figure)
    end
end

local function addTrendRows(tooltip, soldLabel, sold, changeLabel, change, lead)
    if sold then
        addTrendRow(tooltip, lead, soldLabel, sold)
        lead = false
    end
    if change then addTrendRow(tooltip, lead, changeLabel, change) end
end

-- ── Every held variant (WoW Forever) ────────────────────────────────────────
--
-- Under the shipped rows of a weapon or armor piece: each variant the delivery holds a
-- figure for (BBB:PriceVariantIds), one row a variant (its suffix, then its min buyout,
-- else its market value), the hovered one first and marked, the rest cheapest first.
-- Every figure is read through the quote, so the list shows nothing the quote would not;
-- it is drawn text, and nothing reads it back. A hover folds a long list; the pinned
-- window and a held Shift show it whole.
BBB.TOOLTIP_VARIANT_ROWS = BBB.TOOLTIP_VARIANT_ROWS or 10
BBB.TOOLTIP_VARIANT_MIN_HIDDEN = BBB.TOOLTIP_VARIANT_MIN_HIDDEN or 3

-- The hovers whose last draw listed variants a held Shift shows whole and a released one
-- folds: drawn again as Shift goes down and up.
local shiftShaped = {}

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

-- `leadStamp` is the instant the leading row's delivered age states, where it states one.
-- A figure the player's row switches hide is no figure here either: a variant left with
-- none is not listed, nor the hovered one with none where the leading row (`saidNoPrice`)
-- already said so.
local function addVariantRows(tooltip, itemId, priceVariant, leadStamp, showBuyout, showMarket,
    saidNoPrice)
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
                hoveredAt = i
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
    local shift = rawget(_G, "IsShiftKeyDown")
    local whole = tooltip == rawget(_G, "ItemRefTooltip")
    local foldable = rows - BBB.TOOLTIP_VARIANT_ROWS >= BBB.TOOLTIP_VARIANT_MIN_HIDDEN
    if not whole and foldable then shiftShaped[tooltip] = true end
    if not whole and type(shift) == "function" then
        local okShift, down = pcall(shift)
        whole = okShift and plainValue(down) and true or false
    end
    if not whole and foldable then
        shown = BBB.TOOLTIP_VARIANT_ROWS
    end
    -- The shown rows' ages, whether one row can date them all, and whether the leading
    -- row already dates that instant.
    local shared, same, stated = nil, true, leadStamp ~= nil
    for k = 1, shown do
        local at = k > lead and order[k - lead] or hoveredAt
        local quote = at and quotes[at]
        if quote then
            local stamp = quote.buyout and quote.asOf or quote.marketAsOf
            local age = itemAgeText(stamp, false, true)
            noteStillAgeChange(stamp)
            if shared == nil then shared = age elseif age ~= shared then same = false end
            if stamp ~= leadStamp or quote.fromScan or quote.fromPeer then stated = false end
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
            ageQuery.asOf, ageQuery.fromScan = quote.buyout and quote.asOf or quote.marketAsOf, false
            local age = BBB:PriceAgeText(ageQuery, nil, true, true)
            if type(age) == "string" then text = text .. BBB.JoinSeparator() .. age end
        end
        local r, g, b = labelR, labelG, labelB
        if k <= lead then r, g, b = 1, 0.82, 0 end
        if quote then
            tooltip:AddDoubleLine(layout.block .. text,
                BBB:FormatMoneyIcons(quote.buyout or quote.market), r, g, b, 1, 1, 1)
        else
            local mr, mg, mb = layout.ageColor()
            tooltip:AddDoubleLine(layout.block .. text, "—", r, g, b, mr, mg, mb)
        end
    end
    if same and not stated and type(shared) == "string" then addAgeRow(tooltip, shared) end
    if shown < rows then
        addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_VARIANTS_FOLDED",
            "%d of %d variants · hold Shift for all", shown, rows))
    end
end

-- A WoW Forever link naming a variant the read holds no figure of its own for: the leading
-- row says only that, since a delivered row can count a variant it gives no figure, and a
-- newer scan or a guildmate's price can lead the item's figure. The item's figures follow
-- as secondary rows labelled any variant's. Where the delivery names the min buyout the
-- variant was last seen at (BBB:PriceVariantLastSeen, display only), the row's right side
-- says that, and the row beneath says when, under it: muted as "no price" is, since it is
-- not a live figure, and never a word on whether the variant is listed now. The age on a
-- row of its own and in one unit keeps the row inside the width the translations allow.
local LEAD_SEEN_AGE = { units = 1 }

local function addUnpricedLead(tooltip, seenCopper, seenAt)
    local r, g, b = layout.ageColor()
    local now = BBB:ServerNow()
    local money, age
    if type(seenCopper) == "number" and type(seenAt) == "number" and type(now) == "number"
        and seenAt <= now then
        money = BBB:FormatMoneyIcons(seenCopper)
        age = BBB.AgeAgoText(now - seenAt, LEAD_SEEN_AGE)
    end
    local brand = label("TOOLTIP_VARIANT_UNPRICED_LABEL", "BootyBayBroker · this variant")
    if not money or type(age) ~= "string" then
        tooltip:AddDoubleLine(brand, label("TOOLTIP_VARIANT_UNPRICED", "no price"),
            1, 0.82, 0, r, g, b)
        return true
    end
    noteStillAgeChange(seenAt)
    tooltip:AddDoubleLine(brand, BBB.FormatLabel("TOOLTIP_LAST_SEEN", "last seen %s", money),
        1, 0.82, 0, r, g, b)
    -- The age, right under the figure it dates.
    tooltip:AddDoubleLine(" ", age, r, g, b, r, g, b)
end

-- ── What the auction house showed the player (Retail and WoW Forever) ───────
--
-- The listing the player last looked at for the hovered item this session (AHSeen.lua,
-- memory only), past any bait: a muted row of its own where it is newer than the figure
-- the block leads with and says something else, and the leading row where nothing else
-- prices the item. A page-by-page scan's figure (BrowseWalk.lua) takes that row instead
-- where it is the newer, never alone and never more than the bait step under the figure it
-- sits beside. Display only: no figure, total, word or count of the block reads either, and
-- both hide with the min buyout, being one.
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
local function houseReading(read, itemId, variant, leadAt, leadCopper)
    if type(read) ~= "function" then return nil end
    local ok, unit, at = pcall(read, BBB, itemId, variant)
    if not ok or type(unit) ~= "number" or type(at) ~= "number" then return nil end
    if (leadAt ~= nil and at <= leadAt) or unit == leadCopper then return nil end
    return unit, at
end

-- How long ago the house answered, in one unit, or nil where it cannot be stated.
local function houseAge(at)
    local now = BBB:ServerNow()
    if type(now) ~= "number" or at > now then return nil end
    return BBB.AgeAgoText(now - at, LEAD_SEEN_AGE)
end

-- A page figure more than the bait step under the figure it would sit beside is what a bait
-- looks like, and a browse row has no depth to tell one by.
local function pageFarUnder(unit, figure)
    if type(BBB.BaitPercent) ~= "function" then return false end
    local ok, percent = pcall(BBB.BaitPercent, BBB)
    if not ok or type(percent) ~= "number" then return false end
    return unit * 100 < figure * (100 - percent)
end

local function addHouseRow(tooltip, unit, at, page)
    local age = houseAge(at)
    local money = type(age) == "string" and BBB:FormatMoneyIcons(unit) or nil
    if type(money) ~= "string" then return end
    noteStillAgeChange(at)
    local text = page and BBB.FormatLabel("TOOLTIP_PAGE_SCAN", "your page scan · %s", age)
        or BBB.FormatLabel("TOOLTIP_SEEN", "seen at the auction house · %s", age)
    addFigureRow(tooltip, layout.block, text, money)
end

-- Where the block draws no figure: the reading leads, branded, its age under it. Answers
-- true where it drew, so a hooked row does not take the brand as well.
local function addHouseLead(tooltip, itemId, variant)
    local unit, at = houseReading(BBB.AHSeenPrice, itemId, variant, nil, nil)
    local age = unit and houseAge(at)
    local money = type(age) == "string" and BBB:FormatMoneyIcons(unit) or nil
    if type(money) ~= "string" then return nil end
    noteStillAgeChange(at)
    tooltip:AddDoubleLine(label("TOOLTIP_SEEN_ONLY_LABEL",
        "BootyBayBroker · seen at the auction house"), money, 1, 0.82, 0, 1, 1, 1)
    addAgeRow(tooltip, age)
    if type(tooltip.Show) == "function" then tooltip:Show() end
    armRefWords(tooltip, itemId, variant)
    return true
end

-- ── The auction count and the sell advice (Retail and WoW Forever) ──────────
--
-- One switch for both. The delivered row's auction count (listings, not units) stands on
-- the right of the age row that dates that row, so it adds no row, and only where the row
-- is the hovered item's own. Over a stack in the carried bags one line, over the age row
-- that ends the block, says whether to auction it or vendor it (BagHighlight.lua
-- StackSellAdvice), asked only once a figure row drew; nothing where neither holds.
function BBB:TooltipSellOffered()
    return retailOrForever(self) and type(self.StackSellAdvice) == "function"
end

--- Whether the sell word and the auction count draw: the client offers them, the kill
--- switch leaves prices on, and the player's price line and sell switch are on.
function BBB:TooltipSellShown()
    if not (BBB.IN_GAME_PRICE_DELIVERY_ENABLED and self:TooltipSellOffered()) then return false end
    local ok, on = pcall(function() return (select(14, tooltipSwitches(self))) end)
    return ok and on == true
end

-- The row's auction count in words, or nil where it holds none.
local function auctionsText(fields, row)
    if type(fields) ~= "table" or type(row) ~= "table" then return nil end
    local n = cellOf(fields, row, "numAuctions")
    if type(n) ~= "number" or n ~= n or n < 1 or n >= 2 ^ 31 or n ~= math.floor(n) then
        return nil
    end
    if n == 1 then return label("TOOLTIP_AUCTIONS_ONE", "1 auction") end
    return BBB.FormatLabel("TOOLTIP_AUCTIONS", "%s auctions", groupedWhole(n))
end

-- "auction", "vendor", "keep" or nil for the bag slot the tooltip was filled from; nil off one.
local function sellAdvice(tooltip, itemId, slotOf)
    if not slotOf or tooltip == rawget(_G, "ItemRefTooltip") then return nil end
    local containers = BBB.Containers
    local okSlot, rawBag, rawSlot = pcall(slotOf, tooltip)
    if not okSlot or type(containers) ~= "table" then return nil end
    local bag = readableInteger(rawBag, tonumber(containers.MIN_CONTAINER_INDEX) or -1,
        tonumber(containers.MAX_CONTAINER_INDEX) or 32)
    local slot = readableInteger(rawSlot, 1, MAX_SLOT_INDEX)
    if not (bag and slot) then return nil end
    local ok, word = pcall(BBB.StackSellAdvice, BBB, itemId, bag, slot)
    if ok and (word == "auction" or word == "vendor" or word == "keep") then return word end
    return nil
end

-- What the held leveling routes need of the item, in the sell word's place, or nil
-- (Leveling.lua, WoW Forever).
local function keepText(itemId)
    if type(BBB.LevelingKeepCount) ~= "function" then return nil end
    local ok, count, name = pcall(BBB.LevelingKeepCount, BBB, itemId)
    if not ok or type(count) ~= "number" or count < 1 then return nil end
    if type(name) == "string" and name ~= "" then
        return BBB.FormatLabel("TOOLTIP_KEEP_ROUTE", "%s route needs %s", name, groupedWhole(count))
    end
    return BBB.FormatLabel("TOOLTIP_KEEP_ROUTES", "Leveling routes need %s", groupedWhole(count))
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
local function heldLine(tooltip, slotOf)
    if not slotOf or tooltip == rawget(_G, "ItemRefTooltip") then return nil end
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.playerHeld) ~= "function" then
        return nil
    end
    local okSlot, rawBag, rawSlot = pcall(slotOf, tooltip)
    if not okSlot then return nil end
    local bag = readableInteger(rawBag, tonumber(containers.MIN_CONTAINER_INDEX) or -1,
        tonumber(containers.MAX_CONTAINER_INDEX) or 32)
    local slot = readableInteger(rawSlot, 1, MAX_SLOT_INDEX)
    if not (bag and slot) or containers.playerHeld(bag, slot) ~= true then return nil end
    return BBB.ItemLockMark(label("TOOLTIP_ITEM_LOCK", "Locked"))
end

local function addSellLine(tooltip, word, itemId)
    local text
    if word == "keep" then
        text = keepText(itemId)
        if text == nil then return end
    else
        text = word == "auction" and label("TOOLTIP_SELL_AUCTION", "Auction it")
            or label("TOOLTIP_SELL_VENDOR", "Vendor it")
    end
    local r, g, b = layout.wordColor()
    tooltip:AddLine(layout.block .. text, r, g, b)
end

-- The item each tooltip's last draw put the auction count of on an age row.
local countShown = {}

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

local function addPriceLine(tooltip, itemId, slotOf)
    if not itemId then return end
    -- A modern tooltip can be refilled with another item with no clear dispatch: stop any
    -- prior ticker, retraction and refill before deciding this fill's row.
    stopItemAge(tooltip)
    stopRefRetraction(tooltip)
    stopRefWords(tooltip)
    wordsChangeAt = nil
    countDrawn = false
    countShown[tooltip] = nil
    shiftShaped[tooltip] = nil
    -- The item lock's line is no price: it stands above the price rows and before every
    -- gate on them.
    local held = heldLine(tooltip, slotOf)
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
    local readable, enabled, showStack, showMarket, showTrend, span, plain, showVariants,
        showBuyout, showSold, soldLow, soldMedium, soldHigh, soldRange, showSell, showSeen =
        pcall(tooltipSwitches, BBB)
    if not (readable and enabled) then return end
    -- The player's key, where one is chosen: the block waits for it.
    if not BBB:TooltipKeyHeld() then return end
    -- The house's reading is a min buyout, so it hides with that row.
    showSeen = showSeen and showBuyout
    -- The hovered link, and the WoW Forever price variant it names for this item.
    local link = shownLink(tooltip)
    local priceVariant = priceVariantOf(link, itemId)
    -- ONE bucket resolution for the whole draw: per figure, a window closing between them
    -- drew the buyout row and dropped the market row, and Retail re-dispatches about ten
    -- times a second.
    local row, fields, expiresAt, downloadTime, observedAt,
        buyout, fromScan, scanAt, scanEndsAt, deliveredOpen, scanOpen,
        itemObservedAt, deliveredContinuous, scanContinuous,
        fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom, _, _, variantExact =
        BBB:GetPriceRow(itemId, priceVariant)
    -- The stamps come back whenever a source is OPEN, item or not, which separates "nothing
    -- open" from "nothing priced for this item" for the once-per-session cue.
    if not (deliveredOpen or scanOpen or peerOpen) then
        -- A hover the sighting still leads has a figure to show: the line that the prices
        -- ended is left for the first hover with nothing on it.
        if showSeen and addHouseLead(tooltip, itemId, priceVariant) then return true end
        noteWindowClosed()
        return
    end
    -- MARKET VALUE IS DELIVERED-ONLY (one sweep cannot honestly produce an aggregate), read
    -- off the delivered row by name with the last occurrence winning, as the bucket's column
    -- map does. The min buyout arrives already arbitrated and validated by Bridge.
    local marketCol = row and fields and columnOf(fields, "marketValue")
    -- Each cell through the shared validator; then a zero is no more a price than an absent
    -- cell, on either figure (Bridge's marketCopper and ItemPriceQuote hold the same rule,
    -- so the bag line agrees).
    local minBuyout = type(buyout) == "number" and buyout >= 1 and BBB:FormatMoneyIcons(buyout)
    local marketValue = marketCol and BBB:FormatMoneyIcons(row[marketCol])
    local marketCell = marketValue and tonumber(row[marketCol])
    if marketValue and not (marketCell and marketCell >= 1) then marketValue = nil end
    if not (minBuyout or marketValue) then
        return showSeen and addHouseLead(tooltip, itemId, priceVariant) or nil
    end
    -- A hidden min buyout takes the sweep's and the guildmate's halves with it: every row
    -- left is the delivery's, so the block has that one provenance and its close.
    if not showBuyout then
        minBuyout = nil
        fromScan, scanContinuous, scanEndsAt, fromPeer, peerEndsAt = false, false, nil, false, nil
    end
    -- Where both rows are plain switches the market row is the player's to show or hide
    -- wherever it would draw; elsewhere a market value with no buyout above it is the only
    -- figure and stays.
    if marketValue and not showMarket and (plain or minBuyout) then marketValue = nil end
    -- A WoW Forever variant (PriceVariantOf answers on that client alone) the read holds no
    -- figure of its own for: the figures are the item's, any variant's, and its stack total,
    -- sales, trend and last sighting would read as this variant's, so they are not drawn.
    local unpriced = priceVariant ~= nil and not variantExact
    -- The delivered row's sales and trend figures, drawn after the market row.
    local soldLabel, sold, changeLabel, change
    if (showTrend or showSold) and row and not unpriced then
        soldLabel, sold, changeLabel, change = trendRows(fields, row, span, showSold,
            showTrend, soldLow, soldMedium, soldHigh, soldRange)
    end
    if not (minBuyout or marketValue or sold or change) then
        return showSeen and addHouseLead(tooltip, itemId, priceVariant) or nil
    end
    -- Any other variant link priced at its base item (Retail's bonus ids, a Classic random
    -- suffix, a WoW Forever green's link the variant reader cannot read) says so in its
    -- leading row; an exact variant figure is that variant's, under the plain labels.
    local variant = unpriced or (not variantExact and namesVariantOf(link, itemId))
    -- The stack on show, or nil (see shownStack) — asked only now that a row draws, and
    -- only where the player shows the stack row.
    local stack = showStack and not unpriced and shownStack(tooltip, itemId, slotOf) or nil
    -- The count and the advice speak only of the hovered item's own figures.
    showSell = showSell and not variant and BBB:TooltipSellOffered()
    local count = showSell and auctionsText(fields, row) or nil
    -- Two provenances (the sweep leads, delivered rows under it): each age sits under the
    -- figures it dates, with only the sell word between the delivered rows and theirs.
    -- With one provenance the age row comes last for the block.
    local twoSources = (fromScan or fromPeer) and minBuyout and (marketValue or sold or change)
    local itemAge, saidNoPrice
    local lastCopper, lastAt
    if unpriced then
        -- A last-seen figure is a buyout, so it hides with that row.
        if showBuyout then lastCopper, lastAt = BBB:PriceVariantLastSeen(itemId, priceVariant) end
        saidNoPrice = addUnpricedLead(tooltip, lastCopper, lastAt)
    end
    if minBuyout and unpriced then
        addFigureRow(tooltip, layout.block,
            label("TOOLTIP_ANY_VARIANT_MIN_BUYOUT", "min buyout each, any variant"), minBuyout)
    elseif minBuyout then
        -- The branded row: the metric this figure is, per unit.
        local primary = variant
            and label("TOOLTIP_LABEL_ANY_VARIANT",
                "BootyBayBroker · min buyout each, any variant")
            or label("TOOLTIP_LABEL", "BootyBayBroker · min buyout each")
        tooltip:AddDoubleLine(primary, minBuyout, 1, 0.82, 0, 1, 1, 1)
        -- The same figure for the whole stack, directly under it.
        addStackLine(tooltip, buyout, stack)
    end
    if minBuyout then
        if twoSources then
            windowSeen = true
            itemAge = addMetadataLine(tooltip, itemId, expiresAt, downloadTime, observedAt,
                fromScan, scanAt, scanEndsAt, itemObservedAt, deliveredContinuous,
                scanContinuous, fromPeer, peerAt, peerFrom, peerEndsAt, priceVariant)
        end
        if marketValue then
            -- Muted secondary row, indented here rather than in the locale value; per unit.
            local secondary = variant
                and label("TOOLTIP_MARKET_LABEL_ANY_VARIANT", "market value each, any variant")
                or label("TOOLTIP_MARKET_LABEL", "market value each")
            addFigureRow(tooltip, layout.block, secondary, marketValue)
        end
    elseif marketValue and unpriced then
        addFigureRow(tooltip, layout.block,
            label("TOOLTIP_MARKET_LABEL_ANY_VARIANT", "market value each, any variant"), marketValue)
    elseif marketValue then
        -- PROMOTED, not orphaned: without a min buyout row the market row is drawn as the
        -- leading row, with its label and palette.
        local only = variant
            and label("TOOLTIP_MARKET_ONLY_LABEL_ANY_VARIANT",
                "BootyBayBroker · market value each, any variant")
            or label("TOOLTIP_MARKET_ONLY_LABEL", "BootyBayBroker · market value each")
        tooltip:AddDoubleLine(only, marketValue, 1, 0.82, 0, 1, 1, 1)
        -- Promoted, the market value is the figure the stack row multiplies.
        if stack then
            local _, marketCopper = BBB:FormatMoney(row[marketCol])
            addStackLine(tooltip, marketCopper, stack)
        end
        -- Only here: a buyout that leads (the player's or a guildmate's newer scan) is
        -- itself the listing the line would deny. It is a buyout, so it hides with that row.
        if showBuyout then addLastSeenLine(tooltip, fields, row, itemObservedAt) end
    end
    addTrendRows(tooltip, soldLabel, sold, changeLabel, change, not (minBuyout or marketValue))
    -- The house's readings, measured against the figure that leads: an unpriced variant's
    -- last sighting, else the min buyout by its instant and value, else the delivered rows
    -- by their instant alone. At most one draws, the newer.
    if showSeen then
        local leadAt, leadCopper
        if unpriced then
            leadAt, leadCopper = statedStamp(lastAt), lastCopper
        elseif minBuyout and fromPeer then
            leadAt, leadCopper = statedStamp(peerAt), buyout
        elseif minBuyout and fromScan then
            leadAt, leadCopper = statedStamp(scanAt), buyout
        elseif deliveredContinuous then
            leadAt, leadCopper = statedStamp(itemObservedAt), minBuyout and buyout or nil
        else
            leadAt = statedStamp(observedAt) or statedStamp(downloadTime)
            leadCopper = minBuyout and buyout or nil
        end
        local unit, at = houseReading(BBB.AHSeenPrice, itemId, priceVariant, leadAt, leadCopper)
        -- A page figure stands only beside a judged figure of the hovered item's own.
        local figure = not unpriced and (minBuyout and buyout or marketValue and marketCell)
        local pageUnit, pageAt
        if type(figure) == "number" then
            pageUnit, pageAt = houseReading(BBB.PageScanPrice, itemId, priceVariant, leadAt,
                leadCopper)
            if pageUnit and pageFarUnder(pageUnit, figure) then pageUnit = nil end
        end
        if pageUnit and not (unit and at >= pageAt) then
            addHouseRow(tooltip, pageUnit, pageAt, true)
        elseif unit then
            addHouseRow(tooltip, unit, at)
        end
    end
    -- A row really drew, so this player has a window to be told about the end of.
    windowSeen = true
    -- The word closes the figures: over the age row that ends the block, so the block
    -- still ends on its date and the word never trails it.
    if showSell then
        local word = sellAdvice(tooltip, itemId, slotOf)
        if word then addSellLine(tooltip, word, itemId) end
    end
    if not twoSources then
        -- The block's one age row dates the delivered row only where that row leads.
        itemAge = addMetadataLine(tooltip, itemId, expiresAt, downloadTime, observedAt,
            fromScan, scanAt, scanEndsAt, itemObservedAt, deliveredContinuous, scanContinuous,
            fromPeer, peerAt, peerFrom, peerEndsAt, priceVariant,
            not (fromScan or fromPeer) and count or nil)
    end
    -- The delivered rows' own age, under them.
    if twoSources then
        local dates = not marketValue and "trend" or (sold or change) and "both" or "market"
        addMarketAgeLine(tooltip, observedAt, downloadTime, itemObservedAt, deliveredContinuous,
            dates, count)
    end
    if countDrawn and priceVariant == nil then countShown[tooltip] = itemId end
    -- The list's rows are the figures the two switches show, so it hangs only under one.
    if showVariants and (minBuyout or marketValue) then
        local leadStamp = deliveredContinuous and not fromScan and not fromPeer and itemObservedAt
            or nil
        addVariantRows(tooltip, itemId, priceVariant, leadStamp, showBuyout, showMarket,
            saidNoPrice)
    end
    -- Re-run the frame's layout: on Classic the vendor price is a MoneyFrame anchored to
    -- the LAST line when it was attached, so appended rows could overlap it. Show() is
    -- idempotent and does not re-fire OnTooltipSetItem; a no-op on Retail.
    if type(tooltip.Show) == "function" then tooltip:Show() end
    if itemAge then armItemAge(itemAge) end
    armRefRetraction(tooltip, itemId, priceVariant)
    armRefWords(tooltip, itemId, priceVariant)
    return true
end

-- ── Rows other files hang under the block (Retail and WoW Forever) ──────────
--
-- A file adds rows of its own under GameTooltip's price block through
-- BBB:RegisterTooltipRows, never a post-call of its own: the block's gates (the kill
-- switch, the Prices switch, a bare owner, a readable item) are asked once here. Each hook
-- writes through one writer in the block's shape, into a buffer that draws only when the
-- hook returns and every figure it wrote has an age row after it; a hook that faults costs
-- its own rows and no one else's. The one exception, WaylaidTooltip.lua, reads the tooltip
-- data's own lines and draws on the pinned window too, so it keeps a post-call and arms that
-- window's retraction through BBB:ArmPinnedRetraction.
local MAX_ROW_HOOKS = 4
local rowHooks = {}
local hookRows = { n = 0, kinds = {}, texts = {}, money = {}, open = false }
local hookWriter = {}

local function bufferRow(kind, text, money)
    local n = hookRows.n + 1
    hookRows.n = n
    hookRows.kinds[n], hookRows.texts[n], hookRows.money[n] = kind, text, money
    return true
end

local function writable(text)
    return hookRows.open and type(text) == "string" and text ~= ""
end

--- The writer's three rows, each answering whether it took the row: `figure(text,
--- copper)`, a label and a whole, non-negative copper figure in the block's coins;
--- `note(text)`, a label with no figure; `age(text)`, the age row that dates the figures
--- above it, taken only under a row of the same hook's.
function hookWriter.figure(text, copper)
    if not writable(text) then return false end
    copper = wholeNumber(copper)
    local money = copper and BBB:FormatMoneyIcons(copper)
    if type(money) ~= "string" then return false end
    return bufferRow("figure", text, money)
end

function hookWriter.note(text)
    if not writable(text) then return false end
    return bufferRow("note", text)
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
        if kind == "figure" then undated = true elseif kind == "age" then undated = false end
    end
    return not undated
end

-- The buffer onto the tooltip; `lead`: nothing drew above, so the first row carries the
-- brand and the leading row's gold. Answers `lead` for the next hook.
local function flushHookRows(tooltip, lead)
    for i = 1, hookRows.n do
        local kind, text = hookRows.kinds[i], hookRows.texts[i]
        if kind == "age" then
            addAgeRow(tooltip, text)
        elseif lead and kind == "figure" then
            tooltip:AddDoubleLine("BootyBayBroker" .. BBB.JoinSeparator() .. text,
                hookRows.money[i], 1, 0.82, 0, 1, 1, 1)
        elseif lead then
            tooltip:AddLine("BootyBayBroker" .. BBB.JoinSeparator() .. text, 1, 0.82, 0)
        elseif kind == "figure" then
            addFigureRow(tooltip, layout.block, text, hookRows.money[i])
        else
            local r, g, b = layout.labelColor()
            tooltip:AddLine(layout.block .. text, r, g, b)
        end
        lead = false
    end
    return lead
end

local function runRowHook(hook, tooltip, itemId)
    hookRows.n, hookRows.open = 0, true
    local ok = pcall(hook, tooltip, itemId, hookWriter)
    hookRows.open = false
    return ok and hookRowsDated()
end

--- Hang `fn(tooltip, itemId, write)` under the price block of every GameTooltip item fill
--- on a client with the modern tooltip (Retail and WoW Forever). True once taken (a second
--- registration of the same function changes nothing), false for anything but a function
--- and past four hooks. A hook that adds rows a bare owner must not carry asks
--- TooltipOwnerIsBare itself too.
function BBB:RegisterTooltipRows(fn)
    if type(fn) ~= "function" then return false end
    for i = 1, #rowHooks do
        if rowHooks[i] == fn then return true end
    end
    if #rowHooks >= MAX_ROW_HOOKS then return false end
    rowHooks[#rowHooks + 1] = fn
    return true
end

local function addHookedRows(tooltip, itemId, drew)
    -- A fill a hook set off itself runs no hook: the buffer is the outer hook's.
    if hookRows.open or #rowHooks == 0 or not itemId then return end
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    if tooltip ~= GameTooltip or bareOwner(tooltip) then return end
    local readable, enabled = pcall(tooltipSwitches, BBB)
    if not (readable and enabled) or not BBB:TooltipKeyHeld() then return end
    local lead, wrote = not drew, false
    for i = 1, #rowHooks do
        if runRowHook(rowHooks[i], tooltip, itemId) and hookRows.n > 0 then
            lead = flushHookRows(tooltip, lead)
            wrote = true
        end
    end
    hookRows.n = 0
    if wrote and type(tooltip.Show) == "function" then tooltip:Show() end
end

-- ── The player's own max price (Retail and WoW Forever) ─────────────────────
--
-- An item on one of the player's Shopping lists carries one row: the max price of the first
-- line holding it in the lists' own order (a line of gear only for its own version, a line
-- naming none only for a link naming none), or "Any price" where that line has none. The
-- player's own figure, not market data, so it names no source or age; it draws under the
-- Prices switch whatever the price windows say, never on a bare owner. The lines are read
-- through ShoppingLists.lua's accessor, once a write.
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

-- Answers whether the row drew. `drew`: the price block drew above, so this row ranks under
-- it; else it carries the brand. An item on no list returns before anything is built, since
-- Retail re-dispatches the post-call many times a second while a tooltip is up.
local function addListRow(tooltip, itemId, drew)
    if not itemId or tooltip ~= GameTooltip or not retailOrForever(BBB) then return false end
    local lines = listLines(itemId)
    if lines == nil or bareOwner(tooltip) then return false end
    local readable, enabled = pcall(tooltipSwitches, BBB)
    if not (readable and enabled) or not BBB:TooltipKeyHeld() then return false end
    local line = listLineFor(lines, itemId, priceVariantOf(shownLink(tooltip), itemId))
    if line == nil then return false end
    local cap = wholeNumber(line.capCopper)
    local figure = cap and BBB:FormatMoneyIcons(cap)
        or label("SHOP_WATCH_ANY_PRICE", "Any price")
    if type(figure) ~= "string" then return false end
    local text = label("TOOLTIP_SHOP_MAX", "your max price each")
    if drew then
        addFigureRow(tooltip, layout.block, text, figure)
    else
        tooltip:AddDoubleLine("BootyBayBroker" .. BBB.JoinSeparator() .. text, figure,
            1, 0.82, 0, 1, 1, 1)
    end
    if type(tooltip.Show) == "function" then tooltip:Show() end
    return true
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
    local drew = addPriceLine(tooltip, itemId, modernSlot)
    local listed = addListRow(tooltip, itemId, drew)
    addHookedRows(tooltip, itemId, drew or listed)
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
    addPriceLine(self, itemId, legacySlot)
end

local function onTooltipCleared(self)
    stopItemAge(self)
    stopRefRetraction(self)
    stopRefWords(self)
    countShown[self] = nil
    shiftShaped[self] = nil
    self.bbbPricedItem = nil
end

local function onTooltipHidden(self)
    stopItemAge(self)
    stopRefRetraction(self)
    stopRefWords(self)
    countShown[self] = nil
    shiftShaped[self] = nil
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
-- price. Shift does the same for a hover whose list of variants it shows whole. Never an item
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

local function refillPinnedForKey()
    local tooltip = rawget(_G, "ItemRefTooltip")
    local shown = methodOf(tooltip, "IsShown")
    if not shown then return end
    local okShown, isShown = pcall(shown, tooltip)
    if not (okShown and plainValue(isShown)) then return end
    local itemId = displayedItemId(tooltip)
    if itemId == nil or not holdsItsBuildAlone(tooltip, ownerOf(tooltip)) then return end
    local ok, quote = pcall(BBB.ItemPriceQuote, BBB, itemId, pinnedQuote,
        priceVariantOf(shownLink(tooltip), itemId))
    if ok and type(quote) == "table" and (quote.buyout or quote.market) then
        BBB:RefreshPinnedItemWindow()
    end
end

-- The key only hides, so with the kill switch or the Prices switch off it brings nothing.
local function onModifierChanged(_, _, key)
    key = plainValue(key)
    local which = type(key) == "string" and KEY_EVENTS[key] or nil
    if which == nil or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    local readable, enabled = pcall(tooltipSwitches, BBB)
    if not (readable and enabled) then return end
    local ok, chosen = pcall(chosenKey, BBB)
    if not ok then chosen = nil end
    local tooltip = rawget(_G, "GameTooltip")
    if which == chosen or (which == "shift" and shiftShaped[tooltip]) then
        refillHover(tooltip)
    end
    if which == chosen then refillPinnedForKey() end
end

local function listenForKeys()
    local create = rawget(_G, "CreateFrame")
    if type(create) ~= "function" then return end
    local ok, frame = pcall(create, "Frame")
    local setScript, register = methodOf(frame, "SetScript"), methodOf(frame, "RegisterEvent")
    if not ok or not (setScript and register) then return end
    pcall(setScript, frame, "OnEvent", function(...) pcall(onModifierChanged, ...) end)
    pcall(register, frame, "MODIFIER_STATE_CHANGED")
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
        listenForKeys()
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
