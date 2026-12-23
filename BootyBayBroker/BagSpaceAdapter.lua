-- BagSpaceAdapter.lua — the bag space press's write half. Retail and WoW Forever only:
-- `_Mainline.toc` alone lists it. One player click deletes the one stack picked on the list,
-- or combines two partial stacks of one item, after the click re-reads the stack; the bags
-- then say what happened, and once they show the slot free the one drop the click was for is
-- taken from the loot window. Outside the action registry, and paused with the website's
-- pause of the destroy family.
--
-- A delete cannot be undone where the client keeps no restoration, so every check here
-- fails closed, the cursor is never left holding a stack this file picked up, and
-- nothing reaches `commit` but the bound click. The file holds no figure: a stack's state
-- comes only from BagSpace.lua's figure-free reads.

local _, BBB = ...

local ActionKit = BBB.ActionKit

-- ── Switches and tunables ───────────────────────────────────────────────────
-- In the stored idiom, so AppData.lua, which loads last, can turn any of them off: the delete,
-- the combine, and the taking of the drop a press made room for.
if BBB.BAG_SPACE_DELETE_ENABLED == nil then BBB.BAG_SPACE_DELETE_ENABLED = true end
if BBB.BAG_SPACE_COMBINE_ENABLED == nil then BBB.BAG_SPACE_COMBINE_ENABLED = true end
if BBB.BAG_SPACE_TAKE_ENABLED == nil then BBB.BAG_SPACE_TAKE_ENABLED = true end

-- How long a flight waits for the client before its outcome is unknown.
BBB.BAG_SPACE_SETTLE_SECONDS = BBB.BAG_SPACE_SETTLE_SECONDS or 10

-- One stack per press: nothing here loops.
local BAG_SPACE_STACKS_PER_PRESS = 1

-- ── Closed vocabularies ─────────────────────────────────────────────────────

BBB.BAG_SPACE_REFUSALS = {
    "disabled", "paused", "latched", "in_combat", "in_flight", "outcome_unknown",
    "merchant_open", "cursor_busy", "cursor_unreadable", "slot_changed", "count_changed",
    "left_out", "locked", "player_locked", "identity_unreadable", "proof_stale",
    "cursor_mismatch",
    "action_forbidden", "action_blocked", "call_refused_unattributed", "combine_changed",
}

BBB.BAG_SPACE_OUTCOMES = { "confirmed", "failed", "unknown" }

-- The file's private functions and its session state, in one table.
local A = {}

A.REFUSAL_SET = {}
for _, word in ipairs(BBB.BAG_SPACE_REFUSALS) do A.REFUSAL_SET[word] = true end

-- A refusal to the confirm kit's closed difference reasons; the rest are
-- `revalidation_raised`.
A.diffFor = ActionKit.diffFor({
    slot_changed = "item_changed",
    count_changed = "qty_changed",
    combine_changed = "qty_changed",
    left_out = "identity_unprovable",
    identity_unreadable = "identity_unprovable",
})

-- Heard only while a flight stands. A counter window can move the stack by other means,
-- so a flight it opened during proves nothing.
A.FLIGHT_EVENTS = { "BAG_UPDATE_DELAYED", "ITEM_LOCK_CHANGED", "BANKFRAME_OPENED",
    "MAIL_SHOW", "TRADE_SHOW", "GUILDBANKFRAME_OPENED", "PLAYER_ENTERING_WORLD", "LOOT_CLOSED" }
A.SETTLE_EVENTS = { BAG_UPDATE_DELAYED = true, ITEM_LOCK_CHANGED = true }
A.COUNTER_EVENTS = { MERCHANT_SHOW = true, BANKFRAME_OPENED = true, MAIL_SHOW = true,
    TRADE_SHOW = true, GUILDBANKFRAME_OPENED = true }

-- Per session and never saved.
A.flight = nil
A.hold = nil
A.latched = false
A.takeRefused = false
A.merchantHeard = false
A.listening = false

