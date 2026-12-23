-- TrainerPress.lua — WoW Forever only: what the held leveling route needs of the trainer whose window
-- is open, and the press that learns the next such lesson. One press buys the one lesson it named,
-- checked against the live game inside the click; no timer and no event buys anything.
local _, BBB = ...

local label = BBB.LocaleLabel

local T = {
    -- The purchase's own switch family (Actions.lua): no family of its own, so the website and
    -- the desktop app can switch it off by a name they know.
    FAMILY = "vendor_buy", CALL = "BuyTrainerService",
    -- How long a lesson bought may stand unanswered before the next may be: a client that never
    -- answers does not hold the press for good.
    ANSWER_SECONDS = 5,
    NAME_BYTES = 160,
    dirty = true, due = false, needs = nil, watchers = {}, flight = nil, refused = false,
    -- The lesson offered now and its fee, since when, and whether its timer has ended its moment
    -- (`turn` counts the lessons that stood, each with a timer of its own): it takes no click before
    -- that, so the second click of a double click learns nothing.
    standing = nil, since = nil, over = false, turn = 0,
}

local function callable(value) return type(value) == "function" end

function T.ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

function T.whole(value, low)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value or value % 1 ~= 0 or value < low then return nil end
    return value
end

-- One client global's first two answers, read plainly: nil for one that raises, is absent or
-- hands back a secret.
function T.client(name, ...)
    local fn = rawget(_G, name)
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, ...)
    if not ok then return nil end
    return BBB.PlainValue(a), BBB.PlainValue(b)
end

function T.now()
    local now = T.client("GetTime")
    return type(now) == "number" and now == now and now or nil
end

-- ── What the route needs ────────────────────────────────────────────────────

-- The lessons the route's steps still have to learn, in the order it comes to them: the recipes by
-- spell, `{ order, from, to }` (the points each is needed for; a later step that goes straight on from
-- them joins), what a step makes first in the same profession before its own; and the place of the
-- rank past the one trained: before the recipes of the step that owes it, no point being won without
-- it, or after them all where no step does.
function T.lessonsOf(vm)
    local out, order, rank = {}, 0, nil
    local function need(spell, step)
        local held = out[spell]
        if held == nil then
            order = order + 1
            out[spell] = { order = order, from = step.from, to = step.to }
        elseif held.to == step.from then
            held.to = step.to
        end
    end
    for _, step in ipairs(vm.steps) do
        if not step.gap then
            if rank == nil and type(step.rank) == "table" and step.rank.at == vm.maxRank then
                order = order + 1
                rank = order
            end
            for _, side in ipairs(step.sideCrafts or {}) do
                if not side.known and not side.convert and side.line == nil then need(side.recipe, step) end
            end
            if not step.known then need(step.recipe, step) end
        end
    end
    return out, rank or order + 1
end

function T.compute()
    T.dirty = false
    local line = T.ask("LevelingTrainerLine")
    if line == nil then
        if T.needs ~= nil then T.ask("LevelingAtTrainer", nil) end
        T.needs, T.flight = nil, nil
        return
    end
    local needs = { line = line, state = "none", recipes = {} }
    local vm, why = T.ask("LevelingAtTrainer", line)
    if type(vm) == "table" and type(vm.steps) == "table" then
        local place
        needs.state, needs.name = "route", vm.name
        needs.recipes, place = T.lessonsOf(vm)
        -- The rank past the one trained: the route's where it goes on past that ceiling, named apart
        -- where it ends right there and the profession goes on.
        local past = math.floor(vm.maxRank / 75) + 1
        if vm.maxRank < vm.target then
            needs.rank, needs.rankOrder, needs.ceiling = past, place, vm.maxRank
        elseif vm.maxRank == vm.target and vm.maxRank < vm.cap then
            needs.nextRank, needs.ceiling = past, vm.maxRank
        end
    elseif why == "solving" then
        needs.state = "solving"
    end
    T.needs = needs
end

