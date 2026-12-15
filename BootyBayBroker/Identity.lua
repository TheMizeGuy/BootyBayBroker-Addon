-- Identity.lua — the realm rule, on Retail and WoW Forever (no other manifest lists this
-- file): docs/superpowers/specs/2026-11-20-identity-resilience.md § 3 and § 4. Two origins
-- name this character's realm, and only as read live: the client's two name calls, whose
-- word is an agreeing pair, and the realm id in the player's own GUID, which names a realm
-- only where a row names the id (WoW Forever). The character file's record (`home`) keeps the
-- realm last established, the origins that named it and the last dispute; it upholds,
-- withholds or is recalled, and never names a realm the session's readings did not.
-- Constants.lua's realm accessors answer through the resolution below: the upload realm,
-- which fails closed, and the known realm, which keys local lookups.
local _, BBB = ...

local shared = rawget(BBB, "_identityShared")
BBB._identityShared = nil
if type(shared) ~= "table" or type(shared.install) ~= "function" then return end

local clientCall = BBB.ClientCall
local SHIPPED_ROWS = type(shared.rows) == "table" and shared.rows or {}

local CHARACTER_GLOBAL = "BootyBayBrokerCharDB"
local RECORD_SHAPE = 4
-- The longest name or realm spelling the record keeps; a realm name is held to it anyway.
local RECORD_TEXT_MAX_BYTES = 64
-- Both 24-hour tests: the day after a contradiction, and a word said live across a day.
local DAY_SECONDS = 86400

