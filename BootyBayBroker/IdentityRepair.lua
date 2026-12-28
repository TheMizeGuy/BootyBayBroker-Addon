-- Retail and WoW Forever: keys for the local stores from the known realm, and the repair of rows
-- once saved under the placeholder "UnknownRealm".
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

-- Neutral only on Retail, where a Pandaren has no side until it picks one. An unreadable faction is
-- nil, never the "Neutral" a sentence shows.
local function factionOf(self)
    local faction = text(ask(self, "GetUploadFaction"))
    if faction == "Alliance" or faction == "Horde" then return faction end
    if faction == "Neutral" and ask(self, "GetGameVersion") == "retail" then return faction end
    return nil
end

--- From the known realm, so for local stores only and never for an upload.
function BBB:KnownMarketKey()
    local realm, faction = knownRealm(self), factionOf(self)
    if not (realm and faction) then return nil end
    return realm .. "-" .. faction
end

function BBB:KnownRealmKey()
    if self.IS_CLASSIC then return self:KnownMarketKey() end
    return knownRealm(self)
end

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

-- The placeholder is no realm, so it answers nil.
local function realRealm(value)
    if type(value) ~= "string" then return nil end
    local ok, realm = pcall(BBB.PlausibleRealmName, value)
    if ok and type(realm) == "string" then return realm end
    return nil
end

local FACTIONS = { Alliance = true, Horde = true, Neutral = true }

local function keyParts(key)
    if type(key) ~= "string" then return nil, nil end
    local realm, faction = key:match("^(.+)%-(%a+)$")
    if realm and FACTIONS[faction] then return realRealm(realm), faction end
    return realRealm(key), nil
end

-- A placeholder roster row not captured for this long is a deleted character's, or one whose client
-- never names its realm.
local PLACEHOLDER_ROW_SECONDS = 30 * 24 * 60 * 60

local function placeholderRow(key, r)
    if type(key) == "string" and (key:find("^[^/]*/" .. PLACEHOLDER .. "/")
        or key:find("^[^/]*/" .. PLACEHOLDER .. "%-") or key:find("^[^/]*/" .. PLACEHOLDER .. "$")) then
        return true
    end
    return type(r) == "table" and r.normalizedRealm == PLACEHOLDER
end

-- With no clock the row counts as fresh and is kept.
local function placeholderFresh(r, field, now)
    if type(now) ~= "number" then return true end
    local at = tonumber(type(r) == "table" and r[field])
    if not at or at ~= at or at >= math.huge then return false end
    return now - at < PLACEHOLDER_ROW_SECONDS
end

local function placeholderMarket(key)
    if key == PLACEHOLDER then return true, nil end
    local faction = type(key) == "string" and key:match("^" .. PLACEHOLDER .. "%-(%a+)$") or nil
    if faction and FACTIONS[faction] then return true, faction end
    return false, nil
end

-- What the account's records say about who could have written a placeholder row:
-- - `seen`: rows here do name realms, so their silence is evidence.
-- - `sameFaction`, `anyFaction`: another realm is on record; an unknown or neutral faction counts
--   for both.
-- - `namesake`: a character of this name exists on another realm.
-- - `outageSame`, `outageAny`: another character recently wrote under the placeholder too.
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

-- Moving an older row cannot be undone, so each answer is false off an established identity
-- (`ctx.legacy`) or where another character could have written the row.
local decide = {}

-- No other realm of this faction, and no other character of it that wrote under the placeholder.
function decide.marketDecidable(ctx)
    if not (ctx.faction and ctx.region and ctx.version) then return false end
    local e = evidence(ctx)
    return e.seen and not e.sameFaction and not e.outageSame
end

-- A neutral house belongs to no faction, so no other realm at all may be on record.
function decide.realmDecidable(ctx)
    if not (ctx.region and ctx.version) then return false end
    local e = evidence(ctx)
    return e.seen and not e.anyFaction and not e.outageAny
end

-- Without the desktop app there is no roster or registry, so this character's own established
-- identity is the evidence for rows that carry its name.
local function ownEstablished(ctx)
    if ask(ctx.addon, "IsStandalone") ~= true then return false end
    local state = ask(ctx.addon, "IdentityState")
    local realm = type(state) == "table" and state.realm or nil
    return realm == "first-hand" or realm == "recalled"
end

function decide.nameDecidable(ctx)
    if not (ctx.name and ctx.region and ctx.version) then return false end
    local e = evidence(ctx)
    return (e.seen or ownEstablished(ctx)) and not e.namesake
end

-- A stamp without an owner is this character's only where the account knows no other. Stops at the
-- second character, since this is asked at every login.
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

-- Nil while no realm is known.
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

-- Each visit replaces this diagnostic record, so a placeholder key is cleared, not guessed.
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

-- A cache the client can fill again: where the real key already holds terms, the placeholder's are
-- dropped.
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

-- Placeholder rows would only offer the desktop app a realm that does not exist. Each goes once its
-- own character's real row stands, or after `PLACEHOLDER_ROW_SECONDS` without a capture.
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

-- ── What was filed under the other of Korea and Taiwan ──────────────────────

-- Deep enough for a record's own fields, whose deepest is whom a shopping list is for
-- (`shopping.lists.byId[id].who`). Item names are many and hold no key.
local REKEY_DEPTH, REKEY_SKIP = 5, { itemNames = true }