-- ── Small helpers ───────────────────────────────────────────────────────────

function A.callable(value) return type(value) == "function" end

function A.guarded(fn, ...)
    if not A.callable(fn) then return false end
    return (pcall(fn, ...))
end

function A.frameNow()
    local now = BBB.ClientCall(rawget(_G, "GetTime"))
    if type(now) == "number" and now == now then return now end
    return nil
end

-- Truth tests made inside a pcall: a value the client marks secret raises on test.
function A.set(fn) if fn() then return true end return false end
function A.present(fn) return fn() ~= nil end
function A.shown(frame) if frame:IsShown() then return true end return false end

function A.refuse(reason, fields, prepared)
    if not A.REFUSAL_SET[reason] then reason = "call_refused_unattributed" end
    local answer = ActionKit.commitRefusal(prepared, reason, A.diffFor(reason, fields),
        "stacks", A.latched)
    answer.kind = type(prepared) == "table" and prepared.kind or nil
    return answer
end

-- An attributed refusal of our own call: the press stands down until /reload.
function A.latch(reason, prepared)
    A.latched = true
    return A.refuse(reason, nil, prepared)
end

function A.disarm(self, token)
    if token ~= nil and A.callable(self.DisarmWorkflowAction) then
        pcall(self.DisarmWorkflowAction, self, token)
    end
end

-- ── What the client says ────────────────────────────────────────────────────

-- The website's pause of the destroy family; a pause that cannot be read stands.
function A.paused(self)
    if not A.callable(self.HelperActionFamilyDisabled) then return false end
    local ok, off = pcall(self.HelperActionFamilyDisabled, self, "destroy")
    return not ok or off == true
end

function A.merchantOpen()
    if A.merchantHeard then return true end
    local frame = rawget(_G, "MerchantFrame")
    if frame == nil then return false end
    if type(frame) ~= "table" or not A.callable(frame.IsShown) then return true end
    local ok, shown = pcall(A.shown, frame)
    return not ok or shown
end

-- The cursor reads are Containers.lua's, shared with the item lock's put-back.
A.cursorVerdict = BBB.Containers.cursorVerdict
A.cursorReadable = BBB.Containers.cursorReadable
A.holdsExactly = BBB.Containers.holdsExactly

-- Whether the cursor holds exactly `source`, the stack our pickup named.
function A.cursorHolds(source)
    local ok, yes = pcall(A.holdsExactly, source)
    return ok and yes == true
end

-- Whether the cursor holds anything, an unreadable cursor counting as held.
A.cursorHeld = BBB.Containers.cursorHeld

function A.guidRead(fn, guid)
    local answer = fn(guid)
    if answer == true then return "yes" end
    if answer == false then return "no" end
    return nil
end

-- Whether the stack with `guid` is still carried: true, false, or nil unreadable.
function A.inInventory(guid)
    local item = _G.C_Item
    local fn = type(item) == "table" and item.IsItemGUIDInInventory or nil
    if not A.callable(fn) or type(guid) ~= "string" then return nil end
    local ok, answer = pcall(A.guidRead, fn, guid)
    if not ok or answer == nil then return nil end
    return answer == "yes"
end

function A.guidTracked()
    local item = _G.C_Item
    return type(item) == "table" and A.callable(item.IsItemGUIDInInventory)
end

-- One stack read afresh (BagSpace.lua): the record or nil, and whether it was unreadable.
function A.identity(bag, slot)
    if not A.callable(BBB.BagSpaceStackIdentity) then return nil, true end
    local ok, record = pcall(BBB.BagSpaceStackIdentity, BBB, bag, slot)
    if not ok or (record ~= nil and type(record) ~= "table") then return nil, true end
    return record, false
end

