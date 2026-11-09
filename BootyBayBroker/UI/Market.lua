-- UI/Market.lua — the Market browser's model: every item an open price source holds for
-- this realm, listed through BBB:PricedItemIds and read through BBB:ItemPriceQuote into
-- six parallel numeric arrays, built in budgeted turns behind the view on screen and
-- swapped in one step. The arrays only order and filter: every row on screen re-reads its
-- own quote when it is bound, so a closed source, the kill switch or a newer chunk leaves
-- the screen on the next repaint by construction. Names are the client's own, read for
-- the session by a bounded warmer and never stored. The frames (UI/MarketFrames.lua) take
-- this file's names off `BBB._marketShared` as they load; nothing else is published.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Resolved at call time: the UI files load before the locales.
local label = BBB.LocaleLabel

local floor = math.floor
local find, lower, gsub, match = string.find, string.lower, string.gsub, string.match

local M = {}   -- the model, its build and its mounts
local W = {}   -- the name warmer
local S = {}   -- the sort permutations
local P = {}   -- the provider's methods, copied onto each provider

-- Every bound is read through StoredBound when it is used, so AppData.lua and a test can
-- move it.
local function bound(value, shipped)
    return BBB.StoredBound(value, shipped)
end

-- ── Vocabulary ──────────────────────────────────────────────────────────────

-- Source codes: a row's leading figure came from a finite delivery, a continuous one, the
-- player's own sweep or a guildmate's.
local DELIVERED, CONTINUOUS, SCAN, PEER = 1, 2, 3, 4
local SOURCE_NAMES = { "delivered", "continuous", "scan", "peer" }

-- A column key the frames declare, and the field its order is read from.
local SORT_FIELD = { item = "name", buyout = "buyout", market = "market",
    auctions = "auctions", updated = "age", price = "price" }
local SORT_KEYS = { "item", "buyout", "market", "auctions", "updated", "price" }

local RING_SIZE = 64
-- The rows a turn may walk over already-named items when the client offers no clock.
local BULK_STEPS_PER_TURN = 4096
-- Moves a slice of the merge sort makes where no clock answers.
local SORT_MOVES_PER_SLICE = 4000
-- Under a clock the row and move counts above stand this many times over, a ceiling no
-- client's budget reaches, so a clock that misreads still ends the turn.
local CLOCKED_CEILING = 16
-- The turns one call may run inline on a client with no timer.
local INLINE_TURN_CAP = 4096
-- An id validate() reads when the model holds no row: any id answers the open bits.
local PROBE_ITEM = 25
-- An item's quality byte once its second read found nothing either: drawn plain.
local QUALITY_UNREAD = 255
-- An item key's units per class: a key below it names no class.
local CLASS_STEP = 16384

-- ── The search fold ─────────────────────────────────────────────────────────
--
-- string.lower lowers ASCII alone, and the client ships German, French, Spanish, Italian,
-- Portuguese and Russian names: Latin-1 capitals (U+00C0..U+00DE but the multiplication
-- sign), the French Œ and Ÿ, and Cyrillic capitals (U+0410..U+042F and U+0401) are
-- lowered by their two UTF-8 bytes. Ÿ and the Cyrillic capitals from U+0420 lower into
-- another lead byte; a two-byte letter the table does not name is kept as it is.
local FOLD = {}
do
    local char = string.char
    for b = 0x80, 0x9E do
        if b ~= 0x97 then FOLD["\195" .. char(b)] = "\195" .. char(b + 0x20) end
    end
    for b = 0x90, 0x9F do FOLD["\208" .. char(b)] = "\208" .. char(b + 0x20) end
    for b = 0xA0, 0xAF do FOLD["\208" .. char(b)] = "\209" .. char(b - 0x20) end
    FOLD["\208\129"] = "\209\145"
    FOLD["\197\146"] = "\197\147"
    FOLD["\197\184"] = "\195\191"
end

function M.fold(text)
    text = lower(text)
    if find(text, "[\195\197\208]") then text = gsub(text, "[\195\197\208][\128-\191]", FOLD) end
    return text
end

-- The name order's key: the fold with each Latin letter's accent taken off (and the
-- ligatures written out), so Étoffe files under e. A name the strip leaves unchanged keys
-- by its fold; any other by the stripped form, a NUL, then its fold, which orders by
-- (stripped, folded) against both kinds byte for byte: the strip only writes ASCII where
-- the fold held a lead byte above every ASCII one.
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

-- The provenance of a source's newest or oldest row, in the fields BBB:PriceAgeText reads.
local function newStamp()
    return { source = false, asOf = false, fromScan = false, fromPeer = false,
        peerFrom = false, fetchedAt = false }
end

