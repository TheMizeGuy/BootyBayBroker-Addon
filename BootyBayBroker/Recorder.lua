-- Recorder.lua — `/bbb record`, the in-client evidence recorder.
--
-- The in-client checklist needs, per step: which client function was called, with what
-- arguments, which events followed and how long after, and what the client said in
-- chat; a mail row also carries the inbox as the client answered then (`mail`, and
-- `evmail` from the event that followed). `/bbb record on`, perform the step,
-- `/bbb record dump`, paste the block back.
--
-- Its own file because Probe.lua may not NAME a restricted call anywhere, while a
-- post-hook recorder must name each symbol it hooks. This file's rule instead
-- (test_action_recorder.lua, comments included, with negative controls): every
-- restricted name lives inside a double-quoted string literal, at least one an
-- argument of the client's hook installer, and none is ever a call site. At runtime a
-- stub under every restricted name must never fire across a full session.
--
-- A secure post-hook runs AFTER the client's call with the same arguments and cannot
-- block, alter or make it. It never sees return values, hand-typed calls, or a call
-- that RAISED; those gaps are recorded (`ret` reads `unobserved`), never guessed.
-- The install block names one symbol per line on purpose (a loop over names would put
-- them outside a hook argument); each family installs in its own pcall.
--
-- The store is the only place holding verbatim client values: a ring of
-- MAX_RECORD_ROWS, a byte cap on every field, a `dropped` counter. Local, uploads
-- nothing, joins no consent lane, absent from the help list.

local _, BBB = ...

-- ── Bounds ──────────────────────────────────────────────────────────────────
-- File-locals, so nothing off-disk can widen them. The store's shape is
-- `docs/specs/economy-suite/08-harness-verification-release.md` § 5.1b.
local MAX_RECORD_ROWS = 200
local MAX_CALL_BYTES = 40
local MAX_ARGS_BYTES = 160
local MAX_RET_BYTES = 160
local MAX_EVENT_BYTES = 80
-- One rendered argument's cap, so one huge argument cannot crowd out the rest.
local MAX_ARG_BYTES = 40
-- Arguments rendered before an ellipsis (`arity` still states the count).
local MAX_ARGS_RENDERED = 8
-- One inbox reading (`mail`, `evmail`), and a sender's and a subject's share of it,
-- small enough that the counts after them are never cut.
local MAX_MAIL_BYTES = 120
local MAX_MAIL_SENDER_BYTES = 20
local MAX_MAIL_SUBJECT_BYTES = 34

-- One chat line's ceiling in bytes; cells pack up to it, the row number leading every
-- line.
local RECORD_LINE_MAX = 150
local SEPARATOR = " · "

-- What a post-hook can say about a return value: "cannot see" differs from "answered
-- nothing".
local RET_UNOBSERVED = "unobserved"

