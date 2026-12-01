-- LiveSlots.lua — lane A of the live lanes: the desktop app's newest AppData.lua in game
-- without a /reload (docs/addon-design.md decision 22). The helper keeps
-- BBB.LIVE_SLOT_COUNT LoadOnDemand copies (`BootyBayBroker_Live01`..) and refreshes the
-- slots of the previous, current and next window on every pass; this file loads the
-- previous window's slot or, once that is spent, the current window's (`floor(now /
-- window) mod count + 1`), the two every pass rewrites with its newest bytes, through
-- C_AddOns.LoadAddOn, on a trigger or on its own timer.
-- Invariants: a slot loads at most once a session (/reload resets them), so a window loads
-- at most two; the timer loads at most one a window and the triggers at most one a minute,
-- none in the login's window or in a window whose load found the empty file; never in
-- combat, never standalone, never unless APP_INFO advertises the slots; Bridge's sequence
-- floors refuse an older or placeholder slot.
local _, BBB = ...

-- A timer load that brought no newer prices holds the timer's next load this many
-- windows instead of one, so the session's slots outlast a stretch with nothing new. On
-- Retail and WoW Forever each such load in a row that landed adds as many again, up to
-- the most.
local LIVE_TIMER_BACKOFF_WINDOWS = 2
local LIVE_TIMER_BACKOFF_MOST_WINDOWS = 6

-- The least time between two trigger loads, so toggling a window cannot spend the slots.
local LIVE_TRIGGER_SPACING_SECS = 60