-- One array set: the live model, or the build filling behind it. `false` is absent.
-- `folded` is each row's folded name where known, filled as the rows are read and by
-- every search that finds a name the column still lacks; `nameGen` is the count of names
-- learned when its name order was made. `withMarket` and `withAuctions` count the rows
-- carrying a market value and an auction count: a column none carries orders nothing.
-- `class` is each row's item key (M.keyOf), false where unread; `keyRows` counts the rows
-- per key, and `classKeys[class + 1]` lists the keys of each class, made at the swap.
-- `everyMinute` counts the rows a continuous source dates (their words move each
-- minute); `rowNewest` / `rowOldest` bound the finite delivered rows' own stamps, which
-- date their market values and counts whichever figure leads.
function M.newSet()
    return {
        n = 0, high = 0, nameGen = false,
        ids = {}, buyout = {}, market = {}, auctions = {}, age = {}, folded = {}, class = {},
        perm = {}, cut = {}, order = {},
        unpriced = 0, marketOnly = 0, marketOnlyBy = { 0, 0, 0, 0 },
        withMarket = 0, withAuctions = 0,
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
-- The model's generation (a swap, a close, a release), the names learned this session and
-- every change to an order the views read (the live set's): a view narrows only from one
-- built under all three.
M.gen, M.nameGen, M.permGen = 0, 0, 0
M.needKeys, M.keyAt = {}, 1
M.mounts = {}
M.changeFns = {}
M.hooked = setmetatable({}, { __mode = "k" })
M.registered = false
M.armed, M.inTurn, M.rearm, M.inlining = false, false, false, false
M.tickArmed, M.tickDue, M.tickGen = false, false, 0
M.hiddenAt = false
M.sawClosed = false
M.t0, M.budget = false, 2
-- The build's own CPU off the profiling clock: the enumeration and each turn's build
-- slice summed (a build spread over frames reports its work, not the wall time), the
-- open slice's start, and the last swapped build's total. False where no clock answers.
M.spent, M.sliceAt, M.buildMs = false, false, false
-- Session names, their fold, their name-order key where it differs from the fold
-- (M.collate), and each item's class, subclass, inventory slot and quality as one number:
-- (((class + 1) * 256 + subclass) * 64 + slot) * 256 + quality + 1, the key above the
-- low byte 0 where unread and the quality byte 0 where unread (QUALITY_UNREAD once read
-- twice for nothing). Every part keeps its range, so the whole stays under 2^30.
M.names, M.folded, M.keys, M.meta, M.classless = {}, {}, {}, {}, {}
-- Bumped when an item is classed after its row was counted: every node's count and
-- accept set is made again from the recounted keys.
M.keyGen = 0
-- Per node the frames hand over: its count and accept set as of a model and key
-- generation. Weak keys, so a tree the frames let go takes its entries with it.
M.nodeMemo = setmetatable({}, { __mode = "k" })
-- Each key's stamp from the last walk that counted it, so overlapping tuples count it once.
M.seen, M.seenStamp = {}, 0
-- The Updated cell's bare phrase per (source, own scan, stamp basis, whole minutes), the
-- guildmate a peer phrase names, and the compact subline per (figure word, phrase).
M.intern, M.internFrom = {}, {}
M.sublines = { {}, {} }
-- A row's hover strings per item, and the bag line per count, dropped with the phrases:
-- a wheel tick under a resting pointer re-says a hover it said before without building.
M.hovers, M.hoverN, M.bagLines = {}, 0, {}
M.slot = ""
-- One quote table per reader: a nil answer leaves `into` holding the last item, so no
-- reader may share another's.
M.BUILD, M.BIND, M.CHECK, M.HOVER = {}, {}, {}, {}
-- Each source's rows and its newest and oldest row's provenance (quote-shaped, for
-- BBB:PriceAgeText), false where it holds no dated row.
M.perSource = {
    delivered = { rows = 0, stamp = false, oldest = false },
    continuous = { rows = 0, stamp = false, oldest = false },
    scan = { rows = 0, stamp = false, oldest = false },
    peer = { rows = 0, stamp = false, oldest = false },
    marketOnly = 0, withMarket = 0, withAuctions = 0,
}
M.newestStamp = false
-- What the next swap's rows can lead from, before any row is read: the sources the last
-- enumeration found open and able to lead, the guildmate it named, whether this edition's
-- delivery dates each row apart, and those answers as one key. Kept across a release, so a
-- rebuild plans by them until its own enumeration answers.
M.aheadKnown, M.aheadD, M.aheadS, M.aheadP, M.aheadDated = false, false, false, false, false
M.aheadFrom, M.aheadKey = false, false
-- The kinds of source the last swap's rows led from, and the key of the enumeration they
-- stood under: while it answers the same, they are what the next swap's rows lead from.
M.ledKey, M.ledFrom, M.ledD, M.ledC, M.ledS, M.ledP = false, false, false, false, false, false

-- The drawn text of a cell, through the label's own resolver: a hoisted reader of one
-- slot, so a bind hands an interned string over without building anything.
M.slotText = function() return M.slot end

function M.draw(region, text)
    if type(region) ~= "table" or type(region.SetResolver) ~= "function" then return end
    M.slot = text or ""
    region:SetResolver(M.slotText)
    M.slot = ""
end

-- The client's frame clock, or nil.
function M.frameNow()
    local clock = _G.GetTime
    if type(clock) ~= "function" then return nil end
    local ok, now = pcall(clock)
    if ok and type(now) == "number" and now == now then return now end
    return nil
end

-- The profiling clock a turn is budgeted by, or nil where the client offers none.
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

-- On screen: every ancestor shown (IsVisible), IsShown only where the client lacks it.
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

function M.anyVisible()
    return M.visibleProvider() ~= nil
end

function M.notify(reason, provider, id)
    local fns = M.changeFns
    for k = 1, #fns do pcall(fns[k], reason, provider, id) end
end

-- The rows on screen rebound in place; the list says a resting pointer's hover again
-- from the rebound row (the client fires no OnEnter for a row whose figures moved
-- under it).
function M.refreshVisible()
    local mounts = M.mounts
    for k = 1, #mounts do
        local list = mounts[k].list
        if M.visible(list) and type(list.Refresh) == "function" then
            pcall(list.Refresh, list)
        end
    end
end

-- A rebuild started behind a standing model: the rows on screen re-read their quotes now,
-- and the frames hear it so whatever else they draw from a quote follows.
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
    if p.workingShown or p.detached then return end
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

-- A live sort job counts only through a mount still waiting for its order.
function M.workRemains()
    if M.dirty or M.building or M.sawClosed or W.landed then return true end
    if M.state == "open" and M.liveSortOwed() then return true end
    return W.hasWork() or W.followDue()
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
    if W.landed then M.namesMoved() end
    W.followUp()
end

-- A raise inside a turn ends the build; a model already standing keeps standing.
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

-- No follow-up stays owed past a close or a raise: the next swap rebuilds every view.
function M.forgetNames()
    W.followOwed = false
    local mounts = M.mounts
    for k = 1, #mounts do mounts[k].namesStale = false end
end

function M.turn()
    M.armed = false
    if M.inTurn then return end
    if not M.anyVisible() then return end
    M.inTurn = true
    local ok = pcall(M.runTurn)
    M.inTurn, M.t0 = false, false
    if not ok then M.fail() end
    local again = M.rearm
    M.rearm = false
    if (again or M.workRemains()) and M.anyVisible() then M.arm() end
end

-- Without a timer the turns run here, under a cap, as Scanner.lua's degraded mode does.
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
    if not M.anyVisible() then return false end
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

-- The per-class key lists are emptied in place and refilled at the next swap.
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

-- Phase 0: the enumeration, synchronous, then the build starts over the new ids. Nil
-- drops the model into the closed state now.
function M.phase0()
    M.dirty, M.sawClosed = false, false
    if M.switchedOff() then return M.close("off") end
    if type(BBB.PricedItemIds) ~= "function" then return M.close("closed") end
    M.sliceAt = M.clockNow() or false
    local ok, n, openD, openS, openP, leadS, leadP, from =
        pcall(BBB.PricedItemIds, BBB, M.scratch)
    if not ok or type(n) ~= "number" then return M.close("closed") end
    -- A scan the enumeration proves leads no row is not planned for.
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

-- One slice of the build, its CPU added to the build's.
function M.timedStep()
    M.sliceAt = M.clockNow() or false
    M.buildStep()
    M.clockOut()
end

-- The open slice ends: what it took joins the build's total.
function M.clockOut()
    local at = M.sliceAt
    M.sliceAt = false
    if not at or not M.spent then return end
    local now = M.clockNow()
    if now ~= nil and now >= at then M.spent = M.spent + (now - at) end
end

-- The client's equip-location words (GetItemInfoInstant's fourth answer) by
-- Enum.InventoryType, each the word C_Item.GetItemInventorySlotKey gives its number; ""
-- and the modern clients' non-equip word are IndexNonEquipType.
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

-- Class, subclass and inventory slot from the client's own data at first sight, so the
-- category counts are exact at the swap; quality waits for the name. The slot is the
-- same answer's equip location: only a word the table does not name costs a second call.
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

-- The client's Enum.InventoryType for an item, or 0 (IndexNonEquipType).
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

-- An item's key off its meta: ((class + 1) * 256 + subclass) * 64 + slot, or false where
-- its class was not read.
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

-- One row of phase 1, read off the build's quote.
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
    local stamp = BBB:QuoteFigureStamp(q)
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
    if not buyout then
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

-- Phase 1: one quote per enumerated id, by the clock every 32 rows, else a row count.
-- Answers true once every id is read. A nil quote means every source closed mid-build.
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
        if q.buyout or q.market then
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
    -- Under a clock each order and the swap start a turn of their own: none is cut by the
    -- budget, so none may follow work that already spent some of it.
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
        -- The sources as the swap finds them: none open closes the model, and one that
        -- opened or closed since the first row was read reads the market again. A build
        -- with no row to quote takes its open bits here.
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

-- A view redone in the order it already stands in (names landed): the selected row keeps
-- its slot where it is on screen, else the first visible item stays first, with one
-- repaint. A hidden mount is only redone.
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
    -- The view the model re-masked on its own: what the frames count from it moved.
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

-- The same provider handed back (the list re-issues its filter and its sort), the first
-- visible item scrolled to, and a selected item that left the data dropped and reported.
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
    per.withAuctions = open and live.withAuctions or 0
    M.newestStamp = newest
end

-- A source the enumerator answers closed leaves the counts at once, so between a trigger
-- and its swap the stamp names only a source still open, and the rows with no buyout
-- are only those an open source leads; the rest stand as filled.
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

-- Bridge.lua and ScanPrices.lua grant the open-ended provenance on WoW Forever alone, where
-- the delivery dates each row apart and the sweep has no window: before any row is read,
-- the edition is what says the rows will carry it.
function M.datedEdition()
    local read = BBB.GetGameVersion
    if type(read) ~= "function" then return false end
    local ok, version = pcall(read, BBB)
    return ok and version == "forever"
end

-- What the next swap's rows can lead from, before any row is read: a finite delivery, a
-- continuous one (each row dated apart), the player's own sweep, a guildmate's, whether
-- that sweep is open-ended, and the guildmate's name (false where none leads). The kinds
-- the last swap's rows led from while the enumeration answers as it did then, else the
-- kinds it found able to lead. Nil before any enumeration answered.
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

-- Phase 3: the build becomes the model in one step.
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
    -- The ring holds rows bound before the swap; the restore's binds queue the rows on
    -- screen again.
    W.clearRing()
    for k = 1, #mounts do
        local p = mounts[k]
        M.rebuildView(p)
        M.clearWorking(p)
    end
    for k = 1, #mounts do M.restore(mounts[k]) end
    -- With every name known there is no walk to start over.
    if W.namesPending() > 0 then W.resetBulk() end
    -- Names that landed after the build read them leave its name order owed.
    if M.nameOrderStale() and M.wanted("name") then W.followOwed = true end
    M.notify("swap")
    if M.anyVisible() then M.armTick() end
end

-- No source open (or the kill switch): the model empties at once and says why.
function M.close(state)
    S.dropJob()
    M.disarmTick()
    M.building, M.phase, M.first, M.dirty = false, 0, false, false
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

-- Everything a re-open can rebuild goes: the arrays, views, permutations, names and folds.
-- Each mount's place is taken first, off the view about to go, and the rebuild's swap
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
    M.scratch = {}
    M.names, M.folded, M.keys, M.meta, M.classless = {}, {}, {}, {}, {}
    M.seen = {}
    M.clearIntern()
    S.tmp = {}
    S.vals, S.ids = S.NONE, S.NONE
    W.release()
    M.state, M.dirty = "idle", true
    M.building, M.phase, M.first = false, 0, false
    M.gen = M.gen + 1
    M.hiddenAt = false
    M.fillPerSource()
    for k = 1, #mounts do
        local p = mounts[k]
        p.view, p.viewN, p.viewHigh, p.viewGen = {}, 0, 0, -1
    end
    M.notify("released")
end

-- Only a model this large is released; a smaller one is kept for the session.
function M.idleExpired()
    if not M.hiddenAt then return false end
    local now = M.frameNow()
    if now == nil then return false end
    -- A closed model zeroes its counts and keeps its columns, so its size is the high mark.
    return now - M.hiddenAt >= bound(BBB.MARKET_IDLE_RELEASE_SECONDS, 300)
        and math.max(M.live.n, M.live.high, M.next.high)
            >= bound(BBB.MARKET_RELEASE_MIN_ROWS, 8000)
end

-- ── Triggers ────────────────────────────────────────────────────────────────

-- A price source moved. Inert until a mount is on screen: the model is only marked, and
-- the show runs the enumeration before its list binds. Never the enumeration inside a
-- listener: a ruleset change notifies before it settles.
function M.trigger()
    M.clearIntern()
    if not M.anyVisible() then
        if M.idleExpired() then M.release() end
        M.dirty = true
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
    -- Absent on Retail, and loaded after this file elsewhere: asked at the first attach.
    if type(BBB.RegisterScanSnapshotListener) == "function" then
        pcall(BBB.RegisterScanSnapshotListener, BBB, M.onSourcesChanged)
    end
end

-- One quote's open bits against the model's: nil closes the model now, a changed bit
-- rebuilds it, and equal bits leave the caller its plain repaint.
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

-- A mount came on screen: the enumeration runs now if anything moved; a build paused
-- while hidden resumes unless the open bits moved; a clean model arms nothing.
function M.onShown(p)
    if p.detached or not M.visible(p.list) then return end
    if M.idleExpired() then M.release() end
    -- A hover said before the hide names the age it had then.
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
    -- A mount joining a first build stands the same working state, never its empty one.
    if M.building and M.first then M.showWorking(p) end
    -- Names that landed while it was hidden: its search is redone now, its name order by
    -- the next follow-up.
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
end

-- ── The age tick ────────────────────────────────────────────────────────────
--
-- At the earliest moment any phrase the model draws changes: once a minute while a
-- continuous source dates a row, and at each finite stamp's own next age rung (each
-- source's leading rows, and the delivered rows' own stamp behind their market values
-- and counts); a source holding more than one stamp ticks once a minute, since the rungs
-- between its newest and oldest are not known. The interned phrases drop and the visible
-- rows rebind. A timer cannot be cancelled, so each arm carries a generation and a wake
-- whose generation was overtaken does nothing; an earlier due than the armed one arms
-- again.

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

