-- Upgrades.lua — whether a piece of gear makes this character better in its role, by how much, and
-- which such pieces are for sale here (WoW Forever only); for another of the player's characters too, as
-- its gear record left it (GearRecord.lua). The weights are our own Gear Check's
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

-- Percent: the least gain worth a row, and the most health or mana a piece may cost.
U.LEAST_GAIN, U.MOST_LOST = 1, 5
-- How far a weapon's worth may be off. Shares of the difference: `like` (hands held as before),
-- `slow` (the part that follows speed). Shares of both worths: `unlike` (held another way), `rage`
-- (the same for a warrior). Percent per second of speed: `pace`, `hurry` (warrior), `threat`
-- (tank), `off` (off hand), `shot` (bow). Percent: `kind` per talent rank where the weapon's kind
-- changes, `dagger` where only one of the two is a dagger. Points of skill: `behind`, where a
-- better weapon may add next to nothing.
U.DOUBT = { like = 0.2, slow = 0.5, unlike = 0.2, rage = 0.45, pace = 2, hurry = 7, threat = 18, off = 8,
    shot = 4, kind = 1.5, dagger = 3, behind = 20 }

-- ── What the weights know ───────────────────────────────────────────────────

-- The client's tag, without "_SHORT", to the weights' name. Resistances have a tag per school and
-- count for no role, so they share one name.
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
-- The way back: the client's tag for each name.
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

-- Interpolates between the two rows of "level cells;..." around `level`: the last row past the end,
-- nil below the first. `shield` picks the rows read with a shield in hand ("40s").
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
--
-- What the weights leave out, read from the same model at the same character sheets.

-- Attack power that one damage a second is worth: the only weapon, the main hand beside a second
-- weapon, the off hand.
local HANDS = {
    rage = { 14.6, 11.5, 3.6 }, hybrid = { 14.6, 11.5, 3.6 }, energy = { 15.5, 12, 3.2 },
    tank = { 14.6, 11.5, 3.6 }, ranged = { 14.7 },
}
-- A cat and a bear claw with their weapon's damage and skill, whatever its speed and their off
-- hand.
local CLAWS = { 28 }
-- Weapon subclasses by the talent that favours them: axes and polearms, maces and staves, swords,
-- daggers and fists.
local KIND = { [0] = 1, [1] = 1, [6] = 1, [4] = 2, [5] = 2, [10] = 2, [7] = 3, [8] = 3, [13] = 4, [15] = 4 }
-- `SLOW`: the share of a weapon's worth that follows its speed, for builds whose hard hits use the
-- weapon's damage. `PACE`: the speed the weights were read at.
local SLOW = { WARRIOR_ARMS = 0.2, WARRIOR_FURY = 0.13, PALADIN_HOLY = 0.22, PALADIN_PROTECTION = 0.22,
    PALADIN_RETRIBUTION = 0.22, ROGUE_ASSASSINATION = 0.5, ROGUE_COMBAT = 0.5, ROGUE_SUBTLETY = 0.5,
    HUNTER_BEASTMASTERY = 0.35, HUNTER_MARKSMANSHIP = 0.35, HUNTER_SURVIVAL = 0.35 }
local PACE = { two = 3.3, one = 2.6, ranged = 2.8 }
-- The swing, in seconds, at which those hits count attack power, whatever the weapon's own speed.
local EVEN = { two = 3.3, one = 2.4, dagger = 1.7 }

-- The least and the most of its spell damage a build does with each school. A gain counts at the
-- least, a loss at the most. Knowing one of `spells`, the ranks of a filler, turns the build to
-- `known`.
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
-- Percent of crit a target three levels up takes off a weapon's blow: 3 of any, 0.2 for each point
-- of missing weapon skill, and the first 1.8 of what gear and talents add.
local CRIT_TAKEN, CRIT_SKILL, CRIT_AURA_TAKEN = 3, 0.2, 1.8
-- The hit cap in percent, past which hit is worth nothing. With two weapons, or for a build that
-- also casts, a share of it still counts up to a second cap.
local HIT_CAPS = { rage = { 8 }, tank = { 8 }, energy = { 8 }, ranged = { 8 }, hybrid = { 8, 17, 0.45 },
    caster = { 17 }, dual = { 8, 27, 0.75 } }
-- The part of the crit weight that is its spells', which no target takes off.
local SPELL_CRIT = { SHAMAN_ENHANCEMENT = 0.4 }

local HEALTH_PER_STAMINA, MANA_PER_INTELLECT = 15, 15
-- Warrior and rogue.
local MANALESS = { [1] = true, [4] = true }

-- How far a character may stray from the sheet behind the weights. A gain counts at the first
-- figure, a loss at the second. `stats` is a tank's stats, `both` a build that mixes blows and
-- spells or fights in a form, `thin` a healer whose mana runs out; the others are weapon damage to
-- a tank, a bear and a cat.
U.STRAY = { stats = { 0.3, 3 }, both = { 0.6, 1.6 }, thin = { 0.65, 1.7 }, tank = { 0.2, 5.5 },
    bear = { 0.6, 1.8 }, cat = { 0.6, 12 } }

-- The build `key` at `level`, or nil below the level its weights start at. `knows(spell)` says
-- whether the character knows a spell.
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
--
-- `me` is a build with the character's sheet on it: `crit`, `ownCrit` (from class and Agility),
-- `perAgi` and `hit` in percent, `behind` the weapon skill it lacks, `worn` a piece by slot. A
-- piece's `column` is its place in the item budget. A sheet figure that did not read counts against
-- a piece, never for it.

local function weaponWorth(me, piece, factor, pace)
    if piece == nil or piece.dps == nil or factor == nil then return 0, 0 end
    local plain = piece.dps * factor
    local slow = 0
    if me.slow > 0 and piece.speed and pace then slow = plain * me.slow * (piece.speed / pace - 1) end
    return plain, slow
end

-- What the hands are worth in percent: the damage a second, and the part that follows the main
-- weapon's speed and kind.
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

-- The weights are percent of what their own sheet deals. This corrects for a character whose attack
-- power, spell damage and weapons are above or below that sheet's. 1 for a healer, a tank and a
-- druid, whose forms change the reading, and where a needed figure does not read.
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

-- A point of Stamina to a tank, or of mana to a healer, is worth more in a smaller pool than the
-- weights' sheet has. `thin` marks a healer whose mana may run dry: all it loses of it is healing
-- lost.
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

local function critWorth(me, agi, rating)
    local w = me.w
    if me.kind == "caster" or me.role == "heal" then
        return agi * (w.agi or 0) + rating * (w.crit or 0)
    end
    local point = (w.crit or 0) * CRIT_RATING
    local crit, own, each = me.crit, me.ownCrit, me.perAgi
    if not (crit and own and each) then
        -- An unread sheet: a gain counts nothing, a loss in full.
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
    -- A shot misses as with one weapon, whatever the hands hold.
    local caps = dual and me.kind ~= "hybrid" and me.kind ~= "ranged" and HIT_CAPS.dual or HIT_CAPS[me.kind]
    if caps == nil then return rating * each end
    if me.hit == nil then return rating < 0 and rating * each or 0 end
    return (hitCounted(caps, me.hit + rating / HIT_RATING) - hitCounted(caps, me.hit)) * HIT_RATING * each
end

-- One stat's change in percent, or nil where the weights do not cover it for this role.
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

-- The least and the most a change of `worth` percent can be within `band`.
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

-- In percent: the doubt from the kind of blow, and from its speed. `like` says the hands hold as
-- many weapons as before.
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

