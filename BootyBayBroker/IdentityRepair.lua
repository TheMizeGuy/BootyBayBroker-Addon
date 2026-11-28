-- IdentityRepair.lua — Retail and WoW Forever only (no other manifest lists this file).
-- The keys the local stores are written under, taken from the known realm
-- (BBB:GetKnownRealmName) so that none is ever the realm placeholder, and the repair of
-- what an earlier build wrote under that placeholder: a market key "UnknownRealm-<Faction>",
-- a character key "<REGION or local>/UnknownRealm/<Name>", a data key
-- "<REGION>/UnknownRealm-<Faction>", a roster or registry row under such a key, or a
-- schematics stamp with no owner. The pass runs once the world has loaded with the realm
-- known, and again whenever the upload realm names itself late (BBB.OnRealmSettled).
-- Each store's own file owns its repair (STORE_REPAIRS); each is idempotent, touches only
-- the placeholder shapes (and the own scan's id key, ScanPrices.lua), leaves a store it
-- cannot read alone, and never writes over what the real key already holds.
--
-- The pass has two halves. What this session held while no realm was known lands under the
-- known realm, save guided buying's rows, which take a market only once the identity is
-- established (below), never a realm only known. What an earlier build left under the
-- placeholder moves only on an established identity (`ctx.legacy`): the upload realm is the
-- known realm and the faction is one, since a move is one way and a key no reading vouches
-- for would strand it. A placeholder key names no realm and no character, so each move also
-- needs the account's own records to say who could have written it (`ctx.marketDecidable`
-- and the rest, read once a pass and only where a placeholder row is there to move).
local _, BBB = ...

local PLACEHOLDER = "UnknownRealm"

local function callable(value) return type(value) == "function" end

local function ask(self, name, ...)
    local fn = self[name]
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, self, ...)
    if not ok then return nil end
    return value
end

local function text(value)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

local function knownRealm(self)
    local realm = text(ask(self, "GetKnownRealmName"))
    if realm == nil or realm == PLACEHOLDER then return nil end
    return realm
end

-- The character's faction where it names a market: Alliance or Horde, and Neutral on
-- Retail, where a Pandaren is neutral until it picks a side. An unreadable faction is
-- none, never the "Neutral" a sentence shows for it.
local function factionOf(self)
    local faction = text(ask(self, "GetUploadFaction"))
    if faction == "Alliance" or faction == "Horde" then return faction end
    if faction == "Neutral" and ask(self, "GetGameVersion") == "retail" then return faction end
    return nil
end

--- This character's market key, `<Realm>-<Faction>` from the known realm, or nil while no
--- realm or faction is known. A local store's key; never an upload's.
function BBB:KnownMarketKey()
    local realm, faction = knownRealm(self), factionOf(self)
    if not (realm and faction) then return nil end
    return realm .. "-" .. faction
end

--- GetRealmKey's shape from the known realm (with the faction where the house is
--- faction-split), or nil.
function BBB:KnownRealmKey()
    if self.IS_CLASSIC then return self:KnownMarketKey() end
    return knownRealm(self)
end

--- GetCharacterKey's shape, `<REGION>/<Realm>/<Name>`, from the known realm, or nil.
function BBB:KnownCharacterKey()
    local key = text(ask(self, "GetCharacterKey"))
    if key then return key end
    local region, realm = text(ask(self, "GetUploadRegionKey")), knownRealm(self)
    local name = text(ask(self, "GetPlayerName"))
    if not (region and realm and name) then return nil end
    return region .. "/" .. realm .. "/" .. name
end

-- ── Who the placeholder can have meant ──────────────────────────────────────

local function baseRegion(region)
    return type(region) == "string" and region:match("(%u%u)$") or nil
end

local function globalTable(self, name)
    local ok, value = pcall(function() return self.db.global[name] end)
    if ok and type(value) == "table" then return value end
    return nil
end

local function profileTable(self, section, name)
    local ok, value = pcall(function() return self.db.profile[section][name] end)
    if ok and type(value) == "table" then return value end
    return nil
end

-- The realm a stored row or key names, normalized, or nil where it names none: the
-- placeholder is no realm, so a row an earlier build wrote under it is never a candidate.
local function realRealm(value)
    if type(value) ~= "string" then return nil end
    local ok, realm = pcall(BBB.PlausibleRealmName, value)
    if ok and type(realm) == "string" then return realm end
    return nil
