-- Loads the desktop app's newest `AppData.lua` into a running game, without a /reload. The app
-- refreshes LoadOnDemand addons (`BootyBayBroker_Live01` onwards), and the client loads each at
-- most once a session, so every load here is rationed. The limits and their reasons:
-- docs/addon/storage-and-bridge.md.
local _, BBB = ...

-- After a timer load that brought nothing newer, the next one waits this many windows, so the
-- session's slots last. On Retail and WoW Forever the wait grows with each such load in a row.
local LIVE_TIMER_BACKOFF_WINDOWS = 2
local LIVE_TIMER_BACKOFF_MOST_WINDOWS = 6

-- Between two trigger loads, so that toggling a window cannot use up the slots.
local LIVE_TRIGGER_SPACING_SECS = 60

-- Times are the server's seconds, and a window is `floor(now / window)`. `attempted` slots are used
-- up, empty ones included. `emptyWindow` is the window whose load found the empty file: its other
-- slot is empty too until the app's next pass. `quietLoads` counts the timer loads in a row that
-- brought no newer prices. `pending` is a load that combat held, `heldUntil` the timer's next try
-- after an arena or a battleground.
local state = {
    attempted = {}, spentWindow = nil, emptyWindow = nil, used = 0, lastAt = nil,
    triggerAt = nil, loginAt = nil, lastSlot = nil, loadedAt = nil,
    reloadNeeded = false, reloadSaid = false, exhaustedSaid = false,
    pending = nil, tickArmed = false, timerDue = nil, quietLoads = 0, heldUntil = nil,
}

-- Contained, because another addon may have replaced `C_AddOns` or the old global.
local function addOnsApi(member)
    local ns = rawget(_G, "C_AddOns")
    if type(ns) == "table" then
        local ok, fn = pcall(function() return ns[member] end)
        if ok and type(fn) == "function" then return fn end
    end
    local legacy = rawget(_G, member)
    if type(legacy) == "function" then return legacy end
    return nil
end

local function slotName(index)
    return ("BootyBayBroker_Live%02d"):format(index)
end

-- With `C_AddOns`, an enable that names no character reaches every character on the account, so
-- this names the player by GUID or enables nothing. An older client's enable means the current
-- character.
local function enableHere(name)
    local enable = addOnsApi("EnableAddOn")
    if enable == nil then return end
    if type(rawget(_G, "C_AddOns")) ~= "table" then
        pcall(enable, name)
        return
    end
    local unitGuid = rawget(_G, "UnitGUID")
    if type(unitGuid) ~= "function" then return end
    local ok, guid = pcall(unitGuid, "player")
    if not ok then return end
    guid = BBB.PlainValue(guid)
    if type(guid) ~= "string" or guid == "" then return end
    pcall(enable, name, guid)
end

local function growingBackOff(self)
    if type(self.GetGameVersion) ~= "function" then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

local function serverNow(self)
    if type(self.ServerNow) ~= "function" then return nil end
    local ok, now = pcall(self.ServerNow, self)
    if not ok or type(now) ~= "number" or now ~= now or now <= 0 or now >= 2 ^ 53 then
        return nil
    end
    return now
end

local function offered(self)
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return nil, nil, "kill_switch" end
    if type(self.IsStandalone) ~= "function" then return nil, nil, "standalone" end
    local okAlone, alone = pcall(self.IsStandalone, self)
    if not okAlone or alone then return nil, nil, "standalone" end
    local count, window
    if type(self.HelperLiveSlots) == "function" then
        local ok, answer = pcall(self.HelperLiveSlots, self)
        if ok then count = answer end
    end
    if type(self.HelperLiveSlotWindowSeconds) == "function" then
        local ok, answer = pcall(self.HelperLiveSlotWindowSeconds, self)
        if ok then window = answer end
    end
    if type(count) ~= "number" or type(window) ~= "number" then
        return nil, nil, "not_offered"
    end
    return count, window
end

-- The clock was put back since these were noted, so none of them says how long ago anything was. A
-- step of a few seconds is no reason to load again.
local function forgetAhead(now)
    for _, name in ipairs({ "lastAt", "triggerAt", "loginAt" }) do
        if state[name] ~= nil and state[name] > now + LIVE_TRIGGER_SPACING_SECS then
            state[name], state.timerDue, state.heldUntil = nil, nil, nil
        end
    end
