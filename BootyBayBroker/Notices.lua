-- Notices.lua — what the addon says unasked about its own state, on Retail and WoW Forever
-- (no other manifest lists this file): a character whose identity cannot key an upload
-- (docs/superpowers/specs/2026-11-20-identity-resilience.md § 6), what the desktop app
-- carries for a running game (§ 9): the newer addon it installed and the operator's notice,
-- the app's own AppData.lua put back as the packaged placeholder by an addon manager, and
-- what an update brought. Each is one chat line, said once a session on a turn of its own;
-- of all that is due at a login, one is said (BBB:SayAtLogin). How the identity stands is
-- also kept in the account file for the desktop app (`identityHealth`).
local _, BBB = ...

local clientCall = BBB.ClientCall
local EMPTY = {}

-- Past the loading screen, as Core.lua's login note: the realm calls answer nothing between
-- loading screens.
local SETTLE_DELAY = 8
-- At the login the desktop app's lines follow the settle's; mid-session a line waits long
-- enough to be a turn of its own.
local LOGIN_SAY_DELAY = 12
local LANDED_SAY_DELAY = 2
-- The least time between two lines this file says.
local SAY_GAP = 4

-- The notice's form, refused again here because this file is what puts it in front of the
-- player (Bridge.lua HelperNotice refuses it first), and how far past the server clock
-- its expiry may stand.
local NOTICE_TEXT_MAX = 100
local NOTICE_TEXT_FORM = "^[A-Za-z0-9 %.,:;!%?%(%)/%-%+]+$"
local NOTICE_MAX_LEAD = 30 * 24 * 60 * 60

-- A reading that finds a fault is decided on a second one this long after: the realm rule
-- answers a miss again for up to a second, so the first may predate the names answering.
local CONFIRM_DELAY = 1.5

-- How long one identity reading answers the surfaces that ask on every repaint, as the
-- realm ladder holds a miss: the Dashboard reads it twice a repaint.
local READING_HOLD = 1

-- Session state: whether the identity line was said and since when this session found a
-- fault; a settle check waiting on its timer; whether the login's loading screen has passed;
-- the GetTime before which no line of this file is scheduled, and the GetTime the last line
-- was said at; the disk versions and notice ids scheduled or said this session (nothing about
-- them is kept across sessions); the last identity reading and when it was taken; the lines
-- offered for the login's turn, the GetTime it is due (`at`), and whether it is timed and
-- over; whether the client hands this addon's chat links back.
local voice = { said = false, since = nil, armed = false, confirming = false, landed = false,
    nextAt = 0, saidAt = nil, disk = {}, notices = {}, reading = nil,
    login = { offered = {}, at = nil, timed = false, over = false }, linked = false }

local function clientNow()
    local now = BBB.PlainValue(clientCall(rawget(_G, "GetTime")))
    if type(now) == "number" and now == now and now >= 0 and now < math.huge then return now end
    return nil
end

-- Print `speak()`'s words; false where it has none.
local function utter(self, speak, clock)
    local ok, text = pcall(speak)
    if not ok or type(text) ~= "string" or text == "" or type(self.Print) ~= "function" then
        return false
    end
    voice.saidAt = clock
    pcall(self.Print, self, text)
    return true
end

