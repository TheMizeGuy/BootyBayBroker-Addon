-- ItemLockSort.lua — the put-back, Retail and WoW Forever (`_Mainline.toc` alone lists
-- it): after the game's own sort, each held stack goes back to the slot it was locked in,
-- one plain swap a look, within a window the sort call opens and a hard budget. The game
-- offers no way to exempt a slot from its sort, so putting the stack back is the only way a
-- held stack keeps its slot. It never merges, splits, uses or deletes, and never crosses
-- the bank, mail, a merchant or a trade: two pickups inside the carried bags.

local _, BBB = ...

local L = BBB._itemLockShared
BBB._itemLockShared = nil
if type(L) ~= "table" then return end

local Containers = BBB.Containers

-- Per session and never saved. `seq` orders the asks for a look against the looks made;
-- `prior` is the stacks in use at the last look outside a window, by slot; `calls` counts the
-- container pickups the put-back did not make.
local S = { window = nil, stood = nil, stoodAt = nil, said = false, streak = 0, chain = 0,
    lastMoveAt = nil, lastPairAt = nil, prevQuiet = false, loot = false, pending = false,
    seq = 0, asked = 0, looked = 0, prior = {}, calls = 0, pairCalls = 0,
    hooked = setmetatable({}, { __mode = "k" }) }

S.OWN_CALLS = { PickupContainerItem = true, ClearCursor = true }
S.REFUND_DIALOGS = { "CONFIRM_REFUND_TOKEN_ITEM", "CONFIRM_REFUND_MAX_HONOR",
    "CONFIRM_REFUND_MAX_ARENA_POINTS", "CONFIRM_REFUND_MAX_HONOR_AND_ARENA" }
-- How long after the put-back's own pair a refusal naming it is read as its own.
S.REFUSAL_WINDOW = 1
-- The breaker's longer span, for a re-sort that trails each put-back by more than the
-- short one: this many windows in a row that each moved something, each armed within
-- this many seconds of the put-back's last move.
S.CHAIN_SECONDS = 10
S.CHAIN_WINDOWS = 6
-- Enum.ItemClass's Container and Quiver, where the client publishes no enum.
S.BAG_CLASSES = { Container = 1, Quiver = 11 }

if not L.callable(L.trace) then
    L.trace = function(kind, ...)
        local t = BBB.ItemLockTrace
        if type(t) == "table" and L.callable(t.note) then pcall(t.note, kind, ...) end
    end
end

-- A GUID as the trace keeps it, only while there is a trace.
function S.short(guid)
    if L.callable(L.short) then return L.short(guid) end
    local t = BBB.ItemLockTrace
    if type(t) ~= "table" or type(guid) ~= "string" or not L.callable(t.short) then return nil end
    local ok, short = pcall(t.short, guid)
    return ok and short or nil
end

function S.cursorKind()
    if not BBB.ItemLockTrace then return nil end
    local info = rawget(_G, "GetCursorInfo")
    if not L.callable(info) then return nil end
    local ok, kind = pcall(info)
    kind = ok and BBB.PlainValue(kind) or nil
    if not ok then return "?" end
    return type(kind) == "string" and kind or "-"
end

function S.bound(value, default)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 then return default end
    return n
end

-- ── The plan: pure ──────────────────────────────────────────────────────────

function L.pos(stack)
    return { bag = stack.bag, slot = stack.slot, guid = stack.guid, count = stack.count,
        itemId = stack.itemId }
end

-- Two stacks no drop of one on the other can merge: of other items, as their keys say.
function L.apart(a, b)
    return a.key ~= nil and b.key ~= nil and not L.keysNear(a.key, a.loose, b.key, b.loose)
        and (a.itemId == nil or a.itemId ~= b.itemId)
end

-- A free slot of an ordinary bag, one no live lock calls home where there is one, and none
-- in `avoid` (a slot whose read failed while an item stands there).
function L.freeOrdinary(snap, homes, avoid)
    local spare
    for _, bag in ipairs(snap.order or {}) do
        local info = snap.bags[bag]
        if info and info.ordinary then
            for slot = 1, info.slots do
                local key = L.slotKey(bag, slot)
                if snap.at[key] == nil and not (avoid and avoid[key]) then
                    if not homes[key] then return { bag = bag, slot = slot } end
                    spare = spare or { bag = bag, slot = slot }
                end
            end
        end
    end
    return spare
end

-- Whether a bag takes `stack` for certain: the reagent bag only an item the client reads as a
-- crafting reagent, and never a bag, any other bag as L.fits says.
function S.takes(info, stack)
    if info.reagent then
        return not S.isBag(stack.itemId) and S.itemAnswer("GetItemInfo", 17, stack.itemId) == true
    end
    return L.fits(info, stack)
end
-- ItemLock.lua homes a lock only where this answers yes.
L.takes = S.takes

-- A free slot of a bag of a special kind the client says takes `stack` (the reagent bag only
-- for an item it reads as a crafting reagent), one no live lock calls home where there is one.
function L.freeFitting(snap, homes, avoid, stack)
    local spare
    for _, bag in ipairs(snap.order or {}) do
        local info = snap.bags[bag]
        if info and not info.ordinary and S.takes(info, stack) then
            for slot = 1, info.slots do
                local key = L.slotKey(bag, slot)
                if snap.at[key] == nil and not (avoid and avoid[key]) then
                    if not homes[key] then return { bag = bag, slot = slot } end
                    spare = spare or { bag = bag, slot = slot }
                end
            end
        end
    end
    return spare
