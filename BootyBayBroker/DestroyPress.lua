-- The Destroy page's press: one click casts Disenchant at most once, on the stack the page marks,
-- through the game's own action button (`SecurePress.lua`). Milling and prospecting stay by hand.

local _, BBB = ...

local ActionKit = BBB.ActionKit
local S = BBB.SecurePress

if BBB.DESTROY_PRESS_ENABLED == nil then BBB.DESTROY_PRESS_ENABLED = true end

-- ── Closed vocabularies ─────────────────────────────────────────────────────

BBB.DESTROY_PRESS_REFUSALS = { "disabled", "paused", "latched", "in_combat", "in_flight",
    "outcome_unknown", "cursor_busy", "cursor_unreadable", "dwell", "no_target", "spell_unknown",
    "item_absent", "slot_changed", "count_changed", "locked", "player_locked", "identity_unreadable",
    "left_out",
    "price_changed", "bags_full", "proof_stale", "template_absent", "action_forbidden", "action_blocked" }

BBB.DESTROY_PRESS_OUTCOMES = { "confirmed", "failed", "unknown" }

local REFUSAL_SET = {}
for _, word in ipairs(BBB.DESTROY_PRESS_REFUSALS) do REFUSAL_SET[word] = true end

-- Also holds this file's private functions and session state.
local P
P = S.new({
    words = REFUSAL_SET, unreadable = "identity_unreadable",
    choose = function(now) return P.choose(now) end,
    cast = function(armed) return P.cast(armed) end,
    unproved = function(armed) return P.unproved(armed) end,
    refused = function(word, call) return P.refused(word, call) end,
    answer = function()
        P.keepRefusal()
        if S.callable(P.onAnswer) then P.onAnswer() end
    end,
    built = function() return P.listen() end,
})

-- Only Disenchant's row of the page's table, which `DestroyLocal.lua` loads first.
P.METHOD_SPELLS = {}
for _, entry in ipairs(type(BBB.DestroyLocal) == "table" and BBB.DestroyLocal.METHODS or {}) do
    if entry.method == "disenchant" then P.METHOD_SPELLS[entry.spellId] = entry.minStack end
end

-- `COUNTER_EVENTS` open windows through which a stack can leave the bags another way, so its
-- absence then does not prove the cast.
P.CAST_EVENTS = { "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_FAILED_QUIET" }
P.CAST_STOPS = { UNIT_SPELLCAST_INTERRUPTED = true, UNIT_SPELLCAST_FAILED = true,
    UNIT_SPELLCAST_FAILED_QUIET = true }
P.COUNTER_EVENTS = { MERCHANT_SHOW = true, BANKFRAME_OPENED = true, MAIL_SHOW = true,
    TRADE_SHOW = true, GUILDBANKFRAME_OPENED = true }
P.OTHER_EVENTS = { "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_DISABLED" }
P.LOOT_EVENTS = { LOOT_READY = true, LOOT_OPENED = true, LOOT_CLOSED = false }
-- The only refusals saved for the account, and how many seconds after the click one may come.
P.GAME_WORDS = { action_forbidden = true, action_blocked = true }
P.REFUSAL_WINDOW = 1

P.onAnswer = nil
P.loot = nil         -- whether a loot window opened (true) or shut (false) last; nil before either
P.recalled = false
P.lit = false        -- whether the last paint drew the press ready, over the target it has now
P.listener = nil
P.target = nil
P.flight = nil
P.hold = nil

-- ── Small helpers ───────────────────────────────────────────────────────────

P.callable, P.frameNow, P.dwell = S.callable, S.frameNow, S.dwell

function P.whole(value)
    return type(value) == "number" and value == value and value == math.floor(value)
end

-- "absent" means the client has no such function; "unreadable" means it raised, or answered a
-- secret or anything but a boolean.
function P.flag(name)
    local fn = rawget(_G, name)
    if not P.callable(fn) then return "absent" end
    local ok, raw = pcall(fn)
    if not ok then return "unreadable" end
    local plain = BBB.PlainValue(raw)
    if plain == true then return "yes" end
    if plain == false then return "no" end
    return "unreadable"