-- Say `speak()`'s answer `delay` seconds on and at least SAY_GAP after the last line this
-- file scheduled, so every line is a turn of its own; at its turn it waits on until SAY_GAP
-- has passed on the clock since the last line said (a timer that fired late, or the
-- identity's line, said when it is decided). `speak` answers nil to say nothing. Answers
-- whether a timer took the line.
local function sayLater(self, delay, speak)
    local now = clientNow() or 0
    local at = math.max(now + delay, voice.nextAt)
    voice.nextAt = at + SAY_GAP
    local function say()
        local clock = clientNow() or at
        local free = voice.saidAt and voice.saidAt + SAY_GAP
        if free and clock < free and BBB.ClientAfter(free - clock, say) then
            at = free
            return
        end
        utter(self, speak, clock)
    end
    return BBB.ClientAfter(at - now, say)
end

-- ── One line at a login ──────────────────────────────────────────────────────

-- What the addon may say unasked at a login, the most urgent first. One of them is said, the
-- first with something to say; the others stay owed, to a later login or to the event that
-- says them mid-session. The saved data's report has no later turn, since the next logout
-- writes its own over it, so it goes before those that do.
local LOGIN_ORDER = { "mail", "budget", "disk", "notice", "appData", "update", "first" }

local function sayAtLogin(self)
    local login = voice.login
    login.over = true
    -- The identity's line, decided before this turn, was the login's.
    if voice.saidAt ~= nil then return end
    for _, kind in ipairs(LOGIN_ORDER) do
        local speak = login.offered[kind]
        if speak ~= nil and utter(self, speak, clientNow() or 0) then return end
    end
end

-- The login's turn, timed once a line is offered for it, as long as it is still to come;
-- whether a timer runs.
local function timeLogin(self)
    local login, now = voice.login, clientNow()
    if login.timed then return true end
    local left = now and login.at and login.at - now or LOGIN_SAY_DELAY
    if left <= 0 then
        login.over = true
        return false
    end
    login.timed = BBB.ClientAfter(left, function() sayAtLogin(self) end) == true
    return login.timed
end

--- Offer a line for the login's one turn: `kind` is a word of LOGIN_ORDER, `speak()` answers
--- the words, or nil for nothing to say. It is asked only where no more urgent line spoke, so
--- what it marks as told was told. False once the turn has passed, or where no timer takes it.
function BBB:SayAtLogin(kind, speak)
    local login = voice.login
    if login.over or type(speak) ~= "function" then return false end
    for _, known in ipairs(LOGIN_ORDER) do
        if known == kind then
            if voice.landed and not timeLogin(self) then return false end
            login.offered[kind] = speak
            return true
        end
    end
    return false
end

-- ── Identity ─────────────────────────────────────────────────────────────────

-- This session's identity, or nil where it is not asked: a build not yet read (the build's
-- own edge answers that) and a public-test client, which keys no upload by design. Read
-- anew, and held for heldReading; `fresh` asks the realm rule past a miss it holds, as
-- every reading a line is said on does.
local function identityReading(self, fresh)
    local state
    clientCall(self.GetGameVersion, self)
    if BBB.INTERFACE ~= nil and clientCall(self.IsPublicTestClient, self) ~= true then
        state = clientCall(self.IdentityState, self, fresh == true or nil)
        if type(state) ~= "table" or type(state.missing) ~= "table" then state = nil end
    end
    local now = clientNow()
    voice.reading = now and { at = now, state = state,
        regionKey = clientCall(self.GetUploadRegionKey, self) } or nil
    return state
end

-- The last reading while it is under READING_HOLD old and the upload region reads as it did
-- (a build or a ruleset that answers again heals at once), else a fresh one.
local function heldReading(self)
    local held, now = voice.reading, clientNow()
    if held and now and now >= held.at and now - held.at < READING_HOLD
        and clientCall(self.GetUploadRegionKey, self) == held.regionKey then
        return held.state
    end
    return identityReading(self)
end

-- The fault an identity shows, or nil: "unresolved" where no realm is known at all (a
-- conflict nothing established included; nothing is priced either), "partial" where the
-- realm is known and the region, faction or name is not, and "unconfirmed" for every other
-- known realm that keys no upload, whichever reading withholds it. A session that keys
-- every upload has no fault, unconfirmed or not.
local function faultOf(self, state)
    if #state.missing == 0 then return nil end
    local realm, character = false, false
    for _, part in ipairs(state.missing) do
        if part == "realm" then realm = true else character = true end
    end
    if realm and clientCall(self.GetKnownRealmName, self) == nil then return "unresolved" end
    if character then return "partial" end
    return "unconfirmed"
end

-- A WoW Forever market only the player's own scan prices: there nothing but the own scan's
-- key (ScanStore.lua OwnScanKey) keys a price, whatever realm is known.
local function ownScanOnly(self)
    return clientCall(self.GetGameVersion, self) == "forever"
        and clientCall(self.LocalSweepOnlyMarket, self) == true
