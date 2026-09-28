-- Probe.lua — `/bbb probe`, the READ-ONLY client capability probe (story ECW-B1).
--
-- WHAT IT IS FOR. `docs/research/wow-api-capability-matrix-20260825.md` is a
-- hypothesis document: it records what the client API surface SHOULD permit, tagged
-- by evidence class, and nothing in it is runtime fact until a live client says so.
-- Its § A.1 "Phase 0" is the per-flavor gate every later action wave is blocked on,
-- and its § A.2 names four Phase 1 rows a diagnostic can settle without issuing a
-- single server request. This file automates exactly those, so one command replaces
-- forty hand-typed `/dump` lines and the owner's run produces a transcribable record
-- per flavor (`docs/research/probe-results-<flavor>-<yyyymmdd>.md`).
--
-- THE BOUNDARY, AND IT IS THE WHOLE POINT (matrix § B.1, restated as a refusal).
-- This file does not place a bid, buy, post, cancel, send mail, take mail, delete
-- mail, move an item, use an item, cast a spell, craft, sell, vendor, destroy
-- anything, write `AppData.lua`, or call any function the matrix's § 11.3 tags
-- `#hwevent`, `#noscript` or `#protected`. It READS and it REGISTERS; it never
-- writes to the world and it never touches the network.
--
-- That refusal is enforced three ways rather than promised once:
--
--   1. THE NAMES ARE NOT HERE AT ALL. No restricted call is named anywhere in this
--      file — not in the descriptor table, not in a comment — so a reviewer's plain
--      grep for one is the proof, and `test_probe.lua` runs that grep mechanically.
--      The cost is real and accepted: the probe therefore cannot report whether this
--      build EXPORTS a write symbol. That question is answered by the owner's
--      hand-run Phase 2 (matrix § A.3), which has to perform the action anyway, and
--      § 11.3 already tabulates the tags from the documentation.
--   2. ONLY FOUR KINDS EVER CALL ANYTHING. `arity`, `call`, `mailArity` and
--      `mailSample` descriptors are the only ones that reach `resolveCallable`;
--      every other kind resolves a value and type-checks it. `test_probe.lua` pins
--      the callable set against an allowlist of pure getters AND fails a kind
--      classified in neither of its two sets, so a descriptor — or a KIND — added
--      later cannot quietly become an action.
--   3. THE SERVER-REQUEST GETTERS ARE PRESENCE-ONLY. Several reads in the matrix are
--      classified as ACTIONS because they put a request on the wire under a throttle
--      of unknown shape — the browse/search/replicate family (§ B.3), the inbox
--      refresh, the guild-bank tab query. Their PRESENCE is Phase 0 evidence (§ A.1
--      step 0.3 asks for exactly that `type()` check), so they appear here as
--      `function` descriptors, which are never invoked.
--
-- WHY IT SHIPS IN EVERY TOC. The probe is not a collector. It uploads nothing, joins
-- no consent lane, and issues no request, and workflow plans deliver on every flavor
-- (`docs/workflow-plans-design.md` § 5), so capability evidence is needed on every
-- flavor.
--
-- NOT CHUNKED, and that is a deliberate departure from the § B.4 sketch. That sketch
-- proposes the scanner's budget shape — descriptor batching across timer turns — and
-- the scanner needs it because it walks a hundred thousand server-answered rows. This
-- walks a fixed, in-source table of a few dozen pure getters, once, when a player
-- types a command. Splitting it across turns would buy nothing measurable and cost
-- two things that matter here: the result would land after the player has moved on,
-- and the chat block they are transcribing would no longer be contiguous. What the
-- sketch's containment rule buys IS kept, and it is the half that matters — every
-- descriptor runs inside its own `pcall` (`runDescriptor`), so one throwing row costs
-- its own line and nothing else.
--
-- NOT IN THE HELP LIST, deliberately. `/bbb`'s command block is the player-facing
-- surface and every row in it is a command a player has a reason to type; this one
-- answers a wall of API tokens for a bug report or a capability-evidence file. The
-- dispatcher arm in Core.lua is the whole of its wiring.
--
-- THE RECORD IS LOCAL AND RIDES NO CONSENT LANE (matrix § B.6). It describes THE
-- CLIENT'S API SURFACE — no item, no gold, no inventory, no auction, no observation
-- of any market — plus the identity block § A.0.3 requires for the evidence to be
-- attributable at all. Nothing uploads it: there is no lane, and adding one would be
-- a new lane with its own consent, never gated on scan or character consent (ADR 0022
-- D5). It is also deliberately NOT cleared by `ApplyCollectionPolicy`'s market
-- revocation, for the reason `itemNames` is not: a revocation withdraws consent to
-- collect and share MARKET and CHARACTER data, and this record is neither — it is
-- public client-API fact the player asked for by typing a command.

local ADDON_NAME, BBB = ...

-- 5.1 spells it as a global; the fallback is for a host that does not.
local unpack = _G.unpack or table.unpack

-- ── Bounds ──────────────────────────────────────────────────────────────────
--
-- The record is naturally tiny, and it carries an explicit cap anyway (matrix
-- § B.5.3): a SavedVariables file is ONE Lua chunk and every distinct literal in it
-- shares an 18-bit constant table, so a lane with no ceiling is a lane that can one
-- day cost the whole file its ability to COMPILE — taking exports, characters, the
-- realm registry and the name index with it. The prune is the simplest one available:
-- a run REPLACES the previous record rather than appending to it, so the section
-- cannot grow across runs however often the command is typed.
local MAX_RECORD_ROWS = 240
-- Protection refusals observed passively (see the listener below). Bounded for the
-- same reason and pruned by refusing new rows rather than dropping old ones: the
-- FIRST refusal after a probe run is the one a diagnosis wants.
local MAX_BLOCKED_ROWS = 20
-- Any client-answered string reaching a chat line or the record goes through
-- BBB.SafeEcho at this cap: an addon that hooked a getter can answer a megabyte, and
-- SafeEcho also strips the `|` that would otherwise smuggle a UI escape into a line
-- the owner is about to paste into a document.
local MAX_TOKEN_BYTES = 40

-- One rendered chat line's ceiling, in bytes. WoW's chat frame wraps a long line into
-- a wall with no hierarchy — the argument `/bbb pace` and `/bbb status` both make
-- about their own output — and a wrapped wall is exactly what a transcriber cannot
-- read off. Rows are packed up to this and then a new line starts.
local PROBE_LINE_MAX = 150
local SEPARATOR = " · "

local NO_ARGS = { n = 0 }

-- ── Reading the client without trusting it ──────────────────────────────────
--
-- Every read below is pcall'd. `_G` and any namespace table can carry a metatable
-- another addon installed, so even an index can raise, and this file runs from the
-- one slash handler AceConsole does NOT wrap (Core.lua says so five times): a raise
-- here would cost the whole command rather than one row.

-- The two-step every global read in this file goes through. Split into a named
-- upvalue and a `pcall` of it rather than a closure per call: this runs once per
-- descriptor and a closure allocated to protect a table index is a worse trade than
-- the raise it prevents.
local function readGlobal(name)
    return _G[name]
end

-- The value of a global, or nil where reading it raised. `name` is always a
-- literal spelled in this file, never a name taken from data.
--
-- The two nils are indistinguishable BY DESIGN: a global that cannot be read is
-- reported as absent, which is what it is here.
local function globalValue(name)
    local ok, value = pcall(readGlobal, name)
    if not ok then return nil end
    return value
end

--- Index a resolved container. Separate from `readGlobal` because a NAMESPACE can
--- carry its own raising `__index` independently of `_G`'s, and the two failures are
--- reported differently (`no-namespace` against `unreadable`).
local function readMember(container, key)
    return container[key]
end

-- Callability, not truthiness. A truthy non-function passes an `if` and raises at the
-- call, and this addon has a documented source for exactly that value: `AppData.lua`
-- is desktop-written and executes as ordinary addon Lua before anything sandboxes it.
-- The verdict names the type it found instead, which is more useful than "absent".
local function callableVerdict(value)
    if value == nil then return "absent" end
    if type(value) ~= "function" then return type(value) end
    return "function"
end

-- A client-answered value as a stable, transcribable token. Deliberately NOT prose:
-- the owner pastes these into an evidence file and a later reader diffs two runs, so
-- `true`, `absent`, `18` and `nan` have to mean the same thing in every locale. That
-- is also why nothing here is translated — a token is not a sentence.
local function token(value)
    if value == nil then return "absent" end
    local kind = type(value)
    if kind == "boolean" then return value and "true" or "false" end
    if kind == "string" then
        local safe = BBB.SafeEcho and BBB.SafeEcho(value, MAX_TOKEN_BYTES) or value
        if safe == "" then return "empty" end
        return safe
    end
    if kind == "number" then
        -- NaN first: it is the one number that is not equal to itself, so every
        -- comparison below would answer false and `%d` would render garbage.
        if value ~= value then return "nan" end
        if value == math.huge then return "inf" end
        if value == -math.huge then return "-inf" end
        -- `%d` is a C cast on the 5.1-family VMs this runs on, so it is given only
        -- values that fit one. Everything else renders through `%.4g`, which states
        -- an absurd or fractional answer rather than inventing a plausible integer.
        if value == math.floor(value) and value >= -2147483648 and value <= 2147483647 then
            return ("%d"):format(value)
        end
        return ("%.4g"):format(value)
    end
    return kind
end

-- THE ARITY HELPER, and it is structural because both of its traps are (matrix § B.2).
-- `select("#", pcall(f, args))` is wrong twice over: `pcall` prepends its own success
-- boolean, so the 18-return auction row getter reports 19; and passing the descriptor's
-- argument TABLE hands the getter one argument instead of the two it holds.
--
-- The success flag is consumed by the inner function's parameter list and read BEFORE
-- the count, never alongside it: a call that RAISED has no arity at all, and reporting
-- `0` for it would be a fabricated observation. Counting through varargs rather than a
-- table constructor also keeps an embedded `nil` return countable — `#` over a table
-- with holes is undefined, and a getter answering `nil` mid-tuple is precisely the
-- drift this exists to catch.
local function arityTail(ok, ...)
    if not ok then return nil end
    return select("#", ...)
end

-- The number of values `f` returns, or nil where the call raised. `f` is a pure
-- getter from the descriptor table and `args` its positional arguments, carrying
-- an explicit `n`. A nil answer means "it raised", never "it returned nothing".
local function probeArity(f, args)
    return arityTail(pcall(f, unpack(args, 1, args.n)))
end

-- Render one arity observation as a stable token: `n` is the observed return
-- count, `expect` the documented count where a page states one, and `at` the index
-- the observation was made at where that is not fixed.
local function arityToken(n, expect, at)
    local where = at and ("@" .. at) or ""
    if expect and n ~= expect then
        return ("arity=%d%s(want %d)"):format(n, where, expect)
    end
    return ("arity=%d%s"):format(n, where)
end

-- The value form of `probeArity`. `args.n` is recorded in the descriptor rather than
-- derived, because `unpack(args)` stops at the first trailing nil and several of
-- these getters take optional trailing arguments.
--
-- Answers whether the call went through -- nil where it raised -- followed by its
-- first two values.
local function probeCall(f, args)
    local ok, first, second = pcall(f, unpack(args, 1, args.n))
    if not ok then return nil end
    return true, first, second
end

-- ── Reading the mailbox without asking the server for it ────────────────────
--
-- How far the invoice walk below will go: the largest inbox any client holds. The
-- legacy mail frame holds at most 50 mails, the modern engine's (Retail and WoW
-- Forever) up to 100 — `MAX_INBOX_SIZE` in Blizzard's MailFrame.lua on the live and
-- forever branches, the size `Mail.lua`'s `MAIL_MAX_MAILS` ships at. At 50 this row
-- reported `no-invoice(n=50)` for a Forever mailbox whose first invoice sat further
-- down, and the `daysLeft` sample below printed `held=50` for a bigger mailbox. A
-- file-local rather than `MAIL_MAX_MAILS` itself, because a pinned sweep ceiling must
-- not change what a diagnostic reports about the client. And a bound taken from a
-- client answer is shape-checked before it reaches a `for` — the rule `Mail.lua`
-- states: `tonumber` hands `0/0` and `1/0` straight back, and `for i = 1, inf` never
-- ends inside a handler where nothing raises and so nothing reports.
local MAX_INBOX_WALK = 100

-- How many mails this client currently HOLDS, clamped to the walk bound. nil where
-- the getter is absent, raised, or answered a shape no `for` bound may take; zero
-- is a real answer — a shut mailbox and an empty one both report it, and neither
-- is signature drift.
local function inboxCount()
    local f = globalValue("GetInboxNumItems")
    if type(f) ~= "function" then return nil end
    local ok, held = pcall(f)
    if not ok then return nil end
    held = tonumber(held)
    if held == nil or held ~= held or held == math.huge or held < 0
        or held ~= math.floor(held) then
        return nil
    end
    if held > MAX_INBOX_WALK then held = MAX_INBOX_WALK end
    return held
