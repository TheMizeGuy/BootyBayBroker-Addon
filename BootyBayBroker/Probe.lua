-- `/bbb probe`: reads which functions, events and constants this client offers, prints them and
-- stores the result on this computer. It changes nothing in the game, and no restricted call may be
-- named here, not even in a comment; a test checks that.

local ADDON_NAME, BBB = ...

-- Lua 5.1 has it as a global; the fallback is for a host that does not.
local unpack = _G.unpack or table.unpack -- luacheck: ignore 143

-- ── Bounds ──────────────────────────────────────────────────────────────────
--
-- Past this, new refusals are dropped: the first one after a run is the one that matters.
local MAX_BLOCKED_ROWS = 20
-- A hooked getter can answer any length of text, so every string is cut to this.
local MAX_TOKEN_BYTES = 40

-- Bytes in one chat line.
local PROBE_LINE_MAX = 150
local SEPARATOR = " · "

local NO_ARGS = { n = 0 }

-- ── Reading the client without trusting it ──────────────────────────────────
--
-- Every read is pcall'd: another addon's metatable can sit on `_G` or any namespace, and an error
-- would cost the whole command.

-- Named, so that a pcall builds no closure.
local function readGlobal(name)
    return _G[name]
end

local function globalValue(name)
    local ok, value = pcall(readGlobal, name)
    if not ok then return nil end
    return value
end

--- Apart from `readGlobal`, because a namespace can raise on its own and that is reported
--- differently.
local function readMember(container, key)
    return container[key]
end

-- Another addon can leave a value that is no function, which would raise at the call.
local function callableVerdict(value)
    if value == nil then return "absent" end
    if type(value) ~= "function" then return type(value) end
    return "function"
end

-- Never translated, so that results from clients in different languages can be compared.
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
        -- NaN first: every comparison below would answer false.
        if value ~= value then return "nan" end
        if value == math.huge then return "inf" end
        if value == -math.huge then return "-inf" end
        -- `%d` is a C cast in Lua 5.1, so only int32 values take it.
        if value == math.floor(value) and value >= -2147483648 and value <= 2147483647 then
            return ("%d"):format(value)
        end
        return ("%.4g"):format(value)
    end
    return kind
end

-- Reads the success flag before counting, because a call that raised has no count, not 0. `select`
-- also counts a nil in the middle.
local function arityTail(ok, ...)
    if not ok then return nil end
    return select("#", ...)
end

-- How many values `f` returns; nil means it raised, never that it returned nothing.
local function probeArity(f, args)
    return arityTail(pcall(f, unpack(args, 1, args.n)))
end

-- `expect` is the documented count, where a page states one.
local function arityToken(n, expect, at)
    local where = at and ("@" .. at) or ""
    if expect and n ~= expect then
        return ("arity=%d%s(want %d)"):format(n, where, expect)
    end
    return ("arity=%d%s"):format(n, where)
end

-- Whether the call went through (nil where it raised) and its first two values. `args.n` is
-- explicit because `unpack` can stop at a nil.
local function probeCall(f, args)
    local ok, first, second = pcall(f, unpack(args, 1, args.n))
    if not ok then return nil end
    return true, first, second
end

-- ── Reading the mailbox without asking the server for it ────────────────────
--
-- The largest inbox any client holds: 50 mails on the legacy engine, 100 on the modern one.
local MAX_INBOX_WALK = 100

-- Nil where the count cannot be read; 0 is a real answer.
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

-- An ordinary mail has no invoice type, so reading only the first slot would report a fault on a
-- healthy mailbox.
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
--
-- How finely the client states `daysLeft` is undocumented, and the ledger needs it finer than five
-- minutes. Two readings a minute apart tell, so the first is kept for the session. The mail count
-- stands beside each, because slot 1 may hold another mail by then.
local DAYS_LEFT_INDEX = 7
local daysLeftAnchor

-- Return number `index`, and whether the call raised, which is not the same as too few returns.
local function tailValue(index, ok, ...)
    if not ok then return nil, true end
    if select("#", ...) < index then return nil, false end
    return (select(index, ...)), false
end

-- Six decimals: `token` keeps four figures, which cannot show one minute of a thirty-day mail.
local function daysToken(value)
    if value >= 1e6 or value <= -1e6 then return token(value) end
    return ("%.6f"):format(value)
end

-- ── The private frame ───────────────────────────────────────────────────────
--
-- Unnamed, because a named frame is a global any addon can take. Never the AceEvent frame, where a
-- plain registration would replace another module's callback.
local probeFrame

local function ensureFrame()
    if probeFrame then return probeFrame end
    local create = globalValue("CreateFrame")
    if type(create) ~= "function" then return nil end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    probeFrame = frame
    return probeFrame
end

-- `RegisterEvent` raises on an event the client does not know, so a registration that is undone at
-- once tests for it.
local function eventVerdict(name)
    local frame = ensureFrame()
    if not frame or type(frame.RegisterEvent) ~= "function" then return "unreadable" end
    local ok = pcall(frame.RegisterEvent, frame, name)
    if not ok then return "unknown" end
    pcall(frame.UnregisterEvent, frame, name)
    return "known"
end

