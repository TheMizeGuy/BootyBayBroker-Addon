-- Cooldowns.lua — crafts that cool down for 20 hours or more (a transmute, Mooncloth, the Salt
-- Shaker): when each of the player's characters may make them again. Retail and WoW Forever only.
--
--   BBB:CooldownRows() -> { { character, self, itemName, itemId, readyAt, ready, spell }, ... }
--       a row a character and timer, the ready first, then the soonest: none of a character the
--       player muted or has not played for two weeks. Crafting's Cooldowns tab
--       (UI/CooldownsFrame.lua, handed its model at the foot of this file) lists those too.
--       `spell` is the recipe's, nil for the Salt Shaker, an item
--   BBB:CooldownEnd(recipeKey) -> at      when this character may make a recipe again, on the
--                                         server clock: the one answer, whatever its length; nil
--                                         where it is not cooling or nothing says
--   BBB:CooldownReady(recipeKey) -> bool  a long cooldown read as not running
--   BBB:DropCooldowns(key)                a forgotten character's go
--   BBB:CooldownWindow(closed), BBB:CooldownCast(spellId)    Professions.lua's word that a
--                                         profession window changed, and of the player's cast
--
-- `db.global.craftCooldowns`: `{ v = 1, characters = { [<REGION>/<Realm>/<Name>] = { at, muted,
-- crafts = { [spell] = craft } } } }`, a craft `{ line, item, long, ends, made, told, hidden, cast }`:
-- its profession, what it makes, its own cooldown in seconds, the end last read (0 where only ever
-- read as ready), the last cast, whether that end was said, whether the player hid the recipe
-- (C.ASKED: from another character, whose own list has yet to take it), and whether the end is
-- reckoned from the cast, no reading having answered.

local _, BBB = ...

-- Kill switch, read at call time.
BBB.COOLDOWNS_ENABLED = BBB.COOLDOWNS_ENABLED ~= false

-- Locals, so AppData.lua cannot raise them.
local MAX_CHARACTERS = 20
local MAX_CRAFTS = 16

-- Times are in seconds.
-- - SAME: two readings this close are one end
-- - SETTLE: wait after a window or cast before reading; LOOKS: how often to try again
-- - AGAIN: when to repeat a doubtful reading
local C = { STORE = "craftCooldowns", VERSION = 1, LONG = 20 * 3600, UNSEEN = 14 * 86400,
    SAME = 60, SETTLE = 2, LOOKS = 5, AGAIN = 10, LOGIN = 8, WAKE = 6 * 3600, ID_MAX = 2 ^ 31 - 1,
    STAMP_MAX = 2 ^ 53 - 1, KEY_BYTES = 160, NAME_BYTES = 48, ASKED = 1,
    SHAKER = { item = 15846, spell = 19566, line = "165", skill = 165, long = 259200, salt = 8150 },
    GLOBAL = 1.5, gen = 0, looks = 0, shorts = {}, brief = {}, doubted = {}, casts = {} }

local shared = {}
local resources = rawget(BBB, "_craftResources")
BBB._craftResources = nil

function C.callable(value) return type(value) == "function" end

