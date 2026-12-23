-- OwnCharacters.lua — Retail and WoW Forever only (no other manifest lists this file): which of
-- the account's stored characters stand on this one's side, what each knows and holds, and which
-- of them the player forgot. Every surface that counts or names another character asks here.
--
-- ONE SIDE is one region, ruleset and faction. On WoW Forever a house, its prices and its mail
-- belong to a side, while the client files one account's characters of one ruleset under several
-- inner realm names ("CAMWOW US1 Realm 10 RP", "CAMWOW US2 Realm 11 RP"). Those names are read
-- for the ruleset they declare, and never compared or shown. Any other realm name, Retail's
-- included, and a character whose faction no record names keep the older rule: one realm.
--
-- What a character knew of itself is the last field of its Dashboard roll-up (Dashboard.lua's
-- `facts`), written as it leaves the world from the readings held here. A roll-up written before
-- the field reads as unknown.
--
-- A character left out is one dated mark, `db.global.dashboard.forgotten[key]`, until a record
-- newer than the mark, or its own login, brings it back. The player's press on Forget sets one
-- and drops what only this addon reads of the character, its gear record included
-- (GearRecord.lua); the rows the desktop app reads stay, hidden by the mark. So does an older
-- record of a character the game has filed under another realm name since, of which nothing is
-- ever dropped.

local _, BBB = ...

-- Seconds after a login before the other characters' goods are read.
local LOGIN_DELAY = 3
-- GetProfessions' slots on WoW Forever, which has the most.
local PROFESSION_SLOTS = 7
-- More than the stores hold characters between them, so no mark still in use ever goes.
local FORGOTTEN_MAX = 300
local PLACES = { "bags", "bank", "mail", "auctions" }

local function callable(value) return type(value) == "function" end

-- The addon's own answer to `name`, or nothing where it has none or it raised.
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

-- The rulesets a world's name declares, `RP PvP` one of its own, each with its words before a
-- faction's. The region token already keeps Hardcore's characters to themselves.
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
-- The region of each cluster the game has named: a world keyed under another one shares no house.
local CLUSTER_REGION = { us = "US", au = "US", eu = "EU", tw = "TW", kr = "KR" }

-- Whether `realm` is a WoW Forever world's name, and the ruleset it declares, read off the whole
-- name as the website reads it (its foreverRealmName.ts): "CAMWOW US2 Realm 10 RP PvP" is
-- `rppvp`, never `rp` or `pvp`.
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

