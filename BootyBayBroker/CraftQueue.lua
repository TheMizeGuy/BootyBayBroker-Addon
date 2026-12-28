-- The crafting menu's model: the recipes this character knows, the player's queue, and what each
-- recipe costs and earns. Draws nothing and crafts nothing. The only crafting file that may ask for
-- a price.

local _, BBB = ...

local label = BBB.LocaleLabel

-- Bridge.lua leaves this on `BBB` for this file alone, so it must load first.
local unitWalk = rawget(BBB, "_unitWalk")
BBB._unitWalk = nil

local function callable(value) return type(value) == "function" end

-- ── Bounds ──────────────────────────────────────────────────────────────────

local CHAR_DB = "BootyBayBrokerCharDB"
local STORE_VERSION = 1

-- `s:<spell id>` or `i:<result item id>`. A key made from a name (`n:`) is never stored.
local MAX_KEY_ID = 2147483647
-- 48 letters of two bytes, as many letters as Professions.lua takes of a line's name.
local MAX_LINE_BYTES = 96
local MAX_STORED_INT = 2 ^ 52

-- The most each store is budgeted for in SavedVarsBudget.lua. The matching `BBB` field may lower
-- it, never raise it.
local BILLED = { CRAFT_QUEUE_MAX_ROWS = 100, CRAFT_QUEUE_MAX_QTY = 1000, CRAFT_KNOWN_MAX_LINES = 24,
    CRAFT_KNOWN_MAX_CHARS = 20000, CRAFT_TYPED_RECIPES_MAX = 30, CRAFT_TYPED_PRICES_MAX = 8 }

-- Falls back to the default because another addon can overwrite a field of `BBB`.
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

-- Created only by a write, or every character that never opened the menu would save an empty table.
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

-- Functions, because Locales\enUS.lua loads after this file.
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

function BBB:CraftQueueRefusalText(code)
    local entry = type(code) == "string" and REFUSALS[code] or nil
    return entry and entry() or nil
end

-- ── The queue store ─────────────────────────────────────────────────────────

-- A row this file cannot read is hidden, never deleted, so a newer build can still read it.
local function storedQueue()
    local db = charDb(false)
    local store = db and db.craftQueue or nil
    if type(store) ~= "table" or store.v ~= STORE_VERSION or type(store.rows) ~= "table" then
        return nil
    end
    return store
end

-- What `CraftReadFamily` answers in place of a profession's name. An old saved queue may hold one
-- as a row's line.
local READERS_WORDS = { modern = true, legacy = true, craft = true }

local function readableRow(row)
    if type(row) ~= "table" or not validKey(row.k) then return nil end
    local qty = positiveInt(row.q, queueQtyMax())
    if qty == nil then return nil end
    if READERS_WORDS[row.line] then row.line = BBB:CraftKnownLineOf(row.k) end
    return {
        key = row.k, qty = qty, allocation = row.qa,
        line = validLine(row.line) and row.line or nil,
        at = positiveInt(row.at) or 0,
        castName = validLine(row.cn) and row.cn or nil,
    }
end

