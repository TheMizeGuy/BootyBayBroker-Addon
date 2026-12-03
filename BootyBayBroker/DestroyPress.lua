-- DestroyPress.lua — the Destroy page's press. Retail and WoW Forever only: `_Mainline.toc`
-- alone lists it. One button built from the game's InsecureActionButtonTemplate, whose own
-- OnClick casts: our PreClick re-reads the stack the page shows and only then sets the four
-- attributes that handler reads, and our PostClick clears them and opens a flight the bags
-- settle. One click is at most one cast on the one stack the player picked; nothing casts in
-- combat, nothing but a click sets an attribute, and nothing is queued for later.
--
-- The cast and the container use are the client's: this file never makes either call, never
-- clicks the button, names no macro and no binding, and answers none of the game's questions.

local ADDON_NAME, BBB = ...

local ActionKit = BBB.ActionKit

-- ── Switches ────────────────────────────────────────────────────────────────
-- Ships off, in the stored idiom so AppData.lua or a typed /run line can arm it, and read at
-- every paint and every click.
if BBB.DESTROY_PRESS_ENABLED == nil then BBB.DESTROY_PRESS_ENABLED = false end

-- One click, one cast.
local DESTROY_PRESS_CASTS = 1

-- ── Closed vocabularies ─────────────────────────────────────────────────────

BBB.DESTROY_PRESS_REFUSALS = { "disabled", "paused", "latched", "in_combat", "in_flight",
    "outcome_unknown", "cursor_busy", "cursor_unreadable", "dwell", "no_target", "spell_unknown",
    "item_absent", "slot_changed", "count_changed", "locked", "player_locked", "identity_unreadable",
    "left_out",
    "price_changed", "proof_stale", "template_absent", "action_forbidden", "action_blocked" }

BBB.DESTROY_PRESS_OUTCOMES = { "confirmed", "failed", "unknown" }

-- The file's private functions and its session state, never saved.
local P = {}

P.REFUSAL_SET = {}
for _, word in ipairs(BBB.DESTROY_PRESS_REFUSALS) do P.REFUSAL_SET[word] = true end

-- The spells a press may name and the least stack each takes: the Destroy page's own table
-- (DestroyLocal.lua, loaded first), so the press and the page never name two sets.
P.METHOD_SPELLS = {}
for _, entry in ipairs(type(BBB.DestroyLocal) == "table" and BBB.DestroyLocal.METHODS or {}) do
    P.METHOD_SPELLS[entry.spellId] = entry.minStack
end

-- Heard on the private listener. The cast's own events, matched to the flight by the cast's
-- GUID; the windows through which a stack can leave by other hands; and what disarms.
P.CAST_EVENTS = { "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_FAILED_QUIET" }
P.CAST_STOPS = { UNIT_SPELLCAST_INTERRUPTED = true, UNIT_SPELLCAST_FAILED = true,
    UNIT_SPELLCAST_FAILED_QUIET = true }
P.COUNTER_EVENTS = { MERCHANT_SHOW = true, BANKFRAME_OPENED = true, MAIL_SHOW = true,
    TRADE_SHOW = true, GUILDBANKFRAME_OPENED = true }
P.OTHER_EVENTS = { "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_DISABLED",
    "ADDON_ACTION_FORBIDDEN", "ADDON_ACTION_BLOCKED" }
P.REFUSAL_EVENTS = { ADDON_ACTION_FORBIDDEN = "action_forbidden",
    ADDON_ACTION_BLOCKED = "action_blocked" }

P.press = nil
P.face = nil
P.onAnswer = nil
P.listener = nil
P.target = nil
P.armed = nil
P.said = nil
P.flight = nil
P.hold = nil
P.latched = nil
P.drawn = nil

-- ── Small helpers ───────────────────────────────────────────────────────────

function P.callable(value) return type(value) == "function" end

function P.whole(value)
    return type(value) == "number" and value == value and value == math.floor(value)
end

function P.frameNow()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if type(now) == "number" and now == now then return now end
    return nil
end

