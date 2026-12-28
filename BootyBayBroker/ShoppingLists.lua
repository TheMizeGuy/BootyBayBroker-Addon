-- ShoppingLists.lua — the player's own shopping lists: data and API, no frames, no price
-- reads. UI/Shopping.lua merges them with the plan's buy tasks (two sources, two rows,
-- never summed); crafting, leveling and the crates add what is short (`ShoppingLocalAddItems`).
-- Account-wide at `db.global.shopping.lists`, created on first write (never through AceDB
-- defaults) and read by no helper; a list our own presses write is one character's (see "Whose
-- list it is"). Player-authored, so never evicted: a write past a
-- `SHOPPING_LOCAL_*` cap is refused with a sentence. Every read validates the off-disk
-- store and hides (never deletes) what it cannot parse. Every public call is total:
-- refusals return `nil, code, sentence`. Row keys are `L<listId>.<lineId>`, and
-- `H<second>-<n>` for a line held in memory alone.

local _, BBB = ...

local STORE_VERSION = 1
local BASES = { manual = true, market = true, buyout = true, synced = true }
-- Only the max price may be negative: older addons wrote large ones that way (see `decodeLine`).
local LINE_PATTERN = "^(%d+):(%d+):(%d+):(%-?%d+):(%a+):(%d+):(%d+):(%d+)$"
-- A line of gear also has the auction house's suffix. An older addon's pattern does not match nine
-- cells, so it hides the line and keeps it.
local LINE_PATTERN_SUFFIX = "^(%d+):(%d+):(%d+):(%-?%d+):(%a+):(%d+):(%d+):(%d+):(%d+)$"
local SUFFIX_MAX = 999999
local function validVersion(id, suffix, retailKey)
    if retailKey == nil then return true end
    return suffix == nil and BBB.RetailShopping ~= nil and BBB.RetailShopping.valid(id, retailKey)
end
-- Keeps a hand-edited "1e300" out of the arithmetic; exact in Lua's doubles.
local MAX_STORED_INT = 2 ^ 52

-- Not saved: it only tells the Shopping tab, within one session, that the lists changed.
local generation = 0

-- Told after every one of those writes (BBB:RegisterShoppingListsListener).
local listeners = {}

local function written()
    generation = generation + 1
    for i = 1, #listeners do pcall(listeners[i]) end
end

-- ── Caps, read at call time ─────────────────────────────────────────────────

-- Another addon can overwrite a field of `BBB`, so anything but a positive whole number means the
-- default.
local function cap(name, default)
    local value = BBB[name]
    if type(value) ~= "number" or value ~= value or value < 1 or value ~= math.floor(value)
        or value > MAX_STORED_INT then
        return default
    end
    return value
end

local function listsMax() return cap("SHOPPING_LOCAL_LISTS_MAX", 50) end
local function linesPerListMax() return cap("SHOPPING_LOCAL_LINES_PER_LIST_MAX", 150) end
local function linesTotalMax() return cap("SHOPPING_LOCAL_LINES_TOTAL_MAX", 1500) end
local function qtyMax() return cap("SHOPPING_LOCAL_MAX_QTY", 99999) end
local function nameMaxBytes() return cap("SHOPPING_LOCAL_NAME_MAX_BYTES", 48) end
-- The longest name a list of our presses' may have: a character's name before the press's own.
local PRESS_NAME_MAX = 160
local function moneyMax() return cap("LOCAL_MAX_MONEY_COPPER", 50000000000) end
-- AHWatch.lua sets the bound and loads on WoW Forever alone; elsewhere the default holds.
local function watchMax() return cap("AHW_MAX_LINES", 10) end

-- ── Refusals ────────────────────────────────────────────────────────────────

-- Each key stands beside its fallback, because the locale tests read them from this text.
local REFUSALS = {
    store_unreadable = function()
        return BBB.LocaleLabel("SHOP_LIST_REFUSE_STORE",
            "Your shopping lists could not be read, so nothing was changed. Type"
                .. " /reload, then try again.")
    end,
    -- `watch`: the player has Watch's list, which counts toward the cap though no picker shows it.
    lists_full = function(watch)
        if watch then
            return BBB.LocaleLabel("SHOP_LIST_REFUSE_LISTS_FULL_WATCH",
                "Your shopping lists and Watch's list together are the most this addon keeps."
                    .. " Delete one of your lists to make another.")
        end
        return BBB.FormatLabel("SHOP_LIST_REFUSE_LISTS_FULL",
            "You have %d shopping lists, the most this addon keeps. Delete one to make another.",
            listsMax())
    end,
    list_full = function()
        return BBB.FormatLabel("SHOP_LIST_REFUSE_LIST_FULL",
            "This list holds %d items, the most one list keeps. Start another list for the rest.",
            linesPerListMax())
    end,
    lines_full = function(watch)
        if watch then
            return BBB.FormatLabel("SHOP_LIST_REFUSE_LINES_FULL_WATCH",
                "Your lists and Watch's list hold %d items between them, the most this addon"
                    .. " keeps. Remove some to add more.", linesTotalMax())
        end
        return BBB.FormatLabel("SHOP_LIST_REFUSE_LINES_FULL",
            "Your lists hold %d items between them, the most this addon keeps. Remove some to add more.",
            linesTotalMax())
    end,
    name_invalid = function()
        return BBB.LocaleLabel("SHOP_LIST_REFUSE_NAME",
            "A list needs a name that is not too long and has no vertical bar in it.")
    end,
    name_taken = function()
        return BBB.LocaleLabel("SHOP_LIST_REFUSE_NAME_TAKEN",
            "You already have a list with that name.")
    end,
    list_missing = function()
        return BBB.LocaleLabel("SHOP_LIST_REFUSE_LIST_MISSING",
            "That list is gone; it may have been deleted.")
    end,
    line_missing = function()
        return BBB.LocaleLabel("SHOP_LIST_REFUSE_LINE_MISSING",
            "That item is no longer on the list.")
    end,
    item_invalid = function()
        return BBB.LocaleLabel("SHOP_LIST_REFUSE_ITEM",
            "That is not an item a shopping list can hold.")
    end,
    qty_invalid = function()
        return BBB.FormatLabel("SHOP_LIST_REFUSE_QTY",
            "Enter a quantity from 1 to %d.", qtyMax())
    end,
    cap_invalid = function()
        -- Without coin icons, which the panel's message line would strip. The editor's own hint has
        -- them.
        local most = BBB.FormatMoney and select(1, BBB:FormatMoney(moneyMax())) or ""
        return BBB.FormatLabel("SHOP_LIST_REFUSE_CAP",
            "Enter a max price above zero and no more than %s.", most or "")
    end,
    count_invalid = function()
        return BBB.LocaleLabel("SHOP_LIST_REFUSE_COUNT",
            "That purchase count could not be recorded.")
    end,
    watch_full = function()
        return BBB.LocaleLabel("SHOP_WATCH_MARK_FULL",
            "Watch takes at most 10 items. Remove one to add another.")
    end,
}

local function refuse(code, detail)
    local sentence
    local build = REFUSALS[code]
    if build then
        local ok, text = pcall(build, detail)
        if ok and type(text) == "string" then sentence = text end
    end
    return nil, code, sentence
end

-- ── Validation ──────────────────────────────────────────────────────────────

local function positiveInt(value, most)
    value = tonumber(value)
    if not value or value ~= value or value < 1 or value ~= math.floor(value) then
        return nil
    end
    if value > (most or MAX_STORED_INT) then return nil end
    return value
end

local function nonNegativeInt(value, most)
    value = tonumber(value)
    if not value or value ~= value or value < 0 or value ~= math.floor(value) then
        return nil
    end
    if value > (most or MAX_STORED_INT) then return nil end
    return value
end

-- A name cut in the middle of a letter would show as a box.
local function validUtf8(s)
    local i, n = 1, #s
    while i <= n do
        local c = s:byte(i)
        local len
        if c < 0x80 then
            len = 1
        elseif c >= 0xC2 and c <= 0xDF then
            len = 2
        elseif c >= 0xE0 and c <= 0xEF then
            len = 3
        elseif c >= 0xF0 and c <= 0xF4 then
            len = 4
        else
            return false
        end
        for k = 1, len - 1 do
            local cc = s:byte(i + k)
            if not cc or cc < 0x80 or cc > 0xBF then return false end
        end
        i = i + len
    end
    return true
