-- MailHistory.lua — the mail this character opened and the mail it sent, for the Mail
-- tab's Opened and Sent lists: the capture, the store, the reads and the pane.
--
-- A row exists only where the client answered. An opened letter is a take (whoever
-- pressed it: the game's Open All, a click on the mailbox, another addon's call) that a
-- later inbox walk saw change the letter, or, where a letter just like it took its place
-- in the list, that the character's mail total counted out; a letter that leaves with no
-- take behind it (returned, deleted, expired) is not one. A sent letter is a `SendMail`
-- the server confirmed. Both directions go through one writer each (`RecordMailOpened`,
-- `RecordMailSent`), which a take or send reported by two observers writes once.
--
-- `mailHistory` (BootyBayBrokerCharDB) is the player's own record: never uploaded and
-- never read by the desktop app, never a money figure of its own (the ledger books mail
-- money, and on Retail and WoW Forever rebuilds from this record an auction mail no invoice
-- pass booked), and never dropped by the logout net. At its cap the oldest row goes, but
-- never one this session wrote: past that a new row is refused and counted.
--
-- It only reads the client: every client call here is a read or a post-hook.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION: this file loads before the locale table exists.
local label = BBB.LocaleLabel

-- Rows one character keeps; AppData.lua may lower it, never raise it past the ceiling
-- the SavedVariables budget measured.
BBB.MAIL_HISTORY_MAX = BBB.MAIL_HISTORY_MAX or 500
local ROWS_CEILING = 500

local SV_GLOBAL = "BootyBayBrokerCharDB"
local PARTY_BYTES = 64
local SUBJECT_BYTES = 128
local MAX_COPPER = 2 ^ 53
local MAX_COUNT = 2147483647
-- The receive limit, and the most attachment slots a read walks.
local MAX_SLOTS = 16
-- Takes one mailbox visit remembers until a walk or a settle answers them.
local MAX_STAGES = 64
-- How long after the close a take still waiting is answered by the purse.
local LATE_SECONDS = 5
-- How long the Send press's reading of the frame stands in for the send's own.
local PRESS_SECONDS = 5
local SEP = "\30"

local KINDS = { sale = true, won = true, returned = true, player = true, system = true }

-- The client's own subjects for the mail an auction house sends, each a kind.
local SUBJECT_KINDS = {
    { "AUCTION_SOLD_MAIL_SUBJECT", "sale" },
    { "AUCTION_WON_MAIL_SUBJECT", "won" },
    { "AUCTION_EXPIRED_MAIL_SUBJECT", "returned" },
    { "AUCTION_REMOVED_MAIL_SUBJECT", "returned" },
    { "AUCTION_OUTBID_MAIL_SUBJECT", "returned" },
}

local TAKE_CALLS = { "TakeInboxMoney", "TakeInboxItem", "AutoLootMailItem" }

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function whole(value, low, high)
    local n = tonumber(value)
    if not n or n ~= n or n ~= math.floor(n) or n < low or n > high then return nil end
    return n
end

local function copper(value) return whole(value, 0, MAX_COPPER - 1) or 0 end

-- A string the client handed over, refused where it is one of Retail's secret values.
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

-- The item id an item link names, through Containers.lua's parser.
local function linkId(link)
    local containers = BBB.Containers
    if type(link) ~= "string" or type(containers) ~= "table"
        or not callable(containers.ParseItemLink) then
        return nil
    end
    local ok, id = pcall(containers.ParseItemLink, link)
    return ok and whole(id, 1, MAX_COUNT) or nil
end

-- ── The store ───────────────────────────────────────────────────────────────

local function charDb(create)
    local db = rawget(_G, SV_GLOBAL)
    if type(db) ~= "table" then
        if not create then return nil end
        db = {}
        _G[SV_GLOBAL] = db
    end
    return db
end

-- The character this file is, through the addon's own reader, or nil.
local function liveName()
    if not callable(BBB.GetPlayerName) then return nil end
    local ok, name = pcall(BBB.GetPlayerName, BBB)
    if not (ok and type(name) == "string" and name ~= "" and #name <= PARTY_BYTES) then
        return nil
    end
    return name
end

-- The store, or nil. One whose rows are unreadable is refused rather than replaced: it
-- is the player's record. On Retail and WoW Forever a new one is stamped with its character's
-- name, since a character file copied to another character carries it, and while that name is
-- unreadable none is written.
local function historyStore(create)
    if create and BBB.FIRST_OPEN == true and liveName() == nil then return nil end
    local db = charDb(create)
    if db == nil then return nil end
    local store = db.mailHistory
    if store == nil then
        if not create then return nil end
        store = { v = 1, refused = 0, rows = {} }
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

-- Rows this session appended: the newest ones, which the cap never drops. And the letters
-- this session refused for them; the store's own `refused` counts every session's.
local sessionRows, sessionRefused = 0, 0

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
-- repaired).
local function readRow(row, index)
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
    return {
        index = index, kind = kind, at = at, party = party, subject = subject,
        money = whole(row.c, 0, MAX_COPPER - 1) or 0,
        cod = whole(row.cod, 0, MAX_COPPER - 1) or 0,
        letterKind = (kind == "opened" and KINDS[row.t]) and row.t or nil,
        made = kind == "sent" and row.t == "list" or nil,
        items = items, itemCount = count,
        -- The recovery's marks (R.mark): the moment of the ledger row that accounted for this
        -- auction mail, or that a row was rebuilt from it.
        bookedAt = whole(row.b, 1, 2 ^ 40), rebuilt = row.r == true or nil,
    }
end

-- ── The pane that repaints when a row lands ─────────────────────────────────

-- The Mail section builds one; a rebuilt section's pane takes the old one's place.
local livePane = nil

local function announce()
    local pane = livePane
    if pane ~= nil and callable(pane.RowsChanged) then pcall(pane.RowsChanged, pane) end
end