end

-- Whether the identity keeps the price lookup shut, and why: "realm" where no realm is
-- known, "character" where the realm is known and the upload region is unread, or the
-- faction where the market key carries one (every house but Retail's). An unread name
-- keys no price, so it shuts none. Where only the own scan prices, the lookup is shut
-- unless its key answers: "character" where a realm is known and the faction is the part
-- unread, else "realm".
local function pricesClosed(self, state)
    local known = clientCall(self.GetKnownRealmName, self)
    if known ~= nil and #(state and state.missing or EMPTY) == 0 then return nil end
    if ownScanOnly(self) then
        if type(clientCall(self.OwnScanKey, self)) == "string" then return nil end
        for _, part in ipairs(known ~= nil and state and state.missing or {}) do
            if part == "faction" then return "character" end
        end
        return "realm"
    end
    if known == nil then return "realm" end
    for _, part in ipairs(state and state.missing or {}) do
        if part == "region" or (part == "faction" and BBB.IS_RETAIL ~= true) then
            return "character"
        end
    end
    return nil
end

local SENTENCE = {
    unresolved = function()
        return BBB.LocaleLabel("IDENTITY_CHAT_UNRESOLVED",
            "Prices and sync are paused until the game names your realm.")
    end,
    unconfirmed = function()
        return BBB.LocaleLabel("IDENTITY_CHAT_UNCONFIRMED",
            "Your realm cannot be confirmed, so sync is paused.")
    end,
    partial = function()
        return BBB.LocaleLabel("IDENTITY_CHAT_PARTIAL",
            "Sync is paused until the game gives your character's details.")
    end,
    partialPrices = function()
        return BBB.LocaleLabel("IDENTITY_CHAT_PARTIAL_PRICES",
            "Prices and sync are paused until the game gives your character's details.")
    end,
    unresolvedStandalone = function()
        return BBB.LocaleLabel("IDENTITY_CHAT_UNRESOLVED_STANDALONE",
            "Prices are paused until the game names your realm.")
    end,
    partialPricesStandalone = function()
        return BBB.LocaleLabel("IDENTITY_CHAT_PARTIAL_PRICES_STANDALONE",
            "Prices are paused until the game gives your character's details.")
    end,
}

-- The sentence key for a fault, or nil where it is told nowhere: a character read in part
-- whose prices are shut too says so, and an install no desktop app has written, like a
-- market only the player's own scan prices, syncs nothing, so there a fault is told only
-- where it pauses prices.
local function sentenceKey(self, fault, closed)
    if clientCall(self.IsStandalone, self) == true
        or clientCall(self.LocalSweepOnlyMarket, self) == true then
        if closed == nil then return nil end
        if fault == "unresolved" or closed == "realm" then return "unresolvedStandalone" end
        return "partialPricesStandalone"
    end
    if fault == "partial" and closed ~= nil then return "partialPrices" end
    return fault
end

-- The client's build as `.build.info` spells it ("1.60.1.71037"), or what of it reads.
local function buildText()
    local ok, version, build = BBB.ClientCallAll(rawget(_G, "GetBuildInfo"))
    if not ok then return nil end
    local function part(v)
        v = BBB.PlainValue(v)
        if type(v) == "number" then v = tostring(v) end
        if type(v) == "string" and #v <= 16 and v:find("^%d[%d%.]*$") then return v end
        return nil
    end
    version, build = part(version), part(build)
    if version and build then return version .. "." .. build end
    return build or version
end

local function accountGlobal(self)
    local ok, g = pcall(function() return self.db.global end)
    if ok and type(g) == "table" then return g end
    return nil
end

-- A kept `since` fit to carry: a whole second of the server clock, not after `now`.
local function sinceStamp(value, now)
    if type(value) ~= "number" or value ~= math.floor(value) or value <= 0 or value >= 2 ^ 53 then
        return nil
    end
    if type(now) == "number" and value > now then return nil end
    return value
end

-- The account file's record for the desktop app, rewritten when the state, the missing
-- parts, the build or the addon changes: `since` is where the current run of faults began,
-- kept across sessions until a whole identity clears it.
local function recordHealth(self, state, fault)
    local g = accountGlobal(self)
    if not g then return false end
    local held = g.identityHealth
    if type(held) ~= "table" then held = nil end
    local missing = fault and table.concat(state.missing, ",") or nil
    local word = type(state.realm) == "string" and state.realm or nil
    local build, addon = buildText(), BBB.PACKAGE_VERSION
    local confirmed = state.confirmed == true
    local now = clientCall(self.ServerNow, self)
    local kept = held and held.missing ~= nil and sinceStamp(held.since, now) or nil
    if held and held.state == word and held.missing == missing and held.build == build
        and held.addon == addon and held.confirmed == confirmed
        and (fault == nil or kept ~= nil) then
        return false
    end
    local since = nil
    if fault then since = kept or now end
    g.identityHealth = { at = now, since = since, build = build, addon = addon, state = word,
        missing = missing, confirmed = confirmed }
    return true
end

--- How this session's identity stands while a part of it cannot key an upload, or nil (also
--- where no surface tells it: on an install no desktop app has written, and on a market only
--- the player's own scan prices, a fault that pauses no price): `state` (IdentityState's
--- realm word), `fault` ("unresolved", "unconfirmed" or "partial"), `missing` (a fresh
--- list of "realm", "region", "faction", "name"), `prices` ("realm" or "character" where
--- the identity shuts the price lookup too, else nil) and `since` (when the run began, as
--- the account file keeps it, else when this session first found it).
function BBB:IdentityHealth()
    local state = heldReading(self)
    if state == nil then return nil end
    local fault = faultOf(self, state)
    if fault == nil then return nil end
    local prices = pricesClosed(self, state)
    if sentenceKey(self, fault, prices) == nil then return nil end
    if voice.since == nil then voice.since = clientCall(self.ServerNow, self) end
    local since = voice.since
    local g = accountGlobal(self)
    local held = g and g.identityHealth
    local kept = type(held) == "table" and held.missing ~= nil
        and sinceStamp(held.since, clientCall(self.ServerNow, self)) or nil
    if kept and (since == nil or kept < since) then since = kept end
    local missing = {}
    for i, part in ipairs(state.missing) do missing[i] = part end
    return { state = state.realm, fault = fault, missing = missing, prices = prices,
        since = since }
