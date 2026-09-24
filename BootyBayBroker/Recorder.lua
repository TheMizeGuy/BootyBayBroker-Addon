-- Recorder.lua — `/bbb record`, the in-client evidence recorder (story ES-HVR-14).
--
-- WHAT IT IS FOR. The owner's in-client checklist converts a hypothesis document
-- (docs/research/wow-api-capability-matrix-20260825.md) into evidence, and every step
-- that converts a cell needs the same line: which client function was called, with
-- how many arguments and what they were, what came back, which events followed and
-- how long after, and what the client said in chat. Typed by hand that is forty
-- `/dump` macros a session, transcribed under time pressure, at an auctioneer, with
-- real money moving. This records it instead: `/bbb record on`, perform the step,
-- `/bbb record dump`, paste the block back.
--
-- WHY IT IS ITS OWN FILE, and this is a correctness requirement rather than tidiness.
-- The read-only probe (Probe.lua) may not NAME a restricted client call anywhere —
-- not in code, not in a comment — and `test_probe.lua` runs that grep mechanically.
-- A post-hook recorder must name every symbol it hooks, because the client's own
-- installer takes the name as a string. The two rules are unsatisfiable in one file,
-- so there are two files carrying two DIFFERENT assertions: the probe's absolute
-- absence, and this file's POSITION rule —
--
--     every restricted name here lives inside a double-quoted string literal, at
--     least one of which is an argument of the client's own hook installer, and
--     none is ever a call site.
--
-- `test_action_recorder.lua` asserts exactly that over the whole file, comments
-- included, with a negative control in both directions. A quoted name cannot be
-- invoked, indexed or assigned, which is the property the probe's absence buys,
-- expressed over a file that cannot have it. The runtime half is the same tripwire
-- proof the probe uses: a stub under every restricted name, a full session driven
-- over the top of it, and none of them may fire.
--
-- THE MECHANISM OBSERVES AND CANNOT ACT. A secure post-hook runs AFTER the client's
-- own call with the same arguments; it cannot block it, alter it, substitute it, or
-- call it. That is what makes it legal in a diagnostic and it is also the limit: a
-- post-hook is handed the call's ARGUMENTS and never its return values, it sees
-- nothing a player types by hand, and a call that RAISES never reaches the hook at
-- all. All three gaps are stated in the record rather than filled with a guess —
-- `ret` reads `unobserved` — and the checklist prints a hand-run `/dump` macro for
-- the steps that need what a hook cannot see.
--
-- THE INSTALL BLOCK IS WRITTEN OUT ONE SYMBOL AT A TIME, on purpose. A loop over a
-- table of names would be shorter and would put every restricted symbol somewhere
-- other than a hook argument, which is the one position this file's safety argument
-- allows. The repetition IS the proof. Each family installs inside its own pcall, so
-- a client that refuses one install costs that family's block and not the command.
--
-- THE STORE IS THE ONE PLACE IN THIS ADDON THAT HOLDS VERBATIM CLIENT VALUES, so its
-- bounds are explicit rather than inherited: a ring of MAX_RECORD_ROWS rows, a byte
-- cap on every field, and a `dropped` counter so a long session shows a short tail
-- instead of hiding one. A SavedVariables file is ONE Lua chunk sharing an 18-bit
-- constant table, and a lane with no ceiling is a lane that one day costs the whole
-- file its ability to compile.
--
-- IT UPLOADS NOTHING AND JOINS NO CONSENT LANE. The transcript describes the CLIENT'S
-- API surface and the owner's own actions on their own account; there is no lane for
-- it, and adding one would be a new lane with its own consent (ADR 0022 D5). It is
-- local, it is bounded, and it is written to disk by the same rule everything else
-- here is: SavedVariables flush only on /reload, logout or quit.
--
-- NOT IN THE HELP LIST, deliberately, for the reason the probe arm gives: every row
-- there is a command a player has a reason to type, and this one answers a raw call
-- transcript for a checklist.

local ADDON_NAME, BBB = ...

