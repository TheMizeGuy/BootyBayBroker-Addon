-- Cooldowns.lua — crafts that cool down for 20 hours or more (a transmute, Mooncloth, the Salt
-- Shaker): when each of the player's characters may make them again. Retail and WoW Forever only.
--
--   BBB:CooldownRows() -> { { character, self, itemName, itemId, readyAt, ready }, ... }
--       a row a character and profession, the ready first, then the soonest
--   BBB:CooldownEnd(recipeKey) -> at      when this character may make a recipe again, on the
--                                         server clock: the one answer, whatever its length; nil
--                                         where it is not cooling or nothing says
--   BBB:CooldownReady(recipeKey) -> bool  a long cooldown read as not running
--   BBB:DropCooldowns(key)                a forgotten character's go
--   BBB:CooldownWindow(closed), BBB:CooldownCast(spellId)    Professions.lua's word that a
--                                         profession window changed, and of the player's cast
--
-- `db.global.craftCooldowns`: `{ v = 1, characters = { [<REGION>/<Realm>/<Name>] = { at, crafts =
-- { [spell] = craft } } } }`, a craft `{ line, item, long, ends, made, told, hidden, cast }`: its
-- profession, what it makes, its own cooldown in seconds, the end last read (0 where only ever
-- read as ready), the last cast, whether that end was said, whether the player hid the recipe,
-- and whether the end is reckoned from the cast, no reading having answered.

local _, BBB = ...

-- The kill switch, read at call time.
BBB.COOLDOWNS_ENABLED = BBB.COOLDOWNS_ENABLED ~= false

-- The store's bounds, file locals so AppData.lua cannot raise them: characters, and crafts a
-- character.
local MAX_CHARACTERS = 20
local MAX_CRAFTS = 16

-- The file's private functions and state, in one table. Two readings of one end differ by
-- less than SAME; a window or a cast is read SETTLE seconds after it speaks, LOOKS times at
-- most while its list is still walked, and a doubted reading is asked for AGAIN seconds later.
local C = { STORE = "craftCooldowns", VERSION = 1, LONG = 20 * 3600, UNSEEN = 14 * 86400,
    SAME = 60, SETTLE = 2, LOOKS = 5, AGAIN = 10, LOGIN = 8, WAKE = 6 * 3600, ID_MAX = 2 ^ 31 - 1,
    STAMP_MAX = 2 ^ 53 - 1, KEY_BYTES = 160, NAME_BYTES = 48,
    SHAKER = { item = 15846, spell = 19566, line = "165", skill = 165, long = 259200, salt = 8150 },
    GLOBAL = 1.5, gen = 0, looks = 0, shorts = {}, brief = {}, doubted = {}, casts = {} }

local shared = {}

function C.callable(value) return type(value) == "function" end