end

local FACTIONS = { Alliance = true, Horde = true, Neutral = true }

-- A market-keyed store's key, `<Realm>-<Faction>` or a bare realm: its realm and faction.
local function keyParts(key)
    if type(key) ~= "string" then return nil, nil end
    local realm, faction = key:match("^(.+)%-(%a+)$")
    if realm and FACTIONS[faction] then return realRealm(realm), faction end
    return realRealm(key), nil
end

-- How long a roster row an earlier build wrote under the placeholder stands for a character
-- of the account: one not captured since is a deleted character's, or one whose client
-- still answers the placeholder and so never writes a real row to replace it.
local PLACEHOLDER_ROW_SECONDS = 30 * 24 * 60 * 60

-- A roster or registry key an earlier build wrote under the placeholder.
local function placeholderRow(key, r)
    if type(key) == "string" and (key:find("^[^/]*/" .. PLACEHOLDER .. "/")
        or key:find("^[^/]*/" .. PLACEHOLDER .. "%-") or key:find("^[^/]*/" .. PLACEHOLDER .. "$")) then
        return true
    end
    return type(r) == "table" and r.normalizedRealm == PLACEHOLDER
end

-- Whether a placeholder row was captured within PLACEHOLDER_ROW_SECONDS of `now`; a pass
-- with no clock cannot tell, and keeps it.
local function placeholderFresh(r, field, now)
    if type(now) ~= "number" then return true end
    local at = tonumber(type(r) == "table" and r[field])
    if not at or at ~= at or at >= math.huge then return false end
    return now - at < PLACEHOLDER_ROW_SECONDS
end

-- The faction a placeholder market key names, and whether it is one: "UnknownRealm-<Faction>"
-- or, where the key carries no faction, "UnknownRealm".
local function placeholderMarket(key)
    if key == PLACEHOLDER then return true, nil end
    local faction = type(key) == "string" and key:match("^" .. PLACEHOLDER .. "%-(%a+)$") or nil
    if faction and FACTIONS[faction] then return true, faction end
    return false, nil
end

