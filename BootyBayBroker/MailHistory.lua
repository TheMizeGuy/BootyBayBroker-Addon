-- MailHistory.lua — the mail this character opened and the mail it sent, for the Mail
-- tab's Opened and Sent lists: the capture, the store, the reads and the pane.
--
-- A row exists only where the client answered. An opened letter is a take (whoever
-- pressed it: the collect lane's press, a click on the mailbox, another addon's call)
-- that a later inbox walk saw change the letter, or that the collect lane settled; a
-- letter that leaves with no take behind it (returned, deleted, expired) is not one. A
-- sent letter is a `SendMail` the server confirmed. Both directions go through one
-- writer each (`RecordMailOpened`, `RecordMailSent`), which a take or send reported by
-- two observers writes once.
--
-- `mailHistory` (BootyBayBrokerCharDB) is the player's own record: never uploaded and
-- never read by the desktop app, never a money figure (the ledger books mail money), and
-- never dropped by the logout net. At its cap the oldest row goes, but never one this
-- session wrote: past that a new row is refused and counted.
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

-- The store, or nil. One whose rows are unreadable is refused rather than replaced: it
-- is the player's record.
local function historyStore(create)
    local db = charDb(create)
    if db == nil then return nil end
    local store = db.mailHistory
    if store == nil then
        if not create then return nil end
        store = { v = 1, refused = 0, rows = {} }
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
        items = items, itemCount = count,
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

-- The last inbox walk's letters, and the takes no walk or settle has answered yet.
local visit = { snapshot = nil, stages = {} }

local function resetVisit()
    visit = { snapshot = nil, stages = {} }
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

local function kindOfHeader(letter)
    for _, pair in ipairs(SUBJECT_KINDS) do
        local pattern = subjectPattern(pair[1])
        if pattern and letter.subject:match(pattern) then return pair[2] end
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

-- Whether `now` can be `was` after a take: nothing on it grew, and a charge it still
-- shows is the one it had.
local function shrunkFrom(now, was)
    if now.money > was.money or now.count > was.count then return false end
    if now.cod > 0 and now.cod ~= was.cod then return false end
    if now.items ~= nil and was.items ~= nil then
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
-- shrunk from, a take having lightened it since the walk (the collect lane takes a
-- letter's gold and each attachment one call at a time, and every part joins the same
-- row). The letter at the same index wins either match.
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

-- A take answered: its letter's row takes what it handed over, a second take on the
-- same letter joining that row and a second observer's reading replacing the first's.
local function confirm(self, stage, content)
    stage.confirmed = true
    local state = stage.state or (stage.letter and stage.letter.state) or nil
    if state == nil then
        if emptyContent(content) then return false end
        local row = append({ k = "o", at = serverNow(self) or 1, who = stage.sender,
            sub = stage.subject, t = stage.kind, c = 0, cod = 0 })
        if row == nil then return false end
        state = { row = row, parts = {} }
        if stage.letter then stage.letter.state = state end
    end
    stage.state = state
    state.parts[stage] = content
    paint(state)
    announce()
    return true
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
    local content
    if call == "TakeInboxMoney" then
        content = { money = letter.money, cod = 0, count = 0, items = {} }
    elseif call == "TakeInboxItem" then
        content = { money = 0, cod = letter.cod, count = known and 0 or 1,
            items = known and items or nil }
    else
        content = { money = letter.money, cod = letter.cod,
            count = known and 0 or letter.count, items = known and items or nil }
    end
    newStage(letter, kindOf(index, letter), content, snapshotLetter(letter, index))
end

--- Mail.lua's walk of the open mailbox, one record per letter it read (`index`,
--- `sender`, `subject`, `money`, `cod`, `count`, `returned`, `canReply`, `isGM`, and
--- `items` `{ [itemId] = count }` where the client named them all). A letter that shrank
--- or left since the last walk, with a take behind it, is an opened letter.
function BBB:MailHistoryObserveInbox(letters)
    if type(letters) ~= "table" then return end
    local now = {}
    for _, raw in ipairs(letters) do
        local letter = normalize(raw)
        if letter then now[#now + 1] = letter end
    end
    local was = visit.snapshot
    visit.snapshot = now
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
            local content = leftBetween(p, c)
            if not emptyContent(content) then
                local stage = stageFor(p.identity, "walkSeen")
                if stage == nil and not hookedNow then
                    stage = newStage(p, kindOfHeader(p), content, p)
                end
                if stage ~= nil then
                    stage.walkSeen = true
                    stage.letter = stage.letter or p
                    confirm(self, stage, content)
                    p.state = p.state or stage.state
                end
            end
            if c ~= nil then c.state = c.state or p.state end
        end
    end
end

--- Record an opened letter: the collect lane's settle (`sender`, `subject`,
--- `moneyCopper`, `codCopper`, `attachments` as the letter stood before the take, and
--- `outcome`), or a caller's own. A take an inbox walk already recorded is the same row.
--- `items` (`{ itemId, qty }`) and `letterKind` describe a letter no take hook read.
--- Answers whether the letter is on record.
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
        return confirm(self, stage, stage.content)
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
    return confirm(self, stage, content)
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