end

--- The one sentence a fault is told in (the chat line, and the Dashboard's hover), or nil;
--- `prices` is IdentityHealth's, for a character read in part whose prices are shut too.
function BBB:IdentitySentence(fault, prices)
    local words = SENTENCE[sentenceKey(self, fault, prices)]
    if words == nil then return nil end
    return words()
end

--- Whether this character's identity keeps the price lookup shut: "realm" (no realm is
--- known), "character" (the realm is known and the region, or the faction a market key
--- carries, is not), or nil; where only the own scan prices, as pricesClosed reads it. Not asked of a build not yet read or a
--- public-test client.
function BBB:IdentityFiguresShut()
    if clientCall(self.GetKnownRealmName, self) == nil and not ownScanOnly(self) then
        return "realm"
    end
    local state = heldReading(self)
    if state == nil then return nil end
    return pricesClosed(self, state)
end

local function decideIdentity(self, speak)
    local state = identityReading(self, true)
    if state == nil then return nil end
    local fault = faultOf(self, state)
    local changed = recordHealth(self, state, fault)
    if fault and voice.since == nil then voice.since = clientCall(self.ServerNow, self) end
    local words = fault and SENTENCE[sentenceKey(self, fault, pricesClosed(self, state))]
    if words and speak == true and not voice.said then
        voice.said = true
        local now = clientNow()
        local wait = now and voice.saidAt and voice.saidAt + SAY_GAP - now
        -- A line that waits its turn says the identity as it stands then; one that healed
        -- meanwhile says nothing and leaves the line owed. One no timer takes is said now.
        local queued = type(wait) == "number" and wait > 0 and sayLater(self, wait, function()
            local fresh = identityReading(self, true)
            local again = fresh and faultOf(self, fresh)
            local later = again and SENTENCE[sentenceKey(self, again, pricesClosed(self, fresh))]
            if not later then
                voice.said = false
                return nil
            end
            return later()
        end)
        if not queued then
            if now then
                voice.saidAt = now
                voice.nextAt = math.max(voice.nextAt, now + SAY_GAP)
            end
            if type(self.Print) == "function" then pcall(self.Print, self, words()) end
        end
    end
    if changed and speak == true then
        local shell = self.UI
        if type(shell) == "table" and type(shell.RepaintOpenSection) == "function" then
            pcall(shell.RepaintOpenSection)
        end
    end
    return fault