--- What the route held for the open trainer's profession still needs, once worked out from what
--- that trainer showed: `{ line, state, name, recipes, rank, rankOrder, nextRank, ceiling }`. `state`
--- is "route", with `recipes` by spell id (`{ order, from, to }`, the points each is needed for) and
--- `rank` the rank to train to pass `ceiling` where the route goes on past it, at `rankOrder` among
--- the recipes, or `nextRank` that rank where the route ends at `ceiling` and the profession goes on;
--- "solving" while it is being worked out; or "none" where no route is held there. nil while no
--- trainer's window is open.
function BBB:TrainerNeeds()
    if T.dirty then T.compute() end
    return T.needs
end

--- `fn()` a frame after anything that moves what the route needs of the open trainer or the
--- lesson BBB:TrainerLearnOffer answers.
function BBB:TrainerNeedsWatch(fn)
    if not callable(fn) then return false end
    T.watchers[#T.watchers + 1] = fn
    return true
end

function T.tell()
    T.due = false
    -- Asked here too, so what stands offered is right whoever draws it.
    BBB:TrainerLearnOffer()
    for _, fn in ipairs(T.watchers) do pcall(fn) end
end

function T.moved()
    T.dirty = true
    if T.due then return end
    T.due = true
    if not (callable(BBB.ClientAfter) and BBB.ClientAfter(0, T.tell)) then T.tell() end
end

-- ── The next lesson ─────────────────────────────────────────────────────────

-- Why the press may not stand at all, as a refusal's code: the call absent or refused to us by
-- the game this session, its family switched off, or a fight; nil where it may.
function T.shut(self)
    if T.refused or not callable(rawget(_G, T.CALL)) then return "refused" end
    if not callable(self.ActionFamilyEnabled) or self:ActionFamilyEnabled(T.FAMILY) ~= true then
        return "off"
    end
    return BBB.ActionKit.inCombat("closed") and "combat" or nil
end

-- Where a listed service stands among what the route needs; nil for one it does not need. A new
-- profession is never one, whatever the route says.
function T.orderOf(needs, service)
    if needs == nil or needs.state ~= "route" or service.line ~= needs.line or service.profession then
        return nil
    end
    if service.spell ~= nil then
        local need = needs.recipes[service.spell]
        return need and need.order or nil
    end
    return service.rank ~= nil and service.rank == needs.rank and needs.rankOrder or nil
end

function T.spellOf(service) return service.spell or service.tip end

-- The service as an offer; nil until the client has named it.
function T.offerOf(service)
    local name = service.name
    if name ~= nil and callable(BBB.SafeEcho) then name = BBB.SafeEcho(name, T.NAME_BYTES) end
    if type(name) ~= "string" or name == "" then return nil end
    return { spellId = T.spellOf(service), name = name, fee = service.fee, rank = service.rank, line = service.line }
end

function T.markOf(offer) return tostring(offer.spellId) .. ":" .. tostring(offer.fee) end

function T.settle()
    return type(BBB.UI) == "table" and tonumber(BBB.UI.CONFIRM_SETTLE_SECONDS) or 0.4
end

-- Whether a lesson may not be pressed yet: it is not the one that stands (another does, or none, as
-- after an error the game showed over a purchase, until it is offered again), or that one has not stood
-- its moment, which ends by the clock or, where the client tells no time, by its timer.
function T.early(offer)
    if T.standing == nil or T.markOf(offer) ~= T.standing then return true end
    if T.over then return false end
    local now = T.now()
    return now == nil or T.since == nil or now < T.since or now - T.since < T.settle()
end

-- Whether the lesson last bought still waits for the game's answer: its service no longer listed
-- as one to learn, its recipe known, or the time past.
function T.waiting(self)
    local flight = T.flight
    if flight == nil then return false end
    local now, open = T.now(), false
    for _, service in ipairs(T.ask("LevelingTrainerServices") or {}) do
        if T.spellOf(service) == flight.spellId and service.kind == "available" then open = true end
    end
    if not open or (flight.rank == nil and T.ask("CraftKnownLineOf", "s:" .. flight.spellId) ~= nil)
        or (now ~= nil and flight.at ~= nil and now - flight.at >= T.ANSWER_SECONDS) then
        T.flight = nil
        return false
    end
    return true
end

--- The next lesson the held route needs that the open trainer teaches this character now:
--- `{ spellId, name, fee, rank, line }`, `rank` (2 to 4) where it is a rank's training. While the
--- game has not answered the lesson last bought, that lesson with `pending` true; and with `early`
--- true for the 0.4 s it takes no click yet, whose end the watchers hear. nil where there is none;
--- where that one costs more gold than the character carries or has no name yet, a later one never
--- offered in its place; while the route is being worked out; while purchases are switched off; and
--- in a fight.
function BBB:TrainerLearnOffer()
    local needs = self:TrainerNeeds()
    if needs == nil or T.shut(self) ~= nil then
        -- Back from a shut window or a fight, a lesson stands its moment again.
        T.standing, T.since = nil, nil
        return nil
    end
    if T.waiting(self) then
        local flight = T.flight
        return { spellId = flight.spellId, name = flight.name, fee = flight.fee, rank = flight.rank,
            line = flight.line, pending = true }
    end
    local best, bestAt = nil, nil
    for _, service in ipairs(T.ask("LevelingTrainerServices") or {}) do
        local order = service.kind == "available" and T.orderOf(needs, service) or nil
        if order ~= nil and T.spellOf(service) ~= nil and (bestAt == nil or order < bestAt) then
            best, bestAt = service, order
        end
    end
    local gold = T.whole(T.client("GetMoney"), 0)
    local offer = best ~= nil and gold ~= nil and best.fee <= gold and T.offerOf(best) or nil
    local standing = offer and T.markOf(offer) or nil
    if standing ~= T.standing then
        T.standing, T.since, T.over, T.turn = standing, T.now(), false, T.turn + 1
        -- Told again once its moment is over, so whoever draws it can show it ready then.
        if standing ~= nil and callable(BBB.ClientAfter) then
            local turn = T.turn
            BBB.ClientAfter(T.settle(), function()
                if T.turn == turn then T.over = true end
                if T.atTrainer() then T.moved() end
            end)
        end
    end
    if offer ~= nil and T.early(offer) then offer.early = true end
    return offer
end

-- ── The press ───────────────────────────────────────────────────────────────

-- A clause raised to a sentence of its own.
function T.sentence(text)
    local raise = type(BBB.UI) == "table" and BBB.UI.OpenOnCapital or nil
    if type(text) ~= "string" or not callable(raise) then return text end
    local ok, raised = pcall(raise, text)
    return ok and type(raised) == "string" and raised or text
end

-- What a press that learned nothing says; none for a click before the lesson had stood its
-- moment and for one while the last lesson waits for its answer.
T.REFUSALS = {
    combat = function() return T.sentence(label("VENDOR_REFUSAL_IN_COMBAT", "not while you are in combat.")) end,
    off = function() return T.ask("ActionFamilyReleaseOffText", T.FAMILY, true) end,
    gone = function() return label("TRAINER_LEARN_GONE", "The trainer does not offer it now.") end,
    route = function() return label("TRAINER_LEARN_ROUTE", "Your route no longer needs it.") end,
    fee = function(fee)
        return BBB.FormatLabel("TRAINER_LEARN_FEE", "It costs %s now.", BBB:FormatMoneyIcons(fee) or "")
    end,
    gold = function() return T.sentence(label("VENDOR_REFUSAL_INSUFFICIENT_FUNDS", "you cannot afford that.")) end,
    -- Its Train buys whatever is picked in the trainer's window, so the lesson to pick is named.
    refused = function(name)
        if type(name) ~= "string" or name == "" then return nil end
        local train = BBB.PlainValue(rawget(_G, "TRAIN"))
        return BBB.FormatLabel("TRAINER_LEARN_REFUSED",
            "The game blocked this. Pick %s in the trainer's window, then press %s.", name,
            type(train) == "string" and train ~= "" and train or "Train")
    end,
}

-- This character's skill as a trainer may count it: the profession's bonus (a Gnome's in
-- Engineering) with it.
function T.skillFor(line)
    local rank, _, bonus = T.ask("LevelingSkill", line)
    if type(rank) ~= "number" then return nil end
    return rank + math.max(0, tonumber(bonus) or 0)
end

-- `with`: what the words name, the fee or the lesson.
function T.refuse(code, with)
    local words = T.REFUSALS[code]
    return nil, code, words and words(with) or nil
end

--- Learn the lesson `offer` (BBB:TrainerLearnOffer's own), inside the player's click: found again
--- by its spell in the trainer's list as it stands now, and bought only while the trainer teaches
--- it to this character, the route still needs it, its fee is the one offered and the player's
--- gold covers it. Answers true, or `nil, code, sentence` with nothing bought: "gone", "route",
--- "fee", "gold", "combat", "off" or "refused" (the game blocks the call), and with no sentence
--- "early" (another lesson stands, or this one has not for 0.4 s) or "waiting" (the last lesson has
--- no answer yet).
function BBB:TrainerLearnPress(offer)
    local shut, asked = T.shut(self), type(offer) == "table" and offer or {}
    if shut ~= nil then return T.refuse(shut, asked.name) end
    local spellId = T.whole(asked.spellId, 1)
    if spellId == nil then return T.refuse("gone") end
    if T.waiting(self) then return T.refuse("waiting") end
    local lesson = nil
    for _, service in ipairs(T.ask("LevelingTrainerServices", true) or {}) do
        if T.spellOf(service) == spellId then lesson = service end
    end
    -- The row's own requirement, which "available" already claims: a client that says otherwise wins.
    local skill = lesson and T.skillFor(lesson.line) or nil
    if lesson == nil or lesson.kind ~= "available" or lesson.rank ~= offer.rank or lesson.profession
        or skill == nil or skill < lesson.skill then
        T.moved()
        return T.refuse("gone")
    end
    -- Worked out here again: the route's end and its pricing move on the page with nobody told.
    T.dirty = true
    if T.orderOf(self:TrainerNeeds(), lesson) == nil then
        T.moved()
        return T.refuse("route")
    end
    if lesson.fee ~= offer.fee then
        T.moved()
        return T.refuse("fee", lesson.fee)
    end
    local gold = T.whole(T.client("GetMoney"), 0)
    if gold == nil or gold < lesson.fee then return T.refuse("gold") end
    if T.early(offer) then
        -- Whoever drew a lesson that does not stand is told, and draws the one that does.
        if T.markOf(offer) ~= T.standing then T.moved() end
        return T.refuse("early")
    end
    local token = BBB.ActionKit.armCall(self, nil, T.CALL)
    T.flight = { spellId = spellId, name = offer.name, fee = lesson.fee, rank = lesson.rank,
        line = lesson.line, at = T.now() }
    local ok = pcall(_G.BuyTrainerService, lesson.index)
    local refused = BBB.ActionKit.refusalVerdict(self, token)
    if callable(self.DisarmWorkflowAction) then pcall(self.DisarmWorkflowAction, self, token) end
    T.moved()
    if not ok or refused ~= nil then
        T.flight, T.refused = nil, true
        return T.refuse("refused", offer.name)
    end
    -- Told once more where no answer came in its time: the lesson is free to press again.
    local flight = T.flight
    if callable(BBB.ClientAfter) then
        BBB.ClientAfter(T.ANSWER_SECONDS, function() if T.flight == flight then T.moved() end end)
    end
    return true
end

-- ── Listening ───────────────────────────────────────────────────────────────
-- The trainer's own events reach this through the route's watchers (LevelingObserve.lua reads the
-- window and tells them), so its list is always the newer one here. The purse, a fight and an error
-- the game shows, which answers a lesson bought just before it, are heard while a window is open.

T.EVENTS = { "PLAYER_MONEY", "UI_ERROR_MESSAGE", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }

function T.atTrainer() return T.needs ~= nil or T.ask("LevelingTrainerLine") ~= nil end

function T.onEvent(_, event)
    if not T.atTrainer() then return end
    if event == "UI_ERROR_MESSAGE" then
        if T.flight == nil then return end
        -- The error may be about something else, the lesson's own answer still on its way: it stands
        -- its moment again, so the second click of a double click never asks for it twice.
        T.flight, T.standing, T.since = nil, nil, nil
    end
    T.moved()
end

-- What the model tells while a solve runs, and of the overview, moves nothing here.
function T.onRoute(reason)
    if reason == "solving" or reason == "overview" or not T.atTrainer() then return end
    T.moved()
end

do
    local create = rawget(_G, "CreateFrame")
    local ok, frame = pcall(create or error, "Frame")
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", T.onEvent)
        for _, event in ipairs(T.EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    end
    T.ask("LevelingWatch", T.onRoute)
end