end

-- nil for an empty cursor, "spell" while a spell waits for its target, "busy" for anything else on
-- it.
function P.cursor()
    local info = rawget(_G, "GetCursorInfo")
    if not P.callable(info) then return "unreadable" end
    local ok, raw = pcall(info)
    if not ok then return "unreadable" end
    local busy = false
    if type(raw) ~= "nil" then
        if BBB.PlainValue(raw) == nil then return "unreadable" end
        busy = true
    end
    local has = P.flag("CursorHasItem")
    local targeting = P.flag("SpellIsTargeting")
    if has == "absent" or has == "unreadable" or targeting == "absent"
        or targeting == "unreadable" then
        return "unreadable"
    end
    local spell = targeting == "yes"
    for _, name in ipairs({ "SpellCanTargetItem", "SpellCanTargetItemID" }) do
        local answer = P.flag(name)
        if answer == "unreadable" then return "unreadable" end
        if answer == "yes" then spell = true end
    end
    local repair = P.flag("InRepairMode")
    if repair == "unreadable" then return "unreadable" end
    if busy or has == "yes" or repair == "yes" then return "busy" end
    if spell then return "spell" end
    return nil
end

-- Whether a loot window stands open: a cast shuts it over whatever is still in it.
function P.looting()
    if P.loot == false then return false end
    local count = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetNumLootItems")))
    if type(count) == "number" then return count > 0 end
    return P.loot == true
end

-- Saved with the client build that gave the refusal, so a new build is asked again.
function P.keepRefusal()
    if P.recalled ~= true or not P.GAME_WORDS[P.latch.word] then return end
    local build = BBB.ClientBuild()
    pcall(function() BBB.db.global.disenchantRefused = build end)
end

function P.recall()
    if P.recalled or type(BBB.db) ~= "table" then return end
    P.recalled = true
    local ok, kept = pcall(function() return BBB.db.global.disenchantRefused end)
    if ok and type(kept) == "number" and kept == BBB.ClientBuild() then P.latch.word = "action_blocked" end
end

function P.paused()
    if not P.callable(BBB.HelperActionFamilyDisabled) then return false end
    local ok, off = pcall(BBB.HelperActionFamilyDisabled, BBB, "destroy")
    return not ok or off == true
end

function P.switchesOn()
    return BBB.DESTROY_PRESS_ENABLED == true and BBB.DESTROY_LOCAL_ENABLED == true
        and BBB.ACTION_ADAPTERS_ENABLED == true and BBB.LOGISTICS_ENABLED ~= false
end

-- "ready" and "dwell" count as one standing, so turning ready does not start the dwell again.
function P.classOf(state)
    if state == "ready" or state == "dwell" then return "armable" end
    return state
end

-- ── The checks ──────────────────────────────────────────────────────────────

function P.gate()
    if not P.switchesOn() then return "disabled" end
    if P.paused() then return "paused" end
    local held = P:held()
    if held ~= nil then return held end
    if P.flight ~= nil or P.looting() then return "in_flight" end
    if P.holdStanding() then return "outcome_unknown" end
    return nil
end

function P.carriedBag(bag)
    local containers = BBB.Containers
    if not P.whole(bag) or type(containers) ~= "table"
        or not P.callable(containers.carriedBags) then
        return false
    end
    for _, carried in ipairs(containers.carriedBags()) do
        if carried == bag then return true end
    end
    return false
end

