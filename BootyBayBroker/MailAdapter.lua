-- Sends mail: a task list's items or the Mail page's own list, one `SendMail` per click. It takes
-- no mail, and it sets gold and COD only to zero.

local _, BBB = ...

local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- Declared here because the public entry points below call it and it is defined at the end.
local ensureRegistered

-- Shorter reads a slow server as silence; longer credits the player's next mail to this one.
BBB.MAIL_SEND_OBSERVE_SECONDS = BBB.MAIL_SEND_OBSERVE_SECONDS or 10

-- How long a hand-off waits for the player's own press of Blizzard's Send. It must end, or it would
-- read a later, unrelated mail event as this send's.
BBB.MAIL_SEND_GUIDED_SECONDS = BBB.MAIL_SEND_GUIDED_SECONDS or 120

-- The task format's limit on attachments. The client's `ATTACHMENTS_MAX_SEND` may lower it, never
-- raise it.
BBB.MAIL_ATTACHMENTS_MAX = BBB.MAIL_ATTACHMENTS_MAX or 12

-- Allowed names per market. The table counts against the saved file's constant budget.
BBB.MAIL_ALLOWED_RECIPIENTS_MAX = BBB.MAIL_ALLOWED_RECIPIENTS_MAX or 24

-- Past this a name on a new market is refused; a name the player typed is never dropped to make
-- room.
BBB.MAIL_ALLOWED_RECIPIENT_MARKETS_MAX = BBB.MAIL_ALLOWED_RECIPIENT_MARKETS_MAX or 20

-- Limits on `exactStacks`, which runs during a repaint. Past either one the mail is refused.
BBB.MAIL_STACK_SEARCH_STACKS = BBB.MAIL_STACK_SEARCH_STACKS or 24
BBB.MAIL_STACK_SEARCH_SUMS = BBB.MAIL_STACK_SEARCH_SUMS or 512

-- A bag that claims more slots than this stops the read.
BBB.MAIL_MAX_SLOTS_SCANNED = BBB.MAIL_MAX_SLOTS_SCANNED or 4096

-- 128 UTF-16 units at four bytes each. Must match the `mail.recipient` bound in WorkflowPlan.lua,
-- or a task passes there and can never be sent here.
local MAX_RECIPIENT_BYTES = 512

-- Names the call in the pending-action token, so an `ADDON_ACTION_*` refusal is matched to it.
local SEND_CALL = "SendMail"
local PICKUP_CALL = "PickupContainerItem"

-- The client answers a send with `MAIL_SEND_SUCCESS` and a take with `MAIL_SUCCESS`. The second
-- counts for our own send only where the client has no `MAIL_SEND_SUCCESS` and no take went out
-- since.
local SEND_SUCCESS_EVENTS = { "MAIL_SEND_SUCCESS", "MAIL_SUCCESS" }
local SEND_FAILED_EVENT = "MAIL_FAILED"

-- Fires when the outgoing mail changes. A hand-off reads the frame on each one, because the frame
-- may already be empty at the player's press.
local SEND_INFO_EVENT = "MAIL_SEND_INFO_UPDATE"

-- These end the wait without an answer, so the outcome is `unknown`.
local SEND_ABORT_EVENTS = { "MAIL_CLOSED", "PLAYER_ENTERING_WORLD" }

-- A mail with items or money to a "stranger" leaves only after the player accepts Blizzard's own
-- dialog, which nothing here answers. Cancel on a send dialog only hides it and may fire no event,
-- so the deadline has to end that wait.
local SECURE_CONFIRM_EVENT = "SECURE_TRANSFER_CONFIRM_SEND_MAIL"
local SECURE_CANCEL_EVENT = "SECURE_TRANSFER_CANCEL"

-- `MAIL_SHOW` ends the wait for a mail given up on at an earlier visit.
local OTHER_EVENTS = { SECURE_CONFIRM_EVENT, SECURE_CANCEL_EVENT, SEND_INFO_EVENT, "MAIL_SHOW" }

-- Each word needs a sentence in `REASON_TEXT` and a row in `MAIL_SEND_WIRE_REASONS`.

BBB.MAIL_SEND_REFUSALS = {
    "adapter_disabled", "adapter_unsupported", "mailbox_closed", "in_combat",
    "mail_window_hidden",
    "validation_failed", "plan_stale", "wrong_character", "money_unsupported",
    "attachments_over_cap", "item_ignored",
    "recipient_incompatible", "recipient_unverified",
    "cod_not_clearable",
    "item_absent", "qty_short", "stack_unsplit", "variant_mismatch",
    "variant_unresolved", "player_locked", "cursor_stuck", "staging_refused",
    "staging_mismatch",
    "send_in_flight", "inbox_busy", "letter_unfinished", "revalidation_diff", "send_failed",
    "client_refused",
}

local REFUSAL_SET = {}
for _, reason in ipairs(BBB.MAIL_SEND_REFUSALS) do REFUSAL_SET[reason] = true end

-- The word each refusal is reported as. Every value must be in
-- `BBB.WORKFLOW_RECEIPT_REASON_CODES.task_blocked`.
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
}

-- `unknown` means the client never answered; never report it as `failed`. `cancelled` means the
-- player declined Blizzard's secure-transfer dialog.
BBB.MAIL_SEND_OUTCOMES = { "confirmed", "failed", "cancelled", "unknown" }

-- The locked item the last click refused over, for a caller that asks for the sentence by its word
-- alone.
local lockedName = nil

-- Functions, because `Locales\enUS.lua` loads after this file.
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
    -- Names the character the task is for, except when that reads as the player's own name: the
    -- name may simply be unread. `LogisticsBlockedText` in Logistics.lua does the same.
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
        -- A name allowed without its realm counts on the sender's realm alone, so the command must
        -- carry the realm.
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
            words = BBB.FormatLabel("MAIL_SEND_BLOCK_LOCKED_ITEM", "Locked: %s", BBB.SafeEcho(name, 160))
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
}

--- Nil for an unknown word, so no raw token reaches the player. `diff` is the refusal's own detail.
function BBB:MailSendRefusalText(reason, diff)
    local entry = type(reason) == "string" and REASON_TEXT[reason] or nil
    if not entry then return nil end
    return entry(diff)
end

--- `name` is passed for a mail made in the game: nothing else on the screen says whom to type.
function BBB:MailSendGuidedText(name)
    if type(name) == "string" then
        return BBB.FormatLabel("MAIL_LOCAL_GUIDED", "Attached. On the Send tab, type %s, then Send.",
            BBB.SafeEcho(name, MAX_RECIPIENT_BYTES))
    end
    return label("MAIL_SEND_GUIDED",
        "attachments staged and checked; click Send on the mailbox")
end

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

function BBB:MailSendSecureConfirmText()
    return label("MAIL_SEND_SECURE_CONFIRM",
        "the game is asking you to confirm this mail; answer its own dialog")
end

local function callable(value)
    return type(value) == "function"
end

-- These reads run inside a click handler, where an error would reach Blizzard's own frame code.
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

local function refuse(reason, extra)
    local record = { reason = REFUSAL_SET[reason] and reason or "validation_failed" }
    record.wireReason = BBB.MAIL_SEND_WIRE_REASONS[record.reason]
    record.sentence = BBB:MailSendRefusalText(record.reason, extra)
    -- A caller may replace the sentence, never the word.
    for key, value in pairs(extra or {}) do
        if key ~= "reason" and key ~= "wireReason" then record[key] = value end
    end
    return nil, record
end

-- Called with "closed", so an unreadable combat state counts as being in combat.
local inCombat = ActionKit.inCombat

local function mailFrameOpen()
    local frame = _G.MailFrame
    if type(frame) ~= "table" or not callable(frame.IsShown) then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and BBB.PlainValue(shown) and true or false
end

-- Another addon can hide Blizzard's mail window while the mailbox stays open. On Retail and WoW
-- Forever the interaction manager still answers then, so a refusal can name the hidden window.
-- `mailbox.own` is set while a mail made in the game is sent, which may go with the window hidden
-- unless the player has to press Send. Other editions have only the window's shown flag.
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

function mailbox.guided()
    return BBB:MailSendMode() == "guided_manual" or not callable(_G.SendMail)
end

--- Whether the player stands at a mailbox, even with its window hidden. Always false on the Classic
--- manifests.
function BBB:MailboxOpen()
    return mailbox.modern() and mailbox.at()
end

--- At a mailbox whose mail window is out of sight. Always false on the Classic manifests.
function BBB:MailWindowHidden()
    return mailbox.modern() and mailbox.at() and not mailbox.windowShown()