-- The share of its damage a weapon is sure to add. With each point of skill below the level's, more
-- white blows glance off, and for less.
local function lands(me, piece)
    local behind = piece.skill and 5 * me.level - piece.skill or 0
    return max(0.1, min(1, 1 - behind / U.DOUBT.behind))
end

local change = {}
local function wiped(t)
    for key in pairs(t) do t[key] = nil end
    return t
end

-- What wearing `piece` instead of the pieces in `gone` changes: the gain in percent, the least and
-- the most it can be, and the health and mana won or lost in percent; or nil and why. `main` and
-- `off` are the hands afterwards.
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
        -- No weight says what putting on or taking off a shield is worth to a tank or a warrior.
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
        -- A rogue's hits that need a dagger are lost without one; a cat's are not.
        if me.kind == "energy" and me.hands ~= CLAWS and before and main and before.dagger ~= main.dagger then
            return nil, "hands"
        end
        local a, b = handsWorth(me, main, off)
        local c, d = handsWorth(me, before, off0)
        local like = me.hands == CLAWS or before ~= nil and main ~= nil
            and (before.hand == "two") == (main.hand == "two")
            and ((off0 ~= nil and off0.dps ~= nil) == (off ~= nil and off.dps ~= nil))
        -- No weight says what a tank's talents make of one hand or two.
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

-- What the client's `space.member` answers (a global function where `space` is nil), or nil where
-- it is absent or raises. An answer may be a secret value, so each goes through `plain`, `number`
-- or `words` before use.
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

-- Equip location to its slot (the first of a pair), its column in the item budget and how a hand
-- holds it.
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
-- Slots whose armor comes in cloth, leather, mail and plate.
local BODY = { [1] = true, [3] = true, [5] = true, [6] = true, [7] = true, [8] = true, [9] = true, [10] = true }
local WORN = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }
-- The heaviest armor subclass a class wears, below level 40 and from it.
local ARMOR = { [1] = { 3, 4 }, [2] = { 3, 4 }, [3] = { 2, 3 }, [4] = { 2, 2 }, [7] = { 2, 3 }, [11] = { 2, 2 } }
-- Weapon subclass to its skill line. More than `SKILL_BEHIND` points below the level's most, swings
-- miss too often to judge. A fist weapon uses Unarmed and a druid's claws Feral Combat, as on the
-- game's own character sheet.
local SKILL_LINE = { [0] = 44, [1] = 172, [2] = 45, [3] = 46, [4] = 54, [5] = 160, [6] = 229, [7] = 43,
    [8] = 55, [10] = 136, [13] = 473, [15] = 173, [16] = 176, [18] = 226, [19] = 228 }
local UNARMED, FERAL_COMBAT = 162, 3014
local SKILL_BEHIND = 5
local WEAPON, ARMOR_CLASS, FIST, DAGGER = 2, 4, 13, 15

-- The item by its id alone, without stats, or nil where it is not worn. `into` is a table to reuse.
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

-- Adds quality, levels, vendor price, set and uniqueness (`limit` names a kind of which only `most`
-- may be worn). False while the client has not loaded the item.
local function recorded(item)
    -- `GetItemInfo` asks the server for an item the client does not hold, past our own limit on
    -- such requests.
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

-- The client's stats for an item string, by the weights' names and by its own tags. Nil where it
-- gives none, false where one does not read or is unknown.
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
-- The shipped table's row for a bonus list, or nil.
local function suffixRow(bonus)
    local row = suffixRows[bonus]
    if row == nil then
        suffixText = suffixText or ";" .. DATA.suffixes .. ";"
        row = suffixText:match(";" .. bonus .. " ([^;]*);") or false
        suffixRows[bonus] = row
    end
    return row or nil
end

-- A "*" at the end of a row marks a version that changes more than stats. On a weapon the mark only
-- means its damage, which its tooltip says.
local function ownEffect(item, bonus)
    local row = bonus ~= nil and not item.weapon and suffixRow(bonus)
    return row ~= nil and row ~= false and row:sub(-1) == "*"
end

-- The stats bonus list `bonus` adds by the shipped table, or nil where the table lacks the list or
-- the budget. Shares are rounded half up, as the client does.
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

-- Whether two readings of a piece agree, give or take a point of rounding.
local function agree(a, b)
    for name, amount in pairs(a) do
        if abs(amount - (b[name] or 0)) > 1 then return false end
    end
    for name, amount in pairs(b) do
        if a[name] == nil and amount > 1 then return false end
    end
    return true
end

-- The client's own call first. Where it says nothing of the version or gives the bare item, the
-- shipped table is added to the item's own stats. Nil where the two disagree.
local function versionStats(item, bonus, text, base)
    local given, tags = givenStats(text)
    if given == false or base == false then return nil, "stat" end
    if base == nil and U.speaks then base = {} end
    -- Damage is left out of the comparison: a version can hit for less than the plain weapon.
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

-- The figure in `text` where the client's string `template` has its "%s".
local function figureIn(template, text)
    local before, after = template:match("^(.-)%%%d*%$?s(.*)$")
    if before == nil then return nil end
    before, after = before:gsub("%p", "%%%0"), after:gsub("%p", "%%%0")
    return decimal(text:match("^" .. before .. "([%d.,]+)" .. after .. "$"))
end