-- The second return is true when something could not be read; nil with false is an empty slot.
function P.stackAt(bag, slot)
    local containers = BBB.Containers
    local api = type(containers) == "table" and P.callable(containers.readApi)
        and containers.readApi() or nil
    if api == nil then return nil, true end
    local ok, record = pcall(containers.readSlot, api, bag, slot)
    if not ok then return nil, true end
    if record == nil then return nil, false end
    local stack = { link = record.link, count = record.count, locked = record.locked,
        itemId = record.itemId }
    local location = rawget(_G, "ItemLocation")
    local item = rawget(_G, "C_Item")
    if type(location) ~= "table" or not P.callable(rawget(location, "CreateFromBagAndSlot"))
        or type(item) ~= "table" or not P.callable(item.GetItemGUID) then
        return stack, true
    end
    local made, at = pcall(location.CreateFromBagAndSlot, location, bag, slot)
    if not made or type(at) ~= "table" then return stack, true end
    local read, guid = pcall(item.GetItemGUID, at)
    guid = read and BBB.PlainValue(guid) or nil
    if type(guid) ~= "string" or guid == "" then return stack, true end
    stack.guid = guid
    return stack, false
end

function P.identity(target)
    if not P.carriedBag(target.bag) or not P.whole(target.slot) or target.slot < 1
        or P.METHOD_SPELLS[target.spellId] == nil or type(target.guid) ~= "string" then
        return "slot_changed"
    end
    local now, unreadable = P.stackAt(target.bag, target.slot)
    if now == nil and not unreadable then return "item_absent" end
    if unreadable or now == nil then return "identity_unreadable" end
    if now.link == nil or now.link ~= target.link then
        return "slot_changed", { field = "link", was = target.link, now = now.link }
    end
    if now.guid ~= target.guid then
        return "slot_changed", { field = "guid", was = target.guid, now = now.guid }
    end
    if BBB.Containers.playerHeld(target.bag, target.slot) then return "player_locked" end
    if now.count ~= target.count then
        return "count_changed", { field = "count", was = target.count, now = now.count }
    end
    if now.locked then return "locked", { field = "locked" } end
    return nil
end

-- The last check inside the click: this file's own read of the stack, then the page's model judging
-- it afresh.
function P.check(target)
    local word, diff = P.identity(target)
    if word ~= nil then return nil, word, diff end
    local check = BBB.DestroyLocalCheck
    if not P.callable(check) then return nil, "left_out" end
    local ok, fresh, said, detail = pcall(check, BBB, target)
    if not ok then return nil, "identity_unreadable" end
    if fresh == nil then
        if not REFUSAL_SET[said] then said = "identity_unreadable" end
        return nil, said, detail
    end
    if type(fresh) ~= "table" or fresh.bag ~= target.bag or fresh.slot ~= target.slot
        or fresh.guid ~= target.guid or fresh.spellId ~= target.spellId then
        return nil, "slot_changed"
    end
    return { bag = target.bag, slot = target.slot, guid = target.guid, link = target.link,
        key = target.key, itemId = target.itemId, count = target.count,
        spellId = target.spellId, minStack = P.METHOD_SPELLS[target.spellId] }
end

function P.room(target)
    local room = BBB.DestroyLocalRoom
    if not P.callable(room) then return false end
    local ok, answer = pcall(room, BBB, target)
    return ok and answer == true
end

-- ── The click ───────────────────────────────────────────────────────────────

-- Runs inside the click. Returns "cast" and its stack, "stop" to drop a waiting spell, or nil, nil
-- and the word that stopped it. A click within the dwell gives no word, so the stop the player last
-- saw stays on screen.
function P.choose(now)
    local word = P.gate()
    if word ~= nil then return nil, nil, word end
    local cursor = P.cursor()
    if cursor == "unreadable" then return nil, nil, "cursor_unreadable" end
    if cursor == "busy" then return nil, nil, "cursor_busy" end
    if cursor == "spell" then
        if P.drawn == nil or P.drawn.class ~= "cursor" then return nil, nil, "cursor_busy" end
        if not P:stood("cursor", now) then return nil end
        return "stop"
    end
    local target = P.target
    if target == nil then return nil, nil, "no_target" end
    -- Both the row and the press must have stood for the dwell and been drawn ready.
    local shown = BBB.PlainValue(target.shownAt)
    if not P.lit or now == nil or type(shown) ~= "number" or now - shown < P.dwell()
        or not P:stood("armable", now) then
        return nil
    end
    local fresh, refusal, diff = P.check(target)
    if fresh == nil then return nil, nil, refusal, diff end
    -- Without a bag and slot the shared press casts the spell with no target, and Disenchant needs
    -- one.
    if not (P.whole(fresh.bag) and P.whole(fresh.slot)) then return nil, nil, "identity_unreadable" end
    return "cast", fresh
