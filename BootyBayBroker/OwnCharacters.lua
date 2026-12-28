-- Which of the account's stored characters stand on this one's side, what each knows and holds, and
-- which of them the player forgot. Retail and WoW Forever only.

local _, BBB = ...

-- Seconds after a login before the other characters' goods are read.
local LOGIN_DELAY = 3
-- GetProfessions' slots on WoW Forever, which has the most.
local PROFESSION_SLOTS = 7
-- More than the stores hold characters between them, so no mark still in use is dropped.
local FORGOTTEN_MAX = 300
local PLACES = { "bags", "bank", "mail", "auctions" }

local function callable(value) return type(value) == "function" end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

local function text(value)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

local function whole(value)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value or value < 0 or value >= 2 ^ 31
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function ownKey()
    return text(ask("KnownCharacterKey")) or text(ask("GetCharacterKey"))
end

local function ownFaction() return text(ask("GetUploadFaction")) end

-- ── The side ────────────────────────────────────────────────────────────────

-- A side is one region, ruleset and faction: on WoW Forever a house, its prices and its mail belong
-- to one. The client files one account's characters of one ruleset under several inner realm names
-- ("CAMWOW US1 Realm 10 RP", "CAMWOW US2 Realm 11 RP"), so such a name is read for its ruleset and
-- never compared or shown. Hardcore needs no word, since the region token keeps its characters
-- apart.
local RULESETS = {
    pve = function(faction) return BBB.FormatLabel("OWN_SIDE_PVE", "PvE %s", faction) end,
    pvp = function(faction) return BBB.FormatLabel("OWN_SIDE_PVP", "PvP %s", faction) end,
    rp = function(faction) return BBB.FormatLabel("OWN_SIDE_RP", "RP %s", faction) end,
    rppvp = function(faction) return BBB.FormatLabel("OWN_SIDE_RPPVP", "RP PvP %s", faction) end,
    hardcore = function(faction) return faction end,
}
local FACTIONS = {
    Alliance = function() return BBB.LocaleLabel("FARMS_FACTION_ALLIANCE", "Alliance") end,
    Horde = function() return BBB.LocaleLabel("FARMS_FACTION_HORDE", "Horde") end,
}
-- A world keyed under a region other than its cluster's shares no house.
local CLUSTER_REGION = { us = "US", au = "US", eu = "EU", tw = "TW", kr = "KR" }

-- Whether `realm` is a WoW Forever world, and the ruleset it declares. The whole name is matched,
-- so "RP PvP" is `rppvp` and never `rp` or `pvp`. Must agree with the website's
-- foreverRealmName.ts.
local function worldOf(realm, region)
    local name = BBB.PlausibleRealmName(realm)
    if name == nil then return false end
    local cluster, declared = BBB.FoldCase(name):match("^camwow(%l%l)%d%d?realm%d%d?(%l+)$")
    if cluster == nil or RULESETS[declared] == nil then return false end
    local home = CLUSTER_REGION[cluster]
    if home ~= nil and home ~= region:match("(%u%u)$") then return true end
    return true, declared
end

-- The key every spelling of one realm shares.
local function realmKey(realm)
    local name = BBB.PlausibleRealmName(realm)
    return name and BBB.FoldCase((name:gsub("%p", ""))) or nil
end

-- The parts of a stored key, worked out once a key; `realm` is as `realmKey` spells it.
local places = {}

local function placeOf(key)
    if type(key) ~= "string" then return nil end
    local place = places[key]
    if place == nil then
        local region, realm, name = key:match("^([^/]+)/([^/]+)/(.+)$")
        if region == nil then return nil end
        place = { region = region, realm = realmKey(realm), name = name }
        place.world, place.ruleset = worldOf(realm, region)
        places[key] = place
    end
    return place
end

-- nil where the ruleset or a faction is unknown; the caller then goes by one realm.
local function sideBySide(mine, myFaction, theirs, faction)
    if mine.ruleset == nil or theirs.ruleset == nil then return nil end
    if mine.region ~= theirs.region or mine.ruleset ~= theirs.ruleset then return false end
    if not myFaction or not faction then return nil end
    return myFaction == faction
end