local LINE_KINDS = { ItemSpellTriggerOnUse = 44, ItemSpellTriggerOnEquip = 45, ItemSpellTriggerOnProc = 46 }
local TRIGGERS = { "ITEM_SPELL_TRIGGER_ONUSE", "ITEM_SPELL_TRIGGER_ONEQUIP", "ITEM_SPELL_TRIGGER_ONPROC" }
-- The client writes some plain stats as sentences that open like an effect ("Equip: Improves your
-- chance to hit by 1.0%."). This names the stat by its part of the string's global name. A sentence
-- may name damage and healing where the stat call says spell power, so the three are one here.
local SENTENCES = { DEFENSE = "def", DODGE_PCT = "dodge", PARRY_PCT = "parry", BLOCK_CHANCE = "block",
    BLOCK_VALUE = "bv", HIT_PERCENT = "hit", CRIT_PERCENT = "crit", HASTE_PCT = "haste", EXPERTISE_PCT = "exp",
    ATTACK_POWER = "ap", RANGED_ATTACK_POWER = "rap", MANA_REGEN = "regen", HEALTH_REGEN = "hregen",
    HOLY_DAMAGE = "holy", FIRE_DAMAGE = "fire", NATURE_DAMAGE = "nature", FROST_DAMAGE = "frost",
    SHADOW_DAMAGE = "shadow", ARCANE_DAMAGE = "arcane", SPELL_POWER = "sp", SPELL_DAMAGE = "sp",
    SPELL_HEALING = "sp", SPELL_HEALING_INCREASE_DAMAGE = "sp", SPELL_HEALING_DECREASE_DAMAGE = "sp" }
local SPELLS = { sp = true, sd = true, heal = true }

-- Turns figures into "#", so a tooltip line and the client's format can be compared.
local function figureless(text)
    return (text:gsub("%d+[.,]%d+", "#"):gsub("%d+", "#"))
end

local function lineOf(format)
    return figureless((format:gsub("%%%d*%$?[%d.]*[dfs]", "0"):gsub("%%%%", "%%")))
end

local stated
-- The stat a tooltip line states as a sentence, or nil. The client has two sets of such strings:
-- the tooltip's own, and one by stat tag that follows its "Equip:".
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

-- Whether a line asks for a skill or a standing: "Requires Engineering (150)", and not "Requires Level 35".
local asksMore
do
    local formats = {}
    -- Whether it is one of the client's formats, whatever stands in the places.
    local function isLine(left, name)
        if formats[name] == nil then
            local text = words(rawget(_G, name))
            formats[name] = text and ("^" .. text:gsub("%%%d*%$?[ds]", "\1"):gsub("%p", "%%%0"):gsub("\1", ".-") .. "$")
                or false
        end
        return formats[name] and left:match(formats[name]) ~= nil
    end
    function asksMore(left)
        return (isLine(left, "ITEM_MIN_SKILL") or isLine(left, "ITEM_REQ_SKILL")
            or isLine(left, "ITEM_REQ_REPUTATION")) and not isLine(left, "ITEM_MIN_LEVEL")
    end
end

-- What an item string's own tooltip says beyond its stats: whether it has an effect (a line that opens on
-- the client's Use:, Equip: or Chance on hit: and is none of its sentences for a stat), the stats it has such a
-- sentence for (`states`), a weapon's damage a second and speed, and what a shield blocks. nil where the tooltip
-- does not read, or not yet. `classes` names the only classes that may wear it, `asks` is true where it wants a
-- skill or a standing.
local function tooltipOf(text)
    local data = tableOf((ask("C_TooltipInfo", "GetHyperlink", text)))
    local lines = data and tableOf(data.lines)
    if lines == nil or #lines == 0 then return nil end
    local said = { effect = false }
    local each, blocks = words(rawget(_G, "DPS_TEMPLATE")), words(rawget(_G, "SHIELD_BLOCK_TEMPLATE"))
    local classes = words(rawget(_G, "ITEM_CLASSES_ALLOWED"))
    classes = classes and classes:match("^(.-)%%")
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
        if left and classes and left:sub(1, #classes) == classes then said.classes = left:sub(#classes + 1) end
        if left and asksMore(left) then said.asks = true end
        if right and said.speed == nil then said.speed = decimal(right:match("(%d+[.,]%d+)")) end
    end
    return said
end

-- `item` with the stats of one version (`bonus` nil for the plain item), or nil and why. `base` is
-- the plain item's stats, where the caller has them.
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
-- stat call does not give, or a weapon's damage is not told or told two ways. `me` where the client does not say who
-- may wear it: then the tooltip has to.
local function looked(piece, said, me)
    said = said or tooltipOf(piece.text)
    if said == nil or me and (said.asks or said.classes and not me.called) then return nil, "unread" end
    if me and said.classes and not said.classes:find(me.called, 1, true) then return nil, "use" end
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
-- The role of a tree that is not meant for damage; breaks a tie between roles.
local CALLING = { PALADIN_HOLY = "heal", PALADIN_PROTECTION = "tank", WARRIOR_PROTECTION = "tank",
    PRIEST_DISCIPLINE = "heal", PRIEST_HOLY = "heal", SHAMAN_RESTORATION = "heal", DRUID_RESTORATION = "heal" }
local ROLE_WORDS = { damage = "DAMAGER", heal = "HEALER", tank = "TANK" }
-- The fewest talent ranks that make a role.
local ROLE_RANKS = 3

local function treeOf(key)
    return (key:gsub("_HEAL$", ""):gsub("_TANK$", ""))
end

-- What the client calls the groups of talent tree `tree`, by group id, into `names`.
local function namesIn(tree, names)
    for _, shown in ipairs(tableOf((ask("C_Traits", "GetGroupDisplayInfoByTreeID", tree))) or {}) do
        shown = tableOf(shown)
        local id = shown and number(shown.groupID)
        if id then names[id] = words(shown.displayName) end
    end
    return names
end

-- The active talents: points by tree, ranks by talent, and the trees' names in the client's
-- language. Nil where the client does not say.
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
    -- Reading each talent is needed only for a class with several roles or a talent for one kind of
    -- weapon.
    local each = DATA.roles[class] ~= nil or DATA.mastery[class] ~= nil
    for _, tree in ipairs(info and tableOf(info.treeIDs) or {}) do
        namesIn(tree, names)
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

-- The tree with the most points (the class's default where none is ahead) and the role its talents
-- make. Our Gear Check reads them the same way; keep the two alike.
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

-- A build's name in the client's own words: its tree, and its role where the tree has more than one; the class,
-- `called` where it is not the playing character's, stands for a tree with no name.
local function nameOf(key, class, names, called)
    local role = key:match("_HEAL$") and "heal" or key:match("_TANK$") and "tank" or "damage"
    local tree = treeOf(key)
    local shared = role ~= "damage" or tree == "DRUID_FERAL_CAT"
        or DATA.weights[tree .. "_HEAL"] ~= nil or DATA.weights[tree .. "_TANK"] ~= nil
    local name
    for _, row in ipairs(DATA.trees[class]) do
        if row[2] == tree then name = name or names[row[1]] end
    end
    if name and not shared then return name end
    name = name or called or words((ask(nil, "UnitClass", "player")))
    local word = words(rawget(_G, ROLE_WORDS[role]))
    if name and word then return name .. ", " .. word end
    return name or word
end

-- Whether the character has learned a form the build fights in: its weights say nothing of it without. A cat's
-- under level 20, where the form is learned, are a bear's. `sheet`: a record's, which names the forms known.
local function hasForm(key, level, sheet)
    local cat = key == "DRUID_FERAL_CAT"
    if not cat and key ~= "DRUID_FERAL_BEAR_TANK" then return true end
    if sheet then return (cat and level >= 20 and sheet.cat or not (cat and level >= 20) and sheet.bear) == 1 end
    for _, form in ipairs(cat and level >= 20 and CAT_FORMS or BEAR_FORMS) do
        if knows(form) then return true end
    end
    return false
end

local function ownRole(class, key)
    if type(key) ~= "string" or weightText(key) == nil then return false end
    for _, row in ipairs(DATA.trees[class]) do
        if row[2] == treeOf(key) then return true end
    end
    return false
end

-- What changes the character. It is read again only at the next question. The end of a fight counts
-- where the fight hid part of the sheet. At PLAYER_LEVEL_UP the client still answers the old level,
-- at PLAYER_LEVEL_CHANGED the new one.
local EVENTS = { "PLAYER_EQUIPMENT_CHANGED", "PLAYER_LEVEL_UP", "PLAYER_LEVEL_CHANGED", "TRAIT_CONFIG_UPDATED",
    "ACTIVE_COMBAT_CONFIG_CHANGED", "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_TALENT_UPDATE",
    "LEARNED_SPELL_IN_SKILL_LINE", "PLAYER_REGEN_ENABLED" }
local FIGHT_OVER = "PLAYER_REGEN_ENABLED"
-- The character by role, the reason there is none, and whether a fight hid part of its sheet.
local held, denied, hidden = {}, {}, false
-- After a login or a change the client may fill tooltips, the sheet and the spellbook late, so what
-- was read is checked once more after `SECOND_LOOK` seconds, out of a fight. `due` is when, false
-- once done, nil before the first reading.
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
    -- One `pcall` each: a client raises on an event it does not know.
    for i = 1, #EVENTS do pcall(frame.RegisterEvent, frame, EVENTS[i]) end
end

-- The piece a link worn in some slot names, or nil and why it does not read.
local function pieceWorn(link)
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

local function wornPiece(slot)
    local raw = ask(nil, "GetInventoryItemLink", "player", slot)
    local link = words(raw)
    if link ~= nil then return pieceWorn(link) end
    -- An empty slot answers nothing for its id too; anything else worn there did not read.
    if rawequal(raw, nil) and rawequal(ask(nil, "GetInventoryItemID", "player", slot), nil) then return nil end
    return nil, "unread"
end

-- The worn gear: a piece by slot, why a slot is not judged against, and the pieces worn of each set; or nil
-- while one of them is still loading. `links`: another character's, by slot.
local function gear(links)
    local worn, left, sets, loading = {}, {}, {}, false
    -- A first pass sets `U.speaks`, which tells a piece without stats from a call that answers
    -- nothing.
    for i = 1, #WORN do
        local slot = WORN[i]
        givenStats(links and links[slot] or not links
            and words((ask(nil, "GetInventoryItemLink", "player", slot))) or "")
    end
    for i = 1, #WORN do
        local slot = WORN[i]
        if links then
            if links[slot] then worn[slot], left[slot] = pieceWorn(links[slot]) end
        else
            worn[slot], left[slot] = wornPiece(slot)
        end
        loading = loading or left[slot] == "wait"
        local set = worn[slot] and worn[slot].set
        if set then sets[set] = (sets[set] or 0) + 1 end
    end
    if loading then return nil end
    for i = 1, #WORN do
        local piece = worn[WORN[i]]
        -- One piece of a set has no bonus to lose.
        if piece and piece.set and sets[piece.set] > 1 then left[WORN[i]] = left[WORN[i]] or "set" end
    end
    return worn, left, sets
end

-- The sheet's figures, the same for every role. `sta` is the health of a point of Stamina; `hit`,
-- `shot` and `spell` are chances to hit; `crit` and `aim` are melee and ranged crit, `each` what a
-- point of Agility adds. `talent` is the rank for one kind of weapon; `filler`, `bear` and `cat`
-- say that a deciding spell is known.
local FIGURES = { "health", "mana", "sta", "hit", "shot", "spell", "crit", "aim", "each", "agi", "ap", "rap", "sp",
    "talent", "filler", "bear", "cat" }
-- What a build hits and crits with, where that is not the weapon in hand.
local HITS, CRITS = { ranged = "shot", caster = "spell" }, { ranged = "aim" }

local function figure(member, ...)
    return number((ask(nil, member, ...)))
end

local function total(call)
    local a, b, c = ask(nil, call, "player")
    a, b, c = number(a), number(b), number(c)
    return a and b and c and a + b + c or nil
end

local function chance(rating, modifier)
    local a, b = figure("GetCombatRatingBonus", rating), figure(modifier)
    return a and b and a + b or nil
end

local function knowsAny(spells)
    for _, spell in ipairs(spells or {}) do
        if knows(spell) then return true end
    end
    return false
end

-- The sheet, and the same as one text ("health4423 mana3237 ..."), which is nil where a figure the
-- build needs does not read.
local function sheetFor(me, talent)
    local _, agi = ask(nil, "UnitStat", "player", 2)
    local sheet = { health = figure("UnitHealthMax", "player"), mana = figure("UnitPowerMax", "player", 0),
        sta = figure("UnitHPPerStamina", "player"), hit = chance(6, "GetHitModifier"),
        shot = chance(7, "GetRangedHitModifier"), spell = chance(8, "GetSpellHitModifier"),
        crit = figure("GetCritChance"), aim = figure("GetRangedCritChance"),
        -- The client answers a fraction, so 100 Agility's fraction is one point's percent.
        each = figure("GetCritChanceFromStat", 2, 100), agi = number(agi), ap = total("UnitAttackPower"),
        rap = total("UnitRangedAttackPower"), talent = talent }
    local missing = sheet.health == nil or sheet.mana == nil or sheet.ap == nil or sheet.rap == nil
        or sheet[HITS[me.kind] or "hit"] == nil
    if me.role ~= "heal" and me.kind ~= "caster" then
        missing = missing or sheet.each == nil or sheet[CRITS[me.kind] or "crit"] == nil
    end
    for school = 2, 7 do
        local power = figure("GetSpellBonusDamage", school)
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

-- The character's rank in a weapon skill line, or nil where the client does not say.
local function rankOf(line)
    local info = tableOf((ask("C_SkillInfo", "GetSkillLineInfoByID", line)))
    local rank = info and number(info.rank)
    return rank and (rank > 0 and rank + (number(info.modifier) or 0) or 0)
end

-- The same of `me`, its record's where it is another character: a line it did not have is not there.
local function rankFor(me, line)
    if me.skills then return me.skills[line] end
    return rankOf(line)
end

-- The skill this weapon uses: 0 where the character has none, nil where the client does not say.
local function skillWith(me, piece)
    if me.hands == CLAWS then return rankFor(me, FERAL_COMBAT) end
    local line = piece.sub == FIST and UNARMED or SKILL_LINE[piece.sub]
    if line == nil or not me.armed then return nil end
    return rankFor(me, line) or 0
end

-- Whether the client says the character cannot hold this kind of weapon.
local function unheld(me, item)
    local line = SKILL_LINE[item.sub]
    return line ~= nil and me.armed == true and (rankFor(me, line) or 0) == 0
end

local function wearable(id)
    return plain((ask("C_PlayerInfo", "CanUseItem", id)))
end

-- The skill line behind each armor type, and the class each relic is for.
local ARMOR_LINE = { [1] = 415, [2] = 414, [3] = 413, [4] = 293, [6] = 433 }
local RELIC_CLASS = { [7] = 2, [8] = 11, [9] = 7 }

-- Whether the character has what the item's kind asks for, whatever its level: what the client answers only for the
-- one playing, and for that one only at the level the item needs. nil where nothing says.
local function trainedFor(me, item)
    if item.weapon then
        if me.can then return me.can[WEAPON][item.sub] end
        local line = SKILL_LINE[item.sub]
        local rank = line and rankOf(line)
        return rank and rank > 0
    end
    if RELIC_CLASS[item.sub] then return RELIC_CLASS[item.sub] == me.class end
    local line = ARMOR_LINE[item.sub]
    if line == nil then return true end
    if me.can then return me.can[ARMOR_CLASS][item.sub] end
    -- The client names no line the character lacks. Everybody wears cloth: without that line it said nothing.
    if (rankOf(ARMOR_LINE[1]) or 0) == 0 then return nil end
    return (rankOf(line) or 0) > 0
end

-- A "no" from the client is believed only where the same call also says yes: to some weapon skill
-- (`armed`), and to something the character already wears (`honest`).
local function believe(me)
    for _, line in pairs(SKILL_LINE) do me.armed = me.armed or (rankOf(line) or 0) > 0 end
    for i = 1, #WORN do
        local worn = me.worn[WORN[i]]
        me.honest = me.honest or worn ~= nil and wearable(worn.id) == true
    end
end

-- A class as the client's tooltips name it, by its token.
local function classCalled(token)
    local names, key = tableOf(rawget(_G, "LOCALIZED_CLASS_NAMES_MALE")), words(token)
    return names and key and words(names[key]) or nil
end

local function read(key)
    local _, token, class = ask(nil, "UnitClass", "player")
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
    me.class, me.called, me.worn, me.left, me.sets = class, classCalled(token), worn, left, sets
    me.mastery = ranks and ranks[DATA.mastery[class] or 0] or 0
    me.name = nameOf(key, class, names or {})
    me.armor = (ARMOR[class] or { 1, 1 })[level >= 40 and 2 or 1]
    local sheet
    sheet, me.sheet = sheetFor(me, me.mastery)
    hidden = hidden or me.sheet == nil
    me.health, me.mana, me.perSta = sheet.health, sheet.mana, sheet.sta
    -- While logging in, the client answers a sheet it has not filled.
    if (me.health or 0) <= 1 or me.mana == nil or (me.mana <= 0 and not MANALESS[class]) then return nil, "sheet" end
    me.dual = plain((ask(nil, "CanDualWield")))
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

-- ── Another character of the player's ───────────────────────────────────────
-- As its own last login left it (BBB:GearRecordFor): what it wore, its build, what it could use and its sheet. None
-- of it moves while it is not playing, so each is read once a session.

local R = { held = {} }
R.CLASS = { WARRIOR = 1, PALADIN = 2, HUNTER = 3, ROGUE = 4, PRIEST = 5, SHAMAN = 7, MAGE = 8,
    WARLOCK = 9, DRUID = 11 }
-- The client's id of each class's talent tree. It names the groups of any of them, whoever is playing.
R.TREE = { [1] = 1117, [2] = 1100, [3] = 1091, [4] = 1111, [5] = 1114, [7] = 1082, [8] = 1112, [9] = 1116,
    [11] = 1089 }

function R.of(who)
    if type(BBB.GearRecordFor) ~= "function" then return nil end
    local ok, record = pcall(BBB.GearRecordFor, BBB, who)
    return ok and type(record) == "table" and record or nil
end

function R.sheet(text)
    local out = {}
    for name, value in (text or ""):gmatch("(%a+)(%-?[%d.]+)") do out[name] = tonumber(value) end
    return out
end

-- The character of `who`'s record for the build `key` (its own where nil), shaped as `read` answers; nil and why: its
-- words, or "record" where that character has to log in once for all that the rule goes by to be on record.
function R.read(who, key)
    local record = R.of(who)
    if record == nil then return nil, "record" end
    local class, level, sheet = R.CLASS[record.class or ""], record.level, R.sheet(record.sheet)
    if class == nil or DATA.trees[class] == nil then return nil, "class" end
    if level == nil or record.can == nil or sheet.health == nil then return nil, "record" end
    if key ~= nil and not ownRole(class, key) then return nil, "role" end
    key = key or record.build
    if key == nil then return nil, "talents" end
    local function spells() return sheet.filler == 1 end
    if not U.build(key, level, false, spells) then return nil, key:match("_TANK$") and "role" or "level" end
    if not hasForm(key, level, sheet) then return nil, "form" end
    local worn, left, sets = gear(record.worn)
    if worn == nil then return nil, "wait" end
    local me = U.build(key, level, worn[17] ~= nil and worn[17].hand == "shield", spells)
    me.who, me.class, me.worn, me.left, me.sets, me.links = who, class, worn, left, sets, record.worn
    me.mastery, me.can, me.skills = sheet.talent or 0, record.can, record.skills or {}
    me.called = classCalled(record.class)
    me.name = key == record.build and record.tree or nameOf(key, class, namesIn(R.TREE[class], {}), me.called)
    me.armor = (ARMOR[class] or { 1, 1 })[level >= 40 and 2 or 1]
    me.sheet, me.health, me.mana, me.perSta = record.sheet, sheet.health, sheet.mana, sheet.sta
    if me.mana == nil then return nil, "record" end
    me.dual = record.can.offHand == true
    me.hit = sheet[HITS[me.kind] or "hit"]
    if me.role ~= "heal" and me.kind ~= "caster" then
        me.crit, me.perAgi = sheet[CRITS[me.kind] or "crit"], sheet.each
        me.ownCrit = sheet.agi and sheet.each and DATA.baseCrit[class] + sheet.agi * sheet.each or nil
    end
    me.ap, me.rap, me.sp = sheet.ap, sheet.rap, sheet.sp
    me.scale = U.scale(me, class)
    U.pooled(me, class)
    me.armed, me.honest = next(me.skills) ~= nil, true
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

function R.me(who, key)
    local at = who .. "\1" .. (key or "")
    if R.held[at] == nil then
        local me, why = R.read(who, key)
        if me == nil then return nil, why end
        R.held[at] = me
    end
    return R.held[at]
end

-- Whether `who` names a character that is not the one playing.
function R.away(who)
    if who == nil then return false end
    return type(BBB.KnownCharacterKey) ~= "function" or who ~= BBB:KnownCharacterKey()
end

-- Reasons that only an event can change. Any other holds for its frame, and "wait" for `LOADING`
-- seconds.
local LASTING = { class = true, talents = true, level = true, role = true, form = true }
local LOADING = 0.25

local function now()
    return number((ask(nil, "GetTime"))) or 0
end

-- Whether a worn piece now shows an effect, or now reads, where it did not before. `pause` runs
-- between two pieces.
local function wornAnew(me, pause)
    for i = 1, #WORN do
        local slot = WORN[i]
        local piece, why = me.worn[slot], me.left[slot]
        if pause then pause() end
        if why == "unread" then
            local _, still
            if me.links then _, still = pieceWorn(me.links[slot]) else _, still = wornPiece(slot) end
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
        -- Answers so far may have missed an effect's line too.
        me.answers, me.kept, me.with = {}, 0, nil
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
-- client has not filled it yet). `who`: another of the player's characters, BBB:OwnCharacters' key of it, "record"
-- where it has to log in once first.
function U.me(key, who)
    if R.away(who) then return R.me(who, key) end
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

-- Whether the skill for `piece` leaves no doubt: near the level's most, or no lower than for `was`,
-- the weapon it replaces, whose lag is already in the crit.
local function trained(me, piece, was)
    if not piece.weapon or me.hands == nil or me.hands == CLAWS then return true end
    if (me.kind == "ranged") ~= (piece.hand == "ranged") then return true end
    local have = piece.skill
    if have == nil then return false end
    if have >= 5 * me.level - SKILL_BEHIND then return true end
    local his = was and was.weapon and skillWith(me, was) or 0
    return his > 0 and have >= his
end

-- Whether this character wears this kind of item, told without the client's record of it; or nil
-- and "use" or "lighter" (a lighter armor type than it has on).
local function fits(me, item)
    if BODY[item.slot] then
        local worn = me.worn[item.slot]
        if item.sub > me.armor then return nil, "use" end
        if item.sub < (worn and worn.sub or me.armor) then return nil, "lighter" end
    elseif item.weapon and unheld(me, item) or item.hand == "off" and me.dual == false then
        return nil, "use"
    end
    return true
end

-- `me` where the client's own word on who may wear the item is not to be had: it speaks for the character playing, and
-- says no to a piece for a later level whatever it is.
local function unasked(me, item)
    return (me.can ~= nil or item.least > me.level) and me or nil
end

-- Whether this character can wear the item now, or within `ahead` levels, nil where nothing says.
local function usable(me, item, ahead)
    if item.least > me.level + (ahead or 0) then return false end
    if unasked(me, item) then return trainedFor(me, item) end
    local can = wearable(item.id)
    if can == false and not me.honest then return nil end
    return can
end

-- ── One piece ───────────────────────────────────────────────────────────────

-- The ways to wear a piece, each `{ slot, emptied... }`.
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

-- Whether the client would refuse the piece because of what stays on: a second unique one, or one
-- too many of a limited kind. Where the client does not say, a second one counts as refused.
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

-- One way weighed: what `U.change` answers, or nil and why.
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
        -- Without a weapon in the hand that fights, only a piece for that hand can be judged.
        local fights = me.kind == "ranged" and 18 or 16
        if slot ~= fights and not (worn[fights] and worn[fights].weapon) then return nil, "hands" end
        -- Every weapon figure includes the other hand.
        if fights == 16 and (slot == 16 or slot == 17) and (me.left[16] or me.left[17]) then
            return nil, "worn"
        end
    end
    if barred(me, piece) then return nil, "twin" end
    return U.change(me, piece, gone, main, off)
end

-- The best way to wear `piece`: gain, least, most, health, mana and slot; or nil and why. `places`
-- saves asking `placesOf` again.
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

-- `me` with the pieces `bought` on as well, each `{ link (an item string), slot }` in the order they were bought: where
-- it does the most good beside those before it, or in `slot` where nothing says. One that does no good any more is
-- left off. `ours` names the slots they hold. Nothing is judged against one that does not read, or not yet. Kept until
-- the character moves.
local function wearing(me, bought)
    local at, whole = "", true
    for i = 1, #bought do at = at .. " " .. bought[i].link .. "@" .. bought[i].slot end
    me.with = me.with or {}
    if me.with[at] then return me.with[at] end
    local on = setmetatable({ answers = {}, kept = 0, ours = {}, worn = {}, left = {}, sets = {} }, { __index = me })
    for _, field in ipairs({ "worn", "left", "sets" }) do
        for key, value in pairs(me[field]) do on[field][key] = value end
    end
    for i = 1, #bought do
        local piece, why = pieceWorn(bought[i].link)
        local slot = bought[i].slot
        if why ~= nil or piece == nil then
            on.left[slot], whole = why ~= "wait" and why or "unread", whole and why ~= "wait"
        else
            piece.skill = piece.weapon and skillWith(me, piece) or nil
            local gain, _, _, _, _, best = U.best(on, piece)
            slot = gain and best or slot
            if gain == nil or gain > 0 then
                for _, place in ipairs(placesOf(on, piece)) do
                    for k = 2, place[1] == slot and #place or 0 do
                        local off = on.worn[place[k]]
                        if off and off.set then on.sets[off.set] = (on.sets[off.set] or 1) - 1 end
                        on.worn[place[k]], on.ours[place[k]] = nil, nil
                    end
                end
                on.worn[slot], on.ours[slot] = piece, true
                if piece.set then on.sets[piece.set] = (on.sets[piece.set] or 0) + 1 end
            end
        end
    end
    if whole then me.with[at] = on end
    return on
end

function U.offered(gain, least, health, mana)
    return gain >= U.LEAST_GAIN and least >= 0 and health >= -U.MOST_LOST and mana >= -U.MOST_LOST
end

-- Too near to call: a gain that may be a loss, or a loss that may be a gain.
function U.close(gain, least, most)
    return (gain > 0 and least < 0) or (gain < 0 and most > 0)
end

-- Plainly no upgrade: its most is under `share` of the least gain that counts.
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
--- talents' own where nil. `who` asks it of another of the player's characters (BBB:OwnCharacters' key).
function BBB:UpgradeProfile(role, who)
    local me, why = U.me(role, who)
    if me == nil then return nil, why end
    return (profileOf(me))
end

--- The roles the weights hold for this character's class at its level, in the order of its trees, a tree's
--- damage last: `{ { key, role, name, own } }`, `own` true for the one its talents speak for. `who` as
--- BBB:UpgradeProfile takes it.
function BBB:UpgradeRoles(who)
    local out = {}
    local record = R.away(who) and R.of(who) or nil
    if record == nil and R.away(who) then return out end
    local class, level, own, names, sheet, called
    if record then
        class, level, own, sheet = R.CLASS[record.class or ""], record.level, record.build, R.sheet(record.sheet)
        names, called = namesIn(R.TREE[class], {}), classCalled(record.class)
    else
        class = number((select(3, ask(nil, "UnitClass", "player"))))
        level = number((ask(nil, "UnitLevel", "player")))
    end
    local trees = class and DATA.trees[class]
    if trees == nil or level == nil then return out end
    if record == nil then
        local points, ranks
        points, ranks, names = talentsOf(class)
        own = points and U.buildOf(class, points, ranks, knows)
    end
    for _, row in ipairs(trees) do
        for _, ending in ipairs({ "_HEAL", "_TANK", "" }) do
            local key = row[2] .. ending
            local text = weightText(key)
            if text and key ~= "DRUID_FERAL_BEAR" and between(text, level, false) and hasForm(key, level, sheet) then
                local name = record and key == own and record.tree or nameOf(key, class, names or {}, called)
                out[#out + 1] = { key = key, name = name, own = key == own,
                    role = ending == "_HEAL" and "heal" or ending == "_TANK" and "tank" or "damage" }
            end
        end
    end
    return out
end

-- The stats won and lost, in the client's own tags, the largest first.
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

-- Whether at least one way to wear the item can be judged, or nil and why not. Costs less than
-- reading its stats.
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

local function gainOf(me, id, suffix, text, ahead)
    local item = itemOf(id)
    if item == nil then return nil, "slot" end
    local good, why = fits(me, item)
    if not good then return nil, why end
    if not recorded(item) then
        ask("C_Item", "RequestLoadItemDataByID", id)
        return nil, "wait"
    end
    if usable(me, item, ahead) ~= true then return nil, "use" end
    if item.set and (me.sets[item.set] or 0) > 0 then return nil, "set" end
    item.skill = item.weapon and skillWith(me, item) or nil
    local places = placesOf(me, item)
    good, why = weighable(me, item, places)
    -- Checked before the stats are read, because a skill rises without an event and this answer is
    -- never kept.
    if not good and why == "skill" then return nil, why end
    local bonus = suffix ~= 0 and BBB:ItemSuffixBonus(id, suffix) or nil
    local piece
    piece, why = pieceOf(item, bonus, text, bonus and (givenStats("item:" .. id)))
    if piece == nil then return nil, why end
    good, why = looked(piece, nil, unasked(me, item))
    if not good then return nil, why end
    local gain, least, most, health, mana, slot = U.best(me, piece, places)
    if gain == nil then return nil, least end
    if U.close(gain, least, most) then return nil, "close" end
    local won, lost = changesOf(piece, me, slot)
    local worn = me.worn[slot] or slot == 17 and me.worn[16] and me.worn[16].hand == "two" and me.worn[16]
    local over = nil
    for _, place in ipairs(me.ours and places or {}) do
        for i = 2, place[1] == slot and #place or 0 do over = over or me.ours[place[i]] end
    end
    return gain, { upgrade = U.offered(gain, least, health, mana), slot = slot, worn = worn and worn.link or nil,
        won = won, lost = lost, health = health, mana = mana, over = over }
end

-- Reasons that can pass without an event for the character, so they are never kept: an item loads,
-- a skill rises.
local PASSING = { wait = true, unread = true, use = true, skill = true }
local KEPT = 400

--- How much better `link` is than the piece it would replace, in percent (below zero where worse),
--- and `{ upgrade, slot, worn, won, lost, health, mana, over }`; or nil and a reason. `upgrade` is
--- the list's own verdict, `worn` the replaced link (nil for an empty slot), `won` and `lost` hold
--- `{ tag, text, amount }`, `health` and `mana` are percent of the most. An enchant counts for
--- neither piece. `who` as BBB:UpgradeProfile takes it; `ahead` also weighs a piece wearable within
--- so many levels; `bought`, `{ { link, slot } }`, counts as worn, and `over` says that the piece
--- would replace one of those. Answers are kept and shared: never write to them.
function BBB:UpgradeGain(link, role, who, ahead, bought)
    local me, why = U.me(role, who)
    if me == nil then return nil, why end
    if bought ~= nil and bought[1] ~= nil then me = wearing(me, bought) end
    local id, suffix = BBB:ItemVersionOfLink(words(link))
    if id == nil or suffix == nil then return nil, "unread" end
    local text = BBB:ItemVersionString(id, suffix)
    local at = ahead and ahead .. text or text
    local kept = me.answers[at]
    if kept == nil then
        local gain, detail = gainOf(me, id, suffix, text, ahead)
        if gain == nil and PASSING[detail] then return nil, detail end
        if me.kept >= KEPT then me.answers, me.kept = {}, 0 end
        kept = { gain, detail }
        me.answers[at], me.kept = kept, me.kept + 1
    end
    return kept[1], kept[2]
end

-- ── The pieces for sale ─────────────────────────────────────────────────────
--
-- One job at a time, one turn a frame, about cheapest first, so early rows mostly stand. An item
-- the client has not loaded is asked for and judged when it comes.

local TURN_MS, TURN_WORK = 3, 400
-- Item requests in one turn, requests open at once, and seconds without an answer before the rest
-- is given up.
local ASKS, ASKS_OUT, PATIENCE = 40, 200, 10

local function clock()
    return number((ask(nil, "debugprofilestop")))
end

-- One unit of work. The turn ends when its time is spent, or by count where the client has no clock
-- or another addon reset it.
local function step(job)
    job.work = job.work + 1
    local at = clock()
    if at == nil or job.began == nil or at < job.began then
        if job.work >= TURN_WORK then coroutine.yield() end
    elseif at - job.began >= TURN_MS then
        coroutine.yield()
    end
end

-- The min buyout of the item, or of the version `bonus`, that stands at the house, when it was read and whether the
-- player's own scan read it, by the quote's own half alone (another player's scan is no offer); nil where none does
-- or no price of that very version is held.
local function forSale(job, id, bonus)
    local quote = BBB:ItemPriceQuote(id, job.quote, bonus)
    local copper = type(quote) == "table" and quote.ownBuyout or nil
    if type(copper) ~= "number" or copper <= 0 then return nil end
    if bonus and quote.variantExact ~= true then return nil end
    if quote.notListed == true and quote.ownFromScan ~= true then return nil end
    return copper, quote.ownAsOf, quote.ownFromScan == true, quote.ownSource
end

local PAIR = { [12] = 11, [14] = 13 }

-- Whether row `a` leaves nothing for `b`: the same slot, as much gain, for no more gold either way, and no
-- later a level.
local function beats(a, b)
    if (PAIR[a.slot] or a.slot) ~= (PAIR[b.slot] or b.slot) then return false end
    if (a.least or 0) > (b.least or 0) then return false end
    if a.gain < b.gain or a.buyout > b.buyout or a.net > b.net then return false end
    if a.gain ~= b.gain or a.buyout ~= b.buyout or a.net ~= b.net then return true end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return (a.variant or 0) <= (b.variant or 0)
end

local function cheaper(a, b)
    if (a.least == nil) ~= (b.least == nil) then return a.least == nil end
    if a.buyout ~= b.buyout then return a.buyout < b.buyout end
    if a.net ~= b.net then return a.net < b.net end
    if a.gain ~= b.gain then return a.gain > b.gain end
    if a.itemId ~= b.itemId then return a.itemId < b.itemId end
    return (a.variant or 0) < (b.variant or 0)
end

-- Beaten rows are kept in `under`, because they stand again if the row that beat them goes.
local function put(job, row)
    local rows, under = job.list.rows, job.list.under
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

-- Kept for the session, because one list looks at thousands of tooltips.
local looks = {}
local BARE, EFFECT = { effect = false }, { effect = true }

local function lookAt(id)
    local said = looks[id]
    if said == nil then
        said = tooltipOf("item:" .. id)
        if said == nil then return nil end
        if said.effect then
            said = EFFECT
        elseif not (said.dps or said.block or said.states or said.classes or said.asks) then
            said = BARE
        end
        looks[id] = said
    end
    return said
end

-- Reasons that rule a piece out for this character, so it counts as judged.
local SETTLED = { twin = true, shield = true }

-- Judges one version (`suffix` 0 for the plain item). False where it could not, "owed" as the
-- second answer where it may be an upgrade but has no price of its own.
local function judgeVersion(job, item, said, base, suffix)
    local me = job.me
    local bonus = suffix ~= 0 and BBB:ItemSuffixBonus(item.id, suffix) or nil
    local added = bonus and base and not ownEffect(item, bonus) and suffixStats(item, bonus)
    if added then
        -- The shipped table costs nothing to ask: a version it finds no upgrade in needs no price.
        local draft = job.draft
        draft.stats, draft.dps, draft.speed, draft.block = together(base, added), said.dps, said.speed, said.block
        local gain, _, most = U.best(me, draft, job.places)
        if gain ~= nil and U.short(most, 0.8) then return true end
    end
    local copper, at, fromScan, source = forSale(job, item.id, bonus)
    if copper == nil then return true, bonus and "owed" or nil end
    job.priced = true
    local text = BBB:ItemVersionString(item.id, suffix)
    local piece = pieceOf(item, bonus, text, base)
    -- Only a version's own tooltip says its damage.
    if piece == nil then return false end
    local good, why = looked(piece, not (bonus and item.weapon) and said or nil, unasked(me, item))
    if not good then return why == "use" end
    local gain, least, most, health, mana, slot = U.best(me, piece, job.places)
    if gain == nil then return SETTLED[least] == true end
    if U.offered(gain, least, health, mana) then
        put(job, { itemId = item.id, variant = bonus, link = text, slot = slot, gain = gain, buyout = copper,
            net = max(0, copper - (BBB:VendorSellValue(item.id, text) or item.sells)), at = at,
            ownSource = source, ownAsOf = at, ownFromScan = fromScan,
            least = item.least > me.level and item.least or nil })
        return true
    end
    return U.short(most) or (gain >= U.LEAST_GAIN and least >= 0)
end

-- True where every version for sale was judged.
local function judgeVersions(job, item, said, base, n)
    local all, owed = true, false
    job.priced = false
    for i = 1, n do
        step(job)
        local good, why = judgeVersion(job, item, said, base, job.suffixes[i])
        all, owed = good and all, owed or why == "owed"
    end
    -- If no version has a price of its own, the house was not read by version, and the listing may
    -- be any of them.
    for i = 1, owed and not job.priced and n or 0 do
        job.priced = job.priced or forSale(job, item.id, BBB:ItemSuffixBonus(item.id, job.suffixes[i])) ~= nil
    end
    if owed and not job.priced then all = false end
    if type(BBB.ReleaseVersionPrices) == "function" then BBB:ReleaseVersionPrices(item.id) end
    return all
end

-- True where everything for sale of this item was judged.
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
    local can = usable(job.me, item, job.ahead)
    if can == false then return end
    local count = can and judged(job, item) and "judged" or "unjudged"
    if count == "unjudged" then job.unjudged[item.id] = true end
    job.list[count] = job.list[count] + 1
end

-- A second look at the rows: an effect whose spell had not loaded shows now. That row goes, its
-- item counts as not judged, and the rows it had beaten return.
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
            -- An effect of the plain item holds for every version; one of a version for that
            -- version alone.
            if effect and row.variant ~= nil then said = tooltipOf("item:" .. id) end
            if effect and said ~= nil and said.effect then looks[id] = EFFECT end
        end
        if effect then
            table.remove(list.rows, at)
            if not job.unjudged[id] then
                job.unjudged[id] = true
                list.judged, list.unjudged = list.judged - 1, list.unjudged + 1
            end
            local under = list.under
            list.under, job.moved = {}, true
            for i = 1, #under do put(job, under[i]) end
            at = 1
        else
            at = at + 1
        end
    end
end

-- Nothing under the step of price `at` is still to be judged. The first row is told once more as it is passed, since
-- from then on no cheaper one comes.
local function opened(job, at)
    local list = job.list
    list.open = math.exp(at / 3)
    if not job.first and list.rows[1] ~= nil and list.rows[1].buyout <= list.open then job.first, job.moved = true, true end
end

-- The items not loaded yet, asked for and judged as they come; `steps` holds each one's step of price, the cheapest
-- first.
local function waitFor(job, waiting, steps)
    local item, asked, out, last = job.item, {}, 0, now()
    while #waiting > 0 do
        opened(job, steps[waiting[1]])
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
    -- Right after login the worn gear may still be loading.
    local since = now()
    while job.me == nil do
        local me, why = U.me(job.role, job.who)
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
    -- Sorted into price steps, each about two fifths above the last.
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
    local waiting, late = {}, {}
    for at = 0, highest do
        opened(job, waiting[1] and late[waiting[1]] or at)
        for _, id in ipairs(steps[at] or {}) do
            step(job)
            itemOf(id, item)
            if recorded(item) then judge(job, item) else waiting[#waiting + 1], late[id] = id, at end
        end
    end
    waitFor(job, waiting, late)
    looksAgain(job)
    -- A worn piece may show its effect only now, and every row was weighed against it, so the
    -- character is read again and the caller asks anew.
    if me.who then
        if wornAnew(me, function() step(job) end) then R.held = {} end
    elseif due ~= false and wornAnew(me, function() step(job) end) then
        U.forget()
    end
end

-- Whether what the job reckons with is still the character.
local function stands(job)
    if job.me == nil then return true end
    if job.me.who then return R.held[job.me.who .. "\1" .. (job.role or "")] == job.me end
    return held[job.role or "own"] == job.me
end

local function finish(job, state)
    if U.job == job then U.job = nil end
    job.list.state, job.list.open = state, nil
    if type(job.changed) == "function" then pcall(job.changed, job.list) end
end

local turn
local function arm(job, delay)
    if not BBB.ClientAfter(delay, function() turn(job) end) then finish(job, "stopped") end
end

function turn(job)
    if U.job ~= job then return end
    -- The character changed under the job, so the caller must ask again.
    if not stands(job) then return finish(job, "stopped") end
    if BBB.ClientInCombat() then return arm(job, 1) end
    job.began, job.work, job.moved = clock(), 0, false
    local ok, fault = coroutine.resume(job.co)
    if not ok then
        BBB.ClientFault(fault)
        job.list.why = "fault"
        return finish(job, "done")
    end
    if coroutine.status(job.co) == "dead" then
        return finish(job, stands(job) and "done" or "stopped")
    end
    if job.moved and type(job.changed) == "function" then pcall(job.changed, job.list) end
    arm(job, 0)
end

--- The upgrades for sale here, in a list that fills a few milliseconds a frame. `rows` are cheapest
--- first; `net` is the price less what a vendor pays, `at` when it was read. `state` is "reading",
--- "done" or "stopped" (the character changed, or a later list took over); while it reads, nothing
--- under the price `open` is still to be judged. An empty list means nothing is better only with
--- `unjudged` 0 and `left` empty. `options.changed(list)` runs after rows moved and at the end,
--- never for a replaced list. `options.who` names another character (BBB:UpgradeProfile);
--- `options.ahead` adds pieces for so many levels more, and `least` is then the level a row needs.
function BBB:UpgradeList(options)
    options = type(options) == "table" and options or {}
    local list = { rows = {}, under = {}, state = "done", judged = 0, unjudged = 0, lighter = 0, left = {} }
    if U.job then
        U.job.list.state = "stopped"
        U.job = nil
    end
    local who = R.away(options.who) and options.who or nil
    local profile, why = BBB:UpgradeProfile(options.role, who)
    if profile == nil and why ~= "wait" then
        list.why = why
        return list
    end
    -- The prices held are those of the player's own house.
    if type(BBB.AHPostAwayHouse) == "function" and BBB:AHPostAwayHouse() then
        list.why = "house"
        return list
    end
    list.state, list.profile, list.left = "reading", profile, profile and profile.left or list.left
    local job = { list = list, role = options.role, who = who, ahead = options.ahead, changed = options.changed,
        quote = {}, suffixes = {}, draft = {}, item = {}, unjudged = {} }
    job.me = profile and U.me(job.role, who) or nil
    job.co = coroutine.create(function() collect(job) end)
    U.job = job
    arm(job, 0)
    return list
end

-- The slots a purchase may settle together: a pair, and the hands.
local TOGETHER = { [12] = 11, [14] = 13, [17] = 16 }

--- The rows of `list`, an answer of BBB:UpgradeList, once some are out of reach or bought, in no order.
--- `options.out(row)` says of one that it is not to be had any more: it goes, and what it alone had beaten stands
--- again, looked at once more. `options.price(row)` answers what a row turned out to cost, `buyout, net`, for that
--- comparison, nil where it costs what it says. Beside `options.bought` (BBB:UpgradeGain's) the rest of their slots is
--- weighed anew: such a row is a copy with its gain, its slot and `over`, and one that is no upgrade any more goes.
--- `role`, `who` and `ahead` as BBB:UpgradeList was asked.
function BBB:UpgradeRows(list, options)
    local bought, touched, rows, some = options.bought or {}, {}, {}, {}
    local function place(slot) return TOGETHER[slot] or slot end
    -- A row as the comparison reads it.
    local function told(row)
        local buyout, net = nil, nil
        if options.price then buyout, net = options.price(row) end
        return buyout and setmetatable({ buyout = buyout, net = net }, { __index = row }) or row
    end
    for _, row in ipairs(list.rows) do
        if options.out(row) or told(row) ~= row then touched[place(row.slot)] = "gone" end
    end
    for _, piece in ipairs(bought) do touched[place(piece.slot)] = "bought" end
    for _, from in ipairs({ list.rows, list.under }) do
        for _, row in ipairs(from) do
            if touched[place(row.slot)] == nil then
                if from == list.rows then rows[#rows + 1] = row end
            elseif not options.out(row) then
                some[#some + 1] = { row = row, as = told(row), beaten = from == list.under }
            end
        end
    end
    -- A dearer piece never beats a cheaper one.
    table.sort(some, function(a, b) return cheaper(a.as, b.as) end)
    local kept = {}
    for _, one in ipairs(some) do
        local row, as = one.row, one.as
        if one.beaten or touched[place(row.slot)] == "bought" then
            local gain, detail = self:UpgradeGain(row.link, options.role, options.who, options.ahead, bought)
            if gain ~= nil and detail.upgrade then
                local left = {}
                for key, value in pairs(row) do left[key] = value end
                left.gain, left.slot, left.over = gain, detail.slot, detail.over
                row, as = left, as == row and left or setmetatable({ buyout = as.buyout, net = as.net }, { __index = left })
            else
                row = nil
            end
        end
        for _, other in ipairs(row and kept or {}) do
            if beats(other, as) then
                row = nil
                break
            end
        end
        if row ~= nil then kept[#kept + 1], rows[#rows + 1] = as, row end
    end
    return rows
end
