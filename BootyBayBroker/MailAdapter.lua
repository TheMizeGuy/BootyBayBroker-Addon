-- MailAdapter.lua — the mail family's SEND lane: the recipient rule, the COD
-- clear, the attachment staging protocol, the one `SendMail` attempt, and the
-- observation window that decides what actually happened.
--
-- WHAT THIS FILE IS. Everything between "the player clicked Send" and the one
-- protected call that posts a mail, plus the guided-manual arm the client is
-- expected to force. The inbox COLLECTION lane is the other half of this file (from
-- its own banner below); the invoice reader is `Mail.lua`'s and is not here at all.
--
-- ── FOUR PROPERTIES THIS FILE EXISTS FOR ───────────────────────────────────
--
--   1. THE RECIPIENT IS NEVER COMPOSED, COMPLETED OR CORRECTED. The plan's
--      `recipient` is authoritative and no autocomplete, fuzzy match or last-used
--      memory touches it. `registryVerified` is RE-DERIVED here against
--      `db.global.characters` and never trusted from the chunk: the chunk lives in
--      a file a local process can rewrite (workflow-plans-design section 3.2), and
--      a boolean in a rewritable file is not evidence about who the player is. An
--      unverified recipient — and `recipientAssumed` is treated as unverified,
--      because for an assumed recipient the compiled realm/faction/version triple
--      is the SENDING character's own and the comparison compares a value against
--      a copy of itself — refuses to stage until the player types the name into
--      this addon's own allowlist. A permanent transfer of up to twelve stacks to
--      an arbitrary named character is the largest irreversible action in the
--      domain, and it is gated the same way a container move is.
--
--   2. ONE CONFIRMATION, AT MOST ONE `SendMail` ATTEMPT — and the guided-manual
--      send is the EXPECTED outcome, not the fallback. The capability matrix makes
--      `SendMail` `#noscript` and `#protected` since 9.1.5 with its hardware-event
--      status unstated, and taint persists for the session, so a call from our own
--      OnClick is refused on the clients that enforce it. A refusal therefore
--      leaves the attachments staged and verified, tells the player to click
--      Blizzard's own Send, and keeps the observation and the receipts UNCHANGED.
--      The family is NOT marked unsupported for that: `unsupported` is reserved
--      for a client whose STAGING cannot be verified, which is the only state in
--      which this adapter cannot say what the player is about to send.
--
--   3. THE WHOLE STAGED SET IS RE-READ BEFORE THE SEND. A per-slot check can
--      silently unstage attachment k while verifying k+1, and the player would
--      confirm a mail whose contents nothing ever inspected as a set. So every
--      slot `1..cap` is re-read and compared against the task's `items[]` as a
--      whole — by item, by VARIANT (each slot's own `GetSendMailItemLink`, a slot
--      whose link cannot be read matching nothing) and by count, on the path that
--      staged the set and on the one where the player already had — and the
--      recipient, the COD and the attached money are re-read from the resident
--      plan immediately before the call (spec section 9.3 gate 7).
--
--   4. COD IS CLEARED, PROVEN, AND NEVER SET. `SetSendMailCOD(0)` and
--      `SetSendMailMoney(0)` are pcall'd before staging and re-asserted
--      immediately before the send; either being absent or refused refuses the
--      whole send, because this adapter never sends into a frame whose money state
--      it could not establish. The wire pins both money fields to zero in v1, so a
--      block carrying a non-zero one is refused rather than sent with the figure
--      dropped.
--
-- THE CONFIRMATION EVENT HAS TWO CANDIDATE NAMES and the capability matrix does
-- not agree with itself about which: its mail-take section lists `MAIL_SUCCESS`
-- and its send section `MAIL_SEND_SUCCESS`. `RegisterEvent` RAISES on an event the
-- client does not publish, so both are registered SEPARATELY and pcall'd, and on
-- the ADAPTER-DRIVEN send — our own `SendMail` call, the one mail command in flight
-- — either one confirms, so a client publishing only one still emits this domain's
-- ledger evidence. Picking one name would have cost every send its confirmation on
-- the other client — every send timing out at `unknown`, and `mail_sent_observed`
-- never emitted at all.
--
-- A GUIDED hand-off is held to more, because it waits on the player: whatever mail
-- command they make at the box meanwhile reaches the same listener, and the matrix
-- records `MAIL_SUCCESS` and `MAIL_FAILED` as what a TAKE reports (section 6.3, from
-- API_TakeInboxItem) and `MAIL_SEND_SUCCESS` and `MAIL_FAILED` as a SEND's (section
-- 6.5, from API_SendMail). So a hand-off settles `confirmed` only on
-- `MAIL_SEND_SUCCESS`, after the player's own press of Blizzard's Send was seen with
-- the task's recipient in it, the verified set in the frame (read at the press, or
-- from the hand-off's last reading where the frame is already empty) and no charge
-- or gold on the mail, and with the staged set gone from the frame; it settles
-- `failed` only on a send that press put in flight; and it has a deadline that
-- closes it at `unknown`, never at a claim (`guidedAnswer`, below).
--
-- LISTENERS LIVE ON A PRIVATE UNNAMED FRAME, never on the shared fan-out: AceEvent
-- binds ONE callback per (addon, event) and `Mail.lua` already owns the inbox
-- events, so a bare registration here would silently replace the shipped mail-gold
-- capture. `AHBuy.lua` sets the same precedent for the same reason.
--
-- NOTHING HERE ACTS ON ITS OWN. `commit` is reachable from a real `OnClick` and
-- from nowhere else, it issues no search of any kind (this lane spends none of the
-- cross-cutting targeted-search budget), and the only timer it arms decides what to
-- RECORD when the observation window closes — never what to do next.

local _, BBB = ...

local label = BBB.LocaleLabel

-- Forward declaration, because every public entry point below calls it and the
-- registration itself has to sit under the functions it registers. Declared LOCAL
-- rather than left to resolve at call time: an implicit global would leak out of
-- this file, and `run.lua`'s leak net is what would find it.
local ensureRegistered

-- Whether the COLLECTION half has a take with the server. Declared here because the
-- send half's observer, above that half, has to ask: the generic mail results it
-- listens for belong to that take while it stands.
local collectTakeInFlight

-- Whether that half has just settled its take on the very MAIL_FAILED being
-- dispatched now — its listener can hear the event first and clear the take before
-- the send's listener reads it — and the client's own "a mail command is with the
-- server" predicate. Both are the collection half's, declared here for the same
-- reason.
local collectClaimedFailure
local commandPending