--- Whether the character's realm is a WoW Forever world, whose name is never shown; its side, equal
--- for two characters of one side; and the side's words ("RP Alliance"). The last two are nil where
--- the ruleset or the faction is unknown.
function BBB:CharacterSide(key, faction)
    local place = placeOf(key)
    if place == nil or not place.world then return false end
    local word = FACTIONS[faction or ""]
    if place.ruleset == nil or word == nil then return true end
    return true, place.region .. ":" .. place.ruleset .. ":" .. faction, RULESETS[place.ruleset](word())
end

--- true or false between two WoW Forever worlds; nil for any other realm name, or a faction no
--- record names, where the caller goes by one realm.
function BBB:OnThisSide(key, faction)
    local me = ownKey()
    local mine, theirs = placeOf(me), placeOf(key)
    if mine == nil or theirs == nil then return nil end
    if key == me and mine.ruleset ~= nil then return true end
    if faction == nil and mine.ruleset ~= nil and theirs.ruleset ~= nil then
        local head = ask("DashboardKnownCharacter", key, me)
        faction = type(head) == "table" and head.faction or nil
    end
    return sideBySide(mine, ownFaction(), theirs, faction)
end

-- `sideBySide`, else one realm of one region whose factions are not known to differ.
local function isMine(head, mine, myFaction)
    local theirs = placeOf(head.key)
    if mine == nil or theirs == nil then return false end
    local side = sideBySide(mine, myFaction, theirs, head.faction)
    if side ~= nil then return side end
    if theirs.region ~= mine.region or theirs.realm ~= mine.realm then return false end
    return head.faction == nil or myFaction == nil or head.faction == myFaction
end

