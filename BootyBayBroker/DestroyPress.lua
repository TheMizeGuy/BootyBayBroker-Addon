-- DestroyPress.lua — the Destroy page's press (WoW Forever's Disenchant page): it disenchants, and
-- milling and prospecting stay by hand. Retail and WoW Forever only: `_Mainline.toc` alone lists
-- it. The press is the game's own action button (SecurePress.lua), whose OnClick casts: inside the
-- click this file re-reads the stack the page shows and hands over that one stack and its spell,
-- and after it opens a flight the bags settle. One click is at most one cast on the one stack the
-- page marks; nothing casts in combat or over an open loot window, and nothing is queued for later.
-- A refusal of the game's is kept for the client build that gave it (`global.disenchantRefused`).
--
-- The cast and the container use are the client's: this file never makes either call, never
-- clicks the button, names no macro and no binding, and answers none of the game's questions.

local _, BBB = ...

local ActionKit = BBB.ActionKit
local S = BBB.SecurePress

-- ── Switches ────────────────────────────────────────────────────────────────
-- Ships on, in the stored idiom so AppData.lua or a typed /run line can put it away, and read at
-- every paint and every click.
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

-- The press, and beside it the file's private functions and session state, never saved.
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

-- The spell a press may name and the least stack it takes: Disenchant's row of the page's own
-- table (DestroyLocal.lua, loaded first), so the press and the page never name two.
P.METHOD_SPELLS = {}
for _, entry in ipairs(type(BBB.DestroyLocal) == "table" and BBB.DestroyLocal.METHODS or {}) do
    if entry.method == "disenchant" then P.METHOD_SPELLS[entry.spellId] = entry.minStack end
end

-- Heard on the private listener. The cast's own events, matched to the flight by the cast's
-- GUID; the windows through which a stack can leave by other hands; and what clears it.
P.CAST_EVENTS = { "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_FAILED_QUIET" }
P.CAST_STOPS = { UNIT_SPELLCAST_INTERRUPTED = true, UNIT_SPELLCAST_FAILED = true,
    UNIT_SPELLCAST_FAILED_QUIET = true }
P.COUNTER_EVENTS = { MERCHANT_SHOW = true, BANKFRAME_OPENED = true, MAIL_SHOW = true,
    TRADE_SHOW = true, GUILDBANKFRAME_OPENED = true }
P.OTHER_EVENTS = { "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_DISABLED" }
P.LOOT_EVENTS = { LOOT_READY = true, LOOT_OPENED = true, LOOT_CLOSED = false }
-- The game's own refusals of the cast, the only ones the account keeps, and how long after the
-- click one may come, in seconds.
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

-- A client boolean as "yes", "no", "absent" (nothing published) or "unreadable" (a raise, a
-- secret, anything but a plain boolean).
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

-- The player's cursor: nil when empty, "spell" while a spell waits for a target, "busy"
-- for anything else on it, "unreadable" where a read cannot say. Nothing is cleared here.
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

-- The refusal the account keeps for the client build that gave it: a new build is asked again.
function P.keepRefusal()
    if P.recalled ~= true or not P.GAME_WORDS[P.latch.word] then return end
    local build = BBB.ClientBuild()
    pcall(function() BBB.db.global.disenchantRefused = build end)
end

-- Read once the account file is open.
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

-- The drawn state's class: a row coming under the press and the press ready are one
-- standing; every other state is its own.
function P.classOf(state)
    if state == "ready" or state == "dwell" then return "armable" end
    return state
end

-- ── The checks ──────────────────────────────────────────────────────────────

-- Everything that stops a press before the cursor or the stack is read: the word or nil.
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

-- The stack in (bag, slot) read afresh: { link, count, locked, itemId, guid } or nil for an
-- empty slot, and whether a read could not answer.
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

-- The row's own stack, as the press itself reads it: nil, or the refusal and its diff.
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

-- The final live revalidation: the press's own read of the stack, then the page's model
-- judging it afresh (the rule, the spell, the figure). The answer is the record the click
-- acts on, which names the row's own slot, or nil, the word and its diff.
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

-- Whether what the cast gives has a place in the bags, by the page's model: the click asks it again
-- inside BBB:DestroyLocalCheck.
function P.room(target)
    local room = BBB.DestroyLocalRoom
    if not P.callable(room) then return false end
    local ok, answer = pcall(room, BBB, target)
    return ok and answer == true
end

-- ── The click ───────────────────────────────────────────────────────────────