-- Every wake still in flight does nothing.
function M.disarmTick()
    M.tickGen = M.tickGen + 1
    M.tickArmed, M.tickDue = false, false
end

-- A tick that wakes before its time (a harness draining every timer at once) does
-- nothing and arms nothing.
M.tick = function()
    M.tickArmed = false
    local now, due = M.frameNow(), M.tickDue
    if now and due and now < due - 0.5 then return end
    M.tickDue = false
    -- The ages moved whether or not a Market is on screen: no phrase outlives its minute.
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

-- BBB:PriceAgeText(q, nil, true, true) for the leading figure: the bare phrase, since the
-- Updated header and the subline's figure word already say what the age dates. Built once
-- per every input it reads: the source, whether it is the player's own scan, which stamp
-- dates it, whose scan a peer row is, and the whole minutes of its age (the still form
-- counts no finer).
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

-- The compact subline: the figure's word and its phrase, once per pair.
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
-- One ascending order per field per set, absent values last, ties by item id: a total
-- order, so every correct sort answers the same permutation. Descending is the present
-- block read backwards, then the absent block.

-- What the comparator reads, pointed at a set's arrays only while it sorts them, then at
-- one empty table so a swap or a release leaves no set reachable through them.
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

-- Row `i`'s folded name, or false: the set's column first, else the session's, written
-- back so the next read stays on the column.
function S.foldedAt(set, i)
    local dense = set.folded
    local f = dense[i]
    if f then return f end
    f = M.folded[set.ids[i]]
    if f == nil then return false end
    dense[i] = f
    return f