end

-- The first inbox slot that actually carries an auction invoice, or nil.
--
-- `invoiceType` is documented as one of `buyer` / `seller` / `seller_temp_invoice`,
-- or **nil where the mail carries no invoice** — so an ordinary mail in slot 1
-- answers nothing, and a probe that read slot 1 and stopped would report a healthy
-- mailbox as a 12-return tuple that came back short. That is a fabricated drift
-- observation on the exact row the ledger design leans hardest on.
--
-- `f` is the invoice getter and `count` a validated, bounded walk limit; the
-- answer is that slot's index.
local function firstInvoiceIndex(f, count)
    for index = 1, count do
        local ok, invoiceType = pcall(f, index)
        if ok and type(invoiceType) == "string" and invoiceType ~= "" then
            return index
        end
    end
    return nil
end

-- ── The two-sample `daysLeft` reading (spec 06 § 11.6 step 1, open item O5) ─
--
-- The ledger's observation identity freezes a 300 s expiry bucket derived from
-- `GetInboxHeaderInfo`'s return 7, and matrix § 6.1 documents that tuple without a
-- word about the return's RESOLUTION. If it is quantised to whole days a
-- recomputed expiry advances with `now` and crosses a bucket every five minutes; if
-- it is a live float it does not. ONE reading cannot tell those apart. Two readings a
-- minute apart can, so this row anchors the first reading it ever gets and reports
-- every later one against it: the owner types the command, waits, and types it again.
--
-- The anchor is SESSION state and deliberately not stored. It describes the mailbox
-- this client is looking at now, and an anchor that survived a reload would pair two
-- readings taken either side of a mailbox nobody watched. The mail COUNT travels with
-- each sample for the same reason: nothing here can prove slot 1 held the same mail
-- both times, so the row prints the one thing it can check rather than implying more.
local DAYS_LEFT_INDEX = 7
local daysLeftAnchor

-- Value number `index` of a getter's tuple, and whether the call raised.
--
-- Counted through varargs for the reason `arityTail` is: `#` over a table with holes
-- is undefined, and a getter answering `nil` mid-tuple is exactly the drift this file
-- exists to notice. A RAISE is reported separately because it is a different fact
-- from a short tuple: the first is a client refusing the read outright, the second a
-- client whose header is narrower than its documentation — and the arity row printed
-- beside this one already names that width, so this row does not restate it.
--
-- Answers the read value -- nil where the call raised or came back short -- and
-- the RAISED flag, true only where the call itself threw.
local function tailValue(index, ok, ...)
    if not ok then return nil, true end
    if select("#", ...) < index then return nil, false end
    return (select(index, ...)), false
end

-- A `daysLeft` reading, rendered at six decimal places rather than through
-- `token()`.
--
-- The shared token renders a fractional number at four significant figures, which
-- cannot show a change of one part in forty thousand — a minute out of a thirty-day
-- mail — and that change is the ENTIRE question this row exists to answer. Through
-- `token()` a live float and a whole-day quantisation both print `29.5` twice, and
-- the owner pasting two identical numbers into an evidence file would be recording
-- the opposite of what the client did. Absurd magnitudes fall back to the shared
-- token, which states them rather than rendering a wall of digits. `value` is
-- finite by the time this is reached, and the answer is its rendered string.
local function daysToken(value)
    if value >= 1e6 or value <= -1e6 then return token(value) end
    return ("%.6f"):format(value)
end

-- ── The private frame ───────────────────────────────────────────────────────
--
-- UNNAMED, always. `CreateFrame` publishes every NAMED frame as a global, and an
-- addon global left behind is a leak the test runner fails on — but the reason that
-- rule exists is the live client: a named frame is a handle any other addon in the
-- session can take. It is also never the AceEvent frame: AceEvent binds ONE callback
-- per (addon, event), so a bare registration on the shared frame silently REPLACES
-- whatever module already owned that event (Mail.lua and Scanner.lua both carry this
-- warning). Created lazily and reused, so a client that publishes no CreateFrame
-- simply reports the event rows as unreadable.
local probeFrame

--- The probe's own frame, created on first need. nil where this client publishes no
--- `CreateFrame` — every event row then reports `unreadable` rather than costing the
--- command, which is the state `the_run_survives_a_client_that_publishes_no_frames`
--- pins.
local function ensureFrame()
    if probeFrame then return probeFrame end
    -- Through globalValue like every other client read here: this file is reached
    -- from the one slash handler AceConsole does not wrap, and a bare `_G.X` index
    -- under a hostile `__index` raises out of it.
    local create = globalValue("CreateFrame")
    if type(create) ~= "function" then return nil end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    probeFrame = frame
    return probeFrame
end

-- Does this client PUBLISH the event? `Frame:RegisterEvent` raises on an event the
-- client does not know (Patch 8.0.1 made a non-existent event an error rather than a
-- silent no-op), which makes a pcall'd registration a safe existence test — the same
-- property `Mail.lua` and `OwnedAuctions.lua` already rely on when they pcall each
-- registration separately. Unregistered immediately: this is an existence test, not a
-- subscription.
local function eventVerdict(name)
    local frame = ensureFrame()
    if not frame or type(frame.RegisterEvent) ~= "function" then return "unreadable" end
    local ok = pcall(frame.RegisterEvent, frame, name)
    if not ok then return "unknown" end
    pcall(frame.UnregisterEvent, frame, name)
    return "known"
end

-- ── The passive protection listener (matrix § B.2, last row; § C5) ──────────
--
-- `ADDON_ACTION_BLOCKED` and `ADDON_ACTION_FORBIDDEN` are the cheapest evidence there
-- is that a call was refused for a PROTECTION reason rather than a logic one, and the
-- matrix's own mapping of the two to `#hwevent` vs `#protected` is [D?] — read off a
-- search summary rather than a fetched page. The listener settles it, and it stays
-- armed for the session afterwards so any later wave that trips a protection is
-- diagnosed rather than merely broken. It listens; it never acts.
local PROTECTION_EVENTS = {
    "ADDON_ACTION_BLOCKED",
    "ADDON_ACTION_FORBIDDEN",
}

-- The refusals seen this session, bounded by MAX_BLOCKED_ROWS. This table is the one
-- the stored record REFERENCES, so an append here reaches SavedVariables at the next
-- flush without the player re-running anything.
local blocked = {}
local protectionArmed