end

--- The decision point: past each loading screen, and at the realm edge (Core.lua
--- OnRealmEdge). Keeps the account file's record and, when `speak` and a part of the
--- identity cannot key an upload, says so once a session, on a reading taken past the
--- realm rule's hold of a miss. Answers the fault the reading in hand shows.
function BBB:CheckIdentity(speak)
    if speak ~= true then return decideIdentity(self, false) end
    local state = identityReading(self, true)
    if state == nil then return nil end
    local fault = faultOf(self, state)
    if fault == nil or voice.said then return decideIdentity(self, true) end
    if voice.confirming then return fault end
    voice.confirming = true
    local armed = BBB.ClientAfter(CONFIRM_DELAY, function()
        voice.confirming = false
        decideIdentity(self, true)
    end)
    if armed then return fault end
    voice.confirming = false
    return decideIdentity(self, true)
end

-- ── What the desktop app carries ─────────────────────────────────────────────

local function versionParts(v)
    if type(v) ~= "string" or #v > 32 then return nil end
    local a, b, c = v:match("^(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil end
    return { tonumber(a), tonumber(b), tonumber(c) }
end

-- Whether MAJOR.MINOR.PATCH `a` is numerically below `b`; false where either is no version.
local function versionBelow(a, b)
    local x, y = versionParts(a), versionParts(b)
    if not x or not y then return false end
    for i = 1, 3 do
        if x[i] ~= y[i] then return x[i] < y[i] end
    end
    return false
end

-- Whether a notice may be said now: its form whole, the server clock before its expiry,
-- and this release and the one on disk below the one it is meant until (the installed
-- line already tells a player with that one on disk to /reload).
local function noticeSayable(self, notice)
    if type(notice) ~= "table" or type(notice.id) ~= "string" then return false end
    local text = notice.text
    if type(text) ~= "string" or #text < 1 or #text > NOTICE_TEXT_MAX
        or not text:find(NOTICE_TEXT_FORM) or type(BBB.NoticeTextSayable) ~= "function"
        or not BBB.NoticeTextSayable(text) then
        return false
    end
    local now = clientCall(self.ServerNow, self)
    if type(now) ~= "number" or type(notice.expiresAt) ~= "number"
        or now >= notice.expiresAt or notice.expiresAt > now + NOTICE_MAX_LEAD then
        return false
    end
    local untilVersion = notice.untilAddonVersion
    if untilVersion ~= nil then
        if not versionBelow(BBB.PACKAGE_VERSION, untilVersion) then return false end
        local disk = clientCall(self.HelperAddonOnDisk, self)
        if versionParts(disk) and not versionBelow(disk, untilVersion) then return false end
    end
    return true
end

-- Say `speak()`'s line about `key` once a session, `heard` holding the keys said: on the
-- login's turn while that is still to come, where a more urgent line leaves it unsaid, else
-- `delay` seconds on, on a turn of its own.
local function sayOnce(self, kind, delay, heard, key, speak)
    local function once()
        local text = speak()
        heard[key] = text ~= nil or nil
        return text
    end
    if self:SayAtLogin(kind, once) then return end
    heard[key] = true
    sayLater(self, delay, once)
end

--- Say what the desktop app carries for a running game, each once a session: the addon
--- version it installed where that is newer than this one, then the operator's notice. At the
--- login and whenever a live slot lands a policy (Bridge.lua LiveResettle); `delay` defaults
--- to the mid-session wait.
function BBB:SayHelperNotices(delay)
    if not voice.landed then return end
    delay = tonumber(delay) or LANDED_SAY_DELAY
    local disk = clientCall(self.HelperAddonOnDisk, self)
    if type(disk) == "string" and not voice.disk[disk] and versionBelow(BBB.PACKAGE_VERSION, disk) then
        sayOnce(self, "disk", delay, voice.disk, disk, function()
            if clientCall(self.HelperAddonOnDisk, self) ~= disk then return nil end
            return BBB.FormatLabel("NOTICE_ADDON_ON_DISK",
                "Version %s is installed. Type /reload to load it.", disk)
        end)
    end
    local notice = clientCall(self.HelperNotice, self)
    if noticeSayable(self, notice) and not voice.notices[notice.id] then
        local id = notice.id
        sayOnce(self, "notice", delay, voice.notices, id, function()
            local current = clientCall(self.HelperNotice, self)
            if type(current) ~= "table" or current.id ~= id or not noticeSayable(self, current) then
                return nil
            end
            -- In the addon's own ink: the chat list knows the line by it.
            return BBB.PaletteText("token", "accent", "e8b04b",
                BBB.SafeEcho(current.text, NOTICE_TEXT_MAX))
        end)
    end
end

-- The desktop app's own AppData.lua put back as the packaged placeholder (Bridge.lua
-- AppDataReplaced): said once until a policy is next accepted (Bridge.lua appInfoAccepted
-- clears the account file's `appDataReplacedSaid`), at the login, so a player who removed
-- the desktop app hears it once.
local function offerAppDataReplaced(self)
    if clientCall(self.AppDataReplaced, self) ~= true then return end
    local g = accountGlobal(self)
    if g and g.appDataReplacedSaid == true then return end
    self:SayAtLogin("appData", function()
        if clientCall(self.AppDataReplaced, self) ~= true then return nil end
        local held = accountGlobal(self)
        if held then held.appDataReplacedSaid = true end
        return BBB.LocaleLabel("NOTICE_APPDATA_REPLACED",
            "The desktop app's settings file was replaced. Open the app; /reload after its next"
            .. " sync.")
    end)
end

-- ── After an update ──────────────────────────────────────────────────────────

--- Whether MAJOR.MINOR.PATCH `a` is numerically below `b` (Core.lua's WhatsNew asks).
BBB.VersionBelow = versionBelow

-- The account file's `news`: the version last told of (`told`) and when (`at`), and the one
-- whose What's new was on screen (`read`). A file from before it holds none and is owed the
-- line. A line comes once in seven days, sooner only for something that moved or left.
local NEWS_EVERY = 7 * 24 * 60 * 60
local NEWS_LINK = "addon:BootyBayBroker:news"

local function newsCell(self, field)
    local g = accountGlobal(self)
    local held = g and g.news
    return type(held) == "table" and held[field] or nil
end

local function keepNews(self, field, value)
    local g = accountGlobal(self)
    if not g then return end
    if type(g.news) ~= "table" then g.news = {} end
    g.news[field] = value
end

-- The version told of or read, or nil where the cell names none.
local function newsVersion(self, field)
    local version = newsCell(self, field)
    return versionParts(version) and version or nil
end

--- The press on What's new as a chat line carries it; nil where the client hands no link of
--- this addon's back.
function BBB:WhatsNewLink()
    if not voice.linked then return nil end
    return BBB.PaletteText("token", "accent", "e8b04b", ("|H%s|h[%s]|h"):format(NEWS_LINK,
        BBB.LocaleLabel("UI_SETTINGS_NEWS", "What's new")))
end

-- Whether an update is to be told of now, and the server's time.
local function updateDue(self)
    local since, read = newsVersion(self, "told"), newsVersion(self, "read")
    if since == nil or (read ~= nil and versionBelow(since, read)) then since = read end
    local version, _, _, moved = self:WhatsNew(nil, since)
    if version == nil then return false end
    local now, at = clientCall(self.ServerNow, self), tonumber(newsCell(self, "at"))
    if not moved and at ~= nil and type(now) == "number" and now >= at and now - at < NEWS_EVERY then
        return false
    end
    return true, now
end

local function updateLine(self)
    local due, now = updateDue(self)
    if not due then return nil end
    keepNews(self, "told", BBB.PACKAGE_VERSION)
    keepNews(self, "at", now)
    return BBB.FormatLabel("NOTICE_UPDATED", "Updated to %s. %s", BBB.PACKAGE_VERSION,
        self:WhatsNewLink())
end

local function offerUpdate(self)
    -- Nothing changed for a new player, nor for one whose file the client refused to load.
    if newsCell(self, "told") == nil and (clientCall(self.IsNewAccount, self) == true
        or clientCall(self.SavedVariablesWasTooLarge, self) == true) then
        keepNews(self, "told", BBB.PACKAGE_VERSION)
        keepNews(self, "read", BBB.PACKAGE_VERSION)
    elseif clientCall(self.Preference, self, "chat.news") == false then
        -- Switched back on later, it tells of the next update.
        keepNews(self, "told", BBB.PACKAGE_VERSION)
    elseif voice.linked and clientCall(updateDue, self) == true then
        self:SayAtLogin("update", function() return updateLine(self) end)
    end
end

--- Whether What's new holds a line this account has not had on screen (the footer's dot).
function BBB:WhatsNewUnread()
    local read = newsVersion(self, "read")
    if read == nil and clientCall(self.IsNewAccount, self) == true then return false end
    return clientCall(self.WhatsNew, self, nil, read) ~= nil
end

--- What's new was on screen.
function BBB:WhatsNewSeen()
    if self:WhatsNewUnread() then keepNews(self, "read", BBB.PACKAGE_VERSION) end
end

-- The press on the line, which the client hands to every addon that listens: our own link
-- opens the page, and another addon's is let pass.
local function onChatLink(self, link)
    if BBB.PlainValue(link) ~= NEWS_LINK then return end
    local shell = self.UI
    if type(shell) == "table" and type(shell.ShowSettings) == "function" then
        shell.ShowSettings("help", "news")
    end
end

-- ── The loading screens ──────────────────────────────────────────────────────

--- On the PLAYER_ENTERING_WORLD fan-out: the decision point once the world has loaded, and at
--- the first the login's lines from the desktop app. A whole identity is decided at once; a
--- part missing is asked again past the loading screen's settling (one check waiting at a
--- time) before anything is said, since the realm calls answer nothing between screens.
function BBB:OnIdentityCheckpoint()
    local state = identityReading(self, true)
    if state ~= nil and faultOf(self, state) == nil then
        self:CheckIdentity(true)
    elseif state ~= nil and not voice.armed then
        voice.armed = true
        local armed = BBB.ClientAfter(SETTLE_DELAY, function()
            voice.armed = false
            self:CheckIdentity(true)
        end)
        if not armed then voice.armed = false end
    end
    if not voice.landed then
        voice.landed = true
        local now = clientNow()
        voice.login.at = now and now + LOGIN_SAY_DELAY
        -- A line offered before the loading screen passed takes this turn too.
        if next(voice.login.offered) ~= nil then timeLogin(self) end
        offerAppDataReplaced(self)
        self:SayHelperNotices(LOGIN_SAY_DELAY)
        offerUpdate(self)
    end
end

--- Called from Core:OnEnable.
function BBB:InitNotices()
    if type(self.AddEventListener) ~= "function" then return false end
    pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD", "OnIdentityCheckpoint")
    -- A clicked chat link of the `addon` type (Blizzard's ItemRefHandlersShared.lua).
    local registry = rawget(_G, "EventRegistry")
    if type(registry) == "table" and type(registry.RegisterCallback) == "function" then
        voice.linked = pcall(registry.RegisterCallback, registry, "SetItemRef", onChatLink, self)
    end
    return true
end