-- What a stored key's own spelling says, worked out once a key: `{ region, realm, name, world,
-- ruleset }`, `realm` as realmKey spells it; nil for no key.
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

-- Whether two characters are on one side: true or false between two worlds of known rulesets and
-- factions, or of two rulesets or regions; nil where the older rule decides.
local function sideBySide(mine, myFaction, theirs, faction)
    if mine.ruleset == nil or theirs.ruleset == nil then return nil end
    if mine.region ~= theirs.region or mine.ruleset ~= theirs.ruleset then return false end
    if not myFaction or not faction then return nil end
    return myFaction == faction
end

--- Where the character stored under `key` stands, `faction` its own where one is known: whether
--- its realm is a WoW Forever world, whose name is never shown; its side, equal for two
--- characters of one side; and the side's words ("RP Alliance"). The last two are nil where the
--- ruleset or the faction is not known.
function BBB:CharacterSide(key, faction)
    local place = placeOf(key)
    if place == nil or not place.world then return false end
    local word = FACTIONS[faction or ""]
    if place.ruleset == nil or word == nil then return true end
    return true, place.region .. ":" .. place.ruleset .. ":" .. faction, RULESETS[place.ruleset](word())
end

--- Whether the character stored under `key` is on the playing one's side: true or false between
--- two WoW Forever worlds, nil where the caller's older rule decides (any other realm name, or a
--- faction no record names). `faction` is looked up where the caller passes none.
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

-- One side's rule whole: sideBySide, else one realm of one region whose factions are not known
-- to differ.
local function isMine(head, mine, myFaction)
    local theirs = placeOf(head.key)
    if mine == nil or theirs == nil then return false end
    local side = sideBySide(mine, myFaction, theirs, head.faction)
    if side ~= nil then return side end
    if theirs.region ~= mine.region or theirs.realm ~= mine.realm then return false end
    return head.faction == nil or myFaction == nil or head.faction == myFaction
end

-- ── What this character knows of itself ─────────────────────────────────────

-- Read while the world is up and kept for the roll-up written as it is left, when the client
-- may no longer answer. `read` once this session has asked at all.
local held = {}

-- The held readings of the character playing, whatever its last roll-up said where this
-- session has not read yet. Readings taken before the game named it are its own.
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

-- The professions the client lists, `{ [skill line] = { rank, max } }`, or nil where the calls
-- are absent or any slot it fills cannot be read.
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

-- Slots all read empty, or a spell not in the book, say "none" over an earlier yes only where
-- the client has just said its skill lines changed (`said`): until then they may be slots and a
-- book it has not filled yet.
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

-- The class token and level, which the client answers at any time.
local function readSelf()
    local level = whole(BBB.ClientCall(rawget(_G, "UnitLevel"), "player"))
    if level ~= nil and level > 0 then held.level = level end
    local _, _, class = BBB.ClientCallAll(rawget(_G, "UnitClass"), "player")
    class = text(BBB.PlainValue(class))
    if class ~= nil then held.class = class end
end

local recall -- defined with the forgotten below

--- What the character playing knows of itself, for its roll-up: `{ class, level, faction,
--- disenchant, skills }`, each nil where nothing has said it.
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

-- The account's stores, read raw: the account file, the Dashboard's section of it (nil where
-- there is none), its item snapshots and the roster.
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

--- Whether the player forgot the character stored under `key` and nothing newer is on record of
--- it: `seenAt` when it was last seen, looked up where the caller passes none. Never the one playing.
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

-- The oldest marks past the cap go.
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

-- The last seen first, and of two seen in one second the lower key.
local function lastSeenFirst(a, b)
    if (a.at or 0) ~= (b.at or 0) then return (a.at or 0) > (b.at or 0) end
    return a.key < b.key
end

-- What `map` held of anyone but the one playing, whose own records change all the time, and
-- whether it holds exactly that still.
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

-- The other characters of this side, last seen first, and the side's keys by the name they carry,
-- folded. One answer, shared, for as long as the one playing, the game version (which a client may
-- name late) and every record it was read from stay as they were: a search asks after each seller
-- it lists.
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
-- each `{ key, name, places = { { place, at, counts, dated, bound, bands } } }`, `dated` when a letter
-- brought an item its mailbox reading does not hold (MailOnWay.lua), a listing's counts by
-- its time-left band so that one past its end leaves the answer on its own, and the roster row's
-- three readings; `list`, the answer of `others` it was read for. Either changing drops the
-- index. `building` the pass under way.
local index = {}

local function add(counts, id, n) counts[id] = (counts[id] or 0) + n end

local function readPlace(place, reading)
    local out = { place = place, at = reading.at, counts = {}, dated = {} }
    for _, row in ipairs(reading.rows or {}) do
        local id, n = tonumber(row[1]), tonumber(row[2])
        if id ~= nil and n ~= nil and n > 0 then
            if place == "auctions" then
                local band = tonumber(row[4]) or 0
                out.bands = out.bands or {}
                out.bands[band] = out.bands[band] or {}
                add(out.bands[band], id, n)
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
    local parts = ask("DashboardHeldParts", head.key) or {}
    for _, place in ipairs(PLACES) do
        if type(parts[place]) == "table" then
            member.places[#member.places + 1] = readPlace(place, parts[place])
        end
    end
    return member
end

-- Whether the index still says what the stores do.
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

-- Read the others from `delay` seconds on, one a frame; at once where there is nobody to read, or
-- on a client with no timer. A pass begun for another character or faction gives way.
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
--- place, at, bound } }`, a row a character and place ("bags", "bank", "mail" or "auctions"),
--- `at` when that place was read and `bound` how many of the count are soulbound, nil for none.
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
        for _, p in ipairs(m.places) do
            local count = p.counts[id] or 0
            for band, counts in pairs(p.bands or {}) do
                if counts[id] ~= nil then
                    local ok, over = pcall(BBB.OwnedAuctionEnded, band, p.at, now)
                    if not (ok and over == true) then count = count + counts[id] end
                end
            end
            if count > 0 then
                out[#out + 1] = { character = m.name, count = count, place = p.place,
                    at = p.dated[id] or p.at, bound = p.bound and p.bound[id] or nil }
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