function A.combineFacts(p)
    if not A.callable(BBB.BagSpaceCombineFacts) then return nil end
    local ok, facts = pcall(BBB.BagSpaceCombineFacts, BBB, p.from.bag, p.from.slot,
        p.to.bag, p.to.slot)
    if not ok or type(facts) ~= "table" then return nil end
    return facts
end

-- ── The checks prepare and commit share ─────────────────────────────────────

-- Everything that stops a press before any stack is read: nil, or the refusal.
function A.gate(self, kind)
    local own = BBB.BAG_SPACE_COMBINE_ENABLED
    if kind == "delete" then own = BBB.BAG_SPACE_DELETE_ENABLED end
    if (kind ~= "delete" and kind ~= "combine") or own ~= true
        or BBB.ACTION_ADAPTERS_ENABLED ~= true then
        return "disabled"
    end
    if kind == "delete" and A.paused(self) then return "paused" end
    if A.latched then return "latched" end
    if ActionKit.inCombat("closed") then return "in_combat" end
    if A.flight ~= nil then return "in_flight" end
    if A.holdStanding() then return "outcome_unknown" end
    if A.merchantOpen() then return "merchant_open" end
    return nil
end

function A.cursorGate()
    local word = A.cursorVerdict()
    if word ~= nil then return word end
    if not A.cursorReadable() then return "cursor_unreadable" end
    return nil
end

function A.whole(value)
    return type(value) == "number" and value == value and value == math.floor(value)
end

-- Whether the player holds either stack a press would pick up or fill.
function A.held(first, second)
    for _, at in ipairs({ first or false, second or false }) do
        if type(at) == "table" and BBB.Containers.playerHeld(at.bag, at.slot) then return true end
    end
    return false
end

-- The stack the press acts on, read again. Answers nil and the fresh record, or the
-- refusal and the fields that moved.
function A.checkDelete(source)
    if type(source) ~= "table" or not A.whole(source.bag) or not A.whole(source.slot) then
        return "slot_changed"
    end
    if source.guid == nil or not A.guidTracked() then return "identity_unreadable" end
    local now, unreadable = A.identity(source.bag, source.slot)
    if unreadable then return "identity_unreadable" end
    local moved = { ActionKit.field("item", source.link, now and now.link or nil, "text") }
    if now == nil or now.link ~= source.link then return "slot_changed", moved end
    if now.guid == nil then return "identity_unreadable" end
    if now.guid ~= source.guid then return "slot_changed", moved end
    if now.count ~= source.count then
        return "count_changed", { ActionKit.field("qty", source.count, now.count, "count") }
    end
    if now.locked then return "locked" end
    if now.candidate ~= true then return "left_out" end
    return nil, nil, now
end

function A.position(held)
    if type(held) ~= "table" or not A.whole(held.bag) or not A.whole(held.slot) then
        return nil
    end
    return { bag = held.bag, slot = held.slot, link = held.link, guid = held.guid,
        count = held.count }
end

function A.checkCombine(p)
    local from, to = p.from, p.to
    if from == nil or to == nil or p.itemId == nil or from.link == nil
        or from.link ~= to.link or (from.bag == to.bag and from.slot == to.slot) then
        return "combine_changed"
    end
    if from.guid == nil or to.guid == nil then return "identity_unreadable" end
    local facts = A.combineFacts(p)
    if facts == nil then return "identity_unreadable" end
    if (facts.fromLink ~= nil and facts.fromGuid == nil)
        or (facts.toLink ~= nil and facts.toGuid == nil) then
        return "identity_unreadable"
    end
    if facts.apart then return "combine_changed" end
    local sum = (tonumber(facts.fromCount) or 0) + (tonumber(facts.toCount) or 0)
    local was = (tonumber(from.count) or 0) + (tonumber(to.count) or 0)
    local fields = { ActionKit.field("qty", was, sum, "count") }
    if facts.fromLink ~= from.link or facts.toLink ~= to.link
        or facts.fromGuid ~= from.guid or facts.toGuid ~= to.guid
        or facts.fromLocked or facts.toLocked
        or facts.fromCount ~= from.count or facts.toCount ~= to.count
        or type(facts.maxStack) ~= "number" or sum > facts.maxStack then
        return "combine_changed", fields
    end
    return nil