end

-- A stack its item's stack size fills, as the client answers it: dropped onto, it can only
-- swap. No answer is not full.
function S.full(stack)
    local size = S.itemAnswer("GetItemMaxStackSizeByID", 1, stack.itemId)
    if size == nil then size = S.itemAnswer("GetItemInfo", 8, stack.itemId) end
    return L.whole(size) and size >= 1 and L.whole(stack.count) and stack.count >= size
end

-- The `n`th answer the client's item read `name` gives for an item id, plain, or nil.
function S.itemAnswer(name, n, itemId)
    local ns = rawget(_G, "C_Item")
    local fn = type(ns) == "table" and ns[name] or nil
    if not L.callable(fn) then fn = rawget(_G, name) end
    if itemId == nil or not L.callable(fn) then return nil end
    local answer = { pcall(fn, itemId) }
    if not answer[1] then return nil end
    return BBB.PlainValue(answer[n + 1])
end

function L.itemFamily(itemId)
    local family = S.itemAnswer("GetItemFamily", 1, itemId)
    return L.whole(family) and family or nil
end

-- A bag or a quiver: the client puts one in no bag of a special kind, whatever family it is
-- made for (which is what GetItemFamily answers for it).
function S.isBag(itemId)
    local class = S.itemAnswer("GetItemInfoInstant", 6, itemId)
    if not L.whole(class) then return false end
    local enum = rawget(_G, "Enum")
    local classes = type(enum) == "table" and type(enum.ItemClass) == "table" and enum.ItemClass
        or S.BAG_CLASSES
    return class == (classes.Container or S.BAG_CLASSES.Container)
        or class == (classes.Quiver or S.BAG_CLASSES.Quiver)
end

-- Whether the home's bag takes the stack's item: an ordinary bag any; a bag of a special kind
-- no bag; the reagent bag a crafting reagent, or an item the client says nothing about; else
-- a bag whose family shares a bit with the item's. A family that cannot be read takes nothing.
function L.fits(home, stack)
    if home.ordinary then return true end
    if S.isBag(stack.itemId) then return false end
    if home.reagent then return S.itemAnswer("GetItemInfo", 17, stack.itemId) ~= false end
    if home.family == 0 then return true end
    local itemFamily = home.family ~= nil and L.itemFamily(stack.itemId) or nil
    if itemFamily == nil then return false end
    local a, b = home.family, itemFamily
    while a > 0 and b > 0 do
        if a % 2 == 1 and b % 2 == 1 then return true end
        a, b = math.floor(a / 2), math.floor(b / 2)
    end
    return false
end

function L.planOne(r, stack, snap, standing, homes, ctx)
    local hb, hs = r.homeBag, r.homeSlot
    if hb == nil or hs == nil or (stack.bag == hb and stack.slot == hs) then return nil end
    local home = snap.bags[hb]
    if home == nil or hs < 1 or hs > home.slots or not L.fits(home, stack) then return nil end
    local occupant = snap.at[L.slotKey(hb, hs)]
    if stack.inUse or (occupant and occupant.inUse) then return nil end
    local from = L.pos(stack)
    if occupant == nil then
        if ctx.avoid and ctx.avoid[L.slotKey(hb, hs)] then return nil end
        return { from = from, to = { bag = hb, slot = hs }, tried = r.guid }
    end
    if occupant.guid == nil or ctx.skip[occupant.guid] then return nil end
    -- A held occupant is moved only out of a home it does not own, and only to a free slot or a
    -- third stack's place, after which its own move takes it home; it is not marked tried for that.
    local held = standing[occupant.guid]
    if held and held.homeBag == hb and held.homeSlot == hs then return nil end
    -- Any stack of the same base item may merge with a pickup onto it, so it is sent away.
    local differs = L.apart(occupant, stack)
    local fromBag = snap.bags[stack.bag]
    if not held and differs and fromBag and fromBag.ordinary then
        return { from = from, to = L.pos(occupant), tried = r.guid }
    end
    if ctx.tried[occupant.guid] then return nil end
    -- The occupant steps out to a free slot of a bag of its own kind before an ordinary one,
    -- which any stack can take; a slot no live lock calls home before either.
    local plain = L.freeOrdinary(snap, homes, ctx.avoid)
    local fit = L.freeFitting(snap, homes, ctx.avoid, occupant)
    local function open(at) return at ~= nil and not homes[L.slotKey(at.bag, at.slot)] end
    local free = (open(fit) and fit) or (open(plain) and plain) or fit or plain
    -- A held occupant of another item, out of its own home, swaps with the stack whose home it
    -- fills where the swap puts both home, and in full bags wherever it lands: that merges
    -- nothing and puts one more lock home. One of the same item swaps where the swap puts both
    -- home and the occupant is full, since a drop on a full stack can only swap.
    local mutual = held and held.homeBag == stack.bag and held.homeSlot == stack.slot
    local swaps = differs and (plain == nil or mutual) or mutual and S.full(occupant)
    if swaps and held and fromBag and S.takes(fromBag, occupant) then
        return { from = from, to = L.pos(occupant), tried = r.guid }
    end
    if free == nil then
        -- No slot takes the occupant: the two trade places wherever each bag takes the other's
        -- stack and the drop cannot merge, onto another item or onto a full stack.
        if fromBag and S.takes(fromBag, occupant) then
            if differs or S.full(occupant) then
                return { from = from, to = L.pos(occupant), tried = r.guid }
            end
            if S.full(stack) then return { from = L.pos(occupant), to = from, tried = r.guid } end
        end
        -- Else the occupant trades places with a third stack the held stack can trade with next.
        local third = fromBag and L.thirdStack(snap, homes, ctx, standing, stack, occupant, home,
            fromBag)
        if third == nil then return nil end
        free = L.pos(third)
    end
    return { from = L.pos(occupant), to = free, tried = not held and occupant.guid or nil,
        detour = true }
