-- Tooltip.lua — version-agnostic price line on item tooltips.
-- Feature-detect the modern data API (Retail and WoW Forever, in practice:
-- TooltipUtil.lua is [AllowLoadGameType mainline], the family both modern-engine
-- products belong to, and Forever's GameTooltipTemplate carries GameTooltipDataMixin;
-- no Classic frame carries TooltipDataHandlerMixin, so a post-call registered there
-- would never dispatch); every Classic flavor takes the legacy OnTooltipSetItem hook,
-- which their GameTooltipTemplate still wires.
--
-- The PRICE LINE draws from TWO sources and only while the source it draws from is
-- still open: what the desktop DELIVERED for this realm, and — since the owner
-- directive of 2026-09-01 — what the player's OWN banked auction-house sweep
-- observed, which prices the realm immediately instead of after the round trip that
-- ends in a /reload. `BBB.IN_GAME_PRICE_DELIVERY_ENABLED` (Constants.lua) is a kill
-- switch over both rather than a grant over either, and every accessor this file
-- reads goes through the relevant choke point — Bridge's expiry check for the
-- delivered bucket, Scanner's window check for the sweep. So a client whose windows
-- have both lapsed draws nothing here without this file knowing anything about
-- windows.
--
-- WHICH SOURCE a given item's min buyout comes from is decided in Bridge's shared
-- accessors and arrives here already settled, so this file and the bag total cannot
-- disagree about one item; the metadata row NAMES the source it drew from, which is
-- the only place that decision surfaces. The tooltip HOOK itself always runs, because it is also the main
-- source of the public item id→name index the desktop's price lookup reads
-- (`noteItemName` below) — that is collection, and collection is unaffected.

local ADDON_NAME, BBB = ...

-- Resolve locale labels at CALL time, not module-load time. Every TOC loads
-- Locales\enUS.lua AFTER Tooltip.lua, so a label captured at load would always be
-- the English fallback and a translated locale (deDE/frFR/…) would be silently
-- ignored. Tooltips fire infrequently, so the per-call table lookup is free.
--
-- FORWARDED to Constants.lua's resolver rather than spelled again. The three lines
-- this replaces tested `(L and L[key])` — truthiness, which admits a TABLE or a
-- number under the key, and the three price rows concatenate what comes back
-- (`label(...) .. ": " .. money`). A hand-edited or partially recovered locale file
-- leaving `L["TOOLTIP_LABEL"] = {}` therefore raised "attempt to concatenate a table
-- value" inside a tooltip hook, on every hover, under the client's default of hidden
-- Lua errors. BBB.LocaleLabel type-guards the table AND the value, and having one
-- copy of that rule is the point of publishing it from the first file in every TOC.
--
-- Feature-detected because this stays a total function: a profile that loads this
-- file without Constants.lua gets the fallback, which is what it would have got.
local function label(key, fallback)
    local resolve = BBB.LocaleLabel
    if not resolve then return fallback end
    return resolve(key, fallback)
end

-- THE BLOCK'S SHAPE: label and figure pairs under one branded row, and ages as notes.
--
-- Indents, which are layout and live here rather than in a locale value: a row that
-- belongs to the addon's block (the market value, an age) is indented one step, and
-- the stack row, which is the figure directly above it multiplied, one step further,
-- so it reads as that figure's and not as a third metric. Every age row takes the
-- block's one step, in the countdown forms and in the ticking Forever form alike (the
-- ticker rewrites its row through `ageRow` too, so a tick cannot lose the indent).
--
-- Colours, from the window's palette at call time (Constants.lua `BBB.PaletteRGB`,
-- with these numbers as the fallback): the branded label in the tooltip's own gold,
-- every figure white, a secondary label in the palette's secondary grey, and an age
-- in its metadata grey, the dimmest of the four, so a row with no figure reads as a
-- note on the rows above it. The words carry every fact; the colours only rank them.
local layout = { block = "  ", nested = "    " }

local function ink(token, r, g, b)
    if type(BBB.PaletteRGB) == "function" then return BBB.PaletteRGB("token", token, r, g, b) end
    return r, g, b
end

function layout.labelColor() return ink("text.mid", 0.73, 0.71, 0.66) end
function layout.ageColor() return ink("text.low", 0.58, 0.56, 0.52) end

-- An age row: the block's indent, the dimmest grey.
local function addAgeRow(tooltip, text)
    local r, g, b = layout.ageColor()
    tooltip:AddLine(layout.block .. text, r, g, b)
end

-- A secondary label and figure pair: grey label, white figure.
local function addFigureRow(tooltip, indent, text, money)
    local r, g, b = layout.labelColor()
    tooltip:AddDoubleLine(indent .. text, money, r, g, b, 1, 1, 1)
end

-- Money rendering lives in Bridge.lua as `BBB:FormatMoneyIcons` — validated by
-- FormatMoney, icons this addon builds itself (never `GetCoinTextureString`, whose
-- zero-dropping is the 2026-08-20 missing-copper bug), copper always rendered. This
-- file carried its own copy of that rule during parallel development; the hoist its
-- comment promised happened at integration, and the rule's full statement moved
-- with it.

-- How close the delivered window has to be to closing before the tooltip says so.
-- The ONE boundary this row has: at or above it the row states the figures' age, and
-- below it the countdown takes over and carries the age along.
--
-- THERE IS NO LOWER FLOOR ANY MORE. A `WINDOW_PHRASE_FLOOR = 60` used to suppress
-- the countdown in the last minute, on the argument that BBB:PriceWindowText rounds
-- UP and floors at "1m", so a passive row would stall on a minute that is not there
-- and then vanish. That argument stopped holding when the age became unconditional:
-- the row is drawn either way now, so the floor was not choosing between a row and
-- silence, it was choosing to replace "prices end in 1m" with "updated just now"
-- — dropping the one fact that matters at that instant, and replacing it with the
-- most reassuring sentence the row can print, at the least reassuring moment.
--
-- The rounding it worried about is the behaviour `/bbb status` deliberately wants
-- and defends in Bridge.lua's own words: "1m" for forty seconds beats "0m", which a
-- player reads as expired while their tooltips are still drawing. The same reading
-- is right here. So the countdown now runs to the wire, and the last minute of every
-- window says "prices end in 1m" until the rows stop.
local WINDOW_SOON_SECONDS = 30 * 60

-- How old a delivered STAMP is, in the shared phrasing `/bbb status` already uses,
-- or nil when it cannot be stated. Every stamp handed here is carried verbatim from
-- disk like any other cell, so it can be absent, a string, or dated ahead of the
-- clock reading it (a copied or clock-skewed file) — ScanAgeText answers "unknown"
-- for those, and "updated unknown" reads as a fault on a passive row rather than as
-- information. Feature-detected because the formatter lives in Core.lua: the calls
-- this file does NOT type-guard (ServerNow and the Bridge accessors) are covered by
-- TOC order instead — Constants loads first and Bridge precedes this file in every
-- TOC, an order test_toc pins — and Core.lua already fails loudly when a sibling
-- is missing. Guarding those too would defend a state the addon cannot reach; losing
-- the age costs the row half a sentence rather than costing the player the row.
--
-- STAMP-AGNOSTIC on purpose. Two different instants reach it — the observation and
-- the download (addMetadataLine says which it prefers and why) — and each is
-- validated by its own call rather than by a shared pre-check, because they arrive
-- independently: a chunk can carry a perfectly good `observedAt` beside a corrupt
-- `downloadTime`, and a guard that looked at one to decide about the other would
-- either refuse a stateable age or state an unstateable one.
--
-- NaN IS A NUMBER, and it is the one disk value that walks past all three tests
-- below: `nan <= 0` and `nan > now` are both false, because every comparison against
-- a NaN is. Without its own clause it reached the shared formatter and came back
-- "0d ago", and the caller's own arithmetic gate was no help either — every
-- comparison it could make against a NaN is false too, so the row DREW. A price
-- tooltip then asserted a freshness this addon was never sent, off a cell carried
-- verbatim from a merely corrupt file. Refused here rather than in the formatter
-- because this is the guard whose whole job is deciding the age is unstateable: an
-- "unknown" coming back from a total ScanAgeText is still a row that reads as a
-- fault.
--
-- IT ALSO NOTES WHEN THE AGE IT STATES WILL READ DIFFERENTLY (`noteWordsChange`), for
-- the one surface that is not rebuilt on every hover (see `armRefWords`). The ladder
-- that owns the words answers that (`ScanAgeChangesAt`, beside `ScanAgeText`), so
-- this file never restates where the rungs are. Noting every minute instead was
-- never late, but it rebuilt a window reading "20h ago" sixty times an hour, each
-- rebuild re-running every addon's item hook, to say the same thing.
local wordsChangeAt = nil  -- the earliest such instant the draw in progress noted