local function writeSent(self, out)
    local row = append({ k = "s", at = serverNow(self) or 1, who = out.recipient,
        sub = out.subject, c = out.money, cod = out.cod, i = packItems(out.items) })
    out.written = row or false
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

--- Record a sent letter the mail lane confirmed (`recipient`, `subject`, `items` as
--- `{ itemId, qty }`, `moneyCopper`, `codCopper`). The send's own hook and this report
--- describe one mail: it is one row, with the lane's items where the frame read none.
--- Answers whether the letter is on record.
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
        TakeInboxMoney = function(index) pcall(onTake, "TakeInboxMoney", index) end,
        TakeInboxItem = function(index, slot) pcall(onTake, "TakeInboxItem", index, slot) end,
        AutoLootMailItem = function(index) pcall(onTake, "AutoLootMailItem", index) end,
        SendMail = function(recipient, subject) pcall(onSendMail, recipient, subject) end,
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

local HANDLERS = {
    MAIL_SHOW = function()
        resetVisit()
        installHooks()
    end,
    PLAYER_ENTERING_WORLD = function()
        resetVisit()
        dropUnsent()
    end,
    MAIL_SEND_SUCCESS = function() onSendSuccess(BBB) end,
    MAIL_FAILED = dropUnsent,
    SECURE_TRANSFER_CANCEL = dropUnsent,
}

do
    pcall(installHooks)
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.SetScript)
            and callable(frame.RegisterEvent) then
            frame:SetScript("OnEvent", function(_, event)
                local handler = HANDLERS[event]
                if handler then pcall(handler) end
            end)
            for _, event in ipairs({ "MAIL_SHOW", "PLAYER_ENTERING_WORLD", "MAIL_SEND_SUCCESS",
                "MAIL_FAILED", "SECURE_TRANSFER_CANCEL" }) do
                pcall(frame.RegisterEvent, frame, event)
            end
        end
    end
end

-- ── The reads ───────────────────────────────────────────────────────────────

--- The kept rows, newest first, as fresh tables: `index`, `kind` ("opened" or "sent"),
--- `at`, `party` (who sent it, or whom it went to), `subject`, `money`, `cod` (paid on an
--- opened letter, asked on a sent one), `letterKind` (an opened letter's: sale, won,
--- returned, player, system), `items` (`{ itemId, count }`, nil where the client named
--- none) and `itemCount`. `filter.kind` keeps one kind.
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
    chipMailbox = function() return label("MAIL_HISTORY_CHIP_MAILBOX", "Mailbox") end,
    chipOpened = function() return label("MAIL_HISTORY_CHIP_OPENED", "Opened") end,
    chipSent = function() return label("MAIL_HISTORY_CHIP_SENT", "Sent") end,
    headingOpened = function() return label("MAIL_HISTORY_HEADING_OPENED", "Opened mail") end,
    headingSent = function() return label("MAIL_HISTORY_HEADING_SENT", "Sent mail") end,
    emptyOpenedTitle = function()
        return label("MAIL_HISTORY_EMPTY_OPENED_TITLE", "No opened mail yet")
    end,
    emptyOpened = function()
        return label("MAIL_HISTORY_EMPTY_OPENED",
            "Mail you collect at a mailbox shows here: who sent it, what it held and when.")
    end,
    emptySentTitle = function() return label("MAIL_HISTORY_EMPTY_SENT_TITLE", "No sent mail yet") end,
    emptySent = function()
        return label("MAIL_HISTORY_EMPTY_SENT",
            "Mail you send from a mailbox shows here: who it went to, what it carried and when.")
    end,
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
local function itemName(itemId)
    local ns = rawget(_G, "C_Item")
    local getter = (type(ns) == "table" and callable(ns.GetItemInfo)) and ns.GetItemInfo
        or rawget(_G, "GetItemInfo")
    if not callable(getter) then return nil end
    local ok, name = pcall(getter, itemId)
    return ok and readable(name) or nil
end

local function itemWords(itemId, count)
    local name = itemName(itemId) or BBB.FormatLabel("MAIL_HISTORY_ITEM_FALLBACK", "Item %d", itemId)
    if count > 1 then
        return BBB.FormatLabel("MAIL_HISTORY_ITEM_QTY", "%s ×%d", name, count)
    end
    return name
end

-- The Items cell: the first item and how many more, or a count where the ids are unknown.
local function itemsText(row)
    local items = row.items
    if items == nil then
        if row.itemCount <= 0 then return nil end
        if row.itemCount == 1 then return label("MAIL_HISTORY_ITEMS_ONE", "1 item") end
        return BBB.FormatLabel("MAIL_HISTORY_ITEMS", "%d items", row.itemCount)
    end
    if #items == 0 then return nil end
    local first = itemWords(items[1].itemId, items[1].count)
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