-- Nil for a store in an unknown shape (a newer build's, say): overwriting it would destroy the
-- player's queue.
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

-- A raise becomes a refusal, so it never escapes into the click that called it.
local function guarded(fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return refuse("store_unreadable") end
    return a, b, c
end

local armCastWatch, castIndexNow

-- Moves with every change to the queue, the recipes read or the make-or-buy choices
-- (`CraftQueueSerial`).
local queueMark = 0

local function queueMoved()
    queueMark = queueMark + 1
    if callable(BBB.NeedsChanged) then pcall(BBB.NeedsChanged, BBB) end
    if callable(BBB.CraftOverlayChanged) then pcall(BBB.CraftOverlayChanged, BBB) end
end

-- Which casts the queue has a row for. Kept so that the many casts it has none for, combat's
-- included, cost one table read. A queue write that can change it sets `dirty`.
local castIndex = { dirty = true, spells = {}, named = false }

--- The player's queue in their order, as fresh copies.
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

function BBB:CraftQueueQty(key)
    local store = storedQueue()
    if store == nil or not validKey(key) then return 0 end
    local _, row = rowIndex(store, key)
    return row and row.qty or 0
end

function BBB:CraftQueuedAllocation(key)
    local store = storedQueue()
    if store == nil or not validKey(key) then return nil end
    local _, row = rowIndex(store, key)
    if row then return row.allocation end
end

--- Adds to the existing row, or appends one. `castName` is what the game casts an item-keyed recipe
--- of the separate enchanting window as; it lets the player's own cast count the row down. Answers
--- the row's new quantity, or `nil, code, sentence`.
function BBB:CraftQueueAdd(key, qty, line, castName, allocation)
    return guarded(function()
        if allocation ~= nil and (not callable(self.CraftQualitySaved)
            or not self:CraftQualitySaved(key, allocation)) then return refuse("recipe_invalid") end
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
            if allocation then store.rows[index].qa = allocation end
            if validLine(line) then store.rows[index].line = line end
            if named then store.rows[index].cn = named end
            armCastWatch(self)
            queueMoved()
            return total
        end
        if countReadable(store) >= queueRowsMax() then return refuse("queue_full") end
        store.rows[#store.rows + 1] = {
            k = key, q = qty, line = validLine(line) and line or nil, at = now(), cn = named, qa = allocation,
        }
        armCastWatch(self)
        queueMoved()
        return qty
    end)
end

--- Zero or less removes the row. Answers the quantity that now stands.
function BBB:CraftQueueSet(key, qty, allocation)
    return guarded(function()
        if allocation ~= nil and (not callable(self.CraftQualitySaved)
            or not self:CraftQualitySaved(key, allocation)) then return refuse("recipe_invalid") end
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
        if allocation then store.rows[index].qa = allocation end
        queueMoved()
        return wanted
    end)
end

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

--- Leaves the rows this build cannot read. Answers how many rows went.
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

--- Takes `crafts` seen made off the row, and removes it at zero. Answers what remains.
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
--
-- Counts the player's rows down on `UNIT_SPELLCAST_SUCCEEDED`, the one signal every way of crafting
-- shares. Count nowhere else as well, or one craft counts twice.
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

local ENCHANTING_ROWS_MAX = 500

-- Whether the cast is the enchanting window's craft and not the use of a product that casts the
-- same name, such as an oil applied to a weapon. `GetCraftRecipeLink` gives the craft's spell where
-- the client has it.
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

-- A craft made by the task list's press is booked to the task by CraftAdapter.lua, so it must not
-- count down the player's own row too.
local function planLaneCast(spellId, castGUID)
    if not callable(BBB.CraftCastIsPlanLane) then return false end
    local ok, answer = pcall(BBB.CraftCastIsPlanLane, BBB, spellId, castGUID)
    return ok and answer == true
end

local function onCastEvent(frame, event, unit, castGUID, spellId)
    if event == "TRADE_SKILL_ITEM_CRAFTED_RESULT" and callable(BBB.CraftQualityResult) then
        BBB:CraftQualityResult(unit)
        return
    end
    if event ~= "UNIT_SPELLCAST_SUCCEEDED" then return end
    local index = castIndexNow()
    if next(index.spells) == nil and not index.named then
        -- Nothing a cast can name is queued: stop listening until a queue write arms the watch
        -- again.
        if callable(frame.UnregisterEvent) then
            pcall(frame.UnregisterEvent, frame, "UNIT_SPELLCAST_SUCCEEDED")
            if callable(BBB.CraftQualityResult) then
                pcall(frame.UnregisterEvent, frame, "TRADE_SKILL_ITEM_CRAFTED_RESULT")
            end
        end
        castArmed = false
        return
    end
    -- A secret unit or spell id can be neither compared nor used as a table key.
    if BBB.PlainValue(unit) ~= "player" or type(BBB.PlainValue(spellId)) ~= "number" then return end
    local key = queuedSpell(spellId)
    if key == nil then return end
    local task = planLaneCast(spellId, castGUID)
    if callable(BBB.CraftQualityCredit) then
        if not BBB:CraftQualityCredit(key, spellId, BBB.PlainValue(castGUID), task) then return end
    elseif task then return end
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
    if registered and callable(BBB.CraftQualityResult) and callable(castFrame.RegisterEvent) then
        pcall(castFrame.RegisterEvent, castFrame, "TRADE_SKILL_ITEM_CRAFTED_RESULT")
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

-- A comma separates keys in the stored string, so an expansion's name may not hold one.
local function validChild(name)
    return validLine(name) and not name:find(",", 1, true)
end

-- The tokens of a stored `keys` string: a key; `*s:2`, a key cast on a target; `>Child`, which
-- opens the keys of one Retail expansion. Unknown tokens are skipped.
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

-- Cached per stored string, because a line can hold thousands of keys and is asked for per row per
-- paint. Callers must not change what it answers.
local readings = setmetatable({}, { __mode = "k" })

local function parsedLine(entry)
    if type(entry) ~= "table" then return readLine(nil) end
    local cached = readings[entry]
    if cached ~= nil and cached.text == entry.keys then return cached.line end
    local line = readLine(entry)
    readings[entry] = { text = entry.keys, line = line }
    return line
end

local function lineKeys(entry)
    return parsedLine(entry).all
end

local droppedLines

--- The professions whose recipes are on record. The record keeps a dropped one until another window is
--- walked, so that one is left out here.
function BBB:CraftKnownLines()
    local out = {}
    local store = storedKnown()
    if store == nil then return out end
    local dropped = droppedLines(store) or {}
    for line, entry in pairs(store) do
        if validLine(line) and type(entry) == "table" and not dropped[line] then out[#out + 1] = line end
    end
    table.sort(out)
    return out
end

--- The recipes this character knows, of one line or of all. A key that two lines list is answered
--- once, under the first.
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

function BBB:CraftKnownLineOf(key)
    if not validKey(key) then return nil end
    for _, entry in ipairs(self:CraftKnownRecipes()) do
        if entry.key == key then return entry.line end
    end
    return nil
end

--- Whether the recipe is cast on a target (an enchant). Stored, because Retail's client answers a
--- recipe's type only while its window is loaded.
function BBB:CraftKnownOnTarget(key)
    if not validKey(key) then return false end
    local store = storedKnown()
    if store == nil then return false end
    for line, entry in pairs(store) do
        if validLine(line) and parsedLine(entry).cast[key] then return true end
    end
    return false
end

-- The names of the professions the character has, as a set. Nil where the client's answer is
-- missing, empty or part unnamed, so that a bad answer never removes a line.
local function heldProfessions()
    local list, info = rawget(_G, "GetProfessions"), rawget(_G, "GetProfessionInfo")
    if not callable(list) or not callable(info) then return nil end
    -- Any of the slots, seven on WoW Forever, may be nil, so read them by position.
    local slots = { pcall(list) }
    if not slots[1] then return nil end
    local held, any = {}, false
    for slot = 2, 8 do
        if slots[slot] ~= nil then
            local ok, name = pcall(info, slots[slot])
            if not ok or not validLine(name) then return nil end
            held[name], any = true, true
        end
    end
    return any and held or nil
end

-- What marks a line whose profession the client names (`held`): the language it does so in, because
-- each has a name of its own for it. An older build wrote `true`.
local function spoken()
    local code = BBB.ClientCall(rawget(_G, "GetLocale"))
    return type(code) == "string" and code or true
end

local typedListed, forgetUnlisted

-- An expansion marker left with no keys goes too.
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
--
-- `global.recipesKnown`: each character's copy of its own index, so another character can see who
-- knows a recipe. It stays on this computer: nothing uploads or shares it. Past the cap the oldest
-- copy goes, and comes back at that character's next login. `WRITS` holds the writs handed in on
-- WoW Forever.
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

-- `<REGION>/<Realm>/<Name>`, or nil while the game has not named the character.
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

-- Nil too where the store is in a shape this build did not write.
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

-- Answers `{ [line] = keys }` and the number of lines, cut at a whole key where the cap is reached.
function KNOWN_BY.copy()
    local known = storedKnown() or {}
    -- A line the client once named and no longer does is a dropped profession.
    local held = heldProfessions()
    local names = {}
    for line, entry in pairs(known) do
        if validLine(line) and type(entry) == "table" and type(entry.keys) == "string"
            and not (held ~= nil and entry.held and not held[line]) then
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

-- Whether `other` is on this character's side and not forgotten; `sameRealm` stands in where the
-- side is unknown.
function KNOWN_BY.near(other, sameRealm)
    if callable(BBB.CharacterForgotten) and BBB:CharacterForgotten(other) then return false end
    local side = nil
    if callable(BBB.OnThisSide) then side = BBB:OnThisSide(other) end
    if side == nil then return sameRealm end
    return side
end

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

--- Whether the character `who` knows the recipe, as of its last login. Nil where that profession
--- was never read there.
function BBB:CraftKnownOf(who, line, key)
    if not validKey(key) or not KNOWN_BY.offered() then return nil end
    local store = KNOWN_BY.store(false)
    local entry = store and store[who] or nil
    if type(entry) ~= "table" then return nil end
    if KNOWN_BY.lists(entry, key) then return true end
    if type(entry[line]) == "string" then return false end
    return nil
end

--- The account's other characters on this side that know the recipe, newest copy first. Characters
--- the player forgot are left out.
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

function BBB:CraftKnownWrits(key)
    local store = key ~= nil and KNOWN_BY.store(false) or nil
    local entry = store and store[key]
    local text = type(entry) == "table" and entry[KNOWN_BY.WRITS] or nil
    return type(text) == "string" and text or nil
end

--- A character's copy goes, and with the one playing its own index: another held it before.
function BBB:DropKnownRecipes(key)
    local store = KNOWN_BY.store(false)
    if store ~= nil and type(store[key]) == "table" then store[key] = nil end
    local db = key == KNOWN_BY.who() and charDb(false) or nil
    if db ~= nil then db.craftKnown = nil end
end

--- Called once the game has named the character (IdentityRepair.lua). Answers how many copies it
--- wrote.
function BBB:CraftKnownMirror()
    local ok, wrote = pcall(KNOWN_BY.mirror)
    return (ok and wrote) and 1 or 0
end

-- The window that lists a queued recipe says whose it is. A saved row can hold the profession's name in
-- another language of the game, or a wrong one from an older build, and would name that for good.
local function refileQueued(line, read)
    local store = storedQueue()
    for index = 1, store and #store.rows or 0 do
        local row = store.rows[index]
        if type(row) == "table" and read[row.k] then row.line = line end
    end
end

-- Record one line's keys. A `complete` walk replaces the line's index; any other only adds, because
-- what a partial or filtered read missed is not gone. `child` is the Retail expansion walked, and
-- only its group and the keys with no expansion are replaced. `heal` (the modern window) also takes
-- these keys off every other line, since that window can file a recipe under the wrong profession.
local function writeKnown(line, rows, complete, child, heal)
    if not validLine(line) or type(rows) ~= "table" then return false end
    -- The stored string cannot hold this expansion's name: file its keys under the line itself, and
    -- only add.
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
    -- The cap below keeps the first groups, so the expansion just walked comes first.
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
    -- Cut at a whole key: half a key is a different recipe.
    local limit = knownCharsMax()
    local used, kept, taken, full = 0, {}, {}, false
    -- Keys left out by a cap are still known recipes, so their typed prices stay.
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
    -- The line's own keys go first: whatever follows a `>` belongs to that expansion.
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
    local wasHeld = type(store[line]) == "table" and store[line].held or nil
    -- Drop a line only if the client once named its profession (`held`) and no longer does.
    -- Runeforging, Poisons and WoW Forever's First Aid may never be named, though the character has
    -- them.
    local held, tongue = heldProfessions(), spoken()
    local mark = wasHeld
    if held ~= nil then mark = held[line] and tongue or nil end
    store[line] = { at = now(), keys = table.concat(parts, ","), held = mark }
    if heal then
        local claimed = {}
        for key in pairs(read) do
            if taken[key] then claimed[key] = true end
        end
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
                    entry.held = tongue
                elseif entry.held then
                    -- Named in another language, the profession is not dropped, only not opened yet
                    -- under its new name.
                    if entry.held ~= true and entry.held ~= tongue then
                        for _, key in ipairs(lineKeys(entry)) do spared[key] = true end
                    end
                    store[name] = nil
                end
            end
        end
    end
    -- Past the cap the line read longest ago goes; it comes back when its window next opens.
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
    if complete then refileQueued(line, read) end
    pcall(KNOWN_BY.mirror)
    return true
end

-- ── The live window, one bounded read per frame ─────────────────────────────
--
-- One walk per profession window, `PROFESSIONS_ROWS_PER_TICK` rows a frame. The rows are kept after
-- the window closes, because only they hold the client's recipe names. `epoch` voids a timer set
-- for an earlier walk; `shut` is the profession of a list still answered after its window closed.
local live = { line = nil, named = false, rows = nil, cursor = 1, done = false,
    pending = false, epoch = 0, family = nil, startView = nil, collapsed = false,
    viewUnknown = false, child = nil, learnt = false, unlearned = nil,
    head = nil, confirmed = true, confirming = false, holds = 0, cut = false, again = 0,
    moved = false, shut = nil }
local seen = {}
local families = {}
-- Retail's recipes seen as not learned, by line. Kept for the session only: never stored or
-- uploaded.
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

-- How many list positions a read used up, rows and skipped entries together, so the next read
-- starts after them.
local function coveredRows(result)
    local skipped = type(result.skipped) == "table" and result.skipped or {}
    return (tonumber(result.read) or 0) + (tonumber(skipped.header) or 0)
        + (tonumber(skipped.unlearnt) or 0) + (tonumber(skipped.unreadableLearned) or 0)
        + (tonumber(skipped.unreadable) or 0)
end

-- The craft press addresses a legacy list by index, and only this walk sees the indexes, so they
-- are handed to CraftAdapter.lua.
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

-- The open window's line, and its expansion where the client names one apart from it.
local function openLine(self)
    local read = callable(self.CraftOpenLineNames) and self.CraftOpenLineNames
        or self.CraftOpenLine
    if not callable(read) then return nil end
    local ok, name, child = pcall(read, self)
    if ok and validLine(name) then return name, validLine(child) and child or nil end
    return nil
end

-- ── What a walk was a view of ──────────────────────────────────────────────
--
-- A legacy list is what the player's search, filters and closed headers leave, so its walk may
-- replace the index only if nothing narrowed it from first read to last. `GetAllRecipeIDs` ignores
-- filters, so a modern walk is whole where it read every recipe. A craft-window walk only adds.
local function legacyView(self)
    if not callable(self.ProfessionsLegacyViewSample) then return nil end
    local ok, sample = pcall(self.ProfessionsLegacyViewSample, self)
    if ok and type(sample) == "table" then return sample end
    return nil
end

local function authoritative(self)
    if live.viewUnknown then return false end
    if live.family == "modern" then return true end
    if live.family ~= "legacy" or live.collapsed then return false end
    local first, last = live.startView, legacyView(self)
    if first == nil or last == nil then return false end
    if not first.readable or not last.readable then return false end
    if first.filtered or last.filtered then return false end
    return first.key == last.key
end

-- A closed header hides its recipes, and the filter reads do not show it. MoP has subheaders that
-- close the same way.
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
--
-- WoW Forever's window names a newly clicked profession before its list changes, and fires no
-- event. So a walk waits while the list is changing or still starts with another line's recipes,
-- and its first rows count only once a later read finds the same start. A list that moves during
-- the walk files nothing.

-- Which line each list's first recipes belong to, one a line. `foreignHead` holds those of other
-- players' books seen since the window last opened, so that a list left over from one is not read
-- as the character's own.
local headLine, lineHead, foreignHead = {}, {}, {}

local function ownHead(line, head)
    if line == nil or head == nil or head == "" then return end
    local old, was = lineHead[line], headLine[head]
    if old ~= nil and old ~= head and headLine[old] == line then headLine[old] = nil end
    if was ~= nil and was ~= line and lineHead[was] == head then lineHead[was] = nil end
    lineHead[line], headLine[head] = head, line
end

-- How many reads may be held back before the walk gives up, so a client that never settles is not
-- asked for ever.
local HOLD_READS = 120

local function listSettling()
    local api = rawget(_G, "C_TradeSkillUI")
    if type(api) ~= "table" then return false end
    if BBB.PlainValue(BBB.ClientCall(api.IsDataSourceChanging)) == true then return true end
    return BBB.PlainValue(BBB.ClientCall(api.IsTradeSkillReady)) == false
end

-- The first ids of the modern list, each with its learned flag, or nil where one is secret or
-- unreadable. The flags matter: another player's book of the same profession lists the same ids.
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

-- How many reads to wait for the list to change after a profession was clicked in place. After that
-- the list is taken as the new line's: it had changed before the first look.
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
            -- The list moved during the walk, so its rows may belong to two professions.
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
            -- Still first in this window after every wait, so the list is this line's own.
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

-- Rows that no later read confirmed may be the previous profession's, so they are dropped. A walk
-- that was cut short only adds.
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

-- Spell id to the server time its cooldown ends, or false where none was seen running. Kept for the
-- session only.
local cooldownSeen = {}

-- A shorter cooldown is the global one, which some clients do not flag; no recipe's own is this
-- short.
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
        -- Only part of the list was read, so this walk may only add.
        if not read and type(BBB.NoteFault) == "function" then
            BBB.NoteFault("data", result, "recipe walk")
        end
        live.done, live.cut = true, true
        return
    end
    live.rows = live.rows or {}
    for index = 1, #result.rows do
        live.rows[#live.rows + 1] = result.rows[index]
        -- A list the client still answers after its window closed says nothing about cooldowns.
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
    -- The client API changed during the walk, so its rows are not one view of one list.
    if result.family ~= nil and live.family ~= nil and result.family ~= live.family then
        live.viewUnknown = true
    end
    -- One the client gives no details of, or no word on whether it is learned, may be known all the same.
    local skipped = type(result.skipped) == "table" and result.skipped or {}
    if live.family == "modern"
        and (tonumber(skipped.unreadable) or 0) + (tonumber(skipped.unreadableLearned) or 0) > 0 then
        live.viewUnknown = true
    end
    if live.family == "legacy" then noteCollapsed(live.cursor, covered, result.rows) end
    live.cursor = live.cursor + covered
    -- Fewer than asked for means the end of the list. Unconfirmed first rows need one more read.
    if covered < window then
        if live.confirmed or covered == 0 then live.done = true else live.confirming = true end
        -- Ask once more at the end whether the list moved.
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
        -- WoW Forever fires no event when the player clicks another profession. End the walk on
        -- what it read; the next ask walks the new one.
        local name, child = openLine(self)
        if name ~= (live.named and live.line or nil) or child ~= live.child then
            live.done, live.cut = true, true
            return finishWalk(self)
        end
        -- Another player's book opens in the same window under the same profession name. Read no
        -- more of it.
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

-- What the session read of a profession outlives its window, but not the profession.
local function forgetDropped(self)
    for line in pairs(droppedLines(storedKnown()) or {}) do
        if line == self:CraftLiveLine() then live.rows = {} end
        seen[line], seenUnlearned[line] = nil, nil
    end
end

--- Walk the open profession window if it has not been walked yet, or again with `restart`. Answers
--- the rows read so far; they outlive the window.
function BBB:CraftEnsureLive(restart)
    forgetDropped(self)
    if not callable(self.CraftReadFamily) then return live.rows end
    -- Another player's book is never walked; the last own window's rows stand.
    if self:CraftForeignWindow() then return live.rows end
    local ok, family = pcall(self.CraftReadFamily, self)
    -- The modern list is still answered after its window closes. Read on only if that window's walk
    -- did not finish.
    local shut = family == "modern" and openLine(self) == nil and self:CraftLiveLine() or nil
    if not ok or family == nil or family == "none"
        or (shut ~= nil and live.named and live.done and live.confirmed and not live.cut) then
        -- The list is empty or not loaded yet, so the walk stays owed for the next ask.
        if restart or openLine(self) ~= live.line then live.owed = true end
        return live.rows
    end
    local opened = live.opened == true
    live.opened = false
    -- The Craft window serves Enchanting and also a hunter's Beast Training, which is no recipe
    -- book. If it says it is not enchanting, drop the line an earlier build filed from it.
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
    -- Without a line name the walk is kept for the session and never indexed.
    local line = name or family
    -- Retry a walk dropped because its list moved, three times at most: a switch in place fires no
    -- event, so this ask may be the only one.
    local again = not restart and live.done and live.moved and live.again < 3
        and live.line == line and live.child == child
    if restart or again or live.owed or live.line ~= line or live.child ~= child then
        -- Another player's book is still answered after it closes, too.
        if name == nil and family == "modern" and foreignHead[listHead(rowsPerRead()) or ""] then
            return live.rows
        end
        -- Switched in place: what the list starts with now is the previous profession's until it
        -- changes.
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

function BBB:CraftLiveRows() return live.rows end

-- A recipe learned at a trainer starts no walk, so it is moved to the known ones here. On WoW
-- Forever the shipped book says which profession it belongs to, and it is added only where that
-- profession was read before: an entry in the index means its recipes were read.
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

--- Retail: the recipes seen this session as not learned, `{ [line] = rows }`. Read only.
function BBB:CraftLiveUnlearned() return seenUnlearned end

function BBB:CraftLiveLine() return live.named and live.line or live.shut end

--- When the recipe's cooldown ends in server time, false where the last read found none, nil where
--- it was not seen this session. `held` skips the fresh read, for a page that asks about every
--- recipe it lists.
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

--- `modern`, `legacy` or `craft`, as read this session. `craft` is the separate enchanting window
--- of Vanilla and TBC, which the craft press cannot use.
function BBB:CraftLineFamily(line)
    if type(line) ~= "string" then return nil end
    if line == live.line and live.family ~= nil then return live.family end
    return families[line]
end

local FOREIGN_READS = {
    { space = "C_TradeSkillUI", name = "IsTradeSkillLinked" },
    { space = "C_TradeSkillUI", name = "IsTradeSkillGuild" },
    { space = "C_TradeSkillUI", name = "IsTradeSkillGuildMember" },
    { space = "C_TradeSkillUI", name = "IsNPCCrafting" },
    { name = "IsTradeSkillLinked" },
    { name = "IsTradeSkillGuild" },
}

--- The name of the client call that says the open window is another player's, a guild's or an
--- order's book, or nil where none does.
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
            local answer = BBB.PlainValue(BBB.ClientCall(fn))
            if answer == true or answer == 1 then
                return read.space ~= nil and (read.space .. "." .. read.name) or read.name
            end
        end
    end
    return nil
end

function BBB:CraftForeignWindow()
    return self:CraftForeignRead() ~= nil
end

-- The last refused capture, shown by `/bbb probe` and by the menu's empty state. Without it, a
-- client call that answers wrongly would leave the menu empty with no reason given.
local refusal = nil

--- `read` is a name from `CraftForeignRead`; `via` says who asked.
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

function BBB:CraftCaptureRefusal()
    if refusal == nil then return nil end
    return { read = refusal.read, via = refusal.via, line = refusal.line,
        family = refusal.family, rows = refusal.rows }
end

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

--- Called on every profession-window event, with or without the upload consent. An open or a learn
--- starts a fresh walk; a list update does only where it is needed.
function BBB:CraftKnownCapture(event, recipeId)
    if event == "TRADE_SKILL_CLOSE" or event == "CRAFT_CLOSE" then return false end
    local learnt = event == "NEW_RECIPE_LEARNED"
    if learnt then noteLearned(recipeId) end
    -- The modern list is still answered with no window open, so a learn at a trainer would walk it
    -- and file it under no line.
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
    -- The client may show a recipe as learned only at the list update after the learn event.
    if not learnt and live.learnt then restart = true end
    live.learnt = learnt
    if event == "TRADE_SKILL_SHOW" or event == "CRAFT_SHOW" then live.opened = true end
    self:CraftEnsureLive(restart)
    return true
end

-- ── Figures ─────────────────────────────────────────────────────────────────
--
-- Each item is priced once per paint, through one memo. If a price source closes between two reads
-- the paint shows no figure at all, because a sum over two sources is wrong.

local figuresStand

--- A fresh memo for one paint.
--- - `basis`: "market" prices by market value first; `basisFor[itemId]` overrides it for one item,
---   "once" for goods bought once, which cost what the cheapest listing asks (`onceFigure`).
--- - `ownScan`: on WoW Forever, the player's own scan wins where it is newer than the market value.
--- - `make = false` on the memo buys every material and makes none.
function BBB:CraftQuoteMemo(basis, basisFor, ownScan)
    return { figures = {}, reads = 0, open = nil, closed = false, broken = false,
        basis = basis == "market" and "market" or nil,
        basisFor = type(basisFor) == "table" and basisFor or nil,
        ownScan = ownScan == true or nil, stands = figuresStand }
end

-- The player's own scan's price where it is newer than the delivered market value, else nil. A
-- guildmate's never counts. A min buyout far under the usual level gives way to that level.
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

--- One item's cost by the player's own sources alone, for a max price: `copper, basis`, then the
--- figure a purchase checks that max price against (AHBuy.lua: the market value, else the min
--- buyout). Nil for a merchant's, a made or a typed price.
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

-- Whether nobody lists the item of a quote: a delivery says so, and no newer scan found one up. What says
-- nothing of it is no such word.
local function unlisted(quote)
    return type(quote) == "table" and quote.notListed == true and quote.buyout == nil
end

-- What goods bought once cost now, whatever they are worth: the cheapest listing, or nothing where nobody
-- lists one (`memo.unlisted`). Else the value rule's figure, `copper, basis`.
local function onceFigure(memo, itemId, quote, copper, basis)
    if quote.buyout then return quote.buyout, "buyout" end
    if unlisted(quote) then
        memo.unlisted = memo.unlisted or {}
        memo.unlisted[itemId] = true
        return nil
    end
    return copper, basis
end

local function marketFigure(self, memo, itemId, variant)
    local held = memo.figures[variant or itemId]
    if held ~= nil then return held or nil end
    if not callable(self.ItemUnitValue) then
        memo.closed = true
        memo.figures[variant or itemId] = false
        return nil
    end
    local lead = memo.basisFor and memo.basisFor[itemId] or memo.basis
    local ok, copper, basis, quote = pcall(self.ItemUnitValue, self, itemId, nil, variant, lead)
    -- WoW Forever only: other clients' scans carry no usual level by which to reject one bait
    -- listing.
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
    if lead == "once" and type(quote) == "table" then
        copper, basis = onceFigure(memo, itemId, quote, copper, basis)
    end
    memo.reads = memo.reads + 1
    if quote == nil then
        if memo.open ~= nil then memo.broken = true end
        memo.closed = true
        memo.figures[variant or itemId] = false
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
    memo.figures[variant or itemId] = figure
    return figure or nil
end

-- What a merchant asks for `itemId`, or nil: goods he sells without limit (MerchantGoods.lua, Retail
-- and WoW Forever; the figure's `unlimited`, and `shared` where another character was asked it),
-- else what one last charged this character (VendorHistory.lua), but for goods merchants hold only a
-- few of (WoW Forever), where a price kept from before the stock was read may be of a shelf with two;
-- else, for a recipe item, what one asked another of the player's characters (WhoSells.lua).
-- Feature-detected: a build without them costs every reagent at its market figure.
local VENDOR_READS = { "MerchantPriceFor", "VendorPriceFor", "RecipeSellerAsks" }

-- The merchant price that the reader `name` answers, when it was read, and whether another
-- character saw it. Raises where the reader does, so it must run under a `pcall`.
local function vendorCopper(self, name, itemId)
    local copper, at, endless, other = self[name](self, itemId)
    if type(copper) == "table" then copper, at = copper.copper, copper.at end
    if name == "VendorPriceFor" and endless ~= true and type(BBB.MerchantGoodsFew) == "table"
        and BBB.MerchantGoodsFew[itemId] == true then
        return nil
    end
    if type(copper) ~= "number" or copper ~= copper or copper <= 0 or copper >= MAX_STORED_INT then
        return nil
    end
    return math.floor(copper), at, other
end

local function vendorFigure(self, memo, itemId)
    memo.vendor = memo.vendor or {}
    local held = memo.vendor[itemId]
    if held ~= nil then return held or nil end
    local figure = false
    for _, name in ipairs(VENDOR_READS) do
        if not figure and callable(self[name]) then
            local ok, copper, at, other = pcall(vendorCopper, self, name, itemId)
            if ok and copper ~= nil then
                figure = { copper = copper, basis = "vendor", at = type(at) == "number" and at or nil,
                    unlimited = name == "MerchantPriceFor" or nil, shared = other == true or nil }
            end
        end
    end
    memo.vendor[itemId] = figure
    return figure or nil
end

local makeQuote

--- One item's unit price as `{ copper, basis, quote?, at? }`, or nil. `vendor` allows a merchant's
--- price where it is cheaper; ask for it only for what a player buys, never for a product's value.
--- `make`, with `vendor`, allows a made one.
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

local craftQuote = BBB.CraftQuote

--- What one of `itemId` can be bought for: `CraftQuote`'s figure with `vendor`, but where nobody lists one a
--- merchant's price alone, and nil where none sells it, since what goods are worth buys none. The second answer
--- is that first figure, what one is worth.
function BBB:CraftQuoteOnSale(itemId, memo)
    memo = type(memo) == "table" and memo or self:CraftQuoteMemo()
    local worth = self:CraftQuote(itemId, memo, true)
    if worth == nil or not unlisted(worth.quote) then return worth, worth end
    return vendorFigure(self, memo, positiveInt(itemId)), worth
end

-- `memo.stands`: whether `CraftQuote` with `vendor` would still answer the same for every item of
-- `coppers` (item id to copper, false for no figure). It repeats `CraftQuote`'s rules in one walk,
-- so change both together. It sets the memo's `open`, `closed` and `reads` as those calls would,
-- but keeps no figure. Nil where it cannot tell: the caller then has to ask item by item.
figuresStand = function(self, memo, coppers)
    if unitWalk == nil or memo.ownScan or memo.reads ~= 0 or memo.vendor ~= nil
        or self.CraftQuote ~= craftQuote then
        return nil
    end
    local unit, delivered, scan, peer = unitWalk(self)
    if unit == nil then return nil end
    local basis, basisFor = memo.basis, memo.basisFor
    local reads, stand = 0, true
    for itemId, was in pairs(coppers) do
        if type(itemId) ~= "number" or itemId < 1 or itemId > MAX_STORED_INT or itemId % 1 ~= 0 then
            return nil
        end
        reads = reads + 1
        local lead = basisFor and basisFor[itemId] or basis
        if lead ~= nil and lead ~= "market" and lead ~= "buyout" then return nil end
        local copper, paid = unit(itemId, lead), nil
        for i = 1, #VENDOR_READS do
            local name = VENDOR_READS[i]
            if paid == nil and callable(self[name]) then paid = vendorCopper(self, name, itemId) end
        end
        if paid ~= nil and (copper == nil or paid < copper) then copper = paid end
        if (copper or false) ~= was then
            stand = false
            break
        end
    end
    memo.reads = reads
    if reads > 0 and (delivered or scan or peer) then
        memo.open = { delivered = delivered, scan = scan, peer = peer }
    elseif reads > 0 then
        memo.closed = true
    end
    return stand
end

--- Why a paint shows no figure:
--- - `off`: prices are switched off
--- - `identity`: the character's realm, region or faction is not known yet
--- - `no_pool`: the realm has no market prices
--- - `no_scan`: this client has no scanner
--- - `delivered`: the desktop app brings them; `scan`: a scan would
--- - `shut`: neither can, for a Classic player signed out of the desktop app
function BBB:CraftNoFiguresCause()
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return "off" end
    if BBB.FIRST_OPEN == true and callable(self.GetKnownRealmName) then
        local ok, realm = pcall(self.GetKnownRealmName, self)
        if ok and realm == nil then
            -- Where only the player's own scan prices, its key works without a realm name.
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
    if not callable(self.InitScanner) then return "no_scan" end
    -- Here the app needs no scan, so the player is not told to run one.
    if pool == true and callable(self.PricesDeliveredWithoutScan) then
        local okDelivered, delivered = pcall(self.PricesDeliveredWithoutScan, self)
        if okDelivered and delivered == true then return "delivered" end
    end
    if callable(self.ScanSweepAllowed) then
        local okSweep, sweeps = pcall(self.ScanSweepAllowed, self)
        if okSweep and sweeps == false then return "shut" end
    end
    return "scan"
end

-- Whether any figure was shown this session, so that a later empty paint says the prices ended, not
-- that none came yet.
local figuresShown = false

function BBB:CraftNoteFiguresShown()
    figuresShown = true
end

--- `CraftNoFiguresCause` for a surface saying why it shows none: `lapsed` (where a
--- delivery brings it back), `lapsed_scan` (where only a scan would) or `lapsed_shut` (where
--- neither can) once a figure was shown this session; the cause itself otherwise.
function BBB:CraftNoFiguresLapsedCause()
    local cause = self:CraftNoFiguresCause()
    if figuresShown and (cause == "no_scan" or cause == "delivered") then return "lapsed" end
    if figuresShown and cause == "scan" then return "lapsed_scan" end
    if figuresShown and cause == "shut" then return "lapsed_shut" end
    return cause
end

function BBB:IdentityNoFiguresText()
    if callable(self.GetKnownRealmName) then
        local ok, realm = pcall(self.GetKnownRealmName, self)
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

--- Nil where only a scan would bring prices; the surface has its own words for that.
function BBB:NoFiguresReasonText(cause)
    if cause == nil then cause = self:CraftNoFiguresCause() end
    if cause == "off" then
        return label("CRAFT_OVERLAY_NO_PRICES_OFF", "Prices are switched off in the addon.")
    elseif cause == "identity" then
        return self:IdentityNoFiguresText()
    elseif cause == "no_pool" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_POOL", "This realm has no market prices.")
    elseif cause == "no_scan" or cause == "delivered" or cause == "shut" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_SCAN", "No market prices yet.")
    end
    return nil
end

function BBB:CraftQuotesUsable(memo)
    if type(memo) ~= "table" then return false end
    return memo.open ~= nil and not memo.broken
end

-- Where this character keeps what it need not buy, past its bags.
local HELD_IN = {
    bank = function() return label("CRAFT_LEARN_BANKED", "In your bank") end,
    mail = function() return label("CRAFT_LEARN_MAILED", "In your mail") end,
}

--- "In your bags", or for `place` "bank" or "mail" "In your bank" or "In your mail".
function BBB.CraftHeldText(place)
    local say = HELD_IN[place]
    if say ~= nil then return say() end
    return label("CRAFT_LEARN_HELD", "In your bags")
end

--- The words for a figure's source and age, or nil. `still` is for a surface that never refreshes
--- its text, so it counts minutes rather than freezing at "16 m 0 s". `bare` (or `still` = "bare")
--- drops the verb: "16 m ago".
function BBB:CraftFigureText(figure, still, bare)
    if still == "bare" then still, bare = true, true end
    if type(figure) ~= "table" then return nil end
    if figure.basis == "held" then return BBB.CraftHeldText(figure.place) end
    if figure.basis == "typed" then return label("CRAFT_FIGURE_TYPED", "typed") end
    if figure.basis == "made" then
        -- `from` is the oldest price behind a made figure.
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

--- Whether the age counts seconds and has to be redrawn while shown (WoW Forever).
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
--- is unconfirmed, so it takes the goblin rate there, and so does a house the addon cannot
--- name (IsUnidentifiedAuctionHouse): an unknown cut never overstates what a sale brings. A page
--- asks this of every item it values, so the second question only with a house open. `goblin` says
--- which house where the caller knows it.
function BBB:CraftCutBps(goblin)
    local known, open = goblin ~= nil, self.IsAuctionHouseOpen
    if not known and callable(self.IsNeutralAuctionHouse) then
        local ok, answer = pcall(self.IsNeutralAuctionHouse, self)
        goblin = ok and answer == true
    end
    if not known and not goblin and open and open(self) and callable(self.IsUnidentifiedAuctionHouse) then
        local ok, answer = pcall(self.IsUnidentifiedAuctionHouse, self)
        goblin = ok and answer == true
    end
    if goblin then return cap("CRAFT_AH_CUT_NEUTRAL_BPS", 1500) end
    return cap("CRAFT_AH_CUT_BPS", 500)
end

-- How many of tier `id` fill the slot once: tiers can take different counts.
local function tierCount(reagent, id, qty)
    local counts = type(reagent.tierQty) == "table" and reagent.tierQty or nil
    return counts and positiveInt(counts[id]) or qty
end

-- The cheapest way to fill the slot over its quality tiers, each at its own count. Answers the
-- figure, the item priced and its count.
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
--
-- `craftTyped[recipe key] = { [material id] = copper, p = the product's, t = last write }`. Only the
-- profit of the Recipes pane may read them (`recipe.typed`), wherever it is repeated: never the queue, a
-- shopping list or a max price. They are the player's word: a full store refuses the next price and
-- never drops one of a recipe still known.

local TYPED_COPPER_MAX = 99999999999

local function typedCopper(value)
    if type(value) ~= "number" or value ~= value or value < 1 or value > TYPED_COPPER_MAX
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function typedField(which)
    if which == "product" then return "p" end
    return positiveInt(which, MAX_KEY_ID)
end

-- Nil where there is none yet; nil and true where it cannot be read.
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

-- `withLive` adds the open window's recipes.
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

-- At the cap, makes room by dropping prices of recipes no longer known, oldest first. An entry this
-- build cannot read is kept.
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

--- In copper. `which` is "product" or a material's item id.
function BBB:CraftTyped(key, which)
    local field = typedField(which)
    local entry = field ~= nil and typedEntry(key) or nil
    return entry and typedCopper(entry[field]) or nil
end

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

--- A nil `copper` clears that price. Answers true, or `nil, code, sentence`.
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

function BBB:CraftClearTyped(key)
    if not validKey(key) then return false end
    local store = typedStore(false)
    if store == nil or store[key] == nil then return false end
    store[key] = nil
    dropEmptyTyped(store)
    return true
end

-- ── Where the product sells ─────────────────────────────────────────────────
--
-- With `recipe.outlet` (Retail and WoW Forever), a product counts at the larger of its auction
-- value after the cut and what a vendor pays; a tie goes to the auction. What can never be listed
-- counts at the vendor's price alone. On WoW Forever, for a character who can disenchant it, it
-- counts at what its materials bring on average after the cut, where that is more than both.

-- What a vendor pays for one (nil until the client has read the item), and whether it can never be
-- listed.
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

-- What an item breaks into by the shipped list (BBB:DisenchantBracket's row, or false), once its data is
-- loaded: every one a recipe makes is the bare item.
local breaksInto = {}

--- Whether the game breaks down the item `itemId` as a recipe makes it, its own tooltip asked: true, false,
--- or nil while that is not known, with a second answer, true, while the client still loads the item.
function BBB:CraftBreaksDown(itemId)
    if not callable(self.DisenchantBracket) then return false end
    local ok, row, loading, unread = pcall(self.DisenchantBracket, self, itemId, "item:" .. itemId)
    if not ok or row == nil or loading or unread then return nil, ok and loading == true end
    if row then breaksInto[itemId] = row end
    return row ~= false
end

--- Whether this character can break that item down, as CraftBreaksDown answers it: he knows Disenchant and the
--- game does not refuse it. Only then does a craft count, or a leveling route give back, what BBB:CraftDust says.
function BBB:CraftCanBreak(itemId)
    if not callable(self.CanDisenchant) or self:CanDisenchant() ~= true then return false end
    return self:CraftBreaksDown(itemId)
end

-- What disenchanting one `itemId` brings on average before the cut, a figure under the memo's basis dated
-- by the oldest price of its materials; nil for one the shipped list says does not break down or whose data
-- is not loaded, and where nothing prices one of them. Then those prices as read, by material, false for none.
local function dustFigure(self, memo, itemId)
    if not callable(self.DisenchantBracket) or not callable(self.DisenchantAverage) then return nil end
    if breaksInto[itemId] == nil then
        local ok, row, loading, unread = pcall(self.DisenchantBracket, self, itemId, "item:" .. itemId, true)
        if ok and row ~= nil and not loading and not unread then breaksInto[itemId] = row end
    end
    local row = breaksInto[itemId]
    if not row then return nil end
    if memo.dust == nil then memo.dust = {} end
    local held = memo.dust[row]
    if held == nil then
        held = { units = {} }
        local copper, _, _, quote, basis = self:DisenchantAverage(row, function(material)
            local unit = self:CraftQuote(material, memo, false)
            held.units[material] = unit ~= nil and unit.copper or false
            if unit == nil then return false end
            return unit.copper, unit.basis, unit.quote
        end)
        if copper ~= nil and copper > 0 then held.figure = { copper = copper, basis = basis, quote = quote } end
        memo.dust[row] = held
    end
    return held.figure, held.units
end

--- What `qty` of the item `itemId`, as a recipe makes it, bring broken down: `net, figure, units`. `net` is
--- what their materials bring on average after the auction house's cut `cutBps`, `figure` what one piece's
--- do before it, dated by the oldest of their prices: both nil where it breaks into nothing or one of them has
--- no price. `units` is dustFigure's. One answer for the Crafting pages and the leveling routes (Leveling.lua).
function BBB:CraftDust(itemId, memo, qty, cutBps)
    local figure, units = dustFigure(self, memo, itemId)
    if figure == nil then return nil, nil, units end
    local gross = figure.copper * qty
    return gross - math.floor(gross * cutBps / 10000), figure, units
end

-- The sale outlets of `out` (CraftRowMath's) for `qty` of `itemId`: `vendor` (what a vendor
-- pays for them), `dust` (what their materials bring after the cut) with `dustFigure`, `breaks` where that
-- is more than a vendor pays and this character can break them down, `sale`
-- ("auction", "vendor" or "disenchant", the one `profit` counts) and each outlet's
-- profit, `auctionProfit` after the cut, `vendorProfit`, `dustProfit` and `faceProfit` (sold face to
-- face, no cut).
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
    out.dust, out.dustFigure = self:CraftDust(itemId, memo, qty, out.cutBps)
    if out.dust == nil then return end
    out.dustProfit = cost ~= nil and out.dust - cost or nil
    out.breaks = (out.dust > (vendor or 0) and self:CraftCanBreak(itemId) == true) or nil
    if out.breaks and out.dust > (net or 0) then out.sale, out.profit = "disenchant", out.dustProfit end
end

--- The word for where `sums` (CraftRowMath's) counts the product, past the auction house: "to a vendor" or
--- "disenchanted"; nil at auction and where nothing says.
function BBB.CraftSaleWord(sums)
    if sums.sale == "vendor" then return label("CRAFT_FIGURE_TO_VENDOR", "to a vendor") end
    if sums.sale == "disenchant" then return label("CRAFT_FIGURE_DISENCHANTED", "disenchanted") end
    return nil
end

--- The price behind what `sums` counts the product at: its own, its materials' where it is disenchanted, or
--- nil where a vendor pays it, which no price dates.
function BBB.CraftSaleFigure(sums)
    if sums.sale == "vendor" then return nil end
    if sums.sale == "disenchant" then return sums.dustFigure end
    return sums.valueFigure
end

-- ── Make or buy ─────────────────────────────────────────────────────────────
--
-- A material this character can make counts as made where that saves more than the casting is
-- worth, over whole crafts and with any missing station or tool bought once. Never through a recipe
-- with a cooldown, and never round a cycle. `CraftQuote` makes nothing unless asked, because the
-- leveling route plans its own side crafts.

local MAKE_DEPTH = 2
-- How many makings below a queued craft what the account holds is followed, for the parts the queue makes
-- first (CraftPlan.lua) and for what is kept from being sold for it: one more than a cost takes, since one
-- queued craft can take what another makes.
BBB.CRAFT_STOCK_DEPTH = 3
local MAKE_CHOICES_MAX = 500
-- What a second of casting is worth, in copper; Leveling.lua's routes use it too.
BBB.CRAFT_SECOND_COPPER = 60

-- `<recipe key>|<item id>` to "make" or "buy", the player's choices on the Recipes pane. Never
-- saved.
local makeChoice, makeChoices = {}, 0

-- Item id to the known recipes that make it. `read` is what it was built from (`makersStand`).
local makers = { read = nil, byItem = {} }

-- Nil unless the recipe makes an item, in a known count, from a list read whole.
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

-- The lines of professions the character dropped: marked `held` once and no longer named by the
-- client. Nil where there are none or the client cannot say.
function droppedLines(store)
    local marked = false
    for line, entry in pairs(store or {}) do
        if validLine(line) and type(entry) == "table" and entry.held then
            marked = true
            break
        end
    end
    if not marked then return nil end
    local held = heldProfessions()
    if held == nil then return nil end
    local out = nil
    for line, entry in pairs(store) do
        if validLine(line) and type(entry) == "table" and entry.held and not held[line] then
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

-- Compared in place, so an unchanged index costs a paint no new tables.
local function makersStand(store, dropped)
    local read = makers.read
    if read == nil or read.epoch ~= live.epoch or read.done ~= live.done
        or read.rows ~= (type(live.rows) == "table" and #live.rows or 0)
        or not sameLines(read.dropped, dropped)
        or read.generation ~= BBB:CraftSchematicsChangedAt() then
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

-- The open window's rows first, then the stored schematics, then the shipped book.
local function makerIndex(self)
    local store = storedKnown()
    local dropped = droppedLines(store)
    if makersStand(store, dropped) then return makers.byItem end
    local read = { epoch = live.epoch, done = live.done, dropped = dropped,
        rows = type(live.rows) == "table" and #live.rows or 0, lines = {}, count = 0,
        generation = BBB:CraftSchematicsChangedAt() }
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
        -- A tiered recipe cannot promise a subcraft of the schematic's base item.
        if source and callable(self.CraftQualityProject)
            and (source.qualityRecipe or self:CraftQualityIsRanked(key, source)) then
            taken[key] = true
            return
        end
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
            if not taken[known.key] then
                local ok, decoded = pcall(self.CraftSchematicFor, self, known.key)
                if ok then add(known.key, decoded) end
                if not taken[known.key] then add(known.key, self:CraftBookRow(known.key)) end
            end
        end
    end
    makers.read, makers.byItem = read, byItem
    return byItem
end

--- The known recipes that make `itemId`, cooldowns included, or nil. Read only.
function BBB:CraftMakersOf(itemId)
    local list = makerIndex(self)[tonumber(itemId) or false]
    return list ~= nil and list[1] ~= nil and list or nil
end

--- What one `itemId` costs this character to make at today's prices, by the cheapest recipe it knows, a
--- transmute included, priced as the Recipes tab prices it, and when the oldest price behind that was
--- read; nil where none makes it or a material has no price.
function BBB:CraftCostEach(itemId)
    local least, stamp = nil, nil
    for _, known in ipairs(self:CraftMakersOf(itemId) or {}) do
        local memo = self:CraftQuoteMemo(callable(self.CraftOverlayBasis) and self:CraftOverlayBasis()
            or nil, nil, true)
        local sums = self:CraftRowMath({ reagents = known.reagents, outputItemId = tonumber(itemId),
            outputQty = known.makes, key = known.key }, memo)
        if type(sums.cost) == "number" and self:CraftQuotesUsable(memo) then
            local each = math.floor(sums.cost / math.max(1, tonumber(known.makes) or 1) + 0.5)
            if each > 0 and (least == nil or each < least) then
                least = each
                stamp = callable(self.CraftOldestText)
                    and select(3, self:CraftOldestText({ parts = sums.parts }, "bare")) or nil
            end
        end
    end
    return least, stamp
end

-- A secret's type can be read; its value cannot.
local function secretAnswer(value)
    return type(value) ~= "nil" and BBB.PlainValue(value) == nil
end

-- Fails closed: false only where the client answers a zero and nothing says otherwise. A secret, a
-- raise or no answer counts as a cooldown.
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

--- WoW Forever's shipped recipe for a spell key, or nil. Read only.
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

--- The shipped recipe in the shape of a window's row, for one no window has read yet, such as one
--- just learned at a trainer.
function BBB:CraftBookRow(key)
    local spell = type(key) == "string" and tonumber(key:match("^s:(%d+)$")) or nil
    if spell == nil or not callable(self.LevelingBookRow) then return nil end
    local ok, row = pcall(self.LevelingBookRow, self, spell)
    return ok and type(row) == "table" and row or nil
end

-- The shipped book's word is final and kept. The client's is asked once a paint, because a cooldown
-- can start or end between paints.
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

-- Whether the maker needs something being made on the way to it: a cycle.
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

-- In copper; nothing where the cast time is not known.
local function castWorth(made, count)
    return (tonumber(made.seconds) or 0) * count * BBB.CRAFT_SECOND_COPPER
end

-- A tie is bought.
local function madeWins(made, madeQty, bought, boughtQty)
    if bought == nil then return true end
    return bought.copper * boughtQty - made.copper * madeQty > castWorth(made, madeQty)
end

-- What making `units` costs in whole crafts, with any station or tool the account lacks bought once
-- (`got`: those bought already), and what the casting is worth. A station with no price makes the
-- cost infinite.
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

--- Whether making `units` beats buying them for `copper` in all (nil where nothing sells them). The
--- second answer leaves the casting's worth out.
function BBB:CraftMadePays(made, units, copper, memo, got)
    if copper == nil then return true, true end
    local cost, worth = makingCost(self, memo, made, units, got)
    return copper - cost > worth, cost < copper
end

-- What making one costs by the best known recipe, casting counted, or nil. `depth` is how many more
-- levels may be made, `path` the items being made above this one. The unit price rounds up.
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
                -- What the material would cost bought.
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

-- The best made figure over the slot's quality tiers, each at its own count.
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

makeQuote = function(self, memo, id)
    local bought = self:CraftQuote(id, memo, true)
    if BBB.FIRST_OPEN ~= true or memo.make == false then return bought end
    if memo.makers == nil then memo.makers = makerIndex(self) end
    if type(memo.makers) ~= "table" or memo.makers[id] == nil then return bought end
    local made = madeFigure(self, memo, id, MAKE_DEPTH, {})
    if made ~= nil and madeWins(made, 1, bought, 1) then return made end
    return bought
end

-- Decides one material as made or bought and keeps both figures on `part`. The player's own choice
-- wins, then `recipe.ways`, then the cheaper way. `cheaper` is by money alone; `flip` says that
-- both ways exist.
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

--- The known recipes that make `itemId` and have no cooldown. Read only. Asks for no price.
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

--- The player's "make" or "buy" for this material, or nil.
function BBB:CraftMakeChoice(key, itemId)
    local id = positiveInt(itemId, MAX_KEY_ID)
    if not validKey(key) or id == nil then return nil end
    return makeChoice[key .. "|" .. id]
end

--- Kept for the session only; a nil `way` clears it. Answers whether it was taken.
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

-- Visits every made part. `visit` answers how many crafts its maker runs, or nil to go no deeper.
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

--- Every made item in `sums` with all its maker's materials and their tiers, as a set: what to
--- count in stock before `CraftMakeRows`.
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

--- What to shop for: the recipe's own row, and one for each made material the account does not hold
--- enough of, with its `maker`. Stock, and what a craft makes past its branch's need, is drawn on once
--- however many branches take it. Also answers
--- the made items, whose own lines those crafts cover.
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
        held[id] = held[id] + runs * part.figure.makes - short
        rows[#rows + 1] = { recipe = part.figure.recipe, crafts = runs, maker = part.figure.maker }
        return runs
    end)
    return rows, covered
end

-- A shared item id cannot price a specific crafted level or secondary stats.
local function craftedGearFigure(plan, memo)
    if not plan.link or not callable(BBB.RetailVariantKey) or not callable(BBB.GetRetailVariantPrice) then
        return nil
    end
    local ok, key = pcall(BBB.RetailVariantKey, plan.link)
    if not ok or type(key) ~= "string" then return nil end
    local item, level, rank = key:match("^g:(%d+):(%d+):(%d+):%d+:%d+$")
    if tonumber(item) ~= plan.output or tonumber(rank) ~= plan.quality or tonumber(level) < 1 then return nil end
    return marketFigure(BBB, memo, plan.output, key)
end

--- One craft's money in copper. A material with no price leaves `cost` nil and stands in `missing`;
--- it never counts as zero.
--- - `crafts`: how many are made at once, which decides make or buy
--- - `ways`: `{ [itemId] = "made" or "bought" }`
--- - `outlet`: count the product where it brings most; `typed`: use the player's typed prices
function BBB:CraftRowMath(recipe, memo)
    local out = { parts = {}, cutBps = self:CraftCutBps() }
    if type(recipe) ~= "table" then return out end
    memo = type(memo) == "table" and memo or self:CraftQuoteMemo()
    local first = BBB.FIRST_OPEN == true
    local make = first and memo.make ~= false
    if make and memo.makers == nil then memo.makers = makerIndex(self) end
    local key = validKey(recipe.key) and recipe.key or nil
    local typed = first and recipe.typed == true and key ~= nil and typedEntry(key) or nil
    -- Never make the recipe's own product on the way to it.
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
        local figure
        if recipe.allocation and recipe.allocation.gear then
            figure = craftedGearFigure(recipe.allocation, memo)
        else
            figure = self:CraftQuote(outputId, memo, false)
        end
        local own = typed and not recipe.allocation and typedCopper(typed.p) or nil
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
    local plan = recipe.allocation
    if plan and plan.spend > 0 and out.profit then
        out.perPoint = math.floor(out.profit / plan.spend)
    end
    return out
end

--- One read recipe's math and the input it was computed from, or nil where it is not learned or
--- makes nothing. Only a recipe that makes an item gets a value.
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
    -- The reader did not get the whole list. The empty slot leaves the cost, and so the profit,
    -- unset.
    if record.readable == false then reagents[#reagents + 1] = {} end
    -- Where the client gave no made count the product is not valued: counting one would be wrong
    -- for a recipe that makes several.
    local input = {
        reagents = reagents,
        outputItemId = record.produces == "item" and record.qtyUnknown ~= true
            and record.outputItemId or nil,
        outputQty = record.outputQty,
        key = record.key, allocation = record.allocation,
        outlet = true,
    }
    local result = self:CraftRowMath(input, memo)
    result.produces = record.produces
    result.readable = record.readable ~= false
    result.qtyUnknown = record.qtyUnknown == true
    return result, input
end

-- ── The queue's bill of materials ───────────────────────────────────────────

-- `locked` is stock in stacks the player locked: it counts as held but cannot be crafted from.
local HELD_PLACES = { "bags", "locked", "bank", "alts" }

-- One line against the stock the lines before it left: what each place holds for it, then what it
-- takes, so a stack two lines name is counted once. A line takes its own item first in every place,
-- then its other tiers, which may be another line's own item. A line counted in crafts takes whole
-- crafts of one tier, from as many places as they lie in, and holds them in the priced tier's units
-- (`per`), a craft in the place that completes it. `fetched` takes the units it draws from the other
-- characters, by item.
local function drawLine(line, per, heldOf, fetched)
    local held = { bags = 0, locked = 0, bank = 0, alts = 0 }
    local left = per ~= nil and line.crafts or line.need
    for _, id in ipairs(line.tiers) do
        local stock = heldOf(id)
        local count = per ~= nil and (positiveInt(line.tierQty[id]) or line.qty) or 1
        local units, crafts = 0, 0
        for _, place in ipairs(HELD_PLACES) do
            units = units + stock[place]
            local fills = math.floor(units / count)
            held[place], crafts = held[place] + (fills - crafts) * (per or 1), fills
        end
        local fills = math.min(left, crafts)
        left, units = left - fills, fills * count
        for _, place in ipairs(HELD_PLACES) do
            local take = math.min(stock[place], units)
            stock[place], units = stock[place] - take, units - take
            if place == "alts" and take > 0 then fetched[id] = (fetched[id] or 0) + take end
        end
    end
    return held
end

-- One line per material in the order first needed, less what the rows make themselves (`making`).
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
                    -- A slot whose tiers take different counts is counted in crafts, on a line of
                    -- its own.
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

--- What the queue needs against what the player holds. In `opts`: `rows` ({ recipe, crafts }),
--- `carried`, `stored` ([itemId] = { bank, alts }), `made` (units the queue makes itself), `priced`
--- ([itemId] = a made part to price by; anything else is bought, as is what two rows count two ways).
--- `short` is what the account holds nowhere; `left` is the stock no line took, and `fetched` what
--- the lines take from the other characters. Lines with one fixed count draw stock first, because
--- their slot has no other tier to fall back on.
function BBB:CraftNeeds(opts)
    opts = type(opts) == "table" and opts or {}
    local memo = type(opts.memo) == "table" and opts.memo or self:CraftQuoteMemo()
    local carried = type(opts.carried) == "table" and opts.carried or { byId = {} }
    local stored = type(opts.stored) == "table" and opts.stored or {}
    local order = needLines(opts.rows, opts.made)
    local pool = {}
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
    local entries, fetched = {}, {}
    local priced = type(opts.priced) == "table" and opts.priced or {}
    local function count(index, line)
        local figure, pricedId, pricedQty = slotFigure(self, memo, { itemId = line.itemId,
            alternatives = { unpack(line.tiers, 2) }, tierQty = line.tierQty }, line.qty)
        local own = priced[line.itemId]
        if type(own) == "table" and line.tierQty ~= nil then
            figure, pricedId, pricedQty = nil, nil, nil
        elseif type(own) == "table" then
            figure, pricedId = own.figure, own.pricedId or line.itemId
        end
        -- `need` is in units of the priced tier.
        local per = line.tierQty and (pricedQty or line.qty) or nil
        if per ~= nil then line.need = per * line.crafts end
        local held = drawLine(line, per, heldOf, fetched)
        local short = line.need - held.bags - held.locked - held.bank - held.alts
        if short < 0 then short = 0 end
        -- The tier that was priced, so a shopping list buys the same item the cost counted.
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
    local out = { lines = {}, total = 0, unpriced = 0, short = 0, left = pool, fetched = fetched }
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

-- Nil unless every material is named and counted.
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

-- Only the materials that are named and counted: a slot can take a currency.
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

-- The stored schematic holds no enchant, so the session's window rows and the shipped book follow
-- it. The last resort is a window row with only some of its materials named.
local function queuedRecipe(self, key)
    local stored = callable(self.CraftSchematicFor) and wholeRecipe(self:CraftSchematicFor(key))
    local shown = (self:CraftLiveRow(key))
    return stored or wholeRecipe(shown) or wholeRecipe(self:CraftBookRow(key)) or namedRecipe(shown)
end

local KEEP = { DEPTH = BBB.CRAFT_STOCK_DEPTH }

-- How often the line must be filled, and how many of tier `id` fill it once.
function KEEP.fill(line, id)
    if line.tierQty == nil then return line.need, 1 end
    return line.crafts, positiveInt(line.tierQty[id]) or line.qty
end

-- Units in the bags that no line has drawn yet, less what goes elsewhere (`others`).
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

-- The most any one recipe for the item would take, by material, since only a price says which
-- recipe is used.
function KEEP.making(self, id, units, depth, path, count)
    local most, inside = {}, { [id] = true }
    for item in pairs(path) do inside[item] = true end
    for _, maker in ipairs(self:CraftMakers(id, count)) do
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

-- Counts every tier of a slot in full, since any of them may fill it, and the materials of parts
-- still to be made. All lines draw on the bags before any part is followed, so no unit counts
-- twice.
function KEEP.take(self, lines, depth, path, out, count)
    local short = {}
    for _, line in ipairs(lines) do
        local above, parts = line.above or path, {}
        for _, id in ipairs(line.tiers) do
            local times, per = KEEP.fill(line, id)
            out[id] = (out[id] or 0) + times * per
            if depth > 0 and not line.bought and not above[id] and #self:CraftMakers(id, count) > 0 then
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

--- What the player's own queue still takes from outside, `{ [itemId] = units }`, so that nothing it
--- needs is sold.
--- - `covered`: `{ [key] = crafts }` already counted elsewhere (a held leveling route)
--- - `others(itemId)`: units in the bags that go elsewhere (a quest)
--- Also answers the count taken apart: `direct`, `makes`, `slots` ({ tiers, times, per }), `keys`,
--- `carried`.
function BBB:CraftQueueNeeds(covered, carried, others)
    covered = type(covered) == "table" and covered or {}
    local own = { direct = {}, makes = {}, slots = {}, keys = {}, carried = carried }
    local rows, out, above, made = {}, {}, {}, {}
    for _, row in ipairs(self:CraftQueueLocalRows()) do
        local crafts = row.qty - (tonumber(covered[row.key]) or 0)
        local recipe = crafts > 0 and queuedRecipe(self, row.key) or nil
        if crafts > 0 and row.allocation and callable(self.CraftQualitySaved) then
            local selected = self:CraftQualitySaved(row.key, row.allocation)
            if selected then
                recipe = { reagents = selected.reagents, resultItemId = selected.output, resultQty = selected.makes }
            end
        end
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
            -- A recipe that takes its own product leaves none for the others.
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

--- Three marks to compare with a later call: if none moved, the `CraftQueueNeeds` answer still
--- stands, bags aside.
function BBB:CraftQueueSerial()
    local store = storedQueue()
    return queueMark, self:CraftSchematicsChangedAt(), store and store.rows
end

-- ── Handing the shortfall to a shopping list ────────────────────────────────

--- The name of the shopping list the crafting menu fills for this character, in the client's language
--- (ShoppingLists.lua: another character's list may have the bare name).
function BBB:CraftShopListName()
    local name = label("CRAFT_SHOP_LIST_NAME", "Crafting materials")
    return callable(self.ShoppingPressList) and self:ShoppingPressList(name) or name
end

--- Adds what is short to the menu's own shopping list, less what the list already holds, all or
--- nothing. Answers the list id and the number of lines added, or `nil, code, sentence`.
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
                        if id ~= nil and not line.retailKey then onList[id] = (onList[id] or 0) + left end
                    end
                end
            end
        end
    end
    -- Two lines can be short of the same item; compare the list with their sum.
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
    local ok, id, count, sentence = pcall(self.ShoppingLocalAddItems, self, name, rows, true)
    if not ok then return nil, "store_unreadable" end
    if id == nil then return nil, count, sentence end
    return id, count
end
