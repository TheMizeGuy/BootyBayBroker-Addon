-- MailAdapter.lua — the mail family (spec 07 §9.3-9.4): the SEND lane (the recipient
-- rule, the COD clear, the attachment staging, the one `SendMail` attempt and its
-- observation window) and, below its own banner, the inbox COLLECTION lane.
--
-- The plan's recipient is never composed or corrected, and `registryVerified` is
-- re-derived here (the chunk lives in a file a local process can rewrite). The whole
-- staged set is re-read, by item, variant and count, immediately before the send; COD and
-- money are cleared to zero and never set. A refused `SendMail` leaves the set staged for
-- the player's own Send: guided manual is the expected outcome, not a failure.

local _, BBB = ...

local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- Forward declaration, because every public entry point below calls it and the
-- registration itself has to sit under the functions it registers. Declared LOCAL
-- rather than left to resolve at call time: an implicit global would leak out of
-- this file, and `run.lua`'s leak net is what would find it.
local ensureRegistered

-- Whether a generic mail result belongs to the COLLECTION half's take, and whether WoW
-- Forever's take-money dialog is holding that take. Declared here because the send
-- half's observer, above that half, has to ask: the generic mail results it listens for
-- belong to that take while it is with the server, and the secure-transfer cancel to a
-- held one.
local collectClaimsResult, collectTakeHeld

-- Whether that half has settled its take on a MAIL_FAILED or cancel in this very frame
-- (or the frame named) — its listener can hear the event first and clear the take
-- before the send's listener reads it — and the client's own "a mail command is with
-- the server" predicate. Both are the collection half's, declared here for the same
-- reason.
local collectClaimedFailure
local commandPending

-- The client's frame clock (`GetTime`), or nil: every listener of one event dispatch,
-- and a script hook running inside the same click, reads the same value.
local frameClock

-- ── Tunables ────────────────────────────────────────────────────────────────
-- Each is `X or default`, so a test can pin it and a second load keeps the first value.

-- How long the outcome window stays open after the send: shorter reads a slow server as
-- silence, longer attributes the player's next mail to this one.
BBB.MAIL_SEND_OBSERVE_SECONDS = BBB.MAIL_SEND_OBSERVE_SECONDS or 10

-- How long a GUIDED hand-off waits for the player to press Blizzard's own Send. Far
-- longer than the window above, because the player is reading a sentence and
-- filling the mailbox's own fields; the press itself then opens the ordinary window.
-- Past it the hand-off closes at `unknown`: a window left open for the session
-- would read the next unrelated mail event as this send's.
BBB.MAIL_SEND_GUIDED_SECONDS = BBB.MAIL_SEND_GUIDED_SECONDS or 120

-- The wire's own `items[]` bound. The live `ATTACHMENTS_MAX_SEND` bounds it DOWN
-- where the client publishes one; it is never read upwards, because the wire's
-- schema is what the plan was compiled against.
BBB.MAIL_ATTACHMENTS_MAX = BBB.MAIL_ATTACHMENTS_MAX or 12

-- How many recipients the local allowlist holds. Bounded because it is a
-- SavedVariables table charged against the account file's constant budget, and
-- because an allowlist nobody can read is not a safety mechanism.
BBB.MAIL_ALLOWED_RECIPIENTS_MAX = BBB.MAIL_ALLOWED_RECIPIENTS_MAX or 24

-- How many markets the allowlist holds. Past it a name on a new market is refused with
-- a sentence and nothing is dropped: every name is one the player typed, and what the
-- player wrote is never evicted. Emptying a market's names frees its slot.
BBB.MAIL_ALLOWED_RECIPIENT_MARKETS_MAX = BBB.MAIL_ALLOWED_RECIPIENT_MARKETS_MAX or 20

-- The two bounds on the whole-stack combination search (`exactStacks` below). The
-- stack bound is twice the wire's attachment ceiling, so a combination the mailbox
-- could actually carry is inside it; the partial-total bound is what keeps a bag
-- full of small stacks from turning a repaint into a knapsack solve. Running out of
-- either abandons the search and lands on the refusal a first-fit miss always gave.
BBB.MAIL_STACK_SEARCH_STACKS = BBB.MAIL_STACK_SEARCH_STACKS or 24
BBB.MAIL_STACK_SEARCH_SUMS = BBB.MAIL_STACK_SEARCH_SUMS or 512

-- The longest recipient the wire can carry: `mail.recipient` is <= 128 UTF-16 units,
-- counted here as 128 x 4 = 512 bytes, loose in one direction only so every in-contract
-- spelling is admitted. Moves with WorkflowPlan.lua's `mail.recipient` plan-field bound: a
-- field the choke admits and the adapter refuses on length is a task that cannot be
-- addressed.
local MAX_RECIPIENT_BYTES = 512

-- The call name the pending-action token carries, so an `ADDON_ACTION_*` refusal
-- can be attributed to THIS call rather than to whichever lane happened to be open.
local SEND_CALL = "SendMail"
local PICKUP_CALL = "PickupContainerItem"

-- Both spellings of the confirmation, registered separately and pcall'd (`RegisterEvent`
-- raises on an unpublished event): the capability matrix lists `MAIL_SUCCESS` for a take
-- and `MAIL_SEND_SUCCESS` for a send (listed first); on our own send either one
-- confirms. A guided hand-off settles only on `MAIL_SEND_SUCCESS` (`guidedAnswer`).
local SEND_SUCCESS_EVENTS = { "MAIL_SEND_SUCCESS", "MAIL_SUCCESS" }
local SEND_FAILED_EVENT = "MAIL_FAILED"

-- The client's "the outgoing mail changed", on which Blizzard's send frame redraws its
-- slots: a guided hand-off re-reads the frame on each one until the press, so what left
-- can be judged even where the frame is empty at the press. Optional, and pcall'd.
local SEND_INFO_EVENT = "MAIL_SEND_INFO_UPDATE"

-- The two edges that END an observation window without answering it. They matter
-- most on the guided-manual arm, whose own deadline is long because the player is
-- being asked to press Blizzard's own Send: walking away from the mailbox ends it
-- sooner, and the window closes at `unknown` rather than at a claim.
local SEND_ABORT_EVENTS = { "MAIL_CLOSED", "PLAYER_ENTERING_WORLD" }

-- The secure transfer step: a mail carrying items or money to a "stranger" leaves only on
-- the Accept of Blizzard's own dialog. Its confirm event pauses the deadline and its
-- cancel event, on which every secure-transfer dialog closes, settles the window at
-- `cancelled`. The send dialogs' own Cancel only hides them and calls nothing, so a
-- decline there may answer with no event, and the window then closes on its deadline.
-- Nothing here answers the dialog.
local SECURE_CONFIRM_EVENT = "SECURE_TRANSFER_CONFIRM_SEND_MAIL"
local SECURE_CANCEL_EVENT = "SECURE_TRANSFER_CANCEL"

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- A word outside this set is a sentence no surface has, and one that reached the wire
-- without a mapping below is a refusal the site would store as nothing.

BBB.MAIL_SEND_REFUSALS = {
    -- The three switches and the client's own shape.
    "adapter_disabled", "adapter_unsupported", "mailbox_closed", "in_combat",
    -- The task, as this build reads it, and the player's own skip list.
    "validation_failed", "plan_stale", "wrong_character", "money_unsupported",
    "attachments_over_cap", "item_ignored",
    -- The recipient rule.
    "recipient_incompatible", "recipient_unverified",
    -- The frame's money state.
    "cod_not_clearable",
    -- The bags, and the staging protocol.
    "item_absent", "qty_short", "stack_unsplit", "variant_mismatch",
    "variant_unresolved", "cursor_stuck", "staging_refused", "staging_mismatch",
    -- The send itself.
    "send_in_flight", "revalidation_diff", "send_failed", "client_refused",
    "action_blocked", "action_forbidden",
}

local REFUSAL_SET = {}
for _, reason in ipairs(BBB.MAIL_SEND_REFUSALS) do REFUSAL_SET[reason] = true end

-- The wire word each refusal is reported as, in the `tasks` lane's closed `task_blocked`
-- vocabulary (held to `BBB.WORKFLOW_RECEIPT_REASON_CODES.task_blocked` in both
-- directions). Four rows are not the identity: `item_ignored` and `recipient_unverified`
-- are `locally_ignored` (player-owned suppressions the player lifts),
-- `recipient_incompatible` is `plan_inconsistent` (a plan that does not fit this
-- client), and `send_in_flight` is `throttled`.
BBB.MAIL_SEND_WIRE_REASONS = {
    adapter_disabled = "adapter_disabled",
    adapter_unsupported = "adapter_unsupported",
    mailbox_closed = "house_closed",
    in_combat = "in_combat",
    validation_failed = "validation_failed",
    plan_stale = "plan_stale",
    wrong_character = "wrong_character",
    money_unsupported = "validation_failed",
    attachments_over_cap = "cap_exceeded",
    item_ignored = "locally_ignored",
    recipient_incompatible = "plan_inconsistent",
    recipient_unverified = "locally_ignored",
    cod_not_clearable = "cod_not_clearable",
    item_absent = "item_absent",
    qty_short = "qty_short",
    stack_unsplit = "qty_short",
    variant_mismatch = "variant_mismatch",
    variant_unresolved = "variant_unresolved",
    cursor_stuck = "cursor_stuck",
    staging_refused = "staging_refused",
    staging_mismatch = "staging_mismatch",
    send_in_flight = "throttled",
    revalidation_diff = "revalidation_diff",
    send_failed = "client_refused",
    client_refused = "client_refused",
    action_blocked = "action_blocked",
    action_forbidden = "action_forbidden",
}

-- The send lane's own state machine (spec section 9.4). Published so a surface and
-- a test read the same eight words rather than each inventing a spelling.
BBB.MAIL_SEND_STATES = {
    "idle", "at_mailbox", "task_selected", "staging", "staged_verified",
    "awaiting_confirm", "in_flight", "observed",
}

-- What the observation window can conclude. `unknown` is FIRST-CLASS: on a client
-- that publishes neither confirmation name it is the honest answer, and collapsing
-- it into `failed` would mint a false negative on the lane the ledger reads.
-- `cancelled` is the player declining Blizzard's secure-transfer dialog.
BBB.MAIL_SEND_OUTCOMES = { "confirmed", "failed", "cancelled", "unknown" }

-- How this client performs the send. The registry's own mechanism vocabulary stays
-- `insecure-call` for this family on purpose (see `rememberGuided` below).
BBB.MAIL_SEND_MODES = { "adapter", "guided_manual" }

-- The sentences, one per refusal, each a one-line FUNCTION because
-- `Locales\enUS.lua` loads after this file: a label resolved at load is nil for the
-- session.
local REASON_TEXT = {
    adapter_disabled = function()
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("mail"))
            or label("MAIL_SEND_BLOCK_ADAPTER_DISABLED", "sending mail is switched off.")
    end,
    adapter_unsupported = function()
        return label("MAIL_SEND_BLOCK_ADAPTER_UNSUPPORTED",
            "the game does not let this addon send mail.")
    end,
    mailbox_closed = function()
        return label("MAIL_SEND_BLOCK_MAILBOX_CLOSED", "open a mailbox first.")
    end,
    in_combat = function()
        return label("MAIL_SEND_BLOCK_IN_COMBAT", "not while you are in combat.")
    end,
    validation_failed = function()
        return label("MAIL_SEND_BLOCK_VALIDATION_FAILED", "this task is not sendable.")
    end,
    plan_stale = function()
        return label("MAIL_SEND_BLOCK_PLAN_OUT_OF_DATE",
            "your task list is out of date; once the desktop app fetches a new one, it can"
            .. " show by itself, and a reload loads it at once.")
    end,
    wrong_character = function()
        return label("MAIL_SEND_BLOCK_WRONG_CHARACTER",
            "this mail was selected for another character.")
    end,
    money_unsupported = function()
        return label("MAIL_SEND_BLOCK_MONEY_UNSUPPORTED",
            "the addon does not attach gold or set a cash-on-delivery charge on mail it sends; send this one from the mailbox yourself.")
    end,
    attachments_over_cap = function()
        return label("MAIL_SEND_BLOCK_ATTACHMENTS_OVER_CAP",
            "this mail needs more attachment slots than the mailbox has.")
    end,
    item_ignored = function()
        return label("MAIL_SEND_BLOCK_ITEM_IGNORED",
            "you asked to skip an item in this mail always; nothing will be sent.")
    end,
    recipient_incompatible = function()
        return label("MAIL_SEND_BLOCK_RECIPIENT_INCOMPATIBLE",
            "you cannot mail that character from here.")
    end,
    recipient_unverified = function()
        return label("MAIL_SEND_BLOCK_RECIPIENT_UNVERIFIED",
            "this addon has never seen that character; allow the name with /bbb logistics allow <name>.")
    end,
    cod_not_clearable = function()
        return label("MAIL_SEND_BLOCK_COD_NOT_CLEARABLE",
            "the game would not clear the mail's payment fields.")
    end,
    item_absent = function()
        return label("MAIL_SEND_BLOCK_ITEM_ABSENT", "that item is not in your bags.")
    end,
    qty_short = function()
        return label("MAIL_SEND_BLOCK_QTY_SHORT", "your bags hold fewer than this mail needs.")
    end,
    stack_unsplit = function()
        return label("MAIL_SEND_BLOCK_STACK_UNSPLIT",
            "split a stack to that exact amount and try again.")
    end,
    variant_mismatch = function()
        return label("MAIL_SEND_BLOCK_VARIANT_MISMATCH",
            "the stack in that slot is a different version of the item.")
    end,
    variant_unresolved = function()
        return label("MAIL_SEND_BLOCK_VARIANT_UNRESOLVED",
            "the game has not said yet which version of that item this is.")
    end,
    cursor_stuck = function()
        return label("MAIL_SEND_BLOCK_CURSOR_STUCK",
            "your cursor was holding something; nothing was attached.")
    end,
    staging_refused = function()
        return label("MAIL_SEND_BLOCK_STAGING_REFUSED",
            "the game will not let the addon attach items; drag them in yourself.")
    end,
    staging_mismatch = function()
        return label("MAIL_SEND_BLOCK_STAGING_MISMATCH",
            "the mail is holding something else; nothing was sent.")
    end,
    send_in_flight = function()
        return label("MAIL_SEND_BLOCK_SEND_IN_FLIGHT",
            "a mail is already on its way; wait for it to finish.")
    end,
    revalidation_diff = function()
        return label("MAIL_SEND_BLOCK_REVALIDATION_DIFF",
            "this mail changed since you read it; nothing was sent.")
    end,
    send_failed = function()
        return label("MAIL_SEND_BLOCK_SEND_FAILED", "the game refused this mail.")
    end,
    client_refused = function()
        return label("MAIL_SEND_BLOCK_CLIENT_REFUSED", "the game refused this mail.")
    end,
    action_blocked = function()
        return label("MAIL_SEND_BLOCK_ACTION_BLOCKED",
            "the game blocked this action; it may not be allowed here.")
    end,
    action_forbidden = function()
        return label("MAIL_SEND_BLOCK_ACTION_FORBIDDEN",
            "the game refused this action for this addon.")
    end,
}

--- The player-facing sentence for a refusal, or nil for a token outside the closed
--- set. Nil rather than the token itself: a surface that rendered `qty_short` is a
--- surface nobody proof-read, and one that renders nothing is a test failure.
function BBB:MailSendRefusalText(reason)
    local entry = type(reason) == "string" and REASON_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- The sentence the guided-manual arm renders once the attachments are staged and
--- verified and the client will not make the call for us.
function BBB:MailSendGuidedText()
    return label("MAIL_SEND_GUIDED",
        "attachments staged and checked; click Send on the mailbox")
end

--- The sentence for a closed observation window, or nil outside the three outcomes.
function BBB:MailSendOutcomeText(outcome)
    if outcome == "confirmed" then
        return label("MAIL_SEND_OUTCOME_CONFIRMED", "the mail was sent")
    elseif outcome == "failed" then
        return label("MAIL_SEND_OUTCOME_FAILED", "the mail was not sent")
    elseif outcome == "cancelled" then
        return label("MAIL_SEND_OUTCOME_CANCELLED",
            "you declined the game's confirmation; the mail was not sent")
    elseif outcome == "unknown" then
        return label("MAIL_SEND_OUTCOME_UNKNOWN",
            "the game never said whether the mail went; check your mailbox")
    end
    return nil
end

--- The sentence for a send the client is holding behind its own secure-transfer
--- dialog: the player answers Blizzard's dialog, and this lane only waits.
function BBB:MailSendSecureConfirmText()
    return label("MAIL_SEND_SECURE_CONFIRM",
        "the game is asking you to confirm this mail; answer its own dialog")
end

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

-- A read of a client global that answers rather than raises. Every read in this
-- file is contained: it runs from a click handler the client does not wrap, so a
-- raise here would reach Blizzard's own frame dispatch.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

local function positiveInt(value)
    if type(value) ~= "number" or value ~= value then return nil end
    if value < 1 or value ~= math.floor(value) then return nil end
    return value
end

-- A refusal, in the one shape every caller reads: the adapter's word, the wire's
-- word for it, and the sentence the row renders.
local function refuse(reason, extra)
    local record = { reason = REFUSAL_SET[reason] and reason or "validation_failed" }
    record.wireReason = BBB.MAIL_SEND_WIRE_REASONS[record.reason]
    record.sentence = BBB:MailSendRefusalText(record.reason)
    -- `sentence` is overridable and `reason` is not: a caller may say the same
    -- refusal more precisely, and none of them may say a word the wire cannot store.
    for key, value in pairs(extra or {}) do
        if key ~= "reason" and key ~= "wireReason" then record[key] = value end
    end
    return nil, record
end

-- Read "closed": an ABSENT or raising predicate is IN COMBAT, the half the registry and
-- every sibling adapter take: guessing "out of combat" would stage a player's stacks, or
-- empty a mail, on a client that may be mid-fight with nothing to say the call was
-- refused.
local inCombat = ActionKit.inCombat

-- Is a mailbox answering right now? Feature-detected BY SHAPE at call time and
-- never asserted: a build that cannot see the frame is one whose send it must not
-- arm, which is the fail-closed direction.
local function mailFrameOpen()
    local frame = _G.MailFrame
    if type(frame) ~= "table" or not callable(frame.IsShown) then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- ── The session latch and the persisted send mode ───────────────────────────
--
-- Two facts, kept apart. `latched` means staging cannot be verified (no readable
-- `GetSendMailItem`), the one state that switches the family off for the session.
-- `guided` means the client refused our `SendMail`, so the player presses Blizzard's Send
-- while this file stages, verifies and observes; it is persisted per flavor and is not
-- the registry's `player-executes`, which would refuse the click that stages (attaching
-- is often allowed where the send is not).

local latched = false

-- Keyed by flavor rather than by (flavor, generation): the auction-house generation
-- says nothing about a mailbox, and a key carrying it would record two answers to
-- one question on an account that plays both houses.
local function guidedKey(self)
    local flavorKey = "unplaced"
    if callable(self.ActionFlavorKey) then
        local ok, value = pcall(self.ActionFlavorKey, self)
        if ok and type(value) == "string" then flavorKey = value end
    end
    return flavorKey .. "/mail"
end

local sessionGuided = {}

local function guidedStore(self)
    if not callable(self.GlobalTable) then return nil end
    local ok, store = pcall(self.GlobalTable, self, "mailSendMode")
    if not ok or type(store) ~= "table" then return nil end
    return store
end

--- How this client performs the send: `adapter` until it refuses once, then
--- `guided_manual`, persisted.
function BBB:MailSendMode()
    local key = guidedKey(self)
    local store = guidedStore(self)
    local held = (store and store[key]) or sessionGuided[key]
    if held == "guided_manual" then return "guided_manual" end
    return "adapter"
end

local function rememberGuided(self)
    local key = guidedKey(self)
    sessionGuided[key] = "guided_manual"
    local store = guidedStore(self)
    if store then store[key] = "guided_manual" end
end

--- The player's "try letting the addon send it again" press. Clears both the
--- session latch and the persisted guided mode, and nothing else.
function BBB:MailSendClearGuided()
    local key = guidedKey(self)
    sessionGuided[key] = nil
    local store = guidedStore(self)
    if store then store[key] = nil end
    latched = false
    return true
end

--- Whether the try-again press has anything to offer: false on a latched client (the
--- lane cannot read what it would send), true in the persisted guided mode, the one
--- state a retry can move. One home for the rule, so surfaces cannot disagree.
function BBB:MailSendTryAgainOffered()
    if latched then return false end
    return self:MailSendMode() == "guided_manual"
end

-- `Name-Realm` or a bare `Name`, split on the FIRST hyphen: a realm name can carry one
-- ("Azjol-Nerub") and a character name cannot. A leading or trailing hyphen falls
-- through to the bare-name reading.
local function splitRecipient(recipient)
    if type(recipient) ~= "string" or recipient == "" then return nil end
    if #recipient > MAX_RECIPIENT_BYTES then return nil end
    local name, realm = recipient:match("^([^%-]+)%-(.+)$")
    if name then return name, realm end
    return recipient, nil
end

-- ── The local recipient allowlist ───────────────────────────────────────────
--
-- The guild-alt case: a character that never ran this addon is reached only through an
-- opt-in the player types, never a flag in a rewritable file. Kept in `db.global`, where
-- a corrupt section heals to empty, the fail-closed direction for an allowlist.

-- Which market an allowlist entry belongs to: the MARKET key (`<Realm>-<Faction>` on
-- every flavor), never the data key, which drops the faction on Retail; mail is not
-- faction-blind. Nil where unreadable, which refuses (`no_scope`) rather than reading an
-- unscoped row as permission.
local function allowScope(self)
    if not callable(self.GetMarketKey) then return nil end
    local ok, key = pcall(self.GetMarketKey, self)
    if not ok or type(key) ~= "string" or key == "" then return nil end
    return key
end

local function allowStore(self)
    if not callable(self.GlobalTable) then return nil end
    local ok, store = pcall(self.GlobalTable, self, "mailAllowedRecipients")
    if not ok or type(store) ~= "table" then return nil end
    return store
end

-- An earlier build's per-market write stamp, under the integer key 0. Nothing writes it
-- now, but a saved market may still carry it, so every reader steps over it (string keys
-- and values only); it is never read as permission.
local ALLOW_STAMP_KEY = 0

-- How many names a market holds: every key but an earlier build's stamp.
local function nameCount(rows)
    local count = 0
    for key in pairs(rows) do
        if key ~= ALLOW_STAMP_KEY then count = count + 1 end
    end
    return count
end

-- How many markets the store holds.
local function marketCount(store)
    local count = 0
    for _ in pairs(store) do count = count + 1 end
    return count
end

-- The comparison form: the client is case-insensitive about a character name and
-- the plan's own spelling is what the player reads, so the STORED key is folded and
-- the rendered value is the name as typed.
local function foldName(name)
    if type(name) ~= "string" then return nil end
    name = name:match("^%s*(.-)%s*$")
    if name == "" or #name > MAX_RECIPIENT_BYTES then return nil end
    return name:lower(), name
end

-- A realm's comparison form: case-folded, without the spaces and hyphens the
-- client's normalized spelling drops, so "Bloodsail Buccaneers" (the display form)
-- and "BloodsailBuccaneers" (the normalized one) name one realm.
local function foldRealm(realm)
    if type(realm) ~= "string" then return nil end
    local folded = realm:gsub("[%s%-]", ""):lower()
    if folded == "" then return nil end
    return folded
end

-- The store key for one entry. A BARE entry is the folded name and matches that
-- name on any realm, which is the reading it always had; a REALM-QUALIFIED entry
-- (`Averys-Atiesh`, the form the reserved-word note sends a player named Ed or
-- List to) is split exactly as a recipient is and matches that realm alone.
local function allowKey(name, realm)
    local folded = foldName(name)
    if not folded then return nil end
    if realm == nil then return folded end
    local foldedRealm = foldRealm(realm)
    if not foldedRealm then return nil end
    return folded .. "-" .. foldedRealm
