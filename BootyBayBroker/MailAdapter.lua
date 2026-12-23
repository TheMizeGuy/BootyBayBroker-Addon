-- MailAdapter.lua — the mail family (spec 07 §9.3-9.4): the SEND lane (the recipient
-- rule, the COD clear, the attachment staging, the one `SendMail` attempt and its
-- observation window). The addon takes no mail.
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

-- The most slots one carried bag may claim before its walk reads it as empty.
BBB.MAIL_MAX_SLOTS_SCANNED = BBB.MAIL_MAX_SLOTS_SCANNED or 4096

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
-- and `MAIL_SEND_SUCCESS` for a send (listed first). Our own send confirms on
-- `MAIL_SEND_SUCCESS`, and on `MAIL_SUCCESS` only where the client publishes no other
-- and no take went out since the send. A guided hand-off settles only on
-- `MAIL_SEND_SUCCESS` (`guidedAnswer`).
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
    "mail_window_hidden",
    -- The task, as this build reads it, and the player's own skip list.
    "validation_failed", "plan_stale", "wrong_character", "money_unsupported",
    "attachments_over_cap", "item_ignored",
    -- The recipient rule.
    "recipient_incompatible", "recipient_unverified",
    -- The frame's money state.
    "cod_not_clearable",
    -- The bags, and the staging protocol.
    "item_absent", "qty_short", "stack_unsplit", "variant_mismatch",
    "variant_unresolved", "player_locked", "cursor_stuck", "staging_refused",
    "staging_mismatch",
    -- The send itself; the two that hold a mail made in the game back (localMail.waits).
    "send_in_flight", "inbox_busy", "letter_unfinished", "revalidation_diff", "send_failed",
    "client_refused",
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
    mail_window_hidden = "house_closed",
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
    player_locked = "locally_ignored",
    cursor_stuck = "cursor_stuck",
    staging_refused = "staging_refused",
    staging_mismatch = "staging_mismatch",
    send_in_flight = "throttled",
    inbox_busy = "throttled",
    letter_unfinished = "staging_mismatch",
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

-- The item a click's own refusal for a locked attachment named, for the line under the press,
-- which asks for the sentence by its word alone; cleared at each commit.
local lockedName = nil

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
    mail_window_hidden = function()
        return label("MAIL_SEND_BLOCK_WINDOW_HIDDEN", "the game's mail window is not on screen.")
    end,
    in_combat = function()
        return label("MAIL_SEND_BLOCK_IN_COMBAT", "not while you are in combat.")
    end,
    validation_failed = function()
        return label("MAIL_SEND_BLOCK_VALIDATION_FAILED", "this task is not sendable.")
    end,
    plan_stale = function()
        return label("MAIL_SEND_BLOCK_PLAN_OUT_OF_DATE",
            "your task list is out of date; the next one from the desktop app can load on its own,"
            .. " or right away after a reload.")
    end,
    -- Named where the task names its character (the refusal's diff), as the Logistics bar's
    -- own refusal is (Logistics.lua `LogisticsBlockedText`), and not beside the player's own
    -- name read as another's: an unread name cannot be told from the one the task names.
    wrong_character = function(diff)
        local character = type(diff) == "table" and diff.character or nil
        if type(character) == "string" then
            local name = BBB.SafeEcho(character, 64)
            local okName, player = pcall(BBB.GetPlayerName, BBB)
            local own = (name:match("^([^%-]+)%-") or name):match("^%s*(.-)%s*$")
            if name:find("%S") and okName and type(player) == "string"
                and BBB.FoldCase(own) ~= BBB.FoldCase(player) then
                return BBB.FormatLabel("MAIL_SEND_BLOCK_WRONG_CHARACTER_NAMED",
                    "%s is meant to send this mail.", name)
            end
        end
        return label("MAIL_SEND_BLOCK_WRONG_CHARACTER",
            "another of your characters is meant to send this mail.")
    end,
    money_unsupported = function()
        return label("MAIL_SEND_BLOCK_MONEY_UNSUPPORTED",
            "it carries gold or cash on delivery; send it from the mailbox.")
    end,
    attachments_over_cap = function()
        return label("MAIL_SEND_BLOCK_ATTACHMENTS_OVER_CAP",
            "this mail needs more attachment slots than the mailbox has.")
    end,
    item_ignored = function()
        return label("MAIL_SEND_BLOCK_ITEM_IGNORED",
            "this mail holds an item you skip in every task, so nothing is sent.")
    end,
    recipient_incompatible = function()
        return label("MAIL_SEND_BLOCK_RECIPIENT_INCOMPATIBLE",
            "you cannot mail that character from here.")
    end,
    recipient_unverified = function(diff)
        -- A bare allow entry reaches the sender's own realm alone (allowlisted), so a
        -- recipient not known to be there is allowed by the command with its realm.
        local recipient = type(diff) == "table" and diff.recipient or nil
        if type(recipient) == "table" and recipient.ownRealm == false
            and type(recipient.name) == "string" and type(recipient.realm) == "string"
        then
            return BBB.FormatLabel("MAIL_SEND_BLOCK_RECIPIENT_UNVERIFIED_REALM",
                "that character may be on another realm; allow the name and realm with"
                    .. " /bbb logistics allow %s.",
                BBB.SafeEcho(recipient.name .. "-" .. recipient.realm, MAX_RECIPIENT_BYTES))
        end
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
            "your stacks do not add up to exactly what this mail needs, so split one.")
    end,
    variant_mismatch = function()
        return label("MAIL_SEND_BLOCK_VARIANT_MISMATCH",
            "the stack in that slot is a different version of the item.")
    end,
    variant_unresolved = function()
        return label("MAIL_SEND_BLOCK_VARIANT_UNRESOLVED",
            "the game has not said yet which version of that item this is.")
    end,
    player_locked = function(diff)
        local name = type(diff) == "table" and diff.itemName or nil
        if diff == nil then name = lockedName end
        local words = label("ITEM_LOCK_REASON", "Locked")
        if type(name) == "string" and name ~= "" then
            words = BBB.FormatLabel("MAIL_SEND_BLOCK_LOCKED_ITEM", "Locked: %s", BBB.SafeEcho(name, 64))
        end
        return type(BBB.ItemLockMark) == "function" and BBB.ItemLockMark(words) or words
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
            "the mail window holds other items, so nothing was sent.")
    end,
    send_in_flight = function()
        return label("MAIL_SEND_BLOCK_SEND_IN_FLIGHT",
            "a mail is already on its way; wait for it to finish.")
    end,
    inbox_busy = function()
        return label("MAIL_SEND_BLOCK_INBOX_BUSY", "your mail is still being opened.")
    end,
    letter_unfinished = function()
        return label("MAIL_SEND_BLOCK_LETTER_UNFINISHED",
            "the game's Send tab holds a letter you began; send or clear it first.")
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
            "the game makes you send this mail yourself.")
    end,
}

--- The player-facing sentence for a refusal, or nil for a token outside the closed
--- set. Nil rather than the token itself: a surface that rendered `qty_short` is a
--- surface nobody proof-read, and one that renders nothing is a test failure. `diff` is
--- the refusal's own detail where it has one (a recipient refusal's `{ recipient }`).
function BBB:MailSendRefusalText(reason, diff)
    local entry = type(reason) == "string" and REASON_TEXT[reason] or nil
    if not entry then return nil end
    return entry(diff)
end

--- The sentence the guided-manual arm renders once the attachments are staged and
--- verified and the client will not make the call for us. `name`, of a mail made in the game,
--- is whom to type: nothing else on the screen says it beside the game's own box.
function BBB:MailSendGuidedText(name)
    if type(name) == "string" then
        return BBB.FormatLabel("MAIL_LOCAL_GUIDED", "Attached. On the Send tab, type %s, then Send.",
            BBB.SafeEcho(name, MAX_RECIPIENT_BYTES))
    end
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
    record.sentence = BBB:MailSendRefusalText(record.reason, extra)
    -- `sentence` is overridable and `reason` is not: a caller may say the same
    -- refusal more precisely, and none of them may say a word the wire cannot store.
    for key, value in pairs(extra or {}) do
        if key ~= "reason" and key ~= "wireReason" then record[key] = value end
    end
    return nil, record