end

-- Whether a mail command is still with the server, or nil where the client does not say.
local function commandPending()
    local ns = _G.C_Mail
    if type(ns) ~= "table" or not callable(ns.IsCommandPending) then return nil end
    local ok, value = pcall(ns.IsCommandPending)
    if not ok or type(value) ~= "boolean" then return nil end
    return value
end

-- `GetTime` is the same for every handler run in one frame, so equal readings mean the same click.
local function frameClock()
    local fn = _G.GetTime
    if not callable(fn) then return nil end
    local ok, value = pcall(fn)
    if not ok or type(value) ~= "number" then return nil end
    return value
end

-- Two separate facts. `latched`: the attached items cannot be read, so sending is off for the
-- session. `guided`: the client refused our `SendMail`, so the player presses Send; saved per
-- edition. Do not store that as `player-executes` in the registry, which would also refuse the
-- click that attaches.

local latched = false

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

--- `adapter` until the client refuses one send, then `guided_manual`, which is saved: the addon
--- attaches and checks, and the player presses Blizzard's Send.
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

--- The player's own "try letting the addon send it again".
function BBB:MailSendClearGuided()
    local key = guidedKey(self)
    sessionGuided[key] = nil
    local store = guidedStore(self)
    if store then store[key] = nil end
    latched = false
    return true
end

--- Not offered while `latched`, because a retry cannot make the attached items readable.
function BBB:MailSendTryAgainOffered()
    if latched then return false end
    return self:MailSendMode() == "guided_manual"
end

-- Splits on the first hyphen: a realm name may hold one ("Azjol-Nerub"), a character name cannot.
local function splitRecipient(recipient)
    if type(recipient) ~= "string" or recipient == "" then return nil end
    if #recipient > MAX_RECIPIENT_BYTES then return nil end
    local name, realm = recipient:match("^([^%-]+)%-(.+)$")
    if name then return name, realm end
    return recipient, nil
end

-- ── The names the player allowed ────────────────────────────────────────────

-- Keyed by realm and faction, never by the data key, which drops the faction on Retail. Nil when
-- the realm is not known yet; the name then waits in `allowHeld`.
local function allowScope(self)
    local reader = callable(self.KnownMarketKey) and self.KnownMarketKey or self.GetMarketKey
    if not callable(reader) then return nil end
    local ok, key = pcall(reader, self)
    if not ok or type(key) ~= "string" or key == "" then return nil end
    return key
end

-- Names allowed before the realm was known: folded key -> spelling as typed.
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

-- Older builds saved a write stamp under this key; it is not a name.
local ALLOW_STAMP_KEY = 0

local function nameCount(rows)
    local count = 0
    for key in pairs(rows) do
        if key ~= ALLOW_STAMP_KEY then count = count + 1 end
    end
    return count
end

local function marketCount(store)
    local count = 0
    for _ in pairs(store) do count = count + 1 end
    return count
end

local foldCase = BBB.FoldCase

-- The folded key, and the name as typed.
local function foldName(name)
    if type(name) ~= "string" then return nil end
    name = name:match("^%s*(.-)%s*$")
    if name == "" or #name > MAX_RECIPIENT_BYTES then return nil end
    return foldCase(name), name
end

-- Drops spaces, hyphens and apostrophes, so the display name and the client's normalized name of a
-- realm match. No two realms differ by one of these alone.
local function foldRealm(realm)
    if type(realm) ~= "string" then return nil end
    local folded = foldCase((realm:gsub("[%s%-']", "")))
    if folded == "" then return nil end
    return folded
end

-- A bare name matches on the sender's own realm alone; `Name-Realm` matches that realm alone.
local function allowKey(name, realm)
    local folded = foldName(name)
    if not folded then return nil end
    if realm == nil then return folded end
    local foldedRealm = foldRealm(realm)
    if not foldedRealm then return nil end
    return folded .. "-" .. foldedRealm
end

local function allowKeyOf(typed)
    local _, trimmed = foldName(typed)
    if not trimmed then return nil end
    local name, realm = splitRecipient(trimmed)
    if not name then return nil end
    return allowKey(name, realm), trimmed
end

-- Older builds folded only ASCII letters, so a key with an accented or Cyrillic capital is moved to
-- its folded form.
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

--- The keys of `store`, by market, that are on the player's side, this market first; empty while it
--- is not known. WoW Forever files one side's characters under several realm names.
function BBB:SideMarkets(store)
    local scope = allowScope(self)
    if scope == nil then return {} end
    local region, mine, others = nil, nil, {}
    local function sideOf(market)
        local realm, faction = tostring(market):match("^(.+)%-(%a+)$")
        if realm == nil or not callable(self.CharacterSide) then return nil end
        local ok, _, side = pcall(self.CharacterSide, self, tostring(region) .. "/" .. realm .. "/x", faction)
        return ok and side or nil
    end
    for market in pairs(type(store) == "table" and store or {}) do
        if market ~= scope then
            if region == nil then
                region = select(2, pcall(self.GetUploadRegionKey, self)) or false
                mine = sideOf(scope)
            end
            if mine ~= nil and sideOf(market) == mine then others[#others + 1] = market end
        end
    end
    table.sort(others)
    table.insert(others, 1, scope)
    return others
end

local function allowRows(self, side)
    local store = allowStore(self)
    if not side then return marketRows(store, allowScope(self)) end
    local all = nil
    for _, market in ipairs(self:SideMarkets(store)) do
        for key, value in pairs(marketRows(store, market) or {}) do
            all = all or {}
            if all[key] == nil then all[key] = value end
        end
    end
    return all
end

-- No client event tells the page that the list changed.
local function allowChanged(self)
    if callable(self.MailLocalChanged) then pcall(self.MailLocalChanged, self) end
    if callable(self.LogisticsSectionChanged) then
        pcall(self.LogisticsSectionChanged, self, "mail")
    end
end

-- Answers true, or false and the reason.
function allowHeld.add(self, scope, folded, typed)
    local store = allowStore(self)
    if not store then return false, "store_unreadable" end
    local rows = marketRows(store, scope)
    if type(rows) ~= "table" then
        -- Refused, never made room for: the player typed the other names.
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

-- A name the store refuses stays held and still counts this session.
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

--- The names as typed, sorted, in a fresh array. `side` adds the other realms of this side.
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

--- Answers true (with `already`, or `session` when the realm is not known yet), or false and
--- `invalid_name`, `no_scope`, `store_unreadable`, `full` or `markets_full`.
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

--- Removes the name on every realm of this side, because the To send list offers all of them.
function BBB:ForgetMailRecipient(name)
    local folded = allowKeyOf(name)
    if not folded then return false end
    local held = allowHeld.names[folded] ~= nil
    if held then
        allowHeld.drop(folded)
        allowChanged(self)
    end
    -- Older builds stored a `Name-Realm` entry under its whole folded spelling.
    local store, legacy, stored = allowStore(self), foldName(name), false
    for _, market in ipairs(self:SideMarkets(store)) do
        local rows = marketRows(store, market)
        if rows ~= nil and (rows[folded] ~= nil or (legacy ~= nil and rows[legacy] ~= nil)) then
            rows[folded], stored = nil, true
            if legacy ~= nil then rows[legacy] = nil end
            -- An empty market would still take one of the limited market slots.
            if nameCount(rows) == 0 then store[market] = nil end
        end
    end
    if stored then allowChanged(self) end
    return held or stored
end

-- `realm` is nil for a bare recipient, who is on the sender's realm. `ownRealm` says the recipient
-- is there, the only place a bare entry counts; `side` accepts a name allowed on any realm of this
-- side.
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

--- Runs once the realm is known. Names saved under the placeholder market move here only when they
--- carry a real realm. A bare name is dropped for the player to allow again: it would now permit
--- mail to whoever holds it on this realm. Answers how many names it wrote, moved or dropped.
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
    -- In the task format's words: `GetGameVersion` says `retail` and `classic-era` where a task
    -- says `mainline` and `sod`.
    if callable(self.UploadFlavorAndRegion) then
        local ok, flavor = pcall(self.UploadFlavorAndRegion, self)
        if ok and type(flavor) == "string" then row.gameVersion = flavor end
    end
    return row
end

-- False when this client cannot read its own realm: an unreadable realm confirms nothing.
local function onSenderRealm(realm, sender)
    if realm == nil then return true end
    local folded = foldRealm(realm)
    return folded ~= nil
        and (folded == foldRealm(sender.realm) or folded == foldRealm(sender.displayRealm))
end

-- Whether this account has seen the character on this realm and faction. The task's own
-- `recipientIsOwnCharacter` is never trusted, because any program can rewrite the file it comes
-- from.
local function registryVerified(self, name, sender)
    if type(name) ~= "string" or name == "" then return false end
    if not callable(self.GlobalTable) then return false end
    local ok, chars = pcall(self.GlobalTable, self, "characters")
    if not ok or type(chars) ~= "table" then return false end
    local folded = foldCase(name)
    for key, entry in pairs(chars) do
        -- A forgotten row counts only while the name is still one of the player's characters.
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

-- Answers `own_character`, `allowlisted`, `unverified` or `incompatible`, and the detail.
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

    -- A mail to a wrong recipient cannot be called back, so realm, faction and game version must
    -- match the sender's. An assumed recipient carries the sender's own three values, so comparing
    -- them proves nothing: only a name the player allowed passes.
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

--- Asks the server nothing.
function BBB:MailSendCapability()
    if latched then
        return { available = false, reason = "unverified_client", generation = "n/a" }
    end
    -- Without readable slots and links nobody can say what the mail holds; `GetSendMailItem` names
    -- no suffix.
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

-- Answers the variant, whether a task's item key can carry it, and whether the link could be read.
-- Matching by item id alone would mail one random-suffix green in place of another. `whole` reads
-- everything the link says, bonus ids included, for a mail made in the game.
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

-- The client may lower the task format's limit, never raise it.
local function attachmentCap()
    local cap = math.max(1, math.floor(tonumber(BBB.MAIL_ATTACHMENTS_MAX) or 12))
    local live = tonumber(_G.ATTACHMENTS_MAX_SEND)
    if live and live >= 1 and math.floor(live) < cap then cap = math.floor(live) end
    return cap
end

-- Reads every slot the client sends, past `cap` too: an item the player put there still goes with
-- the mail. A client's count is believed up to 32.
local function sendSlotCount(cap)
    local n = math.max(cap or attachmentCap(), 12)
    local live = tonumber(_G.ATTACHMENTS_MAX_SEND)
    if live and live >= 1 then n = math.max(n, math.floor(math.min(live, 32))) end
    return n
end

-- `false` when the link is missing, unreadable or names another item than the slot's id.
local function stagedVariant(link, itemId, whole)
    local parser = linkParser(whole)
    if parser == nil or itemId == nil then return nil, false end
    local id, variant, representable = parser(link)
    if id == nil or id ~= itemId then return nil, false end
    return variant, representable and true or false
end

-- Nil where the client cannot show the slots or their links.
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

local function variantKey(itemId, variant)
    return tostring(itemId) .. ":" .. tostring(variant or "")
end

-- Totals by item and variant, whether a slot's variant went unread (such a slot is in no variant
-- total), and totals by item id. Nil where a slot's id could not be read.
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

