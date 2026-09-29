-- Professions.lua — what THIS character knows how to make, for the `professions`
-- upload lane (ES-WIRE-24, ruling D-B.2).
--
-- WHAT IT IS FOR. The website computes crafting cost, profit and the craft queue,
-- and it cannot do any of that without knowing which recipes the account's
-- characters actually have. That is the one fact only the client can answer, so
-- this file observes it, files it in the per-character SavedVariables file, and the
-- helper drains it under the lane's own consent. It computes nothing, prices
-- nothing, and never decides what to craft.
--
-- IN EVERY TOC, and gated at runtime: this is an UPLOADING collector, and what
-- keeps it from collecting is the lane's own consent (`ProfessionsSyncAllowed`,
-- below), never the manifest.
--
-- THREE CLIENT APIs DO ONE JOB, and which one this client has is a runtime answer
-- from the symbols it publishes — never from which flavor this is, and never from
-- the auction-house generation discriminator, which answers an auction-house
-- question and would encode a coupling the client does not have:
--
--   MODERN  `C_TradeSkillUI` — one namespace, addressed by recipe id.
--   LEGACY  `GetNumTradeSkills` / `GetTradeSkillInfo` — an index walk over the
--           window that is CURRENTLY OPEN, filter-sensitive and renumbering.
--   CRAFT   `GetNumCrafts` / `GetCraftInfo` — a SECOND and separate crafting API
--           that the oldest clients use for enchanting. Its wiki page could not be
--           fetched at all, so it is feature-detected and nothing is assumed.
--
-- THE THREE THINGS THIS FILE REFUSES TO DO, each because the client makes it easy:
--
--   1. IT NEVER READS AN UNVOUCHED ENUMERATION. `GetAllRecipeIDs` is documented to
--      return an EMPTY TABLE until the trade-skill panel has been opened at least
--      once, and the legacy walk answers only while a window is open. A capture
--      that wrote a line from either empty answer would report a character who
--      knows every recipe as one who knows none — and the site would then silently
--      drop every one of that profession's crafts from the queue. So a line is
--      written only after a vouching signal, and a line the player has never opened
--      is written with `observedAt = nil` and an EMPTY recipe set, which is a
--      different wire state from an empty recipe book.
--   2. IT NEVER STORES AN UNLEARNT ID. The same documentation says the enumeration
--      "includes both learnt and unlearnt recipes and ignores all filtering", so an
--      unfiltered capture uploads the whole catalogue, trips `truncated` at once,
--      and proposes recipes the character cannot make. Every id is admitted only
--      when the client says `learned`. A client that enumerates and will NOT answer
--      `learned` is a third state again — not "knows none" — and it stores no ids
--      and names the reason.
--   3. IT NEVER INVENTS A COOLDOWN. An unreadable cooldown is not a cooldown of
--      zero: 0 means "ready now", which is the one answer that makes a solver queue
--      a craft the client will refuse. The field is omitted instead, and the
--      omission is visible on `/bbb probe`.
--
-- THE STORE IS THE PER-CHARACTER FILE (ruling ESC-01). `BootyBayBrokerCharDB` is
-- its own Lua chunk with its own 262,143-slot constant table, which is what lets
-- this table exist at all: the account-wide file is already over that ceiling at
-- its documented caps. A skill line's recipe ids are ONE comma-joined ASCII string
-- rather than N numbers — one constant and one parser node per LINE instead of per
-- id, which is the difference between ≈3,200 slots and ≈72,000 at the character
-- cap. The addon never re-parses it: "do I know this recipe" is answered from the
-- live client at call time, not from disk.
--
-- KEYS, NOT IDS, ON THE WIRE. Each entry is a full recipe key — `s:<spellId>` or
-- `i:<resultItemId>` — because the site's matcher reads the key verbatim and a bare
-- number names nothing: the same integer is a spell on one client and an item on
-- another. A row that can answer neither is BoM-only and is not captured.
--
-- CAPTURE IS CONSENTED, unlike the ledger's. The ledger captures locally always
-- because the in-game Ledger tab reads those rows; nothing in game reads this
-- store, so there is no local surface to keep working and no reason to hold data
-- the player did not agree to share. Lane off ⇒ no capture HERE at all.
--
-- THE CRAFTING MENU'S OWN INDEX IS A DIFFERENT STORE (owner 2026-09-25, the in-game
-- local-first overhaul). The panel listener below also hands every window edge to
-- CraftQueue.lua (`BBB:CraftKnownCapture`), which keeps `craftKnown` — the recipe
-- keys the in-game Recipes tab lists — whatever this lane's consent says, the way
-- the ledger keeps its rows. That store is local only: the helper never reads it and
-- nothing in this file's drain touches it.

local ADDON_NAME, BBB = ...

-- ── The per-character SavedVariables file ───────────────────────────────────

-- The global the `## SavedVariablesPerCharacter:` line in every TOC names, published
-- with the same `or {}` as Ledger.lua and GoldSeries.lua, so whichever of the three
-- loads first creates it.
local PROFESSIONS_SV_GLOBAL = "BootyBayBrokerCharDB"

_G[PROFESSIONS_SV_GLOBAL] = _G[PROFESSIONS_SV_GLOBAL] or {}

-- ── Bounds, read at CALL time ───────────────────────────────────────────────
--
-- Every cap lives on BBB in Constants.lua (in every TOC, and the aggregate
-- SavedVariables budget bills this table from the same values) and is read at USE
-- rather than captured here: `AppData.lua` loads after this file and may carry a
-- deliberate override, and an unreadable override falls back to the shipped value
-- rather than unbounding anything.
local SHIPPED_MAX_RECIPES = 2500
local SHIPPED_MAX_LINES = 24
-- The per-line byte bound is the per-CHARACTER id cap in bytes, not a division of
-- it: one line holds a whole profession everywhere except Retail's expansion
-- child lines, and the shared `budget.remaining` in `addRecipe` is what bounds
-- the character's total. A per-line bound smaller than the character cap cuts a
-- flat single-line profession while the budget it is cut for goes unspent —
-- Constants.lua's own derivation states it at length.
local SHIPPED_MAX_RECIPE_CHARS = SHIPPED_MAX_RECIPES * 8

-- Cooldown rows per line. Eight is the wire's own cap and it is generous: a
-- profession has a handful of daily transmutes, not a table of them. Declared in
-- Constants.lua like every other cap here and read at USE, not latched: it was
-- file-local, which made it the one bound on this record an `AppData.lua`
-- override could not reach.
local SHIPPED_MAX_COOLDOWNS = 8

-- The sweep's own pacing, all four in Constants.lua for the reason the caps are:
-- the shipped values are what the budget was measured at, and an `AppData.lua`
-- override that is unreadable falls back to them rather than unbounding a walk.
local SHIPPED_ROWS_PER_TICK = 10
local SHIPPED_WORK_BUDGET_MS = 2
local SHIPPED_MAX_SWEEP_RESTARTS = 3
local SHIPPED_MAX_IDS_PER_LINE = 4000

-- The character name's text bound, in BYTES. Character identity is 64 UTF-16 units
-- on the wire; four bytes per unit admits every UTF-8 spelling.
local MAX_CHARACTER_BYTES = 256

-- A skill line's name, in the wire's own ruler: `ProfessionLineSchema.name` is
-- `planText(48)`, 48 UTF-16 units, and the helper drops a longer one rather than cut
-- it (savedvars.rs `MAX_PROFESSION_LINE_NAME_UNITS`). Counted in units, not bytes: a
-- byte bound of 48 cut a ruRU name at 24 letters, well inside what the wire takes.
local MAX_LINE_NAME_UNITS = 48

-- A recipe key's own ceiling: `s:` or `i:` plus a ten-digit id.
local MAX_RECIPE_KEY_BYTES = 12

local function boundedNumber(value, shipped)
    local n = BBB.StoredBound and BBB.StoredBound(value, shipped) or tonumber(value)
    if type(n) ~= "number" or n ~= n or n < 1 or n == math.huge then return shipped end
    return math.floor(n)
end

local function maxRecipes()
    return boundedNumber(BBB.PROFESSIONS_MAX_RECIPES_PER_CHARACTER, SHIPPED_MAX_RECIPES)
end

local function maxLines()
    return boundedNumber(BBB.PROFESSIONS_MAX_SKILL_LINES, SHIPPED_MAX_LINES)
end

