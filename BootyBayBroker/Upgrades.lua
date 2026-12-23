-- Upgrades.lua — whether a piece of gear makes this character better in its role, by how much, and
-- which such pieces are for sale here (WoW Forever only). The weights are our own Gear Check's
-- (UpgradeWeights_Camelot.lua): percent more damage, healing or tanking for a point of a stat. They
-- hold no set bonus and no item effect, so a piece with one, or in the place of one, is never judged,
-- nor is a stat they do not speak of: every doubt answers nil and why. It reads and answers: no press,
-- no auction query, nothing drawn, nothing saved.

local _, BBB = ...

local DATA = BBB._upgradeWeights
BBB._upgradeWeights = nil
if type(DATA) ~= "table" or type(DATA.weights) ~= "table" then return end

local U = {}
BBB.Upgrades = U

local floor, max, min, abs = math.floor, math.max, math.min, math.abs

-- The least gain worth a row, and the most of its health or mana a piece may cost, in percent.
U.LEAST_GAIN, U.MOST_LOST = 1, 5
-- How far a weapon's worth may be off. As a share of the difference: one held as the worn one is (`like`) and
-- the part that follows its speed (`slow`). As a share of both worths and the attack power behind them: one
-- held another way (`unlike`, and `rage` for a warrior, whose second weapon feeds it). In percent: a second of
-- the main hand's speed (`pace`, a warrior's `hurry`, a tank's `threat`), of the off hand's (`off`) and of a
-- bow's (`shot`), a rank of the talent for one kind of weapon where the kind changes (`kind`), and a dagger
-- in the place of another kind or the other way round (`dagger`). In points of skill: how far a hand is behind its
-- level where what a better weapon adds may be next to nothing (`behind`).
U.DOUBT = { like = 0.2, slow = 0.5, unlike = 0.2, rage = 0.45, pace = 2, hurry = 7, threat = 18, off = 8,
    shot = 4, kind = 1.5, dagger = 3, behind = 20 }

-- ── What the weights know ───────────────────────────────────────────────────

-- The name the weights know a stat of the client's by, its tag without "_SHORT". A resistance
-- has a tag of its own a school; one name, since none counts for any role.
local STAT = {
    ITEM_MOD_AGILITY = "agi", ITEM_MOD_STRENGTH = "str", ITEM_MOD_INTELLECT = "int",
    ITEM_MOD_SPIRIT = "spi", ITEM_MOD_STAMINA = "sta", ITEM_MOD_MANA = "mana",
    ITEM_MOD_HEALTH = "health", ITEM_MOD_DEFENSE_SKILL_RATING = "def",
    ITEM_MOD_DODGE_RATING = "dodge", ITEM_MOD_PARRY_RATING = "parry",
    ITEM_MOD_BLOCK_RATING = "block", ITEM_MOD_BLOCK_VALUE = "bv", ITEM_MOD_HIT_RATING = "hit",
    ITEM_MOD_CRIT_RATING = "crit", ITEM_MOD_HASTE_RATING = "haste",
    ITEM_MOD_EXPERTISE_RATING = "exp", ITEM_MOD_ATTACK_POWER = "ap",
    ITEM_MOD_RANGED_ATTACK_POWER = "rap", ITEM_MOD_SPELL_POWER = "sp",
    ITEM_MOD_SPELL_DAMAGE_DONE = "sd", ITEM_MOD_SPELL_HEALING_DONE = "heal",
    ITEM_MOD_MANA_REGENERATION = "regen", ITEM_MOD_HEALTH_REGEN = "hregen",
    ITEM_MOD_EXTRA_ARMOR = "extra", RESISTANCE0_NAME = "armor",
    ITEM_MOD_HOLY_DAMAGE_DONE = "holy", ITEM_MOD_FIRE_DAMAGE_DONE = "fire",
    ITEM_MOD_NATURE_DAMAGE_DONE = "nature", ITEM_MOD_FROST_DAMAGE_DONE = "frost",
    ITEM_MOD_SHADOW_DAMAGE_DONE = "shadow", ITEM_MOD_ARCANE_DAMAGE_DONE = "arcane",
    ITEM_MOD_DAMAGE_PER_SECOND = "dps",
}
-- Stats that count for no role.
local NOTHING = { resist = true, hregen = true, health = true }
-- The client's tag for each name, for a stat the shipped table gives.
local TAG = {}
for tag, name in pairs(STAT) do TAG[name] = tag:find("^ITEM_MOD_") and tag .. "_SHORT" or tag end
local SCHOOL = { holy = true, fire = true, nature = true, frost = true, shadow = true, arcane = true }

local function statName(tag)
    if type(tag) ~= "string" then return nil end
    local short = tag:gsub("_SHORT$", "")
    return STAT[short] or (tag:find("RESISTANCE", 1, true) and "resist") or nil
end

-- "str.59 agi.24" as { str = 0.59, agi = 0.24 }.
local function cells(text)
    local out = {}
    for name, value in text:gmatch("(%a+)([%d%.]+)") do
        out[name] = (out[name] or 0) + tonumber(value)
    end
    return out
end

-- Straight between the two rows of "level cells;..." around `level`, the last row past the end, and
-- nil under the first. `shield` asks for the rows read with one in hand ("40s").
local function between(text, level, shield)
    local low, lowAt, high, highAt
    for mark, hold, row in (text .. ";"):gmatch("(%d+)(s?) ([^;]*);") do
        if (hold == "s") == shield then
            local n = tonumber(mark)
            if n <= level then low, lowAt = row, n end
            if n >= level and high == nil then high, highAt = row, n end
        end
    end
    if low == nil then return nil end
    local out = cells(low)
    if high == nil or highAt == lowAt then return out end
    local share = (level - lowAt) / (highAt - lowAt)
    local above = cells(high)
    for name, value in pairs(out) do out[name] = value * (1 - share) + (above[name] or 0) * share end
    for name, value in pairs(above) do
        if out[name] == nil then out[name] = value * share end
    end
    return out
end

local function weightText(key)
    local text = DATA.weights[key]
    if type(text) ~= "string" then return nil end
    if text:sub(1, 1) == "=" then text = DATA.weights[text:sub(2)] end
    return text
end

local covers = {}
local function covered(role)
    local at = role == "damage" and "damage" or "role"
    if covers[at] == nil then
        covers[at] = {}
        for name in DATA.covers[at]:gmatch("%a+") do covers[at][name] = true end
    end
    return covers[at]
end

-- ── How a build fights ──────────────────────────────────────────────────────
-- What the golden weights leave out, read off the same model at the same sheets: what a weapon's
-- damage is worth beside attack power, how much of it follows the swing's length, what the target
-- takes off a crit and a hit, and which school a caster's spells are of.

-- Attack power for one damage a second: alone in the hands, in the main hand beside a second
-- weapon, and in the off hand.
local HANDS = {
    rage = { 14.6, 11.5, 3.6 }, hybrid = { 14.6, 11.5, 3.6 }, energy = { 15.5, 12, 3.2 },
    tank = { 14.6, 11.5, 3.6 }, ranged = { 14.7 },
}
-- A cat and a bear claw with their weapon's damage and skill, whatever their hands and its speed.
local CLAWS = { 28 }
-- The kinds of weapon one talent favours apart: axes and polearms, maces and staves, swords, and daggers and
-- fists, by subclass.
local KIND = { [0] = 1, [1] = 1, [6] = 1, [4] = 2, [5] = 2, [10] = 2, [7] = 3, [8] = 3, [13] = 4, [15] = 4 }
-- The share of a weapon's worth that follows its speed, for the builds whose hard hits are the
-- weapon's own, and the speed the weights were read at.
local SLOW = { WARRIOR_ARMS = 0.2, WARRIOR_FURY = 0.13, PALADIN_HOLY = 0.22, PALADIN_PROTECTION = 0.22,
    PALADIN_RETRIBUTION = 0.22, ROGUE_ASSASSINATION = 0.5, ROGUE_COMBAT = 0.5, ROGUE_SUBTLETY = 0.5,
    HUNTER_BEASTMASTERY = 0.35, HUNTER_MARKSMANSHIP = 0.35, HUNTER_SURVIVAL = 0.35 }
local PACE = { two = 3.3, one = 2.6, ranged = 2.8 }
-- The swing attack power is counted at in those hard hits, whatever the weapon's own speed.
local EVEN = { two = 3.3, one = 2.4, dagger = 1.7 }

-- The least and the most of its spell damage a build does with each school: a piece's own school is
-- counted at the least, one it would cost at the most. `spells` are the ranks of the filler that
-- turns a build to its second list once the character knows one.
local SCHOOLS = {
    PALADIN_HOLY = { holy = { 1, 1 } }, PALADIN_PROTECTION = { holy = { 1, 1 } },
    PALADIN_RETRIBUTION = { holy = { 1, 1 } },
    SHAMAN_ENHANCEMENT = { fire = { 0.6, 0.81 }, nature = { 0.19, 0.4 } },
    SHAMAN_ELEMENTAL = { nature = { 0.83, 1 }, fire = { 0, 0.17 } },
    SHAMAN_RESTORATION = { nature = { 0.83, 1 }, fire = { 0, 0.17 } },
    MAGE_FIRE = { fire = { 1, 1 } }, MAGE_FROST = { frost = { 0.75, 0.85 }, fire = { 0.15, 0.25 } },
    MAGE_ARCANE = { fire = { 0.19, 1 }, frost = { 0, 0.8 },
        spells = { 5143, 5144, 5145, 8416, 8417, 10211, 10212, 25345 },
        known = { arcane = { 0.74, 0.81 }, fire = { 0.19, 0.26 } } },
    WARLOCK_AFFLICTION = { shadow = { 0.81, 0.86 }, fire = { 0.14, 0.19 } },
    WARLOCK_DEMONOLOGY = { shadow = { 0.81, 0.86 }, fire = { 0.14, 0.19 } },
    WARLOCK_DESTRUCTION = { shadow = { 0.81, 0.86 }, fire = { 0.14, 0.19 },
        spells = { 412758, 1293812, 1293813 },
        known = { fire = { 0.81, 0.86 }, shadow = { 0.14, 0.19 } } },
    PRIEST_DISCIPLINE = { holy = { 0.57, 0.62 }, shadow = { 0.38, 0.43 } },
    PRIEST_HOLY = { holy = { 0.57, 0.62 }, shadow = { 0.38, 0.43 } },
    PRIEST_SHADOW = { holy = { 0.5, 0.66 }, shadow = { 0.34, 0.5 },
        spells = { 15407, 17311, 17312, 17313, 17314, 18807 },
        known = { shadow = { 0.9, 1 }, holy = { 0, 0.1 } } },
    DRUID_BALANCE = { nature = { 0.79, 0.83 }, arcane = { 0.17, 0.21 },
        spells = { 2912, 8949, 8950, 8951, 9875, 9876, 25298 },
        known = { arcane = { 1, 1 } } },
    DRUID_RESTORATION = { nature = { 0.79, 0.83 }, arcane = { 0.17, 0.21 },
        spells = { 2912, 8949, 8950, 8951, 9875, 9876, 25298 },
        known = { arcane = { 1, 1 } } },
}

