-- ListText.lua — Retail and WoW Forever: a shopping list as text, read and written in one form.
-- UI/WatchFinder.lua hands it what the player typed or pasted into Shopping's box ("40 linen",
-- "Silk Cloth x20", a link, an item number, a whole list), UI/ShoppingMenu.lua a list to copy. Text
-- in, readings out: it knows no item, asks the client nothing, and reads past every price it meets.
local _, BBB = ...

local T = {}
BBB.ListText = T

-- The most of a text that is read: past every list the addon holds, and a bound on one paste.
T.MAX_BYTES = 32768

local LETTER = "[%a\128-\255]"

local function trim(text) return text:match("^%s*(.-)%s*$") end

-- ── Amounts ─────────────────────────────────────────────────────────────────

-- A run of digits as a whole number, "1,000" and "1.000" as the thousand they are.
local function whole(digits)
    if digits == nil then return nil end
    local plain = digits:gsub("[%.,]+$", ""):gsub("[%.,](%d%d%d)%f[%D]", "%1")
    return plain:find("^%d+$") and tonumber(plain) or nil
end

-- The forms an amount stands in before a name and after it.
local HEADS = { "^(%d[%d%.,]*)[xX]%s+(.+)$", "^(%d[%d%.,]*)%s+[xX]%s+(.+)$",
    "^(%d[%d%.,]*)%s+%-%s+(.+)$", "^(%d[%d%.,]*)%s+(.+)$", "^[xX]%s*(%d[%d%.,]*)%s+(.+)$",
    "^%(%s*[xX]?%s*(%d[%d%.,]*)%s*[xX]?%s*%)%s*(.+)$" }
local TAILS = { "^(.-)%s*%(%s*[xX]?%s*(%d[%d%.,]*)%s*[xX]?%s*%)$", "^(.-)%s+[xX]%s*(%d[%d%.,]*)$",
    "^(.-)%s*[:=]%s*(%d[%d%.,]*)$", "^(.-)%s+%-%s+(%d[%d%.,]*)$", "^(.-)%s+(%d[%d%.,]*)[xX]?$" }

local function atHead(text)
    for _, form in ipairs(HEADS) do
        local digits, rest = text:match(form)
        local count = whole(digits)
        if count ~= nil then return trim(rest), count end
    end
    return nil
end

-- With whether the number is a bare one, the last of TAILS with no x: beside a name it may be a level.
local function atTail(text)
    for index, form in ipairs(TAILS) do
        local rest, digits = text:match(form)
        local count = whole(digits)
        if count ~= nil and rest ~= "" then
            return trim(rest), count, index == #TAILS and not text:find("[xX]$")
        end
    end
    return nil
end

-- A name without what stood round it: brackets, quotes, or the sign before a price read past.
local function bare(name)
    name = name:match("^[%s,]*(.-)[%s,:%-]*$")
    return trim(name:match("^%[(.+)%]$") or name:match('^"(.+)"$')
        or name:match("^\194\171(.+)\194\187$") or name)
end