function P.dwell()
    local UI = BBB.UI
    local seconds = type(UI) == "table" and tonumber(UI.CONFIRM_SETTLE_SECONDS) or nil
    return seconds or 0.4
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

function P.paused()
    if not P.callable(BBB.HelperActionFamilyDisabled) then return false end
    local ok, off = pcall(BBB.HelperActionFamilyDisabled, BBB, "destroy")
    return not ok or off == true
end

function P.switchesOn()
    return BBB.DESTROY_PRESS_ENABLED == true and BBB.DESTROY_LOCAL_ENABLED == true
        and BBB.ACTION_ADAPTERS_ENABLED == true and BBB.LOGISTICS_ENABLED ~= false
end

-- A stop the player can see: the press then stands the dwell again before a click counts.
function P.note(word, diff)
    if not P.REFUSAL_SET[word] then word = "identity_unreadable" end
    P.said = { word = word, diff = diff }
    P.drawn = { class = "stopped", since = P.frameNow() }
end

-- The drawn state's class: a row coming under the press and the press ready are one
-- standing; every other state is its own.
function P.classOf(state)
    if state == "ready" or state == "dwell" then return "armable" end
    return state
end

-- Whether the press has been drawn in `class` for the dwell.
function P.stood(class, now)
    local drawn = P.drawn
    return drawn ~= nil and drawn.class == class and now ~= nil and drawn.since ~= nil
        and now - drawn.since >= P.dwell()
end

function P.answer()
    if P.callable(P.onAnswer) then pcall(P.onAnswer) end
end

function P.disarm(token)
    if token ~= nil and P.callable(BBB.DisarmWorkflowAction) then
        pcall(BBB.DisarmWorkflowAction, BBB, token)
    end
end

-- One attribute read back: ok, value. A read that raises cannot vouch for a clear.
function P.attr(press, name)
    local ok, value = pcall(press.GetAttribute, press, name)
    if not ok then return false, nil end
    return true, value
end

function P.clear(press, name)
    local ok, value = P.attr(press, name)
    return ok and value == nil
end

-- A clear that did not land leaves the press unable to prove itself inert, so it stands
-- down for the session and is taken out of the mouse's reach.
function P.spoil(press)
    P.latched = P.latched or "template_absent"
    P.armed = nil
    pcall(press.EnableMouse, press, false)
    pcall(press.Hide, press)
    return false
end

-- ── The attributes ──────────────────────────────────────────────────────────
-- Every write after the build is here, each a literal name. Clearing runs type, spell,
-- slot, bag, and the bag goes only once the slot reads clear; arming runs bag, slot, spell,
-- type, each read back. A `target-slot` with no `target-bag` names a worn slot to the
-- template's item-target step, so no instant holds one without the other.
local function setShape(press, shape, target)
    pcall(press.SetAttribute, press, "type", nil)
    pcall(press.SetAttribute, press, "spell", nil)
    pcall(press.SetAttribute, press, "target-slot", nil)
    if not P.clear(press, "target-slot") then return P.spoil(press) end
    pcall(press.SetAttribute, press, "target-bag", nil)
    if not (P.clear(press, "type") and P.clear(press, "spell")
        and P.clear(press, "target-bag")) then
        return P.spoil(press)
    end
    if shape == "cast" then
        if BBB.Containers.playerHeld(target.bag, target.slot) then return false, "player_locked" end
        local ok, value
        pcall(press.SetAttribute, press, "target-bag", target.bag)
        ok, value = P.attr(press, "target-bag")
        if not ok or value ~= target.bag then return setShape(press, "inert") and false end
        pcall(press.SetAttribute, press, "target-slot", target.slot)
        ok, value = P.attr(press, "target-slot")
        if not ok or value ~= target.slot then return setShape(press, "inert") and false end
        pcall(press.SetAttribute, press, "spell", target.spellId)
        ok, value = P.attr(press, "spell")
        if not ok or value ~= target.spellId then return setShape(press, "inert") and false end
        pcall(press.SetAttribute, press, "type", "spell")
        ok, value = P.attr(press, "type")
        if not ok or value ~= "spell" then return setShape(press, "inert") and false end
    elseif shape == "stop" then
        pcall(press.SetAttribute, press, "type", "stop")
        local ok, value = P.attr(press, "type")
        if not ok or value ~= "stop" then return setShape(press, "inert") and false end
    end
    return true
