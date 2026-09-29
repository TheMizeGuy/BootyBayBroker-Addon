-- ShoppingLists.lua — the player's own shopping lists: data and API, no frames.
--
-- THE OWNER'S DECISION (2026-09-25, "Work on there own and on the website"): the
-- shopping menu works in game on lists the player builds in game, and keeps taking
-- the website's lists when task sync is on. This file is the first half — the lists
-- themselves. UI/Shopping.lua merges them with the plan's buy tasks at its row model
-- (two sources, two rows for one item, never summed), and Crafting.lua adds a
-- queue's shortfall to a list through `ShoppingLocalAddItems`. Nothing here renders,
-- searches, buys or reads a price: a list is the player's own words about what they
-- want and what they would pay.
--
-- ACCOUNT-WIDE, like TSM's: `db.global.shopping.lists`, beside the buy lane's own
-- keys in the same `shopping` table (AHBuy.lua's progress, pending and claims). It is
-- created on the first write and never through AceDB defaults, so the logout sweep
-- cannot strip it, and it is local: the helper reads no key it does not name
-- (desktop/src-tauri/src/savedvars.rs), so a list never leaves this computer this
-- release.
--
-- THE STORE, one packed string per line so a line's money is one literal (the
-- AGGREGATE BUDGET block in Collectors.lua bills it, and a table per line would have
-- cost six slots of PUC 5.1's constant table where this costs one):
--
--   lists = {
--       v = 1,                 -- the store's shape
--       nextList = <n>,        -- the next list id
--       nextLine = <n>,        -- the next line id, account-wide and never reused
--       order = { <listId>, ... },            -- the player's order
--       byId = { [<listId>] = {
--           name = "<up to 48 bytes>", at = <created>, up = <updated>,
--           lines = { "<lineId>:<itemId>:<qty>:<cap>:<basis>:<setAt>:<bought>:<rev>", ... },
--       } },
--   }
--
-- `cap` is copper (0 for "no cap yet"), `basis` is how the player set it
-- (`manual`, `market` or `buyout`: typed, or filled from that market figure and then
-- saved; `synced`: copied from a synced list's own cap, `setAt` then being when that
-- figure was read rather than when it was copied), `setAt` when (0 with no cap),
-- `bought` how many CONFIRMED purchases this line has had (the buy lane records them;
-- a display press never does), and `rev` a counter every player edit bumps, which the
-- buy lane's arm context carries so a line edited under an armed purchase stops and
-- shows the difference.
--
-- PLAYER-AUTHORED, SO NEVER EVICTED (the program spec's budget rule). Every write past
-- a cap in Constants.lua (`SHOPPING_LOCAL_*`) is REFUSED with a sentence, never
-- truncated, and SavedVarsBudget.lua's logout ladder does not touch the store.
--
-- READ DEFENSIVELY. The store comes off disk, so every read validates it: a list
-- whose id, name or line array is not what this file writes is hidden, a line that
-- does not parse is hidden, and a line id seen twice keeps its first row. Hidden is
-- not deleted — a write elsewhere in the same list leaves the unreadable string where
-- it was, so a newer build that understands it still can.
--
-- ROW KEYS are `L<listId>.<lineId>`. A plan task uid is 26 characters of `%w`, so the
-- two can never collide at the row model; `ShoppingLocalParseKey` is the one parser.
--
-- EVERY PUBLIC CALL IS TOTAL: a raise inside answers as a refusal, never out of the
-- frame script that called it. Refusals return `nil, code, sentence` — the code for
-- the caller's logic, the sentence (resolved at CALL time) for the player.

local ADDON_NAME, BBB = ...

local STORE_VERSION = 1
local BASES = { manual = true, market = true, buyout = true, synced = true }
-- The cap cell alone admits a sign: `decodeLine` reads an older build's wrapped cap.
local LINE_PATTERN = "^(%d+):(%d+):(%d+):(%-?%d+):(%a+):(%d+):(%d+):(%d+)$"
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

-- ── Refusals ────────────────────────────────────────────────────────────────

-- Every refusal's sentence, resolved at CALL time (Locales\enUS.lua loads after this
-- file). A literal key beside its literal fallback, which is the shape the locale
-- guards read.
local REFUSALS = {
    store_unreadable = function()
        return BBB.LocaleLabel("SHOP_LIST_REFUSE_STORE",
            "Your shopping lists could not be read, so nothing was changed.")
    end,
    lists_full = function()
        return BBB.FormatLabel("SHOP_LIST_REFUSE_LISTS_FULL",
            "You have %d shopping lists, the most this addon keeps. Delete one to make another.",
            listsMax())
    end,
    list_full = function()
        return BBB.FormatLabel("SHOP_LIST_REFUSE_LIST_FULL",
            "This list holds %d items, the most one list keeps. Start another list for the rest.",
            linesPerListMax())
    end,
    lines_full = function()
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
}

local function refuse(code)
    local sentence
    local build = REFUSALS[code]
    if build then
        local ok, text = pcall(build)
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

-- One integer cell. `%.0f`, NEVER `%d` (issue #484), for the reason Ledger.lua's
-- `token` gives: PUC 5.1's `%d` casts through a C `long`, 32 bits on Windows builds,
-- while a cap may run to LOCAL_MAX_MONEY_COPPER (5e10) — so a max price of 214,748g
-- or more was written as -2147483648, a cell `decodeLine` refused, and the player's
-- line vanished from their list while still holding its slot. `%.0f` spells an
-- integral double exactly up to 2^53 on every build. Zero is spelled by hand, because
-- `%.0f` writes a -0 as "-0".
local function intCell(value)
    value = tonumber(value) or 0
    if value == 0 then return "0" end
    return ("%.0f"):format(value)
end

local function encodeLine(line)
    return table.concat({ intCell(line.id), intCell(line.itemId), intCell(line.qty),
        intCell(line.capCopper), line.capBasis or "manual", intCell(line.capSetAt),
        intCell(line.bought), intCell(line.rev) }, ":")
end

-- A stored line string as a fresh table, or nil when it is not one this file wrote.
local function decodeLine(raw)
    if type(raw) ~= "string" then return nil end
    local id, itemId, qty, capCopper, basis, setAt, bought, rev = raw:match(LINE_PATTERN)
    if not id then return nil end
    -- A NEGATIVE cap is one only an older build wrote: its `%d` wrapped a max price of
    -- 214,748g or more on a Windows client (`intCell` says why). The figure is gone,
    -- but the line is the player's own, so it reads back with NO max price — nothing
    -- arms until they set one — rather than staying hidden for good.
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
        capBasis = basis,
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
    for _, id in ipairs(orderedIds(lists)) do
        if id ~= exceptId and lists.byId[id].name:lower() == lowered then return true end
    end
    return false
end

-- A line as the API hands it out: a fresh copy with its key, its list and what is
-- left to buy.
local function publicLine(listId, listName, line)
    local remaining = line.qty - line.bought
    if remaining < 0 then remaining = 0 end
    return {
        key = lineKey(listId, line.id),
        listId = listId,
        listName = listName,
        id = line.id,
        itemId = line.itemId,
        qty = line.qty,
        bought = line.bought,
        remaining = remaining,
        capCopper = line.capCopper,
        capBasis = line.capBasis,
        capSetAt = line.capSetAt,
        rev = line.rev,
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

--- Every readable list, in the player's order, as fresh copies:
--- `{ id, name, createdAt, updatedAt, lines = { line, ... } }`, each line
--- `{ key, listId, listName, id, itemId, qty, bought, remaining, capCopper,
--- capBasis, capSetAt, rev }`. An empty array when there are none.
function BBB:ShoppingLocalLists()
    local ok, result = pcall(function()
        local out = {}
        local lists = storedLists(self)
        if not lists or lists.v ~= STORE_VERSION then return out end
        for _, id in ipairs(orderedIds(lists)) do
            local record = lists.byId[id]
            local entry = {
                id = id, name = record.name,
                createdAt = nonNegativeInt(record.at), updatedAt = nonNegativeInt(record.up),
                lines = {},
            }
            for _, line in ipairs(readableLines(record)) do
                entry.lines[#entry.lines + 1] = publicLine(id, record.name, line)
            end
            out[#out + 1] = entry
        end
        return out
    end)
    if not ok or type(result) ~= "table" then return {} end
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
        for _, line in ipairs(readableLines(record)) do
            if line.id == lineId then return publicLine(listId, record.name, line) end
        end
        return nil
    end)
    if not ok then return nil end
    return result
end

--- The row key for a list and line id, and its inverse.
function BBB:ShoppingLocalKey(listId, lineId)
    listId, lineId = positiveInt(listId), positiveInt(lineId)
    if not (listId and lineId) then return nil end
    return lineKey(listId, lineId)
end

function BBB:ShoppingLocalParseKey(key)
    return parseKey(key)
end

--- A counter every successful write bumps, for the surface's row memo. Session-only.
function BBB:ShoppingLocalGeneration()
    return generation
end

--- Whether `copper` is a max price a line can hold: a whole amount above zero and no
--- more than the store's own ceiling (ShoppingLocalCapCeiling). Answers true, or nil,
--- the refusal word and its sentence. The editor asks BEFORE it saves, so a figure
--- the store would refuse (or would read as "no max price", which is what a 0 is to a
--- write) stays in the box with the sentence under it instead of being lost.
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
        if countLists(lists) >= listsMax() then return refuse("lists_full") end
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
        if not record then return refuse("list_missing") end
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
        if not (listId and lists.byId[listId] ~= nil) then return refuse("list_missing") end
        lists.byId[listId] = nil
        for index = #lists.order, 1, -1 do
            if lists.order[index] == listId then table.remove(lists.order, index) end
        end
        generation = generation + 1
        return true
    end)
end

--- Move a list to `position` in the player's order (1 = first; past the end = last).
function BBB:ShoppingLocalMoveList(listId, position)
    return guarded(function()
        listId = positiveInt(listId)
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        if not (listId and readableList(lists.byId[listId])) then
            return refuse("list_missing")
        end
        local ids = orderedIds(lists)
        local order = {}
        for _, id in ipairs(ids) do
            if id ~= listId then order[#order + 1] = id end
        end
        local at = positiveInt(position) or (#order + 1)
        if at > #order + 1 then at = #order + 1 end
        table.insert(order, at, listId)
        lists.order = order
        generation = generation + 1
        return true
    end)
end

-- ── Line writes ─────────────────────────────────────────────────────────────

-- The shared half of adding one item to one stored list: an item already on it has
-- its quantity raised (bounded at the quantity cap) and, when a cap is given, its cap
-- replaced; a new item is appended under the per-list and total bounds. Answers the
-- row key.
local function addOne(lists, listId, record, itemId, qty, capCopper, basis, setAt)
    for _, line in ipairs(readableLines(record)) do
        if line.itemId == itemId then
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
    if totalLines(lists) >= linesTotalMax() then return refuse("lines_full") end
    local line = {
        id = nextId(lists, "nextLine", largestLineId(lists)),
        itemId = itemId, qty = qty, bought = 0, rev = 0,
        capBasis = basis or "manual",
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
--- then saved). Answers the line's row key.
function BBB:ShoppingLocalAddItem(listId, itemId, qty, capCopper, basis)
    return guarded(function()
        local id, count, capValue, basisValue = addArguments(itemId, qty, capCopper, basis)
        if not id then return nil, count, capValue end
        listId = positiveInt(listId)
        local lists = writableLists(self)
        if not lists then return refuse("store_unreadable") end
        local record = listId and readableList(lists.byId[listId]) or nil
        if not record then return refuse("list_missing") end
        local key, code, sentence = addOne(lists, listId, record, id, count, capValue,
            basisValue)
        if not key then return nil, code, sentence end
        touched(record)
        return key
    end)
end

--- Add several items to the list named `listName`, creating it when there is none —
--- the crafting queue's "shop for what is short". `rows` is an array of
--- `{ itemId = n, qty = n, capCopper = n?, basis = s?, capSetAt = n? }` (`capSetAt`:
--- when the cap was read, for a copied figure; nil stamps now). ALL OR NOTHING: every
--- row is validated and the bounds are checked for the whole set before anything is
--- written, so a refused add leaves the list exactly as it was. Answers the list id and
--- how many rows were added.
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
        for _, id in ipairs(orderedIds(lists)) do
            if lists.byId[id].name:lower() == clean:lower() then
                listId = id
                break
            end
        end
        -- The whole set's bounds, before any write.
        local record = listId and lists.byId[listId] or nil
        local present = {}
        if record then
            for _, line in ipairs(readableLines(record)) do present[line.itemId] = line end
        elseif countLists(lists) >= listsMax() then
            return refuse("lists_full")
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
        if totalLines(lists) + fresh > linesTotalMax() then return refuse("lines_full") end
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