--- The private frame's OnEvent. Records one refusal and returns; it never acts on
--- one. Attribution belongs to the caller that made the call: a lane reads its own
--- verdict through the pending-action token `BBB:ArmWorkflowAction` holds, and a
--- reader of the record goes through `BBB:LastProtectionRefusal` below.
local function onProtectionEvent(_, event, addon, action)
    -- `at` is the frame clock at the moment the client reported the refusal, and it
    -- is the SECONDARY half of attribution for a confirmation surface: the primary
    -- half is the payload (which addon, which call), and the timestamp is what stops
    -- a refusal from ten minutes ago being read as this click's. Feature-detected
    -- and pcall'd like every other client read here; a client with no GetTime leaves
    -- the field nil, and a nil timestamp degrades attribution to "unknown" rather
    -- than to a guess.
    local at = nil
    local clock = globalValue("GetTime")
    if type(clock) == "function" then
        local ok, value = pcall(clock)
        if ok and type(value) == "number" then at = value end
    end
    local row = {
        event = token(event),
        addon = token(addon),
        action = token(action),
        at = at,
    }
    -- The record keeps EVERY refusal, another addon's included, because "another
    -- addon was blocked here" is evidence that this channel works on this client at
    -- all. The cap refuses NEW rows rather than dropping old ones because the FIRST
    -- refusal after a probe run is the one a diagnosis wants.
    if #blocked < MAX_BLOCKED_ROWS then
        blocked[#blocked + 1] = row
    end
end

-- Arm the listener once per session and report what it could register:
-- `{ [event] = "armed"|"unknown" }`, or nil where this client publishes no frame
-- to listen on.
local function armProtectionListener()
    if protectionArmed then return protectionArmed end
    local frame = ensureFrame()
    if not frame or type(frame.RegisterEvent) ~= "function" then return nil end
    if type(frame.SetScript) == "function" then
        pcall(frame.SetScript, frame, "OnEvent", onProtectionEvent)
    end
    local armed = {}
    for _, name in ipairs(PROTECTION_EVENTS) do
        armed[name] = pcall(frame.RegisterEvent, frame, name) and "armed" or "unknown"
    end
    protectionArmed = armed
    return armed
end

-- Arm the session's ONE protection listener from outside a probe run.
--
-- Published because the refusal channel is not the probe's private business: a
-- confirmation surface has to know whether the client refused ITS call, and a
-- second listener of its own would be a second answer to "whose refusal was that"
-- at an auction house where several addons are active. So there is one listener,
-- armed here, and every consumer reads the rows through the accessor below.
--
-- Idempotent, and it never raises: a client that publishes no frame to listen on
-- answers nil, which is a different fact from a channel that has reported nothing.
-- What it answers is `{ [event] = "armed"|"unknown" }`, or nil.
function BBB:ArmProtectionListener()
    return armProtectionListener()
end

-- The newest refusal the listener recorded, or nil.
--
-- READ-ONLY, over the same capped list `/bbb probe` stores by reference. Two
-- degradations are stated rather than hidden, because both are states a live
-- client reaches:
--
--   * MAX_BLOCKED_ROWS refuses NEW rows once full (the first refusal after a probe
--     run is the one a diagnosis wants), so past the cap this accessor goes blind.
--     The second answer says so, and a caller that reads nil without it would be
--     reporting "nothing was refused" off a record that could no longer say.
--   * a row whose `at` the client could not supply is returned whatever `since`
--     says, because a caller filtering on a timestamp that does not exist would
--     silently see nothing on a client with no GetTime.
--
-- `since` is a frame-clock floor; rows older than it are not returned. The row is
-- `{ event, addon, action, at }` — a copy, never the record.
--
-- The SECOND answer is whether the record is full. It is what lets a caller tell
-- "nothing was refused since `since`" from "a refusal since then had nowhere to
-- go": the two are the same nil in the first answer, and only the first one is
-- evidence that nothing happened.
function BBB:LastProtectionRefusal(since)
    local full = #blocked >= MAX_BLOCKED_ROWS
    local newest = blocked[#blocked]
    if type(newest) ~= "table" then return nil, full end
    local floor = tonumber(since)
    if floor ~= nil and type(newest.at) == "number" and newest.at < floor then
        return nil, full
    end
    return {
        event = newest.event,
        addon = newest.addon,
        action = newest.action,
        at = newest.at,
    }, full
end

-- ── U1: which auction house is this realm actually running? ─────────────────
--
-- The single highest-value answer in Phase 0, and the one the whole matrix branches
-- on: `docs/verification/in-client-retail-20260905.md` § 0.3 says every later L and M
-- step follows this line.
--
-- TWO HALVES, AND ONLY ONE OF THEM IS A READING OF THE CLIENT.
--
-- The VERDICT delegates to `BBB:AuctionGeneration()`, the addon's sole discriminator
-- and the one every auction-house family routes on — the same delegation
-- `Verify.lua` makes, and for its stated reason: a second reading of that question
-- here is a second answer to it. This function used to BE that second reading, and it
-- answered `legacy` for an ABSENT predicate. On Retail, where the legacy auction API
-- went in 8.3.0, that is simply wrong, and it was wrong in the loudest possible
-- place: one probe run printed `auction generation: legacy` in its header while its
-- own `workflow:` cell, which asks the accessor, printed `modern`. Delegating also
-- lets the header carry `unknown`, which it could not print at all — so a client
-- exporting both namespaces or neither now says so instead of reading as legacy.
--
-- The EVIDENCE half stays a direct read of `IsUsingLegacyAuctionClient` and is
-- printed beside the verdict, because "legacy because the client said so" and
-- "legacy because the predicate is missing" are different facts about the realm and
-- the transcribed record has to keep them apart. All four tokens are kept
-- (`answered` / `absent` / `raised` / the type name), plus `nil` for a predicate that
-- answered nothing, so no record that was transcribable before loses information.
local GENERATION_TOKENS = { legacy = true, modern = true, unknown = true }

local function generationVerdict(self)
    local f = globalValue("IsUsingLegacyAuctionClient")
    local evidence
    if type(f) ~= "function" then
        evidence = f == nil and "absent" or type(f)
    else
        local ok, legacy = pcall(f)
        if not ok then
            evidence = "raised"
        elseif legacy == nil then
            evidence = "nil"
        else
            evidence = "answered"
        end
    end
    -- Guarded like every other accessor read in this file: an absent or raising
    -- accessor is a build whose Constants.lua did not load, and `unknown` is the
    -- token the vocabulary already has for "this could not be settled". The
    -- `workflow:` block's own cell reports an unreadable accessor as such.
    local verdict = "unknown"
    if type(self) == "table" and type(self.AuctionGeneration) == "function" then
        local ok, answer = pcall(self.AuctionGeneration, self)
        if ok and GENERATION_TOKENS[answer] then verdict = answer end
    end
    return verdict, evidence
end

-- `select(4, GetBuildInfo())` — Phase 0 step 0.1, which also discharges the
-- release-time interface check this project owes by hand on every flavor and has
-- never performed (`docs/game-versions.md`). Read live rather than off
-- `BBB.INTERFACE`, which is a memo: it re-asks while unset and is cached once the
-- client ANSWERS, so a reading banked seconds ago is still not this instant's. A
-- probe reports what the client answers now. Answers the client's own version
-- string and the TOC interface number.
local function buildInfo()
    -- globalValue, not a bare `_G.GetBuildInfo`: this runs from RunCapabilityProbe
    -- outside any pcall of its own.
    local f = globalValue("GetBuildInfo")
    if type(f) ~= "function" then return nil, nil end
    local ok, version, _, _, iface = pcall(f)
    if not ok then return nil, nil end
    return version, tonumber(iface)
end

-- Forward-declared, and defined below with the other accessor guard it belongs
-- beside. The two-sample row in the descriptor table needs the addon's own server
-- clock, and that table is authored above the guards block — so this is a declaration
-- rather than a second copy of the finite-number check, which is exactly the shape
-- that comes to disagree with the first one it was copied from.
local guardedNumber

-- ── The descriptor table ────────────────────────────────────────────────────
--
-- STATIC, in source, and every name a literal. A probe that resolved names from DATA
-- would be a `_G[<data>]` reachability hazard on a file the desktop writes; the set
-- of names reachable from here is fixed when this file is authored.
--
-- `expect` cites the wiki page it came from, never our own reader. That is the mock
-- harness's own provenance rule applied to this table (`mock_wow.lua` § API
-- provenance): a tuple transcribed from the addon's call sites cannot falsify that
-- call site. Where the documentation states no arity — several legacy trade-skill and
-- merchant getters — the row carries NO expectation rather than a guessed one, and
-- the run records whatever the client answers.
--
-- Kinds:
--   function  — a global, presence + callability. Never invoked.
--   member    — `<namespace>.<name>`, resolved in two steps because indexing an
--               absent namespace RAISES (matrix § A.2 1.10 records that trap).
--               Never invoked.
--   constant  — a global's VALUE.
--   enum      — a static dotted path's value.
--   frame     — presence and `IsShown`, pcall'd; nil is "cannot tell", never "closed".
--   event     — registrability on the private frame.
--   arity     — a pure getter's return count. INVOKED.
--   call      — a pure getter's return value(s). INVOKED.
local PROBES = {
    -- Client identity: the attribution block every experiment record needs
    -- (matrix § A.0.3). Without these the evidence cannot be tied to a client.
    { system = "client", kind = "constant", name = "WOW_PROJECT_ID", global = "WOW_PROJECT_ID" },
    { system = "client", kind = "constant", name = "WOW_PROJECT_MAINLINE",
        global = "WOW_PROJECT_MAINLINE" },
    { system = "client", kind = "function", name = "GetBuildInfo", global = "GetBuildInfo" },
    { system = "client", kind = "function", name = "GetCurrentRegion", global = "GetCurrentRegion" },
    { system = "client", kind = "function", name = "InCombatLockdown", global = "InCombatLockdown" },
    -- The API a third-party addon uses to take an event away from every other addon
    -- in the session — the hazard Scanner.lua owns a private frame to survive.
    { system = "client", kind = "function", name = "GetFramesRegisteredForEvent",
        global = "GetFramesRegisteredForEvent" },

    -- Auction house. Both generations are read, because the binary exports both on
    -- every Classic build and symbol presence is exactly what cannot answer U1.
    { system = "auction", kind = "function", name = "IsUsingLegacyAuctionClient",
        global = "IsUsingLegacyAuctionClient" },
    { system = "auction", kind = "function", name = "QueryAuctionItems", global = "QueryAuctionItems" },
    { system = "auction", kind = "function", name = "CanSendAuctionQuery", global = "CanSendAuctionQuery" },
    { system = "auction", kind = "function", name = "GetNumAuctionItems", global = "GetNumAuctionItems" },
    { system = "auction", kind = "function", name = "GetAuctionItemInfo", global = "GetAuctionItemInfo" },
    { system = "auction", kind = "function", name = "GetAuctionItemLink", global = "GetAuctionItemLink" },
    { system = "auction", kind = "function", name = "GetAuctionItemTimeLeft",
        global = "GetAuctionItemTimeLeft" },
    { system = "auction", kind = "function", name = "GetOwnerAuctionItems", global = "GetOwnerAuctionItems" },
    -- Presence only. Every one of these puts a request on the wire, so the probe
    -- reports that the build exports it and never issues it (matrix § B.3).
    { system = "auction", kind = "member", name = "C_AuctionHouse.SendBrowseQuery",
        ns = "C_AuctionHouse", member = "SendBrowseQuery" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.SendSearchQuery",
        ns = "C_AuctionHouse", member = "SendSearchQuery" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.ReplicateItems",
        ns = "C_AuctionHouse", member = "ReplicateItems" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.QueryOwnedAuctions",
        ns = "C_AuctionHouse", member = "QueryOwnedAuctions" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.GetOwnedAuctions",
        ns = "C_AuctionHouse", member = "GetOwnedAuctions" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.GetNumOwnedAuctions",
        ns = "C_AuctionHouse", member = "GetNumOwnedAuctions" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.HasFullOwnedAuctionResults",
        ns = "C_AuctionHouse", member = "HasFullOwnedAuctionResults" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.GetItemCommodityStatus",
        ns = "C_AuctionHouse", member = "GetItemCommodityStatus" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.IsThrottledMessageSystemReady",
        ns = "C_AuctionHouse", member = "IsThrottledMessageSystemReady" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.GetQuoteDurationRemaining",
        ns = "C_AuctionHouse", member = "GetQuoteDurationRemaining" },
    -- The client telling you whether the copper digit is meaningful on this realm.
    -- The plan compiler rounds to silver before emitting, so this is the signal that
    -- says whether it has to (matrix § 3.2).
    { system = "auction", kind = "member", name = "C_AuctionHouse.SupportsCopperValues",
        ns = "C_AuctionHouse", member = "SupportsCopperValues" },
    { system = "auction", kind = "constant", name = "NUM_AUCTION_ITEMS_PER_PAGE",
        global = "NUM_AUCTION_ITEMS_PER_PAGE" },
    -- Phase 0 step 0.4: which auction UI actually loaded.
    { system = "auction", kind = "frame", name = "AuctionFrame", global = "AuctionFrame" },
    { system = "auction", kind = "frame", name = "AuctionHouseFrame", global = "AuctionHouseFrame" },
    -- Phase 0 step 0.5: the live throttle surface, both generations. Pure reads —
    -- CanSendAuctionQuery reports the query THROTTLE and issues nothing.
    { system = "auction", kind = "call", name = "CanSendAuctionQuery()",
        global = "CanSendAuctionQuery", args = NO_ARGS, pair = true },
    { system = "auction", kind = "call", name = "C_AuctionHouse.IsThrottledMessageSystemReady()",
        ns = "C_AuctionHouse", member = "IsThrottledMessageSystemReady", args = NO_ARGS },
    -- Phase 1 rows 1.1/1.6 arity class: signature drift detection on the tuples this
    -- addon already destructures.
    -- The citation is `API_GetAuctionItemInfo`'s RELATED-FUNCTIONS list rather than a
    -- page of its own, and it is spelled that way on purpose. `API_GetNumAuctionItems`
    -- is not among the pages § 0.5 records as read, so citing it would claim a source
    -- nobody in this repo has opened — the one thing the provenance rule forbids. The
    -- `numBatch, numTotal` pair is what the matrix's § 1.1 result-read row states, off
    -- the page named here.
    { system = "auction", kind = "arity", name = "GetNumAuctionItems(owner)",
        global = "GetNumAuctionItems", args = { "owner", n = 1 },
        expect = 2, source = "API_GetAuctionItemInfo related list (matrix § 1.1)" },
    { system = "auction", kind = "arity", name = "GetAuctionItemInfo(list,1)",
        global = "GetAuctionItemInfo", args = { "list", 1, n = 2 },
        expect = 18, source = "API_GetAuctionItemInfo" },
    { system = "auction", kind = "event", name = "AUCTION_ITEM_LIST_UPDATE" },
    { system = "auction", kind = "event", name = "AUCTION_OWNED_LIST_UPDATE" },
    { system = "auction", kind = "event", name = "OWNED_AUCTIONS_UPDATED" },
    { system = "auction", kind = "event", name = "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" },
    { system = "auction", kind = "event", name = "AUCTION_HOUSE_AUCTION_CREATED" },
    -- Blizzard's one-L American spelling. A registration on a name the client does
    -- not publish RAISES, so this row is the cheapest possible confirmation of the
    -- spelling OwnedAuctions.lua already flags as worth confirming in game.
    { system = "auction", kind = "event", name = "AUCTION_CANCELED" },
    { system = "auction", kind = "event", name = "AUCTION_HOUSE_SCRIPT_DEPRECATED" },
    { system = "auction", kind = "event", name = "COMMODITY_PRICE_UPDATED" },
    { system = "auction", kind = "event", name = "ITEM_SEARCH_RESULTS_UPDATED" },
    -- ES-AUC-14: the deposit and the cancel cost, both generations. The in-client
    -- checklist's auctioning rows (spec 03 § 11.5 A1, A3, A4) asked for these as
    -- hand-typed `/dump`s, which is a row that asks the owner to read Lua at an
    -- auctioneer with real money moving. All four are pure calculations over state
    -- the client already holds — none of them puts a request on the wire.
    { system = "auction", kind = "function", name = "CalculateAuctionDeposit",
        global = "CalculateAuctionDeposit" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.CalculateItemDeposit",
        ns = "C_AuctionHouse", member = "CalculateItemDeposit" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.CalculateCommodityDeposit",
        ns = "C_AuctionHouse", member = "CalculateCommodityDeposit" },
    -- Non-zero exactly when the auction has a bid, which is the whole of row A4.
    { system = "auction", kind = "member", name = "C_AuctionHouse.GetCancelCost",
        ns = "C_AuctionHouse", member = "GetCancelCost" },
    -- MEASURED, and deliberately carrying neither `expect` nor `source`. The matrix
    -- records the legacy deposit call as "not read from any page I fetched" — [H] on
    -- its arity AND on its quantity scope — so an expected count here would be a
    -- number nobody has a source for and a citation would claim a page nobody in
    -- this repo has opened. The row reports what it measured and asserts nothing,
    -- which is exactly the reading row A1 converts.
    { system = "auction", kind = "arity", name = "CalculateAuctionDeposit(1)",
        global = "CalculateAuctionDeposit", args = { 1, n = 1 } },
    -- The legacy batch-post sequence, row A2. Whether this client publishes the three
    -- at all is the answer that arms or leaves `BBB.AH_POST_MULTISELL_ENABLED`, and a
    -- pcall'd registration answers it without posting anything.
    { system = "auction", kind = "event", name = "AUCTION_MULTISELL_START" },
    { system = "auction", kind = "event", name = "AUCTION_MULTISELL_UPDATE" },
    { system = "auction", kind = "event", name = "AUCTION_MULTISELL_FAILURE" },
    -- The neutral-house discriminator's two readings. `Scanner.lua`'s
    -- `readAuctionHouseKind` stands the legacy lane down at Booty Bay, Gadgetzan and
    -- Everlook on exactly these, and no live client has confirmed either: the open
    -- house's deposit rate (5 at a faction house, 25 at a neutral one — the values
    -- community auction addons branch on; runtime dumps of Era 1.15.9 and Anniversary
    -- 2.5.6 export the getter, Retail does not), and the auctioneer's own faction,
    -- which a goblin is expected to answer with nil. Both are pure local reads —
    -- nothing goes on the wire — so a run at each kind of auctioneer converts them.
    -- The rate carries a presence row as well because its call row prints `absent`
    -- both for a missing getter and for one that answered nothing. Away from an
    -- auctioneer there is no `npc` unit and the faction reads nil too; the
    -- `AuctionFrame` row says whether a house was open.
    { system = "auction", kind = "function", name = "GetAuctionHouseDepositRate",
        global = "GetAuctionHouseDepositRate" },
    { system = "auction", kind = "call", name = "GetAuctionHouseDepositRate()",
        global = "GetAuctionHouseDepositRate", args = NO_ARGS },
    { system = "auction", kind = "call", name = "UnitFactionGroup(npc)",
        global = "UnitFactionGroup", args = { "npc", n = 1 } },

    -- Mail. `GetInboxInvoiceInfo` is the ledger's backbone and the only operation in
    -- the matrix badged present on EVERY flavor with a stable ancient signature, so
    -- its arity is the single most valuable mail row here.
    { system = "mail", kind = "function", name = "GetInboxNumItems", global = "GetInboxNumItems" },
    { system = "mail", kind = "function", name = "GetInboxHeaderInfo", global = "GetInboxHeaderInfo" },
    { system = "mail", kind = "function", name = "GetInboxInvoiceInfo", global = "GetInboxInvoiceInfo" },
    { system = "mail", kind = "function", name = "GetInboxItemLink", global = "GetInboxItemLink" },
    { system = "mail", kind = "constant", name = "ATTACHMENTS_MAX_SEND", global = "ATTACHMENTS_MAX_SEND" },
    { system = "mail", kind = "frame", name = "MailFrame", global = "MailFrame" },
    { system = "mail", kind = "arity", name = "GetInboxNumItems()",
        global = "GetInboxNumItems", args = NO_ARGS, expect = 2, source = "API_GetInboxNumItems" },
    -- MAILBOX-AWARE, both of them, and the invoice row is why. Inbox data exists only
    -- while the mailbox frame is open, so a fixed `(1)` probe run anywhere else
    -- observes an empty tuple and reports it as the 15- and 12-return signatures
    -- having drifted. Worse for the invoice: `invoiceType` is documented nil where the
    -- mail carries no invoice, so an OPEN mailbox whose first mail is an ordinary one
    -- reads as drift too. Both states get their own verdict, and the invoice row walks
    -- to the first slot that actually carries one and names the index it used.
    -- FIFTEEN, not the wiki's thirteen: Blizzard's own MailFrame.lua destructures
    -- `..., isGM, firstItemQuantity, firstItemID` on Classic (`firstItemLink` last
    -- on live and Forever), so thirteen reported every client as drifted.
    { system = "mail", kind = "mailArity", name = "GetInboxHeaderInfo(1)",
        global = "GetInboxHeaderInfo",
        expect = 15,
        source = "API_GetInboxHeaderInfo; the width is MailFrame.lua InboxFrame_Update's" },
    { system = "mail", kind = "mailArity", name = "GetInboxInvoiceInfo(first)",
        global = "GetInboxInvoiceInfo", invoice = true,
        expect = 12, source = "API_GetInboxInvoiceInfo" },
    { system = "mail", kind = "event", name = "MAIL_SHOW" },
    { system = "mail", kind = "event", name = "MAIL_INBOX_UPDATE" },
    { system = "mail", kind = "event", name = "MAIL_SEND_SUCCESS" },
    { system = "mail", kind = "event", name = "MAIL_FAILED" },

    -- Bank and containers. Retail 12.0.7 REMOVED the legacy constants, so a client
    -- still publishing them is a Classic client — and on Mainline `-1` is the keyring
    -- rather than the bank, which is why a naive bank walk there reads Warband stock.
    { system = "bank", kind = "constant", name = "BANK_CONTAINER", global = "BANK_CONTAINER" },
    { system = "bank", kind = "constant", name = "NUM_BANKBAGSLOTS", global = "NUM_BANKBAGSLOTS" },
    { system = "bank", kind = "constant", name = "NUM_BAG_SLOTS", global = "NUM_BAG_SLOTS" },
    { system = "bank", kind = "constant", name = "NUM_REAGENTBAG_SLOTS", global = "NUM_REAGENTBAG_SLOTS" },
    { system = "bank", kind = "enum", name = "Enum.BagIndex.Keyring",
        path = { "Enum", "BagIndex", "Keyring" } },
    { system = "bank", kind = "enum", name = "Enum.BagIndex.AccountBankTab_1",
        path = { "Enum", "BagIndex", "AccountBankTab_1" } },
    { system = "bank", kind = "enum", name = "Enum.BankType", path = { "Enum", "BankType" } },
    { system = "bank", kind = "member", name = "C_Bank.CanUseBank", ns = "C_Bank", member = "CanUseBank" },
    { system = "bank", kind = "member", name = "C_Bank.FetchPurchasedBankTabIDs",
        ns = "C_Bank", member = "FetchPurchasedBankTabIDs" },
    { system = "bank", kind = "member", name = "C_Container.GetContainerNumSlots",
        ns = "C_Container", member = "GetContainerNumSlots" },
    { system = "bank", kind = "member", name = "C_Container.GetContainerItemInfo",
        ns = "C_Container", member = "GetContainerItemInfo" },
    -- The pre-10.0 positional global, which is the fallback Inventory.lua and Bags.lua
    -- both carry: whether a client offers it is a per-flavor fact worth recording.
    { system = "bank", kind = "function", name = "GetContainerNumSlots", global = "GetContainerNumSlots" },
    { system = "bank", kind = "arity", name = "C_Container.GetContainerNumSlots(0)",
        ns = "C_Container", member = "GetContainerNumSlots", args = { 0, n = 1 },
        expect = 1, source = "API_C_Container.GetContainerNumSlots" },
    { system = "bank", kind = "frame", name = "BankFrame", global = "BankFrame" },
    { system = "bank", kind = "event", name = "BANKFRAME_OPENED" },
    { system = "bank", kind = "event", name = "BANK_TABS_CHANGED" },

    -- Guild bank. The tab-query gating is [H] and stays hand-run: that call is a
    -- server request with a throttle of unknown shape and the matrix classifies it as
    -- an ACTION, so it is neither called nor named here. The read half is safe, and
    -- reading a tab BEFORE any query is exactly what settles the gating question.
    { system = "guildbank", kind = "function", name = "GetGuildBankItemInfo",
        global = "GetGuildBankItemInfo" },
    { system = "guildbank", kind = "function", name = "GetGuildBankItemLink",
        global = "GetGuildBankItemLink" },
    { system = "guildbank", kind = "function", name = "GetGuildBankWithdrawMoney",
        global = "GetGuildBankWithdrawMoney" },
    { system = "guildbank", kind = "member", name = "C_GuildBank.IsGuildBankEnabled",
        ns = "C_GuildBank", member = "IsGuildBankEnabled" },
    { system = "guildbank", kind = "arity", name = "GetGuildBankItemInfo(1,1)",
        global = "GetGuildBankItemInfo", args = { 1, 1, n = 2 },
        expect = 5, source = "API_GetGuildBankItemInfo" },
    { system = "guildbank", kind = "frame", name = "GuildBankFrame", global = "GuildBankFrame" },
    { system = "guildbank", kind = "event", name = "GUILDBANKBAGSLOTS_CHANGED" },

    -- Crafting. Whether MoP Classic exports C_TradeSkillUI is open item C7, and the
    -- namespace rows answer it automatically. The legacy enchanting-side Craft API is
    -- [H] outright — its wiki page 404'd — so its presence rows are the first real
    -- evidence either way.
    { system = "craft", kind = "member", name = "C_TradeSkillUI.GetAllRecipeIDs",
        ns = "C_TradeSkillUI", member = "GetAllRecipeIDs" },
    { system = "craft", kind = "member", name = "C_TradeSkillUI.GetRecipeInfo",
        ns = "C_TradeSkillUI", member = "GetRecipeInfo" },
    { system = "craft", kind = "member", name = "C_TradeSkillUI.IsTradeSkillReady",
        ns = "C_TradeSkillUI", member = "IsTradeSkillReady" },
    -- The reads CraftSchematics.lua's `BBB:CraftOpenLine` names the open window
    -- with, one row each, so a transcript says which of them this client answers.
    -- The modern pair is the documented `ProfessionInfo` read; the
    -- `C_TradeSkillUI.GetTradeSkillLine` this block used to probe exists on no
    -- client, so its row could only ever have read "absent".
    { system = "craft", kind = "member", name = "C_TradeSkillUI.GetChildProfessionInfo",
        ns = "C_TradeSkillUI", member = "GetChildProfessionInfo" },
    { system = "craft", kind = "member", name = "C_TradeSkillUI.GetBaseProfessionInfo",
        ns = "C_TradeSkillUI", member = "GetBaseProfessionInfo" },
    { system = "craft", kind = "function", name = "GetTradeSkillLine", global = "GetTradeSkillLine" },
    { system = "craft", kind = "function", name = "GetCraftDisplaySkillLine",
        global = "GetCraftDisplaySkillLine" },
    { system = "craft", kind = "function", name = "GetNumTradeSkills", global = "GetNumTradeSkills" },
    { system = "craft", kind = "function", name = "GetTradeSkillInfo", global = "GetTradeSkillInfo" },
    { system = "craft", kind = "function", name = "GetNumCrafts", global = "GetNumCrafts" },
    { system = "craft", kind = "function", name = "GetCraftInfo", global = "GetCraftInfo" },
    -- No `expect` on either: the wiki references these getters without stating their
    -- return tuples, and a cited expectation this file invented would be exactly the
    -- fabricated evidence the provenance rule exists to prevent.
    { system = "craft", kind = "arity", name = "GetTradeSkillInfo(1)",
        global = "GetTradeSkillInfo", args = { 1, n = 1 } },
    { system = "craft", kind = "arity", name = "GetCraftInfo(1)",
        global = "GetCraftInfo", args = { 1, n = 1 } },
    { system = "craft", kind = "frame", name = "TradeSkillFrame", global = "TradeSkillFrame" },
    { system = "craft", kind = "frame", name = "CraftFrame", global = "CraftFrame" },
    -- The events a craft can be OBSERVED on, and the checklist step that reads them
    -- is the one that decides whether a completion can be observed at all here or
    -- whether the lane has to fall back to a flat timeout. Split three ways on
    -- purpose: the list events say the panel answered, the open/close pair bounds a
    -- sweep, and the cast family is the completion signal — a craft is a spell cast,
    -- and that family is the most broadly available report of one. Registration is
    -- pcall'd per name (`eventVerdict`), so a client that publishes none of them
    -- costs its own rows and nothing else.
    { system = "craft", kind = "event", name = "TRADE_SKILL_LIST_UPDATE" },
    { system = "craft", kind = "event", name = "TRADE_SKILL_UPDATE" },
    { system = "craft", kind = "event", name = "TRADE_SKILL_SHOW" },
    { system = "craft", kind = "event", name = "TRADE_SKILL_CLOSE" },
    { system = "craft", kind = "event", name = "CRAFT_SHOW" },
    { system = "craft", kind = "event", name = "CRAFT_UPDATE" },
    { system = "craft", kind = "event", name = "CRAFT_CLOSE" },
    { system = "craft", kind = "event", name = "SKILL_LINES_CHANGED" },
    { system = "craft", kind = "event", name = "UPDATE_TRADESKILL_CAST_STOPPED" },
    { system = "craft", kind = "event", name = "UPDATE_TRADESKILL_RECAST" },
    { system = "craft", kind = "event", name = "UNIT_SPELLCAST_SUCCEEDED" },
    { system = "craft", kind = "event", name = "UNIT_SPELLCAST_INTERRUPTED" },
    { system = "craft", kind = "event", name = "UNIT_SPELLCAST_FAILED" },

    -- Vendor. The bulk junk sale is the one documented exception to "addons cannot
    -- sell", and it is Retail-shaped [D?] — a per-flavor presence row settles it.
    { system = "vendor", kind = "function", name = "GetMerchantNumItems", global = "GetMerchantNumItems" },
    { system = "vendor", kind = "function", name = "GetMerchantItemInfo", global = "GetMerchantItemInfo" },
    { system = "vendor", kind = "function", name = "GetMerchantItemMaxStack",
        global = "GetMerchantItemMaxStack" },
    { system = "vendor", kind = "function", name = "GetNumBuybackItems", global = "GetNumBuybackItems" },
    -- The vendor history's readings (VendorHistory.lua): the buyback list it diffs to
    -- see what a sale was and what came back, and the merchant's own item links it
    -- keeps sell prices from. Each is feature-detected there; these rows record which
    -- of them a client publishes.
    { system = "vendor", kind = "function", name = "GetBuybackItemInfo", global = "GetBuybackItemInfo" },
    { system = "vendor", kind = "member", name = "C_MerchantFrame.GetBuybackItemID",
        ns = "C_MerchantFrame", member = "GetBuybackItemID" },
    { system = "vendor", kind = "function", name = "GetMerchantItemLink", global = "GetMerchantItemLink" },
    { system = "vendor", kind = "member", name = "C_MerchantFrame.GetNumJunkItems",
        ns = "C_MerchantFrame", member = "GetNumJunkItems" },
    { system = "vendor", kind = "member", name = "C_MerchantFrame.IsSellAllJunkEnabled",
        ns = "C_MerchantFrame", member = "IsSellAllJunkEnabled" },
    { system = "vendor", kind = "member", name = "C_MerchantFrame.GetItemInfo",
        ns = "C_MerchantFrame", member = "GetItemInfo" },
    { system = "vendor", kind = "member", name = "C_MerchantFrame.IsMerchantItemRefundable",
        ns = "C_MerchantFrame", member = "IsMerchantItemRefundable" },
    { system = "vendor", kind = "arity", name = "GetMerchantNumItems()",
        global = "GetMerchantNumItems", args = NO_ARGS },
    { system = "vendor", kind = "arity", name = "GetMerchantItemInfo(1)",
        global = "GetMerchantItemInfo", args = { 1, n = 1 },
        expect = 10, source = "API_GetMerchantItemInfo" },
    { system = "vendor", kind = "frame", name = "MerchantFrame", global = "MerchantFrame" },
    { system = "vendor", kind = "event", name = "MERCHANT_SHOW" },
    { system = "vendor", kind = "event", name = "MERCHANT_UPDATE" },
    { system = "vendor", kind = "event", name = "MERCHANT_CLOSED" },

    -- ── The five RESOLVED read-outs the in-client checklist depends on ──────
    --
    -- Every other row above reports what the CLIENT publishes. These five report
    -- what THIS ADDON resolved out of it, and the difference is the whole reason
    -- they exist: the checklist's remaining questions are not "does the symbol
    -- exist" — the rows above answer that — but "which of the three sources
    -- actually answered, and what did it say". A checklist step that could only see
    -- symbol presence would convert nothing.
    --
    -- They reach no client function at all: the `readout` handler calls one of this
    -- addon's OWN published accessors, so the invoking-kind allowlist and the
    -- restricted-call grep are untouched by construction.
    { system = "workflow", kind = "readout", name = "BBB:AuctionGeneration()",
        method = "auctionGeneration" },
    { system = "workflow", kind = "readout", name = "resolvedAuctionDurations",
        method = "auctionDurations" },
    { system = "workflow", kind = "readout", name = "attachmentsMaxSend",
        method = "attachmentsMaxSend" },
    { system = "workflow", kind = "readout", name = "supportsCopperValues",
        method = "supportsCopperValues" },
    { system = "workflow", kind = "readout", name = "professionsObserved",
        method = "professions" },
    -- ES-AUC-14's three, on the same line as the other resolved read-outs rather than
    -- in a system of their own: they answer what THIS ADDON resolved, which is the
    -- block's whole definition, and a tenth system name would be a tenth thing for a
    -- transcriber to find in a wrapped chat frame.
    { system = "workflow", kind = "readout", name = "auctionPriceGrain",
        method = "auctionPriceGrain" },
    { system = "workflow", kind = "readout", name = "auctionPostState",
        method = "auctionPostState" },
    { system = "workflow", kind = "readout", name = "auctionCancelState",
        method = "auctionCancelState" },

    -- ── The ledger block (spec 06 § 10 and § 11.6 step 1; ES-LED-28) ────────
    --
    -- Its own system rather than four more mail and client rows, because the
    -- checklist step that converts it is ONE paste and a transcriber reading a
    -- wrapped chat frame should not have to gather it from four places. Every row
    -- here is a question the domain BRANCHES on rather than an inventory entry:
    -- without `GetServerTime` an observation cannot be keyed at all and no ledger
    -- row is minted (§ 5.5 property 3); without `date()` the Ledger list's Date
    -- column degrades from an absolute stamp to a relative age (§ 6.10);
    -- `Frame:CreateLine` is open item O3, the gold graph's optional line overlay;
    -- and `GetCursorPosition` decides whether that graph has a hover read-out.
    --
    -- Three globals read for PRESENCE and one frame method read off this file's own
    -- private frame. None of the four is invoked.
    { system = "ledger", kind = "function", name = "GetServerTime", global = "GetServerTime" },
    { system = "ledger", kind = "function", name = "date", global = "date" },
    { system = "ledger", kind = "function", name = "GetCursorPosition",
        global = "GetCursorPosition" },
    { system = "ledger", kind = "widget", name = "Frame:CreateLine", widget = "CreateLine" },
    -- INVOKED, and the only row in this block that is. Two readings of return 7 a
    -- minute apart are what convert open item O5, and no presence row can produce
    -- them. `GetInboxHeaderInfo` is a pure getter that already carries an arity row
    -- of its own and already sits on `test_probe.lua`'s invoking allowlist.
    { system = "ledger", kind = "mailSample", name = "GetInboxHeaderInfo(1).daysLeft",
        global = "GetInboxHeaderInfo", index = DAYS_LEFT_INDEX,
        source = "API_GetInboxHeaderInfo return 7 (matrix § 6.1)" },
    -- What the invoice pass has already SEEN this session, read from the one accessor
    -- that owns those counters. A read-out rather than a client row for the same
    -- reason the five above it are: the reading behind it was made by `Mail.lua`, in
    -- the file that owns the question, and a second reading here is how a footer and
    -- a probe come to report two different fault counts for one mailbox.
    { system = "ledger", kind = "readout", name = "ledgerInvoiceState",
        method = "ledgerInvoice" },
}

