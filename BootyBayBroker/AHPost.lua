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
--   * WHAT UNIT is each money argument in? Three calls, two answers:
--
--       PostAuction(minBid, buyout, runTime, stackSize, numStacks, ack)
--           buyout is the STACK TOTAL                                       [D]
--       C_AuctionHouse.PostItem(item, duration, quantity, bid, buyout)
--           bid and buyout are PER ITEM; `quantity` items become that many
--           auctions of one; this lane passes NO bid                        [D]
--       C_AuctionHouse.PostCommodity(item, duration, quantity, unitPrice)
--           unitPrice is PER UNIT                                           [D]
--
--     The legacy row is settled by Blizzard's own Classic auction UI, whose
--     `GetPrices` multiplies the per-unit input by the stack size before both
--     `GetAuctionDeposit` and `PostAuction` (Blizzard_AuctionUI, every Classic
--     branch). The item row by Blizzard's own item sell frame
--     (Blizzard_AuctionHouseItemSellFrame.lua, identical on wow-ui-source `forever`
--     1.60.1, `live` 12.1.0 and `classic` 5.5.4): `GetPostDetails` hands `PostItem`
--     `self:GetQuantity()` and `GetPrice`'s `self.PriceInput:GetAmount()`,
--     `GetTotalPrice` is `self:GetQuantity() * (buyoutPrice or bidPrice or 0)`, and a
--     quantity above one is listed through `AUCTION_MULTISELL_START(numRepetitions)`,
--     `AUCTION_MULTISELL_UPDATE(createdCount, totalToCreate)` and, where it stops part
--     way, `AUCTION_MULTISELL_FAILURE`. Its bid is nil unless the player opened the
--     bid box (`GetPrice`), and `CanPostItem` refuses a buyout at or below the bid, so
--     buyout-only posting (spec 03 §13) is a nil bid on this house. The commodity row
--     by its commodities sell frame, whose `GetPostDetails` hands `PostCommodity`
--     `self:GetUnitPrice()` and whose total is `GetQuantity() * GetUnitPrice()`.
--     The error is silent in both directions: a 20-stack post at one twentieth of
--     the confirmed price, or at twenty times it, and the owned-list diff recognises
--     neither, because it compares against the same wrong figure — which is how an
--     item post of five went out at five times its price per item while this row
--     read "PER-AUCTION TOTAL [H]".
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
--
-- `isBound` IS THE FOURTH ANSWER, as the client gave it (nil kept). A soulbound copy
-- of a bind-on-equip item shares the item id and the link of an unbound one, so a
-- reader that dropped the flag anchored a post on the bound copy and counted its
-- units — and the client then refused the post, which latched the whole family off
-- for the session. Only a POSITIVE `true` excludes a slot: an unknown fails toward
-- the stack being there, because the client's own refusal is visible and a hidden
-- listable stack is not.
local function containerReader()
    local ns = _G.C_Container
    if type(ns) == "table" and callable(ns.GetContainerNumSlots)
        and callable(ns.GetContainerItemInfo) then
        return {
            slots = function(bag) return tonumber(ns.GetContainerNumSlots(bag)) or 0 end,
            info = function(bag, slot)
                local ok, info = guarded(ns.GetContainerItemInfo, bag, slot)
                if not ok or type(info) ~= "table" then return nil end
                return info.itemID, tonumber(info.stackCount) or 0, info.hyperlink,
                    info.isBound
            end,
        }
    end
    local slotFn, infoFn = _G.GetContainerNumSlots, _G.GetContainerItemInfo
    if not callable(slotFn) or not callable(infoFn) then return nil end
    return {
        slots = function(bag) return tonumber(slotFn(bag)) or 0 end,
        info = function(bag, slot)
            local ok, _, count, _, _, _, _, link, _, _, itemID, isBound =
                pcall(infoFn, bag, slot)
            if not ok then return nil end
            if itemID == nil and type(link) == "string" then
                itemID = tonumber(link:match("item:(%d+)"))
            end
            return itemID, tonumber(count) or 0, link, isBound
        end,
    }
end