-- What `text` may say, the likeliest first: the whole of it a name, then a name with the amount before
-- it, after it, or before it with a number of its own left at the end. Only the names an addon holds can
-- tell "17 Pound Catfish" from seventeen of something, so the caller takes the first that is an item.
local function readings(text)
    local out, seen = {}, {}
    local function say(name, qty, loose)
        name = name ~= nil and bare(name) or ""
        local mark = name .. "\1" .. tostring(qty)
        if name == "" or seen[mark] then return end
        seen[mark] = true
        out[#out + 1] = { name = name, qty = qty, loose = loose or nil }
    end
    local function read(from)
        say(from, nil)
        local name, qty = atHead(from)
        say(name, qty)
        if name ~= nil then
            local inner = atTail(name)
            if inner ~= nil then say(inner, qty) end
        end
        say(atTail(from))
        -- The x before an amount still to be typed.
        say(from:match("^(.-)%s+[xX]$"), nil)
    end
    read(text)
    -- A remark in brackets at the end ("118 Mageweave Cloth (126 to be safe)").
    local plain = text:match("^(.-)%s*%([^()]*%a[^()]*%)$")
    if plain ~= nil and plain ~= "" then read(plain) end
    return out
end

-- ── Prices, read past ───────────────────────────────────────────────────────

-- The words that hang on a price, beside the signs, in the English the lists on the web are written in.
local HANGS = { at = true, each = true, ea = true, max = true, per = true, ["for"] = true }

local function core(word) return (word:lower():gsub("^[@%(]+", ""):gsub("[%.,%)]+$", "")) end

local function hangs(word)
    return HANGS[core(word)] == true or word:find("^[@%-:=/%(%)]+$") ~= nil
end

-- `text` without the prices spelled in g, s or c ("2s", "12g 40s", "@ 2s each").
local function unpriced(text)
    local out, after = {}, false
    for word in text:gmatch("%S+") do
        if core(word):find("^%d[%d%.,gsc]*[gsc]$") then
            while #out > 0 and hangs(out[#out]) do out[#out] = nil end
            after = true
        elseif not (after and hangs(word)) then
            out[#out + 1] = word
            after = false
        end
    end
    return table.concat(out, " ")
end

-- ── Item keys ───────────────────────────────────────────────────────────────

local LINK, ADDRESS = "|Hitem:[^|]*|h.-|h", "%S*item[=:]%d+%S*"
-- The key T.write puts after a name, and the same key as a player may write it.
local WRITTEN, KEY = "%([iI]:%d+:?%d*%)", "[%(%[]?%f[%w][iI]:%d+[:%d]*[%)%]]?"
local RETAIL = "%([gp]:[%d:]+%)"

-- The first item a text names outright from `at` on: its start, its end and its kind.
local function keyAt(text, at)
    if text:find("|Hitem:", at, true) then
        local from, last = text:find(LINK, at)
        if from == nil then from, last = text:find("|Hitem:[^|]*", at) end
        return from, last, LINK
    end
    local from, last = text:find(ADDRESS, at)
    local form = ADDRESS
    local keyFrom, keyLast = text:find(KEY, at)
    if keyFrom and (not from or keyFrom < from) then from, last, form = keyFrom, keyLast, KEY end
    local start, stop = text:find(RETAIL, at)
    if start and (not from or start < from) then return start, stop, RETAIL end
    return from, last, form
end

local function keyCount(text)
    local count, at = 0, 1
    while true do
        local _, last = keyAt(text, at)
        if last == nil then return count end
        count, at = count + 1, last + 1
    end
end

-- The item a text names outright and what stands beside it: a link, an item site's address or an
-- item string ("item=4306", "item:4306"), or a key ("i:4306", with a version "i:10039:588").
local function keyOf(text)
    local from, last, form = keyAt(text, 1)
    if from == nil then return nil, text end
    local said = text:sub(from, last)
    local rest = trim(text:sub(1, from - 1) .. " " .. text:sub(last + 1))
    if form == RETAIL then
        local retailKey = said:sub(2, -2)
        local id = type(BBB.RetailVariantItemId) == "function" and BBB.RetailVariantItemId(retailKey) or nil
        return { id = id, retailKey = retailKey }, rest
    end
    if form == KEY then
        local id, version = said:match("[iI]:(%d+):?(%d*)")
        return { id = tonumber(id), suffix = tonumber(version) }, rest
    end
    if form == ADDRESS then return { id = tonumber((said:match("item[=:](%d+)"))) }, rest end
    return { id = tonumber((said:match("|Hitem:(%d+)"))), link = said,
        name = said:match("|h%[(.-)%s*%]|h") }, rest
end

-- ── One entry ───────────────────────────────────────────────────────────────

-- The client doubles the bars of a link that is pasted in; a colour, an icon or a quality mark is no
-- part of a name; a hard space and a multiplication sign are ones a player types.
local function clean(text)
    return (text:gsub("||", "|"):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", "")
        :gsub("|T.-|t", ""):gsub("|A.-|a", ""):gsub("\194\160", " "):gsub("\226\128\175", " ")
        :gsub("\195\151", " x "):gsub("\t", " "))
end

-- One entry of a cleaned text: `{ text, readings, id, suffix, link, name, qty, number }`. `text` is what
-- it said, for words about it. `id` (with `suffix`, or `link` and its `name`) where it names its item
-- outright: then `readings` is what stands beside that, `qty` where that is an amount and nothing else.
-- `number` where the entry is a number and nothing else.
local function entryOf(text)
    local key, rest = keyOf(text)
    rest = unpriced(rest)
    local entry = key or {}
    entry.text, entry.readings = entry.name or text, readings(rest)
    if key == nil then
        entry.number = rest:find("^%d+$") and tonumber(rest) or nil
    else
        entry.qty = whole((rest:match("^[%(:=%-xX%s]*(%d[%d%.,]*)[%)xX:%s]*$")))
        if entry.retailKey then entry.qty = whole((rest:match("^(%d+)%s+"))) or entry.qty end
    end
    return entry
end

--- One line as the player typed it, read whole: entryOf's shape, or nil for a text of no words.
function T.entry(text)
    if type(text) ~= "string" then return nil end
    text = trim(clean(text:sub(1, T.MAX_BYTES)))
    if text == "" then return nil end
    return entryOf(text)
end

--- How many of its item an entry asks for, where the item is known and `is(name)` answers whether a name
--- is its own: that reading says it (a name alone asks for no number, nil), else the first with a number
--- in an amount's own form: one after other words ("lvl 20") is none.
function T.qtyOf(entry, is)
    if entry.qty ~= nil then return entry.qty end
    for _, reading in ipairs(entry.readings) do
        if is(reading.name) then return reading.qty end
    end
    for _, reading in ipairs(entry.readings) do
        if reading.qty ~= nil and not reading.loose then return reading.qty end
    end
    return nil
end

-- ── A list ──────────────────────────────────────────────────────────────────

-- `row` cut before each of `places`. A piece of no letters but an amount's x is no item: the cut after it was
-- none.
local function cut(row, places)
    local out, from = {}, 1
    for index = 1, #places + 1 do
        local at = places[index] or #row + 1
        local piece = row:sub(from, at - 1):match("^[%s,]*(.-)[%s,]*$")
        local last = out[#out]
        if last ~= nil and (not last:find(LETTER) or last:find("^%d[%d%.,]*%s*[xX]$")) then
            out[#out] = last .. " " .. piece
        elseif piece ~= "" then
            out[#out + 1] = piece
        end
        from = at
    end
    return out
end

-- A row parted after each of its keys, or before each where it opens on one.
local function atKeys(row)
    local places, at = {}, 1
    local opens = keyAt(row, 1) == 1
    while true do
        local from, last = keyAt(row, at)
        if from == nil then return cut(row, places) end
        if opens and from > 1 then places[#places + 1] = from end
        if not opens and last < #row then places[#places + 1] = last + 1 end
        at = last + 1
    end
end

-- A row parted at its amounts: a one-line box may let the line breaks of a paste go ("40 Linen
-- Cloth40 Silk Cloth").
local function atAmounts(row)
    local places = {}
    if row:find("^%d") then
        -- The amount leads: a new one starts after a name, whatever stands between them.
        for from in row:gmatch("[%a\128-\255%)%]]()%s*%d+[xX]?%s+[%a\128-\255%[\"]") do
            places[#places + 1] = from
        end
    else
        for from in row:gmatch("%s[xX]%s*%d+()%s*[%a\128-\255%[\"]") do places[#places + 1] = from end
        if #places == 0 then
            for from in row:gmatch("[%a\128-\255%)%]]%s+%d+()%u%l") do places[#places + 1] = from end
        end
        -- "Silk Cloth: 40 Wool Cloth: 20", the last amount at the end.
        if #places == 0 and row:find(":%s*%d+[xX]?$") then
            for from in row:gmatch(":%s*%d+[xX]?()%s*[%a\128-\255%[\"]") do places[#places + 1] = from end
        end
    end
    return cut(row, places)
end

-- The cells between a row's commas. A thousand and a link's name keep theirs, and a cell that is a
-- number beside a name with none is that name's amount.
local function atCommas(row)
    local cells, tail = {}, "(" .. LETTER .. "%s+[xX]?)(%d%d?%d?),(%d%d%d)"
    local held = row:gsub("|h%[.-%]|h", function(name) return (name:gsub(",", "\2")) end)
        :gsub("%f[%d](%d%d?%d?),(%d%d%d)(%s*[xX]?%s+[^%d%s])", "%1%2%3")
        :gsub(tail .. "(%s*,)", "%1%2%3%4"):gsub(tail .. "%s*$", "%1%2%3")
    for cell in (held .. ","):gmatch("([^,]*),") do
        cell = trim((cell:gsub("\2", ",")))
        if cell ~= "" then cells[#cells + 1] = cell end
    end
    local out, lead = {}, nil
    for index, cell in ipairs(cells) do
        local last, after = out[#out], cells[index + 1]
        local alone, named = cell:find("^%d+$") ~= nil, last ~= nil and last:find(LETTER) ~= nil
        if alone and named and atHead(last) == nil and atTail(last) == nil and keyAt(last, 1) == nil then
            out[#out] = last .. " x" .. cell
        elseif alone and (last == nil or named) and after ~= nil and after:find("^" .. LETTER)
            and atTail(after) == nil and keyAt(after, 1) == nil then
            lead = cell
        else
            out[#out + 1] = (lead ~= nil and lead .. " " or "") .. cell
            lead = nil
        end
    end
    return out
end

-- The entries a row's keys, commas or amounts part it into, or nil where it is one. A row whose keys
-- all stand in brackets is one T.write wrote: a name in it keeps its commas.
local function piecesOf(row)
    local out = {}
    local function plain(text)
        for _, cell in ipairs(atCommas(text)) do
            local keys = keyCount(cell)
            for _, piece in ipairs(keys >= 2 and atKeys(cell) or keys == 0 and atAmounts(cell) or { cell }) do
                out[#out + 1] = piece
            end
        end
    end
    local keys, _, written = keyCount(row), row:gsub(WRITTEN, "")
    local _, retail = row:gsub(RETAIL, "")
    if keys > 0 and written + retail == keys then
        for _, piece in ipairs(atKeys(row)) do
            if keyCount(piece) > 0 then out[#out + 1] = piece else plain(piece) end
        end
    else
        plain(row)
    end
    return #out >= 2 and out or nil
end

-- Whether names in `text` have their amounts after a colon ("Silk Cloth: 40"), its item keys aside.
local function countsAfterColon(text)
    local plain = text:gsub(LINK, ""):gsub(ADDRESS, ""):gsub(KEY, ""):gsub(RETAIL, "")
    return plain:find(":%s*%d+[xX]?%f[^%w]") ~= nil or plain:find(":%s*%d+%u%l") ~= nil
end

-- Whether the first entry of `text` names something and has no amount after a colon, its price and a remark in
-- brackets aside. Else an amount opens it that belongs to the words before ("Silk Cloth: 40 at 2s").
local function opensOnAnItem(text)
    local first = unpriced((text:match("^[^,]*"):gsub("%s*%([^()]*%a[^()]*%)", "")))
    return first:gsub("^%d[%d%.,]*%s*[xX]?%f[%W]", ""):find(LETTER) ~= nil and not countsAfterColon(first)
end

-- A list's name written before its first item on the row it stands on ("Raid: 40 Silk Cloth"), and the rest.
-- Where the items carry their keys the name ends at the last such colon before the first of them.
local function titled(row)
    local key, retail = row:find(WRITTEN), row:find(RETAIL)
    if retail and (not key or retail < key) then key = retail end
    local title, rest, from = nil, row, 1
    while title == nil or key ~= nil do
        local at = row:find(":%s*%d+[xX]?%s", from)
        if at == nil or (key ~= nil and at > key) then break end
        local before = trim(row:sub(1, at - 1))
        -- A colon inside an item's key ends no name.
        if before ~= "" and not before:find("%f[%w][iI]$") and not before:find("%f[%w][iI]:%d+$")
            and not before:find("[iI]tem$") then
            title, rest = before, trim(row:sub(at + 1))
        end
        from = at + 1
    end
    -- Then what stands before the colon is an item too, with its amount after it.
    if key == nil and title ~= nil and not opensOnAnItem(rest) then return nil, row end
    return title, rest
end

local function noName() return false end

--- A text as a list: `{ title, rows, count }`. A row is an entry (`T.entry`'s shape), with `parts`, the
--- entries it is where it is not one item whole; `count` how many entries there are at most. `title` is
--- set where the text says which words name the list: before a colon on the first item's row, or a first
--- row ending in one (a later such row is a heading, and no item). A first row of one entry with neither an
--- amount nor a key has `maybeTitle`, the name it gives the list unless it is an item.
function T.read(text)
    local out = { rows = {}, count = 0 }
    if type(text) ~= "string" then return out end
    text = trim((clean(text:sub(1, T.MAX_BYTES)):gsub("\r\n?", "\n"):gsub(";", "\n")))
    local first, later = text:match("^([^\n]*)(.*)$")
    if later == "" or not first:find(":%s*$") and not countsAfterColon(later) then
        out.title, first = titled(trim(first))
        text = first .. later
    end
    for row in text:gmatch("[^\n]+") do
        row = trim(row):gsub("^[%-%*]%s+", ""):gsub("^\226\128\162%s*", ""):gsub("^%d+[%.%)]%s+", "")
        local entry = entryOf(row)
        if entry.id == nil and row:find("%S%s*:$") then
            if #out.rows == 0 and out.title == nil then out.title = row:match("^(.-)%s*:$") end
        elseif entry.id ~= nil or #entry.readings > 0 then
            local parts = {}
            for _, piece in ipairs(piecesOf(row) or {}) do
                local part = entryOf(piece)
                -- A price between two commas is no item.
                if part.id ~= nil or #part.readings > 0 then parts[#parts + 1] = part end
            end
            if #parts == 1 then entry = parts[1] elseif #parts > 1 then entry.parts = parts end
            out.rows[#out.rows + 1] = entry
            out.count = out.count + math.max(1, #parts)
        end
    end
    local head = out.rows[1]
    if out.title == nil and out.count >= 2 and head.parts == nil and head.id == nil and head.number == nil
        and T.qtyOf(head, noName) == nil then
        head.maybeTitle = head.text
    end
    return out
end

--- A list as text: its name, then one item a line, "40 Silk Cloth (i:4306)", so it reads in every
--- language and comes back through T.read whole, its line breaks kept or not. `rows`: `{ itemId, qty,
--- name, suffix? }`.
function T.write(name, rows)
    local out = { name .. ":" }
    for index, row in ipairs(rows) do
        local version = tonumber(row.suffix) or 0
        out[index + 1] = row.retailKey and ("%d %s (%s)"):format(row.qty, row.name, row.retailKey)
            or version > 0 and ("%d %s (i:%d:%d)"):format(row.qty, row.name, row.itemId, version)
            or ("%d %s (i:%d)"):format(row.qty, row.name, row.itemId)
    end
    return table.concat(out, "\n")
end