-- Rating for one percent of crit and of hit.
local CRIT_RATING, HIT_RATING = 14, 10
-- What a target three levels up takes off the crit of a weapon's blow: three points of any, a fifth of one
-- more for each point the weapon's skill is behind, and the first 1.8 of what gear and talents add to the
-- character's own.
local CRIT_TAKEN, CRIT_SKILL, CRIT_AURA_TAKEN = 3, 0.2, 1.8
-- Hit past its cap is worth nothing, or for two weapons and for a build that also casts a share of
-- itself up to the second cap.
local HIT_CAPS = { rage = { 8 }, tank = { 8 }, energy = { 8 }, ranged = { 8 }, hybrid = { 8, 17, 0.45 },
    caster = { 17 }, dual = { 8, 27, 0.75 } }
-- The part of an Enhancement shaman's crit weight that is its spells', which no target takes off.
local SPELL_CRIT = { SHAMAN_ENHANCEMENT = 0.4 }

local HEALTH_PER_STAMINA, MANA_PER_INTELLECT = 15, 15
-- The classes with no mana: warrior and rogue.
local MANALESS = { [1] = true, [4] = true }

-- How far a character's own sheet strays from the weights: what a piece wins counts at the first, what it
-- costs at the second. Every stat of a tank (`stats`), of a build that fights with blows and spells alike or
-- in a cat's form (`both`) and of a healer whose mana runs out (`thin`), and a weapon's damage to a tank, a bear
-- and a cat.
U.STRAY = { stats = { 0.3, 3 }, both = { 0.6, 1.6 }, thin = { 0.65, 1.7 }, tank = { 0.2, 5.5 },
    bear = { 0.6, 1.8 }, cat = { 0.6, 12 } }

-- The build `key` at `level`: its weights and how it fights, or nil under the level its weights start at.
-- `knows(spell)` says whether the character knows a spell.
function U.build(key, level, shield, knows)
    local text = weightText(key)
    if text == nil then return nil end
    local role = key:match("_HEAL$") and "heal" or key:match("_TANK$") and "tank" or "damage"
    local weights = shield and between(text, level, true) or between(text, level, false)
    if weights == nil then return nil end
    local kind = DATA.kinds[key]
    local schools = SCHOOLS[key]
    for _, spell in ipairs(schools and schools.spells or {}) do
        if knows and knows(spell) then
            schools = schools.known
            break
        end
    end
    local hands, stray = HANDS[kind], role == "tank" and U.STRAY.tank or nil
    if key == "DRUID_FERAL_BEAR_TANK" then
        hands, stray = CLAWS, U.STRAY.bear
    elseif key == "DRUID_FERAL_CAT" then
        hands, stray = CLAWS, U.STRAY.cat
    end
    return { key = key, level = level, role = role, kind = kind, w = weights, covers = covered(role),
        schools = schools, hands = hands, stray = stray, slow = SLOW[key] or 0,
        spellCrit = SPELL_CRIT[key] or 0,
        band = role == "tank" and U.STRAY.stats or (kind == "hybrid" or hands == CLAWS) and U.STRAY.both or nil }
end

-- ── The rule ────────────────────────────────────────────────────────────────
-- `me` is a build with the character's sheet on it: `health` and `mana` (their most), `ap`, `crit`,
-- `ownCrit` (what the class and its Agility give) and `perAgi` in percent, `behind` (the points of skill the
-- weapon in hand lacks), `hit` in percent, `dual` (can hold two weapons) and `worn`, a piece by slot. A piece
-- holds `id`, `slot`, `column` (its place in the item budget), `hand` ("two", "one", "main", "off", "shield",
-- "held", "ranged"), `dagger`, `stats` by the weights' names, `dps`, `speed` and `block`. nil anywhere the
-- sheet did not read counts against the piece, never for it.

local function weaponWorth(me, piece, factor, pace)
    if piece == nil or piece.dps == nil or factor == nil then return 0, 0 end
    local plain = piece.dps * factor
    local slow = 0
    if me.slow > 0 and piece.speed and pace then slow = plain * me.slow * (piece.speed / pace - 1) end
    return plain, slow
end

-- What the hands are worth in percent: the damage a second, and the part that follows the speed and the
-- kind of the main weapon.
local function handsWorth(me, main, off)
    if me.hands == nil or me.kind == "ranged" or main == nil or main.dps == nil then return 0, 0 end
    local ap = me.w.ap or 0
    local both = off ~= nil and off.dps ~= nil
    local plain, slow = weaponWorth(me, main, both and me.hands[2] or me.hands[1],
        main.hand == "two" and PACE.two or PACE.one)
    if both then plain = plain + off.dps * (me.hands[3] or 0) end
    if me.slow > 0 and me.ap then
        local even = main.hand == "two" and EVEN.two or main.dagger and EVEN.dagger or EVEN.one
        slow = slow + me.ap * me.slow * even / (me.kind == "energy" and EVEN.one or EVEN.two)
    end
    return plain * ap, slow * ap
end

-- The weights are percent of what their own sheet deals, and this character's sheet deals more or less:
-- what its attack power, spell damage and weapons are above or under that sheet's, by the same weights.
-- 1 for a healer, a tank and a druid, whose forms change the reading, and where its attack power or the damage of
-- the weapon it fights with does not read.
function U.scale(me, class)
    local text = DATA.states[class]
    local state = me.role == "damage" and class ~= 11 and text and between(text, me.level, false)
    if not state then return 1 end
    local w, more = me.w, 0
    local held = me.hands and me.worn[me.kind == "ranged" and 18 or 16]
    if held and held.weapon and not held.dps then return 1 end
    if me.kind == "ranged" then
        if not me.rap then return 1 end
        more = ((me.rap - (state.rap or 0)) + ((held and held.dps or 0) - (state.ranged or 0))
            * me.hands[1]) * (w.rap or 0)
    elseif me.hands then
        if not me.ap then return 1 end
        local main = { dps = state.main, hand = state.off and "one" or "two" }
        local a, b = handsWorth(me, me.worn[16], me.worn[17])
        local c, d = handsWorth(me, main, state.off and { dps = state.off } or nil)
        more = (me.ap - (state.ap or 0)) * (w.ap or 0) + a + b - c - d
    end
    if (w.sd or 0) > 0 and me.sp then more = more + (me.sp - (state.sp or 0)) * w.sd end
    return 100 / max(50, min(200, 100 + more))
end

-- A percent of the pool is worth a percent of it, so a point of Stamina to a tank and a point of mana to a
-- healer are worth more in a smaller pool than the weights' own sheet has. `thin` says a healer's pool may
-- run dry inside one hard stretch: all it loses of it is healing lost.
local THIN = 0.75
local POOLED = { tank = { "sta" }, heal = { "int", "mana", "spi", "regen" } }
function U.pooled(me, class)
    local text, names = DATA.states[class], POOLED[me.role]
    local state = names and text and between(text, me.level, false)
    if not state then return end
    local own, theirs = me.health, state.health
    if me.role == "heal" then own, theirs = me.mana, state.mana end
    if not theirs or own <= 0 then return end
    local more = max(0.5, min(5, theirs / own))
    for _, name in ipairs(names) do
        if me.w[name] then me.w[name] = me.w[name] * more end
    end
    me.thin = me.role == "heal" and own < theirs * THIN
    if me.thin then me.band = U.STRAY.thin end
end

local function critLeft(crit, own, behind)
    return max(0, crit - CRIT_TAKEN - behind * CRIT_SKILL - min(CRIT_AURA_TAKEN, max(0, crit - own)))
end

-- What the change of Agility and crit rating is worth.
local function critWorth(me, agi, rating)
    local w = me.w
    if me.kind == "caster" or me.role == "heal" then
        return agi * (w.agi or 0) + rating * (w.crit or 0)
    end
    local point = (w.crit or 0) * CRIT_RATING
    local crit, own, each = me.crit, me.ownCrit, me.perAgi
    if not (crit and own and each) then
        -- An unread sheet: what a piece adds is counted at nothing, what it costs in full.
        return agi * (w.agi or 0) + (rating < 0 and rating * (w.crit or 0) or 0)
    end
    local more = rating / CRIT_RATING
    local blow = critLeft(crit + agi * each + more, own + agi * each, me.behind) - critLeft(crit, own, me.behind)
    local rest = (w.agi or 0) - each * point
    return agi * rest + point * (blow * (1 - me.spellCrit) + (agi * each + more) * me.spellCrit)
end

local function hitCounted(caps, hit)
    local value = min(hit, caps[1])
    if caps[2] then value = value + max(0, min(hit, caps[2]) - caps[1]) * caps[3] end
    return value
end

local function hitWorth(me, rating, dual)
    local each = me.w.hit or 0
    if each == 0 or rating == 0 then return 0 end
    -- A shot misses as one with one weapon does, whatever hangs in the hands.
    local caps = dual and me.kind ~= "hybrid" and me.kind ~= "ranged" and HIT_CAPS.dual or HIT_CAPS[me.kind]
    if caps == nil then return rating * each end
    if me.hit == nil then return rating < 0 and rating * each or 0 end
    return (hitCounted(caps, me.hit + rating / HIT_RATING) - hitCounted(caps, me.hit)) * HIT_RATING * each
end

-- One other stat's change in percent, or nil where nobody has weighed it for this role.
local function statWorth(me, name, amount)
    if amount == 0 or NOTHING[name] then return 0 end
    if me.covers[name] then return amount * (me.w[name] or 0) end
    if SCHOOL[name] then
        if me.role == "heal" then return 0 end
        if me.role == "tank" then return nil end
        local share = me.schools and me.schools[name]
        if share == nil then return 0 end
        return amount * (me.w.sd or 0) * (amount > 0 and share[1] or share[2])
    end
    return nil
end

local POOL = { int = 15, mana = 1 }

-- The least and the most a change worth `worth` can be within `band`.
local function within(worth, band)
    if band == nil then return worth, worth end
    local won = worth > 0
    return worth * band[won and 1 or 2], worth * band[won and 2 or 1]
end

local function doubted(me, name, worth, amount)
    local low, high = within(worth, me.band)
    if me.thin and POOL[name] and amount < 0 then low = min(low, amount * POOL[name] / me.mana * 100) end
    return low, high
end

-- How far the worth of a weapon in the place of `was` may be off, in percent: by the kind of blow and by its
-- speed. `like` says the hands hold as many weapons as before.
local function weaponDoubt(me, piece, was, isOff, like, plain, both, slow)
    local D, rage = U.DOUBT, me.kind == "rage"
    local blow, speed = like and abs(plain) * D.like or both * (rage and D.rage or D.unlike), abs(slow) * D.slow
    if was and was.dps and piece.dps and me.hands ~= CLAWS then
        local seconds = abs((piece.speed or 0) - (was.speed or 0))
        local each = me.role == "tank" and D.threat or rage and D.hurry or D.pace
        if isOff then speed = seconds * D.off elseif like then speed = max(speed, seconds * each) end
        if KIND[piece.sub] ~= KIND[was.sub] then speed = speed + (me.mastery or 0) * D.kind end
        if piece.dagger ~= was.dagger then speed = speed + D.dagger end
    end
    return blow, speed
end

-- The share of its damage a weapon is sure to add in a hand behind its level's skill: with each point more of the white
-- blows glance off, and for less.
local function lands(me, piece)
    local behind = piece.skill and 5 * me.level - piece.skill or 0
    return max(0.1, min(1, 1 - behind / U.DOUBT.behind))
end

local change = {}
local function wiped(t)
    for key in pairs(t) do t[key] = nil end
    return t
