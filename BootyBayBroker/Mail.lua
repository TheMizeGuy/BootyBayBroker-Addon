-- Reads the open mailbox: its gold, its items, and the auction invoices it books into the ledger
-- (`docs/addon/ledger-and-dashboard.md`). Consent is checked at the write: gold needs the gold
-- tier, items the full characters grant. Invoices are recorded on this computer without consent,
-- and the desktop app uploads them only with the ledger grant. An invoice's other player, its delay
-- cells and the letter's text are never stored.

local _, BBB = ...

-- Taking a full inbox fires `MAIL_INBOX_UPDATE` once a mail.
BBB.MAIL_RESCAN_THROTTLE = BBB.MAIL_RESCAN_THROTTLE or 0.5 -- seconds

-- The most a client's inbox holds: 50 on the older clients, 100 on the modern ones.
BBB.MAIL_MAX_MAILS = BBB.MAIL_MAX_MAILS or 100

-- Distinct items kept for a character. Past it the reading says `truncated`; the cap bounds the
-- saved file.
BBB.MAIL_ITEMS_MAX = BBB.MAIL_ITEMS_MAX or 500

-- No reader accepts a sum past 2^53, and storing one would overwrite the last good reading.
local MAX_COPPER = 2 ^ 53

-- ── The invoice pass's own constants ────────────────────────────────────────
-- Local on purpose: `AppData.lua` loads later and could change a constant on `BBB`, and these
-- decide an invoice's identity.

-- How many values `GetInboxInvoiceInfo` answers. Any other count is refused, because a shifted
-- value could book a deposit as a quantity. `Probe.lua` holds the same number.
local INVOICE_ARITY = 12

-- The identity's format, which the desktop app and `support/ledger_vectors.lua` repeat byte for
-- byte. Never "|" as the separator: links and subjects contain it.
local INVOICE_SEPARATOR = "\30"
local INVOICE_ABSENT_COMPONENT = "nil"
local INVOICE_BUCKET_SECONDS = 300
-- How far apart two readings of one letter may name its expiry.
local INVOICE_EXPIRY_SLACK_SECONDS = 5
-- A stale reading may fit an otherwise unmatched receipt after the precise matches are settled.
local INVOICE_RECHECK_SECONDS = 30
-- Each reading of a purchase's letter may be a minute off: nobody has measured the Classic editions.
local PURCHASE_RECHECK_SECONDS = 120
-- What an auction house's letter has to live as it is sent, and after how long a complete list has it: the
-- client asks for new mail once a minute, and two readings of an expiry differ.
local INVOICE_LIFE_SECONDS, INVOICE_LISTED_SECONDS = 30 * 86400, 60 + 2 * INVOICE_EXPIRY_SLACK_SECONDS
-- A take answers for the letter that reads its expiry, or else for one up to a step off: the days left are coarse.
local TAKE_REACH = { INVOICE_EXPIRY_SLACK_SECONDS, INVOICE_BUCKET_SECONDS }
local LATE_TAKE_SECONDS = 5

local MAX_INVOICE_TEXT_BYTES = 1024

-- A longer item name is dropped and the sale still booked; the website finds the item itself.
local MAX_INVOICE_ITEM_NAME_BYTES = 256

local INVOICE_ABSENT = "absent"           -- no such global
local INVOICE_NOT_CALLABLE = "not_callable"
local INVOICE_RAISED = "raised"           -- the call threw
local INVOICE_ARITY_FAULT = "arity"       -- it answered, with a tail that is not twelve
local INVOICE_NONE = "no_invoice"         -- it answered nil: an ordinary mail, not a fault

-- Counted, never booked: the real invoice follows it and would book the sale twice.
local INVOICE_TEMP = "seller_temp_invoice"

-- The highest counter `Ledger.lua` accepts for identical mails.
local MAX_INVOICE_OCCURRENCE = 64

-- Kept in memory; the ledger store keeps its own bounded copy across a reload.
local MAX_INVOICE_RETIRED = 256

-- ── Invoices held for want of a realm ───────────────────────────────────────
-- On Retail and WoW Forever the client may not name the upload realm, which an identity needs.
-- Taking the mail destroys its invoice, so it is kept in the character file and booked at its own
-- time once the realm is known (`bookHeld`).
local HELD = {
    KEY = "heldInvoices",
    SHAPE = 1,
    -- Starts a held identity; no realm key starts with this control byte.
    PREFIX = "\031held" .. INVOICE_SEPARATOR,
}
local MAX_HELD_INVOICES = 200
-- A longer sender or subject would not fit a stored identity.
local MAX_HELD_TEXT_BYTES = 256
-- Refusals of the ledger that no later try can change: the row is dropped.
HELD.FINAL = { unsupported_kind = true, invalid_basis = true, invalid_details = true }

function HELD.live()
    if type(BBB.GetPlayerName) ~= "function" then return nil end
    local ok, name = pcall(BBB.GetPlayerName, BBB)
    if not (ok and type(name) == "string" and name ~= "" and #name <= MAX_HELD_TEXT_BYTES) then
        return nil
    end
    return name
end

-- This character's held invoices, or nil. A character file copied to another name brings its
-- journal with it, which is never booked there but replaced. While the name cannot be read the
-- journal is neither opened nor replaced.
function HELD.store(create)
    local makeDb = BBB.CharacterDb
    if type(makeDb) ~= "function" then return nil end
    local live = HELD.live()
    if not live then return nil end
    local db = makeDb(create)
    if type(db) ~= "table" then return nil end
    local store = db[HELD.KEY]
    if type(store) == "table" and BBB.KeptStanding(store.owner, live) == "foreign" then
        if not create then return nil end
        store = nil
    end
    if store == nil and create then
        store = { v = HELD.SHAPE, owner = live, seq = 0, rows = {} }
        db[HELD.KEY] = store
    end
    if type(store) ~= "table" or store.v ~= HELD.SHAPE or type(store.rows) ~= "table" then
        return nil
    end
    if store.owner == nil then store.owner = live end
    return store
end

-- Notes whether this held mail has left the inbox: true, "lost" where a list only left it out, or nil.
function HELD.markGone(preImage, gone)
    local store = HELD.store(false)
    for _, row in ipairs(store and store.rows or {}) do
        if type(row) == "table" and row.h == preImage then row.g = gone end
    end
end

-- Assigned below the invoice pass, which it books through.
local bookHeld

local function nowSeconds()
    for _, name in ipairs({ "GetTime", "time" }) do
        local probe = _G[name]
        if type(probe) == "function" then
            local ok, now = pcall(probe)
            if ok then
                local n = tonumber(now)
                if n and n == n then return n end
            end
        end
    end
    return 0
end

-- All state of one character, in one table so that `claimStateFor` resets it whole.
-- - `inboxVouched`: `MAIL_INBOX_UPDATE` has come since this visit's `MAIL_SHOW`
-- - `rescanArmed`: a sweep is owed; `invoiceRead`: the invoices the last one read with a clock
-- - `invoicePresent`: identities the last sweep held; `invoiceVisible`: those a mail held
-- - `invoiceRetired`: identities whose mail is gone; "The player's own take" below says the others
-- - `emptied`: how many mails the character had where the open list was empty as a sweep was last put off
-- - `empty`: an empty reading of a visit that has listed no mail (`InboxStandsEmpty`)
-- - `emptyUnsettled`: the same, for the invoices, which wait longer
local function freshState(owner)
    return {
        owner = owner,
        mailOpen = false,
        inboxVouched = false,
        rescanAt = nil,
        rescanArmed = false,
        invoicePresent = nil,
        invoiceWhole = false,
        invoiceRetired = {},
        invoiceRetiredOrder = {},
        invoiceVisible = nil,
        invoiceRead = {},
        invoiceTakes = {},
        invoiceAsked = {},
        invoiceEmptied = {},
        invoiceStands = {},
        invoiceGone = {},
        invoiceReach = 0,
        invoiceLate = {},
        purse = nil,
        untold = 0,
        goldReadAt = nil,
        goldReadWhole = false,
        listRead = false,
        emptied = false,
        empty = {},
        emptyUnsettled = nil,
        visit = 0,
        left = {}, -- identities of letters that a complete list of this visit left out
        missing = {}, -- expiry dates of sales whose disappearance is still unexplained
    }
end

local state = freshState(nil)

-- A visit that began before the character was named is this character's own, so its state is kept.
local function claimStateFor(key)
    if not key or key == state.owner then return end
    if state.owner == nil then
        state.owner = key
        return
    end
    state = freshState(key)
end

-- `tonumber` lets NaN and infinity through, and `for i = 1, inf` never ends. A secret is no count.
local function readCount(value)
    local n = tonumber(BBB.PlainValue(value))
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

local function readCopper(value)
    local c = tonumber((BBB.PlainValue(value)))
    if not c or c ~= c or c < 0 or c >= MAX_COPPER then return nil end
    if c ~= math.floor(c) then return nil end
    return c
end

-- ── The attachment pass ─────────────────────────────────────────────────────
-- Every attachment counts, a returned mail's too, except on a cash-on-delivery mail, which is not
-- the player's until paid, and a currency, whose id is no item id. An occupied slot that names
-- nothing marks the reading partial.
local MAX_ATTACHMENT_SLOTS = 16

-- The upload's integer limit; a larger count is held to it.
local MAX_ITEM_CELL = 2147483647

local function itemCell(value)
    local n = tonumber((BBB.PlainValue(value)))
    if not n or n ~= n or n < 1 or n > MAX_ITEM_CELL or n ~= math.floor(n) then return nil end
    return n
end

local function attachmentSlots()
    local published = tonumber(_G.ATTACHMENTS_MAX_RECEIVE)
    if published and published == published and published >= 1
        and published == math.floor(published) then
        return math.min(published, MAX_ATTACHMENT_SLOTS)
    end
    return MAX_ATTACHMENT_SLOTS
end

-- nil where the client cannot read attachments: the stored reading then stands, since "cannot say"
-- is not "nothing".
local function openAttachmentPass()
    if type(_G.GetInboxItem) ~= "function" then return nil end
    return {
        slots = attachmentSlots(),
        cap = math.max(0, math.floor(BBB.StoredBound(BBB.MAIL_ITEMS_MAX, 500))),
        counts = {},
        order = {},
        -- Some attachment the walk met is not in the reading.
        partial = false,
        -- The first raise ends the reading of attachments for this walk.
        readable = true,
    }
end

local function linkedItemId(index, slot)
    local getter = _G.GetInboxItemLink
    if type(getter) ~= "function" then return nil end
    local ok, link = pcall(getter, index, slot)
    if not ok or type(link) ~= "string" then return nil end
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.ParseItemLink) ~= "function" then
        return nil
    end
    local parsed, itemId = pcall(containers.ParseItemLink, link)
    if not parsed then return nil end
    return itemCell(itemId)
end

local function readAttachment(index, slot)
    local probe = _G.HasInboxItem
    local occupied = nil
    if type(probe) == "function" then
        local ok, has = pcall(probe, index, slot)
        if ok and has == false then return "empty" end
        if ok and has then occupied = true end
    end
    local ok, name, itemID, _, count, _, _, isCurrency =
        BBB.ClientCallAll(_G.GetInboxItem, index, slot)
    if not ok then return "raised" end
    if name == nil and itemID == nil and count == nil then
        -- Empty, or not loaded yet where the probe said the slot is occupied.
        return occupied and "unnamed" or "empty"
    end
    if isCurrency then return "currency" end
    local id = itemCell(itemID) or linkedItemId(index, slot)
    local n = itemCell(count)
    if not id or not n then return "unnamed" end
    return "item", id, n
end