-- ── The passive protection listener ─────────────────────────────────────────
--
-- These two events mean the client refused a call to protect itself from addons.
local PROTECTION_EVENTS = {
    "ADDON_ACTION_BLOCKED",
    "ADDON_ACTION_FORBIDDEN",
}

-- The stored record points at this table, so a later refusal reaches SavedVariables without another
-- run.
local blocked = {}
local protectionArmed
-- The newest refusal blamed on this addon, per call. Kept apart from the capped list, so that
-- refusals another addon causes cannot crowd out the answer to whether our own press was refused.
local ownNewest, ownActions = {}, 0
local MAX_OWN_ACTIONS = 32

local function onProtectionEvent(_, event, addon, action)
    -- Nil without `GetTime`; such a row passes every `since` filter.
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
    -- Another addon's refusals are kept too: they prove that the events arrive.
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

-- Safe to call again. Answers `{ [event] = "armed"|"unknown" }`, or nil without a frame.
function BBB:ArmProtectionListener()
    return armProtectionListener()
end

-- A copy of the newest refusal from `since` to `till` on the frame clock, both optional, or nil. The
-- second answer says the list was full by then, and then nil does not mean that nothing was refused.
function BBB:LastProtectionRefusal(since, till)
    local floor, ceiling, index = tonumber(since), tonumber(till), #blocked
    while ceiling ~= nil and index > 0 and (blocked[index].at or 0) > ceiling do index = index - 1 end
    local newest, full = blocked[index], index >= MAX_BLOCKED_ROWS
    if newest == nil then return nil, full end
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

--- Cuts a call name as the refusal rows do, so that a longer name still meets its row.
function BBB:ProtectionActionToken(value)
    return token(value)
end

-- The newest refusal of one of this addon's own `actions` not older than `since`, as a copy, or
-- nil. Refusals of other addons never crowd it out.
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

-- ── Which auction house this realm runs ─────────────────────────────────────
--
-- `BBB:AuctionGeneration()` gives the verdict. The client's own predicate is read beside it,
-- because "legacy, the client said so" and "legacy, the predicate is missing" are different facts.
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
    local verdict = "unknown"
    if type(self) == "table" and type(self.AuctionGeneration) == "function" then
        local ok, answer = pcall(self.AuctionGeneration, self)
        if ok and GENERATION_TOKENS[answer] then verdict = answer end
    end
    return verdict, evidence
end

-- Declared here because the descriptor handlers need it before its definition.
local guardedNumber

