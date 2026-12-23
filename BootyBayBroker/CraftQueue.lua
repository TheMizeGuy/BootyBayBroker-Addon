-- CraftQueue.lua — the crafting menu's model: the recipes this character knows, the queue
-- the player builds in game, and what each recipe costs and earns; on WoW Forever its quote
-- also prices the recipes of a profession's leveling route (Leveling.lua), learned or not.
-- No frames and no client writes (Crafting.lua is the view, CraftAdapter.lua crafts).
-- Price reads live here, at the quote tier only (`BBB:ItemUnitValue`), so the view stays off the price fence's allowlist.
-- Stores in BootyBayBrokerCharDB, never read by the helper: `craftQueue` and `craftTyped`
-- are player-authored (a write past a cap is refused, never evicted); `craftKnown` is
-- re-creatable, rebuilt from walks of this character's own windows only, and copied into the
-- account-wide `recipesKnown` on Retail and WoW Forever (below), which the helper never reads.
-- When no market source is open the paint shows no figure at all, vendor ones included.

local _, BBB = ...

local label = BBB.LocaleLabel

local function callable(value) return type(value) == "function" end

-- ── Bounds ──────────────────────────────────────────────────────────────────

-- The per-character SavedVariables global both stores live in, the one the craft
-- adapter's progress record already uses.
local CHAR_DB = "BootyBayBrokerCharDB"
local STORE_VERSION = 1

-- A key is the schematic grammar's travelling tiers (CraftSchematics.lua): a spell id
-- or a result item id. A name-tier key (`n:`) never enters a store.
local MAX_KEY_ID = 2147483647
-- A profession line's name is the client's own localized word; a value longer than
-- this is not one.
local MAX_LINE_BYTES = 64
-- Integers read back off disk are held under this, inside 2^53.
local MAX_STORED_INT = 2 ^ 52

-- The bound each store this file writes is billed at (SavedVarsBudget.lua's model): a field
-- may lower one, never raise it.
local BILLED = { CRAFT_QUEUE_MAX_ROWS = 100, CRAFT_QUEUE_MAX_QTY = 1000, CRAFT_KNOWN_MAX_LINES = 24,
    CRAFT_KNOWN_MAX_CHARS = 20000, CRAFT_TYPED_RECIPES_MAX = 30, CRAFT_TYPED_PRICES_MAX = 8 }

-- A positive integer cap from Constants.lua, or the shipped default when the field is
-- missing or poisoned (a namespace field another addon can overwrite), never past its bill.
local function cap(name, default)
    local value = BBB[name]
    if type(value) ~= "number" or value ~= value or value < 1 or value ~= math.floor(value)
        or value > MAX_STORED_INT then
        value = default
    end
    local billed = BILLED[name]
    if billed ~= nil and value > billed then return billed end
    return value
end

local function queueRowsMax() return cap("CRAFT_QUEUE_MAX_ROWS", 100) end
local function queueQtyMax() return cap("CRAFT_QUEUE_MAX_QTY", 1000) end
local function knownLinesMax() return cap("CRAFT_KNOWN_MAX_LINES", 24) end
local function knownCharsMax() return cap("CRAFT_KNOWN_MAX_CHARS", 12000) end
-- The prices a player may type on the Recipes pane (BBB:CraftSetTyped).
BBB.CRAFT_TYPED_RECIPES_MAX = BBB.CRAFT_TYPED_RECIPES_MAX or 30
BBB.CRAFT_TYPED_PRICES_MAX = BBB.CRAFT_TYPED_PRICES_MAX or 8
local function typedRecipesMax() return cap("CRAFT_TYPED_RECIPES_MAX", 30) end
local function typedPricesMax() return cap("CRAFT_TYPED_PRICES_MAX", 8) end

local function positiveInt(value, maximum)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 1 or n ~= math.floor(n) or n > (maximum or MAX_STORED_INT) then
        return nil
    end
    return n
end

--- Whether `key` is a recipe key a store may hold: `s:<spellId>` or `i:<itemId>`.
local function validKey(key)
    if type(key) ~= "string" then return false end
    local id = key:match("^[si]:(%d+)$")
    return id ~= nil and positiveInt(id, MAX_KEY_ID) ~= nil
end

local function validLine(line)
    return type(line) == "string" and line ~= "" and #line <= MAX_LINE_BYTES
        and not line:find("[|\r\n]")
end

local function now()
    if callable(BBB.ServerNow) then
        local ok, at = pcall(BBB.ServerNow, BBB)
        if ok and type(at) == "number" and at == at and at > 0 then return math.floor(at) end
    end
    return 0
end

-- The per-character file, created only by a write: a read that created it would put
-- an empty table in the saved file of every character that never opened the menu.
local function charDb(create)
    local db = rawget(_G, CHAR_DB)
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G[CHAR_DB] = db
    end
    return db
end

-- ── Refusals ────────────────────────────────────────────────────────────────

-- Every refusal's sentence, resolved at CALL time (Locales\enUS.lua loads after this
-- file). A literal key beside its literal fallback, the shape the locale guards read.
local REFUSALS = {
    store_unreadable = function()
        return label("CRAFT_QUEUE_REFUSE_STORE",
            "Your craft queue could not be read, so nothing was changed. Type /reload,"
                .. " then try again.")
    end,
    queue_full = function()
        return BBB.FormatLabel("CRAFT_QUEUE_REFUSE_FULL",
            "Your craft queue holds %d recipes, the most it keeps. Remove one to add another.",
            queueRowsMax())
    end,
    qty_invalid = function()
        return BBB.FormatLabel("CRAFT_QUEUE_REFUSE_QTY",
            "A queued recipe holds between 1 and %d crafts.", queueQtyMax())
    end,
    recipe_invalid = function()
        return label("CRAFT_QUEUE_REFUSE_RECIPE",
            "That recipe cannot be queued: the game has not listed it for this character.")
    end,
    not_queued = function()
        return label("CRAFT_QUEUE_REFUSE_MISSING", "That recipe is not in your queue.")
    end,
    typed_unreadable = function()
        return label("CRAFT_TYPED_REFUSE_STORE", "Your typed prices could not be read, so nothing changed.")
    end,
    typed_recipes_full = function()
        return BBB.FormatLabel("CRAFT_TYPED_REFUSE_RECIPES",
            "Typed prices are kept for %d recipes at most.", typedRecipesMax())
    end,
    typed_prices_full = function()
        return BBB.FormatLabel("CRAFT_TYPED_REFUSE_PRICES",
            "A recipe keeps %d typed prices at most.", typedPricesMax())
    end,
}

local function refuse(code)
    local sentence = REFUSALS[code]
    return nil, code, sentence and sentence() or nil
end

--- The sentence for a refusal code this file answers, or nil.
function BBB:CraftQueueRefusalText(code)
    local entry = type(code) == "string" and REFUSALS[code] or nil
    return entry and entry() or nil
end

-- ── The queue store ─────────────────────────────────────────────────────────

-- The stored queue, or nil where absent or not this file's shape. Read defensively: a row
-- this file did not write is hidden, never deleted, so a newer build can still read it.
local function storedQueue()
    local db = charDb(false)
    local store = db and db.craftQueue or nil
    if type(store) ~= "table" or store.v ~= STORE_VERSION or type(store.rows) ~= "table" then
        return nil
    end
    return store
end

-- The reader's words for a client's list of recipes (`CraftReadFamily`), no profession's name. A
-- queue saved before 0.98.0 may hold one, for a craft queued over a window shut again.
local READERS_WORDS = { modern = true, legacy = true, craft = true }

local function readableRow(row)
    if type(row) ~= "table" or not validKey(row.k) then return nil end
    local qty = positiveInt(row.q, queueQtyMax())
    if qty == nil then return nil end
    if READERS_WORDS[row.line] then row.line = BBB:CraftKnownLineOf(row.k) end
    return {
        key = row.k, qty = qty,
        line = validLine(row.line) and row.line or nil,
        at = positiveInt(row.at) or 0,
        castName = validLine(row.cn) and row.cn or nil,
    }
end

