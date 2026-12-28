-- Professions.lua: what this character can craft, read from the client and saved for the desktop
-- app to upload, only where the player consented. Loads on every edition. Before its window opens
-- the client answers an empty list, which is never stored: it would say the character knows
-- nothing.

local _, BBB = ...

-- ── Bounds, read at CALL time ───────────────────────────────────────────────
--
-- AppData.lua loads after this file and may override a cap, so each is read when it is used.
local SHIPPED_MAX_RECIPES = 2500
local SHIPPED_MAX_LINES = 24
-- One line can hold a whole profession, so it may take the character's full recipe count. The
-- desktop app holds all lines together to that count.
local SHIPPED_MAX_RECIPE_CHARS = SHIPPED_MAX_RECIPES * 8

-- The website accepts no more cooldown rows per line.
local SHIPPED_MAX_COOLDOWNS = 8

local SHIPPED_ROWS_PER_TICK = 10
local SHIPPED_WORK_BUDGET_MS = 2
local SHIPPED_MAX_SWEEP_RESTARTS = 3
local SHIPPED_MAX_IDS_PER_LINE = 4000

-- In bytes. The website allows 64 UTF-16 units, at most four UTF-8 bytes each.
local MAX_CHARACTER_BYTES = 256

-- In UTF-16 units, as the website counts; the desktop app drops a longer name. Bytes would refuse
-- Russian names, at two bytes a letter, too early.
local MAX_LINE_NAME_UNITS = 48

-- `s:` or `i:` and ten digits.
local MAX_RECIPE_KEY_BYTES = 12

local function boundedNumber(value, shipped)
    local n = BBB.StoredBound and BBB.StoredBound(value, shipped) or tonumber(value)
    if type(n) ~= "number" or n ~= n or n < 1 or n == math.huge then return shipped end
    return math.floor(n)
end

-- An override may lower a stored bound, never raise it: the saved-file budget counts on the shipped
-- value.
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

local function maxSlotChars()
    return storedBound(BBB.PROFESSIONS_MAX_SLOT_CHARS, SHIPPED_MAX_RECIPE_CHARS)
end

local function maxQtyChars()
    return storedBound(BBB.PROFESSIONS_MAX_QTY_CHARS, SHIPPED_MAX_RECIPE_CHARS * 2)
end

-- Zero is a legal setting here, which `boundedNumber` would refuse.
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

-- Bounds the ids walked, not the recipes stored: the modern list includes unlearnt recipes and
-- ignores filters.
local function maxWalkRows()
    return boundedNumber(BBB.PROFESSIONS_MAX_IDS_SCANNED_PER_LINE, SHIPPED_MAX_IDS_PER_LINE)
end

local function laneEnabled()
    return BBB.PROFESSIONS_UPLOAD_ENABLED ~= false
end

-- ── Consent ─────────────────────────────────────────────────────────────────

-- Whether the player consented to share professions. A policy that does not name it means no. So
-- does a missing collection generation: such a capture could be neither uploaded nor revoked.
function BBB:ProfessionsSyncAllowed()
    if not laneEnabled() then return false end
    local policy = self.appInfo
    if type(policy) ~= "table" then return false end
    if policy.professionsSyncEnabled ~= true then return false end
    if type(self.CollectionGeneration) ~= "function" then return false end
    local ok, generation = pcall(self.CollectionGeneration, self)
    return ok and generation ~= nil
end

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

-- UTF-16 units of a UTF-8 string (two for a four-byte character), as the desktop app and the
-- website count.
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

-- The name whole, or nil: a shortened name would be another profession. A second answer of true
-- means the client named a line the website cannot carry.
local function lineName(value)
    if type(value) ~= "string" or value == "" then return nil end
    if utf16Units(value) > MAX_LINE_NAME_UNITS or value:find("[%z|]") then
        return nil, true
    end
    return value
end

local function wireFlavorAndRegion(self)
    local resolve = self.UploadFlavorAndRegion
    if type(resolve) ~= "function" then return nil end
    local ok, flavor, region = pcall(resolve, self)
    if not ok then return nil end
    return flavor, region
end