-- ── The descriptor table ────────────────────────────────────────────────────
--
-- Every name is a literal: names taken from data would let a file on disk choose what is read from
-- `_G`. `expect` comes from documentation or the game's own code, never from our reader. Only
-- `arity`, `call`, `mailArity` and `mailSample` call the function, always a pure getter; `function`
-- and `member` test presence, and `readout` asks this addon's own functions.
local PROBES = {
    { system = "client", kind = "constant", name = "WOW_PROJECT_ID", global = "WOW_PROJECT_ID" },
    { system = "client", kind = "constant", name = "WOW_PROJECT_MAINLINE",
        global = "WOW_PROJECT_MAINLINE" },
    { system = "client", kind = "function", name = "GetBuildInfo", global = "GetBuildInfo" },
    { system = "client", kind = "function", name = "GetCurrentRegion", global = "GetCurrentRegion" },
    { system = "client", kind = "function", name = "InCombatLockdown", global = "InCombatLockdown" },
    -- With this an addon can take an event away from every other addon.
    { system = "client", kind = "function", name = "GetFramesRegisteredForEvent",
        global = "GetFramesRegisteredForEvent" },

    -- Both generations are read, because the client exports both on every Classic build.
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
    -- Presence only: calling the first four would send a request to the server.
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
    -- Whether prices may carry copper on this realm; otherwise they are rounded to silver.
    { system = "auction", kind = "member", name = "C_AuctionHouse.SupportsCopperValues",
        ns = "C_AuctionHouse", member = "SupportsCopperValues" },
    { system = "auction", kind = "constant", name = "NUM_AUCTION_ITEMS_PER_PAGE",
        global = "NUM_AUCTION_ITEMS_PER_PAGE" },
    { system = "auction", kind = "frame", name = "AuctionFrame", global = "AuctionFrame" },
    { system = "auction", kind = "frame", name = "AuctionHouseFrame", global = "AuctionHouseFrame" },
    { system = "auction", kind = "call", name = "CanSendAuctionQuery()",
        global = "CanSendAuctionQuery", args = NO_ARGS, pair = true },
    { system = "auction", kind = "call", name = "C_AuctionHouse.IsThrottledMessageSystemReady()",
        ns = "C_AuctionHouse", member = "IsThrottledMessageSystemReady", args = NO_ARGS },
    -- The number of returns of the calls this addon unpacks.
    { system = "auction", kind = "arity", name = "GetNumAuctionItems(owner)",
        global = "GetNumAuctionItems", args = { "owner", n = 1 },
        expect = 2, source = "API_GetAuctionItemInfo related list" },
    { system = "auction", kind = "arity", name = "GetAuctionItemInfo(list,1)",
        global = "GetAuctionItemInfo", args = { "list", 1, n = 2 },
        expect = 18, source = "API_GetAuctionItemInfo" },
    { system = "auction", kind = "event", name = "AUCTION_ITEM_LIST_UPDATE" },
    { system = "auction", kind = "event", name = "AUCTION_OWNED_LIST_UPDATE" },
    { system = "auction", kind = "event", name = "OWNED_AUCTIONS_UPDATED" },
    { system = "auction", kind = "event", name = "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" },
    { system = "auction", kind = "event", name = "AUCTION_HOUSE_AUCTION_CREATED" },
    -- The client spells it with one L.
    { system = "auction", kind = "event", name = "AUCTION_CANCELED" },
    { system = "auction", kind = "event", name = "AUCTION_HOUSE_SCRIPT_DEPRECATED" },
    { system = "auction", kind = "event", name = "COMMODITY_PRICE_UPDATED" },
    { system = "auction", kind = "event", name = "ITEM_SEARCH_RESULTS_UPDATED" },
    -- Calculations over what the client already holds; none asks the server.
    { system = "auction", kind = "function", name = "CalculateAuctionDeposit",
        global = "CalculateAuctionDeposit" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.CalculateItemDeposit",
        ns = "C_AuctionHouse", member = "CalculateItemDeposit" },
    { system = "auction", kind = "member", name = "C_AuctionHouse.CalculateCommodityDeposit",
        ns = "C_AuctionHouse", member = "CalculateCommodityDeposit" },
    -- Not zero exactly when the auction has a bid.
    { system = "auction", kind = "member", name = "C_AuctionHouse.GetCancelCost",
        ns = "C_AuctionHouse", member = "GetCancelCost" },
    -- No `expect`: no page states how many values this returns.
    { system = "auction", kind = "arity", name = "CalculateAuctionDeposit(1)",
        global = "CalculateAuctionDeposit", args = { 1, n = 1 } },
    -- Whether this client has these decides if stacks can be posted in one batch.
    { system = "auction", kind = "event", name = "AUCTION_MULTISELL_START" },
    { system = "auction", kind = "event", name = "AUCTION_MULTISELL_UPDATE" },
    { system = "auction", kind = "event", name = "AUCTION_MULTISELL_FAILURE" },
    -- How a neutral house is told apart: the deposit rate (5 faction, 25 neutral; Retail has no
    -- getter) and the auctioneer's faction, nil for a goblin. Without an open house there is no
    -- `npc` unit.
    { system = "auction", kind = "function", name = "GetAuctionHouseDepositRate",
        global = "GetAuctionHouseDepositRate" },
    { system = "auction", kind = "call", name = "GetAuctionHouseDepositRate()",
        global = "GetAuctionHouseDepositRate", args = NO_ARGS },
    { system = "auction", kind = "call", name = "UnitFactionGroup(npc)",
        global = "UnitFactionGroup", args = { "npc", n = 1 } },
    -- WoW Forever has no deposit rate, so there the auctioneer and the place are read. A Forever
    -- name comes in two parts, so both returns are printed.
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
    -- What the addon made of those readings.
    { system = "auction", kind = "readout", name = "neutralHouse",
        method = "neutralHouse" },
    { system = "auction", kind = "readout", name = "houseKind", method = "houseKind" },
    { system = "auction", kind = "readout", name = "factionRead", method = "factionRead" },

    { system = "mail", kind = "function", name = "GetInboxNumItems", global = "GetInboxNumItems" },
    { system = "mail", kind = "function", name = "GetInboxHeaderInfo", global = "GetInboxHeaderInfo" },
    { system = "mail", kind = "function", name = "GetInboxInvoiceInfo", global = "GetInboxInvoiceInfo" },
    { system = "mail", kind = "function", name = "GetInboxItemLink", global = "GetInboxItemLink" },
    { system = "mail", kind = "constant", name = "ATTACHMENTS_MAX_SEND", global = "ATTACHMENTS_MAX_SEND" },
    { system = "mail", kind = "frame", name = "MailFrame", global = "MailFrame" },
    { system = "mail", kind = "arity", name = "GetInboxNumItems()",
        global = "GetInboxNumItems", args = NO_ARGS, expect = 2, source = "API_GetInboxNumItems" },
    -- Inbox data exists only while the mailbox is open. The header has fifteen returns, as the
    -- game's own MailFrame.lua unpacks, not the wiki's thirteen.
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

    -- Retail removed the old bank constants. There container `-1` is the keyring, not the bank.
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
    -- The older global, which the bag readers fall back to.
    { system = "bank", kind = "function", name = "GetContainerNumSlots", global = "GetContainerNumSlots" },
    { system = "bank", kind = "arity", name = "C_Container.GetContainerNumSlots(0)",
        ns = "C_Container", member = "GetContainerNumSlots", args = { 0, n = 1 },
        expect = 1, source = "API_C_Container.GetContainerNumSlots" },
    { system = "bank", kind = "frame", name = "BankFrame", global = "BankFrame" },
    { system = "bank", kind = "event", name = "BANKFRAME_OPENED" },
    { system = "bank", kind = "event", name = "BANK_TABS_CHANGED" },

    -- Asking for a tab is a server request, so that call is neither made nor named here.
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

    { system = "craft", kind = "member", name = "C_TradeSkillUI.GetAllRecipeIDs",
        ns = "C_TradeSkillUI", member = "GetAllRecipeIDs" },
    { system = "craft", kind = "member", name = "C_TradeSkillUI.GetRecipeInfo",
        ns = "C_TradeSkillUI", member = "GetRecipeInfo" },
    { system = "craft", kind = "member", name = "C_TradeSkillUI.IsTradeSkillReady",
        ns = "C_TradeSkillUI", member = "IsTradeSkillReady" },
    -- What `BBB:CraftOpenLine` names the open window with.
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
    -- No `expect`: the wiki states no returns for either.
    { system = "craft", kind = "arity", name = "GetTradeSkillInfo(1)",
        global = "GetTradeSkillInfo", args = { 1, n = 1 } },
    { system = "craft", kind = "arity", name = "GetCraftInfo(1)",
        global = "GetCraftInfo", args = { 1, n = 1 } },
    { system = "craft", kind = "frame", name = "TradeSkillFrame", global = "TradeSkillFrame" },
    { system = "craft", kind = "frame", name = "CraftFrame", global = "CraftFrame" },
    -- The events that can show a craft: the list changed, the window opened or closed, the cast
    -- ended.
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

    -- The junk sale, the one sale the client gives addons a call for, may exist only on some
    -- editions.
    { system = "vendor", kind = "function", name = "GetMerchantNumItems", global = "GetMerchantNumItems" },
    { system = "vendor", kind = "function", name = "GetMerchantItemInfo", global = "GetMerchantItemInfo" },
    { system = "vendor", kind = "function", name = "GetMerchantItemMaxStack",
        global = "GetMerchantItemMaxStack" },
    { system = "vendor", kind = "function", name = "GetNumBuybackItems", global = "GetNumBuybackItems" },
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

    -- ── The resolved read-outs ──────────────────────────────────────────────
    --
    -- What this addon made of the client's answers, not what the client offers.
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
    { system = "workflow", kind = "readout", name = "auctionPriceGrain",
        method = "auctionPriceGrain" },
    { system = "workflow", kind = "readout", name = "auctionPostState",
        method = "auctionPostState" },
    { system = "workflow", kind = "readout", name = "auctionCancelState",
        method = "auctionCancelState" },

    -- ── The ledger block ────────────────────────────────────────────────────
    --
    -- Without `GetServerTime` no ledger row gets a key; without `date` a row shows only its age.
    -- `CreateLine` draws the gold graph, and `GetCursorPosition` serves its hover.
    { system = "ledger", kind = "function", name = "GetServerTime", global = "GetServerTime" },
    { system = "ledger", kind = "function", name = "date", global = "date" },
    { system = "ledger", kind = "function", name = "GetCursorPosition",
        global = "GetCursorPosition" },
    { system = "ledger", kind = "widget", name = "Frame:CreateLine", widget = "CreateLine" },
    -- Compares return 7 with the session's first reading of it.
    { system = "ledger", kind = "mailSample", name = "GetInboxHeaderInfo(1).daysLeft",
        global = "GetInboxHeaderInfo", index = DAYS_LEFT_INDEX,
        source = "API_GetInboxHeaderInfo return 7" },
    -- From Mail.lua, the only reader of invoices, so that this and the Ledger footer agree.
    { system = "ledger", kind = "readout", name = "ledgerInvoiceState",
        method = "ledgerInvoice" },
}

