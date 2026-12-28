-- MailOnWay.lua — Retail and WoW Forever only (no other manifest lists this file): what the player
-- mailed to a character of their own, counted for that character from the game's own answer to the
-- send until its mailbox is next read, so no total falls by a letter to oneself. The goods of an
-- auction that was cancelled or ran out are such a letter too, to the character whose auction it was.
--
-- The letters are a text of their own in the receiver's Dashboard snapshot (Dashboard.lua's note
-- "onWay"), which claims no reading of its mailbox and moves no stamp. A letter counts while it is
-- newer than the receiver's last mailbox reading and younger than the thirty days the game keeps
-- it; one a reading has replaced stays, dated, for the charts, which show its worth on the way from
-- the hour it was sent to the hour it was read. A letter with a charge on it is left out: its goods
-- may come back. So is a name that is not exactly one of the player's characters.
local _, BBB = ...

local HOUR, DAY = 3600, 86400

local W = {
    VERSION = "1",
    -- The game deletes or returns a letter after thirty days.
    LIFE = 30 * DAY,
    -- The most one receiver's letters take of its snapshot's budget. Past it the read ones go
    -- first, then the oldest.
    BYTES = 16000,
    -- Two readings of one returned letter's end differ by less than this many seconds.
    SAME_END = 600,
    COPPER = 2 ^ 53,
    COUNT = 10000000,
}

local function callable(value) return type(value) == "function" end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

local function whole(value, low, high)
    local n = tonumber(BBB.PlainValue(value))
    if n == nil or n ~= n or n < low or n >= high or n ~= math.floor(n) then return nil end
    return n
end

-- ── The letters as one text ─────────────────────────────────────────────────
--
-- "1~<letter>;<letter>~<end>,<end>". A letter is `<sent>,<read or empty>,<copper>,<items>`; letters
-- of one hour share an entry, whose `<sent>` is "<first>-<last>". Items are `<id>.<count>` joined
-- by "/". The ends are those of returned letters already taken off. Numbers go through %.0f because
-- the client's %d casts to 32 bits.

local function num(n) return ("%.0f"):format(n) end

local function unpackItems(text)
    local items = {}
    for id, count in text:gmatch("(%d+)%.(%d+)") do
        id, count = whole(id, 1, 2 ^ 31), whole(count, 1, W.COUNT)
        if id and count then items[id] = { count = count } end
    end
    return items
end