local function maxRecipeChars()
    return boundedNumber(BBB.PROFESSIONS_MAX_RECIPE_CHARS, SHIPPED_MAX_RECIPE_CHARS)
end

local function maxCooldowns()
    return boundedNumber(BBB.PROFESSIONS_MAX_COOLDOWNS_PER_LINE, SHIPPED_MAX_COOLDOWNS)
end

-- The two annotation strings' own bounds, derived from the recipe bound in
-- Constants.lua rather than chosen here (`slots` holds a subset of the same keys;
-- a `qty` entry is one of them plus `:<n>`).
local function maxSlotChars()
    return boundedNumber(BBB.PROFESSIONS_MAX_SLOT_CHARS, SHIPPED_MAX_RECIPE_CHARS)
end

local function maxQtyChars()
    return boundedNumber(BBB.PROFESSIONS_MAX_QTY_CHARS, SHIPPED_MAX_RECIPE_CHARS * 2)
end

-- Zero is a LEGAL answer for the three pacing bounds — a restart budget of none,
-- a client with no time budget at all — so they read through their own guard
-- rather than through `boundedNumber`, whose floor of one exists for the caps.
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

-- The WALK bound, distinct from the stored-row cap: the modern enumeration
-- carries unlearnt ids and ignores every filter, so a large id space costs turns
-- rather than stored rows. Consumed here and declared once in Constants.lua,
-- where CraftSchematics.lua reads the same value for one read's own ceiling.
local function maxWalkRows()
    return boundedNumber(BBB.PROFESSIONS_MAX_IDS_SCANNED_PER_LINE, SHIPPED_MAX_IDS_PER_LINE)
end

local function laneEnabled()
    return BBB.PROFESSIONS_UPLOAD_ENABLED ~= false
end

-- ── Consent ─────────────────────────────────────────────────────────────────

-- Is the `professions` lane granted on this install?
--
-- The lane's OWN key and nothing else. It is never cross-gated: no other lane's
-- consent opens it and it opens no other lane (ADR 0022 D5), and a payload that
-- does not name the key at all — which is exactly what a helper predating the lane
-- writes — reads as OFF rather than as inherited.
--
-- The generation is required too, for the reason every other lane requires it: a
-- capture that cannot be attributed to a consent era is a capture the drain could
-- never ship and the player could never revoke.
--
-- Yes or no, and nothing between the two: an install this call cannot answer for
-- is an install with no grant.
function BBB:ProfessionsSyncAllowed()
    if not laneEnabled() then return false end
    local policy = self.appInfo
    if type(policy) ~= "table" then return false end
    if policy.professionsSyncEnabled ~= true then return false end
    if type(self.CollectionGeneration) ~= "function" then return false end
    local ok, generation = pcall(self.CollectionGeneration, self)
    return ok and generation ~= nil
end

-- A CLOSED LANE SAYS NOTHING. This used to print, once a session, that the recipes
-- were not being shared and that the crafting queue needed profession sync — which
-- stopped being true when the in-game crafting menu started working on its own (owner
-- 2026-09-25), and which is the "your data goes to the website" copy the owner ruled
-- off every in-game surface the same day: that disclosure lives at sign-up and
-- consent only.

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

-- How many UTF-16 units a UTF-8 string is: one per code point, two for one past the
-- Basic Multilingual Plane (a four-byte sequence), which is how the helper and the
-- server count it. A continuation byte (0x80..0xBF) starts nothing.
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

-- A skill line's name as the wire carries it — WHOLE, or not at all. Answers the
-- name, or nil and `true` where the client answered one the wire cannot carry (over
-- the bound, or holding a NUL or an escape), which a caller must not read as "the
-- client named no line": a shortened or edited name is a different profession, and a
-- nameless legacy line is matched on its source alone (`findLine`).
local function lineName(value)
    if type(value) ~= "string" or value == "" then return nil end
    if utf16Units(value) > MAX_LINE_NAME_UNITS or value:find("[%z|]") then
        return nil, true
    end
    return value
end

-- The wire's (flavour, region) pair for this client, through the door `Ledger.lua`
-- publishes — see `identity` below for why this lane may not send its own vocabulary.
-- Guarded like every other accessor here: an addon table that does not carry the
-- resolver (a manifest that dropped the ledger, a scoped copy) costs the record
-- rather than raising inside a capture.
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
-- `s:<spellId>` where the client can name the recipe's own spell, else
-- `i:<resultItemId>` where it can name what the recipe MAKES. The ladder is the
-- site's: the spell is the recipe, the result item is the fallback that at least
-- resolves to something priceable, and a row that answers neither is BoM-only and
-- does not upload — better a missing recipe than a key nothing can match.
--
-- The ladder itself is CraftSchematics.lua's — it reads the links and assigns the
-- tier — so what is left here is the door: a key enters an uploadable string only
-- when it is one of the two travelling tiers AND matches the wire's own grammar.
-- The check is a pattern rather than a trust of the reader's tag, because the
-- THIRD tier is a localized display name: `n:Elixier der überwältigenden Stärke`
-- is non-ASCII, is over the key bound, matches no catalog column and addresses no
-- craft call, and it is the one thing that must never reach the wire.
local KEY_GRAMMAR = "^[si]:[1-9]%d*$"

local function travellingKey(row)
    if type(row) ~= "table" then return nil end
    if row.keyTier ~= "s" and row.keyTier ~= "i" then return nil end
    local key = row.key
    if type(key) ~= "string" or #key > MAX_RECIPE_KEY_BYTES then return nil end
    if not key:match(KEY_GRAMMAR) then return nil end
    return key
end

-- The SAME door, for a key that arrives off disk rather than off the client.
--
-- The carry-forward below hands a stored string's tokens back into an uploadable
-- line, and `addRecipe` checks the dedupe set, the character budget and the byte
-- ceiling — never the grammar. So a token outside it survives every non-`unfiltered`
-- sweep and lands on the wire, where the route refuses the whole line: the
-- character's recipes stop syncing with no local signal. A token that does not match
-- cannot have come from `travellingKey`, so carrying it forward would put on the wire
-- exactly what that door exists to refuse. `peekStore` already reads with this
-- posture; the write side matches it.
local function storedKey(key)
    if type(key) ~= "string" or #key > MAX_RECIPE_KEY_BYTES then return nil end
    if not key:match(KEY_GRAMMAR) then return nil end
    return key
end

-- The stored strings, read back. `recipes` is keys; `qty` is `<key>:<n>` pairs;
-- `slots` is the subset of keys whose reagent slots are not exactly one pinned
-- item each. All three split on the same comma, because they are one string form
-- with three payloads rather than three formats.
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

-- Join the entries a caller admitted, in the recipe string's own order, stopping
-- at the bound. The two annotation strings are DERIVED from a line's key list, so
-- an entry that does not fit is dropped rather than reported: `truncated` means
-- "learnt rows were dropped", and widening it to "an annotation did not fit"
-- would tell the site a complete recipe set is incomplete.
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
-- One per capture pass. It owns both bounds — the per-line byte ceiling and the
-- per-CHARACTER id cap — because they interact: a line that fits its own bound
-- still has to stop at the character's remaining budget, and the loss has to be
-- reported at both levels rather than only at whichever one happened to bind.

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
    -- The joining comma is charged to the key that needs it, so the stored string's
    -- own length is what the bound is about rather than an estimate of it.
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
-- Three candidate reads, feature-detected in the order the capability matrix ranks
-- them, every one pcall'd: an API that exists and RAISES has told us nothing, which
-- is the same state as an API that does not exist. Both answer nil, never 0.
--
-- Stored as a READY INSTANT rather than a remaining duration, because a duration is
-- only true at the moment it was read and this record is written to disk. Every rung
-- therefore answers SECONDS REMAINING, and 0 for "not on cooldown".

-- A value a cooldown read answered, as a number this file may compare, or nil.
--
-- SECRET VALUES FIRST (D1-10). Retail 12.x marks C_Spell.GetSpellCooldown
-- SecretWhenCooldownsRestricted, and tainted code RAISES on comparing, adding or
-- indexing with a secret — `type()` answers the real type and `tonumber` hands the
-- secret straight back, so neither is a scrub. The documented test is
-- `issecretvalue` (FrameScriptDocumentation.lua), feature-detected: a client without
-- it publishes no secrets. A secret is an unreadable answer, and an unreadable
-- cooldown is omitted, never zero.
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