end

-- A stack a home's occupant can trade places with where no free slot takes it: held by no live
-- lock and in no live lock's home, of another item than the occupant and the held stack, in a
-- bag that takes the occupant, its own item taken for certain by the home's bag and the held
-- stack's. Neither trade can merge, and the held stack goes home by the second.
function L.thirdStack(snap, homes, ctx, standing, stack, occupant, home, fromBag)
    for _, bag in ipairs(snap.order or {}) do
        local info = snap.bags[bag]
        for slot = 1, info and info.slots or 0 do
            local key = L.slotKey(bag, slot)
            local z = snap.at[key]
            if z and z.guid and not z.inUse and not homes[key] and not standing[z.guid]
                and not ctx.tried[z.guid] and not ctx.skip[z.guid]
                and not (ctx.avoid and ctx.avoid[key])
                and z.guid ~= stack.guid and z.guid ~= occupant.guid
                and L.apart(z, occupant) and L.apart(z, stack)
                and S.takes(info, occupant) and S.takes(home, z) and S.takes(fromBag, z) then
                return z
            end
        end
    end
    return nil
end

-- The next move of the put-back, pure: `records` the locks, `snap` the bags now, `ctx`
-- { tried, skip, avoid } (GUIDs moved this window, GUIDs a hand pickup named, and slots no
-- detour may take). Answers { from, to, tried, detour } or nil. Only plain swaps: a stack
-- whose home holds its own item, or that stands where the home's occupant may not go, sends
-- the occupant to a free slot first (of a bag of its kind before an ordinary bag; with none that
-- takes it, to a third stack's place by a trade the held stack then makes too), as does
-- a held stack standing in another's home. A stack at its home is never moved, and no move
-- targets a home another live lock stands in, but for two held stacks in each other's homes
-- and, in full bags, a held stack out of its own home.
-- Moves that need no detour go first, so a detour never parks a stack in the home of a lock
-- that could have gone straight there.
function L.plan(records, snap, ctx)
    ctx = { tried = ctx and ctx.tried or {}, skip = ctx and ctx.skip or {},
        avoid = ctx and ctx.avoid or nil }
    local tried, skip = ctx.tried, ctx.skip
    local live, standing, homes = {}, {}, {}
    for _, r in ipairs(records) do
        if not r.away and snap.byGuid[r.guid] then
            live[#live + 1] = r
            standing[r.guid] = r
            if r.homeBag ~= nil and r.homeSlot ~= nil then
                homes[L.slotKey(r.homeBag, r.homeSlot)] = true
            end
        end
    end
    table.sort(live, L.bySeq)
    local detour
    for _, r in ipairs(live) do
        if not tried[r.guid] and not skip[r.guid] then
            local move = L.planOne(r, snap.byGuid[r.guid], snap, standing, homes, ctx)
            if move and not move.detour then return move end
            detour = detour or move
        end
    end
    return detour
end

-- ── The window ──────────────────────────────────────────────────────────────

function S.switchOn()
    if not L.callable(BBB.ProfileTable) then return true end
    local ok, bags = pcall(BBB.ProfileTable, BBB, "bags")
    return not (ok and type(bags) == "table" and bags.lockReturn == false)
end

function S.active()
    return S.stood == nil and not L.sync().readOnly and S.switchOn() and L.enabled()
end

function S.close(window, reason)
    if window ~= nil and S.window == window then
        S.prevQuiet = window.quiet == true and not window.moved
        S.window = nil
        local tried, now = 0, L.now()
        for _ in pairs(window.tried) do tried = tried + 1 end
        L.trace("close", reason, window.landed, tried, now and window.at and now - window.at or nil)
    end
end

-- Whether a window is open and may still move: the sort that opened it is still running.
L.sortWindowOpen = function()
    local window = S.window
    if window == nil then return false end
    local now = L.now()
    return now == nil or (now <= window.deadline and window.moves < window.budget
        and window.misses < window.budget)
end

function S.resume()
    if S.stood ~= nil then L.trace("resume") end
    S.stood, S.stoodAt, S.streak, S.chain = nil, nil, 0, 0
end

-- The breaker's stand-down rests and says so once a session; a refusal's lasts until the
-- switch is turned on again.
function S.standDown(reason)
    if S.stood ~= nil then return end
    S.stood, S.stoodAt = reason, L.now()
    L.trace("stand", reason)
    S.close(S.window, "stand")
    if reason == "breaker" then
        if S.said then return end
        S.said = true
        L.say(BBB.FormatLabel("ITEM_LOCK_CHAT_RETURN_BREAKER",
            "Something keeps re-sorting your bags. Locked items stay where they land for now."))
    else
        L.say(BBB.FormatLabel("ITEM_LOCK_CHAT_RETURN_REFUSED",
            "The game refused to move a locked item. Locked items stay where they land."))
    end
end

function S.live()
    local live = 0
    for _, r in ipairs(L.records()) do if not r.away then live = live + 1 end end
    return live
end

-- A pickup that was undone names nothing: the cursor is empty and the stack stands, not
-- in use, in the slot it was picked up from. A move in flight keeps that slot in use.
function S.unname()
    if next(L.rehome) == nil or Containers.cursorHeld() then return end
    local api = Containers.readApi()
    if api == nil then return end
    for guid, from in pairs(L.rehome) do
        if type(from) == "table" and L.guidAt(from.bag, from.slot) == guid then
            local record = Containers.readSlot(api, from.bag, from.slot)
            if record ~= nil and not record.locked then L.rehome[guid] = nil end
        end
    end
end

-- At the sort's call no hand moves a stack but the one on the cursor, so a name for any other
-- goes: the sort's own move is never read as the hand's. Every slot reads in use inside the
-- call, where S.unname cannot tell a pickup undone from a move in flight.
function S.dropNames()
    if next(L.rehome) == nil then return end
    local keep
    if Containers.cursorHeld() then
        local cursor = rawget(_G, "C_Cursor")
        if type(cursor) ~= "table" or not L.callable(cursor.GetCursorItem) then return end
        local ok, location = pcall(cursor.GetCursorItem)
        if not ok or type(location) ~= "table" then return end
        keep = L.guidOf(location)
        if keep == nil then return end
    end
    for guid in pairs(L.rehome) do
        if guid ~= keep then L.rehome[guid] = nil end
    end
end

-- The carried totals and the keys in use, with WoW Forever's keyring counted in: the sort
-- may move a key into it, which changes nothing the character carries.
function S.totals(snap)
    local ring, size = L.keyring(), rawget(_G, "GetKeyRingSize")
    if ring == nil or not L.callable(size) then return snap.totals, snap.busy end
    local ok, n = pcall(size)
    n = ok and BBB.PlainValue(n) or nil
    local api = Containers.readApi()
    if not L.whole(n) or n < 1 or api == nil then return snap.totals, snap.busy end
    local totals, busy = {}, {}
    for key, total in pairs(snap.totals) do totals[key] = total end
    for key in pairs(snap.busy) do busy[key] = true end
    for slot = 1, math.min(n, L.SLOT_CEILING) do
        local record = Containers.readSlot(api, ring, slot)
        local key = record and L.keyOf(record)
        if key ~= nil then
            totals[key] = (totals[key] or 0) + record.count
            if record.locked then busy[key] = true end
        end
    end
    return totals, busy
end

-- A call of the game's sort, whoever made it: the window starts afresh. With no lock
-- carried it reads no slot: the totals a lock pressed mid-sort is held to are read at the
-- first look that finds one.
function S.arm()
    S.hookButton()
    local now = L.now()
    if S.stood == "breaker" and now ~= nil and S.stoodAt ~= nil
        and now - S.stoodAt >= S.bound(BBB.ITEM_LOCK_BREAKER_REST_SECONDS, 60) then
        S.resume()
    end
    if S.window ~= nil then S.confirm(S.window, nil) end
    if not S.active() then return end
    if now == nil then return end
    -- A lock a merge made in a window that is over takes its home where that window left it,
    -- before this sort moves it.
    if not L.sortWindowOpen() and L.homeAll() then
        L.settleHomes(L.records(), L.young, {}, {}, L.snapshot())
        L.notify()
    end
    -- The player's own Clean Up click is never the re-sort the breaker is for.
    local clicked = S.clicked()
    local near, chained = false, false
    if not clicked then
        local prev = S.window
        -- Only a window that looked and found nothing to move resets the counts.
        if (prev ~= nil and prev.quiet and not prev.moved) or (prev == nil and S.prevQuiet) then
            S.streak, S.chain = 0, 0
        end
        local since = S.lastMoveAt ~= nil and now - S.lastMoveAt or nil
        near = since ~= nil and since <= S.bound(BBB.ITEM_LOCK_BREAKER_SECONDS, 2)
        chained = since ~= nil and since <= S.CHAIN_SECONDS
        if not near then S.streak = 0 end
        if not chained then S.chain = 0 end
    end
    local live, displaced = S.live(), 0
    local snap, totals
    if live > 0 then
        S.dropNames()
        snap = L.snapshot()
        if snap ~= nil then
            totals = S.totals(snap)
            for _, r in ipairs(L.records()) do
                local stack = not r.away and snap.byGuid[r.guid] or nil
                if stack and r.homeBag ~= nil
                    and (stack.bag ~= r.homeBag or stack.slot ~= r.homeSlot) then
                    displaced = displaced + 1
                end
            end
        end
    end
    local prior = {}
    for key, guid in pairs(S.prior) do prior[key] = guid end
    S.window = {
        at = now, deadline = now + S.bound(BBB.ITEM_LOCK_RETURN_SECONDS, 15),
        budget = live * S.bound(BBB.ITEM_LOCK_RETURN_MOVES_PER_LOCK, 2)
            + S.bound(BBB.ITEM_LOCK_RETURN_MOVES_EXTRA, 4),
        moves = 0, misses = 0, landed = 0, tried = {}, left = {}, missed = {}, hand = {},
        avoid = {}, prior = prior, near = near, chained = chained, moved = false,
        totals = totals, unread = snap == nil,
    }
    L.trace("arm", clicked and "click" or "call", live, displaced)
    -- A sort that moves nothing can raise no bag event at all: one look on the next frame finds
    -- what an earlier sort left out of place (one the switch was off for, say).
    S.ask()
end

-- Where a try left a stack, with the home its lock had then: { bag, slot, homeBag, homeSlot }.
function S.spot(guid, position)
    local r = L.index().byGuid[guid]
    return { position.bag, position.slot, r and r.homeBag, r and r.homeSlot }
end

-- The player's own press of Blizzard's Clean Up button (ContainerFrame.xml), stamped with the
-- frame's clock in its PreClick: a sort called in that same frame is the press's.
function S.hookButton()
    if S.button ~= nil then return end
    local button = rawget(_G, "BagItemAutoSortButton")
    if type(button) ~= "table" or not L.callable(button.HookScript) then return end
    if pcall(button.HookScript, button, "PreClick", function() S.pressedAt = L.now() end) then
        S.button = button
    end
end

function S.clicked()
    local now = L.now()
    return now ~= nil and S.pressedAt == now
end

-- Whether any settled item's carried total moved since the sort was called: a sort only
-- reorders and merges.
function S.totalsMoved(base, totals, busy)
    if base == nil then return false end
    for key, total in pairs(totals) do
        if not busy[key] and total ~= (base[key] or 0) then return true end
    end
    for key, total in pairs(base) do
        if not busy[key] and (totals[key] or 0) ~= total then return true end
    end
    return false
end

-- Alive, out of combat, no loot window, and the cursor readable and the player's own empty;
-- else false and why.
function S.clear()
    local dead = rawget(_G, "UnitIsDeadOrGhost")
    if L.callable(dead) then
        local ok, answer = pcall(dead, "player")
        if not ok or BBB.PlainValue(answer) ~= false then return false, "dead" end
    end
    local combat = rawget(_G, "InCombatLockdown")
    if not L.callable(combat) then return false, "combat" end
    local okCombat, inCombat = pcall(combat)
    if not okCombat or BBB.PlainValue(inCombat) ~= false then return false, "combat" end
    if S.loot or L.shown("LootFrame") then return false, "loot" end
    if S.dialogUp() then return false, "dialog" end
    if Containers.cursorVerdict() == nil and Containers.cursorReadable() then return true end
    return false, "cursor"
end

-- The split window and the refund question close with no event the put-back hears: a look
-- one of them held asks again when it hides.
function S.hookHide(frame)
    if type(frame) ~= "table" or S.hooked[frame] then return end
    local ok, hook = pcall(function() return frame.HookScript end)
    if not ok or not L.callable(hook) then return end
    S.hooked[frame] = pcall(hook, frame, "OnHide", function()
        if S.window ~= nil then S.ask() end
    end) or nil
end

-- Blizzard's split window and its refund question each point at a bag slot without
-- marking it in use, and act on whatever stands there at their confirm. A read that
-- fails counts as up.
function S.dialogUp()
    local split = rawget(_G, "StackSplitFrame")
    if type(split) == "table" then
        local ok, shown = pcall(function() return split:IsShown() end)
        if not ok then return true end
        local plain = BBB.PlainValue(shown)
        if plain == true or (plain == nil and type(shown) ~= "nil") then
            S.hookHide(split)
            return true
        end
    end
    -- The refund question, by the dialogs Blizzard raises for it (GameDialogDefs.lua); the
    -- merchant's refund slot outlives the question, so it is not read.
    local visible = rawget(_G, "StaticPopup_Visible")
    if L.callable(visible) then
        for _, which in ipairs(S.REFUND_DIALOGS) do
            local ok, answer, dialog = pcall(visible, which)
            if not ok or BBB.PlainValue(answer) ~= nil or type(answer) ~= "nil" then
                local name = ok and BBB.PlainValue(answer) or nil
                if type(dialog) ~= "table" and type(name) == "string" then
                    dialog = rawget(_G, name)
                end
                S.hookHide(dialog)
                return true
            end
        end
    end
    return false
end

-- The slot still holds what the plan read, by GUID and count, and is not in use. An empty target
-- that cannot be read, or that the client says an item stands in, answers false, true.
function S.still(position)
    local api = Containers.readApi()
    if api == nil then return false end
    local record, unreadable = Containers.readSlot(api, position.bag, position.slot)
    if position.guid == nil then
        if record ~= nil then return false end
        if unreadable or L.occupied(position.bag, position.slot) then return false, true end
        return true
    end
    if record == nil or record.locked then return false end
    if position.count ~= nil and record.count ~= position.count then return false end
    return L.guidAt(position.bag, position.slot) == position.guid
end

-- A move that landed: the window moved, and the breaker counts the window once.
function S.count(window, at)
    window.moved = true
    window.landed = window.landed + 1
    S.lastMoveAt = at
    if not window.counted then
        window.counted = true
        if window.near then S.streak = S.streak + 1 end
        if window.chained then S.chain = S.chain + 1 end
        if S.streak >= S.bound(BBB.ITEM_LOCK_BREAKER_WINDOWS, 3) or S.chain >= S.CHAIN_WINDOWS then
            S.standDown("breaker")
        end
    end
end

-- Whether every stack of `snap` stands where `where` (GUID to slot) had it, and no other.
function S.unchanged(where, snap)
    local n = 0
    for _, stack in ipairs(snap.stacks) do
        if stack.guid then
            if where[stack.guid] ~= L.slotKey(stack.bag, stack.slot) then return false end
            n = n + 1
        end
    end
    return n == where.n
end

-- A drop that emptied the cursor moved nothing until the stack reads where it was dropped.
-- Once the pair's two slots are out of use: there, it counts; with no bag report for their
-- bags since and the bags as they read at the pair, the server turned the swap down, and the
-- stack the move was for is tried where it stands; else the sort moved things since, and the
-- drop landed first. At the sort's call every slot reads in use, so only the stack's GUID in
-- the target counts it there.
function S.confirm(window, snap)
    local pending = window and window.pending
    if pending == nil then return end
    local guid = pending.guid
    if snap == nil then
        window.pending = nil
        if L.guidAt(pending.to.bag, pending.to.slot) == guid then S.count(window, pending.at) end
        return
    end
    for _, at in ipairs({ pending.from, pending.to }) do
        local stack = snap.at[L.slotKey(at.bag, at.slot)]
        if stack and stack.inUse then return end
    end
    window.pending = nil
    local landed = snap.byGuid[guid]
    if not (landed and landed.bag == pending.to.bag and landed.slot == pending.to.slot)
        and pending.updates == 0 and S.unchanged(pending.where, snap) then
        local mover = pending.mover or guid
        window.tried[mover] = true
        window.left[mover] = S.spot(mover, pending.start or pending.from)
        L.trace("skip", "turned_down")
        return
    end
    S.count(window, pending.at)
end

-- One move: a pickup of the stack and a pickup of the target in one frame.
function S.pair(window, move, now, snap)
    local ns = rawget(_G, "C_Container")
    local pickup = type(ns) == "table" and ns.PickupContainerItem or nil
    local clear = rawget(_G, "ClearCursor")
    if not L.callable(pickup) or not L.callable(clear) then return S.close(window, "no_call") end
    local from, to = move.from, move.to
    local okTo, phantom = S.still(to)
    if phantom then
        window.avoid[L.slotKey(to.bag, to.slot)] = true
        window.again = true
    end
    if not S.still(from) or not okTo then return end
    -- The stack the move is for: the one picked up, or the target where the occupant is dropped
    -- on it. It starts where it stands and lands at the pair's other slot.
    local mover = move.tried or from.guid
    local start, land = from, to
    if mover == to.guid then start, land = to, from end
    S.lastPairAt, S.pairCalls = now, S.calls
    L.trace("pair", from.bag, from.slot, to.bag, to.slot, S.short(from.guid))
    pcall(pickup, from.bag, from.slot)
    local first = S.cursorKind()
    local ok, holds = pcall(Containers.holdsExactly, from)
    holds = ok and holds == true
    -- The target is read again: the pickup's own cursor events ran other addons' code.
    local again, unseen = true, false
    if holds then again, unseen = S.still(to) end
    if not holds or not again then
        if unseen then
            window.avoid[L.slotKey(to.bag, to.slot)] = true
            window.again = true
        end
        window.misses = window.misses + 1
        window.missed[from.guid] = true
        -- Whatever the pickup put on the empty cursor is ours to put back; nothing else is.
        if Containers.cursorHeld() then pcall(clear) end
        L.trace("pair2", first, nil, holds)
        return
    end
    window.moves = window.moves + 1
    pcall(pickup, to.bag, to.slot)
    L.trace("pair2", first, S.cursorKind(), true)
    -- A drop the client refused leaves the stack on the cursor: nothing moved.
    if Containers.cursorHeld() then
        pcall(clear)
        window.tried[mover] = true
        window.left[mover] = S.spot(mover, start)
        window.again = true
        return
    end
    if move.tried then
        window.tried[move.tried] = true
        window.left[move.tried] = S.spot(move.tried, land)
    end
    local where = { n = 0 }
    for _, stack in ipairs(snap.stacks) do
        if stack.guid then
            where[stack.guid], where.n = L.slotKey(stack.bag, stack.slot), where.n + 1
        end
    end
    window.pending = { guid = from.guid, from = { bag = from.bag, slot = from.slot },
        to = { bag = to.bag, slot = to.slot }, at = now, where = where, updates = 0,
        mover = mover, start = { bag = start.bag, slot = start.slot } }
end

function S.issue(window, move, now, snap)
    L.returning = true
    pcall(S.pair, window, move, now, snap)
    L.returning = false
    -- A refused drop raises no bag event: the next look comes on the next frame.
    if window.again then
        window.again = nil
        if S.window == window then S.ask() end
    end
end

-- The GUIDs this window does not move again: each tried stack while it stands where that try
-- left it and, a lock's, that is still its home: moved on since (the sort's next burst), or
-- given another home (a merge by hand), it may be returned again.
function S.tried(window, snap)
    local tried, byGuid = {}, L.index().byGuid
    for guid in pairs(window.tried) do
        local left, stack, r = window.left[guid], snap.byGuid[guid], byGuid[guid]
        if left == nil or stack == nil or (stack.bag == left[1] and stack.slot == left[2]
            and (r == nil or r.away or (r.homeBag == left[3] and r.homeSlot == left[4]))) then
            tried[guid] = true
        end
    end
    return tried
end

-- The look's move: one for a stack no first pickup missed, else, unless `strict`, one for a
-- stack that missed. A hand pickup's stack, and an item the hand moved in this window while
-- no lock held it, stay.
function S.plan(window, snap, strict)
    local tried, skip = S.tried(window, snap), L.rehome
    if next(window.hand) ~= nil then
        local byGuid = L.index().byGuid
        skip = {}
        for guid, from in pairs(L.rehome) do skip[guid] = from end
        for guid in pairs(window.hand) do
            if byGuid[guid] == nil then skip[guid] = true end
        end
    end
    local records = L.records()
    if next(window.missed) ~= nil then
        local firm = {}
        for guid in pairs(tried) do firm[guid] = true end
        for guid in pairs(window.missed) do firm[guid] = true end
        local move = L.plan(records, snap, { tried = firm, skip = skip, avoid = window.avoid })
        if move or strict then return move end
    elseif strict then
        return nil
    end
    return L.plan(records, snap, { tried = tried, skip = skip, avoid = window.avoid })
end

-- Whether a stack in use was in use, in that slot, at the last look before the sort's call.
function S.before(window, stack)
    local guid = stack.guid and window.prior[L.slotKey(stack.bag, stack.slot)] or nil
    return guid ~= nil and guid == stack.guid
end

-- A look: on the bags' settle, and again when what blocked one ends.
function S.look(snap)
    S.hookButton()
    local window = S.window
    if window == nil or L.returning then return end
    S.seq = S.seq + 1
    S.looked = S.seq
    local now = L.now()
    if now == nil or now > window.deadline then return S.close(window, "deadline") end
    if window.moves >= window.budget or window.misses >= window.budget then
        return S.close(window, "budget")
    end
    if not S.active() then return S.close(window, "off") end
    if S.live() == 0 then return end
    snap = snap or L.snapshot()
    if snap == nil then return end
    local totals, busy = S.totals(snap)
    if window.unread then window.totals, window.unread = totals, false end
    if S.totalsMoved(window.totals, totals, busy) then
        -- After a loading screen the client gives the bags back a few slots at a time: inside
        -- its grace a read that misses units waits for the next.
        if L.callable(L.worldGrace) and L.worldGrace(snap) then return end
        return S.close(window, "totals")
    end
    S.confirm(window, snap)
    if S.window ~= window then return end
    -- A stack in use before the sort's call counts only until its slot is out of use.
    for key, guid in pairs(window.prior) do
        local stack = snap.at[key]
        if stack == nil or not stack.inUse or stack.guid ~= guid then window.prior[key] = nil end
    end
    -- An empty slot a move is filling cannot be read as in use, so a stack in use holds the
    -- look, not only the two slots a move names; one in use in that slot since before the
    -- sort's call is not the sort's, and holds only a move onto it (the plan makes none).
    for _, stack in ipairs(snap.stacks) do
        if stack.inUse and not S.before(window, stack) then
            L.trace("busy", stack.bag, stack.slot)
            return
        end
    end
    local clear, why = S.clear()
    if not clear then
        L.trace("skip", why)
        return
    end
    local move = S.plan(window, snap)
    if move == nil then
        window.quiet = true
        L.trace("skip", "none")
        return
    end
    local misses = window.misses
    S.issue(window, move, now, snap)
    -- After a miss the next look comes on the next frame where another lock can move.
    if window.misses > misses and S.window == window and S.plan(window, snap, true) then
        S.ask()
    end
end

-- One put-back look on the next frame, coalesced, for a hold that ends with no bag event (a
-- refused drop, a miss, a dialog closing); a look made after the ask answers it. A change in
-- the bags themselves asks the lock's own full look (L.lookSoon). Nothing with no lock stored.
function S.ask()
    if #L.records() == 0 then return end
    S.seq = S.seq + 1
    S.asked = S.seq
    if S.pending then return end
    S.pending = L.callable(BBB.ClientAfter) and BBB.ClientAfter(0, S.later) and true or false
end

function S.later()
    S.pending = false
    if #L.records() == 0 then return end
    pcall(S.unname)
    if S.window ~= nil and S.asked > S.looked then pcall(S.look) end
end

-- ── What the client says ────────────────────────────────────────────────────

function S.ownAddon(name)
    if type(name) ~= "string" then return false end
    return name:match("^%s*(.-)%s*$"):lower() == tostring(L.addon):lower()
end

-- A refusal naming this addon's pickup, heard during the put-back's pair or just after it
-- with no other container pickup made since: the put-back stands down for the session.
function S.refusal(addon, action)
    if not S.ownAddon(addon) or type(action) ~= "string" then return end
    -- The client may name the call with a namespace and its parentheses.
    local name = (action:gsub("%(.-%)%s*$", "")):match("([%w_]+)%s*$")
    if not S.OWN_CALLS[name or ""] then return end
    local now = L.now()
    if L.returning or (S.lastPairAt ~= nil and now ~= nil
        and now - S.lastPairAt <= S.REFUSAL_WINDOW and S.calls == S.pairCalls) then
        S.standDown("refused")
    end
end

-- A container pickup the put-back did not issue that names a held stack's slot in the
-- carried bags: the hand or another addon's own sort is moving it, and its home is where it
-- lands once it has left that slot. Any other carried stack it names inside a window is the
-- hand's for that window.
function S.pickedUp(bag, slot)
    if L.returning or #L.records() == 0 then return end
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    if not L.whole(bag) or not L.whole(slot) or not L.isCarried(bag) then return end
    local guid = L.guidAt(bag, slot)
    if guid == nil then return end
    local r = L.index().byGuid[guid]
    if r == nil then
        if S.window ~= nil then S.window.hand[guid] = true end
        return
    end
    if r.away or L.rehome[guid] ~= nil then return end
    L.rehome[guid] = { bag = bag, slot = slot }
end

-- The stacks in use at a look outside a window, by slot: what the next sort's call finds in
-- use not of its doing.
function S.seen(snap)
    local prior = {}
    for _, stack in ipairs(snap.stacks) do
        if stack.inUse and stack.guid then prior[L.slotKey(stack.bag, stack.slot)] = stack.guid end
    end
    S.prior = prior
end

L.onLook = function(snap)
    if S.window == nil then S.seen(snap) end
    S.look(snap)
end

-- Whether the client has a loot window open, as it answers now: the game's loot frame shown, or
-- loot listed (an auto-loot or another addon's loot frame shows none of the game's).
function S.lootOpen()
    if L.shown("LootFrame") then return true end
    local count = rawget(_G, "GetNumLootItems")
    if not L.callable(count) then return false end
    local ok, n = pcall(count)
    n = ok and BBB.PlainValue(n) or nil
    return L.whole(n) and n > 0
end

L.onSwitch = function()
    -- Off with no lock stored no loot window's open or close was heard.
    S.loot = S.lootOpen()
    if S.stood ~= nil and S.switchOn() and L.enabled() then S.resume() end
    if not S.active() then S.close(S.window, "off") end
end

-- A carried slot freed with no bag event (the sort's unmoved items, the auction house's Sell
-- slot letting its stack go): it is no longer in use before any sort, and inside a window the
-- lock looks again on the next frame.
function S.unlocked(bag, slot)
    if #L.records() == 0 then return end
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    if not L.whole(bag) or not L.whole(slot) or not L.isCarried(bag) then return end
    local key = L.slotKey(bag, slot)
    S.prior[key] = nil
    if S.window ~= nil then S.window.prior[key] = nil end
    if L.sortWindowOpen() and L.callable(L.lookSoon) then L.lookSoon() end
end

-- A bag report for a bag of a pair still unconfirmed: the swap was not turned down quietly.
function S.bagUpdate(bag)
    local pending = S.window and S.window.pending
    if pending == nil then return end
    bag = BBB.PlainValue(bag)
    if bag == pending.from.bag or bag == pending.to.bag then
        pending.updates = pending.updates + 1
    end
end

L.sortEvent = function(event, ...)
    if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
        S.refusal(...)
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        S.close(S.window, "equipment")
    elseif event == "PLAYER_LOGOUT" then
        S.close(S.window, "logout")
    elseif event == "LOOT_OPENED" then
        S.loot = true
    elseif event == "LOOT_CLOSED" then
        S.loot = false
        S.look()
    elseif event == "ITEM_UNLOCKED" then
        S.unlocked(...)
    elseif event == "BAG_UPDATE" then
        S.bagUpdate(...)
    elseif event == "CURSOR_CHANGED" or event == "CURRENT_SPELL_CAST_CHANGED" then
        -- Synchronous: heard inside the player's own cursor or cast call, before the client has
        -- marked the slots in use, so the look waits for the next frame.
        if S.window ~= nil or next(L.rehome) ~= nil then S.ask() end
    elseif event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_ALIVE"
        or event == "PLAYER_UNGHOST" then
        S.look()
    end
end

-- For a bag addon that calls the game's sort through a reference of its own, which the hook below
-- does not hear: the window opens as after the hooked call. `byPlayer` says the call is the
-- player's own press of that addon's button, which the breaker never counts as a re-sort.
BBB.ItemLockSortCalled = function(byPlayer)
    pcall(function()
        if byPlayer == true then S.pressedAt = L.now() end
        S.arm()
    end)
end

-- A pickup the bags sprang back: the stack never left its slot, as S.unname finds.
L.onSprungBack = function(guid) L.rehome[guid] = nil end

-- In the main chunk, so a caller that looks the sort up through C_Container after load
-- reaches the hooked function.
do
    pcall(S.hookButton)
    local ns = rawget(_G, "C_Container")
    local hook = rawget(_G, "hooksecurefunc")
    if type(ns) == "table" and L.callable(hook) then
        if L.callable(ns.SortBags) then
            pcall(hook, ns, "SortBags", function() pcall(S.arm) end)
        end
        for _, name in ipairs({ "PickupContainerItem", "SplitContainerItem" }) do
            if L.callable(ns[name]) then
                pcall(hook, ns, name, function(bag, slot)
                    if not L.returning then S.calls = S.calls + 1 end
                    pcall(S.pickedUp, bag, slot)
                end)
            end
        end
    end
end

if type(BBB._seams) == "table" then
    BBB._seams.ItemLockSortState = function()
        local window = S.window
        return { stood = S.stood, streak = S.streak, chain = S.chain, plan = L.plan,
            window = window and { deadline = window.deadline, budget = window.budget,
                moves = window.moves, moved = window.moved } or nil }
    end
end