-- How a descriptor reaches a function that will be called.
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

-- ── The resolved read-outs ──────────────────────────────────────────────────
--
-- Each asks this addon's own functions and answers one token, `absent` when there is none.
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
    auctionGeneration = function(self)
        local generation = guardedAccessor(self, "AuctionGeneration")
        local _, evidence = generationVerdict(self)
        if type(generation) ~= "string" then return "unreadable(" .. evidence .. ")" end
        return generation .. "(" .. evidence .. ")"
    end,
    -- The posting durations in hours, as the posting lane resolves them, because the documented
    -- tables disagree.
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
    -- Whether the open house is neutral, and whether scans keep it as a market of its own.
    neutralHouse = function(self)
        local neutral = guardedAccessor(self, "IsNeutralAuctionHouse")
        local keyed = guardedAccessor(self, "NeutralHouseKeyed")
        return ("neutral=%s/keyed=%s"):format(token(neutral), token(keyed))
    end,
    -- `unknown` is a house the scanner cannot name, or none open. `absent` off WoW Forever, the one
    -- edition whose scans depend on it.
    houseKind = function(self)
        if not onForever(self) or type(self.AuctionHouseKind) ~= "function" then
            return "absent"
        end
        local kind = guardedAccessor(self, "AuctionHouseKind")
        if kind == "faction" or kind == "neutral" then return kind end
        return "unknown"
    end,
    -- Whether this install has read a faction house on this build; only then may a scan refuse a
    -- house it cannot name.
    factionRead = function(self)
        if not onForever(self) or type(self.FactionHouseReadProven) ~= "function" then
            return "absent"
        end
        return guardedAccessor(self, "FactionHouseReadProven") == true and "proven" or "unproven"
    end,
    attachmentsMaxSend = function()
        return token(globalValue("ATTACHMENTS_MAX_SEND"))
    end,
    -- The generation stands beside it: `absent` is a fact about the client on a legacy house, about
    -- the realm on a modern one.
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
    -- The professions this character has against those whose window was read.
    professions = function(self)
        local state = guardedAccessor(self, "ProfessionsState")
        if type(state) ~= "table" then return "absent" end
        return ("lines=%s/known=%s/observed=%s/recipes=%s/consent=%s"):format(
            token(state.lines), token(state.linesKnown), token(state.observed),
            token(state.recipes), token(state.consent))
    end,
    -- ── The auctioning read-outs ─────────────────────────────────────────────
    --
    -- Counts and verdicts, never an amount of money: this record is made without asking for
    -- consent. The first is the smallest price step and what decided it.
    auctionPriceGrain = function(self)
        local fn = self.AHPostPriceGrain
        if type(fn) ~= "function" then return "absent" end
        local ok, grain, source = pcall(fn, self)
        if not ok then return "unreadable" end
        return ("grain=%s/source=%s"):format(token(grain), token(source))
    end,
    -- `posts` above one from a single press would be a fault; `latched` means the client has
    -- refused posting once.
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
    -- An owned-list read that lost out to another request answers with missing rows instead of an
    -- error; `refused` and `skips` show it.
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
    -- `api` stands first, because zero faults mean nothing without a reader. `tempSeen` are
    -- temporary invoices never booked, `noClock` rows without a server time to key them, `returns`
    -- expired auctions not matched yet, `waiting` invoices kept until the client names the realm.
    ledgerInvoice = function(self)
        local state = guardedAccessor(self, "MailInvoiceState")
        if type(state) ~= "table" then return "absent" end
        return ("api:%s/rows:%s/arityFaults:%s/tempSeen:%s/noClock:%s/returns:%s/refused:%s/waiting:%s")
            :format(token(state.api), token(state.rows), token(state.arityFaults),
                token(state.tempInvoicesSeen), token(state.unkeyableNoServerClock),
                token(state.returnsUnreconciled), token(state.refused),
                token(guardedAccessor(self, "HeldInvoiceCount")))
    end,
}

