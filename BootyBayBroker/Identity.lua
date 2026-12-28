-- Which realm this character is on (Retail and WoW Forever). Only live readings name it; the saved
-- record (`home`) can uphold or withhold a realm, never name one by itself.
local _, BBB = ...

local shared = rawget(BBB, "_identityShared")
BBB._identityShared = nil
if type(shared) ~= "table" or type(shared.install) ~= "function" then return end

local clientCall = BBB.ClientCall
local SHIPPED_ROWS = type(shared.rows) == "table" and shared.rows or {}

local CHARACTER_GLOBAL = "BootyBayBrokerCharDB"
local RECORD_SHAPE = 4
local RECORD_TEXT_MAX_BYTES = 64
-- As CHARACTER_NAME_MAX_BYTES in Constants.lua.
local RECORD_NAME_MAX_BYTES = 96
local DAY_SECONDS = 86400

-- What each game version is called in the older stores (`Ledger.lua`'s market, the professions
-- identity).
local WIRE_FLAVOR = { retail = "mainline", forever = "forever" }
local DISPUTE_ORIGINS = { client = true, guid = true, both = true }
local EMPTY = {}

-- From ForeverRegion.lua, which only WoW Forever loads: Korea's, Taiwan's and Hardcore's markets by
-- ruleset, and the one that fits the ruleset the game reports now.
local MARKETS = type(shared.markets) == "table" and shared.markets or EMPTY
local marketName = shared.marketName

local function plausible(v)
    return BBB.PlausibleRealmName(v)
end

local function realmKey(v)
    local name = plausible(v)
    if not name then return nil end
    return BBB.FoldCase((name:gsub("%p", "")))
end

local function nonEmpty(v)
    if type(v) == "string" and not v:match("^%s*$") then return v end
    return nil
end

-- "US" from an upload region key, with or without a mode prefix ("HC-US").
local function baseRegion(region)
    if type(region) ~= "string" then return nil end
    return region:match("^(%u%u)$") or region:match("^%a+%-(%u%u)$")
end

local function hardcoreRegion(region)
    return type(region) == "string" and region:find("^HC%-%u%u$") ~= nil
end

local function wholeId(n)
    if type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n) then return n end
    return nil
end

local function finite(n)
    return type(n) == "number" and n == n and n > -math.huge and n < math.huge
end

-- ── The readings ────────────────────────────────────────────────────────────
-- Two origins name a realm: the client's two name calls where they agree, and the realm id in the
-- player's GUID where a row names that id (WoW Forever).

local read = {}

-- The client's word is a pair of names that agree; one name alone is only a hint, and a pair that
-- disagrees is nothing. Retail uploads the normalized call's spelling as it is. WoW Forever's is
-- normalized again, since its keys carry a faction after a hyphen.
function read.client(n, d, version)
    local nKey, dKey = realmKey(n), realmKey(d)
    local nName = nKey and (version == "retail" and n or plausible(n)) or nil
    if nKey and dKey then
        if nKey ~= dKey then return nil, nil end
        return { key = nKey, name = nName, display = d }, nil
    end
    if nKey then return nil, { key = nKey, name = nName } end
    if dKey then return nil, { key = dKey, name = plausible(d), display = d } end
    return nil, nil
end

function read.guidId(guid)
    if type(guid) ~= "string" then return nil end
    return wholeId(tonumber(guid:match("^Player%-(%d+)%-")))
end

-- The client may hide the GUID again after it was read, so the id is held for the session and the
-- region it was read in. The website's switch that silences the rows forgets it on WoW Forever. The
-- second answer says it is the held one.
local heard = {}

function read.liveId(live, guid)
    if live.rowsOff and live.version == "forever" then
        heard.id, heard.region = nil, nil
        return nil
    end
    local id = read.guidId(guid)
    if id then
        heard.id, heard.region = id, live.region
        return id
    end
    if live.region ~= nil and live.region == heard.region then return heard.id, true end
    return nil
end

-- ── The rows ────────────────────────────────────────────────────────────────

local rows = {}

-- A carried row wins over the shipped one.
function rows.at(self, region, id)
    local ok, carried = BBB.ClientCallAll(self.HelperRealmRow, self, region, id)
    if ok and carried ~= nil then return carried end
    local shipped = SHIPPED_ROWS[region]
    return type(shipped) == "table" and shipped[id] or nil
end

function rows.candidate(self, live, id)
    if live.version ~= "forever" or not live.region then return nil end
    local display = id and not live.rowsOff and rows.at(self, live.region, id) or nil
    if live.hardcore then
        -- A row names a normal world, and a Hardcore scan filed under it would set that world's prices.
        display = nil
    elseif BBB.IsHardcoreRealm(display) then
        return nil
    end
    local key = realmKey(display)
    -- In Korea and Taiwan, and on Hardcore, the ruleset names what no row does: each has one market
    -- for a ruleset.
    local byRuleset = key == nil and live.market or nil
    if byRuleset then display, key = byRuleset, realmKey(byRuleset) end
    if not key then return nil end
    return { key = key, name = plausible(display), display = display,
        byRuleset = byRuleset ~= nil }
end

