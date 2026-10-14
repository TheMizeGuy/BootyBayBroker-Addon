-- CraftQueue.lua — the crafting menu's model: what this character knows, what the
-- player queued in game, and what each recipe costs and earns. No frames and no
-- client writes; Crafting.lua is the view and CraftAdapter.lua performs the craft.
--
-- WHY IT EXISTS (owner 2026-09-25, "the crafting menu in the bbb addon UI does
-- nothing"): the section used to open on the website's task list and nothing else,
-- so a player with task sync off landed on a sentence telling them to go to the
-- desktop app. The menu now works on its own in game — the recipes this character
-- knows, a queue the player builds, the materials it needs and what they cost —
-- and a delivered plan's craft tasks still arrive as an extra source beside it
-- (docs/superpowers/specs/2026-09-25-ingame-local-first-overhaul.md).
--
-- WHY A FILE OF ITS OWN. Crafting.lua is a view of four thousand lines, and the model
-- being here keeps the price reads out of that file's source fence:
-- tests/support/price_fence.lua allows THIS file to read prices at the QUOTE tier —
-- `BBB:ItemUnitValue` (and through it `BBB:ItemPriceQuote`) and nothing under them —
-- and keeps Crafting.lua and CraftAdapter.lua off the list. The view asks this file
-- for a figure and renders what it is handed.
--
-- THE API THIS FILE PUBLISHES:
--   known recipes    BBB:CraftKnownCapture(event)   the profession-window hook
--                    BBB:CraftEnsureLive(restart?)  the paged read of the open window
--                    BBB:CraftLiveRows() / BBB:CraftLiveLine() / BBB:CraftLiveRow(key)
--                    BBB:CraftKnownRecipes(line?)   { { key, line }, ... }
--                    BBB:CraftKnownLineOf(key) / BBB:CraftKnownLines()
--                    BBB:CraftLineFamily(line)      the read family a line was walked in
--                    BBB:CraftForeignWindow()       whether the open window is not ours
--   the queue        BBB:CraftQueueLocalRows()      fresh copies, in order
--                    BBB:CraftQueueAdd(key, qty, line) / BBB:CraftQueueSet(key, qty)
--                    BBB:CraftQueueRemove(key) / BBB:CraftQueueClear()
--                    BBB:CraftQueueRecordCrafted(key, crafts)
--                    BBB:CraftQueueQty(key) / BBB:CraftQueueGeneration()
--   figures          BBB:CraftQuoteMemo()           one paint's memo
--                    BBB:CraftQuote(itemId, memo)   one item's unit figure
--                    BBB:CraftQuotesUsable(memo)    whether this paint may show any
--                    BBB:CraftRowMath(recipe, memo) cost, value, cut, profit
--                    BBB:CraftMathForRecord(record, memo) the same, for one read recipe
--                    BBB:CraftFigureText(fig)       the figure's source and age
--                    BBB:CraftCutBps()              the auction-house cut assumed
--                    BBB:CraftNoFiguresCause()      why a paint shows no figure
--   the shortfall    BBB:CraftNeeds(opts)           the queue's bill of materials
--                    BBB:CraftShopShortfall(lines)  hand what is short to a list
--
-- THE STORES, both in the per-character file (`BootyBayBrokerCharDB`), both billed in
-- Collectors.lua's LOCAL-FIRST block and never read by the helper:
--   craftQueue = { v = 1, rows = { { k = "s:123", q = 5, line = "Alchemy", at = <secs> } } }
--     PLAYER-AUTHORED: at most BBB.CRAFT_QUEUE_MAX_ROWS rows, `q` in
--     1..BBB.CRAFT_QUEUE_MAX_QTY; a write past either is refused with a sentence and
--     nothing here ever evicts a row. A crafted row counts itself down and leaves the
--     queue at zero, which is the player's own instruction finished, not an eviction.
--   craftKnown = { [<line name>] = { at = <secs>, keys = "s:1,*s:2,>Child,s:3",
--     held = true } }
--     RE-CREATABLE: at most BBB.CRAFT_KNOWN_MAX_LINES lines, each key string at most
--     BBB.CRAFT_KNOWN_MAX_CHARS; rebuilt on every profession window open, whatever
--     the professions consent says — never from another player's window, and REPLACED
--     only by a walk of a view that listed the whole line (a narrowed one only adds).
--     The string's tokens: a key; a key the walk read as cast on a target (an
--     enchant), `*s:2`; and `>Child`, which opens the keys of one Retail expansion
--     ("Khaz Algar Blacksmithing" under "Blacksmithing"), so a whole walk of that
--     expansion replaces its own keys and no other's. An older build reads the plain
--     keys and skips the rest. `held` (absent otherwise) marks a line a
--     `GetProfessions` slot has named: such a line the enumeration stops naming goes
--     at the next write, and a line no slot names (Runeforging, Poisons) is never
--     dropped for it. Capture is local (Ledger.lua's precedent: "the capture is local
--     and unconsented; only the drain is consented") and nothing here is ever
--     uploaded — Professions.lua's consented store and drain are untouched.
--
-- PRICES, AND WHAT NEVER HAPPENS TO THEM. A figure is the owner's value rule read
-- through `BBB:ItemUnitValue` (cheapest current min buyout, else the delivered market
-- value), one read per item per paint, for the reagents and products of recipes this
-- character knows — never an arbitrary item. Each figure keeps the quote it came from
-- so the view can name its source and age (`BBB:PriceAgeText`). A reagent a merchant
-- sells may be costed at the price the merchant charged this character, recorded by
-- VendorHistory.lua (`BBB:VendorPriceFor`), when that is cheaper — labelled "vendor".
-- When no market source is open (the kill switch, a lapsed window, no delivery and no
-- sweep) the paint shows NO figure at all, vendor ones included: the surface's money
-- is one layer that is on or off, so it cannot be half a sum. Nothing here saves a
-- price.
--
-- WHAT STAYS BINDING: every craft is player-confirmed through the confirm press
-- (CraftAdapter.lua); WoW Forever casts a whole batch per press, one elsewhere, until
-- the owner's in-game check IC24 records the evidence; no timer starts the next craft.
-- The one timer here paces a READ of the open profession window, one bounded window
-- per frame, exactly as the section's own walk did before it moved here.

local ADDON_NAME, BBB = ...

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

-- A positive integer cap from Constants.lua, or the shipped default when the field is
-- missing or poisoned (a namespace field another addon can overwrite).
local function cap(name, default)
    local value = BBB[name]
    if type(value) ~= "number" or value ~= value or value < 1 or value ~= math.floor(value)
        or value > MAX_STORED_INT then
        return default
    end
    return value
end

local function queueRowsMax() return cap("CRAFT_QUEUE_MAX_ROWS", 100) end
local function queueQtyMax() return cap("CRAFT_QUEUE_MAX_QTY", 1000) end
local function knownLinesMax() return cap("CRAFT_KNOWN_MAX_LINES", 24) end
local function knownCharsMax() return cap("CRAFT_KNOWN_MAX_CHARS", 12000) end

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
            "Your craft queue could not be read, so nothing was changed.")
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

