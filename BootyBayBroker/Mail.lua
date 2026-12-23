-- Mail.lua — reads this character's mailbox while it is open: the copper waiting in it
-- (`mailGold`), the items attached to it (`entry.mail`, local, never uploaded), and the
-- auction-house INVOICES it carries, which the walk files into the ledger as a passenger
-- (one extra client call per mail, inside the same throttled sweep and registration).
--
-- Invariants a later edit must keep:
--   * CONSENT AT THE WRITE: mail gold is gold (EnsureCharacterEntry(true), the local
--     tier's identity + gold + stamp); mail items are inventory and need the full
--     characters grant; invoice capture is local and unconsented (Ledger.lua's rule),
--     so BBB:InitMailInvoices wires the walk with no consent at all.
--   * IDENTITY IS FROZEN HERE AND HASHED NOWHERE: the pre-image is joined, stored, and
--     hashed by the helper; a stored bucket is never recomputed, and a row is emitted
--     only when GetServerTime itself answered.
--   * PRIVACY: on any uploaded row, sender and subject live only inside the pre-image,
--     and only for buyer/seller invoices, whose sender is the auction house. The walk
--     hands each letter's sender and subject to MailHistory.lua, whose record of a
--     letter the player opened stays in the character's own file and is never uploaded.
--     The invoice's counterparty name, the body and the delay cells are stored nowhere
--     (test_mail_invoices asserts it).
--   * A PRIVATE FRAME, never AceEvent, which binds one callback per (addon, event).
-- The machinery mirrors Inventory.lua's bank: a `mailOpen` belief, a leading-edge
-- throttle, a close-time flush, and trust gates so a read of nothing erases nothing.
-- Ledger.lua owns admission; this file decides WHEN a row exists and its identity.

local _, BBB = ...

-- Smallest gap between two full inbox sweeps while the mailbox is open: collecting a full
-- inbox fires MAIL_INBOX_UPDATE once per mail.
BBB.MAIL_RESCAN_THROTTLE = BBB.MAIL_RESCAN_THROTTLE or 0.5 -- seconds

-- Mails one sweep walks: the largest inbox a client holds (50 legacy, 100 on the modern
-- engine). A healthy client never reaches it; it bounds a `for` over a live client read.
BBB.MAIL_MAX_MAILS = BBB.MAIL_MAX_MAILS or 100

-- Distinct items one character's mailbox reading keeps (one row per item id); past it
-- the reading keeps the first items it met and says `truncated`. Billed per character in
-- the SavedVariables budget.
BBB.MAIL_ITEMS_MAX = BBB.MAIL_ITEMS_MAX or 500

-- The wire's Copper ceiling: a sum at or past 2^53 is a value no reader accepts, and
-- storing it would silently destroy the last known good one.
local MAX_COPPER = 2 ^ 53

-- ── The invoice pass's own constants ────────────────────────────────────────
--
-- File-local: AppData.lua loads after this file and could move a constant published on
-- BBB, and each of these decides what an observation's IDENTITY is.

-- The tail GetInboxInvoiceInfo answers with. A drifted tuple would put a deposit where a
-- quantity belongs, so any other arity is refused. Probe.lua pins the same number.
local INVOICE_ARITY = 12

-- The identity's vocabulary, reproduced byte for byte by support/ledger_vectors.lua and
-- the helper. `\30` (record separator), never `|`: item links and subjects carry pipes.
-- An absent consignment joins as "nil".
local INVOICE_SEPARATOR = "\30"
local INVOICE_ABSENT_COMPONENT = "nil"
local INVOICE_BUCKET_SECONDS = 300

-- The two localized strings that reach the key, bounded so a garbage answer costs a
-- bounded string. Generous: the store's 256 UTF-16-unit ceiling is the binding one.
local MAX_INVOICE_TEXT_BYTES = 1024

-- The item name's cheap guard. A longer name is DROPPED, not fatal: the server resolves
-- the item, and losing the name is smaller than losing the money.
local MAX_INVOICE_ITEM_NAME_BYTES = 256

-- What the invoice reader answered, as a closed set: each is a distinct client fact.
local INVOICE_ABSENT = "absent"           -- no such global
local INVOICE_NOT_CALLABLE = "not_callable"
local INVOICE_RAISED = "raised"           -- the call threw
local INVOICE_ARITY_FAULT = "arity"       -- it answered, with a tail that is not twelve
local INVOICE_NONE = "no_invoice"         -- it answered nil: an ordinary mail, not a fault

-- Counted and never booked: a temp invoice now and the real one an hour later would be
-- two rows for one sale.
local INVOICE_TEMP = "seller_temp_invoice"

-- The highest occurrence ordinal Ledger.lua's invoice cells admit.
local MAX_INVOICE_OCCURRENCE = 64

-- Retired identities one session remembers in RAM; the ledger store keeps a bounded copy
-- across a reload.
local MAX_INVOICE_RETIRED = 256

-- ── Invoices held for want of a realm ───────────────────────────────────────
--
-- Retail and WoW Forever: a sweep that cannot name an upload realm (a realm only known,
-- recalled or disputed counts as none) still reads every invoice, matches identities among
-- the mails it holds, and keeps each new one's cells with its sweep's server clock and walk
-- order in the character file, so a mail taken meanwhile does not take its sale with it.
-- They are booked through the same writer, each at its own time, once the upload realm is
-- named (bookHeld).
local HELD = {
    KEY = "heldInvoices",
    SHAPE = 1,
    -- What a held identity starts with: a control byte no realm key starts with.
    PREFIX = "\031held" .. INVOICE_SEPARATOR,
}
local MAX_HELD_INVOICES = 200
-- A sender or subject longer than this could never fit a stored pre-image.
local MAX_HELD_TEXT_BYTES = 256
-- The ledger's refusals no later booking turns: the row leaves the journal, counted.
HELD.FINAL = { unsupported_kind = true, invalid_basis = true, invalid_details = true }

-- The character this file is, through the addon's own reader, or nil.
function HELD.live()
    if type(BBB.GetPlayerName) ~= "function" then return nil end
    local ok, name = pcall(BBB.GetPlayerName, BBB)
    if not (ok and type(name) == "string" and name ~= "" and #name <= MAX_HELD_TEXT_BYTES) then
        return nil
    end
    return name
end

-- How the journal's stamp stands to the live character (BBB.KeptStanding's words).
function HELD.standing(store, live)
    if type(BBB.KeptStanding) == "function" then
        local ok, standing = pcall(BBB.KeptStanding, store.owner, live)
        if ok then return standing end
    end
    if store.owner == nil then return "none" end
    return store.owner == live and "mine" or "foreign"
end

-- The journal, or nil; created on first need. It is one character's, by its name alone. A
-- character file copied to a character of another name brings its journal, which is never
-- booked there, and a sweep that holds starts that character's own in its place. One stamped
-- with no character is taken by the first that opens it. While the name is unreadable it is
-- neither opened nor replaced.
function HELD.store(create)
    local makeDb = BBB.CharacterDb
    if type(makeDb) ~= "function" then return nil end
    local live = HELD.live()
    if not live then return nil end
    local db = makeDb(create)
    if type(db) ~= "table" then return nil end
    local store = db[HELD.KEY]
    if type(store) == "table" and HELD.standing(store, live) == "foreign" then
        if not create then return nil end
        store = nil
    end
    if store == nil and create then
        store = { v = HELD.SHAPE, owner = live, seq = 0, dropped = 0, rows = {} }
        db[HELD.KEY] = store
    end
    if type(store) ~= "table" or store.v ~= HELD.SHAPE or type(store.rows) ~= "table" then
        return nil
    end
    if store.owner == nil then store.owner = live end
    return store
end

-- A held mail a later held sweep saw leave: its booking retires it.
function HELD.markGone(preImage)
    local store = HELD.store(false)
    for _, row in ipairs(store and store.rows or {}) do
        if type(row) == "table" and row.h == preImage then row.g = true end
    end
end

-- Assigned below the invoice pass, which it books through.
local bookHeld

-- Monotonic seconds: GetTime, then time, then 0, each called only if it is a function and
-- trusted only if it answers a number.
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

-- ALL character-scoped RAM state, in ONE table so claimStateFor resets it as a set.
--   mailOpen       — the mailbox is open, so the inbox is readable. A belief only
--                    MAIL_CLOSED and PLAYER_ENTERING_WORLD retract
--   inboxVouched   — a MAIL_INBOX_UPDATE has landed since this visit's MAIL_SHOW; the
--                    secondary rescan triggers sweep only behind it
--   rescanAt       — when the last throttled sweep ran; per visit
--   rescanArmed    — a sweep is OWED; cleared only by a sweep that wrote, or the close
--   invoicePresent — the pre-images the last sweep held, or nil before the first sweep
--   invoiceRetired — pre-images whose mail left the inbox this session (a complete sweep
--                    saw it gone, or a take preceded the absence); never held again.
--                    Bounded FIFO, mirrored into the ledger store
--   invoiceVisible — of those, the ones a MAIL held last sweep, with tuple and bucket:
--                    the identities a take can have removed
--   invoiceTakes   — per tuple and expiry bucket, takes this visit no absence has
--                    answered yet; cleared at the close
--   goldReadAt     — when (nowSeconds) a sweep last wrote the mailbox gold
--   goldReadWhole  — that sweep's walk was read whole by the mail history
--   listRead       — a sweep this visit read a mail
--   emptyUnsettled — an empty reading before that, settled when the visit ends on it or has
--                    stood on it past EMPTY_READING_HOLD_SECONDS: `{ complete, hold, at }` as
--                    its sweep would have settled it, and when the first one was read
local function freshState(owner)
    return {
        owner = owner,
        mailOpen = false,
        inboxVouched = false,
        rescanAt = nil,
        rescanArmed = false,
        invoicePresent = nil,
        invoiceRetired = {},
        invoiceRetiredOrder = {},
        invoiceVisible = nil,
        invoiceTakes = {},
        goldReadAt = nil,
        goldReadWhole = false,
        listRead = false,
        emptyUnsettled = nil,
    }
end

local state = freshState(nil)

-- Discard RAM state captured under another character; the stored fields stay. A state no
-- character owned yet is this character's own visit, named late: it is kept.
local function claimStateFor(key)
    if not key or key == state.owner then return end
    if state.owner == nil then
        state.owner = key
        return
    end
    state = freshState(key)
end

-- A count the client just answered with: `tonumber` returns NaN and infinity as is, and
-- `for i = 1, inf` never ends inside an event handler. A secret is no count.
local function readCount(value)
    local n = tonumber(BBB.PlainValue(value))
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

-- A copper amount the client just answered with: CaptureGold's rule plus integrality and
-- the 2^53 ceiling, which a SUM of up to a hundred cells needs. 0 is ordinary.
local function readCopper(value)
    local c = tonumber(value)
    if not c or c ~= c or c < 0 or c >= MAX_COPPER then return nil end
    if c ~= math.floor(c) then return nil end
    return c
end

-- ── The attachment pass ─────────────────────────────────────────────────────
--
-- The item half of the sweep, a passenger on the same walk. Every attachment of every
-- answering mail counts, returned mail included (a returned auction is the player's own
-- stock), EXCEPT a cash-on-delivery mail's (not the player's until paid; CODAmount > 0,
-- as Blizzard's MailFrame detects it) and a currency attachment (its id is not an item
-- id). Slots are probed with HasInboxItem first, as Blizzard does, and read through
-- GetInboxItem (`name, itemID, texture, count, quality, canUse, isCurrency`), the id
-- falling back to GetInboxItemLink. An occupied slot that names nothing marks the reading
-- truncated rather than guessing. Bounded by MAIL_MAX_MAILS, by at most 16 slots and the
-- header's own itemCount per mail, and by MAIL_ITEMS_MAX distinct items.
local MAX_ATTACHMENT_SLOTS = 16

-- Stored item cells are held to the wire's INT4; a merged count is clamped, not wrapped.
local MAX_ITEM_CELL = 2147483647

local function itemCell(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 1 or n > MAX_ITEM_CELL or n ~= math.floor(n) then return nil end
    return n
end

-- The client's own receive maximum where usable, never more than 16.
local function attachmentSlots()
    local published = tonumber(_G.ATTACHMENTS_MAX_RECEIVE)
    if published and published == published and published >= 1
        and published == math.floor(published) then
        return math.min(published, MAX_ATTACHMENT_SLOTS)
    end
    return MAX_ATTACHMENT_SLOTS
end

-- One sweep's attachment pass, or nil where the client has no attachment reader: the
-- stored reading then stands, since "cannot say" is not "nothing".
local function openAttachmentPass()
    if type(_G.GetInboxItem) ~= "function" then return nil end
    return {
        slots = attachmentSlots(),
        cap = math.max(0, math.floor(BBB.StoredBound(BBB.MAIL_ITEMS_MAX, 500))),
        counts = {},
        order = {},
        -- The reading does not cover every attachment the walk met.
        partial = false,
        -- The first raise disarms the rest of the walk.
        readable = true,
    }
end

-- The item id a link names, through Containers.lua's parser, or nil.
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

-- One slot's reading: "empty", "raised", "currency", "unnamed", or "item" with its id
-- and count.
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
        -- Nothing answered: empty, or unresolved where the probe said occupied.
        return occupied and "unnamed" or "empty"
    end
    if isCurrency then return "currency" end
    local id = itemCell(itemID) or linkedItemId(index, slot)
    local n = itemCell(count)
    if not id or not n then return "unnamed" end
    return "item", id, n
end

-- Merge one attachment, clamped. A new id past the cap marks the reading partial.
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

-- Walk one mail's slots into `letter.items` (MailHistory.lua's reading of that letter),
-- and, for an answering non-COD mail (`counted`), into the character's mail reading.
-- A header that answered (`spoke`) with no count is a mail with nothing attached, as
-- Blizzard's inbox reads it (`hasItem = itemCount`; Open All takes an item only where
-- `itemCount and itemCount > 0`), so no slot is read; a header that answered nothing at
-- all says nothing about its slots, which are walked.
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
    -- The header counted attachments the slots did not show: the reading is a slice.
    if want and seen < want then
        if counted then pass.partial = true end
        letter.partial = true
    end
