-- SecurePress.lua — the game's own action button laid over a press of ours, for the presses that
-- cast: Destroy's (DestroyPress.lua) and the one that opens a profession's window
-- (ProfessionOpen.lua). Retail and WoW Forever only: `_Mainline.toc` alone lists it. The button is
-- built from the game's InsecureActionButtonTemplate, whose own OnClick casts: our PreClick asks
-- the press's owner what this click may do and only then sets the attributes that handler reads,
-- and our PostClick clears them. One click is at most one cast; nothing casts in combat, nothing
-- but a click sets an attribute, and nothing is queued for later.
--
-- The cast and the container use are the client's: this file never makes either call, never
-- clicks the button, names no macro and no binding, and answers none of the game's questions.

local ADDON_NAME, BBB = ...

local ActionKit = BBB.ActionKit

local S = {}
BBB.SecurePress = S

-- One click, one cast: the count test_source_guards_logistics.lua holds every press to.
S.CASTS = 1

-- A press: `spec` what its owner handed S.new, `face` the kit button that draws it, `press` the
-- game's button over it once built, `armed` what the click under way set, `said` its last stop
-- (`{ word, diff }`), `drawn` the state it was last drawn in and since when, and `latch`, whose
-- `word` stands once the game refused it.
local Press = {}
Press.__index = Press

-- Each of the game's buttons built here, to its press; and the presses in the order built.
local owners = setmetatable({}, { __mode = "k" })
local built = {}

-- ── Small helpers ───────────────────────────────────────────────────────────

function S.callable(value) return type(value) == "function" end

function S.frameNow()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if type(now) == "number" and now == now then return now end
    return nil
end

--- How long a press stands as drawn before a click counts, in seconds.
function S.dwell()
    local UI = BBB.UI
    local seconds = type(UI) == "table" and tonumber(UI.CONFIRM_SETTLE_SECONDS) or nil
    return seconds or 0.4
end

--- Let go of the pending-action token a click's cast was made under.
function S.disarm(token)
    if token ~= nil and S.callable(BBB.DisarmWorkflowAction) then
        pcall(BBB.DisarmWorkflowAction, BBB, token)
    end
end

--- Whether a refused call, as the client names it, can be one the click's template made: the cast, the
--- item used on it, or one the client gives no name.
function S.ownCall(call)
    local named = type(call) == "string" and call:match("([%w_]+)[%s%(%)]*$") or nil
    return named == nil or named == "UNKNOWN" or named:find("^CastSpell") ~= nil or named:find("^Use") ~= nil
end

-- One attribute read back: ok, value. A read that raises cannot vouch for a clear.
local function attr(press, name)
    local ok, value = pcall(press.GetAttribute, press, name)
    if not ok then return false, nil end
    return true, value
end

local function clear(press, name)
    local ok, value = attr(press, name)
    return ok and value == nil
end

-- A clear that did not land leaves the press unable to prove itself inert, so it stands
-- down for the session and is taken out of the mouse's reach.
local function spoil(press)
    local owner = owners[press]
    if owner ~= nil then
        owner.latch.word = owner.latch.word or "template_absent"
        owner.armed = nil
    end
    pcall(press.EnableMouse, press, false)
    pcall(press.Hide, press)
    return false
end

-- ── The attributes ──────────────────────────────────────────────────────────
-- Every write after the build is here, each a literal name. Clearing runs type, spell,
-- slot, bag, and the bag goes only once the slot reads clear; arming runs bag, slot, spell,
-- type, each read back, the first two only for a spell cast on a stack. A `target-slot` with
-- no `target-bag` names a worn slot to the template's item-target step, so no instant holds
-- one without the other.
local function setShape(press, shape, target)
    pcall(press.SetAttribute, press, "type", nil)
    pcall(press.SetAttribute, press, "spell", nil)
    pcall(press.SetAttribute, press, "target-slot", nil)
    if not clear(press, "target-slot") then return spoil(press) end
    pcall(press.SetAttribute, press, "target-bag", nil)
    if not (clear(press, "type") and clear(press, "spell") and clear(press, "target-bag")) then
        return spoil(press)
    end
    if shape == "cast" then
        local ok, value
        if target.bag ~= nil or target.slot ~= nil then
            if type(target.bag) ~= "number" or type(target.slot) ~= "number" then return false end
            if BBB.Containers.playerHeld(target.bag, target.slot) then return false, "player_locked" end
            pcall(press.SetAttribute, press, "target-bag", target.bag)
            ok, value = attr(press, "target-bag")
            if not ok or value ~= target.bag then return setShape(press, "inert") and false end
            pcall(press.SetAttribute, press, "target-slot", target.slot)
            ok, value = attr(press, "target-slot")
            if not ok or value ~= target.slot then return setShape(press, "inert") and false end
        end
        pcall(press.SetAttribute, press, "spell", target.spellId)
        ok, value = attr(press, "spell")
        if not ok or value ~= target.spellId then return setShape(press, "inert") and false end
        pcall(press.SetAttribute, press, "type", "spell")
        ok, value = attr(press, "type")
        if not ok or value ~= "spell" then return setShape(press, "inert") and false end
    elseif shape == "stop" then
        pcall(press.SetAttribute, press, "type", "stop")
        local ok, value = attr(press, "type")
        if not ok or value ~= "stop" then return setShape(press, "inert") and false end
    end
    return true