end

function P.openFlight(armed)
    local target = armed.target
    P.flight = { guid = target.guid, bag = target.bag, slot = target.slot, key = target.key,
        link = target.link, itemId = target.itemId, count = target.count,
        spellId = target.spellId, minStack = target.minStack, castGuid = armed.castGuid,
        stopped = armed.stopped, token = armed.token,
        at = ActionKit.serverNow(BBB), atFrame = armed.at, reported = false,
        counterOpened = false, aborted = false }
end

-- Nothing proves when this click ran, so no later press acts until the stack's fate is read.
function P.unproved(armed)
    local target = armed.target
    P.hold = { guid = target.guid, bag = target.bag, slot = target.slot,
        count = target.count, minStack = target.minStack, heard = false }
end

function P.cast(armed)
    if P.flag("SpellIsTargeting") == "yes" then
        -- The client took the cast but refused the target, so the spell waits on the cursor.
        S.disarm(armed.token)
        if P.callable(BBB.DestroyLocalNoteRefused) then
            pcall(BBB.DestroyLocalNoteRefused, BBB, armed.target.guid)
        end
        return
    end
    P.openFlight(armed)
end


-- Counts only a refusal that comes before the cast starts. What the client refuses this addon while
-- the cast runs says nothing of the press.
function P.refused(word, call)
    local flight, now = P.flight, P.frameNow()
    if flight == nil or flight.castGuid ~= nil or not S.ownCall(call)
        or (now ~= nil and flight.atFrame ~= nil and now - flight.atFrame > P.REFUSAL_WINDOW) then
        return
    end
    P.latch.word = word
    P:answer()
end

-- ── The flight and the hold ─────────────────────────────────────────────────

function P.inInventory(guid)
    local item = rawget(_G, "C_Item")
    local fn = type(item) == "table" and item.IsItemGUIDInInventory or nil
    if not P.callable(fn) or type(guid) ~= "string" then return nil end
    local ok, answer = pcall(fn, guid)
    if not ok then return nil end
    answer = BBB.PlainValue(answer)
    if answer == true or answer == false then return answer end
    return nil
end

-- "consumed" is a stack of several that lost one cast's count. nil means a read cannot say.
function P.fate(record)
    local carried = P.inInventory(record.guid)
    if carried == nil then return nil end
    if carried == false then
        if record.count == record.minStack then return "gone" end
        return "changed"
    end
    local now, unreadable = P.stackAt(record.bag, record.slot)
    if unreadable and (now == nil or now.guid == nil) then return nil end
    -- A single piece still carried was not broken down, whichever slot it lies in now.
    if now == nil or now.guid ~= record.guid then
        return record.count == record.minStack and "untouched" or "changed"
    end
    if now.locked then return nil end
    if now.count == record.count then return "untouched" end
    if record.minStack > 1 and now.count == record.count - record.minStack then
        return "consumed"
    end
    return "changed"
end

function P.settleTimePassed(flight)
    local now = ActionKit.serverNow(BBB)
    local ceiling = math.max(1, math.floor(BBB.StoredBound(BBB.DESTROY_SETTLE_SECONDS, 10)))
    if now ~= nil and flight.at ~= nil then return now - flight.at >= ceiling end
    -- No server clock: the frame clock bounds it, and with neither the flight never times out.
    local frame, since = P.frameNow(), flight.sinceFrame or flight.atFrame
    return frame ~= nil and since ~= nil and frame - since >= ceiling
