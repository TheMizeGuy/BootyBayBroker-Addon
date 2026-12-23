-- ShoppingLists.lua — the player's own shopping lists: data and API, no frames, no price
-- reads. UI/Shopping.lua merges them with the plan's buy tasks (two sources, two rows,
-- never summed); crafting, leveling and the crates add what is short (`ShoppingLocalAddItems`).
-- Account-wide at `db.global.shopping.lists`, created on first write (never through AceDB
-- defaults) and read by no helper. Player-authored, so never evicted: a write past a
-- `SHOPPING_LOCAL_*` cap is refused with a sentence. Every read validates the off-disk
-- store and hides (never deletes) what it cannot parse. Every public call is total:
-- refusals return `nil, code, sentence`. Row keys are `L<listId>.<lineId>`.

local _, BBB = ...

local STORE_VERSION = 1
local BASES = { manual = true, market = true, buyout = true, synced = true }
-- The cap cell alone admits a sign: `decodeLine` reads an older build's wrapped cap.
local LINE_PATTERN = "^(%d+):(%d+):(%d+):(%-?%d+):(%a+):(%d+):(%d+):(%d+)$"
-- A line of gear: the eight cells and the auction house's suffix. An older build's pattern,
-- anchored after the eighth cell, never matches it, so that build hides the line and keeps it.
local LINE_PATTERN_SUFFIX = "^(%d+):(%d+):(%d+):(%-?%d+):(%a+):(%d+):(%d+):(%d+):(%d+)$"
local SUFFIX_MAX = 999999
-- Integer fields are held under this, so a hand-edited "1e300" never reaches the
-- arithmetic: comfortably past every cap and every epoch stamp, and inside 2^53.
local MAX_STORED_INT = 2 ^ 52

-- The session counter every successful write bumps. Not persisted: it drives the
-- shopping surface's row memo within one login, and a reload rebuilds that memo.
local generation = 0

-- ── Caps, read at call time ─────────────────────────────────────────────────

-- A positive integer cap from Constants.lua, or the shipped default when the field
-- is missing or poisoned (a namespace field another addon can overwrite).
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
local function moneyMax() return cap("LOCAL_MAX_MONEY_COPPER", 50000000000) end
-- AHWatch.lua sets the bound and loads on WoW Forever alone; elsewhere the default holds.
local function watchMax() return cap("AHW_MAX_LINES", 10) end

-- ── Refusals ────────────────────────────────────────────────────────────────