local function widestKind()
    local widest = ""
    for _, word in pairs(KIND_WORD) do
        local said = word()
        if type(said) == "string" and #said > #widest then widest = said end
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

local function makeProvider(owner, columns)
    local provider = { columns = columns, cache = UI.RowCache(columns), rows = {}, index = {} }
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        local record = id and self.rows[id] or nil
        if cells == nil or record == nil then return end
        local cache = self.cache
        for _, key in ipairs({ "when", "party", "subject", "items", "note" }) do
            if cells[key] then cells[key]:SetUntrusted(cache:Get(id, key)) end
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
            memo(self.cache, i, "items", itemsText(row))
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
            write:Text(itemWords(item.itemId, item.count))
        end
        if row.items == nil and row.itemCount > 0 then write:Text(itemsText(row)) end
    end
    return provider
end

local CHIP_IDS = { "mailbox", "opened", "sent" }

--- The Mailbox · Opened · Sent chips, one segmented control: the inbox pane's heading
--- carries one and the history pane's another. `opts.onSelect(id)` hears the player's
--- pick, `opts.point` places it.
function BBB.MailHistoryChips(parent, opts)
    opts = type(opts) == "table" and opts or {}
    if not callable(UI.ChipGroup) then return nil end
    local words = { mailbox = TEXT.chipMailbox, opened = TEXT.chipOpened, sent = TEXT.chipSent }
    local chips = {}
    for _, id in ipairs(CHIP_IDS) do chips[#chips + 1] = { id = id, text = words[id] } end
    local group = UI.ChipGroup(parent, {
        chips = chips, selected = opts.selected or "mailbox", height = opts.height,
        point = opts.point,
        onSelect = function(id)
            if callable(opts.onSelect) then pcall(opts.onSelect, id) end
        end,
    })
    if group ~= nil then
        group:Select(opts.selected or "mailbox", true)
        call(group, "Layout")
    end
    return group
end

-- The pane's inset and its head row: the inbox pane's own, so the two lists change
-- places without the chips moving.
local PANE_PAD = 6
local HEAD_HEIGHT = 22

--- Build the Opened and Sent lists into `parent` (the Mail section, Logistics.lua), a card
--- in the inbox pane's shape. `SetKind("opened"|"sent")` picks the list and `Refresh()`
--- repaints it from the store; it repaints itself as rows land while it shows.
--- `opts.onSelect(id)` hears a chip.
function BBB.MailHistoryBuildPane(owner, parent, opts)
    opts = type(opts) == "table" and opts or {}
    if type(parent) ~= "table" or not widgetsReady() or not callable(UI.Panel) then
        return nil
    end
    local pane = UI.Panel(parent, {})
    if pane == nil then return nil end
    pane.stack = UI.Stack(pane, {
        gap = "xs", padding = PANE_PAD,
        point = { { "TOPLEFT", pane, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 } },
    })
    if pane.stack == nil then return nil end
    local host = pane.stack
    pane.kind = "opened"

    pane.heading = UI.Label(host, { font = "head", color = "text.hi" })
    pane.stack:Add(pane.heading, { height = HEAD_HEIGHT })
    pane.chips = BBB.MailHistoryChips(host, {
        selected = "opened", height = HEAD_HEIGHT,
        point = { "RIGHT", pane.heading, "RIGHT", 0, 0 },
        onSelect = opts.onSelect,
    })

    pane.list = UI.List(host, {
        height = 22 + 20,
        emptyState = {
            titleResolver = function()
                return pane.kind == "sent" and TEXT.emptySentTitle() or TEXT.emptyOpenedTitle()
            end,
            becauseResolver = function()
                return pane.kind == "sent" and TEXT.emptySent() or TEXT.emptyOpened()
            end,
        },
        sort = { key = "when", dir = "desc", markOnly = true },
    })
    pane.providers = {
        opened = makeProvider(owner, OPENED_COLUMNS),
        sent = makeProvider(owner, SENT_COLUMNS),
    }
    if pane.list then pane.stack:Add(pane.list, { fill = true, min = 22 + 20 }) end

    -- The cap, said once, and what a full session could not keep.
    pane.note = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.low" })
    pane.stack:Add(pane.note, { measure = true })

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
        local provider = pane.providers[pane.kind]
        provider:Fill(owner:MailHistoryRows({ kind = pane.kind }))
        if pane.list then pane.list:SetProvider(provider) end
        -- The note needs no walk of the store: the list's own read is the repaint's one.
        local words = keepsText(rowCap())
        if sessionRefused > 0 then words = words .. " " .. refusedText(sessionRefused) end
        if pane.note then pane.note:SetResolver(function() return words end) end
        call(pane.stack, "Reflow")
        pane.dirty = nil
        return true
    end

    -- What the pane needs besides its list, for the Mail section's split.
    function pane.FixedHeight(frame)
        local note = frame.note and callable(frame.note.ContentHeight)
            and frame.note:ContentHeight() or 0
        local parts = note > 0 and 2 or 1
        return 2 * PANE_PAD + HEAD_HEIGHT + note + parts * 2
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