end

-- The reading's rows, in the order the walk met each item.
local function attachmentRows(pass)
    local rows = {}
    for i, id in ipairs(pass.order) do rows[i] = { id, pass.counts[id] } end
    return rows
end

-- Whether two item readings hold the same rows and flag, whatever their stamps.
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

-- Whether the FULL characters grant holds for this client's upload region, the predicate
-- EnsureCharacterEntry decides `inventory` on; false for anything but a readable yes.
local function fullCollection(self)
    if type(self.GetUploadRegionKey) ~= "function"
        or type(self.CharacterCollectionAllowed) ~= "function" then
        return false
    end
    local ok, region = pcall(self.GetUploadRegionKey, self)
    if not ok or not region then return false end
    local allowed
    ok, allowed = pcall(self.CharacterCollectionAllowed, self, region)
    return ok and allowed and true or false
end

-- ── The invoice pass ────────────────────────────────────────────────────────

-- One fault counter, held to a counter's shape: a NaN or infinity would freeze it.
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

-- A pre-image component: a non-empty bounded string. The client answers "" for identity
-- it has not resolved yet, and "" is truthy.
local function componentText(value, maxBytes)
    if type(value) ~= "string" then return nil end
    if #value == 0 or #value > maxBytes then return nil end
    return value
end

