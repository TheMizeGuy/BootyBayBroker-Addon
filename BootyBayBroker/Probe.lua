-- Probe.lua — `/bbb probe`, the READ-ONLY client capability probe: one command that
-- records which API this client exposes, for a transcribable per-flavor evidence file.
-- It READS and REGISTERS events; it never writes to the world or touches the network.
-- That is enforced three ways: no restricted call is named anywhere in this file, not
-- even in a comment (test_probe greps for them); only the `arity`, `call`, `mailArity`
-- and `mailSample` descriptor kinds ever invoke anything, against an allowlist of pure
-- getters; and the server-request getters are `function` descriptors, presence only.
-- Every descriptor runs in its own pcall. The record is local client-API fact, rides
-- no consent lane, and is not cleared by a market revocation.

local ADDON_NAME, BBB = ...

-- 5.1 spells it as a global; the fallback is for a host that does not.
local unpack = _G.unpack or table.unpack -- luacheck: ignore 143

-- ── Bounds ──────────────────────────────────────────────────────────────────
-- A SavedVariables file is ONE chunk sharing an 18-bit constant table, so even this
-- small record is capped; a run REPLACES the previous record rather than appending.
local MAX_RECORD_ROWS = 240
-- Protection refusals seen passively; past the cap new rows are refused (the first
-- refusal after a run is the one a diagnosis wants).
local MAX_BLOCKED_ROWS = 20
-- Every client-answered string reaching a line or the record goes through
-- BBB.SafeEcho at this cap (a hooked getter can answer a megabyte; `|` is stripped).
local MAX_TOKEN_BYTES = 40

-- One chat line's ceiling in bytes; rows are packed up to it so the block stays
-- readable rather than wrapping into a wall.
local PROBE_LINE_MAX = 150
local SEPARATOR = " · "

local NO_ARGS = { n = 0 }

-- ── Reading the client without trusting it ──────────────────────────────────
-- Every read is pcall'd: `_G` and any namespace can carry another addon's metatable,
-- and a raise here would cost the whole slash command.

-- A named upvalue under pcall rather than a closure per call.
local function readGlobal(name)
    return _G[name]
end

-- The value of a global, or nil where reading it raised (reported as absent). `name`
-- is always a literal spelled in this file.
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

-- Callability, not truthiness: a truthy non-function (AppData.lua runs as addon Lua)
-- raises at the call. The verdict names the type it found.
local function callableVerdict(value)
    if value == nil then return "absent" end
    if type(value) ~= "function" then return type(value) end
    return "function"
end

-- A client-answered value as a stable, untranslated token (`true`, `absent`, `18`,
-- `nan`): the owner pastes these into an evidence file and diffs runs across locales.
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
        -- `%d` is a C cast on 5.1-family VMs, so only int32 values take it; the rest
        -- render through `%.4g` rather than as an invented integer.
        if value == math.floor(value) and value >= -2147483648 and value <= 2147483647 then
            return ("%d"):format(value)
        end
        return ("%.4g"):format(value)
    end
    return kind
end

-- THE ARITY HELPER. `select("#", pcall(f, args))` is wrong twice over: pcall prepends
-- its success flag, and passing the args TABLE passes one argument. The flag is read
-- before the count (a raise has no arity, not 0), and counting through varargs keeps an
-- embedded nil return countable.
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

-- The value form of probeArity: whether the call went through (nil where it raised),
-- then its first two values. `args.n` is explicit because unpack stops at a trailing
-- nil.
local function probeCall(f, args)
    local ok, first, second = pcall(f, unpack(args, 1, args.n))
    if not ok then return nil end
    return true, first, second
end

-- ── Reading the mailbox without asking the server for it ────────────────────
-- The invoice walk's bound: the largest inbox any client holds (50 legacy, 100 on the
-- modern engine). A file-local, not Mail.lua's sweep ceiling, so a pinned ceiling never
-- changes what the diagnostic reports.
local MAX_INBOX_WALK = 100

-- How many mails this client currently holds, clamped to the walk bound, or nil for an
-- absent or raising getter or a shape no `for` bound may take (0/0, 1/0). Zero is real.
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

-- The first inbox slot that carries an auction invoice, or nil. The invoice type is
-- nil for an ordinary mail, so reading slot 1 alone would report drift on a healthy
-- mailbox.
local function firstInvoiceIndex(f, count)
    for index = 1, count do
        local ok, invoiceType = pcall(f, index)
        if ok and type(invoiceType) == "string" and invoiceType ~= "" then
            return index
        end
    end
    return nil
end

-- ── The two-sample `daysLeft` reading ───────────────────────────────────────
-- The ledger freezes a 300 s expiry bucket from GetInboxHeaderInfo's return 7, whose
-- RESOLUTION is undocumented: quantised to days it would cross a bucket every five
-- minutes. Two readings a minute apart tell, so the first reading is anchored for the
-- session (never stored) and later runs report against it, with the mail count beside
-- each sample since nothing proves slot 1 held the same mail.
local DAYS_LEFT_INDEX = 7
local daysLeftAnchor

-- Value number `index` of a getter's tuple, and whether the call RAISED (a different
-- fact from a short tuple, whose width the arity row already names).
local function tailValue(index, ok, ...)
    if not ok then return nil, true end
    if select("#", ...) < index then return nil, false end
    return (select(index, ...)), false
end

-- A `daysLeft` reading at six decimals: token()'s four significant figures cannot show
-- a minute out of a thirty-day mail, which is the whole question. Absurd magnitudes
-- fall back to token().
local function daysToken(value)
    if value >= 1e6 or value <= -1e6 then return token(value) end
    return ("%.6f"):format(value)
end

-- ── The private frame ───────────────────────────────────────────────────────
-- UNNAMED (a named frame is a global any addon can take) and never the AceEvent frame
-- (a bare registration there would replace another module's callback). Created
-- lazily.
local probeFrame

--- The probe's own frame, or nil where this client publishes no CreateFrame (every
--- event row then reports `unreadable`).
local function ensureFrame()
    if probeFrame then return probeFrame end
    local create = globalValue("CreateFrame")
    if type(create) ~= "function" then return nil end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    probeFrame = frame
    return probeFrame
end

-- Does this client PUBLISH the event? RegisterEvent raises on an unknown event, so a
-- pcall'd registration, immediately undone, is a safe existence test.
local function eventVerdict(name)
    local frame = ensureFrame()
    if not frame or type(frame.RegisterEvent) ~= "function" then return "unreadable" end
    local ok = pcall(frame.RegisterEvent, frame, name)
    if not ok then return "unknown" end
    pcall(frame.UnregisterEvent, frame, name)
    return "known"
end

-- ── The passive protection listener ─────────────────────────────────────────
-- ADDON_ACTION_BLOCKED and ADDON_ACTION_FORBIDDEN show a call was refused for a
-- PROTECTION reason. Armed once for the session, so any later refusal is recorded. It
-- listens; it never acts.
local PROTECTION_EVENTS = {
    "ADDON_ACTION_BLOCKED",
    "ADDON_ACTION_FORBIDDEN",
}

-- The refusals seen this session, bounded by MAX_BLOCKED_ROWS. This table is the one
-- the stored record REFERENCES, so an append here reaches SavedVariables at the next
-- flush without the player re-running anything.
local blocked = {}
local protectionArmed
-- The newest refusal blamed on this addon, per call it names, kept apart from that capped
-- record: a confirm surface asks whether ITS press was refused, and refusals another
-- addon provokes must never fill the place that answer is read from. Bounded by the calls
-- this addon makes; past the bound only a call already held is overwritten.
local ownNewest, ownActions = {}, 0
local MAX_OWN_ACTIONS = 32