-- Nil when the slots hold exactly the task's items, otherwise the refusal word.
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

-- Two reads of the same bags must attach the same stacks in the same order.
local function bySlot(a, b)
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

-- Finds whole stacks that add up to exactly `want`: first-fit misses 5 + 5 in 7 + 5 + 5.
local function exactStacks(candidates, want)
    local order = {}
    for index, pick in ipairs(candidates) do order[index] = pick end
    table.sort(order, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return bySlot(a, b)
    end)
    local stackCap = math.max(1, math.floor(tonumber(BBB.MAIL_STACK_SEARCH_STACKS) or 24))
    local sumCap = math.max(1, math.floor(tonumber(BBB.MAIL_STACK_SEARCH_SUMS) or 512))

    -- `reach[total]` holds the total before it and the stack that led there. The `before` snapshot
    -- keeps a stack from being used twice.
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

-- Whole stacks that add up to `want`, or nil, and all the units there are. The candidates' own order
-- is the cheap answer for the usual bag; the search runs where that misses the total, or where `few`
-- asks for as few stacks as it finds.
local function pickFrom(candidates, want, few)
    local picks, taken, total = {}, 0, 0
    for _, pick in ipairs(candidates) do
        total = total + pick.count
        if pick.count > 0 and pick.count <= want - taken then
            picks[#picks + 1] = pick
            taken = taken + pick.count
        end
    end
    if taken == want and not few then return picks, total end
    local exact = total >= want and exactStacks(candidates, want) or nil
    if exact ~= nil and (taken ~= want or #exact < #picks) then return exact, total end
    return taken == want and picks or nil, total
end

-- Whole stacks only: this file never splits a stack, and the player can do it with one drag.
local function stacksFor(itemId, variant, want, few)
    local api = BBB.Containers.readApi()
    if not api then return nil, "item_absent" end
    local candidates, last, heldTotal = {}, {}, 0
    local unreadable, unnamed, wrongVariant = false, false, false
    local scratch = {}
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        -- Raised, because reading it as an empty bag would tell the player the item is not there.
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
                    -- The game takes no soulbound stack and none it has in use. An account-bound
                    -- one it may take reads as bound too, so these are left for last and not out.
                    local into = (held.locked or BBB.PlainValue(held.bound) ~= false) and last
                        or candidates
                    into[#into + 1] = {
                        bag = bag, slot = slot, count = count,
                        itemId = itemId, variant = variant, link = link,
                    }
                end
            end
        end
    end
    local picks, total = pickFrom(candidates, want, few)
    if picks == nil and #last > 0 then
        for _, pick in ipairs(last) do candidates[#candidates + 1] = pick end
        picks, total = pickFrom(candidates, want, few)
    end
    if picks ~= nil then return picks end
    if total >= want then return nil, "stack_unsplit" end
    if heldTotal > 0 and total + heldTotal >= want then return nil, "player_locked", total end
    if total + heldTotal > 0 then return nil, "qty_short", total + heldTotal end
    if unreadable then return nil, "variant_unresolved" end
    if unnamed then return nil, "variant_unresolved", nil, unnamedVersionText() end
    if wrongVariant then return nil, "variant_mismatch" end
    return nil, "item_absent"
end

local taskRecord = ActionKit.taskRecord

-- The validated task, or nil, the refusal word and the detail. A missing accessor is
-- `adapter_unsupported`, because no newer task list would fix it.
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

-- 0 for a leaf that states no amount, nil for one that cannot be read.
local function leafCopper(leaf)
    if leaf == nil then return 0 end
    if type(leaf) ~= "table" then return nil end
    if leaf.reason ~= nil then return 0 end
    local copper = tonumber(leaf.copper)
    if copper == nil or copper < 0 or copper ~= math.floor(copper) then return nil end
    return copper
end

-- The first item on the player's own skip list (Logistics.lua).
local function ignoredItem(self, items)
    if not callable(self.LogisticsIgnored) then return nil end
    for _, item in ipairs(items) do
        local ok, ignored = pcall(self.LogisticsIgnored, self, item.key)
        if ok and ignored == true then return item.key end
    end
    return nil
end

-- Nil plus the refusal word when an entry cannot be read.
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

-- ── The tasks whose mail went, kept across a reload ─────────────────────────
--
-- After a /reload the same list is still loaded, and a newer one may have been made before the
-- website heard, so each mail the game confirmed is saved per character. One mail sends all of a
-- task, so the task's revision is all there is to keep. A new revision starts again.
local MAX_SENT_TASKS = 201 -- the 200 action tasks a plan may hold, and one more

local function sentStore(create)
    return ActionKit.progressStore("mailProgress", create)
end

local function keepSent(self, row)
    local store = row.taskRevision ~= nil and sentStore(true) or nil
    if store == nil then return end
    store[row.taskUid] = row.taskRevision
    local count, live = 0, { [row.taskUid] = true }
    for _ in pairs(store) do count = count + 1 end
    -- A task the list holds and cannot name now must still read as sent when it returns, so while
    -- there is any, the others go only to make room.
    local ok, tasks, hidden = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" or (hidden ~= 0 and count <= MAX_SENT_TASKS) then return end
    for _, task in ipairs(tasks) do live[task.taskUid] = true end
    for uid in pairs(store) do
        if not live[uid] then store[uid] = nil end
    end
end

--- What a mail task has sent and what it asks for, in units over all its goods, or nil for a task the
--- list does not hold. Works away from a mailbox.
function BBB:MailSendProgress(taskUid)
    local task = type(taskUid) == "string" and taskRecord(self, taskUid) or nil
    if task == nil then return nil end
    local ok, identity = pcall(self.WorkflowTaskIdentity, self, taskUid)
    local asked = 0
    for _, item in ipairs(ok and type(identity) == "table" and readItems(identity) or {}) do
        asked = asked + item.qty
    end
    local store = sentStore(false)
    if store ~= nil and store[taskUid] == task.revision then
        return { qty = asked, requestedQty = asked }
    end
    local planned = type(task.progress) == "table" and positiveInt(task.progress.qty) or 0
    return { qty = planned, requestedQty = asked }
end

-- What the confirmation shows, read again right before the call.
local function confirmFacts(action, items)
    local cod = leafCopper(action.codCopper)
    local money = leafCopper(action.attachMoneyCopper)
    if cod == nil or money == nil then return nil, "validation_failed" end
    -- Refused, not dropped: the confirmation would name money the mail does not carry.
    if cod > 0 or money > 0 then return nil, "money_unsupported" end
    -- 64 and 200 UTF-16 units at four bytes each, as in the task list's own check.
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

-- Answers which field moved, or nil.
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

-- Retail draws a quality mark inside a crafted reagent's name.
local function linkName(link)
    local name = type(link) == "string" and link:match("|h%[(.-)%]|h") or nil
    if name == nil then return nil end
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", ""):match("^%s*(.-)%s*$")
    return name ~= "" and name or nil
end

local function stagedNames(staging)
    local names = {}
    if type(staging) ~= "table" then return names end
    for _, picks in ipairs(staging) do
        local pick = type(picks) == "table" and picks[1] or nil
        if type(pick) == "table" and pick.variant ~= nil then
            names[variantKey(pick.itemId, pick.variant)] = linkName(pick.link)
        end
    end
    return names
end

--- What a mail carries, for the confirmation and the re-check at the press: one row per item and
--- version, equal keys summed. `source` is a `MailSendPrepare` record or a validated `action`
--- block; a record from here is answered as itself.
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

--- The mail tasks that only the item lock stops: the free stacks fall short and the locked ones
--- would make up the rest. The Mail section hides these; the send still refuses them.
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

-- Checks everything against the client now and answers the record, or nil and the refusal. Only
-- `request.taskUid` is read: an action block passed in has skipped the task list's checks.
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
        local _, record = refuse(chokeReason or "plan_stale", chokeDiff)
        return nil, record, chokeDiff
    end

    local items, itemReason = readItems(action)
    if not items then return refuse(itemReason or "validation_failed") end
    local skipped = ignoredItem(self, items)
    if skipped then return refuse("item_ignored", { itemKey = skipped, goods = #items }) end
    -- The list names a mail that went until the next one arrives.
    local progress = self:MailSendProgress(uid)
    if progress ~= nil and progress.requestedQty > 0 and progress.qty >= progress.requestedQty then
        return refuse("plan_stale")
    end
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
        local extra = { recipient = detail }
        local _, record = refuse("recipient_unverified", extra)
        return nil, record, extra
    end

    -- Entries for the same item are summed first, or two of them would pick the same stack.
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
    local staging, slots = {}, 0
    for _, few in ipairs({ false, true }) do
        staging, slots = {}, 0
        for index, group in ipairs(order) do
            local picks, reason, have, said = stacksFor(group.itemId, group.variant, group.qty, few)
            if not picks then
                return refuse(reason or "item_absent", { itemKey = group.key, goods = #order,
                    want = group.qty, have = have, sentence = said })
            end
            staging[index] = picks
            slots = slots + #picks
        end
        -- Small stacks ahead of the full ones can take more slots than a mail has.
        if slots <= cap then break end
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
    }
end

local attempt = nil        -- the outstanding attempt, or nil
local lastOutcome = nil    -- what the last closed window concluded
local observeFrame = nil
local observeArmed = false
local listenerState = nil  -- { [event] = "armed" | "unknown" }
local sendCalls = 0
-- Watches a task's mail that the player attaches and sends by hand. While an `attempt` stands, the
-- mail events are about that instead.
local watch = nil

local settleAttempt

local function liveRow()
    if attempt ~= nil and not attempt.done then return attempt end
    if watch ~= nil and not watch.done then return watch end
    return nil
end

-- Counted by MailHistory.lua's hooks; nil where nothing counts them.
local function takesMade()
    if not callable(BBB.MailTakesMade) then return nil end
    local ok, count = pcall(BBB.MailTakesMade, BBB)
    if not ok then return nil end
    return tonumber(count)
end

-- A take also answers with `MAIL_SUCCESS` or `MAIL_FAILED`, so after one those names may not be
-- about the send.
local function takenSince(mark)
    local now = takesMade()
    return mark ~= nil and now ~= nil and now ~= mark
end

-- ── A mail made in the game ─────────────────────────────────────────────────
--
-- From the Mail page's own list (MailLocal.lua, Retail and WoW Forever). No task stands behind it,
-- so it writes no receipt and no ledger row, only a row in the Sent list.
local localMail = {
    -- How long after a take the inbox may still be handing the next one over.
    TAKE_SECONDS = 1,
    -- What the last press left on the game's Send tab, which keeps the attachments of a mail the
    -- game refused: the stacks as `items`, their bag slots as `slots`. A task's mail too.
    left = nil,
    -- The last mail given up on before the game answered, a task's or the list's own. The answer
    -- may still come (`localMail.answer`).
    late = nil,
}

-- `SendMail` calls by anyone, or nil where nothing counts them.
function localMail.sendsMade()
    local ok, count = pcall(BBB.MailSendsMade, BBB)
    return ok and tonumber(count) or nil
end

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

function localMail.slotsOf(prepared)
    local slots = {}
    for _, picks in ipairs(prepared.staging) do
        for _, pick in ipairs(picks) do slots[pick.bag .. "." .. pick.slot] = true end
    end
    return slots
end

-- Nil once the tab holds anything else.
function localMail.attached()
    if localMail.left == nil then return nil end
    local rows = stagedSlots(sendSlotCount(attachmentCap()), true)
    if rows == nil or stagedVerdict(rows, localMail.left.items) ~= nil then localMail.left = nil end
    return localMail.left
end

-- The bag slots of what stands on the tab, which an earlier press may have attached.
function localMail.slots(prepared)
    return localMail.left and localMail.left.slots or localMail.slotsOf(prepared)
end

-- Takes our own attachments off the tab again; they never left their bag slots. A stack the player
-- locked since comes off too, or the player's next letter would take it along; but a mail that
-- itself names a locked stack touches nothing. Answers whether the tab is empty.
function localMail.putBack(prepared, cap)
    if not prepared.tab then
        for _, picks in ipairs(prepared.staging) do
            for _, pick in ipairs(picks) do
                if BBB.Containers.playerHeld(pick.bag, pick.slot) then return false end
            end
        end
        if localMail.attached() == nil then return false end
    end
    local slots = localMail.slots(prepared)
    for index = sendSlotCount(cap), 1, -1 do guarded(_G.ClickSendMailItemButton, index, true) end
    local rows = stagedSlots(sendSlotCount(cap), true)
    local empty = rows ~= nil and #rows == 0
    localMail.left = not empty and localMail.onTab(slots, cap) or nil
    return empty
end

-- One of the player's characters on this side, or a name the player allowed.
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

local function boxText(name, read)
    local box = rawget(_G, name)
    read = read or "GetText"
    if type(box) ~= "table" or not callable(box[read]) then return nil end
    local ok, value = pcall(box[read], box)
    value = ok and BBB.PlainValue(value) or nil
    return type(value) == "string" and value:find("%S") and value or nil
end

-- Blizzard's Send applies this box as COD or gold right before `SendMail`, over the zeroes set
-- here, and resets it only on `MAIL_SEND_SUCCESS`. Nil where it cannot be read.
local function moneyBoxCopper()
    local box, read = _G.SendMailMoney, _G.MoneyInputFrame_GetCopper
    if box == nil or not callable(read) then return nil end
    local ok, value = pcall(read, box)
    if not ok then return nil end
    return tonumber((BBB.PlainValue(value)))
end

-- Whether the Send tab, which the game empties after any mail leaves, holds a text, gold or a
-- subject of the player's. A subject the game wrote for an attached item does not count.
function localMail.written()
    if boxText("SendMailBodyEditBox") or boxText("MailEditBox", "GetInputText")
        or (moneyBoxCopper() or 0) > 0 then
        return true
    end
    local subject, frame = boxText("SendMailSubjectEditBox"), rawget(_G, "SendMailFrame")
    return subject ~= nil
        and subject ~= (type(frame) == "table" and BBB.PlainValue(rawget(frame, "previousItem")) or nil)
end

-- Whether the player began a letter there at all.
function localMail.begun()
    if boxText("SendMailNameEditBox") or localMail.written() then return true end
    local rows = stagedSlots(sendSlotCount(attachmentCap()), true)
    return rows ~= nil and #rows > 0 and localMail.attached() == nil
end

-- The client silently drops a send made between two takes, whoever takes.
function localMail.taking()
    if commandPending() == true then return true end
    if not callable(BBB.MailVisitSummary) then return false end
    local ok, _, _, _, moved = pcall(BBB.MailVisitSummary, BBB)
    local now = frameClock()
    return ok and tonumber(moved) ~= nil and now ~= nil and now - moved < localMail.TAKE_SECONDS
end

-- Whether the command still with the server is our own send that was given up on.
function localMail.unanswered()
    local row = localMail.late
    return row ~= nil and commandPending() == true and row.sends ~= nil
        and localMail.sendsMade() == row.sends and not takenSince(row.takesAtSend)
end

-- What stops a mail made in the game now, or nil. What no wait can end comes first.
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

--- The refusal word `MailSendRefusalText` reads, or nil when a press can send.
function BBB:MailLocalHeld()
    return localMail.waits()
end

--- Bag slots of our stacks still on the Send tab, keyed "bag.slot": in use, but still the list's to
--- send.
function BBB:MailLocalAttached()
    local left = localMail.attached()
    return left and left.slots or nil
end

-- The keys of `items` the outgoing mail holds too few of.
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

-- Must match the key MailLocal.lua gives its stacks.
function localMail.keyOf(itemId, variant)
    return "i:" .. itemId .. (variant and (":" .. variant) or "")
end

-- Names the stacks the game would not attach, or nil where no link names one.
function localMail.notAttached(prepared, missing)
    local wanted, names = {}, {}
    for _, key in ipairs(missing) do wanted[key] = true end
    for _, picks in ipairs(prepared.staging) do
        for _, pick in ipairs(picks) do
            local key = localMail.keyOf(pick.itemId, pick.variant)
            local name = wanted[key] and linkName(pick.link) or nil
            if name ~= nil then
                wanted[key], names[#names + 1] = nil, BBB.SafeEcho(name, 160)
            end
        end
    end
    if #names == 0 then return nil end
    return BBB.FormatLabel("MAIL_LOCAL_NOT_ATTACHED", "the game would not attach %s.",
        table.concat(names, ", "))
end

-- Answers the record to commit, or nil and the refusal. The commit checks each stack again.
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

-- Answers the commit's result, or nil, the word that stopped it and the refusal.
function localMail.send(self, prepared)
    self:DescribeAction("mail")
    local token, word = self:ArmAction("mail", prepared)
    if not token then return nil, word end
    local ran, answer = self:CommitAction("mail", token)
    if ran and type(answer) == "table" and answer.ok == true then return answer end
    local stop = ran and type(answer) == "table" and answer.refusal or nil
    if not ran then
        if prepared.tab and attempt == nil then localMail.putBack(prepared, prepared.tab) end
        return nil, answer
    end
    return nil, stop and stop.reason or "commit_failed", stop
end

--- Sends `{ recipient, subject, stacks = { { bag, slot, itemId, link, count } } }`; call it inside
--- the player's click. Answers the commit's result, or nil, the word that stopped it and the
--- refusal, whose `missing` names the stacks the game would not attach.
function BBB:MailLocalSend(mail)
    ensureRegistered(self)
    local prepared, refusal = localMail.prepare(self, mail)
    if prepared == nil then return nil, refusal and refusal.reason, refusal end
    mailbox.own = true
    local calls = sendCalls
    local ok, answer, word, stop = pcall(localMail.send, self, prepared)
    mailbox.own = nil
    if not ok then
        if callable(BBB.NoteFault) then BBB.NoteFault("event", answer, "press") end
        word = "commit_failed"
    end
    if word ~= "commit_failed" then return answer, word, stop end
    -- An error of ours. With the call made, the game's own word on the mail is still waited for, or the
    -- player's Send where the game refused the call.
    if sendCalls == calls then return nil, "arm_failed" end
    local mode = attempt ~= nil and attempt.mode or "adapter"
    return { ok = true, mode = mode,
        sentence = mode == "guided_manual" and self:MailSendGuidedText(prepared.recipient) or nil }
end

function localMail.record(self, row)
    if not callable(self.RecordMailSent) then return end
    pcall(self.RecordMailSent, self, { recipient = row.recipient, subject = row.subject, items = row.items })
end

-- Whether the player's own Send was seen to send this mail and no other.
function localMail.pressed(row)
    return row.sendSeen == true and not row.sendForeign
end

-- What an event says of the mail given up on, nil for nothing. `MAIL_SEND_SUCCESS` or `MAIL_FAILED`,
-- with no send since, is its answer; the next visit or a loading screen ends the wait, unless a
-- command is still with the server.
function localMail.answer(event)
    local row = localMail.late
    if event == "MAIL_SHOW" or event == "PLAYER_ENTERING_WORLD" then
        if commandPending() ~= true then localMail.late = nil end
        return nil
    end
    if event ~= "MAIL_SEND_SUCCESS" and event ~= SEND_FAILED_EVENT then return nil end
    if row.sends == nil or localMail.sendsMade() ~= row.sends then return nil end
    if event == SEND_FAILED_EVENT and takenSince(row.takesAtSend) then
        -- One failure answers one take.
        row.takesAtSend = row.takesAtSend + 1
        return nil
    end
    localMail.late = nil
    return event == SEND_FAILED_EVENT and "failed" or "confirmed"
end

--- An event after the last mail of the page's own list was given up on.
function BBB:MailLocalLate(event)
    local row = localMail.late
    if row == nil or not row.isLocal then return end
    local outcome = localMail.answer(event)
    if outcome == nil then return end
    if outcome == "confirmed" then localMail.record(self, row) end
    if callable(self.MailLocalSettled) then pcall(self.MailLocalSettled, self, outcome, row.recipient) end
end

local receipt = ActionKit.receipt

-- Written whether or not the task receipt goes out: the player shares the two separately.
local function ledgerRow(self, row)
    if not callable(self.RecordLedgerObservation) then return end
    local items = {}
    for index, item in ipairs(row.items) do
        items[index] = { itemId = item.itemId, qty = item.qty }
    end
    pcall(self.RecordLedgerObservation, self, "mail_sent_observed", {
        basis = "client_event",
        items = items,
        itemName = row.itemName,
        codCopper = 0,
        moneyCopper = 0,
    })
end

-- A task's mail that the game confirmed, whoever pressed Send.
local function bookSent(self, row)
    keepSent(self, row)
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
    ledgerRow(self, row)
    if callable(self.RecordMailSent) then
        pcall(self.RecordMailSent, self, { recipient = row.recipient, subject = row.subject,
            items = row.items })
    end
end

-- Writes what became of a task's mail. Neither row names a family, or the family-wide dedupe would
-- fold separate attempts.
local function bookOutcome(self, row, outcome, wireReason)
    if outcome == "confirmed" then return bookSent(self, row) end
    -- A player's no is an answer, not a refusal, so it blocks no task. An unknown carries no
    -- `progress`: a zero would claim that nothing left. Of a failure the result vocabulary knows only
    -- `client_error`; the exact reason goes on the `task_blocked` row.
    local reasonCode = nil
    if outcome == "cancelled" then reasonCode = "player_cancelled" end
    if outcome == "failed" then reasonCode = "client_error" end
    receipt(self, "action_result_observed", {
        planSequence = row.planSequence,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        deviceRef = row.deviceRef,
        payload = { result = outcome },
        reasonCode = reasonCode,
    })
    if outcome ~= "failed" then return end
    receipt(self, "task_blocked", {
        planSequence = row.planSequence,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        deviceRef = row.deviceRef,
        reasonCode = wireReason,
    })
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
        for _, event in ipairs(OTHER_EVENTS) do
            pcall(observeFrame.UnregisterEvent, observeFrame, event)
        end
    end
    observeArmed = false
end

-- The events stay registered while a send, a watch or a task's late answer needs them.
local function stopListening()
    local late = localMail.late
    if liveRow() == nil and (late == nil or late.isLocal) then disarmObserver() end
end

-- One whose Send was pressed may still be answered.
local function dropWatch()
    if watch ~= nil and not watch.done and localMail.pressed(watch) then localMail.late = watch end
    watch = nil
    stopListening()
end

-- Hands the event to a task's mail that was given up on. Answers whether it was that mail's answer.
function localMail.taskAnswer(event)
    local row = localMail.late
    if row == nil or row.isLocal then return false end
    local outcome = localMail.answer(event)
    if outcome == nil then
        stopListening()
        return false
    end
    row.observedBy = event
    if not row.watch then
        bookOutcome(BBB, row, outcome, BBB.MAIL_SEND_WIRE_REASONS.send_failed)
        lastOutcome = { outcome = outcome, taskUid = row.taskUid, observedBy = event }
    elseif outcome == "confirmed" then
        -- Its surface records it (`MailSendGuidedSettle`).
        row.observed, row.done = "confirmed", true
    end
    stopListening()
    return true
end

local function observeSeconds()
    return math.max(0, tonumber(BBB.MAIL_SEND_OBSERVE_SECONDS) or 10)
end

local function guidedSeconds()
    return math.max(0, tonumber(BBB.MAIL_SEND_GUIDED_SECONDS) or 120)
end

-- Only decides what to record. `C_Timer.After` cannot be cancelled, so each arm is numbered and a
-- replaced one does nothing.
local function armDeadline(row, seconds)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return end
    row.deadline = (row.deadline or 0) + 1
    local armedAs = row.deadline
    pcall(timer.After, seconds, function()
        if attempt ~= row or row.done or row.deadline ~= armedAs then return end
        -- One longer wait for the player to answer Blizzard's dialog. Without an end the open
        -- attempt would refuse every later send.
        if row.secureConfirm and not row.dialogGrace then
            row.dialogGrace = true
            armDeadline(row, guidedSeconds())
            return
        end
        pcall(settleAttempt, BBB)
    end)
end

-- A bare name is on the sender's own realm, so it can match a `Name-Realm` spelling.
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

-- Nil when the frame holds exactly the hand-off's items, the refusal word when it holds others,
-- "empty", or false when it cannot be read.
local function frameVerdict(row)
    local held = stagedSlots(sendSlotCount(row.attachmentCap), row.isLocal)
    if held == nil then return false end
    if #held == 0 then return "empty" end
    return stagedVerdict(held, row.items)
end

-- A script post-hook on Blizzard's Send button that only reads. Do not use `hooksecurefunc` on the
-- protected call. The To: field still holds the name at the click; the game resets it only on
-- `MAIL_SEND_SUCCESS`.
local pressHookedOn = nil

-- Whether the player changed the items, read on each `MAIL_SEND_INFO_UPDATE` until the press. A
-- frame that empties while a mail command is with the server is the send taking it, unless the
-- press hook works and saw no press: then the command is a take and the player emptied the frame.
-- After a letter that went unseen (`localMail.unseen`) an empty frame is that letter's. The reading
-- from an earlier frame is kept too, because one from the press's own frame is the send's.
local function noteFrameChange(row)
    if row.mode ~= "guided_manual" or (row.sendSeen and not row.pressStale) then return end
    local verdict = frameVerdict(row)
    if verdict == false or (verdict == "empty" and localMail.unseen(row)) then return end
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

-- Back to waiting, after a press sent some other mail and left the items where they were.
local function awaitPress(row)
    row.sendSeen, row.sendsBefore = false, localMail.sendsMade()
    row.pressStale = nil
    row.sendForeign = nil
    row.secureConfirm = false
    row.dialogGrace = nil
    -- What the failed press left in the frame is the new starting point.
    row.frameChanged = frameVerdict(row) ~= nil
    row.frameChangedBefore = row.frameChanged
    row.frameReadAt = nil
    -- A watch has no deadline: it ends with its row.
    if not row.watch then armDeadline(row, guidedSeconds()) end
end

local function sendMoneyField(fn)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn)
    if not ok then return nil end
    return tonumber(value)
end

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
    -- The client refuses a mail with an empty To: field, so nothing was sent.
    if typed ~= nil and not typed:match("%S") then return end
    -- The mailbox may still answer the earlier press, so its reading holds too.
    local carried = row.pressStale and row.sendForeign
    row.sendSeen = true
    row.pressStale = nil
    row.sendForeign = nil
    row.dialogGrace = nil
    row.takesAtSend, row.sends = takesMade(), localMail.sendsMade()
    -- Another name means another mail.
    if typed ~= nil then
        row.sendForeign = not sameRecipient(BBB, typed, row.recipient)
    end
    -- An empty or unreadable frame is judged by the last reading from before this click's own
    -- frame.
    local verdict = frameVerdict(row)
    if verdict == "empty" or verdict == false then
        local changed = row.frameChanged
        local now = frameClock()
        if now ~= nil and row.frameReadAt == now then changed = row.frameChangedBefore end
        if changed then row.sendForeign = true end
    elseif verdict ~= nil then
        row.sendForeign = true
    end
    -- A task's mail carries no gold and no charge. The box is read as well, because Blizzard's Send
    -- applies it over our zeroes and resets it only once the mail went.
    local cod = sendMoneyField(_G.GetSendMailCOD)
    local money = sendMoneyField(_G.GetSendMailMoney)
    local boxed = moneyBoxCopper()
    if (cod ~= nil and cod > 0) or (money ~= nil and money > 0)
        or (boxed ~= nil and boxed > 0) then
        row.sendForeign = true
    end
    if carried then row.sendForeign = true end
    if not row.watch then armDeadline(row, observeSeconds()) end
end

local function installPressHook(row)
    row.sendsBefore = row.sendsBefore or localMail.sendsMade()
    local button = _G.SendMailMailButton
    if type(button) ~= "table" or not callable(button.HookScript) then return end
    if pressHookedOn == button then return end
    local ok = pcall(button.HookScript, button, "OnClick", function()
        pcall(notePress)
    end)
    if ok then pressHookedOn = button end
end

-- Whether a letter went since the wait began, or since the last one judged, with no press seen: the
-- gamepad's Send runs no script.
function localMail.unseen(row)
    local made = localMail.sendsMade()
    return pressHookedOn ~= nil and not row.sendSeen and made ~= nil and row.sendsBefore ~= nil
        and made ~= row.sendsBefore
end

-- Whether that letter is this mail: the frame's last reading was exactly the task's, and the mail
-- history, which reads the frame inside the call, has just written its recipient and neither gold
-- nor a charge. A row of it without items read an empty frame and proves nothing.
function localMail.unseenIsThis(row)
    if not localMail.unseen(row) then return false end
    row.sendsBefore = localMail.sendsMade()
    if row.frameChanged ~= false then return false end
    local ok, letters = pcall(BBB.MailHistoryRows, BBB, { kind = "sent" })
    local letter, now = ok and letters[1] or nil, ActionKit.serverNow(BBB)
    return letter ~= nil and now ~= nil and now - letter.at <= 1 and letter.items ~= nil
        and letter.money == 0 and letter.cod == 0
        and sameRecipient(BBB, letter.party, row.recipient)
end

-- Whether a `MAIL_SEND_SUCCESS` is this mail: `confirmed`, `unknown` when the press sent something
-- else and the items are gone, or nil to keep waiting.
local function guidedSendEvidence(row)
    -- Where presses can be seen, one must have been.
    if pressHookedOn ~= nil and not row.sendSeen then
        return localMail.unseenIsThis(row) and "confirmed" or nil
    end
    -- Here the player attached the items, so with no press seen the frame's last reading must have
    -- been exactly the task's.
    if row.watch and not row.sendSeen and row.frameChanged ~= false then return nil end
    -- The items must have left the frame. Compared by id alone, so an unreadable link never makes
    -- them look gone.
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

-- True when the event answered the wait (the answer is on `row`), false when it is not about this
-- mail.
local function guidedAnswer(row, event)
    -- `MAIL_SUCCESS` is a take's answer.
    if event == "MAIL_SUCCESS" then return false end
    if event == SEND_FAILED_EVENT or event == SECURE_CANCEL_EVENT then
        if not row.sendSeen then row.sendsBefore = localMail.sendsMade() end
        -- With no press seen, a failure is a take's.
        if event == SEND_FAILED_EVENT then
            if not row.sendSeen then return false end
            -- A take went out since the press, so this failure may be either's. One failure answers
            -- one take; the next with no take since is the send's.
            if takenSince(row.takesAtSend) then
                row.takesAtSend = row.takesAtSend + 1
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
            -- That mail was not the task's and did not go, so the task's mail can still be sent.
            awaitPress(row)
            return false
        end
        -- While Blizzard's dialog holds the mail, a failure can only be a take's.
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

-- One `pcall` per event: `RegisterEvent` raises on a name the client does not know, and a shared
-- one would lose the rest.
local function armObserver(self)
    if observeArmed then return end
    if not observeFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        local function heard(event)
            if localMail.taskAnswer(event) or event == "MAIL_SHOW" then return end
            local row = liveRow()
            if not row then return end
            if event == SECURE_CONFIRM_EVENT then
                -- The client is asking the player; that is not an answer yet.
                row.secureConfirm = true
                return
            end
            if event == SEND_INFO_EVENT then
                noteFrameChange(row)
                return
            end
            if row.watch then
                -- A watch ends with the visit and records nothing until its own mail is seen to
                -- leave.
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
                -- Settled as `unknown`, or an abandoned hand-off would block every send for the
                -- rest of the session.
                row.observedBy = event
            elseif row.mode == "guided_manual" then
                if not guidedAnswer(row, event) then return end
            elseif event == SEND_FAILED_EVENT then
                -- While Blizzard's dialog holds our mail, a failure can only be a take's.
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
    for _, event in ipairs(OTHER_EVENTS) do
        local ok = pcall(observeFrame.RegisterEvent, observeFrame, event)
        listenerState[event] = ok and "armed" or "unknown"
    end
    observeArmed = true
end

-- Safe to call twice. Answers the outcome word.
settleAttempt = function(self)
    local row = attempt
    if not row or row.done then
        return lastOutcome and lastOutcome.outcome or nil
    end
    row.done = true

    local outcome = row.observed or "unknown"
    local wireReason = nil

    -- The client may have refused our call without a mail event: that is a failure, not `unknown`.
    if outcome == "unknown" and row.token then
        local okRefusal, refusal = guarded(self.WorkflowActionRefusal, self, row.token)
        if okRefusal and refusal ~= nil and refusal ~= "unknown" then
            outcome, wireReason = "failed", refusal
        end
    end
    if outcome == "failed" and wireReason == nil then
        wireReason = BBB.MAIL_SEND_WIRE_REASONS.send_failed
    end

    if outcome == "unknown" and (row.mode == "adapter" or localMail.pressed(row)) then
        localMail.late = row
    end
    stopListening()
    if not row.isLocal then
        bookOutcome(self, row, outcome, wireReason)
    elseif outcome == "confirmed" then
        localMail.record(self, row)
    end

    lastOutcome = { outcome = outcome, taskUid = row.taskUid, observedBy = row.observedBy }
    attempt = nil
    if row.isLocal and callable(self.MailLocalSettled) then
        pcall(self.MailLocalSettled, self, outcome, row.recipient)
    end
    return outcome
end

-- ── commit: attach, check, send ─────────────────────────────────────────────
--
-- Runs only from a real OnClick. Every container call in this file stays inside this function.

local function result(prepared, refusalRecord, extra)
    local row = {
        taskUid = prepared and prepared.taskUid or nil,
        ok = refusalRecord == nil,
    }
    row.refusal = refusalRecord
    for key, value in pairs(extra or {}) do row[key] = value end
    return row
end

-- Whether the mail may hold units of a stack the player locked: the slot or item, `{}` where it
-- cannot be shown free, or nil. `own` holds the keys this click attached itself, each already
-- checked. For items attached by hand this relies on the client keeping an attached stack's bag
-- slot in use: if any stack of that item is locked, each attachment needs its own in-use, unlocked
-- slot of the same version, which also catches a part split off a locked stack.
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
    -- Holds back location captures while items move, or one would record a half-loaded mail. The
    -- capture runs once at the end.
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
            localMail.left = localMail.onTab(localMail.slots(prepared), prepared.tab)
            -- The stacks of a mail stopped here would go with the next letter the player writes.
            if row.refusal ~= nil and row.refusal.reason ~= "send_failed" then
                localMail.putBack(prepared, prepared.tab)
            end
        end
        return row
    end
    lockedName = nil

    if type(prepared) ~= "table" then
        return done(commitRefusal(nil, "validation_failed"))
    end
    if latched then return done(commitRefusal(prepared, "adapter_unsupported")) end

    -- The client silently drops a second `SendMail` while one is on its way.
    if attempt ~= nil and not attempt.done then
        return done(commitRefusal(prepared, "send_in_flight"))
    end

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

    -- Asked first: if the attached items cannot be read, sending is off for the session.
    if not callable(_G.GetSendMailItem) or not callable(_G.GetSendMailItemLink) then
        latched = true
        return done(commitRefusal(prepared, "adapter_unsupported"))
    end

    local fresh
    if prepared.isLocal then
        -- No task to read again: only the recipient and the mailbox can have changed, and the
        -- stacks are checked below.
        local waits = localMail.waits()
        if waits == nil and localMail.verdict(BBB, prepared.recipient) == "unverified" then
            waits = "recipient_unverified"
        end
        if waits ~= nil then return done(commitRefusal(prepared, waits)) end
        fresh = prepared.confirm
    elseif mailbox.modern() and not mailbox.guided() and localMail.taking() then
        return done(commitRefusal(prepared, "inbox_busy"))
    elseif not mailbox.guided() and localMail.written() then
        -- A name alone does not stop it: that is soon typed again.
        return done(commitRefusal(prepared, "letter_unfinished"))
    else
        -- The task is read again and compared with what the confirmation showed.
        local action, reason, chokeDiff = freshAction(BBB, prepared.taskUid)
        if not action then
            return done(commitRefusal(prepared, reason or "adapter_unsupported", chokeDiff))
        end
        local items, itemReason = readItems(action)
        if not items then
            return done(commitRefusal(prepared, itemReason or "validation_failed"))
        end
        -- The player may have skipped the item while the confirmation stood.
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

        -- The player may have removed the name while the confirmation stood, and `confirmDiff`
        -- compares only its spelling.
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

    -- Picking up a stack while a spell waits for an item (Disenchant, Prospecting) would cast it on
    -- that stack. Any answer but a plain no stops the press.
    local asked, aiming = guarded(_G.SpellIsTargeting)
    if asked and type(aiming) ~= "nil" and BBB.PlainValue(aiming) ~= false then
        return done(commitRefusal(prepared, "cursor_stuck"))
    end

    -- Cleared before anything is attached: a mail never goes out with a charge we could not clear.
    if not callable(_G.SetSendMailCOD) or not callable(_G.SetSendMailMoney) then
        return done(commitRefusal(prepared, "cod_not_clearable"))
    end
    if not guarded(_G.SetSendMailCOD, 0) or not guarded(_G.SetSendMailMoney, 0) then
        return done(commitRefusal(prepared, "cod_not_clearable"))
    end

    local cap = prepared.attachmentCap or attachmentCap()

    local held = stagedSlots(sendSlotCount(cap), prepared.isLocal)
    -- Keys of the stacks this click attaches, each checked before its pickup.
    local own = {}
    if held == nil then
        -- Nobody could say what the mail holds, so sending is off for the session.
        latched = true
        return done(commitRefusal(prepared, "adapter_unsupported"))
    end

    -- Already attached by the player or left by a refused send: used as it is. What an earlier press
    -- of ours left for another mail goes back first.
    local heldVerdict = #held > 0 and stagedVerdict(held, prepared.items) or nil
    if heldVerdict ~= nil and localMail.putBack(prepared, cap) then held, heldVerdict = {}, nil end
    -- From here on the tab holds stacks of this mail alone, and none the player attached.
    local ours = localMail.attached() ~= nil
    prepared.tab = heldVerdict == nil and (#held == 0 or ours) and cap or nil
    if heldVerdict ~= nil then
        -- Something else is attached, or a version that cannot be read. Nothing is added, sent or
        -- removed for the player.
        return done(commitRefusal(prepared, heldVerdict,
            { staged = #held, want = prepared.confirm.itemCount }))
    elseif #held == 0 then
        if callable(BBB.SetLocationCaptureBatch) then
            batchRaised = pcall(BBB.SetLocationCaptureBatch, BBB, true) and true or false
        end

        for _, picks in ipairs(prepared.staging) do
            for _, pick in ipairs(picks) do
                -- The player was carrying something: it goes back, and the click stops. Attaching
                -- it would mail an item nobody chose.
                local cursorOk, kind = guarded(_G.GetCursorInfo)
                if cursorOk and kind ~= nil then
                    guarded(_G.ClearCursor)
                    return done(commitRefusal(prepared, "cursor_stuck"))
                end

                -- The bags may have been sorted since the confirmation, so remembered slots alone
                -- could mail the wrong stack.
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
                    -- Nothing was picked up. After a client refusal the player drags the stack in,
                    -- and the next click checks the whole set. Not latched, because the slots can
                    -- still be read.
                    return done(commitRefusal(prepared,
                        verdict and "staging_refused" or "client_refused",
                        { call = PICKUP_CALL, bag = pick.bag, slot = pick.slot,
                          guidedManual = verdict ~= nil }))
                end

                guarded(_G.ClickSendMailItemButton)
                own[#own + 1] = "i:" .. pick.itemId .. (pick.variant and (":" .. pick.variant) or "")
                -- What the attach did not take goes back to its bag; the check below reports the
                -- gap.
                local stillHeld = select(2, guarded(_G.GetCursorInfo))
                if stillHeld ~= nil then guarded(_G.ClearCursor) end
            end
        end
        endBatch()
    end

    -- Compared as a whole: a check slot by slot can miss a stack that fell out.
    local verify = stagedSlots(sendSlotCount(cap), prepared.isLocal)
    if verify == nil then
        latched = true
        return done(commitRefusal(prepared, "adapter_unsupported"))
    end
    local setVerdict = stagedVerdict(verify, prepared.items)
    if setVerdict ~= nil then
        local missing = prepared.tab and localMail.missing(verify, prepared.items) or {}
        return done(commitRefusal(prepared, setVerdict,
            { staged = #verify, want = prepared.confirm.itemCount, missing = missing,
              sentence = setVerdict == "staging_mismatch"
                  and localMail.notAttached(prepared, missing) or nil }))
    end
    local heldAt = heldAttachment(verify, own, prepared.isLocal)
    if heldAt ~= nil then
        lockedName = heldAt.itemName
        return done(commitRefusal(prepared, "player_locked", heldAt))
    end

    -- Set again right before the call, in case the fields changed since.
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
        -- What the player's press is compared with.
        recipient = fresh.recipient,
        subject = fresh.subject,
        itemIds = itemIds,
        attachmentCap = cap,
        mode = "adapter",
        done = false,
    }

    -- Recorded before the call: afterwards nobody may know whether a mail left. A hand-off records
    -- the same.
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

    -- From here the mail events are about this send. The row's next paint arms a new watch if it
    -- needs one.
    watch = nil
    attempt, localMail.late = row, nil
    armObserver(BBB)

    if guidedOnly then
        installPressHook(row)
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
    -- One call per click, never a retry.
    local called, answered = pcall(send, fresh.recipient, fresh.subject, fresh.bodyText)
    row.sends = localMail.sendsMade()

    local verdict = ActionKit.refusalVerdict(BBB, row.token)
    if verdict then
        -- The client refused the call: the mail stays attached, checked and ready for the player's
        -- own Send, and that mode is saved.
        rememberGuided(BBB)
        row.mode = "guided_manual"
        row.token = nil
        installPressHook(row)
        armDeadline(row, guidedSeconds())
        return done(result(prepared, nil, {
            call = SEND_CALL,
            mode = "guided_manual",
            sentence = byHand,
            outcome = "unknown",
        }))
    end
    if not called or answered == false then
        -- The call failed outright, which is no protection refusal, so the mode stays. An event
        -- inside the call may have settled it already.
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

--- `context.token` is used up by the commit, so one confirmation sends one mail.
--- `context.onResult(result, armRefusal)` gets one of the two; `ActionArmRefusalText` words the
--- second.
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

--- A snapshot in fresh tables.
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
        latched = latched,
        sendCalls = sendCalls,
        inFlight = attempt ~= nil and not attempt.done,
        -- Blizzard's secure-transfer dialog holds the mail and the player has to answer it.
        secureConfirm = live ~= nil and live.secureConfirm == true or false,
        attempt = outstanding,
        listeners = listeners,
        outcome = lastOutcome and lastOutcome.outcome or nil,
        observedBy = lastOutcome and lastOutcome.observedBy or nil,
        attachmentCap = attachmentCap(),
    }
end

--- What became of a task's mail that was sent by the addon and given up on: its outcome once the
--- game answered, "unknown" while it may, nil once no answer can come any more.
function BBB:MailSendLateOutcome(taskUid)
    for _, row in pairs({ attempt, localMail.late }) do
        if row.taskUid == taskUid and not row.watch then return "unknown" end
    end
    if lastOutcome == nil or lastOutcome.taskUid ~= taskUid or lastOutcome.outcome == "unknown" then
        return nil
    end
    return lastOutcome.outcome
end

-- ── A task's mail the player sends by hand ──────────────────────────────────
--
-- By default the player attaches and sends, and the watch only reads: it attaches, clears and calls
-- nothing. It counts a send only when the recipient, the items and the empty money fields were the
-- task's; any other mail leaves it waiting.

-- A changed task needs a new watch, or the player's send of the new list would read as another
-- mail.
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

--- Called on every paint, with the record shown before as `standing`. A watch whose send the player
--- pressed is not replaced until the mailbox answers. Answers whether one stands.
function BBB:MailSendGuidedArm(prepared, standing)
    if type(prepared) ~= "table" or type(prepared.items) ~= "table" then return false end
    if attempt ~= nil and not attempt.done then return false end
    if not mailbox.windowShown() then
        -- The mailbox still owes an answer; only closing it ends the wait.
        if watch ~= nil and watch.sendSeen and not watch.done and mailbox.at() then
            if prepared.handoff ~= watch then prepared.handoff = nil end
            return false
        end
        if watch ~= nil then dropWatch() end
        prepared.handoff = nil
        return false
    end
    local held = type(standing) == "table" and standing.handoff or nil
    if type(held) == "table" and not held.settled and held ~= localMail.late
        and watchesSameMail(held, prepared) then
        prepared.handoff = held
    end
    local row = prepared.handoff
    -- A stale press gives way only when no dialog holds its mail and no command is with the server.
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
        row.frameChanged = frameVerdict(row) ~= nil
        row.frameChangedBefore = row.frameChanged
        prepared.handoff = row
    end
    watch = row
    installPressHook(row)
    armObserver(self)
    return true
end

--- `confirmed` once the mail was seen to leave, else `unknown` with `{ pending = true }` while a
--- press, or a letter that may be this one, waits for its answer, `{ discard = true }` once the watch
--- ended without one, or `{}`. `late` beside `discard` says that the visit ended on the press and the
--- answer may still come.
function BBB:MailSendGuidedObserve(prepared)
    local row = type(prepared) == "table" and prepared.handoff or nil
    if type(row) ~= "table" then return "unknown", {} end
    if row.observed == "confirmed" then return "confirmed", {} end
    if watch ~= row then return "unknown", { discard = true, late = localMail.late == row } end
    if row.sendSeen or (row.frameChanged == false and localMail.unseen(row)) then
        return "unknown", { pending = true }
    end
    return "unknown", {}
end

--- Records the result, the finished task and the ledger row, once. Never `action_attempted`: no
--- call of ours was made.
function BBB:MailSendGuidedSettle(prepared)
    local row = type(prepared) == "table" and prepared.handoff or nil
    if type(row) ~= "table" then return "unknown" end
    if row.settled then return row.settled end
    if row.observed ~= "confirmed" then return "unknown" end
    row.settled, row.subject = "confirmed", prepared.subject
    bookSent(self, row)
    if watch == row then dropWatch() end
    return "confirmed"
end

-- ── The adapter ─────────────────────────────────────────────────────────────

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
        -- `~= false`, as the other families read the logistics switch.
        enabled = function() return not latched and BBB.LOGISTICS_ENABLED ~= false end,
        describe = function()
            local capability = BBB:MailSendCapability()
            return {
                available = capability.available,
                reason = capability.reason,
                generation = capability.generation,
            }
        end,
        -- No secure frame is involved. Arming only records the client's state for the commit to
        -- compare.
        arm = function(prepared)
            if type(prepared) ~= "table" then return false end
            prepared.armToken = ActionKit.armCall(BBB, prepared.taskUid, nil)
            return true
        end,
        commit = function(prepared) return commit(prepared) end,
    })
end

-- Actions.lua takes a published `*EnsureAdapter` as proof that the family's file is loaded, so keep
-- the name.
function BBB:MailEnsureAdapter()
    ensureRegistered(self)
    if not callable(self.ActionAdapter) then return false end
    local ok, entry = guarded(self.ActionAdapter, self, "mail")
    return ok and entry ~= nil
end