end

-- The login already read its own window's bytes, so no trigger loads in that window.
local function triggerDueAt(now, window)
    local due = state.triggerAt and (state.triggerAt + LIVE_TRIGGER_SPACING_SECS) or now
    due = math.max(due, now)
    local login = state.loginAt and math.floor(state.loginAt / window)
    if math.floor(due / window) == login then due = (login + 1) * window end
    return due
end

-- False where the client does not know the addon, nil where there is no way to ask.
local function clientKnows(name)
    local info = addOnsApi("GetAddOnInfo")
    if info == nil then return nil end
    local ok, known, _, _, _, reason = pcall(info, name)
    if not ok or known == nil or reason == "MISSING" then return false end
    return true
end

local function clientLoaded(name)
    local loaded = addOnsApi("IsAddOnLoaded")
    if loaded == nil then return false end
    local ok, answer = pcall(loaded, name)
    return ok and answer == true
end

local function unspent(index)
    return not state.attempted[index] and not clientLoaded(slotName(index))
end

local function slotsLeft(count)
    local left = 0
    for index = 1, count do
        if unspent(index) then left = left + 1 end
    end
    return left
end

-- The app fills only the slots of the previous, current and next window and empties the rest, so
-- loading any other would waste it. The previous one goes first, because it is out of reach a
-- window later.
local function windowSlot(w, count)
    local previous, own = (w - 1) % count + 1, w % count + 1
    if unspent(previous) then return previous end
    if unspent(own) then return own end
    return nil
end

-- `due`, or the start of the first window after it that has a slot to load.
local function nextLoadAt(due, now, count, window)
    for _ = 1, count + 1 do
        local w = math.floor(math.max(due, now) / window)
        if windowSlot(w, count) then break end
        due = (w + 1) * window
    end
    return due
end

local function say(self, text)
    if type(self.Print) == "function" then pcall(self.Print, self, text) end
end

local function reportReloadNeeded(self)
    state.reloadNeeded = true
    if state.reloadSaid then return end
    state.reloadSaid = true
    say(self, BBB.LocaleLabel("LIVE_RELOAD_NEEDED",
        "Live updates from the desktop app begin after your next /reload."))
end

local function reportExhausted(self)
    if state.exhaustedSaid then return end
    state.exhaustedSaid = true
    say(self, BBB.LocaleLabel("LIVE_SLOTS_EXHAUSTED",
        "Live updates are used up for this session; /reload resets them."))
end

-- The player is reading prices there, so the timer does not back off.
local function watched(self)
    if type(self.AHVisitOpen) == "function" then
        local ok, open = pcall(self.AHVisitOpen, self)
        if ok and open == true then return true end
    end
    local shell = self.UI
    if type(shell) ~= "table" or type(shell.WindowFrame) ~= "function" then return false end
    local ok, win = pcall(shell.WindowFrame)
    if not ok or type(win) ~= "table" or type(win.IsShown) ~= "function" then return false end
    local okShown, shown = pcall(win.IsShown, win)
    return okShown and shown == true
end

-- A load can outlast a frame, so the timer holds it in an arena or a battleground.
local function pvpInstance()
    local ok, _, kind = BBB.ClientCallAll(rawget(_G, "IsInInstance"))
    return ok and (kind == "arena" or kind == "pvp")
end