-- ── Bounds ──────────────────────────────────────────────────────────────────
--
-- Spelled here as file-locals rather than as namespace fields: these are the record's
-- own ceilings and nothing off-disk may widen them. The store's shape is
-- `docs/specs/economy-suite/08-harness-verification-release.md` § 5.1b.
local MAX_RECORD_ROWS = 200
local MAX_CALL_BYTES = 40
local MAX_ARGS_BYTES = 160
local MAX_RET_BYTES = 160
local MAX_EVENT_BYTES = 80
-- One rendered argument's own cap, before the joined list meets MAX_ARGS_BYTES. A
-- client (or an addon that hooked a getter ahead of us) can answer a megabyte, and
-- capping only the join would let one argument crowd out every other.
local MAX_ARG_BYTES = 40
-- How many of a call's arguments are rendered. Beyond this the list ends in an
-- ellipsis: `arity` already states how many there were, so the row stays honest
-- about what it did not keep.
local MAX_ARGS_RENDERED = 8

-- One rendered chat line's ceiling, in bytes, and the same argument the probe makes
-- about its own: WoW's chat frame wraps a long line into a wall with no hierarchy,
-- and a wrapped wall is exactly what a transcriber cannot read off. Cells are packed
-- up to this and then a new line starts, with the row number leading every line so a
-- continuation is never orphaned.
local RECORD_LINE_MAX = 150
local SEPARATOR = " · "

-- What a post-hook can say about a return value. A constant rather than an omission,
-- because "the mechanism cannot see this" and "the client answered nothing" are
-- different facts and the checklist branches on which one it is looking at.
local RET_UNOBSERVED = "unobserved"

-- ── Session state ───────────────────────────────────────────────────────────
--
-- `rows` is the LIVE table the stored record references, so an append reaches
-- SavedVariables at the next flush with no second command — the same shape the
-- probe's refusal list takes, and for the same reason.
local rows = {}
local dropped = 0
local recording = false
-- Whether a session has been OPENED this login, which is a different question from
-- whether one is running now. A dump with no session at all sends the owner to `on`;
-- a dump of a session that recorded nothing prints the block, because "the step was
-- performed and no hooked symbol fired" is the observation half the checklist steps
-- are looking for and an empty-handed sentence would hide it.
local sessionOpened = false
local recordStore = nil
local startedAt = nil
local startedFrame = nil
-- Hooks cannot be removed once installed, which is a property of the client's
-- installer and not a shortcut here: `off` therefore stops RECORDING rather than
-- unhooking, and every hook checks that flag before it does anything at all.
local hooksInstalled = false
local recorderFrame = nil
local eventsArmed = false

-- ── Reading the client without trusting it ──────────────────────────────────
--
-- Every read is pcall'd. `_G` and any namespace table can carry a metatable another
-- addon installed, so even an index can raise — and this file is reached from the one
-- slash handler AceConsole does NOT wrap, where a raise costs the whole command.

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

--- Whether the client publishes `name` as a callable global. Asked BEFORE every
--- install because the client's own hook installer asserts its target is a function
--- and raises otherwise — Blizzard has withdrawn auction APIs from a client before,
--- so "the symbol is simply not there" is a shape that happens.
local function hookableGlobal(name)
    return type(globalValue(name)) == "function"
end

--- The namespace half. A modern client publishes the auction, container and trade
--- skill write surfaces as MEMBERS of a table rather than as globals, so a recorder
--- that only watched `_G` would record nothing at all on the flavor with the most
--- moving parts.
local function hookableMember(container, key)
    if type(container) ~= "table" then return false end
    local ok, value = pcall(readMember, container, key)
    return ok and type(value) == "function"
end

--- Any client-answered string, capped and stripped of the `|` that would otherwise
--- smuggle a UI escape into a line the owner is about to paste into a document.
--- Routed through the shipped helper, with a local mirror for a build that somehow
--- loaded this file without Constants.lua.
local function safe(text, limit)
    if type(BBB.SafeEcho) == "function" then
        local ok, value = pcall(BBB.SafeEcho, text, limit)
        if ok and type(value) == "string" then return value end
    end
    local plain = (tostring(text or ""):gsub("|", ""))
    if #plain > limit then plain = plain:sub(1, limit) end
    return plain