-- One of this addon's own accessors, pcall'd: a raise inside a sweep would take the gold
-- capture down with it.
local function addonAnswer(self, name, ...)
    local f = self[name]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok then return nil end
    return value
end

-- pcall's results WITH the arity, taken at the call: `select("#", ...)` is the only way to
-- tell a twelve-return client from an eleven-return one whose last cell is nil.
local function countedCall(...)
    return select("#", ...), ...
end

-- Read one inbox slot's invoice, arity-gated, through BBB.ClientCallAll. Each fault has
-- its own reason, because the Ledger footer says something different for each. A nil
-- invoiceType is an ordinary mail with no invoice, never a fault; an answer whose tail is
-- not twelve IS one. playerName (the counterparty) and the delay cells never leave here.
local function readInvoice(index)
    local getter = _G.GetInboxInvoiceInfo
    if getter == nil then return nil, INVOICE_ABSENT end
    if type(getter) ~= "function" then return nil, INVOICE_NOT_CALLABLE end
    local n, ok, invoiceType, itemName, _, bid, buyout, deposit, consignment,
        _, _, _, count, commerceAuction = countedCall(BBB.ClientCallAll(getter, index))
    if not ok then return nil, INVOICE_RAISED end
    local arity = n - 1
    if arity < 1 or invoiceType == nil then return nil, INVOICE_NONE end
    if arity ~= INVOICE_ARITY then return nil, INVOICE_ARITY_FAULT end
    return {
        invoiceType = invoiceType, itemName = itemName,
        bid = bid, buyout = buyout, deposit = deposit, consignment = consignment,
        count = count, commerceAuction = commerceAuction,
    }
end
-- The one arity-gated invoice read, for every lane that reads an inbox invoice: the
-- record, or nil and the fault (absent, not_callable, raised, arity, no_invoice).
BBB.ReadInboxInvoice = readInvoice

-- A bookable invoice's cells, normalized once for the two readers that must agree on them
-- to the byte, a sweep (observeInvoice) and a take (noteInvoiceTake). `tuple` is
-- components 4 to 10, sender to consignment, with their separators. nil when any cell is
-- out of contract.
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

-- The SERVER clock an identity is keyed on, or nil: a display clock is not an identity.
local function identityClock()
    local serverNow = BBB.ClientCall(_G.GetServerTime)
    if type(serverNow) ~= "number" or serverNow <= 0 or serverNow ~= math.floor(serverNow) then
        return nil
    end
    return serverNow
end

-- The expiry instant a header's `daysLeft` names at `serverNow`, and its 300 s bucket, or
-- nil out of contract; shared by a sweep and a take. Keyed on the expiry because it is a
-- fixed instant, while `daysLeft` moves.
local function invoiceExpiry(serverNow, rawDaysLeft)
    local daysLeft = tonumber(rawDaysLeft)
    if not daysLeft or daysLeft ~= daysLeft or daysLeft < 0 or daysLeft >= math.huge then
        return nil
    end
    local epoch = serverNow + math.floor(daysLeft * 86400)
    return epoch, math.floor(epoch / INVOICE_BUCKET_SECONDS)
end

-- ── The player's own take, as evidence ──────────────────────────────────────
--
-- The client calls that empty a mail. A take is not a retirement by itself (the server can
-- refuse it), but it lets the next sweep read the mail's absence as a collection even
-- where the inbox is truncated.
local INVOICE_TAKE_CALLS = { "TakeInboxMoney", "TakeInboxItem", "AutoLootMailItem" }

-- Hooked once per load (a post-hook cannot be removed), at PLAYER_LOGIN through
-- InitMailInvoices. An addon that copied a take call into a local before that holds the
-- unhooked original, and its takes are not credited.
local invoiceTakesHooked = {}

-- A take of the mail at `index`, whoever made it, credited to the identity the ledger
-- books the mail by: its FULL tuple and expiry bucket, read live at the take (a post-hook
-- runs before the server's answer reaches the inbox). Never the tuple the last sweep read
-- at that index: the list moves between throttled sweeps. Only an identity the last sweep
-- showed a mail holding is credited, within one bucket, and never more takes than that
-- sweep showed such mails.
local function noteInvoiceTake(index)
    local shownSet = state.invoiceVisible
    if not shownSet or next(shownSet) == nil then return end
    local ok, _, _, sender, subject, _, _, rawDaysLeft =
        BBB.ClientCallAll(_G.GetInboxHeaderInfo, index)
    if not ok then return end
    local serverNow = identityClock()
    if not serverNow then return end
    local _, bucket = invoiceExpiry(serverNow, rawDaysLeft)
    if not bucket then return end
    local invoice = readInvoice(index)
    if not invoice or (invoice.invoiceType ~= "buyer" and invoice.invoiceType ~= "seller") then
        return
    end
    local cells = invoiceCells(sender, subject, invoice)
    if not cells then return end
    local tuple = cells.tuple
    local shown = 0
    for _, mail in pairs(shownSet) do
        if mail.tuple == tuple and math.abs(mail.bucket - bucket) <= 1 then shown = shown + 1 end
    end
    local credits = state.invoiceTakes[tuple]
    local taken = 0
    for creditBucket, n in pairs(credits or {}) do
        if math.abs(creditBucket - bucket) <= 1 then taken = taken + n end
    end
    if taken < shown then
        credits = credits or {}
        state.invoiceTakes[tuple] = credits
        credits[bucket] = (credits[bucket] or 0) + 1
    end
end

-- Post-hook the take calls one by one: hooksecurefunc raises on a name the client does
-- not publish, and the hook body is contained because it runs inside the player's take.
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

-- Whether, on Retail and WoW Forever, the key's faction half cannot be read: a key that
-- carries one keys nothing with no upload faction, rather than a "Neutral" market no house is.
function HELD.noFaction(self)
    return BBB.FIRST_OPEN == true and self.IS_CLASSIC == true
        and not addonAnswer(self, "GetUploadFaction")
end

-- The pre-image's first two components with their separators (the realm's market key and
-- the character), or nil. Only the upload realm keys it: a mail keyed under a realm the
-- session merely knew and keyed again once the realm settled differs in that component
-- alone, and would be booked twice. On Retail and WoW Forever the key is spelled from the
-- upload realm itself, never from GetRealmKey's display fallback.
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