-- A connected realm is an auction market. Mail and transfer advice still use isMine.
function BBB:RetailHoldingMarket(me, key)
    if self.Warband == nil or self:GetGameVersion() ~= "retail" then return nil end
    local mine, theirs = placeOf(me), placeOf(key)
    if not mine or not mine.realm or not theirs or not theirs.realm or mine.region ~= theirs.region
        or mine.region ~= self:GetUploadRegionKey() or mine.world or theirs.world then return "unknown" end
    if mine.realm == theirs.realm then return "here" end
    local api = _G.C_AutoComplete
    local realms = type(api) == "table" and BBB.PlainValue(BBB.ClientCall(api.GetAutoCompleteRealms))
    if type(realms) == "table" then
        for i = 1, math.min(128, #realms) do
            if realmKey(BBB.PlainValue(realms[i])) == theirs.realm then return "here" end
        end
    end
    return "regional"
end

-- ── What this character knows of itself ─────────────────────────────────────

-- Read while the world is up and kept, because the roll-up is written as the character leaves it,
-- when the client may no longer answer. `read` is set once this session has asked.
local held = {}

-- Readings taken before the game named the character are its own; gaps are filled from its last
-- roll-up.
local function claim()
    local me = ownKey()
    if me == nil or held.key == me then return me end
    if held.key ~= nil then held = {} end
    held.key = me
    local before = ask("DashboardKnownCharacter", me, me)
    if type(before) == "table" then
        for _, field in ipairs({ "class", "level", "skills", "disenchant" }) do
            if held[field] == nil then held[field] = before[field] end
        end
    end
    return me
end

local function pack(...) return { n = select("#", ...), ... } end

-- `{ [skill line] = { rank, max } }`, or nil where the calls are absent or a filled slot cannot be
-- read.
local function readSkills()
    local list, info = rawget(_G, "GetProfessions"), rawget(_G, "GetProfessionInfo")
    if not callable(list) or not callable(info) then return nil end
    local slots = pack(pcall(list))
    if slots[1] ~= true then return nil end
    local out = {}
    for i = 2, math.min(slots.n, PROFESSION_SLOTS + 1) do
        if type(slots[i]) ~= "nil" then
            local index = whole(slots[i])
            local row = index ~= nil and pack(pcall(info, index)) or { false }
            local rank, most, line = whole(row[4]), whole(row[5]), whole(row[8])
            if row[1] ~= true or rank == nil or most == nil or line == nil then return nil end
            out[line] = { rank = rank, max = most }
        end
    end
    return out
end

-- Empty slots, or a spell not in the book, may only mean that the client has not filled them yet.
-- They overwrite an earlier yes only right after the client said its skill lines changed (`said`).
local function refresh(said)
    claim()
    held.read = true
    local skills = readSkills()
    if skills ~= nil and (said or next(skills) ~= nil) then held.skills = skills end
    local state = ask("DisenchantKnownState")
    if state == "known" then
        held.disenchant = true
    elseif state == "unlearned" and (said or held.disenchant == nil) then
        held.disenchant = false
    end
end

local function readSelf()
    local level = whole(BBB.ClientCall(rawget(_G, "UnitLevel"), "player"))
    if level ~= nil and level > 0 then held.level = level end
    local _, _, class = BBB.ClientCallAll(rawget(_G, "UnitClass"), "player")
    class = text(BBB.PlainValue(class))
    if class ~= nil then held.class = class end
end

local recall -- defined with the forgotten below

--- What the playing character knows of itself, for its roll-up; each field is nil where nothing has
--- said it.
function BBB:OwnCharacterFacts()
    if claim() == nil then return nil end
    recall()
    if not held.read then refresh(false) end
    readSelf()
    return { class = held.class, level = held.level, faction = ownFaction(),
        disenchant = held.disenchant, skills = held.skills }
end

-- ── The forgotten ───────────────────────────────────────────────────────────

local NONE = {}

local function mapOf(holder, name)
    local map = holder and rawget(holder, name)
    return type(map) == "table" and map or NONE
end

-- Read raw: the account file, the Dashboard's section of it (nil where there is none), its item
-- snapshots and the roster.
local function stores()
    local ok, global = pcall(function() return BBB.db.global end)
    if not ok or type(global) ~= "table" then return nil, nil, NONE, NONE end
    local section = rawget(global, "dashboard")
    if type(section) ~= "table" then section = nil end
    return global, section, mapOf(section, "items"), mapOf(global, "characters")
end

local function forgottenMarks()
    local _, section = stores()
    local marks = section and rawget(section, "forgotten")
    if type(marks) == "table" then return marks, section end
    return nil
end

--- A mark in `db.global.dashboard.forgotten` holds until a record newer than it, or the character's
--- own login. `seenAt` is when the character was last seen, looked up where the caller passes none.
function BBB:CharacterForgotten(key, seenAt)
    local marks = forgottenMarks()
    local at = marks and key ~= nil and tonumber(marks[key]) or nil
    if at == nil or key == ownKey() then return false end
    if seenAt == nil then
        local head = ask("DashboardKnownCharacter", key, ownKey())
        seenAt = type(head) == "table" and head.at or nil
    end
    return (tonumber(seenAt) or 0) <= at
end

local function capMarks(marks)
    local keys = {}
    for key in pairs(marks) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b)
        local at, other = tonumber(marks[a]) or 0, tonumber(marks[b]) or 0
        if at ~= other then return at > other end
        return tostring(a) < tostring(b)
    end)
    for i = FORGOTTEN_MAX + 1, #keys do marks[keys[i]] = nil end
end

-- ── The others of this side ─────────────────────────────────────────────────

local function lastSeenFirst(a, b)
    if (a.at or 0) ~= (b.at or 0) then return (a.at or 0) > (b.at or 0) end
    return a.key < b.key
end

-- The playing character is left out, since its own records change all the time.
local function copyOf(map, me)
    local seen = { n = 0, of = {} }
    for key, value in pairs(map) do
        if key ~= me then seen.of[key], seen.n = value, seen.n + 1 end
    end
    return seen
end

local function unchanged(seen, map, me)
    local n = 0
    for key, value in pairs(map) do
        if key ~= me then
            if seen.of[key] ~= value then return false end
            n = n + 1
        end
    end
    return n == seen.n
end

local roll = {}