end

-- ── The flight and the hold ─────────────────────────────────────────────────

function A.listen(on)
    local frame = A.frame
    if frame == nil or A.listening == on then return end
    for _, event in ipairs(A.FLIGHT_EVENTS) do
        if on then
            pcall(frame.RegisterEvent, frame, event)
        else
            pcall(frame.UnregisterEvent, frame, event)
        end
    end
    A.listening = on
end

function A.openFlight(self, prepared, detail)
    A.flight = { kind = prepared.kind, prepared = prepared, at = ActionKit.serverNow(self),
        reported = false, counterOpened = false, aborted = false, detail = detail,
        take = prepared.take, pressedAt = A.frameNow() }
    A.listen(true)
end

-- A settle event counts once the slots the press addressed read unlocked: one heard
-- while a stack is still locked would settle an unanswered press as failed.
function A.unlocked(flight)
    if flight.kind == "delete" then
        local source = flight.prepared.source
        local now, unreadable = A.identity(source.bag, source.slot)
        return unreadable or now == nil or now.locked ~= true
    end
    local facts = A.combineFacts(flight.prepared)
    return facts == nil or (facts.fromLocked ~= true and facts.toLocked ~= true)
end

function A.onEvent(_, event)
    if event == "MERCHANT_SHOW" then
        A.merchantHeard = true
    elseif event == "MERCHANT_CLOSED" then
        A.merchantHeard = false
    end
    if event == "BAG_UPDATE_DELAYED" and A.hold ~= nil then A.hold.heard = true end
    local flight = A.flight
    if flight == nil then return end
    if A.COUNTER_EVENTS[event] then
        flight.counterOpened = true
    elseif event == "PLAYER_ENTERING_WORLD" then
        flight.aborted = true
    elseif event == "LOOT_CLOSED" then
        flight.take = nil
    elseif A.SETTLE_EVENTS[event] and A.unlocked(flight) then
        flight.reported = true
    end
end

function A.deleteOutcome(source)
    local carried = A.inInventory(source.guid)
    if carried == false then return "confirmed" end
    if carried == true then
        local now, unreadable = A.identity(source.bag, source.slot)
        if not unreadable and now ~= nil and now.locked ~= true and now.guid == source.guid
            and now.count == source.count then
            return "failed"
        end
    end
    return "unknown"
end

function A.combineOutcome(p)
    local facts = A.combineFacts(p)
    if facts == nil or facts.fromLocked or facts.toLocked then return "unknown" end
    if facts.fromLink == nil and facts.toLink == p.to.link
        and facts.toCount == (tonumber(p.from.count) or 0) + (tonumber(p.to.count) or 0) then
        return "confirmed"
    end
    if facts.fromGuid == p.from.guid and facts.fromCount == p.from.count
        and facts.toGuid == p.to.guid and facts.toCount == p.to.count then
        return "failed"
    end
    return "unknown"
end

-- The flight's outcome, or nil while it settles.
function A.observe(self, flight)
    local detail = { kind = flight.kind, cursorCleared = flight.detail.cursorCleared,
        raised = flight.detail.raised }
    if flight.aborted or flight.counterOpened then return "unknown", detail end
    if not ActionKit.settleDone(self, flight, BBB.BAG_SPACE_SETTLE_SECONDS) then
        return nil, detail
    end
    if not flight.reported then return "unknown", detail end
    if flight.kind == "delete" then return A.deleteOutcome(flight.prepared.source), detail end
    return A.combineOutcome(flight.prepared), detail
end