-- Everything ONE sweep's invoice pass needs, or nil. The kill switch, a build without
-- Ledger.lua and a client without the reader leave the mails unread for a later sweep; a
-- named realm with no character (during a loading screen) waits rather than keying a sale
-- under a blank identity, and with no upload realm, or no faction for a key that carries
-- one, a Retail or WoW Forever sweep holds what it reads (HELD). The server clock is read
-- once; a nil still lets the pass COUNT what it could not key.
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
        -- The pre-image's first two components (keyedPrefix), or HELD.PREFIX.
        prefix = keyedPrefix(self),
        serverNow = identityClock(),
        -- A client that refuses one invoice read refuses them all.
        readable = true,
        -- The sweep did not cover every mail for invoice purposes, a separate fact from
        -- the gold sum's `truncated`; it rides the rows as `inboxTruncated`.
        partial = false,
        -- Bookable invoices with their identity still OPEN: it depends on every other
        -- mail of the sweep, so it is settled once the walk ends.
        candidates = {},
        queued = {},
    }
    if pass.prefix then
        -- What earlier sweeps held is booked first, so this sweep matches against it.
        bookHeld(self, pass.prefix)
        return pass
    end
    if BBB.FIRST_OPEN ~= true then return nil end
    if addonAnswer(self, "GetUploadRealmName") and not HELD.noFaction(self) then return nil end
    local store = HELD.store(false)
    pass.hold = true
    pass.prefix = HELD.PREFIX
    pass.seq = (store and readCount(store.seq) or 0) + 1
    -- The held identities, standing in for the seen-set this sweep cannot key into.
    pass.held = {}
    for _, row in ipairs(store and store.rows or {}) do
        if type(row) == "table" and type(row.h) == "string" then pass.held[row.h] = row end
    end
    return pass
end

-- The live clock's restatement of a held mail's `daysLeft`, read at `heldAt`: the same
-- expiry, which is what the guided-buying lane dates a mail by.
local function heldDaysLeft(heldAt, daysLeft)
    local days, now = tonumber(daysLeft), identityClock()
    if not days or days ~= days or not now then return daysLeft end
    return math.max(0, (heldAt + math.floor(days * 86400) - now) / 86400)
end

