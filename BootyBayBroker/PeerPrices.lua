-- PeerPrices.lua — lane B of the live lanes: auction prices from a guildmate's or
-- groupmate's own scan over addon messages (prefix "BBBPeer": want W, offer O, take T,
-- busy B, data D as pack v1 kind 2, missing M), with no /reload, desktop app or website
-- (docs/addon-design.md decision 23 has the protocol and its pacing).
-- Invariants: a message counts only from a guildmate or a member of the player's home
-- party or raid at receipt, and the receiver re-checks every claim (key, game version,
-- stamp, bounds, trailer).
-- Received prices live in db.global.peerPrices alone: never an export, scan store, scan
-- record or upload lane, never a collector signal, never offered onward.
-- BBB:OpenPeerPrices is the fourth source in Bridge's arbitration, closed past
-- PEER_PRICE_WINDOW_SECONDS on every edition; offers read only ScanSnapshotForPeers.
local _, BBB = ...

local PREFIX = "BBBPeer"
local PEER_ASK_INTERVAL_SECONDS = 600
local PEER_MIN_GAIN_SECONDS = 300
local PEER_OFFER_WAIT_SECONDS = 4
local PEER_PART_BYTES = 230
-- About 750 bytes a second with the header, under the client's sustained addon-message
-- budget, so a long transfer is not throttled into the ground.
local PEER_PARTS_PER_SECOND = 3
local PEER_PART_TIMEOUT_SECONDS = 20
-- A taker abandons a transfer still incomplete this long past the pace its part count
-- implies, so duplicates or a dribble cannot hold the one receiving slot forever.
local PEER_DEADLINE_SLACK_SECONDS = 30
-- A third of the offerer's pace: a transfer that falls more than the slack behind it can
-- no longer finish by its deadline at the offerer's pace.
local PEER_MIN_PARTS_PER_SECOND = 1
-- After a throttled part the offerer sends one a second for this many parts.
local PEER_SLOW_PARTS = 5
local PEER_MAX_THROTTLES = 6
local PEER_ROSTER_WAIT_SECONDS = 5
-- How long after the first loading screen the login ask may still go out: the realm, the
-- guild and the roster each arrive in their own time, and an ask past this is no login's.
local PEER_LOGIN_ASK_SECONDS = 120
local PEER_ROSTER_STALE_SECONDS = 60
local PEER_COMBAT_POLL_SECONDS = 1
local PEER_MAX_ROSTER = 2000
local PEER_MAX_GROUP = 40
-- TAKEs one ask may lead to, whoever offered: what a want can cost this client in
-- whispers and chat lines, however many senders fail it.
local PEER_MAX_TAKES_PER_ASK = 16
-- A transfer the player asked for that will take at least this long at the pace above
-- says so when its first part lands; a shorter one ends before the silence is noticed.
local PEER_GETTING_MIN_SECONDS = 10
-- About 184 KB on the wire, past the largest Forever sweep (20,000 items at a few bytes
-- each) and four and a half minutes at the pace above: anything longer is refused as
-- oversize.
local PEER_MAX_PARTS = 800
local PEER_KEEP_MARKETS = 2
local PEER_MAX_OFFERS = 16
local PEER_MAX_PENDING_WANTS = 16
local PEER_MAX_MESSAGE_BYTES = 255
local PEER_MAX_KEY_BYTES = 120
local PEER_MAX_NAME_BYTES = 48
local PEER_PACKED_PAIRS = 2000
-- A taker that has heard no new part this long asks for the parts it lacks (M), at most
-- PEER_MAX_MISSING_ASKS times and, after the first, only once new parts came since the last;
-- each ask moves its deadline by the parts it names at the pace above plus the grace.
local PEER_MISSING_QUIET_SECONDS = 5
local PEER_MAX_MISSING_ASKS = 3
local PEER_MISSING_GRACE_SECONDS = 10
-- How long an offerer keeps a finished transfer to resend the parts its taker asks for.
local PEER_LINGER_SECONDS = 20
-- While the client holds addon messages back, a part or an ask is tried again this often.
local PEER_LOCKDOWN_RETRY_SECONDS = 1
-- The client's "No player named" line is hidden only for a name the lane whispered and the
-- player did not within this many seconds.
local PEER_GONE_LINE_SECONDS = 10
local PEER_MAX_COUNT = 10000
local COUNTS = "peerTransfers"
-- A window is a ceiling here, not just a default: AppData.lua runs after this file and
-- may lower the published value, never lift it past three hours.
local PEER_WINDOW_CEILING = 3 * 60 * 60
local PEER_MAX_COPPER = 10 ^ 12
local MAX_SAFE = 2 ^ 53
local STORE = "peerPrices"
local TOGGLE = "peerPricesEnabled"

-- The words `/bbb peers` understands, read by Core's slash ladder at call time.
BBB.PEER_SLASH_WORDS = { [""] = true, on = true, off = true, ask = true }

local lane = {
    live = false,
    lastAskAt = nil,
    askedKey = nil,
    manualAsk = false,
    collecting = nil,
    receiving = nil,
    sending = nil,
    prepared = nil,
    -- A finished transfer kept PEER_LINGER_SECONDS for its taker's missing-part ask.
    lingering = nil,
    -- When the lane's last whisper to each name went out, and when the player last did
    -- something that can name an offline player (notePlayerAct).
    whispered = {},
    playerActedAt = nil,
    chatWired = false,
    offeredTo = {},
    offeredStamp = {},
    -- When each sender was last taken from, whatever came of it: a failed or busy take
    -- spends the sender's interval as a finished one does.
    takenFrom = {},
    takes = 0,
    pendingWants = {},
    recentSends = {},
    nextId = nil,
    rosterAsk = nil,
    -- The login ask: nil before the first loading screen, the frame time it lapses at
    -- while it waits to be made, false once made or lapsed.
    loginDue = nil,
    hooked = false,
    listening = false,
    -- The once-a-session line that this client is sending its scan has been printed.
    sendSaid = false,
}

-- The decoded peer snapshot for one market, rebuilt whenever the stored envelope is not
-- the table it was built from.
local held = { key = nil, envelope = nil, map = nil, at = nil, from = nil }
local poolEligible = false

-- ── Small readers ───────────────────────────────────────────────────────────

local function validStamp(at)
    return type(at) == "number" and at == at and at > 0 and at < MAX_SAFE
        and at == math.floor(at)
end

local function serverNow(self)
    local ok, now = pcall(self.ServerNow, self)
    if ok and type(now) == "number" and now == now and now > 0 then return now end
    return nil
end

local function frameNow()
    local t = BBB.ClientCall(rawget(_G, "GetTime"))
    if type(t) == "number" and t == t then return t end
    return 0
end

local function liveVersion(self)
    local ok, version = pcall(self.GetGameVersion, self)
    if ok and type(version) == "string" then return version end
    return nil
end

local function peerWindow()
    local v = BBB.StoredBound(BBB.PEER_PRICE_WINDOW_SECONDS, PEER_WINDOW_CEILING)
    if type(v) ~= "number" or v ~= v then v = PEER_WINDOW_CEILING end
    if v > PEER_WINDOW_CEILING then v = PEER_WINDOW_CEILING end
    local horizon = BBB.PriceWindowMaxSeconds and BBB.PriceWindowMaxSeconds()
    if type(horizon) == "number" and horizon == horizon and horizon < v then v = horizon end
    return v
end

local function callTrue(name)
    return BBB.ClientCall(rawget(_G, name)) and true or false
end

local function say(self, text)
    if type(self.Print) == "function" then pcall(self.Print, self, text) end
end