-- The ONE path that reaches a client function with the intent of calling it. Both of
-- its callers are named in this file's header; nothing else resolves a callable.
local function resolveCallable(descriptor)
    if descriptor.ns then
        local ns = globalValue(descriptor.ns)
        if type(ns) ~= "table" then return nil end
        local ok, value = pcall(readMember, ns, descriptor.member)
        if not ok then return nil end
        return value
    end
    return globalValue(descriptor.global)
end

-- ── The RESOLVED read-outs (ES-WIRE-24) ────────────────────────────────────
--
-- Five readers over THIS ADDON's own published accessors. None of them names or
-- reaches a client function: whatever client reading stands behind an answer was
-- made by the accessor, in the file that owns that question, which is exactly the
-- point — a second reading of "which auction house is this" living here is how two
-- surfaces come to disagree about one realm.
--
-- Each answers ONE transcribable token and each is guarded whole: an absent
-- accessor is a build whose file did not load, and it reports `absent` rather than
-- costing the run.
local function guardedAccessor(self, method)
    local fn = self[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, self)
    if not ok then return nil end
    return value
end

local READOUTS = {
    -- U1's verdict as the ADDON resolved it, beside the evidence that decided it.
    -- The `auction` system above already reports the predicate's own presence; this
    -- is the answer the action choke will act on, which is the fact a checklist step
    -- converts.
    auctionGeneration = function(self)
        local generation = guardedAccessor(self, "AuctionGeneration")
        local _, evidence = generationVerdict(self)
        if type(generation) ~= "string" then return "unreadable(" .. evidence .. ")" end
        return generation .. "(" .. evidence .. ")"
    end,
    -- The RESOLVED posting durations, in hours, as the choke's own three-rung ladder
    -- answers them right now. The documented tables disagree (2/8/24 against
    -- 12/24/48), so which numbers this client actually yields is the open question
    -- and a symbol-presence row could never answer it.
    auctionDurations = function(self)
        local fn = self.WorkflowActionDurationHours
        if type(fn) ~= "function" then return "absent" end
        local cells = {}
        for _, code in ipairs({ "short", "medium", "long" }) do
            local ok, hours = pcall(fn, self, code)
            cells[#cells + 1] = code:sub(1, 1) .. "=" .. token(ok and hours or nil)
        end
        return table.concat(cells, "/")
    end,
    -- The mail attachment ceiling the send lane stages against. A CONSTANT on the
    -- client, so the value is the evidence: a client that publishes none makes every
    -- multi-item mail a guess.
    attachmentsMaxSend = function()
        return token(globalValue("ATTACHMENTS_MAX_SEND"))
    end,
    -- Whether the copper digit is meaningful on this realm, BESIDE the generation
    -- that decided which lane asked. The two travel together because the predicate
    -- is a modern-namespace member: "absent" on a legacy client is a statement about
    -- the client, and on a modern one it is a statement about the realm.
    supportsCopperValues = function(self)
        local generation = guardedAccessor(self, "AuctionGeneration")
        local ns = globalValue("C_AuctionHouse")
        if type(ns) ~= "table" then
            return "no-namespace(" .. token(generation) .. ")"
        end
        local ok, fn = pcall(readMember, ns, "SupportsCopperValues")
        if not ok or type(fn) ~= "function" then
            return "absent(" .. token(generation) .. ")"
        end
        local answered, supports = pcall(fn)
        if not answered then return "raised(" .. token(generation) .. ")" end
        return token(supports) .. "(" .. token(generation) .. ")"
    end,
    -- The per-line professions observation state: how many skill lines this
    -- character HAS against how many have actually been observed. That gap is the
    -- one the site renders as "open your profession windows to finish this
    -- character", and it is the reason the capture writes an unopened line with a
    -- null stamp rather than an empty recipe set.
    professions = function(self)
        local state = guardedAccessor(self, "ProfessionsState")
        if type(state) ~= "table" then return "absent" end
        return ("lines=%s/known=%s/observed=%s/recipes=%s/consent=%s"):format(
            token(state.lines), token(state.linesKnown), token(state.observed),
            token(state.recipes), token(state.consent))
    end,
    -- The invoice pass's own verdict and its six session counters, from `Mail.lua`'s
    -- published accessor — the addon's SOLE invoice observer, so this is the only
    -- place those counts exist and the Ledger footer reads the same one.
    --
    -- `api` and the counters travel together because a fault count with no reader
    -- verdict beside it cannot be read: `arityFaults:0` under `api:absent` means
    -- nothing was ever asked, and under `api:present` it means every mail answered
    -- its documented twelve. And `unread` is NOT `absent` — the first says no sweep
    -- has looked at a mailbox yet, the second that this client publishes no invoice
    -- getter at all, and § 11.6 step 1 asks a different follow-up question in each
    -- case. Short keys, because the six ride one chat line the owner transcribes:
    -- `arityFaults` is `ledgerInvoiceArityFaults`, `tempSeen` the temporary invoices
    -- counted but never booked, `noClock` the observations no `GetServerTime` could
    -- key, `returns` the expiry returns still unreconciled.
    -- ── The auctioning three (ES-AUC-14; spec 03 § 11.5) ───────────────────
    --
    -- Every one of them is COUNTS, VERDICTS and one UNIT, and never an amount. The
    -- post and cancel lanes both hold money — a listing's buyout, a forfeited
    -- deposit, a cancel cost — and the probe's record is client-API fact that rides
    -- no consent lane and survives a market revocation precisely because it carries
    -- none of that. The money the checklist rows need is already on screen: the
    -- Auctioning queue renders the focused row's deposit and the Cancel scan bar
    -- renders the cost sentence, both under § 4.2's attribution rules.

    -- A0's money unit. A GRAIN is the smallest price step this client accepts,
    -- beside the fact that decided it — the half of AUC-D8 no symbol row can answer,
    -- because `SupportsCopperValues` is absent by construction on a legacy house and
    -- reading that absence as "floor everything" would floor every price on three of
    -- four flavors.
    auctionPriceGrain = function(self)
        local fn = self.AHPostPriceGrain
        if type(fn) ~= "function" then return "absent" end
        local ok, grain, source = pcall(fn, self)
        if not ok then return "unreadable" end
        return ("grain=%s/source=%s"):format(token(grain), token(source))
    end,
    -- A5, A8 and A11. `posts=` is what makes A11 answerable without a dump: the
    -- auto-repeat bound says one physical hold is legal exactly ONCE, so a second
    -- call is visible here as a second post rather than as a second auction the
    -- owner has to notice on their own list. `latched=` is the other half — a client
    -- that refused the family once is a client whose later rows mean something else.
    auctionPostState = function(self)
        local capability = guardedAccessor(self, "AHPostCapability")
        local state = guardedAccessor(self, "AHPostQueueState")
        if type(capability) ~= "table" and type(state) ~= "table" then return "absent" end
        if type(capability) ~= "table" then capability = {} end
        if type(state) ~= "table" then state = {} end
        return ("avail=%s/reason=%s/rows=%s/ready=%s/blocked=%s/posts=%s/foreign=%s/latched=%s")
            :format(token(capability.available), token(capability.reason),
                token(state.rows), token(state.ready), token(state.blocked),
                token(state.postCalls), token(state.foreignRefusals),
                token(guardedAccessor(self, "AHPostLatched")))
    end,
    -- A6 and A9, from the lane that owns the counters. `owned=` beside `refused=`
    -- and `skips=` is the contention reading A6 asks for: an owned read that a
    -- second crawling addon starved answers with rows it never got rather than with
    -- an error, and the two counts are how that shows.
    auctionCancelState = function(self)
        local state = guardedAccessor(self, "AHCancelScanState")
        if type(state) ~= "table" then return "absent" end
        return ("enabled=%s/running=%s/owned=%s/trunc=%s/refused=%s/skips=%s"
            .. "/scanned=%s/proposed=%s/unavail=%s/visit=%s"):format(
            token(state.enabled), token(state.running), token(state.ownedRows),
            token(state.ownedTruncated), token(state.ownedRefusals),
            token(state.ownedSkips), token(state.scanned), token(state.proposed),
            token(state.unavailable), token(state.visitSource))
    end,
    ledgerInvoice = function(self)
        local state = guardedAccessor(self, "MailInvoiceState")
        if type(state) ~= "table" then return "absent" end
        return ("api:%s/rows:%s/arityFaults:%s/tempSeen:%s/noClock:%s/returns:%s/refused:%s")
            :format(token(state.api), token(state.rows), token(state.arityFaults),
                token(state.tempInvoicesSeen), token(state.unkeyableNoServerClock),
                token(state.returnsUnreconciled), token(state.refused))
    end,
}

-- ── The craft read-out block (spec 05 § 9.4; checklist C15, C22) ────────────
--
-- The craft rows in the descriptor table above answer one question: does this build
-- EXPORT the crafting API. They cannot answer the one the craft lane branches on —
-- which family is LIVE here — because `Scanner.lua:3131-3133` records that the
-- legacy globals stay exported on a client running the modern house, so
-- `type(_G.X) == "function"` says what the build publishes and never what answers.
-- Two counts side by side settle it, and a symbol-presence row cannot produce them.
--
-- So this is a SECOND craft block: the first reports what the client publishes, this
-- one reports what THIS ADDON resolved out of the same client. It asks
-- `CraftSchematics.lua` for its own published verdict rather than making a second
-- reading of its own — two surfaces reading one client two ways is exactly how they
-- come to disagree about one flavor.
--
-- It reaches no client function directly, which is the same structural property the
-- five resolved read-outs above have: whatever client reading stands behind an
-- answer was made by the accessor, in the file that owns that question. The
-- restricted-call grep and the invoking-kind allowlist are untouched by it.
--
-- Emitted beside the descriptor blocks rather than through the table, the way the
-- protection block is: a read-out that resolved FOUR cells out of one accessor call
-- is one observation, not four descriptors, and billing it as four would consume
-- four of the record's bounded rows for one answer.
local function craftReadOut(self)
    local out = {
        readFamily = "absent",
        liveness = "absent",
        diagnostic = "absent",
        schematics = "absent",
        capture = "absent",
    }
    local family = self.CraftReadFamily
    if type(family) == "function" then
        local ok, verdict, detail = pcall(family, self)
        if ok and type(verdict) == "string" then
            out.readFamily = token(verdict)
            if type(detail) == "table" then
                -- One cell rather than six, because the six are read TOGETHER or not
                -- at all: "the namespace is exported and answers nothing" is a
                -- sentence about three of them at once, and a transcriber diffing two
                -- runs wants the sentence on one line.
                out.liveness =
                    ("modern:%s/live:%s/legacy:%s/craftapi:%s/learned:%s/enum:%s")
                    :format(token(detail.modernPresent), token(detail.modernLive),
                        token(detail.legacyLive), token(detail.craftLive),
                        token(detail.learnedReadable), token(detail.enumerated))
                -- `none` rather than `absent`: nothing was diagnosed, which is a
                -- different fact from a reader that could not be asked.
                out.diagnostic = detail.diagnostic ~= nil
                    and token(detail.diagnostic) or "none"
            end
        end
    end
    local store = self.CraftSchematicStore
    if type(store) == "function" then
        local ok, banked = pcall(store, self)
        if ok and type(banked) == "table" then
            -- Whether the sweep has banked anything HERE is the half of the crafting
            -- evidence a symbol row cannot show: a client that exports everything and
            -- has stored nothing is a client whose panel has never been opened.
            out.schematics = ("rows:%s/trunc:%s/owner:%s"):format(
                token(banked.count), token(banked.truncated),
                banked.owner ~= nil and "present" or "absent")
        end
    end
    -- Whether the crafting menu's walk of the open window was REFUSED as another
    -- player's book this session, and on whose word: the evidence for a Crafting
    -- menu that stays empty on a client (WoW Forever) where a "not yours" predicate
    -- could misfire over the player's own book. `none` where the last capture went
    -- ahead or none was asked for.
    local refusalOf = self.CraftCaptureRefusal
    if type(refusalOf) == "function" then
        local ok, refusal = pcall(refusalOf, self)
        if ok and type(refusal) == "table" then
            out.capture = ("refused:%s/via:%s/line:%s/family:%s/rows:%s"):format(
                token(refusal.read), token(refusal.via), token(refusal.line),
                token(refusal.family), token(refusal.rows))
        elseif ok then
            out.capture = "none"
        end
    end
    return out
end

-- The order the five cells print in, which is also the order they read in: the
-- verdict, what it was made of, why a fallback was taken, what has been banked, and
-- whether a walk of the open window was refused.
local CRAFT_READ_OUT_CELLS = { "readFamily", "liveness", "diagnostic", "schematics",
    "capture" }

-- ── The WoW: Forever block ──────────────────────────────────────────────────
--
-- WHAT IT IS FOR. Everything this program knows about the Forever beta's client
-- surface came out of a community mirror of its UI source and Blizzard's own
-- generated documentation in it. Five facts could not be settled that way and each
-- one decides how the companion keys a Forever scan:
--
--   1. WHAT `WOW_PROJECT_ID` ANSWERS. The client's ProjectConstants list carries
--      MAINLINE = 1 and CLASSIC = 2 and the binary is the retail beta's, so the
--      addon's whole retail/classic split may be reading Forever as Retail. Every
--      Forever decision here therefore keys on the interface number instead — and
--      this cell is how that premise gets checked against the client.
--   2. WHAT `GetRealmName()` ANSWERS. Forever is REALMLESS: players pick a RULESET
--      (Normal, PvP, Roleplaying), and "each ruleset functions more like its own
--      large ecosystem than a single traditional realm". The scan record's key is
--      `<Realm>-<Faction>`, so whatever this answers IS the market key, and the
--      server registers it on first sight. Both spellings are read, plus the
--      region pair, because the upload key is composed from them.
--   3. WHETHER THE LEGACY HOUSE IS REALLY GONE. `Scanner.lua` stands down on this
--      client and `ReplicateScan.lua` takes the lane; the three presence cells are
--      the evidence for that split, and the split is wrong if any of the three
--      answers otherwise.
--   4. WHETHER FOREVER MARKS STACKABLES AS COMMODITIES. The framework is there —
--      the client's own documentation carries the commodity status getter, the
--      commodity search results and the whole posting half of that family — but
--      whether the SERVER uses it decides whether a stack of Copper Bars is one
--      listing or many, and therefore what a scan row means. Item 2589 (a stackable
--      trade good) and item 6948 (a unique, bound item) are the two ends of that
--      question, and this file names only the READ half of the family.
--   5. WHAT THE RULESET READING ANSWERS, AND WHEN. A Hardcore character keys `HC-`
--      from `C_GameRules.IsHardcoreActive`, and the Hardcore ruleset is a market of
--      its own; the documentation says the call exists, never what it answers on a
--      given character or how soon after login. The `hardcore` and `gameMode` cells
--      are that reading, including whether the API is there at all.
--
-- WHY IT IS A READ-OUT BLOCK RATHER THAN DESCRIPTOR ROWS. The same reason the craft
-- read-out is one: several of these are ONE observation rendered as one cell (the
-- build tuple, the commodity pair, the ruleset-global sweep), and billing each as a
-- descriptor would spend the record's bounded rows on the halves of one answer. It
-- is emitted beside the descriptor blocks, in the same `system: a=b · c=d` format
-- the owner transcribes, and stored under its own record key.
--
-- IT IS STILL READ-ONLY. Two client functions are invoked here that no descriptor
-- invokes — `GetItemCommodityStatus` and `MakeItemKey` — and both are pure local
-- reads: `MakeItemKey` builds a table out of four numbers, and the status getter
-- reports a property of an item key the client already holds. Neither is in the
-- server-request family this file keeps presence-only (browse, search, replicate,
-- inbox refresh, guild-bank tab), and neither is tagged in the matrix's restriction
-- table. Every call is contained on its own, so one throwing row costs its own cell.

-- The commodity enum, transcribed from the Forever client's own
-- `AuctionHouseDocumentation.lua` (`ItemCommodityStatus`: 3 values, 0..2). In source
-- and by literal, like every other name in this file, rather than read off `Enum` —
-- so a client that publishes the getter without the enum table still gets a NAME
-- beside the number the owner is transcribing.
local ITEM_COMMODITY_STATUS = { [0] = "Unknown", [1] = "Item", [2] = "Commodity" }

-- How many `Ruleset` / `Realmless` / `GameMode` globals the sweep will report. The
-- record is capped for the reason MAX_RECORD_ROWS states, and an unbounded walk of a
-- globals table a hundred addons have written to is exactly the shape that would
-- reach it. Twelve is far past what a real answer looks like and far short of a wall.
local FOREVER_GLOBAL_MAX = 12

-- The globals whose NAME carries one of the three Forever tokens, as
-- `<name>:<type>`, sorted so two runs diff. A VALUE is never rendered: these names
-- are discovered rather than spelled here, so rendering what they hold would print
-- an arbitrary client-controlled string into a document — the one thing `token`'s
-- byte cap exists to bound, and a bound is not the same as a reason.
local FOREVER_GLOBAL_TOKENS = { "Ruleset", "Realmless", "GameMode" }

local function foreverGlobals()
    local found, truncated = {}, false
    -- ONE pass over the globals table, inside one pcall: `_G` can carry a metatable
    -- another addon installed, so even the iteration can raise.
    local ok = pcall(function()
        for name in pairs(_G) do
            if type(name) == "string" then
                for _, needle in ipairs(FOREVER_GLOBAL_TOKENS) do
                    if name:find(needle, 1, true) then
                        if #found >= FOREVER_GLOBAL_MAX then
                            truncated = true
                        else
                            found[#found + 1] = name
                        end
                        break
                    end
                end
            end
        end
    end)
    if not ok then return "unreadable" end
    if #found == 0 then return truncated and "truncated" or "none" end
    table.sort(found)
    for i, name in ipairs(found) do
        local value = globalValue(name)
        found[i] = name .. ":" .. type(value)
    end
    local line = table.concat(found, ",")
    return truncated and (line .. ",+more") or line
end

-- Every return `GetBuildInfo` makes, in order, joined — not `select(4, …)` alone.
-- The interface number is already in the header; what this adds is the TUPLE, whose
-- arity and content are themselves the evidence on a client nobody here has run.
local function foreverBuild()
    local f = globalValue("GetBuildInfo")
    if type(f) ~= "function" then return callableVerdict(f) end
    local returned = { pcall(f) }
    if not returned[1] then return "raised" end
    local cells = {}
    for i = 2, select("#", unpack(returned, 1, table.maxn(returned))) do
        cells[#cells + 1] = token(returned[i])
    end
    if #cells == 0 then return "none" end
    return table.concat(cells, "/")
end

-- One item's commodity verdict, as `<getter>/<keyinfo>`.
--
-- TWO READINGS, because the client's own documentation and this program's plan
-- disagree about which call answers the question and the transcript has to settle
-- it. `GetItemCommodityStatus` is documented here as taking an ITEM LOCATION (a bag
-- slot), not an item key — so handing it a key raises on a client that enforces the
-- signature, and "raised" is then the answer this block was run to get rather than a
-- fault in it. `GetItemKeyInfo` takes the key the documentation says it does and
-- carries an `isCommodity` boolean, so it answers from an item id with no bag item
-- in hand. Both readings print, side by side, and the live client settles which.
local function foreverCommodity(itemID)
    local house = globalValue("C_AuctionHouse")
    if type(house) ~= "table" then return "no-namespace" end
    local readKey, makeKey = pcall(readMember, house, "MakeItemKey")
    if not readKey or type(makeKey) ~= "function" then return "no-makeitemkey" end
    local built, itemKey = pcall(makeKey, itemID, 0, 0, 0)
    if not built or type(itemKey) ~= "table" then return "no-itemkey" end
    local status = "absent"
    local readStatus, getter = pcall(readMember, house, "GetItemCommodityStatus")
    if readStatus and type(getter) == "function" then
        local ok, value = pcall(getter, itemKey)
        if not ok then
            status = "raised"
        else
            local name = ITEM_COMMODITY_STATUS[value]
            status = token(value) .. (name and ("(" .. name .. ")") or "")
        end
    end
    local keyed = "absent"
    local readInfo, info = pcall(readMember, house, "GetItemKeyInfo")
    if readInfo and type(info) == "function" then
        local ok, answer = pcall(info, itemKey, false)
        if not ok then
            keyed = "raised"
        elseif type(answer) ~= "table" then
            keyed = "nil"
        else
            local read, isCommodity = pcall(function() return answer.isCommodity end)
            keyed = read and token(isCommodity) or "unreadable"
        end
    end
    return status .. "/" .. keyed
end

-- The presence half, for the three names the Forever stand-down turns on. Spelled
-- here rather than read off the descriptor table because the descriptor rows are
-- grouped under `auction` and the owner pastes THIS block into the tracking issue as
-- one thing.
local function foreverPresence(name)
    return callableVerdict(globalValue(name))
end

local function foreverMember(member)
    local house = globalValue("C_AuctionHouse")
    if type(house) ~= "table" then return "no-namespace" end
    local ok, value = pcall(readMember, house, member)
    if not ok then return "unreadable" end
    return callableVerdict(value)
end

-- One pure client getter's FIRST return, or nil where the global is absent, is not
-- callable, or raised. Each of the five names below is spelled as a literal at its
-- call site, never taken from data — the reachability rule the descriptor table
-- states — and each is a plain identity read this addon already makes elsewhere
-- (`Constants.lua`'s realm, region and faction accessors call the same five).
local function clientValue(name, ...)
    local f = globalValue(name)
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, ...)
    if not ok then return nil end
    return value
end

-- The same, narrowed to a string. `GetRealmName` and its siblings are documented to
-- answer one, and a non-string is a hooked global rather than the client: reported
-- as absent, which is what it is for a transcriber.
local function clientString(name, ...)
    local value = clientValue(name, ...)
    if type(value) ~= "string" then return nil end
    return value
end

-- One `C_GameRules` getter, as a single cell that records whether the API is there at
-- all and, where it is, what it answered: `no-namespace` (no C_GameRules),
-- `namespace:<type>` (something else sits in its place), `unreadable` (the member
-- read raised), `absent` or a type name (no callable member), `raised` (the call
-- raised), `nil` (it answered nothing), or the answer's token.
--
-- THE HARDCORE READING IS WHY. Constants.lua keys a WoW Forever character `HC-` on
-- `IsHardcoreActive`. Until the Hardcore release a missing, raising or non-boolean call
-- reads as a normal ruleset (owner, 2026-09-24); the strict rule that closes every lane
-- on it instead (`FOREVER_RULESET_FAIL_CLOSED`) rests on the client's own documentation
-- rather than on a running client, and returns in the Hardcore release once this cell has
-- recorded a clean boolean from a running one (FOR-L05). `GetActiveGameMode` beside it
-- names the ruleset the documentation does not enumerate. Both are pure local reads of
-- state the client already holds.
local function foreverRules(member)
    local rules = globalValue("C_GameRules")
    if rules == nil then return "no-namespace" end
    if type(rules) ~= "table" then return "namespace:" .. type(rules) end
    local read, f = pcall(readMember, rules, member)
    if not read then return "unreadable" end
    if type(f) ~= "function" then return callableVerdict(f) end
    local ok, value = pcall(f)
    if not ok then return "raised" end
    if value == nil then return "nil" end
    return token(value)
end

local function foreverReadOut()
    return {
        build = foreverBuild(),
        projectId = token(globalValue("WOW_PROJECT_ID")),
        realm = token(clientString("GetRealmName")),
        normalizedRealm = token(clientString("GetNormalizedRealmName")),
        regionId = token(clientValue("GetCurrentRegion")),
        regionName = token(clientString("GetCurrentRegionName")),
        faction = token(clientValue("UnitFactionGroup", "player")),
        hardcore = foreverRules("IsHardcoreActive"),
        gameMode = foreverRules("GetActiveGameMode"),
        legacyPredicate = foreverPresence("IsUsingLegacyAuctionClient"),
        legacyQuery = foreverPresence("QueryAuctionItems"),
        replicate = foreverMember("ReplicateItems"),
        -- A stackable trade good and a unique bound item: the two ends of the
        -- commodity question.
        commodity2589 = foreverCommodity(2589),
        commodity6948 = foreverCommodity(6948),
        rulesetGlobals = foreverGlobals(),
    }
end

-- The order the cells print in: which client, then which market — the ruleset is part
-- of it — then which auction house, then what that house calls a stack.
local FOREVER_READ_OUT_CELLS = {
    "build", "projectId", "realm", "normalizedRealm", "regionId", "regionName",
    "faction", "hardcore", "gameMode", "legacyPredicate", "legacyQuery", "replicate",
    "commodity2589", "commodity6948", "rulesetGlobals",
}

-- One handler per descriptor kind. Each takes the descriptor (and, for `readout`,
-- the receiver) and answers ONE stable verdict token; none of them raises by
-- contract, and `runDescriptor` contains the ones that break that contract anyway.
-- Only `arity`, `call`, `mailArity` and `mailSample` reach a client function with
-- intent to call it — `test_probe.lua` pins that set, what it may name, and that
-- every kind here is classified one way or the other.
--
-- Each handler is keyed by its kind name and takes `(descriptor, self)`, answering
-- the verdict string.
local KINDS = {
    --- A global's presence and callability. Never invoked.
    ["function"] = function(descriptor)
        return callableVerdict(globalValue(descriptor.global))
    end,
    --- A `<namespace>.<name>` member, resolved in two steps because indexing an
    --- absent namespace RAISES (matrix § A.2 1.10 records that trap). `no-namespace`
    --- and `absent` are deliberately different answers: the first says this client
    --- has no such system, the second that it has the system without this call.
    member = function(descriptor)
        local ns = globalValue(descriptor.ns)
        if ns == nil then return "no-namespace" end
        if type(ns) ~= "table" then return "namespace:" .. type(ns) end
        local ok, value = pcall(readMember, ns, descriptor.member)
        if not ok then return "unreadable" end
        return callableVerdict(value)
    end,
    --- A global's VALUE, rendered as a token. The bank constants are read this way,
    --- and their presence is itself the Classic/Retail discriminator (12.0.7 removed
    --- them).
    constant = function(descriptor)
        return token(globalValue(descriptor.global))
    end,
    --- A static dotted path's value, walked one segment at a time. Every segment is
    --- a literal from this file; nothing here indexes a name taken from data.
    enum = function(descriptor)
        local value = globalValue(descriptor.path[1])
        for i = 2, #descriptor.path do
            if type(value) ~= "table" then return "absent" end
            local ok, child = pcall(readMember, value, descriptor.path[i])
            if not ok then return "unreadable" end
            value = child
        end
        return token(value)
    end,
    --- A frame's presence and whether it is shown. nil is "cannot tell", never
    --- "closed" — the rule OwnedAuctions.lua states about the auction frame it uses
    --- as its own readability signal.
    frame = function(descriptor)
        local frame = globalValue(descriptor.global)
        if frame == nil then return "absent" end
        if type(frame) ~= "table" then return type(frame) end
        if type(frame.IsShown) ~= "function" then return "unreadable" end
        local ok, shown = pcall(frame.IsShown, frame)
        if not ok then return "unreadable" end
        return shown and "shown" or "hidden"
    end,
    --- Whether this client PUBLISHES the event, tested by a pcall'd registration on
    --- the probe's own frame.
    event = function(descriptor)
        return eventVerdict(descriptor.name)
    end,
    --- A pure getter's return count against the arity its documentation states.
    arity = function(descriptor)
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local n = probeArity(f, descriptor.args or NO_ARGS)
        if n == nil then return "raised" end
        return arityToken(n, descriptor.expect)
    end,
    --- The same, for the two getters whose answer depends on MAILBOX STATE rather
    --- than on the client's signature. Four verdicts sit in front of the arity, and
    --- each is a fact about the mailbox rather than about the API: `no-mailbox` (the
    --- count itself is unreadable), `empty-mailbox` (a shut or empty inbox — the two
    --- are indistinguishable from here, which is the client's own property), and for
    --- the invoice row `no-invoice(n=K)` when K mails carry none between them.
    mailArity = function(descriptor)
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local count = inboxCount()
        if count == nil then return "no-mailbox" end
        if count == 0 then return "empty-mailbox" end
        local index = 1
        if descriptor.invoice then
            index = firstInvoiceIndex(f, count)
            if not index then return ("no-invoice(n=%d)"):format(count) end
        end
        local n = probeArity(f, { index, n = 1 })
        if n == nil then return "raised" end
        return arityToken(n, descriptor.expect, descriptor.invoice and index or nil)
    end,
    --- A FRAME METHOD's presence, read off this file's own private frame. Never
    --- invoked: `CreateLine` BUILDS a widget, the gold graph's line overlay is
    --- optional by design (spec 06 § 9.7), and what a diagnostic owes is whether the
    --- method is there rather than a line nobody will ever see. `unreadable` where no
    --- frame could be made — that is a fact about the probe, not about the client,
    --- and reporting it as `absent` would blame the wrong one.
    widget = function(descriptor)
        local frame = ensureFrame()
        if not frame then return "unreadable" end
        local ok, value = pcall(readMember, frame, descriptor.widget)
        if not ok then return "unreadable" end
        return callableVerdict(value)
    end,
    --- One reading of a header tuple's `index`-th return, paired with the FIRST
    --- reading this session took (see the anchor block above). Mailbox-aware for
    --- exactly the reason `mailArity` is: inbox data exists only while the mailbox
    --- frame is open, so a fixed `(1)` read anywhere else observes nothing — and
    --- reporting that as a day count would put a fabricated number in an evidence
    --- file.
    mailSample = function(descriptor, self)
        -- A row with no return index is a malformed descriptor, not a client fact:
        -- `unprobed` says so, where letting the read raise would report this file's
        -- own bug as the client refusing the call.
        if type(descriptor.index) ~= "number" then return "unprobed" end
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local held = inboxCount()
        if held == nil then return "no-mailbox" end
        if held == 0 then return "empty-mailbox" end
        local raw, raised = tailValue(descriptor.index, pcall(f, 1))
        if raised then return "raised" end
        local value = tonumber(raw)
        -- Finite, like every other number this file consents to print: NaN and both
        -- infinities are numbers by `type` and none of them is a count of days.
        if value == nil or value ~= value
            or value == math.huge or value == -math.huge then
            return "unreadable"
        end
        -- The receiver is a scoped copy in tests and the addon in game, and the
        -- readout kind already states why it is type-checked rather than trusted.
        local at = type(self) == "table" and guardedNumber(self, "ServerNow") or nil
        if daysLeftAnchor == nil then
            daysLeftAnchor = { value = value, at = at, held = held }
            return ("first=%s/at=%s/held=%d/then=pending")
                :format(daysToken(value), token(at), held)
        end
        -- The anchor is KEPT rather than replaced, so a third run still reports
        -- against the first reading: the owner waiting longer makes the evidence
        -- stronger, and re-anchoring would silently reset the clock they waited on.
        local elapsed = (at and daysLeftAnchor.at) and (at - daysLeftAnchor.at) or nil
        return ("first=%s/then=%s/after=%s/delta=%s/held=%d:%d"):format(
            daysToken(daysLeftAnchor.value), daysToken(value), token(elapsed),
            daysToken(value - daysLeftAnchor.value), daysLeftAnchor.held, held)
    end,
    --- A pure getter's return VALUE, where the value is the evidence rather than the
    --- shape: the two throttle surfaces and the neutral-house readings. `pair` renders
    --- both of the two returns CanSendAuctionQuery makes.
    call = function(descriptor)
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local ok, first, second = probeCall(f, descriptor.args or NO_ARGS)
        if not ok then return "raised" end
        if descriptor.pair then return token(first) .. "," .. token(second) end
        return token(first)
    end,
    --- What THIS ADDON resolved, rather than what the client publishes.
    ---
    --- It reaches a READOUTS entry below — never `resolveCallable`, never a client
    --- global — so no client function is named or invoked by this kind at all, and
    --- the invoking-kind allowlist above stays exactly as strict as it was. The
    --- receiver is the second argument `runDescriptor` threads through, which is a
    --- scoped copy in tests and the addon in game.
    readout = function(descriptor, self)
        local reader = READOUTS[descriptor.method]
        if type(reader) ~= "function" then return "unprobed" end
        if type(self) ~= "table" then return "unreadable" end
        local ok, verdict = pcall(reader, self)
        if not ok or type(verdict) ~= "string" then return "unreadable" end
        return verdict
    end,
}

-- Every descriptor inside its OWN pcall, which is the containment rule every
-- registration site in this addon already follows: one throwing row costs its own
-- line and nothing else. A handler that answers a non-string is treated the same way
-- a raise is — there is no verdict, and inventing one would be fabricated evidence.
--
-- `descriptor` is one row of `PROBES`, and `self` the receiver for the one kind
-- that reads THIS addon's own accessors rather than the client's (every other
-- handler ignores it). The verdict is always a string and never nil — a row with
-- no answer is still a row, and the token says which kind of no-answer it was.
local function runDescriptor(descriptor, self)
    local handler = KINDS[descriptor.kind]
    if not handler then return "unprobed" end
    local ok, verdict = pcall(handler, descriptor, self)
    if not ok or type(verdict) ~= "string" then return "raised" end
    return verdict
end

-- Pack `name=verdict` cells into chat lines no wider than PROBE_LINE_MAX bytes. The
-- system name leads every line, including a continuation, so a transcriber reading a
-- wrapped block never has to look upward to know what a cell belongs to.
--
-- `self` is the addon (or a scoped copy) — the receiver `Print` is called on;
-- `system` is the group name that leads every line, continuations included; and
-- `cells` is an array of `name=verdict` strings.
local function emitCells(self, system, cells)
    local line
    for _, cell in ipairs(cells) do
        if line == nil then
            line = cell
        elseif #line + #SEPARATOR + #cell > PROBE_LINE_MAX then
            self:Print("  " .. BBB.FormatLabel("PROBE_ROW", "%s: %s", system, line))
            line = cell
        else
            line = line .. SEPARATOR .. cell
        end
    end
    if line then
        self:Print("  " .. BBB.FormatLabel("PROBE_ROW", "%s: %s", system, line))
    end
end

-- ── Asking this addon's own accessors, without trusting the answer ──────────
--
-- `pcall`'s SECOND return is the value on success and THE ERROR MESSAGE on failure,
-- and an error message is a string. So `select(2, pcall(f, self))` followed by
-- `type(x) == "string"` accepts `"Probe.lua:123: attempt to index a nil value"` as a
-- realm key — which is a fabricated observation, printed and persisted, on exactly
-- the hostile-client path these guards exist for. The success flag is therefore read
-- FIRST and separately, in the one place it can still be told apart from the value.
--
-- Two typed forms rather than one, because the two failures differ in kind: an
-- unreadable identity string degrades to the `absent` token every other row uses,
-- while an unreadable clock has to leave `at` ABSENT rather than store a string into
-- a numeric field the desktop's value parser and every later reader treat as a time.

-- Extra arguments are forwarded to the call, which exactly one reader needs: the
-- version token has an untranslated variant, and this file's whole output contract
-- is that nothing it prints is translated.
--
-- `self` is the receiver (a scoped copy in tests, the addon in game), `method` the
-- accessor's name on it, and the rest is forwarded to the accessor. The answer is
-- nil where the method is absent, raised, or answered a non-string.
local function guardedString(self, method, ...)
    local f = self[method]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok or type(value) ~= "string" then return nil end
    return value
end

-- The method's number, or nil where it is absent, raised, or answered anything
-- that is not a finite number — NaN and both infinities included: each is a number
-- by `type` and none of them is a timestamp.
function guardedNumber(self, method)
    local f = self[method]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self)
    if not ok or type(value) ~= "number" then return nil end
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

-- The identity block a capability record is worthless without (matrix § A.0.3):
-- which client, on which realm, as which faction, at which build.
--
-- PUBLISHED rather than kept local, because two surfaces need it and two readings
-- of "which client is this" is one reading too many — `/bbb verify` (Verify.lua)
-- prints the same block, and a checklist whose two commands disagreed about the
-- interface number would be unusable as evidence. The six keys are the union of
-- what the two need: this file already read `build`, `interface` and `projectId`
-- separately, and the verify record needs all six in one place.
--
-- Every value is RAW rather than tokenized, and the two callers tokenize at their
-- own call sites. The rendering contract belongs to the surface: this file's
-- `token()` caps at its own byte limit and answers `absent` for a nil, the readout
-- caps at its own, and a shared pre-rendered string would have forced one of them
-- to un-render what the other formatted.
--
-- The identity is `{ realm, faction, gameVersion, build, interface, projectId }`,
-- every field nil where this client could not answer it — never a raise, and never
-- an error string standing in for a value.
function BBB:CapabilityIdentity()
    local buildVersion, iface = buildInfo()
    return {
        realm = guardedString(self, "GetDataKey"),
        faction = guardedString(self, "GetFactionKey"),
        gameVersion = guardedString(self, "GetGameVersion"),
        build = buildVersion,
        interface = iface,
        projectId = globalValue("WOW_PROJECT_ID"),
    }
end

--- The accessor above, read the way every other client fact in this file is read:
--- through a `pcall`, answering an empty block rather than raising. The receiver is
--- a scoped copy in tests and the addon in game, and either can be handed a method
--- that raises.
local function identityBlock(self)
    local ok, id = pcall(self.CapabilityIdentity, self)
    if not ok or type(id) ~= "table" then return {} end
    return id
end

-- Replace the stored record, never append to it: a run describes THIS client now, and
-- a second run of the same command must not double the section's size. Returns the
-- number of rows stored, or nil where no database could be reached — which the
-- closing chat line reports rather than claiming a record that does not exist.
-- `record` is the whole record, replacing whatever the section held.
local function storeRecord(self, record)
    if type(self.GlobalTable) ~= "function" then return nil end
    local ok, store = pcall(self.GlobalTable, self, "probe")
    if not ok or type(store) ~= "table" then return nil end
    for key in pairs(store) do store[key] = nil end
    for key, value in pairs(record) do store[key] = value end
    return true
end

-- `/bbb probe` — run every descriptor, print the result, and replace the local
-- record. Total by contract: it never raises, because the slash handler that reaches
-- it is the one AceConsole does not wrap. `self` is the addon, or a scoped copy in
-- tests.
function BBB:RunCapabilityProbe()
    -- Armed BEFORE the sweep, so a refusal the sweep itself provokes is caught. It
    -- registers two events on the private frame and nothing else.
    local armed = armProtectionListener()

    -- ONE read of the identity block, shared with `/bbb verify` through the
    -- accessor above so the two commands cannot report two different clients.
    -- The five lazily-registering action families, knocked on before the descriptor
    -- sweep reads any of them. The `workflow:` block reports what the post and cancel
    -- lanes answer for this client, and a family nobody has asked yet answers for the
    -- session rather than for the client — which is the same defect the verify
    -- readout carried. One resolver, in `Actions.lua`, so the two read-only surfaces
    -- cannot come to know a different set. Idempotent, performs nothing, guarded.
    if type(self.EnsureActionAdapters) == "function" then
        pcall(self.EnsureActionAdapters, self)
    end

    local id = identityBlock(self)
    local buildVersion, iface = id.build, id.interface
    local generation, evidence = generationVerdict(self)
    local dataKey, faction, gameVersion =
        token(id.realm), token(id.faction), token(id.gameVersion)
    -- The PRINTED version and the RECORDED one are deliberately two reads. The header
    -- is transcribed by a person, so it carries the token — the slug plus the reading
    -- the version map could not place, on the majors (6-9) it has no row for. The
    -- record's `gameVersion` is the machine half, compared later against a pool key,
    -- and a qualifier inside it would be a value nothing can parse. The raw interface
    -- already has its own field in both; what the token adds is the two said
    -- TOGETHER, which is the part a reader who does not know the map by heart can act
    -- on. Guarded like every other accessor read here: absent or raising degrades to
    -- the slug, which degrades in turn to the `absent` token.
    --
    -- ASKED FOR THE UNTRANSLATED COMPOSITION (`plain`), because this file's output is
    -- transcribed and diffed rather than read: `token()` states that contract, and a
    -- translated word inside a token would break it on exactly the client the field
    -- was added for. The composer is still Constants' single one — the flag chooses
    -- between two identical wordings, not between two spellings.
    local versionToken = guardedString(self, "GameVersionToken", true) or gameVersion

    local order, grouped = {}, {}
    local systems, rowCount, droppedRows = {}, 0, 0
    for _, descriptor in ipairs(PROBES) do
        local verdict = runDescriptor(descriptor, self)
        local cells = grouped[descriptor.system]
        if not cells then
            cells = {}
            grouped[descriptor.system] = cells
            order[#order + 1] = descriptor.system
        end
        cells[#cells + 1] = descriptor.name .. "=" .. verdict
        if rowCount < MAX_RECORD_ROWS then
            local bucket = systems[descriptor.system]
            if not bucket then
                bucket = {}
                systems[descriptor.system] = bucket
            end
            bucket[descriptor.name] = verdict
            rowCount = rowCount + 1
        else
            droppedRows = droppedRows + 1
        end
    end

    self:Print(BBB.LocaleLabel("PROBE_HEADER",
        "capability probe — it reads this client and changes nothing."))
    self:Print(BBB.FormatLabel("PROBE_IDENTITY",
        "v%s · %s · build %s · interface %s · project %s · key %s · faction %s",
        tostring(BBB.version), token(versionToken), token(buildVersion), token(iface),
        token(id.projectId), dataKey, faction))
    self:Print(BBB.FormatLabel("PROBE_GENERATION",
        "auction generation: %s (IsUsingLegacyAuctionClient: %s)", generation, evidence))
    -- The second craft block, printed immediately after the first rather than at the
    -- end of the run: the checklist asks the owner to paste "the two craft blocks",
    -- and what the client publishes and what this addon read out of it are only
    -- comparable side by side. Resolved before the loop and emitted inside it, so the
    -- accessor is asked exactly once however the blocks come to be ordered.
    local craft = craftReadOut(self)
    local craftCells = {}
    for _, key in ipairs(CRAFT_READ_OUT_CELLS) do
        craftCells[#craftCells + 1] = key .. "=" .. craft[key]
    end
    local craftEmitted = false
    for _, system in ipairs(order) do
        emitCells(self, system, grouped[system])
        if system == "craft" then
            emitCells(self, "craftread", craftCells)
            craftEmitted = true
        end
    end
    -- The descriptor table's craft rows are static, so the client block is always
    -- there to anchor this one — but the record below stores the read-out either way,
    -- and a record holding a block the transcript never showed is the one divergence
    -- this pair exists to prevent. Cheaper to close than to reason about.
    if not craftEmitted then emitCells(self, "craftread", craftCells) end

    -- The protection listener's own two rows, and anything it has already caught.
    -- Printed as one line whether or not it has seen a refusal, because "nothing was
    -- blocked" is itself the evidence Phase 3 experiment 3.1 goes looking for.
    local blockedCells = {}
    for _, name in ipairs(PROTECTION_EVENTS) do
        blockedCells[#blockedCells + 1] = name .. "=" .. ((armed and armed[name]) or "unreadable")
    end
    for _, row in ipairs(blocked) do
        blockedCells[#blockedCells + 1] = row.event .. ":" .. row.addon .. ":" .. row.action
    end
    emitCells(self, "protection", blockedCells)

    -- The Forever block, LAST and contiguous, because it is the one block the owner
    -- is asked to paste on its own into the tracking issue: it answers the five
    -- questions the community mirror could not (see its header), and a reader
    -- comparing two runs of it should not have to pick its cells out of the auction
    -- block. Resolved once and both PRINTED and STORED, so the transcript and the
    -- file cannot come to disagree about what this client answered.
    local forever = foreverReadOut()
    local foreverCells = {}
    for _, key in ipairs(FOREVER_READ_OUT_CELLS) do
        foreverCells[#foreverCells + 1] = key .. "=" .. forever[key]
    end
    emitCells(self, "forever", foreverCells)

    local stored = storeRecord(self, {
        at = guardedNumber(self, "ServerNow"),
        version = BBB.version,
        build = buildVersion,
        interface = iface,
        projectId = id.projectId,
        gameVersion = gameVersion,
        realm = dataKey,
        faction = faction,
        auctionGeneration = generation,
        auctionGenerationEvidence = evidence,
        systems = systems,
        rowCount = rowCount,
        droppedRows = droppedRows > 0 and droppedRows or nil,
        -- The craft read-out, stored as the four cells that were PRINTED rather than
        -- as the structure they were resolved from. The transcript and the file have
        -- to agree — the owner pastes one and a later reader may read the other —
        -- and a record holding a different shape from the block is a record that can
        -- disagree with the evidence it is supposed to corroborate. Its own key
        -- rather than a `systems` entry: `rowCount` bills descriptors, and this block
        -- is not one.
        craftread = craft,
        -- The Forever block, stored as the cells that were PRINTED, on the rule
        -- `craftread` above states: the owner pastes one and a later reader may read
        -- the other, so a record holding a different shape from the block is a record
        -- that can disagree with the evidence it corroborates. Its own key rather
        -- than a `systems` entry, because `rowCount` bills descriptors and this block
        -- is not one.
        forever = forever,
        -- THE LIVE TABLE, stored whether or not it holds anything yet, and that is
        -- the whole fix rather than a tidy-up. The listener keeps recording after
        -- this run returns — that is what "armed for the session" means — but a
        -- SavedVariables file is written from what the record REFERENCES at flush
        -- time. Storing nil for an empty list severed the reference, so every
        -- refusal the owner's write experiments provoke after the probe ran reached
        -- the chat frame of a later run and the disk only if they ran the command
        -- again. Storing the table itself means an append lands in the persisted
        -- record by reference, with no second invocation and no polling. An empty
        -- `blocked = {}` is also the honest shape: "armed, nothing refused yet" is
        -- the observation Phase 3 experiment 3.1 goes looking for.
        blocked = blocked,
    })

    -- SavedVariables flush ONLY on /reload, logout or quit — never live, never on
    -- login. A player told "it was recorded" and then shown an empty file would read
    -- that as a bug in the addon rather than as the client's write model, so the line
    -- that claims the record names what has to happen for it to exist on disk.
    self:Print(stored
        and BBB.LocaleLabel("PROBE_RECORDED",
            "copy the lines above into the probe result file;"
            .. " /reload or log out also writes them to SavedVariables.")
        or BBB.LocaleLabel("PROBE_NOT_RECORDED",
            "copy the lines above into the probe result file — this client could not"
            .. " store the record."))
end

-- The shipped descriptor table, for the merge gate to walk. Exposed because the
-- alternative is a transcribed copy in the test, which is exactly the shape that
-- cannot falsify what it copies. The answer is the live `PROBES` array; callers
-- read it and do not write to it.
function BBB.CapabilityProbeDescriptors()
    return PROBES
end