-- Seconds a spell cooldown has still to run, from its START and its TOTAL length —
-- the pair both spell reads answer. `duration` alone is the whole cooldown, so a
-- transmute twenty hours into its day used to read as a full day away. Remaining is
-- `startTime + duration - GetTime()`, and a cooldown that is not active (start or
-- duration 0, or the client saying so) or is only the GLOBAL cooldown is no recipe
-- cooldown at all.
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
    return left
end

local function cooldownSeconds(recipeID, index)
    -- EVERY RUNG FALLS THROUGH ON A NIL, which is what makes this a ladder rather
    -- than a first-match dispatch. Each rung used to `return tonumber(value)`
    -- outright, so a client publishing C_TradeSkillUI.GetRecipeCooldown made every
    -- arm below it unreachable — and a nil there is the DOCUMENTED answer for a
    -- recipe that API does not track, not a broken client. Retail publishes the
    -- modern namespace AND C_Spell, so the arm most likely to answer sat below the
    -- one most likely to decline. `CraftAdapter.lua`'s own cooldownSeconds is the
    -- shape mirrored: `if n ~= nil then return n end` at each rung.
    --
    -- The modern read answers `cooldown, isDayCooldown, charges, maxCharges`, and
    -- Blizzard's own Professions.IsRecipeOnCooldown treats a recipe with a CHARGE
    -- left as not on cooldown at all — the first return is the recharge of the next
    -- charge, and a recipe the player can craft now must not reach the site as one
    -- that is not ready.
    local modern = namespaceMember("C_TradeSkillUI", "GetRecipeCooldown")
    if modern and recipeID then
        local ok, cooldown, _, charges = pcall(modern, recipeID)
        if ok then
            local n = readableNumber(cooldown)
            if n ~= nil then
                local left = readableNumber(charges)
                if left ~= nil and left > 0 then return 0 end
                return n
            end
        end
    end
    local legacy = callable(rawget(_G, "GetTradeSkillCooldown"))
    if legacy and index then
        local n = readableNumber(ask(legacy, index))
        if n ~= nil then return n end
    end
    -- The NAMESPACED spelling ahead of the bare global, the ladder
    -- CraftAdapter.lua's own cooldownSeconds already walks. Retail 11.0.0 moved
    -- GetSpellCooldown into C_Spell and left the global behind as a deprecation
    -- shim; a 12.x client is expected to have retired it, so a reader that knows
    -- only the global reads nothing there. The two arms are NOT one call with two
    -- spellings: C_Spell.GetSpellCooldown answers a SpellCooldownInfo TABLE —
    -- { startTime, duration, isEnabled, isActive, modRate, isOnGCD, ... }
    -- (SpellSharedDocumentation.lua, identical on live, MoP, Era and Forever) —
    -- while the global answers four positional values, which is why they read their
    -- answer differently and why a shared reader would be wrong on both.
    local modernSpell = namespaceMember("C_Spell", "GetSpellCooldown")
    if modernSpell and recipeID then
        local info = ask(modernSpell, recipeID)
        if type(info) == "table" then
            local ok, n = pcall(function()
                return spellRemaining(info.startTime, info.duration, info.isActive,
                    info.isOnGCD)
            end)
            if ok and n ~= nil then return n end
        end
    end
    local spell = callable(rawget(_G, "GetSpellCooldown"))
    if spell and recipeID then
        -- start, duration, enabled, modRate — both halves are the answer, and a
        -- client that answers one without the other has told us nothing.
        local ok, start, duration = pcall(spell, recipeID)
        if ok then return spellRemaining(start, duration, nil, nil) end
    end
    return nil
end

--- Offer one row's cooldown to the line. Answers whether a readable cooldown was
--- DROPPED, which is the caller's business rather than this function's: a drop
--- means the line is not a complete answer, and only the walk state can say that
--- in a way `writeLine` will not overwrite on its way out.
local function recordCooldown(line, now, recipeID, index)
    local spellID = positiveInteger(recipeID)
    if not spellID then return false end
    local seconds = cooldownSeconds(recipeID, index)
    if seconds == nil or seconds ~= seconds or seconds <= 0 or seconds == math.huge then
        return false
    end
    line.cooldowns = line.cooldowns or {}
    -- REFRESHED, never appended twice. A line the player keeps open is swept again
    -- — and a walk that a moving list restarts re-reads its own rows — so an
    -- append-only list would grow one row per sweep for one transmute and fill the
    -- wire's eight-row cap with copies of it.
    --
    -- THE REFRESH RUNS BEFORE THE CAP, and the order is the whole of the honesty
    -- here. A line sitting exactly at the cap sees every one of its own rows
    -- offered again on the next sweep; checking the cap first refused those
    -- refreshes AND would now claim a truncation for each of them. A row already
    -- stored is never a dropped row.
    for _, row in ipairs(line.cooldowns) do
        if row.spellId == spellID then
            row.readyAt = math.floor(now + seconds)
            return false
        end
    end
    if #line.cooldowns >= maxCooldowns() then
        -- A ninth transmute is a cooldown this record cannot carry, and an unsaid
        -- drop is the one thing this file refuses everywhere else: the helper folds
        -- the line's flag into the character's and the server reads a truncated
        -- line as incomplete rather than as a complete short one.
        return true
    end
    line.cooldowns[#line.cooldowns + 1] =
        { spellId = spellID, readyAt = math.floor(now + seconds) }
    return false
end

-- ── The store ───────────────────────────────────────────────────────────────

local function characterDb()
    local db = _G[PROFESSIONS_SV_GLOBAL]
    if type(db) ~= "table" then
        db = {}
        _G[PROFESSIONS_SV_GLOBAL] = db
    end
    -- The per-character file's own DB-ROOT shape stamp, the twin of Core.lua's
    -- `db.global.svSchema` and of the one Ledger.lua writes. The helper reads it by
    -- name and refuses only a PLAUSIBLE stamp above what it understands.
    db.svSchema = BBB.SV_SCHEMA
    return db
end

--- PEEK at the store without creating or rescoping anything.
---
--- STRICT about the tables a reader walks, and the strictness is the point rather
--- than tidiness: `#store.lines` on a scalar RAISES, and a raise inside a frame's
--- OnShow takes the surface down. A corrupt store reads as an ABSENT one — the
--- fail-closed read posture — and the write path decides separately whether to heal.
local function peekStore(self)
    if not laneEnabled() then return nil end
    local db = _G[PROFESSIONS_SV_GLOBAL]
    if type(db) ~= "table" then return nil end
    local store = db.professions
    if type(store) ~= "table" then return nil end
    if type(store.lines) ~= "table" then return nil end
    if type(self.CollectionGeneration) ~= "function" then return nil end
    local ok, generation = pcall(self.CollectionGeneration, self)
    if not ok or generation == nil or store.generation ~= generation then return nil end
    return store
end

--- The writable store, created on first use and RESET whenever the recorded
--- generation is not the current one.
---
--- A first use, a corrupt store and another era's are deliberately the same branch:
--- none of them can order the current era's rows, and the helper's drain is
--- generation-gated so those rows could never ship anyway.
local function writableStore(self, generation)
    local db = characterDb()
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
-- Carried INLINE rather than as a reference to a characters-lane row: a foreign key
-- would make a professions upload require a characters grant, which is the exact
-- cross-gating ADR 0022 D5 forbids. The server resolves or creates its own row from
-- this tuple.
--
-- Fail-closed on every axis, and through the UPLOAD accessors rather than the
-- display ones: a record keyed by "UnknownRealm" is worse than no record.
--
-- THE FLAVOUR AND THE REGION COME FROM THE WIRE'S VOCABULARY, NOT THE POOL'S.
-- `GetGameVersion()` answers this addon's pool slug (`retail`, `classic-era`, `tbc`,
-- `mists`, `forever`) and `GetUploadRegionKey()` answers a token that may wear an Era
-- mode prefix (`SoD-US`); the server validates this tuple against the FLAVOUR enum
-- and the bare four-member region code (`ProfessionsIdentitySchema` in
-- `shared/types/economyWorkspace.ts`: `gameVersion: WorkflowFlavorSchema`,
-- `region: CharacterRegionSchema`). Only `tbc`, `mists` and `forever` spell the same
-- in both vocabularies, so sending the pool slug meant a Retail, an Era or a SoD
-- character's upload was answered 400 and the batch retired with quarantine evidence
-- every generation — while the one test and the one fixture both used MoP, the token
-- that coincides. `BBB:UploadFlavorAndRegion` (Ledger.lua) is the single translation
-- both lanes take; a client it cannot place gets no record at all, which is this
-- function's own rule.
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
    -- The realm as the CLIENT spells it, beside the normalized form the server keys
    -- on. Guarded rather than assumed: `GetRealmDisplayName` lives in Constants.lua
    -- and answers nil before identity settles, and a display name is a nicety while
    -- the normalized one is the identity — so an unreadable display name falls back
    -- rather than refusing the record.
    if type(self.GetRealmDisplayName) == "function" then
        local answered, display = pcall(self.GetRealmDisplayName, self)
        if answered and type(display) == "string" and display ~= "" then
            id.realm = display
        end
    end
    -- Written only when the client ANSWERED, the shape Collectors.lua uses: assigning
    -- nil in Lua deletes the key, and the desktop drops a record whose faction is not
    -- one of the three the wire enum names.
    local faction = self:GetUploadFaction()
    if faction then id.faction = faction end
    return id