-- The drop the click was for, asked of the game once, after the bags showed the slot free: the
-- loot slot frozen at the click, in the loot window still open since, and only while it holds
-- that very item. Answers whether it was asked for; the game's own bind question still stands
-- between the player and an item that binds. After a refusal of our own call no drop is asked for
-- until /reload; the presses go on, and the player takes what they made room for.
function A.takeDrop(self, flight)
    local take, now = flight.take, A.frameNow()
    flight.take = nil
    if take == nil or BBB.BAG_SPACE_TAKE_ENABLED ~= true or A.takeRefused
        or now == nil or flight.pressedAt == nil
        or now - flight.pressedAt > (tonumber(BBB.BAG_SPACE_SETTLE_SECONDS) or 10) then
        return false
    end
    local call = "LootSlot"
    local linkOf, loot = rawget(_G, "GetLootSlotLink"), rawget(_G, call)
    if not A.callable(linkOf) or not A.callable(loot) then return false end
    local ok, link = pcall(linkOf, take.slot)
    if not ok or BBB.PlainValue(link) ~= take.link then return false end
    local token = ActionKit.armCall(self, nil, call)
    local asked = A.guarded(loot, take.slot)
    A.takeRefused = ActionKit.refusalVerdict(self, token) ~= nil
    A.disarm(self, token)
    return asked and not A.takeRefused
end

function A.liftHold()
    A.hold = nil
    if A.flight == nil then A.listen(false) end
    return false
end

-- Whether a delete whose outcome was unknown still holds every later press: until its
-- stack is read gone from the bags, or still carried once the bags have settled (back
-- in its slot as it was, or anywhere with an empty cursor after a bag update and the
-- settle time). An unreadable answer keeps the hold.
function A.holdStanding()
    local hold = A.hold
    if hold == nil then return false end
    local carried = A.inInventory(hold.guid)
    if carried == false then return A.liftHold() end
    if carried == true then
        local now, unreadable = A.identity(hold.bag, hold.slot)
        if not unreadable and now ~= nil and now.locked ~= true and now.guid == hold.guid
            and now.count == hold.count then
            return A.liftHold()
        end
        local at = A.frameNow()
        if hold.heard and at ~= nil and hold.at ~= nil
            and at - hold.at >= (tonumber(BBB.BAG_SPACE_SETTLE_SECONDS) or 10)
            and not A.cursorHeld() then
            return A.liftHold()
        end
    end
    return true
end

-- ── commit: the one place a container or cursor write is reachable ──────────

