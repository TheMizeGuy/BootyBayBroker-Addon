-- LiveSlots.lua — lane A of the live lanes: the desktop app's newest AppData.lua in game
-- without a /reload (docs/addon-design.md decision 22). The helper keeps
-- BBB.LIVE_SLOT_COUNT LoadOnDemand copies (`BootyBayBroker_Live01`..) and refreshes the
-- slots of the previous, current and next window on every pass; this file loads the
-- current window's slot (`floor(now / window) mod count + 1`) through C_AddOns.LoadAddOn.
-- Invariants: a slot loads at most once a session and at most one a window (/reload
-- resets them); never in combat, never standalone, never unless APP_INFO advertises the
-- slots; Bridge's sequence floors refuse an older or placeholder slot.
local _, BBB = ...

-- Session state, ONE table. `attempted[index]` is a slot this session has spent and
-- `burnt` how many are, empty ones included (the session ends when all are);
-- `used` the loads that landed or were refused; `lastAt` the server instant of the last
-- such load (the login seeds it); `lastSlot` / `loadedAt` the last slot that loaded;
-- `pending` a trigger combat held.
local state = {
    attempted = {}, burnt = 0, used = 0, lastAt = nil, lastSlot = nil, loadedAt = nil,
    restartNeeded = false, restartSaid = false, exhaustedSaid = false,
    pending = nil, tickArmed = false,
}

-- A `C_AddOns` member, or the pre-namespaced global of the same name, or nil. Both
-- read through rawget and a contained index: a co-resident addon may have replaced
-- either, and a raise here would land in an event handler.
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

local function serverNow(self)
    if type(self.ServerNow) ~= "function" then return nil end
    local ok, now = pcall(self.ServerNow, self)
    if not ok or type(now) ~= "number" or now ~= now or now <= 0 or now >= 2 ^ 53 then
        return nil
    end
    return now
end

-- The slot count and window this install is offered, or nil and why not.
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

local function slotIndex(now, count, window)
    return math.floor(now / window) % count + 1
end

-- The first instant a trigger can load a slot: a window after the last consumption,
-- and past every window whose slot is spent (at most `count` of them).
local function nextDueAt(now, count, window)
    local due = state.lastAt and (state.lastAt + window) or now
    for _ = 1, count do
        local at = math.max(due, now)
        if not state.attempted[slotIndex(at, count, window)] then break end
        due = (math.floor(at / window) + 1) * window
    end
    return due
end

-- Does the client know this addon? `false` only on a positive answer that it does not
-- (a raise, a nil name, or the MISSING reason); nil when the client has no way to ask.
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

local function say(self, text)
    if type(self.Print) == "function" then pcall(self.Print, self, text) end
end

local function reportRestart(self)
    state.restartNeeded = true
    if state.restartSaid then return end
    state.restartSaid = true
    say(self, BBB.LocaleLabel("LIVE_RESTART_NEEDED",
        "Live updates from the desktop app start after you restart the game."))
end

local function reportExhausted(self)
    if state.exhaustedSaid then return end
    state.exhaustedSaid = true
    say(self, BBB.LocaleLabel("LIVE_SLOTS_EXHAUSTED",
        "Live updates are used up for this session; /reload resets them."))
end

