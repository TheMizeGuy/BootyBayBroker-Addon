-- Professions.lua — what THIS character knows how to make, for the `professions` upload
-- lane: the one fact only the client can answer, observed, filed in the per-character
-- SavedVariables file and drained by the helper under the lane's own consent. It computes
-- and prices nothing. In every TOC; gated by consent at runtime.
--
-- Three client APIs do the job (MODERN C_TradeSkillUI by recipe id; LEGACY
-- GetNumTradeSkills/GetTradeSkillInfo over the open, filter-sensitive window; CRAFT
-- GetNumCrafts/GetCraftInfo for the oldest clients' enchanting), chosen from the symbols
-- the client publishes, never from the flavor. This file never reads an unvouched
-- enumeration (an empty answer before the panel opened would report a character who
-- knows everything as knowing nothing), never stores an unlearnt id, and never invents a
-- cooldown (0 means "ready now"). A line's recipe keys (`s:<spellId>` or
-- `i:<resultItemId>`, read verbatim by the site) ride ONE comma-joined string.
--
-- CAPTURE IS CONSENTED, unlike the ledger's: in game only the Recipes tab reads it, for a
-- cooldown no window showed this session (`BBB:ProfessionCooldowns`). The crafting menu's own
-- index is a different, local store (CraftQueue.lua `craftKnown`), fed from the same panel
-- listener whatever this lane's consent says; so are its cooldown reads, which go through
-- `BBB:ProfessionCooldownSeconds` and keep nothing here.

local _, BBB = ...

-- ── Bounds, read at CALL time ───────────────────────────────────────────────
--
-- Every cap lives on BBB in Constants.lua and is read at use: AppData.lua loads after this
-- file, and an unreadable override falls back to the shipped value.
local SHIPPED_MAX_RECIPES = 2500
local SHIPPED_MAX_LINES = 24
-- The per-line byte bound is the per-CHARACTER id cap in bytes: one line holds a whole
-- profession outside Retail's expansion children, and `budget.remaining` in addRecipe
-- bounds the character's total.
local SHIPPED_MAX_RECIPE_CHARS = SHIPPED_MAX_RECIPES * 8

-- Cooldown rows per line, the wire's own cap.
local SHIPPED_MAX_COOLDOWNS = 8

-- The sweep's pacing, in Constants.lua for the reason the caps are.
local SHIPPED_ROWS_PER_TICK = 10
local SHIPPED_WORK_BUDGET_MS = 2
local SHIPPED_MAX_SWEEP_RESTARTS = 3
local SHIPPED_MAX_IDS_PER_LINE = 4000

-- The character name's text bound, in BYTES. Character identity is 64 UTF-16 units
-- on the wire; four bytes per unit admits every UTF-8 spelling.
local MAX_CHARACTER_BYTES = 256

-- A skill line's name, in the wire's ruler: 48 UTF-16 units (ProfessionLineSchema.name;
-- the helper drops a longer one), counted in units because a ruRU name is two bytes a
-- letter.
local MAX_LINE_NAME_UNITS = 48

-- A recipe key's own ceiling: `s:` or `i:` plus a ten-digit id.
local MAX_RECIPE_KEY_BYTES = 12

local function boundedNumber(value, shipped)
    local n = BBB.StoredBound and BBB.StoredBound(value, shipped) or tonumber(value)
    if type(n) ~= "number" or n ~= n or n < 1 or n == math.huge then return shipped end
    return math.floor(n)
end

-- A bound on what is stored: an override may lower it, never raise it past what the saved-file
-- budget bills.
local function storedBound(value, shipped)
    return math.min(boundedNumber(value, shipped), shipped)
end

local function maxRecipes()
    return storedBound(BBB.PROFESSIONS_MAX_RECIPES_PER_CHARACTER, SHIPPED_MAX_RECIPES)
end

local function maxLines()
    return storedBound(BBB.PROFESSIONS_MAX_SKILL_LINES, SHIPPED_MAX_LINES)
end

local function maxRecipeChars()
    return storedBound(BBB.PROFESSIONS_MAX_RECIPE_CHARS, SHIPPED_MAX_RECIPE_CHARS)
end

local function maxCooldowns()
    return storedBound(BBB.PROFESSIONS_MAX_COOLDOWNS_PER_LINE, SHIPPED_MAX_COOLDOWNS)
end

-- The two annotation strings' bounds, derived from the recipe bound in Constants.lua.
local function maxSlotChars()
    return storedBound(BBB.PROFESSIONS_MAX_SLOT_CHARS, SHIPPED_MAX_RECIPE_CHARS)
end

local function maxQtyChars()
    return storedBound(BBB.PROFESSIONS_MAX_QTY_CHARS, SHIPPED_MAX_RECIPE_CHARS * 2)
end

-- Zero is a legal answer for the three pacing bounds, so they skip boundedNumber's floor.
local function boundedPace(value, shipped)
    local n = BBB.StoredBound and BBB.StoredBound(value, shipped) or tonumber(value)
    if type(n) ~= "number" or n ~= n or n < 0 or n == math.huge then return shipped end
    return math.floor(n)
end

local function rowsPerTick()
    return boundedNumber(BBB.PROFESSIONS_ROWS_PER_TICK, SHIPPED_ROWS_PER_TICK)
end

local function workBudgetMs()
    return boundedPace(BBB.PROFESSIONS_WORK_BUDGET_MS, SHIPPED_WORK_BUDGET_MS)
end

local function maxSweepRestarts()
    return boundedPace(BBB.PROFESSIONS_MAX_SWEEP_RESTARTS, SHIPPED_MAX_SWEEP_RESTARTS)
end

-- The WALK bound, distinct from the stored-row cap: the modern enumeration carries
-- unlearnt ids and ignores every filter, so a large id space costs turns, not rows.
local function maxWalkRows()
    return boundedNumber(BBB.PROFESSIONS_MAX_IDS_SCANNED_PER_LINE, SHIPPED_MAX_IDS_PER_LINE)
end

local function laneEnabled()
    return BBB.PROFESSIONS_UPLOAD_ENABLED ~= false
end

-- ── Consent ─────────────────────────────────────────────────────────────────

-- Is the `professions` lane granted? The lane's OWN key only (ADR 0022 D5): a payload
-- that does not name it reads as OFF. The generation is required too, or a capture could
-- never ship and could never be revoked. Anything this cannot answer is no grant.
function BBB:ProfessionsSyncAllowed()
    if not laneEnabled() then return false end
    local policy = self.appInfo
    if type(policy) ~= "table" then return false end
    if policy.professionsSyncEnabled ~= true then return false end
    if type(self.CollectionGeneration) ~= "function" then return false end
    local ok, generation = pcall(self.CollectionGeneration, self)
    return ok and generation ~= nil
end

-- A closed lane says nothing in game: that disclosure belongs to sign-up and consent.

-- ── Reading the client without trusting it ──────────────────────────────────

local function callable(value)
    return type(value) == "function" and value or nil
end

local function namespaceMember(namespace, member)
    local ns = rawget(_G, namespace)
    if type(ns) ~= "table" then return nil end
    local ok, value = pcall(function() return ns[member] end)
    if not ok then return nil end
    return callable(value)
end