end

-- What a SECRET value renders as. Retail 12.x marks some event payloads secret for
-- tainted code, and a secret raises on comparison, arithmetic and string work — all
-- three of which the renderer below does. The client's own predicate is asked
-- first, and the fact that a value was secret is itself the evidence line.
local SECRET_TOKEN = "secret"

local function isSecret(value)
    local predicate = globalValue("issecretvalue")
    if type(predicate) ~= "function" then return false end
    local ok, secret = pcall(predicate, value)
    -- A predicate that raises cannot vouch for the value, so it is not read either.
    return not ok or secret == true
end

--- A client-answered value as a stable, transcribable token. Deliberately NOT prose
--- and deliberately not translated: the owner pastes these into an evidence file and
--- a later reader diffs two runs, so `true`, `nil`, `18` and `nan` have to mean the
--- same thing in every locale.
local function token(value)
    if value == nil then return "nil" end
    if isSecret(value) then return SECRET_TOKEN end
    local kind = type(value)
    if kind == "boolean" then return value and "true" or "false" end
    if kind == "number" then
        -- NaN first: it is the one number not equal to itself, so every comparison
        -- below would answer false and `%d` would render garbage.
        if value ~= value then return "nan" end
        if value == math.huge then return "inf" end
        if value == -math.huge then return "-inf" end
        -- `%d` is a C cast on the 5.1-family VMs this runs on, so it is given only
        -- values that fit one.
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
    -- A table, a function or userdata renders as its KIND. The alternative is
    -- `tostring`, which answers an address that means nothing in a pasted document
    -- and differs between two runs of the same step.
    return kind
end

--- The frame clock, which is the only sub-second one a client publishes. The wall
--- clock stamps when the session STARTED; offsets within it are measured here,
--- because "the event fired 0.4 s after the call" is the half of the evidence line a
--- one-second wall clock cannot express.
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

--- Seconds to one decimal, as a string. The record keeps a number; every RENDERED
--- offset goes through this so two runs of one step are diffable line for line.
local function tenths(seconds)
    return ("%.1f"):format(math.floor((tonumber(seconds) or 0) * 10 + 0.5) / 10)
end

-- ── The ring ────────────────────────────────────────────────────────────────

--- Append one row, dropping the OLDEST where the ring is full. Oldest rather than
--- newest, and that is the opposite of the probe's refusal list on purpose: a probe
--- wants the FIRST refusal after a run, while a checklist step wants the rows closest
--- to the outcome it is explaining.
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

--- One observed call. Total by contract: it runs inside the CLIENT'S own call frame
--- (a post-hook is invoked from wherever the game called the function), so a raise
--- here would propagate into Blizzard's or another addon's stack. Nothing in it can
--- raise — every read is a local, every string goes through `safe` — and the flag
--- test is first so a stopped recorder costs one comparison.
local function recordCall(call, ...)
    if not recording then return end
    local arity = select("#", ...)
    appendRow({
        t = elapsed(),
        call = safe(call, MAX_CALL_BYTES),
        arity = arity,
        args = joinArgs(arity, ...),
        ret = safe(RET_UNOBSERVED, MAX_RET_BYTES),
    })
end

--- The hook installed under one symbol. A closure per symbol rather than one shared
--- handler, because a post-hook is told the call's arguments and never which function
--- it was hooked to — the name has to be captured at the install site or it is lost.
local function noteFor(call)
    return function(...)
        recordCall(call, ...)
    end
end