end

-- ── The click ───────────────────────────────────────────────────────────────
-- The one place an attribute takes a shape other than inert, inside the player's click.
-- Arming is its last act.
local function preClick(press)
    local owner = owners[press]
    owner.armed = nil
    -- A click the owner says nothing of leaves the stop the player saw standing.
    local prior = owner.said
    owner.said = nil
    if not setShape(press, "inert") then return owner:note("template_absent") end
    local now = S.frameNow()
    local shape, target, word, diff = owner.spec.choose(now)
    -- Whatever its owner answers, a press in a fight or one the game refused sets nothing.
    local held = shape ~= nil and owner:held() or nil
    if held ~= nil then return owner:note(held) end
    if shape == "stop" then
        owner.armed = { shape = "stop" }
        if not setShape(press, "stop") then
            owner.armed = nil
            owner:note("template_absent")
        end
        return
    end
    if shape ~= "cast" then
        if word ~= nil then return owner:note(word, diff) end
        owner.said = prior
        return
    end
    local token = ActionKit.armCall(BBB, nil, nil)
    owner.armed = { shape = "cast", target = target, at = now, token = token }
    local shaped, stop = setShape(press, "cast", target)
    if not shaped then
        owner.armed = nil
        S.disarm(token)
        return owner:note(stop or "template_absent")
    end
end

local function onPreClick(press)
    if not pcall(preClick, press) then
        local owner = owners[press]
        owner.armed = nil
        setShape(press, "inert")
        owner:note(owner.spec.unreadable or "template_absent")
    end
end

local function postClick(press)
    local owner = owners[press]
    local armed = owner.armed
    owner.armed = nil
    setShape(press, "inert")
    if armed == nil or armed.shape == "stop" then return owner:answer() end
    local now = S.frameNow()
    if now == nil or now ~= armed.at then
        -- The template's own OnClick ran and nothing says when: the owner decides what may follow.
        S.disarm(armed.token)
        if S.callable(owner.spec.unproved) then owner.spec.unproved(armed) end
        owner:note("proof_stale")
        return owner:answer()
    end
    if armed.refused ~= nil then
        S.disarm(armed.token)
        owner.latch.word = armed.refused
        owner:note(armed.refused)
        return owner:answer()
    end
    owner.spec.cast(armed)
    return owner:answer()
end

-- A PostClick that raised cannot say whether the click cast: the press stands down.
local function onPostClick(press)
    if not pcall(postClick, press) then
        local owner = owners[press]
        owner.armed = nil
        setShape(press, "inert")
        owner.latch.word = owner.latch.word or "template_absent"
        owner:answer()
    end
end

-- ── The listener ────────────────────────────────────────────────────────────
-- One for every press: a refusal the game gave this addon, and the start of a fight, which clears
-- them all. It sets flags; it performs nothing.

S.REFUSAL_EVENTS = { ADDON_ACTION_FORBIDDEN = "action_forbidden",
    ADDON_ACTION_BLOCKED = "action_blocked" }

local listener = nil

local function onEvent(_, event, ...)
    local word = S.REFUSAL_EVENTS[event]
    if word == nil then
        for _, owner in ipairs(built) do owner:inert() end
        return
    end
    local addon, call = ...
    if BBB.PlainValue(addon) ~= ADDON_NAME then return end
    call = BBB.PlainValue(call)
    for _, owner in ipairs(built) do
        -- What else of the addon's the client refuses in the click says nothing of its cast.
        if owner.armed ~= nil and owner.armed.shape == "cast" and S.ownCall(call) then
            owner.armed.refused = word
        end
        if S.callable(owner.spec.refused) then owner.spec.refused(word, call) end
    end
end