--- The private frame's OnEvent. Records one refusal and returns; it never acts on
--- one. Attribution belongs to the caller that made the call: a lane reads its own
--- verdict through the pending-action token `BBB:ArmWorkflowAction` holds, and a
--- reader of the record goes through `BBB:LastProtectionRefusal` below.
local function onProtectionEvent(_, event, addon, action)
    -- The frame clock, the secondary half of attribution (the payload is the primary);
    -- nil without GetTime, which degrades attribution to unknown.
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
    -- Every refusal is kept, another addon's included (it proves the channel works);
    -- past the cap new rows are refused.
    if #blocked < MAX_BLOCKED_ROWS then
        blocked[#blocked + 1] = row
    end
    if row.addon == ADDON_NAME then
        local held = ownNewest[row.action] ~= nil
        if held or ownActions < MAX_OWN_ACTIONS then
            if not held then ownActions = ownActions + 1 end
            ownNewest[row.action] = row
        end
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

-- Arm the session's ONE protection listener from outside a run. Published so a
-- confirmation surface reads the same rows instead of keeping a second listener.
-- Idempotent and never raises; answers `{ [event] = "armed"|"unknown" }`, or nil when
-- no frame is published.
function BBB:ArmProtectionListener()
    return armProtectionListener()
end

-- The newest refusal the listener recorded, as a copy `{ event, addon, action, at }`,
-- or nil; rows older than `since` (a frame-clock floor) are not returned, but a row
-- with no `at` is. The SECOND answer is whether the record is full: past
-- MAX_BLOCKED_ROWS a new refusal had nowhere to go, so nil alone would not mean
-- nothing happened.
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

--- A call name cut as the refusal record holds it (`token`), for a reader that compares its
--- own call names against the record: a name past MAX_TOKEN_BYTES still meets its row.
function BBB:ProtectionActionToken(value)
    return token(value)
end

-- The newest refusal the client blamed on this addon for one of `actions` (the call names
-- a press made), as a copy `{ event, addon, action, at }`, or nil; a row older than
-- `since` is not returned, a row with no `at` is. It never fills: however many refusals
-- other addons provoke, one of ours is still found.
function BBB:OwnProtectionRefusal(actions, since)
    if type(actions) ~= "table" then return nil end
    local floor = tonumber(since)
    local newest = nil
    for i = 1, #actions do
        local row = ownNewest[token(actions[i])]
        local at = type(row) == "table" and row.at or nil
        if type(row) == "table" and not (floor ~= nil and type(at) == "number" and at < floor)
            and (newest == nil or (type(at) == "number" and (type(newest.at) ~= "number"
                or at > newest.at))) then
            newest = row
        end
    end
    if newest == nil then return nil end
    return { event = newest.event, addon = newest.addon, action = newest.action,
        at = newest.at }
end

-- ── U1: which auction house is this realm actually running? ─────────────────
-- The VERDICT is BBB:AuctionGeneration(), the sole discriminator (as Verify.lua uses
-- it), so the header can never disagree with the `workflow:` block. The EVIDENCE is a
-- direct read of IsUsingLegacyAuctionClient printed beside it (`answered`, `absent`,
-- `raised`, `nil` or the type name), since "legacy because the client said so" and
-- "legacy because the predicate is missing" are different facts.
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
    -- An absent or raising accessor (Constants.lua failed to load) reads `unknown`.
    local verdict = "unknown"
    if type(self) == "table" and type(self.AuctionGeneration) == "function" then
        local ok, answer = pcall(self.AuctionGeneration, self)
        if ok and GENERATION_TOKENS[answer] then verdict = answer end
    end
    return verdict, evidence
end

-- `select(4, GetBuildInfo())`, read live rather than from the BBB.INTERFACE memo: a
-- probe reports what the client answers now. Answers the version string and the TOC
-- interface number.
local function buildInfo()
    -- globalValue: this runs outside any pcall of its own.
    local f = globalValue("GetBuildInfo")
    if type(f) ~= "function" then return nil, nil end
    local ok, version, _, _, iface = pcall(f)
    if not ok then return nil, nil end
    return version, tonumber(iface)
end

-- Forward-declared and defined below with the other accessor guard: the two-sample row
-- in the descriptor table needs the addon's own server clock.
local guardedNumber

-- ── The descriptor table ────────────────────────────────────────────────────
-- STATIC and every name a literal: resolving names from data would make `_G[<data>]`
-- reachable from a file the desktop writes. `expect` cites the wiki page it came from,
-- never our own reader (mock_wow.lua's provenance rule); where documentation states no
-- arity the row carries no expectation. Kinds:
--   function  — a global, presence + callability. Never invoked.
--   member    — `<namespace>.<name>`, resolved in two steps (indexing an absent
--               namespace raises). Never invoked.
--   constant  — a global's VALUE.
--   enum      — a static dotted path's value.
--   frame     — presence and `IsShown`, pcall'd; nil is "cannot tell", never "closed".
--   event     — registrability on the private frame.
--   arity     — a pure getter's return count. INVOKED.
--   call      — a pure getter's return value(s). INVOKED.
local PROBES = {
    -- Client identity: what ties the evidence to a client.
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
    -- Presence only: each of these puts a request on the wire, so it is never issued.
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
    -- Whether the copper digit is meaningful on this realm (the plan compiler rounds
    -- to silver otherwise).
    { system = "auction", kind = "member", name = "C_AuctionHouse.SupportsCopperValues",
        ns = "C_AuctionHouse", member = "SupportsCopperValues" },
    { system = "auction", kind = "constant", name = "NUM_AUCTION_ITEMS_PER_PAGE",
        global = "NUM_AUCTION_ITEMS_PER_PAGE" },
    -- Which auction UI actually loaded.
    { system = "auction", kind = "frame", name = "AuctionFrame", global = "AuctionFrame" },
    { system = "auction", kind = "frame", name = "AuctionHouseFrame", global = "AuctionHouseFrame" },
    -- The live throttle surface, both generations; pure reads.
    { system = "auction", kind = "call", name = "CanSendAuctionQuery()",
        global = "CanSendAuctionQuery", args = NO_ARGS, pair = true },
    { system = "auction", kind = "call", name = "C_AuctionHouse.IsThrottledMessageSystemReady()",
        ns = "C_AuctionHouse", member = "IsThrottledMessageSystemReady", args = NO_ARGS },
    -- Signature drift on the tuples this addon destructures. The GetNumAuctionItems
    -- expectation cites the API_GetAuctionItemInfo page's related list, the page read.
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
    -- Blizzard's one-L spelling; a registration on an unpublished name raises, so this
    -- row confirms it.
    { system = "auction", kind = "event", name = "AUCTION_CANCELED" },
    { system = "auction", kind = "event", name = "AUCTION_HOUSE_SCRIPT_DEPRECATED" },
    { system = "auction", kind = "event", name = "COMMODITY_PRICE_UPDATED" },
    { system = "auction", kind = "event", name = "ITEM_SEARCH_RESULTS_UPDATED" },
    -- The deposit and the cancel cost, both generations: pure calculations over state
    -- the client already holds, none of them a request.
    { system = "auction", kind = "function", name = "CalculateAuctionDeposit",
        global = "CalculateAuctionDeposit" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.CalculateItemDeposit",
        ns = "C_AuctionHouse", member = "CalculateItemDeposit" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.CalculateCommodityDeposit",
        ns = "C_AuctionHouse", member = "CalculateCommodityDeposit" },
    -- Non-zero exactly when the auction has a bid, which is the whole of row A4.
    { system = "auction", kind = "member", name = "C_AuctionHouse.GetCancelCost",
        ns = "C_AuctionHouse", member = "GetCancelCost" },
    -- MEASURED, with no `expect` or `source`: no page this repo has read states the
    -- legacy deposit call's arity, so the row reports and asserts nothing.
    { system = "auction", kind = "arity", name = "CalculateAuctionDeposit(1)",
        global = "CalculateAuctionDeposit", args = { 1, n = 1 } },
    -- The legacy batch-post events: whether this client publishes them decides
    -- BBB.AH_POST_MULTISELL_ENABLED, answered without posting anything.
    { system = "auction", kind = "event", name = "AUCTION_MULTISELL_START" },
    { system = "auction", kind = "event", name = "AUCTION_MULTISELL_UPDATE" },
    { system = "auction", kind = "event", name = "AUCTION_MULTISELL_FAILURE" },
    -- The neutral-house discriminator's two readings (Scanner.lua
    -- readAuctionHouseKind): the open house's deposit rate (5 faction, 25 neutral;
    -- Retail has no getter) and the auctioneer's faction (nil for a goblin), both pure
    -- local reads. The presence row tells a missing getter from one that answered
    -- nothing; away from an auctioneer there is no `npc` unit, and the AuctionFrame row
    -- says whether a house was open.
    { system = "auction", kind = "function", name = "GetAuctionHouseDepositRate",
        global = "GetAuctionHouseDepositRate" },
    { system = "auction", kind = "call", name = "GetAuctionHouseDepositRate()",
        global = "GetAuctionHouseDepositRate", args = NO_ARGS },
    { system = "auction", kind = "call", name = "UnitFactionGroup(npc)",
        global = "UnitFactionGroup", args = { "npc", n = 1 } },
    -- WoW Forever publishes no deposit rate, so there the reading is the auctioneer
    -- itself: its GUID (the NPC id is the sixth field), name and presence, and where the
    -- player stands. Pure local reads; the deposit calculators' presence rows sit above.
    -- UnitName answers a Forever name in two parts, so both returns print.
    { system = "auction", kind = "call", name = "UnitGUID(npc)",
        global = "UnitGUID", args = { "npc", n = 1 } },
    { system = "auction", kind = "call", name = "UnitName(npc)",
        global = "UnitName", args = { "npc", n = 1 }, pair = true },
    { system = "auction", kind = "call", name = "UnitExists(npc)",
        global = "UnitExists", args = { "npc", n = 1 } },
    { system = "auction", kind = "call", name = "C_Map.GetBestMapForUnit(player)",
        ns = "C_Map", member = "GetBestMapForUnit", args = { "player", n = 1 } },
    { system = "auction", kind = "call", name = "GetSubZoneText()",
        global = "GetSubZoneText", args = NO_ARGS },
    -- What the addon made of those readings: a positive neutral reading, and whether the
    -- scan lane keys that house as its own market.
    { system = "auction", kind = "readout", name = "neutralHouse",
        method = "neutralHouse" },
    -- And the scanner's own reading of the open house, which a scan on WoW Forever needs,
    -- beside whether this install has proven it reads a faction house on this build.
    { system = "auction", kind = "readout", name = "houseKind", method = "houseKind" },
    { system = "auction", kind = "readout", name = "factionRead", method = "factionRead" },

    -- Mail. GetInboxInvoiceInfo is the ledger's backbone, so its arity is the most
    -- valuable mail row.
    { system = "mail", kind = "function", name = "GetInboxNumItems", global = "GetInboxNumItems" },
    { system = "mail", kind = "function", name = "GetInboxHeaderInfo", global = "GetInboxHeaderInfo" },
    { system = "mail", kind = "function", name = "GetInboxInvoiceInfo", global = "GetInboxInvoiceInfo" },
    { system = "mail", kind = "function", name = "GetInboxItemLink", global = "GetInboxItemLink" },
    { system = "mail", kind = "constant", name = "ATTACHMENTS_MAX_SEND", global = "ATTACHMENTS_MAX_SEND" },
    { system = "mail", kind = "frame", name = "MailFrame", global = "MailFrame" },
    { system = "mail", kind = "arity", name = "GetInboxNumItems()",
        global = "GetInboxNumItems", args = NO_ARGS, expect = 2, source = "API_GetInboxNumItems" },
    -- MAILBOX-AWARE: inbox data exists only while the mailbox is open, and the invoice
    -- type is nil for an ordinary mail, so both rows report those states separately and
    -- the invoice row walks to the first slot carrying an invoice. FIFTEEN header
    -- returns, not the wiki's thirteen: Blizzard's own MailFrame.lua destructures
    -- fifteen.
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

    -- Guild bank: the tab query is a server request (an action), so it is neither
    -- called nor named; reading a tab before any query settles the gating question.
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

    -- Crafting: whether MoP Classic exports C_TradeSkillUI, and the legacy Craft API,
    -- answered by presence.
    { system = "craft", kind = "member", name = "C_TradeSkillUI.GetAllRecipeIDs",
        ns = "C_TradeSkillUI", member = "GetAllRecipeIDs" },
    { system = "craft", kind = "member", name = "C_TradeSkillUI.GetRecipeInfo",
        ns = "C_TradeSkillUI", member = "GetRecipeInfo" },
    { system = "craft", kind = "member", name = "C_TradeSkillUI.IsTradeSkillReady",
        ns = "C_TradeSkillUI", member = "IsTradeSkillReady" },
    -- The reads CraftSchematics.lua's BBB:CraftOpenLine names the open window with,
    -- one row each.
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
    -- No `expect`: the wiki states no return tuple for either.
    { system = "craft", kind = "arity", name = "GetTradeSkillInfo(1)",
        global = "GetTradeSkillInfo", args = { 1, n = 1 } },
    { system = "craft", kind = "arity", name = "GetCraftInfo(1)",
        global = "GetCraftInfo", args = { 1, n = 1 } },
    { system = "craft", kind = "frame", name = "TradeSkillFrame", global = "TradeSkillFrame" },
    { system = "craft", kind = "frame", name = "CraftFrame", global = "CraftFrame" },
    -- The events a craft can be OBSERVED on: the list events (the panel answered), the
    -- open/close pair (bounds a sweep) and the cast family (the completion signal).
    { system = "craft", kind = "event", name = "TRADE_SKILL_LIST_UPDATE" },
    { system = "craft", kind = "event", name = "TRADE_SKILL_UPDATE" },
    { system = "craft", kind = "event", name = "NEW_RECIPE_LEARNED" },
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
    -- The vendor history's reads (VendorHistory.lua), each feature-detected there.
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

    -- ── The RESOLVED read-outs ──────────────────────────────────────────────
    -- What THIS ADDON resolved (which source answered, and what it said), not what the
    -- client publishes. The `readout` handler calls one of the addon's own accessors,
    -- so no client function is reached.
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
    -- The auctioning read-outs, on the same block.
    { system = "workflow", kind = "readout", name = "auctionPriceGrain",
        method = "auctionPriceGrain" },
    { system = "workflow", kind = "readout", name = "auctionPostState",
        method = "auctionPostState" },
    { system = "workflow", kind = "readout", name = "auctionCancelState",
        method = "auctionCancelState" },

    -- ── The ledger block ────────────────────────────────────────────────────
    -- Questions the ledger branches on, in one paste: no GetServerTime means no ledger
    -- row can be keyed; no date() degrades the Date column to a relative age;
    -- Frame:CreateLine is the gold graph's line overlay; GetCursorPosition its hover
    -- read-out. Presence only.
    { system = "ledger", kind = "function", name = "GetServerTime", global = "GetServerTime" },
    { system = "ledger", kind = "function", name = "date", global = "date" },
    { system = "ledger", kind = "function", name = "GetCursorPosition",
        global = "GetCursorPosition" },
    { system = "ledger", kind = "widget", name = "Frame:CreateLine", widget = "CreateLine" },
    -- INVOKED, the only row here that is: two readings of return 7 a minute apart (see
    -- daysLeftAnchor). GetInboxHeaderInfo is a pure getter on the invoking allowlist.
    { system = "ledger", kind = "mailSample", name = "GetInboxHeaderInfo(1).daysLeft",
        global = "GetInboxHeaderInfo", index = DAYS_LEFT_INDEX,
        source = "API_GetInboxHeaderInfo return 7 (matrix § 6.1)" },
    -- What the invoice pass has seen this session, from Mail.lua's accessor (the
    -- addon's sole invoice observer), so the probe and the Ledger footer agree.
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

-- ── The RESOLVED read-outs ──────────────────────────────────────────────────
-- Readers over THIS ADDON's own published accessors; whatever client reading stands
-- behind an answer was made by the accessor that owns the question. Each answers one
-- token and is guarded whole: an absent accessor reports `absent`.
local function guardedAccessor(self, method)
    local fn = self[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, self)
    if not ok then return nil end
    return value
end

local function onForever(self)
    return guardedAccessor(self, "GetGameVersion") == "forever"
end

local READOUTS = {
    -- U1's verdict as the addon resolved it, beside the evidence that decided it.
    auctionGeneration = function(self)
        local generation = guardedAccessor(self, "AuctionGeneration")
        local _, evidence = generationVerdict(self)
        if type(generation) ~= "string" then return "unreadable(" .. evidence .. ")" end
        return generation .. "(" .. evidence .. ")"
    end,
    -- The resolved posting durations in hours, from the choke's own ladder (the
    -- documented tables disagree, so the yield is the open question).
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
    -- The scanner's neutral-house reading (IsNeutralAuctionHouse) beside the scan lane's
    -- keying of it (NeutralHouseKeyed); `absent` where this client loads neither.
    neutralHouse = function(self)
        local neutral = guardedAccessor(self, "IsNeutralAuctionHouse")
        local keyed = guardedAccessor(self, "NeutralHouseKeyed")
        return ("neutral=%s/keyed=%s"):format(token(neutral), token(keyed))
    end,
    -- The open house as the scanner read it (AuctionHouseKind): `unknown` for one it
    -- cannot name or none open; `absent` off WoW Forever, the one edition whose scan
    -- turns on it, and where this client loads no scanner.
    houseKind = function(self)
        if not onForever(self) or type(self.AuctionHouseKind) ~= "function" then
            return "absent"
        end
        local kind = guardedAccessor(self, "AuctionHouseKind")
        if kind == "faction" or kind == "neutral" then return kind end
        return "unknown"
    end,
    -- Whether the lanes may stand down at a house they cannot name (FactionHouseReadProven);
    -- `absent` off WoW Forever as above.
    factionRead = function(self)
        if not onForever(self) or type(self.FactionHouseReadProven) ~= "function" then
            return "absent"
        end
        return guardedAccessor(self, "FactionHouseReadProven") == true and "proven" or "unproven"
    end,
    -- The mail attachment ceiling the send lane stages against (a client constant).
    attachmentsMaxSend = function()
        return token(globalValue("ATTACHMENTS_MAX_SEND"))
    end,
    -- Whether the copper digit is meaningful, beside the generation: `absent` on a
    -- legacy client describes the client, on a modern one the realm.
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
    -- Skill lines this character HAS against lines observed: the gap the site renders
    -- as "open your profession windows".
    professions = function(self)
        local state = guardedAccessor(self, "ProfessionsState")
        if type(state) ~= "table" then return "absent" end
        return ("lines=%s/known=%s/observed=%s/recipes=%s/consent=%s"):format(
            token(state.lines), token(state.linesKnown), token(state.observed),
            token(state.recipes), token(state.consent))
    end,
    -- ── The auctioning read-outs ─────────────────────────────────────────────
    -- Counts, verdicts and one unit, never an amount: this record rides no consent lane
    -- precisely because it carries no money (the Auctioning queue and the Cancel scan
    -- bar show the money under their own attribution rules).
    -- The smallest price step this client accepts and what decided it (on a legacy
    -- house SupportsCopperValues is absent by construction, which must not floor every
    -- price).
    auctionPriceGrain = function(self)
        local fn = self.AHPostPriceGrain
        if type(fn) ~= "function" then return "absent" end
        local ok, grain, source = pcall(fn, self)
        if not ok then return "unreadable" end
        return ("grain=%s/source=%s"):format(token(grain), token(source))
    end,
    -- `posts=` shows a second post from one hold (the auto-repeat bound allows one);
    -- `latched=` a client that refused the family once.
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
    -- `owned=` beside `refused=` and `skips=`: a contended owned read answers with rows
    -- it never got rather than an error, and these counts show it.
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
    -- The invoice pass's verdict and its session counters, from Mail.lua's accessor (the
    -- addon's sole invoice observer; the Ledger footer reads the same). `api` rides
    -- beside the counts because a zero fault count means nothing without it; `unread`
    -- (no sweep has looked yet) is not `absent` (no invoice getter on this client).
    -- Short keys: `tempSeen` temporary invoices counted but never booked, `noClock`
    -- observations no GetServerTime could key, `returns` expiry returns unreconciled.
    ledgerInvoice = function(self)
        local state = guardedAccessor(self, "MailInvoiceState")
        if type(state) ~= "table" then return "absent" end
        return ("api:%s/rows:%s/arityFaults:%s/tempSeen:%s/noClock:%s/returns:%s/refused:%s")
            :format(token(state.api), token(state.rows), token(state.arityFaults),
                token(state.tempInvoicesSeen), token(state.unkeyableNoServerClock),
                token(state.returnsUnreconciled), token(state.refused))
    end,
}

-- ── The craft read-out block ────────────────────────────────────────────────
-- The descriptor rows say whether this build EXPORTS the crafting API; this says which
-- family is LIVE, from CraftSchematics.lua's own published verdict (legacy globals stay
-- exported on a client running the modern system, so presence cannot answer it).
-- Emitted beside the table, like the protection block: cells from one accessor call
-- are one observation, not several of the record's bounded rows.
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
                -- One cell: the six are read together ("exported and answers nothing"
                -- is a sentence about three of them at once).
                out.liveness =
                    ("modern:%s/live:%s/legacy:%s/craftapi:%s/learned:%s/enum:%s")
                    :format(token(detail.modernPresent), token(detail.modernLive),
                        token(detail.legacyLive), token(detail.craftLive),
                        token(detail.learnedReadable), token(detail.enumerated))
                -- `none`, not `absent`: nothing was diagnosed, versus a reader that
                -- could not be asked.
                out.diagnostic = detail.diagnostic ~= nil
                    and token(detail.diagnostic) or "none"
            end
        end
    end
    local store = self.CraftSchematicStore
    if type(store) == "function" then
        local ok, banked = pcall(store, self)
        if ok and type(banked) == "table" then
            -- What has been banked HERE: a client that exports everything and has
            -- stored nothing has never had its panel opened.
            out.schematics = ("rows:%s/trunc:%s/owner:%s"):format(
                token(banked.count), token(banked.truncated),
                banked.owner ~= nil and "present" or "absent")
        end
    end
    -- Whether the menu's walk of the open window was refused this session as another
    -- player's book, and on whose word (the evidence for an empty Crafting menu where
    -- a "not yours" predicate could misfire, as on WoW Forever). `none` where the last
    -- capture went ahead or none was asked for.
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