-- Every refusal's sentence, resolved at call time: a literal key beside its literal
-- fallback, the shape the locale guards read.
local REFUSALS = {
    store_unreadable = function()
        return BBB.LocaleLabel("SHOP_LIST_REFUSE_STORE",
            "Your shopping lists could not be read, so nothing was changed. Type"
                .. " /reload, then try again.")
    end,
    -- `watch`: Watch's list is in the store, spending a place no picker shows.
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
        -- The chat form: this sentence reaches chat and the pane's header message,
        -- whose untrusted sink strips a coin icon's escape. The editor's own hint
        -- writes the ceiling in coins (UI/Shopping.lua's own.capRefusal).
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

-- Well-formed UTF-8, byte by byte: a name is rendered back to the player, and a
-- truncated multi-byte sequence draws as a box.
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
-- than SHOPPING_LOCAL_NAME_MAX_BYTES bytes.
local function cleanName(name)
    if type(name) ~= "string" then return nil end
    name = name:match("^%s*(.-)%s*$")
    if name == "" or #name > nameMaxBytes() then return nil end
    if name:find("[%c|]") then return nil end
    if not validUtf8(name) then return nil end
    return name
end

-- A cap in copper, or false for "no cap", or nil for a value that is neither.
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
-- player edit, so an armed purchase of an edited line stops. A line of gear carries a ninth
-- cell, the auction house's suffix of the item (0 for plain gear); no write sets or clears it
-- after the add.

-- One integer cell, `%.0f` never `%d`: PUC 5.1's `%d` casts through a 32-bit C long on
-- Windows and a cap may reach LOCAL_MAX_MONEY_COPPER (5e10). Zero is spelled by hand,
-- because `%.0f` writes -0 as "-0".
local function intCell(value)
    value = tonumber(value) or 0
    if value == 0 then return "0" end
    return ("%.0f"):format(value)
end

local function encodeLine(line)
    local raw = table.concat({ intCell(line.id), intCell(line.itemId), intCell(line.qty),
        intCell(line.capCopper), line.capBasis or "manual", intCell(line.capSetAt),
        intCell(line.bought), intCell(line.rev) }, ":")
    if line.suffix ~= nil then raw = raw .. ":" .. intCell(line.suffix) end
    return raw
end

-- A stored line string as a fresh table, or nil when it is not one this file wrote.
local function decodeLine(raw)
    if type(raw) ~= "string" then return nil end
    local id, itemId, qty, capCopper, basis, setAt, bought, rev = raw:match(LINE_PATTERN)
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
    -- A negative cap was written by an older `%d` encoder; the line reads back with no
    -- max price rather than staying hidden.
    if capCopper:sub(1, 1) == "-" then capCopper = "0" end
    id, itemId = positiveInt(id), positiveInt(itemId)
    qty = positiveInt(qty, qtyMax())
    capCopper = nonNegativeInt(capCopper, moneyMax())
    setAt, bought, rev = nonNegativeInt(setAt), nonNegativeInt(bought), nonNegativeInt(rev)
    if not (id and itemId and qty and capCopper and setAt and bought and rev) then
        return nil
    end
    if not BASES[basis] then return nil end
    local line = {
        id = id, itemId = itemId, qty = qty, bought = bought, rev = rev,
        capBasis = basis, suffix = suffix,
    }
    if capCopper > 0 then
        line.capCopper = capCopper
        line.capSetAt = setAt > 0 and setAt or nil
    end
    return line
end

-- ── The store ───────────────────────────────────────────────────────────────

-- The stored lists table as it sits in SavedVariables, or nil. Never creates.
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

-- The stored lists table, created on the first write. A store of a shape this file
-- does not write is refused rather than overwritten: it is the player's data, and a
-- newer build may understand it.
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

-- A stored list record, validated: its name and its line array, or nil.
local function readableList(record)
    if type(record) ~= "table" then return nil end
    if type(record.name) ~= "string" or not cleanName(record.name) then return nil end
    if type(record.lines) ~= "table" then return nil end
    return record
end

-- Every readable list id, in the player's order: the `order` array first (ids it
-- names that exist, once each), then any list it forgot, lowest id first.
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

-- Watch's reserved list: the lowest readable list id whose record carries `watch = 1`.
-- Any other record carrying the field is an ordinary list. An older build reads the
-- record as an ordinary list, which is why the field is a sibling and not a shape change.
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

-- The player's own lists: every readable list but Watch's.
local function ordinaryIds(lists)
    local watchId = watchListId(lists)
    local ids = {}
    for _, id in ipairs(orderedIds(lists)) do
        if id ~= watchId then ids[#ids + 1] = id end
    end
    return ids
end

-- A refusal at the list or line caps: Watch's list spends a place under both, though no
-- picker shows it, so its sentence names it beside the lists the player sees.
local function refuseFull(code, lists)
    return refuse(code, watchListId(lists) ~= nil)
end

-- The readable lines of one stored list, in order, each a fresh table, with the
-- raw index it came from. A line id seen twice keeps its first row.
local function readableLines(record)
    local out, seen = {}, {}
    for index, raw in ipairs(record.lines) do
        local line = decodeLine(raw)
        if line and not seen[line.id] then
            seen[line.id] = true
            line.index = index
            out[#out + 1] = line
        end
    end
    return out
end

-- How many line strings the store holds in all, readable or not: the bound is on
-- what is written, so a hidden line still spends its place.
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

-- The next id a counter hands out, never below one past the largest in use.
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

-- Where a list came from, as its record says: a word this build writes, else nil.
local ORIGINS = { deals = true }

local function originOf(record)
    local origin = type(record) == "table" and record.origin or nil
    if type(origin) == "string" and ORIGINS[origin] then return origin end
    return nil
end

-- A line as the API hands it out: a fresh copy with its key, its list and what is
-- left to buy. `watch` true marks a line of Watch's list, and is absent elsewhere;
-- `origin` is its list's (originOf).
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
        suffix = line.suffix,
    }
end

local function touched(record)
    record.up = stamp()
    generation = generation + 1
end

-- Run a write inside the one containment every public call shares.
local function guarded(fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return refuse("store_unreadable") end
    return a, b, c
end

-- ── Reads ───────────────────────────────────────────────────────────────────

local function listEntry(id, record, watch)
    local origin = originOf(record)
    local entry = {
        id = id, name = record.name, origin = origin,
        createdAt = nonNegativeInt(record.at), updatedAt = nonNegativeInt(record.up),
        lines = {},
    }
    for _, line in ipairs(readableLines(record)) do
        entry.lines[#entry.lines + 1] = publicLine(id, record.name, line, watch, origin)
    end
    return entry
end

--- Every readable list of the player's own, in the player's order, as fresh copies:
--- `{ id, name, origin, createdAt, updatedAt, lines = { line, ... } }`, each line
--- `{ key, listId, listName, id, itemId, qty, bought, remaining, capCopper,
--- capBasis, capSetAt, rev, suffix, watch, origin }`; `origin` "deals" marks a list the
--- Market's Shop these made (ShoppingLocalAddDeals). An empty array when there are none. Watch's
--- list is never in it (ShoppingLocalWatchList reads that one), so no line here has
--- `watch`; a line of gear carries `suffix`.
function BBB:ShoppingLocalLists()
    local ok, result = pcall(function()
        local out = {}
        local lists = storedLists(self)
        if not lists or lists.v ~= STORE_VERSION then return out end
        for _, id in ipairs(ordinaryIds(lists)) do
            out[#out + 1] = listEntry(id, lists.byId[id], false)
        end
        return out
    end)
    if not ok or type(result) ~= "table" then return {} end
    return result
end

--- Watch's list in the shape one entry of ShoppingLocalLists has, or nil when none
--- was made yet. Its lines resolve by key through every line call below, each carries
--- `watch` true, and a line of gear carries `suffix`.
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

--- One line by its row key, as a fresh copy, or nil.
function BBB:ShoppingLocalLine(key)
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

--- A counter every successful write bumps, for the surface's row memo. Session-only.
function BBB:ShoppingLocalGeneration()
    return generation
end

--- Whether `copper` is a max price a line can hold (whole, above zero, at most
--- ShoppingLocalCapCeiling): true, or nil, the refusal word and its sentence. The editor
--- asks before saving, so a refused figure stays in the box.
function BBB:ShoppingLocalCheckCap(copper)
    if positiveInt(copper, moneyMax()) == nil then return refuse("cap_invalid") end
    return true
end

--- The most a line's max price may be, in copper.
function BBB:ShoppingLocalCapCeiling()
    return moneyMax()
end

-- ── List writes ─────────────────────────────────────────────────────────────

--- Make a new, empty list at the end of the player's order. Answers its id.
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
        generation = generation + 1
        return id
    end)
end

function BBB:ShoppingLocalRenameList(listId, name)
    return guarded(function()
        listId = positiveInt(listId)
        local clean = cleanName(name)
        if not clean then return refuse("name_invalid") end
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local record = listId and readableList(lists.byId[listId]) or nil
        if not record or listId == watchListId(lists) then return refuse("list_missing") end
        if nameTaken(lists, clean, listId) then return refuse("name_taken") end
        record.name = clean
        touched(record)
        return true
    end)
end

--- Delete a list and every line on it. The player's own press, confirmed by the
--- surface; there is no undo, which is why the surface asks twice.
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
        generation = generation + 1
        return true
    end)
end

--- Move a list to `position` in the player's order (1 = first; past the end = last).
--- Positions count the player's own lists; Watch's list is kept last in the stored order.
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
        generation = generation + 1
        return true
    end)
end

-- ── Line writes ─────────────────────────────────────────────────────────────

-- The shared half of adding one item to one stored list: an item already on it has
-- its quantity raised (bounded at the quantity cap) and, when a cap is given, its cap
-- replaced; a new item is appended under the per-list and total bounds. An item is the
-- item and its suffix: two versions of one item, or a version and the item with none, are
-- two lines; a piece of one version's line (suffix 0) and that piece's line with none are
-- one, raised as it is stored. Answers the row key.
local function addOne(lists, listId, record, itemId, qty, capCopper, basis, setAt, suffix)
    for _, line in ipairs(readableLines(record)) do
        if line.itemId == itemId and (line.suffix or 0) == (suffix or 0) then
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
        capBasis = basis or "manual", suffix = suffix,
    }
    if capCopper then line.capCopper, line.capSetAt = capCopper, setAt or stamp() end
    record.lines[#record.lines + 1] = encodeLine(line)
    return lineKey(listId, line.id)
end

-- The arguments of one add, validated: item id, quantity, cap (or false), basis and
-- the instant the cap was read (nil: now). A stamp in the future is refused.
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

--- Add `qty` of an item to a list (an item already on it has its quantity raised).
--- `capCopper` is the most the player will pay for one, or nil for none yet;
--- `basis` is "manual" (typed), "market" or "buyout" (filled from that figure and
--- then saved). `suffix` names one version of a piece of gear (the auction house's
--- suffix, 0 for plain gear), or nil for the item alone; a line is raised only by an add
--- of the same item and suffix. Answers the line's row key.
function BBB:ShoppingLocalAddItem(listId, itemId, qty, capCopper, basis, suffix)
    return guarded(function()
        local id, count, capValue, basisValue = addArguments(itemId, qty, capCopper, basis)
        if not id then return nil, count, capValue end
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
            basisValue, nil, suffix)
        if not key then return nil, code, sentence end
        touched(record)
        return key
    end)
end

--- Add several items to the list named `listName`, creating it when absent (the crafting
--- queue's "shop for what is short"). `rows`: `{ itemId, qty, capCopper?, basis?,
--- capSetAt? }`. All or nothing: a refused add leaves the list as it was. Answers the list
--- id and how many rows were added.
function BBB:ShoppingLocalAddItems(listName, rows)
    return guarded(function()
        local clean = cleanName(listName)
        if not clean then return refuse("name_invalid") end
        if type(rows) ~= "table" or #rows == 0 then return refuse("item_invalid") end
        local wanted, merged = {}, {}
        for _, row in ipairs(rows) do
            if type(row) ~= "table" then return refuse("item_invalid") end
            local id, count, capValue, basisValue, setAt =
                addArguments(row.itemId, row.qty, row.capCopper, row.basis, row.capSetAt)
            if not id then return nil, count, capValue end
            local same = merged[id]
            if same then
                same.qty = same.qty + count
                if same.qty > qtyMax() then return refuse("qty_invalid") end
                if capValue then
                    same.capCopper, same.basis, same.setAt = capValue, basisValue, setAt
                end
            else
                same = { itemId = id, qty = count, capCopper = capValue, basis = basisValue,
                    setAt = setAt }
                merged[id] = same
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
        -- The whole set's bounds, before any write.
        local record = listId and lists.byId[listId] or nil
        local present = {}
        if record then
            -- These rows name no version, so a line of gear is never theirs to raise.
            for _, line in ipairs(readableLines(record)) do
                if line.suffix == nil then present[line.itemId] = line end
            end
        elseif countLists(lists) >= listsMax() then
            return refuseFull("lists_full", lists)
        end
        local fresh = 0
        for _, row in ipairs(wanted) do
            local line = present[row.itemId]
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
                row.setAt)
        end
        touched(record)
        return listId, #wanted
    end)
end

-- The name the deals list is made with: the first free of "Deals", "Deals 2" to "Deals 9".
local function dealsListName(lists)
    local base = cleanName(type(BBB.LocaleLabel) == "function"
        and BBB.LocaleLabel("MARKET_DEALS_LIST_NAME", "Deals") or nil) or "Deals"
    if not nameTaken(lists, base) then return base end
    for n = 2, 9 do
        local numbered = cleanName(("%s %d"):format(base, n))
        if numbered and not nameTaken(lists, numbered) then return numbered end
    end
    return nil
end

--- Put the Market's picked deals on the player's deals list: the first of their lists marked
--- `origin = "deals"`, else one made at the end of their order (ShoppingLocalLists answers
--- its `origin`). `rows`: `{ itemId, qty, capCopper, basis, capSetAt?, suffix? }`. An item and
--- version already on that list keeps its quantity and takes the row's max price only where
--- that is lower, so a press never raises what a line pays or doubles what it buys; a line
--- already bought out is left the row's quantity to buy. Any other row is appended. All or
--- nothing. Answers the list id and how many rows were written.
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
            if suffix ~= nil then
                suffix = type(suffix) == "number" and nonNegativeInt(suffix, SUFFIX_MAX) or nil
                if suffix == nil then return refuse("item_invalid") end
            end
            local key = id .. ":" .. (suffix or 0)
            local entry = byKey[key]
            if entry == nil then
                entry = {}
                byKey[key] = entry
                wanted[#wanted + 1] = entry
            end
            entry.itemId, entry.qty, entry.capCopper, entry.basis = id, count, capValue, basisValue
            entry.setAt, entry.suffix = setAt, suffix
        end
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local listId
        for _, id in ipairs(ordinaryIds(lists)) do
            if originOf(lists.byId[id]) == "deals" then
                listId = id
                break
            end
        end
        local record = listId and lists.byId[listId] or nil
        local present = {}
        if record then
            for _, line in ipairs(readableLines(record)) do
                present[line.itemId .. ":" .. (line.suffix or 0)] = line
            end
        elseif countLists(lists) >= listsMax() then
            return refuseFull("lists_full", lists)
        end
        local fresh = 0
        for _, row in ipairs(wanted) do
            if present[row.itemId .. ":" .. (row.suffix or 0)] == nil then fresh = fresh + 1 end
        end
        if (record and #record.lines or 0) + fresh > linesPerListMax() then
            return refuse("list_full")
        end
        if totalLines(lists) + fresh > linesTotalMax() then return refuseFull("lines_full", lists) end
        if not record then
            local name = dealsListName(lists)
            if not name then return refuse("name_taken") end
            listId = nextId(lists, "nextList", largestListId(lists))
            local now = stamp()
            record = { name = name, at = now, up = now, lines = {}, origin = "deals" }
            lists.byId[listId] = record
            lists.order[#lists.order + 1] = listId
        end
        for _, row in ipairs(wanted) do
            local line = present[row.itemId .. ":" .. (row.suffix or 0)]
            if line then
                local moved = false
                if line.capCopper == nil or row.capCopper < line.capCopper then
                    line.capCopper, line.capBasis = row.capCopper, row.basis
                    line.capSetAt = row.setAt or stamp()
                    moved = true
                end
                if line.bought >= line.qty then
                    local again = math.min(qtyMax(), line.bought + row.qty)
                    if again > line.qty then line.qty, moved = again, true end
                end
                if moved then
                    line.rev = line.rev + 1
                    record.lines[line.index] = encodeLine(line)
                end
            else
                addOne(lists, listId, record, row.itemId, row.qty, row.capCopper, row.basis,
                    row.setAt, row.suffix)
            end
        end
        touched(record)
        return listId, #wanted
    end)
end

-- The name Watch's list is made with: what an older build shows it as. Where one of the
-- player's lists already has it, the first free numbered form; where none is free, the
-- name itself, since only an older build ever shows it.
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

-- Append one watch line at quantity one with no max price: never merged, since every
-- (item, suffix) is its own entry. Answers the row key.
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

--- Put an item on Watch's list, making the list on the first add: one line at quantity
--- one with no max price, which the player may type. `suffix` names one version of a
--- piece of gear (the auction house's suffix, 0 for plain gear), or nil for the item
--- alone; each (item, suffix) is one entry, and 0 is another entry than nil. An entry
--- already on the list writes nothing and answers its key and true. Answers the new
--- line's key and false.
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
        local listId = watchListId(lists)
        local record = listId and lists.byId[listId] or nil
        if record then
            for _, line in ipairs(readableLines(record)) do
                if line.itemId == id and line.suffix == suffix then
                    return lineKey(listId, line.id), true
                end
            end
            if #record.lines >= watchMax() then return refuse("watch_full") end
        else
            if countLists(lists) >= listsMax() then return refuseFull("lists_full", lists) end
            -- Refused before the list is made, so a refusal leaves no empty list behind.
            if totalLines(lists) >= linesTotalMax() then return refuseFull("lines_full", lists) end
            listId = nextId(lists, "nextList", largestListId(lists))
            local now = stamp()
            record = { name = watchListName(lists), at = now, up = now, lines = {}, watch = 1 }
            lists.byId[listId] = record
            lists.order[#lists.order + 1] = listId
        end
        local key, code, sentence = addWatchLine(lists, listId, record, id, suffix)
        if not key then return nil, code, sentence end
        touched(record)
        return key, false
    end)
end

-- The stored list and the readable line a key names, or a refusal.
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

--- Change a line: `fields` may carry `qty`, `capCopper` (false clears the cap) and
--- `basis`. Every change bumps the line's `rev`. Answers true.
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

--- Zero a line's bought count — the player's "Reset bought" press. Bumps `rev`.
function BBB:ShoppingLocalResetBought(key)
    return guarded(function()
        local record, line, sentence = lineAt(self, key)
        if not record then return nil, line, sentence end
        line.bought = 0
        line.rev = line.rev + 1
        record.lines[line.index] = encodeLine(line)
        touched(record)
        return true
    end)
end

--- Record `count` CONFIRMED purchases against a line — the buy lane's settle, never a
--- display press. Not a player edit, so `rev` does not move: an armed purchase of the
--- same line stays armed. Answers true and what is left to buy.
function BBB:ShoppingLocalRecordBought(key, count)
    return guarded(function()
        count = positiveInt(count, qtyMax())
        if not count then return refuse("count_invalid") end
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