-- A session counter every successful write bumps, for the view's memo.
local generation = 0

-- The stored queue, or nil where there is none or it is not this file's shape. READ
-- DEFENSIVELY: the store comes off disk, so a row whose key, quantity or line is not
-- what this file writes is hidden — hidden, never deleted, so a newer build that
-- understands it still can.
local function storedQueue()
    local db = charDb(false)
    local store = db and db.craftQueue or nil
    if type(store) ~= "table" or store.v ~= STORE_VERSION or type(store.rows) ~= "table" then
        return nil
    end
    return store
end

local function readableRow(row)
    if type(row) ~= "table" or not validKey(row.k) then return nil end
    local qty = positiveInt(row.q, queueQtyMax())
    if qty == nil then return nil end
    return {
        key = row.k, qty = qty,
        line = validLine(row.line) and row.line or nil,
        at = positiveInt(row.at) or 0,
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

local function touched()
    generation = generation + 1
end

-- Every public write is TOTAL: a raise inside answers as a refusal, never out of the
-- click that called it.
local function guarded(fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return refuse("store_unreadable") end
    return a, b, c
end

local armCastWatch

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

--- A counter every successful queue write bumps. Session-only.
function BBB:CraftQueueGeneration()
    return generation
end

--- Queue `qty` crafts of the recipe `key` from the profession `line`: a new row at
--- the end, or the existing row raised. Answers the row's new quantity, or
--- `nil, code, sentence`.
function BBB:CraftQueueAdd(key, qty, line)
    return guarded(function()
        if not validKey(key) then return refuse("recipe_invalid") end
        qty = positiveInt(qty == nil and 1 or qty, queueQtyMax())
        if qty == nil then return refuse("qty_invalid") end
        local store = writableQueue()
        if store == nil then return refuse("store_unreadable") end
        local index, row = rowIndex(store, key)
        if index ~= nil then
            local total = row.qty + qty
            if total > queueQtyMax() then return refuse("qty_invalid") end
            store.rows[index].q = total
            if validLine(line) then store.rows[index].line = line end
            touched()
            armCastWatch(self)
            return total
        end
        if countReadable(store) >= queueRowsMax() then return refuse("queue_full") end
        store.rows[#store.rows + 1] = {
            k = key, q = qty, line = validLine(line) and line or nil, at = now(),
        }
        touched()
        armCastWatch(self)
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
        touched()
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
        touched()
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
        if removed > 0 then touched() end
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
            remaining = 0
        else
            store.rows[index].q = remaining
        end
        touched()
        return remaining
    end)
    if not ok then return 0 end
    return left
end

-- ── Counting crafts the game made ───────────────────────────────────────────
--
-- A queued recipe made ANYWHERE counts down: this menu's press, the Recipes tab's
-- press, or the game's own profession window, as TSM's queue does — anywhere but the
-- task list's own press, whose craft is the task's (`planLaneCast` below). The one signal
-- all three share is the player's own `UNIT_SPELLCAST_SUCCEEDED` for the recipe's
-- spell, so that is the ONE place the queue counts a spell-keyed row — never also a
-- settlement, or one craft would count twice. It records and never acts: nothing here
-- reaches a craft call.
--
-- On a PRIVATE UNNAMED frame, registered for the player alone where the frame can say
-- so (Retail 12.x marks every other unit's payload secret), and only while the queue
-- holds a spell-keyed row: a player with an empty queue pays for no listener at all.
local castFrame, castArmed = nil, false

local function queuedSpell(spellId)
    local id = tonumber(spellId)
    if id == nil then return nil end
    local key = "s:" .. ("%d"):format(id)
    if BBB:CraftQueueQty(key) > 0 then return key end
    return nil
end

-- ONE LIST, TWO ORIGINS, NEVER SUMMED: a craft the task list's press made is the
-- task's (CraftAdapter.lua books it on the task), so it does not also count down the
-- player's own row for the same recipe. Feature-detected: a build without the adapter
-- has no plan press to tell apart.
local function planLaneCast(spellId, castGUID)
    if not callable(BBB.CraftCastIsPlanLane) then return false end
    local ok, answer = pcall(BBB.CraftCastIsPlanLane, BBB, spellId, castGUID)
    return ok and answer == true
end

local function onCastEvent(_, event, unit, castGUID, spellId)
    if event ~= "UNIT_SPELLCAST_SUCCEEDED" then return end
    if unit ~= "player" or type(spellId) ~= "number" then return end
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
        if row ~= nil and row.key:match("^s:") then return true end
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

--- Arm the queue's cast counter if the queue needs one. Answers whether it is armed.
function BBB:CraftQueueWatch()
    return armCastWatch(self)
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

-- One stored line read into its groups (the store's header states the grammar):
-- `own`, the keys a walk of the whole line wrote; `kids`, each expansion's
-- `{ name, keys }` in stored order; `cast`, the keys a walk read as cast on a target;
-- and `all`, every key once, in order. A token outside the grammar is skipped, never
-- carried forward, and so is every key of a group whose name is not one.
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

-- ONE READING PER STORED STRING. The surfaces ask whether a key is cast on a target
-- once per row per paint, and a line's string runs to thousands of keys, so each
-- entry's reading is kept until its string changes. Weak, so a replaced entry takes
-- its reading with it; nothing a caller is handed from here may be changed.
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

--- Whether this character's own walk read `key` as CAST ON A TARGET (an enchant, which
--- has a cost and nothing to sell). The client answers a Retail recipe's type only
--- while that profession's window is the loaded one, so the walk's reading is what a
--- surface asks after another window opened or a /reload. Reads only.
function BBB:CraftKnownOnTarget(key)
    if not validKey(key) then return false end
    local store = storedKnown()
    if store == nil then return false end
    for line, entry in pairs(store) do
        if validLine(line) and parsedLine(entry).cast[key] then return true end
    end
    return false
end

-- The profession names the client says this character HAS (`GetProfessions` and
-- `GetProfessionInfo`: MoP Classic and every modern client), as a set, or nil where
-- the enumeration is absent, raises, lists nothing, or leaves any slot unnamed. An
-- enumeration that cannot say what the character has is no evidence that it lacks
-- anything, so it removes nothing.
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

-- Record one line's keys. A walk that ran to the end with the window still showing
-- that line, over a view that listed EVERYTHING the line holds, REPLACES the line's
-- index (a recipe the character no longer has goes); any other walk ADDS to it — one
-- the player cut short by closing the window, and one over a legacy list the player
-- had narrowed (a typed search, a slot or sub-class filter, "have materials", a
-- collapsed header), because what a partial or narrowed read did not see is not
-- evidence that it is gone. `complete` is that whole verdict (`authoritative`).
--
-- `child` is the Retail expansion the walk listed, whose window shows that
-- expansion's recipes alone: the walk writes that expansion's group of the line, and
-- a whole walk of it replaces that group and no other, so a key filed on the wrong
-- line is pruned again and another expansion's recipes stay. The keys an earlier
-- build filed under the profession with no expansion cannot be told apart, so a
-- whole expansion walk replaces them too; the rest come back when their expansion's
-- window opens.
local function writeKnown(line, rows, complete, child)
    if not validLine(line) or type(rows) ~= "table" then return false end
    -- An expansion the string cannot name is filed as the line's own, and only adds.
    if child ~= nil and not validChild(child) then child, complete = nil, false end
    local store = storedKnown()
    local old = parsedLine(store and store[line] or nil)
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
    -- A PROFESSION THE CHARACTER DROPPED. Its window never opens again to replace its
    -- line, so the Recipes tab kept offering its recipes and the queue took them. But
    -- the enumeration names the character's PROFESSIONS, not every window that lists
    -- recipes — a death knight's Runeforging and a rogue's Poisons have no slot, and
    -- WoW Forever's First Aid may have none — so leaving a line out is no evidence on
    -- its own. A line a slot has named is marked `held`, and only a marked line the
    -- enumeration stops naming goes. Never the one just written, whose window the
    -- character's own walk listed; where the enumeration can read and does not name
    -- it, its mark goes instead, since that window is plainly the character's.
    local held = heldProfessions()
    local mark = wasHeld
    if held ~= nil then mark = held[line] == true end
    store[line] = { at = now(), keys = table.concat(parts, ","), held = mark or nil }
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
        store[lines[oldest].name] = nil
        table.remove(lines, oldest)
    end
    return true
end

-- ── The live window, one bounded read per frame ─────────────────────────────
--
-- ONE walk per profession WINDOW, never per paint: the client republishes the same
-- list for as long as one window is open, and `CaptureCraftSchematics` carries its own
-- ceiling rather than one minted here. And ONE BOUNDED WINDOW PER FRAME: the walk
-- takes `PROFESSIONS_ROWS_PER_TICK` rows a read, the first in the call that asked and
-- each following one through a zero-delay timer — a READ, which is all a timer may
-- pace — and the view repaints once when the walk ends. A client with no timer
-- finishes the walk on later paints instead.
--
-- The rows are kept after the window closes, deliberately: they carry the client's
-- own recipe NAMES, which the packed stores cannot, and a view that forgot them the
-- moment the player shut the window would go back to "loading...". `epoch` names one
-- walk, so a continuation scheduled for a window the player has since left does
-- nothing. `seen` keeps every line walked this session, so a queue holding recipes of
-- two professions names both.
--
-- `family` is the read family the walk is on (modern, legacy or craft), kept per line
-- walked this session in `families`: the crafting view asks it whether a recipe's
-- line is the separate enchanting window's, which the craft lane cannot press
-- (`BBB:CraftLineFamily`). `startView`, `collapsed` and `viewUnknown` are what the
-- walk saw of a legacy list's narrowing (`authoritative` below). `child` is the
-- expansion line Retail names apart from its profession ("Dragon Isles
-- Blacksmithing" under "Blacksmithing"), whose window lists that expansion's recipes
-- alone: the index keys the PROFESSION, so a child's walk writes its own group of
-- that line (`writeKnown`), and moving to another child is another walk.
local live = { line = nil, named = false, rows = nil, cursor = 1, done = false,
    pending = false, epoch = 0, family = nil, startView = nil, collapsed = false,
    viewUnknown = false, child = nil }
local seen = {}
local families = {}

local function rowsPerRead()
    local n = tonumber(BBB.StoredBound(BBB.PROFESSIONS_ROWS_PER_TICK, 10))
    if not n or n ~= n or n < 1 or n == math.huge then return 10 end
    return math.floor(n)
end

-- How many of the window's indexes one read accounted for: the rows it produced plus
-- the four kinds of index the walk visits and cannot turn into one. The reader
-- partitions its window that way (see `CaptureCraftSchematics`), so the next read
-- starts exactly where this one stopped.
local function coveredRows(result)
    local skipped = type(result.skipped) == "table" and result.skipped or {}
    return (tonumber(result.read) or 0) + (tonumber(skipped.header) or 0)
        + (tonumber(skipped.unlearnt) or 0) + (tonumber(skipped.unreadableLearned) or 0)
        + (tonumber(skipped.unreadable) or 0)
end

-- The write lane addresses a legacy list by INDEX, and this walk is the only place in
-- the addon that reads the client's own list POSITIONS: the packed schematic store
-- deliberately holds none. So the seats it saw are handed to CraftAdapter.lua here
-- rather than left for a click to re-derive from row one (PR #430 finding
-- BBB-430-05). Feature-detected: a build whose adapter did not load still lists.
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
--
-- The legacy list (`GetNumTradeSkills` / `GetTradeSkillInfo`) is the FILTERED and
-- COLLAPSED list the player is looking at: a typed search, a slot or sub-class
-- filter, "have materials" or a collapsed header each hide recipes the character
-- knows. So a legacy walk may REPLACE a line's index only when the client positively
-- says nothing narrowed it — the filter reads Professions.lua samples for its own
-- store (`BBB:ProfessionsLegacyViewSample`), unchanged from the walk's first read to
-- its last, and no collapsed header anywhere in the list. An unreadable read of any
-- of that makes the view unknown, and an unknown view only adds. The modern
-- enumeration (`GetAllRecipeIDs`) ignores every filter, so a modern walk is whole —
-- of the line, or of the Retail expansion child it lists (`child`).
-- The separate Craft API publishes no filter read at all, so a craft-window walk only
-- ever adds — Professions.lua's own `viewFor` rule for each of the three.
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

-- The indexes one legacy read covered and produced no row for are headers (or
-- unreadable ones): each is asked whether it is expanded, which is the one narrowing
-- the filter reads cannot see. Only those indexes, so the cost is the headers a list
-- carries rather than a second walk of it.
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
            elseif kind == "header" and (expanded == false or expanded == nil
                or expanded == 0) then
                live.collapsed = true
            end
        end
    end
end

-- The walk ended: keep its rows for the session, record the line's keys, and let the
-- view repaint once.
local function finishWalk(self)
    local rows = live.rows or {}
    if live.line ~= nil then
        seen[live.line] = rows
        families[live.line] = live.family
    end
    if live.named then
        local name, child = openLine(self)
        local complete = name == live.line and child == live.child and authoritative(self)
        pcall(writeKnown, live.line, rows, complete, live.child)
    end
    if callable(self.RefreshCraftingSection) then pcall(self.RefreshCraftingSection, self) end
end

local function readWindow(self)
    if not callable(self.CaptureCraftSchematics) then
        live.done = true
        return
    end
    local window = rowsPerRead()
    local read, result = pcall(self.CaptureCraftSchematics, self,
        { limit = window, startIndex = live.cursor })
    if not read or type(result) ~= "table" or type(result.rows) ~= "table" then
        live.done = true
        return
    end
    live.rows = live.rows or {}
    for index = 1, #result.rows do live.rows[#live.rows + 1] = result.rows[index] end
    rememberSeats(self, result.rows)
    local covered = coveredRows(result)
    -- The reader decides its family per read; a walk that changed family under it is
    -- not one view of one list.
    if result.family ~= nil and live.family ~= nil and result.family ~= live.family then
        live.viewUnknown = true
    end
    if live.family == "legacy" then noteCollapsed(live.cursor, covered, result.rows) end
    live.cursor = live.cursor + covered
    -- A window that covered fewer indexes than it asked for is the end of the list.
    if covered < window then live.done = true end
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
        -- A LATER FRAME MAY SHOW ANOTHER WINDOW. WoW Forever fires no event when the
        -- player clicks another profession, so a read here took whatever list was
        -- open and filed the new line's recipes under the one this walk is on. Where
        -- the window no longer names that line, the walk ends on the rows it read,
        -- which only ADD (`finishWalk` asks the same question), and the next ask walks
        -- the window that is open — Professions.lua's sweep stops the same way.
        local name, child = openLine(self)
        if name ~= (live.named and live.line or nil) or child ~= live.child then
            live.done = true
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
    -- ANOTHER PLAYER'S BOOK IS NOT THIS CHARACTER'S. A linked profession, a guild's
    -- view or an order window lists recipes this character may not know, so it is
    -- never walked: no index write, no live rows, and the last own window's reading
    -- stands.
    if self:CraftForeignWindow() then return live.rows end
    local ok, family = pcall(self.CraftReadFamily, self)
    if not ok or family == nil or family == "none" then return live.rows end
    -- The separate Craft window serves Enchanting AND a hunter's Beast Training, and
    -- only the first is a recipe book: Blizzard's own CraftUI asks
    -- `CraftIsEnchanting()` before it draws a material list, and Professions.lua and
    -- CraftSchematics.lua's one-recipe read refuse the other window the same way.
    -- Walked, the pet's abilities were listed on the Recipes tab and could be queued.
    -- FAIL CLOSED: a client that does not answer has not said this is Enchanting. A
    -- window that positively says it is not heals the line an earlier build indexed
    -- off it, as Professions.lua's heal drops the upload's.
    local name, child = openLine(self)
    if family == "craft" then
        local answered, enchanting = BBB.ClientCallAll(rawget(_G, "CraftIsEnchanting"))
        if not answered or (enchanting ~= true and enchanting ~= 1) then
            local store = answered and name ~= nil and storedKnown() or nil
            if store ~= nil then store[name] = nil end
            return live.rows
        end
    end
    -- Keyed by the OPEN LINE, so switching from Alchemy to Tailoring re-reads and
    -- scrolling the same window does not; so is moving to another expansion of one
    -- profession, which Retail's expansion menu does with a list update alone. A
    -- client that answers a live family and no line name still gets one walk, keyed
    -- by the family, and records no index.
    local line = name or family
    if restart or live.line ~= line or live.child ~= child then
        live.line, live.named, live.rows, live.child = line, name ~= nil, {}, child
        live.cursor, live.done, live.pending = 1, false, false
        live.epoch = live.epoch + 1
        live.family, live.collapsed, live.viewUnknown = family, false, false
        live.startView = family == "legacy" and legacyView(self) or nil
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

--- The line the live walk is on, or nil.
function BBB:CraftLiveLine() return live.line end

--- The read family (`modern`, `legacy` or `craft`) of `line` as a window walked this
--- session read it, or nil where no window of that line was walked. `craft` is the
--- separate enchanting window (Vanilla and TBC), which the craft lane cannot press.
function BBB:CraftLineFamily(line)
    if type(line) ~= "string" then return nil end
    if line == live.line and live.family ~= nil then return live.family end
    return families[line]
end

-- The predicates that say the open window is not this character's own book: another
-- player's linked profession, the guild's view, and a crafting-order (NPC) window.
-- Each feature-detected in both spellings — the modern namespace's and the older
-- globals — and read through the client-call guard. A 1 counts as yes, the older
-- clients' spelling of true.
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

-- THE LAST REFUSED CAPTURE, for the session. The menu's recipe index fills only from
-- a walk of the player's OWN window, so a predicate above misfiring on a client this
-- code has not been checked on (WoW Forever's own book) would leave the Crafting menu
-- empty with nothing to say why. The refusal is kept here — which predicate said
-- "not yours", on which line and family, how many rows the live walk held, and who
-- asked (a window event or the overlay's nudge) — for `/bbb probe`'s craftread block
-- and the menu's empty state; a capture that goes ahead clears it.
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
                return rows[index], live.line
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

--- The profession-window hook (Professions.lua's panel listener calls it on every
--- window edge, whatever the professions consent says). A window OPENING starts a
--- fresh walk; a list update starts one only where the line changed or the last walk
--- found nothing yet (the modern list is empty until the client has loaded it); a
--- close keeps what was read.
function BBB:CraftKnownCapture(event)
    if event == "TRADE_SKILL_CLOSE" or event == "CRAFT_CLOSE" then return false end
    armCastWatch(self)
    local foreign = self:CraftForeignRead()
    if foreign ~= nil then
        self:CraftNoteCaptureRefused(foreign, event)
        return false
    end
    refusal = nil
    local restart = event == "TRADE_SKILL_SHOW" or event == "CRAFT_SHOW"
    if not restart and live.done and type(live.rows) == "table" and #live.rows == 0 then
        restart = true
    end
    self:CraftEnsureLive(restart)
    return true
end

-- ── Figures ─────────────────────────────────────────────────────────────────
--
-- ONE RESOLUTION PER ITEM PER PAINT. A memo is made at the top of a paint and handed
-- to every figure the paint takes, so a reagent five recipes share is read once, and
-- the paint's figures are consistent: if a source that was open at the first read (a
-- delivery, the player's own sweep or a guildmate's scan) has closed by a later one (a
-- window lapsing mid-paint), the memo is BROKEN and the paint shows no figure at all —
-- the Bags.lua rule, because a total mixing two sources is wrong about no single item
-- and wrong in sum.

--- A fresh memo for one paint.
function BBB:CraftQuoteMemo()
    return { figures = {}, reads = 0, open = nil, closed = false, broken = false }
end

-- The market half: the owner's value rule, one read per item per memo.
local function marketFigure(self, memo, itemId)
    local held = memo.figures[itemId]
    if held ~= nil then return held or nil end
    if not callable(self.ItemUnitValue) then
        memo.closed = true
        memo.figures[itemId] = false
        return nil
    end
    local ok, copper, basis, quote = pcall(self.ItemUnitValue, self, itemId)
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

-- What a merchant charged this character for `itemId`, from VendorHistory.lua's
-- record, or nil. Feature-detected: that file is another lane's, and a build without
-- it costs every reagent at its market figure.
local function vendorFigure(self, memo, itemId)
    memo.vendor = memo.vendor or {}
    local held = memo.vendor[itemId]
    if held ~= nil then return held or nil end
    local figure = false
    if callable(self.VendorPriceFor) then
        local ok, copper, at = pcall(self.VendorPriceFor, self, itemId)
        if ok and type(copper) == "table" then
            copper, at = copper.copper, copper.at
        end
        if ok and type(copper) == "number" and copper == copper and copper > 0
            and copper < MAX_STORED_INT then
            figure = { copper = math.floor(copper), basis = "vendor",
                at = type(at) == "number" and at or nil }
        end
    end
    memo.vendor[itemId] = figure
    return figure or nil
end

--- One item's unit figure for this paint: `{ copper, basis, quote?, at? }` with basis
--- "buyout", "market" or "vendor", or nil where nothing prices it. `vendor` asks for
--- the merchant's price too (a reagent a player BUYS); a product's value never takes
--- it. A merchant's price is used only when it is the cheaper.
function BBB:CraftQuote(itemId, memo, vendor)
    local id = positiveInt(itemId)
    if id == nil then return nil end
    memo = type(memo) == "table" and memo or self:CraftQuoteMemo()
    local market = marketFigure(self, memo, id)
    if not vendor then return market end
    local merchant = vendorFigure(self, memo, id)
    if merchant ~= nil and (market == nil or merchant.copper < market.copper) then
        return merchant
    end
    return market
end

--- Why a paint shows no figure, as one word, so the view can say what is true and what
--- to do in game: `off` (the addon's own price switch), `no_pool` (this realm has no
--- market prices at all — plain Era, Hardcore), `no_scan` (priced only by what arrives
--- — Retail, where the scanner never loads) or `scan` (a client whose own auction-house
--- scan prices it, with no window open yet or one that has lapsed). Reads no price.
function BBB:CraftNoFiguresCause()
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return "off" end
    if callable(self.HasPricePool) then
        local ok, pool = pcall(self.HasPricePool, self)
        if ok and pool ~= true then return "no_pool" end
    end
    -- The scanner is loaded only where a sweep can price this realm (Classic and WoW
    -- Forever; never Retail), so its init entry says whether a scan could help.
    if not callable(self.InitScanner) then return "no_scan" end
    return "scan"
end

--- Whether a paint's figures may be shown at all: some source answered, and none that
--- answered earlier has closed since.
function BBB:CraftQuotesUsable(memo)
    if type(memo) ~= "table" then return false end
    return memo.open ~= nil and not memo.broken
end

--- The source-and-age words for a figure, in the tooltip's own vocabulary
--- (`BBB:PriceAgeText`), or the merchant's for a vendor price. nil where nothing can
--- be stated.
---
--- `still` (true) is for a surface that paints the words once and never ticks them —
--- the crafting menu's panes: WoW Forever's continuous age then counts minutes ("last
--- scanned 16 m ago"), never a frozen "16 m 0 s". The profession-window overlay ticks
--- its block once a second and passes nothing.
function BBB:CraftFigureText(figure, still)
    if type(figure) ~= "table" then return nil end
    if figure.basis == "vendor" then
        local age = nil
        if type(figure.at) == "number" and figure.at > 0 and callable(self.ScanAgeText) then
            local ok, text = pcall(self.ScanAgeText, self, figure.at)
            if ok and type(text) == "string" and text ~= "" then age = text end
        end
        if age ~= nil then
            return BBB.FormatLabel("CRAFT_FIGURE_VENDOR_AGED", "vendor · seen %s", age)
        end
        return label("CRAFT_FIGURE_VENDOR", "vendor")
    end
    if not callable(self.PriceAgeText) then return nil end
    local ok, text = pcall(self.PriceAgeText, self, figure.quote,
        figure.basis == "market" and "market" or nil, still == true)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

--- Whether a figure's age ticks (the continuous WoW Forever form), which the view
--- refreshes once a second while it is shown.
function BBB:CraftFigureTicks(figure)
    if type(figure) ~= "table" or figure.basis == "vendor" then return false end
    if not callable(self.PriceAgeText) then return false end
    local ok, _, ticking = pcall(self.PriceAgeText, self, figure.quote,
        figure.basis == "market" and "market" or nil)
    return ok and ticking == true
end

--- The auction house's cut this surface assumes, in basis points: the neutral
--- house's where the open house positively reads as neutral, the faction/modern
--- house's otherwise. The row says which rate it used.
function BBB:CraftCutBps()
    local neutral = false
    if callable(self.IsNeutralAuctionHouse) then
        local ok, answer = pcall(self.IsNeutralAuctionHouse, self)
        neutral = ok and answer == true
    end
    if neutral then return cap("CRAFT_AH_CUT_NEUTRAL_BPS", 1500) end
    return cap("CRAFT_AH_CUT_BPS", 500)
end

-- The cheapest priced tier of one reagent slot: the slot's own item and every
-- quality tier it accepts. Answers the figure and the item it priced.
local function slotFigure(self, memo, reagent)
    local best, bestId = nil, nil
    local ids = { reagent.itemId }
    if type(reagent.alternatives) == "table" then
        for _, other in ipairs(reagent.alternatives) do ids[#ids + 1] = other end
    end
    for _, id in ipairs(ids) do
        local figure = self:CraftQuote(id, memo, true)
        if figure ~= nil and (best == nil or figure.copper < best.copper) then
            best, bestId = figure, id
        end
    end
    return best, bestId
end

--- One recipe's money, in integer copper, for ONE craft:
---   recipe = { reagents = { { itemId, qty, alternatives?, optional? } },
---              outputItemId?, outputQty? }
--- answers `{ cost, missing, parts, value, valueFigure, outputQty, cut, cutBps,
--- profit, noOutput }`. Any unpriced REQUIRED reagent leaves `cost` nil and names the
--- item in `missing` — never counted as zero. An optional slot is not a cost. A recipe
--- with no product (an enchant) has a cost and no value, and so no profit. The cut
--- rounds down.
function BBB:CraftRowMath(recipe, memo)
    local out = { parts = {}, cutBps = self:CraftCutBps() }
    if type(recipe) ~= "table" then return out end
    memo = type(memo) == "table" and memo or self:CraftQuoteMemo()
    local reagents = type(recipe.reagents) == "table" and recipe.reagents or {}
    local cost, complete = 0, #reagents > 0
    for index = 1, #reagents do
        local reagent = reagents[index]
        local qty = type(reagent) == "table" and positiveInt(reagent.qty) or nil
        local itemId = type(reagent) == "table" and positiveInt(reagent.itemId) or nil
        if qty ~= nil and itemId ~= nil and reagent.optional ~= true then
            local figure, pricedId = slotFigure(self, memo, reagent)
            out.parts[#out.parts + 1] = { itemId = itemId, pricedId = pricedId, qty = qty,
                figure = figure }
            if figure == nil then
                complete = false
                if out.missing == nil then out.missing = itemId end
            else
                cost = cost + figure.copper * qty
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
        out.valueFigure = figure
        if figure ~= nil then
            out.value = figure.copper * outputQty
            out.cut = math.floor(out.value * out.cutBps / 10000)
            if out.cost ~= nil then out.profit = out.value - out.cut - out.cost end
        end
    end
    return out
end

--- One recipe RECORD (CraftSchematics.lua's `BBB:CraftReadRecipe`, the Blizzard
--- window overlay's read) as `CraftRowMath`'s input, and its money for ONE craft:
--- answers `math, input`, or nil where the record takes no figure at all — absent,
--- not known to be learnt, or not a craft from a material list (`produces` "none").
--- The math is `CraftRowMath`'s own table plus `produces` and `readable` from the
--- record. Only an "item" record carries its product into the input: an enchant
--- ("target") and a product the client did not name ("unknown") are costed and
--- never valued, so neither can show a profit it does not have.
function BBB:CraftMathForRecord(record, memo)
    if type(record) ~= "table" or record.learned ~= true then return nil end
    if record.produces == "none" then return nil end
    local reagents = {}
    for index, entry in ipairs(type(record.reagents) == "table" and record.reagents or {}) do
        if type(entry) == "table" then
            reagents[index] = { itemId = entry.itemId, qty = entry.qty,
                alternatives = entry.alternatives, optional = entry.optional }
        else
            reagents[index] = {}
        end
    end
    -- A list the reader said is NOT whole (a ninth required slot past the reagent
    -- cap, a slot it could not read) is never a sum, however readable the entries it
    -- did keep: one empty slot makes `CraftRowMath` leave the cost, and so the
    -- profit, unset — the rule an unreadable legacy list already falls under.
    if record.readable == false then reagents[#reagents + 1] = {} end
    -- A product whose made count the client did not give is costed and never valued:
    -- CraftRowMath would take one, and a multi-output recipe valued as one item shows
    -- a wrong profit.
    local input = {
        reagents = reagents,
        outputItemId = record.produces == "item" and record.qtyUnknown ~= true
            and record.outputItemId or nil,
        outputQty = record.outputQty,
    }
    local result = self:CraftRowMath(input, memo)
    result.produces = record.produces
    result.readable = record.readable ~= false
    result.qtyUnknown = record.qtyUnknown == true
    return result, input
end

-- ── The queue's bill of materials ───────────────────────────────────────────

--- What the whole queue needs, item by item, against what the player holds:
---   opts = { rows = { { recipe = <as CraftRowMath>, crafts = n } },
---            carried = <BBB:CraftCarried() reading>,
---            stored = { [itemId] = { bank = n, alts = n } },
---            memo = <a CraftQuoteMemo> }
--- answers `{ lines = { { itemId, pricedId, need, bags, bank, alts, short, figure,
--- shortCost } },
--- total, unpriced, short }`. A quality slot's other tiers count toward what the
--- player HAS; the line is named by the slot's own item. `short` is what the player
--- holds nowhere on the account — what a shopping list should buy.
function BBB:CraftNeeds(opts)
    opts = type(opts) == "table" and opts or {}
    local memo = type(opts.memo) == "table" and opts.memo or self:CraftQuoteMemo()
    local carried = type(opts.carried) == "table" and opts.carried or { byId = {} }
    local stored = type(opts.stored) == "table" and opts.stored or {}
    local byId, order = {}, {}
    for _, entry in ipairs(type(opts.rows) == "table" and opts.rows or {}) do
        local crafts = positiveInt(entry.crafts)
        local recipe = type(entry.recipe) == "table" and entry.recipe or nil
        if crafts ~= nil and recipe ~= nil and type(recipe.reagents) == "table" then
            for _, reagent in ipairs(recipe.reagents) do
                local itemId = type(reagent) == "table" and positiveInt(reagent.itemId) or nil
                local qty = type(reagent) == "table" and positiveInt(reagent.qty) or nil
                if itemId ~= nil and qty ~= nil and reagent.optional ~= true then
                    local line = byId[itemId]
                    if line == nil then
                        line = { itemId = itemId, need = 0, tiers = { itemId } }
                        byId[itemId] = line
                        order[#order + 1] = line
                    end
                    line.need = line.need + qty * crafts
                    for _, other in ipairs(type(reagent.alternatives) == "table"
                        and reagent.alternatives or {}) do
                        local id = positiveInt(other)
                        if id ~= nil then line.tiers[#line.tiers + 1] = id end
                    end
                end
            end
        end
    end
    local out = { lines = {}, total = 0, unpriced = 0, short = 0 }
    local counted = {}
    for _, line in ipairs(order) do
        local bags, bank, alts = 0, 0, 0
        for _, id in ipairs(line.tiers) do
            if not counted[id .. ":" .. line.itemId] then
                counted[id .. ":" .. line.itemId] = true
                bags = bags + (tonumber(carried.byId and carried.byId[id]) or 0)
                local held = stored[id]
                if type(held) == "table" then
                    bank = bank + (tonumber(held.bank) or 0)
                    alts = alts + (tonumber(held.alts) or 0)
                end
            end
        end
        local short = line.need - bags - bank - alts
        if short < 0 then short = 0 end
        local figure, pricedId = slotFigure(self, memo, { itemId = line.itemId,
            alternatives = { unpack(line.tiers, 2) } })
        -- `pricedId` is the tier the figure priced (the cheapest of a quality slot's),
        -- so a shopping hand-off buys the item "To buy" costed rather than the slot's
        -- first tier at another price.
        local entry = { itemId = line.itemId, pricedId = pricedId, need = line.need,
            bags = bags, bank = bank, alts = alts, short = short, figure = figure }
        if short > 0 then
            out.short = out.short + 1
            if figure ~= nil then
                entry.shortCost = figure.copper * short
                out.total = out.total + entry.shortCost
            else
                out.unpriced = out.unpriced + 1
            end
        end
        out.lines[#out.lines + 1] = entry
    end
    return out
end

-- ── Handing the shortfall to a shopping list ────────────────────────────────

--- The name of the shopping list the crafting menu fills, in the client's language.
function BBB:CraftShopListName()
    return label("CRAFT_SHOP_LIST_NAME", "Crafting materials")
end

--- Put what is short on the crafting menu's own shopping list (ShoppingLists.lua),
--- creating it when there is none. `lines` is `{ { itemId, short } }`. Only what the
--- list does not already hold is added, so a second press after nothing was bought
--- adds nothing rather than doubling the list. ALL OR NOTHING, the list API's own
--- rule. Answers the list id and how many items were added (0 when the list already
--- covered it), or `nil, code, sentence`.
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
    local rows = {}
    for _, line in ipairs(type(lines) == "table" and lines or {}) do
        local id = type(line) == "table" and positiveInt(line.itemId) or nil
        local short = type(line) == "table" and positiveInt(line.short) or nil
        if id ~= nil and short ~= nil then
            local wanted = short - (onList[id] or 0)
            if wanted > 0 then rows[#rows + 1] = { itemId = id, qty = wanted } end
        end
    end
    if #rows == 0 then return listId, 0 end
    local ok, id, count, sentence = pcall(self.ShoppingLocalAddItems, self, name, rows)
    if not ok then return nil, "store_unreadable" end
    if id == nil then return nil, count, sentence end
    return id, count
end