end

function P.inert()
    if P.press ~= nil then setShape(P.press, "inert") end
end

-- ── The checks ──────────────────────────────────────────────────────────────

-- Everything that stops a press before the cursor or the stack is read: the word or nil.
function P.gate()
    if not P.switchesOn() then return "disabled" end
    if P.paused() then return "paused" end
    if P.latched then return "latched" end
    if ActionKit.inCombat("closed") then return "in_combat" end
    if P.flight ~= nil then return "in_flight" end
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
        if not P.REFUSAL_SET[said] then said = "identity_unreadable" end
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

-- ── The click ───────────────────────────────────────────────────────────────
-- The one place an attribute takes a shape other than inert, inside the player's click.
-- Arming is its last act.
local function preClick(press)
    P.armed = nil
    -- A click inside the dwell says nothing, so a stop the player saw still stands.
    local prior = P.said
    P.said = nil
    if not setShape(press, "inert") then return P.note("template_absent") end
    local word = P.gate()
    if word ~= nil then return P.note(word) end
    local now = P.frameNow()
    local cursor = P.cursor()
    if cursor == "unreadable" then return P.note("cursor_unreadable") end
    if cursor == "busy" then return P.note("cursor_busy") end
    if cursor == "spell" then
        if P.drawn == nil or P.drawn.class ~= "cursor" then return P.note("cursor_busy") end
        if not P.stood("cursor", now) then
            P.said = prior
            return
        end
        P.armed = { shape = "stop" }
        if not setShape(press, "stop") then
            P.armed = nil
            return P.note("template_absent")
        end
        return
    end
    local target = P.target
    if target == nil then return P.note("no_target") end
    -- What the press acts on stood for the dwell: the row under it, and the press drawn ready.
    local shown = BBB.PlainValue(target.shownAt)
    if now == nil or type(shown) ~= "number" or now - shown < P.dwell()
        or not P.stood("armable", now) then
        P.said = prior
        return
    end
    local fresh, refusal, diff = P.check(target)
    if fresh == nil then return P.note(refusal, diff) end
    local token = ActionKit.armCall(BBB, nil, nil)
    P.armed = { shape = "cast", target = fresh, at = now, token = token }
    local shaped, stop = setShape(press, "cast", fresh)
    if not shaped then
        P.armed = nil
        P.disarm(token)
        return P.note(stop or "template_absent")
    end
end

local function onPreClick(press)
    if not pcall(preClick, press) then
        P.armed = nil
        setShape(press, "inert")
        P.note("identity_unreadable")
    end
end

function P.openFlight(armed)
    local target = armed.target
    P.flight = { guid = target.guid, bag = target.bag, slot = target.slot, key = target.key,
        link = target.link, itemId = target.itemId, count = target.count,
        spellId = target.spellId, minStack = target.minStack, castGuid = armed.castGuid,
        stopped = armed.stopped, refused = armed.refused, token = armed.token,
        at = ActionKit.serverNow(BBB), atFrame = armed.at, reported = false,
        counterOpened = false, aborted = false }
end

local function postClick(press)
    local armed = P.armed
    P.armed = nil
    setShape(press, "inert")
    if armed == nil or armed.shape == "stop" then return P.answer() end
    local now = P.frameNow()
    if now == nil or now ~= armed.at then
        -- The template's own OnClick ran: no later press acts until the stack's fate is read.
        P.disarm(armed.token)
        local target = armed.target
        P.hold = { guid = target.guid, bag = target.bag, slot = target.slot,
            count = target.count, minStack = target.minStack, heard = false }
        P.note("proof_stale")
        return P.answer()
    end
    local refused = ActionKit.refusalVerdict(BBB, armed.token) or armed.refused
    if refused ~= nil then
        P.disarm(armed.token)
        P.latched = refused
        P.note(refused)
        return P.answer()
    end
    if P.flag("SpellIsTargeting") == "yes" then
        -- The client took the cast and refused the target: the spell waits on the cursor.
        P.disarm(armed.token)
        if P.callable(BBB.DestroyLocalNoteRefused) then
            pcall(BBB.DestroyLocalNoteRefused, BBB, armed.target.guid)
        end
        return P.answer()
    end
    P.openFlight(armed)
    return P.answer()