-- ── The craft read-out block ────────────────────────────────────────────────
--
-- Which crafting API is in use. Presence cannot tell, because the legacy globals stay on a client
-- that runs the modern system.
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
                out.liveness =
                    ("modern:%s/live:%s/legacy:%s/craftapi:%s/learned:%s/enum:%s")
                    :format(token(detail.modernPresent), token(detail.modernLive),
                        token(detail.legacyLive), token(detail.craftLive),
                        token(detail.learnedReadable), token(detail.enumerated))
                -- `none` means nothing was wrong; `absent` means the reader could not be asked.
                out.diagnostic = detail.diagnostic ~= nil
                    and token(detail.diagnostic) or "none"
            end
        end
    end
    local store = self.CraftSchematicStore
    if type(store) == "function" then
        local ok, banked = pcall(store, self)
        if ok and type(banked) == "table" then
            -- Zero rows on a client that has the API means its profession window was never opened.
            out.schematics = ("rows:%s/trunc:%s/owner:%s"):format(
                token(banked.count), token(banked.truncated),
                banked.owner ~= nil and "present" or "absent")
        end
    end
    -- Whether the open window was refused as another player's book, and on what evidence: a wrong
    -- refusal leaves the Crafting menu empty.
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

local CRAFT_READ_OUT_CELLS = { "readFamily", "liveness", "diagnostic", "schematics",
    "capture" }

-- ── The WoW: Forever block ──────────────────────────────────────────────────
--
-- What decides how a WoW Forever scan is keyed: the project id, the realm name (which becomes the
-- market's key), the region, the rule set, whether the legacy house is gone, and whether the house
-- treats stackable goods as commodities. Only local reads.

-- `Enum.ItemCommodityStatus`, spelled out for a client that has the getter without the enum.
local ITEM_COMMODITY_STATUS = { [0] = "Unknown", [1] = "Item", [2] = "Commodity" }

-- Other addons write to `_G` too, so the list is capped.
local FOREVER_GLOBAL_MAX = 12

-- Prints names and types, never a value: these names are found, so their values could be anything.
local FOREVER_GLOBAL_TOKENS = { "Ruleset", "Realmless", "GameMode" }

local function foreverGlobals()
    local found, truncated = {}, false
    -- One pcall for the whole pass: another addon's metatable can sit on `_G`.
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

-- Two readings, `<status>/<isCommodity>`: `GetItemCommodityStatus` is documented to take an item
-- location, so it may raise on a key, while `GetItemKeyInfo` takes the key.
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

-- The first return, or nil where the getter is absent or raised.
local function clientValue(name, ...)
    local f = globalValue(name)
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, ...)
    if not ok then return nil end
    return value
end

local function clientString(name, ...)
    local value = clientValue(name, ...)
    if type(value) ~= "string" then return nil end
    return value
end

-- What a call answered. A secret takes no operator, so it is named instead of read, and an answer of
-- nothing is told apart from a missing call.
local function answerToken(value)
    if type(value) == "nil" then return "nil" end
    if BBB.PlainValue(value) == nil then return "secret" end
    return token(value)
end

-- Constants.lua reads `IsHardcoreActive` to keep Hardcore characters on a market of their own. This
-- cell tells every way it can fail apart, because after a failure only the rules below decide.
local function foreverRules(member, ...)
    local rules = globalValue("C_GameRules")
    if rules == nil then return "no-namespace" end
    if type(rules) ~= "table" then return "namespace:" .. type(rules) end
    local read, f = pcall(readMember, rules, member)
    if not read then return "unreadable" end
    if type(f) ~= "function" then return callableVerdict(f) end
    local ok, value = pcall(f, ...)
    if not ok then return "raised" end
    return answerToken(value)