-- One bookable invoice into the pass, read live or held: `invoice` carries the invoice's
-- cells and its header's sender, subject, money (absent stays absent), daysLeft and walk
-- position; `serverNow` is the clock of the sweep that read it. Answers the candidate.
local function considerInvoice(self, pass, invoice, serverNow)
    -- A BUYER invoice may already be AHBuy.lua's: a guided purchase confirmed from this
    -- same invoice is booked there as purchase_observed, and booking it here too counted
    -- it twice. Only a `true` answer cedes it (the evidence is destroyed by use). A
    -- claimed invoice takes part in identity matching only as a HOLDER: it keeps an
    -- identity it holds, mints none, and is never booked here. The claim is asked about
    -- `bid`, the amount paid, never `buyout`, which carries the count on WoW Forever. A
    -- held invoice is asked when it is booked.
    local claimed = false
    if invoice.invoiceType == "buyer" and not pass.hold and not invoice.unclaimed then
        claimed = addonAnswer(self, "AHBuyClaimsInvoice", {
            invoiceType = invoice.invoiceType,
            itemName = invoice.itemName,
            count = readCount(invoice.count),
            bid = readCopper(invoice.bid),
            sender = invoice.sender,
            subject = invoice.subject,
            -- The header's expiry dates THIS mail apart from a later identical purchase.
            daysLeft = pass.booking and heldDaysLeft(serverNow, invoice.daysLeft)
                or invoice.daysLeft,
            -- A booking's one claim budget: a mark or booking answers one held mail.
            used = pass.used,
            claimsOnly = invoice.claimsOnly,
        }) == true
    end

    -- From here every refusal of an unclaimed invoice is a counted LOSS.
    if not serverNow then
        -- The counter Ledger.lua bumps for the same fact, so the footer shows one number.
        if not claimed then
            self.ledgerUnkeyableObservations =
                faultCount(self.ledgerUnkeyableObservations) + 1
        end
        return nil
    end

    local epoch, bucket = invoiceExpiry(serverNow, invoice.daysLeft)
    local cells = epoch and invoiceCells(invoice.sender, invoice.subject, invoice)
    -- A PRESENT cell out of contract is refused visibly, not treated as absent; so is a
    -- held text no stored pre-image could carry.
    if not cells or (pass.hold and (#invoice.sender > MAX_HELD_TEXT_BYTES
        or #invoice.subject > MAX_HELD_TEXT_BYTES)) then
        pass.partial = true
        if not claimed then bumpFault(self, "ledgerInvoiceRefusals") end
        return nil
    end

    local details
    if pass.hold then
        -- What a booking reads back (bookHeld), in short keys: the journal is billed.
        details = { at = serverNow, w = invoice.walk, s = invoice.sender, j = invoice.subject,
            m = invoice.money, d = tonumber(invoice.daysLeft), t = invoice.invoiceType,
            n = componentText(invoice.itemName, MAX_INVOICE_ITEM_NAME_BYTES),
            c = cells.count, b = cells.bid, o = cells.buyout, p = cells.deposit,
            x = cells.consignment, k = invoice.commerceAuction and true or nil }
    else
        details = {
            -- No itemId: the server catalogue resolves it, as it must for a null id.
            itemName = componentText(invoice.itemName, MAX_INVOICE_ITEM_NAME_BYTES),
            count = cells.count,
            bidCopper = cells.bid,
            buyoutCopper = cells.buyout,
            depositCopper = cells.deposit,
            -- Absent stays absent, never 0: 0 says the sale cost no cut.
            consignmentCopper = cells.consignment,
            attachedMoneyCopper = invoice.money,
            -- An absent commerceAuction is a legacy client with no commodity category,
            -- and the wire field is required, so it reads as false.
            commodity = not not invoice.commerceAuction,
            invoiceType = invoice.invoiceType,
            -- The unbucketed instant, so the server can reconcile a straddling pair.
            expiryEpoch = epoch,
        }
    end
    local candidate = {
        prefix = pass.prefix,
        suffix = cells.tuple,
        bucket = bucket,
        claimed = claimed,
        details = details,
    }
    pass.candidates[#pass.candidates + 1] = candidate
    return candidate
end

-- Observe ONE answering mail; it never touches the copper sum or the sweep's gates.
local function observeInvoice(self, pass, index, sender, subject, attachedMoney,
                              rawDaysLeft, rawItemCount, wasReturned)
    if not pass.readable then return end

    local invoice, fault = readInvoice(index)
    if fault == INVOICE_RAISED or fault == INVOICE_ABSENT
        or fault == INVOICE_NOT_CALLABLE then
        -- One client, one answer: disarm the walk and count the fault once, restating the
        -- reader's state if the global changed under us.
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
        -- No invoice is data, not a fault. A returned mail still holding an attachment is
        -- the expiry-return class, which needs a post_observed row to reconcile against;
        -- counted meanwhile so the Ledger says "not recorded yet" over a real number.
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
    considerInvoice(self, pass, invoice, pass.serverNow)
end

-- ── Identity: which pre-image each mail of a sweep holds ─────────────────────
--
-- A pre-image is the mail's tuple, its expiry bucket and an OCCURRENCE ordinal that tells
-- identical mails apart. Identity is MATCHED, once per sweep, never derived from a mail's
-- position (which lost repeat sales), in three passes over every bookable invoice:
--   1. a mail holds the lowest EXISTING pre-image of its tuple and bucket that no other
--      mail holds and that is not retired;
--   2. an unmatched mail may adopt one a bucket either side (`daysLeft` is coarse, so
--      an unread mail can drift a bucket), but only one the PREVIOUS sweep saw held, so a
--      new mail never adopts a gone mail's identity; on a session's first sweep there is
--      no previous one, and across a /reload a drifted mail and a new one look the same;
--   3. every mail still unmatched is a new sale and takes the lowest never-used ordinal,
--      after every retired one.
-- Pass 1 completes before pass 2, so a present mail keeps its own identity.
--
-- A pre-image held last sweep and by no mail now is RETIRED when this sweep covered every
-- mail, or when the player took a mail of that tuple and bucket since. An incomplete
-- sweep's absences carry forward: a sale booked twice would be the worse error. The
-- retired set outlives the session in the ledger store.
local function resolveInvoiceIdentities(self, pass)
    local held = {}
    for preImage in pairs(pass.preheld or {}) do held[preImage] = true end
    local previous = state.invoicePresent
    local seenCache = {}
    -- A held sweep's seen-set is the journal itself.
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
        if state.invoiceRetired[preImage] then return true end
        local known = retiredCache[preImage]
        if known == nil then
            if journal then
                known = journal[preImage] ~= nil and journal[preImage].g == true
            else
                known = addonAnswer(self, "LedgerObservationRetired", preImage) and true or false
            end
            retiredCache[preImage] = known
        end
        return known
    end
    local function preImageOf(candidate, bucket, occurrence)
        return candidate.prefix .. tostring(bucket) .. candidate.suffix .. tostring(occurrence)
    end
    -- The lowest existing pre-image this mail may hold, walking ordinals up to the first
    -- never used: identities are minted ascending, which holds only while nothing forgets
    -- a lower ordinal and keeps a higher one (Ledger.lua drops a family only as a whole).
    local shownBefore = state.invoiceVisible
    local function firstHoldable(candidate, bucket, needPrevious)
        for occurrence = 1, MAX_INVOICE_OCCURRENCE do
            local preImage = preImageOf(candidate, bucket, occurrence)
            local used = seen(preImage)
            if not used and not retired(preImage) then return nil end
            local lastHolder = shownBefore and shownBefore[preImage]
            if used and not held[preImage] and not retired(preImage)
                and (not needPrevious or previous[preImage])
                and not (needPrevious and not candidate.claimed and lastHolder
                    and lastHolder.claimed) then
                return preImage, occurrence
            end
        end
        return nil
    end

    local candidates = pass.candidates
    for _, claimedTurn in ipairs({ false, true }) do
        for _, candidate in ipairs(candidates) do
            if candidate.claimed == claimedTurn then
                local preImage = firstHoldable(candidate, candidate.bucket, false)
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
                    local preImage = firstHoldable(candidate, bucket, previous ~= nil)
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
    for _, candidate in ipairs(candidates) do
        if not candidate.holds then
            if candidate.claimed then
                -- AHBuy owns it: nothing is minted or booked here.
                bumpFault(self, "ledgerInvoicesClaimed")
            else
                local minted = false
                for occurrence = 1, MAX_INVOICE_OCCURRENCE do
                    local preImage = preImageOf(candidate, candidate.bucket, occurrence)
                    if not held[preImage] and not retired(preImage) and not seen(preImage) then
                        held[preImage] = true
                        candidate.holds = preImage
                        candidate.holdsBucket = candidate.bucket
                        local details = candidate.details
                        details.expiryBucket = candidate.bucket
                        details.occurrence = occurrence
                        details.preImage = preImage
                        pass.queued[#pass.queued + 1] = details
                        minted = true
                        break
                    end
                end
                if not minted then
                    -- Every ordinal the store admits is in use: refused visibly.
                    pass.partial = true
                    bumpFault(self, "ledgerInvoiceRefusals")
                end
            end
        end
    end
    -- The identities a MAIL holds, each with its tuple and the identity's own bucket.
    local visible = {}
    for _, candidate in ipairs(candidates) do
        if candidate.holds then
            visible[candidate.holds] = { tuple = candidate.suffix, bucket = candidate.holdsBucket,
                claimed = candidate.claimed }
        end
    end
    return held, visible
end

-- Retire one identity: a bounded FIFO in RAM, and the ledger store's bounded copy, which
-- survives a /reload.
local function retireInvoice(self, preImage)
    if preImage:sub(1, #HELD.PREFIX) == HELD.PREFIX then
        HELD.markGone(preImage)
    else
        addonAnswer(self, "RetireLedgerObservation", preImage)
    end
    if state.invoiceRetired[preImage] then return end
    state.invoiceRetired[preImage] = true
    local order = state.invoiceRetiredOrder
    order[#order + 1] = preImage
    while #order > MAX_INVOICE_RETIRED do
        local oldest = table.remove(order, 1)
        state.invoiceRetired[oldest] = nil
    end
end

local function spendInvoiceTake(takes, tuple, bucket)
    local credits = takes[tuple]
    local left = credits and credits[bucket]
    if not left then return false end
    credits[bucket] = (left > 1) and (left - 1) or nil
    if next(credits) == nil then takes[tuple] = nil end
    return true
end

-- This sweep's held set becomes the previous sweep for the next one. What the previous
-- sweep held and this one does not is retired on a COMPLETE sweep, or against a take of
-- a mail that held it (its tuple, its bucket first, then one either side); otherwise it
-- carries forward. A take answers at most one missing identity. A sweep that holds (`hold`)
-- and one that books keep identities of their own kind: neither keys the other's, so neither
-- can have seen the other's mail leave, and those carry forward.
local function settleInvoicePresence(self, held, visible, complete, hold)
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
        for _, reach in ipairs({ 0, -1, 1 }) do
            for _, preImage in ipairs(gone) do
                local mail = shown and shown[preImage]
                if mail and not taken[preImage]
                    and spendInvoiceTake(takes, mail.tuple, mail.bucket + reach) then
                    taken[preImage] = true
                end
            end
        end
        for _, preImage in ipairs(gone) do
            if complete or taken[preImage] then
                retireInvoice(self, preImage)
            else
                held[preImage] = true
            end
        end
    end
    state.invoicePresent = held
    state.invoiceVisible = visible
end

-- A held sweep's new mails into the journal, under their held identity, oldest dropped and
-- counted past MAX_HELD_INVOICES.
local function holdInvoices(pass, partial)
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
        store.dropped = faultCount(store.dropped) + 1
    end
end

-- Settle the sweep's identities and hand its new observations to the one admission gate,
-- after the walk because identity and `inboxTruncated` need the whole sweep. Truncation
-- is a coverage fact on the row, never an identity one: a seller whose inbox is always a
-- slice must still book sales. A sweep with no identity clock settles nothing, or it
-- would retire the whole inbox. An empty list before the visit's first mail is also what
-- the client answers between MAIL_SHOW and the list, where a late inbox update can land:
-- it is settled only once the visit ends on it, and a list read first replaces it.
local function flushInvoicePass(self, pass, truncated, empty)
    if pass.serverNow then
        local held, visible = resolveInvoiceIdentities(self, pass)
        local complete = not truncated and not pass.partial and pass.readable
        if empty and not state.listRead then
            local first = state.emptyUnsettled
            state.emptyUnsettled = { complete = complete, hold = pass.hold,
                at = first and first.at or nowSeconds() }
        else
            state.emptyUnsettled = nil
            settleInvoicePresence(self, held, visible, complete, pass.hold)
        end
    end
    local partial = truncated or pass.partial
    if pass.hold then return holdInvoices(pass, partial) end
    for i = 1, #pass.queued do
        local details = pass.queued[i]
        details.inboxTruncated = partial
        local ok, recorded = pcall(self.RecordLedgerObservation, self,
            "sale_invoice_observed", details)
        if ok and recorded then
            bumpFault(self, "ledgerInvoiceRows")
        else
            -- The store refused it: counted, so the footer can say so.
            bumpFault(self, "ledgerInvoiceRefusals")
        end
    end
end

-- Book every invoice the journal holds through the same writer, each at its own sweep's
-- time: one pass over them in the order they were read, its identities matched against the
-- store alone (as a session's first sweep is), a buyer one asked of the guided-buying lane
-- now, the pass spending each claim once. A held mail a later sweep saw leave is retired
-- under its real identity; one still in the inbox is held under it by this session's sweeps.
-- One the store refused keeps the identity it was given, so a twin booked before it cannot
-- take its place at the next booking; one the store can never take leaves, counted.
-- Answers how many rows it booked.
bookHeld = function(self, prefix)
    local store = HELD.store(false)
    if not store or #store.rows == 0 then return 0 end
    local pass = { prefix = prefix, booking = true, readable = true, partial = false,
        candidates = {}, queued = {}, used = {}, preheld = {} }
    local fixed = {}
    for _, held in ipairs(store.rows) do
        if type(held) == "table" and readCount(held.at) and type(held.h) == "string" then
            -- Given under another upload realm: resolved again under this one, and asked of
            -- guided buying's claims again, since one that did not answer there may answer here;
            -- never of its marks, since only a mail no claim took was given an identity, so a
            -- mark that answers it is a twin's.
            local again = type(held.r) == "string" and held.r:sub(1, #prefix) ~= prefix
            if again then held.r, held.rb, held.ro = nil, nil, nil end
            -- Only a mail no claim took was given an identity, so it is not asked again: the
            -- mark a claimed twin left would answer it.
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
                store.dropped = faultCount(store.dropped) + 1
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
                retireInvoice(self, real)
            else
                if present and present[held.h] then present[held.h], present[real] = nil, true end
                if shown and shown[held.h] then shown[real], shown[held.h] = shown[held.h], nil end
            end
        end
    end
    store.rows = kept
    return booked
end

-- The mailbox gold reading, and the gold history's bucket on one guarded line passing the
-- record's own values (balance, the reading's stamp, the mail sum and its flag), so a
-- reading reaches the graph at once and graph and roster cannot disagree.
local function writeMailGold(self, entry, copper, stamp, truncated)
    entry.mailGold = copper
    entry.mailGoldAt = stamp
    entry.mailGoldTruncated = truncated
    if self.RecordGoldSample then self:RecordGoldSample(entry.gold, entry.mailGoldAt, entry.mailGold, entry.mailGoldTruncated) end
end

-- How long an empty reading waits for the visit's list before it stands as the inbox's own
-- answer: longer than a list takes to follow MAIL_SHOW.
local EMPTY_READING_HOLD_SECONDS = 30

-- The visit ended on an empty reading no list replaced, or stood on it past the hold: settled
-- as its sweep would have.
local function settleEmptyReading(self)
    local empty = state.emptyUnsettled
    state.emptyUnsettled = nil
    if empty then settleInvoicePresence(self, {}, {}, empty.complete, empty.hold) end
end

-- Whether the game deletes the letter at `i` when it runs out, where it sends another back: asked once a
-- visit for one sender's letters alike, since a sweep follows every take.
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

-- Read the open mailbox and record this character's mail gold and items. Built into
-- locals and written only once the read is trustworthy: an inbox the client cannot read
-- answers 0 mails, exactly like one just emptied, and a stored 0 reads as fact
-- everywhere. MAIL_INBOX_UPDATE is the vouching event, which is why MAIL_SHOW sweeps
-- nothing. `atClose` marks the OnMailClosed flush, safe whether or not the inbox still
-- answers there.
local function sweepInbox(self, atClose)
    -- `numItems, totalItems`: how many mails the CLIENT holds, and how many the character
    -- has. Through ClientCallAll so absent, non-callable and raising read alike.
    local ok, rawNum, rawTotal = BBB.ClientCallAll(_G.GetInboxNumItems)
    if not ok then return end
    local n = readCount(rawNum)
    if not n then return end
    -- An absent or unreadable total is no evidence of truncation: fall back to `n`.
    local total = readCount(rawTotal) or n
    -- Gate one: a zero from a mailbox not believed open is not an empty mailbox.
    if n == 0 and not state.mailOpen then return end
    -- Gate two, close-path only: at MAIL_CLOSED a shut inbox and one emptied inside the
    -- throttle window look alike. Refusing costs a self-healing staleness; installing
    -- would zero a real mailbox.
    if atClose and n == 0 then return end

    -- Read once through StoredBound; an explicit 0 walks nothing, which gate three reads
    -- as a refused sweep.
    local cap = math.max(0, BBB.StoredBound(BBB.MAIL_MAX_MAILS, 100))
    local walk = math.min(n, cap)

    -- An empty reading the visit has stood on this long was the inbox's own answer, not the
    -- gap before its list: settled before the list that follows it is read.
    local waited = state.emptyUnsettled
    if n > 0 and waited and nowSeconds() - (waited.at or math.huge) >= EMPTY_READING_HOLD_SECONDS then
        settleEmptyReading(self)
    end

    -- Opened after the cheap refusals, so a sweep that reads nothing spends no calls.
    local invoices = openInvoicePass(self)
    local attachments = openAttachmentPass()

    local copper = 0
    local read, refused = 0, 0
    -- Every answering letter as MailHistory.lua reads it, COD included.
    local letters = {}
    -- When a letter runs out, and whether the game destroys it then, for MailNotices.lua and
    -- MailOnWay.lua (Retail and WoW Forever alone).
    local dated = type(self.MailEndsObserveInbox) == "function" and self:ServerNow() or nil
    for i = 1, walk do
        -- GetInboxHeaderInfo: packageIcon, stationeryIcon, sender, subject, money,
        -- CODAmount, daysLeft, itemCount, wasRead, wasReturned, textCreated, canReply,
        -- isGM, ... (fifteen returns in Blizzard's MailFrame). The cells past the gold sum
        -- feed the invoice pass on the same answered tuple. A returned mail's money still
        -- counts: it is the player's.
        local headerOk, _, _, rawSender, rawSubject, rawMoney, rawCod, rawDaysLeft,
            rawItemCount, _, rawWasReturned, _, rawCanReply, rawIsGM =
            BBB.ClientCallAll(_G.GetInboxHeaderInfo, i)
        -- An ABSENT money cell is 0 (some clients answer nil for no money); a PRESENT one
        -- out of contract is a refusal.
        local money = (rawMoney == nil) and 0 or readCopper(rawMoney)
        local cod = (rawCod == nil) and 0 or readCopper(rawCod)
        -- A real boolean: `headerOk and money and cod` would be a number when true.
        local answered = headerOk and money ~= nil and cod ~= nil
        -- Whether the header answered any cell at all, which is what lets a nil count mean
        -- "nothing attached".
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
            end
        end
        if not answered then
            -- This mail did not answer: counted, and the reading is marked partial rather
            -- than discarded.
            refused = refused + 1
        elseif cod > 0 then
            -- A COD mail is not the player's until paid: its copper and attachments are
            -- skipped, but it counts as read.
            read = read + 1
            if attachments then observeAttachments(attachments, i, rawItemCount, letter, false, spoke) end
        else
            read = read + 1
            copper = copper + money
            if attachments then observeAttachments(attachments, i, rawItemCount, letter, true, spoke) end
        end
        -- Invoices on every answering mail, COD included: a sale happened either way.
        if answered and invoices then
            observeInvoice(self, invoices, i, rawSender, rawSubject,
                -- Absent, not 0, when the client reported no money cell: a ledger row
                -- tells "never said" from a cash observation.
                (rawMoney == nil) and nil or money,
                rawDaysLeft, rawItemCount, rawWasReturned)
        end
    end

    -- Does the sum cover the character's mail? Not when the client holds fewer mails than
    -- the character has (an ordinary inbox limit), when MAIL_MAX_MAILS cut the walk, or
    -- when a header did not answer. Over-declaring a slice is the safe direction.
    local truncated = n < total or walk < n or refused > 0

    -- Invoices are filed before the gold gates below: they guard the gold record, and an
    -- unread invoice refused here would be lost for good.
    if invoices then flushInvoicePass(self, invoices, truncated, n == 0) end
    -- A list replaces an empty reading before it, also where its pass could settle nothing.
    if n > 0 then state.listRead, state.emptyUnsettled = true, nil end

    -- The mail history reads letters leaving only from a walk that covered every mail
    -- the client holds, at an open mailbox: a slice would read as letters taken.
    local whole = refused == 0 and walk == n and state.mailOpen
    if whole then
        addonAnswer(self, "MailHistoryObserveInbox", letters, readCount(rawTotal))
        addonAnswer(self, "MailEndsObserveInbox", letters)
        addonAnswer(self, "MailOnWayReturned", letters)
        addonAnswer(self, "BoughtObserveInbox", letters, readCount(rawTotal))
    end

    -- Gate three: the mailbox answered but no mail did, a shape change or a wholesale
    -- refusal; the stored readings are the better ones.
    if n > 0 and read == 0 then return end
    -- A sum past the wire's domain refuses the GOLD reading only.
    local writeGold = copper < MAX_COPPER
    -- Items are inventory: written only under the full characters grant, and only where
    -- the client can read attachments.
    local writeItems = attachments ~= nil and fullCollection(self)
    if not writeGold and not writeItems then return end

    -- Every gate returns before the upsert, which re-stamps capturedAt: bailing after it
    -- would re-date a stale record past the helper's upload watermark.
    local entry = self:EnsureCharacterEntry(true)
    if not entry then
        -- No gold tier: on the ledger's own arm that is ordinary. A sweep whose invoice
        -- pass ran has done all it can, so it answers the deferral.
        if invoices then state.rescanArmed = false end
        -- No record while no realm keys one: the gold history, this computer's own, still
        -- files the visit under the known realm (GoldSeries.lua, Retail and WoW Forever).
        if writeGold and not addonAnswer(self, "GetUploadRealmName") then
            addonAnswer(self, "RecordUnkeyedGoldVisit", copper, truncated)
        end
        return
    end
    -- One stamp for both readings of this visit: mail can only be refreshed at a mailbox,
    -- so its age is its own. nil, never 0 or a stale stamp, on a clockless client.
    local stamp = self:ServerNow()
    if writeGold then
        -- Always written, so "complete" differs from "written before the field existed".
        writeMailGold(self, entry, copper, stamp, truncated)
        state.goldReadAt, state.goldReadWhole = nowSeconds(), whole
    end
    if writeItems then
        local previous = entry.mail
        -- REPLACED whole: a mail taken since the last sweep must not keep counting.
        entry.mail = {
            at = stamp,
            truncated = truncated or attachments.partial,
            items = attachmentRows(attachments),
        }
        -- Under the characters grant the open Dashboard values this record and stands its
        -- own mailbox reads down, so the store is what tells it; the same items stored
        -- again tell it nothing, so an idle page never repaints on the clock.
        if not sameMailItems(previous, entry.mail)
            and type(self.NotifyDashboardItems) == "function" then
            pcall(self.NotifyDashboardItems, self)
        end
    end

    -- Locations.lua's `mail` block re-reads what was just written, so it is told after the
    -- write rather than on the inbox event. Contained: a raise there must not cost this.
    if writeItems and type(self.OnLocationsMailbox) == "function" then
        pcall(self.OnLocationsMailbox, self)
    end

    -- A sweep that WROTE answers an owed deferral; cleared only here, below every bail, so
    -- a sweep that stored nothing leaves the arm for the timer and the close flush.
    state.rescanArmed = false
end

-- Sweep the open mailbox, LEADING-EDGE throttled: the first inbox update of a burst reads
-- at once, the rest arm one timer, and OnMailClosed flushes an armed sweep before it drops
-- mailOpen, so collected copper is never in neither GetMoney nor mailGold.
local function rescanInboxThrottled(self)
    -- A window: StoredBound with the shipped 0.5, never 0, which would remove the throttle.
    local throttle = math.max(0, BBB.StoredBound(BBB.MAIL_RESCAN_THROTTLE, 0.5))
    local last = state.rescanAt
    if not last or (nowSeconds() - last) >= throttle then
        state.rescanAt = nowSeconds()
        sweepInbox(self)
        return
    end
    if state.rescanArmed then return end
    state.rescanArmed = true
    -- claimStateFor replaces `state` for another character and keeps it for one named
    -- late, so the callback checks the table it was armed on.
    local armedState = state
    -- The arm survives a timer that did not take: it means "a sweep is owed", and the
    -- close flush, which cannot be retried, depends on it.
    BBB.ClientAfter(throttle, function()
        -- Not ours any more, or answered by a sweep that wrote.
        if state ~= armedState or not state.rescanArmed then return end
        if not state.mailOpen then
            state.rescanArmed = false
            return
        end
        state.rescanAt = nowSeconds()
        -- The sweep consumes the arm only if it writes.
        sweepInbox(self)
    end)
end

-- ── The observer's wiring ───────────────────────────────────────────────────
--
-- ONE private frame carries the state machine's events whichever seam wires it first, so
-- the gold arm and the ledger arm together cost one walk. Each registration is pcall'd
-- separately: RegisterEvent raises on an event the client does not publish, and Blizzard
-- retires frame-tied events. MAIL_SUCCESS (a take) and CLOSE_INBOX_ITEM (a return or
-- delete) are secondary triggers for a change the inbox echo is late for.
local MAILBOX_EVENTS = {
    { event = "PLAYER_ENTERING_WORLD", method = "OnMailEnteringWorld" },
    { event = "MAIL_SHOW", method = "OnMailShow" },
    { event = "MAIL_CLOSED", method = "OnMailClosed" },
    { event = "MAIL_INBOX_UPDATE", method = "OnMailInboxUpdate" },
    { event = "MAIL_SUCCESS", method = "OnMailInboxChanged" },
    { event = "CLOSE_INBOX_ITEM", method = "OnMailInboxChanged" },
}
local MAILBOX_METHOD = {}
for _, row in ipairs(MAILBOX_EVENTS) do MAILBOX_METHOD[row.event] = row.method end

-- The frame, and the addon object the most recent seam was called on.
local mailboxFrame = nil
local mailboxOwner = nil
-- The fault budget for an owner without `_eventListenerFaults`.
local mailboxFaults = {}

-- A raising handler is contained and named once per (event, method): this runs on the
-- client's own dispatch, where a raise would reach Blizzard's mail UI.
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

-- The handler is looked up at dispatch time, so a replaced handler is the one that runs.
local function dispatchMailboxEvent(_, event, ...)
    local owner = mailboxOwner
    local method = MAILBOX_METHOD[event]
    if type(owner) ~= "table" or not method then return end
    local handler = owner[method]
    if type(handler) ~= "function" then return end
    local ok, err = pcall(handler, owner, event, ...)
    if not ok then reportMailboxFault(owner, event, method, err) end
end

-- Build the frame on first use and (re)assert its script and registrations. `mailOpen`
-- starts false when the listener starts, and only then: a later seam must not retract a
-- window the player has open (a private frame survives an AceAddon :Disable()).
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

-- The gold arms' seam; the gold record is still written only under a granted gold tier.
function BBB:InitMail()
    return wireMailbox(self)
end

-- The ledger's own seam, run behind no consent gate, like InitAHBuyInvoices: the ledger
-- must not ride another lane's grant; the helper's drain is what the `ledger` grant gates.
function BBB:InitMailInvoices()
    hookInvoiceTakes()
    return wireMailbox(self)
end

-- Any world entry proves the mailbox is shut. No capture is scheduled: an inbox, unlike
-- bags, cannot be read away from a mailbox.
function BBB:OnMailEnteringWorld()
    claimStateFor(self:GetCharacterKey())
    settleEmptyReading(self)
    state.mailOpen = false
    state.inboxVouched = false
    state.listRead = false
    state.invoiceTakes = {}
end

function BBB:OnMailShow()
    claimStateFor(self:GetCharacterKey())
    state.mailOpen = true
    -- MAIL_SHOW is the request (Blizzard's own mail window makes it; the addon asks the
    -- server for nothing); MAIL_INBOX_UPDATE is the answer that vouches for the list.
    state.inboxVouched = false
    state.listRead = false
    -- A fresh throttle window per visit.
    state.rescanAt = nil
    state.deletes = nil
    -- NO SWEEP HERE: the request has only just gone out, so the inbox reads 0 mails whether
    -- empty or unanswered, and gate one would trust that zero.
end

function BBB:OnMailInboxUpdate()
    -- Mail arriving away from a mailbox fires this too, and the inbox does not answer
    -- there. Asked before the character's key is read: a state no mailbox opened says
    -- the same after a claim, which only ever resets it to closed.
    if not state.mailOpen then return end
    claimStateFor(self:GetCharacterKey())
    if not state.mailOpen then return end
    state.inboxVouched = true
    rescanInboxThrottled(self)
end

-- A take, return or delete changed the open inbox: re-read through the same throttle,
-- and only once this visit's list has vouched.
function BBB:OnMailInboxChanged()
    claimStateFor(self:GetCharacterKey())
    if not (state.mailOpen and state.inboxVouched) then return end
    rescanInboxThrottled(self)
end

function BBB:OnMailClosed()
    -- Claim first: a close belonging to another character must not flush into this one.
    claimStateFor(self:GetCharacterKey())
    -- Flush a deferred sweep while the inbox may still answer, before mailOpen drops, so a
    -- double dispatch flushes once; sweepInbox's close-path gate covers either answer.
    if state.rescanArmed and state.mailOpen then sweepInbox(self, true) end
    settleEmptyReading(self)
    addonAnswer(self, "MailHistoryClosed")
    state.rescanArmed = false
    state.mailOpen = false
    state.inboxVouched = false
    state.listRead = false
    -- A take no absence answered this visit must not retire a mail the next visit merely
    -- stops showing.
    state.invoiceTakes = {}
end

--- MailHistory.lua's account of a take no walk saw: `copper` reached the purse at `at`
--- (GetTime) once the mailbox closed. A mailbox gold reading stored before that still
--- counts it, and so does a later one whose walk the mail history read whole where an earlier
--- walk had listed the letter (`listed`), since that walk saw the letter still holding it; it
--- has left the mail. Answers whether the stored reading moved.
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

-- The public entry point for the /bbb surfaces and the suite: always the non-close path.
function BBB:CaptureMailGold()
    claimStateFor(self:GetCharacterKey())
    sweepInbox(self)
end

--- Book the invoices sweeps held for want of a realm, once one is known (MailHistory.lua runs
--- it at login and at the realm edge; a sweep with a realm books them first itself).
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

--- How many invoices wait in the journal to be booked, how many its bound dropped, and
--- whether a purchase is among them.
function BBB:HeldInvoiceCount()
    local store = HELD.store(false)
    if not store then return 0, 0, false end
    local buyer = false
    for _, held in ipairs(store.rows) do
        if type(held) == "table" and held.t == "buyer" then buyer = true end
    end
    return #store.rows, faultCount(store.dropped), buyer
end

-- What the invoice pass has seen this session, for the Ledger footer, /bbb probe and the
-- suite: counts and one word about the reader, nothing a money figure or a counterparty
-- could hide in. Session-scoped (diagnostics about a client, not evidence), except
-- `unkeyableNoServerClock`, which Ledger.lua bumps too. `api` is "unread" before any sweep.
function BBB:MailInvoiceState()
    return {
        api = type(self.ledgerInvoiceApi) == "string" and self.ledgerInvoiceApi or "unread",
        wired = mailboxFrame ~= nil,
        arityFaults = faultCount(self.ledgerInvoiceArityFaults),
        tempInvoicesSeen = faultCount(self.ledgerTempInvoicesSeen),
        unkeyableNoServerClock = faultCount(self.ledgerUnkeyableObservations),
        returnsUnreconciled = faultCount(self.ledgerReturnsUnreconciled),
        rows = faultCount(self.ledgerInvoiceRows),
        refused = faultCount(self.ledgerInvoiceRefusals),
        claimedByGuidedBuy = faultCount(self.ledgerInvoicesClaimed),
        -- Held for want of a realm (stored, not session-scoped), and dropped past the bound.
        held = (self:HeldInvoiceCount()),
        heldDropped = select(2, self:HeldInvoiceCount()),
    }
end