-- Print order: the verdict, what it was made of, why a fallback was taken, what is
-- banked, and whether a walk was refused.
local CRAFT_READ_OUT_CELLS = { "readFamily", "liveness", "diagnostic", "schematics",
    "capture" }

-- ── The WoW: Forever block ──────────────────────────────────────────────────
-- Five facts the Forever client's mirrored UI source could not settle, each deciding
-- how a Forever scan is keyed:
--   1. What WOW_PROJECT_ID answers (MAINLINE and CLASSIC are the only listed values,
--      so every Forever decision keys on the interface number instead).
--   2. What GetRealmName answers on a realmless ruleset: it IS the market key the
--      server registers on first sight. Both spellings and the region pair are read.
--   3. Whether the legacy house is really gone (Scanner.lua stands down,
--      ReplicateScan.lua takes the lane): three presence cells.
--   4. Whether the server marks stackables as commodities: a stackable trade good
--      (2589) and a unique bound item (6948), through the READ half of the family.
--   5. What the ruleset reading answers (`hardcore`, `gameMode`), and whether the API
--      is there at all.
-- A read-out block rather than descriptor rows: several cells are one observation, and
-- billing their halves would spend the record's bounded rows. Still read-only: the two
-- calls no descriptor makes (GetItemCommodityStatus, MakeItemKey) are pure local
-- reads, each contained on its own.