local function wholeNumber(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n == math.huge or n < 0 or n ~= math.floor(n) then return nil end
    return n
end

local function positiveInteger(value)
    local n = wholeNumber(value)
    return n ~= nil and n > 0 and n or nil
end

-- ── Recipe keys ─────────────────────────────────────────────────────────────
--
-- `s:<spellId>`, else `i:<resultItemId>`. The reader's third kind, a localized name (`n:...`), must
-- never be uploaded.
local KEY_GRAMMAR = "^[si]:[1-9]%d*$"

local function travellingKey(row)
    if type(row) ~= "table" then return nil end
    if row.keyTier ~= "s" and row.keyTier ~= "i" then return nil end
    local key = row.key
    if type(key) ~= "string" or #key > MAX_RECIPE_KEY_BYTES then return nil end
    if not key:match(KEY_GRAMMAR) then return nil end
    return key
end

-- The same check for a key read back from disk: one bad key makes the website refuse the whole
-- line.
local function storedKey(key)
    if type(key) ~= "string" or #key > MAX_RECIPE_KEY_BYTES then return nil end
    if not key:match(KEY_GRAMMAR) then return nil end
    return key
end

-- Stored as comma-joined strings: `recipes` holds keys, `qty` holds `<key>:<n>`, and `slots` the
-- keys with a reagent slot that is not one fixed item.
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

-- Entries past the limit are dropped without setting `truncated`, which means that learnt recipes
-- are missing.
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
-- A read answers seconds left, or nil when it cannot say, never 0 for that. What is stored is the
-- time the cooldown ends, since a duration is only true when it was read.

-- Retail answers secret cooldown values while cooldowns are restricted, and comparing one raises.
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

-- The longest a global cooldown runs. No recipe's own is that short, and some clients do not flag
-- it.
local GLOBAL_COOLDOWN_SECONDS = 1.5

-- In seconds. The client's clock wraps at 32 bits of milliseconds, so a cooldown begun before the
-- computer was last started can read 49 days and 17 hours too long. That excess is taken off; an
-- answer still longer than the cooldown can run is refused.
local bound = { WRAP = 2 ^ 32 / 1000, SLACK = 60, UNKNOWN = 31 * 86400,
    longest = setmetatable({}, { __mode = "k" }) }

--- `seconds` left of a cooldown that runs at most `most`, corrected for the wrap, or nil.
function BBB.SoundCooldown(seconds, most)
    if seconds <= most + bound.SLACK then return seconds end
    local left = seconds - bound.WRAP
    if left > 0 and left <= most + bound.SLACK then return left end
    return nil
end

function bound.ofLine(line)
    local most = bound.longest[line]
    if most == nil then
        most = 0
        for _, recipe in ipairs(line.recipes) do most = math.max(most, recipe.cooldown or 0) end
        bound.longest[line] = most
    end
    return most
end

--- Answers the recipe's own cooldown in seconds (0 for none), its line's id, and the most a reading
--- of it may say: the line's longest, because on WoW Forever recipes may share one timer
--- (transmutes). Outside the shipped book it answers the client's base cooldown alone; nil where
--- neither knows one.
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

function bound.of(recipeID)
    local _, _, most = BBB:ProfessionCooldownLength(recipeID)
    return most ~= nil and most > 0 and most or bound.UNKNOWN
end

-- An older version may have stored the end too late: it is corrected, or nil where it cannot be.
function bound.stored(recipeID, readyAt, now)
    if now == nil or readyAt <= now then return readyAt end
    local left = BBB.SoundCooldown(readyAt - now, bound.of(recipeID))
    return left ~= nil and math.floor(now + left) or nil
end

-- An inactive cooldown, or only the global one, counts as none left.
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
    -- Once one read says that a cooldown runs but not for how long, a later read's "none left" is
    -- not believed either.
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
    -- Nil is the client's answer for a recipe that a read does not track, so each read falls
    -- through to the next. A recipe with a charge left is not on cooldown.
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
    -- `C_Spell` answers a table, the older global four values.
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
        -- Answers start, duration, enabled, modRate.
        local ok, start, duration = pcall(spell, recipeID)
        if ok then
            return sound(type(start) ~= "nil", spellRemaining(start, duration, nil, nil))
        end
    end
    return nil
end

--- Seconds left on the cooldown of recipe `recipeID`, or of row `index` in the older profession
--- window; 0 for none, nil where no read answers. Stores nothing, so it needs no consent.
function BBB:ProfessionCooldownSeconds(recipeID, index)
    recipeID, index = positiveInteger(recipeID), positiveInteger(index)
    if recipeID == nil and index == nil then return nil end
    return cooldownSeconds(recipeID, index)
end

-- Corrects cooldowns an older version stored too long: a walk that finds none running never touches
-- the row.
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

--- Answers true when a readable cooldown was dropped for lack of room.
local function recordCooldown(line, now, recipeID, index)
    local spellID = positiveInteger(recipeID)
    if not spellID then return false end
    local seconds = cooldownSeconds(recipeID, index)
    if seconds == nil or seconds ~= seconds or seconds <= GLOBAL_COOLDOWN_SECONDS
        or seconds == math.huge then
        return false
    end
    line.cooldowns = line.cooldowns or {}
    -- Before the cap, so a cooldown already stored is never counted as dropped.
    for _, row in ipairs(line.cooldowns) do
        if row.spellId == spellID then
            row.readyAt = math.floor(now + seconds)
            return false
        end
    end
    if #line.cooldowns >= maxCooldowns() then
        -- One that is over gives way.
        for i = #line.cooldowns, 1, -1 do
            local row = line.cooldowns[i]
            if type(row) ~= "table" or (tonumber(row.readyAt) or 0) <= now then
                table.remove(line.cooldowns, i)
            end
        end
        -- Reported, so the website does not take a cut list for a complete one.
        if #line.cooldowns >= maxCooldowns() then return true end
    end
    line.cooldowns[#line.cooldowns + 1] =
        { spellId = spellID, readyAt = math.floor(now + seconds) }
    return false
end

-- ── The store ───────────────────────────────────────────────────────────────

--- Never creates or resets the store. A corrupt one reads as absent, since a raise inside an OnShow
--- takes the window down.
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

--- Reset when the generation changes: only rows of the current one can be uploaded.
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
-- Game version and region use the website's own codes, not the addon's market key, which the
-- website refuses here on Retail, Era and SoD. Nil when any part but the faction cannot be read.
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
        regionCertain = self:RegionCertain(),
        normalizedRealm = normalizedRealm,
        realm = normalizedRealm,
        gameVersion = gameVersion,
    }
    -- For display only, so an unreadable name falls back to the normalized one.
    if type(self.GetRealmDisplayName) == "function" then
        local answered, display = pcall(self.GetRealmDisplayName, self)
        if answered and type(display) == "string" and display ~= "" then
            id.realm = display
        end
    end
    -- The desktop app drops a record whose faction it does not know, so an unread one is left out.
    local faction = self:GetUploadFaction()
    if faction then id.faction = faction end
    return id
end

-- ── The WoW Forever ruleset ─────────────────────────────────────────────────
--
-- A missing `ConfirmRulesetKey` confirms; one that raises does not.
local function rulesetConfirms(self, key)
    local confirm = self.ConfirmRulesetKey
    if type(confirm) ~= "function" then return true end
    local ok, confirmed = pcall(confirm, self, key)
    return ok and confirmed == true
end

-- Asked before anything is written, for the identity already stored and for the one about to be:
-- the client may report a realm as Hardcore only after an earlier reading said otherwise.
local function captureConfirmed(self, region)
    local store = peekStore(self)
    local held = store and store.identity
    if type(held) == "table" and held.gameVersion == "forever"
        and not rulesetConfirms(self, BBB.ForeverRegionKey(held.region, held.normalizedRealm)) then
        return false
    end
    return rulesetConfirms(self, region)
end

local function releaseOnRefusal(self)
    local release = self.ReleaseRulesetProfessionsIdentity
    if type(release) == "function" then pcall(release, self) end
end

-- ── Line rows ───────────────────────────────────────────────────────────────

-- Matched on the client's id, else on source and name. A window without an id takes the listed line
-- of the same name: MoP Classic lists its professions with ids but opens them in the older window,
-- which gives only a name.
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

-- No id and no name means no line: the desktop app drops a nameless one, and the website refuses a
-- store left with none.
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

-- Zero is a rank too: an expansion learnt and never used. It never takes the place of one read
-- elsewhere, since WoW Forever's window may answer 0 of 0 for a profession whose rank the game lists.
local function setRank(line, rank, maxRank)
    if rank ~= nil and (rank > 0 or line.rank == nil) then line.rank = rank end
    if maxRank ~= nil and (maxRank > 0 or line.maxRank == nil) then line.maxRank = maxRank end
end

-- ── The enumeration (`linesKnown`) ──────────────────────────────────────────
--
-- The professions the client says the character has, so the website can tell one never opened from
-- one not learnt. Nil when the client does not say.
local function enumeratedLines()
    local list = callable(rawget(_G, "GetProfessions"))
    if not list then return nil end
    local slots = { pcall(list) }
    if not slots[1] then return nil end
    -- An empty primary slot can come before a learnt secondary profession, so all seven of WoW Forever, which
    -- has the most, are read.
    local indexes = {}
    for slot = 2, 8 do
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
                row.rank = wholeNumber(rank)
                row.maxRank = wholeNumber(maxRank)
                row.id = positiveInteger(skillLine)
            end
        end
        rows[#rows + 1] = row
    end
    return rows
end

-- Whether the saved line `child` really belongs to the listed line `parent`. It may have been saved
-- a whole session before the client first listed the parent.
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

-- An earlier build could store a child's line beside its parent's. Once the parent was read whole,
-- no earlier than the child, the child's line only keeps a second row alive on the website.
local function dropReadChildren(store, parent, row)
    if store.identity.gameVersion ~= "forever" or parent.view ~= "unfiltered"
        or parent.truncated or parent.unreadable or type(parent.observedAt) ~= "number" then
        return
    end
    for i = #store.lines, 1, -1 do
        local line = store.lines[i]
        if line ~= parent and line.source == "modern" and line.name == row.name
            and (tonumber(line.observedAt) or 0) <= parent.observedAt
            and confirmedChild(line, row) then
            table.remove(store.lines, i)
        end
    end
end

-- The profession of an expansion's line that an older version stored without it, as the client says; nil for a
-- line that goes by a profession's own name.
local function olderParent(line)
    local lookup = line.parent == nil and line.source == "modern" and line.id ~= nil
        and namespaceMember("C_TradeSkillUI", "GetProfessionInfoBySkillLineID") or nil
    local info = lookup and ask(lookup, line.id) or nil
    if type(info) ~= "table" then return nil end
    local ok, id, name = pcall(function() return info.parentProfessionID, info.parentProfessionName end)
    id, name = ok and positiveInteger(id) or nil, ok and lineName(name) or nil
    return id ~= line.id and name ~= nil and name ~= line.name and id or nil
end

-- A profession the client once listed (`held`) and lists no more was dropped, and its expansions with
-- it. One it never listed stays (Runeforging has no slot), and a list with a slot it does not name
-- says nothing.
local function dropUnlisted(store, rows)
    local listed, gone = {}, {}
    for _, row in ipairs(rows) do
        if row.id == nil or row.name == nil then return end
        listed[row.id], listed[row.name] = true, true
    end
    for i = #store.lines, 1, -1 do
        local line = store.lines[i]
        if line.held == true and not listed[line.id] and not listed[line.name] then
            gone[line.id or line.name] = true
            table.remove(store.lines, i)
        end
    end
    for i = #store.lines, 1, -1 do
        local line = store.lines[i]
        local older = not (listed[line.id] or listed[line.name]) and olderParent(line) or nil
        if gone[line.parent] or older ~= nil and not listed[older] then table.remove(store.lines, i) end
    end
end

local function ensureEnumeratedLine(store, row)
    local held = row.id and row.name and findLine(store, "modern", row.id, nil)
    if held then
        dropReadChildren(store, held, row)
    elseif row.id and row.name then
        -- The older window may have stored this line before the client listed it; it takes the id
        -- now.
        local legacy = findLine(store, "legacy", nil, row.name)
        if legacy and legacy.id == nil and legacy.source == "legacy" then legacy.id = row.id end
        local saved = store.identity.gameVersion == "forever"
            and findLine(store, "modern", nil, row.name) or nil
        if saved and saved.source == "modern" then
            if saved.id == nil then
                -- A window that named no id left only the name, which is the listed line's.
                saved.id = row.id
            elseif confirmedChild(saved, row) then
                -- Kept under the id the website already has: a second id would show the profession
                -- twice there.
                return saved
            else
                -- Another line has this name and is not known to be its child: keep what is stored
                -- and mark the set incomplete.
                store.truncated = true
                return nil
            end
        end
    end
    return ensureLine(store, "modern", row.id, row.name)
end

-- ── The read seam ───────────────────────────────────────────────────────────
--
-- Every row comes from CraftSchematics.lua, so there is one answer to what a window holds. That
-- file loads later, so it is looked up when called.

local function readerAvailable(self)
    return type(self.CaptureCraftSchematics) == "function"
        and type(self.CraftReadFamily) == "function"
end

-- A linked profession, a guild view or a crafting order shows another player's recipes in the same
-- window. A check that raises counts as another player's.
local function foreignWindow(self)
    local read = self.CraftForeignWindow
    if type(read) ~= "function" then return false end
    local ok, foreign = pcall(read, self)
    return not ok or foreign == true
end

-- The reasons an index gave no row. The reader's other refusals concern rows already counted in
-- `read`.
local UNPRODUCED_REASONS =
    { "header", "unlearnt", "unreadableLearned", "unreadable", "elsewhere" }

-- Indexes this read covered; fewer than asked for means the end of the list. Adding the reader's
-- other refusals would count rows twice, and a short set could then replace a complete one.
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
-- The older window shows the player's own filters, which the addon never changes, so a narrowed
-- walk may only add to a line. An unreadable filter makes the view `unknown`. Index 0 of the slot
-- and sub-class filters is "All", and the item-level range is 0, 0 while unset. A client without a
-- toggle or the level filter has it off.
local FILTER_READS = {
    { name = "GetTradeSkillItemNameFilter", kind = "text" },
    { name = "GetTradeSkillInvSlotFilter", kind = "all", index = 0 },
    { name = "GetTradeSkillSubClassFilter", kind = "all", index = 0 },
    { name = "GetTradeSkillItemLevelFilter", kind = "range" },
    { name = "GetOnlyShowMakeable", kind = "toggle" },
    { name = "GetOnlyShowSkillUps", kind = "toggle" },
}

-- `none` (narrows nothing), `set`, or nil where the client cannot say.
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

-- Compared at the start and end of a walk, so a line read under two views is not labelled with the
-- first.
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
    -- Folding a header mid-walk shows in the row count alone.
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

--- Shared with CraftQueue.lua, so both walks follow one rule for when a list may be replaced.
function BBB:ProfessionsLegacyViewSample()
    return legacySample()
end

-- ── A modern list a frame behind its window ─────────────────────────────────
--
-- The window names a newly clicked profession before its list changes, and nothing may say so. So a
-- list that still starts with the recipes last read under another profession, or in another player's
-- book, is waited for, and one that starts otherwise after its walk is walked again. CraftQueue.lua's
-- walk of the same list follows the same rule.
local heads = { owner = {}, of = {} }

local function openProfession(self)
    if type(self.CraftOpenLine) ~= "function" then return nil end
    local ok, line = pcall(self.CraftOpenLine, self)
    return ok and line or nil
end

function heads.read() return ask(BBB.CraftListHead, BBB) end

-- Files the list's start under `owner`, a profession's name, or false for another player's book, which
-- takes none of this character's.
function heads.file(owner)
    local head, before = heads.read(), heads.of[owner]
    if head == nil or owner == nil or (owner == false and heads.owner[head]) then return nil end
    if heads.owner[before] == owner then heads.owner[before] = nil end
    heads.of[owner], heads.owner[head] = head, owner
    return head
end

function heads.behind(self)
    local owner = heads.owner[heads.read()]
    return owner ~= nil and owner ~= openProfession(self)
end

-- ── The paced sweep ─────────────────────────────────────────────────────────
--
-- A row of the older window costs a dozen client calls or more, so the walk is spread over frames.
-- A new walk replaces the one in flight, whose rows are kept as additions.
local activeSweep = nil
local lastSweep = { turns = 0, restarts = 0, rowsWalked = 0, rowsPerTurnMax = 0,
    cursor = 1, family = nil, view = nil }

local runTurn, scheduleTurn

-- Defined further down, beside the window reads they use.
local onPlannedWindow, planRanks, planCounts

local function newFamilyState()
    return { cursor = 1, keys = {}, seen = {}, qty = {}, unpinned = {},
        unlearnt = 0, truncated = false, ended = false, unreadable = nil, short = false,
        first = nil, last = nil, startSample = nil, endSample = nil,
        collapsed = false }
end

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
        -- Set on the walk, because `writeLine` rewrites the line's own flag from it.
    local dropped = recordCooldown(step.line, sweep.now,
        positiveInteger(row.recipeID), row.index)
    if dropped then state.truncated = true end
end

local function viewFor(step)
    local state = step.state
    if state.cursor <= 1 then return "unknown" end
    if step.family == "craft" then
        -- The Craft API reports no filter, so a craft line only grows.
        return "unknown"
    end
    if step.family == "modern" then
        -- No filter narrows this list, but the list itself can change during the walk, and the walk can
        -- end before the list or meet a recipe it cannot read (`short`), known all the same.
        if state.short or state.unreadable ~= nil
            or (state.first ~= nil and state.last ~= nil and state.first ~= state.last) then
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

-- Only an `unfiltered` walk may remove a recipe; any other view only adds.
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
    -- Left out where nobody counted: the older windows list no unlearnt recipe.
    line.unlearntSkipped = (state.unlearnt > 0 or (step.family == "modern" and view == "unfiltered"))
        and state.unlearnt or nil
    line.unreadable = state.unreadable
    line.observedAt = sweep.now
end

-- ── The Beast Training heal ─────────────────────────────────────────────────
--
-- An older version stored a hunter's Beast Training as a profession and added its abilities to the
-- Enchanting line. When the client shows that window, the line it names is dropped and every key it
-- lists comes off the craft lines.

-- Answers the string without the refused keys, whether any came off, and how many tokens stay.
-- `keyOf` reads a token's key.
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

local function dropKeys(line, refused)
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
        if #line.cooldowns == 0 then line.cooldowns = nil end
    end
end

local function stripRefusedKeys(store, keys)
    if type(store) ~= "table" or type(store.lines) ~= "table" then return end
    local refused, any = {}, false
    for _, key in ipairs(keys) do
        refused[key] = true
        any = true
    end
    if not any then return end
    for _, line in ipairs(store.lines) do
        if type(line) == "table" and line.source == "craft" then dropKeys(line, refused) end
    end
end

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
        stripRefusedKeys(sweep.store, state.keys)
    elseif line then
        if state.cursor > 1 or #state.keys > 0 then
            writeLine(sweep, step, forcedView or viewFor(step))
            sweep.view = line.view
        else
            -- Nothing was walked, so the line stays marked as never read, not as an empty recipe
            -- book.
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
    local head = nil
    for _, step in ipairs(sweep.plan) do head = head or step.state.head end
    lastSweep = { turns = sweep.turns, restarts = sweep.restarts,
        rowsWalked = sweep.rowsWalked, rowsPerTurnMax = sweep.rowsPerTurnMax,
        cursor = 1, family = sweep.family, view = sweep.view,
        plan = sweep.plan, finishedAt = BBB.ClientCall(rawget(_G, "GetTime")),
        ranks = planRanks(sweep.plan), counts = planCounts(sweep.plan), head = head }
    if head ~= nil then heads.look(sweep.owner, head) end
end

-- For a changed ruleset: throws the rest of the walk away, where `closeSweep` keeps it.
local function abandonSweep(sweep)
    if not sweep or activeSweep ~= sweep then return false end
    activeSweep = nil
    lastSweep = { turns = sweep.turns, restarts = sweep.restarts,
        rowsWalked = sweep.rowsWalked, rowsPerTurnMax = sweep.rowsPerTurnMax,
        cursor = 1, family = sweep.family, view = nil }
    return true
end

-- The client's ruleset answer can change during a walk with no event, so it is asked before every
-- write.
local function sweepConfirmed(sweep)
    if rulesetConfirms(sweep.owner, sweep.region) then return true end
    releaseOnRefusal(sweep.owner)
    abandonSweep(sweep)
    return false
end

-- Keeps the walked rows as additions: a half-walked line may never replace a whole one.
local function closeSweep(sweep)
    if not sweep or activeSweep ~= sweep then return false end
    if not sweepConfirmed(sweep) then return false end
    while sweep.index <= #sweep.plan do
        finishFamily(sweep, sweep.plan[sweep.index], "unknown")
    end
    finishSweep(sweep)
    return true
end

-- The desktop app uploads the store under its identity, so on a realm the client now reports as
-- Hardcore the recipes would be filed as a normal WoW Forever character's, and after Korea and
-- Taiwan were told apart as the other region's. A store with no identity is not uploaded; the next
-- capture sets one. An answer that fails reads as a normal realm, so a Hardcore identity goes only
-- once another realm is named.
function BBB:ReleaseRulesetProfessionsIdentity()
    if type(self.RulesetAgrees) ~= "function" then return end
    if activeSweep ~= nil and not self:RulesetAgrees(activeSweep.region) then
        abandonSweep(activeSweep)
    end
    local store = peekStore(self)
    local held = store and store.identity
    if type(held) == "table" and held.gameVersion == "forever"
        and not self:RulesetAgrees(BBB.ForeverRegionKey(held.region, held.normalizedRealm))
        and (self:GetUploadRealmName() ~= nil or not BBB.IsHardcoreRealm(held.normalizedRealm)) then
        store.identity = nil
    end
end

-- Answers how many rows of `allowance` it used.
local function readWindow(sweep, step, allowance)
    local state = step.state
    local remaining = maxWalkRows() - (state.cursor - 1)
    if remaining <= 0 then
        -- The walk limit ended this line early, so recipes may be missing.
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

    if step.family == "modern" and state.cursor == 1 then
        state.head = heads.file(openProfession(sweep.owner))
    end

    local ok, result = pcall(sweep.owner.CaptureCraftSchematics, sweep.owner, {
        family = step.family, limit = window, startIndex = state.cursor,
        line = step.expansion, sawListUpdate = sweep.sawListUpdate })
    if not ok or type(result) ~= "table" then
        state.ended, state.short = true, true
        return 0
    end

    if result.diagnostic == "modern_learned_unreadable" then
        state.unreadable = "learned"
    end
    -- A modern client that cannot say what is learnt is answered by another family, which has its
    -- own step.
    if result.family ~= step.family then
        state.ended, state.short = true, true
        return 0
    end

    local skipped = type(result.skipped) == "table" and result.skipped or {}
    state.unlearnt = state.unlearnt + (tonumber(skipped.unlearnt) or 0)
    if (tonumber(skipped.unreadableLearned) or 0) > 0 then
        state.unreadable = "learned"
    end
    if (tonumber(skipped.unreadable) or 0) > 0 then state.short = true end
    for _, row in ipairs(result.rows or {}) do acceptRow(sweep, step, row) end

    local enumerated = type(result.detail) == "table" and result.detail.enumerated or nil
    if state.first == nil then state.first = enumerated end
    state.last = enumerated

    -- A folded header hides recipes and no filter read reports it, so this walk may only add.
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

-- The row limit holds even where the client has no profiling clock.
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
            -- Switching professions fires no close, and the next read would put the new window's
            -- recipes on this line. So the window is checked before every read.
            if foreignWindow(sweep.owner) or not onPlannedWindow(step) then
                moved = true
                break
            end
            -- Each turn reads at least once, or a slow clock would reschedule it forever.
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
        -- No timer: finish here, in a loop, because `runTurn` calls back and would nest a frame per
        -- turn.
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
-- A modern client still has the older globals, so a family is walked only while it answers. One
-- that is present but shut still gets its line, so "never opened" differs from "knows nothing".

-- Answers id, name, rank, max rank, parent id, parent name. The child read names the line the
-- window shows. The website requires the rank pair.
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
                name = lineName(name)
                if id or name then
                    return id, name, wholeNumber(rank), wholeNumber(maxRank),
                        positiveInteger(parentId), (lineName(parentName))
                end
            end
        end
    end
    return nil
end

-- WoW Forever's window shows a child line under its parent's name while `GetProfessions` lists the
-- parent, and the website keeps one line per name. So a child named like its parent is stored on
-- the parent's line. Retail's children carry their expansion's name and keep their own.
local function lineIdForWindow(store, id, name, parentId, parentName)
    if id == nil or name == nil then return id end
    if parentId == nil or parentId == id then return id end
    if parentName ~= nil and parentName ~= name then return id end
    local parent = findLine(store, "modern", parentId, nil)
    if not parent or parent.name ~= name then return id end
    -- The child was stored before its parent was listed. It holds the recipes, under the id the
    -- website knows, so the parent's empty line is dropped.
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

-- What `GetTradeSkillLine` answers while no window is open.
local UNKNOWN_LINE = "UNKNOWN"

-- Name, rank, max rank, and true where the client named a line the website cannot carry.
local function lineTriple(lineOf)
    if not lineOf then return nil, nil, nil end
    local ok, name, rank, maxRank = pcall(lineOf)
    if not ok or name == UNKNOWN_LINE then return nil, nil, nil end
    local carried, uncarried = lineName(name)
    return carried, wholeNumber(rank), wholeNumber(maxRank), uncarried
end

-- Row indexes restart in each profession, so only the name tells two apart.
local function legacyLineIdentity()
    return lineTriple(callable(rawget(_G, "GetTradeSkillLine")))
end

local function craftLineIdentity()
    return lineTriple(callable(rawget(_G, "GetCraftDisplaySkillLine")))
end

-- The oldest clients show a hunter's Beast Training in the same window, and only Enchanting holds
-- recipes. No answer counts as not Enchanting.
local function craftWindowIsEnchanting()
    local answer = ask(callable(rawget(_G, "CraftIsEnchanting")))
    return answer == true or answer == 1
end

-- Whether the client says outright that this is not Enchanting, which the heal needs before it
-- deletes: a missing or raising check says nothing. Older clients answer 1 or nil, later ones a
-- boolean.
local function craftWindowRefused()
    local read = callable(rawget(_G, "CraftIsEnchanting"))
    if not read then return false end
    local ok, answer = pcall(read)
    return ok and answer ~= true and answer ~= 1
end

-- Names the window a step reads, to notice a switch that fired no close. The rank is left out,
-- since a craft can raise it.
local function windowToken(family)
    if family == "modern" then
        local id, name = modernLineIdentity()
        return "modern:" .. tostring(id) .. ":" .. tostring(name)
    end
    if family == "legacy" then return "legacy:" .. tostring((legacyLineIdentity())) end
    if family == "craft" then
        -- Beast Training in the same window counts as another window.
        if not craftWindowIsEnchanting() then return "craft!" end
        return "craft:" .. tostring((craftLineIdentity()))
    end
    return nil
end

onPlannedWindow = function(step)
    return windowToken(step.family) == step.window
end

-- A craft that raises the skill changes this; a filter or a search does not.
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

-- The rows listed per step, only where a longer list means a newly learnt recipe: an unfiltered
-- older window and a craft window. False elsewhere.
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

-- Families already walked count too: a window that changed ends the whole walk.
local function sweepOnPlannedWindows(sweep)
    for _, step in ipairs(sweep.plan) do
        if step.walk and not onPlannedWindow(step) then return false end
    end
    return true
end

-- ── The expansions of a Retail profession ───────────────────────────────────
--
-- Each has a line with a name of its own, while the client's list holds the recipes of them all.
-- `line.parent` is the profession's id, and says that the line holds its own recipes alone.

-- An older version filed the whole list under every expansion looked at. While the profession's window
-- is open the client can place its recipes, so each of its lines keeps its own then, the one shown before
-- its walk, which only adds to it where it is cut short.
local function sortOldExpansions(store, shown, parent)
    local belongs = namespaceMember("C_TradeSkillUI", "IsRecipeInSkillLine")
    if not belongs then return end
    for _, line in ipairs(store.lines) do
        if line.source == "modern" and line.parent == nil and line.id ~= parent.id
            and (line.id == shown or confirmedChild(line, parent)) then
            local keys, others, placed = splitKeys(line.recipes), {}, false
            for _, key in ipairs(keys) do
                local id = tonumber(key:match("^s:(%d+)$"))
                local here = id and BBB.PlainValue(ask(belongs, id, line.id))
                if here == true then placed = true end
                if here == false then others[key] = true end
            end
            -- A client that places none of them there may not know the line, so it is left as it is, but it
            -- does know the one it shows.
            if placed or #keys == 0 or line.id == shown then
                dropKeys(line, others)
                line.parent, line.unlearntSkipped = parent.id, nil
            end
        end
    end
end

-- The line of the open modern window, and the id of the expansion it is. No line for one the character
-- never learnt: the window's menu offers those too, at 0 of 0.
local function modernWindowLine(store)
    local id, name, rank, maxRank, parentId, parentName = modernLineIdentity()
    local expansion = id ~= nil and name ~= nil and parentId ~= nil and parentId ~= id
        and parentName ~= nil and parentName ~= name
    if expansion then
        sortOldExpansions(store, id, { id = parentId, name = parentName })
        if rank == 0 and maxRank == 0 then return nil end
    end
    local lineId = lineIdForWindow(store, id, name, parentId, parentName)
    local line = ensureLine(store, "modern", lineId, name)
    if line == nil then return nil end
    -- On its parent's line the parent's own rank stands; the child's only fills a gap.
    if lineId == id or line.rank == nil then setRank(line, rank, maxRank) end
    if expansion then line.parent = parentId end
    return line, expansion and id or nil
end

local function planFamilies(self, store, sawListUpdate)
    local plan = {}
    if not readerAvailable(self) then return plan end
    local detail = {}
    local ok, _, answered = pcall(self.CraftReadFamily, self,
        { sawListUpdate = sawListUpdate })
    if ok and type(answered) == "table" then detail = answered end

    if detail.modernPresent then
        local line, expansion = modernWindowLine(store)
        if line then
            if detail.diagnostic == "modern_learned_unreadable" then
                -- Listed, but the client will not say what is learnt: recorded, so the line does
                -- not look empty.
                line.unreadable = "learned"
            end
            plan[#plan + 1] = { family = "modern", line = line, expansion = expansion,
                walk = detail.modernLive and true or false, state = newFamilyState(),
                window = windowToken("modern") }
        end
    end

    -- A name the website cannot carry writes no line: a nameless one would match any line without
    -- an id.
    if detail.legacyLive then
        local name, rank, maxRank, uncarried = legacyLineIdentity()
        if uncarried then store.truncated = true end
        -- Another family may already be walking this line.
        local existing = not uncarried and findLine(store, "legacy", nil, name) or nil
        local walked = false
        for _, step in ipairs(plan) do
            if existing ~= nil and step.line == existing and step.walk then walked = true end
        end
        local line = not walked and not uncarried and ensureLine(store, "legacy", nil, name)
            or nil
        if line then
            setRank(line, rank, maxRank)
            plan[#plan + 1] = { family = "legacy", line = line, walk = true,
                state = newFamilyState(), window = windowToken("legacy") }
        end
    end

    if detail.craftLive and craftWindowIsEnchanting() then
        local name, rank, maxRank, uncarried = craftLineIdentity()
        if uncarried then store.truncated = true end
        local line = not uncarried and ensureLine(store, "craft", nil, name) or nil
        if line then
            setRank(line, rank, maxRank)
            plan[#plan + 1] = { family = "craft", line = line, walk = true,
                state = newFamilyState(), window = windowToken("craft") }
        end
    elseif detail.craftLive and craftWindowRefused() then
        dropRefusedCraftLine(store, (craftLineIdentity()))
        plan[#plan + 1] = { family = "craft", line = nil, walk = true, heal = true,
            state = newFamilyState(), window = windowToken("craft") }
    end
    return plan, detail
end

-- Whether the client has any crafting API, its window open or shut. Taking a shut window for no API
-- would delete a filled store.
local function craftingApiPresent(detail)
    if type(detail) == "table" and detail.modernPresent then return true end
    if callable(rawget(_G, "GetNumTradeSkills")) then return true end
    if callable(rawget(_G, "GetNumCrafts")) then return true end
    return false
end

-- Tells the website why a localized name matched nothing in its English catalogue.
local function clientLocale()
    local get = callable(rawget(_G, "GetLocale"))
    if not get then return nil end
    local value = ask(get)
    if type(value) ~= "string" or value == "" or #value > 5 then return nil end
    return value
end

-- ── The capture pass ────────────────────────────────────────────────────────

-- Never raises. The first turn runs at once; a long list goes on over later frames. Answers whether
-- it captured.
function BBB:CaptureProfessions(hint)
    if not self:ProfessionsSyncAllowed() then return false end
    local ok, generation = pcall(self.CollectionGeneration, self)
    if not ok or generation == nil then return false end

    if foreignWindow(self) then return false end

    -- The website orders these rows by the server clock, so without it nothing is captured.
    local answered, now = pcall(self.ServerNow, self)
    if not answered or type(now) ~= "number" or now <= 0 then return false end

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
    -- Cleared for each capture, or one cut would mark the recipes incomplete until the next
    -- generation.
    store.truncated = nil

    -- The desktop app drops a line with neither id nor name, or with no rank, and would call the set
    -- incomplete at every upload. An older version stored an expansion never learnt without one.
    for i = #store.lines, 1, -1 do
        local line = store.lines[i]
        if type(line) ~= "table" or (line.id == nil and line.name == nil)
            or (line.source == "modern" and line.rank == nil) then
            table.remove(store.lines, i)
        else
            bound.heal(line, now)
        end
    end

    -- The client's list first, so a profession never opened still has a line, with no `observedAt`.
    local enumerated = enumeratedLines()
    if enumerated then
        store.linesKnown = #enumerated
        dropUnlisted(store, enumerated)
        for _, row in ipairs(enumerated) do
            local line = ensureEnumeratedLine(store, row)
            if line then
                setRank(line, row.rank, row.maxRank)
                line.held = true
            end
        end
    else
        store.linesKnown = nil
    end

    local sawListUpdate = type(hint) == "table" and hint.sawListUpdate and true or false
    local plan, detail = planFamilies(self, store, sawListUpdate)

    if (#plan == 0 and not craftingApiPresent(detail) and store.linesKnown == nil)
        or #store.lines == 0 then
        -- No store rather than an empty one, which the website refuses whole.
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

-- The list changed under the walk, so what was walked is stale: start the window again, a limited
-- number of times.
local function noteListMoved(self)
    local sweep = activeSweep
    if not sweep then return false end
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

-- Counts and switches only, for /bbb probe. Never creates the store.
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

-- `{ [spellId] = readyAt }` on the server clock, for every recipe or for `only` alone. Never
-- creates the store.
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

-- Counters of the walk in flight or the last one, for the tests and /dump.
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

--- Registered one by one, since an event the client does not know raises. `NEW_RECIPE_LEARNED` is
--- the only sign of a learnt recipe on the modern window, whose list holds unlearnt ones too.
local PROFESSION_EVENTS = {
    "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE",
    "CRAFT_SHOW", "CRAFT_UPDATE", "CRAFT_CLOSE", "NEW_RECIPE_LEARNED",
}

--- `RegisterEvent` would replace the module that already owns the event.
function BBB:InitProfessions()
    if type(self.AddEventListener) ~= "function" then return end
    for _, event in ipairs(PROFESSION_EVENTS) do
        pcall(self.AddEventListener, self, event, "OnProfessionsPanelEvent")
    end
end

-- Seconds before an updated list is walked again: a craft, a filter or a search key fires an update
-- without changing the recipes, and a walk reads them all. A changed rank, a longer list or a
-- learnt recipe is walked at once, since the list is gone when the window closes.
BBB.PROFESSIONS_RELIST_SECONDS = BBB.PROFESSIONS_RELIST_SECONDS or 10

local relistArmed = false

-- Set by a learnt recipe and cleared by the next list update, which may be the first to show it as
-- learnt.
local learntSinceUpdate = false

local function windowShowing(self) return openProfession(self) ~= nil end

-- A walk planned on a list not ready yet read nothing, and the update that says it is ready must
-- not wait.
local function lastSweepWalked()
    if type(lastSweep.plan) ~= "table" then return false end
    for _, step in ipairs(lastSweep.plan) do
        if step.walk then return true end
    end
    return false
end

-- Whether the list starts otherwise than the one last walked.
local function listChanged()
    local head = lastSweep.head ~= nil and heads.read() or nil
    return head ~= nil and head ~= lastSweep.head
end

local function listGrew()
    local was = lastSweep.counts
    if type(was) ~= "table" then return false end
    for i, count in ipairs(planCounts(lastSweep.plan)) do
        if count and was[i] and count > was[i] then return true end
    end
    return false
end

-- The seconds left before this unchanged window may be walked again, or nil to walk it now.
local function recentlySwept()
    local at = tonumber(lastSweep.finishedAt)
    local now = tonumber(BBB.ClientCall(rawget(_G, "GetTime")))
    if at == nil or now == nil or not lastSweepWalked() then return nil end
    local wait = BBB.StoredBound(BBB.PROFESSIONS_RELIST_SECONDS, 10)
    if now - at >= wait then return nil end
    if not sweepOnPlannedWindows({ plan = lastSweep.plan }) then return nil end
    if planRanks(lastSweep.plan) ~= lastSweep.ranks then return nil end
    if listGrew() or listChanged() then return nil end
    return wait - (now - at)
end

-- A filter change rebuilds the list, and its update is still to come.
local function dataSourceChanging()
    local changing = namespaceMember("C_TradeSkillUI", "IsDataSourceChanging")
    return changing ~= nil and BBB.PlainValue(ask(changing)) == true
end

-- A window that fired no event fires none after its list follows either, so this asks again, this many
-- times at most.
local patience = { SECONDS = 0.5, TRIES = 20, tries = 0, armed = nil }

-- Whether the open window's list is still to come.
local function waitForList(self)
    local changing = dataSourceChanging()
    if not changing and not heads.behind(self) then
        patience.tries, patience.armed = 0, nil
        return false
    end
    if patience.armed then return true end
    -- What still heads the list after every try is the window's own.
    if patience.tries >= patience.TRIES then return changing end
    patience.tries = patience.tries + 1
    local mine = {}
    patience.armed = BBB.ClientAfter(patience.SECONDS, function()
        if patience.armed ~= mine then return end
        patience.armed = nil
        if windowShowing(self) then self:CaptureProfessionsNudged() end
    end) and mine or nil
    return true
end

-- A moment after a walk of a list that started with `head`: a list that came late is walked then.
function heads.look(self, head)
    BBB.ClientAfter(patience.SECONDS, function()
        if activeSweep == nil and lastSweep.head == head and listChanged()
            and sweepOnPlannedWindows({ plan = lastSweep.plan }) then
            self:CaptureProfessionsNudged()
        end
    end)
end

local function relistLater(self, delay, sawListUpdate)
    if relistArmed then return true end
    local armed = BBB.ClientAfter(delay, function()
        relistArmed = false
        -- A window closed or switched meanwhile is left to its own event.
        if activeSweep == nil and self:ProfessionsSyncAllowed() and lastSweepWalked()
            and sweepOnPlannedWindows({ plan = lastSweep.plan }) and not waitForList(self) then
            self:CaptureProfessions({ sawListUpdate = sawListUpdate })
        end
    end)
    relistArmed = armed and true or false
    return relistArmed
end

-- ── The player's own casts ──────────────────────────────────────────────────
--
-- A cooldown craft that raises no rank is held back by the wait, and a window closed within it is
-- not walked again. So each cast is read for its cooldown as it lands. The watch outlasts the
-- window while a cast is under way, which may take a minute.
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

local function onCast(frame, event, unit, guid, spellId)
    if event ~= "UNIT_SPELLCAST_SUCCEEDED" or BBB.PlainValue(unit) ~= "player" then return end
    local id = positiveInteger(BBB.PlainValue(spellId))
    -- Cooldowns.lua (Retail and WoW Forever) also tracks casts made with the window shut.
    if id and callable(BBB.CooldownCast) then pcall(BBB.CooldownCast, BBB, id) end
    -- LedgerProfit.lua (Retail and WoW Forever) moves what the materials cost onto what they made.
    if id and callable(BBB.LedgerCraftHeard) then pcall(BBB.LedgerCraftHeard, BBB, id, BBB.PlainValue(guid)) end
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
    -- The client may start the cooldown only after this event, so it is read again.
    local read, left = pcall(BBB.ProfessionCooldownSeconds, BBB, id)
    if not (read and type(left) == "number" and left > GLOBAL_COOLDOWN_SECONDS) then
        BBB.ClientAfter(1, note)
    end
end

-- The crafting menu (Retail and WoW Forever) reads casts without consent, since it uploads nothing.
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

--- A close stores what was walked. So does a switch to another window, which is then walked. A
--- changed list or a learnt recipe restarts the walk in flight.
function BBB:OnProfessionsPanelEvent(event, ...)
    -- The crafting menu's own index and cooldowns stay on this computer, so they need no consent.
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
    -- Switching professions fires no close: store what was walked, and the capture below reads the
    -- new window.
    if activeSweep and (foreignWindow(self) or not sweepOnPlannedWindows(activeSweep)) then
        closeSweep(activeSweep)
    end
    if activeSweep then
        if relist then learntSinceUpdate = false end
        noteListMoved(self)
        return
    end
    if foreignWindow(self) then
        heads.file(false)
        return
    end
    -- A window opened anew may well start as the other player's book before it.
    if event == "TRADE_SKILL_SHOW" and heads.of[false] ~= nil then
        heads.owner[heads.of[false]], heads.of[false] = nil, nil
    end
    -- The update after the change is still to come.
    if event == "TRADE_SKILL_LIST_UPDATE" and dataSourceChanging() then return end
    if waitForList(self) then return end
    if relist then
        local wait = not learntSinceUpdate and recentlySwept()
        learntSinceUpdate = false
        if wait and relistLater(self, wait, event == "TRADE_SKILL_LIST_UPDATE") then return end
    end
    self:CaptureProfessions({ sawListUpdate = event == "TRADE_SKILL_LIST_UPDATE" })
end

--- For a window that fires no event: a profession opened from WoW Forever's overview. Answers
--- whether a capture started.
function BBB:CaptureProfessionsNudged()
    armCastWatch(self)
    if callable(self.CooldownWindow) then pcall(self.CooldownWindow, self, false) end
    if not self:ProfessionsSyncAllowed() then return false end
    if activeSweep and (foreignWindow(self) or not sweepOnPlannedWindows(activeSweep)) then
        closeSweep(activeSweep)
    end
    if activeSweep then return false end
    if foreignWindow(self) then
        heads.file(false)
        return false
    end
    return not waitForList(self) and self:CaptureProfessions() == true
end
