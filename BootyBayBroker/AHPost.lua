-- AHPost.lua — the post family's write half: the adapters, the legacy staging
-- protocol, the duration ordinal, the deposit, and the UNIT each money argument is
-- in.
--
-- WHAT THIS FILE IS. Everything between "the player clicked Post" and the one
-- protected call that lists an auction. The queue that ranks rows, the undercut
-- arithmetic that prices them, the revalidation diff and the observation chain are
-- the queue half's (ES-AUC-09); this file answers four questions and refuses
-- visibly when it cannot:
--
--   * WHICH call does this client even have? Feature detection over the two
--     generations, behind `BBB:WorkflowActionGeneration()` — the sole discriminator,
--     consumed and never re-derived. There is no flavor-to-generation table here or
--     anywhere else in this addon.
--   * HOW does the item reach the sell slot? On the legacy house a post is not a
--     call, it is a protocol: the item must be ON THE CURSOR, then in the sell slot,
--     then read back, and only then posted (AUC-D10).
--   * WHICH ordinal is the duration, and what hours does the player see? The
--     semantic code resolves through gate 6b's ladder (`Bridge.lua`), which reads
--     the CLIENT's own tables. The hours are never written down here: our two
--     sources conflict (2/8/24 against 12/24/48) and either one hard-coded would be
--     wrong on the other client.
--   * WHAT UNIT is each money argument in? Three calls, three answers:
--
--       PostAuction(minBid, buyout, runTime, stackSize, numStacks, ack)
--           buyout is the STACK TOTAL                                       [D]
--       C_AuctionHouse.PostItem(item, duration, quantity, bid, buyout)
--           buyout is the PER-AUCTION TOTAL                                 [H]
--       C_AuctionHouse.PostCommodity(item, duration, quantity, unitPrice)
--           unitPrice is PER UNIT — the only self-describing one            [D]
--
--     The legacy row is settled by Blizzard's own Classic auction UI, whose
--     `GetPrices` multiplies the per-unit input by the stack size before both
--     `GetAuctionDeposit` and `PostAuction` (Blizzard_AuctionUI, every Classic
--     branch). The error is silent in both directions: a 20-stack post at one
--     twentieth of the confirmed price, or at twenty times it, and the owned-list
--     diff recognises neither, because it compares against the same wrong figure.
--     Checklist row A0 is what converts the remaining hypothesis.
--
-- WHY THE CLICK BINDING LIVES HERE. This file names `PickupContainerItem` and
-- `SplitContainerItem` — the calls that move a player's own items — and the
-- narrowed movement guard (spec 08 section 5.4) admits them only inside a
-- registered adapter's `commit`, in a file that also registers the click that
-- reaches it. So the binding is this file's: the lane that stages a player's stack
-- owns the button that stages it, and every container call in this file sits inside
-- `commit` for the same reason.
--
-- NOTHING HERE ACTS ON ITS OWN. `commit` is reachable from a real `OnClick` and
-- from nowhere else; it issues no query (a search result cannot arrive inside the
-- click that must make the call, and a post issued from a results handler would be
-- refused); it arms no timer; and every protected call is fenced by the pending-
-- action token so a refusal is attributed to THIS call rather than to whichever
-- task happened to be open.
--
-- EVIDENCE REPORTS, IT DOES NOT GATE (ruling B.10). `BBB:ActionEvidence("post")`
-- says which KIND of evidence stands behind this family on this client —
-- `available`, `unverified_client`, `harness_only` — and a family that waited for a
-- docs commit would ship switched off on release day. The kill switches
-- (`BBB.ACTION_ADAPTERS_ENABLED`, `BBB.ACTION_FAMILY_ENABLED.post`) are what
-- actually close the lane, and both ship on.

local ADDON_NAME, BBB = ...

local label = BBB.LocaleLabel

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Each is `X or default` so a test can pin it and a build that loads this file
-- twice keeps the first value (Constants.lua's stored-number rule).

-- AUC-D5. How many hardware events one `PostAuction` costs is a client fact the
-- capability matrix lists as a blocking unknown, so the lane passes `numStacks = 1`
-- and iterates over CLICKS even where the signature accepts more. Assuming a batch
-- is one confirmation is assuming precisely what the confirmation doctrine forbids.
BBB.AH_POST_MULTISELL_ENABLED = BBB.AH_POST_MULTISELL_ENABLED == true

-- AUC-D8's modern grain. Matrix section 3.2 scopes "gold and silver only; copper
-- values silently fail" to the MODERN post calls; section 3.1 records no precision
-- restriction for the legacy one. So the grain is a GENERATION decision, and this
-- number is the modern one — Blizzard's own `COPPER_PER_SILVER`, which its price
-- sanitiser rounds to. ONE declaration for the whole auction lane: the buy lane's
-- check 10 reads the same value at call time, so the post grain and the buyout grain
-- cannot come to disagree.
BBB.COPPER_PER_SILVER = BBB.COPPER_PER_SILVER or 100

-- ── Closed vocabularies ─────────────────────────────────────────────────────

-- Every word this adapter can refuse with, and each is a member of the wire's own
-- `task_blocked` set: a token the receipt lane cannot store is a refusal the site
-- never sees, and one a surface cannot map renders as nothing at all — which tells
-- the player the click did not happen without telling them why.
BBB.AH_POST_BLOCK_REASONS = {
    "adapter_disabled", "adapter_unsupported", "wrong_generation", "wrong_character",
    "in_combat", "client_refused", "item_absent", "qty_short", "variant_unresolved",
    "cursor_stuck", "staging_mismatch", "insufficient_funds", "validation_failed",
    "action_blocked", "action_forbidden", "awaiting_client_confirmation",
}

local BLOCK_SET = {}
for _, reason in ipairs(BBB.AH_POST_BLOCK_REASONS) do BLOCK_SET[reason] = true end

-- What a targeted search can have answered, and "no rows" is not one value. A
-- dropped query and an empty market are the same observable, so treating them alike
-- would post at the fallback price on a false premise: `empty` prices normally and
-- `unavailable` blocks the row without calling anything.
BBB.AH_POST_SNAPSHOT_STATES = { "answered", "empty", "unavailable" }

-- The ordinal each semantic duration code takes. INDEXES, never hours: both
-- readings document `runTime`/`duration` as the index 1-3, and the hours come from
-- the client's own table through gate 6b's ladder.
local DURATION_BAND = { short = 1, medium = 2, long = 3 }

-- Every caged battle pet auctions as the Pet Cage item, so one id is thousands of
-- animals at thousands of prices — and the wire's own key tuple has one id cell.
local PET_CAGE_ITEM_ID = 82800

-- The sentences, one per refusal, each a one-line FUNCTION because
-- `Locales\enUS.lua` loads after this file: a label resolved at load is nil for the
-- session.
local REASON_TEXT = {
    adapter_disabled = function()
        return label("AH_POST_BLOCK_ADAPTER_DISABLED", "posting is switched off")
    end,
    adapter_unsupported = function()
        return label("AH_POST_BLOCK_ADAPTER_UNSUPPORTED",
            "the game does not let this addon post")
    end,
    wrong_generation = function()
        return label("AH_POST_BLOCK_WRONG_GENERATION",
            "this realm's auction house is not the one this post was prepared for")
    end,
    wrong_character = function()
        return label("AH_POST_BLOCK_WRONG_CHARACTER",
            "this post was selected for another character")
    end,
    in_combat = function()
        return label("AH_POST_BLOCK_IN_COMBAT", "not while you are in combat")
    end,
    client_refused = function()
        return label("AH_POST_BLOCK_CLIENT_REFUSED", "the game refused this post")
    end,
    item_absent = function()
        return label("AH_POST_BLOCK_ITEM_ABSENT", "that item is not in your bags")
    end,
    qty_short = function()
        return label("AH_POST_BLOCK_QTY_SHORT", "your bags hold fewer than this post needs")
    end,
    variant_unresolved = function()
        return label("AH_POST_BLOCK_VARIANT_UNRESOLVED",
            "the game has not told us which version of that item this is yet")
    end,
    cursor_stuck = function()
        return label("AH_POST_BLOCK_CURSOR_STUCK",
            "your cursor is holding something — drop it first")
    end,
    staging_mismatch = function()
        return label("AH_POST_BLOCK_STAGING_MISMATCH",
            "the auction house is holding something else — nothing was posted")
    end,
    insufficient_funds = function()
        return label("AH_POST_BLOCK_INSUFFICIENT_FUNDS",
            "you cannot cover this auction's deposit")
    end,
    validation_failed = function()
        return label("AH_POST_BLOCK_VALIDATION_FAILED", "this task is not postable")
    end,
    action_blocked = function()
        return label("AH_POST_BLOCK_ACTION_BLOCKED",
            "the game blocked this action — it may not be allowed here")
    end,
    action_forbidden = function()
        return label("AH_POST_BLOCK_ACTION_FORBIDDEN",
            "the game refused this action for this addon")
    end,
    awaiting_client_confirmation = function()
        return label("AH_POST_BLOCK_AWAITING_CONFIRMATION",
            "the game wants a second confirmation — click again to post")
    end,
}

--- The player-facing sentence for a refusal, or nil for a token outside the closed
--- set. Nil rather than the token itself: a surface that rendered `qty_short` is a
--- surface nobody proof-read, and one that renders nothing is a test failure.
function BBB:AHPostRefusalText(reason)
    local entry = type(reason) == "string" and REASON_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- The sentence for the floor refusal, which is a SKIP rather than a block: posting
--- under the price the player set is never right, so the row says why and waits.
function BBB:AHPostSkipText()
    return label("AH_POST_SKIP_BELOW_MIN",
        "the price this would post at is under your minimum")
end

--- The note a refusal carries when it stranded a split portion in the player's bags.
--- Its own key, because it is the only refusal that changed anything.
function BBB:AHPostSplitStrandedText()
    return label("AH_POST_SPLIT_STRANDED",
        "part of a stack was split off for this post and not used")
end

-- The refusal's sentence with that note after it as its own clause. Neither half ends
-- in punctuation, so a bare space ran them into one sentence; the separator is the
-- one the post surface already puts between two sentences on the same line.
local function withSplitNote(sentence)
    local note = BBB:AHPostSplitStrandedText()
    if type(sentence) ~= "string" or sentence == "" then return note end
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", sentence, note)
end

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

-- A read of a client global that answers rather than raises. Every read in this
-- file is contained: it runs from a click handler the client does not wrap, so a
-- raise here reaches Blizzard's frame dispatch.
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

-- A refusal, in the one shape every caller reads: the wire's word, the sentence the
-- row renders, and whatever the row needs to explain itself.
local function refuse(reason, extra)
    local record = { reason = BLOCK_SET[reason] and reason or "validation_failed" }
    record.sentence = BBB:AHPostRefusalText(record.reason)
    -- `sentence` is overridable and `reason` is not: a caller may say the same
    -- refusal more precisely (naming the character, naming the item class), and none
    -- of them may say a word the wire cannot store.
    for key, value in pairs(extra or {}) do
        if key ~= "reason" then record[key] = value end
    end
    return nil, record
end

-- The floor refusal, which is not a block: the row is SKIPPED, with the wire's own
-- `task_skipped` word (`BBB.AH_SKIP_REASON_BELOW_MIN`, Constants.lua). The record
-- carries no `reason`, because a block word here would tell the site the task is
-- unexecutable when what happened is that the market moved under the player's floor.
local function skipRecord()
    return {
        kind = "skip",
        skip = BBB.AH_SKIP_REASON_BELOW_MIN,
        sentence = BBB:AHPostSkipText(),
    }
end

-- ── The client surface, feature-detected per generation ─────────────────────

--- The auction-house generation this lane acts on. CONSUMED from the published
--- reader (`Bridge.lua` rule 3, which prefers the coordinator's latched view and
--- falls back to `Constants.lua`'s ladder), never re-derived: a third reading here
--- would be a third answer to the one question every auction family routes on.
function BBB:AHPostGeneration()
    if not callable(self.WorkflowActionGeneration) then return "unknown" end
    local ok, generation = pcall(self.WorkflowActionGeneration, self)
    if not ok or type(generation) ~= "string" then return "unknown" end
    return generation
end

local function modernNamespace()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    return ns
end

-- The legacy write surface, or nil plus nothing. `StartAuction` is deliberately not
-- accepted in its place: the matrix gives the two different protection classes and
-- calls that one deprecated since 4.0, so a client that publishes only it is a
-- client this lane reports as unsupported rather than one it guesses at.
local function legacySurface()
    local post = _G.PostAuction
    if not callable(post) then return nil end
    if not callable(_G.ClickAuctionSellItemButton) then return nil end
    if not callable(_G.GetAuctionSellItemInfo) then return nil end
    return { post = post, kind = "legacy" }
end

local function modernSurface(commodity)
    local ns = modernNamespace()
    if not ns then return nil end
    if commodity then
        if not callable(ns.PostCommodity) then return nil end
        return { post = ns.PostCommodity, kind = "commodity", ns = ns }
    end
    if not callable(ns.PostItem) then return nil end
    return { post = ns.PostItem, kind = "item", ns = ns }
end

--- What this family can do on this client right now: capability only, no numbers,
--- no server request — the level `/bbb verify` and the idle panel may both call.
function BBB:AHPostCapability()
    local generation = self:AHPostGeneration()
    if generation ~= "legacy" and generation ~= "modern" then
        return { available = false, reason = "generation_mismatch", generation = generation }
    end
    local surface = (generation == "legacy") and legacySurface() or modernSurface(false)
    if not surface then
        return { available = false, reason = "api_absent", generation = generation }
    end
    return { available = true, reason = "ok", generation = generation }
end

-- ── The session latch ───────────────────────────────────────────────────────
--
-- A client that refused this family's protected call once refuses it again, and a
-- lane that re-attempted would spend the player's clicks proving it. The latch is
-- per SESSION and per client, and it is set only by a refusal we could attribute to
-- our own call — the registry persists the matching mechanism degrade.

local latched = false
-- Whether the latch was set TOGETHER WITH the registry's degrade of this family, which
-- is what makes the registry's own "try the button" press (`UpgradeActionMechanism`,
-- the one the shared TryMechanismRow makes) the signal that lifts it. Nothing shipped
-- calls `AHPostClearLatch`, so a latch that waited for it outlived the player asking
-- for the button back: the press restored the mechanism and the next Post still
-- refused. A latch the registry never recorded has no such signal and waits for the
-- explicit clear.
local latchFollowsRegistry = false

-- Whether the latch still stands, lifted here the moment the registry says the
-- player asked again: the family's mechanism moved off `player-executes`.
local function latchStands()
    if not latched then return false end
    if latchFollowsRegistry and callable(BBB.ActionMechanism) then
        local ok, mechanism = pcall(BBB.ActionMechanism, BBB, "post")
        if ok and mechanism ~= nil and mechanism ~= "player-executes" then
            latched, latchFollowsRegistry = false, false
            return false
        end
    end
    return true
end

--- Whether this client has refused the post family in this session.
function BBB:AHPostLatched()
    return latchStands()
end

--- Clear the latch. The "try the button again" affordance's direct half; the
--- registry's `UpgradeActionMechanism` lifts it too (see latchStands).
function BBB:AHPostClearLatch()
    latched, latchFollowsRegistry = false, false
    return true
end

local function latch(reason)
    latched, latchFollowsRegistry = true, false
    if callable(BBB.DegradeActionMechanism) then
        local ok, degraded = pcall(BBB.DegradeActionMechanism, BBB, "post", reason)
        latchFollowsRegistry = ok and degraded == true
    end
end

-- ── AUC-D8: the money grain, and the unit at every boundary ─────────────────

-- The copper grain this client's post call accepts, and which fact decided it.
-- A GENERATION decision: `SupportsCopperValues` is a modern pre-flight and is
-- absent by construction on a legacy client, so reading its absence as "floor
-- everything" would have floored every price on three of four flavors — a 45 c
-- undercut to 0, silently skipped, every sub-silver item unpostable. Answers the
-- grain and the source word naming which fact decided it.
function BBB:AHPostPriceGrain()
    if self:AHPostGeneration() ~= "modern" then return 1, "legacy" end
    local ns = modernNamespace()
    local ok, supports = guarded(ns and ns.SupportsCopperValues)
    if ok and supports == true then return 1, "supports_copper" end
    if ok then return BBB.COPPER_PER_SILVER, "no_copper" end
    -- Absent or raising, ON THE GENERATION THE RESTRICTION BELONGS TO: the
    -- conservative direction, because a copper value that silently fails posts an
    -- auction at a price nobody confirmed.
    return BBB.COPPER_PER_SILVER, "unknown"
end

-- The unit price this post will actually carry, or nil plus the skip word.
--
-- Four properties, each a decision: the ceiling CLAMPS (posting below an absurd
-- market is correct), the floor REFUSES (posting under the player's own minimum
-- never is), the grain FLOORS rather than rounds (rounding up can breach the
-- ceiling or overshoot the undercut), and the floor check runs AFTER the grain, so
-- a grain that pushes a price under the floor skips rather than posts.
--
-- The reason beside a nil price is `BBB.AH_SKIP_REASON_BELOW_MIN` (a skip) or
-- `validation_failed` (a shape the compiler should never have emitted).
function BBB:AHPostUnitPrice(action, unitCopper)
    if type(action) ~= "table" then return nil, "validation_failed" end
    local price = positiveInt(unitCopper)
    if not price then return nil, "validation_failed" end
    local ceiling = action.maxUnitCopper
    if type(ceiling) == "number" and price > ceiling then price = ceiling end
    local grain = self:AHPostPriceGrain()
    if grain > 1 then price = math.floor(price / grain) * grain end
    local floor = action.minUnitCopper
    if type(floor) ~= "number" then return nil, "validation_failed" end
    if price < floor then return nil, BBB.AH_SKIP_REASON_BELOW_MIN end
    return price
end

-- ── The duration ordinal ────────────────────────────────────────────────────

-- The ordinal `runTime`/`duration` takes, and the hours the confirmation shows.
-- The ladder itself is gate 6b's (`BBB:WorkflowActionDurationHours`): the client's
-- own duration labels (`AUCTION_DURATION_ONE`/`_TWO`/`_THREE`), then
-- `BBB.AUCTION_DURATIONS` keyed by the runtime generation. Both failing is
-- `client_refused` — visible and specific, because the family IS supported and one
-- lookup is what is missing.
--
-- Answers the ordinal 1-3 and the resolved hours — or, where the ladder found
-- nothing, no ordinal and the refusal word in the hours' place.
function BBB:AHPostDuration(code)
    local index = DURATION_BAND[code]
    if not index then return nil, "client_refused" end
    if not callable(self.WorkflowActionDurationHours) then return nil, "client_refused" end
    local ok, hours = pcall(self.WorkflowActionDurationHours, self, code)
    if not ok or type(hours) ~= "number" or hours <= 0 then return nil, "client_refused" end
    return index, hours
end

-- ── The bags: the anchor slot, and the variant identity that picks it ───────

-- The container reads, in BOTH of the client's forms. The namespaced call and the
-- pre-10.0 global are two symbols, and a lane that mixed them would read one client
-- and refuse the other. This is `Bags.lua`'s shipped shape, resolved at CALL time
-- rather than at load because a test — and a client that publishes the namespace
-- late — can move it underneath us.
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
            local ok, _, count, _, _, _, _, link, _, _, itemID =
                pcall(infoFn, bag, slot)
            if not ok then return nil end
            if itemID == nil and type(link) == "string" then
                itemID = tonumber(link:match("item:(%d+)"))
            end
            return itemID, tonumber(count) or 0, link
        end,
    }