end

-- What wearing `piece` in place of the pieces in `gone` changes: the gain in percent, the least and the most it
-- can be, and the health and mana won or lost in percent of the most; or nil and why. `main` and `off` are the
-- hands after it.
function U.change(me, piece, gone, main, off)
    local delta = wiped(change)
    for name, amount in pairs(piece.stats) do delta[name] = amount end
    for i = 1, #gone do
        for name, amount in pairs(gone[i].stats) do delta[name] = (delta[name] or 0) - amount end
    end
    local worn = me.worn
    if me.role == "tank" or me.kind == "rage" then
        local shield = worn[17] ~= nil and worn[17].hand == "shield"
        local after = off ~= nil and off.hand == "shield"
        -- A tank and a warrior keep their shield; what putting one on is worth, no weight says.
        if shield and not after then return nil, "shield" end
        if after and not shield then return nil, "hands" end
        if piece.hand == "shield" and me.role == "tank" then
            if not (piece.block and worn[17].block) then return nil, "unread" end
            delta.bv = (delta.bv or 0) + piece.block - worn[17].block
        end
    end
    local crit = critWorth(me, delta.agi or 0, delta.crit or 0)
    local hit = hitWorth(me, delta.hit or 0, off ~= nil and off.dps ~= nil)
    local gain, least, most = crit + hit, doubted(me, "agi", crit)
    local low, high = doubted(me, "hit", hit)
    least, most = least + low, most + high
    for name, amount in pairs(delta) do
        if name ~= "agi" and name ~= "crit" and name ~= "hit" then
            local worth = statWorth(me, name, amount)
            if worth == nil then return nil, "stat" end
            low, high = doubted(me, name, worth, amount)
            gain, least, most = gain + worth, least + low, most + high
        end
    end
    if me.kind == "ranged" then
        if piece.hand == "ranged" then
            local rap = me.w.rap or 0
            local a, b = weaponWorth(me, piece, me.hands[1], PACE.ranged)
            local c, d = weaponWorth(me, gone[1], me.hands[1], PACE.ranged)
            local seconds = gone[1] and gone[1].speed and piece.speed and abs(piece.speed - gone[1].speed) or 0
            local more = (a + b - c - d) * rap
            local doubt = abs(a - c) * rap * U.DOUBT.like
                + max(abs(b - d) * rap * U.DOUBT.slow, seconds * U.DOUBT.shot)
            gain, least, most = gain + more, least + more - doubt, most + more + doubt
        end
    elseif me.hands and (piece == main or piece == off) then
        local before, off0 = worn[16], worn[17]
        -- A build whose hits need a dagger loses them without one; a cat's do not.
        if me.kind == "energy" and me.hands ~= CLAWS and before and main and before.dagger ~= main.dagger then
            return nil, "hands"
        end
        local a, b = handsWorth(me, main, off)
        local c, d = handsWorth(me, before, off0)
        local like = me.hands == CLAWS or before ~= nil and main ~= nil
            and (before.hand == "two") == (main.hand == "two")
            and ((off0 ~= nil and off0.dps ~= nil) == (off ~= nil and off.dps ~= nil))
        -- What a tank's talents make of one hand or two, no weight says.
        if me.role == "tank" and not like then return nil, "hands" end
        local both = a + c + (me.ap or 0) * (me.w.ap or 0)
        local blow, speed = weaponDoubt(me, piece, gone[1], piece == off, like, a - c, both, b - d)
        low = within(a - c - blow, me.stray)
        if low > 0 then low = low * lands(me, piece) end
        high = select(2, within(a - c + blow, me.stray))
        gain, least, most = gain + a + b - c - d, least + low + b - d - speed, most + high + b - d + speed
    end
    local health = ((delta.sta or 0) * (me.perSta or HEALTH_PER_STAMINA) + (delta.health or 0))
        / me.health * 100
    local mana = me.mana > 0
        and ((delta.int or 0) * MANA_PER_INTELLECT + (delta.mana or 0)) / me.mana * 100 or 0
    local scale = me.scale or 1
    return gain * scale, least * scale, most * scale, health, mana
end

-- ── The client's answers ────────────────────────────────────────────────────

local plain = BBB.PlainValue

local function answered(ok, ...)
    if ok then return ... end
    return nil
end

-- What the client's `space.member` answers (a global function where `space` is nil), nothing where it
-- is absent or raises. Every answer goes through `plain`, `number` or `words` before it is used.
local function ask(space, member, ...)
    local fn = rawget(_G, space or member)
    if space then fn = type(fn) == "table" and fn[member] or nil end
    if type(fn) ~= "function" then return nil end
    return answered(pcall(fn, ...))
end

local function number(raw)
    local value = plain(raw)
    if type(value) == "number" and value == value then return value end
    return nil
end

local function words(raw)
    local value = plain(raw)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

local function tableOf(raw)
    local value = plain(raw)
    return type(value) == "table" and value or nil
end

local function knows(spell)
    return plain((ask("C_SpellBook", "IsSpellKnown", spell))) == true
end

-- Where each equip location is worn (the first slot of a pair) and its column of the item budget.
local WHERE = {
    INVTYPE_HEAD = { 1, 1 }, INVTYPE_NECK = { 2, 3 }, INVTYPE_SHOULDER = { 3, 2 },
    INVTYPE_CHEST = { 5, 1 }, INVTYPE_ROBE = { 5, 1 }, INVTYPE_WAIST = { 6, 2 },
    INVTYPE_LEGS = { 7, 1 }, INVTYPE_FEET = { 8, 2 }, INVTYPE_WRIST = { 9, 3 },
    INVTYPE_HAND = { 10, 2 }, INVTYPE_FINGER = { 11, 3 }, INVTYPE_TRINKET = { 13, 2 },
    INVTYPE_CLOAK = { 15, 3 }, INVTYPE_2HWEAPON = { 16, 1, "two" }, INVTYPE_WEAPON = { 16, 4, "one" },
    INVTYPE_WEAPONMAINHAND = { 16, 4, "main" }, INVTYPE_WEAPONOFFHAND = { 17, 4, "off" },
    INVTYPE_SHIELD = { 17, 3, "shield" }, INVTYPE_HOLDABLE = { 17, 3, "held" },
    INVTYPE_RANGED = { 18, 5, "ranged" }, INVTYPE_THROWN = { 18, 5, "ranged" },
    INVTYPE_RANGEDRIGHT = { 18, 5, "ranged" }, INVTYPE_RELIC = { 18, 5, "relic" },
}
-- The slots whose armor comes in cloth, leather, mail and plate.
local BODY = { [1] = true, [3] = true, [5] = true, [6] = true, [7] = true, [8] = true, [9] = true, [10] = true }
local WORN = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }
-- The heaviest armor each class wears, under level 40 and from it.
local ARMOR = { [1] = { 3, 4 }, [2] = { 3, 4 }, [3] = { 2, 3 }, [4] = { 2, 2 }, [7] = { 2, 3 }, [11] = { 2, 2 } }
-- The skill line a character has where it can hold a weapon, by the weapon's subclass; one more than five points under
-- its level's most swings wide. A fist weapon lands by Unarmed and a druid's claws by Feral Combat, whatever its
-- hands hold, as the game's own character sheet has it (PaperDollFrameStats).
local SKILL_LINE = { [0] = 44, [1] = 172, [2] = 45, [3] = 46, [4] = 54, [5] = 160, [6] = 229, [7] = 43,
    [8] = 55, [10] = 136, [13] = 473, [15] = 173, [16] = 176, [18] = 226, [19] = 228 }
local UNARMED, FERAL_COMBAT = 162, 3014
local SKILL_BEHIND = 5
local WEAPON, ARMOR_CLASS, FIST, DAGGER = 2, 4, 13, 15

-- What an item is, by its id alone: a piece with no stats yet, in `into` where the caller gives a table, or
-- nil where nothing wears it.
local function itemOf(id, into)
    local _, _, _, loc, _, class, sub = ask("C_Item", "GetItemInfoInstant", id)
    local where = WHERE[words(loc) or ""]
    class, sub = number(class), number(sub)
    if where == nil or sub == nil or (class ~= WEAPON and class ~= ARMOR_CLASS) then return nil end
    into = into or {}
    into.id, into.slot, into.column, into.hand, into.sub = id, where[1], where[2], where[3], sub
    into.weapon, into.dagger = class == WEAPON, class == WEAPON and sub == DAGGER or nil
    return into
end

-- The item with its record on it: quality, item level, the level it needs, what a vendor pays, its set, and
-- whether a second one may be worn (`unique`, and the kind of piece only so many of may be, `limit`). False
-- while the client has not loaded it.
local function recorded(item)
    -- Reading the record of an item the client does not hold asks the server for it, past every bound of ours.
    if plain((ask("C_Item", "IsItemDataCachedByID", item.id))) == false then return false end
    local name, _, quality, level, least, _, _, _, _, _, sells, _, _, _, _, set =
        ask("C_Item", "GetItemInfo", item.id)
    if words(name) == nil then return false end
    item.quality, item.level, item.least = number(quality), number(level), number(least)
    item.sells = number(sells) or 0
    set = number(set)
    item.set = set ~= nil and set > 0 and set or nil
    local unique, _, most, limit = ask("C_Item", "GetItemUniquenessByID", item.id)
    item.unique, item.limit, item.most = plain(unique), number(limit), number(most)
    return item.quality ~= nil and item.level ~= nil and item.least ~= nil
end

-- The stats the client's own call gives an item string, by the weights' names and by its own tags; nil
-- where it gives none, false where one of them does not read or nobody knows it.
local function givenStats(text)
    local raw = tableOf((ask("C_Item", "GetItemStats", text)))
    if raw == nil then return nil end
    U.speaks = true
    local stats, tags = {}, {}
    for tag, value in pairs(raw) do
        local name, amount = statName(plain(tag)), number(value)
        if name == nil or amount == nil then return false end
        if amount ~= 0 then
            stats[name] = (stats[name] or 0) + amount
            tags[tag] = amount
        end
    end
    return stats, tags
end

local suffixText, suffixRows = nil, {}
-- The shipped table's row for bonus list `bonus`, nil for one it does not hold.
local function suffixRow(bonus)
    local row = suffixRows[bonus]
    if row == nil then
        suffixText = suffixText or ";" .. DATA.suffixes .. ";"
        row = suffixText:match(";" .. bonus .. " ([^;]*);") or false
        suffixRows[bonus] = row
    end
    return row or nil
end

-- Whether a version has an effect of its own beside its stats. The table marks each list that changes more than
-- those; a weapon's mark is its damage, which its own tooltip says.
local function ownEffect(item, bonus)
    local row = bonus ~= nil and not item.weapon and suffixRow(bonus)
    return row ~= nil and row ~= false and row:sub(-1) == "*"
end