-- ── The event half ──────────────────────────────────────────────────────────
--
-- The matrix's evidence line asks which events followed a call, how long after, and
-- what the client said in chat. This is a bounded watch list on a private frame,
-- armed only while a session is running.
--
-- The two protection refusals are deliberately ABSENT from it. Probe.lua owns the
-- session's ONE protection listener and publishes an accessor for it precisely so
-- several surfaces cannot disagree about whose refusal a refusal was; this file arms
-- that listener and READS it at dump time rather than opening a rival channel.
local WATCHED_EVENTS = {
    "AUCTION_HOUSE_AUCTION_CREATED",
    "AUCTION_MULTISELL_START",
    "AUCTION_MULTISELL_UPDATE",
    "AUCTION_MULTISELL_FAILURE",
    "AUCTION_OWNED_LIST_UPDATE",
    "MAIL_SEND_SUCCESS",
    "MAIL_FAILED",
    "MAIL_INBOX_UPDATE",
    "ITEM_LOCK_CHANGED",
    "BAG_UPDATE_DELAYED",
    "TRADE_SKILL_UPDATE",
    "CRAFT_UPDATE",
    "UI_ERROR_MESSAGE",
    "UI_INFO_MESSAGE",
    "CHAT_MSG_SYSTEM",
}

--- One observed event. It stamps the newest row when that row has no event yet — the
--- FIRST event after a call is the one that explains it — and otherwise takes a row
--- of its own, because an event with no call in front of it is evidence too (the
--- client's own error text for a step the player performed by hand).
local function recordEvent(event, ...)
    if not recording then return end
    local now = elapsed()
    local newest = rows[#rows]
    if type(newest) == "table" and (newest.ev == nil or newest.ev == "") then
        newest.ev = safe(token(event) .. "+" .. tenths(now - (newest.t or now)),
            MAX_EVENT_BYTES)
        return
    end
    local arity = select("#", ...)
    appendRow({
        t = now,
        call = safe(token(event), MAX_CALL_BYTES),
        arity = arity,
        args = joinArgs(arity, ...),
        ret = safe(RET_UNOBSERVED, MAX_RET_BYTES),
    })
end

local function onRecorderEvent(_, event, ...)
    recordEvent(event, ...)
end

--- The private frame, created once per session and reused. A client that publishes
--- no CreateFrame loses the event column and keeps the call transcript, which is the
--- row-level degradation every diagnostic here is held to.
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
    -- Each registration in its OWN pcall: the client raises for an event this build
    -- does not know (it has since 8.0.1), and the watch list spans every flavor, so a
    -- name one of them has never heard of must cost its own row and not the rest.
    for _, name in ipairs(WATCHED_EVENTS) do
        pcall(frame.RegisterEvent, frame, name)
    end
    eventsArmed = true
    return true
end

local function disarmEvents()
    if not eventsArmed then return end
    local frame = recorderFrame
    eventsArmed = false
    if not frame or type(frame.UnregisterEvent) ~= "function" then return end
    for _, name in ipairs(WATCHED_EVENTS) do
        pcall(frame.UnregisterEvent, frame, name)
    end
end

-- ── The hooks ───────────────────────────────────────────────────────────────
--
-- One line per symbol, each naming it exactly where this file is allowed to: as an
-- argument of the client's own hook installer. Grouped by family so a client that
-- refuses one install costs that family's block alone.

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
    -- The two the legacy client spells as bare globals and a modern one does not.
    -- Both spellings are hooked because the discriminator is a RUNTIME property: a
    -- recorder that picked one by flavor would encode the very table the program
    -- forbids.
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
        hooksecurefunc("TakeInboxItem", noteFor("TakeInboxItem"))
    end
    if hookableGlobal("TakeInboxMoney") then
        hooksecurefunc("TakeInboxMoney", noteFor("TakeInboxMoney"))
    end
    if hookableGlobal("AutoLootMailItem") then
        hooksecurefunc("AutoLootMailItem", noteFor("AutoLootMailItem"))
    end
    if hookableGlobal("DeleteInboxItem") then
        hooksecurefunc("DeleteInboxItem", noteFor("DeleteInboxItem"))
    end
    if hookableGlobal("CheckInbox") then
        hooksecurefunc("CheckInbox", noteFor("CheckInbox"))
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
    -- The destroy family's modern route: a salvage recipe consuming the stack it
    -- targets, on the same namespace (live and Forever).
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

--- Install every family's hooks, once per session. Hooks survive `off` because the
--- client's installer has no removal side; the recording flag is what gates them.
local function installHooks()
    if hooksInstalled then return end
    for _, install in ipairs(INSTALLERS) do
        pcall(install)
    end
    hooksInstalled = true
end

-- ── The record ──────────────────────────────────────────────────────────────

--- Ask one of this addon's own accessors for a string, without trusting the answer.
--- `pcall`'s second return is the VALUE on success and the ERROR MESSAGE on failure,
--- and an error message is a string — so the success flag is read first and
--- separately, in the one place it can still be told apart from the value.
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

--- The identity block a transcript is worthless without: an evidence line that cannot
--- be attributed to a client is not evidence. Composed as one string because it is
--- stored as one field and printed as one line.
local function identityText(self)
    local version, iface = nil, nil
    local info = globalValue("GetBuildInfo")
    if type(info) == "function" then
        local ok, build, _, _, tocVersion = pcall(info)
        if ok then
            version = build
            iface = tonumber(tocVersion)
        end
    end
    return BBB.FormatLabel("RECORD_IDENTITY",
        "v%s · build %s · interface %s · project %s · key %s",
        tostring(BBB.version), token(version), token(iface),
        token(globalValue("WOW_PROJECT_ID")), token(guardedString(self, "GetDataKey")))
end

-- Replace the stored record, never append to it: a session describes THIS client
-- now, and a second `on` must not double the section's size. The row table is stored
-- BY REFERENCE, so an append after this point lands in the persisted record with no
-- second invocation — the same fix the probe's refusal list carries. Answers
-- whether the record was stored, and false where no database could be reached.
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

-- Pack `name=value` cells into chat lines no wider than RECORD_LINE_MAX bytes. The
-- row number leads every line, continuations included, so a transcriber reading a
-- wrapped block never has to look upward to know which call a cell belongs to. A
-- single cell wider than the budget is cut to fit: the STORED field keeps its own
-- (larger) cap, and the line that cannot be read is worth less than the one that can.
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
    if row.ev then cells[#cells + 1] = "ev=" .. row.ev end
    return cells
end

-- ── The three verbs ─────────────────────────────────────────────────────────

local function startRecording(self)
    -- The whole mechanism is one client function. Where it is absent the command has
    -- to fail VISIBLY and hand the owner the fallback the checklist prints, because
    -- the step still has to be answered on that client.
    if type(globalValue("hooksecurefunc")) ~= "function" then
        self:Print(BBB.LocaleLabel("RECORD_UNSUPPORTED",
            "unsupported: this client publishes no secure post-hook, so nothing can"
            .. " be recorded."))
        self:Print(BBB.LocaleLabel("RECORD_FALLBACK",
            "run the checklist's hand-typed /dump macro for this step instead."))
        return
    end
    if recording then
        self:Print(BBB.LocaleLabel("RECORD_ALREADY_ON",
            "already recording — /bbb record dump prints what has been seen so far."))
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
    -- The session's ONE protection listener is Probe.lua's. Arming it here means a
    -- refusal provoked by the step being recorded is captured on the shipped channel
    -- and read back at dump time, rather than by a rival listener that would give a
    -- second answer to "whose refusal was that".
    if type(self.ArmProtectionListener) == "function" then
        pcall(self.ArmProtectionListener, self)
    end
    armEvents()

    self:Print(BBB.LocaleLabel("RECORD_ON",
        "recording this client's calls — perform the step, then /bbb record dump."))
    if not stored then
        self:Print(BBB.LocaleLabel("RECORD_NOT_STORED",
            "this client could not store the record, so the dump is the only copy."))
    end
end

local function stopRecording(self)
    recording = false
    disarmEvents()
    self:Print(BBB.LocaleLabel("RECORD_OFF",
        "recording stopped; /bbb record dump still prints what was seen."))
end

local function dumpRecording(self)
    if not sessionOpened then
        self:Print(BBB.LocaleLabel("RECORD_EMPTY",
            "nothing recorded yet — /bbb record on, perform the step, then dump."))
        return
    end

    self:Print(BBB.FormatLabel("RECORD_HEADER",
        "action recorder — %d rows, %d dropped, %s seconds",
        #rows, dropped, tenths(elapsed())))
    self:Print("  " .. identityText(self))
    for index, row in ipairs(rows) do
        emitRow(self, index, rowCells(row))
    end

    -- The refusal channel, read rather than owned. "Nothing was refused" is itself
    -- the observation a protection experiment goes looking for, so the line prints
    -- either way.
    --
    -- FLOORED AT THIS SESSION'S START. The channel is the whole login's, so its
    -- newest row can predate `record on` — a refusal an earlier session provoked,
    -- or another addon's from before the step began — and the checklist turns this
    -- line into an evidence cell that gates a money-moving adapter. A refusal from
    -- outside the recording is not this step's.
    --
    -- And a FULL record is not "nothing": past its cap the channel keeps no new
    -- row, so a refusal inside this session had nowhere to go. That case says it
    -- cannot tell rather than claiming a clean step.
    local refusal, full = nil, false
    if type(self.LastProtectionRefusal) == "function" then
        local ok, seen, saturated = pcall(self.LastProtectionRefusal, self, startedFrame)
        if ok and type(seen) == "table" then refusal = seen end
        if ok and saturated == true then full = true end
    end
    if refusal then
        self:Print("  " .. BBB.FormatLabel("RECORD_REFUSAL",
            "refused: %s · addon %s · action %s",
            token(refusal.event), token(refusal.addon), token(refusal.action)))
    elseif full then
        self:Print("  " .. BBB.LocaleLabel("RECORD_REFUSAL_UNKNOWN",
            "refused: unknown — the refusal record is full, so a refusal in this"
            .. " session could not be kept."))
    else
        self:Print("  " .. BBB.LocaleLabel("RECORD_NO_REFUSAL",
            "refused: nothing, which is itself the observation."))
    end

    -- SavedVariables flush ONLY on /reload, logout or quit — never live, never on
    -- login. A player told "it was recorded" who then opens an empty file reads that
    -- as a bug in this addon rather than as the client's write model, so the closing
    -- line names what has to happen for the record to exist on disk.
    self:Print(recordStore
        and BBB.LocaleLabel("RECORD_STORED",
            "copy the lines above into the checklist step;"
            .. " /reload or log out also writes them to SavedVariables.")
        or BBB.LocaleLabel("RECORD_NOT_STORED",
            "this client could not store the record, so the dump is the only copy."))
end

-- `/bbb record on|off|dump` — the slash arm's whole action. The argument arrives
-- ALREADY whitespace-stripped (Core.lua normalizes the input before the chain), so
-- `on`, `off` and `dump` are the three tokens, and everything else — the empty
-- capture from a bare `/bbb record` included — answers with usage. Total by
-- contract: it never raises, because the handler that reaches it is the one
-- AceConsole does not wrap. `arg` is the captured argument, possibly empty and
-- never nil.
function BBB:RunActionRecorder(arg)
    if arg == "on" then
        startRecording(self)
    elseif arg == "off" then
        stopRecording(self)
    elseif arg == "dump" then
        dumpRecording(self)
    else
        self:Print(BBB.LocaleLabel("RECORD_USAGE",
            "usage: /bbb record on · /bbb record off · /bbb record dump"))
    end
end

-- The live record, for the merge gate to walk. Exposed because the alternative is a
-- transcribed copy in the test, which is exactly the shape that cannot falsify what
-- it copies. Callers READ it; nothing writes through it. The record is
-- `{ at, rows, dropped, recording }`.
function BBB.ActionRecorderSummary()
    return { at = startedAt, rows = rows, dropped = dropped, recording = recording }
end