end

-- The number of bags to walk. The carried bags only: a post stages out of the bags
-- the auction house can reach, and the bank is not one of them.
local MAX_BAG_INDEX = 5

-- The variant the link names, or nil plus `false` when the client's own link cannot
-- be read. An itemID-only match is never the answer: on random-suffix greens and
-- bonus-id gear it would price one variant against another and stage the wrong
-- stack, and the wire's key tuple has one id cell for exactly that reason.
local function variantOf(link)
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parser) then return nil, false end
    local id, variant, representable = parser(link)
    if not id then return nil, false end
    return variant, representable and true or false
end

-- The deterministic anchor slot: lowest bag, then lowest slot, among slots whose
-- item id AND variant identity match the task's. Stated once here, because both the
-- staging chain and the modern `ItemLocation` derive from it and two answers to
-- "which slot" is how a bag reshuffle becomes a post of the wrong stack.
local function anchorSlot(itemId, variant)
    local reader = containerReader()
    if not reader then return nil, "item_absent" end
    local total, anchor, anchorCount = 0, nil, nil
    local unreadable = false
    for bag = 0, MAX_BAG_INDEX do
        local slots = reader.slots(bag)
        if slots > 0 then
            for slot = 1, slots do
                local id, count, link = reader.info(bag, slot)
                if id == itemId then
                    local slotVariant, representable = variantOf(link)
                    if not representable then
                        unreadable = true
                    elseif slotVariant == variant then
                        total = total + count
                        if not anchor then
                            anchor = { bag = bag, slot = slot }
                            anchorCount = count
                        end
                    end
                end
            end
        end
    end
    if not anchor then
        if unreadable then return nil, "variant_unresolved" end
        return nil, "item_absent"
    end
    anchor.count = anchorCount
    anchor.total = total
    return anchor
end

-- ── The bag slot, as the client addresses it ────────────────────────────────

-- The client's own `ItemLocation` for one bag slot, or nil where this client
-- publishes no way to build one.
--
-- `ItemLocation:CreateFromBagAndSlot` is a STATIC METHOD, defined with a colon on
-- every branch (Blizzard_ObjectAPI's ItemLocation.lua, live through classic_era),
-- and Blizzard calls it with one. Called with a dot, the bag lands in `self`, the
-- slot in `bagID` and nothing in `slotIndex` — a location the client refuses, or
-- reads as a different slot. So the table is passed as `self` explicitly.
local function itemLocationFor(bag, slot)
    local api = _G.ItemLocation
    if type(api) ~= "table" or not callable(api.CreateFromBagAndSlot) then return nil end
    local ok, handle = guarded(api.CreateFromBagAndSlot, api, bag, slot)
    if not ok or handle == nil then return nil end
    return handle
end

-- Whether a location this lane built still holds `itemId` at `variant`: the client's
-- own `IsValid` where the location answers one, then the same slot read the anchor
-- walk makes, on the item AND the variant — a reshuffle that put another version of
-- the item there is a different post.
local function locationHolds(location, itemId, variant)
    if type(location) ~= "table" then return false end
    if callable(location.IsValid) then
        local ok, valid = pcall(location.IsValid, location)
        if not ok or valid ~= true then return false end
    end
    local bag, slot = location.bagID, location.slotIndex
    if callable(location.GetBagAndSlot) then
        local ok, readBag, readSlot = pcall(location.GetBagAndSlot, location)
        if ok then bag, slot = readBag, readSlot end
    end
    if type(bag) ~= "number" or type(slot) ~= "number" then return false end
    local reader = containerReader()
    if not reader then return false end
    local id, _, link = reader.info(bag, slot)
    if id ~= itemId then return false end
    local slotVariant, representable = variantOf(link)
    return representable and slotVariant == variant
end

-- ── The sell slot's variant (legacy) ────────────────────────────────────────
--
-- `GetAuctionSellItemInfo` names what the sell slot holds by item id and count and
-- by nothing that separates one random suffix of an item from another, so "the slot
-- already holds this post" cannot be read off it: a same-id item of another variant
-- passes both cells. The client's own reading of the slot is its tooltip —
-- Blizzard's Classic auction UI fills `GameTooltip` from the slot with
-- `SetAuctionSellItem` on hover — and `GetItem` on a tooltip filled that way answers
-- the staged item's link, which parses like any bag slot's. A private tooltip that
-- is never shown reads it without touching the player's own. Every step is
-- feature-detected and contained; a client where any of it is missing reads
-- nothing, and a slot this lane cannot read is never taken for the task's.
local SELL_SLOT_TOOLTIP_NAME = "BootyBayBrokerPostSellSlotTooltip"
local sellSlotTooltip = nil

local function sellSlotLink()
    if sellSlotTooltip == nil then
        if not callable(_G.CreateFrame) then return nil end
        local ok, tip = pcall(_G.CreateFrame, "GameTooltip", SELL_SLOT_TOOLTIP_NAME, nil,
            "GameTooltipTemplate")
        if not ok or type(tip) ~= "table" then return nil end
        sellSlotTooltip = tip
    end
    local tip = sellSlotTooltip
    if not callable(tip.SetOwner) or not callable(tip.SetAuctionSellItem)
        or not callable(tip.GetItem) then
        return nil
    end
    if not pcall(tip.SetOwner, tip, _G.WorldFrame or _G.UIParent, "ANCHOR_NONE") then
        return nil
    end
    if callable(tip.ClearLines) then pcall(tip.ClearLines, tip) end
    local link = nil
    if pcall(tip.SetAuctionSellItem, tip) then
        local read, _, found = pcall(tip.GetItem, tip)
        if read and type(found) == "string" then link = found end
    end
    if callable(tip.Hide) then pcall(tip.Hide, tip) end
    return link
end

-- Whether the sell slot holds `itemId` at `variant`, read off the slot's own link:
-- the id the link names as well as its variant, because a tooltip that answered for
-- anything else is not an answer about this slot. Unreadable is `false`.
local function sellSlotHolds(itemId, variant)
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parser) then return false end
    local id, slotVariant, representable = parser(sellSlotLink())
    return id == itemId and representable == true and slotVariant == variant
end

-- ── AUC-D9: is this item a commodity? ───────────────────────────────────────