end

-- ── The WoW Forever ruleset ─────────────────────────────────────────────────
--
-- Bridge.lua's `ConfirmRulesetKey` for a key this file writes under: whether the live
-- WoW Forever ruleset reading confirms it. Reached through `self` and pcall'd like
-- every other accessor this file reads; a copy of the addon table without it
-- confirms, and one that raises confirms nothing. Ledger.lua keeps the same helper for
-- its market.
local function rulesetConfirms(self, key)
    local confirm = self.ConfirmRulesetKey
    if type(confirm) ~= "function" then return true end
    local ok, confirmed = pcall(confirm, self, key)
    return ok and confirmed == true
end

-- Whether a capture may write at all, asked before it writes anything (spec A1). The
-- store can be wrong under either of two keys, so both are asked.
--
-- THE IDENTITY IT HOLDS outlives the session, like the ledger's market. A WoW Forever
-- identity names the normal market, because no wire flavour carries Hardcore yet, so
-- its bare region is the key to confirm: a character that reads Hardcore from login
-- can still hold the identity a capture bound in an earlier session, and the helper
-- would upload the store under it. THE LIVE KEY is the one this capture is about to
-- bind. It agrees with the live reading by construction, so what asking it catches is
-- a SESSION keyed under an earlier reading, which no rules edge or loading screen may
-- have noticed. A contradiction re-keys the session inside `ConfirmRulesetKey`
-- (Core.lua `ResetRulesetIdentity`), and the re-key's reach into this file is
-- `ReleaseRulesetProfessionsIdentity` below.
local function captureConfirmed(self, region)
    local store = peekStore(self)
    local held = store and store.identity
    if type(held) == "table" and held.gameVersion == "forever"
        and not rulesetConfirms(self, held.region) then
        return false
    end
    return rulesetConfirms(self, region)
end

-- A refusal's own release of the identity (`ReleaseRulesetProfessionsIdentity`, which
-- acts only on a positive Hardcore reading). A contradiction's re-key of the session
-- has already done it where Core is loaded; asked here as well, it is the same release
-- where it is not. Reached through `self` and pcall'd like the check it follows.
local function releaseOnRefusal(self)
    local release = self.ReleaseRulesetProfessionsIdentity
    if type(release) == "function" then pcall(release, self) end
end

-- ── Line rows ───────────────────────────────────────────────────────────────

-- One row per skill line. Matched on the client's own id where it answers one, and
-- otherwise on the source and the NAME the window answers. A window that answers
-- neither is not attributed to any row (`ensureLine`).
--
-- An id-less window that NAMES its line adopts the ENUMERATED row of that name when
-- no id-less row of its own matches (A4-5). MoP Classic enumerates its lines through
-- GetProfessions — ids and ranks — and opens them in the LEGACY window, which names
-- the line and no id; matching id-less rows alone stored every opened profession
-- twice, the enumerated row with the rank and none of the recipes beside an id-less
-- row with the recipes, and the backend keys those two apart.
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

-- A window that answers NEITHER an id nor a name gets no line: a shut modern window
-- (whose enumeration outlives the close), a legacy one whose getter would not answer.
-- Such a row is one the helper drops (the wire requires a name), and a store holding
-- only that row went up as `lines: []`, which the service refuses for the whole batch;
-- matched instead on its source alone, it would hand the walk whichever line the
-- store already holds, named or not.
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
-- How many skill lines the client says this character HAS, which is the only thing
-- that makes an unopened line honest: without it, a character who has opened
-- Blacksmithing and not Alchemy uploads one line and the site reads it as "does not
-- have Alchemy" — silently dropping every alchemy recipe from the craft queue and
-- making it oscillate as the player opens panels.
--
-- Feature-detected and pcall'd whole. ABSENT ⇒ OMITTED, never guessed: a site that
-- cannot tell whether a character is finished says so, and a fabricated count would
-- let it claim they are.
local function enumeratedLines()
    local list = callable(rawget(_G, "GetProfessions"))
    if not list then return nil end
    local ok, a, b, c, d, e, f = pcall(list)
    if not ok then return nil end
    local indexes = {}
    for _, index in ipairs({ a, b, c, d, e, f }) do
        local n = positiveInteger(index)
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

-- ── The read seam ───────────────────────────────────────────────────────────
--
-- EVERY ROW READ BELONGS TO `CraftSchematics.lua`, which owns the three families'
-- tuples, the reagent walk, the identity tiers and the bounded schematic store.
-- It loads AFTER this file, so it is resolved at CALL time; a second row walk here
-- would be a second answer to "what does this window contain", and the first
-- disagreement between them would surface as a wrong recipe set on the site rather
-- than as a failure anywhere.
--
-- What is left here is the half the reader deliberately does not do: WHEN to read,
-- HOW MUCH of a line to read inside one frame, WHAT VIEW the read was of, and what
-- of it may be uploaded.

local function readerAvailable(self)
    return type(self.CaptureCraftSchematics) == "function"
        and type(self.CraftReadFamily) == "function"
end

-- ANOTHER PLAYER'S BOOK IS NOT THIS CHARACTER'S. A profession linked in chat, a
-- guild's view and a crafting-order window all list recipes in the same window this
-- lane walks, with the other player's rank on them, and a legacy line keyed by name
-- would have REPLACED this character's own. The crafting menu's walk refuses them
-- through one predicate (CraftQueue.lua `CraftForeignWindow`), and this lane asks the
-- same one, at CALL time since CraftQueue.lua loads later. A predicate that raises
-- has not said the window is ours; one this build does not carry leaves the question
-- to the client reads it would have made, which is the answer it had before.
local function foreignWindow(self)
    local read = self.CraftForeignWindow
    if type(read) ~= "function" then return false end
    local ok, foreign = pcall(read, self)
    return not ok or foreign == true
end

-- The refusal counters that mean AN INDEX PRODUCED NO ROW, which is the only
-- half of the reader's `skipped` table that paging may add up.
--
-- The reader publishes eight counters and they answer two different questions.
-- These four are bumped WHILE it walks the window, one per index it visited and
-- could not turn into a row: a header, an id the character has not learnt, a
-- `learned` flag the client would not answer, a row it could not read at all.
-- The other four — `nameOnly`, `reagentsUnreadable`, `tooManyReagents`,
-- `targetBound` — are bumped AFTERWARDS, by the reader's storability verdict,
-- over rows it already produced and already counted in `read`. A recipe whose
-- reagent the client would not name is a recipe that WAS read.
local UNPRODUCED_REASONS =
    { "header", "unlearnt", "unreadableLearned", "unreadable" }