-- Mark what is on record of a character so far, last seen `at`, and drop the index it may be in.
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

-- Whose record a key is where its name alone says so: on WoW Forever a name with its surname is
-- one character's in its region, whatever realm name of a ruleset it is filed under. nil for any
-- other key.
local function fullName(key)
    local place = placeOf(key)
    if place == nil or place.ruleset == nil or not place.name:find(" ", 1, true) then return nil end
    return place.region .. "/" .. place.ruleset .. "/" .. place.name
end

--- The player's own press on the Dashboard: leave the character stored under `key` out of every
--- list, total and count until something newer is on record of it, and drop what only this addon
--- reads of it, so that a new character of its name starts with nothing of it. Never the character
--- playing, nor one no list shows. Answers whether it is forgotten.
function BBB:ForgetCharacter(key)
    local me = ownKey()
    if me == nil or key == me then return false end
    local head = ask("DashboardKnownCharacter", key, me)
    if type(head) ~= "table" or not mark(key, head.at) then return false end
    ask("DropDashboardCharacter", key)
    ask("DropKnownRecipes", key)
    ask("DropCooldowns", key)
    ask("ForgetGearRecord", key)
    build(0)
    ask("MailLocalChanged")
    return self:CharacterForgotten(key)
end

-- The character playing is no longer forgotten. Of one character's records under several realm
-- names the one playing stands, else the one last seen, and the others are marked: nothing but
-- the name says they are one, so none is dropped, and one seen later than that stands again.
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

--- The player's characters on this side, the one playing first, then the last seen: `{ key,
--- name, class, level, self, seenAt, skills = { [skill line] = { rank, max } }, canDisenchant }`.
--- Empty while the game names no character. `skills` and `canDisenchant` are nil where no record
--- says, and `skills` is empty for a character known to have none. Shared: read only.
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

-- Whether a name's realm suffix is the realm of `key`: a WoW Forever world by its ruleset.
local function realmNamed(suffix, key)
    local place = placeOf(key)
    local world, ruleset = worldOf(suffix, place.region)
    if world then return ruleset ~= nil and ruleset == place.ruleset end
    return place.realm ~= nil and realmKey(suffix) == place.realm
end

-- The key of the one character on this side that `name` means, typed or stored, alone or with its
-- realm after a hyphen; nil where none or two of them share it. A search asks after each seller.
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

--- The one character of the player's on this side that `name` means, as OwnCharacters answers it,
--- or nil.
function BBB:OwnCharacterNamed(name)
    local key = keyNamed(name)
    if key == nil then return nil end
    for _, c in ipairs(self:OwnCharacters()) do
        if c.key == key then return c end
    end
    return nil
end

--- Whether `name` is exactly one of the player's characters on this side.
function BBB:IsOwnCharacter(name)
    return keyNamed(name) ~= nil
end

-- ── Events ──────────────────────────────────────────────────────────────────

-- As a loading screen ends, and again where the game names the character's realm later.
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
