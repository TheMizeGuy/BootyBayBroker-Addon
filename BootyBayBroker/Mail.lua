-- Mail.lua — captures the copper AND the items sitting in this character's mailbox,
-- and observes the auction-house INVOICES that mailbox carries.
--
-- The sold->collected window is the one interval in which a seller's value is
-- invisible to every lane at once (#325). The owned-auction row DROPS OUT of the
-- client's list the moment the server hands the proceeds to mail, the items left the
-- bags when the auction was posted, and GetMoney() does not count the copper until
-- the player physically collects it — so for that whole window the record is short of
-- both. It is not a narrow window either: Blizzard delays auction proceeds by an hour
-- at minimum and a returned mail sits for thirty days, so an active seller's recorded
-- net worth is simply wrong for most of the time they are playing.
--
-- This file closes BOTH halves of that hole. The gold half came first (#325); the ITEM
-- half was parked as #173's scope question and then deferred by conductor ruling
-- ESC-04, until the owner answered it on 2026-09-25: asked whether items and gold
-- sitting in the mailbox should count in the character's inventory and totals the way
-- TSM counts them, the answer was "Yes, track mail contents". So the sweep below also
-- reads every attachment slot of every mail it walks (`GetInboxItem`) and banks what
-- it found as `entry.mail` — see THE ATTACHMENT PASS below for what counts and what
-- does not.
--
-- THE ITEM READING IS LOCAL. It feeds `/bbb characters`, Locations.lua's `mail` block
-- (and through it the crafting bill of materials) and the helper's own Characters
-- page; it is never uploaded. The ingest contract says mail-attachment items are not
-- collected and the server resolves the `mail` location as not collected, so the
-- helper sends the `mail` location block exactly as it always has
-- (desktop/src-tauri/src/savedvars_locations.rs) and the characters upload carries no
-- field for it.
--
-- THE INVOICE PASS, AND WHY IT LIVES HERE RATHER THAN IN Ledger.lua. An auction-house
-- invoice is the one client-side source that says "this was a sale, for this much,
-- minus this consignment" — and it is destroyed by use: `GetInboxInvoiceInfo` answers
-- only while the mail is UNREAD. Observing it needs a bounded walk of the open inbox,
-- which is exactly the walk below, so the pass is a PASSENGER on it: one extra client
-- call per mail, on a tuple the header read already returned, inside the same 0.5 s
-- leading-edge throttle and behind the same single `MAIL_INBOX_UPDATE` registration.
-- A second observer would have to register that event again, or re-walk the same
-- hundred mails inside the window the mail UI is rebuilding.
--
-- ONE OBSERVER, TWO SEAMS THAT WIRE IT. The walk is wired by `BBB:InitMail`, which
-- Core runs under either gold arm, and by `BBB:InitMailInvoices`, the ledger's own
-- arm, which Core runs on every flavor behind no consent at all — beside
-- `InitAHBuyInvoices` and for the reason that one gives. The invoice capture is
-- local and unconsented by design (Ledger.lua's header: an unread invoice is
-- destroyed by use, so the store writes observations always and only the helper's
-- DRAIN is gated), so a walk that ran only under the characters or local-gold grant
-- gated the ledger on another lane's consent, which ADR 0022 D5 forbids — and lost
-- every sale such a player collected by hand, for good. Both seams wire the SAME
-- private event frame and the same state machine, so granting both costs one walk.
--
-- A PRIVATE FRAME, NEVER AceEvent, for the reason AHBuy.lua and AHCancel.lua give:
-- AceEvent binds ONE callback per (addon, event), so an AceEvent registration here
-- either replaces or is replaced by every other module that wants a mail event
-- (Locations.lua's fan-out listeners, the mail dock), and which one survived used to
-- depend on the order Core happened to wire them in.
--
-- What it does NOT do: decide anything about admissibility. `Ledger.lua` owns the
-- store, the eight-kind gate, the seen-set, the caps and the retention; this file is a
-- TRIGGER that decides WHEN a row exists and what its identity is. The seam is
-- `BBB:RecordLedgerObservation`, and it is the only one.
--
-- IDENTITY IS FROZEN HERE AND HASHED NOWHERE. The addon ships no hash primitive: it
-- joins the eleven pre-image components with the RECORD SEPARATOR and stores the
-- string; the helper computes `sha256_hex` at upload. Two consequences the code below
-- depends on — a stored bucket is NEVER recomputed (a drifting `daysLeft` would
-- otherwise re-key an entry and mint a second row for one sale), and a row is emitted
-- only when `GetServerTime` ITSELF answered, because `BBB:ServerNow()` falls back to a
-- display clock hours off realm time and a display clock is not an identity clock.
--
-- PRIVACY, stated where a later edit will read it. The mail's SENDER and SUBJECT are
-- pre-image components and live nowhere else — they are safe to key on for exactly one
-- reason, which is normative rather than incidental: the pass runs only over rows whose
-- `invoiceType` is `buyer` or `seller`, and an auction-house invoice's sender is the
-- auction house, never a player character. The counterparty's name (`playerName`), the
-- mail BODY and the delay's `etaHour`/`etaMin` are read by the CLIENT and stored
-- nowhere at all. Do not promote any of them to a stored field: the disclosure copy
-- promises no counterparty name is stored or hashed, and `test_mail_invoices.lua`
-- asserts it over the whole file's key set.
--
-- Inbox data exists only while the mailbox frame is OPEN, which makes this
-- Inventory.lua's bank problem again. The machinery is therefore the SAME machinery,
-- shape for shape: a `mailOpen` belief that only MAIL_CLOSED and PLAYER_ENTERING_WORLD
-- retract, a LEADING-EDGE throttle on MAIL_INBOX_UPDATE (which re-fires once per mail
-- while a player collects a full inbox), a close-time flush of whatever that window
-- deferred, and trust gates so a read that answered nothing never erases a stored
-- value. The one thing it does NOT copy is the bank's RAM cache: a copper sum has
-- nothing to merge with, so the sweep writes the record directly and there is no
-- second copy to keep honest across a session boundary.
--
-- Three fields land beside `gold`, never a sub-table — the wire slice this feeds is
-- `CharacterSnapshot.gold`, so the on-disk shape stays flat for the same reason:
--   mailGold          — copper summed over the mails the client answered for
--   mailGoldAt        — when that sum was read (omitted on a clockless client)
--   mailGoldTruncated — the sum does NOT cover every mail this character holds
-- and the item reading is ONE sub-table beside them, because it is rows:
--   mail = { at, truncated, items = { {itemId, count}, ... } }
--   at        — when the inbox was read: the same stamp as mailGoldAt, so the two
--               readings of one sweep cost the file one literal (omitted when clockless)
--   truncated — the items do NOT cover every attachment this character holds: the
--               gold sum's own three causes, or an attachment that would not answer, or
--               the MAIL_ITEMS_MAX cap. Always written, like mailGoldTruncated
--   items     — one row per distinct item id, stacks merged, cash-on-delivery excluded
--
-- CONSENT: mail gold IS gold, so it rides the gold tier — EnsureCharacterEntry(true),
-- exactly as Gold.lua does — and that gate sits at the WRITE, not at the wiring: a
-- sweep the ledger's arm drove on a client that granted no gold tier walks, files its
-- invoices and writes no gold record at all.
-- What the gold trio stores is a copper amount and a stamp: no sender, no subject, no
-- item, no attachment — the same identity + gold + timestamp shape the local-only tier
-- is defined as. Neither ApplyCollectionPolicy's downgrade loop nor
-- EnsureCharacterEntry's else-arm clears those three, and both say so out loud beside
-- the fields they DO clear, so the treatment cannot be read as an oversight.
-- Mail ITEMS are inventory, not gold, so `mail` rides the FULL characters grant the way
-- Inventory.lua's rows do: written only when CharacterCollectionAllowed holds, and
-- cleared by both of those paths with `inventory` and `auctions`. No sender, subject or
-- mail identity is stored with them — a row is an item id and a count.

local ADDON_NAME, BBB = ...

-- Smallest gap between two full inbox sweeps while the mailbox is open, and a mirror
-- of Inventory.lua's BANK_RESCAN_THROTTLE for the same reason: MAIL_INBOX_UPDATE
-- coalesces ONE change, not a burst of them, so a player emptying a full mailbox fires
-- it once per mail collected. A hundred header reads per firing across a hundred
-- firings is 10,000 client calls inside the few seconds the mail UI is itself
-- rebuilding. Short
-- enough that a single collected mail still re-reads within the visit, long enough
-- that a machine-speed "collect all" collapses into a handful of sweeps.
BBB.MAIL_RESCAN_THROTTLE = BBB.MAIL_RESCAN_THROTTLE or 0.5 -- seconds

-- Hard ceiling on how many mails one sweep will walk, and the size of the LARGEST
-- inbox a client holds: the legacy mail frame (Vanilla, TBC, MoP Classic) holds at
-- most the 50 mails the server sends, while the modern engine's — Retail and WoW
-- Forever — holds up to 100 (`MAX_INBOX_SIZE` in Blizzard's MailFrame.lua on the live
-- and forever branches, which keeps calling CheckInbox until it does). It was 50 on
-- every client once, and on the modern ones that left mails 51 to 100 out of the gold
-- sum and out of the invoice pass while marking a mailbox the client had shown in
-- full as a slice. So a healthy client never reaches this; it exists because
-- `numItems` is a LIVE client read feeding a `for` bound, and this file's whole
-- doctrine is that a client answer is evidence rather than truth. A garbage answer
-- must cost a bounded walk and an honest `truncated`, not a spin inside an event
-- handler that swallows nothing because nothing raises.
BBB.MAIL_MAX_MAILS = BBB.MAIL_MAX_MAILS or 100

-- Distinct items one character's MAILBOX reading may keep (`entry.mail.items`, one row
-- per item id, stacks merged). A budget term, billed per character in Collectors.lua's
-- AGGREGATE BUDGET block: 120 characters at this cap are 180,960 parser values, and the
-- rows are what the helper retains of them on every read of the account file, beside the
-- three WoW Forever sweeps its parse budget is sized for. The structural bound is the
-- inbox times its attachment slots (100 x 16 on the modern clients), and a mailbox that
-- holds that many DIFFERENT items is not one anybody keeps: returned auctions are one
-- stack a mail and posted materials repeat. Past the cap the reading keeps the first
-- items it met and says `truncated`, which is the honest word for a slice.
BBB.MAIL_ITEMS_MAX = BBB.MAIL_ITEMS_MAX or 500

-- The wire's own ceiling for a copper amount: `Copper` is a non-negative SAFE integer
-- on both readers, so a cell (or a sum) at or past 2^53 is a value no consumer accepts
-- and storing it costs the field silently. Bounded here rather than left to the reader
-- for the reason Gold.lua bounds its own read: what is destroyed is the last known
-- good value, and the reader cannot tell that it was destroyed.
local MAX_COPPER = 2 ^ 53

-- ── The invoice pass's own constants ────────────────────────────────────────
--
-- File-local, every one of them, for the reason Ledger.lua keeps its structural
-- ceilings file-local: `AppData.lua` is desktop-written Lua executed in the addon
-- sandbox and loads after this file, so a constant published on BBB is a constant it
-- can move — and every one of these decides what an observation's IDENTITY is.

-- The tail `GetInboxInvoiceInfo` answers with when it answers at all. The gate that
-- stops a DRIFTED tuple writing shifted money into a money row: `count` is the
-- eleventh return, so an eleven- or thirteen-return client would put a deposit where
-- a quantity belongs. Probe.lua pins the same number against the same API.
local INVOICE_ARITY = 12

-- The observation identity's own vocabulary (spec 02 §5.7b, spec 06 §5.5), and the
-- three values a second implementation must reproduce byte for byte. `\30` is the
-- RECORD SEPARATOR and not `|`: an item link is full of pipes and a subject can carry
-- one, so a pipe-joined pre-image can be shifted by ordinary data. The absent
-- consignment joins as the three bytes `tostring(nil)` produces, which is the contract
-- `support/ledger_vectors.lua` and the helper's reader both hold.
local INVOICE_SEPARATOR = "\30"
local INVOICE_ABSENT_COMPONENT = "nil"
local INVOICE_BUCKET_SECONDS = 300

-- The two localized strings that reach the key. Bounded because a garbage answer must
-- cost a bounded string rather than a megabyte concatenated inside the mail UI's own
-- rebuild — and generously, since the store's own pre-image ceiling (256 UTF-16 units,
-- the helper reader's measure) is the binding one and refuses anything this would have
-- let through. Four bytes a unit, so no spelling the store would admit is cut here: at
-- 128 bytes a ruRU sale's subject — two bytes a Cyrillic character — was refused.
local MAX_INVOICE_TEXT_BYTES = 1024

-- The item name's own cheap guard, four bytes for each of the store's
-- `MAX_LEDGER_ITEM_NAME_UNITS`, which is the binding bound and drops a name the wire
-- cannot carry while keeping the row. A name past this is DROPPED rather than fatal:
-- the name is optional on the wire (the server catalogue resolves the id), and losing
-- the Item cell is a smaller loss than losing the money.
local MAX_INVOICE_ITEM_NAME_BYTES = 256

-- What the invoice reader answered, as a closed set. Each is a distinct client fact
-- with a distinct player-visible consequence, and collapsing any two of them is how a
-- ledger comes to report zero sales for a client it never successfully asked.
local INVOICE_ABSENT = "absent"           -- no such global
local INVOICE_NOT_CALLABLE = "not_callable"
local INVOICE_RAISED = "raised"           -- the call threw
local INVOICE_ARITY_FAULT = "arity"       -- it answered, with a tail that is not twelve
local INVOICE_NONE = "no_invoice"         -- it answered nil: an ordinary mail, not a fault

-- The third `invoiceType` the client can answer, and the one that is COUNTED and NEVER
-- BOOKED: under the placeholder reading one sale produces a temp invoice now and the
-- real one an hour later — two mails, two expiry instants, two rows for one sale, with
-- nothing on the wire to collapse them.
local INVOICE_TEMP = "seller_temp_invoice"

-- The highest occurrence ordinal a stored row admits. Ledger.lua's invoice cells
-- refuse one past 64, so a probe that walked further could only arrive at an identity
-- the store would refuse to file.
local MAX_INVOICE_OCCURRENCE = 64

-- How many retired identities one session remembers (see `invoiceRetired` below).
-- In RAM and per character (the ledger store keeps its own, smaller, bounded copy
-- across a reload): a session that takes more identical sales than this
-- within one 300 s bucket family is far outside the case the memory exists for, and
-- the bound is what keeps a garbage session from growing a table without limit.
local MAX_INVOICE_RETIRED = 256

-- Monotonic seconds for the rescan throttle, the same reader as Inventory.lua's twin:
-- GetTime (frame clock) is preferred, then the coarse wall clock, then 0 so a client
-- — or a test — with neither still runs. A constant clock simply routes every rescan
-- through the timer instead of taking the leading edge, which is slower but never
-- lossy.
--
-- CALLABILITY, NOT TRUTHINESS (#308). Both are globals a co-resident addon or
-- AppData.lua (desktop-written, executed as ordinary addon Lua) can assign over, and a
-- probe that CALLED whatever truthy value it found raised inside the mail handler and
-- cost every capture of the visit. A non-function reads as absent, a raising call or
-- a non-number or NaN answer as no reading, and the next rung is asked.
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

-- ALL character-scoped RAM-only state, in ONE table so claimStateFor can reset it as a
-- SET rather than a field at a time — the discipline Inventory.lua's own reset learned
-- the hard way, where naming the fields individually missed `bankOpen` and a frame left
-- open across a character switch authorised reading containers that answer nothing.
-- These are module locals, so they survive a character switch inside ONE addon load and
-- their correctness otherwise rests entirely on WoW tearing the Lua VM down between
-- logins, which nothing here asserts.
--   mailOpen    — the mailbox frame is open, so the inbox is readable. A BELIEF, not
--                 an observation: only MAIL_CLOSED and PLAYER_ENTERING_WORLD retract
--                 it, and InitMail refuses to inherit it across a re-init.
--   inboxVouched — a MAIL_INBOX_UPDATE has landed since this visit's MAIL_SHOW, so the
--                 client has built the list. The two SECONDARY rescan triggers (a take,
--                 return or delete reported by MAIL_SUCCESS or CLOSE_INBOX_ITEM) sweep
--                 only behind it: MAIL_INBOX_UPDATE is the vouching event this lane
--                 has, and an echo arriving before it must not read the unanswered list.
--   rescanAt    — nowSeconds() of the last sweep the throttle bounds. Stamped on the
--                 ATTEMPT, successful or not: a sweep that ends in a trust bail cost
--                 the same client calls. Cleared per visit by OnMailShow, so the
--                 visit's first inbox update never starts inside a window the previous
--                 visit opened.
--   rescanArmed — a sweep was suppressed by the throttle and a timer is queued for it.
--                 OnMailClosed flushes it before dropping mailOpen, so a mail collected
--                 inside the window still reaches the record. Cleared ONLY by a sweep
--                 that actually WROTE (or by the close, which ends the visit): a sweep
--                 that bailed has not answered the deferral and must not consume the
--                 arm both recoveries run on.
--   invoicePresent — the invoice pre-images the mails of the LAST sweep held, as a
--                 set, or nil before this session's first sweep (see
--                 resolveInvoiceIdentities for what it buys and why nil is distinct).
--   invoiceRetired — the pre-images whose mail left the inbox this session, observed
--                 as absent by a sweep that covered every mail, or by the sweep after
--                 the player's own take of it (invoiceTakes). A retired identity is
--                 never held again, so an identical sale arriving later is its own
--                 row. Bounded FIFO through invoiceRetiredOrder, and mirrored into the
--                 ledger store (`BBB:RetireLedgerObservation`) so a /reload does not
--                 forget it (LEDG-01).
--   invoiceVisible — of invoicePresent, the pre-images a MAIL held in the last sweep
--                 (not carried forward past a truncated one), each against its tuple
--                 and its bucket: the identities a take can have removed.
--   invoiceTakes — per tuple, then per expiry bucket, the takes of such a mail this
--                 VISIT that no absence has answered yet, each credited to the tuple the
--                 taken mail itself carried at the take and the bucket its expiry read
--                 in then (noteInvoiceTake). Cleared at the close, so a take the server
--                 never applied cannot retire a mail the inbox merely stopped showing.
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
    }
end

local state = freshState(nil)

-- Discard RAM-only state captured under a different character. Nothing is lost: the
-- stored mailGold is a persisted field rather than a cache, and the next mailbox visit
-- rewrites it from live headers.
local function claimStateFor(key)
    if not key or key == state.owner then return end
    state = freshState(key)
end

-- A COUNT the client just answered with, held to the shape a count can have. Not
-- Inventory.lua's storedCount — that one reads values back off DISK and is bounded by
-- INT4 because the wire's item tuple is — while these two never leave this file: they
-- bound a `for` loop and decide one boolean. What they share is the part that matters,
-- and it is why this is not a bare `tonumber`: `tonumber` hands `0/0` and `1/0` straight
-- back and both are TRUTHY, so `for i = 1, nan` runs zero times (every comparison
-- against a NaN is false) while `for i = 1, inf` never ends at all — inside an event
-- handler, where nothing raises and so nothing reports.
local function readCount(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

-- A COPPER amount the client just answered with. Gold.lua's CaptureGold rule, plus the
-- two clauses a SUM needs that a single balance does not:
--   * INTEGRALITY. GetMoney answers an integer and CaptureGold can take that on trust;
--     here up to a hundred cells are added together, so one fractional answer poisons a
--     total that the wire (`Copper` = non-negative safe integer) then refuses — and a
--     refused FIELD is silent where a refused record at least disappears visibly.
--   * A CEILING. `tonumber` accepts 1e300, which is finite and passes every other
--     clause; added into a sum it produces a number no reader will take.
-- 0 is admitted, unlike the clock rule this shares its shape with: a mail carrying no
-- money is the ordinary case, not a failure.
local function readCopper(value)
    local c = tonumber(value)
    if not c or c ~= c or c < 0 or c >= MAX_COPPER then return nil end
    if c ~= math.floor(c) then return nil end
    return c
end

-- ── The attachment pass ─────────────────────────────────────────────────────
--
-- The item half of the sweep (the owner's 2026-09-25 answer, header above), and a
-- PASSENGER on the same walk for the reason the invoice pass is one: the mails are
-- already being walked inside one throttled sweep, so reading their attachment slots
-- there costs no second walk and no second event registration.
--
-- WHAT COUNTS. Every attachment of every mail whose header answered, EXCEPT:
--   * a CASH-ON-DELIVERY mail's. Its attachments are not the player's until the
--     charge is paid, and the charge is paid BY taking them (the take call settles it;
--     Blizzard's COD_CONFIRMATION dialog is only its own UI in front of that call). It
--     is detected the way Blizzard's own inbox detects it — the header's sixth return,
--     `CODAmount`, above zero (MailFrame.lua's InboxFrame_Update and OpenMail_Update on
--     the forever and classic branches, `if CODAmount > 0`) — which is the same cell
--     the gold sum already skips the mail's copper on. A skipped COD mail is the
--     reading's DESIGN, not a hole in it, so it never marks the reading truncated.
--   * a CURRENCY attachment (`isCurrency`, the seventh return). Its id is a currency
--     id, not an item id, and counting it would put a stranger's item under the
--     number.
-- A returned mail's attachments DO count: a returned or expired auction is the
-- player's own stock coming home, which is exactly the item a seller is missing.
--
-- HOW A SLOT IS READ. `GetInboxItem(index, slot)` answers `name, itemID, texture,
-- count, quality, canUse, isCurrency` on every branch (Blizzard's OpenMail_Update, the
-- forever and classic MailFrame.lua), and Blizzard probes each slot with
-- `HasInboxItem(index, slot)` first, over `ATTACHMENTS_MAX_RECEIVE` slots (16 on every
-- branch). The same here, feature-detected and pcall'd: HasInboxItem answering false
-- is an empty slot and costs no read; where it is absent the read itself decides.
-- The id comes from the read's `itemID`, and only where that is missing from
-- `GetInboxItemLink` (the capability matrix's [H] getter) through Containers.lua's link
-- parser. A slot that is occupied and names nothing — the item's data not cached yet,
-- a count out of contract — is not a zero: the reading is marked truncated and the
-- slot is not guessed at.
--
-- BOUNDED THREE WAYS: the mail walk by MAIL_MAX_MAILS, the slots by the published
-- receive maximum clamped to 16, and — per mail — by the header's own `itemCount`,
-- which ends the slot walk once that many attachments were seen, so an ordinary mail
-- with one returned auction costs one read rather than sixteen. The rows by
-- MAIL_ITEMS_MAX distinct items.
local MAX_ATTACHMENT_SLOTS = 16

-- The item id and count bounds the stored rows are held to: the wire's INT4, which is
-- what the helper's reader (savedvars.rs) and every other stored item row in this addon
-- admit. A merged count is CLAMPED there rather than wrapped, Locations.lua's rule.
local MAX_ITEM_CELL = 2147483647

-- A cell that must be a positive whole number in the INT4 range, or nil.
local function itemCell(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 1 or n > MAX_ITEM_CELL or n ~= math.floor(n) then return nil end
    return n
end

-- The slots a mail is walked over: the client's own receive maximum where it publishes
-- a usable one, never more than 16, and 16 where it publishes nothing — the minimum of
-- the two, as spec 07's ATTACHMENTS_MAX_RECEIVE row states.
local function attachmentSlots()
    local published = tonumber(_G.ATTACHMENTS_MAX_RECEIVE)
    if published and published == published and published >= 1
        and published == math.floor(published) then
        return math.min(published, MAX_ATTACHMENT_SLOTS)
    end
    return MAX_ATTACHMENT_SLOTS
end

-- Everything one sweep's attachment pass needs, or nil when this client publishes no
-- attachment reader — in which case the sweep writes no item reading at all, and a
-- stored one stands: a client that cannot say what is in the mail has not said
-- "nothing".
local function openAttachmentPass()
    if type(_G.GetInboxItem) ~= "function" then return nil end
    return {
        slots = attachmentSlots(),
        cap = math.max(0, math.floor(BBB.StoredBound(BBB.MAIL_ITEMS_MAX, 500))),
        counts = {},
        order = {},
        -- The reading does not cover every attachment the walk met.
        partial = false,
        -- A client that raises on one slot raises on them all, so the first raise
        -- disarms the rest of the walk, the invoice pass's rule.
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
        -- Nothing answered. An empty slot where the probe could not say otherwise; an
        -- occupied one the client has not resolved yet where it said there was an item.
        return occupied and "unnamed" or "empty"
    end
    if isCurrency then return "currency" end
    local id = itemCell(itemID) or linkedItemId(index, slot)
    local n = itemCell(count)
    if not id or not n then return "unnamed" end
    return "item", id, n
end

-- Merge one attachment into the reading, clamped rather than wrapped. A new id past
-- the cap is a slice the reading states, never a silent drop.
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

-- Walk one mail's slots. Called only for a mail whose header answered and whose
-- CODAmount is zero.
local function observeAttachments(pass, index, rawItemCount)
    if not pass.readable then
        pass.partial = true
        return
    end
    local want = readCount(rawItemCount)
    if want == 0 then return end
    local seen = 0
    for slot = 1, pass.slots do
        if want and seen >= want then break end
        local kind, id, n = readAttachment(index, slot)
        if kind == "raised" then
            pass.readable = false
            pass.partial = true
            return
        end
        if kind ~= "empty" then
            seen = seen + 1
            if kind == "item" then
                addMailItem(pass, id, n)
            elseif kind == "unnamed" then
                pass.partial = true
            end
        end
    end
    -- The header counted attachments the slots did not show: the reading is a slice.
    if want and seen < want then pass.partial = true end
end

-- The reading's rows, in the order the walk met each item.
local function attachmentRows(pass)
    local rows = {}
    for i, id in ipairs(pass.order) do rows[i] = { id, pass.counts[id] } end
    return rows
end

-- Whether the FULL characters grant holds for the region this client uploads under:
-- the predicate EnsureCharacterEntry decides `inventory` on, asked through the same two
-- accessors. Feature-detected and pcall'd like every other cross-file read here, and
-- false for anything but a readable yes, because the item reading is the one half of
-- this sweep the local-only gold tier does not cover.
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

-- One fault counter, held to the shape a counter can have. The NaN/infinity clauses
-- are the idiom every counter in this addon carries: a NaN is truthy and defeats
-- arithmetic forever, and an infinity absorbs every later increment, so a fault
-- counter poisoned once would report a healthy client for the rest of the session.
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

-- A string a pre-image component may be. Empty is refused as well as absent: the
-- client answers `""` for identity it has not resolved yet, and `""` is TRUTHY in Lua,
-- so a presence test would key a sale under a blank realm.
local function componentText(value, maxBytes)
    if type(value) ~= "string" then return nil end
    if #value == 0 or #value > maxBytes then return nil end
    return value
end

-- One of this addon's OWN accessors, feature-detected and pcall'd like every client
-- read here. A scoped copy of the addon table may not carry the method, and an
-- accessor that raises inside a mailbox sweep would take the sweep — and with it the
-- gold capture — down.
local function addonAnswer(self, name, ...)
    local f = self[name]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok then return nil end
    return value
end

-- pcall's results WITH the arity. `select("#", ...)` is the only way to tell a
-- twelve-return client from an eleven-return one whose twelfth cell is nil, and it has
-- to be taken AT the call — a table built from the results has already lost it.
local function countedCall(...)
    return select("#", ...), ...
end

-- Read one inbox slot's invoice, arity-gated.
--
-- Through BBB.ClientCallAll like every other client read in this file, so an absent
-- global, a non-callable one and a raising one all answer alike — but they answer with
-- DIFFERENT reasons, because the Ledger footer says something different for each.
--
-- The two shapes a careless reader collapses are kept apart deliberately: a nil
-- `invoiceType` is documented for a mail that carries no invoice, which is the ordinary
-- state of most of a mailbox, so counting it as drift would light the fault counter on
-- every letter a player ever received; a non-nil answer with a tail that is not twelve
-- IS a fault, and a refusal rather than a guess.
--
-- `playerName`, `moneyDelay`, `etaHour` and `etaMin` are destructured into throwaways
-- and never leave this function. The first is the counterparty and is never stored or
-- hashed (see the file header); the other three are the API-level statement of the
-- >= 1 h proceeds delay, for which the store's thirteen packed cells have no room —
-- so carrying them would be a payload field no reader could ever see.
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

-- A bookable invoice's cells, normalized once for the two readers that must agree on
-- them to the byte: a sweep (observeInvoice) and a take (noteInvoiceTake). `tuple` is
-- the pre-image's components 4 to 10, sender to consignment, with the separators either
-- side: everything the mail itself carries except its expiry. Nil when any cell is out
-- of contract; the sweep counts that as a refusal, and a take just credits nothing.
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

-- The SERVER clock an identity is keyed on, or nil: a display clock is not an identity
-- clock, and a garbage answer must not key a sale.
local function identityClock()
    local serverNow = BBB.ClientCall(_G.GetServerTime)
    if type(serverNow) ~= "number" or serverNow <= 0 or serverNow ~= math.floor(serverNow) then
        return nil
    end
    return serverNow
end

-- The expiry instant a header's `daysLeft` names at `serverNow`, and the 300 s bucket it
-- falls in, or nil for a reading out of contract. The one derivation for the two readers
-- that must agree on it, a sweep (observeInvoice) and a take (noteInvoiceTake).
-- `daysLeft` counts down to a FIXED instant, so that instant is stable across reloads
-- while `daysLeft` is not, which is why the key is built from the expiry rather than
-- from anything about arrival.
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
-- The three client calls that empty a mail. A take is not a retirement by itself — a
-- take the server refuses leaves the mail where it was — but the sweep after it can read
-- the taken mail's absence as a collection even where the inbox is truncated, which is
-- the one case an absence alone can never prove (see resolveInvoiceIdentities).
local INVOICE_TAKE_CALLS = { "TakeInboxMoney", "TakeInboxItem", "AutoLootMailItem" }

-- Which of them this load has hooked. A post-hook cannot be removed, so each is hooked
-- once per load. Core's login seam installs them (BBB:InitMailInvoices, at PLAYER_LOGIN),
-- so a collector addon that copies a take call into a local of its own at its enable or
-- at MAIL_SHOW copies the hooked one; the first invoice pass asks again only as the net
-- for a build whose seam did not run. One that copied it earlier, at its file's load,
-- holds the unhooked original, and its takes are not credited (spec 02 §5.7b).
local invoiceTakesHooked = {}

-- A take of the mail at `index`, whoever made it — the player, Blizzard's Open All, a
-- bulk collector, or this addon's own mail adapter. Credited to the identity the ledger
-- books the mail by: the FULL tuple it carries at the take (sender, subject, count, bid,
-- buyout, deposit and consignment) and the bucket its expiry falls in, read from its
-- live header and invoice against the server clock exactly as a sweep reads them. A
-- post-hook runs as the call returns, before the server's answer reaches the inbox, so
-- the cells still describe the mail being taken; a client that had already cleared the
-- mail answers no bookable invoice there, and the take goes uncredited, which is the
-- old carry and never a wrong credit.
--
-- Never the tuple the LAST sweep read at that index: sweeps are throttled and bulk
-- collectors are not, so the list has often moved since, and two sales of one item at
-- two prices share a sender and a subject. Nor the tuple alone: a relisting seller's
-- sales of one stack at one price share every cell but the expiry. Crediting the wrong
-- mail left the taken mail's identity carried (an identical later sale then took it and
-- was never booked) and a credit that could retire a mail still sitting in the mailbox.
-- Only an identity the last sweep showed a mail holding is credited — of the take's
-- tuple, a bucket either side at most, the drift a sweep itself adopts across — and never
-- more takes of it than that sweep showed such mails.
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

-- Post-hook the take calls, feature-detected one by one: hooksecurefunc raises on a
-- name the client does not publish, and a raise inside a take the player made would
-- reach Blizzard's mail UI, so the hook body is contained as well.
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

-- Everything ONE sweep's invoice pass needs, or nil when this sweep observes nothing.
--
-- Three of the four bails cost the sweep nothing and lose nothing: the lane's kill
-- switch is off, `Ledger.lua` is not on this build, or the client publishes no invoice
-- reader — and in every case the mails stay unread, so the next sweep on a client that
-- can answer observes them all. The fourth is IDENTITY: the realm and character
-- accessors answer nothing between LOADING_SCREEN_ENABLED and LOADING_SCREEN_DISABLED,
-- and a sale keyed under a blank realm is worse than a sale observed one sweep later.
--
-- The SERVER clock is read here rather than per mail (one call, not a hundred) and a nil is
-- carried rather than bailed on: a client with no `GetServerTime` still has to COUNT
-- the invoices it could not key, which is what the footer and `/bbb probe` show.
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

    -- Fail-closed identity, exactly as GetUploadRealmName's own contract states: the
    -- display placeholder ("UnknownRealm") is renderable but is not a realm, and
    -- GetRealmKey would happily key a sale under it.
    if not addonAnswer(self, "GetUploadRealmName") then return nil end
    local realmFactionKey = componentText(addonAnswer(self, "GetRealmKey"),
        MAX_INVOICE_TEXT_BYTES)
    if not realmFactionKey then return nil end
    local characterName = componentText(BBB:GetPlayerName(),
        MAX_INVOICE_TEXT_BYTES)
    if not characterName then return nil end

    return {
        realmFactionKey = realmFactionKey,
        characterName = characterName,
        serverNow = identityClock(),
        -- A client that refuses ONE invoice read refuses them all, so the first raise
        -- disarms the rest of the walk: a hundred throwing pcalls inside the mail UI's own
        -- rebuild buy nothing that the first one did not already say.
        readable = true,
        -- The sweep did not cover every mail FOR INVOICE PURPOSES. A separate fact
        -- from the gold sum's own `truncated` — a drifted tuple or an unreadable
        -- expiry costs invoice coverage while the copper still adds up — and it rides
        -- the rows this sweep does emit, which is what `inboxTruncated` means.
        partial = false,
        -- Every bookable invoice the walk read, in index order, with its identity
        -- still OPEN: which pre-image a mail holds depends on every other mail of the
        -- same sweep, so it is settled once the walk ends (resolveInvoiceIdentities).
        candidates = {},
        queued = {},
    }
end

-- The eleven components, as the two halves that do not move. Split so a mail costs one
-- concatenation per probe instead of eleven: the bucket is component 3 and the
-- occurrence is component 11, and those are the only two the probes vary. The second
-- half is the invoice's own tuple (invoiceCells), which a take credits by, with the
-- bucket.
local function preImageHalves(pass, cells)
    local S = INVOICE_SEPARATOR
    return pass.realmFactionKey .. S .. pass.characterName .. S, cells.tuple
end

-- Observe ONE mail. Called from inside the bounded walk, only for a mail whose header
-- answered, and it never touches the copper sum or any of the sweep's three gates.
local function observeInvoice(self, pass, index, sender, subject, attachedMoney,
                              rawDaysLeft, rawItemCount, wasReturned)
    if not pass.readable then return end

    local invoice, fault = readInvoice(index)
    if fault == INVOICE_RAISED or fault == INVOICE_ABSENT
        or fault == INVOICE_NOT_CALLABLE then
        -- One client, one answer: disarm the rest of the walk and count the fault once.
        -- The two non-raising shapes mean the global changed under us between the pass
        -- opening and this mail, so the reported reading is restated rather than left
        -- saying "present" for a reader that has since gone.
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
        -- No invoice on this mail, which is DATA and not a fault. A RETURNED mail
        -- still holding an attachment is the expiry-return class: indistinguishable
        -- from any other returned mail without matching localized subject text, which
        -- this addon never does, so it is recorded only once a `post_observed` row
        -- exists to reconcile it against — which arrives with the posting adapter.
        -- Counted meanwhile, so the Ledger renders "not recorded yet" over a real
        -- number instead of a zero that reads as "nothing expired".
        if wasReturned and (readCount(rawItemCount) or 0) > 0 then
            bumpFault(self, "ledgerReturnsUnreconciled")
        end
        return
    end

    if invoice.invoiceType == INVOICE_TEMP then
        bumpFault(self, "ledgerTempInvoicesSeen")
        return
    end
    -- The emitted set is {buyer, seller} and nothing else: an `invoiceType` this build
    -- does not know is a client fact nobody has read yet, not a sale to book.
    if invoice.invoiceType ~= "buyer" and invoice.invoiceType ~= "seller" then return end

    -- A BUYER invoice can have a second owner. A guided purchase that closed without
    -- in-window evidence is confirmed from this same invoice by AHBuy.lua, which books
    -- it as `purchase_observed`; booking it here as well counted one purchase twice
    -- (spec 04 §9.5a: "exactly one purchase_observed and never a second ledger event on
    -- either path"). The claim is AHBuy's to make and this file only asks: an absent
    -- accessor, any answer but `true`, or a raise leaves the invoice here, because the
    -- evidence is destroyed by use and a sale nobody claimed must not be guessed away.
    -- A claimed invoice takes part in the identity match below only as a HOLDER: an
    -- existing pre-image of its tuple that it holds is neither adopted by an identical
    -- mail nor retired while it sits in the inbox, and where it holds none it mints no
    -- ordinal, so the mails beside it are numbered as though it were not there. It is
    -- never BOOKED here.
    --
    -- The money the claim is asked about is `bid`, the AMOUNT PAID — what Blizzard's
    -- own buyer invoice shows on every branch. Never `buyout`: on WoW Forever a
    -- stackable's buyer invoice carries its COUNT in that cell (two Light Leather:
    -- bid 198, buyout 2), so no guided purchase ever matched and this lane booked
    -- its invoice a second time.
    local claimed = false
    if invoice.invoiceType == "buyer" then
        claimed = addonAnswer(self, "AHBuyClaimsInvoice", {
            invoiceType = invoice.invoiceType,
            itemName = invoice.itemName,
            count = readCount(invoice.count),
            bid = readCopper(invoice.bid),
            sender = sender,
            subject = subject,
            -- The header's expiry, which dates THIS mail: without it a later hand
            -- purchase of the same stack at the same price read as the one AHBuy
            -- already booked, and neither lane booked it.
            daysLeft = rawDaysLeft,
        }) == true
    end

    -- From here the mail IS a bookable invoice, so every later refusal is a LOSS and
    -- is counted as one — unless it was claimed, in which case nothing was this file's
    -- to lose and only the coverage fact is kept.
    if not pass.serverNow then
        -- The same counter Ledger.lua bumps for the same fact, so the footer and
        -- `/bbb probe` show one number rather than two halves of one.
        if not claimed then
            self.ledgerUnkeyableObservations =
                faultCount(self.ledgerUnkeyableObservations) + 1
        end
        return
    end

    -- The expiry the bucket is derived from (invoiceExpiry, which a take shares).
    local epoch, bucket = invoiceExpiry(pass.serverNow, rawDaysLeft)
    if not epoch then
        pass.partial = true
        if not claimed then bumpFault(self, "ledgerInvoiceRefusals") end
        return
    end

    local cells = invoiceCells(sender, subject, invoice)
    if not cells then
        -- A cell that is PRESENT and out of contract is not an absent one: refusing
        -- VISIBLY is the whole reason `payload.count` can stay required on the wire.
        pass.partial = true
        if not claimed then bumpFault(self, "ledgerInvoiceRefusals") end
        return
    end
    local count, bid, buyout = cells.count, cells.bid, cells.buyout
    local deposit, consignment = cells.deposit, cells.consignment

    local prefix, suffix = preImageHalves(pass, cells)

    pass.candidates[#pass.candidates + 1] = {
        prefix = prefix,
        suffix = suffix,
        bucket = bucket,
        claimed = claimed,
        details = {
            -- No `itemId`: resolving one in game means a linear scan of a name index
            -- keyed BY id, up to a hundred times per sweep inside the mail UI's own rebuild.
            -- The server catalogue resolves it, which it must already for the null-id
            -- path.
            itemName = componentText(invoice.itemName, MAX_INVOICE_ITEM_NAME_BYTES),
            count = count,
            bidCopper = bid,
            buyoutCopper = buyout,
            depositCopper = deposit,
            -- Absent stays absent, never 0: 0 is a client saying "this sale cost you no
            -- cut", and a Vanilla-economy client saying nothing is not that.
            consignmentCopper = consignment,
            attachedMoneyCopper = attachedMoney,
            -- An absent `commerceAuction` is a legacy client having no commodity
            -- category at all, not a client denying one — and `false` is what keeps
            -- such a client from being terminally malformed on a wire whose field is
            -- required.
            commodity = not not invoice.commerceAuction,
            invoiceType = invoice.invoiceType,
            -- The UNBUCKETED instant rides the payload so the server can reconcile a
            -- straddling pair with a tolerance instead of a hard edge.
            expiryEpoch = epoch,
        },
    }
end

-- ── Identity: which pre-image each mail of a sweep holds ─────────────────────
--
-- A pre-image is the eleven components: the tuple a mail carries, the 300 s bucket
-- its expiry falls in and an OCCURRENCE ordinal that tells identical mails apart. The
-- tuple and the expiry are the mail's own; the ordinal is the part a producer
-- assigns, and assigning it from a mail's position within the sweep (what this file
-- used to do) lost repeat sales two ways. A player who took sale A and then received
-- an identical sale B saw B re-derive A's spent ordinal and never be booked; and with
-- A still unread, a B whose expiry fell one bucket later probed A's bucket, found A's
-- pre-image and was skipped as though it were A drifting.
--
-- So identity is MATCHED rather than derived, once per sweep, in three passes over
-- every bookable invoice the walk read:
--   1. a mail holds the lowest EXISTING pre-image of its own tuple and bucket that no
--      other mail of this sweep already holds and that has not been retired;
--   2. a mail still unmatched may adopt such a pre-image one bucket either side —
--      the drift protection: `daysLeft` is coarse, so the same unread mail can read a
--      bucket off on a later sweep, and recomputing would re-key a sale the store
--      already holds — but only one the PREVIOUS sweep saw held (invoicePresent), so
--      a new mail can never adopt the identity of a mail that is gone; on a session's
--      first sweep there is no previous one, and the probe is as permissive as it
--      always was, because across a /reload a drifted mail and a new one are the same
--      observation;
--   3. every mail still unmatched is a new sale and takes the lowest ordinal of its
--      tuple and bucket that nothing has ever used — AFTER every retired one.
-- Pass 1 runs to completion before pass 2 begins, so a mail that is itself present
-- always keeps its own identity rather than losing it to a neighbour's adoption.
--
-- The previous sweep's set is what makes "taken" observable at all: a pre-image a mail
-- held last sweep and no mail holds now belongs to a mail that has left the inbox, and
-- it is RETIRED — when this sweep covered every mail, or when the player TOOK a mail of
-- that tuple and bucket since the last sweep (noteInvoiceTake). A truncated, refused or
-- partial sweep hides mails it was not handed, so its absences alone are not evidence and
-- carry forward instead: a sale booked twice would be the worse error. That caution is why
-- the take matters. A seller holding more mail than the client does never has a
-- complete sweep, and an identical sale arriving after a collection used to find the
-- collected one's identity still carried and hold it for good — a sweep that saw the
-- whole inbox later found the new mail holding it, so it was never booked (LEDG-01).
-- The retired set outlives the session in the ledger store, so a /reload between the
-- collection and the arrival costs nothing either.
local function resolveInvoiceIdentities(self, pass)
    local held = {}
    local previous = state.invoicePresent
    local seenCache = {}
    local function seen(preImage)
        local known = seenCache[preImage]
        if known == nil then
            known = addonAnswer(self, "LedgerObservationSeen", preImage) and true or false
            seenCache[preImage] = known
        end
        return known
    end
    -- Retired this session, or on an earlier one and still held by the store.
    local retiredCache = {}
    local function retired(preImage)
        if state.invoiceRetired[preImage] then return true end
        local known = retiredCache[preImage]
        if known == nil then
            known = addonAnswer(self, "LedgerObservationRetired", preImage) and true or false
            retiredCache[preImage] = known
        end
        return known
    end
    local function preImageOf(candidate, bucket, occurrence)
        return candidate.prefix .. tostring(bucket) .. candidate.suffix .. tostring(occurrence)
    end
    -- The lowest existing pre-image of (tuple, bucket) this mail may hold, walking the
    -- ordinals up to the first one nothing has ever used: identities are minted in
    -- ascending order, so a never-used ordinal is where the ones in use end. That holds
    -- only while nothing forgets a lower ordinal and keeps a higher one, which is why
    -- Ledger.lua's seen-set lets a family of identical sales go only as a whole (the
    -- capture floor and the FIFO bound alike).
    local function firstHoldable(candidate, bucket, needPrevious)
        for occurrence = 1, MAX_INVOICE_OCCURRENCE do
            local preImage = preImageOf(candidate, bucket, occurrence)
            local used = seen(preImage)
            if not used and not retired(preImage) then return nil end
            if used and not held[preImage] and not retired(preImage)
                and (not needPrevious or previous[preImage]) then
                return preImage, occurrence
            end
        end
        return nil
    end

    local candidates = pass.candidates
    for _, candidate in ipairs(candidates) do
        local preImage = firstHoldable(candidate, candidate.bucket, false)
        if preImage then
            candidate.holds = preImage
            candidate.holdsBucket = candidate.bucket
            held[preImage] = true
        end
    end
    for _, candidate in ipairs(candidates) do
        if not candidate.holds then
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
    for _, candidate in ipairs(candidates) do
        if not candidate.holds then
            if candidate.claimed then
                -- AHBuy owns it: no identity is minted and nothing is booked here.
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
                    -- Every ordinal the store admits is in use for this tuple and
                    -- bucket. Refused visibly, and the sweep no longer covers it.
                    pass.partial = true
                    bumpFault(self, "ledgerInvoiceRefusals")
                end
            end
        end
    end
    -- The identities a MAIL holds this sweep, each against its tuple and the bucket the
    -- identity itself carries (an adopted one's, not the mail's own reading): what the
    -- next sweep's settle and a take in between read (see freshState).
    local visible = {}
    for _, candidate in ipairs(candidates) do
        if candidate.holds then
            visible[candidate.holds] = { tuple = candidate.suffix, bucket = candidate.holdsBucket }
        end
    end
    return held, visible
end

-- Retire one identity. Bounded FIFO in RAM: past the bound the oldest retirement is
-- forgotten, which re-admits an identity nothing has held for longest rather than
-- growing a RAM table without limit. Handed to the ledger store too, whose own bounded
-- copy is what survives a /reload.
local function retireInvoice(self, preImage)
    addonAnswer(self, "RetireLedgerObservation", preImage)
    if state.invoiceRetired[preImage] then return end
    state.invoiceRetired[preImage] = true
    local order = state.invoiceRetiredOrder
    order[#order + 1] = preImage
    while #order > MAX_INVOICE_RETIRED do
        local oldest = table.remove(order, 1)
        state.invoiceRetired[oldest] = nil
    end
end

-- Spend one take credited to `tuple` at `bucket`, if there is one.
local function spendInvoiceTake(takes, tuple, bucket)
    local credits = takes[tuple]
    local left = credits and credits[bucket]
    if not left then return false end
    credits[bucket] = (left > 1) and (left - 1) or nil
    if next(credits) == nil then takes[tuple] = nil end
    return true
end

-- What this sweep saw held becomes the previous sweep for the next one, and what the
-- previous sweep saw held and this one does not is retired — on a COMPLETE sweep, or
-- against a take the player made since of a mail with that identity (see
-- resolveInvoiceIdentities): its tuple, and a bucket the take read within one of the
-- identity's own. Only an identity a MAIL held last sweep answers a take: one the last
-- sweep merely carried was already out of view, so the take was not of it. A family of
-- identical mails trades its identities lowest-first on every sweep, so a take answers
-- whichever member went missing, and never more members than it took. A take is spent on
-- an identity of the bucket it read before one a bucket over, so a read that straddled
-- an edge never takes the credit a neighbour's exact read needed.
-- Everything else an incomplete sweep carries forward unchanged: absence it could not
-- vouch for is neither a retirement nor forgotten.
local function settleInvoicePresence(self, held, visible, complete)
    local previous = state.invoicePresent
    local shown = state.invoiceVisible
    local takes = state.invoiceTakes
    if previous then
        local gone = {}
        for preImage in pairs(previous) do
            if not held[preImage] then gone[#gone + 1] = preImage end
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

-- Settle the sweep's identities and hand its new observations to the ONE admission
-- gate.
--
-- Deferred to here rather than emitted inside the walk because both halves need the
-- WHOLE sweep: identity is matched across every mail of it, and `inboxTruncated` is
-- not known until it ends. Truncation is a coverage fact on the row and never an
-- identity one: a seller holding more mail than the client holds (MAIL_MAX_MAILS) is
-- permanently truncated, and a design that only booked on a complete sweep would never
-- book another sale for them.
--
-- A sweep with no identity clock settles nothing: it keyed no mail, so it holds
-- nothing, and treating that as "every mail is gone" would retire the whole inbox.
local function flushInvoicePass(self, pass, truncated)
    if pass.serverNow then
        local held, visible = resolveInvoiceIdentities(self, pass)
        settleInvoicePresence(self, held, visible,
            not truncated and not pass.partial and pass.readable)
    end
    local partial = truncated or pass.partial
    for i = 1, #pass.queued do
        local details = pass.queued[i]
        details.inboxTruncated = partial
        local ok, recorded = pcall(self.RecordLedgerObservation, self,
            "sale_invoice_observed", details)
        if ok and recorded then
            bumpFault(self, "ledgerInvoiceRows")
        else
            -- The store refused it — a cap, a shape it does not admit, or no readable
            -- store at all. Counted rather than silent: a sale this client observed and
            -- could not file is exactly the thing a footer has to be able to say.
            bumpFault(self, "ledgerInvoiceRefusals")
        end
    end
end

-- Read the open mailbox and record this character's mail gold.
--
-- Builds into LOCALS and writes only once the read is shown to be trustworthy, exactly
-- as scanBankIntoCache does and for exactly the same reason: the inbox answers 0 mails
-- for a mailbox it cannot read (frame shut, or the server has not answered CheckInbox
-- yet), which is indistinguishable from a mailbox the player has just emptied. Writing
-- that 0 is not a smaller record, it is a WRONG one — `mailGold = 0` reads as fact
-- everywhere downstream, and nothing in the addon, the desktop or the server can detect
-- it. What tells the two apart is MAIL_INBOX_UPDATE: the client only fires it once the
-- inbox list is (re)built, so it is the vouching event this lane has and the reason
-- MAIL_SHOW deliberately sweeps nothing (see OnMailShow).
--
-- `atClose` marks the ONE call made from OnMailClosed, and buys the third gate. Whether
-- the inbox really still answers on MAIL_CLOSED is undocumented, so — like the bank's
-- close-time flush — this is built so that BOTH answers are acceptable: if it answers,
-- the collection the throttle deferred is caught; if it does not, the read reports 0
-- mails and the stored value simply stands.
--
-- Takes `self` rather than the file's BBB upvalue, like every other write path in this
-- addon: the two are the same table only because Core registers BBB itself as the
-- AceAddon object, and a scoped copy of the addon table (which the suite uses heavily)
-- would otherwise have this function stamp its record from the REAL client's clock
-- while every other read went through the copy.
local function sweepInbox(self, atClose)
    -- GetInboxNumItems answers `numItems, totalItems`
    -- (warcraft.wiki.gg/wiki/API_GetInboxNumItems). The first is how many mails the
    -- CLIENT holds — at most 50 on the legacy clients, 100 on the modern engine (see
    -- MAIL_MAX_MAILS) — and the second is how many the character actually has.
    -- Through ClientCallAll because the answer this lane needs is BOTH returns, and
    -- because absent, non-callable and raising must all read alike
    -- — the rule Constants.lua states and OwnedAuctions.lua's owner count already
    -- follows.
    local ok, rawNum, rawTotal = BBB.ClientCallAll(_G.GetInboxNumItems)
    if not ok then return end
    local n = readCount(rawNum)
    if not n then return end
    -- An absent second return is an older client, not a smaller mailbox: fall back to
    -- `n`, which reads as "nothing says this is a slice". A total the shape rule
    -- refuses takes the same fallback for the same reason — an unreadable total is no
    -- evidence of truncation, and inventing one either way would be worse than the
    -- silence.
    local total = readCount(rawTotal) or n
    -- Gate one: a zero against a mailbox nobody has told us is open is not evidence of
    -- an empty mailbox. This is the whole reason the belief exists.
    if n == 0 and not state.mailOpen then return end
    -- Gate two, close-path only. At MAIL_CLOSED an inbox that has already stopped
    -- answering reports exactly what a mailbox emptied inside the throttle window
    -- reports, and the two are not separable from here. Refusing costs a bounded,
    -- self-healing staleness — the next visit's first MAIL_INBOX_UPDATE rewrites the
    -- record — and only in a case that needs two inbox updates inside one throttle
    -- window followed by an immediate close, which is machine speed rather than hand
    -- speed. Installing instead would zero a real mailbox, which nothing heals.
    if atClose and n == 0 then return end

    -- Bounded walk (see MAIL_MAX_MAILS). Read ONCE through StoredBound, the form every
    -- ceiling in this addon takes: the `or 100` default runs at THIS file's load and
    -- AppData.lua — desktop-written, executed as ordinary addon Lua — loads after it,
    -- so a later assignment survives it. max(0, …) admits an explicit 0 as "walk
    -- nothing", which the wholesale-refusal gate below then reads as a refused sweep.
    local cap = math.max(0, BBB.StoredBound(BBB.MAIL_MAX_MAILS, 100))
    local walk = math.min(n, cap)

    -- The invoice pass's per-sweep context, or nil when this sweep observes nothing.
    -- Opened HERE — after the three cheap refusals above and before the walk — so a
    -- sweep that is going to read nothing spends none of its client calls.
    local invoices = openInvoicePass(self)
    -- The attachment pass's, likewise, or nil on a client with no attachment reader.
    local attachments = openAttachmentPass()

    local copper = 0
    local read, refused = 0, 0
    for i = 1, walk do
        -- GetInboxHeaderInfo's returns: FIFTEEN on every branch Blizzard's own MailFrame
        -- destructures, the thirteen warcraft.wiki.gg/wiki/API_GetInboxHeaderInfo lists
        --   packageIcon, stationeryIcon, sender, subject, money, CODAmount, daysLeft,
        --   itemCount, wasRead, wasReturned, textCreated, canReply, isGM
        -- and then firstItemQuantity plus firstItemID (Classic) or firstItemLink (Retail
        -- and Forever), which this lane does not read.
        -- Through the TUPLE form because the cells this lane wants are positions 3 to 10
        -- rather than the first return, and `ok` shifts every position by one.
        --
        -- FIVE more cells are destructured than the gold sum needs, and every one of
        -- them is the invoice pass's input on a tuple the client has already answered
        -- with — so the pass costs no extra header read. `sender` and `subject` are
        -- pre-image components and live only inside the build below (see the file
        -- header); `daysLeft` is the expiry the bucket is derived from; `itemCount` and
        -- `wasReturned` together identify a returned mail still holding its attachment.
        -- `wasReturned` remains no exclusion for the GOLD sum — money coming back from
        -- an undelivered mail is the player's own copper, and dropping it would
        -- under-report the very number this file exists to correct.
        local headerOk, _, _, rawSender, rawSubject, rawMoney, rawCod, rawDaysLeft,
            rawItemCount, _, rawWasReturned = BBB.ClientCallAll(_G.GetInboxHeaderInfo, i)
        -- An ABSENT cell is not an unreadable one. A mail with no money attached
        -- legitimately answers nothing there, and on some clients answers nil rather
        -- than 0; treating that as a refusal would mark almost every ordinary inbox
        -- truncated. A cell that is PRESENT and out of contract is a different fact and
        -- takes the refusal below.
        local money = (rawMoney == nil) and 0 or readCopper(rawMoney)
        local cod = (rawCod == nil) and 0 or readCopper(rawCod)
        -- The same three-way condition the sum has always taken, named so the invoice
        -- pass below can ask the same question without restating it — and written as a
        -- real boolean, because `headerOk and money and cod` answers `false` for an
        -- unreadable header and a NUMBER for a readable one.
        local answered = headerOk and money ~= nil and cod ~= nil
        if not answered then
            -- This mail did not answer, so the sum does not cover it. Counted rather
            -- than fatal: the mails that DID answer are a real reading, and the honest
            -- report of a partial one is a marked partial (the MARK-never-refuse rule
            -- Inventory.lua's bank pass states at length), not a discarded sweep.
            refused = refused + 1
        elseif cod > 0 then
            -- A COD mail holds an attachment the player has NOT paid for. Whatever
            -- copper rides with it is not theirs until they pay, so the mail is skipped
            -- whole — its copper AND its attachments — but the header ANSWERED, so it
            -- counts as read: an inbox of nothing but COD mail is a successful read
            -- summing to zero, not a refusal.
            read = read + 1
        else
            read = read + 1
            copper = copper + money
            if attachments then observeAttachments(attachments, i, rawItemCount) end
        end
        -- The invoice pass, on the mails whose header answered — including the COD ones,
        -- whose copper is not the player's but whose invoice, if any, is still evidence
        -- of a sale that happened. It reads and queues; nothing is filed until the walk
        -- ends and `truncated` is known.
        if answered and invoices then
            observeInvoice(self, invoices, i, rawSender, rawSubject,
                -- ABSENT, not zero, when the client reported no money cell at all: the
                -- gold sum treats that as 0 because a mail with no money attached is the
                -- ordinary case, but a ledger row has a flag for "the client never said"
                -- and a 0 there would be a cash observation nobody made.
                (rawMoney == nil) and nil or money,
                rawDaysLeft, rawItemCount, rawWasReturned)
        end
    end

    -- Does this sum cover the character's mail? THREE readings of one fact, deliberately
    -- collapsed into one boolean because the consumer's question is singular:
    --   n < total     — the client holds fewer mails than the character has. The
    --                   client's own inbox size (50 legacy, 100 modern) is the ordinary
    --                   cause and it is not rare: a hoarder's mailbox is permanently in
    --                   this state.
    --   walk < n      — MAIL_MAX_MAILS cut the walk short of what the client offered.
    --   refused > 0   — at least one header would not answer.
    -- Over-declaring a slice costs a reader caution; under-declaring one is the silent
    -- failure, which is the same trade OwnedAuctions.lua's own `truncated` states.
    --
    -- Derived here rather than below the two gold gates, where it used to sit: it is
    -- pure arithmetic over counters the walk has already finished with, and the invoice
    -- flush needs it. Nothing about the gold record's own use of it moves.
    local truncated = n < total or walk < n or refused > 0

    -- The observations, filed BEFORE the two gates below, because those gates guard the
    -- GOLD RECORD and an invoice is separate evidence. The first is unreachable from
    -- here anyway (no header answered means no invoice was read), and the second — an
    -- absurd copper SUM — says nothing about whether a sale happened. An unread invoice
    -- is destroyed by use, so refusing to file it because the mailbox's total copper
    -- overflowed would lose the sale permanently.
    if invoices then flushInvoicePass(self, invoices, truncated) end

    -- Gate three: the client answered for the mailbox but not for a single mail in it.
    -- That is a shape change or a wholesale refusal, not an empty inbox — the twin of
    -- scanBankIntoCache's `kept == 0 and scrubbed > 0`, and the previous record is the
    -- better one. It guards both readings: no mail answered means no attachment was read.
    if n > 0 and read == 0 then return end
    -- A sum that left the wire's domain, which one absurd-but-finite cell can do even
    -- though every cell passed its own ceiling. Refuse rather than store: an
    -- out-of-contract field is dropped silently by the desktop, so storing it destroys
    -- the last known good value and reports nothing. It refuses the GOLD reading only;
    -- the item reading beside it says nothing about copper.
    local writeGold = copper < MAX_COPPER
    -- The item reading is inventory, so it is written only under the FULL characters
    -- grant — the gate Inventory.lua's rows take through EnsureCharacterEntry(), asked
    -- here directly because the upsert below is the gold tier's — and only where the
    -- client could read attachments at all.
    local writeItems = attachments ~= nil and fullCollection(self)
    if not writeGold and not writeItems then return end

    -- The read happens ENTIRELY above the upsert, and that ordering is load-bearing
    -- rather than tidy: EnsureCharacterEntry re-stamps capturedAt on every call, so
    -- bailing out after it would preserve the stored value while re-DATING it — the
    -- desktop then reads a fresh timestamp on a stale record and advances its
    -- second-granularity upload watermark past a correct capture taken in the same
    -- second. Every gate above therefore returns before this line. (CaptureGold and
    -- CaptureInventory take the same shape.)
    --
    -- allowLocalOnly = true, exactly as Gold.lua passes it: mail gold IS gold, so it is
    -- written under the local-only tier as well as under full character collection. The
    -- stored shape is identity + a copper amount + a stamp, which is that tier's whole
    -- definition.
    local entry = self:EnsureCharacterEntry(true)
    if not entry then
        -- No gold record this sweep may write — on the ledger's own arm that is the
        -- ordinary answer for a player who granted no gold tier. A sweep whose invoice
        -- pass RAN has then done everything a sweep can do here, so it answers the
        -- deferral: left armed, the throttle would take only leading edges for the rest
        -- of the visit and the timer would re-walk the inbox to no purpose. A sweep with
        -- no invoice pass answered nothing and leaves the arm, as before.
        if invoices then state.rescanArmed = false end
        return
    end
    -- WHEN this sweep read the inbox, read ONCE for both readings. Mail gold needs its
    -- own stamp more than any sibling does: it can only be refreshed at a mailbox, so a
    -- character who has not visited one in a month carries a month-old number under a
    -- record whose capturedAt Gold re-stamps after every PLAYER_MONEY. Without this the
    -- reader has no way to see that. One read, so the item reading carries the SAME
    -- stamp — one literal in the file, and one instant for the two halves of one visit.
    --
    -- Omitted rather than zeroed on a clockless client, and CLEARED rather than left
    -- stale — the rule every stamp in this addon follows: a 0 is a lie the reader
    -- cannot detect, and a stamp from the previous visit would label a sum read now.
    local stamp = self:ServerNow()
    if writeGold then
        entry.mailGold = copper
        entry.mailGoldAt = stamp
        -- Written as an explicit boolean, never omitted when false, so "complete" and
        -- "written by an addon that predates the field" stay distinguishable at the
        -- reader — the same choice OwnedAuctions.lua makes for its own `truncated`.
        entry.mailGoldTruncated = truncated

        -- The gold GRAPH's own bucket, and this file's whole reach into GoldSeries.lua:
        -- one guarded line, below every bail, in the shipped shape Gold.lua's own
        -- capture uses. Without it a mailbox visit that discovers five thousand gold of
        -- proceeds moves no sample until the next PLAYER_MONEY or the logout flush —
        -- precisely the window this file's header says the record is wrong for.
        --
        -- It passes the RECORD's own three values rather than reading anything a second
        -- time: the balance Gold.lua last stored, this sweep's own stamp, and the mail
        -- sum with its coverage flag. A cell bucketed from a different reading than the
        -- row it came from is how a graph and a roster end up disagreeing about one
        -- balance — and a character whose gold has never been captured, or a clockless
        -- client, simply files nothing, because the series refuses an absent balance and
        -- an absent stamp.
        if self.RecordGoldSample then self:RecordGoldSample(entry.gold, entry.mailGoldAt, entry.mailGold, entry.mailGoldTruncated) end
    end
    if writeItems then
        -- REPLACED whole, never merged into the previous reading: a mail taken since
        -- the last sweep is gone from the inbox, and a merge would keep counting it.
        -- `truncated` joins the gold sum's three causes to the attachment pass's own.
        entry.mail = {
            at = stamp,
            truncated = truncated or attachments.partial,
            items = attachmentRows(attachments),
        }
    end

    -- Locations.lua's `mail` block is a re-read of the reading just written, the way its
    -- `auctions` block re-reads OwnedAuctions.lua's ledger. Told here, after the write,
    -- rather than on the inbox event: the event reaches it before this throttled sweep
    -- has run, and a re-read then would bank the previous visit's items. Feature-detected
    -- and contained, because Locations.lua is a separate file and a raise inside it must
    -- not cost the mailbox the reading it just took.
    if writeItems and type(self.OnLocationsMailbox) == "function" then
        pcall(self.OnLocationsMailbox, self)
    end

    -- Any sweep that WROTE satisfies a deferral, whichever caller asked for it — so the
    -- arm is cleared here rather than at each call site, and BELOW every bail rather
    -- than at entry. The arm is what both recovery paths run on (the deferred timer
    -- bails unless it is set, and OnMailClosed flushes only when it is), so clearing it
    -- earlier would let a sweep that stored NOTHING cancel both and leave the collection
    -- the throttle deferred in neither the record nor the timer queue.
    state.rescanArmed = false
end

-- Sweep the open mailbox, LEADING-EDGE throttled. The first inbox update of a burst
-- reads immediately, so a single collected mail lands at once and the worst-case
-- staleness is bounded BY the window rather than starting at it; the rest of the burst
-- arms one timer between them. OnMailClosed flushes an armed sweep before it drops
-- mailOpen, which is the only thing that makes the deferral window safe: that window is
-- the one interval in which collected copper is in neither GetMoney nor the stored
-- mailGold.
local function rescanInboxThrottled(self)
    -- THE SHIPPED 0.5, not 0 — the disagreement Inventory.lua's twin documents at
    -- length. A throttle interval is a WINDOW, so zero does not make it tighter, it
    -- removes the throttle: every MAIL_INBOX_UPDATE of a full-inbox collection then
    -- takes the leading edge, which is the 2,500-call burst the declaration exists to
    -- bound. An EXPLICIT 0 still means "no throttle", which is what max(0, …) admits
    -- and what a test asking for the leading edge every time wants.
    local throttle = math.max(0, BBB.StoredBound(BBB.MAIL_RESCAN_THROTTLE, 0.5))
    local last = state.rescanAt
    if not last or (nowSeconds() - last) >= throttle then
        state.rescanAt = nowSeconds()
        sweepInbox(self)
        return
    end
    if state.rescanArmed then return end
    state.rescanArmed = true
    -- Capture the owner this timer was armed for. claimStateFor replaces the whole
    -- state table on a character switch, so without this the callback would read
    -- whatever mailbox is in front of the addon when it fires and store it as the
    -- current character's — the live-upvalue mistake both sibling debounces carry a
    -- comment about, with a worse payload here because the write is unconditional.
    local owner = state.owner
    -- The arm survives a timer that did not take, exactly as Inventory.lua's twin
    -- bank rescan does and for the same reason: `rescanArmed` means "a sweep is
    -- owed", OnMailClosed reads it to flush before the inbox stops answering, and the
    -- leading-edge branch above reads the throttle clock rather than this flag. A set
    -- flag therefore costs the deferrals inside the current window — which have no
    -- timer to serve them anyway — while clearing it would drop the close-time flush,
    -- the one read that cannot be retried once the mailbox is shut.
    BBB.ClientAfter(throttle, function()
        -- Not ours any more, or already answered by an intervening sweep that actually
        -- wrote (sweepInbox clears the arm only then).
        if state.owner ~= owner or not state.rescanArmed then return end
        -- The visit ended inside the window; OnMailClosed already had its chance to
        -- flush, and the inbox no longer answers.
        if not state.mailOpen then
            state.rescanArmed = false
            return
        end
        state.rescanAt = nowSeconds()
        -- The arm is consumed by the sweep, and only if the sweep writes. Clearing it
        -- here first would make this timer the one caller that can cancel the
        -- close-time flush by reading nothing.
        sweepInbox(self)
    end)
end

-- ── The observer's wiring ───────────────────────────────────────────────────
--
-- ONE private event frame carries the six events the state machine above runs on,
-- whichever seam wires it first; every later seam re-asserts the same registrations on
-- the same frame, so granting the gold arm and the ledger arm together costs one
-- listener and one walk per inbox update. See the file header for why it is a private
-- frame rather than an AceEvent registration.
--
-- LIFECYCLE FIRST, FRAME-TIED LAST, and each registration pcall'd SEPARATELY:
-- RegisterEvent RAISES on an event the client does not publish, and one retired name
-- must cost only its own listener. PLAYER_ENTERING_WORLD is a core client event no
-- expansion retires; the three mail events are tied to a Blizzard FRAME, which is
-- exactly the class Blizzard does retire (retail moved the Black Market and the bank to
-- PlayerInteractionFrameManager — BlackMarket.lua records that migration). Losing the
-- update listener costs every capture; losing the close listener costs the deferral
-- flush and leaves a stale belief that PLAYER_ENTERING_WORLD still retracts.
--
-- The last two are the SECONDARY rescan triggers the item reading added: a take
-- reports MAIL_SUCCESS, and a returned or deleted mail closes with CLOSE_INBOX_ITEM
-- (Blizzard's MailFrame registers both on the forever and classic branches). Each of
-- those also rebuilds the list and fires MAIL_INBOX_UPDATE, which remains the capture's
-- trigger; these two only make sure a change the inbox echo is late for still lands
-- inside the visit, through the same throttle, and never before the list vouched.
-- Losing either costs nothing but that belt.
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

-- The frame, and the addon object whose handlers it drives: the object the most
-- recent seam was called on, so a scoped copy of the addon table reads its own state.
local mailboxFrame = nil
local mailboxOwner = nil
-- The fault budget for an owner that carries none of its own (Collectors.lua's
-- `_eventListenerFaults`, shared so one fault is reported once per session whichever
-- dispatcher met it).
local mailboxFaults = {}

-- A handler that raises is contained and NAMED once per (event, method), the report
-- Collectors' DispatchEvent gives the fan-out's listeners: this runs on the client's
-- own event dispatch, where an uncontained raise would reach Blizzard's mail UI.
local function reportMailboxFault(owner, event, method, err)
    local faults = type(owner._eventListenerFaults) == "table"
        and owner._eventListenerFaults or mailboxFaults
    local faultKey = event .. "/" .. method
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

-- The handler is looked up at DISPATCH time, not captured at wiring, so a handler
-- replaced later (a scoped copy, a spy in the suite) is the one that runs.
local function dispatchMailboxEvent(_, event, ...)
    local owner = mailboxOwner
    local method = MAILBOX_METHOD[event]
    if type(owner) ~= "table" or not method then return end
    local handler = owner[method]
    if type(handler) ~= "function" then return end
    local ok, err = pcall(handler, owner, event, ...)
    if not ok then reportMailboxFault(owner, event, method, err) end
end

-- Build the frame on first use and (re)assert its script and its six registrations.
-- Feature-detected end to end: a client with no CreateFrame, or a frame without the two
-- methods, wires nothing and answers false rather than raising inside Core's ladder.
--
-- `mailOpen` starts FALSE when the listener starts, and only then. It is a belief that
-- only MAIL_CLOSED and PLAYER_ENTERING_WORLD retract, and an observer that has not seen
-- a MAIL_SHOW must believe the mailbox is shut — trusting a zero from an inbox the
-- client will not answer for is the erasure the gates above exist to prevent. Once the
-- frame exists it hears every one of those events for the rest of the load (a private
-- frame is not unregistered by an AceAddon :Disable(), which is also why it is used),
-- so a later seam must NOT reset the belief: re-armed mid-visit, it would retract a
-- window the player has open and the rest of the visit would capture nothing.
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

-- The gold arms' seam. Core runs it under either collection arm, because mail gold IS
-- gold (#325); the gold record it can lead to is still written only under a granted
-- gold tier, which EnsureCharacterEntry(true) decides at the write.
function BBB:InitMail()
    return wireMailbox(self)
end

-- The ledger's own seam (A4-1), which Core runs on every flavor behind NO consent gate,
-- beside InitAHBuyInvoices and for the reason that one states: the lane it feeds must
-- not ride another lane's grant (ADR 0022 D5). The invoice capture is local and
-- unconsented by design; the helper's drain is what the `ledger` grant gates.
function BBB:InitMailInvoices()
    hookInvoiceTakes()
    return wireMailbox(self)
end

-- The second retraction for `mailOpen`, which otherwise only MAIL_CLOSED clears. A zone
-- change, a portal, an instance entry and a login all land here and none of them can
-- leave a mailbox frame open, so this is the client's own "you are somewhere else now".
--
-- No capture is scheduled beside it, unlike Inventory.lua's twin: bags can be read
-- anywhere and an inbox cannot, so there is nothing this event could usefully sweep.
function BBB:OnMailEnteringWorld()
    claimStateFor(self:GetCharacterKey())
    state.mailOpen = false
    state.inboxVouched = false
    state.invoiceTakes = {}
end

function BBB:OnMailShow()
    claimStateFor(self:GetCharacterKey())
    state.mailOpen = true
    -- The list this visit reads has not been built yet: MAIL_SHOW is the request, and
    -- MAIL_INBOX_UPDATE the answer that vouches for it.
    state.inboxVouched = false
    -- A new visit gets a fresh throttle window: the previous visit's last sweep must
    -- not defer this visit's first one. Per-VISIT by definition, exactly as
    -- OnBankOpened treats its own.
    state.rescanAt = nil
    -- Ask the server for the list, feature-detected and pcall'd like every other client
    -- call in this addon. Blizzard's own MailFrame does this on MAIL_SHOW, so on a live
    -- client this is usually redundant — it is here because "usually" is not a
    -- guarantee, and the whole lane is downstream of the MAIL_INBOX_UPDATE this
    -- request produces.
    BBB.ClientCall(_G.CheckInbox)
    -- NO SWEEP HERE, deliberately, and this is the difference from OnBankOpened rather
    -- than an omission. The bank frame opening means the containers answer; the mailbox
    -- frame opening means the request has only just gone out, so an inbox read taken
    -- now reports 0 mails whether the mailbox is empty or merely unanswered — and gate
    -- one above would TRUST that zero, because mailOpen is true by this line. The
    -- vouching signal is MAIL_INBOX_UPDATE, which the client fires once the list is
    -- built; waiting for it is what makes a stored 0 mean "this mailbox is empty".
end

function BBB:OnMailInboxUpdate()
    claimStateFor(self:GetCharacterKey())
    -- Gated on the belief as well as on the event. MAIL_INBOX_UPDATE also fires for
    -- mail arriving while the player is nowhere near a mailbox, and the inbox does not
    -- answer there — so an ungated sweep would read 0 mails against a shut frame on
    -- every delivery. Gate one inside sweepInbox refuses that read anyway; this stops
    -- the addon spending the client calls to reach it.
    if not state.mailOpen then return end
    state.inboxVouched = true
    rescanInboxThrottled(self)
end

-- A take (MAIL_SUCCESS), or a mail returned or deleted (CLOSE_INBOX_ITEM): the inbox
-- changed under the open mailbox, so the reading is re-taken through the same throttle
-- the inbox update uses — and only once this visit's list has vouched, because before
-- that the inbox answers for a list the client has not built.
function BBB:OnMailInboxChanged()
    claimStateFor(self:GetCharacterKey())
    if not (state.mailOpen and state.inboxVouched) then return end
    rescanInboxThrottled(self)
end

function BBB:OnMailClosed()
    -- Claim FIRST, like every other handler: this one WRITES now, so a close belonging
    -- to the character we are no longer standing as must not flush a sweep into the
    -- live character's record.
    claimStateFor(self:GetCharacterKey())
    -- Flush a sweep the throttle deferred, while the inbox may still answer. Ordering
    -- the flush BEFORE mailOpen drops bounds it to once by construction, which matters
    -- if MAIL_CLOSED turns out to double-dispatch the way BANKFRAME_CLOSED does: the
    -- second dispatch finds the flag already false. Safe under either answer to the
    -- undocumented "does the inbox still read here" question, via sweepInbox's
    -- close-path gate.
    if state.rescanArmed and state.mailOpen then sweepInbox(self, true) end
    state.rescanArmed = false
    state.mailOpen = false
    state.inboxVouched = false
    -- A take no absence answered inside the visit is one the server did not apply, or
    -- one this visit's sweeps never saw land; either way the next visit's truncated
    -- sweep must not read a mail it merely stops showing as the one taken.
    state.invoiceTakes = {}
end

-- The public entry point, for the same reason CaptureGold and CaptureInventory are
-- public: the /bbb surfaces and the suite need a name to drive, and the event handlers
-- are not one. It is the NON-close path by construction — `atClose` is an internal
-- distinction about which of two indistinguishable zeroes to trust, and no caller
-- outside this file is in a position to answer it.
function BBB:CaptureMailGold()
    claimStateFor(self:GetCharacterKey())
    sweepInbox(self)
end

-- What the invoice pass has seen this session, for the Ledger footer, `/bbb probe` and
-- the suite. Counts and one word about the reader — nothing a money figure could hide
-- in, and nothing that could identify a counterparty.
--
-- SESSION-scoped rather than stored, deliberately: these are diagnostics about a
-- CLIENT, not evidence about money, and a fault counter persisted across a reload would
-- keep reporting a client the player is no longer running. The one exception is
-- `unkeyableNoServerClock`, which `Ledger.lua` shares because the store bumps the same
-- field when a producer reaches its gate without one — the footer shows one number
-- rather than two halves of it.
--
-- `api` reports the LAST sweep's reading and answers `unread` before any sweep has
-- looked: "this client publishes no invoice reader" and "nobody has opened a mailbox
-- yet" are different sentences and the footer says different things for them.
-- `wired` says whether either seam has built the observer at all, and
-- `claimedByGuidedBuy` counts the buyer invoices left to AHBuy.lua's purchase row.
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
    }
end