-- A line nobody typed for (a scan shared, or one arriving from a round the player did
-- not ask for) is said only while the player's Settings switch lets it
-- (Core.lua's `chat` profile cell); off only on a stored `false`. What `/bbb peers` says
-- in answer always is.
local function unaskedSaid(self, text)
    local ok, chat = pcall(self.ProfileTable, self, "chat")
    if ok and type(chat) == "table" and chat.peers == false then return false end
    say(self, text)
    return true
end

local function enumMember(enumName, member)
    local enum = rawget(_G, "Enum")
    if type(enum) ~= "table" then return nil end
    local ok, value = pcall(function() return enum[enumName][member] end)
    if ok then return value end
    return nil
end

-- Scanner's own accessor: a copy of the open snapshot, its stamp, the market key and
-- the game version its envelope names. `stampOnly` skips the copy.
local function snapshotFor(self, stampOnly)
    local read = self.ScanSnapshotForPeers
    if type(read) ~= "function" then return nil end
    local ok, map, at, key, version = pcall(read, self, stampOnly)
    if not ok then return nil end
    return map, at, key, version
end

local function marketKey(self)
    local _, _, key = snapshotFor(self, true)
    if type(key) ~= "string" or key == "" or #key > PEER_MAX_KEY_BYTES then return nil end
    return key
end

-- Can this client take part at all: a scanner is loaded and this is not Retail.
local function capable(self)
    if type(self.ScanSnapshotForPeers) ~= "function" then return false end
    local version = liveVersion(self)
    return version ~= nil and version ~= "retail"
end

-- Named readers for the contained indexes below: every price read reaches them through
-- OpenPeerPrices, so they build no closure per call.
local function readGlobal(self) return self.db.global end
local function readField(t, k) return t[k] end

local function globalSection(self)
    local ok, global = pcall(readGlobal, self)
    if ok and type(global) == "table" then return global end
    return nil
end

-- The player's switch, on unless they said off. Unreadable is off.
local function toggledOn(self)
    local global = globalSection(self)
    if not global then return false end
    local ok, value = pcall(readField, global, TOGGLE)
    return ok and value ~= false
end

-- The peer lane opens only where a price pool exists: an own-sweep market
-- (LocalSweepOnlyMarket), whose scan-fresh source opens without one, shares and takes no
-- peer prices. Memoized on success only.
local function poolOpen(self)
    if poolEligible then return true end
    local ok, pool = pcall(self.HasPricePool, self)
    if ok and pool then poolEligible = true end
    return poolEligible
end

local function laneOpen(self)
    return self.IN_GAME_PRICE_DELIVERY_ENABLED and lane.live and capable(self)
        and toggledOn(self) and poolOpen(self) or false
end

-- ── Names and trust ─────────────────────────────────────────────────────────

local function playerRealm()
    return BBB:GetUploadRealmName()
end

-- The sender's name without its realm when the realm is this character's own.
local function shortName(sender)
    local ambiguate = rawget(_G, "Ambiguate")
    if type(ambiguate) == "function" then
        local ok, name = pcall(ambiguate, sender, "none")
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    local name, realm = sender:match("^([^%-]+)%-(.+)$")
    if name and realm == playerRealm() then return name end
    return sender
end

local function fullName(sender)
    if sender:match("^.+%-[^%-]+$") then return sender end
    local realm = playerRealm()
    if realm then return sender .. "-" .. realm end
    return sender
end

local function displayName(sender)
    return BBB.SafeEcho(shortName(sender), PEER_MAX_NAME_BYTES)
end

-- A spelling as the character's own name and its realm, nil when it names none. No
-- character name holds a hyphen, a WoW Forever first and last name included, while a
-- realm may ("Azjol-Nerub"), so the first hyphen ends the name.
local function splitName(spelled)
    local name, realm = spelled:match("^([^%-]+)%-(.+)$")
    if name then return name, realm end
    return spelled, nil
end

local function realmKey(realm)
    if type(realm) ~= "string" or realm == "" then return nil end
    return (realm:gsub("[%s%-]", ""))
end

local function onForever(self)
    return liveVersion(self) == "forever"
end

-- Whom the lane whispers and keys a peer by. WoW Forever refuses a whisper to "First
-- Last-Realm" and a full name is unique in a region, so there it is the name alone.
local function peerName(self, sender)
    if not onForever(self) then return sender end
    return (splitName(sender))
end

-- An unreadable own name answers true: a message that cannot be told apart from our
-- own is not one to act on.
local function isSelf(self, sender)
    local ok, me = pcall(self.GetPlayerName, self)
    if not ok or type(me) ~= "string" or me == "" then return true end
    if sender == me or shortName(sender) == me then return true end
    if onForever(self) and splitName(sender) == me then return true end
    local realm = playerRealm()
    return realm ~= nil and sender == me .. "-" .. realm
end

-- The guild's names as GetGuildRosterInfo spells them, so a whisper from outside the
-- guild is refused without walking the roster. The first trust check after
-- GUILD_ROSTER_UPDATE rebuilds it, as does one past PEER_ROSTER_STALE_SECONDS. `named`
-- holds each name without its realm, `bare` those listed with none and `keyed` the name
-- with its realm's key, for WoW Forever's match.
local guildNames = { index = nil, builtAt = 0, dirty = true }
local NO_NAMES = { set = {}, named = {}, bare = {}, keyed = {} }

local function guildIndex()
    local now = frameNow()
    if guildNames.index and not guildNames.dirty
        and now - guildNames.builtAt < PEER_ROSTER_STALE_SECONDS then
        return guildNames.index
    end
    local count = tonumber(BBB.ClientCall(rawget(_G, "GetNumGuildMembers")))
    local roster = rawget(_G, "GetGuildRosterInfo")
    -- An empty cache is a roster still on its way, so nothing is kept until it lands.
    if not count or count < 1 or type(roster) ~= "function" then return NO_NAMES end
    if count > PEER_MAX_ROSTER then count = PEER_MAX_ROSTER end
    local index = { set = {}, named = {}, bare = {}, keyed = {} }
    for i = 1, count do
        local ok, spelled = pcall(roster, i)
        if ok and type(spelled) == "string" and spelled ~= "" then
            index.set[spelled] = true
            local name, realm = splitName(spelled)
            index.named[name] = true
            local key = realmKey(realm)
            if key then index.keyed[name .. "-" .. key] = true else index.bare[name] = true end
        end
    end
    guildNames.index, guildNames.builtAt, guildNames.dirty = index, now, false
    return index
end

-- On WoW Forever a sender matches by sameCharacter's rule, as the group check does: the
-- name decides where either side names no realm.
local function inGuild(self, sender)
    if not callTrue("IsInGuild") then return false end
    local index = guildIndex()
    local set = index.set
    if set[sender] or set[fullName(sender)] or set[shortName(sender)] then return true end
    if not onForever(self) then return false end
    local name, realm = splitName(sender)
    if not index.named[name] then return false end
    local key = realmKey(realm)
    return key == nil or index.bare[name] == true or index.keyed[name .. "-" .. key] == true
end

-- LE_PARTY_CATEGORY_HOME is a group the player made or joined; ..._INSTANCE is one the
-- game formed for a Dungeon Finder, raid finder or battleground queue, and while it
-- exists the party and raid unit tokens read it. A client that names neither has no
-- instance group, so its one group is home.
local HOME_GROUP, INSTANCE_GROUP = "LE_PARTY_CATEGORY_HOME", "LE_PARTY_CATEGORY_INSTANCE"

local function groupCategory(name)
    local value = rawget(_G, name)
    if type(value) == "number" then return value end
    return nil
end

local function inGroupOf(name)
    local category = groupCategory(name)
    if category == nil then return name == HOME_GROUP and callTrue("IsInGroup") end
    return BBB.ClientCall(rawget(_G, "IsInGroup"), category) and true or false
end

local function surnameSeparator()
    local constants = rawget(_G, "Constants")
    local consts = type(constants) == "table"
        and rawget(constants, "CharacterNameSeparatorConsts") or nil
    local separator = type(consts) == "table"
        and rawget(consts, "CHARACTERNAME_SURNAME_SEPARATOR") or nil
    if type(separator) ~= "string" or separator == "" then return " " end
    return separator
end

-- One group member as `name, realm`, read off its unit token. WoW Forever answers a
-- first and a last name, in two returns or already joined, and no realm; every other
-- client answers a name and its realm, nil or empty for the player's own.
local function unitMember(unit, forever)
    local ok, name, second = BBB.ClientCallAll(rawget(_G, "UnitName"), unit)
    if not ok or type(name) ~= "string" or name == "" or name == rawget(_G, "UNKNOWNOBJECT") then
        return nil
    end
    local named = type(second) == "string" and second ~= ""
    if not forever then return name, named and second or nil end
    if named then
        local suffix = surnameSeparator() .. second
        if #name < #suffix or name:sub(-#suffix) ~= suffix then name = name .. suffix end
    end
    return splitName(name)
end

-- A realm left unsaid is the player's own; on WoW Forever, whose unit reads carry a
-- surname where other clients carry the realm, the name alone decides.
local function sameCharacter(senderName, senderRealm, name, realm, forever)
    if name ~= senderName then return false end
    if forever and (realm == nil or senderRealm == nil) then return true end
    local own = realmKey(playerRealm())
    local theirs, listed = realmKey(senderRealm) or own, realmKey(realm) or own
    return theirs ~= nil and theirs == listed
end

-- Whether the sender is in the player's HOME party or raid, matched against the names
-- the roster reads. A member of an instance group was seated by a queue and is not
-- trusted, and the sender's string never reaches a unit API, which would read a name
-- such as "Target" as a unit token.
local function inHomeGroup(self, sender)
    if not inGroupOf(HOME_GROUP) then return false end
    local senderName, senderRealm = splitName(sender)
    local forever = onForever(self)
    if inGroupOf(INSTANCE_GROUP) then
        local ok, names = BBB.ClientCallAll(rawget(_G, "GetHomePartyInfo"))
        if not ok or type(names) ~= "table" then return false end
        for i = 1, math.min(#names, PEER_MAX_GROUP) do
            local entry = names[i]
            if type(entry) == "string" and entry ~= "" then
                local name, realm = splitName(entry)
                if sameCharacter(senderName, senderRealm, name, realm, forever) then return true end
            end
        end
        return false
    end
    local prefix, count = "party", 4
    if callTrue("IsInRaid") then
        prefix = "raid"
        count = tonumber(BBB.ClientCall(rawget(_G, "GetNumGroupMembers"))) or PEER_MAX_GROUP
        if count > PEER_MAX_GROUP then count = PEER_MAX_GROUP end
    end
    for i = 1, count do
        local name, realm = unitMember(prefix .. i, forever)
        if name and sameCharacter(senderName, senderRealm, name, realm, forever) then
            return true
        end
    end
    return false
end

local function trusted(self, sender)
    if type(sender) ~= "string" or sender == "" or #sender > 96 then return false end
    if isSelf(self, sender) then return false end
    return inGuild(self, sender) or inHomeGroup(self, sender)
end

-- Ask the server for the guild roster (it throttles the request itself). True when a
-- request went out, so an answer is on its way.
local function requestRoster()
    if not callTrue("IsInGuild") then return false end
    local fn
    local ns = rawget(_G, "C_GuildInfo")
    if type(ns) == "table" then
        local ok, found = pcall(function() return ns.GuildRoster end)
        if ok and type(found) == "function" then fn = found end
    end
    fn = fn or rawget(_G, "GuildRoster")
    if type(fn) ~= "function" then return false end
    return (pcall(fn))
end

local function rosterReadable()
    local count = tonumber(BBB.ClientCall(rawget(_G, "GetNumGuildMembers")))
    return count ~= nil and count > 0
end

local function inInstance()
    return callTrue("IsInInstance")
end

-- ── The wire ────────────────────────────────────────────────────────────────

local function chatApi(name)
    local ns = rawget(_G, "C_ChatInfo")
    if type(ns) == "table" then
        local ok, fn = pcall(function() return ns[name] end)
        if ok and type(fn) == "function" then return fn end
    end
    local fn = rawget(_G, name)
    if type(fn) == "function" then return fn end
    return nil
end

local function registerPrefix()
    local register = chatApi("RegisterAddonMessagePrefix")
    if not register then return false end
    local ok, result = pcall(register, PREFIX)
    if not ok or result == false then return false end
    if type(result) ~= "number" then return true end
    local success = enumMember("RegisterAddonMessagePrefixResult", "Success")
    local duplicate = enumMember("RegisterAddonMessagePrefixResult", "DuplicatePrefix")
    if success ~= nil then return result == success or result == duplicate end
    return result == 0
end

local function plainTrue(value)
    return BBB.PlainValue(value) == true
end

-- WoW Forever's trial and Veteran accounts cannot send addon messages (1.60.1).
local function trialAccount(self)
    if not onForever(self) then return false end
    return plainTrue(BBB.ClientCall(rawget(_G, "IsTrialAccount")))
        or plainTrue(BBB.ClientCall(rawget(_G, "IsVeteranTrialAccount")))
end

local function lockedDown()
    local check = chatApi("InChatMessagingLockdown")
    return check ~= nil and plainTrue(BBB.ClientCall(check))
end

local function sendResult(member)
    return enumMember("SendAddonMessageResult", member)
end

local function forget(log, now)
    for name, at in pairs(log) do
        if now - at > PEER_GONE_LINE_SECONDS then log[name] = nil end
    end
end

local function outcomeOf(ok, result)
    if not ok or result == false then return nil end
    if result == nil or result == true then return "sent" end
    if type(result) ~= "number" then return nil end
    local success = sendResult("Success")
    if success == nil then return result == 0 and "sent" or nil end
    if result == success then return "sent" end
    if result == sendResult("AddonMessageThrottle") or result == sendResult("ChannelThrottle") then
        return "throttled"
    end
    if result == sendResult("AddOnMessageLockdown")
        or result == sendResult("AddonMessageLockdown") then
        return "lockdown"
    end
    if result == sendResult("TargetOffline") then return "offline" end
    return nil
end

-- "sent", "throttled", or nil when the client refused the message; on WoW Forever also
-- "lockdown" (held back for now) and "offline" (the peer logged off), which the Classic
-- clients read as a refusal, as they always have.
local function send(text, channel, target)
    local sendFn = chatApi("SendAddonMessage")
    if not sendFn or #text > PEER_MAX_MESSAGE_BYTES or trialAccount(BBB) then return nil end
    local forever = onForever(BBB)
    if forever and lockedDown() then return "lockdown" end
    local outcome = outcomeOf(pcall(sendFn, PREFIX, text, channel, target))
    if not forever then return (outcome == "sent" or outcome == "throttled") and outcome or nil end
    -- Only a whisper the client took can earn the "No player named" line.
    if outcome == "sent" and channel == "WHISPER" and type(target) == "string" then
        local now = frameNow()
        forget(lane.whispered, now)
        lane.whispered[target] = now
    end
    return outcome
end

-- The client's line for a whisper to `name` nobody by that name is online to read.
local function goneLine(name)
    local pattern = rawget(_G, "ERR_CHAT_PLAYER_NOT_FOUND_S")
    if type(pattern) ~= "string" or type(name) ~= "string" then return nil end
    local ok, line = pcall(string.format, pattern, name)
    if ok and type(line) == "string" then return line end
    return nil
end

local function namesLine(name, text)
    return goneLine(name) == text or goneLine(shortName(name)) == text
end

-- Whether that line is for a whisper only the lane sent: the lane's whisper to that name
-- went out within PEER_GONE_LINE_SECONDS, and the player whispered, invited, looked up or
-- befriended nobody in that time, whatever the name (when in doubt the line shows).
local function laneGoneLine(text)
    if next(lane.whispered) == nil then return false end
    local now = frameNow()
    local acted = lane.playerActedAt
    if acted and now - acted <= PEER_GONE_LINE_SECONDS then return false end
    for name, at in pairs(lane.whispered) do
        if now - at <= PEER_GONE_LINE_SECONDS and namesLine(name, text) then return true end
    end
    return false
end

-- The chat filter: true hides the line. It reads and never writes, since every chat frame
-- showing system lines asks it about the same line.
local function hideGoneLine(_, _, text)
    text = BBB.PlainValue(text)
    if type(text) ~= "string" then return false end
    local ok, hide = pcall(laneGoneLine, text)
    return ok and hide == true
end

-- The player's own actions that can name an offline player, so a line one earned is never
-- hidden: a whisper (the chat type in any case), an invite, a lookup, a friend added.
local function notePlayerAct()
    lane.playerActedAt = frameNow()
end

local function notePlayerChat(_, chatType)
    chatType = BBB.PlainValue(chatType)
    if type(chatType) == "string" and chatType:upper() == "WHISPER" then notePlayerAct() end
end

-- The guild and the home group only: an instance group's strangers are never asked.
local function groupChannels()
    local out = {}
    if callTrue("IsInGuild") then out[#out + 1] = "GUILD" end
    if inGroupOf(HOME_GROUP) then
        local home = groupCategory(HOME_GROUP)
        local raid
        if home then
            raid = BBB.ClientCall(rawget(_G, "IsInRaid"), home)
        else
            raid = callTrue("IsInRaid")
        end
        out[#out + 1] = raid and "RAID" or "PARTY"
    end
    return out
end

-- ── The stored envelopes ────────────────────────────────────────────────────

local function storeTable(self, create)
    local global = globalSection(self)
    if not global then return nil end
    local ok, store = pcall(readField, global, STORE)
    if not ok then return nil end
    if type(store) ~= "table" then
        if not create or store ~= nil then return nil end
        store = {}
        if not pcall(function() global[STORE] = store end) then return nil end
    end
    return store
end

-- Transfers this install began receiving (a first part arrived) and finished (stored), for
-- the scan relay to report, on WoW Forever alone; each stops at PEER_MAX_COUNT.
local function tally(self, field)
    local global = onForever(self) and globalSection(self)
    if not global then return end
    pcall(function()
        local counts = global[COUNTS]
        if type(counts) ~= "table" then
            counts = {}
            global[COUNTS] = counts
        end
        local n = counts[field]
        if type(n) ~= "number" or n ~= n or n < 0 then n = 0 end
        if n < PEER_MAX_COUNT then counts[field] = math.floor(n) + 1 end
    end)
end

--- Whether the lane holds a transfer it is sending, one kept for its taker's ask, and one
--- it is receiving: three booleans, each false once that transfer has ended.
function BBB:PeerTransfersHeld()
    return lane.sending ~= nil, lane.lingering ~= nil, lane.receiving ~= nil
end

--- Transfers begun and finished on this install, as two whole numbers.
function BBB:PeerTransferCounts()
    local global = globalSection(self)
    local ok, counts = pcall(readField, global or {}, COUNTS)
    if not ok or type(counts) ~= "table" then return 0, 0 end
    local function whole(n)
        if type(n) ~= "number" or n ~= n or n < 0 then return 0 end
        return math.min(math.floor(n), PEER_MAX_COUNT)
    end
    return whole(counts.begun), whole(counts.finished)
end

-- The pairs, the shape Scanner.lua's summary reader parses: "id:unit", comma-joined,
-- PEER_PACKED_PAIRS a chunk, every figure an exact decimal integer.
local function packPairs(prices)
    local ids = {}
    for id, unit in pairs(prices) do
        if validStamp(id) and type(unit) == "number" and unit == unit and unit > 0
            and unit <= PEER_MAX_COPPER then
            ids[#ids + 1] = id
        end
    end
    table.sort(ids)
    local chunks, pending = {}, {}
    for i = 1, #ids do
        pending[#pending + 1] = ("%.0f:%.0f"):format(ids[i], math.floor(prices[ids[i]]))
        if #pending == PEER_PACKED_PAIRS then
            chunks[#chunks + 1] = table.concat(pending, ",")
            pending = {}
        end
    end
    if #pending > 0 then chunks[#chunks + 1] = table.concat(pending, ",") end
    return chunks, #ids
end

local function decodePacked(packed)
    if type(packed) ~= "table" then return nil end
    local map, n = {}, 0
    local limit = math.ceil(200000 / PEER_PACKED_PAIRS)
    for i = 1, math.min(#packed, limit) do
        local chunk = packed[i]
        if type(chunk) == "string" then
            local pos, len = 1, #chunk
            while pos <= len do
                local _, _, id, unit, after = chunk:find("^(%d+):(%d+)()", pos)
                if id and (after > len or chunk:sub(after, after) == ",") then
                    id, unit = tonumber(id), tonumber(unit)
                    if validStamp(id) and unit and unit > 0 and unit <= PEER_MAX_COPPER then
                        if map[id] == nil then n = n + 1 end
                        map[id] = unit
                    end
                    pos = after + 1
                else
                    local stop = chunk:find(",", pos, true)
                    pos = stop and stop + 1 or len + 1
                end
            end
        end
    end
    if n == 0 then return nil end
    return map, n
end

-- Drop every envelope past its window and keep the newest PEER_KEEP_MARKETS, never the
-- one named `keep`.
local function prune(self, keep)
    local store = storeTable(self, false)
    if not store then return end
    local now = serverNow(self)
    local window = peerWindow()
    local alive = {}
    for key, envelope in pairs(store) do
        local at = type(envelope) == "table" and envelope.scannedAt or nil
        if key ~= keep and (not validStamp(at) or not now or now - at >= window) then
            store[key] = nil
        elseif key ~= keep then
            local received = envelope.receivedAt
            alive[#alive + 1] = { key = key, at = validStamp(received) and received or 0 }
        end
    end
    table.sort(alive, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return tostring(a.key) < tostring(b.key)
    end)
    local room = PEER_KEEP_MARKETS - (keep ~= nil and 1 or 0)
    for i = room + 1, #alive do store[alive[i].key] = nil end
end

local function forgetHeld()
    held.key, held.envelope, held.map, held.at, held.from = nil, nil, nil, nil, nil
end

-- Every surface that outlives a read redraws when a price source moves (Bags.lua, and
-- Bridge's NotifyPriceSourcesChanged), so no section keeps a peer figure its source no
-- longer draws.
local function notifySurfaces(self)
    if type(self.NotifyPriceSourcesChanged) == "function" then
        pcall(self.NotifyPriceSourcesChanged, self, true)
    elseif type(self.OnScanSnapshotChanged) == "function" then
        pcall(self.OnScanSnapshotChanged, self)
    end
end

-- ── The peer source ─────────────────────────────────────────────────────────

--- The peer snapshot for this client's market: `map, scannedAt, endsAt, from`, or nil
--- when no peer reading may price anything here right now.
function BBB:OpenPeerPrices()
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    if not lane.live or not capable(self) or not toggledOn(self) or not poolOpen(self) then
        return nil
    end
    -- Every priced bag slot and tooltip asks; with nothing received, that is all it costs.
    local store = storeTable(self, false)
    if not store or next(store) == nil then return nil end
    local key = marketKey(self)
    if not key then return nil end
    local envelope = store[key]
    if type(envelope) ~= "table" then return nil end
    if not rawequal(envelope, held.envelope) or held.key ~= key then
        forgetHeld()
        held.key, held.envelope, held.at = key, envelope, envelope.scannedAt
        held.map = decodePacked(envelope.packed)
        if type(envelope.from) == "string" and envelope.from ~= "" then
            held.from = BBB.SafeEcho(envelope.from, PEER_MAX_NAME_BYTES)
        end
    end
    if not held.map or not held.from or held.from == "" then return nil end
    local at = envelope.scannedAt
    if at ~= held.at or not validStamp(at) then return nil end
    if envelope.gameVersion ~= liveVersion(self) then return nil end
    local now = serverNow(self)
    if not now or at > now then return nil end
    local window = peerWindow()
    if window <= 0 or now - at >= window then return nil end
    return held.map, at, at + window, held.from
end

--- Whose guild or group scan prices this market now, for /bbb status: the sender's name
--- as OpenPeerPrices holds it (SafeEcho'd) and the window's remainder in the client's
--- unit letters ("2 h 47 m", rounded up, at least a minute), or the name alone when the
--- clock cannot say; nil when no peer scan prices anything here. Never a figure.
function BBB:PeerSourceStatus()
    local map, _, endsAt, from = self:OpenPeerPrices()
    if type(map) ~= "table" or type(from) ~= "string" or from == "" then return nil end
    local now = serverNow(self)
    local unit = BBB.DurationUnitText
    if not now or not validStamp(endsAt) or type(unit) ~= "function" then return from end
    local minutes = math.max(1, math.ceil((endsAt - now) / 60))
    local hours, rest = math.floor(minutes / 60), minutes % 60
    if hours == 0 then return from, unit("minute", rest) end
    if rest == 0 then return from, unit("hour", hours) end
    return from, unit("hour", hours) .. " " .. unit("minute", rest)
end

-- What a want names: the newest of the player's own sweep and a held peer scan for
-- `key`, or zero. The delivered chunk's stamp stays off the channel, since when it
-- moves is the account's business and not the guild's; an offer no newer than it is
-- still refused on arrival (heldStamp).
local function askedStamp(self, key)
    local newest = 0
    local _, scanAt, scanKey = snapshotFor(self, true)
    if scanKey == key and validStamp(scanAt) then newest = scanAt end
    local _, peerAt = self:OpenPeerPrices()
    if validStamp(peerAt) and peerAt > newest then newest = peerAt end
    return newest
end

-- The newest stamp this client holds for `key` from any source: its own sweep, the
-- delivered chunk, a peer's scan. Zero when it holds none. Only a stored scan moves it,
-- so an offer or a transfer that came to nothing never does.
local function heldStamp(self, key)
    local newest = askedStamp(self, key)
    if type(self.DeliveredObservedAt) == "function" then
        local ok, at = pcall(self.DeliveredObservedAt, self)
        if ok and validStamp(at) and at > newest then newest = at end
    end
    return newest
end

-- ── Offering (this client's own snapshot) ───────────────────────────────────

-- The bytes for this client's open snapshot, encoded once per stamp and kept until the
-- snapshot moves. Nil when there is nothing fresh to share or it would not fit.
local function prepare(self, key)
    local _, at, snapKey, version = snapshotFor(self, true)
    if snapKey ~= key or not validStamp(at) or version ~= liveVersion(self) then return nil end
    local now = serverNow(self)
    if not now or at > now or now - at >= peerWindow() then return nil end
    local ready = lane.prepared
    if ready and ready.key == key and ready.at == at then return ready end
    local map = snapshotFor(self, false)
    if type(map) ~= "table" then return nil end
    local prices, count = {}, 0
    for id, unit in pairs(map) do
        if validStamp(id) and type(unit) == "number" and unit == unit and unit >= 1
            and unit <= PEER_MAX_COPPER then
            prices[id] = math.floor(unit)
            count = count + 1
        end
    end
    if count == 0 then return nil end
    local bytes = BBB.Pack.encodeScan({ key = key, gameVersion = version, scannedAt = at,
        prices = prices })
    local escaped = bytes and BBB.Pack.escapeComm(bytes)
    if not escaped then return nil end
    local parts = {}
    for from = 1, #escaped, PEER_PART_BYTES do
        parts[#parts + 1] = escaped:sub(from, from + PEER_PART_BYTES - 1)
    end
    if #parts == 0 or #parts > PEER_MAX_PARTS then return nil end
    lane.prepared = { key = key, at = at, count = count, parts = parts }
    return lane.prepared
end

-- Offer this client's snapshot to one asker, when it is newer than theirs by the gain.
local function offerTo(self, sender, key, theirStamp)
    if lane.sending or inInstance() then return false end
    local now = serverNow(self)
    if not now then return false end
    local last = lane.offeredTo[sender]
    if last and now - last < PEER_ASK_INTERVAL_SECONDS then return true end
    local _, at = snapshotFor(self, true)
    if not validStamp(at) or at < theirStamp + PEER_MIN_GAIN_SECONDS then return false end
    local ready = prepare(self, key)
    if not ready then return false end
    local text = ("O|%s|%.0f|%d"):format(key, ready.at, ready.count)
    if send(text, "WHISPER", sender) ~= "sent" then return false end
    lane.offeredTo[sender] = now
    lane.offeredStamp[sender] = ready.at
    return true
end

-- `spelled` is the sender as the message named it, which every later trust check reads.
local function rememberWant(sender, key, stamp, now, spelled)
    local wants = lane.pendingWants
    for i = #wants, 1, -1 do
        if wants[i].sender == sender then table.remove(wants, i) end
    end
    if #wants >= PEER_MAX_PENDING_WANTS then table.remove(wants, 1) end
    wants[#wants + 1] = { sender = sender, key = key, stamp = stamp, at = now, spelled = spelled }
end

local function onWant(self, text, channel, sender, spelled)
    if channel ~= "GUILD" and channel ~= "PARTY" and channel ~= "RAID" then return end
    local key, stamp = text:match("^W|([^|]+)|(%d+)$")
    stamp = tonumber(stamp)
    if not key or not stamp or stamp ~= stamp or stamp >= MAX_SAFE then return end
    if key ~= marketKey(self) then return end
    local now = serverNow(self)
    if not now then return end
    if not offerTo(self, sender, key, stamp) then
        rememberWant(sender, key, stamp, now, spelled)
    end
end

-- A fresh sweep answers the wants it could not answer when they arrived.
local function onSnapshot(self, key)
    if not key or not laneOpen(self) then return end
    local now = serverNow(self)
    if not now then return end
    local keep = {}
    for _, want in ipairs(lane.pendingWants) do
        if now - want.at < PEER_ASK_INTERVAL_SECONDS
            and not (want.key == key and trusted(self, want.spelled)
                and offerTo(self, want.sender, key, want.stamp)) then
            keep[#keep + 1] = want
        end
    end
    lane.pendingWants = keep
end

local stepSend

local function scheduleSend(self, job, delay)
    if not BBB.ClientAfter(delay, function()
        if lane.sending == job then stepSend(self) end
    end) then
        lane.sending = nil
    end
end

-- The last part went out. On WoW Forever the transfer is kept PEER_LINGER_SECONDS for its
-- taker's ask for missing parts, without holding the one sending slot; the hold is the
-- timer's own, so a timer firing a moment early still lets it go.
local function linger(job, now)
    lane.sending = nil
    if not job.forever then return end
    local hold = {}
    job.lingerUntil, job.hold = now + PEER_LINGER_SECONDS, hold
    lane.lingering = job
    BBB.ClientAfter(PEER_LINGER_SECONDS, function()
        if lane.lingering == job and job.hold == hold then lane.lingering = nil end
    end)
end

-- One part, never more than PEER_PARTS_PER_SECOND inside any one second: the parts in
-- order, then those the taker asked for again. A throttled part is retried a second
-- later and the next PEER_SLOW_PARTS go one a second; a clean send resets the count, so
-- only PEER_MAX_THROTTLES in a row give up. While the client holds addon messages back a
-- part is tried each second until the taker's part timeout has run since the last part,
-- after which the taker, of any version, has let the transfer go. Past
-- the taker's own deadline the transfer is over on its side, so it stops here too, and
-- inside an instance, where whispers are throttled, as no offer starts there.
stepSend = function(self)
    local job = lane.sending
    if not job then return end
    local now = frameNow()
    if not laneOpen(self) or now >= job.deadline or inInstance() then
        lane.sending = nil
        return
    end
    -- Each part is cut from a snapshot that must still be the one offered: a revocation, a
    -- withheld lane or a newer sweep ends the transfer.
    local _, at, key = snapshotFor(self, true)
    if key ~= job.key or at ~= job.at then
        lane.sending = nil
        return
    end
    local recent = lane.recentSends
    if #recent >= PEER_PARTS_PER_SECOND then
        local wait = 1 - (now - recent[#recent - PEER_PARTS_PER_SECOND + 1])
        if wait > 0 then return scheduleSend(self, job, wait) end
    end
    -- Held back since before the taker's part timeout ran out: nothing is waiting any more.
    if job.lockedAt and now - job.lastSentAt >= PEER_PART_TIMEOUT_SECONDS then
        lane.sending = nil
        return
    end
    local n = #job.parts
    local i = job.nextPart <= n and job.nextPart or job.queue[1]
    if not i then return linger(job, now) end
    local outcome = send(("D|%d|%d|%d|"):format(job.id, i, n) .. job.parts[i], "WHISPER", job.to)
    if outcome == "throttled" then
        job.throttled = job.throttled + 1
        if job.throttled >= PEER_MAX_THROTTLES then
            lane.sending = nil
            return
        end
        job.slow = PEER_SLOW_PARTS
        return scheduleSend(self, job, 1)
    elseif outcome == "lockdown" then
        job.lockedAt = job.lockedAt or now
        return scheduleSend(self, job, PEER_LOCKDOWN_RETRY_SECONDS)
    elseif outcome ~= "sent" then
        lane.sending = nil
        return
    end
    job.throttled, job.lockedAt, job.lastSentAt = 0, nil, now
    recent[#recent + 1] = now
    while #recent > PEER_PARTS_PER_SECOND do table.remove(recent, 1) end
    if i == job.nextPart then
        job.nextPart = i + 1
    else
        table.remove(job.queue, 1)
        job.queued[i] = nil
        job.resent = job.resent + 1
    end
    if job.nextPart > n and #job.queue == 0 then return linger(job, now) end
    local delay = 1 / PEER_PARTS_PER_SECOND
    if job.slow > 0 then
        job.slow = job.slow - 1
        delay = 1
    end
    scheduleSend(self, job, delay)
end

-- A TAKE for an offer this client made. While it streams to someone else, from inside
-- an instance, or once the offered snapshot has moved on, it answers `B` at once so the
-- taker need not wait out a part timeout.
local function onTake(self, text, channel, sender)
    if channel ~= "WHISPER" then return end
    local key, stamp = text:match("^T|([^|]+)|(%d+)$")
    stamp = tonumber(stamp)
    if not key or not stamp or lane.offeredStamp[sender] ~= stamp then return end
    lane.offeredStamp[sender] = nil
    local ready = not lane.sending and not inInstance() and prepare(self, key) or nil
    if not ready or ready.at ~= stamp then
        send(("B|%s"):format(key), "WHISPER", sender)
        return
    end
    lane.nextId = ((lane.nextId or math.floor(frameNow() * 1000)) % 999999) + 1
    local now = frameNow()
    lane.sending = { to = sender, key = key, at = ready.at, parts = ready.parts, nextPart = 1,
        id = lane.nextId, throttled = 0, slow = 0, lastSentAt = now,
        queue = {}, queued = {}, resent = 0, asked = 0, forever = onForever(self),
        deadline = now + #ready.parts / PEER_PARTS_PER_SECOND + PEER_DEADLINE_SLACK_SECONDS }
    -- The lane is on unless the player said off, so the first send of a session says
    -- so, and how to stop it. Held back by the chat switch, it is still owed: the next
    -- send says it.
    if not lane.sendSaid then
        lane.sendSaid = unaskedSaid(self, BBB.FormatLabel("PEER_SENDING",
            "Sharing your scan with %s. /bbb peers off stops it.", displayName(sender)))
    end
    stepSend(self)
end

-- The taker's ask for parts it lacks, `M|<id>|<ranges>` ("3-5,9"). Only parts already sent
-- are queued again, at the stream's own pace, PEER_MAX_MISSING_ASKS asks and as many parts
-- as the transfer holds at most, while the snapshot is still the one offered and the
-- transfer is streaming or lingering. A client older than this message drops it unread.
local function onMissing(self, text, channel, sender)
    if channel ~= "WHISPER" or not onForever(self) then return end
    local id, ranges = text:match("^M|(%d+)|([%d,%-]+)$")
    id = tonumber(id)
    if not id then return end
    local job = lane.sending
    local streaming = job ~= nil and job.id == id and job.to == sender
    if not streaming then
        job = lane.lingering
        if not (job and job.id == id and job.to == sender) then return end
        if lane.sending or frameNow() >= job.lingerUntil then return end
    end
    if job.asked >= PEER_MAX_MISSING_ASKS or frameNow() >= job.deadline then return end
    local _, at, key = snapshotFor(self, true)
    if key ~= job.key or at ~= job.at then return end
    local n, spans = #job.parts, {}
    for piece in ranges:gmatch("[^,]+") do
        local a, b = piece:match("^(%d+)%-(%d+)$")
        if not a then
            a = piece:match("^(%d+)$")
            b = a
        end
        a, b = tonumber(a), tonumber(b)
        if not a or not b or a < 1 or b < a or b > n then return end
        spans[#spans + 1] = { a, b }
    end
    job.asked = job.asked + 1
    local room, added = n - job.resent - #job.queue, 0
    for _, span in ipairs(spans) do
        for i = span[1], math.min(span[2], job.nextPart - 1) do
            if room <= 0 then break end
            if not job.queued[i] then
                job.queued[i] = true
                job.queue[#job.queue + 1] = i
                room, added = room - 1, added + 1
            end
        end
    end
    if added == 0 then return end
    table.sort(job.queue)
    job.deadline = job.deadline + added / PEER_PARTS_PER_SECOND + PEER_MISSING_GRACE_SECONDS
    if not streaming then
        lane.lingering = nil
        lane.sending = job
        stepSend(self)
    end
end

-- ── Taking (somebody else's snapshot) ───────────────────────────────────────

local takeFrom

local function abandon(self, job, reason)
    if lane.receiving ~= job then return end
    lane.receiving = nil
    -- Only the player who typed the ask hears why nothing came of it.
    if not (job.round and job.round.manual) then return end
    if reason == "timeout" or reason == "gone" then
        say(self, BBB.FormatLabel("PEER_TIMED_OUT", "%s's scan stopped arriving.", job.from))
    elseif reason == "slow" then
        say(self, BBB.FormatLabel("PEER_TOO_SLOW", "%s's scan took too long.", job.from))
    else
        say(self, BBB.FormatLabel("PEER_REFUSED", "%s's scan was not used: it did not check out.",
            job.from))
    end
end

-- Drop the transfer and take the next-best offer of its round at once, so a sender
-- whose transfer came to nothing holds the round no longer than the failure took.
local function giveUp(self, job, reason)
    if lane.receiving ~= job then return end
    abandon(self, job, reason)
    takeFrom(self, job.round, job.offers, job.nextOffer, true)
end

-- When a transfer under way falls more than the slack behind PEER_MIN_PARTS_PER_SECOND.
local function paceEdge(job)
    return job.firstAt + PEER_DEADLINE_SLACK_SECONDS + job.got / PEER_MIN_PARTS_PER_SECOND
end

-- Why a transfer in flight is over at `now`, or nil: no NEW part for the part timeout,
-- past the deadline its part count set, or too far behind to make that deadline, so a
-- sender dribbling parts is let go then and not at the deadline.
local function overdue(job, now)
    if job.settling then return nil end
    if now - job.lastAt >= PEER_PART_TIMEOUT_SECONDS then return "timeout" end
    if job.deadline and now >= job.deadline then return "slow" end
    if job.firstAt and now >= paceEdge(job) then return "slow" end
    return nil
end

-- When the next ask for missing parts is due, or nil when none may go.
local function missingDue(job)
    if not job.forever or not job.n or job.got >= job.n or job.asks >= PEER_MAX_MISSING_ASKS then
        return nil
    end
    if job.asks > 0 and job.got <= job.gotAtAsk then return nil end
    local due = job.lastAt + PEER_MISSING_QUIET_SECONDS
    if job.askAgainAt and job.askAgainAt > due then due = job.askAgainAt end
    return due
end

-- The parts still missing as ranges ("3-5,9") that fit in `room` bytes, and how many
-- parts they name.
local function missingRanges(job, room)
    local out, used, listed, i = {}, 0, 0, 1
    while i <= job.n do
        if job.parts[i] == nil then
            local j = i
            while j < job.n and job.parts[j + 1] == nil do j = j + 1 end
            local piece = i == j and ("%d"):format(i) or ("%d-%d"):format(i, j)
            local cost = #piece + (#out > 0 and 1 or 0)
            if used + cost > room then break end
            out[#out + 1], used, listed = piece, used + cost, listed + j - i + 1
            i = j + 1
        else
            i = i + 1
        end
    end
    return table.concat(out, ","), listed
end

local function askMissing(self, job, now)
    local head = ("M|%d|"):format(job.id)
    local ranges, listed = missingRanges(job, PEER_MAX_MESSAGE_BYTES - #head)
    if listed == 0 then return end
    local outcome = send(head .. ranges, "WHISPER", job.sender)
    if outcome == "offline" then return giveUp(self, job, "gone") end
    if outcome == "lockdown" or outcome == "throttled" then
        job.askAgainAt = now + PEER_LOCKDOWN_RETRY_SECONDS
        return
    elseif outcome ~= "sent" then
        -- Refused outright: asking again would be refused again.
        job.asks = PEER_MAX_MISSING_ASKS
        return
    end
    job.asks, job.gotAtAsk = job.asks + 1, job.got
    job.deadline = job.deadline + listed / PEER_PARTS_PER_SECOND + PEER_MISSING_GRACE_SECONDS
end

-- One watch per transfer: arming it again retires the one before.
local function armWatchdog(self, job, delay)
    local watch = {}
    job.watch = watch
    BBB.ClientAfter(delay, function()
        if lane.receiving ~= job or job.settling or job.watch ~= watch then return end
        local now = frameNow()
        local reason = overdue(job, now)
        if reason then return giveUp(self, job, reason) end
        local due = missingDue(job)
        if due and now >= due then
            askMissing(self, job, now)
            if lane.receiving ~= job then return end
            due = missingDue(job)
        end
        local wait = PEER_PART_TIMEOUT_SECONDS - (now - job.lastAt)
        if job.deadline and job.deadline - now < wait then wait = job.deadline - now end
        if job.firstAt and paceEdge(job) - now < wait then wait = paceEdge(job) - now end
        if due and due - now < wait then wait = due - now end
        armWatchdog(self, job, wait)
    end)
end

local function staleTransfer(self)
    local job = lane.receiving
    if not job then return end
    local reason = overdue(job, frameNow())
    if reason then giveUp(self, job, reason) end
end

-- Take the first offer at or after index `from` that this client may take: a TAKE goes
-- out and the transfer waits for its parts. A busy answer (`B`) or a failed transfer
-- comes back here with the next index, so each offer is re-read against the clock and
-- what this client holds now. `quiet` keeps a round that already said why it ended from
-- also saying nobody had a scan.
takeFrom = function(self, round, offers, from, quiet)
    if lane.receiving or not laneOpen(self) then return end
    local now = serverNow(self)
    local current = round.key == marketKey(self)
    for i = from, #offers do
        if lane.takes >= PEER_MAX_TAKES_PER_ASK then break end
        local offer = offers[i]
        local taken = lane.takenFrom[offer.sender]
        if now and current and not (taken and now - taken < PEER_ASK_INTERVAL_SECONDS)
            and offer.stamp <= now and now - offer.stamp < peerWindow()
            and offer.stamp > heldStamp(self, round.key)
            and trusted(self, offer.spelled)
            and send(("T|%s|%.0f"):format(round.key, offer.stamp), "WHISPER", offer.sender) == "sent"
        then
            lane.takes = lane.takes + 1
            lane.takenFrom[offer.sender] = now
            local job = { sender = offer.sender, spelled = offer.spelled,
                from = displayName(offer.sender), forever = onForever(self),
                key = round.key, stamp = offer.stamp, parts = {}, got = 0, asks = 0,
                lastAt = frameNow(), round = round, offers = offers, nextOffer = i + 1 }
            lane.receiving = job
            armWatchdog(self, job, PEER_PART_TIMEOUT_SECONDS)
            return
        end
    end
    if round.manual and not quiet then
        say(self, BBB.LocaleLabel("PEER_NO_OFFERS", "No newer scan in your guild or group."))
    end
end

local function pickOffer(self, round)
    if lane.collecting ~= round then return end
    lane.collecting = nil
    local offers = round.offers
    table.sort(offers, function(a, b)
        if a.stamp ~= b.stamp then return a.stamp > b.stamp end
        if a.count ~= b.count then return a.count > b.count end
        return a.sender < b.sender
    end)
    takeFrom(self, round, offers, 1)
end

-- The offerer cannot stream now: drop the transfer before any part arrived and take
-- the next-best offer of the same round at once.
local function onBusy(self, text, channel, sender)
    local job = lane.receiving
    if channel ~= "WHISPER" or not job or job.sender ~= sender or job.n ~= nil then return end
    if text:match("^B|([^|]+)$") ~= job.key then return end
    lane.receiving = nil
    takeFrom(self, job.round, job.offers, job.nextOffer)
end

local function openRound(self, key, manual)
    local round = { key = key, offers = {}, manual = manual }
    lane.collecting = round
    BBB.ClientAfter(PEER_OFFER_WAIT_SECONDS, function() pickOffer(self, round) end)
    return round
end

local function onOffer(self, text, channel, sender, spelled)
    if channel ~= "WHISPER" or lane.receiving then return end
    local key, stamp, count = text:match("^O|([^|]+)|(%d+)|(%d+)$")
    stamp, count = tonumber(stamp), tonumber(count)
    if not key or not validStamp(stamp) or not count or count < 1 or count > 200000 then return end
    if key ~= marketKey(self) then return end
    local now = serverNow(self)
    if not now or stamp > now or now - stamp >= peerWindow() then return end
    if lane.askedKey ~= key or not lane.lastAskAt
        or now - lane.lastAskAt >= PEER_ASK_INTERVAL_SECONDS then
        return
    end
    local taken = lane.takenFrom[sender]
    if taken and now - taken < PEER_ASK_INTERVAL_SECONDS then return end
    if lane.takes >= PEER_MAX_TAKES_PER_ASK or stamp <= heldStamp(self, key) then return end
    local round = lane.collecting
    if not round or round.key ~= key then round = openRound(self, key, false) end
    for _, offer in ipairs(round.offers) do
        if offer.sender == sender then return end
    end
    if #round.offers >= PEER_MAX_OFFERS then return end
    round.offers[#round.offers + 1] = { sender = sender, stamp = stamp, count = count,
        spelled = spelled }
end

local function store(self, job, record)
    local now = serverNow(self)
    local chunks, count = packPairs(record.prices)
    if not now or count == 0 then return nil end
    local target = storeTable(self, true)
    if not target then return nil end
    target[record.key] = { from = job.from, scannedAt = record.scannedAt, receivedAt = now,
        gameVersion = record.gameVersion, packed = chunks }
    prune(self, record.key)
    forgetHeld()
    return count
end

local function finish(self, job)
    if lane.receiving ~= job then return end
    local escaped = table.concat(job.parts, "", 1, job.n)
    local bytes = BBB.Pack.unescapeComm(escaped)
    local ok, record = false, nil
    if bytes then ok, record = pcall(BBB.Pack.decode, bytes) end
    local now = serverNow(self)
    local fits = ok and type(record) == "table" and record.kind == BBB.Pack.KIND_SCAN
        and record.key == job.key and record.key == marketKey(self)
        and record.gameVersion == liveVersion(self)
        and record.scannedAt == job.stamp and validStamp(record.scannedAt)
        and now ~= nil and record.scannedAt <= now
        and now - record.scannedAt < peerWindow()
        and record.scannedAt > heldStamp(self, record.key)
    local count = fits and store(self, job, record) or nil
    if not count then return giveUp(self, job, "refused") end
    lane.receiving = nil
    lane.takenFrom[job.sender] = now
    tally(self, "finished")
    local tell = job.round and job.round.manual and say or unaskedSaid
    if count == 1 then
        tell(self, BBB.FormatLabel("PEER_RECEIVED_ONE", "Got %s's scan: 1 item.", job.from))
    else
        tell(self, BBB.FormatLabel("PEER_RECEIVED", "Got %s's scan: %s items.", job.from,
            BBB.GroupDigits(("%d"):format(count))))
    end
    notifySurfaces(self)
end

-- Decoding and storing a whole transfer stalls the frame it runs in, so one completed in
-- combat waits for the player to leave combat, whenever the sender timed its last part.
local function settle(self, job)
    if lane.receiving ~= job then return end
    if not laneOpen(self) then
        lane.receiving = nil
        return
    end
    if callTrue("InCombatLockdown") then
        job.settling = true
        BBB.ClientAfter(PEER_COMBAT_POLL_SECONDS, function() settle(self, job) end)
        return
    end
    finish(self, job)
end

local function onData(self, text, channel, sender)
    local job = lane.receiving
    if channel ~= "WHISPER" or not job or job.sender ~= sender or job.settling then return end
    local id, i, n, from = text:match("^D|(%d+)|(%d+)|(%d+)|()")
    id, i, n = tonumber(id), tonumber(i), tonumber(n)
    if not id or not i or not n then return giveUp(self, job, "refused") end
    if n < 1 or n > PEER_MAX_PARTS then return giveUp(self, job, "oversize") end
    local now = frameNow()
    if job.n == nil then
        job.n, job.id, job.firstAt = n, id, now
        job.deadline = now + n / PEER_PARTS_PER_SECOND + PEER_DEADLINE_SLACK_SECONDS
        tally(self, "begun")
        -- From here a quiet spell may ask for missing parts, so the watch wakes for it.
        if job.forever then armWatchdog(self, job, PEER_MISSING_QUIET_SECONDS) end
        -- The player asked and is waiting: a long transfer says whose scan is coming and
        -- about how long it takes, then nothing until it lands or fails.
        local seconds = math.ceil(n / PEER_PARTS_PER_SECOND)
        if job.round and job.round.manual and seconds >= PEER_GETTING_MIN_SECONDS then
            local span = seconds < 60 and BBB.DurationUnitText("second", seconds)
                or BBB.DurationUnitText("minute", math.ceil(seconds / 60))
            say(self, BBB.FormatLabel("PEER_GETTING", "Getting %s's scan, which takes about %s.",
                job.from, span))
        end
    elseif job.n ~= n or job.id ~= id then
        return giveUp(self, job, "refused")
    end
    local payload = text:sub(from)
    if i < 1 or i > n or #payload == 0 or #payload > PEER_PART_BYTES then
        return giveUp(self, job, "oversize")
    end
    if now >= job.deadline then return giveUp(self, job, "slow") end
    -- Only a NEW part is progress: a repeated one neither counts nor keeps it alive.
    if job.parts[i] == nil then
        job.parts[i] = payload
        job.got = job.got + 1
        job.lastAt = now
        -- The first new part since an ask that went out (`gotAtAsk`), with another ask left:
        -- the watch slept for the part timeout, and the next ask is due a quiet spell from now.
        if job.gotAtAsk and job.asks < PEER_MAX_MISSING_ASKS
            and job.got == job.gotAtAsk + 1 and job.got < job.n then
            armWatchdog(self, job, math.max(0, math.min(PEER_MISSING_QUIET_SECONDS,
                job.deadline - now, paceEdge(job) - now)))
        end
    end
    if job.got == job.n then settle(self, job) end
end

-- ── Asking ──────────────────────────────────────────────────────────────────

local askAfterRoster

-- "asked", "wait" (and the seconds left), "nobody", "trial" or "unavailable". `afterRoster`
-- is the deferred ask the roster's arrival (or its wait running out) sends.
local function ask(self, manual, afterRoster)
    if not laneOpen(self) then return "unavailable" end
    if trialAccount(self) then return "trial" end
    staleTransfer(self)
    local key = marketKey(self)
    local now = serverNow(self)
    if not key or not now then return "unavailable" end
    if lane.lastAskAt and now - lane.lastAskAt < PEER_ASK_INTERVAL_SECONDS then
        return "wait", PEER_ASK_INTERVAL_SECONDS - (now - lane.lastAskAt)
    end
    local channels = groupChannels()
    if #channels == 0 then return "nobody" end
    if not afterRoster and requestRoster() and not rosterReadable() then
        -- Every guildmate's offer would fail the trust check until the roster lands.
        local pending = lane.rosterAsk
        if pending then
            pending.manual = pending.manual or manual
            return "asked"
        end
        pending = { manual = manual }
        if BBB.ClientAfter(PEER_ROSTER_WAIT_SECONDS, function() askAfterRoster(self, pending) end) then
            lane.rosterAsk = pending
            return "asked"
        end
    end
    local text = ("W|%s|%.0f"):format(key, askedStamp(self, key))
    local sent = false
    for _, channel in ipairs(channels) do
        if send(text, channel) == "sent" then sent = true end
    end
    if not sent then return "unavailable" end
    lane.lastAskAt, lane.askedKey, lane.takes = now, key, 0
    openRound(self, key, manual)
    return "asked"
end

askAfterRoster = function(self, pending)
    if lane.rosterAsk ~= pending then return end
    lane.rosterAsk = nil
    ask(self, pending.manual, true)
end

-- The one ask a session makes at login, an unasked one like the auction house's. It waits
-- for what the want needs (the lane open, this market's key, a guild or group to ask) until
-- PEER_LOGIN_ASK_SECONDS have passed, tried again as the guild and its roster arrive; an ask
-- that went out, or one inside the interval, spends it.
local function loginAsk(self)
    local due = lane.loginDue
    if not due then return end
    if frameNow() > due then
        lane.loginDue = false
        return
    end
    local outcome = ask(self, false)
    if outcome == "asked" or outcome == "wait" then lane.loginDue = false end
end

function BBB:OnPeerAuctionHouseShow()
    ask(self, false)
end

-- The first loading screen of the session: the login ask's start.
function BBB:OnPeerEnteringWorld()
    if lane.loginDue ~= nil or not self:PeerLoginOffered() then return end
    lane.loginDue = frameNow() + PEER_LOGIN_ASK_SECONDS
    loginAsk(self)
end

-- The roster arrived: guild trust can be read now, so a want held for it goes out.
function BBB:OnPeerGuildRoster()
    guildNames.dirty = true
    if lane.rosterAsk then askAfterRoster(self, lane.rosterAsk) end
    loginAsk(self)
end

-- The guild became known after login: the login ask may have found no one to ask.
function BBB:OnPeerGuildUpdate()
    guildNames.dirty = true
    loginAsk(self)
end

function BBB:OnPeerAddonMessage(_, prefix, text, channel, sender)
    -- A secret raises at any comparison, so each value is asked before it is read.
    if BBB.PlainValue(prefix) ~= PREFIX then return end
    text, channel, sender = BBB.PlainValue(text), BBB.PlainValue(channel), BBB.PlainValue(sender)
    if type(text) ~= "string" or #text > PEER_MAX_MESSAGE_BYTES or type(sender) ~= "string" then
        return
    end
    if not laneOpen(self) or text:sub(2, 2) ~= "|" or trialAccount(self) then return end
    local kind = text:sub(1, 1)
    local who = peerName(self, sender)
    -- A part or a busy answer from the sender the take already trusted, spelled as it was
    -- then, skips the trust check: a transfer runs to PEER_MAX_PARTS parts, each a group
    -- walk otherwise. Another spelling of the same name is checked again.
    local job = lane.receiving
    local taken = (kind == "D" or kind == "B") and job ~= nil and job.spelled == sender
    if not taken and not trusted(self, sender) then return end
    staleTransfer(self)
    if kind == "W" then
        onWant(self, text, channel, who, sender)
    elseif kind == "O" then
        onOffer(self, text, channel, who, sender)
    elseif kind == "T" then
        onTake(self, text, channel, who)
    elseif kind == "B" then
        onBusy(self, text, channel, who)
    elseif kind == "D" then
        onData(self, text, channel, who)
    elseif kind == "M" then
        onMissing(self, text, channel, who)
    end
end

-- The client's "No player named" line for the peer a transfer whispers ends that
-- transfer: they logged off, and a whisper to them comes back as that line.
function BBB:OnPeerSystemMessage(_, text)
    text = BBB.PlainValue(text)
    if type(text) ~= "string" or not onForever(self) then return end
    if lane.sending and namesLine(lane.sending.to, text) then lane.sending = nil end
    if lane.lingering and namesLine(lane.lingering.to, text) then lane.lingering = nil end
    local job = lane.receiving
    if job and not job.settling and namesLine(job.sender, text) then giveUp(self, job, "gone") end
end

-- ── Wiring and the slash arm ────────────────────────────────────────────────

--- Whether this client takes part in the lane at all (a scanner, not Retail, addon
--- messages): the condition `/bbb help` offers the `peers` row under.
function BBB:PeerLaneAvailable()
    return lane.live and capable(self) and poolOpen(self)
end

--- Whether this client also asks at login and its Settings row names the lane by the prices it
--- brings: WoW Forever alone. The Classic clients keep the lane as it stood.
function BBB:PeerLoginOffered()
    return capable(self) and liveVersion(self) == "forever"
end

-- The chat filter that hides the lane's own "No player named" lines, where the client has
-- one, and the post-hooks that note the player's own whispers (both client spellings).
local function member(ns, name)
    if type(ns) ~= "table" then return nil end
    local ok, fn = pcall(function() return ns[name] end)
    if ok and type(fn) == "function" then return fn end
    return nil
end

-- The player's calls that can name an offline player, each where the client has it, in its
-- global and namespaced spellings.
local PLAYER_ACTS = {
    { nil, "InviteUnit" }, { "C_PartyInfo", "InviteUnit" },
    { nil, "SendWho" }, { "C_FriendList", "SendWho" },
    { nil, "GuildInvite" }, { "C_GuildInfo", "Invite" },
    { nil, "AddFriend" }, { "C_FriendList", "AddFriend" },
    { nil, "ChannelInvite" }, { "C_PartyInfo", "RequestInviteFromUnit" },
}

local function wireChat(hook)
    -- Without the post-hooks the player's own line could not be told apart, so none is hidden.
    if type(hook) ~= "function" then return end
    local add = member(rawget(_G, "ChatFrameUtil"), "AddMessageEventFilter")
        or member(_G, "ChatFrame_AddMessageEventFilter")
    if add then pcall(add, "CHAT_MSG_SYSTEM", hideGoneLine) end
    if member(_G, "SendChatMessage") then pcall(hook, "SendChatMessage", notePlayerChat) end
    local chat = rawget(_G, "C_ChatInfo")
    if member(chat, "SendChatMessage") then pcall(hook, chat, "SendChatMessage", notePlayerChat) end
    for _, act in ipairs(PLAYER_ACTS) do
        local ns = act[1] and rawget(_G, act[1]) or nil
        if act[1] == nil and member(_G, act[2]) then
            pcall(hook, act[2], notePlayerAct)
        elseif member(ns, act[2]) then
            pcall(hook, ns, act[2], notePlayerAct)
        end
    end
end

function BBB:InitPeerLane()
    if not capable(self) then return false end
    if not lane.live then
        if not registerPrefix() then return false end
        lane.live = true
    end
    prune(self, nil)
    if type(self.AddEventListener) == "function" then
        pcall(self.AddEventListener, self, "CHAT_MSG_ADDON", "OnPeerAddonMessage")
        pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnPeerAuctionHouseShow", 60)
        pcall(self.AddEventListener, self, "GUILD_ROSTER_UPDATE", "OnPeerGuildRoster")
        if self:PeerLoginOffered() then
            pcall(self.AddEventListener, self, "CHAT_MSG_SYSTEM", "OnPeerSystemMessage")
            pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD", "OnPeerEnteringWorld")
            pcall(self.AddEventListener, self, "PLAYER_GUILD_UPDATE", "OnPeerGuildUpdate")
        end
    end
    -- The roster cache stays empty until something asks; a want from a guildmate that
    -- arrives before it lands goes unanswered.
    if laneOpen(self) then requestRoster() end
    if not lane.listening and type(self.RegisterScanSnapshotListener) == "function" then
        lane.listening = self:RegisterScanSnapshotListener(function(key)
            onSnapshot(self, key)
        end) and true or false
    end
    -- Opening the BBB window asks too, as the auction house does.
    local hook = rawget(_G, "hooksecurefunc")
    if not lane.hooked and type(hook) == "function" and type(self.ShowUIWindow) == "function" then
        lane.hooked = pcall(hook, self, "ShowUIWindow", function() pcall(ask, self, false) end)
    end
    -- The "No player named" line is WoW Forever's alone to end a transfer on and to hide.
    if not lane.chatWired and onForever(self) then
        lane.chatWired = true
        wireChat(hook)
    end
    return true
end

-- Why `/bbb peers` cannot run here: the in-game price switch, a market with no price pool
-- (plain Classic Era) on a client that could take part, or a client that cannot.
local function unavailableText(self)
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then
        return BBB.LocaleLabel("PEER_UNAVAILABLE_OFF",
            "This addon version shows no prices, so auction scans are not shared.")
    end
    if lane.live and capable(self) and not poolOpen(self) then
        return BBB.LocaleLabel("PEER_UNAVAILABLE_NO_POOL",
            "Sharing auction scans is not available for this game version or region.")
    end
    return BBB.LocaleLabel("PEER_UNAVAILABLE_HERE",
        "Sharing auction scans is not available in this version of WoW.")
end

local function offText()
    return BBB.LocaleLabel("PEER_STATUS_OFF", "Sharing auction scans with your guild and group is off.")
end

--- The player's switch as `/bbb peers` and the Settings page read it.
function BBB:PeerLaneEnabled()
    return toggledOn(self)
end

--- Set the player's switch; answers whether the choice was stored.
function BBB:SetPeerLaneEnabled(on)
    on = on and true or false
    local global = globalSection(self)
    local stored = global ~= nil and pcall(function() global[TOGGLE] = on end)
    if not on then
        lane.collecting, lane.receiving, lane.sending, lane.rosterAsk = nil, nil, nil, nil
        lane.lingering = nil
    end
    -- Both ways: off takes a stored scan out of every surface, and on puts it back.
    notifySurfaces(self)
    return stored and true or false
end

function BBB:PeerSlashCommand(word)
    if not self:PeerLaneAvailable() or not self.IN_GAME_PRICE_DELIVERY_ENABLED then
        say(self, unavailableText(self))
        return true
    end
    if word == "on" or word == "off" then
        self:SetPeerLaneEnabled(word == "on")
        if type(self.PreferenceChanged) == "function" then self:PreferenceChanged("peers") end
    end
    -- Switched on, asked or asked about, an account that cannot send says why.
    if word ~= "off" and toggledOn(self) and trialAccount(self) then
        say(self, BBB.LocaleLabel("PEER_TRIAL_ACCOUNT", "The game does not let this account send"
            .. " addon messages, so it cannot share or receive scans."))
        return true
    end
    if word == "ask" then
        if not toggledOn(self) then
            say(self, offText())
            return true
        end
        local outcome, left = ask(self, true)
        if outcome == "asked" then
            say(self, BBB.LocaleLabel("PEER_ASKED",
                "Asked your guild and group for a newer scan of this auction house."))
        elseif outcome == "wait" then
            say(self, BBB.FormatLabel("PEER_ASK_WAIT", "You asked a moment ago; ask again in %s.",
                BBB.DurationUnitText("minute", math.max(1, math.ceil(left / 60)))))
        elseif outcome == "nobody" then
            say(self, BBB.LocaleLabel("PEER_ASK_NOBODY", "Join a guild or a group to ask for a scan."))
        else
            say(self, unavailableText(self))
        end
        return true
    end
    if not toggledOn(self) then
        say(self, offText())
        return true
    end
    say(self, BBB.LocaleLabel("PEER_STATUS", "Sharing auction scans with your guild and group is on."))
    local holding = self:PeerHoldingText()
    if holding then say(self, holding) end
    return true
end

--- Whose scan prices this market now and how old it is, as `/bbb peers` and the Settings
--- row say it ("In use here: Seller's scan · updated 12 m ago"), and the instant that scan's
--- window closes; nil where no guild or group member's scan prices anything here. The name is
--- the one the stored scan carries.
function BBB:PeerHoldingText()
    local _, at, endsAt, from = self:OpenPeerPrices()
    if not at or not from or type(self.PriceAgeText) ~= "function" then return nil end
    local ok, sentence = pcall(self.PriceAgeText, self,
        { source = "peer", asOf = at, peerFrom = from })
    if not ok or type(sentence) ~= "string" or sentence == "" then return nil end
    return BBB.FormatLabel("PEER_STATUS_HOLDING", "In use here: %s", sentence), endsAt
end