local function regionOf(key)
    return key:match("^HC%-%u%u") or key:match("^%u%u")
end

-- Respells the keys and words of `t` that `to` answers a new one for. A key already taken keeps what
-- it holds, and the old one stays. Answers how many changed.
local function rekey(t, to, depth)
    local keys, count = {}, 0
    for key, value in pairs(t) do
        if type(key) == "string" and to(key) then keys[#keys + 1] = key end
        if type(value) == "table" then
            if depth < REKEY_DEPTH and not REKEY_SKIP[key] then
                count = count + rekey(value, to, depth + 1)
            end
        elseif type(value) == "string" and to(value) then
            t[key], count = to(value), count + 1
        end
    end
    for _, key in ipairs(keys) do
        local new = to(key)
        if t[new] == nil then
            t[new], t[key], count = t[key], nil, count + 1
            local record = t[new]
            if type(record) == "table" and record.region == regionOf(key) then
                record.region = regionOf(new)
            end
        end
    end
    return count
end

-- In everything this account and this character saved.
local function rekeySaved(self, to)
    local db, count = self.db, 0
    for _, root in ipairs({ function() return db.global end, function() return db.profile end,
        function() return _G.BootyBayBrokerCharDB end }) do
        local ok, held = pcall(root)
        if ok and type(held) == "table" then count = count + rekey(held, to, 1) end
    end
    return count
end

local function switchedRegion(self)
    if self:GetGameVersion() ~= "forever"
        or not (self:ForeverRegionOpen("KR") or self:ForeverRegionOpen("TW")) then
        return nil
    end
    local region = baseRegion(self:GetUploadRegionKey())
    return (region == "KR" or region == "TW") and region or nil
end

-- A Taiwanese client calls itself Korean, so before the website opened the two regions Taiwan's
-- realms were filed under `KR`. The name says whose a realm is, whoever wrote the row. The auction
-- house's tabs put a word before a character's key ("bought KR/...", UI/HouseFeeds.lua). The scans
-- filed under a realm id are `ScanStoreRepairRealmKey`'s.
local function taiwanKey(value)
    local word, rest = value:match("^(%l* ?)KR(/CAMWOWTW%d.*)$")
    return rest and word .. "TW" .. rest or nil
end

--- Files what was saved of Taiwan's realms under `KR` as Taiwan's. Once one of the two regions is
--- open, and before a capture writes under the right key.
function BBB:MoveTaiwanKeys()
    if switchedRegion(self) == nil then return end
    rekeySaved(self, taiwanKey)
    local home = type(_G.BootyBayBrokerCharDB) == "table" and _G.BootyBayBrokerCharDB.home or nil
    if type(home) == "table" and home.region == "KR" and type(home.normalizedRealm) == "string"
        and taiwanKey("KR/" .. home.normalizedRealm) then
        home.region = "TW"
    end
end

local TWIN = { KR = { "KR1", "TW", "TW4" }, TW = { "TW4", "KR", "KR1" } }

-- What this character saved for itself while it was taken for the other region's, once its own is
-- certain. A character recorded there is another one of the same name.
local function repairSupposed(self, ctx)
    local twin = ctx.legacy == true and self:RegionCertain() == true and TWIN[ctx.region] or nil
    if twin == nil or not ctx.character then return 0 end
    local realm, named = ctx.realm:gsub("^CAMWOW" .. twin[1], "CAMWOW" .. twin[3])
    if named == 0 or not ctx.name then return 0 end
    local supposed = (ctx.regionKey:match("^HC%-") or "") .. twin[2] .. "/" .. realm .. "/" .. ctx.name
    if (globalTable(self, "characters") or {})[supposed] ~= nil then return 0 end
    return rekeySaved(self, function(value)
        local word, key = value:match("^(%l* ?)(%u.*)$")
        return key == supposed and word .. ctx.character or nil
    end)
end

-- ── The pass ────────────────────────────────────────────────────────────────

-- Each is `fn(self, ctx)` and answers how many entries it changed. It must be safe to run again and
-- never overwrite what the real key holds.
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
    { name = "supposed", fn = repairSupposed },
}

-- `settling`: the hooks behind `OnRealmSettled` are running, and the pass has just run.
local state = { runs = 0, legacyRuns = 0, faults = 0, world = false, settling = false,
    counts = {} }

local function tally(name, count)
    if type(count) == "number" and count > 0 then
        state.counts[name] = (state.counts[name] or 0) + count
    end
end

-- Answers whether a realm was known, and whether older rows could be moved.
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

function BBB:RepairIdentityStores()
    return (run(self))
end

-- Recovery matches kept invoices against guided buying's claims, so placeholder claims must be
-- re-keyed first.
local recover = BBB.RecoverKeptObservations
if callable(recover) then
    function BBB:RecoverKeptObservations(...)
        if not state.settling then pcall(run, self or BBB) end
        return recover(self, ...)
    end
end

-- Chained: the repair runs first, so the hooks set before this file read repaired keys.
local previousSettled = BBB.OnRealmSettled
function BBB.OnRealmSettled(self)
    pcall(run, self or BBB)
    if callable(previousSettled) then
        state.settling = true
        pcall(previousSettled, self)
        state.settling = false
    end
end

-- Every loading screen tries again until one finds the identity established.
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