-- What bonus list `bonus` adds to `item` by the shipped table, each share of the item's budget rounded
-- half up as the client counts it; nil for a list or a budget the table does not hold. A caster's weapon
-- also hits for less than the plain one, which only its own tooltip says.
local function suffixStats(item, bonus)
    local text = suffixRow(bonus)
    local budgets = DATA.budgets[item.quality]
    if text == nil or budgets == nil then return nil end
    if type(budgets) == "string" then
        local rows = {}
        for row in budgets:gmatch("[^,]+") do
            local columns = {}
            for column in row:gmatch("%d+") do columns[#columns + 1] = tonumber(column) end
            rows[#rows + 1] = columns
        end
        budgets = rows
        DATA.budgets[item.quality] = rows
    end
    local budget = budgets[item.level] and budgets[item.level][item.column]
    if budget == nil then return nil end
    local stats = {}
    for name, share in text:gmatch("(%a+)(%d+)") do
        local amount = floor((tonumber(share) * budget + 5000) / 10000)
        if amount > 0 then stats[name] = (stats[name] or 0) + amount end
    end
    return stats
end

local function together(a, b)
    local out = {}
    for name, amount in pairs(a) do out[name] = amount end
    for name, amount in pairs(b) do out[name] = (out[name] or 0) + amount end
    return out
end

-- Whether two readings of one piece agree, a point of rounding apart at most.
local function agree(a, b)
    for name, amount in pairs(a) do
        if abs(amount - (b[name] or 0)) > 1 then return false end
    end
    for name, amount in pairs(b) do
        if a[name] == nil and amount > 1 then return false end
    end
    return true
end

-- One version's stats: the client's own call first, the shipped table beside the item's own stats where
-- the call says nothing of the version or gives the bare item, and nil where the two disagree.
local function versionStats(item, bonus, text, base)
    local given, tags = givenStats(text)
    if given == false or base == false then return nil, "stat" end
    if base == nil and U.speaks then base = {} end
    -- A weapon's damage is no part of the comparison: a version can hit for less than the plain one.
    local dps = given and given.dps
    if given then given.dps = nil end
    if base then base.dps = nil end
    local added = suffixStats(item, bonus)
    if given ~= nil and base ~= nil and agree(given, base) and added ~= nil
        and not agree(together(base, added), base) then
        given = nil
    end
    if given == nil then
        if base == nil or added == nil then return nil, "unread" end
        return together(base, added)
    end
    if added ~= nil and not agree(given, together(base or {}, added)) then return nil, "stat" end
    given.dps = dps
    return given, tags
end

-- "33.9" and "33,9" alike.
local function decimal(text)
    return text and tonumber((text:gsub(",", "."))) or nil
end

-- The figure `text` holds where the client's own words `template` have their "%s".
local function figureIn(template, text)
    local before, after = template:match("^(.-)%%%d*%$?s(.*)$")
    if before == nil then return nil end
    before, after = before:gsub("%p", "%%%0"), after:gsub("%p", "%%%0")
    return decimal(text:match("^" .. before .. "([%d.,]+)" .. after .. "$"))
end

local LINE_KINDS = { ItemSpellTriggerOnUse = 44, ItemSpellTriggerOnEquip = 45, ItemSpellTriggerOnProc = 46 }
local TRIGGERS = { "ITEM_SPELL_TRIGGER_ONUSE", "ITEM_SPELL_TRIGGER_ONEQUIP", "ITEM_SPELL_TRIGGER_ONPROC" }
-- The client's sentences for a plain stat open as an effect does ("Equip: Improves your chance to hit by 1.0%."): the
-- stat each speaks of, by its part of the string's name. One may name damage and healing where the stat call gives
-- spell power, so the three are one here.
local SENTENCES = { DEFENSE = "def", DODGE_PCT = "dodge", PARRY_PCT = "parry", BLOCK_CHANCE = "block",
    BLOCK_VALUE = "bv", HIT_PERCENT = "hit", CRIT_PERCENT = "crit", HASTE_PCT = "haste", EXPERTISE_PCT = "exp",
    ATTACK_POWER = "ap", RANGED_ATTACK_POWER = "rap", MANA_REGEN = "regen", HEALTH_REGEN = "hregen",
    HOLY_DAMAGE = "holy", FIRE_DAMAGE = "fire", NATURE_DAMAGE = "nature", FROST_DAMAGE = "frost",
    SHADOW_DAMAGE = "shadow", ARCANE_DAMAGE = "arcane", SPELL_POWER = "sp", SPELL_DAMAGE = "sp",
    SPELL_HEALING = "sp", SPELL_HEALING_INCREASE_DAMAGE = "sp", SPELL_HEALING_DECREASE_DAMAGE = "sp" }
local SPELLS = { sp = true, sd = true, heal = true }

-- A line with its figures out, and one of the client's formats as such a line.
local function figureless(text)
    return (text:gsub("%d+[.,]%d+", "#"):gsub("%d+", "#"))
end

local function lineOf(format)
    return figureless((format:gsub("%%%d*%$?[%d.]*[dfs]", "0"):gsub("%%%%", "%%")))
end

local stated
-- The stat a line of a tooltip states as a sentence, nil for any other line. The client holds two sets of them: by the
-- line, and by the stat's own tag, which stands behind its "Equip:".
local function statOf(left)
    if stated == nil then
        stated = {}
        for part, name in pairs(SENTENCES) do
            for _, way in ipairs({ "_INCREASE", "_DECREASE" }) do
                local text = words(rawget(_G, "TOOLTIP_ITEM_STAT_" .. part .. way))
                if text then stated[lineOf(text)] = name end
            end
        end
        local equip = words(rawget(_G, "ITEM_SPELL_TRIGGER_ONEQUIP"))
        for tag, name in pairs(equip and STAT or {}) do
            local text = words(rawget(_G, tag))
            if text then stated[lineOf(equip .. " " .. text)] = SPELLS[name] and "sp" or name end
        end
    end
    return stated[figureless(left)]
end

local function opensEffect(line, left)
    local kind = number(line.type)
    local enum = type(_G.Enum) == "table" and _G.Enum.TooltipDataLineType or nil
    for name, value in pairs(LINE_KINDS) do
        if kind ~= nil and kind == (type(enum) == "table" and enum[name] or value) then return true end
    end
    for i = 1, left and #TRIGGERS or 0 do
        local trigger = words(rawget(_G, TRIGGERS[i]))
        if trigger and left:sub(1, #trigger) == trigger then return true end
    end
    return false
end

-- What an item string's own tooltip says beyond its stats: whether it has an effect (a line that opens on
-- the client's Use:, Equip: or Chance on hit: and is none of its sentences for a stat), the stats it has such a
-- sentence for (`states`), a weapon's damage a second and speed, and what a shield blocks. nil where the tooltip
-- does not read, or not yet.
local function tooltipOf(text)
    local data = tableOf((ask("C_TooltipInfo", "GetHyperlink", text)))
    local lines = data and tableOf(data.lines)
    if lines == nil or #lines == 0 then return nil end
    local said = { effect = false }
    local each, blocks = words(rawget(_G, "DPS_TEMPLATE")), words(rawget(_G, "SHIELD_BLOCK_TEMPLATE"))
    for i = 1, #lines do
        local line = tableOf(lines[i])
        if line == nil then return nil end
        local left, right = words(line.leftText), words(line.rightText)
        if i == 1 and (left == nil or left == plain(rawget(_G, "RETRIEVING_ITEM_INFO"))) then return nil end
        if opensEffect(line, left) then
            local stat = left and statOf(left)
            if stat then
                said.states = said.states or {}
                said.states[stat] = true
            else
                said.effect = true
            end
        end
        if left and each and said.dps == nil then said.dps = figureIn(each, left) end
        if left and blocks and said.block == nil then said.block = figureIn(blocks, left) end
        if right and said.speed == nil then said.speed = decimal(right:match("(%d+[.,]%d+)")) end
    end
    return said
end

-- `item` with the stats of one of its versions (`bonus` nil for the plain item), or nil and why. `base` is
-- the plain item's own stats where the caller holds them.
local function pieceOf(item, bonus, text, base)
    local stats, tags
    if bonus == nil then
        stats, tags = givenStats(text)
        if stats == false then return nil, "stat" end
        if stats == nil then
            if not U.speaks then return nil, "unread" end
            stats, tags = {}, {}
        end
    elseif ownEffect(item, bonus) then
        return nil, "effect"
    else
        stats, tags = versionStats(item, bonus, text, base)
        if stats == nil then return nil, tags end
    end
    if tags == nil then
        tags = {}
        for name, amount in pairs(stats) do
            if TAG[name] then tags[TAG[name]] = amount end
        end
    end
    local piece = {}
    for key, value in pairs(item) do piece[key] = value end
    piece.text, piece.stats, piece.tags = text, stats, tags
    piece.given, stats.dps = stats.dps, nil
    return piece
end

local NONE = {}

-- The piece with what its tooltip says: true, or nil and why where it has an effect, does not read, states a stat the
-- stat call does not give, or a weapon's damage is not told or told two ways.
local function looked(piece, said)
    said = said or tooltipOf(piece.text)
    if said == nil then return nil, "unread" end
    if piece.weapon then
        local told, given = said.dps, piece.given
        if told and given and abs(told - given) > 0.1 + given / 50 then return nil, "stat" end
        piece.dps, piece.speed = told or given, said.speed
        if piece.dps == nil then return nil, "unread" end
        piece.tags[TAG.dps] = piece.dps
    end
    piece.block = said.block
    if said.effect then return nil, "effect" end
    for name in pairs(said.states or NONE) do
        local given = false
        for stat, amount in pairs(piece.stats) do
            given = given or amount ~= 0 and (stat == name or name == "sp" and SPELLS[stat] == true)
        end
        if not given then return nil, "stat" end
    end
    return true
end

-- ── The character ───────────────────────────────────────────────────────────

local BEAR_FORMS = { 5487, 9634 }
local CAT_FORMS = { 768 }
-- A tree whose own calling is not damage, for a role the talents leave open.
local CALLING = { PALADIN_HOLY = "heal", PALADIN_PROTECTION = "tank", WARRIOR_PROTECTION = "tank",
    PRIEST_DISCIPLINE = "heal", PRIEST_HOLY = "heal", SHAMAN_RESTORATION = "heal", DRUID_RESTORATION = "heal" }
local ROLE_WORDS = { damage = "DAMAGER", heal = "HEALER", tank = "TANK" }
-- The fewest talent ranks that speak for a role.
local ROLE_RANKS = 3

local function treeOf(key)
    return (key:gsub("_HEAL$", ""):gsub("_TANK$", ""))
end

-- The active talents: the points by tree group, the ranks by definition, and the trees' names in the
-- client's language; nil where the client does not say.
local function talentsOf(class)
    local group = number((ask("C_SpecializationInfo", "GetActiveSpecGroup")))
    local config = group and number((ask("C_SpecializationInfo", "GetCombatConfigIDForSpecGroup", group)))
        or number((ask("C_ClassTalents", "GetActiveConfigID")))
    if config == nil then return nil end
    local groups, points, ranks, names = {}, {}, {}, {}
    for _, tree in ipairs(DATA.trees[class]) do
        if points[tree[1]] == nil then groups[#groups + 1], points[tree[1]] = tree[1], 0 end
    end
    local infos = tableOf((ask("C_Traits", "GetGroupCurrencyInfo", config, groups)))
    if infos == nil then return nil end
    for i = 1, #infos do
        local info = tableOf(infos[i])
        local id = info and number(info.traitNodeGroupID)
        local currency = info and tableOf(info.currencyInfos)
        currency = currency and tableOf(currency[1])
        if id and points[id] then points[id] = currency and number(currency.spent) or 0 end
    end
    local info = tableOf((ask("C_Traits", "GetConfigInfo", config)))
    -- Only a class with more than one role, or a talent for a kind of weapon, needs its talents one by one.
    local each = DATA.roles[class] ~= nil or DATA.mastery[class] ~= nil
    for _, tree in ipairs(info and tableOf(info.treeIDs) or {}) do
        for _, shown in ipairs(tableOf((ask("C_Traits", "GetGroupDisplayInfoByTreeID", tree))) or {}) do
            shown = tableOf(shown)
            local id = shown and number(shown.groupID)
            if id then names[id] = words(shown.displayName) end
        end
        for _, node in ipairs(each and tableOf((ask("C_Traits", "GetTreeNodes", tree))) or {}) do
            local held = tableOf((ask("C_Traits", "GetNodeInfo", config, node)))
            local rank, active = held and number(held.activeRank), held and tableOf(held.activeEntry)
            local entry = rank and rank > 0 and active
                and tableOf((ask("C_Traits", "GetEntryInfo", config, active.entryID)))
            local talent = entry and number(entry.definitionID)
            if talent then ranks[talent] = rank end
        end
    end
    return points, ranks, names
end

-- The build the talents make: the tree with the most points (the class's own where none is ahead), and the
-- role its talents speak for, as our Gear Check reads them.
function U.buildOf(class, points, ranks, spells)
    local trees = DATA.trees[class]
    local best, tree, own = 0, nil, false
    for _, row in ipairs(trees) do
        if (points[row[1]] or 0) > best then best = points[row[1]] end
    end
    for _, row in ipairs(trees) do
        if best > 0 and points[row[1]] == best then
            tree = tree or row[2]
            own = own or row[2] == trees.default
        end
    end
    if tree == nil or own then tree = trees.default end
    if tree == "DRUID_FERAL_BEAR" then tree = "DRUID_FERAL_CAT" end
    local speaks = DATA.roles[class]
    if speaks == nil then return tree end
    local sums = {}
    for role, talents in pairs(speaks) do
        sums[role] = 0
        for talent in talents:gmatch("%d+") do sums[role] = sums[role] + (ranks[tonumber(talent)] or 0) end
    end
    local bear = false
    if class == 11 then
        bear = sums.bear >= 2 and sums.bear > sums.cat
            and (spells(BEAR_FORMS[1]) or spells(BEAR_FORMS[2]))
        if tree == "DRUID_FERAL_CAT" then return bear and "DRUID_FERAL_BEAR_TANK" or tree end
    end
    local role, most = "damage", -1
    for _, name in ipairs({ "damage", "tank", "heal" }) do
        local sum = sums[name] or 0
        if sum >= ROLE_RANKS and (name ~= "tank" or class ~= 11 or bear) then
            if sum > most or (sum == most and CALLING[tree] == name) then role, most = name, sum end
        end
    end
    if role == "damage" then return tree end
    if DATA.weights[tree .. (role == "heal" and "_HEAL" or "_TANK")] then
        return tree .. (role == "heal" and "_HEAL" or "_TANK")
    end
    if role == "tank" then
        return class == 1 and "WARRIOR_PROTECTION_TANK" or class == 2 and "PALADIN_PROTECTION_TANK"
            or "DRUID_FERAL_BEAR_TANK"
    end
    if class == 5 then
        local groups = {}
        for _, row in ipairs(trees) do groups[row[2]] = points[row[1]] or 0 end
        return groups.PRIEST_HOLY > groups.PRIEST_DISCIPLINE and "PRIEST_HOLY_HEAL" or "PRIEST_DISCIPLINE_HEAL"
    end
    return class == 2 and "PALADIN_HOLY_HEAL" or class == 7 and "SHAMAN_RESTORATION_HEAL"
        or "DRUID_RESTORATION_HEAL"
end

-- A build's name in the client's own words: its tree, and its role where the tree has more than one.
local function nameOf(key, class, names)
    local role = key:match("_HEAL$") and "heal" or key:match("_TANK$") and "tank" or "damage"
    local tree = treeOf(key)
    local shared = role ~= "damage" or tree == "DRUID_FERAL_CAT"
        or DATA.weights[tree .. "_HEAL"] ~= nil or DATA.weights[tree .. "_TANK"] ~= nil
    local name
    for _, row in ipairs(DATA.trees[class]) do
        if row[2] == tree then name = name or names[row[1]] end
    end
    if name and not shared then return name end
    name = name or words((ask(nil, "UnitClass", "player")))
    local word = words(rawget(_G, ROLE_WORDS[role]))
    if name and word then return name .. ", " .. word end
    return name or word
end

-- Whether the character has learned a form the build fights in: its weights say nothing of it without. A cat's
-- under level 20, where the form is learned, are a bear's.
local function hasForm(key, level)
    local cat = key == "DRUID_FERAL_CAT"
    if not cat and key ~= "DRUID_FERAL_BEAR_TANK" then return true end
    for _, form in ipairs(cat and level >= 20 and CAT_FORMS or BEAR_FORMS) do
        if knows(form) then return true end
    end
    return false
end

-- Whether `key` is one of the class's own rows of the weights.
local function ownRole(class, key)
    if type(key) ~= "string" or weightText(key) == nil then return false end
    for _, row in ipairs(DATA.trees[class]) do
        if row[2] == treeOf(key) then return true end
    end
    return false
end

-- What moves the character: worn gear, level, talents and a spell learned. It is read again at the next
-- question after one of them, never on its own, and after a fight where the fight hid part of its sheet.
-- PLAYER_LEVEL_UP comes before the client answers the new level, PLAYER_LEVEL_CHANGED after.
local EVENTS = { "PLAYER_EQUIPMENT_CHANGED", "PLAYER_LEVEL_UP", "PLAYER_LEVEL_CHANGED", "TRAIT_CONFIG_UPDATED",
    "ACTIVE_COMBAT_CONFIG_CHANGED", "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_TALENT_UPDATE",
    "LEARNED_SPELL_IN_SKILL_LINE", "PLAYER_REGEN_ENABLED" }
local FIGHT_OVER = "PLAYER_REGEN_ENABLED"
-- The character by role, why there is none, and whether a fight hid a part of its sheet: each until it moves.
local held, denied, hidden = {}, {}, false
-- The client may bring up late what a reading right after a login or a change goes by: the line of an effect, a
-- tooltip whole, the figures of the sheet, a spellbook. What was read is looked at once more, at the first question
-- after so many seconds and out of a fight: when that is due, false once it was, nil before the character is read.
local SECOND_LOOK, due = 2, nil

function U.forget()
    held, denied, hidden, due = {}, {}, false, nil
end

local function moved(_, event)
    if event ~= FIGHT_OVER or hidden then U.forget() end
end

local function listen()
    if U.frame ~= nil then return end
    U.frame = false
    local create = rawget(_G, "CreateFrame")
    if type(create) ~= "function" then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return end
    U.frame = frame
    pcall(frame.SetScript, frame, "OnEvent", moved)
    -- Each under its own pcall: a client that does not know one refuses it alone.
    for i = 1, #EVENTS do pcall(frame.RegisterEvent, frame, EVENTS[i]) end
end

local function wornPiece(slot)
    local raw = ask(nil, "GetInventoryItemLink", "player", slot)
    local link = words(raw)
    if link == nil then
        -- An empty slot answers nothing for its id too; anything else worn there did not read.
        if rawequal(raw, nil) and rawequal(ask(nil, "GetInventoryItemID", "player", slot), nil) then
            return nil
        end
        return nil, "unread"
    end
    local id, suffix = BBB:ItemVersionOfLink(link)
    if id == nil or suffix == nil then return nil, "unread" end
    local item = itemOf(id)
    if item == nil then return nil, "unread" end
    if not recorded(item) then
        ask("C_Item", "RequestLoadItemDataByID", id)
        return item, "wait"
    end
    local base = "item:" .. id
    local bonus = suffix ~= 0 and BBB:ItemSuffixBonus(id, suffix) or nil
    local text = BBB:ItemVersionString(id, suffix)
    local piece, why = pieceOf(item, bonus, text, bonus and (givenStats(base)))
    if piece == nil then return item, why end
    local good, reason = looked(piece)
    piece.link = link
    if not good then return piece, reason end
    return piece
end

-- The worn gear: a piece by slot, why a slot is not judged against, and the pieces worn of each set; or nil
-- while one of them is still loading.
local function gear()
    local worn, left, sets, loading = {}, {}, {}, false
    -- Once through first, so a piece with no stats is told from a call that answers nothing.
    for i = 1, #WORN do givenStats(words((ask(nil, "GetInventoryItemLink", "player", WORN[i]))) or "") end
    for i = 1, #WORN do
        local slot = WORN[i]
        worn[slot], left[slot] = wornPiece(slot)
        loading = loading or left[slot] == "wait"
        local set = worn[slot] and worn[slot].set
        if set then sets[set] = (sets[set] or 0) + 1 end
    end
    if loading then return nil end
    for i = 1, #WORN do
        local piece = worn[WORN[i]]
        -- One piece of a set alone has no bonus to lose.
        if piece and piece.set and sets[piece.set] > 1 then left[WORN[i]] = left[WORN[i]] or "set" end
    end
    return worn, left, sets
end

-- What the character's sheet shows, the same whatever the role: its most health and mana, the health of a point of
-- Stamina (`sta`), the chance to hit of a weapon in hand, a bow and a spell (`hit`, `shot`, `spell`), that of a critical
-- blow and shot (`crit`, `aim`) and what a point of Agility gives of it (`each`), Agility, attack power in hand and with
-- a bow, spell damage, the rank of the talent for one kind of weapon, and 1 for each kind of spell known that a build
-- turns on: a caster's `filler`, a druid's `bear` and `cat`.
local FIGURES = { "health", "mana", "sta", "hit", "shot", "spell", "crit", "aim", "each", "agi", "ap", "rap", "sp",
    "talent", "filler", "bear", "cat" }
-- What each kind of build hits and crits with, beside a weapon in hand.
local HITS, CRITS = { ranged = "shot", caster = "spell" }, { ranged = "aim" }

local function figure(space, member, ...)
    return number((ask(space, member, ...)))
end

local function total(call)
    local a, b, c = ask(nil, call, "player")
    a, b, c = number(a), number(b), number(c)
    return a and b and c and a + b + c or nil
end

local function chance(rating, modifier)
    local a, b = figure(nil, "GetCombatRatingBonus", rating), figure(nil, modifier)
    return a and b and a + b or nil
end

local function knowsAny(spells)
    for _, spell in ipairs(spells or {}) do
        if knows(spell) then return true end
    end
    return false
end

-- The sheet by those names for the build `me`, and as one text ("health4423 mana3237 ..."), nil where a figure the
-- build reckons with does not read. `talent` is the rank, which the caller has read.
local function sheetFor(me, talent)
    local _, agi = ask(nil, "UnitStat", "player", 2)
    local sheet = { health = figure(nil, "UnitHealthMax", "player"), mana = figure(nil, "UnitPowerMax", "player", 0),
        sta = figure(nil, "UnitHPPerStamina", "player"), hit = chance(6, "GetHitModifier"),
        shot = chance(7, "GetRangedHitModifier"), spell = chance(8, "GetSpellHitModifier"),
        crit = figure(nil, "GetCritChance"), aim = figure(nil, "GetRangedCritChance"),
        -- The client answers a fraction, so a hundred Agility's is one's in percent.
        each = figure(nil, "GetCritChanceFromStat", 2, 100), agi = number(agi), ap = total("UnitAttackPower"),
        rap = total("UnitRangedAttackPower"), talent = talent }
    local missing = sheet.health == nil or sheet.mana == nil or sheet.ap == nil or sheet.rap == nil
        or sheet[HITS[me.kind] or "hit"] == nil
    if me.role ~= "heal" and me.kind ~= "caster" then
        missing = missing or sheet.each == nil or sheet[CRITS[me.kind] or "crit"] == nil
    end
    for school = 2, 7 do
        local power = figure(nil, "GetSpellBonusDamage", school)
        if power == nil then missing = true elseif sheet.sp == nil or power > sheet.sp then sheet.sp = power end
    end
    for _, tree in ipairs(DATA.trees[me.class]) do
        local schools = SCHOOLS[tree[2]]
        if schools and knowsAny(schools.spells) then sheet.filler = 1 end
    end
    if me.class == 11 then
        sheet.bear, sheet.cat = knowsAny(BEAR_FORMS) and 1 or nil, knowsAny(CAT_FORMS) and 1 or nil
    end
    if missing then return sheet, nil end
    local written = {}
    for i = 1, #FIGURES do
        local value = sheet[FIGURES[i]]
        if value and abs(value) < 1e9 then
            written[#written + 1] = FIGURES[i] .. ("%.6f"):format(value):gsub("%.?0+$", "")
        end
    end
    return sheet, table.concat(written, " ")
end

-- The character's rank with one weapon line, nil where the client says nothing of it.
local function rankOf(line)
    local info = tableOf((ask("C_SkillInfo", "GetSkillLineInfoByID", line)))
    local rank = info and number(info.rank)
    return rank and (rank > 0 and rank + (number(info.modifier) or 0) or 0)
end

-- The skill a weapon of the character's lands by, 0 where it has none, nil where the client does not say.
local function skillWith(me, piece)
    if me.hands == CLAWS then return rankOf(FERAL_COMBAT) end
    local line = piece.sub == FIST and UNARMED or SKILL_LINE[piece.sub]
    if line == nil or not me.armed then return nil end
    return rankOf(line) or 0
end

-- Whether the client says that the character can hold no weapon of this kind.
local function unheld(me, item)
    local line = SKILL_LINE[item.sub]
    return line ~= nil and me.armed == true and (rankOf(line) or 0) == 0
end

local function wearable(id)
    return plain((ask("C_PlayerInfo", "CanUseItem", id)))
end

-- Two of the client's no's are believed only where it says yes to what the character is: that it has a skill
-- with some weapon (`armed`), and that it can wear something it has on (`honest`).
local function believe(me)
    for _, line in pairs(SKILL_LINE) do me.armed = me.armed or (rankOf(line) or 0) > 0 end
    for i = 1, #WORN do
        local worn = me.worn[WORN[i]]
        me.honest = me.honest or worn ~= nil and wearable(worn.id) == true
    end
end

local function read(key)
    local _, _, class = ask(nil, "UnitClass", "player")
    class = number(class)
    local level = number((ask(nil, "UnitLevel", "player")))
    if class == nil or DATA.trees[class] == nil or level == nil then return nil, "class" end
    if key ~= nil and not ownRole(class, key) then return nil, "role" end
    local points, ranks, names = talentsOf(class)
    if key == nil then
        if points == nil then return nil, "talents" end
        key = U.buildOf(class, points, ranks, knows)
    end
    if not U.build(key, level, false, knows) then return nil, key:match("_TANK$") and "role" or "level" end
    if not hasForm(key, level) then return nil, "form" end
    local worn, left, sets = gear()
    if worn == nil then return nil, "wait" end
    local me = U.build(key, level, worn[17] ~= nil and worn[17].hand == "shield", knows)
    me.class, me.worn, me.left, me.sets = class, worn, left, sets
    me.mastery = ranks and ranks[DATA.mastery[class] or 0] or 0
    me.name = nameOf(key, class, names or {})
    me.armor = (ARMOR[class] or { 1, 1 })[level >= 40 and 2 or 1]
    local sheet
    sheet, me.sheet = sheetFor(me, me.mastery)
    hidden = hidden or me.sheet == nil
    me.health, me.mana, me.perSta = sheet.health, sheet.mana, sheet.sta
    -- A client still logging in answers a sheet it has not filled.
    if (me.health or 0) <= 1 or me.mana == nil or (me.mana <= 0 and not MANALESS[class]) then return nil, "sheet" end
    me.dual = plain((ask(nil, "CanDualWield"))) == true
    me.hit = sheet[HITS[me.kind] or "hit"]
    if me.role ~= "heal" and me.kind ~= "caster" then
        me.crit, me.perAgi = sheet[CRITS[me.kind] or "crit"], sheet.each
        me.ownCrit = sheet.agi and sheet.each and DATA.baseCrit[class] + sheet.agi * sheet.each or nil
    end
    me.ap, me.rap, me.sp = sheet.ap, sheet.rap, sheet.sp
    me.scale = U.scale(me, class)
    U.pooled(me, class)
    believe(me)
    local weapon, skill = me.worn[me.kind == "ranged" and 18 or 16], nil
    if me.hands == CLAWS then
        skill = skillWith(me)
    elseif weapon and weapon.weapon then
        skill = skillWith(me, weapon) or 0
    end
    me.behind = skill and max(0, 5 * level - skill) or 0
    me.answers, me.kept = {}, 0
    return me
end

-- Why there is no character that only an event can change; any other reason stands for its frame, and a worn piece
-- that is still loading for these seconds.
local LASTING = { class = true, talents = true, level = true, role = true, form = true }
local LOADING = 0.25

local function now()
    return number((ask(nil, "GetTime"))) or 0
end

-- Whether a worn piece shows an effect it did not, or reads where it did not. `pause` runs between two pieces.
local function wornAnew(me, pause)
    for i = 1, #WORN do
        local slot = WORN[i]
        local piece, why = me.worn[slot], me.left[slot]
        if pause then pause() end
        if why == "unread" then
            local _, still = wornPiece(slot)
            if still ~= "unread" then return true end
        elseif piece and piece.text and why ~= "effect" and why ~= "stat" then
            local said = tooltipOf(piece.text)
            if said and said.effect then return true end
        end
    end
    return false
end

local function secondLook()
    due, denied = false, {}
    for _, me in pairs(held) do
        -- What it was asked about until now may have lacked an effect's line as well.
        me.answers, me.kept = {}, 0
        local _, sheet = sheetFor(me, me.mastery)
        if sheet ~= nil and sheet ~= me.sheet or wornAnew(me) then
            held, hidden = {}, false
            return
        end
    end
end

-- The character as the rule reads it for the build `key` (its talents' own where nil), or nil and why:
-- "class", "talents", "level" or "role" (its weights start higher, or a tank row is not held), "form" (a druid
-- that has not learned the build's), "wait" (a worn piece is still loading) or "sheet" (a fight hides it, or the
-- client has not filled it yet).
function U.me(key)
    listen()
    if due and now() >= due and not BBB.ClientInCombat() then secondLook() end
    local at = key or "own"
    if held[at] then return held[at] end
    local no, moment = denied[at], now()
    if no and (LASTING[no.why] or no.at == moment or no.why == "wait" and moment - no.at < LOADING) then
        return nil, no.why
    end
    local me, why = read(key)
    held[at] = me
    denied[at] = me == nil and { why = why, at = moment } or nil
    if due == nil and (me ~= nil or LASTING[why]) then due = moment + SECOND_LOOK end
    return me, why
end

-- Whether nothing is in doubt about how often `piece` lands in the hand that holds `was`: its skill (`skill`, read once
-- for an item) is near the level's most, or no lower than that of the weapon that comes out, whose lag is in the crit.
local function trained(me, piece, was)
    if not piece.weapon or me.hands == nil or me.hands == CLAWS then return true end
    if (me.kind == "ranged") ~= (piece.hand == "ranged") then return true end
    local have = piece.skill
    if have == nil then return false end
    if have >= 5 * me.level - SKILL_BEHIND then return true end
    local his = was and was.weapon and skillWith(me, was) or 0
    return his > 0 and have >= his
end

-- Whether the item is of a kind this character wears, told without the client's record of it, or nil and why
-- not: heavier armor or a weapon of a kind it cannot hold ("use"), or lighter armor than it has on.
local function fits(me, item)
    if BODY[item.slot] then
        local worn = me.worn[item.slot]
        if item.sub > me.armor then return nil, "use" end
        if item.sub < (worn and worn.sub or me.armor) then return nil, "lighter" end
    elseif item.weapon and unheld(me, item) then
        return nil, "use"
    end
    return true
end

-- Whether this character can wear the item now, nil where the client does not say.
local function usable(me, item)
    if item.least > me.level then return false end
    local can = wearable(item.id)
    if can == false and not me.honest then return nil end
    return can
end

-- ── One piece ───────────────────────────────────────────────────────────────

-- The ways a piece can be worn, each `{ slot, emptied... }`: one of a pair, a two-hander over both hands, a
-- one-hander over the hand it takes.
local function placesOf(me, piece)
    local slot, hand, worn = piece.slot, piece.hand, me.worn
    if hand == nil then
        if slot == 11 or slot == 13 then return { { slot, slot }, { slot + 1, slot + 1 } } end
        return { { slot, slot } }
    end
    if hand == "ranged" or hand == "relic" then return { { 18, 18 } } end
    if hand == "two" then return { { 16, 16, 17 } } end
    local two = worn[16] ~= nil and worn[16].hand == "two"
    if hand == "shield" or hand == "held" then
        return { two and { 17, 16, 17 } or { 17, 17 } }
    end
    local out = {}
    if hand ~= "off" then out[1] = { 16, 16 } end
    if hand ~= "main" and me.dual and worn[16] ~= nil and worn[16].weapon and not two then
        out[#out + 1] = { 17, 17 }
    end
    return out
end

local gone = {}

-- Whether the client would refuse the piece for what stays on: a second one of its own, or one more of a kind
-- only so many of may be worn. A client that says nothing of it is taken to refuse a second one.
local function barred(me, piece)
    local kin = 0
    for i = 1, #WORN do
        local worn = me.worn[WORN[i]]
        if worn ~= nil and worn ~= gone[1] and worn ~= gone[2] then
            if worn.id == piece.id and piece.unique ~= false then return true end
            if piece.limit and worn.limit == piece.limit then kin = kin + 1 end
        end
    end
    return piece.limit ~= nil and kin >= (piece.most or 1)
end

-- One of those ways weighed: U.change's answers, or nil and why.
local function weigh(me, piece, place)
    local worn, slot = me.worn, place[1]
    if (slot == 16 or slot == 17) and (me.left[16] == "unread" or me.left[17] == "unread") then
        return nil, "worn"
    end
    wiped(gone)
    for i = 2, #place do
        local at = place[i]
        if me.left[at] then return nil, "worn" end
        gone[#gone + 1] = worn[at]
    end
    if not trained(me, piece, worn[slot]) then return nil, "skill" end
    local main, off = worn[16], worn[17]
    if slot == 16 then
        main = piece
        if piece.hand == "two" then off = nil end
    elseif slot == 17 then
        off = piece
        if main and main.hand == "two" then main = nil end
    end
    if me.hands then
        -- No weapon in the hand that fights: only what goes there says anything.
        local fights = me.kind == "ranged" and 18 or 16
        if slot ~= fights and not (worn[fights] and worn[fights].weapon) then return nil, "hands" end
        -- What the other hand holds is in every figure.
        if fights == 16 and (slot == 16 or slot == 17) and (me.left[16] or me.left[17]) then
            return nil, "worn"
        end
    end
    if barred(me, piece) then return nil, "twin" end
    return U.change(me, piece, gone, main, off)
end

-- The best way to wear `piece`: the gain, the least and the most it can be, the health and mana, and the slot;
-- or nil and why no way was weighed. `places` is placesOf's answer where the caller holds it.
function U.best(me, piece, places)
    local gain, least, most, health, mana, slot, good, why
    for _, place in ipairs(places or placesOf(me, piece)) do
        local a, b, c, d, e = weigh(me, piece, place)
        if a == nil then
            why = why or b
        else
            local fine = U.offered(a, b, d, e)
            if gain == nil or (fine and not good) or (fine == good and a > gain) then
                gain, least, most, health, mana, slot, good = a, b, c, d, e, place[1], fine
            end
        end
    end
    if gain == nil then return nil, why or "slot" end
    return gain, least, most, health, mana, slot
end

-- Whether the rule calls it an upgrade: enough of a gain, not in doubt, and little enough lost.
function U.offered(gain, least, health, mana)
    return gain >= U.LEAST_GAIN and least >= 0 and health >= -U.MOST_LOST and mana >= -U.MOST_LOST
end

-- Whether what looks a gain may be a loss, or a loss a gain.
function U.close(gain, least, most)
    return (gain > 0 and least < 0) or (gain < 0 and most > 0)
end

-- Whether a piece is plainly no upgrade: the most it can gain is under `share` of the least that counts.
function U.short(most, share)
    return most < U.LEAST_GAIN * (share or 1)
end

local function profileOf(me)
    local left = {}
    for slot, reason in pairs(me.left) do left[slot] = reason end
    return { key = me.key, role = me.role, name = me.name, level = me.level, left = left, sheet = me.sheet }, left
end

--- The build BBB:UpgradeGain and BBB:UpgradeList reckon with: `{ key, role ("damage", "heal" or "tank"),
--- name (the tree in the client's own words, with the role where the tree has more than one), level, left, sheet }`,
--- `left` the worn slots nothing is judged against and why ("set", "effect", "stat", "unread"), and `sheet` the
--- figures the answers rest on beside the gear, as one text of names and numbers (FIGURES above) and the same for every
--- role, nil while one of them does not read; or nil and why (U.me's words). `role` is a key of BBB:UpgradeRoles, the
--- talents' own where nil.
function BBB:UpgradeProfile(role)
    local me, why = U.me(role)
    if me == nil then return nil, why end
    return (profileOf(me))
end

--- The roles the weights hold for this character's class at its level, in the order of its trees, a tree's
--- damage last: `{ { key, role, name, own } }`, `own` true for the one its talents speak for.
function BBB:UpgradeRoles()
    local out = {}
    local _, _, class = ask(nil, "UnitClass", "player")
    class = number(class)
    local level = number((ask(nil, "UnitLevel", "player")))
    local trees = class and DATA.trees[class]
    if trees == nil or level == nil then return out end
    local points, ranks, names = talentsOf(class)
    local own = points and U.buildOf(class, points, ranks, knows)
    for _, row in ipairs(trees) do
        for _, ending in ipairs({ "_HEAL", "_TANK", "" }) do
            local key = row[2] .. ending
            local text = weightText(key)
            if text and key ~= "DRUID_FERAL_BEAR" and between(text, level, false) and hasForm(key, level) then
                out[#out + 1] = { key = key, name = nameOf(key, class, names or {}), own = key == own,
                    role = ending == "_HEAL" and "heal" or ending == "_TANK" and "tank" or "damage" }
            end
        end
    end
    return out
end

-- The change of each stat in the client's own tags, what is won and what is lost, most first.
local function changesOf(piece, me, slot)
    local tags = {}
    if piece.tags == nil then return {}, {} end
    for tag, amount in pairs(piece.tags) do tags[tag] = amount end
    local place = { slot, slot }
    for _, one in ipairs(placesOf(me, piece)) do
        if one[1] == slot then place = one end
    end
    for i = 2, #place do
        local worn = me.worn[place[i]]
        for tag, amount in pairs(worn and worn.tags or {}) do tags[tag] = (tags[tag] or 0) - amount end
    end
    local won, lost = {}, {}
    for tag, amount in pairs(tags) do
        local into = amount > 0 and won or lost
        if amount ~= 0 then
            into[#into + 1] = { tag = tag, amount = abs(amount), text = words(rawget(_G, tag)) }
        end
    end
    local function most(a, b)
        if a.amount ~= b.amount then return a.amount > b.amount end
        return a.tag < b.tag
    end
    table.sort(won, most)
    table.sort(lost, most)
    return won, lost
end

-- Whether any way to wear the item takes the place of something the rule can weigh it against, or nil and why not.
local function weighable(me, item, places)
    local why
    for _, place in ipairs(places) do
        local no = nil
        for i = 2, #place do no = no or me.left[place[i]] and "worn" end
        no = no or not trained(me, item, me.worn[place[1]]) and "skill" or nil
        if no == nil then return true end
        why = why or no
    end
    return nil, why or "slot"
end

-- One piece weighed for BBB:UpgradeGain: its answer, or nil and why.
local function gainOf(me, id, suffix, text)
    local item = itemOf(id)
    if item == nil then return nil, "slot" end
    local good, why = fits(me, item)
    if not good then return nil, why end
    if not recorded(item) then
        ask("C_Item", "RequestLoadItemDataByID", id)
        return nil, "wait"
    end
    if usable(me, item) ~= true then return nil, "use" end
    if item.set and (me.sets[item.set] or 0) > 0 then return nil, "set" end
    item.skill = item.weapon and skillWith(me, item) or nil
    local places = placesOf(me, item)
    good, why = weighable(me, item, places)
    -- Asked at every question, since a skill rises without an event: before its stats are read.
    if not good and why == "skill" then return nil, why end
    local bonus = suffix ~= 0 and BBB:ItemSuffixBonus(id, suffix) or nil
    local piece
    piece, why = pieceOf(item, bonus, text, bonus and (givenStats("item:" .. id)))
    if piece == nil then return nil, why end
    good, why = looked(piece)
    if not good then return nil, why end
    local gain, least, most, health, mana, slot = U.best(me, piece, places)
    if gain == nil then return nil, least end
    if U.close(gain, least, most) then return nil, "close" end
    local won, lost = changesOf(piece, me, slot)
    local worn = me.worn[slot] or slot == 17 and me.worn[16] and me.worn[16].hand == "two" and me.worn[16]
    return gain, { upgrade = U.offered(gain, least, health, mana), slot = slot, worn = worn and worn.link or nil,
        won = won, lost = lost, health = health, mana = mana }
end

-- The reasons that go without the character moving: an item loads, a skill rises.
local PASSING = { wait = true, unread = true, use = true, skill = true }
local KEPT = 400

--- How much better `link` is than the worn piece it would replace, in percent (under zero where it is
--- worse), and `{ upgrade, slot, worn, won, lost, health, mana }`: `upgrade` is the list's own verdict,
--- `slot` and `worn` the slot and the link replaced (nil for an empty one), `won` and `lost` its stats,
--- each `{ tag, text, amount }` in the client's words, `health` and `mana` in percent of the most. An
--- enchant counts for neither piece. nil and why where it cannot judge: a word of U.me's, "use" (not this
--- character's to wear, or not yet), "skill" (a weapon it has trained less than the one in that hand),
--- "effect", "set", "stat" (nobody weighed one, or two readings disagree), "unread", "worn" (the piece
--- replaced), "hands" (another way to fight), "shield" (a tank's and a warrior's stays on),
--- "lighter" (a lighter armor type), "twin" (one such piece is all it may wear), "close" (too near to say)
--- or "slot" (nothing worn). `role` is a key of BBB:UpgradeRoles, the talents' own where nil. The answers
--- are kept until the character moves, and handed out as they are: read them, never write them.
function BBB:UpgradeGain(link, role)
    local me, why = U.me(role)
    if me == nil then return nil, why end
    local id, suffix = BBB:ItemVersionOfLink(words(link))
    if id == nil or suffix == nil then return nil, "unread" end
    local text = BBB:ItemVersionString(id, suffix)
    local kept = me.answers[text]
    if kept == nil then
        local gain, detail = gainOf(me, id, suffix, text)
        if gain == nil and PASSING[detail] then return nil, detail end
        if me.kept >= KEPT then me.answers, me.kept = {}, 0 end
        kept = { gain, detail }
        me.answers[text], me.kept = kept, me.kept + 1
    end
    return kept[1], kept[2]
end

-- ── The pieces for sale ─────────────────────────────────────────────────────
-- One job at a time, a turn a frame, cheapest items first, so the rows found stand from the first turn on:
-- a dearer piece never takes the place of a cheaper one that gives as much. An item the client has not
-- loaded is asked for and judged when it comes.

local TURN_MS, TURN_WORK = 3, 400
-- Item data asked for in one turn, out at once, and the seconds without an answer before the rest is given up.
local ASKS, ASKS_OUT, PATIENCE = 40, 200, 10

local function clock()
    return number((ask(nil, "debugprofilestop")))
end

-- One unit of the job's work: its turn ends where its time is spent, or its work where the client has no
-- clock or another addon set it back.
local function step(job)
    job.work = job.work + 1
    local at = clock()
    if at == nil or job.began == nil or at < job.began then
        if job.work >= TURN_WORK then coroutine.yield() end
    elseif at - job.began >= TURN_MS then
        coroutine.yield()
    end
end

-- The min buyout of the item, or of the version `bonus`, that stands at the house, and when it was read, by
-- the quote's own half alone (another player's scan is no offer); nil where none does or no price of that very
-- version is held.
local function forSale(job, id, bonus)
    local quote = BBB:ItemPriceQuote(id, job.quote, bonus)
    local copper = type(quote) == "table" and quote.ownBuyout or nil
    if type(copper) ~= "number" or copper <= 0 then return nil end
    if bonus and quote.variantExact ~= true then return nil end
    if quote.notListed == true and quote.ownFromScan ~= true then return nil end
    return copper, quote.ownAsOf
end

local PAIR = { [12] = 11, [14] = 13 }

-- Whether row `a` leaves nothing for `b`: the same slot, as much gain, for no more gold either way.
local function beats(a, b)
    if (PAIR[a.slot] or a.slot) ~= (PAIR[b.slot] or b.slot) then return false end
    if a.gain < b.gain or a.buyout > b.buyout or a.net > b.net then return false end
    if a.gain ~= b.gain or a.buyout ~= b.buyout or a.net ~= b.net then return true end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return (a.variant or 0) <= (b.variant or 0)
end

local function cheaper(a, b)
    if a.buyout ~= b.buyout then return a.buyout < b.buyout end
    if a.net ~= b.net then return a.net < b.net end
    if a.gain ~= b.gain then return a.gain > b.gain end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return (a.variant or 0) < (b.variant or 0)
end

-- The row among the list's, or among the beaten ones (`under`), which stand again where the one that beat them goes.
local function put(job, row)
    local rows, under = job.list.rows, job.under
    for i = 1, #rows do
        if beats(rows[i], row) then
            under[#under + 1] = row
            return
        end
    end
    for i = #rows, 1, -1 do
        if beats(row, rows[i]) then under[#under + 1] = table.remove(rows, i) end
    end
    local at = 1
    while rows[at] ~= nil and cheaper(rows[at], row) do at = at + 1 end
    table.insert(rows, at, row)
    job.moved = true
end

-- What an item's tooltip said, kept for the session: one list looks at thousands of them.
local looks = {}
local BARE, EFFECT = { effect = false }, { effect = true }

local function lookAt(id)
    local said = looks[id]
    if said == nil then
        said = tooltipOf("item:" .. id)
        if said == nil then return nil end
        if said.effect then said = EFFECT elseif not (said.dps or said.block or said.states) then said = BARE end
        looks[id] = said
    end
    return said
end

-- The reasons that settle a piece: it is not for this character, and nothing about it is in doubt.
local SETTLED = { twin = true, shield = true }

-- One version of an item (`suffix` 0 for the plain item): false where it could not be judged, and "owed"
-- where it may be an upgrade and no price of its own says whether it is for sale.
local function judgeVersion(job, item, said, base, suffix)
    local me = job.me
    local bonus = suffix ~= 0 and BBB:ItemSuffixBonus(item.id, suffix) or nil
    local added = bonus and base and not ownEffect(item, bonus) and suffixStats(item, bonus)
    if added then
        -- The table first, which costs nothing: a version it finds no upgrade in needs no price.
        local draft = job.draft
        draft.stats, draft.dps, draft.speed, draft.block = together(base, added), said.dps, said.speed, said.block
        local gain, _, most = U.best(me, draft, job.places)
        if gain ~= nil and U.short(most, 0.8) then return true end
    end
    local copper, at = forSale(job, item.id, bonus)
    if copper == nil then return true, bonus and "owed" or nil end
    job.priced = true
    local text = BBB:ItemVersionString(item.id, suffix)
    local piece = pieceOf(item, bonus, text, base)
    -- A version's own damage stands on its own tooltip alone.
    if piece == nil or not looked(piece, not (bonus and item.weapon) and said or nil) then return false end
    local gain, least, most, health, mana, slot = U.best(me, piece, job.places)
    if gain == nil then return SETTLED[least] == true end
    if U.offered(gain, least, health, mana) then
        put(job, { itemId = item.id, variant = bonus, link = text, slot = slot, gain = gain, buyout = copper,
            net = max(0, copper - (BBB:VendorSellValue(item.id, text) or item.sells)), at = at })
        return true
    end
    return U.short(most) or (gain >= U.LEAST_GAIN and least >= 0)
end

-- Every version of an item: true where each one for sale was judged.
local function judgeVersions(job, item, said, base, n)
    local all, owed = true, false
    job.priced = false
    for i = 1, n do
        step(job)
        local good, why = judgeVersion(job, item, said, base, job.suffixes[i])
        all, owed = good and all, owed or why == "owed"
    end
    -- One version's own price says the house was read by version; without one, the listing may be any of them.
    for i = 1, owed and not job.priced and n or 0 do
        job.priced = job.priced or forSale(job, item.id, BBB:ItemSuffixBonus(item.id, job.suffixes[i])) ~= nil
    end
    if owed and not job.priced then all = false end
    -- The versions' figures were read for this walk alone.
    if type(BBB.ReleaseVersionPrices) == "function" then BBB:ReleaseVersionPrices(item.id) end
    return all
end

-- An item with its record on it, this character's to wear: true where all that is for sale of it was judged.
local function judged(job, item)
    local me = job.me
    if item.set and (me.sets[item.set] or 0) > 0 then return false end
    item.skill = item.weapon and skillWith(me, item) or nil
    job.places = placesOf(me, item)
    if not weighable(me, item, job.places) then return false end
    local said = lookAt(item.id)
    if said == nil or said.effect then return false end
    local base = givenStats("item:" .. item.id)
    if base == false then return false end
    if base == nil and U.speaks then base = {} end
    if base then base.dps = nil end
    local n = BBB:ItemSuffixList(item.id, job.suffixes)
    if n == 0 then return (judgeVersion(job, item, said, base, 0)) end
    wiped(job.draft)
    for key, value in pairs(item) do job.draft[key] = value end
    return judgeVersions(job, item, said, base, n)
end

local function judge(job, item)
    if item.quality < 1 then return end
    local can = usable(job.me, item)
    if can == false then return end
    local count = can and judged(job, item) and "judged" or "unjudged"
    if count == "unjudged" then job.unjudged[item.id] = true end
    job.list[count] = job.list[count] + 1
end

-- The rows looked at once more: an effect whose spell had not loaded the first time shows now. Such a row goes, its
-- item is one not judged, and what the row had beaten stands again, looked at in its turn.
local function looksAgain(job)
    local list, seen, at = job.list, {}, 1
    while list.rows[at] ~= nil do
        step(job)
        local row = list.rows[at]
        local id = row.itemId
        local effect = looks[id] == EFFECT
        if not effect and not seen[row] then
            seen[row] = true
            local said = tooltipOf(row.link)
            effect = said ~= nil and said.effect
            -- An effect of the item itself is every version's; one of the version's is that version's alone.
            if effect and row.variant ~= nil then said = tooltipOf("item:" .. id) end
            if effect and said ~= nil and said.effect then looks[id] = EFFECT end
        end
        if effect then
            table.remove(list.rows, at)
            if not job.unjudged[id] then
                job.unjudged[id] = true
                list.judged, list.unjudged = list.judged - 1, list.unjudged + 1
            end
            local under = job.under
            job.under, job.moved = {}, true
            for i = 1, #under do put(job, under[i]) end
            at = 1
        else
            at = at + 1
        end
    end
end

-- The items not loaded yet, asked for and judged as they come.
local function waitFor(job, waiting)
    local item, asked, out, last = job.item, {}, 0, now()
    while #waiting > 0 do
        local kept, asks = {}, 0
        for _, id in ipairs(waiting) do
            step(job)
            if itemOf(id, item) and recorded(item) then
                if asked[id] then out = out - 1 end
                last = now()
                judge(job, item)
            else
                if not asked[id] and asks < ASKS and out < ASKS_OUT then
                    asked[id], asks, out = true, asks + 1, out + 1
                    ask("C_Item", "RequestLoadItemDataByID", id)
                end
                kept[#kept + 1] = id
            end
        end
        waiting = kept
        if #waiting > 0 then
            if now() - last >= PATIENCE then
                job.list.unjudged = job.list.unjudged + #waiting
                return
            end
            coroutine.yield()
        end
    end
end

local function collect(job)
    local list, item = job.list, job.item
    -- What is worn may still be loading right after login.
    local since = now()
    while job.me == nil do
        local me, why = U.me(job.role)
        if me == nil and (why ~= "wait" or now() - since >= PATIENCE) then
            list.why = why
            return
        end
        job.me = me
        if me == nil then coroutine.yield() else list.profile, list.left = profileOf(me) end
    end
    local me, ids = job.me, {}
    local n = BBB:PricedItemIds(ids)
    if (n or 0) == 0 then
        list.why = "prices"
        return
    end
    -- By steps of price, each about two fifths over the last.
    local steps, highest = {}, 0
    for i = 1, n do
        step(job)
        local fit, why
        if itemOf(ids[i], item) then fit, why = fits(me, item) end
        local copper = (fit or why == "lighter") and forSale(job, ids[i])
        if copper and not fit then
            list.lighter = list.lighter + 1
        elseif copper then
            local at = floor(math.log(copper) * 3)
            steps[at] = steps[at] or {}
            steps[at][#steps[at] + 1] = ids[i]
            highest = max(highest, at)
        end
    end
    local waiting = {}
    for at = 0, highest do
        for _, id in ipairs(steps[at] or {}) do
            step(job)
            itemOf(id, item)
            if recorded(item) then judge(job, item) else waiting[#waiting + 1] = id end
        end
    end
    waitFor(job, waiting)
    looksAgain(job)
    -- Every row was weighed against what is worn, whose own effects may show only now: then the caller asks again.
    if due ~= false and wornAnew(me, function() step(job) end) then U.forget() end
end

local function finish(job, state)
    if U.job == job then U.job = nil end
    job.list.state = state
    if type(job.changed) == "function" then pcall(job.changed, job.list) end
end

local turn
local function arm(job, delay)
    if not BBB.ClientAfter(delay, function() turn(job) end) then finish(job, "stopped") end
end

function turn(job)
    if U.job ~= job then return end
    -- What it reckons with moved: the caller asks again.
    if job.me and held[job.role or "own"] ~= job.me then return finish(job, "stopped") end
    if BBB.ClientInCombat() then return arm(job, 1) end
    job.began, job.work, job.moved = clock(), 0, false
    local ok, fault = coroutine.resume(job.co)
    if not ok then
        BBB.ClientFault(fault)
        job.list.why = "fault"
        return finish(job, "done")
    end
    if coroutine.status(job.co) == "dead" then
        return finish(job, job.me and held[job.role or "own"] ~= job.me and "stopped" or "done")
    end
    if job.moved and type(job.changed) == "function" then pcall(job.changed, job.list) end
    arm(job, 0)
end

--- The pieces for sale here that make this character better in its role: a list that fills by itself, a few
--- milliseconds a frame, `{ rows, state, why, judged, unjudged, lighter, left, profile }`. `rows`, cheapest first,
--- each `{ itemId, variant (the bonus list, nil for a plain item), link (an item string), slot, gain
--- (percent), buyout, net (less what a vendor pays for it), at (when that price was read) }`, with no row
--- that costs more and gives less than another for its slot. `state` is "reading", "done", or "stopped"
--- where the character changed under it or a worn piece turned out to have an effect (ask again), or where a
--- later list took its place; `why` says why there is nothing to list: "prices" (no price held), "house" (a
--- goblin house, whose prices are not these), "fault" or a word of BBB:UpgradeProfile's. `judged` and
--- `unjudged` count the items for sale this character could wear, `unjudged` those it could not judge; `lighter`
--- counts the ones left out for being of a lighter armor type than it wears, some of them for a later level; and
--- `left` names the worn slots nothing is judged against. No row with `unjudged` 0 and `left` empty means that
--- nothing for sale in its own armor type is better. `options.role` is a key of BBB:UpgradeRoles;
--- `options.changed(list)` runs after a turn that moved the rows and at the end, never for a list another one
--- replaced.
function BBB:UpgradeList(options)
    options = type(options) == "table" and options or {}
    local list = { rows = {}, state = "done", judged = 0, unjudged = 0, lighter = 0, left = {} }
    if U.job then
        U.job.list.state = "stopped"
        U.job = nil
    end
    local profile, why = BBB:UpgradeProfile(options.role)
    if profile == nil and why ~= "wait" then
        list.why = why
        return list
    end
    if type(BBB.IsNeutralAuctionHouse) == "function" and BBB:IsNeutralAuctionHouse() then
        list.why = "house"
        return list
    end
    list.state, list.profile, list.left = "reading", profile, profile and profile.left or list.left
    local job = { list = list, role = options.role, changed = options.changed, quote = {}, suffixes = {},
        draft = {}, item = {}, under = {}, unjudged = {} }
    job.me = profile and held[job.role or "own"] or nil
    job.co = coroutine.create(function() collect(job) end)
    U.job = job
    arm(job, 0)
    return list
end
