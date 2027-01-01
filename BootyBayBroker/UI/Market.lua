-- The Market browser's model: every item an open price source prices, in arrays that only order and
-- filter. Each row on screen reads its own quote again when it is bound.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Resolved at call time: the UI files load before the locales.
local label = BBB.LocaleLabel

local floor = math.floor
local find, gsub, match, slice, byte = string.find, string.gsub, string.match, string.sub,
    string.byte

local M = {}   -- the model, its build and its mounts
local W = {}   -- the name warmer
local S = {}   -- the sort permutations
local P = {}   -- the provider's methods, copied onto each provider
local R = {}   -- the filters' fact reader

-- Read at each use, so `AppData.lua` can move a bound.
local function bound(value, shipped)
    return BBB.StoredBound(value, shipped)
end

-- ── Vocabulary ──────────────────────────────────────────────────────────────

-- Where a row's leading figure came from. A continuous delivery dates each row apart.
local DELIVERED, CONTINUOUS, SCAN, PEER = 1, 2, 3, 4
local SOURCE_NAMES = { "delivered", "continuous", "scan", "peer" }

local SORT_FIELD = { item = "name", buyout = "buyout", market = "market",
    auctions = "auctions", updated = "age", price = "price" }
local SORT_KEYS = { "item", "buyout", "market", "auctions", "updated", "price" }
-- Every column's order, in the order `S.prepare` makes them.
local PREP_FIELDS = { "auctions", "buyout", "market", "price", "age", "name" }

local RING_SIZE = 64
-- The rows a turn may walk when the client offers no clock.
local BULK_STEPS_PER_TURN = 4096
-- The moves one slice of the merge sort makes when the client offers no clock.
local SORT_MOVES_PER_SLICE = 4000
-- With a clock the counts above stand this many times over, so a clock that misreads still ends the
-- turn.
local CLOCKED_CEILING = 16
-- The turns one call may run inline on a client with no timer.
local INLINE_TURN_CAP = 4096
-- Any id answers which sources are open; this one is asked when the model holds no row.
local PROBE_ITEM = 25
-- An item's quality byte once its second read found nothing either: drawn plain.
local QUALITY_UNREAD = 255
-- An item key's units per class: a key below it names no class.
local CLASS_STEP = 16384
-- Bits 0 to 8: every quality ticked.
local QUALITY_ALL = 511
-- `M.facts` field values: a required level and an expansion the client did not give, then the
-- two-bit states.
local LEVEL_UNREAD, EXPAC_UNREAD = 255, 15
local UNKNOWN, NO, YES, UNREADABLE = 0, 1, 2, 3

-- ── The search fold ─────────────────────────────────────────────────────────
--
-- Shared with Watch's finder, so a name matches in both alike.
M.fold = UI.SearchFold

-- The name order's key: the name without accents, so Étoffe files under e. A name the strip changes
-- is keyed by the stripped form, a NUL, then the accented form, which still sorts correctly, byte
-- for byte, against names the strip leaves alone.
local COLLATE = {}
do
    local char = string.char
    local base = { "a", "a", "a", "a", "a", "a", "ae", "c", "e", "e", "e", "e", "i", "i", "i",
        "i", "d", "n", "o", "o", "o", "o", "o", false, "o", "u", "u", "u", "u", "y", "th", "ss" }
    for k = 1, 32 do
        if base[k] then
            COLLATE["\195" .. char(0x7F + k)] = base[k]
            COLLATE["\195" .. char(0x9F + k)] = base[k]
        end
    end
    COLLATE["\195\191"] = "y"
    COLLATE["\197\146"], COLLATE["\197\147"] = "oe", "oe"
end

function M.collate(folded)
    if not find(folded, "[\195\197]") then return nil end
    local key = gsub(folded, "[\195\197][\128-\191]", COLLATE)
    if key == folded then return nil end
    return key .. "\0" .. folded
end

-- ── The model ───────────────────────────────────────────────────────────────

-- The fields `BBB:PriceAgeText` reads, for a source's newest or oldest row.
local function newStamp()
    return { source = false, asOf = false, fromScan = false, fromPeer = false,
        peerFrom = false, fetchedAt = false }
end

-- One array set: the live model, or the build filling behind it. `false` is absent. `nameGen` is
-- `M.nameGen` when the name order was made. `trendAlone` counts rows with a sales or trend figure
-- but no auction count. `classKeys[class + 1]` lists each class's keys. `everyMinute` counts rows a
-- continuous source dates, whose words move every minute. `rowNewest` and `rowOldest` bound the
-- delivered rows' own stamps, whichever figure leads the row.
function M.newSet()
    return {
        n = 0, high = 0, nameGen = false,
        ids = {}, buyout = {}, market = {}, auctions = {}, age = {}, folded = {}, class = {},
        perm = {}, cut = {}, order = {},
        unpriced = 0, marketOnly = 0, marketOnlyBy = { 0, 0, 0, 0 },
        withMarket = 0, withAuctions = 0, withSold = 0, withTrend = 0, trendAlone = 0,
        keyRows = {}, classKeys = {}, classStale = false,
        everyMinute = 0, rowNewest = false, rowOldest = false,
        opened = false, openD = false, openS = false, openP = false,
        rows = { 0, 0, 0, 0 }, newest = { false, false, false, false },
        stamp = { newStamp(), newStamp(), newStamp(), newStamp() },
        oldest = { false, false, false, false },
        oldStamp = { newStamp(), newStamp(), newStamp(), newStamp() },
    }
end

M.live, M.next = M.newSet(), M.newSet()
M.scratch = {}
-- "idle" (never built, or released), "off" (the kill switch), "closed" (no source open),
-- "open" (a model swapped in) or "error" (a turn raised before any model stood).
M.state = "idle"
M.dirty = true
M.building, M.first, M.phase = false, false, 0
M.cursor, M.total = 1, 0
-- Counters: the model's swaps, closes and releases (`gen`), the names learned this session
-- (`nameGen`), and every change to the live set's orders (`permGen`).
M.gen, M.nameGen, M.permGen = 0, 0, 0
M.needKeys, M.keyAt = {}, 1
M.mounts = {}
M.changeFns = {}
M.hooked = setmetatable({}, { __mode = "k" })
M.registered = false
M.armed, M.inTurn, M.rearm, M.inlining = false, false, false, false
M.tickArmed, M.tickDue, M.tickGen = false, false, 0
M.hiddenAt = false
-- The idle release's own timer: the hide it was armed for, and its generation.
M.idleFor, M.idleGen = false, 0
M.sawClosed = false
M.t0, M.budget = false, 2
-- The warm-up: with the window open and no Market on screen, the build and the orders a
-- header click can ask for run in the same budgeted turns, so a first show finds them
-- standing. `warmOn` from the window's open (M.warm) until its close (M.cool) or a turn
-- finds it closed; `warming` while such a turn runs; `warmTooLarge` once an enumeration
-- listed a market past M.readyMost, which only a show builds.
M.warmOn, M.warming, M.warmTooLarge = false, false, false
-- What the enumeration of a warm-up that stood down answered, kept for the show; `n` is false while
-- none is held. Its ids stay in `M.scratch`.
M.held = { n = false, d = false, s = false, p = false, ls = false, lp = false, from = false }
-- The build's own CPU time in milliseconds, summed over its slices; false where no clock answers.
M.spent, M.sliceAt, M.buildMs = false, false, false
-- `meta` packs (((class + 1) * 256 + subclass) * 64 + slot) * 256 + quality + 1, under 2^30; a
-- class or a quality not read is 0. `keys` holds a name's order key only where it differs from its
-- fold.
M.names, M.folded, M.keys, M.meta, M.classless = {}, {}, {}, {}, {}
-- What Names.lua saved of an item the client has not named yet, folded: false where nothing.
M.saved = {}
-- Each item's filter facts, packed by `M.pack`; absent until its record is read.
M.facts = {}
-- Bumped when an item is classed after its row was counted, so every node's count and accept set is
-- made again.
M.keyGen = 0
-- Weak keys, so a tree the frames let go takes its entries with it.
M.nodeMemo = setmetatable({}, { __mode = "k" })
-- Marks the keys a tally has counted, so overlapping tuples count a key once.
M.seen, M.seenStamp = {}, 0
-- Phrases kept so a bind builds no string: the Updated phrases, the guildmate a peer phrase names,
-- and the compact sublines by figure word and phrase.
M.intern, M.internFrom = {}, {}
M.sublines = { {}, {} }
-- Kept so a wheel tick under a resting pointer builds no string again.
M.hovers, M.hoverN, M.bagLines = {}, 0, {}
M.slot = ""
-- One quote table per reader: a nil answer leaves the last item's values in it, so readers must not
-- share one.
M.BUILD, M.BIND, M.CHECK, M.HOVER = {}, {}, {}, {}
-- `stamp` and `oldest` are the provenance of a source's newest and oldest row, false where it holds
-- no dated row.
M.perSource = {
    delivered = { rows = 0, stamp = false, oldest = false },
    continuous = { rows = 0, stamp = false, oldest = false },
    scan = { rows = 0, stamp = false, oldest = false },
    peer = { rows = 0, stamp = false, oldest = false },
    marketOnly = 0, withMarket = 0, withAuctions = 0, withSold = 0, withTrend = 0,
    trendAlone = 0,
}
M.newestStamp = false
-- What the next swap's rows can lead from, before any row is read (`M.sourcesAhead`). Kept across a
-- release, so a rebuild plans by it until its own enumeration answers.
M.aheadKnown, M.aheadD, M.aheadS, M.aheadP, M.aheadDated = false, false, false, false, false
M.aheadFrom, M.aheadKey = false, false
-- The sources the last swap's rows led from, trusted while the enumeration still answers `ledKey`.
M.ledKey, M.ledFrom, M.ledD, M.ledC, M.ledS, M.ledP = false, false, false, false, false, false

-- One shared resolver reads `M.slot`, so a bind hands over an interned string without building a
-- closure.
M.slotText = function() return M.slot end

function M.draw(region, text)
    if type(region) ~= "table" or type(region.SetResolver) ~= "function" then return end
    M.slot = text or ""
    region:SetResolver(M.slotText)
    M.slot = ""
end

function M.frameNow()
    local clock = _G.GetTime
    if type(clock) ~= "function" then return nil end
    local ok, now = pcall(clock)
    if ok and type(now) == "number" and now == now then return now end
    return nil
end

function M.clockNow()
    local clock = _G.debugprofilestop
    if type(clock) ~= "function" then return nil end
    local ok, ms = pcall(clock)
    if ok and type(ms) == "number" and ms == ms then return ms end
    return nil
end

-- The clock is shared and any addon may restart it: one that went backwards ends the turn.
function M.over()
    if not M.t0 then return false end
    local now = M.clockNow()
    return now ~= nil and (now < M.t0 or now - M.t0 > M.budget)
end

function M.inCombat()
    local combat = _G.InCombatLockdown
    if type(combat) ~= "function" then return false end
    local ok, fighting = pcall(combat)
    return ok and fighting and true or false
end

function M.switchedOff()
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED == false
end

-- ── Mounts ──────────────────────────────────────────────────────────────────

function M.visible(list)
    if type(list) ~= "table" then return false end
    local probe = list.IsVisible
    if type(probe) ~= "function" then probe = list.IsShown end
    if type(probe) ~= "function" then return false end
    local ok, shown = pcall(probe, list)
    return ok and shown and true or false
end

function M.visibleProvider()
    local mounts = M.mounts
    for k = 1, #mounts do
        if M.visible(mounts[k].list) then return mounts[k] end
    end
    return nil
end

-- The lists that stand in a mount's table while they show (M.standIn: Deals and Starred): the model
-- keeps working, ticking and held behind them as behind the table.
M.standIns = {}
function M.anyVisible()
    if M.visibleProvider() ~= nil then return true end
    for k = 1, #M.standIns do
        if M.visible(M.standIns[k]) then return true end
    end
    return false
end

-- ── The warm-up ─────────────────────────────────────────────────────────────

function M.hostOpen()
    local shell = UI.ShellEnabled
    if type(shell) ~= "function" or not shell() then return false end
    local frame = type(UI.WindowFrame) == "function" and UI.WindowFrame() or nil
    return frame ~= nil and M.visible(frame)
end

-- The most rows a market may have to be made ready behind the open window, every column's order
-- with it: on Retail and WoW Forever past the idle release's floor, which lets it go once the
-- window has closed.
function M.readyMost()
    local most = bound(BBB.MARKET_RELEASE_MIN_ROWS, 8000) - 1
    if BBB.FIRST_OPEN ~= true then return most end
    return math.max(most, bound(BBB.MARKET_READY_MAX_ROWS, 20000))
end

-- A warm-up turn may run: one started, the kill switch on, a market it makes ready,
-- no fight on, its host still open. A fight holds the build where it stands until the
-- window's word at its end; a host found closed ends it until the next open starts one.
function M.warmAllowed()
    if not M.warmOn or M.switchedOff() or M.warmTooLarge or M.inCombat() then return false end
    if M.hostOpen() then return true end
    M.warmOn = false
    return false
end

function M.warmWork()
    if M.dirty or M.building then return true end
    return S.prepareOwed()
end

-- Called as the window opens, and when a fight it stood through ends.
function M.warm()
    M.warmOn = true
    if M.anyVisible() or not M.warmAllowed() then return false end
    -- So a source that moves during the warm-up is heard.
    M.register()
    if not M.building and (M.state == "idle" or M.state == "off" or M.state == "error") then
        M.dirty = true
    end
    return M.arm()
end