-- The commodity enum (`ItemCommodityStatus`, 0..2), by literal rather than read off
-- `Enum`, so a client publishing the getter without the enum still gets a name.
local ITEM_COMMODITY_STATUS = { [0] = "Unknown", [1] = "Item", [2] = "Commodity" }

-- The sweep's cap: an unbounded walk of a globals table other addons write to could
-- reach MAX_RECORD_ROWS' reason.
local FOREVER_GLOBAL_MAX = 12

-- Globals whose NAME carries one of these tokens, as `<name>:<type>`, sorted so runs
-- diff. A value is never rendered: these names are discovered, so their values are
-- arbitrary client-controlled strings.
local FOREVER_GLOBAL_TOKENS = { "Ruleset", "Realmless", "GameMode" }

local function foreverGlobals()
    local found, truncated = {}, false
    -- One pass in one pcall: `_G` can carry another addon's metatable.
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

-- Every return GetBuildInfo makes, joined: the tuple's arity and content are the
-- evidence (the interface number is already in the header).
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

-- One item's commodity verdict, as `<getter>/<keyinfo>`. Two readings because the
-- documentation says GetItemCommodityStatus takes an item LOCATION, not a key (so
-- `raised` may be the answer), while GetItemKeyInfo takes the key and carries
-- `isCommodity`. The live client settles which.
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

