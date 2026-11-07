-- PeerPrices.lua — lane B of the live lanes: auction prices from a guildmate's or
-- groupmate's own scan over addon messages (prefix "BBBPeer": want W, offer O, take T,
-- busy B, data D as pack v1 kind 2), with no /reload, desktop app or website
-- (docs/addon-design.md decision 23 has the protocol and its pacing).
-- Invariants: a message counts only from a guild, party or raid member at receipt, and
-- the receiver re-checks every claim (key, game version, stamp, bounds, trailer).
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
-- After a throttled part the offerer sends one a second for this many parts.
local PEER_SLOW_PARTS = 5
local PEER_MAX_THROTTLES = 6
local PEER_ROSTER_WAIT_SECONDS = 5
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
    offeredTo = {},
    offeredStamp = {},
    acceptedFrom = {},
    pendingWants = {},
    recentSends = {},
    nextId = nil,
    rosterAsk = nil,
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
    local realm = BBB.ClientCall(rawget(_G, "GetNormalizedRealmName"))
    if type(realm) == "string" and realm ~= "" then return realm end
    return nil
end

-- The sender's name without its realm when the realm is this character's own.
local function shortName(sender)
    local ambiguate = rawget(_G, "Ambiguate")
    if type(ambiguate) == "function" then
        local ok, name = pcall(ambiguate, sender, "none")
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    local name, realm = sender:match("^(.+)%-([^%-]+)$")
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

-- An unreadable own name answers true: a message that cannot be told apart from our
-- own is not one to act on.
local function isSelf(self, sender)
    local ok, me = pcall(self.GetPlayerName, self)
    if not ok or type(me) ~= "string" or me == "" then return true end
    if sender == me or shortName(sender) == me then return true end
    local realm = playerRealm()
    return realm ~= nil and sender == me .. "-" .. realm
end

local function inGuild(sender)
    if not callTrue("IsInGuild") then return false end
    local count = tonumber(BBB.ClientCall(rawget(_G, "GetNumGuildMembers")))
    local roster = rawget(_G, "GetGuildRosterInfo")
    if not count or count < 1 or type(roster) ~= "function" then return false end
    if count > 2000 then count = 2000 end
    local full, short = fullName(sender), shortName(sender)
    for i = 1, count do
        local ok, name = pcall(roster, i)
        if ok and type(name) == "string" and (name == sender or name == full or name == short) then
            return true
        end
    end
    return false
end

local GROUP_APIS = { "UnitInParty", "UnitInRaid" }

local function inGroup(sender)
    local short = shortName(sender)
    for _, api in ipairs(GROUP_APIS) do
        local fn = rawget(_G, api)
        if type(fn) == "function" then
            local ok, member = pcall(fn, short)
            if ok and member then return true end
            if short ~= sender then
                ok, member = pcall(fn, sender)
                if ok and member then return true end
            end
        end
    end
    return false
end

local function trusted(self, sender)
    if type(sender) ~= "string" or sender == "" or #sender > 96 then return false end
    if isSelf(self, sender) then return false end
    return inGuild(sender) or inGroup(sender)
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

-- "sent", "throttled", or nil when the client refused the message.
local function send(text, channel, target)
    local sendFn = chatApi("SendAddonMessage")
    if not sendFn or #text > PEER_MAX_MESSAGE_BYTES then return nil end
    local ok, result = pcall(sendFn, PREFIX, text, channel, target)
    if not ok or result == false then return nil end
    if result == nil or result == true then return "sent" end
    if type(result) ~= "number" then return nil end
    local success = enumMember("SendAddonMessageResult", "Success")
    if success == nil then return result == 0 and "sent" or nil end
    if result == success then return "sent" end
    if result == enumMember("SendAddonMessageResult", "AddonMessageThrottle")
        or result == enumMember("SendAddonMessageResult", "ChannelThrottle") then
        return "throttled"
    end
    return nil
end