-- What the account's records say about who could have written a placeholder row, read in
-- one walk over the roster, the realm registry, the keys of every store kept per market,
-- guided buying's rows and the warehouse's character keys:
--   seen         a roster or registry row of this region and game version names a realm, so
--                the records are kept on this install and their silence is evidence;
--   sameFaction  another realm stands beside this one for this faction (a record whose
--                faction cannot be told, or a neutral house's, counts for every faction);
--   anyFaction   another realm stands beside this one at all;
--   namesake     a character of this name stands on another realm or region;
--   outageSame   another character wrote under the placeholder too, for this faction (as
--                above), and its rows can still say so: a roster row under the placeholder
--                captured within PLACEHOLDER_ROW_SECONDS, or a guided-buying row, which
--                leaves at its own retention;
--   outageAny    such a character, of any faction;
--   otherName    any row names a character of another name.
local function evidence(ctx)
    local e = rawget(ctx, "evidence")
    if e then return e end
    e = { seen = false, sameFaction = false, anyFaction = false, namesake = false,
        outageSame = false, outageAny = false, otherName = false }
    rawset(ctx, "evidence", e)
    local self = ctx.addon
    local function another(realm, faction, region)
        if realm == nil or (realm == ctx.realm and (region == nil or region == ctx.region)) then
            return false
        end
        e.anyFaction = true
        if faction == nil or faction == ctx.faction or faction == "Neutral" then
            e.sameFaction = true
        end
        return true
    end
    local function outage(faction)
        e.outageAny = true
        if faction == nil or faction == ctx.faction or faction == "Neutral" then
            e.outageSame = true
        end
    end
    local function named(name)
        if name ~= ctx.name then e.otherName = true end
    end
    local function row(key, r, isCharacter)
        if type(r) ~= "table" or r.gameVersion ~= ctx.version then return end
        if isCharacter then named(r.name) end
        local realm = realRealm(r.normalizedRealm or r.realm)
        if realm == nil then
            if isCharacter and r.name ~= ctx.name and placeholderRow(key, r)
                and baseRegion(r.region) == ctx.region
                and placeholderFresh(r, "capturedAt", ctx.now) then
                outage(r.faction)
            end
            return
        end
        local region = baseRegion(r.region)
        if region == ctx.region then e.seen = true end
        if another(realm, r.faction, region) and isCharacter and r.name == ctx.name then
            e.namesake = true
        end
    end
    for key, r in pairs(globalTable(self, "characters") or {}) do row(key, r, true) end
    for key, r in pairs(globalTable(self, "realms") or {}) do row(key, r, false) end
    for _, store in ipairs({ profileTable(self, "logistics", "ignored") or false,
        globalTable(self, "mailAllowedRecipients") or false,
        globalTable(self, "auctioningTerms") or false }) do
        for key in pairs(store or {}) do another(keyParts(key)) end
    end
    local shopping = globalTable(self, "shopping")
    local claims = shopping and type(shopping.claims) == "table" and shopping.claims or {}
    for _, rows in ipairs({ shopping and shopping.pending or false, claims.booked or false,
        claims.consumed or false }) do
        if type(rows) == "table" then
            for _, r in ipairs(rows) do
                if type(r) == "table" then
                    if another(keyParts(r.realmFaction)) and r.character == ctx.name then
                        e.namesake = true
                    end
                    if r.character ~= ctx.name then
                        named(r.character)
                        local held, faction = placeholderMarket(r.realmFaction)
                        if held then outage(faction) end
                    end
                end
            end
        end
    end
    for _, r in ipairs(profileTable(self, "warehouse", "rules") or {}) do
        local char = type(r) == "table" and r.char or nil
        local prefix, realm, name = nil, nil, nil
        if type(char) == "string" then prefix, realm, name = char:match("^([^/]+)/([^/]+)/(.+)$") end
        if name ~= nil then named(name) end
        realm = realRealm(realm)
        if realm then
            another(realm, nil, prefix ~= "local" and baseRegion(prefix) or nil)
            if name == ctx.name and (realm ~= ctx.realm
                or (prefix ~= "local" and prefix ~= ctx.regionKey)) then
                e.namesake = true
            end
        end
    end
    return e
end

-- The account-wide answers a store's repair reads, each false off an established identity
-- and computed on first use.
local decide = {}

-- A key "UnknownRealm-<Faction>" is this market's: no other realm of the faction, and no
-- other character of it wrote under the placeholder while its rows can still say so.
function decide.marketDecidable(ctx)
    if not (ctx.faction and ctx.region and ctx.version) then return false end
    local e = evidence(ctx)
    return e.seen and not e.sameFaction and not e.outageSame
end

-- A neutral house's placeholder market is this realm's: no other realm at all, and no other
-- character wrote under the placeholder.
function decide.realmDecidable(ctx)
    if not (ctx.region and ctx.version) then return false end
    local e = evidence(ctx)
    return e.seen and not e.anyFaction and not e.outageAny
end

-- An install no desktop app ever wrote keeps no roster or registry, so there this
-- character's own established identity is the evidence for the rows that carry its name.
local function ownEstablished(ctx)
    if ask(ctx.addon, "IsStandalone") ~= true then return false end
    local state = ask(ctx.addon, "IdentityState")
    local realm = type(state) == "table" and state.realm or nil
    return realm == "first-hand" or realm == "recalled"
end

-- A character key "<...>/UnknownRealm/<Name>", or a claim's bare `character`, is this
-- character's: no character of this name stands anywhere else.
function decide.nameDecidable(ctx)
    if not (ctx.name and ctx.region and ctx.version) then return false end
    local e = evidence(ctx)
    return (e.seen or ownEstablished(ctx)) and not e.namesake
end

-- A stamp that names no owner is this character's: the roster names it and no one else,
-- and no row anywhere names another character. Read on its own, stopping at a second
-- character: an account of several keeps such stamps for good, and this is asked at every
-- login.
function decide.ownerDecidable(ctx)
    if not (ctx.name and ctx.region and ctx.version) then return false end
    local mine = false
    for _, r in pairs(globalTable(ctx.addon, "characters") or {}) do
        local realm = type(r) == "table" and realRealm(r.normalizedRealm or r.realm) or nil
        if realm ~= nil then
            if mine or r.name ~= ctx.name or realm ~= ctx.realm
                or baseRegion(r.region) ~= ctx.region or r.gameVersion ~= ctx.version then
                return false
            end
            mine = true
        end
    end
    return mine and not evidence(ctx).otherName
end

local DECIDE = { __index = function(ctx, key)
    local rule = decide[key]
    if rule == nil then return nil end
    local value = rawget(ctx, "legacy") == true and rule(ctx) == true
    rawset(ctx, key, value)
    return value
end }

-- What every store repair is handed, or nil while no realm is known.
local function context(self)
    local realm = knownRealm(self)
    if not realm then return nil end
    local faction = factionOf(self)
    local regionKey = text(ask(self, "GetUploadRegionKey"))
    local ctx = {
        addon = self,
        realm = realm,
        faction = faction,
        name = text(ask(self, "GetPlayerName")),
        regionKey = regionKey,
        region = baseRegion(regionKey),
        version = text(ask(self, "GetGameVersion")),
        market = faction and (realm .. "-" .. faction) or nil,
        realmKey = self:KnownRealmKey(),
        character = self:KnownCharacterKey(),
        placeholderMarket = faction and (PLACEHOLDER .. "-" .. faction) or nil,
        now = ask(self, "ServerNow"),
    }
    if self.IS_CLASSIC then
        ctx.placeholderRealmKey = ctx.placeholderMarket
    else
        ctx.placeholderRealmKey = PLACEHOLDER
    end
    ctx.legacy = faction ~= nil and text(ask(self, "GetUploadRealmName")) == realm
    return setmetatable(ctx, DECIDE)
end

-- ── The stores this file repairs itself ─────────────────────────────────────

-- The scanners' last visit: a diagnostic record each visit replaces, so a placeholder
-- key is cleared rather than guessed.
local function repairLastVisit(self)
    local scanner = globalTable(self, "scanner")
    local visit = scanner and scanner.lastVisit
    local key = type(visit) == "table" and visit.key or nil
    if type(key) ~= "string" then return 0 end
    if not (key:find("^[^/]*/" .. PLACEHOLDER .. "%-") or key:find("^[^/]*/" .. PLACEHOLDER .. "$")) then
        return 0
    end
    visit.key = nil
    return 1
end

-- The remembered auctioning terms, a re-creatable cache: this faction's placeholder market,
-- and on WoW Forever the neutral house's, moves to the real one where that holds none, and
-- is dropped where it does; a placeholder another character could have written stays.
local function repairTerms(self, ctx)
    if ctx.legacy ~= true then return 0 end
    local store = globalTable(self, "auctioningTerms")
    if not store then return 0 end
    local count = 0
    local function fold(from, to, decidable)
        if type(from) ~= "string" or type(to) ~= "string" or from == to then return end
        if store[from] == nil or not decidable then return end
        if store[to] == nil then store[to] = store[from] end
        store[from] = nil
        count = count + 1
    end
    if ctx.placeholderMarket and store[ctx.placeholderMarket] ~= nil then
        fold(ctx.placeholderMarket, ctx.market, ctx.marketDecidable)
    end
    local neutral = PLACEHOLDER .. "-Neutral"
    if ctx.version ~= "retail" and store[neutral] ~= nil then
        fold(neutral, ctx.realm .. "-Neutral", ctx.realmDecidable)
    end
    return count
end

-- The roster row and the realm registry row a client that answered the placeholder as its
-- realm left: re-created under the real key by every session, so once this character's
-- real rows stand they only offer the desktop app a realm that does not exist. Another
-- character's goes when that character's own login finds its real row standing, or once
-- PLACEHOLDER_ROW_SECONDS pass with no capture of it.
local function repairRoster(self, ctx)
    local count = 0
    local characters = globalTable(self, "characters")
    local realms = globalTable(self, "realms")
    for _, store in ipairs({ { characters or false, "capturedAt" },
        { realms or false, "lastSeen" } }) do
        for key, r in pairs(store[1] or {}) do
            if placeholderRow(key, r) and not placeholderFresh(r, store[2], ctx.now) then
                store[1][key] = nil
                count = count + 1
            end
        end
    end
    if ctx.legacy ~= true or ctx.regionKey == nil then return count end
    if characters and ctx.name and ctx.character
        and type(characters[ctx.character]) == "table" then
        local key = ctx.regionKey .. "/" .. PLACEHOLDER .. "/" .. ctx.name
        if characters[key] ~= nil then
            characters[key] = nil
            count = count + 1
        end
    end
    if realms and ctx.realmKey and ctx.placeholderRealmKey then
        local key = ctx.regionKey .. "/" .. ctx.placeholderRealmKey
        if realms[key] ~= nil and type(realms[ctx.regionKey .. "/" .. ctx.realmKey]) == "table" then
            realms[key] = nil
            count = count + 1
        end
    end
    return count
end

-- ── The pass ────────────────────────────────────────────────────────────────

-- Each store's own repair, looked up by name and contained: `fn(self, ctx)` answers how
-- many entries it moved, re-keyed or dropped.
local STORE_REPAIRS = {
    "AHBuyRepairRealmRows",         -- AHBuy.lua: purchase claims and pending attempts
    "LogisticsRepairRealmKey",      -- Logistics.lua: the skip list
    "MailAllowRepairRealmKey",      -- MailAdapter.lua: the recipient allow-list
    "WarehouseRepairRealmKey",      -- Warehouse.lua: this character's rules
    "CraftSchematicsRepairStamps",  -- CraftSchematics.lua: the recency stamps
    "CraftKnownMirror",             -- CraftQueue.lua: this character's copy of its known recipes
    "ScanStoreRepairRealmKey",      -- ScanPrices.lua: the own scan's local store, by its id key
}

local OWN_REPAIRS = {
    { name = "lastVisit", fn = repairLastVisit },
    { name = "auctioningTerms", fn = repairTerms },
    { name = "roster", fn = repairRoster },
}

-- `settling` holds while the realm edge's chain runs behind a pass that just ran.
local state = { runs = 0, legacyRuns = 0, faults = 0, world = false, settling = false,
    counts = {} }

local function tally(name, count)
    if type(count) == "number" and count > 0 then
        state.counts[name] = (state.counts[name] or 0) + count
    end
end

-- Answers whether a realm was known, and whether the identity was established enough for
-- what an earlier build left.
local function run(self)
    local ctx = context(self)
    if not ctx then return false, false end
    for _, name in ipairs(STORE_REPAIRS) do
        local fn = self[name]
        if callable(fn) then
            local ok, count = pcall(fn, self, ctx)
            if ok then tally(name, count) else state.faults = state.faults + 1 end
        end
    end
    for _, own in ipairs(OWN_REPAIRS) do
        local ok, count = pcall(own.fn, self, ctx)
        if ok then tally(own.name, count) else state.faults = state.faults + 1 end
    end
    state.runs = state.runs + 1
    if ctx.legacy then state.legacyRuns = state.legacyRuns + 1 end
    return true, ctx.legacy == true
end

--- Run the pass now. Answers false while no realm is known.
function BBB:RepairIdentityStores()
    return (run(self))
end

-- The recovery of what the game showed (MailHistory.lua) books held buyer invoices
-- against guided buying's claims, so every run of it, at the login and at the realm edge,
-- finds the claims an earlier build stamped with the placeholder re-keyed first.
local recover = BBB.RecoverKeptObservations
if callable(recover) then
    function BBB:RecoverKeptObservations(...)
        if not state.settling then pcall(run, self or BBB) end
        return recover(self, ...)
    end
end

-- Kept so a file loaded before this one keeps its hook, and replaceable the same way by
-- one loaded after it. The repair runs first, so every hook chained before it reads the
-- repaired keys.
local previousSettled = BBB.OnRealmSettled
function BBB.OnRealmSettled(self)
    pcall(run, self or BBB)
    if callable(previousSettled) then
        state.settling = true
        pcall(previousSettled, self)
        state.settling = false
    end
end

-- Once per session after the world has loaded, at the first loading screen that finds the
-- identity established; until then each loading screen lands what this session held and
-- tries again, and the realm edge covers a session that names its realm later.
local create = rawget(_G, "CreateFrame")
if callable(create) then
    local ok, frame = pcall(create, "Frame")
    if ok and type(frame) == "table" and callable(frame.RegisterEvent)
        and callable(frame.SetScript) then
        pcall(frame.SetScript, frame, "OnEvent", function()
            if state.world then return end
            local okRun, _, established = pcall(run, BBB)
            if okRun and established then state.world = true end
        end)
        pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
    end
end

if type(BBB._seams) == "table" then
    BBB._seams.IdentityRepairState = function()
        local counts = {}
        for name, count in pairs(state.counts) do counts[name] = count end
        return { runs = state.runs, legacyRuns = state.legacyRuns, faults = state.faults,
            world = state.world, counts = counts }
    end
end