end

-- Row `i`'s name-order key (M.collate's, else the fold), or false.
function S.keyAt(set, i)
    local f = S.foldedAt(set, i)
    if not f then return false end
    return M.keys[set.ids[i]] or f
end

-- The values `field` orders by: a column of the set, or one written into `into`.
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

-- `nameGen`: the names learned when a name order's values were read.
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

-- The live set keeps the order its mounts read and the one before it.
function M.remember(field)
    local order = M.live.order
    for k = #order, 1, -1 do
        if order[k] == field then table.remove(order, k) end
    end
    order[#order + 1] = field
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

-- THE NAME RE-SORT. Names landing reorder a name sort: the order is made again in slices
-- under the turn's clock at every size, the old one kept on screen as `staleName`
-- meanwhile. Its first stage copies the old order (nearly sorted, so the insertion runs
-- are cheap) and reads each row's folded name into the job's own values; its arrays
-- rotate with the set's, so a re-sort in steady state builds nothing.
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

-- The re-sort's order stands: the order it replaced becomes the job's scratch while names
-- still arrive, and the scratch goes once no row waits for a name and no re-sort is due.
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

-- Every job ends here. A re-sort abandoned before its order stood puts the old one back.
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

-- One slice of the bottom-up merge sort: 32-row insertion runs, then merges of doubling
-- width, by the turn's clock or a move count. Answers true when the order is complete.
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

-- The order of `field` on `set`: at once where the set is small, else a job carried
-- across turns while the previous order stays on screen. `stepNow` lets the caller spend
-- the turn's budget on it. Answers true when the order stands.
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
    -- The build's order takes the slicer first; the live one waits for the swap. A live
    -- order a mount still waits for is finished before another starts, so one mount's
    -- request never restarts another's.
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

-- Whether any mount sorts by `field`.
function M.wanted(field)
    local mounts = M.mounts
    for k = 1, #mounts do
        if mounts[k].sortField == field then return true end
    end
    return false
end

-- Every mount waiting for `field`'s order, now made: its view rebuilt on it. A name order
-- made again as names landed keeps the player's place; a new order lands where the header
-- click left the list.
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

-- The live job first, while a mount still sorts by its field (else it is dropped), then
-- each mount still waiting: a mount whose order waits behind the job is skipped, never
-- allowed to end the pass before the job is stepped.
function S.continueLive()
    local live = M.live
    local job = S.job
    if job ~= nil and job.set == live then
        if not M.wanted(job.field) or live.perm[job.field] ~= nil then
            S.dropJob()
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
    return p.linkId or p.chipListed or p.node or p.text ~= ""
end

-- Row `i`'s item key (M.keyOf), or false: the set's column first, else the item's meta
-- once its class was read late, written back.
function S.classAt(set, i)
    local key = set.class[i]
    if key then return key end
    key = M.keyOf(M.meta[set.ids[i]])
    if key then set.class[i] = key end
    return key
end

-- ── Nodes: the client's category tuples over the item keys ──────────────────
--
-- A node is a table whose `filters` list holds { classID, subClassID, inventoryType }
-- tuples, a nil field matching anything: an item is under the node when one tuple
-- matches its key. Nothing else of the node is read.

-- The keys each class holds, off the row counts: what a node's count and mask walk.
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

-- The row counts made again from the dense column after an item was classed late.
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

-- The live keys one of `node`'s tuples matches, each once: their rows summed, and each
-- marked in `accept` where one is given.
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

-- The rows the model holds under `node`, whatever the search or the chip.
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

-- `node`'s accept set over the live keys (key -> true), one table per node made again in
-- place for each model and key generation, so every mount holding the node shares it.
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

-- The order a view reads: its sort's, else the order it already stood in while that sort
-- is made, else the set's own.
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

-- Whether `p`'s view may be narrowed from itself: a search (no digits or link) that
-- contains the one the view was built with, under the same node and chip, model, names,
-- order and direction. Arriving names only add matches, and a name that matched the old
-- search (or an item classed late under a node) marked the view stale.
function M.narrows(p)
    local text = p.text
    return text ~= "" and p.builtText ~= "" and not (p.digitsId or p.linkId or p.namesStale)
        and p.node == p.builtNode and p.chipListed == p.builtChip
        and p.viewGen == M.gen and p.builtPerm == M.permGen
        and p.builtOrder == p.orderField and p.builtDir == p.sortDir
        and find(text, p.builtText, 1, true) ~= nil
end

-- The view: the order's rows (the permutation ascending, or its present block backwards
-- then its absent block, or the set's own order) read through the filter: a linked item
-- alone, else the chip (an arbitrated buyout draws), the node's accept set (a row with no
-- key matches no node), and the text in the folded name or the id. A row with no name
-- yet matches no text. The walk reads the set's dense columns with no call per row.
function M.rebuildView(p)
    local view, n = p.view, 0
    local set = M.live
    local previous = p.orderField
    p.orderField = p.sortField
    local text = p.text
    local linkId, chip, node = p.linkId, p.chipListed, p.node
    local searchOnly = text ~= "" and not (linkId or chip or node)
    if M.state == "open" and set.n > 0 and not p.detached then
        local perm, cut = M.permFor(p, previous)
        local ids, dense, byId = set.ids, set.folded, M.folded
        if M.narrows(p) then
            for k = 1, p.viewN do
                local i = view[k]
                local f = dense[i]
                if not f then
                    f = byId[ids[i]]
                    if f then dense[i] = f end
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
            local digitsId, buyoutCol, classCol, classAt = p.digitsId, set.buyout, set.class,
                S.classAt
            local accept = node and M.compile(node) or false
            p.accept = accept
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
                        if f then dense[i] = f end
                    end
                    kept = (f and find(f, text, 1, true)) or (digitsId and ids[i] == digitsId)
                elseif mode == 3 then
                    if linkId then
                        kept = ids[i] == linkId
                    elseif chip and buyoutCol[i] == false then
                        kept = false
                    else
                        if accept then
                            kept = accept[classCol[i] or classAt(set, i)] and true or false
                        end
                        if kept and text ~= "" and not (digitsId and ids[i] == digitsId) then
                            local f = dense[i]
                            if not f then
                                f = byId[ids[i]]
                                if f then dense[i] = f end
                            end
                            kept = f and find(f, text, 1, true) and true or false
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
    p.viewN, p.viewHigh, p.viewGen = n, n, M.gen
    p.builtText = (text ~= "" and not linkId) and text or ""
    p.builtNode, p.builtChip = node, chip
    p.builtPerm, p.builtOrder, p.builtDir = M.permGen, p.orderField, p.sortDir
    p.namesStale = false
    -- The new view's unnamed rows go first in line; with every name known there is no
    -- line to rejoin.
    if M.visible(p.list) and W.namesPending() > 0 then
        W.resetBulk()
        if W.hasWork() then M.arm() end
    end
