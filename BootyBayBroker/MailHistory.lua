-- The mail this character opened and sent, for the Mail page's Opened and Sent lists. `mailHistory`
-- (BootyBayBrokerCharDB) is the player's own record: never uploaded, and only read from the client.
-- How a take is told from a letter that was returned, deleted or expired:
-- docs/addon/merchant-loot-mail.md.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Call it when the text is shown: the locale table loads after this file.
local label = BBB.LocaleLabel

-- Rows one character keeps. The ceiling is what the saved-file budget was measured with.
BBB.MAIL_HISTORY_MAX = BBB.MAIL_HISTORY_MAX or 500
local ROWS_CEILING = 500

local SV_GLOBAL = "BootyBayBrokerCharDB"
local PARTY_BYTES = 64
-- As CHARACTER_NAME_MAX_BYTES in Constants.lua.
local OWNER_BYTES = 96
local SUBJECT_BYTES = 128
local MAX_COPPER = 2 ^ 53
local MAX_COUNT = 2147483647
-- Attachment slots read per letter.
local MAX_SLOTS = 16
-- Unanswered takes one mailbox visit remembers.
local MAX_STAGES = 64
-- How long after the mailbox closes a rise of the purse can still answer a take.
local LATE_SECONDS = 5
-- How long the reading made at the Send press may stand in for the send's own.
local PRESS_SECONDS = 5
-- How long after a take a nameless failure may still be its own.
local DOUBT_SECONDS = 10
local SEP = "\30"
-- One of several letters for a purchase already booked in full. No row has this letter's quantity.
local PART_MARK = 1

local KINDS = { sale = true, won = true, returned = true, player = true, system = true }

-- The client's own subjects for the mail an auction house sends, each a kind; third, how an auction
-- of the player's own ended whose goods the letter brings back.
local SUBJECT_KINDS = {
    { "AUCTION_SOLD_MAIL_SUBJECT", "sale" },
    { "AUCTION_WON_MAIL_SUBJECT", "won" },
    { "AUCTION_EXPIRED_MAIL_SUBJECT", "returned", "expired" },
    { "AUCTION_REMOVED_MAIL_SUBJECT", "returned", "cancelled" },
    { "AUCTION_OUTBID_MAIL_SUBJECT", "returned" },
}

local function callable(value) return type(value) == "function" end

local function whole(value, low, high)
    local n = tonumber(value)
    if not n or n ~= n or n ~= math.floor(n) or n < low or n > high then return nil end
    return n
end

local function copper(value) return whole(value, 0, MAX_COPPER - 1) or 0 end

-- Nil for a secret value too, which Retail may hand over.
local function readable(value)
    local isSecret = rawget(_G, "issecretvalue")
    if callable(isSecret) then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

-- Cut to `bytes` without splitting a UTF-8 character.
local function clip(text, bytes)
    if #text <= bytes then return text end
    local cut = bytes
    while cut > 0 do
        local byte = text:byte(cut + 1)
        if byte == nil or byte < 0x80 or byte >= 0xC0 then break end
        cut = cut - 1
    end
    return text:sub(1, cut)
end

local function text(value, bytes)
    local held = readable(value)
    return held and clip(held, bytes) or nil
end

local function frameNow()
    local fn = rawget(_G, "GetTime")
    if not callable(fn) then return nil end
    local ok, value = pcall(fn)
    if ok and type(value) == "number" and value == value then return value end
    return nil
end

local function serverNow(self)
    if not callable(self.ServerNow) then return nil end
    local ok, now = pcall(self.ServerNow, self)
    if ok and type(now) == "number" and now == now and now > 0 then return math.floor(now) end
    return nil
end

local function linkId(link)
    local containers = BBB.Containers
    if type(link) ~= "string" or type(containers) ~= "table"
        or not callable(containers.ParseItemLink) then
        return nil
    end
    local ok, id = pcall(containers.ParseItemLink, link)
    return ok and whole(id, 1, MAX_COUNT) or nil
end

local function charDb(create)
    local db = rawget(_G, SV_GLOBAL)
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G[SV_GLOBAL] = db
    end
    return db
end