--- `commodity`, `item`, or nil plus `client_refused`. Derived LIVE and never from
--- the plan, and a raise is treated exactly as absence — the answer selects between
--- two different money semantics, so a guess here posts at `stackSize` times the
--- confirmed price or at one `stackSize`th of it.
---
--- Two readers of one fact, and a DISAGREEMENT between them is a refusal:
--- `GetItemCommodityStatus` takes the `ItemLocation` of a slot the player holds
--- (Blizzard's only caller, AuctionHouseFrameMixin:SetPostItem, passes one), and
--- `GetItemKeyInfo`'s `isCommodity` answers for the item itself. `location` is the
--- slot the post stages from; where the caller has none it is the anchor slot this
--- file would stage from, and where the player holds no such item the key info is
--- the only reader left.
function BBB:AHPostCommodityStatus(itemKey, location)
    if self:AHPostGeneration() ~= "modern" then return "item" end
    local ns = modernNamespace()
    if not ns then return nil, "client_refused" end
    local key = type(itemKey) == "table" and itemKey or nil
    local id = key and (key.itemId or key.itemID)
    if not positiveInt(id) then return nil, "client_refused" end

    if location == nil then
        local anchor = anchorSlot(id, key.variant)
        if anchor then location = itemLocationFor(anchor.bag, anchor.slot) end
    end

    local verdict = nil
    if location ~= nil then
        local ok, status = guarded(ns.GetItemCommodityStatus, location)
        if not ok then return nil, "client_refused" end
        -- THE TYPE at both depths, never the truthiness. `Enum` is an ordinary global
        -- any addon in the chain can assign, `_G.Enum and _G.Enum.ItemCommodityStatus`
        -- reaches the index for every truthy value, and a table `Enum` does not make
        -- `ItemCommodityStatus` one. Unreadable falls through to the documented
        -- numeric defaults below, which is what an absent enum already did.
        local enumNs = _G.Enum
        local published = type(enumNs) == "table" and enumNs.ItemCommodityStatus or nil
        local enum = type(published) == "table" and published or nil
        local commodityValue = enum and enum.Commodity or 2
        local itemValue = enum and enum.Item or 1
        if status == commodityValue then verdict = "commodity" end
        if status == itemValue then verdict = "item" end
        if not verdict then return nil, "client_refused" end
    end

    local keyArg = { itemID = id }
    if callable(ns.MakeItemKey) then
        local made, built = guarded(ns.MakeItemKey, id)
        if made and type(built) == "table" then keyArg = built end
    end
    local infoOk, info = guarded(ns.GetItemKeyInfo, keyArg)
    local crossed = nil
    if infoOk and type(info) == "table" and type(info.isCommodity) == "boolean" then
        crossed = info.isCommodity and "commodity" or "item"
    end
    if verdict == nil then
        -- No slot to ask about: the key info is the one reader, and without it there
        -- is no answer to give.
        if crossed == nil then return nil, "client_refused" end
        return crossed
    end
    if crossed ~= nil and crossed ~= verdict then return nil, "client_refused" end
    return verdict
end

-- ── The deposit ─────────────────────────────────────────────────────────────

-- Whether the client's sell slot holds THIS post's stack: the item, and the stack
-- size where the slot states one. Blizzard's legacy UI only ever reads a deposit
-- for what it has staged, so a read taken with anything else in the slot is a
-- deposit for something else.
local function legacyStackStaged(itemId, stackSize)
    if not positiveInt(itemId) then return false end
    local ok, _, _, count, _, _, _, _, _, _, slotId = pcall(_G.GetAuctionSellItemInfo)
    if not ok or slotId ~= itemId then return false end
    if type(count) == "number" and positiveInt(stackSize) and count ~= stackSize then
        return false
    end
    return true
end

-- What this client says the deposit for the WHOLE post is, or nil plus why not:
-- `unknown` where the client cannot answer, `unstaged` where the legacy answer
-- would not be about this post yet.
--
-- LEGACY: Blizzard's own Classic auction UI reads it one way on every Classic
-- branch — `GetAuctionDeposit(duration, startPrice, buyoutPrice, stackSize,
-- numStacks)` for the item IN THE SELL SLOT (Blizzard_AuctionUI's UpdateDeposit),
-- prices as STACK totals, and the answer covers every stack. So it is read only once
-- this post's own stack is confirmed in the slot: before that the client answers for
-- an empty or a foreign slot, and a 0 there is not a deposit at all. Where the client
-- exports only `CalculateAuctionDeposit(runTime)` — [H] on its arity and its scope,
-- read as the staged stack's — that is the fallback, times the stacks.
--
-- A raise is treated exactly as absence everywhere: "deposit unknown", pre-check
-- skipped, and the row says so rather than blocking on a number we do not have.
-- The `context` is `{ durationIndex, itemId, stackSize, numStacks, bid, buyout }`
-- on legacy and `{ durationIndex, itemId | item, location?, quantity, commodity }`
-- on the modern house.
function BBB:AHPostDeposit(context)
    context = type(context) == "table" and context or {}
    local index = context.durationIndex
    if self:AHPostGeneration() == "legacy" then
        local getDeposit = _G.GetAuctionDeposit
        local calculate = _G.CalculateAuctionDeposit
        if not callable(getDeposit) and not callable(calculate) then return nil, "unknown" end
        local stackSize = positiveInt(context.stackSize)
        local itemId = positiveInt(context.itemId) or positiveInt(context.item)
        if not legacyStackStaged(itemId, stackSize) then return nil, "unstaged" end
        local stacks = positiveInt(context.numStacks) or positiveInt(context.stacks) or 1
        local ok, value
        if callable(getDeposit) then
            ok, value = guarded(getDeposit, index, tonumber(context.bid) or 0,
                tonumber(context.buyout) or 0, stackSize or 1, stacks)
        else
            ok, value = guarded(calculate, index)
            if ok and tonumber(value) ~= nil then value = tonumber(value) * stacks end
        end
        local deposit = ok and tonumber(value) or nil
        if deposit == nil or deposit < 0 then return nil, "unknown" end
        return deposit
    end
    local ns = modernNamespace()
    if not ns then return nil, "unknown" end
    -- The two modern reads take DIFFERENT first arguments on every branch, and the
    -- generated documentation says which: `CalculateCommodityDeposit(itemID, ...)`
    -- an item id — Blizzard's own sell frame passes `C_Item.GetItemID(item)` — and
    -- `CalculateItemDeposit(item, ...)` the `ItemLocation`. Handed the location, the
    -- commodity read raised, and every commodity deposit read "unknown".
    local itemId = positiveInt(context.itemId) or positiveInt(context.item)
    local ok, value
    if context.commodity then
        if not itemId then return nil, "unknown" end
        ok, value = guarded(ns.CalculateCommodityDeposit, itemId, index, context.quantity)
    else
        local location = context.location
        if location == nil and type(context.item) == "table" then location = context.item end
        if location == nil and itemId then
            -- A caller that knows only the item (the confirm bar asks by row): the slot
            -- this lane would stage from is the location the client prices.
            local anchor = anchorSlot(itemId, context.variant)
            location = anchor and itemLocationFor(anchor.bag, anchor.slot) or nil
        end
        if location == nil then return nil, "unknown" end
        ok, value = guarded(ns.CalculateItemDeposit, location, index, context.quantity)
    end
    local deposit = ok and tonumber(value) or nil
    if deposit == nil or deposit < 0 then return nil, "unknown" end
    return deposit
end

-- Whether the player can cover `deposit x stacks`. An unreadable purse is not a
-- refusal: the client's own check is then the only gate and the row says so.
local function fundsShort(deposit, stacks)
    if deposit == nil then return false end
    local ok, money = guarded(_G.GetMoney)
    if not ok or type(money) ~= "number" then return false end
    return money < deposit * stacks
end

-- ── The search answer, classified ───────────────────────────────────────────

--- Which of the three states a targeted search answer is. Every refusal word — ours,
--- the coordinator's readiness and cancellation words, anything at all — is
--- `unavailable`, because a query that did not run is not a market with no listings.
function BBB:AHPostSnapshotVerdict(ok, result, reason)
    if ok ~= true then return "unavailable", reason end
    if type(result) ~= "table" then return "unavailable", reason end
    local rows = result.rows
    if type(rows) ~= "table" or #rows == 0 then return "empty" end
    return "answered"
end

-- ── prepare: the adapter's own live revalidation ────────────────────────────

local function combatLocked()
    local fn = _G.InCombatLockdown
    if not callable(fn) then return false end
    local ok, value = pcall(fn)
    if not ok then return false end
    return value and true or false
end

--- Everything the write needs, revalidated against the client as it is NOW, or nil
--- plus the refusal the row renders. The queue half hands in the task's uid, its
--- validated `action` block and the unit price AUC-D4 decided; this file owns
--- everything from here to the call.
function BBB:AHPostPrepare(request)
    if type(request) ~= "table" then return refuse("validation_failed") end
    local action = request.action
    if type(action) ~= "table" then return refuse("validation_failed") end

    if callable(self.ActionFamilyEnabled) then
        local ok, enabled = pcall(self.ActionFamilyEnabled, self, "post")
        if not ok or enabled ~= true then return refuse("adapter_disabled") end
    end
    if latchStands() then return refuse("adapter_unsupported") end

    local itemKey = action.itemKey
    if type(itemKey) ~= "table" then return refuse("validation_failed") end
    local itemId = positiveInt(itemKey.itemId or itemKey.itemID)
    if not itemId then return refuse("validation_failed") end

    -- The pet block, ahead of every client read: a caged pet's species is dropped
    -- by the wire tuple, so silence here would conflate species in the search, in
    -- the render and in the post-observation diff alike.
    if itemId == PET_CAGE_ITEM_ID or itemKey.battlePetSpeciesID ~= nil then
        return refuse("adapter_unsupported", {
            sentence = label("AH_POST_BLOCK_CAGED_PET",
                "caged pets are not supported yet — post them by hand"),
        })
    end

    local capability = self:AHPostCapability()
    if not capability.available then
        if capability.reason == "generation_mismatch" then
            return refuse("wrong_generation")
        end
        return refuse("adapter_unsupported")
    end
    local generation = capability.generation

    if combatLocked() then return refuse("in_combat") end

    -- The character this post was selected for, which rides INSIDE the action block:
    -- the task's own scope stays realm-faction, so the choke's gate 4 has nothing to
    -- compare it against and the refusal is the adapter's.
    -- The comparison is Bridge.lua's, because the site composes the key from the
    -- DISPLAY realm while `GetPlayerRegionCharacterKey` normalizes it, and the
    -- cancel adapter asks the identical question. An unresolvable identity refuses,
    -- exactly as the exact-match comparison this replaced did.
    local character = action.character
    if character ~= nil then
        if not (callable(BBB.MatchesPlayerRegionCharacterKey)
            and BBB:MatchesPlayerRegionCharacterKey(character)) then
            return refuse("wrong_character", {
                sentence = BBB.FormatLabel("AH_POST_BLOCK_WRONG_CHARACTER_NAMED",
                    "this post was selected for %s", tostring(character)),
                character = character,
            })
        end
    end

    -- The snapshot, tri-state. `unavailable` blocks and calls nothing; `empty` is a
    -- market the query really did read.
    local snapshot = request.snapshot
    if type(snapshot) == "table" and snapshot.state == "unavailable" then
        return refuse("client_refused", { snapshot = "unavailable" })
    end

    -- The slot the post stages from, found FIRST: on the modern house it is also the
    -- `ItemLocation` the commodity status is read against, and a status read against
    -- anything else raises on the client.
    local variant = itemKey.variant
    local anchor, anchorReason = anchorSlot(itemId, variant)
    if not anchor then return refuse(anchorReason or "item_absent") end

    -- The modern handle, derived from that same anchor slot and re-checked inside the
    -- click: a bag reshuffle between build and confirm invalidates it while a
    -- total-quantity check still passes, so the quantity check alone is not a
    -- revalidation.
    local handle = nil
    local commodity = false
    if generation == "modern" then
        handle = itemLocationFor(anchor.bag, anchor.slot)
        if handle == nil then return refuse("adapter_unsupported") end
        local status, reason = self:AHPostCommodityStatus(itemKey, handle)
        if not status then return refuse(reason or "client_refused") end
        commodity = status == "commodity"
        if commodity and not modernSurface(true) then
            return refuse("adapter_unsupported")
        end
    end

    local durationIndex, hours = self:AHPostDuration(action.durationCode)
    if not durationIndex then return refuse("client_refused") end

    local stackSize = positiveInt(action.stackSize)
    if not stackSize then return refuse("validation_failed") end
    -- AUC-D5: one stack per click on the item paths. A commodity is one call for the
    -- whole quantity (there is no multisell to iterate), which is AUC-D9's collapse.
    local numStacks = positiveInt(action.numStacks) or 1
    if not commodity and not BBB.AH_POST_MULTISELL_ENABLED then numStacks = 1 end

    local quantity = commodity and (stackSize * numStacks) or stackSize
    if anchor.total < quantity then
        return refuse("qty_short", { have = anchor.total, want = quantity })
    end

    local price, priceReason = self:AHPostUnitPrice(action, request.unitCopper)
    if not price then
        if priceReason == BBB.AH_SKIP_REASON_BELOW_MIN then return nil, skipRecord() end
        return refuse(priceReason or "validation_failed")
    end

    local prepared = {
        family = "post",
        taskUid = request.taskUid,
        taskRevision = request.taskRevision,
        generation = generation,
        commodity = commodity,
        itemId = itemId,
        variant = variant,
        character = character,
        bag = anchor.bag,
        slot = anchor.slot,
        have = anchor.total,
        slotCount = anchor.count,
        stackSize = stackSize,
        numStacks = numStacks,
        quantity = quantity,
        unitCopper = price,
        totalCopper = price * quantity,
        durationIndex = durationIndex,
        durationHours = hours,
        stagingBranch = (generation == "legacy")
            and ((anchor.count > stackSize) and "split" or "whole") or nil,
    }

    if generation == "modern" then
        prepared.item = handle
        local deposit, depositReason = self:AHPostDeposit({
            durationIndex = durationIndex, item = handle, itemId = itemId,
            quantity = quantity, commodity = commodity,
        })
        prepared.depositCopper = deposit
        prepared.depositState = deposit and "known" or (depositReason or "unknown")
        if fundsShort(deposit, 1) then return refuse("insufficient_funds") end
    else
        -- The legacy deposit is read AFTER staging: its quantity scope is [H] and
        -- its answer is the deposit for the stack that is actually in the slot.
        prepared.depositState = "deferred"
    end

    return prepared
end

-- ── commit: the one protected call, and the protocol that precedes it ──────
--
-- Reachable from a real OnClick and from nowhere else. Every container call in this
-- file lives inside this function, which is the narrowed movement guard's own rule.

-- The verdict the client gave OUR call, mapped to the wire's words. Branch (b) of
-- the three-way refusal ladder is only ever reached through the pending-action
-- token, so a bystander addon refused inside our window cannot latch our adapter.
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
    local row = { taskUid = prepared and prepared.taskUid or nil, ok = refusalRecord == nil }
    row.refusal = refusalRecord
    for key, value in pairs(extra or {}) do row[key] = value end
    return row
end

local function commitRefusal(prepared, reason, extra)
    local _, record = refuse(reason, extra)
    return result(prepared, record)
end

-- ── The client's own posting warning (legacy) ───────────────────────────────
--
-- `PostAuction(..., false)` answers FALSE when the auction house wants a warning
-- acknowledged — its maintenance countdown, `CONFIRM_AUCTION_POSTING_TEXT` — and
-- Blizzard's AuctionFrame raises its AUCTION_HOUSE_POST_WARNING dialog in answer.
-- That dialog's Accept re-posts only Blizzard's OWN cached post
-- (AuctionPostMixin:StartPost / :ConfirmPost), so for a post this lane made it does
-- nothing at all. The acknowledgement is an argument the CALLER asserts, and this
-- lane never asserts it for the player (see the call below), so the post stops: the
-- dead dialog is taken down — it can confirm nothing — and the row carries the
-- warning instead, pointing at the auction house's own window, where the client's
-- Accept does work.
local POST_WARNING = "AUCTION_HOUSE_POST_WARNING"

-- How long after a declined post a late-arriving warning dialog is taken as that
-- post's. Short on purpose: the event answers our own call, and a longer window
-- would reach a dialog the player raised by posting in Blizzard's window.
BBB.AH_POST_WARNING_ORPHAN_SECONDS = BBB.AH_POST_WARNING_ORPHAN_SECONDS or 2

local declinedWarningUntil = nil

local function adapterClock()
    for _, name in ipairs({ "GetTimePreciseSec", "GetTime" }) do
        local fn = _G[name]
        if callable(fn) then
            local ok, value = pcall(fn)
            if ok and type(value) == "number" then return value end
        end
    end
    return nil
end

local function warningDialogUp()
    local visible = _G.StaticPopup_Visible
    if not callable(visible) then return false end
    local ok, frame = pcall(visible, POST_WARNING)
    return ok and frame ~= nil and frame ~= false
end

local function hideWarningDialog()
    local hide = _G.StaticPopup_Hide
    if callable(hide) then pcall(hide, POST_WARNING) end
end

--- Whether an AUCTION_HOUSE_POST_WARNING arriving now answers a post this lane just
--- declined, and so raised a dialog whose Accept can confirm nothing.
function BBB:AHPostWarningIsOurs()
    local now = adapterClock()
    return declinedWarningUntil ~= nil and now ~= nil and now <= declinedWarningUntil
end

-- The row's own words for it, with the client's text beside them where it
-- publishes one, so the player reads the warning the dialog would have shown.
local function warningRecordExtras()
    local text = _G.CONFIRM_AUCTION_POSTING_TEXT
    return {
        warning = true,
        warningText = type(text) == "string" and text or nil,
        sentence = label("AH_POST_BLOCK_CLIENT_WARNING",
            "the auction house warned about posting right now, so nothing was posted"
            .. " — post it in the auction house's own window to accept the warning"),
    }
end

local function commit(prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(nil, "validation_failed")
    end
    if latchStands() then return commitRefusal(prepared, "adapter_unsupported") end

    -- The arm made before the player read the row still has to describe this
    -- client: a task armed while the realm answered one generation is refused with
    -- the specific word once the client has told us it runs the other.
    if callable(BBB.WorkflowActionArmHolds) and prepared.armToken then
        local ok, holds, reason = pcall(BBB.WorkflowActionArmHolds, BBB, prepared.armToken)
        if ok and holds ~= true then
            return commitRefusal(prepared, reason or "wrong_generation")
        end
    end
    if combatLocked() then return commitRefusal(prepared, "in_combat") end

    local staged = false
    local splitStranded = false

    if prepared.generation == "legacy" then
        local surface = legacySurface()
        if not surface then return commitRefusal(prepared, "adapter_unsupported") end

        -- Is the client's own sell slot already holding exactly this? The player may
        -- have staged it themselves, and re-staging what is already there would put
        -- their stack back on the cursor for no reason. A stack taken as staged skips
        -- the staging AND the read-back below, so the match is the item, the count
        -- and the VARIANT, read off the slot's own link: the id and the count alone
        -- pass a same-id item of another random suffix, which would then be posted
        -- for a task that names this one. A slot whose variant cannot be read is not
        -- a match, and goes back to the bags like anybody else's.
        local slotOk, _, _, slotCount, _, _, _, _, _, _, slotId =
            pcall(_G.GetAuctionSellItemInfo)
        local alreadyStaged = slotOk and slotId == prepared.itemId
            and (slotCount == nil or slotCount == prepared.stackSize)
            and sellSlotHolds(prepared.itemId, prepared.variant)
        if slotOk and slotId ~= nil and not alreadyStaged then
            -- Somebody else's item is in the slot. Ours never goes in on top of it.
            guarded(_G.CancelSell)
        end

        if not alreadyStaged then
            -- Step 1. A non-empty cursor is the player's own hand: we refuse rather
            -- than clearing it, always.
            local cursorOk, kind = guarded(_G.GetCursorInfo)
            if cursorOk and kind ~= nil then
                return commitRefusal(prepared, "cursor_stuck")
            end

            -- Step 2. Re-read the anchor slot: between build and confirm a bag can
            -- be reshuffled, and staging by remembered coordinates alone is how the
            -- wrong stack reaches the auction house.
            local reader = containerReader()
            if not reader then return commitRefusal(prepared, "item_absent") end
            local slotItem, slotStack, slotLink =
                reader.info(prepared.bag, prepared.slot)
            local slotVariant, representable = variantOf(slotLink)
            if slotItem ~= prepared.itemId then
                return commitRefusal(prepared, "item_absent")
            end
            if not representable then
                return commitRefusal(prepared, "variant_unresolved")
            end
            if slotVariant ~= prepared.variant then
                return commitRefusal(prepared, "item_absent")
            end
            if slotStack < prepared.stackSize then
                return commitRefusal(prepared, "qty_short",
                    { have = slotStack, want = prepared.stackSize })
            end

            local pickupCall, splitCall
            local ns = _G.C_Container
            if type(ns) == "table" and callable(ns.PickupContainerItem) then
                pickupCall, splitCall = ns.PickupContainerItem, ns.SplitContainerItem
            else
                pickupCall, splitCall = _G.PickupContainerItem, _G.SplitContainerItem
            end

            if slotStack > prepared.stackSize then
                -- Step 3, the SPLIT branch. `SplitContainerItem` picks the portion up
                -- ONTO THE CURSOR — it does not move it to a free slot — so this
                -- branch needs no free slot and no intervening ClearCursor, which
                -- would drop the portion straight back.
                if not callable(splitCall) then
                    return commitRefusal(prepared, "adapter_unsupported")
                end
                local token = armCall(prepared.taskUid, "SplitContainerItem")
                guarded(splitCall, prepared.bag, prepared.slot, prepared.stackSize)
                local verdict = refusalVerdict(token)
                local held = select(2, guarded(_G.GetCursorInfo))
                if held == nil then
                    -- Nothing reached the cursor: zero adapter calls, and nothing was
                    -- split, so no stack is stranded. An ATTRIBUTED refusal is the
                    -- untainted-predicate case the pickup branch names — the same
                    -- fact about the same client — so it latches with the same word;
                    -- anything else is a call that simply did not do what the wiki
                    -- says it does, which is `client_refused` and no latch.
                    if verdict then
                        latch(verdict)
                        return commitRefusal(prepared, "adapter_unsupported")
                    end
                    return commitRefusal(prepared, "client_refused")
                end
                splitStranded = true
            else
                -- Step 4, the WHOLE-STACK branch. Our own cursor is empty (step 1
                -- proved it), so this ClearCursor can only ever clear ours.
                if not callable(pickupCall) then
                    return commitRefusal(prepared, "adapter_unsupported")
                end
                guarded(_G.ClearCursor)
                local token = armCall(prepared.taskUid, "PickupContainerItem")
                guarded(pickupCall, prepared.bag, prepared.slot)
                local verdict = refusalVerdict(token)
                local held = select(2, guarded(_G.GetCursorInfo))
                if held == nil then
                    -- Matrix section 11.3 lists the pickup under an unstated
                    -- "AllowedWhenUntainted" predicate, so a refusal from our
                    -- inherently tainted click path is DESIGNED FOR: named, visible,
                    -- and latched, never a silent no-op leaving an empty sell slot.
                    latch(verdict or "adapter_unsupported")
                    return commitRefusal(prepared, "adapter_unsupported")
                end
            end

            -- Step 5. The button takes what is on the cursor.
            guarded(_G.ClickAuctionSellItemButton)
            staged = true

            -- Step 6. The read-back, on item AND count. A client that answers no
            -- count has not disagreed with us — the tuple's own cells are what they
            -- are — so only a stated count is compared.
            local readOk, _, _, count, _, _, _, _, _, _, id = pcall(_G.GetAuctionSellItemInfo)
            if not readOk or id ~= prepared.itemId
                or (type(count) == "number" and count ~= prepared.stackSize) then
                -- AUC-D10 step 8, the first of the two places a refusal can leave
                -- the player's bags changed. `CancelSell` hands the staged stack
                -- back; what the client cannot hand back is a portion still on the
                -- CURSOR, so that one is dropped on the slot it came from — ONE
                -- best-effort attempt, reported rather than retried. The re-merge is
                -- written out here rather than in a helper because the movement
                -- guard admits these calls only directly inside `commit`.
                guarded(_G.CancelSell)
                local remerge
                if splitStranded then
                    remerge = "not_needed"
                    local held = select(2, guarded(_G.GetCursorInfo))
                    if held ~= nil then
                        local pickupBack
                        local back = _G.C_Container
                        if type(back) == "table" and callable(back.PickupContainerItem) then
                            pickupBack = back.PickupContainerItem
                        else
                            pickupBack = _G.PickupContainerItem
                        end
                        if callable(pickupBack) then
                            guarded(pickupBack, prepared.bag, prepared.slot)
                            remerge = "attempted"
                        else
                            remerge = "unavailable"
                        end
                    end
                end
                guarded(_G.ClearCursor)
                return result(prepared, select(2, refuse("staging_mismatch", {
                    stagedSplit = splitStranded,
                    sentence = splitStranded
                        and withSplitNote(BBB:AHPostRefusalText("staging_mismatch"))
                        or nil,
                    remerge = remerge,
                })))
            end
        end

        -- The buyout is the STACK TOTAL: Blizzard's own legacy UI (`GetPrices`)
        -- multiplies its per-unit input by the stack size before both the deposit
        -- read and `PostAuction`, and this lane passes the same figure to both.
        local buyout = prepared.unitCopper * prepared.stackSize

        -- The deposit, read now that this post's own stack is in the sell slot, and
        -- the funds pre-check against the total it answers for every stack.
        local deposit, depositReason = BBB:AHPostDeposit({
            durationIndex = prepared.durationIndex, itemId = prepared.itemId,
            stackSize = prepared.stackSize, numStacks = prepared.numStacks,
            bid = buyout, buyout = buyout,
        })
        prepared.depositCopper = deposit
        prepared.depositState = deposit and "known" or (depositReason or "unknown")
        if fundsShort(deposit, 1) then
            guarded(_G.CancelSell)
            guarded(_G.ClearCursor)
            return commitRefusal(prepared, "insufficient_funds")
        end

        -- Step 7. THE call. `warningAcknowledged` is passed FALSE: it is a
        -- caller-asserted acknowledgement, and asserting it is suppressing the
        -- client's own warning — which this program never does.
        local token = armCall(prepared.taskUid, "PostAuction")
        -- Two returns, because a refusal the CLIENT states at the call site is a
        -- different fact from one it reports through `ADDON_ACTION_*`. The live
        -- legacy client states none — it answers nothing either way — which is
        -- exactly why the observation timeout is the third branch of the ladder and
        -- lives in the queue half rather than here.
        declinedWarningUntil = nil
        local called, answered, clientCode =
            pcall(surface.post, buyout, buyout, prepared.durationIndex,
                prepared.stackSize, prepared.numStacks, false)
        local verdict = refusalVerdict(token)
        -- `CancelSell` on every exit path, success or failure — but NOT `ClearCursor`
        -- yet: the drop-back below needs whatever is on the cursor, and clearing it
        -- first is what would drop a split portion into the void.
        guarded(_G.CancelSell)

        -- The client's warning: a FALSE answer nothing attributed, with its dialog
        -- raised. Taken down at once when it is already up; otherwise the dialog may
        -- follow a frame later, and the observer takes it down inside the short
        -- window this opens.
        local warned = false
        if called and answered == false and not verdict then
            warned = warningDialogUp()
            if warned then
                hideWarningDialog()
            else
                local now = adapterClock()
                if now then
                    declinedWarningUntil = now
                        + math.max(0, tonumber(BBB.AH_POST_WARNING_ORPHAN_SECONDS) or 2)
                end
            end
        end

        if verdict or not called or answered == false then
            if verdict then latch(verdict) end
            local reason = verdict or "client_refused"
            local extras = {
                -- The client's own word for it, kept LOCAL: it is a diagnostic for
                -- the row and for `/bbb verify`, and never a string on the wire.
                clientCode = called and clientCode or nil,
                stagedSplit = splitStranded,
                call = "PostAuction",
            }
            if warned then
                for key, value in pairs(warningRecordExtras()) do extras[key] = value end
            end
            local record = select(2, refuse(reason, extras))
            if splitStranded then
                -- The second place a refusal leaves the bags changed, and its sentence
                -- names it: the split already happened, and `CancelSell` above hands
                -- the staged portion back without un-splitting it. A portion still on
                -- the cursor gets the same ONE best-effort drop-back the read-back
                -- path makes, written out here for the same movement-guard reason.
                record.sentence = withSplitNote(record.sentence)
                record.remerge = "not_needed"
                local held = select(2, guarded(_G.GetCursorInfo))
                if held ~= nil then
                    local pickupCall
                    local ns = _G.C_Container
                    if type(ns) == "table" and callable(ns.PickupContainerItem) then
                        pickupCall = ns.PickupContainerItem
                    else
                        pickupCall = _G.PickupContainerItem
                    end
                    if callable(pickupCall) then
                        guarded(pickupCall, prepared.bag, prepared.slot)
                        record.remerge = "attempted"
                    else
                        record.remerge = "unavailable"
                    end
                end
            end
            guarded(_G.ClearCursor)
            return result(prepared, record, { call = "PostAuction" })
        end
        guarded(_G.ClearCursor)
        -- Called, and the client said nothing — which is what a legacy post looks
        -- like whether it worked or not. The outcome is the observation chain's.
        return result(prepared, nil, {
            call = "PostAuction", buyoutCopper = buyout, minBidCopper = buyout,
            durationIndex = prepared.durationIndex, outcome = "unknown",
            stagedSplit = splitStranded,
        })
    end

    -- ── The modern path: no staging, one handle, one call ───────────────────
    local surface = modernSurface(prepared.commodity)
    if not surface then return commitRefusal(prepared, "adapter_unsupported") end

    local handle = prepared.item
    if type(handle) == "table" and callable(handle.IsValid) then
        local ok, valid = pcall(handle.IsValid, handle)
        if not ok or valid ~= true then
            -- A bag reshuffle between build and confirm: re-derive the anchor once,
            -- and failing that stop and show the difference rather than posting from
            -- a handle the client no longer honours.
            local anchor = anchorSlot(prepared.itemId, prepared.variant)
            local rebuilt = anchor and itemLocationFor(anchor.bag, anchor.slot) or nil
            if rebuilt == nil then
                return commitRefusal(prepared, "client_refused")
            end
            handle = rebuilt
            prepared.item = rebuilt
        end
    end

    local call = prepared.commodity and "C_AuctionHouse.PostCommodity"
        or "C_AuctionHouse.PostItem"
    local token = armCall(prepared.taskUid, call)
    -- The call's arguments, held as ONE tuple: if the client answers
    -- `needsConfirmation`, the second press has to hand `ConfirmPost*` exactly these
    -- (Blizzard's own sell frames cache them and replay them with `SafeUnpack`).
    local tuple
    if prepared.commodity then
        -- The only per-unit money field in the family: passing a stack total here
        -- posts at `quantity` times the confirmed price.
        tuple = { n = 4, handle, prepared.durationIndex, prepared.quantity,
            prepared.unitCopper }
    else
        local buyout = prepared.unitCopper * prepared.quantity
        tuple = { n = 5, handle, prepared.durationIndex, prepared.quantity, buyout, buyout }
    end
    local called, answered = pcall(surface.post, unpack(tuple, 1, tuple.n))
    local verdict = refusalVerdict(token)
    if verdict then
        latch(verdict)
        return result(prepared, select(2, refuse(verdict, { call = call })),
            { call = call })
    end
    -- The modern call answers `needsConfirmation`, and `true` is the client asking
    -- for a SECOND player click. `ConfirmPostItem` is never called on our own: the
    -- row stays where it is, says what it is waiting for, and carries the tuple the
    -- player's second press replays.
    if called and answered == true then
        return result(prepared,
            select(2, refuse("awaiting_client_confirmation", { call = call })),
            { call = call, needsConfirmation = true, pendingPost = tuple })
    end
    if not called or answered == nil then
        -- Nothing came back at all: on this generation the call answers a boolean
        -- when it runs, so an absent answer is the client declining to run it.
        return result(prepared, select(2, refuse("client_refused", { call = call })),
            { call = call })
    end
    return result(prepared, nil, {
        call = call,
        unitCopper = prepared.unitCopper,
        totalCopper = prepared.unitCopper * prepared.quantity,
        durationIndex = prepared.durationIndex,
        outcome = "unknown",
    })
end

-- ── The adapter ─────────────────────────────────────────────────────────────

local function enabled()
    -- The family's own vote, narrower than the two switches above it: a client whose
    -- post call this session has already refused stays off until the player asks
    -- again through the try-the-button affordance.
    return not latchStands()
end

local function describe()
    local capability = BBB:AHPostCapability()
    return {
        available = capability.available,
        reason = capability.reason,
        generation = capability.generation,
    }
end

local function dryRun(task)
    if task == nil then return "no_task" end
    local capability = BBB:AHPostCapability()
    if not capability.available then return "blocked_protection" end
    if combatLocked() then return "blocked_protection" end
    if BBB:ActionMechanism("post") == "player-executes" then return "blocked_protection" end
    return "ready"
end

local function prepare(task)
    return BBB:AHPostPrepare(task)
end

-- The arm the registry opens. Nothing is configured on a secure frame here — the
-- post family's mechanism is our own button's OnClick — so what this records is the
-- generation the arm was made under, which is what the commit re-checks.
local function arm(prepared)
    if type(prepared) ~= "table" then return false end
    prepared.armToken = armCall(prepared.taskUid, nil)
    return true
end

-- The post-action reads belong to the queue half's observation chain below: the
-- owned-list diff, the modern created/error events, and the timeout that leaves a
-- legacy post `unknown` rather than `failed`. Resolved at CALL time, because the
-- queue half is defined further down this same file.
local function observe()
    if not callable(BBB.AHPostOutcome) then return nil end
    local ok, outcome = pcall(BBB.AHPostOutcome, BBB)
    if not ok then return nil end
    return outcome
end

BBB:RegisterActionAdapter({
    family = "post",
    enabled = enabled,
    describe = describe,
    dryRun = dryRun,
    prepare = prepare,
    arm = arm,
    commit = commit,
    observe = observe,
})

-- ════════════════════════════════════════════════════════════════════════════
--  THE QUEUE HALF (ES-AUC-09)
-- ════════════════════════════════════════════════════════════════════════════
--
-- The half above answers "can this client post, and with which arguments". This
-- one answers the four questions that spend the player's money: WHICH row, at
-- WHAT price, WHEN it may arm, and what actually happened afterwards.
--
-- THE PRICE WALKS ITSELF DOWN IF THE ARITHMETIC IS SLOPPY. `lowest` is the lowest
-- COMPETING unit buyout — the player's own listings excluded before the minimum is
-- taken — because a poster who listed at 100 c would otherwise see their own 100 c
-- as the market on the next dock open, undercut it to 99, then 98, down to the
-- floor, with a fresh player confirmation each time so the confirmation model never
-- catches it. And where the read cannot support the arithmetic — a page-capped
-- sample, or owner cells the client has not cached — the row BLOCKS rather than
-- approximating, because undercutting a number we do not have is exactly the
-- shape that mistake takes.
--
-- A REVALIDATION THAT FALLS THROUGH IS NOT A REVALIDATION. The confirm path reads
-- only locally-readable state and issues NO query (a search result cannot arrive
-- inside the click that must make the call, and a post issued from a results
-- handler would be refused), so a price older than the arming window DISARMS the
-- row: the click re-prices it and posting costs a second, fresh click. A moved
-- price, a short bag stack and a shrunken cap each stop and show the difference.
--
-- NO TIMER INVOKES A POST. The only clock in this half is the observation
-- window's deadline, and the one thing it does is decide what to RECORD.

-- ── Queue tunables ──────────────────────────────────────────────────────────
--
-- Each is `X or default` so a test can pin it and a build that loads this file
-- twice keeps the first value (Constants.lua's stored-number rule).

-- How long a priced snapshot may render. The DISPLAY bound: past it the row falls
-- back to "not priced yet" rather than showing a figure that aged out, and
-- re-prices when it takes focus.
BBB.AH_PRICE_MAX_AGE = BBB.AH_PRICE_MAX_AGE or 30

-- How many rows one build prices ahead of the player. Two hundred searches before
-- the first click is not a queue, it is a wait; the rest price on focus.
BBB.AH_QUEUE_BUILD_MAX_ITEMS = BBB.AH_QUEUE_BUILD_MAX_ITEMS or 40

-- How long the outcome window stays open after the protected call. A window that
-- closed sooner would read a slow server as silence; one that stayed open longer
-- would attribute the player's NEXT post to this one.
BBB.AH_POST_OBSERVE_TIMEOUT = BBB.AH_POST_OBSERVE_TIMEOUT or 10

-- How long a post the client is holding for the player's second press waits for
-- that press. The PLAYER's clock rather than the client's: they are reading the
-- game's own warning, so it runs longer than the outcome window above. Past it the
-- attempt closes at `unknown` and the row stops offering the press, because a
-- confirmation made after the attempt closed would list an auction no window is
-- watching.
BBB.AH_POST_AWAIT_TIMEOUT = BBB.AH_POST_AWAIT_TIMEOUT or 60

-- How many unresolved attempts the SavedVariables log carries (§9.6). The bound is
-- what stops a player who never opens the auction house again from growing the
-- saved file without limit.
BBB.AH_ACTION_LOG_MAX = BBB.AH_ACTION_LOG_MAX or 200

-- Whether row N+1's search is issued while the player confirms row N. Default on:
-- it is what makes the arming gate a cache hit rather than a round trip, and it is
-- a P1 request, so a focus or a confirm-time re-price preempts it.
BBB.AH_POST_PREWARM_ENABLED = BBB.AH_POST_PREWARM_ENABLED ~= false

-- ── Closed vocabularies ─────────────────────────────────────────────────────

-- What a row can be. `armed_stale` is not a refusal: it is a row whose figure aged
-- past the arming window, which the next click re-prices.
BBB.AH_POST_ROW_STATES = { "ready", "deferred", "blocked", "skipped", "armed_stale" }

-- Why a row is waiting rather than refusing. Every one of them clears on its own
-- terms — a focus, a released reservation, the item's data arriving, the sweep
-- finishing, the next auction-house visit — and none of them arms a timer.
BBB.AH_POST_DEFER_REASONS = {
    "not_priced", "reserved", "item_data_pending", "scan_running", "budget_spent",
    "price_stale",
}

-- What the consumed search answer can say about the market it read. `partial` and
-- `owner_unknown` are what AUC-D4 refuses to undercut against.
BBB.AH_POST_LOWEST_SCOPES = { "market", "partial", "owner_unknown", "empty" }

-- What the observation window can conclude. `unknown` is FIRST-CLASS rather than a
-- failure: on the legacy generation it is the EXPECTED outcome, because that lane
-- publishes no per-action result signal at all.
BBB.AH_POST_OUTCOMES = { "confirmed", "failed", "unknown" }

-- What a revalidation can have found changed. Each is a difference the player
-- confirms on its own fresh click, never a substitution.
BBB.AH_POST_DIFF_KINDS = { "shortfall", "price_moved", "cap_reduced" }

-- Every word a ROW can carry, over the three sets above: the adapter's wire
-- vocabulary, the choke's, the floor's skip word and this lane's own waiting
-- states. Published as one array because the surface iterates it and because a
-- token outside it is a row that renders nothing at all.
local ROW_REASONS = {}
do
    local seen = {}
    local function add(word)
        if type(word) ~= "string" or seen[word] then return end
        seen[word] = true
        ROW_REASONS[#ROW_REASONS + 1] = word
    end
    for _, word in ipairs(BBB.AH_POST_BLOCK_REASONS) do add(word) end
    for _, word in ipairs(BBB.AH_POST_DEFER_REASONS) do add(word) end
    -- The choke's own words for a row this build will not arm. They are the
    -- reasons `BBB:WorkflowActionTask` answers with, and the queue renders them
    -- verbatim rather than folding them into one bucket.
    for _, word in ipairs({ "plan_stale", "wrong_realm", "schema_unsupported",
                            "revalidation_diff", "throttled", "cap_exceeded" }) do
        add(word)
    end
    -- Both readings of the floor switch, so the set is complete whichever way an
    -- install has it set.
    add("below_min")
    add("price_moved")
end
BBB.AH_POST_ROW_REASONS = ROW_REASONS

-- ── Sentences ───────────────────────────────────────────────────────────────
--
-- Resolved at CALL time, one home each: `Locales\enUS.lua` loads after this file,
-- so a label captured at module load is nil for the whole session.

local DEFER_TEXT = {
    not_priced = function()
        return label("AH_POST_DEFER_NOT_PRICED", "not priced yet")
    end,
    reserved = function()
        return label("AH_POST_DEFER_RESERVED",
            "another row in this queue is holding these")
    end,
    item_data_pending = function()
        return label("AH_POST_DEFER_ITEM_DATA",
            "the game has not loaded this item yet")
    end,
    scan_running = function()
        return label("AH_POST_DEFER_SCAN_RUNNING",
            "a market scan is running — it finishes first")
    end,
    budget_spent = function()
        return label("AH_POST_DEFER_BUDGET_SPENT",
            "this visit's searches are spent — close and reopen the auction house")
    end,
    price_stale = function()
        return label("AH_POST_DEFER_PRICE_STALE", "re-checking the price")
    end,
}

--- The player-facing sentence for a waiting row, or nil for a token outside the
--- closed set. Nil rather than the token: a surface that rendered `budget_spent`
--- is a surface nobody proof-read.
function BBB:AHPostDeferText(reason)
    local entry = type(reason) == "string" and DEFER_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- The sentence for an outcome the observation window closed on.
function BBB:AHPostOutcomeText(outcome)
    if outcome == "confirmed" then
        return label("AH_POST_OUTCOME_CONFIRMED", "listed")
    elseif outcome == "failed" then
        return label("AH_POST_OUTCOME_FAILED",
            "the game refused the post — nothing was listed")
    elseif outcome == "unknown" then
        return label("AH_POST_OUTCOME_UNKNOWN",
            "we could not confirm — check your auctions")
    end
    return nil
end

--- The sentence a difference is confirmed with. The reduced post is the DIFF's own
--- button, so its number is in its own sentence.
function BBB:AHPostDiffText(diff)
    if type(diff) ~= "table" then return nil end
    if diff.kind == "shortfall" then
        return BBB.FormatLabel("AH_POST_DIFF_SHORTFALL",
            "post %d instead of %d", diff.now or 0, diff.was or 0)
    elseif diff.kind == "price_moved" then
        return BBB.FormatLabel("AH_POST_DIFF_PRICE_MOVED",
            "the price moved to %d copper each", diff.now or 0)
    elseif diff.kind == "cap_reduced" then
        return BBB.FormatLabel("AH_POST_DIFF_CAP_REDUCED",
            "your posting cap allows %d more", diff.now or 0)
    end
    return nil
end

--- The status line's own half-sentence: what is left of the visit's SHARED
--- targeted-search budget, which the cancel lane spends from too.
function BBB:AHPostSearchBudgetText()
    local _, _, remaining = self:WorkflowSearchBudget()
    return BBB.FormatLabel("AH_POST_SEARCHES_LEFT",
        "%d searches left this visit", tonumber(remaining) or 0)
end

-- The sentence for the one refusal AUC-D4 makes that the adapter's own table does
-- not name: an undercut against a read that cannot support it.
local function lowestUnknownText()
    return label("AH_POST_BLOCK_LOWEST_UNKNOWN",
        "the whole market could not be read — nothing was undercut")
end

-- The choke's own words, which the queue renders VERBATIM rather than folding into
-- one bucket. Only the ones the adapter's table and the registry's do not already
-- have a sentence for live here — three homes for one refusal is how a player comes
-- to believe two of them are different states.
local ROW_TEXT = {
    wrong_realm = function()
        return label("AH_POST_ROW_WRONG_REALM",
            "this post belongs to another realm and faction")
    end,
    schema_unsupported = function()
        return label("AH_POST_ROW_SCHEMA_UNSUPPORTED",
            "this task list is newer than this addon — update it")
    end,
    revalidation_diff = function()
        return label("AH_POST_ROW_REVALIDATION_DIFF",
            "something changed — check the difference before posting")
    end,
    throttled = function()
        return label("AH_POST_ROW_THROTTLED",
            "the auction house is busy — try again in a moment")
    end,
    cap_exceeded = function()
        return label("AH_POST_ROW_CAP_EXCEEDED",
            "your posting cap for this item is already full")
    end,
}

--- The player-facing sentence for a row's refusal, wherever its word came from.
--- Nil for a token outside every set, because a surface that rendered `qty_short`
--- is a surface nobody proof-read.
function BBB:AHPostRowText(reason)
    local own = self:AHPostRefusalText(reason)
    if own then return own end
    local entry = type(reason) == "string" and ROW_TEXT[reason] or nil
    if entry then return entry() end
    if callable(self.ActionReasonText) then
        local ok, text = pcall(self.ActionReasonText, self, reason)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

-- ── Small helpers ───────────────────────────────────────────────────────────

-- The frame clock, in the coordinator's own idiom, and NIL where the client
-- publishes neither. Nil rather than 0: a constant zero would make every age read
-- zero, so a snapshot taken an hour ago would arm as though it were fresh.
local function frameClock()
    if callable(_G.GetTimePreciseSec) then
        local ok, value = pcall(_G.GetTimePreciseSec)
        if ok and type(value) == "number" then return value end
    end
    if callable(_G.GetTime) then
        local ok, value = pcall(_G.GetTime)
        if ok and type(value) == "number" then return value end
    end
    return nil
end

-- A money leaf's copper, or nil. The wire's leaf is `{copper, source}` or a
-- reasoned absence `{reason}`, and an absence carries no number: it must never
-- read as zero, which on a floor would post at any price at all.
local function leafCopper(leaf)
    if type(leaf) ~= "table" then return nil end
    local copper = tonumber(leaf.copper)
    if copper == nil or copper ~= copper or copper < 0 then return nil end
    if copper ~= math.floor(copper) or copper >= 2 ^ 53 then return nil end
    return copper
end

-- The item id inside a canonical item key (`i:2589`, `i:2589:12`), plus the suffix
-- where the key carries one. A key this build cannot parse is a row REFUSED rather
-- than an itemID match: a substitution on a money surface is worse than a refusal.
local function parseItemKey(key)
    if type(key) ~= "string" then return nil, nil end
    local id, suffix = key:match("^i:(%d+):(%d+)$")
    if id then return tonumber(id), tonumber(suffix) end
    id = key:match("^i:(%d+)$")
    if id then return tonumber(id), nil end
    return nil, nil
end

-- The reservation ledger's key: item AND variant, because two random-suffix greens
-- with one id are two different stacks and a shared reservation would hold the
-- wrong one.
local function identityKey(itemId, variant)
    return tostring(itemId) .. ":" .. tostring(variant or 0)
end

-- ── Lane state ──────────────────────────────────────────────────────────────
--
-- Per SESSION and none of it in SavedVariables except the pending log below: a
-- stale queue and a stale reservation are exactly the wrong things to persist.

local queue = {}             -- ordered rows, the plan's own display order
local rowsByUid = {}         -- taskUid -> row
local reservations = {}      -- identity -> units this queue is holding
local buildRun = nil         -- the in-flight build
local focusedUid = nil
local attempt = nil          -- the outstanding post, or nil
local lastOutcome = nil
local observeFrame = nil
local observeEvents = false
local foreignRefusals = 0
local roundTripSeconds = 0
local postCalls = 0

-- ── The arming window, DERIVED ──────────────────────────────────────────────

--- Record one observed search round trip, in seconds. The lane measures what this
--- client's auction house actually costs rather than asserting a number: the
--- repo's own measurement is ~1.86 s per legacy page on top of a 0.5 s scheduling
--- floor, and a literal three-second window would make the staleness disarm the
--- NORMAL path — two clicks and two round trips for every post.
function BBB:AHPostObserveRoundTrip(seconds)
    local value = tonumber(seconds)
    if value == nil or value ~= value or value < 0 or value >= math.huge then
        return roundTripSeconds
    end
    if value > roundTripSeconds then roundTripSeconds = value end
    return roundTripSeconds
end

-- How old a priced row may be and still ARM, and which half decided it.
--
-- `max(AHC_REFRESH_MIN + AHC_RESPONSE_TIMEOUT, 4 x observed round trip)`. The
-- first term is the floor a client cannot beat — a P1 pre-warm cannot re-fire
-- inside the refresh minimum and a request has the response timeout to answer —
-- and the second is this client's own measured latency. Answers those seconds and
-- the source word — `floor` or `observed` — naming which half decided them.
function BBB:AHPostRevalidateMaxAge()
    local refresh = tonumber(BBB.AHC_REFRESH_MIN) or 3
    local timeout = tonumber(BBB.AHC_RESPONSE_TIMEOUT) or 8
    local floorSeconds = refresh + timeout
    local derived = 4 * roundTripSeconds
    if derived > floorSeconds then return derived, "observed" end
    return floorSeconds, "floor"
end

-- ── The market key (§6.1 step 7) ────────────────────────────────────────────

--- This character's realm-faction key, CONSTRUCTED rather than read off
--- `BBB:GetRealmKey()`.
---
--- The shipped accessor drops the faction suffix on a non-Classic client, and the
--- post cap is counted per realm-faction on EVERY flavor — Retail's auction house
--- is faction-blind and connected-realm-merged, and the row says so, but the key
--- the server scoped the task by still carries the faction.
function BBB:AHPostMarketKey()
    local realm = callable(self.GetRealmName) and self:GetRealmName() or nil
    local faction = callable(self.GetFactionKey) and self:GetFactionKey() or nil
    if type(realm) ~= "string" or realm == "" then return nil end
    if type(faction) ~= "string" or faction == "" then return nil end
    return realm .. "-" .. faction
end

-- Does a task's `realm_faction` scope name the market this character stands in?
--
-- BOTH readings are accepted, and the reason is a divergence rather than
-- indecision: the site scopes every task `<Realm>-<Faction>` on EVERY flavor, while
-- `BBB:GetRealmKey()` is the DATA key and drops the faction suffix on a non-Classic
-- client, so on a modern realm the two accessors name the same market with
-- different strings. `BBB:GetMarketKey()` is the market identity and equals the data
-- key on Classic.
--
-- THE THIRD reading is the realm as the CLIENT spells it. Both keys above are built
-- on `GetRealmName`, which answers the NORMALIZED spelling (spaces, hyphens and
-- periods stripped), while the site composes every scope from the display name the
-- character upload hands it — so on any realm whose name carries a separator the
-- two never met. `BBB:MatchesDisplayRealmScope()` is the choke's own comparison,
-- spent here rather than rebuilt for the reason the whole block below gives.
--
-- THE PLAN CHOKE'S GATE 4 ACCEPTS THE SAME THREE READINGS (`Bridge.lua`, the
-- `scopeKind == "realm_faction"` arm), so this lane is a SECOND gate with the same
-- reading rather than a narrower one: refusing a scope the choke has already
-- admitted would take the lane down on exactly the client the market key exists for.
--
-- WHERE THE TWO DELIBERATELY DIFFER, because "exactly this shape" used to be the
-- whole claim and it is not the whole truth: gate 4 spends the SHARED accessor
-- `BBB:GetMarketKey()`, under pcall. This lane spends `BBB:AHPostMarketKey()`
-- instead, which builds the same `<Realm>-<Faction>` string from the same two
-- accessors and then REJECTS a nil or empty half. That is not duplication for its
-- own sake: `GetMarketKey` concatenates without checking, so a client that has not
-- settled its identity yet makes it RAISE, and this function's callers want a
-- refusal they can report rather than an error inside a posting attempt. Same key
-- on every client that answers; a nil rather than a raise on one that does not.
local function scopeMatches(self, scopeValue)
    if type(scopeValue) ~= "string" then return false end
    if scopeValue == self:AHPostMarketKey() then return true end
    local ok, realmKey = pcall(self.GetRealmKey, self)
    if ok and scopeValue == realmKey then return true end
    local displayOk, displayMatched = pcall(self.MatchesDisplayRealmScope, self, scopeValue)
    return displayOk and displayMatched == true
end

-- ── AUC-D4: the pricing rule ────────────────────────────────────────────────

-- The unit price a row would post at, or nil plus the word that stopped it.
--
-- The whole rule in one place, because three call sites deciding it three ways is
-- how a queue comes to render one number and post another:
--
--   * a query that never RAN is not a market with no listings — it blocks;
--   * an undercut against a `partial` or `owner_unknown` read blocks, because
--     undercutting a number we do not have is how the lane walks its own price
--     down;
--   * no competing listing at all prices at the operation's normal figure;
--   * otherwise the competing lowest minus the configured undercut, never below
--     one copper;
--   * and then the adapter's own ceiling clamp, money grain and floor refusal.
--
-- `action` is the normalized block (numbers, not wire leaves) and `snapshot` is
-- `{ state, lowest, scope }`. The word beside a nil price is a wire word, or
-- `BBB.AH_SKIP_REASON_BELOW_MIN`.
function BBB:AHPostPrice(action, snapshot)
    if type(action) ~= "table" then return nil, "validation_failed" end
    snapshot = type(snapshot) == "table" and snapshot or {}
    if snapshot.state == "unavailable" then return nil, "client_refused" end

    local undercut = tonumber(action.undercutCopper) or 0
    local scope = snapshot.scope
    if undercut > 0 and (scope == "partial" or scope == "owner_unknown") then
        return nil, "client_refused"
    end

    local lowest = tonumber(snapshot.lowest)
    local candidate
    if lowest == nil then
        -- The honest reading of "nobody else is selling": the operation's own
        -- normal figure, which is what the compiler put there for exactly this.
        candidate = tonumber(action.normalUnitCopper) or tonumber(action.unitBuyoutCopper)
        if candidate == nil then return nil, "validation_failed" end
    else
        candidate = lowest - undercut
        -- One copper is the floor of the money system itself; the operation's own
        -- floor decides below.
        if candidate < 1 then candidate = 1 end
    end
    return self:AHPostUnitPrice(action, candidate)
end

-- ── The consumed search answer ──────────────────────────────────────────────

-- The competing per-unit minimum of one search answer, and the SCOPE that answer
-- can support. `rows` reaches us already own-excluded, bid-only-excluded and
-- ranked cheapest-first by the search adapter, so the head IS the minimum and
-- nothing here re-ranks it.
--
-- The scope is the honest half:
--
--   `market`        the whole listing was read, or the rows read are attestably
--                   the cheapest ones (the sort pinned AND confirmed to have
--                   taken), so everything past the window is dearer.
--   `partial`       a page-capped read that cannot attest that.
--   `owner_unknown` a row at or below the candidate minimum whose owner cell the
--                   client has not cached: it may be OURS, and undercutting our
--                   own listing is the walk-down this rule exists to stop.
--   `empty`         the query ran and the market has none of ours to compete with.
local function lowestOf(result)
    if type(result) ~= "table" then return nil, "empty", 0 end
    local rows = result.rows
    if type(rows) ~= "table" or #rows == 0 then return nil, "empty", 0 end
    local head = rows[1]
    local count = tonumber(head.count) or 0
    local buyout = tonumber(head.buyoutCopper) or 0
    if count <= 0 or buyout <= 0 then return nil, "empty", 0 end
    local lowest = math.floor(buyout / count)

    local scope = "partial"
    if result.whole == true then
        scope = "market"
    elseif result.sortPinned == true and result.sortConfirmed == true then
        scope = "market"
    end

    -- Cold rows, counted rather than assumed away: a unit-price-sorted read hits
    -- the CHEAPEST rows first, which are exactly the ones most likely to be
    -- uncached, so a blanket refusal on any cold row would block most rows on a
    -- busy realm. Only a cold row at or below the candidate minimum can change the
    -- answer, so only that one downgrades the scope.
    local cold = 0
    for _, row in ipairs(rows) do
        if row.hasAllInfo == false then
            local rowCount = tonumber(row.count) or 0
            local rowBuyout = tonumber(row.buyoutCopper) or 0
            if rowCount > 0 and rowBuyout > 0 then
                cold = cold + 1
                if math.floor(rowBuyout / rowCount) <= lowest then
                    scope = "owner_unknown"
                end
            end
        end
    end
    return lowest, scope, cold
end

-- ── The pending log (§9.6) ──────────────────────────────────────────────────

-- `db.global.ahActions`, scoped to the account generation: a rotation throws the
-- whole table and the ordinal away rather than carrying attempts from another era
-- into this one.
local function actionStore(self)
    local generation = callable(self.CollectionGeneration)
        and self:CollectionGeneration() or nil
    if generation == nil then return nil end
    local ok, store = pcall(self.GlobalTable, self, "ahActions")
    if not ok or type(store) ~= "table" then return nil end
    if store.generation ~= generation then
        store.generation = generation
        store.ordinal = 0
        store.pending = {}
    end
    if type(store.pending) ~= "table" then store.pending = {} end
    if type(store.ordinal) ~= "number" then store.ordinal = 0 end
    return store
end

--- Record one attempt whose outcome is not yet known, bounded oldest-first.
--- Six scalars per row and no more: this is the intent-to-outcome link a `/reload`
--- between the protected call and the owned-list refresh would otherwise lose.
function BBB:AHPostRememberPending(row)
    if type(row) ~= "table" then return nil end
    local store = actionStore(self)
    if not store then return nil end
    local cap = math.max(1, math.floor(tonumber(BBB.AH_ACTION_LOG_MAX) or 200))
    while #store.pending >= cap do table.remove(store.pending, 1) end
    store.ordinal = store.ordinal + 1
    local entry = {
        ordinal = store.ordinal,
        taskUid = row.taskUid,
        itemId = row.itemId,
        qty = row.qty,
        totalCopper = row.totalCopper,
        at = row.at,
    }
    store.pending[#store.pending + 1] = entry
    return entry.ordinal
end

--- The attempts whose outcome is still unknown, oldest first, as fresh records.
function BBB:AHPostPending()
    local out = {}
    local store = actionStore(self)
    if not store then return out end
    for index, held in ipairs(store.pending) do
        local copy = {}
        for key, value in pairs(held) do copy[key] = value end
        out[index] = copy
    end
    return out
end

--- Retire one pending row by its ordinal.
function BBB:AHPostRetirePending(ordinal)
    local store = actionStore(self)
    if not store then return false end
    for index = #store.pending, 1, -1 do
        if store.pending[index].ordinal == ordinal then
            table.remove(store.pending, index)
            return true
        end
    end
    return false
end

-- ── Receipts ────────────────────────────────────────────────────────────────

-- The plan's own stamps, read fresh: the wire pairs uid and revision in both
-- directions, and a row carrying a revision the plan does not have is a row the
-- server refuses.
local function planStamps(self, taskUid)
    if not callable(self.WorkflowPlanState) then return nil end
    local ok, state = pcall(self.WorkflowPlanState, self)
    if not ok or type(state) ~= "table" then return nil end
    if state.planSequence == nil then return nil end
    local revision
    if taskUid ~= nil and callable(self.WorkflowTasks) then
        local tasksOk, tasks = pcall(self.WorkflowTasks, self)
        if tasksOk and type(tasks) == "table" then
            for _, task in ipairs(tasks) do
                if task.taskUid == taskUid then revision = task.revision break end
            end
        end
        if revision == nil then return nil end
    end
    return {
        planSequence = state.planSequence,
        deviceRef = state.deviceRef,
        taskUid = taskUid,
        taskRevision = revision,
    }
end

-- One receipt. NO `family` is ever passed from this lane: the family key is the
-- writer's opt-in dedupe for family-WIDE facts, and folding a per-task refusal
-- into it would let one task's `throttled` suppress the next task's.
local function receipt(self, event, taskUid, extra)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local details = planStamps(self, taskUid)
    if not details then return false end
    for key, value in pairs(extra or {}) do details[key] = value end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

-- ── The rows ────────────────────────────────────────────────────────────────

-- Forward-declared because they are defined beside the reservation ledger they
-- act on, below the reads that call them: a `local function` referenced from a
-- function defined EARLIER in the file resolves to a nil global instead, which is
-- silent until the first call.
local setState, ageRow

-- The post the client is holding for the player's second press, in the figures the
-- bar shows for it: the quantity it will list and its unit and total prices. Read
-- off the very tuple that press replays, so the bar cannot show one post while the
-- press confirms another — a reduced post included, whose quantity is not the
-- task's. Nil where the row holds no such post.
local function heldFigures(row)
    if not row.awaitingConfirmation then return nil end
    local tuple = row.pendingPost
    if type(tuple) ~= "table" then return nil end
    local quantity = positiveInt(tuple[3])
    local money = positiveInt(tuple[4])
    if not quantity or not money then return nil end
    if row.commodity then
        return { quantity = quantity, unitCopper = money, totalCopper = money * quantity }
    end
    -- The item call's money is the per-auction TOTAL (AUC-D8), `unitCopper x
    -- quantity` exactly, so the unit is its quotient.
    return { quantity = quantity, unitCopper = money / quantity, totalCopper = money }
end

local function rowModel(row, licensed)
    local model = {
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        itemId = row.itemId,
        itemName = row.itemName,
        variant = row.variant,
        title = row.title,
        state = row.state,
        reason = row.reason,
        splitStranded = row.splitStranded,
        sentence = row.sentence,
        qty = row.qty,
        stackSize = row.stackSize,
        numStacks = row.numStacks,
        durationHours = row.durationHours,
        capRemaining = row.capRemaining,
    }
    if type(row.diff) == "table" then
        local diff = {}
        for key, value in pairs(row.diff) do diff[key] = value end
        model.diff = diff
    end
    -- The §4.2 bound, as a property of the MODEL rather than of the renderer: only
    -- the focused row and the one next to confirm carry live market figures, and
    -- every other row carries nothing from which one could be reconstructed.
    if licensed and row.live then
        local live = {}
        for key, value in pairs(row.live) do live[key] = value end
        model.live = live
        -- A latched shortfall offers a different post from the priced one, and its
        -- acceptance lists THAT post: its own total rides with the difference, so the
        -- bar never shows the total of the post the difference replaced.
        local diff = model.diff
        if diff ~= nil and diff.kind == "shortfall" and positiveInt(diff.now)
            and positiveInt(live.unitCopper) then
            diff.totalCopper = live.unitCopper * diff.now
        end
    end
    -- The held post is the in-flight action itself, under the same bound.
    if licensed then model.pending = heldFigures(row) end
    return model
end

--- The queue, in the plan's own order, as fresh per-call row models.
function BBB:AHPostQueue()
    local licensedCount = math.max(0,
        math.floor(tonumber(BBB.AH_LOWEST_VISIBLE_ROWS) or 2))
    local out, licensed = {}, 0
    for index, row in ipairs(queue) do
        ageRow(self, row)
        local allow = false
        if row.taskUid == focusedUid then
            allow = true
        elseif licensed < licensedCount and row.state == "ready" then
            allow = true
        end
        if allow then licensed = licensed + 1 end
        out[index] = rowModel(row, allow and licensed <= licensedCount)
    end
    return out
end

--- One row by its task uid, as a fresh model. The focused row is licensed by
--- construction, which is what makes the confirmation surface renderable at all.
function BBB:AHPostRow(taskUid)
    local row = rowsByUid[taskUid]
    if not row then return nil end
    ageRow(self, row)
    return rowModel(row, true)
end

--- The reservation ledger, as a fresh copy: session-only, never SavedVariables.
function BBB:AHPostReservations()
    local out = {}
    for key, units in pairs(reservations) do out[key] = units end
    return out
end

-- Is this row's figure young enough to ARM? Event-driven first (a claimed search
-- result for this item crossing the row since its snapshot) and clock-driven
-- second, against the DERIVED window rather than a literal.
local function rowFresh(self, row)
    if row.state ~= "ready" then return false end
    if row.crossed then return false end
    local now, at = frameClock(), row.pricedAt
    if now == nil or at == nil then return true end
    return (now - at) <= self:AHPostRevalidateMaxAge()
end

-- Has this row's figure aged past the DISPLAY bound? A weaker and separate claim
-- from the arming window's: past it nothing renders, past the other nothing arms.
local function rowDisplayable(self, row)
    local now, at = frameClock(), row.pricedAt
    if now == nil or at == nil then return true end
    return (now - at) <= (tonumber(BBB.AH_PRICE_MAX_AGE) or 30)
end

local function releaseRow(row)
    if not row or not row.reservedUnits or row.reservedUnits <= 0 then return false end
    local key = identityKey(row.itemId, row.variant)
    local held = (reservations[key] or 0) - row.reservedUnits
    if held <= 0 then held = nil end
    reservations[key] = held
    row.reservedUnits = nil
    return true
end

--- Release a row's hold on the player's stock. The surface's "not this one" press,
--- and what a disarmed or retired row does on its own way out.
function BBB:AHPostAbandon(taskUid)
    local row = rowsByUid[taskUid]
    if not row then return false end
    local released = releaseRow(row)
    if row.state == "ready" or row.state == "armed_stale" then
        row.state = "deferred"
        row.reason = "not_priced"
        row.sentence = self:AHPostDeferText("not_priced")
        row.live = nil
    end
    return released
end

setState = function(self, row, state, reason)
    row.state = state
    row.reason = reason
    row.splitStranded = nil
    if state == "blocked" then
        row.sentence = self:AHPostRowText(reason)
    elseif state == "deferred" then
        row.sentence = self:AHPostDeferText(reason)
    elseif state == "skipped" then
        row.sentence = self:AHPostSkipText()
    else
        row.sentence = nil
    end
    if state ~= "ready" and state ~= "armed_stale" then
        row.live = nil
    end
    -- A row that is WAITING still holds its units: it is queued, its stock is
    -- spoken for, and releasing here would let the row behind it arm against the
    -- same stack while this one is only re-pricing. A row that is blocked or
    -- skipped will not post at all, so its hold goes.
    if state == "blocked" or state == "skipped" then releaseRow(row) end
end

-- A priced row whose figure has aged past the DISPLAY bound renders "not priced
-- yet" rather than a stale number, and does not silently vanish either. Applied at
-- READ time, because ageing is a fact about the clock rather than an event: nothing
-- fires when a snapshot turns thirty-one seconds old.
ageRow = function(self, row)
    if row.state ~= "ready" then return end
    if rowDisplayable(self, row) then return end
    setState(self, row, "deferred", "not_priced")
end

-- ── The build ───────────────────────────────────────────────────────────────

-- Is the contribution sweep holding the query slot? Read for the SENTENCE only —
-- the gate itself is the shared cross-cutting rule, which answers `throttled` for
-- both a sweep and an exhausted budget, and a row that could not say which of the
-- two it was waiting on would tell the player to reopen a house that is already
-- open.
local function sweepRunning(self)
    if not callable(self.GetScanProgress) then return false end
    local ok, progress = pcall(self.GetScanProgress, self)
    if not ok or type(progress) ~= "table" then return false end
    return progress.running == true
end

-- This character's own listed quantity of one item, from the cancel lane's shared
-- owned read (§9.2 step 2 — ONE read serves both lanes). Absent, the cap check has
-- nothing to reduce by and says so rather than guessing.
local function listedQuantity(self, itemId)
    if not callable(self.AHOwnedSnapshot) then return nil end
    local ok, snapshot = pcall(self.AHOwnedSnapshot, self)
    if not ok or type(snapshot) ~= "table" then return nil end
    local total = 0
    for _, row in ipairs(snapshot.rows or {}) do
        if row.itemId == itemId and row.saleStatus ~= 1 then
            total = total + (tonumber(row.count) or 0)
        end
    end
    return total
end

-- The normalized action block the adapter half takes: money as NUMBERS (the wire's
-- leaves resolved once, here, so no later step reads a `{reason}` absence as zero)
-- and the item key parsed into the identity the bag walk matches on.
local function normalizeAction(action)
    local itemId, keySuffix = parseItemKey(action.itemKey)
    if not itemId then return nil, "validation_failed" end
    local variant = keySuffix
    local pet = nil
    if type(action.variant) == "table" then
        variant = tonumber(action.variant.itemSuffix) or variant
        pet = action.variant.battlePetSpeciesID
    end
    local stackSize = tonumber(action.stackSize)
    if stackSize == nil or stackSize < 1 then return nil, "validation_failed" end
    local minUnit = leafCopper(action.minUnitCopper)
    if minUnit == nil then return nil, "validation_failed" end
    return {
        itemKey = { itemId = itemId, variant = variant, battlePetSpeciesID = pet },
        stackSize = stackSize,
        numStacks = tonumber(action.numStacks) or 1,
        qty = tonumber(action.qty) or stackSize,
        durationCode = action.durationCode,
        character = action.character,
        postCapQty = tonumber(action.postCapQty),
        minUnitCopper = minUnit,
        maxUnitCopper = leafCopper(action.maxUnitCopper),
        normalUnitCopper = leafCopper(action.normalUnitCopper),
        unitBuyoutCopper = leafCopper(action.unitBuyoutCopper),
        undercutCopper = leafCopper(action.undercutCopper),
    }
end

-- Price one row from a search answer, and emit the floor's own receipt when the
-- market moved under the player's minimum.
local function priceRow(self, row, ok, result, reason)
    -- A fresh reading retires a latched difference. `row.diff` names the figure the
    -- player agreed to against the one a check computed, and a re-price replaces
    -- both — so a latch that outlived them would hold the row behind an acceptance
    -- press for a difference that no longer exists. Nothing is lost by dropping it:
    -- every check re-runs on the next press and re-latches whatever still stands.
    row.diff = nil
    local state = self:AHPostSnapshotVerdict(ok, result, reason)
    -- Every listing being ours is not a refused query: it is a market with nobody
    -- else in it, which prices at the normal figure.
    if not ok and reason == "own_auction_only" then state = "empty" end
    -- Contention is not a refusal either. A search the arbiter would not run right
    -- now leaves the row WAITING — it prices when it takes focus — rather than
    -- telling the player their client cannot post the item.
    if not ok and reason == "throttled" then
        return setState(self, row, "deferred", "not_priced")
    end
    if state == "unavailable" then
        return setState(self, row, "blocked", "client_refused")
    end

    local lowest, scope, cold = lowestOf(state == "empty" and nil or result)
    row.coldRows = cold
    local price, priceReason = self:AHPostPrice(row.action,
        { state = state, lowest = lowest, scope = scope })
    if not price then
        if priceReason == BBB.AH_SKIP_REASON_BELOW_MIN then
            setState(self, row, "skipped", priceReason)
            receipt(self, "task_skipped", row.taskUid, { reasonCode = priceReason })
            return
        end
        setState(self, row, "blocked", priceReason or "validation_failed")
        if priceReason == "client_refused" and (scope == "partial"
            or scope == "owner_unknown") then
            row.sentence = lowestUnknownText()
        end
        return
    end

    -- The post this row's next press lists, which is what the figure describes: the
    -- total shown is the total posted. A press on the item lanes lists one stack
    -- (AUC-D5); on a commodity the lane collapses the plan's `stackSize x numStacks`
    -- into ONE call (AUC-D9), so a figure sized to one stack showed a fraction of the
    -- money the press moved. The commodity status is the client's own reading, taken
    -- live here exactly as the commit takes it — never the plan's — and contained,
    -- because this runs inside a search answer's callback and walks the bags.
    local quantity = row.stackSize
    local statusOk, status = pcall(self.AHPostCommodityStatus, self, row.action.itemKey)
    if statusOk and status == "commodity" then
        quantity = row.stackSize * (positiveInt(row.numStacks) or 1)
    end
    row.live = {
        lowestCopper = lowest,
        lowestScope = scope,
        lowestAt = frameClock(),
        unitCopper = price,
        quantity = quantity,
        totalCopper = price * quantity,
        coldRows = cold,
    }
    row.pricedAt = frameClock()
    setState(self, row, "ready", nil)
end

-- One targeted search for one row, through the coordinator. Every one of them
-- consults the shared rule first: a sweep can start while a build is running, and
-- another lane can spend the last of the visit's budget between two rows.
local function searchRow(self, row, band, done)
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed then
        if sweepRunning(self) then
            setState(self, row, "deferred", "scan_running")
        else
            setState(self, row, "deferred", "budget_spent")
            receipt(self, "task_blocked", row.taskUid, { reasonCode = "throttled" })
        end
        if done then done(false, why or "throttled") end
        return false
    end
    local handled = false
    local startedAt = frameClock()
    local started = self:AHSearch({
        itemId = row.itemId,
        qty = row.stackSize,
        band = band or "P1",
        family = "post",
        taskUid = row.taskUid,
        runToken = "post:" .. tostring(row.taskUid),
        onDone = function(searchOk, result, searchReason)
            if handled then return end
            handled = true
            if startedAt and frameClock() then
                self:AHPostObserveRoundTrip(frameClock() - startedAt)
            end
            priceRow(self, row, searchOk, result, searchReason)
            if done then done(true, nil) end
        end,
    })
    if not started and not handled then
        handled = true
        priceRow(self, row, false, nil, "adapter_disabled")
        if done then done(true, nil) end
    end
    return true
end

local buildNext

buildNext = function(self)
    if not buildRun or not buildRun.running then return end
    local row = buildRun.rows[buildRun.index]
    if row == nil then
        buildRun.running = false
        buildRun.reason = "complete"
        return
    end
    -- The shared rule FIRST, ahead of this build's own sub-budget: a build that
    -- read its ceiling as zero because the visit's allowance is spent would defer
    -- with "not priced yet" and never tell the player which of the two facts it
    -- was waiting on.
    local allowed = self:WorkflowSearchAllowed()
    if not allowed then
        local waiting = sweepRunning(self) and "scan_running" or "budget_spent"
        for index = buildRun.index, #buildRun.rows do
            setState(self, buildRun.rows[index], "deferred", waiting)
        end
        if waiting == "budget_spent" then
            receipt(self, "task_blocked", row.taskUid, { reasonCode = "throttled" })
        end
        buildRun.running = false
        buildRun.reason = waiting
        return
    end
    if buildRun.searched >= buildRun.ceiling then
        -- Bounded: the rest are deferred rather than searched, and price on focus.
        for index = buildRun.index, #buildRun.rows do
            setState(self, buildRun.rows[index], "deferred", "not_priced")
        end
        buildRun.running = false
        buildRun.reason = "bounded"
        return
    end
    buildRun.index = buildRun.index + 1
    buildRun.searched = buildRun.searched + 1
    -- P0b, not P1: the coordinator's refresh floor is a bound on refreshes NOBODY
    -- pressed, and this run started with the player opening the dock. At P1 a
    -- forty-row build would price one row every three seconds; P0b is the band
    -- §9.2D declares for exactly this — a run the player started, walked at the
    -- token rate rather than the refresh rate.
    searchRow(self, row, "P0b", function(ran)
        if not ran then
            -- The shared rule refused. Every remaining row inherits the same
            -- state, and no timer retries: reopening the auction house is next.
            for index = buildRun.index, #buildRun.rows do
                setState(self, buildRun.rows[index], row.state, row.reason)
            end
            buildRun.running = false
            buildRun.reason = row.reason
            return
        end
        buildNext(self)
    end)
end

-- Build this character's post queue from the resident plan.
--
-- Every `post` task the plan carries reaches the queue: the ones this build will
-- not arm reach it BLOCKED, with the choke's own word and a sentence, because a
-- row that vanished is a row the player cannot ask about. Takes the build's own
-- `opts`, and answers whether a build started with the refusal word where none did.
function BBB:AHPostQueueBuild(opts)
    opts = opts or {}
    queue, rowsByUid, reservations = {}, {}, {}
    buildRun = nil
    focusedUid = nil

    if not callable(self.WorkflowTasks) then return false, "plan_stale" end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return false, "plan_stale" end

    local marketKey = self:AHPostMarketKey()
    local pending = {}
    for _, task in ipairs(tasks) do
        if task.kind == "post" then
            local row = {
                taskUid = task.taskUid,
                taskRevision = task.revision,
                title = task.title,
                qty = task.requestedQty,
                scopeKind = task.scopeKind,
                scopeValue = task.scopeValue,
                order = tonumber(task.displayOrder) or #queue + 1,
            }
            queue[#queue + 1] = row
            rowsByUid[row.taskUid] = row

            local block, blocked = self:WorkflowActionTask(task.taskUid)
            if not block then
                setState(self, row, "blocked", blocked or "validation_failed")
            elseif task.scopeKind == "realm_faction" and marketKey ~= nil
                and not scopeMatches(self, task.scopeValue) then
                setState(self, row, "blocked", "wrong_realm")
            else
                local action, reason = normalizeAction(block)
                if not action then
                    setState(self, row, "blocked", reason or "validation_failed")
                else
                    row.action = action
                    row.itemId = action.itemKey.itemId
                    row.variant = action.itemKey.variant
                    row.stackSize = action.stackSize
                    row.numStacks = action.numStacks
                    row.qty = row.qty or action.qty
                    row.durationHours = select(2, self:AHPostDuration(action.durationCode))
                    pending[#pending + 1] = row
                end
            end
        end
    end
    if #queue == 0 then return false, "no_tasks" end

    table.sort(queue, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return tostring(a.taskUid) < tostring(b.taskUid)
    end)

    -- The pre-search gates, in one pass and in the plan's order, so the
    -- reservation ledger is filled by the rows the player sees first.
    local searchable = {}
    for _, row in ipairs(queue) do
        if row.action then
            local resolved = self:AHPostRowGates(row)
            if resolved then searchable[#searchable + 1] = row end
        end
    end
    if #searchable == 0 then return false, "no_items" end

    local _, _, remaining = self:WorkflowSearchBudget()
    local ceiling = math.max(0, math.floor(tonumber(BBB.AH_QUEUE_BUILD_MAX_ITEMS) or 40))
    if type(remaining) == "number" and remaining < ceiling then ceiling = remaining end

    buildRun = {
        rows = searchable,
        index = 1,
        searched = 0,
        ceiling = ceiling,
        running = true,
    }
    buildNext(self)
    if buildRun and buildRun.reason and buildRun.reason ~= "complete"
        and buildRun.reason ~= "bounded" then
        return false, buildRun.reason
    end
    return true, nil
end

-- The gates a row passes before it costs a search: the item's data, the caged-pet
-- refusal, the bags, the reservation ledger and the account's own posting cap.
-- Published so a focus can re-run them on a row the build deferred. Answers
-- whether the row is searchable.
function BBB:AHPostRowGates(row)
    local action = row.action
    if not action then return false end

    -- Every caged pet auctions as one item id, and the wire's key tuple has one id
    -- cell — so silence here would conflate species in the search, in the render
    -- and in the post-observation diff alike.
    if row.itemId == PET_CAGE_ITEM_ID or action.itemKey.battlePetSpeciesID ~= nil then
        setState(self, row, "blocked", "adapter_unsupported")
        row.sentence = label("AH_POST_BLOCK_CAGED_PET",
            "caged pets are not supported yet — post them by hand")
        return false
    end

    -- The legacy search needs a NAME, and an uncached item answers none. A row
    -- whose name has not resolved never enters a search with no query text and
    -- never renders a nameless row; it re-evaluates when the client answers.
    if callable(self.AHSearchItemName) then
        local nameOk, name = pcall(self.AHSearchItemName, self, row.itemId)
        if nameOk and type(name) == "string" and name ~= "" then
            row.itemName = name
        else
            setState(self, row, "deferred", "item_data_pending")
            return false
        end
    end

    local anchor, anchorReason = anchorSlot(row.itemId, row.variant)
    if not anchor then
        setState(self, row, "blocked", anchorReason or "item_absent")
        return false
    end
    row.have = anchor.total

    -- The account's own posting cap, reduced by what this character already has
    -- listed. The live read can only ever LOWER the compile-time allowance: both
    -- owned-read paths are this character's own list, and the client exposes no
    -- account-wide one.
    if action.postCapQty ~= nil then
        local listed = listedQuantity(self, row.itemId) or 0
        local remaining = action.postCapQty - listed
        if remaining < 0 then remaining = 0 end
        row.capRemaining = remaining
        if remaining < action.stackSize then
            setState(self, row, "blocked", "cap_exceeded")
            return false
        end
    end

    -- The reservation ledger. A row arms against `have - reserved`, arming
    -- reserves, and a row with insufficient unreserved stock WAITS rather than
    -- failing revalidation with a shortfall the player did not cause.
    local key = identityKey(row.itemId, row.variant)
    local held = reservations[key] or 0
    local wanted = action.stackSize * action.numStacks
    local free = row.have - held
    if free < action.stackSize then
        setState(self, row, "deferred", held > 0 and "reserved" or "not_priced")
        if held == 0 then setState(self, row, "blocked", "qty_short") end
        return false
    end
    local reserve = wanted
    if reserve > free then reserve = free end
    reservations[key] = held + reserve
    row.reservedUnits = reserve
    return true
end

--- A read-only view of the queue, for the surface, `/bbb verify` and the harness.
function BBB:AHPostQueueState()
    local counts = { ready = 0, deferred = 0, blocked = 0, skipped = 0, armed_stale = 0 }
    for _, row in ipairs(queue) do
        -- BUCKETED, never indexed raw. The build mints every `post` task's row up
        -- front and settles them one search at a time, so a row the chain has not
        -- reached yet carries NO state — and `counts[nil] = …` RAISES `table index
        -- is nil` in 5.1, which took this whole read-out with it on any queue wider
        -- than the visit could search in one turn. `unqueued` is a tally bucket and
        -- not a row state: the returned shape is unchanged, so `rows` stays the
        -- count of rows and the five named buckets stay the settled ones.
        local state = row.state or "unqueued"
        counts[state] = (counts[state] or 0) + 1
    end
    local _, ceiling, remaining = self:WorkflowSearchBudget()
    return {
        rows = #queue,
        ready = counts.ready,
        deferred = counts.deferred,
        blocked = counts.blocked,
        skipped = counts.skipped,
        stale = counts.armed_stale,
        building = buildRun ~= nil and buildRun.running == true,
        reason = buildRun and buildRun.reason or nil,
        searched = buildRun and buildRun.searched or 0,
        ceiling = buildRun and buildRun.ceiling or 0,
        focusUid = focusedUid,
        budgetCeiling = ceiling,
        budgetRemaining = remaining,
        postCalls = postCalls,
        foreignRefusals = foreignRefusals,
        observing = attempt ~= nil and not attempt.done,
        pending = #self:AHPostPending(),
    }
end

-- ── Focus, the pre-warm, and the key-repeat guard ───────────────────────────

-- Give a row the focus, price it if it has none, and pre-warm the next one.
--
-- Advancing focus is UI guidance, which the assisted-execution boundary permits;
-- what it never does is arm a button, which is why a focus move RELEASES the hold
-- state and a still-held key cannot walk the queue. Answers whether the focus
-- moved, and the refusal word where it did not.
function BBB:AHPostFocus(taskUid)
    local row = rowsByUid[taskUid]
    if not row then return false, "validation_failed" end
    focusedUid = taskUid
    row.hold = nil
    row.armSpent = nil
    if row.state == "blocked" or row.state == "skipped" then
        return false, row.reason
    end
    local needsPrice = row.state ~= "ready" or not rowFresh(self, row)
    if needsPrice then
        searchRow(self, row, "P0", function()
            if BBB.AH_POST_PREWARM_ENABLED then BBB:AHPostPrewarm() end
        end)
        return true, nil
    end
    if BBB.AH_POST_PREWARM_ENABLED then self:AHPostPrewarm() end
    return true, nil
end

--- Issue the next row's search at P1 while the player reads the focused one, so
--- the arming gate is normally a cache hit rather than a round trip. P1 by
--- construction: a focus or a confirm-time re-price preempts it.
function BBB:AHPostPrewarm()
    local seen = false
    for _, row in ipairs(queue) do
        if row.taskUid == focusedUid then
            seen = true
        elseif seen and row.action and row.state ~= "blocked" and row.state ~= "skipped" then
            if row.state ~= "ready" or not rowFresh(self, row) then
                searchRow(self, row, "P1", nil)
            end
            return true
        end
    end
    return false
end

-- A key-down on the focused row's confirm button. Answers whether it ARMED.
--
-- A keypress on a focused button IS a hardware event, so one press is one
-- confirmation — but auto-repeat turns one physical action into a stream of
-- events, and with the queue pre-warmed the staleness disarm that would interrupt
-- it does not fire. So: the repeat flag is refused where the client exposes it,
-- and a key-down with no key-up between arms nothing either way. Answers whether
-- the row armed, and the refusal word where it did not.
function BBB:AHPostKeyDown(taskUid, isRepeat)
    local row = rowsByUid[taskUid]
    if not row then return false, "validation_failed" end
    if isRepeat == true then return false, "key_repeat" end
    if row.armSpent then return false, "needs_focus" end
    if row.hold == "held" then return false, "key_held" end
    row.hold = "held"
    return true, nil
end

--- The key-up that makes the next key-down a fresh press.
function BBB:AHPostKeyUp(taskUid)
    local row = rowsByUid[taskUid]
    if not row then return false end
    row.hold = nil
    return true
end

-- ── The observation window ──────────────────────────────────────────────────

local settleAttempt

-- THE OWNED-LIST EVENTS ARE NOT HERE. The listing is matched against the cancel
-- lane's STORED read (`BBB:AHOwnedSnapshot`), which that lane's own frame refreshes
-- on the same `AUCTION_OWNED_LIST_UPDATE` / `OWNED_AUCTIONS_UPDATED` — and this frame,
-- registered at wire time where the read registers at the visit, heard the event
-- first. Matched there, a legacy post read the list the event had not refreshed yet
-- and sat on "waiting for the game" until the deadline closed it. The read calls
-- `BBB:OnAHPostOwnedRefreshed` once it has stored, which is the one moment the answer
-- to "is our listing there" can have changed.
local OBSERVE_EVENTS = {
    "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_ERROR",
    "AUCTION_HOUSE_POST_WARNING", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN",
}

-- How many of this character's own listings match the attempt's exact figures.
-- `(itemId, buyoutCopper, count)`, where the stored buyout is the STACK TOTAL and
-- therefore the same integer AUC-D8 computed.
local function matchingOwned(self, row)
    if not callable(self.AHOwnedSnapshot) then return nil, nil end
    local ok, snapshot = pcall(self.AHOwnedSnapshot, self)
    if not ok or type(snapshot) ~= "table" then return nil, nil end
    local matches = 0
    for _, owned in ipairs(snapshot.rows or {}) do
        if owned.itemId == row.itemId
            and (tonumber(owned.count) or 0) == row.quantity
            and (tonumber(owned.buyoutCopper) or 0) == row.totalCopper then
            matches = matches + 1
        end
    end
    return matches, snapshot.at
end

-- The most owned rows one created event walks. The owned list is the character's own
-- and runs to hundreds, not thousands; the bound is what keeps an event handler from
-- walking whatever a replaced reader claims.
local CREATED_LOOKUP_MAX = 2000

-- Whether the auction a created event names is, by the client's own owned list,
-- ANOTHER item or another quantity than the attempt's: somebody else's post (the
-- player's own, in the auction house's window) made inside our window. The event
-- carries the auction's id and nothing else, so the owned list is where the id is
-- read back; an id it cannot resolve says nothing either way, and is answered false.
local function createdIsAnother(auctionID, row)
    if type(auctionID) ~= "number" then return false end
    local ns = modernNamespace()
    if not ns or not callable(ns.GetNumOwnedAuctions)
        or not callable(ns.GetOwnedAuctionInfo) then
        return false
    end
    local ok, count = pcall(ns.GetNumOwnedAuctions)
    if not ok or type(count) ~= "number" then return false end
    for index = 1, math.min(count, CREATED_LOOKUP_MAX) do
        local read, info = pcall(ns.GetOwnedAuctionInfo, index)
        if read and type(info) == "table" and info.auctionID == auctionID then
            local key = info.itemKey
            local id = type(key) == "table" and key.itemID or nil
            if type(id) == "number" and id ~= row.itemId then return true end
            local quantity = tonumber(info.quantity)
            return quantity ~= nil and quantity ~= row.quantity
        end
    end
    return false
end

local function observeHandler(self, event, first)
    if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
        -- These events are GLOBAL and fire for any addon's violation. One naming
        -- somebody else is COUNTED and nothing more: without this rule a bystander
        -- addon refused inside our window would emit a false refusal, print "this
        -- client refused" and latch our adapter off for the session.
        local name = type(first) == "string" and first:lower() or nil
        if name ~= nil and name ~= tostring(ADDON_NAME):lower() then
            foreignRefusals = foreignRefusals + 1
        end
        return
    end
    -- A warning dialog raised a frame after a legacy post this lane declined: its
    -- Accept can confirm nothing (see `POST_WARNING` above), so it is taken down.
    -- Blizzard's own handler for this same event is what raises it and may run after
    -- this one, so it is taken down again once the frame's handlers have all run.
    -- Hiding a dialog that can confirm nothing moves nothing; it is not an action.
    if event == POST_WARNING and self:AHPostWarningIsOurs() then
        declinedWarningUntil = nil
        hideWarningDialog()
        local timer = _G.C_Timer
        if type(timer) == "table" and callable(timer.After) then
            pcall(timer.After, 0, hideWarningDialog)
        end
        return
    end
    if not attempt or attempt.done then return end
    if event == "AUCTION_HOUSE_AUCTION_CREATED" then
        -- While the client holds this post for the player's second press, nothing of
        -- ours exists yet: an auction created in that wait is somebody else's (the
        -- player posting by hand in the auction house's own window), for the same
        -- reason an owned-list move in it is. After the call, one the client's own
        -- list names as another item or quantity is somebody else's too, and the
        -- window stays open for ours.
        if attempt.awaiting then return end
        if createdIsAnother(first, attempt) then return end
        attempt.created = true
        return settleAttempt(self)
    end
    if event == "AUCTION_HOUSE_POST_ERROR" then
        attempt.postError = true
        return settleAttempt(self)
    end
    if event == "AUCTION_HOUSE_POST_WARNING" then
        -- A warning is a CATEGORY the row renders, never a raw client string on
        -- the wire, and the row stays armed.
        attempt.warned = true
        return
    end
end

--- The cancel lane's owned read was just STORED (`AHCancel.lua`'s completion
--- handler calls this after it keeps a read). Checked, never taken as the answer: a
--- list that moved without the attempt's exact figures in it is somebody else's
--- fact, and the window stays open for its deadline.
function BBB:OnAHPostOwnedRefreshed()
    if not attempt or attempt.done then return end
    if attempt.awaiting then
        -- The client is holding this post back for a second player press, so
        -- nothing of ours is listed yet: an owned-list diff crossing the window
        -- here is somebody else's fact and is never read as our listing.
        return
    end
    local matches = matchingOwned(self, attempt)
    if matches ~= nil and matches > (attempt.ownedBefore or 0) then
        attempt.listed = true
        settleAttempt(self)
    end
end

local function armObserver(self)
    if observeEvents then return end
    if not observeFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, event, first)
            pcall(observeHandler, BBB, event, first)
        end)
        observeFrame = frame
    end
    -- One pcall per registration: a bare RegisterEvent RAISES on an event this
    -- client does not publish, and a client with no owned-list event still closes
    -- its window honestly at `unknown`.
    for _, event in ipairs(OBSERVE_EVENTS) do
        pcall(observeFrame.RegisterEvent, observeFrame, event)
    end
    observeEvents = true
end

-- Close the outstanding attempt's window and record what happened. Idempotent.
-- Answers the outcome word it recorded, or nil where there was nothing outstanding.
function BBB:AHPostSettle()
    return settleAttempt(self)
end

settleAttempt = function(self)
    local row = attempt
    if not row or row.done then
        return lastOutcome and lastOutcome.outcome or nil
    end

    -- One last look before concluding: the owned list may have refreshed while
    -- another module's handler ran ahead of ours. Skipped while the client is still
    -- holding the post for its second press, for the reason the observer skips it.
    if not row.listed and not row.created and not row.awaiting then
        local matches = matchingOwned(self, row)
        if matches ~= nil and matches > (row.ownedBefore or 0) then row.listed = true end
    end
    row.done = true

    local outcome, reasonCode, basis = "unknown", nil, nil
    if row.refusal then
        outcome, reasonCode = "failed", "client_error"
    elseif row.postError then
        outcome, reasonCode = "failed", "client_error"
    elseif row.created then
        -- The client itself said an auction was created for this call.
        outcome, basis = "confirmed", "client_event"
    elseif row.listed then
        -- The owned-list diff is strong evidence of a LISTING; it is not the
        -- client telling us our call succeeded, and on the legacy generation there
        -- is no signal that would. So the result stays `unknown` while the money
        -- fact is recorded on the basis an inferred attribution honestly carries.
        outcome, basis = "unknown", "confirm_time_unverified"
    end

    local payload = { result = outcome }
    if outcome == "confirmed" or row.listed then
        payload.progress = { qty = row.quantity }
    end
    receipt(self, "action_result_observed", row.taskUid, {
        payload = payload,
        reasonCode = reasonCode,
    })
    if outcome == "failed" then
        receipt(self, "task_blocked", row.taskUid,
            { reasonCode = row.blockReason or "client_refused" })
    end

    -- The ledger evidence, on the `ledger` lane and through its own admission
    -- gate. A missing row is not a sale, for the same reason a missing row is not
    -- a failure: nothing observed, nothing booked.
    if basis ~= nil and callable(self.RecordLedgerObservation) then
        pcall(self.RecordLedgerObservation, self, "post_observed", {
            basis = basis,
            itemId = row.itemId,
            itemName = row.itemName,
            qty = row.quantity,
            unitCopper = row.unitCopper,
            totalCopper = row.totalCopper,
            depositCopper = row.depositCopper,
        })
    end

    if outcome == "unknown" and not row.listed then
        -- Left outstanding on purpose: the attempt's own facts are what a surface
        -- shows and what a later reconciliation matches against.
        if row.pendingOrdinal == nil then
            row.pendingOrdinal = self:AHPostRememberPending(row)
        end
    elseif row.pendingOrdinal ~= nil then
        self:AHPostRetirePending(row.pendingOrdinal)
    end

    -- The task's own completion, once the plan's requested quantity is met by
    -- observed progress. Never on an unobserved post: the server reads a
    -- completion with no preceding result event as exact delivery.
    if payload.progress and row.requestedQty
        and row.quantity >= row.requestedQty then
        receipt(self, "task_completed", row.taskUid, {})
    end

    lastOutcome = {
        outcome = outcome,
        reasonCode = reasonCode,
        basis = basis,
        taskUid = row.taskUid,
        quantity = row.quantity,
        totalCopper = row.totalCopper,
    }
    attempt = nil
    return outcome
end

-- The window's deadline. NOT a retry and not an action: the only thing it does is
-- decide what to record. A client with no clock to wait on closes the window now,
-- because no clock is not a licence to claim success.
local function armWindowDeadline(self, pending)
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        return pcall(timer.After,
            math.max(0, tonumber(BBB.AH_POST_OBSERVE_TIMEOUT) or 10), function()
                if attempt ~= pending then return end
                settleAttempt(BBB)
            end)
    end
    settleAttempt(self)
    return false
end

-- The deadline on the player's second press (`AH_POST_AWAIT_TIMEOUT`). Like the
-- window's own it decides what to RECORD, and nothing else it does is an action: it
-- retires the press the client was holding, and the row re-checks its figure before
-- anything is posted again. A client with no clock leaves the wait to the press —
-- closing it at once would drop the auction that press lists outside any window.
local function armAwaitDeadline(pending)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return false end
    return pcall(timer.After,
        math.max(0, tonumber(BBB.AH_POST_AWAIT_TIMEOUT) or 60), function()
            if attempt ~= pending or pending.done or not pending.awaiting then return end
            settleAttempt(BBB)
            local row = rowsByUid[pending.taskUid]
            if row ~= nil and row.awaitingConfirmation then
                row.awaitingConfirmation = nil
                row.pendingPost = nil
                setState(BBB, row, "armed_stale", "price_stale")
            end
        end)
end

--- What the last closed observation window concluded, as a fresh record.
function BBB:AHPostOutcome()
    if lastOutcome == nil then return nil end
    local out = {}
    for key, value in pairs(lastOutcome) do out[key] = value end
    return out
end

--- How many `ADDON_ACTION_*` refusals naming ANOTHER addon crossed our window.
--- Published for `/bbb probe`: it is a diagnostic, never a receipt.
function BBB:AHPostForeignRefusals()
    return foreignRefusals
end

-- ── The confirmation ────────────────────────────────────────────────────────

-- Where the difference is recorded so the surface can render it and the next click
-- can accept it. Never a substitution: the reduced post is its own button.
local function stopWithDiff(self, row, kind, was, now)
    row.diff = { kind = kind, was = was, now = now }
    receipt(self, "task_blocked", row.taskUid, { reasonCode = "revalidation_diff" })
    return false, "revalidation_diff", row.diff
end

-- Whether this press accepts exactly the difference a check would latch now: its
-- kind AND both of its figures, because the latch is what the bar drew and the
-- acceptance is the player's yes to those figures. It is never a waiver of the
-- check: a latch only a re-price retires outlives a bag change, a listing made
-- meanwhile or a second difference, and a check that took `acceptDiff` alone as
-- licence posted whatever it had just recomputed, at a figure nobody was shown.
local function accepts(row, opts, kind, was, now)
    if opts.acceptDiff ~= true then return false end
    local latched = row.diff
    return type(latched) == "table" and latched.kind == kind
        and latched.was == was and latched.now == now
end

-- Post the focused row. **Call this from inside the OnClick handler of a button
-- the player pressed, and from nowhere else**: every post call is `#hwevent` +
-- `#noscript`, so a call from a timer or a callback is refused by the client and
-- the hardware event is spent on nothing.
--
-- The revalidation reads only locally-readable state and ISSUES NO QUERY. A
-- result cannot arrive inside the click that must make the call, so a row whose
-- figure aged past the arming window is disarmed here: this click re-prices it,
-- and posting needs a second fresh click on the re-priced row.
--
-- Asked of one `taskUid`, with `opts` carrying `{ unitCopper, acceptDiff }` —
-- `unitCopper` is the price the player agreed to, and a recomputation that
-- disagrees STOPS. `acceptDiff` accepts the difference the row has latched, kind
-- and both figures, and nothing wider: a check that would now latch any other
-- difference stops and latches that one. The answer is whether the call was
-- issued, the result on success or the refusal word instead of it, and the diff
-- behind a refusal.
function BBB:AHPostConfirm(taskUid, opts)
    opts = opts or {}
    local row = rowsByUid[taskUid]
    if not row or not row.action then return false, "validation_failed" end
    if row.armSpent then return false, "needs_focus" end

    -- Check 1. The plan is readable, unexpired, and this row is still the row it
    -- compiled: a recompile under the player is a different task.
    local stamps = planStamps(self, taskUid)
    if not stamps then return false, "plan_stale" end
    if row.taskRevision ~= nil and stamps.taskRevision ~= row.taskRevision then
        return false, "plan_stale"
    end

    -- Check 2. The market this row was built for, against the one we are standing
    -- in. Constructed, never the shipped realm key.
    if row.scopeKind == "realm_faction" and self:AHPostMarketKey() ~= nil
        and not scopeMatches(self, row.scopeValue) then
        return false, "wrong_realm"
    end

    -- Check 3. The choke, which is the SOLE route to an action block and carries
    -- the kill switches, the capability probe, combat, the generation latch, the
    -- scope, the character and the duration ladder.
    local block, blocked = self:WorkflowActionTask(taskUid)
    if not block then
        setState(self, row, "blocked", blocked or "validation_failed")
        return false, blocked or "validation_failed"
    end
    local action = normalizeAction(block)
    if not action then return false, "validation_failed" end
    row.action = action

    -- Check 4. Freshness, and the click ISSUES NO QUERY. A search result cannot
    -- arrive inside the handler that must make the post call, so a row whose figure
    -- aged past the arming window is DISARMED here and nothing else happens: the
    -- NEXT click re-prices it, and the one after that posts. Three presses for a
    -- stale row, one for a warm one, and never a post at a price the player did not
    -- just see.
    if row.state == "armed_stale" then
        row.crossed = nil
        searchRow(self, row, "P0", nil)
        return false, "price_stale"
    end
    if not rowFresh(self, row) then
        setState(self, row, "armed_stale", "price_stale")
        return false, "price_stale"
    end

    -- Check 5. The price, recomputed from the row's own snapshot, against the one
    -- the player agreed to.
    local price, priceReason = self:AHPostPrice(action, {
        state = "answered",
        lowest = row.live and row.live.lowestCopper or nil,
        scope = row.live and row.live.lowestScope or "empty",
    })
    if not price then
        if priceReason == BBB.AH_SKIP_REASON_BELOW_MIN then
            setState(self, row, "skipped", priceReason)
            receipt(self, "task_skipped", taskUid, { reasonCode = priceReason })
            return false, priceReason
        end
        setState(self, row, "blocked", priceReason or "validation_failed")
        return false, priceReason or "validation_failed"
    end
    local shown = tonumber(opts.unitCopper)
    if shown ~= nil and shown ~= price
        and not accepts(row, opts, "price_moved", shown, price) then
        return stopWithDiff(self, row, "price_moved", shown, price)
    end

    -- Check 6. The bags, at this row's exact variant identity. A short stack stops
    -- and offers an explicitly reduced post as its OWN button: never a silent
    -- substitution and never a dropped row.
    local anchor, anchorReason = anchorSlot(row.itemId, row.variant)
    if not anchor then
        setState(self, row, "blocked", anchorReason or "item_absent")
        return false, anchorReason or "item_absent"
    end
    local stackSize = action.stackSize
    local numStacks = action.numStacks
    local wanted = stackSize * numStacks
    if anchor.total < wanted then
        -- What a reduced post would actually LIST, and it is a figure PER LANE.
        -- AUC-D5 posts one stack per confirmation on the item paths, so a task
        -- wanting three stacks of eight with twenty in the bags lists eight; a
        -- commodity is AUC-D9's single collapsed call for the whole quantity, so the
        -- same task on that lane lists all twenty. The commodity status is derived
        -- live here for the same reason `AHPostPrepare` derives it — it decides two
        -- different money semantics and the plan is not allowed to answer it.
        --
        -- Getting the LANE wrong here is not a cosmetic diff: `AHPostPrepare`
        -- recomputes a commodity's quantity as `stackSize * numStacks`, so a
        -- reduction that kept the plan's `numStacks` asked for the ORIGINAL quantity
        -- again and was refused `qty_short` — the player pressing a button under a
        -- sentence promising a number the press could not post (BBB-430-114).
        local commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        local reduced = anchor.total
        if not commodity and reduced > stackSize then reduced = stackSize end
        -- The reduced post is the figure the difference NAMED, never a fresh read of
        -- the bags: bags that moved under a standing difference are a new difference,
        -- drawn and confirmed on its own press.
        if not accepts(row, opts, "shortfall", wanted, reduced) then
            return stopWithDiff(self, row, "shortfall", wanted, reduced)
        end
        stackSize = reduced
        -- ONE stack of the reduced figure on BOTH lanes, so prepare's
        -- `commodity and (stackSize * numStacks) or stackSize` computes exactly the
        -- number the diff named rather than multiplying it back up.
        numStacks = 1
        if stackSize < 1 then
            setState(self, row, "blocked", "qty_short")
            return false, "qty_short"
        end
    elseif opts.acceptDiff == true and type(row.diff) == "table"
        and row.diff.kind == "shortfall" then
        -- The shortfall healed under its own acceptance: the bags hold the whole ask
        -- again, so the reduced post the bar drew is not what this row would list,
        -- and posting the whole ask from a press that offered the reduction is a
        -- figure that press never showed. Nothing is posted. The latch goes with the
        -- shortfall it named, and the row's own press, at the task's own figures, is
        -- the row's again.
        row.diff = nil
        receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
        return false, "revalidation_diff"
    end

    -- Check 7. The cap, re-read live and only ever downwards.
    if action.postCapQty ~= nil then
        local listed = listedQuantity(self, row.itemId) or 0
        local remaining = action.postCapQty - listed
        if remaining < 0 then remaining = 0 end
        local previous = row.capRemaining or remaining
        if remaining < previous
            and not accepts(row, opts, "cap_reduced", previous, remaining) then
            row.capRemaining = remaining
            return stopWithDiff(self, row, "cap_reduced", previous, remaining)
        end
        row.capRemaining = remaining
        if remaining < stackSize then
            setState(self, row, "blocked", "cap_exceeded")
            return false, "cap_exceeded"
        end
    end

    -- The adapter's own live revalidation, and then the one protected call.
    self:DescribeAction("post")
    local request = {
        taskUid = taskUid,
        taskRevision = stamps.taskRevision,
        action = {
            itemKey = action.itemKey,
            stackSize = stackSize,
            numStacks = numStacks,
            durationCode = action.durationCode,
            character = action.character,
            minUnitCopper = action.minUnitCopper,
            maxUnitCopper = action.maxUnitCopper,
        },
        unitCopper = price,
        snapshot = { state = "answered" },
    }
    local prepared, refusal = self:AHPostPrepare(request)
    if not prepared then
        if refusal and refusal.kind == "skip" then
            setState(self, row, "skipped", refusal.skip)
            receipt(self, "task_skipped", taskUid, { reasonCode = refusal.skip })
            return false, refusal.skip
        end
        local reason = refusal and refusal.reason or "validation_failed"
        setState(self, row, "blocked", reason)
        receipt(self, "task_blocked", taskUid, { reasonCode = reason })
        return false, reason, refusal
    end

    local token, armReason = self:ArmAction("post", prepared)
    if not token then return false, armReason or "validation_failed" end

    -- The attempt receipt goes out BEFORE the protected call, because after it the
    -- only honest thing to say is "we do not know": it is the record that an
    -- auction MAY now exist.
    receipt(self, "action_attempted", taskUid, {})

    local ownedBefore = matchingOwned(self, {
        itemId = row.itemId,
        quantity = prepared.quantity,
        totalCopper = prepared.unitCopper * prepared.quantity,
    })
    local serverNow = callable(self.ServerNow) and self:ServerNow() or nil
    attempt = {
        taskUid = taskUid,
        itemId = row.itemId,
        itemName = row.itemName,
        quantity = prepared.commodity and prepared.quantity or prepared.stackSize,
        unitCopper = prepared.unitCopper,
        totalCopper = prepared.unitCopper
            * (prepared.commodity and prepared.quantity or prepared.stackSize),
        requestedQty = row.qty,
        ownedBefore = ownedBefore or 0,
        at = (type(serverNow) == "number") and math.floor(serverNow) or nil,
        done = false,
    }
    armObserver(self)

    postCalls = postCalls + 1
    row.armSpent = true
    row.diff = nil
    -- The window can close INSIDE the call: the modern client announces its own
    -- created auction synchronously, and our observer settles on it. So the
    -- attempt is held locally and every write past this point asks whether it is
    -- still the open one — a settled attempt is not a table to keep writing to.
    local pending = attempt
    local function stillOpen()
        return attempt ~= nil and attempt == pending and not attempt.done
    end
    local ok, result = self:CommitAction("post", token)
    if not ok then
        local reason = type(result) == "string" and result or "client_refused"
        if stillOpen() then
            attempt.refusal = true
            attempt.blockReason = reason
            settleAttempt(self)
        end
        return false, reason
    end
    if type(result) == "table" and result.refusal then
        local reason = result.refusal.reason
        if reason == "awaiting_client_confirmation" then
            -- The client asked for a SECOND player click. `ConfirmPostItem` is
            -- never called on our own: the row says what it is waiting for and the
            -- player's next press is what answers it.
            --
            -- The observation window STAYS OPEN across that press, because the
            -- auction it lists is the auction THIS attempt made: a window closed
            -- here would drop the following `AUCTION_HOUSE_AUCTION_CREATED` on the
            -- floor — no result, no ledger row, no progress — and the next visit's
            -- rebuild would re-offer a stack that is already listed. The wait is
            -- bounded all the same, on the player's clock rather than the client's
            -- (`armAwaitDeadline`): an attempt nobody answers closes at `unknown`
            -- instead of staying open for whatever event comes next.
            row.awaitingConfirmation = true
            row.commodity = prepared.commodity
            -- The exact tuple the client is holding the post against, for the
            -- second press to replay — never rebuilt from the row, which could have
            -- re-priced in between.
            row.pendingPost = type(result.pendingPost) == "table" and result.pendingPost or nil
            row.armSpent = nil
            if stillOpen() then
                attempt.awaiting = true
                attempt.depositCopper = prepared.depositCopper
                armAwaitDeadline(pending)
            end
            -- The figure survives the blocked state. `setState` drops `row.live` on
            -- every state but the arming two, and a row waiting on the client's own
            -- press still has the stack, the unit and the total of the auction it is
            -- about to create — which is what the bar shows the player while they
            -- decide whether to make it, and what the row carries afterwards.
            local live = row.live
            setState(self, row, "blocked", reason)
            row.live = live
            receipt(self, "task_blocked", taskUid, { reasonCode = reason })
            return false, reason
        end
        if stillOpen() then
            attempt.refusal = true
            attempt.blockReason = reason
            settleAttempt(self)
        end
        setState(self, row, "blocked", reason)
        -- The refusal left a split portion in the bags, and the row says so
        -- (AUC-D10 step 8) until its state next moves: the surface's detail line
        -- words a row from its reason code, which cannot carry this.
        row.splitStranded = result.refusal.stagedSplit == true or nil
        return false, reason, result.refusal
    end

    releaseRow(row)
    if stillOpen() then
        attempt.depositCopper = prepared.depositCopper
        armWindowDeadline(self, pending)
    end
    return true, result
end

-- The second click a client that answered `needsConfirmation` is waiting for.
-- Called from the player's OWN press and from nowhere else; the adapter never
-- calls it, which is what keeps one confirmation to one auction. `shown` is what the
-- press was showing for the held post, `{ quantity, unitCopper }` — the row model's
-- `pending` figures as the surface rendered them. Answers whether the confirm call
-- went out, and the refusal word where it did not.
function BBB:AHPostConfirmPostItem(taskUid, shown)
    local row = rowsByUid[taskUid]
    if not row or not row.awaitingConfirmation then return false, "validation_failed" end
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return false, "adapter_unsupported" end
    -- One lane, one call, chosen by an explicit branch. `row.commodity and
    -- ns.ConfirmPostCommodity or ns.ConfirmPostItem` looks like the same selection
    -- and is not: on a client that exports `PostCommodity` but not
    -- `ConfirmPostCommodity` the `and` yields nil, the `or` takes the ITEM call, and
    -- `callable` accepts it — so the player's second press on a commodity post would
    -- be answered by the wrong call (BBB-430-113). A missing confirm is a client
    -- that cannot finish this post, which is `adapter_unsupported` and visible.
    local fn
    if row.commodity then
        fn = ns.ConfirmPostCommodity
    else
        fn = ns.ConfirmPostItem
    end
    if not callable(fn) then return false, "adapter_unsupported" end
    -- THE TUPLE THE CLIENT IS HOLDING. `ConfirmPost*` takes the same arguments the
    -- post call took — Blizzard's own sell frames cache them and replay them with
    -- `SafeUnpack` — so a press with no tuple to replay has nothing it may confirm.
    local tuple = row.pendingPost
    if type(tuple) ~= "table" or type(tuple.n) ~= "number" then
        return false, "validation_failed"
    end
    -- THE FIGURES THE PRESS SHOWED, against the post the client holds. This is the
    -- press that lists the auction, so it confirms the quantity and the price the
    -- player was looking at and no others. A press that showed nothing has nothing it
    -- may confirm; one whose figures are not the held post's stops, and the client
    -- keeps holding the post for a press over the right figures.
    local held = heldFigures(row)
    if held == nil or type(shown) ~= "table" then return false, "validation_failed" end
    if tonumber(shown.quantity) ~= held.quantity
        or tonumber(shown.unitCopper) ~= held.unitCopper then
        receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
        return false, "revalidation_diff"
    end
    row.awaitingConfirmation = nil
    row.pendingPost = nil

    -- The window this press ends is the one the FIRST press opened, so the client's
    -- own created event settles THAT attempt: the auction it lists is the auction
    -- this task attempted, and the receipt, the ledger row and the task's progress
    -- all hang off it.
    local pending = attempt
    if pending ~= nil and not pending.done and pending.taskUid == taskUid then
        pending.awaiting = nil
    else
        pending = nil
    end

    -- The final revalidation this press owes: the slot the post was made against
    -- still holds this row's item and variant, and the bags still hold the quantity
    -- the client will list at that variant (it runs through the backpack past the one
    -- slot). A stack moved between the presses is a post the client would confirm
    -- against something else, and one that shrank is a post it would list short or
    -- fail, so either stops and says so — nothing is called.
    local stop = nil
    if not locationHolds(tuple[1], row.itemId, row.variant) then
        stop = "item_absent"
    else
        local anchor, anchorReason = anchorSlot(row.itemId, row.variant)
        if anchor == nil then
            stop = anchorReason or "item_absent"
        elseif anchor.total < held.quantity then
            stop = "qty_short"
        end
    end
    if stop ~= nil then
        if pending ~= nil and attempt == pending and not attempt.done then
            attempt.refusal = true
            attempt.blockReason = stop
            settleAttempt(self)
        end
        setState(self, row, "blocked", stop)
        return false, stop
    end

    local ok = pcall(fn, unpack(tuple, 1, tuple.n))
    if not ok then
        if pending ~= nil and attempt == pending and not attempt.done then
            attempt.refusal = true
            attempt.blockReason = "client_refused"
            settleAttempt(self)
        end
        return false, "client_refused"
    end

    -- The arm is spent on the auction this press listed, and the row stops saying it
    -- is waiting: a row left at `blocked(awaiting_client_confirmation)` keeps
    -- offering the second press over a client that is no longer holding anything,
    -- and hides the Post one behind it. The state it lands in is the one the
    -- single-press path leaves — `ready` with the arm spent, so the row re-arms only
    -- on a fresh focus. Its units were released when it went blocked.
    row.armSpent = true
    setState(self, row, "ready", nil)
    -- A client that announced nothing still gets a deadline rather than an open
    -- window: silence closes at `unknown`, which is what a later reconciliation
    -- matches against.
    if pending ~= nil and attempt == pending and not attempt.done then
        armWindowDeadline(self, pending)
    end
    return true, nil
end

-- ── Reload recovery ─────────────────────────────────────────────────────────

--- Throw away every scrap of SESSION state this lane holds. What a `/reload`
--- does to it, published so the resume below can be exercised without one.
function BBB:AHPostResetSession()
    queue, rowsByUid, reservations = {}, {}, {}
    buildRun, focusedUid, attempt = nil, nil, nil
    return true
end

-- Adopt the attempts a previous session left outstanding, so the intent-to-
-- outcome link survives a `/reload` between the protected call and the owned-list
-- refresh — and is not doubled by it: the attempt receipt was written before the
-- call and is never re-emitted. Answers how many attempts were adopted.
function BBB:AHPostResumePending()
    local rows = self:AHPostPending()
    if #rows > 0 then armObserver(self) end
    return #rows
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

--- The visit's start. A queue is session-scoped and rebuilt on every dock open:
--- a stale queue is exactly the wrong thing to keep.
function BBB:OnAHPostShow()
    queue, rowsByUid, reservations = {}, {}, {}
    buildRun, focusedUid = nil, nil
    armObserver(self)
    return true
end

--- Wire the lane. Idempotent, and it asks the client for nothing: the generation
--- can only settle once the client has published its auction API, which is after
--- this runs.
function BBB:InitAHPost()
    -- Priority 40: behind the scanner, the owned collector, the AuctionTab, the
    -- coordinator, the modern cue and the cancel lane's own read.
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnAHPostShow", 40)
    armObserver(self)
    return true
end

--- What `InitAHPost` managed to wire, for the harness.
function BBB:AHPostWiring()
    return {
        observeFrame = observeFrame ~= nil,
        observeEvents = observeEvents,
        prewarm = BBB.AH_POST_PREWARM_ENABLED == true,
    }
end