local function addMailItem(pass, id, n)
    local held = pass.counts[id]
    if held then
        pass.counts[id] = math.min(held + n, MAX_ITEM_CELL)
        return
    end
    if #pass.order >= pass.cap then
        pass.partial = true
        return
    end
    pass.counts[id] = n
    pass.order[#pass.order + 1] = id
end

-- Reads one mail's slots into `letter.items` and, where `counted`, into the character's reading. A
-- header that answered without a count means nothing is attached; one that answered nothing at all
-- says nothing, so its slots are read.
local function observeAttachments(pass, index, rawItemCount, letter, counted, spoke)
    if not pass.readable then
        if counted then pass.partial = true end
        letter.partial = true
        return
    end
    if rawItemCount == nil and spoke then return end
    local want = readCount(rawItemCount)
    if want == 0 then return end
    local seen = 0
    for slot = 1, pass.slots do
        if want and seen >= want then break end
        local kind, id, n = readAttachment(index, slot)
        if kind == "raised" then
            pass.readable = false
            pass.partial = true
            letter.partial = true
            return
        end
        if kind ~= "empty" then
            seen = seen + 1
            if kind == "item" then
                if counted then addMailItem(pass, id, n) end
                letter.items[id] = math.min((letter.items[id] or 0) + n, MAX_ITEM_CELL)
            elseif kind == "unnamed" then
                if counted then pass.partial = true end
                letter.partial = true
            end
        end
    end
    -- The header counted more attachments than the slots showed.
    if want and seen < want then
        if counted then pass.partial = true end
        letter.partial = true
    end
end

local function attachmentRows(pass)
    local rows = {}
    for i, id in ipairs(pass.order) do rows[i] = { id, pass.counts[id] } end
    return rows
end

-- The time of the reading is not compared.
local function sameMailItems(previous, current)
    if type(previous) ~= "table" or type(current) ~= "table" then return false end
    if previous.truncated ~= current.truncated then return false end
    local before, after = previous.items, current.items
    if type(before) ~= "table" or type(after) ~= "table" or #before ~= #after then
        return false
    end
    for index = 1, #after do
        local was, now = before[index], after[index]
        if type(was) ~= "table" or type(now) ~= "table"
            or was[1] ~= now[1] or was[2] ~= now[2] then
            return false
        end
    end
    return true
end

-- Must ask what `EnsureCharacterEntry` asks before it keeps an inventory; anything but a clear yes
-- is no.
local function fullCollection(self)
    if type(self.GetUploadRegionKey) ~= "function"
        or type(self.CharacterCollectionAllowed) ~= "function" then
        return false
    end
    local ok, region = pcall(self.GetUploadRegionKey, self)
    if not ok or not region then return false end
    local allowed
    ok, allowed = pcall(self.CharacterCollectionAllowed, self, region)
    return ok and allowed and not self:RegionUnsettled() and true or false
end

-- ── The invoice pass ────────────────────────────────────────────────────────

-- A NaN or infinity in the counter would freeze it.
local function bumpFault(self, field)
    local n = tonumber(self[field])
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then n = 0 end
    self[field] = n + 1
end

local function faultCount(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
    return n
end

-- The client answers "" for a name it has not loaded yet, and "" is truthy.
local function componentText(value, maxBytes)
    if type(value) ~= "string" then return nil end
    if #value == 0 or #value > maxBytes then return nil end
    return value
end

-- Contained, because a raise here would lose the gold reading too.
local function addonAnswer(self, name, ...)
    local f = self[name]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok then return nil end
    return value
end

-- Only `select("#", ...)` tells twelve answers from eleven when the last one is nil.
local function countedCall(...)
    return select("#", ...), ...
end

-- One mail's invoice, or nil and why not. A nil `invoiceType` is an ordinary mail, not a fault. The
-- other player's name and the delay cells are dropped here and never kept.
local function readInvoice(index)
    local getter = _G.GetInboxInvoiceInfo
    if getter == nil then return nil, INVOICE_ABSENT end
    if type(getter) ~= "function" then return nil, INVOICE_NOT_CALLABLE end
    local n, ok, invoiceType, itemName, _, bid, buyout, deposit, consignment,
        _, _, _, count, commerceAuction = countedCall(BBB.ClientCallAll(getter, index))
    if not ok then return nil, INVOICE_RAISED end
    local arity = n - 1
    if not BBB.MailFieldsReadable(invoiceType, itemName, bid, buyout, deposit, consignment, count, commerceAuction) then
        return nil, "unreadable"
    end
    if arity < 1 or invoiceType == nil then return nil, INVOICE_NONE end
    if arity ~= INVOICE_ARITY then return nil, INVOICE_ARITY_FAULT end
    return {
        invoiceType = invoiceType, itemName = itemName,
        bid = bid, buyout = buyout, deposit = deposit, consignment = consignment,
        count = count, commerceAuction = commerceAuction,
    }
end
BBB.ReadInboxInvoice = readInvoice

-- A sweep and a take must build the same `tuple` to the byte, so both come here. nil when any value
-- is invalid.
local function invoiceCells(sender, subject, invoice)
    local count = readCount(invoice.count)
    local bid = readCopper(invoice.bid)
    local buyout = readCopper(invoice.buyout)
    local deposit = readCopper(invoice.deposit)
    local consignment = nil
    if invoice.consignment ~= nil then consignment = readCopper(invoice.consignment) end
    local senderText = componentText(sender, MAX_INVOICE_TEXT_BYTES)
    local subjectText = componentText(subject, MAX_INVOICE_TEXT_BYTES)
    if not count or count < 1 or not bid or not buyout or not deposit
        or (invoice.consignment ~= nil and not consignment)
        or not senderText or not subjectText then
        return nil
    end
    local S = INVOICE_SEPARATOR
    return {
        count = count, bid = bid, buyout = buyout, deposit = deposit,
        consignment = consignment,
        tuple = S .. senderText .. S .. subjectText .. S .. tostring(count) .. S
            .. tostring(bid) .. S .. tostring(buyout) .. S .. tostring(deposit) .. S
            .. (consignment == nil and INVOICE_ABSENT_COMPONENT or tostring(consignment)) .. S,
    }
end

-- Only the server's clock: a PC clock would give the same mail another identity next session.
local function identityClock()
    local serverNow = BBB.PlainValue(BBB.ClientCall(_G.GetServerTime))
    if type(serverNow) ~= "number" or serverNow <= 0 or serverNow ~= math.floor(serverNow) then
        return nil
    end
    return serverNow
end

-- When the mail expires, and its 300 s bucket. The expiry is fixed, while `daysLeft` moves.
local function invoiceExpiry(serverNow, rawDaysLeft)
    local daysLeft = tonumber(rawDaysLeft)
    if not daysLeft or daysLeft ~= daysLeft or daysLeft < 0 or daysLeft >= math.huge then
        return nil
    end
    local epoch = serverNow + math.floor(daysLeft * 86400)
    return epoch, math.floor(epoch / INVOICE_BUCKET_SECONDS)
end

-- The bucket another reading may have put a mail in that expires by the edge of its own, or nil.
local function bucketBeside(epoch)
    local into = epoch % INVOICE_BUCKET_SECONDS
    local own = (epoch - into) / INVOICE_BUCKET_SECONDS
    if into < INVOICE_EXPIRY_SLACK_SECONDS then return own - 1 end
    if into >= INVOICE_BUCKET_SECONDS - INVOICE_EXPIRY_SLACK_SECONDS then return own + 1 end
    return nil
end

-- ── The player's own take, as evidence ──────────────────────────────────────
-- A proven take lets a sweep read its mail's absence as collected even where the inbox was not read
-- whole. The server may refuse a take, and no event says which one it answers, so the proof is the
-- letter itself, listed emptied after the player asked for it, or the purse just past the close.

-- `invoiceTakes`: proven takes that no letter has answered for yet. `invoiceAsked`: takes without
-- proof, none further down the list than `invoiceReach`. `invoiceEmptied`: the letters that stood
-- emptied at the last look. `invoiceGone`: those that have left the list since.
-- `invoiceStands`: by header, the lowest that a list showed emptied while no take waited.
-- `invoiceShows`: this client lists such letters. `invoiceLate`: what
-- a close left without proof, each with the time of it (`shut`). `purse`: the gold last read, which `untold` copper
-- of other takes has not reached yet.
local INVOICE_TAKE_CALLS = { "TakeInboxMoney", "TakeInboxItem", "AutoLootMailItem" }

-- Hooked once, since a post-hook cannot be removed. An addon that copied a take call before this
-- holds the unhooked one, and its takes are not seen.
local invoiceTakesHooked = {}

-- Assigned below the sweep, which it runs.
local readBeforeTake

-- What tells a letter apart in its header alone, which outlives the invoice, and its expiry.
local function headerKey(sender, subject)
    local from = componentText(sender, MAX_INVOICE_TEXT_BYTES)
    local about = componentText(subject, MAX_INVOICE_TEXT_BYTES)
    return from and about and from .. INVOICE_SEPARATOR .. about or nil
end

function HELD.paidHeader(sender, subject, money, epoch)
    local amount = readCopper(money)
    if not amount or amount == 0 or not epoch then return nil end
    local key = headerKey(BBB.PlainValue(sender), BBB.PlainValue(subject))
    if key then return { key = key .. INVOICE_SEPARATOR .. amount, epoch = epoch, money = amount } end
end

-- One letter that stands emptied, or nil.
local function emptiedLetter(serverNow, sender, subject, money, daysLeft, items)
    if money == nil or readCopper(money) ~= 0 or not (items == nil or readCount(items) == 0) then return nil end
    return { key = headerKey(sender, subject), epoch = invoiceExpiry(serverNow, daysLeft) }
end

-- How many letters the list shows and how many the character has, or nil for what the client does not say.
local function inboxCounts()
    local ok, listed, total = BBB.ClientCallAll(_G.GetInboxNumItems)
    if not ok then return nil end
    return readCount(listed), readCount(total)
end

-- New mail comes on top and pushes down the letters that a take was asked for.
function HELD.followReach(total)
    if state.invoiceReach > 0 and total then
        state.invoiceReach = state.invoiceReach + math.max(0, total - (state.reachTotal or total))
    end
    state.reachTotal = total
end

-- Those among the `n` of the list, no further down than the last take asked for; `full` is known not to be one.
local function readEmptied(serverNow, n, total, full)
    local out, letters = {}, {}
    total = total or n
    local cut = not n or n < total
    for index = 1, math.min(n or 0, state.invoiceReach) do
        if index ~= full then
            -- Nothing that `InboxHeader` answers is secret.
            local ok, silent, _, _, sender, subject, money, cod, daysLeft, count = BBB.InboxHeader(index)
            local key = headerKey(sender, subject)
            local epoch = invoiceExpiry(serverNow, daysLeft)
            local amount = readCopper(money)
            if not ok or silent or not key or not epoch or not amount then
                cut = true
            elseif amount == 0 and (count == nil or readCount(count) == 0) then
                out[#out + 1] = { key = key, epoch = epoch, index = index }
            end
            if key and amount then
                letters[#letters + 1] = { index = index, sender = sender, subject = subject, money = amount,
                    cod = cod, count = count, ends = epoch }
            end
        end
    end
    return out, cut, total, letters
end

-- Remove and return the letter nearest to `ask` in expiry.
local function pullLike(ask, letters)
    local at, off = nil, INVOICE_EXPIRY_SLACK_SECONDS
    for i, letter in ipairs(letters) do
        local far = letter.key == ask.key and letter.epoch and ask.epoch and math.abs(letter.epoch - ask.epoch)
        if far and far <= off and (at == nil or far < off) then at, off = i, far end
    end
    return at and table.remove(letters, at)
end

-- How far a take is from being of this letter, or nil. Equal sales differ in nothing but their expiry, and each keeps
-- its receipt by it, so a take that went to the wrong one would double the letter that is still there. The receipts
-- of equal purchases move along the list, so any of the same five minutes' step answers.
local function takeFrom(take, mail)
    if take.tuple ~= mail.tuple then return nil end
    if mail.sale then return math.abs(take.epoch - mail.epoch) end
    return math.abs(take.bucket - mail.bucket) * INVOICE_BUCKET_SECONDS
end

-- Reserve and settle an empty sale by the same rule. An older proof cannot displace this visit's take.
local function nearestTake(takes, mail, reach, reserved)
    local at, off = nil, math.huge
    for i, take in ipairs(takes) do
        local far = (not reserved or not reserved[take]) and takeFrom(take, mail)
        if far and far <= reach then
            if mail.sale and mail.emptied then
                if take.visit ~= state.visit then far = far + 2 * (reach + 1) end
                if not take.emptied then far = far + reach + 1 end
            end
            if far < off then at, off = i, far end
        end
    end
    return at
end

-- The receipt the letter actually held while empty is stronger evidence than a closer expiry.
local function receiptDistance(take, mail, key)
    local far = takeFrom(take, mail)
    if not far then return nil end
    if mail.emptied and take.receipt == key and far <= INVOICE_EXPIRY_SLACK_SECONDS then return -1 end
    return far + (mail.emptied and 0 or 0.5)
end

local function creditInvoiceTake(ask)
    state.invoiceTakes[#state.invoiceTakes + 1] = ask
end

-- The purse still has to tell this gold, unless it came before the list did.
local function expectGold(ask)
    if not ask.brought then state.untold = state.untold + ask.money end
end

-- Gives each letter of `fresh` to one take that was asked for; with `sighted` only to one that waits for its proof. An
-- emptied letter shows no price, and sales that went at once share all else: a take that may have been refused is the
-- last to be proven by it, the newest first.
local function creditAsked(fresh, sighted)
    local waiting, proven = {}, {}
    for turn = 1, 2 do
        for i = 1, #state.invoiceAsked do
            local ask = state.invoiceAsked[turn == 1 and i or #state.invoiceAsked + 1 - i]
            local letter = not proven[ask] and (turn == 2 or not ask.doubted) and (ask.sighted or not sighted)
                and pullLike(ask, fresh)
            if letter then
                -- Only an undisputed click can spend a receipt ahead of the next list.
                local named = letter.index == state.answer and not ask.otherPrice
                ask.emptied = named or not sighted and not ask.doubted and not ask.uncertain
                    and (ask.index == letter.index or type(state.answer) == "number")
                if named then ask.closing = state.mailTotal end
                creditInvoiceTake(ask)
                expectGold(ask)
                state.invoiceShows, proven[ask] = true, true
            end
        end
    end
    for _, ask in ipairs(state.invoiceAsked) do
        if not proven[ask] then waiting[#waiting + 1] = ask end
    end
    state.invoiceAsked = waiting
    return next(proven) ~= nil
end

-- The letter in view was emptied by a take of its own, so the old one it could have been is still out of sight.
local function keepAway(letter)
    local old = letter.old
    letter.old, old.away = nil, true
    table.insert(state.invoiceEmptied, old)
end

-- The purse proves takes that no letter did: it rises by just the gold of one of `asks`, or by that of them all.
local function proveByGold(asks, rise)
    local sum, found, equal = 0, nil, nil
    for i, ask in ipairs(asks) do
        sum = sum + ask.money
        if ask.money == rise then
            -- Two sales of the same gold that differ, if only in their expiry: it names neither.
            if found and (asks[found].tuple ~= ask.tuple or asks[found].bucket ~= ask.bucket) then return false end
            found, equal = found or i, found ~= nil
        end
    end
    if not found and sum ~= rise then return false end
    -- Of equals within one step the first is credited, but the gold may be of any.
    if found then asks[found].either = equal end
    for i = found or #asks, found or 1, -1 do
        local ask = table.remove(asks, i)
        creditInvoiceTake(ask)
        ask.paid = true
    end
    return true
end

local function proveSighted(rise)
    local sighted, waiting = {}, {}
    for _, ask in ipairs(state.invoiceAsked) do if ask.sighted then sighted[#sighted + 1] = ask end end
    if not proveByGold(sighted, rise) then return false end
    for _, ask in ipairs(state.invoiceAsked) do
        if not ask.paid then waiting[#waiting + 1] = ask end
        for _, letter in ipairs(ask.paid and state.invoiceEmptied or {}) do
            if letter.old and pullLike(ask, { letter }) then
                keepAway(letter)
                break
            end
        end
    end
    state.invoiceAsked = waiting
    return true
end

-- Credits the takes whose letters stand emptied now and did not at the last look, one take a letter:
-- sales share a sender and a subject, and differ in their expiry. Every mail event looks, because the
-- client deletes an emptied letter within the sweep's throttle. `stood` are those the list has now, and
-- `cut` says whether it left letters out of the mailbox's `total`.
-- An emptied letter that is no longer listed has left where the total fell with it. Else a cut list may
-- hide it (`away`), and the next like it can be that letter moved up (`old`): the sale it could prove is
-- only `sighted`, and waits for the server's word or for its gold. A purchase brings none.
local function proveInvoiceTakes(stood, cut, total)
    local fresh, known, told = {}, { {}, {} }, false
    local left = math.max(0, (state.mailTotal or 0) - (total or math.huge))
    local came = math.max(0, (total or 0) - (state.mailTotal or math.huge))
    for i, letter in ipairs(stood) do fresh[i] = letter end
    -- One that a list had left out comes back with the total, and is not new.
    for i = #state.invoiceGone, 1, -1 do
        if came > 0 and pullLike(state.invoiceGone[i], fresh) then
            came = came - 1
            table.remove(state.invoiceGone, i)
        end
    end
    for _, letter in ipairs(state.invoiceEmptied) do table.insert(known[letter.away and 2 or 1], letter) end
    for turn, letters in ipairs(known) do
        for _, letter in ipairs(letters) do
            local asked = nil
            for _, ask in ipairs(turn == 2 and state.invoiceAsked or {}) do
                asked = asked or pullLike(ask, { letter }) and ask
            end
            local back = not (asked and asked.money == 0) and pullLike(letter, fresh)
            if back then
                back.old = letter.old
                for _, ask in ipairs(asked and state.invoiceAsked or {}) do
                    if pullLike(ask, { back }) then ask.sighted, back.old = true, letter.old or letter end
                end
            else
                told = told or turn == 1
                if turn == 1 and (left > 0 or not cut) then
                    left = left - 1
                    if #state.invoiceGone < MAX_INVOICE_RETIRED then table.insert(state.invoiceGone, letter) end
                elseif cut and #stood < MAX_INVOICE_RETIRED then
                    letter.away, stood[#stood + 1] = true, letter
                end
            end
        end
    end
    state.invoiceEmptied, state.mailTotal = stood, total
    told = creditAsked(fresh) or told or #fresh > 0
    -- The word for a take in doubt: the client closes that very letter, or, where it names none, an answer
    -- comes that no change of the list explains.
    local answered = state.answer == true and not told and not state.told and not state.closes
    for _, letter in ipairs(state.answer and stood or {}) do
        local closed = not letter.away and letter.index == state.answer
        state.closes = state.closes or closed
        if letter.old and not letter.away and (closed or answered) and creditAsked({ letter }, true) then
            keepAway(letter)
            break
        end
    end
    for _, ask in ipairs(state.invoiceAsked) do
        if ask.sighted and ask.brought and proveSighted(ask.money) then break end
    end
    state.told = told
end

-- The takes of closed visits whose gold may still come.
local function lateTakes()
    local late = {}
    for _, ask in ipairs(state.invoiceLate) do
        if nowSeconds() - ask.shut <= LATE_TAKE_SECONDS then late[#late + 1] = ask end
    end
    return late
end

-- A receipt that might belong to a hidden twin cannot be spent ahead of the list.
local function possiblyHidden(tuple, epoch)
    local dates = state.missing[tuple]
    if not dates then return false end
    for expiry in pairs(dates) do
        if math.abs(epoch - expiry) <= INVOICE_EXPIRY_SLACK_SECONDS then return true end
    end
    return false
end

-- A paid letter cannot be one of the last list's sales if each of them was seen to empty by a take of its own.
local function allEmptied(tuple, epoch, total)
    if #state.invoiceTakes == 0 or possiblyHidden(tuple, epoch) then return false end
    local taken, known = {}, {}
    for _, take in ipairs(state.invoiceTakes) do
        if take.tuple == tuple and take.emptied and take.visit == state.visit
            and (not take.closing or total and total < take.closing) and not possiblyHidden(tuple, take.epoch) then
            taken[#taken + 1] = take.epoch
        end
    end
    for _, mail in pairs(state.invoiceVisible or {}) do
        if mail.tuple == tuple and mail.sale then known[#known + 1] = mail.epoch end
    end
    if #known == 0 or #taken < #known then return false end
    table.sort(taken)
    table.sort(known)
    local at = 1
    for _, date in ipairs(known) do
        while taken[at] and taken[at] < date - INVOICE_EXPIRY_SLACK_SECONDS do at = at + 1 end
        if not taken[at] or taken[at] > date + INVOICE_EXPIRY_SLACK_SECONDS then return false end
        at = at + 1
    end
    return true
end

-- Notes a take, whoever made it. The mail is read now, never taken from the last sweep's index: the
-- list moves between sweeps, and this post-hook runs before the inbox changes.
local function noteInvoiceTake(index)
    state.unhooked = nil
    local header = { BBB.InboxHeader(index) }
    local ok, _, _, _, sender, subject, money, _, rawDaysLeft, items = unpack(header, 1, 10)
    if not ok then return end
    local serverNow = identityClock()
    if not serverNow or emptiedLetter(serverNow, sender, subject, money, rawDaysLeft, items) then return end
    local epoch, bucket = invoiceExpiry(serverNow, rawDaysLeft)
    if not bucket then return end
    local invoice = readInvoice(index)
    local cells = invoice and (invoice.invoiceType == "buyer" or invoice.invoiceType == "seller")
        and invoiceCells(sender, subject, invoice)
    if not cells then
        state.untold = state.untold + (readCopper(money) or 0)
        return
    end
    local tuple = cells.tuple
    local listed, total = inboxCounts()
    HELD.followReach(total or listed)
    local reach = math.max(state.invoiceReach, index)
    state.invoiceReach = reach
    -- The take destroys an invoice that no sweep has read with a clock, and a longer list can hold another like it.
    local last = state.invoiceRead[tuple]
    if state.mailOpen and (not last or listed and listed > last) then
        header.index = index
        readBeforeTake(header)
    elseif state.mailOpen and listed and invoice.invoiceType == "seller" and (readCopper(money) or 0) > 0
        and allEmptied(tuple, epoch, total) then
        invoice.sender, invoice.subject, invoice.money = sender, subject, readCopper(money)
        invoice.walk, invoice.daysLeft = index, rawDaysLeft
        HELD.replacement(invoice, serverNow, listed)
    end
    -- Taking one part of a guided purchase cannot spend a hand receipt hidden below this page.
    if invoice.invoiceType == "buyer" and total and listed and listed < total then
        local claim = addonAnswer(BBB, "AHBuyOwnsLetter", index)
        if claim and claim.part then return end
    end
    -- A second click before any answer is on the same gold.
    for _, ask in ipairs(state.invoiceAsked) do
        if ask.index == index and ask.tuple == tuple and ask.listed == listed
            and math.abs(ask.epoch - epoch) <= INVOICE_EXPIRY_SLACK_SECONDS then
            ask.refused, ask.clicks = nil, (ask.clicks or 1) + 1
            ask.made[#ask.made + 1] = addonAnswer(BBB, "MailHistoryClick", index) or false
            return
        end
    end
    local ask = { index = index, listed = listed, tuple = tuple, bucket = bucket, epoch = epoch, visit = state.visit,
        key = headerKey(sender, subject), money = readCopper(money) or 0,
        made = { addonAnswer(BBB, "MailHistoryClick", index) or false } }
    if ask.money > 0 then
        ask.at, ask.generation = serverNow, addonAnswer(BBB, "CollectionGeneration")
    end
    -- A letter that stood emptied before this take must never be new to a later look.
    local stands = state.invoiceStands[ask.key]
    if stands then state.invoiceReach = math.max(reach, stands.at, (listed or 0) - stands.below) end
    if not header.looked or state.invoiceReach > reach then
        proveInvoiceTakes(readEmptied(serverNow, listed, total, index))
    end
    -- The list can lose a letter without a take. An empty copy then need not be the one just clicked.
    local prior = state.invoiceRead[tuple]
    ask.uncertain = not listed or not prior or listed + #state.invoiceTakes < prior
    for _, other in ipairs(state.invoiceAsked) do
        if other.key == ask.key then
            ask.uncertain, other.uncertain = true, true
            if other.tuple ~= ask.tuple then ask.otherPrice, other.otherPrice = true, true end
        end
    end
    state.invoiceAsked[#state.invoiceAsked + 1] = ask
    -- A click in the next visit may be the same take once more, and a refused one waits for nothing.
    local late = {}
    for _, old in ipairs(lateTakes()) do
        local far = not old.doubted and (takeFrom(old, { tuple = tuple, sale = true, epoch = epoch }) or math.huge)
        if far and far > INVOICE_EXPIRY_SLACK_SECONDS then late[#late + 1] = old end
    end
    state.invoiceLate = late
end

-- One by one, because `hooksecurefunc` raises on a name the client lacks. The hook is contained
-- because it runs inside the player's own take.
local function hookInvoiceTakes()
    local hook = _G.hooksecurefunc
    if type(hook) ~= "function" then return end
    for _, name in ipairs(INVOICE_TAKE_CALLS) do
        if not invoiceTakesHooked[name] and type(_G[name]) == "function" then
            invoiceTakesHooked[name] = true
            pcall(hook, name, function(index) pcall(noteInvoiceTake, index) end)
        end
    end
end

-- Without a readable faction there is no key at all, rather than one for a "Neutral" market.
function HELD.noFaction(self)
    return BBB.FIRST_OPEN == true and self.IS_CLASSIC == true
        and not addonAnswer(self, "GetUploadFaction")
end

-- The market and the character, which start every identity, or nil. Only the upload realm may name
-- the market: the same mail keyed under another spelling of its realm would be booked twice.
local function keyedPrefix(self)
    local named = componentText(addonAnswer(self, "GetUploadRealmName"), MAX_INVOICE_TEXT_BYTES)
    if not named or HELD.noFaction(self) then return nil end
    local realmFactionKey
    if BBB.FIRST_OPEN == true then
        local faction = addonAnswer(self, "GetUploadFaction")
        realmFactionKey = named
        if self.IS_CLASSIC == true then
            realmFactionKey = type(faction) == "string"
                and componentText(named .. "-" .. faction, MAX_INVOICE_TEXT_BYTES) or nil
        end
    else
        realmFactionKey = componentText(addonAnswer(self, "GetRealmKey"), MAX_INVOICE_TEXT_BYTES)
    end
    if not realmFactionKey then return nil end
    local characterName = componentText(BBB:GetPlayerName(), MAX_INVOICE_TEXT_BYTES)
    if not characterName then return nil end
    return realmFactionKey .. INVOICE_SEPARATOR .. characterName .. INVOICE_SEPARATOR
end

-- What one sweep's invoice pass needs, or nil to leave the mails for a later sweep. A named realm
-- without a character name (a loading screen) waits; without an upload realm or faction, Retail and
-- WoW Forever hold what they read.
local function openInvoicePass(self)
    if BBB.LEDGER_ENABLED == false then return nil end
    if type(self.RecordLedgerObservation) ~= "function" then return nil end
    if type(self.LedgerObservationSeen) ~= "function" then return nil end

    local getter = _G.GetInboxInvoiceInfo
    if type(getter) ~= "function" then
        self.ledgerInvoiceApi = (getter == nil) and INVOICE_ABSENT or INVOICE_NOT_CALLABLE
        return nil
    end
    self.ledgerInvoiceApi = "present"
    hookInvoiceTakes()

    local pass = {
        prefix = keyedPrefix(self),
        serverNow = identityClock(),
        -- A client that refuses one invoice read refuses them all.
        readable = true,
        -- The sweep missed some invoice; stored on its rows as `inboxTruncated`.
        partial = false,
        -- Invoices whose identity is settled only after the walk, because it depends on the other
        -- mails.
        candidates = {},
        queued = {},
    }
    if pass.prefix then
        -- Held invoices are booked first, so that this sweep is matched against them.
        bookHeld(self, pass.prefix)
        return pass
    end
    if BBB.FIRST_OPEN ~= true then return nil end
    if addonAnswer(self, "GetUploadRealmName") and not HELD.noFaction(self) then return nil end
    local store = HELD.store(false)
    pass.hold = true
    pass.prefix = HELD.PREFIX
    pass.seq = (store and readCount(store.seq) or 0) + 1
    -- Stands in for the ledger's identities, which cannot be asked without a realm.
    pass.held = {}
    for _, row in ipairs(store and store.rows or {}) do
        if type(row) == "table" and type(row.h) == "string" then pass.held[row.h] = row end
    end
    return pass
end

-- Restates a held mail's `daysLeft` for the clock now, so that it names the same expiry.
local function heldDaysLeft(heldAt, daysLeft)
    local days, now = tonumber(daysLeft), identityClock()
    if not days or days ~= days or not now then return daysLeft end
    return math.max(0, (heldAt + math.floor(days * 86400) - now) / 86400)
end

-- Takes one invoice, read live or held, into the pass; `serverNow` is the clock of the sweep that
-- read it.
local function considerInvoice(self, pass, invoice, serverNow)
    -- A purchase confirmed through the addon's button is already booked by `AHBuy.lua`, so an
    -- invoice it claims is not booked here. It still keeps an identity it holds, so that no twin
    -- takes it. Ask with `bid`, the amount paid: on WoW Forever `buyout` holds the count.
    local claimed = false
    if invoice.invoiceType == "buyer" and not pass.hold and not invoice.unclaimed then
        claimed = addonAnswer(self, "AHBuyClaimsInvoice", {
            invoiceType = invoice.invoiceType,
            itemName = invoice.itemName,
            count = readCount(invoice.count),
            bid = readCopper(invoice.bid),
            sender = invoice.sender,
            subject = invoice.subject,
            -- The expiry tells this mail from a later identical purchase.
            daysLeft = pass.booking and heldDaysLeft(serverNow, invoice.daysLeft)
                or invoice.daysLeft,
            -- Shared by one booking, so that each claim answers only one held mail.
            used = pass.used,
            claimsOnly = invoice.claimsOnly,
        }) == true
    end

    -- From here on, refusing an invoice nobody claimed is a counted loss.
    if not serverNow then
        -- The same counter `Ledger.lua` bumps, so that the page shows one number.
        if not claimed then
            self.ledgerUnkeyableObservations =
                faultCount(self.ledgerUnkeyableObservations) + 1
        end
        return nil
    end

    local epoch, bucket = invoiceExpiry(serverNow, invoice.daysLeft)
    local cells = epoch and invoiceCells(invoice.sender, invoice.subject, invoice)
    -- A value that is present but invalid is refused and counted, never treated as absent.
    if not cells or (pass.hold and (#invoice.sender > MAX_HELD_TEXT_BYTES
        or #invoice.subject > MAX_HELD_TEXT_BYTES)) then
        pass.partial = true
        if not claimed then bumpFault(self, "ledgerInvoiceRefusals") end
        return nil
    end

    local details
    if pass.hold then
        -- Short keys, because the journal is saved; `bookHeld` reads them back.
        details = { at = serverNow, w = invoice.walk, s = invoice.sender, j = invoice.subject,
            m = invoice.money, d = tonumber(invoice.daysLeft), t = invoice.invoiceType,
            n = componentText(invoice.itemName, MAX_INVOICE_ITEM_NAME_BYTES),
            c = cells.count, b = cells.bid, o = cells.buyout, p = cells.deposit,
            x = cells.consignment, k = invoice.commerceAuction and true or nil }
    else
        details = {
            -- An invoice carries no item id; the website finds it by name.
            itemName = componentText(invoice.itemName, MAX_INVOICE_ITEM_NAME_BYTES),
            count = cells.count,
            bidCopper = cells.bid,
            buyoutCopper = cells.buyout,
            depositCopper = cells.deposit,
            -- Never 0 for an absent cut: 0 would say the sale cost nothing.
            consignmentCopper = cells.consignment,
            attachedMoneyCopper = invoice.money,
            -- Clients without commodities answer nil, and the upload needs a boolean.
            commodity = not not invoice.commerceAuction,
            invoiceType = invoice.invoiceType,
            -- The exact expiry, so that the website can match a pair that falls in two buckets.
            expiryEpoch = epoch,
        }
    end
    local candidate = {
        prefix = pass.prefix,
        suffix = cells.tuple,
        emptied = invoice.emptied,
        goods = invoice.goods,
        paid = invoice.invoiceType == "seller"
            and HELD.paidHeader(invoice.sender, invoice.subject, invoice.money, epoch) or nil,
        bucket = bucket,
        claimed = claimed,
        tuple = cells.tuple,
        epoch = epoch,
        sale = invoice.invoiceType == "seller",
        slot = invoice.walk, remaining = epoch - serverNow,
        details = details,
    }
    pass.candidates[#pass.candidates + 1] = candidate
    return candidate
end

local function observeInvoice(self, pass, index, sender, subject, attachedMoney,
                              rawDaysLeft, rawItemCount, wasReturned)
    if not pass.readable then return end

    local invoice, fault = readInvoice(index)
    if fault == "unreadable" then
        pass.partial = true
        bumpFault(self, "ledgerInvoiceRefusals")
        return
    end
    if fault == INVOICE_RAISED or fault == INVOICE_ABSENT
        or fault == INVOICE_NOT_CALLABLE then
        -- What the client refuses once it refuses for every mail, so stop asking and count one
        -- fault.
        if fault ~= INVOICE_RAISED then self.ledgerInvoiceApi = fault end
        pass.readable = false
        pass.partial = true
        bumpFault(self, "ledgerInvoiceArityFaults")
        return
    end
    if fault == INVOICE_ARITY_FAULT then
        pass.partial = true
        bumpFault(self, "ledgerInvoiceArityFaults")
        return
    end
    if not invoice then
        if pass.serverNow and not pass.hold and state.invoiceVisible and not BBB.PlainValue(wasReturned)
            and (readCount(rawItemCount) or 0) == 0 then
            local epoch = invoiceExpiry(pass.serverNow, BBB.PlainValue(rawDaysLeft))
            local header = HELD.paidHeader(sender, subject, attachedMoney, epoch)
            if header then
                pass.paidHeaders = pass.paidHeaders or {}
                pass.paidHeaders[#pass.paidHeaders + 1] = header
            end
        end
        -- An auction that expired and came back has no invoice. It is counted, so that the Ledger
        -- can say it is not recorded.
        if wasReturned and (readCount(rawItemCount) or 0) > 0 then
            bumpFault(self, "ledgerReturnsUnreconciled")
        end
        return
    end

    if invoice.invoiceType == INVOICE_TEMP then
        bumpFault(self, "ledgerTempInvoicesSeen")
        return
    end
    if invoice.invoiceType ~= "buyer" and invoice.invoiceType ~= "seller" then return end

    invoice.sender, invoice.subject, invoice.money = sender, subject, attachedMoney
    invoice.daysLeft, invoice.walk = rawDaysLeft, index
    invoice.emptied = pass.serverNow ~= nil
        and emptiedLetter(pass.serverNow, sender, subject, attachedMoney, rawDaysLeft, rawItemCount) ~= nil
    -- A purchase brings no gold. Goods still in its letter are the sign that nobody collected it.
    invoice.goods = invoice.invoiceType == "buyer" and (readCount(rawItemCount) or 0) > 0
    considerInvoice(self, pass, invoice, pass.serverNow)
end

-- ── Identity: which pre-image each mail of a sweep holds ─────────────────────
function HELD.family(candidate, bucket)
    return candidate.prefix .. tostring(bucket) .. candidate.suffix
end

-- For equal prices the order of expiry never needs to cross. Pair as many dates as possible,
-- then take the smallest total drift. The closest pair alone can strand its neighbour.
function HELD.matchGroup(group, held, seen, slack)
    local letters, rows = group.letters, group.rows
    if #rows == 0 then return 0 end
    table.sort(letters, function(a, b)
        if a.epoch ~= b.epoch then return a.epoch < b.epoch end
        if a.sale and a.emptied ~= b.emptied then return a.emptied end
        return a.order < b.order
    end)
    table.sort(rows, function(a, b)
        if a.expiry ~= b.expiry then return a.expiry < b.expiry end
        if a.bucket ~= b.bucket then return a.bucket < b.bucket end
        return a.occurrence < b.occurrence
    end)
    local function pair(c, row)
        c.holds, c.holdsBucket, held[row.key] = row.key, row.bucket, true
        -- A change of account or consent can require another booking under the original key.
        if not seen(row.key) then c.renew = row.occurrence end
    end
    local function distance(c, row)
        return math.abs(c.epoch - row.expiry)
    end
    -- The ordinary re-read needs no table of alternatives, even for fifty identical letters.
    if #letters == #rows then
        local all = true
        for i, c in ipairs(letters) do
            if distance(c, rows[i]) > slack then all = false break end
        end
        if all then
            for i, c in ipairs(letters) do pair(c, rows[i]) end
            return #letters
        end
    end
    -- Maximize the pairs, then the proven empties among them, then minimize drift.
    local score, priority = { [0] = {} }, #letters * slack + 1
    for j = 0, #rows do score[0][j] = 0 end
    for i, c in ipairs(letters) do
        local best, before = { [0] = 0 }, score[i - 1]
        local worth = (#letters + (c.taken and 2 or 1)) * priority
        for j, row in ipairs(rows) do
            local gap = distance(c, row)
            local skip = math.max(before[j], best[j - 1])
            best[j] = gap <= slack and math.max(skip, before[j - 1] + worth - gap) or skip
        end
        score[i] = best
    end
    local i, j, matched = #letters, #rows, 0
    while i > 0 and j > 0 do
        if score[i][j] == score[i - 1][j] then
            i = i - 1
        elseif score[i][j] == score[i][j - 1] then
            j = j - 1
        else
            pair(letters[i], rows[j])
            matched = matched + 1
            i, j = i - 1, j - 1
        end
    end
    return matched
end

-- Whether a complete list read at `at` shows every sale that runs out with this one, since they were sent together.
-- `within`: how soon it does.
function HELD.sentBefore(epoch, at, within)
    return type(at) == "number" and at - (epoch - INVOICE_LIFE_SECONDS) > (within or INVOICE_LISTED_SECONDS)
end

-- An identity that only a list without its letter had retired is live again.
function HELD.revive(self, preImage)
    local left = state.left[preImage]
    state.invoiceRetired[preImage], state.left[preImage] = nil, nil
    for i = #state.invoiceRetiredOrder, 1, -1 do
        if state.invoiceRetiredOrder[i] == preImage then table.remove(state.invoiceRetiredOrder, i) end
    end
    if preImage:sub(1, #HELD.PREFIX) == HELD.PREFIX then return HELD.markGone(preImage, nil) end
    addonAnswer(self, "ReviveLedgerObservation", preImage, left)
end

-- As `LedgerInvoiceExpiries` answers, of the held mails.
function HELD.expiries(journal, wanted)
    local out = {}
    for preImage, row in pairs(journal) do
        local family, n = preImage:match("^(.*" .. INVOICE_SEPARATOR .. ")(%d+)$")
        local at, days = readCount(row.at), tonumber(row.d)
        n = tonumber(n)
        if wanted[family] and n >= 1 and n <= MAX_INVOICE_OCCURRENCE and at and days and days == days then
            out[family] = out[family] or {}
            out[family][n] = at + math.floor(days * 86400)
        end
    end
    return out
end

-- Each pass has a single character and market. Gather the three possible buckets only once
-- per invoice tuple, so a stack of identical letters costs one lookup per identity.
function HELD.matchDated(self, journal, candidates, held, seen, retired, previous, lost)
    local wanted, groups = {}, {}
    for order, c in ipairs(candidates) do
        if not c.holds and not c.claimed then
            local group = groups[c.suffix]
            if not group then
                group = { letters = {}, rows = {}, gone = {}, buckets = {} }
                groups[c.suffix] = group
            end
            c.order = order
            group.letters[#group.letters + 1] = c
            -- A damaged saved expiry can overflow. Adding one to it would never advance a numeric loop.
            for _, bucket in ipairs({ c.bucket, c.bucket - 1, c.bucket + 1 }) do
                if not group.buckets[bucket] then
                    local family = HELD.family(c, bucket)
                    group.buckets[bucket], wanted[family] = family, true
                end
            end
        end
    end
    if not next(wanted) then return {} end
    local dates = journal and HELD.expiries(journal, wanted) or addonAnswer(self, "LedgerInvoiceExpiries", wanted) or {}
    for _, group in pairs(groups) do
        -- Only a sale has to have stood on the last whole list. A purchase it left out was not collected.
        local stood = group.letters[1].sale and previous
        for bucket, family in pairs(group.buckets) do
            for n, expiry in pairs(dates[family] or {}) do
                local key = family .. n
                local prior = state.invoiceVisible and state.invoiceVisible[key]
                local live = not held[key] and not retired(key) and (not stood or stood[key])
                    and not (prior and prior.claimed)
                if live or not held[key] and lost(key, expiry) then
                    local rows = live and group.rows or group.gone
                    rows[#rows + 1] = { key = key, bucket = bucket, occurrence = n, expiry = expiry }
                end
            end
        end
        local matched = HELD.matchGroup(group, held, seen, INVOICE_EXPIRY_SLACK_SECONDS)
        local waiting = #group.gone > 0 and #group.letters - matched or 0
        -- A number below a known one that has no date left was a letter's too, which may be the one that waits.
        for _, family in pairs(waiting > 0 and group.buckets or {}) do
            local dated, last = dates[family] or {}, 0
            for n in pairs(dated) do last = math.max(last, n) end
            for n = 1, last do
                local key = family .. n
                if not dated[n] and not held[key] and not retired(key) and (not stood or stood[key]) then
                    waiting = waiting - 1
                end
            end
        end
        if waiting > 0 then
            -- A letter that still holds its money or its goods was never collected, whatever list left it out.
            local back = { letters = {}, rows = group.gone }
            for _, c in ipairs(group.letters) do
                if (c.paid or c.clicked or c.goods) and not c.holds then back.letters[#back.letters + 1] = c end
            end
            matched = matched + HELD.matchGroup(back, held, seen, INVOICE_EXPIRY_SLACK_SECONDS)
            for _, c in ipairs(back.letters) do
                if c.holds then HELD.revive(self, c.holds) end
            end
        end
        if matched < #group.letters and #group.rows > 0 then
            local left = { letters = {}, rows = {} }
            for _, c in ipairs(group.letters) do
                if not c.holds then left.letters[#left.letters + 1] = c end
            end
            for _, row in ipairs(group.rows) do
                if not held[row.key] then left.rows[#left.rows + 1] = row end
            end
            HELD.matchGroup(left, held, seen,
                group.letters[1].sale and INVOICE_RECHECK_SECONDS or PURCHASE_RECHECK_SECONDS)
        end
    end
    return dates
end

-- For letters that could not be matched by their dates:
-- 1. a mail takes the lowest known identity of its own bucket that is free and not retired;
-- 2. else one in a neighbouring bucket, since `daysLeft` is coarse, but only one the last sweep
--    held;
-- 3. else it takes the identity it was booked under before the sign-in, whose row goes to the website
--    too, or before the ledger forgot it (a new consent, another sign-in); or it is a new sale and
--    takes the lowest counter never used.
local function resolveInvoiceIdentities(self, pass)
    local held = {}
    for preImage in pairs(pass.preheld or {}) do held[preImage] = true end
    local previous = state.invoicePresent
    local seenCache = {}
    -- A held sweep checks against the journal instead of the ledger.
    local journal = pass.held
    local function seen(preImage)
        local known = seenCache[preImage]
        if known == nil then
            if journal then
                known = journal[preImage] ~= nil
            else
                known = addonAnswer(self, "LedgerObservationSeen", preImage) and true or false
            end
            seenCache[preImage] = known
        end
        return known
    end
    local retiredCache = {}
    local function retired(preImage)
        local mark = state.invoiceRetired[preImage]
        if mark == true then return true end
        local known = retiredCache[preImage]
        if known == nil then
            if journal then
                known = journal[preImage] ~= nil and journal[preImage].g or false
            else
                known = addonAnswer(self, "LedgerObservationRetired", preImage) or false
            end
            retiredCache[preImage] = known
        end
        return known or mark or false
    end
    local function preImageOf(candidate, bucket, occurrence)
        return HELD.family(candidate, bucket) .. tostring(occurrence)
    end
    -- The lowest free identity, up to the first counter never used. That works only while the
    -- ledger forgets such a family as a whole, never a lower counter alone.
    local shownBefore = state.invoiceVisible
    local function firstHoldable(candidate, bucket, needPrevious, dates)
        local recorded = dates[HELD.family(candidate, bucket)]
        for occurrence = 1, MAX_INVOICE_OCCURRENCE do
            local preImage = preImageOf(candidate, bucket, occurrence)
            local used = seen(preImage)
            if not used and not retired(preImage) then return nil end
            local lastHolder = shownBefore and shownBefore[preImage]
            local expiry = recorded and recorded[occurrence]
            local carried = lastHolder and lastHolder.claimed and not candidate.claimed
            if used and not held[preImage] and not retired(preImage)
                and (not needPrevious or previous[preImage])
                and not (carried and (needPrevious
                    or expiry and math.abs(expiry - candidate.epoch) > INVOICE_RECHECK_SECONDS)) then
                return preImage, occurrence
            end
        end
        return nil
    end

    -- An emptied letter whose take has retired its identity was read before that. It is no new sale, and
    -- must not hold the identity of a mail like it.
    local reserved = {}
    local function collected(candidate)
        if not candidate.emptied then return false end
        -- One unspent take can keep only one emptied letter on this list. Settlement needs
        -- the proof itself, so count reservations for this sweep alone.
        for _, reach in ipairs(TAKE_REACH) do
            local i = nearestTake(state.invoiceTakes, candidate, reach, reserved)
            if i then
                local take = state.invoiceTakes[i]
                reserved[take] = true
                candidate.taken = candidate.sale and take.emptied and not take.closing
                -- The click of this visit read the letter with its money still there.
                candidate.clicked = candidate.sale and reach == INVOICE_EXPIRY_SLACK_SECONDS and take.at ~= nil
                    and take.visit == state.visit
                if candidate.clicked and take.generation == addonAnswer(self, "CollectionGeneration")
                    and take.at > (addonAnswer(self, "LedgerCaptureFloor") or 0) then
                    candidate.funding = take
                end
                -- The same empty letter can drift while a funded twin reads the old expiry exactly.
                local key = candidate.sale and take.receipt
                local prior = key and shownBefore and shownBefore[key]
                if prior and prior.emptied and prior.tuple == candidate.tuple and not held[key]
                    and key:sub(1, #pass.prefix) == pass.prefix and seen(key) and not retired(key)
                    and math.abs(prior.epoch - candidate.epoch) <= INVOICE_EXPIRY_SLACK_SECONDS then
                    candidate.holds, candidate.holdsBucket, held[key] = key, prior.bucket, true
                end
                return false
            end
        end
        for _, bucket in ipairs({ candidate.bucket, candidate.bucket - 1, candidate.bucket + 1 }) do
            for occurrence = 1, MAX_INVOICE_OCCURRENCE do
                local preImage = preImageOf(candidate, bucket, occurrence)
                if retired(preImage) then return true end
                if not seen(preImage) then break end
            end
        end
        return false
    end
    local candidates, funded = {}, {}
    for _, candidate in ipairs(pass.candidates) do
        if not collected(candidate) then candidates[#candidates + 1] = candidate end
        if candidate.paid then funded[candidate.tuple] = true end
    end
    -- Keep a receipt for each sale seen to empty before a refill can claim it.
    local spent, owner = {}, {}
    for _, take in ipairs(state.invoiceTakes) do
        local own, off = nil, INVOICE_EXPIRY_SLACK_SECONDS + 1
        local departed = not take.closing and not reserved[take] and funded[take.tuple]
            and not possiblyHidden(take.tuple, take.epoch)
        local recent = take.emptied and take.visit == state.visit
        for preImage, mail in pairs(departed and shownBefore or {}) do
            local far = mail.sale and not held[preImage] and receiptDistance(take, mail, preImage)
            if far and (recent or far < 0) and (far < off or far == off and own and preImage < own) then
                own, off = preImage, far
            end
        end
        if own then held[own], spent[own], owner[take] = true, true, true end
    end
    -- After a reload the first list may hide a letter. Once a complete list has stood, the
    -- identities held over from it include every sale that can still be in this mailbox.
    local whole = state.invoiceWhole and previous
    -- Whether nothing but a list without its letter speaks against this sale.
    local function lost(preImage, expiry)
        local mark = retired(preImage)
        return mark == "lost" or state.left[preImage] or not mark and HELD.sentBefore(expiry, state.invoiceWhole)
    end
    local dates = HELD.matchDated(self, journal, candidates, held, seen, retired, whole, lost)
    -- The same purchase can stand in the open list with a frozen countdown for several buckets.
    if shownBefore and not journal then
        local quiet = #state.invoiceAsked == 0 and #state.invoiceTakes == 0
        for _, c in ipairs(candidates) do
            if c.slot and not c.sale and not c.holds and not c.claimed then
                for key, prior in pairs(shownBefore) do
                    if prior.slot == c.slot and prior.tuple == c.tuple and prior.visit == state.visit
                        and not prior.claimed and not prior.emptied
                        and (quiet and prior.remaining == c.remaining
                            or math.abs(prior.epoch - c.epoch) <= INVOICE_EXPIRY_SLACK_SECONDS)
                        and not held[key] and seen(key) and not retired(key) then
                        c.holds, c.holdsBucket, held[key] = key, prior.bucket, true
                        break
                    end
                end
            end
        end
    end
    for _, claimedTurn in ipairs({ false, true }) do
        for _, candidate in ipairs(candidates) do
            if candidate.claimed == claimedTurn and not candidate.holds then
                local needPrevious = whole and candidate.details.invoiceType == "seller"
                local preImage = firstHoldable(candidate, candidate.bucket, needPrevious, dates)
                if preImage then
                    candidate.holds = preImage
                    candidate.holdsBucket = candidate.bucket
                    held[preImage] = true
                end
            end
        end
        for _, candidate in ipairs(candidates) do
            if candidate.claimed == claimedTurn and not candidate.holds then
                for _, bucket in ipairs({ candidate.bucket - 1, candidate.bucket + 1 }) do
                    local preImage = firstHoldable(candidate, bucket, previous ~= nil, dates)
                    if preImage then
                        candidate.holds = preImage
                        candidate.holdsBucket = bucket
                        held[preImage] = true
                        break
                    end
                end
            end
        end
    end
    local function lowestFree(candidate, bucket)
        local known = dates[HELD.family(candidate, bucket)]
        for occurrence = 1, MAX_INVOICE_OCCURRENCE do
            local preImage = preImageOf(candidate, bucket, occurrence)
            if not (known and known[occurrence]) and not held[preImage]
                and not retired(preImage) and not seen(preImage) then
                return preImage, occurrence
            end
        end
        return nil
    end
    local function identityFor(candidate)
        if candidate.renew then return candidate.holds, candidate.holdsBucket, candidate.renew end
        local own = candidate.bucket
        for _, bucket in ipairs(journal and {} or { own, own - 1, own + 1 }) do
            local preImage, occurrence = lowestFree(candidate, bucket)
            if preImage and addonAnswer(self, "LedgerObservationBefore", preImage) then
                return preImage, bucket, occurrence
            end
        end
        local beside = not journal and bucketBeside(candidate.details.expiryEpoch) or nil
        for _, bucket in ipairs(beside and { own, beside } or {}) do
            local preImage, occurrence = lowestFree(candidate, bucket)
            if preImage and addonAnswer(self, "LedgerObservationForgotten", preImage,
                dates[HELD.family(candidate, bucket)]) then
                return preImage, bucket, occurrence
            end
        end
        local preImage, occurrence = lowestFree(candidate, own)
        return preImage, own, occurrence
    end
    for _, candidate in ipairs(candidates) do
        -- `AHBuy.lua` has booked a claimed one.
        if (not candidate.holds or candidate.renew) and not candidate.claimed then
            local preImage, bucket, occurrence = identityFor(candidate)
            if preImage then
                held[preImage] = true
                candidate.holds = preImage
                candidate.holdsBucket = bucket
                local details = candidate.details
                -- The page can change before the sweep. The click read this invoice with its money still there.
                local take = not candidate.renew and candidate.funding
                if take then
                    -- The game's clock can answer a second less than it did at the click.
                    local at = math.min(take.at, pass.serverNow)
                    if pass.hold then
                        details.m, details.at, details.d = take.money, at, (candidate.epoch - at) / 86400
                    else
                        details.attachedMoneyCopper, details.observedAt = take.money, at
                    end
                end
                details.expiryBucket = bucket
                details.occurrence = occurrence
                details.preImage = preImage
                pass.queued[#pass.queued + 1] = details
            else
                -- Every counter the store accepts is in use, so the mail is refused and counted.
                pass.partial = true
                bumpFault(self, "ledgerInvoiceRefusals")
            end
        end
    end
    local visible = {}
    for _, candidate in ipairs(candidates) do
        if candidate.holds then
            local old = shownBefore and shownBefore[candidate.holds]
            local refill = candidate.details.preImage and (pass.preheld ~= nil or next(spent) ~= nil)
            visible[candidate.holds] = { tuple = candidate.tuple, bucket = candidate.holdsBucket,
                epoch = candidate.epoch, sale = candidate.sale, claimed = candidate.claimed,
                slot = candidate.slot, remaining = candidate.remaining,
                emptied = candidate.emptied, paid = candidate.paid, goods = candidate.goods, visit = state.visit,
                refill = refill or old and old.refill }
        end
    end
    -- A funded header without its invoice can keep one existing receipt, never create one, and none that a proven
    -- take answers for.
    if pass.paidHeaders then
        local available = {}
        for key, prior in pairs(state.invoiceVisible) do
            if prior.paid and not held[key] and key:sub(1, #pass.prefix) == pass.prefix then
                available[#available + 1] = { key = prior.paid.key, epoch = prior.paid.epoch, receipt = key, mail = prior }
            end
        end
        table.sort(available, function(a, b) return a.receipt < b.receipt end)
        for _, take in ipairs(state.invoiceTakes) do
            local at, off = nil, INVOICE_EXPIRY_SLACK_SECONDS + 1
            for n, old in ipairs(owner[take] and {} or available) do
                local far = takeFrom(take, old.mail)
                if far and far < off then at, off = n, far end
            end
            -- The proof of a letter that still stands emptied is for that one.
            for _, mail in pairs(at and visible or {}) do
                if mail.emptied and (takeFrom(take, mail) or math.huge) <= off then at = nil break end
            end
            if at then table.remove(available, at) end
        end
        for _, header in ipairs(pass.paidHeaders) do
            local old = pullLike(header, available)
            if old then
                held[old.receipt], visible[old.receipt] = true, state.invoiceVisible[old.receipt]
                visible[old.receipt].visit = state.visit
            end
        end
    end
    for preImage in pairs(spent) do held[preImage] = nil end
    return held, visible
end

-- A bounded list in memory, and the ledger store's copy, which survives a reload. `lost`: a list only
-- left the letter out.
local function retireInvoice(self, preImage, lost)
    if preImage:sub(1, #HELD.PREFIX) == HELD.PREFIX then
        HELD.markGone(preImage, lost and "lost" or true)
    else
        addonAnswer(self, "RetireLedgerObservation", preImage, lost)
    end
    local known = state.invoiceRetired[preImage]
    state.invoiceRetired[preImage] = lost and known ~= true and "lost" or true
    if known then return end
    local order = state.invoiceRetiredOrder
    order[#order + 1] = preImage
    while #order > MAX_INVOICE_RETIRED do
        local oldest = table.remove(order, 1)
        state.invoiceRetired[oldest] = nil
    end
end

local function commandPending()
    local ns = _G.C_Mail
    return type(ns) == "table" and BBB.PlainValue(BBB.ClientCall(ns.IsCommandPending)) == true
end

-- A take through an unhooked copy needs one departure, the server's answer and the same gold together.
local function unhookedTake(self, signal, value)
    local proof = state.unhooked
    if not proof or not state.mailOpen then return end
    local now = nowSeconds()
    if not proof.at or now - proof.at > 1 then
        proof.at, proof.left, proof.money, proof.success = now, nil, nil, nil
    end
    proof[signal] = value
    local left = proof.left
    if left and proof.success and proof.money == left.money and state.invoiceRetired[left.key] == "lost" then
        retireInvoice(self, left.key)
        state.left[left.key], state.unhooked = nil, { listed = proof.listed }
    end
end

-- Where the client takes an emptied letter off the list before it says anything, a take counts once
-- a mail event finds no command pending: a sweep may run while the next take is on its way.
local function noteAnswered()
    if state.invoiceShows or #state.invoiceAsked == 0 or commandPending() then return end
    for _, ask in ipairs(state.invoiceAsked) do ask.answered = ask.answered or not ask.doubted end
end

-- Takes out of `takes` the one asked of this letter.
local function pullTake(takes, mail, reach)
    local at = nearestTake(takes, mail, reach)
    return at and table.remove(takes, at) or nil
end

local function spendAsked(asks, mail)
    local ask = pullTake(asks, mail, TAKE_REACH[mail.sale and 1 or 2])
    if ask then expectGold(ask) end
    return ask
end

-- An identity that no mail holds any more is retired only after a complete sweep or a take that
-- matches it; otherwise it is carried forward, because retiring one too early books the sale twice.
-- Held and booked identities cannot see each other's mails leave, so each kind settles only its
-- own.
-- A proof whose own letter is neither on the list nor carried on is of one that never had an identity, such as
-- a purchase of our own press, or whose identity a new letter has taken. Kept, it would retire the next like it.
local function dropSpentTakes(visible)
    local function stands(take)
        for _, mail in pairs(visible) do
            local far = takeFrom(take, mail)
            if far and far <= TAKE_REACH[mail.sale and not mail.emptied and 1 or 2] then return true end
        end
        return false
    end
    for i = #state.invoiceTakes, 1, -1 do
        if not stands(state.invoiceTakes[i]) then table.remove(state.invoiceTakes, i) end
    end
    for i = #state.invoiceAsked, 1, -1 do
        local ask = state.invoiceAsked[i]
        if ask.answered and not stands(ask) then
            expectGold(ask)
            table.remove(state.invoiceAsked, i)
        end
    end
end

-- `at`: when the list was read.
local function settleInvoicePresence(self, held, visible, complete, hold, at)
    local previous = state.invoicePresent
    local shown = state.invoiceVisible
    local takes = state.invoiceTakes
    if previous then
        local gone = {}
        for preImage in pairs(previous) do
            if not held[preImage] then
                if (preImage:sub(1, #HELD.PREFIX) == HELD.PREFIX) == (hold == true) then
                    gone[#gone + 1] = preImage
                else
                    held[preImage] = true
                    if shown and shown[preImage] then visible[preImage] = shown[preImage] end
                end
            end
        end
        table.sort(gone)
        local taken = {}
        -- A take is of the nearest letter, among equals of one that was listed emptied. Where the last list showed the
        -- very letter of a sale, it is of no other.
        local function settleTakes(asks, reach, answered)
            for i = #asks, 1, -1 do
                local ask, own, off = asks[i], nil, reach + 1
                local open = shown and (ask.answered or not answered)
                for _, mail in pairs(open and not ask.either and reach > TAKE_REACH[1] and shown or {}) do
                    open = open and not (mail.sale and (takeFrom(ask, mail) or reach) <= TAKE_REACH[1])
                end
                for _, preImage in ipairs(open and gone or {}) do
                    local mail = shown[preImage]
                    local far = mail and not taken[preImage] and receiptDistance(ask, mail, preImage)
                    if far and far < off then own, off = preImage, far end
                end
                if own then
                    taken[own] = true
                    if answered then expectGold(ask) end
                    table.remove(asks, i)
                end
            end
        end
        -- The proof of a letter that still stands emptied is for that one.
        local standing = {}
        noteAnswered()
        for _, reach in ipairs(TAKE_REACH) do
            for preImage, mail in pairs(visible) do
                standing[preImage] = standing[preImage] or mail.emptied and pullTake(takes, mail, reach) or nil
            end
            settleTakes(takes, reach)
            if not state.invoiceShows then settleTakes(state.invoiceAsked, reach, true) end
        end
        for _, take in ipairs(takes) do take.receipt = nil end
        for key, take in pairs(standing) do
            if visible[key].sale then take.receipt = key end
            creditInvoiceTake(take)
        end
        local severalMissing = #gone > 1 and not next(taken)
        for _, preImage in ipairs(gone) do
            if complete or taken[preImage] then
                -- Its take is settled too, and must not retire another once the purse tells of it.
                local mail = not taken[preImage] and shown and shown[preImage]
                local ask = mail and (spendAsked(state.invoiceAsked, mail)
                    or mail.sale and spendAsked(state.invoiceLate, mail))
                -- Where nobody asked for the money or the goods it held, or the server may have refused it, this list
                -- only left it out.
                local kept = mail and (mail.paid or mail.goods) and not (ask and not ask.doubted)
                if mail and mail.paid and (kept or commandPending()) then
                    state.missing[mail.tuple] = state.missing[mail.tuple] or {}
                    state.missing[mail.tuple][mail.epoch] = true
                end
                -- During a run of known takes the list can omit a new sale nobody clicked.
                local lost = kept and (HELD.sentBefore(mail.epoch, at)
                    or mail.visit == state.visit and not ask and (mail.refill or severalMissing or #state.invoiceAsked > 0))
                -- A younger letter counts by what one visit shows: it had listed it before, or does so again.
                if kept and not lost and state.mailOpen
                    and HELD.sentBefore(mail.epoch, at, 2 * INVOICE_EXPIRY_SLACK_SECONDS) then
                    lost, state.left[preImage] = mail.visit == state.visit, true
                end
                retireInvoice(self, preImage, lost)
                if lost and mail.paid and not ask and #gone == 1 and state.unhooked and state.unhooked.single then
                    unhookedTake(self, "left", { key = preImage, money = mail.paid.money })
                end
            else
                held[preImage] = true
                if shown then visible[preImage] = shown[preImage] end
            end
        end
    end
    state.invoicePresent = held
    state.paidAfterClose = nil
    if complete and not hold then state.invoiceWhole = at or true end
    state.invoiceVisible = visible
    dropSpentTakes(visible)
end

-- The oldest go first past the cap, and count as refused: nothing will book them.
local function holdInvoices(self, pass, partial)
    if #pass.queued == 0 then return end
    local store = HELD.store(true)
    if not store then return end
    store.seq = pass.seq
    for _, held in ipairs(pass.queued) do
        held.h, held.q, held.u = held.preImage, pass.seq, partial or nil
        held.preImage, held.expiryBucket, held.occurrence = nil, nil, nil
        store.rows[#store.rows + 1] = held
    end
    while #store.rows > MAX_HELD_INVOICES do
        table.remove(store.rows, 1)
        bumpFault(self, "ledgerInvoiceRefusals")
    end
end

-- After the walk, because an identity depends on the whole sweep. Without a server clock nothing is
-- settled, or the whole inbox would be retired. The client also answers an empty list between
-- `MAIL_SHOW` and the real one, so an empty reading before the visit's first mail waits.
local function flushInvoicePass(self, pass, truncated, listed)
    if not pass.preheld then state.invoiceRead = {} end
    if pass.serverNow then
        local held, visible = resolveInvoiceIdentities(self, pass)
        for _, candidate in ipairs(pass.candidates) do state.invoiceRead[candidate.suffix] = listed end
        local complete = not truncated and not pass.partial and pass.readable
        if state.unhooked then
            state.unhooked.single = complete and state.unhooked.listed == listed + 1
            state.unhooked.listed = complete and listed or nil
        end
        if pass.preheld then
            state.invoicePresent = held
            for key, mail in pairs(visible) do state.invoiceVisible[key] = mail end
        elseif listed == 0 and not state.listRead then
            local first = state.emptyUnsettled
            state.emptyUnsettled = { complete = complete, hold = pass.hold,
                at = first and first.at or nowSeconds() }
        else
            state.emptyUnsettled = nil
            settleInvoicePresence(self, held, visible, complete, pass.hold, pass.serverNow)
        end
    end
    local partial = truncated or pass.partial
    if pass.hold then return holdInvoices(self, pass, partial) end
    for i = 1, #pass.queued do
        local details = pass.queued[i]
        details.inboxTruncated = partial
        local ok, recorded = pcall(self.RecordLedgerObservation, self,
            "sale_invoice_observed", details)
        if ok and recorded then
            bumpFault(self, "ledgerInvoiceRows")
        else
            bumpFault(self, "ledgerInvoiceRefusals")
        end
    end
end

-- Only the clicked replacement is known. A second walk here could spend an unrelated receipt.
function HELD.replacement(invoice, at, listed)
    local pass = openInvoicePass(BBB)
    if not pass or not pass.serverNow or not considerInvoice(BBB, pass, invoice, at) then return end
    pass.preheld = state.invoicePresent
    flushInvoicePass(BBB, pass, true, listed)
end

-- Books the held invoices, each at the time it was read. A row the ledger refused keeps the
-- identity it was given, so that a twin cannot take it at the next try; one it can never take is
-- dropped and counted. Answers how many were booked.
bookHeld = function(self, prefix)
    local store = HELD.store(false)
    if not store or #store.rows == 0 then return 0 end
    local pass = { prefix = prefix, booking = true, readable = true, partial = false,
        candidates = {}, queued = {}, used = {}, preheld = {} }
    local fixed = {}
    for _, held in ipairs(store.rows) do
        if type(held) == "table" and readCount(held.at) and type(held.h) == "string" then
            -- Its identity was made under another upload realm, so make it again. `AHBuy.lua`'s
            -- claims are asked again too, but not its marks: a mail that was given an identity had
            -- no claim, so a mark that fits it belongs to a twin.
            local again = type(held.r) == "string" and held.r:sub(1, #prefix) ~= prefix
            if again then held.r, held.rb, held.ro = nil, nil, nil end
            -- It has an identity, so nothing claimed it; asking again could find the mark a claimed
            -- twin left.
            local unclaimed = type(held.r) == "string"
            local candidate = considerInvoice(self, pass, {
                invoiceType = held.t, itemName = held.n, count = held.c, bid = held.b,
                buyout = held.o, deposit = held.p, consignment = held.x,
                commerceAuction = held.k, sender = held.s, subject = held.j,
                money = held.m, daysLeft = held.d, unclaimed = unclaimed,
                claimsOnly = again or nil }, held.at)
            if candidate then
                candidate.held = held
                candidate.details.observedAt = held.at
                candidate.details.inboxTruncated = held.u == true
                if type(held.r) == "string" and not candidate.claimed then
                    table.remove(pass.candidates)
                    candidate.holds = held.r
                    candidate.details.preImage = held.r
                    candidate.details.expiryBucket = held.rb
                    candidate.details.occurrence = held.ro
                    pass.preheld[held.r] = true
                    fixed[#fixed + 1] = candidate
                end
            end
        end
    end
    local live = state
    state = freshState(live.owner)
    local resolved = pcall(resolveInvoiceIdentities, self, pass)
    state = live
    if not resolved then return 0 end
    for _, candidate in ipairs(fixed) do
        pass.candidates[#pass.candidates + 1] = candidate
        pass.queued[#pass.queued + 1] = candidate.details
    end
    local booked, refused, gone = 0, {}, {}
    for _, details in ipairs(pass.queued) do
        local ok, recorded, why = pcall(self.RecordLedgerObservation, self,
            "sale_invoice_observed", details)
        if ok and recorded then
            booked = booked + 1
            bumpFault(self, "ledgerInvoiceRows")
        else
            bumpFault(self, "ledgerInvoiceRefusals")
            if ok and HELD.FINAL[why] then
                gone[details] = true
            else
                refused[details] = true
            end
        end
    end
    local kept = {}
    local present, shown = state.invoicePresent, state.invoiceVisible
    for _, candidate in ipairs(pass.candidates) do
        local held, real = candidate.held, candidate.holds
        if refused[candidate.details] then
            held.r, held.rb = real, candidate.details.expiryBucket
            held.ro = candidate.details.occurrence
            kept[#kept + 1] = held
        elseif held and real and not gone[candidate.details] then
            if held.g then
                retireInvoice(self, real, held.g == "lost")
                state.left[real] = state.left[held.h]
            else
                if present and present[held.h] then present[held.h], present[real] = nil, true end
                if shown and shown[held.h] then shown[real], shown[held.h] = shown[held.h], nil end
            end
        end
    end
    store.rows = kept
    return booked
end

-- The balance and the mail's gold go into the gold history together, so that the graph and the
-- roster agree.
local function writeMailGold(self, entry, copper, stamp, truncated)
    entry.mailGold = copper
    entry.mailGoldAt = stamp
    entry.mailGoldTruncated = truncated
    if self.RecordGoldSample then self:RecordGoldSample(entry.gold, entry.mailGoldAt, entry.mailGold, entry.mailGoldTruncated) end
end

--- Whether an answer that the client may have given too early has stood for `seconds`. `first.at` keeps when it came
--- first; the caller clears it for another visit and for a better answer. `look` is called once the time is over.
function BBB.AnswerStands(first, seconds, look)
    local now = nowSeconds()
    if first.at == nil then
        first.at = now
        BBB.ClientAfter(seconds, function()
            if first.at ~= now then return end
            -- The timer's word stands, however the clock rounds.
            first.at = -math.huge
            look()
        end)
    end
    return now - first.at >= seconds
end

-- Until a visit's list is there the client may answer an empty one. `Bought.lua` waits as long.
local EMPTY_LIST_SECONDS = 3

--- Whether the empty list of a visit that has shown no letter yet is the mailbox's own by now.
function BBB.InboxStandsEmpty(first, look)
    return BBB.AnswerStands(first, EMPTY_LIST_SECONDS, look)
end

-- The invoices wait longer, or for the visit's end: a mail believed gone too early is booked twice.
local EMPTY_READING_HOLD_SECONDS = 30

local function settleEmptyReading(self)
    local empty = state.emptyUnsettled
    state.emptyUnsettled = nil
    if not empty then return end
    -- A visit can end before its list came, and then the empty answer is no evidence beside a take's own.
    local stood = nowSeconds() - (empty.at or math.huge) >= EMPTY_READING_HOLD_SECONDS
    -- One that stood is still the weakest list there is: it says nothing of when a letter was sent.
    settleInvoicePresence(self, {}, {}, empty.complete and stood, empty.hold, math.huge)
end

-- Whether the game deletes this letter when it runs out instead of sending it back. Asked once a
-- visit for letters alike, because a sweep follows every take.
local function deletedAtEnd(i, letter)
    local from = BBB.PlainValue(letter.sender)
    local kind = type(from) == "string" and from .. (letter.returned and "\1r" or "\1-")
        .. (letter.canReply and "y" or "-") .. (letter.isGM and "g" or "-") or nil
    local asked = state.deletes or {}
    state.deletes = asked
    if kind ~= nil and asked[kind] ~= nil then return asked[kind] end
    local answer = BBB.PlainValue(BBB.ClientCall(_G.InboxItemCanDelete, i))
    if kind ~= nil and answer ~= nil then asked[kind] = answer == true end
    return answer == true
end

-- `taken`: the header that the hook of a take has just read.
local function headerOf(index, taken)
    if taken and taken.index == index then return unpack(taken, 1, 16) end
    return BBB.InboxHeader(index)
end

-- An inbox the client cannot read answers 0 mails, just like an empty one, so nothing is written
-- until the reading can be trusted. `atClose` marks the last sweep as the mailbox closes.
local function sweepInbox(self, atClose, taken)
    -- How many mails the client holds, and how many the character has.
    local ok, rawNum, rawTotal = BBB.ClientCallAll(_G.GetInboxNumItems)
    if not ok then return end
    local n = readCount(rawNum)
    if not n then return end
    if atClose and n == 0 then rawTotal = state.emptied or rawTotal end
    -- No total is no sign of missing mails.
    local total = readCount(rawTotal) or n
    -- A zero from a mailbox that is not open is not an empty mailbox.
    if n == 0 and not state.mailOpen then return end
    -- Gate two, close-path only: at MAIL_CLOSED a shut inbox and one emptied inside the
    -- throttle window look alike, unless the open inbox said so as this sweep was put off.
    -- Refusing costs a self-healing staleness; installing would zero a real mailbox.
    if atClose and n == 0 and not state.emptied then return end
    if state.answer == nil and state.mailOpen then addonAnswer(self, "MailHistoryListed", n, total) end

    local cap = math.max(0, BBB.StoredBound(BBB.MAIL_MAX_MAILS, 100))
    local walk = math.min(n, cap)

    -- A late payment can precede this visit's first empty reply.
    local waited = state.emptyUnsettled
    if n > 0 and waited and (state.paidAfterClose
        or nowSeconds() - (waited.at or math.huge) >= EMPTY_READING_HOLD_SECONDS) then
        settleEmptyReading(self)
    end

    -- After the cheap refusals, so that a sweep that reads nothing makes no more client calls.
    local invoices = openInvoicePass(self)
    local attachments = openAttachmentPass()

    local copper = 0
    local read, refused = 0, 0
    local letters = {}
    local looked = invoices and (taken or #state.invoiceAsked > 0) and identityClock()
    if looked then HELD.followReach(total) end
    local stood, stands = {}, {}
    -- When a letter runs out, for `MailNotices.lua` and `MailOnWay.lua` (Retail and WoW Forever).
    local dated = type(self.MailEndsObserveInbox) == "function" and self:ServerNow() or nil
    for i = 1, walk do
        -- packageIcon, stationeryIcon, sender, subject, money, CODAmount, daysLeft, itemCount,
        -- wasRead, wasReturned, textCreated, canReply, isGM
        local headerOk, silent, _, _, rawSender, rawSubject, rawMoney, rawCod, rawDaysLeft,
            rawItemCount, _, rawWasReturned, _, rawCanReply, rawIsGM, hiddenDate = headerOf(i, taken)
        -- A sum left out counts as none here, though no client is known to leave one out. One that is present
        -- but invalid is a refusal.
        local money = (rawMoney == nil) and 0 or readCopper(rawMoney)
        local cod = (rawCod == nil) and 0 or readCopper(rawCod)
        -- `headerOk and money and cod` would be a number, not a boolean.
        local answered = headerOk and not silent and money ~= nil and cod ~= nil
        -- Only a header that answered something lets a missing count mean "nothing attached".
        local spoke = rawSender ~= nil or rawSubject ~= nil or rawMoney ~= nil or rawCod ~= nil
            or rawDaysLeft ~= nil
        local letter = nil
        if answered then
            letter = { index = i, sender = rawSender, subject = rawSubject, money = money,
                cod = cod, count = readCount(rawItemCount) or 0,
                returned = rawWasReturned == true, canReply = rawCanReply == true,
                isGM = rawIsGM == true, items = attachments and {} or nil }
            letters[#letters + 1] = letter
            local days = dated and tonumber(BBB.PlainValue(rawDaysLeft))
            if days and days == days and days >= 0 and days < 1000 then
                letter.ends = math.floor(dated + days * 86400)
                letter.lost = cod == 0 and (money > 0 or letter.count > 0) and deletedAtEnd(i, letter)
            elseif invoices and invoices.serverNow then
                letter.ends = invoiceExpiry(invoices.serverNow, BBB.PlainValue(rawDaysLeft))
            end
        end
        if answered and looked and i <= state.invoiceReach then
            local empty = emptiedLetter(looked, rawSender, rawSubject, money, rawDaysLeft, rawItemCount)
            if empty then empty.index, stood[#stood + 1] = i, empty end
        end
        if answered and invoices and #state.invoiceAsked == 0 and money == 0 and letter.count == 0 then
            stands[headerKey(rawSender, rawSubject) or ""] = { at = i, below = n - i }
        end
        if not answered then
            refused = refused + 1
            if silent and attachments then observeAttachments(attachments, i, nil, { items = {} }, true, false) end
        elseif cod > 0 then
            -- A cash-on-delivery mail is not the player's until paid, so its gold and items do not
            -- count.
            read = read + 1
            if attachments then observeAttachments(attachments, i, rawItemCount, letter, false, spoke) end
        else
            read = read + 1
            copper = copper + money
            if attachments then observeAttachments(attachments, i, rawItemCount, letter, true, spoke) end
        end
        -- Cash-on-delivery mails too: the sale happened either way.
        if invoices and hiddenDate then
            invoices.partial = true
        elseif answered and invoices then
            observeInvoice(self, invoices, i, rawSender, rawSubject,
                -- Absent, not 0, so that a ledger row can tell "never said" from no money.
                rawMoney ~= nil and money or nil,
                rawDaysLeft, rawItemCount, rawWasReturned)
        end
    end

    -- The client holds only part of a very full inbox, so the sum may miss mails.
    local truncated = n < total or walk < n or refused > 0

    -- Before the checks below, which guard the gold: an invoice left unread here may be lost for
    -- good.
    if invoices and #state.invoiceAsked == 0 then state.invoiceStands = stands end
    if looked then proveInvoiceTakes(stood, truncated, total) end
    if state.answer == true then addonAnswer(self, "MailHistoryAnswered", letters) end
    if taken then taken.looked = looked end
    if invoices then
        for _, take in ipairs(state.invoiceTakes) do
            if take.closing and total < take.closing then take.closing = nil end
        end
        flushInvoicePass(self, invoices, truncated, n)
    end
    if n > 0 then state.listRead, state.empty.at, state.emptyUnsettled = true, nil, nil end
    local visit = state
    local early = n == 0 and not visit.listRead and not BBB.InboxStandsEmpty(visit.empty, function()
        if state == visit and visit.mailOpen then sweepInbox(self) end
    end)

    -- Only a walk over every mail the client holds may tell the history that a letter left. An early
    -- empty list goes to the history, which loses nothing by it, and to `Bought.lua`, which waits itself.
    local whole = refused == 0 and walk == n and state.mailOpen
    if whole then
        addonAnswer(self, "MailHistoryObserveInbox", letters, readCount(rawTotal))
        if not early then addonAnswer(self, "MailEndsObserveInbox", letters) end
        addonAnswer(self, "MailOnWayReturned", letters)
        if not early then addonAnswer(self, "GoldSourcesObserveInbox", letters, readCount(rawTotal)) end
        addonAnswer(self, "BoughtObserveInbox", letters, readCount(rawTotal))
    end
    -- Looked at again once it has stood, so no sweep is owed.
    if early then
        state.rescanArmed = false
        return
    end

    -- The mailbox answered but no mail did, so the stored readings are the better ones.
    if n > 0 and read == 0 then return end
    -- A sum past the limit refuses only the gold.
    local writeGold = copper < MAX_COPPER
    local writeItems = attachments ~= nil and fullCollection(self)
    if not writeGold and not writeItems then return end

    -- Every check comes before this call, which stamps the record: leaving after it would date an
    -- old record as new.
    local entry = self:EnsureCharacterEntry(true)
    if not entry then
        -- No gold tier here. A sweep that ran its invoice pass has done all it can.
        if invoices then state.rescanArmed = false end
        -- With no upload realm the visit still goes into the gold history, which stays on this
        -- computer.
        if writeGold and not addonAnswer(self, "GetUploadRealmName") then
            addonAnswer(self, "RecordUnkeyedGoldVisit", copper, truncated)
        end
        return
    end
    -- The mail's age is its own, since it can only be read at a mailbox. nil, never 0, without a
    -- clock.
    local stamp = self:ServerNow()
    if writeGold then
        writeMailGold(self, entry, copper, stamp, truncated)
        state.goldReadAt, state.goldReadWhole = nowSeconds(), whole
    end
    if writeItems then
        local previous = entry.mail
        -- Replaced whole, so that a mail taken since no longer counts.
        entry.mail = {
            at = stamp,
            truncated = truncated or attachments.partial,
            items = attachmentRows(attachments),
        }
        -- The open Dashboard values this record and must be told, but only of a real change, or it
        -- would repaint without cause.
        if not sameMailItems(previous, entry.mail)
            and type(self.NotifyDashboardItems) == "function" then
            pcall(self.NotifyDashboardItems, self)
        end
    end

    -- After the write, since `Locations.lua` reads what was just stored.
    if writeItems and type(self.OnLocationsMailbox) == "function" then
        pcall(self.OnLocationsMailbox, self)
    end

    -- Only here: a sweep that stored nothing must leave the next one owed.
    state.rescanArmed = false
end

-- The first update of a burst is read at once and the rest arm one timer. `OnMailClosed` runs a
-- sweep still owed, or gold just taken could be missing from both the purse's and the mail's
-- figure.
local function rescanInboxThrottled(self)
    noteAnswered()
    -- Never 0, which would remove the throttle.
    local throttle = math.max(0, BBB.StoredBound(BBB.MAIL_RESCAN_THROTTLE, 0.5))
    local last = state.rescanAt
    -- Until the visit has shown a letter each update may be the list, and an empty one costs nothing.
    if not last or not state.listRead or (nowSeconds() - last) >= throttle then
        state.rescanAt = nowSeconds()
        sweepInbox(self)
        return
    end
    local listed, total = inboxCounts()
    if state.answer == nil then addonAnswer(self, "MailHistoryListed", listed, total) end
    local serverNow, letters = #state.invoiceAsked > 0 and identityClock(), nil
    if serverNow then
        HELD.followReach(total or listed)
        local stood, cut, held
        stood, cut, held, letters = readEmptied(serverNow, listed, total)
        proveInvoiceTakes(stood, cut, held)
    end
    if state.answer == true then addonAnswer(self, "MailHistoryAnswered", letters or {}) end
    -- What the open inbox says now, for a close before the sweep that is owed.
    state.emptied = state.listRead and listed == 0 and (total or 0)
    if state.rescanArmed then return end
    state.rescanArmed = true
    -- Another character replaces `state`, so the callback checks that it is still the one it was
    -- armed on.
    local armedState = state
    -- Stays set even if the timer was not taken: the sweep at the close depends on it.
    BBB.ClientAfter(throttle, function()
        if state ~= armedState or not state.rescanArmed then return end
        if not state.mailOpen then
            state.rescanArmed = false
            return
        end
        state.rescanAt = nowSeconds()
        sweepInbox(self)
    end)
end

readBeforeTake = function(taken)
    if BBB.LEDGER_ENABLED == false then return end
    state.rescanAt = nowSeconds()
    sweepInbox(BBB, false, taken)
end

-- ── The observer's wiring ───────────────────────────────────────────────────
-- A frame of our own, because AceEvent keeps one callback per addon and event. `MAIL_SUCCESS` and
-- `CLOSE_INBOX_ITEM` are heard because `MAIL_INBOX_UPDATE` can be late after a take, a return or a
-- delete.
local MAILBOX_EVENTS = {
    { event = "PLAYER_ENTERING_WORLD", method = "OnMailEnteringWorld" },
    { event = "MAIL_SHOW", method = "OnMailShow" },
    { event = "MAIL_CLOSED", method = "OnMailClosed" },
    { event = "MAIL_INBOX_UPDATE", method = "OnMailInboxUpdate" },
    { event = "MAIL_SUCCESS", method = "OnMailInboxChanged" },
    { event = "CLOSE_INBOX_ITEM", method = "OnMailInboxChanged" },
    { event = "MAIL_FAILED", method = "OnMailFailed" },
    { event = "PLAYER_MONEY", method = "OnMailMoney" },
}
local MAILBOX_METHOD = {}
for _, row in ipairs(MAILBOX_EVENTS) do MAILBOX_METHOD[row.event] = row.method end

local mailboxFrame = nil
local mailboxOwner = nil
local mailboxFaults = {}

-- Contained and reported once per event: a raise here would reach Blizzard's mail window.
local function reportMailboxFault(owner, event, method, err)
    local faults = type(owner._eventListenerFaults) == "table"
        and owner._eventListenerFaults or mailboxFaults
    local faultKey = event .. "/" .. method
    if type(BBB.NoteFault) == "function" then BBB.NoteFault("event", err, faultKey) end
    if faults[faultKey] then return end
    faults[faultKey] = true
    if type(owner.Print) ~= "function" or type(BBB.FormatLabel) ~= "function"
        or type(BBB.LocaleLabel) ~= "function" then
        return
    end
    pcall(function()
        owner:Print(BBB.FormatLabel("CMD_FAULT_LISTENER", "%s listener %s failed: %s",
            event, method, tostring(err))
            .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                " — please report it at bootybaybroker.com."))
    end)
end

local function dispatchMailboxEvent(_, event, ...)
    local owner = mailboxOwner
    local method = MAILBOX_METHOD[event]
    if type(owner) ~= "table" or not method then return end
    local handler = owner[method]
    if type(handler) ~= "function" then return end
    local ok, err = pcall(handler, owner, event, ...)
    if not ok then reportMailboxFault(owner, event, method, err) end
end

-- `mailOpen` is reset only when the frame is made: a later call must not close a mailbox the player
-- has open.
local function wireMailbox(self)
    if mailboxFrame == nil then
        local create = _G.CreateFrame
        if type(create) ~= "function" then return false end
        local ok, frame = pcall(create, "Frame")
        if not ok or type(frame) ~= "table" then return false end
        mailboxFrame = frame
        state.mailOpen = false
    end
    local frame = mailboxFrame
    if type(frame.SetScript) ~= "function" or type(frame.RegisterEvent) ~= "function" then
        return false
    end
    mailboxOwner = self
    pcall(frame.SetScript, frame, "OnEvent", dispatchMailboxEvent)
    for _, row in ipairs(MAILBOX_EVENTS) do
        pcall(frame.RegisterEvent, frame, row.event)
    end
    return true
end

-- For the gold; whether it may be written is checked at each write.
function BBB:InitMail()
    return wireMailbox(self)
end

-- For the ledger, which records on this computer without consent, so it must not wait for another
-- feature's.
function BBB:InitMailInvoices()
    hookInvoiceTakes()
    return wireMailbox(self)
end

-- Entering the world proves that the mailbox is shut.
function BBB:OnMailEnteringWorld()
    claimStateFor(self:GetCharacterKey())
    settleEmptyReading(self)
    state.mailOpen = false
    state.inboxVouched = false
    state.listRead = false
    state.invoiceAsked, state.invoiceEmptied, state.invoiceReach, state.invoiceLate = {}, {}, 0, {}
    state.invoiceStands, state.invoiceGone, state.reachTotal = {}, {}, nil
end

function BBB:OnMailShow()
    claimStateFor(self:GetCharacterKey())
    state.mailOpen, state.visit, state.left, state.missing = true, state.visit + 1, {}, {}
    state.unhooked = #lateTakes() == 0 and {} or nil
    state.lateEmpty = nil
    state.purse = readCopper(BBB.ClientCall(_G.GetMoney))
    if #state.invoiceLate == 0 then state.untold = 0 end
    -- `MAIL_SHOW` is only the request, which Blizzard's own window makes; `MAIL_INBOX_UPDATE` is
    -- the answer.
    state.inboxVouched = false
    state.listRead = false
    state.empty.at = nil
    state.rescanAt = nil
    state.deletes = nil
    -- No sweep here: the inbox reads 0 mails until the answer comes, and that zero would be
    -- believed.
end

function BBB:OnMailInboxUpdate()
    -- New mail fires this away from a mailbox too, where the inbox does not answer.
    if not state.mailOpen then return end
    claimStateFor(self:GetCharacterKey())
    if not state.mailOpen then return end
    state.inboxVouched = true
    rescanInboxThrottled(self)
end

-- A refusal does not name its take. One that a second click on a paid letter had to get puts no other letter in
-- doubt. Else none that waits counts without its proof any more.
function BBB:OnMailFailed(_, itemID)
    state.unhooked = nil
    local click = (readCount(itemID) or 0) == 0 and addonAnswer(self, "MailHistoryRefused") or nil
    if click then
        for _, asks in ipairs({ state.invoiceAsked, state.invoiceLate }) do
            for _, ask in ipairs(asks) do
                for i, made in ipairs(ask.made) do
                    if made == click then
                        table.remove(ask.made, i)
                        ask.doubted, ask.refused = #ask.made == 0, #ask.made == 0
                        break
                    end
                end
            end
        end
        return
    end
    local waiting = state.invoiceAsked
    if #waiting == 0 and not state.lateAnswer then waiting = lateTakes() end
    if #waiting == 1 and (readCount(itemID) or 0) == 0 then
        local ask = waiting[1]
        ask.failures = (ask.failures or 0) + 1
        if ask.failures >= (ask.clicks or 1) and not commandPending() then ask.refused = true end
    end
    for _, asks in ipairs({ state.invoiceAsked, state.invoiceLate }) do
        for _, ask in ipairs(asks) do ask.doubted = true end
    end
end

function BBB:OnMailMoney()
    local was, now = state.purse, readCopper(BBB.ClientCall(_G.GetMoney))
    state.purse = now
    if not was or not now or now <= was then return end
    local told = math.min(now - was, state.untold)
    state.untold = state.untold - told
    local rise = now - was - told
    if rise == 0 then return end
    unhookedTake(self, "money", rise)
    -- For a few seconds past the close, in the next visit too.
    local late, asked = lateTakes(), 0
    for _, asks in ipairs({ late, state.invoiceAsked }) do
        for _, ask in ipairs(asks) do
            if ask.money == rise then asked = asked + 1 break end
        end
    end
    -- Takes of two visits for the same gold: it names neither.
    if asked == 2 then return end
    -- An unrelated payment can arrive while the take is still waiting on the server.
    local answered = state.lateAnswer
    state.lateAnswer = nil
    local pending = #late > 0 and not answered and commandPending()
    for i = #late, 1, -1 do
        if late[i].refused or pending and not late[i].answered then table.remove(late, i) end
    end
    if #late > 0 and proveByGold(late, rise) then
        local waiting = {}
        for _, ask in ipairs(state.invoiceLate) do if not ask.paid then waiting[#waiting + 1] = ask end end
        state.invoiceLate, state.paidAfterClose = waiting, true
        if answered and state.lateEmpty then state.emptyUnsettled, state.lateEmpty = state.lateEmpty, nil end
        settleEmptyReading(self)
    elseif state.mailOpen and proveSighted(rise) then
        rescanInboxThrottled(self)
    elseif state.mailOpen then
        -- It can come before the list that shows whose it is, and is hardly that of a take in doubt.
        for turn = 1, 2 do
            for _, ask in ipairs(state.invoiceAsked) do
                if ask.money == rise and not ask.brought and (turn == 2 or not ask.doubted) then
                    ask.brought = true
                    return
                end
            end
        end
    end
end

-- A take, return or delete changed the inbox.
function BBB:OnMailInboxChanged(event, index)
    claimStateFor(self:GetCharacterKey())
    if event == "MAIL_SUCCESS" and #state.invoiceLate > 0 and #state.invoiceAsked == 0 then
        state.lateAnswer = true
    end
    if not (state.mailOpen and state.inboxVouched) then return end
    -- What the event says of a take: that one was granted, or which letter the client closes.
    if event == "CLOSE_INBOX_ITEM" then state.answer = readCount(index) else state.answer = event == "MAIL_SUCCESS" end
    if state.answer == true then
        for _, take in ipairs(state.invoiceTakes) do take.closing = nil end
        unhookedTake(self, "success", true)
    end
    rescanInboxThrottled(self)
    state.answer = nil
end

function BBB:OnMailClosed()
    -- First, so that a close never writes one character's mail into another's record.
    claimStateFor(self:GetCharacterKey())
    -- Before `mailOpen` drops, while the inbox may still answer.
    if state.rescanArmed and state.mailOpen then sweepInbox(self, true) end
    -- A prior take's payment and even its answer can follow this close.
    state.lateEmpty = #state.invoiceLate > 0 and state.emptyUnsettled
    settleEmptyReading(self)
    -- An empty visit in between leaves the takes of the one before it waiting.
    if #state.invoiceAsked > 0 then
        state.lateAnswer = nil
        local late = lateTakes()
        for _, ask in ipairs(state.invoiceAsked) do
            ask.shut, late[#late + 1] = nowSeconds(), ask
        end
        state.invoiceLate = late
    end
    state.invoiceAsked, state.invoiceEmptied, state.invoiceStands, state.invoiceReach = {}, {}, {}, 0
    state.invoiceGone, state.reachTotal = {}, nil
    addonAnswer(self, "MailHistoryClosed")
    state.rescanArmed = false
    state.mailOpen = false
    state.inboxVouched = false
    state.listRead = false
end

--- For a take no sweep saw: `copper` reached the purse at `at` (`GetTime`) after the mailbox
--- closed, so it is taken off the stored mail gold. `listed`: an earlier sweep had listed the
--- letter. A gold reading newer than `at` still counts the copper only if `listed` is true and that
--- reading's sweep was read whole; otherwise nothing is taken off. Answers whether the figure
--- changed.
function BBB:MailGoldLeft(copper, at, listed)
    claimStateFor(self:GetCharacterKey())
    local gold, moved, readAt = readCopper(copper), tonumber(at), state.goldReadAt
    if not gold or gold <= 0 or not moved or not readAt then return false end
    if moved < readAt and not (state.goldReadWhole and listed) then return false end
    local entry = self:EnsureCharacterEntry(true)
    local stored = entry and readCopper(entry.mailGold)
    if not stored then return false end
    writeMailGold(self, entry, math.max(0, stored - gold), self:ServerNow(), entry.mailGoldTruncated)
    return true
end

function BBB:CaptureMailGold()
    claimStateFor(self:GetCharacterKey())
    sweepInbox(self)
end

--- For login and the moment the realm becomes known; a sweep with a realm books them first itself.
--- Answers how many rows it booked.
function BBB:BookHeldInvoices()
    if BBB.LEDGER_ENABLED == false or type(self.RecordLedgerObservation) ~= "function"
        or type(self.LedgerObservationSeen) ~= "function" then
        return 0
    end
    local prefix = keyedPrefix(self)
    if not prefix then return 0 end
    return bookHeld(self, prefix)
end

--- How many wait, whether a purchase is among them, and whether they wait for the realm or the faction. A full
--- ledger holds them too.
function BBB:HeldInvoiceCount()
    local store = HELD.store(false)
    if not store then return 0, false, false end
    local buyer = false
    for _, held in ipairs(store.rows) do
        if type(held) == "table" and held.t == "buyer" then buyer = true end
    end
    return #store.rows, buyer, not addonAnswer(self, "GetUploadRealmName") or HELD.noFaction(self)
end

-- Counts for the Ledger's footer and `/bbb probe`; nothing here may name a sum or another player.
-- `api` is "unread" before the first sweep.
function BBB:MailInvoiceState()
    return {
        api = type(self.ledgerInvoiceApi) == "string" and self.ledgerInvoiceApi or "unread",
        arityFaults = faultCount(self.ledgerInvoiceArityFaults),
        tempInvoicesSeen = faultCount(self.ledgerTempInvoicesSeen),
        unkeyableNoServerClock = faultCount(self.ledgerUnkeyableObservations),
        returnsUnreconciled = faultCount(self.ledgerReturnsUnreconciled),
        rows = faultCount(self.ledgerInvoiceRows),
        refused = faultCount(self.ledgerInvoiceRefusals),
    }
end