--- A client call's first return, or nil where the call is absent or raised.
local function ask(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return nil end
    return value
end

local function boundedText(value, limit)
    if type(value) ~= "string" then return nil end
    local safe = BBB.SafeEcho and BBB.SafeEcho(value, limit) or value
    if safe == nil or safe == "" then return nil end
    return safe
end

-- How many UTF-16 units a UTF-8 string is (two for a four-byte sequence), as the helper
-- and the server count.
local function utf16Units(text)
    local units = 0
    for i = 1, #text do
        local byte = text:byte(i)
        if byte < 0x80 or byte >= 0xC0 then
            units = units + (byte >= 0xF0 and 2 or 1)
        end
    end
    return units
end

-- A skill line's name as the wire carries it, WHOLE or not at all: nil and `true` where
-- the client answered one the wire cannot carry, which is not "no line named" (a shortened
-- name would be a different profession).
local function lineName(value)
    if type(value) ~= "string" or value == "" then return nil end
    if utf16Units(value) > MAX_LINE_NAME_UNITS or value:find("[%z|]") then
        return nil, true
    end
    return value
end

-- The wire's (flavour, region) pair through Ledger.lua's BBB:UploadFlavorAndRegion,
-- guarded: an absent resolver costs the record rather than raising inside a capture.
local function wireFlavorAndRegion(self)
    local resolve = self.UploadFlavorAndRegion
    if type(resolve) ~= "function" then return nil end
    local ok, flavor, region = pcall(resolve, self)
    if not ok then return nil end
    return flavor, region
end

local function positiveInteger(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n == math.huge or n <= 0 or n ~= math.floor(n) then
        return nil
    end
    return n
end

-- ── Recipe keys ─────────────────────────────────────────────────────────────
--
-- `s:<spellId>`, else `i:<resultItemId>`: the site's ladder. CraftSchematics.lua reads
-- the links and assigns the tier; this is the door that admits a key into an uploadable
-- string only when it is one of the two travelling tiers AND matches the wire grammar.
-- The third tier, a localized display name (`n:...`), must never reach the wire.
local KEY_GRAMMAR = "^[si]:[1-9]%d*$"

local function travellingKey(row)
    if type(row) ~= "table" then return nil end
    if row.keyTier ~= "s" and row.keyTier ~= "i" then return nil end
    local key = row.key
    if type(key) ~= "string" or #key > MAX_RECIPE_KEY_BYTES then return nil end
    if not key:match(KEY_GRAMMAR) then return nil end
    return key
end

-- The same door for a key read back off disk: the carry-forward below hands stored tokens
-- back into an uploadable line, and a token outside the grammar would make the route
-- refuse the whole line.
local function storedKey(key)
    if type(key) ~= "string" or #key > MAX_RECIPE_KEY_BYTES then return nil end
    if not key:match(KEY_GRAMMAR) then return nil end
    return key
end

-- The stored strings, read back: `recipes` is keys, `qty` is `<key>:<n>` pairs, `slots`
-- the keys whose reagent slots are not each one pinned item. One comma-split form.
local function splitKeys(text)
    local out = {}
    if type(text) ~= "string" then return out end
    for token in text:gmatch("[^,]+") do out[#out + 1] = token end
    return out
end

local function splitQty(text)
    local out = {}
    for _, token in ipairs(splitKeys(text)) do
        local key, count = token:match("^([si]:%d+):(%d+)$")
        local n = key and positiveInteger(count) or nil
        if n then out[key] = n end
    end
    return out
end

-- Join the admitted entries in the recipe string's order, stopping at the bound. An
-- annotation entry that does not fit is dropped, not reported: `truncated` means learnt
-- rows were dropped.
local function joinBounded(parts, limit)
    local out, used = {}, 0
    for _, part in ipairs(parts) do
        local cost = #part + (used > 0 and 1 or 0)
        if used + cost > limit then break end
        out[#out + 1] = part
        used = used + cost
    end
    return table.concat(out, ",")
end

-- ── The recipe-set accumulator ──────────────────────────────────────────────
--
-- One per capture pass, owning both bounds (per-line bytes and the per-CHARACTER id cap)
-- because they interact, and a loss is reported at both levels.

local function newBudget()
    return { remaining = maxRecipes(), truncated = false }
end

local function newRecipeSet(budget)
    return { budget = budget, parts = {}, chars = 0, count = 0, truncated = false,
        seen = {} }
end

local function addRecipe(set, key)
    if key == nil then return false end
    if set.seen[key] then return false end
    if set.budget.remaining <= 0 then
        set.truncated = true
        set.budget.truncated = true
        return false
    end
    -- The joining comma is charged to the key that needs it.
    local cost = #key + (set.count > 0 and 1 or 0)
    if set.chars + cost > maxRecipeChars() then
        set.truncated = true
        set.budget.truncated = true
        return false
    end
    set.seen[key] = true
    set.parts[#set.parts + 1] = key
    set.chars = set.chars + cost
    set.count = set.count + 1
    set.budget.remaining = set.budget.remaining - 1
    return true
end

local function recipeString(set)
    return table.concat(set.parts, ",")
end

-- ── Cooldowns ───────────────────────────────────────────────────────────────
--
-- Three candidate reads, feature-detected and pcall'd; an API that raises has told us
-- nothing, and both answer nil, never 0. Every rung answers SECONDS REMAINING, stored as
-- a READY INSTANT because a duration is only true when it was read.

-- A value a cooldown read answered, as a comparable number, or nil. Secret values first:
-- Retail marks C_Spell.GetSpellCooldown SecretWhenCooldownsRestricted, and comparing a
-- secret raises; `issecretvalue` is the documented test, feature-detected.
local function readableNumber(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    local n = tonumber(value)
    if n == nil or n ~= n or n == math.huge or n == -math.huge then return nil end
    return n
end

-- The longest a global cooldown runs. No recipe's cooldown is that short, so a read no longer
-- is the global cooldown on a client that does not flag it, never a recipe's.
local GLOBAL_COOLDOWN_SECONDS = 1.5

-- What a cooldown's reading is held to. The client keeps its clock in 32 bits of
-- milliseconds, so a cooldown begun before the computer was last started can read that much
-- (49 days and 17 hours) too long: the excess is taken off, and an answer still longer than
-- the cooldown can run is no answer.
local bound = { WRAP = 2 ^ 32 / 1000, SLACK = 60, UNKNOWN = 31 * 86400,
    longest = setmetatable({}, { __mode = "k" }) }

--- `seconds` left of a cooldown that runs at most `most`, as it may stand, or nil.
function BBB.SoundCooldown(seconds, most)
    if seconds <= most + bound.SLACK then return seconds end
    local left = seconds - bound.WRAP
    if left > 0 and left <= most + bound.SLACK then return left end
    return nil
end

-- The longest cooldown of a book line's recipes (LevelingBook.lua's), 0 for none.
function bound.ofLine(line)
    local most = bound.longest[line]
    if most == nil then
        most = 0
        for _, recipe in ipairs(line.recipes) do most = math.max(most, recipe.cooldown or 0) end
        bound.longest[line] = most
    end
    return most
end

--- How long recipe `recipeID`'s own cooldown runs, in seconds (0 for none), its book line's id
--- and the longest a reading of it may say: WoW Forever's shipped book, where a profession's
--- recipes may share one timer (its transmutes). Else the client's base cooldown alone, which
--- names no shared timer and so holds no reading. Nil where neither knows one.
function BBB:ProfessionCooldownLength(recipeID)
    local id = positiveInteger(recipeID)
    if id == nil then return nil end
    local lineId = ask(self.LevelingBookLineOfSpell, self, id)
    local line = lineId ~= nil and ask(self.LevelingBookLine, self, lineId) or nil
    local recipe = type(line) == "table" and line.bySpell[id] or nil
    if recipe ~= nil then return recipe.cooldown or 0, lineId, bound.ofLine(line) end
    local base = readableNumber(ask(callable(rawget(_G, "GetSpellBaseCooldown")), id))
    if base == nil or base <= 0 then return nil end
    return base / 1000
end

-- The most a reading of `recipeID` may say.
function bound.of(recipeID)
    local _, _, most = BBB:ProfessionCooldownLength(recipeID)
    return most ~= nil and most > 0 and most or bound.UNKNOWN
end

-- When a stored cooldown ends: a row an earlier build wrote off an answer too long is read
-- as the answer should have been, or as none.
function bound.stored(recipeID, readyAt, now)
    if now == nil or readyAt <= now then return readyAt end
    local left = BBB.SoundCooldown(readyAt - now, bound.of(recipeID))
    return left ~= nil and math.floor(now + left) or nil
end

-- Seconds a spell cooldown has left, `startTime + duration - GetTime()`. An inactive
-- cooldown, or only the global cooldown, is no recipe cooldown.
local function spellRemaining(startTime, duration, isActive, isOnGCD)
    local start, total = readableNumber(startTime), readableNumber(duration)
    if start == nil or total == nil then return nil end
    if isOnGCD == true then return 0 end
    if isActive == nil then isActive = start > 0 and total > 0 end
    if not isActive or total <= 0 then return 0 end
    local now = readableNumber(ask(callable(rawget(_G, "GetTime"))))
    if now == nil then return nil end
    local left = start + total - now
    if left < 0 then return 0 end
    return BBB.SoundCooldown(left, total)
end

local function cooldownSeconds(recipeID, index)
    -- A rung's answer as it may stand. Where one said a cooldown runs and not readably how
    -- long, a later rung's "none left" is no answer either.
    local doubt = false
    local function sound(answered, seconds)
        if seconds ~= nil and seconds > GLOBAL_COOLDOWN_SECONDS then
            seconds = BBB.SoundCooldown(seconds, bound.of(recipeID))
        elseif doubt or (seconds or 0) < 0 then
            seconds = nil
        end
        doubt = doubt or (answered and seconds == nil)
        return seconds
    end
    -- EVERY RUNG FALLS THROUGH ON A NIL: nil is the documented answer for a recipe a
    -- reader does not track, and Retail publishes both the modern namespace and C_Spell.
    -- The modern read answers `cooldown, isDayCooldown, charges, maxCharges`, and a recipe
    -- with a charge left is not on cooldown (Blizzard's Professions.IsRecipeOnCooldown).
    local modern = namespaceMember("C_TradeSkillUI", "GetRecipeCooldown")
    if modern and recipeID then
        local ok, cooldown, _, charges = pcall(modern, recipeID)
        if ok then
            local n, left = readableNumber(cooldown), readableNumber(charges)
            if n ~= nil and left ~= nil and left > 0 then return 0 end
            n = sound(type(cooldown) ~= "nil", n)
            if n ~= nil then return n end
        end
    end
    local legacy = callable(rawget(_G, "GetTradeSkillCooldown"))
    if legacy and index then
        local seconds = ask(legacy, index)
        local n = sound(type(seconds) ~= "nil", readableNumber(seconds))
        if n ~= nil then return n end
    end
    -- C_Spell ahead of the bare global (moved in 11.0.0, expected gone in 12.x). They are
    -- not one call: C_Spell answers a SpellCooldownInfo table, the global four values.
    local modernSpell = namespaceMember("C_Spell", "GetSpellCooldown")
    if modernSpell and recipeID then
        local info = ask(modernSpell, recipeID)
        if type(info) == "table" then
            local ok, n = pcall(function()
                return spellRemaining(info.startTime, info.duration, info.isActive,
                    info.isOnGCD)
            end)
            n = sound(true, ok and n or nil)
            if n ~= nil then return n end
        end
    end
    local spell = callable(rawget(_G, "GetSpellCooldown"))
    if spell and recipeID then
        -- start, duration, enabled, modRate: both halves, or nothing.
        local ok, start, duration = pcall(spell, recipeID)
        if ok then
            return sound(type(start) ~= "nil", spellRemaining(start, duration, nil, nil))
        end
    end
    return nil
end

--- Seconds the recipe `recipeID`, or the row `index` of the older profession window, has left on
--- its cooldown as the client answers now (0 for none left), or nil where no read answers. Reads
--- only, whatever the lane's consent.
function BBB:ProfessionCooldownSeconds(recipeID, index)
    recipeID, index = positiveInteger(recipeID), positiveInteger(index)
    if recipeID == nil and index == nil then return nil end
    return cooldownSeconds(recipeID, index)
end

-- A stored line's cooldowns an earlier build wrote too long, put right before the line is
-- uploaded again: a walk that finds none running leaves the row it finds.
function bound.heal(line, now)
    if type(line.cooldowns) ~= "table" then return end
    for i = #line.cooldowns, 1, -1 do
        local row = line.cooldowns[i]
        local at = type(row) == "table" and readableNumber(row.readyAt) or nil
        if at ~= nil then
            local ends = bound.stored(row.spellId, at, now)
            if ends == nil then table.remove(line.cooldowns, i) else row.readyAt = ends end
        end
    end
    if #line.cooldowns == 0 then line.cooldowns = nil end
end

--- Offer one row's cooldown to the line; answers whether a readable cooldown was DROPPED,
--- which the walk state records so `writeLine` does not overwrite it.
local function recordCooldown(line, now, recipeID, index)
    local spellID = positiveInteger(recipeID)
    if not spellID then return false end
    local seconds = cooldownSeconds(recipeID, index)
    if seconds == nil or seconds ~= seconds or seconds <= GLOBAL_COOLDOWN_SECONDS
        or seconds == math.huge then
        return false
    end
    line.cooldowns = line.cooldowns or {}
    -- REFRESHED, never appended twice (a line is swept again and again), and the refresh
    -- runs BEFORE the cap, so a row already stored is never counted as dropped.
    for _, row in ipairs(line.cooldowns) do
        if row.spellId == spellID then
            row.readyAt = math.floor(now + seconds)
            return false
        end
    end
    if #line.cooldowns >= maxCooldowns() then
        -- A cooldown past the cap is an unsaid drop otherwise: the server reads a
        -- truncated line as incomplete rather than as a complete short one.
        return true
    end
    line.cooldowns[#line.cooldowns + 1] =
        { spellId = spellID, readyAt = math.floor(now + seconds) }
    return false
end

-- ── The store ───────────────────────────────────────────────────────────────

--- PEEK at the store without creating or rescoping anything. Strict about every table a
--- reader walks (a raise inside an OnShow takes the surface down); a corrupt store reads
--- as absent, and the write path decides separately whether to heal.
local function peekStore(self)
    if not laneEnabled() then return nil end
    local db = BBB.CharacterDb()
    if not db then return nil end
    local store = db.professions
    if type(store) ~= "table" then return nil end
    if type(store.lines) ~= "table" then return nil end
    if type(self.CollectionGeneration) ~= "function" then return nil end
    local ok, generation = pcall(self.CollectionGeneration, self)
    if not ok or generation == nil or store.generation ~= generation then return nil end
    return store
end

--- The writable store, created on first use and RESET whenever its generation is not the
--- current one: the drain is generation-gated, so another era's rows could never ship.
local function writableStore(self, generation)
    local db = BBB.CharacterDb(true)
    local store = db.professions
    if type(store) ~= "table" or store.generation ~= generation
        or type(store.lines) ~= "table" then
        store = { generation = generation, lines = {} }
        db.professions = store
    end
    return store
end

-- ── Identity ────────────────────────────────────────────────────────────────
--
-- Carried INLINE rather than as a reference to a characters-lane row, which would make
-- this lane require that lane's grant (ADR 0022 D5). Fail-closed on every axis, through
-- the UPLOAD accessors. The flavour and region are the WIRE's vocabulary
-- (ProfessionsIdentitySchema validates against the flavour enum and the bare region code),
-- through BBB:UploadFlavorAndRegion, never the pool slug, which the server rejected on
-- Retail, Era and SoD.
local function identity(self)
    local name = boundedText(BBB:GetPlayerName(), MAX_CHARACTER_BYTES)
    if not name then return nil end
    local gameVersion, region = wireFlavorAndRegion(self)
    if not gameVersion or not region then return nil end
    local normalizedRealm = self:GetUploadRealmName()
    if not normalizedRealm then return nil end
    local id = {
        name = name,
        region = region,
        normalizedRealm = normalizedRealm,
        realm = normalizedRealm,
        gameVersion = gameVersion,
    }
    -- The realm as the client spells it, a nicety beside the normalized identity: an
    -- unreadable display name falls back rather than refusing the record.
    if type(self.GetRealmDisplayName) == "function" then
        local answered, display = pcall(self.GetRealmDisplayName, self)
        if answered and type(display) == "string" and display ~= "" then
            id.realm = display
        end
    end
    -- Written only when the client answered: assigning nil deletes the key, and the
    -- helper drops a record whose faction is not one of the wire's three.
    local faction = self:GetUploadFaction()
    if faction then id.faction = faction end
    return id
end

-- ── The WoW Forever ruleset ─────────────────────────────────────────────────
--
-- Bridge.lua's ConfirmRulesetKey for a key this file writes under: absent confirms, a
-- raise confirms nothing. Ledger.lua keeps the same helper for its market.
local function rulesetConfirms(self, key)
    local confirm = self.ConfirmRulesetKey
    if type(confirm) ~= "function" then return true end
    local ok, confirmed = pcall(confirm, self, key)
    return ok and confirmed == true
end

-- Whether a capture may write at all, asked before anything is written, under two keys:
-- the identity the store already holds (a session that now reads Hardcore can still hold
-- one an earlier capture bound) and the live key about to be bound (a session keyed under
-- an earlier reading). A contradiction re-keys the session (Core.lua
-- ResetRulesetIdentity), whose reach here is ReleaseRulesetProfessionsIdentity.
local function captureConfirmed(self, region)
    local store = peekStore(self)
    local held = store and store.identity
    if type(held) == "table" and held.gameVersion == "forever"
        and not rulesetConfirms(self, held.region) then
        return false
    end
    return rulesetConfirms(self, region)
end

-- A refusal releases the identity too, where Core's re-key has not already done it.
local function releaseOnRefusal(self)
    local release = self.ReleaseRulesetProfessionsIdentity
    if type(release) == "function" then pcall(release, self) end
end

-- ── Line rows ───────────────────────────────────────────────────────────────

-- One row per skill line, matched on the client's id where it answers one, else on the
-- source and the NAME. An id-less window that names its line adopts the ENUMERATED row of
-- that name: MoP Classic enumerates lines with ids but opens them in the legacy window,
-- which names the line and no id, and matching id-less rows alone stored it twice.
local function findLine(store, source, id, name)
    for _, line in ipairs(store.lines) do
        if id ~= nil and line.id == id then return line end
        if id == nil and line.id == nil and line.source == source
            and (name == nil or line.name == name) then
            return line
        end
    end
    if id == nil and name ~= nil then
        for _, line in ipairs(store.lines) do
            if line.id ~= nil and line.name == name then return line end
        end
    end
    return nil
end

-- A window that answers neither an id nor a name gets no line: the helper drops a nameless
-- row, and a store holding only that went up as `lines: []`, which the service refuses.
local function ensureLine(store, source, id, name)
    if id == nil and name == nil then return nil end
    local line = findLine(store, source, id, name)
    if line then
        line.source = source
        if name then line.name = name end
        return line
    end
    if #store.lines >= maxLines() then
        store.truncated = true
        return nil
    end
    line = { source = source, id = id, name = name, recipes = "", recipeCount = 0 }
    store.lines[#store.lines + 1] = line
    return line
end

-- ── The enumeration (`linesKnown`) ──────────────────────────────────────────
--
-- How many skill lines the client says this character HAS, which makes an unopened line
-- honest: without it the site reads "has not opened Alchemy" as "does not have Alchemy".
-- Absent means omitted, never guessed.
local function enumeratedLines()
    local list = callable(rawget(_G, "GetProfessions"))
    if not list then return nil end
    local ok, a, b, c, d, e, f = pcall(list)
    if not ok then return nil end
    -- Empty primary slots can precede a learned secondary profession.
    local slots = { a, b, c, d, e, f }
    local indexes = {}
    for slot = 1, 6 do
        local n = positiveInteger(slots[slot])
        if n then indexes[#indexes + 1] = n end
    end
    if #indexes == 0 then return nil end
    local info = callable(rawget(_G, "GetProfessionInfo"))
    local rows = {}
    for _, index in ipairs(indexes) do
        local row = { index = index }
        if info then
            local answered, name, _, rank, maxRank, _, _, skillLine = pcall(info, index)
            if answered then
                row.name = lineName(name)
                row.rank = positiveInteger(rank)
                row.maxRank = positiveInteger(maxRank)
                row.id = positiveInteger(skillLine)
            end
        end
        rows[#rows + 1] = row
    end
    return rows
end

-- A saved tier child may precede its parent's first enumeration by an entire session.
local function confirmedChild(child, parent)
    if type(child.id) ~= "number" or not positiveInteger(child.id) then return false end
    local lookup = namespaceMember("C_TradeSkillUI", "GetProfessionInfoBySkillLineID")
    if not lookup then
        local book = ask(BBB.LevelingBookLine, BBB, parent.id)
        return type(book) == "table" and rawget(book, "id") == parent.id
            and rawget(book, "child") == child.id
    end
    local ok, matches = pcall(function()
        local info = lookup(child.id)
        return type(info) == "table" and info.professionID == child.id
            and info.professionName == child.name and info.parentProfessionID == parent.id
            and (info.parentProfessionName == nil or info.parentProfessionName == parent.name)
    end)
    return ok and matches
end

local function ensureEnumeratedLine(store, row)
    if row.id and row.name and not findLine(store, "modern", row.id, nil) then
        -- A legacy window wrote this line before the enumeration reached its slot: it takes
        -- the id, and the service drops its id-less row for the same name.
        local legacy = findLine(store, "legacy", nil, row.name)
        if legacy and legacy.id == nil and legacy.source == "legacy" then legacy.id = row.id end
        local saved = store.identity.gameVersion == "forever"
            and findLine(store, "modern", nil, row.name) or nil
        if saved and saved.source == "modern" then
            -- Keep the stored capture and flag the unresolved name collision.
            if not confirmedChild(saved, row) then
                store.truncated = true
                return nil
            end
            -- The line stays on the id the service already holds it under: a second id for
            -- one name would stand beside the first there until it aged out.
            return saved
        end
    end
    return ensureLine(store, "modern", row.id, row.name)
end

-- ── The read seam ───────────────────────────────────────────────────────────
--
-- EVERY ROW READ BELONGS TO CraftSchematics.lua (loaded later, so resolved at call time);
-- a second row walk here would be a second answer to "what does this window contain".
-- This file decides WHEN to read, HOW MUCH per frame, WHAT VIEW the read was, and what
-- of it may be uploaded.

local function readerAvailable(self)
    return type(self.CaptureCraftSchematics) == "function"
        and type(self.CraftReadFamily) == "function"
end

-- Another player's book is not this character's: a linked profession, a guild view or a
-- crafting order lists recipes in the same window. Refused through CraftQueue.lua's
-- CraftForeignWindow at call time; a predicate that raises has not said the window is ours.
local function foreignWindow(self)
    local read = self.CraftForeignWindow
    if type(read) ~= "function" then return false end
    local ok, foreign = pcall(read, self)
    return not ok or foreign == true
end

-- The refusal counters that mean an INDEX PRODUCED NO ROW (a header, an unlearnt id, an
-- unanswered `learned`, an unreadable row), bumped while the reader walks. The other four
-- (`nameOnly`, `reagentsUnreadable`, `tooManyReagents`, `targetBound`) are verdicts over
-- rows already counted in `read`.
local UNPRODUCED_REASONS =
    { "header", "unlearnt", "unreadableLearned", "unreadable" }

-- How many INDEXES one read covered: the rows produced plus the indexes refused before
-- one. Fewer than asked for is the end of the family's list. Adding the storability
-- refusals would count rows twice, and on the modern family a short set would then
-- replace a complete one with no `truncated` flag.
local function coveredRows(result)
    local covered = tonumber(result.read) or 0
    local skipped = type(result.skipped) == "table" and result.skipped or {}
    for _, reason in ipairs(UNPRODUCED_REASONS) do
        covered = covered + (tonumber(skipped[reason]) or 0)
    end
    if covered ~= covered or covered < 0 then return 0 end
    return math.floor(covered)
end

-- ── What the sweep was a VIEW of ────────────────────────────────────────────
--
-- The legacy window is the filtered, expanded view the player is looking at, and this
-- addon never changes the player's filters, so a narrowed sweep may only ADD to a line.
-- An unreadable filter makes the view `unknown`, never `unfiltered`. The reads are
-- Blizzard's own conventions (the name filter's string; slot and sub-class filters by
-- index, index 0 "All" answering 1; the item-level range a typed level sets in TBC and
-- MoP's search box, 0, 0 while none is; MoP's two list toggles); an absent toggle or
-- level getter reads as off, one that raises or answers another shape as unreadable.
local FILTER_READS = {
    { name = "GetTradeSkillItemNameFilter", kind = "text" },
    { name = "GetTradeSkillInvSlotFilter", kind = "all", index = 0 },
    { name = "GetTradeSkillSubClassFilter", kind = "all", index = 0 },
    { name = "GetTradeSkillItemLevelFilter", kind = "range" },
    { name = "GetOnlyShowMakeable", kind = "toggle" },
    { name = "GetOnlyShowSkillUps", kind = "toggle" },
}

-- What one filter read says, as one of three tokens: `none` (nothing narrows the
-- window), `set` (something does), or nil (this client cannot say). A range read
-- answers two values.
local function filterToken(read, value, second)
    if read.kind == "text" then
        if value == nil then return "none" end
        if type(value) ~= "string" then return nil end
        return value == "" and "none" or "set"
    end
    if read.kind == "all" then
        if type(value) ~= "number" or value ~= value then return nil end
        return value == 1 and "none" or "set"
    end
    if read.kind == "range" then
        if value == nil and second == nil then return "none" end
        local low, high = tonumber(value), tonumber(second)
        if low == nil or high == nil or low ~= low or high ~= high then return nil end
        return (low == 0 and high == 0) and "none" or "set"
    end
    if value == nil or value == false then return "none" end
    if value == true then return "set" end
    return nil
end

-- The filter reads plus the row count as ONE comparable string, taken at sweep start and
-- end, so a line assembled from two views is not labelled with the first.
local function legacySample()
    local tokens, readable, filtered = {}, true, false
    for i, read in ipairs(FILTER_READS) do
        local fn = callable(rawget(_G, read.name))
        local token = nil
        if fn then
            local ok, value, second
            if read.index ~= nil then
                ok, value = pcall(fn, read.index)
            else
                ok, value, second = pcall(fn)
            end
            if ok then token = filterToken(read, value, second) end
        elseif read.kind == "toggle" or read.kind == "range" then
            token = "none"
        end
        if token == nil then
            readable = false
            token = "?"
        elseif token == "set" then
            filtered = true
        end
        tokens[i] = token
    end
    -- A header toggled mid-walk moves the ROW COUNT, which is why the count is sampled
    -- with the filters.
    local counter = callable(rawget(_G, "GetNumTradeSkills"))
    local rows = counter and tonumber(ask(counter)) or nil
    local count = rows
    if rows == nil or rows ~= rows then
        readable = false
        rows = "?"
        count = nil
    end
    tokens[#tokens + 1] = tostring(rows)
    return { key = table.concat(tokens, "|"), readable = readable, filtered = filtered,
        rows = count }
end

--- The legacy window's view as sampled here, `{ key, readable, filtered, rows }`, for
--- CraftQueue.lua's known-recipe walk: one sampler, one rule for when a walk may replace.
function BBB:ProfessionsLegacyViewSample()
    return legacySample()
end

-- ── The paced sweep ─────────────────────────────────────────────────────────
--
-- A legacy row costs a dozen client calls or more, so the walk is PAGED: one bounded
-- window per family per turn, charged for the rows answered, stopping at the elapsed
-- budget. At most one sweep is in flight; a new request supersedes it, and the rows the
-- superseded sweep walked are stored additively under an `unknown` view.
local activeSweep = nil
local lastSweep = { turns = 0, restarts = 0, rowsWalked = 0, rowsPerTurnMax = 0,
    cursor = 1, family = nil, view = nil }

local runTurn, scheduleTurn

-- Whether the window a step was planned on is still the one the client shows, and the
-- rank pairs and row counts a plan's windows show now: defined with the line reads below,
-- which they ask.
local onPlannedWindow, planRanks, planCounts

local function newFamilyState()
    return { cursor = 1, keys = {}, seen = {}, qty = {}, unpinned = {},
        unlearnt = 0, truncated = false, ended = false, unreadable = nil,
        first = nil, last = nil, startSample = nil, endSample = nil,
        collapsed = false }
end

-- One row the reader answered, offered to the line. A local-only name-tier key is absent
-- from every uploadable string; it still renders in the reader's result.
local function acceptRow(sweep, step, row)
    local key = travellingKey(row)
    if not key then return end
    local state = step.state
    if not state.seen[key] then
        state.seen[key] = true
        state.keys[#state.keys + 1] = key
    end
    local qty = positiveInteger(row.resultQty)
    if qty then state.qty[key] = qty end
    if row.hasUnpinnedSlot then state.unpinned[key] = true end
        -- A heal step only collects keys to take off the other lines.
    if not step.line then return end
        -- A dropped cooldown lands on the WALK's truncation: `writeLine` rewrites the
        -- line's flag from it.
    local dropped = recordCooldown(step.line, sweep.now,
        positiveInteger(row.recipeID), row.index)
    if dropped then state.truncated = true end
end

-- The view token this family's completed walk earns.
local function viewFor(step)
    local state = step.state
    if state.cursor <= 1 then return "unknown" end
    if step.family == "craft" then
        -- The Craft API publishes no filter read, so its view is unknown and a craft line
        -- only grows.
        return "unknown"
    end
    if step.family == "modern" then
        -- Filters cannot narrow the modern enumeration; what can move is the
        -- enumeration itself, and that is compared.
        if state.first ~= nil and state.last ~= nil and state.first ~= state.last then
            return "unknown"
        end
        return "unfiltered"
    end
    local first, last = state.startSample, state.endSample
    if not first or not last then return "unknown" end
    if first.key ~= last.key then return "unknown" end
    if not first.readable or not last.readable then return "unknown" end
    if first.filtered or state.collapsed then return "filtered" end
    return "unfiltered"
end

-- Land the walked set on the line. A `filtered` or `unknown` sweep may add rows and
-- refresh the line, never remove one; only an `unfiltered` sweep drops a recipe the
-- window no longer lists.
local function writeLine(sweep, step, view)
    local state, line = step.state, step.line
    local previousRecipes, previousQty, previousSlots =
        line.recipes, line.qty, line.slots
    local set = newRecipeSet(sweep.budget)
    local qty, slots = {}, {}

    if view ~= "unfiltered" then
        local storedQty = splitQty(previousQty)
        for _, key in ipairs(splitKeys(previousRecipes)) do
            local carried = storedKey(key)
            if carried and addRecipe(set, carried) and storedQty[carried] then
                qty[carried] = storedQty[carried]
            end
        end
        for _, key in ipairs(splitKeys(previousSlots)) do
            if set.seen[key] then slots[key] = true end
        end
    end

    for _, key in ipairs(state.keys) do
        if set.seen[key] or addRecipe(set, key) then
            if state.qty[key] then qty[key] = state.qty[key] end
            if state.unpinned[key] then slots[key] = true end
        end
    end

    local qtyParts, slotParts = {}, {}
    for _, key in ipairs(set.parts) do
        if qty[key] then qtyParts[#qtyParts + 1] = key .. ":" .. tostring(qty[key]) end
        if slots[key] then slotParts[#slotParts + 1] = key end
    end

    line.recipes = recipeString(set)
    line.recipeCount = set.count
    line.qty = joinBounded(qtyParts, maxQtyChars())
    line.slots = joinBounded(slotParts, maxSlotChars())
    line.truncated = (set.truncated or state.truncated) or nil
    line.view = view
    line.apiFamily = step.family
    line.unlearntSkipped = state.unlearnt > 0 and state.unlearnt or nil
    line.unreadable = state.unreadable
    line.observedAt = sweep.now
end

-- ── The Beast Training heal ─────────────────────────────────────────────────
--
-- An earlier build stored a hunter's Beast Training window as a profession line, and
-- added its pet abilities to the Enchanting line, which a craft walk never takes back. The
-- Beast Training window, the one place the client SAYS a Craft window is not Enchanting,
-- heals both: the line it names is dropped and every key it lists comes off every craft
-- line. Enchanting keeps everything else.

-- A stored comma string without the refused keys, whether any came off, and how many
-- tokens stay. `keyOf` reads a token's key.
local function withoutRefused(text, refused, keyOf)
    local kept, removed = {}, false
    for _, token in ipairs(splitKeys(text)) do
        local key = keyOf(token)
        if key ~= nil and refused[key] then
            removed = true
        else
            kept[#kept + 1] = token
        end
    end
    return table.concat(kept, ","), removed, #kept
end

local function tokenKey(token) return token end
local function qtyKey(token) return token:match("^([si]:%d+):%d+$") end

-- Take the Beast Training window's keys off every craft line, with the annotations and
-- cooldowns naming them; a line holding none is untouched.
local function stripRefusedKeys(store, keys)
    if type(store) ~= "table" or type(store.lines) ~= "table" then return end
    local refused, any = {}, false
    for _, key in ipairs(keys) do
        refused[key] = true
        any = true
    end
    if not any then return end
    for _, line in ipairs(store.lines) do
        if type(line) == "table" and line.source == "craft" then
            local recipes, removed, count = withoutRefused(line.recipes, refused, tokenKey)
            if removed then
                line.recipes = recipes
                line.recipeCount = count
            end
            local qty, qtyRemoved = withoutRefused(line.qty, refused, qtyKey)
            if qtyRemoved then line.qty = qty end
            local slots, slotsRemoved = withoutRefused(line.slots, refused, tokenKey)
            if slotsRemoved then line.slots = slots end
            if type(line.cooldowns) == "table" then
                for i = #line.cooldowns, 1, -1 do
                    local row = line.cooldowns[i]
                    local spellId = type(row) == "table" and positiveInteger(row.spellId)
                    if spellId and refused["s:" .. tostring(spellId)] then
                        table.remove(line.cooldowns, i)
                    end
                end
                -- The shape the line had before the pet's row was ever recorded.
                if #line.cooldowns == 0 then line.cooldowns = nil end
            end
        end
    end
end

-- Drop the id-less craft line the refused window names, if it names one.
local function dropRefusedCraftLine(store, name)
    if name == nil then return end
    for i = #store.lines, 1, -1 do
        local line = store.lines[i]
        if type(line) == "table" and line.source == "craft" and line.id == nil
            and line.name == name then
            table.remove(store.lines, i)
        end
    end
end

local function finishFamily(sweep, step, forcedView)
    local state, line = step.state, step.line
    if step.heal then
        -- A heal step lands no line.
        stripRefusedKeys(sweep.store, state.keys)
    elseif line then
        if state.cursor > 1 or #state.keys > 0 then
            writeLine(sweep, step, forcedView or viewFor(step))
            sweep.view = line.view
        else
            -- Nothing was walked: a row with an honest absence, not an empty recipe book.
            line.view = line.view or "unknown"
            line.apiFamily = line.apiFamily or step.family
        end
    end
    sweep.family = step.family
    sweep.index = sweep.index + 1
end

local function finishSweep(sweep)
    if activeSweep ~= sweep then return end
    activeSweep = nil
    local store = sweep.store
    if type(store) == "table" then
        if sweep.budget.truncated then store.truncated = true end
        for _, line in ipairs(store.lines) do
            if line.truncated then store.truncated = true end
        end
    end
    lastSweep = { turns = sweep.turns, restarts = sweep.restarts,
        rowsWalked = sweep.rowsWalked, rowsPerTurnMax = sweep.rowsPerTurnMax,
        cursor = 1, family = sweep.family, view = sweep.view,
        plan = sweep.plan, finishedAt = BBB.ClientCall(rawget(_G, "GetTime")),
        ranks = planRanks(sweep.plan), counts = planCounts(sweep.plan) }
end

-- Stop a sweep where it stands and land NOTHING more of it: the ruleset the store was
-- keyed under no longer confirms (`sweepConfirmed`). Counters are kept, with no view.
local function abandonSweep(sweep)
    if not sweep or activeSweep ~= sweep then return false end
    activeSweep = nil
    lastSweep = { turns = sweep.turns, restarts = sweep.restarts,
        rowsWalked = sweep.rowsWalked, rowsPerTurnMax = sweep.rowsPerTurnMax,
        cursor = 1, family = sweep.family, view = nil }
    return true
end

-- The ruleset re-check a walk in flight takes before each commit (every turn, the close,
-- an unsettled list): the reading can move between turns with nothing to notice it. A key
-- the live reading does not confirm stops the walk; a positive Hardcore reading also
-- withdraws the identity.
local function sweepConfirmed(sweep)
    if rulesetConfirms(sweep.owner, sweep.region) then return true end
    releaseOnRefusal(sweep.owner)
    abandonSweep(sweep)
    return false
end

-- Stop a sweep and keep what it walked, additively: a closed window and a superseding
-- request are the same state, and a half-walked line is never authoritative.
local function closeSweep(sweep)
    if not sweep or activeSweep ~= sweep then return false end
    if not sweepConfirmed(sweep) then return false end
    while sweep.index <= #sweep.plan do
        finishFamily(sweep, sweep.plan[sweep.index], "unknown")
    end
    finishSweep(sweep)
    return true
end

-- Release the store's normal WoW Forever identity once the client positively reports
-- Hardcore, and stop the walk in flight: the helper uploads the store under that identity,
-- so the recipes would ship as a normal Forever character's. A store with no identity is
-- not uploaded; the binding returns at the next capture. Only a POSITIVE reading releases.
-- For Core's ResetRulesetIdentity and this file's own refusals; never creates the store.
function BBB:ReleaseRulesetProfessionsIdentity()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    abandonSweep(activeSweep)
    local store = peekStore(self)
    if not store then return end
    local held = store.identity
    if type(held) == "table" and held.gameVersion == "forever" then store.identity = nil end
end

-- One family, one window. Returns how many rows of this turn's allowance it spent.
local function readWindow(sweep, step, allowance)
    local state = step.state
    local remaining = maxWalkRows() - (state.cursor - 1)
    if remaining <= 0 then
        -- The walk bound cut the line off: learnt rows were dropped.
        state.truncated = true
        state.ended = true
        return 0
    end
    local window = allowance
    if window > remaining then window = remaining end
    if window < 1 then return 0 end

    if step.family == "legacy" and not state.startSample then
        state.startSample = legacySample()
    end

    local ok, result = pcall(sweep.owner.CaptureCraftSchematics, sweep.owner, {
        family = step.family, limit = window, startIndex = state.cursor,
        sawListUpdate = sweep.sawListUpdate })
    if not ok or type(result) ~= "table" then
        state.ended = true
        return 0
    end

    if result.diagnostic == "modern_learned_unreadable" then
        state.unreadable = "learned"
    end
    -- A modern client that cannot answer `learned` is re-elected to another family, which
    -- has its own pass; this window contributes the diagnosis only.
    if result.family ~= step.family then
        state.ended = true
        return 0
    end

    local skipped = type(result.skipped) == "table" and result.skipped or {}
    state.unlearnt = state.unlearnt + (tonumber(skipped.unlearnt) or 0)
    if (tonumber(skipped.unreadableLearned) or 0) > 0 then
        state.unreadable = "learned"
    end
    for _, row in ipairs(result.rows or {}) do acceptRow(sweep, step, row) end

    local enumerated = type(result.detail) == "table" and result.detail.enumerated or nil
    if state.first == nil then state.first = enumerated end
    state.last = enumerated

    -- A COLLAPSED HEADER hides its recipes like a filter and no filter read reports it, so
    -- a walk that met one (`collapsedHeaders`) may only add.
    if step.family == "legacy" and (tonumber(result.collapsedHeaders) or 0) > 0 then
        state.collapsed = true
    end

    local covered = coveredRows(result)
    state.cursor = state.cursor + covered
    if covered < window then
        state.ended = true
        if step.family == "legacy" then state.endSample = legacySample() end
    end
    return covered
end

-- One turn: bounded by the row ceiling and stopped by the elapsed budget before another
-- read; an unreadable profiling clock slows a sweep, never unbounds it.
runTurn = function(sweep)
    if activeSweep ~= sweep then return false end
    if not sweepConfirmed(sweep) then return false end
    sweep.turns = sweep.turns + 1
    local clock = callable(rawget(_G, "debugprofilestop"))
    local startedAt = clock and tonumber(ask(clock)) or nil
    local budget = workBudgetMs()
    local ceiling = rowsPerTick()
    local spent = 0

    local reads = 0
    local moved = false
    while sweep.index <= #sweep.plan do
        local step = sweep.plan[sweep.index]
        if not step.walk or step.state.ended then
            finishFamily(sweep, step)
        else
            if spent >= ceiling then break end
            -- THE WINDOW MOVED TO ANOTHER LINE (a profession switch fires no close), or
            -- became another player's: the next read would land the new window's rows on
            -- this line. Asked before every read; the walk stops the way a close stops it.
            if foreignWindow(sweep.owner) or not onPlannedWindow(step) then
                moved = true
                break
            end
            -- EVERY TURN READS AT LEAST ONCE, or a clock that charges more than the budget
            -- per call would reschedule forever.
            if reads > 0 and startedAt and budget > 0 then
                local elapsed = tonumber(ask(clock))
                if elapsed and elapsed - startedAt >= budget then break end
            end
            reads = reads + 1
            local covered = readWindow(sweep, step, ceiling - spent)
            spent = spent + covered
            if step.state.ended then finishFamily(sweep, step) end
        end
    end

    if spent > sweep.rowsPerTurnMax then sweep.rowsPerTurnMax = spent end
    sweep.rowsWalked = sweep.rowsWalked + spent

    if moved then
        closeSweep(sweep)
        return false
    end
    if sweep.index > #sweep.plan then
        finishSweep(sweep)
        return false
    end
    scheduleTurn(sweep)
    return true
end

scheduleTurn = function(sweep)
    local timer = rawget(_G, "C_Timer")
    local after = type(timer) == "table" and callable(timer.After) or nil
    if not after then
        -- No scheduler: finish the sweep in this call, ITERATIVELY, since the turn calls
        -- back here and recursion would nest a frame per turn.
        if sweep.draining then return end
        sweep.draining = true
        while activeSweep == sweep do
            if not runTurn(sweep) then break end
        end
        sweep.draining = false
        return
    end
    pcall(after, 0, function()
        if activeSweep ~= sweep then return end
        runTurn(sweep)
    end)
end

-- ── The families this client can answer ─────────────────────────────────────
--
-- From the published symbols, and LIVENESS decides whether a family is walked (the legacy
-- globals stay exported on a modern client). A present but not live family still gets its
-- row, so "has not opened" differs from "knows nothing".

-- The open modern window's line, its rank pair, and its PARENT line where named, from
-- ProfessionInfo `{ professionID, professionName, skillLevel, maxSkillLevel,
-- parentProfessionID?, parentProfessionName?, ... }`: GetChildProfessionInfo for the line
-- the window shows, GetBaseProfessionInfo as the fallback, as Blizzard's professions UI
-- reads it. The rank pair is required on every wire line.
local PROFESSION_INFO_READS = { "GetChildProfessionInfo", "GetBaseProfessionInfo" }

local function modernLineIdentity()
    for _, member in ipairs(PROFESSION_INFO_READS) do
        local read = namespaceMember("C_TradeSkillUI", member)
        local info = read and ask(read) or nil
        if type(info) == "table" then
            local ok, id, name, rank, maxRank, parentId, parentName = pcall(function()
                return info.professionID, info.professionName, info.skillLevel,
                    info.maxSkillLevel, info.parentProfessionID, info.parentProfessionName
            end)
            if ok then
                id = positiveInteger(id)
                -- A name the wire cannot carry leaves the line nameless (dropped).
                name = lineName(name)
                if id or name then
                    return id, name, positiveInteger(rank), positiveInteger(maxRank),
                        positiveInteger(parentId), (lineName(parentName))
                end
            end
        end
    end
    return nil
end

-- WHICH line id the window's rows belong on. On WoW Forever each classic profession's
-- window shows a CHILD line carrying all its recipes under the parent's own name, while
-- GetProfessions enumerates the PARENT, and the site keeps only one line per name per
-- character. So a child named exactly like the store's parent row folds into it. Retail's
-- children are named for their expansion, match nothing, and keep their own rows.
local function lineIdForWindow(store, id, name, parentId, parentName)
    if id == nil or name == nil then return id end
    if parentId == nil or parentId == id then return id end
    -- A parent the client names differently from the child is not folded.
    if parentName ~= nil and parentName ~= name then return id end
    local parent = findLine(store, "modern", parentId, nil)
    if not parent or parent.name ~= name then return id end
    -- A window seen before its parent was enumerated already owns the recipes and cooldowns,
    -- under the id the service holds them by: the parent's empty row gives way to it.
    if parent.source == "modern" and parent.observedAt == nil
        and parent.recipes == "" and parent.cooldowns == nil then
        local child = findLine(store, "modern", id, nil)
        if child and child.source == "modern" and child.name == name then
            child.rank = parent.rank or child.rank
            child.maxRank = parent.maxRank or child.maxRank
            for i, line in ipairs(store.lines) do
                if line == parent then table.remove(store.lines, i) break end
            end
            return id
        end
    end
    return parentId
end

-- GetTradeSkillLine's "UNKNOWN", 0, 0 with nothing open is a placeholder, not a line.
local UNKNOWN_LINE = "UNKNOWN"

-- A legacy or craft window's `name, rank, maxRank`, bounded, and a fourth answer true
-- where the client named a line the wire cannot carry.
local function lineTriple(lineOf)
    if not lineOf then return nil, nil, nil end
    local ok, name, rank, maxRank = pcall(lineOf)
    if not ok or name == UNKNOWN_LINE then return nil, nil, nil end
    local carried, uncarried = lineName(name)
    return carried, positiveInteger(rank), positiveInteger(maxRank), uncarried
end

-- The open legacy window's line and rank pair: the ONLY thing that tells two legacy lines
-- apart, since the index walk renumbers between professions.
local function legacyLineIdentity()
    return lineTriple(callable(rawget(_G, "GetTradeSkillLine")))
end

-- The Craft window's line: GetCraftDisplaySkillLine answers the same triple, and the rank
-- pair is required on the wire.
local function craftLineIdentity()
    return lineTriple(callable(rawget(_G, "GetCraftDisplaySkillLine")))
end

-- The Craft window serves Enchanting AND a hunter's Beast Training on the oldest clients,
-- and only Enchanting is a recipe book. Asked through CraftIsEnchanting, as Blizzard's
-- CraftUI does; FAIL CLOSED: no answer is not Enchanting.
local function craftWindowIsEnchanting()
    local answer = ask(callable(rawget(_G, "CraftIsEnchanting")))
    return answer == true or answer == 1
end

-- Whether the Craft window SAYS it is not Enchanting, which the heal needs before it
-- deletes anything: a raising or absent predicate fails the gate but says nothing, so it
-- heals nothing. Old clients answer 1 or nil, later ones a boolean.
local function craftWindowRefused()
    local read = callable(rawget(_G, "CraftIsEnchanting"))
    if not read then return false end
    local ok, answer = pcall(read)
    return ok and answer ~= true and answer ~= 1
end

-- WHICH WINDOW a family's step walks, as one token: the line the client names for it now,
-- taken at planning and asked before each read and on each window event, because the
-- client can switch professions with no close. The rank pair is left out.
local function windowToken(family)
    if family == "modern" then
        local id, name = modernLineIdentity()
        return "modern:" .. tostring(id) .. ":" .. tostring(name)
    end
    if family == "legacy" then return "legacy:" .. tostring((legacyLineIdentity())) end
    if family == "craft" then
        -- Beast Training in the same window is another window, named or not.
        if not craftWindowIsEnchanting() then return "craft!" end
        return "craft:" .. tostring((craftLineIdentity()))
    end
    return nil
end

onPlannedWindow = function(step)
    return windowToken(step.family) == step.window
end

-- The rank pair each walked window shows now, as one token: a craft that raised the skill
-- moves it, which a filter change or a search keystroke never does. One read per family.
planRanks = function(plan)
    local parts = {}
    for _, step in ipairs(type(plan) == "table" and plan or {}) do
        if step.walk then
            local rank, maxRank
            if step.family == "modern" then
                local _, _, r, m = modernLineIdentity()
                rank, maxRank = r, m
            elseif step.family == "legacy" then
                local _, r, m = legacyLineIdentity()
                rank, maxRank = r, m
            elseif step.family == "craft" then
                local _, r, m = craftLineIdentity()
                rank, maxRank = r, m
            end
            parts[#parts + 1] = tostring(rank) .. "/" .. tostring(maxRank)
        end
    end
    return table.concat(parts, ",")
end

-- The rows each walked window lists now, per step, where only a learnt recipe adds one:
-- an unnarrowed legacy list and a craft window. A search moves a narrowed list's count
-- and a modern enumeration carries unlearnt recipes too, so those answer false.
planCounts = function(plan)
    local counts = {}
    for i, step in ipairs(type(plan) == "table" and plan or {}) do
        local count = false
        if step.walk and step.family == "legacy" then
            local sample = legacySample()
            if sample.readable and not sample.filtered and sample.rows then
                count = sample.rows
            end
        elseif step.walk and step.family == "craft" then
            count = readableNumber(ask(callable(rawget(_G, "GetNumCrafts")))) or false
        end
        counts[i] = count
    end
    return counts
end

-- Whether every family this sweep walks or walked is still on its planned window; a line
-- opened after a family finished ends the sweep too.
local function sweepOnPlannedWindows(sweep)
    for _, step in ipairs(sweep.plan) do
        if step.walk and not onPlannedWindow(step) then return false end
    end
    return true
end

local function planFamilies(self, store, sawListUpdate)
    local plan = {}
    if not readerAvailable(self) then return plan end
    local detail = {}
    local ok, _, answered = pcall(self.CraftReadFamily, self,
        { sawListUpdate = sawListUpdate })
    if ok and type(answered) == "table" then detail = answered end

    if detail.modernPresent then
        local id, name, rank, maxRank, parentId, parentName = modernLineIdentity()
        local lineId = lineIdForWindow(store, id, name, parentId, parentName)
        local line = ensureLine(store, "modern", lineId, name)
        if line then
            -- Folded into its parent's row, the parent's GetProfessionInfo rank stands;
            -- the child's pair only fills a row that has none.
            if lineId == id or line.rank == nil then
                if rank then line.rank = rank end
                if maxRank then line.maxRank = maxRank end
            end
            if detail.diagnostic == "modern_learned_unreadable" then
                -- Enumerated with no `learned` answer: a THIRD state, recorded on the
                -- line rather than resolved into an empty one.
                line.unreadable = "learned"
            end
            plan[#plan + 1] = { family = "modern", line = line,
                walk = detail.modernLive and true or false, state = newFamilyState(),
                window = windowToken("modern") }
        end
    end

    -- A legacy or craft window whose name the wire cannot carry writes no line rather than
    -- a nameless one findLine would match to any id-less line.
    if detail.legacyLive then
        local name, rank, maxRank, uncarried = legacyLineIdentity()
        if uncarried then store.truncated = true end
        -- A line another family is already walking this sweep is that family's to write.
        local existing = not uncarried and findLine(store, "legacy", nil, name) or nil
        local walked = false
        for _, step in ipairs(plan) do
            if existing ~= nil and step.line == existing and step.walk then walked = true end
        end
        local line = not walked and not uncarried and ensureLine(store, "legacy", nil, name)
            or nil
        if line then
            if rank then line.rank = rank end
            if maxRank then line.maxRank = maxRank end
            plan[#plan + 1] = { family = "legacy", line = line, walk = true,
                state = newFamilyState(), window = windowToken("legacy") }
        end
    end

    if detail.craftLive and craftWindowIsEnchanting() then
        local name, rank, maxRank, uncarried = craftLineIdentity()
        if uncarried then store.truncated = true end
        local line = not uncarried and ensureLine(store, "craft", nil, name) or nil
        if line then
            if rank then line.rank = rank end
            if maxRank then line.maxRank = maxRank end
            plan[#plan + 1] = { family = "craft", line = line, walk = true,
                state = newFamilyState(), window = windowToken("craft") }
        end
    elseif detail.craftLive and craftWindowRefused() then
        -- A Craft window that says it is not Enchanting runs the Beast Training heal.
        dropRefusedCraftLine(store, (craftLineIdentity()))
        plan[#plan + 1] = { family = "craft", line = nil, walk = true, heal = true,
            state = newFamilyState(), window = windowToken("craft") }
    end
    return plan, detail
end

-- Whether this client publishes ANY crafting API, a different question from whether one
-- is live: reading a shut window as "no API" would delete a filled store. The modern half
-- comes from the reader's own verdict.
local function craftingApiPresent(detail)
    if type(detail) == "table" and detail.modernPresent then return true end
    if callable(rawget(_G, "GetNumTradeSkills")) then return true end
    if callable(rawget(_G, "GetNumCrafts")) then return true end
    return false
end

-- The client's locale, carried so the projection can say why a name-keyed line matched
-- nothing in the site's English catalog.
local function clientLocale()
    local get = callable(rawget(_G, "GetLocale"))
    if not get then return nil end
    local value = ask(get)
    if type(value) ~= "string" or value == "" or #value > 5 then return nil end
    return value
end

-- ── The capture pass ────────────────────────────────────────────────────────

-- Observe what this client can say about this character's professions. Total on every
-- axis it cannot control, and it never raises. The first turn runs here synchronously;
-- a long line continues on its own turns. Answers whether anything was written.
function BBB:CaptureProfessions(hint)
    if not self:ProfessionsSyncAllowed() then return false end
    local ok, generation = pcall(self.CollectionGeneration, self)
    if not ok or generation == nil then return false end

    -- Another player's window is refused before anything is written.
    if foreignWindow(self) then return false end

    -- No server clock, no capture: every row on this wire is ordered by it.
    local answered, now = pcall(self.ServerNow, self)
    if not answered or type(now) ~= "number" or now <= 0 then return false end

    -- The WoW Forever ruleset, asked before anything writes; the sweep asks it again
    -- before each commit.
    local region = self:GetUploadRegionKey()
    if not captureConfirmed(self, region) then
        releaseOnRefusal(self)
        return false
    end

    local id = identity(self)
    if not id then return false end

    closeSweep(activeSweep)

    local store = writableStore(self, generation)
    store.identity = id
    store.at = math.floor(now)
    store.clientLocale = clientLocale()
    -- The store-level `truncated` is THIS sweep's: latched, one transient cut would mark
    -- the character's whole recipe set incomplete until the next rotation.
    store.truncated = nil

    -- A row with neither id nor name is one no capture writes and the helper drops; left,
    -- it would mark the recipe set incomplete on every upload.
    for i = #store.lines, 1, -1 do
        local line = store.lines[i]
        if type(line) ~= "table" or (line.id == nil and line.name == nil) then
            table.remove(store.lines, i)
        else
            bound.heal(line, now)
        end
    end

    -- The enumeration FIRST, so an unopened line exists with `observedAt = nil`.
    local enumerated = enumeratedLines()
    if enumerated then
        store.linesKnown = #enumerated
        for _, row in ipairs(enumerated) do
            local line = ensureEnumeratedLine(store, row)
            if line then
                if row.rank then line.rank = row.rank end
                if row.maxRank then line.maxRank = row.maxRank end
            end
        end
    else
        store.linesKnown = nil
    end

    local sawListUpdate = type(hint) == "table" and hint.sawListUpdate and true or false
    local plan, detail = planFamilies(self, store, sawListUpdate)

    if (#plan == 0 and not craftingApiPresent(detail) and store.linesKnown == nil)
        or #store.lines == 0 then
        -- Nothing named a line: leave no store rather than an empty one, which the helper
        -- would send as `lines: []` and the service refuses whole.
        local db = BBB.CharacterDb()
        if db then db.professions = nil end
        return false
    end

    local sweep = { owner = self, store = store, now = now, budget = newBudget(),
        plan = plan, index = 1, turns = 0, restarts = 0, rowsWalked = 0,
        rowsPerTurnMax = 0, sawListUpdate = sawListUpdate, region = region }
    activeSweep = sweep
    runTurn(sweep)
    return true
end

-- The list moved under a walk: restart, bounded, since the rows walked came from a list
-- that no longer exists.
local function noteListMoved(self)
    local sweep = activeSweep
    if not sweep then return false end
    -- Past the restart budget the walk lands what it has, ruleset first.
    if not sweepConfirmed(sweep) then return true end
    sweep.sawListUpdate = true
    local step = sweep.plan[sweep.index]
    if not step or not step.walk then return false end
    if sweep.restarts >= maxSweepRestarts() then
        finishFamily(sweep, step, "unknown")
        if sweep.index > #sweep.plan then finishSweep(sweep) end
        return true
    end
    sweep.restarts = sweep.restarts + 1
    step.state = newFamilyState()
    return true
end

-- ── Read-only accessors ─────────────────────────────────────────────────────

-- The store's state for /bbb probe: counts and switches only, never creating the store.
function BBB:ProfessionsState()
    local store = peekStore(self)
    local lines, observed, recipes = 0, 0, 0
    if store then
        for _, line in ipairs(store.lines) do
            lines = lines + 1
            if line.observedAt ~= nil then observed = observed + 1 end
            recipes = recipes + (tonumber(line.recipeCount) or 0)
        end
    end
    return {
        lines = lines,
        observed = observed,
        recipes = recipes,
        linesKnown = store and store.linesKnown or nil,
        truncated = store and store.truncated or false,
        at = store and store.at or nil,
        enabled = laneEnabled(),
        consent = self:ProfessionsSyncAllowed(),
        maxRecipes = maxRecipes(),
        maxLines = maxLines(),
    }
end

-- When each recipe cooldown the walks read ends, `{ [spellId] = readyAt }` on the server
-- clock, or that of the recipe `only` alone, for the Crafting pages (Cooldowns.lua,
-- Crafting.lua): empty where the store cannot be read, never creating it.
function BBB:ProfessionCooldowns(only)
    local out = {}
    local store = peekStore(self)
    if not store then return out end
    local now = readableNumber(ask(self.ServerNow, self))
    for _, line in ipairs(store.lines) do
        if type(line) == "table" and type(line.cooldowns) == "table" then
            for _, row in ipairs(line.cooldowns) do
                local spellId = type(row) == "table" and positiveInteger(row.spellId) or nil
                local at = spellId and (only == nil or spellId == only) and tonumber(row.readyAt) or nil
                if at ~= nil and at == at and at < 2 ^ 53 then
                    out[spellId] = bound.stored(spellId, at, now)
                end
            end
        end
    end
    return out
end

-- What the walk itself did, counters and switches only, for the sweep in flight or the
-- last finished one. Read as BBB._introspect.ProfessionsSweepState by the suites and the
-- in-client checklist's /dump (`BBB` is never a global); /bbb probe reads ProfessionsState.
BBB._seams.ProfessionsSweepState = function()
    local sweep = activeSweep
    if sweep then
        local step = sweep.plan[sweep.index]
        return {
            active = true,
            family = step and step.family or nil,
            cursor = step and step.state and step.state.cursor or 1,
            turns = sweep.turns,
            restarts = sweep.restarts,
            rowsWalked = sweep.rowsWalked,
            rowsPerTurnMax = sweep.rowsPerTurnMax,
            view = nil,
            rowsPerTick = rowsPerTick(),
            budgetMs = workBudgetMs(),
            maxRestarts = maxSweepRestarts(),
        }
    end
    return {
        active = false,
        family = lastSweep.family,
        cursor = lastSweep.cursor or 1,
        turns = lastSweep.turns,
        restarts = lastSweep.restarts,
        rowsWalked = lastSweep.rowsWalked,
        rowsPerTurnMax = lastSweep.rowsPerTurnMax,
        view = lastSweep.view,
        rowsPerTick = rowsPerTick(),
        budgetMs = workBudgetMs(),
        maxRestarts = maxSweepRestarts(),
    }
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

--- The panel edges this collector observes, each registered separately and pcall'd
--- (RegisterEvent raises on an event the client does not publish). TRADE_SKILL_LIST_UPDATE
--- is the documented recipe-data signal; the close edges end a walk that spans frames,
--- keeping its rows additively. NEW_RECIPE_LEARNED is the one signal a learn gives on the
--- modern window, whose enumeration lists unlearnt recipes too and so does not grow.
local PROFESSION_EVENTS = {
    "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE",
    "CRAFT_SHOW", "CRAFT_UPDATE", "CRAFT_CLOSE", "NEW_RECIPE_LEARNED",
}

--- One fan-out listener, through Collectors' AddEventListener: a bare RegisterEvent would
--- replace whichever module already owned the event.
function BBB:InitProfessions()
    if type(self.AddEventListener) ~= "function" then return end
    for _, event in ipairs(PROFESSION_EVENTS) do
        pcall(self.AddEventListener, self, event, "OnProfessionsPanelEvent")
    end
end

-- How long a list update on the window the last sweep finished waits before it is walked
-- again: a craft, a filter or a search keystroke fires one without changing the recipe set,
-- and each walk reads every recipe. The wait ends in one trailing capture. A rank that
-- moved (a craft's skill-up), a list that grew or a learn (a recipe learnt with the window
-- open) is walked at once: the list is gone once the window closes, and a capture still
-- waiting then reads nothing.
BBB.PROFESSIONS_RELIST_SECONDS = BBB.PROFESSIONS_RELIST_SECONDS or 10

local relistArmed = false

-- Set by a learn and spent by the next list update, which is then walked at once too: the
-- client may answer the recipe as learnt only by that update.
local learntSinceUpdate = false

-- Whether a profession window names its line now, through CraftSchematics.lua's one reader.
local function windowShowing(self)
    local read = self.CraftOpenLine
    if type(read) ~= "function" then return false end
    local ok, line = pcall(read, self)
    return ok and line ~= nil
end

-- Whether the last sweep walked a window: one planned on a list not ready yet walked
-- nothing, and the list update that says it is ready is the walk itself. Without a walked
-- step there is no planned window either, so `sweepOnPlannedWindows` holds vacuously.
local function lastSweepWalked()
    if type(lastSweep.plan) ~= "table" then return false end
    for _, step in ipairs(lastSweep.plan) do
        if step.walk then return true end
    end
    return false
end

local function listGrew()
    local was = lastSweep.counts
    if type(was) ~= "table" then return false end
    for i, count in ipairs(planCounts(lastSweep.plan)) do
        if count and was[i] and count > was[i] then return true end
    end
    return false
end

-- Whether a list update is the window the last sweep just finished, unchanged in rank and
-- not grown, inside the wait; answers the wait left.
local function recentlySwept()
    local at = tonumber(lastSweep.finishedAt)
    local now = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
    if at == nil or now == nil or not lastSweepWalked() then return nil end
    local wait = BBB.StoredBound(BBB.PROFESSIONS_RELIST_SECONDS, 10)
    if now - at >= wait then return nil end
    if not sweepOnPlannedWindows({ plan = lastSweep.plan }) then return nil end
    if planRanks(lastSweep.plan) ~= lastSweep.ranks then return nil end
    if listGrew() then return nil end
    return wait - (now - at)
end

-- Whether the modern window is still rebuilding its list (a filter change), when Blizzard's
-- own frame yields to the list update that follows. Feature-detected.
local function dataSourceChanging()
    local changing = namespaceMember("C_TradeSkillUI", "IsDataSourceChanging")
    return changing ~= nil and ask(changing) == true
end

local function relistLater(self, delay, sawListUpdate)
    if relistArmed then return true end
    local armed = BBB.ClientAfter(delay, function()
        relistArmed = false
        -- A window closed or switched since is the close's and the show's to observe;
        -- a sweep that replaced the one this wait was armed for and walked nothing names
        -- no window to check.
        if activeSweep == nil and self:ProfessionsSyncAllowed() and lastSweepWalked()
            and sweepOnPlannedWindows({ plan = lastSweep.plan }) then
            self:CaptureProfessions({ sawListUpdate = sawListUpdate })
        end
    end)
    relistArmed = armed and true or false
    return relistArmed
end

-- ── The player's own casts ──────────────────────────────────────────────────
-- A cooldown recipe that raises no rank fires a list update the wait holds, and a window shut
-- inside the wait is never walked again: a cast is read for its recipe's cooldown as it is
-- cast, on each stored line holding the recipe and in the crafting menu's own reads. The
-- private frame hears the player alone, from a profession event until a cast finds no window and
-- none under way: a craft's own cast may take a minute and outlast its window.
local castFrame, castArmed = nil, false

local function noteCastCooldown(self, spellId)
    if foreignWindow(self) or not self:ProfessionsSyncAllowed() then return end
    local store = peekStore(self)
    if not store or not captureConfirmed(self, self:GetUploadRegionKey()) then return end
    local answered, now = pcall(self.ServerNow, self)
    if not answered or type(now) ~= "number" or now <= 0 then return end
    local key = ",s:" .. tostring(spellId) .. ","
    for _, line in ipairs(store.lines) do
        if type(line) == "table" and type(line.recipes) == "string"
            and ("," .. line.recipes .. ","):find(key, 1, true)
            and recordCooldown(line, now, spellId, nil) then
            line.truncated, store.truncated = true, true
        end
    end
end

local function onCast(frame, event, unit, _, spellId)
    if event ~= "UNIT_SPELLCAST_SUCCEEDED" or BBB.PlainValue(unit) ~= "player" then return end
    local id = positiveInteger(BBB.PlainValue(spellId))
    -- Cooldowns.lua (Retail and WoW Forever) keeps when the long ones end, the window shut or not.
    if id and callable(BBB.CooldownCast) then pcall(BBB.CooldownCast, BBB, id) end
    if not windowShowing(BBB) then
        local casting = BBB.ClientCall(rawget(_G, "UnitCastingInfo"), "player")
        if BBB.PlainValue(casting) ~= nil then return end
        if callable(frame.UnregisterEvent) then pcall(frame.UnregisterEvent, frame, event) end
        castArmed = false
        return
    end
    if not id or foreignWindow(BBB) then return end
    local function note()
        if callable(BBB.CraftRecipeCooldown) then pcall(BBB.CraftRecipeCooldown, BBB, id) end
        pcall(noteCastCooldown, BBB, id)
    end
    note()
    -- A client that starts the cooldown only after this event answers it a moment later.
    local read, left = pcall(BBB.ProfessionCooldownSeconds, BBB, id)
    if not (read and type(left) == "number" and left > GLOBAL_COOLDOWN_SECONDS) then
        BBB.ClientAfter(1, note)
    end
end

-- Where something reads a cast: the crafting menu (Retail and WoW Forever) or this lane.
local function armCastWatch(self)
    if castArmed or (BBB.FIRST_OPEN ~= true and not self:ProfessionsSyncAllowed()) then return end
    if castFrame == nil then
        local create = rawget(_G, "CreateFrame")
        if not callable(create) then return end
        local made, frame = pcall(create, "Frame")
        if not made or type(frame) ~= "table" or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", onCast)
        castFrame = frame
    end
    local registered = false
    if callable(castFrame.RegisterUnitEvent) then
        registered = pcall(castFrame.RegisterUnitEvent, castFrame, "UNIT_SPELLCAST_SUCCEEDED",
            "player")
    elseif callable(castFrame.RegisterEvent) then
        registered = pcall(castFrame.RegisterEvent, castFrame, "UNIT_SPELLCAST_SUCCEEDED")
    end
    castArmed = registered == true
end

--- A profession window said something: the crafting menu's index first, then this lane's
--- consented capture. A closed window ends the walk with what it has; a window showing
--- another line ends it and observes the new one; a list that moved or a learn restarts
--- it (bounded); a list update on the window just swept waits for one trailing capture;
--- a learn with no window showing is the next showing's; anything else on an idle client
--- is a fresh observation.
function BBB:OnProfessionsPanelEvent(event, ...)
    -- The in-game menu's index and the long cooldowns, whatever this lane's consent; contained.
    if type(self.CraftKnownCapture) == "function" then
        pcall(self.CraftKnownCapture, self, event, ...)
    end
    if callable(self.CooldownWindow) then
        pcall(self.CooldownWindow, self, event == "TRADE_SKILL_CLOSE" or event == "CRAFT_CLOSE")
    end
    if event ~= "TRADE_SKILL_CLOSE" and event ~= "CRAFT_CLOSE" then armCastWatch(self) end
    if not self:ProfessionsSyncAllowed() then return end
    if event == "TRADE_SKILL_CLOSE" or event == "CRAFT_CLOSE" then
        learntSinceUpdate = false
        closeSweep(activeSweep)
        return
    end
    local relist = event == "TRADE_SKILL_LIST_UPDATE" or event == "CRAFT_UPDATE"
    if event == "NEW_RECIPE_LEARNED" then
        if not windowShowing(self) then return end
        learntSinceUpdate = true
    end
    -- A profession switch is a show or list update with no close: the walk lands what it
    -- walked and the capture below plans the new window as its own line.
    if activeSweep and (foreignWindow(self) or not sweepOnPlannedWindows(activeSweep)) then
        closeSweep(activeSweep)
    end
    if activeSweep then
        if relist then learntSinceUpdate = false end
        noteListMoved(self)
        return
    end
    if event == "TRADE_SKILL_LIST_UPDATE" and dataSourceChanging() then return end
    if relist then
        local wait = not learntSinceUpdate and recentlySwept()
        learntSinceUpdate = false
        if wait and relistLater(self, wait, event == "TRADE_SKILL_LIST_UPDATE") then return end
    end
    self:CaptureProfessions({ sawListUpdate = event == "TRADE_SKILL_LIST_UPDATE" })
end

-- A nudge that met a list still being rebuilt asks again this long after, at most this many
-- times in a row: no event follows the rebuild on a window that fired none.
local NUDGE_RETRY_SECONDS, NUDGE_RETRIES = 0.5, 20
local nudgeArmed, nudgeRetries = false, 0

--- The profession overlay's nudge (CraftOverlay.lua CraftKnownNudge) for a window that
--- fires no event: a profession opened from WoW Forever's overview lists its recipes with
--- no TRADE_SKILL_* event. A walk in flight on the open window is left to finish; one
--- whose window moved is closed first. A list still being rebuilt (a profession clicked in
--- place names itself over the last one's recipes) is captured once it settles. Answers
--- whether a capture started.
function BBB:CaptureProfessionsNudged()
    armCastWatch(self)
    if callable(self.CooldownWindow) then pcall(self.CooldownWindow, self, false) end
    if not self:ProfessionsSyncAllowed() then return false end
    if activeSweep and (foreignWindow(self) or not sweepOnPlannedWindows(activeSweep)) then
        closeSweep(activeSweep)
    end
    if activeSweep then return false end
    if dataSourceChanging() then
        if nudgeArmed or nudgeRetries >= NUDGE_RETRIES then return false end
        nudgeRetries = nudgeRetries + 1
        nudgeArmed = BBB.ClientAfter(NUDGE_RETRY_SECONDS, function()
            nudgeArmed = false
            if windowShowing(self) then self:CaptureProfessionsNudged() end
        end) and true or false
        return false
    end
    nudgeRetries = 0
    return self:CaptureProfessions() == true
end