local function groupChannels()
    local out = {}
    if callTrue("IsInGuild") then out[#out + 1] = "GUILD" end
    if callTrue("IsInRaid") then
        out[#out + 1] = "RAID"
    elseif callTrue("IsInGroup") then
        out[#out + 1] = "PARTY"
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
        pcall(self.NotifyPriceSourcesChanged, self)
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

-- The newest stamp this client holds for `key` from any source: its own sweep, the
-- delivered chunk, a peer's scan. Zero when it holds none.
local function heldStamp(self, key)
    local newest = 0
    local _, scanAt, scanKey = snapshotFor(self, true)
    if scanKey == key and validStamp(scanAt) then newest = scanAt end
    if type(self.DeliveredObservedAt) == "function" then
        local ok, at = pcall(self.DeliveredObservedAt, self)
        if ok and validStamp(at) and at > newest then newest = at end
    end
    local _, peerAt = self:OpenPeerPrices()
    if validStamp(peerAt) and peerAt > newest then newest = peerAt end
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

local function rememberWant(sender, key, stamp, now)
    local wants = lane.pendingWants
    for i = #wants, 1, -1 do
        if wants[i].sender == sender then table.remove(wants, i) end
    end
    if #wants >= PEER_MAX_PENDING_WANTS then table.remove(wants, 1) end
    wants[#wants + 1] = { sender = sender, key = key, stamp = stamp, at = now }
end

local function onWant(self, text, channel, sender)
    if channel ~= "GUILD" and channel ~= "PARTY" and channel ~= "RAID" then return end
    local key, stamp = text:match("^W|([^|]+)|(%d+)$")
    stamp = tonumber(stamp)
    if not key or not stamp or stamp ~= stamp or stamp >= MAX_SAFE then return end
    if key ~= marketKey(self) then return end
    local now = serverNow(self)
    if not now then return end
    if not offerTo(self, sender, key, stamp) then rememberWant(sender, key, stamp, now) end
end

-- A fresh sweep answers the wants it could not answer when they arrived.
local function onSnapshot(self, key)
    if not key or not laneOpen(self) then return end
    local now = serverNow(self)
    if not now then return end
    local keep = {}
    for _, want in ipairs(lane.pendingWants) do
        if now - want.at < PEER_ASK_INTERVAL_SECONDS
            and not (want.key == key and trusted(self, want.sender)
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

-- One part, never more than PEER_PARTS_PER_SECOND inside any one second. A throttled
-- part is retried a second later and the next PEER_SLOW_PARTS go one a second; a
-- clean send resets the count, so only PEER_MAX_THROTTLES in a row give up. Past the
-- taker's own deadline the transfer is over on its side, so it stops here too.
stepSend = function(self)
    local job = lane.sending
    if not job then return end
    local now = frameNow()
    if not laneOpen(self) or now >= job.deadline then
        lane.sending = nil
        return
    end
    local recent = lane.recentSends
    if #recent >= PEER_PARTS_PER_SECOND then
        local wait = 1 - (now - recent[#recent - PEER_PARTS_PER_SECOND + 1])
        if wait > 0 then return scheduleSend(self, job, wait) end
    end
    local i, n = job.nextPart, #job.parts
    local outcome = send(("D|%d|%d|%d|"):format(job.id, i, n) .. job.parts[i], "WHISPER", job.to)
    if outcome == "throttled" then
        job.throttled = job.throttled + 1
        if job.throttled >= PEER_MAX_THROTTLES then
            lane.sending = nil
            say(self, BBB.FormatLabel("PEER_SEND_STOPPED",
                "Stopped sending your scan to %s: the game kept holding the messages back.",
                displayName(job.to)))
            return
        end
        job.slow = PEER_SLOW_PARTS
        return scheduleSend(self, job, 1)
    elseif outcome ~= "sent" then
        lane.sending = nil
        return
    end
    job.throttled = 0
    recent[#recent + 1] = now
    while #recent > PEER_PARTS_PER_SECOND do table.remove(recent, 1) end
    job.nextPart = i + 1
    if job.nextPart > n then
        lane.sending = nil
        return
    end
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
    lane.sending = { to = sender, parts = ready.parts, nextPart = 1, id = lane.nextId,
        throttled = 0, slow = 0,
        deadline = frameNow() + #ready.parts / PEER_PARTS_PER_SECOND
            + PEER_DEADLINE_SLACK_SECONDS }
    -- The lane is on unless the player said off, so the first send of a session says
    -- so, and how to stop it, rather than leaving a throttle failure to be the first word.
    if not lane.sendSaid then
        lane.sendSaid = true
        say(self, BBB.FormatLabel("PEER_SENDING",
            "Sharing your scan of this auction house with %s. /bbb peers off stops sharing.",
            displayName(sender)))
    end
    stepSend(self)
end

-- ── Taking (somebody else's snapshot) ───────────────────────────────────────

local function abandon(self, job, reason)
    if lane.receiving ~= job then return end
    lane.receiving = nil
    if reason == "timeout" then
        say(self, BBB.FormatLabel("PEER_TIMED_OUT",
            "The scan %s was sending stopped arriving, so it was dropped.", job.from))
    elseif reason == "slow" then
        say(self, BBB.FormatLabel("PEER_TOO_SLOW",
            "The scan %s was sending took too long, so it was dropped.", job.from))
    else
        say(self, BBB.FormatLabel("PEER_REFUSED",
            "The scan %s sent was not used: it did not check out.", job.from))
    end
end

-- Why a transfer in flight is over at `now`, or nil: no NEW part for the part timeout,
-- or past the deadline its part count set.
local function overdue(job, now)
    if now - job.lastAt >= PEER_PART_TIMEOUT_SECONDS then return "timeout" end
    if job.deadline and now >= job.deadline then return "slow" end
    return nil
end

local function armWatchdog(self, job, delay)
    BBB.ClientAfter(delay, function()
        if lane.receiving ~= job then return end
        local now = frameNow()
        local reason = overdue(job, now)
        if reason then return abandon(self, job, reason) end
        local wait = PEER_PART_TIMEOUT_SECONDS - (now - job.lastAt)
        if job.deadline and job.deadline - now < wait then wait = job.deadline - now end
        armWatchdog(self, job, wait)
    end)
end

local function staleTransfer(self)
    local job = lane.receiving
    if not job then return end
    local reason = overdue(job, frameNow())
    if reason then abandon(self, job, reason) end
end

-- Take the first offer at or after index `from` that this client may take: a TAKE goes
-- out and the transfer waits for its parts. A busy answer (`B`) comes back here with
-- the next index.
local function takeFrom(self, round, offers, from)
    if lane.receiving or not laneOpen(self) then return end
    local now = serverNow(self)
    for i = from, #offers do
        local offer = offers[i]
        local accepted = lane.acceptedFrom[offer.sender]
        if now and not (accepted and now - accepted < PEER_ASK_INTERVAL_SECONDS)
            and trusted(self, offer.sender)
            and send(("T|%s|%.0f"):format(round.key, offer.stamp), "WHISPER", offer.sender) == "sent"
        then
            local job = { sender = offer.sender, from = displayName(offer.sender),
                key = round.key, stamp = offer.stamp, parts = {}, got = 0,
                lastAt = frameNow(), round = round, offers = offers, nextOffer = i + 1 }
            lane.receiving = job
            armWatchdog(self, job, PEER_PART_TIMEOUT_SECONDS)
            return
        end
    end
    if round.manual then
        say(self, BBB.LocaleLabel("PEER_NO_OFFERS",
            "Nobody in your guild or group has a newer scan of this auction house right now."))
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

local function onOffer(self, text, channel, sender)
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
    local accepted = lane.acceptedFrom[sender]
    if accepted and now - accepted < PEER_ASK_INTERVAL_SECONDS then return end
    if stamp <= heldStamp(self, key) then return end
    local round = lane.collecting
    if not round or round.key ~= key then round = openRound(self, key, false) end
    for _, offer in ipairs(round.offers) do
        if offer.sender == sender then return end
    end
    if #round.offers >= PEER_MAX_OFFERS then return end
    round.offers[#round.offers + 1] = { sender = sender, stamp = stamp, count = count }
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
    if not count then return abandon(self, job, "refused") end
    lane.receiving = nil
    lane.acceptedFrom[job.sender] = now
    if count == 1 then
        say(self, BBB.FormatLabel("PEER_RECEIVED_ONE",
            "Prices for this auction house arrived from %s's scan (1 item).", job.from))
    else
        say(self, BBB.FormatLabel("PEER_RECEIVED",
            "Prices for this auction house arrived from %s's scan (%s items).",
            job.from, BBB.GroupDigits(("%d"):format(count))))
    end
    notifySurfaces(self)
end

local function onData(self, text, channel, sender)
    local job = lane.receiving
    if channel ~= "WHISPER" or not job or job.sender ~= sender then return end
    local id, i, n, from = text:match("^D|(%d+)|(%d+)|(%d+)|()")
    id, i, n = tonumber(id), tonumber(i), tonumber(n)
    if not id or not i or not n then return abandon(self, job, "refused") end
    if n < 1 or n > PEER_MAX_PARTS then return abandon(self, job, "oversize") end
    local now = frameNow()
    if job.n == nil then
        job.n, job.id = n, id
        job.deadline = now + n / PEER_PARTS_PER_SECOND + PEER_DEADLINE_SLACK_SECONDS
        -- The player asked and is waiting: a long transfer says whose scan is coming and
        -- about how long it takes, then nothing until it lands or fails.
        local seconds = math.ceil(n / PEER_PARTS_PER_SECOND)
        if job.round and job.round.manual and seconds >= PEER_GETTING_MIN_SECONDS then
            local span = seconds < 60 and BBB.DurationUnitText("second", seconds)
                or BBB.DurationUnitText("minute", math.ceil(seconds / 60))
            say(self, BBB.FormatLabel("PEER_GETTING",
                "Getting %s's scan of this auction house, about %s.", job.from, span))
        end
    elseif job.n ~= n or job.id ~= id then
        return abandon(self, job, "refused")
    end
    local payload = text:sub(from)
    if i < 1 or i > n or #payload == 0 or #payload > PEER_PART_BYTES then
        return abandon(self, job, "oversize")
    end
    if now >= job.deadline then return abandon(self, job, "slow") end
    -- Only a NEW part is progress: a repeated one neither counts nor keeps it alive.
    if job.parts[i] == nil then
        job.parts[i] = payload
        job.got = job.got + 1
        job.lastAt = now
    end
    if job.got == job.n then finish(self, job) end
end

-- ── Asking ──────────────────────────────────────────────────────────────────

local askAfterRoster

-- "asked", "wait" (and the seconds left), "nobody" or "unavailable". `afterRoster` is
-- the deferred ask the roster's arrival (or its wait running out) sends.
local function ask(self, manual, afterRoster)
    if not laneOpen(self) then return "unavailable" end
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
    local text = ("W|%s|%.0f"):format(key, heldStamp(self, key))
    local sent = false
    for _, channel in ipairs(channels) do
        if send(text, channel) == "sent" then sent = true end
    end
    if not sent then return "unavailable" end
    lane.lastAskAt, lane.askedKey = now, key
    openRound(self, key, manual)
    return "asked"
end

askAfterRoster = function(self, pending)
    if lane.rosterAsk ~= pending then return end
    lane.rosterAsk = nil
    ask(self, pending.manual, true)
end

function BBB:OnPeerAuctionHouseShow()
    ask(self, false)
end

-- The roster arrived: guild trust can be read now, so a want held for it goes out.
function BBB:OnPeerGuildRoster()
    if lane.rosterAsk then askAfterRoster(self, lane.rosterAsk) end
end

function BBB:OnPeerAddonMessage(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or type(text) ~= "string" or #text > PEER_MAX_MESSAGE_BYTES then return end
    if not laneOpen(self) or text:sub(2, 2) ~= "|" then return end
    local kind = text:sub(1, 1)
    -- A part or a busy answer from the sender the take already trusted reads no roster:
    -- a transfer runs to PEER_MAX_PARTS parts, each a guild-roster walk otherwise.
    local job = lane.receiving
    local taken = (kind == "D" or kind == "B") and job ~= nil and job.sender == sender
    if not taken and not trusted(self, sender) then return end
    staleTransfer(self)
    if kind == "W" then
        onWant(self, text, channel, sender)
    elseif kind == "O" then
        onOffer(self, text, channel, sender)
    elseif kind == "T" then
        onTake(self, text, channel, sender)
    elseif kind == "B" then
        onBusy(self, text, channel, sender)
    elseif kind == "D" then
        onData(self, text, channel, sender)
    end
end

-- ── Wiring and the slash arm ────────────────────────────────────────────────

--- Whether this client takes part in the lane at all (a scanner, not Retail, addon
--- messages): the condition `/bbb help` offers the `peers` row under.
function BBB:PeerLaneAvailable()
    return lane.live and capable(self) and poolOpen(self)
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
    return true
end

-- Why `/bbb peers` cannot run here: the in-game price switch, a market with no price pool
-- (plain Classic Era) on a client that could take part, or a client that cannot.
local function unavailableText(self)
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then
        return BBB.LocaleLabel("PEER_UNAVAILABLE_OFF",
            "No in-game prices are drawn, so auction scans are not shared.")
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

function BBB:PeerSlashCommand(word)
    if not self:PeerLaneAvailable() or not self.IN_GAME_PRICE_DELIVERY_ENABLED then
        say(self, unavailableText(self))
        return true
    end
    if word == "on" or word == "off" then
        local global = globalSection(self)
        if global then pcall(function() global[TOGGLE] = word == "on" end) end
        if word == "off" then
            lane.collecting, lane.receiving, lane.sending, lane.rosterAsk = nil, nil, nil, nil
        end
        -- Both ways: off takes a stored scan out of every surface, and on puts it back.
        notifySurfaces(self)
    elseif word == "ask" then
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
    local _, at, _, from = self:OpenPeerPrices()
    if at and from and type(self.PriceAgeText) == "function" then
        local ok, sentence = pcall(self.PriceAgeText, self,
            { source = "peer", asOf = at, peerFrom = from })
        if ok and type(sentence) == "string" then
            say(self, BBB.FormatLabel("PEER_STATUS_HOLDING", "In use here: %s", sentence))
        end
    end
    return true
end