-- A shipped row counts even where a carried row spells its id differently: a carried row never
-- makes a known realm unknown. `switched` adds the names that a ruleset gives, which are all that
-- a Hardcore region has.
function rows.name(self, region, key, except, switched)
    if not (region and key) then return false end
    for _, name in pairs(switched and MARKETS[region] or EMPTY) do
        if realmKey(name) == key then return true end
    end
    local carried = clientCall(self.HelperRealmRowsOf, self, region)
    if type(carried) == "table" then
        for id, name in pairs(carried) do
            if id ~= except and realmKey(name) == key then return true end
        end
    end
    local shipped = SHIPPED_ROWS[region]
    if type(shipped) ~= "table" then return false end
    for id, name in pairs(shipped) do
        if id ~= except and realmKey(name) == key then return true end
    end
    return false
end

-- ── The record ──────────────────────────────────────────────────────────────

local record = {}

function record.file()
    local db = rawget(_G, CHARACTER_GLOBAL)
    if type(db) == "table" then return db end
    return nil
end

function record.display(v, key)
    v = nonEmpty(v)
    if v and #v <= RECORD_TEXT_MAX_BYTES and realmKey(v) == key then return v end
    return nil
end

local function optional(v, kind)
    return v == nil or type(v) == kind
end

local function parseDispute(d)
    if d == nil then return nil, true end
    if type(d) ~= "table" or not DISPUTE_ORIGINS[d.origin] or not finite(d.at)
        or not optional(d.key, "string") or not (d.since == nil or finite(d.since))
        or not (d.id == nil or wholeId(d.id)) then
        return nil, false
    end
    local key = d.key ~= nil and realmKey(d.key) or nil
    if (d.key ~= nil and not key) or (d.origin ~= "both" and not key) then return nil, false end
    return { origin = d.origin, key = key, name = d.key, id = d.id, since = d.since, at = d.at }, true
end

-- Nil unless every field is sound.
function record.parse(home)
    if type(home) ~= "table" or home.v ~= RECORD_SHAPE then return nil end
    if type(home.region) ~= "string" or type(home.gameVersion) ~= "string"
        or type(home.name) ~= "string" or not optional(home.build, "string")
        or not optional(home.realm, "string") or not optional(home.normalizedRealm, "string")
        or not optional(home.by, "table") or not optional(home.dispute, "table")
        or not (home.level == nil or (finite(home.level) and home.level > 0))
        or not (home.at == nil or finite(home.at))
        or not (home.realmId == nil or wholeId(home.realmId)) then
        return nil
    end
    local by = home.by or EMPTY
    if not (optional(by.client, "boolean") and optional(by.guid, "boolean")) then return nil end
    local parsed = { region = home.region, version = home.gameVersion, name = home.name,
        level = home.level }
    local named = by.client == true or by.guid == true
    if home.normalizedRealm ~= nil then
        local key = realmKey(home.normalizedRealm)
        if not key or not named or #home.normalizedRealm > RECORD_TEXT_MAX_BYTES then return nil end
        parsed.E = { key = key, name = home.normalizedRealm,
            display = record.display(home.realm, key), id = home.realmId,
            byC = by.client == true, byG = by.guid == true }
    elseif named or home.realm ~= nil or home.realmId ~= nil then
        return nil
    end
    local dispute, sound = parseDispute(home.dispute)
    if not sound then return nil end
    parsed.D = dispute
    return parsed
end

-- A live level below the recorded one means a new character under the old name. A Hardcore record
-- (`HC-US`) never speaks for a normal realm, nor the reverse: a dead character can move there.
function record.holds(parsed, live)
    if parsed.region ~= live.filed or parsed.version ~= live.version then return false end
    if live.name ~= nil and parsed.name ~= live.name then return false end
    return not (parsed.level and live.level and live.level < parsed.level)
end

-- The character name the older stores were written under, for a session that cannot read its own.
function record.storedName(db)
    local professions = type(db.professions) == "table" and db.professions.identity or nil
    if type(professions) == "table" and nonEmpty(professions.name) then return professions.name end
    local series = type(db.goldSeries) == "table" and db.goldSeries.chars or nil
    if type(series) ~= "table" then return nil end
    local only
    for key in pairs(series) do
        local name = tostring(key):match("^[^/]+/[^/]+/(.+)$")
        if only and name ~= only then return nil end
        only = name
    end
    return only
end

-- The moment WoW Forever's client stopped naming realms. Before it the older stores were keyed by
-- the client's own names, after it by the id's row.
record.CLIENT_NAMED_BEFORE = 1795198920

-- Must match `GoldSeries.lua`'s scales. `slack`: a local day may end up to 14 hours after its
-- boundary in UTC.
record.SERIES_SCALES = {
    { values = "hourly", last = "lastHour", seconds = 3600, slack = 0, cells = 168 },
    { values = "daily", last = "lastDay", seconds = DAY_SECONDS, slack = 14 * 3600, cells = 90 },
}
-- No bucket was ever filed before this moment, so an earlier one is corrupt.
record.SERIES_FIRST = 1735689600

-- Whether the entry holds a balance read before `CLIENT_NAMED_BEFORE`. A scale the store could not
-- have written is no evidence.
function record.clientEra(entry)
    if type(entry) ~= "table" then return false end
    for _, scale in ipairs(record.SERIES_SCALES) do
        local values, last = entry[scale.values], wholeId(entry[scale.last])
        local n = type(values) == "table" and #values or 0
        local whole = last ~= nil and n <= scale.cells
            and last * scale.seconds >= record.SERIES_FIRST
        for j = 1, n do
            if type(values[j]) ~= "number" then whole = false end
        end
        for j = 1, whole and n or 0 do
            local v = values[j]
            local ends = (last - (n - j) + 1) * scale.seconds + scale.slack
            if ends <= record.CLIENT_NAMED_BEFORE and v >= 0 and v < 2 ^ 53
                and v == math.floor(v) then
                return true
            end
        end
    end
    return false