-- Every write for both kinds, resolved here and named nowhere else. One token per
-- protected call, so a refusal is attributed to the call it names.
local function commit(self, context)
    local prepared = type(context) == "table" and context.prepared or nil
    if type(prepared) ~= "table" then return A.refuse("slot_changed") end
    local now = A.frameNow()
    if now == nil or context.at ~= now then return A.refuse("proof_stale", nil, prepared) end
    local kind = prepared.kind
    local word = A.gate(self, kind) or A.cursorGate()
    if word ~= nil then return A.refuse(word, nil, prepared) end
    local first = kind == "delete" and prepared.source or prepared.from
    for _, at in ipairs({ first or false, kind ~= "delete" and prepared.to or false }) do
        if type(at) == "table" and BBB.Containers.playerHeld(at.bag, at.slot) then
            return A.refuse("player_locked", nil, prepared)
        end
    end
    local fields
    if kind == "delete" then
        word, fields = A.checkDelete(prepared.source)
    else
        word, fields = A.checkCombine(prepared)
    end
    if word ~= nil then return A.refuse(word, fields, prepared) end

    local ns = _G.C_Container
    local pickup, pickupCall
    if type(ns) == "table" and A.callable(ns.PickupContainerItem) then
        pickup, pickupCall = ns.PickupContainerItem, "C_Container.PickupContainerItem"
    elseif A.callable(_G.PickupContainerItem) then
        pickup, pickupCall = _G.PickupContainerItem, "PickupContainerItem"
    end
    local delete, clear = _G.DeleteCursorItem, _G.ClearCursor
    if not A.callable(pickup) or not A.callable(clear)
        or (kind == "delete" and not A.callable(delete)) then
        return A.refuse("disabled", nil, prepared)
    end

    local token = ActionKit.armCall(self, nil, pickupCall)
    local picked = A.guarded(pickup, first.bag, first.slot)
    local refused = ActionKit.refusalVerdict(self, token)
    A.disarm(self, token)
    -- The cursor was empty before the pickup, so whatever it holds now is our stack.
    if refused then
        A.guarded(clear)
        return A.latch(refused, prepared)
    end
    if not picked then
        A.guarded(clear)
        return A.refuse("call_refused_unattributed", nil, prepared)
    end
    if not A.cursorHolds(first) then
        A.guarded(clear)
        return A.refuse("cursor_mismatch", nil, prepared)
    end

    local called
    if kind == "delete" then
        token = ActionKit.armCall(self, nil, "DeleteCursorItem")
        called = A.guarded(delete)
    else
        token = ActionKit.armCall(self, nil, pickupCall)
        called = A.guarded(pickup, prepared.to.bag, prepared.to.slot)
    end
    refused = ActionKit.refusalVerdict(self, token)
    A.disarm(self, token)
    local cleared = false
    if A.cursorHeld() then
        A.guarded(clear)
        cleared = true
    end
    if refused then return A.latch(refused, prepared) end
    -- Past the second call nothing proves the stack is untouched, so the bags decide.
    A.openFlight(self, prepared, { cursorCleared = cleared, raised = not called })
    return { ok = true, kind = kind, stacks = BAG_SPACE_STACKS_PER_PRESS, flight = true,
        cursorCleared = cleared, raised = not called }
end

-- ── The public half ─────────────────────────────────────────────────────────

--- Whether a press of `kind` ("delete" or "combine") could be made now, before any stack
--- is read: true, or false and the refusal (disabled, paused, latched, in_combat,
--- in_flight, outcome_unknown, merchant_open).
function BBB:BagSpaceReady(kind)
    local word = A.gate(self, kind)
    if word ~= nil then return false, word end
    return true
end

--- Whether a refusal of our own call stood the press down for this session.
function BBB:BagSpaceLatched()
    return A.latched
end

