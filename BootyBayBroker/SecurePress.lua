-- SecurePress.lua: the game's own action button laid over a button of ours, for presses that cast
-- (Destroy, and opening a profession). Retail and WoW Forever only. Our PreClick sets the
-- attributes, the template's OnClick casts, and our PostClick clears them, so one click is at most
-- one cast. This file never casts, never clicks the button and never arms it in combat or outside a
-- click.

local ADDON_NAME, BBB = ...

local ActionKit = BBB.ActionKit

local S = {}
BBB.SecurePress = S

-- Casts per click. A test holds every press to this count.
S.CASTS = 1

-- `spec` is the owner's functions, `face` our button that draws the press, `press` the game's
-- button over it, `armed` what the click under way set, `said` its last stop (`{ word, diff }`),
-- `drawn` how it is drawn and since when, and `latch.word` a refusal by the game, which holds the
-- press from then on.
local Press = {}
Press.__index = Press

-- Each game button to its press, and the presses in the order they were built.
local owners = setmetatable({}, { __mode = "k" })
local built = {}

-- ── Small helpers ───────────────────────────────────────────────────────────

function S.callable(value) return type(value) == "function" end

function S.frameNow()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if type(now) == "number" and now == now then return now end
    return nil
end

--- Seconds a press must stand as drawn before a click counts.
function S.dwell()
    local UI = BBB.UI
    local seconds = type(UI) == "table" and tonumber(UI.CONFIRM_SETTLE_SECONDS) or nil
    return seconds or 0.4
end

function S.disarm(token)
    if token ~= nil and S.callable(BBB.DisarmWorkflowAction) then
        pcall(BBB.DisarmWorkflowAction, BBB, token)
    end
end

--- Whether a call the client refused may be the click's own: a cast, an item use, or one the client
--- does not name.
function S.ownCall(call)
    local named = type(call) == "string" and call:match("([%w_]+)[%s%(%)]*$") or nil
    return named == nil or named == "UNKNOWN" or named:find("^CastSpell") ~= nil or named:find("^Use") ~= nil
end

-- Answers ok and the value: a read that raises cannot prove that an attribute is clear.
local function attr(press, name)
    local ok, value = pcall(press.GetAttribute, press, name)
    if not ok then return false, nil end
    return true, value
end

local function clear(press, name)
    local ok, value = attr(press, name)
    return ok and value == nil
end

-- An attribute that cannot be cleared could cast at the next click, so the press is hidden and off
-- for the session.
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
--
-- The order matters: a `target-slot` without a `target-bag` names a worn item to the template, so
-- the slot is cleared before the bag and set after it. `type` is set last, and every write is read
-- back.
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
--
-- The only place that arms the button, inside the player's own click and as the last step.
local function preClick(press)
    local owner = owners[press]
    owner.armed = nil
    -- Kept for a click its owner has nothing to say about, so the stop the player saw stays.
    local prior = owner.said
    owner.said = nil
    if not setShape(press, "inert") then return owner:note("template_absent") end
    local now = S.frameNow()
    local shape, target, word, diff = owner.spec.choose(now)
    -- Whatever the owner answers, nothing is set in combat or after a refusal by the game.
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
        -- The template's OnClick ran, but not provably in the same frame, so the owner decides what
        -- may follow.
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

-- A PostClick that raised cannot say whether the click cast, so the press is off from then on.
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
--
-- Hears the client refuse a call of this addon, and the start of a fight, which clears every press.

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
        -- The client may refuse some other call of this addon during the click, which says nothing
        -- about the cast.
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

-- The press lies over the face and takes the mouse, so it passes hover and pressed looks on to it.
local function forward(press, face)
    for _, script in ipairs({ "OnEnter", "OnLeave", "OnMouseDown", "OnMouseUp" }) do
        pcall(press.SetScript, press, script, function(_, ...)
            local ok, fn = pcall(face.GetScript, face, script)
            if ok and S.callable(fn) then pcall(fn, face, ...) end
        end)
    end
    pcall(press.SetScript, press, "OnHide", function() setShape(press, "inert") end)
end

-- No global name, so no macro's /click and no key binding can reach it. `useOnKeyDown` false makes
-- the template act on the release, the one click registered here.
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

--- `spec`: `choose(now)` runs inside the click and answers "cast" and `{ spellId, bag, slot }`,
--- "stop" to drop a waiting spell, or nil, nil, the word that stopped it and its diff.
--- `cast(armed)` follows a cast and `answer()` every click. Optional: `unproved(armed)`,
--- `refused(word, call)` and `built()`; `words`, all a stop may say, with `unreadable` for any
--- other; and `latch`, a table presses share to be held together. The press's `face` needs an
--- `onClick`, if only an empty one, or the kit never lights it.
function S.new(spec)
    return setmetatable({ spec = spec, latch = type(spec.latch) == "table" and spec.latch or {} },
        Press)
end

--- A stop the player can see. The press must then stand for the dwell again before a click counts.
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

--- What holds every click: "latched" after a refusal, "in_combat" in a fight or when the client
--- will not say, else nil.
function Press:held()
    if self.latch.word ~= nil then return "latched" end
    if ActionKit.inCombat("closed") then return "in_combat" end
    return nil
end

--- A change of `class` starts the dwell again.
function Press:draw(class, now)
    local drawn = self.drawn
    if drawn == nil or drawn.class ~= class then self.drawn = { class = class, since = now } end
end

function Press:stood(class, now)
    local drawn = self.drawn
    return drawn ~= nil and drawn.class == class and now ~= nil and drawn.since ~= nil
        and now - drawn.since >= S.dwell()
end

--- Lays the press over its face, building it the first time, or puts it away inert. Answers whether
--- the game's button exists.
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
    -- After a refusal the owner's own words show, with no press over them.
    if self.latch.word ~= nil then
        pcall(self.press.Hide, self.press)
    else
        pcall(self.press.Show, self.press)
    end
    return true
end