local function packItems(items)
    local ids = {}
    for id in pairs(items) do ids[#ids + 1] = id end
    table.sort(ids)
    for i, id in ipairs(ids) do ids[i] = num(id) .. "." .. num(items[id].count) end
    return table.concat(ids, "/")
end

--- `from` is the first letter's time in an entry that holds several. Unreadable text gives an empty
--- model.
function W.unpack(text)
    local model = { letters = {}, back = {} }
    if type(text) ~= "string" then return model end
    local version, letters, back = text:match("^([^~]*)~([^~]*)~([^~]*)$")
    if version ~= W.VERSION then return model end
    for sent, read, copper, items in letters:gmatch("([%d%-]+),(%d*),(%d+),([^,;]*)") do
        local from, at = sent:match("^(%d+)%-(%d+)$")
        at, copper = whole(at or sent, 1, W.COPPER), whole(copper, 0, W.COPPER)
        if at and copper then
            model.letters[#model.letters + 1] = { at = at, from = whole(from, 1, W.COPPER),
                read = whole(read, 1, W.COPPER), copper = copper, items = unpackItems(items) }
        end
    end
    for stamp in back:gmatch("%d+") do
        model.back[#model.back + 1] = whole(stamp, 1, W.COPPER)
    end
    return model
end

--- The model as text without what has run out, or nil where nothing is left.
function W.pack(model, now)
    local kept, back, bytes = {}, {}, 0
    for _, letter in ipairs(model.letters) do
        if now - letter.at < W.LIFE and (letter.copper > 0 or next(letter.items) ~= nil) then
            local text = (letter.from and num(letter.from) .. "-" or "") .. num(letter.at) .. ","
                .. (letter.read and num(letter.read) or "") .. "," .. num(letter.copper) .. ","
                .. packItems(letter.items)
            kept[#kept + 1] = { at = letter.at, read = letter.read, text = text }
            bytes = bytes + #text + 1
        end
    end
    for _, ends in ipairs(model.back) do
        if ends > now then back[#back + 1] = num(ends) end
    end
    if #kept == 0 and #back == 0 then return nil end
    table.sort(kept, function(a, b)
        if (a.read == nil) ~= (b.read == nil) then return a.read ~= nil end
        return a.at < b.at
    end)
    while bytes > W.BYTES do bytes = bytes - #table.remove(kept, 1).text - 1 end
    table.sort(kept, function(a, b) return a.at < b.at end)
    for i, letter in ipairs(kept) do kept[i] = letter.text end
    return W.VERSION .. "~" .. table.concat(kept, ";") .. "~" .. table.concat(back, ",")
end

-- A mailbox reading answers for every letter sent before it: those stop counting as on the way.
function W.settle(model, readAt)
    for _, letter in ipairs(model.letters) do
        if letter.read == nil and letter.at <= readAt then letter.read = readAt end
    end
    return model
end

-- Letters of one hour share an entry, since the charts count hours. The entry keeps its first
-- letter's time because any of them may come back.
function W.add(model, at, copper, items)
    local into
    for _, letter in ipairs(model.letters) do
        if letter.read == nil and math.floor(letter.at / HOUR) == math.floor(at / HOUR) then into = letter end
    end
    if into == nil then
        into = { at = at, copper = 0, items = {} }
        model.letters[#model.letters + 1] = into
    end
    local from = math.min(into.from or into.at, at)
    into.at = math.max(into.at, at)
    into.from = from < into.at and from or nil
    into.copper = into.copper + copper
    for id, count in pairs(items) do
        local held = into.items[id]
        into.items[id] = { count = math.min((held and held.count or 0) + count, W.COUNT - 1) }
    end
end

-- Takes a returned letter, due to end at `ends`, off the oldest entry sent before its return that
-- holds all of it. Answers whether one did.
function W.takeBack(model, ends, copper, items)
    local returnedAt = ends - W.LIFE
    for _, letter in ipairs(model.letters) do
        local fits = letter.read == nil and (letter.from or letter.at) <= returnedAt + W.SAME_END
            and letter.copper >= copper
        for id, count in pairs(fits and items or {}) do
            local held = letter.items[id]
            if held == nil or held.count < count then fits = false end
        end
        if fits then
            letter.copper = letter.copper - copper
            for id, count in pairs(items) do
                local held = letter.items[id]
                held.count = held.count - count
                if held.count == 0 then letter.items[id] = nil end
            end
            return true
        end
    end
    return false
end

-- ── What the Dashboard asks ─────────────────────────────────────────────────

--- The letters a chart or a total may count at `now`. `read` is nil while a letter is still on its
--- way.
function BBB:MailOnWayLetters(text, readAt, now)
    local out = {}
    if type(text) ~= "string" or type(now) ~= "number" then return out end
    for _, letter in ipairs(W.settle(W.unpack(text), tonumber(readAt) or 0).letters) do
        if now - letter.at < W.LIFE then
            local rows = {}
            for id, item in pairs(letter.items) do rows[#rows + 1] = { id, item.count } end
            table.sort(rows, function(a, b) return a[1] < b[1] end)
            out[#out + 1] = { at = letter.at, read = letter.read, copper = letter.copper, rows = rows }
        end
    end
    return out
end

--- The text after the receiver's mailbox was read at `readAt` (nil for never), or nil where nothing is left.
function BBB:MailOnWaySettled(text, readAt, now)
    if type(text) ~= "string" or type(now) ~= "number" then return nil end
    local model = W.unpack(text)
    -- One filed ahead of the clock was sent by now, or no reading would answer for it until then.
    for _, letter in ipairs(model.letters) do letter.at = math.min(letter.at, now) end
    return W.pack(W.settle(model, tonumber(readAt) or 0), now)
end

--- What is on its way to a character: `{ [itemId] = count }`.
function BBB:MailOnWayCounts(key)
    local out = {}
    for _, letter in ipairs(self:MailOnWayLetters(ask("DashboardNote", key, "onWay"),
        ask("DashboardMailReadAt", key), ask("ServerNow"))) do
        if letter.read == nil then
            for _, row in ipairs(letter.rows) do out[row[1]] = (out[row[1]] or 0) + row[2] end
        end
    end
    return out
end

-- ── What is filed ───────────────────────────────────────────────────────────

-- Applies `change` to the letters on their way to `key`, and saves only where it answers true.
local function edit(key, now, change)
    local model = W.settle(W.unpack(ask("DashboardNote", key, "onWay")), ask("DashboardMailReadAt", key) or 0)
    if change(model) ~= true then return false end
    return ask("DashboardKeepNote", key, "onWay", W.pack(model, now)) == true
end

local function goodsOf(letter)
    local items = {}
    for id, count in pairs(type(letter.items) == "table" and letter.items or {}) do
        id, count = whole(id, 1, 2 ^ 31), whole(count, 1, W.COUNT)
        if id and count then items[id] = count end
    end
    return whole(letter.money, 0, W.COPPER) or 0, items
end

--- Files a letter the game accepted, when it went to another of the player's characters: `{
--- recipient, items = { [itemId] = count }, money, cod }`. Answers whether it was filed.
function BBB:MailOnWayNote(letter)
    if type(letter) ~= "table" or whole(letter.cod, 0, W.COPPER) ~= 0 then return false end
    local copper, items = goodsOf(letter)
    local now = ask("ServerNow")
    if type(now) ~= "number" or (copper == 0 and next(items) == nil) then return false end
    local to = ask("OwnCharacterNamed", letter.recipient)
    if type(to) ~= "table" or to.self then return false end
    return edit(to.key, now, function(model)
        W.add(model, math.floor(now), copper, items)
        return true
    end)
end

--- `count` of `itemId`, the goods of an auction of the character playing that the game said was cancelled or
--- ran out: the auction house mails them back, so they are on their way to this mailbox. Answers whether
--- they were filed.
function BBB:MailOnWayBack(itemId, count)
    local key, now = ask("GetCharacterKey"), ask("ServerNow")
    itemId, count = whole(itemId, 1, 2 ^ 31), whole(count, 1, W.COUNT)
    if type(key) ~= "string" or type(now) ~= "number" or itemId == nil or count == nil then return false end
    return edit(key, now, function(model)
        W.add(model, math.floor(now), 0, { [itemId] = count })
        return true
    end)
end

--- Takes the player's own letters that came back to this mailbox off what is on its way, since they
--- are counted in this mailbox now.
function BBB:MailOnWayReturned(letters)
    local now, byKey = ask("ServerNow"), {}
    if type(letters) ~= "table" or type(now) ~= "number" then return end
    for _, letter in ipairs(letters) do
        if letter.returned and letter.cod == 0 and letter.ends ~= nil and not letter.partial then
            local copper, items = goodsOf(letter)
            local from = (copper > 0 or next(items) ~= nil) and ask("OwnCharacterNamed", letter.sender) or nil
            if type(from) == "table" and not from.self then
                byKey[from.key] = byKey[from.key] or {}
                table.insert(byKey[from.key], { ends = letter.ends, copper = copper, items = items })
            end
        end
    end
    for key, returned in pairs(byKey) do
        edit(key, now, function(model)
            -- A returned letter already taken off is known by its end; each stored end answers for
            -- one letter.
            local known, changed = {}, false
            for _, letter in ipairs(returned) do
                local seen
                for i, ends in ipairs(model.back) do
                    if not known[i] and math.abs(ends - letter.ends) <= W.SAME_END then seen = i end
                end
                if seen ~= nil then
                    known[seen] = true
                elseif W.takeBack(model, letter.ends, letter.copper, letter.items) then
                    model.back[#model.back + 1] = letter.ends
                    known[#model.back], changed = true, true
                end
            end
            return changed
        end)
    end
end