local function liveName()
    if not callable(BBB.GetPlayerName) then return nil end
    local ok, name = pcall(BBB.GetPlayerName, BBB)
    if not (ok and type(name) == "string" and name ~= "" and #name <= OWNER_BYTES) then
        return nil
    end
    return name
end

-- A store that cannot be read is refused, never replaced: it is the player's record. A new one is
-- stamped with the character's name (Retail and WoW Forever), because a character file copied to
-- another character brings the store along; without a readable name none is written.
local function historyStore(create)
    if create and BBB.FIRST_OPEN == true and liveName() == nil then return nil end
    local db = charDb(create)
    if db == nil then return nil end
    local store = db.mailHistory
    if store == nil then
        if not create then return nil end
        store = { v = 1, rows = {} }
        if BBB.FIRST_OPEN == true then store.owner = liveName() end
        db.mailHistory = store
    end
    if type(store) ~= "table" or type(store.rows) ~= "table" then return nil end
    return store
end

local function rowCap()
    return math.max(1, math.min(math.floor(BBB.StoredBound(BBB.MAIL_HISTORY_MAX, 500)),
        ROWS_CEILING))
end

-- This session's rows are never dropped at the cap. `sessionRefused` counts the letters refused for
-- that reason, which the page's note says.
local sessionRows, sessionRefused = 0, 0
-- Moves as a row is added or a take fills one (BBB:MailHistorySerial).
local moves = 0

-- `{ [itemId] = count }` as "id:count,id:count", ids ascending.
local function packItems(items)
    if type(items) ~= "table" then return nil end
    local ids = {}
    for id, count in pairs(items) do
        if count > 0 then ids[#ids + 1] = id end
    end
    if #ids == 0 then return nil end
    table.sort(ids)
    local parts = {}
    for i, id in ipairs(ids) do parts[i] = ("%.0f:%.0f"):format(id, items[id]) end
    return table.concat(parts, ",")
end

local function unpackItems(packed)
    if type(packed) ~= "string" or #packed > 512 then return nil end
    local out, n = {}, 0
    for id, count in packed:gmatch("(%d+):(%d+)") do
        id, count = whole(id, 1, MAX_COUNT), whole(count, 1, MAX_COUNT)
        if id == nil or count == nil then return nil end
        out[#out + 1] = { itemId = id, count = count }
        n = n + 1
        if n > MAX_SLOTS * 2 then return nil end
    end
    return out
end

-- One stored row as a read, or nil for a row this build cannot read (skipped, never
-- repaired). `since` is the store's (writeSent).
local function readRow(row, index, since)
    if type(row) ~= "table" then return nil end
    local kind = (row.k == "o" and "opened") or (row.k == "s" and "sent") or nil
    local at = whole(row.at, 1, 2 ^ 40)
    if kind == nil or at == nil then return nil end
    local party = type(row.who) == "string" and clip(row.who, PARTY_BYTES) or ""
    local subject = type(row.sub) == "string" and clip(row.sub, SUBJECT_BYTES) or ""
    local items = nil
    if row.i ~= nil then
        items = unpackItems(row.i)
        if items == nil then return nil end
    end
    local count = 0
    for _, item in ipairs(items or {}) do count = count + item.count end
    if items == nil then count = whole(row.n, 0, MAX_SLOTS) or 0 end
    local quantity = kind == "opened" and row.t == "won" and items and #items == 1
        and whole(row.q, count + 1, MAX_COUNT) or nil
    return {
        index = index, kind = kind, at = at, party = party, subject = subject,
        money = whole(row.c, 0, MAX_COPPER - 1) or 0,
        cod = whole(row.cod, 0, MAX_COPPER - 1) or 0,
        letterKind = (kind == "opened" and KINDS[row.t]) and row.t or nil,
        made = kind == "sent" and row.t == "list" or nil,
        counted = kind == "sent" and at >= (whole(since, 1, 2 ^ 40) or math.huge) or nil,
        items = items, itemCount = count,
        invoiceCount = quantity, beforeTake = quantity and whole(row.u, count, quantity) or nil,
        -- Set by `R.mark`: when the ledger row that accounts for this mail was booked, and whether
        -- a row was rebuilt from it.
        bookedAt = whole(row.b, 1, 2 ^ 40), rebuilt = row.r == true or nil,
    }
end

-- The newest pane the Mail section built.
local livePane = nil

local function announce()
    local pane = livePane
    if pane ~= nil and callable(pane.RowsChanged) then pcall(pane.RowsChanged, pane) end
end

-- A row leaves for good, for room: what goods cost keeps what the letter moved (LedgerProfit.lua).
local function letGo(row, since)
    local letter = readRow(row, 1, since)
    if letter ~= nil and callable(BBB.LedgerLetterLeft) then pcall(BBB.LedgerLetterLeft, BBB, letter) end
end

-- Answers the stored row, or nil where the cap refused it.
local function append(row)
    local store = historyStore(true)
    if store == nil then return nil end
    local rows = store.rows
    local limit = rowCap()
    while #rows >= limit do
        if #rows - sessionRows <= 0 then
            sessionRefused = math.min(sessionRefused + 1, MAX_COUNT)
            announce()
            return nil
        end
        letGo(table.remove(rows, 1), store.since)
    end
    rows[#rows + 1] = row
    sessionRows = math.min(sessionRows + 1, #rows)
    moves = moves + 1
    return row
end

-- A content is `{ money, cod, items, count }`: `items` by id, nil where the client named none, and
-- then `count` says how many attachments there were.
local function emptyContent(content)
    if content.money > 0 or content.cod > 0 or content.count > 0 then return false end
    return next(content.items or {}) == nil
end

local function countOf(items)
    local n = 0
    for _, count in pairs(items or {}) do n = n + count end
    return n
end

-- A row sums what every take on its letter handed over.
local function paint(state)
    local money, cod, count, items, known = 0, 0, 0, {}, true
    for _, part in pairs(state.parts) do
        money = money + part.money
        cod = cod + part.cod
        if part.items == nil then
            known = false
            count = count + part.count
        else
            for id, n in pairs(part.items) do items[id] = (items[id] or 0) + n end
        end
    end
    local row = state.row
    row.c = math.min(money, MAX_COPPER - 1)
    row.cod = math.min(cod, MAX_COPPER - 1)
    if known then
        row.i, row.n = packItems(items), nil
    else
        row.i, row.n = nil, math.min(count + countOf(items), MAX_SLOTS)
    end
    -- Keep the original quantity only while the player has taken less than the invoice.
    local units = countOf(items)
    row.q = known and not row.b and whole(state.invoiceCount, units + 1, MAX_COUNT) or nil
    row.u = row.q and whole(state.beforeTake, units, row.q) or nil
    moves = moves + 1
end

-- - `total`: the character's mail count at the last walk.
-- - `owed`: letters that count says left and no walk saw leave; negative while the walks are ahead.
-- - `answered`: the gold of each answered take, in order; `claimedGold` is their sum, `gained` the
--   sum of all `rises`.
-- - `failures`: the mail results in `results` that failed and named no item.
-- - `asking`: the frame in which the take-money dialog last asked, until the next take.
local function freshVisit()
    return { snapshot = nil, stages = {}, total = nil, owed = 0, purse = nil, rises = {},
        gained = 0, answered = {}, claimedGold = 0, lateUntil = nil, results = 0, failures = 0,
        opened = {}, movedAt = nil, successes = 0, deletes = 0, leaving = {}, lost = 0, others = 0,
        othersTold = 0, ownLeft = 0, unanswered = 0 }
end

local visit = freshVisit()

-- MailNotices.lua (Retail and WoW Forever) sums a visit once its takes go quiet.
local function tellNotices(name)
    if callable(BBB[name]) then pcall(BBB[name], BBB) end
end

local function resetVisit()
    if #visit.opened > 0 then tellNotices("MailVisitEnded") end
    visit = freshVisit()
end

local function familyOf(sender, subject) return sender .. SEP .. subject end

local function identityOf(letter)
    return familyOf(letter.sender, letter.subject) .. SEP .. letter.money .. SEP
        .. letter.cod .. SEP .. letter.count
end

local function subjectPattern(global)
    local form = readable(rawget(_G, global))
    if form == nil then return nil end
    local escaped = form:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
    escaped = escaped:gsub("%%%%s", "(.+)")
    return "^" .. escaped .. "$"
end

-- A letter with a reply button is never the auction house's, whatever its subject says.
local function kindOfHeader(letter)
    if not letter.canReply then
        for _, pair in ipairs(SUBJECT_KINDS) do
            local pattern = subjectPattern(pair[1])
            if pattern and letter.subject:match(pattern) then return pair[2] end
        end
    end
    if letter.returned then return "returned" end
    if letter.isGM then return "system" end
    if letter.canReply then return "player" end
    return "system"
end

-- The invoice is surer than the subject, where the client reads one.
local function kindOf(index, letter)
    local reader = BBB.ReadInboxInvoice
    if callable(reader) then
        local ok, invoice = pcall(reader, index)
        local kind = ok and type(invoice) == "table" and invoice.invoiceType or nil
        if kind == "seller" or kind == "seller_temp_invoice" then return "sale" end
        if kind == "buyer" then return "won" end
    end
    return kindOfHeader(letter)
end

-- `items` stays nil where the client did not name every attachment.
local function normalize(raw)
    if type(raw) ~= "table" then return nil end
    local letter = {
        index = whole(raw.index, 1, 1000), ends = whole(raw.ends, 1, MAX_COPPER - 1),
        sender = text(raw.sender, PARTY_BYTES) or "",
        subject = text(raw.subject, SUBJECT_BYTES) or "",
        money = copper(raw.money), cod = copper(raw.cod),
        count = whole(raw.count, 0, MAX_SLOTS) or 0,
        returned = raw.returned == true, canReply = raw.canReply == true,
        isGM = raw.isGM == true,
    }
    if type(raw.items) == "table" and not raw.partial then
        letter.items = {}
        for id, n in pairs(raw.items) do
            id, n = whole(id, 1, MAX_COUNT), whole(n, 1, MAX_COUNT)
            if id and n then letter.items[id] = n end
        end
    end
    letter.family = familyOf(letter.sender, letter.subject)
    letter.identity = identityOf(letter)
    return letter
end

local function sameItems(a, b)
    if a.items == nil or b.items == nil then return a.items == b.items end
    for id, n in pairs(a.items) do if b.items[id] ~= n then return false end end
    for id, n in pairs(b.items) do if a.items[id] ~= n then return false end end
    return true
end

-- Whether `now` can be `was` after a take. A take hands over all of a letter's gold or none, and
-- whole attachments.
local function shrunkFrom(now, was)
    if now.money ~= was.money and now.money ~= 0 then return false end
    if now.count > was.count then return false end
    if now.cod > 0 and now.cod ~= was.cod then return false end
    if now.items ~= nil and was.items ~= nil then
        if now.count == was.count then return sameItems(now, was) end
        for id, n in pairs(now.items) do
            if n > (was.items[id] or 0) then return false end
        end
    end
    return true
end

-- `now` is nil where the whole letter went.
local function leftBetween(was, now)
    local content = {
        money = was.money - (now and now.money or 0),
        cod = (was.cod > 0 and (now == nil or now.cod == 0)) and was.cod or 0,
        count = math.max(0, was.count - (now and now.count or 0)),
    }
    if was.items ~= nil and (now == nil or now.items ~= nil) then
        content.items = {}
        for id, n in pairs(was.items) do
            local gone = n - (now and now.items[id] or 0)
            if gone > 0 then content.items[id] = gone end
        end
        content.count = 0
    end
    return content
end

-- The last walk's reading of `letter`, or of one a take has lightened since: Open All takes a
-- letter's gold first, then one attachment at a time, and every part joins one row. The same index
-- wins.
local function snapshotLetter(letter, index)
    local same, shrunk = nil, nil
    for _, was in ipairs(visit.snapshot or {}) do
        if was.identity == letter.identity then
            if was.index == index then return was end
            same = same or was
        elseif same == nil and was.family == letter.family and shrunkFrom(letter, was)
            and (shrunk == nil or was.index == index) then
            shrunk = was
        end
    end
    return same or shrunk
end

-- The calls hooked, by name, and the Send button heard.
local hooked = {}
-- Calls made this session by anyone.
local takesMade, sendsMade = 0, 0
local takeAt = nil

local function newStage(letter, kind, content, link)
    local stage = {
        identity = letter.identity, family = letter.family, sender = letter.sender,
        subject = letter.subject, kind = kind, content = content, letter = link,
        confirmed = false, walkSeen = false, beforeGold = visit.gained, dated = letter.ends,
        -- Made since the last walk.
        recent = true,
    }
    local stages = visit.stages
    stages[#stages + 1] = stage
    while #stages > MAX_STAGES do table.remove(stages, 1) end
    return stage
end

local function sameExpiry(a, b, slack)
    return not a.ends or not b.ends or math.abs(a.ends - b.ends) <= (slack or 5)
end

-- A shifted click can see another sale at the same price. Prefer this letter's date and the earlier grant.
local function stageFor(letter, emptied)
    local first, best = nil, -1
    for _, stage in ipairs(visit.stages) do
        if stage.identity == letter.identity and not stage.walkSeen then
            local rank
            if stage.kind == "sale" then
                rank = stage.granted and 2 or (stage.emptiedAt or stage.departed) and 1 or 0
                local current = visit.snapshot[stage.slot]
                local same = sameExpiry(stage, letter)
                if (emptied or not same) and stage.fullAt == visit.results and not stage.emptiedAt
                    and current and current.identity == stage.identity and sameExpiry(stage, current) then
                    -- Another letter answered this request or went missing. This slot still holds its gold.
                    rank = -1
                elseif same then
                    rank = rank + 3
                end
            else
                local far = stage.dated and letter.ends and math.abs(stage.dated - letter.ends) or math.huge
                rank = far <= 5 and 12 - far or 0
            end
            -- Of clicks on one letter the answered one was paid.
            if stage.answered then rank = rank + (stage.kind == "sale" and 2.5 or 6) end
            if rank > best then first, best = stage, rank end
        end
    end
    return first
end

-- Books what a take handed over, once a take. `held` is the row of the letter it was on: a second
-- take on one letter joins its row, while one on an identical letter gets its own.
local function confirm(self, stage, content, held, before)
    local gold = content.money - content.cod
    if gold > 0 then
        visit.answered[#visit.answered + 1] = { gold = gold, before = stage.beforeGold, bundled = stage.bundled }
        visit.claimedGold = visit.claimedGold + gold
    end
    stage.confirmed = true
    local state = held
    if state == nil then
        if emptyContent(content) then return end
        local listed = before or stage.letter
        state = { parts = {}, kind = stage.kind, row = append({ k = "o", at = serverNow(self) or 1,
            who = stage.sender, sub = stage.subject, t = stage.kind, c = 0, cod = 0, b = stage.booked }) }
        state.beforeTake = listed and listed.items and countOf(listed.items)
            or (stage.empties and content.items and countOf(content.items)) or nil
        visit.opened[#visit.opened + 1] = state
    end
    stage.state = state
    state.invoiceCount = state.invoiceCount or stage.invoiceCount
    state.parts[stage] = content
    visit.movedAt = frameNow()
    tellNotices("MailVisitMoved")
    if state.row ~= nil then
        paint(state)
        announce()
    end
end

-- A post-hook runs before the server's answer reaches the inbox, so the letter still shows what the
-- call will take.
local function readSlot(index, slot)
    local get = rawget(_G, "GetInboxItem")
    if not callable(get) then return "unknown" end
    local probe = rawget(_G, "HasInboxItem")
    if callable(probe) then
        local ok, has = pcall(probe, index, slot)
        if ok and has == false then return "empty" end
    end
    local ok, name, itemID, _, count, _, _, isCurrency = pcall(get, index, slot)
    if not ok then return "unknown" end
    if name == nil and itemID == nil and count == nil then return "empty" end
    if isCurrency then return "empty" end
    local link = rawget(_G, "GetInboxItemLink")
    local id = whole(itemID, 1, MAX_COUNT)
    if id == nil and callable(link) then
        local linked, value = pcall(link, index, slot)
        if linked then id = linkId(value) end
    end
    local n = whole(count, 1, MAX_COUNT)
    if id == nil or n == nil then return "unknown" end
    return "item", id, n
end

local function readHeader(index, requireGold)
    local fn = rawget(_G, "GetInboxHeaderInfo")
    if not callable(fn) then return nil end
    local ok, _, _, sender, subject, money, cod, rawDays, count, _, returned, _, canReply, isGM =
        pcall(fn, index)
    if not ok then return nil end
    local plain = BBB.PlainValue
    sender, subject, money = plain(sender), plain(subject), plain(money)
    if requireGold and (not readable(sender) or not readable(subject)
        or whole(money, 0, MAX_COPPER - 1) == nil) then return nil end
    local days = tonumber((plain(rawDays)))
    local now = days and days >= 0 and days < 1000 and serverNow(BBB)
    return normalize({ index = index, sender = sender, subject = subject, money = money,
        ends = now and math.floor(now + days * 86400) or nil,
        cod = plain(cod), count = plain(count), returned = plain(returned), canReply = plain(canReply),
        isGM = plain(isGM) })
end

-- The client's mail counts, which move once a take is answered; nil where unreadable.
local function inboxCounts()
    local fn = rawget(_G, "GetInboxNumItems")
    if not callable(fn) then return nil end
    local ok, listed, held = pcall(fn)
    if not ok then return nil end
    listed, held = BBB.PlainValue(listed), BBB.PlainValue(held)
    if listed == nil or held == nil then return nil end
    return tostring(listed) .. "/" .. tostring(held), whole(listed, 0, 1000), listed == held, whole(held, 0, MAX_COUNT)
end

-- How far a listed letter is from a clicked one, in seconds of expiry. Another letter is endlessly far.
local function farFrom(stage, letter)
    if not letter or letter.identity ~= stage.identity and letter.identity ~= stage.after then return math.huge end
    local far = stage.dated and letter.ends and math.abs(stage.dated - letter.ends) or 0
    -- Of two alike, the one that stands as this click's letter should.
    return far + (letter.identity == (stage.emptiedAt and stage.after or stage.identity) and 0 or 0.5)
end

-- Whether the last walk listed another letter that reads like this one.
local function hasTwin(stage)
    local alike = 0
    for _, letter in ipairs(visit.snapshot or {}) do
        if letter.identity == stage.identity and farFrom(stage, letter) <= 5.5 then alike = alike + 1 end
    end
    return alike > 1
end

-- The letter that a take emptied has been deleted, and those below it moved up.
local function letterDeleted()
    local from = table.remove(visit.leaving, 1).slot
    visit.ownLeft = visit.ownLeft + 1
    for _, stage in ipairs(from and visit.stages or {}) do
        if stage.slot == from then
            stage.slot = nil
        elseif stage.slot and stage.slot > from then
            stage.slot = stage.slot - 1
        end
    end
end

-- How many letters have left the list, besides those told before since the last walk, whose loss pays no click: of a
-- kind that none was on, or emptied already.
local function lostOthers(listed, read)
    local clicked, missing, lost = {}, {}, 0
    for _, stage in ipairs(visit.stages) do
        clicked[stage.identity] = true
        if stage.after and not stage.empties then clicked[stage.after] = true end
    end
    for _, prior in ipairs(visit.snapshot or {}) do
        if not clicked[prior.identity] then missing[prior.identity] = (missing[prior.identity] or 0) + 1 end
    end
    for i = 1, listed do
        if read[i] == nil then read[i] = readHeader(i, true) or false end
        local left = read[i] and missing[read[i].identity] or 0
        if left > 0 then missing[read[i].identity] = left - 1 end
    end
    for _, left in pairs(missing) do lost = lost + left end
    -- A letter that a click of this visit emptied has its own reason to leave.
    local new = math.max(0, lost - visit.othersTold - visit.ownLeft)
    visit.othersTold = visit.othersTold + new
    return new
end

-- Keeps `slot`, the place of each clicked letter, as the list changes. The client deletes the letters that takes
-- emptied in the order of the answers. Where the list lost or gained others, the dates tell which place is whose,
-- but not between letters alike. A list that is empty for no known reason has not come yet.
local function followList(listed)
    if not listed or listed == 0 and #visit.leaving < (visit.shown or 0) then return end
    local change, unknown = listed - (visit.shown or listed), 0
    visit.shown = listed
    for _ = 1, -change do
        if visit.leaving[1] then
            letterDeleted()
            visit.deletes = visit.deletes + 1
        else
            unknown = unknown + 1
        end
    end
    visit.lost = visit.lost + unknown
    if change <= 0 and unknown == 0 then return end
    local read, twins = {}, false
    for _, stage in ipairs(visit.stages) do
        if stage.slot and hasTwin(stage) then
            stage.slot, stage.unsure, twins = math.max(1, stage.slot - unknown), true, true
        elseif stage.slot then
            local place, off = nil, math.huge
            for slot = math.max(1, stage.slot - unknown), math.min(listed, stage.slot + math.max(0, change)) do
                if read[slot] == nil then read[slot] = readHeader(slot, true) or false end
                local far = farFrom(stage, read[slot])
                if far < off or far == off and slot == stage.slot then place, off = slot, far end
            end
            -- One that no place fits is out of sight, and is looked for where it stood.
            stage.slot = off < math.huge and place or math.max(1, stage.slot - unknown)
        end
    end
    if twins and unknown > 0 then visit.others = visit.others + math.min(unknown, lostOthers(listed, read)) end
end

-- Whether a take before this one emptied its letter.
local function emptiedBefore(stage)
    for _, other in ipairs(visit.stages) do
        if other ~= stage and other.after == stage.identity then return true end
    end
    return false
end

local function onTake(call, index, slot)
    index = whole(index, 1, 1000)
    if index == nil then return end
    local letter = readHeader(index)
    if letter == nil then return end
    local items, known = {}, true
    local first, last = 1, MAX_SLOTS
    if call == "TakeInboxItem" then
        first = whole(slot, 1, MAX_SLOTS)
        if first == nil then return end
        last = first
    end
    if call ~= "TakeInboxMoney" then
        local seen = 0
        for s = first, last do
            if call ~= "TakeInboxItem" and seen >= letter.count then break end
            local kind, id, n = readSlot(index, s)
            if kind == "unknown" then known = false break end
            if kind == "item" then
                seen = seen + 1
                items[id] = (items[id] or 0) + n
            end
        end
    end
    -- The letter as this take leaves it, if the server grants it.
    local content
    local left = { sender = letter.sender, subject = letter.subject, money = letter.money,
        cod = letter.cod, count = letter.count }
    if call == "TakeInboxMoney" then
        content = { money = letter.money, cod = 0, count = 0, items = {} }
        left.money = 0
    elseif call == "TakeInboxItem" then
        content = { money = 0, cod = letter.cod, count = known and 0 or 1,
            items = known and items or nil }
        left.cod, left.count = 0, math.max(0, letter.count - 1)
    else
        content = { money = letter.money, cod = letter.cod,
            count = known and 0 or letter.count, items = known and items or nil }
        left.money, left.cod, left.count = 0, 0, 0
    end
    local stage = newStage(letter, kindOf(index, letter), content, snapshotLetter(letter, index))
    if stage.kind == "sale" then
        stage.ends = letter.ends
        if stage.letter and stage.ends and stage.letter.ends then
            local closest = math.abs(stage.ends - stage.letter.ends)
            local matched = stage.letter
            for _, old in ipairs(visit.snapshot) do
                if closest == 0 then break end
                if old.identity == stage.identity and old.ends and sameExpiry(stage, old) then
                    local distance = math.abs(stage.ends - old.ends)
                    if distance < closest then matched, closest = old, distance end
                end
            end
            -- A closer date inside the client's drift rules out a certain move, but cannot prove one.
            if matched ~= stage.letter then
                if sameExpiry(stage, stage.letter) then stage.ambiguous = true
                else stage.letter, stage.movedByDate = matched, true end
            end
        end
    end
    if stage.kind == "won" and callable(BBB.AHBuyOwnsLetter) then
        local prior = stage.letter and stage.letter.index == index and stage.letter
        local firstListed = prior and (prior.first or visit.listedAt) or nil
        local remaining = prior and prior.ends and visit.listedAt and prior.ends - visit.listedAt or nil
        local ok, claim, quantity = pcall(BBB.AHBuyOwnsLetter, BBB, index, firstListed, remaining)
        stage.claim = ok and type(claim) == "table" and claim or nil
        stage.booked = stage.claim and stage.claim.part and PART_MARK or nil
        stage.invoiceCount = ok and whole(quantity, 1, MAX_COUNT) or nil
    end
    visit.movedAt = frameNow()
    stage.fromPlayer = letter.canReply or letter.returned
    stage.after = identityOf(left)
    stage.empties = left.money == 0 and left.cod == 0 and left.count == 0
    stage.index, stage.results = index, visit.results
    stage.counts, stage.listed, stage.complete = inboxCounts()
    followList(stage.listed)
    stage.slot = index
    -- The client may never answer a take of nothing.
    stage.answered = emptyContent(content) and not emptiedBefore(stage) or nil
    if stage.kind == "sale" and stage.complete and not visit.cut and stage.letter
        and stage.letter.index == index and stage.letter.identity == stage.identity then
        stage.letter.payment = stage.letter.payment or {}
        stage.payment = stage.letter.payment
    end
    stage.failures, stage.successes = visit.failures, visit.successes
    local asking = visit.asking
    visit.asking = nil
    if asking ~= nil and content.money > 0 and stage.fromPlayer
        and (asking == true or asking == frameNow()) then
        stage.held = true
    end
end

-- A client can remove the sole pending sale before reporting success. Match the whole remainder.
local function saleLeftFirst(stage, listed, slots)
    local before = visit.snapshot
    if not stage.complete or visit.cut or not before or #before ~= visit.total
        or #before ~= stage.listed or #before > MAX_STAGES
        or stage.results + 1 ~= visit.results or not stage.letter or stage.letter ~= before[stage.index]
        or stage.letter.identity ~= stage.identity then return false end
    for _, other in ipairs(visit.stages) do
        if other ~= stage and not other.confirmed and not other.walkSeen then return false end
    end
    local mail = rawget(_G, "C_Mail")
    if type(mail) ~= "table" or BBB.PlainValue(BBB.ClientCall(mail.IsCommandPending)) ~= false then
        return false
    end
    for i = 1, listed do
        local prior = before[i < stage.index and i or i + 1]
        local current = slots[i] or readHeader(i, true)
        if not current or current.identity ~= prior.identity then return false end
    end
    return true
end

-- A delivery can move a funded letter between clicks before either has an answer.
local function sameClick(first, stage)
    if first.identity ~= stage.identity or not sameExpiry(first, stage) then return false end
    if first.slot ~= stage.slot and not first.unsure and not stage.unsure then return false end
    local sameSlot = first.index == stage.index and first.counts == stage.counts
    if first.results == stage.results then
        return sameSlot or first.index ~= stage.index and first.payment and first.payment == stage.payment
    end
    -- Only a confirmed payment covers a retry. A refused click cannot outvote the next refusal.
    if not first.confirmed or not first.ends or not stage.ends then return false end
    local prior, retry = first, stage
    if prior.results > retry.results then prior, retry = retry, prior end
    if prior.index == retry.index and prior.fullAt == retry.results and prior.failures < visit.failures
        and (prior.failures < retry.failures or prior.emptiedAt)
        and (prior.emptiedAt or math.huge) > retry.results then return true end
    local shared = first.letter and first.letter == stage.letter
        and (first.index == stage.index or first.movedByDate and not stage.ambiguous
            or stage.movedByDate and not first.ambiguous)
    return (sameSlot or shared)
        and first.successes == stage.successes
end

-- With only one sale waiting, even a repeated click has to wait for the pending command.
local function pendingSale()
    local first
    for _, stage in ipairs(visit.stages) do
        if not stage.confirmed and not stage.walkSeen then
            if stage.kind ~= "sale" or stage.content.money <= 0 or stage.results ~= visit.results then return end
            if first and not sameClick(first, stage) then return end
            first = first or stage
        end
    end
    local mail = rawget(_G, "C_Mail")
    if first and type(mail) == "table" and BBB.PlainValue(BBB.ClientCall(mail.IsCommandPending)) == true then
        return first
    end
end

local function repeatsAnswered(stage)
    for _, first in ipairs(visit.stages) do
        if first == stage then return false end
        if (first.confirmed or first.walkSeen) and sameClick(first, stage) then return true end
    end
    return false
end

-- Whether no letter like this one has emptied since the last walk: then it was another that left the list, and the
-- empty copy above is an earlier take's. A list cut short tells nothing, because the next like it moves up.
local function standsFull(stage, listed, slots)
    local before, now = 0, 0
    for _, prior in ipairs(visit.snapshot or {}) do
        if prior.identity == stage.identity then before = before + 1 end
    end
    for _, other in ipairs(visit.stages) do
        if other.recent and (other.emptiedAt or other.departed) and other.identity == stage.identity then
            before = before - 1
        end
    end
    for i = 1, listed do
        if slots[i] == nil then slots[i] = readHeader(i, true) or false end
        if slots[i] and slots[i].identity == stage.identity then now = now + 1 end
    end
    return now >= before
end

local function seenPaid(stage)
    return stage.emptiedAt or stage.departed or stage.covered or stage.state and stage.state.parts[stage]
end

-- Whether the letter of a click is listed now as `identity`: as its take leaves it, or as it was.
local function standsAs(identity, stage, slots)
    local slot = stage.slot
    if not slot or stage.after == stage.identity then return false end
    if slots[slot] == nil then slots[slot] = readHeader(slot, true) or false end
    local letter = slots[slot]
    return letter and letter.identity == identity
        and (not stage.dated or not letter.ends or math.abs(stage.dated - letter.ends) <= 5)
end

-- The server answers in the order of the clicks, as far as anyone has seen. A success belongs to the oldest open click
-- whose letter does not still hold what it held: if that letter was seen to empty or leave, or else if no emptied
-- letter has just been deleted, which the client reports alike.
local function settleSuccess(slots)
    if visit.succeededAt ~= visit.results or visit.settledAt == visit.results then return end
    visit.settledAt, slots = visit.results, slots or {}
    local due, seen
    for _, stage in ipairs(visit.stages) do
        -- Nothing is left to hand over on a letter that an earlier take had emptied.
        if stage.after ~= nil and not stage.answered and not seen and not emptyContent(stage.content) then
            if seenPaid(stage) then due, seen = stage, true end
            local stands
            if not stage.unsure then
                stands = standsAs(stage.identity, stage, slots)
            else
                -- In a list cut short the next letter moves up, so counting the full ones tells nothing.
                stands = visit.others > 0 or not visit.partial and standsFull(stage, visit.shown or 0, slots)
            end
            due = due or not stage.confirmed and not stands and stage
        end
    end
    if due and not seen and standsAs(due.after, due, slots) then
        seen = true
        for _, other in ipairs(visit.leaving) do if other.slot == due.slot then seen = false end end
    end
    if not seen and visit.deletes > 0 then
        visit.deletes = visit.deletes - 1
    elseif not seen and visit.leaving[1] and not standsAs(visit.leaving[1].after, visit.leaving[1], slots) then
        -- A refill took the deleted letter's place at once.
        letterDeleted()
    elseif due and (seen or visit.unanswered == 0) then
        due.answered, visit.deletes = true, 0
        if due.empties and standsAs(due.after, due, slots) then visit.leaving[#visit.leaving + 1] = due end
    elseif visit.lost > 0 then
        -- The delete of a letter that no click of this visit was on.
        visit.lost, visit.others = visit.lost - 1, math.max(0, visit.others - 1)
    elseif visit.unanswered > 0 and (visit.shown or 0) > 0 then
        visit.unanswered = visit.unanswered - 1
    end
end

--- `Mail.lua` tells how many letters each update of the list shows, of how many, before it tells of an answer or a walk.
function BBB:MailHistoryListed(listed, total)
    -- A delete is reported right after the update that shows it.
    visit.deletes, visit.lost, visit.others = 0, 0, 0
    visit.partial = listed ~= nil and total ~= nil and listed < total
    if not visit.lateUntil and (#visit.stages > 0 or visit.unanswered > 0) then followList(listed) end
end

--- The client has answered a take. A sale can empty and leave between walks, so `Mail.lua` tells of each answer
--- with the `letters` of the list that it has read for it.
function BBB:MailHistoryAnswered(letters)
    if visit.lateUntil then return end
    local listed, complete, slots, seen = nil, nil, {}, {}
    for _, raw in ipairs(letters) do slots[raw.index] = normalize(raw) end
    for _, stage in ipairs(visit.stages) do
        if stage.emptiedAt then
            seen[stage.after] = stage.emptiedAt
        elseif stage.kind == "sale" and stage.empties and stage.content.money > 0 and stage.listed
            and not stage.fromPlayer and not stage.confirmed and not stage.walkSeen and not stage.departed
            and stage.slot then
            if listed == nil then
                local total
                listed, complete, total = select(2, inboxCounts())
                if total then visit.peak = math.max(visit.peak or 0, total) end
                if not listed or listed == 0 then return end
            end
            local moved = math.max(0, stage.listed - listed)
            local index = stage.slot
            if slots[index] == nil then slots[index] = readHeader(index, true) or false end
            local letter = slots[index]
            local anchored = stage.results + 1 == visit.results and stage.letter and stage.letter.index == stage.index
                and stage.letter.identity == stage.identity and stage.ends and sameExpiry(stage, stage.letter)
            if anchored and moved == 1 then stage.shorter = true end
            -- A walk since the click can already have paid this empty slot to an earlier take.
            local walked = not stage.recent and visit.snapshot and visit.snapshot[stage.walkSlot]
            if letter and complete and moved == 1 and saleLeftFirst(stage, listed, slots) then
                stage.departed = true
            elseif letter and letter.identity == stage.identity and sameExpiry(stage, letter) then
                stage.fullAt = visit.results
            elseif letter and letter.identity == stage.after and sameExpiry(stage, letter)
                and not (walked and walked.state and walked.identity == stage.after)
                and (stage.fullAt or stage.results) >= (seen[stage.after] or 0) and not repeatsAnswered(stage)
                and not (moved > 0 and complete and stage.recent and standsFull(stage, listed, slots)) then
                -- Another click needs to have seen gold since the last empty copy.
                stage.emptiedAt, seen[stage.after] = visit.results, visit.results
                stage.stood = anchored and moved == 0 and letter.ends ~= nil
            end
        end
    end
    settleSuccess(slots)
end

-- One walk may cover several takes on a letter. The later ones, down to the letter as it now reads
-- (`upTo`, nil when it left), are answered with it and add nothing.
local function coverFollowing(stage, upTo)
    local at = stage.after
    while at ~= nil and at ~= upTo do
        local following = nil
        for _, held in ipairs(visit.stages) do
            if held.identity == at and held.after ~= nil and not held.confirmed
                and not held.walkSeen then
                following = held
                break
            end
        end
        if following == nil then return end
        following.confirmed, following.walkSeen, following.state = true, true, stage.state
        -- It took what the first had left. A click on an emptied letter took nothing.
        following.covered = not emptyContent(following.content)
        at = following.after
    end
end

-- A second click on the same gold (`sameClick`). A letter's gold leaves once, so the walk that saw it go
-- answers them all.
-- `carrying` also counts takes of the gold with its items; only `mayBeRefused` asks for that.
local function waitingRepeat(stage, other, carrying)
    return other ~= stage and stage.index ~= nil and other.after ~= nil and not other.confirmed
        and not other.walkSeen and sameClick(stage, other)
        and other.content.money == stage.content.money
        and (carrying or other.content.count == 0 and next(other.content.items or {}) == nil)
end

local function coverRepeats(stage)
    for _, other in ipairs(visit.stages) do
        if waitingRepeat(stage, other) then
            other.confirmed, other.walkSeen, other.state = true, true, stage.state
        end
    end
end

-- A letter of this header has left with a take behind it. Two with one header may differ in their price
-- alone, so AHBuy.lua looks which of those emptied is not listed. Its claim ends there, and a part
-- of a purchase keeps its mark, whichever take it was credited to.
local function letterLeft(family, state)
    local claims = {}
    for _, stage in ipairs(visit.stages) do
        if stage.family == family and stage.empties and stage.claim then
            if stage.failures ~= visit.failures then stage.claim.visible = nil end
            claims[#claims + 1] = stage.claim
        end
    end
    if #claims == 0 or not callable(BBB.AHBuyLetterLeft) then return end
    local ok, left = pcall(BBB.AHBuyLetterLeft, BBB, claims)
    if not ok or left == nil then return end
    for _, stage in ipairs(visit.stages) do if stage.claim == left then stage.claim = nil end end
    if left.part and state ~= nil and state.row ~= nil then state.row.b = state.row.b or PART_MARK end
end

local function file(into, letter)
    local list = into[letter.identity]
    if list == nil then list = {} into[letter.identity] = list end
    list[#list + 1] = letter
end

-- Removes and returns the newest letter, an unchanged one first.
local function pull(list)
    if list == nil then return nil end
    for i = #list, 1, -1 do
        if list[i].unchanged then return table.remove(list, i) end
    end
    return table.remove(list)
end

-- Answers a take the walk could not see, on the row of the letter it was on. If an identical letter
-- now stands in that place, it is a newcomer and gives the row back. Otherwise a waiting take that
-- left the letter as this one found it is answered too: the nearest one before this, else the first
-- after.
local function answerUnseen(self, stage, kept, fresh)
    stage.walkSeen = true
    local held = nil
    local twin = pull(kept[stage.identity])
    if twin ~= nil then
        held = twin.state
        twin.state, twin.unchanged = nil, nil
        file(fresh, twin)
    else
        local earlier, passed = nil, false
        for _, other in ipairs(visit.stages) do
            if other == stage then
                passed = true
            elseif other.after == stage.identity and not other.confirmed
                and not other.walkSeen then
                if passed and earlier ~= nil then break end
                earlier = other
                if passed then break end
            end
        end
        if earlier ~= nil then held = answerUnseen(self, earlier, kept, fresh) end
    end
    confirm(self, stage, stage.content, held)
    if stage.content.money > 0 then coverRepeats(stage) end
    if stage.empties then letterLeft(stage.family, stage.state) end
    return stage.state
end

-- Another sale observed full after this one emptied cannot have been the same payment.
local function separatePayment(stage)
    if not stage.emptiedAt then return false end
    if stage.granted and stage.letter and not sameExpiry(stage, stage.letter) then return true end
    for _, other in ipairs(visit.stages) do
        if other.identity == stage.identity and other.index ~= stage.index and other.granted
            and other.state and other.state.parts[other] and other.emptiedAt then
            if other.fullAt and other.fullAt >= stage.emptiedAt and other.emptiedAt > stage.emptiedAt then
                return true
            end
            if stage.granted and stage.results == other.results and stage.counts == other.counts
                and stage.fullAt and stage.fullAt >= other.emptiedAt and stage.emptiedAt > other.emptiedAt then
                return true
            end
        end
    end
    return false
end

-- For takes hidden from the walk because an identical letter arrived in the same interval, as when
-- the client refills a full mailbox's list. A take needs one more witness than its hook: the letter
-- as the take left it, a departure that only the mail total counted, or gold that no other take
-- explains. One the server refused may wait for good, so older takes on letters no longer listed
-- come last.
local function answerMasked(self, kept, fresh, listed, extra)
    for turn = 1, 3 do
        for _, stage in ipairs(visit.stages) do
            local rank = (stage.emptiedAt or stage.departed) and 1 or (listed[stage.identity] or stage.recent) and 2 or 3
            if stage.after ~= nil and not stage.confirmed and not stage.walkSeen
                and rank == turn then
                local lighter = fresh[stage.after]
                local landed = lighter and table.remove(lighter, 1) or nil
                if landed ~= nil then
                    landed.state = answerUnseen(self, stage, kept, fresh)
                    file(kept, landed)
                elseif stage.empties and visit.owed > 0 then
                    visit.owed = visit.owed - 1
                    answerUnseen(self, stage, kept, fresh)
                elseif extra > 0 and visit.claimedGold + stage.content.money <= visit.gained
                    and separatePayment(stage) then
                    extra = extra - 1
                    answerUnseen(self, stage, kept, fresh)
                end
            end
        end
    end
end

-- Match an exact take first, then neighbours. A rise before the click cannot pay it.
local function broughtBy(golds, rise)
    for i = 1, #golds do
        if golds[i].bundled == rise then return i, i end
        if golds[i].gold == rise.gold and golds[i].before <= rise.before then return i, i end
    end
    for first = 1, #golds do
        local sum = 0
        for last = first, #golds do
            local take = golds[last]
            if take.before > rise.before then break end
            sum = sum + take.gold
            if sum == rise.gold then return first, last end
            if sum > rise.gold then break end
        end
    end
    return nil
end

-- The rises that no answered take accounts for, oldest first, and the gold of the answered takes
-- that no rise shows yet.
local function unclaimedRises()
    local golds = {}
    for i, gold in ipairs(visit.answered) do golds[i] = gold end
    local latest = 0
    for _, stage in ipairs(visit.stages) do
        if not stage.confirmed and stage.kind == "sale" then latest = math.max(latest, stage.beforeGold) end
    end
    local function claim(rises, several)
        local rest = {}
        for _, rise in ipairs(rises) do
            local first, last = broughtBy(golds, rise)
            -- A later click cannot undo a combined rise that covered every answered take made before it.
            if first and (several or first == last or rise.before < latest and first == 1
                and (last == #golds or golds[last + 1].before > rise.before)) then
                for _ = first, last do table.remove(golds, first) end
            else
                rest[#rest + 1] = rise
            end
        end
        return rest
    end
    local left = claim(visit.rises, false)
    if #left > 0 and #golds > 1 then left = claim(left, true) end
    return left, golds
end

--- Mail.lua's walk of the open mailbox: one record per letter, and `total`, the character's mail
--- count (nil where unknown). A letter that shrank or left with a take behind it is an opened one.
function BBB:MailHistoryObserveInbox(letters, total)
    if type(letters) ~= "table" then return end
    if #letters == 0 and visit.snapshot and pendingSale() then return end
    local now = {}
    for _, raw in ipairs(letters) do
        local letter = normalize(raw)
        if letter then now[#now + 1] = letter end
    end
    local was, listedAt = visit.snapshot, visit.listedAt
    visit.snapshot, visit.othersTold, visit.ownLeft = now, 0, 0
    visit.listedAt = serverNow(self)
    total = whole(total, 0, MAX_COUNT)
    -- A refill seen only at the server's answer can hide a departure from both walks.
    local extra = total and visit.total and math.max(0, (visit.peak or 0) - math.max(visit.total, total)) or 0
    visit.peak = nil
    visit.cut = visit.cut or total ~= nil and #now < total
    if total ~= nil then
        if visit.total ~= nil and total < visit.total then
            visit.owed = visit.owed + (visit.total - total)
        end
        visit.total = total
    end
    if was == nil then return end

    local byFamily, order = {}, {}
    for _, letter in ipairs(now) do
        local list = byFamily[letter.family]
        if list == nil then list = {} byFamily[letter.family] = list end
        list[#list + 1] = letter
    end
    local before = {}
    for _, letter in ipairs(was) do
        local list = before[letter.family]
        if list == nil then
            list = {}
            before[letter.family] = list
            order[#order + 1] = letter.family
        end
        list[#list + 1] = letter
    end
    local kept, fresh, listed, emptied = {}, {}, {}, {}
    for _, letter in ipairs(now) do listed[letter.identity] = true end
    for _, stage in ipairs(visit.stages) do
        -- A click that a walk has settled answers for no other letter.
        if stage.emptiedAt == visit.results and not stage.confirmed and not stage.walkSeen then
            emptied[stage.identity] = true
        end
    end
    for _, family in ipairs(order) do
        local after = byFamily[family] or {}
        local claimed, changed = {}, before[family]
        -- Match unchanged payments by the nearest expiry first so a spent twin cannot take a funded one's place.
        for turn = 1, 3 do
            local left = {}
            for _, p in ipairs(changed) do
                local hit
                for j, c in ipairs(after) do
                    if not claimed[j] and c.identity == p.identity and sameItems(p, c)
                        and (turn == 3 or p.money == 0 or sameExpiry(p, c, turn == 1 and 1)) then
                        hit = j
                        break
                    end
                end
                if hit then
                    claimed[hit] = true
                    local same = after[hit]
                    if same.index == p.index and same.ends and p.ends and visit.listedAt and listedAt
                        and same.ends - visit.listedAt <= p.ends - listedAt + 1 then
                        same.first = p.first or listedAt
                    end
                    if #before[family] == 1 and #after == 1 then same.payment = p.payment end
                    same.state = same.state or p.state
                    same.unchanged = true
                    file(kept, same)
                else
                    left[#left + 1] = p
                end
            end
            changed = left
            if #changed == 0 then break end
        end
        for _, p in ipairs(changed) do
            local c = nil
            for j, candidate in ipairs(after) do
                if not claimed[j] and shrunkFrom(candidate, p) then
                    claimed[j] = true
                    c = candidate
                    break
                end
            end
            if c == nil then visit.owed = visit.owed - 1 end
            local content = leftBetween(p, c)
            if not emptyContent(content) then
                -- A letter that left without a take was returned, deleted or expired.
                local stage = stageFor(p, emptied[p.identity])
                if stage ~= nil then
                    stage.walkSeen = true
                    -- The changed letter's own row, not the one read at the take's index: the list
                    -- moves between a take and this walk.
                    confirm(self, stage, content, p.state, p)
                    if c == nil or (c.count == 0 and c.money == 0 and c.cod == 0) then
                        letterLeft(p.family, stage.state)
                    end
                    p.state = p.state or stage.state
                    coverFollowing(stage, c and c.identity or nil)
                    if content.money > 0 then coverRepeats(stage) end
                end
            end
            if c ~= nil then
                c.state = c.state or p.state
                file(kept, c)
            end
        end
        for j, c in ipairs(after) do
            if not claimed[j] then file(fresh, c) end
        end
    end
    answerMasked(self, kept, fresh, listed, extra)
    for _, stage in ipairs(visit.stages) do stage.recent, stage.walkSlot = nil, stage.slot end
    -- A departure no waiting take explains must not answer a later one.
    if visit.owed > 0 then visit.owed = 0 end
end

-- ── Takes still waiting when the mailbox closes ────────────────────────────
--
-- The inbox stops answering then, so the purse is the witness: for `LATE_SECONDS`, a rise of
-- exactly the take's gold that no answered take accounts for, or of the gold of several takes in a
-- row, whose answers the client told in one. Each gets a row of its own, because identical letters
-- taken in a run cannot be told apart by index.

local function purseNow()
    local fn = rawget(_G, "GetMoney")
    if not callable(fn) then return nil end
    local ok, value = pcall(fn)
    if not ok then return nil end
    return whole(BBB.PlainValue(value), 0, MAX_COPPER - 1)
end

-- A single purse update can cover several visits. Each keeps its own deadline.
local function openVisit()
    settleSuccess()
    local now, purse, earlier = frameNow(), purseNow(), {}
    local pending = #visit.stages == 1 and visit.stages[1] or visit.paymentPending
    local answered = pending and pending.failures == visit.failures and (pending.emptiedAt or pending.departed
        or pending.granted and pending.shorter and pending.beforeGold == visit.gained)
    local carry = pending and not pending.confirmed and now and visit.lateUntil and now <= visit.lateUntil
        and (answered or pending == visit.paymentPending and pending.results == visit.results)
        and { stage = pending, deadline = visit.lateUntil, answered = answered }
    if now and visit.lateUntil and now <= visit.lateUntil and purse and purse == visit.purse
        and visit.gained == 0 and not visit.spent then
        for _, prior in ipairs(visit.earlier or {}) do
            if now <= prior.deadline then earlier[#earlier + 1] = prior end
        end
        local gold = 0
        for _, stage in ipairs(visit.stages) do
            local seen = stage.emptiedAt or stage.departed
            if stage.confirmed then
                -- Repeated clicks share a row, but only the paid one has a part in it.
                local part = stage.state and stage.state.parts[stage]
                if part and stage.kind == "sale" and not stage.fromPlayer and (seen or not visit.cut) then
                    gold = gold + part.money
                end
            elseif seen then
                gold = gold + stage.content.money
            end
        end
        if gold > 0 then
            if #earlier == MAX_STAGES then table.remove(earlier, 1) end
            earlier[#earlier + 1] = { gold = gold, deadline = visit.lateUntil }
            if carry then carry.reservation = earlier[#earlier] end
        end
    end
    -- The server still owes these clicks an answer, and gives it before any to a click of the new visit.
    local unanswered = now and visit.lateUntil and now <= visit.lateUntil and visit.unanswered
    for _, stage in ipairs(unanswered and visit.stages or {}) do
        if stage.after ~= nil and not stage.answered then unanswered = unanswered + 1 end
    end
    resetVisit()
    visit.unanswered = unanswered or 0
    if carry then carry.stage.beforeGold = 0 end
    visit.purse, visit.earlier, visit.carried = purse, earlier, carry
end

local function noteRise()
    local now = purseNow()
    if now == nil then return end
    local was = visit.purse
    visit.purse = now
    if was == nil or now <= was then
        -- A payment may have come in one sum with gold that this visit or the last one was owed.
        if was ~= nil and now < was then visit.spent, visit.earlier = true, nil end
        return
    end
    local rises, at, earlier = visit.rises, frameNow(), visit.earlier
    visit.earlier = nil
    local carried = visit.carried
    local paid = carried and carried.answered and #visit.stages == 0 and at and at <= carried.deadline
        and now - was == carried.stage.content.money
    for i = earlier and #earlier or 0, 1, -1 do
        local prior = earlier[i]
        if at and at <= prior.deadline and now - was >= prior.gold and not (paid and prior == carried.reservation) then
            table.insert(visit.answered, 1, { gold = prior.gold, before = 0 })
        end
    end
    rises[#rises + 1] = { gold = now - was, at = at, before = visit.gained }
    -- A sole grant reported with other gold must not consume the exact payment for a later click.
    local sole = #visit.stages == 1 and visit.stages[1]
    if sole and sole.kind == "sale" and sole.granted and not sole.confirmed and not sole.bundled
        and sole.results + 1 == visit.results and sole.beforeGold == visit.gained
        and now - was > sole.content.money and not carried and not (earlier and earlier[1]) then
        sole.bundled = rises[#rises]
    end
    visit.gained = visit.gained + (now - was)
    if paid then
        visit.carried = nil
        confirm(BBB, carried.stage, carried.stage.content, nil)
        -- Until the new list arrives the previous reading still includes this payment.
        local listed = carried.stage.letter
        if listed and listed.identity == carried.stage.identity and (not visit.snapshot or #visit.snapshot == 0)
            and callable(BBB.MailGoldLeft) then
            pcall(BBB.MailGoldLeft, BBB, carried.stage.content.money, at, true)
        end
    end
    -- A dropped rise takes the takes it answered with it.
    while #rises > MAX_STAGES * 2 do
        local first, last = broughtBy(visit.answered, table.remove(rises, 1))
        for _ = first or 1, last or 0 do table.remove(visit.answered, first) end
    end
end

-- Whether the failures since this take could be its own. A failure that names no item may answer
-- any waiting take, delete or send.
local function mayBeRefused(stage)
    local since = visit.failures - (stage.failures or visit.failures)
    if since <= 0 then return false end
    local takes = 1
    for _, other in ipairs(visit.stages) do
        if waitingRepeat(stage, other, true) then takes = takes + 1 end
    end
    return since >= takes
end

-- On Retail and WoW Forever the client's take-money dialog holds a take of a stranger's gold until
-- the player answers, and declining may fire no event. A take it may hold is marked `held` and
-- never answered from the purse. The dialog may ask after the call or inside it. Auction and game
-- mail never wait on it.
local function onTakeMoneyAsked()
    for _, stage in ipairs(visit.stages) do
        if stage.after ~= nil and not stage.confirmed and not stage.walkSeen
            and stage.content.money > 0 and stage.fromPlayer then
            stage.held = true
        end
    end
    visit.asking = frameNow() or true
end

-- A later click cannot have caused a sale already seen empty.
local function vouched(stage)
    if not stage.granted and not stage.emptiedAt then return false end
    local gold, counted, risen = stage.content.money, {}, 0
    for _, rise in ipairs((unclaimedRises())) do risen = risen + rise.gold end
    for _, other in ipairs(visit.stages) do
        if other.after ~= nil and not other.confirmed and not other.walkSeen
            and (not stage.emptiedAt or other.results < stage.emptiedAt)
            and other.content.money == gold and not counted[other.identity] then
            counted[other.identity], risen = true, risen - gold
        end
    end
    return risen >= 0
end

-- The takes that a rise may still answer, each letter's gold once.
local function waitingTakes()
    local out = {}
    local pending = pendingSale()
    for _, stage in ipairs(visit.stages) do
        if stage.after ~= nil and not stage.confirmed and not stage.walkSeen
            and stage.content.money > stage.content.cod and not stage.held
            and (not mayBeRefused(stage) or vouched(stage)) then
            if pending then
                visit.paymentPending = pending
            else
                local again = false
                for _, other in ipairs(out) do again = again or waitingRepeat(other, stage) end
                if not again then out[#out + 1] = stage end
            end
        end
    end
    return out
end

local function settleLate(self)
    local lateUntil = visit.lateUntil
    local now = frameNow()
    if lateUntil == nil or now == nil or now > lateUntil then return end
    for _, rise in ipairs((unclaimedRises())) do
        -- One rise may also hold the gold of a take that a walk has answered already.
        local _, golds = unclaimedRises()
        local shown, waiting = #golds, waitingTakes()
        for _, stage in ipairs(waiting) do
            golds[#golds + 1] = { gold = stage.content.money - stage.content.cod, before = stage.beforeGold }
        end
        local first, last = broughtBy(golds, rise)
        local brought = 0
        for i = math.max(first or 1, shown + 1), last or 0 do brought = brought + golds[i].gold end
        if brought > 0 and visit.claimedGold + brought <= visit.gained then
            for i = math.max(first, shown + 1), last do
                local stage = waiting[i - shown]
                -- A prior part of this same payment may have settled a retry too.
                if not stage.confirmed then
                    confirm(self, stage, stage.content, nil)
                    coverRepeats(stage)
                    if callable(self.MailGoldLeft) then
                        pcall(self.MailGoldLeft, self, golds[i].gold, rise.at, stage.letter ~= nil and not visit.cut)
                    end
                end
            end
        end
    end
end

-- The closing walk may be unreadable even though an answer showed the letter empty. With no walk since the click that
-- alone proves the sale. Otherwise the last walk must still have shown it in this slot with its gold, or that walk
-- has settled it already.
local function settleObserved(self, now)
    for _, stage in ipairs(visit.stages) do
        if not stage.confirmed and not stage.walkSeen then
            local last = visit.snapshot and visit.snapshot[stage.index]
            local stood = last and last.identity == stage.identity and sameExpiry(stage, last)
            local proven = stage.recent and stage.answered and stage.emptiedAt
            if proven or stood and stage.granted and (stage.stood or stage.departed)
                and stage.failures == visit.failures then
                for _, other in ipairs(visit.stages) do
                    if not proven and other ~= stage and not other.confirmed and not other.answered
                        and other.results <= stage.results and not sameClick(stage, other) then return end
                end
                confirm(self, stage, stage.content, nil)
                coverRepeats(stage)
                if callable(self.MailGoldLeft) then
                    pcall(self.MailGoldLeft, self, stage.content.money, now, stood == true)
                end
            elseif not stage.answered then
                break
            end
        end
    end
    visit.paymentPending = pendingSale()
end

--- Called when the mailbox closes, after the last walk.
function BBB:MailHistoryClosed()
    local now = frameNow()
    if visit.purse == nil or now == nil then return end
    noteRise()
    settleObserved(self, now)
    visit.lateUntil = visit.lateUntil or now + LATE_SECONDS
    settleLate(self)
end

--- What this visit's answered takes brought in, past the first `after` letters. Answers `{ sold,
--- gold, bought, returned }`, how many letters that covers, how many the character still has (nil
--- where unknown), and the time of the last take or answer.
function BBB:MailVisitSummary(after)
    local sum = { sold = 0, gold = 0, bought = 0, returned = 0 }
    for i = (tonumber(after) or 0) + 1, #visit.opened do
        local letter = visit.opened[i]
        if letter.kind == "sale" then
            sum.sold = sum.sold + 1
            for _, part in pairs(letter.parts) do sum.gold = sum.gold + part.money end
        elseif letter.kind == "won" then
            sum.bought = sum.bought + 1
        elseif letter.kind == "returned" then
            sum.returned = sum.returned + 1
        end
    end
    return sum, #visit.opened, visit.total, visit.movedAt
end

function BBB:MailHistoryRepaint()
    announce()
end

-- The send the server has not answered, and what the frame held at the Send press.
local outgoing = nil
local pressed = nil

local function sendCap()
    local most = whole(rawget(_G, "ATTACHMENTS_MAX_SEND"), 1, MAX_SLOTS)
    return most or 12
end

local function frameItems()
    local items, any = {}, false
    local get = rawget(_G, "GetSendMailItem")
    if not callable(get) then return items, false end
    local link = rawget(_G, "GetSendMailItemLink")
    for slot = 1, sendCap() do
        local ok, name, itemID, _, count = pcall(get, slot)
        if ok and (name ~= nil or itemID ~= nil) then
            local id = whole(itemID, 1, MAX_COUNT)
            if id == nil and callable(link) then
                local linked, value = pcall(link, slot)
                if linked then id = linkId(value) end
            end
            local n = whole(count, 1, MAX_COUNT) or 1
            if id then
                items[id] = (items[id] or 0) + n
                any = true
            end
        end
    end
    return items, any
end

local function clientCopper(name)
    local fn = rawget(_G, name)
    if not callable(fn) then return 0 end
    local ok, value = pcall(fn)
    return ok and copper(value) or 0
end

-- Blizzard's money box as gold sent, charge asked.
local function boxed()
    local box, read = rawget(_G, "SendMailMoney"), rawget(_G, "MoneyInputFrame_GetCopper")
    if box == nil or not callable(read) then return 0, 0 end
    local ok, value = pcall(read, box)
    local amount = ok and copper(value) or 0
    if amount == 0 then return 0, 0 end
    local function checked(name)
        local button = rawget(_G, name)
        if type(button) ~= "table" or not callable(button.GetChecked) then return nil end
        local fine, on = pcall(button.GetChecked, button)
        if not fine then return nil end
        return on and true or false
    end
    local sendMoney = checked("SendMailSendMoneyButton")
    if sendMoney == nil then
        local cod = checked("SendMailCODButton")
        if cod == nil then return 0, 0 end
        sendMoney = not cod
    end
    if sendMoney then return amount, 0 end
    return 0, amount
end

local function notePress()
    local items = frameItems()
    local money, cod = boxed()
    pressed = { items = items, money = money, cod = cod, at = frameNow() }
end

local function onSendMail(recipient, subject)
    local items, any = frameItems()
    local money, cod = clientCopper("GetSendMailMoney"), clientCopper("GetSendMailCOD")
    local press, now = pressed, frameNow()
    pressed = nil
    local fresh = press ~= nil and press.at ~= nil and now ~= nil
        and now - press.at <= PRESS_SECONDS
    if fresh and not any then items = press.items end
    if fresh and money == 0 and cod == 0 then money, cod = press.money, press.cod end
    outgoing = {
        recipient = text(recipient, PARTY_BYTES) or "",
        subject = text(subject, SUBJECT_BYTES) or "",
        items = items, money = money, cod = cod,
    }
end

-- For a letter to one of the player's own characters (MailOnWay.lua, Retail and WoW Forever); filed
-- once.
local function fileOnWay(self, out)
    if out.onWay or not callable(self.MailOnWayNote) then return end
    local ok, filed = pcall(self.MailOnWayNote, self, out)
    out.onWay = ok and filed == true
end

local function writeSent(self, out)
    local row = append({ k = "s", at = serverNow(self) or 1, who = out.recipient,
        sub = out.subject, c = out.money, cod = out.cod, i = packItems(out.items),
        t = out.reported and "list" or nil })
    -- What goods cost counts sent letters from this one on: no build before it kept what was looted.
    local store = row ~= nil and BBB.FIRST_OPEN == true and historyStore(false) or nil
    if store ~= nil and store.since == nil and row.at > 1 then store.since = row.at end
    out.written = row or false
    fileOnWay(self, out)
    if row ~= nil then announce() end
    return row ~= nil
end

local function dropUnsent()
    if outgoing ~= nil and outgoing.written == nil then outgoing = nil end
end

local function onSendSuccess(self)
    local out = outgoing
    if out == nil or out.written ~= nil then return end
    writeSent(self, out)
end

--- Whether a failure that names no item, or a declined question of the game's, may be a take's and
--- not a send's: a take was asked for shortly before. A letter in such doubt is kept waiting, and is
--- on record only once the client says that it went.
function BBB:MailTakeLately()
    local now = frameNow()
    return takeAt ~= nil and now ~= nil and now - takeAt <= DOUBT_SECONDS
end

local function doubtUnsent()
    if not BBB:MailTakeLately() then dropUnsent() end
end

-- Whether the server had to refuse this click: another one had emptied its letter or was paid for it. Second,
-- whether that payment was seen and not only told by the order of the answers.
local function hadToFail(stage)
    if stage.confirmed or stage.walkSeen then return true, true end
    local told = emptyContent(stage.content)
    for _, other in ipairs(visit.stages) do
        if other ~= stage and other.identity == stage.identity
            and other.slot == stage.slot and not other.unsure and not stage.unsure
            and (not other.dated or not stage.dated or math.abs(other.dated - stage.dated) <= 1) then
            if seenPaid(other) then return true, true end
            told = told or other.answered
        end
    end
    return told, false
end

-- A refusal is that of the oldest click that had to be refused, else of the oldest without an answer. Such a take
-- cannot be proved by a later omission. Answers whether it had to come and no earlier one can have been that.
local function refuseOldest(stages)
    visit.refused = nil
    if outgoing and outgoing.written == nil then return false end
    if visit.unanswered > 0 then
        visit.unanswered = visit.unanswered - 1
        return false
    end
    for turn = 1, 2 do
        for i, stage in ipairs(stages) do
            local open = stage.after ~= nil and not stage.answered and not seenPaid(stage)
            local due, seen
            if open then due, seen = hadToFail(stage) end
            if due or open and turn == 2 then
                stage.answered, visit.refused = true, seen and not stage.passed and stage or nil
                if not (stage.confirmed or stage.walkSeen) then table.remove(stages, i) end
                -- It speaks against no other click on the same letter, but may have been that of one on another.
                for _, other in ipairs(due and {} or stages) do
                    if other.failures and other.identity == stage.identity and other.slot == stage.slot then
                        other.failures = other.failures + 1
                    else
                        other.passed = true
                    end
                end
                return due and not stage.passed
            end
        end
    end
    return false
end

-- A failure naming an item is a refused take of it: it handed nothing over, so the take is dropped. One naming no
-- item may also be a waiting send's.
local function onMailFailed(itemID)
    local id = whole(itemID, 1, MAX_COUNT)
    local stages = visit.stages
    if id == nil then
        -- Only a refusal that had to come leaves the others beyond doubt when the purse alone speaks.
        if not refuseOldest(stages) then visit.failures = visit.failures + 1 end
        return doubtUnsent()
    end
    visit.refused = nil
    for i = #stages, 1, -1 do
        local stage = stages[i]
        local items = stage.content.items
        if stage.after ~= nil and not stage.confirmed and not stage.walkSeen
            and ((items == nil and stage.content.count > 0) or (items ~= nil and items[id] ~= nil)) then
            table.remove(stages, i)
            return
        end
    end
end

--- For Mail.lua, which hears of a click and of a refusal after this file: the click just made, and the one that the
--- last refusal was for, nil where the Ledger should doubt every open take.
function BBB:MailHistoryClick(index)
    local stage = visit.stages[#visit.stages]
    return stage and stage.index == index and stage.recent and stage or nil
end

function BBB:MailHistoryRefused() return visit.refused end

--- Records a mail the addon sent and saw confirmed. The hook on `SendMail` sees the same mail, so
--- both make one row; `list` marks it as made by the addon. Answers whether it is on record.
function BBB:RecordMailSent(entry)
    if type(entry) ~= "table" then return false end
    local items = {}
    for _, item in ipairs(type(entry.items) == "table" and entry.items or {}) do
        local id = type(item) == "table" and whole(item.itemId, 1, MAX_COUNT) or nil
        local n = type(item) == "table" and whole(item.qty or item.count, 1, MAX_COUNT) or nil
        if id and n then items[id] = (items[id] or 0) + n end
    end
    local out = outgoing
    if out ~= nil and not out.reported then
        out.reported = true
        if next(out.items) == nil then out.items = items end
        if out.recipient == "" then out.recipient = text(entry.recipient, PARTY_BYTES) or "" end
        if out.subject == "" then out.subject = text(entry.subject, SUBJECT_BYTES) or "" end
        if out.written == nil then return writeSent(self, out) end
        if out.written then out.written.t = "list" end
        fileOnWay(self, out)
        if out.written and out.written.i == nil then
            out.written.i = packItems(out.items)
            announce()
        end
        return out.written ~= false
    end
    return writeSent(self, {
        recipient = text(entry.recipient, PARTY_BYTES) or "",
        subject = text(entry.subject, SUBJECT_BYTES) or "",
        items = items, money = copper(entry.moneyCopper), cod = copper(entry.codCopper),
        reported = true,
    })
end

-- Only post-hooks, and `OnMouseDown` on Send, which reads the frame before the send empties it.
local function installHooks()
    local hook = rawget(_G, "hooksecurefunc")
    if not callable(hook) then return end
    local handlers = {
        TakeInboxMoney = function(index)
            takesMade, takeAt = takesMade + 1, frameNow()
            pcall(onTake, "TakeInboxMoney", index)
        end,
        TakeInboxItem = function(index, slot)
            takesMade, takeAt = takesMade + 1, frameNow()
            pcall(onTake, "TakeInboxItem", index, slot)
        end,
        AutoLootMailItem = function(index)
            takesMade, takeAt = takesMade + 1, frameNow()
            pcall(onTake, "AutoLootMailItem", index)
        end,
        SendMail = function(recipient, subject)
            sendsMade = sendsMade + 1
            pcall(onSendMail, recipient, subject)
        end,
    }
    for _, name in ipairs({ "TakeInboxMoney", "TakeInboxItem", "AutoLootMailItem", "SendMail" }) do
        if not hooked[name] and callable(rawget(_G, name)) then
            if pcall(hook, name, handlers[name]) then hooked[name] = true end
        end
    end
    local button = rawget(_G, "SendMailMailButton")
    if type(button) == "table" and callable(button.HookScript) and hooked.press ~= button then
        if pcall(button.HookScript, button, "OnMouseDown", function() pcall(notePress) end) then
            hooked.press = button
        end
    end
end

--- Take calls this session by anyone. After one, a mail result may be the take's and not a send's.
function BBB:MailTakesMade()
    return takesMade
end

--- Nil where `SendMail` is not hooked.
function BBB:MailSendsMade()
    local call = "SendMail"
    return hooked[call] and sendsMade or nil
end

-- ── Rebuilding lost ledger rows from the mail history ──────────────────────
--
-- Retail and WoW Forever only. Opened auction mail of the last 30 days that no ledger row accounts
-- for becomes a recovered row. Below, a "native" is a row or a purchase the ledger booked itself.

local R = {
    DAY = 86400,
    LOOK_BACK_DAYS = 30,
    -- A mail's ledger row is booked shortly before its take, so the ledger must be complete from
    -- this many seconds before it.
    BOOKING_REACH = 60,
    MAX_OCCURRENCE = 64,
    -- No realm key starts with a control byte, so this never equals an invoice's key.
    KEY_PREFIX = "\031mail" .. SEP,
}

function R.answer(self, name, ...)
    local f = self[name]
    if type(f) ~= "function" then return nil end
    local ok, first, second, third = pcall(f, self, ...)
    if not ok then return nil end
    return first, second, third
end

-- A clipped subject may have lost up to three more bytes to a split character.
function R.subjectKey(subject)
    return subject:sub(1, SUBJECT_BYTES - 4)
end

function R.sameSubject(native, kept)
    if native == kept then return true end
    return #kept >= SUBJECT_BYTES - 4 and native:sub(1, #kept) == kept
end

-- Name and count come from the subject; the id and a surer count from the attachment, where there
-- was exactly one.
function R.itemOf(self, mail)
    local name, count = R.answer(self, "MailHistoryAuctionItem", mail.subject, mail.letterKind)
    local itemId = nil
    if type(mail.items) == "table" and #mail.items == 1 then
        itemId, count = mail.items[1].itemId, mail.items[1].count
    end
    return name, count or 1, itemId
end

-- Whether `native` can be the row that booked `mail`: same subject and side, and for a sale the
-- same money where the row names it. A won mail may also have been booked by a guided purchase of
-- the same item and count.
function R.books(self, native, mail)
    local buyer = mail.letterKind == "won"
    if native.buyer ~= nil and native.buyer ~= buyer then return false end
    if native.subject then
        return R.sameSubject(native.subject, mail.subject)
            and (buyer or native.money == nil or native.money == mail.money)
    end
    local name, count, itemId = R.itemOf(self, mail)
    if not buyer or native.qty ~= (mail.invoiceCount or count) then return false end
    if itemId and native.itemId then return native.itemId == itemId end
    return name ~= nil and native.itemName == name
end

-- A sale's row that names no money could belong to any sale of that subject.
function R.exact(native, mail)
    return mail.letterKind == "won" or native.money ~= nil
end

function R.keysOf(self, mail)
    local keys = { "s" .. R.subjectKey(mail.subject) }
    if mail.letterKind == "won" then
        local name, _, itemId = R.itemOf(self, mail)
        if itemId then keys[#keys + 1] = "i" .. itemId end
        if name then keys[#keys + 1] = "n" .. name end
    end
    return keys
end

-- A letter can have several history rows across logins. Only another part of the same size
-- invoice can use the balance. A complete letter always needs its own ledger row.
function R.fits(part, mail)
    return part == nil or (part ~= true and mail.invoiceCount == part.whole
        and mail.items[1].itemId == part.id and mail.subject == part.subject
        and (not mail.beforeTake or mail.beforeTake == part.left)
        and mail.itemCount <= part.left)
end

function R.reserve(used, i, mail)
    if not mail.invoiceCount then used[i] = true return end
    local part = used[i] or { whole = mail.invoiceCount, left = mail.beforeTake or mail.invoiceCount,
        id = mail.items[1].itemId, subject = mail.subject }
    part.left = part.left - mail.itemCount
    used[i] = part.left == 0 or part
end

-- Complete a partly matched letter first. For a sale, a row naming the money comes first:
-- one that names none fits any sale of its subject and may be a later mail's only row.
function R.pick(self, index, natives, used, mail, eligible)
    local best, preferred = nil, false
    for _, key in ipairs(R.keysOf(self, mail)) do
        for _, i in ipairs(index[key] or {}) do
            local native = natives[i]
            if R.fits(used[i], mail) and eligible(native) and R.books(self, native, mail) then
                local first = used[i] ~= nil or (mail.letterKind ~= "won" and native.money ~= nil)
                if best == nil or (first and not preferred)
                    or (first == preferred and native.at > natives[best].at) then
                    best, preferred = i, first
                end
            end
        end
    end
    return best
end

-- Pairs each mail, oldest first, with one ledger row and answers the mails left over. Marked mails
-- take back their own row first. The others take the latest row booked at or before their take, so
-- an earlier sale never takes a later one's row. A mail older than `from` takes only a row booked
-- within `BOOKING_REACH` before it that names its money: its own row may be gone, and any other may
-- be a later mail's.
function R.unaccounted(self, natives, mails, from)
    local index = {}
    local function under(key, i)
        index[key] = index[key] or {}
        table.insert(index[key], i)
    end
    for i, native in ipairs(natives) do
        if native.subject then
            under("s" .. R.subjectKey(native.subject), i)
        else
            if native.itemId then under("i" .. native.itemId, i) end
            if native.itemName then under("n" .. native.itemName, i) end
        end
    end
    local used, out = {}, {}
    for _, mail in ipairs(mails) do
        if mail.bookedAt then
            local i = R.pick(self, index, natives, used, mail, function(native)
                return native.at == mail.bookedAt
            end)
            if i then R.reserve(used, i, mail) end
        end
    end
    for _, mail in ipairs(mails) do
        if not (mail.bookedAt or mail.rebuilt) then
            local old = mail.at < from
            local i = R.pick(self, index, natives, used, mail, function(native)
                if native.at > mail.at then return false end
                return not old
                    or (mail.at - native.at <= R.BOOKING_REACH and R.exact(native, mail))
            end)
            if i then
                R.reserve(used, i, mail)
                mail.pairedAt = natives[i].at
            else
                out[#out + 1] = mail
            end
        end
    end
    return out
end

-- Fields on the saved row: `b` is when its ledger row was booked, which the ledger asks for before
-- it lets that row go, or `PART_MARK`; `r` means rebuilt, so it never happens twice.
function R.mark(store, mail, field, value)
    local row = store.rows[mail.index]
    if type(row) == "table" and row.at == mail.at and row[field] == nil then row[field] = value end
end

-- An earlier build filed some players' letters as auction mail. Where the ledger's invoices name
-- their senders, a letter from anyone else is no sale.
function R.fromHouse(senders, mail)
    if type(senders) ~= "table" or next(senders) == nil or senders[mail.party] then return true end
    if #mail.party < PARTY_BYTES - 4 then return false end
    for sender in pairs(senders) do
        if sender:sub(1, #mail.party) == mail.party then return true end
    end
    return false
end

-- Mails equal in all of this are told apart by their rank alone.
function R.familyOf(mail)
    return table.concat({ ("%.0f"):format(mail.at), mail.letterKind, mail.subject,
        ("%.0f"):format(mail.money) }, SEP)
end

function R.details(self, mail, character, occurrence)
    local buyer = mail.letterKind == "won"
    local name, count, itemId = R.itemOf(self, mail)
    local side = buyer and "buyer" or "seller"
    return {
        invoiceType = side,
        count = count,
        itemId = itemId,
        itemName = name,
        moneyCopper = (not buyer) and mail.money or nil,
        occurrence = occurrence,
        observedAt = mail.at,
        preImage = R.KEY_PREFIX .. table.concat({ character, ("%.0f"):format(mail.at), side,
            mail.subject, ("%.0f"):format(mail.money), tostring(occurrence) }, SEP),
    }
end

-- A character file copied to another character brings this history along. It counts as ours when
-- stamped with this character's name; an unstamped one, from an older build, only when nothing in
-- the file names another character or realm, and it is stamped then.
function R.owned(self, store, evidence)
    local live = liveName()
    if live == nil then return false end
    local standing = BBB.KeptStanding(store.owner, live)
    if standing == "mine" then return true end
    if standing ~= "none" then return false end
    for name in pairs(type(evidence.characters) == "table" and evidence.characters or {}) do
        if not BBB.KeptSameName(name, live) then return false end
    end
    local realm = R.answer(self, "GetKnownRealmName")
    for named in pairs(type(evidence.realms) == "table" and evidence.realms or {}) do
        if named ~= realm then return false end
    end
    store.owner = live
    return true
end

--- Pairs the whole history with the ledger first, so an older mail keeps its own row, then rebuilds
--- within the window: 30 days, but only where the ledger is known to be complete. A sale letter
--- without money is never rebuilt. Answers how many rows it wrote.
function BBB:RecoverMailHistory()
    if BBB.FIRST_OPEN ~= true then return 0 end
    local evidence = R.answer(self, "LedgerInvoiceEvidence")
    if type(evidence) ~= "table" or type(evidence.horizon) ~= "number" then return 0 end
    local now = R.answer(self, "ServerNow")
    local store = historyStore(false)
    if type(now) ~= "number" or store == nil or not R.owned(self, store, evidence) then
        return 0
    end
    local character = store.owner
    now = math.floor(now)
    local from = math.max(now - R.LOOK_BACK_DAYS * R.DAY, evidence.horizon + R.BOOKING_REACH)
    if type(evidence.lostThrough) == "number" then
        from = math.max(from, evidence.lostThrough + 1)
    end
    local mails = {}
    local rows = R.answer(self, "MailHistoryRows", { kind = "opened" })
    for _, row in ipairs(type(rows) == "table" and rows or {}) do
        if (row.letterKind == "sale" or row.letterKind == "won") and row.at <= now then
            mails[#mails + 1] = row
        end
    end
    table.sort(mails, function(a, b)
        if a.at ~= b.at then return a.at < b.at end
        return a.index < b.index
    end)
    local unaccounted = R.unaccounted(self, evidence.natives or {}, mails, from)
    for _, mail in ipairs(mails) do
        if mail.pairedAt then R.mark(store, mail, "b", mail.pairedAt) end
    end
    -- Ranked over the whole history, whatever was written before, so two mails never share a key.
    local written, family, rank = 0, {}, {}
    for _, mail in ipairs(mails) do
        local id = R.familyOf(mail)
        family[id] = (family[id] or 0) + 1
        rank[mail] = family[id]
    end
    for _, mail in ipairs(unaccounted) do
        if mail.at >= from and (mail.letterKind == "won" or mail.money >= 1)
            and R.fromHouse(evidence.senders, mail) then
            local occurrence = rank[mail]
            if occurrence and occurrence <= R.MAX_OCCURRENCE then
                local ok, done, why = pcall(self.RecordRecoveredInvoice, self,
                    R.details(self, mail, character, occurrence))
                if ok and done then
                    R.mark(store, mail, "r", true)
                    if why ~= "held" then written = written + 1 end
                end
            end
        end
    end
    return written
end

--- How many marked mails a ledger row booked at `native.at` accounts for. Ledger.lua asks as it
--- drops a row, and keeps a tombstone where none is that row's.
function BBB:MailHistoryMarked(native)
    if type(native) ~= "table" or type(native.at) ~= "number" then return 0 end
    local store = historyStore(false)
    if store == nil then return 0 end
    local count, parts = 0, {}
    for index, raw in ipairs(store.rows) do
        if type(raw) == "table" and raw.b == native.at then
            local row = readRow(raw, index)
            if row and (row.letterKind == "sale" or row.letterKind == "won")
                and R.books(self, native, row) then
                if row.invoiceCount then
                    local key = row.items[1].itemId .. SEP .. row.invoiceCount .. SEP .. row.subject
                    local units = (parts[key] or 0) + row.itemCount
                    count = count + math.floor(units / row.invoiceCount)
                    parts[key] = units % row.invoiceCount
                else
                    count = count + 1
                end
            end
        end
    end
    return count
end

--- The order matters. Stores are re-keyed first, so a guided purchase can claim its held invoice;
--- and nothing is rebuilt while an invoice is still held, because its mail has no row yet.
function BBB:RecoverKeptObservations()
    if BBB.FIRST_OPEN ~= true or BBB.LEDGER_ENABLED == false then return end
    if select(2, R.answer(self, "HeldInvoiceCount")) then
        R.answer(self, "RepairIdentityStores")
    end
    R.answer(self, "BookHeldInvoices")
    R.answer(self, "MoveRecoveredInvoices")
    if (R.answer(self, "HeldInvoiceCount") or 0) > 0 then return end
    R.answer(self, "RecoverMailHistory")
end

-- Chained, so other files' `OnRealmSettled` still runs.
do
    local previous = BBB.OnRealmSettled
    BBB.OnRealmSettled = function(addon)
        if type(previous) == "function" then pcall(previous, addon) end
        pcall(BBB.RecoverKeptObservations, BBB)
    end
end

-- Runs once a session, when the first loading screen ends.
function R.atLogin()
    if R.ran or BBB.FIRST_OPEN ~= true then return end
    R.ran = true
    pcall(BBB.RecoverKeptObservations, BBB)
end

local HANDLERS = {
    MAIL_SHOW = function()
        openVisit()
        installHooks()
    end,
    PLAYER_MONEY = function()
        if visit.purse == nil then return end
        local now = frameNow()
        if visit.lateUntil ~= nil and (now == nil or now > visit.lateUntil) then
            visit.purse = nil
            return
        end
        noteRise()
        settleLate(BBB)
    end,
    PLAYER_ENTERING_WORLD = function()
        resetVisit()
        dropUnsent()
        R.atLogin()
    end,
    MAIL_SEND_SUCCESS = function()
        -- `MAIL_SUCCESS` follows, and answers no take.
        settleSuccess()
        visit.deletes = visit.deletes + 1
        onSendSuccess(BBB)
    end,
    MAIL_SUCCESS = function()
        settleSuccess()
        visit.results = visit.results + 1
        if visit.carried then visit.carried.answered = true end
        -- It vouches for no more takes than the last walk still showed letters alike: a later one may
        -- have asked for the same letter again.
        local shown = {}
        for _, letter in ipairs(visit.snapshot or {}) do
            shown[letter.identity] = (shown[letter.identity] or 0) + 1
        end
        visit.succeededAt, visit.successes = visit.results, visit.successes + 1
        for _, stage in ipairs(visit.stages) do
            local left = shown[stage.identity] or 0
            if left > 0 and not (stage.confirmed or stage.walkSeen)
                and (stage.granted or visit.failures == stage.failures) then
                stage.granted, shown[stage.identity] = true, left - 1
            end
        end
        if visit.paymentPending then
            visit.paymentPending = nil
            settleLate(BBB)
        end
    end,
    MAIL_FAILED = function(itemID)
        visit.carried = nil
        settleSuccess()
        visit.results = visit.results + 1
        onMailFailed(itemID)
    end,
    SECURE_TRANSFER_CANCEL = doubtUnsent,
    SECURE_TRANSFER_CONFIRM_TAKE_MAIL_MONEY = onTakeMoneyAsked,
}

do
    pcall(installHooks)
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.SetScript)
            and callable(frame.RegisterEvent) then
            frame:SetScript("OnEvent", function(_, event, ...)
                local handler = HANDLERS[event]
                if handler then pcall(handler, ...) end
            end)
            for _, event in ipairs({ "MAIL_SHOW", "PLAYER_ENTERING_WORLD", "MAIL_SEND_SUCCESS",
                "MAIL_FAILED", "SECURE_TRANSFER_CANCEL", "PLAYER_MONEY", "MAIL_SUCCESS",
                "SECURE_TRANSFER_CONFIRM_TAKE_MAIL_MONEY" }) do
                pcall(frame.RegisterEvent, frame, event)
            end
        end
    end
end

-- ── The reads ───────────────────────────────────────────────────────────────

--- The kept rows, newest first, as fresh tables: `index`, `kind` ("opened" or "sent"),
--- `at`, `party` (who sent it, or whom it went to), `subject`, `money`, `cod` (paid on an
--- opened letter, asked on a sent one), `letterKind` (an opened letter's: sale, won,
--- returned, player, system), `made` (a sent letter one of the addon's lists made, not the
--- player's own hand), `counted` (a sent letter whose goods leave what goods cost,
--- LedgerProfit.lua), `items` (`{ itemId, count }`, nil where the client named none) and
--- `itemCount`. `filter.kind` keeps one kind.
function BBB:MailHistoryRows(filter)
    local out = {}
    local store = historyStore(false)
    if store == nil then return out end
    local want = type(filter) == "table" and filter.kind or nil
    for index = #store.rows, 1, -1 do
        local row = readRow(store.rows[index], index, store.since)
        if row ~= nil and (want == nil or row.kind == want) then out[#out + 1] = row end
    end
    return out
end

-- The item a subject's `%s` holds: its name and the count beside it ("Name (12)"), 1 for none.
local function itemInSubject(item)
    local name, count = item:match("^(.-) %((%d+)%)$")
    count = whole(count, 1, MAX_COUNT)
    if name and name ~= "" and count then return name, count end
    return item, 1
end

--- The item name and count in an auction mail's subject ("Name (12)"; 1 without a number), or nil.
function BBB:MailHistoryAuctionItem(subject, kind)
    if type(subject) ~= "string" then return nil end
    for _, pair in ipairs(SUBJECT_KINDS) do
        local pattern = pair[2] == kind and subjectPattern(pair[1]) or nil
        local item = pattern and subject:match(pattern)
        if item then return itemInSubject(item) end
    end
    return nil
end

--- How the player's own auction ended whose goods a letter of this subject brings back, "expired"
--- (nobody bought it) or "cancelled", then the item's name and count as the subject has them. Nil
--- for any other letter, an outbid's gold and a letter a player sent back among them.
function BBB:MailHistoryReturn(subject)
    if type(subject) ~= "string" then return nil end
    for _, pair in ipairs(SUBJECT_KINDS) do
        local pattern = pair[3] ~= nil and subjectPattern(pair[1]) or nil
        local item = pattern and subject:match(pattern)
        if item then return pair[3], itemInSubject(item) end
    end
    return nil
end

--- A number that moves whenever a row this session writes or fills may read differently, for a
--- reader that holds what it made of them (LedgerProfit.lua).
function BBB:MailHistorySerial() return moves end

--- How many letters it can read, and the most it keeps.
function BBB:MailHistorySummary()
    local summary = { held = 0, cap = rowCap() }
    local store = historyStore(false)
    for index = 1, store and #store.rows or 0 do
        if readRow(store.rows[index], index) ~= nil then summary.held = summary.held + 1 end
    end
    return summary
end

-- ── The pane ────────────────────────────────────────────────────────────────

local function call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return nil end
    local ok, a, b = pcall(object[method], object, ...)
    if not ok then return nil end
    return a, b
end

local function widgetsReady()
    return callable(UI.Stack) and callable(UI.List) and callable(UI.Frame)
        and callable(UI.Label) and callable(UI.RowCache) and callable(UI.TextBlock)
        and callable(UI.ChipGroup)
end

local TEXT = {
    chipSend = function() return label("MAIL_LOCAL_CHIP", "To send") end,
    chipOpened = function() return label("MAIL_HISTORY_CHIP_OPENED", "Opened") end,
    chipSent = function() return label("MAIL_HISTORY_CHIP_SENT", "Sent") end,
    headingOpened = function() return label("MAIL_HISTORY_HEADING_OPENED", "Opened mail") end,
    headingSent = function() return label("MAIL_HISTORY_HEADING_SENT", "Sent mail") end,
    emptyOpenedTitle = function()
        return label("MAIL_HISTORY_EMPTY_OPENED_TITLE", "No opened mail yet")
    end,
    emptySentTitle = function() return label("MAIL_HISTORY_EMPTY_SENT_TITLE", "No sent mail yet") end,
    colGold = function() return label("LOGISTICS_COLLECT_COL_GOLD", "Gold") end,
    kindSale = function() return label("MAIL_HISTORY_KIND_SALE", "Auction sale") end,
    kindWon = function() return label("MAIL_HISTORY_KIND_WON", "Auction won") end,
    kindReturned = function() return label("MAIL_HISTORY_KIND_RETURNED", "Returned") end,
    kindPlayer = function() return label("MAIL_HISTORY_KIND_PLAYER", "Player") end,
    kindSystem = function() return label("MAIL_HISTORY_KIND_SYSTEM", "System") end,
    kindLabel = function() return label("UI_COL_KIND", "Kind") end,
    tipCodPaid = function() return label("MAIL_HISTORY_TIP_COD_PAID", "Paid on delivery") end,
    tipCodAsked = function() return label("MAIL_HISTORY_TIP_COD_ASKED", "Asked on delivery") end,
    tipFrom = function() return label("UI_COL_FROM", "From") end,
    tipTo = function() return label("UI_COL_TO", "To") end,
}

local KIND_WORD = { sale = TEXT.kindSale, won = TEXT.kindWon, returned = TEXT.kindReturned,
    player = TEXT.kindPlayer, system = TEXT.kindSystem }

local function keepsText(count)
    return BBB.FormatLabel("MAIL_HISTORY_KEEPS",
        "This character keeps its last %d letters here; older ones drop off.", count)
end

local function refusedText(count)
    if count == 1 then
        return label("MAIL_HISTORY_REFUSED_ONE",
            "1 more letter this session was not kept: the history is full of this session's mail.")
    end
    return BBB.FormatLabel("MAIL_HISTORY_REFUSED",
        "%d more letters this session were not kept: the history is full of this session's mail.",
        count)
end

local function itemName(itemId, onArrive)
    local ok, name = pcall(UI.ItemName, itemId, onArrive)
    return ok and readable(name) or nil
end

local function itemWords(itemId, count, name)
    name = name or BBB.FormatLabel("MAIL_HISTORY_ITEM_FALLBACK", "Item %d", itemId)
    if count > 1 then
        return BBB.FormatLabel("MAIL_HISTORY_ITEM_QTY", "%s ×%d", name, count)
    end
    return name
end

-- The first item and how many more, or only a count where the ids are unknown.
local function itemsText(row, name)
    local items = row.items
    if items == nil then
        if row.itemCount <= 0 then return nil end
        if row.itemCount == 1 then return label("MAIL_HISTORY_ITEMS_ONE", "1 item") end
        return BBB.FormatLabel("MAIL_HISTORY_ITEMS", "%d items", row.itemCount)
    end
    if #items == 0 then return nil end
    local first = itemWords(items[1].itemId, items[1].count, name)
    if #items == 1 then return first end
    return BBB.FormatLabel("MAIL_HISTORY_ITEMS_MORE", "%s +%d", first, #items - 1)
end

local function whenText(self, at)
    if callable(UI.WhenText) then
        local ok, words = pcall(UI.WhenText, at, serverNow(self))
        if ok and type(words) == "string" then return words end
    end
    if callable(self.ScanAgeText) then
        local ok, words = pcall(self.ScanAgeText, self, at)
        if ok and type(words) == "string" then return words end
    end
    return nil
end

local function widestWhen(measure)
    if callable(UI.WidestStamp) and callable(measure) then
        local ok, width, words = pcall(UI.WidestStamp, measure)
        if ok and type(width) == "number" and width > 0 and type(words) == "string" then
            return words
        end
    end
    return "Sep 28 23:59"
end

-- Measured, because the longest word is not always the widest.
local function widestKind(measure)
    local widest, most = "", -1
    for _, word in pairs(KIND_WORD) do
        local said = word()
        local width = type(said) == "string" and (callable(measure) and measure(said) or #said) or -1
        if width > most then widest, most = said, width end
    end
    return widest
end

-- Says that the figure in a sent letter's Gold cell is a charge, not gold sent.
local function codWord() return label("LOGISTICS_COLLECT_ROW_COD", "On delivery") end

-- The room a subject keeps before the note beside it drops.
local function subjectSample()
    local form = readable(rawget(_G, "AUCTION_SOLD_MAIL_SUBJECT"))
    if form == nil or not form:find("%s", 1, true) then form = "Auction successful: %s" end
    return (form:gsub("%%s", "Netherweave Cloth", 1))
end

-- `dropOrder` 1 goes first as the window narrows.
local OPENED_COLUMNS = {
    { key = "when", titleId = "WHEN", width = 76, sample = widestWhen, cell = "text",
        sortable = true },
    { key = "party", titleId = "FROM", width = 100, cell = "text", sortable = true,
        priority = 3 },
    { key = "subject", titleId = "WHAT", cell = "text", flex = 2, sample = subjectSample,
        sortable = true },
    { key = "items", titleKey = "MAIL_HISTORY_COL_ITEMS", titleFallback = "Items", sortable = false,
        cell = "text", flex = 1, min = 110, maxWidth = 220, priority = 4, dropOrder = 2 },
    { key = "gold", titleKey = "LOGISTICS_COLLECT_COL_GOLD", titleFallback = "Gold",
        cell = "money", sortable = true },
    { key = "note", titleId = "KIND", width = 72, sample = widestKind, maxWidth = 140,
        cell = "text", sortable = true, priority = 5, dropOrder = 1 },
}

-- A sent subject is the player's own and short, so the note keeps more room here.
local SENT_COLUMNS = {
    OPENED_COLUMNS[1],
    { key = "party", titleId = "TO", width = 100, cell = "text", sortable = true,
        priority = 3 },
    { key = "subject", titleId = "WHAT", cell = "text", flex = 2, min = 96, sortable = true },
    OPENED_COLUMNS[4],
    OPENED_COLUMNS[5],
    { key = "note", titleKey = "MAIL_HISTORY_COL_NOTE", titleFallback = "Note", width = 72,
        sample = codWord, maxWidth = 140, cell = "text", sortable = true, priority = 5, dropOrder = 1 },
}

local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

-- The copper to show, and whether it is a charge the player paid.
local function goldOf(row)
    if row.kind == "opened" then
        if row.money > 0 then return row.money, false end
        if row.cod > 0 then return row.cod, true end
        return nil, false
    end
    if row.money > 0 then return row.money, false end
    if row.cod > 0 then return row.cod, false end
    return nil, false
end

-- ── Column fitting (Retail and WoW Forever) ─────────────────────────────────
--
-- Gold gets only the room its largest figure needs. A subject too wide for its cell keeps its last
-- " - " part ("- Page 21") and is cut before it.
local fit = { cuts = {}, n = 0, CUTS_MAX = 256, ELLIPSIS = "..." }

function fit.rows()
    local pane = livePane
    local provider = pane and pane.providers and pane.providers[pane.kind]
    return provider and provider.rows or {}
end

function fit.mostGold()
    local most = nil
    for _, row in ipairs(fit.rows()) do
        local figure = goldOf(row)
        if figure ~= nil and (most == nil or figure > most) then most = figure end
    end
    return most
end

-- A paid charge is drawn with a minus, so it needs its own sample.
function fit.signedGold()
    local most = nil
    for _, row in ipairs(fit.rows()) do
        local figure, charge = goldOf(row)
        if charge and (most == nil or figure > most) then most = figure end
    end
    if most == nil or not callable(BBB.FormatMoneyIcons) or not callable(UI.CompactMoney) then
        return nil
    end
    local ok, coins = pcall(BBB.FormatMoneyIcons, BBB, most)
    if not ok or type(coins) ~= "string" then return nil end
    local coin = callable(UI.CoinSize) and UI.CoinSize() or nil
    return "-" .. UI.CompactMoney(coins, coin and math.ceil(coin) or nil, nil, false)
end

function fit.widestSubject(measure)
    local widest, most = nil, -1
    for _, row in ipairs(fit.rows()) do
        local subject = readable(row.subject)
        local width = subject and measure(subject) or -1
        if width > most then widest, most = subject, width end
    end
    return widest
end

function fit.tail(words)
    local at = nil
    for found in words:gmatch("() %- ") do at = found end
    if at == nil or at <= 1 then return nil end
    return words:sub(at)
end

function fit.cutSubject(cell, subject)
    if BBB.FIRST_OPEN ~= true or type(subject) ~= "string" or not callable(UI.TextWidth) then return end
    local tail = fit.tail(subject)
    if tail == nil then return end
    local room = tonumber((call(cell, "GetWidth")))
    if room == nil or room <= 1 or UI.TextWidth(cell, 0) <= room then return end
    local _, size = call(cell, "GetFont")
    local key = tostring(size) .. "\1" .. room .. "\1" .. subject
    local cut = fit.cuts[key]
    if cut == nil then
        cut = false
        local head = subject:sub(1, #subject - #tail)
        local lo, hi = 1, #head - 1
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            local stop = mid
            while stop > 0 and (head:byte(stop + 1) or 0) >= 0x80 and head:byte(stop + 1) <= 0xBF do
                stop = stop - 1
            end
            local start = head:sub(1, stop):gsub("%s+$", "")
            local candidate = start ~= "" and (start .. fit.ELLIPSIS .. tail) or nil
            if candidate ~= nil then cell:SetUntrusted(candidate) end
            -- Nothing left before the tail: too short, not too wide.
            if candidate == nil then
                lo = mid + 1
            elseif UI.TextWidth(cell, 0) <= room then
                cut, lo = candidate, mid + 1
            else
                hi = mid - 1
            end
        end
        if fit.n >= fit.CUTS_MAX then fit.cuts, fit.n = {}, 0 end
        fit.cuts[key], fit.n = cut, fit.n + 1
    end
    cell:SetUntrusted(cut or subject)
end

function fit.columns(columns)
    if BBB.FIRST_OPEN ~= true then return end
    for _, column in ipairs(columns) do
        if column.key == "gold" then
            column.figures, column.coinRoom, column.sample = fit.mostGold, 1, fit.signedGold
        elseif column.key == "subject" then
            column.want = fit.widestSubject
        end
    end
end

local function makeProvider(owner, columns)
    local provider = { columns = columns, cache = UI.RowCache(columns), rows = {}, index = {} }
    local waiting = {}
    local function nameArrived(itemId)
        waiting[itemId] = nil
        local pane = livePane
        if not pane or pane.providers[pane.kind] ~= provider then return end
        if not call(pane, "IsVisible") then pane.dirty = true return end
        call(pane.list, "Invalidate")
    end
    local function shownName(itemId)
        if waiting[itemId] then return itemName(itemId) end
        local name = itemName(itemId, nameArrived)
        if not name then waiting[itemId] = true end
        return name
    end
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        local record = id and self.rows[id] or nil
        if cells == nil or record == nil then return end
        local cache = self.cache
        -- Asks the client for a name once, and only for rows in view.
        local first = record.items and record.items[1]
        if cells.items and first and record.nameMissing then
            local name = shownName(first.itemId)
            if name then
                memo(cache, id, "items", itemsText(record, name))
                record.nameMissing = nil
            end
        end
        for _, key in ipairs({ "when", "party", "subject", "items", "note" }) do
            if cells[key] then cells[key]:SetUntrusted(cache:Get(id, key)) end
        end
        if cells.subject then fit.cutSubject(cells.subject, cache:Get(id, "subject")) end
        -- Same mark as an empty Gold cell.
        local items = cells.items
        if items then
            local none = cache:Get(id, "items") == nil
            if none then items:SetUntrusted(UI.MONEY_MISSING) end
            call(items, "SetInk", none and "text.low" or "text.hi")
        end
        if cells.gold then
            local figure, charge = goldOf(record)
            if figure ~= nil and charge and callable(cells.gold.SetSignedCopper) then
                cells.gold:SetSignedCopper(-figure)
            else
                cells.gold:SetCopper(figure)
            end
        end
    end
    local sortField = { when = "at" }
    local function rowField(i, field) return provider.rows[i][field] end
    local function sortValue(i, key)
        if key == "gold" then
            local figure, charge = goldOf(provider.rows[i])
            return figure and (charge and -figure or figure) or 0
        end
        if key == "note" then return provider.cache:Get(i, "note") end
        return rowField(i, sortField[key] or key)
    end
    function provider:sort(key, dir)
        return self.cache:SortIndex(self.index, key, dir ~= "desc", sortValue)
    end
    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        for i, row in ipairs(self.rows) do
            memo(self.cache, i, "when", whenText(owner, row.at))
            memo(self.cache, i, "party", row.party)
            memo(self.cache, i, "subject", row.subject)
            local first = row.items and row.items[1]
            local name = first and itemName(first.itemId)
            row.nameMissing = first and not name
            memo(self.cache, i, "items", itemsText(row, name))
            local word = row.letterKind and KIND_WORD[row.letterKind]
            if row.kind == "sent" and row.money <= 0 and row.cod > 0 then word = codWord end
            memo(self.cache, i, "note", word and word() or nil)
        end
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        return #self.rows
    end
    function provider:hoverHead(id)
        local row = self.rows[id]
        return row and BBB.SafeEcho(row.subject, SUBJECT_BYTES) or nil
    end
    function provider:hoverLines(id, _, write)
        local row = self.rows[id]
        if row == nil then return end
        write:Pair((row.kind == "opened" and TEXT.tipFrom or TEXT.tipTo)(),
            BBB.SafeEcho(row.party, PARTY_BYTES))
        local word = row.letterKind and KIND_WORD[row.letterKind]
        if word then write:Pair(TEXT.kindLabel(), word()) end
        local coins = callable(BBB.FormatMoneyIcons) and function(n)
            return BBB:FormatMoneyIcons(n)
        end or tostring
        if row.money > 0 then write:Pair(TEXT.colGold(), coins(row.money)) end
        if row.cod > 0 then
            write:Pair((row.kind == "opened" and TEXT.tipCodPaid or TEXT.tipCodAsked)(),
                coins(row.cod))
        end
        for _, item in ipairs(row.items or {}) do
            write:Text(itemWords(item.itemId, item.count, shownName(item.itemId)))
        end
        if row.items == nil and row.itemCount > 0 then write:Text(itemsText(row)) end
    end
    return provider
end

--- "To send" exists only where MailLocal.lua is loaded (Retail and WoW Forever), and
--- `chips:Offer()` shows it only while there is someone to send to. `opts.onSelect(id)` hears a
--- pick.
function BBB.MailHistoryChips(parent, opts)
    opts = type(opts) == "table" and opts or {}
    if not callable(UI.ChipGroup) then return nil end
    local words = { send = TEXT.chipSend, opened = TEXT.chipOpened, sent = TEXT.chipSent }
    local chips = {}
    for _, id in ipairs(callable(BBB.MailLocalOffered) and { "send", "opened", "sent" }
        or { "opened", "sent" }) do
        chips[#chips + 1] = { id = id, text = words[id] }
    end
    local group = UI.ChipGroup(parent, {
        chips = chips, selected = opts.selected or "opened", height = opts.height,
        point = opts.point,
        onSelect = function(id)
            if callable(opts.onSelect) then pcall(opts.onSelect, id) end
        end,
    })
    if group ~= nil then
        function group:Offer()
            if callable(BBB.MailLocalOffered) then
                call(group, "SetChipShown", "send", BBB:MailLocalOffered() == true)
            end
            call(group, "Layout")
        end
        group:Select(opts.selected or "opened", true)
        group:Offer()
    end
    return group
end

-- What the last visit brought in, the cap once it is reached (from the start on the Classic
-- manifests, which sum no visit), and what this session could not keep.
local function noteText(owner, kind)
    local words = {}
    if not callable(owner.MailVisitLine) then
        words[1] = keepsText(rowCap())
    else
        if kind == "opened" then words[1] = owner:MailVisitLine() end
        local store = historyStore(false)
        if store ~= nil and #store.rows >= rowCap() then words[#words + 1] = keepsText(rowCap()) end
    end
    if sessionRefused > 0 then words[#words + 1] = refusedText(sessionRefused) end
    return table.concat(words, " ")
end

local HEAD_HEIGHT = 22
local LIST_GAP = "md"

-- The width of a space token, for `FixedHeight`.
local function spaceOf(token, fallback)
    local theme = UI.Theme
    if type(theme) == "table" and callable(theme.space) then
        local ok, value = pcall(theme.space, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

--- Call `Refresh()` after `SetKind`. The pane repaints itself as rows land while it is on the
--- screen.
function BBB.MailHistoryBuildPane(owner, parent, opts)
    opts = type(opts) == "table" and opts or {}
    if type(parent) ~= "table" or not widgetsReady() then
        return nil
    end
    local pane = UI.Frame(parent, {})
    if pane == nil then return nil end
    pane.stack = UI.Stack(pane, {
        gap = "xs",
        point = { { "TOPLEFT", pane, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 } },
    })
    if pane.stack == nil then return nil end
    local host = pane.stack
    pane.kind = "opened"

    pane.heading = UI.Label(host, { font = "head", color = "text.head" })
    pane.stack:Add(pane.heading, { height = HEAD_HEIGHT })
    pane.chips = BBB.MailHistoryChips(host, {
        selected = "opened", height = HEAD_HEIGHT,
        point = { "RIGHT", pane.heading, "RIGHT", 0, 0 },
        onSelect = opts.onSelect,
    })

    pane.list = UI.List(host, {
        height = 22 + 20, stateFill = true,
        emptyState = {
            titleResolver = function()
                return pane.kind == "sent" and TEXT.emptySentTitle() or TEXT.emptyOpenedTitle()
            end,
        },
        sort = { key = "when", dir = "desc", markOnly = true },
    })
    fit.columns(OPENED_COLUMNS)
    fit.columns(SENT_COLUMNS)
    pane.providers = {
        opened = makeProvider(owner, OPENED_COLUMNS),
        sent = makeProvider(owner, SENT_COLUMNS),
    }
    pane.listSpec = { fill = true, min = 22 + 20, gap = LIST_GAP }
    if pane.list then pane.stack:Add(pane.list, pane.listSpec) end

    pane.note = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.low" })
    pane.stack:Add(pane.note, { measure = true, gap = LIST_GAP })

    function pane:SetKind(kind)
        if kind ~= "opened" and kind ~= "sent" then return false end
        pane.kind = kind
        if pane.chips then pane.chips:Select(kind, true) end
        return true
    end

    function pane:Refresh()
        if pane.heading then
            pane.heading:SetResolver(pane.kind == "sent" and TEXT.headingSent or TEXT.headingOpened)
        end
        call(pane.chips, "Offer")
        local provider = pane.providers[pane.kind]
        provider:Fill(owner:MailHistoryRows({ kind = pane.kind }))
        if pane.list then pane.list:SetProvider(provider) end
        -- `Refresh` reads the store once, above; the note must not read it again.
        local words = noteText(owner, pane.kind)
        pane.noteless = words == ""
        if pane.note then pane.note:SetResolver(function() return words end) end
        call(pane.note, (pane.folded or pane.noteless) and "Hide" or "Show")
        call(pane.stack, "Reflow")
        pane.dirty = nil
        return true
    end

    function pane:IsEmpty()
        local provider = pane.providers[pane.kind]
        return provider ~= nil and provider:count() == 0
    end

    -- For when a mail's card needs the room: "note" hides the note, "list" leaves only the heading,
    -- nil shows everything.
    function pane:Fold(level)
        if level ~= "note" and level ~= "list" then level = nil end
        if pane.folded == level then return false end
        pane.folded = level
        call(pane.note, (level or pane.noteless) and "Hide" or "Show")
        for _, part in ipairs({ pane.list, pane.chips }) do
            call(part, level == "list" and "Hide" or "Show")
        end
        call(pane.stack, "Reflow")
        return true
    end

    -- The height without the list, at a fold level: "whole" for the full pane, nil for the current
    -- one.
    function pane.FixedHeight(frame, level)
        if level == nil then level = frame.folded end
        if level == "list" then return HEAD_HEIGHT end
        local gap = spaceOf(LIST_GAP, 8)
        if level == "note" then return HEAD_HEIGHT + gap end
        local note = not frame.noteless and frame.note and callable(frame.note.ContentHeight)
            and frame.note:ContentHeight() or 0
        return HEAD_HEIGHT + gap + (note > 0 and note + gap or 0)
    end

    -- `IsVisible`, because a shown pane in a closed window still answers `IsShown`.
    function pane:RowsChanged()
        if call(pane, "IsVisible") then
            pane:Refresh()
        else
            pane.dirty = true
        end
    end
    call(pane, "HookScript", "OnShow", function()
        if pane.dirty then pane:Refresh() end
    end)
    livePane = pane
    call(pane, "Hide")
    return pane
end