end

-- For a file with no record: the realm the older stores name, and whether they are good enough to
-- establish it. At least two must name one, and every one that does must agree with the others and
-- with the live name, region, version and ruleset. On WoW Forever the gold series must also hold a
-- balance from before `CLIENT_NAMED_BEFORE`.
function record.legacy(db, live)
    local flavor = WIRE_FLAVOR[live.version]
    local name = live.name or record.storedName(db)
    if not (flavor and live.region and type(name) == "string") then return nil end
    local votes, display, refused = {}, nil, false
    local function vote(realm, agrees)
        local key = realmKey(realm)
        if not key then return end
        if live.version == "forever" then
            agrees = agrees and BBB.IsHardcoreRealm(key) == live.hardcore
        end
        if not agrees then refused = true return end
        votes[#votes + 1] = { key = key, name = plausible(realm) }
    end
    local professions = type(db.professions) == "table" and db.professions.identity or nil
    if type(professions) == "table" then
        vote(professions.normalizedRealm, professions.name == name
            and professions.region == live.region and professions.gameVersion == flavor)
        display = professions.realm
    end
    local function marketVote(store, ownerRequired)
        if type(store) ~= "table" or type(store.market) ~= "table" then return end
        local market, owner = store.market, store.owner
        if ownerRequired and type(owner) ~= "string" then return end
        local realm = market.realm
        local named = type(realm) == "string"
            and (owner == nil or owner == name .. "-" .. realm)
        vote(realm, named and market.region == live.region and market.gameVersion == flavor)
    end
    marketVote(db.ledger, true)
    marketVote(db.itemFlow, false)
    local series = type(db.goldSeries) == "table" and db.goldSeries.chars or nil
    local dated = false
    if type(series) == "table" then
        local realm
        for key, entry in pairs(series) do
            local region, keyRealm, keyName = tostring(key):match("^([^/]+)/([^/]+)/(.+)$")
            if keyName == name and realmKey(keyRealm) then
                if baseRegion(region) ~= live.region
                    or (realm and realmKey(realm) ~= realmKey(keyRealm)) then
                    refused = true
                end
                realm = realm or keyRealm
                dated = dated or record.clientEra(entry)
            end
        end
        if realm then vote(realm, true) end
    end
    if refused or #votes < 2 then return nil end
    for i = 2, #votes do
        if votes[i].key ~= votes[1].key then return nil end
    end
    local first = votes[1]
    return { key = first.key, name = first.name, display = record.display(display, first.key),
        byC = true, byG = false }, live.version ~= "forever" or dated
end

-- ── The resolution ──────────────────────────────────────────────────────────
-- Below, E is the established realm, D the open dispute, C and G the client's and the GUID's
-- candidates, I the GUID's realm id. `byC` and `byG` say which origin named E.

local rule = {}

local function copyOf(t)
    local out = {}
    for k, v in pairs(t) do out[k] = v end
    return out
end

-- For a day after a contradiction no upload is keyed, unless both origins had named E. A dispute
-- the id took part in does not count while its rows are switched off. With no clock, the day has
-- not passed.
function rule.withheld(E, D, now, rowsOff)
    if D == nil or (E and E.byC and E.byG) then return false end
    if rowsOff and D.origin ~= "client" then return false end
    return now == nil or now - D.at < DAY_SECONDS
end

function rule.established(X, byC, byG, id)
    return { key = X.key, name = X.name, display = X.display, id = id, byC = byC, byG = byG }
end

-- Without a clock the new dispute cannot be dated, so the old one stands.
function rule.dispute(D, now, origin, X, id, since)
    if now == nil then return D end
    return { origin = origin, key = X and X.key, name = X and X.name, id = id, since = since,
        at = now }
end

function rule.firstHand(out, E)
    out.E, out.upload, out.state = E, E, "first-hand"
    return out
end

-- A withheld session writes nothing, except that the other origin speaking ends the disputer's run
-- toward winning (`since`).
function rule.withhold(out, state, o, D)
    if o and D and D.origin ~= o and D.since ~= nil then
        local over = copyOf(D)
        over.since = nil
        out.D, out.state = over, state
        return out
    end
    out.state, out.still = state, true
    return out
end

-- The other origin spoke, so the disputer's day starts over.
local function dayOver(D)
    if not D then return nil end
    local over = copyOf(D)
    over.since = nil
    return over
end

-- Origin `o` names X against an E the other origin named. X wins once `o` has named it live across
-- a whole day with no word from the other origin.
function rule.contest(out, o, X, I, D, now)
    if D and D.origin == o and D.key == X.key and D.since ~= nil then
        if now and now - D.since >= DAY_SECONDS then
            out.D = nil
            return rule.firstHand(out, rule.established(X, o == "client", o == "guid", I))
        end
        out.D = copyOf(D)
        out.D.at = now or D.at
    else
        out.D = rule.dispute(D, now, o, X, o == "guid" and I or nil, now)
    end
    out.state = "conflict"
    return out
end

-- `o` names E itself. That ends a dispute `o` raised and records `o` as a second witness.
function rule.uphold(out, o, X, I, E, D, now, rowsOff)
    local own = o == "client" and "byC" or "byG"
    local upheld = copyOf(E)
    upheld.name, upheld.display = X.name, X.display or E.display
    if I then upheld.id = I end
    if D and D.origin == o then
        upheld[own], out.D = true, nil
        return rule.firstHand(out, upheld)
    end
    if not E[own] then
        upheld[own], out.D = true, dayOver(D)
        return rule.firstHand(out, upheld)
    end
    if rule.withheld(E, D, now, rowsOff) then return rule.withhold(out, "conflict", o, D) end
    out.D = dayOver(D)
    return rule.firstHand(out, upheld)
end

-- Decides the state, the upload realm, and the E and D to save. `still` means the record stays as
-- it is.
function rule.lines(self, region, C, G, I, E, D, now, rowsOff)
    local out = { E = E, D = D }
    if C and G then
        if C.key == G.key then
            out.D = nil
            return rule.firstHand(out, rule.established(G, true, true, I))
        end
        local origin, X, id = "both", nil, nil
        if E and G.key == E.key then
            origin, X = "client", C
        elseif E and C.key == E.key then
            origin, X, id = "guid", G, I
        end
        out.D = rule.dispute(D, now, origin, X, id, nil)
        out.state = "conflict"
        return out
    end
    if C or G then
        local o, X = C and "client" or "guid", C or G
        local other = C and "byG" or "byC"
        if not E then
            if rule.withheld(E, D, now, rowsOff) then return rule.withhold(out, "unresolved", o, D) end
            out.D = nil
            return rule.firstHand(out, rule.established(X, o == "client", o == "guid", I))
        end
        if X.key == E.key then return rule.uphold(out, o, X, I, E, D, now, rowsOff) end
        if D and D.origin ~= o and D.origin ~= "both" and D.key == X.key then
            out.D = nil
            return rule.firstHand(out, rule.established(X, true, true, I))
        end
        if o == "guid" and E.id ~= nil and I == E.id and not rows.name(self, region, X.key, I) then
            -- The id's own row was spelled anew: the same realm under a new name.
            local respelled = copyOf(E)
            respelled.key, respelled.name, respelled.display = X.key, X.name, X.display
            respelled.byG = true
            -- The id now names E, so a dispute the id raised is over.
            if D and D.origin == "guid" then
                out.D = nil
                return rule.firstHand(out, respelled)
            end
            if rule.withheld(respelled, D, now, rowsOff) then return rule.withhold(out, "conflict", o, D) end
            out.D = dayOver(D)
            return rule.firstHand(out, respelled)
        end
        if not E[other] then
            if rule.withheld(E, D, now, rowsOff) then return rule.withhold(out, "conflict", o, D) end
            out.D = nil
            return rule.firstHand(out, rule.established(X, o == "client", o == "guid", I))
        end
        return rule.contest(out, o, X, I, D, now)
    end
    if I then
        if E and E.id == I then
            if rule.withheld(E, D, now, rowsOff) then return rule.withhold(out, "conflict") end
            return rule.firstHand(out, E)
        end
        out.state, out.still = E and "conflict" or "unresolved", true
        return out
    end
    if not E then
        out.state, out.still = "unresolved", true
        return out
    end
    out.state = "recalled"
    if E.byC and E.byG then out.upload = E end
    return out
end

-- WoW Forever: what keys the player's own scan where no upload realm is named. The known realm,
-- unless a reading of this session speaks against it; else "#" and the realm id, which no realm
-- parser accepts.
function rule.scan(live, known, established, C, id, idG)
    if live.version ~= "forever" then return nil end
    local out = { id = id and ("#%.0f"):format(id) or nil }
    if known and established then
        local against = (C and C.key ~= known.key) or (idG and idG.key ~= known.key)
            or (id and not idG and known.id ~= nil and known.id ~= id)
        if not against then
            out.name, out.kind = known.name, "known"
            return out
        end
    end
    if out.id then out.name, out.kind = out.id, "id" end
    return out
end

-- The realm at the start of the session, read only once the character file has loaded.
local began = { set = false, armed = false }

local function sourceOf(known, C, G, single, standIn)
    if not known then return nil end
    local byC, byG = C ~= nil and C.key == known.key, G ~= nil and G.key == known.key
    if byC and byG then return "client+guid" end
    if byG then return "guid" end
    if byC or known == single then return "client" end
    if standIn then return "legacy" end
    return "witness"
end

local function displayOf(known, C, G)
    if not known then return nil end
    if G and G.key == known.key then return G.display end
    if C and C.key == known.key and C.display then return C.display end
    return known.display
end

local clock = {}

function clock.server(self)
    local now = clientCall(self.ServerNow, self)
    if finite(now) then return now end
    return nil
end

-- The next moment a day's test could change the answer.
function clock.due(due, D, now)
    if not D or not now then return due end
    for _, at in ipairs({ D.at, D.since }) do
        if finite(at) and at + DAY_SECONDS > now and (not due or at + DAY_SECONDS < due) then
            due = at + DAY_SECONDS
        end
    end
    return due
end

-- Answers the resolution, with a `plan` of what the record should hold where it must change.
local function decide(self, inputs)
    local live = { region = baseRegion(inputs.regionKey), regionKey = inputs.regionKey,
        version = inputs.version, name = inputs.name, level = inputs.level,
        rowsOff = inputs.rowsOff, switched = inputs.switched, unsettled = inputs.unsettled,
        supposed = inputs.supposed, market = inputs.market }
    live.hardcore = live.version == "forever" and hardcoreRegion(live.regionKey)
    -- The region a record is filed under, and the one whose names a realm may have.
    live.filed = live.hardcore and live.regionKey or live.region
    local pair, single = read.client(inputs.n, inputs.d, live.version)
    local res = { clientNamed = false }
    if live.version == "forever" and not live.hardcore then
        -- The game has not called this character Hardcore, so the realm's name is not believed.
        if pair and BBB.IsHardcoreRealm(pair.key) then pair = nil end
        if single and BBB.IsHardcoreRealm(single.key) then single = nil end
    end
    if not (live.region and WIRE_FLAVOR[live.version]) then
        -- No row can be read and no record checked, so the client's own name is the known realm.
        local known = pair or single
        res.realm, res.known = "unresolved", known
        res.source = known and "client" or nil
        res.display = known and known.display
        return res, live
    end
    local I, heldId = read.liveId(live, inputs.guid)
    if live.hardcore then
        local row = I and not live.rowsOff and plausible(rows.at(self, live.region, I)) or nil
        res.before = pair and pair.name or row
    end
    local G = rows.candidate(self, live, I)
    -- Taken before a held id is discarded below.
    local sessionId, sessionG = I, G
    local okParse, parsed = pcall(record.parse, inputs.home)
    if not okParse then parsed = nil end
    local mine = parsed ~= nil and record.holds(parsed, live)
    local E, D, standIn, stores = nil, nil, false, nil
    if mine then E, D = parsed.E, parsed.D end
    if not E and inputs.file then
        -- The older stores establish a realm only where no record is this character's; otherwise
        -- they only suggest the known realm.
        local okLegacy, legacy, attested = pcall(record.legacy, inputs.file, live)
        if okLegacy and legacy and attested and not mine then
            E, standIn = legacy, true
        elseif okLegacy then
            stores = legacy
        end
    end
    -- A held id may uphold E but is no reading against it. What the ruleset names needs no id.
    if heldId and not (E and ((G and G.key == E.key) or (not G and I == E.id))) then
        I, G = nil, G and G.byRuleset and G or nil
    end
    if not began.set and began.armed and inputs.file and live.name then
        began.set, began.key = true, E and E.key or nil
    end
    local C, mismatch = pair, false
    if C and live.version == "forever" and (G or (E and E.byG) or live.switched)
        and not rows.name(self, live.filed, C.key, nil, live.switched) then
        C, mismatch = nil, true
    end
    local now = clock.server(self)
    local out = rule.lines(self, live.region, C, G, I, E, D, now, live.rowsOff)
    local upload, known = out.upload, out.E
    local unestablished
    if not known and out.state ~= "conflict" then
        known = stores or single
        unestablished = known
    end
    res.realm = out.state
    if live.name == nil then
        -- Without the character's name the record cannot be shown to be its own: key no upload and
        -- write nothing.
        upload = nil
        if res.realm == "first-hand" then res.realm = "unresolved" end
        if not (C and G and C.key == G.key) then known = E or known end
        res.note = "unnamed"
    elseif live.unsettled then
        -- The realm prices this game and keys nothing that is shared. In a region only supposed it
        -- keys no record of the character either, and is not saved.
        if live.supposed then upload = nil end
        if res.realm == "first-hand" then res.realm = "unresolved" end
        res.note = "region"
    elseif res.realm == "recalled" and not upload then
        res.note = "uncorroborated"
    elseif upload and began.key and upload.key ~= began.key then
        res.note = "moved"
    elseif mismatch then
        res.note = "mismatch"
    end
    -- In a region only supposed, the scan goes by the id until the record names the realm: an id key
    -- can still move to the other region.
    local established = known ~= nil and known ~= unestablished
        and (not live.supposed or (E ~= nil and E.key == known.key))
    res.scan = rule.scan(live, known, established, C, sessionId, sessionG)
    -- A scan stored under the id key moves to the upload realm only where the id names that realm.
    if res.scan and res.scan.id and upload then
        local agrees
        if sessionG then
            agrees = sessionG.key == upload.key
        else
            agrees = out.E ~= nil and out.E.id == sessionId
        end
        if agrees then res.scan.move = res.scan.id end
    end
    res.upload, res.known = upload, known
    res.source = sourceOf(known, C, G, single,
        (standIn and known == E) or (stores ~= nil and known == stores))
    res.display = displayOf(known, C, G)
    res.clientNamed = C ~= nil
    res.confirmed = upload ~= nil and upload.byC == true and upload.byG == true
    res.standIn = standIn or stores ~= nil
    res.due = clock.due(clock.due(nil, D, now), out.D, now)
    res.blind = now == nil and (D ~= nil or out.D ~= nil)
    if live.name ~= nil and not live.supposed and #live.name <= RECORD_NAME_MAX_BYTES then
        if not out.still and out.state ~= "recalled" then
            res.plan = { E = out.E, D = out.D, full = out.state == "first-hand", from = inputs.home,
                kept = mine and parsed or nil }
        elseif standIn then
            -- Save the realm the older stores gave, whatever the outcome.
            res.plan = { E = E, from = inputs.home }
        end
    end
    return res, live
end

-- ── The record writer ───────────────────────────────────────────────────────

-- Armed by `Bridge.lua`'s `RecordRealm`. Writes only what differs, and a first-hand session's time
-- once a session. The record is never uploaded.
local writer = { armed = false, stamped = false, busy = false, writes = 0 }

function writer.build()
    local f = _G.GetBuildInfo
    if type(f) ~= "function" then return nil end
    local ok, _, build = pcall(f)
    build = ok and BBB.PlainValue(build) or nil
    if type(build) == "number" then build = tostring(build) end
    if type(build) == "string" and build:find("^%d+$") and #build <= 12 then return build end
    return nil
end

function writer.compose(live, plan)
    local level = live.level
    if not level and plan.kept then level = plan.kept.level end
    local out = { v = RECORD_SHAPE, region = live.filed, gameVersion = live.version,
        name = live.name, level = level, by = {} }
    local E, D = plan.E, plan.D
    if E then
        out.normalizedRealm, out.realm = E.name, record.display(E.display, E.key)
        out.realmId = E.id
        out.by.client, out.by.guid = E.byC or nil, E.byG or nil
    end
    if D then
        out.dispute = { origin = D.origin, key = D.name, id = D.id, since = D.since, at = D.at }
    end
    return out
end

writer.FIELDS = { "v", "region", "gameVersion", "name", "level", "build", "at", "realm",
    "normalizedRealm", "realmId" }

local function sameDispute(a, b)
    if a == nil or b == nil then return a == b end
    return type(a) == "table" and a.origin == b.origin and a.key == b.key and a.id == b.id
        and a.since == b.since and a.at == b.at
end

function writer.same(a, b)
    if type(a) ~= "table" then return false end
    local by = type(a.by) == "table" and a.by or EMPTY
    return a.v == b.v and a.region == b.region and a.gameVersion == b.gameVersion
        and a.name == b.name and a.level == b.level and a.realm == b.realm
        and a.normalizedRealm == b.normalizedRealm and a.realmId == b.realmId
        and by.client == b.by.client and by.guid == b.by.guid
        and sameDispute(a.dispute, b.dispute)
end

function writer.persist(self, res, live)
    local plan = res and res.plan
    if not (writer.armed and plan) or writer.busy then return nil end
    local file = record.file()
    local raw = file and rawget(file, "home")
    local stored = type(raw) == "table" and raw or nil
    -- The record changed since the plan was made from it.
    if stored ~= plan.from then return nil end
    clientCall(self.GetGameVersion, self)
    if BBB.INTERFACE == nil then return nil end
    local makeDb = BBB.CharacterDb
    if type(makeDb) ~= "function" then return nil end
    local out = writer.compose(live, plan)
    if writer.same(stored, out) and not (plan.full and not writer.stamped) then return nil end
    -- Do not create a record that would name nothing.
    if raw == nil and not (out.normalizedRealm or out.dispute) then return nil end
    if stored and plan.kept and not plan.full then
        -- A conflict or an unresolved session may change only the dispute.
        local dispute = out.dispute
        out = {}
        for _, field in ipairs(writer.FIELDS) do out[field] = stored[field] end
        out.by = type(stored.by) == "table" and copyOf(stored.by) or {}
        out.dispute = dispute
        if writer.same(stored, out) then return nil end
    else
        out.build, out.at = writer.build(), clientCall(self.ServerNow, self)
    end
    writer.busy = true
    local ok, db = pcall(makeDb, true)
    writer.busy = false
    if not ok or type(db) ~= "table" then return nil end
    db.home = out
    writer.writes = writer.writes + 1
    if plan.full then writer.stamped = true end
    return out
end

-- ── The hold ────────────────────────────────────────────────────────────────

-- Surfaces ask for the realm every frame, so an answer is held until an input or the clock changes
-- it. One that rests on the older stores is not held, since those change with no input here moving.
-- A miss is held for `MISS_HOLD_SECONDS` without reading the inputs.
local MISS_HOLD_SECONDS = 1
local INPUTS = { "regionKey", "version", "name", "level", "rowsOff", "carried", "n", "d", "guid",
    "file", "home", "switched", "unsettled", "supposed", "market" }
local hold = { inputs = {} }
local missHold = {}
local inputPool = {}
local depth = 0
-- `lastUpload` is false once no realm to share under was found; `lastNamed` is the last one named, and
-- `lastNormal` the last that was no Hardcore one. A realm that appears or changes is announced.
local edge = {}

function hold.frameClock()
    local now = BBB.PlainValue(clientCall(rawget(_G, "GetTime")))
    if finite(now) then return now end
    return nil
end

-- Where the ruleset can name the market: Korea or Taiwan once the website has opened it, and
-- Hardcore always, since its characters keep records of their own while it is shut.
function hold.switched(self, region)
    if MARKETS[region or ""] == nil then return false end
    return hardcoreRegion(region) or clientCall(self.ForeverRegionOpen, self, region) == true
end

-- Whether an unsettled region may still turn out to be another. Not on Hardcore in the Americas and
-- Europe, nor once Battle.net has named Korea or Taiwan: there only the two witnesses do not agree
-- yet, which matters to nothing but what is shared.
function hold.supposed(self, region)
    if not hardcoreRegion(region) then return true end
    if region ~= "HC-KR" and region ~= "HC-TW" then return false end
    return clientCall(self.RegionVia, self) ~= "battlenet"
end

function hold.read(self, into)
    local level = tonumber(BBB.PlainValue(clientCall(_G.UnitLevel, "player")))
    if not finite(level) or level <= 0 then level = nil end
    into.level = level
    local regionKey = clientCall(self.GetUploadRegionKey, self)
    into.regionKey = type(regionKey) == "string" and regionKey or nil
    into.version = clientCall(self.GetGameVersion, self)
    into.switched = hold.switched(self, into.regionKey)
    into.unsettled = into.switched and clientCall(self.RegionUnsettled, self) == true
    into.supposed = into.unsettled and hold.supposed(self, into.regionKey)
    into.market = into.switched and clientCall(marketName, into.regionKey) or nil
    into.name = nonEmpty(clientCall(self.GetPlayerName, self))
    into.rowsOff = clientCall(self.HelperRealmRowsOff, self) == true
    into.carried = clientCall(self.HelperRealmRowsSource, self) or false
    into.n = BBB.PlainValue(clientCall(_G.GetNormalizedRealmName))
    into.d = BBB.PlainValue(clientCall(_G.GetRealmName))
    local silenced = into.rowsOff and into.version == "forever"
    local guid = not silenced and BBB.PlainValue(clientCall(_G.UnitGUID, "player")) or nil
    into.guid = type(guid) == "string" and guid or nil
    local file = record.file()
    into.file = file or false
    local home = file and rawget(file, "home")
    into.home = type(home) == "table" and home or nil
end

function hold.same(a, b)
    for i = 1, #INPUTS do
        local field = INPUTS[i]
        if a[field] ~= b[field] then return false end
    end
    return true
end

function clock.holds(self, due, blind)
    if not (due or blind) then return true end
    local now = clock.server(self)
    if blind then return now == nil end
    return now ~= nil and now < due
end

function hold.keep(res, live, inputs, written)
    if res.standIn and not written then
        hold.res = nil
        return
    end
    hold.res, hold.live, hold.due, hold.blind = res, live, res.due, res.blind
    for i = 1, #INPUTS do hold.inputs[INPUTS[i]] = inputs[INPUTS[i]] end
end

function hold.resolveFrom(self, inputs)
    hold.read(self, inputs)
    if hold.res and hold.same(inputs, hold.inputs) and clock.holds(self, hold.due, hold.blind) then
        return hold.res, hold.live, false
    end
    local res, live = decide(self, inputs)
    hold.keep(res, live, inputs)
    return res, live, true
end

-- The answer now rests on the record just written, not on the older stores.
function hold.wrote(res, written, live, inputs)
    if not written then return end
    if inputs then
        hold.keep(res, live, inputs, true)
    elseif hold.res ~= res then
        return
    end
    hold.inputs.file, hold.inputs.home = record.file() or false, written
end

local function resolve(self, fresh)
    local now = hold.frameClock()
    if not fresh and missHold.res and now and now >= missHold.at
        and now - missHold.at < MISS_HOLD_SECONDS then
        -- These end most misses, so a held miss gives way at once when one changes.
        local regionKey = clientCall(self.GetUploadRegionKey, self)
        if type(regionKey) ~= "string" then regionKey = nil end
        if regionKey == missHold.live.regionKey and clock.holds(self, missHold.res.due)
            and hold.switched(self, regionKey) == missHold.live.switched
            and (not missHold.live.unsettled or clientCall(self.RegionUnsettled, self) == true)
            and (clientCall(self.HelperRealmRowsOff, self) == true) == missHold.live.rowsOff
            and (clientCall(self.HelperRealmRowsSource, self) or false) == missHold.carried then
            return missHold.res, missHold.live, true
        end
    end
    missHold.res, missHold.missing = nil, nil
    depth = depth + 1
    local inputs = inputPool[depth]
    if not inputs then
        inputs = {}
        inputPool[depth] = inputs
    end
    local ok, res, live, computed = pcall(hold.resolveFrom, self, inputs)
    depth = depth - 1
    if not ok then error(res, 0) end
    if computed then
        local okWrite, written = pcall(writer.persist, self, res, live)
        if okWrite then hold.wrote(res, written, live, inputs) end
    end
    if res.upload == nil and now then
        missHold.res, missHold.at, missHold.live = res, now, live
        missHold.carried = inputs.carried
    end
    local upload = not live.unsettled and res.upload and res.upload.name or nil
    local before, named = edge.lastUpload, edge.lastNamed
    edge.lastUpload = upload or false
    if upload ~= nil then edge.lastNamed = upload end
    if upload ~= nil and not BBB.IsHardcoreRealm(upload) then edge.lastNormal = upload end
    if upload ~= nil and (before == false or (named ~= nil and named ~= upload)) then
        -- `Core.lua` settles again for a realm named late or anew; the argument says whether there
        -- was none before.
        local announce = BBB.OnRealmEdge
        if type(announce) == "function" then pcall(announce, BBB, before == false) end
    end
    return res, live, false
end

-- ── What `Constants.lua`'s accessors call ───────────────────────────────────
-- The upload realm fails closed; the known realm only keys local lookups.

local ladder = {}

function ladder.upload(self)
    local upload = (resolve(self)).upload
    return upload and upload.name
end

function ladder.known(self)
    local known = (resolve(self)).known
    return known and known.name
end

function ladder.display(self)
    local res = resolve(self)
    if res.known == nil then return nil end
    return res.display
end

-- The realm that keys the player's own scan, which reading named it, and an id key to move under
-- it. Without an upload realm it answers only where the player's own sweep is the only source of
-- prices, and in a region only supposed. In Korea and Taiwan an id key can be left from before the
-- website opened them.
function ladder.scan(self, region)
    local res, live = resolve(self)
    if region ~= nil and region ~= live.regionKey then return nil end
    local scan = res.scan
    local here = scan ~= nil and (live.unsettled
        or clientCall(self.LocalSweepOnlyMarket, self, live.regionKey) == true)
    if res.upload then
        return res.upload.name, "upload", scan and (here or live.switched) and scan.move or nil
    end
    if not (here and scan.name) then return nil end
    return scan.name, scan.kind, nil
end

local function missingParts(self, res, live)
    local missing = {}
    if res.upload == nil or live.unsettled then missing[#missing + 1] = "realm" end
    if live.regionKey == nil then missing[#missing + 1] = "region" end
    if clientCall(self.GetUploadFaction, self) == nil then missing[#missing + 1] = "faction" end
    if live.name == nil then missing[#missing + 1] = "name" end
    return missing
end

-- May be asked every frame, so the parts missing are held with a held miss. `fresh` resolves past
-- one. No page reads `source`, `note` and `clientNamed`: they show a test, or a /dump, which reading
-- named the realm.
function ladder.state(self, fresh)
    local res, live, timed = resolve(self, fresh == true)
    local missing = timed and missHold.missing or nil
    if not missing then
        missing = missingParts(self, res, live)
        if missHold.res == res then missHold.missing = missing end
    end
    local parts = {}
    for i, part in ipairs(missing) do parts[i] = part end
    return { realm = res.realm, source = res.source, note = res.note,
        confirmed = res.confirmed == true, clientNamed = res.clientNamed == true,
        missing = parts }
end

local function namesSurname(prefix, region, name, nameRegion, version)
    return type(name) == "string" and #name > #prefix and name:sub(1, #prefix) == prefix
        and version == "forever" and (region == nil or baseRegion(nameRegion) == region)
end

local function surnameKnown(self, first, separator)
    first, separator = BBB.PlainValue(first), BBB.PlainValue(separator)
    if type(first) ~= "string" or type(separator) ~= "string" then return false end
    local region = baseRegion(clientCall(self.GetUploadRegionKey, self))
    local prefix = first .. separator
    local db = record.file()
    local home = db and rawget(db, "home")
    if type(home) == "table" and home.v == RECORD_SHAPE
        and namesSurname(prefix, region, home.name, home.region, home.gameVersion) then
        return true
    end
    local global = type(self.db) == "table" and self.db.global or nil
    local roster = type(global) == "table" and global.characters or nil
    if type(roster) ~= "table" then return false end
    for _, row in pairs(roster) do
        if type(row) == "table"
            and namesSurname(prefix, region, row.name, row.region, row.gameVersion) then
            return true
        end
    end
    return false
end

-- Whether a known character's full name is `first` plus a surname, which means the client dropped
-- the surname. Must not read the realm or the name, since `GetPlayerName` calls it.
function ladder.surnameKnown(self, first, separator)
    local ok, known = pcall(surnameKnown, self, first, separator)
    return ok and known == true
end

shared.install(ladder)

--- Arms the record writer and saves what this character's identity now calls for.
function BBB:RecordIdentityWitness()
    writer.armed = true
    if not began.armed then
        -- An answer held from before the character file loaded does not count as the session's
        -- start.
        began.armed, hold.res = true, nil
    end
    local before = writer.writes
    local okResolve, res, live = pcall(resolve, self, true)
    if not okResolve then return false end
    local ok, written = pcall(writer.persist, self, res, live)
    if ok then hold.wrote(res, written) end
    return writer.writes ~= before
end

--- Keys the own scan's local store only: never a sentence, an upload or another store. `kind` is
--- "upload", "known" or "id"; `idKey` is an id key to move under the realm.
function BBB:OwnScanRealm(region)
    local ok, realm, kind, idKey = pcall(ladder.scan, self, region)
    if not ok then return nil end
    return realm, kind, idKey
end

--- WoW Forever can report Hardcore late. The realm that files this character while the ruleset reads
--- the other way: its region's Hardcore market, or on Hardcore the realm that this session named
--- before, else the one that the client or the realm id's row names. Nil where none is known.
function BBB:OtherRulesetRealm()
    local ok, res, live = pcall(resolve, self)
    if not ok or live.version ~= "forever" or live.region == nil then return nil end
    if live.hardcore then
        local before = edge.lastNormal or res.before
        return not BBB.IsHardcoreRealm(before) and before or nil
    end
    local names = MARKETS["HC-" .. live.region]
    return names and plausible(names.hardcore) or nil
end

--- For `/bbb realm forget`. Answers whether there was a record to clear.
function BBB:ForgetIdentityRecord()
    local db = record.file()
    local cleared = db ~= nil and rawget(db, "home") ~= nil
    if cleared then db.home = nil end
    hold.res, missHold.res, missHold.missing = nil, nil, nil
    pcall(resolve, self, true)
    return cleared
end