end

-- ── The provider (UI.List's contract) ───────────────────────────────────────

function P.count(self)
    if M.switchedOff() or M.state ~= "open" or self.detached then return 0 end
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

function P.idIsStable()
    return true
end

function P.state()
    return M.stateOf()
end

-- One quote per bound row into the bind's own table, then the kit's allocation-free
-- binders; a nil answer draws every figure as the muted glyph and closes the model on the
-- next turn. No string is built here.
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
        -- A name whose quality was unreadable when it landed: read once more, here.
        if low == 0 and name ~= nil then
            low = W.qualityByte(id)
            if low == 0 then low = QUALITY_UNREAD end
            M.meta[id] = meta + low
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
        if updated ~= nil then M.draw(updated, phrase) end
        if sub ~= nil then
            local which = buyout and 1 or (market and 2) or nil
            if which then M.drawSubline(self, sub, which, phrase) else M.draw(sub, nil) end
        end
    end
end

-- The compact subline in the room the frames gave its mount: where the figure's word and
-- the phrase do not both fit, the phrase alone, the row's only attribution. Each text is
-- measured once per mount and room, on the region that draws it.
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

-- The frames' word of a mount's subline room (nil or 0 for none): the fitted texts are
-- measured again and the rows on screen redrawn.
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

-- The rebuilt view, ordered by the permutation and read through the current filter.
-- Idempotent: the list re-issues both on every hand-back.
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

-- The spaces around the words are no part of the search.
function P.setFilter(self, text)
    text = type(text) == "string" and match(text, "^%s*(.-)%s*$") or ""
    if text == self.rawText and self.viewGen == M.gen and not self.namesStale then return true end
    self.rawText = text
    self.text = text ~= "" and M.fold(text) or ""
    local digits = match(text, "^(%d+)$") or match(text, "|Hitem:(%d+)")
    self.digitsId = digits and tonumber(digits) or false
    local linked = match(text, "|Hitem:(%d+)")
    if linked then M.seedName(tonumber(linked)) end
    M.rebuildView(self)
    return true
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

-- Tooltip.lua's own predicate: with the player's tooltip line on, the item tooltip the
-- row shows already carries its min buyout, market value and last-seen line with their
-- ages. Unreadable answers false, as there.
M.tooltipOn = function(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("tooltip")
    if not preference then return false end
    return preference.enabled and true or false
end

function M.tooltipDraws()
    local ok, on = pcall(M.tooltipOn, BBB)
    return ok and on or false
end

local HOVER_MEMO = 64

-- One item's hover strings, made again when any figure or stamp its quote carries moved:
-- the auctions and the row's age always, the figures only once a hover draws them.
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
        -- The tooltip's last-seen line drops where no age can be stated.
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
-- words, and how many the player carries. Where the player's tooltip line already draws
-- the figures under the item tooltip, only the auctions and the bags are added.
function P.hoverLines(self, id, index, write)
    local q = BBB:ItemPriceQuote(id, M.HOVER)
    if q ~= nil then
        local all = not M.tooltipDraws()
        local e = M.hoverFor(id, q, all)
        if all and e.buyoutText then
            write:Pair(label("SHOP_LOWEST_BUYOUT", "Min buyout"), e.buyoutText)
            write:Age(e.buyoutAge or nil)
        end
        if all and e.marketText then
            write:Pair(label("SHOP_MARKET_VALUE", "Market value"), e.marketText)
            write:Age(e.marketAge or nil)
        end
        if e.count then
            write:Pair(label("MARKET_COL_AUCTIONS", "Auctions"), e.count)
            write:Age(e.rowAge or nil)
        end
        if all and e.seen then
            write:Text(e.seen)
            write:Age(e.rowAge)
            write:Age(label("TOOLTIP_NOT_IN_NEWEST_SCAN", "not in the newest scan"))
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
    local p = {
        columns = columns, cache = UI.RowCache(columns), list = list,
        mode = opts.mode == "compact" and "compact" or (opts.mode == "band" and "band" or "wide"),
        view = {}, viewN = 0, viewHigh = 0, viewGen = -1,
        sortKey = "auctions", sortDir = "desc", sortField = "auctions", orderField = false,
        rawText = "", text = "", digitsId = false, linkId = false,
        node = false, accept = false, chipListed = false,
        working = working, workingShown = false, namesStale = false, detached = false,
        anchorId = false, held = false, subRoom = false, subFit = {},
        builtText = "", builtPerm = -1, builtOrder = false, builtDir = false,
        builtNode = false, builtChip = false,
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

function M.detach(p)
    if type(p) ~= "table" then return false end
    local mounts = M.mounts
    for k = #mounts, 1, -1 do
        if mounts[k] == p then table.remove(mounts, k) end
    end
    M.clearWorking(p)
    p.detached = true
    if M.hooked[p.list] == p then M.hooked[p.list] = false end
    M.onHidden()
    return true
end

function M.progress()
    local building = M.building and M.first
    if M.building then return M.cursor - 1, M.total, building end
    return M.total, M.total, false
end

-- The last swapped build's CPU in milliseconds, or nil where no clock answered.
function M.lastBuildMs()
    return M.buildMs or nil
end

-- What the model holds, in counts: an interpreter's bytes a slot are not known in game.
-- The row slots of the live set and the set kept behind it, the orders held on both, and
-- the names learned this session.
function M.footprint()
    local live, back = M.live, M.next
    local orders, names = 0, 0
    for _ in pairs(live.perm) do orders = orders + 1 end
    for _ in pairs(back.perm) do orders = orders + 1 end
    for _ in pairs(M.names) do names = names + 1 end
    return live.high + back.high, orders, names
end

function M.detailQuote(id, into)
    if type(into) ~= "table" then return nil end
    return BBB:ItemPriceQuote(id, into)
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

-- The quality an item's row is drawn in, or nil where none was read.
function M.qualityOf(id)
    local low = (M.meta[id] or 0) % 256
    if low == 0 or low == QUALITY_UNREAD then return nil end
    return low - 1
end

-- A node, chip or linked-item change re-masks the view and starts it at its top.
function M.remask(p)
    M.rebuildView(p)
    local list = p.list
    if type(list.ScrollTo) == "function" then pcall(list.ScrollTo, list, 1) end
    return true
end

-- The view held to a node's items, or (nil) to every category. The accept set is left to
-- the rebuild: a new node rebuilds in full, and the node already held keeps its own.
function M.setNode(p, node)
    if type(p) ~= "table" then return false end
    p.node = type(node) == "table" and node or false
    return M.remask(p)
end

function M.nodeOf(p)
    if type(p) ~= "table" then return nil end
    return p.node or nil
end

function M.setChip(p, name, on)
    if type(p) ~= "table" or name ~= "listed" then return false end
    p.chipListed = on == true
    return M.remask(p)
end

-- A shift-clicked link: the view holds that item alone until the box's raw contents
-- change, whatever the list re-issues. The link's bracketed words are never the item's
-- name: a random suffix or another language's client wrote them.
function M.setLinkFilter(p, id)
    if type(p) ~= "table" then return false end
    id = tonumber(id)
    if id ~= nil and (id < 1 or id ~= floor(id)) then id = nil end
    p.linkId = id or false
    if id ~= nil then M.seedName(id) end
    return M.remask(p)
end

-- A linked item's name from the client's own cache, else the warmer's to ask for.
function M.seedName(id)
    if id == nil or M.names[id] ~= nil then return end
    local own = W.cachedName(id)
    if own == nil then return end
    M.learn(id, own)
    -- A link's item may not be a row: the counts are made again.
    W.countsDirty = true
end

-- `fn(reason, provider, id)` after each change the frames draw from: "progress" (the
-- first build moved), "refresh" (a rebuild started behind the standing model and the
-- rows on screen re-read their quotes), "swap", "closed", "error", "released", "tick"
-- (the ages moved), "names" (session names landed, or a view they reached was re-masked
-- after them) and "gone" (a selected item left the data: the provider and the id).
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
-- Visible rows first (a fixed ring bind fills without allocating), then the order on
-- screen, then the rest of the model; a bounded number of cached reads and of load asks a
-- turn, a bounded number unanswered at once; the two answer events heard only while an
-- ask is out, on a frame of the Market's own; a refused load never asked again, and an
-- unanswered one asked once more. Nothing here writes SavedVariables.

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
-- The model generation each ask was made under: an answer to an ask from before the last
-- swap cannot tell which count its row is in, and has the counts made again.
W.askGen = {}
-- Names settled since the turn last said so (the "names" notice runs once a turn).
W.landed = false
-- The live rows' names: waiting, known, refused. Moved one row at a time as each settles
-- and counted afresh only after a swap, a close, a release or a seeded name.
W.countsDirty = true
W.pending, W.known, W.failedN = 0, 0, 0
W.readsLeft, W.asksLeft, W.visits = 0, 0, 0

function W.cap()
    return bound(BBB.MARKET_NAMES_IN_FLIGHT, 200)
end

-- The client's name for a cached item, never asking for one that is not.
function W.cachedName(id)
    local ns = _G.C_Item
    if type(ns) == "table" then
        local cached, byId = ns.IsItemDataCachedByID, ns.GetItemNameByID
        if type(cached) == "function" and type(byId) == "function" then
            local ok, held = pcall(cached, id)
            if not ok or not held then return nil end
            local read, name = pcall(byId, id)
            if read and type(name) == "string" and name ~= "" then return name end
            return nil
        end
    end
    local info = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if type(info) ~= "function" then return nil end
    local ok, name = pcall(info, id)
    if ok and type(name) == "string" and name ~= "" then return name end
    return nil
end

-- Where the client has GetItemQualityByID, its nil means the item is not cached, and
-- GetItemInfo (which builds a link to say so) would answer nothing either.
function W.quality(id)
    local ns = _G.C_Item
    local read = type(ns) == "table" and ns.GetItemQualityByID or nil
    if type(read) == "function" then
        local ok, quality = pcall(read, id)
        if ok and type(quality) == "number" then return quality end
        return nil
    end
    local info = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if type(info) ~= "function" then return nil end
    local ok, _, _, quality = pcall(info, id)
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
    local folded = M.fold(name)
    M.names[id], M.folded[id] = name, folded
    M.keys[id] = M.collate(folded)
    M.nameGen = M.nameGen + 1
    -- The asks it took matter only while the item is unnamed.
    W.tries[id] = nil
    -- A name can only add matches: a view whose search (and node) it matches is redone at
    -- the follow-up, and no other.
    if M.state == "open" then
        local key = M.keyOf(M.meta[id])
        local mounts = M.mounts
        for k = 1, #mounts do
            local p = mounts[k]
            local text = p.text
            if text ~= "" and not p.linkId and find(folded, text, 1, true)
                and (not p.node or (key and p.accept and p.accept[key])) then
                p.namesStale = true
                W.followOwed = true
            end
        end
    end
    -- An item whose instant record was missing at first sight is classed now its data
    -- landed: the key counts are made again, and every view held to a node is redone at
    -- the follow-up.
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
    local meta = M.meta[id] or 0
    M.meta[id] = meta - meta % 256 + W.qualityByte(id)
    W.landed = true
end

-- The low byte of an item's meta: its quality plus one, or 0 where it could not be read
-- (read once more at the item's next bind, then QUALITY_UNREAD for good).
function W.qualityByte(id)
    local quality = W.quality(id)
    if type(quality) == "number" and quality >= 0 and quality < QUALITY_UNREAD - 1
        and quality == floor(quality) then
        return quality + 1
    end
    return 0
end

-- One live row's name settled under the standing model (`current`): its count moves
-- from waiting to `to`, "known" or "failed". Otherwise the counts are made again.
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

-- An ask taken out of flight; true when it was made under the standing model.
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

-- An ask unanswered past the timeout: given up on its second try, else free to be asked
-- once more. Answers true when it will be asked again.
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

-- Listening and in flight before the client is asked: a client that answers inside the
-- call finds the ask already out.
function W.ask(id)
    W.listen(true)
    W.asksLeft = W.asksLeft - 1
    W.inflight[id] = M.frameNow() or 0
    W.askGen[id] = M.gen
    W.inflightN = W.inflightN + 1
    W.tries[id] = (W.tries[id] or 0) + 1
    local ns = _G.C_Item
    local load = type(ns) == "table" and ns.RequestLoadItemDataByID or nil
    if type(load) == "function" then
        pcall(load, id)
    else
        local info = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
        if type(info) == "function" then pcall(info, id) end
    end
end

-- One item's name: read where cached, else asked where the caps allow. "stop" ends the
-- turn's names, "wait" holds the item for capacity. Every id visited is a live row.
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

-- A bound row with no name: into the ring, deduped by a scan of its slots. A row whose
-- ask went unanswered past the timeout is taken out of flight here, on its next paint,
-- and asked once more (or given up).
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

-- The order on screen, then the whole model, reading or asking each unnamed item once.
function W.bulkPass()
    if W.bulkStage == 3 or M.state ~= "open" then return end
    local p = M.visibleProvider()
    local live = M.live
    local steps, named = 0, false
    while W.bulkStage ~= 3 do
        local id, at = nil, nil
        if W.bulkStage == 1 then
            if p == nil or W.bulkCursor > p.viewN then
                W.bulkStage, W.bulkCursor = 2, 1
            else
                at = p.view[W.bulkCursor]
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
                    -- The row's place is in hand: its folded name joins the dense column.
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

-- An ask left unanswered past the timeout is asked once more, then given up; checked
-- inside the turns, at every build and on the age tick. The walk starts over, so every
-- freed item is asked again and not only the rows on screen.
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

-- Nothing on screen: no ask stays out. The timed-out ones settle, the rest are forgotten
-- with their tries kept, and the next show asks them again.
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

-- Names landed: each mount on screen repaints once per burst (a turn or a bind ends it).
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

-- Once a turn after names settled: a name order now misses names, so the follow-up is
-- owed wherever a mount sorts by name, and the frames hear it once however many answers
-- came.
function M.namesMoved()
    W.landed = false
    if M.state == "open" and M.wanted("name") then W.followOwed = true end
    M.notify("names")
end

-- The live name order misses names learned since it was made.
function M.nameOrderStale()
    local live = M.live
    return live.perm.name ~= nil and live.nameGen ~= M.nameGen
end

function W.drained()
    return W.inflightN == 0 and W.ringN == 0 and W.bulkStage == 3
end

function W.followDue()
    if not W.followOwed or M.state ~= "open" or M.building then return false end
    if W.drained() or not W.lastFollow then return true end
    local now = M.frameNow()
    return now ~= nil and now - W.lastFollow >= bound(BBB.MARKET_NAME_RESORT_SECONDS, 1)
end

-- The name order and every name search on screen redone, at most once per throttle while
-- names arrive and once when the warmer drains: the name order as a sliced job under the
-- turn's clock (a mount sorted by name is redrawn when it stands), a search only where a
-- landed name matched it. A hidden mount keeps its mark and is redone when it shows; a
-- re-sort waits while another order is being made.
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
    W.followOwed = false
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

-- ── The seam UI/MarketFrames.lua takes ──────────────────────────────────────

BBB._marketShared = {
    attach = M.attach,
    detach = M.detach,
    validate = M.validate,
    invalidate = function() M.trigger() end,
    progress = M.progress,
    sourcesAhead = M.sourcesAhead,
    lastBuildMs = M.lastBuildMs,
    footprint = M.footprint,
    namesPending = W.namesPending,
    detailQuote = M.detailQuote,
    counts = M.counts,
    idAt = M.idAt,
    qualityOf = M.qualityOf,
    sublineWidth = M.sublineWidth,
    sortKeys = SORT_KEYS,
    setNode = M.setNode,
    nodeOf = M.nodeOf,
    countFor = M.countFor,
    setChip = M.setChip,
    setLinkFilter = M.setLinkFilter,
    anchor = M.anchor,
    restore = M.restore,
    onChange = M.onChange,
    state = M.stateOf,
}