end

-- A list name as the player typed it, trimmed, or nil. Refused rather than cut: a
-- control character, the `|` that opens every client escape, invalid UTF-8, or more
-- than SHOPPING_LOCAL_NAME_MAX_BYTES bytes (`most`, where given).
local function cleanName(name, most)
    if type(name) ~= "string" then return nil end
    name = name:match("^%s*(.-)%s*$")
    if name == "" or #name > (most or nameMaxBytes()) then return nil end
    if name:find("[%c|]") then return nil end
    if not validUtf8(name) then return nil end
    return name
end

-- Copper, false for no max price, nil when it is neither.
local function cleanCap(value)
    if value == false or value == 0 then return false end
    local copper = positiveInt(value, moneyMax())
    return copper
end

local function stamp()
    local now = BBB.ServerNow and BBB:ServerNow() or nil
    if type(now) ~= "number" or now ~= now or now <= 0 or now > MAX_STORED_INT then
        return 0
    end
    return math.floor(now)
end

-- ── The line codec ──────────────────────────────────────────────────────────
-- One packed string per line (one PUC 5.1 constant):
-- "<lineId>:<itemId>:<qty>:<cap>:<basis>:<setAt>:<bought>:<rev>". `basis` is manual,
-- market, buyout or synced; `bought` counts confirmed purchases; `rev` moves on every
-- player edit, so an armed purchase of an edited line stops. A version appends the house suffix
-- (WoW Forever) or the whole gear or pet key (Retail). No edit changes it.
-- A phrase on Watch's list, which names no item and is never bought out, is
-- "<lineId>:p:<cap>:<setAt>:<rev>:<phrase>": an older build reads no line there and keeps it.
local PHRASE_PATTERN = "^(%d+):p:(%d+):(%d+):(%d+):(.+)$"
-- The longest a phrase may be, in bytes.
BBB.SHOPPING_PHRASE_MAX_BYTES = BBB.SHOPPING_PHRASE_MAX_BYTES or 48

-- Never `%d`, which Lua 5.1 on Windows casts to 32 bits; a max price can be larger. `%.0f` writes
-- -0 as "-0", hence the 0.
local function intCell(value)
    value = tonumber(value) or 0
    if value == 0 then return "0" end
    return ("%.0f"):format(value)
end

local function encodeLine(line)
    if line.phrase ~= nil then
        return table.concat({ intCell(line.id), "p", intCell(line.capCopper), intCell(line.capSetAt),
            intCell(line.rev), line.phrase }, ":")
    end
    local raw = table.concat({ intCell(line.id), intCell(line.itemId), intCell(line.qty),
        intCell(line.capCopper), line.capBasis or "manual", intCell(line.capSetAt),
        intCell(line.bought), intCell(line.rev) }, ":")
    if line.retailKey ~= nil then return raw .. ":" .. line.retailKey end
    if line.suffix ~= nil then raw = raw .. ":" .. intCell(line.suffix) end
    return raw
end

-- A stored phrase as a line: one of itself, always wanted, under the max price the player typed.
local function decodePhrase(raw)
    local id, capCopper, setAt, rev, phrase = raw:match(PHRASE_PATTERN)
    id, capCopper = positiveInt(id), nonNegativeInt(capCopper, moneyMax())
    setAt, rev = nonNegativeInt(setAt), nonNegativeInt(rev)
    if not (id and capCopper and setAt and rev) or phrase:find("[|%c]") then return nil end
    local capped = capCopper > 0
    return { id = id, phrase = phrase, qty = 1, bought = 0, rev = rev, capBasis = "manual",
        capCopper = capped and capCopper or nil, capSetAt = capped and setAt > 0 and setAt or nil }
end

local function decodeLine(raw)
    if type(raw) ~= "string" then return nil end
    if raw:find(PHRASE_PATTERN) then return decodePhrase(raw) end
    local packed, retailKey = raw:match("^(.-):([gp]:[%d:]+)$")
    local id, itemId, qty, capCopper, basis, setAt, bought, rev = (packed or raw):match(LINE_PATTERN)
    local suffix
    if not id then
        id, itemId, qty, capCopper, basis, setAt, bought, rev, suffix =
            raw:match(LINE_PATTERN_SUFFIX)
        if id then
            suffix = nonNegativeInt(suffix, SUFFIX_MAX)
            if not suffix then return nil end
        end
    end
    if not id then return nil end
    -- An older addon's `%d` made this price negative; show the line without one.
    if capCopper:sub(1, 1) == "-" then capCopper = "0" end
    id, itemId = positiveInt(id), positiveInt(itemId)
    qty = positiveInt(qty, qtyMax())
    capCopper = nonNegativeInt(capCopper, moneyMax())
    setAt, bought, rev = nonNegativeInt(setAt), nonNegativeInt(bought), nonNegativeInt(rev)
    if not (id and itemId and qty and capCopper and setAt and bought and rev) then
        return nil
    end
    if not BASES[basis] or not validVersion(itemId, suffix, retailKey) then return nil end
    local line = {
        id = id, itemId = itemId, qty = qty, bought = bought, rev = rev,
        capBasis = basis, suffix = suffix, retailKey = retailKey,
    }
    if capCopper > 0 then
        line.capCopper = capCopper
        line.capSetAt = setAt > 0 and setAt or nil
    end
    return line
end

-- ── The store ───────────────────────────────────────────────────────────────

-- Never creates the table.
local function storedLists(self)
    local db = self.db
    local global = type(db) == "table" and db.global or nil
    if type(global) ~= "table" then return nil end
    local shopping = global.shopping
    if type(shopping) ~= "table" then return nil end
    local lists = shopping.lists
    if type(lists) ~= "table" then return nil end
    return lists
end

-- A store of an unknown shape is left alone: a newer addon may understand it.
local function writableLists(self)
    if type(self.GlobalTable) ~= "function" then return nil end
    local ok, shopping = pcall(self.GlobalTable, self, "shopping")
    if not ok or type(shopping) ~= "table" then return nil end
    local lists = shopping.lists
    if lists == nil then
        lists = { v = STORE_VERSION, nextList = 1, nextLine = 1, order = {}, byId = {} }
        shopping.lists = lists
    end
    if type(lists) ~= "table" or lists.v ~= STORE_VERSION then return nil end
    if type(lists.byId) ~= "table" then lists.byId = {} end
    if type(lists.order) ~= "table" then lists.order = {} end
    return lists
end

local function readableList(record)
    if type(record) ~= "table" then return nil end
    if type(record.name) ~= "string" or not cleanName(record.name, PRESS_NAME_MAX) then return nil end
    if type(record.lines) ~= "table" then return nil end
    return record
end