end

-- A PostClick that raised cannot say whether the click cast: the press stands down.
local function onPostClick(press)
    if not pcall(postClick, press) then
        P.armed = nil
        setShape(press, "inert")
        P.latched = P.latched or "template_absent"
        P.answer()
    end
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
    if now == nil or now.guid ~= record.guid then return "changed" end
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
    local frame = P.frameNow()
    return frame ~= nil and flight.atFrame ~= nil and frame - flight.atFrame >= ceiling
end

function P.observe(flight)
    if flight.aborted or flight.counterOpened then return "unknown" end
    local fate = P.fate(flight)
    if fate == "gone" or fate == "consumed" then return "confirmed" end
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
        return P.answer()
    end
    local word = P.REFUSAL_EVENTS[event]
    if word ~= nil then
        if BBB.PlainValue((...)) ~= ADDON_NAME then return end
        if P.armed ~= nil and P.armed.shape == "cast" then P.armed.refused = word end
        if P.flight ~= nil then
            P.flight.refused = word
            P.latched = word
            P.answer()
        end
        return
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
    P.inert()
    if P.flight ~= nil or P.hold ~= nil then P.answer() end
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
    for _, event in ipairs(P.OTHER_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
end

-- ── Building it ─────────────────────────────────────────────────────────────

-- The face draws the press and takes no click; the press over it takes them and forwards
-- the face's hover and pressed look.
function P.forward(press, face)
    for _, script in ipairs({ "OnEnter", "OnLeave", "OnMouseDown", "OnMouseUp" }) do
        pcall(press.SetScript, press, script, function(_, ...)
            local ok, fn = pcall(face.GetScript, face, script)
            if ok and P.callable(fn) then pcall(fn, face, ...) end
        end)
    end
    pcall(press.SetScript, press, "OnHide", P.inert)
end

-- The one button of the game's action template: no global name, so no macro's /click and
-- no binding reaches it, registered for the left button's release with `useOnKeyDown`
-- false, the stroke the template then acts on.
local function buildPress(face)
    local create = rawget(_G, "CreateFrame")
    if not P.callable(create) then return nil, "template_absent" end
    local ok, press = pcall(create, "Button", nil, face, "InsecureActionButtonTemplate")
    if not ok or type(press) ~= "table" then return nil, "template_absent" end
    pcall(press.SetAllPoints, press, face)
    pcall(press.RegisterForClicks, press, "LeftButtonUp")
    pcall(press.SetAttribute, press, "useOnKeyDown", false)
    local read, keyDown = P.attr(press, "useOnKeyDown")
    if not read or keyDown ~= false then
        pcall(press.Hide, press)
        return nil, "template_absent"
    end
    pcall(press.SetScript, press, "PreClick", onPreClick)
    pcall(press.SetScript, press, "PostClick", onPostClick)
    P.forward(press, face)
    return press
end

-- Built where the switches are on and a face is known; hidden and inert where they are not.
function P.sync()
    if not P.switchesOn() or P.paused() then
        if P.press ~= nil then
            P.inert()
            pcall(P.press.Hide, P.press)
        end
        return P.press ~= nil
    end
    if P.press == nil then
        if P.face == nil then return false end
        local press = buildPress(P.face)
        if press == nil then return false end
        P.press = press
        pcall(P.face.EnableMouse, P.face, false)
        P.listen()
    end
    -- A latched press is drawn as the by-hand line: no press over it.
    if P.latched then
        pcall(P.press.Hide, P.press)
    else
        pcall(P.press.Show, P.press)
    end
    return true
end

-- ── The public half ─────────────────────────────────────────────────────────

--- The press over `face` (a kit button that draws it), built once where the switches are
--- on and the client has the template: the press, or nil and `disabled` or
--- `template_absent`. `onAnswer`, optional, is called after every click and on the
--- flight's events, for the page to repaint. Called again it re-reads the switches, so a
--- press switched on mid-session is built then.
function BBB:DestroyPressBuild(face, onAnswer)
    if type(face) == "table" then P.face = face end
    if P.callable(onAnswer) then P.onAnswer = onAnswer end
    P.sync()
    if not P.switchesOn() then return nil, "disabled" end
    if P.paused() then return nil, "paused" end
    if P.press == nil then return nil, "template_absent" end
    return P.press
end

--- The stack the press acts on (a row of DestroyLocalRows) or nil. Never arms: a different
--- stack disarms.
function BBB:DestroyPressSetTarget(target)
    if type(target) ~= "table" then target = nil end
    local was = P.target
    if was == nil or target == nil or was.guid ~= target.guid or was.bag ~= target.bag
        or was.slot ~= target.slot or was.spellId ~= target.spellId then
        P.inert()
    end
    P.target = target
    P.sync()
end

--- Whether a click could act now, the stack aside: true, or false and the gate's word.
function BBB:DestroyPressReady()
    P.sync()
    if P.press == nil and P.switchesOn() then return false, "template_absent" end
    local word = P.gate()
    if word ~= nil then return false, word end
    return true
end

--- How the press is drawn: ready, dwell, combat, pending, held, cursor, off, latched or none;
--- then whether that state has stood the dwell since it was first drawn.
function BBB:DestroyPressState()
    P.sync()
    local now = P.frameNow()
    local state
    if P.press == nil or not P.switchesOn() or P.paused() then
        state = "off"
    elseif P.latched then
        state = "latched"
    elseif ActionKit.inCombat("closed") then
        state = "combat"
    elseif P.flight ~= nil then
        state = "pending"
    elseif P.holdStanding() then
        state = "held"
    elseif P.cursor() == "spell" then
        state = "cursor"
    elseif P.target == nil then
        state = "none"
    else
        local shown = BBB.PlainValue(P.target.shownAt)
        if now == nil or type(shown) ~= "number" or now - shown < P.dwell() then
            state = "dwell"
        else
            state = "ready"
        end
    end
    local class = P.classOf(state)
    local drawn = P.drawn
    if drawn == nil or drawn.class ~= class then P.drawn = { class = class, since = now } end
    -- A flip to ready stands the dwell before the press is drawn ready.
    if state == "ready" and not P.stood("armable", now) then state = "dwell" end
    return state, P.stood(class, now)
end

--- What the last click answered: `{ word, diff }`, or nil (no click, or one that acted).
--- The same table until the next click that counts, which answers a new one, so a page can
--- tell a stop it let go from the next; a click inside the dwell leaves it standing.
--- `diff` is `{ field, was, now, reason }`.
function BBB:DestroyPressSaid()
    return P.said
end

--- The flight's outcome once, a `BBB.DESTROY_PRESS_OUTCOMES` word, or nil while it settles
--- or with none in flight. Asked by the page's repaint, never by a timer. An unknown outcome
--- holds every later press until the stack's fate is read.
function BBB:DestroyPressSettle()
    local flight = P.flight
    if flight == nil then return nil end
    local outcome = P.observe(flight)
    if outcome == nil then return nil end
    P.flight = nil
    local refused = ActionKit.refusalVerdict(BBB, flight.token) or flight.refused
    if refused ~= nil then P.latched = refused end
    P.disarm(flight.token)
    if outcome == "unknown" then
        P.hold = { guid = flight.guid, bag = flight.bag, slot = flight.slot,
            count = flight.count, minStack = flight.minStack, heard = false }
    end
    return outcome
end

-- The cast count this file declares, held at one by the logistics source guard.
P.CASTS = DESTROY_PRESS_CASTS
