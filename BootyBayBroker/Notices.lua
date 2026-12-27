-- What the addon says unasked about its own state, on Retail and WoW Forever. Each line is said
-- once a session, and one line at most is said at a login.
local _, BBB = ...

local clientCall = BBB.ClientCall
local EMPTY = {}

-- The realm calls answer nothing between loading screens, so the check waits past them.
local SETTLE_DELAY = 8
-- Later than SETTLE_DELAY, so the identity's line goes first.
local LOGIN_SAY_DELAY = 12
local LANDED_SAY_DELAY = 2
local SAY_GAP = 4

-- The same limits as `HelperNotice` in Bridge.lua; change both together.
local NOTICE_TEXT_MAX = 100
local NOTICE_TEXT_FORM = "^[A-Za-z0-9 %.,:;!%?%(%)/%-%+]+$"
local NOTICE_MAX_LEAD = 30 * 24 * 60 * 60

-- The realm rule repeats a miss for up to a second, so a fault is confirmed by a second reading
-- after that.
local CONFIRM_DELAY = 1.5

-- The Dashboard asks twice a repaint; one reading serves both.
local READING_HOLD = 1

-- Never saved. `since` is when this session found a fault, `landed` whether the login's loading
-- screen has passed, `nextAt` the GetTime before which no line is scheduled, `saidAt` when the last
-- line was said. `disk` and `notices` hold what was said, and `linked` is whether the client hands
-- this addon's chat links back.
local voice = { said = false, since = nil, armed = false, confirming = false, landed = false,
    nextAt = 0, saidAt = nil, disk = {}, notices = {}, reading = nil,
    login = { offered = {}, at = nil, timed = false, over = false }, linked = false }

local function clientNow()
    local now = BBB.PlainValue(clientCall(rawget(_G, "GetTime")))
    if type(now) == "number" and now == now and now >= 0 and now < math.huge then return now end
    return nil
end

local function utter(self, speak, clock)
    local ok, text = pcall(speak)
    if not ok or type(text) ~= "string" or text == "" or type(self.Print) ~= "function" then
        return false
    end
    voice.saidAt = clock
    pcall(self.Print, self, text)
    return true
end

-- Says `speak()`'s answer, nil for nothing, at least SAY_GAP after the last line scheduled. The gap
-- is checked again at its turn, because a timer can fire late and the identity's line may be said
-- in between. Returns whether a timer took the line.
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

-- Most urgent first. One is said and the others stay owed. `budget` stands early because the next
-- logout overwrites the report it tells of.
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

-- Starts the timer for the login's turn once a line is offered; false where the turn has passed or
-- no timer runs.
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

--- Offer a line for the login's one turn; `kind` is a word of LOGIN_ORDER. `speak()` is asked only
--- where no more urgent line spoke, so it may mark its message as told. False once the turn has
--- passed, or where no timer takes it.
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

-- nil where the identity is not asked: before the build is read, and on a public-test client, which
-- keys no upload. `fresh` asks the realm rule past a miss it still holds.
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

-- The upload region is compared too, so a build or ruleset that answers again takes effect at once.
local function heldReading(self)
    local held, now = voice.reading, clientNow()
    if held and now and now >= held.at and now - held.at < READING_HOLD
        and clientCall(self.GetUploadRegionKey, self) == held.regionKey then
        return held.state
    end
    return identityReading(self)
end

-- "unresolved": no realm is known, so nothing is priced either. "partial": the realm is known, but
-- not the region, faction or name. "unconfirmed": any other known realm that keys no upload.
local function faultOf(self, state)
    if #state.missing == 0 then return nil end
    local realm, character = false, false
    for _, part in ipairs(state.missing) do
        if part == "realm" then realm = true else character = true end
    end
    if realm and clientCall(self.GetKnownRealmName, self) == nil
        and not (clientCall(self.RegionUnsettled, self) == true
            and type(clientCall(self.OwnScanKey, self)) == "string") then
        return "unresolved"
    end
    if character then return "partial" end
    return "unconfirmed"
end

-- Whether only the player's own scan prices this WoW Forever market. There nothing but the scan's
-- own key prices, whatever realm is known. In Korea and Taiwan that is so, too, while the market has
-- no name to look a delivered price up by.
local function ownScanOnly(self)
    if clientCall(self.GetGameVersion, self) ~= "forever" then return false end
    return clientCall(self.LocalSweepOnlyMarket, self) == true
        or (clientCall(self.RegionUnsettled, self) == true
            and clientCall(self.GetKnownRealmName, self) == nil)
end