-- The player's order first, then any list that order misses.
local function orderedIds(lists)
    local ids, seen = {}, {}
    local byId = type(lists.byId) == "table" and lists.byId or {}
    if type(lists.order) == "table" then
        for _, id in ipairs(lists.order) do
            id = positiveInt(id)
            if id and not seen[id] and readableList(byId[id]) then
                seen[id] = true
                ids[#ids + 1] = id
            end
        end
    end
    local rest = {}
    for id in pairs(byId) do
        local n = positiveInt(id)
        if n and n == id and not seen[n] and readableList(byId[n]) then
            rest[#rest + 1] = n
        end
    end
    table.sort(rest)
    for _, id in ipairs(rest) do ids[#ids + 1] = id end
    return ids
end

-- Watch's list is an ordinary list with `watch = 1`, so an older addon still reads it. If several
-- have the mark, the lowest id counts.
local function watchListId(lists)
    local found
    local byId = type(lists.byId) == "table" and lists.byId or {}
    for id, record in pairs(byId) do
        local n = positiveInt(id)
        if n and n == id and (not found or n < found) and readableList(record)
            and record.watch == 1 then
            found = n
        end
    end
    return found
end

local function ordinaryIds(lists)
    local watchId = watchListId(lists)
    local ids = {}
    for _, id in ipairs(orderedIds(lists)) do
        if id ~= watchId then ids[#ids + 1] = id end
    end
    return ids
end

-- The sentence names Watch's list when there is one, since it takes a place the player does not
-- see.
local function refuseFull(code, lists)
    return refuse(code, watchListId(lists) ~= nil)
end

-- `index` is the line's place in the stored array. Of two lines with one id the first counts.
local function readableLines(record)
    local out, seen = {}, {}
    for index, raw in ipairs(record.lines) do
        local line = decodeLine(raw)
        -- A phrase is Watch's alone.
        if line and not seen[line.id] and (line.phrase == nil or record.watch == 1)
            and (line.retailKey == nil or record.watch ~= 1) then
            seen[line.id] = true
            line.index = index
            out[#out + 1] = line
        end
    end
    return out
end

-- Unreadable lines count too: the cap is on what is saved.
local function totalLines(lists)
    local n = 0
    if type(lists.byId) ~= "table" then return 0 end
    for _, record in pairs(lists.byId) do
        if type(record) == "table" and type(record.lines) == "table" then
            n = n + #record.lines
        end
    end
    return n
end

local function countLists(lists)
    return #orderedIds(lists)
end

-- Never an id in use, even if the saved counter is wrong.
local function nextId(lists, field, inUse)
    local n = positiveInt(lists[field]) or 1
    if n <= inUse then n = inUse + 1 end
    lists[field] = n + 1
    return n
end

local function largestListId(lists)
    local most = 0
    for id in pairs(lists.byId) do
        local n = positiveInt(id)
        if n and n > most then most = n end
    end
    return most
end

local function largestLineId(lists)
    local most = 0
    for _, record in pairs(lists.byId) do
        if type(record) == "table" and type(record.lines) == "table" then
            for _, raw in ipairs(record.lines) do
                local id = type(raw) == "string" and tonumber(raw:match("^(%d+):")) or nil
                if id and id > most then most = id end
            end
        end
    end
    return most
end

local function lineKey(listId, lineId)
    return ("L%d.%d"):format(listId, lineId)
end

local function parseKey(key)
    if type(key) ~= "string" then return nil end
    local listId, lineId = key:match("^L(%d+)%.(%d+)$")
    listId, lineId = positiveInt(listId), positiveInt(lineId)
    if not (listId and lineId) then return nil end
    return listId, lineId
end

local function nameTaken(lists, name, exceptId)
    local lowered = name:lower()
    for _, id in ipairs(ordinaryIds(lists)) do
        if id ~= exceptId and lists.byId[id].name:lower() == lowered then return true end
    end
    return false
end

-- Which feature made the list, or nil for a word this version does not know.
local ORIGINS = { deals = true }

local function originOf(record)
    local origin = type(record) == "table" and record.origin or nil
    if type(origin) == "string" and ORIGINS[origin] then return origin end
    return nil
end

-- Whose a line's max price is, on a list of `origin`: "manual" for one the player typed; "market", "buyout"
-- or "synced", the figure it was filled in from; "deal" for one the Market's Shop these wrote, which goes by
-- the market value or names no time, as a typed one always does. nil with no max price.
local function capFrom(line, origin)
    if line.capCopper == nil then return nil end
    if origin == "deals" and (line.capBasis == "market" or line.capSetAt == nil) then return "deal" end
    return line.capBasis or "manual"
end

--- The same of a line as the API hands it out: the one rule for every surface that names a max price's source
--- or goes by whether the player typed it.
function BBB:ShoppingCapFrom(line) return capFrom(line, line.origin) end
function BBB:ShoppingCapIsTyped(line) return capFrom(line, line.origin) == "manual" end

--- The version an item is searched and bought by at the auction house where a line or a task names `suffix` of it:
--- that one, else 0 for WoW Forever's gear with a single version, which our presses, the website and older builds
--- name by its item alone. nil: by the item alone.
function BBB:ShoppingHouseSuffix(itemId, suffix)
    if suffix ~= nil or type(self.ItemVersionKind) ~= "function" then return suffix end
    local ok, kind = pcall(self.ItemVersionKind, self, itemId)
    return ok and kind == "plain" and 0 or nil
end

-- ── Whose list it is ────────────────────────────────────────────────────────
--
-- A list one of our presses writes ("Crafting materials", "First Aid route", "Merchant's Favor") holds what
-- one character needs, so its record keeps that character's key (`who`) and the name the press goes by
-- (`press`). The first character whose press writes it keeps that name; where another's wrote a list of that
-- name, this one's goes by "Bankalt: First Aid route". Every other list is everybody's: `who` is absent, or
-- "" once the player renamed it.

-- The character playing, or nil while the game names none.
local function playing(self)
    local ok, key = pcall(self.KnownCharacterKey or self.GetCharacterKey, self)
    return ok and type(key) == "string" and key ~= "" and key or nil
end

local function ownerOf(record)
    local who = record.who
    return type(who) == "string" and who ~= "" and who or nil
end

local function sameCharacter(self, a, b)
    return a == b or (type(self.SameCharacter) == "function" and self:SameCharacter(a, b) == true)
end

-- Whether a press on another of the player's characters than `me` wrote the list.
local function anothers(self, record, me)
    local who = ownerOf(record)
    return who ~= nil and me ~= nil and not sameCharacter(self, who, me)
end

-- The list is `me`'s from now on, by the press that goes by `base`.
local function claim(record, me, base) record.who, record.press = me, base end

local function pressOf(record) return type(record.press) == "string" and record.press or record.name end

-- Whether two names of a list differ in capitals alone, whatever the language.
local function sameName(a, b) return BBB.FoldCase(a) == BBB.FoldCase(b) end

-- Whether a line stands on it that a press of the character playing wrote (Bought.lua's marks, its own).
local function markedHere(self, record)
    local ok, marks = pcall(self.BoughtLineMarks, self)
    if not ok or type(marks) ~= "table" or next(marks) == nil then return false end
    for _, line in ipairs(readableLines(record)) do
        if marks[line.id] ~= nil then return true end
    end
    return false
end

-- What the character `me` may be called before a list's name, the shortest first: as other surfaces call it,
-- its whole name, that with its realm (no surface shows a WoW Forever world's), and with a number.
local function callings(self, me)
    local realm, name = me:match("^[^/]*/([^/]*)/(.+)$")
    local out = {}
    if type(self.OwnCharacters) == "function" and type(self.CallOwnCharacters) == "function" then
        local characters = self:OwnCharacters()
        self:CallOwnCharacters(characters)
        out[1] = characters[1] ~= nil and characters[1].self and characters[1].called or nil
    end
    out[#out + 1] = name
    if type(self.CharacterSide) ~= "function" or not self:CharacterSide(me) then
        out[#out + 1] = name .. "-" .. realm
    end
    for n = 2, listsMax() do out[#out + 1] = name .. " " .. n end
    return out
end

-- The name of the list `me`'s press that goes by `base` writes.
local function pressName(self, base, me)
    local lists = storedLists(self)
    if not lists or lists.v ~= STORE_VERSION then return base end
    -- The names of the lists another character's presses wrote.
    local taken = {}
    for _, id in ipairs(ordinaryIds(lists)) do
        local record = lists.byId[id]
        if record.who == nil and sameName(record.name, base) and markedHere(self, record) then
            claim(record, me, base)
        end
        if anothers(self, record, me) then
            taken[BBB.FoldCase(record.name)] = true
        elseif ownerOf(record) ~= nil and sameName(pressOf(record), base) then
            return record.name
        end
    end
    if not taken[BBB.FoldCase(base)] then return base end
    for _, called in ipairs(callings(self, me)) do
        local name = cleanName(BBB.FormatLabel("SHOP_LIST_OF_CHARACTER", "%s: %s", called, base), PRESS_NAME_MAX)
        if name ~= nil and not taken[BBB.FoldCase(name)] then return name end
    end
    return base
end

-- What each press goes by here -> its list's name, once a write and a character.
local pressed = { names = {} }

--- The name of the list this character's press that goes by `base` ("Crafting materials") writes. Every press,
--- every sentence about such a list and every step that lowers one asks here.
function BBB:ShoppingPressList(base)
    if pressed.generation ~= generation or pressed.me == nil then
        pressed = { generation = generation, me = playing(self), names = {} }
    end
    local name = pressed.names[base]
    if name == nil then
        local ok, answer = false, nil
        if pressed.me ~= nil then ok, answer = pcall(pressName, self, base, pressed.me) end
        name = ok and answer or base
        pressed.names[base] = name
    end
    return name
end

-- Asks after every name a press of ours goes by, which claims each list of such a name that has this
-- character's marks and is nobody's yet (pressName). Answers whether the game named every profession.
local function askEveryPress(self)
    local whole = true
    for _, name in ipairs({ "CraftShopListName", "FavorListName" }) do
        if type(self[name]) == "function" then self[name](self) end
    end
    local routes = type(self.LevelingShopListName) == "function"
    for _, line in ipairs(routes and self:LevelingBookLines() or {}) do
        local profession = self:LevelingLineName(line)
        if profession ~= nil then self:LevelingShopListName(profession) else whole = false end
    end
    return whole
end

-- What the presses of the character playing put on list `id`, which is another character's now, goes to its own list
-- of that press: all a line still wants, at its max price. A line it had raised keeps what stood there before, and
-- one whose purchase is not confirmed yet waits for that. What stands on its own list already stays the player's or
-- the press's as it was. Where that list has no room for them nothing moves.
local function moveMine(self, id, record, marks)
    local waits, mine, rows, was = {}, {}, {}, {}
    for _, held in ipairs(type(self.AHBuyPending) == "function" and self:AHBuyPending() or {}) do
        waits[held.taskUid or 0] = true
    end
    for _, line in ipairs(readableLines(record)) do
        if marks[line.id] ~= nil and not self:BoughtLineWritten(line) then
            self:BoughtSetLineMark(line.id, nil, nil)
        elseif marks[line.id] ~= nil and not waits[lineKey(id, line.id)] then
            mine[#mine + 1], was[line.itemId] = line, marks[line.id]
            rows[#rows + 1] = line.bought < line.qty and { itemId = line.itemId, qty = line.qty - line.bought,
                capCopper = line.capCopper, basis = line.capBasis, capSetAt = line.capSetAt } or nil
        end
    end
    local name, theirs = self:ShoppingPressList(pressOf(record)), {}
    for _, list in ipairs(#rows > 0 and self:ShoppingLocalLists() or {}) do
        for _, line in ipairs(BBB.FoldCase(list.name) == BBB.FoldCase(name) and list.lines or {}) do
            if line.suffix == nil and line.retailKey == nil then theirs[line.itemId] = line.qty - self:BoughtOnLine(line) end
        end
    end
    local own = #rows > 0 and self:ShoppingLocalAddItems(name, rows, true)
    if own == nil then return end
    for _, line in ipairs(own and readableLines(storedLists(self).byId[own]) or {}) do
        local mark = line.suffix == nil and line.retailKey == nil and was[line.itemId] or nil
        if mark ~= nil then
            self:BoughtSetLineMark(line.id, line.itemId, line.rev, mark.wrote and line.qty, theirs[line.itemId] or 0)
        end
    end
    for _, line in ipairs(mine) do
        local key, had = lineKey(id, line.id), marks[line.id].had or 0
        if had > 0 then
            self:ShoppingLocalSetLine(key, { qty = math.max(had, line.bought) })
        else
            self:ShoppingLocalRemoveLine(key)
        end
        self:BoughtSetLineMark(line.id, nil, nil)
    end
end

local cameIn = false

--- As a character comes in, once a session: a list its presses wrote with a build that did not keep whose a
--- list is becomes its own, what they wrote on one that another character's press took meanwhile moves to its own
--- (moveMine), and none of its marks stays on one the player renamed.
function BBB:ShoppingClaimLists()
    local me, lists = playing(self), storedLists(self)
    if cameIn or me == nil then return end
    cameIn = true
    if not lists or lists.v ~= STORE_VERSION then return end
    local marks = self:BoughtLineMarks()
    if next(marks) == nil then return end
    local held, old = {}, false
    for _, id in ipairs(ordinaryIds(lists)) do
        local record = lists.byId[id]
        if markedHere(self, record) then
            held[#held + 1], old = id, old or record.who == nil
        end
    end
    local whole = old and askEveryPress(self)
    for _, id in ipairs(held) do
        local record = lists.byId[id]
        if record.who == nil and whole then claim(record, "", nil) end
        if anothers(self, record, me) then
            moveMine(self, id, record, marks)
        elseif record.who == "" then
            for _, line in ipairs(readableLines(record)) do
                if marks[line.id] ~= nil then self:BoughtSetLineMark(line.id, nil, nil) end
            end
        end
    end
end

if type(BBB.AddEventListener) == "function" and type(BBB.BoughtLineMarks) == "function" then
    pcall(BBB.AddEventListener, BBB, "PLAYER_ENTERING_WORLD", "ShoppingClaimLists")
end

-- A fresh copy, so that no caller can change the store. `watch` is absent unless true.
local function publicLine(listId, listName, line, watch, origin)
    local remaining = line.qty - line.bought
    if remaining < 0 then remaining = 0 end
    return {
        origin = origin,
        key = lineKey(listId, line.id),
        listId = listId,
        listName = listName,
        watch = watch or nil,
        id = line.id,
        itemId = line.itemId,
        qty = line.qty,
        bought = line.bought,
        remaining = remaining,
        capCopper = line.capCopper,
        capBasis = line.capBasis,
        capSetAt = line.capSetAt,
        rev = line.rev,
        suffix = line.suffix, retailKey = line.retailKey,
        phrase = line.phrase,
    }
end

local function touched(record)
    record.up = stamp()
    written()
end

local function guarded(fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return refuse("store_unreadable") end
    return a, b, c
end

-- ── Lines held in memory ────────────────────────────────────────────────────
--
-- What the auction house's Deals and Upgrades tabs offer (UI/HouseFeeds.lua): the purchase lane
-- checks and books such a line as it does one of a list, and it is on none. Nothing of it is
-- saved, no list read answers it and no listener of the lists hears of it. Its key carries the
-- second it was made, so a purchase left unconfirmed over a /reload names no later session's line,
-- and its version (`H<second>-<n>-<suffix>`), so that purchase says which one it was of.
local memory = { lines = {}, count = 0, seq = 0, generation = 0, MAX = 1000 }

local function heldLine(key)
    local line = memory.lines[key]
    if line == nil then return nil end
    return {
        key = key, listId = 0, id = line.id, itemId = line.itemId, qty = line.qty,
        bought = line.bought, remaining = math.max(0, line.qty - line.bought),
        capCopper = line.capCopper, capBasis = line.capCopper and "manual" or nil,
        rev = line.rev, suffix = line.suffix, retailKey = line.retailKey, origin = line.origin,
    }
end

--- Hold a line in memory: `{ itemId, qty, capCopper, suffix, origin, key }`, bought at each listing's
--- own price where `capCopper` is nil. `key`: the one an earlier session's line had whose purchase is
--- not confirmed yet, so the purchase stays this line's. Answers its key, or nil and the refusal.
function BBB:ShoppingHoldLine(fields)
    fields = type(fields) == "table" and fields or {}
    local itemId, qty = positiveInt(fields.itemId), positiveInt(fields.qty, qtyMax())
    local copper, suffix = positiveInt(fields.capCopper, moneyMax()), nonNegativeInt(fields.suffix, SUFFIX_MAX)
    -- A version that does not read is no item: without it the line would buy any version.
    local retailKey = fields.retailKey
    if itemId == nil or (fields.suffix ~= nil and suffix == nil)
        or not validVersion(itemId, suffix, retailKey) then return refuse("item_invalid") end
    if qty == nil then return refuse("qty_invalid") end
    if fields.capCopper ~= nil and copper == nil then return refuse("cap_invalid") end
    if memory.count >= memory.MAX then return refuse("list_full") end
    memory.seq, memory.count, memory.generation = memory.seq + 1, memory.count + 1, memory.generation + 1
    local key = type(fields.key) == "string" and fields.key:match("^H%d+%-%d+%-?%d*$") or nil
    if retailKey ~= nil then
        key = type(fields.key) == "string" and fields.key:match("^H%d+%-%d+%-" .. retailKey .. "$") or nil
    end
    if key == nil or memory.lines[key] ~= nil then
        local version = retailKey or suffix
        key = ("H%d-%d%s"):format(stamp(), memory.seq, version ~= nil and "-" .. version or "")
    end
    memory.lines[key] = { id = memory.seq, itemId = itemId, qty = qty, bought = 0, rev = 1,
        capCopper = copper, suffix = suffix, retailKey = retailKey,
        origin = ORIGINS[fields.origin] and fields.origin or nil }
    return key
end

--- A held line's quantity and max price as they are now (`capCopper` nil for none). Its revision
--- moves only where one of them does, and a press armed over the old ones stops. Whether it moved.
function BBB:ShoppingHeldTerms(key, qty, capCopper)
    local line = memory.lines[key]
    qty = positiveInt(qty, qtyMax())
    local copper = positiveInt(capCopper, moneyMax())
    if line == nil or qty == nil or (capCopper ~= nil and copper == nil) then return false end
    if line.qty == qty and line.capCopper == copper then return false end
    line.qty, line.capCopper, line.rev = qty, copper, line.rev + 1
    memory.generation = memory.generation + 1
    return true
end

--- Let go of a held line.
function BBB:ShoppingHeldRelease(key)
    if memory.lines[key] == nil then return false end
    memory.lines[key], memory.count, memory.generation = nil, memory.count - 1, memory.generation + 1
    return true
end

--- A counter every change of a held line bumps, as ShoppingLocalGeneration does for the lists'.
function BBB:ShoppingHeldGeneration()
    return memory.generation
end

-- ── Reads ───────────────────────────────────────────────────────────────────

-- EACH AUCTION HOUSE HAS A DEALS LIST OF ITS OWN, whose record keeps the house (`house`): a deal's max price says
-- nothing at another one. A list that keeps none is taken by the first house whose Shop these writes it. On WoW
-- Forever one side's characters share a house and stand under several realm names, so the side names it there.
local function houseHere(self)
    local side
    if type(self.CharacterSide) == "function" then
        side = select(2, self:CharacterSide(playing(self), self:GetUploadFaction()))
    end
    return side or type(self.KnownRealmKey) == "function" and self:KnownRealmKey() or nil
end

-- Whether a list holds the deals of another house than `house`.
local function elsewhere(record, house)
    return originOf(record) == "deals" and record.house ~= nil and house ~= nil and record.house ~= house
end

local function dealsListId(self, lists)
    local house, spare = houseHere(self), nil
    for _, id in ipairs(ordinaryIds(lists)) do
        local record = lists.byId[id]
        if originOf(record) == "deals" and not elsewhere(record, house) then
            if record.house ~= nil then return id end
            spare = spare or id
        end
    end
    return spare
end

local function listEntry(id, record, watch, others)
    local origin = originOf(record)
    local entry = {
        id = id, name = record.name, origin = origin, others = others or nil,
        createdAt = nonNegativeInt(record.at), updatedAt = nonNegativeInt(record.up),
        lines = {},
    }
    for _, line in ipairs(readableLines(record)) do
        entry.lines[#entry.lines + 1] = publicLine(id, record.name, line, watch, origin)
    end
    return entry
end

--- Every readable list of the player's own, in the player's order, as fresh copies:
--- `{ id, name, origin, others, createdAt, updatedAt, lines = { line, ... } }`, each line
--- `{ key, listId, listName, id, itemId, qty, bought, remaining, capCopper,
--- capBasis, capSetAt, rev, suffix, watch, origin }`; `origin` "deals" marks a list the
--- Market's Shop these made (ShoppingLocalAddDeals), and `others` one a press on another of the
--- player's characters wrote, for that one's need, or the deals of another auction house. An empty
--- array when there are none. Watch's list is never in it (ShoppingLocalWatchList reads that one),
--- so no line here has `watch`; a line of gear carries `suffix`.
function BBB:ShoppingLocalLists()
    local ok, result = pcall(function()
        local out = {}
        local lists = storedLists(self)
        if not lists or lists.v ~= STORE_VERSION then return out end
        local me, house = playing(self), houseHere(self)
        for _, id in ipairs(ordinaryIds(lists)) do
            local record = lists.byId[id]
            out[#out + 1] = listEntry(id, record, false, anothers(self, record, me) or elsewhere(record, house))
        end
        return out
    end)
    if not ok or type(result) ~= "table" then return {} end
    return result
end

--- The deals list that Shop these fills here (dealsListId), in that shape, or nil.
function BBB:ShoppingLocalDealsList()
    local ok, result = pcall(function()
        local lists = storedLists(self)
        local id = lists and lists.v == STORE_VERSION and dealsListId(self, lists) or nil
        return id and listEntry(id, lists.byId[id], false) or nil
    end)
    return ok and result or nil
end

--- Watch's list in the same shape, or nil when there is none yet. Its lines work with every line
--- call below.
function BBB:ShoppingLocalWatchList()
    local ok, result = pcall(function()
        local lists = storedLists(self)
        if not lists or lists.v ~= STORE_VERSION then return nil end
        local id = watchListId(lists)
        if not id then return nil end
        return listEntry(id, lists.byId[id], true)
    end)
    if not ok or type(result) ~= "table" then return nil end
    return result
end

--- One line by its row key, of a list or held in memory, as a fresh copy, or nil.
function BBB:ShoppingLocalLine(key)
    if type(key) == "string" and memory.lines[key] ~= nil then return heldLine(key) end
    local listId, lineId = parseKey(key)
    if not listId then return nil end
    local ok, result = pcall(function()
        local lists = storedLists(self)
        if not lists or lists.v ~= STORE_VERSION then return nil end
        local record = readableList(lists.byId and lists.byId[listId])
        if not record then return nil end
        local watch = listId == watchListId(lists)
        for _, line in ipairs(readableLines(record)) do
            if line.id == lineId then
                return publicLine(listId, record.name, line, watch, originOf(record))
            end
        end
        return nil
    end)
    if not ok then return nil end
    return result
end

function BBB:ShoppingLocalGeneration()
    return generation
end

--- Call `fn()` with nothing after every successful write, each pcall'd: a batch of writes calls it
--- as often. Answers true once registered.
function BBB:RegisterShoppingListsListener(fn)
    if type(fn) ~= "function" then return false end
    listeners[#listeners + 1] = fn
    return true
end

--- Lets the editor check a max price before it saves, so that a refused figure stays in the box.
function BBB:ShoppingLocalCheckCap(copper)
    if positiveInt(copper, moneyMax()) == nil then return refuse("cap_invalid") end
    return true
end

function BBB:ShoppingLocalCapCeiling()
    return moneyMax()
end

-- ── List writes ─────────────────────────────────────────────────────────────

function BBB:ShoppingLocalCreateList(name)
    return guarded(function()
        local clean = cleanName(name)
        if not clean then return refuse("name_invalid") end
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        if countLists(lists) >= listsMax() then return refuseFull("lists_full", lists) end
        if nameTaken(lists, clean) then return refuse("name_taken") end
        local id = nextId(lists, "nextList", largestListId(lists))
        local now = stamp()
        lists.byId[id] = { name = clean, at = now, up = now, lines = {} }
        lists.order[#lists.order + 1] = id
        written()
        return id
    end)
end

--- Rename a list. Under a name that differs in more than its capitals it is the player's own from then on,
--- whichever press of ours wrote it; answers true, and second whether it is.
function BBB:ShoppingLocalRenameList(listId, name)
    return guarded(function()
        listId = positiveInt(listId)
        local before = storedLists(self)
        local held = listId and before and readableList((before.byId or {})[listId]) or nil
        -- The name it has may be longer than one typed.
        local clean = cleanName(name, held ~= nil and #held.name or nil) or cleanName(name)
        local same = clean ~= nil and held ~= nil and sameName(clean, held.name)
        if not clean or (not same and #clean > nameMaxBytes()) then return refuse("name_invalid") end
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local record = listId and readableList(lists.byId[listId]) or nil
        if not record or listId == watchListId(lists) then return refuse("list_missing") end
        if nameTaken(lists, clean, listId) then return refuse("name_taken") end
        record.name = clean
        if not same then claim(record, "", nil) end
        touched(record)
        return true, not same
    end)
end

--- There is no undo, so the caller must ask the player first.
function BBB:ShoppingLocalDeleteList(listId)
    return guarded(function()
        listId = positiveInt(listId)
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        if not (listId and lists.byId[listId] ~= nil) or listId == watchListId(lists) then
            return refuse("list_missing")
        end
        lists.byId[listId] = nil
        for index = #lists.order, 1, -1 do
            if lists.order[index] == listId then table.remove(lists.order, index) end
        end
        written()
        return true
    end)
end

--- `position` counts only the player's own lists, 1 being the first; Watch's list stays last.
function BBB:ShoppingLocalMoveList(listId, position)
    return guarded(function()
        listId = positiveInt(listId)
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local watchId = watchListId(lists)
        if not (listId and readableList(lists.byId[listId])) or listId == watchId then
            return refuse("list_missing")
        end
        local order = {}
        for _, id in ipairs(ordinaryIds(lists)) do
            if id ~= listId then order[#order + 1] = id end
        end
        local at = positiveInt(position) or (#order + 1)
        if at > #order + 1 then at = #order + 1 end
        table.insert(order, at, listId)
        if watchId then order[#order + 1] = watchId end
        lists.order = order
        written()
        return true
    end)
end

-- ── Line writes ─────────────────────────────────────────────────────────────

-- An item already on the list gets the quantity added and, if one is given, the new max price.
-- Lines are the same when item and version are, and no suffix counts as 0.
local function addOne(lists, listId, record, itemId, qty, capCopper, basis, setAt, suffix, retailKey)
    for _, line in ipairs(readableLines(record)) do
        if line.itemId == itemId and line.retailKey == retailKey and (line.suffix or 0) == (suffix or 0) then
            local raised = line.qty + qty
            if raised > qtyMax() then return refuse("qty_invalid") end
            line.qty = raised
            if capCopper then
                line.capCopper, line.capBasis, line.capSetAt = capCopper, basis,
                    setAt or stamp()
            end
            line.rev = line.rev + 1
            record.lines[line.index] = encodeLine(line)
            return lineKey(listId, line.id)
        end
    end
    if #record.lines >= linesPerListMax() then return refuse("list_full") end
    if totalLines(lists) >= linesTotalMax() then return refuseFull("lines_full", lists) end
    local line = {
        id = nextId(lists, "nextLine", largestLineId(lists)),
        itemId = itemId, qty = qty, bought = 0, rev = 0,
        capBasis = basis or "manual", suffix = suffix, retailKey = retailKey,
    }
    if capCopper then line.capCopper, line.capSetAt = capCopper, setAt or stamp() end
    record.lines[#record.lines + 1] = encodeLine(line)
    return lineKey(listId, line.id)
end

-- `setAt` is when the max price was read; one in the future is refused.
local function addArguments(itemId, qty, capCopper, basis, setAt)
    itemId = positiveInt(itemId)
    if not itemId then return refuse("item_invalid") end
    qty = positiveInt(qty == nil and 1 or qty, qtyMax())
    if not qty then return refuse("qty_invalid") end
    local cleanCapCopper = false
    if capCopper ~= nil then
        cleanCapCopper = cleanCap(capCopper)
        if cleanCapCopper == nil then return refuse("cap_invalid") end
    end
    if basis == nil then basis = "manual" end
    if not BASES[basis] then return refuse("cap_invalid") end
    local stampAt = nil
    if setAt ~= nil then
        local now = stamp()
        stampAt = positiveInt(setAt)
        if not stampAt or (now > 0 and stampAt > now) then return refuse("cap_invalid") end
    end
    return itemId, qty, cleanCapCopper or nil, basis, stampAt
end

--- `capCopper` is the most the player will pay for one, or nil. `basis` says where that figure came
--- from: "manual", "market" or "buyout". `suffix` is one version of a piece of gear, 0 for plain
--- gear. Answers the row key.
function BBB:ShoppingLocalAddItem(listId, itemId, qty, capCopper, basis, suffix, retailKey)
    return guarded(function()
        local id, count, capValue, basisValue = addArguments(itemId, qty, capCopper, basis)
        if not id then return nil, count, capValue end
        if not validVersion(id, suffix, retailKey) then return refuse("item_invalid") end
        if suffix ~= nil then
            suffix = type(suffix) == "number" and nonNegativeInt(suffix, SUFFIX_MAX) or nil
            if suffix == nil then return refuse("item_invalid") end
        end
        listId = positiveInt(listId)
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local record = listId and readableList(lists.byId[listId]) or nil
        if not record or listId == watchListId(lists) then return refuse("list_missing") end
        local key, code, sentence = addOne(lists, listId, record, id, count, capValue,
            basisValue, nil, suffix, retailKey)
        if not key then return nil, code, sentence end
        touched(record)
        return key
    end)
end

-- The one line an item and version share (addOne's rule).
local function sameLine(itemId, suffix, retailKey) return retailKey or itemId .. ":" .. (suffix or 0) end

--- Add several items to the list named `listName`, creating it when absent (the crafting
--- queue's "shop for what is short", a pasted list). `rows`: `{ itemId, qty, capCopper?, basis?,
--- capSetAt?, suffix?, retailKey? }`. `press`: one of our presses writes it, under the name ShoppingPressList gave it, and
--- the list is this character's from then on. All or nothing: a refused add leaves the list as it was.
--- Answers the list id and how many rows were added.
function BBB:ShoppingLocalAddItems(listName, rows, press)
    return guarded(function()
        local clean = cleanName(listName, PRESS_NAME_MAX)
        if not clean then return refuse("name_invalid") end
        if type(rows) ~= "table" or #rows == 0 then return refuse("item_invalid") end
        local wanted, merged = {}, {}
        for _, row in ipairs(rows) do
            if type(row) ~= "table" then return refuse("item_invalid") end
            local id, count, capValue, basisValue, setAt =
                addArguments(row.itemId, row.qty, row.capCopper, row.basis, row.capSetAt)
            if not id then return nil, count, capValue end
            local suffix = row.suffix
            if not validVersion(id, suffix, row.retailKey) then return refuse("item_invalid") end
            if suffix ~= nil then
                suffix = type(suffix) == "number" and nonNegativeInt(suffix, SUFFIX_MAX) or nil
                if suffix == nil then return refuse("item_invalid") end
            end
            local same = merged[sameLine(id, suffix, row.retailKey)]
            if same then
                same.qty = same.qty + count
                if same.qty > qtyMax() then return refuse("qty_invalid") end
                if capValue then
                    same.capCopper, same.basis, same.setAt = capValue, basisValue, setAt
                end
            else
                same = { itemId = id, qty = count, capCopper = capValue, basis = basisValue,
                    setAt = setAt, suffix = suffix, retailKey = row.retailKey }
                merged[sameLine(id, suffix, row.retailKey)] = same
                wanted[#wanted + 1] = same
            end
        end
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local listId
        for _, id in ipairs(ordinaryIds(lists)) do
            if lists.byId[id].name:lower() == clean:lower() then
                listId = id
                break
            end
        end
        -- A list there is may have a longer name than one made here for the player.
        if not listId and not press and not cleanName(clean) then return refuse("name_invalid") end
        -- Check every cap before the first write.
        local record = listId and lists.byId[listId] or nil
        local present = {}
        if record then
            for _, line in ipairs(readableLines(record)) do
                local key = sameLine(line.itemId, line.suffix, line.retailKey)
                present[key] = present[key] or line
            end
        elseif countLists(lists) >= listsMax() then
            return refuseFull("lists_full", lists)
        end
        local fresh = 0
        for _, row in ipairs(wanted) do
            local line = present[sameLine(row.itemId, row.suffix, row.retailKey)]
            if line then
                if line.qty + row.qty > qtyMax() then return refuse("qty_invalid") end
            else
                fresh = fresh + 1
            end
        end
        local onList = record and #record.lines or 0
        if onList + fresh > linesPerListMax() then return refuse("list_full") end
        if totalLines(lists) + fresh > linesTotalMax() then
            return refuseFull("lines_full", lists)
        end
        if not record then
            listId = nextId(lists, "nextList", largestListId(lists))
            local now = stamp()
            record = { name = clean, at = now, up = now, lines = {} }
            lists.byId[listId] = record
            lists.order[#lists.order + 1] = listId
        end
        for _, row in ipairs(wanted) do
            addOne(lists, listId, record, row.itemId, row.qty, row.capCopper, row.basis,
                row.setAt, row.suffix, row.retailKey)
        end
        local me = press and playing(self) or nil
        if me ~= nil and not anothers(self, record, me) then
            local base = type(record.press) == "string" and record.press or clean
            for goesBy, name in pairs(pressed.names) do
                if sameName(name, clean) then base = goesBy end
            end
            claim(record, me, base)
        end
        touched(record)
        return listId, #wanted
    end)
end

-- The name a deals list is made with: the first free of "Deals", "Deals 2" and so on.
local function dealsListName(lists)
    local base = cleanName(type(BBB.LocaleLabel) == "function"
        and BBB.LocaleLabel("MARKET_DEALS_LIST_NAME", "Deals") or nil) or "Deals"
    if not nameTaken(lists, base) then return base end
    for n = 2, listsMax() do
        local numbered = cleanName(("%s %d"):format(base, n))
        if numbered and not nameTaken(lists, numbered) then return numbered end
    end
    return nil
end

-- Whether a deals line's max price is one a press of Deals wrote, or none.
local function dealsOwnCap(line) return (capFrom(line, "deals") or "deal") == "deal" end

-- Where the deals list's lines stand of which nothing is left to buy, bought or taken off as held, first to
-- last, less any whose purchase still waits for its mail; none where those cannot be read.
local function finishedDeals(self, listId, record)
    local waits, out = {}, {}
    local function left(line)
        local units = line.qty - line.bought
        if units <= 0 or type(self.ShoppingStockOffset) ~= "function" then return units end
        local ok, held = pcall(self.ShoppingStockOffset, self, lineKey(listId, line.id))
        return units - (ok and tonumber(held) or 0)
    end
    if type(self.AHBuyPending) == "function" then
        local ok, rows = pcall(self.AHBuyPending, self)
        if not ok or type(rows) ~= "table" then return out end
        for _, row in ipairs(rows) do
            if type(row.taskUid) == "string" then waits[row.taskUid] = true end
        end
    end
    for _, line in ipairs(readableLines(record)) do
        if left(line) <= 0 and not waits[lineKey(listId, line.id)] then
            out[#out + 1] = line.index
        end
    end
    return out
end

--- Puts the Market's picked deals on this auction house's deals list, or makes one. A max price the
--- player set is only ever lowered; one a press wrote also rises, but not on a line that buys fewer
--- units than the row, since a stack's price leaves each unit only its share of the minimum profit.
--- A single unit a press wrote becomes the row's quantity; any other quantity stands. A line with nothing
--- left to buy leaves first, or, bought in full, gets the row's quantity to buy again while its purchase
--- waits for its mail. All or nothing. Answers the list id, how many rows were handled and their lines' keys.
function BBB:ShoppingLocalAddDeals(rows)
    return guarded(function()
        if type(rows) ~= "table" or #rows == 0 then return refuse("item_invalid") end
        local wanted, byKey = {}, {}
        for _, row in ipairs(rows) do
            if type(row) ~= "table" then return refuse("item_invalid") end
            local id, count, capValue, basisValue, setAt =
                addArguments(row.itemId, row.qty, row.capCopper, row.basis, row.capSetAt)
            if not id then return nil, count, capValue end
            if not capValue then return refuse("cap_invalid") end
            local suffix = row.suffix
            if not validVersion(id, suffix, row.retailKey) then return refuse("item_invalid") end
            if suffix ~= nil then
                suffix = type(suffix) == "number" and nonNegativeInt(suffix, SUFFIX_MAX) or nil
                if suffix == nil then return refuse("item_invalid") end
            end
            local key = sameLine(id, suffix, row.retailKey)
            local entry = byKey[key]
            if entry == nil then
                entry = {}
                byKey[key] = entry
                wanted[#wanted + 1] = entry
            end
            entry.itemId, entry.qty, entry.capCopper, entry.basis = id, count, capValue, basisValue
            entry.setAt, entry.suffix, entry.retailKey = setAt, suffix, row.retailKey
        end
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local listId = dealsListId(self, lists)
        local record = listId and lists.byId[listId] or nil
        local done, present = record and finishedDeals(self, listId, record) or {}, {}
        if record then
            local leaving = {}
            for _, index in ipairs(done) do leaving[index] = true end
            for _, line in ipairs(readableLines(record)) do
                if not leaving[line.index] then
                    present[sameLine(line.itemId, line.suffix, line.retailKey)] = line
                end
            end
        elseif countLists(lists) >= listsMax() then
            return refuseFull("lists_full", lists)
        end
        local fresh = -#done
        for _, row in ipairs(wanted) do
            if present[sameLine(row.itemId, row.suffix, row.retailKey)] == nil then fresh = fresh + 1 end
        end
        if (record and #record.lines or 0) + fresh > linesPerListMax() then
            return refuse("list_full")
        end
        if totalLines(lists) + fresh > linesTotalMax() then return refuseFull("lines_full", lists) end
        for k = #done, 1, -1 do
            table.remove(record.lines, done[k])
            for _, line in pairs(present) do
                if line.index > done[k] then line.index = line.index - 1 end
            end
        end
        if not record then
            local name = dealsListName(lists)
            if not name then return refuse("name_taken") end
            listId = nextId(lists, "nextList", largestListId(lists))
            local now = stamp()
            record = { name = name, at = now, up = now, lines = {}, origin = "deals" }
            lists.byId[listId] = record
            lists.order[#lists.order + 1] = listId
        end
        record.house = record.house or houseHere(self)
        local keys = {}
        for at, row in ipairs(wanted) do
            local line = present[sameLine(row.itemId, row.suffix, row.retailKey)]
            local setAt = row.basis == "manual" and 0 or row.setAt or stamp()
            if line then
                local moved, own, qty = false, dealsOwnCap(line), line.qty
                if line.bought >= qty then
                    qty = math.min(qtyMax(), line.bought + row.qty)
                elseif own and qty == 1 then
                    qty = row.qty
                end
                if qty > line.qty then line.qty, moved = qty, true end
                if line.capCopper == nil or row.capCopper < line.capCopper
                    or (own and row.qty <= line.qty and row.capCopper ~= line.capCopper) then
                    line.capCopper = row.capCopper
                    line.capBasis, line.capSetAt = own and row.basis or "manual", own and setAt or stamp()
                    moved = true
                end
                if moved then
                    line.rev = line.rev + 1
                    record.lines[line.index] = encodeLine(line)
                end
                keys[at] = lineKey(listId, line.id)
            else
                keys[at] = addOne(lists, listId, record, row.itemId, row.qty, row.capCopper, row.basis,
                    setAt, row.suffix, row.retailKey)
            end
        end
        touched(record)
        return listId, #wanted, keys
    end)
end

-- Only an older addon shows this name, so a taken one is still better than none.
local function watchListName(lists)
    local base = cleanName(type(BBB.LocaleLabel) == "function"
        and BBB.LocaleLabel("SHOP_WATCH_LIST_NAME", "Watch") or nil) or "Watch"
    if not nameTaken(lists, base) then return base end
    for n = 2, 9 do
        local numbered = cleanName(("%s %d"):format(base, n))
        if numbered and not nameTaken(lists, numbered) then return numbered end
    end
    return base
end

local function addWatchLine(lists, listId, record, itemId, suffix)
    if #record.lines >= linesPerListMax() then return refuse("list_full") end
    if totalLines(lists) >= linesTotalMax() then return refuseFull("lines_full", lists) end
    local line = {
        id = nextId(lists, "nextLine", largestLineId(lists)),
        itemId = itemId, qty = 1, bought = 0, rev = 0, capBasis = "manual", suffix = suffix,
    }
    record.lines[#record.lines + 1] = encodeLine(line)
    return lineKey(listId, line.id)
end

-- Watch's list for one more line, made where there is none yet; or the refusal, with nothing made.
local function watchRecord(lists)
    local listId = watchListId(lists)
    local record = listId and lists.byId[listId] or nil
    if record and #record.lines >= watchMax() then return refuse("watch_full") end
    if not record and countLists(lists) >= listsMax() then return refuseFull("lists_full", lists) end
    if totalLines(lists) >= linesTotalMax() then return refuseFull("lines_full", lists) end
    if record then return listId, record end
    listId = nextId(lists, "nextList", largestListId(lists))
    local now = stamp()
    record = { name = watchListName(lists), at = now, up = now, lines = {}, watch = 1 }
    lists.byId[listId] = record
    lists.order[#lists.order + 1] = listId
    return listId, record
end

-- A phrase as it is kept: no bars, control bytes or quotes round it, one space between its words; nil
-- where that leaves no two characters, or more than the bound.
local function cleanPhrase(text)
    if type(text) ~= "string" then return nil end
    text = text:gsub("[|%c]", " "):gsub("%s+", " "):match("^[%s\"]*(.-)[%s\"]*$")
    local _, letters = text:gsub("[^\128-\191%s]", "")
    if letters < 2 or #text > (tonumber(BBB.SHOPPING_PHRASE_MAX_BYTES) or 48) then return nil end
    return text
end

-- As Watch compares them, where it is loaded (UI/WatchFinder.lua).
local function foldPhrase(text) return (BBB.WatchPhraseFold or BBB.FoldCase)(text) end

--- The phrase `text` is kept as on Watch's list, and the key of the line that holds it there already;
--- nil where it is none.
function BBB:ShoppingLocalWatchPhraseOf(text)
    local phrase = cleanPhrase(text)
    if phrase == nil then return nil end
    local list = self:ShoppingLocalWatchList()
    for _, line in ipairs(type(list) == "table" and list.lines or {}) do
        if line.phrase ~= nil and foldPhrase(line.phrase) == foldPhrase(phrase) then return phrase, line.key end
    end
    return phrase, nil
end

--- Put a phrase ("of the bear") on Watch's list as a line of its own, making the list on the first add:
--- no item, no quantity and no max price yet, which the player types. One the list holds already writes
--- nothing and answers its key and true. Answers the new line's key and false.
function BBB:ShoppingLocalWatchPhrase(text)
    return guarded(function()
        local phrase, held = self:ShoppingLocalWatchPhraseOf(text)
        if phrase == nil then return refuse("item_invalid") end
        if held ~= nil then return held, true end
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local listId, record, sentence = watchRecord(lists)
        if listId == nil then return nil, record, sentence end
        local line = { id = nextId(lists, "nextLine", largestLineId(lists)), phrase = phrase, rev = 0 }
        record.lines[#record.lines + 1] = encodeLine(line)
        touched(record)
        return lineKey(listId, line.id), false
    end)
end

--- Adds one of the item with no max price, making Watch's list first if needed. Here a suffix of 0
--- and no suffix are different entries. Answers the row key and whether it was already there.
function BBB:ShoppingLocalWatchAdd(itemId, suffix)
    return guarded(function()
        local id = positiveInt(itemId)
        if not id then return refuse("item_invalid") end
        if suffix ~= nil then
            suffix = type(suffix) == "number" and nonNegativeInt(suffix, SUFFIX_MAX) or nil
            if suffix == nil then return refuse("item_invalid") end
        end
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local held = watchListId(lists)
        for _, line in ipairs(held and readableLines(lists.byId[held]) or {}) do
            if line.itemId == id and line.suffix == suffix then return lineKey(held, line.id), true end
        end
        local listId, record, full = watchRecord(lists)
        if listId == nil then return nil, record, full end
        local key, code, sentence = addWatchLine(lists, listId, record, id, suffix)
        if not key then return nil, code, sentence end
        touched(record)
        return key, false
    end)
end

local function lineAt(self, key)
    local listId, lineId = parseKey(key)
    if not listId then return refuse("line_missing") end
    local lists = writableLists(self)
    if not lists then return refuse("store_unreadable") end
    local record = readableList(lists.byId[listId])
    if not record then return refuse("list_missing") end
    for _, line in ipairs(readableLines(record)) do
        if line.id == lineId then return record, line end
    end
    return refuse("line_missing")
end

--- `fields` may hold `qty`, `capCopper` (false removes the max price) and `basis`.
function BBB:ShoppingLocalSetLine(key, fields)
    return guarded(function()
        if type(fields) ~= "table" then return refuse("qty_invalid") end
        local record, line, sentence = lineAt(self, key)
        if not record then return nil, line, sentence end
        if fields.qty ~= nil then
            local qty = positiveInt(fields.qty, qtyMax())
            if not qty then return refuse("qty_invalid") end
            line.qty = qty
        end
        if fields.basis ~= nil and not BASES[fields.basis] then
            return refuse("cap_invalid")
        end
        if fields.capCopper ~= nil then
            local capValue = cleanCap(fields.capCopper)
            if capValue == nil then return refuse("cap_invalid") end
            if capValue then
                line.capCopper, line.capSetAt = capValue, stamp()
                line.capBasis = fields.basis or "manual"
                -- The market value names a flip's price on the deals list (capFrom), never one the player filled in.
                if line.capBasis == "market" and originOf(record) == "deals" then line.capBasis = "manual" end
            else
                line.capCopper, line.capSetAt = nil, nil
                line.capBasis = "manual"
            end
        elseif fields.basis ~= nil then
            line.capBasis = fields.basis
        end
        line.rev = line.rev + 1
        record.lines[line.index] = encodeLine(line)
        touched(record)
        return true
    end)
end

function BBB:ShoppingLocalRemoveLine(key)
    return guarded(function()
        local record, line, sentence = lineAt(self, key)
        if not record then return nil, line, sentence end
        table.remove(record.lines, line.index)
        touched(record)
        return true
    end)
end

--- Zero a line's bought count — the player's "Reset bought" press — or bring it to where `left` units are
--- still to buy. Bumps `rev`.
function BBB:ShoppingLocalResetBought(key, left)
    return guarded(function()
        local record, line, sentence = lineAt(self, key)
        if not record then return nil, line, sentence end
        line.bought = math.max(0, line.qty - (positiveInt(left) or line.qty))
        line.rev = line.rev + 1
        record.lines[line.index] = encodeLine(line)
        touched(record)
        return true
    end)
end

--- Only for purchases the game has confirmed. `rev` stays, so that a purchase already prepared from
--- this line still goes through. Answers true and how many are left to buy.
function BBB:ShoppingLocalRecordBought(key, count)
    return guarded(function()
        count = positiveInt(count, qtyMax())
        if not count then return refuse("count_invalid") end
        if type(key) == "string" and key:find("^H%d") then
            local kept = memory.lines[key]
            if kept ~= nil then
                kept.bought, memory.generation = kept.bought + count, memory.generation + 1
            end
            -- The tab hears of it with the line let go of too: the house had closed, or the mail of the won
            -- auction said it in a later session.
            if type(self.HouseFeedBought) == "function" then pcall(self.HouseFeedBought, self, key) end
            if kept == nil then return refuse("line_missing") end
            return true, math.max(0, kept.qty - kept.bought)
        end
        local record, line, sentence = lineAt(self, key)
        if not record then return nil, line, sentence end
        local bought = line.bought + count
        if bought > MAX_STORED_INT then return refuse("count_invalid") end
        line.bought = bought
        record.lines[line.index] = encodeLine(line)
        touched(record)
        local remaining = line.qty - bought
        return true, remaining > 0 and remaining or 0
    end)
end