end

-- The key a typed allow argument is stored under, plus the spelling as typed.
local function allowKeyOf(typed)
    local _, trimmed = foldName(typed)
    if not trimmed then return nil end
    local name, realm = splitRecipient(trimmed)
    if not name then return nil end
    return allowKey(name, realm), trimmed
end

-- A name came onto or off the list with no client event to say so: the Mail section's
-- rows read it, so the refusal the player just answered goes at once.
local function allowChanged(self)
    if callable(self.LogisticsSectionChanged) then
        pcall(self.LogisticsSectionChanged, self, "mail")
    end
end

--- Every allowed recipient on this realm-faction, as the names the player typed,
--- sorted. A FRESH array: a caller cannot empty the store by holding its list.
function BBB:MailRecipientAllowlist()
    local out = {}
    local scope = allowScope(self)
    local store = allowStore(self)
    local rows = scope and store and store[scope]
    if type(rows) ~= "table" then return out end
    for _, value in pairs(rows) do
        if type(value) == "string" then out[#out + 1] = value end
    end
    table.sort(out)
    return out
end

--- Allow one recipient on this realm-faction. Returns true, or false plus a closed
--- word (`invalid_name`, `no_scope`, `store_unreadable`, `full`, `markets_full`).
function BBB:AllowMailRecipient(name)
    local folded, typed = allowKeyOf(name)
    if not folded then return false, "invalid_name" end
    local scope = allowScope(self)
    if not scope then return false, "no_scope" end
    local store = allowStore(self)
    if not store then return false, "store_unreadable" end
    local rows = store[scope]
    if type(rows) ~= "table" then
        -- A market the store does not hold yet takes a market slot, and past the bound
        -- the write is refused: a list the player wrote is never emptied to make room.
        local markets = math.max(1,
            math.floor(tonumber(BBB.MAIL_ALLOWED_RECIPIENT_MARKETS_MAX) or 20))
        if marketCount(store) >= markets then return false, "markets_full" end
        rows = {}
        store[scope] = rows
    end
    if rows[folded] ~= nil then return true end
    local cap = math.max(1, math.floor(tonumber(BBB.MAIL_ALLOWED_RECIPIENTS_MAX) or 24))
    if nameCount(rows) >= cap then return false, "full" end
    rows[folded] = typed
    allowChanged(self)
    return true
end

--- Forget one allowed recipient. True when a row was removed.
function BBB:ForgetMailRecipient(name)
    local folded = allowKeyOf(name)
    if not folded then return false end
    local scope = allowScope(self)
    local store = allowStore(self)
    local rows = scope and store and store[scope]
    if type(rows) ~= "table" then return false end
    -- A qualified entry recorded before the key split the realm off was stored
    -- under its whole folded spelling; it matched nothing then, and it is still
    -- the player's to remove.
    local legacy = foldName(name)
    if rows[folded] == nil and (legacy == nil or rows[legacy] == nil) then return false end
    rows[folded] = nil
    if legacy ~= nil then rows[legacy] = nil end
    -- A market left with no names goes whole, an earlier build's stamp and all: kept,
    -- it would hold a slot of the market bound for no name at all, and emptying one's
    -- names is how a player makes room for another market.
    if nameCount(rows) == 0 then store[scope] = nil end
    allowChanged(self)
    return true
end

-- Whether the player allowed this recipient here. `realm` is the realm the plan
-- named, or nil for a bare recipient — which is a character on the SENDER's own
-- realm, so a qualified entry for either spelling of that realm matches it.
local function allowlisted(self, name, realm, sender)
    local scope = allowScope(self)
    local store = allowStore(self)
    local rows = scope and store and store[scope]
    if type(rows) ~= "table" then return false end
    local bare = allowKey(name, nil)
    if bare == nil then return false end
    if rows[bare] ~= nil then return true end
    local realms = { realm }
    if realm == nil and type(sender) == "table" then
        realms = { sender.realm, sender.displayRealm }
    end
    for index = 1, 2 do
        local key = realms[index] and allowKey(name, realms[index]) or nil
        if key ~= nil and rows[key] ~= nil then return true end
    end
    return false
end

-- ── The recipient rule ──────────────────────────────────────────────────────

-- The sending character's own realm, faction and game version, read live. Every
-- comparison below is against THIS, never against a value from the chunk.
local function senderIdentity(self)
    local row = {}
    local name = callable(BBB.GetPlayerName) and BBB:GetPlayerName() or nil
    row.name = type(name) == "string" and name or nil
    if callable(self.GetUploadRealmName) then
        local ok, realm = pcall(self.GetUploadRealmName, self)
        if ok and type(realm) == "string" then row.realm = realm end
    end
    if callable(self.GetRealmDisplayName) then
        local ok, realm = pcall(self.GetRealmDisplayName, self)
        if ok and type(realm) == "string" then row.displayRealm = realm end
    end
    if callable(self.GetUploadFaction) then
        local ok, faction = pcall(self.GetUploadFaction, self)
        if ok and type(faction) == "string" then row.faction = faction end
    end
    -- The game version in the WIRE's words, because that is what it is compared
    -- with: `recipientGameVersion` is a `WORKFLOW_FLAVORS` member, and
    -- `GetGameVersion`'s slug spells Retail `retail` where the wire says `mainline`
    -- and SoD `classic-era` where the wire says `sod`, so every own alt on those
    -- clients read as another game version. `UploadFlavorAndRegion` is the one door
    -- the upload lanes and the plan's own scope gate already take for that word.
    if callable(self.UploadFlavorAndRegion) then
        local ok, flavor = pcall(self.UploadFlavorAndRegion, self)
        if ok and type(flavor) == "string" then row.gameVersion = flavor end
    end
    return row
end

-- Is this name a character THIS account has actually observed, on this realm and
-- faction? Read from `db.global.characters`, which every capture writes, and never
-- from the chunk's own `recipientIsOwnCharacter` boolean.
local function registryVerified(self, name, sender)
    if type(name) ~= "string" or name == "" then return false end
    if not callable(self.GlobalTable) then return false end
    local ok, chars = pcall(self.GlobalTable, self, "characters")
    if not ok or type(chars) ~= "table" then return false end
    local folded = name:lower()
    for _, entry in pairs(chars) do
        if type(entry) == "table" and type(entry.name) == "string"
            and entry.name:lower() == folded then
            local realmOk = sender.realm == nil
                or entry.normalizedRealm == nil
                or entry.normalizedRealm == sender.realm
            local factionOk = sender.faction == nil
                or entry.faction == nil
                or entry.faction == sender.faction
            if realmOk and factionOk then return true end
        end
    end
    return false
end

-- The verdict for one mail task's recipient, re-derived here and never trusted
-- from the chunk.
--
-- The verdict is one of `own_character`, `allowlisted`, `unverified` or
-- `incompatible`, and it comes with the detail it was reached on:
-- `{ name, realm, registryVerified, assumed }`.
function BBB:MailRecipientVerdict(action)
    local detail = { registryVerified = false, assumed = false }
    if type(action) ~= "table" then return "unverified", detail end
    local name, realm = splitRecipient(action.recipient)
    if not name then return "unverified", detail end
    detail.name, detail.realm = name, realm
    detail.assumed = action.recipientAssumed == true

    local sender = senderIdentity(self)
    detail.senderRealm = sender.realm
    detail.senderFaction = sender.faction

    -- A resolved recipient must share this character's realm, faction and game version
    -- (v1 permits same-realm-faction transfers only; the failure is an unrecoverable
    -- delivery to a stranger). An assumed recipient skips the comparison: its compiled
    -- triple is the sender's own, so it would pass for exactly that stranger.
    if not detail.assumed then
        if realm ~= nil and sender.realm ~= nil and sender.displayRealm ~= nil
            and realm ~= sender.realm and realm ~= sender.displayRealm then
            return "incompatible", detail
        end
        if type(action.recipientFaction) == "string" and sender.faction ~= nil
            and action.recipientFaction ~= sender.faction then
            return "incompatible", detail
        end
        if type(action.recipientGameVersion) == "string" and sender.gameVersion ~= nil
            and action.recipientGameVersion ~= sender.gameVersion then
            return "incompatible", detail
        end
        detail.registryVerified = registryVerified(self, name, sender)
        if detail.registryVerified then return "own_character", detail end
    end

    if allowlisted(self, name, realm, sender) then return "allowlisted", detail end
    return "unverified", detail
end

-- ── The client surface ──────────────────────────────────────────────────────

--- What this family can do on this client right now: capability only, no numbers,
--- no server request — the level `/bbb verify` and an idle panel may both call.
function BBB:MailSendCapability()
    if latched then
        return { available = false, reason = "unverified_client", generation = "n/a" }
    end
    -- Staging verification is the capability floor, not the send: without readable slots
    -- and their links (`GetSendMailItem` names no suffix) this lane cannot say what the
    -- player is about to send.
    if not callable(_G.GetSendMailItem) or not callable(_G.GetSendMailItemLink) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    if not callable(_G.ClickSendMailItemButton) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    if not mailFrameOpen() then
        return { available = false, reason = "frame_closed", generation = "n/a" }
    end
    return { available = true, reason = "ok", generation = "n/a" }
end

-- The variant the link names, or nil plus `false` when it names none the wire's key
-- grammar can carry, and a third answer: whether the client handed over a link this
-- file could read at all (a slot without one is the only one the game "has not said"
-- about). An itemID-only match is never the answer: on random-suffix greens it would
-- mail one variant in place of another, and the wire's key tuple has one id cell for
-- exactly that reason.
local function variantOf(link)
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parser) then return nil, false, false end
    local id, variant, representable = parser(link)
    if not id then return nil, false, false end
    return variant, representable and true or false, true
end

-- The sentence a bag slot's version refusal says: a link that names a version the task's
-- key cannot is the truth to tell, and only a slot with no link waits on the game.
local function unnamedVersionText()
    return label("MAIL_SEND_BLOCK_VARIANT_UNADDRESSABLE",
        "this version of the item cannot be mailed from here; attach it by hand.")
end

-- `i:2589` / `i:2589:12` -> 2589, 12. Nil for anything the key grammar cannot name.
local function parseItemKey(key)
    if type(key) ~= "string" then return nil end
    local id, variant = key:match("^i:(%d+):?(%d*)$")
    id = positiveInt(tonumber(id))
    if not id then return nil end
    if variant == "" then return id, nil end
    return id, tonumber(variant)
end

-- How many attachment slots this mail may use. The live constant bounds the wire's
-- own twelve DOWNWARD and never upward: the plan was compiled against the schema
-- bound, so a client claiming more slots does not license a larger mail.
local function attachmentCap()
    local cap = math.max(1, math.floor(tonumber(BBB.MAIL_ATTACHMENTS_MAX) or 12))
    local live = tonumber(_G.ATTACHMENTS_MAX_SEND)
    if live and live >= 1 and math.floor(live) < cap then cap = math.floor(live) end
    return cap
end

-- The variant a STAGED slot's own link names, read the way the pickup check reads a
-- bag slot's: through `Containers.ParseItemLink`, and `false` for "not read" where
-- the client handed over no link, the parser could not read the one it did, or the
-- link names another item than the slot's own id.
local function stagedVariant(link, itemId)
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parser) or itemId == nil then return nil, false end
    local id, variant, representable = parser(link)
    if id == nil or id ~= itemId then return nil, false end
    return variant, representable and true or false
end

-- Every slot the outgoing mail holds, read as a set, each with the variant its own link
-- names (`GetSendMailItem` names no suffix). Nil where the client publishes no readable
-- slot or slot link, the one state this lane cannot work in.
local function stagedSlots(cap)
    local get, linkOf = _G.GetSendMailItem, _G.GetSendMailItemLink
    if not callable(get) or not callable(linkOf) then return nil end
    local rows = {}
    for index = 1, cap do
        local ok, name, itemID, _, count = pcall(get, index)
        if ok and name ~= nil then
            local itemId = tonumber(itemID)
            local variant, variantKnown = nil, false
            local linked, link = guarded(linkOf, index)
            if linked then variant, variantKnown = stagedVariant(link, itemId) end
            rows[#rows + 1] = {
                index = index,
                name = type(name) == "string" and name or nil,
                itemId = itemId,
                qty = tonumber(count) or 1,
                variant = variant,
                variantKnown = variantKnown,
            }
        end
    end
    return rows
end

-- The key a staged slot and a task item are compared under: the item id AND the
-- variant, because two versions of one base id are two items to the client, to the
-- wire's key grammar and to the character receiving the mail.
local function variantKey(itemId, variant)
    return tostring(itemId) .. ":" .. tostring(variant or "")
end

-- The multiset a staged set and a task's `items[]` are compared as: (item id,
-- variant) to total quantity. Answers those totals, whether any slot's variant went
-- unread (such a slot is in no total: a slot whose link cannot be read is NOT a
-- match, whatever its id and count say), and the totals by item id alone. Nil where
-- a slot's id was not read.
local function totalsOfSlots(rows)
    local totals, unread, byItem = {}, false, {}
    for _, row in ipairs(rows) do
        local id = row.itemId
        if id == nil then return nil end
        byItem[id] = (byItem[id] or 0) + (row.qty or 0)
        if row.variantKnown then
            local key = variantKey(id, row.variant)
            totals[key] = (totals[key] or 0) + (row.qty or 0)
        else
            unread = true
        end
    end
    return totals, unread, byItem
end

local function totalsOfItems(items)
    local totals, byItem = {}, {}
    for _, item in ipairs(items) do
        local key = variantKey(item.itemId, item.variant)
        totals[key] = (totals[key] or 0) + item.qty
        byItem[item.itemId] = (byItem[item.itemId] or 0) + item.qty
    end
    return totals, byItem
end