-- How many INDEXES one read covered: the rows it produced, plus the indexes it
-- refused before producing one. A window that covers fewer rows than it asked
-- for is the end of that family's list — the only end-of-list signal a paged walk
-- needs, and one that costs no second client call to ask for.
--
-- ADDING THE STORABILITY REFUSALS WOULD COUNT THOSE ROWS TWICE and walk the
-- cursor past indexes nothing ever looked at. On the modern family that costs
-- recipes rather than turns: its view is `unfiltered`, so `writeLine` REPLACES
-- the stored set instead of carrying it forward, and the short set overwrites the
-- complete one with no `truncated` flag — a maxed profession reading as a partial
-- one, on the site, with nothing anywhere saying so.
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
-- The legacy enumerable space is the filtered, expanded window the player is
-- looking at: a typed name, an inventory-slot or sub-class selection, a ticked
-- "have materials" or a collapsed header all shrink it. This addon refuses to
-- mutate the player's own filters, so the honest answer is to record what it saw —
-- and then to treat a narrowed sweep as one that may only ADD to a line.
--
-- Every read is feature-detected and pcall'd, and an unreadable one makes the view
-- `unknown` rather than `unfiltered`: the failure that costs data is reading a
-- narrowed window and labelling it complete, which then deletes the rows the
-- filter was hiding.
--
-- THE READS ARE THE CLIENT'S OWN CONVENTIONS, as Blizzard's filter menus call them
-- (Mists Blizzard_TradeSkillUI.lua `IsSlotChecked`/`IsSubClassSelected`, and the
-- Vanilla/TBC twins): the typed name filter answers its string; the slot and
-- sub-class filters take an INDEX, and index 0 — "All" — answers 1 while nothing
-- narrower is selected; MoP adds two list toggles, "have materials" and "has skill
-- up", read through their own getters. A client without a toggle getter (Era and
-- TBC publish neither) has no such toggle for this read to miss, so an ABSENT
-- toggle reads as off, while one that raises or answers a non-boolean is
-- unreadable like any other.
local FILTER_READS = {
    { name = "GetTradeSkillItemNameFilter", kind = "text" },
    { name = "GetTradeSkillInvSlotFilter", kind = "all", index = 0 },
    { name = "GetTradeSkillSubClassFilter", kind = "all", index = 0 },
    { name = "GetOnlyShowMakeable", kind = "toggle" },
    { name = "GetOnlyShowSkillUps", kind = "toggle" },
}

-- What one filter read says, as one of three tokens: `none` (nothing narrows the
-- window), `set` (something does), or nil (this client cannot say).
local function filterToken(read, value)
    if read.kind == "text" then
        if value == nil then return "none" end
        if type(value) ~= "string" then return nil end
        return value == "" and "none" or "set"
    end
    if read.kind == "all" then
        if type(value) ~= "number" or value ~= value then return nil end
        return value == 1 and "none" or "set"
    end
    if value == nil or value == false then return "none" end
    if value == true then return "set" end
    return nil
end

-- The filter reads plus the row count, as ONE comparable string. Taken at sweep
-- start and again at sweep end: a line assembled from two different views is never
-- labelled with the view it started in.
local function legacySample()
    local tokens, readable, filtered = {}, true, false
    for i, read in ipairs(FILTER_READS) do
        local fn = callable(rawget(_G, read.name))
        local token = nil
        if fn then
            local ok, value
            if read.index ~= nil then
                ok, value = pcall(fn, read.index)
            else
                ok, value = pcall(fn)
            end
            if ok then token = filterToken(read, value) end
        elseif read.kind == "toggle" then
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
    -- A header collapsed or expanded while the walk runs moves the ROW COUNT, which is
    -- why the count is sampled with the filters rather than beside them. A header that
    -- was already shut is no count change at all; the reader says whether each header
    -- it walked past was expanded (`collapsedHeaders`, read in `readWindow`).
    local counter = callable(rawget(_G, "GetNumTradeSkills"))
    local rows = counter and tonumber(ask(counter)) or nil
    if rows == nil or rows ~= rows then
        readable = false
        rows = "?"
    end
    tokens[#tokens + 1] = tostring(rows)
    return { key = table.concat(tokens, "|"), readable = readable, filtered = filtered }
end

--- The legacy window's view as this file samples it — `{ key, readable, filtered }` —
--- for the crafting menu's own known-recipe walk (CraftQueue.lua), which applies the
--- same rule to its own index: only an unfiltered, readable view that did not move
--- under the walk may REPLACE what a line holds. One sampler, so the two stores
--- cannot disagree about what "the player filtered the window" means. Reads only.
function BBB:ProfessionsLegacyViewSample()
    return legacySample()
end

-- ── The paced sweep ─────────────────────────────────────────────────────────
--
-- A legacy profession row costs `GetTradeSkillInfo` + `GetTradeSkillNumMade` +
-- `GetTradeSkillNumReagents` + up to twelve reagent reads + two link reads, so a
-- four-hundred-row line read in one go is over ten thousand client calls in the
-- frame the player just opened their window on. The walk is therefore PAGED: one
-- bounded window per family per turn, each turn charged for the rows the client
-- actually answered, each turn stopping at the elapsed budget before it starts
-- another read.
--
-- At most one sweep is in flight, and it is file-local: a second observation
-- request supersedes the first rather than interleaving with it, and the rows the
-- superseded sweep had already walked are stored additively under an `unknown`
-- view — never dropped, and never as a complete line.
local activeSweep = nil
local lastSweep = { turns = 0, restarts = 0, rowsWalked = 0, rowsPerTurnMax = 0,
    cursor = 1, family = nil, view = nil }

local runTurn, scheduleTurn

-- Whether the window a step was planned on is still the one the client shows —
-- defined with the line reads below, which it asks.
local onPlannedWindow

local function newFamilyState()
    return { cursor = 1, keys = {}, seen = {}, qty = {}, unpinned = {},
        unlearnt = 0, truncated = false, ended = false, unreadable = nil,
        first = nil, last = nil, startSample = nil, endSample = nil,
        collapsed = false }
end

-- One row the reader answered, offered to the line being assembled. A row whose
-- key is the local-only name tier is silently absent from every uploadable string
-- — it still rendered in the reader's own result, which is what the materials view
-- consumes, and that is the whole point of the tier existing.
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
    -- A heal step has no line of its own (`planFamilies`): what it walks is only the
    -- keys to take back off the others, and a pet's cooldown belongs on none of them.
    if not step.line then return end
    -- A dropped cooldown lands on the WALK's own truncation rather than straight
    -- on the line: `writeLine` rewrites `line.truncated` from this state when the
    -- family finishes, so a flag set on the line here would be overwritten by the
    -- same sweep that earned it.
    local dropped = recordCooldown(step.line, sweep.now,
        positiveInteger(row.recipeID), row.index)
    if dropped then state.truncated = true end
end

-- The view token this family's completed walk earns.
local function viewFor(step)
    local state = step.state
    if state.cursor <= 1 then return "unknown" end
    if step.family == "craft" then
        -- The Craft API publishes no filter read at all and its own page could not
        -- be fetched, so what this window was a view of is genuinely unknown. A
        -- `craft` line therefore only ever grows, which is the conservative
        -- direction: an enchant the player no longer knows is a rarity, and a
        -- deleted recipe set is not.
        return "unknown"
    end
    if step.family == "modern" then
        -- The modern enumeration "includes both learnt and unlearnt recipes and
        -- ignores all filtering", so a filter cannot narrow it; what CAN move under
        -- a paged walk is the enumeration itself, and that is what is compared.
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

-- Land the walked set on the line.
--
-- A sweep whose view is `filtered` or `unknown` may ADD rows and refresh the line;
-- it may never remove one, because what it did not see may simply have been hidden
-- from it. Only an `unfiltered` sweep is authoritative, and only it drops a recipe
-- the window no longer lists.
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
-- WHAT AN EARLIER BUILD STORED OFF A HUNTER'S BEAST TRAINING WINDOW (PAIR-06). The
-- craft gate (`craftWindowIsEnchanting`) stops new captures of it, and nothing
-- re-captures what is already on disk: a "Beast Training" line of pet abilities
-- stayed a profession the helper sent on every upload, and the abilities a walk ADDED
-- to the Enchanting line, where the window named no line of its own, stayed there,
-- because a craft walk only ever adds (`viewFor`) and no later Enchanting walk takes
-- anything off. Both are healed from the Beast Training window itself, the one place
-- the client SAYS a Craft window is not Enchanting (`craftWindowRefused`): the line it
-- names is dropped, and every key it lists comes off every craft line. A key that
-- window lists is a pet ability and never an enchant, so the Enchanting line keeps
-- every recipe it has, its name, its rank and its stamp.

-- A stored comma string without the refused keys, whether any came off, and how many
-- tokens stay. `keyOf` reads a token's key: the token itself in `recipes` and `slots`,
-- the key before the count in `qty`.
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

-- Take the keys a Beast Training window listed off every craft line, with the
-- annotations and cooldowns that name them. Nothing else on a line moves: a line
-- that held none of them is left exactly as it was.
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

-- Drop the id-less craft line the refused window names. A window that names no line
-- drops nothing here, and its keys still come off through the heal step.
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
        -- A heal step lands no line: what it walked comes off the others, a subset
        -- as honest as the whole, since every key it read came off the refused window.
        stripRefusedKeys(sweep.store, state.keys)
    elseif line then
        if state.cursor > 1 or #state.keys > 0 then
            writeLine(sweep, step, forcedView or viewFor(step))
            sweep.view = line.view
        else
            -- Nothing was walked at all: a line the client named and would not
            -- enumerate, or one a closed window ended before its first read. It is
            -- a row with an honest absence on it, not an empty recipe book.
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
        cursor = 1, family = sweep.family, view = sweep.view }