local function noteWordsChange(at)
    if type(at) ~= "number" or at ~= at then return end
    if wordsChangeAt == nil or at < wordsChangeAt then wordsChangeAt = at end
end

local function priceAge(stamp, now)
    if type(BBB.ScanAgeText) ~= "function" then return nil end
    if type(stamp) ~= "number" or stamp ~= stamp then return nil end
    if stamp <= 0 then return nil end
    -- Noted before the future-stamp refusal: a stamp ahead of the clock becomes
    -- stateable at its own instant (the ladder answers that instant), and a row that
    -- fell back to another stamp meanwhile reads differently from then on.
    if type(BBB.ScanAgeChangesAt) == "function" then noteWordsChange(BBB:ScanAgeChangesAt(stamp)) end
    if stamp > now then return nil end
    return BBB:ScanAgeText(stamp)
end

-- A continuous Forever row is attributed to one item's observation instant, not
-- to the newest item in its payload. Keep at most one bounded updater per tooltip;
-- it edits the metadata FontString in place and is discarded on a clear, hide, or
-- item replacement.
local activeItemAge = {}

local function stopItemAge(tooltip)
    local state = activeItemAge[tooltip]
    if state then state.active = false end
    activeItemAge[tooltip] = nil
end

-- THE PINNED ITEM WINDOW'S RETRACTION. A hover tooltip is rebuilt on every hover,
-- but ItemRefTooltip — the window a clicked item link opens — is filled once and
-- stays up, movable, until the player closes it. A finite-window price row drawn
-- there near the end of a three-hour Classic window or a Retail TTL stayed on screen
-- after the window closed: the "pixels outlive the read that authorized them"
-- failure Bags.lua's retraction exists to prevent, on a surface that had none. So a
-- priced fill of that window arms ONE callback at the surface's own close
-- (`PriceSurfaceExpiresAt`, the deadline the bag line retracts at); an open-ended
-- surface has no close and arms nothing. At most one per tooltip, stood down by a
-- clear, a hide or the next fill.
--
-- KEPT UNTIL IT FIRES, and a refill re-arms by REUSING it, as Bags.lua reuses its own.
-- C_Timer.After cannot be cancelled, and the window is now refilled every time its
-- words change (armRefWords) — once a minute through a countdown — so a fresh callback
-- per refill would leave one pending per refill until the close. A refill whose close
-- is the same or later revives the pending one (which wakes first, and whose refill
-- re-arms for whatever close then holds); only an EARLIER close arms another.
local activeRefRetraction = {}

local function stopRefRetraction(tooltip)
    local state = activeRefRetraction[tooltip]
    if state then state.live = false end
end

-- THE PINNED ITEM WINDOW'S WORDS. The retraction above refilled it at the close and
-- never before, so its metadata row said what was true at the fill for up to the
-- whole window: "updated just now" over a price nearly three hours old, a countdown
-- stuck at the minute it was filled in. So a priced fill also arms ONE refill at the
-- next instant a row's words change (`noteWordsChange`), kept and reused exactly like
-- the retraction. A continuous row is not in it: its own ticker edits it in place.
local activeRefWords = {}

local function stopRefWords(tooltip)
    local state = activeRefWords[tooltip]
    if state then state.live = false end
end

