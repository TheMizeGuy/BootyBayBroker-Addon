-- WoW Forever only: which lessons of the open trainer the player's leveling route needs, and the
-- button that learns the next one. One press buys the one lesson it named, checked again inside the
-- click. No timer or event ever buys.
local _, BBB = ...

local label = BBB.LocaleLabel

local T = {
    -- Shares the vendor's switch, because the website and the desktop app can only turn off a name
    -- they know.
    FAMILY = "vendor_buy", CALL = "BuyTrainerService",
    -- After this long without an answer the next lesson may be bought, or a silent client would
    -- block the button for good.
    ANSWER_SECONDS = 5,
    NAME_BYTES = 160,
    dirty = true, due = false, needs = nil, watchers = {}, flight = nil, refused = false,
    -- The lesson offered now, since when, and whether it has been shown long enough to take a
    -- click. Until then it takes none, so the second click of a double click buys nothing. `turn`
    -- tells an old timer from the current one.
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

-- Nil when the function is missing, raises or returns a secret value.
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

-- The recipes the route still has to learn, by spell, in the order it needs them, and the place of
-- the next profession rank among them. The rank comes before the recipes of the step that needs it,
-- since no points can be won without it, or after them all.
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
        -- `rank` when the route goes on past the trained ceiling; `nextRank` when it ends there but
        -- the profession goes on.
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

--- What the route needs of the open trainer; nil while no trainer is open. `state` is "route",
--- "solving" (still being worked out) or "none". `recipes` is by spell id, with `from` and `to` the
--- skill points it is needed for. `rank` is the rank to train to get past `ceiling`, `rankOrder`
--- its place among the recipes.
function BBB:TrainerNeeds()
    if T.dirty then T.compute() end
    return T.needs
end

--- Calls `fn` one frame after the needs or the offered lesson may have changed.
function BBB:TrainerNeedsWatch(fn)
    if not callable(fn) then return false end
    T.watchers[#T.watchers + 1] = fn
    return true
end

function T.tell()
    T.due = false
    -- Asked here too, so that the offer is up to date even if nobody draws it.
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

-- Why nothing can be bought now, as a refusal code, or nil.
function T.shut(self)
    if T.refused or not callable(rawget(_G, T.CALL)) then return "refused" end
    if not callable(self.ActionFamilyEnabled) or self:ActionFamilyEnabled(T.FAMILY) ~= true then
        return "off"
    end
    return BBB.ActionKit.inCombat("closed") and "combat" or nil
end

-- The service's place in what the route needs, or nil. A new profession is never offered.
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

-- Nil until the client has loaded the name.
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

-- Whether the lesson has not been offered long enough to take a click. An error the game shows
-- after a purchase starts that time again.
function T.early(offer)
    if T.standing == nil or T.markOf(offer) ~= T.standing then return true end
    if T.over then return false end
    local now = T.now()
    return now == nil or T.since == nil or now < T.since or now - T.since < T.settle()
end

-- Whether the last purchase still waits for the game: over once the trainer no longer lists the
-- lesson, the recipe is known, or the time is up.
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

--- The next lesson to learn here: `{ spellId, name, fee, rank, line }`, with `pending` while the
--- last purchase has no answer and `early` while it takes no click yet. Nil when there is none or
--- nothing can be bought now. When the next one costs too much or has no name yet, no later one is
--- offered instead.
function BBB:TrainerLearnOffer()
    local needs = self:TrainerNeeds()
    if needs == nil or T.shut(self) ~= nil then
        -- After this, a lesson must be shown for its time again.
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
        -- Tell the watchers when the time is over, so that the button can be drawn as ready.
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

-- Makes a clause start with a capital letter.
function T.sentence(text)
    local raise = type(BBB.UI) == "table" and BBB.UI.OpenOnCapital or nil
    if type(text) ~= "string" or not callable(raise) then return text end
    local ok, raised = pcall(raise, text)
    return ok and type(raised) == "string" and raised or text
end

-- What a press that bought nothing says. "early" and "waiting" say nothing.
T.REFUSALS = {
    combat = function() return T.sentence(label("VENDOR_REFUSAL_IN_COMBAT", "not while you are in combat.")) end,
    off = function() return T.ask("ActionFamilyReleaseOffText", T.FAMILY, true) end,
    gone = function() return label("TRAINER_LEARN_GONE", "The trainer does not offer it now.") end,
    route = function() return label("TRAINER_LEARN_ROUTE", "Your route no longer needs it.") end,
    fee = function(fee)
        return BBB.FormatLabel("TRAINER_LEARN_FEE", "It costs %s now.", BBB:FormatMoneyIcons(fee) or "")
    end,
    gold = function() return T.sentence(label("VENDOR_REFUSAL_INSUFFICIENT_FUNDS", "you cannot afford that.")) end,
    -- The trainer window's Train button buys whatever is picked there, so name the lesson to pick.
    refused = function(name)
        if type(name) ~= "string" or name == "" then return nil end
        local train = BBB.PlainValue(rawget(_G, "TRAIN"))
        return BBB.FormatLabel("TRAINER_LEARN_REFUSED",
            "The game blocked this. Pick %s in the trainer's window, then press %s.", name,
            type(train) == "string" and train ~= "" and train or "Train")
    end,
}

-- A racial bonus, such as a Gnome's in Engineering, counts toward a trainer's requirement.
function T.skillFor(line)
    local rank, _, bonus = T.ask("LevelingSkill", line)
    if type(rank) ~= "number" then return nil end
    return rank + math.max(0, tonumber(bonus) or 0)
end

function T.refuse(code, with)
    local words = T.REFUSALS[code]
    return nil, code, words and words(with) or nil
end

--- Buys the lesson in `offer` inside the player's click. It is looked up again by spell and bought
--- only if the trainer still teaches it, the route still needs it, the fee is unchanged and the
--- gold is enough. Answers true, or `nil, code, sentence` with nothing bought.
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
    -- "available" should already mean this; if the skill says otherwise, do not buy.
    local skill = lesson and T.skillFor(lesson.line) or nil
    if lesson == nil or lesson.kind ~= "available" or lesson.rank ~= offer.rank or lesson.profession
        or skill == nil or skill < lesson.skill then
        T.moved()
        return T.refuse("gone")
    end
    -- Worked out again, because the route can change without telling us.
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
        -- Whoever drew the old lesson has to draw the current one.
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
    -- If no answer came by then, the button is free again.
    local flight = T.flight
    if callable(BBB.ClientAfter) then
        BBB.ClientAfter(T.ANSWER_SECONDS, function() if T.flight == flight then T.moved() end end)
    end
    return true
end

-- ── Listening ───────────────────────────────────────────────────────────────
--
-- `LevelingObserve.lua` hears the trainer's own events and tells us through the route's watchers,
-- so its list is always current here.

T.EVENTS = { "PLAYER_MONEY", "UI_ERROR_MESSAGE", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }

function T.atTrainer() return T.needs ~= nil or T.ask("LevelingTrainerLine") ~= nil end

function T.onEvent(_, event)
    if not T.atTrainer() then return end
    if event == "UI_ERROR_MESSAGE" then
        if T.flight == nil then return end
        -- The error may be about something else, with the answer still on its way. So the lesson
        -- must be shown for its time again, or a double click could ask twice.
        T.flight, T.standing, T.since = nil, nil, nil
    end
    T.moved()
end

-- Neither of these changes what the route needs.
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