-- Nil where the call is missing or raised.
function C.ask(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, first, second = pcall(fn, BBB, ...)
    if ok then return first, second end
    return nil
end

function C.whole(value, lo, hi)
    value = tonumber(BBB.PlainValue(value))
    if value == nil or value ~= value or value < lo or value > hi then return nil end
    return math.floor(value)
end

function C.on()
    if BBB.COOLDOWNS_ENABLED ~= true then return false end
    local version = C.ask("GetGameVersion")
    return version == "retail" or version == "forever"
end

function C.now()
    return C.whole(C.ask("ServerNow"), 1, C.STAMP_MAX)
end

-- Cached for one frame; nil until the game names the character.
function C.who()
    local frame = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if C.me ~= nil and frame ~= nil and C.frame == frame then return C.me end
    local key = C.ask("KnownCharacterKey")
    if type(key) ~= "string" or #key > C.KEY_BYTES or key:find("[|\r\n]")
        or not key:find("^[^/]+/[^/]+/.") then
        key = nil
    end
    C.frame, C.me = frame, key
    return key
end

function C.spellOf(recipeKey)
    return type(recipeKey) == "string" and tonumber(recipeKey:match("^s:(%d+)$")) or nil
end

-- ── The store ──
--   `craftCooldowns.characters["<REGION>/<Realm>/<Name>"] = { at, crafts = { [spell] = craft } }`,
--   where a craft is `{ line, item, long, ends, made, told, hidden, cast }`.
--   - long: seconds; ends: 0 if only ever seen ready; made: the last cast
--   - told: the player was shown this end; cast: the end was worked out from the cast, not read

-- Nil where the saved file holds another shape.
function C.characters(make)
    local ok, global = pcall(function() return BBB.db.global end)
    if not ok or type(global) ~= "table" then return nil end
    local store = rawget(global, C.STORE)
    if store == nil and make then
        store = { v = C.VERSION, characters = {} }
        global[C.STORE] = store
    end
    if type(store) ~= "table" or store.v ~= C.VERSION or type(store.characters) ~= "table" then
        return nil
    end
    return store.characters
end

function C.readable(spell, craft)
    return type(craft) == "table" and type(craft.line) == "string"
        and C.whole(spell, 1, C.ID_MAX) == spell
        and C.whole(craft.item, 1, C.ID_MAX) == craft.item
        and C.whole(craft.long, 1, C.STAMP_MAX) == craft.long
        and C.whole(craft.ends, 0, C.STAMP_MAX) == craft.ends
        and (craft.made == nil or C.whole(craft.made, 0, C.STAMP_MAX) == craft.made)
end

function C.crafts(key)
    local characters = key ~= nil and C.characters(false) or nil
    local entry = characters and characters[key]
    local out, count = {}, 0
    if type(entry) ~= "table" or type(entry.crafts) ~= "table" then return out, nil, count end
    for spell, craft in pairs(entry.crafts) do
        if C.readable(spell, craft) then out[spell] = craft end
        count = count + 1
    end
    return out, entry, count
end

-- Past the limit the character seen longest ago goes, never this one.
function C.entry(now)
    local who = C.who()
    local characters = who ~= nil and C.characters(true) or nil
    if characters == nil then return nil end
    local entry = characters[who]
    if type(entry) ~= "table" or type(entry.crafts) ~= "table" then
        entry = { crafts = {} }
        characters[who] = entry
    end
    entry.at = now
    while true do
        local count, oldest, oldestAt = 0, nil, nil
        for key, other in pairs(characters) do
            count = count + 1
            local at = type(other) == "table" and C.whole(other.at, 0, C.STAMP_MAX) or 0
            if key ~= who and (oldest == nil or at < oldestAt
                or (at == oldestAt and tostring(key) < tostring(oldest))) then
                oldest, oldestAt = key, at
            end
        end
        if count <= MAX_CHARACTERS or oldest == nil then return entry end
        characters[oldest] = nil
    end
end

-- Nil where nothing says what the craft makes.
function C.describe(spell)
    if spell == C.SHAKER.spell then
        return { line = C.SHAKER.line, item = C.SHAKER.item, long = C.SHAKER.long }
    end
    local long, lineId = C.ask("ProfessionCooldownLength", spell)
    local key = "s:" .. spell
    local row, name = C.ask("CraftLiveRow", key)
    if row == nil then row, name = C.ask("CraftSchematicFor", key), C.ask("CraftKnownLineOf", key) end
    local item = type(row) == "table" and C.whole(row.resultItemId, 1, C.ID_MAX) or nil
    local book = lineId ~= nil and C.ask("LevelingBookLine", lineId) or nil
    if item == nil and type(book) == "table" and type(book.bySpell[spell]) == "table" then
        local output = book.bySpell[spell].output
        item = type(output) == "table" and C.whole(output.item, 1, C.ID_MAX) or nil
    end
    local line = lineId ~= nil and tostring(lineId) or name
    if item == nil or type(line) ~= "string" then return nil end
    return { line = line:sub(1, C.NAME_BYTES), item = item,
        long = C.whole(long, 1, C.STAMP_MAX) or C.LONG }
end

-- A new reading of the same end does not replace it, or the player would be told twice. An end set
-- by a short recipe on the same timer, such as a one-hour transmute, is never announced.
function C.keep(spell, ends, now)
    local crafts, _, count = C.crafts(C.who())
    local craft, running, moved = crafts[spell], ends > now, false
    if craft == nil then
        craft = count < MAX_CRAFTS and C.describe(spell) or nil
        local entry = craft ~= nil and C.entry(now) or nil
        if entry == nil then return nil end
        craft.ends, moved = running and ends or 0, running
        entry.crafts[spell], C.stale = craft, true
    elseif running then
        moved = math.abs(craft.ends - ends) > C.SAME
        C.stale = C.stale or moved
        if moved then craft.ends, craft.told = ends, nil end
        craft.cast = nil
    elseif craft.ends > now and not craft.cast then
        C.doubt(spell)
    end
    if moved and ends <= (C.shorts[craft.line] or 0) then craft.told = true end
    return craft
end

-- A closed window's "no cooldown", or one read from another player's linked book, may be no answer
-- at all.
function C.showing(spell)
    local _, line = C.ask("CraftLiveRow", "s:" .. spell)
    return line ~= nil and C.ask("CraftOpenLine") == line and C.ask("CraftForeignWindow") ~= true
end

-- A client that has not loaded its cooldowns yet also answers "none". Believe it only when it says
-- so twice, both times with the craft's own window open.
function C.doubt(spell)
    if C.doubted[spell] or not C.showing(spell) then return end
    C.doubted[spell] = BBB.ClientAfter(C.AGAIN, function()
        C.doubted[spell] = nil
        local now, craft = C.now(), C.crafts(C.who())[spell]
        if now ~= nil and craft ~= nil and craft.ends > now and not craft.cast and C.showing(spell)
            and C.ask("ProfessionCooldownSeconds", spell) == 0 then
            craft.ends, craft.told, C.stale = now, true, true
            C.arm()
            C.tell()
        end
    end) or nil
end

-- Which of this character's recipes the player hid, on each kept craft for the others to read. One
-- hidden from another character stays so until its own list has it (C.takeHidden).
function C.markHidden()
    local crafts = C.crafts(C.who())
    if next(crafts) == nil then return end
    local hidden = {}
    for _, key in ipairs(C.ask("CraftBomHidden") or {}) do hidden[key] = true end
    for spell, craft in pairs(crafts) do
        if craft.hidden ~= C.ASKED then craft.hidden = hidden["s:" .. spell] end
    end
end

-- What another character hid of this one's goes on its own list, where Recipes shows it again. A
-- list that takes no more leaves it for the next login.
function C.takeHidden()
    for spell, craft in pairs((C.crafts(C.who()))) do
        if craft.hidden == C.ASKED and C.ask("HideCraftBomRecipe", "s:" .. spell) == true then
            craft.hidden = true
        end
    end
end

-- Each of this character's crafts that `gone(spell, craft)` names goes, and an entry left with none
-- that says nothing else.
function C.drop(gone)
    local who = C.who()
    local crafts, entry = C.crafts(who)
    if entry == nil then return end
    for spell, craft in pairs(crafts) do
        if gone(spell, craft) then entry.crafts[spell], C.stale = nil, true end
    end
    if next(entry.crafts) == nil and not entry.muted and not entry.resources then C.characters(false)[who] = nil end
end

-- What this character no longer knows (a profession dropped) goes: a recipe neither its own windows
-- nor its spell book hold, or while no window was read here one of a profession it does not have.
function C.forget()
    local known = {}
    for _, recipe in ipairs(C.ask("CraftKnownRecipes") or {}) do known[recipe.key] = true end
    local read, skills = next(known) ~= nil, C.skills()
    C.drop(function(spell, craft)
        if spell == C.SHAKER.spell or known["s:" .. spell] or C.knows(spell) then return false end
        local line = tonumber(craft.line)
        return read or (skills ~= nil and line ~= nil and skills[line] == nil)
    end)
end

-- ── Reading ─────────────────────────────────────────────────────────────────

-- When the craft `spell` ends by the client's own word now, its window open or shut; nil where it
-- says none runs or says nothing, the second answer true for the first of them. No longer than a
-- global cooldown is that one.
function C.running(spell, now)
    local left = C.ask("ProfessionCooldownSeconds", spell)
    if type(left) ~= "number" then return nil end
    if left <= C.GLOBAL then return nil, true end
    return math.floor(now + left)
end

-- Whether the game's own spell book holds the recipe `spell`, any window opened since the login or
-- none: Blizzard's tracker of recipes asks it the same. True on a plain yes alone.
function C.knows(spell)
    local book, enum = rawget(_G, "C_SpellBook"), rawget(_G, "Enum")
    if type(book) ~= "table" then return false end
    local banks = type(enum) == "table" and enum.SpellBookSpellBank or nil
    local bank = type(banks) == "table" and C.whole(banks.Player, 0, C.ID_MAX) or 0
    return BBB.PlainValue(BBB.ClientCall(book.IsSpellInSpellBook, spell, bank, false)) == true
        or BBB.PlainValue(BBB.ClientCall(book.IsSpellKnown, spell, bank)) == true
end

-- The long crafts of this character's professions, by the book WoW Forever ships: `{ { key } }`, a
-- row as the index of recipes its windows showed has them. No other client ships one.
function C.booked()
    local out = {}
    for line in pairs(C.skills() or {}) do
        for spell, long in pairs(C.ask("LevelingBookCooldowns", line) or {}) do
            if long >= C.LONG then out[#out + 1] = { key = "s:" .. spell, line = tostring(line) } end
        end
    end
    table.sort(out, function(a, b) return a.key < b.key end)
    return out
end

-- The recipes to ask after: those the profession `line`'s window showed, or at a login (nil) those
-- any showed and, of the book's, those the spell book holds.
function C.asked(line)
    local out = C.ask("CraftKnownRecipes", line) or {}
    if line ~= nil then return out end
    local held = {}
    for _, recipe in ipairs(out) do held[recipe.key] = true end
    for _, recipe in ipairs(C.booked()) do
        if not held[recipe.key] and C.knows(C.spellOf(recipe.key)) then out[#out + 1] = recipe end
    end
    return out
end

-- Whether another craft of this profession ends at the same time, which means they share a timer.
function C.shares(kept, line, ends)
    for _, craft in pairs(kept) do
        if craft.line == line:sub(1, C.NAME_BYTES) and math.abs(craft.ends - ends) <= C.SAME then
            return true
        end
    end
    return false
end

-- What the client says of the recipes this character knows that cool down: those of the profession
-- `line`, as its window was walked, or all of them at a login (nil). At a login "none running" counts
-- only of a craft the spell book holds: a client yet to load its cooldowns says none of any spell.
-- One never seen cooling is kept only where the shipped book names it (WoW Forever's few); elsewhere
-- those on one timer take one place, the one made: a Retail character knows dozens of old ones.
-- Answers whether the walk has yet to read one of them.
function C.read(line, now)
    local kept, unread = C.crafts(C.who()), false
    for _, recipe in ipairs(C.asked(line)) do
        local spell, long, lineId = C.spellOf(recipe.key), nil, nil
        if spell ~= nil then long, lineId = C.ask("ProfessionCooldownLength", spell) end
        if spell ~= nil and ((long or 0) > 0 or kept[spell] ~= nil) then
            local ends, none
            if line ~= nil then
                ends = C.ask("CraftRecipeCooldown", spell)
            else
                ends, none = C.running(spell, now)
                if none and (long or 0) >= C.LONG and C.knows(spell) then ends = false end
            end
            if ends == nil then
                unread = true
            elseif kept[spell] ~= nil or (long >= C.LONG
                and (lineId ~= nil or (ends and not C.shares(kept, recipe.line, ends)))) then
                kept[spell] = C.keep(spell, ends or 0, now)
            elseif line == nil and long < C.LONG then
                C.brief[spell] = ends
            end
        end
    end
    return unread
end

-- What else shares the timer a cast just started runs with it, its window open or shut: the client
-- answers for each.
function C.along(line, now)
    for spell, craft in pairs((C.crafts(C.who()))) do
        local ends = craft.line == line and C.running(spell, now) or nil
        if ends ~= nil then C.keep(spell, ends, now) end
    end
end

-- The lists that draw what is kept hear that it moved.
function C.tell()
    if not C.stale then return end
    C.stale = false
    if C.callable(C.moved) then pcall(C.moved) end
end

function C.look()
    local now, line = C.now(), C.ask("CraftLiveLine")
    if now == nil or type(line) ~= "string" then return false end
    local unread = C.read(line, now)
    if resources then resources.refresh(C, now, true) end
    C.forget()
    C.markHidden()
    if C.callable(shared.moved) then pcall(shared.moved) end
    C.arm()
    C.tell()
    return unread
end

function C.lookSoon()
    if C.looking then return end
    C.looking = BBB.ClientAfter(C.SETTLE, function()
        C.looking = false
        C.looks = C.looks - 1
        if C.look() and C.looks > 0 then C.lookSoon() end
    end)
end

--- Read once the list has settled, and again when the window closes.
function BBB:CooldownWindow(closed)
    if not C.on() then return end
    if closed then
        C.look()
        return
    end
    C.looks = C.LOOKS
    C.lookSoon()
end

function BBB:CooldownCast(spellId)
    local spell, at = C.whole(spellId, 1, C.ID_MAX), C.now()
    if spell == nil or at == nil or not C.on() then return end
    local long, lineId = self:ProfessionCooldownLength(spell)
    if long == 0 then return end
    if long ~= nil and long < C.LONG and lineId ~= nil then
        C.shorts[tostring(lineId)] = at + long + C.SAME
    end
    C.casts[spell] = { at = at, long = long, shipped = lineId ~= nil, line = lineId and tostring(lineId) }
    BBB.ClientAfter(C.SETTLE, function() C.cast(spell) end)
end

-- Prefer the client's own end, since a shared timer may run longer than this recipe's. Without it
-- use the shipped length, never the client's base cooldown: a recipe may have a charge left, and
-- the daily reset ends some early.
function C.cast(spell)
    local cast, now = C.casts[spell], C.now()
    C.casts[spell] = nil
    if cast == nil or now == nil then return end
    local at, long, ends = cast.at, cast.long, C.running(spell, now)
    local read = ends ~= nil
    if not read then ends = cast.shipped and at + math.floor(long) or 0 end
    if ends > now and (long or ends - at + C.SAME) >= C.LONG then
        local craft = C.keep(spell, ends, now)
        if craft ~= nil then craft.made, craft.cast, cast.line, C.stale = at, not read or nil, craft.line, true end
    elseif ends > now then
        C.brief[spell] = ends
    end
    if cast.line ~= nil then C.along(cast.line, now) end
    C.look()
end

-- Nil until the game has said.
function C.skills()
    local own = C.ask("OwnCharacters")
    local me = type(own) == "table" and own[1] or nil
    return type(me) == "table" and type(me.skills) == "table" and me.skills or nil
end

-- No profession window shows the Salt Shaker, so it is read from the bags. It leaves the list when
-- bags and bank hold none or the character has no Leatherworking. "Not cooling" never cancels an
-- end still ahead. Returns whether the end moved.
function C.shaker()
    local now, item = C.now(), C.SHAKER.item
    local items, bags = rawget(_G, "C_Item"), rawget(_G, "C_Container")
    if now == nil or not C.on() or type(items) ~= "table" or type(bags) ~= "table" then
        return false
    end
    local skills = C.skills()
    if C.whole(BBB.ClientCall(items.GetItemCount, item, true), 0, 0) == 0
        or (skills ~= nil and skills[C.SHAKER.skill] == nil) then
        C.drop(function(spell) return spell == C.SHAKER.spell end)
        return false
    end
    if C.whole(BBB.ClientCall(items.GetItemCount, item), 1, C.ID_MAX) == nil then return false end
    local ok, start, long = BBB.ClientCallAll(bags.GetItemCooldown, item)
    local clock = C.clock()
    start, long = tonumber(BBB.PlainValue(start)), tonumber(BBB.PlainValue(long))
    if not ok or start == nil or long == nil or clock == nil then return false end
    local kept, ends = C.crafts(C.who())[C.SHAKER.spell], nil
    if kept == nil and skills == nil then return false end
    local before = kept and kept.ends
    if start == 0 and long == 0 then
        ends = kept == nil and C.ask("GetGameVersion") == "forever" and 0 or nil
    elseif long >= C.LONG then
        local left = BBB.SoundCooldown(start + long - clock, long)
        ends = left ~= nil and left > 0 and math.floor(now + left) or nil
    end
    kept = ends ~= nil and C.keep(C.SHAKER.spell, ends, now) or nil
    return kept ~= nil and kept.ends ~= before
end

-- ── The player's characters ─────────────────────────────────────────────────

function C.before(a, b)
    local madeA, madeB = a.craft.made or 0, b.craft.made or 0
    if madeA ~= madeB then return madeA > madeB end
    if a.craft.long ~= b.craft.long then return a.craft.long > b.craft.long end
    return a.spell < b.spell
end

function C.firstName(name)
    return type(name) == "string" and (name:match("^(%S+)%s") or name) or nil
end

-- A character's crafts not hidden, by the timer they share: `{ line, { spell, craft }, ... }` each, in
-- `C.before`'s order. A profession of the shipped book has one timer (its transmutes); elsewhere two
-- crafts of a profession are on one where they end together.
function C.timers(crafts)
    local sorted, out = {}, {}
    for spell, craft in pairs(crafts) do
        if not craft.hidden then sorted[#sorted + 1] = { spell = spell, craft = craft } end
    end
    table.sort(sorted, C.before)
    for _, c in ipairs(sorted) do
        local on = nil
        for _, timer in ipairs(out) do
            if timer.line == c.craft.line and (tonumber(timer.line) ~= nil
                or math.abs(timer[1].craft.ends - c.craft.ends) <= C.SAME) then
                on = on or timer
            end
        end
        if on == nil then
            on = { line = c.craft.line }
            out[#out + 1] = on
        end
        on[#on + 1] = c
    end
    return out
end

-- The player's characters of this side with a craft kept and not hidden: `{ key, self, name, whole,
-- muted, seen, quiet, timers }`, `name` what a surface calls it (two that share a first name go by
-- their whole one), `whole` the name its goods are on record under (nil where two others share it),
-- `seen` when it was last played. One the player muted or has not played for two weeks is `quiet`:
-- left out, but for `all`.
function C.list(now, all)
    C.markHidden()
    local me, out, sharing, bearers = C.who(), {}, {}, {}
    local own = C.ask("OwnCharacters")
    if type(own) ~= "table" then
        own = { { key = me, name = C.ask("GetPlayerName"), self = true } }
    end
    for _, c in ipairs(own) do
        local first = C.firstName(c.name)
        if first ~= nil then sharing[first] = (sharing[first] or 0) + 1 end
        if first ~= nil and c.self ~= true then bearers[c.name] = (bearers[c.name] or 0) + 1 end
    end
    for _, c in ipairs(own) do
        local mine, first = c.self == true, C.firstName(c.name)
        local key = mine and me or c.key
        local crafts, entry = C.crafts(key)
        local seen = mine and now or entry ~= nil and math.max(
            C.whole(entry.at, 0, C.STAMP_MAX) or 0, C.whole(c.seenAt, 0, C.STAMP_MAX) or 0)
        local muted = entry ~= nil and entry.muted == true
        local quiet = muted or (entry ~= nil and now - seen > C.UNSEEN)
        if entry ~= nil and first ~= nil and (all or not quiet) then
            out[#out + 1] = { key = key, self = mine, whole = bearers[c.name] == 1 and c.name or nil,
                muted = muted, seen = seen, quiet = quiet, timers = C.timers(crafts),
                resources = resources and resources.rows(entry, now) or nil,
                name = BBB.SafeEcho(sharing[first] == 1 and first or c.name, C.NAME_BYTES) }
        end
    end
    return out
end

function C.arrived() end

-- Nil until the client has the name; `onArrive` runs when it comes.
function C.clientName(item, onArrive)
    local UI = BBB.UI
    local name = type(UI) == "table" and C.callable(UI.ItemName)
        and UI.ItemName(item, onArrive or C.arrived) or nil
    return type(name) == "string" and name ~= "" and name or nil
end

-- The recipe's own name, which the client has at once, or nil.
function C.spellName(spell)
    local spells = rawget(_G, "C_Spell")
    local name = type(spells) == "table"
        and BBB.PlainValue(BBB.ClientCall(spells.GetSpellName, spell)) or nil
    return type(name) == "string" and name ~= "" and BBB.SafeEcho(name, 2 * C.NAME_BYTES) or nil
end

-- The name of what a craft makes, or its recipe's until the client has that one.
function C.itemName(item, spell, onArrive)
    local name = C.clientName(item, onArrive)
    if name == nil then return C.spellName(spell) end
    return BBB.SafeEcho(name, 2 * C.NAME_BYTES)
end

-- Ready first, this character's before others'. A craft never seen cooling comes last of the ready
-- ones.
function C.sooner(a, b)
    if a.ready ~= b.ready then return a.ready end
    if a.ready and a.self ~= b.self then return a.self end
    local atA, atB = a.readyAt or math.huge, b.readyAt or math.huge
    if atA ~= atB then return atA < atB end
    if a.character ~= b.character then return a.character < b.character end
    return a.itemName < b.itemName
end

--- What each of the player's characters of this side can make again and when: one row a
--- character and timer (C.timers), named by the last made. `readyAt` is nil for a craft only ever
--- read as ready.
function BBB:CooldownRows()
    local rows, now = {}, C.now()
    if now == nil or not C.on() then return rows end
    for _, character in ipairs(C.list(now)) do
        for _, row in ipairs(character.resources or {}) do
            if not row.weekly and row.ends then
                rows[#rows + 1] = { character = character.name, self = character.self, itemName = row.name,
                    ready = row.ready, readyAt = row.ends > 0 and row.ends or nil }
            end
        end
        for _, timer in ipairs(character.timers) do
            local spell, craft = timer[1].spell, timer[1].craft
            local name = C.itemName(craft.item, spell)
            if name ~= nil then
                rows[#rows + 1] = { character = character.name, self = character.self,
                    itemName = name, itemId = craft.item, ready = craft.ends <= now,
                    readyAt = craft.ends > 0 and craft.ends or nil,
                    spell = spell ~= C.SHAKER.spell and spell or nil }
            end
        end
    end
    table.sort(rows, C.sooner)
    return rows
end

-- The kept craft or nil, the time, and the spell.
function C.mine(recipeKey)
    local spell, now = C.spellOf(recipeKey), C.now()
    if spell == nil or now == nil then return nil end
    local characters, who = C.characters(false), C.on() and C.who() or nil
    local entry = characters and who and characters[who]
    local craft = type(entry) == "table" and type(entry.crafts) == "table" and entry.crafts[spell]
    return craft and C.readable(spell, craft) and craft or nil, now, spell
end

function BBB:DropCooldowns(key)
    local characters = C.characters(false)
    if characters ~= nil and type(characters[key]) == "table" then characters[key] = nil end
end

--- When this character can make the recipe again, or nil. A page asks this for every recipe it
--- lists, so the open window is read again only for one that is kept or was last seen cooling.
function BBB:CooldownEnd(recipeKey)
    local craft, now, spell = C.mine(recipeKey)
    if now == nil then return nil end
    local function ahead(at) return type(at) == "number" and at > now and at or nil end
    local at = ahead(craft and craft.ends)
    if at ~= nil then return at end
    local held = C.ask("CraftRecipeCooldown", spell, true)
    local seen = held
    if craft ~= nil or ahead(held) then seen = C.ask("CraftRecipeCooldown", spell) end
    -- The window says it is over, so drop the end taken from the cast too.
    if ahead(held) and not ahead(seen) then C.brief[spell] = nil end
    at = ahead(seen) or ahead(C.brief[spell])
    if at == nil and craft == nil and seen == nil then
        at = ahead((C.ask("ProfessionCooldowns", spell) or {})[spell])
    end
    return at
end

--- True only for a long cooldown that was read and is not running now.
function BBB:CooldownReady(recipeKey)
    return C.mine(recipeKey) ~= nil and self:CooldownEnd(recipeKey) == nil
end

-- ── The card ──
--   UI/AlertToast.lua takes `shared` and sets `wake`, `moved` and `hide` on it.

-- What has ended and was not said: a character's timer, its crafts and those due.
function C.ended(now)
    local out = {}
    for _, character in ipairs(C.list(now)) do
        for _, row in ipairs(character.resources or {}) do
            if row.ready and not row.told and row.ends and row.ends > 0 then
                out[#out + 1] = { character = character, line = row.line, resource = row }
            end
        end
        for _, timer in ipairs(character.timers) do
            for _, c in ipairs(timer) do
                if c.craft.ends > 0 and c.craft.ends <= now and not c.craft.told then
                    out[#out + 1] = { character = character, line = timer.line, crafts = timer, due = c }
                    break
                end
            end
        end
    end
    return out
end

-- One paint's price memo, or nil where the crafting quote is absent.
function C.memo()
    if not C.callable(BBB.CraftQuoteMemo) then return nil end
    return C.ask("CraftQuoteMemo", C.ask("CraftOverlayBasis"), nil, true)
end

-- Whether `count(itemId)` of each item one reagent slot takes covers a craft: its own and Retail's other
-- qualities together, or where each quality takes a count of its own, one of them alone.
function C.covers(reagent, count)
    local all, own = 0, type(reagent.tierQty) == "table" and reagent.tierQty or nil
    local takes = { reagent.itemId }
    for _, id in ipairs(reagent.alternatives or {}) do takes[#takes + 1] = id end
    for _, id in ipairs(takes) do
        local n = count(id)
        if own ~= nil and n >= (tonumber(own[id]) or reagent.need) then return true end
        all = all + n
    end
    return own == nil and all >= reagent.need
end

-- The Recipes tab's rows of what this character knows, held against `carried`, one reading of its bags,
-- and priced as it prices them, and one of its kept crafts that no window has listed here yet.
function C.recipes(carried)
    local memo, listed = C.memo(), {}
    if memo == nil or not C.callable(BBB.CraftBomRows) then return {} end
    local rows = C.ask("CraftBomRows", carried, memo) or {}
    for _, row in ipairs(rows) do listed[tonumber(row.spellId) or 0] = true end
    for spell in pairs((C.crafts(C.who()))) do
        if not listed[spell] and spell ~= C.SHAKER.spell then
            rows[#rows + 1] = C.ask("CraftUnlistedRow", "s:" .. spell, carried, memo)
        end
    end
    return rows
end

-- The locked item that stops this craft, or nil. The game chooses which stack it uses, so one
-- locked stack of a material or its substitute is enough.
function C.locked(row)
    for _, reagent in ipairs(row.reagents or {}) do
        if C.ask("CraftLockStops", reagent.itemKey) == true then return reagent.itemId end
        for _, other in ipairs(reagent.alternatives or {}) do
            if C.ask("CraftLockStops", "i:" .. other) == true then return other end
        end
    end
    return nil
end

-- The Recipes row names no missing tool while the profession is closed, because a station may stand
-- nearby. A carried tool can be checked anyway.
function C.tools(row, carried)
    local out = {}
    for _, need in ipairs(C.ask("CraftLacks", row.key, carried) or {}) do
        if not need.station then
            out[#out + 1] = { itemId = need.itemId, itemKey = "i:" .. need.itemId, need = 1, missing = 1 }
        end
    end
    return #out > 0 and { readable = true, short = #out, reagents = out } or nil
end

-- What stops the craft: `{ lockedItem }`, "bank" when the bank holds everything missing, or a row
-- that lists what is short. Nil when nothing does.
function C.missing(row, carried)
    if not row.readable then return nil end
    local locked = C.locked(row)
    if locked ~= nil then return { lockedItem = locked } end
    -- One still cooling makes none now, whatever the bags cover.
    local makes = row.cooling ~= nil and row.lacking == nil and row.covers or row.makes
    if (tonumber(makes) or 0) > 0 then return C.tools(row, carried) end
    local banked = false
    for _, reagent in ipairs(row.reagents or {}) do
        if (reagent.missing or 0) > 0 then
            local held = 0
            for _, place in ipairs(C.ask("CraftBomPrerequisites", reagent.itemKey, reagent.alternatives) or {}) do
                if place.kind == "withdraw" and type(place.location) == "string"
                    and place.location:find("bank", 1, true) then
                    held = held + (tonumber(place.qty) or 0)
                end
            end
            if held < reagent.missing then return row end
            banked = true
        end
    end
    return banked and row.lacking == nil and "bank" or row
end

-- The age of the oldest price behind the profit, and whether it has a date: a merchant's price has
-- none.
function C.age(row)
    local model = C.ask("CraftOverviewModel", { row })
    local figure = type(model) == "table" and model.oldest or nil
    if type(figure) ~= "table" then return nil end
    if type(figure.quote) ~= "table" then return model.ageText, figure.at ~= nil end
    return (C.ask("PriceAgeText", figure.quote, figure.basis == "market" and "market" or nil,
        true, true)), true
end

-- What can be made now comes first, then the greater profit.
function C.better(a, b)
    if (a.missing == nil) ~= (b.missing == nil) then return a.missing == nil end
    if a.profit ~= b.profit then
        if a.profit == nil or b.profit == nil then return a.profit ~= nil end
        return a.profit > b.profit
    end
    return C.before(a, b)
end

-- What a Salt Shaker lacks: the salt, as a row short of it, "bank" where that is where it lies, or nil.
function C.salt()
    local items, salt = rawget(_G, "C_Item"), C.SHAKER.salt
    if type(items) ~= "table" or C.whole(BBB.ClientCall(items.GetItemCount, salt), 0, 0) == nil then return nil end
    if C.whole(BBB.ClientCall(items.GetItemCount, salt, true), 1, C.ID_MAX) ~= nil then return "bank" end
    return { readable = true, short = 1, reagents = { { itemId = salt, itemKey = "i:" .. salt, need = 1,
        missing = 1 } } }
end

-- Of `crafts`, the one worth making among this character's Recipes `rows`, which `carried` was read
-- for: `{ spell, craft, row, missing, profit }`, or nil where none of them is among those.
function C.best(crafts, rows, carried)
    local wanted, best = {}, nil
    for _, c in ipairs(crafts) do wanted[c.spell] = c end
    for _, row in ipairs(rows) do
        local c = wanted[tonumber(row.spellId) or 0]
        if c ~= nil then
            local offer = { spell = c.spell, craft = c.craft, missing = C.missing(row, carried), row = row,
                profit = row.figures == true and tonumber(row.profit) or nil }
            if best == nil or C.better(offer, best) then best = offer end
        end
    end
    return best
end

-- Those of a timer's crafts that can be made again now.
function C.over(crafts, now)
    local out = {}
    for _, c in ipairs(crafts) do
        if c.craft.ends <= now then out[#out + 1] = c end
    end
    return out
end

-- The craft this character's card offers, of those its timer has ready: what it makes, its profit
-- with that profit's age, what the bags lack for it, and the profession whose window makes it.
function C.offer(card, crafts, now)
    card.missing, card.press, card.profit, card.age, card.dated = nil, nil, nil, nil, nil
    if crafts[1].spell == C.SHAKER.spell then
        card.missing = C.salt()
        return
    end
    local carried = C.ask("CraftCarried")
    local best = C.best(C.over(crafts, now), C.recipes(carried), carried)
    card.press = C.pageShown()
    if best == nil then return end
    card.spell, card.itemId, card.missing = best.spell, best.craft.item, best.missing
    card.profession = best.row.line or best.row.knownLine or card.line
    C.price(card, best.row)
end

-- False where the player hid the Crafting page.
function C.pageShown()
    local UI = BBB.UI
    return type(UI) == "table" and C.callable(BBB.ShowCraftRecipe)
        and not (C.callable(UI.SectionHidden) and UI.SectionHidden("crafting"))
end

-- A profit is shown only with its age.
function C.price(card, row)
    local profit = row.figures == true and tonumber(row.profit) or nil
    if profit ~= nil then card.age, card.dated = C.age(row) end
    card.profit = card.age ~= nil and profit or nil
end

function shared.shown()
    return C.on() and BBB:Preference("cooldowns") == true
end

--- This character's cards first, then by when they ended.
function shared.due()
    local now, out = C.now(), {}
    if now == nil or not shared.shown() then return out end
    for _, ended in ipairs(C.ended(now)) do
        local character, due = ended.character, ended.due
        local card = { key = character.key, line = ended.line, self = character.self,
            character = character.name, resource = ended.resource }
        if due then
            card.spell, card.itemId, card.ends = due.spell, due.craft.item, due.craft.ends
            if card.self then C.offer(card, ended.crafts, now) end
        else
            card.ends = ended.resource.ends
        end
        out[#out + 1] = card
    end
    table.sort(out, function(a, b)
        if a.self ~= b.self then return a.self end
        if a.ends ~= b.ends then return a.ends < b.ends end
        if a.key ~= b.key then return a.key < b.key end
        return a.line < b.line
    end)
    return out
end

--- Crafts on the same timer count as told too.
function shared.told(cards)
    local now = C.now()
    for _, card in ipairs(now ~= nil and cards or {}) do
        local crafts, entry = C.crafts(card.key)
        if resources then resources.told(entry, card.line, now) end
        for _, craft in pairs(crafts) do
            if craft.line == card.line and craft.ends <= now + C.SAME then craft.told = true end
        end
    end
    C.arm()
end

--- Whether a card's craft is still ready: one made or hidden since, or whose character was muted,
--- takes its card away.
function shared.holds(card)
    local crafts, entry = C.crafts(card.key)
    local craft, now = crafts[card.spell], C.now()
    if card.resource then
        if entry and not entry.muted and now then
            for _, row in ipairs(resources.rows(entry, now)) do
                if row.line == card.line and row.ready then return true end
            end
        end
        return false
    end
    return craft ~= nil and now ~= nil and craft.ends <= now and not craft.hidden and not entry.muted
end

--- Bring a card that waited up to date.
function shared.renew(card)
    local now = C.now()
    if now == nil or not card.self or card.resource then return end
    for _, character in ipairs(C.list(now)) do
        for _, timer in ipairs(character.key == card.key and character.timers or {}) do
            for _, c in ipairs(timer) do
                if c.spell == card.spell then return C.offer(card, timer, now) end
            end
        end
    end
end

--- For when a price source changed or closed.
function shared.refresh(card)
    if card.profit == nil then return end
    card.profit, card.age, card.dated = nil, nil, nil
    for _, row in ipairs(C.recipes(C.ask("CraftCarried"))) do
        if tonumber(row.spellId) == card.spell then C.price(card, row) end
    end
end

function shared.name(card, onArrive)
    if card.resource then return card.resource.name end
    return C.itemName(card.itemId, card.spell, onArrive)
end

--- What a card says in its press's place. Nil where nothing is lacking.
function shared.missing(card, onArrive)
    if card.resource then return card.resource.amount end
    if card.missing == "bank" then return BBB.LocaleLabel("COOLDOWN_CARD_BANK", "Materials in your bank") end
    return C.lacks(card.missing, onArrive)
end

-- What stops a craft (C.missing's answer but for "bank"), worded: the first item the bags lack, or with
-- `whole` all of them. `onArrive` runs once the client has that first name, which it rarely caches.
function C.lacks(row, onArrive, whole)
    if row == nil then return nil end
    if row.lockedItem ~= nil then
        local name = C.clientName(row.lockedItem, onArrive)
        if name == nil then return BBB.LocaleLabel("ITEM_LOCK_REASON", "Locked") end
        return BBB.FormatLabel("CRAFT_LOCKED_ITEM", "Locked: %s", name)
    end
    local first = row.lacking ~= nil and row.lacks[1].itemId or nil
    for i = #(row.reagents or {}), 1, -1 do
        if (row.reagents[i].missing or 0) > 0 then first = row.reagents[i].itemId end
    end
    if first ~= nil then C.clientName(first, onArrive) end
    return (C.ask("CraftBomShortText", row, not whole))
end

function shared.show(card)
    return card.press == true and C.ask("ShowCraftRecipe", "s:" .. card.spell) == true
end

function shared.stop()
    return C.ask("SetPreference", "cooldowns", false) == true
end

--- Whether login needs to do anything. The edition is not checked here because the client may name
--- it later.
function shared.awaits()
    if BBB.COOLDOWNS_ENABLED ~= true then return false end
    local items = rawget(_G, "C_Item")
    C.meets = C.meets or C.characters(false) ~= nil or next(C.ask("CraftKnownLines") or {}) ~= nil
        or C.booked()[1] ~= nil
        or (type(items) == "table"
            and C.whole(BBB.ClientCall(items.GetItemCount, C.SHAKER.item), 1, C.ID_MAX) ~= nil)
    return C.meets
end

function shared.login()
    local now, characters, who = C.now(), C.characters(false), C.who()
    if now == nil or not C.on() then return end
    if characters ~= nil and who ~= nil and type(characters[who]) == "table" then
        characters[who].at = now
    end
    C.forget()
    C.read(nil, now)
    if resources then resources.refresh(C, now) end
    C.shaker()
    C.takeHidden()
    -- Asks for item names early, so the tooltip has them.
    BBB:CooldownRows()
    C.wake()
    C.tell()
end

-- While the switch is off an end counts as told, so turning it on brings no old notes.
function C.wake()
    local now = C.now()
    if now == nil or not C.on() then return end
    C.stale = true
    if not shared.shown() then
        local spent = {}
        for _, ended in ipairs(C.ended(now)) do
            spent[#spent + 1] = { key = ended.character.key, line = ended.line }
        end
        shared.told(spent)
        return
    end
    if C.callable(shared.wake) then pcall(shared.wake) end
    C.arm()
end

-- One timer, for the next kept end, said by the card or only drawn by the tab. One that waits for it
-- already is left alone: a profession window is looked at every two seconds while its list moves.
function C.arm()
    local now, soonest = C.now(), nil
    if now == nil or not C.on() then return end
    for _, character in ipairs(C.list(now, true)) do
        for _, row in ipairs(character.resources or {}) do
            if row.ends and row.ends > now and (not soonest or row.ends < soonest) then soonest = row.ends end
        end
        for _, timer in ipairs(character.timers) do
            for _, c in ipairs(timer) do
                if c.craft.ends > now and (soonest == nil or c.craft.ends < soonest) then
                    soonest = c.craft.ends
                end
            end
        end
    end
    if soonest == C.armed then return end
    C.gen = C.gen + 1
    local gen = C.gen
    C.armed = soonest ~= nil and BBB.ClientAfter(math.min(soonest - now + 1, C.WAKE), function()
        if gen ~= C.gen then return end
        C.armed = nil
        if resources and C.now() then resources.refresh(C, C.now()) end
        C.wake()
        C.tell()
    end) and soonest or nil
end

do
    local UI = BBB.UI
    if type(UI) == "table" and C.callable(UI.BindAlertToast) then
        UI.BindAlertToast("cooldown", shared)
    end
end

-- ── Crafting's Cooldowns tab ────────────────────────────────────────────────
-- Every kept cooldown of every one of the player's characters of this side, handed to
-- UI/CooldownsFrame.lua at load: what it draws, and what its presses do.

local page = {}

--- Whether the tab stands, any craft being kept, and how many cooldowns are over on the characters
--- the player follows: those CooldownRows calls ready.
function page.state()
    local now, stands, over = C.now(), false, 0
    for _, character in ipairs(now ~= nil and C.on() and C.list(now, true) or {}) do
        for _, row in ipairs(character.resources or {}) do
            stands = true
            if row.ready and not character.quiet then over = over + 1 end
        end
        for _, timer in ipairs(character.timers) do
            stands = true
            if not character.quiet and timer[1].craft.ends <= now then over = over + 1 end
        end
    end
    return stands, over
end

-- Whether another character, by its whole `name`, holds what one craft of `row` takes, as its last
-- login left its bags, bank and mailbox, and when the oldest of those was read: true, false, or nil
-- where nothing says yet, the third answer true while the records are being read.
function C.heldBy(name, row)
    local oldest, unsaid, waits = nil, false, false
    local function count(id)
        local holders, known = C.ask("OwnHolders", id)
        if type(holders) ~= "table" or not known then
            unsaid, waits = true, waits or known == false
            return 0
        end
        local n = 0
        for _, held in ipairs(holders) do
            if held.character == name and held.place ~= "auctions" then
                n = n + held.count
                if held.at ~= nil and (oldest == nil or held.at < oldest) then oldest = held.at end
            end
        end
        return n
    end
    for _, reagent in ipairs(row.reagents) do
        local covered = C.covers(reagent, count)
        if unsaid then return nil, nil, waits end
        if not covered then return false end
    end
    return true, oldest
end

-- Whether the bags alone hold what one craft of `row` takes: a client may craft out of the bank too.
function C.bagged(row, carried)
    local function count(id) return carried.byId and carried.byId[id] or 0 end
    for _, reagent in ipairs(row.reagents or {}) do
        if not C.covers(reagent, count) then return false end
    end
    return true
end

-- What the character played has for the craft on `row`: where the materials lie, else what stops it,
-- short and whole.
function C.standing(out, row, missing, carried)
    if missing == "bank" or (missing == nil and row ~= nil and not C.bagged(row, carried)) then
        out.mats = "bank"
    elseif missing == nil then
        out.mats = "bags"
    else
        out.short, out.lacks = C.lacks(missing, page.arrived), C.lacks(missing, page.arrived, true)
    end
end

-- What a craft goes by among those of its `timer`: what it makes, or its recipe where another there makes
-- the same.
function C.called(c, timer)
    for _, other in ipairs(timer) do
        if other.spell ~= c.spell and other.craft.item == c.craft.item then
            local name = C.spellName(c.spell)
            if name ~= nil then return name end
        end
    end
    return C.itemName(c.craft.item, c.spell, page.arrived)
end

-- One row of the tab: a character's timer. A ready one of the character played is named by the craft its
-- card would offer, any other by the last made. `from` holds what one paint reads once.
function C.tabRow(character, timer, now, from)
    local over = timer[1].craft.ends <= now
    local pick, row, best = timer[1], nil, nil
    if character.self and pick.spell ~= C.SHAKER.spell then
        best = C.best(over and C.over(timer, now) or { pick }, from.rows(), from.carried)
        if best ~= nil then pick, row = best, best.row end
    elseif pick.spell ~= C.SHAKER.spell then
        row = C.ask("CraftUnlistedRow", "s:" .. pick.spell, nil, from.bought())
    end
    local out = { id = character.key .. "|" .. pick.spell, key = character.key, spell = pick.spell,
        self = character.self, character = character.name, muted = character.muted, quiet = character.quiet,
        seen = character.seen, itemId = pick.craft.item, itemName = C.called(pick, timer), ready = over,
        readyAt = timer[1].craft.ends > 0 and timer[1].craft.ends or nil,
        hides = pick.spell ~= C.SHAKER.spell, others = {} }
    out.opens = out.self and out.hides and C.pageShown()
    for _, c in ipairs(timer) do
        if c.spell ~= pick.spell then out.others[#out.others + 1] = C.called(c, timer) end
    end
    if row ~= nil and row.readable then out.priced = row.figures == true end
    if out.priced and tonumber(row.profit) ~= nil then
        out.profit = row.profit
        out.age, out.ageSaid = C.ask("CraftRowAgeText", row)
    end
    if out.self then
        if pick.spell == C.SHAKER.spell then
            C.standing(out, nil, C.salt(), from.carried)
        elseif best ~= nil and row.readable then
            C.standing(out, row, best.missing, from.carried)
        end
    elseif row ~= nil and character.whole ~= nil then
        local held, at, wait = C.heldBy(character.whole, row)
        out.held, out.heldAt, from.waits = held == true, at, from.waits or wait
    end
    return out
end

--- The tab's rows, the followed characters' first and each of the two ready first, then by when: `{ id,
--- key, spell, self, character, muted, quiet, seen, itemId, itemName, ready, readyAt, opens, hides,
--- others, priced, profit, age, ageSaid, mats, short, lacks, held, heldAt }`: `priced` whether any price
--- is held to reckon it with, nil where it asks for none; `mats` "bags" or "bank" where the character
--- played has what it takes, else `short` and `lacks` what stops it; `held` another character's having
--- all of it, by its last look at `heldAt`. Second, whether one is still to be read.
function page.rows(carried)
    local now, out = C.now(), {}
    if now == nil or not C.on() then return out, false end
    local rows, bought = nil, nil
    local from = { carried = type(carried) == "table" and carried or C.ask("CraftCarried") or {}, waits = false }
    function from.rows()
        rows = rows or C.recipes(from.carried)
        return rows
    end
    -- Another character's craft buys every material: what this one can make is not made for it.
    function from.bought()
        bought = bought or C.memo()
        if bought ~= nil then bought.make = false end
        return bought
    end
    for _, character in ipairs(C.list(now, true)) do
        for _, row in ipairs(character.resources or {}) do
            out[#out + 1] = { id = character.key .. "|" .. row.line, key = character.key,
                self = character.self, character = character.name, muted = character.muted, quiet = character.quiet,
                seen = character.seen, itemName = row.name, ready = row.ready, readyAt = row.ends,
                resource = row, others = {} }
        end
        for _, timer in ipairs(character.timers) do
            local row = C.tabRow(character, timer, now, from)
            if row.itemName ~= nil then out[#out + 1] = row end
        end
    end
    table.sort(out, function(a, b)
        if a.quiet ~= b.quiet then return b.quiet end
        return C.sooner(a, b)
    end)
    return out, from.waits
end

--- A click on a row of the character played: its recipe on our Recipes tab.
function page.open(row)
    return row.opens == true and C.ask("ShowCraftRecipe", "s:" .. row.spell) == true
end

--- Hide a row's craft as Recipes' own Hide does, on the character it is of: another's goes on that
--- character's list at its next login. Answers whether it is hidden, or false and why.
function page.hide(row)
    if row.self then
        local done, why = C.ask("HideCraftBomRecipe", "s:" .. row.spell)
        if done ~= true then return false, why end
        C.markHidden()
    else
        local craft = C.crafts(row.key)[row.spell]
        if craft == nil then return false end
        craft.hidden = C.ASKED
    end
    C.stale = true
    C.followed()
    return true
end

--- Mute the character of a row, or follow it again: no card, no count and no line on the minimap button
--- while it is muted. What ended meanwhile is not said late.
function page.mute(row, on)
    local crafts, entry = C.crafts(row.key)
    if entry == nil then return false end
    local now = C.now()
    entry.muted = on and true or nil
    if resources and not on and now then resources.told(entry, nil, now) end
    for _, craft in pairs(not on and now ~= nil and crafts or {}) do
        if craft.ends <= now then craft.told = true end
    end
    C.stale = true
    C.followed()
    return true
end

-- What is followed changed: a card that stands for it goes, and the next end is waited for anew.
function C.followed()
    if C.callable(shared.moved) then pcall(shared.moved) end
    C.arm()
    C.tell()
end

-- A name or a price the page waited for.
function page.arrived()
    if C.callable(C.moved) then C.moved() end
end

do
    local pane = rawget(BBB, "_cooldownsPane")
    BBB._cooldownsPane = nil
    if type(pane) == "table" and C.callable(BBB.RegisterCraftingPane) and BBB:RegisterCraftingPane(pane) then
        C.moved = pane.bind(page)
    end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

function C.clock()
    return tonumber(BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime"))))
end

-- The bags' cooldowns moved: the shaker's, read once they rest, and never in a login's first
-- seconds, whose bags may read empty. The professions named only after the world was entered, on a
-- login that had nothing to meet: it is met then. And the logout, where the other characters' copy
-- takes what is still to be read (it is instant in an inn) and the player's last Hide.
function C.heard(_, event)
    if event == "CURRENCY_DISPLAY_UPDATE" then
        if resources and C.on() and not C.currencyPending then
            C.currencyPending = BBB.ClientAfter(C.SETTLE, function()
                C.currencyPending = nil
                local now = C.now()
                if now and resources.refresh(C, now) then
                    if C.callable(shared.moved) then pcall(shared.moved) end
                    C.wake()
                    C.tell()
                end
            end)
        end
    elseif event == "PLAYER_LOGOUT" then
        if resources and C.on() and C.now() then resources.refresh(C, C.now(), true) end
        local casts = {}
        for spell in pairs(C.casts) do casts[#casts + 1] = spell end
        for _, spell in ipairs(casts) do C.cast(spell) end
        if C.shaking then C.shaker() end
        C.markHidden()
    elseif event == "PLAYER_ENTERING_WORLD" then
        C.entered = C.entered or C.clock()
    elseif event == "SKILL_LINES_CHANGED" then
        if C.entered ~= nil and not C.meets and C.booked()[1] ~= nil then
            C.meets = BBB.ClientAfter(C.LOGIN, shared.login)
        end
    elseif not C.shaking and C.entered ~= nil and (C.clock() or 0) - C.entered >= C.LOGIN then
        C.shaking = BBB.ClientAfter(C.SETTLE, function()
            C.shaking = false
            if C.shaker() then C.arm() end
            C.tell()
        end)
    end
end

do
    local create = rawget(_G, "CreateFrame")
    if C.callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and C.callable(frame.SetScript)
            and C.callable(frame.RegisterEvent) then
            frame:SetScript("OnEvent", function(...) pcall(C.heard, ...) end)
            if resources then pcall(frame.RegisterEvent, frame, "CURRENCY_DISPLAY_UPDATE") end
            for _, event in ipairs({ "BAG_UPDATE_COOLDOWN", "PLAYER_ENTERING_WORLD", "SKILL_LINES_CHANGED",
                "PLAYER_LOGOUT" }) do
                pcall(frame.RegisterEvent, frame, event)
            end
        end
    end
end

-- Only hides the card. Nil in `read` means the setting could not be read.
if C.callable(BBB.RegisterPreference) then
    BBB:RegisterPreference({
        id = "cooldowns", page = "sections", group = "alerts", kind = "toggle", default = true,
        offered = function() return C.on() end,
        read = function(self)
            local db = self.db
            local ok, section = pcall(function() return db.profile.alerts end)
            if not ok then return nil end
            if section == nil then return true end
            if type(section) ~= "table" then return nil end
            return section.cooldowns ~= false
        end,
        write = function(self, on)
            local db = self.db
            return (pcall(function()
                local section = db.profile.alerts
                if section == nil then
                    section = {}
                    db.profile.alerts = section
                end
                section.cooldowns = on and true or false
            end))
        end,
        apply = function(_, on)
            if not on and C.callable(shared.hide) then pcall(shared.hide) end
        end,
        label = function() return BBB.LocaleLabel("PREF_COOLDOWNS_LABEL", "Cooldowns") end,
        text = function()
            return BBB.LocaleLabel("PREF_COOLDOWNS", "Show a note when a craft's cooldown ends")
        end,
        hint = function()
            return BBB.LocaleLabel("PREF_COOLDOWNS_HINT",
                "For crafts that cool down for 20 hours or more, on all your characters.")
        end,
    })
end