end

-- Which reading decided the upload region.
local function foreverRegionVia()
    local f = BBB.RegionVia
    if type(f) ~= "function" then return nil end
    local ok, via = pcall(f, BBB)
    if not ok or type(via) ~= "string" then return nil end
    return via
end

-- The realm id in the player's GUID.
local function foreverRealmId()
    local f = BBB.RegionRealmId
    if type(f) ~= "function" then return "hidden" end
    local ok, id = pcall(f, BBB)
    if not ok or type(id) ~= "number" then return "hidden" end
    return token(id)
end

-- The region of the game install, as the desktop app read it.
local function foreverAppRegion()
    local f = BBB.HelperClientRegion
    if type(f) ~= "function" then return "none" end
    local ok, region = pcall(f, BBB)
    if ok and type(region) == "string" then return token(region) end
    return "none"
end

-- Battle.net's region number for this account, by which ForeverRegion.lua tells Korea from Taiwan and
-- proves a Hardcore character's region.
local function foreverBattleNetRegion()
    local ns = globalValue("C_BattleNet")
    if type(ns) ~= "table" then return "no-namespace" end
    local read, f = pcall(readMember, ns, "GetGameAccountInfoByGUID")
    if not read then return "unreadable" end
    if type(f) ~= "function" then return callableVerdict(f) end
    local guid = BBB.PlainValue(clientValue("UnitGUID", "player"))
    if type(guid) ~= "string" then return "no-guid" end
    local ok, account = pcall(f, guid)
    if not ok then return "raised" end
    if type(account) ~= "table" then return answerToken(account) end
    local answered, id = pcall(readMember, account, "regionID")
    if not answered then return "unreadable" end
    return answerToken(id)
end

-- One of the three rules that name the ruleset (`ForeverRuleset`), with its number.
local function foreverRule(name)
    local enum = globalValue("Enum")
    local rules = type(enum) == "table" and enum.GameRule or nil
    local id = type(rules) == "table" and rules[name] or nil
    if type(id) ~= "number" then return "no-rule" end
    return foreverRules("IsGameRuleActive", id) .. "/" .. token(id)
end

local function foreverReadOut()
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
        battleNetRegion = here and foreverBattleNetRegion() or "n/a",
        faction = token(clientValue("UnitFactionGroup", "player")),
        hardcore = foreverRules("IsHardcoreActive"),
        ruleHardcore = foreverRule("HardcoreRuleset"),
        rulePvP = foreverRule("PvPRuleset"),
        ruleRP = foreverRule("RPRuleset"),
        gameMode = foreverRules("GetActiveGameMode"),
        legacyPredicate = foreverPresence("IsUsingLegacyAuctionClient"),
        legacyQuery = foreverPresence("QueryAuctionItems"),
        replicate = foreverMember("ReplicateItems"),
        -- A stackable trade good and a unique bound item: the two ends of the commodity question.
        commodity2589 = foreverCommodity(2589),
        commodity6948 = foreverCommodity(6948),
        rulesetGlobals = foreverGlobals(),
    }
end

local FOREVER_READ_OUT_CELLS = {
    "build", "projectId", "realm", "normalizedRealm", "regionId", "regionName", "regionVia",
    "realmId", "appRegion", "battleNetRegion", "faction", "hardcore", "ruleHardcore", "rulePvP",
    "ruleRP", "gameMode", "legacyPredicate", "legacyQuery", "replicate", "commodity2589",
    "commodity6948", "rulesetGlobals",
}

-- ── The loot sightings block (WoW Forever only) ─────────────────────────────
--
-- The getters Sightings.lua depends on. The spells are the gathering and opening ones.
local Loot = {
    SPELLS = { 2575, 2366, 8613, 921, 3365, 22810, 13262, 51005, 31252, 49383 },
}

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

-- Its returns are north, west, height and instance, so y comes before x.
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

-- The instance id is the eighth return of `GetInstanceInfo`.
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

-- Needs an open loot window. The GUID itself is never printed.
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