-- Loads this window's slot when every gate holds. Answers true and the slot's index, else false and
-- why. `reason` "timer" is this file's own timer, which waits a window after any load. Every other
-- reason is a trigger, which waits only for `triggerDueAt`. An empty slot is used up, but starts no
-- wait for the timer.
function BBB:ConsumeLiveSlot(reason)
    local count, window, why = offered(self)
    if not count then return false, why end
    if state.reloadNeeded then return false, "reload_needed" end
    local timer = reason == "timer"
    -- Before the combat check, so a fight there leaves no held load for its end.
    if timer and pvpInstance() then return false, "instance" end
    -- An unreadable combat answer counts as out of combat.
    if BBB.ActionKit.inCombat("open") then
        -- A held trigger keeps its own reason: "timer" would put the back-off on it.
        if not (timer and state.pending) then state.pending = reason or "combat" end
        return false, "combat"
    end
    local now = serverNow(self)
    if not now then return false, "clockless" end
    forgetAhead(now)
    local windowAt = math.floor(now / window)
    local paced = timer and not watched(self)
    if timer then
        if state.lastAt and now - state.lastAt < window then return false, "not_due" end
        if paced and state.timerDue and now < state.timerDue then return false, "not_due" end
        if windowAt == state.spentWindow then return false, "spent" end
    elseif now < triggerDueAt(now, window) then
        return false, "not_due"
    elseif windowAt == state.emptyWindow then
        return false, "spent"
    end
    local index = windowSlot(windowAt, count)
    if index == nil then
        if slotsLeft(count) > 0 then return false, "spent" end
        reportExhausted(self)
        return false, "exhausted"
    end
    local name = slotName(index)
    if clientKnows(name) == false then
        reportReloadNeeded(self)
        return false, "reload_needed"
    end
    local load = addOnsApi("LoadAddOn")
    if load == nil then return false, "load_failed" end
    -- The client loads a slot once, so it is spent whatever the answer.
    local priorUsed, priorAt = state.used, state.lastAt
    state.attempted[index] = true
    state.spentWindow = windowAt
    state.used = state.used + 1
    state.lastAt = now
    if not timer then state.triggerAt = now end
    -- Backed off until this load proves newer prices.
    if paced then state.timerDue = now + LIVE_TIMER_BACKOFF_WINDOWS * window end
    enableHere(name)
    if type(self.BeginLiveReceive) ~= "function" then return false, "load_failed" end
    self:BeginLiveReceive()
    local okLoad, loaded, loadReason = pcall(load, name)
    -- Whatever a refused or failed load ran before it stopped is thrown away.
    local kinds, refusal, empty, quiet = self:EndLiveReceive(not (okLoad and loaded))
    if not okLoad or not loaded then
        if okLoad and loadReason == "MISSING" then reportReloadNeeded(self) end
        return false, "load_failed"
    end
    if refusal and empty then
        state.used, state.lastAt = priorUsed, priorAt
        state.emptyWindow = windowAt
        return false, "empty"
    end
    if refusal then return false, "refused" end
    state.lastSlot, state.loadedAt = index, now
    if type(self.LiveResettle) == "function" then
        local ok, _, newer = pcall(self.LiveResettle, self, kinds, quiet)
        if ok and newer == true then
            state.timerDue, state.quietLoads = nil, 0
        elseif ok and paced and growingBackOff(self) then
            state.quietLoads = state.quietLoads + 1
            state.timerDue = now + math.min(LIVE_TIMER_BACKOFF_WINDOWS * state.quietLoads,
                LIVE_TIMER_BACKOFF_MOST_WINDOWS) * window
        end
    end
    return true, index
end

-- ── The timer and the triggers ──────────────────────────────────────────────

local function timerDueAt(now, count, window)
    local due = state.lastAt and (state.lastAt + window) or now
    local backOff = not watched(BBB) and state.timerDue or nil
    if backOff and backOff > due then due = backOff end
    if math.floor(math.max(due, now) / window) == state.spentWindow then
        due = (state.spentWindow + 1) * window
    end
    return nextLoadAt(due, now, count, window)
end

local function triggerNextAt(now, count, window)
    local due = triggerDueAt(now, window)
    if math.floor(due / window) == state.emptyWindow then
        due = (state.emptyWindow + 1) * window
    end
    return nextLoadAt(due, now, count, window)
end

-- The one timer. Its own fire arms it again until the slots are spent, a /reload is needed or slots
-- are no longer offered.
local armTick
local function tick()
    state.tickArmed, state.heldUntil = false, nil
    local count, window = offered(BBB)
    if not count then return end
    local ok, _, why = pcall(BBB.ConsumeLiveSlot, BBB, "timer")
    local held = ok and why == "instance"
    if held then
        local now = serverNow(BBB)
        state.heldUntil = now and now + window or nil
    end
    -- The end of a fight loads what the fight held, so none of these is tried again sooner than a
    -- window.
    armTick(BBB, (not ok or held or why == "combat" or why == "load_failed") and window or nil)
end

armTick = function(self, wait)
    if state.tickArmed then return false end
    local count, window = offered(self)
    if not count or state.reloadNeeded then return false end
    if slotsLeft(count) == 0 then
        reportExhausted(self)
        return false
    end
    local now = serverNow(self)
    local delay = wait or window
    -- At most a window, so a trigger load that ends the back-off is noticed within one.
    if now and not wait then
        delay = math.min(timerDueAt(now, count, window) - now, window)
    end
    if delay < 5 then delay = 5 end
    state.tickArmed = BBB.ClientAfter and BBB.ClientAfter(delay, tick) and true or false
    return state.tickArmed