-- The wire flavour each of this manifest's two game versions stores in the older stores
-- (Ledger.lua's market, the professions identity), for their stand-in.
local WIRE_FLAVOR = { retail = "mainline", forever = "forever" }
local DISPUTE_ORIGINS = { client = true, guid = true, both = true }
local EMPTY = {}

local function plausible(v)
    return BBB.PlausibleRealmName(v)
end

-- Two names are one realm when they are equal without case and punctuation.
local function realmKey(v)
    local name = plausible(v)
    if not name then return nil end
    return BBB.FoldCase((name:gsub("%p", "")))
end

local function nonEmpty(v)
    if type(v) == "string" and not v:match("^%s*$") then return v end
    return nil
end

-- The base code of an upload region key: "US", or the code after a mode prefix ("HC-US").
local function baseRegion(region)
    if type(region) ~= "string" then return nil end
    return region:match("^(%u%u)$") or region:match("^%a+%-(%u%u)$")
end

local function wholeId(n)
    if type(n) == "number" and n > 0 and n < 2 ^ 53 and n == math.floor(n) then return n end
    return nil
end

local function finite(n)
    return type(n) == "number" and n == n and n > -math.huge and n < math.huge
end

-- ── The readings ────────────────────────────────────────────────────────────

local read = {}

-- The client's two calls: an agreeing pair is its word, spelled for upload as Retail's
-- normalized call answers it (as the client's names were always uploaded there) and
-- normalized on WoW Forever, whose keys carry a faction after a hyphen. One call alone is
-- no word, only a realm known where nothing else names one; a pair that disagrees is
-- neither.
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

-- The id this session read, held for the region it was read in while the client hides
-- the GUID again (one Lua session is one character); a GUID that reads always replaces it,
-- and the switch forgets it on WoW Forever, whose rows it silences. Answers the id and
-- whether it is that held one.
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

-- The row naming `id`'s realm in `region`, a carried row winning for its id.
function rows.at(self, region, id)
    local ok, carried = BBB.ClientCallAll(self.HelperRealmRow, self, region, id)
    if ok and carried ~= nil then return carried end
    local shipped = SHIPPED_ROWS[region]
    return type(shipped) == "table" and shipped[id] or nil
end

-- A rowed id's candidate on WoW Forever: the realm its row names, in the row's spelling.
function rows.candidate(self, live, id)
    if live.version ~= "forever" or live.rowsOff or not (id and live.region) then return nil end
    local display = rows.at(self, live.region, id)
    local key = realmKey(display)
    if not key then return nil end
    return { key = key, name = plausible(display), display = display }
end

-- Whether a row of `region` for an id other than `except` names the realm `key`. A
-- shipped row counts even where a carried row re-spells its id: a carried row adds or
-- re-spells, and never makes a realm the table knew unknown.
function rows.name(self, region, key, except)
    if not (region and key) then return false end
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

-- A stored display spelling, where it is a realm name naming the realm `key` names.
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

-- `home` read as a record of this shape: nil where it is none, a field has the wrong type
-- or a realm field names no realm.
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

-- Whether a parsed record is this live character's: its region, game version and full
-- name (where the name reads), and a live level not below the recorded one.
function record.holds(parsed, live)
    if parsed.region ~= live.region or parsed.version ~= live.version then return false end
    if live.name ~= nil and parsed.name ~= live.name then return false end
    return not (parsed.level and live.level and live.level < parsed.level)
end

-- The name the older stores were written under, for a session that cannot read its own:
-- the professions identity's, else the one gold series key's.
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

-- Before this moment only the client's own names keyed the older stores on WoW Forever:
-- every release since the client build that blanked them keys them from the id's row.
record.CLIENT_NAMED_BEFORE = 1795198920

-- The gold series' two scales as GoldSeries.lua stores them, each with the most cells its
-- window holds; a local day ends in UTC up to 14 hours past its own boundary, the widest
-- offset that file files a day by.
record.SERIES_SCALES = {
    { values = "hourly", last = "lastHour", seconds = 3600, slack = 0, cells = 168 },
    { values = "daily", last = "lastDay", seconds = DAY_SECONDS, slack = 14 * 3600, cells = 90 },
}
-- No build filed a gold series bucket before this moment: an earlier last bucket is corrupt.
record.SERIES_FIRST = 1735689600

-- Whether a gold series entry holds a balance read before CLIENT_NAMED_BEFORE: an observed
-- cell whose bucket had ended by then. A cell's bucket is the scale's last one less its
-- distance from the end; a scale that is no window the store writes (a cell that is not a
-- number, more cells than it holds, a last bucket before any it filed) is no evidence.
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

-- The older stores, for a file that holds no record: the realm they name, and whether they
-- stand in as a realm the client established. At least two must name a plausible realm,
-- and every one that does must agree with the others and with the live name, region and
-- game version; a store under the placeholder is skipped. Retail's were only ever written
-- from the client's names; WoW Forever's only where the gold series keeps a balance read
-- under that realm's own key before the client stopped naming it.
function record.legacy(db, live)
    local flavor = WIRE_FLAVOR[live.version]
    local name = live.name or record.storedName(db)
    if not (flavor and live.region and type(name) == "string") then return nil end
    local votes, display, refused = {}, nil, false
    local function vote(realm, agrees)
        local key = realmKey(realm)
        if not key then return end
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

-- ── The resolution (§ 3) ────────────────────────────────────────────────────

local rule = {}

local function copyOf(t)
    local out = {}
    for k, v in pairs(t) do out[k] = v end
    return out
end

-- The day after a contradiction: for 24 hours after one was last live nothing keys an upload
-- where E rests on one origin or there is no E. A realm both origins established is never
-- withheld this way, nor by a dispute the id took part in while the switch has the id
-- silenced. An unreadable clock has not seen the day pass.
function rule.withheld(E, D, now, rowsOff)
    if D == nil or (E and E.byC and E.byG) then return false end
    if rowsOff and D.origin ~= "client" then return false end
    return now == nil or now - D.at < DAY_SECONDS
end

function rule.established(X, byC, byG, id)
    return { key = X.key, name = X.name, display = X.display, id = id, byC = byC, byG = byG }
end

-- The dispute a contradiction live now leaves, or the standing one where the clock
-- cannot stamp it.
function rule.dispute(D, now, origin, X, id, since)
    if now == nil then return D end
    return { origin = origin, key = X and X.key, name = X and X.name, id = id, since = since,
        at = now }
end

function rule.firstHand(out, E)
    out.E, out.upload, out.state = E, E, "first-hand"
    return out
end

-- A session the day after a contradiction withholds writes nothing, save that a candidate
-- from the origin other than the disputer ends the disputer's running day toward
-- prevailing: since is cleared, and at is not refreshed (the disputer did not speak).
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

-- A candidate from the other origin starts the disputer's day over.
local function dayOver(D)
    if not D then return nil end
    local over = copyOf(D)
    over.since = nil
    return over
end

-- The other origin named E and `o` names X against it: a conflict, until `o` has given X
-- live across a day with the other giving no candidate in between, when X prevails. Tested
-- before the day after a contradiction, which never withholds it.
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

-- X, E's realm, named by `o`: E is upheld and `o` joins by first; the disputer giving it
-- ends its dispute, and only an origin that had already named E alone can be withheld.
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

-- The three numbered lines. C and G are the client's and the id's candidates, I the live
-- id, E and D the established realm and the dispute the session began from. Answers the
-- state, the upload realm, and the E and D the record is to hold after the session; a
-- conflict leaves E as it found it, and a withheld session (`still`) changes nothing.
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
            -- The id's own row was re-spelled: E takes the new spelling, by stands and gains
            -- the id.
            local respelled = copyOf(E)
            respelled.key, respelled.name, respelled.display = X.key, X.name, X.display
            respelled.byG = true
            -- The live id now gives E's realm: a dispute the id raised is over.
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

-- The scan key on WoW Forever, the realm part of the own scan's local key where no upload
-- realm is named: the known realm where it is established and this session does not
-- contradict it (a pair's candidate, the id's row or another id than the one it was last
-- seen with), else the id key, "#" and the session's id, which no realm parser accepts.
-- Answers its `id` key wherever the session read one.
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

-- The realm established when the session began, for `moved`: read at the first resolution
-- once the record writer is armed, so after the character file has loaded.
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

-- The display spelling of the known realm: the row's as written, else the pair's display
-- name, else the stored one; one call alone spells only a realm it alone names.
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

-- The next moment one of the 24-hour tests could change this answer: the end of a
-- dispute's day and the end of its day toward prevailing.
function clock.due(due, D, now)
    if not D or not now then return due end
    for _, at in ipairs({ D.at, D.since }) do
        if finite(at) and at + DAY_SECONDS > now and (not due or at + DAY_SECONDS < due) then
            due = at + DAY_SECONDS
        end
    end
    return due
end

-- One resolution from the raw inputs: the answer, and the plan of what the record is to
-- hold where it should change.
local function decide(self, inputs)
    local live = { region = baseRegion(inputs.regionKey), regionKey = inputs.regionKey,
        version = inputs.version, name = inputs.name, level = inputs.level,
        rowsOff = inputs.rowsOff }
    local pair, single = read.client(inputs.n, inputs.d, live.version)
    local res = { clientNamed = false }
    if not (live.region and WIRE_FLAVOR[live.version]) then
        -- No row can be read and no record checked: the client's own name is the known realm.
        local known = pair or single
        res.realm, res.known = "unresolved", known
        res.source = known and "client" or nil
        res.display = known and known.display
        return res, live
    end
    local I, heldId = read.liveId(live, inputs.guid)
    local G = rows.candidate(self, live, I)
    -- The scan key reads the session's id before a held id is narrowed to upholding.
    local sessionId, sessionG = I, G
    local okParse, parsed = pcall(record.parse, inputs.home)
    if not okParse then parsed = nil end
    local mine = parsed ~= nil and record.holds(parsed, live)
    local E, D, standIn, stores = nil, nil, false, nil
    if mine then E, D = parsed.E, parsed.D end
    if not E and inputs.file then
        -- They stand in only where no record is this character's; otherwise, and where they
        -- are no attestation, they establish nothing and name only the known realm.
        local okLegacy, legacy, attested = pcall(record.legacy, inputs.file, live)
        if okLegacy and legacy and attested and not mine then
            E, standIn = legacy, true
        elseif okLegacy then
            stores = legacy
        end
    end
    -- A held id only upholds: it reads as live where its row names E's realm, or where it
    -- is unrowed and E was last seen with it, and is no reading anywhere else.
    if heldId and not (E and ((G and G.key == E.key) or (not G and I == E.id))) then
        I, G = nil, nil
    end
    if not began.set and began.armed and inputs.file and live.name then
        began.set, began.key = true, E and E.key or nil
    end
    local C, mismatch = pair, false
    if C and live.version == "forever" and (G or (E and E.byG))
        and not rows.name(self, live.region, C.key, nil) then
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
        -- The record cannot be held to a name: nothing keys an upload and nothing is
        -- written; the known realm is the one both origins name live where they agree, else
        -- the record's, else the one speaking origin's candidate.
        upload = nil
        if res.realm == "first-hand" then res.realm = "unresolved" end
        if not (C and G and C.key == G.key) then known = E or known end
        res.note = "unnamed"
    elseif res.realm == "recalled" and not upload then
        res.note = "uncorroborated"
    elseif upload and began.key and upload.key ~= began.key then
        res.note = "moved"
    elseif mismatch then
        res.note = "mismatch"
    end
    res.scan = rule.scan(live, known, known ~= nil and known ~= unestablished, C, sessionId,
        sessionG)
    -- The id key to move into the upload realm's: the session's id where it agrees with that
    -- realm, its row naming it or, unrowed, the id the realm is established with now.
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
    if live.name ~= nil and #live.name <= RECORD_TEXT_MAX_BYTES then
        if not out.still and out.state ~= "recalled" then
            res.plan = { E = out.E, D = out.D, full = out.state == "first-hand", from = inputs.home,
                kept = mine and parsed or nil }
        elseif standIn then
            -- The first resolution of any kind keeps the realm the older stores stood in for.
            res.plan = { E = E, from = inputs.home }
        end
    end
    return res, live
end

-- ── The record writer (§ 4) ─────────────────────────────────────────────────

-- Armed by Bridge.lua's RecordRealm; then every resolution whose inputs changed writes
-- what it calls for where it differs from the record, and a first-hand session's stamp
-- once a session. Never uploaded, never consent-gated.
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
    local out = { v = RECORD_SHAPE, region = live.region, gameVersion = live.version,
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

-- A record's fields besides `by` and `dispute`.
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

-- Writes what `res` calls for; answers the record written, or nil.
function writer.persist(self, res, live)
    local plan = res and res.plan
    if not (writer.armed and plan) or writer.busy then return nil end
    local file = record.file()
    local raw = file and rawget(file, "home")
    local stored = type(raw) == "table" and raw or nil
    -- A record written since this answer was computed is a newer input than the plan's.
    if stored ~= plan.from then return nil end
    clientCall(self.GetGameVersion, self)
    if BBB.INTERFACE == nil then return nil end
    local makeDb = BBB.CharacterDb
    if type(makeDb) ~= "function" then return nil end
    local out = writer.compose(live, plan)
    if writer.same(stored, out) and not (plan.full and not writer.stamped) then return nil end
    -- A record naming nothing is written only over something that is no record.
    if raw == nil and not (out.normalizedRealm or out.dispute) then return nil end
    if stored and plan.kept and not plan.full then
        -- A conflict or an unresolved session changes this character's record in its
        -- dispute alone.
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

-- A resolution is held beside the raw inputs it was computed from, the clock moment one of
-- the 24-hour tests would change it, and whether the clock read; a held answer asks the
-- client only for those inputs and allocates nothing. An answer the older stores stood in
-- for is not held: those stores move without a field here changing. A miss is held,
-- inputs unread, for MISS_HOLD_SECONDS of the client's frame clock and not at all where
-- that clock cannot be read: a hover over an unresolved session must not ask a dozen
-- client calls a frame.
local MISS_HOLD_SECONDS = 1
local INPUTS = { "regionKey", "version", "name", "level", "rowsOff", "carried", "n", "d", "guid",
    "file", "home" }
local hold = { inputs = {} }
local missHold = {}
local inputPool = {}
local depth = 0
-- `lastUpload` is false once a computation found no upload realm, and `lastNamed` the realm
-- last named: either arms the realm edge.
local edge = {}

function hold.frameClock()
    local now = BBB.PlainValue(clientCall(rawget(_G, "GetTime")))
    if finite(now) then return now end
    return nil
end

function hold.read(self, into)
    local level = tonumber(BBB.PlainValue(clientCall(_G.UnitLevel, "player")))
    if not finite(level) or level <= 0 then level = nil end
    into.level = level
    local regionKey = clientCall(self.GetUploadRegionKey, self)
    into.regionKey = type(regionKey) == "string" and regionKey or nil
    into.version = clientCall(self.GetGameVersion, self)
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

-- Whether the clock still stands where an answer was computed: short of the moment one of
-- the 24-hour tests would change it, and as unreadable as it was where it was.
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

-- Resolved from the inputs, or answered from the hold where none of them changed.
function hold.resolveFrom(self, inputs)
    hold.read(self, inputs)
    if hold.res and hold.same(inputs, hold.inputs) and clock.holds(self, hold.due, hold.blind) then
        return hold.res, hold.live, false
    end
    local res, live = decide(self, inputs)
    hold.keep(res, live, inputs)
    return res, live, true
end

-- After a write the record is the answer's own output: the answer is held beside it, and
-- the older stores it may have stood in for are not read again.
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
        -- Never past a change in the upload region's reading: a build or a ruleset that
        -- answers again ends most misses, and the heal it starts reads the identity at once.
        -- Nor past the website's switch or carried rows changing, which are answered at once.
        local regionKey = clientCall(self.GetUploadRegionKey, self)
        if type(regionKey) ~= "string" then regionKey = nil end
        if regionKey == missHold.live.regionKey and clock.holds(self, missHold.res.due)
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
    local upload = res.upload and res.upload.name
    local before, named = edge.lastUpload, edge.lastNamed
    edge.lastUpload = upload or false
    if upload ~= nil then edge.lastNamed = upload end
    if upload ~= nil and (before == false or (named ~= nil and named ~= upload)) then
        -- Core.lua settles once more for a realm named late, or named anew; told whether no
        -- upload realm was named just before.
        local announce = BBB.OnRealmEdge
        if type(announce) == "function" then pcall(announce, BBB, before == false) end
    end
    return res, live, false
end

-- ── The accessors Constants.lua answers through ─────────────────────────────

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

-- The own scan's realm, which reading named it and the id key to move, for this client's
-- own region only: the upload realm wherever one is named; else, only on a market where the
-- player's own sweep alone prices (LocalSweepOnlyMarket), the scan key. The id key to move
-- is answered on such a market alone, beside the upload realm.
function ladder.scan(self, region)
    local res, live = resolve(self)
    if region ~= nil and region ~= live.regionKey then return nil end
    local scan = res.scan
    local here = scan ~= nil and clientCall(self.LocalSweepOnlyMarket, self, live.regionKey) == true
    if res.upload then return res.upload.name, "upload", here and scan.move or nil end
    if not (here and scan.name) then return nil end
    return scan.name, scan.kind, nil
end

-- Which of realm, region, faction and name cannot key an upload, from the readings the
-- answer was resolved from.
local function missingParts(self, res, live)
    local missing = {}
    if res.upload == nil then missing[#missing + 1] = "realm" end
    if live.regionKey == nil then missing[#missing + 1] = "region" end
    if clientCall(self.GetUploadFaction, self) == nil then missing[#missing + 1] = "faction" end
    if live.name == nil then missing[#missing + 1] = "name" end
    return missing
end

-- A surface may ask this every frame: on a miss held by the clock the parts missing are
-- held with it, so the question costs what the held resolution costs. `fresh` resolves
-- past a held miss.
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

-- Whether this file's record or the account roster knows a WoW Forever character in this
-- region whose full name is `first`, the separator and a surname: then `first` alone is a
-- surname the client lost. Reads no realm and no name, so GetPlayerName may ask it.
function ladder.surnameKnown(self, first, separator)
    local ok, known = pcall(surnameKnown, self, first, separator)
    return ok and known == true
end

shared.install(ladder)

--- Arms the record writer and writes this character file's record where a resolution
--- past any held miss calls for it (§ 4). From then on every resolution whose inputs
--- changed writes what it calls for, at login or later. Bridge.lua's RecordRealm calls it
--- at every identity settle.
function BBB:RecordIdentityWitness()
    writer.armed = true
    if not began.armed then
        -- The session begins here: an answer held from before the file loaded is not it.
        began.armed, hold.res = true, nil
    end
    local before = writer.writes
    local okResolve, res, live = pcall(resolve, self, true)
    if not okResolve then return false end
    local ok, written = pcall(writer.persist, self, res, live)
    if ok then hold.wrote(res, written) end
    return writer.writes ~= before
end

--- The realm the own scan's local store is keyed by (the spec's § 3, the scan key), which
--- reading named it ("upload", "known" or "id") and the id key to move into the upload
--- realm's, or nil; nothing for a region that is not this client's. Never a realm for a
--- sentence, an upload or any other store.
function BBB:OwnScanRealm(region)
    local ok, realm, kind, idKey = pcall(ladder.scan, self, region)
    if not ok then return nil end
    return realm, kind, idKey
end

--- Clears this character's record on the player's word (`/bbb realm forget`), then resolves
--- once from the live readings and the older stores. Answers whether a record was cleared.
function BBB:ForgetIdentityRecord()
    local db = record.file()
    local cleared = db ~= nil and rawget(db, "home") ~= nil
    if cleared then db.home = nil end
    hold.res, missHold.res, missHold.missing = nil, nil, nil
    pcall(resolve, self, true)
    return cleared
end