end

-- Stop a sweep where it stands and land NOTHING more of it: the rows walked since its
-- families last landed stay in RAM and go with the sweep. Used where the ruleset the
-- capture keyed the store under no longer confirms (`sweepConfirmed`), so what the
-- walk read belongs to a market this store's identity may not name. The counters are
-- kept for `ProfessionsSweepState`, with no view, since the walk vouched for nothing.
local function abandonSweep(sweep)
    if not sweep or activeSweep ~= sweep then return false end
    activeSweep = nil
    lastSweep = { turns = sweep.turns, restarts = sweep.restarts,
        rowsWalked = sweep.rowsWalked, rowsPerTurnMax = sweep.rowsPerTurnMax,
        cursor = 1, family = sweep.family, view = nil }
    return true
end

-- THE RULESET RE-CHECK A WALK IN FLIGHT TAKES before each of its commits: every timer
-- turn, the window's close, and a list that will not settle. The walk spans frames,
-- so the WoW Forever ruleset reading can move between two turns with no rules edge and
-- no loading screen to notice it, and every line it then landed would ship under the
-- normal identity the capture bound. A key the live reading does not confirm stops
-- the walk and lands nothing more, and a positive Hardcore reading also withdraws the
-- identity (`releaseOnRefusal`).
local function sweepConfirmed(sweep)
    if rulesetConfirms(sweep.owner, sweep.region) then return true end
    releaseOnRefusal(sweep.owner)
    abandonSweep(sweep)
    return false
end

-- Stop a sweep where it stands and keep what it walked, additively. The window
-- going away and a second observation request superseding this one are the same
-- state: a half-walked line is never authoritative.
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
-- Hardcore (Constants.lua `ForeverRulesetHardcore`), and stop the walk in flight. The
-- identity is this file's market binding: `CaptureProfessions` writes it at each
-- capture and the helper uploads the store under it, while a capture on a client now
-- reporting Hardcore writes nothing at all (`captureConfirmed`, and `identity` finds
-- no wire flavour for it) — so the identity bound under the normal reading would ship
-- the recipes as a normal Forever character's. Released, the store is held back by the
-- helper (a record with no identity is not uploaded). The walk goes with it, because
-- every line it would still land is a line under that identity. Only a POSITIVE
-- reading releases it, like every other withdrawal: a reading that cannot be taken is
-- no evidence, and this binding comes back only at the next profession window's
-- capture. Published for Core's `ResetRulesetIdentity`, and asked again by this file's
-- own refusals; it reads the store without creating one.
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
        -- The walk bound cut the line off, which means learnt rows were dropped —
        -- the one thing `truncated` says.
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
    -- The reader re-elects the family when a modern client turns out not to be able
    -- to answer `learned` at all. Those rows belong to the family it moved to, and
    -- that family has its own pass in this plan, so this window contributes the
    -- diagnosis and nothing else.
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

    -- A COLLAPSED HEADER narrows the legacy list the way a filter does — the recipes
    -- under it are simply not rows while it is shut — and no filter read reports it,
    -- so a window with every header collapsed read as a complete, empty recipe book
    -- and replaced the line with nothing. The reader reports each shut header its
    -- walk met (`collapsedHeaders`), from the expansion flag of the very read that
    -- found it a header, and a walk that met one may only add.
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

-- One turn: bounded by the row ceiling, and stopped by the elapsed budget before
-- it opens another read. The millisecond figure is the binding control where the
-- client publishes a profiling clock and the row ceiling is what bounds a client
-- that does not — an unreadable clock slows a sweep down, never unbounds it.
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
            -- THE WINDOW MOVED TO ANOTHER LINE between two turns. A client switching
            -- professions fires no close, and the next read would walk the NEW
            -- window's rows onto the line this step was planned for — and, the view
            -- sampled on one window from end to end, land them as `unfiltered` over
            -- the old line's whole recipe set. Asked before every read, so every row
            -- the step holds came from its own line; the walk then stops the way a
            -- close stops it, keeping what it read additively. A window that became
            -- another player's (a link clicked mid-walk) stops it the same way.
            if foreignWindow(sweep.owner) or not onPlannedWindow(step) then
                moved = true
                break
            end
            -- EVERY TURN READS AT LEAST ONCE. A turn that consults the clock, finds
            -- the budget already gone and reschedules has made no progress — and a
            -- client whose profiling clock charges more than the whole budget per
            -- call would then reschedule forever, which is a wedged addon rather
            -- than a slow one. This is Scanner.lua's `math.max(1, …)` row floor,
            -- stated against the millisecond budget instead of the row one.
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
        -- No scheduler on this client. Finish the sweep in this call rather than
        -- leaving a line half-walked forever: what is lost is the frame between the
        -- turns, not the ceiling on each of them.
        --
        -- ITERATIVE, and the latch is why: the turn calls back here at its end, so
        -- a bare recursive drain would nest one call frame per turn and a four
        -- thousand row line would run the stack down.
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
-- Which ones is a runtime answer from the symbols the client publishes, never the
-- flavor and never the auction-house generation — and LIVENESS decides whether a
-- family is walked, because the legacy globals stay exported on a client running
-- the modern house. A family that is present and not live still gets its row: the
-- site's difference between "has not opened this line" and "knows nothing" is what
-- keeps the craft queue from oscillating as the player opens panels.

-- The open modern window's own line, its rank pair, and the PARENT line behind it
-- where the client names one — all from the documented ProfessionInfo:
--
--   { professionID, professionName, skillLevel, maxSkillLevel,
--     parentProfessionID?, parentProfessionName?, ... }
--
-- `C_TradeSkillUI.GetChildProfessionInfo()` answers for the line the window shows
-- (the expansion child on Retail, the tier child on Forever), and
-- `GetBaseProfessionInfo()` is the fallback where the child read is absent or names
-- nothing (live and forever TradeSkillUIDocumentation.lua; Blizzard's own 12.1 and
-- 1.60.1 professions UI reads the window line exactly this way). This used to ask
-- `C_TradeSkillUI.GetTradeSkillLine`, which no client publishes (D1-2), so every
-- modern window line was nameless and every Retail recipe landed on a line the
-- helper drops. The RANK PAIR is kept now (A4-2): the helper and the wire require it
-- on every line, and the expansion child that holds all of a Retail profession's
-- recipes is not a line `GetProfessionInfo` ever ranks.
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
                -- A name the wire cannot carry leaves the id-keyed line nameless,
                -- which the helper drops and reports as a truncated recipe set.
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

-- WHICH line id the window's rows belong on, once the client's parent answer is
-- taken into account.
--
-- A modern client shows a CHILD skill line in the trade-skill window while
-- `GetProfessions` enumerates its PARENT, and on WoW Forever every one of the
-- twelve classic professions has exactly one such child (ids 2937-2948) carrying
-- all of that profession's recipes under the parent's own DisplayName, character
-- for character. Keyed on the window's id, the walk files every recipe on a
-- SECOND row spelled like the first — and the site's professions ingest refuses a
-- second line with the same name per character and keeps the earlier one, which
-- is the row with the rank and no recipes at all.
--
-- THE TEST IS THE NAME, against the store's own parent row, and never the flavor
-- or the interface number. Retail's children are named for their expansion
-- ("Dragon Isles Blacksmithing"), so they match nothing here and keep their own
-- rows — which is exactly what the site's per-expansion lines are. A client that
-- names a parent id it has no row for, or names one whose row is spelled
-- differently, is left alone for the same reason.
local function lineIdForWindow(store, id, name, parentId, parentName)
    if id == nil or name == nil then return id end
    if parentId == nil or parentId == id then return id end
    -- The client's own answer first, where it gave one: a parent it NAMES
    -- differently from the child is a parent this fold must not reach for.
    if parentName ~= nil and parentName ~= name then return id end
    local parent = findLine(store, "modern", parentId, nil)
    if not parent or parent.name ~= name then return id end
    return parentId