-- Append a row at the cap's rule. Answers the stored row, or nil where it was refused.
local function append(row)
    local store = historyStore(true)
    if store == nil then return nil end
    local rows = store.rows
    local limit = rowCap()
    while #rows >= limit do
        if #rows - sessionRows <= 0 then
            store.refused = (whole(store.refused, 0, MAX_COUNT - 1) or 0) + 1
            sessionRefused = math.min(sessionRefused + 1, MAX_COUNT)
            announce()
            return nil
        end
        table.remove(rows, 1)
    end
    rows[#rows + 1] = row
    sessionRows = math.min(sessionRows + 1, #rows)
    return row
end

-- ── What one letter holds ───────────────────────────────────────────────────

-- A letter's content as the history counts it: the gold, a charge paid, the items by
-- id (nil where the client named none), and how many attachments where it named none.
local function emptyContent(content)
    if content.money > 0 or content.cod > 0 or content.count > 0 then return false end
    return next(content.items or {}) == nil
end

local function countOf(items)
    local n = 0
    for _, count in pairs(items or {}) do n = n + count end
    return n
end

-- A row's figures, the sum of what every take on its letter handed over.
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
end

-- ── The mailbox visit ───────────────────────────────────────────────────────

-- The last inbox walk's letters and the takes no walk or settle has answered yet:
-- `stages` keeps only the newest MAX_STAGES, fewer than one full inbox's Open All makes.
-- `total` is the character's mail count at the last walk, and `owed` how many letters
-- that count says left the character that no walk has seen leave the list (below zero
-- while the walks are ahead of the count). `purse` is the last purse read, `rises`
-- the newest rises of it this visit (`gold`, `at`), `gained` the sum of every rise,
-- `claimed` per amount the answered takes' gold, `claimedGold` their sum, and `lateUntil`
-- the end of the closed visit's wait.
-- `results` counts the mail results (MAIL_SUCCESS, MAIL_FAILED) the visit has heard, and
-- `failures` the failures among them that named no item. `asking` is the frame the take-money
-- dialog last asked in, until the next take is hooked. `opened` is every letter an answered take
-- was on, once each, and `movedAt` when the last take was made or answered.
local function freshVisit()
    return { snapshot = nil, stages = {}, total = nil, owed = 0, purse = nil, rises = {},
        gained = 0, claimed = {}, claimedGold = 0, lateUntil = nil, results = 0, failures = 0,
        opened = {}, movedAt = nil }
end

local visit = freshVisit()

-- MailNotices.lua sums a visit once its takes go quiet (Retail and WoW Forever).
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

-- The client's auction subjects as patterns, the `%s` a capture.
local function subjectPattern(global)
    local form = readable(rawget(_G, global))
    if form == nil then return nil end
    local escaped = form:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
    escaped = escaped:gsub("%%%%s", "(.+)")
    return "^" .. escaped .. "$"
end

-- A letter a player can reply to is never the auction house's, whatever its subject says.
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

-- The invoice names the auction's side where the client reads one.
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

-- A letter as one walk read it, normalized: `items` nil where the client named none.
local function normalize(raw)
    if type(raw) ~= "table" then return nil end
    local letter = {
        index = whole(raw.index, 1, 1000),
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

-- Whether `now` can be `was` after a take. A take hands over all of a letter's gold or
-- none of it, and whole attachments: the gold is what it was or gone, a charge it still
-- shows is the one it had, no attachment was added, and a letter with as many
-- attachments as before holds the same ones.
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

-- What left a letter between two walks; `now` nil where the whole letter went.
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

-- The walk's reading of `letter`: the same letter, else one of its family it can have
-- shrunk from, a take having lightened it since the walk (the game's Open All takes a
-- letter's gold, then one attachment per step, and every part joins the same row). The
-- letter at the same index wins either match.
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

-- Whether a take call is hooked: then a letter that left with no take behind it was
-- returned, deleted or expired.
local hooked = {}
-- Take calls and SendMail calls made this session, whoever made them, as the hooks saw them.
local takesMade, sendsMade = 0, 0

local function takesHooked()
    for _, name in ipairs(TAKE_CALLS) do
        if hooked[name] then return true end
    end
    return false
end

local function newStage(letter, kind, content, link)
    local stage = {
        identity = letter.identity, family = letter.family, sender = letter.sender,
        subject = letter.subject, kind = kind, content = content, letter = link,
        confirmed = false, walkSeen = false, settleSeen = false,
        -- Made since the last walk: its letter was there after that walk.
        recent = true,
    }
    local stages = visit.stages
    stages[#stages + 1] = stage
    while #stages > MAX_STAGES do table.remove(stages, 1) end
    return stage
end

-- The oldest take on a letter of `identity` that `seen` has not answered, an unconfirmed
-- one first.
local function stageFor(identity, seen)
    for _, unconfirmedOnly in ipairs({ true, false }) do
        for _, stage in ipairs(visit.stages) do
            if stage.identity == identity and not stage[seen]
                and (not unconfirmedOnly or not stage.confirmed) then
                return stage
            end
        end
    end
    return nil
end

-- A take answered: its letter's row takes what it handed over. `held` is the row of the
-- letter the take was on (nil where nothing was taken from it before): a second take on
-- one letter joins its row, a take on a letter just like it never does, and a second
-- observer's reading of one take replaces the first's. Answers whether the letter is on
-- the list.
local function confirm(self, stage, content, held)
    if not stage.confirmed then
        local gold = content.money - content.cod
        if gold > 0 then
            visit.claimed[gold] = (visit.claimed[gold] or 0) + 1
            visit.claimedGold = visit.claimedGold + gold
        end
    end
    stage.confirmed = true
    local state = stage.state or held
    if state == nil then
        if emptyContent(content) then return false end
        state = { parts = {}, kind = stage.kind, row = append({ k = "o", at = serverNow(self) or 1,
            who = stage.sender, sub = stage.subject, t = stage.kind, c = 0, cod = 0 }) }
        visit.opened[#visit.opened + 1] = state
    end
    stage.state = state
    state.parts[stage] = content
    visit.movedAt = frameNow()
    tellNotices("MailVisitMoved")
    if state.row ~= nil then
        paint(state)
        announce()
    end
    return state.row ~= nil
end

-- One take, read at the call: the post-hook runs before the server's answer reaches the
-- inbox, so the letter still holds what the call is about to hand over.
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

local function readHeader(index)
    local fn = rawget(_G, "GetInboxHeaderInfo")
    if not callable(fn) then return nil end
    local ok, _, _, sender, subject, money, cod, _, count, _, returned, _, canReply, isGM =
        pcall(fn, index)
    if not ok then return nil end
    return normalize({ index = index, sender = sender, subject = subject, money = money,
        cod = cod, count = count, returned = returned, canReply = canReply, isGM = isGM })
end

-- The client's mail counts at a take, listed and held: they move once a take is answered.
-- Nil where either is unreadable.
local function inboxCounts()
    local fn = rawget(_G, "GetInboxNumItems")
    if not callable(fn) then return nil end
    local ok, listed, held = pcall(fn)
    if not ok then return nil end
    listed, held = BBB.PlainValue(listed), BBB.PlainValue(held)
    if listed == nil or held == nil then return nil end
    return tostring(listed) .. "/" .. tostring(held)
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
    -- `left` is the letter as the take leaves it, where the server grants it.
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
    visit.movedAt = frameNow()
    stage.fromPlayer = letter.canReply or letter.returned
    stage.after = identityOf(left)
    stage.empties = left.money == 0 and left.cod == 0 and left.count == 0
    stage.index, stage.results, stage.counts = index, visit.results, inboxCounts()
    stage.failures = visit.failures
    local asking = visit.asking
    visit.asking = nil
    if asking ~= nil and content.money > 0 and stage.fromPlayer
        and (asking == true or asking == frameNow()) then
        stage.held = true
    end
end

-- A walk's reading of a changed letter covers every take on it since the last walk:
-- the takes that followed `stage` on that letter, down to the identity the letter now
-- shows (`upTo`, nil where it left), are answered by it and add nothing of their own.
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
        at = following.after
    end
end

-- Takes of one letter's gold made before any of them was answered (a second click on the
-- gold; no mail result came and the client's counts held between them) repeat one another:
-- the walk that saw that gold leave answers them all (coverRepeats), and they add nothing of
-- their own, since a letter's gold leaves once; the server refused the rest. `carrying` counts
-- the takes that carried the letter's items with its gold too, for the failures alone.
local function waitingRepeat(stage, other, carrying)
    return other ~= stage and stage.index ~= nil and other.after ~= nil and not other.confirmed
        and not other.walkSeen and other.identity == stage.identity and other.index == stage.index
        and other.results == stage.results and other.counts == stage.counts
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

local function file(into, letter)
    local list = into[letter.identity]
    if list == nil then list = {} into[letter.identity] = list end
    list[#list + 1] = letter
end

-- The newest letter of `list`, removed from it: one read as unchanged where there is one,
-- else one read as an earlier letter grown lighter.
local function pull(list)
    if list == nil then return nil end
    for i = #list, 1, -1 do
        if list[i].unchanged then return table.remove(list, i) end
    end
    return table.remove(list)
end

-- Answer `stage` with what its hook read, on the row of the letter it was on. That letter
-- is one the walk read as still there, which is then a newcomer and loses the row it was
-- handed; or one another take, still waiting, left as this take found it, and that take
-- is answered with this one; or one that arrived and left between two walks. Waiting
-- takes alike in what they read stand in for each other (a take the server refused
-- waits for good), so the other take is the nearest before this one, else the first after.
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
    return stage.state
end

-- The takes a walk's own comparison cannot answer: a letter just like the taken one
-- arrived in the same interval (the mail window refills a list the character's mail
-- overflows), so the two walks read one list, or the letter arrived and left between
-- them. `kept` holds, per identity, the letters this walk read as an earlier letter
-- (unchanged, or grown lighter); `fresh`, the letters it matched to none; `listed`, every
-- identity it read. A take needs one witness besides its hook: the letter as the take
-- leaves it standing among the newcomers, or, for a take that empties its letter, a
-- departure the character's mail total counted that no walk saw. Oldest first; a take
-- made before the last walk on a letter nothing listed now is like (one the server
-- refused waits for good) comes after the rest.
local function answerMasked(self, kept, fresh, listed)
    for _, likely in ipairs({ true, false }) do
        for _, stage in ipairs(visit.stages) do
            if stage.after ~= nil and not stage.confirmed and not stage.walkSeen
                and (listed[stage.identity] or stage.recent or false) == likely then
                local lighter = fresh[stage.after]
                local landed = lighter and table.remove(lighter, 1) or nil
                if landed ~= nil then
                    landed.state = answerUnseen(self, stage, kept, fresh)
                    file(kept, landed)
                elseif stage.empties and visit.owed > 0 then
                    visit.owed = visit.owed - 1
                    answerUnseen(self, stage, kept, fresh)
                end
            end
        end
    end
end

--- Mail.lua's walk of the open mailbox, one record per letter it read (`index`,
--- `sender`, `subject`, `money`, `cod`, `count`, `returned`, `canReply`, `isGM`, and
--- `items` `{ [itemId] = count }` where the client named them all), and `total`, how
--- many mails the character has (nil where the client did not say). A letter that shrank
--- or left since the last walk, with a take behind it, is an opened letter.
function BBB:MailHistoryObserveInbox(letters, total)
    if type(letters) ~= "table" then return end
    local now = {}
    for _, raw in ipairs(letters) do
        local letter = normalize(raw)
        if letter then now[#now + 1] = letter end
    end
    local was = visit.snapshot
    visit.snapshot = now
    total = whole(total, 0, MAX_COUNT)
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
    local hookedNow = takesHooked()
    local kept, fresh, listed = {}, {}, {}
    for _, letter in ipairs(now) do listed[letter.identity] = true end
    for _, family in ipairs(order) do
        local after = byFamily[family] or {}
        local claimed, changed = {}, {}
        -- Unchanged letters first, so a shrunk one is never matched to its twin.
        for _, p in ipairs(before[family]) do
            local hit = nil
            for j, c in ipairs(after) do
                if not claimed[j] and c.identity == p.identity and sameItems(p, c) then
                    hit = j
                    break
                end
            end
            if hit then
                claimed[hit] = true
                after[hit].state = after[hit].state or p.state
                after[hit].unchanged = true
                file(kept, after[hit])
            else
                changed[#changed + 1] = p
            end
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
                local stage = stageFor(p.identity, "walkSeen")
                if stage == nil and not hookedNow then
                    stage = newStage(p, kindOfHeader(p), content, p)
                end
                if stage ~= nil then
                    stage.walkSeen = true
                    -- The row is the changed letter's own, never the one the take's hook
                    -- read at that index: the list moves between a take and this walk.
                    confirm(self, stage, content, p.state)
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
    if hookedNow then answerMasked(self, kept, fresh, listed) end
    for _, stage in ipairs(visit.stages) do stage.recent = nil end
    -- A departure the total counted and no waiting take explains answers no later one.
    if visit.owed > 0 then visit.owed = 0 end
end

-- A reported take, answered with what its hook read. Its row is the one the last walk's
-- reading of that letter holds, and that reading keeps it for the walk that follows.
local function settle(self, stage)
    local letter = stage.letter
    local recorded = confirm(self, stage, stage.content, letter and letter.state or nil)
    if letter ~= nil then letter.state = letter.state or stage.state end
    return recorded
end

-- ── A take answered once the walks stopped ──────────────────────────────────
--
-- A take still waiting when the mailbox closes gets no walk: the inbox stops answering.
-- Its gold's own witness is the purse. Until LATE_SECONDS after the close, a waiting take
-- is answered by a rise of exactly its gold that no answered take accounts for, oldest take
-- first, and never past the gold the purse gained this visit; one the server refused waits
-- for good (mayBeRefused), and so does one the take-money dialog may hold (held). Each is a row
-- of its own: the run takes identical letters where the last one stood, which the last walk's
-- reading of that index cannot tell apart. Mail.lua takes that gold out of the mailbox reading
-- it last stored.

local function purseNow()
    local fn = rawget(_G, "GetMoney")
    if not callable(fn) then return nil end
    local ok, value = pcall(fn)
    if not ok then return nil end
    return whole(BBB.PlainValue(value), 0, MAX_COPPER - 1)
end

local function noteRise()
    local now = purseNow()
    if now == nil then return end
    local was = visit.purse
    visit.purse = now
    if was == nil or now <= was then return end
    local rises = visit.rises
    rises[#rises + 1] = { gold = now - was, at = frameNow() }
    visit.gained = visit.gained + (now - was)
    -- The oldest rise of an amount is the one its oldest claim took.
    while #rises > MAX_STAGES * 2 do
        local gone = table.remove(rises, 1).gold
        local claimed = visit.claimed[gone]
        if claimed then visit.claimed[gone] = claimed > 1 and claimed - 1 or nil end
    end
end

-- The rise no answered take accounts for that `gold` can be, the oldest of its amount.
local function unclaimedRise(gold)
    local skip = visit.claimed[gold] or 0
    for _, rise in ipairs(visit.rises) do
        if rise.gold == gold then
            if skip == 0 then return rise end
            skip = skip - 1
        end
    end
    return nil
end

-- Whether the failures naming no item since `stage`'s call could be the refusals of it and every
-- repeat of it still waiting. Mail results are one stream every take, delete and send shares, so
-- each such failure may refuse any one waiting command; a letter's repeats stand for one answer.
local function mayBeRefused(stage)
    local since = visit.failures - (stage.failures or visit.failures)
    if since <= 0 then return false end
    local takes = 1
    for _, other in ipairs(visit.stages) do
        if waitingRepeat(stage, other, true) then takes = takes + 1 end
    end
    return since >= takes
end

-- WoW Forever's and Retail's take-money dialog holds a take of a stranger's gold until the player
-- answers it, and neither a decline nor a hide is sure to fire anything, so a take it may hold
-- is `held`: one still waiting when it asks (an ask after the call), and the take hooked in the
-- ask's own frame (an ask inside the call). Only a letter a player sent or returned carries a
-- stranger's gold; the auction house's and the game's own never wait on the dialog.
local function onTakeMoneyAsked()
    for _, stage in ipairs(visit.stages) do
        if stage.after ~= nil and not stage.confirmed and not stage.walkSeen
            and stage.content.money > 0 and stage.fromPlayer then
            stage.held = true
        end
    end
    visit.asking = frameNow() or true
end

local function settleLate(self)
    local lateUntil = visit.lateUntil
    local now = frameNow()
    if lateUntil == nil or now == nil or now > lateUntil then return end
    for _, stage in ipairs(visit.stages) do
        local gold = stage.content.money - stage.content.cod
        if stage.after ~= nil and not stage.confirmed and not stage.walkSeen and gold > 0
            and visit.claimedGold + gold <= visit.gained and not stage.held
            and not mayBeRefused(stage) then
            local rise = unclaimedRise(gold)
            if rise ~= nil then
                confirm(self, stage, stage.content, nil)
                coverRepeats(stage)
                if callable(self.MailGoldLeft) then
                    pcall(self.MailGoldLeft, self, gold, rise.at, stage.letter ~= nil)
                end
            end
        end
    end
end

--- Mail.lua's close of the mailbox, after its last walk: from now until LATE_SECONDS on, a
--- take still waiting is answered by the purse.
function BBB:MailHistoryClosed()
    local now = frameNow()
    if visit.purse == nil or now == nil then return end
    noteRise()
    visit.lateUntil = visit.lateUntil or now + LATE_SECONDS
    settleLate(self)
end

--- Record an opened letter a caller reports (`sender`, `subject`, `moneyCopper`,
--- `codCopper`, `attachments` as the letter stood before the take, and `outcome`). A take
--- an inbox walk already recorded is the same row. `items` (`{ itemId, qty }`) and
--- `letterKind` describe a letter no take hook read. Answers whether the letter is on
--- record.
function BBB:RecordMailOpened(entry)
    if type(entry) ~= "table" then return false end
    if entry.outcome ~= nil and entry.outcome ~= "taken" and entry.outcome ~= "partial" then
        return false
    end
    local letter = normalize({ sender = entry.sender, subject = entry.subject,
        money = entry.moneyCopper, cod = entry.codCopper, count = entry.attachments })
    if letter == nil then return false end
    local stage = stageFor(letter.identity, "settleSeen")
    if stage ~= nil then
        stage.settleSeen = true
        if stage.confirmed then return true end
        return settle(self, stage)
    end
    -- With the take calls hooked, a letter whose take is on record was reported before.
    if takesHooked() then
        for _, held in ipairs(visit.stages) do
            if held.identity == letter.identity and held.confirmed then return true end
        end
    end
    local items = nil
    if type(entry.items) == "table" then
        items = {}
        for _, item in ipairs(entry.items) do
            local id = type(item) == "table" and whole(item.itemId, 1, MAX_COUNT) or nil
            local n = type(item) == "table" and whole(item.qty or item.count, 1, MAX_COUNT)
                or nil
            if id and n then items[id] = (items[id] or 0) + n end
        end
    end
    local content = { money = letter.money, cod = letter.cod,
        count = items and 0 or letter.count, items = items }
    local kind = KINDS[entry.letterKind] and entry.letterKind or kindOfHeader(letter)
    stage = newStage(letter, kind, content, snapshotLetter(letter))
    stage.settleSeen = true
    return settle(self, stage)
end

--- What the answered takes of this mailbox visit brought in, past the first `after` letters: `{
--- sold, gold, bought, returned }`, how many letters of each kind and the gold the sold ones held;
--- how many letters that reads up to; how many the character still has, where the client said; and
--- the GetTime of the last take or answer.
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

--- Repaint the Mail page's lists where they show: their note reads anew.
function BBB:MailHistoryRepaint()
    announce()
end

-- ── Sent ────────────────────────────────────────────────────────────────────

-- The send the server has not answered yet, and the Send press's reading of the frame.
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

-- Blizzard's money box and which way its Send applies it: gold sent, or a charge asked.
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

-- A letter to one of the player's own characters is on its way to it (MailOnWay.lua, Retail and
-- WoW Forever), filed once and only with what it carried known.
local function fileOnWay(self, out)
    if out.onWay or not callable(self.MailOnWayNote) then return end
    local ok, filed = pcall(self.MailOnWayNote, self, out)
    out.onWay = ok and filed == true
end

local function writeSent(self, out)
    local row = append({ k = "s", at = serverNow(self) or 1, who = out.recipient,
        sub = out.subject, c = out.money, cod = out.cod, i = packItems(out.items),
        t = out.reported and "list" or nil })
    out.written = row or false
    fileOnWay(self, out)
    if row ~= nil then announce() end
    return row ~= nil
end

local function onSendSuccess(self)
    local out = outgoing
    if out == nil or out.written ~= nil then return end
    writeSent(self, out)
end

local function dropUnsent()
    if outgoing ~= nil and outgoing.written == nil then outgoing = nil end
end

-- A failure naming an item, with no send waiting, is a refused take of that item: it
-- handed nothing over, so the newest waiting take of the item is answered by no walk. One
-- naming no item is counted, a send waiting or not, for the purse's answers (mayBeRefused).
local function onMailFailed(itemID)
    local id = whole(itemID, 1, MAX_COUNT)
    if id == nil then visit.failures = visit.failures + 1 end
    if outgoing ~= nil and outgoing.written == nil then return dropUnsent() end
    if id == nil then return end
    local stages = visit.stages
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

--- Record a sent letter the mail lane confirmed (`recipient`, `subject`, `items` as
--- `{ itemId, qty }`, `moneyCopper`, `codCopper`). The send's own hook and this report
--- describe one mail: it is one row, with the lane's items where the frame read none, marked
--- as a letter one of the addon's own lists made. Answers whether the letter is on record.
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

-- ── The hooks and the events ────────────────────────────────────────────────

-- Post-hooks on the client's own calls, chained with any other addon's, and a press hook
-- on Send that reads the frame before the send takes it. Each once per name.
local function installHooks()
    local hook = rawget(_G, "hooksecurefunc")
    if not callable(hook) then return end
    local handlers = {
        TakeInboxMoney = function(index)
            takesMade = takesMade + 1
            pcall(onTake, "TakeInboxMoney", index)
        end,
        TakeInboxItem = function(index, slot)
            takesMade = takesMade + 1
            pcall(onTake, "TakeInboxItem", index, slot)
        end,
        AutoLootMailItem = function(index)
            takesMade = takesMade + 1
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

--- How many take calls the hooks above have seen this session, whoever made them: a mail
--- result after one may be that take's, not a send's (MailAdapter.lua).
function BBB:MailTakesMade()
    return takesMade
end

--- The same for SendMail, nil where it is not hooked: a success after another call than a lane's own is
--- not that lane's.
function BBB:MailSendsMade()
    local call = "SendMail"
    return hooked[call] and sendsMade or nil
end

-- ── What no ledger row kept: the mail history's account ─────────────────────
--
-- Retail and WoW Forever (BBB.FIRST_OPEN). As the world first loads, and at the realm edge
-- (BBB.OnRealmSettled): the auction invoices the mail pass held for want of a
-- realm are booked (Mail.lua), recovered rows move into the upload store once the desktop
-- app reads them (Ledger.lua), and every opened auction mail of the last 30 days this
-- history keeps that no ledger row accounts for becomes a recovered row
-- (docs/superpowers/specs/2026-11-20-identity-resilience.md § 7).

local R = {
    DAY = 86400,
    LOOK_BACK_DAYS = 30,
    -- A native row is booked by the sweep before its mail's take, so a take is vouched for
    -- only where the ledger keeps every row from this long before it.
    BOOKING_REACH = 60,
    MAX_OCCURRENCE = 64,
    -- A recovered row's key starts with a control byte no realm key starts with, so it never
    -- equals a mail invoice's.
    KEY_PREFIX = "\031mail" .. SEP,
}

function R.answer(self, name, ...)
    local f = self[name]
    if type(f) ~= "function" then return nil end
    local ok, first, second, third = pcall(f, self, ...)
    if not ok then return nil end
    return first, second, third
end

-- A subject this record clipped (SUBJECT_BYTES) is compared on what it kept.
function R.subjectKey(subject)
    return subject:sub(1, SUBJECT_BYTES - 4)
end

function R.sameSubject(native, kept)
    if native == kept then return true end
    return #kept >= SUBJECT_BYTES - 4 and native:sub(1, #kept) == kept
end

-- The item a mail names: its name and count off the subject, the id and count off the
-- history's one attachment where it kept one.
function R.itemOf(self, mail)
    local name, count = R.answer(self, "MailHistoryAuctionItem", mail.subject, mail.letterKind)
    local itemId = nil
    if type(mail.items) == "table" and #mail.items == 1 then
        itemId, count = mail.items[1].itemId, mail.items[1].count
    end
    return name, count or 1, itemId
end

-- Whether `native` can be the row that booked `mail`: an invoice of the same subject and
-- side (a sale the seen-set names, of either), with the same money taken for a sale where
-- the client reported it; or, for a won mail, the guided purchase of the same item and
-- count, which claimed that mail's invoice.
function R.books(self, native, mail)
    local buyer = mail.letterKind == "won"
    if native.buyer ~= nil and native.buyer ~= buyer then return false end
    if native.subject then
        return R.sameSubject(native.subject, mail.subject)
            and (buyer or native.money == nil or native.money == mail.money)
    end
    local name, count, itemId = R.itemOf(self, mail)
    if not buyer or native.qty ~= count then return false end
    if itemId and native.itemId then return native.itemId == itemId end
    return name ~= nil and native.itemName == name
end

-- Whether `native` books `mail` on what the mail itself carries: a won mail's, or a sale's
-- whose money the native names. A native that names no money (a sale the seen-set alone
-- still names, or one whose money the client did not report) books any sale of its subject.
function R.exact(native, mail)
    return mail.letterKind == "won" or native.money ~= nil
end

-- The keys a mail is filed under: its subject's, and a won mail's item id's and name's.
function R.keysOf(self, mail)
    local keys = { "s" .. R.subjectKey(mail.subject) }
    if mail.letterKind == "won" then
        local name, _, itemId = R.itemOf(self, mail)
        if itemId then keys[#keys + 1] = "i" .. itemId end
        if name then keys[#keys + 1] = "n" .. name end
    end
    return keys
end

-- Of the unused natives `eligible` admits that book `mail`, the latest; for a sale's mail the
-- latest that names the money it carried where one does, since a row that names none books any
-- sale of its subject and may be the only row a later one has.
function R.pick(self, index, natives, used, mail, eligible)
    local best, bestNamed = nil, false
    for _, key in ipairs(R.keysOf(self, mail)) do
        for _, i in ipairs(index[key] or {}) do
            local native = natives[i]
            if not used[i] and eligible(native) and R.books(self, native, mail) then
                local named = mail.letterKind ~= "won" and native.money ~= nil
                if best == nil or (named and not bestNamed)
                    or (named == bestNamed and native.at > natives[best].at) then
                    best, bestNamed = i, named
                end
            end
        end
    end
    return best
end

-- The mails, oldest first, that no native row accounts for; each mail a native accounts for
-- gets `pairedAt`, that native's moment. A mail an earlier run marked (R.mark) is accounted
-- already and takes back first a native at its marked moment where one still stands. Each
-- other mail takes one native booked at or before its take, the latest first, so an identical
-- sale taken later is not paired with an earlier one's row. A mail older than `from` takes
-- only a row of its own visit, booked within BOOKING_REACH before its take on the money the
-- mail carried: its own row may be gone, and one booked earlier, or one that names no money,
-- may be a later mail's.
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
            if i then used[i] = true end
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
                used[i] = true
                mail.pairedAt = natives[i].at
            else
                out[#out + 1] = mail
            end
        end
    end
    return out
end

-- Mark the history's row of `mail` (MailHistoryRows' `index`): `b`, the moment of the
-- native that accounted for it, which the ledger reads before it lets a row go
-- (BBB:MailHistoryMarked); `r`, rebuilt, so it is never rebuilt again even once its rebuilt
-- row has left every store.
function R.mark(store, mail, field, value)
    local row = store.rows[mail.index]
    if type(row) == "table" and row.at == mail.at and row[field] == nil then row[field] = value end
end

-- Whether `mail` came from a sender the ledger's own invoice rows name (`senders`,
-- LedgerInvoiceEvidence's), where they name any: a letter from anyone else filed as an
-- auction's by an earlier build is no sale of this character's.
function R.fromHouse(senders, mail)
    if type(senders) ~= "table" or next(senders) == nil or senders[mail.party] then return true end
    if #mail.party < PARTY_BYTES - 4 then return false end
    for sender in pairs(senders) do
        if sender:sub(1, #mail.party) == mail.party then return true end
    end
    return false
end

-- What makes mails taken in one second identical: the second, the kind, the subject and the
-- money.
function R.familyOf(mail)
    return table.concat({ ("%.0f"):format(mail.at), mail.letterKind, mail.subject,
        ("%.0f"):format(mail.money) }, SEP)
end

-- The recovered row one mail makes: what the history holds and nothing it does not.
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

-- Whether `name` names the live character (BBB.KeptSameName where the ledger loaded).
function R.sameName(name, live)
    if callable(BBB.KeptSameName) then
        local ok, same = pcall(BBB.KeptSameName, name, live)
        return ok and same == true
    end
    return name == live
end

-- Whether the history is this character's to rebuild from: stamped with its name
-- (BBB.KeptStanding), or, an ownerless one an earlier version wrote, where no ledger store of
-- the file names another character and the upload store's owner stamp names no realm but the
-- one this session knows (a file copied from another character carries those), which it then
-- takes.
function R.owned(self, store, evidence)
    local live = liveName()
    if live == nil then return false end
    local standing
    if callable(BBB.KeptStanding) then
        standing = BBB.KeptStanding(store.owner, live)
    else
        standing = store.owner == nil and "none" or (store.owner == live and "mine" or "foreign")
    end
    if standing == "mine" then return true end
    if standing ~= "none" then return false end
    for name in pairs(type(evidence.characters) == "table" and evidence.characters or {}) do
        if not R.sameName(name, live) then return false end
    end
    local realm = R.answer(self, "GetKnownRealmName")
    for named in pairs(type(evidence.realms) == "table" and evidence.realms or {}) do
        if named ~= realm then return false end
    end
    store.owner = live
    return true
end

--- Rebuild every opened auction mail of the window no ledger row accounts for, where the
--- history is this character's (R.owned). The window is the last 30 days, and starts no
--- earlier than a minute after the oldest row the ledger still keeps every row since
--- (LedgerInvoiceEvidence's horizon) and after any moment up to which a row since removed may
--- have booked any mail (its lostThrough); the mails are paired over the whole history first,
--- with the rows removed since their mails were marked standing as tombstones, so an older
--- mail keeps its own row. A sale letter that carried no money is no sale and is never
--- rebuilt. Answers how many rows it wrote.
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
    -- A mail's occurrence is its rank among the identical mails taken in its second over the
    -- whole history, whatever an earlier run wrote or was refused, so two never share a key.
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

--- How many opened auction mails the recovery marked as accounted for by a ledger row booked at
--- `native.at` that `native` (LedgerInvoiceEvidence's shape) could have booked: Ledger.lua
--- asks as a row leaves, and keeps a tombstone where the row's own mail is not among them.
function BBB:MailHistoryMarked(native)
    if type(native) ~= "table" or type(native.at) ~= "number" then return 0 end
    local store = historyStore(false)
    if store == nil then return 0 end
    local count = 0
    for index, raw in ipairs(store.rows) do
        if type(raw) == "table" and raw.b == native.at then
            local row = readRow(raw, index)
            if row and (row.letterKind == "sale" or row.letterKind == "won")
                and R.books(self, native, row) then
                count = count + 1
            end
        end
    end
    return count
end

--- The whole run: book the held invoices, a held purchase once what an earlier build keyed
--- by the realm placeholder is re-keyed (so a guided purchase's claim answers its invoice),
--- move the waiting recovered rows, then rebuild from the mail history once nothing is held
--- (a held invoice's mail has no row yet).
function BBB:RecoverKeptObservations()
    if BBB.FIRST_OPEN ~= true or BBB.LEDGER_ENABLED == false then return end
    if select(3, R.answer(self, "HeldInvoiceCount")) then
        R.answer(self, "RepairIdentityStores")
    end
    R.answer(self, "BookHeldInvoices")
    R.answer(self, "MoveRecoveredInvoices")
    if (R.answer(self, "HeldInvoiceCount") or 0) > 0 then return end
    R.answer(self, "RecoverMailHistory")
end

-- The realm edge: chained, so a file that defined the hook first still hears it, and one
-- that defines it after this file can chain to it.
do
    local previous = BBB.OnRealmSettled
    BBB.OnRealmSettled = function(addon)
        if type(previous) == "function" then pcall(previous, addon) end
        pcall(BBB.RecoverKeptObservations, BBB)
    end
end

-- The login run, once a session, on the event that ends the first loading screen: a login
-- arms no timer of its own.
function R.atLogin()
    if R.ran or BBB.FIRST_OPEN ~= true then return end
    R.ran = true
    pcall(BBB.RecoverKeptObservations, BBB)
end

local HANDLERS = {
    MAIL_SHOW = function()
        resetVisit()
        installHooks()
        visit.purse = purseNow()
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
    MAIL_SEND_SUCCESS = function() onSendSuccess(BBB) end,
    MAIL_SUCCESS = function() visit.results = visit.results + 1 end,
    MAIL_FAILED = function(itemID)
        visit.results = visit.results + 1
        onMailFailed(itemID)
    end,
    SECURE_TRANSFER_CANCEL = dropUnsent,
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
--- player's own hand), `items` (`{ itemId, count }`, nil where the client named none) and
--- `itemCount`. `filter.kind` keeps one kind.
function BBB:MailHistoryRows(filter)
    local out = {}
    local store = historyStore(false)
    if store == nil then return out end
    local want = type(filter) == "table" and filter.kind or nil
    for index = #store.rows, 1, -1 do
        local row = readRow(store.rows[index], index)
        if row ~= nil and (want == nil or row.kind == want) then out[#out + 1] = row end
    end
    return out
end

--- The item an auction mail's subject names, read through the client's own subject formats
--- (SUBJECT_KINDS) for `kind` ("sale" or "won"): its name and the count the subject
--- carries ("Name (12)"), 1 where it carries none; nil where no format reads the subject.
function BBB:MailHistoryAuctionItem(subject, kind)
    if type(subject) ~= "string" then return nil end
    for _, pair in ipairs(SUBJECT_KINDS) do
        local pattern = pair[2] == kind and subjectPattern(pair[1]) or nil
        local item = pattern and subject:match(pattern)
        if item then
            local name, count = item:match("^(.-) %((%d+)%)$")
            count = whole(count, 1, MAX_COUNT)
            if name and name ~= "" and count then return name, count end
            return item, 1
        end
    end
    return nil
end

--- How many rows are kept (`held`, `opened`, `sent`), how many this session could not
--- keep (`refused`), and the cap.
function BBB:MailHistorySummary()
    local summary = { held = 0, opened = 0, sent = 0, refused = sessionRefused, cap = rowCap() }
    local store = historyStore(false)
    if store == nil then return summary end
    for index = 1, #store.rows do
        local row = readRow(store.rows[index], index)
        if row ~= nil then
            summary.held = summary.held + 1
            summary[row.kind] = summary[row.kind] + 1
        end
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
    colItems = function() return label("MAIL_HISTORY_COL_ITEMS", "Items") end,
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

--- One of this file's words: a chip, a heading or an empty state's title.
function BBB:MailHistoryText(id)
    local entry = TEXT[id]
    return entry and entry() or nil
end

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

-- An item's name from the client's cache, or nil while it is not cached.
local function itemName(itemId, onArrive)
    if callable(UI.ItemName) then
        local ok, name = pcall(UI.ItemName, itemId, onArrive)
        return ok and readable(name) or nil
    end
    local ns = rawget(_G, "C_Item")
    local getter = (type(ns) == "table" and callable(ns.GetItemInfo)) and ns.GetItemInfo
        or rawget(_G, "GetItemInfo")
    if not callable(getter) then return nil end
    local ok, name = pcall(getter, itemId)
    return ok and readable(name) or nil
end

local function itemWords(itemId, count, name)
    name = name or BBB.FormatLabel("MAIL_HISTORY_ITEM_FALLBACK", "Item %d", itemId)
    if count > 1 then
        return BBB.FormatLabel("MAIL_HISTORY_ITEM_QTY", "%s ×%d", name, count)
    end
    return name
end

-- The Items cell: the first item and how many more, or a count where the ids are unknown.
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

-- The widest kind word as the column's face draws it: "Auction won" outruns the longer
-- "Auction sale".
local function widestKind(measure)
    local widest, most = "", -1
    for _, word in pairs(KIND_WORD) do
        local said = word()
        local width = type(said) == "string" and (callable(measure) and measure(said) or #said) or -1
        if width > most then widest, most = said, width end
    end
    return widest
end

-- A sent letter's note: the figure in its Gold cell is a charge asked, not gold sent.
local function codWord() return label("LOGISTICS_COLLECT_ROW_COD", "On delivery") end

-- An auction house subject of a common length, in the client's own words where it
-- publishes them: the room the subject keeps before the note beside it drops.
local function subjectSample()
    local form = readable(rawget(_G, "AUCTION_SOLD_MAIL_SUBJECT"))
    if form == nil or not form:find("%s", 1, true) then form = "Auction successful: %s" end
    return (form:gsub("%%s", "Netherweave Cloth", 1))
end

-- Words first and figures last; the note drops first as the window narrows, then the
-- items. The subject and the items share the width the others leave.
local OPENED_COLUMNS = {
    { key = "when", titleId = "WHEN", width = 76, sample = widestWhen, cell = "text",
        sortable = true },
    { key = "party", titleId = "FROM", width = 100, cell = "text", sortable = true,
        priority = 3 },
    { key = "subject", titleId = "WHAT", cell = "text", flex = 2, sample = subjectSample,
        sortable = true },
    { key = "items", titleKey = "MAIL_HISTORY_COL_ITEMS", titleFallback = "Items",
        cell = "text", flex = 1, min = 110, maxWidth = 220, priority = 4, dropOrder = 2 },
    { key = "gold", titleKey = "LOGISTICS_COLLECT_COL_GOLD", titleFallback = "Gold",
        cell = "money", sortable = true },
    { key = "note", titleId = "KIND", width = 72, sample = widestKind, maxWidth = 140,
        cell = "text", priority = 5, dropOrder = 1 },
}

-- A sent letter's subject is the player's own and short, so its note keeps the room an
-- auction subject would take: the Gold figure of a cash-on-delivery send is a charge.
local SENT_COLUMNS = {
    OPENED_COLUMNS[1],
    { key = "party", titleId = "TO", width = 100, cell = "text", sortable = true,
        priority = 3 },
    { key = "subject", titleId = "WHAT", cell = "text", flex = 2, min = 96, sortable = true },
    OPENED_COLUMNS[4],
    OPENED_COLUMNS[5],
    { key = "note", titleKey = "MAIL_HISTORY_COL_NOTE", titleFallback = "Note", width = 72,
        sample = codWord, maxWidth = 140, cell = "text", priority = 5, dropOrder = 1 },
}

local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

-- The figure a row's Gold cell shows: what an opened letter handed over (a charge it
-- paid as one), or what a sent letter carried (its charge where it carried none).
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

-- ── Retail and WoW Forever: Gold to its figures, a subject's last part kept ──
-- Gold takes its largest figure's room, which goes to What and Items, and a subject too
-- wide for What keeps its last " - " part ("- Page 21") whole, cut before it.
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

-- A paid charge draws with its minus: the largest figure with one, spaced, coins at their
-- named size; nil where no charge is listed.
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

-- The widest subject listed, as What's words: the room What and Items share goes to them
-- before any gutter.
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

-- `cell` holds `subject`; where it is wider than the cell and has a last " - " part, the
-- longest start of the words before that part with the ellipsis, then the part, is drawn.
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
            -- No start (inside the first letter, or spaces) is too short, never too wide.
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

-- Laid on the columns once a pane is built, on Retail and WoW Forever only.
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
    function provider:idIsStable() return true end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        local record = id and self.rows[id] or nil
        if cells == nil or record == nil then return end
        local cache = self.cache
        -- Request each missing name once, and only for rows brought into view.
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
        -- A letter with no items says so with the mark the Gold cell draws for no gold.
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
    function provider:RowAtOrdinal(ordinal) return self.rows[tonumber(ordinal) or 0] end
    -- The hover: who, the money, and every item with its count.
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

--- The Mail section's list chips, one segmented control at the heading of the list on screen: To
--- send where MailLocal.lua loaded (Retail and WoW Forever), then Opened and Sent.
--- `opts.onSelect(id)` hears the player's pick, `opts.point` places it. `chips:Offer()` draws To
--- send only while there is anyone to send to.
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

-- The line under the list: what the last visit brought in, under the opened letters alone, and the
-- cap once the character holds that many (the Classic manifests, which sum no visit, say it from
-- the first letter on); then what a full session could not keep. Empty for nothing to say.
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

-- The pane's head row.
local HEAD_HEIGHT = 22
local LIST_GAP = "md"

-- A space token's units, as the stack spaces its children.
local function spaceOf(token, fallback)
    local theme = UI.Theme
    if type(theme) == "table" and callable(theme.space) then
        local ok, value = pcall(theme.space, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

--- Build the Opened and Sent lists into `parent` (the Mail section, Logistics.lua): no
--- ground of its own, its list's well the one surface.
--- `SetKind("opened"|"sent")` picks the list and `Refresh()` repaints it from the store; it
--- repaints itself as rows land while it shows. `opts.onSelect(id)` hears a chip.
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
        -- The title alone: the heading and the columns already say what the list holds.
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
    -- The list's well stands a group's gap off the heading above it and off the note
    -- under it.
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
        -- The note needs no walk of the store: the list's own read is the repaint's one.
        local words = noteText(owner, pane.kind)
        pane.noteless = words == ""
        if pane.note then pane.note:SetResolver(function() return words end) end
        call(pane.note, (pane.folded or pane.noteless) and "Hide" or "Show")
        call(pane.stack, "Reflow")
        pane.dirty = nil
        return true
    end

    -- Whether the list shows its empty state rather than rows.
    function pane:IsEmpty()
        local provider = pane.providers[pane.kind]
        return provider ~= nil and provider:count() == 0
    end

    -- Where the Mail section is short of room under a mail's card (Logistics.lua
    -- `mailSplit`): "note" puts the note under the list away, "list" leaves the heading
    -- alone, the list and the chips stepping aside too; nil shows the whole pane.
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

    -- What the pane needs besides its list, for the Mail section's split, at a fold level
    -- (`level` "whole" for the whole pane, nil for the level it stands at).
    function pane.FixedHeight(frame, level)
        if level == nil then level = frame.folded end
        if level == "list" then return HEAD_HEIGHT end
        local gap = spaceOf(LIST_GAP, 8)
        if level == "note" then return HEAD_HEIGHT + gap end
        local note = not frame.noteless and frame.note and callable(frame.note.ContentHeight)
            and frame.note:ContentHeight() or 0
        return HEAD_HEIGHT + gap + (note > 0 and note + gap or 0)
    end

    -- Repainted while it is on the screen, else when it next comes on: a shown pane in a
    -- closed window still reads shown.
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