-- The bags to walk: the CARRIED ones only — the backpack, the equipped bag slots and
-- the reagent bag where the client has one — because a post stages out of the bags
-- the auction house can reach, and the bank is not one of them. Derived from the
-- client's own NUM_BAG_SLOTS through Containers.lua's bounds, the way Locations.lua's
-- carried walk is, never a literal: a walk to container 5 read the first BANK bag on
-- Vanilla, TBC and Mists (readable while the bank is open), and anchored a post on a
-- stack the sell slot cannot take. Container 5 is the reagent bag only where the
-- client has one.
local function carriedBags()
    local containers = BBB.Containers
    local bagSlotCount = type(containers) == "table" and containers.bagSlotCount or nil
    local count = callable(bagSlotCount) and bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    local bags = { 0 }
    for i = 1, count do bags[#bags + 1] = i end
    if type(containers) == "table" and callable(containers.hasReagentBag)
        and containers.hasReagentBag() then
        -- The enum's type at both depths: any addon in the chain can assign `Enum`.
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table" and callable(containers.containerIndex)
            and containers.containerIndex(bagIndex.ReagentBag) or nil
        bags[#bags + 1] = published or (count + 1)
    end
    return bags
end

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

-- The deterministic anchor slot: lowest bag, then lowest slot, among UNBOUND slots
-- whose item id AND variant identity match the task's. Stated once here, because
-- both the staging chain and the modern `ItemLocation` derive from it and two
-- answers to "which slot" is how a bag reshuffle becomes a post of the wrong stack.
--
-- `want` is the stack a post stages, when the caller knows it: the first slot holding
-- at least that many is preferred over a smaller one ahead of it, because a legacy
-- post splits its stack out of ONE slot, and a five-count slot ahead of a twenty is a
-- post the commit refused `qty_short` over bags that hold plenty. Still deterministic
-- — the lowest such slot — and bags with no slot that large anchor on the first match
-- as before. A soulbound copy is in neither the anchor nor the total (containerReader).
-- The answer also carries the LARGEST matching slot, which is the most one legacy
-- post can stage (legacyStackLimit).
local function anchorSlot(itemId, variant, want)
    local reader = containerReader()
    if not reader then return nil, "item_absent" end
    local total, anchor, anchorCount, largest = 0, nil, nil, 0
    local fit, fitCount = nil, nil
    local need = positiveInt(want)
    local unreadable = false
    for _, bag in ipairs(carriedBags()) do
        local slots = reader.slots(bag)
        if slots > 0 then
            for slot = 1, slots do
                local id, count, link, isBound = reader.info(bag, slot)
                if id == itemId and isBound ~= true then
                    local slotVariant, representable = variantOf(link)
                    if not representable then
                        unreadable = true
                    elseif slotVariant == variant then
                        total = total + count
                        if count > largest then largest = count end
                        if not anchor then
                            anchor = { bag = bag, slot = slot }
                            anchorCount = count
                        end
                        if need and not fit and count >= need then
                            fit = { bag = bag, slot = slot }
                            fitCount = count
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
    if fit then anchor, anchorCount = fit, fitCount end
    anchor.count = anchorCount
    anchor.total = total
    anchor.largest = largest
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
--- two different calls and two different listings (one listing of the whole
--- quantity, or that many auctions of one item), so a guess here posts through the
--- call the client does not take for this item, or lists a shape nobody confirmed.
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
    local anchor, anchorReason = anchorSlot(itemId, variant, action.stackSize)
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
            -- The third place a refusal can leave the bags changed: on the split branch
            -- the stack is already split, and `CancelSell` hands the portion back as a
            -- stack of its own. So the refusal names the split and makes the same ONE
            -- best-effort drop-back the other two make, written out here for the same
            -- movement-guard reason.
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
            return commitRefusal(prepared, "insufficient_funds", {
                stagedSplit = splitStranded,
                sentence = splitStranded
                    and withSplitNote(BBB:AHPostRefusalText("insufficient_funds")) or nil,
                remerge = remerge,
            })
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
    -- BOTH modern calls take a price PER UNIT, and passing a total here lists every
    -- unit at `quantity` times the confirmed price. `unitPrice` names itself; the
    -- item call's `buyout` is the price of ONE item, because Blizzard's own item sell
    -- frame hands `PostItem` the price typed per item beside the quantity and lists a
    -- quantity above one as that many auctions (the header's table).
    --
    -- And the item call gets NO bid. The lane posts buyout-only (spec 03 §13: the plan
    -- ships `unitBidCopper` null and the lane resolves one price), which is what
    -- Blizzard's own frame sends with its bid box closed. A bid equal to the buyout is
    -- a listing `CanPostItem` would refuse, and the owned list then carries it as the
    -- auction's bid: the collector uploaded every listing this lane made as "has a
    -- bid" at its own buyout. The legacy `PostAuction` above keeps its `minBid`, which
    -- that call requires.
    local tuple
    if prepared.commodity then
        tuple = { n = 4, handle, prepared.durationIndex, prepared.quantity,
            prepared.unitCopper }
    else
        tuple = { n = 5, handle, prepared.durationIndex, prepared.quantity,
            nil, prepared.unitCopper }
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

-- A priced row KEEPS its reading for the visit, and says how old it is (the model's
-- `live.ageSeconds`, which the surface names beside the figure). What bounds a stale
-- figure is the ARMING window (`AHPostRevalidateMaxAge`): a row older than it never
-- posts — a focus re-prices it and a press over it disarms and re-prices — so a
-- figure the player is only reading needs no second clock. Retiring it after thirty
-- seconds instead blanked every row of a forty-row build long before the player
-- reached it.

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

-- How many task revisions the saved running totals carry (`ahActions.listed`). Every
-- revision the player posted against leaves one row, so without a bound the saved
-- file grows with every posting day; a row the resident plan still carries is never
-- the one dropped (pruneTallies).
BBB.AH_POST_LISTED_MAX = BBB.AH_POST_LISTED_MAX or 200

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
    -- A capped task-list row with no read of this character's own auctions this visit:
    -- its posting cap is measured against that read, never against nothing.
    "owned_unread",
    -- A row the bags made that nothing prices — no price source, no price posted
    -- before and nobody else selling it — waits for the player to type one.
    "needs_price",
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
    owned_unread = function()
        return label("AH_POST_DEFER_OWNED_UNREAD",
            "reading your auctions to check your posting cap")
    end,
    needs_price = function()
        return label("AH_POST_DEFER_NEEDS_PRICE",
            "nothing prices this item yet — type the price you want")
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
        -- In coins, as the difference row beside it draws the same figure: a raw
        -- copper count ("1200 copper") is a number the player has to convert.
        local ok, coins = pcall(BBB.FormatMoneyIcons, BBB, diff.now or 0)
        return BBB.FormatLabel("AH_POST_DIFF_PRICE_MOVED", "the price moved to %s each",
            (ok and type(coins) == "string") and coins or "")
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
    -- A task-list row that has listed all its task asked for this visit (done).
    task_listed = function()
        return label("AH_POST_ROW_TASK_LISTED", "listed in full — nothing left to post")
    end,
}

--- The player-facing sentence for a row's refusal, wherever its word came from.
--- Nil for a token outside every set, because a surface that rendered `qty_short`
--- is a surface nobody proof-read.
---
--- `row`, where given, is the row the word is about: a plan row the choke refused at a
--- neutral house carries the wire's `wrong_realm` (the one word the receipt lane can
--- store) and `neutralHouse`, and it is on the task's own realm and faction, so it
--- says the house is neutral rather than that it belongs to another realm.
function BBB:AHPostRowText(reason, row)
    if reason == "wrong_realm" and type(row) == "table" and row.neutralHouse == true
        and callable(self.WorkflowNeutralHouseText) then
        return self:WorkflowNeutralHouseText()
    end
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
-- When this visit to the auction house began, on the frame clock the owned read is
-- stamped with (OnAHPostShow): a read stamped before it is an earlier visit's, and the
-- posting cap is never measured against one (listedQuantity).
local visitStartedAt = nil
-- The owned reads this lane has been told were stored (OnAHPostOwnedRefreshed), in
-- order: a row's own post holds its cap until a read counted after the post lands
-- (capLeft). `inCall` is true while one of our post calls is out, and a read the client
-- hands over inside that call is not counted: nothing orders it after the listings it
-- would have to name, so the holds wait for the next read instead.
local ownedReads = { seq = 0, inCall = false }
-- A post whose window closed while the client's multisell for it was still counting
-- (settleAttempt's `unfinished`): its own events are followed to the end the client
-- names (observeTail), and the lane posts nothing meanwhile (multisellListing).
local multisellTail = nil
-- The settled multisold posts with auctions the stored owned read does not show yet,
-- each carrying how many (`unshownCount`) and the read it was measured at
-- (`unshownSeq`). A later post of the same listing counts them as another post's
-- (unshownOf), because the read its press measures from cannot.
local unshownPosts = {}
-- What each plan task was SEEN to list, at one revision: `uid@revision` ->
-- `{ qty, completed, at }`, the running total its results report as progress
-- (settleAttempt). The saved store holds it (tallyRows); this table stands in only
-- where that store cannot be read, and a reload (AHPostResetSession) forgets it.
local listedTally = {}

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
        store.listed = nil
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
        -- The attempt (AHPostConfirm) spells its quantity `quantity`; read as `qty`
        -- alone, every row the lane itself wrote lost it.
        qty = row.quantity or row.qty,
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
    -- A row the bags made is not a task: it has no uid or revision the wire can pair,
    -- so it writes no receipt at all rather than one the server would refuse.
    if type(taskUid) == "string" and taskUid:sub(1, 6) == "local:" then return false end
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
local setState, settleRow
-- The local source's own three, defined with it further down (THE LOCAL SOURCE).
local estimateFor, termsKeyOf, ensureSynced, applySnapshot, referenceKeyOf, commodityOf

-- The prefix of a row the player's bags made rather than a plan task.
local LOCAL_UID_PREFIX = "local:"

local function isLocalUid(uid)
    return type(uid) == "string" and uid:sub(1, #LOCAL_UID_PREFIX) == LOCAL_UID_PREFIX
end

-- How many units the row still means to post: its stack times its stack count, less
-- what a plan row has already listed this visit. A bag row is re-derived from the
-- bags after every post, so its shape is already what is left.
local function leftQuantity(row)
    local left = (positiveInt(row.stackSize) or 0) * (positiveInt(row.numStacks) or 1)
    if not isLocalUid(row.taskUid) then left = left - (tonumber(row.posted) or 0) end
    if left < 0 then left = 0 end
    return left
end

-- How many of `total` units in the bags a row may list. A task-list row leaves the
-- units its operation keeps (`keepQty`) where they are: a press measured against the
-- whole bag listed the kept units too, and nothing on the bar said so. A bag row keeps
-- nothing back: it is sized from the bags as they stand.
local function postableUnits(row, total)
    local units = tonumber(total) or 0
    if not isLocalUid(row.taskUid) and type(row.action) == "table" then
        units = units - (tonumber(row.action.keepQty) or 0)
    end
    if units < 0 then units = 0 end
    return units
end

-- Whether a task-list row has listed everything its task asked for this visit. Such a
-- row is DONE (setState): no reading, focus, gate or press makes it postable again,
-- because anything it listed now would be units the task never asked for.
local function listedInFull(row)
    return not isLocalUid(row.taskUid) and (tonumber(row.posted) or 0) > 0
        and leftQuantity(row) <= 0
end

-- How many units one press on this row lists: one stack on the item paths (AUC-D5),
-- the collapsed whole on a commodity (AUC-D9) — the client's own reading, where the
-- row has taken one — and NEVER more than the row has left: the last stack of a task
-- that listed part of itself on a reduced post is the part still owed, and a commodity
-- lists its remainder in one. `AHPostConfirm`'s check 6 caps the press it prepares to
-- this same figure, so the bar, the deposit read and the post say one number. On the
-- legacy house a task-list row's stack is also held to what one bag slot can stage
-- (`row.stackLimit`, legacyStackLimit), which check 6 applies the same way.
local function pressQuantity(row)
    local left = leftQuantity(row)
    if row.commodity == true then return left end
    local size = positiveInt(row.stackSize) or 0
    local limit = positiveInt(row.stackLimit)
    if limit and size > limit then size = limit end
    if size > left then size = left end
    return size
end

-- The shape one press on a task-list row's ITEM path posts, as `stackSize, numStacks`:
-- the task's own stack no larger than what the row still owes (`wanted`) nor than one
-- bag slot stages (`limit`, legacy only), and as many such stacks as fit what it owes.
-- One stack of that shape is what a press lists (AUC-D5); all of them under multisell.
-- `AHPostConfirm`'s check 6 posts this shape and `AHPostRowGates` measures the cap
-- against it, so the gate that arms a row and the press on it read one figure.
local function itemPressShape(stackSize, numStacks, wanted, limit)
    if stackSize * numStacks > wanted then
        if stackSize > wanted then stackSize = wanted end
        numStacks = math.max(1, math.floor(wanted / stackSize))
    end
    if limit and stackSize > limit then
        stackSize = limit
        numStacks = math.max(1, math.floor(wanted / stackSize))
    end
    return stackSize, numStacks
end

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
    -- The price per unit on both lanes (AUC-D8): the commodity call's `unitPrice`,
    -- the item call's per-item `buyout`.
    local money
    if row.commodity then money = positiveInt(tuple[4]) else money = positiveInt(tuple[5]) end
    if not quantity or not money then return nil end
    return { quantity = quantity, unitCopper = money, totalCopper = money * quantity }
end

-- A reading's age in whole seconds on the lane's own clock, or nil where either
-- instant is unreadable.
local function ageOf(at)
    local now = frameClock()
    if now == nil or type(at) ~= "number" or now < at then return nil end
    return math.floor(now - at)
end

local function rowModel(row)
    local model = {
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        itemId = row.itemId,
        itemName = row.itemName,
        variant = row.variant,
        title = row.title,
        state = row.state,
        reason = row.reason,
        neutralHouse = row.neutralHouse,
        splitStranded = row.splitStranded,
        sentence = row.sentence,
        qty = row.qty,
        stackSize = row.stackSize,
        numStacks = row.numStacks,
        durationHours = row.durationHours,
        capRemaining = row.capRemaining,
        -- What the NEXT press lists (one stack on the item paths, AUC-D5; the whole
        -- on a commodity, AUC-D9) and what the row still means to post, so a surface
        -- can say that a press lists part of the row rather than show one stack's
        -- total beside the row's whole shape.
        pressQty = pressQuantity(row),
        leftQty = leftQuantity(row),
        -- What a task-list row has listed this visit, which is what a row that is done
        -- (listed in full) says on the bar in place of a press.
        posted = not isLocalUid(row.taskUid) and tonumber(row.posted) or nil,
        -- The local source's own fields (nil on a plan row, bar `source`).
        source = isLocalUid(row.taskUid) and "local" or "plan",
        kind = row.kind,
        have = row.have,
        -- What the row draws on from the bags: a bag row's free count, a plan row's
        -- own share of the item (nil until the bags have been read).
        bagShare = isLocalUid(row.taskUid) and row.have or row.bagShare,
        bagTotal = row.bagTotal,
        stackCap = row.stackCap,
        stacksCap = row.stacksCap,
        durationCode = row.durationCode,
        commodity = row.commodity,
        pricing = row.pricing,
        termsKey = termsKeyOf(row),
        fixedCopper = row.fixedCopper,
        -- What the row would post at by the price sources and the player's own
        -- figures, re-read at every call so it goes with the price window (see
        -- estimateFor). Display only: the posted price is always the live one.
        estimate = estimateFor(BBB, row),
    }
    if type(row.diff) == "table" then
        local diff = {}
        for key, value in pairs(row.diff) do diff[key] = value end
        model.diff = diff
    end
    -- EVERY ROW CARRIES ITS OWN LIVE FIGURE (owner 2026-09-25, "Yes, show prices").
    -- The pre-overhaul bound — live figures on the focused row and the next only —
    -- held a list of the player's own bag items to a status view, so a build of forty
    -- rows showed two prices beside forty-one "ready" badges. The live figure is the
    -- auction house's own answer for an item this list is already about, and it names
    -- its source and age; it is not a market browse, which is what section 4.2 still
    -- forbids.
    if row.live then
        local live = {}
        for key, value in pairs(row.live) do live[key] = value end
        -- The figure describes the NEXT press, and a post since the reading changed
        -- what that lists without a new reading: a task-list row's last stack is what
        -- the task still owes. So its quantity and total are the press's as of now.
        local quantity = pressQuantity(row)
        if quantity > 0 and positiveInt(live.unitCopper) then
            live.quantity = quantity
            live.totalCopper = live.unitCopper * quantity
        end
        -- How old the reading behind the live figure is, in whole seconds: the age a
        -- figure names beside its source ("lowest listing · 4 s ago").
        live.ageSeconds = ageOf(live.lowestAt)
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
    -- A row nothing prices, over a reading that found a competing listing: the price
    -- that listing less the undercut would be, OFFERED for the player to take or
    -- replace (the row posts nothing until they do).
    if type(row.suggest) == "table" and positiveInt(row.suggest.unitCopper) then
        model.suggest = {
            unitCopper = row.suggest.unitCopper,
            lowestCopper = row.suggest.lowestCopper,
            ageSeconds = ageOf(row.suggest.at),
        }
    end
    -- A bag row skipped under the player's lowest price: the reading's lowest and
    -- that floor, for the sentence that says so.
    if type(row.skipFigures) == "table" then
        model.skip = { lowestCopper = row.skipFigures.lowestCopper,
            minCopper = row.skipFigures.minCopper }
    end
    -- The held post is the in-flight action itself.
    model.pending = heldFigures(row)
    return model
end

--- The queue — the plan's rows in the plan's own order, then the rows the bags made,
--- most valuable first — as fresh per-call row models.
function BBB:AHPostQueue()
    ensureSynced(self)
    local out = {}
    for index, row in ipairs(queue) do
        settleRow(self, row)
        out[index] = rowModel(row)
    end
    return out
end

--- One row by its task uid, as a fresh model.
function BBB:AHPostRow(taskUid)
    ensureSynced(self)
    local row = rowsByUid[taskUid]
    if not row then return nil end
    settleRow(self, row)
    return rowModel(row)
end

--- Whether the queue holds nothing in flight: no build running, no row focused, no
--- stock reserved and no post being watched. A queue in this state is one a rebuild
--- abandons no work in (the cancel lane's repost asks before it builds one).
function BBB:AHPostQueueIdle()
    if buildRun ~= nil and buildRun.running then return false end
    if focusedUid ~= nil then return false end
    if attempt ~= nil and not attempt.done then return false end
    if next(reservations) ~= nil then return false end
    return true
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
    -- A task-list row that has listed all its task asked for is DONE whatever would
    -- move it: a search answered after the last post, a focus or a rebuild's gates.
    -- Any other state here is one a press could arm from, or one that blames the bags
    -- or the house for a row with nothing left to post.
    if listedInFull(row) then
        state, reason = "done", "task_listed"
        -- Nothing is left to accept a difference over, either.
        row.diff = nil
    end
    row.state = state
    row.reason = reason
    row.splitStranded = nil
    row.skipFigures = nil
    if state == "blocked" or state == "done" then
        row.sentence = self:AHPostRowText(reason, row)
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
    -- An offered price belongs to the row that is waiting for one, and to nothing
    -- else (applySnapshot sets it after this call).
    if not (state == "deferred" and reason == "needs_price") then row.suggest = nil end
    -- A row that is WAITING still holds its units: it is queued, its stock is
    -- spoken for, and releasing here would let the row behind it arm against the
    -- same stack while this one is only re-pricing. A row that is blocked, skipped
    -- or done will not post at all, so its hold goes.
    if state == "blocked" or state == "skipped" or state == "done" then releaseRow(row) end
end

-- A bag row's figure is priced off the price sources as they stood when it was
-- priced — the reference its floor, ceiling and "nobody else is selling" figure are
-- measured from — and the sources move with no event: a window closes, the kill
-- switch goes off, a delivery lands. So at READ time a bag row whose reference is
-- no longer the one it was priced from is re-priced over its own reading, with no
-- search: a figure derived from a delivered price never outlives that price (it goes
-- to "type a price" when nothing is left to measure it from), and one a new delivery
-- would price differently says so at once. Defined with the local source below.
settleRow = function(self, row)
    if not isLocalUid(row.taskUid) or row.snap == nil or row.awaitingConfirmation then
        return
    end
    if attempt ~= nil and not attempt.done and attempt.taskUid == row.taskUid then return end
    local waiting = row.state == "deferred" and row.reason == "needs_price"
    if row.state ~= "ready" and row.state ~= "skipped" and not waiting then return end
    if row.refKey == nil or row.refKey == referenceKeyOf(self, row) then return end
    applySnapshot(self, row, row.snap)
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
-- owned read (§9.2 step 2 — ONE read serves both lanes). Nil where there is no read OF
-- THIS VISIT: none yet (the visit's first read has not landed), or one stamped before
-- the visit began, which cannot know what was listed since. Nil is never zero: a cap
-- measured against nothing let a character that already had its cap listed post past
-- it, so both callers wait for the read instead (awaitOwnedRead).
local function listedQuantity(self, itemId)
    if not callable(self.AHOwnedSnapshot) then return nil end
    local ok, snapshot = pcall(self.AHOwnedSnapshot, self)
    if not ok or type(snapshot) ~= "table" then return nil end
    if type(visitStartedAt) == "number" and type(snapshot.at) == "number"
        and snapshot.at < visitStartedAt then
        return nil
    end
    local total = 0
    for _, row in ipairs(snapshot.rows or {}) do
        if row.itemId == itemId and row.saleStatus ~= 1 then
            total = total + (tonumber(row.count) or 0)
        end
    end
    return total
end

-- A capped task-list row with no owned read of this visit WAITS for one: deferred
-- `owned_unread`, and the read asked for through the cancel lane's reader (its refusals
-- are all "a read is already coming", or a client that cannot read, where the row stays
-- waiting rather than guessing). The read's own completion gates the row again
-- (BBB:OnAHPostOwnedRefreshed); nothing here arms a timer.
local function awaitOwnedRead(self, row)
    setState(self, row, "deferred", "owned_unread")
    -- A waiting row offers no difference to accept: a latch accepted at the press that
    -- stopped here would re-arm its acceptance over a row that cannot post. The re-price
    -- the read brings draws again whatever difference still stands.
    row.diff = nil
    if callable(self.AHOwnedRead) then pcall(self.AHOwnedRead, self, {}) end
end

-- What the row's own posts hold of its cap that no owned read counts yet: each post
-- whose call went out holds its quantity (notePosted) until a read stored after it
-- settles it, and a post the client refused releases it (settleAttempt). The settled
-- and released holds are dropped as they are found.
--
-- Except a post the client is still listing as several auctions: a read stored while
-- its multisell runs shows only the auctions up by then, so no read settles its hold
-- until the post itself has (settleAttempt stamps it again at the read it closed on).
--
-- And a post whose window closed while its multisell was still counting keeps the hold
-- until the client says the multisell ended (observeTail), for the same reason.
local function stillListing(hold)
    if multisellTail ~= nil and multisellTail.capHold == hold then return true end
    return attempt ~= nil and not attempt.done and attempt.capHold == hold
        and (tonumber(attempt.listings) or 1) > 1
end

-- Whether the client is listing a post of this lane as a multisell right now: an open
-- multisold attempt whose call went out, or a settled one the client is still counting.
-- Blizzard's own item sell frame posts nothing while a multisell runs (`CanPostItem`
-- reads `multisellInProgress`), and neither does this lane: the multisell events carry
-- no auction id, so a second post's would be indistinguishable from the first's.
local function multisellListing()
    if multisellTail ~= nil then return true end
    return attempt ~= nil and not attempt.done and not attempt.awaiting
        and (tonumber(attempt.listings) or 1) > 1
end

local function heldByOwnPosts(row)
    local holds = row.capHolds
    if type(holds) ~= "table" then return 0 end
    local kept, total = {}, 0
    for _, hold in ipairs(holds) do
        if not hold.released and (hold.seq >= ownedReads.seq or stillListing(hold)) then
            kept[#kept + 1] = hold
            total = total + hold.qty
        end
    end
    row.capHolds = (#kept > 0) and kept or nil
    return total
end

-- The posting cap a task-list row has left: `capQty` less this character's listed
-- quantity, less the row's own posts that read cannot count yet (heldByOwnPosts). The
-- client's owned-list refresh follows a post and may not have landed by the next press,
-- and a cap measured against the read alone let presses that outran it list past it:
-- three stacks of eight beside eight listed by hand, under a cap of twenty-four. Once a
-- read counts those posts it is the whole answer again, so it may RAISE the figure:
-- cap freed by a cancel, a sale or an expiry reaches the row. Nil where there is no
-- read of this visit (listedQuantity).
local function capLeft(self, row, capQty)
    local listed = listedQuantity(self, row.itemId)
    if listed == nil then return nil end
    local remaining = capQty - listed - heldByOwnPosts(row)
    if remaining < 0 then remaining = 0 end
    return remaining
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
        -- The block's own `variant`, as the wire sent it, for the search's identity
        -- rule (AHSearchIdentityRefusal): an item level or a bonus list names a
        -- version of the item as surely as a suffix does, and no search here can
        -- address one.
        variantBlock = type(action.variant) == "table" and action.variant or nil,
        stackSize = stackSize,
        numStacks = tonumber(action.numStacks) or 1,
        qty = tonumber(action.qty) or stackSize,
        -- The units the operation holds back in the bags (spec 02 §5.4: the addon
        -- posts `min(qty, available - keepQty, ...)`). The compiled `qty` already had
        -- it taken off the bags the server saw, which are a reload stale, so the live
        -- bags are measured against it again at every gate and every press.
        keepQty = positiveInt(tonumber(action.keepQty)) or 0,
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

-- ════════════════════════════════════════════════════════════════════════════
--  THE LOCAL SOURCE (owner 2026-09-25)
-- ════════════════════════════════════════════════════════════════════════════
--
-- "The auction should show all auctionable items in your bags." A plan's post tasks
-- are one source of rows; the player's own bags are the other, and they need no plan
-- at all. Every auctionable stack in the carried bags becomes ONE row per item
-- identity (item and variant), priced by a LOCAL DEFAULT OPERATION the player edits in
-- Settings (`db.profile.auctioning`: floor 50% of the market value and never below the
-- vendor price, ceiling 300%, a one-copper undercut — one silver where the client
-- cannot post copper — and a medium duration) and by the player's own terms per row.
--
-- FOUR RULES DECIDE EVERY SHAPE BELOW.
--
--   * A PLAN TASK WINS ITS OWN QUANTITY. What a plan row still means to post is held
--     back from the bags before the local row is sized, so the same stack is never
--     offered twice; whatever is left over is the local row.
--   * A LOCAL ROW IS NOT A TASK. Its uid is `local:<identity>`, never a ULID, so no
--     plan accessor resolves it and no workflow receipt is written for it. It reaches
--     the adapter through `BBB:LocalActionTask` — the plan choke's gates that are not
--     about a plan: the kill switches, combat, the generation latch, the house, the
--     block's shape under the money ceiling and the duration — and then through the
--     same checks 4-7, the same prepare, arm and commit as a plan row.
--   * THE POSTED PRICE IS THE LIVE ONE. Focus runs the targeted search, and the row
--     posts the own-excluded competing lowest minus the undercut, clamped to the
--     operation. A row's ESTIMATE — the quote's min buyout minus the undercut, or the
--     market value — is display only and re-read through `BBB:ItemPriceQuote` at every
--     call, so it goes when the price window does; posting it could undercut the
--     player's own listing, which the live read excludes.
--   * THE PLAYER'S OWN FIGURES ARE THEIR OWN. A price they type is posted exactly — a
--     cheaper competing listing is a warning on the bar, never a substitution — and
--     the last price, stack and duration they posted an item at are remembered per
--     market (`db.global.auctioningTerms`, a re-creatable cache the logout net may drop).

--- Whether a queue row's uid names a row the bags made rather than a plan task.
function BBB:AHPostIsLocal(taskUid)
    return isLocalUid(taskUid)
end

-- ── The local default operation (db.profile.auctioning) ─────────────────────

-- The shipped defaults, which the owner accepted as a set (2026-09-25). Each is also
-- the value a stored field falls back to when it cannot be read.
BBB.AUCTIONING_DEFAULTS = BBB.AUCTIONING_DEFAULTS or {
    undercut = 1,
    undercutSilver = 100,
    durationCode = "medium",
    floorPercent = 50,
    ceilingPercent = 300,
    vendorFloor = true,
}

-- The widest percentage either bound takes: a hundred times the reference.
BBB.AUCTIONING_PERCENT_MAX = BBB.AUCTIONING_PERCENT_MAX or 10000

-- The six fields and what each holds. CLOSED: a field outside it is refused rather
-- than stored, which is what keeps this player-authored store inside the eight fields
-- the SavedVariables budget bills it for.
local DEFAULT_KINDS = {
    undercut = "money", undercutSilver = "money", durationCode = "duration",
    floorPercent = "percent", ceilingPercent = "percent", vendorFloor = "bool",
}

local function moneyCeiling()
    return tonumber(BBB.LOCAL_MAX_MONEY_COPPER) or 50000000000
end

local function wholeIn(value, low, high)
    return type(value) == "number" and value == value and value == math.floor(value)
        and value >= low and value <= high
end

local function defaultValid(field, value)
    local kind = DEFAULT_KINDS[field]
    if kind == "money" then return wholeIn(value, 0, moneyCeiling()) end
    if kind == "percent" then return wholeIn(value, 0, BBB.AUCTIONING_PERCENT_MAX) end
    if kind == "duration" then return type(value) == "string" and DURATION_BAND[value] ~= nil end
    if kind == "bool" then return type(value) == "boolean" end
    return false
end

local function defaultsSection(self)
    if not callable(self.ProfileTable) then return nil end
    return self:ProfileTable("auctioning")
end

--- The local default operation as it stands: a fresh table of the six fields, each
--- the stored value where it is readable and valid and the shipped default where it
--- is not. A stored floor above the stored ceiling reads as both defaults.
function BBB:AuctioningDefaults()
    local stored = defaultsSection(self)
    local out = {}
    for field, fallback in pairs(BBB.AUCTIONING_DEFAULTS) do
        local value = nil
        if type(stored) == "table" then
            local ok, read = pcall(function() return stored[field] end)
            if ok then value = read end
        end
        if value ~= nil and defaultValid(field, value) then
            out[field] = value
        else
            out[field] = fallback
        end
    end
    if out.floorPercent > out.ceilingPercent then
        out.floorPercent = BBB.AUCTIONING_DEFAULTS.floorPercent
        out.ceilingPercent = BBB.AUCTIONING_DEFAULTS.ceilingPercent
    end
    return out
end

-- The sentences a refused default says, one home each.
local DEFAULT_REFUSAL_TEXT = {
    invalid = function()
        return label("AUC_DEFAULT_REFUSED_INVALID",
            "that is not a value this setting takes — nothing was changed")
    end,
    order = function()
        return label("AUC_DEFAULT_REFUSED_ORDER",
            "the lowest price has to stay at or under the highest — nothing was changed")
    end,
    unreadable = function()
        return label("AUC_DEFAULT_REFUSED_UNREADABLE",
            "your auctioning settings could not be read — nothing was changed")
    end,
}

-- Set by anything that moves what a local row is sized or priced by; the next read
-- re-derives the rows (see ensureSynced).
local syncDirty = true

--- Set one field of the local default operation. Answers true, or nil, the refusal
--- word (`invalid`, `order`, `unreadable`) and the sentence the Settings row renders.
--- A player-authored store: nothing here is ever evicted, and a value outside the
--- field's bounds is refused with a sentence rather than clamped.
function BBB:SetAuctioningDefault(field, value)
    if DEFAULT_KINDS[field] == nil or not defaultValid(field, value) then
        return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
    end
    local current = self:AuctioningDefaults()
    if (field == "floorPercent" and value > current.ceilingPercent)
        or (field == "ceilingPercent" and value < current.floorPercent) then
        return nil, "order", DEFAULT_REFUSAL_TEXT.order()
    end
    local db = self.db
    local profileOk, profile = pcall(function() return db and db.profile end)
    if not profileOk or type(profile) ~= "table" then
        return nil, "unreadable", DEFAULT_REFUSAL_TEXT.unreadable()
    end
    local section = defaultsSection(self)
    if section == nil then
        -- Created only where there is NOTHING there: a scalar in its place is a
        -- stored choice this build cannot read, and overwriting it would decide the
        -- player's preference for them.
        local rawOk, raw = pcall(function() return profile.auctioning end)
        if not rawOk or raw ~= nil then
            return nil, "unreadable", DEFAULT_REFUSAL_TEXT.unreadable()
        end
        section = {}
        if not pcall(function() profile.auctioning = section end) then
            return nil, "unreadable", DEFAULT_REFUSAL_TEXT.unreadable()
        end
    end
    if not pcall(function() section[field] = value end) then
        return nil, "unreadable", DEFAULT_REFUSAL_TEXT.unreadable()
    end
    syncDirty = true
    return true
end

-- ── The remembered terms (db.global.auctioningTerms) ────────────────────────
--
-- One packed string per item identity per market — `unit,stack,stacks,duration,at` —
-- the shape the SavedVariables budget measures this cache in. A RE-CREATABLE cache:
-- the next post writes it again, so the logout net may drop a whole market, and both
-- caps evict the least recently written first (Constants.lua's local-first block).

local function termsNow(self)
    local now = callable(self.ServerNow) and self:ServerNow() or nil
    if type(now) ~= "number" or now ~= now or now <= 0 or now >= 2 ^ 53 then return nil end
    return math.floor(now)
end

local function parseTerms(packed)
    if type(packed) ~= "string" then return nil end
    local unit, stack, stacks, code, at =
        packed:match("^(%d+),(%d+),(%d+),(%a+),(%d+)$")
    unit, stack, stacks, at = tonumber(unit), tonumber(stack), tonumber(stacks), tonumber(at)
    if not unit or unit < 1 or unit > moneyCeiling() then return nil end
    if not stack or stack < 1 or stack > 1000 then return nil end
    if not stacks or stacks < 1 or stacks > 1000 then return nil end
    if not code or DURATION_BAND[code] == nil then return nil end
    return { unitCopper = unit, stackSize = stack, numStacks = stacks,
        durationCode = code, at = at }
end

-- The raw store, READ ONLY: a read never creates the table, so a player who never
-- posts carries no empty store in their file.
local function termsStore(self)
    local db = self.db
    local ok, global = pcall(function() return db and db.global end)
    if not ok or type(global) ~= "table" then return nil end
    local store = rawget(global, "auctioningTerms")
    if type(store) ~= "table" then return nil end
    return store
end

--- The terms this item was last posted at on this character's market: `{ unitCopper,
--- stackSize, numStacks, durationCode, at }`, or nil where none is remembered.
function BBB:AHPostRememberedTerms(itemId, variant)
    if not positiveInt(itemId) then return nil end
    local market = self:AHPostMarketKey()
    if not market then return nil end
    local store = termsStore(self)
    local entry = store and store[market] or nil
    local terms = type(entry) == "table" and entry.terms or nil
    if type(terms) ~= "table" then return nil end
    return parseTerms(terms[identityKey(itemId, variant)])
end

-- The key in `map` whose stamp is oldest (ties by key, so eviction is deterministic).
local function oldestKey(map, stampOf, spare)
    local worstKey, worstStamp = nil, nil
    for key, value in pairs(map) do
        if key ~= spare then
            local stamp = tonumber(stampOf(value)) or 0
            if worstKey == nil or stamp < worstStamp
                or (stamp == worstStamp and tostring(key) < tostring(worstKey)) then
                worstKey, worstStamp = key, stamp
            end
        end
    end
    return worstKey
end

-- Remember what one post was made at. Answers whether it was written.
local function rememberTerms(self, itemId, variant, unit, stackSize, numStacks, durationCode)
    if not positiveInt(itemId) or not positiveInt(unit) or unit > moneyCeiling() then
        return false
    end
    if not positiveInt(stackSize) or stackSize > 1000 then return false end
    if not positiveInt(numStacks) or numStacks > 1000 then return false end
    if DURATION_BAND[durationCode] == nil then return false end
    local market = self:AHPostMarketKey()
    local now = termsNow(self)
    if not market or not now or not callable(self.GlobalTable) then return false end
    local ok, store = pcall(self.GlobalTable, self, "auctioningTerms")
    if not ok or type(store) ~= "table" then return false end
    local entry = store[market]
    if type(entry) ~= "table" or type(entry.terms) ~= "table" then
        entry = { terms = {} }
        store[market] = entry
    end
    -- `%.0f`, never `%d` (issue #484, Ledger.lua's `token`): PUC 5.1's `%d` casts
    -- through a C `long`, 32 bits on Windows WoW, so a price of 214,748g or more was
    -- written negative and `parseTerms` never read it back. Every cell here is a
    -- positive whole number, so no -0 reaches the spelling; and a string an older build
    -- wrote with `%d` below 2^31 is the same digits, so it still parses.
    entry.terms[identityKey(itemId, variant)] = ("%.0f,%.0f,%.0f,%s,%.0f")
        :format(unit, stackSize, numStacks, durationCode, now)
    entry.at = now
    local perMarket = math.max(1, math.floor(tonumber(BBB.AUCTIONING_TERMS_MAX_PER_MARKET) or 300))
    local count = 0
    for _ in pairs(entry.terms) do count = count + 1 end
    while count > perMarket do
        local key = oldestKey(entry.terms, function(packed)
            local terms = parseTerms(packed)
            return terms and terms.at or 0
        end)
        if key == nil then break end
        entry.terms[key] = nil
        count = count - 1
    end
    local markets = math.max(1, math.floor(tonumber(BBB.AUCTIONING_TERMS_MAX_MARKETS) or 10))
    local held = 0
    for _ in pairs(store) do held = held + 1 end
    while held > markets do
        local key = oldestKey(store, function(value)
            return type(value) == "table" and value.at or 0
        end, market)
        if key == nil then break end
        store[key] = nil
        held = held - 1
    end
    return true
end

-- ── The player's own terms for a row, this session ──────────────────────────
--
-- Keyed by item identity, and held OUTSIDE the rows: a row is rebuilt on every visit
-- and every bag change, and what the player typed survives both. Never written to
-- SavedVariables — the price they post at is, through the remembered terms above.
local localTerms = {}

-- ── Item facts ──────────────────────────────────────────────────────────────

-- The item's own stack limit (GetItemInfo's eighth return) and vendor sell price (its
-- eleventh), or nil for an item the client has not cached. `C_Item` first, the bare
-- global second: WoW Forever ships none of Retail's deprecation shims.
local function itemFacts(itemId)
    local ns = _G.C_Item
    local get = (type(ns) == "table" and callable(ns.GetItemInfo) and ns.GetItemInfo)
        or _G.GetItemInfo
    if not callable(get) then return nil end
    local ok, name, _, _, _, _, _, _, stackCount, _, _, sellPrice = pcall(get, itemId)
    if not ok or type(name) ~= "string" then return nil end
    return { maxStack = positiveInt(tonumber(stackCount)), sellPrice = positiveInt(tonumber(sellPrice)) }
end

-- The largest stack ONE legacy post can list, or nil off the legacy house: a legacy
-- post stages one bag slot (split or whole), so no press lists more than the largest
-- matching slot the bags hold now, nor more than the item's own stack limit. An
-- operation that leaves its stack size unset compiles one stack of the whole quantity
-- (sixty ore as one stack of sixty), and every press on it was refused "your bags hold
-- fewer than this post needs" over bags holding exactly the sixty. A bag row is shaped
-- by the same two figures (resolveLocalShape); a task-list row keeps its own shape and
-- posts it in presses of this size, each shown on the bar before it is pressed.
local function legacyStackLimit(self, itemId, anchor)
    if self:AHPostGeneration() ~= "legacy" then return nil end
    local limit = type(anchor) == "table" and positiveInt(anchor.largest) or nil
    local facts = itemFacts(itemId)
    local maxStack = facts and facts.maxStack or nil
    if maxStack and (limit == nil or maxStack < limit) then limit = maxStack end
    return limit
end

-- One item's price quote, contained: nil for no open source, and nil on a raise.
local function quoteFor(self, itemId)
    if not callable(self.ItemPriceQuote) then return nil end
    local ok, quote = pcall(self.ItemPriceQuote, self, itemId)
    if ok and type(quote) == "table" then return quote end
    return nil
end

-- ── The bag walk ────────────────────────────────────────────────────────────

-- Every auctionable stack in the carried bags, grouped by item identity: a soulbound
-- slot and a stack `BBB:SlotNeverListable` positively rules out (bind type, conjured)
-- are left out, and every unknown fails toward showing — the client's own refusal is
-- visible where a hidden stack is not. A caged pet and a variant the link grammar
-- cannot name are kept as groups of their own, so they render as blocked rows rather
-- than vanish. Answers the groups and the order the walk met them in.
local function bagGroups(self)
    local groups, order = {}, {}
    local reader = containerReader()
    if not reader then return groups, order end
    local memo = {}
    local never = callable(self.SlotNeverListable) and self.SlotNeverListable or nil
    for _, bag in ipairs(carriedBags()) do
        local slots = reader.slots(bag)
        for slot = 1, slots do
            local id, count, link, isBound = reader.info(bag, slot)
            id = positiveInt(id)
            if id and count > 0 and isBound ~= true
                and not (never and never(self, bag, slot, id, isBound, memo)) then
                local key, variant, kind
                if id == PET_CAGE_ITEM_ID then
                    key, kind = "pet:" .. id, "pet"
                else
                    local slotVariant, representable = variantOf(link)
                    if representable then
                        key, variant = identityKey(id, slotVariant), slotVariant
                    else
                        key, kind = "x:" .. id, "unresolved"
                    end
                end
                local group = groups[key]
                if not group then
                    -- The first slot the walk met the item in, which is the slot the
                    -- commodity question is asked about (AHPostSyncLocalRows): asked
                    -- with no slot, AHPostCommodityStatus walks the bags again for
                    -- one, once per item per sync.
                    group = { identity = key, itemId = id, variant = variant, kind = kind,
                        total = 0, largest = 0, bag = bag, slot = slot }
                    groups[key] = group
                    order[#order + 1] = key
                end
                group.total = group.total + count
                if count > group.largest then group.largest = count end
            end
        end
    end
    return groups, order
end

-- What the plan's rows still mean to post, per item identity: each row's stack times
-- its stack count, less what it has already posted this visit. Only a row that
-- carries an action block holds anything — a task the choke refused will not post here.
local function planHolds()
    local holds = {}
    for _, row in ipairs(queue) do
        if not isLocalUid(row.taskUid) and row.action and row.itemId then
            local want = (positiveInt(row.stackSize) or 0) * (positiveInt(row.numStacks) or 1)
                - (tonumber(row.posted) or 0)
            if want > 0 then
                local key = identityKey(row.itemId, row.variant)
                holds[key] = (holds[key] or 0) + want
            end
        end
    end
    return holds
end

-- ── A local row's shape: stack, stack count and duration ────────────────────
--
-- The player's own terms first, then what they last posted the item at, then the
-- defaults: every stack a single slot can supply on the item paths (a legacy post
-- splits one stack out of ONE slot), the whole holding as one quantity on a commodity
-- (AUC-D9), the default duration. Every figure is clamped to what the bags hold now.
local function resolveLocalShape(self, row)
    local terms = localTerms[row.identity] or {}
    local remembered = self:AHPostRememberedTerms(row.itemId, row.variant)
    local defaults = self:AuctioningDefaults()
    local have = positiveInt(row.have) or 1
    local cap
    if row.commodity == true then
        cap = have
    else
        cap = positiveInt(row.largest) or have
        if row.maxStack and row.maxStack < cap then cap = row.maxStack end
    end
    if cap > have then cap = have end
    if cap > 1000 then cap = 1000 end
    local stackSize = positiveInt(terms.stackSize)
    if not stackSize and row.commodity ~= true then
        stackSize = remembered and remembered.stackSize or nil
    end
    stackSize = stackSize or cap
    if stackSize > cap then stackSize = cap end
    local stacksCap = math.floor(have / stackSize)
    if stacksCap > 1000 then stacksCap = 1000 end
    if stacksCap < 1 then stacksCap = 1 end
    local numStacks
    if row.commodity == true then
        numStacks = 1
        stacksCap = 1
    else
        numStacks = positiveInt(terms.numStacks)
            or (remembered and remembered.numStacks) or stacksCap
    end
    if numStacks > stacksCap then numStacks = stacksCap end
    row.stackCap, row.stacksCap = cap, stacksCap
    row.stackSize, row.numStacks = stackSize, numStacks
    row.qty = stackSize * numStacks
    local code = terms.durationCode
        or (remembered and remembered.durationCode) or defaults.durationCode
    if DURATION_BAND[code] == nil then code = BBB.AUCTIONING_DEFAULTS.durationCode end
    row.durationCode = code
    local _, hours = self:AHPostDuration(code)
    row.durationHours = type(hours) == "number" and hours or nil
end

-- ── A local row's operation, as an action block ─────────────────────────────

-- A stamp a legend entry may carry: a positive whole epoch second.
local function legendStamp(value, fallback)
    local n = tonumber(value)
    if n ~= nil and n == n and n > 0 and n < 2 ^ 53 then return math.floor(n) end
    return fallback
end

-- Whether the in-game price sources are on at all: `BBB.IN_GAME_PRICE_DELIVERY_ENABLED`,
-- read the way Bridge.lua's own choke reads it, at CALL time.
local function deliveryEnabled(self)
    return self.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
end

-- The last price the player posted this item at, as a PRICE: a reference the
-- operation is measured off, and an estimate the list may show. The player's own
-- money, like their listings in pane 1 and their ledger, so no delivery window
-- fences it — but it can be a delivered figure the player posted at, so the kill
-- switch that severs every source severs it too. (The remembered stack and duration
-- size the row whatever the switch says: they are not prices.)
local function rememberedPrice(self, row)
    if not deliveryEnabled(self) then return nil end
    return self:AHPostRememberedTerms(row.itemId, row.variant)
end

-- The figure a local row's operation is measured off, what it is, and when it was
-- read: the delivered market value, else the quote's min buyout (delivered or the
-- player's own sweep), else the last price the player posted the item at. Nil where
-- there is none, which is a row that asks the player for a price.
--
-- NEVER THE LISTING THE ROW UNDERCUTS. A floor measured off the competing lowest is
-- half of the very figure the undercut is taken from, so lowest-less-one always
-- cleared it and a mispriced listing was followed all the way down. With nothing
-- else to measure against, the row offers that listing's figure as a suggestion
-- (`suggestionFor`) and posts only a price the player takes or types.
local function localReference(quote, remembered)
    if quote and quote.market then return quote.market, "market", quote.marketAsOf end
    if quote and quote.buyout then
        return quote.buyout, quote.fromScan and "scan" or "buyout", quote.asOf
    end
    if remembered and remembered.unitCopper then
        return remembered.unitCopper, "last", remembered.at
    end
    return nil
end

-- What a row's reference is right now, as one comparable word: `fixed` for a price
-- the player typed, `none` where nothing prices it, else the reference's kind and
-- figure. A row priced under one key and read under another is re-priced
-- (settleRow).
referenceKeyOf = function(self, row)
    local terms = localTerms[row.identity]
    if terms and positiveInt(terms.unitCopper) then return "fixed" end
    local reference, kind = localReference(quoteFor(self, row.itemId), rememberedPrice(self, row))
    if not reference then return "none" end
    return kind .. ":" .. tostring(reference)
end

-- The price the competing lowest less the player's undercut comes to, offered to a
-- row nothing else prices: `{ unitCopper, lowestCopper, at }`, or nil. Only off a
-- reading that can support an undercut (the whole listing, own listings excluded —
-- a `partial` or `owner_unknown` lowest may be the player's own), on the grain the
-- house posts, and never under the vendor price where the rules say so.
local function suggestionFor(self, row, snap)
    if type(snap) ~= "table" or snap.scope ~= "market" then return nil end
    local lowest = positiveInt(snap.lowest)
    if not lowest then return nil end
    local defaults = self:AuctioningDefaults()
    local grain = self:AHPostPriceGrain()
    local unit = lowest - ((grain > 1) and defaults.undercutSilver or defaults.undercut)
    if grain > 1 then unit = math.floor(unit / grain) * grain end
    if defaults.vendorFloor then
        local facts = itemFacts(row.itemId)
        local vendor = facts and facts.sellPrice or nil
        if vendor and unit < vendor then
            unit = (grain > 1) and (math.ceil(vendor / grain) * grain) or vendor
        end
    end
    if unit < grain then unit = grain end
    if unit > moneyCeiling() then return nil end
    return { unitCopper = unit, lowestCopper = lowest, at = snap.at }
end

-- The row's operation as a WIRE-SHAPED post block — the shape `LocalActionTask`
-- validates, money as attributed `{copper, source}` leaves against the block's own
-- `srcs` legend — and the basis word naming what priced it (`fixed`, `market`,
-- `scan`, `buyout`, `last`). Nil and `needs_price` where nothing prices it.
local function localBlock(self, row, quote)
    local terms = localTerms[row.identity] or {}
    local defaults = self:AuctioningDefaults()
    local grain = self:AHPostPriceGrain()
    local now = termsNow(self) or 1
    local legend, index = {}, {}
    local function leaf(copper, name, asOf)
        if index[name] == nil then
            legend[#legend + 1] = { name = name, asOf = legendStamp(asOf, now) }
            index[name] = #legend - 1
        end
        return { copper = copper, source = index[name] }
    end
    local basis
    local minLeaf, maxLeaf, normalLeaf, undercut
    local fixed = positiveInt(terms.unitCopper)
    if fixed and grain > 1 then fixed = math.floor(fixed / grain) * grain end
    if fixed and fixed >= 1 then
        -- The player's own price, exactly: floor, ceiling and normal are the one
        -- figure and nothing undercuts it, so no reading can move what is posted.
        basis = "fixed"
        minLeaf = leaf(fixed, "yourPrice", terms.at)
        maxLeaf = leaf(fixed, "yourPrice", terms.at)
        normalLeaf = leaf(fixed, "yourPrice", terms.at)
        undercut = 0
    else
        local reference, kind, asOf = localReference(quote, rememberedPrice(self, row))
        if not reference then return nil, "needs_price" end
        basis = kind
        local minimum = math.floor(reference * defaults.floorPercent / 100)
        local maximum = math.floor(reference * defaults.ceilingPercent / 100)
        local minName = kind
        if defaults.vendorFloor then
            local facts = itemFacts(row.itemId)
            local vendor = facts and facts.sellPrice or nil
            if vendor and vendor > minimum then
                minimum, minName = vendor, "vendor"
            end
        end
        if minimum < 1 then minimum = 1 end
        if maximum < minimum then maximum = minimum end
        local normal = reference
        if normal < minimum then normal = minimum end
        if normal > maximum then normal = maximum end
        minLeaf = leaf(minimum, minName, minName == "vendor" and now or asOf)
        maxLeaf = leaf(maximum, kind, asOf)
        normalLeaf = leaf(normal, kind, asOf)
        undercut = (grain > 1) and defaults.undercutSilver or defaults.undercut
    end
    local itemKey = "i:" .. tostring(row.itemId)
    if row.variant ~= nil then itemKey = itemKey .. ":" .. tostring(row.variant) end
    local stackSize = positiveInt(row.stackSize) or 1
    local numStacks = positiveInt(row.numStacks) or 1
    local block = {
        itemKey = itemKey,
        qty = stackSize * numStacks,
        stackSize = stackSize,
        numStacks = numStacks,
        keepQty = 0,
        allowPartialStack = false,
        excludeOwnListings = true,
        postCapObservedCharacters = 0,
        postCapTotalCharacters = 0,
        durationCode = row.durationCode or defaults.durationCode,
        minUnitCopper = minLeaf,
        maxUnitCopper = maxLeaf,
        normalUnitCopper = normalLeaf,
        undercutCopper = leaf(undercut, "yourRules", now),
        srcs = legend,
    }
    return block, basis
end

-- The row's operation, NORMALIZED (money as numbers) the way a plan row's is, with
-- the basis beside it and the wire block it came from. Nil and the word where nothing
-- prices the row.
local function localAction(self, row, quote)
    local block, basis = localBlock(self, row, quote)
    if not block then return nil, basis end
    local action = normalizeAction(block)
    if not action then return nil, "validation_failed" end
    action.fixed = basis == "fixed"
    action.basis = basis
    return action, basis, block
end

-- The shape a row with no price yet carries, so its gates and its search can run: a
-- focus is how it gets the one reading that may price it.
local function shapeOnly(row)
    return {
        itemKey = { itemId = row.itemId, variant = row.variant },
        stackSize = positiveInt(row.stackSize) or 1,
        numStacks = positiveInt(row.numStacks) or 1,
        qty = positiveInt(row.qty) or 1,
        durationCode = row.durationCode,
        needsPrice = true,
    }
end

-- The key the confirm bar arms against, so a terms edit between the paint and the
-- click is a stop rather than a post at figures nobody was shown. Nil on a plan row.
termsKeyOf = function(row)
    if type(row) ~= "table" or not isLocalUid(row.taskUid) then return nil end
    return table.concat({ tostring(row.fixedCopper or ""), tostring(row.stackSize),
        tostring(row.numStacks), tostring(row.durationCode) }, ":")
end

-- What a row would post at by the price sources and the player's own figures:
-- `{ unitCopper, totalCopper, basis, quote?, at? }`, or nil. `basis` names the figure:
-- `fixed` (the player's price), `buyout` (the quote's min buyout, less the undercut),
-- `market` (the market value), `last` (the last price posted), `plan` (the plan's own
-- normal figure). Re-read at EVERY call, so a figure a price source produced goes the
-- moment its window closes or the kill switch is off: it is never stored on the row.
estimateFor = function(self, row)
    -- A row listed in full posts nothing more, so it prices nothing either.
    if type(row) ~= "table" or row.state == "blocked" or row.state == "done" then
        return nil
    end
    local quote = quoteFor(self, row.itemId)
    local action, basis
    if isLocalUid(row.taskUid) then
        action, basis = localAction(self, row, quote)
    else
        action, basis = row.action, "plan"
    end
    if type(action) ~= "table" or action.needsPrice then return nil end
    local unit
    if action.fixed then
        unit = self:AHPostUnitPrice(action, action.normalUnitCopper)
    elseif quote and quote.buyout then
        unit = self:AHPostPrice(action, { state = "answered", lowest = quote.buyout,
            scope = "market" })
        -- The min buyout LESS the undercut, which is what the figure is and what its
        -- source line says ("under min buyout"); where the operation's ceiling cut it
        -- shorter still, the line says that instead, so the figure never claims to be
        -- a buyout it is not.
        basis = "buyout"
        local undercut = tonumber(action.undercutCopper) or 0
        if positiveInt(unit) and type(action.maxUnitCopper) == "number"
            and quote.buyout - undercut > action.maxUnitCopper then
            basis = "ceiling"
        end
    else
        local normal = action.normalUnitCopper or action.unitBuyoutCopper
        if normal then unit = self:AHPostUnitPrice(action, normal) end
        if basis == "scan" then basis = "buyout" end
    end
    if not positiveInt(unit) then return nil end
    local out = {
        unitCopper = unit,
        totalCopper = unit * math.max(1, pressQuantity(row)),
        rowCopper = unit * math.max(1, positiveInt(row.qty) or 1),
        basis = basis,
    }
    if basis == "buyout" or basis == "market" or basis == "ceiling" then out.quote = quote end
    if basis == "last" then
        local remembered = self:AHPostRememberedTerms(row.itemId, row.variant)
        out.at = remembered and remembered.at or nil
    end
    return out
end

-- ── The commodity verdict, per item, for the visit ─────────────────────────
--
-- The modern house answers commodity-or-item for an item, not for a slot, so the
-- answer is asked ONCE per item identity per visit — about the slot the bag walk
-- already found — and kept until the next AUCTION_HOUSE_SHOW (OnAHPostShow) or a
-- reload. A sync runs after every bag change while a menu is shown, and asking each
-- item again there, with no slot in hand, walked the whole bag once per item: 16,000
-- container reads for ninety items. An unanswered question is not kept, so an item
-- the client has not loaded yet is asked again on the next sync.
local commodityVerdicts = {}

commodityOf = function(self, group)
    local cached = commodityVerdicts[group.identity]
    if cached ~= nil then return cached end
    local location = (group.bag ~= nil and group.slot ~= nil)
        and itemLocationFor(group.bag, group.slot) or nil
    local ok, status = pcall(self.AHPostCommodityStatus, self,
        { itemId = group.itemId, variant = group.variant }, location)
    if not ok or status == nil then return nil end
    local verdict = status == "commodity"
    commodityVerdicts[group.identity] = verdict
    return verdict
end

-- ── The sync ────────────────────────────────────────────────────────────────

-- The plan sequence the plan rows were minted from, `false` for "never minted".
local mintedSequence = false

local function currentPlanSequence(self)
    if not callable(self.WorkflowPlanState) then return nil end
    local ok, state = pcall(self.WorkflowPlanState, self)
    if not ok or type(state) ~= "table" then return nil end
    return state.planSequence
end

--- Re-derive the rows the bags make, keeping the plan's rows exactly as they are.
--- Answers how many local rows the queue now holds.
---
--- A row whose identity is still in the bags keeps its state, its reading and the
--- player's terms; its count and shape follow the bags. A row whose identity left the
--- bags drops, unless a post attempt on it is still being watched. New rows start
--- waiting (`not_priced`), a caged pet and an unnameable variant start blocked with
--- the lane's own words. The rows the bags make follow the plan's, most valuable
--- first by what they would post at, then by item id.
function BBB:AHPostSyncLocalRows()
    syncDirty = false
    local holds = planHolds()
    local groups, order = bagGroups(self)
    local plan, previous = {}, {}
    for _, row in ipairs(queue) do
        if isLocalUid(row.taskUid) then
            previous[row.taskUid] = row
        else
            plan[#plan + 1] = row
        end
    end
    -- Each plan row's own share of the bags, in the plan's order: what it will draw
    -- on, so a plan row and the bag row of the same item add up to what the bags
    -- hold rather than both naming the whole count.
    local left = {}
    for _, row in ipairs(plan) do
        row.bagShare = nil
        if row.action and row.itemId then
            local key = identityKey(row.itemId, row.variant)
            if left[key] == nil then left[key] = groups[key] and groups[key].total or 0 end
            local want = (positiveInt(row.stackSize) or 0) * (positiveInt(row.numStacks) or 1)
                - (tonumber(row.posted) or 0)
            if want < 0 then want = 0 end
            local share = math.min(want, left[key])
            left[key] = left[key] - share
            row.bagShare = share
        end
    end
    local modern = self:AHPostGeneration() == "modern"
    local locals = {}
    for _, key in ipairs(order) do
        local group = groups[key]
        local free = group.total - (holds[key] or 0)
        if free > 0 then
            local uid = LOCAL_UID_PREFIX .. key
            local row = previous[uid]
            previous[uid] = nil
            local fresh = row == nil
            if fresh then row = { taskUid = uid, identity = key } end
            row.itemId, row.variant, row.kind = group.itemId, group.variant, group.kind
            row.have, row.bagTotal, row.largest = free, group.total, group.largest
            row.planHold = holds[key] or 0
            local facts = itemFacts(group.itemId)
            row.maxStack = facts and facts.maxStack or nil
            row.commodity = nil
            if modern and group.kind == nil then
                row.commodity = commodityOf(self, group)
            end
            local terms = localTerms[key]
            row.fixedCopper = terms and positiveInt(terms.unitCopper) or nil
            resolveLocalShape(self, row)
            if fresh then
                if group.kind == "pet" then
                    setState(self, row, "blocked", "adapter_unsupported")
                    row.sentence = label("AH_POST_BLOCK_CAGED_PET",
                        "caged pets are not supported yet — post them by hand")
                elseif group.kind == "unresolved" then
                    setState(self, row, "blocked", "variant_unresolved")
                else
                    setState(self, row, "deferred", "not_priced")
                end
            end
            if group.kind == nil then
                -- Bags that now hold enough bring a row their shortage blocked back:
                -- the refusal was about the bags, and the bags moved.
                if not fresh and row.state == "blocked"
                    and (row.reason == "qty_short" or row.reason == "item_absent") then
                    setState(self, row, "deferred", "not_priced")
                end
                row.action = localAction(self, row, quoteFor(self, row.itemId))
                    or shapeOnly(row)
                -- A standing reading re-prices under whatever moved — the bags, the
                -- defaults, the price sources — with no second search and at the
                -- reading's own age: the figure on the bar is always the post the next
                -- press lists, by the operation as it stands now.
                if not fresh and row.snap ~= nil and (row.state == "ready"
                    or row.state == "skipped"
                    or (row.state == "deferred" and row.reason == "needs_price")) then
                    applySnapshot(self, row, row.snap)
                end
            end
            locals[#locals + 1] = row
            rowsByUid[uid] = row
        end
    end
    for uid, row in pairs(previous) do
        if attempt ~= nil and not attempt.done and attempt.taskUid == uid then
            locals[#locals + 1] = row
        else
            releaseRow(row)
            rowsByUid[uid] = nil
            if focusedUid == uid then focusedUid = nil end
        end
    end
    local value = {}
    for _, row in ipairs(locals) do
        local estimate = estimateFor(self, row)
        value[row] = estimate and estimate.rowCopper or 0
    end
    table.sort(locals, function(a, b)
        if value[a] ~= value[b] then return value[a] > value[b] end
        return tostring(a.taskUid) < tostring(b.taskUid)
    end)
    local out = {}
    for _, row in ipairs(plan) do out[#out + 1] = row end
    for _, row in ipairs(locals) do out[#out + 1] = row end
    queue = out
    return #locals
end

--- Ask for the rows to be re-derived on the next read: the bags changed, the
--- defaults moved. Cheap, and it does nothing else — the next read pays for it.
function BBB:AHPostMarkDirty()
    syncDirty = true
    return true
end

--- Set the player's own terms for a local row: any of `unitCopper` (a price to post
--- at exactly; `false` returns to the suggested price), `stackSize`, `numStacks` and
--- `durationCode`. Answers true, or nil, the refusal word and the sentence. A row with
--- a post in flight refuses: the figures on the bar are the ones being posted.
function BBB:AHPostSetTerms(taskUid, terms)
    ensureSynced(self)
    local row = rowsByUid[taskUid]
    if not row or not isLocalUid(taskUid) or row.kind ~= nil then
        return nil, "not_local", label("AUC_TERMS_REFUSED_NOT_LOCAL",
            "only an item from your bags takes your own price")
    end
    if type(terms) ~= "table" then
        return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
    end
    if attempt ~= nil and not attempt.done and attempt.taskUid == taskUid then
        return nil, "in_flight", label("AUC_TERMS_REFUSED_IN_FLIGHT",
            "a post of this item is still being confirmed — wait for it first")
    end
    local current = localTerms[row.identity] or {}
    local nextTerms = {}
    for key, value in pairs(current) do nextTerms[key] = value end
    if terms.unitCopper == false then
        nextTerms.unitCopper = nil
    elseif terms.unitCopper ~= nil then
        local copper = positiveInt(terms.unitCopper)
        if not copper or copper > moneyCeiling() then
            return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
        end
        local grain = self:AHPostPriceGrain()
        if grain > 1 then copper = math.floor(copper / grain) * grain end
        if copper < 1 then
            return nil, "too_low", label("AUC_TERMS_REFUSED_TOO_LOW",
                "this auction house takes whole silver — type at least 1 silver")
        end
        nextTerms.unitCopper = copper
    end
    if terms.stackSize ~= nil then
        local size = positiveInt(terms.stackSize)
        if not size or size > (row.stackCap or 1) then
            return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
        end
        nextTerms.stackSize = size
    end
    if terms.numStacks ~= nil then
        local stacks = positiveInt(terms.numStacks)
        local size = nextTerms.stackSize or row.stackSize or 1
        local cap = math.max(1, math.floor((row.have or 0) / size))
        if not stacks or stacks > cap then
            return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
        end
        nextTerms.numStacks = stacks
    end
    if terms.durationCode ~= nil then
        if DURATION_BAND[terms.durationCode] == nil then
            return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
        end
        nextTerms.durationCode = terms.durationCode
    end
    nextTerms.at = termsNow(self)
    localTerms[row.identity] = nextTerms
    row.fixedCopper = nextTerms.unitCopper
    resolveLocalShape(self, row)
    row.diff = nil
    row.action = localAction(self, row, quoteFor(self, row.itemId)) or shapeOnly(row)
    -- A standing reading prices the new terms at once, with no second search: the
    -- reading's own age is kept (`applySnapshot`), so the arming window still bounds
    -- the figure the player now sees.
    if row.snap ~= nil and (row.state == "ready" or row.state == "armed_stale"
        or row.state == "skipped"
        or (row.state == "deferred" and row.reason == "needs_price")) then
        applySnapshot(self, row, row.snap)
    elseif row.state == "deferred" and row.reason == "needs_price"
        and not row.action.needsPrice then
        -- A price typed for a row nothing priced: it waits for the focus's reading.
        setState(self, row, "deferred", "not_priced")
    end
    return true
end

--- The player's own terms for a local row, as a fresh copy (or nil).
function BBB:AHPostTerms(taskUid)
    local row = rowsByUid[taskUid]
    if not row or not isLocalUid(taskUid) then return nil end
    local terms = localTerms[row.identity]
    if type(terms) ~= "table" then return nil end
    local out = {}
    for key, value in pairs(terms) do out[key] = value end
    return out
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
    row.pricing = nil
    local state = self:AHPostSnapshotVerdict(ok, result, reason)
    -- Every listing being ours is not a refused query: it is a market with nobody
    -- else in it, which prices at the normal figure.
    if not ok and reason == "own_auction_only" then state = "empty" end
    -- Contention is not a refusal either. A search the arbiter would not run right
    -- now leaves the row WAITING — it prices when it takes focus — rather than
    -- telling the player their client cannot post the item.
    if not ok and reason == "throttled" then
        -- Remembered on the row: a search the player asked for is waiting on the
        -- gate, which is what lets the surface say "throttling" for THIS row rather
        -- than for a list nobody asked to price (AHPostQueueState's `throttled`).
        row.throttled = true
        return setState(self, row, "deferred", "not_priced")
    end
    -- Nor is a search that lost its slot to a newer one — another row's focus, the
    -- pre-warm, a cancel scan or a purchase. Nothing was read and nothing refused: the
    -- row waits to be priced on its next focus, where a block took the focus away from
    -- it for the rest of the visit, saying the game had refused a post.
    if not ok and callable(self.AHSearchPreempted) and self:AHSearchPreempted(reason) then
        return setState(self, row, "deferred", "not_priced")
    end
    if state == "unavailable" then
        -- A bag row keeps the reading as one that could not be taken: nothing it says
        -- about the market is known, so the row asks for a price — and a price the
        -- player typed needs no lowest at all (applySnapshot). "The game refused this
        -- post" was the wrong sentence twice over: nothing was posted, and on the
        -- modern house the usual cause is an item nobody sells, whose zero-row answer
        -- the search refuses until this install has proven its query shape.
        if isLocalUid(row.taskUid) then
            row.snap = { state = "unavailable", reason = reason, at = frameClock() }
            return applySnapshot(self, row, row.snap, true)
        end
        setState(self, row, "blocked", "client_refused")
        -- The search's own sentence where it has one ("this item has variants the
        -- auction house search cannot tell apart"): the wire word stays the block's,
        -- and "the game refused this post" named a post nobody made.
        local said = callable(self.AHSearchRefusalText) and self:AHSearchRefusalText(reason)
            or nil
        if type(said) == "string" then row.sentence = said end
        return
    end

    local lowest, scope, cold = lowestOf(state == "empty" and nil or result)
    row.coldRows = cold
    -- The reading, kept: a local row whose terms the player edits re-prices from it
    -- with no second search, and at the age it was read (applySnapshot).
    row.snap = { state = state, lowest = lowest, scope = scope, cold = cold,
        at = frameClock() }
    return applySnapshot(self, row, row.snap, true)
end

-- The price a snapshot supports for this row. A price the PLAYER typed is priced
-- against no competing lowest at all — floor, ceiling and normal are that one figure
-- and nothing undercuts it — so a cheaper listing never moves it; the reading's own
-- lowest is kept on the row for the bar's warning.
local function snapshotPrice(self, row, snap)
    local state, lowest, scope = snap.state, snap.lowest, snap.scope
    if row.action and row.action.fixed then state, lowest, scope = "empty", nil, "empty" end
    return self:AHPostPrice(row.action, { state = state, lowest = lowest, scope = scope })
end

-- The sentence a bag row says when the reading behind it could not be taken.
local function unreadText()
    return label("AUC_NEEDS_PRICE_UNREAD",
        "no listings could be read for this item yet — type the price you want")
end

-- What decided a live figure: the player's own price (`fixed`), the competing lowest
-- less the undercut (`lowest`), the operation's highest price where that cut the
-- undercut figure short (`ceiling`), or — with nobody else selling — the operation's
-- normal figure (`normal`).
local function liveBasis(action, lowest, price)
    if action.fixed then return "fixed" end
    if lowest == nil then return "normal" end
    local undercut = tonumber(action.undercutCopper) or 0
    if type(action.maxUnitCopper) == "number" and lowest - undercut > action.maxUnitCopper
        and price <= action.maxUnitCopper then
        return "ceiling"
    end
    return "lowest"
end

-- Turn one reading into the row's figure. `fromSearch` is the search answer's own
-- call; a re-price over a kept reading (a terms edit, a shape the bags moved) is not a
-- new observation, so it emits no receipt and keeps the reading's own instant.
applySnapshot = function(self, row, snap, fromSearch)
    if type(snap) ~= "table" then return end
    local lowest, scope, cold = snap.lowest, snap.scope, snap.cold
    if isLocalUid(row.taskUid) then
        -- A local row's operation is measured off the price sources at the moment it
        -- is priced — never off this reading's lowest, which is the figure it
        -- undercuts (localReference) — and the reference it was measured off is kept,
        -- so a read after that reference moved re-prices it (settleRow).
        row.refKey = referenceKeyOf(self, row)
        local action = localAction(self, row, quoteFor(self, row.itemId))
        local unread = snap.state == "unavailable"
        if not action or (unread and not action.fixed) then
            row.action = action or shapeOnly(row)
            setState(self, row, "deferred", "needs_price")
            if unread then
                row.sentence = unreadText()
            else
                -- Nothing to measure a price against: the listing's own figure is
                -- OFFERED, and the row posts only what the player takes or types.
                row.suggest = suggestionFor(self, row, snap)
            end
            return
        end
        row.action = action
    end
    local price, priceReason = snapshotPrice(self, row, snap)
    if not price then
        if priceReason == BBB.AH_SKIP_REASON_BELOW_MIN then
            setState(self, row, "skipped", priceReason)
            -- A bag row keeps what it measured — the listing it would have undercut
            -- and the player's own lowest price that figure fell under — so its line
            -- can say so, and that a typed price (which no rule moves) posts it. The
            -- row itself still shows the estimate it would post at by the sources.
            if isLocalUid(row.taskUid) and positiveInt(lowest) and type(row.action) == "table"
                and positiveInt(row.action.minUnitCopper) then
                row.skipFigures = { lowestCopper = lowest,
                    minCopper = row.action.minUnitCopper }
            end
            if fromSearch then
                receipt(self, "task_skipped", row.taskUid, { reasonCode = priceReason })
            end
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
    -- because this runs inside a search answer's callback and walks the bags. Either
    -- way it is no more than a task-list row still owes (pressQuantity).
    local statusOk, status
    local known = nil
    if isLocalUid(row.taskUid) then known = commodityVerdicts[row.identity] end
    if known ~= nil then
        -- A bag row's verdict, asked of its own slot this visit (commodityOf).
        statusOk, status = true, known and "commodity" or "item"
    else
        statusOk, status = pcall(self.AHPostCommodityStatus, self, row.action.itemKey)
    end
    if statusOk and status == "commodity" then
        row.commodity = true
    elseif statusOk and status == "item" then
        row.commodity = false
    end
    local quantity = pressQuantity(row)
    row.live = {
        lowestCopper = lowest,
        lowestScope = scope,
        lowestAt = snap.at,
        unitCopper = price,
        quantity = quantity,
        totalCopper = price * quantity,
        coldRows = cold,
        -- What decided the figure, for the line that names its source: the player's
        -- own price, the competing lowest less the undercut, or — with nobody else
        -- selling — the operation's normal figure.
        basis = liveBasis(row.action, lowest, price),
        -- What the operation was measured off (a bag row's `market`, `buyout`,
        -- `scan`, `last`), for the line that names a figure the ceiling decided.
        reference = row.action.basis,
        -- A competing listing under the player's own price: a warning the bar says,
        -- never a substitution.
        cheaperCopper = (row.action.fixed and lowest ~= nil and lowest < price) and lowest
            or nil,
    }
    row.pricedAt = snap.at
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
    -- The row is being priced until the answer lands: what a surface says while it
    -- waits ("checking the price") rather than a sentence about a row nobody asked.
    row.pricing = true
    row.throttled = nil
    local started = self:AHSearch({
        itemId = row.itemId,
        -- The row's variant goes with its id, so the search's one identity rule
        -- ("one rule, one word, both lanes") runs for a post too: a legacy query for
        -- the base name matches no suffixed listing at all, and read as an empty
        -- house it priced a random-suffix item at its normal figure beside cheaper
        -- listings of the very same suffix.
        suffixId = row.variant,
        variant = type(row.action) == "table" and row.action.variantBlock or nil,
        qty = row.stackSize,
        band = band or "P1",
        family = "post",
        taskUid = row.taskUid,
        runToken = "post:" .. tostring(row.taskUid),
        onDone = function(searchOk, result, searchReason)
            if handled then return end
            handled = true
            -- A pre-empted search tells its caller it did not run, so nothing chained
            -- behind it (the build's next row, a focus's pre-warm) starts a search that
            -- would take the slot straight back; its time measures no round trip.
            local preempted = not searchOk and callable(self.AHSearchPreempted)
                and self:AHSearchPreempted(searchReason)
            if startedAt and frameClock() and not preempted then
                self:AHPostObserveRoundTrip(frameClock() - startedAt)
            end
            priceRow(self, row, searchOk, result, searchReason)
            if done then
                if preempted then done(false, searchReason) else done(true, nil) end
            end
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
            -- The shared rule refused, or another search took the slot (the row is
            -- then waiting, `not_priced`). Every remaining row inherits the same
            -- state, and no timer retries: reopening the auction house, or a focus
            -- on the row, is next — a build that searched on would take the slot
            -- back from the search that just took it.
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

-- ── What each task has listed (db.global.ahActions.listed) ──────────────────
--
-- A task's running total of listed units, per task revision, IN THE SAVED STORE: the
-- server keeps the highest progress it was told (spec 02, Wave 3 D16), so a total
-- that restarted at a `/reload` reported 8 for a task that had listed 24 and never
-- completed it, and the row minted after the reload offered the whole task again.
--
-- THE PLAN'S OWN `progress.qty` IS NOT THAT TOTAL. The server keeps one progress figure
-- per task uid, across every revision: a recompile for the units still owed bumps the
-- revision and leaves the figure where it was, so a task that asked for 24 and listed
-- 16 comes back at revision 2 asking for 8 with progress 16. Read as "listed at this
-- revision", that figure marked the new ask listed in full: its 8 were never offered
-- and the task never completed. So what a row offers, and when its task completes,
-- come from this device's saved total alone; the plan's figure is only the floor of
-- the progress a result REPORTS (settleAttempt), which never tells the server less
-- than it already holds.

local function tallyKey(taskUid, revision)
    return tostring(taskUid) .. "@" .. tostring(revision)
end

-- The saved totals, or the session table where the store cannot be read (no account
-- generation). `create` makes the saved table on first use; a read never does, so a
-- player who never posts a task carries none.
local function tallyRows(self, create)
    local store = actionStore(self)
    if store == nil then return listedTally end
    if type(store.listed) ~= "table" then
        if not create then return nil end
        store.listed = {}
    end
    return store.listed
end

-- What this device saw one task list at one revision: its saved total, and nothing
-- the plan says (see above).
local function listedSoFar(self, taskUid, revision)
    local rows = tallyRows(self, false)
    local held = rows and rows[tallyKey(taskUid, revision)] or nil
    return type(held) == "table" and tonumber(held.qty) or 0
end

-- The plan's own progress for one task at one revision, or 0: the floor of what a
-- result reports, never of what a row offers.
local function planProgress(self, taskUid, revision)
    if not callable(self.WorkflowTasks) then return 0 end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return 0 end
    for _, task in ipairs(tasks) do
        if type(task) == "table" and task.taskUid == taskUid
            and task.revision == revision then
            return type(task.progress) == "table" and tonumber(task.progress.qty) or 0
        end
    end
    return 0
end

-- Hold the saved totals to AH_POST_LISTED_MAX rows, oldest `at` first (an undated row
-- before any dated one, ties by key), never `keep` and never a row the resident plan
-- still carries: dropping that one would let a finished task be offered again, the
-- reload hole the store closes. A caller that cannot read the plan drops nothing.
local function pruneTallies(self, rows, keep)
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.AH_POST_LISTED_MAX, 200)))
    local count = 0
    for _ in pairs(rows) do count = count + 1 end
    if count <= cap or not callable(self.WorkflowTasks) then return end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return end
    local resident = {}
    for _, task in ipairs(tasks) do
        if type(task) == "table" then
            resident[tallyKey(task.taskUid, task.revision)] = true
        end
    end
    local candidates = {}
    for key, row in pairs(rows) do
        if key ~= keep and not resident[key] then
            local at = type(row) == "table" and tonumber(row.at) or nil
            if at ~= nil and (at ~= at or at >= math.huge) then at = nil end
            candidates[#candidates + 1] = { key = key, at = at }
        end
    end
    table.sort(candidates, function(a, b)
        if a.at ~= b.at then
            if a.at == nil then return true end
            if b.at == nil then return false end
            return a.at < b.at
        end
        return tostring(a.key) < tostring(b.key)
    end)
    for _, entry in ipairs(candidates) do
        if count <= cap then break end
        rows[entry.key] = nil
        count = count - 1
    end
end

-- One task's running total to add a listing to, created at nothing on its first
-- listing at this revision.
local function tallyFor(self, taskUid, revision)
    local rows = tallyRows(self, true)
    local key = tallyKey(taskUid, revision)
    local tally = rows[key]
    if type(tally) ~= "table" then
        tally = { qty = 0 }
        rows[key] = tally
    end
    tally.at = termsNow(self)
    if rows ~= listedTally then pruneTallies(self, rows, key) end
    return tally
end

-- The plan's `post` tasks as queue rows, in the plan's own display order.
--
-- Every `post` task the plan carries reaches the queue: the ones the choke will not
-- arm reach it BLOCKED, with the choke's own word and a sentence, because a row that
-- vanished is a row the player cannot ask about. `keep` (uid -> row) carries a row
-- over unchanged where its task survives at the same revision, so a plan refresh does
-- not throw away a row mid-post. `lazy` is a read between builds: a task the choke
-- refuses only because the auction house is shut is left out rather than shown
-- blocked — away from the house the list is a preview of the bags — and the second
-- answer says the mint was incomplete, so the next read with the house open mints it.
-- A lazily minted row that will post waits `not_priced`; a build's rows take their
-- state from its own gates and searches, as they always did.
local function mintPlanRows(self, keep, lazy)
    local rows, complete = {}, true
    if not callable(self.WorkflowTasks) then return rows, complete end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return rows, complete end
    local marketKey = self:AHPostMarketKey()
    for _, task in ipairs(tasks) do
        if task.kind == "post" then
            local kept = keep and keep[task.taskUid] or nil
            if kept ~= nil and kept.taskRevision == task.revision then
                rows[#rows + 1] = kept
            else
                local row = {
                    taskUid = task.taskUid,
                    taskRevision = task.revision,
                    title = task.title,
                    qty = task.requestedQty,
                    scopeKind = task.scopeKind,
                    scopeValue = task.scopeValue,
                    order = tonumber(task.displayOrder) or #rows + 1,
                }
                local block, blocked, _, cause = self:WorkflowActionTask(task.taskUid)
                -- Refused at a NEUTRAL house (the choke's fourth answer): the task is
                -- this realm's and this character's, so it is listed, blocked, saying
                -- the house is neutral. Left out, a plan's post rows vanished at Booty
                -- Bay with no sentence at all.
                row.neutralHouse = (not block and cause == "neutral_house") or nil
                local elsewhere = (not block and not row.neutralHouse
                    and (blocked == "wrong_realm" or blocked == "wrong_character"))
                    or (block and task.scopeKind == "realm_faction" and marketKey ~= nil
                        and not scopeMatches(self, task.scopeValue))
                if lazy and not block and blocked == "house_closed" then
                    complete = false
                    row = nil
                elseif lazy and elsewhere then
                    -- Another realm's or another character's task is not about these
                    -- bags: between builds it is left out rather than listed blocked
                    -- on every character the account plays. A build still lists it,
                    -- blocked with its own word, for the player who asked.
                    row = nil
                elseif not block then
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
                        -- What the task has listed at this revision already, in an
                        -- earlier visit or before a reload: the row offers the rest.
                        local listed = listedSoFar(self, task.taskUid, task.revision)
                        if listed > 0 then row.posted = listed end
                        local _, hours = self:AHPostDuration(action.durationCode)
                        row.durationHours = type(hours) == "number" and hours or nil
                        if lazy then setState(self, row, "deferred", "not_priced") end
                    end
                end
                if row ~= nil then rows[#rows + 1] = row end
            end
        end
    end
    table.sort(rows, function(a, b)
        if a.order ~= b.order then return (a.order or 0) < (b.order or 0) end
        return tostring(a.taskUid) < tostring(b.taskUid)
    end)
    return rows, complete
end

-- Bring the queue up to date with the plan and the bags before a read answers from
-- it: re-mint the plan's rows when its sequence moved (or none were minted this
-- visit), then re-derive the bags' rows when anything they are sized by moved. Never
-- under a running build, which owns the queue until it settles.
ensureSynced = function(self)
    if buildRun ~= nil and buildRun.running then return false end
    local sequence = currentPlanSequence(self)
    if mintedSequence == false or sequence ~= mintedSequence then
        local keep = {}
        for _, row in ipairs(queue) do
            if not isLocalUid(row.taskUid) then keep[row.taskUid] = row end
        end
        local plan, complete = mintPlanRows(self, keep, true)
        local out, changed = {}, false
        for _, row in ipairs(plan) do
            out[#out + 1] = row
            if keep[row.taskUid] ~= row then changed = true end
            rowsByUid[row.taskUid] = row
            keep[row.taskUid] = nil
        end
        for uid, row in pairs(keep) do
            changed = true
            releaseRow(row)
            rowsByUid[uid] = nil
            if focusedUid == uid then focusedUid = nil end
        end
        for _, row in ipairs(queue) do
            if isLocalUid(row.taskUid) then out[#out + 1] = row end
        end
        queue = out
        mintedSequence = complete and sequence or false
        -- The bags' rows are sized by what the plan holds, so they follow a plan whose
        -- rows moved — and only then: a mint that found the same rows (the house shut
        -- under a resident plan, re-asked on every read) costs no bag walk.
        if changed then syncDirty = true end
    end
    if syncDirty then self:AHPostSyncLocalRows() end
    return true
end

-- Build this character's post queue: the plan's rows, then the rows the bags make.
--
-- A BUILD IS A RE-READ: the queue, the reservations and every row's state start over,
-- the plan's tasks are minted afresh and the bags walked again — which is what an
-- unknown outcome waits for. The player's own terms survive it (they are not the
-- queue's). Then every row is gated in order (plan rows first, so a task's stock is
-- reserved ahead of the bags' extra) and up to `AH_QUEUE_BUILD_MAX_ITEMS` of them are
-- priced. Takes the build's own `opts`, and answers whether a build started with the
-- refusal word where none did.
function BBB:AHPostQueueBuild(opts)
    opts = opts or {}
    -- EXCEPT WHAT THE PLAN'S ROWS LISTED THIS VISIT. The re-read tells a post that
    -- went through by the bags, and bags that hold more of the item say nothing about
    -- a task's own share: a task listed in full, re-minted with nothing listed, armed
    -- again for its whole quantity ("Check live prices" beside a finished task listed
    -- it twice). A post the client refused already gave its count back
    -- (settleAttempt), so what carries is what went out. Only a task at the same
    -- revision carries it: a revised task is a new ask.
    --
    -- AND THE CAP ITS POSTS STILL HOLD (capLeft), at any revision: those listings are
    -- on the auction house whatever the task now asks, and a row minted without them
    -- measured its cap against a read that had not counted them yet — three stacks
    -- listed beside eight by hand under a cap of twenty-four when "Check live prices"
    -- came between two fast presses.
    local listed = {}
    for _, row in ipairs(queue) do
        if not isLocalUid(row.taskUid)
            and ((tonumber(row.posted) or 0) > 0 or row.capHolds ~= nil) then
            listed[row.taskUid] = row
        end
    end
    queue, rowsByUid, reservations = {}, {}, {}
    buildRun = nil
    focusedUid = nil

    local plan = mintPlanRows(self, nil, false)
    for _, row in ipairs(plan) do
        local was = listed[row.taskUid]
        if was ~= nil and was.taskRevision == row.taskRevision
            and (tonumber(was.posted) or 0) > (tonumber(row.posted) or 0) then
            row.posted = was.posted
        end
        if was ~= nil then row.capHolds = was.capHolds end
        queue[#queue + 1] = row
        rowsByUid[row.taskUid] = row
    end
    mintedSequence = currentPlanSequence(self)
    self:AHPostSyncLocalRows()
    if #queue == 0 then return false, "no_tasks" end

    -- The pre-search gates, in one pass and in the queue's order, so the reservation
    -- ledger is filled by the rows the player sees first.
    local searchable, awaiting = {}, false
    for _, row in ipairs(queue) do
        if row.action then
            local resolved = self:AHPostRowGates(row)
            if resolved then searchable[#searchable + 1] = row end
            if row.state == "deferred" and row.reason == "owned_unread" then
                awaiting = true
            end
        end
    end

    local _, _, remaining = self:WorkflowSearchBudget()
    local ceiling = math.max(0, math.floor(tonumber(BBB.AH_QUEUE_BUILD_MAX_ITEMS) or 40))
    if type(remaining) == "number" and remaining < ceiling then ceiling = remaining end

    if #searchable == 0 then
        if not awaiting then return false, "no_items" end
        -- Nothing to search YET: every row that could post is waiting for this visit's
        -- owned read. The build is kept, idle, so the read's arrival walks those rows
        -- as this press asked (resumeAwaitingRead).
        buildRun = { rows = {}, index = 1, searched = 0, ceiling = ceiling,
            running = false, reason = "owned_unread" }
        return false, "owned_unread"
    end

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
    -- A task listed in full this visit costs no search and holds no stock.
    if listedInFull(row) then
        setState(self, row, "done", "task_listed")
        return false
    end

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

    -- A row the bags made posts only what the plan's rows do not still hold, and it is
    -- the one local row of its identity, so no other local row contends for it: it
    -- reserves what it will post, and the plan's rows see that in the ledger.
    if isLocalUid(row.taskUid) then
        -- The duration has to resolve against this client's own sources before the
        -- row costs a search: a row that could never post is not worth one, and the
        -- plan's rows meet the same gate (6b) in the choke.
        if not self:AHPostDuration(action.durationCode) then
            setState(self, row, "blocked", "client_refused")
            return false
        end
        local have = anchor.total - (planHolds()[row.identity] or 0)
        row.have = have
        if have < action.stackSize then
            setState(self, row, "blocked", "qty_short")
            return false
        end
        local key = identityKey(row.itemId, row.variant)
        local reserve = action.stackSize * action.numStacks
        if reserve > have then reserve = have end
        reservations[key] = (reservations[key] or 0) + reserve
        row.reservedUnits = reserve
        return true
    end
    -- What the bags hold for this task, less what its operation keeps back.
    row.have = postableUnits(row, anchor.total)
    -- What the task still owes, and so what its next stack is: a task that listed
    -- part of itself this visit needs no more than that part, from the bags or the cap
    -- (the press lists no more either, AHPostConfirm's check 6).
    local wanted = leftQuantity(row)
    -- And on the legacy house no more than one bag slot stages (legacyStackLimit),
    -- kept on the row so the bar's press figure says the same (pressQuantity). The
    -- shape is the one the press posts (itemPressShape).
    row.stackLimit = legacyStackLimit(self, row.itemId, anchor)
    local stack, stacks = itemPressShape(action.stackSize, action.numStacks, wanted,
        row.stackLimit)

    -- The account's own posting cap, reduced by what this character already has
    -- listed. The live read can only ever LOWER the compile-time allowance: both
    -- owned-read paths are this character's own list, and the client exposes no
    -- account-wide one. The row's own posts that read cannot count yet are taken off
    -- it too (capLeft). With no read of this visit yet the row waits for one.
    if action.postCapQty ~= nil then
        local remaining = capLeft(self, row, action.postCapQty)
        if remaining == nil then
            awaitOwnedRead(self, row)
            return false
        end
        row.capRemaining = remaining
        -- Measured against what ONE press lists: a stack on the item paths (every
        -- stack under multisell), and on a commodity the whole rest in one call
        -- (AUC-D9), as check 7 measures it. Measured against one stack, a commodity
        -- task of three eights armed over a cap with fourteen left and its press listed
        -- twenty-four. The client's own reading, as the press takes it.
        local press = stack
        local commodity = row.commodity
        if commodity == nil and self:AHPostGeneration() == "modern" then
            local ok, status = pcall(self.AHPostCommodityStatus, self, action.itemKey,
                itemLocationFor(anchor.bag, anchor.slot))
            commodity = ok and status == "commodity"
        end
        if commodity == true then
            press = wanted
        elseif BBB.AH_POST_MULTISELL_ENABLED then
            press = stack * stacks
        end
        if remaining < press then
            setState(self, row, "blocked", "cap_exceeded")
            return false
        end
    end

    -- The reservation ledger. A row arms against `have - reserved`, arming
    -- reserves, and a row with insufficient unreserved stock WAITS rather than
    -- failing revalidation with a shortfall the player did not cause.
    local key = identityKey(row.itemId, row.variant)
    local held = reservations[key] or 0
    local free = row.have - held
    if free < stack then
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
    ensureSynced(self)
    local counts = { ready = 0, deferred = 0, blocked = 0, skipped = 0, armed_stale = 0 }
    local pricing, localCount, throttled = 0, 0, 0
    -- A row the gate turned back is THROTTLED only while that gate is still shut and
    -- being waited on. Once it reopens the row is simply waiting to be picked again,
    -- and a flag that outlived the gate made every later query anybody sent — the
    -- owned read, a cancel scan, a shopping search — read as this tab throttling.
    local gateShut = callable(self.AHGateWaiting) and self:AHGateWaiting() == true
    for _, row in ipairs(queue) do
        if row.pricing then pricing = pricing + 1 end
        if row.throttled and not gateShut then row.throttled = nil end
        if row.throttled then throttled = throttled + 1 end
        if isLocalUid(row.taskUid) then localCount = localCount + 1 end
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
        -- Rows whose search is out, rows whose asked-for search the gate turned
        -- back, and how many rows the bags made.
        pricing = pricing,
        throttled = throttled,
        localRows = localCount,
        building = buildRun ~= nil and buildRun.running == true,
        reason = buildRun and buildRun.reason or nil,
        searched = buildRun and buildRun.searched or 0,
        ceiling = buildRun and buildRun.ceiling or 0,
        -- How many rows this run will search: its ceiling, or fewer when the queue
        -- holds fewer searchable rows ("priced 1 of 6", never "1 of 40").
        toSearch = buildRun and math.min(buildRun.ceiling or 0, #(buildRun.rows or {})) or 0,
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
function BBB:AHPostFocus(taskUid, opts)
    ensureSynced(self)
    local row = rowsByUid[taskUid]
    if not row then return false, "validation_failed" end
    row.hold = nil
    row.armSpent = nil
    -- A row that will not post takes no focus: the lane's focus is what
    -- `AHPostQueueIdle` reads as work in flight, and a blocked, skipped or done row is
    -- none, so the row the player last focused keeps it (or the queue stays idle).
    if row.state == "blocked" or row.state == "skipped" or row.state == "done" then
        return false, row.reason
    end
    focusedUid = taskUid
    -- `price = false` is a focus with nothing to search against — the auction house
    -- is shut and the list is a preview — so the row is selected and nothing else.
    if type(opts) == "table" and opts.price == false then return true, nil end
    -- A row no build has gated holds no stock yet (a row minted between builds, or
    -- one the bags made): its gates run now, before it costs a search.
    if row.action and row.reservedUnits == nil and row.state ~= "ready"
        and row.state ~= "armed_stale" then
        if not self:AHPostRowGates(row) then return false, row.reason end
    end
    local needsPrice = row.state ~= "ready" or not rowFresh(self, row)
    if needsPrice then
        -- No pre-warm behind a search that lost its slot: the search that took it is
        -- the player's newer one, and the next row's would take it back.
        searchRow(self, row, "P0", function(ran)
            if ran and BBB.AH_POST_PREWARM_ENABLED then BBB:AHPostPrewarm() end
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
        elseif seen and row.action and row.state ~= "blocked" and row.state ~= "skipped"
            and row.state ~= "done" then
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

local settleAttempt, armWindowDeadline

-- THE OWNED-LIST EVENTS ARE NOT HERE. The listing is matched against the cancel
-- lane's STORED read (`BBB:AHOwnedSnapshot`), which that lane's own frame refreshes
-- on the same `AUCTION_OWNED_LIST_UPDATE` / `OWNED_AUCTIONS_UPDATED` — and this frame,
-- registered at wire time where the read registers at the visit, heard the event
-- first. Matched there, a legacy post read the list the event had not refreshed yet
-- and sat on "waiting for the game" until the deadline closed it. The read calls
-- `BBB:OnAHPostOwnedRefreshed` once it has stored, which is the one moment the answer
-- to "is our listing there" can have changed.
--
-- THE MULTISELL EVENTS ARE. A modern item post of several is listed one auction after
-- another, and Blizzard's own item sell frame follows it through
-- `AUCTION_MULTISELL_START(numRepetitions)`, `AUCTION_MULTISELL_UPDATE(createdCount,
-- totalToCreate)` and `AUCTION_MULTISELL_FAILURE` (Blizzard_AuctionHouseItemSellFrame
-- .lua, `forever`, `live` and `classic`). Whether `AUCTION_HOUSE_AUCTION_CREATED` fires
-- once per auction as well is not something any source says, and a post counted by it
-- alone recorded one auction of twenty and handed the other nineteen, which were listed,
-- back to the task to offer again.
local OBSERVE_EVENTS = {
    "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_ERROR",
    "AUCTION_HOUSE_POST_WARNING", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN",
    "AUCTION_MULTISELL_START", "AUCTION_MULTISELL_UPDATE", "AUCTION_MULTISELL_FAILURE",
}

-- How many of this character's own listings match ONE listing of the attempt, by its
-- exact figures `(itemId, count, buyoutCopper)`, where the stored buyout is the STACK
-- TOTAL (the cancel lane's snapshot) and therefore the integer AUC-D8 computed. One
-- listing is the whole post on the legacy house and for a commodity, and ONE item at
-- its per-item price for a modern item post, which the client lists as that many
-- auctions (`listingQty` / `listingCopper`, set where the attempt opens).
local function matchingOwned(self, row)
    if not callable(self.AHOwnedSnapshot) then return nil, nil end
    local ok, snapshot = pcall(self.AHOwnedSnapshot, self)
    if not ok or type(snapshot) ~= "table" then return nil, nil end
    local count = row.listingQty or row.quantity
    local copper = row.listingCopper or row.totalCopper
    local matches = 0
    for _, owned in ipairs(snapshot.rows or {}) do
        if owned.itemId == row.itemId
            and (tonumber(owned.count) or 0) == count
            and (tonumber(owned.buyoutCopper) or 0) == copper then
            matches = matches + 1
        end
    end
    return matches, snapshot.at
end

-- How many auctions of ONE listing `(itemId, listingQty, listingCopper)` this lane's
-- settled posts listed that the stored read does not show: the read a press takes its
-- baseline from (`ownedBefore`) may predate an earlier post's last auctions, and a read
-- stored while the next post lists then shows those as well. Counted as the next post's,
-- a read at three of the second stack's twenty, stored with no read since the first
-- stack's fifth, gave the second eighteen, and its cap hold shrank to two. A read stored
-- after a post settled shows it, so its count goes, except for a multisell the client is
-- still counting (observeTail).
local function unshownOf(itemId, listingQty, listingCopper)
    local kept, total = {}, 0
    for _, post in ipairs(unshownPosts) do
        if post == multisellTail or (tonumber(post.unshownSeq) or -1) >= ownedReads.seq then
            kept[#kept + 1] = post
            if post.itemId == itemId and post.listingQty == listingQty
                and post.listingCopper == listingCopper then
                total = total + (tonumber(post.unshownCount) or 0)
            end
        end
    end
    unshownPosts = kept
    return total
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
            -- Against ONE listing of the attempt: a modern item post of twenty
            -- creates twenty auctions of one (matchingOwned).
            local quantity = tonumber(info.quantity)
            return quantity ~= nil and quantity ~= (row.listingQty or row.quantity)
        end
    end
    return false
end

-- How many auctions a post that lists several waits for: its own count, or fewer where
-- the client's multisell said it would create fewer. Never more — a count past the
-- post's own is not this post's.
local function multisellTarget(row)
    local listings = tonumber(row.listings) or 1
    local total = positiveInt(row.multisellTotal)
    if total ~= nil and total < listings then return total end
    return listings
end

-- Whether the client's multisell for this post is still going, by its own word: it began
-- (START) or counted an auction (UPDATE), `seen` is short of the number it set out to
-- create, and it never said it stopped (FAILURE). The auctions it has yet to count are
-- neither listed nor failed as far as anything the client said — a multisell slower than
-- the window lists them after it closes — so they are held the way an unknown keeps its
-- count and its hold, never handed back for the task to offer again.
local function multisellUnfinished(row, seen)
    if row.multisellFailed then return false end
    if not row.multisellStarted and (tonumber(row.multisellCount) or 0) < 1 then
        return false
    end
    return seen < multisellTarget(row)
end

-- How many of the post's auctions the client has said it created: the created events
-- counted one by one, or the multisell's own running count, whichever is more (the two
-- describe the same auctions, so they are never added). Settles the post once that
-- reaches what it waits for; short of it, the deadline moves on, because the client
-- lists the auctions one after another and the post is not whole until the last is up.
local function advanceCreated(self, row)
    row.createdCount = math.max(tonumber(row.createdEvents) or 0,
        tonumber(row.multisellCount) or 0)
    if row.createdCount < multisellTarget(row) then
        if row.deadlineArmed then armWindowDeadline(self, row) end
        return
    end
    return settleAttempt(self)
end

-- The rows a press was refused on while the lane's own multisell listed
-- (AHPostConfirm) wait to be priced again once it has ended, rather than saying the
-- auction house is busy after it is not.
local function wakeThrottled(self)
    for _, row in ipairs(queue) do
        if row.state == "deferred" and row.reason == "throttled" then
            setState(self, row, "deferred", "not_priced")
        end
    end
end

-- The end of a multisell the window closed on (multisellTail), as the client named it:
-- `finished` (its count reached its total), `failed` (FAILURE), or `quiet` (another
-- multisell began, or a whole window passed with no word). A failure gives the auctions
-- it never created back to the task, as the settle gives back an unfinished post's; a
-- quiet end keeps them counted, as an unknown keeps its count. The task's running total
-- takes the auctions the client counted since the settle, and the cap hold is stamped
-- again at the stored read for what that read does not show, so only a read stored after
-- this end releases it.
local function endTail(self, how)
    local row = multisellTail
    if row == nil then return end
    multisellTail = nil
    row.tailArmed = nil
    local per = tonumber(row.listingQty) or 1
    local target = multisellTarget(row)
    local counted = math.max(tonumber(row.multisellCount) or 0,
        tonumber(row.createdEvents) or 0, tonumber(row.createdCount) or 0,
        tonumber(row.listedCount) or 0)
    if counted > target then counted = target end
    local before = tonumber(row.believed) or target
    local believed = (how == "failed") and counted or target
    if believed > before then believed = before end
    row.believed = believed
    local owner = rowsByUid[row.taskUid]
    local planRow = type(row.taskUid) == "string" and not isLocalUid(row.taskUid)
    if before > believed and owner ~= nil and planRow then
        owner.posted = math.max(0, (tonumber(owner.posted) or 0) - (before - believed) * per)
        syncDirty = true
        local capBlocked = owner.state == "blocked" and owner.reason == "cap_exceeded"
        if (owner.state == "done" or capBlocked) and not listedInFull(owner) then
            setState(self, owner, "deferred", "not_priced")
        end
    end
    local added = counted * per - (tonumber(row.tallied) or 0)
    if added > 0 and planRow then
        local tally = tallyFor(self, row.taskUid, row.taskRevision)
        tally.qty = (tonumber(tally.qty) or 0) + added
        row.tallied = counted * per
    end
    local matches = matchingOwned(self, row)
    local shown = matches ~= nil and math.max(0, matches - (tonumber(row.ownedBefore) or 0)) or 0
    if shown > believed then shown = believed end
    row.unshownCount, row.unshownSeq = believed - shown, ownedReads.seq
    local hold = row.capHold
    if hold ~= nil and not hold.released then
        hold.qty, hold.seq = row.unshownCount * per, ownedReads.seq
        if hold.qty <= 0 then
            hold.released = true
            row.capHold = nil
        end
    end
    local action = owner ~= nil and owner.action or nil
    if type(action) == "table" and action.postCapQty ~= nil then
        local measured = capLeft(self, owner, action.postCapQty)
        if measured ~= nil then owner.capRemaining = measured end
    end
    wakeThrottled(self)
end

-- The tail's own window: like the attempt's (armWindowDeadline), each event of the
-- multisell moves it, and it decides only what to record. A client with no clock ends
-- the tail at once, because no clock is not a licence to hold the lane's presses.
local function armTailDeadline(self, row)
    row.tailArmed = (tonumber(row.tailArmed) or 0) + 1
    local arm = row.tailArmed
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        local ok = pcall(timer.After, math.max(0, tonumber(BBB.AH_POST_OBSERVE_TIMEOUT) or 10),
            function()
                if multisellTail ~= row or row.tailArmed ~= arm then return end
                endTail(BBB, "quiet")
            end)
        if ok then return end
    end
    endTail(self, "quiet")
end

-- The events of a multisell the window closed on while the client was still counting
-- it. No post of the lane's own is open while it runs (multisellListing), so its count
-- is this post's, as it was inside the window.
local function observeTail(self, event, first, second)
    local row = multisellTail
    if event == "AUCTION_MULTISELL_FAILURE" then return endTail(self, "failed") end
    -- The client's own frame starts no multisell while one runs, so a new one means
    -- this one has stopped, having said no more than it did.
    if event == "AUCTION_MULTISELL_START" then return endTail(self, "quiet") end
    if event == "AUCTION_MULTISELL_UPDATE" then
        local count = tonumber(first)
        if count ~= nil and count >= 1 then
            row.multisellCount = math.max(tonumber(row.multisellCount) or 0, math.floor(count))
        end
        local total = positiveInt(second)
        if total ~= nil then row.multisellTotal = total end
    elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
        if createdIsAnother(first, row) then return end
        row.createdEvents = (tonumber(row.createdEvents) or 0) + 1
    else
        return
    end
    local counted = math.max(tonumber(row.multisellCount) or 0, tonumber(row.createdEvents) or 0)
    if counted >= multisellTarget(row) then return endTail(self, "finished") end
    armTailDeadline(self, row)
end

-- The multisell's own events, for an attempt that lists several auctions (a modern
-- item post of more than one). Any other attempt is one listing the created event and
-- the owned list already settle, and these say nothing about it.
--
-- NONE OF THEM CARRIES AN AUCTION ID: START carries a count, UPDATE two counts and
-- FAILURE nothing, so unlike a created event (`createdIsAnother`) a multisell cannot be
-- told apart by whose it is. One is taken as this lane's only while the lane's open
-- attempt is itself a multisell the client is not holding for the player's second press
-- (observeHandler), or while a multisell its window closed on is still counting
-- (observeTail); otherwise it is ignored. Blizzard's own item sell frame refuses a post
-- while any multisell runs (`CanPostItem` reads `multisellInProgress`, set on START), and
-- this lane refuses its own presses while its multisell lists (multisellListing), so two
-- of its posts never list at once. That leaves a hand multisell begun between this lane's
-- call and its START as the one overlap it cannot tell apart.
local function observeMultisell(self, row, event, first, second)
    if (tonumber(row.listings) or 1) <= 1 then return end
    if event == "AUCTION_MULTISELL_FAILURE" then
        -- The client stopped the multisell: what it created is the post, now.
        row.multisellFailed = true
        return settleAttempt(self)
    end
    if event == "AUCTION_MULTISELL_START" then
        row.multisellStarted = true
        row.multisellTotal = row.multisellTotal or positiveInt(first)
        if row.deadlineArmed then armWindowDeadline(self, row) end
        return
    end
    local count = tonumber(first)
    if count ~= nil and count >= 1 then
        row.created = true
        row.multisellCount = math.max(tonumber(row.multisellCount) or 0, math.floor(count))
    end
    local total = positiveInt(second)
    if total ~= nil then row.multisellTotal = total end
    return advanceCreated(self, row)
end

local function observeHandler(self, event, first, second)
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
    if not attempt or attempt.done then
        if multisellTail ~= nil then return observeTail(self, event, first, second) end
        return
    end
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
        -- A post the client lists as several auctions (a modern item post of twenty
        -- is twenty auctions of one) is settled by its LAST (advanceCreated).
        attempt.createdEvents = (attempt.createdEvents or 0) + 1
        return advanceCreated(self, attempt)
    end
    if event == "AUCTION_MULTISELL_START" or event == "AUCTION_MULTISELL_UPDATE"
        or event == "AUCTION_MULTISELL_FAILURE" then
        -- While the client holds this post for the second press nothing of ours is
        -- being listed, so a multisell in that wait is the player's own, by hand.
        if attempt.awaiting then return end
        return observeMultisell(self, attempt, event, first, second)
    end
    if event == "AUCTION_HOUSE_POST_ERROR" then
        attempt.postError = true
        -- Inside a multisell the client has not finished, an error is not the client
        -- saying the rest failed (FAILURE says that): the window waits on the
        -- multisell's own events, and its deadline moves on.
        local seen = math.max(tonumber(attempt.createdCount) or 0,
            tonumber(attempt.listedCount) or 0)
        if multisellUnfinished(attempt, seen) then
            if attempt.deadlineArmed then armWindowDeadline(self, attempt) end
            return
        end
        return settleAttempt(self)
    end
    if event == "AUCTION_HOUSE_POST_WARNING" then
        -- A warning is a CATEGORY the row renders, never a raw client string on
        -- the wire, and the row stays armed.
        attempt.warned = true
        return
    end
end

-- The rows that were waiting for this read (`owned_unread`) are gated again now that
-- it is stored, each from nothing: its old hold is released first, so the gates reserve
-- it once. A row that passes is priced the way it would have been had the read been
-- there: the focused one searches as a focus does, the rest join the build that is
-- walking the queue (or the one that finished it). A build that stopped for any other
-- reason stays stopped — its rows wait `not_priced` for a focus — because searching on
-- would take the query slot back from whatever stopped it. Only a search, never a post.
local function resumeAwaitingRead(self)
    local resumed = {}
    for _, row in ipairs(queue) do
        if row.state == "deferred" and row.reason == "owned_unread" and row.action then
            releaseRow(row)
            setState(self, row, "deferred", "not_priced")
            if self:AHPostRowGates(row) then resumed[#resumed + 1] = row end
        end
    end
    if #resumed == 0 then return end
    local build = buildRun
    local walking = build ~= nil and (build.running or build.reason == "complete"
        or build.reason == "owned_unread")
    for _, row in ipairs(resumed) do
        if row.taskUid == focusedUid then
            searchRow(self, row, "P0", function(ran)
                if ran and BBB.AH_POST_PREWARM_ENABLED then BBB:AHPostPrewarm() end
            end)
        elseif walking then
            build.rows[#build.rows + 1] = row
        end
    end
    if walking and not build.running and build.index <= #build.rows then
        build.running = true
        build.reason = nil
        buildNext(self)
    end
end

-- Whether the post being watched is now in the stored read: checked, never taken as
-- the answer — a list that moved without the attempt's exact figures in it is somebody
-- else's fact, and the window stays open for its deadline.
local function observeOwnedRead(self)
    if not attempt or attempt.done then return end
    if attempt.awaiting then
        -- The client is holding this post back for a second player press, so
        -- nothing of ours is listed yet: an owned-list diff crossing the window
        -- here is somebody else's fact and is never read as our listing.
        return
    end
    local matches = matchingOwned(self, attempt)
    local seen = (matches or 0) - (attempt.ownedBefore or 0)
    if matches ~= nil and seen > 0 then
        attempt.listed = true
        attempt.listedCount = math.max(tonumber(attempt.listedCount) or 0, seen)
        -- A post the client lists as several auctions settles on the read that
        -- shows the last of them; a read showing some moves the deadline on.
        if math.max(seen, tonumber(attempt.createdCount) or 0) < multisellTarget(attempt) then
            if attempt.deadlineArmed then armWindowDeadline(self, attempt) end
            return
        end
        settleAttempt(self)
    end
end

--- The cancel lane's owned read was just STORED (`AHCancel.lua`'s completion
--- handler calls this after it keeps a read): it is counted, so it settles the cap
--- holds of the posts made before it (capLeft), the watched post is matched against
--- it, then the rows that were waiting for it to measure their cap are gated again.
function BBB:OnAHPostOwnedRefreshed()
    if not ownedReads.inCall then ownedReads.seq = ownedReads.seq + 1 end
    observeOwnedRead(self)
    -- A read showing every auction a multisell the window closed on set out to create is
    -- the end of it, as that read would have settled it inside the window.
    local tail = multisellTail
    local matches = tail ~= nil and matchingOwned(self, tail) or nil
    if matches ~= nil then
        local seen = matches - (tonumber(tail.ownedBefore) or 0)
        tail.listedCount = math.max(tonumber(tail.listedCount) or 0, seen)
        if seen >= multisellTarget(tail) then endTail(self, "finished") end
    end
    resumeAwaitingRead(self)
end

local function armObserver(self)
    if observeEvents then return end
    if not observeFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, event, first, second)
            pcall(observeHandler, BBB, event, first, second)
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

-- The deposit of the auctions a multisell created, out of the client's figure for the
-- whole post (`CalculateItemDeposit(item, duration, quantity)`, the figure Blizzard's
-- own item sell frame shows beside the post and checks the purse against). The client
-- charges it auction by auction as it creates them, so a multisell that stopped part
-- way was charged for the ones it created. That share is the client's own figure only
-- where the whole splits into equal per-auction deposits; where it does not, no reading
-- says what each auction cost, and the row carries no deposit rather than a share
-- nobody charged (the ledger's rule: a figure the producer could not read stays
-- absent, never a guess).
local function createdShare(deposit, created, listings)
    deposit = tonumber(deposit)
    if deposit == nil or listings < 1 or deposit % listings ~= 0 then return nil end
    return (deposit / listings) * created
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
    -- A post the client lists as several auctions looks again whatever it has seen,
    -- because what it records is how many of them are up.
    local listings = tonumber(row.listings) or 1
    -- How many of the post's auctions the stored read shows (the cap hold, below).
    local readSeen = 0
    if not row.awaiting and ((not row.listed and not row.created) or listings > 1) then
        local matches = matchingOwned(self, row)
        local seen = (matches or 0) - (row.ownedBefore or 0)
        if matches ~= nil and seen > 0 then
            row.listed = true
            row.listedCount = math.max(tonumber(row.listedCount) or 0, seen)
            readSeen = seen
        end
    end
    row.done = true

    -- Several auctions of which only some went up (the client's multisell stopped
    -- part way, or the window closed on it): the post is recorded as what was SEEN,
    -- never as the quantity asked, and the rest is given back below like a refusal —
    -- except what a multisell the client has not finished has yet to count, which is
    -- held (multisellUnfinished).
    local seenCount = math.max(tonumber(row.createdCount) or 0, tonumber(row.listedCount) or 0)
    local unfinished = listings > 1 and multisellUnfinished(row, seenCount)
    -- How many of the post's auctions the lane now counts as listed or still to list: all
    -- of them unless some were seen and the rest not, and none of a post that failed or
    -- that the client was still holding for the second press (below).
    local believed = listings
    if listings > 1 and (row.created or row.listed) and seenCount < listings then
        local per = tonumber(row.listingQty) or 1
        local held = unfinished and (multisellTarget(row) - seenCount) or 0
        local owed = listings - seenCount - held
        row.unlisted = owed > 0 and owed * per or nil
        row.quantity = seenCount * per
        row.totalCopper = row.unitCopper * row.quantity
        row.depositCopper = createdShare(row.depositCopper, seenCount, listings)
        believed = seenCount + held
    end

    local outcome, reasonCode, basis = "unknown", nil, nil
    if row.refusal then
        outcome, reasonCode = "failed", "client_error"
    elseif row.postError and not row.created and not unfinished then
        -- Never inside a multisell the client has not finished, where an error says
        -- nothing of the auctions still to come (the observer's POST_ERROR branch).
        outcome, reasonCode = "failed", "client_error"
    elseif row.multisellFailed and not row.created and not row.listed then
        -- The client stopped the multisell before it said any auction was created,
        -- and no read shows one: nothing of this post is listed.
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

    row.outcome = outcome
    -- A post the client refused after its call listed nothing, so the task-list row it
    -- was counted against owes those units again: they are not "already listed" to a
    -- later press or a rebuild (AHPostQueueBuild carries the count). Nor does it hold
    -- the row's cap down any longer (capLeft): its hold is released, and a cap figure
    -- it lowered while no read had counted it yet rises back by it. An unknown keeps
    -- its count and its hold, and the bar says to check the auctions.
    --
    -- The units a multisell did not list are given back the same way, and only those:
    -- the hold shrinks by them and keeps holding the cap for the ones that are up.
    local noted = tonumber(row.notedQty) or 0
    local giveBack = 0
    if outcome == "failed" then
        giveBack = noted
    elseif row.unlisted then
        giveBack = math.min(row.unlisted, noted)
    end
    if giveBack > 0 then
        local owner = rowsByUid[row.taskUid]
        local hold = row.capHold
        local standing = hold ~= nil and not hold.released and hold.seq >= ownedReads.seq
        local freed = 0
        if hold ~= nil then
            freed = math.min(tonumber(hold.qty) or 0, giveBack)
            hold.qty = (tonumber(hold.qty) or 0) - freed
            if hold.qty <= 0 then
                hold.released = true
                row.capHold = nil
            end
        end
        if owner ~= nil and not isLocalUid(owner.taskUid) then
            local done = owner.state == "done"
            -- A later stack the hold blocked is blocked on cap this refusal just gave
            -- back, and a blocked row takes no focus, so it goes back to the gates too.
            local capBlocked = hold ~= nil and owner.state == "blocked"
                and owner.reason == "cap_exceeded"
            if standing and type(owner.capRemaining) == "number" then
                owner.capRemaining = owner.capRemaining + freed
            end
            owner.posted = math.max(0, (tonumber(owner.posted) or 0) - giveBack)
            syncDirty = true
            if (done or capBlocked) and not listedInFull(owner) then
                setState(self, owner, "deferred", "not_priced")
            end
        end
        row.notedQty = (noted - giveBack > 0) and (noted - giveBack) or nil
    end

    -- A post the client lists as several auctions holds the cap until a read stored
    -- AFTER it settled counts it. A read stored while it was still listing counted only
    -- the auctions up by then — five of twenty — and releasing the whole hold on it let
    -- the next press measure the cap as if the other fifteen were not listed: forty
    -- against a cap of thirty. So the hold is stamped again here, at the stored read, for
    -- exactly what that read does not show of the post (none: the read is the whole
    -- answer, and the hold is released), and the row's cap figure is measured again.
    local hold = row.capHold
    if listings > 1 and hold ~= nil and not hold.released then
        local left = (tonumber(hold.qty) or 0) - readSeen * (tonumber(row.listingQty) or 1)
        local owner = rowsByUid[row.taskUid]
        if left <= 0 then
            hold.released = true
            row.capHold = nil
        else
            hold.qty = left
            hold.seq = ownedReads.seq
        end
        local action = owner ~= nil and owner.action or nil
        if type(action) == "table" and action.postCapQty ~= nil then
            local measured = capLeft(self, owner, action.postCapQty)
            if measured ~= nil then owner.capRemaining = measured end
        end
    end

    -- And the auctions of it that read does not show are this post's to a later post of
    -- the same listing (unshownOf), until a read stored after the settle shows them.
    if outcome == "failed" or row.awaiting then believed = 0 end
    if listings > 1 then
        row.believed = believed
        row.unshownCount = believed - math.min(readSeen, believed)
        row.unshownSeq = ownedReads.seq
        if row.unshownCount > 0 then unshownPosts[#unshownPosts + 1] = row end
    end

    -- PROGRESS IS WHAT THE TASK HAS LISTED IN ALL, never this one post: a task of three
    -- stacks of eight lists over three presses, and the server keeps the HIGHEST progress
    -- it was told (spec 02, Wave 3 D16), so reporting each post's own 8 recorded 8 for a
    -- task that had listed 24, never completed it, and let its next compile offer the
    -- listed units again. Only a listing that was seen counts — the client's own event
    -- or the owned list — never a refusal or a silence, and the total never passes the
    -- request.
    --
    -- The REPORT never falls below the progress the plan already carries (held to the
    -- request, as the total is); the task's COMPLETION is this revision's own total
    -- meeting its ask, never a figure the plan carried over from an earlier revision
    -- (see `listedSoFar`).
    local payload = { result = outcome }
    local completes = false
    if outcome == "confirmed" or row.listed then
        local qty = tonumber(row.quantity) or 0
        local want = tonumber(row.requestedQty)
        local tally = nil
        local reported = qty
        if type(row.taskUid) == "string" and not isLocalUid(row.taskUid) then
            tally = tallyFor(self, row.taskUid, row.taskRevision)
            tally.qty = (tonumber(tally.qty) or 0) + qty
            -- What of this post the total holds, for a multisell still counting after
            -- the settle to add the rest to (endTail).
            row.tallied = qty
            qty = tally.qty
            reported = math.max(qty, planProgress(self, row.taskUid, row.taskRevision))
        end
        if want ~= nil and reported > want then reported = want end
        payload.progress = { qty = reported }
        -- The task's own completion, ONCE, when that total meets the request.
        completes = want ~= nil and qty >= want and not (tally and tally.completed)
        if completes and tally then tally.completed = true end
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
    -- observed progress (the running total above). Never on an unobserved post: the
    -- server reads a completion with no preceding result event as exact delivery.
    if completes then
        receipt(self, "task_completed", row.taskUid, {})
    end

    lastOutcome = {
        outcome = outcome,
        reasonCode = reasonCode,
        basis = basis,
        taskUid = row.taskUid,
        quantity = row.quantity,
        totalCopper = row.totalCopper,
        -- The deposit the client answered for this very post, read at the click (on
        -- the legacy house only once the stack was staged): the one moment a legacy
        -- post's deposit is known, so the outcome carries it for the surface to say.
        depositCopper = row.depositCopper,
    }
    attempt = nil
    -- A multisell the client is still counting is followed past the window to the end it
    -- names (observeTail), and the lane posts nothing until then.
    if unfinished and outcome ~= "failed" then
        multisellTail = row
        armTailDeadline(self, row)
    else
        wakeThrottled(self)
    end
    return outcome
end

-- The window's deadline. NOT a retry and not an action: the only thing it does is
-- decide what to record. A client with no clock to wait on closes the window now,
-- because no clock is not a licence to claim success.
--
-- Arming it again MOVES it: only the latest arm settles, which is how a post the
-- client lists as several auctions keeps its window open while they keep arriving.
armWindowDeadline = function(self, pending)
    pending.deadlineArmed = (tonumber(pending.deadlineArmed) or 0) + 1
    local arm = pending.deadlineArmed
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        return pcall(timer.After,
            math.max(0, tonumber(BBB.AH_POST_OBSERVE_TIMEOUT) or 10), function()
                if attempt ~= pending or pending.deadlineArmed ~= arm then return end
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
--
-- `retireHeld` is that retirement, shared with the Post press on another row: the
-- held attempt closes at `unknown` (nothing of it was listed, and nothing can be once
-- its press is gone) and its row stops offering "Confirm the post". `keepState` is a
-- row whose own press is about to open the next attempt, and is left where it is.
local function retireHeld(self, pending, keepState)
    if pending == nil or pending.done or not pending.awaiting then return false end
    if attempt == pending then settleAttempt(self) end
    local row = rowsByUid[pending.taskUid]
    if row ~= nil and row.awaitingConfirmation then
        row.awaitingConfirmation = nil
        row.pendingPost = nil
        if not keepState then setState(self, row, "armed_stale", "price_stale") end
    end
    return true
end

local function armAwaitDeadline(pending)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return false end
    return pcall(timer.After,
        math.max(0, tonumber(BBB.AH_POST_AWAIT_TIMEOUT) or 60), function()
            if attempt ~= pending then return end
            retireHeld(BBB, pending)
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

-- A post call went out for this row: what it listed no longer waits in the bags for
-- the row, and the bags' own rows are re-derived on the next read — the plan's hold
-- on its item shrank by exactly what the call listed. The attempt watching the call
-- keeps the count, so a post the client then refuses gives it back (settleAttempt);
-- and a task-list row that has now listed all its task asked for is done.
local function notePosted(self, row, quantity, pending)
    quantity = tonumber(quantity) or 0
    row.posted = (tonumber(row.posted) or 0) + quantity
    -- The cap the row last read is lowered by its OWN listing: the owned list the client
    -- refreshes after the post names it, and the next press's cap check measured that
    -- against the cap read before the post — the player's own stack drawn as an outside
    -- change ("your posting cap allows 16 more") on every later stack of a capped task.
    -- A listing the row did not make still lowers the live read below this, and stops.
    if type(row.capRemaining) == "number" then
        row.capRemaining = math.max(0, row.capRemaining - quantity)
    end
    -- And the listing holds the cap down until a read stored after it counts it
    -- (capLeft): the next press may come before the client's owned-list refresh does.
    local hold = nil
    if quantity > 0 and type(row.action) == "table" and row.action.postCapQty ~= nil then
        hold = { qty = quantity, seq = ownedReads.seq }
        row.capHolds = row.capHolds or {}
        row.capHolds[#row.capHolds + 1] = hold
    end
    if pending ~= nil then pending.notedQty, pending.capHold = quantity, hold end
    syncDirty = true
    if listedInFull(row) then setState(self, row, "done", "task_listed") end
end

-- Remember the price, stack and duration this item was just posted at, per market
-- (`BBB:AHPostRememberedTerms`). The row's own stack shape, not the one press's: a
-- legacy row of three stacks of twenty is remembered as that, and a commodity as its
-- one collapsed quantity.
local function rememberPost(self, row, prepared, durationCode)
    local stack = positiveInt(row.stackSize) or prepared.stackSize
    local stacks = positiveInt(row.numStacks) or 1
    if prepared.commodity then stack, stacks = prepared.quantity, 1 end
    if stack and stack > 1000 then stack = 1000 end
    return rememberTerms(self, row.itemId, row.variant, prepared.unitCopper, stack, stacks,
        durationCode)
end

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
    -- A task listed in full this visit has nothing left to post: whatever a press
    -- over it listed would be units the task never asked for.
    if listedInFull(row) then
        setState(self, row, "done", "task_listed")
        return false, "task_listed"
    end
    -- The client is still listing an earlier post of this lane as a multisell: nothing is
    -- posted until it ends (multisellListing), and the row waits to be priced again then
    -- (wakeThrottled). A press here replaced that post's attempt unsettled, and the
    -- earlier post's remaining updates were counted for this one.
    if multisellListing() then
        setState(self, row, "deferred", "throttled")
        return false, "throttled"
    end

    local localRow = isLocalUid(taskUid)
    local stamps, action = nil, nil
    if localRow then
        -- Check 1, for a row the bags made: the terms the bar showed are the terms on
        -- the row. An edit between the paint and the click is a stop, and the next
        -- paint arms the press over the new figures.
        if opts.termsKey ~= nil and opts.termsKey ~= termsKeyOf(row) then
            return false, "revalidation_diff"
        end
        -- Check 2 does not apply: the row was read off THIS character's own bags.
        -- Check 3: the plan choke's gates that are not about a plan, over a block
        -- built NOW — from the price sources as they stand, the player's own terms and
        -- the reading the row was priced from — so a window that closed or a default
        -- that moved since the paint re-prices here and stops in check 5.
        local built, _, block = localAction(self, row, quoteFor(self, row.itemId))
        if not built then
            row.action = shapeOnly(row)
            setState(self, row, "deferred", "needs_price")
            return false, "needs_price"
        end
        local validated, blocked = self:LocalActionTask("post", block)
        if not validated then
            setState(self, row, "blocked", blocked or "validation_failed")
            return false, blocked or "validation_failed"
        end
        action = built
        row.action = action
    else
        -- Check 1. The plan is readable, unexpired, and this row is still the row it
        -- compiled: a recompile under the player is a different task.
        stamps = planStamps(self, taskUid)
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
        local block, blocked, _, cause = self:WorkflowActionTask(taskUid)
        row.neutralHouse = (not block and cause == "neutral_house") or nil
        if not block then
            setState(self, row, "blocked", blocked or "validation_failed")
            return false, blocked or "validation_failed"
        end
        action = normalizeAction(block)
        if not action then return false, "validation_failed" end
        row.action = action
    end

    -- Check 4. Freshness, and the click ISSUES NO QUERY. A search result cannot
    -- arrive inside the handler that must make the post call, so a row whose figure
    -- aged past the arming window is DISARMED here and nothing else happens: the
    -- NEXT click re-prices it, and the one after that posts. Three presses for a
    -- stale row, one for a warm one, and never a post at a price the player did not
    -- just see. The auctioning surface asks for that re-price itself on this stop
    -- (UI/Auctioning.lua `repriceFocused`), so its player's next press is the post.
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
    -- the player agreed to. A price the player typed is recomputed as it was priced:
    -- against no competing lowest (snapshotPrice).
    local price, priceReason = snapshotPrice(self, row, {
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
    -- The lane this post takes, derived live for the same reason `AHPostPrepare`
    -- derives it: it decides what one press lists, and the plan may not answer it.
    local commodity = nil
    -- Whether one bag slot now stages a different stack from the press the bar showed.
    local limitMoved = false
    -- A task-list row asks the bags for what it has LEFT to post: what it listed this
    -- visit is gone from the bags already (notePosted), so measuring them against the
    -- whole task stopped every stack after the first on a false shortfall — "post 8
    -- instead of 24" over bags holding exactly the sixteen still owed. A bag row is
    -- re-derived from the bags after every post, so its shape is already what is left.
    --
    -- AND IT LISTS NO MORE THAN THAT (pressQuantity, which the bar and the deposit
    -- read show): the last stack is the part still owed, and a commodity lists its
    -- remainder in one call. A press that kept the task's own shape listed a whole
    -- stack over four still owed, asked a commodity for its whole quantity again, and
    -- was refused `qty_short` over bags holding exactly the remainder.
    if not localRow then
        wanted = wanted - (tonumber(row.posted) or 0)
        if stackSize * numStacks > wanted then
            commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        end
        -- AND ON THE LEGACY HOUSE NO MORE THAN ONE BAG SLOT STAGES (legacyStackLimit),
        -- re-read now: a larger stack is posted in presses of that size. A limit that
        -- moves the press off the figure the bar's press was drawn from, either way, is
        -- a stack nobody was shown: short bags say so as the shortfall below, and
        -- otherwise the press stops and the next paint shows the new figure. Bags merged
        -- between the paint and the press (fifteen and ten into twenty and five) listed
        -- twenty under a bar that said fifteen when only a SHRUNK stack stopped.
        local shownPress = pressQuantity(row)
        row.stackLimit = legacyStackLimit(self, row.itemId, anchor)
        if commodity then
            stackSize, numStacks = wanted, 1
        else
            stackSize, numStacks = itemPressShape(stackSize, numStacks, wanted,
                row.stackLimit)
        end
        limitMoved = pressQuantity(row) ~= shownPress
    end
    -- A row the bags made may post only what the plan's rows do not still hold, read
    -- NOW: a plan task wins its own quantity at the click as it did at the sizing. A
    -- task-list row may post only what its operation does not keep back, read NOW too.
    local available = anchor.total
    if localRow then
        available = available - (planHolds()[row.identity] or 0)
        if available < 0 then available = 0 end
    else
        available = postableUnits(row, available)
    end
    if available < wanted then
        -- What a reduced post would actually LIST, and it is a figure PER LANE.
        -- AUC-D5 posts one stack per confirmation on the item paths, so a task
        -- wanting three stacks of eight with twenty in the bags lists eight; a
        -- commodity is AUC-D9's single collapsed call for the whole quantity, so the
        -- same task on that lane lists all twenty. The commodity status is derived
        -- live here for the same reason `AHPostPrepare` derives it — it decides two
        -- different calls and listings and the plan is not allowed to answer it.
        --
        -- Getting the LANE wrong here is not a cosmetic diff: `AHPostPrepare`
        -- recomputes a commodity's quantity as `stackSize * numStacks`, so a
        -- reduction that kept the plan's `numStacks` asked for the ORIGINAL quantity
        -- again and was refused `qty_short` — the player pressing a button under a
        -- sentence promising a number the press could not post (BBB-430-114).
        if commodity == nil then
            commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        end
        local reduced = available
        if not commodity and reduced > stackSize then reduced = stackSize end
        -- A reduction to nothing is no post at all: the bags hold none this row may
        -- list (every unit there is one its operation keeps, or one the plan's rows
        -- hold), and a difference offering "post 0" is a press that could list nothing.
        if reduced < 1 then
            setState(self, row, "blocked", "qty_short")
            return false, "qty_short"
        end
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
    elseif limitMoved then
        -- The bags hold the whole ask, but one slot now stages a different stack from
        -- the one the bar showed. Nothing is posted; the row now carries the new stack,
        -- and the next paint shows it before a press can list it.
        receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
        return false, "revalidation_diff"
    end

    -- Check 7. The cap, re-read live less the row's own posts that read cannot count
    -- yet (capLeft) — and never against no read at all: a row priced without its gates
    -- (a pre-warm) reaches this press with none, and it stops and waits for the read
    -- rather than posting past a cap the character may already have listed. A figure
    -- that fell since the row last read it is a difference; one that rose is cap freed
    -- meanwhile, and the press takes it.
    if action.postCapQty ~= nil then
        local previous = row.capRemaining
        local remaining = capLeft(self, row, action.postCapQty)
        if remaining == nil then
            awaitOwnedRead(self, row)
            return false, "owned_unread"
        end
        if previous == nil then previous = remaining end
        row.capRemaining = remaining
        -- Against what THIS press lists, computed as `AHPostPrepare` computes it: one
        -- stack on the item paths, the collapsed `stackSize x numStacks` on a commodity
        -- (AUC-D9). Against one stack, a commodity press listed past the cap it had
        -- just read.
        if commodity == nil then
            commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        end
        local pressStacks = numStacks
        if not commodity and not BBB.AH_POST_MULTISELL_ENABLED then pressStacks = 1 end
        -- A cap left under the press blocks AT ONCE, ahead of the cap's difference: the
        -- press that accepted that difference could only have ended here, so it was a
        -- button that could never post. Nothing stays latched to offer one.
        if remaining < stackSize * pressStacks then
            row.diff = nil
            setState(self, row, "blocked", "cap_exceeded")
            return false, "cap_exceeded"
        end
        if remaining < previous
            and not accepts(row, opts, "cap_reduced", previous, remaining) then
            return stopWithDiff(self, row, "cap_reduced", previous, remaining)
        end
    end

    -- The adapter's own live revalidation, and then the one protected call.
    self:DescribeAction("post")
    local request = {
        taskUid = taskUid,
        taskRevision = stamps and stamps.taskRevision or nil,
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

    -- A post the client is still holding for its second press is retired before this
    -- one opens: the lane watches one attempt at a time, and one replaced unsettled
    -- kept its "Confirm the post" (at a figure priced minutes ago, outside any
    -- observation window) and never recorded an outcome for the attempt it wrote.
    if attempt ~= nil and not attempt.done and attempt.awaiting then
        retireHeld(self, attempt, attempt.taskUid == taskUid)
    end

    -- The attempt receipt goes out BEFORE the protected call, because after it the
    -- only honest thing to say is "we do not know": it is the record that an
    -- auction MAY now exist.
    receipt(self, "action_attempted", taskUid, {})

    -- What the post lists, and in how many auctions. A legacy stack and a commodity
    -- are ONE listing of the whole quantity; a modern ITEM post of N is N auctions of
    -- one item each at the per-item price (Blizzard's multisell, the header's table),
    -- so the observation matches, counts and waits for that many.
    local postedQty = prepared.commodity and prepared.quantity or prepared.stackSize
    local multisold = prepared.generation == "modern" and not prepared.commodity
    local listingQty = multisold and 1 or postedQty
    local ownedBefore = matchingOwned(self, {
        itemId = row.itemId,
        listingQty = listingQty,
        listingCopper = prepared.unitCopper * listingQty,
    })
    -- With the auctions of the lane's earlier posts that read does not show yet.
    if ownedBefore ~= nil then
        ownedBefore = ownedBefore + unshownOf(row.itemId, listingQty,
            prepared.unitCopper * listingQty)
    end
    local serverNow = callable(self.ServerNow) and self:ServerNow() or nil
    attempt = {
        taskUid = taskUid,
        itemId = row.itemId,
        itemName = row.itemName,
        quantity = postedQty,
        unitCopper = prepared.unitCopper,
        totalCopper = prepared.unitCopper * postedQty,
        listingQty = listingQty,
        listingCopper = prepared.unitCopper * listingQty,
        listings = multisold and postedQty or 1,
        -- The deposit the client answered for this post, where it is known before the
        -- call (the modern house reads it at prepare; the legacy one only once the
        -- stack is staged, and it is written below after the call): the modern client
        -- announces its created auctions inside the call, and a post that settled
        -- there recorded no deposit at all.
        depositCopper = prepared.depositCopper,
        requestedQty = row.qty,
        -- The revision the task's running total of listed units is kept for.
        taskRevision = stamps and stamps.taskRevision or row.taskRevision,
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
    -- CommitAction contains the call (pcall), so the flag always comes back down.
    ownedReads.inCall = true
    local ok, result = self:CommitAction("post", token)
    ownedReads.inCall = false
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
            rememberPost(self, row, prepared, action.durationCode)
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
    -- A post the client refused inside its own call, whose error closed the window
    -- already, listed nothing.
    if not (pending.done and pending.outcome == "failed") then
        notePosted(self, row, pending.quantity, pending)
    end
    rememberPost(self, row, prepared, action.durationCode)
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
    -- slot) over what the row's operation keeps back. A stack moved between the
    -- presses is a post the client would confirm against something else, and one that
    -- shrank is a post it would list short, fail, or list out of the kept units, so
    -- either stops and says so — nothing is called.
    local stop = nil
    if not locationHolds(tuple[1], row.itemId, row.variant) then
        stop = "item_absent"
    else
        local anchor, anchorReason = anchorSlot(row.itemId, row.variant)
        if anchor == nil then
            stop = anchorReason or "item_absent"
        elseif postableUnits(row, anchor.total) < held.quantity then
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

    ownedReads.inCall = true
    local ok = pcall(fn, unpack(tuple, 1, tuple.n))
    ownedReads.inCall = false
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
    if not (pending ~= nil and pending.done and pending.outcome == "failed") then
        -- What the attempt recorded where one is open: a multisell that settled short
        -- inside the call listed only what it saw.
        notePosted(self, row, pending ~= nil and pending.quantity or held.quantity, pending)
    end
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
    multisellTail, unshownPosts = nil, {}
    mintedSequence, syncDirty = false, true
    localTerms = {}
    commodityVerdicts = {}
    listedTally = {}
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
    commodityVerdicts = {}
    -- An owned read stamped before this moment is the last visit's, and the cap waits
    -- for this visit's (listedQuantity).
    visitStartedAt = frameClock()
    -- The next read mints the plan's rows and walks the bags afresh. The player's own
    -- terms are not the queue's, and survive the visit.
    mintedSequence, syncDirty = false, true
    armObserver(self)
    return true
end

--- The visit's end. Every figure a search answered describes a house the player has
--- left, so the queue keeps only the rows the bags make, each back to waiting with no
--- reading; the plan's rows are minted again at the next visit, and the reservations
--- go with the queue they were made for. An attempt still being watched is the
--- observation window's, and nothing here touches it.
function BBB:AHPostVisitClosed()
    buildRun, focusedUid = nil, nil
    reservations = {}
    local kept = {}
    for _, row in ipairs(queue) do
        row.reservedUnits = nil
        -- A post the client was holding for the player's second press is gone with
        -- the house: closing it drops the pending post. Its attempt is settled the
        -- way its own deadline settles it (armAwaitDeadline) and the press it
        -- offered is retired, so the preview away from the house never carries a
        -- "Confirm the post" over a house the player has left.
        if row.awaitingConfirmation then
            if attempt ~= nil and not attempt.done and attempt.taskUid == row.taskUid
                and attempt.awaiting then
                settleAttempt(self)
            end
            row.awaitingConfirmation, row.pendingPost = nil, nil
            if row.state == "blocked" and row.reason == "awaiting_client_confirmation" then
                row.state = "deferred"
            end
        end
        row.throttled = nil
        if isLocalUid(row.taskUid) then
            row.snap, row.pricing, row.diff, row.armSpent = nil, nil, nil, nil
            row.refKey, row.suggest = nil, nil
            if row.state ~= "blocked" then setState(self, row, "deferred", "not_priced") end
            row.live = nil
            kept[#kept + 1] = row
        else
            rowsByUid[row.taskUid] = nil
        end
    end
    queue = kept
    mintedSequence, syncDirty = false, true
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