-- The store a write goes to: created on the first write, refused when a store is
-- present in a shape this file did not write (a newer build's, say), because
-- overwriting it would destroy the player's own queue.
local function writableQueue()
    local db = charDb(true)
    local store = db.craftQueue
    if store == nil then
        store = { v = STORE_VERSION, rows = {} }
        db.craftQueue = store
        return store
    end
    if type(store) ~= "table" or store.v ~= STORE_VERSION or type(store.rows) ~= "table" then
        return nil
    end
    return store
end

-- The stored index of the readable row for `key`, or nil.
local function rowIndex(store, key)
    for index = 1, #store.rows do
        local row = readableRow(store.rows[index])
        if row ~= nil and row.key == key then return index, row end
    end
    return nil
end

local function countReadable(store)
    local count = 0
    for index = 1, #store.rows do
        if readableRow(store.rows[index]) ~= nil then count = count + 1 end
    end
    return count
end

-- Every public write is TOTAL: a raise inside answers as a refusal, never out of the
-- click that called it.
local function guarded(fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return refuse("store_unreadable") end
    return a, b, c
end

local armCastWatch, castIndexNow

-- Moves with every write to the queue, every recipe window read whole, every recipe learned and
-- every part set to make or buy (CraftQueueSerial).
local queueMark = 0

local function queueMoved()
    queueMark = queueMark + 1
    if callable(BBB.NeedsChanged) then pcall(BBB.NeedsChanged, BBB) end
    if callable(BBB.CraftOverlayChanged) then pcall(BBB.CraftOverlayChanged, BBB) end
end

-- What a cast can name in the queue (the cast watch below): spell id -> row key for the
-- spell-keyed rows, and whether an item-keyed row waits on a cast name. Every write marks
-- it `dirty` and the next cast rebuilds it, so the casts the queue names nothing for (most
-- of them, combat's included) are turned away on one table read.
local castIndex = { dirty = true, spells = {}, named = false }

--- The player's queue, in their order, as fresh copies:
--- `{ key, qty, line, at, position }`. An empty array when there is none.
function BBB:CraftQueueLocalRows()
    local out = {}
    local store = storedQueue()
    if store == nil then return out end
    for index = 1, #store.rows do
        local row = readableRow(store.rows[index])
        if row ~= nil then
            row.position = #out + 1
            out[#out + 1] = row
        end
    end
    return out
end

--- How many crafts of `key` the player queued, 0 for none.
function BBB:CraftQueueQty(key)
    local store = storedQueue()
    if store == nil or not validKey(key) then return 0 end
    local _, row = rowIndex(store, key)
    return row and row.qty or 0
end

--- Queue `qty` crafts of the recipe `key` from the profession `line`: a new row at
--- the end, or the existing row raised. `castName` is the name the game casts an
--- item-keyed recipe of the separate enchanting window under, which no press here makes,
--- so the player's own cast of it can count the row down. Answers the row's new
--- quantity, or `nil, code, sentence`.
function BBB:CraftQueueAdd(key, qty, line, castName)
    return guarded(function()
        if not validKey(key) then return refuse("recipe_invalid") end
        qty = positiveInt(qty == nil and 1 or qty, queueQtyMax())
        if qty == nil then return refuse("qty_invalid") end
        local store = writableQueue()
        if store == nil then return refuse("store_unreadable") end
        castIndex.dirty = true
        local named = key:match("^i:") and validLine(castName) and castName or nil
        local index, row = rowIndex(store, key)
        if index ~= nil then
            local total = row.qty + qty
            if total > queueQtyMax() then return refuse("qty_invalid") end
            store.rows[index].q = total
            if validLine(line) then store.rows[index].line = line end
            if named then store.rows[index].cn = named end
            armCastWatch(self)
            queueMoved()
            return total
        end
        if countReadable(store) >= queueRowsMax() then return refuse("queue_full") end
        store.rows[#store.rows + 1] = {
            k = key, q = qty, line = validLine(line) and line or nil, at = now(), cn = named,
        }
        armCastWatch(self)
        queueMoved()
        return qty
    end)
end

--- Set the queued quantity of `key`; zero (or less) removes the row. Answers the
--- quantity that now stands.
function BBB:CraftQueueSet(key, qty)
    return guarded(function()
        if not validKey(key) then return refuse("recipe_invalid") end
        local wanted = tonumber(qty)
        if wanted == nil or wanted ~= wanted then return refuse("qty_invalid") end
        if wanted <= 0 then
            local removed, code, sentence = self:CraftQueueRemove(key)
            if removed == nil then return nil, code, sentence end
            return 0
        end
        wanted = positiveInt(wanted, queueQtyMax())
        if wanted == nil then return refuse("qty_invalid") end
        local store = writableQueue()
        if store == nil then return refuse("store_unreadable") end
        local index = rowIndex(store, key)
        if index == nil then return refuse("not_queued") end
        store.rows[index].q = wanted
        queueMoved()
        return wanted
    end)
end

--- Drop the row for `key`. Answers true.
function BBB:CraftQueueRemove(key)
    return guarded(function()
        if not validKey(key) then return refuse("recipe_invalid") end
        local store = writableQueue()
        if store == nil then return refuse("store_unreadable") end
        local index = rowIndex(store, key)
        if index == nil then return refuse("not_queued") end
        table.remove(store.rows, index)
        castIndex.dirty = true
        queueMoved()
        return true
    end)
end

--- Empty the queue. The player's own instruction, so it takes every readable row;
--- a row this build cannot read stays for the build that can. Answers how many
--- rows went.
function BBB:CraftQueueClear()
    return guarded(function()
        local store = storedQueue()
        if store == nil then return 0 end
        local kept, removed = {}, 0
        for index = 1, #store.rows do
            if readableRow(store.rows[index]) ~= nil then
                removed = removed + 1
            else
                kept[#kept + 1] = store.rows[index]
            end
        end
        store.rows = kept
        castIndex.dirty = true
        queueMoved()
        return removed
    end)
end

--- Count `crafts` OBSERVED crafts of `key` off the queue; a row reaching zero leaves
--- it. Answers what remains (0 for a row that is gone or never was).
function BBB:CraftQueueRecordCrafted(key, crafts)
    local made = positiveInt(crafts)
    if made == nil or not validKey(key) then return self:CraftQueueQty(key) end
    local ok, left = pcall(function()
        local store = storedQueue()
        if store == nil then return 0 end
        local index, row = rowIndex(store, key)
        if index == nil then return 0 end
        local remaining = row.qty - made
        if remaining <= 0 then
            table.remove(store.rows, index)
            castIndex.dirty = true
            remaining = 0
        else
            store.rows[index].q = remaining
        end
        queueMoved()
        return remaining
    end)
    if not ok then return 0 end
    return left
end

-- ── Counting crafts the game made ───────────────────────────────────────────
-- A queued recipe made anywhere but the task list's own press counts down on the one
-- signal every path shares, the player's `UNIT_SPELLCAST_SUCCEEDED` for its spell (never a
-- settlement too, or one craft counts twice). It records and never acts. The private frame
-- listens for the player alone, and only while the queue holds a row a cast names: a
-- spell-keyed row, or an item-keyed one of the separate enchanting window by the name the
-- game casts it under, cast with that window open (no press here makes those, so no
-- settlement counts them).
local castFrame, castArmed = nil, false

castIndexNow = function()
    if not castIndex.dirty then return castIndex end
    local spells, named = {}, false
    local store = storedQueue()
    for index = 1, store and #store.rows or 0 do
        local row = readableRow(store.rows[index])
        if row ~= nil then
            local id = tonumber(row.key:match("^s:(%d+)$"))
            if id ~= nil then spells[id] = row.key end
            if row.castName ~= nil then named = true end
        end
    end
    castIndex.spells, castIndex.named, castIndex.dirty = spells, named, false
    return castIndex
end

local function castSpellName(id)
    local ns = rawget(_G, "C_Spell")
    if type(ns) == "table" and callable(ns.GetSpellName) then
        local ok, name = pcall(ns.GetSpellName, id)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    if callable(_G.GetSpellInfo) then
        local ok, name = pcall(_G.GetSpellInfo, id)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return nil
end

-- How far down the enchanting window's list a cast is looked for.
local ENCHANTING_ROWS_MAX = 500

-- Whether a cast of `name` (spell `id`) is the enchanting window's craft of it: the window
-- open on the row's line and, where the client links a craft to its spell
-- (`GetCraftRecipeLink`'s `enchant:<id>`), that craft casting this spell. A product can
-- cast its recipe's name (an oil applied to a weapon), and that use is no craft.
local function enchantingCraftCast(id, name, line)
    local ok, open, rank, maxRank =
        BBB.ClientCallAll(rawget(_G, "GetCraftDisplaySkillLine"))
    if not ok or type(open) ~= "string" or open == "" or open == "UNKNOWN" then
        return false
    end
    if tonumber(rank) == 0 and tonumber(maxRank) == 0 then return false end
    if line ~= nil and open ~= line then return false end
    local recipeLink = rawget(_G, "GetCraftRecipeLink")
    if not callable(recipeLink) then return true end
    local count = tonumber(BBB.ClientCall(rawget(_G, "GetNumCrafts"))) or 0
    if count > ENCHANTING_ROWS_MAX then count = ENCHANTING_ROWS_MAX end
    for index = 1, count do
        if BBB.ClientCall(rawget(_G, "GetCraftInfo"), index) == name then
            local link = BBB.ClientCall(recipeLink, index)
            local linked = type(link) == "string"
                and tonumber(link:match("Henchant:(%d+)") or link:match("Hspell:(%d+)")) or nil
            if linked ~= nil then return linked == id end
            return true
        end
    end
    return false
end

local function queuedSpell(spellId)
    local id = tonumber(spellId)
    if id == nil then return nil end
    local casts = castIndexNow()
    local key = casts.spells[id]
    if key ~= nil then return key end
    if not casts.named then return nil end
    local store = storedQueue()
    local name = store ~= nil and castSpellName(id) or nil
    if name == nil then return nil end
    for index = 1, #store.rows do
        local row = readableRow(store.rows[index])
        if row ~= nil and row.castName == name and enchantingCraftCast(id, name, row.line) then
            return row.key
        end
    end
    return nil
end

-- A craft the task list's press made is the task's (CraftAdapter.lua books it there), so
-- it does not also count down the player's own row: one list, two origins, never summed.
local function planLaneCast(spellId, castGUID)
    if not callable(BBB.CraftCastIsPlanLane) then return false end
    local ok, answer = pcall(BBB.CraftCastIsPlanLane, BBB, spellId, castGUID)
    return ok and answer == true
end

local function onCastEvent(frame, event, unit, castGUID, spellId)
    if event ~= "UNIT_SPELLCAST_SUCCEEDED" then return end
    local index = castIndexNow()
    if next(index.spells) == nil and not index.named then
        -- Nothing queued a cast can name: the watch stands down until a queue write arms it.
        if callable(frame.UnregisterEvent) then
            pcall(frame.UnregisterEvent, frame, "UNIT_SPELLCAST_SUCCEEDED")
        end
        castArmed = false
        return
    end
    -- A secret unit or spell id is one this file cannot compare or key a table with.
    if BBB.PlainValue(unit) ~= "player" or type(BBB.PlainValue(spellId)) ~= "number" then return end
    local key = queuedSpell(spellId)
    if key == nil then return end
    if planLaneCast(spellId, castGUID) then return end
    BBB:CraftQueueRecordCrafted(key, 1)
    if callable(BBB.RefreshCraftingSection) then pcall(BBB.RefreshCraftingSection, BBB) end
end

local function queueHasSpellRows()
    local store = storedQueue()
    if store == nil then return false end
    for index = 1, #store.rows do
        local row = readableRow(store.rows[index])
        if row ~= nil and (row.key:match("^s:") or row.castName ~= nil) then return true end
    end
    return false
end

armCastWatch = function(_self)
    if castArmed then return true end
    if not queueHasSpellRows() then return false end
    if castFrame == nil then
        if not callable(_G.CreateFrame) then return false end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" or not callable(frame.SetScript) then
            return false
        end
        frame:SetScript("OnEvent", onCastEvent)
        castFrame = frame
    end
    local registered
    if callable(castFrame.RegisterUnitEvent) then
        registered = pcall(castFrame.RegisterUnitEvent, castFrame,
            "UNIT_SPELLCAST_SUCCEEDED", "player")
    elseif callable(castFrame.RegisterEvent) then
        registered = pcall(castFrame.RegisterEvent, castFrame, "UNIT_SPELLCAST_SUCCEEDED")
    end
    castArmed = registered == true
    return castArmed
end

-- ── The known recipes ───────────────────────────────────────────────────────

local function storedKnown()
    local db = charDb(false)
    local store = db and db.craftKnown or nil
    if type(store) ~= "table" then return nil end
    return store
end

-- The name an expansion group is written under: a line name the string's own
-- separator cannot split.
local function validChild(name)
    return validLine(name) and not name:find(",", 1, true)
end

-- One stored line read into its groups. The keys string's tokens: a key; `*s:2`, a key
-- the walk read as cast on a target; and `>Child`, which opens one Retail expansion's
-- keys. Answers `own`, `kids` ({ name, keys }), `cast` and `all`; a token outside that
-- grammar is skipped, never carried forward.
local function readLine(entry)
    local line = { own = {}, kids = {}, cast = {}, all = {} }
    if type(entry) ~= "table" or type(entry.keys) ~= "string" then return line end
    local into, byName, seenKey = line.own, {}, {}
    for token in entry.keys:gmatch("[^,]+") do
        local child = token:match("^>(.+)$")
        if child ~= nil then
            into = nil
            if validChild(child) then
                if byName[child] == nil then
                    byName[child] = {}
                    line.kids[#line.kids + 1] = { name = child, keys = byName[child] }
                end
                into = byName[child]
            end
        elseif into ~= nil then
            local key = token:match("^%*(.+)$") or token
            if validKey(key) then
                into[#into + 1] = key
                if key ~= token then line.cast[key] = true end
                if not seenKey[key] then
                    seenKey[key] = true
                    line.all[#line.all + 1] = key
                end
            end
        end
    end
    return line
end

-- One reading per stored string, kept until the string changes: a line runs to thousands
-- of keys and the surfaces ask per row per paint. Weak-keyed; callers must not mutate it.
local readings = setmetatable({}, { __mode = "k" })

local function parsedLine(entry)
    if type(entry) ~= "table" then return readLine(nil) end
    local cached = readings[entry]
    if cached ~= nil and cached.text == entry.keys then return cached.line end
    local line = readLine(entry)
    readings[entry] = { text = entry.keys, line = line }
    return line
end

-- The keys one stored line holds, in order, validated, each once.
local function lineKeys(entry)
    return parsedLine(entry).all
end

--- Every profession line this character has a stored recipe index for, sorted.
function BBB:CraftKnownLines()
    local out = {}
    local store = storedKnown()
    if store == nil then return out end
    for line, entry in pairs(store) do
        if validLine(line) and type(entry) == "table" then out[#out + 1] = line end
    end
    table.sort(out)
    return out
end

--- The recipes this character knows, as `{ { key, line }, ... }`: one line's, or
--- every line's (sorted by line) when `line` is nil. A key two lines both list is
--- answered once, under the first line.
function BBB:CraftKnownRecipes(line)
    local out, seen = {}, {}
    local store = storedKnown()
    if store == nil then return out end
    local lines = line ~= nil and { line } or self:CraftKnownLines()
    for _, name in ipairs(lines) do
        for _, key in ipairs(lineKeys(store[name])) do
            if not seen[key] then
                seen[key] = true
                out[#out + 1] = { key = key, line = name }
            end
        end
    end
    return out
end

--- The profession line that lists `key` for this character, or nil.
function BBB:CraftKnownLineOf(key)
    if not validKey(key) then return nil end
    for _, entry in ipairs(self:CraftKnownRecipes()) do
        if entry.key == key then return entry.line end
    end
    return nil
end

--- Whether this character's own walk read `key` as cast on a target (an enchant). The
--- client answers a Retail recipe's type only while its window is loaded, so the walk's
--- reading is what a surface asks later.
function BBB:CraftKnownOnTarget(key)
    if not validKey(key) then return false end
    local store = storedKnown()
    if store == nil then return false end
    for line, entry in pairs(store) do
        if validLine(line) and parsedLine(entry).cast[key] then return true end
    end
    return false
end

-- The profession names the client says this character has (`GetProfessions`), as a set,
-- or nil where the enumeration is absent, raises, lists nothing or leaves a slot unnamed:
-- an enumeration that cannot say what the character has removes nothing.
local function heldProfessions()
    local list, info = rawget(_G, "GetProfessions"), rawget(_G, "GetProfessionInfo")
    if not callable(list) or not callable(info) then return nil end
    -- Up to six slots (two professions, archaeology, fishing, cooking, first aid),
    -- any of them nil, so each is read by position rather than walked to a hole.
    local slots = { pcall(list) }
    if not slots[1] then return nil end
    local held, any = {}, false
    for slot = 2, 7 do
        if slots[slot] ~= nil then
            local ok, name = pcall(info, slots[slot])
            if not ok or not validLine(name) then return nil end
            held[name], any = true, true
        end
    end
    return any and held or nil
end

-- Typed prices of recipes the index names before a write, and their drop once it names
-- them no more (the typed-price section below).
local typedListed, forgetUnlisted

-- A stored keys string without the keys in `drop`; an expansion marker left with no key
-- goes with them.
local function withoutKeys(text, drop)
    local out, marker = {}, nil
    for token in text:gmatch("[^,]+") do
        if token:sub(1, 1) == ">" then
            marker = token
        elseif not drop[token:match("^%*(.+)$") or token] then
            if marker ~= nil then out[#out + 1], marker = marker, nil end
            out[#out + 1] = token
        end
    end
    return table.concat(out, ",")
end

-- ── This account's other characters ─────────────────────────────────────────
-- `global.recipesKnown` (Retail and WoW Forever): each character's copy of its own index,
-- written wherever the index is and by the identity pass, under the character's key once the
-- game names it, so another character's To learn view can say who already knows a recipe.
-- Kept on this computer: nothing uploads, exports, draws or shares it. Re-creatable: a
-- character's copy comes back at its next login. On WoW Forever one more line says which writs it
-- has handed in (`WRITS`, CraftFavor.lua's text). Past the characters' cap the copy written
-- longest ago goes, never this character's; a copy holds the index's lines in name order to
-- the line ceiling and its keys to the key bytes a character, cut at a key, less a line of a
-- profession the game no longer names.
local KNOWN_BY = { CHARACTERS = 20, LINES = 24, CHARS = 20000, VERSION = 1, KEY_BYTES = 160,
    WRITS = "@writs" }

function KNOWN_BY.cap(name, ceiling)
    return math.min(cap(name, ceiling), ceiling)
end

function KNOWN_BY.offered()
    local read = BBB.GetGameVersion
    if not callable(read) then return false end
    local ok, version = pcall(read, BBB)
    return ok and (version == "retail" or version == "forever")
end

-- This character's key, `<REGION>/<Realm>/<Name>`, or nil while the game names none.
function KNOWN_BY.who()
    if not callable(BBB.KnownCharacterKey) then return nil end
    local ok, key = pcall(BBB.KnownCharacterKey, BBB)
    key = ok and BBB.PlainValue(key) or nil
    if type(key) ~= "string" or #key > KNOWN_BY.KEY_BYTES or key:find("[|\r\n]")
        or not key:find("^[^/]+/[^/]+/.") then
        return nil
    end
    return key
end

-- The store, created only by a write; nil where it holds a shape this build did not write.
function KNOWN_BY.store(create)
    local g = BBB.db and BBB.db.global
    if type(g) ~= "table" then return nil end
    local store = g.recipesKnown
    if store == nil then
        if not create then return nil end
        store = { v = KNOWN_BY.VERSION }
        g.recipesKnown = store
    end
    if type(store) ~= "table" or store.v ~= KNOWN_BY.VERSION then return nil end
    return store
end

-- This character's index as its copy holds it: `{ [line] = keys }` and how many lines.
function KNOWN_BY.copy()
    local known = storedKnown() or {}
    -- A line the game named and no longer names is a profession dropped, as the readers read it.
    local held = heldProfessions()
    local names = {}
    for line, entry in pairs(known) do
        if validLine(line) and type(entry) == "table" and type(entry.keys) == "string"
            and not (held ~= nil and entry.held == true and not held[line]) then
            names[#names + 1] = line
        end
    end
    table.sort(names)
    local limit = KNOWN_BY.cap("RECIPES_KNOWN_MAX_CHARS", KNOWN_BY.CHARS)
    local most = KNOWN_BY.cap("RECIPES_KNOWN_MAX_LINES", KNOWN_BY.LINES)
    local out, count, used = {}, 0, 0
    local writs = callable(BBB.FavorWritsText) and BBB:FavorWritsText(BBB:CraftKnownWrits(KNOWN_BY.who()))
    if writs and #writs < limit then
        out[KNOWN_BY.WRITS], count, used = writs, 1, #writs + 1
    end
    for _, line in ipairs(names) do
        if count >= most or used >= limit then break end
        local tokens, marker = {}, nil
        for token in known[line].keys:gmatch("[^,]+") do
            if token:sub(1, 1) == ">" then
                marker = token
            elseif validKey(token:match("^%*(.+)$") or token) then
                local cost = #token + 1 + (marker and #marker + 1 or 0)
                if used + cost > limit then
                    used = limit
                    break
                end
                if marker then tokens[#tokens + 1], marker = marker, nil end
                tokens[#tokens + 1] = token
                used = used + cost
            end
        end
        if #tokens > 0 then
            out[line] = table.concat(tokens, ",")
            count = count + 1
        end
    end
    return out, count
end

-- Past the characters' cap, the copy written longest ago goes; never `keep`.
function KNOWN_BY.evict(store, keep)
    local limit = KNOWN_BY.cap("RECIPES_KNOWN_MAX_CHARACTERS", KNOWN_BY.CHARACTERS)
    while true do
        local n, oldest, oldestAt = 0, nil, nil
        for key, entry in pairs(store) do
            if type(key) == "string" and type(entry) == "table" then
                n = n + 1
                local at = positiveInt(entry.at) or 0
                if key ~= keep and (oldest == nil or at < oldestAt or (at == oldestAt and key < oldest)) then
                    oldest, oldestAt = key, at
                end
            end
        end
        if n <= limit or oldest == nil then return end
        store[oldest] = nil
    end
end

-- Write this character's copy as its index stands. Answers whether the copy was written.
function KNOWN_BY.mirror()
    if not KNOWN_BY.offered() then return false end
    local who = KNOWN_BY.who()
    if who == nil then return false end
    local lines, count = KNOWN_BY.copy()
    local store = KNOWN_BY.store(count > 0)
    if store == nil then return false end
    if count == 0 then
        store[who] = nil
        return true
    end
    local entry = { at = now() }
    for line, keys in pairs(lines) do entry[line] = keys end
    store[who] = entry
    KNOWN_BY.evict(store, who)
    return true
end

-- Whether another character is this one's to ask: one of its side's, or `sameRealm` where no
-- side is told, and not forgotten.
function KNOWN_BY.near(other, sameRealm)
    if callable(BBB.CharacterForgotten) and BBB:CharacterForgotten(other) then return false end
    local side = nil
    if callable(BBB.OnThisSide) then side = BBB:OnThisSide(other) end
    if side == nil then return sameRealm end
    return side
end

-- Whether a copy lists recipe `key`, marked as cast on a target or not.
function KNOWN_BY.lists(entry, key)
    for line, keys in pairs(entry) do
        if line ~= "at" and type(keys) == "string" then
            local padded = "," .. keys .. ","
            if padded:find("," .. key .. ",", 1, true) or padded:find(",*" .. key .. ",", 1, true) then
                return true
            end
        end
    end
    return false
end

--- Whether the character stored under `who` knows recipe `key` of the profession the client calls
--- `line`, by the copy its last login left: nil where that profession was never read there.
function BBB:CraftKnownOf(who, line, key)
    if not validKey(key) or not KNOWN_BY.offered() then return nil end
    local store = KNOWN_BY.store(false)
    local entry = store and store[who] or nil
    if type(entry) ~= "table" then return nil end
    if KNOWN_BY.lists(entry, key) then return true end
    if type(entry[line]) == "string" then return false end
    return nil
end

--- The other characters of this side (OwnCharacters.lua), or where no side is told of this
--- character's region and realm, whose copy lists recipe `key`: their names, newest copy first.
--- Never the character logged in, nor one the player forgot; empty where nobody else does, on
--- the Classic manifests, or where the store cannot be read.
function BBB:CraftKnownBy(key)
    local out = {}
    if not validKey(key) or not KNOWN_BY.offered() then return out end
    local who = KNOWN_BY.who()
    local store = who and KNOWN_BY.store(false) or nil
    if store == nil then return out end
    local region, realm = who:match("^([^/]+)/([^/]+)/")
    local found = {}
    for other, entry in pairs(store) do
        if type(other) == "string" and other ~= who and type(entry) == "table" then
            local r, m, name = other:match("^([^/]+)/([^/]+)/(.+)$")
            if KNOWN_BY.lists(entry, key) and KNOWN_BY.near(other, r == region and m == realm) then
                found[#found + 1] = { name = name, at = positiveInt(entry.at) or 0 }
            end
        end
    end
    table.sort(found, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.name < b.name
    end)
    for index, f in ipairs(found) do out[index] = f.name end
    return out
end

--- Which writs the character stored under `key` has handed in, as its copy holds them
--- (BBB:FavorWritsText), or nil.
function BBB:CraftKnownWrits(key)
    local store = key ~= nil and KNOWN_BY.store(false) or nil
    local entry = store and store[key]
    local text = type(entry) == "table" and entry[KNOWN_BY.WRITS] or nil
    return type(text) == "string" and text or nil
end

--- The copy of a character the player forgot goes (OwnCharacters.lua).
function BBB:DropKnownRecipes(key)
    local store = KNOWN_BY.store(false)
    if store ~= nil and type(store[key]) == "table" then store[key] = nil end
end

--- The identity pass's hook (IdentityRepair.lua): this character's copy written once the game
--- names it. Answers how many copies it wrote.
function BBB:CraftKnownMirror()
    local ok, wrote = pcall(KNOWN_BY.mirror)
    return (ok and wrote) and 1 or 0
end

-- Record one line's keys. A walk that ran to the end over a view listing everything the
-- line holds (`complete`, from `authoritative`) replaces the line's index; the modern
-- window's (`heal`) also takes the keys it filed off every other line, since a recipe has
-- one profession and only that window misfiled. Any other walk only adds, since what a
-- partial or narrowed read missed is not gone. `child` is the
-- Retail expansion walked: only its group (and keys filed under no expansion, which
-- cannot be told apart) is replaced.
local function writeKnown(line, rows, complete, child, heal)
    if not validLine(line) or type(rows) ~= "table" then return false end
    -- An expansion the string cannot name is filed as the line's own, and only adds.
    if child ~= nil and not validChild(child) then child, complete = nil, false end
    local store = storedKnown()
    local old = parsedLine(store and store[line] or nil)
    local typedBefore = typedListed()
    local walked, read, cast = {}, {}, {}
    for index = 1, #rows do
        local row = rows[index]
        local key = type(row) == "table" and row.key or nil
        if validKey(key) and not read[key] then
            read[key] = true
            walked[#walked + 1] = key
            -- The walk's own reading of what the recipe makes: a legacy row's
            -- `produces`, or the modern schematic's enchant type.
            cast[key] = row.produces == "target" or row.castsOnTarget == true
        end
    end
    local function merged(prior)
        local out = {}
        if not complete then
            for index = 1, #prior do out[#out + 1] = prior[index] end
        end
        for index = 1, #walked do out[#out + 1] = walked[index] end
        return out
    end
    -- The groups in the order the bound keeps them: the walk's own first.
    local groups
    if child == nil then
        groups = { { keys = merged(old.own) } }
        for _, kid in ipairs(old.kids) do groups[#groups + 1] = kid end
    else
        local prior = {}
        for _, kid in ipairs(old.kids) do
            if kid.name == child then prior = kid.keys end
        end
        groups = { { name = child, keys = merged(prior) } }
        for _, kid in ipairs(old.kids) do
            if kid.name ~= child then groups[#groups + 1] = kid end
        end
        if not complete then groups[#groups + 1] = { keys = old.own } end
    end
    if #groups[1].keys == 0 then return false end
    -- Bounded at a KEY boundary: a key cut in half is a different recipe. A key two
    -- groups list is kept once, in the first.
    local limit = knownCharsMax()
    local used, kept, taken, full = 0, {}, {}, false
    -- Keys the bound or the line cap leaves out are still known: their typed prices stay.
    local spared = {}
    for _, group in ipairs(groups) do
        if full then break end
        local tokens = {}
        local marker = group.name ~= nil and (">" .. group.name) or nil
        local groupUsed = used
        if marker ~= nil then
            groupUsed = groupUsed + #marker + (groupUsed > 0 and 1 or 0)
        end
        for _, key in ipairs(group.keys) do
            if not taken[key] then
                local bound = cast[key]
                if not read[key] then bound = old.cast[key] == true end
                local token = bound and ("*" .. key) or key
                local extra = #token + (groupUsed > 0 and 1 or 0)
                if groupUsed + extra > limit then
                    full = true
                    break
                end
                taken[key] = true
                tokens[#tokens + 1] = token
                groupUsed = groupUsed + extra
            end
        end
        if #tokens > 0 then
            used = groupUsed
            kept[#kept + 1] = { marker = marker, tokens = tokens }
        end
    end
    for _, group in ipairs(groups) do
        for _, key in ipairs(group.keys) do
            if not taken[key] then spared[key] = true end
        end
    end
    -- The line's own keys lead, since a key before any `>` is the line's.
    local parts = {}
    for pass = 1, 2 do
        for _, group in ipairs(kept) do
            if (group.marker == nil) == (pass == 1) then
                if group.marker ~= nil then parts[#parts + 1] = group.marker end
                for _, token in ipairs(group.tokens) do parts[#parts + 1] = token end
            end
        end
    end
    local db = charDb(true)
    if type(db.craftKnown) ~= "table" then db.craftKnown = {} end
    store = db.craftKnown
    local wasHeld = type(store[line]) == "table" and store[line].held == true
    -- A dropped profession's window never opens again to replace its line, but the
    -- enumeration names professions, not every recipe window (Runeforging, Poisons and
    -- Forever's First Aid have no slot). So only a `held` line the enumeration stops naming
    -- goes, never the one just written; a just-walked line it does not name loses `held`.
    local held = heldProfessions()
    local mark = wasHeld
    if held ~= nil then mark = held[line] == true end
    store[line] = { at = now(), keys = table.concat(parts, ","), held = mark or nil }
    if heal then
        local claimed = {}
        for key in pairs(read) do
            if taken[key] then claimed[key] = true end
        end
        -- A line left with none of its own goes.
        for name, entry in pairs(store) do
            if name ~= line and type(entry) == "table" and type(entry.keys) == "string" then
                local left = withoutKeys(entry.keys, claimed)
                if left ~= entry.keys then
                    if left == "" then store[name] = nil else entry.keys = left end
                end
            end
        end
    end
    if held ~= nil then
        for name, entry in pairs(store) do
            if name ~= line and type(entry) == "table" then
                if held[name] then
                    entry.held = true
                elseif entry.held == true then
                    store[name] = nil
                end
            end
        end
    end
    -- The line cap: the index is re-creatable, so past it the line seen longest ago
    -- goes (it comes back the next time that window opens). Never the one just
    -- written.
    local lines = {}
    for name, entry in pairs(store) do
        if name ~= line then lines[#lines + 1] = { name = name, at = type(entry) == "table"
            and positiveInt(entry.at) or 0 } end
    end
    while #lines + 1 > knownLinesMax() and #lines > 0 do
        local oldest = 1
        for index = 2, #lines do
            if lines[index].at < lines[oldest].at then oldest = index end
        end
        for _, key in ipairs(lineKeys(store[lines[oldest].name])) do spared[key] = true end
        store[lines[oldest].name] = nil
        table.remove(lines, oldest)
    end
    forgetUnlisted(typedBefore, spared)
    pcall(KNOWN_BY.mirror)
    return true
end

-- ── The live window, one bounded read per frame ─────────────────────────────
-- One walk per profession window, never per paint, `PROFESSIONS_ROWS_PER_TICK` rows a
-- read: the first in the asking call, the rest through zero-delay timers (a read, which is
-- all a timer may pace). The rows outlive the window because they carry the client's
-- recipe names; `epoch` voids a continuation for a window since left, `shut` is the profession of a
-- list read on after its window closed, and `seen` / `families` keep every line walked this session.
local live = { line = nil, named = false, rows = nil, cursor = 1, done = false,
    pending = false, epoch = 0, family = nil, startView = nil, collapsed = false,
    viewUnknown = false, child = nil, learnt = false, unlearned = nil,
    head = nil, confirmed = true, confirming = false, holds = 0, cut = false, again = 0,
    moved = false, shut = nil }
local seen = {}
local families = {}
-- Retail's recipes a walked window listed as not learned, by line, for CraftLearn.lua:
-- session memory only, never stored, indexed or uploaded.
local seenUnlearned = {}

local function unlearnedWanted(self)
    if not callable(self.CraftLearnOffered) or not callable(self.GetGameVersion) then
        return false
    end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "retail"
end

local function rowsPerRead()
    local n = tonumber(BBB.StoredBound(BBB.PROFESSIONS_ROWS_PER_TICK, 10))
    if not n or n ~= n or n < 1 or n == math.huge then return 10 end
    return math.floor(n)
end

-- How many of the window's indexes one read accounted for (rows plus the four unproduced
-- kinds, `CaptureCraftSchematics`'s partition), so the next read starts where this stopped.
local function coveredRows(result)
    local skipped = type(result.skipped) == "table" and result.skipped or {}
    return (tonumber(result.read) or 0) + (tonumber(skipped.header) or 0)
        + (tonumber(skipped.unlearnt) or 0) + (tonumber(skipped.unreadableLearned) or 0)
        + (tonumber(skipped.unreadable) or 0)
end

-- The write lane addresses a legacy list by index, and this walk is the only reader of
-- the client's list positions (the schematic store holds none), so the seats it saw go to
-- CraftAdapter.lua here. Feature-detected.
local function rememberSeats(self, rows)
    if not callable(self.CraftRememberIndex) then return 0 end
    local seeded = 0
    for position = 1, #rows do
        local row = rows[position]
        local index = type(row) == "table" and tonumber(row.index) or nil
        local spellId = type(row) == "table" and tonumber(row.recipeID) or nil
        local itemId = type(row) == "table" and tonumber(row.resultItemId) or nil
        if index ~= nil and (spellId ~= nil or itemId ~= nil) then
            local ok, stored = pcall(self.CraftRememberIndex, self, spellId, itemId, index)
            if ok and stored then seeded = seeded + 1 end
        end
    end
    return seeded
end

-- The open window's line, and its expansion CHILD where the client names one apart
-- from it (`BBB:CraftOpenLineNames`).
local function openLine(self)
    local read = callable(self.CraftOpenLineNames) and self.CraftOpenLineNames
        or self.CraftOpenLine
    if not callable(read) then return nil end
    local ok, name, child = pcall(read, self)
    if ok and validLine(name) then return name, validLine(child) and child or nil end
    return nil
end

-- ── What a walk was a view of ──────────────────────────────────────────────
-- The legacy list is the filtered, collapsed list the player sees, so a legacy walk
-- replaces a line's index only when the filter reads (`BBB:ProfessionsLegacyViewSample`)
-- stayed unnarrowed from first read to last and no header was collapsed; unknown only
-- adds. A modern walk (`GetAllRecipeIDs`, filter-blind) is whole; a craft-window walk
-- only adds (Professions.lua's `viewFor` rule).
local function legacyView(self)
    if not callable(self.ProfessionsLegacyViewSample) then return nil end
    local ok, sample = pcall(self.ProfessionsLegacyViewSample, self)
    if ok and type(sample) == "table" then return sample end
    return nil
end

local function authoritative(self)
    if live.family == "modern" then return true end
    if live.family ~= "legacy" or live.collapsed or live.viewUnknown then return false end
    local first, last = live.startView, legacyView(self)
    if first == nil or last == nil then return false end
    if not first.readable or not last.readable then return false end
    if first.filtered or last.filtered then return false end
    return first.key == last.key
end

-- The indexes one legacy read covered without a row are headers, MoP's nested
-- subheaders (or unreadable); each is asked whether it is expanded, the one narrowing
-- the filter reads cannot see. MoP collapses a subheader as it does a header.
local function noteCollapsed(first, covered, rows)
    local produced = {}
    for index = 1, #rows do
        local row = rows[index]
        local at = type(row) == "table" and tonumber(row.index) or nil
        if at ~= nil then produced[at] = true end
    end
    for index = first, first + covered - 1 do
        if not produced[index] then
            local ok, name, kind, _, expanded = BBB.ClientCallAll(_G.GetTradeSkillInfo, index)
            if not ok or type(name) ~= "string" then
                live.viewUnknown = true
            elseif (kind == "header" or kind == "subheader") and (expanded == false
                or expanded == nil or expanded == 0) then
                live.collapsed = true
            end
        end
    end
end

-- ── A modern list a frame behind its window ─────────────────────────────────
-- The modern window names a newly clicked profession before its list follows (WoW Forever
-- switches in place, with no event), so a read in that gap holds the profession shown
-- before. A modern walk reads nothing while the client says the list is changing or not
-- ready, nor while the list heads with the ids a confirmed walk read under another line;
-- its first rows count only once a later read finds them still heading the list, the walk
-- starting again from row one where they do not; and a walk whose list heads otherwise at
-- a later read, or at its end, files nothing.

-- The line each list's heading ids belong to, as a confirmed walk read them: one a line. And the
-- heads another player's book showed in this window since it last opened: a list still heading
-- as one of them is not read as the character's own.
local headLine, lineHead, foreignHead = {}, {}, {}

local function ownHead(line, head)
    if line == nil or head == nil or head == "" then return end
    local old, was = lineHead[line], headLine[head]
    if old ~= nil and old ~= head and headLine[old] == line then headLine[old] = nil end
    if was ~= nil and was ~= line and lineHead[was] == head then lineHead[was] = nil end
    lineHead[line], headLine[head] = head, line
end

-- Reads held back and walks started over before a walk ends where it stands, so a client
-- that never settles is not asked every frame for ever.
local HOLD_READS = 120

local function listSettling()
    local api = rawget(_G, "C_TradeSkillUI")
    if type(api) ~= "table" then return false end
    if BBB.PlainValue(BBB.ClientCall(api.IsDataSourceChanging)) == true then return true end
    return BBB.PlainValue(BBB.ClientCall(api.IsTradeSkillReady)) == false
end

-- The ids heading the modern list, each with its learned flag, joined ("" for an empty list),
-- or nil where the enumeration, an id or a flag reads as a secret or cannot be read. Another
-- player's book of the same profession lists the same ids; only the flags tell them apart.
local function listHead(count)
    local api = rawget(_G, "C_TradeSkillUI")
    local ids = type(api) == "table" and BBB.ClientCall(api.GetAllRecipeIDs) or nil
    if type(ids) ~= "table" then return nil end
    local info = callable(api.GetRecipeInfo) and api.GetRecipeInfo or nil
    local parts = {}
    for index = 1, count do
        local held = ids[index]
        if type(held) == "nil" then break end
        local id = BBB.PlainValue(held)
        if id == nil then return nil end
        local flag = "?"
        local row = info ~= nil and BBB.ClientCall(info, id) or nil
        if type(row) == "table" and type(row.learned) ~= "nil" then
            local learned = BBB.PlainValue(row.learned)
            if learned == nil then return nil end
            flag = learned == true and "1" or "0"
        end
        parts[index] = tostring(id) .. ":" .. flag
    end
    return table.concat(parts, ",")
end

local function holdRead()
    live.holds = live.holds + 1
    if live.holds >= HOLD_READS then live.done, live.cut = true, true end
    return live.done
end

-- Whether a modern read may go ahead now; false where it is held back, the walk is over,
-- or the read that was owed only confirmed the first rows.
-- Reads an in-place switch holds while the list still heads as it did when the switch was seen;
-- past them the list is taken as the new line's, the client having switched it before the ask.
local SWITCH_HOLD = 8

local function modernReadable(window)
    if listSettling() then
        holdRead()
        return false
    end
    local head = listHead(window)
    if head == nil then
        holdRead()
        return false
    end
    if live.cursor > 1 then
        if head == live.head then
            if not live.confirmed then
                live.confirmed = true
                ownHead(live.line, head)
            end
        elseif live.confirmed then
            -- The list moved under a walk part read: its rows cannot be told apart.
            live.confirmed, live.moved, live.done = false, true, true
            return false
        else
            live.rows, live.unlearned, live.cursor, live.confirming = {}, nil, 1, false
            if holdRead() then return false end
        end
    end
    if live.cursor == 1 then
        if live.switchHead ~= nil then
            if head == live.switchHead and live.switchHolds < SWITCH_HOLD then
                live.switchHolds = live.switchHolds + 1
                return false
            end
            live.switchHead = nil
        end
        if head ~= "" and foreignHead[head] then
            holdRead()
            return false
        end
        local owner = head ~= "" and headLine[head] or nil
        if owner ~= nil and owner ~= live.line then
            if live.holds + 1 < HOLD_READS then
                holdRead()
                return false
            end
            -- Still heading this window after every held read, the list is this line's own.
            headLine[head], live.holds = nil, 0
            if lineHead[owner] == head then lineHead[owner] = nil end
        end
        live.head = head
    end
    if live.confirming then
        live.done = true
        return false
    end
    return true
end

-- The walk ended: keep its rows for the session, record the line's keys, and let the
-- view repaint once. Rows whose first no later read confirmed may be the profession shown
-- before, so none of them is kept; a walk that ended where it stood only adds.
local function finishWalk(self)
    if not live.confirmed then
        live.rows = {}
    else
        local rows = live.rows or {}
        local modern = live.family == "modern" and live.named
        if modern then ownHead(live.line, live.head) end
        local line = self:CraftLiveLine()
        if line ~= nil then
            seen[line] = rows
            families[line] = live.family
            if live.unlearned ~= nil then seenUnlearned[line] = live.unlearned end
        end
        if live.named then
            local name, child = openLine(self)
            local complete = not live.cut and name == live.line and child == live.child
                and authoritative(self) and self:CraftForeignRead() == nil
            local known = storedKnown()
            local first = known == nil or known[live.line] == nil
            pcall(writeKnown, live.line, rows, complete, live.child, complete and modern)
            if first and callable(self.LevelingRecipesRead) then pcall(self.LevelingRecipesRead, self) end
        end
    end
    queueMoved()
    if callable(self.RefreshCraftingSection) then pcall(self.RefreshCraftingSection, self) end
end

-- What this session's own reads found of each learnt recipe's cooldown (Retail and WoW
-- Forever), spell -> when it ends on the server clock, or false where a read found none left
-- and none was seen running: whatever an upload consent says, never stored.
local cooldownSeen = {}

-- The longest a global cooldown runs. No recipe's cooldown is that short, so a read no longer
-- is the global cooldown on a client that does not flag it, and counts as no read.
local GLOBAL_COOLDOWN_SECONDS = 1.5

local function noteCooldown(self, spell)
    local id = positiveInt(spell, MAX_KEY_ID)
    if id == nil or BBB.FIRST_OPEN ~= true or not callable(self.ProfessionCooldownSeconds) then
        return
    end
    local ok, seconds = pcall(self.ProfessionCooldownSeconds, self, id)
    seconds = ok and BBB.PlainValue(seconds) or nil
    local at = now()
    if type(seconds) ~= "number" or seconds ~= seconds or seconds < 0 or seconds >= MAX_STORED_INT
        or at == 0 or (seconds > 0 and seconds <= GLOBAL_COOLDOWN_SECONDS) then
        return
    end
    local held = cooldownSeen[id]
    if seconds > 0 then
        cooldownSeen[id] = math.floor(at + seconds)
    elseif type(held) == "number" then
        if held > at then cooldownSeen[id] = at end
    else
        cooldownSeen[id] = false
    end
end

local function readWindow(self)
    if not callable(self.CaptureCraftSchematics) then
        live.done = true
        return
    end
    local window = rowsPerRead()
    if live.family == "modern" and live.named and not modernReadable(window) then return end
    local room = nil
    if unlearnedWanted(self) then
        live.unlearned = live.unlearned or {}
        room = cap("CRAFT_LEARN_MAX_ROWS", 600) - #live.unlearned
    end
    local read, result = pcall(self.CaptureCraftSchematics, self,
        { limit = window, startIndex = live.cursor, unlearned = room })
    if not read or type(result) ~= "table" or type(result.rows) ~= "table" then
        -- Broken off part way, the walk read only some of the list: it only adds.
        if not read and type(BBB.NoteFault) == "function" then
            BBB.NoteFault("data", result, "recipe walk")
        end
        live.done, live.cut = true, true
        return
    end
    live.rows = live.rows or {}
    for index = 1, #result.rows do
        live.rows[#live.rows + 1] = result.rows[index]
        -- Only a window the client names is open; an enumeration outliving it says nothing.
        local row = result.rows[index]
        if live.named and type(row) == "table" then noteCooldown(self, row.recipeID) end
    end
    if room ~= nil and type(result.unlearned) == "table" then
        for index = 1, math.min(#result.unlearned, room) do
            live.unlearned[#live.unlearned + 1] = result.unlearned[index]
        end
    end
    rememberSeats(self, result.rows)
    local covered = coveredRows(result)
    -- The reader decides its family per read; a walk that changed family under it is
    -- not one view of one list.
    if result.family ~= nil and live.family ~= nil and result.family ~= live.family then
        live.viewUnknown = true
    end
    if live.family == "legacy" then noteCollapsed(live.cursor, covered, result.rows) end
    live.cursor = live.cursor + covered
    -- A window that covered fewer indexes than it asked for is the end of the list; a walk
    -- whose first rows are not confirmed yet reads once more first.
    if covered < window then
        if live.confirmed or covered == 0 then live.done = true else live.confirming = true end
        -- A list that moved since the walk began was read in part as another; only a walk
        -- that read its end is asked, since a closed window's list outlives it unmoved.
        if live.done and live.confirmed and live.family == "modern" and live.named
            and listHead(window) ~= live.head then
            live.confirmed, live.moved = false, true
        end
    end
end

local continueLive

continueLive = function(self)
    if live.done or live.pending then return end
    local timer = rawget(_G, "C_Timer")
    local after = type(timer) == "table" and timer.After or nil
    if not callable(after) then return end
    local epoch = live.epoch
    live.pending = true
    local scheduled = pcall(after, 0, function()
        if live.epoch ~= epoch then return end
        live.pending = false
        -- WoW Forever fires no event when the player clicks another profession: where the
        -- window no longer names this walk's line, the walk ends on what it read (which
        -- only adds, and only once confirmed) and the next ask walks the open window.
        local name, child = openLine(self)
        if name ~= (live.named and live.line or nil) or child ~= live.child then
            live.done, live.cut = true, true
            return finishWalk(self)
        end
        -- Another player's book opens in this window under the same profession name and can
        -- head its list as this character's does: once it shows, the walk reads no more and
        -- only adds what it read before.
        if self:CraftForeignRead() ~= nil then
            local head = listHead(rowsPerRead())
            if head ~= nil and head ~= "" then foreignHead[head] = true end
            live.done, live.cut = true, true
            return finishWalk(self)
        end
        readWindow(self)
        if not live.done then return continueLive(self) end
        finishWalk(self)
    end)
    if not scheduled then live.pending = false end
end

--- Walk the open profession window if it has not been walked yet (or `restart`), one
--- bounded window now and the rest one per frame. Answers the rows read so far for
--- the line the walk is on, which survive the window closing.
function BBB:CraftEnsureLive(restart)
    if not callable(self.CraftReadFamily) then return live.rows end
    -- Another player's book (linked, guild or order window) is never walked, and the
    -- last own window's reading stands.
    if self:CraftForeignWindow() then return live.rows end
    local ok, family = pcall(self.CraftReadFamily, self)
    -- The modern enumeration outlives its window: a list under no name is the last named window's,
    -- shut, and is read on only where that window's walk did not come to its end.
    local shut = family == "modern" and openLine(self) == nil and self:CraftLiveLine() or nil
    if not ok or family == nil or family == "none"
        or (shut ~= nil and live.named and live.done and live.confirmed and not live.cut) then
        -- A window the reader cannot walk yet (a list empty or not loaded) still owes the walk an
        -- open or a switch asked for, so the next ask that can read it walks it.
        if restart or openLine(self) ~= live.line then live.owed = true end
        return live.rows
    end
    -- An open is spent only on a walk that can read its window.
    local opened = live.opened == true
    live.opened = false
    -- The Craft window serves Enchanting and Beast Training; only the first is a recipe
    -- book (`CraftIsEnchanting()`, failing closed). A window that positively says it is
    -- not heals the line an earlier build indexed off it.
    local name, child = openLine(self)
    if family == "craft" then
        local answered, enchanting = BBB.ClientCallAll(rawget(_G, "CraftIsEnchanting"))
        if not answered or (enchanting ~= true and enchanting ~= 1) then
            local store = answered and name ~= nil and storedKnown() or nil
            if store ~= nil then
                store[name] = nil
                pcall(KNOWN_BY.mirror)
            end
            return live.rows
        end
    end
    -- Keyed by the open line, so switching profession or expansion re-reads and scrolling
    -- does not; a client that answers a family and no line name gets one walk, no index.
    local line = name or family
    -- A walk dropped because its list moved is walked again at a later ask, three times at
    -- most: an in-place switch raises no event, so a repaint's ask may be the only one.
    local again = not restart and live.done and live.moved and live.again < 3
        and live.line == line and live.child == child
    if restart or again or live.owed or live.line ~= line or live.child ~= child then
        -- Another player's book, shut, answers its list as well: none of it is the character's own.
        if name == nil and family == "modern" and foreignHead[listHead(rowsPerRead()) or ""] then
            return live.rows
        end
        -- A profession clicked in place is named before its list follows, and no event says
        -- when it has: the list as it heads now is the one shown before until it moves.
        local switched = not opened and live.line ~= nil
            and (live.line ~= line or live.child ~= child)
        live.switchHead = switched and family == "modern" and name ~= nil
            and listHead(rowsPerRead()) or nil
        live.switchHolds = 0
        live.owed = false
        live.again = again and live.again + 1 or 0
        live.line, live.named, live.rows, live.child = line, name ~= nil, {}, child
        live.shut = name == nil and shut or nil
        live.unlearned = nil
        live.cursor, live.done, live.pending = 1, false, false
        live.epoch = live.epoch + 1
        live.family, live.collapsed, live.viewUnknown = family, false, false
        live.startView = family == "legacy" and legacyView(self) or nil
        live.head, live.confirmed, live.confirming = nil, family ~= "modern" or name == nil, false
        live.holds, live.cut, live.moved = 0, false, false
    end
    if not live.done and not live.pending then
        readWindow(self)
        if live.done then
            finishWalk(self)
        else
            continueLive(self)
        end
    end
    return live.rows
end

--- The live walk's rows (the open window's, or the last one's), or nil.
function BBB:CraftLiveRows() return live.rows end

-- A recipe learned leaves the session's list at once, window or none (a trainer's learn
-- fires no walk), and joins its line's known index and the walked rows as known. WoW Forever
-- walks no such list: there the shipped book says whose recipe it is, and only a profession
-- whose recipes were read takes it, since an entry in the index is what says they were.
local function noteLearned(recipeId)
    local id = positiveInt(BBB.PlainValue(recipeId), MAX_KEY_ID)
    if id == nil then return end
    local key = "s:" .. id
    if callable(BBB.LevelingBookRow) and callable(BBB.LevelingLineName) then
        local row, lineId = BBB:LevelingBookRow(id)
        local line = lineId and BBB:LevelingLineName(lineId) or nil
        local store = validLine(line) and storedKnown() or nil
        if store ~= nil and type(store[line]) == "table" and BBB:CraftKnownLineOf(key) == nil then
            row.learned = true
            pcall(writeKnown, line, { row }, false, nil)
            local walked = line == live.line and live.rows or seen[line]
            if type(walked) == "table" then walked[#walked + 1] = row end
        end
    end
    for line, rows in pairs(seenUnlearned) do
        for index = #rows, 1, -1 do
            local row = rows[index]
            if type(row) == "table" and row.key == key then
                table.remove(rows, index)
                local learned = {}
                for field, value in pairs(row) do learned[field] = value end
                learned.learned = true
                pcall(writeKnown, line, { learned }, false, nil)
                local walked = line == live.line and live.rows or seen[line]
                if type(walked) == "table" then walked[#walked + 1] = learned end
            end
        end
    end
    local pending = live.unlearned
    for index = #(type(pending) == "table" and pending or {}), 1, -1 do
        if type(pending[index]) == "table" and pending[index].key == key then
            table.remove(pending, index)
        end
    end
    queueMoved()
end

--- Retail: the recipes each profession window walked this session listed as not learned,
--- line name to rows in `CaptureCraftSchematics`' row shape (`learned` false, `produces`
--- the read's word for what it makes). Session memory, never stored: read it only. Empty
--- on every other client.
function BBB:CraftLiveUnlearned() return seenUnlearned end

--- The profession the live walk is on, or nil: none was walked, or its list was answered with no
--- window named and none before it.
function BBB:CraftLiveLine() return live.named and live.line or live.shut end

--- When this character's recipe `spellId` comes off its cooldown, as this session's own reads
--- found it: the server time it ends, false where the last read found none left, nil where no
--- window this session showed it. Read again now while its profession window is open, but not where
--- `held` asks for the last read alone: a page asks after every recipe it lists.
function BBB:CraftRecipeCooldown(spellId, held)
    local id = positiveInt(spellId, MAX_KEY_ID)
    if id == nil or BBB.FIRST_OPEN ~= true then return nil end
    if not held and live.line ~= nil and type(live.rows) == "table" and openLine(self) == live.line
        and not self:CraftForeignWindow() then
        local key = "s:" .. id
        for index = 1, #live.rows do
            if type(live.rows[index]) == "table" and live.rows[index].key == key then
                noteCooldown(self, id)
                break
            end
        end
    end
    return cooldownSeen[id]
end

--- The read family (`modern`, `legacy` or `craft`) of `line` as a window walked this
--- session read it, or nil where no window of that line was walked. `craft` is the
--- separate enchanting window (Vanilla and TBC), which the craft lane cannot press.
function BBB:CraftLineFamily(line)
    if type(line) ~= "string" then return nil end
    if line == live.line and live.family ~= nil then return live.family end
    return families[line]
end

-- The predicates that say the open window is not this character's own book (linked,
-- guild, crafting-order), each in the modern and the older spelling; 1 counts as yes.
local FOREIGN_READS = {
    { space = "C_TradeSkillUI", name = "IsTradeSkillLinked" },
    { space = "C_TradeSkillUI", name = "IsTradeSkillGuild" },
    { space = "C_TradeSkillUI", name = "IsTradeSkillGuildMember" },
    { space = "C_TradeSkillUI", name = "IsNPCCrafting" },
    { name = "IsTradeSkillLinked" },
    { name = "IsTradeSkillGuild" },
}

--- The predicate that says the open profession window is not this character's own
--- book, by its name as the client spells it ("C_TradeSkillUI.IsNPCCrafting",
--- "IsTradeSkillLinked"), or nil where none says so. Reads only.
function BBB:CraftForeignRead()
    for _, read in ipairs(FOREIGN_READS) do
        local fn
        if read.space ~= nil then
            local space = rawget(_G, read.space)
            fn = type(space) == "table" and rawget(space, read.name) or nil
        else
            fn = rawget(_G, read.name)
        end
        if callable(fn) then
            local answer = BBB.ClientCall(fn)
            if answer == true or answer == 1 then
                return read.space ~= nil and (read.space .. "." .. read.name) or read.name
            end
        end
    end
    return nil
end

--- Whether the open profession window shows someone else's recipes (a linked
--- profession, a guild view, an order window). Reads only.
function BBB:CraftForeignWindow()
    return self:CraftForeignRead() ~= nil
end

-- The last refused capture this session (predicate, line, family, live row count, asker),
-- for `/bbb probe`'s craftread block and the menu's empty state: a misfiring predicate
-- would otherwise leave the menu empty with no reason. A capture that goes ahead clears it.
local refusal = nil

--- Record that a capture of the open window was refused because `read` (a
--- `CraftForeignRead` name) says it is another player's; `via` names who asked.
function BBB:CraftNoteCaptureRefused(read, via)
    if type(read) ~= "string" or read == "" then return end
    local family = nil
    if callable(self.CraftReadFamily) then
        local ok, answer = pcall(self.CraftReadFamily, self)
        if ok and type(answer) == "string" then family = answer end
    end
    refusal = { read = read, via = type(via) == "string" and via or nil,
        line = openLine(self), family = family,
        rows = type(live.rows) == "table" and #live.rows or 0 }
end

--- The last refused capture this session as a copy — `{ read, via, line, family,
--- rows }` — or nil where the last capture went ahead (or none was asked for).
function BBB:CraftCaptureRefusal()
    if refusal == nil then return nil end
    return { read = refusal.read, via = refusal.via, line = refusal.line,
        family = refusal.family, rows = refusal.rows }
end

--- The live row for `key` from any window walked this session, and its line.
function BBB:CraftLiveRow(key)
    if type(key) ~= "string" then return nil end
    local rows = live.rows
    if type(rows) == "table" then
        for index = 1, #rows do
            if type(rows[index]) == "table" and rows[index].key == key then
                return rows[index], self:CraftLiveLine()
            end
        end
    end
    for line, list in pairs(seen) do
        if line ~= live.line then
            for index = 1, #list do
                if type(list[index]) == "table" and list[index].key == key then
                    return list[index], line
                end
            end
        end
    end
    return nil
end

--- The profession-window hook (Professions.lua's panel listener, whatever the consent):
--- an open or a learn starts a fresh walk; a list update only where the line changed, the
--- last walk found nothing yet or a learn came before it; a close keeps what was read. A
--- learn with no window naming its line waits for the next open.
function BBB:CraftKnownCapture(event, recipeId)
    if event == "TRADE_SKILL_CLOSE" or event == "CRAFT_CLOSE" then return false end
    local learnt = event == "NEW_RECIPE_LEARNED"
    if learnt then noteLearned(recipeId) end
    -- The modern enumeration outlives the window, so a learn at a trainer would otherwise
    -- walk every recipe of a window no longer showing, filed under no line.
    if learnt and openLine(self) == nil then return false end
    armCastWatch(self)
    local foreign = self:CraftForeignRead()
    if foreign ~= nil then
        self:CraftNoteCaptureRefused(foreign, event)
        local head = listHead(rowsPerRead())
        if head ~= nil and head ~= "" then foreignHead[head] = true end
        return false
    end
    refusal = nil
    local restart = learnt or event == "TRADE_SKILL_SHOW" or event == "CRAFT_SHOW"
    if event == "TRADE_SKILL_SHOW" or event == "CRAFT_SHOW" then foreignHead = {} end
    if not restart and live.done and type(live.rows) == "table" and #live.rows == 0 then
        restart = true
    end
    -- The client may answer the recipe as learnt only by the list update after the learn.
    if not learnt and live.learnt then restart = true end
    live.learnt = learnt
    if event == "TRADE_SKILL_SHOW" or event == "CRAFT_SHOW" then live.opened = true end
    self:CraftEnsureLive(restart)
    return true
end

-- ── Figures ─────────────────────────────────────────────────────────────────
-- One resolution per item per paint through one memo; if a source open at the first read
-- has closed by a later one the memo breaks and the paint shows no figure at all (the
-- Bags.lua rule: a total mixing two sources is wrong in sum).

--- A fresh memo for one paint. `basis` "market" prices the paint's items by market value
--- first (`BBB:ItemUnitValue`'s `basis`); `basisFor`, a table of item id to "market" or
--- "buyout", decides one item's over it. Neither given, every item takes the value rule.
--- `ownScan` true (the profession window, the Crafting menu and a recipe item's tooltip):
--- on WoW Forever, under "market", an item the player's own scan read after its market
--- value takes the value rule over the player's own figures instead. On Retail and WoW
--- Forever `CraftRowMath` also makes or buys each material through it, unless the memo's
--- `make` is false, which buys every one.
function BBB:CraftQuoteMemo(basis, basisFor, ownScan)
    return { figures = {}, reads = 0, open = nil, closed = false, broken = false,
        basis = basis == "market" and "market" or nil,
        basisFor = type(basisFor) == "table" and basisFor or nil,
        ownScan = ownScan == true or nil }
end

-- Where the player's own half of `quote` (a guildmate's figure left out) is their scan, read
-- strictly after the delivered market value, and the value rule takes that scan's figure: its
-- min buyout, or its level where the min buyout is far under it, as `copper, "buyout", own`
-- (`own` the copy whose words name the scan). Else nil, and the market value stands: a figure
-- the value rule refuses, either stamp missing.
local function ownScanFigure(self, itemId, quote)
    if type(quote) ~= "table" or quote.ownFromScan ~= true then return nil end
    local own = self:OwnItemPriceQuote(itemId, nil, quote)
    if type(own) ~= "table" or own.fromScan ~= true then return nil end
    local scanAt, marketAt = self:QuoteFigureStamp(own), self:QuoteFigureStamp(own, "market")
    if type(scanAt) ~= "number" or type(marketAt) ~= "number" or scanAt <= marketAt then
        return nil
    end
    if own.buyout and not own.buyoutUnsupported then
        if not own.buyoutFarUnder then return own.buyout, "buyout", own end
        if own.buyoutLevel then return own.buyoutLevel, "buyout", own end
    end
    return nil
end

--- What one of `itemId` costs by the player's own sources, for a max price: the value rule over the
--- quote behind `figure` (CraftQuote's) with another player's scan left out, as `copper, basis`
--- ("buyout" or "market"), then the figure a purchase holds that max price against (AHBuy.lua check
--- 8c: the market value, else the min buyout). nil where they hold none, and for a figure no quote
--- is behind (a merchant's, a made or a typed one).
function BBB:CraftOwnFigure(itemId, figure)
    local quote = type(figure) == "table" and figure.quote or nil
    local own = type(quote) == "table" and self:OwnItemPriceQuote(itemId, nil, quote) or nil
    if type(own) ~= "table" then return nil end
    local market = not own.marketUnsupported and own.market or nil
    if own.buyout and not own.buyoutUnsupported then
        if not own.buyoutFarUnder then return own.buyout, "buyout", market or own.buyout end
        if own.buyoutLevel then return own.buyoutLevel, "buyout", market or own.buyout end
    end
    if market then return market, "market", market end
    return nil
end

-- The market half: the owner's value rule in the order the memo asks for this item, one
-- read per item per memo.
local function marketFigure(self, memo, itemId)
    local held = memo.figures[itemId]
    if held ~= nil then return held or nil end
    if not callable(self.ItemUnitValue) then
        memo.closed = true
        memo.figures[itemId] = false
        return nil
    end
    local lead = memo.basisFor and memo.basisFor[itemId] or memo.basis
    local ok, copper, basis, quote = pcall(self.ItemUnitValue, self, itemId, nil, nil, lead)
    -- WoW Forever alone: only its readings carry the far-under level and the row's verdict
    -- that keep a lone cheap listing from pricing the item.
    local forever = false
    if ok and basis == "market" and memo.ownScan and lead == "market"
        and callable(self.GetGameVersion) and callable(self.OwnItemPriceQuote)
        and callable(self.QuoteFigureStamp) then
        local okVersion, version = pcall(self.GetGameVersion, self)
        forever = okVersion and version == "forever"
    end
    if forever then
        local okOwn, ownCopper, ownBasis, own = pcall(ownScanFigure, self, itemId, quote)
        if okOwn and type(ownCopper) == "number" then
            copper, basis, quote = ownCopper, ownBasis, own
        end
    end
    if not ok then copper, basis, quote = nil, nil, nil end
    memo.reads = memo.reads + 1
    if quote == nil then
        -- No source open. Once any earlier read found one, this paint is broken.
        if memo.open ~= nil then memo.broken = true end
        memo.closed = true
        memo.figures[itemId] = false
        return nil
    end
    local deliveredOpen, scanOpen = quote.deliveredOpen == true, quote.scanOpen == true
    local peerOpen = quote.peerOpen == true
    if memo.open == nil then
        if memo.closed then memo.broken = true end
        memo.open = { delivered = deliveredOpen, scan = scanOpen, peer = peerOpen }
    elseif (memo.open.delivered and not deliveredOpen) or (memo.open.scan and not scanOpen)
        or (memo.open.peer and not peerOpen) then
        memo.broken = true
    end
    local figure = false
    if type(copper) == "number" and copper > 0 then
        figure = { copper = math.floor(copper), basis = basis, quote = quote }
    end
    memo.figures[itemId] = figure
    return figure or nil
end

-- What a merchant asks for `itemId`, or nil: goods he sells without limit (MerchantGoods.lua, Retail
-- and WoW Forever; the figure's `unlimited`, and `shared` where another character was asked it),
-- else what one last charged this character (VendorHistory.lua), but for goods merchants hold only a
-- few of (WoW Forever), where a price kept from before the stock was read may be of a shelf with two.
-- Feature-detected: a build without them costs every reagent at its market figure.
local VENDOR_READS = { "MerchantPriceFor", "VendorPriceFor" }

local function vendorFigure(self, memo, itemId)
    memo.vendor = memo.vendor or {}
    local held = memo.vendor[itemId]
    if held ~= nil then return held or nil end
    local figure = false
    local few = type(BBB.MerchantGoodsFew) == "table" and BBB.MerchantGoodsFew[itemId] == true
    for _, name in ipairs(VENDOR_READS) do
        if not figure and callable(self[name]) then
            local ok, copper, at, endless, other = pcall(self[name], self, itemId)
            if ok and type(copper) == "table" then
                copper, at = copper.copper, copper.at
            end
            if few and name == "VendorPriceFor" and endless ~= true then copper = nil end
            if ok and type(copper) == "number" and copper == copper and copper > 0
                and copper < MAX_STORED_INT then
                figure = { copper = math.floor(copper), basis = "vendor",
                    at = type(at) == "number" and at or nil,
                    unlimited = name == "MerchantPriceFor" or nil, shared = other == true or nil }
            end
        end
    end
    memo.vendor[itemId] = figure
    return figure or nil
end

local makeQuote

--- One item's unit figure for this paint: `{ copper, basis, quote?, at? }` with basis
--- "buyout", "market" or "vendor", or nil where nothing prices it. `vendor` asks for
--- the merchant's price too (a reagent a player BUYS); a product's value never takes
--- it. A merchant's price is used only when it is the cheaper, `unlimited` where he never
--- runs out. `make`, with `vendor`, also weighs making one on Retail and WoW Forever: a made
--- figure (`basis` "made") where making it by a recipe this character knows pays (`makeQuote`).
function BBB:CraftQuote(itemId, memo, vendor, make)
    local id = positiveInt(itemId)
    if id == nil then return nil end
    memo = type(memo) == "table" and memo or self:CraftQuoteMemo()
    if vendor and make then return makeQuote(self, memo, id) end
    local market = marketFigure(self, memo, id)
    if not vendor then return market end
    local merchant = vendorFigure(self, memo, id)
    if merchant ~= nil and (market == nil or merchant.copper < market.copper) then
        return merchant
    end
    return market
end

--- Why a paint shows no figure: `off` (the addon's price switch), `identity` (Retail and
--- WoW Forever: no reading names this character's realm and the player's own scan keys no
--- store either, or the region or the faction a market key carries is unread, so nothing
--- can price it: `BBB:IdentityFiguresShut`),
--- `no_pool` (no market prices here: Classic Era in China), `no_scan` (a client with no scanner, priced only
--- by what arrives), `delivered` (an install the desktop app delivers with no scan, on a
--- realm it delivers, which a scan may also price) or `scan` (a scan prices it: an install
--- running without the app, Retail included, one an older app writes, and the own-sweep
--- markets; no window open yet or one lapsed). Reads no price.
function BBB:CraftNoFiguresCause()
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return "off" end
    if BBB.FIRST_OPEN == true and callable(self.GetKnownRealmName) then
        local ok, realm = pcall(self.GetKnownRealmName, self)
        if ok and realm == nil then
            -- On a market only the player's own scan prices, its key prices with no realm.
            local okKey, key = false, nil
            if callable(self.OwnScanRealm) and callable(self.OwnScanKey) then
                okKey, key = pcall(self.OwnScanKey, self)
            end
            if not (okKey and type(key) == "string") then return "identity" end
        end
        if callable(self.IdentityFiguresShut) then
            local okClosed, closed = pcall(self.IdentityFiguresShut, self)
            if okClosed and closed ~= nil then return "identity" end
        end
    end
    local pool = nil
    if callable(self.HasPricePool) then
        local ok, answer = pcall(self.HasPricePool, self)
        if ok then pool = answer end
        if ok and pool ~= true then
            local okLocal, sweepsLocally = false, nil
            if callable(self.LocalSweepOnlyMarket) then
                okLocal, sweepsLocally = pcall(self.LocalSweepOnlyMarket, self)
            end
            if not (okLocal and sweepsLocally == true) then return "no_pool" end
        end
    end
    -- Without a scanner, what arrives is the only source.
    if not callable(self.InitScanner) then return "no_scan" end
    -- An app that delivers with no scan (Bridge.lua PricesDeliveredWithoutScan) reaches
    -- the installs it writes, scan or none, so the sentence there names no scan; a scan
    -- prices the realm everywhere else, an older app's install included.
    if pool == true and callable(self.PricesDeliveredWithoutScan) then
        local okDelivered, delivered = pcall(self.PricesDeliveredWithoutScan, self)
        if okDelivered and delivered == true then return "delivered" end
    end
    return "scan"
end

-- Whether a crafting surface drew a market figure this session: a paint with none after
-- one did says the prices ended, never "not yet". Session-only, as the window it reads.
local figuresShown = false

--- A crafting surface drew a market figure (the menu's paint, the overlay's).
function BBB:CraftNoteFiguresShown()
    figuresShown = true
end

--- `CraftNoFiguresCause` for a surface saying why it shows none: `lapsed` (where a
--- delivery brings it back) or `lapsed_scan` (where only a scan would) once a figure was
--- shown this session; the cause itself otherwise.
function BBB:CraftNoFiguresLapsedCause()
    local cause = self:CraftNoFiguresCause()
    if figuresShown and (cause == "no_scan" or cause == "delivered") then return "lapsed" end
    if figuresShown and cause == "scan" then return "lapsed_scan" end
    return cause
end

--- The `identity` cause's one sentence, on every surface that gives it: the realm where no
--- reading names it, else the character, read in part.
function BBB:IdentityNoFiguresText()
    if callable(self.GetKnownRealmName) then
        local ok, realm = pcall(self.GetKnownRealmName, self)
        -- Where only the own scan prices, a realm known with no key of its scan is unreadable.
        local okShut, shut = false, nil
        if ok and realm ~= nil and callable(self.IdentityFiguresShut) then
            okShut, shut = pcall(self.IdentityFiguresShut, self)
        end
        if ok and realm ~= nil and not (okShut and shut == "realm") then
            return label("CRAFT_NO_PRICES_IDENTITY_PARTIAL",
                "No prices until the game gives this character's full details.")
        end
    end
    return label("CRAFT_NO_PRICES_IDENTITY",
        "No prices load until the game names this character's realm.")
end

--- The short sentence for a surface whose figures are absent for a reason no scan of its
--- own needs to fix (`CraftNoFiguresCause`): the addon's own switch, a character no reading
--- names in full, a realm with no market prices, a client priced by what arrives. nil where
--- only a scan prices it, which the surface says in its own words.
function BBB:NoFiguresReasonText(cause)
    if cause == nil then cause = self:CraftNoFiguresCause() end
    if cause == "off" then
        return label("CRAFT_OVERLAY_NO_PRICES_OFF", "Prices are switched off in the addon.")
    elseif cause == "identity" then
        return self:IdentityNoFiguresText()
    elseif cause == "no_pool" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_POOL", "This realm has no market prices.")
    elseif cause == "no_scan" or cause == "delivered" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_SCAN", "No market prices yet.")
    end
    return nil
end

--- Whether a paint's figures may be shown at all: some source answered, and none that
--- answered earlier has closed since.
function BBB:CraftQuotesUsable(memo)
    if type(memo) ~= "table" then return false end
    return memo.open ~= nil and not memo.broken
end

--- The source-and-age words for a figure (`BBB:PriceAgeText`, or the merchant's or the
--- trainer's), or nil.
--- `still` is for a surface that never ticks its words: Forever's continuous age then
--- counts minutes rather than freezing at "16 m 0 s". `bare` is the still age with no verb
--- before it, "16 m ago", under a line that already says what it dates; `still` "bare" asks for it
--- too.
function BBB:CraftFigureText(figure, still, bare)
    if still == "bare" then still, bare = true, true end
    if type(figure) ~= "table" then return nil end
    if figure.basis == "held" then return label("CRAFT_LEARN_HELD", "In your bags") end
    if figure.basis == "typed" then return label("CRAFT_FIGURE_TYPED", "typed") end
    if figure.basis == "made" then
        -- `from` is the oldest price behind it, never a made figure itself.
        local from = type(figure.from) == "table" and figure.from.basis ~= "made"
            and self:CraftFigureText(figure.from, still, bare) or nil
        if from ~= nil then return BBB.FormatLabel("CRAFT_FIGURE_MADE_AGED", "made · %s", from) end
        return label("CRAFT_FIGURE_MADE", "made")
    end
    if figure.basis == "vendor" or figure.basis == "trainer" then
        local age = nil
        if type(figure.at) == "number" and figure.at > 0 and callable(self.ScanAgeText) then
            local ok, text = pcall(self.ScanAgeText, self, figure.at)
            if ok and type(text) == "string" and text ~= "" then age = text end
        end
        if figure.basis == "vendor" and figure.shared and age ~= nil then
            return BBB.FormatLabel("CRAFT_FIGURE_VENDOR_BY_OTHER", "vendor · seen by another character %s", age)
        end
        if figure.basis == "trainer" and figure.shared then
            if age ~= nil then
                return BBB.FormatLabel("TRAINER_FEE_SEEN_BY_OTHER", "seen by another character · %s", age)
            end
            return label("TRAINER_FEE_BY_OTHER", "seen by another character")
        end
        if figure.basis == "trainer" then
            if age ~= nil then
                return BBB.FormatLabel("CRAFT_FIGURE_TRAINER_AGED", "trainer · seen %s", age)
            end
            return label("CRAFT_FIGURE_TRAINER", "trainer")
        end
        if age ~= nil and bare then
            return BBB.FormatLabel("CRAFT_AGE_VENDOR", "vendor · %s", age)
        elseif age ~= nil then
            return BBB.FormatLabel("CRAFT_FIGURE_VENDOR_AGED", "vendor · seen %s", age)
        end
        return label("CRAFT_FIGURE_VENDOR", "vendor")
    end
    if not callable(self.PriceAgeText) then return nil end
    local ok, text = pcall(self.PriceAgeText, self, figure.quote,
        figure.basis == "market" and "market" or nil, still == true, bare == true)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

--- Whether a figure's age ticks (the continuous WoW Forever form), which the view
--- refreshes once a second while it is shown.
function BBB:CraftFigureTicks(figure)
    if type(figure) == "table" and figure.basis == "made" then
        return type(figure.from) == "table" and figure.from.basis ~= "made"
            and self:CraftFigureTicks(figure.from) or false
    end
    if type(figure) ~= "table" or figure.basis == "vendor" or figure.basis == "trainer"
        or figure.basis == "held" or figure.basis == "typed" then
        return false
    end
    if not callable(self.PriceAgeText) then return false end
    local ok, _, ticking = pcall(self.PriceAgeText, self, figure.quote,
        figure.basis == "market" and "market" or nil)
    return ok and ticking == true
end

--- The auction house's cut every surface assumes, in basis points: the neutral
--- house's where the open house positively reads as neutral, the faction/modern
--- house's otherwise. The row says which rate it used. WoW Forever's goblin-house cut
--- is unconfirmed, so it takes the goblin rate there: an unknown cut never overstates
--- what a sale brings.
function BBB:CraftCutBps()
    local neutral = false
    if callable(self.IsNeutralAuctionHouse) then
        local ok, answer = pcall(self.IsNeutralAuctionHouse, self)
        neutral = ok and answer == true
    end
    if neutral then return cap("CRAFT_AH_CUT_NEUTRAL_BPS", 1500) end
    return cap("CRAFT_AH_CUT_BPS", 500)
end

-- One tier's own count in a slot: its `tierQty` where the slot's tiers take different
-- counts (CraftSchematics.lua's variableQuantities), else the slot's `qty`.
local function tierCount(reagent, id, qty)
    local counts = type(reagent.tierQty) == "table" and reagent.tierQty or nil
    return counts and positiveInt(counts[id]) or qty
end

-- The cheapest priced tier of one reagent slot: the slot's own item and every quality
-- tier it accepts, each at its own count (`qty` the slot's). Answers the figure, the item
-- it priced and that item's count; with equal counts, the cheapest unit price.
local function slotFigure(self, memo, reagent, qty)
    local best, bestId, bestQty = nil, nil, nil
    local ids = { reagent.itemId }
    if type(reagent.alternatives) == "table" then
        for _, other in ipairs(reagent.alternatives) do ids[#ids + 1] = other end
    end
    for _, id in ipairs(ids) do
        local figure = self:CraftQuote(id, memo, true)
        local count = tierCount(reagent, id, qty or 1)
        if figure ~= nil and (best == nil or figure.copper * count < best.copper * bestQty) then
            best, bestId, bestQty = figure, id, count
        end
    end
    return best, bestId, bestQty
end

-- ── Typed prices ────────────────────────────────────────────────────────────
-- The player's own prices for one recipe, typed on the Recipes pane (Retail and WoW Forever):
-- `craftTyped`, `{ [recipe key] = { [material item id] = copper, p = copper, t = when } }`,
-- `p` the product's, `t` the entry's last write. Only a Known row's math asks for them
-- (`recipe.typed`), so no other surface ever reads one. The player's word while the recipe is
-- known: a write past a cap is refused and nothing of a known recipe is evicted; an entry this
-- build cannot read is kept, and counts against the caps. A recipe that leaves the known index
-- takes its prices with it, and at the cap an entry no known recipe names makes room, oldest
-- first.

local TYPED_COPPER_MAX = 99999999999

local function typedCopper(value)
    if type(value) ~= "number" or value ~= value or value < 1 or value > TYPED_COPPER_MAX
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

-- `which` as its stored field: "p" for the product, else the material's item id.
local function typedField(which)
    if which == "product" then return "p" end
    return positiveInt(which, MAX_KEY_ID)
end

-- The store, or nil where there is none yet; nil and true where it cannot be read.
local function typedStore(create)
    local db = charDb(create)
    if db == nil then return nil end
    local store = rawget(db, "craftTyped")
    if store == nil and create then
        store = {}
        db.craftTyped = store
    end
    if store ~= nil and type(store) ~= "table" then return nil, true end
    return store
end

local function typedEntry(key)
    if not validKey(key) then return nil end
    local store = typedStore(false)
    local entry = store and store[key]
    return type(entry) == "table" and entry or nil
end

local function entryCount(entry)
    local n = 0
    for _ in pairs(entry) do n = n + 1 end
    return n
end

-- How many prices an entry holds: the product's and each material's, never its stamp.
local function typedFields(entry)
    local n = 0
    for field in pairs(entry) do
        if field == "p" or type(field) == "number" then n = n + 1 end
    end
    return n
end

local function dropEmptyTyped(store)
    if next(store) ~= nil then return end
    local db = charDb(false)
    if db ~= nil and rawget(db, "craftTyped") == store then db.craftTyped = nil end
end

-- Every key the stored index names, as a set; with `live`, the open window's learnt rows too.
local function knownKeySet(withLive)
    local set = {}
    for line, entry in pairs(storedKnown() or {}) do
        if validLine(line) and type(entry) == "table" then
            for _, key in ipairs(lineKeys(entry)) do set[key] = true end
        end
    end
    if withLive then
        for _, row in ipairs(type(live.rows) == "table" and live.rows or {}) do
            if type(row) == "table" and validKey(row.key) then set[row.key] = true end
        end
    end
    return set
end

typedListed = function()
    local store = typedStore(false)
    if store == nil or next(store) == nil then return nil end
    local known, out = knownKeySet(false), nil
    for key in pairs(store) do
        if known[key] then
            out = out or {}
            out[key] = true
        end
    end
    return out
end

forgetUnlisted = function(before, spared)
    if before == nil then return end
    local store = typedStore(false)
    if store == nil then return end
    local known = knownKeySet(false)
    for key in pairs(before) do
        if not known[key] and not (spared and spared[key]) then store[key] = nil end
    end
    dropEmptyTyped(store)
end

-- Room for one more recipe: at the cap, readable entries no known recipe names go, oldest
-- first, until one fits; one this build cannot read is kept. Answers whether one fits.
local function typedRoom(store)
    local most = typedRecipesMax()
    if entryCount(store) < most then return true end
    local known, stale = knownKeySet(true), {}
    for key, entry in pairs(store) do
        if validKey(key) and type(entry) == "table" and not known[key] then
            stale[#stale + 1] = { key = key, at = positiveInt(entry.t) or 0 }
        end
    end
    table.sort(stale, function(a, b)
        if a.at ~= b.at then return a.at < b.at end
        return tostring(a.key) < tostring(b.key)
    end)
    for _, held in ipairs(stale) do
        if entryCount(store) < most then break end
        store[held.key] = nil
    end
    return entryCount(store) < most
end

--- The price this character typed for `which` ("product", or a material's item id) of the
--- recipe `key`, in copper, or nil.
function BBB:CraftTyped(key, which)
    local field = typedField(which)
    local entry = field ~= nil and typedEntry(key) or nil
    return entry and typedCopper(entry[field]) or nil
end

--- How many prices this character typed for the recipe `key`.
function BBB:CraftTypedCount(key)
    local entry = typedEntry(key)
    if entry == nil then return 0 end
    local n = 0
    for field, value in pairs(entry) do
        if (field == "p" or positiveInt(field, MAX_KEY_ID) ~= nil) and typedCopper(value) ~= nil then
            n = n + 1
        end
    end
    return n
end

--- Keep `copper` as this character's price for `which` ("product", or a material's item id)
--- in the recipe `key`; nil clears that one. Answers true, or nil, the refusal's code and
--- its sentence.
function BBB:CraftSetTyped(key, which, copper)
    local field = typedField(which)
    if not validKey(key) or field == nil or (copper ~= nil and typedCopper(copper) == nil) then
        return nil, "typed_invalid"
    end
    local store, unreadable = typedStore(copper ~= nil)
    if unreadable then return refuse("typed_unreadable") end
    if store == nil then return true end
    local entry = store[key]
    if entry ~= nil and type(entry) ~= "table" then return refuse("typed_unreadable") end
    if copper == nil then
        if entry ~= nil then
            entry[field] = nil
            if typedFields(entry) == 0 then store[key] = nil end
        end
        dropEmptyTyped(store)
        return true
    end
    if entry == nil then
        if not typedRoom(store) then
            dropEmptyTyped(store)
            return refuse("typed_recipes_full")
        end
        entry = {}
        store[key] = entry
    elseif entry[field] == nil and typedFields(entry) >= typedPricesMax() then
        return refuse("typed_prices_full")
    end
    entry[field] = copper
    local at = now()
    if at > 0 then entry.t = at end
    return true
end

--- Clear every price this character typed for the recipe `key`. Answers whether any was
--- there.
function BBB:CraftClearTyped(key)
    if not validKey(key) then return false end
    local store = typedStore(false)
    if store == nil or store[key] == nil then return false end
    store[key] = nil
    dropEmptyTyped(store)
    return true
end

-- ── Where the product sells ─────────────────────────────────────────────────
-- Where its caller asks (`recipe.outlet`, Retail and WoW Forever), a recipe's product counts
-- by the loot session frame's rule (decision 72): the larger of its auction figure after the
-- cut and what a vendor pays for the made count, a tie to the auction, an item that can never
-- be listed at the vendor's alone, nothing where neither stands. The vendor half is
-- BBB:VendorSellValue, the read StackSaleFigures' own vendor figure is; the auction half stays
-- the quote's figure under the paint's basis, so a row never leads with one figure and counts
-- another.

-- What a vendor pays for one of `itemId` (nil where the client has not read it) and whether it
-- can never be listed, read once a memo.
local function sellFacts(self, memo, itemId)
    local sells = memo.sells
    if sells == nil then
        sells = { unit = {}, never = {}, listable = {} }
        memo.sells = sells
    end
    local unit = sells.unit[itemId]
    if unit == nil then
        unit = false
        if callable(self.VendorSellValue) then
            local ok, value = pcall(self.VendorSellValue, self, itemId)
            if ok and type(value) == "number" and value == value and value >= 0
                and value < MAX_STORED_INT then
                unit = math.floor(value)
            end
        end
        sells.unit[itemId] = unit
        local never = false
        if callable(self.SlotNeverListable) then
            local ok, answer = pcall(self.SlotNeverListable, self, nil, nil, itemId, nil,
                sells.listable)
            never = ok and answer == true
        end
        sells.never[itemId] = never
    end
    return unit or nil, sells.never[itemId] == true
end

-- The sale outlets of `out` (CraftRowMath's) for `qty` of `itemId`: `vendor` (what a vendor
-- pays for them), `sale` ("auction" or "vendor", the one `profit` counts) and each outlet's
-- profit, `auctionProfit` after the cut, `vendorProfit` and `faceProfit` (sold face to face,
-- no cut).
local function countOutlets(self, memo, out, itemId, qty)
    local unit, never = sellFacts(self, memo, itemId)
    local vendor = unit ~= nil and unit * qty or nil
    local net = (not never and out.value ~= nil) and out.value - out.cut or nil
    local cost = out.cost
    out.vendor, out.never = vendor, never or nil
    out.auctionProfit = (net ~= nil and cost ~= nil) and net - cost or nil
    out.faceProfit = (not never and out.value ~= nil and cost ~= nil) and out.value - cost or nil
    out.vendorProfit = (vendor ~= nil and vendor > 0 and cost ~= nil) and vendor - cost or nil
    out.sale = nil
    if net ~= nil and (vendor == nil or net >= vendor) then
        out.sale = "auction"
    elseif vendor ~= nil and vendor > 0 then
        out.sale = "vendor"
    end
    if out.sale == "auction" then
        out.profit = out.auctionProfit
    elseif out.sale == "vendor" then
        out.profit = out.vendorProfit
    else
        out.profit = nil
    end
end

-- ── Make or buy ─────────────────────────────────────────────────────────────
-- On Retail and WoW Forever a recipe's cost takes, for a material this character can make
-- with a recipe it knows, its held figure or what making it costs from that recipe's own
-- materials: made only where making what the crafts counted take of it, in the maker's whole
-- crafts and with the station or tool nobody holds bought once, saves more than the casting is
-- worth (`BBB.CRAFT_SECOND_COPPER`); where nothing says how long it casts (Retail), the cheaper.
-- A cost counts one craft unless it is asked for more. Two levels of making at most, never through a recipe
-- with a cooldown, never round a cycle. A made figure (`basis` "made") is no auction figure: its
-- words say "made" with the source and age of the oldest price behind it (`from`).
-- `CraftQuote` makes nothing unless asked to (`make`), so a surface pricing items one by one
-- (the leveling route, which plans its own side crafts) never meets a made figure.

local MAKE_DEPTH = 2
local MAKE_CHOICES_MAX = 500
-- What a second of casting is worth, in copper, where a choice weighs time against money:
-- here and in Leveling.lua's routes.
BBB.CRAFT_SECOND_COPPER = 60

-- The player's flips on the Recipes pane, `<recipe key>|<item id>` -> "make" or "buy":
-- this session's only, never saved.
local makeChoice, makeChoices = {}, 0

-- What this character can make, item id -> { { key, output, makes, reagents } }, kept while
-- the known index and the live walk stand as they were when it was read (`read`).
local makers = { read = nil, byItem = {} }

-- One recipe as a maker, or nil where it makes no item at a known count from a whole list.
local function makerEntry(key, source)
    if type(source) ~= "table" or (source.produces ~= nil and source.produces ~= "item")
        or source.qtyUnknown == true or source.reagentsUnreadable or source.tooManyReagents then
        return nil
    end
    local output = positiveInt(source.resultItemId, MAX_KEY_ID)
    local makes = positiveInt(source.resultQty)
    local list = type(source.reagents) == "table" and source.reagents or nil
    if output == nil or makes == nil or list == nil or #list == 0 then return nil end
    local reagents = {}
    for index = 1, #list do
        local entry = list[index]
        local id = type(entry) == "table" and positiveInt(entry.itemId, MAX_KEY_ID) or nil
        local qty = type(entry) == "table" and positiveInt(entry.qty) or nil
        if id == nil or qty == nil then return nil end
        reagents[index] = { itemId = id, qty = qty, alternatives = entry.alternatives,
            tierQty = entry.tierQty }
    end
    return { key = key, output = output, makes = makes, reagents = reagents }
end

-- The stored lines of professions this character has dropped: each one an earlier write
-- marked as named by the client's enumeration (`held`) that it names no more. Nil where none
-- is, or where the enumeration cannot say; a line no slot ever named stays the character's.
local function droppedLines(store)
    local marked = false
    for line, entry in pairs(store or {}) do
        if validLine(line) and type(entry) == "table" and entry.held == true then
            marked = true
            break
        end
    end
    if not marked then return nil end
    local held = heldProfessions()
    if held == nil then return nil end
    local out = nil
    for line, entry in pairs(store) do
        if validLine(line) and type(entry) == "table" and entry.held == true and not held[line] then
            out = out or {}
            out[line] = true
        end
    end
    return out
end

local function sameLines(a, b)
    if a == nil or b == nil then return a == b end
    for line in pairs(a) do if not b[line] then return false end end
    for line in pairs(b) do if not a[line] then return false end end
    return true
end

-- The account's schematic store's generation, which every capture that writes it moves on
-- (CraftSchematics.lua's), or nil where there is none.
local function schematicsGeneration()
    if callable(BBB.CraftSchematicsChangedAt) then
        local ok, at = pcall(BBB.CraftSchematicsChangedAt, BBB)
        if ok then return at end
    end
    local db = BBB.db
    local global = type(db) == "table" and db.global or nil
    local section = type(global) == "table" and rawget(global, "professions") or nil
    return type(section) == "table" and tonumber(rawget(section, "schematicsGeneration")) or nil
end

-- Whether the index still stands as read: the live walk's epoch, row count and end, each
-- stored line's stamp and keys, the lines dropped and the schematic store's generation.
-- Compared in place, so a paint that finds it standing allocates nothing more.
local function makersStand(store, dropped)
    local read = makers.read
    if read == nil or read.epoch ~= live.epoch or read.done ~= live.done
        or read.rows ~= (type(live.rows) == "table" and #live.rows or 0)
        or not sameLines(read.dropped, dropped) or read.generation ~= schematicsGeneration() then
        return false
    end
    local count = 0
    if store ~= nil then
        for line, entry in pairs(store) do
            if validLine(line) and type(entry) == "table" then
                local held = read.lines[line]
                if held == nil or held.at ~= entry.at or held.keys ~= entry.keys then return false end
                count = count + 1
            end
        end
    end
    return count == read.count
end

-- The recipes this character knows that make an item, from what the Recipes tab lists: the
-- live window's learnt rows, then the stored schematic of every key the index names, else the
-- shipped book's, each only under a profession the character still has.
local function makerIndex(self)
    local store = storedKnown()
    local dropped = droppedLines(store)
    if makersStand(store, dropped) then return makers.byItem end
    local read = { epoch = live.epoch, done = live.done, dropped = dropped,
        rows = type(live.rows) == "table" and #live.rows or 0, lines = {}, count = 0,
        generation = schematicsGeneration() }
    if store ~= nil then
        for line, entry in pairs(store) do
            if validLine(line) and type(entry) == "table" then
                read.lines[line] = { at = entry.at, keys = entry.keys }
                read.count = read.count + 1
            end
        end
    end
    local byItem, taken = {}, {}
    local function add(key, source)
        if taken[key] or self:CraftKnownOnTarget(key) then return end
        local entry = makerEntry(key, source)
        if entry == nil then return end
        taken[key] = true
        byItem[entry.output] = byItem[entry.output] or {}
        local list = byItem[entry.output]
        list[#list + 1] = entry
    end
    local walked = not (dropped ~= nil and live.line ~= nil and dropped[live.line])
    for _, row in ipairs(walked and type(live.rows) == "table" and live.rows or {}) do
        if type(row) == "table" and validKey(row.key) then add(row.key, row) end
    end
    if callable(self.CraftSchematicFor) then
        for _, known in ipairs(self:CraftKnownRecipes()) do
            if not taken[known.key] and not (dropped ~= nil and dropped[known.line]) then
                local ok, decoded = pcall(self.CraftSchematicFor, self, known.key)
                if ok then add(known.key, decoded) end
                if not taken[known.key] then add(known.key, self:CraftBookRow(known.key)) end
            end
        end
    end
    makers.read, makers.byItem = read, byItem
    return byItem
end

--- The recipes this character knows that make `itemId`, as a material is made or bought by them:
--- `{ { key, output, makes, reagents } }`, or nil. Shared: read only.
function BBB:CraftMakersOf(itemId)
    local list = makerIndex(self)[tonumber(itemId) or false]
    return list ~= nil and list[1] ~= nil and list or nil
end

-- Whether one client answer is a secret: its type is readable, its value is not.
local function secretAnswer(value)
    return type(value) ~= "nil" and BBB.PlainValue(value) == nil
end

-- Whether the client leaves a recipe out as one with a cooldown: false only where an answer
-- reads as none (a zero) and no answer says otherwise; a cooldown, a daily flag, charges, a
-- secret, a raise or no answer at all leave it out.
local function clientCooldown(spell)
    local none = false
    local api = rawget(_G, "C_TradeSkillUI")
    local read = type(api) == "table" and rawget(api, "GetRecipeCooldown") or nil
    if callable(read) then
        local ok, left, daily, charges, most = pcall(read, spell)
        if not ok or secretAnswer(left) or secretAnswer(daily) or secretAnswer(charges)
            or secretAnswer(most) then
            return true
        end
        if (type(left) == "number" and left > 0) or daily == true
            or (type(most) == "number" and most > 0) then
            return true
        end
        if left == 0 then none = true end
    end
    local base = rawget(_G, "GetSpellBaseCooldown")
    if callable(base) then
        local ok, ms = pcall(base, spell)
        if not ok or secretAnswer(ms) then return true end
        if type(ms) == "number" and ms > 0 then return true end
        if ms == 0 then none = true end
    end
    return not none
end

--- WoW Forever's shipped book's own recipe for the recipe key `key` ("s:<spell>"), a table of
--- the book's (read it only), or nil: another client, a key by its item, a recipe it does not name.
function BBB:CraftBookRecipe(key)
    local spell = type(key) == "string" and tonumber(key:match("^s:(%d+)$")) or nil
    if spell == nil or not callable(self.LevelingBookLineOfSpell)
        or not callable(self.LevelingBookLine) then
        return nil
    end
    local ok, lineId = pcall(self.LevelingBookLineOfSpell, self, spell)
    local okLine, line = false, nil
    if ok and lineId ~= nil then okLine, line = pcall(self.LevelingBookLine, self, lineId) end
    local recipe = okLine and type(line) == "table" and type(line.bySpell) == "table"
        and line.bySpell[spell] or nil
    return type(recipe) == "table" and recipe or nil
end

--- That book's recipe as a window's own read has it (BBB:LevelingBookRow), or nil: what a recipe no
--- window has read, one learned at a trainer with its window shut, is made of.
function BBB:CraftBookRow(key)
    local spell = type(key) == "string" and tonumber(key:match("^s:(%d+)$")) or nil
    if spell == nil or not callable(self.LevelingBookRow) then return nil end
    local ok, row = pcall(self.LevelingBookRow, self, spell)
    return ok and type(row) == "table" and row or nil
end

-- Whether a maker is left out for a cooldown: WoW Forever's shipped book decides a recipe it
-- names, read once, and the client (`clientCooldown`) any other, read once a paint (`memo`),
-- since a cooldown starts and ends between paints. The book's cast time is noted with it.
local function makerCooled(self, entry, memo)
    if entry.cooled ~= nil then return entry.cooled end
    local spell = tonumber(entry.key:match("^s:(%d+)$"))
    if spell == nil then
        entry.cooled = true
        return true
    end
    local recipe = self:CraftBookRecipe(entry.key)
    if recipe ~= nil then
        entry.cooled = recipe.cooldown ~= nil
        entry.seconds = tonumber(recipe.cast)
        return entry.cooled
    end
    local asked = memo.cooled
    if asked == nil then
        asked = {}
        memo.cooled = asked
    end
    if asked[spell] == nil then asked[spell] = clientCooldown(spell) end
    return asked[spell]
end

-- Whether a maker takes an item being made on the way to it (the recipe's own product
-- included), bought or made: such a maker closes a cycle and is never used.
local function makerLoops(entry, path)
    for _, reagent in ipairs(entry.reagents) do
        if path[reagent.itemId] then return true end
        if type(reagent.alternatives) == "table" then
            for _, other in ipairs(reagent.alternatives) do
                if path[other] then return true end
            end
        end
    end
    return false
end

local function figureStamp(self, figure)
    if not callable(self.CraftFigureStamp) then return nil end
    local ok, at = pcall(self.CraftFigureStamp, self, figure)
    return ok and tonumber(at) or nil
end

local slotMade

-- What the casting behind `count` of a made figure is worth, in copper; nothing where no cast
-- time is known.
local function castWorth(made, count)
    return (tonumber(made.seconds) or 0) * count * BBB.CRAFT_SECOND_COPPER
end

-- Whether `madeQty` made at `made` win over `boughtQty` bought at `bought`: nothing sells them,
-- or making them saves more than its casting is worth. A tie is bought.
local function madeWins(made, madeQty, bought, boughtQty)
    if bought == nil then return true end
    return bought.copper * boughtQty - made.copper * madeQty > castWorth(made, madeQty)
end

-- What making `units` at the made figure `made` costs in its maker's whole crafts, each material inside
-- it made or bought by the same rule, with the station and the tools a maker lacks and nobody of the
-- account holds bought once (less `got`, BBB:CraftOwes'); and what the casting is worth. Nothing covers
-- a station that has no price.
local function makingCost(self, memo, made, units, got)
    memo.carried = memo.carried or (callable(self.CraftCarried) and self:CraftCarried()) or { byId = {} }
    memo.owes = memo.owes or {}
    local owes = got == nil and memo.owes[made.maker] or nil
    if owes == nil then
        owes = callable(self.CraftOwes) and (self:CraftOwes(made.maker, memo.carried, memo, got) or math.huge) or 0
        if got == nil then memo.owes[made.maker] = owes end
    end
    local crafts = math.ceil(units / made.makes)
    local cost, worth = owes, (tonumber(made.cast) or 0) * crafts * BBB.CRAFT_SECOND_COPPER
    for _, part in ipairs(made.parts) do
        local copper, casting = part.figure.copper * part.qty * crafts, 0
        if part.figure.basis == "made" then
            copper, casting = makingCost(self, memo, part.figure, part.qty * crafts, got)
            if part.buys ~= nil and part.buys * crafts - copper <= casting then
                copper, casting = part.buys * crafts, 0
            end
        end
        cost, worth = cost + copper, worth + casting
    end
    return cost, worth
end

--- Whether `units` of an item are better made at `made`, the made figure of a cost's part, than bought for
--- `copper` in all: nothing sells them (nil), or making them in whole crafts, with the station and the
--- tools nobody holds bought once, saves more than the casting is worth. `got`: those bought already
--- (BBB:CraftOwes'). The second answer is whether making them takes less money, the casting left out.
function BBB:CraftMadePays(made, units, copper, memo, got)
    if copper == nil then return true, true end
    local cost, worth = makingCost(self, memo, made, units, got)
    return copper - cost > worth, cost < copper
end

-- What making one `itemId` costs by the best maker this character knows, its casting counted
-- (`castWorth`), as a made figure, or nil: `depth` levels of making left, `path` the items being
-- made above it. Each material inside is made or bought by the same rule (`madeWins`); the unit
-- rounds up. `seconds`, the casting one unit takes, the made materials' inside it included, is
-- there where the book names the maker's cast.
local function madeFigure(self, memo, itemId, depth, path)
    local id = positiveInt(itemId, MAX_KEY_ID)
    local list = id and type(memo.makers) == "table" and memo.makers[id] or nil
    if list == nil or depth < 1 or path[id] then return nil end
    path[id] = true
    local best, bestWorth = nil, nil
    for _, entry in ipairs(list) do
        if not makerCooled(self, entry, memo) and not makerLoops(entry, path) then
            local total, parts, from, fromAt = 0, {}, nil, nil
            local seconds = entry.seconds
            for index, reagent in ipairs(entry.reagents) do
                local figure, pricedId, count = slotFigure(self, memo, reagent, reagent.qty)
                local made, madeId, madeCount = slotMade(self, memo, reagent, reagent.qty,
                    depth - 1, path)
                -- What one craft's material costs bought, where it is made.
                local buys = nil
                if made ~= nil and madeWins(made, madeCount, figure, count) then
                    buys = figure ~= nil and figure.copper * count or nil
                    figure, pricedId, count = made, madeId, madeCount
                    if made.seconds ~= nil then seconds = (seconds or 0) + made.seconds * madeCount end
                end
                if figure == nil then
                    total = nil
                    break
                end
                total = total + figure.copper * count
                parts[index] = { itemId = reagent.itemId, pricedId = pricedId, qty = count,
                    figure = figure, buys = buys }
                local leaf = figure.basis == "made" and figure.from or figure
                local at = figureStamp(self, leaf)
                if from == nil or (at ~= nil and (fromAt == nil or at < fromAt)) then
                    from, fromAt = leaf, at
                end
            end
            if total ~= nil then
                local unit = math.ceil(total / entry.makes)
                local each = seconds ~= nil and seconds / entry.makes or nil
                local worth = unit + (each or 0) * BBB.CRAFT_SECOND_COPPER
                if unit > 0 and (best == nil or worth < bestWorth) then
                    bestWorth = worth
                    best = { copper = unit, basis = "made", from = from, maker = entry.key,
                        makes = entry.makes, parts = parts, seconds = each, cast = entry.seconds,
                        recipe = { reagents = entry.reagents, outputItemId = id,
                            outputQty = entry.makes } }
                end
            end
        end
    end
    path[id] = nil
    return best
end

-- The best made figure among one slot's tiers, each at its own count, its casting counted, or
-- nil.
slotMade = function(self, memo, reagent, qty, depth, path)
    if depth < 1 then return nil end
    local best, bestId, bestQty = nil, nil, nil
    local function worth(made, count) return made.copper * count + castWorth(made, count) end
    local ids = { reagent.itemId }
    if type(reagent.alternatives) == "table" then
        for _, other in ipairs(reagent.alternatives) do ids[#ids + 1] = other end
    end
    for _, id in ipairs(ids) do
        local made = madeFigure(self, memo, id, depth, path)
        local count = tierCount(reagent, id, qty or 1)
        if made ~= nil and (best == nil or worth(made, count) < worth(best, bestQty)) then
            best, bestId, bestQty = made, id, count
        end
    end
    return best, bestId, bestQty
end

-- `CraftQuote`'s figure for an item a player buys or makes: the made figure where making one by a
-- recipe this character knows saves more than its casting is worth (`madeWins`), as for a recipe's
-- material, else the bought one. An item no known recipe makes
-- is the bought figure alone, and asking costs it nothing more; a memo whose `make` is false
-- makes nothing.
makeQuote = function(self, memo, id)
    local bought = self:CraftQuote(id, memo, true)
    if BBB.FIRST_OPEN ~= true or memo.make == false then return bought end
    if memo.makers == nil then memo.makers = makerIndex(self) end
    if type(memo.makers) ~= "table" or memo.makers[id] == nil then return bought end
    local made = madeFigure(self, memo, id, MAKE_DEPTH, {})
    if made ~= nil and madeWins(made, 1, bought, 1) then return made end
    return bought
end

-- One cost part of `recipe` made or bought by BBB:CraftMadePays over the crafts counted
-- (`recipe.crafts`, one), or as a count of more than this recipe found (`recipe.ways`, by item),
-- unless the player flipped it this session and both are there. Keeps both figures on the part
-- (`made` with the item it makes, `madeId`, and `bought`), the way it took (`way`), the player's word
-- where that decided it (`choice`), the way that costs less money (`cheaper`) and whether both are
-- there (`flip`).
local function makeOrBuy(self, memo, part, reagent, qty, key, path, recipe)
    local made, madeId, madeQty = slotMade(self, memo, reagent, qty, MAKE_DEPTH, path)
    if made == nil then return end
    local bought, crafts = part.figure, positiveInt(recipe.crafts) or 1
    local pays, less = self:CraftMadePays(made, madeQty * crafts,
        bought ~= nil and bought.copper * part.qty * crafts or nil, memo)
    local choice = bought ~= nil and key ~= nil and makeChoice[key .. "|" .. part.itemId] or nil
    local way = pays and "made" or "bought"
    if choice ~= nil then
        way = choice == "make" and "made" or "bought"
    elseif bought ~= nil and type(recipe.ways) == "table" then
        way = recipe.ways[part.itemId] or way
    end
    part.made, part.bought, part.cheaper = made, bought, less and "made" or "bought"
    part.madeId, part.choice, part.way, part.flip = madeId, choice, way, bought ~= nil
    if way == "made" then part.figure, part.pricedId, part.qty = made, madeId, madeQty end
end

--- The recipes this character knows that make `itemId`, none with a cooldown: `{ { key, output,
--- makes, reagents, seconds } }`, the index's own entries (read them only), `seconds` one craft's
--- cast where the shipped book names it. Reads no price. Empty off Retail and WoW Forever.
function BBB:CraftMakers(itemId, memo)
    local out = {}
    local id = positiveInt(itemId, MAX_KEY_ID)
    if id == nil or BBB.FIRST_OPEN ~= true then return out end
    memo = type(memo) == "table" and memo or self:CraftQuoteMemo()
    if type(memo.makers) ~= "table" then memo.makers = makerIndex(self) end
    for _, entry in ipairs(memo.makers[id] or {}) do
        if not makerCooled(self, entry, memo) then out[#out + 1] = entry end
    end
    return out
end

--- The way the player chose this session for `itemId` in the recipe `key`: "make", "buy"
--- or nil for the one the cost takes by itself.
function BBB:CraftMakeChoice(key, itemId)
    local id = positiveInt(itemId, MAX_KEY_ID)
    if not validKey(key) or id == nil then return nil end
    return makeChoice[key .. "|" .. id]
end

--- Count `itemId` in the recipe `key` as made ("make") or bought ("buy") for the rest of
--- the session, or as the cost takes it by itself again (nil). Never saved. Answers whether it
--- was taken.
function BBB:CraftSetMakeChoice(key, itemId, way)
    local id = positiveInt(itemId, MAX_KEY_ID)
    if not validKey(key) or id == nil or (way ~= nil and way ~= "make" and way ~= "buy") then
        return false
    end
    local slot = key .. "|" .. id
    if makeChoice[slot] == nil and way ~= nil then
        if makeChoices >= MAKE_CHOICES_MAX then return false end
        makeChoices = makeChoices + 1
    elseif makeChoice[slot] ~= nil and way == nil then
        makeChoices = makeChoices - 1
    end
    makeChoice[slot] = way
    queueMoved()
    return true
end

-- Every made part of `parts` at most `MAKE_DEPTH` levels down, with how many of it
-- `times` crafts take: `visit(part, need, level)` answers the crafts its maker runs, or
-- nil to go no deeper.
local function eachMade(parts, times, level, visit)
    for _, part in ipairs(type(parts) == "table" and parts or {}) do
        local figure = type(part) == "table" and part.figure or nil
        if type(figure) == "table" and figure.basis == "made" and level <= MAKE_DEPTH
            and type(figure.recipe) == "table" then
            local crafts = visit(part, (tonumber(part.qty) or 0) * times, level)
            if crafts ~= nil and crafts > 0 then eachMade(figure.parts, crafts, level + 1, visit) end
        end
    end
end

--- Every item a recipe's made materials name (`sums`, its `CraftRowMath`): each made item,
--- and each material and tier of its maker, as a set, for a caller counting the account's
--- stock before `CraftMakeRows`.
function BBB:CraftMadeItems(sums)
    local out = {}
    eachMade(type(sums) == "table" and sums.parts or nil, 1, 1, function(part)
        out[part.pricedId or part.itemId] = true
        for _, reagent in ipairs(part.figure.recipe.reagents) do
            out[reagent.itemId] = true
            for _, other in ipairs(type(reagent.alternatives) == "table" and reagent.alternatives
                or {}) do
                out[other] = true
            end
        end
        return 1
    end)
    return out
end

--- What a shopping hand-off counts for `crafts` of `recipe` (a `CraftNeeds` row's recipe)
--- whose cost made some materials (`sums`, its `CraftRowMath`): its own row, then for each
--- made material the crafts of its maker that what the account holds of it leaves to make,
--- two levels at most, what it holds drawn on once however many branches take the item.
--- Answers those rows and the made items, whose own lines the crafts cover. `carried` and
--- `stored` as `CraftNeeds` takes them.
function BBB:CraftMakeRows(recipe, crafts, sums, carried, stored)
    local rows, covered = { { recipe = recipe, crafts = crafts } }, {}
    local times = positiveInt(crafts)
    if times == nil then return rows, covered end
    carried = type(carried) == "table" and type(carried.byId) == "table" and carried.byId or {}
    stored = type(stored) == "table" and stored or {}
    local held = {}
    eachMade(type(sums) == "table" and sums.parts or nil, times, 1, function(part, need)
        local id = part.pricedId or part.itemId
        if held[id] == nil then
            local place = type(stored[id]) == "table" and stored[id] or {}
            held[id] = (tonumber(carried[id]) or 0) + (tonumber(place.bank) or 0)
                + (tonumber(place.alts) or 0)
        end
        local take = math.max(0, math.min(need, held[id]))
        held[id] = held[id] - take
        local short = need - take
        covered[id] = true
        if short <= 0 then return nil end
        local runs = math.ceil(short / part.figure.makes)
        rows[#rows + 1] = { recipe = part.figure.recipe, crafts = runs }
        return runs
    end)
    return rows, covered
end

--- One recipe's money in integer copper for one craft: `recipe` = { reagents = { { itemId,
--- qty, alternatives?, optional? } }, outputItemId?, outputQty?, key?, outlet?, typed?, crafts?,
--- ways? }. An
--- unpriced required reagent leaves `cost` nil and names it in `missing`, never zero; an
--- enchant has a cost and no value. The cut rounds down. On Retail and WoW Forever a material
--- this character can make is made or bought (`makeOrBuy`); `key`, the recipe's, finds the
--- player's flips; `crafts`, how many are made at once, and `ways` ({ [itemId] = "made" or
--- "bought" }) decide it with them; `outlet` counts the product where it sells best
--- (`countOutlets`); and
--- `typed` takes the prices this character typed for `key` over the quote's (`basis`
--- "typed"; a typed product keeps the quote's figure as `quoteFigure`).
function BBB:CraftRowMath(recipe, memo)
    local out = { parts = {}, cutBps = self:CraftCutBps() }
    if type(recipe) ~= "table" then return out end
    memo = type(memo) == "table" and memo or self:CraftQuoteMemo()
    local first = BBB.FIRST_OPEN == true
    local make = first and memo.make ~= false
    if make and memo.makers == nil then memo.makers = makerIndex(self) end
    local key = validKey(recipe.key) and recipe.key or nil
    local typed = first and recipe.typed == true and key ~= nil and typedEntry(key) or nil
    -- The recipe's own product is never made on the way to it.
    local path = {}
    local root = positiveInt(recipe.outputItemId, MAX_KEY_ID)
    if root ~= nil then path[root] = true end
    local reagents = type(recipe.reagents) == "table" and recipe.reagents or {}
    local cost, complete = 0, #reagents > 0
    for index = 1, #reagents do
        local reagent = reagents[index]
        local qty = type(reagent) == "table" and positiveInt(reagent.qty) or nil
        local itemId = type(reagent) == "table" and positiveInt(reagent.itemId) or nil
        if qty ~= nil and itemId ~= nil and reagent.optional ~= true then
            local figure, pricedId, pricedQty = slotFigure(self, memo, reagent, qty)
            local part = { itemId = itemId, pricedId = pricedId, qty = pricedQty or qty,
                figure = figure }
            local own = typed and typedCopper(typed[itemId]) or nil
            if own ~= nil then
                part.figure, part.pricedId, part.qty = { copper = own, basis = "typed" }, itemId, qty
            elseif make then
                makeOrBuy(self, memo, part, reagent, qty, key, path, recipe)
            end
            out.parts[#out.parts + 1] = part
            if part.figure == nil then
                complete = false
                if out.missing == nil then out.missing = itemId end
            else
                cost = cost + part.figure.copper * part.qty
            end
        elseif reagent == nil or reagent.optional ~= true then
            complete = false
        end
    end
    if complete then out.cost = cost end
    local outputId = positiveInt(recipe.outputItemId)
    local outputQty = positiveInt(recipe.outputQty) or 1
    out.outputQty = outputQty
    if outputId == nil then
        out.noOutput = true
    else
        local figure = self:CraftQuote(outputId, memo, false)
        local own = typed and typedCopper(typed.p) or nil
        if own ~= nil then
            out.quoteFigure = figure
            figure = { copper = own, basis = "typed" }
        end
        out.valueFigure = figure
        if figure ~= nil then
            out.value = figure.copper * outputQty
            out.cut = math.floor(out.value * out.cutBps / 10000)
            if out.cost ~= nil then out.profit = out.value - out.cut - out.cost end
        end
        if first and recipe.outlet == true then countOutlets(self, memo, out, outputId, outputQty) end
    end
    return out
end

--- One recipe record (`BBB:CraftReadRecipe`) as `CraftRowMath` input and its money for one
--- craft: `math, input`, or nil where the record takes no figure (absent, not learnt, or
--- `produces` "none"). Only an "item" record is valued; "target" and "unknown" are costed.
function BBB:CraftMathForRecord(record, memo)
    if type(record) ~= "table" or record.learned ~= true then return nil end
    if record.produces == "none" then return nil end
    local reagents = {}
    for index, entry in ipairs(type(record.reagents) == "table" and record.reagents or {}) do
        if type(entry) == "table" then
            reagents[index] = { itemId = entry.itemId, qty = entry.qty,
                alternatives = entry.alternatives, tierQty = entry.tierQty,
                optional = entry.optional }
        else
            reagents[index] = {}
        end
    end
    -- A list the reader said is not whole is never a sum: one empty slot leaves the cost,
    -- and so the profit, unset.
    if record.readable == false then reagents[#reagents + 1] = {} end
    -- A product whose made count the client did not give is costed and never valued:
    -- CraftRowMath would take one, and a multi-output recipe valued as one item shows
    -- a wrong profit.
    local input = {
        reagents = reagents,
        outputItemId = record.produces == "item" and record.qtyUnknown ~= true
            and record.outputItemId or nil,
        outputQty = record.outputQty,
        key = record.key,
        outlet = true,
    }
    local result = self:CraftRowMath(input, memo)
    result.produces = record.produces
    result.readable = record.readable ~= false
    result.qtyUnknown = record.qtyUnknown == true
    return result, input
end

-- ── The queue's bill of materials ───────────────────────────────────────────

-- What `units` of tier `id` held in one place count toward a needs line: themselves, or
-- on a line counted in crafts (`per` the priced tier's count), the crafts they fill at
-- the tier's own count, in the priced tier's units.
local function heldUnits(line, per, id, units)
    units = tonumber(units) or 0
    if per == nil then return units end
    local count = positiveInt(line.tierQty[id]) or line.qty
    return math.floor(units / count) * per
end

-- `locked`: carried units in stacks the player locked, the player's own toward what is
-- short, apart from the bags they cannot be crafted from now.
local HELD_PLACES = { "bags", "locked", "bank", "alts" }

-- One line against the stock the lines before it left: what each place holds for it (in
-- its own units, `per` as `heldUnits`), then what it takes, so a stack two lines name is
-- counted once. A line takes its own item first in every place, then its other tiers,
-- which may be another line's own item; a line counted in crafts takes whole crafts.
local function drawLine(line, per, heldOf)
    local held = { bags = 0, locked = 0, bank = 0, alts = 0 }
    for _, id in ipairs(line.tiers) do
        local stock = heldOf(id)
        for _, place in ipairs(HELD_PLACES) do
            held[place] = held[place] + heldUnits(line, per, id, stock[place])
        end
    end
    local left = per ~= nil and line.crafts or line.need
    for _, id in ipairs(line.tiers) do
        local stock = heldOf(id)
        local count = per ~= nil and (positiveInt(line.tierQty[id]) or line.qty) or 1
        for _, place in ipairs(HELD_PLACES) do
            local fill = math.floor(stock[place] / count)
            if fill > left then fill = left end
            if fill > 0 then
                stock[place] = stock[place] - fill * count
                left = left - fill
            end
        end
    end
    return held
end

-- The materials `rows` ({ { recipe, crafts } }) take, one line an item in the order first asked
-- for, a quality slot's other tiers beside its own, less what the rows' own crafts make
-- (`making`, [itemId] = units): plain lines take from that first, then the lines counted in
-- crafts, and a line it covers is left out.
local function needLines(rows, making)
    local byId, order = {}, {}
    for _, entry in ipairs(type(rows) == "table" and rows or {}) do
        local crafts = positiveInt(entry.crafts)
        local recipe = type(entry.recipe) == "table" and entry.recipe or nil
        if crafts ~= nil and recipe ~= nil and type(recipe.reagents) == "table" then
            for _, reagent in ipairs(recipe.reagents) do
                local itemId = type(reagent) == "table" and positiveInt(reagent.itemId) or nil
                local qty = type(reagent) == "table" and positiveInt(reagent.qty) or nil
                if itemId ~= nil and qty ~= nil and reagent.optional ~= true then
                    -- A slot whose tiers take counts of their own is a line of its own,
                    -- counted in crafts: one tier fills the slot alone at its count.
                    local variable = type(reagent.tierQty) == "table"
                    local key = variable and ("v%d:%d"):format(itemId, qty) or itemId
                    local line = byId[key]
                    if line == nil then
                        line = { key = key, itemId = itemId, need = 0, crafts = 0, qty = qty,
                            tiers = { itemId }, listed = { [itemId] = true },
                            tierQty = variable and reagent.tierQty or nil }
                        byId[key] = line
                        order[#order + 1] = line
                    end
                    line.need = line.need + qty * crafts
                    line.crafts = line.crafts + crafts
                    for _, other in ipairs(type(reagent.alternatives) == "table"
                        and reagent.alternatives or {}) do
                        local id = positiveInt(other)
                        if id ~= nil and not line.listed[id] then
                            line.listed[id] = true
                            line.tiers[#line.tiers + 1] = id
                        end
                    end
                end
            end
        end
    end
    local made = {}
    for id, units in pairs(type(making) == "table" and making or {}) do
        local item, count = positiveInt(id), tonumber(units)
        if item ~= nil and count ~= nil and count >= 1 then made[item] = math.floor(count) end
    end
    if next(made) ~= nil then
        local kept = {}
        for pass = 1, 2 do
            for _, line in ipairs(order) do
                if (line.tierQty == nil) == (pass == 1) then
                    for _, id in ipairs(line.tiers) do
                        local have = made[id] or 0
                        if have > 0 and line.tierQty == nil then
                            local take = math.min(have, line.need)
                            line.need, made[id] = line.need - take, have - take
                        elseif have > 0 then
                            local per = positiveInt(line.tierQty[id]) or line.qty
                            local take = math.min(line.crafts, math.floor(have / per))
                            line.crafts, made[id] = line.crafts - take, have - take * per
                        end
                    end
                end
            end
        end
        for _, line in ipairs(order) do
            if (line.tierQty == nil and line.need or line.crafts) > 0 then kept[#kept + 1] = line end
        end
        order = kept
    end
    return order
end

--- What the whole queue needs, item by item, against what the player holds. `opts`:
--- rows ({ recipe, crafts }), carried (`BBB:CraftCarried()`), stored ([itemId] = { bank,
--- alts }), memo, made ([itemId] = units the queue's own crafts make), priced ([itemId] = the
--- made part every row taking the item counts it at, false where those rows count it two ways,
--- "bought" where they buy it). A quality slot's other tiers count as held; `short` is what the
--- account holds nowhere, what a shopping list should buy. Held stock is counted once across
--- the lines: plain lines take it first (their slot has no other tier), then the lines counted
--- in crafts take from what is left. What the queue makes is taken off the need the same way
--- before any stock, and a line it covers is not listed. A plain line `priced` names a made part
--- for takes that part's figure; one it names false, or a line counted in crafts it names at
--- all but "bought", takes none. Each line keeps its `key` and its `tiers`; `left` is the stock
--- the lines left of each item they asked for, by place.
function BBB:CraftNeeds(opts)
    opts = type(opts) == "table" and opts or {}
    local memo = type(opts.memo) == "table" and opts.memo or self:CraftQuoteMemo()
    local carried = type(opts.carried) == "table" and opts.carried or { byId = {} }
    local stored = type(opts.stored) == "table" and opts.stored or {}
    local order = needLines(opts.rows, opts.made)
    local pool = {}
    -- The units in carried stacks the player locked.
    local function lockedOf(id)
        local held = type(carried.heldById) == "table" and tonumber(carried.heldById[id]) or 0
        return held > 0 and held or 0
    end
    local function heldOf(id)
        local stock = pool[id]
        if stock == nil then
            local place = type(stored[id]) == "table" and stored[id] or {}
            local bags = (tonumber(carried.byId and carried.byId[id]) or 0) - lockedOf(id)
            stock = { bags = bags > 0 and bags or 0, locked = lockedOf(id),
                bank = tonumber(place.bank) or 0, alts = tonumber(place.alts) or 0 }
            pool[id] = stock
        end
        return stock
    end
    local entries = {}
    local priced = type(opts.priced) == "table" and opts.priced or {}
    local function count(index, line)
        local figure, pricedId, pricedQty = slotFigure(self, memo, { itemId = line.itemId,
            alternatives = { unpack(line.tiers, 2) }, tierQty = line.tierQty }, line.qty)
        local own = priced[line.itemId]
        if own == false or (own ~= nil and own ~= "bought" and line.tierQty ~= nil) then
            figure, pricedId, pricedQty = nil, nil, nil
        elseif type(own) == "table" then
            figure, pricedId = own.figure, own.pricedId or line.itemId
        end
        -- A line counted in crafts states what it holds in the priced tier's count: the
        -- crafts each place's stock of each tier fills, at the tier the cost priced.
        local per = line.tierQty and (pricedQty or line.qty) or nil
        if per ~= nil then line.need = per * line.crafts end
        local held = drawLine(line, per, heldOf)
        local short = line.need - held.bags - held.locked - held.bank - held.alts
        if short < 0 then short = 0 end
        -- `pricedId` is the tier the figure priced (the cheapest of a quality slot's),
        -- so a shopping hand-off buys the item "To buy" costed rather than the slot's
        -- first tier at another price.
        entries[index] = { key = line.key, itemId = line.itemId, pricedId = pricedId,
            need = line.need, bags = held.bags, bank = held.bank, alts = held.alts,
            short = short, figure = figure, locked = held.locked, tiers = line.tiers }
    end
    for index, line in ipairs(order) do
        if line.tierQty == nil then count(index, line) end
    end
    for index, line in ipairs(order) do
        if line.tierQty ~= nil then count(index, line) end
    end
    local out = { lines = {}, total = 0, unpriced = 0, short = 0, left = pool }
    for index = 1, #order do
        local entry = entries[index]
        if entry.short > 0 then
            out.short = out.short + 1
            if entry.figure ~= nil then
                entry.shortCost = entry.figure.copper * entry.short
                out.total = out.total + entry.shortCost
            else
                out.unpriced = out.unpriced + 1
            end
        end
        out.lines[index] = entry
    end
    return out
end

-- ── What the queue keeps from being sold ────────────────────────────────────

-- `source` where it lists every material of its recipe, else nil.
local function wholeRecipe(source)
    local list = type(source) == "table" and type(source.reagents) == "table" and source.reagents
        or {}
    for _, reagent in ipairs(list) do
        if type(reagent) ~= "table" or positiveInt(reagent.itemId) == nil
            or positiveInt(reagent.qty) == nil then
            return nil
        end
    end
    return #list > 0 and source or nil
end

-- `source` with the materials it names alone, or nil where it names none: a slot can take a currency, or
-- goods the game did not name or count.
local function namedRecipe(source)
    local named = {}
    for _, reagent in ipairs(type(source) == "table" and type(source.reagents) == "table" and source.reagents
        or {}) do
        if type(reagent) == "table" and positiveInt(reagent.itemId) and positiveInt(reagent.qty) then
            named[#named + 1] = reagent
        end
    end
    return #named > 0 and setmetatable({ reagents = named }, { __index = source }) or nil
end

-- A queued recipe as the addon last read it: the stored schematic, else the row of a window
-- read this session, since the store holds no enchant, else the shipped book's, else what that
-- window's row does name.
local function queuedRecipe(self, key)
    local stored = callable(self.CraftSchematicFor) and wholeRecipe(self:CraftSchematicFor(key))
    local shown = (self:CraftLiveRow(key))
    return stored or wholeRecipe(shown) or wholeRecipe(self:CraftBookRow(key)) or namedRecipe(shown)
end

-- The count behind CraftQueueNeeds: `DEPTH`, how many makings deep it follows a part.
local KEEP = { DEPTH = MAKE_DEPTH }

-- The recipes this character knows that make item `id`, none with a cooldown. Reads no price;
-- `count` is one count's memo.
function KEEP.makers(self, id, count)
    if callable(self.CraftMakers) then return self:CraftMakers(id, count) end
    count.makers = count.makers or makerIndex(self)
    local out = {}
    for _, entry in ipairs(count.makers[id] or {}) do
        if not makerCooled(self, entry, count) then out[#out + 1] = entry end
    end
    return out
end

-- How often a needs line is filled, and how many units of tier `id` fill it once: a line counted
-- in crafts takes the tier's own count a craft, any other goes unit by unit.
function KEEP.fill(line, id)
    if line.tierQty == nil then return line.need, 1 end
    return line.crafts, positiveInt(line.tierQty[id]) or line.qty
end

-- The units of item `id` in the bags no line of this count has drawn yet, less what others take.
function KEEP.free(self, id, count)
    local free = count.free[id]
    if free == nil then
        count.own.carried = count.own.carried or (callable(self.CraftCarried) and self:CraftCarried())
            or { byId = {} }
        free = tonumber(count.own.carried.byId[id]) or 0
        if count.others ~= nil then free = math.max(0, free - count.others(id)) end
    end
    return free
end

-- What making `units` of item `id` takes, by item: the most any one of its recipes does, since only
-- a price says which of them is used. `path`: the items on the way to it, which no maker may take.
function KEEP.making(self, id, units, depth, path, count)
    local most, inside = {}, { [id] = true }
    for item in pairs(path) do inside[item] = true end
    for _, maker in ipairs(KEEP.makers(self, id, count)) do
        if not makerLoops(maker, inside) then
            local takes = {}
            count.own.keys[maker.key] = true
            KEEP.take(self, needLines({ { recipe = maker, crafts = math.ceil(units / maker.makes) } }),
                depth - 1, inside, takes, count)
            for item, n in pairs(takes) do
                if n > (most[item] or 0) then most[item] = n end
            end
        end
    end
    return most
end

-- `lines` into `out` by item: every tier of a slot at the slot's whole count, since any of them
-- fills it, and beside a part this character makes what its making takes for the units the bags do
-- not hold, `depth` makings deep. The bags are drawn for every line before any part is followed, so
-- a unit is counted once.
function KEEP.take(self, lines, depth, path, out, count)
    local short = {}
    for _, line in ipairs(lines) do
        local above, parts = line.above or path, {}
        for _, id in ipairs(line.tiers) do
            local times, per = KEEP.fill(line, id)
            out[id] = (out[id] or 0) + times * per
            if depth > 0 and not line.bought and not above[id] and #KEEP.makers(self, id, count) > 0 then
                parts[#parts + 1] = id
            end
        end
        local left = #parts > 0 and (KEEP.fill(line, line.itemId)) or 0
        for _, id in ipairs(left > 0 and line.tiers or {}) do
            local _, per = KEEP.fill(line, id)
            local free = KEEP.free(self, id, count)
            local fills = math.min(left, math.floor(free / per))
            count.free[id], left = free - fills * per, left - fills
        end
        if left > 0 then short[#short + 1] = { line = line, parts = parts, left = left, above = above } end
    end
    for _, entry in ipairs(short) do
        for _, id in ipairs(entry.parts) do
            local _, per = KEEP.fill(entry.line, id)
            for item, n in pairs(KEEP.making(self, id, entry.left * per, depth, entry.above, count)) do
                out[item] = (out[item] or 0) + n
            end
        end
    end
end

--- What the player's own queue rows still take from outside, `{ [itemId] = units }`: the Materials
--- tab's lines, so what the queue makes itself is taken off, with every tier of a quality slot at
--- the slot's whole count and, beside a part this character makes, the materials of the units the
--- bags do not hold (Shop missing buys those), unless every recipe that takes it is set to buy it.
--- `covered` ({ [key] = crafts }) are crafts counted elsewhere already, a held leveling route's;
--- `others(itemId)` the units of the bags that go elsewhere (a quest's), so that a part they hold is
--- still to be made. A recipe neither a window nor the shipped book has read takes nothing.
---
--- The second answer is the same count told apart: `direct`, what the queued recipes take themselves,
--- by item; `makes`, what they make, by item; `slots`, each quality slot among them, `{ tiers, times,
--- per }`, filled `times` over by `per[id]` of any one tier; `keys`, every recipe counted, the parts'
--- included; and `carried`, the reading of the bags (BBB:CraftCarried's) it took, `carried` where
--- given, or nil where it asked for none.
function BBB:CraftQueueNeeds(covered, carried, others)
    covered = type(covered) == "table" and covered or {}
    local own = { direct = {}, makes = {}, slots = {}, keys = {}, carried = carried }
    local rows, out, above, made = {}, {}, {}, {}
    for _, row in ipairs(self:CraftQueueLocalRows()) do
        local crafts = row.qty - (tonumber(covered[row.key]) or 0)
        local recipe = crafts > 0 and queuedRecipe(self, row.key) or nil
        if recipe ~= nil then
            rows[#rows + 1] = { recipe = recipe, crafts = crafts }
            own.keys[row.key] = true
            local product, each = positiveInt(recipe.resultItemId), positiveInt(recipe.resultQty)
            local takesOwn = false
            for _, reagent in ipairs(recipe.reagents) do
                local id = positiveInt(reagent.itemId)
                takesOwn = takesOwn or id == product
                above[id] = above[id] or {}
                if product ~= nil then above[id][product] = true end
                if self:CraftMakeChoice(row.key, id) ~= "buy" then made[id] = true end
            end
            -- A recipe that takes its own product makes none for the others.
            if product ~= nil and each ~= nil and not takesOwn then
                own.makes[product] = (own.makes[product] or 0) + each * crafts
            end
        end
    end
    local lines = needLines(rows, own.makes)
    for _, line in ipairs(lines) do
        line.above, line.bought = above[line.itemId], not made[line.itemId]
        local slot = { tiers = line.tiers, per = {} }
        for _, id in ipairs(line.tiers) do
            slot.times, slot.per[id] = KEEP.fill(line, id)
            own.direct[id] = (own.direct[id] or 0) + slot.times * slot.per[id]
        end
        if #line.tiers > 1 then own.slots[#own.slots + 1] = slot end
    end
    KEEP.take(self, lines, KEEP.DEPTH, {}, out, { own = own, free = {}, others = others })
    return out, own
end

--- What `CraftQueueNeeds` counts from beside the bags, to hold against a later answer: the queue's
--- own mark (`queueMark`), the schematic store's, and the stored rows.
function BBB:CraftQueueSerial()
    local store = storedQueue()
    local recipes = callable(self.CraftSchematicsChangedAt) and self:CraftSchematicsChangedAt() or nil
    return queueMark, recipes, store and store.rows
end

-- ── Handing the shortfall to a shopping list ────────────────────────────────

--- The name of the shopping list the crafting menu fills, in the client's language.
function BBB:CraftShopListName()
    return label("CRAFT_SHOP_LIST_NAME", "Crafting materials")
end

--- Put what is short on the crafting menu's own shopping list (ShoppingLists.lua),
--- creating it when absent. `lines`: `{ { itemId, short } }`. Only what the list does not
--- already hold is added, all or nothing. Answers the list id and the count added, or
--- `nil, code, sentence`.
function BBB:CraftShopShortfall(lines)
    if not callable(self.ShoppingLocalAddItems) then return nil, "no_lists" end
    local name = self:CraftShopListName()
    local onList, listId = {}, nil
    if callable(self.ShoppingLocalLists) then
        local ok, lists = pcall(self.ShoppingLocalLists, self)
        if ok and type(lists) == "table" then
            for _, list in ipairs(lists) do
                if type(list) == "table" and type(list.name) == "string"
                    and list.name:lower() == name:lower() then
                    listId = list.id
                    for _, line in ipairs(type(list.lines) == "table" and list.lines or {}) do
                        local id = positiveInt(line.itemId)
                        local left = tonumber(line.remaining) or tonumber(line.qty) or 0
                        if id ~= nil then onList[id] = (onList[id] or 0) + left end
                    end
                end
            end
        end
    end
    -- Two needs lines can be short of one item (a tier slot and a plain slot); the list
    -- is measured against their sum, once.
    local shortOf, ids = {}, {}
    for _, line in ipairs(type(lines) == "table" and lines or {}) do
        local id = type(line) == "table" and positiveInt(line.itemId) or nil
        local short = type(line) == "table" and positiveInt(line.short) or nil
        if id ~= nil and short ~= nil then
            if shortOf[id] == nil then ids[#ids + 1] = id end
            shortOf[id] = (shortOf[id] or 0) + short
        end
    end
    local rows = {}
    for _, id in ipairs(ids) do
        local wanted = shortOf[id] - (onList[id] or 0)
        if wanted > 0 then rows[#rows + 1] = { itemId = id, qty = wanted } end
    end
    if #rows == 0 then return listId, 0 end
    local ok, id, count, sentence = pcall(self.ShoppingLocalAddItems, self, name, rows)
    if not ok then return nil, "store_unreadable" end
    if id == nil then return nil, count, sentence end
    return id, count
end