end

-- The client's placeholder for "no window to name": `GetTradeSkillLine()` answers
-- "UNKNOWN", 0, 0 with nothing open (warcraft.wiki.gg API_GetTradeSkillLine). It is
-- not a profession, and a line named by it would be a phantom row.
local UNKNOWN_LINE = "UNKNOWN"

-- A legacy or craft window's `name, rank, maxRank` triple, bounded, and a fourth
-- answer that is true where the client named a line the wire cannot carry
-- (`lineName`).
local function lineTriple(lineOf)
    if not lineOf then return nil, nil, nil end
    local ok, name, rank, maxRank = pcall(lineOf)
    if not ok or name == UNKNOWN_LINE then return nil, nil, nil end
    local carried, uncarried = lineName(name)
    return carried, positiveInteger(rank), positiveInteger(maxRank), uncarried
end

-- The open legacy window's own line, and the rank pair behind it where the client
-- answers one. This is the ONLY thing that tells two legacy lines apart: the index
-- walk answers one profession at a time and renumbers between them, so without it
-- every profession the player opens lands on one anonymous row.
local function legacyLineIdentity()
    return lineTriple(callable(rawget(_G, "GetTradeSkillLine")))
end

-- The Craft window's line. `GetCraftDisplaySkillLine()` answers the same triple
-- (Era and TBC Blizzard_CraftUI read `name, rank, maxRank` from it), and keeping only
-- the name stored every Era, SoD and TBC Enchanting line rankless — which the
-- helper drops (A4-2).
local function craftLineIdentity()
    return lineTriple(callable(rawget(_G, "GetCraftDisplaySkillLine")))
end

-- The Craft window serves Enchanting AND a hunter's Beast Training on the oldest
-- clients, and only the first is a recipe book: walked, a pet's abilities uploaded as
-- `s:` recipe keys on a "Beast Training" line — or, where the client named no line,
-- on the character's id-less Enchanting line. Blizzard's own CraftUI asks
-- `CraftIsEnchanting()` before it draws a material list, and CraftSchematics.lua's
-- one-recipe read refuses the other window the same way (`not_enchanting`). FAIL
-- CLOSED: a client that does not answer has not said this is Enchanting.
local function craftWindowIsEnchanting()
    local answer = ask(callable(rawget(_G, "CraftIsEnchanting")))
    return answer == true or answer == 1
end

-- Whether the open Craft window SAYS it is not Enchanting, which the heal needs before
-- it deletes anything (`stripRefusedKeys`). Not the gate's negation: a predicate that
-- raises, or one this client does not publish, fails the gate closed and has still
-- said nothing about the window, so it heals nothing. The oldest clients answer `1`
-- or nil, later ones a boolean; asked only while the window lists rows.
local function craftWindowRefused()
    local read = callable(rawget(_G, "CraftIsEnchanting"))
    if not read then return false end
    local ok, answer = pcall(read)
    return ok and answer ~= true and answer ~= 1
end

-- WHICH WINDOW a family's step walks, as one comparable token: the line the client
-- names for it now. Taken when the step is planned and asked again before each read
-- and on each window event, because a sweep binds its rows to the line it planned
-- for while the client can switch the window to another profession under it — and a
-- switch fires no close. The rank pair is left out, since a skill-up is the same
-- line; a client that names no line answers the same empty token each time, which is
-- the one case where two lines are genuinely indistinguishable from here.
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

-- Whether every family this sweep still walks, or already walked, is on the window it
-- was planned on. The window events ask it: a line the player opened after a family
-- finished is a window this plan never covered, so it ends the sweep as surely as one
-- that moved under a family still walking.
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
            -- The window's own rank pair belongs to the window's own line. Folded into
            -- its parent's row, the parent's rank from GetProfessionInfo — which
            -- answers for the PROFESSION — stands, and the child's pair only fills a
            -- row that has none.
            if lineId == id or line.rank == nil then
                if rank then line.rank = rank end
                if maxRank then line.maxRank = maxRank end
            end
            if detail.diagnostic == "modern_learned_unreadable" then
                -- The client enumerates and will not say which of these the
                -- character knows. That is a THIRD state, not "not learnt", and it
                -- is recorded on the line rather than resolved into an empty one.
                line.unreadable = "learned"
            end
            plan[#plan + 1] = { family = "modern", line = line,
                walk = detail.modernLive and true or false, state = newFamilyState(),
                window = windowToken("modern") }
        end
    end

    -- A legacy or craft window keys its line by NAME, so one whose name the wire
    -- cannot carry (`lineName`) writes no line at all rather than a nameless one,
    -- which findLine would match to whatever id-less line the store holds. The line
    -- the character has is then missing, and the store says its set is incomplete.
    if detail.legacyLive then
        local name, rank, maxRank, uncarried = legacyLineIdentity()
        if uncarried then store.truncated = true end
        -- A line a family ahead of this one is already WALKING this sweep is that
        -- family's to write: the name adoption in findLine would otherwise hand one
        -- row to two walks, and the second would overwrite what the first stored.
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

    -- Only an Enchanting window: Beast Training shares the Craft API and is no
    -- profession (`craftWindowIsEnchanting`).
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
        -- The window that says it is not Enchanting heals what an earlier build
        -- stored off it (the Beast Training heal): the line it names goes now, and a
        -- step with no line of its own walks it for the keys to take off the rest.
        dropRefusedCraftLine(store, (craftLineIdentity()))
        plan[#plan + 1] = { family = "craft", line = nil, walk = true, heal = true,
            state = newFamilyState(), window = windowToken("craft") }
    end
    return plan, detail
end

-- Whether this client publishes ANY crafting API, which is a different question
-- from whether one is live: a shut window answers nothing, and a capture that read
-- that as "no crafting API" would delete a store an earlier sweep had filled.
--
-- The modern half of the answer comes from the reader's own verdict rather than
-- from a second probe of the namespace, so this file names no row read at all.
local function craftingApiPresent(detail)
    if type(detail) == "table" and detail.modernPresent then return true end
    if callable(rawget(_G, "GetNumTradeSkills")) then return true end
    if callable(rawget(_G, "GetNumCrafts")) then return true end
    return false
end

-- The client's own locale, which is what makes the third identity tier local: a
-- name-keyed recipe is spelled differently on every client, and the site's catalog
-- column is English. Carried so the projection can say why a line matched nothing.
local function clientLocale()
    local get = callable(rawget(_G, "GetLocale"))
    if not get then return nil end
    local value = ask(get)
    if type(value) ~= "string" or value == "" or #value > 5 then return nil end
    return value
end

-- ── The capture pass ────────────────────────────────────────────────────────