-- ── Session state ───────────────────────────────────────────────────────────
-- `rows` is the LIVE table the stored record references, so an append reaches
-- SavedVariables at the next flush.
local rows = {}
local dropped = 0
local recording = false
-- Whether a session was OPENED this login: a dump with none sends the owner to `on`,
-- while a session that recorded nothing still prints its block ("no hooked symbol
-- fired" is an observation).
local sessionOpened = false
local recordStore = nil
local startedAt = nil
local startedFrame = nil
-- Hooks cannot be removed, so `off` stops RECORDING and every hook checks the flag
-- first.
local hooksInstalled = false
local recorderFrame = nil
local eventsArmed = false

-- ── Reading the client without trusting it ──────────────────────────────────
-- Every read is pcall'd: `_G` and namespaces can carry another addon's metatable, and
-- the slash handler is not wrapped.

local function readGlobal(name)
    return _G[name]
end

local function globalValue(name)
    local ok, value = pcall(readGlobal, name)
    if not ok then return nil end
    return value
end

local function readMember(container, key)
    return container[key]
end

--- Whether `name` is a callable global, asked before every install: the hook installer
--- raises on a non-function, and Blizzard has withdrawn auction APIs before.
local function hookableGlobal(name)
    return type(globalValue(name)) == "function"
end

local function memberFunction(container, key)
    if type(container) ~= "table" then return nil end
    local ok, value = pcall(readMember, container, key)
    if not ok or type(value) ~= "function" then return nil end
    return value
end

--- The namespace half: a modern client publishes its write surfaces as members, not
--- globals.
local function hookableMember(container, key)
    return memberFunction(container, key) ~= nil
end

--- A client-answered string, capped and stripped of `|`, through BBB.SafeEcho with a
--- local fallback.
local function safe(text, limit)
    if type(BBB.SafeEcho) == "function" then
        local ok, value = pcall(BBB.SafeEcho, text, limit)
        if ok and type(value) == "string" then return value end
    end
    local plain = (tostring(text or ""):gsub("|", ""))
    if #plain > limit then plain = plain:sub(1, limit) end
    return plain
end

-- What a SECRET value renders as (Retail 12.x): a secret raises on comparison,
-- arithmetic and string work, so the client's predicate is asked first.
local SECRET_TOKEN = "secret"

local function isSecret(value)
    local predicate = globalValue("issecretvalue")
    if type(predicate) ~= "function" then return false end
    local ok, secret = pcall(predicate, value)
    -- A predicate that raises cannot vouch for the value.
    return not ok or secret == true
end

--- A client-answered value as a stable, untranslated token, diffable across runs and
--- locales.
local function token(value)
    if value == nil then return "nil" end
    if isSecret(value) then return SECRET_TOKEN end
    local kind = type(value)
    if kind == "boolean" then return value and "true" or "false" end
    if kind == "number" then
        -- NaN first: every comparison below would answer false.
        if value ~= value then return "nan" end
        if value == math.huge then return "inf" end
        if value == -math.huge then return "-inf" end
        -- `%d` is a C cast on 5.1-family VMs, so only int32 values take it.
        if value == math.floor(value) and value >= -2147483648 and value <= 2147483647 then
            return ("%d"):format(value)
        end
        return ("%.4g"):format(value)
    end
    if kind == "string" then
        local text = safe(value, MAX_ARG_BYTES)
        if text == "" then return "empty" end
        return text
    end
    -- A table, function or userdata renders as its KIND (`tostring` gives an address
    -- that differs between runs).
    return kind
end

--- The frame clock, the only sub-second one: offsets within a session are measured
--- here; the wall clock stamps only its start.
local function frameClock()
    local get = globalValue("GetTime")
    if type(get) ~= "function" then return nil end
    local ok, value = pcall(get)
    if not ok or type(value) ~= "number" or value ~= value then return nil end
    return value
end

local function elapsed()
    local now = frameClock()
    if now == nil or startedFrame == nil then return 0 end
    return now - startedFrame
end

--- Seconds to one decimal, for every RENDERED offset, so runs diff line for line.
local function tenths(seconds)
    return ("%.1f"):format(math.floor((tonumber(seconds) or 0) * 10 + 0.5) / 10)
end

-- ── The inbox reading ───────────────────────────────────────────────────────
-- `pend:<command pending> held:<mails held> total:<mails the character has>`, then
-- `m<index>:sender/subject/money/cod/items/read` for one mail. `/` joins the header
-- because `|` is a chat escape and `safe` strips it. A read that raised says `raised`.

local READ_RAISED = "raised"

local function commandPending()
    local pending = memberFunction(globalValue("C_Mail"), "IsCommandPending")
    if not pending then return token(nil) end
    local ok, value = pcall(pending)
    if not ok then return READ_RAISED end
    return token(value)
end

local function inboxCounts()
    local read = globalValue("GetInboxNumItems")
    if type(read) ~= "function" then return token(nil), token(nil) end
    local ok, held, total = pcall(read)
    if not ok then return READ_RAISED, READ_RAISED end
    return token(held), token(total)
end

--- Whether a take call's first argument can name a mail.
local function mailIndex(value)
    return type(value) == "number" and not isSecret(value) and value == math.floor(value)
        and value >= 1 and value <= 2147483647
end

--- GetInboxHeaderInfo's cells 3, 4, 5, 6, 8 and 9; `none` where it answers nothing.
local function headerCell(index)
    local key = "m" .. token(index) .. ":"
    local read = globalValue("GetInboxHeaderInfo")
    if type(read) ~= "function" then return key .. token(nil) end
    local ok, _, _, sender, subject, money, cod, _, items, wasRead = pcall(read, index)
    if not ok then return key .. READ_RAISED end
    local cells = { safe(token(sender), MAX_MAIL_SENDER_BYTES),
        safe(token(subject), MAX_MAIL_SUBJECT_BYTES), token(money), token(cod), token(items),
        token(wasRead) }
    for _, cell in ipairs(cells) do
        if cell ~= token(nil) then return key .. table.concat(cells, "/") end
    end
    return key .. "none"
end

--- The inbox as the client answers it now, with mail `index`'s header where one is
--- named.
local function mailReading(index)
    local held, total = inboxCounts()
    local text = "pend:" .. commandPending() .. " held:" .. held .. " total:" .. total
    if mailIndex(index) then text = text .. " " .. headerCell(index) end
    return safe(text, MAX_MAIL_BYTES)
end

-- ── The ring ────────────────────────────────────────────────────────────────

--- Append one row, dropping the OLDEST when full (unlike the probe's refusal list): a
--- checklist step wants the rows closest to its outcome.
local function appendRow(row)
    if #rows >= MAX_RECORD_ROWS then
        table.remove(rows, 1)
        dropped = dropped + 1
        if type(recordStore) == "table" then recordStore.dropped = dropped end
    end
    rows[#rows + 1] = row
end

--- Render up to MAX_ARGS_RENDERED arguments, joined, capped.
local function joinArgs(count, ...)
    local parts = {}
    for i = 1, count do
        if i > MAX_ARGS_RENDERED then
            parts[#parts + 1] = "..."
            break
        end
        parts[#parts + 1] = token((select(i, ...)))
    end
    return safe(table.concat(parts, ","), MAX_ARGS_BYTES)
end

--- One observed call. Runs inside the CLIENT'S call frame, so it must not raise:
--- every read is local, every string goes through `safe`, the flag test is first.
local function recordCall(call, ...)
    if not recording then return nil end
    local arity = select("#", ...)
    local row = {
        t = elapsed(),
        call = safe(call, MAX_CALL_BYTES),
        arity = arity,
        args = joinArgs(arity, ...),
        ret = safe(RET_UNOBSERVED, MAX_RET_BYTES),
    }
    appendRow(row)
    return row
end

--- A closure per symbol: a post-hook is never told which function it is hooked to.
local function noteFor(call)
    return function(...)
        recordCall(call, ...)
    end
end

--- A mail symbol's closure: the row also reads the inbox as the call left it, and the
--- header of the mail a take's first argument names.
local function mailNoteFor(call)
    return function(...)
        local row = recordCall(call, ...)
        if row then row.mail = mailReading((...)) end
    end
end

-- ── The event half ──────────────────────────────────────────────────────────
-- A bounded watch list on a private frame, armed only while recording. The protection
-- refusals are absent: Probe.lua owns the session's one listener, which this file
-- arms and reads at dump time.
local WATCHED_EVENTS = {
    "AUCTION_HOUSE_AUCTION_CREATED",
    "AUCTION_MULTISELL_START",
    "AUCTION_MULTISELL_UPDATE",
    "AUCTION_MULTISELL_FAILURE",
    "AUCTION_OWNED_LIST_UPDATE",
    -- The owned list's round trip and the throttle traffic around it, which tell a lost
    -- query from an early answer.
    "OWNED_AUCTIONS_UPDATED",
    "AUCTION_CANCELED",
    "AUCTION_HOUSE_AUCTIONS_EXPIRED",
    "AUCTION_HOUSE_NEW_BID_RECEIVED",
    "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
    "ITEM_LOCK_CHANGED",
    "BAG_UPDATE_DELAYED",
    "TRADE_SKILL_UPDATE",
    "CRAFT_UPDATE",
    "UI_ERROR_MESSAGE",
    "UI_INFO_MESSAGE",
    "CHAT_MSG_SYSTEM",
}

-- Watched too, and each one's row or stamp also reads the inbox and its first mail.
local MAIL_EVENTS = {
    "MAIL_SHOW",
    "MAIL_CLOSED",
    "MAIL_INBOX_UPDATE",
    "MAIL_SUCCESS",
    "MAIL_FAILED",
    "MAIL_SEND_SUCCESS",
    "CLOSE_INBOX_ITEM",
    "UPDATE_PENDING_MAIL",
    "MAIL_OPEN_ALL_CANCELED",
    "SECURE_TRANSFER_CONFIRM_TAKE_MAIL_MONEY",
    "SECURE_TRANSFER_CANCEL",
    "PLAYER_MONEY",
}
local isMailEvent = {}
for _, name in ipairs(MAIL_EVENTS) do
    isMailEvent[name] = true
    WATCHED_EVENTS[#WATCHED_EVENTS + 1] = name
end

-- Retail and WoW Forever: the loot window, every other event the loot session hears and the
-- casts the loot sightings capture reads (Sightings.lua), watched beside the list above. A
-- LOOT_READY or LOOT_OPENED takes a row of its own whose `args` carries, after the event's
-- payload (and at LOOT_READY `inst:<in an instance>/<its kind> grp:<members>/<loot
-- method>`), a reading of every slot made inside the event: `s<slot>:<type>/<link read: L
-- or ->/<pairs>/<first source's GUID type>:<its quantity>/<count>/<locked>/<quest>`, then
-- `/<item id>.<bonus count>.<first bonus>` for a link read. Each event in OWN takes a row
-- of its own too, in the order it came. The GUID, a link, a chat line and a name are never
-- kept: a link only as its item's id and version, a line or a name only as whether it
-- reads plain. The loot session's own credits (BBB:LootSessionListen) take rows called
-- `LS`.
local Loot = {
    EVENTS = { "LOOT_READY", "LOOT_OPENED", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_LOOT",
        "LOOT_SLOT_CLEARED", "LOOT_SLOT_CHANGED", "LOOT_CLOSED", "START_LOOT_ROLL",
        "CANCEL_LOOT_ROLL", "LOOT_ROLLS_COMPLETE", "LOOT_ITEM_ROLL_WON", "CHAT_MSG_MONEY",
        "CHAT_MSG_LOOT", "BAG_UPDATE", "ENCOUNTER_LOOT_RECEIVED", "SHOW_LOOT_TOAST" },
    READS = { LOOT_READY = true, LOOT_OPENED = true },
    OWN = { LOOT_READY = true, LOOT_OPENED = true, LOOT_SLOT_CLEARED = true,
        LOOT_SLOT_CHANGED = true, LOOT_CLOSED = true, START_LOOT_ROLL = true,
        CANCEL_LOOT_ROLL = true, LOOT_ROLLS_COMPLETE = true, LOOT_ITEM_ROLL_WON = true,
        CHAT_MSG_MONEY = true, CHAT_MSG_LOOT = true, BAG_UPDATE = true, PLAYER_MONEY = true,
        ENCOUNTER_LOOT_RECEIVED = true, SHOW_LOOT_TOAST = true },
    MAX_SLOTS = 64,
    -- An item link's fields: the id, the bonus count, the first bonus.
    ITEM_FIELD = 1, BONUS_COUNT_FIELD = 13, FIRST_BONUS_FIELD = 14,
    -- The call a credit's row names; no event stamps it.
    CREDIT = "LS",
    armed = false,
    listening = false,
}

function Loot.onLootClient()
    local version = BBB.GetGameVersion
    if type(version) ~= "function" then return false end
    local ok, answer = pcall(version, BBB)
    return ok and (answer == "retail" or answer == "forever")
end

-- A getter's returns, packed with their count `n`, or nil where it is absent or raised.
function Loot.pack(ok, ...)
    if not ok then return nil end
    local results = { n = select("#", ...) }
    for i = 1, results.n do results[i] = (select(i, ...)) end
    return results
end

function Loot.call(name, ...)
    local f = globalValue(name)
    if type(f) ~= "function" then return nil end
    return Loot.pack(pcall(f, ...))
end

-- A getter's first answer as a token: `raised` where it is absent or raised.
function Loot.first(results)
    if results == nil then return READ_RAISED end
    return token(results[1])
end

-- A yes or no the client answered, as 1 or 0.
function Loot.flag(value)
    if isSecret(value) then return SECRET_TOKEN end
    if value == true then return "1" end
    if value == false then return "0" end
    return token(value)
end

-- A chat line's text or its sender, as whether it reads plain; never the words.
function Loot.said(value)
    if isSecret(value) then return SECRET_TOKEN end
    if type(value) == "string" then return "plain" end
    return token(value)
end

-- An item link as `<item id>.<bonus count>.<first bonus>`, never the link: `0` for a field
-- the link leaves empty, `?` for one that is not a whole number, `other` for a link that
-- names no item.
function Loot.itemOf(link)
    if isSecret(link) then return SECRET_TOKEN end
    if type(link) ~= "string" then return token(link) end
    local payload = link:match("item:([^|%[%]]*)")
    if payload == nil then return "other" end
    local fields = {}
    for field in (payload .. ":"):gmatch("([^:]*):") do
        fields[#fields + 1] = field
        if #fields >= Loot.FIRST_BONUS_FIELD then break end
    end
    local function part(index)
        local field = fields[index]
        if field == nil or field == "" then return "0" end
        if not field:match("^%-?%d+$") or #field > 10 then return "?" end
        return field
    end
    return part(Loot.ITEM_FIELD) .. "." .. part(Loot.BONUS_COUNT_FIELD) .. "."
        .. part(Loot.FIRST_BONUS_FIELD)
end

function Loot.slot(slot)
    local kind = Loot.call("GetLootSlotType", slot)
    local link = Loot.call("GetLootSlotLink", slot)
    link = link and link[1]
    local read = "-"
    if isSecret(link) then read = SECRET_TOKEN elseif type(link) == "string" then read = "L" end
    local sources = Loot.call("GetLootSourceInfo", slot)
    local pairCount, first = 0, "none"
    if sources == nil then
        first = READ_RAISED
    else
        pairCount = math.floor(sources.n / 2)
        local guid = sources[1]
        if isSecret(guid) then
            first = SECRET_TOKEN
        elseif type(guid) == "string" then
            first = guid:match("^(%a+)%-") or "other"
        end
        if pairCount > 0 then first = first .. ":" .. token(sources[2]) end
    end
    local info = Loot.call("GetLootSlotInfo", slot)
    local marks = READ_RAISED
    if info ~= nil then
        marks = token(info[3]) .. "/" .. Loot.flag(info[6]) .. "/" .. Loot.flag(info[7])
    end
    local cell = ("s%d:%s/%s/%d/%s/%s"):format(slot, kind and token(kind[1]) or READ_RAISED, read,
        pairCount, first, marks)
    if read == "L" then cell = cell .. "/" .. Loot.itemOf(link) end
    return cell
end

-- Every slot of the open loot window, as the client answers inside the event.
function Loot.reading()
    local count = Loot.call("GetNumLootItems")
    if count == nil then return "loot:" .. READ_RAISED end
    local n = count[1]
    if isSecret(n) or type(n) ~= "number" or n ~= n then return "loot:" .. token(n) end
    local cells = { "loot:" .. token(n) }
    for slot = 1, math.min(math.floor(n), Loot.MAX_SLOTS) do cells[#cells + 1] = Loot.slot(slot) end
    return table.concat(cells, " ")
end

-- Whether the player is in an instance and of what kind, and the group's size and loot
-- method, as LOOT_READY finds them.
function Loot.place()
    local inside = Loot.call("IsInInstance")
    local where = READ_RAISED
    if inside ~= nil then where = token(inside[1]) .. "/" .. token(inside[2]) end
    local method = nil
    local modern = memberFunction(globalValue("C_PartyInfo"), "GetLootMethod")
    if modern then method = Loot.pack(pcall(modern)) end
    if method == nil or method[1] == nil then method = Loot.call("GetLootMethod") or method end
    return "inst:" .. where .. " grp:" .. Loot.first(Loot.call("GetNumGroupMembers")) .. "/"
        .. (method and token(method[1]) or token(nil))
end

-- A roll's item and count as the client answers them for its id.
function Loot.roll(rollID)
    if isSecret(rollID) then return SECRET_TOKEN end
    local link = Loot.call("GetLootRollItemLink", rollID)
    local info = Loot.call("GetLootRollItemInfo", rollID)
    return Loot.itemOf(link and link[1]) .. "/" .. (info and token(info[3]) or READ_RAISED)
end

-- What an event's row keeps of its payload where it is not every argument as it came.
Loot.ARGS = {
    LOOT_READY = function(...)
        return joinArgs(select("#", ...), ...) .. " " .. Loot.place()
    end,
    START_LOOT_ROLL = function(...)
        return joinArgs(select("#", ...), ...) .. " roll:" .. Loot.roll((...))
    end,
    LOOT_ITEM_ROLL_WON = function(link, ...)
        local rest = joinArgs(select("#", ...), ...)
        if rest == "" then return "won:" .. Loot.itemOf(link) end
        return "won:" .. Loot.itemOf(link) .. " " .. rest
    end,
    CHAT_MSG_MONEY = function(text, sender)
        return "text:" .. Loot.said(text) .. " who:" .. Loot.said(sender)
    end,
    CHAT_MSG_LOOT = function(text, sender)
        return "text:" .. Loot.said(text) .. " who:" .. Loot.said(sender)
    end,
    PLAYER_MONEY = function()
        return "purse:" .. Loot.first(Loot.call("GetMoney"))
    end,
    ENCOUNTER_LOOT_RECEIVED = function(encounterID, itemID, link, quantity, player)
        return joinArgs(2, encounterID, itemID) .. " item:" .. Loot.itemOf(link) .. " qty:"
            .. token(quantity) .. " who:" .. Loot.said(player)
    end,
    SHOW_LOOT_TOAST = function(kind, link, quantity, _, _, personal, method)
        return token(kind) .. " item:" .. Loot.itemOf(link) .. " qty:" .. token(quantity)
            .. " personal:" .. Loot.flag(personal) .. " method:" .. token(method)
    end,
}

-- One loot session credit (`fn(kind, ...)` of BBB:LootSessionListen) on a row of its own.
function Loot.onCredit(kind, ...)
    if not recording then return end
    local count = select("#", ...)
    local parts = { token(kind) }
    for i = 1, math.min(count, MAX_ARGS_RENDERED) do parts[#parts + 1] = token((select(i, ...))) end
    appendRow({
        t = elapsed(),
        call = Loot.CREDIT,
        arity = count + 1,
        args = safe(table.concat(parts, " "), MAX_ARGS_BYTES),
        ret = safe(RET_UNOBSERVED, MAX_RET_BYTES),
    })
end

-- The listener is held for the session: it cannot be taken back, so it checks the flag.
function Loot.listen(self)
    if Loot.listening or type(self.LootSessionListen) ~= "function" then return end
    local ok, held = pcall(self.LootSessionListen, self, Loot.onCredit)
    Loot.listening = ok and held == true
end

--- One observed event. It stamps the newest row if that row has no event yet (the
--- first event after a call explains it) and is not a loot session credit; otherwise it
--- takes its own row. A mail event's stamp is `evmail`, so the row's own `mail`
--- reading survives beside it.
local function recordEvent(event, ...)
    if not recording then return end
    local now = elapsed()
    local mailEvent = isMailEvent[event] == true
    local lootEvent = Loot.armed and Loot.OWN[event] == true
    local newest = rows[#rows]
    if not lootEvent and type(newest) == "table" and newest.call ~= Loot.CREDIT
        and (newest.ev == nil or newest.ev == "") then
        newest.ev = safe(token(event) .. "+" .. tenths(now - (newest.t or now)),
            MAX_EVENT_BYTES)
        if mailEvent then newest.evmail = mailReading(1) end
        return
    end
    local arity = select("#", ...)
    local args
    local shape = lootEvent and Loot.ARGS[event] or nil
    if shape then
        local ok, text = pcall(shape, ...)
        args = safe(ok and type(text) == "string" and text or READ_RAISED, MAX_ARGS_BYTES)
    else
        args = joinArgs(arity, ...)
    end
    local row = {
        t = now,
        call = safe(token(event), MAX_CALL_BYTES),
        arity = arity,
        args = args,
        ret = safe(RET_UNOBSERVED, MAX_RET_BYTES),
    }
    if mailEvent then row.mail = mailReading(1) end
    if lootEvent and Loot.READS[event] then
        local ok, reading = pcall(Loot.reading)
        row.args = safe(row.args .. " " .. (ok and reading or ("loot:" .. READ_RAISED)),
            MAX_ARGS_BYTES)
    end
    appendRow(row)
end

local function onRecorderEvent(_, event, ...)
    recordEvent(event, ...)
end

--- The private frame, created once. Without CreateFrame the event column is lost and
--- the call transcript kept.
local function ensureFrame()
    if recorderFrame then return recorderFrame end
    local create = globalValue("CreateFrame")
    if type(create) ~= "function" then return nil end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    if type(frame.SetScript) == "function" then
        pcall(frame.SetScript, frame, "OnEvent", onRecorderEvent)
    end
    recorderFrame = frame
    return recorderFrame
end

local function armEvents()
    local frame = ensureFrame()
    if not frame or type(frame.RegisterEvent) ~= "function" then return false end
    -- Each registration in its OWN pcall: an event a flavor does not publish raises.
    for _, name in ipairs(WATCHED_EVENTS) do
        pcall(frame.RegisterEvent, frame, name)
    end
    if Loot.onLootClient() then
        for _, name in ipairs(Loot.EVENTS) do
            if name == "UNIT_SPELLCAST_SUCCEEDED" and type(frame.RegisterUnitEvent) == "function" then
                pcall(frame.RegisterUnitEvent, frame, name, "player")
            else
                pcall(frame.RegisterEvent, frame, name)
            end
        end
        Loot.armed = true
    end
    eventsArmed = true
    return true
end

local function disarmEvents()
    if not eventsArmed then return end
    local frame = recorderFrame
    eventsArmed = false
    local loot = Loot.armed
    Loot.armed = false
    if not frame or type(frame.UnregisterEvent) ~= "function" then return end
    for _, name in ipairs(WATCHED_EVENTS) do
        pcall(frame.UnregisterEvent, frame, name)
    end
    if loot then
        for _, name in ipairs(Loot.EVENTS) do pcall(frame.UnregisterEvent, frame, name) end
    end
end

-- ── The hooks ───────────────────────────────────────────────────────────────
-- One line per symbol, named only as an argument of the hook installer, grouped by
-- family.

local function installLegacyAuctionHooks()
    if hookableGlobal("PostAuction") then
        hooksecurefunc("PostAuction", noteFor("PostAuction"))
    end
    if hookableGlobal("StartAuction") then
        hooksecurefunc("StartAuction", noteFor("StartAuction"))
    end
    if hookableGlobal("PlaceAuctionBid") then
        hooksecurefunc("PlaceAuctionBid", noteFor("PlaceAuctionBid"))
    end
    if hookableGlobal("PlaceBid") then
        hooksecurefunc("PlaceBid", noteFor("PlaceBid"))
    end
    if hookableGlobal("BuyoutAuction") then
        hooksecurefunc("BuyoutAuction", noteFor("BuyoutAuction"))
    end
    if hookableGlobal("CancelAuction") then
        hooksecurefunc("CancelAuction", noteFor("CancelAuction"))
    end
    if hookableGlobal("ClickAuctionSellItemButton") then
        hooksecurefunc("ClickAuctionSellItemButton", noteFor("ClickAuctionSellItemButton"))
    end
end

local function installModernAuctionHooks()
    local house = globalValue("C_AuctionHouse")
    if hookableMember(house, "PostItem") then
        hooksecurefunc(house, "PostItem", noteFor("C_AuctionHouse.PostItem"))
    end
    if hookableMember(house, "PostCommodity") then
        hooksecurefunc(house, "PostCommodity", noteFor("C_AuctionHouse.PostCommodity"))
    end
    if hookableMember(house, "ConfirmPostItem") then
        hooksecurefunc(house, "ConfirmPostItem", noteFor("C_AuctionHouse.ConfirmPostItem"))
    end
    if hookableMember(house, "ConfirmPostCommodity") then
        hooksecurefunc(house, "ConfirmPostCommodity",
            noteFor("C_AuctionHouse.ConfirmPostCommodity"))
    end
    if hookableMember(house, "PlaceBid") then
        hooksecurefunc(house, "PlaceBid", noteFor("C_AuctionHouse.PlaceBid"))
    end
    if hookableMember(house, "StartCommoditiesPurchase") then
        hooksecurefunc(house, "StartCommoditiesPurchase",
            noteFor("C_AuctionHouse.StartCommoditiesPurchase"))
    end
    if hookableMember(house, "ConfirmCommoditiesPurchase") then
        hooksecurefunc(house, "ConfirmCommoditiesPurchase",
            noteFor("C_AuctionHouse.ConfirmCommoditiesPurchase"))
    end
    if hookableMember(house, "CancelCommoditiesPurchase") then
        hooksecurefunc(house, "CancelCommoditiesPurchase",
            noteFor("C_AuctionHouse.CancelCommoditiesPurchase"))
    end
    if hookableMember(house, "CancelAuction") then
        hooksecurefunc(house, "CancelAuction", noteFor("C_AuctionHouse.CancelAuction"))
    end
    if hookableMember(house, "QueryOwnedAuctions") then
        hooksecurefunc(house, "QueryOwnedAuctions", noteFor("C_AuctionHouse.QueryOwnedAuctions"))
    end
    -- The legacy client's bare-global spellings too: the generation is a RUNTIME
    -- property, so both are hooked rather than picked by flavor.
    if hookableGlobal("StartCommoditiesPurchase") then
        hooksecurefunc("StartCommoditiesPurchase", noteFor("StartCommoditiesPurchase"))
    end
    if hookableGlobal("ConfirmCommoditiesPurchase") then
        hooksecurefunc("ConfirmCommoditiesPurchase", noteFor("ConfirmCommoditiesPurchase"))
    end
    if hookableGlobal("CancelCommoditiesPurchase") then
        hooksecurefunc("CancelCommoditiesPurchase", noteFor("CancelCommoditiesPurchase"))
    end
    if hookableGlobal("PostItem") then
        hooksecurefunc("PostItem", noteFor("PostItem"))
    end
    if hookableGlobal("PostCommodity") then
        hooksecurefunc("PostCommodity", noteFor("PostCommodity"))
    end
    if hookableGlobal("ConfirmPostItem") then
        hooksecurefunc("ConfirmPostItem", noteFor("ConfirmPostItem"))
    end
    if hookableGlobal("ConfirmPostCommodity") then
        hooksecurefunc("ConfirmPostCommodity", noteFor("ConfirmPostCommodity"))
    end
end

local function installMailHooks()
    if hookableGlobal("SendMail") then
        hooksecurefunc("SendMail", noteFor("SendMail"))
    end
    if hookableGlobal("ClickSendMailItemButton") then
        hooksecurefunc("ClickSendMailItemButton", noteFor("ClickSendMailItemButton"))
    end
    if hookableGlobal("TakeInboxItem") then
        hooksecurefunc("TakeInboxItem", mailNoteFor("TakeInboxItem"))
    end
    if hookableGlobal("TakeInboxMoney") then
        hooksecurefunc("TakeInboxMoney", mailNoteFor("TakeInboxMoney"))
    end
    if hookableGlobal("AutoLootMailItem") then
        hooksecurefunc("AutoLootMailItem", mailNoteFor("AutoLootMailItem"))
    end
    if hookableGlobal("DeleteInboxItem") then
        hooksecurefunc("DeleteInboxItem", mailNoteFor("DeleteInboxItem"))
    end
    if hookableGlobal("CheckInbox") then
        hooksecurefunc("CheckInbox", mailNoteFor("CheckInbox"))
    end
end

local function installMerchantHooks()
    if hookableGlobal("BuyMerchantItem") then
        hooksecurefunc("BuyMerchantItem", noteFor("BuyMerchantItem"))
    end
    if hookableGlobal("SellAllJunkItems") then
        hooksecurefunc("SellAllJunkItems", noteFor("SellAllJunkItems"))
    end
    local merchant = globalValue("C_MerchantFrame")
    if hookableMember(merchant, "SellAllJunkItems") then
        hooksecurefunc(merchant, "SellAllJunkItems", noteFor("C_MerchantFrame.SellAllJunkItems"))
    end
end

local function installContainerHooks()
    if hookableGlobal("UseContainerItem") then
        hooksecurefunc("UseContainerItem", noteFor("UseContainerItem"))
    end
    if hookableGlobal("PickupContainerItem") then
        hooksecurefunc("PickupContainerItem", noteFor("PickupContainerItem"))
    end
    if hookableGlobal("SplitContainerItem") then
        hooksecurefunc("SplitContainerItem", noteFor("SplitContainerItem"))
    end
    local container = globalValue("C_Container")
    if hookableMember(container, "UseContainerItem") then
        hooksecurefunc(container, "UseContainerItem", noteFor("C_Container.UseContainerItem"))
    end
    if hookableMember(container, "PickupContainerItem") then
        hooksecurefunc(container, "PickupContainerItem",
            noteFor("C_Container.PickupContainerItem"))
    end
    if hookableMember(container, "SplitContainerItem") then
        hooksecurefunc(container, "SplitContainerItem",
            noteFor("C_Container.SplitContainerItem"))
    end
end

local function installTradeSkillHooks()
    if hookableGlobal("DoTradeSkill") then
        hooksecurefunc("DoTradeSkill", noteFor("DoTradeSkill"))
    end
    if hookableGlobal("DoCraft") then
        hooksecurefunc("DoCraft", noteFor("DoCraft"))
    end
    if hookableGlobal("CraftRecipe") then
        hooksecurefunc("CraftRecipe", noteFor("CraftRecipe"))
    end
    local trade = globalValue("C_TradeSkillUI")
    if hookableMember(trade, "CraftRecipe") then
        hooksecurefunc(trade, "CraftRecipe", noteFor("C_TradeSkillUI.CraftRecipe"))
    end
    -- The destroy family's modern route (live and Forever).
    if hookableMember(trade, "CraftSalvage") then
        hooksecurefunc(trade, "CraftSalvage", noteFor("C_TradeSkillUI.CraftSalvage"))
    end
end

local function installBankHooks()
    if hookableGlobal("QueryGuildBankTab") then
        hooksecurefunc("QueryGuildBankTab", noteFor("QueryGuildBankTab"))
    end
    if hookableGlobal("PurchaseBankTab") then
        hooksecurefunc("PurchaseBankTab", noteFor("PurchaseBankTab"))
    end
    if hookableGlobal("AutoDepositItemsIntoBank") then
        hooksecurefunc("AutoDepositItemsIntoBank", noteFor("AutoDepositItemsIntoBank"))
    end
end

local INSTALLERS = {
    installLegacyAuctionHooks,
    installModernAuctionHooks,
    installMailHooks,
    installMerchantHooks,
    installContainerHooks,
    installTradeSkillHooks,
    installBankHooks,
}

--- Install every family's hooks, once per session; the recording flag gates them.
local function installHooks()
    if hooksInstalled then return end
    for _, install in ipairs(INSTALLERS) do
        pcall(install)
    end
    hooksInstalled = true
end

-- ── The record ──────────────────────────────────────────────────────────────

--- One of this addon's own accessors as a string, success flag read first (pcall's
--- failure value is also a string).
local function guardedString(self, method, ...)
    local f = self[method]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok or type(value) ~= "string" then return nil end
    return value
end

local function guardedNumber(self, method)
    local f = self[method]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self)
    if not ok or type(value) ~= "number" then return nil end
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

--- The identity block that attributes a transcript to a client, as one string.
local function identityText(self)
    local version, iface = nil, nil
    local info = globalValue("GetBuildInfo")
    if type(info) == "function" then
        local ok, patch, build, _, tocVersion = pcall(info)
        if ok then
            version = patch
            if guardedString(self, "GetGameVersion") == "forever"
                and not isSecret(patch) and type(patch) == "string" and patch:match("^%d+%.%d+%.%d+$")
                and not isSecret(build) and type(build) == "string" and build:match("^%d+$") then
                version = patch .. "." .. build
            end
            iface = tonumber(tocVersion)
        end
    end
    -- With no realm known the data key would carry the realm placeholder.
    local key
    if type(self.KnownRealmKey) == "function" and guardedString(self, "KnownRealmKey") == nil then
        key = BBB.LocaleLabel("STATUS_REALM_UNKNOWN", "realm unknown")
    else
        key = token(guardedString(self, "GetDataKey"))
    end
    return BBB.FormatLabel("RECORD_IDENTITY",
        "v%s · build %s · interface %s · project %s · key %s",
        tostring(BBB.version), token(version), token(iface),
        token(globalValue("WOW_PROJECT_ID")), key)
end

-- Replace the stored record, never append. Rows are stored BY REFERENCE, so later
-- appends land in the persisted record. False where no database could be reached.
local function storeRecord(self, build)
    recordStore = nil
    if type(self.GlobalTable) ~= "function" then return false end
    local ok, section = pcall(self.GlobalTable, self, "record")
    if not ok or type(section) ~= "table" then return false end
    for key in pairs(section) do section[key] = nil end
    section.at = startedAt
    section.build = build
    section.rows = rows
    section.dropped = dropped
    recordStore = section
    return true
end

-- Pack `name=value` cells into lines of at most RECORD_LINE_MAX bytes, the row number
-- leading each. A cell wider than the budget is cut on screen; the stored field keeps
-- its own cap.
local function emitRow(self, index, cells)
    local prefix = "  " .. BBB.FormatLabel("RECORD_ROW", "%d %s", index, "")
    local budget = RECORD_LINE_MAX - #prefix
    if budget < 8 then budget = 8 end
    local line = nil
    for _, cell in ipairs(cells) do
        local text = #cell > budget and safe(cell, budget) or cell
        if line == nil then
            line = text
        elseif #line + #SEPARATOR + #text > budget then
            self:Print("  " .. BBB.FormatLabel("RECORD_ROW", "%d %s", index, line))
            line = text
        else
            line = line .. SEPARATOR .. text
        end
    end
    if line then
        self:Print("  " .. BBB.FormatLabel("RECORD_ROW", "%d %s", index, line))
    end
end

local function rowCells(row)
    local cells = {
        "t=" .. tenths(row.t),
        "call=" .. tostring(row.call),
        "arity=" .. tostring(row.arity),
        "args=" .. tostring(row.args),
        "ret=" .. tostring(row.ret),
    }
    if row.mail then cells[#cells + 1] = "mail=" .. row.mail end
    if row.ev then cells[#cells + 1] = "ev=" .. row.ev end
    if row.evmail then cells[#cells + 1] = "evmail=" .. row.evmail end
    return cells
end

-- ── The three verbs ─────────────────────────────────────────────────────────

local function startRecording(self)
    -- Without the secure post-hook nothing can be recorded: fail VISIBLY and point to
    -- the checklist's fallback.
    if type(globalValue("hooksecurefunc")) ~= "function" then
        self:Print(BBB.LocaleLabel("RECORD_UNSUPPORTED",
            "Unsupported: this client publishes no secure"
            .. " post-hook, so nothing can be recorded."))
        self:Print(BBB.LocaleLabel("RECORD_FALLBACK",
            "Run the checklist's hand-typed /dump macro for this step instead."))
        return
    end
    if recording then
        self:Print(BBB.LocaleLabel("RECORD_ALREADY_ON",
            "Already recording. /bbb record dump prints what has been seen so far."))
        return
    end

    rows = {}
    dropped = 0
    startedAt = guardedNumber(self, "ServerNow")
    startedFrame = frameClock()
    recording = true
    sessionOpened = true

    local build = identityText(self)
    local stored = storeRecord(self, build)
    installHooks()
    -- Arm Probe.lua's one protection listener, read back at dump time.
    if type(self.ArmProtectionListener) == "function" then
        pcall(self.ArmProtectionListener, self)
    end
    armEvents()
    Loot.listen(self)

    self:Print(BBB.LocaleLabel("RECORD_ON",
        "Recording this client's calls. Perform the step, then /bbb record dump."))
    if not stored then
        self:Print(BBB.LocaleLabel("RECORD_NOT_STORED",
            "This client could not store the record, so the dump is the only copy."))
    end
end

local function stopRecording(self)
    recording = false
    disarmEvents()
    self:Print(BBB.LocaleLabel("RECORD_OFF",
        "Recording stopped; /bbb record dump still prints what was seen."))
end

local function dumpRecording(self)
    if not sessionOpened then
        self:Print(BBB.LocaleLabel("RECORD_EMPTY",
            "Nothing recorded yet. /bbb record on, perform the step, then dump."))
        return
    end

    self:Print(BBB.FormatLabel("RECORD_HEADER",
        "Action recorder: %d rows, %d dropped, %s seconds",
        #rows, dropped, tenths(elapsed())))
    self:Print("  " .. identityText(self))
    for index, row in ipairs(rows) do
        emitRow(self, index, rowCells(row))
    end

    -- The refusal channel, read rather than owned, printed either way. FLOORED at this
    -- session's start: the channel spans the login, and a refusal from before `record
    -- on` is not this step's. A FULL record says it cannot tell, rather than claiming
    -- a clean step.
    local refusal, full = nil, false
    if type(self.LastProtectionRefusal) == "function" then
        local ok, seen, saturated = pcall(self.LastProtectionRefusal, self, startedFrame)
        if ok and type(seen) == "table" then refusal = seen end
        if ok and saturated == true then full = true end
    end
    if refusal then
        self:Print("  " .. BBB.FormatLabel("RECORD_REFUSAL",
            "Refused: %s · addon %s · action %s",
            token(refusal.event), token(refusal.addon), token(refusal.action)))
    elseif full then
        self:Print("  " .. BBB.LocaleLabel("RECORD_REFUSAL_UNKNOWN",
            "Refused: unknown. The refusal record is full, so a"
            .. " refusal in this session could not be kept."))
    else
        self:Print("  " .. BBB.LocaleLabel("RECORD_NO_REFUSAL",
            "The game refused nothing in this recording."))
    end

    -- SavedVariables flush only on /reload, logout or quit, so the line says what puts
    -- the record on disk.
    self:Print(recordStore
        and BBB.LocaleLabel("RECORD_STORED",
            "Copy the lines above into the checklist step; /reload or"
            .. " log out also writes them to SavedVariables.")
        or BBB.LocaleLabel("RECORD_NOT_STORED",
            "This client could not store the record, so the dump is the only copy."))
end

-- `/bbb record on|off|dump`. `arg` arrives whitespace-stripped (possibly empty, never
-- nil); anything else prints usage. Never raises (the slash handler is not wrapped).
function BBB:RunActionRecorder(arg)
    if arg == "on" then
        startRecording(self)
    elseif arg == "off" then
        stopRecording(self)
    elseif arg == "dump" then
        dumpRecording(self)
    else
        self:Print(BBB.LocaleLabel("RECORD_USAGE",
            "Usage: /bbb record on · /bbb record off · /bbb record dump"))
    end
end