-- The presence half for the names the Forever stand-down turns on, repeated here so
-- the block the owner pastes is self-contained.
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

-- One pure client getter's FIRST return, or nil where it is absent, not callable or
-- raised. Every name is a literal at its call site (Constants.lua's identity accessors
-- call the same five).
local function clientValue(name, ...)
    local f = globalValue(name)
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, ...)
    if not ok then return nil end
    return value
end

-- The same, narrowed to a string (a non-string is a hooked global, reported absent).
local function clientString(name, ...)
    local value = clientValue(name, ...)
    if type(value) ~= "string" then return nil end
    return value
end

-- One C_GameRules getter as one cell: `no-namespace`, `namespace:<type>`,
-- `unreadable`, `absent` or a type name, `raised`, `nil`, or the answer's token.
-- Constants.lua keys a Forever character `HC-` on IsHardcoreActive; until the Hardcore
-- release a missing, raising or non-boolean answer reads as a normal ruleset (owner,
-- 2026-09-24), and FOREVER_RULESET_FAIL_CLOSED returns once this cell has recorded a
-- clean boolean from a running client (FOR-L05). Both getters are pure local reads.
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

-- What keyed the upload region (Constants.lua BBB:RegionVia).
local function foreverRegionVia()
    local f = BBB.RegionVia
    if type(f) ~= "function" then return nil end
    local ok, via = pcall(f, BBB)
    if not ok or type(via) ~= "string" then return nil end
    return via
end

-- The realm id the region reads from the player's GUID (Constants.lua BBB:RegionRealmId),
-- or "hidden".
local function foreverRealmId()
    local f = BBB.RegionRealmId
    if type(f) ~= "function" then return "hidden" end
    local ok, id = pcall(f, BBB)
    if not ok or type(id) ~= "number" then return "hidden" end
    return token(id)
end

-- The install region the desktop app read (Bridge.lua BBB:HelperClientRegion), or "none".
local function foreverAppRegion()
    local f = BBB.HelperClientRegion
    if type(f) ~= "function" then return "none" end
    local ok, region = pcall(f, BBB)
    if ok and (region == "US" or region == "EU") then return region end
    return "none"
end

local function foreverReadOut()
    -- The region cells read nothing off WoW Forever.
    local here = onForever(BBB)
    return {
        build = foreverBuild(),
        projectId = token(globalValue("WOW_PROJECT_ID")),
        realm = token(clientString("GetRealmName")),
        normalizedRealm = token(clientString("GetNormalizedRealmName")),
        regionId = token(clientValue("GetCurrentRegion")),
        regionName = token(clientString("GetCurrentRegionName")),
        regionVia = here and token(foreverRegionVia()) or "n/a",
        realmId = here and foreverRealmId() or "n/a",
        appRegion = here and foreverAppRegion() or "n/a",
        faction = token(clientValue("UnitFactionGroup", "player")),
        hardcore = foreverRules("IsHardcoreActive"),
        gameMode = foreverRules("GetActiveGameMode"),
        legacyPredicate = foreverPresence("IsUsingLegacyAuctionClient"),
        legacyQuery = foreverPresence("QueryAuctionItems"),
        replicate = foreverMember("ReplicateItems"),
        -- The two ends of the commodity question.
        commodity2589 = foreverCommodity(2589),
        commodity6948 = foreverCommodity(6948),
        rulesetGlobals = foreverGlobals(),
    }
end

-- Print order: which client, which market (the ruleset is part of it), which house,
-- and what that house calls a stack.
local FOREVER_READ_OUT_CELLS = {
    "build", "projectId", "realm", "normalizedRealm", "regionId", "regionName", "regionVia",
    "realmId", "appRegion", "faction", "hardcore", "gameMode", "legacyPredicate", "legacyQuery",
    "replicate", "commodity2589", "commodity6948", "rulesetGlobals",
}

-- ── The loot sightings block (WoW Forever only) ─────────────────────────────
-- The getters Sightings.lua stands on, read where the probe is typed: the player's map
-- position and world position, indoors and the instance, what an open loot window's first
-- source names as an item, and the gathering and opening spells' names. Pure local reads,
-- each cell contained on its own; printed and stored on WoW Forever alone.
local Loot = {
    SPELLS = { 2575, 2366, 8613, 921, 3365, 22810, 13262, 51005, 31252, 49383 },
}

-- A coordinate at `places` decimals, or the token of what the client answered instead.
function Loot.decimal(value, places)
    if type(value) ~= "number" or value ~= value or value >= 1e9 or value <= -1e9 then
        return token(value)
    end
    return ("%." .. places .. "f"):format(value)
end

function Loot.member(namespace, name)
    local ns = globalValue(namespace)
    if type(ns) ~= "table" then return nil, "no-namespace" end
    local ok, value = pcall(readMember, ns, name)
    if not ok then return nil, "unreadable" end
    if type(value) ~= "function" then return nil, callableVerdict(value) end
    return value
end

function Loot.mapPosition()
    local best, missing = Loot.member("C_Map", "GetBestMapForUnit")
    if not best then return "map:" .. missing end
    local position, absent = Loot.member("C_Map", "GetPlayerMapPosition")
    if not position then return "position:" .. absent end
    local okMap, map = pcall(best, "player")
    if not okMap then return "map:raised" end
    if type(map) ~= "number" then return "map=" .. token(map) end
    local okVector, vector = pcall(position, map, "player")
    if not okVector then return "map=" .. token(map) .. "/raised" end
    if type(vector) ~= "table" then return "map=" .. token(map) .. "/" .. token(vector) end
    local okXY, x, y = pcall(vector.GetXY, vector)
    if not okXY then return "map=" .. token(map) .. "/unreadable" end
    return ("map=%s/x=%s/y=%s"):format(token(map), Loot.decimal(x, 4), Loot.decimal(y, 4))
end

-- UnitPosition's four returns: north, west, height, instance.
function Loot.unitPosition()
    local f = globalValue("UnitPosition")
    if type(f) ~= "function" then return callableVerdict(f) end
    local ok, y, x, z, instance = pcall(f, "player")
    if not ok then return "raised" end
    return ("y=%s/x=%s/z=%s/instance=%s"):format(Loot.decimal(y, 1), Loot.decimal(x, 1),
        Loot.decimal(z, 1), token(instance))
end

function Loot.indoors()
    local f = globalValue("IsIndoors")
    if type(f) ~= "function" then return callableVerdict(f) end
    local ok, indoors = pcall(f)
    if not ok then return "raised" end
    return token(indoors)
end

-- IsInInstance's two returns beside GetInstanceInfo's instance id (its eighth return).
function Loot.instance()
    local inside, kind = "absent", "absent"
    local isIn = globalValue("IsInInstance")
    if type(isIn) == "function" then
        local ok, a, b = pcall(isIn)
        inside, kind = ok and token(a) or "raised", ok and token(b) or "raised"
    end
    local id = "absent"
    local info = globalValue("GetInstanceInfo")
    if type(info) == "function" then
        local ok, _, _, _, _, _, _, _, instanceId = pcall(info)
        id = ok and token(instanceId) or "raised"
    end
    return ("in=%s/type=%s/id=%s"):format(inside, kind, id)
end

-- With a loot window open, the first slot's first source: its GUID's type and the item id
-- C_Item.GetItemIDByGUID gives it. The GUID itself is never printed.
function Loot.itemByGuid()
    local resolve, missing = Loot.member("C_Item", "GetItemIDByGUID")
    if not resolve then return missing end
    local count = clientValue("GetNumLootItems")
    if type(count) ~= "number" or count < 1 then return "function/no-window" end
    local sources = globalValue("GetLootSourceInfo")
    if type(sources) ~= "function" then return "function/" .. callableVerdict(sources) end
    local ok, guid = pcall(sources, 1)
    if not ok then return "function/raised" end
    if type(guid) ~= "string" then return "function/" .. token(guid) end
    local kind = guid:match("^(%a+)%-") or "other"
    local okId, id = pcall(resolve, guid)
    return ("function/%s:%s"):format(kind, okId and token(id) or "raised")