-- One handler per kind, answering one token. A test pins which kinds may call a client function.
local KINDS = {
    ["function"] = function(descriptor)
        return callableVerdict(globalValue(descriptor.global))
    end,
    --- `no-namespace` is a client without the system, `absent` one without this call.
    member = function(descriptor)
        local ns = globalValue(descriptor.ns)
        if ns == nil then return "no-namespace" end
        if type(ns) ~= "table" then return "namespace:" .. type(ns) end
        local ok, value = pcall(readMember, ns, descriptor.member)
        if not ok then return "unreadable" end
        return callableVerdict(value)
    end,
    constant = function(descriptor)
        return token(globalValue(descriptor.global))
    end,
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
    --- A missing frame means "cannot tell", never "closed".
    frame = function(descriptor)
        local frame = globalValue(descriptor.global)
        if frame == nil then return "absent" end
        if type(frame) ~= "table" then return type(frame) end
        if type(frame.IsShown) ~= "function" then return "unreadable" end
        local ok, shown = pcall(frame.IsShown, frame)
        if not ok then return "unreadable" end
        return shown and "shown" or "hidden"
    end,
    event = function(descriptor)
        return eventVerdict(descriptor.name)
    end,
    arity = function(descriptor)
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local n = probeArity(f, descriptor.args or NO_ARGS)
        if n == nil then return "raised" end
        return arityToken(n, descriptor.expect)
    end,
    --- `empty-mailbox` can also be a closed one: the client answers 0 for both.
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
    --- A method of a frame, never called. `unreadable` where no frame could be made, which says
    --- nothing about the client.
    widget = function(descriptor)
        local frame = ensureFrame()
        if not frame then return "unreadable" end
        local ok, value = pcall(readMember, frame, descriptor.widget)
        if not ok then return "unreadable" end
        return callableVerdict(value)
    end,
    --- Refuses a closed or empty mailbox, whose day count would be made up.
    mailSample = function(descriptor, self)
        -- A fault in the descriptor, not a refusal by the client.
        if type(descriptor.index) ~= "number" then return "unprobed" end
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local held = inboxCount()
        if held == nil then return "no-mailbox" end
        if held == 0 then return "empty-mailbox" end
        local raw, raised = tailValue(descriptor.index, pcall(f, 1))
        if raised then return "raised" end
        local value = tonumber(raw)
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
        -- The first reading is kept, so every later run reports against it.
        local elapsed = (at and daysLeftAnchor.at) and (at - daysLeftAnchor.at) or nil
        return ("first=%s/then=%s/after=%s/delta=%s/held=%d:%d"):format(
            daysToken(daysLeftAnchor.value), daysToken(value), token(elapsed),
            daysToken(value - daysLeftAnchor.value), daysLeftAnchor.held, held)
    end,
    --- `pair` prints both returns.
    call = function(descriptor)
        local f = resolveCallable(descriptor)
        if type(f) ~= "function" then return "absent" end
        local ok, first, second = probeCall(f, descriptor.args or NO_ARGS)
        if not ok then return "raised" end
        if descriptor.pair then return token(first) .. "," .. token(second) end
        return token(first)
    end,
    readout = function(descriptor, self)
        local reader = READOUTS[descriptor.method]
        if type(reader) ~= "function" then return "unprobed" end
        if type(self) ~= "table" then return "unreadable" end
        local ok, verdict = pcall(reader, self)
        if not ok or type(verdict) ~= "string" then return "unreadable" end
        return verdict
    end,
}

-- One row that raises costs only its own line.
local function runDescriptor(descriptor, self)
    local handler = KINDS[descriptor.kind]
    if not handler then return "unprobed" end
    local ok, verdict = pcall(handler, descriptor, self)
    if not ok or type(verdict) ~= "string" then return "raised" end
    return verdict
end

-- The system's name leads every line, continued ones included.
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
-- The success flag is read first, because pcall's error message is a string too and would be stored
-- as a realm key.
local function guardedString(self, method, ...)
    local f = self[method]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self, ...)
    if not ok or type(value) ~= "string" then return nil end
    return value
end

-- Read live: a probe reports what the client answers now, not what was remembered at load. WoW
-- Forever ships several builds under one patch number, so there the build's own number follows it.
local function buildInfo(self)
    local f = globalValue("GetBuildInfo")
    if type(f) ~= "function" then return nil, nil end
    local ok, patch, build, _, iface = pcall(f)
    if not ok then return nil, nil end
    patch, build, iface = BBB.PlainValue(patch), BBB.PlainValue(build), BBB.PlainValue(iface)
    if guardedString(self, "GetGameVersion") == "forever"
        and type(patch) == "string" and patch:find("^%d+%.%d+%.%d+$")
        and type(build) == "string" and build:find("^%d+$") then
        patch = patch .. "." .. build
    end
    return patch, tonumber(iface)
end

-- Nil where the method is absent, raised or not finite.
function guardedNumber(self, method)
    local f = self[method]
    if type(f) ~= "function" then return nil end
    local ok, value = pcall(f, self)
    if not ok or type(value) ~= "number" then return nil end
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

-- Shared with `/bbb verify`, so that both commands print the same. Values are raw, so each caller
-- cuts them; nil where the client could not answer.
function BBB:CapabilityIdentity()
    local buildVersion, iface = buildInfo(self)
    -- With no realm known the data key would carry a placeholder.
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

local function identityBlock(self)
    local ok, id = pcall(self.CapabilityIdentity, self)
    if not ok or type(id) ~= "table" then return {} end
    return id
end

-- Replaces the stored record. Nil where no database could be reached.
local function storeRecord(self, record)
    if type(self.GlobalTable) ~= "function" then return nil end
    local ok, store = pcall(self.GlobalTable, self, "probe")
    if not ok or type(store) ~= "table" then return nil end
    for key in pairs(store) do store[key] = nil end
    for key, value in pairs(record) do store[key] = value end
    return true
end