end

function P.observe(flight)
    if flight.aborted or flight.counterOpened then return "unknown" end
    local fate = P.fate(flight)
    if fate == "gone" or fate == "consumed" then return "confirmed" end
    -- What the cast gave still lies in the loot window, however long the player takes.
    if P.looting() then return nil end
    if flight.stopped and fate == "untouched" then return "failed" end
    if not P.settleTimePassed(flight) then return nil end
    if flight.reported and fate == "untouched" then return "failed" end
    return "unknown"
end

function P.liftHold()
    P.hold = nil
    return false
end

-- A stack that is still there unchanged proves nothing until a bag update has come since.
function P.holdStanding()
    local hold = P.hold
    if hold == nil then return false end
    local fate = P.fate(hold)
    if fate == "gone" or fate == "consumed" then return P.liftHold() end
    if fate == "untouched" and hold.heard then return P.liftHold() end
    return true
end

-- ── The listener ────────────────────────────────────────────────────────────

function P.castPayload(...)
    local unit, guid, spell = ...
    unit, guid, spell = BBB.PlainValue(unit), BBB.PlainValue(guid), BBB.PlainValue(spell)
    if unit ~= "player" or type(guid) ~= "string" or type(spell) ~= "number" then return nil end
    return guid, spell
end

function P.onCast(event, ...)
    local guid, spell = P.castPayload(...)
    if guid == nil then return end
    local record = P.flight or (P.armed and P.armed.shape == "cast" and P.armed) or nil
    if record == nil then return end
    local spellId = record.spellId or (record.target and record.target.spellId)
    if event == "UNIT_SPELLCAST_START" then
        if record.castGuid == nil and spell == spellId then record.castGuid = guid end
    elseif record.castGuid ~= nil and guid == record.castGuid then
        if P.CAST_STOPS[event] then record.stopped = true end
        if P.flight == record then record.reported = true end
    elseif record.castGuid == nil and spell == spellId and P.CAST_STOPS[event]
        and (record == P.armed or P.frameNow() == record.atFrame) then
        -- A cast the client refuses before it starts (moving, mounted, on cooldown) fails in the
        -- click's own frame. A later stop with no matching start may be another cast's.
        record.stopped = true
        if P.flight == record then record.reported = true end
    end
end

function P.onEvent(_, event, ...)
    if P.CAST_STOPS[event] or event == "UNIT_SPELLCAST_START"
        or event == "UNIT_SPELLCAST_SUCCEEDED" then
        P.onCast(event, ...)
        return P:answer()
    end
    if P.LOOT_EVENTS[event] ~= nil then
        P.loot = P.LOOT_EVENTS[event]
        -- The settle time runs from the loot window's close, not from the click.
        if P.flight ~= nil then P.flight.at, P.flight.sinceFrame = ActionKit.serverNow(BBB), P.frameNow() end
        return P:answer()
    end
    if event == "BAG_UPDATE_DELAYED" then
        if P.flight ~= nil then P.flight.reported = true end
        if P.hold ~= nil then P.hold.heard = true end
    elseif P.COUNTER_EVENTS[event] then
        if P.flight ~= nil then P.flight.counterOpened = true end
        return
    elseif event == "PLAYER_ENTERING_WORLD" then
        if P.flight ~= nil then P.flight.aborted = true end
    end
    P:inert()
    if P.flight ~= nil or P.hold ~= nil then P:answer() end
end