-- What this click may do, asked inside it: the cast on the row's own stack, the stop that drops
-- a waiting spell, or the word that stopped it. A click inside the dwell says nothing, so a stop
-- the player saw still stands.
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
    -- What the press acts on stood for the dwell, the row under it and the press, and is drawn ready.
    local shown = BBB.PlainValue(target.shownAt)
    if not P.lit or now == nil or type(shown) ~= "number" or now - shown < P.dwell()
        or not P:stood("armable", now) then
        return nil
    end
    local fresh, refusal, diff = P.check(target)
    if fresh == nil then return nil, nil, refusal, diff end
    -- The shared press casts a spell that names no stack as it is, and a destroy spell takes one.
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

-- Nothing proves what an undated click did: no later press acts until the stack's fate is read.
function P.unproved(armed)
    local target = armed.target
    P.hold = { guid = target.guid, bag = target.bag, slot = target.slot,
        count = target.count, minStack = target.minStack, heard = false }
end

function P.cast(armed)
    if P.flag("SpellIsTargeting") == "yes" then
        -- The client took the cast and refused the target: the spell waits on the cursor.
        S.disarm(armed.token)
        if P.callable(BBB.DestroyLocalNoteRefused) then
            pcall(BBB.DestroyLocalNoteRefused, BBB, armed.target.guid)
        end
        return
    end
    P.openFlight(armed)
end


-- A refusal is the click's where it comes at once, before the cast it makes has started: what else of
-- the addon's the client refuses while the cast runs says nothing of the press.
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

-- What became of the flight's stack: "gone", "consumed" (a stack of several lost the
-- method's count), "untouched", "changed", or nil where a read cannot say.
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
    -- What it gave still lies in its window, however long the player takes.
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

-- An unknown outcome holds every later press until its stack's fate is read: gone from the
-- bags lifts it at once, and still there as it was lifts it at a bag update heard after.
function P.holdStanding()
    local hold = P.hold
    if hold == nil then return false end
    local fate = P.fate(hold)
    if fate == "gone" or fate == "consumed" then return P.liftHold() end
    if fate == "untouched" and hold.heard then return P.liftHold() end
    return true
end

-- ── The listener ────────────────────────────────────────────────────────────
-- Sets flags and asks for a repaint; performs nothing.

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
        -- A cast the client refused before it started (moving, mounted, on cooldown) fails in
        -- the click's own frame; a later stop with no start matched may be another cast's.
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
        -- The settle time runs from the window's close.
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

-- Laid over its face where the switches are on; hidden and inert where they are not, and never
-- built on a client build known to refuse it.
function P.sync()
    P.recall()
    return P:stand(P.switchesOn() and not P.paused() and (P.press ~= nil or P.latch.word == nil))
end

-- ── The public half ─────────────────────────────────────────────────────────

--- The press over `face` (a kit button that draws it), built once where the switches are
--- on and the client has the template: the press, or nil and `disabled`, `paused`, `latched`
--- (this client build refused it before) or `template_absent`. `onAnswer`, optional, is called
--- after every click and on the flight's events, for the page to repaint. Called again it
--- re-reads the switches, so a press switched on mid-session is built then.
function BBB:DestroyPressBuild(face, onAnswer)
    if type(face) == "table" then P.face = face end
    if P.callable(onAnswer) then P.onAnswer = onAnswer end
    P.sync()
    if not P.switchesOn() then return nil, "disabled" end
    if P.paused() then return nil, "paused" end
    if P.press == nil then return nil, P.latch.word ~= nil and "latched" or "template_absent" end
    return P.press
end

--- The stack the press acts on (a row of DestroyLocalRows) or nil. Never arms: a different
--- stack disarms.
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

--- Whether a click could act now, the stack aside: true, or false and the gate's word.
function BBB:DestroyPressReady()
    P.sync()
    if P.press == nil and P.switchesOn() then
        return false, P.latch.word ~= nil and "latched" or "template_absent"
    end
    local word = P.gate()
    if word ~= nil then return false, word end
    return true
end

--- How the press is drawn: ready, dwell, combat, pending (a cast under way, or a loot window
--- open), held, cursor, full (no place in the bags for what it gives), off, latched or none; then
--- whether that state has stood the dwell since it was first drawn.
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

--- What the last click answered: `{ word, diff }`, or nil (no click, or one that acted).
--- The same table until the next click that counts, which answers a new one, so a page can
--- tell a stop it let go from the next; a click inside the dwell leaves it standing.
--- `diff` is `{ field, was, now, reason }`.
function BBB:DestroyPressSaid()
    return P.said
end

--- The GUID of the stack a cast of the press is breaking down now, or nil with none in flight. The
--- client holds it in use until the cast's loot window shut.
function BBB:DestroyPressFlying()
    return P.flight ~= nil and P.flight.guid or nil
end

--- The flight's outcome once, a `BBB.DESTROY_PRESS_OUTCOMES` word and its stack's GUID, or nil while
--- it settles or with none in flight. Asked by the page's repaint, never by a timer. An unknown
--- outcome holds every later press until the stack's fate is read.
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