-- Session state, ONE table. `attempted[index]` is a slot this session has spent, empty
-- ones included (a slot the client already reports loaded is passed over, and the session
-- ends when every slot is one or the other); `spentWindow` the window (`floor(now /
-- window)`) the last spend fell in, so the timer spends one a window; `emptyWindow` the
-- window whose load last found the empty file, where triggers load nothing more (its
-- other slot is empty too until a pass lands, which leaves it the next window's
-- previous); `used` the loads that landed or were refused; `lastAt` the server instant
-- of the last such load and `triggerAt` of the last trigger spend, empty ones included
-- (the login seeds both); `loginAt` the login's, in whose window triggers load nothing
-- (the login read that window's bytes); `lastSlot` / `loadedAt` the last slot that
-- loaded; `pending` a trigger combat held; `timerDue` the server instant before which
-- the timer loads nothing (nil: a window after the last load); `quietLoads` the open
-- world's timer loads in a row that landed and brought no newer prices; `heldUntil` the
-- timer's next try after an arena or a battleground held it.
local state = {
    attempted = {}, spentWindow = nil, emptyWindow = nil, used = 0, lastAt = nil,
    triggerAt = nil, loginAt = nil, lastSlot = nil, loadedAt = nil,
    reloadNeeded = false, reloadSaid = false, exhaustedSaid = false,
    pending = nil, tickArmed = false, timerDue = nil, quietLoads = 0, heldUntil = nil,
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

-- Enable a slot for the character being played and no other. Where the client has the
-- C_AddOns namespace an enable that names no character reaches every character of the
-- account, so there it names this one by GUID, as the game's own AddOn list does, or is
-- not made; an older client's enable names the current character by default.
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

-- Retail and WoW Forever, where the timer's back-off grows; nil-safe and contained.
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

-- The first instant a trigger can load a slot: a minute after the last trigger spend and
-- past the login's window.
local function triggerDueAt(now, window)
    local due = state.triggerAt and (state.triggerAt + LIVE_TRIGGER_SPACING_SECS) or now
    due = math.max(due, now)
    local login = state.loginAt and math.floor(state.loginAt / window)
    if math.floor(due / window) == login then due = (login + 1) * window end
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

-- A slot this session can still load: not spent, and not one the client reports loaded.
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

-- The slot window `w` loads: the previous window's while unspent (a window on, it is out
-- of reach, and this one is then the previous), else its own, else nil. Never another:
-- every helper pass rewrites these two with its newest bytes, and most others hold the
-- empty file.
local function windowSlot(w, count)
    local previous, own = (w - 1) % count + 1, w % count + 1
    if unspent(previous) then return previous end
    if unspent(own) then return own end
    return nil
end

-- `due`, or the start of the first window after it with a slot to load, at most `count`
-- windows on.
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

-- The auction house or a BBB window is open: the player is reading prices there, so the
-- timer keeps every window and backs off only in the open world.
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

-- An arena or a battleground, where the timer holds a load that can outlast a frame
-- (decision 22): the client's own answer, and no API, a raise or any other kind is neither.
local function pvpInstance()
    local ok, _, kind = BBB.ClientCallAll(rawget(_G, "IsInInstance"))
    return ok and (kind == "arena" or kind == "pvp")
end

-- Load this window's slot (windowSlot; passing over one the client reports loaded spends
-- nothing) when every gate holds. Answers true and the slot's index when a slot landed
-- data, else false and one word: kill_switch, standalone, not_offered, reload_needed,
-- instance (the timer only, in an arena or a battleground: nothing is spent and it tries
-- again a window later), combat (the attempt waits for the fight to end), clockless,
-- not_due (the timer inside a window of the last load or inside its back-off, a trigger
-- inside a minute of the last trigger spend or in the login's window), spent (both of
-- this window's two slots are spent, or for the timer this window spent one already, or
-- for a trigger this window's load found the empty file: nothing is burnt), exhausted,
-- load_failed, refused (the slot was older than what the session holds) or empty (the
-- slot held nothing: its index is burnt, but it is not one of the session's loads and
-- starts no window's wait). `reason` "timer" is the lane's own timer; every other reason
-- is a trigger, which keeps only the minute between trigger spends, and the timer ignores
-- its back-off while the auction house or a BBB window is open.
function BBB:ConsumeLiveSlot(reason)
    local count, window, why = offered(self)
    if not count then return false, why end
    if state.reloadNeeded then return false, "reload_needed" end
    local timer = reason == "timer"
    -- Before the combat probe, so a fight there leaves no held load for its end.
    if timer and pvpInstance() then return false, "instance" end
    -- A client that cannot say it is in a fight has not said so ("open"), the reading
    -- Core.lua's RequestSync takes for the same probe.
    if BBB.ActionKit.inCombat("open") then
        -- A held trigger keeps its own reason: the timer's would put the back-off on it.
        if not (timer and state.pending) then state.pending = reason or "combat" end
        return false, "combat"
    end
    local now = serverNow(self)
    if not now then return false, "clockless" end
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
    -- Spent from here on, whatever the client answers: it loads a slot once.
    local priorUsed, priorAt = state.used, state.lastAt
    state.attempted[index] = true
    state.spentWindow = windowAt
    state.used = state.used + 1
    state.lastAt = now
    if not timer then state.triggerAt = now end
    -- Backed off until this load proves newer prices: an empty, refused or failed slot
    -- proves none.
    if paced then state.timerDue = now + LIVE_TIMER_BACKOFF_WINDOWS * window end
    enableHere(name)
    if type(self.BeginLiveReceive) ~= "function" then return false, "load_failed" end
    self:BeginLiveReceive()
    local okLoad, loaded, loadReason = pcall(load, name)
    -- A load the client refused or that raised lands nothing it may have run.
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

-- The timer's next load: a window after the last load, held to the back-off in the open
-- world, past the window that spent the last slot and past every window with none left.
local function timerDueAt(now, count, window)
    local due = state.lastAt and (state.lastAt + window) or now
    local backOff = not watched(BBB) and state.timerDue or nil
    if backOff and backOff > due then due = backOff end
    if math.floor(math.max(due, now) / window) == state.spentWindow then
        due = (state.spentWindow + 1) * window
    end
    return nextLoadAt(due, now, count, window)
end

-- A trigger's next load: past a window whose load found the empty file and past every
-- window with neither slot left.
local function triggerNextAt(now, count, window)
    local due = triggerDueAt(now, window)
    if math.floor(due / window) == state.emptyWindow then
        due = (state.emptyWindow + 1) * window
    end
    return nextLoadAt(due, now, count, window)
end

-- ONE timer, whatever is open: armed for the timer's next load and re-armed by its own
-- fire until the session's slots are spent, a /reload is needed or the slots stop being
-- offered. Never at less than five seconds.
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
    -- A fight's end loads what it held (OnLiveSlotCombatEnded); a raise, a client with
    -- no way to load a slot, or an arena or a battleground is not retried sooner than a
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
    -- At most a window, so a trigger load that ends the back-off is honoured within one.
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

-- Called once from Core:OnEnable. The timer and the listeners start only where slots are
-- offered; priority 38 loads before the dock paints at 40. The login counts as the first
-- consumption, for the timer's window and the triggers' minute alike.
function BBB:InitLiveSlots()
    if type(self.TakeLiveArrivals) == "function" then pcall(self.TakeLiveArrivals, self) end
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

-- What the lane has done this session, as a fresh table: the offered count and window,
-- the loads that landed (`used`) and the slots still unspent (`left`), the last slot that
-- loaded and when, the next instant a trigger can load (`nextAt`) and the timer's next
-- load (`timerAt`, nil while no timer runs, never before now: a load a fight or a failed
-- attempt held is due now, and one an arena or a battleground held is the timer's next
-- try), and the two once-per-session states. Nil where no slot is offered.
function BBB:LiveSlotState()
    local count, window = offered(self)
    if not count then return nil end
    local now = serverNow(self)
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

-- The `/bbb status` slot line, or nil where no slot is offered. It names when the timer
-- loads the next slot, back-off included; where the client runs no timer only a trigger
-- loads one, so the row names when one can and, once one can, the two that do.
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