-- Load the current window's slot when every gate holds. Answers true and the slot's
-- index when a slot landed data, else false and one word: kill_switch, standalone,
-- not_offered, restart_needed, combat (the attempt waits for the fight to end),
-- clockless, not_due, spent (this window's slot was tried already), exhausted,
-- load_failed, refused (the slot was older than what the session holds) or empty (the
-- slot held nothing: its index is burnt, but it is not one of the session's loads and
-- starts no wait).
function BBB:ConsumeLiveSlot(reason)
    local count, window, why = offered(self)
    if not count then return false, why end
    if state.restartNeeded then return false, "restart_needed" end
    -- A client that cannot say it is in a fight has not said so ("open"), the reading
    -- Core.lua's RequestSync takes for the same probe.
    if BBB.ActionKit.inCombat("open") then
        state.pending = reason or "combat"
        return false, "combat"
    end
    local now = serverNow(self)
    if not now then return false, "clockless" end
    if state.lastAt and now - state.lastAt < window then return false, "not_due" end
    local index = slotIndex(now, count, window)
    if state.attempted[index] then
        if state.burnt >= count then
            reportExhausted(self)
            return false, "exhausted"
        end
        return false, "spent"
    end
    local name = slotName(index)
    local known = clientKnows(name)
    if known == false then
        reportRestart(self)
        return false, "restart_needed"
    end
    local load = addOnsApi("LoadAddOn")
    if load == nil then return false, "load_failed" end
    -- Spent from here on, whatever the client answers: it loads a slot once.
    local priorUsed, priorAt = state.used, state.lastAt
    state.attempted[index] = true
    state.burnt = state.burnt + 1
    state.used = state.used + 1
    state.lastAt = now
    if clientLoaded(name) then return false, "spent" end
    local enable = addOnsApi("EnableAddOn")
    if enable ~= nil then pcall(enable, name) end
    if type(self.BeginLiveReceive) ~= "function" then return false, "load_failed" end
    self:BeginLiveReceive()
    local okLoad, loaded, loadReason = pcall(load, name)
    -- A load the client refused or that raised lands nothing it may have run.
    local kinds, refusal, empty = self:EndLiveReceive(not (okLoad and loaded))
    if not okLoad or not loaded then
        if okLoad and loadReason == "MISSING" then reportRestart(self) end
        return false, "load_failed"
    end
    if refusal and empty then
        state.used, state.lastAt = priorUsed, priorAt
        return false, "empty"
    end
    if refusal then return false, "refused" end
    state.lastSlot, state.loadedAt = index, now
    if type(self.LiveResettle) == "function" then pcall(self.LiveResettle, self, kinds) end
    return true, index
end

-- ── Triggers ────────────────────────────────────────────────────────────────

local function windowShown(self)
    local shell = self.UI
    if type(shell) ~= "table" or type(shell.WindowFrame) ~= "function" then return false end
    local ok, win = pcall(shell.WindowFrame)
    if not ok or type(win) ~= "table" or type(win.IsShown) ~= "function" then return false end
    local okShown, shown = pcall(win.IsShown, win)
    return okShown and shown == true
end

local function auctionHouseOpen(self)
    if type(self.AHVisitOpen) ~= "function" then return false end
    local ok, open = pcall(self.AHVisitOpen, self)
    return ok and open == true
end

-- The timer behind "a ticker every window while the auction house or a BBB window is
-- open": ONE timer, armed for the next due instant, re-armed by its own fire only
-- while one of the two is still open. Never at less than five seconds.
local armTick
local function tick()
    state.tickArmed = false
    if not (auctionHouseOpen(BBB) or windowShown(BBB)) then return end
    if offered(BBB) == nil then return end
    BBB:ConsumeLiveSlot("tick")
    armTick(BBB)
end

armTick = function(self)
    if state.tickArmed then return false end
    local count, window = offered(self)
    if not count then return false end
    local now = serverNow(self)
    if not now then return false end
    local delay = nextDueAt(now, count, window) - now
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
end

-- Called once from Core:OnEnable. The listeners join the fan-out only where slots are
-- offered; priority 38 loads before the dock paints at 40. The login counts as the first
-- consumption.
function BBB:InitLiveSlots()
    if type(self.TakeLiveArrivals) == "function" then pcall(self.TakeLiveArrivals, self) end
    if state.lastAt == nil then state.lastAt = serverNow(self) end
    if offered(self) == nil then return false end
    if type(self.AddEventListener) ~= "function" then return false end
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnLiveSlotAuctionHouseShow", 38)
    pcall(self.AddEventListener, self, "PLAYER_REGEN_ENABLED", "OnLiveSlotCombatEnded")
    return true
end

-- What the lane has done this session, as a fresh table: the offered count and window,
-- the loads that landed (`used`) and the slots still unspent (`left`), the last slot that
-- loaded and when, the next due instant, and the two once-per-session states. Nil where
-- no slot is offered.
function BBB:LiveSlotState()
    local count, window = offered(self)
    if not count then return nil end
    local now = serverNow(self)
    return {
        count = count, window = window, used = state.used,
        left = math.max(0, count - state.burnt),
        lastSlot = state.lastSlot, loadedAt = state.loadedAt,
        nextAt = now and nextDueAt(now, count, window) or nil,
        restartNeeded = state.restartNeeded, exhausted = state.burnt >= count,
    }
end

-- "3 m", "1 h 5 m": how long until `at`, rounded up and never under a minute.
local function untilText(now, at)
    local minutes = math.ceil((at - now) / 60)
    if minutes < 1 then minutes = 1 end
    local hours, rest = math.floor(minutes / 60), minutes % 60
    local unit = BBB.DurationUnitText
    if hours == 0 then return unit("minute", rest) end
    if rest == 0 then return unit("hour", hours) end
    return unit("hour", hours) .. " " .. unit("minute", rest)
end

-- The `/bbb status` slot line, or nil where no slot is offered. A slot loads only on a
-- trigger, so the row names the two that load one rather than promising a time alone.
function BBB:LiveStatusText()
    local live = self:LiveSlotState()
    if live == nil then return nil end
    if live.restartNeeded then
        return BBB.LocaleLabel("LIVE_RESTART_NEEDED",
            "Live updates from the desktop app start after you restart the game.")
    end
    if live.exhausted then
        return BBB.LocaleLabel("LIVE_SLOTS_EXHAUSTED",
            "Live updates are used up for this session; /reload resets them.")
    end
    local now = serverNow(self)
    if not now or not live.nextAt then return nil end
    local left = live.left
    local due = live.nextAt <= now
    if live.lastSlot then
        local age = self:AgeSinceText(live.loadedAt)
            or BBB.LocaleLabel("STATUS_AGE_UNKNOWN", "unknown")
        if due then
            return BBB.FormatLabel("LIVE_STATUS_DUE", "live updates: last loaded %s, %d left"
                .. " this session; the next loads when you open the auction house or the"
                .. " BootyBayBroker window (/bbb)", age, left)
        end
        return BBB.FormatLabel("LIVE_STATUS", "live updates: last loaded %s, %d left this"
            .. " session; the next in %s with the auction house or the BootyBayBroker window"
            .. " (/bbb) open", age, left, untilText(now, live.nextAt))
    end
    if due then
        return BBB.FormatLabel("LIVE_STATUS_WAITING_DUE", "live updates: none loaded yet, %d"
            .. " left this session; the first loads when you open the auction house or the"
            .. " BootyBayBroker window (/bbb)", left)
    end
    return BBB.FormatLabel("LIVE_STATUS_WAITING", "live updates: none loaded yet, %d left this"
        .. " session; the first in %s with the auction house or the BootyBayBroker window"
        .. " (/bbb) open", left, untilText(now, live.nextAt))
end