-- The client's frame clock (`GetTime`), or nil: every listener of one event dispatch,
-- and a script hook running inside the same click, reads the same value.
local frameClock

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Each is `X or default` so a test can pin it and a build that loads this file
-- twice keeps the first value (Constants.lua's stored-number rule).

-- How long the outcome window stays open after the send. The same 10 s every other
-- action lane uses: shorter reads a slow server as silence, longer attributes the
-- player's NEXT mail to this one.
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

-- How many MARKETS the allowlist holds. The bound above is per market, and nothing
-- bounded the markets: every realm-faction a player ever typed a name on kept its
-- table. A market enters only when the player, standing in it, types a name, so the
-- real count is the handful of realm-factions an account mails guild alts from, and
-- twenty is well past that while holding the store to 20 x 24 names. Past it a name
-- on a NEW market is refused with a sentence, and nothing is dropped: every name on
-- the list is one the player typed, and what the player wrote is never evicted
-- (owner 2026-09-25, the local-first overhaul's "Still binding" rule). Emptying a
-- market's names frees its slot.
BBB.MAIL_ALLOWED_RECIPIENT_MARKETS_MAX = BBB.MAIL_ALLOWED_RECIPIENT_MARKETS_MAX or 20

-- The two bounds on the whole-stack combination search (`exactStacks` below). The
-- stack bound is twice the wire's attachment ceiling, so a combination the mailbox
-- could actually carry is inside it; the partial-total bound is what keeps a bag
-- full of small stacks from turning a repaint into a knapsack solve. Running out of
-- either abandons the search and lands on the refusal a first-fit miss always gave.
BBB.MAIL_STACK_SEARCH_STACKS = BBB.MAIL_STACK_SEARCH_STACKS or 24
BBB.MAIL_STACK_SEARCH_SUMS = BBB.MAIL_STACK_SEARCH_SUMS or 512

-- The longest recipient the wire can carry. `mail.recipient` is SafeText <= 128
-- UTF-16 UNITS, and this is that ceiling in the only currency a Lua 5.1 client can
-- count without an encoder: 128 x 4 = 512 BYTES. Four per unit is the repo's
-- standing conversion (Professions.lua's MAX_CHARACTER_BYTES is 64 units x 4, the
-- plan choke's `title` is 120 x 4) and it is deliberately loose in one direction
-- only — no UTF-16 unit costs more than three UTF-8 bytes, so every in-contract
-- spelling is admitted, while a narrow one can run past the unit count before the
-- byte count refuses it. The wire never carries such a value; the bound is the
-- backstop, not the contract.
--
-- MOVES WITH Bridge.lua's `mail.recipient` plan-field bound, which states the same
-- 512 and the same derivation: a field the plan choke admits and the adapter then
-- refuses on length is a task that arms and cannot be addressed.
local MAX_RECIPIENT_BYTES = 512

-- The call name the pending-action token carries, so an `ADDON_ACTION_*` refusal
-- can be attributed to THIS call rather than to whichever lane happened to be open.
local SEND_CALL = "SendMail"
local PICKUP_CALL = "PickupContainerItem"

-- Both spellings of the confirmation, registered separately and pcall'd. Order is
-- the send section's first, so a client publishing both is listened to on the name
-- its own documentation gives the send.
local SEND_SUCCESS_EVENTS = { "MAIL_SEND_SUCCESS", "MAIL_SUCCESS" }
local SEND_FAILED_EVENT = "MAIL_FAILED"

-- The client's "the outgoing mail changed" (matrix section 6.5 lists it beside the
-- send's two results, unverified [H]): Blizzard's own send frame redraws its
-- attachment slots on it. A guided hand-off reads the frame again on each one until
-- the player presses Send, so what left can be judged even where the frame is
-- already empty at the press. Registered pcall'd like the rest; a client that does
-- not publish it leaves the hand-off with the reading the press itself can take.
local SEND_INFO_EVENT = "MAIL_SEND_INFO_UPDATE"

-- The two edges that END an observation window without answering it. They matter
-- most on the guided-manual arm, whose own deadline is long because the player is
-- being asked to press Blizzard's own Send: walking away from the mailbox ends it
-- sooner, and the window closes at `unknown` rather than at a claim.
local SEND_ABORT_EVENTS = { "MAIL_CLOSED", "PLAYER_ENTERING_WORLD" }

-- THE SECURE TRANSFER STEP (Blizzard_SecureTransferUI, and the SecureTransfer
-- documentation on every branch). A mail carrying items or money to a "stranger"
-- does not leave on SendMail: the client fires the CONFIRM event, Blizzard's own
-- dialog asks the player — its Accept disabled for three seconds — and only that
-- Accept sends the mail; a decline fires the CANCEL event. So the confirm event
-- PAUSES the deadline (a slow accept is not silence) and the cancel event settles
-- the window at `cancelled`, the player's own answer. Nothing here answers that
-- dialog; the player does.
local SECURE_CONFIRM_EVENT = "SECURE_TRANSFER_CONFIRM_SEND_MAIL"
local SECURE_CANCEL_EVENT = "SECURE_TRANSFER_CANCEL"

-- The bags a mail stages out of. The bank is not one of them: a mailbox reaches the
-- carried bags and nothing else. Derived from `Containers.lua`'s own bounds, the way
-- the sibling adapters derive theirs, rather than a fixed 0 to 5: container 5 is the
-- reagent bag where a client has one (Retail, Forever) and the FIRST BANK BAG on the
-- legacy layout (Vanilla, TBC, Mists), so a fixed walk staged a mail out of a bank
-- bag whenever the bank stood open beside the mailbox, and the pickup was refused.
local function carriedBags()
    local containers = BBB.Containers
    local bags = { 0 }
    local count = containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    for i = 1, count do bags[#bags + 1] = i end
    if containers.hasReagentBag() then
        -- THE TYPE at both depths: `Enum` is an ordinary global any addon can assign
        -- (Containers.lua's bankWalk states the rule); an absent one takes the slot
        -- after the last bag, as VendorAdapter.lua's walk does.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table"
            and containers.containerIndex(bagIndex.ReagentBag)
        bags[#bags + 1] = published or (count + 1)
    end
    return bags
end

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Published as ARRAYS because the surfaces iterate them (the rule every other
-- vocabulary in this program follows). A word outside this set is a sentence no
-- surface has, and one that reached the wire without a mapping below is a refusal
-- the site would store as nothing at all.

BBB.MAIL_SEND_REFUSALS = {
    -- The three switches and the client's own shape.
    "adapter_disabled", "adapter_unsupported", "mailbox_closed", "in_combat",
    -- The task, as this build reads it, and the player's own skip list.
    "validation_failed", "plan_stale", "wrong_character", "money_unsupported",
    "attachments_over_cap", "item_ignored",
    -- The recipient rule (item 1 above).
    "recipient_incompatible", "recipient_unverified",
    -- The frame's money state (item 4 above).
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

-- The wire word each refusal is REPORTED as, on the `tasks` lane's closed
-- `task_blocked` vocabulary. Declared as data rather than resolved at each emission
-- site because the vocabulary is closed and this addon does not own it: a token the
-- receipt lane cannot store is a refusal the site never sees, and the suite holds
-- every value here to membership in `BBB.WORKFLOW_RECEIPT_REASON_CODES.task_blocked`
-- in both directions.
--
-- FOUR ROWS ARE NOT THE IDENTITY MAP, and each is a deliberate reading of a word
-- the shipped vocabulary does not carry:
--   * `item_ignored` -> `locally_ignored`. The player put an item this mail carries
--     on their own "skip always" list, which is the word's exact meaning; the
--     sibling families refuse the same fact under the wire word itself.
--   * `recipient_incompatible` -> `plan_inconsistent`. The plan asked this
--     character to mail a realm, faction or game version it cannot reach, which is
--     a compiled plan that does not fit the client it arrived on.
--   * `recipient_unverified` -> `locally_ignored`. The refusal is a PLAYER-owned
--     local suppression the player lifts by typing the name in, exactly the
--     distinction that word was minted for; it is not a server protection and not a
--     plan defect.
--   * `send_in_flight` -> `throttled`. One mail is in flight at a time, and the
--     second click is refused locally rather than lost inside the client.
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
        return label("MAIL_SEND_BLOCK_ADAPTER_DISABLED", "sending mail is switched off")
    end,
    adapter_unsupported = function()
        return label("MAIL_SEND_BLOCK_ADAPTER_UNSUPPORTED",
            "the game does not let this addon send mail")
    end,
    mailbox_closed = function()
        return label("MAIL_SEND_BLOCK_MAILBOX_CLOSED", "open a mailbox first")
    end,
    in_combat = function()
        return label("MAIL_SEND_BLOCK_IN_COMBAT", "not while you are in combat")
    end,
    validation_failed = function()
        return label("MAIL_SEND_BLOCK_VALIDATION_FAILED", "this task is not sendable")
    end,
    plan_stale = function()
        return label("MAIL_SEND_BLOCK_PLAN_STALE", "your task list is out of date; reload once the desktop app has fetched a new one")
    end,
    wrong_character = function()
        return label("MAIL_SEND_BLOCK_WRONG_CHARACTER",
            "this mail was selected for another character")
    end,
    money_unsupported = function()
        return label("MAIL_SEND_BLOCK_MONEY_UNSUPPORTED",
            "the addon never sends gold or takes payment on delivery; send this one from the mailbox yourself")
    end,
    attachments_over_cap = function()
        return label("MAIL_SEND_BLOCK_ATTACHMENTS_OVER_CAP",
            "this mail needs more attachment slots than the mailbox has")
    end,
    item_ignored = function()
        return label("MAIL_SEND_BLOCK_ITEM_IGNORED",
            "you asked to skip an item in this mail always; nothing will be sent")
    end,
    recipient_incompatible = function()
        return label("MAIL_SEND_BLOCK_RECIPIENT_INCOMPATIBLE",
            "you cannot mail that character from here")
    end,
    recipient_unverified = function()
        return label("MAIL_SEND_BLOCK_RECIPIENT_UNVERIFIED",
            "this addon has never seen that character; allow the name with /bbb logistics allow <name>")
    end,
    cod_not_clearable = function()
        return label("MAIL_SEND_BLOCK_COD_NOT_CLEARABLE",
            "the game would not clear the mail's payment fields")
    end,
    item_absent = function()
        return label("MAIL_SEND_BLOCK_ITEM_ABSENT", "that item is not in your bags")
    end,
    qty_short = function()
        return label("MAIL_SEND_BLOCK_QTY_SHORT", "your bags hold fewer than this mail needs")
    end,
    stack_unsplit = function()
        return label("MAIL_SEND_BLOCK_STACK_UNSPLIT",
            "split a stack to that exact amount and try again")
    end,
    variant_mismatch = function()
        return label("MAIL_SEND_BLOCK_VARIANT_MISMATCH",
            "the stack in that slot is a different version of the item")
    end,
    variant_unresolved = function()
        return label("MAIL_SEND_BLOCK_VARIANT_UNRESOLVED",
            "the game has not said yet which version of that item this is")
    end,
    cursor_stuck = function()
        return label("MAIL_SEND_BLOCK_CURSOR_STUCK",
            "your cursor was holding something; nothing was attached")
    end,
    staging_refused = function()
        return label("MAIL_SEND_BLOCK_STAGING_REFUSED",
            "the game will not let the addon attach items; drag them in yourself")
    end,
    staging_mismatch = function()
        return label("MAIL_SEND_BLOCK_STAGING_MISMATCH",
            "the mail is holding something else; nothing was sent")
    end,
    send_in_flight = function()
        return label("MAIL_SEND_BLOCK_SEND_IN_FLIGHT",
            "a mail is already on its way; wait for it to finish")
    end,
    revalidation_diff = function()
        return label("MAIL_SEND_BLOCK_REVALIDATION_DIFF",
            "this mail changed since you read it; nothing was sent")
    end,
    send_failed = function()
        return label("MAIL_SEND_BLOCK_SEND_FAILED", "the game refused this mail")
    end,
    client_refused = function()
        return label("MAIL_SEND_BLOCK_CLIENT_REFUSED", "the game refused this mail")
    end,
    action_blocked = function()
        return label("MAIL_SEND_BLOCK_ACTION_BLOCKED",
            "the game blocked this action; it may not be allowed here")
    end,
    action_forbidden = function()
        return label("MAIL_SEND_BLOCK_ACTION_FORBIDDEN",
            "the game refused this action for this addon")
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

--- The "try the button again" affordance's own sentence.
function BBB:MailSendTryAgainText()
    return label("MAIL_SEND_TRY_AGAIN", "Try sending again")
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

-- An ABSENT or raising predicate reads as IN COMBAT, the fail-closed half the
-- registry and every sibling adapter take: guessing "out of combat" would stage a
-- player's stacks, or empty a mail, on a client that may be mid-fight with nothing
-- to say the call was refused.
local function combatLocked()
    local fn = _G.InCombatLockdown
    if not callable(fn) then return true end
    local ok, value = pcall(fn)
    if not ok then return true end
    return value and true or false
end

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
-- TWO DIFFERENT FACTS, kept apart because collapsing them costs the lane its
-- fallback:
--
--   * `latched` means STAGING CANNOT BE VERIFIED on this client — no readable
--     `GetSendMailItem`. That is the one state in which this adapter cannot say
--     what the player is about to send, so the family switches itself off for the
--     session (spec section 9.4 item 4's honest boundary).
--   * `guided` means the client refused OUR `SendMail`, so the player clicks
--     Blizzard's own Send while this file stages, verifies, observes and records
--     exactly as before. It is persisted per flavor, with a "try again" affordance,
--     and it is NOT the registry's `player-executes` mechanism.
--
-- WHY NOT `DegradeActionMechanism`. The registry's `player-executes` means the
-- addon performs NO call for the family, and `ArmAction` refuses to arm one. For
-- mail that is false: the addon still ATTACHES the items, which is a different
-- protection class from the send and is frequently allowed where the send is not —
-- so marking the family `player-executes` would refuse the very click that stages
-- and observes, and the lane would lose its staging as well as its send. The
-- degradation therefore lives one level down, in this file, with the same shape the
-- ruling asks for: first refusal, persisted per client, one affordance to retry.

local latched = false

--- Whether staging verification is impossible on this client this session.
function BBB:MailSendLatched()
    return latched
end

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

--- Whether the try-again press has anything to offer right now. ONE HOME for the
--- rule rather than a condition each surface spells for itself: two surfaces
--- spelling it twice is how they come to disagree about when the press is there.
---
--- It is false on a LATCHED client, and that is the substantive half. Latched means
--- this lane cannot read what it would be sending at all, so the family is off
--- there — and a press whose whole subject is which call performs the SEND cannot
--- answer a client that will not show the addon the attachments. The persisted
--- guided mode is the one state a retry can move, so it is the one state that
--- offers one.
function BBB:MailSendTryAgainOffered()
    if latched then return false end
    return self:MailSendMode() == "guided_manual"
end

-- `Name-Realm` or a bare `Name`. Split on the FIRST hyphen: a realm name can carry
-- one ("Bloodsail-Buccaneers", "Azjol-Nerub") and a character name cannot.
--
-- The pattern this replaced said exactly that and did the opposite: its lazy first
-- capture plus a hyphen-free second one anchored the split to the LAST hyphen, so
-- "Averys-Bloodsail-Buccaneers" resolved to the name "Averys-Bloodsail" on the
-- realm "Buccaneers". Every comparison downstream then failed on a name no capture
-- ever wrote and a realm no client ever spelled: `registryVerified` missed the
-- account's own alt, the realm half matched neither spelling of the sender's
-- realm, and the verdict degraded to `incompatible` or `unverified` on every
-- hyphenated realm.
--
-- Both captures are `+` rather than `-`, so a leading or trailing hyphen still
-- falls through to the bare-name reading exactly as it did before.
local function splitRecipient(recipient)
    if type(recipient) ~= "string" or recipient == "" then return nil end
    if #recipient > MAX_RECIPIENT_BYTES then return nil end
    local name, realm = recipient:match("^([^%-]+)%-(.+)$")
    if name then return name, realm end
    return recipient, nil
end

-- ── The local recipient allowlist ───────────────────────────────────────────
--
-- The guild-alt case: a character that never ran this addon is a legitimate target,
-- and the only honest way to reach it is an explicit local opt-in the PLAYER types,
-- rather than a flag on a file a local process can rewrite.
--
-- Stored in `db.global` rather than in the profile because it is an account-wide
-- safety record and because a corrupt section heals to EMPTY there — which for an
-- allowlist is the fail-closed direction: the send refuses and the player re-adds
-- the name, instead of an unreadable byte being read as permission.

-- Which market the allowlist entry belongs to. A name allowed on one realm says
-- nothing about the same name on another, and mail does not cross realms.
--
-- THE MARKET KEY, NEVER THE DATA KEY. `BBB:GetMarketKey()` is `<Realm>-<Faction>`
-- on EVERY flavor; `GetRealmKey()` drops the faction suffix on a non-Classic client
-- because Retail's auction house is faction-blind and one price pool serves both
-- sides. MAIL IS NOT FACTION-BLIND: a Retail bucket keyed by realm alone let an
-- Alliance character's explicit opt-in whitelist that name for the Horde character
-- next door — the one thing this store exists to prevent, since an unrecoverable
-- delivery to a stranger is its whole failure mode. On the five Classic flavors the
-- two accessors answer the same string, so admitting the market key widens nothing
-- there and no stored bucket moves (the lane's first release is 0.27.0, so there is
-- no `<Realm>`-only bucket in the wild to migrate). It is also the same scope
-- `Logistics.lua`'s `ignoredScope` takes, for the same reason.
--
-- Answering nil where the key is unreadable is the FAIL-CLOSED direction for an
-- allowlist: `AllowMailRecipient` refuses with `no_scope` and the send refuses an
-- unregistered recipient, rather than an unscoped row being read as permission.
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

-- AN EARLIER BUILD'S STAMP. Earlier builds kept each market's last-write time
-- beside its names, under the INTEGER key 0, to evict the market written least
-- recently once the store held MAIL_ALLOWED_RECIPIENT_MARKETS_MAX of them. Nothing
-- evicts now (the bound below `AllowMailRecipient` refuses instead), so nothing
-- writes the stamp, but a market saved by one of those builds still carries it and
-- every reader of a market's table steps over it: the rendered list takes string
-- values only, the name check reads string keys only (`allowKey`), and the name count
-- and the "no names left" test skip the key. It was never read as permission, and
-- the desktop's parser (luaval.rs) admits the integer key, so a file carrying it
-- still reads whole.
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
        -- A market the store does not hold yet takes one of its market slots, and
        -- past the bound the write is REFUSED, as a full market's is: every name on
        -- the list is one the player typed, and a list they wrote is never emptied
        -- to make room for another (the local-first rule, owner 2026-09-25).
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

    -- A RESOLVED recipient is compared against this character's own realm, faction
    -- and game version, and v1 permits a same-realm-faction transfer only: connected
    -- realms and cross-faction mailability are unverified in the capability matrix,
    -- and the failure mode of getting it wrong is an unrecoverable delivery to a
    -- stranger.
    --
    -- An ASSUMED recipient skips the comparison entirely, and that is the point of
    -- item 1: the server could not resolve the name, so the compiled triple is the
    -- SENDING character's own and the comparison would compare a value against a
    -- copy of itself — passing for precisely the stranger the rule protects against.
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
    -- Staging VERIFICATION is the capability floor, not the send: a client with no
    -- readable attachment slots cannot say what the player is about to send, and
    -- that is the one state this lane refuses outright. The slot's LINK is half of
    -- that read: `GetSendMailItem` names an id and a count and no suffix, so without
    -- `GetSendMailItemLink` a staged random-suffix green of the wrong version reads
    -- exactly as the right one.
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

-- The container reads, in BOTH of the client's forms. The namespaced call and the
-- pre-10.0 global are two symbols, and a lane that mixed them would read one client
-- and refuse the other. Resolved at CALL time, because a client (and a test) can
-- move the namespace underneath us.
local function containerReader()
    local ns = _G.C_Container
    if type(ns) == "table" and callable(ns.GetContainerNumSlots)
        and callable(ns.GetContainerItemInfo) then
        return {
            slots = function(bag) return tonumber(ns.GetContainerNumSlots(bag)) or 0 end,
            info = function(bag, slot)
                local ok, info = guarded(ns.GetContainerItemInfo, bag, slot)
                if not ok or type(info) ~= "table" then return nil end
                return info.itemID, tonumber(info.stackCount) or 0, info.hyperlink
            end,
        }
    end
    local slotFn, infoFn = _G.GetContainerNumSlots, _G.GetContainerItemInfo
    if not callable(slotFn) or not callable(infoFn) then return nil end
    return {
        slots = function(bag) return tonumber(slotFn(bag)) or 0 end,
        info = function(bag, slot)
            local ok, _, count, _, _, _, _, link, _, _, itemID = pcall(infoFn, bag, slot)
            if not ok then return nil end
            if itemID == nil and type(link) == "string" then
                itemID = tonumber(link:match("item:(%d+)"))
            end
            return itemID, tonumber(count) or 0, link
        end,
    }
end

-- The variant the link names, or nil plus `false` when the client's own link cannot
-- be read. An itemID-only match is never the answer: on random-suffix greens it
-- would mail one variant in place of another, and the wire's key tuple has one id
-- cell for exactly that reason.
local function variantOf(link)
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parser) then return nil, false end
    local id, variant, representable = parser(link)
    if not id then return nil, false end
    return variant, representable and true or false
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

-- Every slot the outgoing mail is holding, read as a SET rather than a slot at a
-- time, each with the VARIANT its own link names. `GetSendMailItem` answers an id
-- and a count and no suffix, so a set read through it alone matches a random-suffix
-- green of the wrong version exactly as well as the right one — and on the
-- already-staged path, where the player loaded the frame, no pickup of ours ever
-- read a link at all. Nil where the client publishes no readable slot or no slot
-- link, which is the one state this lane cannot work in.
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

-- An exact whole-stack combination for `want`, or nil.
--
-- WHY A SEARCH AND NOT A WALK. A first-fit walk takes the largest stack that still
-- fits and then has no room for the ones that actually add up: 7 + 5 + 5 for a task
-- wanting 10 takes the 7, rejects both 5s and reports "split a stack", while 5 + 5
-- was sitting in the same bag. The refusal costs no mail, but it is a wrong
-- sentence, and the rule this lane ships is whole stacks only — not first stacks
-- only.
--
-- BOUNDED IN BOTH DIRECTIONS, because this runs inside a repaint: at most
-- `MAIL_STACK_SEARCH_STACKS` stacks are considered (the largest first, so the
-- combinations that use the fewest attachment slots are found first — and a
-- combination needing more slots than the mailbox has is refused downstream anyway)
-- and at most `MAIL_STACK_SEARCH_SUMS` partial totals are held. Running out of
-- either abandons the search, which lands on the same refusal a first-fit miss
-- always did: fail-closed, one drag from the player fixes it.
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
    local reader = containerReader()
    if not reader then return nil, "item_absent" end
    local candidates, picks, taken, total = {}, {}, 0, 0
    local unreadable, wrongVariant = false, false
    for _, bag in ipairs(carriedBags()) do
        local slots = reader.slots(bag)
        for slot = 1, slots do
            local id, count, link = reader.info(bag, slot)
            if id == itemId then
                local slotVariant, representable = variantOf(link)
                if not representable then
                    unreadable = true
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
    if wrongVariant then return nil, "variant_mismatch" end
    return nil, "item_absent"
end

-- ── The plan side ───────────────────────────────────────────────────────────

local function planState(self)
    if not callable(self.WorkflowPlanState) then return nil end
    local ok, state = pcall(self.WorkflowPlanState, self)
    if not ok or type(state) ~= "table" then return nil end
    return state
end

local function taskRecord(self, uid)
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = guarded(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    for _, task in ipairs(tasks) do
        if task.taskUid == uid then return task end
    end
    return nil
end

-- The validated `action` block for a uid, through the ONE reachable route. Answers
-- the block plus the choke's own refusal word, which is already a member of the
-- wire's `task_blocked` vocabulary.
--
-- AN ABSENT ACCESSOR IS `adapter_unsupported`, not `plan_stale`. A shell without the
-- plan choke cannot be re-read at all, so there is no reading of the plan to be
-- stale about and no sync that would fix it — the honest sentence is "this client
-- cannot send mail through this addon". Every sibling adapter answers the same word
-- for the same shape (`MoveAdapter`, `DestroyAdapter`, `VendorAdapter`).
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
    -- The wire bounds the subject at 64 and the body at 200 UTF-16 UNITS, and these
    -- are the plan choke's own byte bounds for them: the widest spelling of those
    -- counts, four bytes a unit, which is the recipient's rule too. A bound of 64 and
    -- 200 BYTES refused every in-contract subject in Cyrillic past 32 letters, and any
    -- with an en dash near the limit. The looser bound admits a narrower string past
    -- the unit count that no server sends, and is the deliberate cost of not teaching
    -- this client a UTF-16 encoder.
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

-- Everything the send needs, revalidated against the client as it is NOW, or nil
-- plus the refusal the row renders.
--
-- The `action` block is read through `BBB:WorkflowActionTask`, the SOLE reachable
-- route to one, and a caller hands in nothing but a uid. A block supplied by the
-- caller is not read: it never passed the plan choke, so accepting one would open a
-- second route to an `action` beside the one the Bridge hotspot rule reserves — and
-- the recipient, the subject and the items list a mail is composed from would then
-- be whatever the caller said rather than what the plan compiled. The `request` is
-- therefore `{ taskUid }` and nothing more.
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
    if combatLocked() then return refuse("in_combat") end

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

    -- The bags, per ITEM AND VARIANT, in the deterministic order the staging chain
    -- will use. The site writes one item several times over — a quantity past one
    -- entry's ceiling is several entries of the same key, and two intents for one
    -- item are two more — and each entry planned against the same bags picked the
    -- same stacks: the click attached them once, found the slot empty for the next
    -- entry and stranded the first in the frame. So the entries of one key are
    -- summed and planned ONCE, which picks different stacks and refuses a total the
    -- bags do not hold. The whole-set check after staging already compares totals.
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
        local picks, reason, have = stacksFor(group.itemId, group.variant, group.qty)
        if not picks then
            return refuse(reason or "item_absent",
                { itemKey = group.key, want = group.qty, have = have })
        end
        staging[index] = picks
        slots = slots + #picks
    end
    if slots > cap then
        return refuse("attachments_over_cap", { have = cap, want = slots })
    end

    local record = taskRecord(self, uid)
    local state = planState(self)
    return {
        family = "mail",
        taskUid = uid,
        taskRevision = record and record.revision or nil,
        planSequence = state and state.planSequence or nil,
        deviceRef = state and state.deviceRef or nil,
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

local settleAttempt

local function receipt(self, event, details)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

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
        -- waits on it — once, for as long as a hand-off waits on a press. It must
        -- still end: a mail accepted there that the server then refuses leaves no
        -- answer this lane may read (a failure while the dialog stood is a take's),
        -- and holding the one in-flight slot until the mailbox closes would refuse
        -- every send after it.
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

-- The hand-off's own reading of the frame, taken on each MAIL_SEND_INFO_UPDATE until
-- the press: whether the player has changed what the hand-off verified. A frame
-- emptying while a mail command is with the server is the send taking it, not the
-- player, so it says nothing. Each reading keeps the frame clock it was taken at,
-- with the last one from an EARLIER frame beside it: a client that empties the
-- frame as the mail leaves and says so inside Blizzard's own Send handler reports
-- it in the press's own frame, and that reading is the send's, which `notePress`
-- sets aside.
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
    armDeadline(row, guidedSeconds())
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

-- THE PLAYER'S PRESS OF BLIZZARD'S SEND. The mail frame's own Send button
-- (`SendMailMailButton`, whose click runs MailFrame.lua's `SendMailFrame_SendMail`)
-- calls `SendMail` with the text of its To: field (`SendMailNameEditBox`), and the
-- frame resets that field only when MAIL_SEND_SUCCESS arrives. So a script POST-hook
-- on the button's click reads the recipient field at the moment of the press. It
-- runs after Blizzard's own handler, reads, and writes nothing: never a secure
-- forward, a click or a `hooksecurefunc` on a protected call (the logistics source
-- guard's GREP 3). Installed at the hand-off, once per button; only a guided
-- hand-off listens, to the first press after it opened, and that press is the send
-- its window then follows.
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
    local row = attempt
    if not row or row.done or row.mode ~= "guided_manual" or row.sendSeen then return end
    local typed = recipientField()
    -- An empty To: field sends nothing — the client refuses it at the mailbox — so
    -- it is no send in flight, and the hand-off keeps waiting for the real press.
    if typed ~= nil and not typed:match("%S") then return end
    row.sendSeen = true
    -- Where the field is readable, another name in it is not this task's mail.
    if typed ~= nil then
        row.sendForeign = not sameRecipient(BBB, typed, row.recipient)
    end
    -- And where the frame still answers at the press, anything but the verified set
    -- in it — another set, a version its link will not name — is not this task's
    -- mail either, whoever it went to: the player can unstage ours and attach
    -- something else before pressing. A frame already empty at the press, or one
    -- that will not read, is judged by the hand-off's last reading of it from before
    -- the press's own frame.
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
    armDeadline(row, observeSeconds())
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
        -- secure-transfer dialog for a mail, which only a send raises, can be
        -- declined.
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
        frame:SetScript("OnEvent", function(_frame, event)
            pcall(function()
                local row = attempt
                if not row or row.done then return end
                -- MAIL_SUCCESS and MAIL_FAILED are the client's GENERIC mail-command
                -- results (both carry an attachment's item id; Blizzard's Open All
                -- reads MAIL_FAILED's to skip an attachment it could not take). With
                -- this file's own collection take in flight, a generic result is that
                -- take's, never evidence about the send; MAIL_SEND_SUCCESS is the
                -- send's own and is never ambiguous.
                if (event == SEND_FAILED_EVENT or event == "MAIL_SUCCESS")
                    and collectTakeInFlight ~= nil and collectTakeInFlight() then
                    return
                end
                -- The same take's failure when that half's listener heard it first
                -- and has already settled the take: which listener runs first is the
                -- client's registration order, never a fact about the mail.
                if event == SEND_FAILED_EVENT and collectClaimedFailure ~= nil
                    and collectClaimedFailure() then
                    return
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
            end)
        end)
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
-- window's own deadline and by the confirmation events, and published so a surface
-- (and a test) can settle without waiting. Idempotent. Answers the outcome word
-- it recorded, or nil where there was no outstanding send to close.
function BBB:MailSendSettle()
    return settleAttempt(self)
end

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
-- Reachable from a real OnClick and from nowhere else. Every container call in this
-- file lives inside this function, which is the narrowed movement guard's own rule.

-- The verdict the client gave OUR call, mapped to the wire's words. Reached only
-- through the pending-action token, so a bystander addon refused inside our window
-- cannot be read as our refusal.
local function refusalVerdict(token)
    if not callable(BBB.WorkflowActionRefusal) then return nil end
    local ok, verdict = pcall(BBB.WorkflowActionRefusal, BBB, token)
    if not ok or type(verdict) ~= "string" then return nil end
    if verdict == "action_blocked" or verdict == "action_forbidden" then return verdict end
    return nil
end

local function armCall(taskUid, call)
    if not callable(BBB.ArmWorkflowAction) then return nil end
    local ok, token = pcall(BBB.ArmWorkflowAction, BBB, taskUid, call)
    if not ok then return nil end
    return token
end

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
    if combatLocked() then return done(commitRefusal(prepared, "in_combat")) end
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

    -- Gate 7, first half: the block is re-read from the resident plan and the three
    -- facts the confirmation showed VERBATIM are compared against it. Anything that
    -- moved stops here with the field named, and nothing is attached.
    --
    -- UNCONDITIONAL. A re-read that only ran where the accessor happened to exist is
    -- not a gate: on a shell without the plan choke it would fall through to the
    -- frozen confirmation and send with nothing re-read at all. `freshAction`
    -- answers `adapter_unsupported` for that shape and the send stops there.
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

    -- THE RECIPIENT VERDICT IS RE-DERIVED, not carried. `confirmDiff` above compares
    -- the recipient STRING, which is the name the player read — it says nothing
    -- about whether that name is still allowed. The allowlist is the last gate in
    -- front of a permanent transfer to a named character, and the player can revoke
    -- a name (or move the allowlist's market scope by switching profile) while the
    -- confirmation stands. So the verdict is computed again here, against the block
    -- just re-read, and a name that no longer answers `own_character` or
    -- `allowlisted` stops the send with the same word `prepare` would have used.
    local verdict, verdictDetail = BBB:MailRecipientVerdict(action)
    if verdict == "incompatible" then
        return done(commitRefusal(prepared, "recipient_incompatible",
            { recipient = verdictDetail }))
    end
    if verdict ~= "own_character" and verdict ~= "allowlisted" then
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

    local staged = false
    local heldVerdict = #held > 0 and stagedVerdict(held, prepared.items) or nil
    if #held > 0 and heldVerdict == nil then
        -- Already staged: the player dragged the items in themselves, or a refused
        -- send left them there, and every slot's own link names the task's variant
        -- — the one check no pickup of ours made on this path. Re-staging would put
        -- their stacks back on the cursor for no reason.
        staged = true
    elseif #held > 0 then
        -- Somebody else's item is in the frame — or the task's, in a version the
        -- slot's link does not name or that the client will not say. Ours never goes
        -- in on top of it, nothing is sent on a guess, and nothing is unstaged on the
        -- player's behalf.
        return done(commitRefusal(prepared, heldVerdict,
            { staged = #held, want = prepared.confirm.itemCount }))
    else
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
                local reader = containerReader()
                if not reader then
                    return done(commitRefusal(prepared, "item_absent"))
                end
                local slotItem, slotCount, slotLink = reader.info(pick.bag, pick.slot)
                local slotVariant, representable = variantOf(slotLink)
                if slotItem ~= pick.itemId then
                    return done(commitRefusal(prepared, "item_absent"))
                end
                if not representable then
                    return done(commitRefusal(prepared, "variant_unresolved"))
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

                local token = armCall(prepared.taskUid, PICKUP_CALL)
                guarded(pickupCall, pick.bag, pick.slot)
                local verdict = refusalVerdict(token)
                local carried = select(2, guarded(_G.GetCursorInfo))
                if carried == nil then
                    -- The pickup did nothing. A refusal we could ATTRIBUTE is the
                    -- documented "AllowedWhenUntainted" case and drops this lane
                    -- into guided-manual staging — the slot is named, the player
                    -- drags it in, and the same whole-set verification gates the
                    -- next click. It is NOT a latch: staging by hand is still
                    -- verifiable, which is the boundary the latch is drawn at.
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
        staged = true
    end

    -- ITEM 3: THE WHOLE STAGED SET, re-read and compared as a set — by item, by
    -- variant and by count. A per-slot check can silently unstage attachment k while
    -- verifying k+1, and the player would confirm a mail whose contents nothing ever
    -- inspected together.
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

    row.token = armCall(prepared.taskUid, SEND_CALL)
    sendCalls = sendCalls + 1
    -- ONE CALL. Not a loop, not a retry, not a queue drain: whatever the client
    -- answers, this click is spent.
    local called, answered = pcall(send, fresh.recipient, fresh.subject, fresh.bodyText)

    local verdict = refusalVerdict(row.token)
    if verdict then
        -- The client refused OUR call. The mail is still staged and still verified,
        -- so the lane degrades to guided manual — persisted, with a try-again
        -- affordance — and keeps this attempt's window open, now as a hand-off:
        -- nothing is in flight until the player presses Send. The family is NOT
        -- marked unsupported: it can still stage, verify, observe and record, which
        -- is the whole of what the fallback needs.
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

--- Perform the send. Published for the surface, and reached from a real click.
function BBB:MailSendCommit(prepared)
    ensureRegistered(self)
    return commit(prepared)
end

-- ── The click that reaches it ───────────────────────────────────────────────

--- Bind a confirm control to this family's commit. The surface owns the button's
--- look and its arming; this file owns what its click DOES, because the file that
--- attaches a player's stacks is the file that must be reachable from the click
--- that attached them.
---
--- `context.token` is the arm the registry issued: the commit consumes it, so one
--- confirmation performs one send however many the task asked for.
---
--- `context.onResult`, when present, is handed the click's answer: the send lane's
--- own result table when the registry ran the commit, or nil and the registry's
--- closed arm-refusal word (`BBB:ActionArmRefusalText` renders it) when the registry
--- refused the click. A client ignores what an OnClick returns, so without it a
--- refused click is silent. A raise inside it is contained.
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

--- A read-only view of the send lane, for `/bbb verify`, the surface and the
--- harness. Fresh tables only: a caller holds a snapshot, never the lane.
function BBB:MailSendState()
    ensureRegistered(self)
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
        -- True while the client holds this send behind its own secure-transfer
        -- dialog, which the surface sends the player to answer.
        secureConfirm = attempt ~= nil and not attempt.done
            and attempt.secureConfirm == true or false,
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

-- ── The adapter ─────────────────────────────────────────────────────────────
--
-- REGISTERED LAZILY, at first use, rather than at file load. Both shapes are
-- sanctioned and `test_action_adapter_contract.lua` derives the shipped set from
-- the registry either way; this family takes the lazy one because its capability
-- answer depends on whether a mailbox is open, which is not a fact that exists at
-- load.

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
        -- The family's own vote, narrower than the two switches above it: a client
        -- whose attachment slots this lane cannot read stays off until the player
        -- asks again through the try-again affordance. The logistics domain's own
        -- master is voted here too, on the rule move, vendor and destroy state: a
        -- switched-off surface must not leave a live commit behind. `~= false` is
        -- the one truthiness rule all four families read it with.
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
            if combatLocked() then return "blocked_protection" end
            return "ready"
        end,
        prepare = function(request) return BBB:MailSendPrepare(request) end,
        -- Nothing is configured on a secure frame for this family: the send is an
        -- ordinary call from our own OnClick, so the arm is the generation stamp
        -- the commit re-checks and nothing more.
        arm = function(prepared)
            if type(prepared) ~= "table" then return false end
            prepared.armToken = armCall(prepared.taskUid, nil)
            return true
        end,
        commit = function(prepared) return commit(prepared) end,
        observe = function()
            return lastOutcome and lastOutcome.outcome or nil
        end,
    })
end

-- Register the mail family with `Actions.lua` if it is not already there.
-- Idempotent and never raises. Published so `/bbb verify` and the surface can ask
-- for the family's row without sending anything.
--
-- WHY A FAMILY THAT REGISTERS LAZILY STILL NEEDS A DOOR. Lazy is the right shape
-- here — the capability answer depends on whether a mailbox is open, which is not a
-- fact that exists at load — but every other entry point into this file PERFORMS
-- something, so a readout that only wanted to DESCRIBE the family had no way in.
-- `Actions.lua` reads "is this family's file in the build" from the published
-- `*EnsureAdapter` alone, so mail answered `not_loaded` on all six flavors that
-- ship it: the one reason reserved for a build that does not carry the file.
--
-- The registry read is guarded as well as the registration, so the "never raises"
-- half of the contract holds on a build whose `Actions.lua` is absent too — the
-- state a caller most needs a false from rather than a stack trace.
function BBB:MailEnsureAdapter()
    ensureRegistered(self)
    if not callable(self.ActionAdapter) then return false end
    local ok, entry = guarded(self.ActionAdapter, self, "mail")
    return ok and entry ~= nil
end

-- ════ THE INBOX COLLECTION LANE (ES-LOG-17) ═════════════════════════════════
--
-- WHAT THIS HALF IS. Everything between "the player armed a mail" and the protected
-- call that empties it. The send half above puts a mail INTO the world; this one
-- takes mails out of the inbox, and the two share a file because they share a
-- family, a registration, an arming token and a refusal channel — not because they
-- share a mechanism.
--
-- ── SIX PROPERTIES THIS HALF EXISTS FOR ────────────────────────────────────
--
--   1. ONE PRESS IS ONE TAKE CALL, AND WITH THE WHOLE-MAIL CALL ONE WHOLE MAIL.
--      `AutoLootMailItem(index)` takes a whole mail — its money, every attachment and
--      any payment on delivery — and every live branch publishes it, so one press
--      collects one whole mail there. `TakeInboxItem(messageIndex, attachIndex)` and
--      `TakeInboxMoney(index)` stand in where it is absent, and then one press takes
--      one attachment, or the money, and the mail stays armed for the next press.
--
--   2. A TAKE IS FIRE-AND-OBSERVE. Blizzard's own callers on all six branches
--      (MailFrame.lua's InboxFrame_OnModifiedClick and OpenAllMailMixin, the COD
--      dialogs in GameDialogDefs.lua) read NO return value from these calls: the
--      server applies the take a round trip later, and the client reports it with
--      MAIL_INBOX_UPDATE — or MAIL_FAILED — while `C_Mail.IsCommandPending()` is
--      true in between. So the press ISSUES the call and answers `requested`; the
--      outcome (`taken`, `partial`, `failed`, `unknown`) is SETTLED from the inbox
--      the client publishes next, by counting whether the mail's own family and
--      identity class shrank. The next press is gated on the command having cleared
--      — ours, and the client's own predicate — never on anything in this frame.
--
--   3. THE TARGET IS RE-DERIVED BY IDENTITY, NEVER CARRIED AS AN INDEX. A take is a
--      server round trip and the client renumbers behind it, so a `messageIndex`
--      held across one addresses a different mail. Every read ASSIGNS the armed
--      entries to live rows one to one: first by the entry's seat in its family
--      (sender + subject) where nothing has entered or left that family since it was
--      last observed and the row there could have BECOME the armed mail — which is
--      what lets a mail whose own cells changed be seen as changed rather than
--      handed to an identical twin — and then by the whole observable tuple, in the
--      order both were counted. A seat another mail took in the same update (it
--      gained money, an attachment or a charge, which no mail does) is re-validated
--      in full and STOPS with the difference named rather than lending it the arm.
--      Every inbox update REBASES the entries onto what the client now shows. An
--      unarmed mail is simply SKIPPED: it is not an error and produces no receipt.
--
--   4. THE INVOICE PASS RUNS BEFORE THE TAKE, AND IT IS NOT THIS FILE'S. The mail
--      invoice reader answers only for an UNREAD mail, and taking the last
--      attachment removes the mail — so a pass that ran afterwards has lost that
--      sale's evidence permanently, on the lane the owner goal names. `Mail.lua` is
--      the SOLE observer (program C-04) and this file names its reader nowhere at
--      all; the contribution here is the ORDERING. `BBB:CaptureMailGold()` — that
--      file's own public, unthrottled sweep — is run over the armed row immediately
--      before the take, inside the same evaluation, and the ledger row it wrote
--      outlives the mail because the store is on disk and the mail is not.
--
--   5. COD IS A PURCHASE AND IS NEVER SWEPT UP. A payment on delivery is
--      economically consequential in a way a collection is not, so it is excluded
--      from "collect all" and armed only by name — never by a free mail's arm whose
--      seat it took (property 3) — and it carries its copper in the confirmation the
--      press is checked against. THE TAKE CALL IS WHAT PAYS: the
--      client's COD dialogs are its own mail frame's UI in front of these very calls
--      (their OnAccept IS the call), so nothing of the client's stands between this
--      press and the charge — the press, with the charge on it, is the one purchase
--      confirmation (`MailCollectPaysText`). It is also the one money row in this
--      lane, so it is the one that reads `BBB:WorkflowReceiptCapacity()`: a purchase
--      whose evidence cannot be recorded does not arm. An ordinary collection is
--      NOT a money row and is never gated on that queue (ADR 0022 D5).
--
--   6. CAPTURE IS SUPPRESSED FOR THE WALK, ONCE. Twelve takes would otherwise
--      publish twelve location blocks, each describing an inbox mid-collection. The
--      ESC-08 seam `BBB:SetLocationCaptureBatch` is raised when the walk arms and
--      lowered when it ends, and the lowering is what re-runs the capture. The send
--      half brackets its STAGING walk the same way; this is the INBOX bracket and
--      the two never overlap, because a mail cannot be staged and collected at once.
--
-- ONE CONFIRMATION PER MAIL IS THE SHIPPED GRANULARITY, and its cost is stated
-- rather than hidden: clearing an inbox is one press per mail. Whether a client
-- would accept a walk that advanced itself is a live-evidence question about the
-- take calls' hardware-event status, not a design one; until the owner's in-client
-- checklist converts it, an inbox update SETTLES the last take and RE-DERIVES the
-- armed rows, and the player's own press is what takes the next one. No timer and
-- no event advances anything.
--
-- LISTENERS LIVE ON A SECOND PRIVATE UNNAMED FRAME. The send half's frame is armed
-- only while an attempt is outstanding and unregisters its whole set when the window
-- closes, so hanging the walk's registrations on it would drop them at the first
-- settle. Two frames, two lifetimes, one rule: never the shared fan-out, because
-- AceEvent binds ONE callback per (addon, event) and `Mail.lua` already owns the
-- inbox events.

-- ── Tunables ────────────────────────────────────────────────────────────────

-- How many mails the walk will enumerate: the most a client holds, so this is that
-- ceiling rather than a policy. The legacy mail frame holds fifty of a character's
-- mails and the modern engine's (Retail, WoW Forever) a hundred — `MAX_INBOX_SIZE` in
-- Blizzard's MailFrame.lua on the live and forever branches — and `Mail.lua`'s
-- `MAIL_MAX_MAILS` is the same number for the same reason. At fifty, the second half
-- of a modern mailbox had no row to arm and no press to take it.
BBB.MAIL_COLLECT_MAX_ROWS = BBB.MAIL_COLLECT_MAX_ROWS or 100

-- The attachment index range the per-attachment call accepts, and therefore the
-- bound on the slot probe. Sixteen is the documented receive limit; it is a LOOP
-- BOUND here rather than a claim about any client's mail.
BBB.MAIL_COLLECT_MAX_ATTACHMENTS = BBB.MAIL_COLLECT_MAX_ATTACHMENTS or 16

local TAKE_ALL_CALL = "AutoLootMailItem"
local TAKE_ITEM_CALL = "TakeInboxItem"
local TAKE_MONEY_CALL = "TakeInboxMoney"

-- The events the walk listens for. `MAIL_INBOX_UPDATE` is the client's own "the
-- list changed", which is what SETTLES a take and re-derives the armed rows;
-- `MAIL_FAILED` is the client saying the command in flight did not happen. The
-- other two end the visit and drop every arm, because an armed row is a claim about
-- a list the client has stopped answering for.
local COLLECT_STEP_EVENT = "MAIL_INBOX_UPDATE"
local COLLECT_FAILED_EVENT = "MAIL_FAILED"
local COLLECT_END_EVENTS = { "MAIL_CLOSED", "PLAYER_ENTERING_WORLD" }

-- The separator the row identity joins on. A control byte, so a sender or subject
-- carrying the separator cannot forge another mail's identity.
local ID_SEPARATOR = "\30"

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Published as ARRAYS, like the send half's, because the surfaces iterate them.
--
-- THERE IS NO WIRE MAP BESIDE THIS ONE, and that is a decision rather than an
-- omission: a collection is not a plan task, so there is no `taskUid`, no
-- `planSequence` and no receipt for these words to travel on. They are rendered to
-- the player and read by the harness, and nothing else consumes them.
BBB.MAIL_COLLECT_REFUSALS = {
    -- The switches and the client's own shape.
    "adapter_disabled", "adapter_unsupported", "mailbox_closed", "in_combat",
    -- The row, as this build resolves it.
    "validation_failed", "no_such_mail", "not_armed", "revalidation_diff",
    -- The one money row.
    "evidence_full",
    -- The take itself.
    "take_in_flight", "inventory_full", "client_refused", "action_blocked",
    "action_forbidden",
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
        return label("MAIL_COLLECT_BLOCK_ADAPTER_DISABLED",
            "collecting mail is switched off")
    end,
    adapter_unsupported = function()
        return label("MAIL_COLLECT_BLOCK_ADAPTER_UNSUPPORTED",
            "the game cannot empty a mailbox through the addon")
    end,
    mailbox_closed = function()
        return label("MAIL_COLLECT_BLOCK_MAILBOX_CLOSED", "open a mailbox first")
    end,
    in_combat = function()
        return label("MAIL_COLLECT_BLOCK_IN_COMBAT", "not while you are in combat")
    end,
    validation_failed = function()
        return label("MAIL_COLLECT_BLOCK_VALIDATION_FAILED", "this row is not collectable")
    end,
    no_such_mail = function()
        return label("MAIL_COLLECT_BLOCK_NO_SUCH_MAIL",
            "that mail is no longer in your inbox")
    end,
    not_armed = function()
        return label("MAIL_COLLECT_BLOCK_NOT_ARMED", "pick that mail first")
    end,
    revalidation_diff = function()
        return label("MAIL_COLLECT_BLOCK_REVALIDATION_DIFF",
            "this mail changed since you read it; nothing was taken")
    end,
    evidence_full = function()
        return label("MAIL_COLLECT_BLOCK_EVIDENCE_FULL",
            "your device is holding all the records it can; sync before paying")
    end,
    take_in_flight = function()
        return label("MAIL_COLLECT_BLOCK_TAKE_IN_FLIGHT",
            "a mail is already being collected; wait for it to finish")
    end,
    inventory_full = function()
        return label("MAIL_COLLECT_BLOCK_INVENTORY_FULL",
            "your bags are full; make room and try again")
    end,
    client_refused = function()
        return label("MAIL_COLLECT_BLOCK_CLIENT_REFUSED", "the game refused this mail")
    end,
    action_blocked = function()
        return label("MAIL_COLLECT_BLOCK_ACTION_BLOCKED",
            "the game blocked this action; it may not be allowed here")
    end,
    action_forbidden = function()
        return label("MAIL_COLLECT_BLOCK_ACTION_FORBIDDEN",
            "the game refused this action for the addon")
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

--- What one confirmation costs, stated on the surface rather than hidden. The
--- escalation that settled this granularity asked for the cost to be visible, and
--- the honest form of that is a sentence the player reads before the fiftieth press.
--- It states the cost PER MAIL and names no mailbox size: a full inbox is fifty mails
--- on the legacy clients and a hundred on the modern engine (MAIL_COLLECT_MAX_ROWS),
--- so a sentence carrying either number was wrong on the other.
function BBB:MailCollectCostText()
    return label("MAIL_COLLECT_COST",
        "One press collects one whole mail.")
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
local collectFrame = nil
local collectListening = false
local collectListeners = nil
local collectState = "idle"
local collectTakes = 0      -- whole mails this lane has seen leave the inbox
local collectCalls = 0      -- take calls it issued doing so
local collectSweeps = 0     -- invoice passes it ran ahead of a take
local collectPending = nil  -- the one take the client has not answered, or nil

collectTakeInFlight = function() return collectPending ~= nil end
local collectLast = nil     -- the last settled take
local collectRefusal = nil  -- the last refusal, for the read-only view

local endWalk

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

--- How many mails the character HAS, the client's second answer, or nil where it will
--- not say. Read for what a surface says, never for what a walk addresses: the client
--- holds at most its own inbox size (50, or 100 on the modern engine) and hands the
--- rest over as mails are taken, so a player told "100 in your mailbox" with 160
--- waiting was told the wrong thing (round-1 hunt LOGI-09).
function BBB:MailInboxTotal()
    local fn = _G.GetInboxNumItems
    if not callable(fn) then return nil end
    local ok, _, total = pcall(fn)
    if not ok then return nil end
    local number = tonumber(total)
    if type(number) ~= "number" or number ~= number or number < 0 then return nil end
    return math.floor(number)
end

-- One mail's header, in named fields. Positions from the client's own tuple:
-- 3 sender, 4 subject, 5 money, 6 payment on delivery, 8 attachment count — each
-- offset by one here because `pcall` puts its own boolean first.
local function headerAt(index)
    local fn = _G.GetInboxHeaderInfo
    if not callable(fn) then return nil end
    local ok, _icon, _stationery, sender, subject, money, cod, _days, items =
        pcall(fn, index)
    if ok ~= true then return nil end
    if type(sender) ~= "string" and type(subject) ~= "string" then return nil end
    return {
        index = index,
        sender = type(sender) == "string" and sender or "",
        subject = type(subject) == "string" and subject or "",
        moneyCopper = copperOf(money),
        codCopper = copperOf(cod),
        attachments = copperOf(items),
    }
end

-- The observable tuple two mails are told apart by. The client publishes no mail id,
-- so this is every stable cell it does publish; `daysLeft` is deliberately absent
-- because it drifts continuously and an identity that drifts is not one.
local function identityOf(header)
    return table.concat({
        header.sender, header.subject,
        tostring(header.moneyCopper), tostring(header.codCopper),
        tostring(header.attachments),
    }, ID_SEPARATOR)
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

-- WHICH LIVE ROW EACH ARMED ENTRY IS, one row to one entry at most. Three passes:
--
--   1. THE SEAT. Where the entry's family holds as many mails as it did when the
--      entry was last observed, the mail at the entry's position is the armed mail
--      — PROVIDED it could have become that mail (`seatDiff`): the family keeping
--      its size also covers one mail leaving and another arriving in the same
--      update, and position alone would hand the arm to the newcomer, a charge
--      included. This is the pass that stops a confirmation being handed to an
--      identical twin: two byte-identical mails share one tuple, so unpacking one by
--      hand drops it out of that tuple and leaves the other matching it.
--   2. THE WHOLE TUPLE. Every entry the seat did not place takes a still-unclaimed
--      row carrying exactly its tuple, entries and rows each in the order they were
--      counted. This is what carries a walk across a take: a mail that left shrinks
--      its family, the seat stands down, and the survivors are found by what they
--      are rather than by where they were — so a mail that has gone matches nothing
--      and is never resolved to the neighbour that moved into its place.
--   3. THE CHANGED SEAT. An entry neither pass placed, whose seat holds a row nobody
--      else claimed, stays on that row MARKED in the second answer: its mail is
--      nowhere in the list as armed and the mail in its place is not one it could
--      have become. The pane and the press stop there with the difference named
--      (`revalidation_diff`) instead of the arm riding onto the newcomer or
--      vanishing without a word, and nothing about the newcomer becomes the arm's
--      until the player arms that row itself.
--
-- An entry no pass places is a mail that is no longer in the inbox in any form this
-- lane may act on. A mail that changed AND lost a family member at the same time
-- lands there too: it is dropped from the walk rather than guessed at, and it is
-- back in the list, unarmed, for the player to arm again.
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

-- The switches over the collection lane: the registry's master, the family's own,
-- and the logistics domain's master (spec 07 section 9.8), which the section
-- already honours when it paints `adapter-off` — so with it off nothing here may
-- arm, prepare or take. `== false` is the same rule as the family vote's
-- `~= false`: only an explicit false switches it off.
local function collectDisabled()
    if BBB.ACTION_ADAPTERS_ENABLED == false then return true end
    local families = BBB.ACTION_FAMILY_ENABLED
    if type(families) == "table" and families.mail == false then return true end
    if BBB.LOGISTICS_ENABLED == false then return true end
    return false
end

-- Can this client be asked to empty a mail at all? Feature-detected BY SHAPE at call
-- time: a readable inbox, and at least one of the take calls. A client publishing
-- none of them is not a client this lane arms anything on.
local function collectCapable()
    if not callable(_G.GetInboxNumItems) or not callable(_G.GetInboxHeaderInfo) then
        return false
    end
    return callable(_G.AutoLootMailItem) or callable(_G.TakeInboxItem)
        or callable(_G.TakeInboxMoney)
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

local collectFailedAt = nil  -- the frame clock of the MAIL_FAILED a take settled on

collectClaimedFailure = function()
    local now = frameClock()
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
-- capture (Locations.lua's own contract). Feature-detected: `Locations.lua` is in
-- every TOC, but a build whose copy did not load publishes no batch to raise.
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

local function stopListening()
    if not collectListening or not collectFrame then return end
    if callable(collectFrame.UnregisterEvent) then
        pcall(collectFrame.UnregisterEvent, collectFrame, COLLECT_STEP_EVENT)
        pcall(collectFrame.UnregisterEvent, collectFrame, COLLECT_FAILED_EVENT)
        for _, event in ipairs(COLLECT_END_EVENTS) do
            pcall(collectFrame.UnregisterEvent, collectFrame, event)
        end
    end
    collectListening = false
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
    local verdict = refusalVerdict(token)
    if verdict == "action_blocked" or verdict == "action_forbidden" then return verdict end
    return nil
end

-- SETTLE the take in flight against the list the client now shows. The client names
-- no mail in its report, so the verdict is read off the mail's own family and tuple:
-- a family that shrank lost the mail (`taken`); a tuple class that shrank while the
-- family held is the mail still standing with less on it (`partial`); a failure the
-- client reported, or a refusal attributed to our call, is `failed`; and a list that
-- shows no change is `unknown` rather than either claim.
local function settleTake(rows, failed)
    local pending = collectPending
    collectPending = nil
    local entry = pending.entry
    local familyNow, classNow = 0, 0
    for _, row in ipairs(rows) do
        if row.family == pending.family then familyNow = familyNow + 1 end
        if row.identity == pending.identity then classNow = classNow + 1 end
    end
    local refused = takeVerdict(pending.token)
    local outcome
    if refused then
        outcome = "failed"
        collectRefuse(refused, { call = pending.call })
    elseif failed then
        outcome = "failed"
        -- This failure is the take's: stamped, so the send's listener hearing the
        -- same event after ours cannot read it as a send's.
        collectFailedAt = frameClock()
        -- MAIL_FAILED does not say why. The one cause worth its own sentence is a
        -- full bag, and the client's own free-slot count is what can say it.
        local free = freeBagSlots()
        collectRefuse((free ~= nil and free <= 0) and "inventory_full" or "client_refused",
            { call = pending.call })
    elseif familyNow < pending.familyBefore then
        outcome = "taken"
    else
        -- The family held, so the mail is still listed: found at its seat, it is
        -- either emptied (collected, whatever the client keeps listing) or still
        -- holding something (a partial take), and a list showing no change at all
        -- is `unknown`. A seat another mail took in this same update is not the
        -- mail: it is nowhere in the list, so it left, and the family held only
        -- because the newcomer joined it.
        local placed, changedSeat = assign({ entry }, rows)
        local seat = placed[entry]
        if seat ~= nil and changedSeat[entry] then
            outcome = "taken"
        elseif seat ~= nil and emptied(seat) then
            outcome = "taken"
        elseif classNow < pending.classBefore then
            outcome = "partial"
        else
            outcome = "unknown"
        end
    end
    if outcome == "taken" then
        collectTakes = collectTakes + 1
        retireEntry(entry)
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
    if collectPending ~= nil and (failed or commandPending() ~= true) then
        settleTake(rows, failed)
    end
    if #collectArmed == 0 then
        if collectPending == nil then endWalk() end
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
        endWalk()
    elseif collectPending == nil then
        collectState = "observed"
    end
    return rows
end

-- The observation a read owes. A take the client has finished with is settled here
-- when the inbox update that reported it reached some other listener first — a
-- surface repainting ahead of this file's own frame would otherwise read a take as
-- still in flight until the NEXT update. Only where the client's predicate says the
-- command is done: with no predicate, the events and the next press settle it.
local function catchUp()
    if collectPending ~= nil and commandPending() == false then observe(false) end
end

-- ARMED ONLY WHILE THE WALK IS, on a SECOND private unnamed frame, with ONE pcall
-- PER registration: `RegisterEvent` raises on an event the client does not publish,
-- and a single protected block around the set would lose the rest of it the moment
-- the first name was unknown.
local function startListening()
    if collectListening then return end
    if not collectFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, event)
            pcall(function()
                if event == COLLECT_STEP_EVENT then
                    observe(false)
                elseif event == COLLECT_FAILED_EVENT then
                    -- The command in flight did not happen. Anything else is not
                    -- this lane's to settle.
                    if collectPending ~= nil then observe(true) end
                else
                    -- The visit ended. Every arm is a claim about a list that has
                    -- stopped answering, so the walk ends with it.
                    endWalk()
                end
            end)
        end)
        collectFrame = frame
    end
    if not callable(collectFrame.RegisterEvent) then return end
    collectListeners = {}
    local stepOk = pcall(collectFrame.RegisterEvent, collectFrame, COLLECT_STEP_EVENT)
    collectListeners[COLLECT_STEP_EVENT] = stepOk and "armed" or "unknown"
    local failedOk = pcall(collectFrame.RegisterEvent, collectFrame, COLLECT_FAILED_EVENT)
    collectListeners[COLLECT_FAILED_EVENT] = failedOk and "armed" or "unknown"
    for _, event in ipairs(COLLECT_END_EVENTS) do
        local ok = pcall(collectFrame.RegisterEvent, collectFrame, event)
        collectListeners[event] = ok and "armed" or "unknown"
    end
    collectListening = true
end

endWalk = function()
    -- A take still with the server when the visit ends cannot be observed any
    -- more: it closes at `unknown`, the honest answer, rather than as a claim.
    if collectPending ~= nil then
        local pending = collectPending
        collectPending = nil
        collectLast = {
            id = pending.entry.id,
            outcome = "unknown",
            call = pending.call,
            sender = pending.entry.sender,
            subject = pending.entry.subject,
        }
    end
    collectArmed = {}
    stopListening()
    lowerBatch()
    collectState = "idle"
end

--- Drop the walk by hand: every arm goes, the suppression is lowered and the
--- capture the walk deferred runs once. Published because a surface needs a "stop"
--- and because a player who changes their mind must not leave the capture muted.
function BBB:MailCollectStop()
    ensureRegistered(self)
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
        if #collectArmed > 0 or collectPending ~= nil then endWalk() end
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
            cod = row.cod,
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

--- Take one mail back out of the walk. The last one leaving ends the walk, which is
--- what lowers the suppression and re-runs the capture.
function BBB:MailCollectDisarm(id)
    ensureRegistered(self)
    if type(id) ~= "string" then return false end
    local _, held = rowById(id)
    local target = held
    if target == nil then
        for _, entry in ipairs(collectArmed) do
            if entry.id == id then target = entry break end
        end
    end
    if target == nil then return false end
    retireEntry(target)
    if #collectArmed == 0 and collectPending == nil then endWalk() end
    return true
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
    if not entry then return nil, "not_armed" end
    -- THE ROW IS RE-VALIDATED IN FULL before it is offered: a mail that took the
    -- armed one's seat is not confirmed on that arm. The pane stops on it and the
    -- third answer names what moved — above all a charge the arm never had.
    if changedSeat then
        local field, was, now = seatDiff(entry, found)
        return nil, "revalidation_diff", { field = field, was = was, now = now }
    end
    if emptied(found) then return nil, "validation_failed" end
    if found.cod and evidenceFull(self) then return nil, "evidence_full" end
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
    }, nil
end

-- ── The take: one protected call, and nothing else ──────────────────────────
--
-- Reachable from a real OnClick and from nowhere else. Every take call in this file
-- lives inside this function.

-- Which attachment slot to take. The client's own slot probe decides where one
-- exists; where it does not, the documented compaction is the fallback — a take
-- renumbers the slots above it, so the lowest is the live one. Bounded either way.
local function firstAttachment(index)
    local getter = _G.GetInboxItem
    local cap = math.max(1, math.floor(tonumber(BBB.MAIL_COLLECT_MAX_ATTACHMENTS) or 16))
    if callable(getter) then
        for slot = 1, cap do
            local ok, a, b, c, d, e, f, g, h = pcall(getter, index, slot)
            if ok == true and (a ~= nil or b ~= nil or c ~= nil or d ~= nil
                or e ~= nil or f ~= nil or g ~= nil or h ~= nil) then
                return slot
            end
        end
    end
    return 1
end

-- The one call a press makes for this mail, and its arguments. The whole-mail call
-- wherever the client publishes it — for a payment on delivery too, which that call
-- pays exactly as the client's own COD_CONFIRMATION_AUTO_LOOT dialog does. Where it
-- is absent, one attachment (paying a charge with it, as COD_CONFIRMATION's call
-- does) or else the money; the mail then stays armed for the press after.
local function takeCall(live)
    if callable(_G.AutoLootMailItem) then
        return TAKE_ALL_CALL, _G.AutoLootMailItem, live.index, nil
    end
    if live.attachments > 0 and callable(_G.TakeInboxItem) then
        return TAKE_ITEM_CALL, _G.TakeInboxItem, live.index, firstAttachment(live.index)
    end
    if live.moneyCopper > 0 and live.codCopper <= 0 and callable(_G.TakeInboxMoney) then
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
    -- ONE COMMAND AT A TIME, on the client's own terms. A take this lane issued is
    -- settled by observation first where the client is done with it (the update that
    -- reported it may simply not have reached us); one still with the server, or any
    -- mail command the client says is pending, refuses this press.
    if collectPending ~= nil and commandPending() ~= true then observe(false) end
    if collectPending ~= nil or commandPending() == true then
        return collectResult(entry, collectRefuse("take_in_flight"))
    end
    if combatLocked() then
        return collectResult(entry, collectRefuse("in_combat"))
    end
    if not mailFrameOpen() then
        return collectResult(entry, collectRefuse("mailbox_closed"))
    end
    if not collectCapable() then
        return collectResult(entry, collectRefuse("adapter_unsupported"))
    end

    -- THE RE-DERIVATION. The confirmation names an entry of the walk; the entry is
    -- found in the list as it stands now, one to one, and a mail that has left
    -- matches nothing — it is never resolved to the neighbour that moved into its
    -- place.
    local armed = false
    for _, held in ipairs(collectArmed) do
        if held == entry then armed = true break end
    end
    if not armed then
        return collectResult(entry, collectRefuse("no_such_mail"))
    end
    local rows = enumerate()
    local placed, changedSeat = assign(collectArmed, rows)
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
    -- A mail with something to hand over needs somewhere to put it: the same count
    -- Blizzard's own Open All stops on.
    local free = freeBagSlots()
    if live.attachments > 0 and free ~= nil and free <= 0 then
        return collectResult(entry, collectRefuse("inventory_full"))
    end

    -- ITEM 4: THE INVOICE PASS RUNS FIRST, over the armed row, inside this same
    -- evaluation. `Mail.lua` owns the reader and the emission; this is the ORDERING,
    -- and it is the whole reason the collect design landed after that observer.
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
    placed, changedSeat = assign(collectArmed, rows)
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
    local familyBefore, classBefore = 0, 0
    for _, row in ipairs(rows) do
        if row.family == live.family then familyBefore = familyBefore + 1 end
        if row.identity == live.identity then classBefore = classBefore + 1 end
    end

    -- THE CALL. Fire and observe: no answer is read from it, because the client
    -- gives none — only a raise (the call did not run) or a refusal attributed to
    -- our own token (the client would not let us) is an answer at the call site.
    local token = armCall(nil, call)
    collectCalls = collectCalls + 1
    local called
    if attach ~= nil then
        called = pcall(fn, index, attach)
    else
        called = pcall(fn, index)
    end
    local verdict = takeVerdict(token)
    if verdict then
        return collectResult(entry, collectRefuse(verdict, { call = call }),
            { invoicePass = swept, invoiceRowsBefore = sweptBefore })
    end
    if not called then
        return collectResult(entry, collectRefuse("client_refused", { call = call }),
            { invoicePass = swept, invoiceRowsBefore = sweptBefore })
    end

    collectPending = {
        entry = entry,
        call = call,
        token = token,
        family = live.family,
        identity = live.identity,
        familyBefore = familyBefore,
        classBefore = classBefore,
    }
    collectState = "taking"
    return collectResult(entry, nil, {
        outcome = "requested",
        call = call,
        sentence = self:MailCollectOutcomeText("requested"),
        codCopper = live.cod and live.codCopper or nil,
        invoicePass = swept,
        invoiceRowsBefore = sweptBefore,
    })
end

--- Collect the prepared mail. Published for the surface, and reached from a real
--- press: every take call this lane makes needs one. Answers `{ ok, id, outcome =
--- "requested", call, sentence, codCopper? }` once the call is with the server, or
--- `{ ok = false, refusal = { reason, sentence, … } }`; the take's own outcome is
--- settled from the client's next report and read off `MailCollectState()`.
function BBB:MailCollectCommit(prepared)
    ensureRegistered(self)
    return collectCommit(self, prepared)
end

--- Bind a confirm control to this lane's commit. The surface owns the button's look
--- and its arming; this file owns what its press DOES, because the file that empties
--- a mailbox is the file that must be reachable from the press that emptied it.
---
--- `context.prepared` is what `MailCollectPrepare` answered. `context.onResult`, when
--- present, is handed the press's answer (the commit's own table, refusal and all),
--- so a surface can render a refusal's sentence instead of a press that silently did
--- nothing; a raise inside it is contained.
function BBB:MailCollectBindCommit(button, context)
    ensureRegistered(self)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" or type(context.prepared) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = BBB:MailCollectCommit(context.prepared)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

--- A read-only view of the collection lane, for `/bbb verify`, the surface and the
--- harness. Fresh tables only.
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
    return {
        registered = callable(self.ActionAdapter)
            and self:ActionAdapter("mail") ~= nil or false,
        state = collectState,
        armedRows = #collectArmed,
        batch = collectBatch,
        -- A take this lane issued that the client has not answered yet.
        inFlight = collectPending ~= nil,
        -- The client's own predicate, which paces the next press as well.
        commandPending = commandPending() == true,
        takes = collectTakes,
        calls = collectCalls,
        invoicePasses = collectSweeps,
        listeners = listeners,
        evidenceFull = capacity,
        outcome = collectLast and collectLast.outcome or nil,
        lastRefusal = collectRefusal and collectRefusal.reason or nil,
        maxRows = math.floor(tonumber(BBB.MAIL_COLLECT_MAX_ROWS) or 100),
        maxAttachments = math.floor(tonumber(BBB.MAIL_COLLECT_MAX_ATTACHMENTS) or 16),
    }
end