-- Patch 12 can mark an otherwise string-shaped value secret. `type(link) ==
-- "string"` alone does not make `link:match` legal, so probe the public secret
-- guard before any string operation. Classic clients that do not export it keep
-- their established ordinary-string path.
local function readableString(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" then return nil end
    return value
end

local function itemIdFromLink(value)
    local link = readableString(value)
    if not link then return nil end
    local ok, id = pcall(function()
        return tonumber(link:match("item:(%d+)"))
    end)
    if not ok then return nil end
    return id
end

local function tooltipItemId(tooltip)
    local okMethod, getItem = pcall(function()
        return tooltip and tooltip.GetItem
    end)
    if not okMethod or type(getItem) ~= "function" then return nil end
    local ok, _, link = pcall(getItem, tooltip)
    if not ok then return nil end
    return itemIdFromLink(link)
end

-- A continuous row's ticking age, in the ONE wording every surface shares: the
-- sentence lives in Bridge.lua (`BBB:PriceAgeText`, hoisted from here on
-- 2026-09-25 so the in-game menus say it exactly as this row does). One query table,
-- refilled per call rather than built per call, because this runs once a second for
-- as long as a continuous tooltip is up.
local ageQuery = { source = "continuous" }

local function itemAgeText(stamp, fromScan)
    ageQuery.asOf = stamp
    ageQuery.fromScan = fromScan and true or false
    return BBB:PriceAgeText(ageQuery)
end

local function displayedItemId(tooltip)
    return tooltipItemId(tooltip)
end

-- VARIANTS ARE PRICED AT THEIR BASE ITEM. Every source this file draws keys by the
-- base item id — the delivered index by the payload's itemId column, the player's own
-- sweep by `item:(%d+)` — so a random-suffix item ("X of the Monkey") draws the
-- cheapest listing of ANY suffix of X, and a Retail bonus-ID gear piece the cheapest
-- item level's buyout. Players read this row while deciding what to list at, so the
-- row has to say the figure spans variants rather than claim it is this one's.
--
-- A link names a variant of `itemId` when its own item id IS `itemId` (an appended
-- info can show another item's link, which says nothing about this one) and it
-- carries a nonzero suffix id (field 7, negative for some Classic families) or any
-- bonus id (field 13 is their count). Field positions are the link format every
-- supported client shares: item:id:enchant:gem1:gem2:gem3:gem4:suffix:unique:level:
-- spec:modifiers:context:numBonusIDs:...
local function linkNamesVariantOf(link, itemId)
    local body = link:match("item:([%-%d:]+)")
    if not body then return false end
    local fields, index = {}, 0
    for field in (body .. ":"):gmatch("([^:]*):") do
        index = index + 1
        fields[index] = field
    end
    if tonumber(fields[1]) ~= itemId then return false end
    local suffix = tonumber(fields[7])
    if suffix and suffix ~= 0 then return true end
    local bonusCount = tonumber(fields[13])
    return bonusCount ~= nil and bonusCount > 0
end

local function showsVariantOf(tooltip, itemId)
    local okMethod, getItem = pcall(function() return tooltip and tooltip.GetItem end)
    if not okMethod or type(getItem) ~= "function" then return false end
    local ok, _, link = pcall(getItem, tooltip)
    link = ok and readableString(link) or nil
    if not link then return false end
    local parsed, variant = pcall(linkNamesVariantOf, link, itemId)
    return parsed and variant == true
end

-- Re-fill the pinned window from its own link, which re-runs the item hook and draws
-- whatever the sources answer NOW. Only while the window is still up and still showing
-- `itemId` (any item, when nil) — a window the player closed or re-used is left alone,
-- and nil says so. Otherwise answers whether the refill ran.
local function refillPinned(tooltip, itemId)
    local shown = tooltip and tooltip.IsShown
    local okShown, isShown = false, false
    if type(shown) == "function" then okShown, isShown = pcall(shown, tooltip) end
    if not okShown or not isShown then return nil end
    local displayed = displayedItemId(tooltip)
    if displayed == nil or (itemId ~= nil and displayed ~= itemId) then return nil end
    local okItem, _, link = false, nil, nil
    if type(tooltip.GetItem) == "function" then okItem, _, link = pcall(tooltip.GetItem, tooltip) end
    link = okItem and readableString(link) or nil
    local refill = tooltip.SetHyperlink
    return link ~= nil and type(refill) == "function" and pcall(refill, tooltip, link)
end

-- The retraction's own work: the refill above, which draws no price row once the
-- window has closed. A client with no refill route loses the window rather than
-- keeping a figure its window has closed on.
local function retractRefPrice(state)
    local tooltip = state.tooltip
    if refillPinned(tooltip, state.itemId) ~= false then return end
    if type(tooltip.Hide) == "function" then pcall(tooltip.Hide, tooltip) end
end

-- The pinned window when a SOURCE changed under it rather than a deadline passing:
-- Bags.lua's OnScanSnapshotChanged forwards the player's own sweep being adopted,
-- withdrawn or re-keyed. A hover tooltip reads the new sweep on its next hover; this
-- window was filled once, and kept the old sweep's figure (on WoW Forever, whose
-- sources have no deadline, for as long as it stayed up). A trigger that mints
-- nothing: the refill goes through the item hook. Deferred to the next frame and
-- coalesced, like the bag line's, and queued only while the window shows an item.
local pinnedRefillPending = false

function BBB:RefreshPinnedItemWindow()
    if pinnedRefillPending then return end
    local tooltip = rawget(_G, "ItemRefTooltip")
    if type(tooltip) ~= "table" or type(tooltip.IsShown) ~= "function" then return end
    local okShown, isShown = pcall(tooltip.IsShown, tooltip)
    if not okShown or not isShown or displayedItemId(tooltip) == nil then return end
    pinnedRefillPending = BBB.ClientAfter(0, function()
        pinnedRefillPending = false
        refillPinned(tooltip, nil)
    end)
end

local function armRefRetraction(tooltip, itemId)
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
        pending.live, pending.itemId = true, itemId
        return
    end
    local state = { tooltip = tooltip, itemId = itemId, deadline = deadline, live = true }
    if BBB.ClientAfter(delay, function()
        -- Spent whether or not it was live, so no later fill revives a fired callback.
        if activeRefRetraction[tooltip] == state then activeRefRetraction[tooltip] = nil end
        if not state.live then return end
        state.live = false
        retractRefPrice(state)
    end) then
        stopRefRetraction(tooltip)
        activeRefRetraction[tooltip] = state
    end
end

-- Arm the refill at the next instant the words just drawn change (`wordsChangeAt`),
-- on the pinned window only. It refills and nothing else: a client with no refill
-- route keeps the window, whose price is still open, and the retraction still takes
-- it down at the close.
local function armRefWords(tooltip, itemId)
    local at = wordsChangeAt
    if at == nil or tooltip == nil or tooltip ~= rawget(_G, "ItemRefTooltip") then return end
    local now = BBB:ServerNow()
    if type(now) ~= "number" then return end
    local delay = at - now
    if delay ~= delay or delay <= 0 then return end
    local pending = activeRefWords[tooltip]
    if pending and pending.at <= at then
        pending.live, pending.itemId = true, itemId
        return
    end
    local state = { tooltip = tooltip, itemId = itemId, at = at, live = true }
    if BBB.ClientAfter(delay, function()
        if activeRefWords[tooltip] == state then activeRefWords[tooltip] = nil end
        if not state.live then return end
        state.live = false
        refillPinned(state.tooltip, state.itemId)
    end) then
        stopRefWords(tooltip)
        activeRefWords[tooltip] = state
    end
end

local function metadataFontString(tooltip)
    local okMethods, getName, numLines = pcall(function()
        return tooltip and tooltip.GetName, tooltip and tooltip.NumLines
    end)
    if not okMethods or type(getName) ~= "function" or type(numLines) ~= "function" then return nil end
    local okName, name = pcall(getName, tooltip)
    local okLines, lines = pcall(numLines, tooltip)
    name = okName and readableString(name) or nil
    lines = okLines and tonumber(lines) or nil
    if not name or not lines or lines ~= math.floor(lines) or lines < 1 then
        return nil
    end
    local okLine, line = pcall(rawget, _G, name .. "TextLeft" .. lines)
    if not okLine or type(line) ~= "table" then return nil end
    local okSet, setText = pcall(function() return line.SetText end)
    if not okSet or type(setText) ~= "function" then return nil end
    return line
end

local refreshItemAge

local function armItemAge(state)
    if not state.active or state.armed or activeItemAge[state.tooltip] ~= state then return end
    local after = BBB.ClientAfter
    if type(after) ~= "function" then return end
    state.armed = true
    local ok, armed = pcall(after, 1, function()
        state.armed = false
        refreshItemAge(state)
    end)
    if not ok or not armed then state.armed = false end
end

refreshItemAge = function(state)
    if not state.active or activeItemAge[state.tooltip] ~= state then return end
    local shown = state.tooltip and state.tooltip.IsShown
    local okShown, isShown = false, false
    if type(shown) == "function" then okShown, isShown = pcall(shown, state.tooltip) end
    if not okShown or not isShown or displayedItemId(state.tooltip) ~= state.itemId then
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
    armItemAge(state)
end

local function addContinuousItemMetadataLine(tooltip, itemId, stamp, fromScan)
    local text, tickable = itemAgeText(stamp, fromScan)
    addAgeRow(tooltip, text)
    if not tickable then return nil end
    local line = metadataFontString(tooltip)
    if not line then return nil end
    local state = {
        active = true,
        tooltip = tooltip,
        itemId = itemId,
        stamp = stamp,
        fromScan = fromScan and true or false,
        line = line,
    }
    activeItemAge[tooltip] = state
    return state
end

-- The two things the price rows never said: these figures are time-boxed, and they
-- are as old as the delivery that carried them. A player scans, sees prices for
-- three hours, then watches them vanish with no explanation on the surface they are
-- looking at — `/bbb status` explains it, if they think to type it — and nothing
-- anywhere said how old those figures were unless the window happened to be inside
-- its last half hour.
--
-- THE AGE IS NOW SAID ON EVERY DRAW (owner directive 2026-08-20). It used to have
-- to EARN the row: below an hour old it stayed quiet, on the argument that an
-- hourly upstream cannot do better than "%dm ago" so the row was noise. That
-- reasoning had the burden backwards. A player reading a price off a tooltip is
-- deciding what to list at, and "how old is this?" is the question a figure with no
-- stamp on it silently answers WRONG — a fresh-looking number is assumed fresh.
-- Saying "updated just now" costs the same one row as saying "updated 3h ago" and
-- makes the quiet case a statement instead of an absence.
--
-- ONE ROW AT MOST, and which of the two facts it carries is still decided here
-- rather than by drawing both: vertical space is the scarce resource on a tooltip,
-- and the closing form already folds the age in. ONE boundary decides it, and the
-- countdown owns everything below: at or past WINDOW_SOON_SECONDS the row is the age
-- alone, and inside the last half hour it is the countdown — all the way to expiry,
-- never handing the row back. The only draw that says nothing at all is the one
-- where no age is STATEABLE — no clock, no formatter, or both stamps corrupt —
-- because a row that cannot name an age has nothing to say.
--
-- THE STAMP IS `observedAt` WHEN IT SURVIVES VALIDATION, `downloadTime` OTHERWISE,
-- and the preference is the whole reason the fallback exists rather than a tidier
-- single source. They are different instants: `observedAt` is when the MARKET was
-- observed, which is the age a price is actually asked about, while `downloadTime`
-- is when the desktop FETCHED the payload — later, by however long the collection
-- lag runs. Neither is validated at decode (Bridge carries both verbatim), so each
-- goes through priceAge on its own and a corrupt observation instant falls back to
-- the download rather than costing the row its sentence.
--
-- WHAT THE ROW IS ACTUALLY ABOUT, stated because the placement invites the stronger
-- reading: `observedAt` is a PAYLOAD-level aggregate — the server stamps it as
-- `max(captured_at)` over the rows it served (Bridge.lua's bucket comment carries
-- the full note). Drawn directly under one item's two figures it reads as a claim
-- about THAT item, and for any row captured earlier than the payload's freshest it
-- understates the age — erring reassuring, which is the direction this file's own
-- reasoning above calls the dangerous one. It is accepted rather than hidden: the
-- lanes that fill this file sweep a realm uniformly (TSM, Blizzard hourly), so the
-- spread is ~0 today, and there is no per-row capture instant on the wire to prefer.
-- The hedged verb below is doing real work here, not just politeness.
--
-- The word stays "updated", never "priced", on BOTH stamps. It is the honest verb
-- for the download, and it stays honest for the observation: a market observed at a
-- given instant is a snapshot of what was listed then, not a statement that any
-- particular item traded. A row that said "priced" would be claiming the stronger
-- thing on either stamp.
--
-- Not price data, and it cannot become any: BBB:PriceWindowText routes through
-- currentBucket like every accessor, so it is structurally incapable of rendering
-- outside an open window, and the row is drawn only from a draw that already
-- resolved one.
-- THE SCAN-FRESH SOURCE GETS ITS OWN FORM, not a rung on the ladder below, and the
-- difference is provenance rather than freshness. Everything under this line
-- describes a DELIVERY — how long the window the desktop was granted has left, how
-- old the payload it carried is — and none of those sentences is true of a reading
-- the player took themselves. "from your scan · updated 2h ago" says the two things
-- that are: where the figure came from, and when.
--
-- ONE ROW STILL, and no countdown beside it. The scan window is measured forward
-- from the reading (Scanner.lua's SCAN_PRICE_WINDOW_SECONDS), so the age IS the
-- remainder read from the other end — at the shipped three hours, "updated 2h ago"
-- and "closes in 1h" are one fact, and printing both would spend the tooltip's
-- scarcest resource saying it twice. A retuned window would part them, which is why
-- the row states the half that is true under any window.
--
-- The AGE goes through priceAge like every other stamp here — the sweep's stamp is
-- validated at Scanner.lua's own choke before it can open a window at all, so this
-- is belt and braces rather than the last line of defence, and it is what keeps the
-- "unstateable age draws no row" rule one rule instead of two.
local function addScanMetadataLine(tooltip, scanAt, now)
    local age = priceAge(scanAt, now)
    if not age then return end
    addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_SCAN_AGED", "from your scan · updated %s", age))
end

-- A guildmate's or groupmate's scan (PeerPrices.lua) leads: the row names whose scan
-- it was and its age, in BBB:PriceAgeText's own words.
local peerQuery = { source = "peer" }

local function addPeerMetadataLine(tooltip, peerAt, peerFrom, now)
    if not priceAge(peerAt, now) then return end
    peerQuery.asOf, peerQuery.peerFrom = peerAt, peerFrom
    local text = BBB:PriceAgeText(peerQuery)
    if type(text) == "string" then addAgeRow(tooltip, text) end
end

-- THE MARKET VALUE'S OWN AGE, when the row above credits the sweep. The metadata
-- row describes the LEADING figure, and when that is the player's own scan the
-- delivered market value beneath it has a different source and, usually, a very
-- different age: a sweep ten minutes old above a market value observed two days ago
-- read as one ten-minute-old pair. So this draw names that figure's age on a row of
-- its own, in the delivered forms' own words: the item's observation on a continuous
-- (WoW Forever) delivery, the observation or else the download stamp on a finite one.
-- Static rather than ticking: the one ticker a tooltip carries belongs to the leading
-- figure's row. A finite stamp that cannot be stated draws no row, as there.
local function addMarketAgeLine(tooltip, observedAt, downloadTime, itemObservedAt,
    deliveredContinuous)
    local age
    if deliveredContinuous then
        age = itemAgeText(itemObservedAt, false)
    else
        local now = BBB:ServerNow()
        if type(now) ~= "number" then return end
        local stamp = priceAge(observedAt, now) or priceAge(downloadTime, now)
        if not stamp then return end
        age = BBB.FormatLabel("TOOLTIP_DELIVERY_AGED", "updated %s", stamp)
    end
    if type(age) ~= "string" then return end
    addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_MARKET_AGED", "market value · %s", age))
end

-- The peer source's half of "does the surface outlive the delivered close": a
-- guildmate's scan whose window runs past it AND lists this item takes the row over
-- there, as the player's own sweep does.
local function peerOutlivesTheClose(itemId, peerEndsAt, expiresAt)
    if type(peerEndsAt) ~= "number" or peerEndsAt <= expiresAt then return false end
    if type(BBB.OpenPeerPrices) ~= "function" then return false end
    local ok, map = pcall(BBB.OpenPeerPrices, BBB)
    return ok and type(map) == "table" and map[itemId] ~= nil
end

local function addMetadataLine(tooltip, itemId, expiresAt, downloadTime, observedAt,
    fromScan, scanAt, scanEndsAt, itemObservedAt, deliveredContinuous, scanContinuous,
    fromPeer, peerAt, peerFrom, peerEndsAt)
    local now = BBB:ServerNow()
    if type(now) ~= "number" then return end
    if fromPeer then return addPeerMetadataLine(tooltip, peerAt, peerFrom, now) end
    -- WHICH FIGURE THE ROW IS ABOUT is decided first, because it decides which of
    -- the two accounts is honest. The row describes the LEADING figure — the one
    -- the branded row carries — so a draw whose min buyout came from the player's
    -- own sweep gets the scan form even when a delivered market value is rendered
    -- underneath it. Naming the delivery's age over a scanned buyout would be a
    -- claim about a number that is not on the tooltip.
    if fromScan then
        if scanContinuous then return addContinuousItemMetadataLine(tooltip, itemId, scanAt, true) end
        return addScanMetadataLine(tooltip, scanAt, now)
    end
    if deliveredContinuous then
        return addContinuousItemMetadataLine(tooltip, itemId, itemObservedAt, false)
    end
    -- Unreachable from a draw: market value is delivered-only and the buyout is the
    -- scan's whenever there is no bucket, so a non-scan leading figure implies an
    -- open delivered window. Stated rather than assumed, because everything below
    -- does arithmetic on this stamp.
    if type(expiresAt) ~= "number" then return end
    -- Two independent validations, in preference order, and deliberately NOT a
    -- pre-selected stamp handed to one call: `priceAge(observedAt, now) or
    -- priceAge(downloadTime, now)` refuses each on its own terms, so a chunk whose
    -- observation instant is a string, a NaN, a zero or a future date still states
    -- the delivery's age instead of falling silent on a stamp it never needed.
    local age = priceAge(observedAt, now) or priceAge(downloadTime, now)
    local remaining = expiresAt - now
    -- THE COUNTDOWN IS ABOUT THE SURFACE, NOT ABOUT ONE SOURCE, and that distinction
    -- is what the second source made load-bearing. "prices end in 10m" is a
    -- promise the player reads as "these figures are about to go" — and with an open
    -- scan window extending past the delivered close, they are not: the delivered
    -- figures give way to the sweep's and the row keeps drawing. Measured: a hover at
    -- +601 s against a delivered window of 600 s and a scan window of 10800 still
    -- drew, under a row that had announced the close. So a delivered close the
    -- surface OUTLIVES is not a countdown-worthy event, and the row falls back to the
    -- age — which stays true of the figures actually on the tooltip.
    --
    -- The player is not owed a countdown for the scan window instead: its own form
    -- states the age, and the scan window is measured forward from that age, so the
    -- two are one fact read from opposite ends (see addScanMetadataLine).
    --
    -- A CONTINUOUS sweep (WoW Forever) has no end at all, so it outlives every
    -- delivered close: `scanEndsAt` is nil there, and the comparison alone read that
    -- as "no scan" and counted down to a close after which the sweep kept drawing.
    --
    -- AND ONLY FOR AN ITEM THE SWEEP HOLDS. The window outliving the close says the
    -- SOURCE stays open, not that it prices this item: a partial sweep is the ordinary
    -- case, and an item it never listed is priced by the delivery alone, so its rows
    -- really do go at the close. Asked only inside the countdown band, the one place
    -- the answer changes the row, so a hover outside it pays no second read.
    --
    -- A GUILDMATE'S SCAN (the peer source) outlives the close on the same terms: its
    -- window ends after the delivered one and it lists the item.
    local outlivesTheClose = remaining < WINDOW_SOON_SECONDS
        and ((scanContinuous or (type(scanEndsAt) == "number" and scanEndsAt > expiresAt))
                and type(BBB.ScanPriceFor) == "function" and BBB:ScanPriceFor(itemId) ~= nil
            or peerOutlivesTheClose(itemId, peerEndsAt, expiresAt))
    if remaining >= WINDOW_SOON_SECONDS or outlivesTheClose then
        -- Too much window left for a countdown to be a warning, or a close the
        -- surface does not take, so the row is the age alone — at whatever rung the
        -- shared ladder puts it on, "just now" included. Nothing is subtracted here:
        -- the age floor this used to enforce needed arithmetic on a raw disk cell,
        -- and dropping it also dropped the last place in this file where a stamp was
        -- touched outside priceAge's guard.
        --
        -- The row's words next change where the countdown band begins, if not before:
        -- the first whole second (the server clock's unit) with LESS than half an hour
        -- left. Exactly half an hour left still draws this form, so noting that
        -- instant woke a refill which noted it again, now due, and armed nothing.
        if remaining >= WINDOW_SOON_SECONDS then
            noteWordsChange(math.floor(expiresAt - WINDOW_SOON_SECONDS) + 1)
        end
        if not age then return end
        addAgeRow(tooltip, BBB.FormatLabel("TOOLTIP_DELIVERY_AGED", "updated %s", age))
        return
    end
    -- The second resolution of the draw (the sweep's own read above is the only
    -- other, and only where a sweep outlives the close): it buys the phrasing
    -- from the subsystem that owns it rather than duplicating the rounding rules
    -- here, and it is paid on the last half hour of a window rather than on every
    -- hover.
    --
    -- It is also the guard for a window that closed BETWEEN this function's clock
    -- read and this line — `remaining` can only be ≤ 0 in that race, and
    -- PriceWindowText re-resolves through currentBucket, so it answers nil for the
    -- bucket it just found closed and the draw ends here. Failing closed on a row
    -- that describes a window is the right direction, and it is why the arm below
    -- needs no `remaining > 0` test of its own.
    local left = BBB:PriceWindowText()
    if not left then return end
    local text
    if age then
        text = BBB.FormatLabel("TOOLTIP_WINDOW_SOON_AGED", "prices end in %s · updated %s",
            left, age)
    else
        text = BBB.FormatLabel("TOOLTIP_WINDOW_SOON", "prices end in %s", left)
    end
    addAgeRow(tooltip, text)
    -- The countdown reads in whole minutes rounded UP (Bridge's remainingText), so it
    -- next changes when the remainder falls to the minute below; "1m" runs to the
    -- close, which the retraction owns.
    local minutesLeft = math.ceil(remaining / 60)
    if minutesLeft > 1 then noteWordsChange(expiresAt - 60 * (minutesLeft - 1)) end
end

-- Set the first time a price row is actually DRAWN this session, cleared by the
-- one sentence below. It is the whole guard against telling a player that
-- something they never had has ended: no draw, no latch, no cue, whatever the file
-- on disk says.
--
-- It says nothing about which FLAVORS can reach it, and used to: "a client that can
-- never earn a window never draws a row" was the safety argument here for as long as
-- a Classic scan was the only way a window opened. Retail is delivered one hourly
-- without earning anything, so the latch is now reachable on every flavor that
-- carries this file and the DIFFERENCE between the lanes lives in the sentence
-- below rather than in whether it can fire. A file-local rather than a field on BBB,
-- because it describes this session's rendering and nothing outside this file has
-- any business reading it.
local windowSeen = false

-- The proactive half of the countdown row: a player whose tooltips have gone quiet
-- is owed one sentence naming why. Once per session — a line per hover would be the
-- noisiest possible way to say it — and only where the player was seeing prices,
-- which is what makes it an explanation rather than an advertisement. It carries no
-- price data and no promise.
--
-- TWO SENTENCES, because the two lanes end differently. A Classic window is EARNED
-- by scanning that realm's auction house, so naming the action that opens another
-- one is useful. A Retail window is DELIVERED hourly under a server TTL, to a client
-- that loads no scanner at all — the Mainline TOC lists Scanner.lua for WoW Forever
-- alone, and Blizzard removed QueryAuctionItems in 8.3.0 — so the same clause would
-- instruct a player to perform an action this addon has no code for, on the one
-- lane that receives without contributing. The FACT half is owed identically on
-- both.
--
-- THE DISCRIMINATOR IS TWO TERMS, and each answers a different half of "could this
-- player scan their way back?": `StartScan` is whether this client ships a scanner
-- at all (the Retail discriminator, since the file is simply absent there), and
-- IsScanUploadSupported is whether there is a lane to upload the scan on (which is
-- what separates plain Era from TBC/MoP/SoD). Read as fields/methods at
-- CALL time like everything else in this file.
--
-- MarketCollectionConsented is deliberately NOT a third term, though `/bbb status`'s
-- own advice arm carries it (Core.lua): consent is a toggle the player flips
-- mid-session, and a once-per-session chat sentence that flickered with it would say
-- one thing this session and the other thing the next — over a setting with no
-- bearing on whether the window that just closed existed. Sharpness about which
-- CLIENT this is beats freshness about how it is configured.
--
-- Reached only from a draw that got past the kill switch and the player's own
-- tooltip preference, so a severed build and a player who turned the row off both
-- stay silent.
local function noteWindowClosed()
    if not windowSeen then return end
    if not BBB.Print then return end
    -- Unreachable in practice — the latch was set by a draw, which needed a
    -- resolvable data key, which needs this name — but a chat sentence naming a
    -- realm the client cannot name would be worse than no sentence.
    local realm = BBB:GetUploadRealmName()
    if not realm then return end
    -- CONSUMED HERE, past both guards rather than in front of them. The latch is the
    -- whole guarantee that a player who WAS seeing prices gets exactly one
    -- explanation when they stop; spent on a hover that then said nothing, it left
    -- every later hover returning at the check above and the explanation owed for the
    -- rest of the session. Consume it where the sentence is actually delivered, so a
    -- refusal costs that hover and not the cue.
    windowSeen = false
    local renewable = BBB.StartScan and BBB:IsScanUploadSupported()
    -- SPELLED the way the player spells it, while the REFUSAL above stays on the
    -- upload accessor. Those are different questions and one accessor was answering
    -- both: GetUploadRealmName is IDENTITY, and it answers the NORMALIZED form, so
    -- this sentence told a player on Twisting Nether that their window for
    -- "TwistingNether" had closed, and one on Area 52 that "Area52" had — on every
    -- realm whose display name carries a space, hyphen or period. `/bbb status`'s
    -- sentence about the SAME window already spells it the display way (Core.lua's
    -- displayRealmKey); this is the other half of one rule.
    --
    -- Feature-detected and falling back to the resolved name, like every other
    -- cross-file call here: losing the spelling costs the sentence its polish, while
    -- losing the sentence costs the player the only explanation they get for tooltips
    -- that went quiet.
    --
    -- IT SITS BELOW THE LATCH, and that placement is only safe because the accessor
    -- is TOTAL. A refusal below a consumed one-shot is fine for an answer of nil —
    -- the fallback covers it — and fatal for a RAISE, which spends the latch and then
    -- says nothing, leaving every later hover to return at the `if not windowSeen`
    -- check with the explanation owed for the rest of the session. That is exactly
    -- what an unhardened `_G.GetRealmName` did, and why GetDisplayRealmName is
    -- `type(f) == "function"` + pcall rather than a truthiness probe. Anything else
    -- added between the latch and the Print below is held to the same bar.
    --
    -- NO FACTION SUFFIX, unlike `/bbb status`'s sentence about the same window. That
    -- line prints beside `key US/<Realm>-<Faction>` and the suffix disambiguates it;
    -- this is prose, where "your prices for Atiesh-Alliance have ended" reads as a
    -- key rather than a sentence. The ambiguity a Classic player might fear — two
    -- factions on one realm — cannot bite inside a session: `windowSeen` is a
    -- file-local, and switching faction means switching character, which means a
    -- fresh addon load, so exactly one faction is ever live per cue.
    local spelled = BBB.GetDisplayRealmName and BBB:GetDisplayRealmName() or realm
    BBB:Print(renewable
        and BBB.FormatLabel("TOOLTIP_WINDOW_CLOSED_RENEWABLE",
            "Your in-game prices for %s have ended. Scan its auction house again to bring"
            .. " them back.", spelled)
        or BBB.FormatLabel("TOOLTIP_WINDOW_CLOSED",
            "Your in-game prices for %s have ended.", spelled))
end

-- Is the player's tooltip price line switched on? Answers a plain boolean, and
-- `false` for every way the preference cannot be read.
--
-- The read goes through Bridge:ProfileTable, because `BBB.db.profile` is a READ THAT
-- CAN RAISE: AceDB layers the defaults over whatever the saved file holds, so an
-- account whose `profile` section is a hand-edited or partially recovered scalar
-- throws while the section is being EVALUATED — one call before any value exists to
-- type-check. This hook is the surface that pays most for that gap, because the raise
-- comes out of OnTooltipSetItem on every hover under the client's default of hidden
-- Lua errors — tooltips that silently stop working while `/bbb status` goes on
-- reporting the window open. ProfileTable contains the section read AND the `[name]`
-- index, so a section carrying a raising `__index` — a third-party layer over the
-- saved variables — answers nil here rather than throwing.
--
-- THIS FUNCTION STILL EXISTS, and the containment at its CALL still matters, because
-- a pcall contains exactly the read it wraps and `.enabled` is one dereference
-- further in than any shared helper can reach. The boundary belongs at the END of
-- the resolution, not at its first step; the helper moved the first two steps behind
-- one rule and left the last where it has to be.
--
-- Returns a BOOLEAN rather than the table, so a pcall that fails cannot hand the
-- caller a truthy error object (a chunk is free to `error({enabled = true})`), and a
-- file-local function rather than a closure over BBB, so the containment allocates
-- nothing on a path Retail re-enters several times a second (GameTooltip_OnUpdate
-- re-dispatches the post-call while a tooltip is up).
local function tooltipLineEnabled(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    if not preference then return false end
    return preference.enabled and true or false
end

-- ── The stack the tooltip is showing ────────────────────────────────────────
--
-- "Single unit price and then below it total price for all of the items in the
-- stack" (owner 2026-09-25). Every figure row is PER UNIT and its label says so
-- ("each"); directly under the leading figure, a muted row states that same figure
-- times the stack — when the tooltip is showing a stack of more than one AND the
-- count is KNOWN rather than guessed.
--
-- KNOWN means read off the very slot the tooltip was filled from, while that slot
-- still holds this item. One way to learn the slot per dispatcher:
--
--   * MODERN (Retail, WoW Forever). SetBagItem is a TooltipDataHandlerMixin accessor
--     that processes `{ getterName = "GetBagItem", getterArgs = { bag, slot } }`, and
--     the post-call runs inside that processing, so `GetProcessingTooltipInfo()` is
--     the info THIS dispatch is about (Blizzard_SharedXMLGame/Tooltip/
--     TooltipDataHandler.lua, byte-identical on the live and forever branches).
--     `GetPrimaryTooltipInfo()` is the fallback on a client without that getter; the
--     item check below catches a primary info that is about another item.
--   * LEGACY (Classic Era, TBC, MoP Classic). OnTooltipSetItem fires INSIDE
--     SetBagItem, before a hooksecurefunc post-hook could record its arguments, so
--     the fill in progress is read off the tooltip's OWNER, in three ways:
--       1. ContainerFrameItemButton_OnEnter sets the hovered button as owner and then
--          calls `GameTooltip:SetBagItem(self:GetParent():GetID(), self:GetID())`
--          (Classic ContainerFrame_Shared.lua, identical on the three classic
--          branches). That is read when the owner is one of Blizzard's own container
--          buttons (parent `ContainerFrame<n>`), a main-bank button (parent
--          BankSlotsFrame or BankFrame, whose id is BANK_CONTAINER;
--          BankFrameItemButton_OnEnter fills that same slot through
--          SetInventoryItem), or a button that NAMES its bag (`GetBagID`, the modern
--          container mixin and the bag addons built on it). A frame's id defaults to
--          0, so without that restriction an action button over backpack slot N
--          holding the same potion would report that one slot's count.
--       2. Bagnon's live item button names its slot as `GetSlot() -> bag, slot` and
--          says whether it is showing a cached copy (`IsCached`, another character's
--          bags or a bank away from the banker, filled from a link). Read only when
--          it says it is live.
--       3. Any other bag addon: the SLOT FILL THIS OWNER LAST MADE. A post-hook on
--          GameTooltip's SetBagItem (and SetInventoryItem, for a main-bank slot)
--          records the owner and the (bag, slot) after each fill, and the client
--          refills a container button's tooltip every TOOLTIP_UPDATE_TIME (0.2 s):
--          GameTooltip_OnUpdate calls `owner:UpdateTooltip()`, which Blizzard's
--          ContainerFrameItemButton_OnLoad, Bagnon's item and Baganator's live
--          button all set to their OnEnter. So the refill that follows the first one
--          reads the record — the row arrives with the first refresh, not the first
--          draw. The record counts only for the same owner and for SLOT_FILL_TTL
--          seconds, and a cached-copy owner (rule 2's `IsCached`) is refused, so a
--          fill from a link cannot borrow a slot the same button showed before.
--
-- Everything else has no slot this mechanism can read, and draws no stack row:
-- ItemRefTooltip (a chat link has no stack), the auction house, mail, loot, a
-- merchant and the character sheet.
--
-- CHEAP, because the modern post-call re-dispatches several times a second while a
-- tooltip is up: a few method reads and ONE container call, each pcall'd through a
-- file-local function rather than a fresh closure, and no table built by this file.
-- Reached only once a price row is certain to draw.

-- Bounds on what a slot may claim, matching Bags.lua's walk: no container has more
-- than 400 slots there, and no stack exceeds 10000 — well clear of any real client,
-- and small enough that a copper figure times the count stays an exact integer.
local MAX_SLOT_INDEX = 400
local MAX_TOOLTIP_STACK = 10000

local function fieldOf(object, key) return object[key] end

-- A function-valued field of a client object, or nil. Read inside a containment: a
-- frame or table another addon handed the client can carry a raising __index.
local function methodOf(object, key)
    if object == nil then return nil end
    local ok, value = pcall(fieldOf, object, key)
    if ok and type(value) == "function" then return value end
    return nil
end

-- `fn(object)`'s first answer, or nil when there is no function or it raised.
local function answerOf(fn, object)
    if not fn then return nil end
    local ok, value = pcall(fn, object)
    if not ok then return nil end
    return value
end

-- An integer in [low, high], or nil. Probed for a Patch 12 secret value first, the
-- rule readableString states, because a comparison against a secret raises.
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
-- ONE record, rewritten in place by the post-hooks below (no table per fill: the
-- hooks run five times a second while a bag tooltip is up). `at` is the frame clock
-- (GetTime) at the fill.
--
-- SLOT_FILL_TTL is five refresh periods: long enough that a slow frame between two
-- refills keeps the row, short enough that a button re-used for a link fill a moment
-- later is not answered from the slot it showed before.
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
    lastSlotFill.owner = answerOf(methodOf(tooltip, "GetOwner"), tooltip)
    lastSlotFill.bag, lastSlotFill.slot = bag, slot
    lastSlotFill.at = frameClock()
end

-- GameTooltip:SetBagItem(bag, slot), after the client ran it. The arguments are kept
-- raw: shownStack validates whatever it is handed, secret values included.
local function onSetBagItem(tooltip, bag, slot)
    noteSlotFill(tooltip, bag, slot)
end

-- The main-bank slot a `SetInventoryItem("player", invSlot)` fill showed, or nil.
-- BankFrameItemButton_OnEnter (and Baganator's bank buttons, which call it) fill a
-- main-bank slot through `BankButtonIDToInvSlotID(slot)`, so the slot is recovered by
-- asking that mapping for slot 1 and checking the round trip, rather than by assuming
-- its offset. Equipment slots and the bank's bag slots fall outside the round trip or
-- the item check shownStack makes.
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
    local owner = answerOf(methodOf(tooltip, "GetOwner"), tooltip)
    if type(owner) ~= "table" then return nil end
    -- A button that says it shows a CACHED copy was filled from a link, whatever
    -- slot it names or last filled.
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

-- How many of `itemId` the tooltip is showing, when that is a stack of two or more
-- read off its own slot; nil otherwise. `slotOf` is the dispatcher's slot reader.
local function shownStack(tooltip, itemId, slotOf)
    if not slotOf or tooltip == rawget(_G, "ItemRefTooltip") then return nil end
    local okSlot, rawBag, rawSlot = pcall(slotOf, tooltip)
    if not okSlot then return nil end
    -- Through Containers.lua's slotItem, the read Bags.lua's total walks with, so
    -- the two price surfaces read a bag slot one way.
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

-- The indented row under the leading figure: that per-unit figure times the stack.
-- `unit` is copper the row above already rendered; the product is refused unless it
-- is an exact integer (unit <= 1e12 validated upstream, count <= 10000), and
-- FormatMoneyIcons refuses anything past the shared plausibility ceiling.
local function addStackLine(tooltip, unit, count)
    if not count or type(unit) ~= "number" or unit ~= unit or unit < 0 then return end
    local total = unit * count
    if total >= 2 ^ 53 then return end
    local text = BBB:FormatMoneyIcons(total)
    if not text then return end
    -- Nested one step under the figure it multiplies (`layout`), so it reads as that
    -- figure's and not as a metric of its own. The indent is layout, applied here
    -- rather than baked into the locale value.
    addFigureRow(tooltip, layout.nested,
        BBB.FormatLabel("TOOLTIP_STACK_TOTAL", "stack of %d", count), text)
end

local function addPriceLine(tooltip, itemId, slotOf)
    if not itemId then return end
    -- A modern tooltip can be re-filled with a different item without a legacy
    -- OnTooltipCleared dispatch. Stop any prior exact-age callback and pinned-window
    -- retraction and refresh before deciding whether this fill has a price row of its
    -- own, and start this draw's own note of when its words change.
    stopItemAge(tooltip)
    stopRefRetraction(tooltip)
    stopRefWords(tooltip)
    wordsChangeAt = nil
    -- KILL SWITCH (Constants.lua). Read at CALL time, never captured at load, so
    -- a client that throws it stops drawing on the next hover. It grants nothing:
    -- the resolution below answers nil unless the desktop delivered this realm's
    -- prices under a window that is still open, which is what actually keeps a
    -- stale AppData.lua from pricing anything.
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    -- The player's own switch, resolved whole inside one containment
    -- (tooltipLineEnabled above says why every layer is in there rather than only the
    -- first). Every refusal it can make lands here and means one thing: the
    -- preference standing in front of this line is unreadable, so the line fails
    -- closed — the state `/bbb status` reports as CMD_CLOSED_TOOLTIP_UNREADABLE.
    local readable, enabled = pcall(tooltipLineEnabled, BBB)
    if not (readable and enabled) then return end
    -- ONE bucket resolution for the whole draw. Each money accessor runs the full
    -- GetField → currentBucket → dataKey → windowIsOpen → ServerNow chain, so
    -- reading the two columns separately resolved the bucket and read the clock
    -- twice per hover — and about ten times a second on Retail, where
    -- GameTooltip_OnUpdate re-dispatches the post-call while a tooltip is up.
    --
    -- The atomicity matters more than the cost: with a resolution per figure, a
    -- window closing BETWEEN them drew the buyout row and dropped the market row,
    -- producing the very orphan shape the promotion below exists to prevent —
    -- once per window, and untestable. The expiry check itself is untouched and
    -- stays where it is (Bridge's one choke point); this calls it once.
    local row, fields, expiresAt, downloadTime, observedAt,
        buyout, fromScan, scanAt, scanEndsAt, deliveredOpen, scanOpen,
        itemObservedAt, deliveredContinuous, scanContinuous,
        fromPeer, peerAt, peerEndsAt, peerOpen, peerFrom = BBB:GetPriceRow(itemId)
    -- The stamps come back whenever a source is OPEN, whether or not this item is
    -- in it, which is what separates "nothing open" from "nothing priced for this
    -- item" without a second resolution. Only the first is worth a sentence — and
    -- it is BOTH sources now: a player whose delivered window lapsed while their
    -- own sweep is still pricing the realm has tooltips that did not go quiet, so
    -- spending the once-per-session cue there would be false as well as wasteful.
    if not (deliveredOpen or scanOpen or peerOpen) then
        noteWindowClosed()
        return
    end
    -- MARKET VALUE IS DELIVERED-ONLY — a single sweep observes one instant and
    -- cannot honestly produce an aggregate — so it is read off the delivered row
    -- here, by name and with the LAST occurrence winning, which is exactly what the
    -- bucket's own column map does with a duplicated name. The MIN BUYOUT is not
    -- read here at all: it arrives already arbitrated between the two sources and
    -- already validated (Bridge.arbitrateBuyout), which is what makes this surface
    -- and the bag total structurally incapable of disagreeing about one item.
    local marketCol
    if row and fields then
        for i, name in ipairs(fields) do
            if name == "marketValue" then marketCol = i end
        end
    end
    local minBuyout = buyout and BBB:FormatMoneyIcons(buyout)
    local marketValue = marketCol and BBB:FormatMoneyIcons(row[marketCol])
    if not (minBuyout or marketValue) then return end
    -- A variant link (see linkNamesVariantOf) is priced at its base item, so its
    -- labels say the figures span every variant.
    local variant = showsVariantOf(tooltip, itemId)
    -- The stack on show, or nil (see shownStack) — asked only now that a row draws.
    local stack = shownStack(tooltip, itemId, slotOf)
    -- TWO FIGURES OF TWO PROVENANCES (the player's sweep leads, a delivered market
    -- value under it): each age sits directly under the figure it dates, the sweep's
    -- under the leading row and its stack, the delivery's under the market row, so
    -- no age has to be matched to its figure by wording alone. With one provenance
    -- the age row stays last, where it speaks for the whole block (addMetadataLine).
    local twoSources = (fromScan or fromPeer) and minBuyout and marketValue
    local itemAge
    if minBuyout then
        -- The branded row, gold label and white value, naming the metric its
        -- figure actually is, and that it is the figure for ONE (owner 2026-09-25).
        local primary = variant
            and label("TOOLTIP_LABEL_ANY_VARIANT",
                "BootyBayBroker · min buyout each, any variant")
            or label("TOOLTIP_LABEL", "BootyBayBroker · min buyout each")
        tooltip:AddDoubleLine(primary, minBuyout, 1, 0.82, 0, 1, 1, 1)
        -- The same figure for the whole stack, directly under it.
        addStackLine(tooltip, buyout, stack)
        if twoSources then
            windowSeen = true
            itemAge = addMetadataLine(tooltip, itemId, expiresAt, downloadTime, observedAt,
                fromScan, scanAt, scanEndsAt, itemObservedAt, deliveredContinuous,
                scanContinuous, fromPeer, peerAt, peerFrom, peerEndsAt)
        end
        if marketValue then
            -- Muted secondary row, indented UNDER the row above. The indent is
            -- applied here rather than baked into the locale value, so a
            -- translation that lost its leading spaces cannot silently render
            -- flush-left (Locales/enUS.lua says the same from the other side).
            -- Per unit like the leading row, and labelled so, because the stack
            -- row can now sit between the two.
            local secondary = variant
                and label("TOOLTIP_MARKET_LABEL_ANY_VARIANT", "market value each, any variant")
                or label("TOOLTIP_MARKET_LABEL", "market value each")
            addFigureRow(tooltip, layout.block, secondary, marketValue)
        end
    else
        -- PROMOTED, not orphaned. The two rows are gated independently on cells
        -- that come off disk, so a corrupt, tampered or legitimately absent min
        -- buyout used to leave the indented, muted, unbranded secondary row as the
        -- addon's only output on that tooltip — a line with no parent to be
        -- subordinate to. Drawn alone it is the row, so it takes the row's label
        -- and the row's palette.
        local only = variant
            and label("TOOLTIP_MARKET_ONLY_LABEL_ANY_VARIANT",
                "BootyBayBroker · market value each, any variant")
            or label("TOOLTIP_MARKET_ONLY_LABEL", "BootyBayBroker · market value each")
        tooltip:AddDoubleLine(only, marketValue, 1, 0.82, 0, 1, 1, 1)
        -- Promoted, the market value is the leading figure, so the stack row is
        -- its multiple. The copper comes from the validator that just rendered it.
        if stack then
            local _, marketCopper = BBB:FormatMoney(row[marketCol])
            addStackLine(tooltip, marketCopper, stack)
        end
    end
    -- A row really drew, so this player has a window to be told about the end of.
    windowSeen = true
    if not twoSources then
        itemAge = addMetadataLine(tooltip, itemId, expiresAt, downloadTime, observedAt,
            fromScan, scanAt, scanEndsAt, itemObservedAt, deliveredContinuous, scanContinuous,
            fromPeer, peerAt, peerFrom, peerEndsAt)
    end
    -- Two figures of two provenances: the delivered market value states its own age,
    -- directly under the market row drawn above.
    if twoSources then
        addMarketAgeLine(tooltip, observedAt, downloadTime, itemObservedAt, deliveredContinuous)
    end
    -- Re-run the frame's own layout around what we just appended. On Classic the
    -- vendor sell price is not a text line: the client attaches a MoneyFrame with
    -- SetTooltipMoney, anchored relative to the tooltip's LAST LINE at that
    -- moment, so text appended afterwards from OnTooltipSetItem can leave the
    -- backdrop unresized or the coin row overlapping our rows. Show() re-runs the
    -- layout, is idempotent, and does not re-fire OnTooltipSetItem, so it cannot
    -- recurse into this handler. Retail's post-call runs inside ProcessInfo,
    -- before the final layout, so this is a no-op there rather than a second one.
    -- Feature-detected like every other client API in this file; AuctionTab.lua's
    -- own tooltip fills already end this way.
    if type(tooltip.Show) == "function" then tooltip:Show() end
    if itemAge then armItemAge(itemAge) end
    armRefRetraction(tooltip, itemId)
    armRefWords(tooltip, itemId)
end

-- Capture the item's public id→name mapping for the desktop price-lookup name
-- index (Names.lua). Consent-neutral and best-effort: a tooltip that is showing has
-- the item cached, so GetItemInfo resolves the name synchronously. Guarded so a
-- raw-repo build without Names.lua still renders tooltips.
local function noteItemName(itemId)
    -- CALLABILITY, not presence (#308): a truthy non-function passes an `if` and raises
    -- at the call, in a tooltip hook the client runs with errors hidden by default —
    -- so the frame the player is looking at stops being filled, silently.
    if itemId and type(BBB.RecordItemName) == "function" then BBB:RecordItemName(itemId) end
end

-- Modern (Retail and WoW Forever)
local function onTooltipItem_Modern(tooltip, data)
    -- The post-call is dispatched with the info being PROCESSED
    -- (TooltipDataHandler InternalProcessInfo), while TooltipUtil.GetDisplayedItem
    -- reads GetPrimaryTooltipData() == infoList[1]. Identical for a normal SetX
    -- fill; not for an appended item info or a RebuildFromTooltipInfo refresh.
    -- data.id is the id this callback is about, and GetDisplayedItem costs a
    -- C_Item.GetItemLinkByGUID + C_Item.GetItemInfo per dispatch (~5/s per hover:
    -- GameTooltip_OnUpdate refreshes on TOOLTIP_UPDATE_TIME) to recompute it.
    -- Keep the fallback: TooltipData.id is documented Nilable, and checking
    -- TooltipUtil at CALL time is what lets the Constants guard stop leaning on its
    -- mere presence to route the Classic flavors.
    local itemId = data and data.id
    if not itemId and TooltipUtil and TooltipUtil.GetDisplayedItem then
        local _, _, id = TooltipUtil.GetDisplayedItem(tooltip)
        itemId = id
    end
    -- The id→name index wants every frame that displays an item, including the
    -- comparison tooltips and the embedded quest-reward one — items a player may
    -- never hover directly would otherwise never reach the desktop's name search.
    -- Only the PRICE line is restricted to the frames the player is reading.
    noteItemName(itemId)
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
    addPriceLine(tooltip, itemId, modernSlot)
end

-- Legacy (every Classic flavor: Era/TBC/Mists)
local function onTooltipItem_Legacy(self)
    local itemId = tooltipItemId(self)
    if not itemId then return end
    noteItemName(itemId)
    -- Some Classic frames dispatch OnTooltipSetItem twice within ONE fill, which
    -- would append the price line twice. The stamp is cleared by OnTooltipCleared,
    -- which the client fires before every refill, so a genuine second hover of the
    -- same item still draws.
    --
    -- noteItemName is ABOVE the stamp on purpose, and stays there: the doubled call
    -- costs a GetLocale plus a peek for an item the index already holds (measured:
    -- no GetItemInfo), while moving it below would narrow the public id→name index
    -- the header at the foot of this file explains the reach of. Tidying it is the
    -- one change here that would cost something and look like it cost nothing.
    if itemId and self.bbbPricedItem == itemId then return end
    self.bbbPricedItem = itemId
    addPriceLine(self, itemId, legacySlot)
end

local function onTooltipCleared(self)
    stopItemAge(self)
    stopRefRetraction(self)
    stopRefWords(self)
    self.bbbPricedItem = nil
end

local function onTooltipHidden(self)
    stopItemAge(self)
    stopRefRetraction(self)
    stopRefWords(self)
end

local function hookTooltipLifecycle(tooltip)
    if type(tooltip) ~= "table" or type(tooltip.HookScript) ~= "function" then return end
    tooltip:HookScript("OnTooltipCleared", onTooltipCleared)
    tooltip:HookScript("OnHide", onTooltipHidden)
end

-- Name capture ONLY, for the frames the player is not reading. Retail's post-call
-- already covers them (ShoppingTooltipTemplate carries TooltipDataHandlerMixin);
-- on Classic they drive their own OnTooltipSetItem scripts, which this file hooked
-- nowhere — so the comparison coverage onTooltipItem_Modern's comment promises
-- existed on Retail and on no Classic flavor. The gap is real but narrow: those
-- frames show the player's own EQUIPPED items, which the inventory feeder never
-- enumerates (it walks carried and bank containers only), so an equipped item
-- reached the index only if it was hovered on the character sheet.
--
-- Deliberately not the priced handler: a price line must never appear on a frame
-- the player is not reading, and with no line to draw there is no need for the
-- bbbPricedItem stamp or its OnTooltipCleared partner. Being stateless is also why
-- the double dispatch is free — Classic's GameTooltip_ShowCompareItem calls
-- SetCompareItem twice per show, and RecordItemName returns at its peek for an id
-- it already holds.
local function onTooltipName_Legacy(self)
    noteItemName(tooltipItemId(self))
end

function BBB:InitTooltip()
    -- AceAddon calls OnInitialize once, but OnEnable can run again across a
    -- disable/enable, and a second registration doubles every line the hook draws.
    if self._tooltipInited then return end
    self._tooltipInited = true
    hookTooltipLifecycle(GameTooltip)
    hookTooltipLifecycle(ItemRefTooltip)
    if BBB.HAS_MODERN_TOOLTIP then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, onTooltipItem_Modern)
    else
        GameTooltip:HookScript("OnTooltipSetItem", onTooltipItem_Legacy)
        -- The slot-fill record behind legacy rule 3 (see legacySlot). GameTooltip
        -- only: ItemRefTooltip shows links, which never have a stack.
        installSlotFillHooks(GameTooltip)
        if ItemRefTooltip then
            ItemRefTooltip:HookScript("OnTooltipSetItem", onTooltipItem_Legacy)
        end
        -- Built by explicit append, never as an array literal: the embedded entry is
        -- a parentKey chain that resolves to nil on a client that lacks it, and a nil
        -- hole would silently truncate an ipairs walk at the first one. Each frame is
        -- feature-detected because the set is not identical across flavors.
        local nameOnly = {}
        nameOnly[#nameOnly + 1] = _G.ShoppingTooltip1
        nameOnly[#nameOnly + 1] = _G.ShoppingTooltip2
        nameOnly[#nameOnly + 1] = _G.ItemRefShoppingTooltip1
        nameOnly[#nameOnly + 1] = _G.ItemRefShoppingTooltip2
        -- THE TYPE at every depth, never the truthiness: `EmbeddedItemTooltip` is an
        -- ordinary global another addon can replace, and `embedded and
        -- embedded.ItemTooltip` reaches the index for every truthy value, where it
        -- raises and costs every hook below it. A table root does not make the
        -- parentKey under it a table either.
        local embedded = _G.EmbeddedItemTooltip
        local embeddedItem = type(embedded) == "table" and embedded.ItemTooltip or nil
        nameOnly[#nameOnly + 1] = type(embeddedItem) == "table" and embeddedItem.Tooltip
            or nil
        for _, frame in ipairs(nameOnly) do
            if type(frame) == "table" and frame.HookScript and frame.GetItem then
                frame:HookScript("OnTooltipSetItem", onTooltipName_Legacy)
            end
        end
    end
end