end

function BBB:OnLiveSlotAuctionHouseShow()
    self:ConsumeLiveSlot("auction_house")
    armTick(self)
end

function BBB:OnLiveSlotWindowShown()
    if offered(self) == nil then return end
    self:ConsumeLiveSlot("window")
    armTick(self)
end

function BBB:OnLiveSlotCombatEnded()
    local reason = state.pending
    if reason == nil then return end
    state.pending = nil
    self:ConsumeLiveSlot(reason)
    armTick(self)
end

-- The login read `AppData.lua` itself, so it counts as the first load. Priority 38 loads before the
-- dock paints at 40.
function BBB:InitLiveSlots()
    if state.lastAt == nil then
        state.lastAt = serverNow(self)
        state.triggerAt = state.lastAt
        state.loginAt = state.lastAt
    end
    if offered(self) == nil then return false end
    armTick(self)
    if type(self.AddEventListener) ~= "function" then return false end
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnLiveSlotAuctionHouseShow", 38)
    pcall(self.AddEventListener, self, "PLAYER_REGEN_ENABLED", "OnLiveSlotCombatEnded")
    return true
end

-- `nextAt` is when a trigger can next load a slot, `timerAt` when the timer will (nil while it does
-- not run). Nil where no slot is offered.
function BBB:LiveSlotState()
    local count, window = offered(self)
    if not count then return nil end
    local now = serverNow(self)
    if now then forgetAhead(now) end
    local left = slotsLeft(count)
    return {
        count = count, window = window, used = state.used, left = left,
        lastSlot = state.lastSlot, loadedAt = state.loadedAt,
        nextAt = now and triggerNextAt(now, count, window) or nil,
        timerAt = now and state.tickArmed
            and math.max(timerDueAt(now, count, window), state.heldUntil or now, now) or nil,
        reloadNeeded = state.reloadNeeded, exhausted = left == 0,
    }
end

-- "3 m", "1 h 5 m": rounded up, and never under a minute.
local function untilText(now, at)
    local minutes = math.ceil((at - now) / 60)
    if minutes < 1 then minutes = 1 end
    local hours, rest = math.floor(minutes / 60), minutes % 60
    local unit = BBB.DurationUnitText
    if hours == 0 then return unit("minute", rest) end
    if rest == 0 then return unit("hour", hours) end
    return unit("hour", hours) .. " " .. unit("minute", rest)
end

-- The `/bbb status` line. Where the client runs no timer only a trigger loads a slot, so the line
-- says when one can.
function BBB:LiveStatusText()
    local live = self:LiveSlotState()
    if live == nil then return nil end
    if live.reloadNeeded then
        return BBB.LocaleLabel("LIVE_RELOAD_NEEDED",
            "Live updates from the desktop app begin after your next /reload.")
    end
    if live.exhausted then
        return BBB.LocaleLabel("LIVE_SLOTS_EXHAUSTED",
            "Live updates are used up for this session; /reload resets them.")
    end
    local now = serverNow(self)
    if not now or not live.nextAt then return nil end
    local left = live.left
    local age = live.lastSlot and (self:AgeSinceText(live.loadedAt)
        or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown"))
    local at = live.timerAt or (live.nextAt > now and live.nextAt or nil)
    if at then
        local wait = untilText(now, at)
        if age then
            return BBB.FormatLabel("LIVE_STATUS", "live updates: last loaded %s, %d left this"
                .. " session; the next in %s", age, left, wait)
        end
        return BBB.FormatLabel("LIVE_STATUS_WAITING", "live updates: none loaded yet, %d left"
            .. " this session; the first in %s", left, wait)
    end
    if age then
        return BBB.FormatLabel("LIVE_STATUS_DUE", "live updates: last loaded %s, %d left"
            .. " this session; the next loads when you open the auction house or the"
            .. " BootyBayBroker window (/bbb)", age, left)
    end
    return BBB.FormatLabel("LIVE_STATUS_WAITING_DUE", "live updates: none loaded yet, %d"
        .. " left this session; the first loads when you open the auction house or the"
        .. " BootyBayBroker window (/bbb)", left)
end