function P.listen()
    if P.listener ~= nil then return end
    local create = rawget(_G, "CreateFrame")
    if not P.callable(create) then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return end
    P.listener = frame
    pcall(frame.SetScript, frame, "OnEvent", P.onEvent)
    for _, event in ipairs(P.CAST_EVENTS) do
        local unitOk = P.callable(frame.RegisterUnitEvent)
            and pcall(frame.RegisterUnitEvent, frame, event, "player")
        if not unitOk then pcall(frame.RegisterEvent, frame, event) end
    end
    for event in pairs(P.COUNTER_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    for event in pairs(P.LOOT_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    for _, event in ipairs(P.OTHER_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
end

-- Never built on a client build known to refuse it.
function P.sync()
    P.recall()
    return P:stand(P.switchesOn() and not P.paused() and (P.press ~= nil or P.latch.word == nil))
end

-- ── The public half ─────────────────────────────────────────────────────────

--- Returns the press, or nil and why there is none. Calling it again builds a press that was
--- switched on mid-session. `onAnswer` runs after every click and on the cast's events, so the page
--- can repaint.
function BBB:DestroyPressBuild(face, onAnswer)
    if type(face) == "table" then P.face = face end
    if P.callable(onAnswer) then P.onAnswer = onAnswer end
    P.sync()
    if not P.switchesOn() then return nil, "disabled" end
    if P.paused() then return nil, "paused" end
    if P.press == nil then return nil, P.latch.word ~= nil and "latched" or "template_absent" end
    return P.press
end

function BBB:DestroyPressSetTarget(target)
    if type(target) ~= "table" then target = nil end
    local was = P.target
    if was == nil or target == nil or was.guid ~= target.guid or was.bag ~= target.bag
        or was.slot ~= target.slot or was.spellId ~= target.spellId then
        P:inert()
        P.lit = false
    end
    P.target = target
    P.sync()
end

--- Whether a click could act now, whatever stack it would take.
function BBB:DestroyPressReady()
    P.sync()
    if P.press == nil and P.switchesOn() then
        return false, P.latch.word ~= nil and "latched" or "template_absent"
    end
    local word = P.gate()
    if word ~= nil then return false, word end
    return true
end

--- The state to draw, and whether it has stood for the dwell. "pending" is a cast under way or an
--- open loot window; "full" means the bags have no room for what the cast gives.
function BBB:DestroyPressState()
    P.sync()
    local now = P.frameNow()
    local state
    if P.press == nil or not P.switchesOn() or P.paused() then
        state = "off"
    elseif P.latch.word ~= nil then
        state = "latched"
    elseif ActionKit.inCombat("closed") then
        state = "combat"
    elseif P.flight ~= nil or P.looting() then
        state = "pending"
    elseif P.holdStanding() then
        state = "held"
    elseif P.cursor() == "spell" then
        state = "cursor"
    elseif P.target == nil then
        state = "none"
    elseif not P.room(P.target) then
        state = "full"
    else
        local shown = BBB.PlainValue(P.target.shownAt)
        if now == nil or type(shown) ~= "number" or now - shown < P.dwell() then
            state = "dwell"
        else
            state = "ready"
        end
    end
    local class = P.classOf(state)
    P:draw(class, now)
    -- A flip to ready stands the dwell before the press is drawn ready.
    if state == "ready" and not P:stood("armable", now) then state = "dwell" end
    P.lit = state == "ready"
    return state, P:stood(class, now)
end

--- Stays the same table until the next click that counts, so a page can tell a stop it already
--- showed from a new one.
function BBB:DestroyPressSaid()
    return P.said
end

--- The client holds this stack in use until the cast's loot window is shut.
function BBB:DestroyPressFlying()
    return P.flight ~= nil and P.flight.guid or nil
end

--- Gives each outcome once, and nil while the cast settles. The page asks at its repaint, never on
--- a timer. "unknown" holds every later press until the stack's fate is read.
function BBB:DestroyPressSettle()
    local flight = P.flight
    if flight == nil then return nil end
    local outcome = P.observe(flight)
    if outcome == nil then return nil end
    P.flight = nil
    S.disarm(flight.token)
    if outcome == "unknown" then
        P.hold = { guid = flight.guid, bag = flight.bag, slot = flight.slot,
            count = flight.count, minStack = flight.minStack, heard = false }
    end
    return outcome, flight.guid
end