-- One of the addon's own calls, its first two answers; nil where it is absent or raised.
function C.ask(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, first, second = pcall(fn, BBB, ...)
    if ok then return first, second end
    return nil
end

-- A plain whole number from `lo` to `hi`, a part of one dropped, else nil.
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

-- This character's key, asked once a frame, or nil while the game names none.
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

-- ── The store ───────────────────────────────────────────────────────────────

-- The characters kept, made by the first write; nil where the file holds another shape.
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

-- Whether a kept craft is one this file wrote.
function C.readable(spell, craft)
    return type(craft) == "table" and type(craft.line) == "string"
        and C.whole(spell, 1, C.ID_MAX) == spell
        and C.whole(craft.item, 1, C.ID_MAX) == craft.item
        and C.whole(craft.long, 1, C.STAMP_MAX) == craft.long
        and C.whole(craft.ends, 0, C.STAMP_MAX) == craft.ends
        and (craft.made == nil or C.whole(craft.made, 0, C.STAMP_MAX) == craft.made)
end

-- The crafts kept for the character `key`, by spell, and its entry; empty for none.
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

-- This character's entry to write into, dated now. Past the cap the character seen longest
-- ago goes, never this one.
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

-- What a craft not kept yet is: its profession (the shipped book's line, else the window's name
-- it was walked under), what it makes and how long it cools. Nil where nothing says what it makes.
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

-- Keep that the craft `spell` ends at `ends`, 0 or a time past where it was read as ready.
-- An end already kept stands against a reading of the same one, so what was said of it stays
-- said; an end this reading made or moved that a short recipe of the same timer set (an hour's
-- transmute) is never said. Answers the kept craft, or nil where none could be.
function C.keep(spell, ends, now)
    local crafts, _, count = C.crafts(C.who())
    local craft, running, moved = crafts[spell], ends > now, false
    if craft == nil then
        craft = count < MAX_CRAFTS and C.describe(spell) or nil
        local entry = craft ~= nil and C.entry(now) or nil
        if entry == nil then return nil end
        craft.ends, moved = running and ends or 0, running
        entry.crafts[spell] = craft
    elseif running then
        moved = math.abs(craft.ends - ends) > C.SAME
        if moved then craft.ends, craft.told = ends, nil end
        craft.cast = nil
    elseif craft.ends > now and not craft.cast then
        C.doubt(spell)
    end
    if moved and ends <= (C.shorts[craft.line] or 0) then craft.told = true end
    return craft
end

-- Whether the player's own window that lists the craft is open: a shut one's "none", or one read
-- over another player's linked book, may be no answer.
function C.showing(spell)
    local _, line = C.ask("CraftLiveRow", "s:" .. spell)
    return line ~= nil and C.ask("CraftOpenLine") == line and C.ask("CraftForeignWindow") ~= true
end

-- A reading of none against an end still ahead: a client that has yet to load its cooldowns
-- answers that too, so it is believed only where the same is read a moment later, both under the
-- craft's own open window.
function C.doubt(spell)
    if C.doubted[spell] or not C.showing(spell) then return end
    C.doubted[spell] = BBB.ClientAfter(C.AGAIN, function()
        C.doubted[spell] = nil
        local now, craft = C.now(), C.crafts(C.who())[spell]
        if now ~= nil and craft ~= nil and craft.ends > now and not craft.cast and C.showing(spell)
            and C.ask("ProfessionCooldownSeconds", spell) == 0 then
            craft.ends, craft.told = now, true
            C.arm()
        end
    end) or nil
end

-- Which of this character's recipes the player hid, on each kept craft for the others to read.
function C.markHidden()
    local crafts = C.crafts(C.who())
    if next(crafts) == nil then return end
    local hidden = {}
    for _, key in ipairs(C.ask("CraftBomHidden") or {}) do hidden[key] = true end
    for spell, craft in pairs(crafts) do craft.hidden = hidden["s:" .. spell] end
end

-- Each of this character's crafts that `gone(spell)` names goes, and an entry left with none.
function C.drop(gone)
    local who = C.who()
    local crafts, entry = C.crafts(who)
    if entry == nil then return end
    for spell in pairs(crafts) do
        if gone(spell) then entry.crafts[spell] = nil end
    end
    if next(entry.crafts) == nil then C.characters(false)[who] = nil end
end

-- What this character no longer knows (a profession dropped) goes.
function C.forget()
    local known = {}
    for _, recipe in ipairs(C.ask("CraftKnownRecipes") or {}) do known[recipe.key] = true end
    if next(known) == nil then return end
    C.drop(function(spell) return spell ~= C.SHAKER.spell and not known["s:" .. spell] end)
end

-- ── Reading ─────────────────────────────────────────────────────────────────

-- When the craft `spell` ends by the client's own word now, its window open or shut; nil where it
-- says none runs or says nothing, which a shut window's answer cannot tell apart. No longer than a
-- global cooldown is that one.
function C.running(spell, now)
    local left = C.ask("ProfessionCooldownSeconds", spell)
    if type(left) ~= "number" or left <= C.GLOBAL then return nil end
    return math.floor(now + left)
end

-- Whether a craft kept for the profession `line` ends with `ends`: they share a timer.
function C.shares(kept, line, ends)
    for _, craft in pairs(kept) do
        if craft.line == line:sub(1, C.NAME_BYTES) and math.abs(craft.ends - ends) <= C.SAME then
            return true
        end
    end
    return false
end

-- What the client says of the recipes this character knows that cool down: those of the profession
-- `line`, as its window was walked, or all of them at a login (nil), with no window open, where a
-- cooldown running is the one answer. One never seen cooling is kept only where the shipped book
-- names it (WoW Forever's few), and elsewhere those on one timer take one place, the one made: a
-- Retail character knows dozens of old ones. Answers whether the walk has yet to read one of them.
function C.read(line, now)
    local kept, unread = C.crafts(C.who()), false
    for _, recipe in ipairs(C.ask("CraftKnownRecipes", line) or {}) do
        local spell, long, lineId = C.spellOf(recipe.key), nil, nil
        if spell ~= nil then long, lineId = C.ask("ProfessionCooldownLength", spell) end
        if spell ~= nil and ((long or 0) > 0 or kept[spell] ~= nil) then
            local ends
            if line ~= nil then ends = C.ask("CraftRecipeCooldown", spell) else ends = C.running(spell, now) end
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

-- The profession window walked last, read. Answers whether its walk has yet to read a recipe.
function C.look()
    local now, line = C.now(), C.ask("CraftLiveLine")
    if now == nil or type(line) ~= "string" then return false end
    local unread = C.read(line, now)
    C.forget()
    C.markHidden()
    if C.callable(shared.moved) then pcall(shared.moved) end
    C.arm()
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

--- A profession window opened, moved on or closed: what it says is read once its list has
--- settled, and at its close.
function BBB:CooldownWindow(closed)
    if not C.on() then return end
    if closed then
        C.look()
        return
    end
    C.looks = C.LOOKS
    C.lookSoon()
end

--- The player finished the cast of `spellId`, a profession's window open or shut. A spell that is
--- no craft of this character's is kept nowhere (C.describe).
function BBB:CooldownCast(spellId)
    local spell, at = C.whole(spellId, 1, C.ID_MAX), C.now()
    if spell == nil or at == nil or not C.on() then return end
    local long, lineId = self:ProfessionCooldownLength(spell)
    if long == 0 then return end
    if long ~= nil and long < C.LONG and lineId ~= nil then
        C.shorts[tostring(lineId)] = at + long + C.SAME
    end
    C.casts[spell] = { at = at, long = long, shipped = lineId ~= nil }
    BBB.ClientAfter(C.SETTLE, function() C.cast(spell) end)
end

-- A cast's own end, read a moment after it, or as the player leaves before that: the client's,
-- since a timer it shares may run longer than its own cooldown, and where nothing answers the
-- cast and the shipped length. A client's base cooldown reckons no end: a recipe may have a charge
-- left, and the daily reset ends others sooner. A recipe of no known length is long where the
-- reading says so.
function C.cast(spell)
    local cast, now = C.casts[spell], C.now()
    C.casts[spell] = nil
    if cast == nil or now == nil then return end
    local at, long, ends = cast.at, cast.long, C.running(spell, now)
    local read = ends ~= nil
    if not read then ends = cast.shipped and at + math.floor(long) or 0 end
    if ends > now and (long or ends - at + C.SAME) >= C.LONG then
        local craft = C.keep(spell, ends, now)
        if craft ~= nil then craft.made, craft.cast = at, not read or nil end
    elseif ends > now then
        C.brief[spell] = ends
    end
    C.look()
end

-- The character's own professions by skill line, or nil where the game has not said.
function C.skills()
    local own = C.ask("OwnCharacters")
    local me = type(own) == "table" and own[1] or nil
    return type(me) == "table" and type(me.skills) == "table" and me.skills or nil
end

-- The Salt Shaker, which no profession window shows: read off the one in the bags, and gone
-- from the list once neither they nor the bank hold one, or for a character without
-- Leatherworking, who cannot use it. A reading of none running never undoes an end still ahead,
-- and lists one never seen cooling on WoW Forever alone, as C.look does. Answers whether its end
-- moved.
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

-- The last made first, then the longest cooldown.
function C.before(a, b)
    local madeA, madeB = a.craft.made or 0, b.craft.made or 0
    if madeA ~= madeB then return madeA > madeB end
    if a.craft.long ~= b.craft.long then return a.craft.long > b.craft.long end
    return a.spell < b.spell
end

function C.firstName(name)
    return type(name) == "string" and (name:match("^(%S+)%s") or name) or nil
end

-- The player's characters of this side with a craft kept and not hidden, each seen in the last
-- two weeks: `{ key, self, name, lines = { [profession] = { { spell, craft }, ... } } }`, each
-- profession's crafts in `C.before`'s order. Two that share a first name go by their whole one.
function C.list(now)
    C.markHidden()
    local me, out, sharing = C.who(), {}, {}
    local own = C.ask("OwnCharacters")
    if type(own) ~= "table" then
        own = { { key = me, name = C.ask("GetPlayerName"), self = true } }
    end
    for _, c in ipairs(own) do
        local first = C.firstName(c.name)
        if first ~= nil then sharing[first] = (sharing[first] or 0) + 1 end
    end
    for _, c in ipairs(own) do
        local mine, first = c.self == true, C.firstName(c.name)
        local key = mine and me or c.key
        local crafts, entry = C.crafts(key)
        local seen = mine and now or entry ~= nil and math.max(
            C.whole(entry.at, 0, C.STAMP_MAX) or 0, C.whole(c.seenAt, 0, C.STAMP_MAX) or 0)
        if entry ~= nil and first ~= nil and now - seen <= C.UNSEEN then
            local lines = {}
            for spell, craft in pairs(crafts) do
                if not craft.hidden then
                    lines[craft.line] = lines[craft.line] or {}
                    table.insert(lines[craft.line], { spell = spell, craft = craft })
                end
            end
            for _, line in pairs(lines) do table.sort(line, C.before) end
            out[#out + 1] = { key = key, self = mine, lines = lines,
                name = BBB.SafeEcho(sharing[first] == 1 and first or c.name, C.NAME_BYTES) }
        end
    end
    return out
end

function C.arrived() end

-- The client's name for an item, or nil while it has none: then it is asked for, and `onArrive`
-- runs once it comes.
function C.clientName(item, onArrive)
    local UI = BBB.UI
    local name = type(UI) == "table" and C.callable(UI.ItemName)
        and UI.ItemName(item, onArrive or C.arrived) or nil
    return type(name) == "string" and name ~= "" and name or nil
end

-- The same, the cast's own name meanwhile.
function C.itemName(item, spell, onArrive)
    local name = C.clientName(item, onArrive)
    if name == nil then
        local spells = rawget(_G, "C_Spell")
        name = type(spells) == "table"
            and BBB.PlainValue(BBB.ClientCall(spells.GetSpellName, spell)) or nil
    end
    return type(name) == "string" and name ~= "" and BBB.SafeEcho(name, 2 * C.NAME_BYTES) or nil
end

-- The ready first, this character's before another's; then by when it ended or ends, one never
-- seen cooling last of the ready: a craft the player makes comes before one they never did.
function C.sooner(a, b)
    if a.ready ~= b.ready then return a.ready end
    if a.ready and a.self ~= b.self then return a.self end
    local atA, atB = a.readyAt or math.huge, b.readyAt or math.huge
    if atA ~= atB then return atA < atB end
    if a.character ~= b.character then return a.character < b.character end
    return a.itemName < b.itemName
end

--- What each of the player's characters of this side can make again and when: one row a
--- character and profession, since its crafts may share one timer, named by the last made.
--- `readyAt` is nil for a craft only ever read as ready.
function BBB:CooldownRows()
    local rows, now = {}, C.now()
    if now == nil or not C.on() then return rows end
    for _, character in ipairs(C.list(now)) do
        for _, line in pairs(character.lines) do
            local spell, craft = line[1].spell, line[1].craft
            local name = C.itemName(craft.item, spell)
            if name ~= nil then
                rows[#rows + 1] = { character = character.name, self = character.self,
                    itemName = name, itemId = craft.item, ready = craft.ends <= now,
                    readyAt = craft.ends > 0 and craft.ends or nil }
            end
        end
    end
    table.sort(rows, C.sooner)
    return rows
end

-- This character's kept craft for a recipe key (none with the list switched off), the time now
-- and the recipe's spell.
function C.mine(recipeKey)
    local spell, now = C.spellOf(recipeKey), C.now()
    if spell == nil or now == nil then return nil end
    local characters, who = C.characters(false), C.on() and C.who() or nil
    local entry = characters and who and characters[who]
    local craft = type(entry) == "table" and type(entry.crafts) == "table" and entry.crafts[spell]
    return craft and C.readable(spell, craft) and craft or nil, now, spell
end

--- The kept ends of a character the player forgot go (OwnCharacters.lua).
function BBB:DropCooldowns(key)
    local characters = C.characters(false)
    if characters ~= nil and type(characters[key]) == "table" then characters[key] = nil end
end

--- When this character may make the recipe again, or nil where it is not cooling or nothing says:
--- the end kept, else what this session read (CraftQueue.lua's `CraftRecipeCooldown`) or saw cast,
--- else, for a craft not kept, what the desktop app's record holds. A page asks after every recipe
--- it lists, so the open window is asked again only of one that is kept or was last read cooling.
function BBB:CooldownEnd(recipeKey)
    local craft, now, spell = C.mine(recipeKey)
    if now == nil then return nil end
    local function ahead(at) return type(at) == "number" and at > now and at or nil end
    local at = ahead(craft and craft.ends)
    if at ~= nil then return at end
    local held = C.ask("CraftRecipeCooldown", spell, true)
    local seen = held
    if craft ~= nil or ahead(held) then seen = C.ask("CraftRecipeCooldown", spell) end
    -- Over by the window's word: so is the end its cast left.
    if ahead(held) and not ahead(seen) then C.brief[spell] = nil end
    at = ahead(seen) or ahead(C.brief[spell])
    if at == nil and craft == nil and seen == nil then
        at = ahead((C.ask("ProfessionCooldowns", spell) or {})[spell])
    end
    return at
end

--- Whether the recipe's long cooldown was read and is not running now.
function BBB:CooldownReady(recipeKey)
    return C.mine(recipeKey) ~= nil and self:CooldownEnd(recipeKey) == nil
end

-- ── The card's seam ─────────────────────────────────────────────────────────
-- Handed to UI/AlertToast.lua at load, which sets `wake`, `moved` and `hide`.

-- What has ended and was not said: a character's profession, its crafts and those due.
function C.ended(now)
    local out = {}
    for _, character in ipairs(C.list(now)) do
        for line, crafts in pairs(character.lines) do
            for _, c in ipairs(crafts) do
                if c.craft.ends > 0 and c.craft.ends <= now and not c.craft.told then
                    out[#out + 1] = { character = character, line = line, crafts = crafts, due = c }
                    break
                end
            end
        end
    end
    return out
end

-- The Recipes tab's rows of what this character knows, priced as it prices them.
function C.recipes()
    if not C.callable(BBB.CraftBomRows) or not C.callable(BBB.CraftQuoteMemo) then return {} end
    local ok, rows = pcall(function()
        return BBB:CraftBomRows(nil, BBB:CraftQuoteMemo(C.ask("CraftOverlayBasis"), nil, true))
    end)
    return ok and type(rows) == "table" and rows or {}
end

-- The item the lock stops a craft of `row` at, or nil: the game picks the stack a craft drains, so
-- one locked stack of a material, or of another it takes in its place, is enough.
function C.locked(row)
    for _, reagent in ipairs(row.reagents or {}) do
        if C.ask("CraftLockStops", reagent.itemKey) == true then return reagent.itemId end
        for _, other in ipairs(reagent.alternatives or {}) do
            if C.ask("CraftLockStops", "i:" .. other) == true then return other end
        end
    end
    return nil
end

-- A row short of the tools a craft of `row` takes and this character neither carries nor wears, or
-- nil. A Recipes row whose materials are all here names no tool while the profession is shut, since
-- the station it lacks may stand near; a tool is carried or it is not.
function C.tools(row)
    local out = {}
    for _, need in ipairs(C.ask("CraftLacks", row.key, C.ask("CraftCarried")) or {}) do
        if not need.station then
            out[#out + 1] = { itemId = need.itemId, itemKey = "i:" .. need.itemId, need = 1, missing = 1 }
        end
    end
    return #out > 0 and { readable = true, short = #out, reagents = out } or nil
end

-- What keeps one craft of `row` from being made: `{ lockedItem }` where the item lock stops it,
-- "bank" where the bank holds all the bags lack and no tool is lacking beside, else a row whose
-- words say it (CraftBomShortText); nil where the bags cover it.
function C.missing(row)
    if not row.readable then return nil end
    local locked = C.locked(row)
    if locked ~= nil then return { lockedItem = locked } end
    if (tonumber(row.makes) or 0) > 0 then return C.tools(row) end
    local banked = false
    for _, reagent in ipairs(row.reagents or {}) do
        if (reagent.missing or 0) > 0 then
            local held = 0
            for _, place in ipairs(C.ask("CraftBomPrerequisites", reagent.itemKey) or {}) do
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

-- How old the oldest price behind a row's profit is, its source named where it is the
-- player's scan, another player's or a merchant's, and whether a day dates it: a merchant's list
-- price was read on none, so a sum of those alone names him, never an oldest price.
function C.age(row)
    local model = C.ask("CraftOverviewModel", { row })
    local figure = type(model) == "table" and model.oldest or nil
    if type(figure) ~= "table" then return nil end
    if type(figure.quote) ~= "table" then return model.ageText, figure.at ~= nil end
    return (C.ask("PriceAgeText", figure.quote, figure.basis == "market" and "market" or nil,
        true, true)), true
end

-- What can be made now goes before a dearer craft that cannot, then the greater profit, then
-- `C.before`'s order.
function C.better(a, b)
    if (a.missing == nil) ~= (b.missing == nil) then return a.missing == nil end
    if a.profit ~= b.profit then
        if a.profit == nil or b.profit == nil then return a.profit ~= nil end
        return a.profit > b.profit
    end
    return C.before(a, b)
end

-- The craft this character's card offers, of those its profession has ready: what it makes,
-- its profit with that profit's age, and what the bags lack for it.
function C.offer(card, crafts, now)
    card.missing, card.press, card.profit, card.age, card.dated = nil, nil, nil, nil, nil
    if crafts[1].spell == C.SHAKER.spell then
        local items, salt = rawget(_G, "C_Item"), C.SHAKER.salt
        if type(items) == "table" and C.whole(BBB.ClientCall(items.GetItemCount, salt), 0, 0) == 0 then
            card.missing = { readable = true, short = 1, reagents = { { itemId = salt,
                itemKey = "i:" .. salt, need = 1, missing = 1 } } }
        end
        return
    end
    local ready, best = {}, nil
    for _, c in ipairs(crafts) do
        if c.craft.ends <= now then ready[c.spell] = c end
    end
    for _, row in ipairs(C.recipes()) do
        local c = ready[tonumber(row.spellId) or 0]
        if c ~= nil then
            local offer = { spell = c.spell, craft = c.craft, missing = C.missing(row), row = row,
                profit = row.figures == true and tonumber(row.profit) or nil }
            if best == nil or C.better(offer, best) then best = offer end
        end
    end
    card.press = C.pageShown()
    if best == nil then return end
    card.spell, card.itemId, card.missing = best.spell, best.craft.item, best.missing
    C.price(card, best.row)
end

-- Whether the player's sidebar holds the page the press opens.
function C.pageShown()
    local UI = BBB.UI
    return type(UI) == "table" and C.callable(BBB.ShowCraftRecipe)
        and not (C.callable(UI.SectionHidden) and UI.SectionHidden("crafting"))
end

-- The profit of one craft on a card, only beside the age that dates it.
function C.price(card, row)
    local profit = row.figures == true and tonumber(row.profit) or nil
    if profit ~= nil then card.age, card.dated = C.age(row) end
    card.profit = card.age ~= nil and profit or nil
end

--- Whether a card may draw: the client, the kill switch and the player's switch.
function shared.shown()
    return C.on() and BBB:Preference("cooldowns") == true
end

--- The cards for what has ended and was not said, this character's first, then by when.
function shared.due()
    local now, out = C.now(), {}
    if now == nil or not shared.shown() then return out end
    for _, ended in ipairs(C.ended(now)) do
        local character, due = ended.character, ended.due
        local card = { key = character.key, line = ended.line, self = character.self,
            character = character.name, spell = due.spell, itemId = due.craft.item,
            ends = due.craft.ends }
        if card.self then C.offer(card, ended.crafts, now) end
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

--- The cards drawn: the ends they said, and those of the same timer, are never said again.
function shared.told(cards)
    local now = C.now()
    for _, card in ipairs(now ~= nil and cards or {}) do
        for _, craft in pairs((C.crafts(card.key))) do
            if craft.line == card.line and craft.ends <= now + C.SAME then craft.told = true end
        end
    end
    C.arm()
end

--- Whether a card's craft is still ready: one made, or hidden, since takes its card away.
function shared.holds(card)
    local craft, now = C.crafts(card.key)[card.spell], C.now()
    return craft ~= nil and now ~= nil and craft.ends <= now and not craft.hidden
end

--- A card that waited, as things stand now: which craft it offers, what the bags lack, its profit
--- and that profit's age.
function shared.renew(card)
    local now = C.now()
    if now == nil or not card.self then return end
    for _, character in ipairs(C.list(now)) do
        local crafts = character.key == card.key and character.lines[card.line] or nil
        if crafts ~= nil then C.offer(card, crafts, now) end
    end
end

--- A card's profit worked out again, a price source having moved or closed.
function shared.refresh(card)
    if card.profit == nil then return end
    card.profit, card.age, card.dated = nil, nil, nil
    for _, row in ipairs(C.recipes()) do
        if tonumber(row.spellId) == card.spell then C.price(card, row) end
    end
end

function shared.name(card, onArrive)
    return C.itemName(card.itemId, card.spell, onArrive)
end

--- What a card says in its press's place, worded as it is drawn: what the bags lack is mostly not
--- in the client's cache either, and `onArrive` runs once the name of the first of it, the one the
--- words give, is. Nil where nothing is lacking.
function shared.missing(card, onArrive)
    local row = card.missing
    if row == nil then return nil end
    if row == "bank" then return BBB.LocaleLabel("COOLDOWN_CARD_BANK", "Materials in your bank") end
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
    return (C.ask("CraftBomShortText", row, true))
end

--- The card's press: our Crafting page on the craft. Answers whether it is on screen.
function shared.show(card)
    return card.press == true and C.ask("ShowCraftRecipe", "s:" .. card.spell) == true
end

--- The card's other press: no more of them, the Settings switch off.
function shared.stop()
    return C.ask("SetPreference", "cooldowns", false) == true
end

--- Whether a login has an end to meet, a recipe's cooldown to ask for or a Salt Shaker to read.
--- The client may name its version after this is asked, so the version is left to the reading.
function shared.awaits()
    if BBB.COOLDOWNS_ENABLED ~= true then return false end
    local items = rawget(_G, "C_Item")
    return C.characters(false) ~= nil or next(C.ask("CraftKnownLines") or {}) ~= nil
        or (type(items) == "table"
            and C.whole(BBB.ClientCall(items.GetItemCount, C.SHAKER.item), 1, C.ID_MAX) ~= nil)
end

--- The character's kept ends met as it logs in, and its cooldowns asked for with no window open.
function shared.login()
    local now, characters, who = C.now(), C.characters(false), C.who()
    if now == nil or not C.on() then return end
    if characters ~= nil and who ~= nil and type(characters[who]) == "table" then
        characters[who].at = now
    end
    C.forget()
    C.read(nil, now)
    C.shaker()
    -- Names the hover draws are asked for before it does.
    BBB:CooldownRows()
    C.wake()
end

-- An end came: the card's word, or spent unsaid while the switch is off.
function C.wake()
    local now = C.now()
    if now == nil or not C.on() then return end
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

-- One timer, for the next kept end nobody was told of: the one that waits for it already is left
-- to, since a profession window is looked at every two seconds while its list moves.
function C.arm()
    local now, soonest = C.now(), nil
    if now == nil or not C.on() then return end
    for _, character in ipairs(C.list(now)) do
        for _, crafts in pairs(character.lines) do
            for _, c in ipairs(crafts) do
                if c.craft.ends > now and not c.craft.told
                    and (soonest == nil or c.craft.ends < soonest) then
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
        C.wake()
    end) and soonest or nil
end

do
    local UI = BBB.UI
    if type(UI) == "table" and C.callable(UI.BindAlertToast) then
        UI.BindAlertToast("cooldown", shared)
    end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

function C.clock()
    return tonumber(BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime"))))
end

-- The bags' cooldowns moved: the shaker's, read once they rest, and never in a login's first
-- seconds, whose bags may read empty. And the logout, where the other characters' copy takes what
-- is still to be read (it is instant in an inn) and the player's last Hide.
function C.heard(_, event)
    if event == "PLAYER_LOGOUT" then
        local casts = {}
        for spell in pairs(C.casts) do casts[#casts + 1] = spell end
        for _, spell in ipairs(casts) do C.cast(spell) end
        if C.shaking then C.shaker() end
        C.markHidden()
    elseif event == "PLAYER_ENTERING_WORLD" then
        C.entered = C.entered or C.clock()
    elseif not C.shaking and C.entered ~= nil and (C.clock() or 0) - C.entered >= C.LOGIN then
        C.shaking = BBB.ClientAfter(C.SETTLE, function()
            C.shaking = false
            if C.shaker() then C.arm() end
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
            for _, event in ipairs({ "BAG_UPDATE_COOLDOWN", "PLAYER_ENTERING_WORLD", "PLAYER_LOGOUT" }) do
                pcall(frame.RegisterEvent, frame, event)
            end
        end
    end
end

-- The card's display switch, beside the price alerts' under Settings' Alerts heading: it only
-- hides. Kept in the profile's `alerts` section, made on the first write; unset it reads on.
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