local function listen()
    if listener ~= nil then return end
    local create = rawget(_G, "CreateFrame")
    if not S.callable(create) then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return end
    listener = frame
    pcall(frame.SetScript, frame, "OnEvent", onEvent)
    for event in pairs(S.REFUSAL_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_DISABLED")
end

-- ── Building it ─────────────────────────────────────────────────────────────

-- The face draws the press and takes no click; the press over it takes them and forwards
-- the face's hover and pressed look.
local function forward(press, face)
    for _, script in ipairs({ "OnEnter", "OnLeave", "OnMouseDown", "OnMouseUp" }) do
        pcall(press.SetScript, press, script, function(_, ...)
            local ok, fn = pcall(face.GetScript, face, script)
            if ok and S.callable(fn) then pcall(fn, face, ...) end
        end)
    end
    pcall(press.SetScript, press, "OnHide", function() setShape(press, "inert") end)
end

-- One button of the game's action template: no global name, so no macro's /click and
-- no binding reaches it, registered for the left button's release with `useOnKeyDown`
-- false, the stroke the template then acts on.
local function buildPress(face)
    local create = rawget(_G, "CreateFrame")
    if not S.callable(create) then return nil end
    local ok, press = pcall(create, "Button", nil, face, "InsecureActionButtonTemplate")
    if not ok or type(press) ~= "table" then return nil end
    pcall(press.SetAllPoints, press, face)
    pcall(press.RegisterForClicks, press, "LeftButtonUp")
    pcall(press.SetAttribute, press, "useOnKeyDown", false)
    local read, keyDown = attr(press, "useOnKeyDown")
    if not read or keyDown ~= false then
        pcall(press.Hide, press)
        return nil
    end
    pcall(press.SetScript, press, "PreClick", onPreClick)
    pcall(press.SetScript, press, "PostClick", onPostClick)
    forward(press, face)
    return press
end

-- ── A press ─────────────────────────────────────────────────────────────────

--- One press, its owner's `spec` functions called as named:
---   choose(now)          inside the click, every attribute clear: "cast" and its target
---                        (`{ spellId }`, with `bag` and `slot` for a spell cast on a stack), "stop"
---                        to drop a waiting spell, or nil, nil and the word that stopped it, with its
---                        diff (no word: the click says nothing)
---   cast(armed)          the click cast: `armed` is `{ target, at, token }`
---   answer()             the surface paints again, after every click
---   unproved(armed)      the template ran and the frame clock cannot say when (optional)
---   refused(word, call)  the game refused this addon a call, `call` as it named it (optional)
---   built()              its button was built (optional)
--- `words` (optional) is the closed set of words a stop may say and `unreadable` the word any other
--- becomes. `latch` (optional) is the table a refusal is kept in: presses that share one are held
--- together, and an owner that keeps refusals past the session hands in the one it kept.
--- The press's `face`, set before it first stands, is a kit button built with an `onClick`, if only
--- an empty one: the kit lights and darkens no button that answers no click.
function S.new(spec)
    return setmetatable({ spec = spec, latch = type(spec.latch) == "table" and spec.latch or {} },
        Press)
end

--- A stop the player can see: the press then stands the dwell again before a click counts.
function Press:note(word, diff)
    local words = self.spec.words
    if words ~= nil and not words[word] then word = self.spec.unreadable end
    self.said = { word = word, diff = diff }
    self.drawn = { class = "stopped", since = S.frameNow() }
end

function Press:answer()
    if S.callable(self.spec.answer) then pcall(self.spec.answer) end
end

function Press:inert()
    if self.press ~= nil then setShape(self.press, "inert") end
end

--- What holds every click whatever it would cast: a refusal, then a fight, which a read that cannot
--- say counts as. nil for neither.
function Press:held()
    if self.latch.word ~= nil then return "latched" end
    if ActionKit.inCombat("closed") then return "in_combat" end
    return nil
end

--- The press drawn in `class`: one it was not drawn in starts standing now.
function Press:draw(class, now)
    local drawn = self.drawn
    if drawn == nil or drawn.class ~= class then self.drawn = { class = class, since = now } end
end

--- Whether the press has been drawn in `class` for the dwell.
function Press:stood(class, now)
    local drawn = self.drawn
    return drawn ~= nil and drawn.class == class and now ~= nil and drawn.since ~= nil
        and now - drawn.since >= S.dwell()
end

--- Lay the press over its face where `on`, built the first time; put it away and inert where not,
--- or once it is latched. Answers whether the game's button is built.
function Press:stand(on)
    if not on then
        if self.press ~= nil then
            self:inert()
            pcall(self.press.Hide, self.press)
        end
        return self.press ~= nil
    end
    if self.press == nil then
        if self.face == nil then return false end
        local press = buildPress(self.face)
        if press == nil then return false end
        owners[press], self.press = self, press
        built[#built + 1] = self
        listen()
        if S.callable(self.spec.built) then self.spec.built() end
    end
    pcall(self.face.EnableMouse, self.face, false)
    -- A latched press is drawn in its owner's own words: no press over them.
    if self.latch.word ~= nil then
        pcall(self.press.Hide, self.press)
    else
        pcall(self.press.Show, self.press)
    end
    return true
end