end

function Loot.spellName(id)
    local name, missing = Loot.member("C_Spell", "GetSpellName")
    if not name then return missing end
    local ok, value = pcall(name, id)
    if not ok then return "raised" end
    return token(value)
end

-- The block's cells, `name=value` each, in print order.
function Loot.readOut()
    local cells = {}
    local function add(name, read, ...)
        local ok, value = pcall(read, ...)
        cells[#cells + 1] = name .. "=" .. ((ok and type(value) == "string") and value or "raised")
    end
    add("mapPosition", Loot.mapPosition)
    add("unitPosition", Loot.unitPosition)
    add("indoors", Loot.indoors)
    add("instance", Loot.instance)
    add("itemIdByGuid", Loot.itemByGuid)
    for _, id in ipairs(Loot.SPELLS) do add("spell" .. id, Loot.spellName, id) end
    return cells
end

-- One handler per descriptor kind, `(descriptor, self)` -> one verdict token. None
-- raises by contract (runDescriptor contains any that do). Only `arity`, `call`,
-- `mailArity` and `mailSample` call a client function; test_probe.lua pins that set
-- and that every kind is classified.
local KINDS = {
    --- Presence and callability. Never invoked.
    ["function"] = function(descriptor)
        return callableVerdict(globalValue(descriptor.global))
    end,
    --- `no-namespace` (no such system) and `absent` (the system without this call) are
    --- different answers.
    member = function(descriptor)
        local ns = globalValue(descriptor.ns)
        if ns == nil then return "no-namespace" end
        if type(ns) ~= "table" then return "namespace:" .. type(ns) end
        local ok, value = pcall(readMember, ns, descriptor.member)
        if not ok then return "unreadable" end
        return callableVerdict(value)
    end,
    --- The bank constants' presence is itself the Classic/Retail discriminator
    --- (12.0.7 removed them).
    constant = function(descriptor)
        return token(globalValue(descriptor.global))
    end,
    --- Every segment is a literal from this file.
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
    --- nil is "cannot tell", never "closed" (OwnedAuctions.lua's rule).
    frame = function(descriptor)
        local frame = globalValue(descriptor.global)
        if frame == nil then return "absent" end
        if type(frame) ~= "table" then return type(frame) end
        if type(frame.IsShown) ~= "function" then return "unreadable" end
        local ok, shown = pcall(frame.IsShown, frame)
        if not ok then return "unreadable" end
        return shown and "shown" or "hidden"
    end,
    --- A pcall'd registration on the probe's own frame.
    event = function(descriptor)
        return eventVerdict(descriptor.name)
    end,
    --- Return count against the documented arity.
    arity = function(descriptor)
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local n = probeArity(f, descriptor.args or NO_ARGS)
        if n == nil then return "raised" end
        return arityToken(n, descriptor.expect)
    end,
    --- The same for the getters whose answer depends on MAILBOX STATE: `no-mailbox`
    --- (count unreadable), `empty-mailbox` (shut or empty, indistinguishable here),
    --- and for the invoice row `no-invoice(n=K)`.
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
    --- A frame METHOD's presence, read off the private frame. Never invoked
    --- (CreateLine builds a widget). `unreadable` where no frame could be made: a fact
    --- about the probe, not the client.
    widget = function(descriptor)
        local frame = ensureFrame()
        if not frame then return "unreadable" end
        local ok, value = pcall(readMember, frame, descriptor.widget)
        if not ok then return "unreadable" end
        return callableVerdict(value)
    end,
    --- One reading of a header tuple's `index`-th return, paired with the session's
    --- first reading (daysLeftAnchor). Mailbox-aware like `mailArity`: a read with the
    --- mailbox shut would be a fabricated day count.
    mailSample = function(descriptor, self)
        -- No return index is a malformed descriptor, not a client refusal.
        if type(descriptor.index) ~= "number" then return "unprobed" end
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local held = inboxCount()
        if held == nil then return "no-mailbox" end
        if held == 0 then return "empty-mailbox" end
        local raw, raised = tailValue(descriptor.index, pcall(f, 1))
        if raised then return "raised" end
        local value = tonumber(raw)
        -- NaN and the infinities are numbers by `type`, but no count of days.
        if value == nil or value ~= value
            or value == math.huge or value == -math.huge then
            return "unreadable"
        end
        local at = type(self) == "table" and guardedNumber(self, "ServerNow") or nil
        if daysLeftAnchor == nil then
            daysLeftAnchor = { value = value, at = at, held = held }
            return ("first=%s/at=%s/held=%d/then=pending")
                :format(daysToken(value), token(at), held)
        end
        -- The anchor is kept, so a later run still reports against the first reading.
        local elapsed = (at and daysLeftAnchor.at) and (at - daysLeftAnchor.at) or nil
        return ("first=%s/then=%s/after=%s/delta=%s/held=%d:%d"):format(
            daysToken(daysLeftAnchor.value), daysToken(value), token(elapsed),
            daysToken(value - daysLeftAnchor.value), daysLeftAnchor.held, held)
    end,
    --- A pure getter's return VALUE (throttle surfaces, neutral-house readings); `pair`
    --- renders both of CanSendAuctionQuery's returns.
    call = function(descriptor)
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local ok, first, second = probeCall(f, descriptor.args or NO_ARGS)
        if not ok then return "raised" end
        if descriptor.pair then return token(first) .. "," .. token(second) end
        return token(first)
    end,
    --- What THIS ADDON resolved: a READOUTS entry over the receiver, never a client
    --- global, so this kind names and invokes no client function.
    readout = function(descriptor, self)
        local reader = READOUTS[descriptor.method]
        if type(reader) ~= "function" then return "unprobed" end
        if type(self) ~= "table" then return "unreadable" end
        local ok, verdict = pcall(reader, self)
        if not ok or type(verdict) ~= "string" then return "unreadable" end
        return verdict
    end,
}

-- Every descriptor in its OWN pcall: one throwing row costs its own line. A
-- non-string answer counts as a raise. `self` reaches only the `readout` kind. The
-- verdict is never nil: the token says which kind of no-answer it was.
local function runDescriptor(descriptor, self)
    local handler = KINDS[descriptor.kind]
    if not handler then return "unprobed" end
    local ok, verdict = pcall(handler, descriptor, self)
    if not ok or type(verdict) ~= "string" then return "raised" end
    return verdict
end

-- Pack `name=verdict` cells into chat lines of at most PROBE_LINE_MAX bytes. The system
-- name leads every line, continuations included.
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
-- pcall's second return is the ERROR MESSAGE on failure, also a string, so the success
-- flag is read first: otherwise an error text would be stored as a realm key. A bad
-- identity string degrades to `absent`; a bad clock leaves `at` absent rather than a
-- string in a numeric field. Extra arguments are forwarded (the version token's
-- untranslated variant). nil where the method is absent, raised or answered a
-- non-string.
local function guardedString(self, method, ...)
    local f = self[method]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok or type(value) ~= "string" then return nil end
    return value
end

-- The method's number, or nil where it is absent, raised, or not finite.
function guardedNumber(self, method)
    local f = self[method]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self)
    if not ok or type(value) ~= "number" then return nil end
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

-- The identity block a capability record needs: which client, realm, faction and build.
-- Published because `/bbb verify` (Verify.lua) prints the same block, so the two
-- commands cannot disagree. Values are RAW; each caller tokenizes under its own cap.
-- `{ realm, faction, gameVersion, build, interface, projectId }`, each nil where the
-- client could not answer; never raises.
function BBB:CapabilityIdentity()
    local buildVersion, iface = buildInfo()
    -- With no realm known the data key would carry the realm placeholder.
    local realm
    if type(self.KnownRealmKey) == "function" and guardedString(self, "KnownRealmKey") == nil then
        realm = BBB.LocaleLabel("STATUS_REALM_UNKNOWN", "realm unknown")
    else
        realm = guardedString(self, "GetDataKey")
    end
    return {
        realm = realm,
        faction = guardedString(self, "GetFactionKey"),
        gameVersion = guardedString(self, "GetGameVersion"),
        build = buildVersion,
        interface = iface,
        projectId = globalValue("WOW_PROJECT_ID"),
    }
end

--- CapabilityIdentity through a pcall, answering an empty block rather than raising
--- (a scoped receiver can carry a raising method).
local function identityBlock(self)
    local ok, id = pcall(self.CapabilityIdentity, self)
    if not ok or type(id) ~= "table" then return {} end
    return id
end

-- Replace the stored record, never append. Nil where no database could be reached,
-- which the closing line reports instead of claiming a record.
local function storeRecord(self, record)
    if type(self.GlobalTable) ~= "function" then return nil end
    local ok, store = pcall(self.GlobalTable, self, "probe")
    if not ok or type(store) ~= "table" then return nil end
    for key in pairs(store) do store[key] = nil end
    for key, value in pairs(record) do store[key] = value end
    return true
end

-- `/bbb probe`: run every descriptor, print the result, replace the local record.
-- Never raises: AceConsole does not wrap the slash handler that reaches it.
function BBB:RunCapabilityProbe()
    -- Armed BEFORE the sweep, so a refusal the sweep provokes is caught.
    local armed = armProtectionListener()

    -- Knock on the lazily-registering action families first (Actions.lua
    -- EnsureActionAdapters, shared with `/bbb verify`), so the `workflow:` block
    -- answers for the client rather than for the session. Performs nothing.
    if type(self.EnsureActionAdapters) == "function" then
        pcall(self.EnsureActionAdapters, self)
    end

    -- One identity read, shared with `/bbb verify` through CapabilityIdentity.
    local id = identityBlock(self)
    local buildVersion, iface = id.build, id.interface
    local generation, evidence = generationVerdict(self)
    local dataKey, faction, gameVersion =
        token(id.realm), token(id.faction), token(id.gameVersion)
    -- The PRINTED version is the untranslated token (slug plus the reading the version
    -- map could not place); the RECORDED gameVersion stays the bare slug, which later
    -- code compares against a pool key. Absent or raising degrades to the slug.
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
        "Capability probe: it reads this client and changes nothing."))
    self:Print(BBB.FormatLabel("PROBE_IDENTITY",
        "v%s · %s · build %s · interface %s · project %s · key %s · faction %s",
        tostring(BBB.version), token(versionToken), token(buildVersion), token(iface),
        token(id.projectId), dataKey, faction))
    self:Print(BBB.FormatLabel("PROBE_GENERATION",
        "auction generation: %s (IsUsingLegacyAuctionClient: %s)", generation, evidence))
    -- The second craft block prints right after the first: the checklist pastes "the
    -- two craft blocks", comparable only side by side. Resolved once, before the loop.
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
    -- The record stores the read-out either way, so it is printed either way.
    if not craftEmitted then emitCells(self, "craftread", craftCells) end

    -- The listener's own rows and anything it caught, printed even when empty:
    -- "nothing was blocked" is itself evidence.
    local blockedCells = {}
    for _, name in ipairs(PROTECTION_EVENTS) do
        blockedCells[#blockedCells + 1] = name .. "=" .. ((armed and armed[name]) or "unreadable")
    end
    for _, row in ipairs(blocked) do
        blockedCells[#blockedCells + 1] = row.event .. ":" .. row.addon .. ":" .. row.action
    end
    emitCells(self, "protection", blockedCells)

    -- The Forever block, last and contiguous: the owner pastes it alone into the
    -- tracking issue. Resolved once, printed and stored.
    local forever = foreverReadOut()
    local foreverCells = {}
    for _, key in ipairs(FOREVER_READ_OUT_CELLS) do
        foreverCells[#foreverCells + 1] = key .. "=" .. forever[key]
    end
    emitCells(self, "forever", foreverCells)

    -- The loot sightings block, on WoW Forever alone.
    local sightings = nil
    if guardedString(self, "GetGameVersion") == "forever" then
        sightings = Loot.readOut()
        emitCells(self, "sightings", sightings)
    end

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
        -- The read-outs, stored as the cells that were PRINTED so the transcript and
        -- the file agree; own keys because `rowCount` bills descriptors only.
        craftread = craft,
        forever = forever,
        sightings = sightings,
        -- The LIVE table, even when empty: SavedVariables serialize what the record
        -- references at flush time, so refusals the listener appends after this run
        -- still reach disk without a second run.
        blocked = blocked,
    })

    -- SavedVariables flush only on /reload, logout or quit, so the line says what
    -- puts the record on disk.
    self:Print(stored
        and BBB.LocaleLabel("PROBE_RECORDED",
            "Copy the lines above into the probe result file; /reload"
            .. " or log out also writes them to SavedVariables.")
        or BBB.LocaleLabel("PROBE_NOT_RECORDED",
            "Copy the lines above into the probe result file."
            .. " This client could not store the record."))
end

-- ── The post run recorder (`/bbb probe run`) ────────────────────────────────
-- Retail and WoW Forever: what the game says around the posting lane's call, one line an
-- event, timed from the recording's first line, for one paste. Nothing is registered until
-- `on`; `off` unregisters and clears, and a reload starts it off and empty. The lane marks
-- its call through BBB.ProbeRunMark, published only while recording, and reads nothing back.
-- The lines live in this table alone, never in a saved one.
local Run = {
    MAX_LINES = 120,
    MAX_ARGS = 4,
    MAX_SLOTS = 200,
    OWNED_CAP = 500,
    EVENTS = {
        "AUCTION_MULTISELL_START", "AUCTION_MULTISELL_UPDATE", "AUCTION_MULTISELL_FAILURE",
        "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_ERROR", "AUCTION_HOUSE_SHOW_ERROR",
        "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "OWNED_AUCTIONS_UPDATED",
        "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN", "PLAYER_ENTERING_WORLD",
        "BAG_UPDATE_DELAYED",
    },
    NAMES = {
        AUCTION_MULTISELL_START = "multisell-start", AUCTION_MULTISELL_UPDATE = "multisell-update",
        AUCTION_MULTISELL_FAILURE = "multisell-failure", AUCTION_HOUSE_AUCTION_CREATED = "created",
        AUCTION_HOUSE_POST_ERROR = "post-error", AUCTION_HOUSE_SHOW_ERROR = "show-error",
        AUCTION_HOUSE_SHOW = "show", AUCTION_HOUSE_CLOSED = "closed",
        OWNED_AUCTIONS_UPDATED = "owned", ADDON_ACTION_BLOCKED = "blocked",
        ADDON_ACTION_FORBIDDEN = "forbidden", PLAYER_ENTERING_WORLD = "world",
        BAG_UPDATE_DELAYED = "bags",
    },
    -- The lines that end on the carried count of the item the lane's call named.
    COUNTED = {
        AUCTION_MULTISELL_START = true, AUCTION_MULTISELL_UPDATE = true,
        AUCTION_MULTISELL_FAILURE = true, AUCTION_HOUSE_AUCTION_CREATED = true,
    },
    REFUSALS = { ADDON_ACTION_BLOCKED = true, ADDON_ACTION_FORBIDDEN = true },
    on = false,
    lines = {},
    dropped = 0,
    created = 0,
    unknown = {},
}

-- A payload value as a token, `secret` where the client marks it so: nothing but `type`
-- touches it before the predicate has cleared it.
function Run.cell(value)
    if type(value) == "nil" then return token(nil) end
    local plain = value
    if type(BBB.PlainValue) == "function" then plain = BBB.PlainValue(value) end
    if type(plain) == "nil" then return "secret" end
    return token(plain)
end

-- A finite plain number, or nil.
function Run.number(value)
    if type(value) ~= "number" then return nil end
    local plain = value
    if type(BBB.PlainValue) == "function" then plain = BBB.PlainValue(value) end
    if type(plain) ~= "number" or plain ~= plain or plain == math.huge or plain == -math.huge then
        return nil
    end
    return plain
end

function Run.now()
    local ok, value = pcall(Run.clock)
    if not ok then return nil end
    return Run.number(value)
end

-- How many of `itemId` the carried bags hold, through the container reader the rest of the
-- addon reads with. Raw: its caller contains it.
function Run.carried(itemId)
    local C = BBB.Containers
    local api = C.readApi()
    if api == nil then return nil end
    local total, into = 0, {}
    for _, bag in ipairs(C.carriedBags()) do
        for slot = 1, C.slotCountOf(api, bag, Run.MAX_SLOTS) do
            local held = C.readSlot(api, bag, slot, into)
            if held ~= nil and held.itemId == itemId then total = total + held.count end
        end
    end
    return total
end

-- `bags N` for the item the lane's last call named, read now; `bags ?` before any call or
-- where the read failed.
function Run.bagsCell()
    if Run.itemId == nil then return "bags ?" end
    local ok, count = pcall(Run.carried, Run.itemId)
    if not ok or type(count) ~= "number" then return "bags ?" end
    Run.bags = count
    return "bags " .. token(count)
end

function Run.log(name, cells, counted)
    local now = Run.now()
    if Run.t0 == nil then Run.t0 = now end
    local parts = { now ~= nil and Run.t0 ~= nil and ("%.2f"):format(now - Run.t0) or "?", name }
    for _, cell in ipairs(cells or {}) do parts[#parts + 1] = cell end
    if Run.inCall then parts[#parts + 1] = "in call" end
    if counted then parts[#parts + 1] = Run.bagsCell() end
    local lines = Run.lines
    lines[#lines + 1] = table.concat(parts, " ")
    if #lines > Run.MAX_LINES then
        table.remove(lines, 1)
        Run.dropped = Run.dropped + 1
    end
end

-- A created auction's id is not printed: whether the player's own list names it yet is,
-- beside how many the recording has heard.
function Run.createdCell(id)
    local plain = Run.number(id)
    if plain == nil then
        local cell = Run.cell(id)
        return "id=" .. ((cell == "secret" or cell == "absent") and cell or type(id))
    end
    local reader = BBB.ReadModernOwnedList
    if type(reader) ~= "function" then return "id own=?" end
    local ok, list = pcall(reader, Run.OWNED_CAP)
    if not ok or type(list) ~= "table" then return "id own=?" end
    for _, row in ipairs(list) do
        if type(row) == "table" and Run.number(row.auctionID) == plain then return "id own=yes" end
    end
    return "id own=no"
end

function Run.heard(event, ...)
    if not Run.on then return end
    if event == "BAG_UPDATE_DELAYED" then
        if Run.itemId == nil then return end
        local ok, count = pcall(Run.carried, Run.itemId)
        if ok and type(count) == "number" and count ~= Run.bags then
            Run.bags = count
            Run.log(Run.NAMES[event], { token(count) })
        end
        return
    end
    if Run.REFUSALS[event] then
        local addon = Run.cell((...))
        if addon ~= ADDON_NAME then return end
        return Run.log(Run.NAMES[event], { addon, Run.cell((select(2, ...))) })
    end
    if event == "AUCTION_HOUSE_AUCTION_CREATED" then
        Run.created = Run.created + 1
        return Run.log(Run.NAMES[event], { "#" .. Run.created, Run.createdCell((...)) }, true)
    end
    local cells = {}
    for i = 1, math.min(select("#", ...), Run.MAX_ARGS) do cells[i] = Run.cell((select(i, ...))) end
    Run.log(Run.NAMES[event] or token(event), cells, Run.COUNTED[event])
end

function Run.onEvent(_, event, ...)
    pcall(Run.heard, event, ...)
end

-- What the lane's call answered, as plain facts: `ok=` (false where it raised or was
-- refused), the lane's refusal word, whether the game asked for a second press, and whether it
-- answered nothing.
function Run.answer(ok, result)
    local cells = { "ok=" .. Run.cell(ok) }
    if type(result) == "string" then
        cells[#cells + 1] = "refusal=" .. Run.cell(result)
    elseif type(result) == "table" then
        if type(result.refusal) == "table" then
            cells[#cells + 1] = "refusal=" .. Run.cell(result.refusal.reason)
        end
        if result.needsConfirmation == true then cells[#cells + 1] = "confirm" end
        if result.unanswered == true then cells[#cells + 1] = "unanswered" end
    end
    return cells
end

-- The lane's two marks: `("call", itemId, quantity)` just before its post call and
-- `("answered", ok, result)` just after; every line between them is tagged `in call`.
function Run.mark(kind, first, second)
    if not Run.on then return end
    if kind == "call" then
        Run.inCall = false
        Run.itemId = Run.number(first)
        Run.log("call", { "item=" .. Run.cell(first), "q=" .. Run.cell(second) }, true)
        Run.inCall = true
    elseif kind == "answered" then
        Run.inCall = false
        Run.log("answered", Run.answer(first, second))
    end
end

-- The one function the lane calls. It answers nothing and never raises into the lane.
function Run.marker(...)
    pcall(Run.mark, ...)
end

function Run.clear()
    Run.lines, Run.dropped, Run.created = {}, 0, 0
    Run.t0, Run.itemId, Run.bags, Run.inCall = nil, nil, nil, false
end

function Run.say(self, text)
    self:Print("  " .. BBB.FormatLabel("PROBE_ROW", "%s: %s", "run", text))
end

function Run.start(self)
    if Run.on then return Run.say(self, "on") end
    if Run.frame == nil then
        local create = globalValue("CreateFrame")
        local made, frame = false, nil
        if type(create) == "function" then made, frame = pcall(create, "Frame") end
        if not made or type(frame) ~= "table" then return Run.say(self, "unreadable") end
        pcall(frame.SetScript, frame, "OnEvent", Run.onEvent)
        Run.frame = frame
    end
    local unknown = {}
    for _, name in ipairs(Run.EVENTS) do
        if not pcall(Run.frame.RegisterEvent, Run.frame, name) then unknown[#unknown + 1] = name end
    end
    Run.unknown = unknown
    Run.clear()
    local precise = globalValue("GetTimePreciseSec")
    if type(precise) == "function" then
        Run.clock, Run.clockName = precise, "precise"
    else
        Run.clock, Run.clockName = globalValue("GetTime"), "frame"
    end
    Run.on = true
    BBB.ProbeRunMark = Run.marker
    Run.say(self, #unknown > 0 and ("on · unknown=" .. table.concat(unknown, ",")) or "on")
end

function Run.stop(self)
    local frame = Run.frame
    if frame ~= nil then
        for _, name in ipairs(Run.EVENTS) do pcall(frame.UnregisterEvent, frame, name) end
    end
    Run.on = false
    Run.clear()
    if BBB.ProbeRunMark == Run.marker then BBB.ProbeRunMark = nil end
    Run.say(self, "off")
end

-- One header line (the addon, the client, whether the press of several is armed, the clock,
-- what the ring holds and dropped), then the lines packed as the probe packs its cells.
function Run.print(self)
    if not Run.on then return Run.say(self, "off") end
    if #Run.lines == 0 then return Run.say(self, "on · empty") end
    local build, iface = buildInfo()
    local unknown = #Run.unknown > 0 and (" · unknown=" .. table.concat(Run.unknown, ",")) or ""
    Run.say(self, ("v%s · build %s · interface %s · several=%s · clock=%s · held=%d · dropped=%d%s")
        :format(tostring(BBB.version), token(build), token(iface),
            token(BBB.AH_POST_SEVERAL_ENABLED == true), tostring(Run.clockName), #Run.lines,
            Run.dropped, unknown))
    emitCells(self, "run", Run.lines)
end

--- `/bbb probe run` (`word` ""), `run on` and `run off`, on Retail and WoW Forever; one line
--- elsewhere, registering nothing. False for any other word, so the command list answers it.
--- Never raises.
function BBB:ProbeRunCommand(word)
    if word ~= "" and word ~= "on" and word ~= "off" then return false end
    local read, offered = pcall(self.AHPostRetailOrForever, self)
    if not read or offered ~= true then
        Run.say(self, "not offered on this client")
        return true
    end
    local act = Run.print
    if word == "on" then act = Run.start elseif word == "off" then act = Run.stop end
    if not pcall(act, self) then Run.say(self, "unreadable") end
    return true
end

-- A copy of the descriptor table the probe runs (a transcribed list could not falsify
-- what it copies, and the live one would hand a caller the probe's own rows to edit).
BBB._seams.CapabilityProbeDescriptors = function()
    local function copy(value)
        if type(value) ~= "table" then return value end
        local out = {}
        for key, inner in pairs(value) do out[key] = copy(inner) end
        return out
    end
    return copy(PROBES)
end