end

-- Read "closed": an ABSENT or raising predicate is IN COMBAT, the half the registry and
-- every sibling adapter take: guessing "out of combat" would stage a player's stacks on
-- a client that may be mid-fight with nothing to say the call was refused.
local inCombat = ActionKit.inCombat

-- Is a mailbox answering right now? Feature-detected BY SHAPE at call time and
-- never asserted: a build that cannot see the frame is one whose send it must not
-- arm, which is the fail-closed direction.
local function mailFrameOpen()
    local frame = _G.MailFrame
    if type(frame) ~= "table" or not callable(frame.IsShown) then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and BBB.PlainValue(shown) and true or false
end

-- Where the player stands at a mailbox, and whether Blizzard's mail window, whose Send a
-- guided send waits on, is on the screen. On Retail and WoW Forever the game's own
-- interaction state answers beside the window: another addon may hide the window and keep
-- the mailbox open, and a refusal then names the window rather than a shut mailbox. No task's send
-- goes while the window is hidden (the task list's window gate reads its shown flag), and a
-- guided one needs it on the screen as well; a mail made in the game goes, and while one is armed
-- (`own`) the family answers for it. Elsewhere the window's flag alone.
local mailbox = {}

function mailbox.modern()
    if not callable(BBB.GetGameVersion) then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

function mailbox.at()
    if mailFrameOpen() then return true end
    if not mailbox.modern() then return false end
    local manager, enum = rawget(_G, "C_PlayerInteractionManager"), rawget(_G, "Enum")
    local kinds = type(enum) == "table" and enum.PlayerInteractionType or nil
    if type(manager) ~= "table" or not callable(manager.IsInteractingWithNpcOfType)
        or type(kinds) ~= "table" or kinds.MailInfo == nil then
        return false
    end
    local ok, open = pcall(manager.IsInteractingWithNpcOfType, kinds.MailInfo)
    return ok and BBB.PlainValue(open) == true
end

function mailbox.windowShown()
    if not mailbox.modern() then return mailFrameOpen() end
    return mailFrameOpen() and BBB.OnScreen(_G.MailFrame, false) == true
end

-- A send the player finishes with Blizzard's own Send.
function mailbox.guided()
    return BBB:MailSendMode() == "guided_manual" or not callable(_G.SendMail)
end

--- Whether the player stands at a mailbox, its window in sight or not (Retail and WoW
--- Forever); false on the Classic manifests.
function BBB:MailboxOpen()
    return mailbox.modern() and mailbox.at()
end

--- Whether the game says the player stands at a mailbox whose mail window is out of sight;
--- false on the Classic manifests.
function BBB:MailWindowHidden()
    return mailbox.modern() and mailbox.at() and not mailbox.windowShown()
end

-- The client's own "a mail command is with the server": true, false, or nil where
-- this client publishes no predicate (MailInfoDocumentation.lua publishes it on all
-- six branches).
local function commandPending()
    local ns = _G.C_Mail
    if type(ns) ~= "table" or not callable(ns.IsCommandPending) then return nil end
    local ok, value = pcall(ns.IsCommandPending)
    if not ok or type(value) ~= "boolean" then return nil end
    return value
end

-- The client's frame clock (`GetTime`), or nil: every listener of one event dispatch,
-- and a script hook running inside the same click, reads the same value.
local function frameClock()
    local fn = _G.GetTime
    if not callable(fn) then return nil end
    local ok, value = pcall(fn)
    if not ok or type(value) ~= "number" then return nil end
    return value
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
-- Retail and WoW Forever take the known realm (IdentityRepair.lua's `KnownMarketKey`), so
-- a client that knows none has no scope rather than a placeholder; a name allowed then
-- holds for the session in `allowHeld` and is written once a scope reads.
local function allowScope(self)
    local reader = callable(self.KnownMarketKey) and self.KnownMarketKey or self.GetMarketKey
    if not callable(reader) then return nil end
    local ok, key = pcall(reader, self)
    if not ok or type(key) ~= "string" or key == "" then return nil end
    return key
end

-- The names allowed this session while no scope read: folded key -> spelling as typed.
local allowHeld = { names = {}, order = {} }

function allowHeld.drop(folded)
    allowHeld.names[folded] = nil
    for index = #allowHeld.order, 1, -1 do
        if allowHeld.order[index] == folded then table.remove(allowHeld.order, index) end
    end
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

local foldCase = BBB.FoldCase

-- The comparison form: the client is case-insensitive about a character name and
-- the plan's own spelling is what the player reads, so the STORED key is folded and
-- the rendered value is the name as typed.
local function foldName(name)
    if type(name) ~= "string" then return nil end
    name = name:match("^%s*(.-)%s*$")
    if name == "" or #name > MAX_RECIPIENT_BYTES then return nil end
    return foldCase(name), name
end

-- A realm's comparison form: case-folded, without the spaces and hyphens the
-- client's normalized spelling drops, so "Bloodsail Buccaneers" (the display form)
-- and "BloodsailBuccaneers" (the normalized one) name one realm. An apostrophe goes
-- too: a task list may spell "Kel'Thuzad" with or without it, and no two realms
-- differ by one alone.
local function foldRealm(realm)
    if type(realm) ~= "string" then return nil end
    local folded = foldCase((realm:gsub("[%s%-']", "")))
    if folded == "" then return nil end
    return folded
end

-- The store key for one entry. A BARE entry is the folded name and matches that
-- name on the sender's own realm alone; a REALM-QUALIFIED entry (`Averys-Atiesh`,
-- the form the reserved-word note sends a player named Ed or List to, and the only
-- one that reaches another realm) is split exactly as a recipient is and matches
-- that realm alone.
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

-- One market's names, each key in the fold above: an earlier build lowered ASCII alone,
-- so a key it kept with an accented or Cyrillic capital moves to its folded form, the
-- name already there keeping its place. Nil where the store holds no such market.
local function marketRows(store, scope)
    local rows = scope and store and store[scope]
    if type(rows) ~= "table" then return nil end
    local moved = nil
    for key in pairs(rows) do
        if type(key) == "string" and foldCase(key) ~= key then
            moved = moved or {}
            moved[#moved + 1] = key
        end
    end
    if moved == nil then return rows end
    for _, key in ipairs(moved) do
        local folded = foldCase(key)
        if rows[folded] == nil then rows[folded] = rows[key] end
        rows[key] = nil
    end
    return rows
end

-- The markets whose names the To send list takes (MailLocal.lua), this one's first: its picks are the
-- side's, and WoW Forever files one side's characters under several realm names.
local function sideMarkets(self, store)
    local scope = allowScope(self)
    if scope == nil then return {} end
    local _, region = pcall(self.GetUploadRegionKey, self)
    local function sideOf(market)
        local realm, faction = tostring(market):match("^(.+)%-(%a+)$")
        if realm == nil or not callable(self.CharacterSide) then return nil end
        local ok, _, side = pcall(self.CharacterSide, self, tostring(region) .. "/" .. realm .. "/x", faction)
        return ok and side or nil
    end
    local mine, others = sideOf(scope), {}
    for market in pairs(mine and store or {}) do
        if market ~= scope and sideOf(market) == mine then others[#others + 1] = market end
    end
    table.sort(others)
    table.insert(others, 1, scope)
    return others
end

-- This market's names, with `side` the whole side's; nil where the store holds none.
local function allowRows(self, side)
    local store = allowStore(self)
    if not side then return marketRows(store, allowScope(self)) end
    local all = nil
    for _, market in ipairs(sideMarkets(self, store)) do
        for key, value in pairs(marketRows(store, market) or {}) do
            all = all or {}
            if all[key] == nil then all[key] = value end
        end
    end
    return all
end

-- A name came onto or off the list with no client event to say so: the Mail section's
-- rows read it, so the refusal the player just answered goes at once.
local function allowChanged(self)
    if callable(self.MailLocalChanged) then pcall(self.MailLocalChanged, self) end
    if callable(self.LogisticsSectionChanged) then
        pcall(self.LogisticsSectionChanged, self, "mail")
    end
end

-- The write an allow makes on a named scope: true, or false and the closed word.
function allowHeld.add(self, scope, folded, typed)
    local store = allowStore(self)
    if not store then return false, "store_unreadable" end
    local rows = marketRows(store, scope)
    if type(rows) ~= "table" then
        -- A market the store does not hold yet takes a market slot, and past the bound
        -- the write is refused: a list the player wrote is never emptied to make room.
        local markets = math.max(1,
            math.floor(tonumber(BBB.MAIL_ALLOWED_RECIPIENT_MARKETS_MAX) or 20))
        if marketCount(store) >= markets then return false, "markets_full" end
        rows = {}
        store[scope] = rows
    end
    if rows[folded] ~= nil then return true, "already" end
    local cap = math.max(1, math.floor(tonumber(BBB.MAIL_ALLOWED_RECIPIENTS_MAX) or 24))
    if nameCount(rows) >= cap then return false, "full" end
    rows[folded] = typed
    allowChanged(self)
    return true
end

-- Write the session's held names once a scope reads, in the order they were allowed; one
-- the store refuses stays held and still applies. Answers how many it wrote.
function allowHeld.land(self)
    if #allowHeld.order == 0 then return 0 end
    local scope = allowScope(self)
    if not scope then return 0 end
    local allowed, landed = {}, 0
    for index, folded in ipairs(allowHeld.order) do allowed[index] = folded end
    for _, folded in ipairs(allowed) do
        if allowHeld.add(self, scope, folded, allowHeld.names[folded]) then
            allowHeld.drop(folded)
            landed = landed + 1
        end
    end
    return landed
end

--- Every allowed recipient on this realm-faction, with `side` on every realm of this side too, as
--- the names the player typed, sorted. A FRESH array: a caller cannot empty the store by holding its
--- list.
function BBB:MailRecipientAllowlist(side)
    local out = {}
    allowHeld.land(self)
    for _, folded in ipairs(allowHeld.order) do out[#out + 1] = allowHeld.names[folded] end
    local rows = allowRows(self, side == true)
    if type(rows) ~= "table" then
        table.sort(out)
        return out
    end
    for key, value in pairs(rows) do
        if type(value) == "string" and allowHeld.names[key] == nil then out[#out + 1] = value end
    end
    table.sort(out)
    return out
end

--- Allow one recipient on this realm-faction. Returns true (and `already` where the list
--- held the name in any spelling), or false plus a closed word (`invalid_name`,
--- `no_scope`, `store_unreadable`, `full`, `markets_full`).
--- On a client that knows no realm yet the name holds for the session (`allowHeld`):
--- true and `session`.
function BBB:AllowMailRecipient(name)
    local folded, typed = allowKeyOf(name)
    if not folded then return false, "invalid_name" end
    local scope = allowScope(self)
    if not scope then
        if not callable(self.KnownMarketKey) then return false, "no_scope" end
        if allowHeld.names[folded] ~= nil then return true, "already" end
        allowHeld.names[folded] = typed
        allowHeld.order[#allowHeld.order + 1] = folded
        allowChanged(self)
        return true, "session"
    end
    allowHeld.land(self)
    return allowHeld.add(self, scope, folded, typed)
end

--- Forget one allowed recipient, on every realm of this side, whose names the To send list offers. True
--- when a row was removed.
function BBB:ForgetMailRecipient(name)
    local folded = allowKeyOf(name)
    if not folded then return false end
    -- A name held this session may also stand in the store: the revocation reaches both.
    local held = allowHeld.names[folded] ~= nil
    if held then
        allowHeld.drop(folded)
        allowChanged(self)
    end
    -- A qualified entry recorded before the key split the realm off was stored
    -- under its whole folded spelling; it matched nothing then, and it is still
    -- the player's to remove.
    local store, legacy, stored = allowStore(self), foldName(name), false
    for _, market in ipairs(sideMarkets(self, store)) do
        local rows = marketRows(store, market)
        if rows ~= nil and (rows[folded] ~= nil or (legacy ~= nil and rows[legacy] ~= nil)) then
            rows[folded], stored = nil, true
            if legacy ~= nil then rows[legacy] = nil end
            -- A market left with no names goes whole, an earlier build's stamp and all: kept,
            -- it would hold a slot of the market bound for no name at all, and emptying one's
            -- names is how a player makes room for another market.
            if nameCount(rows) == 0 then store[market] = nil end
        end
    end
    if stored then allowChanged(self) end
    return held or stored
end

-- Whether the player allowed this recipient here. `realm` is the realm the plan
-- named, or nil for a bare recipient — which is a character on the SENDER's own
-- realm, so a qualified entry for either spelling of that realm matches it.
-- `ownRealm` says the recipient is on that realm, the only place a bare entry reaches; `side` that a
-- name allowed on any realm of this side counts.
local function allowlisted(self, name, realm, sender, ownRealm, side)
    allowHeld.land(self)
    local rows = allowRows(self, side)
    if type(rows) ~= "table" then
        if next(allowHeld.names) == nil then return false end
        rows = {}
    end
    local held = allowHeld.names
    local bare = allowKey(name, nil)
    if bare == nil then return false end
    if ownRealm and (rows[bare] ~= nil or held[bare] ~= nil) then return true end
    local realms = { realm }
    if realm == nil and type(sender) == "table" then
        realms = { sender.realm, sender.displayRealm }
    end
    for index = 1, 2 do
        local key = realms[index] and allowKey(name, realms[index]) or nil
        if key ~= nil and (rows[key] ~= nil or held[key] ~= nil) then return true end
    end
    return false
end

--- IdentityRepair.lua's pass once the realm is known (`ctx` is its context): the
--- session's held names are written, and on an established identity the list an earlier
--- build kept under the placeholder market is settled where no other realm of this faction
--- could have been meant (`ctx.marketDecidable`). An entry is a permission to send, and
--- that evidence is not enough to grant one: a realm-qualified name, which reaches its
--- own realm alone, joins this market's (this market's spelling kept for a name both hold,
--- a name past the bound staying where it was), and a bare name, which would reach this
--- realm, is dropped for the player to allow again, and so is one qualified by the
--- placeholder, which reaches no realm. Answers how many names it wrote, moved or dropped.
function BBB:MailAllowRepairRealmKey(ctx)
    local count = allowHeld.land(self)
    if type(ctx) ~= "table" or ctx.legacy ~= true or type(ctx.market) ~= "string"
        or type(ctx.placeholderMarket) ~= "string" or ctx.placeholderMarket == ctx.market then
        return count
    end
    local store = select(2, pcall(function() return self.db.global.mailAllowedRecipients end))
    local from = type(store) == "table" and store[ctx.placeholderMarket] or nil
    if type(from) ~= "table" or not ctx.marketDecidable then return count end
    local to = store[ctx.market]
    if to == nil then
        to = {}
        store[ctx.market] = to
    end
    if type(to) ~= "table" then return count end
    local cap = math.max(1, math.floor(tonumber(BBB.MAIL_ALLOWED_RECIPIENTS_MAX) or 24))
    local names = nameCount(to)
    for key, value in pairs(from) do
        if type(key) == "string" and (not key:find("-", 1, true)
            or key:find("%-unknownrealm$")) then
            from[key] = nil
            count = count + 1
        elseif key ~= ALLOW_STAMP_KEY and (to[key] ~= nil or names < cap) then
            if to[key] == nil then
                to[key] = value
                names = names + 1
            end
            from[key] = nil
            count = count + 1
        end
    end
    if nameCount(from) == 0 then store[ctx.placeholderMarket] = nil end
    if nameCount(to) == 0 then store[ctx.market] = nil end
    allowChanged(self)
    return count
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

-- Whether a recipient's realm half is the sender's own realm: a bare recipient is, and
-- a qualified one only where it folds to a spelling of that realm this client read, so
-- an unreadable realm confirms nothing.
local function onSenderRealm(realm, sender)
    if realm == nil then return true end
    local folded = foldRealm(realm)
    return folded ~= nil
        and (folded == foldRealm(sender.realm) or folded == foldRealm(sender.displayRealm))
end

-- Is this name a character THIS account has actually observed, on this realm and
-- faction? Read from `db.global.characters`, which every capture writes, and never
-- from the chunk's own `recipientIsOwnCharacter` boolean. A realm this client cannot
-- read matches no record that names one.
local function registryVerified(self, name, sender)
    if type(name) ~= "string" or name == "" then return false end
    if not callable(self.GlobalTable) then return false end
    local ok, chars = pcall(self.GlobalTable, self, "characters")
    if not ok or type(chars) ~= "table" then return false end
    local folded = foldCase(name)
    for key, entry in pairs(chars) do
        -- A row the player forgot speaks for nobody, unless the name is still one of theirs: then
        -- it is an older record of that character (OwnCharacters.lua).
        if type(entry) == "table" and type(entry.name) == "string" and foldCase(entry.name) == folded
            and not (callable(self.CharacterForgotten) and self:CharacterForgotten(key)
                and not self:IsOwnCharacter(entry.name)) then
            local realmOk = entry.normalizedRealm == nil
                or onSenderRealm(entry.normalizedRealm, sender)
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
-- `{ name, realm, registryVerified, assumed, ownRealm }`.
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
    -- triple is the sender's own, so it would pass for exactly that stranger. Either
    -- way a recipient off the sender's realm is never verified by its name alone.
    local ownRealm = onSenderRealm(realm, sender)
    detail.ownRealm = ownRealm
    if not detail.assumed then
        if not ownRealm and sender.realm ~= nil and sender.displayRealm ~= nil then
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
        detail.registryVerified = ownRealm and registryVerified(self, name, sender)
        if detail.registryVerified then return "own_character", detail end
    end

    if allowlisted(self, name, realm, sender, ownRealm) then return "allowlisted", detail end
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
    if not (mailbox.own and mailbox.at() or mailFrameOpen()) then
        return { available = false, reason = "frame_closed", generation = "n/a" }
    end
    return { available = true, reason = "ok", generation = "n/a" }
end

-- The variant the link names, or nil plus `false` when it names none the wire's key
-- grammar can carry, and a third answer: whether the client handed over a link this
-- file could read at all (a slot without one is the only one the game "has not said"
-- about). An itemID-only match is never the answer: on random-suffix greens it would
-- mail one variant in place of another, and the wire's key tuple has one id cell for
-- exactly that reason. `whole`, for a mail made in the game: no plan names its items, so the
-- version is all its link says (Containers.LinkVersionText), a green's bonus ids included.
local function linkParser(whole)
    local containers = BBB.Containers
    local parser = containers and (whole and containers.LinkVersionText or containers.ParseItemLink)
    return callable(parser) and parser or nil
end

local function variantOf(link, whole)
    local parser = linkParser(whole)
    if parser == nil then return nil, false, false end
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

-- How many slots a read of the outgoing mail walks: every slot the client sends, whatever
-- bounds the wire's items, since an item the player put past that bound still goes with the
-- mail. Never fewer than the wire's twelve; a client's count is believed up to 32.
local function sendSlotCount(cap)
    local n = math.max(cap or attachmentCap(), 12)
    local live = tonumber(_G.ATTACHMENTS_MAX_SEND)
    if live and live >= 1 then n = math.max(n, math.floor(math.min(live, 32))) end
    return n
end

-- The variant a STAGED slot's own link names, read the way the pickup check reads a
-- bag slot's: through `Containers.ParseItemLink`, and `false` for "not read" where
-- the client handed over no link, the parser could not read the one it did, or the
-- link names another item than the slot's own id.
local function stagedVariant(link, itemId, whole)
    local parser = linkParser(whole)
    if parser == nil or itemId == nil then return nil, false end
    local id, variant, representable = parser(link)
    if id == nil or id ~= itemId then return nil, false end
    return variant, representable and true or false
end

-- Every slot the outgoing mail holds, read as a set, each with the variant its own link
-- names (`GetSendMailItem` names no suffix). Nil where the client publishes no readable
-- slot or slot link, the one state this lane cannot work in. `whole` as variantOf reads it.
local function stagedSlots(cap, whole)
    local get, linkOf = _G.GetSendMailItem, _G.GetSendMailItemLink
    if not callable(get) or not callable(linkOf) then return nil end
    local rows = {}
    for index = 1, cap do
        local ok, name, itemID, _, count = pcall(get, index)
        if ok and name ~= nil then
            local itemId = tonumber(itemID)
            local variant, variantKnown = nil, false
            local linked, link = guarded(linkOf, index)
            if linked then variant, variantKnown = stagedVariant(link, itemId, whole) end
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
    local candidates, picks, taken, total, heldTotal = {}, {}, 0, 0, 0
    local unreadable, unnamed, wrongVariant = false, false, false
    local scratch = {}
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        -- A count that raises, or is no count, reaches the caller's containment rather than
        -- reading as an empty bag ("not in your bags" would be a wrong sentence); so does a
        -- count past the bound, which no bag has.
        local okCount, raw = pcall(api.slots, bag)
        if not okCount then error(raw, 0) end
        local slots = tonumber(raw) or 0
        if slots ~= slots or slots > BBB.MAIL_MAX_SLOTS_SCANNED then
            error("a bag size the game should not answer", 0)
        end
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
                elseif BBB.Containers.playerHeld(bag, slot) then
                    heldTotal = heldTotal + count
                else
                    total = total + count
                    local pick = {
                        bag = bag, slot = slot, count = count,
                        itemId = itemId, variant = variant, link = link,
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
    if heldTotal > 0 and total + heldTotal >= want then return nil, "player_locked", total end
    if total + heldTotal > 0 then return nil, "qty_short", total + heldTotal end
    if unreadable then return nil, "variant_unresolved" end
    if unnamed then return nil, "variant_unresolved", nil, unnamedVersionText() end
    if wrongVariant then return nil, "variant_mismatch" end
    return nil, "item_absent"
end

-- ── The plan side ───────────────────────────────────────────────────────────

local taskRecord = ActionKit.taskRecord

-- The validated `action` block for a uid, through the one reachable route, plus the
-- choke's own refusal word, and on `wrong_character` the refusal's diff naming the
-- character the task list gave the task to, where it names one. An absent accessor is
-- `adapter_unsupported`, not `plan_stale`: no sync would fix it.
local function freshAction(self, uid)
    if not callable(self.WorkflowActionTask) then return nil, "adapter_unsupported" end
    local ok, action, reason = pcall(self.WorkflowActionTask, self, uid)
    if not ok then return nil, "plan_stale" end
    if type(action) ~= "table" then
        if reason == "adapter_disabled" then return nil, "adapter_disabled" end
        if reason == "adapter_unsupported" then return nil, "adapter_unsupported" end
        if reason == "house_closed" then
            return nil, mailbox.at() and "mail_window_hidden" or "mailbox_closed"
        end
        if reason == "in_combat" then return nil, "in_combat" end
        if reason == "wrong_character" then
            local task = taskRecord(self, uid)
            local character = type(task) == "table" and task.assignedCharacter or nil
            return nil, "wrong_character",
                type(character) == "string" and { character = character } or nil
        end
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
    if was.bodyText ~= now.bodyText then return "bodyText" end
    if was.itemCount ~= now.itemCount then return "items" end
    for index, text in ipairs(was.items) do
        if now.items[index] ~= text then return "items" end
    end
    return nil
end

-- The client's own name for each version a prepare's staging picked, by variant key: the
-- link text of the first stack it picked of that version.
local function stagedNames(staging)
    local names = {}
    if type(staging) ~= "table" then return names end
    for _, picks in ipairs(staging) do
        local pick = type(picks) == "table" and picks[1] or nil
        local link = type(pick) == "table" and pick.link or nil
        if pick ~= nil and pick.variant ~= nil and type(link) == "string" then
            local name = link:match("|h%[(.-)%]|h")
            if name ~= nil and name ~= "" then
                names[variantKey(pick.itemId, pick.variant)] = name
            end
        end
    end
    return names
end

--- What a mail carries, as its confirmation shows it and the press's re-check compares
--- it: the recipient, the subject, the body, and one row per item and version in the
--- task's order (`{ itemId, variant, qty, key, name }`, the entries of one key summed, as
--- the staging plans them; `name` is the client's own for a version a prepare's staging
--- picked). `source` is a `MailSendPrepare` record or a validated `action` block; one of
--- these records is answered as itself, and anything else is nil.
function BBB:MailSendContents(source)
    if type(source) ~= "table" then return nil end
    if type(source.attachments) == "table" then return source end
    local items = source.items
    if type(items) ~= "table" then return nil end
    if type(items[1]) ~= "table" or items[1].itemId == nil then
        items = readItems(source)
        if not items then return nil end
    end
    local rows, byKey = {}, {}
    local names = stagedNames(source.staging)
    for _, item in ipairs(items) do
        local key = variantKey(item.itemId, item.variant)
        local row = byKey[key]
        if row == nil then
            row = { itemId = item.itemId, variant = item.variant, qty = 0, key = key,
                name = names[key] }
            byKey[key] = row
            rows[#rows + 1] = row
        end
        row.qty = row.qty + (tonumber(item.qty) or 0)
    end
    local subject, body = source.subject, source.bodyText
    return {
        recipient = type(source.recipient) == "string" and source.recipient or nil,
        subject = type(subject) == "string" and subject or nil,
        bodyText = type(body) == "string" and body ~= "" and body or nil,
        attachments = rows,
    }
end

--- Of the mail tasks `taskUids` names, the set the lock alone stands in the way of, at a
--- mailbox or away from one: for some item the stacks the player has not locked fall short of
--- what the mail carries, and the locked ones would make it up. The Mail section leaves these
--- out; the send still refuses them.
function BBB:MailHeldOnly(taskUids)
    local out = {}
    if type(taskUids) ~= "table" or not callable(self.WorkflowTaskIdentity) then return out end
    for _, uid in ipairs(taskUids) do
        local ok, identity = pcall(self.WorkflowTaskIdentity, self, uid)
        local items = ok and type(identity) == "table" and readItems(identity) or nil
        local groups, order = {}, {}
        for _, item in ipairs(items or {}) do
            local key = item.itemId .. "|" .. tostring(item.variant)
            if groups[key] == nil then
                groups[key] = { itemId = item.itemId, variant = item.variant, qty = 0 }
                order[#order + 1] = groups[key]
            end
            groups[key].qty = groups[key].qty + item.qty
        end
        for _, group in ipairs(order) do
            local read, picks, reason = pcall(stacksFor, group.itemId, group.variant, group.qty)
            if read and picks == nil and reason == "player_locked" then
                out[uid] = true
                break
            end
        end
    end
    return out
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
        if capability.reason == "frame_closed" then
            return refuse(mailbox.at() and "mail_window_hidden" or "mailbox_closed")
        end
        return refuse("adapter_unsupported")
    end
    if inCombat("closed") then return refuse("in_combat") end

    local action, chokeReason, chokeDiff = freshAction(self, uid)
    if not action then
        -- The diff is handed on beside the record, as the recipient refusal's is below.
        local _, record = refuse(chokeReason or "plan_stale", chokeDiff)
        return nil, record, chokeDiff
    end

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
        -- The detail is handed on beside the record, as a refusal's diff, so the bar's
        -- sentence names the command that allows this recipient.
        local extra = { recipient = detail }
        local _, record = refuse("recipient_unverified", extra)
        return nil, record, extra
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

-- How many take calls the client has made, as MailHistory.lua's take hooks count them
-- (this file hooks no mail call), or nil where that count is not published.
local function takesMade()
    if not callable(BBB.MailTakesMade) then return nil end
    local ok, count = pcall(BBB.MailTakesMade, BBB)
    if not ok then return nil end
    return tonumber(count)
end

-- Whether a take went out since `mark` (a `takesMade` reading): a take reports with
-- MAIL_SUCCESS and MAIL_FAILED too, so after one those names are not the send's alone.
local function takenSince(mark)
    local now = takesMade()
    return mark ~= nil and now ~= nil and now ~= mark
end

-- ── A mail made in the game ─────────────────────────────────────────────────
--
-- The Mail page's own list (MailLocal.lua, Retail and WoW Forever) hands over the very stacks it
-- showed, with no task behind them: no receipt and no ledger row is written for one, as for a mail
-- the player sends by hand, and only the sent list keeps it.
local localMail = {
    -- How long after a take the inbox may still be handing the next one over.
    TAKE_SECONDS = 1,
    -- What the last press left on the game's Send tab, which keeps the attachments of a mail that
    -- did not go: `{ items, slots }`, the stacks as read there and the bag slots they lie in.
    left = nil,
    -- The last mail made in the game that was given up on before the game answered, until it does, a
    -- new visit begins or another mail is sent (MailLocalLate).
    late = nil,
}

-- How many SendMail calls the client has had, whoever made them, or nil where nothing counts them.
function localMail.sendsMade()
    local ok, count = pcall(BBB.MailSendsMade, BBB)
    return ok and tonumber(count) or nil
end

-- The stacks standing on the Send tab, which lie in the bag slots `slots`, or nil for an empty one.
function localMail.onTab(slots, cap)
    local rows = stagedSlots(sendSlotCount(cap), true)
    if rows == nil or #rows == 0 then return nil end
    local items = {}
    for index, row in ipairs(rows) do
        if row.itemId == nil or not row.variantKnown then return nil end
        items[index] = { itemId = row.itemId, variant = row.variant, qty = row.qty }
    end
    return { items = items, slots = slots }
end

-- The bag slots of a mail's stacks, keyed "bag.slot".
function localMail.slotsOf(prepared)
    local slots = {}
    for _, pick in ipairs(prepared.staging[1]) do slots[pick.bag .. "." .. pick.slot] = true end
    return slots
end

-- Those stacks while the tab still holds them and nothing else, or nil.
function localMail.attached()
    if localMail.left == nil then return nil end
    local rows = stagedSlots(sendSlotCount(attachmentCap()), true)
    if rows == nil or stagedVerdict(rows, localMail.left.items) ~= nil then localMail.left = nil end
    return localMail.left
end

-- Take what presses of ours attached off the tab again, back to the bags it never left: another mail's
-- before the stacks of `prepared` go on, and its own where it stopped short of the game. A stack the
-- player locked since comes off with the rest, or his next letter would take it along; only a mail that
-- itself names a locked one touches nothing. Answers whether the tab is empty: what will not come off
-- is still known as ours.
function localMail.putBack(prepared, cap)
    if not prepared.tab then
        for _, pick in ipairs(prepared.staging[1]) do
            if BBB.Containers.playerHeld(pick.bag, pick.slot) then return false end
        end
        if localMail.attached() == nil then return false end
    end
    local slots = localMail.left and localMail.left.slots or localMail.slotsOf(prepared)
    for index = sendSlotCount(cap), 1, -1 do guarded(_G.ClickSendMailItemButton, index, true) end
    local rows = stagedSlots(sendSlotCount(cap), true)
    local empty = rows ~= nil and #rows == 0
    localMail.left = not empty and localMail.onTab(slots, cap) or nil
    return empty
end

-- Who a local mail may go to: one of the player's characters on this side, or a name the player
-- allowed.
function localMail.verdict(self, recipient)
    if callable(self.OwnCharacterNamed) then
        local ok, own = pcall(self.OwnCharacterNamed, self, recipient)
        if ok and type(own) == "table" and not own.self then return "own_character" end
    end
    local name, realm = splitRecipient(recipient)
    if name == nil then return "unverified" end
    local sender = senderIdentity(self)
    if allowlisted(self, name, realm, sender, onSenderRealm(realm, sender), true) then return "allowlisted" end
    return "unverified"
end

local function boxText(name)
    local box = rawget(_G, name)
    if type(box) ~= "table" or not callable(box.GetText) then return nil end
    local ok, value = pcall(box.GetText, box)
    value = ok and BBB.PlainValue(value) or nil
    return type(value) == "string" and value:find("%S") and value or nil
end

-- Blizzard's own money box (`SendMailMoney`), which its Send applies as a COD or as
-- money right before `SendMail` and resets only when MAIL_SEND_SUCCESS arrives; nil
-- where this client does not show it to us.
local function moneyBoxCopper()
    local box, read = _G.SendMailMoney, _G.MoneyInputFrame_GetCopper
    if box == nil or not callable(read) then return nil end
    local ok, value = pcall(read, box)
    if not ok then return nil end
    return tonumber((BBB.PlainValue(value)))
end

-- Whether the game's Send tab holds a letter the player began, which the game empties after any mail
-- leaves: a name, words, gold or a charge typed, or items no press here attached. A subject the game
-- wrote itself for an attached item is none.
function localMail.begun()
    if boxText("SendMailNameEditBox") or boxText("SendMailBodyEditBox") then return true end
    if (moneyBoxCopper() or 0) > 0 then return true end
    local subject, frame = boxText("SendMailSubjectEditBox"), rawget(_G, "SendMailFrame")
    if subject ~= nil
        and subject ~= (type(frame) == "table" and BBB.PlainValue(rawget(frame, "previousItem")) or nil) then
        return true
    end
    local rows = stagedSlots(sendSlotCount(attachmentCap()), true)
    return rows ~= nil and #rows > 0 and localMail.attached() == nil
end

-- Whether letters are being taken out of the mailbox: a send between two takes is dropped by the client
-- without a word, whoever takes and whichever list made the mail.
function localMail.taking()
    if commandPending() == true then return true end
    if not callable(BBB.MailVisitSummary) then return false end
    local ok, _, _, _, moved = pcall(BBB.MailVisitSummary, BBB)
    local now = frameClock()
    return ok and tonumber(moved) ~= nil and now ~= nil and now - moved < localMail.TAKE_SECONDS
end

-- Whether the mail command the client still has with the server is a send of ours that was given up on.
function localMail.unanswered()
    local row = localMail.late
    return row ~= nil and commandPending() == true and row.sends ~= nil
        and localMail.sendsMade() == row.sends and not takenSince(row.takesAtSend)
end

-- What a local mail waits for now, in the refusals' words, or nil: first what no wait ends, the send
-- switched off or a client whose Send tab cannot be read.
function localMail.waits()
    if callable(BBB.ActionFamilyEnabled) then
        local ok, enabled = pcall(BBB.ActionFamilyEnabled, BBB, "mail")
        if not latched and (not ok or enabled ~= true) then return "adapter_disabled" end
    end
    if latched then return "adapter_unsupported" end
    if attempt ~= nil and not attempt.done then return "send_in_flight" end
    if not mailbox.at() then return "mailbox_closed" end
    if mailbox.guided() and not mailbox.windowShown() then return "mail_window_hidden" end
    if localMail.unanswered() then return "send_in_flight" end
    if localMail.taking() then return "inbox_busy" end
    if localMail.begun() then return "letter_unfinished" end
    return nil
end

--- What a mail of the Mail page's own list waits for now, in the words MailSendRefusalText says, or
--- nil where one press sends it.
function BBB:MailLocalHeld()
    return localMail.waits()
end

--- The bag slots of the stacks the last such mail left on the game's Send tab, keyed "bag.slot": in
--- use, and still the list's to send. Nil where the tab holds none of them.
function BBB:MailLocalAttached()
    local left = localMail.attached()
    return left and left.slots or nil
end

-- The goods, by the keys of their stacks, whose units the outgoing mail holds fewer of than `items`
-- asks for.
function localMail.missing(rows, items)
    local held, out = {}, {}
    for _, row in ipairs(rows) do
        if row.itemId ~= nil and row.variantKnown then
            local key = localMail.keyOf(row.itemId, row.variant)
            held[key] = (held[key] or 0) + (row.qty or 0)
        end
    end
    for _, item in ipairs(items) do
        if (held[item.key] or 0) < item.qty then out[#out + 1] = item.key end
    end
    return out
end

-- An item and its version as one key, the form MailLocal.lua keys its stacks by.
function localMail.keyOf(itemId, variant)
    return "i:" .. itemId .. (variant and (":" .. variant) or "")
end

-- `mail` of the Mail page's own list as the record the commit sends, or nil and the refusal's own
-- record. The stacks are attached as they are: the commit proves each again.
function localMail.prepare(self, mail)
    local stacks = type(mail) == "table" and mail.stacks or nil
    if type(stacks) ~= "table" or #stacks == 0 or type(mail.recipient) ~= "string"
        or type(mail.subject) ~= "string" or mail.subject == "" then
        return refuse("validation_failed")
    end
    local waits = localMail.waits()
    if waits ~= nil then return refuse(waits) end
    local capability = self:MailSendCapability()
    if not capability.available and capability.reason ~= "frame_closed" then
        return refuse("adapter_unsupported")
    end
    if inCombat("closed") then return refuse("in_combat") end
    local verdict = localMail.verdict(self, mail.recipient)
    if verdict == "unverified" then return refuse("recipient_unverified") end
    local cap = attachmentCap()
    if #stacks > cap then return refuse("attachments_over_cap", { have = cap, want = #stacks }) end
    local items, byKey, picks, names = {}, {}, {}, {}
    for index, stack in ipairs(stacks) do
        local variant, representable = variantOf(stack.link, true)
        if not representable then return refuse("variant_unresolved") end
        local key = localMail.keyOf(stack.itemId, variant)
        local item = byKey[key]
        if item == nil then
            item = { itemId = stack.itemId, variant = variant, qty = 0, key = key }
            byKey[key] = item
            items[#items + 1] = item
        end
        item.qty = item.qty + stack.count
        picks[index] = { bag = stack.bag, slot = stack.slot, count = stack.count, itemId = stack.itemId,
            variant = variant, link = stack.link }
    end
    for index, item in ipairs(items) do names[index] = ("%s x%d"):format(item.key, item.qty) end
    return {
        family = "mail", isLocal = true, recipient = mail.recipient, recipientVerdict = verdict,
        subject = mail.subject, items = items, staging = { picks }, attachmentCap = cap,
        confirm = { recipient = mail.recipient, codCopper = 0, attachMoneyCopper = 0,
            subject = mail.subject, bodyText = "", itemCount = #items, items = names },
        mode = self:MailSendMode(),
    }
end

-- Arm the record and make the one call: the commit's answer, or nil, the word that stopped it and
-- the refusal's record where it is the send lane's.
function localMail.send(self, prepared)
    self:DescribeAction("mail")
    local token, word = self:ArmAction("mail", prepared)
    if not token and word == "player_executes" then
        -- The registry's default hands a mail to the player; pressed for one of its own, the lane tries
        -- the call, and hands over by itself what the game refuses.
        self:UpgradeActionMechanism("mail")
        self:DescribeAction("mail")
        token, word = self:ArmAction("mail", prepared)
    end
    if not token then return nil, word end
    local ran, answer = self:CommitAction("mail", token)
    if ran and type(answer) == "table" and answer.ok == true then return answer end
    local stop = ran and type(answer) == "table" and answer.refusal or nil
    -- Nothing of a mail that never reached the game stays on its Send tab, where a letter the player
    -- writes next would take it along.
    if prepared.tab and attempt == nil and not (stop and stop.reason == "send_failed") then
        localMail.putBack(prepared, prepared.tab)
    end
    if not ran then return nil, answer end
    return nil, stop and stop.reason or "commit_failed", stop
end

--- Send `mail` of the Mail page's own list, `{ recipient, subject, stacks = { { bag, slot, itemId,
--- link, count } } }`, inside the player's click. Answers what the commit did (`mode`, and the
--- `sentence` where the player sends it by hand), or nil, the word that stopped it and the refusal's
--- own record; its `missing` holds the keys of the stacks the game would not attach.
function BBB:MailLocalSend(mail)
    ensureRegistered(self)
    local prepared, refusal = localMail.prepare(self, mail)
    if prepared == nil then return nil, refusal and refusal.reason, refusal end
    mailbox.own = true
    local ok, answer, word, stop = pcall(localMail.send, self, prepared)
    mailbox.own = nil
    if not ok then return nil, "commit_failed" end
    return answer, word, stop
end

-- A mail made in the game that left, for the Sent list and the letters on their way.
function localMail.record(self, row)
    if not callable(self.RecordMailSent) then return end
    pcall(self.RecordMailSent, self, { recipient = row.recipient, subject = row.subject, items = row.items })
end

--- What the game says after the list's last mail was given up on without an answer (MailLocal.lua hears
--- it): MAIL_SEND_SUCCESS or MAIL_FAILED, with no send since, settle it now, and a mail that went is
--- recorded. Any other event ends the wait for its answer, unless the game still has a command to answer.
function BBB:MailLocalLate(event)
    local row = localMail.late
    if row == nil then return end
    if event == "MAIL_SEND_SUCCESS" or event == "MAIL_FAILED" then
        if row.sends == nil or localMail.sendsMade() ~= row.sends then return end
        if event == "MAIL_FAILED" and takenSince(row.takesAtSend) then
            -- One failure answers one take.
            row.takesAtSend = row.takesAtSend + 1
            return
        end
        localMail.late = nil
        if event == "MAIL_SEND_SUCCESS" then localMail.record(self, row) end
        if callable(self.MailLocalSettled) then
            pcall(self.MailLocalSettled, self, event == "MAIL_FAILED" and "failed" or "confirmed", row.recipient)
        end
    elseif commandPending() ~= true then
        localMail.late = nil
    end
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
    local held = stagedSlots(sendSlotCount(row.attachmentCap), row.isLocal)
    if held == nil then return false end
    if #held == 0 then return "empty" end
    return stagedVerdict(held, row.items)
end

-- The player's press of Blizzard's Send (`SendMailMailButton`, whose click runs
-- MailFrame.lua's `SendMailFrame_SendMail`; the To: field resets only on
-- MAIL_SEND_SUCCESS): a script post-hook on that click reads the recipient at the press
-- and writes nothing, never a secure forward or a `hooksecurefunc` on a protected call.
-- Installed once per button; a guided hand-off listens to the first press after it.
local pressHookedOn = nil

-- The hand-off's own reading of the frame on each MAIL_SEND_INFO_UPDATE until the press:
-- whether the player changed what it verified. A frame emptying while a mail command is
-- with the server is the send taking it after a seen press, or where no press can be seen;
-- before a press the hook would see, that command is a take and the player emptied it.
-- Each reading keeps its frame clock beside the last one from an earlier frame, since a
-- reading in the press's own frame is the send's, which `notePress` sets aside.
local function noteFrameChange(row)
    if row.mode ~= "guided_manual" or (row.sendSeen and not row.pressStale) then return end
    local verdict = frameVerdict(row)
    if verdict == false then return end
    if verdict == "empty" and (row.sendSeen or pressHookedOn == nil) and commandPending() == true then
        return
    end
    local now = frameClock()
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
    row.pressStale = nil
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

-- One of the outgoing mail's money fields as the client reports it, or nil.
local function sendMoneyField(fn)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn)
    if not ok then return nil end
    return tonumber(value)
end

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
    if not row or row.mode ~= "guided_manual" or (row.sendSeen and not row.pressStale) then
        return
    end
    local typed = recipientField()
    -- An empty To: field sends nothing — the client refuses it at the mailbox — so
    -- it is no send in flight, and the hand-off keeps waiting for the real press.
    if typed ~= nil and not typed:match("%S") then return end
    -- A stale press's mail may still be what the mailbox answers next, so its reading
    -- that the mail was not this task's holds over the press read afresh.
    local carried = row.pressStale and row.sendForeign
    row.sendSeen = true
    row.pressStale = nil
    row.sendForeign = nil
    row.dialogGrace = nil
    row.takesAtPress = takesMade()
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
        local now = frameClock()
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
    if carried then row.sendForeign = true end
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
    for index = 1, sendSlotCount(row.attachmentCap) do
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
        -- secure-transfer dialog for a mail, can be declined.
        if event == SEND_FAILED_EVENT then
            if not row.sendSeen then return false end
            -- The take's or the send's: the press still stands for a send in flight, but
            -- the player's next press is read afresh, against the frame as it is now. One
            -- failure answers one take, so the next with no take since is the send's.
            if takenSince(row.takesAtPress) then
                row.takesAtPress = row.takesAtPress + 1
                row.pressStale = true
                row.frameChanged = frameVerdict(row) ~= nil
                row.frameChangedBefore = row.frameChanged
                row.frameReadAt = nil
                return false
            end
        elseif not row.sendSeen and not row.secureConfirm then
            return false
        end
        if row.sendForeign then
            -- A mail that was not this task's did not go, so the task's own mail can
            -- still be sent from the frame, and the hand-off goes back to waiting.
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
        local function heard(event)
            local row = liveRow()
            if not row then return end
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
                -- One failure answers one take, so the next with no take since is the send's.
                if takenSince(row.takesAtSend) then
                    row.takesAtSend = row.takesAtSend + 1
                    return
                end
                row.observed = "failed"
                row.observedBy = event
            elseif event == SECURE_CANCEL_EVENT then
                row.observed = "cancelled"
                row.observedBy = event
            else
                local sendNamed = type(listenerState) == "table"
                    and listenerState.MAIL_SEND_SUCCESS == "armed"
                if event ~= "MAIL_SEND_SUCCESS" and (sendNamed or takenSince(row.takesAtSend)) then
                    return
                end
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

    if row.isLocal then
        if outcome == "confirmed" then localMail.record(self, row) end
        if outcome == "unknown" and row.mode == "adapter" then localMail.late = row end
    elseif outcome == "confirmed" then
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
    if row.isLocal and callable(self.MailLocalSettled) then
        pcall(self.MailLocalSettled, self, outcome, row.recipient)
    end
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

-- Whether the staged set may carry units of a stack the player locked, read inside the click:
-- the held slot or what is known of it (`itemName`), `{}` where it cannot be shown free, or
-- nil. An attachment this click made itself is one of `own`'s keys, each pick proven free
-- before its pickup; nothing in the client's source says an attached slot reads in use by the
-- time the attach returns, so those are counted by what was picked up. The rest were attached
-- by hand, and an attached stack stays in its bag slot, in use, until the mail goes: a held
-- stack in use of such an item, or an occupied slot that reads nothing and answers held, says
-- so. Where any carried stack of such an item is held, each of its attachments must stand for
-- a slot in use of its item and version that is not held, one slot each, so a portion split
-- off a held stack is caught whichever slot the client keeps in use. With no bag reader that
-- cannot be shown. `whole` as variantOf reads it.
local function heldAttachment(rows, own, whole)
    local C = BBB.Containers
    local mine, hand = {}, {}
    for _, key in ipairs(own or {}) do mine[key] = (mine[key] or 0) + 1 end
    for _, row in ipairs(rows) do
        local key = "i:" .. row.itemId .. (row.variant and (":" .. row.variant) or "")
        if (mine[key] or 0) > 0 then
            mine[key] = mine[key] - 1
        else
            row.key = key
            hand[#hand + 1] = row
        end
    end
    if #hand == 0 then return nil end
    local named, first, staged = {}, nil, {}
    for _, row in ipairs(hand) do
        staged[row.itemId] = row.name or staged[row.itemId] or true
        if C.playerHeldKey(row.itemId) then
            named[row.itemId] = true
            first = first or row
        end
    end
    local function nameOf(itemId)
        local name = staged[itemId]
        return type(name) == "string" and name or nil
    end
    local api = C.readApi()
    if api == nil then return first and { itemName = first.name } or nil end
    local free, scratch = {}, {}
    for _, bag in ipairs(C.carriedBags()) do
        for slot = 1, C.slotCountOf(api, bag, BBB.MAIL_MAX_SLOTS_SCANNED) do
            local live = C.readSlot(api, bag, slot, scratch)
            if live == nil then
                if C.playerHeld(bag, slot) then return { bag = bag, slot = slot } end
            elseif live.locked and staged[live.itemId] then
                if C.playerHeld(bag, slot) then
                    return { bag = bag, slot = slot, itemName = nameOf(live.itemId) }
                end
                local key = live.key
                if whole then
                    local variant, known = variantOf(live.link, true)
                    key = known and localMail.keyOf(live.itemId, variant) or nil
                end
                if key ~= nil then free[key] = (free[key] or 0) + 1 end
            end
        end
    end
    for _, row in ipairs(hand) do
        if named[row.itemId] then
            if (free[row.key] or 0) < 1 then return { itemName = row.name } end
            free[row.key] = free[row.key] - 1
        end
    end
    return nil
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
        if type(prepared) == "table" and prepared.tab then
            localMail.left = localMail.onTab(localMail.slotsOf(prepared), prepared.tab)
        end
        return row
    end
    lockedName = nil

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
    if not mailbox.at() then return done(commitRefusal(prepared, "mailbox_closed")) end
    if mailbox.guided() and not mailbox.windowShown() then
        return done(commitRefusal(prepared, "mail_window_hidden"))
    end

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

    local fresh
    if prepared.isLocal then
        -- A mail made in the game has no plan to be read again: what may have moved since the page
        -- showed it is who it may go to and what the mailbox is doing; its stacks are proven below.
        local waits = localMail.waits()
        if waits == nil and localMail.verdict(BBB, prepared.recipient) == "unverified" then
            waits = "recipient_unverified"
        end
        if waits ~= nil then return done(commitRefusal(prepared, waits)) end
        fresh = prepared.confirm
    elseif mailbox.modern() and not mailbox.guided() and localMail.taking() then
        return done(commitRefusal(prepared, "inbox_busy"))
    else
        -- Gate 7, first half: the block is re-read from the resident plan and the three facts
        -- the confirmation showed verbatim are compared against it; anything that moved stops
        -- here. Unconditional: `freshAction` answers `adapter_unsupported` on a shell without
        -- the plan choke.
        local action, reason, chokeDiff = freshAction(BBB, prepared.taskUid)
        if not action then
            return done(commitRefusal(prepared, reason or "adapter_unsupported", chokeDiff))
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
        fresh = confirm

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
    end

    -- A spell waiting for an item (Disenchant, Prospecting) would be cast on the first stack picked
    -- up: nothing is touched, and the spell waits on. Any answer but a plain no holds the press.
    local asked, aiming = guarded(_G.SpellIsTargeting)
    if asked and type(aiming) ~= "nil" and BBB.PlainValue(aiming) ~= false then
        return done(commitRefusal(prepared, "cursor_stuck"))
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

    local held = stagedSlots(sendSlotCount(cap), prepared.isLocal)
    -- The keys of the attachments this click makes itself, each pick proven free first.
    local own = {}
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
    if prepared.isLocal then
        -- Only an earlier press's own stacks can stand there (localMail.waits): this mail's, or
        -- another's, which go back first.
        if heldVerdict ~= nil and localMail.putBack(prepared, cap) then held, heldVerdict = {}, nil end
        -- `tab`: from here on the tab holds stacks of this mail alone.
        prepared.tab = heldVerdict == nil and cap or nil
    end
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
                local slotVariant, representable, linked = variantOf(slotLink, prepared.isLocal)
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
                if BBB.Containers.playerHeld(pick.bag, pick.slot) then
                    return done(commitRefusal(prepared, "player_locked",
                        { bag = pick.bag, slot = pick.slot }))
                end
                if prepared.isLocal and (live.locked or BBB.PlainValue(live.bound) ~= false) then
                    return done(commitRefusal(prepared, "revalidation_diff", { field = "stack" }))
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
                own[#own + 1] = "i:" .. pick.itemId .. (pick.variant and (":" .. pick.variant) or "")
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
    local verify = stagedSlots(sendSlotCount(cap), prepared.isLocal)
    if verify == nil then
        latched = true
        return done(commitRefusal(prepared, "adapter_unsupported"))
    end
    local setVerdict = stagedVerdict(verify, prepared.items)
    if setVerdict ~= nil then
        return done(commitRefusal(prepared, setVerdict,
            { staged = #verify, want = prepared.confirm.itemCount,
              missing = prepared.isLocal and localMail.missing(verify, prepared.items) or nil }))
    end
    -- Nothing is sent or handed to Blizzard's Send over a stack the player locked.
    local heldAt = heldAttachment(verify, own, prepared.isLocal)
    if heldAt ~= nil then
        lockedName = heldAt.itemName
        return done(commitRefusal(prepared, "player_locked", heldAt))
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
        isLocal = prepared.isLocal,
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

    if not prepared.isLocal then
        receipt(BBB, "action_attempted", {
            planSequence = prepared.planSequence,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
            deviceRef = prepared.deviceRef,
        })
    end
    local byHand = BBB:MailSendGuidedText(prepared.isLocal and fresh.recipient or nil)

    -- This file's own send is what the mail events are about from here: a guided row's
    -- watch stands down, and the row's next paint arms a fresh one if it is still guided.
    watch = nil
    attempt, localMail.late = row, nil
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
            sentence = byHand,
            outcome = "unknown",
        }))
    end

    row.token = ActionKit.armCall(BBB, prepared.taskUid, SEND_CALL)
    sendCalls = sendCalls + 1
    row.takesAtSend = takesMade()
    -- ONE CALL. Not a loop, not a retry, not a queue drain: whatever the client
    -- answers, this click is spent.
    local called, answered = pcall(send, fresh.recipient, fresh.subject, fresh.bodyText)
    row.sends = localMail.sendsMade()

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
            sentence = byHand,
            outcome = "unknown",
        }))
    end
    if not called or answered == false then
        -- The client answered at the call site. That is not a protection refusal
        -- and does not degrade anything; the window is closed now rather than left
        -- open on a call that plainly did not run. (An answer inside the call closed it already.)
        row.observed = "failed"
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

-- Whether a standing hand-off still watches for the mail `prepared` reads: the same task,
-- revision and recipient, and the same items in the same counts. A task list that moved
-- the set gets a fresh watch, or the player's send of what the card now lists would read
-- as another mail.
local function watchesSameMail(held, prepared)
    if held.taskUid ~= prepared.taskUid or held.taskRevision ~= prepared.taskRevision
        or held.recipient ~= prepared.recipient then
        return false
    end
    local was, now = BBB:MailSendContents(held), BBB:MailSendContents(prepared)
    if was == nil or now == nil or #was.attachments ~= #now.attachments then return false end
    local counts = {}
    for _, entry in ipairs(now.attachments) do counts[entry.key] = entry.qty end
    for _, entry in ipairs(was.attachments) do
        if counts[entry.key] ~= entry.qty then return false end
    end
    return true
end

--- Arm the guided watch on `prepared` (a `MailSendPrepare` record), renewed on every
--- paint with the standing record as `standing`. None stands while this file's own send
--- is outstanding or away from a mailbox, and no other replaces a watch whose send the
--- player pressed until the mailbox answers it. Answers whether one stands.
function BBB:MailSendGuidedArm(prepared, standing)
    if type(prepared) ~= "table" or type(prepared.items) ~= "table" then return false end
    if attempt ~= nil and not attempt.done then return false end
    if not mailbox.windowShown() then
        -- A send the player pressed is the mailbox's to answer: only a shut one ends it.
        if watch ~= nil and watch.sendSeen and not watch.done and mailbox.at() then
            if prepared.handoff ~= watch then prepared.handoff = nil end
            return false
        end
        if watch ~= nil then dropWatch() end
        prepared.handoff = nil
        return false
    end
    local held = type(standing) == "table" and standing.handoff or nil
    if type(held) == "table" and not held.settled and watchesSameMail(held, prepared) then
        prepared.handoff = held
    end
    local row = prepared.handoff
    -- A stale press gives way only once nothing of it can still be answered: no dialog
    -- holding its mail and no mail command with the server.
    if watch ~= nil and watch ~= row and watch.sendSeen and not watch.done
        and (not watch.pressStale or watch.secureConfirm or commandPending() == true) then
        return false
    end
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