-- The other characters of this side, last seen first, and the side's keys by folded name. Cached
-- until a record it was read from changes, because a search asks after each seller it lists. The
-- client may name the game version late, so that counts too.
local function others(me, faction)
    if me == nil then return NONE, NONE end
    local _, section, items, roster = stores()
    local marks, rollups, version = forgottenMarks() or NONE, mapOf(section, "rollup"), ask("GetGameVersion")
    if roll.me == me and roll.faction == faction and roll.version == version
        and unchanged(roll.marks, marks, me)
        and unchanged(roll.rollups, rollups, me) and unchanged(roll.items, items, me)
        and unchanged(roll.roster, roster, me) then
        return roll.list, roll.named
    end
    local list, mine = {}, placeOf(me)
    for _, head in ipairs(ask("DashboardKnownCharacters", me) or {}) do
        if isMine(head, mine, faction)
            and not (marks[head.key] ~= nil and BBB:CharacterForgotten(head.key, head.at or 0)) then
            list[#list + 1] = head
        end
    end
    table.sort(list, lastSeenFirst)
    local named = { [BBB.FoldCase(mine and mine.name or "")] = { me } }
    for _, head in ipairs(list) do
        local name = BBB.FoldCase(head.name)
        named[name] = named[name] or {}
        table.insert(named[name], head.key)
    end
    roll = { me = me, faction = faction, version = version, list = list, named = named,
        marks = copyOf(marks, me),
        rollups = copyOf(rollups, me), items = copyOf(items, me), roster = copyOf(roster, me) }
    return list, named
end

-- ── Who holds an item ───────────────────────────────────────────────────────

-- The other characters' goods by item, a character a frame. `members` where the index stands:
-- each `{ key, name, places = { { place, at, counts, dated, bound, listed } }, kept }`, `dated` when a letter
-- brought an item its mailbox reading does not hold (MailOnWay.lua), `listed` the listings of an item one
-- by one, so that one past its end leaves the answer on its own, `kept` how many units of an item the
-- character needs itself (OwnNeeds.lua), and the roster row's three readings; `list`, the answer of
-- `others` it was read for. Either changing drops the index. `building` the pass under way.
local index = {}

local function add(counts, id, n) counts[id] = (counts[id] or 0) + n end

local function readPlace(place, reading)
    local out = { place = place, at = reading.at, counts = {}, dated = {} }
    for _, row in ipairs(reading.rows or {}) do
        local id, n = tonumber(row[1]), tonumber(row[2])
        if id ~= nil and n ~= nil and n > 0 then
            if place == "auctions" then
                out.listed = out.listed or {}
                out.listed[id] = out.listed[id] or {}
                table.insert(out.listed[id], { count = n, band = tonumber(row[4]) or 0, ends = row[5],
                    at = row.at or reading.at })
            else
                -- The reading's own rows come first; of several letters the oldest dates the item.
                if row.at ~= nil and (out.counts[id] == nil or out.dated[id] ~= nil) then
                    out.dated[id] = math.min(out.dated[id] or row.at, row.at)
                end
                add(out.counts, id, n)
                if row[3] == true then
                    out.bound = out.bound or {}
                    add(out.bound, id, n)
                end
            end
        end
    end
    return out
end

local function readMember(head)
    local _, _, _, roster = stores()
    local entry = roster[head.key]
    local member = { key = head.key, name = head.name, places = {} }
    if type(entry) == "table" then
        member.inventory, member.auctions, member.mail = entry.inventory, entry.auctions, entry.mail
    end
    local parts, units = ask("DashboardHeldParts", head.key) or {}, {}
    for _, place in ipairs(PLACES) do
        if type(parts[place]) == "table" then
            local read = readPlace(place, parts[place])
            member.places[#member.places + 1] = read
            for id, n in pairs(read.counts) do add(units, id, n) end
        end
    end
    member.kept = ask("OwnKept", head.key, units, head.at) or NONE
    return member
end

local function stands()
    local me = ownKey()
    if me == nil or index.members == nil or index.list ~= others(me, ownFaction()) then return false end
    local _, _, _, roster = stores()
    for _, m in ipairs(index.members) do
        local entry = roster[m.key]
        if type(entry) == "table" and (entry.inventory ~= m.inventory or entry.auctions ~= m.auctions
            or entry.mail ~= m.mail) then
            return false
        end
    end
    return true
end

-- Reads one character a frame from `delay` seconds on, or all at once on a client with no timer. A
-- pass begun for another character or faction gives way.
local function build(delay)
    local me, faction = ownKey(), ownFaction()
    local under = index.building
    if me == nil or (under ~= nil and under.me == me and under.faction == faction) then return end
    local pass = { me = me, faction = faction, list = others(me, faction), at = 0, members = {} }
    index.building = pass
    local function step()
        if index.building ~= pass then return end
        pass.at = pass.at + 1
        local head = pass.list[pass.at]
        if head == nil then
            index = { members = pass.members, list = pass.list }
            return
        end
        local ok, member = pcall(readMember, head)
        if ok then pass.members[#pass.members + 1] = member end
        if not BBB.ClientAfter(0, step) then return step() end
    end
    if #pass.list == 0 or not BBB.ClientAfter(delay, step) then step() end
end

--- The other characters of this side that hold `itemId`, most first: `{ { character, count,
--- place, at, bound, kept } }`, a row a character and place ("bags", "bank", "mail" or "auctions"),
--- `at` when that place was read, `bound` how many of the count are soulbound and `kept` how many of the
--- others that character needs itself, both nil for none. Its soulbound copies meet its need first, then
--- its bags, its bank and its mail, as its own list of what to send keeps them; no listing does.
--- This call never reads the stores itself. Second, whether that is the answer: false only while
--- they are being read, so a caller may wait on `== false`, and nil where the game names no
--- character, which nothing will change by waiting.
function BBB:OwnHolders(itemId)
    local out = {}
    local id = whole(tonumber(BBB.PlainValue(itemId)))
    if id == nil then return out, true end
    if ownKey() == nil then return out, nil end
    if not stands() then
        index.members = nil
        build(0)
        if index.members == nil then return out, false end
    end
    local now = ask("ServerNow")
    for _, m in ipairs(index.members) do
        local needs = m.kept[id] or 0
        for _, p in ipairs(m.places) do needs = needs - (p.bound and p.bound[id] or 0) end
        for _, p in ipairs(m.places) do
            local count, bound = p.counts[id] or 0, p.bound and p.bound[id] or nil
            local kept = math.max(0, math.min(needs, count - (bound or 0)))
            needs = needs - kept
            for _, listing in ipairs(p.listed and p.listed[id] or NONE) do
                local ok, over = true, listing.ends ~= nil and now ~= nil and listing.ends <= now
                if listing.ends == nil then ok, over = pcall(BBB.OwnedAuctionEnded, listing.band, listing.at, now) end
                if not (ok and over == true) then count = count + listing.count end
            end
            if count > 0 then
                out[#out + 1] = { character = m.name, count = count, place = p.place,
                    at = p.dated[id] or p.at, bound = bound, kept = kept > 0 and kept or nil }
            end
        end
    end
    table.sort(out, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        if a.character ~= b.character then return a.character < b.character end
        return a.place < b.place
    end)
    return out, true
end

-- Marks everything on record of the character so far, last seen `at`, as forgotten.
local function mark(key, at)
    local global, section = stores()
    if global == nil then return false end
    if section == nil then
        section = {}
        global.dashboard = section
    end
    local marks = forgottenMarks()
    if marks == nil then
        marks = {}
        section.forgotten = marks
    end
    marks[key] = math.max(tonumber(ask("ServerNow")) or 0, tonumber(at) or 0)
    capMarks(marks)
    index = {}
    return true
end

-- On WoW Forever a name with its surname is one character's in its region and ruleset, whatever
-- realm name it is filed under. nil for any other key.
local function fullName(key)
    local place = placeOf(key)
    if place == nil or place.ruleset == nil or not place.name:find(" ", 1, true) then return nil end
    return place.region .. "/" .. place.ruleset .. "/" .. place.name
end

--- Whether two stored keys are one character's: the same key, or on WoW Forever, whose client may file a
--- character under another realm name later, one whole name of one region and ruleset.
function BBB:SameCharacter(a, b)
    local who = fullName(a)
    return a ~= nil and a == b or who ~= nil and who == fullName(b)
end

--- Leaves a character out of every list and total until something newer is on record of it, and
--- drops what only this addon reads of it, so that a new character of its name starts clean. The
--- rows the desktop app reads stay. Never the character playing. Returns whether it is forgotten.
function BBB:ForgetCharacter(key)
    local me = ownKey()
    if me == nil or key == me then return false end
    local head = ask("DashboardKnownCharacter", key, me)
    if type(head) ~= "table" or not mark(key, head.at) then return false end
    ask("DropDashboardCharacter", key)
    ask("DropKnownRecipes", key)
    ask("DropCooldowns", key)
    ask("ForgetGearRecord", key)
    ask("ForgetHouseMarks", key)
    build(0)
    ask("MailLocalChanged")
    return self:CharacterForgotten(key)
end

-- The playing character is no longer forgotten. Where one character is on record under several
-- realm names, the playing one or the one last seen stands and the others are marked. Only the name
-- says they are one, so none is dropped.
recall = function()
    local me = ownKey()
    if me == nil then return end
    local marks, section = forgottenMarks()
    if marks ~= nil then
        marks[me] = nil
        if next(marks) == nil then section.forgotten = nil end
    end
    local heads, taken = ask("DashboardKnownCharacters", me) or {}, { [fullName(me) or ""] = true }
    table.sort(heads, lastSeenFirst)
    for _, head in ipairs(heads) do
        local who = fullName(head.key)
        if who ~= nil then
            if taken[who] and not BBB:CharacterForgotten(head.key, head.at or 0) then
                mark(head.key, head.at)
            end
            taken[who] = true
        end
    end
end

-- ── The player's characters ─────────────────────────────────────────────────

--- The playing character first, then the last seen. `skills` (`{ [skill line] = { rank, max } }`)
--- and `canDisenchant` are nil where no record says; `skills` is empty for a character known to
--- have none. Shared: read only.
function BBB:OwnCharacters()
    local out = {}
    local me = claim()
    if me == nil then return out end
    if not held.read then refresh(false) end
    readSelf()
    local mine = placeOf(me)
    out[1] = { key = me, name = text(ask("GetPlayerName")) or (mine and mine.name), class = held.class,
        level = held.level, self = true, seenAt = ask("ServerNow"), skills = held.skills,
        canDisenchant = held.disenchant }
    for _, head in ipairs((others(me, ownFaction()))) do
        out[#out + 1] = { key = head.key, name = head.name, class = head.class, level = head.level,
            self = false, seenAt = head.at, skills = head.skills, canDisenchant = head.disenchant }
    end
    return out
end

-- A WoW Forever world is matched by its ruleset, never by its name.
local function realmNamed(suffix, key)
    local place = placeOf(key)
    local world, ruleset = worldOf(suffix, place.region)
    if world then return ruleset ~= nil and ruleset == place.ruleset end
    return place.realm ~= nil and realmKey(suffix) == place.realm
end

-- The key of the one character on this side that `name` means, alone or with its realm after a
-- hyphen; nil where none or two share it.
local function keyNamed(name)
    name = text(BBB.PlainValue(name))
    name = name and text((name:gsub("^%s+", ""):gsub("%s+$", "")))
    if name == nil then return nil end
    local _, named = others(ownKey(), ownFaction())
    local found, count = nil, 0
    for _, key in ipairs(named[BBB.FoldCase(name)] or NONE) do found, count = key, count + 1 end
    local bare, suffix = name:match("^([^%-]+)%-(.+)$")
    for _, key in ipairs(bare and named[BBB.FoldCase(bare)] or NONE) do
        if realmNamed(suffix, key) then found, count = key, count + 1 end
    end
    return count == 1 and found or nil
end

function BBB:OwnCharacterNamed(name)
    local key = keyNamed(name)
    if key == nil then return nil end
    for _, c in ipairs(self:OwnCharacters()) do
        if c.key == key then return c end
    end
    return nil
end

function BBB:IsOwnCharacter(name)
    return keyNamed(name) ~= nil
end

-- ── Events ──────────────────────────────────────────────────────────────────

-- Runs as a loading screen ends, and again where the game names the character's realm later.
local function atLogin()
    recall()
    if not stands() then build(LOGIN_DELAY) end
end

do
    local previous = BBB.OnRealmSettled
    function BBB.OnRealmSettled(self)
        if callable(previous) then pcall(previous, self) end
        pcall(atLogin)
    end
    local handlers = {
        PLAYER_ENTERING_WORLD = function()
            refresh(false)
            atLogin()
        end,
        SKILL_LINES_CHANGED = function() refresh(true) end,
    }
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event)
            local handler = handlers[event]
            if handler ~= nil then pcall(handler) end
        end)
        for event in pairs(handlers) do pcall(frame.RegisterEvent, frame, event) end
    end
end