-- Why the identity shuts the price lookup: "realm" where no realm is known, "character" where the
-- region is unread, or the faction where the market key carries one (all but Retail's). An unread
-- name shuts nothing, since it keys no price. Where only the own scan prices, the lookup is shut
-- unless the scan's key answers.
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

-- nil where the fault is not told. An install no desktop app has written, and a market only the own
-- scan prices, sync nothing, so there a fault is told only where it pauses prices.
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

-- The client's build as `.build.info` spells it ("1.60.1.71037"), or the part of it that reads.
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

local function sinceStamp(value, now)
    if type(value) ~= "number" or value ~= math.floor(value) or value <= 0 or value >= 2 ^ 53 then
        return nil
    end
    if type(now) == "number" and value > now then return nil end
    return value
end

-- The desktop app reads `identityHealth` from the account file. `since` is when the current run of
-- faults began, kept across sessions until a whole identity clears it.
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
    g.identityHealth = { since = since, build = build, addon = addon, state = word,
        missing = missing, confirmed = confirmed }
    return true
end

--- nil while the identity is whole or its fault is not told. Else `state` (IdentityState's realm
--- word), `fault` (faultOf's), `missing` (a fresh list of "realm", "region", "faction", "name"),
--- `prices` (pricesClosed's) and `since`, the server time the run of faults began.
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

--- The one sentence a fault is told in, or nil; `prices` is IdentityHealth's.
function BBB:IdentitySentence(fault, prices)
    local words = SENTENCE[sentenceKey(self, fault, prices)]
    if words == nil then return nil end
    return words()
end

--- Why the identity shuts the price lookup, "realm" or "character", or nil (see `pricesClosed`).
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
        -- A line that waits says the identity as it stands at its turn; one that healed meanwhile
        -- says nothing and stays owed.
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

--- Keeps the account file's record and, when `speak`, tells a fault once a session, on a second
--- reading past the realm rule's hold of a miss. Returns the fault the first reading shows.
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

-- Numeric, and false where either is not MAJOR.MINOR.PATCH.
local function versionBelow(a, b)
    local x, y = versionParts(a), versionParts(b)
    if not x or not y then return false end
    for i = 1, 3 do
        if x[i] ~= y[i] then return x[i] < y[i] end
    end
    return false
end

-- The version on disk counts too: a player who has the fixed one there is already told to /reload.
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

-- Says `speak()`'s line about `key` once a session: on the login's turn while that is still to
-- come, else `delay` seconds on. A line that a more urgent one beats at the login is not marked in
-- `heard`, so it stays owed.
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

--- Says the newer addon version the desktop app installed, then the operator's notice, each once a
--- session. Called at the login and whenever live data brings a new policy.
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
            -- tests/support/chat_lines.lua knows the notice by this colour.
            return BBB.PaletteText("token", "accent", "e8b04b",
                BBB.SafeEcho(current.text, NOTICE_TEXT_MAX))
        end)
    end
end

-- An addon manager can put the packaged placeholder back over the desktop app's AppData.lua. It is
-- told once until Bridge.lua next accepts a policy and clears `appDataReplacedSaid`, so a player
-- who removed the app hears it once.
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

BBB.VersionBelow = versionBelow

-- `news` in the account file: `told` is the version last told of, `at` when, and `read` the version
-- whose What's new was on screen. A line comes once in seven days, sooner only for something that
-- moved or left.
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

local function newsVersion(self, field)
    local version = newsCell(self, field)
    return versionParts(version) and version or nil
end

--- nil where the client does not hand this addon's links back.
function BBB:WhatsNewLink()
    if not voice.linked then return nil end
    return BBB.PaletteText("token", "accent", "e8b04b", ("|H%s|h[%s]|h"):format(NEWS_LINK,
        BBB.LocaleLabel("UI_SETTINGS_NEWS", "What's new")))
end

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

--- Whether What's new holds a line this account has not had on screen.
function BBB:WhatsNewUnread()
    local read = newsVersion(self, "read")
    if read == nil and clientCall(self.IsNewAccount, self) == true then return false end
    return clientCall(self.WhatsNew, self, nil, read) ~= nil
end

function BBB:WhatsNewSeen()
    if self:WhatsNewUnread() then keepNews(self, "read", BBB.PACKAGE_VERSION) end
end

-- The client hands every addon's link to every listener, so any other link is let pass.
local function onChatLink(self, link)
    if BBB.PlainValue(link) ~= NEWS_LINK then return end
    local shell = self.UI
    if type(shell) == "table" and type(shell.ShowSettings) == "function" then
        shell.ShowSettings("help", "news")
    end
end

-- ── The loading screens ──────────────────────────────────────────────────────

--- A whole identity is decided at once. A part missing is asked again after SETTLE_DELAY before
--- anything is said, since the realm calls answer nothing between loading screens.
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

function BBB:InitNotices()
    if type(self.AddEventListener) ~= "function" then return false end
    pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD", "OnIdentityCheckpoint")
    -- The client reports a click on an `addon:` chat link through this callback.
    local registry = rawget(_G, "EventRegistry")
    if type(registry) == "table" and type(registry.RegisterCallback) == "function" then
        voice.linked = pcall(registry.RegisterCallback, registry, "SetItemRef", onChatLink, self)
    end
    return true
end