-- Must not raise: nothing catches an error in the slash handler.
function BBB:RunCapabilityProbe()
    -- Before the run, so that a refusal the run causes is caught.
    local armed = armProtectionListener()

    -- Action families register only when first asked; without this the block would report a fresh
    -- session as a client that lacks them.
    if type(self.EnsureActionAdapters) == "function" then
        pcall(self.EnsureActionAdapters, self)
    end

    local id = identityBlock(self)
    local buildVersion, iface = id.build, id.interface
    local generation, evidence = generationVerdict(self)
    local dataKey, faction, gameVersion =
        token(id.realm), token(id.faction), token(id.gameVersion)
    -- The printed version also shows a reading that could not be placed. The stored `gameVersion`
    -- stays the plain name, which other code compares.
    local versionToken = guardedString(self, "GameVersionToken", true) or gameVersion

    local order, grouped, systems = {}, {}, {}
    for _, descriptor in ipairs(PROBES) do
        local verdict = runDescriptor(descriptor, self)
        local cells = grouped[descriptor.system]
        if not cells then
            cells = {}
            grouped[descriptor.system] = cells
            systems[descriptor.system] = {}
            order[#order + 1] = descriptor.system
        end
        cells[#cells + 1] = descriptor.name .. "=" .. verdict
        systems[descriptor.system][descriptor.name] = verdict
    end

    self:Print(BBB.LocaleLabel("PROBE_HEADER",
        "Capability probe: it reads this client and changes nothing."))
    self:Print(BBB.FormatLabel("PROBE_IDENTITY",
        "v%s · %s · build %s · interface %s · project %s · key %s · faction %s",
        tostring(BBB.version), token(versionToken), token(buildVersion), token(iface),
        token(id.projectId), dataKey, faction))
    self:Print(BBB.FormatLabel("PROBE_GENERATION",
        "auction generation: %s (IsUsingLegacyAuctionClient: %s)", generation, evidence))
    -- Printed right after the first craft block, because the two are read together.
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
    -- Stored either way, so printed either way.
    if not craftEmitted then emitCells(self, "craftread", craftCells) end

    -- Printed even when empty: "nothing was blocked" is an answer too.
    local blockedCells = {}
    for _, name in ipairs(PROTECTION_EVENTS) do
        blockedCells[#blockedCells + 1] = name .. "=" .. ((armed and armed[name]) or "unreadable")
    end
    for _, row in ipairs(blocked) do
        blockedCells[#blockedCells + 1] = row.event .. ":" .. row.addon .. ":" .. row.action
    end
    emitCells(self, "protection", blockedCells)

    -- Last and in one piece, so that it can be copied alone.
    local forever = foreverReadOut()
    local foreverCells = {}
    for _, key in ipairs(FOREVER_READ_OUT_CELLS) do
        foreverCells[#foreverCells + 1] = key .. "=" .. forever[key]
    end
    emitCells(self, "forever", foreverCells)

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
        craftread = craft,
        forever = forever,
        sightings = sightings,
        -- The live table, so that later refusals reach the saved file too.
        blocked = blocked,
    })

    -- SavedVariables are written only on /reload, logout or exit.
    self:Print(stored
        and BBB.LocaleLabel("PROBE_RECORDED",
            "Copy the lines above to report them; /reload or logging out"
            .. " also saves them to SavedVariables.")
        or BBB.LocaleLabel("PROBE_NOT_RECORDED",
            "Copy the lines above to report them."
            .. " This client could not store the record."))
end

-- ── The post run recorder (`/bbb probe run`) ────────────────────────────────
--
-- What the game says around a post, one timed line per event. Nothing is registered before `on`,
-- and the lines are never saved. The post lane marks its call through `BBB.ProbeRunMark`, which
-- exists only while recording.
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
    -- Lines that end with how many of the posted item the bags still hold.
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

-- Only `type` may touch the value before `PlainValue` has cleared it: a secret raises in any other
-- use.
function Run.cell(value)
    if type(value) == "nil" then return token(nil) end
    local plain = value
    if type(BBB.PlainValue) == "function" then plain = BBB.PlainValue(value) end
    if type(plain) == "nil" then return "secret" end
    return token(plain)
end

-- A finite plain number, or nil for anything else, a secret included.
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

-- May raise; its caller contains it.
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

-- `?` before any call, or where the bags could not be read.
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

-- Prints whether the player's own list names the new auction yet, not its id.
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

-- `ok` is false where the call raised or was refused; `confirm` means the game asked for a second
-- press.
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

-- `("call", itemId, quantity)` just before the post and `("answered", ok, result)` just after;
-- lines in between are tagged `in call`.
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

-- The post lane calls this, so it must never raise.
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

function Run.print(self)
    if not Run.on then return Run.say(self, "off") end
    if #Run.lines == 0 then return Run.say(self, "on · empty") end
    local build, iface = buildInfo(self)
    local unknown = #Run.unknown > 0 and (" · unknown=" .. table.concat(Run.unknown, ",")) or ""
    Run.say(self, ("v%s · build %s · interface %s · several=%s · clock=%s · held=%d · dropped=%d%s")
        :format(tostring(BBB.version), token(build), token(iface),
            token(BBB.AH_POST_SEVERAL_ENABLED == true), tostring(Run.clockName), #Run.lines,
            Run.dropped, unknown))
    emitCells(self, "run", Run.lines)
end

--- `/bbb probe run`, `run on` and `run off`. False for any other word, so that the command list
--- answers it.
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

-- A copy, so that a caller cannot change the rows the probe runs.
BBB._seams.CapabilityProbeDescriptors = function()
    local function copy(value)
        if type(value) ~= "table" then return value end
        local out = {}
        for key, inner in pairs(value) do out[key] = copy(inner) end
        return out
    end
    return copy(PROBES)
end