-- Observe what this client can currently say about this character's professions.
--
-- Total by contract on every axis it cannot control: an absent API, a raising one,
-- a shut window, an unreadable identity and an unreadable clock each cost their own
-- answer and nothing else. It never raises — it runs from an event fan-out whose
-- dispatcher pcalls each listener, and from a slash handler that does not.
--
-- The first turn runs HERE, synchronously, so a small line is complete when this
-- returns; a long one continues on its own turns and lands when it lands. Answers
-- whether anything was written.
function BBB:CaptureProfessions(hint)
    if not self:ProfessionsSyncAllowed() then return false end
    local ok, generation = pcall(self.CollectionGeneration, self)
    if not ok or generation == nil then return false end

    -- Another player's window is never this character's recipe book (`foreignWindow`),
    -- so it is refused before anything is written: no identity, no stamp, no line.
    if foreignWindow(self) then return false end

    -- An unstampable observation is not an observation: every row on this wire is
    -- ordered by the server clock, and a client that publishes none writes nothing
    -- rather than a record nothing can place in time.
    local answered, now = pcall(self.ServerNow, self)
    if not answered or type(now) ~= "number" or now <= 0 then return false end

    -- THE WOW FOREVER RULESET, asked before anything below writes (`captureConfirmed`).
    -- A refusal writes nothing, and on a positive Hardcore reading the identity the
    -- store holds is withdrawn (`releaseOnRefusal`). The region is kept on the sweep,
    -- which asks it again before each of its commits.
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
    -- The store-level flag is THIS sweep's, like every line's own (A4-10): the lines
    -- rewrite theirs per sweep and ensureLine/finishSweep set this one again for any
    -- cut this sweep makes. Latched instead, one transient cut — a line cap, a
    -- cooldown overflow, a walk bound — marked the character's whole recipe set
    -- incomplete on the site (the helper ORs it into the character) until the next
    -- generation rotation.
    store.truncated = nil

    -- A row with neither an id nor a name is none this capture would write
    -- (`ensureLine`), and one an earlier build wrote is never matched again once the
    -- window names itself, so it would ride along on every upload for the rest of the
    -- generation — dropped by the helper each time, and each time marking the
    -- character's recipe set incomplete.
    for i = #store.lines, 1, -1 do
        local line = store.lines[i]
        if type(line) ~= "table" or (line.id == nil and line.name == nil) then
            table.remove(store.lines, i)
        end
    end

    -- The enumeration FIRST, so a line the player has never opened exists as a row
    -- with `observedAt = nil` before any panel capture merges into it.
    local enumerated = enumeratedLines()
    if enumerated then
        store.linesKnown = #enumerated
        for _, row in ipairs(enumerated) do
            local line = ensureLine(store, "modern", row.id, row.name)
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
        -- Nothing on this client could answer anything at all, or nothing it answered
        -- named a line: a shut window with no enumeration, or one that named nothing.
        -- Leave no store behind rather than an empty one stamped as a capture: an
        -- empty store is not "this character knows no recipes", and the helper would
        -- send it as `lines: []`, which the service refuses for the whole batch.
        local db = _G[PROFESSIONS_SV_GLOBAL]
        if type(db) == "table" then db.professions = nil end
        return false
    end

    local sweep = { owner = self, store = store, now = now, budget = newBudget(),
        plan = plan, index = 1, turns = 0, restarts = 0, rowsWalked = 0,
        rowsPerTurnMax = 0, sawListUpdate = sawListUpdate, region = region }
    activeSweep = sweep
    runTurn(sweep)
    return true
end

-- The list moved under a walk in flight. Restarting is the honest response — the
-- rows already walked came from a list that no longer exists — and it is bounded,
-- because a list that never settles would otherwise be re-read forever.
local function noteListMoved(self)
    local sweep = activeSweep
    if not sweep then return false end
    -- Past its restart budget the walk lands what it has, so the ruleset is asked
    -- first; a walk the reading no longer confirms stops here instead.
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

-- The store's own state, for `/bbb probe` and the sibling stories. Counts and
-- switches only; nothing a market number could hide in.
--
-- It never CREATES the store: an install that has captured nothing answers zeros,
-- in a table built fresh for the caller.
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

-- The stored lines as fresh copies, newest state first read. Read by the suites and
-- by the in-client checklists through the AceAddon registry (see
-- `ProfessionsSweepState`), since the helper reads the store itself off disk.
--
-- COPIES, because `BBB` is registered in a registry every addon in the client can
-- read: a caller holds a snapshot it may mutate freely and the mutation reaches
-- nothing. The answer is the table of those lines.
function BBB:ProfessionLines()
    local out = {}
    local store = peekStore(self)
    if not store then return out end
    for i, line in ipairs(store.lines) do
        local cooldowns = nil
        if type(line.cooldowns) == "table" then
            cooldowns = {}
            for j, row in ipairs(line.cooldowns) do
                cooldowns[j] = { spellId = row.spellId, readyAt = row.readyAt }
            end
        end
        out[i] = {
            source = line.source,
            id = line.id,
            name = line.name,
            rank = line.rank,
            maxRank = line.maxRank,
            observedAt = line.observedAt,
            recipes = line.recipes,
            recipeCount = line.recipeCount,
            qty = line.qty,
            slots = line.slots,
            view = line.view,
            apiFamily = line.apiFamily,
            unlearntSkipped = line.unlearntSkipped,
            truncated = line.truncated,
            unreadable = line.unreadable,
            cooldowns = cooldowns,
        }
    end
    return out
end

-- What the walk itself did: counters and switches, never a row and never a recipe.
-- Read by the suites and by the in-client checklists (CRAFT-14) — which reach it
-- through the AceAddon registry, `LibStub("AceAddon-3.0"):GetAddon("BootyBayBroker")`,
-- because `BBB` is this addon's private namespace and never a global. `/bbb probe`
-- reads `ProfessionsState`, not this.
--
-- It answers for the sweep IN FLIGHT where there is one and for the last finished
-- sweep otherwise, because both questions have the same shape — "is this
-- character's recipe set complete yet, and what did it cost to find out". Either
-- way the answer is one table of those counters and switches.
function BBB:ProfessionsSweepState()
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

--- The panel edges this collector observes on.
---
--- `TRADE_SKILL_LIST_UPDATE` is the documented signal that recipe data became
--- available, and it is the one that matters; the others are the window edges a
--- client of the other two generations publishes instead. Each is registered
--- SEPARATELY and pcall'd, because `RegisterEvent` RAISES on an event this client
--- does not publish and a name that costs its own registration must not cost the
--- others.
---
--- The two CLOSE edges are here because a walk spans frames: the window can go away
--- while a line is half read, and the rows already walked have to be kept
--- additively rather than either dropped or stored as a complete line.
local PROFESSION_EVENTS = {
    "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE",
    "CRAFT_SHOW", "CRAFT_UPDATE", "CRAFT_CLOSE",
}

--- One fan-out listener for all of them. Through Collectors' `AddEventListener` and
--- never a bare `RegisterEvent`: AceEvent binds ONE callback per (addon, event), so
--- a bare registration would silently REPLACE whatever module already owned it — no
--- error, no failing test unless one is written, and the displaced lane just stops.
function BBB:InitProfessions()
    if type(self.AddEventListener) ~= "function" then return end
    for _, event in ipairs(PROFESSION_EVENTS) do
        pcall(self.AddEventListener, self, event, "OnProfessionsPanelEvent")
    end
end

--- A profession window said something. The crafting menu's own index first, then
--- this lane's capture where it is consented.
---
--- FOUR ROUTES, because a walk in flight makes the same event mean something
--- different: a window that closed ends the walk with what it has, a window that now
--- shows another line ends it the same way and observes the new one afresh, a list
--- that moved on the same line makes it start again (bounded), and anything else on
--- an idle client is a fresh observation.
function BBB:OnProfessionsPanelEvent(event)
    -- The in-game menu's index, whatever this lane's consent says (the header's last
    -- paragraph). Feature-detected and contained: a raise there must not cost this
    -- lane its capture.
    if type(self.CraftKnownCapture) == "function" then
        pcall(self.CraftKnownCapture, self, event)
    end
    if not self:ProfessionsSyncAllowed() then return end
    if event == "TRADE_SKILL_CLOSE" or event == "CRAFT_CLOSE" then
        closeSweep(activeSweep)
        return
    end
    -- A profession switch is a SHOW or a list update with no close before it. The
    -- walk's rows belong to the line it planned for, so a restart there would read
    -- the new window onto the old line; it lands what it walked instead, and the
    -- capture below plans the new window as its own line. Another player's window
    -- ends it the same way, and the capture below refuses to plan that one.
    if activeSweep and (foreignWindow(self) or not sweepOnPlannedWindows(activeSweep)) then
        closeSweep(activeSweep)
    end
    if activeSweep then
        noteListMoved(self)
        return
    end
    self:CaptureProfessions({ sawListUpdate = event == "TRADE_SKILL_LIST_UPDATE" })
end

--- The profession overlay's nudge (CraftOverlay.lua `CraftKnownNudge`), for a window
--- that fires no event at all: WoW Forever's Professions key opens an overview, and a
--- profession clicked in it lists its recipes with no TRADE_SKILL_* event, so the
--- events above never reach this lane there and a granted lane uploaded nothing while
--- the crafting menu listed every recipe. The overlay asks when it sees the game's own
--- recipe list on screen; this observes that window the way a window event would.
---
--- The nudge says the list is on screen, not that it moved, so a walk already in
--- flight on the open window is left to finish rather than restarted, and one whose
--- window moved is closed first, as the events do. Answers whether a capture started.
function BBB:CaptureProfessionsNudged()
    if not self:ProfessionsSyncAllowed() then return false end
    if activeSweep and (foreignWindow(self) or not sweepOnPlannedWindows(activeSweep)) then
        closeSweep(activeSweep)
    end
    if activeSweep then return false end
    return self:CaptureProfessions() == true
end