--- Re-read what `frozen` (BagSpace.lua's freeze or freezeCombine) names and answer the
--- prepared record, or nil, the refusal and the confirm kit's difference. Reads only.
--- A delete's record is `{ kind = "delete", source = { bag, slot, link, guid, itemId,
--- count } }`; a combine's `{ kind = "combine", itemId, from, to }`, each position
--- `{ bag, slot, link, guid, count, itemId }`. `take`, optional: `{ slot, link }`, the drop in
--- the open loot window the click makes room for, carried on the record and taken once the
--- press is confirmed (BBB:BagSpaceSettleOutcome).
function BBB:BagSpacePrepare(frozen, take)
    if type(frozen) ~= "table" or (frozen.kind ~= "delete" and frozen.kind ~= "combine") then
        return nil, "slot_changed", A.diffFor("slot_changed")
    end
    local word = A.gate(self, frozen.kind) or A.cursorGate()
    if word ~= nil then return nil, word, A.diffFor(word) end
    if type(take) ~= "table" or not A.whole(take.slot) or type(take.link) ~= "string" then
        take = nil
    end
    local fields
    if frozen.kind == "delete" and A.held(frozen) then
        return nil, "player_locked", A.diffFor("player_locked")
    end
    if frozen.kind == "delete" then
        local now
        word, fields, now = A.checkDelete({ bag = frozen.bag, slot = frozen.slot,
            link = frozen.link, guid = frozen.guid, count = frozen.count })
        if word ~= nil then return nil, word, A.diffFor(word, fields) end
        return { kind = "delete", take = take, source = { bag = frozen.bag,
            slot = frozen.slot, link = now.link, guid = now.guid, itemId = now.itemId,
            count = now.count } }
    end
    local prepared = { kind = "combine", itemId = frozen.itemId, take = take,
        from = A.position(frozen.from), to = A.position(frozen.to) }
    word, fields = A.checkCombine(prepared)
    if word ~= nil then return nil, word, A.diffFor(word, fields) end
    if A.held(prepared.from, prepared.to) then
        return nil, "player_locked", A.diffFor("player_locked")
    end
    prepared.from.itemId, prepared.to.itemId = prepared.itemId, prepared.itemId
    return prepared
end

--- Bind `button`'s click to the commit, once: the click unbinds the button as it runs,
--- and the commit refuses `proof_stale` unless `context.at` is this frame's time, so the
--- click that re-read the stack is the click that acts. `context = { prepared, at,
--- onResult }`; `onResult` is handed the click's answer.
function BBB:BagSpaceBindCommit(button, context)
    if type(button) ~= "table" or not A.callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    return (pcall(button.SetScript, button, "OnClick", function()
        pcall(button.SetScript, button, "OnClick", nil)
        local ran, answer = pcall(commit, BBB, context)
        if not ran then answer = A.refuse("call_refused_unattributed", nil, context.prepared) end
        if A.callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end))
end

--- The flight's outcome, a `BBB.BAG_SPACE_OUTCOMES` word, or nil while it settles or
--- with none in flight; beside it `{ kind, cursorCleared, raised }`. Asked by the
--- surface on its repaint.
function BBB:BagSpaceObserve()
    local flight = A.flight
    if flight == nil then return nil end
    return A.observe(self, flight)
end

--- Record the flight's outcome once and close it: the outcome word, or nil while it
--- settles. An unknown delete holds every later press until its stack's fate is read. A
--- confirmed one takes the drop its click was for, once; `took` in the detail says whether the
--- game was asked for it.
function BBB:BagSpaceSettleOutcome()
    local flight = A.flight
    if flight == nil then return nil end
    local outcome, detail = A.observe(self, flight)
    if outcome == nil then return nil, detail end
    A.flight = nil
    detail.took = outcome == "confirmed" and A.takeDrop(self, flight)
    if flight.kind == "delete" and outcome == "unknown" then
        local source = flight.prepared.source
        A.hold = { guid = source.guid, bag = source.bag, slot = source.slot,
            count = source.count, at = A.frameNow(), heard = false }
    end
    -- A standing hold keeps hearing the bags, which its lifting waits on.
    A.listen(A.hold ~= nil)
    return outcome, detail
end

--- What stands between the player and the next press, or nil: `{ held, kind, reported,
--- timedOut, counterOpened, aborted }`, `held` true while an unknown delete holds.
function BBB:BagSpacePending()
    local flight = A.flight
    local held = A.holdStanding()
    if flight == nil and not held then return nil end
    local out = { held = held }
    if flight ~= nil then
        ActionKit.settleDone(self, flight, BBB.BAG_SPACE_SETTLE_SECONDS)
        out.kind, out.reported = flight.kind, flight.reported
        out.timedOut = flight.timedOut == true
        out.counterOpened, out.aborted = flight.counterOpened, flight.aborted
    end
    return out
end

-- ── The listener ────────────────────────────────────────────────────────────
-- A private unnamed frame: AceEvent binds one callback per event, and a fan-out
-- registration would replace another module's. One pcall per registration.
do
    local create = rawget(_G, "CreateFrame")
    if A.callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and A.callable(frame.SetScript)
            and A.callable(frame.RegisterEvent) then
            A.frame = frame
            pcall(frame.SetScript, frame, "OnEvent", A.onEvent)
            pcall(frame.RegisterEvent, frame, "MERCHANT_SHOW")
            pcall(frame.RegisterEvent, frame, "MERCHANT_CLOSED")
        end
    end
end