local function totalsEqual(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for id, qty in pairs(a) do
        if b[id] ~= qty then return false end
    end
    for id, qty in pairs(b) do
        if a[id] ~= qty then return false end
    end
    return true
end

-- How a staged set reads against the task's items: nil where it IS them, by item,
-- variant and count; `variant_unresolved` where the items and counts are the task's
-- but some slot's version could not be read; `staging_mismatch` for anything else.
local function stagedVerdict(rows, items)
    local totals, unread, byItem = totalsOfSlots(rows)
    local wanted, wantedByItem = totalsOfItems(items)
    if totals == nil or not totalsEqual(byItem, wantedByItem) then
        return "staging_mismatch"
    end
    if unread then return "variant_unresolved" end
    if not totalsEqual(totals, wanted) then return "staging_mismatch" end
    return nil
end

-- The picks are ordered by bag then slot wherever they leave this file, because the
-- staging chain attaches in the order it is handed and a set that arrived in a
-- different order on two reads is a mail composed differently on two clicks.
local function bySlot(a, b)
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

-- An exact whole-stack combination for `want`, or nil. A search, not a first-fit walk
-- (7 + 5 + 5 for 10 must find 5 + 5). Bounded both ways because it runs inside a
-- repaint: at most `MAIL_STACK_SEARCH_STACKS` stacks, largest first, and
-- `MAIL_STACK_SEARCH_SUMS` partial totals; running out refuses, fail-closed.
local function exactStacks(candidates, want)
    local order = {}
    for index, pick in ipairs(candidates) do order[index] = pick end
    table.sort(order, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return bySlot(a, b)
    end)
    local stackCap = math.max(1, math.floor(tonumber(BBB.MAIL_STACK_SEARCH_STACKS) or 24))
    local sumCap = math.max(1, math.floor(tonumber(BBB.MAIL_STACK_SEARCH_SUMS) or 512))

    -- `reach[total]` is how that total was first reached: the total before the pick,
    -- and which stack the pick was. Every stack is used AT MOST ONCE, which is what
    -- the per-round snapshot below enforces.
    local reach, sums, found = { [0] = { prev = nil } }, { 0 }, false
    for index = 1, math.min(#order, stackCap) do
        local count = order[index].count
        if count > 0 and count <= want then
            local before = #sums
            for i = 1, before do
                local sum = sums[i]
                local next_ = sum + count
                if next_ <= want and reach[next_] == nil then
                    reach[next_] = { prev = sum, pick = order[index] }
                    if next_ == want then found = true break end
                    if #sums >= sumCap then return nil end
                    sums[#sums + 1] = next_
                end
            end
        end
        if found then break end
    end
    if not found then return nil end

    local picks, sum = {}, want
    while sum > 0 do
        local node = reach[sum]
        if node == nil or node.pick == nil then return nil end
        picks[#picks + 1] = node.pick
        sum = node.prev
    end
    table.sort(picks, bySlot)
    return picks
end

-- The whole-stack plan for one item: which slots, in deterministic order, add up to
-- exactly the quantity the task asked for. Whole stacks only — splitting inside a
-- send lane is a container write this domain's source guard reserves, and a split
-- that stranded a portion in a mail frame is worse than a refusal one drag fixes.
local function stacksFor(itemId, variant, want)
    local api = BBB.Containers.readApi()
    if not api then return nil, "item_absent" end
    local candidates, picks, taken, total = {}, {}, 0, 0
    local unreadable, unnamed, wrongVariant = false, false, false
    local scratch = {}
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        -- The count is read raw: a raise reaches the caller's containment rather than
        -- reading as an empty bag ("not in your bags" would be a wrong sentence).
        local slots = tonumber(api.slots(bag)) or 0
        for slot = 1, slots do
            local held = BBB.Containers.readSlot(api, bag, slot, scratch)
            local id, count, link = held and held.itemId, held and held.count, held and held.link
            if id == itemId then
                local slotVariant, representable, linked = variantOf(link)
                if not linked then
                    unreadable = true
                elseif not representable then
                    unnamed = true
                elseif slotVariant ~= variant then
                    wrongVariant = true
                else
                    total = total + count
                    local pick = {
                        bag = bag, slot = slot, count = count,
                        itemId = itemId, variant = variant,
                    }
                    candidates[#candidates + 1] = pick
                    -- The first-fit pass, kept as the CHEAP path: the ordinary bag
                    -- holds one stack of the amount asked for, and that answer costs
                    -- one comparison rather than a search.
                    if taken < want and count <= (want - taken) then
                        picks[#picks + 1] = pick
                        taken = taken + count
                    end
                end
            end
        end
    end
    if taken == want then return picks end
    if total >= want then
        local exact = exactStacks(candidates, want)
        if exact then return exact end
        return nil, "stack_unsplit"
    end
    if total > 0 then return nil, "qty_short", total end
    if unreadable then return nil, "variant_unresolved" end
    if unnamed then return nil, "variant_unresolved", nil, unnamedVersionText() end
    if wrongVariant then return nil, "variant_mismatch" end
    return nil, "item_absent"
end

-- ── The plan side ───────────────────────────────────────────────────────────

local taskRecord = ActionKit.taskRecord

-- The validated `action` block for a uid, through the one reachable route, plus the
-- choke's own refusal word. An absent accessor is `adapter_unsupported`, not
-- `plan_stale`: no sync would fix it.
local function freshAction(self, uid)
    if not callable(self.WorkflowActionTask) then return nil, "adapter_unsupported" end
    local ok, action, reason = pcall(self.WorkflowActionTask, self, uid)
    if not ok then return nil, "plan_stale" end
    if type(action) ~= "table" then
        if reason == "adapter_disabled" then return nil, "adapter_disabled" end
        if reason == "adapter_unsupported" then return nil, "adapter_unsupported" end
        if reason == "house_closed" then return nil, "mailbox_closed" end
        if reason == "in_combat" then return nil, "in_combat" end
        if reason == "wrong_character" then return nil, "wrong_character" end
        if reason == "plan_stale" then return nil, "plan_stale" end
        return nil, "validation_failed"
    end
    return action
end

-- A money leaf's copper, or 0 for the `{reason=…}` absence arm. A leaf this build
-- cannot read at all answers nil, which the caller refuses.
local function leafCopper(leaf)
    if leaf == nil then return 0 end
    if type(leaf) ~= "table" then return nil end
    if leaf.reason ~= nil then return 0 end
    local copper = tonumber(leaf.copper)
    if copper == nil or copper < 0 or copper ~= math.floor(copper) then return nil end
    return copper
end

-- The first of the task's items the player put on their own "skip always" list,
-- or nil. Read through the same feature-detected accessor every sibling family
-- reads (`Logistics.lua` owns the store), and a build without it skips nothing.
-- Mail is the strictest reader of the list rather than the exception: its action is
-- an irreversible transfer to another character.
local function ignoredItem(self, items)
    if not callable(self.LogisticsIgnored) then return nil end
    for _, item in ipairs(items) do
        local ok, ignored = pcall(self.LogisticsIgnored, self, item.key)
        if ok and ignored == true then return item.key end
    end
    return nil
end

-- The task's attachments, as `{ itemId, variant, qty, key }`, or nil plus a word.
local function readItems(action)
    local items = action.items
    if type(items) ~= "table" then return nil, "validation_failed" end
    local out = {}
    for _, entry in ipairs(items) do
        if type(entry) ~= "table" then return nil, "validation_failed" end
        local id, variant = parseItemKey(entry.k)
        local qty = positiveInt(tonumber(entry.q))
        if not id or not qty then return nil, "validation_failed" end
        out[#out + 1] = { itemId = id, variant = variant, qty = qty, key = entry.k }
    end
    if #out == 0 then return nil, "validation_failed" end
    return out
end

-- The three facts gate 7 puts on the confirmation VERBATIM and re-reads immediately
-- before the call. Built from one block, so the panel and the re-read can never be
-- looking at two different readings of the same mail.
local function confirmFacts(action, items)
    local cod = leafCopper(action.codCopper)
    local money = leafCopper(action.attachMoneyCopper)
    if cod == nil or money == nil then return nil, "validation_failed" end
    -- v1 pins both to zero on the wire. A non-zero one is refused rather than sent
    -- with the figure silently dropped: the confirmation would then name money the
    -- send was never going to carry.
    if cod > 0 or money > 0 then return nil, "money_unsupported" end
    -- The wire bounds the subject at 64 and the body at 200 UTF-16 units; these are the
    -- plan choke's byte bounds for them, four bytes a unit, as for the recipient.
    local subject = action.subject
    if type(subject) ~= "string" or subject == "" or #subject > 256 then
        return nil, "validation_failed"
    end
    local body = action.bodyText
    if body ~= nil and (type(body) ~= "string" or #body > 800) then
        return nil, "validation_failed"
    end
    local names = {}
    for index, item in ipairs(items) do
        names[index] = ("%s x%d"):format(item.key, item.qty)
    end
    return {
        recipient = action.recipient,
        codCopper = cod,
        attachMoneyCopper = money,
        subject = subject,
        bodyText = body,
        itemCount = #items,
        items = names,
    }
end

-- Whether two confirmation readings describe the same mail. Compared field by field
-- rather than by a digest, so the diff a refusal carries names WHICH fact moved.
local function confirmDiff(was, now)
    if type(now) ~= "table" then return "recipient" end
    if was.recipient ~= now.recipient then return "recipient" end
    if was.codCopper ~= now.codCopper then return "codCopper" end
    if was.attachMoneyCopper ~= now.attachMoneyCopper then return "attachMoneyCopper" end
    if was.subject ~= now.subject then return "subject" end
    if was.itemCount ~= now.itemCount then return "items" end
    for index, text in ipairs(was.items) do
        if now.items[index] ~= text then return "items" end
    end
    return nil
end

-- ── prepare: the adapter's own live revalidation ────────────────────────────

-- Everything the send needs, revalidated against the client now, or nil plus the refusal
-- the row renders. The `action` block is read through `BBB:WorkflowActionTask` only:
-- `request` is `{ taskUid }`, and a caller-supplied block, which never passed the plan
-- choke, is never read.
function BBB:MailSendPrepare(request)
    ensureRegistered(self)
    if type(request) ~= "table" then return refuse("validation_failed") end
    local uid = request.taskUid
    if type(uid) ~= "string" or uid == "" then return refuse("validation_failed") end

    if callable(self.ActionFamilyEnabled) then
        local ok, enabled = pcall(self.ActionFamilyEnabled, self, "mail")
        if not ok or enabled ~= true then return refuse("adapter_disabled") end
    end
    if latched then return refuse("adapter_unsupported") end

    local capability = self:MailSendCapability()
    if not capability.available then
        if capability.reason == "frame_closed" then return refuse("mailbox_closed") end
        return refuse("adapter_unsupported")
    end
    if inCombat("closed") then return refuse("in_combat") end

    local action, chokeReason = freshAction(self, uid)
    if not action then return refuse(chokeReason or "plan_stale") end

    local items, itemReason = readItems(action)
    if not items then return refuse(itemReason or "validation_failed") end
    local skipped = ignoredItem(self, items)
    if skipped then return refuse("item_ignored", { itemKey = skipped }) end
    local cap = attachmentCap()
    if #items > cap then
        return refuse("attachments_over_cap", { have = cap, want = #items })
    end

    local confirm, confirmReason = confirmFacts(action, items)
    if not confirm then return refuse(confirmReason or "validation_failed") end

    local verdict, detail = self:MailRecipientVerdict(action)
    if verdict == "incompatible" then
        return refuse("recipient_incompatible", { recipient = detail })
    end
    if verdict ~= "own_character" and verdict ~= "allowlisted" then
        return refuse("recipient_unverified", { recipient = detail })
    end

    -- The bags, per item and variant, in the order the staging chain uses. The entries
    -- of one key are summed and planned once, so two entries for one item pick different
    -- stacks and a total the bags do not hold is refused.
    local groups, order = {}, {}
    for _, item in ipairs(items) do
        local key = item.itemId .. "|" .. tostring(item.variant)
        local group = groups[key]
        if group == nil then
            group = { itemId = item.itemId, variant = item.variant, key = item.key, qty = 0 }
            groups[key] = group
            order[#order + 1] = group
        end
        group.qty = group.qty + item.qty
    end
    local staging = {}
    local slots = 0
    for index, group in ipairs(order) do
        local picks, reason, have, said = stacksFor(group.itemId, group.variant, group.qty)
        if not picks then
            return refuse(reason or "item_absent",
                { itemKey = group.key, want = group.qty, have = have, sentence = said })
        end
        staging[index] = picks
        slots = slots + #picks
    end
    if slots > cap then
        return refuse("attachments_over_cap", { have = cap, want = slots })
    end

    local record = taskRecord(self, uid)
    local stamps = ActionKit.planState(self, true) and self:WorkflowReceiptStamps(uid) or {}
    return {
        family = "mail",
        taskUid = uid,
        taskRevision = record and record.revision or nil,
        planSequence = stamps.planSequence,
        deviceRef = stamps.deviceRef,
        recipient = confirm.recipient,
        recipientVerdict = verdict,
        recipientDetail = detail,
        subject = confirm.subject,
        bodyText = confirm.bodyText,
        items = items,
        staging = staging,
        attachmentCap = cap,
        confirm = confirm,
        mode = self:MailSendMode(),
        armGeneration = nil,
    }
end

-- ── The observation window ──────────────────────────────────────────────────

local attempt = nil        -- the outstanding attempt, or nil
local lastOutcome = nil    -- what the last closed window concluded
local observeFrame = nil
local observeArmed = false
local listenerState = nil  -- { [event] = "armed" | "unknown" }
local sendCalls = 0
local lastRefusal = nil
local machineState = "idle"
-- The guided row's watch: a task-list mail the player sends by hand with Blizzard's own
-- Send, read by the same press and frame evidence as a hand-off, with no call of ours
-- behind it. An attempt, while one stands, is what every send event is about.
local watch = nil

local settleAttempt

-- The send row the mail events are read against: the attempt, else the guided watch.
local function liveRow()
    if attempt ~= nil and not attempt.done then return attempt end
    if watch ~= nil and not watch.done then return watch end
    return nil
end

-- Whether the outstanding send's own mail is with the server: the adapter's call made, or
-- the player's press on a hand-off seen, and no secure-transfer dialog holding it.
local function sendOut()
    local row = liveRow()
    return row ~= nil and not row.secureConfirm
        and (row.mode ~= "guided_manual" or row.sendSeen == true)
end

local receipt = ActionKit.receipt

-- The ledger row for a confirmed send. A money fact that is both a receipt and
-- ledger evidence is recorded on BOTH lanes independently, and neither is gated on
-- the other: a device with `tasks` granted and `ledger` revoked still completes the
-- task, and a device with `ledger` granted still books the transfer.
local function ledgerRow(self, row)
    if not callable(self.RecordLedgerObservation) then return false end
    local items = {}
    for index, item in ipairs(row.items) do
        items[index] = { itemId = item.itemId, qty = item.qty }
    end
    local ok, stored = pcall(self.RecordLedgerObservation, self, "mail_sent_observed", {
        basis = row.basis,
        items = items,
        itemName = row.itemName,
        codCopper = 0,
        moneyCopper = 0,
    })
    return ok and stored == true
end

local function disarmObserver()
    if not observeArmed or not observeFrame then return end
    if callable(observeFrame.UnregisterEvent) then
        for _, event in ipairs(SEND_SUCCESS_EVENTS) do
            pcall(observeFrame.UnregisterEvent, observeFrame, event)
        end
        pcall(observeFrame.UnregisterEvent, observeFrame, SEND_FAILED_EVENT)
        for _, event in ipairs(SEND_ABORT_EVENTS) do
            pcall(observeFrame.UnregisterEvent, observeFrame, event)
        end
        pcall(observeFrame.UnregisterEvent, observeFrame, SECURE_CONFIRM_EVENT)
        pcall(observeFrame.UnregisterEvent, observeFrame, SECURE_CANCEL_EVENT)
        pcall(observeFrame.UnregisterEvent, observeFrame, SEND_INFO_EVENT)
    end
    observeArmed = false
end

-- The guided watch goes; the send events go with it unless an attempt still reads them.
local function dropWatch()
    watch = nil
    if attempt == nil or attempt.done then disarmObserver() end
end

local function observeSeconds()
    return math.max(0, tonumber(BBB.MAIL_SEND_OBSERVE_SECONDS) or 10)
end

local function guidedSeconds()
    return math.max(0, tonumber(BBB.MAIL_SEND_GUIDED_SECONDS) or 120)
end

-- The window's deadline. NOT a retry and not an action: the only thing it does is
-- decide what to RECORD when it comes due. `C_Timer.After` cannot be cancelled, so
-- every arm is numbered and one a later arm replaced stands down when it fires.
local function armDeadline(row, seconds)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return end
    row.deadline = (row.deadline or 0) + 1
    local armedAs = row.deadline
    pcall(timer.After, seconds, function()
        if attempt ~= row or row.done or row.deadline ~= armedAs then return end
        -- Blizzard's secure-transfer dialog is the player's to answer, so the window
        -- waits on it once, as long as a hand-off waits on a press, but still ends:
        -- holding the in-flight slot until the mailbox closes would refuse every send.
        if row.secureConfirm and not row.dialogGrace then
            row.dialogGrace = true
            armDeadline(row, guidedSeconds())
            return
        end
        pcall(settleAttempt, BBB)
    end)
end

-- Whether the name the player's frame sent to is the task's recipient. The client
-- is case-insensitive about a character name, and a bare name is a character on the
-- sender's own realm (either spelling of it), so a bare spelling on one side and a
-- realm-qualified one on the other still name one character.
local function realmSet(realm, sender)
    local set = {}
    local function add(value)
        local folded = foldRealm(value)
        if folded then set[folded] = true end
    end
    if realm ~= nil then
        add(realm)
    else
        add(sender.realm)
        add(sender.displayRealm)
    end
    return set
end

local function sameRecipient(self, typed, planned)
    local typedName, typedRealm = splitRecipient(typed)
    local plannedName, plannedRealm = splitRecipient(planned)
    local typedFolded, plannedFolded = foldName(typedName), foldName(plannedName)
    if typedFolded == nil or typedFolded ~= plannedFolded then return false end
    if typedRealm == nil and plannedRealm == nil then return true end
    local sender = senderIdentity(self)
    local mine = realmSet(plannedRealm, sender)
    for folded in pairs(realmSet(typedRealm, sender)) do
        if mine[folded] then return true end
    end
    return false
end

-- How the frame reads against a hand-off's verified set right now: nil where it IS
-- that set, the refusal word where something else is in it, "empty" where it holds
-- nothing, and false where it cannot be read.
local function frameVerdict(row)
    local held = stagedSlots(row.attachmentCap or attachmentCap())
    if held == nil then return false end
    if #held == 0 then return "empty" end
    return stagedVerdict(held, row.items)
end

-- The hand-off's own reading of the frame on each MAIL_SEND_INFO_UPDATE until the press:
-- whether the player changed what it verified. A frame emptying while a mail command is
-- with the server is the send taking it. Each reading keeps its frame clock beside the
-- last one from an earlier frame, since a reading in the press's own frame is the send's,
-- which `notePress` sets aside.
local function noteFrameChange(row)
    if row.mode ~= "guided_manual" or row.sendSeen then return end
    local verdict = frameVerdict(row)
    if verdict == false then return end
    if verdict == "empty" and commandPending ~= nil and commandPending() == true then
        return
    end
    local now = frameClock ~= nil and frameClock() or nil
    if now == nil or row.frameReadAt ~= now then
        row.frameChangedBefore = row.frameChanged
        row.frameReadAt = now
    end
    row.frameChanged = verdict ~= nil
end

-- A hand-off back to waiting for the player's press, after a press that was not this
-- task's mail left the staged set where it was.
local function awaitPress(row)
    row.sendSeen = false
    row.sendForeign = nil
    row.secureConfirm = false
    row.dialogGrace = nil
    -- Whatever the failed press left in the frame is now the reading to beat.
    row.frameChanged = frameVerdict(row) ~= nil
    row.frameChangedBefore = row.frameChanged
    row.frameReadAt = nil
    -- A guided row's watch has no window to time out: it stands while its row does.
    if not row.watch then armDeadline(row, guidedSeconds()) end
end

-- Blizzard's own money box (`SendMailMoney`), which its Send applies as a COD or as
-- money right before `SendMail` and resets only when MAIL_SEND_SUCCESS arrives; nil
-- where this client does not show it to us.
local function moneyBoxCopper()
    local box, read = _G.SendMailMoney, _G.MoneyInputFrame_GetCopper
    if box == nil or not callable(read) then return nil end
    local ok, value = pcall(read, box)
    if not ok then return nil end
    return tonumber(value)
end

-- One of the outgoing mail's money fields as the client reports it, or nil.
local function sendMoneyField(fn)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn)
    if not ok then return nil end
    return tonumber(value)
end

-- The player's press of Blizzard's Send (`SendMailMailButton`, whose click runs
-- MailFrame.lua's `SendMailFrame_SendMail`; the To: field resets only on
-- MAIL_SEND_SUCCESS): a script post-hook on that click reads the recipient at the press
-- and writes nothing, never a secure forward or a `hooksecurefunc` on a protected call.
-- Installed once per button; a guided hand-off listens to the first press after it.
local pressHookedOn = nil

-- The To: field's text, or nil where this client does not show it to us.
local function recipientField()
    local box = _G.SendMailNameEditBox
    if type(box) ~= "table" or not callable(box.GetText) then return nil end
    local ok, text = pcall(box.GetText, box)
    if not ok or type(text) ~= "string" then return nil end
    return text
end

local function notePress()
    local row = liveRow()
    if not row or row.mode ~= "guided_manual" or row.sendSeen then return end
    local typed = recipientField()
    -- An empty To: field sends nothing — the client refuses it at the mailbox — so
    -- it is no send in flight, and the hand-off keeps waiting for the real press.
    if typed ~= nil and not typed:match("%S") then return end
    row.sendSeen = true
    -- Where the field is readable, another name in it is not this task's mail.
    if typed ~= nil then
        row.sendForeign = not sameRecipient(BBB, typed, row.recipient)
    end
    -- Where the frame still answers at the press, anything but the verified set in it is
    -- not this task's mail; an empty or unreadable frame is judged by the hand-off's last
    -- reading from before the press's own frame.
    local verdict = frameVerdict(row)
    if verdict == "empty" or verdict == false then
        local changed = row.frameChanged
        local now = frameClock ~= nil and frameClock() or nil
        if now ~= nil and row.frameReadAt == now then changed = row.frameChangedBefore end
        if changed then row.sendForeign = true end
    elseif verdict ~= nil then
        row.sendForeign = true
    end
    -- Blizzard's Send applies its own money box right before `SendMail`, over the
    -- zeroes the hand-off set; a charge or gold on the mail is not the task's mail,
    -- which carries neither. Read on the mail's own fields where the client still
    -- reports them, and on the box, which Blizzard resets only once the mail went.
    local cod = sendMoneyField(_G.GetSendMailCOD)
    local money = sendMoneyField(_G.GetSendMailMoney)
    local boxed = moneyBoxCopper()
    if (cod ~= nil and cod > 0) or (money ~= nil and money > 0)
        or (boxed ~= nil and boxed > 0) then
        row.sendForeign = true
    end
    -- The press opens the ordinary window: the server answers a send in moments.
    if not row.watch then armDeadline(row, observeSeconds()) end
end

local function installPressHook()
    local button = _G.SendMailMailButton
    if type(button) ~= "table" or not callable(button.HookScript) then return end
    if pressHookedOn == button then return end
    local ok = pcall(button.HookScript, button, "OnClick", function()
        pcall(notePress)
    end)
    if ok then pressHookedOn = button end
end

-- Whether a `MAIL_SEND_SUCCESS` is THIS hand-off's mail leaving: `confirmed`;
-- `unknown` where the press sent something other than this task's mail (another
-- name, another set) and the verified set is gone from the frame with it; or nil
-- for "not this mail", and the window keeps waiting.
local function guidedSendEvidence(row)
    -- A press this client lets us see must have happened inside the window.
    if pressHookedOn ~= nil and not row.sendSeen then return nil end
    -- A guided row's set was staged by the player, not by this file: with no press to
    -- read, the frame's last reading before the send must have been exactly that set.
    if row.watch and not row.sendSeen and row.frameChanged ~= false then return nil end
    -- And the staged set must have LEFT the frame. Read by item id alone, so a slot
    -- whose link cannot be read never makes a set still in the frame look gone.
    local get = _G.GetSendMailItem
    if not callable(get) then return nil end
    for index = 1, row.attachmentCap or attachmentCap() do
        local ok, name, itemID = pcall(get, index)
        if not ok then return nil end
        if name ~= nil then
            local id = tonumber(itemID)
            if id == nil or row.itemIds[id] then return nil end
        end
    end
    if row.sendForeign then return "unknown" end
    return "confirmed"
end

-- A guided hand-off's reading of one mail event: true where the event answered the
-- window (the answer is on `row`), false where it is not this mail's and the window
-- keeps waiting.
local function guidedAnswer(row, event)
    -- A TAKE's success (matrix section 6.3). A send reports on its own name.
    if event == "MAIL_SUCCESS" then return false end
    if event == SEND_FAILED_EVENT or event == SECURE_CANCEL_EVENT then
        -- Only a send the player's press put in flight can fail — with none seen, a
        -- failure is a take's (section 6.3) — and only a press, or the client's
        -- secure-transfer dialog for a mail, can be declined (a held take's decline
        -- never reaches here).
        if event == SEND_FAILED_EVENT then
            if not row.sendSeen then return false end
        elseif not row.sendSeen and not row.secureConfirm then
            return false
        end
        if row.sendForeign then
            -- A mail that was not this task's did not go — or a take failed while it
            -- was held — so the task's own mail can still be sent from the frame, and
            -- the hand-off goes back to waiting either way.
            awaitPress(row)
            return false
        end
        -- While Blizzard's dialog HOLDS this task's mail nothing is in flight but
        -- the player's answer to it, so a failure then is a take's.
        if event == SEND_FAILED_EVENT and row.secureConfirm then return false end
        row.observed = event == SEND_FAILED_EVENT and "failed" or "cancelled"
        row.observedBy = event
        return true
    end
    local verdict = guidedSendEvidence(row)
    if verdict == nil then return false end
    row.observed = verdict == "confirmed" and "confirmed" or nil
    row.observedBy = event
    return true
end

-- ARMED ONLY WHILE AN ATTEMPT IS OUTSTANDING, on a PRIVATE UNNAMED frame, with ONE
-- pcall PER registration: `RegisterEvent` raises on an event the client does not
-- publish, and a single protected block around the three would lose the rest of the
-- set the moment the first name was unknown — which is exactly the client this
-- lane's two-name rule exists for.
local function armObserver(self)
    if observeArmed then return end
    if not observeFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        -- `at`: the frame a deferred failure was heard in, replayed one frame later.
        local heard
        heard = function(event, at)
            local row = liveRow()
            if not row then return end
            -- MAIL_SUCCESS and MAIL_FAILED are generic mail-command results; with
            -- this file's own collection take with the server they are that take's.
            -- MAIL_SEND_SUCCESS is the send's own and never ambiguous.
            if (event == SEND_FAILED_EVENT or event == "MAIL_SUCCESS")
                and collectClaimsResult ~= nil and collectClaimsResult(event) then
                return
            end
            -- A failure or cancel in the frame that half's take settled on one:
            -- the same answer, its listener having heard it first (which listener
            -- runs first is the client's registration order, never a fact about the
            -- mail), or the other half of a decline reported as both.
            if (event == SEND_FAILED_EVENT or event == SECURE_CANCEL_EVENT)
                and collectClaimedFailure ~= nil and collectClaimedFailure(at) then
                return
            end
            -- Every secure-transfer dialog closes on the one cancel event: while the
            -- take-money dialog holds that half's take, it is the take's answer.
            if event == SECURE_CANCEL_EVENT and collectTakeHeld ~= nil
                and collectTakeHeld() then
                return
            end
            -- A failure while that dialog holds the take is this send's, unless it
            -- is the decline's own report beside a cancel in this same frame: read
            -- one frame later, after that half has heard the frame out.
            if event == SEND_FAILED_EVENT and at == nil and collectTakeHeld ~= nil
                and collectTakeHeld() then
                local timer = _G.C_Timer
                local now = frameClock ~= nil and frameClock() or nil
                if now ~= nil and type(timer) == "table" and callable(timer.After)
                    and pcall(timer.After, 0, function()
                        if liveRow() == row then pcall(heard, event, now) end
                    end) then
                    return
                end
            end
            if event == SECURE_CONFIRM_EVENT then
                -- The client is asking the player. Not an answer, so nothing
                -- settles; the deadline stands down until the dialog closes.
                row.secureConfirm = true
                return
            end
            if event == SEND_INFO_EVENT then
                -- The outgoing mail changed: a reading, never an answer.
                noteFrameChange(row)
                return
            end
            if row.watch then
                -- A guided row's watch ends with the visit, and records nothing until
                -- its own mail is seen to leave: anything else waits for the next press.
                if event == "MAIL_CLOSED" or event == "PLAYER_ENTERING_WORLD" then
                    dropWatch()
                elseif guidedAnswer(row, event) then
                    if row.observed == "confirmed" then
                        row.done = true
                    else
                        row.observed, row.observedBy = nil, nil
                        awaitPress(row)
                    end
                end
                return
            end
            if event == "MAIL_CLOSED" or event == "PLAYER_ENTERING_WORLD" then
                -- The window ended without an answer. `unknown` is what
                -- honestly happened, and settling here is what stops a guided
                -- send the player walked away from holding the lane's one
                -- in-flight slot for the rest of the session.
                row.observedBy = event
            elseif row.mode == "guided_manual" then
                if not guidedAnswer(row, event) then return end
            elseif event == SEND_FAILED_EVENT then
                -- While Blizzard's secure dialog holds our mail, nothing is in
                -- flight but the player's answer to it.
                if row.secureConfirm then return end
                row.observed = "failed"
                row.observedBy = event
            elseif event == SECURE_CANCEL_EVENT then
                row.observed = "cancelled"
                row.observedBy = event
            else
                row.observed = "confirmed"
                row.observedBy = event
            end
            settleAttempt(BBB)
        end
        frame:SetScript("OnEvent", function(_frame, event) pcall(heard, event) end)
        observeFrame = frame
    end
    if not callable(observeFrame.RegisterEvent) then return end
    listenerState = {}
    for _, event in ipairs(SEND_SUCCESS_EVENTS) do
        local ok = pcall(observeFrame.RegisterEvent, observeFrame, event)
        listenerState[event] = ok and "armed" or "unknown"
    end
    local failedOk = pcall(observeFrame.RegisterEvent, observeFrame, SEND_FAILED_EVENT)
    listenerState[SEND_FAILED_EVENT] = failedOk and "armed" or "unknown"
    for _, event in ipairs(SEND_ABORT_EVENTS) do
        local ok = pcall(observeFrame.RegisterEvent, observeFrame, event)
        listenerState[event] = ok and "armed" or "unknown"
    end
    for _, event in ipairs({ SECURE_CONFIRM_EVENT, SECURE_CANCEL_EVENT, SEND_INFO_EVENT }) do
        local ok = pcall(observeFrame.RegisterEvent, observeFrame, event)
        listenerState[event] = ok and "armed" or "unknown"
    end
    observeArmed = true
end

-- Close the outstanding send's window and record what happened. Called by the
-- window's own deadline and by the confirmation events. Idempotent. Answers the
-- outcome word it recorded, or nil where there was no outstanding send to close.
settleAttempt = function(self)
    local row = attempt
    if not row or row.done then
        return lastOutcome and lastOutcome.outcome or nil
    end
    row.done = true
    disarmObserver()
    machineState = "observed"

    local outcome = row.observed or "unknown"
    local wireReason = nil

    -- The refusal question first, and only where the client did not already answer:
    -- a client that refused OUR call did not perform it, and a refusal that is ours
    -- is a VISIBLE failure rather than the silent `unknown` invariant 9 forbids.
    if outcome == "unknown" and row.token then
        local okRefusal, refusal = guarded(self.WorkflowActionRefusal, self, row.token)
        if okRefusal and refusal ~= nil and refusal ~= "unknown" then
            outcome, wireReason = "failed", refusal
        end
    end
    if outcome == "failed" and wireReason == nil then
        wireReason = BBB.MAIL_SEND_WIRE_REASONS.send_failed
    end

    local details = {
        planSequence = row.planSequence,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        deviceRef = row.deviceRef,
    }

    if outcome == "confirmed" then
        details.payload = { result = "confirmed", progress = { qty = row.qty } }
        receipt(self, "action_result_observed", details)
        receipt(self, "task_completed", {
            planSequence = row.planSequence,
            taskUid = row.taskUid,
            taskRevision = row.taskRevision,
            deviceRef = row.deviceRef,
        })
        -- The basis is what the CLIENT told us, not what the click intended: a
        -- confirmation event is `client_event`, and a send this lane never saw
        -- confirmed never reaches this arm at all.
        row.ledgered = ledgerRow(self, {
            basis = "client_event",
            items = row.items,
            itemName = row.itemName,
        })
        -- The Mail tab's Sent list, whose own hook on the send reads the same mail.
        if callable(self.RecordMailSent) then
            pcall(self.RecordMailSent, self, { recipient = row.recipient, subject = row.subject,
                items = row.items })
        end
    elseif outcome == "cancelled" then
        -- The PLAYER declined Blizzard's secure-transfer dialog. That is an answer,
        -- not a refusal: no `task_blocked` row, the task stands, and the result row
        -- carries the result vocabulary's own word for it.
        details.payload = { result = "cancelled" }
        details.reasonCode = "player_cancelled"
        receipt(self, "action_result_observed", details)
    elseif outcome == "failed" then
        -- `client_error` is the shipped `action_result_observed` vocabulary's word
        -- for "the client refused"; the SPECIFIC fact travels on the `task_blocked`
        -- row beside it, which is the vocabulary that carries both. Neither row
        -- names a family: this is a fact about ONE attempt, not about the lane, so
        -- the family-wide dedupe must not fold it.
        details.payload = { result = "failed" }
        details.reasonCode = "client_error"
        receipt(self, "action_result_observed", details)
        receipt(self, "task_blocked", {
            planSequence = row.planSequence,
            taskUid = row.taskUid,
            taskRevision = row.taskRevision,
            deviceRef = row.deviceRef,
            reasonCode = wireReason,
        })
    else
        -- UNKNOWN IS NOT ZERO: no `progress` field at all, and the task stays where
        -- it is so the surface can say "check your mailbox".
        details.payload = { result = "unknown" }
        receipt(self, "action_result_observed", details)
    end

    lastOutcome = {
        outcome = outcome,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        mode = row.mode,
        observedBy = row.observedBy,
        reasonCode = wireReason,
        ledgered = row.ledgered and true or false,
    }
    attempt = nil
    machineState = "idle"
    return outcome
end

-- ── commit: the staging protocol and the one protected call ─────────────────
--
-- Reachable from a real OnClick only; every container call in this file lives inside this
-- function (the movement guard's rule).

-- The verdict the client gave our call is read through the pending-action token
-- (ActionKit.refusalVerdict, under ActionKit.armCall), so a bystander addon refused
-- inside our window is never read as our refusal.

local function result(prepared, refusalRecord, extra)
    local row = {
        taskUid = prepared and prepared.taskUid or nil,
        ok = refusalRecord == nil,
    }
    row.refusal = refusalRecord
    for key, value in pairs(extra or {}) do row[key] = value end
    lastRefusal = refusalRecord
    return row
end

local function commitRefusal(prepared, reason, extra)
    local _, record = refuse(reason, extra)
    return result(prepared, record)
end

local function commit(prepared)
    -- Raised around the whole staging walk and lowered on every exit: an inbox or
    -- bag capture that ran between two attachments would publish a location block
    -- describing a mail half-loaded, and the seam re-runs the capture once at the
    -- end instead.
    local batchRaised = false
    local function endBatch()
        if not batchRaised then return end
        batchRaised = false
        if callable(BBB.SetLocationCaptureBatch) then
            pcall(BBB.SetLocationCaptureBatch, BBB, false)
        end
    end
    local function done(row)
        endBatch()
        return row
    end

    if type(prepared) ~= "table" then
        return done(commitRefusal(nil, "validation_failed"))
    end
    if latched then return done(commitRefusal(prepared, "adapter_unsupported")) end

    -- ONE MAIL IN FLIGHT AT A TIME. `SendMail` serializes on the client and a
    -- second call is dropped there, silently; refusing it here is what makes the
    -- second click a sentence the player reads rather than a mail that vanished.
    if attempt ~= nil and not attempt.done then
        return done(commitRefusal(prepared, "send_in_flight"))
    end

    -- The arm made before the player read the row still has to describe this
    -- client.
    if callable(BBB.WorkflowActionArmHolds) and prepared.armToken then
        local ok, holds = pcall(BBB.WorkflowActionArmHolds, BBB, prepared.armToken)
        if ok and holds ~= true then
            return done(commitRefusal(prepared, "revalidation_diff", { field = "generation" }))
        end
    end
    if inCombat("closed") then return done(commitRefusal(prepared, "in_combat")) end
    if not mailFrameOpen() then return done(commitRefusal(prepared, "mailbox_closed")) end

    -- THE CAPABILITY FLOOR, ahead of every other question: staging that cannot be
    -- VERIFIED — no readable slot, or no slot link to say which version it holds —
    -- is the one state in which this adapter cannot say what the player is about to
    -- send, so the family switches itself off for the session here rather than
    -- after a plan read that would have refused for a vaguer reason.
    if not callable(_G.GetSendMailItem) or not callable(_G.GetSendMailItemLink) then
        latched = true
        return done(commitRefusal(prepared, "adapter_unsupported"))
    end

    machineState = "staging"

    -- Gate 7, first half: the block is re-read from the resident plan and the three facts
    -- the confirmation showed verbatim are compared against it; anything that moved stops
    -- here. Unconditional: `freshAction` answers `adapter_unsupported` on a shell without
    -- the plan choke.
    local action, reason = freshAction(BBB, prepared.taskUid)
    if not action then
        return done(commitRefusal(prepared, reason or "adapter_unsupported"))
    end
    local items, itemReason = readItems(action)
    if not items then
        return done(commitRefusal(prepared, itemReason or "validation_failed"))
    end
    -- The skip list again, inside the click and before the money fields or any
    -- attachment move: a skip the player recorded while the confirmation stood is a
    -- skip, and nothing of this mail is staged for it.
    local skipped = ignoredItem(BBB, items)
    if skipped then
        return done(commitRefusal(prepared, "item_ignored", { itemKey = skipped }))
    end
    local confirm, confirmReason = confirmFacts(action, items)
    if not confirm then
        return done(commitRefusal(prepared, confirmReason or "validation_failed"))
    end
    local moved = confirmDiff(prepared.confirm, confirm)
    if moved then
        return done(commitRefusal(prepared, "revalidation_diff", { field = moved }))
    end
    local fresh = confirm

    -- The recipient verdict is re-derived, not carried: the player can revoke a name or
    -- switch the allowlist's market while the confirmation stands, and `confirmDiff`
    -- compares only the string.
    local recipientVerdict, verdictDetail = BBB:MailRecipientVerdict(action)
    if recipientVerdict == "incompatible" then
        return done(commitRefusal(prepared, "recipient_incompatible",
            { recipient = verdictDetail }))
    end
    if recipientVerdict ~= "own_character" and recipientVerdict ~= "allowlisted" then
        return done(commitRefusal(prepared, "recipient_unverified",
            { recipient = verdictDetail }))
    end

    -- Item 4: the frame's money state is ESTABLISHED before anything is attached.
    -- Either call being absent or refusing refuses the send, because this adapter
    -- never sends into a frame whose COD it could not clear.
    if not callable(_G.SetSendMailCOD) or not callable(_G.SetSendMailMoney) then
        return done(commitRefusal(prepared, "cod_not_clearable"))
    end
    if not guarded(_G.SetSendMailCOD, 0) or not guarded(_G.SetSendMailMoney, 0) then
        return done(commitRefusal(prepared, "cod_not_clearable"))
    end

    local cap = prepared.attachmentCap or attachmentCap()

    local held = stagedSlots(cap)
    if held == nil then
        -- Staging cannot be VERIFIED here, which is the one state in which this
        -- adapter cannot say what the player is about to send. The family switches
        -- itself off for the session and says so.
        latched = true
        return done(commitRefusal(prepared, "adapter_unsupported"))
    end

    -- Held slots whose own links all name the task's variant are already staged: the
    -- player dragged the items in themselves, or a refused send left them there — the
    -- one check no pickup of ours made on this path. Re-staging would put their stacks
    -- back on the cursor for no reason.
    local heldVerdict = #held > 0 and stagedVerdict(held, prepared.items) or nil
    if heldVerdict ~= nil then
        -- Somebody else's item is in the frame — or the task's, in a version the
        -- slot's link does not name or that the client will not say. Ours never goes
        -- in on top of it, nothing is sent on a guess, and nothing is unstaged on the
        -- player's behalf.
        return done(commitRefusal(prepared, heldVerdict,
            { staged = #held, want = prepared.confirm.itemCount }))
    elseif #held == 0 then
        if callable(BBB.SetLocationCaptureBatch) then
            batchRaised = pcall(BBB.SetLocationCaptureBatch, BBB, true) and true or false
        end

        for _, picks in ipairs(prepared.staging) do
            for _, pick in ipairs(picks) do
                -- A non-empty cursor is dropped rather than attached: whatever the
                -- player was carrying goes back where it came from and the click is
                -- refused, because attaching an item this lane never chose is the
                -- one mistake a mail cannot be taken back from.
                local cursorOk, kind = guarded(_G.GetCursorInfo)
                if cursorOk and kind ~= nil then
                    guarded(_G.ClearCursor)
                    return done(commitRefusal(prepared, "cursor_stuck"))
                end

                -- Re-read the slot: between prepare and confirm a bag can be
                -- reshuffled, and attaching by remembered coordinates alone is how
                -- the wrong stack reaches a stranger's mailbox.
                local api = BBB.Containers.readApi()
                if not api then
                    return done(commitRefusal(prepared, "item_absent"))
                end
                local live = BBB.Containers.readSlot(api, pick.bag, pick.slot)
                local slotItem = live and live.itemId
                local slotCount, slotLink = live and live.count, live and live.link
                local slotVariant, representable, linked = variantOf(slotLink)
                if slotItem ~= pick.itemId then
                    return done(commitRefusal(prepared, "item_absent"))
                end
                if not representable then
                    return done(commitRefusal(prepared, "variant_unresolved",
                        { sentence = linked and unnamedVersionText() or nil }))
                end
                if slotVariant ~= pick.variant then
                    return done(commitRefusal(prepared, "variant_mismatch"))
                end
                if slotCount ~= pick.count then
                    return done(commitRefusal(prepared, "stack_unsplit",
                        { have = slotCount, want = pick.count }))
                end

                local pickupCall
                local ns = _G.C_Container
                if type(ns) == "table" and callable(ns.PickupContainerItem) then
                    pickupCall = ns.PickupContainerItem
                else
                    pickupCall = _G.PickupContainerItem
                end
                if not callable(pickupCall) then
                    return done(commitRefusal(prepared, "staging_refused"))
                end

                local token = ActionKit.armCall(BBB, prepared.taskUid, PICKUP_CALL)
                guarded(pickupCall, pick.bag, pick.slot)
                local verdict = ActionKit.refusalVerdict(BBB, token)
                local carried = select(2, guarded(_G.GetCursorInfo))
                if carried == nil then
                    -- The pickup did nothing. An attributed refusal drops this lane into
                    -- guided-manual staging (the player drags the slot in and the same
                    -- whole-set check gates the next click); it is not a latch, since
                    -- staging by hand is still verifiable.
                    return done(commitRefusal(prepared,
                        verdict and "staging_refused" or "client_refused",
                        { call = PICKUP_CALL, bag = pick.bag, slot = pick.slot,
                          guidedManual = verdict ~= nil }))
                end

                guarded(_G.ClickSendMailItemButton)
                -- Whatever the attach did not take goes back to the bag it came
                -- from: one best-effort drop, reported by the whole-set read below
                -- rather than retried.
                local stillHeld = select(2, guarded(_G.GetCursorInfo))
                if stillHeld ~= nil then guarded(_G.ClearCursor) end
            end
        end
        endBatch()
    end

    -- The whole staged set, re-read and compared as a set (by item, variant and count): a
    -- per-slot check can silently unstage one attachment while verifying the next.
    local verify = stagedSlots(cap)
    if verify == nil then
        latched = true
        return done(commitRefusal(prepared, "adapter_unsupported"))
    end
    local setVerdict = stagedVerdict(verify, prepared.items)
    if setVerdict ~= nil then
        return done(commitRefusal(prepared, setVerdict,
            { staged = #verify, want = prepared.confirm.itemCount }))
    end
    machineState = "staged_verified"

    -- Gate 7, second half: the money fields are re-asserted immediately before the
    -- call, so the frame this mail leaves in is the frame the confirmation named.
    if not guarded(_G.SetSendMailCOD, 0) or not guarded(_G.SetSendMailMoney, 0) then
        return done(commitRefusal(prepared, "cod_not_clearable"))
    end

    local qty = 0
    local itemIds = {}
    for _, item in ipairs(prepared.items) do
        qty = qty + item.qty
        itemIds[item.itemId] = true
    end
    local itemName = (#verify == 1) and verify[1].name or nil

    local row = {
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        items = prepared.items,
        itemName = itemName,
        qty = qty,
        -- What a guided hand-off holds the player's press and the frame to.
        recipient = fresh.recipient,
        subject = fresh.subject,
        itemIds = itemIds,
        attachmentCap = cap,
        mode = "adapter",
        done = false,
    }

    -- THE ATTEMPT RECEIPT GOES OUT BEFORE THE CALL, because after it the only
    -- honest thing to say is "we do not know": it is the record that a mail MAY
    -- have left. The guided-manual arm emits exactly the same row, which is what
    -- "observation and receipts unchanged" means.
    local send = _G.SendMail
    local guidedOnly = (BBB:MailSendMode() == "guided_manual") or not callable(send)
    if guidedOnly then row.mode = "guided_manual" end

    receipt(BBB, "action_attempted", {
        planSequence = prepared.planSequence,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        deviceRef = prepared.deviceRef,
    })

    -- This file's own send is what the mail events are about from here: a guided row's
    -- watch stands down, and the row's next paint arms a fresh one if it is still guided.
    watch = nil
    attempt = row
    armObserver(BBB)
    machineState = "in_flight"

    if guidedOnly then
        -- The symmetric arm: the attachments are staged and verified, the player
        -- clicks Blizzard's own Send, and the receipts run exactly as they do for
        -- an adapter-driven send — on the evidence a hand-off needs (`guidedAnswer`)
        -- and inside the hand-off's own deadline.
        installPressHook()
        armDeadline(row, guidedSeconds())
        return done(result(prepared, nil, {
            call = nil,
            mode = "guided_manual",
            sentence = BBB:MailSendGuidedText(),
            outcome = "unknown",
        }))
    end

    row.token = ActionKit.armCall(BBB, prepared.taskUid, SEND_CALL)
    sendCalls = sendCalls + 1
    -- ONE CALL. Not a loop, not a retry, not a queue drain: whatever the client
    -- answers, this click is spent.
    local called, answered = pcall(send, fresh.recipient, fresh.subject, fresh.bodyText)

    local verdict = ActionKit.refusalVerdict(BBB, row.token)
    if verdict then
        -- The client refused our call: the mail stays staged and verified, the lane
        -- degrades to guided manual (persisted, with a try-again press), and the window
        -- stays open as a hand-off. The family is not marked unsupported.
        rememberGuided(BBB)
        row.mode = "guided_manual"
        row.token = nil
        installPressHook()
        armDeadline(row, guidedSeconds())
        return done(result(prepared, nil, {
            call = SEND_CALL,
            mode = "guided_manual",
            refusedAs = verdict,
            sentence = BBB:MailSendGuidedText(),
            outcome = "unknown",
        }))
    end
    if not called or answered == false then
        -- The client answered at the call site. That is not a protection refusal
        -- and does not degrade anything; the window is closed now rather than left
        -- open on a call that plainly did not run.
        attempt.observed = "failed"
        settleAttempt(BBB)
        return done(commitRefusal(prepared, "send_failed", { call = SEND_CALL }))
    end

    armDeadline(row, observeSeconds())

    return done(result(prepared, nil, {
        call = SEND_CALL,
        mode = "adapter",
        outcome = "unknown",
    }))
end

-- ── The click that reaches it ───────────────────────────────────────────────

--- Bind a confirm control to this family's commit: the surface owns the button's look and
--- arming, this file what its click does. `context.token` is the registry's arm, consumed
--- by the commit, so one confirmation performs one send. `context.onResult`, when
--- present, is handed the send lane's result, or nil and the registry's arm-refusal word
--- (`BBB:ActionArmRefusalText`).
function BBB:MailSendBindCommit(button, context)
    ensureRegistered(self)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local ran, answer = BBB:CommitAction("mail", context.token)
        if callable(context.onResult) then
            if ran then
                pcall(context.onResult, answer, nil)
            else
                pcall(context.onResult, nil, answer)
            end
        end
        return ran, answer
    end)
    return true
end

-- ── The read-only view ──────────────────────────────────────────────────────

--- A read-only view of the send lane, for the surface and the harness. Fresh tables
--- only: a caller holds a snapshot, never the lane.
function BBB:MailSendState()
    ensureRegistered(self)
    local live = liveRow()
    local outstanding = nil
    if attempt and not attempt.done then
        outstanding = {
            taskUid = attempt.taskUid,
            mode = attempt.mode,
            qty = attempt.qty,
        }
    end
    local listeners = {}
    if type(listenerState) == "table" then
        for event, value in pairs(listenerState) do listeners[event] = value end
    end
    return {
        registered = callable(self.ActionAdapter)
            and self:ActionAdapter("mail") ~= nil or false,
        state = machineState,
        latched = latched,
        mode = self:MailSendMode(),
        sendCalls = sendCalls,
        inFlight = attempt ~= nil and not attempt.done,
        -- True while the client holds this send, or the player's own from a guided
        -- row, behind its secure-transfer dialog, which the surface sends the player to
        -- answer.
        secureConfirm = live ~= nil and live.secureConfirm == true or false,
        attempt = outstanding,
        listeners = listeners,
        outcome = lastOutcome and lastOutcome.outcome or nil,
        observedBy = lastOutcome and lastOutcome.observedBy or nil,
        ledgered = lastOutcome and lastOutcome.ledgered or false,
        lastRefusal = lastRefusal and lastRefusal.reason or nil,
        attachmentCap = attachmentCap(),
        observeSeconds = math.max(0, tonumber(BBB.MAIL_SEND_OBSERVE_SECONDS) or 10),
    }
end

-- ── The guided row: a task-list mail the player sends by hand ───────────────
--
-- The shipped default hands the send to the player ("attach this stack and send it
-- yourself"). The watch reads that send by the hand-off's own evidence: the press on
-- Blizzard's Send naming the task's recipient with no charge or gold on the mail, the
-- frame holding exactly the task's set before it, and that set leaving the frame on
-- MAIL_SEND_SUCCESS. Nothing is staged, cleared or called; a send that is not the task's
-- mail leaves the watch waiting.

--- Arm the guided watch on `prepared` (a `MailSendPrepare` record), renewed on every
--- paint with the standing record as `standing`. None stands while this file's own send
--- is outstanding or away from a mailbox, and no other replaces a watch whose send the
--- player pressed until the mailbox answers it. Answers whether one stands.
function BBB:MailSendGuidedArm(prepared, standing)
    if type(prepared) ~= "table" or type(prepared.items) ~= "table" then return false end
    if attempt ~= nil and not attempt.done then return false end
    if not mailFrameOpen() then
        if watch ~= nil then dropWatch() end
        prepared.handoff = nil
        return false
    end
    local held = type(standing) == "table" and standing.handoff or nil
    if type(held) == "table" and held.taskUid == prepared.taskUid
        and held.recipient == prepared.recipient and not held.settled then
        prepared.handoff = held
    end
    local row = prepared.handoff
    if watch ~= nil and watch ~= row and watch.sendSeen and not watch.done then return false end
    if type(row) ~= "table" or row.settled then
        local qty, itemIds = 0, {}
        for _, item in ipairs(prepared.items) do
            qty = qty + (tonumber(item.qty) or 0)
            itemIds[item.itemId] = true
        end
        row = {
            watch = true,
            mode = "guided_manual",
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
            planSequence = prepared.planSequence,
            deviceRef = prepared.deviceRef,
            items = prepared.items,
            itemIds = itemIds,
            qty = qty,
            recipient = prepared.recipient,
            attachmentCap = prepared.attachmentCap,
            sendSeen = false,
            done = false,
        }
        -- The frame as it reads now is the first reading: the set staged already, or
        -- not yet.
        row.frameChanged = frameVerdict(row) ~= nil
        row.frameChangedBefore = row.frameChanged
        prepared.handoff = row
    end
    watch = row
    installPressHook()
    armObserver(self)
    return true
end

--- What the player's own send did for the guided record `prepared`: `confirmed` once its
--- mail was seen to leave, else `unknown` with `{ pending = true }` while the player's
--- press is with the mailbox, `{ discard = true }` once the watch ended unconfirmed (the
--- visit closed, or another watch or this file's own send took its place), else `{}`.
function BBB:MailSendGuidedObserve(prepared)
    local row = type(prepared) == "table" and prepared.handoff or nil
    if type(row) ~= "table" then return "unknown", {} end
    if row.observed == "confirmed" then return "confirmed", {} end
    if watch ~= row then return "unknown", { discard = true } end
    if row.sendSeen then return "unknown", { pending = true } end
    return "unknown", {}
end

--- Record the guided send `prepared` observed: the result, the task's completion and
--- the ledger row, once, and never `action_attempted` (no call of ours was made).
--- Answers the outcome word.
function BBB:MailSendGuidedSettle(prepared)
    local row = type(prepared) == "table" and prepared.handoff or nil
    if type(row) ~= "table" then return "unknown" end
    if row.settled then return row.settled end
    if row.observed ~= "confirmed" then return "unknown" end
    row.settled = "confirmed"
    receipt(self, "action_result_observed", {
        planSequence = row.planSequence,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        deviceRef = row.deviceRef,
        payload = { result = "confirmed", progress = { qty = row.qty } },
    })
    receipt(self, "task_completed", {
        planSequence = row.planSequence,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        deviceRef = row.deviceRef,
    })
    row.ledgered = ledgerRow(self, { basis = "client_event", items = row.items })
    if callable(self.RecordMailSent) then
        pcall(self.RecordMailSent, self, { recipient = row.recipient, subject = prepared.subject,
            items = row.items })
    end
    if watch == row then dropWatch() end
    return "confirmed"
end

-- ── The adapter ─────────────────────────────────────────────────────────────
--
-- Registered lazily, at first use: the capability answer depends on whether a mailbox is
-- open, which is not a fact at load.

local registered = false

ensureRegistered = function(self)
    if registered then return end
    registered = true
    if not callable(self.RegisterActionAdapter) then return end
    if callable(self.ActionAdapter) then
        local ok, held = guarded(self.ActionAdapter, self, "mail")
        if ok and held ~= nil then return end
    end
    pcall(self.RegisterActionAdapter, self, {
        family = "mail",
        -- The family's own vote: a client whose attachment slots cannot be read stays
        -- off until the player asks again, and the logistics master switch takes it
        -- down too (`~= false`, the rule all four families read it with).
        enabled = function() return not latched and BBB.LOGISTICS_ENABLED ~= false end,
        describe = function()
            local capability = BBB:MailSendCapability()
            return {
                available = capability.available,
                reason = capability.reason,
                generation = capability.generation,
            }
        end,
        -- The idle verdict, and it carries no number by construction: a verdict
        -- with a figure in it would make an idle panel a money surface. No client
        -- write and no server request of any kind happens here.
        dryRun = function(task)
            if type(task) ~= "table" then return "no_task" end
            if not mailFrameOpen() then return "panel_not_opened" end
            local capability = BBB:MailSendCapability()
            if not capability.available then return "blocked_protection" end
            if inCombat("closed") then return "blocked_protection" end
            return "ready"
        end,
        prepare = function(request) return BBB:MailSendPrepare(request) end,
        -- Nothing is configured on a secure frame for this family: the send is an
        -- ordinary call from our own OnClick, so the arm is the generation stamp
        -- the commit re-checks and nothing more.
        arm = function(prepared)
            if type(prepared) ~= "table" then return false end
            prepared.armToken = ActionKit.armCall(BBB, prepared.taskUid, nil)
            return true
        end,
        commit = function(prepared) return commit(prepared) end,
        observe = function()
            return lastOutcome and lastOutcome.outcome or nil
        end,
    })
end

-- Register the mail family with `Actions.lua` if it is not already there. Idempotent and
-- never raises. The door a describing readout needs: Actions.lua reads "this family's
-- file is in the build" from the published `*EnsureAdapter` alone, and every other entry
-- point here performs something.
function BBB:MailEnsureAdapter()
    ensureRegistered(self)
    if not callable(self.ActionAdapter) then return false end
    local ok, entry = guarded(self.ActionAdapter, self, "mail")
    return ok and entry ~= nil
end

-- ════ THE INBOX COLLECTION LANE ════════════════════════════════════════════
--
-- Everything between "the player named a mail" and the protected call that empties it.
-- A mail joins the walk by an arm or by the press that takes it (`armsOnPress`).
-- Every press is a RUN (its own section, below): the take calls Blizzard's own Open All
-- makes, one command each (`TakeInboxMoney`, else `TakeInboxItem` on one slot),
-- fire-and-observe: the press answers `requested`, the list the client next publishes
-- settles the take where it shows the mail gone or lighter, and the next part of the
-- mail, or the next mail, is taken on that settle. A list that shows no change settles
-- nothing; a take the client never answers about closes at `unknown` at its deadline.
-- The target is re-derived by identity on every read, never carried as an index.
-- Mail.lua's `BBB:CaptureMailGold` runs over the armed row just before the take, because
-- the invoice reader answers only for an unread mail. A COD is a purchase: never swept
-- up by "collect all", armed only by name, gated on the receipt queue. Location capture
-- is suppressed once for a queued walk, and once for the visit when the walks are single
-- press-armed mails (`SetLocationCaptureBatch`, lowered at MAIL_CLOSED). Its listeners
-- live on a second private frame (the send half's unregisters when its window closes).

-- ── Tunables ────────────────────────────────────────────────────────────────

-- How many mails the walk will enumerate: the most a client holds (Blizzard's
-- `MAX_INBOX_SIZE`: fifty on the legacy frame, a hundred on the modern engine), the same
-- number as Mail.lua's `MAIL_MAX_MAILS`.
BBB.MAIL_COLLECT_MAX_ROWS = BBB.MAIL_COLLECT_MAX_ROWS or 100

-- The attachment index range the per-attachment call accepts, and therefore the
-- bound on the slot probe. Sixteen is the documented receive limit; it is a LOOP
-- BOUND here rather than a claim about any client's mail.
BBB.MAIL_COLLECT_MAX_ATTACHMENTS = BBB.MAIL_COLLECT_MAX_ATTACHMENTS or 16

-- How long a take the game's take-money dialog holds waits on the player's answer. The
-- dialog can close without a word (its OnHide calls no Cancel), and a hold with no end
-- would refuse every later press; past it the take settles as any other does.
BBB.MAIL_COLLECT_CONFIRM_SECONDS = BBB.MAIL_COLLECT_CONFIRM_SECONDS or 60

-- How long a take has to show in the list the client publishes before the lane closes it
-- at `unknown` and a run stops to be pressed again: the send half's window. The list is
-- what settles a take; this only bounds the wait for it.
BBB.MAIL_COLLECT_OBSERVE_SECONDS = BBB.MAIL_COLLECT_OBSERVE_SECONDS or 10

-- The pace at which a run re-reads the client's own "a mail command is with the server"
-- flag once the mailbox has reported the last take settled but the flag still reads
-- true: Blizzard's own Open All's OPEN_ALL_MAIL_MIN_DELAY. It decides nothing; the
-- report did.
BBB.MAIL_COLLECT_FLAG_WAIT_SECONDS = BBB.MAIL_COLLECT_FLAG_WAIT_SECONDS or 0.15

-- How many rows of the lane's own trace are kept (`BBB:MailCollectTrace`).
BBB.MAIL_TRACE_ROWS = BBB.MAIL_TRACE_ROWS or 60

local TAKE_ITEM_CALL = "TakeInboxItem"
local TAKE_MONEY_CALL = "TakeInboxMoney"

-- This half's later names live here: the chunk is near Lua's local ceiling.
local Lane = {}

-- The events the walk listens for. `MAIL_INBOX_UPDATE` is the client's own "look at the
-- list again": a list that shows the mail gone or lighter SETTLES the take and
-- re-derives the armed rows, one that shows no change settles nothing (Blizzard's own
-- Open All reads it the same way); `MAIL_FAILED` is the client saying the command in
-- flight did not happen. The other two end the visit and drop every arm, because an
-- armed row is a claim about a list the client has stopped answering for.
local COLLECT_STEP_EVENT = "MAIL_INBOX_UPDATE"
local COLLECT_FAILED_EVENT = "MAIL_FAILED"
local COLLECT_END_EVENTS = { "MAIL_CLOSED", "PLAYER_ENTERING_WORLD" }

-- WoW Forever's take-money dialog (Blizzard_SecureTransferUI's TAKE_MONEY_FROM_STRANGER),
-- raised inside a take of a stranger's gold: it holds the take until the player answers.
-- Its Accept calls `C_SecureTransfer.TakeMailMoney()` and its Cancel
-- `C_SecureTransfer.Cancel()`, the one secure-transfer Cancel that calls anything (a send
-- dialog's only hides it). Whether `Cancel()` answers with SECURE_TRANSFER_CANCEL, the
-- event every secure-transfer dialog closes on, the source does not show; where it does
-- not, the hold ends at its deadline. Only Forever publishes the ask; where it does not
-- register, neither does the cancel here.
local COLLECT_ASK_EVENT = "SECURE_TRANSFER_CONFIRM_TAKE_MAIL_MONEY"

-- A take's own consequences: the command's success, its gold or items landing, and the
-- client closing the mail (`CLOSE_INBOX_ITEM`, the one report that names a mail leaving).
-- Each is a reason to read the list again; the list is what settles.
local COLLECT_SIGN_EVENTS = {
    MAIL_SUCCESS = true, PLAYER_MONEY = true, BAG_UPDATE_DELAYED = true,
    CLOSE_INBOX_ITEM = true,
}

-- The client's own error line (a full bag, an item it will not let the player hold
-- another of), the one place some refusals are said. Heard only while a take is in
-- flight, and read only at that take's window: the event is global.
local COLLECT_ERROR_EVENT = "UI_ERROR_MESSAGE"

-- The separator the row identity joins on. A control byte, so a sender or subject
-- carrying the separator cannot forge another mail's identity.
local ID_SEPARATOR = "\30"

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- No wire map beside this one: a collection is not a plan task, so these words travel on
-- no receipt; they are rendered, and read by the harness.
BBB.MAIL_COLLECT_REFUSALS = {
    -- The switches and the client's own shape.
    "adapter_disabled", "adapter_unsupported", "mailbox_closed", "in_combat",
    -- The row, as this build resolves it.
    "validation_failed", "no_such_mail", "not_armed", "revalidation_diff",
    -- The one money row, and a charge the player's gold does not cover.
    "evidence_full", "cod_unaffordable",
    -- The take itself, and the player's No to the game's take-money dialog.
    "take_in_flight", "inventory_full", "client_refused", "action_blocked",
    "action_forbidden", "declined",
}

local COLLECT_REFUSAL_SET = {}
for _, reason in ipairs(BBB.MAIL_COLLECT_REFUSALS) do COLLECT_REFUSAL_SET[reason] = true end

-- The lane's own five words. `idle` is where a finished walk returns to, which is
-- what makes "the walk ended" a readable fact rather than an inference; `taking` is
-- a take the server has not answered yet.
BBB.MAIL_COLLECT_STATES = { "idle", "listed", "armed", "taking", "observed" }

-- What a press can answer and what the client's answer to it settles as. `requested`
-- is the PRESS's own word: the call is with the server and nothing is known yet.
-- The other four are the settle's. `unknown` is FIRST-CLASS: an inbox update that
-- showed no change to the mail is what honestly happened, and calling it either a
-- take or a failure would mint a fact nobody observed.
BBB.MAIL_COLLECT_OUTCOMES = { "requested", "taken", "partial", "failed", "unknown" }

-- The sentences, one per refusal, each a one-line FUNCTION because
-- `Locales\enUS.lua` loads after this file.
local COLLECT_TEXT = {
    adapter_disabled = function()
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("mail"))
            or label("MAIL_COLLECT_BLOCK_ADAPTER_DISABLED", "collecting mail is switched off.")
    end,
    adapter_unsupported = function()
        return label("MAIL_COLLECT_BLOCK_ADAPTER_UNSUPPORTED",
            "the game cannot empty a mailbox through the addon.")
    end,
    mailbox_closed = function()
        return label("MAIL_COLLECT_BLOCK_MAILBOX_CLOSED", "open a mailbox first.")
    end,
    in_combat = function()
        return label("MAIL_COLLECT_BLOCK_IN_COMBAT", "not while you are in combat.")
    end,
    validation_failed = function()
        return label("MAIL_COLLECT_BLOCK_VALIDATION_FAILED", "this row is not collectable.")
    end,
    no_such_mail = function()
        return label("MAIL_COLLECT_BLOCK_NO_SUCH_MAIL",
            "that mail is no longer in your inbox.")
    end,
    not_armed = function()
        return label("MAIL_COLLECT_BLOCK_NOT_ARMED", "pick that mail first.")
    end,
    revalidation_diff = function()
        return label("MAIL_COLLECT_BLOCK_REVALIDATION_DIFF",
            "this mail changed since you read it; nothing was taken.")
    end,
    evidence_full = function()
        return label("MAIL_COLLECT_BLOCK_EVIDENCE_FULL",
            "there is no room to record this; /reload or log out, then try again once the"
                .. " desktop app has synced.")
    end,
    cod_unaffordable = function()
        return label("MAIL_COLLECT_BLOCK_COD_UNAFFORDABLE",
            "you have less gold than this charge; nothing was paid.")
    end,
    take_in_flight = function()
        return label("MAIL_COLLECT_BLOCK_TAKE_IN_FLIGHT",
            "a mail is already being collected; wait for it to finish.")
    end,
    inventory_full = function()
        return label("MAIL_COLLECT_BLOCK_INVENTORY_FULL",
            "your bags are full; make room and try again.")
    end,
    client_refused = function()
        return label("MAIL_COLLECT_BLOCK_CLIENT_REFUSED", "the game refused this mail.")
    end,
    action_blocked = function()
        return label("MAIL_COLLECT_BLOCK_ACTION_BLOCKED",
            "the game blocked this action; it may not be allowed here.")
    end,
    action_forbidden = function()
        return label("MAIL_COLLECT_BLOCK_ACTION_FORBIDDEN",
            "the game refused this action for the addon.")
    end,
    declined = function()
        return label("MAIL_COLLECT_BLOCK_DECLINED",
            "you declined the game's confirmation; the gold is still in the mail.")
    end,
}

--- The player-facing sentence for a collection refusal, or nil for a token outside
--- the closed set. Nil rather than the token itself: a surface that rendered
--- `take_in_flight` is a surface nobody proof-read.
function BBB:MailCollectRefusalText(reason)
    local entry = type(reason) == "string" and COLLECT_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- The sentence for a press or a settled take, or nil outside the five outcomes.
function BBB:MailCollectOutcomeText(outcome)
    if outcome == "requested" then
        return label("MAIL_COLLECT_OUTCOME_REQUESTED",
            "collecting; the mailbox will answer in a moment")
    elseif outcome == "taken" then
        return label("MAIL_COLLECT_OUTCOME_TAKEN", "the mail was collected")
    elseif outcome == "partial" then
        return label("MAIL_COLLECT_OUTCOME_PARTIAL",
            "part of that mail is still in your inbox")
    elseif outcome == "failed" then
        return label("MAIL_COLLECT_OUTCOME_FAILED",
            "the mailbox did not hand that mail over; it is still there")
    elseif outcome == "unknown" then
        return label("MAIL_COLLECT_OUTCOME_UNKNOWN",
            "the game never said whether the mail was collected; check your mailbox")
    end
    return nil
end

--- The sentence for a take the game's take-money dialog is holding: the player answers
--- that dialog, and this lane only waits.
function BBB:MailCollectConfirmText()
    return label("MAIL_COLLECT_SECURE_CONFIRM",
        "the game is asking you to confirm taking this gold; answer its own dialog")
end

--- What the two collect presses take, stated before the first press. It names no
--- mailbox size: a full inbox is fifty mails on the legacy clients and a hundred on the
--- modern engine.
function BBB:MailCollectCostText()
    return label("MAIL_COLLECT_COST",
        "Collect all takes each mail with no charge in turn; Collect next takes one.")
end

--- The sentence a payment-on-delivery confirmation carries beside its charge. The
--- take call itself pays — the client's own COD dialog is its mail frame's UI in
--- front of that same call — so this press, not a later prompt, is the purchase.
function BBB:MailCollectPaysText()
    return label("MAIL_COLLECT_PAYS",
        "This press pays the charge on delivery. There is no second prompt.")
end

-- ── The lane's state ────────────────────────────────────────────────────────

local collectArmed = {}     -- ordered array of armed entries
local collectBatch = false  -- is the capture suppression raised
local collectHold = false   -- a press-armed take keeps it raised until the visit ends
local collectFrame = nil
local collectListening = false
local collectListeners = nil
local collectState = "idle"
local collectTakes = 0      -- whole mails this lane has seen leave the inbox
local collectCalls = 0      -- take calls it issued doing so
local collectSweeps = 0     -- invoice passes it ran ahead of a take
local collectPending = nil  -- the one take the client has not answered, or nil
local collectAsking = nil   -- that take's record while its own call is still running

collectTakeHeld = function() return collectPending ~= nil and collectPending.held == true end

-- The frame clock of the MAIL_SUCCESS a take last claimed: its listener can settle the
-- take on it before the send's listener reads the same event.
local collectSucceededAt = nil

-- A generic result is the take's while the take is with the server, and in the frame a
-- take settled in (the client reports the list and the command's success in one
-- dispatch, and the list may be heard first). One the take-money dialog holds has
-- nothing there but the player's answer to come, so a failure then is a send's whose own
-- mail is out; a success stays the take's, because read as the send's it would book a
-- mail nobody saw leave.
collectClaimsResult = function(event)
    if collectPending == nil then
        local now = frameClock()
        if now == nil then return false end
        if Lane.settledAt == now then return true end
        return event == "MAIL_SUCCESS" and collectSucceededAt == now
    end
    if event ~= COLLECT_FAILED_EVENT or not collectPending.held then return true end
    return not sendOut()
end
local collectLast = nil     -- the last settled take
local collectRefusal = nil  -- the last refusal, for the read-only view

-- The Collect all press's run (`startRun`): nil before the first, then its last state.
local collectRun = nil

local endWalk
local closeRun, advanceRun

-- A refusal in the one shape every caller of this half reads. Deliberately its own
-- helper rather than the send half's `refuse`: the two vocabularies are disjoint and
-- a word from one has no sentence in the other, so sharing the helper would render
-- a blank cell for every collection refusal.
local function collectRefuse(reason, extra)
    local record = { reason = COLLECT_REFUSAL_SET[reason] and reason or "validation_failed" }
    record.sentence = BBB:MailCollectRefusalText(record.reason)
    for key, value in pairs(extra or {}) do
        if key ~= "reason" then record[key] = value end
    end
    collectRefusal = record
    return record
end

local function collectResult(entry, record, extra)
    local row = { ok = record == nil }
    row.id = entry and entry.id or nil
    row.refusal = record
    for key, value in pairs(extra or {}) do row[key] = value end
    return row
end

-- ── Reading the inbox ───────────────────────────────────────────────────────

local function copperOf(value)
    local number = tonumber(value)
    if type(number) ~= "number" or number ~= number or number < 0 then return 0 end
    return math.floor(number)
end

-- How many mails the CLIENT holds right now, or nil where it will not say. The
-- second return (how many the character has) is deliberately not read here: a
-- truncated inbox is a fact about what is left to collect, not about what this walk
-- may address.
local function inboxHeld()
    local fn = _G.GetInboxNumItems
    if not callable(fn) then return nil end
    local ok, held = pcall(fn)
    if not ok then return nil end
    local number = tonumber(held)
    if type(number) ~= "number" or number ~= number or number < 0 then return nil end
    return math.floor(number)
end

--- How many mails the character has, the client's second answer, or nil. For what a
--- surface says, never what a walk addresses: the client holds at most its own inbox
--- size and hands the rest over as mails are taken.
function BBB:MailInboxTotal()
    local fn = _G.GetInboxNumItems
    if not callable(fn) then return nil end
    local ok, _, total = pcall(fn)
    if not ok then return nil end
    local number = tonumber(total)
    if type(number) ~= "number" or number ~= number or number < 0 then return nil end
    return math.floor(number)
end

-- ── The trace ───────────────────────────────────────────────────────────────
--
-- What this lane did and heard, the last MAIL_TRACE_ROWS of it, so a report of a press
-- that went wrong arrives with the client's own words rather than a sentence: each take
-- call made, each event heard with the client's command flag and the list's size at that
-- moment, each settle's word and each stop's. Diffable tokens only: no sender, subject,
-- gold or item ever enters a row. Session-scoped, with the same rows in the account file
-- (`GlobalTable("mailtrace")`, a ring the budget may drop) so a /reload keeps the last
-- visit's. Read by `BBB:MailCollectTrace()` and `/bbb mailtrace`.
Lane.trace = { rows = {}, dropped = 0, stored = nil }

Lane.persistTrace = function()
    local trace = Lane.trace
    if trace.stored ~= nil then return end
    if not callable(BBB.GlobalTable) then return end
    local ok, section = pcall(BBB.GlobalTable, BBB, "mailtrace")
    if not ok or type(section) ~= "table" then return end
    -- The rows the last session left: kept ahead of this session's, within the ring, so
    -- a /reload between a press and its report loses nothing.
    local cap = math.max(1, math.floor(tonumber(BBB.MAIL_TRACE_ROWS) or 60))
    local merged = {}
    if type(section.rows) == "table" then
        local room = cap - #trace.rows
        local old = section.rows
        for i = math.max(1, #old - room + 1), #old do
            local row = old[i]
            if type(row) == "table" then merged[#merged + 1] = row end
        end
    end
    for _, row in ipairs(trace.rows) do merged[#merged + 1] = row end
    trace.rows = merged
    for key in pairs(section) do section[key] = nil end
    section.rows = trace.rows
    section.dropped = trace.dropped
    trace.stored = section
end

Lane.note = function(kind, a, b)
    local trace = Lane.trace
    local rows = trace.rows
    local cap = math.max(1, math.floor(tonumber(BBB.MAIL_TRACE_ROWS) or 60))
    if #rows >= cap then
        table.remove(rows, 1)
        trace.dropped = trace.dropped + 1
        if trace.stored then trace.stored.dropped = trace.dropped end
    end
    local pending = commandPending()
    rows[#rows + 1] = {
        t = frameClock(),
        k = kind,
        a = type(a) == "string" and a or tonumber(a),
        b = type(b) == "string" and b or tonumber(b),
        p = pending == nil and "nil" or tostring(pending),
        n = inboxHeld(),
    }
    Lane.persistTrace()
end

--- The lane's trace as fresh rows, oldest first: `{ t, k, a, b, p, n }` (frame clock,
--- kind, two tokens, the command flag, the mails held), and how many rows the ring
--- dropped.
function BBB:MailCollectTrace()
    local out, trace = {}, Lane.trace
    for i, row in ipairs(trace.rows) do
        out[i] = { t = row.t, k = row.k, a = row.a, b = row.b, p = row.p, n = row.n }
    end
    return out, trace.dropped
end

-- One mail's header, in named fields. Positions from the client's own tuple:
-- 3 sender, 4 subject, 5 money, 6 payment on delivery, 7 days left, 8 attachment
-- count — each offset by one here because `pcall` puts its own boolean first.
local function headerAt(index)
    local fn = _G.GetInboxHeaderInfo
    if not callable(fn) then return nil end
    local ok, _, _, sender, subject, money, cod, days, items, _, _, _, _, gm = pcall(fn, index)
    if ok ~= true then return nil end
    if type(sender) ~= "string" and type(subject) ~= "string" then return nil end
    days = tonumber(days)
    if days ~= nil and (days ~= days or days < 0 or days > 1e6) then days = nil end
    return {
        index = index,
        sender = type(sender) == "string" and sender or "",
        subject = type(subject) == "string" and subject or "",
        moneyCopper = copperOf(money),
        codCopper = copperOf(cod),
        attachments = copperOf(items),
        -- For what a surface shows, never for telling mails apart (`identityOf`).
        daysLeft = days,
        -- A Game Master's mail is the player's to open by hand (Blizzard's own Open All
        -- skips it, so restored items are never missed): never in a Collect all plan.
        isGM = gm == true,
    }
end

-- The observable tuple two mails are told apart by. The client publishes no mail id,
-- so this is every stable cell it does publish; `daysLeft` is deliberately absent
-- because it drifts continuously and an identity that drifts is not one.
local function identityOf(header)
    -- One concatenation, no list to join: this runs per mail on every inbox update of a
    -- walk.
    return header.sender .. ID_SEPARATOR .. header.subject .. ID_SEPARATOR
        .. header.moneyCopper .. ID_SEPARATOR .. header.codCopper .. ID_SEPARATOR
        .. header.attachments
end

-- The pair a mail keeps across every change its own cells can undergo. Money, COD
-- and the attachment count all move while a mail sits in the inbox — a stack comes
-- off it, a COD is paid — and sender plus subject are what survive that.
local function familyOf(header)
    return header.sender .. ID_SEPARATOR .. header.subject
end

-- The whole readable inbox, bounded, each row carrying its identity and TWO
-- ordinals plus the size of its family.
--
--   * `occurrence` — which of the mails sharing its exact tuple it is. Two
--     identical mails are indistinguishable to every client call there is, so this
--     is the only thing that keeps them two rows rather than one.
--   * `familyOccurrence` / `familySize` — its position among, and the number of,
--     the mails sharing its SENDER AND SUBJECT, the pair a change cannot move. A
--     position in that family names the same mail for as long as nothing enters or
--     leaves it, which is what the seat pass of `assign` depends on.
local function enumerate()
    local held = inboxHeld()
    if held == nil then return {} end
    local cap = math.max(0, math.min(held,
        math.floor(tonumber(BBB.MAIL_COLLECT_MAX_ROWS) or 100)))
    local rows, seen, family = {}, {}, {}
    for index = 1, cap do
        local header = headerAt(index)
        if header then
            header.identity = identityOf(header)
            seen[header.identity] = (seen[header.identity] or 0) + 1
            header.occurrence = seen[header.identity]
            header.family = familyOf(header)
            family[header.family] = (family[header.family] or 0) + 1
            header.familyOccurrence = family[header.family]
            header.id = header.identity .. ID_SEPARATOR .. tostring(header.occurrence)
            header.cod = header.codCopper > 0
            rows[#rows + 1] = header
        end
    end
    for _, row in ipairs(rows) do row.familySize = family[row.family] end
    return rows
end

-- Whether a row can still be the mail an entry was last observed as, or else the
-- first field that says it cannot, with both readings. A mail's own cells only ever
-- SHRINK while it sits in the inbox — money and attachments are taken, a charge is
-- paid off whole — so a row that GAINED money or an attachment, or that asks a
-- charge other than the entry's (any charge at all, where the entry had none), is
-- another mail. And a row that still OWES its charge has given nothing up: the take
-- that would remove an attachment pays the charge first (the client's own COD
-- dialogs sit in front of that very call), so it is the armed mail only where it
-- holds exactly what the entry last saw. The charge is read first: it is the one
-- cell a press would PAY.
local function seatDiff(entry, row)
    local was = tonumber(entry.codCopper) or 0
    if row.codCopper > 0 and row.codCopper ~= was then
        return "codCopper", was, row.codCopper
    end
    local owes = row.codCopper > 0
    was = tonumber(entry.attachments) or 0
    if row.attachments > was or (owes and row.attachments ~= was) then
        return "attachments", was, row.attachments
    end
    was = tonumber(entry.moneyCopper) or 0
    if row.moneyCopper > was or (owes and row.moneyCopper ~= was) then
        return "moneyCopper", was, row.moneyCopper
    end
    return nil
end

-- Which live row each armed entry is, one to one, in three passes:
--   1. The seat: where the entry's family (sender + subject) holds as many mails as when
--      it was last observed, the mail at its position, provided it could have become
--      that mail (`seatDiff`). This keeps a confirmation off an identical twin.
--   2. The whole tuple: unplaced entries take an unclaimed row carrying exactly their
--      tuple, in counted order, which carries a walk across a take.
--   3. The changed seat: an entry whose seat holds an unclaimed row it could not have
--      become stays on that row, marked, so the press stops with the difference named.
-- An entry no pass places is no longer in the inbox in a form this lane may act on: it is
-- dropped from the walk and listed unarmed for the player to arm again.
local function assign(entries, rows)
    local families, classes = {}, {}
    for _, row in ipairs(rows) do
        local members = families[row.family]
        if not members then members = {} families[row.family] = members end
        members[#members + 1] = row
        local class = classes[row.identity]
        if not class then class = {} classes[row.identity] = class end
        class[#class + 1] = row
    end
    local rowOf, claimed, changed = {}, {}, {}
    -- The row at an entry's seat, where the family still has the entry's shape.
    local function seatRow(entry)
        local members = families[entry.family]
        local seat = entry.familyOccurrence
        if members and #members == entry.familySize and type(seat) == "number" then
            return members[seat]
        end
        return nil
    end
    for _, entry in ipairs(entries) do
        local row = seatRow(entry)
        if row and not claimed[row] and seatDiff(entry, row) == nil then
            rowOf[entry], claimed[row] = row, true
        end
    end
    local waiting, order = {}, {}
    for _, entry in ipairs(entries) do
        if rowOf[entry] == nil then
            local list = waiting[entry.identity]
            if not list then
                list = {}
                waiting[entry.identity] = list
                order[#order + 1] = entry.identity
            end
            list[#list + 1] = entry
        end
    end
    for _, identity in ipairs(order) do
        local list = waiting[identity]
        table.sort(list, function(a, b)
            return (tonumber(a.occurrence) or 0) < (tonumber(b.occurrence) or 0)
        end)
        local free = {}
        for _, row in ipairs(classes[identity] or {}) do
            if not claimed[row] then free[#free + 1] = row end
        end
        for position, entry in ipairs(list) do
            local row = free[position]
            if row then rowOf[entry], claimed[row] = row, true end
        end
    end
    for _, entry in ipairs(entries) do
        if rowOf[entry] == nil then
            local row = seatRow(entry)
            if row and not claimed[row] then
                rowOf[entry], claimed[row], changed[entry] = row, true, true
            end
        end
    end
    return rowOf, changed
end

-- Move an entry onto the row the client now shows for it. Called at an OBSERVATION
-- (an inbox update, or a settle the next read performs), never at a press: what the
-- player confirms is the fresh confirmation `MailCollectPrepare` builds, and this is
-- only what keeps the entry findable as the list changes around it.
local function rebase(entry, row)
    entry.id = row.id
    entry.identity = row.identity
    entry.moneyCopper = row.moneyCopper
    entry.codCopper = row.codCopper
    entry.attachments = row.attachments
    entry.occurrence = row.occurrence
    entry.familyOccurrence = row.familyOccurrence
    entry.familySize = row.familySize
    entry.index = row.index
    entry.cod = row.cod
end

-- The three cells a mail's own contents can move, in the order a diff names them.
local MOVABLE_FIELDS = { "moneyCopper", "codCopper", "attachments" }

-- A mail with nothing left for a take to hand over: no money, no charge, no
-- attachment. A client can keep such a mail listed — a letter still carrying its
-- text, or a slot its index model leaves in place — and for this lane it is
-- collected: there is nothing more a press could take from it.
local function emptied(row)
    return row.moneyCopper <= 0 and row.codCopper <= 0 and row.attachments <= 0
end

-- ── The switches, the capability and the frame ──────────────────────────────

-- The switches over the collection lane: the registry's master, the family's own, the
-- logistics domain's master (spec 07 §9.8) and the website's switch for this addon
-- release, which stops COD payments with the rest. Only an explicit false switches one
-- of the first three off.
local function collectDisabled()
    if BBB.ACTION_ADAPTERS_ENABLED == false then return true end
    local families = BBB.ACTION_FAMILY_ENABLED
    if type(families) == "table" and families.mail == false then return true end
    if BBB.LOGISTICS_ENABLED == false then return true end
    if callable(BBB.ActionFamilyReleaseOff) then
        local ok, off = pcall(BBB.ActionFamilyReleaseOff, BBB, "mail")
        if ok and off == true then return true end
    end
    return false
end

-- Can this client be asked to empty a mail at all? Feature-detected BY SHAPE at call
-- time: a readable inbox, and at least one of the take calls. A client publishing
-- none of them is not a client this lane arms anything on.
local function collectCapable()
    if not callable(_G.GetInboxNumItems) or not callable(_G.GetInboxHeaderInfo) then
        return false
    end
    return callable(_G.TakeInboxItem) or callable(_G.TakeInboxMoney)
end

-- The client's own "a mail command is with the server": true, false, or nil where
-- this client publishes no predicate (MailInfoDocumentation.lua publishes it on all
-- six branches). It is what Blizzard's own Open All paces on.
commandPending = function()
    local ns = _G.C_Mail
    if type(ns) ~= "table" or not callable(ns.IsCommandPending) then return nil end
    local ok, value = pcall(ns.IsCommandPending)
    if not ok or type(value) ~= "boolean" then return nil end
    return value
end

-- The client's frame clock, or nil. Every listener of one event dispatch reads the
-- same value, which is what lets a failure this half settled its take on be told
-- apart, by the send's listener, from one that arrived later.
frameClock = function()
    local fn = _G.GetTime
    if not callable(fn) then return nil end
    local ok, value = pcall(fn)
    if not ok or type(value) ~= "number" then return nil end
    return value
end

-- The frame clock of the failure or decline a take last settled on. Either one claims
-- both of its frame's events: a decline the client reports as a cancel and a failure
-- at once is one answer, whichever of the two the take heard.
local collectFailedAt = nil

collectClaimedFailure = function(at)
    local now = at or frameClock()
    return now ~= nil and collectFailedAt == now
end

-- How many empty bag slots the client reports, or nil where it will not say. The
-- same read Blizzard's Open All stops on (`CalculateTotalNumberOfFreeBagSlots() ==
-- 0`), on all six branches.
local function freeBagSlots()
    local ns = _G.C_Container
    if type(ns) ~= "table" or not callable(ns.CalculateTotalNumberOfFreeBagSlots) then
        return nil
    end
    local ok, value = pcall(ns.CalculateTotalNumberOfFreeBagSlots)
    if not ok then return nil end
    return tonumber(value)
end

-- The capture suppression, raised for the WALK rather than for a take: twelve takes
-- inside one walk cost one raise and one lower, and the lower is what re-runs the
-- capture (Locations.lua's own contract). A press-armed take is a walk of one mail, so
-- once one has run the suppression stays raised until the visit ends (`endWalk`), and
-- press-by-press collecting costs one capture at the close too. Feature-detected:
-- `Locations.lua` is in every TOC, but a build whose copy did not load publishes no
-- batch to raise.
local function raiseBatch()
    if collectBatch then return end
    if not callable(BBB.SetLocationCaptureBatch) then return end
    local ok = pcall(BBB.SetLocationCaptureBatch, BBB, true)
    collectBatch = ok and true or false
end

local function lowerBatch()
    if not collectBatch then return end
    collectBatch = false
    if not callable(BBB.SetLocationCaptureBatch) then return end
    pcall(BBB.SetLocationCaptureBatch, BBB, false)
end

-- `keepEnds`: the walk is over but its held suppression is not, so the visit's end events
-- stay heard to lower it.
local function stopListening(keepEnds)
    if not collectListening or not collectFrame then return end
    if callable(collectFrame.UnregisterEvent) then
        pcall(collectFrame.UnregisterEvent, collectFrame, COLLECT_STEP_EVENT)
        pcall(collectFrame.UnregisterEvent, collectFrame, COLLECT_FAILED_EVENT)
        pcall(collectFrame.UnregisterEvent, collectFrame, COLLECT_ERROR_EVENT)
        pcall(collectFrame.UnregisterEvent, collectFrame, COLLECT_ASK_EVENT)
        pcall(collectFrame.UnregisterEvent, collectFrame, SECURE_CANCEL_EVENT)
        for event in pairs(COLLECT_SIGN_EVENTS) do
            pcall(collectFrame.UnregisterEvent, collectFrame, event)
        end
        if not keepEnds then
            for _, event in ipairs(COLLECT_END_EVENTS) do
                pcall(collectFrame.UnregisterEvent, collectFrame, event)
            end
        end
    end
    if keepEnds and type(collectListeners) == "table" then
        collectListeners[COLLECT_STEP_EVENT] = nil
        collectListeners[COLLECT_FAILED_EVENT] = nil
        collectListeners[COLLECT_ERROR_EVENT] = nil
        collectListeners[COLLECT_ASK_EVENT] = nil
        collectListeners[SECURE_CANCEL_EVENT] = nil
        for event in pairs(COLLECT_SIGN_EVENTS) do collectListeners[event] = nil end
    end
    collectListening = keepEnds and "ends" or false
end

local function retireEntry(target)
    local kept = {}
    for _, held in ipairs(collectArmed) do
        if held ~= target then kept[#kept + 1] = held end
    end
    collectArmed = kept
end

-- The verdict the client gave OUR take, as one of this lane's words. `nil` means it
-- said nothing we may attribute to ourselves.
local function takeVerdict(token)
    local verdict = ActionKit.refusalVerdict(BBB, token)
    if verdict == "action_blocked" or verdict == "action_forbidden" then return verdict end
    return nil
end

-- SETTLE the take in flight against the list the client now shows, where that list is
-- EVIDENCE. The client names no mail in its report, so the verdict is read off the two
-- exact tuples the take can leave behind, both counted when the call went out: the mail
-- as it was (`identity`), and the mail less the part this take asked for (`expect`: the
-- gold gone after a money take, one attachment and the charge gone after an item take).
-- One more row of the lighter tuple than before is `partial` (or `taken` where that tuple
-- holds nothing a take could hand over); one row fewer of the unchanged tuple, with no
-- lighter one, is `taken`, the mail gone; the client closing the mail's own index
-- (CLOSE_INBOX_ITEM) is `taken` too. A look-alike that arrives or leaves meanwhile
-- carries another tuple and moves neither count. A failure the client reported, or a
-- refusal attributed to our call, is `failed`. A list that shows NO change settles
-- nothing and answers nil: the take stays in flight for the client's next report or its
-- deadline (`Lane.closeTake`), which is how Blizzard's own Open All reads the inbox, as
-- a thing to look at again rather than as a verdict. `failed` is true for MAIL_FAILED
-- and "declined" for the take-money dialog's cancel. A take that dialog asked about is
-- read off the mail's own seat instead (the inbox stays the player's while the dialog
-- stands, and a look-alike they empty by hand must not answer for it), and one it still
-- holds settles only on a list without the mail or its gold.
local function settleTake(rows, failed, witness)
    local pending = collectPending
    local entry = pending.entry
    local refused = takeVerdict(pending.token)
    local outcome, lighter
    if refused or failed then
        outcome = "failed"
    elseif pending.asked then
        local placed, changedSeat = assign({ entry }, rows)
        local seat = placed[entry]
        if seat == nil or changedSeat[entry] or emptied(seat) then
            outcome = "taken"
        elseif seat.moneyCopper < pending.money then
            outcome = "partial"
        elseif witness ~= nil then
            outcome = witness
        else
            return nil
        end
    else
        local same, less = 0, 0
        for _, row in ipairs(rows) do
            if row.identity == pending.identity then same = same + 1 end
            if row.identity == pending.expect then
                less = less + 1
                if lighter == nil or row.familyOccurrence == entry.familyOccurrence then
                    lighter = row
                end
            end
        end
        if less > pending.expectBefore then
            outcome = pending.expectEmptied and "taken" or "partial"
        elseif same < pending.classBefore then
            outcome = "taken"
        elseif witness ~= nil then
            -- The take's own report (its MAIL_SUCCESS) with a list that shows no change:
            -- a look-alike arrived as the mail changed. The report decides at the window.
            outcome = witness
        else
            -- No evidence yet. The counts ratchet upward, so a twin that joined before
            -- this mail leaves cannot mask the settle when it does.
            if same > pending.classBefore then pending.classBefore = same end
            if less > pending.expectBefore then pending.expectBefore = less end
            return nil
        end
    end
    collectPending = nil
    Lane.settledAt = frameClock()
    Lane.note("settle", pending.call, outcome)
    -- The letter as it stood when this take went out, for the opened record; the entry
    -- itself moves on to what the mail now holds, which its next part is confirmed
    -- against.
    local before = { sender = entry.sender, subject = entry.subject,
        moneyCopper = entry.moneyCopper, codCopper = entry.codCopper,
        attachments = entry.attachments, outcome = outcome }
    if outcome == "partial" and lighter ~= nil then rebase(entry, lighter) end
    local step = pending.step
    if step ~= nil then step.outcome = outcome end
    if refused then
        collectRefuse(refused, { call = pending.call })
    elseif failed then
        -- This failure is the take's: stamped, so the send's listener hearing this
        -- frame's failure or cancel after ours cannot read it as a send's.
        collectFailedAt = frameClock()
        local reason = "declined"
        if failed ~= "declined" then
            -- MAIL_FAILED does not say why. The one cause worth its own sentence is a
            -- full bag: the client's own free-slot count says it, or the error line the
            -- client showed the player meanwhile.
            local free = freeBagSlots()
            reason = ((free ~= nil and free <= 0) or pending.uiReason == "inventory_full")
                and "inventory_full" or "client_refused"
            -- A mail whose item the game refused is left out of the visit's next Collect
            -- all, named on the dock, so one such mail never wedges every press after it.
            if reason ~= "inventory_full" and pending.call == TAKE_ITEM_CALL then
                Lane.refused[entry.identity] = true
            end
        end
        collectRefuse(reason, { call = pending.call })
    elseif not pending.succeeded then
        -- Settled off the list before its own success report: that report, when it
        -- comes, is this take's and vouches for no other.
        Lane.owedSuccesses = Lane.owedSuccesses + 1
    end
    -- A run's step reads its own take's word, never the lane's last.
    if step ~= nil and (refused or failed) then step.refusal = collectRefusal.reason end
    if outcome == "taken" then
        collectTakes = collectTakes + 1
        retireEntry(entry)
        -- Counted here, where every settle lands, so a run the settle itself ends
        -- (its walk emptied) still counts its last mail.
        if step ~= nil and collectRun ~= nil and collectRun.current == step then
            collectRun.taken = collectRun.taken + 1
            step.done = true
        end
    end
    -- The Mail tab's one opened writer, which the inbox walk feeds too: a take both
    -- report is one row. The letter as it stood when this take went out.
    if (outcome == "taken" or outcome == "partial") and callable(BBB.RecordMailOpened) then
        pcall(BBB.RecordMailOpened, BBB, before)
    end
    collectLast = {
        id = entry.id,
        outcome = outcome,
        call = pending.call,
        sender = entry.sender,
        subject = entry.subject,
    }
    return outcome
end

-- OBSERVE the list the client has just published: settle the take in flight where
-- the client is done with it, then re-derive every armed row and REBASE it onto the
-- row that is now that mail, dropping the ones that are no longer in the inbox.
-- THE WALK STEPS HERE AND TAKES NOTHING: the next mail becomes addressable, and the
-- player's own press is what spends it.
local function observe(failed)
    local rows = enumerate()
    if collectPending ~= nil then settleTake(rows, failed) end
    if #collectArmed == 0 then
        if collectPending == nil then endWalk(true) end
        return rows
    end
    local rowOf, changedSeat = assign(collectArmed, rows)
    local kept = {}
    for _, entry in ipairs(collectArmed) do
        local row = rowOf[entry]
        local inFlight = collectPending ~= nil and collectPending.entry == entry
        if row and changedSeat[entry] then
            -- Another mail took this one's seat. Kept where it is and NOT rebased, so
            -- the pane and the press stop on it with the difference named, and the
            -- newcomer's charge or goods never become this arm's.
            kept[#kept + 1] = entry
        elseif row and (inFlight or not emptied(row)) then
            -- A mail emptied by hand has nothing left for a press to take, so it
            -- leaves the walk here rather than being offered as a confirmation.
            rebase(entry, row)
            kept[#kept + 1] = entry
        elseif inFlight then
            -- Still with the server: its own settle decides what happened to it.
            kept[#kept + 1] = entry
        end
    end
    collectArmed = kept
    if #collectArmed == 0 then
        endWalk(true)
    elseif collectPending == nil then
        collectState = "observed"
    end
    return rows
end

-- The observation a read owes. A take the client has finished with is settled here
-- when the report that showed it reached some other listener first — a surface
-- repainting ahead of this file's own frame would otherwise read a take as still in
-- flight until the NEXT report. A live run's take is left to the run's own listener and
-- deadline, where its next part is taken: a read can run from anywhere.
local function catchUp()
    if collectPending == nil then return end
    local step = collectPending.step
    local running = step ~= nil and collectRun ~= nil and collectRun.current == step
    -- A refusal the client attributed to our own call is evidence a read may act on: it
    -- only ever stops the run.
    if running and takeVerdict(collectPending.token) == nil then return end
    observe(false)
    if running then advanceRun(BBB) end
end

-- The one way a take the client never answers about leaves the lane: `unknown`, the
-- honest word, never a claim. The run's step keeps whether the take-money dialog had
-- asked about it, which names the stop it earns.
Lane.closeTake = function(pending)
    if collectPending ~= pending then return end
    collectPending = nil
    local step = pending.step
    if step ~= nil then
        step.outcome = "unknown"
        step.asked = pending.asked == true
    end
    collectLast = {
        id = pending.entry.id,
        outcome = "unknown",
        call = pending.call,
        sender = pending.entry.sender,
        subject = pending.entry.subject,
    }
    Lane.note("close", pending.call, "unknown")
end

-- The mails this visit's takes the game refused by item (keyed by their tuple), left out
-- of the next Collect all plan and named on the dock; forgotten when the visit ends or
-- a new one begins. The successes a settled take still owes: a MAIL_SUCCESS that arrives
-- after its take settled on the list pays one off rather than vouching for the take now
-- in flight.
Lane.refused = {}
Lane.owedSuccesses = 0

--- A mailbox visit began (Mail.lua's MAIL_SHOW): the last visit's refusals and owed
--- reports are forgotten.
function BBB:MailCollectVisitBegan()
    Lane.refused = {}
    Lane.owedSuccesses = 0
    return true
end

-- A deadline's own look at the take it was armed for, where the take is still in flight:
-- the list is read once more and, where it settles the take, the run goes on from the
-- mailbox's own evidence. Where the list shows no change but the take's own MAIL_SUCCESS
-- was heard, the report decides. Where neither did, the take closes at `unknown`, or
-- `failed` where the client's error line named a cause, and the run stops to be pressed
-- again. `C_Timer.After` cannot be cancelled, so a deadline acts only for its own take and
-- only while that take is still with the server.
Lane.expire = function(pending)
    if collectPending ~= pending then return end
    pcall(observe, false)
    if collectPending == pending and pending.closed then
        -- The client closed the take's own index: the mail left.
        pcall(settleTake, enumerate(), false, "taken")
    end
    if collectPending == pending and pending.succeeded then
        pcall(settleTake, enumerate(), false, pending.expectEmptied and "taken" or "partial")
    end
    if collectPending == pending and pending.uiReason ~= nil then
        pcall(settleTake, enumerate(), true)
    end
    if collectPending == pending then Lane.closeTake(pending) end
    pcall(advanceRun, BBB)
    -- No client event marks this, so the pane is asked to look again.
    if callable(BBB.RefreshMailCollect) then pcall(BBB.RefreshMailCollect, BBB) end
end

-- The window a take has to show in the list, armed at the call. A take the take-money
-- dialog holds is left to the hold's own deadline (`holdTake`).
Lane.armDeadline = function(pending)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return false end
    local seconds = math.max(0, tonumber(BBB.MAIL_COLLECT_OBSERVE_SECONDS) or 10)
    return pcall(timer.After, seconds, function()
        if pending.held then return end
        Lane.expire(pending)
    end)
end

-- The take the game's take-money dialog is asking the player about: held, so no list
-- settles it but one without the mail or its gold, until the dialog's cancel, a failure
-- or the deadline. With no timer to end it, nothing is held. `C_Timer.After` cannot be
-- cancelled, so the deadline stands down for any take but the one it was armed for, and
-- past it the take settles on what the list then shows of its mail.
local function holdTake(pending)
    pending.asked = true
    local timer = _G.C_Timer
    if pending.held or type(timer) ~= "table" or not callable(timer.After) then return end
    local seconds = math.max(0, tonumber(BBB.MAIL_COLLECT_CONFIRM_SECONDS) or 60)
    local armed = pcall(timer.After, seconds, function()
        if collectPending ~= pending or not pending.held then return end
        pending.held = false
        Lane.expire(pending)
    end)
    pending.held = armed
end

-- ARMED ONLY WHILE THE WALK IS (and the end events while a held suppression is), on a
-- SECOND private unnamed frame, with ONE pcall PER registration: `RegisterEvent` raises
-- on an event the client does not publish, and a single protected block around the set
-- would lose the rest of it the moment the first name was unknown.
local function startListening()
    if collectListening == true then return end
    if not collectFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        -- Named once rather than a closure per event: a walk hears an inbox update for
        -- every take.
        local function heardCollect(event, arg1, arg2)
            -- The trace keeps an index, never an item id.
            Lane.note("event", event, event == "CLOSE_INBOX_ITEM" and arg1 or nil)
            -- A report fired inside the take call itself, before the call returned and
            -- the take was recorded: kept on the take's record for the call site to read.
            if collectAsking ~= nil and (event == COLLECT_STEP_EVENT
                or event == COLLECT_FAILED_EVENT) then
                if event == COLLECT_FAILED_EVENT then
                    collectAsking.failedInside = true
                else
                    collectAsking.reportInside = true
                end
                return
            end
            if event == COLLECT_ERROR_EVENT then
                -- The modern engine's payload is (errorType, message); the legacy frame's
                -- is the message alone.
                local message = type(arg1) == "string" and arg1 or arg2
                local pending = collectPending or collectAsking
                if pending ~= nil and type(message) == "string" and message ~= "" then
                    if message == _G.ERR_INV_FULL then
                        pending.uiReason = "inventory_full"
                    elseif message == _G.ERR_ITEM_MAX_COUNT
                        or message == _G.ERR_MAIL_DATABASE_ERROR then
                        -- The mail server's own refusal ("Internal mail database error") is
                        -- said only here: the game refused that take.
                        pending.uiReason = "client_refused"
                    end
                end
                return
            end
            if event == COLLECT_STEP_EVENT then
                observe(false)
                -- A run takes its next part on the client's own report that the last
                -- one settled.
                advanceRun(BBB)
            elseif event == COLLECT_FAILED_EVENT then
                -- The command in flight did not happen. Anything else, a send's
                -- own failure among it, is not this lane's to settle.
                if collectClaimsResult(event) then
                    observe(true)
                    advanceRun(BBB)
                end
            elseif event == COLLECT_ASK_EVENT then
                -- The game is asking the player about this press's take, from
                -- inside its own call or after it: not an answer, so it holds.
                local pending = collectAsking or collectPending
                if pending ~= nil then holdTake(pending) end
            elseif event == SECURE_CANCEL_EVENT then
                -- Any secure-transfer dialog closes on it: only a held take claims it.
                if collectTakeHeld() then
                    observe("declined")
                    advanceRun(BBB)
                end
            elseif COLLECT_SIGN_EVENTS[event] then
                if event == "MAIL_SUCCESS" and collectClaimsResult(event) then
                    collectSucceededAt = frameClock()
                    local pending = collectPending
                    if Lane.owedSuccesses > 0 then
                        -- A take already settled off the list: its own report, late.
                        Lane.owedSuccesses = Lane.owedSuccesses - 1
                    elseif pending ~= nil and frameClock() ~= pending.issuedAt
                        and (pending.itemID == nil or arg1 == nil or arg1 == pending.itemID) then
                        -- The take's own success, kept for the window where the list never
                        -- shows the change. One in the take's own frame, or naming another
                        -- item, is an earlier take's.
                        pending.succeeded = true
                    end
                end
                -- The client closing the very index the take addressed: the one report
                -- that names a mail leaving, read at the window (a close from the take
                -- before, whose mail's index this one moved into, arrives late).
                if event == "CLOSE_INBOX_ITEM" and collectPending ~= nil
                    and tonumber(arg1) == collectPending.entry.index
                    and frameClock() ~= collectPending.issuedAt then
                    collectPending.closed = true
                end
                if collectPending ~= nil then observe(false) end
                advanceRun(BBB)
            else
                -- The visit ended. Every arm is a claim about a list that has
                -- stopped answering, so the walk ends with it, and the mails the game
                -- refused this visit are forgotten.
                BBB:MailCollectVisitBegan()
                endWalk()
            end
        end
        frame:SetScript("OnEvent", function(_frame, event, arg1, arg2)
            pcall(heardCollect, event, arg1, arg2)
        end)
        collectFrame = frame
    end
    if not callable(collectFrame.RegisterEvent) then return end
    collectListeners = {}
    local stepOk = pcall(collectFrame.RegisterEvent, collectFrame, COLLECT_STEP_EVENT)
    collectListeners[COLLECT_STEP_EVENT] = stepOk and "armed" or "unknown"
    local failedOk = pcall(collectFrame.RegisterEvent, collectFrame, COLLECT_FAILED_EVENT)
    collectListeners[COLLECT_FAILED_EVENT] = failedOk and "armed" or "unknown"
    local errorOk = pcall(collectFrame.RegisterEvent, collectFrame, COLLECT_ERROR_EVENT)
    collectListeners[COLLECT_ERROR_EVENT] = errorOk and "armed" or "unknown"
    for _, event in ipairs(COLLECT_END_EVENTS) do
        local ok = pcall(collectFrame.RegisterEvent, collectFrame, event)
        collectListeners[event] = ok and "armed" or "unknown"
    end
    for event in pairs(COLLECT_SIGN_EVENTS) do
        local ok = pcall(collectFrame.RegisterEvent, collectFrame, event)
        collectListeners[event] = ok and "armed" or "unknown"
    end
    -- The take-money dialog's pair, the cancel only where the client publishes the ask:
    -- elsewhere a cancel is only ever a send's.
    local askOk = pcall(collectFrame.RegisterEvent, collectFrame, COLLECT_ASK_EVENT)
    collectListeners[COLLECT_ASK_EVENT] = askOk and "armed" or "unknown"
    if askOk then
        local cancelOk = pcall(collectFrame.RegisterEvent, collectFrame, SECURE_CANCEL_EVENT)
        collectListeners[SECURE_CANCEL_EVENT] = cancelOk and "armed" or "unknown"
    end
    collectListening = true
end

-- `settled`: the walk emptied on its own settle, the mailbox still answering. A
-- press-armed take's suppression is then held for the visit, where its close is heard;
-- every other end (the close itself, a stop, a press whose call never ran) lowers it.
endWalk = function(settled)
    -- A run ends with its walk: done where the walk emptied on its own settle, else
    -- stopped (the visit ended, or the player dropped it).
    closeRun(settled == true and collectPending == nil)
    -- A take still with the server when the visit ends cannot be observed any
    -- more: it closes at `unknown`, the honest answer, rather than as a claim.
    if collectPending ~= nil then Lane.closeTake(collectPending) end
    collectArmed = {}
    local heard = type(collectListeners) == "table"
        and collectListeners[COLLECT_END_EVENTS[1]] == "armed"
    if settled == true and collectHold and collectBatch and heard then
        stopListening(true)
    else
        collectHold = false
        stopListening()
        lowerBatch()
    end
    collectState = "idle"
end

--- Drop the walk by hand: every arm goes, the suppression is lowered and the
--- capture the walk deferred runs once. Published because a surface needs a "stop"
--- and because a player who changes their mind must not leave the capture muted.
function BBB:MailCollectStop()
    ensureRegistered(self)
    if collectRun ~= nil then collectRun.endWord = "player_stopped" end
    endWalk()
    return true
end

-- ── Listing and arming ──────────────────────────────────────────────────────

--- Every mail the client will describe, each with its own identity, its own money,
--- whether the walk has it armed, whether a take on it is with the server, and —
--- for a mail that took an armed one's seat — `changed` with the `diff` that says
--- what moved. Fresh tables only: a caller holds a snapshot, never the lane.
---
--- NO NUMBER HERE COMES FROM A PRICE SOURCE. The money on a row is the copper the
--- mail itself carries, which is the player's own transaction and not market data.
function BBB:MailCollectRows()
    ensureRegistered(self)
    if not mailFrameOpen() then
        if #collectArmed > 0 or collectPending ~= nil or collectBatch then endWalk() end
        self:MailCollectVisitBegan()
        collectState = "idle"
        return {}
    end
    catchUp()
    local rows = enumerate()
    local rowOf, changedSeat = assign(collectArmed, rows)
    local armedRow, takingRow, changedRow = {}, {}, {}
    for entry, row in pairs(rowOf) do
        armedRow[row] = true
        if collectPending ~= nil and collectPending.entry == entry then
            takingRow[row] = true
        end
        -- A mail that took an armed mail's seat: still where the walk stops, so the
        -- pane lands on it, and marked with what moved, so no list reads it as
        -- simply queued.
        if changedSeat[entry] then
            local field, was, now = seatDiff(entry, row)
            changedRow[row] = { field = field, was = was, now = now }
        end
    end
    local out = {}
    for position, row in ipairs(rows) do
        out[position] = {
            id = row.id,
            index = row.index,
            sender = row.sender,
            subject = row.subject,
            moneyCopper = row.moneyCopper,
            codCopper = row.codCopper,
            attachments = row.attachments,
            daysLeft = row.daysLeft,
            cod = row.cod,
            isGM = row.isGM,
            identity = row.identity,
            occurrence = row.occurrence,
            armed = armedRow[row] and true or false,
            taking = takingRow[row] and true or false,
            changed = changedRow[row] ~= nil,
            diff = changedRow[row],
        }
    end
    if collectState == "idle" and #out > 0 then collectState = "listed" end
    return out
end

local function entryFor(row)
    return {
        id = row.id,
        identity = row.identity or row.id,
        sender = row.sender,
        subject = row.subject,
        family = row.family,
        moneyCopper = row.moneyCopper,
        codCopper = row.codCopper,
        attachments = row.attachments,
        occurrence = row.occurrence,
        familyOccurrence = row.familyOccurrence,
        familySize = row.familySize,
        index = row.index,
        cod = row.cod,
    }
end

-- Whether the player's gold, as the client reads it now, falls short of a charge: the
-- server would refuse the take with nothing the pane could name. A client that cannot
-- read the gold offers the press, as before.
local function cannotPay(charge)
    charge = tonumber(charge) or 0
    if charge <= 0 or not callable(_G.GetMoney) then return false end
    local ok, gold = pcall(_G.GetMoney)
    return ok and type(gold) == "number" and gold < charge
end

-- The one money row's own gate. A payment on delivery is a purchase, and the rule
-- that binds every family making one is that a device whose evidence queue is at its
-- cap with nothing droppable is losing the record of what the player spent — so the
-- purchase does not arm. An ordinary collection never reaches this.
local function evidenceFull(self)
    if not callable(self.WorkflowReceiptCapacity) then return false end
    local ok, capacity = pcall(self.WorkflowReceiptCapacity, self)
    if not ok or type(capacity) ~= "table" then return false end
    return capacity.full == true
end

local function armGuard()
    if collectDisabled() then return "adapter_disabled" end
    if not mailFrameOpen() then return "mailbox_closed" end
    if not collectCapable() then return "adapter_unsupported" end
    return nil
end

-- The row a surface names by `id`, the entry armed on it (if any), whether that
-- entry sits on a seat another mail took (`assign`'s third pass), and the rows and
-- assignment the answer was read from.
local function rowById(id)
    local rows = enumerate()
    local rowOf, changedSeat = assign(collectArmed, rows)
    local found = nil
    for _, row in ipairs(rows) do
        if row.id == id then found = row break end
    end
    local entry = nil
    if found then
        for held, row in pairs(rowOf) do
            if row == found then entry = held break end
        end
    end
    return found, entry, entry ~= nil and changedSeat[entry] == true, rows, rowOf
end

-- Put one mail into the walk. Idempotent: arming a row the walk already holds
-- neither duplicates it nor raises the suppression a second time. Answers whether
-- the row is armed, and on a refusal the word for why it is not.
function BBB:MailCollectArm(id)
    ensureRegistered(self)
    local blocked = armGuard()
    if blocked then return nil, blocked end
    if type(id) ~= "string" then return nil, "validation_failed" end
    catchUp()
    local found, held, changedSeat = rowById(id)
    if not found then return nil, "no_such_mail" end
    if held and changedSeat then
        -- The arm sits on a mail that took its own mail's seat. Arming THAT row by
        -- name is the player taking it as it now is, a charge included — which for a
        -- COD is the purchase's own first half, gated on the evidence queue exactly
        -- as a fresh COD arm is.
        if found.cod and evidenceFull(self) then return nil, "evidence_full" end
        rebase(held, found)
        return true, nil
    end
    if held then return true, nil end
    if emptied(found) then return nil, "validation_failed" end
    -- The payment-on-delivery arm, and the only one that consults the evidence queue.
    if found.cod and evidenceFull(self) then return nil, "evidence_full" end
    collectArmed[#collectArmed + 1] = entryFor(found)
    raiseBatch()
    startListening()
    if collectPending == nil then collectState = "armed" end
    return true, nil
end

-- Arm every ordinary mail in one player action. A payment on delivery is NEVER
-- swept up by it: a bulk collection must not be able to carry a charge along with
-- the free mail around it, so those rows stay for their own confirmation — and that
-- holds for a COD sitting on another mail's changed seat too. An ORDINARY mail on a
-- changed seat is armed as it now is, which is this press's own authority over every
-- ordinary mail. Answers how many rows this call added.
function BBB:MailCollectArmAll()
    ensureRegistered(self)
    if armGuard() then return 0 end
    catchUp()
    local rows = enumerate()
    local rowOf, changedSeat = assign(collectArmed, rows)
    local heldBy = {}
    for entry, row in pairs(rowOf) do heldBy[row] = entry end
    local added = 0
    for _, row in ipairs(rows) do
        if not row.cod and not emptied(row) then
            local held = heldBy[row]
            if held == nil then
                collectArmed[#collectArmed + 1] = entryFor(row)
                added = added + 1
            elseif changedSeat[held] then
                rebase(held, row)
                added = added + 1
            end
        end
    end
    if added > 0 then
        raiseBatch()
        startListening()
        if collectPending == nil then collectState = "armed" end
    end
    return added
end

-- ── Preparing one confirmation ──────────────────────────────────────────────

-- The facts one confirmation is about, read off the mail AS IT STANDS NOW and frozen
-- for the check the press runs. Never an index: the index is re-derived at the
-- press, and this record is what it is re-derived AGAINST. It answers the prepared
-- record, or — wherever the press would refuse on the state it can see — the
-- refusal word instead (with `{ field, was, now }` beside `revalidation_diff`), so a
-- surface is never handed a confirmation that cannot take anything.
--
-- A mail the walk does not hold is prepared too, as the surface names it: its record
-- carries `armsOnPress`, and the press puts the mail into the walk inside its own click
-- (`collectCommit`), so nothing is armed by reading and a COD is armed only by the
-- press that names its charge.
function BBB:MailCollectPrepare(id)
    ensureRegistered(self)
    local blocked = armGuard()
    if blocked then return nil, blocked end
    if type(id) ~= "string" then return nil, "validation_failed" end
    catchUp()
    -- ONE COMMAND AT A TIME: while the last take is with the server there is no
    -- confirmation to offer, and the pane says so until the client answers.
    if collectPending ~= nil or commandPending() == true then
        return nil, "take_in_flight"
    end
    local found, entry, changedSeat = rowById(id)
    if not found then
        for _, held in ipairs(collectArmed) do
            if held.id == id then return nil, "no_such_mail" end
        end
        return nil, "not_armed"
    end
    local armsOnPress = nil
    if not entry then
        entry, armsOnPress = entryFor(found), true
    end
    -- THE ROW IS RE-VALIDATED IN FULL before it is offered: a mail that took the
    -- armed one's seat is not confirmed on that arm. The pane stops on it and the
    -- third answer names what moved — above all a charge the arm never had.
    if changedSeat then
        local field, was, now = seatDiff(entry, found)
        return nil, "revalidation_diff", { field = field, was = was, now = now }
    end
    if emptied(found) then return nil, "validation_failed" end
    if found.cod and evidenceFull(self) then return nil, "evidence_full" end
    if found.cod and cannotPay(found.codCopper) then return nil, "cod_unaffordable" end
    return {
        entry = entry,
        confirm = {
            sender = found.sender,
            subject = found.subject,
            moneyCopper = found.moneyCopper,
            codCopper = found.codCopper,
            attachments = found.attachments,
        },
        -- True where this press PAYS: the take call itself settles a payment on
        -- delivery, so the confirmation carrying the charge is the purchase.
        pays = found.cod and true or false,
        armsOnPress = armsOnPress,
    }, nil
end

-- ── The take: one protected call, and nothing else ──────────────────────────
--
-- Reachable from a real OnClick and from nowhere else. Every take call in this file
-- lives inside this function.

-- Which attachment slot to take: the highest occupied one, by the client's own probe
-- (`HasInboxItem`, the one Blizzard's Open All walks down from ATTACHMENTS_MAX), else by
-- the item getter; slot 1 where the client publishes neither, because the documented
-- compaction renumbers the slots above a take, so the lowest is the live one. Bounded
-- either way.
local function attachmentSlot(index)
    local cap = math.max(1, math.floor(tonumber(BBB.MAIL_COLLECT_MAX_ATTACHMENTS) or 16))
    local has, getter = _G.HasInboxItem, _G.GetInboxItem
    if callable(has) then
        for slot = cap, 1, -1 do
            local ok, held = pcall(has, index, slot)
            if ok == true and held == true then return slot end
        end
    end
    if callable(getter) then
        for slot = cap, 1, -1 do
            local ok, a, b, c, d, e, f, g, h = pcall(getter, index, slot)
            if ok == true and (a ~= nil or b ~= nil or c ~= nil or d ~= nil
                or e ~= nil or f ~= nil or g ~= nil or h ~= nil) then
                return slot
            end
        end
    end
    return 1
end

-- The item id the client names for a slot, or nil where it will not say.
Lane.itemAt = function(index, slot)
    local getter = _G.GetInboxItem
    if not callable(getter) then return nil end
    local ok, _, itemID = pcall(getter, index, slot)
    if not ok then return nil end
    return tonumber(itemID)
end

-- The one call a take makes for this mail, and its arguments: the calls Blizzard's own
-- Open All makes, one command each. The gold first (`TakeInboxMoney`), else the highest
-- occupied attachment (`TakeInboxItem`, which pays a charge on delivery exactly as the
-- client's own COD_CONFIRMATION dialog's call does); a mail owing a charge takes an
-- attachment first, so the press that named the charge is the one that pays it. The
-- mail stays in the walk for its next part.
local function takeCall(live)
    local owes = live.codCopper > 0
    if live.moneyCopper > 0 and not owes and callable(_G.TakeInboxMoney) then
        return TAKE_MONEY_CALL, _G.TakeInboxMoney, live.index, nil
    end
    if live.attachments > 0 and callable(_G.TakeInboxItem) then
        return TAKE_ITEM_CALL, _G.TakeInboxItem, live.index, attachmentSlot(live.index)
    end
    if live.moneyCopper > 0 and callable(_G.TakeInboxMoney) then
        return TAKE_MONEY_CALL, _G.TakeInboxMoney, live.index, nil
    end
    return nil
end

-- THE REVALIDATION of the row a press is about to take, in full: against the arm,
-- where the row is a mail that took the armed one's seat (a charge first, the one
-- cell a take would PAY), and against the confirmation the player was SHOWN, which
-- froze the mail's facts when it was built. Answers the refusal record, or nil.
local function takeStop(entry, live, changedSeat, confirm)
    if changedSeat then
        local field, was, now = seatDiff(entry, live)
        return collectRefuse("revalidation_diff", { field = field, was = was, now = now })
    end
    for _, field in ipairs(MOVABLE_FIELDS) do
        if confirm[field] ~= live[field] then
            return collectRefuse("revalidation_diff",
                { field = field, was = confirm[field], now = live[field] })
        end
    end
    return nil
end

local function collectCommit(self, prepared)
    if type(prepared) ~= "table" or type(prepared.entry) ~= "table" then
        return collectResult(nil, collectRefuse("validation_failed"))
    end
    local entry = prepared.entry

    if collectDisabled() then
        return collectResult(entry, collectRefuse("adapter_disabled"))
    end
    -- A Collect all run is the one press while it goes; its own steps come through here.
    local run = collectRun
    if run ~= nil and not run.issuing
        and (run.status == "running" or run.status == "stopping") then
        return collectResult(entry, collectRefuse("take_in_flight"))
    end
    -- ONE COMMAND AT A TIME, on the client's own terms. A take this lane issued is
    -- settled by observation first where the client is done with it (the update that
    -- reported it may simply not have reached us); one still with the server, or any
    -- mail command the client says is pending, refuses this press.
    if collectPending ~= nil and commandPending() ~= true then observe(false) end
    if collectPending ~= nil or commandPending() == true then
        return collectResult(entry, collectRefuse("take_in_flight"))
    end
    if inCombat("closed") then
        return collectResult(entry, collectRefuse("in_combat"))
    end
    if not mailFrameOpen() then
        return collectResult(entry, collectRefuse("mailbox_closed"))
    end
    if not collectCapable() then
        return collectResult(entry, collectRefuse("adapter_unsupported"))
    end

    -- THE RE-DERIVATION. The confirmation names an entry of the walk (a run's plan put it
    -- there inside the press); the entry is found in the list as it stands now, one to
    -- one, and a mail that has left matches nothing — it is never resolved to the
    -- neighbour that moved into its place.
    local armed = false
    for _, held in ipairs(collectArmed) do
        if held == entry then armed = true break end
    end
    if not armed then return collectResult(entry, collectRefuse("no_such_mail")) end
    local walk = collectArmed
    local rows = enumerate()
    local placed, changedSeat = assign(walk, rows)
    local live = placed[entry]
    if not live then
        retireEntry(entry)
        if #collectArmed == 0 then endWalk() end
        return collectResult(entry, collectRefuse("no_such_mail"))
    end

    -- THE REVALIDATION (`takeStop`): anything that moved since the player read the
    -- confirmation, or a mail that took the armed one's seat, stops the press with
    -- the field named. Nothing is taken.
    local confirm = prepared.confirm
    if type(confirm) ~= "table" then
        return collectResult(entry, collectRefuse("validation_failed"))
    end
    local stop = takeStop(entry, live, changedSeat[entry], confirm)
    if stop then return collectResult(entry, stop) end
    if live.cod and evidenceFull(self) then
        return collectResult(entry, collectRefuse("evidence_full"))
    end
    if live.cod and cannotPay(live.codCopper) then
        return collectResult(entry, collectRefuse("cod_unaffordable"))
    end
    -- A mail with something to hand over needs somewhere to put it: the same count
    -- Blizzard's own Open All stops on.
    local free = freeBagSlots()
    if live.attachments > 0 and free ~= nil and free <= 0 then
        return collectResult(entry, collectRefuse("inventory_full"))
    end

    -- The invoice pass runs first, over the armed row, inside this same evaluation:
    -- Mail.lua owns the reader and the emission, this the ordering.
    local sweptBefore = 0
    if callable(self.MailInvoiceState) then
        local ok, before = pcall(self.MailInvoiceState, self)
        if ok and type(before) == "table" then sweptBefore = tonumber(before.rows) or 0 end
    end
    local swept = false
    if callable(self.CaptureMailGold) then
        swept = pcall(self.CaptureMailGold, self) and true or false
        if swept then collectSweeps = collectSweeps + 1 end
    end
    -- The sweep is a walk of the same inbox, so the list is read again afterwards: a
    -- mail delivered while it ran would renumber everything behind it. The row found
    -- there is re-validated in full as well, because it is the one the call takes.
    rows = enumerate()
    placed, changedSeat = assign(walk, rows)
    live = placed[entry]
    if not live then
        return collectResult(entry, collectRefuse("no_such_mail"))
    end
    stop = takeStop(entry, live, changedSeat[entry], confirm)
    if stop then
        return collectResult(entry, stop,
            { invoicePass = swept, invoiceRowsBefore = sweptBefore })
    end

    local call, fn, index, attach = takeCall(live)
    if call == nil then
        return collectResult(entry, collectRefuse("adapter_unsupported"))
    end
    -- The two tuples the settle reads: the mail as it is, and the mail less the part this
    -- call takes, each counted now so a look-alike arriving meanwhile moves neither.
    local after = {
        sender = live.sender, subject = live.subject, moneyCopper = live.moneyCopper,
        codCopper = live.codCopper, attachments = live.attachments,
    }
    if call == TAKE_MONEY_CALL then
        after.moneyCopper = 0
    else
        after.attachments = math.max(0, live.attachments - 1)
        after.codCopper = 0
    end
    local expect = identityOf(after)
    local classBefore, expectBefore = 0, 0
    for _, row in ipairs(rows) do
        if row.identity == live.identity then classBefore = classBefore + 1 end
        if row.identity == expect then expectBefore = expectBefore + 1 end
    end

    -- THE CALL. Fire and observe: no answer is read from it, because the client
    -- gives none — only a raise (the call did not run) or a refusal attributed to
    -- our own token (the client would not let us) is an answer at the call site. The
    -- take's record exists before it, because the take-money dialog asks inside it.
    local token = ActionKit.armCall(BBB, nil, call)
    collectCalls = collectCalls + 1
    local pending = {
        entry = entry,
        call = call,
        token = token,
        -- The frame the call goes out in: a report dispatched in it belongs to an earlier
        -- take, and the item the slot holds tells one item take's success from another's.
        issuedAt = frameClock(),
        itemID = attach ~= nil and Lane.itemAt(index, attach) or nil,
        family = live.family,
        identity = live.identity,
        -- What the mail held as the call went out, and what it holds once the part this
        -- call takes is gone: the settle reads which of the two the list now shows.
        money = live.moneyCopper,
        expect = expect,
        expectEmptied = emptied(after),
        classBefore = classBefore,
        expectBefore = expectBefore,
        -- The run's step this take is, which its settle answers.
        step = prepared.step,
    }
    Lane.note("take", call, index)
    collectAsking = pending
    local called
    if attach ~= nil then
        called = pcall(fn, index, attach)
    else
        called = pcall(fn, index)
    end
    collectAsking = nil
    local verdict = takeVerdict(token)
    if verdict then
        return collectResult(entry, collectRefuse(verdict, { call = call }),
            { invoicePass = swept, invoiceRowsBefore = sweptBefore })
    end
    if not called then
        return collectResult(entry, collectRefuse("client_refused", { call = call }),
            { invoicePass = swept, invoiceRowsBefore = sweptBefore })
    end
    if pending.failedInside then
        -- The client said no before the call returned (MAIL_FAILED inside it): the
        -- take's own settle books it, as one heard a frame later would be.
        collectPending = pending
        settleTake(enumerate(), true)
        return collectResult(entry, collectRefusal,
            { invoicePass = swept, invoiceRowsBefore = sweptBefore })
    end

    collectPending = pending
    collectState = "taking"
    Lane.armDeadline(pending)
    -- A report that came inside the call is read now rather than lost.
    if pending.reportInside then observe(false) end
    return collectResult(entry, nil, {
        outcome = "requested",
        call = call,
        sentence = self:MailCollectOutcomeText("requested"),
        codCopper = live.cod and live.codCopper or nil,
        invoicePass = swept,
        invoiceRowsBefore = sweptBefore,
    })
end

--- Collect the prepared mail: a run of that one mail (the run section below), whose
--- first take goes out inside this press and whose other parts, where the mail has gold
--- and attachments, follow on each take's own settle. Published for the surface, and
--- reached from a real press: every take call this lane makes needs one. Answers `{ ok,
--- id, outcome = "requested", call, sentence, codCopper?, run }` once the call is with
--- the server, or `{ ok = false, refusal = { reason, sentence, … } }`; the take's own
--- outcome is settled from the client's next report and read off `MailCollectState()`
--- and `MailCollectRunState()`.
function BBB:MailCollectCommit(prepared, context)
    ensureRegistered(self)
    context = type(context) == "table" and context or {}
    return Lane.startRun(self, { single = prepared, onStep = context.onStep,
        onEnd = context.onEnd })
end

--- Bind a confirm control to this lane's commit: the surface owns the button's look and
--- arming, this file what its press does. `context.onResult`, when present, is handed
--- the press's answer, refusal and all; `context.onStep` and `context.onEnd` hear the
--- press's run move and end, on whichever event settles a take. `context.held`, when it
--- answers true, holds the click: it does nothing, so a press the player has not yet read
--- pays no charge.
function BBB:MailCollectBindCommit(button, context)
    ensureRegistered(self)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" or type(context.prepared) ~= "table" then return false end
    button:SetScript("OnClick", function()
        if callable(context.held) then
            local ok, held = pcall(context.held)
            if not ok or held ~= false and held ~= nil then return nil end
        end
        local answer = BBB:MailCollectCommit(context.prepared,
            { onStep = context.onStep, onEnd = context.onEnd })
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

-- ── The run: ONE press, each next take on the last one's settle ─────────────
--
-- The warehouse move list's shape (MoveAdapter.lua's run) over this lane's walk, for both
-- presses: Collect all plans every mail with no charge, Collect next plans the one mail
-- its confirmation names. A take needs no hardware event of its own: Blizzard's own Open
-- All takes from its OnUpdate. So the click makes the first take, and each next one (the
-- same mail's next part, else the next counted mail) is made in `heardCollect`, on the
-- client's own report that the last one settled (the inbox, or the take's own
-- consequence, `COLLECT_SIGN_EVENTS`), or at a deadline whose own look at the list
-- settled it; never from a surface's read, and never from a timer that found no
-- evidence. Where the mailbox has reported a settle but the client's command flag still
-- reads true, the next take waits for the flag at Blizzard's own pace
-- (`MAIL_COLLECT_FLAG_WAIT_SECONDS`): the report decided, the wait only asks when. Every
-- step goes through `collectCommit`, the one door and revalidation, against the facts the
-- press was read with. A mail with a charge is never in a Collect all plan. A run stops on
-- the first refusal or failed take, a mail that changed, bags with no room for the next
-- item mail and no gold-only mail left, the take-money dialog unanswered or declined, a
-- take the client never answered about, a closed mailbox, the player's stop, the game's
-- own Open All starting, and the cap: the mails one walk reads, and a bound on the take
-- calls.

-- The run's own stop words beside the refusal set, each with a sentence. NO_ANSWER: the
-- client never reported what became of a take within the window. CONFIRM_LAPSED: the
-- game's take-money dialog asked about the take and nothing followed within its window;
-- whether the player answered it the lane cannot hear, so the sentence claims neither.
-- ROW_CAP: the run made more take calls than its plan allows. OPEN_ALL: the game's own
-- Open All began, and two walkers on one inbox would take the same letter. A run that
-- took every mail it planned is done, whatever the client's two inbox counts read: they
-- disagree for a moment while the list loads, and the mails listed afterwards are the
-- next press's count.
BBB.MAIL_COLLECT_RUN_STOPS = { "row_cap", "confirm_lapsed",
    "player_stopped", "no_answer", "open_all", "unknown" }

local RUN_TEXT = {
    row_cap = function()
        return label("MAIL_COLLECT_RUN_ROW_CAP",
            "one press takes at most this many mails; press again for the rest.")
    end,
    confirm_lapsed = function()
        return label("MAIL_COLLECT_RUN_CONFIRM_LAPSED",
            "the game asked about that mail and nothing followed; press again to go on.")
    end,
    player_stopped = function()
        return label("MAIL_COLLECT_RUN_PLAYER_STOPPED", "you stopped it; press again to go on.")
    end,
    no_answer = function()
        return label("MAIL_COLLECT_RUN_NO_ANSWER",
            "the mailbox never said what became of that mail; look at it, then press again.")
    end,
    open_all = function()
        return label("MAIL_COLLECT_RUN_OPEN_ALL",
            "Open All, the game's own button, took over; it collects the rest.")
    end,
    unknown = function() return BBB:MailCollectOutcomeText("unknown") end,
}

--- The sentence a stopped run ends on: its own word's, else the refusal's. Nil outside
--- both sets.
function BBB:MailCollectRunStopText(reason)
    local entry = type(reason) == "string" and RUN_TEXT[reason] or nil
    if entry then return entry() end
    return self:MailCollectRefusalText(reason)
end

local function runLive()
    return collectRun ~= nil
        and (collectRun.status == "running" or collectRun.status == "stopping")
end

local function runSnapshot()
    local run = collectRun
    if run == nil then return nil end
    local diff = run.diff
    return {
        status = run.status, reason = run.reason, planned = run.planned, taken = run.taken,
        calls = run.calls, single = run.single == true,
        diff = diff and { field = diff.field, was = diff.was, now = diff.now } or nil,
        sentence = run.reason and BBB:MailCollectRunStopText(run.reason) or nil,
    }
end

local function tell(callback, ...)
    if callable(callback) then pcall(callback, ...) end
end

-- What a press takes from `rows`, in inbox order: every mail with something to hand
-- over, no charge and no Game Master behind it, and while the bags have no free slot
-- (`full`) only those holding no item. Also how many wait for that room, how many carry a
-- charge, and how many a Game Master sent.
local function runPlan(rows, full)
    local plan, waiting, cod, gm, refused = {}, 0, 0, 0, 0
    for _, row in ipairs(rows) do
        if row.cod then
            cod = cod + 1
        elseif row.isGM then
            gm = gm + 1
        elseif Lane.refused[row.identity] then
            refused = refused + 1
        elseif not emptied(row) then
            if row.attachments > 0 and full then
                waiting = waiting + 1
            else
                plan[#plan + 1] = row
            end
        end
    end
    return plan, waiting, cod, gm, refused
end

--- The Collect all rule over `BBB:MailCollectRows()`'s rows, for the surface to count and
--- bind its press with: `ids` of the mails a press takes, in inbox order, with the bags
--- full (`full`) only those with no item; `room`, `cod`, `gm` and `refused` count the mails
--- it leaves (for the room, their charge, the Game Master who sent them, or an item the
--- game refused this visit). The press still carries the ids it counted, and a run refuses
--- an inbox that moved since.
function BBB:MailCollectRunPlan(rows, full)
    local plan, waiting, cod, gm, refused =
        runPlan(type(rows) == "table" and rows or {}, full == true)
    local ids = {}
    for i, row in ipairs(plan) do ids[i] = row.id end
    return { ids = ids, room = waiting, cod = cod, gm = gm, refused = refused }
end

-- The facts a step is confirmed against: what the press read, or what the run's own
-- last partial take left.
local function factsOf(row)
    return { sender = row.sender, subject = row.subject, moneyCopper = row.moneyCopper,
        codCopper = row.codCopper, attachments = row.attachments }
end

local function settleRun(status, reason, diff)
    local run = collectRun
    run.status, run.reason, run.diff, run.current = status, reason, diff, nil
    run.flagToken = nil
    Lane.note("stop", status, reason)
    tell(run.onEnd, runSnapshot())
end

-- From `endWalk`: the walk is over, so the run is. `exhausted`: it emptied on its own
-- settle with nothing in flight.
closeRun = function(exhausted)
    if not runLive() then return end
    if exhausted then return settleRun("done") end
    settleRun("stopped", collectRun.endWord or "mailbox_closed")
end

-- From the run itself: it ends, and the mails a Collect all did not reach leave the walk.
-- A one-mail run leaves the rest of the walk standing: its own mail was retired by the
-- settle that took it, or stays armed for the press after a stop, as an arm does.
local function finishRun(status, reason, diff)
    if not runLive() then return false end
    local run = collectRun
    settleRun(status, reason, diff)
    if collectPending == nil and (run.single ~= true or #collectArmed == 0) then endWalk() end
    return true
end

-- Whether the game's own Open All is taking right now, as Mail.lua observes it.
Lane.openAllRunning = function()
    if not callable(BBB.MailOpenAllState) then return false end
    local ok, state = pcall(BBB.MailOpenAllState, BBB)
    return ok and type(state) == "table" and state.active == true
end

-- Take the next mail the press counted, or end the run where none can go. Answers the
-- commit's own answer, or nil where nothing was asked of the client.
local function issueStep(self)
    local run = collectRun
    local perMail = math.max(1, math.floor(tonumber(BBB.MAIL_COLLECT_MAX_ATTACHMENTS) or 16)) + 1
    if run.calls >= run.planned * perMail then
        finishRun("stopped", "row_cap")
        return nil
    end
    local rowOf = assign(collectArmed, enumerate())
    local free = freeBagSlots()
    local pick, waits = nil, false
    for _, step in ipairs(run.order) do
        if not step.done then
            local row = rowOf[step.entry]
            if row == nil then
                -- Left the inbox some other way: nothing for the run to take.
                step.done = true
            elseif row.attachments > 0 and free ~= nil and free <= 0 then
                waits = true
            else
                pick = step
                break
            end
        end
    end
    if pick == nil then
        if waits then
            finishRun("stopped", "inventory_full")
        else
            finishRun("done")
        end
        return nil
    end
    -- The game's own Open All is taking from the same inbox: never a second walker.
    if Lane.openAllRunning() then
        finishRun("stopped", "open_all")
        return nil
    end
    -- The mailbox has said the last take settled, but the client's own flag says a
    -- command is still with the server: wait for the flag, never decide on it.
    if commandPending() == true then return Lane.waitForFlag(self, run) end
    run.flagWaits, run.flagWaitFrom = 0, nil
    run.issuing = true
    pick.outcome = nil
    -- The step is the run's current one from the call on: a report fired inside the call
    -- itself settles it, and the settle counts only the current step's mail.
    run.current = pick
    local ok, answer = pcall(collectCommit, self,
        { entry = pick.entry, confirm = pick.facts, step = pick })
    run.issuing = false
    if not ok or type(answer) ~= "table" then answer = collectResult(pick.entry,
        collectRefuse("client_refused")) end
    if answer.ok ~= true then
        local refusal = type(answer.refusal) == "table" and answer.refusal or {}
        local diff = refusal.field ~= nil
            and { field = refusal.field, was = refusal.was, now = refusal.now } or nil
        finishRun("stopped", refusal.reason or "client_refused", diff)
        return answer
    end
    run.calls = run.calls + 1
    tell(run.onStep, runSnapshot())
    return answer
end

-- The wait for the client's command flag after a settle the mailbox reported, at
-- Blizzard's own pace and bounded by the observation window; past it the run stops with
-- the client's silence named. A client with no timer gets the plain refusal.
Lane.waitForFlag = function(self, run)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then
        finishRun("stopped", "take_in_flight")
        return nil
    end
    local pace = math.max(0.05, tonumber(BBB.MAIL_COLLECT_FLAG_WAIT_SECONDS) or 0.15)
    local window = math.max(pace, tonumber(BBB.MAIL_COLLECT_OBSERVE_SECONDS) or 10)
    -- The window is measured on the frame clock where the client has one (a timer can
    -- fire late), else counted in paces.
    local now = frameClock()
    local waited = (run.flagWaits or 0) + 1
    if now ~= nil and run.flagWaitFrom == nil then run.flagWaitFrom = now end
    local over = (now ~= nil and run.flagWaitFrom ~= nil and now - run.flagWaitFrom > window)
        or (now == nil and waited > math.ceil(window / pace))
    if over then
        finishRun("stopped", "no_answer")
        return nil
    end
    run.flagWaits = waited
    local token = {}
    run.flagToken = token
    local armed = pcall(timer.After, pace, function()
        if collectRun ~= run or run.flagToken ~= token or not runLive() then return end
        run.flagToken = nil
        if run.current ~= nil or collectPending ~= nil or run.issuing then return end
        issueStep(self)
    end)
    if not armed then finishRun("stopped", "take_in_flight") end
    return nil
end

-- What the settle of a step's own take says of the run: nil where it goes on, else the
-- word it stops on. A take the client never answered about stops the run on the dialog's
-- silence where the take-money dialog had asked, else on the mailbox's.
local function stepStop(step)
    local outcome = step.outcome
    if outcome == "taken" or outcome == "partial" then return nil end
    if outcome == "failed" then return step.refusal or "client_refused" end
    if outcome == "unknown" then return step.asked and "confirm_lapsed" or "no_answer" end
    return "unknown"
end

-- The settle of the run's take, read off that take's own outcome, then the next take.
-- Reached from `heardCollect` alone.
advanceRun = function(self)
    local run = collectRun
    if not runLive() or run.issuing or run.current == nil or collectPending ~= nil then
        return
    end
    local step = run.current
    run.current = nil
    local stop = stepStop(step)
    if stop ~= nil then
        -- The stand-down (the player's Stop, or the game's Open All) names the end,
        -- whatever the last take's silence said.
        if run.status == "stopping" and (stop == "no_answer" or stop == "confirm_lapsed") then
            stop = run.endWord or "player_stopped"
        end
        finishRun("stopped", stop)
        return
    end
    if step.outcome == "partial" then
        -- Its own take emptied part of it: the rest is confirmed against what is left.
        step.facts = factsOf(step.entry)
    end
    tell(run.onStep, runSnapshot())
    if run.status == "stopping" then
        finishRun("stopped", run.endWord or "player_stopped")
        return
    end
    issueStep(self)
    -- A take whose report came inside its own call has settled already: on to the next.
    if runLive() and run.current ~= nil and collectPending == nil and run.current.outcome ~= nil then
        return advanceRun(self)
    end
end

-- A press refused before its run began: no `run`, so a surface never reads the last
-- run's ending as this press's.
local function runRefusal(reason, extra)
    return { ok = false, refusal = collectRefuse(reason, extra) }
end

-- The one-mail run's plan: the confirmation's own mail, re-derived in the list as it
-- stands now and re-validated in full against what the player read (`takeStop`, the
-- charge first), with the one-press gates a payment carries. A mail the walk does not
-- hold joins it here, inside the press, and leaves it again where the press refuses
-- before its call. Answers the run's order, or nil with the refusal record.
Lane.singlePlan = function(self, prepared, rows)
    if type(prepared) ~= "table" or type(prepared.entry) ~= "table"
        or type(prepared.confirm) ~= "table" then
        return nil, runRefusal("validation_failed")
    end
    local entry = prepared.entry
    local armed = false
    for _, held in ipairs(collectArmed) do
        if held == entry then armed = true break end
    end
    local fresh = not armed and prepared.armsOnPress == true
    if not armed and not fresh then return nil, runRefusal("no_such_mail") end
    local walk = collectArmed
    if fresh then
        walk = {}
        for i, held in ipairs(collectArmed) do walk[i] = held end
        walk[#walk + 1] = entry
    end
    local placed, changedSeat = assign(walk, rows)
    local live = placed[entry]
    if not live then
        if armed then
            retireEntry(entry)
            if #collectArmed == 0 then endWalk() end
        end
        return nil, runRefusal("no_such_mail")
    end
    local stop = takeStop(entry, live, changedSeat[entry], prepared.confirm)
    if stop then return nil, { ok = false, refusal = stop } end
    if emptied(live) then return nil, runRefusal("validation_failed") end
    if live.cod and evidenceFull(self) then return nil, runRefusal("evidence_full") end
    if live.cod and cannotPay(live.codCopper) then return nil, runRefusal("cod_unaffordable") end
    local free = freeBagSlots()
    if live.attachments > 0 and free ~= nil and free <= 0 then
        return nil, runRefusal("inventory_full")
    end
    if fresh then
        -- The press's own mail joins the walk here, and the record is spent: a second
        -- click on it finds the walk's entry, or none once the take settled, and never
        -- arms again. A press-armed walk holds the capture suppression for the visit.
        collectArmed[#collectArmed + 1] = entry
        prepared.armsOnPress = nil
        collectHold = true
    end
    return { { entry = entry, facts = prepared.confirm, fresh = fresh } }, nil
end

-- The one path that begins a run, reached only from a real press. `context.ids` is
-- what a Collect all press counted, in inbox order, and a press over an inbox that has
-- moved since takes nothing; `context.single` is a Collect next press's prepared
-- confirmation, a run of that one mail.
local function startRun(self, context)
    if runLive() then return runRefusal("take_in_flight") end
    if collectDisabled() then return runRefusal("adapter_disabled") end
    if inCombat("closed") then return runRefusal("in_combat") end
    if not mailFrameOpen() then return runRefusal("mailbox_closed") end
    if not collectCapable() then return runRefusal("adapter_unsupported") end
    catchUp()
    if collectPending ~= nil or commandPending() == true then
        return runRefusal("take_in_flight")
    end
    local rows = enumerate()
    if context.single ~= nil then
        local order, refused = Lane.singlePlan(self, context.single, rows)
        if order == nil then return refused end
        collectRun = {
            status = "running", order = order, planned = 1, taken = 0, calls = 0,
            single = true, onStep = context.onStep, onEnd = context.onEnd,
        }
        raiseBatch()
        startListening()
        collectState = "armed"
        local answer = issueStep(self)
        if type(answer) ~= "table" then return { ok = false, run = runSnapshot() } end
        if answer.ok ~= true and order[1].fresh then
            -- The call never ran: the mail leaves the walk it joined for it.
            retireEntry(order[1].entry)
            if #collectArmed == 0 then endWalk() end
        end
        if answer.ok == true and collectPending == nil then advanceRun(self) end
        answer.run = runSnapshot()
        return answer
    end
    local free = freeBagSlots()
    local plan, waiting = runPlan(rows, free ~= nil and free <= 0)
    local read = context.ids
    local same = #plan == #read
    for i = 1, same and #plan or 0 do
        if plan[i].id ~= read[i] then same = false break end
    end
    if not same then
        return runRefusal("revalidation_diff", { field = "mails", was = #read, now = #plan })
    end
    if #plan == 0 then
        return runRefusal(waiting > 0 and "inventory_full" or "validation_failed")
    end
    -- The counted mails join the walk, each the exact entry every step is found by.
    local rowOf, changedSeat = assign(collectArmed, rows)
    local heldBy = {}
    for entry, row in pairs(rowOf) do heldBy[row] = entry end
    local order = {}
    for _, row in ipairs(plan) do
        local entry = heldBy[row]
        if entry == nil then
            entry = entryFor(row)
            collectArmed[#collectArmed + 1] = entry
        elseif changedSeat[entry] then
            rebase(entry, row)
        end
        order[#order + 1] = { entry = entry, facts = factsOf(row) }
    end
    collectRun = {
        status = "running", order = order, planned = #order, taken = 0, calls = 0,
        onStep = context.onStep, onEnd = context.onEnd,
    }
    raiseBatch()
    startListening()
    collectState = "armed"
    local answer = issueStep(self)
    if type(answer) ~= "table" then return { ok = false, run = runSnapshot() } end
    if answer.ok == true and collectPending == nil then advanceRun(self) end
    answer.run = runSnapshot()
    return answer
end
Lane.startRun = startRun

--- Bind the Collect all press. The surface owns its look; this file what its click
--- DOES: take the first mail inside the click, then each next one on the last one's
--- settle. `context.ids` is the ids of the mails the press counted, in inbox order
--- (`BBB:MailCollectRunPlan`'s `ids` over `BBB:MailCollectRows()`).
--- `context.onResult(answer)` hears the click's own answer, `context.onStep(state)` each
--- take issued and settled, and `context.onEnd(state)` the run's end.
function BBB:MailCollectRunBindCommit(button, context)
    ensureRegistered(self)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" or type(context.ids) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = startRun(BBB, context)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

--- The run, as it stands: nil before the first, then `status` ("running", "stopping",
--- "done", "stopped"), `planned` (the mails the press counted), `taken`, and a stop's
--- `reason`, `sentence` and `diff`. A fresh table.
function BBB:MailCollectRunState()
    ensureRegistered(self)
    return runSnapshot()
end

-- A running run stands down and ends on `word`: a take already with the server still
-- lands and is counted; nothing after it is asked for.
Lane.standDown = function(word)
    if not runLive() or collectRun.status ~= "running" then return false end
    collectRun.endWord = word
    -- A take the client says it is done with is settled here; the run's listener may
    -- never hear of it again.
    if collectPending ~= nil and commandPending() == false then observe(false) end
    if collectPending == nil then
        finishRun("stopped", word)
        return true
    end
    collectRun.status = "stopping"
    return true
end

--- The player's own Stop. A take already with the server still lands and is counted;
--- nothing after it is asked for. Answers whether there was a run to stop.
function BBB:MailCollectRunStop()
    ensureRegistered(self)
    return Lane.standDown("player_stopped")
end

--- The game's own Open All began (Mail.lua's observer): two walkers on one inbox would
--- take the same letter, so a running run stands down as at the player's Stop and ends
--- `open_all`. Answers whether there was a run to end.
function BBB:MailCollectRunOpenAllBegan()
    ensureRegistered(self)
    return Lane.standDown("open_all")
end

--- A read-only view of the collection lane, for the surface and the harness. Fresh
--- tables only.
function BBB:MailCollectState()
    ensureRegistered(self)
    local listeners = {}
    if type(collectListeners) == "table" then
        for event, value in pairs(collectListeners) do listeners[event] = value end
    end
    -- Through the collector's PEEK, never its gate: this is a view the Mail pane
    -- repaints from on every inbox update, and the gate's store walk creates the
    -- receipt store — bookkeeping in the account file of an install that recorded
    -- nothing (A6-17). The COD arm's `evidenceFull` keeps the gate, because that
    -- path is about to write the rows the store is for.
    local capacity = nil
    if callable(self.WorkflowReceiptCapacityPeek) then
        local ok, held = pcall(self.WorkflowReceiptCapacityPeek, self)
        if ok and type(held) == "table" then capacity = held.full == true end
    end
    local free = freeBagSlots()
    return {
        registered = callable(self.ActionAdapter)
            and self:ActionAdapter("mail") ~= nil or false,
        state = collectState,
        armedRows = #collectArmed,
        batch = collectBatch,
        -- A take this lane issued that the client has not answered yet, and whether the
        -- game's take-money dialog holds it: the player is answering the game.
        inFlight = collectPending ~= nil,
        held = collectTakeHeld(),
        -- The client's own predicate, which paces the next press as well.
        commandPending = commandPending() == true,
        takes = collectTakes,
        calls = collectCalls,
        invoicePasses = collectSweeps,
        listeners = listeners,
        evidenceFull = capacity,
        outcome = collectLast and collectLast.outcome or nil,
        lastRefusal = collectRefusal and collectRefusal.reason or nil,
        -- A switch stands the lane down: every arm and take refuses `adapter_disabled`.
        switchedOff = collectDisabled(),
        -- No empty bag slot by the client's own count, the take's `inventory_full`: a
        -- surface offers the gold-only mails first. False where the client will not say.
        bagsFull = free ~= nil and free <= 0,
        maxRows = math.floor(tonumber(BBB.MAIL_COLLECT_MAX_ROWS) or 100),
        maxAttachments = math.floor(tonumber(BBB.MAIL_COLLECT_MAX_ATTACHMENTS) or 16),
    }
end