-- The window closed (its hide calls this through the frames): the warm-up ends with it.
-- A model no Market showed is kept as a shown one is, stamped hidden from here, so the
-- idle release (M.idleExpired, asked by a source's notice and by a show) lets it go, the
-- ids a warm-up holds for a show with it; one the window kept ready waits from this close.
-- Answers whether it stamped one.
function M.cool()
    local kept = M.warmOn and BBB.FIRST_OPEN == true and M.heldRows() <= M.readyMost()
    M.warmOn = false
    if M.anyVisible() then return false end
    if M.hiddenAt then
        if kept then M.hiddenAt = M.frameNow() or M.hiddenAt end
        M.armIdle()
        return false
    end
    if M.state == "idle" and not M.building and next(M.scratch) == nil then return false end
    M.hiddenAt = M.frameNow() or false
    M.armIdle()
    return M.hiddenAt ~= false
end

-- Never asks the client for an item or a filter's fact: those wait for a Market on screen.
function M.warmTurn()
    M.t0 = M.clockNow() or false
    M.budget = bound(BBB.MARKET_WORK_BUDGET_MS, 2)
    if M.dirty then
        M.phase0()
        M.requote()
    end
    if M.building then
        M.timedStep()
    else
        S.prepare()
    end
end

function M.notify(reason, provider, id)
    local fns = M.changeFns
    for k = 1, #fns do pcall(fns[k], reason, provider, id) end
end

-- `Refresh` also redraws a resting pointer's hover: the client fires no `OnEnter` for a row whose
-- figures moved under it.
function M.refreshVisible()
    local mounts = M.mounts
    for k = 1, #mounts do
        local list = mounts[k].list
        if M.visible(list) and type(list.Refresh) == "function" then
            pcall(list.Refresh, list)
        end
    end
end

-- A rebuild started behind a standing model: the rows on screen read their quotes again now.
function M.requote()
    if M.state ~= "open" then return end
    M.refreshVisible()
    M.notify("refresh")
end

function M.clearIntern()
    local intern, from = M.intern, M.internFrom
    for key in pairs(intern) do intern[key] = nil end
    for key in pairs(from) do from[key] = nil end
    for k = 1, 2 do
        local t = M.sublines[k]
        for key in pairs(t) do t[key] = nil end
    end
    local mounts = M.mounts
    for k = 1, #mounts do
        local fit = mounts[k].subFit
        for key in pairs(fit) do fit[key] = nil end
    end
    M.clearHovers()
    local bags = M.bagLines
    for key in pairs(bags) do bags[key] = nil end
end

function M.clearHovers()
    local hovers = M.hovers
    for key in pairs(hovers) do hovers[key] = nil end
    M.hoverN = 0
end

-- ── The working state of the first build ────────────────────────────────────

function M.showWorking(p)
    if p.workingShown then return end
    local model = p.working
    if type(model.progress) ~= "table" then model.progress = {} end
    model.progress.done, model.progress.total = M.cursor - 1, M.total
    p.workingShown = true
    pcall(p.list.SetState, p.list, "working", model)
end

function M.clearWorking(p)
    if not p.workingShown then return end
    p.workingShown = false
    pcall(p.list.SetState, p.list, nil)
end

function M.progressWorking()
    local done, total = M.cursor - 1, M.total
    local mounts = M.mounts
    for k = 1, #mounts do
        local p = mounts[k]
        if p.workingShown then
            local progress = p.working.progress
            progress.done, progress.total = done, total
            local view = p.list.stateView
            if type(view) == "table" and type(view.SetProgress) == "function" then
                pcall(view.SetProgress, view, done, total)
            end
        end
    end
    M.notify("progress")
end

-- ── The turn: ring names, the build slice, bulk names, under one clock ──────

-- A sort job alone is no work: it counts only while a mount waits for its order.
function M.workRemains()
    if M.dirty or M.building or M.sawClosed or W.landed then return true end
    if M.state == "open" and M.liveSortOwed() then return true end
    return W.hasWork() or R.hasWork() or W.followDue() or S.prepareOwed()
end

function M.runTurn()
    M.t0 = M.clockNow() or false
    local ms = bound(BBB.MARKET_WORK_BUDGET_MS, 2)
    if M.building and M.first and not M.inCombat() then
        ms = bound(BBB.MARKET_FIRST_BUILD_BUDGET_MS, 4)
    end
    M.budget = ms
    W.burst = false
    W.readsLeft = bound(BBB.MARKET_NAME_READS_PER_TURN, 400)
    W.asksLeft = bound(BBB.MARKET_NAME_REQUESTS_PER_TURN, 40)
    W.visits = 0
    if M.sawClosed then
        M.sawClosed = false
        M.validate()
    end
    if M.dirty then
        M.phase0()
        M.requote()
    end
    W.expire()
    W.ringPass()
    if M.building then M.timedStep() end
    if not M.building and M.state == "open" then S.continueLive() end
    W.bulkPass()
    R.pass()
    if W.landed then M.namesMoved() end
    W.followUp()
    if not M.building then S.prepare() end
end

-- A raise ends the build, but a model already standing keeps standing.
function M.fail()
    S.dropJob()
    M.disarmTick()
    M.building, M.phase, M.dirty = false, 0, false
    if M.first or M.state == "idle" then M.state = "error" end
    M.first = false
    M.forgetNames()
    local mounts = M.mounts
    for k = 1, #mounts do M.clearWorking(mounts[k]) end
    M.notify("error")
end

-- No follow-up outlives a close or a raise: the next swap rebuilds every view.
function M.forgetNames()
    W.followOwed = false
    local mounts = M.mounts
    for k = 1, #mounts do mounts[k].namesStale = false end
end

function M.turn()
    M.armed = false
    if M.inTurn then return end
    local shown = M.anyVisible()
    if not shown and not M.warmAllowed() then return end
    M.inTurn, M.warming = true, not shown
    local ok = pcall(shown and M.runTurn or M.warmTurn)
    M.inTurn, M.warming, M.t0 = false, false, false
    if not ok then M.fail() end
    local again = M.rearm
    M.rearm = false
    if M.anyVisible() then
        if again or M.workRemains() then M.arm() end
    elseif M.warmWork() then
        M.arm()
    end
end

-- For a client with no timer; the cap ends the call.
function M.inline()
    if M.inlining then return end
    M.inlining = true
    for _ = 1, INLINE_TURN_CAP do
        M.inTurn = true
        local ok = pcall(M.runTurn)
        M.inTurn, M.t0 = false, false
        if not ok then M.fail() end
        M.rearm = false
        if not (M.workRemains() and M.anyVisible()) then break end
    end
    M.inlining = false
end

function M.arm()
    if M.armed then return true end
    if M.inTurn then
        M.rearm = true
        return true
    end
    if M.inlining then return true end
    if not M.anyVisible() then
        -- A warm-up turn runs only on a timer, never inline.
        if not (M.warmWork() and M.warmAllowed()) then return false end
        M.armed = BBB.ClientAfter(0, M.turn) and true or false
        return M.armed
    end
    if BBB.ClientAfter(0, M.turn) then
        M.armed = true
        return true
    end
    M.inline()
    return true
end

-- ── The build ───────────────────────────────────────────────────────────────

function M.clearSet(set)
    set.n = 0
    set.unpriced, set.marketOnly, set.withMarket, set.withAuctions = 0, 0, 0, 0
    set.withLastSeen = false
    set.withSold, set.withTrend, set.trendAlone = 0, 0, 0
    set.opened, set.openD, set.openS, set.openP = false, false, false, false
    set.everyMinute, set.rowNewest, set.rowOldest = 0, false, false
    for code = 1, 4 do
        set.rows[code], set.newest[code], set.marketOnlyBy[code] = 0, false, 0
        set.oldest[code] = false
    end
    M.clearKeys(set)
    M.dropPerms(set)
end

function M.clearKeys(set)
    local rows = set.keyRows
    for key in pairs(rows) do rows[key] = nil end
    M.clearClassKeys(set)
    set.classStale = false
end

function M.clearClassKeys(set)
    for _, keys in pairs(set.classKeys) do
        for k = #keys, 1, -1 do keys[k] = nil end
    end
end

function M.dropPerms(set)
    for field in pairs(set.perm) do set.perm[field] = nil end
    for field in pairs(set.cut) do set.cut[field] = nil end
    local order = set.order
    for k = #order, 1, -1 do order[k] = nil end
    set.nameGen = false
    if set == M.live then M.permGen = M.permGen + 1 end
end

-- The cage and some pieces have no item-wide figure. Keep a single Browse row for their versions.
function M.includeRetail(n)
    M.retailItems = nil
    if type(BBB.RetailVariantItemIds) ~= "function" then return n end
    local ids, variants = M.scratch, {}
    local count = BBB:RetailVariantItemIds(variants)
    if not count or count == 0 then return n end
    local missing = {}
    for k = 1, count do missing[variants[k]] = true end
    for k = 1, n do
        if missing[ids[k]] then missing[ids[k]] = false end
    end
    for k = 1, count do
        if missing[variants[k]] then
            n = n + 1
            ids[n] = variants[k]
        end
    end
    M.retailItems = missing
    return n
end

-- Phase 0: the enumeration, in one go, then the build starts over the new ids.
function M.phase0()
    M.dirty, M.sawClosed = false, false
    if M.switchedOff() then return M.close("off") end
    if type(BBB.PricedItemIds) ~= "function" then return M.close("closed") end
    M.sliceAt = M.clockNow() or false
    local ok, n, openD, openS, openP, leadS, leadP, from = M.takeHeld()
    if not ok then
        ok, n, openD, openS, openP, leadS, leadP, from = pcall(BBB.PricedItemIds, BBB, M.scratch)
        if ok and (openD or openS) and type(n) == "number" then n = M.includeRetail(n) else M.retailItems = nil end
    end
    if not ok or type(n) ~= "number" then return M.close("closed") end
    -- A market too large to make ready is built only for a Market on screen.
    local large = n > M.readyMost()
    if M.warming and large then
        local held = M.held
        held.n, held.d, held.s, held.p = n, openD, openS, openP
        held.ls, held.lp, held.from = leadS, leadP, from
        return M.standDown()
    end
    M.warmTooLarge = large
    -- A scan that is open but leads no row is not planned for.
    M.aheadKnown, M.aheadD = true, openD == true
    M.aheadS, M.aheadP = openS == true and leadS ~= false, openP == true and leadP ~= false
    M.aheadFrom = openP == true and type(from) == "string" and from or false
    M.aheadDated = M.datedEdition()
    M.aheadKey = (M.aheadD and 1 or 0) + (openS == true and 2 or 0) + (openP == true and 4 or 0)
        + (M.aheadS and 8 or 0) + (M.aheadP and 16 or 0) + (M.aheadDated and 32 or 0)
    M.dropClosedSources(openD, openS, openP)
    if S.job ~= nil and S.job.set == M.next then S.dropJob() end
    M.clearSet(M.next)
    M.spent = M.sliceAt and 0 or false
    M.clockOut()
    M.total, M.cursor = n, 1
    M.building, M.phase, M.keyAt = true, 1, 1
    M.first = M.state ~= "open"
    W.expire(true)
    if M.first then
        local mounts = M.mounts
        for k = 1, #mounts do M.showWorking(mounts[k]) end
        M.notify("progress")
    end
    if n == 0 then M.timedStep() end
end

-- A warm-up's enumeration listed a market too large to make ready: the model stays as it
-- stood and marked, a build under way stops where it is, the ids wait in the scratch for
-- the show (M.held), and no warm-up runs again until a show's enumeration says the market
-- fits.
function M.standDown()
    M.warmTooLarge, M.dirty, M.sliceAt = true, true, false
    if not M.building then return end
    if S.job ~= nil and S.job.set == M.next then S.dropJob() end
    M.building, M.phase, M.first = false, 0, false
    local mounts = M.mounts
    for k = 1, #mounts do M.clearWorking(mounts[k]) end
end

-- The held enumeration, used once: `true`, then what `PricedItemIds` answered. False, so the caller
-- enumerates, when a probe reads other sources open: one can close by its own deadline with no
-- notice.
function M.takeHeld()
    local held = M.held
    local n = held.n
    if n == false or M.warming then return false end
    held.n = false
    local q = BBB:ItemPriceQuote(M.scratch[1] or PROBE_ITEM, M.CHECK)
    if q == nil or (q.deliveredOpen == true) ~= (held.d == true)
        or (q.scanOpen == true) ~= (held.s == true)
        or (q.peerOpen == true) ~= (held.p == true) then
        return false
    end
    return true, n, held.d, held.s, held.p, held.ls, held.lp, held.from
end

function M.timedStep()
    M.sliceAt = M.clockNow() or false
    M.buildStep()
    M.clockOut()
end

function M.clockOut()
    local at = M.sliceAt
    M.sliceAt = false
    if not at or not M.spent then return end
    local now = M.clockNow()
    if now ~= nil and now >= at then M.spent = M.spent + (now - at) end
end

-- `Enum.InventoryType` by the equip-location word `GetItemInfoInstant` answers.
M.INVTYPE = {
    [""] = 0, INVTYPE_NON_EQUIP_IGNORE = 0,
    INVTYPE_HEAD = 1, INVTYPE_NECK = 2, INVTYPE_SHOULDER = 3, INVTYPE_BODY = 4,
    INVTYPE_CHEST = 5, INVTYPE_WAIST = 6, INVTYPE_LEGS = 7, INVTYPE_FEET = 8,
    INVTYPE_WRIST = 9, INVTYPE_HAND = 10, INVTYPE_FINGER = 11, INVTYPE_TRINKET = 12,
    INVTYPE_WEAPON = 13, INVTYPE_SHIELD = 14, INVTYPE_RANGED = 15, INVTYPE_CLOAK = 16,
    INVTYPE_2HWEAPON = 17, INVTYPE_BAG = 18, INVTYPE_TABARD = 19, INVTYPE_ROBE = 20,
    INVTYPE_WEAPONMAINHAND = 21, INVTYPE_WEAPONOFFHAND = 22, INVTYPE_HOLDABLE = 23,
    INVTYPE_AMMO = 24, INVTYPE_THROWN = 25, INVTYPE_RANGEDRIGHT = 26, INVTYPE_QUIVER = 27,
    INVTYPE_RELIC = 28, INVTYPE_PROFESSION_TOOL = 29, INVTYPE_PROFESSION_GEAR = 30,
    INVTYPE_EQUIPABLESPELL_OFFENSIVE = 31, INVTYPE_EQUIPABLESPELL_UTILITY = 32,
    INVTYPE_EQUIPABLESPELL_DEFENSIVE = 33, INVTYPE_EQUIPABLESPELL_WEAPON = 34,
}

-- Read at first sight, so the category counts are exact at the swap; quality waits for the name.
function W.instantClass(id)
    local ns = _G.C_Item
    local read = type(ns) == "table" and ns.GetItemInfoInstant or nil
    if type(read) ~= "function" then read = _G.GetItemInfoInstant end
    if type(read) ~= "function" then return nil end
    local ok, itemID, _, _, equipLoc, _, classID, subclassID = pcall(read, id)
    if not ok or itemID == nil or type(classID) ~= "number" or classID < 0
        or classID ~= floor(classID) or classID > 254 then
        return nil
    end
    if type(subclassID) ~= "number" or subclassID < 0 or subclassID > 255
        or subclassID ~= floor(subclassID) then
        subclassID = 0
    end
    local slot = M.INVTYPE[equipLoc]
    if slot == nil then slot = W.inventoryType(id) end
    return classID, subclassID, slot
end

function W.inventoryType(id)
    local ns = _G.C_Item
    local read = type(ns) == "table" and ns.GetItemInventoryTypeByID or nil
    if type(read) ~= "function" then return 0 end
    local ok, slot = pcall(read, id)
    if ok and type(slot) == "number" and slot >= 0 and slot < 64 and slot == floor(slot) then
        return slot
    end
    return 0
end

-- An item's key, ((class + 1) * 256 + subclass) * 64 + slot, or false while its class is not read.
function M.keyOf(meta)
    if meta == nil or meta < CLASS_STEP * 256 then return false end
    return floor(meta / 256)
end

function M.classOf(key)
    return floor(key / CLASS_STEP) - 1
end

function M.subOf(key)
    return floor(key / 64) % 256
end

function M.slotOf(key)
    return key % 64
end

function M.noteClass(id)
    local meta = M.meta[id]
    if M.keyOf(meta) or M.classless[id] then return end
    local class, sub, slot = W.instantClass(id)
    if class == nil then
        M.classless[id] = true
        return
    end
    M.meta[id] = (((class + 1) * 256 + sub) * 64 + slot) * 256 + (meta or 0) % 256
end

function M.positive(cell)
    return type(cell) == "number" and cell > 0
end

function M.addRow(set, id, q)
    local n = set.n + 1
    set.n = n
    if n > set.high then set.high = n end
    local buyout, market = q.buyout, q.market
    set.ids[n] = id
    set.folded[n] = M.folded[id] or false
    set.buyout[n] = buyout or false
    set.market[n] = market or false
    set.auctions[n] = q.auctions or false
    if market then set.withMarket = set.withMarket + 1 end
    if q.auctions then set.withAuctions = set.withAuctions + 1 end
    local sold = M.positive(q.soldPerDayHigh)
    local trend = M.positive(q.trend1d) or M.positive(q.trend3d) or M.positive(q.trend7d)
    if sold then set.withSold = set.withSold + 1 end
    if trend then set.withTrend = set.withTrend + 1 end
    if (sold or trend) and not q.auctions then set.trendAlone = set.trendAlone + 1 end
    if q.lastSeen then set.withLastSeen = true end
    local stamp = BBB:QuoteFigureStamp(q, not buyout and not market and q.lastSeen and "row" or nil)
    set.age[n] = stamp and -stamp or false
    local code
    if q.fromPeer then
        code = PEER
    elseif q.fromScan then
        code = SCAN
    elseif q.source == "continuous" then
        code = CONTINUOUS
    else
        code = DELIVERED
    end
    set.rows[code] = set.rows[code] + 1
    if not buyout and market then
        set.marketOnly = set.marketOnly + 1
        set.marketOnlyBy[code] = set.marketOnlyBy[code] + 1
    end
    if stamp then
        local newest, oldest = set.newest[code], set.oldest[code]
        if not newest or stamp > newest then
            set.newest[code] = stamp
            M.copyStamp(set.stamp[code], q)
        end
        if not oldest or stamp < oldest then
            set.oldest[code] = stamp
            M.copyStamp(set.oldStamp[code], q)
        end
    end
    if q.source == "continuous" or q.rowSource == "continuous" then
        set.everyMinute = set.everyMinute + 1
    elseif q.rowSource == "delivered" then
        local at = q.rowAsOf or q.fetchedAt
        if at then
            if not set.rowNewest or at > set.rowNewest then set.rowNewest = at end
            if not set.rowOldest or at < set.rowOldest then set.rowOldest = at end
        end
    end
    M.noteClass(id)
    local key = M.keyOf(M.meta[id])
    set.class[n] = key
    if key then
        local rows = set.keyRows
        rows[key] = (rows[key] or 0) + 1
    end
end

function M.copyStamp(st, q)
    st.source, st.asOf, st.fetchedAt = q.source, q.asOf or false, q.fetchedAt or false
    st.fromScan, st.fromPeer, st.peerFrom = q.fromScan, q.fromPeer, q.peerFrom or false
end

-- Phase 1: one quote per id. True once every id is read. A nil quote means every source closed
-- mid-build.
function M.quoteSlice()
    local set, scratch, total = M.next, M.scratch, M.total
    local perTurn = bound(BBB.MARKET_ROWS_PER_TURN, 256)
    if M.t0 then perTurn = perTurn * CLOCKED_CEILING end
    local done = 0
    while M.cursor <= total do
        if done >= perTurn then break end
        if M.t0 and done > 0 and done % 32 == 0 and M.over() then break end
        local id = scratch[M.cursor]
        local q = BBB:ItemPriceQuote(id, M.BUILD)
        if q == nil then
            M.close("closed")
            return false
        end
        if not set.opened then
            set.opened = true
            set.openD, set.openS, set.openP = q.deliveredOpen, q.scanOpen, q.peerOpen
        end
        M.cursor = M.cursor + 1
        done = done + 1
        if q.buyout or q.market or M.pastListing(q) or M.retailItems and M.retailItems[id] ~= nil then
            M.addRow(set, id, q)
        else
            set.unpriced = set.unpriced + 1
        end
    end
    if M.first and done > 0 then M.progressWorking() end
    return M.cursor > total
end

-- The fields the mounts sort by, so each has its order at the swap.
function M.collectKeys()
    local keys = M.needKeys
    for k = #keys, 1, -1 do keys[k] = nil end
    local mounts = M.mounts
    for k = 1, #mounts do
        local field = mounts[k].sortField
        local known = false
        for j = 1, #keys do if keys[j] == field then known = true end end
        if not known then keys[#keys + 1] = field end
    end
    if #keys == 0 then keys[1] = "auctions" end
end

function M.buildStep()
    -- A small set's order and the swap cannot be cut short by the budget, so each starts a turn of
    -- its own.
    local clocked = M.t0 and M.total > 0
    if M.phase == 1 then
        if not M.quoteSlice() then return end
        if not M.building then return end
        M.phase, M.keyAt = 2, 1
        M.collectKeys()
        if clocked then return end
    end
    if M.phase == 2 then
        local keys, set, sorted = M.needKeys, M.next, false
        while M.keyAt <= #keys do
            if set.perm[keys[M.keyAt]] == nil then
                if clocked and sorted then return end
                sorted = true
            end
            if not S.ensure(set, keys[M.keyAt], true) then return end
            M.keyAt = M.keyAt + 1
        end
        if clocked and sorted then return end
        -- The sources are asked again before the swap: none open closes the model, and one that
        -- opened or closed since the first row starts the build over.
        local q = BBB:ItemPriceQuote(set.n > 0 and set.ids[1] or PROBE_ITEM, M.CHECK)
        if q == nil then return M.close("closed") end
        if not set.opened then
            set.opened = true
            set.openD, set.openS, set.openP = q.deliveredOpen, q.scanOpen, q.peerOpen
        elseif q.deliveredOpen ~= set.openD or q.scanOpen ~= set.openS
            or q.peerOpen ~= set.openP then
            M.dirty = true
            return
        end
        M.swap()
    end
end

-- ── Keeping the player's place ──────────────────────────────────────────────

function M.anchor(p)
    p.anchorId, p.held = false, false
    local list = p.list
    if type(list.Provider) ~= "function" or list:Provider() ~= p then return end
    local first = list:VisibleRange()
    if type(first) == "number" and first >= 1 then p.anchorId = P.idFor(p, first) or false end
    local ok, selection = pcall(list.Selection, list)
    if ok and type(selection) == "table" and #selection > 0 then p.held = selection end
end

-- Rebuilds a view in its own order without moving what the player sees: the selected row keeps its
-- place on screen, else the first visible item stays first.
function M.redoInPlace(p)
    local list = p.list
    if not M.visible(list) then return M.rebuildView(p) end
    local keepId, slot = nil, 0
    if type(list.Provider) == "function" and list:Provider() == p then
        local first, last = list:VisibleRange()
        if type(first) == "number" and first >= 1 and type(last) == "number" then
            for index = first, last do
                local id = P.idFor(p, index)
                if id ~= nil then
                    local ok, picked = pcall(list.IsSelected, list, id)
                    if ok and picked then
                        keepId, slot = id, index - first
                        break
                    end
                end
            end
            if keepId == nil then keepId = P.idFor(p, first) end
        end
    end
    M.rebuildView(p)
    local at = keepId ~= nil and P.indexOfId(p, keepId) or nil
    if at then
        pcall(list.ScrollTo, list, at - slot)
    else
        pcall(list.Refresh, list)
    end
    M.notify("names")
end

function M.holds(id)
    local live = M.live
    if M.state ~= "open" then return false end
    local ids = live.ids
    for i = 1, live.n do
        if ids[i] == id then return true end
    end
    return false
end

-- Hands the list the same provider, so it sets its filter and sort again, then returns the player
-- to the place `M.anchor` took. A selected item that left the data is dropped and reported.
function M.restore(p)
    local list = p.list
    if type(list.Provider) ~= "function" or list:Provider() ~= p then return end
    pcall(list.SetProvider, list, p)
    local anchorId = p.anchorId
    if anchorId and P.indexOfId(p, anchorId) then pcall(list.ScrollToId, list, anchorId) end
    local held = p.held
    p.anchorId, p.held = false, false
    if not held then return end
    local kept, gone = {}, nil
    for k = 1, #held do
        if M.holds(held[k]) then kept[#kept + 1] = held[k] else gone = gone or held[k] end
    end
    if gone ~= nil then
        pcall(list.SetSelection, list, kept)
        M.notify("gone", p, gone)
    end
end

function M.fillPerSource()
    local live, open = M.live, M.state == "open"
    local newest, at = false, false
    for code = 1, 4 do
        local entry = M.perSource[SOURCE_NAMES[code]]
        local stamp = open and live.newest[code] or false
        entry.rows = open and live.rows[code] or 0
        entry.stamp = stamp and live.stamp[code] or false
        entry.oldest = (open and live.oldest[code]) and live.oldStamp[code] or false
        if stamp and (not at or stamp > at) then newest, at = live.stamp[code], stamp end
    end
    local per = M.perSource
    per.marketOnly = open and live.marketOnly or 0
    per.withMarket = open and live.withMarket or 0
    per.withLastSeen = open and live.withLastSeen or false
    per.withAuctions = open and live.withAuctions or 0
    per.withSold = open and live.withSold or 0
    per.withTrend = open and live.withTrend or 0
    per.trendAlone = open and live.trendAlone or 0
    M.newestStamp = newest
end

-- Run before the rebuild, so that until its swap no count or stamp names a source that closed.
function M.dropClosedSources(openD, openS, openP)
    local live, open = M.live, M.state == "open"
    local newest, at, marketOnly = false, false, 0
    for code = 1, 4 do
        local entry = M.perSource[SOURCE_NAMES[code]]
        local still = openP
        if code <= CONTINUOUS then still = openD elseif code == SCAN then still = openS end
        if not still then
            entry.rows, entry.stamp, entry.oldest = 0, false, false
        elseif open and entry.rows > 0 then
            marketOnly = marketOnly + live.marketOnlyBy[code]
        end
        local stamp = entry.stamp and live.newest[code] or false
        if stamp and (not at or stamp > at) then newest, at = entry.stamp, stamp end
    end
    M.perSource.marketOnly = marketOnly
    M.newestStamp = newest
end

-- The edition says this before any row is read: only on WoW Forever does the delivery date each row
-- apart, and only there has the player's own sweep no time limit.
function M.datedEdition()
    local read = BBB.GetGameVersion
    if type(read) ~= "function" then return false end
    local ok, version = pcall(read, BBB)
    return ok and version == "forever"
end

-- Whether the next rows can lead from a finite delivery, a continuous one, the player's own scan or
-- a guildmate's, whether that scan has no time limit, and the guildmate's name or false. Nil before
-- any enumeration answered.
function M.sourcesAhead()
    if not M.aheadKnown then return nil end
    local dated, from = M.aheadDated, M.aheadFrom
    local d, c, sweep, peer
    if M.ledKey == M.aheadKey and M.ledFrom == from then
        d, c, sweep, peer = M.ledD, M.ledC, M.ledS, M.ledP
    else
        d, c = M.aheadD and not dated, M.aheadD and dated
        sweep, peer = M.aheadS, M.aheadP
    end
    return d, c, sweep, peer, sweep and dated, peer and from or false
end

function M.swap()
    M.clockOut()
    M.buildMs = M.spent
    local mounts = M.mounts
    -- An empty view keeps the place a release took.
    for k = 1, #mounts do
        local p = mounts[k]
        if p.viewN > 0 or not p.anchorId then M.anchor(p) end
    end
    local old = M.live
    if S.job ~= nil and S.job.set == old then S.dropJob() end
    S.vals, S.ids = S.NONE, S.NONE
    M.live, M.next = M.next, old
    M.dropPerms(old)
    local live = M.live
    -- A large set is let go rather than kept for the next build to refill.
    if live.n >= bound(BBB.MARKET_RELEASE_MIN_ROWS, 8000) then M.next = M.newSet() end
    for i = live.n + 1, live.high do
        live.ids[i], live.buyout[i], live.market[i] = nil, nil, nil
        live.auctions[i], live.age[i], live.folded[i], live.class[i] = nil, nil, nil, nil
    end
    live.high = live.n
    if live.classStale then M.recountKeys(live) else M.indexKeys(live) end
    local order = live.order
    for k = #order, 1, -1 do order[k] = nil end
    for k = 1, #M.needKeys do order[k] = M.needKeys[k] end
    M.gen = M.gen + 1
    M.state = "open"
    M.building, M.phase, M.first = false, 0, false
    M.clearIntern()
    M.fillPerSource()
    M.ledKey, M.ledFrom = M.aheadKey, M.aheadFrom
    M.ledD, M.ledC = live.rows[DELIVERED] > 0, live.rows[CONTINUOUS] > 0
    M.ledS, M.ledP = live.rows[SCAN] > 0, live.rows[PEER] > 0
    W.countsDirty = true
    -- The ring holds rows bound before the swap; the restore queues those on screen again.
    W.clearRing()
    for k = 1, #mounts do
        local p = mounts[k]
        M.rebuildView(p)
        M.clearWorking(p)
        M.noteReading(p)
    end
    for k = 1, #mounts do M.restore(mounts[k]) end
    if W.namesPending() > 0 then W.resetBulk() end
    -- Names that landed after the build read them leave its name order owed.
    if M.nameOrderStale() and M.wanted("name") then W.followOwed = true end
    M.notify("swap")
    if M.anyVisible() then M.armTick() end
end

function M.close(state)
    S.dropJob()
    M.disarmTick()
    M.building, M.phase, M.first, M.dirty = false, 0, false, false
    M.held.n = false
    M.state = state
    M.live.n, M.next.n = 0, 0
    M.dropPerms(M.live)
    M.dropPerms(M.next)
    M.gen = M.gen + 1
    M.clearIntern()
    M.fillPerSource()
    M.forgetNames()
    W.clearRing()
    W.countsDirty = true
    local mounts = M.mounts
    for k = 1, #mounts do
        local p = mounts[k]
        M.anchor(p)
        M.rebuildView(p)
        M.clearWorking(p)
        local held = p.held
        p.anchorId, p.held = false, false
        if held then
            pcall(p.list.SetSelection, p.list, {})
            M.notify("gone", p, held[1])
        end
        pcall(p.list.Refresh, p.list)
    end
    M.notify("closed")
end

-- Drops everything a re-open can rebuild. Each mount's place is taken first, and the next swap
-- returns the player to it.
function M.release()
    local mounts = M.mounts
    for k = 1, #mounts do
        local p = mounts[k]
        if p.viewN > 0 then M.anchor(p) end
    end
    S.dropJob()
    S.nameJob = S.newNameJob()
    M.disarmTick()
    M.live, M.next = M.newSet(), M.newSet()
    M.scratch, M.retailItems = {}, nil
    M.names, M.folded, M.keys, M.meta, M.classless = {}, {}, {}, {}, {}
    M.saved, M.facts = {}, {}
    M.seen = {}
    M.clearIntern()
    S.tmp = {}
    S.vals, S.ids = S.NONE, S.NONE
    W.release()
    R.release()
    M.state, M.dirty = "idle", true
    M.building, M.phase, M.first = false, 0, false
    M.gen = M.gen + 1
    M.hiddenAt, M.held.n = false, false
    M.fillPerSource()
    for k = 1, #mounts do
        local p = mounts[k]
        p.view, p.viewN, p.viewHigh, p.viewGen = {}, 0, 0, -1
        p.unread, p.unreadN, p.unreadAt, p.preN, p.readDone = {}, 0, 1, 0, 0
        p.recheck, p.recheckN, p.recheckAt = {}, 0, 1
        M.noteReading(p)
    end
    M.notify("released")
end

-- Rows the model holds: a closed one zeroes its counts and keeps its columns, so the high mark,
-- with the ids a warm-up listed and holds for a show (the scratch).
function M.heldRows()
    return math.max(M.live.n, M.live.high, M.next.high, #M.scratch)
end

-- Only a model this large is released; a smaller one is kept for the session, and on Retail and
-- WoW Forever one the open window makes ready until that window closes.
function M.idleExpired()
    if not M.hiddenAt then return false end
    local now = M.frameNow()
    if now == nil then return false end
    local rows = M.heldRows()
    if now - M.hiddenAt < bound(BBB.MARKET_IDLE_RELEASE_SECONDS, 300)
        or rows < bound(BBB.MARKET_RELEASE_MIN_ROWS, 8000) then
        return false
    end
    return not (M.warmOn and BBB.FIRST_OPEN == true and rows <= M.readyMost() and M.hostOpen())
end

-- On Retail and WoW Forever, one timer for each hide. A wake before its time (a test draining every
-- timer) does nothing and arms nothing.
function M.armIdle()
    if BBB.FIRST_OPEN ~= true or not M.hiddenAt or M.idleFor == M.hiddenAt then return end
    if M.heldRows() < bound(BBB.MARKET_RELEASE_MIN_ROWS, 8000) then return end
    local now = M.frameNow()
    if now == nil then return end
    local wait = bound(BBB.MARKET_IDLE_RELEASE_SECONDS, 300) - (now - M.hiddenAt)
    local gen = M.idleGen + 1
    if BBB.ClientAfter(math.max(wait, 0) + 1, function()
        if gen == M.idleGen then M.idleWake() end
    end) then
        M.idleGen, M.idleFor = gen, M.hiddenAt
    end
end

function M.idleWake()
    M.idleFor = false
    if M.anyVisible() or M.hostOpen() then return end
    if M.idleExpired() then M.release() end
end

-- ── Triggers ────────────────────────────────────────────────────────────────

-- Only marks and arms: never the enumeration inside a listener, because a ruleset change notifies
-- before it settles.
function M.trigger()
    M.clearIntern()
    M.held.n = false
    if not M.anyVisible() then
        if M.idleExpired() then M.release() end
        M.dirty = true
        M.arm()
        return
    end
    M.dirty = true
    M.arm()
end

M.onSourcesChanged = function() M.trigger() end

function M.register()
    if M.registered then return end
    M.registered = true
    if type(BBB.RegisterPriceSourcesListener) == "function" then
        pcall(BBB.RegisterPriceSourcesListener, BBB, M.onSourcesChanged)
    end
    -- Loaded after this file, so asked at the first attach.
    if type(BBB.RegisterScanSnapshotListener) == "function" then
        pcall(BBB.RegisterScanSnapshotListener, BBB, M.onSourcesChanged)
    end
    -- What the Deals judge a scan's goods by comes after its prices, on WoW Forever.
    if type(BBB.RegisterScanLevelsListener) == "function" then
        pcall(BBB.RegisterScanLevelsListener, BBB, M.onSourcesChanged)
    end
end

-- Compares which sources one quote finds open with those the model was built on. Only "ok" leaves
-- the caller a plain repaint.
function M.validate()
    if M.switchedOff() then
        if M.state ~= "off" or M.building then M.close("off") end
        return "off"
    end
    if not M.building and (M.state == "idle" or M.state == "error" or M.state == "off") then
        M.dirty = true
        if M.anyVisible() then
            M.phase0()
            M.arm()
        end
        return "dirty"
    end
    local live = M.live
    local probe = live.n > 0 and live.ids[1] or PROBE_ITEM
    local q = BBB:ItemPriceQuote(probe, M.CHECK)
    if q == nil then
        if M.state ~= "closed" or M.building then M.close("closed") end
        return "closed"
    end
    if M.state == "closed" and not M.building then
        M.trigger()
        return "dirty"
    end
    local set = nil
    if M.building and M.next.opened then
        set = M.next
    elseif not M.building then
        set = live
    end
    if set ~= nil and (q.deliveredOpen ~= set.openD or q.scanOpen ~= set.openS
        or q.peerOpen ~= set.openP) then
        M.trigger()
        return "dirty"
    end
    return M.dirty and "dirty" or "ok"
end

-- A build paused while hidden resumes, unless a source opened or closed since.
function M.onShown(p)
    if not M.visible(p.list) then return end
    -- Ids a warm-up holds are this show's to use, so they hold off the idle release.
    if M.held.n == false and M.idleExpired() then M.release() end
    -- A hover built before the hide names the age it had then.
    if M.hiddenAt then M.clearHovers() end
    M.hiddenAt = false
    if M.switchedOff() then
        if M.state ~= "off" then M.close("off") end
        return
    end
    if M.dirty or (not M.building and (M.state == "idle" or M.state == "off"
        or M.state == "error")) then
        M.phase0()
        M.requote()
    elseif M.building and M.next.opened then
        local q = BBB:ItemPriceQuote(M.scratch[1] or PROBE_ITEM, M.CHECK)
        local set = M.next
        if q == nil or q.deliveredOpen ~= set.openD or q.scanOpen ~= set.openS
            or q.peerOpen ~= set.openP then
            M.phase0()
            M.requote()
        end
    end
    -- A mount that joins a first build shows the working state too, never its empty one.
    if M.building and M.first then M.showWorking(p) end
    -- Names landed while it was hidden: its search is redone now, its name order at the next
    -- follow-up.
    if M.state == "open" then
        if p.sortField == "name" and M.nameOrderStale() then W.followOwed = true end
        if p.namesStale then M.redoInPlace(p) end
    end
    if M.workRemains() then M.arm() end
    if M.state == "open" then M.armTick() end
end

function M.onHidden()
    if M.anyVisible() then return end
    M.hiddenAt = M.frameNow() or false
    W.forgetAsks()
    M.armIdle()
end

-- ── The age tick ────────────────────────────────────────────────────────────
--
-- Fires when the earliest phrase the model draws changes. A source with more than one stamp ticks
-- once a minute, since the changes between its newest and oldest are not known. A timer cannot be
-- cancelled, so each arm carries a generation, and a wake whose generation was overtaken does
-- nothing.

-- Seconds until `stamp`'s words next change, or nil.
function M.rungIn(stamp, now)
    if not stamp or type(now) ~= "number" or type(BBB.ScanAgeChangesAt) ~= "function" then
        return nil
    end
    local ok, at = pcall(BBB.ScanAgeChangesAt, BBB, stamp)
    if ok and type(at) == "number" and at > now then return at - now end
    return nil
end

function M.armTick()
    if M.state ~= "open" or M.live.n == 0 then return end
    local live = M.live
    local coarse = bound(UI.SOURCE_AGE_COARSE_SECONDS, 60)
    local now = BBB:ServerNow()
    local delay = live.everyMinute > 0 and coarse or nil
    for code = 1, 4 do
        if code ~= CONTINUOUS and live.rows[code] > 0 then
            local due = coarse
            if live.newest[code] == live.oldest[code] then due = M.rungIn(live.newest[code], now) end
            if due and (delay == nil or due < delay) then delay = due end
        end
    end
    local due = coarse
    if live.rowNewest == live.rowOldest then due = M.rungIn(live.rowNewest, now) end
    if due and (delay == nil or due < delay) then delay = due end
    local tokenDue = M.tokenAt and M.rungIn(M.tokenAt, now)
    if tokenDue and (delay == nil or tokenDue < delay) then delay = tokenDue end
    if delay == nil then return end
    local frame = M.frameNow()
    if M.tickArmed then
        local armed = M.tickDue
        if not (frame and armed) or frame + delay >= armed - 0.5 then return end
    end
    local gen = M.tickGen + 1
    if BBB.ClientAfter(delay, function() if gen == M.tickGen then M.tick() end end) then
        M.tickGen = gen
        M.tickArmed = true
        M.tickDue = frame and frame + delay or false
    end
end

function M.disarmTick()
    M.tickGen = M.tickGen + 1
    M.tickArmed, M.tickDue = false, false
end

-- A wake before its time (a test draining every timer) does nothing and arms nothing.
M.tick = function()
    M.tickArmed = false
    local now, due = M.frameNow(), M.tickDue
    if now and due and now < due - 0.5 then return end
    M.tickDue = false
    -- Cleared even with no Market on screen, so no phrase outlives its minute.
    M.clearIntern()
    if M.state ~= "open" or not M.anyVisible() then return end
    W.expire()
    M.refreshVisible()
    M.notify("tick")
    M.armTick()
    if M.workRemains() then M.arm() end
end

-- ── The Updated phrase, interned ────────────────────────────────────────────

local SOURCE_CODE = { delivered = DELIVERED, continuous = CONTINUOUS, scan = SCAN, peer = PEER }

-- Last seen is dated separately and never occupies the min buyout or market value column.
function M.pastListing(q)
    return q ~= nil and q.lastSeen ~= nil and q.notListed == true and type(q.rowAsOf) == "number"
        and type(BBB.RetailVariantName) == "function" and not q.buyout and not q.market
end

-- The bare phrase, since the column header or the subline already says what the age dates. The key
-- holds what the phrase reads: the source, own scan or not, which stamp and the whole minutes. A
-- guildmate's name is checked apart.
function M.phraseFor(q)
    local source = q.source
    local code = SOURCE_CODE[source]
    if code == nil then return nil end
    local stamp, basis = q.asOf, 1
    if stamp == nil and source == "delivered" then stamp, basis = q.fetchedAt, 2 end
    if stamp == nil then basis = 0 end
    local minutes = -1
    local now = BBB:ServerNow()
    if type(stamp) == "number" and type(now) == "number" and stamp <= now then
        minutes = floor((now - stamp) / 60)
    end
    local key = ((code * 2 + (q.fromScan and 1 or 0)) * 4 + basis) * 8589934592 + minutes + 1
    local phrase = M.intern[key]
    if phrase ~= nil and (code ~= PEER or M.internFrom[key] == q.peerFrom) then
        return phrase or nil
    end
    phrase = BBB:PriceAgeText(q, nil, true, true)
    if type(phrase) ~= "string" or phrase == "" then phrase = false end
    M.intern[key] = phrase
    if code == PEER then M.internFrom[key] = q.peerFrom end
    return phrase or nil
end

-- Rows a day old or more are drawn in quieter ink, so they show at a glance.
M.AGED_SECONDS = 86400

function M.aged(q)
    local stamp = q.asOf
    if stamp == nil and q.source == "delivered" then stamp = q.fetchedAt end
    local now = BBB:ServerNow()
    if type(stamp) ~= "number" or type(now) ~= "number" then return true end
    return now - stamp >= M.AGED_SECONDS
end

function M.sublineFor(which, phrase)
    local memo = M.sublines[which]
    local held = memo[phrase or ""]
    if held ~= nil then return held end
    local word
    if which == 1 then
        word = label("UI_SOURCE_MIN_BUYOUT", "min buyout")
    else
        word = label("UI_SOURCE_MARKET", "market value")
    end
    local text = word
    if phrase then text = BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", word, phrase) end
    memo[phrase or ""] = text
    return text
end

-- ── The permutations ────────────────────────────────────────────────────────
--
-- One ascending order per field and set, absent values last, ties by item id: a total order, so
-- `table.sort` and the sliced sort answer the same permutation. Descending reads the present block
-- backwards, then the absent block.

-- The comparator's arrays, reset to `S.NONE` after each use so that no released set stays
-- reachable.
S.NONE = {}
S.vals, S.ids = S.NONE, S.NONE
S.tmp = {}
S.job = nil
S.before = function(a, b)
    local va, vb = S.vals[a], S.vals[b]
    if va == vb then return S.ids[a] < S.ids[b] end
    if va == false then return false end
    if vb == false then return true end
    return va < vb
end

function S.foldedAt(set, i)
    local dense = set.folded
    local f = dense[i]
    if f then return f end
    f = M.folded[set.ids[i]]
    if f == nil then return false end
    dense[i] = f
    return f
end

function S.keyAt(set, i)
    local f = S.foldedAt(set, i)
    if not f then return false end
    return M.keys[set.ids[i]] or f
end

function S.values(set, field, into)
    if field == "buyout" or field == "market" or field == "auctions" or field == "age" then
        return set[field]
    end
    local n = set.n
    if field == "name" then
        local keyAt = S.keyAt
        for i = 1, n do into[i] = keyAt(set, i) end
    else
        local buyout, market = set.buyout, set.market
        for i = 1, n do
            local v = buyout[i]
            if v == false then v = market[i] end
            into[i] = v
        end
    end
    return into
end

-- `nameGen`: `M.nameGen` when the name order's values were read.
function S.finish(set, field, perm, nameGen)
    local vals, n = S.vals, set.n
    local cut = n + 1
    while cut > 1 and vals[perm[cut - 1]] == false do cut = cut - 1 end
    S.vals, S.ids = S.NONE, S.NONE
    set.perm[field], set.cut[field] = perm, cut
    if field == "name" then
        set.nameGen = nameGen
        -- Names that landed while it was made are owed another.
        if set == M.live and nameGen ~= M.nameGen then W.followOwed = true end
    end
    if set == M.live then M.permGen = M.permGen + 1 end
    if set == M.live then M.remember(field) end
end

-- A set too large for `S.prepares` keeps two orders, or as many as its mounts read.
function M.remember(field)
    local order = M.live.order
    for k = #order, 1, -1 do
        if order[k] == field then table.remove(order, k) end
    end
    order[#order + 1] = field
    if S.prepares(M.live) then return end
    while #order > 2 do
        local dropped = false
        for k = 1, #order - 1 do
            local candidate = order[k]
            local used = false
            local mounts = M.mounts
            for j = 1, #mounts do
                if mounts[j].sortField == candidate or mounts[j].orderField == candidate then
                    used = true
                end
            end
            if not used then
                table.remove(order, k)
                M.live.perm[candidate], M.live.cut[candidate] = nil, nil
                dropped = true
                break
            end
        end
        if not dropped then break end
    end
end

function S.start(set, field)
    S.dropJob()
    local n = set.n
    local perm = {}
    for p = 1, n do perm[p] = p end
    local vals = set[field]
    if field == "name" or field == "price" then vals = S.values(set, field, {}) end
    S.job = { set = set, field = field, n = n, vals = vals, src = perm, dst = {},
        stage = 1, lo = 1, width = 32, merging = false, i = 0, j = 0, k = 0, mid = 0, hi = 0,
        nameGen = M.nameGen }
end

-- The name re-sort. Names landing reorder a name sort, so it is made again in slices while the old
-- order stays on screen as `staleName`. It starts from the old order, which is nearly sorted, so
-- the insertion runs are cheap. Its arrays rotate with the set's, so a steady state allocates
-- nothing.
function S.newNameJob()
    return { field = "name", set = false, n = 0, src = {}, dst = {}, vals = {},
        stage = 0, lo = 1, width = 32, merging = false, i = 0, j = 0, k = 0, mid = 0, hi = 0,
        nameGen = 0, result = false }
end
S.nameJob = S.newNameJob()

function S.startName(set)
    S.dropJob()
    local perm, cut = set.perm, set.cut
    perm.staleName, cut.staleName = perm.name, cut.name
    perm.name, cut.name = nil, nil
    local order = set.order
    for k = #order, 1, -1 do
        if order[k] == "name" then table.remove(order, k) end
    end
    local mounts = M.mounts
    for k = 1, #mounts do
        if mounts[k].orderField == "name" then mounts[k].orderField = "staleName" end
    end
    local job = S.nameJob
    job.set, job.n, job.nameGen, job.result = set, set.n, M.nameGen, false
    job.stage, job.lo, job.width, job.merging = 0, 1, 32, false
    job.i, job.j, job.k, job.mid, job.hi = 0, 0, 0, 0, 0
    S.job = job
    M.permGen = M.permGen + 1
end

-- The replaced order becomes the next re-sort's scratch while names still arrive.
function S.recycle(set, job)
    local spare = rawequal(job.result, job.src) and job.dst or job.src
    local old = set.perm.staleName
    set.perm.staleName, set.cut.staleName = nil, nil
    job.set, job.result = false, false
    if set.nameGen == M.nameGen and W.namesPending() == 0 then
        job.src, job.dst, job.vals = {}, {}, {}
        return
    end
    job.src, job.dst = spare, old or {}
end

-- Every job ends here. A re-sort dropped before its order stood puts the old one back.
function S.dropJob()
    local job = S.job
    S.job = nil
    S.vals, S.ids = S.NONE, S.NONE
    if job == nil or job ~= S.nameJob then return end
    local set = job.set
    job.set, job.result = false, false
    if not set then return end
    local perm, cut = set.perm, set.cut
    if perm.name == nil and perm.staleName ~= nil then
        perm.name, cut.name = perm.staleName, cut.staleName
        perm.staleName, cut.staleName = nil, nil
        local mounts = M.mounts
        for k = 1, #mounts do
            if mounts[k].orderField == "staleName" then mounts[k].orderField = "name" end
        end
    end
end

-- One slice of a bottom-up merge sort: insertion runs of 32 rows, then merges of doubling width.
-- True when the order is complete.
function S.step(job)
    S.vals, S.ids = job.vals, job.set.ids
    local before, n = S.before, job.n
    local clocked = M.t0 and true or false
    local limit = clocked and SORT_MOVES_PER_SLICE * CLOCKED_CEILING or SORT_MOVES_PER_SLICE
    local moves = 0
    local src, dst = job.src, job.dst
    if job.stage == 0 then
        local set = job.set
        local prior, vals, keyAt = set.perm.staleName, job.vals, S.keyAt
        while job.lo <= n do
            if moves >= limit or (clocked and moves > 0 and moves % 256 == 0 and M.over()) then
                return false
            end
            local p = job.lo
            src[p] = prior and prior[p] or p
            vals[p] = keyAt(set, p)
            job.lo = p + 1
            moves = moves + 1
        end
        job.stage, job.lo = 1, 1
    end
    if job.stage == 1 then
        while job.lo <= n do
            if moves >= limit or (clocked and moves > 0 and M.over()) then return false end
            local lo = job.lo
            local hi = lo + 31
            if hi > n then hi = n end
            for a = lo + 1, hi do
                local v = src[a]
                local b = a - 1
                while b >= lo and before(v, src[b]) do
                    src[b + 1] = src[b]
                    b = b - 1
                end
                src[b + 1] = v
            end
            moves = moves + (hi - lo + 1)
            job.lo = hi + 1
        end
        job.stage, job.lo, job.width = 2, 1, 32
    end
    while job.width < n do
        local width = job.width
        while job.lo <= n do
            if not job.merging then
                if moves >= limit or (clocked and moves > 0 and M.over()) then return false end
                local lo = job.lo
                local mid = lo + width - 1
                if mid > n then mid = n end
                local hi = lo + 2 * width - 1
                if hi > n then hi = n end
                job.i, job.j, job.k, job.mid, job.hi, job.merging = lo, mid + 1, lo, mid, hi, true
            end
            local i, j, k, mid, hi = job.i, job.j, job.k, job.mid, job.hi
            while k <= hi do
                if i <= mid and (j > hi or not before(src[j], src[i])) then
                    dst[k] = src[i]
                    i = i + 1
                else
                    dst[k] = src[j]
                    j = j + 1
                end
                k = k + 1
                moves = moves + 1
                if k <= hi and (moves >= limit
                    or (clocked and moves % 256 == 0 and M.over())) then
                    job.i, job.j, job.k = i, j, k
                    return false
                end
            end
            job.merging = false
            job.lo = hi + 1
        end
        src, dst = dst, src
        job.src, job.dst = src, dst
        job.width, job.lo = width * 2, 1
    end
    job.result = src
    return true
end

-- Made at once where the set is small, else carried across turns while the previous order stays on
-- screen; `stepNow` spends the turn's budget on it. True when the order stands.
function S.ensure(set, field, stepNow)
    if set.perm[field] ~= nil then return true end
    local job = S.job
    if job ~= nil and job.set == set and job.field == field then
        if not stepNow or not S.step(job) then return false end
        S.job = nil
        S.vals, S.ids = job.vals, set.ids
        S.finish(set, field, job.result, job.nameGen)
        if job == S.nameJob then S.recycle(set, job) end
        return true
    end
    if set.n <= bound(BBB.MARKET_SYNC_SORT_ROWS, 4000) then
        local perm = {}
        for p = 1, set.n do perm[p] = p end
        S.vals, S.ids = S.values(set, field, S.tmp), set.ids
        table.sort(perm, S.before)
        S.finish(set, field, perm, M.nameGen)
        return true
    end
    -- The build's order goes first, and a live order a mount waits for is finished before another
    -- starts, so mounts never restart each other's job.
    if job ~= nil and set == M.live and (job.set ~= set or M.wanted(job.field)) then
        return false
    end
    S.start(set, field)
    if not stepNow then
        M.arm()
        return false
    end
    return S.ensure(set, field, true)
end

function M.liveSortOwed()
    local mounts = M.mounts
    for k = 1, #mounts do
        local p = mounts[k]
        if p.orderField ~= p.sortField then return true end
    end
    return false
end

-- ── Orders made ahead ───────────────────────────────────────────────────────
--
-- On a set small enough (M.readyMost), every column's order is
-- made in turns no mount's own work needs, so a first header click finds it standing:
-- one order a field, at most six a set, gone with the set at a swap, a close or a
-- release. Always by the slicer under the turn's clock (the same total order table.sort
-- answers). The name order waits until no row's name is still to come, and is made again
-- when names landed after it while no mount reads it.

function S.prepares(set)
    return set == M.live and M.state == "open" and set.n > 0 and set.n <= M.readyMost()
end

function S.nextPrep()
    local live = M.live
    if not S.prepares(live) then return nil end
    local perm = live.perm
    for k = 1, #PREP_FIELDS do
        local field = PREP_FIELDS[k]
        if field ~= "name" then
            if perm[field] == nil then return field end
        elseif (perm.name == nil or (live.nameGen ~= M.nameGen and not M.reads("name")))
            and perm.staleName == nil and W.namesPending() == 0 then
            return field
        end
    end
    return nil
end

function M.reads(field)
    local mounts = M.mounts
    for k = 1, #mounts do
        if mounts[k].sortField == field or mounts[k].orderField == field then return true end
    end
    return false
end

-- True only where `S.prepare` can act, so no turn is armed for work it would refuse.
function S.prepareOwed()
    if M.inlining or M.building or M.liveSortOwed() then return false end
    local job = S.job
    if job ~= nil and job.prep and job.set == M.live then return true end
    return job == nil and S.nextPrep() ~= nil
end

function S.prepare()
    if M.inlining or M.building or M.state ~= "open" or M.liveSortOwed() then return end
    if M.t0 and M.over() then return end
    local live, job = M.live, S.job
    if job == nil then
        local field = S.nextPrep()
        if field == nil then return end
        -- No mount reads this name order, and names landed after it was made.
        if field == "name" then live.perm.name, live.cut.name = nil, nil end
        S.start(live, field)
        job = S.job
        job.prep = true
    elseif not job.prep or job.set ~= live then
        return
    end
    S.ensure(live, job.field, true)
end

function M.wanted(field)
    local mounts = M.mounts
    for k = 1, #mounts do
        if mounts[k].sortField == field then return true end
    end
    return false
end

-- A name order made again keeps the player's place; a new order lands where the header click left
-- the list.
function M.redraw(field)
    local mounts = M.mounts
    for k = 1, #mounts do
        local p = mounts[k]
        if p.sortField == field and p.orderField ~= p.sortField then
            if p.orderField == "staleName" then
                M.redoInPlace(p)
            else
                M.rebuildView(p)
                if M.visible(p.list) then
                    pcall(p.list.Refresh, p.list)
                    M.notify("names")
                end
            end
        end
    end
end

-- The job is stepped first: a mount that waits behind it must not end the pass before that.
function S.continueLive()
    local live = M.live
    local job = S.job
    if job ~= nil and job.set == live then
        if not M.wanted(job.field) then
            -- No mount waits for this order any more, so it is finished as one made ahead.
            if job ~= S.nameJob and S.prepares(live) then job.prep = true else S.dropJob() end
        elseif S.ensure(live, job.field, true) then
            M.redraw(job.field)
        else
            return
        end
    end
    local mounts = M.mounts
    for k = 1, #mounts do
        local p = mounts[k]
        if p.orderField ~= p.sortField and S.ensure(live, p.sortField, true) then
            M.redraw(p.sortField)
        end
    end
end

-- ── Views ───────────────────────────────────────────────────────────────────

function M.filtering(p)
    return p.linkId or p.node or p.text ~= "" or p.fOn
end

-- An item may be classed after its row was read, so a late key is written back to the column.
function S.classAt(set, i)
    local key = set.class[i]
    if key then return key end
    key = M.keyOf(M.meta[set.ids[i]])
    if key then set.class[i] = key end
    return key
end

-- ── Nodes: the client's category tuples over the item keys ──────────────────
--
-- A node's `filters` holds { classID, subClassID, inventoryType } tuples, a nil field matching
-- anything. An item is under the node when one tuple matches its key.

function M.indexKeys(set)
    M.clearClassKeys(set)
    local byClass = set.classKeys
    for key in pairs(set.keyRows) do
        local top = floor(key / CLASS_STEP)
        local keys = byClass[top]
        if keys == nil then
            keys = {}
            byClass[top] = keys
        end
        keys[#keys + 1] = key
    end
end

function M.recountKeys(set)
    local rows, classAt = set.keyRows, S.classAt
    for key in pairs(rows) do rows[key] = nil end
    for i = 1, set.n do
        local key = classAt(set, i)
        if key then rows[key] = (rows[key] or 0) + 1 end
    end
    set.classStale = false
    M.indexKeys(set)
end

function M.memoOf(node)
    local e = M.nodeMemo[node]
    if e == nil then
        e = { count = 0, countGen = -1, countKeys = -1, accept = {}, acceptGen = -1,
            acceptKeys = -1 }
        M.nodeMemo[node] = e
    end
    return e
end

-- The rows under every live key one of `node`'s tuples matches; the keys are marked in `accept`
-- where one is given.
function M.tally(node, accept)
    local filters = node.filters
    if type(filters) ~= "table" then return 0 end
    local live = M.live
    local rows, byClass, seen = live.keyRows, live.classKeys, M.seen
    local stamp = M.seenStamp + 1
    M.seenStamp = stamp
    local total = 0
    for t = 1, #filters do
        local tuple = filters[t]
        local class = type(tuple) == "table" and tuple.classID or nil
        local keys = type(class) == "number" and byClass[class + 1] or nil
        if keys ~= nil then
            local sub, slot = tuple.subClassID, tuple.inventoryType
            for k = 1, #keys do
                local key = keys[k]
                if seen[key] ~= stamp and (sub == nil or floor(key / 64) % 256 == sub)
                    and (slot == nil or key % 64 == slot) then
                    seen[key] = stamp
                    total = total + (rows[key] or 0)
                    if accept then accept[key] = true end
                end
            end
        end
    end
    return total
end

-- The rows the model holds under `node`, whatever the search.
function M.countFor(node)
    if type(node) ~= "table" or M.state ~= "open" or M.switchedOff() then return 0 end
    local live = M.live
    if live.classStale then M.recountKeys(live) end
    local e = M.memoOf(node)
    if e.countGen ~= M.gen or e.countKeys ~= M.keyGen then
        e.count = M.tally(node)
        e.countGen, e.countKeys = M.gen, M.keyGen
    end
    return e.count
end

-- `node`'s accept set, shared by every mount that holds the node and refilled in place when the
-- model or the keys move.
function M.compile(node)
    local live = M.live
    if live.classStale then M.recountKeys(live) end
    local e = M.memoOf(node)
    local accept = e.accept
    if e.acceptGen ~= M.gen or e.acceptKeys ~= M.keyGen then
        for key in pairs(accept) do accept[key] = nil end
        e.count = M.tally(node, accept)
        e.countGen, e.countKeys = M.gen, M.keyGen
        e.acceptGen, e.acceptKeys = M.gen, M.keyGen
    end
    return accept
end

-- The sort's order, else the one the view stood in while that is made, else the set's own.
function M.permFor(p, previous)
    local set = M.live
    local field = p.sortField
    if set.perm[field] == nil and not S.ensure(set, field, false) then
        field = previous
        if not field or set.perm[field] == nil then
            p.orderField = false
            return nil, set.n + 1
        end
    end
    p.orderField = field
    return set.perm[field], set.cut[field]
end

-- Whether the new search only narrows the one the view was built with, so its own rows are enough
-- to read. Landing names can only add matches, and they mark the view stale.
function M.narrows(p)
    local text = p.text
    return text ~= "" and p.builtText ~= "" and not (p.digitsId or p.linkId or p.namesStale)
        and not (p.exact or p.builtExact or p.fOn) and p.builtF == p.fGen
        and p.node == p.builtNode
        and p.viewGen == M.gen and p.builtPerm == M.permGen
        and p.builtOrder == p.orderField and p.builtDir == p.sortDir
        and find(text, p.builtText, 1, true) ~= nil
end

-- A name saved in an earlier session, for the search alone: the item stays asked of the client,
-- whose answer brings its quality too.
function M.savedFold(id)
    local folded = M.saved[id]
    if folded == nil then
        local name = type(BBB.SavedItemName) == "function" and BBB:SavedItemName(id) or nil
        folded = name ~= nil and M.fold(name) or false
        M.saved[id] = folded
    end
    return folded
end

-- The first row the words name whole, moved to the view's top and its place in the order kept
-- (`wholeAt`), so the view can be narrowed from itself (M.putBack).
function M.liftWhole(p, n, text)
    local view, live = p.view, M.live
    local ids, dense, byId = live.ids, live.folded, M.folded
    for k = 1, n do
        local i = view[k]
        local id = ids[i]
        if (dense[i] or byId[id] or M.saved[id]) == text then
            for j = k, 2, -1 do view[j] = view[j - 1] end
            view[1] = i
            p.wholeId, p.wholeAt = id, k
            return
        end
    end
end

function M.putBack(p)
    local view, at = p.view, p.wholeAt
    local first = view[1]
    for k = 1, at - 1 do view[k] = view[k + 1] end
    view[at] = first
    p.wholeId, p.wholeAt = false, false
end

-- Whether an item is named exactly `words`: a name this session read, or a saved one.
function M.knows(words)
    local want = type(words) == "string" and M.fold(words) or ""
    if want == "" then return false end
    for _, folded in pairs(M.folded) do
        if folded == want then return true end
    end
    if type(BBB.SavedItemNameIds) ~= "function" or type(BBB.SavedItemName) ~= "function" then
        return false
    end
    local ids = {}
    for k = 1, BBB:SavedItemNameIds(ids) do
        local name = BBB:SavedItemName(ids[k])
        -- The fold shortens a name by its accents alone.
        local over = name ~= nil and #name - #want or -1
        if (over == 0 or over > 0 and over <= #want and find(name, "[\128-\255]"))
            and M.fold(name) == want then
            return true
        end
    end
    return false
end

-- A row with no name yet matches no text. A row whose filter fact is not read yet is left out and
-- kept in `p.unread`, which the reader walks from the top. One decided by an answer an event made
-- stale keeps that answer and is kept in `p.recheck`. The loop visits every row, so its tests are
-- written inline. With `p.lift` the item the words name whole comes first (M.liftWhole).
function M.rebuildView(p)
    if R.moved > 0 then R.markStale() end
    local view, n = p.view, 0
    local set = M.live
    local previous = p.orderField
    p.orderField = p.sortField
    local text, exact = p.text, p.exact
    local linkId, node, fOn = p.linkId, p.node, p.fOn
    local searchOnly = text ~= "" and not (linkId or node or fOn)
    local pre, un, rn = 0, 0, 0
    if M.state == "open" and set.n > 0 then
        local perm, cut = M.permFor(p, previous)
        local ids, dense, byId = set.ids, set.folded, M.folded
        local saved = p.lift and text ~= "" and W.namesPending() > 0 and M.savedFold or nil
        if M.narrows(p) then
            if p.wholeAt then M.putBack(p) end
            for k = 1, p.viewN do
                local i = view[k]
                local f = dense[i]
                if not f then
                    f = byId[ids[i]]
                    if f then dense[i] = f elseif saved then f = saved(ids[i]) end
                end
                if f and find(f, text, 1, true) then
                    n = n + 1
                    view[n] = i
                end
            end
        else
            local total = set.n
            local desc = perm ~= nil and p.sortDir == "desc"
            local mode = 1
            if searchOnly then mode = 2 elseif M.filtering(p) then mode = 3 end
            local digitsId, classCol, classAt = p.digitsId, set.class, S.classAt
            local accept = node and M.compile(node) or false
            p.accept = accept
            local pf, unread, admit, facts, metas, failed = p.f, p.unread, M.admit, M.facts,
                M.meta, W.failed
            local stale, recheck, cleared = R.stale, p.recheck, R.cleared
            local current = (fOn and pf.expansion) and M.expansionNow() or nil
            local fast, levels, lo, hi, qPass = p.fFast, p.fLevels, p.fLo, p.fHi, p.qPass
            local unreadLevel = LEVEL_UNREAD * 1048576
            for k = 1, total do
                local i
                if perm == nil then
                    i = k
                elseif desc and k < cut then
                    i = perm[cut - k]
                else
                    i = perm[k]
                end
                local kept = true
                if mode == 2 then
                    local f = dense[i]
                    if not f then
                        f = byId[ids[i]]
                        if f then dense[i] = f elseif saved then f = saved(ids[i]) end
                    end
                    if exact then
                        kept = f == text
                    else
                        kept = (f and find(f, text, 1, true)) or (digitsId and ids[i] == digitsId)
                    end
                elseif mode == 3 then
                    if linkId then
                        kept = ids[i] == linkId
                    else
                        if accept then
                            kept = accept[classCol[i] or classAt(set, i)] and true or false
                        end
                        if kept and text ~= "" and not (digitsId and ids[i] == digitsId) then
                            local f = dense[i]
                            if not f then
                                f = byId[ids[i]]
                                if f then dense[i] = f elseif saved then f = saved(ids[i]) end
                            end
                            if exact then
                                kept = f == text
                            else
                                kept = f and find(f, text, 1, true) and true or false
                            end
                        end
                        if kept and fOn then
                            pre = pre + 1
                            local id = ids[i]
                            local verdict
                            if fast then
                                local meta = metas[id]
                                if meta ~= nil and not qPass[meta % 256] then
                                    verdict = 0
                                elseif not levels then
                                    verdict = 1
                                else
                                    local known = facts[id]
                                    if known == nil then
                                        verdict = 2
                                    elseif known >= unreadLevel then
                                        verdict = 3
                                    elseif known >= lo and known < hi then
                                        verdict = 1
                                    else
                                        verdict = 0
                                    end
                                end
                            else
                                verdict = admit(pf, metas[id], facts[id], current)
                                local mark = stale[id]
                                if mark ~= nil and verdict ~= 2 and admit(pf, metas[id],
                                    cleared(facts[id], mark), current) == 2 then
                                    rn = rn + 1
                                    recheck[rn] = i
                                end
                            end
                            if verdict ~= 1 then
                                kept = false
                                if verdict == 2 and not failed[id] then
                                    un = un + 1
                                    unread[un] = i
                                end
                            end
                        end
                    end
                end
                if kept then
                    n = n + 1
                    view[n] = i
                end
            end
        end
    end
    for k = n + 1, p.viewHigh do view[k] = nil end
    p.wholeId, p.wholeAt = false, false
    if p.lift and text ~= "" and not linkId then M.liftWhole(p, n, text) end
    local unread, recheck = p.unread, p.recheck
    for k = un + 1, p.unreadN do unread[k] = nil end
    for k = rn + 1, p.recheckN do recheck[k] = nil end
    p.viewN, p.viewHigh, p.viewGen = n, n, M.gen
    p.unreadN, p.unreadAt, p.readDone = un, 1, 0
    p.recheckN, p.recheckAt = rn, 1
    p.preN = fOn and pre or n
    p.builtText = (text ~= "" and not linkId) and text or ""
    p.builtExact, p.builtF = exact, p.fGen
    p.builtNode = node
    p.builtPerm, p.builtOrder, p.builtDir = M.permGen, p.orderField, p.sortDir
    p.namesStale = false
    -- The new view's unnamed rows go first in line.
    if M.visible(p.list) and W.namesPending() > 0 then
        W.resetBulk()
        if W.hasWork() then M.arm() end
    end
    if (un > 0 or rn > 0) and M.visible(p.list) then M.arm() end
    M.noteReading(p)
end

-- ── The provider (UI.List's contract) ───────────────────────────────────────

function P.count(self)
    if M.switchedOff() or M.state ~= "open" then return 0 end
    return self.viewN
end

function P.idFor(self, index)
    local i = self.view[index]
    if i == nil then return nil end
    return M.live.ids[i]
end

function P.indexOfId(self, id)
    local view, ids = self.view, M.live.ids
    for k = 1, self.viewN do
        if ids[view[k]] == id then return k end
    end
    return nil
end

-- Runs for every row on screen, so it builds no string. A nil quote draws every figure as missing
-- and closes the model on the next turn.
function P.bind(self, row, index)
    W.burst = false
    local i = self.view[index]
    if i == nil then return end
    local id = M.live.ids[i]
    local cells = row.cells
    if id == nil or type(cells) ~= "table" then return end
    local name = M.names[id]
    local cell = cells.item
    if cell ~= nil and type(cell.BindItem) == "function" then
        local meta = M.meta[id] or 0
        local low = meta % 256
        -- The quality could not be read when the name landed: read once more here.
        if low == 0 and name ~= nil then
            low = W.qualityByte(id)
            if low == 0 then low = QUALITY_UNREAD end
            M.meta[id] = meta + low
            if M.qualityRead(low) then M.arm() end
        end
        cell:BindItem(id, name, (low > 0 and low < QUALITY_UNREAD) and low - 1 or nil)
    end
    if name == nil then W.want(id) end
    local q = BBB:ItemPriceQuote(id, M.BIND)
    local buyout, market, auctions = nil, nil, nil
    if q == nil then
        M.sawClosed = true
        M.arm()
    else
        buyout, market, auctions = q.buyout, q.market, q.auctions
    end
    cell = cells.buyout
    if cell ~= nil and type(cell.BindCopper) == "function" then cell:BindCopper(buyout) end
    cell = cells.market
    if cell ~= nil and type(cell.BindCopper) == "function" then cell:BindCopper(market) end
    cell = cells.price
    if cell ~= nil and type(cell.BindCopper) == "function" then cell:BindCopper(buyout or market) end
    cell = cells.auctions
    if cell ~= nil and type(cell.BindCount) == "function" then cell:BindCount(auctions) end
    local updated, sub = cells.updated, row.subline
    if updated ~= nil or sub ~= nil then
        local phrase = q ~= nil and M.phraseFor(q) or nil
        local past = M.pastListing(q)
        if past then
            local age = BBB:PriceAgeText(q, "row", true, true)
            if age then phrase = BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s",
                label("MARKET_LABEL_LAST_SEEN", "Last seen"), age) end
        end
        local ink = nil
        if BBB.FIRST_OPEN == true then
            ink = (q == nil or M.aged(q)) and "text.low" or "text.mid"
            if sub ~= nil and type(row.SetSublineInk) == "function" then row:SetSublineInk(ink) end
        end
        if updated ~= nil then
            M.draw(updated, phrase)
            if ink ~= nil and type(updated.SetInk) == "function" then updated:SetInk(ink) end
        end
        if sub ~= nil then
            local which = buyout and 1 or (market and 2) or nil
            if which then
                M.drawSubline(self, sub, which, phrase)
            elseif past then
                M.draw(sub, phrase)
            elseif q and M.retailItems and M.retailItems[id] ~= nil then
                M.draw(sub, label("PREF_TOOLTIP_VARIANTS_LABEL", "Variants"))
            else
                M.draw(sub, nil)
            end
        end
    end
end

-- Where the figure's word and the phrase do not both fit, the phrase stands alone: it is the row's
-- only attribution. Each text is measured once per mount and room.
function M.drawSubline(p, region, which, phrase)
    local text = M.sublineFor(which, phrase)
    local room = p.subRoom
    if not room or phrase == nil or type(UI.TextWidth) ~= "function" then
        return M.draw(region, text)
    end
    local fitted = p.subFit[text]
    if fitted == nil then
        M.draw(region, text)
        fitted = UI.TextWidth(region, 0) <= room and text or phrase
        p.subFit[text] = fitted
        if fitted == text then return end
    end
    M.draw(region, fitted)
end

-- The room the frames give a mount's subline; nil or 0 for no limit.
function M.sublineWidth(p, width)
    if type(p) ~= "table" or type(p.subFit) ~= "table" then return false end
    if type(width) ~= "number" or width ~= width or width <= 0 then width = false end
    if p.subRoom == width then return true end
    p.subRoom = width
    local fit = p.subFit
    for key in pairs(fit) do fit[key] = nil end
    local list = p.list
    if M.visible(list) and type(list.Invalidate) == "function" then pcall(list.Invalidate, list) end
    return true
end

-- Idempotent: the list sets its sort and filter again at every hand-back.
function P.sort(self, key, dir)
    local field = SORT_FIELD[key]
    if field == nil then return false end
    dir = dir == "desc" and "desc" or "asc"
    if self.sortKey == key and self.sortDir == dir and self.viewGen == M.gen
        and not self.namesStale then
        return true
    end
    self.sortKey, self.sortDir, self.sortField = key, dir, field
    M.rebuildView(self)
    return true
end

-- Words in quotes ask for the whole name, as both auction houses read them.
function P.setFilter(self, text)
    text = type(text) == "string" and match(text, "^%s*(.-)%s*$") or ""
    if text == self.rawText and self.viewGen == M.gen and not self.namesStale then return true end
    self.rawText = text
    -- 226 is a curly quote's first byte and 157 the closing one's last: only then is the house
    -- asked.
    local curly = byte(text, 1) == 226 or byte(text, -1) == 157
    local whole = M.dequote(text, curly and M.curlyQuotes())
    self.exact = whole ~= nil and whole ~= ""
    if whole ~= nil then text = whole end
    self.text = text ~= "" and M.fold(text) or ""
    local digits = not self.exact and (match(text, "^(%d+)$") or match(text, "|Hitem:(%d+)"))
    self.digitsId = digits and tonumber(digits) or false
    local linked = match(text, "|Hitem:(%d+)")
    if linked then M.seedName(tonumber(linked)) end
    M.rebuildView(self)
    return true
end

-- ── The player's filters ────────────────────────────────────────────────────
--
-- The running client's own auction house filters, held per mount in `p.f` and applied to rows
-- already held, never by an auction query.

-- An item's facts in one number under 2^28: required level (8 bits), item level (10), expansion
-- (4), then usable, uncollected and upgrade (2 each).
function M.pack(level, ilvl, expac, usable, uncollected, upgrade)
    return ((((level * 1024 + ilvl) * 16 + expac) * 4 + usable) * 4 + uncollected) * 4 + upgrade
end

M.QBIT = { [0] = 1, 2, 4, 8, 16, 32, 64, 128, 256 }

-- 1 listed; 0 a fact fails it; 2 a fact is not read yet; 3 the client cannot say one. A failing
-- fact outranks an unread one. A quality not read yet passes, until M.qualityRead.
function M.admit(f, meta, facts, current)
    local low = (meta or 0) % 256
    if low > 0 and low <= 9 then
        local quality = low - 1
        if quality < f.rarity then return 0 end
        local set = f.qualities
        if set ~= QUALITY_ALL and floor(set / M.QBIT[quality]) % 2 == 0 then return 0 end
    end
    local min, max = f.minLevel, f.maxLevel
    local levels = min > 0 or max > 0
    if not (levels or f.expansion or f.usable or f.uncollected or f.upgrades) then return 1 end
    if facts == nil then return 2 end
    local verdict = 1
    if levels then
        local level = floor(facts / 1048576)
        if level == LEVEL_UNREAD then
            verdict = 3
        elseif level < min or (max > 0 and level > max) then
            return 0
        end
    end
    if f.expansion then
        local expac = floor(facts / 64) % 16
        if expac == EXPAC_UNREAD or current == nil then
            verdict = 3
        elseif expac ~= current then
            return 0
        end
    end
    for pick = 1, 3 do
        local state = nil
        if pick == 1 and f.usable then
            state = floor(facts / 16) % 4
        elseif pick == 2 and f.uncollected then
            state = floor(facts / 4) % 4
        elseif pick == 3 and f.upgrades then
            state = facts % 4
        end
        if state == NO then
            return 0
        elseif state == UNREADABLE then
            verdict = 3
        elseif state == UNKNOWN and verdict == 1 then
            verdict = 2
        end
    end
    return verdict
end

-- The realm's expansion, else the client's, else the account's; nil where none answers. Which of
-- them the house's own filter compares with is not known.
function M.expansionNow()
    local level = M.wholeLevel(_G.GetServerExpansionLevel)
    if level == nil then level = M.wholeLevel(_G.LE_EXPANSION_LEVEL_CURRENT) end
    if level == nil then level = M.wholeLevel(_G.GetExpansionLevel) end
    return level
end

function M.wholeLevel(source)
    local level = source
    if type(source) == "function" then
        local ok, answer = pcall(source)
        if not ok then return nil end
        level = answer
    end
    if type(level) == "number" and level >= 0 and level == floor(level) then return level end
    return nil
end

-- The words inside a quoted search, or nil. The modern house turns guillemets into straight quotes
-- and reads no curly ones, so `curly` is for the legacy house.
function M.dequote(text, curly)
    local a, b, c = byte(text, 1, 3)
    local open = 0
    if a == 34 then
        open = 1
    elseif curly and a == 226 and b == 128 and c == 156 then
        open = 3
    elseif a == 194 and b == 171 then
        open = 2
    end
    if open == 0 then return nil end
    -- The bytes are read by position, so an unquoted search allocates nothing.
    local n = #text
    local room = n - open
    local z, y, x = byte(text, n), byte(text, n - 1), byte(text, n - 2)
    local close = 0
    if room >= 1 and z == 34 then
        close = 1
    elseif curly and room >= 3 and x == 226 and y == 128 and z == 157 then
        close = 3
    elseif room >= 2 and y == 194 and z == 187 then
        close = 2
    end
    if close == 0 then return nil end
    return slice(text, open + 1, n - close)
end

-- The legacy house reads curly quotes, and a house that cannot be named is taken for it.
function M.curlyQuotes()
    local read = BBB.AuctionGeneration
    if type(read) ~= "function" then return true end
    local ok, generation = pcall(read, BBB)
    return not (ok and generation == "modern")
end

-- 0 is unset; the box holds three digits.
function M.levelOf(value)
    value = tonumber(value)
    if value == nil or value ~= value or value <= 0 then return 0 end
    if value > 999 then return 999 end
    return floor(value)
end

-- A quality the client offers no filter for stays ticked, so a set filters only by those the player
-- can untick.
function M.offeredOnly(set)
    if set == QUALITY_ALL then return set end
    local resolve = UI.MarketFilterSet
    if type(resolve) ~= "function" then return set end
    local ok, answer = pcall(resolve)
    local rarity = ok and type(answer) == "table" and answer.rarity or nil
    local listed = type(rarity) == "table" and rarity.kind == "set" and rarity.qualities or nil
    if type(listed) ~= "table" then return set end
    local offered, qbit = 0, M.QBIT
    for k = 1, #listed do
        local q = tonumber(listed[k])
        if q and q >= 0 and q <= 8 and q == floor(q) and floor(offered / qbit[q]) % 2 == 0 then
            offered = offered + qbit[q]
        end
    end
    for q = 0, 8 do
        if floor(offered / qbit[q]) % 2 == 0 and floor(set / qbit[q]) % 2 == 0 then
            set = set + qbit[q]
        end
    end
    return set
end

function M.filterHouse()
    local resolve = UI.MarketFilterSet
    if type(resolve) ~= "function" then return nil end
    local ok, answer = pcall(resolve)
    if ok and type(answer) == "table" then return answer.house end
    return nil
end

-- On the modern house a floor above the ceiling comes down to it, as in its own level boxes. On the
-- legacy house an inverted range stands and admits nothing. The same filters again redo nothing.
function P.setFilters(self, f)
    if type(self) ~= "table" or type(self.f) ~= "table" then return false end
    if type(f) ~= "table" then f = {} end
    local min, max = M.levelOf(f.minLevel), M.levelOf(f.maxLevel)
    if max > 0 and min > max and M.filterHouse() == "modern" then min = max end
    local rarity = tonumber(f.rarity)
    if rarity == nil or rarity ~= floor(rarity) or rarity < 0 or rarity > 8 then rarity = -1 end
    local set = tonumber(f.qualities)
    if set == nil or set ~= floor(set) or set < 0 or set > QUALITY_ALL then set = QUALITY_ALL end
    set = M.offeredOnly(set)
    local usable, uncollected = f.usable == true, f.uncollected == true
    local upgrades, expansion = f.upgrades == true, f.expansion == true
    local held = self.f
    if held.minLevel == min and held.maxLevel == max and held.rarity == rarity
        and held.qualities == set and held.usable == usable
        and held.uncollected == uncollected and held.upgrades == upgrades
        and held.expansion == expansion and self.viewGen == M.gen and not self.namesStale then
        return true
    end
    held.minLevel, held.maxLevel, held.rarity, held.qualities = min, max, rarity, set
    held.usable, held.uncollected = usable, uncollected
    held.upgrades, held.expansion = upgrades, expansion
    self.fGen = self.fGen + 1
    M.noteFilters(self)
    return M.remask(self)
end

-- Worked out once per change, so the mask pass stays cheap: a pass per quality byte (an unread one
-- passes), and the bounds [`fLo`, `fHi`) that hold the required level in the packed facts.
function M.noteFilters(p)
    local f = p.f
    p.fOn = f.minLevel > 0 or f.maxLevel > 0 or f.rarity >= 0 or f.qualities ~= QUALITY_ALL
        or f.usable or f.uncollected or f.upgrades or f.expansion
    p.fFast = not (f.usable or f.uncollected or f.upgrades or f.expansion)
    p.fLevels = f.minLevel > 0 or f.maxLevel > 0
    p.fLo = f.minLevel * 1048576
    p.fHi = (f.maxLevel > 0 and f.maxLevel + 1 or LEVEL_UNREAD) * 1048576
    local pass, set, qbit = p.qPass, f.qualities, M.QBIT
    for low = 0, 255 do
        local q = low - 1
        pass[low] = low == 0 or low > 9
            or (q >= f.rarity and (set == QUALITY_ALL or floor(set / qbit[q]) % 2 == 1))
    end
    R.watch()
end

-- In the order the client's own pane or menu lists them: the legacy rarity before usable, the
-- modern quality set last.
function M.filtersActive(p)
    if type(p) ~= "table" or type(p.f) ~= "table" then return nil, 0 end
    local out, f, n = p.fIds, p.f, 0
    if f.minLevel > 0 or f.maxLevel > 0 then
        n = n + 1
        out[n] = "level"
    end
    if f.rarity >= 0 then
        n = n + 1
        out[n] = "rarity"
    end
    if f.uncollected then
        n = n + 1
        out[n] = "uncollected"
    end
    if f.usable then
        n = n + 1
        out[n] = "usable"
    end
    if f.expansion then
        n = n + 1
        out[n] = "expansion"
    end
    if f.upgrades then
        n = n + 1
        out[n] = "upgrades"
    end
    if f.qualities ~= QUALITY_ALL and f.rarity < 0 then
        n = n + 1
        out[n] = "rarity"
    end
    for k = n + 1, #out do out[k] = nil end
    return out, n
end

-- The rows the filters still wait on, the rows decided, and the rows the search and category keep.
function M.filterReading(p)
    if type(p) ~= "table" or not p.fOn or M.state ~= "open" then return 0, 0, 0 end
    local pending = p.unreadN - p.readDone
    if pending < 0 then pending = 0 end
    local total = p.preN
    return pending, total - pending, total
end

-- What leaves the view empty under the filters: nil, "reading" (unread rows may still list),
-- "search" (nothing was left to filter), the one filter that stands alone, or "filters".
function M.filterBlame(p)
    if type(p) ~= "table" or not p.fOn or p.linkId or p.viewN > 0 or M.state ~= "open" then
        return nil
    end
    if M.filterReading(p) > 0 then return "reading" end
    if p.preN == 0 then return "search" end
    local ids, n = M.filtersActive(p)
    if n == 1 then return ids[1] end
    return "filters"
end

-- The list shows a state only while it holds no row, so this one goes as the first row lists. Never
-- over the first build's own.
function M.noteReading(p)
    local pending, done, total = M.filterReading(p)
    local model = p.reading
    local progress = model.progress
    progress.pending, progress.done, progress.total = pending, done, total
    local want = pending > 0 and p.viewN == 0 and not p.workingShown
    if want == p.readingShown then
        local view = want and p.list.stateView
        if type(view) == "table" and type(view.SetProgress) == "function" then
            pcall(view.SetProgress, view, done, total)
        end
        return
    end
    p.readingShown = want
    if want then
        pcall(p.list.SetState, p.list, "working", model)
    else
        -- The notice lets the frames paint their own state in the same step, so a filter that left
        -- nothing says so instead of the list's empty words.
        pcall(p.list.SetState, p.list, nil)
        M.notify("facts", p)
    end
end

function P.hoverHead(self, id)
    return M.names[id]
end

function M.money(copper)
    if type(BBB.FormatMoneyIcons) ~= "function" then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if ok and type(text) == "string" then return text end
    return nil
end

-- Must match `Tooltip.lua`'s own test: whether the item tooltip under the hover already carries the
-- figures. Unreadable answers false, as there.
M.tooltipOn = function(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    if not preference or not preference.enabled then return false end
    local held = addon.TooltipKeyHeld
    return type(held) ~= "function" or held(addon) == true
end

function M.tooltipDraws()
    local ok, on = pcall(M.tooltipOn, BBB)
    return ok and on or false
end

-- Whether that tooltip, with its key up, still holds the min buyout and its age.
function M.tooltipKeeps()
    local read = BBB.TooltipKeepsBuyout
    if type(read) ~= "function" then return false end
    local ok, kept = pcall(read, BBB)
    return ok and kept == true
end

-- Whether that tooltip already shows this item's auction count.
function M.tooltipCounts(id)
    local read = BBB.TooltipCountsAuctions
    if type(read) ~= "function" then return false end
    local ok, counted = pcall(read, BBB, id)
    return ok and counted == true
end

local HOVER_MEMO = 64

-- Made again when any figure or stamp moves; the money strings only once a hover draws them.
function M.hoverFor(id, q, all)
    local e = M.hovers[id]
    local buyout, market, auctions, seen = q.buyout or false, q.market or false,
        q.auctions or false, q.lastSeen or false
    local source, asOf, rowAsOf = q.source or false, q.asOf or false, q.rowAsOf or false
    local fromScan, peerFrom = q.fromScan and true or false, q.peerFrom or false
    if e == nil or e.buyout ~= buyout or e.market ~= market or e.auctions ~= auctions
        or e.lastSeen ~= seen or e.source ~= source or e.asOf ~= asOf
        or e.rowAsOf ~= rowAsOf or e.fromScan ~= fromScan or e.peerFrom ~= peerFrom then
        if e == nil then
            if M.hoverN >= HOVER_MEMO then M.clearHovers() end
            e = {}
            M.hovers[id] = e
            M.hoverN = M.hoverN + 1
        end
        e.buyout, e.market, e.auctions, e.lastSeen = buyout, market, auctions, seen
        e.source, e.asOf, e.rowAsOf = source, asOf, rowAsOf
        e.fromScan, e.peerFrom = fromScan, peerFrom
        local rowAge = (auctions or seen) and BBB:PriceAgeText(q, "row", true) or false
        if type(rowAge) ~= "string" or rowAge == "" then rowAge = false end
        e.rowAge = rowAge
        e.count = false
        if auctions then
            local count = tostring(auctions)
            if type(BBB.GroupDigits) == "function" then count = BBB.GroupDigits(count) end
            e.count = count
        end
        e.figures = false
    end
    if all and not e.figures then
        e.figures = true
        e.buyoutText = buyout and M.money(buyout) or false
        e.buyoutAge = buyout and BBB:PriceAgeText(q, nil, true) or false
        e.marketText = market and M.money(market) or false
        e.marketAge = market and BBB:PriceAgeText(q, "market", true) or false
        -- As in the tooltip, no last-seen line without an age.
        local money = seen and e.rowAge and M.money(seen)
        e.seen = money and BBB.FormatLabel("TOOLTIP_LAST_SEEN", "last seen %s", money) or false
    end
    return e
end

function M.bagLine(held)
    local line = M.bagLines[held]
    if line == nil then
        line = BBB.FormatLabel("AUC_SUB_HAVE", "%d in bags", held)
        M.bagLines[held] = line
    end
    return line
end

-- The row's figures with each one's source and age, its last-seen line in the tooltip's
-- words, and how many the player carries. Where the player's tooltip line is on, the item
-- tooltip under the hover draws each figure the player's switches show and none they
-- hide, so only the auctions and the bags are added, and the auctions only where that
-- tooltip did not count them. A min buyout it keeps without its key is not said again either.
-- Whether the item comes in versions its one held figure does not tell apart.
function M.anyVariant(id)
    local rule = BBB.MarketDeals
    return type(rule) == "table" and rule.versionsDiffer(BBB, id) == true
end

function P.hoverLines(self, id, index, write)
    local q = BBB:ItemPriceQuote(id, M.HOVER)
    if q ~= nil then
        local all, any = not M.tooltipDraws(), M.anyVariant(id)
        local e = M.hoverFor(id, q, all)
        if all and e.buyoutText and not M.tooltipKeeps() then
            write:Pair(any and UI.OpenOnCapital(label("TOOLTIP_ANY_VARIANT_MIN_BUYOUT",
                "min buyout each, any variant")) or label("SHOP_LOWEST_BUYOUT", "Min buyout"), e.buyoutText)
            write:Age(e.buyoutAge or nil)
        end
        if all and e.marketText then
            write:Pair(any and UI.OpenOnCapital(label("TOOLTIP_MARKET_LABEL_ANY_VARIANT",
                "market value each, any variant")) or label("SHOP_MARKET_VALUE", "Market value"), e.marketText)
            write:Age(e.marketAge or nil)
        end
        if any and not all then
            write:Text(label("MARKET_HOVER_ANY_VARIANT", "These are the cheapest variant's prices."))
        end
        if e.count and not M.tooltipCounts(id) then
            write:Pair(label("MARKET_COL_AUCTIONS", "Auctions"), e.count)
            write:Age(e.rowAge or nil)
        end
        if all and e.seen then
            write:Text(e.seen)
            write:Age(e.rowAge)
            if not M.pastListing(q) then
                write:Age(label("TOOLTIP_NOT_IN_NEWEST_SCAN", "not in the newest scan"))
            end
        end
    end
    local held = W.itemCount(id)
    if held > 0 then write:Text(M.bagLine(held)) end
end

-- ── The seam's operations ───────────────────────────────────────────────────

function M.stateOf()
    if M.switchedOff() then return "off" end
    if M.building and M.first then return "building" end
    return M.state
end

function M.attach(list, columns, opts)
    if type(list) ~= "table" or type(columns) ~= "table" or #columns == 0 then return nil end
    if type(list.SetProvider) ~= "function" then return nil end
    opts = type(opts) == "table" and opts or {}
    local working = opts.working
    if type(working) ~= "table" then
        working = { titleResolver = UI.ListLoadingTitle, progress = {} }
    end
    local reading = opts.reading
    if type(reading) ~= "table" then
        reading = { titleResolver = UI.ListLoadingTitle }
    end
    if type(reading.progress) ~= "table" then reading.progress = {} end
    local p = {
        columns = columns, cache = UI.RowCache(columns), list = list,
        view = {}, viewN = 0, viewHigh = 0, viewGen = -1,
        sortKey = "auctions", sortDir = "desc", sortField = "auctions", orderField = false,
        rawText = "", text = "", digitsId = false, linkId = false,
        lift = opts.whole == true, wholeId = false, wholeAt = false,
        node = false, accept = false,
        working = working, workingShown = false, namesStale = false,
        anchorId = false, held = false, subRoom = false, subFit = {},
        builtText = "", builtPerm = -1, builtOrder = false, builtDir = false,
        builtNode = false, exact = false, builtExact = false,
        f = { minLevel = 0, maxLevel = 0, usable = false, uncollected = false,
            upgrades = false, expansion = false, rarity = -1, qualities = QUALITY_ALL },
        fOn = false, fGen = 0, builtF = 0, fIds = {},
        fFast = true, fLevels = false, fLo = 0, fHi = 0, qPass = {},
        unread = {}, unreadN = 0, unreadAt = 1, preN = 0, readDone = 0,
        recheck = {}, recheckN = 0, recheckAt = 1,
        reading = reading, readingShown = false,
        defaultSort = { key = "auctions", dir = "desc" },
        hoverHeadKeys = { item = true },
    }
    local sort = opts.sort
    if type(sort) == "table" and SORT_FIELD[sort.key] then
        local dir = sort.dir == "asc" and "asc" or "desc"
        p.defaultSort = { key = sort.key, dir = dir }
        p.sortKey, p.sortDir, p.sortField = sort.key, dir, SORT_FIELD[sort.key]
    end
    for name, fn in pairs(P) do p[name] = fn end
    M.mounts[#M.mounts + 1] = p
    M.register()
    if M.hooked[list] == nil and type(list.HookScript) == "function" then
        pcall(list.HookScript, list, "OnShow", function(frame)
            local current = M.hooked[frame]
            if current then M.onShown(current) end
        end)
        pcall(list.HookScript, list, "OnHide", function() M.onHidden() end)
    end
    M.hooked[list] = p
    -- The enumeration before the first bind, so the first paint is the right state.
    M.onShown(p)
    pcall(list.SetProvider, list, p)
    return p
end

function M.progress()
    local building = M.building and M.first
    if M.building then return M.cursor - 1, M.total, building end
    return M.total, M.total, false
end

-- A source has moved that the rows on screen do not show yet.
function M.behind()
    return M.dirty or M.building
end

function M.lastBuildMs()
    return M.buildMs or nil
end

-- Counts of row slots, orders and names, since the game does not tell how many bytes they take.
function M.footprint()
    local live, back = M.live, M.next
    local orders, names = 0, 0
    for _ in pairs(live.perm) do orders = orders + 1 end
    for _ in pairs(back.perm) do orders = orders + 1 end
    for _ in pairs(M.names) do names = names + 1 end
    return live.high + back.high, orders, names
end

-- A Retail key never takes a price of another version or an item's catch-all price.
function M.detailQuote(id, into, variant)
    if type(into) ~= "table" then return nil end
    local q = BBB:ItemPriceQuote(id, into, variant)
    if type(variant) == "string" and (not q or not q.variantExact) then return nil end
    return q
end

-- What the goblin house asked for the item, for its page alone: copper, when, how many units stood
-- listed, and whether the player's scan read it.
function M.blackwater(id)
    local read = BBB.BlackwaterPrice
    if type(read) ~= "function" then return nil end
    local ok, copper, at, units, scanned = pcall(read, BBB, id)
    if not ok then return nil end
    return copper, at, units, scanned
end

-- The versions of the item an open source prices, ascending into `into`; how many.
function M.versionIds(id, into)
    local read = BBB.RetailVariantKeys or BBB.PriceVariantIds
    if type(read) ~= "function" then return 0 end
    local ok, n = pcall(read, BBB, id, into)
    return ok and tonumber(n) or 0
end

function M.counts(p)
    p = p or M.visibleProvider() or M.mounts[1]
    local open = M.state == "open" and not M.switchedOff()
    local shown = (open and p ~= nil) and p.viewN or 0
    return open and M.live.n or 0, shown, open and M.live.unpriced or 0, M.perSource,
        M.newestStamp or nil
end

function M.idAt(p, index)
    if type(p) ~= "table" then return nil end
    return P.idFor(p, index)
end

function M.qualityOf(id)
    local low = (M.meta[id] or 0) % 256
    if low == 0 or low == QUALITY_UNREAD then return nil end
    return low - 1
end

function M.remask(p)
    M.rebuildView(p)
    local list = p.list
    if type(list.ScrollTo) == "function" then pcall(list.ScrollTo, list, 1) end
    return true
end

function M.setNode(p, node)
    if type(p) ~= "table" then return false end
    p.node = type(node) == "table" and node or false
    return M.remask(p)
end

-- Holds the view to a linked item. Only the id is used: a random suffix or another language's
-- client may have written the link's words.
function M.setLinkFilter(p, id)
    if type(p) ~= "table" then return false end
    id = tonumber(id)
    if id ~= nil and (id < 1 or id ~= floor(id)) then id = nil end
    p.linkId = id or false
    if id ~= nil then M.seedName(id) end
    return M.remask(p)
end

function M.seedName(id)
    if id == nil or M.names[id] ~= nil then return end
    local own = W.cachedName(id)
    if own == nil then return end
    M.learn(id, own)
    -- The item may not be a row, so the counts are made again.
    W.countsDirty = true
end

-- `fn(reason, provider, id)`. The reasons: "progress" (the first build or a reading moved),
-- "refresh" (a rebuild started and the rows on screen read their quotes again), "swap", "closed",
-- "error", "released", "tick" (the ages moved), "names", "facts" (the filters' reading handed the
-- list back) and "gone" (a selected item left the data; the only one with an id).
function M.onChange(fn)
    if type(fn) ~= "function" then return false end
    for k = 1, #M.changeFns do
        if M.changeFns[k] == fn then return true end
    end
    M.changeFns[#M.changeFns + 1] = fn
    return true
end

-- ── The name warmer ─────────────────────────────────────────────────────────
--
-- Visible rows first, then the order on screen, then the rest, with caps on cached reads, on asks
-- in a turn and on asks in flight. A refused load is never asked again, an unanswered one once
-- more. Nothing here is saved.

W.ring = {}
for k = 1, RING_SIZE do W.ring[k] = 0 end
W.ringN = 0
W.inflight, W.inflightN = {}, 0
W.failed, W.tries = {}, {}
W.frame, W.listening = false, false
W.bulkStage, W.bulkCursor, W.bulkBlocked = 3, 1, false
W.burst = false
W.followOwed, W.lastFollow = false, false
W.lastExpire = false
-- The model generation each ask was made under: an answer from before the last swap cannot tell
-- which count its row is in.
W.askGen = {}
-- Set as names settle, so the "names" notice runs once a turn.
W.landed = false
-- The live rows by the state of their name, moved one at a time as each settles and counted afresh
-- only when `countsDirty` is set.
W.countsDirty = true
W.pending, W.known, W.failedN = 0, 0, 0
W.readsLeft, W.asksLeft, W.visits = 0, 0, 0

function W.cap()
    return bound(BBB.MARKET_NAMES_IN_FLIGHT, 200)
end

-- Reads the cache alone, so no read asks the server.
function W.cachedName(id)
    local ns = _G.C_Item
    if type(ns) ~= "table" then return nil end
    local ok, held = pcall(ns.IsItemDataCachedByID, id)
    if not ok or not held then return nil end
    local read, name = pcall(ns.GetItemNameByID, id)
    if read and type(name) == "string" and name ~= "" then return name end
    return nil
end

-- Nil while the item is not cached.
function W.quality(id)
    local ns = _G.C_Item
    if type(ns) ~= "table" then return nil end
    local ok, quality = pcall(ns.GetItemQualityByID, id)
    if ok and type(quality) == "number" then return quality end
    return nil
end

function W.itemCount(id)
    local ns = _G.C_Item
    local count = (type(ns) == "table" and ns.GetItemCount) or _G.GetItemCount
    if type(count) ~= "function" then return 0 end
    local ok, n = pcall(count, id)
    if ok and type(n) == "number" and n == n and n > 0 then return floor(n) end
    return 0
end

function M.learn(id, name)
    local folded, plain = M.fold(name), UI.FoldText(name)
    M.names[id], M.folded[id] = name, folded
    -- The order keeps the accents the search leaves out.
    M.keys[id] = M.collate(plain) or plain ~= folded and plain or nil
    M.nameGen = M.nameGen + 1
    W.tries[id] = nil
    -- A name can only add matches, so only a view whose search it matches is redone, or one whose
    -- filters wait on unread rows, since a named item's facts can now be read.
    if R.recordsWanted and M.facts[id] == nil then R.readRecord(id) end
    if M.state == "open" then
        local key = M.keyOf(M.meta[id])
        local mounts = M.mounts
        for k = 1, #mounts do
            local p = mounts[k]
            local text = p.text
            if (text ~= "" and not p.linkId
                and (p.exact and folded == text or not p.exact and find(folded, text, 1, true))
                and (not p.node or (key and p.accept and p.accept[key])))
                or p.unreadN > 0 then
                p.namesStale = true
                W.followOwed = true
            end
        end
    end
    -- The item's class was missing at first sight and can be read now, so the key counts and every
    -- view held to a node are made again.
    if M.classless[id] then
        M.classless[id] = nil
        M.noteClass(id)
        if M.keyOf(M.meta[id]) then
            M.live.classStale, M.next.classStale = true, true
            M.keyGen = M.keyGen + 1
            if M.state == "open" then
                local mounts = M.mounts
                for k = 1, #mounts do
                    if mounts[k].node then
                        mounts[k].namesStale = true
                        W.followOwed = true
                    end
                end
            end
        end
    end
    local meta, low = M.meta[id] or 0, W.qualityByte(id)
    M.meta[id] = meta - meta % 256 + low
    M.qualityRead(low)
    W.landed = true
end

-- A row is listed until its quality is read (M.admit), so where a filter leaves that quality out the
-- view is redone. True where one is.
function M.qualityRead(low)
    if M.state ~= "open" then return false end
    local mounts, owed = M.mounts, false
    for k = 1, #mounts do
        local p = mounts[k]
        if p.fOn and not p.qPass[low] then
            p.namesStale = true
            W.followOwed, owed = true, true
        end
    end
    return owed
end

-- The quality plus one, or 0 where it could not be read.
function W.qualityByte(id)
    local quality = W.quality(id)
    if type(quality) == "number" and quality >= 0 and quality < QUALITY_UNREAD - 1
        and quality == floor(quality) then
        return quality + 1
    end
    return 0
end

-- `current`: the ask was made under the standing model. Otherwise the counts are made again.
function W.settled(to, current)
    W.landed = true
    if W.countsDirty then return end
    if not current then
        W.countsDirty = true
        return
    end
    W.pending = W.pending - 1
    if to == "known" then W.known = W.known + 1 else W.failedN = W.failedN + 1 end
end

-- True when the ask was made under the standing model.
function W.unask(id)
    W.inflight[id] = nil
    W.inflightN = W.inflightN - 1
    local current = W.askGen[id] == M.gen
    W.askGen[id] = nil
    if W.inflightN <= 0 then
        W.inflightN = 0
        W.listen(false)
    end
    W.bulkBlocked = false
    return current
end

-- Given up on the second try. True when the item will be asked again.
function W.timedOut(id)
    local current = W.unask(id)
    if M.names[id] ~= nil then return false end
    if (W.tries[id] or 0) >= 2 then
        W.failed[id] = true
        W.settled("failed", current)
        return false
    end
    return true
end

function W.listen(on)
    if on == W.listening then return end
    if on and not W.frame then
        local create = _G.CreateFrame
        if type(create) ~= "function" then return end
        local ok, frame = pcall(create, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if type(frame.SetScript) == "function" then
            pcall(frame.SetScript, frame, "OnEvent", W.onEvent)
        end
        W.frame = frame
    end
    local frame = W.frame
    if not frame then return end
    local method = on and frame.RegisterEvent or frame.UnregisterEvent
    if type(method) ~= "function" then return end
    pcall(method, frame, "GET_ITEM_INFO_RECEIVED")
    pcall(method, frame, "ITEM_DATA_LOAD_RESULT")
    W.listening = on
end

-- Listening and marked in flight first: a client may answer inside the call.
function W.ask(id)
    W.listen(true)
    W.asksLeft = W.asksLeft - 1
    W.inflight[id] = M.frameNow() or 0
    W.askGen[id] = M.gen
    W.inflightN = W.inflightN + 1
    W.tries[id] = (W.tries[id] or 0) + 1
    local ns = _G.C_Item
    if type(ns) == "table" then pcall(ns.RequestLoadItemDataByID, id) end
end

-- "stop" ends the turn's names; "wait" holds the item for capacity.
function W.visit(id)
    if W.readsLeft <= 0 then return "stop" end
    W.visits = W.visits + 1
    if M.t0 and W.visits % 32 == 0 and M.over() then return "stop" end
    W.readsLeft = W.readsLeft - 1
    local name = W.cachedName(id)
    if name ~= nil then
        M.learn(id, name)
        W.settled("known", true)
        return "named"
    end
    if W.asksLeft <= 0 or W.inflightN >= W.cap() then return "wait" end
    W.ask(id)
    return "asked"
end

function W.eligible(id)
    return id ~= nil and M.names[id] == nil and not W.failed[id] and W.inflight[id] == nil
end

-- Called as an unnamed row is bound. An ask that timed out is freed here, on the row's next paint.
function W.want(id)
    if W.ringN >= RING_SIZE or id == nil or M.names[id] ~= nil or W.failed[id] then return end
    local at = W.inflight[id]
    if at ~= nil then
        local now = M.frameNow()
        if now == nil or now - at < bound(BBB.MARKET_NAME_TIMEOUT_SECONDS, 10) then return end
        if not W.timedOut(id) then
            M.arm()
            return
        end
    end
    local ring = W.ring
    for k = 1, W.ringN do
        if ring[k] == id then return end
    end
    W.ringN = W.ringN + 1
    ring[W.ringN] = id
    M.arm()
end

function W.ringPass()
    local ring, kept, named = W.ring, 0, false
    for k = 1, W.ringN do
        local id = ring[k]
        ring[k] = 0
        if W.eligible(id) then
            local outcome = W.visit(id)
            if outcome == "named" then
                named = true
            elseif outcome == "stop" or outcome == "wait" then
                kept = kept + 1
                ring[kept] = id
            end
        end
    end
    W.ringN = kept
    if named then M.invalidateVisible() end
end

function W.clearRing()
    local ring = W.ring
    for k = 1, W.ringN do ring[k] = 0 end
    W.ringN = 0
end

function W.resetBulk()
    W.bulkStage, W.bulkCursor, W.bulkBlocked = 1, 1, false
end

function W.bulkPass()
    if W.bulkStage == 3 or M.state ~= "open" then return end
    local p = M.visibleProvider()
    local live = M.live
    local steps, named = 0, false
    while W.bulkStage ~= 3 do
        local id, at = nil, nil
        if W.bulkStage == 1 then
            -- The view on screen, then the rows its filters wait on.
            if p == nil or W.bulkCursor > p.viewN + p.unreadN then
                W.bulkStage, W.bulkCursor = 2, 1
            else
                local cursor = W.bulkCursor
                if cursor <= p.viewN then at = p.view[cursor] else at = p.unread[cursor - p.viewN] end
                id = live.ids[at]
            end
        elseif W.bulkCursor > live.n then
            W.bulkStage = 3
        else
            at = W.bulkCursor
            id = live.ids[at]
        end
        if id ~= nil then
            if W.eligible(id) then
                local outcome = W.visit(id)
                if outcome == "named" then
                    named = true
                    live.folded[at] = M.folded[id]
                elseif outcome == "stop" then
                    break
                elseif outcome == "wait" then
                    W.bulkBlocked = W.inflightN >= W.cap()
                    break
                end
            end
            W.bulkCursor = W.bulkCursor + 1
            steps = steps + 1
            if steps >= BULK_STEPS_PER_TURN or (M.t0 and steps % 256 == 0 and M.over()) then
                break
            end
        end
    end
    if named then M.invalidateVisible() end
end

function W.hasWork()
    if M.state ~= "open" then return false end
    if W.ringN > 0 and W.inflightN < W.cap() then
        for k = 1, W.ringN do
            if W.eligible(W.ring[k]) then return true end
        end
    end
    return W.bulkStage ~= 3 and not W.bulkBlocked
end

-- The walk starts over, so every freed item is asked again and not only the rows on screen.
function W.expire(force)
    if W.inflightN <= 0 then return end
    local now = M.frameNow()
    if now == nil then return end
    if not force and W.lastExpire and now - W.lastExpire < 1 then return end
    W.lastExpire = now
    local limit = bound(BBB.MARKET_NAME_TIMEOUT_SECONDS, 10)
    local retry = false
    for id, at in pairs(W.inflight) do
        if now - at >= limit and W.timedOut(id) then retry = true end
    end
    if retry then W.resetBulk() end
end

-- Nothing is on screen, so no ask stays out. The tries are kept, and the next show asks again.
function W.forgetAsks()
    W.expire(true)
    if W.inflightN > 0 then
        for id in pairs(W.inflight) do W.inflight[id] = nil end
        for id in pairs(W.askGen) do W.askGen[id] = nil end
        W.inflightN = 0
        W.resetBulk()
    end
    W.listen(false)
end

W.onEvent = function(_, _, itemID, success)
    local id = tonumber(itemID)
    if id == nil or W.inflight[id] == nil then return end
    local current = W.unask(id)
    local named = false
    if M.names[id] ~= nil then
        W.landed = true
    elseif success == false then
        W.failed[id] = true
        W.settled("failed", current)
    else
        local name = W.cachedName(id)
        if name ~= nil then
            M.learn(id, name)
            W.settled("known", current)
            named = true
        elseif (W.tries[id] or 0) >= 2 then
            W.failed[id] = true
            W.settled("failed", current)
        end
    end
    if named then M.invalidateVisible() end
    M.arm()
end

-- Each mount repaints once per burst of names; a turn or a bind ends the burst.
function M.invalidateVisible()
    if W.burst then return end
    W.burst = true
    local mounts = M.mounts
    for k = 1, #mounts do
        local list = mounts[k].list
        if M.visible(list) and type(list.Invalidate) == "function" then
            pcall(list.Invalidate, list)
        end
    end
end

-- Runs once a turn, however many answers came.
function M.namesMoved()
    W.landed = false
    if M.state == "open" then
        if M.wanted("name") then W.followOwed = true end
        -- A row whose name was given up leaves the filters' reading at the next re-mask.
        local mounts = M.mounts
        for k = 1, #mounts do
            local p = mounts[k]
            if p.unreadN > 0 then
                p.namesStale = true
                W.followOwed = true
                if W.drained() then R.followNow = true end
            end
        end
    end
    M.notify("names")
end

function M.nameOrderStale()
    local live = M.live
    return live.perm.name ~= nil and live.nameGen ~= M.nameGen
end

function W.drained()
    return W.inflightN == 0 and W.ringN == 0 and W.bulkStage == 3
end

function W.followDue()
    if not W.followOwed or M.state ~= "open" or M.building then return false end
    if R.followNow or (W.drained() and not R.hasWork()) or not W.lastFollow then return true end
    local now = M.frameNow()
    return now ~= nil and now - W.lastFollow >= bound(BBB.MARKET_NAME_RESORT_SECONDS, 1)
end

-- Redoes the name order and the stale views, at most once per `MARKET_NAME_RESORT_SECONDS` while
-- answers arrive and at once when they stop. A hidden mount keeps its mark and is redone when it
-- shows.
function W.followUp()
    if not W.followDue() then return end
    local job = S.job
    if job ~= nil and job.field == "name" and job.set == M.live then return end
    local mounts = M.mounts
    local resort = false
    if M.nameOrderStale() then
        for k = 1, #mounts do
            local p = mounts[k]
            if p.sortField == "name" and M.visible(p.list) then resort = true end
        end
    end
    if resort and S.job ~= nil then return end
    W.followOwed, R.followNow = false, false
    W.lastFollow = M.frameNow() or false
    for k = 1, #mounts do
        local p = mounts[k]
        if p.namesStale and M.visible(p.list) and not (resort and p.sortField == "name") then
            M.redoInPlace(p)
        end
    end
    if resort then S.startName(M.live) end
end

function W.namesPending()
    if W.countsDirty then
        local live, names, failed = M.live, M.names, W.failed
        local pending, known, refused = 0, 0, 0
        if M.state == "open" then
            for i = 1, live.n do
                local id = live.ids[i]
                if names[id] ~= nil then
                    known = known + 1
                elseif failed[id] then
                    refused = refused + 1
                else
                    pending = pending + 1
                end
            end
        end
        W.pending, W.known, W.failedN = pending, known, refused
        W.countsDirty = false
    end
    return W.pending, W.known, W.failedN
end

function W.release()
    for k = 1, RING_SIZE do W.ring[k] = 0 end
    W.ringN = 0
    W.tries = {}
    W.bulkStage, W.bulkCursor, W.bulkBlocked = 3, 1, false
    W.followOwed, W.landed = false, false
    W.countsDirty = true
end

-- ── The filters' fact reader ────────────────────────────────────────────────
--
-- Reads what a filter needs and no column holds: the item's record, and what its tooltip tells this
-- character. Only a named item is read, since its data is cached and its tooltip whole. An answer
-- an event made stale stands until it is read again, and a view is redone only where a read changed
-- one.

R.frame, R.listening = false, false
R.recordsWanted = false
-- A follow-up owed at once: the reader finished its rows, or an event moved a fact.
R.followNow = false
-- After an event, at most `HOLD_TURNS` walks in a row skip the rows already answered, so a burst of
-- events costs one pass after its last and an endless stream still gets one. A row not read yet is
-- read whatever came before.
R.held, R.heldTurns, R.HOLD_TURNS = false, 0, 30
-- Facts as bits: 1 usable, 2 uncollected, 4 the upgrade. `moved` since the last marking; `stale`
-- per item since it was last read.
R.moved, R.stale = 0, {}
R.want = {}
R.tries = {}
-- The equipped item level per slot: 0 empty, false unreadable.
R.equip, R.equipRead = {}, false
-- Whether the client has a ranged slot; nil until asked.
R.ranged = nil
R.tip = nil
R.TIP_NAME = "BootyBayBrokerMarketScanTooltip"
-- No item tooltip is this long, so a larger count is not believed.
R.MAX_LINES = 64

-- The facts each event moves: 1 usable, 2 uncollected, 3 both, 4 the equipped levels. A collection
-- moves both, because its known line is drawn in the client's red. The profession window's list
-- update is left out: it fires while the window is open, and the skill and recipe events cover it.
-- At PLAYER_LEVEL_UP the client may still draw for the old level.
R.EVENTS = { "PLAYER_LEVEL_UP", "PLAYER_LEVEL_CHANGED", "SKILL_LINES_CHANGED", "NEW_RECIPE_LEARNED",
    "PLAYER_EQUIPMENT_CHANGED", "TRANSMOG_COLLECTION_UPDATED", "NEW_MOUNT_ADDED",
    "NEW_PET_ADDED", "NEW_TOY_ADDED" }
R.MOVES = { PLAYER_LEVEL_UP = 1, PLAYER_LEVEL_CHANGED = 1, SKILL_LINES_CHANGED = 1, NEW_RECIPE_LEARNED = 3,
    PLAYER_EQUIPMENT_CHANGED = 4, TRANSMOG_COLLECTION_UPDATED = 3, NEW_MOUNT_ADDED = 3,
    NEW_PET_ADDED = 3, NEW_TOY_ADDED = 3 }

-- `Enum.InventoryType` to the equipment slots it goes in. A ranged type goes in the ranged slot
-- where the client has one, else the main hand.
R.SLOTS = { [1] = { 1 }, [2] = { 2 }, [3] = { 3 }, [4] = { 4 }, [5] = { 5 }, [6] = { 6 },
    [7] = { 7 }, [8] = { 8 }, [9] = { 9 }, [10] = { 10 }, [11] = { 11, 12 },
    [12] = { 13, 14 }, [13] = { 16, 17 }, [14] = { 17 }, [16] = { 15 }, [17] = { 16 },
    [19] = { 19 }, [20] = { 5 }, [21] = { 16 }, [22] = { 17 }, [23] = { 17 } }
R.RANGED = { [15] = true, [25] = true, [26] = true, [28] = true }
R.RANGED_SLOT, R.MAIN_HAND = { 18 }, { 16 }

-- Once heard, the events stay heard for the session: a fact read while nothing listened could not
-- be trusted.
function R.watch()
    local records, tips = false, false
    local mounts = M.mounts
    for k = 1, #mounts do
        local f = mounts[k].f
        if f.usable or f.uncollected or f.upgrades then tips = true end
        if f.minLevel > 0 or f.maxLevel > 0 or f.expansion then records = true end
    end
    R.recordsWanted = records or tips
    if tips then R.listen(true) end
end

function R.listen(on)
    if on == R.listening then return end
    if on and not R.frame then
        local create = _G.CreateFrame
        if type(create) ~= "function" then return end
        local ok, frame = pcall(create, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if type(frame.SetScript) == "function" then
            pcall(frame.SetScript, frame, "OnEvent", R.onEvent)
        end
        R.frame = frame
    end
    local frame = R.frame
    if not frame then return end
    local method = on and frame.RegisterEvent or frame.UnregisterEvent
    if type(method) ~= "function" then return end
    -- Each under its own `pcall`: a client that does not know an event refuses that one alone.
    local events = R.EVENTS
    for k = 1, #events do pcall(method, frame, events[k]) end
    R.listening = on
end

R.onEvent = function(_, event)
    local moves = R.MOVES[event]
    if moves == nil then return end
    if moves == 4 then
        R.equipRead = false
        R.moved = R.union(R.moved, 4)
    else
        -- The upgrade is measured from usable, so it moves with it.
        if moves ~= 2 then R.moved = R.union(R.moved, 5) end
        if moves ~= 1 then R.moved = R.union(R.moved, 2) end
    end
    local any = false
    local mounts = M.mounts
    for k = 1, #mounts do
        local p = mounts[k]
        local f = p.f
        if (f.upgrades and moves ~= 2) or (f.usable and (moves == 1 or moves == 3))
            or (f.uncollected and (moves == 2 or moves == 3)) then
            p.namesStale = true
            any = true
        end
    end
    if any then
        W.followOwed, R.followNow, R.held = true, true, true
        if M.anyVisible() then M.arm() end
    end
end

function R.has(bits, one)
    return floor(bits / one) % 2 == 1
end

function R.union(a, b)
    if R.has(b, 1) and not R.has(a, 1) then a = a + 1 end
    if R.has(b, 2) and not R.has(a, 2) then a = a + 2 end
    if R.has(b, 4) and not R.has(a, 4) then a = a + 4 end
    return a
end

-- Runs before a mask reads the facts. The old answer stands until the item is read again.
function R.markStale()
    local moved, stale = R.moved, R.stale
    R.moved = 0
    local usable, uncollected, upgrade = R.has(moved, 1), R.has(moved, 2), R.has(moved, 4)
    for id, packed in pairs(M.facts) do
        local low, bits = packed % 64, 0
        if usable and floor(low / 16) ~= UNKNOWN then bits = bits + 1 end
        if uncollected and floor(low / 4) % 4 ~= UNKNOWN then bits = bits + 2 end
        if upgrade and low % 4 ~= UNKNOWN then bits = bits + 4 end
        if bits > 0 then stale[id] = R.union(stale[id] or 0, bits) end
    end
end

-- Usable takes the upgrade with it, which is measured from it.
function R.cleared(known, bits)
    local low = known % 64
    local usable, uncollected, upgrade = floor(low / 16), floor(low / 4) % 4, low % 4
    if R.has(bits, 1) then usable, upgrade = UNKNOWN, UNKNOWN end
    if R.has(bits, 2) then uncollected = UNKNOWN end
    if R.has(bits, 4) then upgrade = UNKNOWN end
    return known - low + usable * 16 + uncollected * 4 + upgrade
end

function R.wants(f, bits)
    local want = R.want
    want.usable = f.usable or R.has(bits, 1)
    want.uncollected = f.uncollected or R.has(bits, 2)
    want.upgrades = f.upgrades or R.has(bits, 4)
    return want
end

-- Where the client cannot answer yet, the last answers and the mark stay, so the next re-mask
-- queues the item again.
function R.reread(id, known, probe, want)
    local packed = R.readTip(id, probe, want)
    if R.tipOwed(want, packed) then
        M.facts[id] = known
        return known
    end
    R.stale[id] = nil
    return packed
end

-- `held` passes over mounts that only have stale rows to read again.
function R.next(held)
    if M.state ~= "open" or not R.recordsWanted then return nil end
    local mounts = M.mounts
    for k = 1, #mounts do
        local p = mounts[k]
        if p.fOn and (p.unreadAt <= p.unreadN or (not held and p.recheckAt <= p.recheckN))
            and M.visible(p.list) then
            return p
        end
    end
    return nil
end

function R.hasWork()
    return R.next() ~= nil
end

-- True once the item has had its tries.
function R.spent(id)
    local tries = (R.tries[id] or 0) + 1
    R.tries[id] = tries
    return tries >= bound(BBB.MARKET_TOOLTIP_TRIES, 2)
end

-- The clock is read before the first row, since the warmer or a rebuild may have spent it. Only a
-- tooltip scan spends the tooltip budget. A fact read for one mount settles the item in every
-- other, so each mount still waiting is redone. Stale rows come last, on a walk not held
-- (`R.held`).
function R.pass()
    local held = R.held and R.heldTurns < R.HOLD_TURNS
    R.heldTurns = held and R.heldTurns + 1 or 0
    R.held = false
    if not R.hasWork() then return end
    if R.moved > 0 then R.markStale() end
    local tips = bound(BBB.MARKET_TOOLTIP_READS_PER_TURN, 40)
    local records = bound(BBB.MARKET_ITEM_READS_PER_TURN, 400)
    local ids, names, facts, metas, stale = M.live.ids, M.names, M.facts, M.meta, R.stale
    local any, changed, steps, stop = false, false, 0, false
    local p = R.next(held)
    while p ~= nil and not stop do
        local f, unread = p.f, p.unread
        local wantTip = f.usable or f.uncollected or f.upgrades
        local current = f.expansion and M.expansionNow() or nil
        local read, decided = false, 0
        while p.unreadAt <= p.unreadN do
            if M.t0 and steps % 8 == 0 and M.over() then
                stop = true
                break
            end
            local id = ids[unread[p.unreadAt]]
            if id ~= nil and names[id] ~= nil then
                local known = facts[id]
                if known == nil then
                    if records <= 0 then
                        stop = true
                        break
                    end
                    records = records - 1
                    read = true
                    known = R.readRecord(id)
                end
                local mark = nil
                if known ~= nil and wantTip then mark = stale[id] end
                if mark ~= nil then
                    local probe, want = R.cleared(known, mark), R.wants(f, mark)
                    if R.scanOwed(want, probe) then
                        if tips <= 0 then
                            stop = true
                            break
                        end
                        tips = tips - 1
                    end
                    read = true
                    known = R.reread(id, known, probe, want)
                elseif known ~= nil and wantTip and R.tipOwed(f, known) then
                    if R.scanOwed(f, known) then
                        if tips <= 0 then
                            stop = true
                            break
                        end
                        tips = tips - 1
                    end
                    read = true
                    known = R.readTip(id, known, f)
                end
                if known ~= nil and M.admit(f, metas[id], known, current) ~= 2 then
                    decided = decided + 1
                end
            end
            p.unreadAt = p.unreadAt + 1
            steps = steps + 1
        end
        p.readDone = p.readDone + decided
        if read or decided > 0 then
            any = true
            p.namesStale = true
            W.followOwed = true
            -- The last waiting row was read: the view is redone now, not at the next beat.
            if p.unreadAt > p.unreadN then R.followNow = true end
            M.noteReading(p)
        end
        local recheck, again = p.recheck, false
        while not stop and not held and p.recheckAt <= p.recheckN do
            if M.t0 and steps % 8 == 0 and M.over() then
                stop = true
                break
            end
            local id = ids[recheck[p.recheckAt]]
            local known, mark = facts[id], stale[id]
            if id ~= nil and known ~= nil and mark ~= nil then
                local probe, want = R.cleared(known, mark), R.wants(f, mark)
                if R.scanOwed(want, probe) then
                    if tips <= 0 then
                        stop = true
                        break
                    end
                    tips = tips - 1
                end
                -- A read that changed an answer, or still owes one, re-masks the view.
                local answer = R.reread(id, known, probe, want)
                if answer ~= known or stale[id] ~= nil then again = true end
            end
            p.recheckAt = p.recheckAt + 1
            steps = steps + 1
        end
        if again then
            any, changed = true, true
            p.namesStale = true
            W.followOwed = true
        end
        -- The last stale row was read: a view that changed is redone now.
        if p.namesStale and p.recheckN > 0 and p.recheckAt > p.recheckN then
            R.followNow = true
        end
        if not stop then p = R.next(held) end
    end
    if not any then return end
    local mounts = M.mounts
    for k = 1, #mounts do
        local q = mounts[k]
        if q.unreadN > 0 or (changed and q.recheckN > 0) then q.namesStale = true end
    end
    M.notify("progress")
end

-- Nil while the record may still be read; one the client keeps refusing is stored as unread.
function R.readRecord(id)
    local ns = _G.C_Item
    local info = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    local name, ilvl, level, expac = nil, nil, nil, nil
    if type(info) == "function" then
        local ok, n, _, _, il, lv, _, _, _, _, _, _, _, _, _, ex = pcall(info, id)
        if ok then name, ilvl, level, expac = n, il, lv, ex end
    end
    if type(name) ~= "string" and not R.spent(id) then return nil end
    ilvl = R.effectiveLevel(id) or ilvl
    level = R.whole(level, 254) or LEVEL_UNREAD
    expac = R.whole(expac, 14) or EXPAC_UNREAD
    local packed = M.pack(level, R.whole(ilvl, 1023, true) or 0, expac, UNKNOWN, UNKNOWN,
        UNKNOWN)
    M.facts[id] = packed
    return packed
end

-- Above `top` it is `top` with `clamp`, else nil.
function R.whole(value, top, clamp)
    if type(value) ~= "number" or value ~= value or value < 0 then return nil end
    value = floor(value)
    if value > top then return clamp and top or nil end
    return value
end

function R.effectiveLevel(item)
    local ns = _G.C_Item
    local read = type(ns) == "table" and ns.GetDetailedItemLevelInfo or nil
    if type(read) ~= "function" then read = _G.GetDetailedItemLevelInfo end
    if type(read) ~= "function" then return nil end
    local ok, level = pcall(read, item)
    if ok and type(level) == "number" and level == level and level >= 0 then return floor(level) end
    return nil
end

function R.tipOwed(f, known)
    local usable = floor(known / 16) % 4
    if (f.usable or f.upgrades) and usable == UNKNOWN then return true end
    if f.uncollected and floor(known / 4) % 4 == UNKNOWN then return true end
    return f.upgrades and known % 4 == UNKNOWN
end

-- The upgrade is measured from usable, so it needs the same scan.
function R.scanOwed(f, known)
    return ((f.usable or f.upgrades) and floor(known / 16) % 4 == UNKNOWN)
        or (f.uncollected and floor(known / 4) % 4 == UNKNOWN) or false
end

function R.readTip(id, known, f)
    local low = known % 64
    local usable, uncollected, upgrade = floor(low / 16), floor(low / 4) % 4, low % 4
    if R.scanOwed(f, known) then
        local ok, red, appearance, learnt = pcall(R.scanTooltip, id)
        if R.tip then pcall(R.tip.Hide, R.tip) end
        if not ok or red == nil then
            if R.spent(id) then
                if usable == UNKNOWN then usable = UNREADABLE end
                if uncollected == UNKNOWN then uncollected = UNREADABLE end
            end
        else
            R.tries[id] = nil
            usable = red and NO or YES
            uncollected = R.uncollected(id, appearance, learnt)
        end
    end
    if f.upgrades and upgrade == UNKNOWN then upgrade = R.upgrade(id, known, usable) end
    local packed = known - low + usable * 16 + uncollected * 4 + upgrade
    M.facts[id] = packed
    return packed
end

-- Nil for a secret value too: comparing one raises.
function R.words(value)
    local isSecret = _G.issecretvalue
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" then return nil end
    return value
end

-- The client draws a requirement this character does not meet in `RED_FONT_COLOR`.
function R.redRGB(r, g, b)
    if type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then return false end
    local want = _G.RED_FONT_COLOR
    local wr, wg, wb = 1, 0.125, 0.125
    if type(want) == "table" and type(want.r) == "number" and type(want.g) == "number"
        and type(want.b) == "number" then
        wr, wg, wb = want.r, want.g, want.b
    end
    return math.abs(r - wr) <= 0.05 and math.abs(g - wg) <= 0.05 and math.abs(b - wb) <= 0.05
end

function R.redSide(text, color)
    if R.words(text) == nil or text == "" or type(color) ~= "table" then return false end
    local r, g, b = color.r, color.g, color.b
    if type(r) ~= "number" and type(color.GetRGB) == "function" then r, g, b = color:GetRGB() end
    return R.redRGB(r, g, b)
end

function R.redRegion(region)
    if type(region) ~= "table" or type(region.GetText) ~= "function"
        or type(region.GetTextColor) ~= "function" then
        return false
    end
    local text = R.words(region:GetText())
    if text == nil or text == "" then return false end
    return R.redRGB(region:GetTextColor())
end

-- What the item's tooltip tells this character: a red line (an unmet requirement), the
-- appearance-unknown line, and the known line (nil where the client has no such words). Nil where
-- there is no first line or the client is still retrieving the item.
function R.scanTooltip(id)
    local unknownWords = R.words(_G.TRANSMOGRIFY_TOOLTIP_APPEARANCE_UNKNOWN)
    local knownWords = R.words(_G.ITEM_SPELL_KNOWN)
    local retrieving = R.words(_G.RETRIEVING_ITEM_INFO)
    local red, appearance, learnt = false, false, false
    local info = _G.C_TooltipInfo
    local byId = type(info) == "table" and info.GetItemByID or nil
    if type(byId) == "function" then
        local data = byId(id)
        local lines = type(data) == "table" and data.lines or nil
        if type(lines) ~= "table" then return nil end
        local count = #lines
        if count > R.MAX_LINES then count = R.MAX_LINES end
        for i = 1, count do
            local line = lines[i]
            local text = type(line) == "table" and R.words(line.leftText) or nil
            if i == 1 and (text == nil or text == "" or text == retrieving) then return nil end
            if text ~= nil then
                if text == unknownWords then appearance = true end
                if text == knownWords then learnt = true end
                if R.redSide(text, line.leftColor) or R.redSide(line.rightText, line.rightColor) then
                    red = true
                end
            end
        end
        if count < 1 then return nil end
    else
        local tip = R.privateTip()
        if not tip then return nil end
        tip:SetOwner(_G.WorldFrame or _G.UIParent, "ANCHOR_NONE")
        if type(tip.ClearLines) == "function" then tip:ClearLines() end
        if type(tip.SetItemByID) == "function" then
            tip:SetItemByID(id)
        elseif type(tip.SetHyperlink) == "function" then
            tip:SetHyperlink("item:" .. id)
        else
            return nil
        end
        local count = tonumber(tip:NumLines()) or 0
        if count < 1 then return nil end
        if count > R.MAX_LINES then count = R.MAX_LINES end
        for i = 1, count do
            local left = _G[R.TIP_NAME .. "TextLeft" .. i]
            local text = type(left) == "table" and type(left.GetText) == "function"
                and R.words(left:GetText()) or nil
            if i == 1 and (text == nil or text == "" or text == retrieving) then return nil end
            if text ~= nil then
                if text == unknownWords then appearance = true end
                if text == knownWords then learnt = true end
            end
            if R.redRegion(left) or R.redRegion(_G[R.TIP_NAME .. "TextRight" .. i]) then
                red = true
            end
        end
    end
    if knownWords == nil then learnt = nil end
    return red, appearance, learnt
end

-- Named, because a tooltip's lines are reached as globals named after it.
function R.privateTip()
    if R.tip ~= nil then return R.tip or nil end
    R.tip = false
    local create = _G.CreateFrame
    if type(create) ~= "function" then return nil end
    local ok, tip = pcall(create, "GameTooltip", R.TIP_NAME, nil, "GameTooltipTemplate")
    if ok and type(tip) == "table" then R.tip = tip end
    return R.tip or nil
end

-- Its appearance is unknown, or it teaches something its tooltip does not call known. Anything else
-- is left out, as in the client's own filter.
function R.uncollected(id, appearance, learnt)
    if appearance then return YES end
    if not R.teaches(id) then return NO end
    if learnt == nil then return UNREADABLE end
    return learnt and NO or YES
end

function R.teaches(id)
    local key = M.keyOf(M.meta[id])
    if key then
        local class, subclass = M.classOf(key), M.subOf(key)
        if class == 9 or (class == 15 and (subclass == 5 or subclass == 2)) then return true end
    end
    local box = _G.C_ToyBox
    local toy = type(box) == "table" and box.GetToyInfo or nil
    if type(toy) ~= "function" then return false end
    local ok, answer = pcall(toy, id)
    return ok and answer ~= nil
end

-- Above the lowest level equipped in the slots its type goes in, an empty slot counting 0.
function R.upgrade(id, known, usable)
    if usable ~= YES then return usable end
    local key = M.keyOf(M.meta[id])
    if not key then return UNREADABLE end
    local kind = M.slotOf(key)
    local slots = R.SLOTS[kind]
    if slots == nil and R.RANGED[kind] then
        slots = R.hasRanged() and R.RANGED_SLOT or R.MAIN_HAND
    end
    if slots == nil then return NO end
    local ilvl = floor(known / 1024) % 1024
    if ilvl == 0 then return UNREADABLE end
    local lowest = nil
    for k = 1, #slots do
        local level = R.equipped(slots[k])
        if level == false then return UNREADABLE end
        if lowest == nil or level < lowest then lowest = level end
    end
    return ilvl > lowest and YES or NO
end

function R.hasRanged()
    if R.ranged == nil then
        local doll = _G.C_PaperDollInfo
        local read = type(doll) == "table" and doll.IsRangedSlotShown or nil
        local ok, shown = false, nil
        if type(read) == "function" then ok, shown = pcall(read) end
        R.ranged = ok and BBB.PlainValue(shown) == true
    end
    return R.ranged
end

function R.equipped(slot)
    local equip = R.equip
    if not R.equipRead then
        for k in pairs(equip) do equip[k] = nil end
        R.equipRead = true
    end
    local level = equip[slot]
    if level == nil then
        level = R.readEquipped(slot)
        equip[slot] = level
    end
    return level
end

function R.readEquipped(slot)
    local link = _G.GetInventoryItemLink
    if type(link) ~= "function" then return false end
    local ok, item = pcall(link, "player", slot)
    if not ok then return false end
    if item == nil then return 0 end
    local level = R.effectiveLevel(item)
    if level == nil then
        local ns = _G.C_Item
        local info = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
        if type(info) == "function" then
            local read, _, _, _, ilvl = pcall(info, item)
            if read then level = R.whole(ilvl, 1023, true) end
        end
    end
    return level or false
end

-- The events stay heard for the filters still set.
function R.release()
    R.tries = {}
    R.moved, R.stale = 0, {}
    R.equipRead = false
end

-- Display only: no row, order or filter reads it. `M.byDayHeld` says whether the realm has any such
-- line, so the detail band keeps room only where one can draw.
function M.byDay(id, into)
    if type(into) ~= "table" then return nil end
    local ok, series, endDay = pcall(BBB.PriceMarketByDay, BBB, id, into)
    if not ok then return nil end
    return series, endDay
end

function M.byDayHeld()
    local ok, held = pcall(BBB.PriceMarketByDayHeld, BBB)
    return ok and held == true
end

-- ── Deals (Retail and WoW Forever) ──────────────────────────────────────────
--
-- Each held item's quote, judged by `MarketDeals.lua` on the player's own prices alone, in slices
-- over the model's rows. No auction query, and no press that moves money. A pass runs when the view
-- asks, at each swap and when the minimum changes; items whose data had not loaded are judged again
-- as it lands. Between swaps a row leaves as soon as one of its figures is too old.

-- `list` and `n` are the ids the pass under way walks: the model's own, or the ones the last pass
-- could not judge (`owed`, each id with why it made no row, so its count can be taken back).
-- `fresh` counts the items whose min buyout is young enough to judge, the last of them until
-- `freshEnds`: with none the list says the prices are old, whatever they would have paid. `less`
-- counts the ones that earn something under the player's minimum, and `lifted` lists them while he
-- asks for them (DL.lift). `next*` fill behind the ones on screen.
local DL = { rows = {}, next = {}, state = "idle", gen = 0, wanted = false, cursor = 1,
    list = {}, n = 0, owed = {}, nextOwed = {}, stale = 0, nextStale = 0, fresh = 0, nextFresh = 0,
    freshEnds = 0, less = 0, nextLess = 0, lifted = false,
    q = {}, vq = {}, mq = {}, versions = {}, fns = {}, sortKey = "profit", sortDir = "desc",
    armed = false, paid = nil, paidGen = nil, wakeGen = 0, wakeArmed = false, wakeAt = nil,
    passedAt = false, loadGen = 0, loadArmed = false, loadOver = false, again = false, held = false }
-- Seconds between two passes while item data lands, and how long an empty list says it is still
-- finding deals.
DL.BEAT_SECONDS, DL.LOAD_SECONDS = 3, 30

function DL.rule()
    local rule = BBB.MarketDeals
    return type(rule) == "table" and type(rule.judge) == "function" and rule or nil
end

function DL.offered()
    return DL.rule() ~= nil and not M.switchedOff()
end

function DL.tell(reason)
    DL.gen = DL.gen + 1
    for k = 1, #DL.fns do pcall(DL.fns[k], reason) end
end

function DL.historyGeneration()
    if type(BBB.VendorHistoryGeneration) ~= "function" then return false end
    local ok, generation = pcall(BBB.VendorHistoryGeneration, BBB)
    if ok and generation ~= nil then return generation end
    return false
end

-- What a merchant last paid this character for one of each plain item; the newest sale comes first.
-- Sales bought back or proved by the money alone are left out, as in `BBB:VendorLastPaid`. Made
-- again only when the history moves.
function DL.paidIndex()
    local generation = DL.historyGeneration()
    if DL.paid ~= nil and DL.paidGen == generation then return DL.paid end
    local index = {}
    if BBB.VENDOR_HISTORY_ENABLED ~= false and type(BBB.VendorHistoryRows) == "function" then
        local ok, rows = pcall(BBB.VendorHistoryRows, BBB, { names = false })
        for _, row in ipairs(ok and type(rows) == "table" and rows or {}) do
            if type(row) == "table" and not row.byItemValue and not row.boughtBack
                and (row.variant or 0) == 0 and index[row.itemId] == nil then
                local unit = row.unitCopper
                if type(unit) == "number" and unit >= 0 and unit == math.floor(unit) then
                    index[row.itemId] = unit
                end
            end
        end
    end
    DL.paid, DL.paidGen = index, generation
    return index
end

-- Read only for an item the client holds: reading any other would ask the server.
function DL.dataPrice(id)
    local items = _G.C_Item
    local cached = type(items) == "table" and items.IsItemDataCachedByID or nil
    if type(cached) == "function" then
        local ok, held = pcall(cached, id)
        if not ok or BBB.PlainValue(held) ~= true then return nil end
    end
    local ok, data = pcall(BBB.VendorSellValue, BBB, id)
    data = ok and BBB.PlainValue(data) or nil
    if type(data) ~= "number" or data ~= data or data <= 0 or data >= 2 ^ 53 then return nil end
    return math.floor(data)
end

-- The lower of the item data's figure and what a merchant last paid this character, as Watch Deals
-- reckons it. The second answer says whether a sale proved it.
function DL.vendorOf(id)
    local data = DL.dataPrice(id)
    if data == nil then return nil, false end
    local paid = DL.paidIndex()[id]
    if paid ~= nil then return math.min(paid, data), true end
    return data, false
end

function DL.vendorProven(id)
    return DL.paidIndex()[id] ~= nil
end

-- What a merchant asks for one of an item, of goods he sells without limit, or nil: Shopping leaves such
-- goods to him, so no deal may cost as much.
function DL.merchant(id)
    if type(BBB.MerchantPriceFor) ~= "function" then return nil end
    local ok, copper = pcall(BBB.MerchantPriceFor, BBB, id)
    return ok and copper or nil
end

function DL.kindOf(id)
    local rule = DL.rule()
    if rule == nil or type(rule.kindOf) ~= "function" then return nil end
    return rule.kindOf(BBB, id, W.instantClass)
end

-- Whether the client holds the item's data: a read of any other would ask the server.
function DL.cached(id)
    local items = _G.C_Item
    local read = type(items) == "table" and items.IsItemDataCachedByID or nil
    if type(read) ~= "function" then return true end
    local ok, held = pcall(read, id)
    return ok and BBB.PlainValue(held) == true
end

-- What one of a material is sure to bring (MarketDeals.lua R.sure), read once a pass.
function DL.material(rule, ctx, id)
    local held = ctx.materials[id]
    if held == nil then
        local unit, last = rule.sure(BBB:ItemPriceQuote(id, DL.mq), ctx)
        held = unit and { unit, last } or false
        ctx.materials[id] = held
    end
    if held then return held[1], held[2] end
    return nil
end

-- A good's full stack, nil while the client does not hold its data.
function DL.stackOf(id)
    local items = _G.C_Item
    local read = type(items) == "table" and items.GetItemMaxStackSizeByID or nil
    if type(read) ~= "function" then return nil end
    local ok, stack = pcall(read, id)
    return ok and BBB.PlainValue(stack) or nil
end

-- What breaking a piece of the item down brings, `suffix` its version (0 for the plain one), for
-- the rule's `item.broken`: false where a material of it has no sure price, nil for a piece that is not broken
-- down, and with `item.unread` for one the client gives no answer for. Every piece one bracket covers gives the
-- same, so a pass asks BBB:DisenchantFigures once a bracket.
function DL.broken(rule, ctx, item, suffix)
    if not ctx.disenchants then return nil end
    local id = item.itemId
    if not DL.cached(id) then
        item.unread = true
        return nil
    end
    local link = BBB:ItemVersionString(id, suffix)
    local bracket, loading, unread = BBB:DisenchantBracket(id, link)
    if loading or unread then item.unread = true end
    if type(bracket) ~= "table" then return nil end
    local held = ctx.brackets[bracket]
    if held == nil then
        local made = BBB:DisenchantFigures(id, link)
        local sure, last = rule.sureNet(made, ctx, function(material)
            return DL.material(rule, ctx, material)
        end)
        held = sure and { net = made.net, sure = sure, at = made.at, endsAt = last } or false
        ctx.brackets[bracket] = held
    end
    return held
end

-- The deal of an item that comes in versions: each version an open source prices judged on its own
-- quote (`only` that one, where a row names it), the one the list would put first standing for
-- the item, whose rows, picks and lines are known by its id. `any` is the item's own quote, the
-- cheapest of them all.
DL.WHY_RANK = { own = 0, versions = 0, short = 1, less = 2, stale = 3 }

function DL.judgeVersions(rule, ctx, item, any, only)
    local id, ids, n = item.itemId, DL.versions, 1
    item.vendor, item.proven = DL.dataPrice(id), false
    -- What its materials bring, whatever the version: one that costs as much is not asked for its own.
    local plain = DL.broken(rule, ctx, item, 0)
    -- Only a delivery holds a version's market value: without one the cheapest speaks for all.
    if only == nil and not any.deliveredOpen
        and any.ownBuyout >= math.max(item.vendor or 0, plain and plain.sure or 0) then
        return nil, "short"
    end
    if only ~= nil then ids[1] = only else n = M.versionIds(id, ids) end
    local best, why = nil, "own"
    for k = 1, n do
        local suffix = BBB:ItemSuffixOfBonus(ids[k])
        local q = suffix ~= nil and BBB:ItemPriceQuote(id, DL.vq, ids[k]) or nil
        if q ~= nil and q.variantExact then
            item.kind, item.suffix, item.variant, item.broken = "version", suffix, ids[k], plain
            if plain then
                item.broken = nil
                if (q.ownBuyout or 0) < plain.sure then item.broken = DL.broken(rule, ctx, item, suffix) end
            end
            local row, reason = rule.judge(q, ctx, item)
            if row ~= nil then
                if best == nil or rule.before(row, best) then best = row end
            elseif (DL.WHY_RANK[reason] or 0) > (DL.WHY_RANK[why] or 0) then
                why = reason
            end
        end
    end
    -- The walk reads every item once: its decoded rows go with it.
    if only == nil then BBB:ReleaseVersionPrices(id) end
    return best, best == nil and why or nil
end

-- One item's deal under `ctx`, its quote read into `into` and its kind and what a merchant
-- pays read now: the row, or nil and why not ("unpriced" where no open source prices it).
-- `variant`: the one version to judge, for an item that comes in them.
-- `item.unread`: the client holds no data of the item yet, so what a merchant pays is unknown.
function DL.judge(rule, ctx, id, into, item, variant)
    item.unread = false
    if type(variant) == "string" then
        item.itemId, item.kind, item.suffix, item.variant = id, "retail", nil, variant
        item.vendor, item.proven, item.broken = nil, false, nil
        local exact = M.detailQuote(id, into, variant)
        if not exact then return nil, "unpriced" end
        return rule.judge(exact, ctx, item)
    end
    local q = BBB:ItemPriceQuote(id, into)
    if q == nil then return nil, "unpriced" end
    if not q.ownBuyout then return nil, "own" end
    item.itemId, item.kind, item.suffix, item.variant = id, DL.kindOf(id), nil, nil
    item.vendor, item.proven, item.broken = nil, false, nil
    item.stackOf, item.merchant = DL.stackOf, DL.merchant
    if item.kind == "item" or item.kind == "plain" then
        item.vendor, item.proven = DL.vendorOf(id)
        if item.kind == "plain" then item.broken = DL.broken(rule, ctx, item, 0) end
    end
    local row, why, most
    if item.kind == "versions" then
        row, why = DL.judgeVersions(rule, ctx, item, q, variant)
    else
        row, why, most = rule.judge(q, ctx, item)
    end
    if item.vendor == nil and item.kind ~= "gear" and item.kind ~= "pet" and M.names[id] == nil
        and not W.failed[id] and W.cachedName(id) == nil then
        item.unread = true
    end
    return row, why, most
end

-- What a pass, or a press, judges under: the rule's own readings and what it read once. `lifted` where what
-- pays less than the player's minimum counts too, as the Market's list is asked where nil.
function DL.context(rule, lifted)
    if lifted == nil then lifted = DL.lifted end
    local ctx = rule.context(BBB, nil, lifted)
    ctx.materials, ctx.brackets = {}, {}
    return ctx
end

-- Shop these' judgment: each of `rows`, as the list drew them, judged again on what holds now (a
-- fresh context, its quote, its kind, what a merchant pays), never on the pass's reading, and the
-- version a row names as that version. Answers the deals in
-- the order given and the ids that are none now.
function DL.judgeNow(rows)
    local out, gone = {}, {}
    local rule = DL.rule()
    local ctx = rule ~= nil and not M.switchedOff() and DL.context(rule) or nil
    local item, into = {}, {}
    for _, was in ipairs(type(rows) == "table" and rows or {}) do
        local row = nil
        if ctx ~= nil then row = DL.judge(rule, ctx, was.itemId, into, item, was.variant) end
        if row then out[#out + 1] = row else gone[#gone + 1] = was.retailKey or was.itemId end
    end
    return out, gone
end

-- The lines an earlier press left on the deals list, judged beside the picks: for each of `lines` the deal
-- it is now for the units it still asks for, false for one that a listing of the last hour shows to earn nothing, nil
-- where none says or what the line went by is not known now: a flip's market value, else what the piece breaks into.
-- One under the player's minimum is still a deal, since he may have asked for such.
function DL.judgeOld(lines)
    local out, rule = {}, DL.rule()
    if rule == nil or M.switchedOff() then return out end
    local ctx, item, into = DL.context(rule, true), {}, {}
    for k, line in ipairs(lines) do
        local id, suffix = line.itemId, line.suffix or 0
        item.wanted = line.remaining
        local variant = suffix > 0 and type(BBB.ItemSuffixBonus) == "function" and BBB:ItemSuffixBonus(id, suffix) or nil
        if line.retailKey ~= nil then
            local row, why = DL.judge(rule, ctx, id, into, item, line.retailKey)
            if row ~= nil then
                out[k] = row
            elseif why == "short" and rule.isFresh(into, ctx) and rule.valued(into, ctx, "retail") then
                out[k] = false
            end
        elseif DL.cached(id) and (DL.kindOf(id) == "versions") == (suffix > 0) and (variant ~= nil) == (suffix > 0) then
            local row, why = DL.judge(rule, ctx, id, into, item, variant)
            local q, known = variant ~= nil and DL.vq or into, item.broken ~= false and not item.unread
            if line.capBasis == "market" then known = rule.valued(q, ctx, item.kind) end
            if known and row ~= nil then
                out[k] = row
            elseif known and why == "short" and not item.unread and rule.isFresh(q, ctx) then
                out[k] = false
            end
        end
    end
    return out
end

-- One listed deal judged again on what the house just answered for it (`live`, MarketDeals.lua's
-- `item.live`), under the player's minimum: the row at those figures, or nil, why not and where a press stops.
function DL.judgeLive(was, live)
    local rule = DL.rule()
    if rule == nil or M.switchedOff() then return nil, "unpriced" end
    return DL.judge(rule, DL.context(rule, false), was.itemId, {}, { live = live }, was.variant)
end

-- Start a pass over the model's rows, or over `owed` alone, the items the last one could not
-- judge; a pass under way starts again. A scan of the player's that just landed judges no good
-- until its goods are read: rows on screen stand until then (`held`), whose end swaps the model.
function DL.start(owed)
    local rule = DL.rule()
    if rule == nil then return false end
    DL.wanted, DL.held = true, false
    if M.state ~= "open" or M.switchedOff() then
        -- A model still building is waited for: its swap starts the pass.
        local state = M.state
        if M.switchedOff() then
            state = "off"
        elseif state ~= "closed" and state ~= "error" and state ~= "off" then
            state = "waiting"
        end
        DL.state, DL.rows, DL.stale, DL.fresh, DL.less, DL.owed = state, {}, 0, 0, 0, {}
        DL.tell("state")
        return true
    end
    DL.partial = owed ~= nil and DL.passGen == M.gen and DL.from == M.live
    local ctx = DL.context(rule)
    if ctx.reading and not DL.partial and #DL.rows > 0 then
        DL.state, DL.held = "open", true
        DL.tell("state")
        return true
    end
    DL.state, DL.cursor, DL.next, DL.nextOwed = "building", 1, {}, {}
    DL.keyAt, DL.keyCount, DL.keys = 1, 0, {}
    DL.nextStale, DL.nextFresh, DL.nextLess = 0, 0, 0
    if DL.partial then
        -- The rows stand; what the owed items counted for is taken back.
        local list = {}
        DL.nextStale, DL.nextFresh, DL.nextLess = DL.stale, DL.fresh, DL.less
        for id, held in pairs(owed) do
            list[#list + 1] = id
            if held.why == "stale" then DL.nextStale = DL.nextStale - 1 end
            if held.why == "less" then DL.nextLess = DL.nextLess - 1 end
            if held.fresh then DL.nextFresh = DL.nextFresh - 1 end
        end
        for k = 1, #DL.rows do DL.next[k] = DL.rows[k] end
        DL.list, DL.n = list, #list
    else
        DL.list, DL.n, DL.freshEnds = M.live.ids, M.live.n, 0
    end
    DL.ctx = ctx
    DL.from, DL.passGen = M.live, M.gen
    -- A history whose generation cannot be read is read again at each pass.
    if DL.paidGen == false then DL.paid = nil end
    DL.tell("state")
    DL.turn()
    return true
end

DL.turnFn = function()
    DL.armed = false
    DL.turn()
end

-- One item of the pass: its row, or what it counts for.
function DL.step(rule, ctx, id, item, variant)
    local row, why = DL.judge(rule, ctx, id, DL.q, item, variant)
    local q, fresh = DL.q, false
    if why ~= "unpriced" and why ~= "own" and q.ownBuyout and (q.ownFromScan or not q.packaged) then
        fresh = rule.isFresh(q, ctx)
        if fresh then
            DL.nextFresh = DL.nextFresh + 1
            DL.freshEnds = math.max(DL.freshEnds, rule.ownStamp(q) + ctx.fresh)
        end
    end
    if row then
        DL.next[#DL.next + 1] = row
    elseif why == "stale" then
        DL.nextStale = DL.nextStale + 1
    elseif why == "less" then
        DL.nextLess = DL.nextLess + 1
    end
    if item.unread and (DL.WHY_RANK[why] or 0) > 0 then
        DL.nextOwed[id] = { why = why, fresh = fresh }
    end
    return why
end

-- One slice of the pass: rows while the turn's clock budget and row cap hold, the rest on
-- the next frame through one timer at a time. An item no open source prices is passed
-- over; a model that closed or a switched-off lane ends the pass. The view's first pass, with
-- nothing on screen yet, has a first build's budget.
function DL.turn()
    while DL.state == "building" do
        if DL.passGen ~= M.gen or DL.from ~= M.live then return DL.start() end
        local rule, ctx = DL.rule(), DL.ctx
        local perTurn = bound(BBB.MARKET_DEALS_ROWS_PER_TURN, 600)
        local budget = bound(BBB.MARKET_WORK_BUDGET_MS, 2)
        if #DL.rows == 0 and not M.inCombat() then
            budget = math.max(budget, bound(BBB.MARKET_FIRST_BUILD_BUDGET_MS, 4))
        end
        local t0 = M.clockNow()
        local item, done = {}, 0
        while DL.cursor <= DL.n and done < perTurn do
            if t0 ~= nil and done > 0 then
                local now = M.clockNow()
                if now == nil or now < t0 or now - t0 > budget then break end
            end
            local id, variant = DL.list[DL.cursor], nil
            -- A cage can have thousands of keys. Each consumes one normal row of this frame's budget.
            if M.retailItems and M.retailItems[id] ~= nil then
                if DL.keyAt == 1 then DL.keyCount = M.versionIds(id, DL.keys) end
                if DL.keyAt <= DL.keyCount then variant = DL.keys[DL.keyAt] end
                DL.keyAt = DL.keyAt + 1
                if DL.keyAt > DL.keyCount then DL.keyAt = 1 end
            end
            if DL.keyAt == 1 then DL.cursor = DL.cursor + 1 end
            done = done + 1
            if DL.step(rule, ctx, id, item, variant) == "unpriced" and (M.switchedOff() or M.state ~= "open") then
                return DL.start()
            end
        end
        if DL.cursor > DL.n then
            DL.rows, DL.stale, DL.fresh, DL.next = DL.next, DL.nextStale, DL.nextFresh, {}
            DL.owed, DL.nextOwed, DL.less = DL.nextOwed, {}, DL.nextLess
            rule.sort(DL.rows, DL.sortKey, DL.sortDir)
            DL.state = "open"
            DL.passedAt = M.frameNow() or false
            -- The last item data landed during this pass: one more pass, and never another by
            -- itself.
            if next(DL.owed) ~= nil and not DL.again and (W.namesPending()) <= 0 then
                DL.again = true
                return DL.start(DL.owed)
            end
            DL.armLoadEnd()
            DL.tell("rows")
            DL.armWake()
            return
        end
        -- A slice already waits for the next frame: it carries the pass on.
        if DL.armed then return end
        DL.armed = true
        if BBB.ClientAfter(0, DL.turnFn) then return end
        DL.armed = false
    end
end

-- The model's ages moved: a row past its last second leaves, counted as stale where a scan could
-- show it again, and once the last young listing has aged the list has none.
function DL.age()
    local rule = DL.rule()
    if rule == nil or DL.state ~= "open" then return end
    local ok, now = pcall(BBB.ServerNow, BBB)
    if not ok or type(now) ~= "number" then return end
    local kept, moved = {}, false
    if DL.fresh > 0 and now > DL.freshEnds then
        DL.fresh, moved = 0, true
        -- Nor does an item still owed count among them, to be taken back when it is judged again.
        for _, held in pairs(DL.owed) do held.fresh = false end
    end
    for _, row in ipairs(DL.rows) do
        if now > row.endsAt then
            if rule.renewable(row, DL.ctx, now) then DL.stale = DL.stale + 1 end
            moved = true
        else
            kept[#kept + 1] = row
        end
    end
    if moved then
        DL.rows = kept
        DL.tell("rows")
    end
    DL.armWake()
end

-- The list's own wake just past the first listed row's last second (with no row, the last young
-- listing's), so the row leaves then and not at the age words' next tick, which a delivery of one
-- stamp sets at that second itself. It ages the list and decides nothing else. One at a time: a later
-- arm or the view left leaves the one in flight doing nothing, and one that wakes before
-- its time (a harness draining every timer at once) does nothing and arms nothing.
function DL.armWake()
    local first = nil
    if DL.wanted and DL.state == "open" then
        for _, row in ipairs(DL.rows) do
            if first == nil or row.endsAt < first then first = row.endsAt end
        end
        if first == nil and DL.fresh > 0 then first = DL.freshEnds end
    end
    if first == nil then
        DL.wakeGen, DL.wakeArmed = DL.wakeGen + 1, false
        return
    end
    local at = first + 1
    if DL.wakeArmed and DL.wakeAt == at then return end
    local ok, now = pcall(BBB.ServerNow, BBB)
    local frame = M.frameNow()
    if not ok or type(now) ~= "number" or frame == nil then return end
    local delay = math.max(1, at - now)
    local gen, due = DL.wakeGen + 1, frame + delay
    if BBB.ClientAfter(delay, function()
        if gen ~= DL.wakeGen then return end
        DL.wakeArmed = false
        local clock = M.frameNow()
        if clock and clock < due - 0.5 then return end
        DL.age()
    end) then
        DL.wakeGen, DL.wakeArmed, DL.wakeAt = gen, true, at
    end
end

-- Items the last pass could not judge are still loading, so an empty list does not yet mean there
-- are no deals.
function DL.loading()
    return next(DL.owed) ~= nil and not DL.loadOver and (W.namesPending()) > 0
end

function DL.armLoadEnd()
    if next(DL.owed) == nil or DL.loadArmed then return end
    DL.loadArmed = true
    local gen = DL.loadGen
    if not BBB.ClientAfter(DL.LOAD_SECONDS, function()
        if gen ~= DL.loadGen then return end
        DL.loadOver = true
        if DL.wanted then DL.tell("rows") end
    end) then
        DL.loadOver = true
    end
end

-- Item data landed: the items owed are judged again, a beat after the last pass while more is
-- owed and at once when the walk owes none. The rows on screen stand until it ends.
function DL.onNames()
    if next(DL.owed) == nil or DL.state ~= "open" then return end
    local now = M.frameNow()
    if (W.namesPending()) > 0 and now and DL.passedAt and now - DL.passedAt < DL.BEAT_SECONDS then
        return
    end
    DL.again = false
    DL.start(DL.owed)
end

function DL.onModel(reason)
    if not DL.wanted then return end
    if reason == "swap" or reason == "closed" or reason == "error" or reason == "released" then
        DL.loadGen, DL.loadArmed, DL.loadOver, DL.again = DL.loadGen + 1, false, false, false
        DL.start()
    elseif reason == "names" then
        DL.onNames()
    elseif reason == "tick" then
        if DL.held then DL.start() else DL.age() end
    end
end
M.onChange(DL.onModel)

-- The minimum is Watch Deals' own setting.
function DL.onPreference(id)
    if id ~= "watch.deals.profit" or not DL.wanted then return end
    local rule = DL.rule()
    if rule == nil or (DL.ctx ~= nil and DL.ctx.minimum == rule.minProfit(BBB)) then return end
    DL.start()
end
if type(BBB.OnPreferenceChanged) == "function" then BBB:OnPreferenceChanged(DL.onPreference) end

-- The Deals view's reads for the frames: the rows in order (fresh copies are not made:
-- the frames only draw them), the pass's state, the rows held back for their listing's age, the
-- minimum in force, a generation that moves whenever any of them does, DL.loading, whether no
-- listing at all is young enough, whether the own scan's goods are still being read, how many
-- items earn something under the minimum, and whether the rows are held through such a reading.
function DL.read()
    local ctx = DL.ctx
    return DL.rows, DL.state, DL.stale, ctx and ctx.minimum or nil, DL.gen, DL.loading(),
        DL.state == "open" and DL.fresh == 0, ctx ~= nil and ctx.reading == true, DL.less, DL.held
end

-- The player asks for what pays less than his minimum, or leaves the list that shows it.
function DL.lift(on)
    on = on == true
    if DL.lifted == on then return end
    DL.lifted = on
    if DL.wanted then DL.start() end
end

function DL.stop()
    DL.wanted, DL.lifted, DL.held = false, false, false
    if DL.state == "building" then DL.state = "idle" end
    DL.wakeGen, DL.wakeArmed = DL.wakeGen + 1, false
end

-- Two lists show the rows: the Market's own ("market") and the auction house's Deals tab ("house").
-- The first to ask starts the passes and the last to leave ends them; one joining takes the rows
-- as they stand. What pays less is the Market's own question, and goes with it.
DL.asked = {}
function DL.enter(who)
    local going = next(DL.asked) ~= nil and DL.wanted
    DL.asked[who] = true
    if going and who ~= "market" then return true end
    return DL.start()
end

function DL.leave(who)
    DL.asked[who] = nil
    if next(DL.asked) == nil then return DL.stop() end
    if who == "market" then DL.lift(false) end
end

-- The auction house's Deals tab on screen or off it: the model built where no Market ever was.
function DL.atHouse(shown)
    if not shown then return DL.leave("house") end
    M.register()
    M.validate()
    return DL.enter("house")
end

-- A list the frames stand in the table's place: the model counts it as a shown mount
-- (M.anyVisible), and its hide and show are the model's as the table's are.
function M.standIn(list)
    if type(list) ~= "table" then return false end
    for k = 1, #M.standIns do
        if M.standIns[k] == list then return false end
    end
    M.standIns[#M.standIns + 1] = list
    local function shown()
        M.hiddenAt = false
        if M.workRemains() then M.arm() end
        if M.state == "open" then M.armTick() end
    end
    if type(list.HookScript) == "function" then
        pcall(list.HookScript, list, "OnHide", function() M.onHidden() end)
        pcall(list.HookScript, list, "OnShow", shown)
    end
    -- One already on screen had its show before the hook.
    if M.visible(list) then shown() end
    return true
end

function DL.onChange(fn)
    if type(fn) ~= "function" then return false end
    for k = 1, #DL.fns do
        if DL.fns[k] == fn then return true end
    end
    DL.fns[#DL.fns + 1] = fn
    return true
end

-- ── The seam UI/MarketFrames.lua takes ──────────────────────────────────────

BBB._marketShared = {
    tokenStamp = function(at)
        M.tokenAt = at
        if at then M.armTick() end
    end,
    dealsOffered = DL.offered,
    dealsStart = function() return DL.enter("market") end,
    dealsStop = function() return DL.leave("market") end,
    dealsAtHouse = DL.atHouse,
    dealsLive = DL.judgeLive,
    dealsRead = DL.read,
    dealsOnChange = DL.onChange,
    standIn = M.standIn,
    dealsJudge = DL.judgeNow,
    dealsOld = DL.judgeOld,
    dealsLift = DL.lift,
    vendorProven = DL.vendorProven,
    vendorData = DL.dataPrice,
    -- What a row's hover says of an item's prices, for a list of the frames' own.
    hoverLines = function(id, write) return P.hoverLines(nil, id, nil, write) end,
    attach = M.attach,
    validate = M.validate,
    progress = M.progress,
    behind = M.behind,
    sourcesAhead = M.sourcesAhead,
    lastBuildMs = M.lastBuildMs,
    footprint = M.footprint,
    namesPending = W.namesPending,
    detailQuote = M.detailQuote,
    pastListing = M.pastListing,
    versionIds = M.versionIds,
    blackwater = M.blackwater,
    anyVariant = M.anyVariant,
    byDay = M.byDay,
    byDayHeld = M.byDayHeld,
    counts = M.counts,
    idAt = M.idAt,
    qualityOf = M.qualityOf,
    knows = M.knows,
    sublineWidth = M.sublineWidth,
    sortKeys = SORT_KEYS,
    setNode = M.setNode,
    countFor = M.countFor,
    setLinkFilter = M.setLinkFilter,
    filterReading = M.filterReading,
    filterBlame = M.filterBlame,
    onChange = M.onChange,
    state = M.stateOf,
    warm = M.warm,
    cool = M.cool,
}
