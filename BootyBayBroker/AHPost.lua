-- AHPost.lua — the post family (spec 03): the write half (the adapters, the legacy
-- staging protocol, the duration ordinal, the deposit) and the queue half that ranks,
-- prices and observes the rows. Every path from "the player clicked Post" to the one
-- protected call that lists an auction starts in a real OnClick.
--
-- The UNIT of each money argument, as Blizzard's own sell frames pass it; the error is
-- silent both ways, since the owned-list diff compares the same wrong figure:
--   PostAuction(minBid, buyout, runTime, stackSize, numStacks, ack)   buyout = STACK TOTAL
--   C_AuctionHouse.PostItem(item, duration, quantity, bid, buyout)     PER ITEM, no bid
--   C_AuctionHouse.PostCommodity(item, duration, quantity, unitPrice)  PER UNIT

local ADDON_NAME, BBB = ...

local label = BBB.LocaleLabel

-- ── Tunables ────────────────────────────────────────────────────────────────
-- Each is `X or default`, so a test can pin it and a second load keeps the first value.

-- AUC-D5: how many hardware events one `PostAuction` costs is a client fact the
-- capability matrix lists as unknown, so the lane passes `numStacks = 1` and iterates
-- over clicks even where the signature accepts more.
BBB.AH_POST_MULTISELL_ENABLED = BBB.AH_POST_MULTISELL_ENABLED == true

-- AUC-D8's modern grain: the modern post calls silently fail copper values (matrix §3.2;
-- the legacy call has no such restriction), so this is Blizzard's own `COPPER_PER_SILVER`,
-- declared once for the whole auction lane: the buy lane's check 10 reads it too.
BBB.COPPER_PER_SILVER = BBB.COPPER_PER_SILVER or 100

-- The least deposit WoW Forever's house charges for one auction, whatever its deposit
-- formula comes to (BBB:AHHouseDeposit is the one place that applies it).
BBB.FOREVER_MIN_DEPOSIT_COPPER = BBB.FOREVER_MIN_DEPOSIT_COPPER or 1

-- How long a modern post call that answered nothing waits for the game to name it refused
-- for this addon before it is taken as declined (Retail and WoW Forever, steps.awaitRefusal).
BBB.AH_POST_REFUSAL_SECONDS = BBB.AH_POST_REFUSAL_SECONDS or 1

-- Whether one Post press may list several identical single items on Retail and WoW Forever, read
-- at each call (BBB:AHPostSeveralPerPress). Ships off until its in-client steps are read.
if BBB.AH_POST_SEVERAL_ENABLED == nil then BBB.AH_POST_SEVERAL_ENABLED = false end

-- ── Closed vocabularies ─────────────────────────────────────────────────────

-- Every word this adapter can refuse with, each a member of the wire's `task_blocked`
-- set: a token the receipt lane cannot store, or a surface cannot map, renders as
-- nothing.
BBB.AH_POST_BLOCK_REASONS = {
    "adapter_disabled", "adapter_unsupported", "wrong_generation", "wrong_character",
    "in_combat", "client_refused", "item_absent", "qty_short", "variant_unresolved",
    "cursor_stuck", "staging_mismatch", "insufficient_funds", "validation_failed",
    "action_blocked", "action_forbidden", "awaiting_client_confirmation", "locally_ignored",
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
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("post"))
            or label("AH_POST_BLOCK_ADAPTER_DISABLED", "posting is switched off")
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
            "the game has not said yet which version of that item this is")
    end,
    cursor_stuck = function()
        return label("AH_POST_BLOCK_CURSOR_STUCK",
            "your cursor is holding something; drop it first")
    end,
    staging_mismatch = function()
        return label("AH_POST_BLOCK_STAGING_MISMATCH",
            "the auction house is holding something else; nothing was posted")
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
            "the game blocked this action; it may not be allowed here")
    end,
    action_forbidden = function()
        return label("AH_POST_BLOCK_ACTION_FORBIDDEN",
            "the game refused this action for this addon")
    end,
    awaiting_client_confirmation = function()
        return label("AH_POST_BLOCK_AWAITING_CONFIRMATION",
            "the game wants a second confirmation; click again to post")
    end,
    locally_ignored = function()
        return label("ITEM_LOCK_REASON", "Locked")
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
        "the price this would post at is under your min price")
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

local ActionKit = BBB.ActionKit

-- The slot identity, the confirm's checks and `commit`'s modern arm: one table rather
-- than a local each, so the chunk keeps its headroom under Lua's 200-local ceiling.
local steps = {}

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
-- row renders, and whatever the row needs to explain itself. `player_locked` (a stack the
-- player locked) is the row's own word and goes on the wire as `locally_ignored`; it is
-- never a lock that clears, so it carries no `held` and nothing waits on it.
local function refuse(reason, extra)
    local own = reason == "player_locked"
    local record = { reason = own and "locally_ignored"
        or (BLOCK_SET[reason] and reason or "validation_failed") }
    record.playerLocked = own or nil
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

--- The auction-house generation this lane acts on, consumed from the published reader
--- (`BBB:WorkflowActionGeneration`) and never re-derived.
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
-- Set only by a refusal attributed to our own call, per session and per client; the
-- registry persists the matching mechanism degrade.

local latched = false
-- Whether the latch was set together with the registry's degrade of this family, which
-- makes the registry's "try the button" press (`UpgradeActionMechanism`, from the shared
-- TryMechanismRow) the signal that lifts it. A latch the registry never recorded stands
-- for the session.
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

local function latch(reason)
    latched = true
    latchFollowsRegistry = ActionKit.degrade(BBB, "post", reason)
end

-- A refusal of the modern post call itself: on Retail and WoW Forever the family moves to
-- its guided row through the registry and nothing is latched off, as buying falls back
-- (the press's own settle keeps the refusal for the visit); elsewhere the latch stands.
function steps.refused(verdict)
    if BBB:AHPostRetailOrForever() then
        ActionKit.degrade(BBB, "post", verdict)
        return
    end
    latch(verdict)
end

-- ── AUC-D8: the money grain, and the unit at every boundary ─────────────────

-- The copper grain this client's post call accepts, and which fact decided it: a
-- generation decision, since `SupportsCopperValues` is a modern pre-flight absent by
-- construction on legacy (reading its absence as "floor everything" would floor every
-- legacy price). Answers the grain and the source word.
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

--- The deposit the house charges for `auctions` listings (one where absent) whose deposit
--- the client priced at `copper` in all: on WoW Forever never under the least per listing
--- (`BBB.FOREVER_MIN_DEPOSIT_COPPER`), elsewhere the figure unchanged. A listing is one
--- auction: a commodity post or a legacy stack is one, a modern item post of N is N. Nil
--- stays nil; `AHHouseDeposit(0, n)` is the least the house can charge for n listings.
function BBB:AHHouseDeposit(copper, auctions)
    copper = tonumber(copper)
    if copper == nil then return nil end
    if not callable(self.GetGameVersion) then return copper end
    local ok, version = pcall(self.GetGameVersion, self)
    if not ok or version ~= "forever" then return copper end
    local least = (positiveInt(auctions) or 1) * (tonumber(BBB.FOREVER_MIN_DEPOSIT_COPPER) or 0)
    if copper < least then return least end
    return copper
end

-- The unit price this post will actually carry, or nil plus the skip word.
--
-- Four properties, each a decision: the ceiling CLAMPS (posting below an absurd
-- market is correct), the floor REFUSES (posting under the player's own minimum
-- never is), the grain FLOORS rather than rounds (rounding up can breach the
-- ceiling or overshoot the undercut), and the floor check runs AFTER the grain, so
-- a grain that pushes a price under the floor skips rather than posts.
--
-- A ceiling clamps only where it was measured off a figure that can hold one: a plan's,
-- or a bag row's delivered market value. One measured off a single listing or the
-- player's last post ASKS instead (`action.maxAsks`, localAction): one cheap listing
-- would otherwise set the price of every post after it.
--
-- The reason beside a nil price is `BBB.AH_SKIP_REASON_BELOW_MIN` (a skip),
-- `needs_price` (the ceiling asks) or `validation_failed` (a shape the compiler should
-- never have emitted).
function BBB:AHPostUnitPrice(action, unitCopper)
    if type(action) ~= "table" then return nil, "validation_failed" end
    local price = positiveInt(unitCopper)
    if not price then return nil, "validation_failed" end
    local ceiling = action.maxUnitCopper
    if type(ceiling) == "number" and price > ceiling then
        if action.maxAsks then return nil, "needs_price" end
        price = ceiling
    end
    local grain = self:AHPostPriceGrain()
    if grain > 1 then price = math.floor(price / grain) * grain end
    local floor = action.minUnitCopper
    if type(floor) ~= "number" then return nil, "validation_failed" end
    if price < floor then return nil, BBB.AH_SKIP_REASON_BELOW_MIN end
    return price
end

-- ── The duration ordinal ────────────────────────────────────────────────────

-- The ordinal `runTime`/`duration` takes, and the hours the confirmation shows, through
-- gate 6b's ladder (`BBB:WorkflowActionDurationHours`: the client's own duration labels,
-- then `BBB.AUCTION_DURATIONS` by generation). Both failing is `client_refused`. Answers
-- the ordinal 1-3 and the hours, or no ordinal and the refusal word in the hours' place.
function BBB:AHPostDuration(code)
    local index = DURATION_BAND[code]
    if not index then return nil, "client_refused" end
    if not callable(self.WorkflowActionDurationHours) then return nil, "client_refused" end
    local ok, hours = pcall(self.WorkflowActionDurationHours, self, code)
    if not ok or type(hours) ~= "number" or hours <= 0 then return nil, "client_refused" end
    return index, hours
end

-- ── The bags: the anchor slot, and the variant identity that picks it ───────

-- The bag walks read through Containers.lua (`readApi`, `readSlot`, `carriedBags`): the
-- carried bags only, since container 5 is the first bank bag on the legacy layout,
-- whose stack the sell slot cannot take. A slot's `bound` is as the client gave it: a
-- soulbound copy of a bind-on-equip item shares the id and link of an unbound one and
-- the client refuses to post it, so only a positive `true` excludes a slot (an unknown
-- fails toward the stack being there, since the client's refusal is visible). The slot
-- COUNT is read raw (`api.slots`), so a raise reaches the caller's containment rather
-- than reading as an empty bag.

-- The client's own `ItemLocation` for one bag slot, or nil where it publishes no way to
-- build one. `CreateFromBagAndSlot` is a static method defined with a colon
-- (Blizzard_ObjectAPI's ItemLocation.lua): called with a dot the bag lands in `self`, so
-- the table is passed as `self` explicitly.
local function itemLocationFor(bag, slot)
    local api = _G.ItemLocation
    if type(api) ~= "table" or not callable(api.CreateFromBagAndSlot) then return nil end
    local ok, handle = guarded(api.CreateFromBagAndSlot, api, bag, slot)
    if not ok or handle == nil then return nil end
    return handle
end

-- Which version of an item a slot holds is what the house itself tells versions apart
-- by. The modern house groups listings by item key (itemID, itemLevel, itemSuffix,
-- battlePetSpeciesID: Blizzard_AuctionHouseFrame's SelectBrowseResult searches a browse
-- result's key whole), and C_AuctionHouse.GetItemKeyFromItem names a held slot's key. The
-- legacy house has no key: the link's random suffix is the version, and a negative one
-- needs the suffix factor its unique-id field carries. A task names its version in the
-- wire's own grammar, which a slot's link answers (steps.byHouse). An itemID-only match is
-- never the answer: it would price one version against another and stage the wrong stack.
--
-- A version is nil for the item's plain one, the suffix number where the wire's key
-- grammar can carry it, else a string `a/b` (never a `:`: a bag row's uid is
-- `local:<id>:<version>`). The modern keys a visit has read, by link, are
-- `steps.houseKeys`: one link is one item, so one key (OnAHPostShow empties it).
steps.houseKeys = {}

-- Whether the client holds an item's data (C_Item.IsItemDataCachedByID, else a name
-- GetItemInfo answers); with no way to ask, it does.
function steps.itemLoaded(itemId)
    local ns = type(_G.C_Item) == "table" and _G.C_Item or {}
    local ok, cached = guarded(ns.IsItemDataCachedByID, itemId)
    if ok then return cached == true end
    local get = callable(ns.GetItemInfo) and ns.GetItemInfo or _G.GetItemInfo
    if not callable(get) then return true end
    local read, name = guarded(get, itemId)
    return read and type(name) == "string"
end

-- The house's own key for the item in one bag slot, or nil where the client answers
-- none this lane can read: no reader, another item, a pet species, a cell that is no
-- whole number (the search's own rule, BBB:AHSearchHouseKey). With nil, `pending` where
-- the reader answered nothing about an item whose data the client has not loaded yet.
function steps.houseKeyAt(bag, slot, itemId)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetItemKeyFromItem) then return nil end
    if not callable(BBB.AHSearchHouseKey) then return nil end
    local location = itemLocationFor(bag, slot)
    if location == nil then return nil end
    local ok, key = guarded(ns.GetItemKeyFromItem, location)
    if not ok then return nil end
    if key == nil and not steps.itemLoaded(itemId) then return nil, "pending" end
    return BBB:AHSearchHouseKey(key, itemId)
end

-- Whether the item level in a held slot's house key tells no version of the item apart: a
-- WoW Forever item has one level, and a Retail house lists a commodity by its id alone. A
-- client may state the item's own level in such a key, and it is still the plain item.
-- Elsewhere a stated level stays a version.
function steps.levelIsOwn(bag, slot)
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if ok and version == "forever" then return true end
    if not ok or version ~= "retail" then return false end
    local ns = modernNamespace()
    local location = ns and itemLocationFor(bag, slot) or nil
    if location == nil then return false end
    local read, status = guarded(ns.GetItemCommodityStatus, location)
    if not read then return false end
    local published = type(_G.Enum) == "table" and _G.Enum.ItemCommodityStatus or nil
    return status == (type(published) == "table" and published.Commodity or 2)
end

-- `ownLevel`: the key's level is the item's own (steps.levelIsOwn), so an unsuffixed key
-- is the plain item whatever level it states.
-- `%.0f`, never `%d`: PUC 5.1's `%d` casts through a 32-bit `long` on Windows WoW.
function steps.versionOfKey(key, ownLevel)
    local level, suffix = key.itemLevel, key.itemSuffix
    if suffix == 0 and (level == 0 or ownLevel) then return nil end
    if level == 0 and suffix >= 1 and suffix <= 99999 then return suffix end
    return ("%.0f/%.0f"):format(level, suffix)
end

-- The version a link names on the legacy house, and `ok`, `pending` (no readable link
-- yet) or `unaddressable` (a bonus list, a cell this file cannot read).
function steps.linkVersion(link)
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parser) then return nil, "pending" end
    local id, variant, representable = parser(link)
    if not id then return nil, "pending" end
    if representable then return variant, "ok" end
    local fields = {}
    for field in (link:match("item:([^|%[%]]*)") .. ":"):gmatch("([^:]*):") do
        fields[#fields + 1] = field
        if #fields >= 13 then break end
    end
    local suffix, unique, bonus = tonumber(fields[7]), tonumber(fields[8]), fields[13]
    if (bonus == nil or bonus == "" or tonumber(bonus) == 0) and suffix and unique
        and suffix < 0 and suffix == math.floor(suffix)
        and unique > 0 and unique == math.floor(unique) then
        return ("%.0f/%.0f"):format(suffix, unique), "ok"
    end
    return nil, "unaddressable"
end

-- The sentence for a version the game has named and no house here can be asked about.
function steps.unaddressableText()
    return label("AH_POST_BLOCK_VARIANT_UNADDRESSABLE",
        "this version of the item cannot be posted from here; post it by hand")
end

-- The press refused because the stack it would list is in Blizzard's own Sell slot.
function steps.sellSlotText()
    return label("AH_POST_ROW_SELL_SLOT",
        "it is in the auction house's Sell slot; post it there or take it out")
end

-- The press refused because the stack it would list is locked by anything else (a move
-- in flight, a trade): a lock clears.
function steps.slotLockedText()
    return label("AH_POST_ROW_SLOT_LOCKED", "that stack is in use; try again in a moment")
end

-- A post of more than one unit, or of a commodity, may draw on any stack of the item, so
-- it is refused while any carried stack of it is one the player locked.
function steps.otherStackText()
    return label("ITEM_LOCK_OTHER_STACK", "Another stack is locked.")
end

-- The bag and slot a location this lane built names, or nil.
function steps.locationSlot(location)
    if type(location) ~= "table" then return nil end
    local bag, slot = location.bagID, location.slotIndex
    if callable(location.GetBagAndSlot) then
        local ok, readBag, readSlot = pcall(location.GetBagAndSlot, location)
        if ok then bag, slot = readBag, readSlot end
    end
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    if type(bag) ~= "number" or type(slot) ~= "number" then return nil end
    return bag, slot
end

-- The refusal word and sentence for a post that would need locked units: the Sell slot
-- only where the game's own sell frame holds one of them (anchorSlot's `sellHeld`).
function steps.lockedRefusal(anchor)
    if type(anchor) == "table" and anchor.sellHeld then
        return "sell_slot", steps.sellSlotText()
    end
    return "slot_locked", steps.slotLockedText()
end

-- The version a held slot posts as (see above), its status (`ok`, `pending`,
-- `unaddressable`) and, with `house`, the key it was read from. `house` reads the modern
-- house's key; without it the link names the version, the wire's own grammar. A slot
-- whose key the client will not name is its item id's plain version where its link names
-- none (the key the search builds itself), else one still waiting on the game where it
-- has not answered yet (steps.houseKeyAt), and a version no house here addresses
-- otherwise.
local function variantOf(held, house)
    local link = held and held.link
    if not house then return steps.linkVersion(link) end
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parser) then return nil, "pending" end
    local id, variant, representable = parser(link)
    if not id then return nil, "pending" end
    local known = steps.houseKeys[link]
    if known then return known.version, "ok", known.key end
    local key, unanswered = steps.houseKeyAt(held.bag, held.slot, id)
    if key == nil then
        if representable and variant == nil then return nil, "ok" end
        return nil, unanswered or "unaddressable"
    end
    local version = steps.versionOfKey(key, key.itemLevel ~= 0 and key.itemSuffix == 0
        and steps.levelIsOwn(held.bag, held.slot))
    steps.houseKeys[link] = { version = version, key = key }
    return version, "ok", key
end

-- Whether a version is read off the modern house's item key: a bag row's is (`bagRow`,
-- the rows bagGroups made), and so is any string version there, while a task's nil or
-- number is the wire's own grammar, which a slot's link answers.
function steps.byHouse(variant, bagRow)
    if BBB:AHPostGeneration() ~= "modern" then return false end
    return bagRow == true or type(variant) == "string"
end

--- Whether this client is Retail or WoW Forever, read at the call. The post press's rules
--- for those two alone go through it (its freshness window, the re-reads, a typed price's
--- freshness, one search per row, the gate stand-down, the hover, the Sell slot): every
--- other client posts exactly as it did.
function BBB:AHPostRetailOrForever()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

--- Whether one Post press lists every identical single item a row wants, as the game's own
--- Sell tab does from one click (the client's multisell): the modern house of Retail and WoW
--- Forever, unless BBB.AH_POST_SEVERAL_ENABLED is off, a press of several the game refused
--- before any auction this visit (steps.oneAPress), or a run went quiet this session
--- (steps.quietRun). BBB.AH_POST_MULTISELL_ENABLED is the legacy house's switch, not this.
function BBB:AHPostSeveralPerPress()
    if BBB.AH_POST_SEVERAL_ENABLED ~= true or steps.oneAPress or steps.quietSession
        or self:AHPostGeneration() ~= "modern" then
        return false
    end
    return self:AHPostRetailOrForever() == true
end

-- Whether a row's press lists several of its single items at once: an item that is not a
-- commodity, posted one to an auction, under BBB:AHPostSeveralPerPress.
function steps.several(row)
    return row.commodity == false and positiveInt(row.stackSize) == 1
        and BBB:AHPostSeveralPerPress()
end

-- Whether a locked bag slot is passed over when the lane picks the stack it posts from:
-- on the modern house of Retail and WoW Forever, Blizzard's own Sell slot locks the item
-- it holds and keeps its bag location, so a post that empties that slot leaves the frame
-- a location whose item is gone, and its own deposit read raises.
function steps.skipsLocked()
    local modern = BBB:AHPostGeneration() == "modern"
    return modern and BBB:AHPostRetailOrForever()
end

-- Whether the client holds one bag slot locked: the container read's own cell, else
-- C_Item.IsLocked on the slot's location.
function steps.slotLocked(bag, slot, held)
    if held ~= nil and held.locked == true then return true end
    local ns = _G.C_Item
    if type(ns) ~= "table" or not callable(ns.IsLocked) then return false end
    local location = itemLocationFor(bag, slot)
    if location == nil then return false end
    local ok, locked = guarded(ns.IsLocked, location)
    return ok and locked == true
end

-- The bag slots the game's own sell frames hold, as `bag:slot` keys: what
-- AuctionHouseFrame's ItemSellFrame and CommoditiesSellFrame answer through GetItem.
-- A read only, contained.
function steps.sellFrameSlots()
    local out = {}
    local house = _G.AuctionHouseFrame
    if type(house) ~= "table" then return out end
    for _, key in ipairs({ "ItemSellFrame", "CommoditiesSellFrame" }) do
        local frame = house[key]
        if type(frame) == "table" and callable(frame.GetItem) then
            local ok, location = pcall(frame.GetItem, frame)
            if ok and type(location) == "table" then
                local bag, slot = location.bagID, location.slotIndex
                if callable(location.GetBagAndSlot) then
                    local read, readBag, readSlot = pcall(location.GetBagAndSlot, location)
                    if read then bag, slot = readBag, readSlot end
                end
                if type(bag) == "number" and type(slot) == "number" then
                    out[bag .. ":" .. slot] = true
                end
            end
        end
    end
    return out
end

-- The deterministic anchor slot: lowest bag, then lowest slot, among unbound slots whose
-- item id AND version match the task's; the staging chain and the modern `ItemLocation`
-- both derive from it, so a bag reshuffle cannot post the wrong stack. `want`, where
-- known, prefers the first slot holding at least that many (a legacy post splits out of
-- one slot). The answer also carries the largest matching slot, the most one legacy post
-- can stage (legacyStackLimit). `bagRow` reads the version as a bag row does
-- (steps.byHouse). Where locked slots are passed over (steps.skipsLocked) the anchor is an
-- unlocked slot, `locked` marks one where every matching slot is locked, `lockedUnits`
-- counts the units those hold (`total` counts every unit), and `sellHeld` says the game's
-- own sell frame holds one of them. A stack the player locked is never the anchor and
-- none of its units counts. With no anchor: the refusal word, and the sentence where the
-- slots of the item are only versions no house here addresses.
local function anchorSlot(itemId, variant, want, bagRow)
    local api = BBB.Containers.readApi()
    if not api then return nil, "item_absent" end
    local total, anchor, anchorCount, largest = 0, nil, nil, 0
    local fit, fitCount = nil, nil
    local lockedAnchor, lockedCount, lockedUnits, sellHeld = nil, nil, 0, false
    local need = positiveInt(want)
    local unreadable, unaddressed, playerHeld = false, false, false
    local scratch = {}
    local house = steps.byHouse(variant, bagRow)
    local skipLocked = steps.skipsLocked()
    local sellSlots = nil
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        local slots = tonumber(api.slots(bag)) or 0
        if slots > 0 then
            for slot = 1, slots do
                local held = BBB.Containers.readSlot(api, bag, slot, scratch)
                local count = held and held.count
                if held and held.itemId == itemId and held.bound ~= true then
                    local slotVariant, status = variantOf(held, house)
                    if status == "pending" then
                        unreadable = true
                    elseif status ~= "ok" then
                        unaddressed = true
                    elseif slotVariant == variant and BBB.Containers.playerHeld(bag, slot) then
                        playerHeld = true
                    elseif slotVariant == variant then
                        total = total + count
                        if count > largest then largest = count end
                        if skipLocked and steps.slotLocked(bag, slot, held) then
                            lockedUnits = lockedUnits + count
                            sellSlots = sellSlots or steps.sellFrameSlots()
                            if sellSlots[bag .. ":" .. slot] then sellHeld = true end
                            if not lockedAnchor then
                                lockedAnchor = { bag = bag, slot = slot, locked = true }
                                lockedCount = count
                            end
                        else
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
    end
    if not anchor and lockedAnchor then anchor, anchorCount = lockedAnchor, lockedCount end
    if not anchor then
        if unreadable then return nil, "variant_unresolved" end
        if playerHeld then return nil, "player_locked" end
        if unaddressed then return nil, "adapter_unsupported", steps.unaddressableText() end
        return nil, "item_absent"
    end
    if fit then anchor, anchorCount = fit, fitCount end
    anchor.count = anchorCount
    anchor.total = total
    anchor.lockedUnits = lockedUnits
    anchor.sellHeld = sellHeld or nil
    anchor.largest = largest
    return anchor
end

-- ── The bag slot, as the client addresses it ────────────────────────────────

-- Whether a location this lane built still holds `itemId` at `variant`: the client's
-- own `IsValid` where the location answers one, then the same slot read the anchor
-- walk makes, on the item AND the version — a reshuffle that put another version of
-- the item there is a different post.
local function locationHolds(location, itemId, variant, bagRow)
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
    local api = BBB.Containers.readApi()
    if not api then return false end
    local held = BBB.Containers.readSlot(api, bag, slot)
    if held == nil or held.itemId ~= itemId then return false end
    local slotVariant, status = variantOf(held, steps.byHouse(variant, bagRow))
    return status == "ok" and slotVariant == variant
end

-- ── The sell slot's variant (legacy) ────────────────────────────────────────
--
-- `GetAuctionSellItemInfo` names the sell slot's item by id and count only, so a same-id
-- item of another random suffix passes both cells. The slot's link is read the way
-- Blizzard's Classic UI fills `GameTooltip` (`SetAuctionSellItem`, then `GetItem`), on a
-- private tooltip never shown; a slot this lane cannot read is never taken for the
-- task's.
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
    local link = sellSlotLink()
    local slotVariant, status = steps.linkVersion(link)
    return parser(link) == itemId and status == "ok" and slotVariant == variant
end

-- ── AUC-D9: is this item a commodity? ───────────────────────────────────────

--- `commodity`, `item`, or nil plus `client_refused`, derived live and never from the
--- plan (a raise is absence): the answer selects between two calls and two listing
--- shapes. Two readers, and a disagreement refuses: `GetItemCommodityStatus` on the slot
--- the post stages from (or the anchor slot), and `GetItemKeyInfo`'s `isCommodity`, the
--- only reader left where the player holds no such item.
function BBB:AHPostCommodityStatus(itemKey, location)
    if self:AHPostGeneration() ~= "modern" then return "item" end
    local ns = modernNamespace()
    if not ns then return nil, "client_refused" end
    local key = type(itemKey) == "table" and itemKey or nil
    local id = key and (key.itemId or key.itemID)
    if not positiveInt(id) then return nil, "client_refused" end

    if location == nil then
        local anchor = anchorSlot(id, key.variant, nil, key.bagRow)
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

-- What this client says the deposit for the whole post is, or nil plus why not:
-- `unknown` where it cannot answer, `unstaged` where the legacy answer would not be about
-- this post yet. Legacy: `GetAuctionDeposit(duration, startPrice, buyoutPrice,
-- stackSize, numStacks)` for the item in the sell slot (Blizzard_AuctionUI's
-- UpdateDeposit, prices as stack totals), read only once this post's stack is staged;
-- `CalculateAuctionDeposit(runTime)` times the stacks is the fallback. A raise is
-- absence: the row says "deposit unknown" rather than block. The answer is what the house
-- charges (BBB:AHHouseDeposit), which on WoW Forever may exceed the client's own figure.
-- `context` is `{ durationIndex, itemId, stackSize, numStacks, bid, buyout }` on legacy
-- and `{ durationIndex, itemId | item, location?, quantity, commodity }` on modern.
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
        return self:AHHouseDeposit(deposit, stacks)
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
            local anchor = anchorSlot(itemId, context.variant, nil, context.bagRow)
            location = anchor and itemLocationFor(anchor.bag, anchor.slot) or nil
        end
        if location == nil then return nil, "unknown" end
        ok, value = guarded(ns.CalculateItemDeposit, location, index, context.quantity)
    end
    local deposit = ok and tonumber(value) or nil
    if deposit == nil or deposit < 0 then return nil, "unknown" end
    -- One commodity post is one auction; an item post of N is N (the client's multisell).
    local auctions = context.commodity and 1 or positiveInt(context.quantity)
    return self:AHHouseDeposit(deposit, auctions)
end

-- Whether the player cannot cover the post's `deposit`, and the purse read. An unread
-- deposit is still at least the house's least for its `auctions`, which only WoW
-- Forever's sets. An unreadable purse is not a refusal: the client's own check is then
-- the only gate and the row says so.
local function fundsShort(deposit, auctions)
    local need = deposit
    if need == nil then need = BBB:AHHouseDeposit(0, auctions) end
    if need == nil or need <= 0 then return false end
    local ok, money = guarded(_G.GetMoney)
    if not ok or type(money) ~= "number" then return false end
    return money < need, money
end

-- The funds refusal's figures: the deposit and the purse it was read against, and the
-- sentence that names both in coins (the generic one where either will not format, and
-- where the deposit itself was unread). The deposit is said as the game's own sell frame
-- shows it, rounded up to whole silver on a house that takes no copper; the check itself
-- reads the house's figure unrounded.
local function fundsRefusal(deposit, have)
    if deposit == nil then return {} end
    local grain = BBB:AHPostPriceGrain()
    if grain > 1 then deposit = math.ceil(deposit / grain) * grain end
    local extra = { needed = deposit, have = have }
    local okNeed, need = pcall(BBB.FormatMoneyIcons, BBB, deposit)
    local okHave, held = pcall(BBB.FormatMoneyIcons, BBB, have)
    if okNeed and okHave and type(need) == "string" and type(held) == "string" then
        extra.sentence = BBB.FormatLabel("AH_POST_BLOCK_INSUFFICIENT_FUNDS_NAMED",
            "this auction's deposit is %s and you have %s", need, held)
    end
    return extra
end

-- ── The search answer, classified ───────────────────────────────────────────

--- Which of the three states a targeted search answer is. Every refusal word — ours,
--- the coordinator's readiness and cancellation words, anything at all — is
--- `unavailable`, because a query that did not run is not a market with no listings.
function BBB:AHPostSnapshotVerdict(ok, result, reason)
    if ok ~= true then return "unavailable", reason end
    if type(result) ~= "table" then return "unavailable", reason end
    local rows = result.rows
    if type(rows) ~= "table" or #rows == 0 then
        -- Every row set aside as another version's (AHSearch.lua's held-slot key check):
        -- the house answered, and not with nothing.
        if (tonumber(result.keyDropped) or 0) > 0 then return "unavailable", reason end
        return "empty"
    end
    return "answered"
end

-- ── prepare: the adapter's own live revalidation ────────────────────────────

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
                "caged pets are not supported yet; post them by hand"),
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

    if ActionKit.inCombat("open") then return refuse("in_combat") end

    -- The character this post was selected for rides inside the action block (the task's
    -- scope stays realm-faction, so the choke's gate 4 cannot compare it). The comparison
    -- is Bridge.lua's, since the site composes the key from the display realm and
    -- `GetPlayerRegionCharacterKey` normalizes it; an unresolvable identity refuses.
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
    local anchor, anchorReason, anchorSentence = anchorSlot(itemId, variant, action.stackSize,
        itemKey.bagRow)
    if not anchor then
        return refuse(anchorReason or "item_absent", { sentence = anchorSentence })
    end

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
    if (commodity or quantity > 1) and BBB.Containers.playerHeldKey(itemId) then
        return refuse("player_locked", { sentence = steps.otherStackText() })
    end
    if anchor.total < quantity then
        return refuse("qty_short", { have = anchor.total, want = quantity })
    end
    -- The post would need units in a locked slot (steps.skipsLocked): Blizzard's own Sell
    -- slot, or anything else holding them for now.
    if anchor.total - (anchor.lockedUnits or 0) < quantity then
        local held, sentence = steps.lockedRefusal(anchor)
        return refuse("staging_mismatch", { sentence = sentence, held = held })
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
        bagRow = itemKey.bagRow,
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
        local short, purse = fundsShort(deposit, commodity and 1 or quantity)
        if short then return refuse("insufficient_funds", fundsRefusal(deposit, purse)) end
    else
        -- The legacy deposit is read AFTER staging: its quantity scope is [H] and
        -- its answer is the deposit for the stack that is actually in the slot.
        prepared.depositState = "deferred"
    end

    return prepared
end

-- ── commit: the one protected call, and the protocol that precedes it ──────
--
-- Reachable from a real OnClick only; every container call in this file lives inside
-- this function (the movement guard's rule).

local function commitResult(prepared, refusalRecord, extra)
    local row = { taskUid = prepared and prepared.taskUid or nil, ok = refusalRecord == nil }
    row.refusal = refusalRecord
    for key, value in pairs(extra or {}) do row[key] = value end
    return row
end

local function commitRefusal(prepared, reason, extra)
    local _, record = refuse(reason, extra)
    return commitResult(prepared, record)
end

-- ── The client's own posting warning ────────────────────────────────────────
--
-- `PostAuction(..., false)` answers false when the house wants a warning acknowledged,
-- and the Accept of Blizzard's AUCTION_HOUSE_POST_WARNING dialog re-posts only
-- Blizzard's own cached post, so for ours it does nothing. This lane never asserts the
-- acknowledgement for the player: the post stops, the dead dialog is taken down, and the
-- row points at the auction house's own window, where the Accept works.
--
-- The modern house asks the same with `needsConfirmation` and the same dialog, whose
-- Accept replays only Blizzard's own sell frames' cached post. There the client holds
-- this post for the row's own second press, so the dead dialog is taken down and the
-- row carries the client's words beside that press.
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

-- Whether an AUCTION_HOUSE_POST_WARNING arriving now answers a post this lane just
-- declined, and so raised a dialog whose Accept can confirm nothing.
local function warningIsOurs()
    local now = adapterClock()
    return declinedWarningUntil ~= nil and now ~= nil and now <= declinedWarningUntil
end

-- A post call not this lane's made while that window is open (another addon's, or the
-- auction house's own Sell page's) closes it: the next warning may be that post's, and its
-- Accept lists it. Heard on Retail and WoW Forever through post-hooks on the house's two
-- post calls, put in once the window first opens; this lane's own call sets
-- `steps.posting` around itself.
steps.postHooks = {}

function steps.hearForeignPosts()
    if not BBB:AHPostRetailOrForever() then return end
    local ns, hook = _G.C_AuctionHouse, _G.hooksecurefunc
    if type(ns) ~= "table" or steps.postHooks[ns] or not callable(hook) then return end
    steps.postHooks[ns] = true
    for _, name in ipairs({ "PostItem", "PostCommodity" }) do
        if callable(ns[name]) then
            pcall(hook, ns, name, function()
                if not steps.posting then declinedWarningUntil = nil end
            end)
        end
    end
end

-- The dialog a post of this lane's just raised, taken down at once where it is already
-- up; otherwise it may follow a frame later, and the observer takes it down inside the
-- short window this opens. Answers whether it was up.
local function takeDeadWarningDown()
    if warningDialogUp() then
        hideWarningDialog()
        return true
    end
    steps.hearForeignPosts()
    local now = adapterClock()
    if now then
        declinedWarningUntil = now
            + math.max(0, tonumber(BBB.AH_POST_WARNING_ORPHAN_SECONDS) or 2)
    end
    return false
end

-- The client's own text for the warning, where it publishes one: what the dialog
-- would have shown the player.
local function clientWarningText()
    local text = _G.CONFIRM_AUCTION_POSTING_TEXT
    return type(text) == "string" and text or nil
end

-- The row's own words for it, with the client's text beside them where it
-- publishes one, so the player reads the warning the dialog would have shown.
local function warningRecordExtras()
    return {
        warning = true,
        warningText = clientWarningText(),
        sentence = label("AH_POST_BLOCK_CLIENT_WARNING",
            "the auction house warned about posting right now, so nothing was posted;"
            .. " post it in the auction house's own window to accept the warning"),
    }
end

-- `commit`'s modern arm: no staging, one handle, one call. The legacy arm stays written
-- out in `commit` itself, the one frame the movement guard admits its container calls in.
function steps.stageModern(prepared)
    local surface = modernSurface(prepared.commodity)
    if not surface then return commitRefusal(prepared, "adapter_unsupported") end

    local handle = prepared.item
    if type(handle) == "table" and callable(handle.IsValid) then
        local ok, valid = pcall(handle.IsValid, handle)
        if not ok or valid ~= true then
            -- A bag reshuffle between build and confirm: re-derive the anchor once,
            -- and failing that stop and show the difference rather than posting from
            -- a handle the client no longer honours.
            local anchor = anchorSlot(prepared.itemId, prepared.variant, nil, prepared.bagRow)
            local rebuilt = anchor and not anchor.locked and itemLocationFor(anchor.bag, anchor.slot)
                or nil
            if rebuilt == nil then
                return commitRefusal(prepared, "client_refused")
            end
            handle = rebuilt
            prepared.item = rebuilt
        end
    end

    -- The stack the call posts is the handle's: one that names no slot posts nothing.
    local heldBag, heldSlot = steps.locationSlot(handle)
    if heldBag == nil then return commitRefusal(prepared, "client_refused") end
    if BBB.Containers.playerHeld(heldBag, heldSlot) then
        return commitRefusal(prepared, "player_locked")
    end
    if (prepared.commodity or (tonumber(prepared.quantity) or 1) > 1)
        and BBB.Containers.playerHeldKey(prepared.itemId) then
        return commitRefusal(prepared, "player_locked", { sentence = steps.otherStackText() })
    end

    local call = prepared.commodity and "C_AuctionHouse.PostCommodity"
        or "C_AuctionHouse.PostItem"
    local token = ActionKit.armCall(BBB, prepared.taskUid, call)
    -- The call's arguments, held as one tuple: a `needsConfirmation` answer must be
    -- confirmed with exactly these (Blizzard's sell frames replay them with
    -- `SafeUnpack`). Both modern calls take a price per unit (the header's table), and the
    -- item call gets no bid: the lane posts buyout-only (spec 03 §13), as Blizzard's frame
    -- does with its bid box closed. The legacy `PostAuction` keeps its `minBid`.
    local tuple
    if prepared.commodity then
        tuple = { n = 4, handle, prepared.durationIndex, prepared.quantity,
            prepared.unitCopper }
    else
        tuple = { n = 5, handle, prepared.durationIndex, prepared.quantity,
            nil, prepared.unitCopper }
    end
    declinedWarningUntil = nil
    -- A warning dialog already up before the call is the player's own hand post's, and
    -- its Accept lists that post: only one raised by this call is dead.
    local playersDialog = warningDialogUp()
    steps.posting = true
    local called, answered = pcall(surface.post, unpack(tuple, 1, tuple.n))
    steps.posting = nil
    local verdict = ActionKit.refusalVerdict(BBB, token)
    if verdict then
        steps.refused(verdict)
        return commitResult(prepared, select(2, refuse(verdict, { call = call })),
            { call = call })
    end
    -- The modern call answers `needsConfirmation`, and `true` is the client asking
    -- for a SECOND player click. `ConfirmPostItem` is never called on our own: the
    -- row stays where it is, says what it is waiting for, and carries the tuple the
    -- player's second press replays. The client's warning dialog that comes with the
    -- answer can confirm nothing of this post (POST_WARNING above): it is taken down,
    -- and its text goes with the held post. The player's own dialog stays, and no
    -- window opens for a late one, which would be taken for this call's.
    if called and answered == true then
        if not playersDialog then takeDeadWarningDown() end
        return commitResult(prepared,
            select(2, refuse("awaiting_client_confirmation", { call = call })),
            { call = call, needsConfirmation = true, pendingPost = tuple,
                warningText = clientWarningText() })
    end
    if not called or answered == nil then
        -- Nothing came back at all: on this generation the call answers a boolean
        -- when it runs, so an absent answer is the client declining to run it. On Retail
        -- and WoW Forever the game may name it refused for this addon a frame later, which
        -- the lane waits for before it says which (steps.awaitRefusal).
        return commitResult(prepared, select(2, refuse("client_refused", { call = call })),
            { call = call, unanswered = (called and BBB:AHPostRetailOrForever()) or nil })
    end
    return commitResult(prepared, nil, {
        call = call,
        unitCopper = prepared.unitCopper,
        totalCopper = prepared.unitCopper * prepared.quantity,
        durationIndex = prepared.durationIndex,
        outcome = "unknown",
    })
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
    if ActionKit.inCombat("open") then return commitRefusal(prepared, "in_combat") end

    local splitStranded = false

    if prepared.generation == "legacy" then
        local surface = legacySurface()
        if not surface then return commitRefusal(prepared, "adapter_unsupported") end
        if BBB.Containers.playerHeld(prepared.bag, prepared.slot) then
            return commitRefusal(prepared, "player_locked")
        end
        if (tonumber(prepared.stackSize) or 1) * (tonumber(prepared.numStacks) or 1) > 1
            and BBB.Containers.playerHeldKey(prepared.itemId) then
            return commitRefusal(prepared, "player_locked", { sentence = steps.otherStackText() })
        end

        -- Is the sell slot already holding exactly this (staged by the player, or left
        -- by a refusal)? A match skips the staging and the read-back, so it is the item,
        -- the count and the variant off the slot's own link; an unreadable variant is no
        -- match and goes back to the bags.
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
            local api = BBB.Containers.readApi()
            if not api then return commitRefusal(prepared, "item_absent") end
            local live = BBB.Containers.readSlot(api, prepared.bag, prepared.slot)
            local slotItem = live and live.itemId
            local slotStack = live and live.count
            local slotVariant, status = variantOf(live, false)
            if slotItem ~= prepared.itemId then
                return commitRefusal(prepared, "item_absent")
            end
            if status == "pending" then
                return commitRefusal(prepared, "variant_unresolved")
            end
            if status ~= "ok" or slotVariant ~= prepared.variant then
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
                local token = ActionKit.armCall(BBB, prepared.taskUid, "SplitContainerItem")
                guarded(splitCall, prepared.bag, prepared.slot, prepared.stackSize)
                local verdict = ActionKit.refusalVerdict(BBB, token)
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
                local token = ActionKit.armCall(BBB, prepared.taskUid, "PickupContainerItem")
                guarded(pickupCall, prepared.bag, prepared.slot)
                local verdict = ActionKit.refusalVerdict(BBB, token)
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
                return commitResult(prepared, select(2, refuse("staging_mismatch", {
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
        local short, purse = fundsShort(deposit, prepared.numStacks)
        if short then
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
            local extra = fundsRefusal(deposit, purse)
            extra.stagedSplit = splitStranded
            extra.remerge = remerge
            if splitStranded then
                extra.sentence = withSplitNote(extra.sentence
                    or BBB:AHPostRefusalText("insufficient_funds"))
            end
            return commitRefusal(prepared, "insufficient_funds", extra)
        end

        -- Step 7. THE call. `warningAcknowledged` is passed FALSE: it is a
        -- caller-asserted acknowledgement, and asserting it is suppressing the
        -- client's own warning — which this program never does.
        local token = ActionKit.armCall(BBB, prepared.taskUid, "PostAuction")
        -- Two returns, because a refusal the CLIENT states at the call site is a
        -- different fact from one it reports through `ADDON_ACTION_*`. The live
        -- legacy client states none — it answers nothing either way — which is
        -- exactly why the observation timeout is the third branch of the ladder and
        -- lives in the queue half rather than here.
        declinedWarningUntil = nil
        local called, answered, clientCode =
            pcall(surface.post, buyout, buyout, prepared.durationIndex,
                prepared.stackSize, prepared.numStacks, false)
        local verdict = ActionKit.refusalVerdict(BBB, token)
        -- `CancelSell` on every exit path, success or failure — but NOT `ClearCursor`
        -- yet: the drop-back below needs whatever is on the cursor, and clearing it
        -- first is what would drop a split portion into the void.
        guarded(_G.CancelSell)

        -- The client's warning: a FALSE answer nothing attributed, with its dialog
        -- raised, and taken down (takeDeadWarningDown).
        local warned = false
        if called and answered == false and not verdict then
            warned = takeDeadWarningDown()
        end

        if verdict or not called or answered == false then
            if verdict then latch(verdict) end
            local reason = verdict or "client_refused"
            local extras = {
                -- The client's own word for it, kept local: a diagnostic for the row,
                -- never a string on the wire.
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
            return commitResult(prepared, record, { call = "PostAuction" })
        end
        guarded(_G.ClearCursor)
        -- Called, and the client said nothing — which is what a legacy post looks
        -- like whether it worked or not. The outcome is the observation chain's.
        return commitResult(prepared, nil, {
            call = "PostAuction", buyoutCopper = buyout, minBidCopper = buyout,
            durationIndex = prepared.durationIndex, outcome = "unknown",
            stagedSplit = splitStranded,
        })
    end

    return steps.stageModern(prepared)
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
    if ActionKit.inCombat("open") then return "blocked_protection" end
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
    prepared.armToken = ActionKit.armCall(BBB, prepared.taskUid, nil)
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
--  THE QUEUE HALF
-- ════════════════════════════════════════════════════════════════════════════
--
-- Which row, at what price, when it may arm, and what happened afterwards. `lowest` is
-- the lowest competing unit buyout with the player's own listings excluded (otherwise
-- the price walks itself down), and a read that cannot support the arithmetic (a
-- page-capped sample, uncached owners) blocks the row rather than approximating. The
-- confirm path issues no query: a price older than the arming window disarms the row
-- and the click re-prices it. No timer invokes a post; the observation deadline only
-- decides what to record.

-- ── Queue tunables ──────────────────────────────────────────────────────────
--
-- Each is `X or default`, so a test can pin it and a second load keeps the first value.
-- A priced row keeps its reading for the visit and names its age: the arming window
-- (`AHPostRevalidateMaxAge`) is what keeps an old figure from posting.

-- How many rows one build prices ahead of the player; the rest price on focus.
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

-- How long after a post closed `failed` on the house's red error alone its own auctions,
-- arriving late, are still taken as its (errorTail): the error names no auction, and a
-- post the client queued answers after the window. Past it, the next auction of that
-- listing may be the player's own.
BBB.AH_POST_LATE_ANSWER_SECONDS = BBB.AH_POST_LATE_ANSWER_SECONDS or 60

-- How many unresolved attempts the SavedVariables log carries (§9.6). The bound is
-- what stops a player who never opens the auction house again from growing the
-- saved file without limit.
BBB.AH_ACTION_LOG_MAX = BBB.AH_ACTION_LOG_MAX or 200

-- How many task revisions the saved running totals carry (`ahActions.listed`). Every
-- revision the player posted against leaves one row, so without a bound the saved
-- file grows with every posting day; a row the resident plan still carries is never
-- the one dropped (pruneTallies).
BBB.AH_POST_LISTED_MAX = BBB.AH_POST_LISTED_MAX or 200

-- How long a live reading stands on Retail and WoW Forever before a press over it re-reads
-- (BBB:AHPostRevalidateMaxAge): the row names its age, so the figure is never unseen.
BBB.AH_POST_READING_MAX_AGE = BBB.AH_POST_READING_MAX_AGE or 300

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
    -- before and nobody else selling it — waits for the player to type one. So does one
    -- whose live listing stands over a max price that asks (AHPostUnitPrice).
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
-- confirms on its own fresh click, never a substitution. `low_price` is not a change:
-- a task list's price under what this client holds for the item (steps.checkValue).
BBB.AH_POST_DIFF_KINDS = { "shortfall", "price_moved", "cap_reduced", "low_price" }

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
            "a market scan is running; your searches wait for it")
    end,
    budget_spent = function()
        return label("AH_POST_DEFER_BUDGET_SPENT",
            "no searches left this visit; close and reopen the auction house")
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
            "No price for this item yet. Type the price you want.")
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

--- The sentence for an outcome the observation window closed on. `clientError` is the
--- house's own error code a failed post was refused with (`AHPostOutcome().clientError`).
function BBB:AHPostOutcomeText(outcome, clientError)
    if outcome == "confirmed" then
        return label("AH_POST_OUTCOME_CONFIRMED", "Listed")
    elseif outcome == "failed" then
        local failed = label("AH_POST_OUTCOME_FAILED",
            "the game refused the post; nothing was listed")
        -- Retail's self-found refusal in the client's own sentence, as its auction house says it.
        local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseError or nil
        local selfFound = type(enum) == "table" and tonumber(enum.SelfFound) or nil
        local own = rawget(_G, "ERR_PLAYER_IS_SELF_FOUND_CANNOT_USE_AUCTION_HOUSE")
        if selfFound ~= nil and tonumber(clientError) == selfFound
            and type(own) == "string" and own ~= "" then
            failed = own
        end
        -- Said only while the plain press is what posts: a guided row lists nothing itself.
        if steps.oneAPressNews and not (callable(self.ActionMechanism)
            and self:ActionMechanism("post") == "player-executes") then
            return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", failed,
                label("AH_POST_ONE_A_PRESS", "posting one at a time for the rest of this visit"))
        end
        return failed
    elseif outcome == "unknown" then
        -- "Price all items" is the re-read an unknown waits for (BBB:AuctioningBuild).
        return label("AH_POST_OUTCOME_UNKNOWN",
            "the post could not be confirmed; check My auctions, then press Price all items"
            .. " to carry on")
    end
    return nil
end

--- The sentence a difference is confirmed with. The reduced post is the DIFF's own
--- button, so its number is in its own sentence.
function BBB:AHPostDiffText(diff)
    if type(diff) ~= "table" then return nil end
    if diff.kind == "shortfall" and type(diff.kept) == "string" then
        -- The bags hold the whole post; a held leveling route needs some of it.
        return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", diff.kept,
            BBB.FormatLabel("AH_POST_DIFF_SHORTFALL", "post %d instead of %d", diff.now or 0,
                diff.was or 0))
    elseif diff.kind == "shortfall" then
        -- On the item paths every press lists one stack, so "post 8 instead of 24" read
        -- as a press cut to a third: the sentence says what the bags hold of what is left
        -- and what this press lists. A commodity lists all it can in one call, which
        -- the short form says exactly.
        if diff.commodity ~= true and tonumber(diff.have) ~= nil then
            return BBB.FormatLabel("AUC_DIFF_SHORT_BAGS",
                "your bags hold %d of the %d left to post; this press lists %d",
                tonumber(diff.have), tonumber(diff.left) or diff.was or 0, diff.now or 0)
        end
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
            "this task's posting limit allows %d more", diff.now or 0)
    elseif diff.kind == "low_price" then
        -- Both figures, a line each so neither folds, each named for whose it is: the
        -- task list's price, then the vendor's or the market value at its own age.
        local okNow, now = pcall(BBB.FormatMoneyIcons, BBB, diff.now or 0)
        local okWas, was = pcall(BBB.FormatMoneyIcons, BBB, diff.was or 0)
        now = (okNow and type(now) == "string") and now or ""
        was = (okWas and type(was) == "string") and was or ""
        local held
        if diff.basis == "market" then
            local okAge, age = pcall(self.PriceAgeText, self, diff.quote, "market", true)
            if not okAge or type(age) ~= "string" or age == "" then
                age = label("AUC_SOURCE_AGE_UNKNOWN", "age unknown")
            end
            held = BBB.FormatLabel("AH_POST_DIFF_MARKET_VALUE", "Market value %s · %s", was, age)
        else
            held = BBB.FormatLabel("AH_POST_DIFF_VENDOR_PAYS", "The vendor pays %s each", was)
        end
        return BBB.FormatLabel("AH_POST_DIFF_LOW_PRICE", "Your task list posts at %s each", now)
            .. "\n" .. held
    end
    return nil
end

-- The sentence for the one refusal AUC-D4 makes that the adapter's own table does
-- not name: an undercut against a read that cannot support it.
local function lowestUnknownText()
    return label("AH_POST_BLOCK_LOWEST_UNKNOWN",
        "the whole market could not be read; nothing was undercut")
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
            "this task list is newer than this addon; update the addon")
    end,
    revalidation_diff = function()
        return label("AH_POST_ROW_REVALIDATION_DIFF",
            "something changed; check the difference before posting")
    end,
    throttled = function()
        return label("AH_POST_ROW_THROTTLED",
            "the auction house is busy; try again in a moment")
    end,
    -- A press refused at the client's message gate (BBB:AHPostGateOpen): nothing sent,
    -- and the row never takes this as its state, so the sentence is the bar's.
    client_busy = function()
        return label("AH_POST_ROW_CLIENT_BUSY",
            "Nothing posted: the auction house is busy with another request."
            .. " Press again in a moment.")
    end,
    -- A press refused because a locked slot holds the stack (AHPostPrepare): Blizzard's own
    -- Sell slot, or another lock. Nothing sent and the row unmoved, like `client_busy`.
    sell_slot = steps.sellSlotText,
    slot_locked = steps.slotLockedText,
    player_locked = function() return label("ITEM_LOCK_REASON", "Locked") end,
    cap_exceeded = function()
        return label("AH_POST_ROW_TASK_LIMIT",
            "this task's posting limit for this item is already reached")
    end,
    -- A task-list row that has listed all its task asked for this visit (done).
    task_listed = function()
        return label("AH_POST_ROW_TASK_LISTED", "listed in full; nothing left to post")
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
-- A post whose window closed while the client's multisell for it was still counting
-- (settleAttempt's `unfinished`): its own events are followed to the end the client
-- names (observeTail), and the lane posts nothing meanwhile (multisellListing).
local multisellTail = nil
-- A post whose window closed `failed` on the red error alone (settleAttempt), watched
-- for AH_POST_LATE_ANSWER_SECONDS: an auction the owned list names as its own, or a read
-- showing it, reopens it as the attempt (steps.reopenLate), which books it once. Unlike
-- multisellTail it holds no press back; a new press ends it.
local errorTail = nil
-- This visit's posts whose auctions the stored owned read does not all show yet
-- (steps.shownOf). A later post of the same listing counts them as another post's
-- (unshownOf), because the read its press measures from cannot.
local unshownPosts = {}
-- What each plan task was SEEN to list, at one revision: `uid@revision` ->
-- `{ qty, completed, at }`, the running total its results report as progress
-- (settleAttempt). The saved store holds it (tallyRows); this table stands in only
-- where that store cannot be read, and a reload forgets it.
local listedTally = {}
-- The market the rows of one queue read keep their remembered terms under
-- (BBB:AHPostQueue), worked out once for the read rather than once per row; false
-- where there is none, nil outside a read.
local termsKeyHeld = nil
-- The unit prices this visit's owned read shows the player listing (steps.ownUnits), read
-- once for one queue read: false until first asked inside the read, nil outside one.
local ownUnitsHeld = nil

-- ── The arming window, DERIVED ──────────────────────────────────────────────

--- Record one observed search round trip, in seconds: the window is derived from what
--- this client's auction house costs, since a literal three-second window would make
--- the staleness disarm the normal path.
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
-- `max(floor, 4 x observed round trip)`. The floor is what a client cannot beat (a P1
-- pre-warm cannot re-fire inside the refresh minimum, and a request has the response
-- timeout to answer); on Retail and WoW Forever (BBB:AHPostRetailOrForever) it is the
-- reading's own standing time (BBB.AH_POST_READING_MAX_AGE), which the Post press also
-- takes as its freshness bound, aged on the same clock (rowFresh), so a press the bar drew
-- armed never meets this stop inside its click. The second half is this client's own
-- measured latency. Answers those seconds and the source word — `floor` or `observed` —
-- naming which half decided them.
function BBB:AHPostRevalidateMaxAge()
    local refresh = tonumber(BBB.AHC_REFRESH_MIN) or 3
    local timeout = tonumber(BBB.AHC_RESPONSE_TIMEOUT) or 8
    local floorSeconds = refresh + timeout
    local standing = tonumber(BBB.AH_POST_READING_MAX_AGE)
    if standing ~= nil and standing > floorSeconds and BBB:AHPostRetailOrForever() then
        floorSeconds = standing
    end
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
    -- Where IdentityRepair.lua loads, the known realm's key: nil while no realm is known,
    -- never the sentence placeholder GetRealmName answers then.
    if callable(self.KnownMarketKey) then
        local ok, market = pcall(self.KnownMarketKey, self)
        return ok and type(market) == "string" and market ~= "" and market or nil
    end
    local realm = callable(self.GetRealmName) and self:GetRealmName() or nil
    local faction = callable(self.GetFactionKey) and self:GetFactionKey() or nil
    if type(realm) ~= "string" or realm == "" then return nil end
    if type(faction) ~= "string" or faction == "" then return nil end
    return realm .. "-" .. faction
end

--- The market the player's remembered terms are kept per: a WoW Forever goblin house
--- the scan lanes key as its own market (`BBB:NeutralHouseKeyed`) is `<Realm>-Neutral`,
--- so its prices never shape the faction house's rows; anywhere else the market key.
function BBB:AHPostTermsMarketKey()
    local market = self:AHPostMarketKey()
    if market == nil or not callable(self.NeutralHouseKeyed) then return market end
    local ok, keyed = pcall(self.NeutralHouseKeyed, self)
    if not ok or keyed ~= true then return market end
    return (market:gsub("%-[^%-]*$", "")) .. "-Neutral"
end

-- Does a task's `realm_faction` scope name the market this character stands in? Three
-- readings are accepted, as the plan choke's gate 4 accepts them: the market key
-- (`<Realm>-<Faction>` on every flavor, as the site scopes tasks), the data key (which
-- drops the faction on a non-Classic client), and the realm as the client spells it
-- (`BBB:MatchesDisplayRealmScope`). Gate 4 reads the market key through
-- `BBB:GetMarketKey()`, which raises on a client that has not settled its identity; this
-- lane builds the same string in `AHPostMarketKey`, which answers nil instead.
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
--   * and then the adapter's own ceiling clamp, money grain and floor refusal;
--   * save on Retail and WoW Forever, where a lowest at or over the floor holds the
--     price at the floor wherever the house can post it there (steps.heldToFloor).
--
-- `action` is the normalized block (numbers, not wire leaves) and `snapshot` is
-- `{ state, lowest, scope }`. The word beside a nil price is a wire word,
-- `BBB.AH_SKIP_REASON_BELOW_MIN`, or `needs_price` where a bag row's ceiling asks
-- (AHPostUnitPrice).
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
    elseif snapshot.own == true then
        -- The lowest is the player's own listing (steps.passBait): matched as it stands.
        candidate = steps.ownMatch(self, lowest)
    else
        candidate = lowest - undercut
        -- One copper is the floor of the money system itself; the operation's own
        -- floor decides below.
        if candidate < 1 then candidate = 1 end
    end
    local price, why = self:AHPostUnitPrice(action, candidate)
    if why == BBB.AH_SKIP_REASON_BELOW_MIN and lowest ~= nil and self:AHPostRetailOrForever() then
        local held = steps.heldToFloor(self, action, lowest)
        if held ~= nil then return held end
    end
    return price, why
end

-- The price that matches the player's own listing at `lowest`: that price, or the first one
-- the house takes over it where it is off the house's grain, so the grain never makes a
-- post an undercut of the player's own stock.
function steps.ownMatch(self, lowest)
    local grain = self:AHPostPriceGrain()
    if grain > 1 then return math.ceil(lowest / grain) * grain end
    return lowest
end

-- Where the undercut or the house's grain took a price under the floor while the lowest
-- listing stands at or over it, the price is the first one the house takes at or over the
-- floor, never over that listing or the ceiling; nil where no such price exists, which
-- leaves the skip standing. Retail and WoW Forever (BBB:AHPostPrice).
function steps.heldToFloor(self, action, lowest)
    local floor = action.minUnitCopper
    if type(floor) ~= "number" or lowest < floor then return nil end
    local grain = self:AHPostPriceGrain()
    local held = (grain > 1) and math.ceil(floor / grain) * grain or floor
    local ceiling = action.maxUnitCopper
    if held > lowest or (type(ceiling) == "number" and held > ceiling) then return nil end
    return (self:AHPostUnitPrice(action, held))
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

-- Retire one pending row by its ordinal.
local function retirePending(self, ordinal)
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

-- One receipt about a plan task, stamped with the plan's own revision; a row the bags
-- made writes none, and no `family` is passed (ActionKit.taskReceipt). An attempt's
-- outcome passes the stamps its press was made under as the trailing argument.
local receipt = ActionKit.taskReceipt

-- ── The rows ────────────────────────────────────────────────────────────────

-- Forward-declared because they are defined beside the reservation ledger they
-- act on, below the reads that call them: a `local function` referenced from a
-- function defined EARLIER in the file resolves to a nil global instead, which is
-- silent until the first call.
local setState, settleRow, stopWithDiff
-- The local source's own three, defined with it further down (THE LOCAL SOURCE).
local estimateFor, termsKeyOf, ensureSynced, applySnapshot, referenceKeyOf, commodityOf

-- The prefix of a row the player's bags made rather than a plan task.
local LOCAL_UID_PREFIX = "local:"

local function isLocalUid(uid)
    return type(uid) == "string" and uid:sub(1, #LOCAL_UID_PREFIX) == LOCAL_UID_PREFIX
end

-- What a plan row's task has the lane list in all: its stack times its stack count, and
-- never more than the task's qty, which the wire ties to neither.
local function planTotal(row)
    local total = (positiveInt(row.stackSize) or 0) * (positiveInt(row.numStacks) or 1)
    local asked = type(row.action) == "table" and positiveInt(row.action.qty) or nil
    if asked ~= nil and asked < total then total = asked end
    return total
end

-- How many units the row still means to post: a plan row's total (planTotal) less what it
-- has already listed this visit. A bag row is re-derived from the bags after every post,
-- so its shape is already what is left.
local function leftQuantity(row)
    local left
    if isLocalUid(row.taskUid) then
        left = (positiveInt(row.stackSize) or 0) * (positiveInt(row.numStacks) or 1)
    else
        left = planTotal(row) - (tonumber(row.posted) or 0)
    end
    if left < 0 then left = 0 end
    return left
end

-- How many of `total` units in the bags a row may list: a task-list row leaves the units
-- its operation keeps (`keepQty`) where they are; a bag row is sized from the bags as
-- they stand.
local function postableUnits(row, total)
    local units = tonumber(total) or 0
    if not isLocalUid(row.taskUid) and type(row.action) == "table" then
        units = units - (tonumber(row.action.keepQty) or 0)
    end
    if units < 0 then units = 0 end
    return units
end

-- The refusal word a press listing `quantity` of this row meets because it would need
-- units in a locked slot (`sell_slot` or `slot_locked`, steps.lockedRefusal), or nil.
function steps.lockStop(row, quantity)
    if not steps.skipsLocked() then return nil end
    local ok, anchor = pcall(anchorSlot, row.itemId, row.variant, nil, isLocalUid(row.taskUid))
    if not ok or type(anchor) ~= "table" or (anchor.lockedUnits or 0) <= 0 then return nil end
    -- A post the client holds for its second press replays its own location, so that very
    -- slot, read live, decides: free units elsewhere are not what the replay lists.
    local tuple = row.awaitingConfirmation and row.pendingPost or nil
    local location = type(tuple) == "table" and tuple[1] or nil
    if type(location) == "table" then
        local bag, slot = location.bagID, location.slotIndex
        if callable(location.GetBagAndSlot) then
            local read, readBag, readSlot = pcall(location.GetBagAndSlot, location)
            if read then bag, slot = readBag, readSlot end
        end
        if type(bag) == "number" and type(slot) == "number" then
            local api = BBB.Containers.readApi()
            local cell = api and BBB.Containers.readSlot(api, bag, slot) or nil
            if steps.slotLocked(bag, slot, cell) then
                return (steps.lockedRefusal({
                    sellHeld = steps.sellFrameSlots()[bag .. ":" .. slot] == true }))
            end
        end
    end
    if postableUnits(row, anchor.total - anchor.lockedUnits) >= (tonumber(quantity) or 1) then
        return nil
    end
    return (steps.lockedRefusal(anchor))
end

-- Whether a press of this row is still being listed or answered (Retail and WoW Forever): a
-- press of several's open attempt, or the run the lane follows past the attempt's window; or a
-- second press the game may still refuse a frame later (steps.awaitConfirmRefusal).
function steps.runHolds(row)
    local run = multisellTail
    if attempt ~= nil and not attempt.done then
        if attempt.confirmWait and attempt.taskUid == row.taskUid then return true end
        run = attempt
    end
    return run ~= nil and run.several == true and run.taskUid == row.taskUid
end

-- The units of a run of this task the lane follows from an earlier visit (steps.carry) that the
-- task's saved total does not hold yet: on their way until a read settles the run.
function steps.awayUnits(taskUid, revision)
    local units = 0
    local function add(run)
        if run == nil or run.taskUid ~= taskUid or run.taskRevision ~= revision then return end
        local believed = tonumber(run.believed) or tonumber(run.listings) or 1
        units = units + math.max(0, believed * (tonumber(run.listingQty) or 1)
            - (tonumber(run.tallied) or 0))
    end
    add(steps.awayRun)
    for _, run in ipairs(steps.unsettledRuns or {}) do add(run) end
    return units
end

-- A run a read could not settle: its units not shown stay counted toward its task for the session,
-- so the task's row never offers them again.
function steps.keepCounted(row)
    steps.unsettledRuns = steps.unsettledRuns or {}
    steps.unsettledRuns[#steps.unsettledRuns + 1] = row
end

-- Whether a task row has nothing left past a run of it the lane follows from an earlier visit:
-- it waits for the read that settles that run.
function steps.awayHolds(row)
    local run = steps.awayRun
    return run ~= nil and run.taskUid == row.taskUid
        and not isLocalUid(row.taskUid) and leftQuantity(row) <= 0
end

--- The clause said once a session after a run went quiet made it one a press (steps.quietRun):
--- on the first row of single items that would have listed several, until that row's press.
function BBB:AHPostOneAPressNote(taskUid)
    if not steps.quietNews or BBB.AH_POST_SEVERAL_ENABLED ~= true then return nil end
    local row = rowsByUid[taskUid]
    if row == nil or row.commodity ~= false or positiveInt(row.stackSize) ~= 1
        or leftQuantity(row) <= 1 then
        return nil
    end
    steps.quietNewsUid = steps.quietNewsUid or taskUid
    if steps.quietNewsUid ~= taskUid then return nil end
    return label("AH_POST_ONE_A_PRESS", "posting one at a time for the rest of this visit")
end

-- Whether a task-list row has listed everything its task asked for this visit. Such a
-- row is DONE (setState): no reading, focus, gate or press makes it postable again,
-- because anything it listed now would be units the task never asked for. A press of
-- several counts what it asked for as on its way, but the row is listed in full only once
-- the client's run has ended, so a run that stops short leaves the rest at its price.
local function listedInFull(row)
    return not isLocalUid(row.taskUid) and (tonumber(row.posted) or 0) > 0
        and leftQuantity(row) <= 0 and not steps.runHolds(row)
end

-- What the client itself bounds a press of several to (Retail and WoW Forever), or nil: its
-- own count of the item where GetAvailablePostCount answers a plain positive number, and
-- what the purse covers at the deposit of one auction. Read once a frame per row and purse
-- unless `live` (the press's own read); the bags or the terms moving drop the memo.
function steps.clientBound(self, row, live)
    local now = frameClock()
    local memo = steps.boundMemo
    local purse = select(2, guarded(_G.GetMoney))
    if not live and memo ~= nil and now ~= nil and memo.at == now and memo.purse == purse
        and memo[row] ~= nil then
        return memo[row] or nil
    end
    local bound = nil
    local ok, anchor = pcall(anchorSlot, row.itemId, row.variant, nil, isLocalUid(row.taskUid))
    local location = ok and type(anchor) == "table" and itemLocationFor(anchor.bag, anchor.slot)
        or nil
    -- No more than the carried copies whose link is the anchor slot's and that the anchor could
    -- itself be: the game's multisell lists copies of the item it was handed.
    local api = location ~= nil and BBB.Containers.readApi() or nil
    local first = api and BBB.Containers.readSlot(api, anchor.bag, anchor.slot) or nil
    if first ~= nil and type(first.link) == "string" then
        local same = 0
        for _, bag in ipairs(BBB.Containers.carriedBags()) do
            for slot = 1, tonumber(api.slots(bag)) or 0 do
                local held = BBB.Containers.readSlot(api, bag, slot)
                if held ~= nil and held.itemId == first.itemId and held.link == first.link
                    and held.bound ~= true
                    and not (steps.skipsLocked() and steps.slotLocked(bag, slot, held)) then
                    same = same + (tonumber(held.count) or 0)
                end
            end
        end
        if same > 0 then bound = same end
    end
    local ns = modernNamespace()
    if location ~= nil and ns ~= nil then
        local read, count = guarded(ns.GetAvailablePostCount, location)
        count = read and positiveInt(tonumber(BBB.PlainValue(count))) or nil
        if count ~= nil and (bound == nil or count < bound) then bound = count end
        local code = type(row.action) == "table" and row.action.durationCode or row.durationCode
        local index = self:AHPostDuration(code)
        local one = index and self:AHPostDeposit({ durationIndex = index, item = location,
            itemId = row.itemId, quantity = 1, commodity = false }) or nil
        local paid, money = guarded(_G.GetMoney)
        if one ~= nil and one > 0 and paid and type(money) == "number" then
            local covered = math.floor(money / one)
            if bound == nil or covered < bound then bound = covered end
        end
    end
    if now ~= nil then
        if memo == nil or memo.at ~= now or memo.purse ~= purse then
            memo = { at = now, purse = purse }
            steps.boundMemo = memo
        end
        memo[row] = bound or false
    end
    return bound
end

-- How many a press of several lists: what the row has left (`left`) and holds, no more than
-- its cap leaves, nor than the client's own bound (steps.clientBound), and never under one
-- while anything is left, where a press of one meets the refusal it always did. The game picks
-- the copies one call lists, so while any carried copy is locked (ItemLock.lua) it is the one
-- the handle names.
function steps.severalCount(self, row, left, live, have)
    if left < 1 then return left end
    if BBB.Containers.playerHeldKey(row.itemId) then return 1 end
    local n = left
    have = tonumber(have or row.have)
    if have ~= nil and have < n then n = have end
    if type(row.action) == "table" and row.action.postCapQty ~= nil
        and type(row.capRemaining) == "number" and row.capRemaining < n then
        n = row.capRemaining
    end
    if n > 1 then
        local bound = steps.clientBound(self, row, live)
        if bound ~= nil and bound < n then n = bound end
    end
    return math.max(1, n)
end

-- How many units one press on this row lists: one stack on the item paths (AUC-D5),
-- every single item a row of them wants on Retail and WoW Forever's modern house
-- (steps.severalCount), the collapsed whole on a commodity (AUC-D9) — the client's own
-- reading, where the row has taken one — and NEVER more than the row has left: the last
-- stack of a task that listed part of itself on a reduced post is the part still owed, and
-- a commodity lists its remainder in one. `steps.checkBags` caps the press `AHPostConfirm`
-- prepares to this same figure, so the bar, the deposit read and the post say one number.
-- On the legacy house a task-list row's stack is also held to what one bag slot can stage
-- (`row.stackLimit`, legacyStackLimit), which `steps.checkBags` applies the same way.
local function pressQuantity(row)
    local left = leftQuantity(row)
    if row.commodity == true then return left end
    if steps.several(row) then return steps.severalCount(BBB, row, left) end
    local size = positiveInt(row.stackSize) or 0
    local limit = positiveInt(row.stackLimit)
    if limit and size > limit then size = limit end
    if size > left then size = left end
    return size
end

--- Whether the next press on a row would meet a locked slot, and the refusal word it would
--- meet (`sell_slot` or `slot_locked`), or nil once the lock has cleared: what a surface
--- holding that press back waits on.
function BBB:AHPostStackHeld(taskUid)
    local row = rowsByUid[taskUid]
    if not row then return nil end
    return steps.lockStop(row, math.max(1, pressQuantity(row)))
end

-- Whether the next press on a row would list more than one unit, or a commodity, while a
-- carried stack of its item is one the player locked (steps.otherStackText). `anchor`, where
-- given, lets a row whose commodity status is not known yet ask the house about it.
function steps.heldStop(self, row, anchor)
    if not BBB.Containers.playerHeldKey(row.itemId) then return false end
    if row.commodity == true or pressQuantity(row) > 1 then return true end
    if row.commodity == false or anchor == nil or type(row.action) ~= "table"
        or self:AHPostGeneration() ~= "modern" then
        return false
    end
    local ok, status = pcall(self.AHPostCommodityStatus, self, row.action.itemKey,
        itemLocationFor(anchor.bag, anchor.slot))
    return ok and status == "commodity"
end

-- The shape one press on a task-list row's ITEM path posts, as `stackSize, numStacks`:
-- the task's own stack no larger than what the row still owes (`wanted`) nor than one
-- bag slot stages (`limit`, legacy only), and as many such stacks as fit what it owes.
-- One stack of that shape is what a press lists (AUC-D5); all of them under multisell.
-- `steps.checkBags` posts this shape and `rowGates` measures the cap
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
-- task's. With the client's own warning text where it gave one, because its dialog
-- was taken down (steps.stageModern). Nil where the row holds no such post.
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
    return { quantity = quantity, unitCopper = money, totalCopper = money * quantity,
        warningText = row.heldWarning }
end

-- A reading's age in whole seconds on the lane's own clock, or nil where either
-- instant is unreadable.
local function ageOf(at)
    local now = frameClock()
    if now == nil or type(at) ~= "number" or now < at then return nil end
    return math.floor(now - at)
end

--- A row model's reading stamp (`ladderAt`) as its age now, in whole seconds, or nil.
function BBB:AHPostReadingAge(at)
    return ageOf(at)
end

-- A row waiting for a search nobody has run yet, or one the sweep or the spent budget
-- held, that the price quote prices: in this lane's visit (`steps.visitOpen`, from
-- BBB:OnAHPostShow to BBB:AHPostVisitClosed), with no live reading, its estimate measured
-- off the quote's min buyout or market value, which name their source and age. Answers
-- that estimate (`estimate` is the caller's own read, `false` for none). The quote prices
-- what the row shows and never what it posts: the press checks it live first
-- (steps.checkFreshness).
steps.QUOTE_WAITS = { not_priced = true, scan_running = true, budget_spent = true }
steps.QUOTE_BASES = { buyout = true, market = true, ceiling = true, floor = true }

-- Whether a row names a version of its item: a bag row's version (variantOf), a task's
-- suffix or its variant block. The quote is the item's, read by its id alone (the cheapest
-- listing of any version), so it is never such a row's own figure (steps.rowQuote).
function steps.versioned(row)
    if row.variant ~= nil then return true end
    local block = type(row.action) == "table" and row.action.variantBlock or nil
    return block ~= nil and callable(BBB.AHSearchVariantNamed)
        and BBB:AHSearchVariantNamed(block) == true
end

-- One item's price quote as this lane reads it (`variant`: ItemPriceQuote's), contained:
-- nil for no open source, and nil on a raise. Another player's scan prices what the
-- player reads and never a post, so the quote is the one with it left out
-- (BBB:OwnItemPriceQuote). A figure the delivered row's own verdict leaves unsupported is
-- left out of a copy, as BBB:ItemUnitValue leaves it out of a value.
function steps.quoteFor(self, itemId, variant)
    if not callable(self.OwnItemPriceQuote) then return nil end
    local ok, quote = pcall(self.OwnItemPriceQuote, self, itemId, variant)
    if not ok or type(quote) ~= "table" then return nil end
    if not (quote.buyoutUnsupported or quote.marketUnsupported) then return quote end
    local own = {}
    for key, value in pairs(quote) do own[key] = value end
    if own.marketUnsupported then
        own.market, own.marketSource, own.marketAsOf = nil, nil, nil
    end
    if own.buyoutUnsupported and own.buyout ~= nil then
        own.buyout, own.fromScan = nil, false
        own.source, own.asOf = own.marketSource, own.marketAsOf
    end
    return own
end

-- The price variant a bag slot's link names for `itemId` (Containers.PriceVariantOf),
-- or nil.
function steps.priceVariantOf(itemId, link)
    local read = BBB.Containers and BBB.Containers.PriceVariantOf
    if not callable(read) then return nil end
    local ok, variant, linkId = pcall(read, link)
    if ok and linkId == itemId then return variant end
    return nil
end

-- The quote a row's figures may be measured off: none for a version of its item, save a
-- bag row's own price variant where the delivery holds that variant's row exactly, or where
-- the player's own scan read it and it is not one seller's price (BBB:QuoteOfOneSeller): that
-- one is the player's to look at, as where nothing prices the version.
function steps.rowQuote(self, row)
    if not steps.versioned(row) then return steps.quoteFor(self, row.itemId) end
    if row.priceVariant == nil then return nil end
    local quote = steps.quoteFor(self, row.itemId, row.priceVariant)
    if quote and quote.variantExact == true and not self:QuoteOfOneSeller(quote) then
        return quote
    end
    return nil
end

-- Whether the open house is a WoW Forever goblin house, a market of its own that the
-- delivered figures, which are the player's faction house's, do not describe.
function steps.goblinHouse(self)
    if not callable(self.IsNeutralAuctionHouse) then return false end
    local ok, neutral = pcall(self.IsNeutralAuctionHouse, self)
    if not ok or neutral ~= true then return false end
    local read, version = pcall(self.GetGameVersion, self)
    return read and version == "forever"
end

-- Whether the client is WoW Forever.
function steps.foreverClient(self)
    if not callable(self.GetGameVersion) then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

-- Whether the client is Retail or WoW Forever.
function steps.retailOrForever(self)
    if not callable(self.GetGameVersion) then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

-- The two clients the bag rows' newer rules reach: Retail and WoW Forever.
function steps.modernRules(self)
    return steps.retailOrForever(self)
end

-- Whether the min price is also held to a share of the held min buyout: on those clients,
-- save at a goblin house, whose listings the held min buyout (the faction house's) does
-- not describe. Elsewhere it is the share of the item's value alone.
function steps.buyoutFloor(self)
    return steps.modernRules(self) and not steps.goblinHouse(self)
end

-- The quote a row's sold per day cell is drawn from (BBB:SoldPerDayCell words it; nothing
-- else reads it): the row's own (steps.rowQuote), on Retail and WoW Forever, and none at a
-- goblin house, whose listings the delivered figures do not describe. nil where nothing was
-- read, false where the read found none.
function steps.salesQuoteFor(self, row)
    if not steps.retailOrForever(self) or steps.goblinHouse(self) then return nil end
    return steps.rowQuote(self, row) or false
end

function steps.quoted(self, row, estimate)
    if not steps.visitOpen or row.state ~= "deferred" or not steps.QUOTE_WAITS[row.reason]
        or row.live ~= nil or (steps.versioned(row) and steps.rowQuote(self, row) == nil)
        or steps.goblinHouse(self) or steps.awayHolds(row) then
        return nil
    end
    if estimate == nil then estimate = estimateFor(self, row) end
    if type(estimate) ~= "table" then return nil end
    -- A price the player typed over an item the quote prices keeps the row ready.
    if estimate.basis == "fixed" then
        local quote = steps.rowQuote(self, row)
        if not quote or not (quote.buyout or quote.market) then return nil end
        return estimate
    end
    if not steps.QUOTE_BASES[estimate.basis] then return nil end
    -- The delivered min buyout may be the player's own listing, which the live reading
    -- leaves out.
    local quote = estimate.quote
    if estimate.basis == "buyout" and type(quote) == "table"
        and steps.ownListedAt(self, row.itemId, quote.buyout) then
        return nil
    end
    return estimate
end

-- Whether a waiting bag row's estimate is the player's own listing: the min buyout, with
-- nothing undercut, at the unit price this visit's owned read shows them listing at, which
-- readies nothing (steps.quoted). Retail and WoW Forever.
function steps.ownEstimate(self, row, estimate)
    if not steps.visitOpen or row.state ~= "deferred" or not isLocalUid(row.taskUid)
        or type(estimate) ~= "table" or estimate.basis ~= "buyout"
        or tonumber(estimate.undercutCopper) ~= 0 or not steps.retailOrForever(self) then
        return false
    end
    local quote = estimate.quote
    return type(quote) == "table" and steps.ownListedAt(self, row.itemId, quote.buyout)
end

local function rowModel(row)
    local read = steps.salesQuoteFor(BBB, row)
    local model = {
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        itemId = row.itemId or row.displayItemId,
        itemName = row.itemName,
        variant = row.variant,
        link = row.link,
        title = row.title,
        state = row.state,
        reason = row.reason,
        neutralHouse = row.neutralHouse,
        splitStranded = row.splitStranded,
        sentence = row.sentence,
        -- A needs-price wait whose reading could not be taken, not one nothing prices.
        unread = row.unread,
        searchReason = row.searchReason,
        -- A deposit refusal's two figures, which its sentence names.
        funds = row.funds and { needed = row.funds.needed, have = row.funds.have } or nil,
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
        -- A reading another search of the item has overtaken (BBB:OnAHResultClaimed).
        crossed = row.crossed or nil,
        termsKey = termsKeyOf(row),
        -- A task-list row's block as it was minted (steps.shapeOf): a press hands it back,
        -- and the confirm stops one armed over a task that has changed since.
        shapeKey = row.shape,
        fixedCopper = row.fixedCopper,
        -- What the row would post at by the price sources and the player's own
        -- figures, re-read at every call so it goes with the price window (see
        -- estimateFor). Display only: the posted price is always the live one.
        estimate = estimateFor(BBB, row, read),
        -- For the sold per day cell alone (steps.salesQuoteFor).
        salesQuote = read or nil,
        -- The reading's price levels, the bait it passed and when it was read on the lane's
        -- clock (BBB:AHPostReadingAge), for the steps a post price is picked from
        -- (UI/PostSteps.lua). Read only.
        ladder = row.snap and row.snap.ladder or nil,
        ladderBait = row.snap and row.snap.bait or nil,
        ladderAt = row.snap and row.snap.at or nil,
        -- What a version nothing prices is measured against, for its line.
        beside = isLocalUid(row.taskUid) and steps.beside(BBB, row) or nil,
    }
    -- The least a step of that reading is offered at for one press.
    if model.ladder ~= nil and isLocalUid(row.taskUid) then
        model.matchFloor = steps.matchFloor(BBB, row, read or steps.rowQuote(BBB, row))
    end
    if type(row.diff) == "table" then
        local diff = {}
        for key, value in pairs(row.diff) do diff[key] = value end
        model.diff = diff
    end
    -- Every row carries its own live figure: the auction house's own answer for an item
    -- this list is already about, naming its source and age, which is not a market
    -- browse (§4.2).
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
        -- A bag row held to its max price: what that max price was measured off, or that
        -- the vendor floor raised it, so the figure is the vendor's price (steps.vendorHeld).
        -- One held up to a min price the vendor's price set: that the figure is that price.
        if live.basis == "ceiling" and isLocalUid(row.taskUid) then
            if steps.vendorRaised(row.action) then
                live.vendorHeld = steps.vendorHeld(BBB)
            else
                live.maxFrom = steps.referenceOf(BBB, row)
            end
        elseif live.basis == "floor" and isLocalUid(row.taskUid) then
            live.vendorHeld = steps.vendorSetMin(BBB, row.action)
        end
        if type(row.action) == "table" and row.action.followedCopper ~= nil then
            live.fallen = steps.farFallen(row.action.followedCopper, live.unitCopper,
                read or steps.rowQuote(BBB, row))
        end
        model.live = live
        -- A task list's price under what this client holds for the item, in the stop's own
        -- shape (steps.checkValue), so a house where the player posts by hand says it first.
        local under = not isLocalUid(row.taskUid) and positiveInt(live.unitCopper)
            and steps.standsUnder(BBB, row, live.unitCopper) or nil
        if under ~= nil then
            model.low = { kind = "low_price", basis = under.basis, was = under.copper,
                now = live.unitCopper, quote = under.quote }
        end
        -- A latched shortfall offers a different post from the priced one, and its
        -- acceptance lists THAT post: its own total rides with the difference, so the
        -- bar never shows the total of the post the difference replaced.
        local diff = model.diff
        if diff ~= nil and diff.kind == "shortfall" and positiveInt(diff.now)
            and positiveInt(live.unitCopper) then
            diff.totalCopper = live.unitCopper * diff.now
        end
    end
    -- A row nothing prices, or one whose max price asks, over a reading that found a
    -- competing listing: the price that listing less the undercut would be, OFFERED for
    -- the player to take or replace (the row posts nothing until they do).
    if type(row.suggest) == "table" and positiveInt(row.suggest.unitCopper) then
        if row.suggest.seenAt == nil then
            model.suggest = {
                unitCopper = row.suggest.unitCopper,
                lowestCopper = row.suggest.lowestCopper,
                ageSeconds = ageOf(row.suggest.at),
                bait = row.suggest.bait,
                undercutCopper = row.suggest.undercutCopper,
                own = row.suggest.own,
            }
        else
            -- A last-seen offer is a delivered figure: read again at each model, behind the
            -- delivery's own read-time chokes, and drawn only with the sighting's age.
            local offer = steps.lastSeenOffer(BBB, row)
            local now = offer and callable(BBB.ServerNow) and BBB:ServerNow() or nil
            if type(now) == "number" and now == now and now >= offer.seenAt then
                model.suggest = { unitCopper = offer.unitCopper, seenCopper = offer.seenCopper,
                    ageSeconds = math.floor(now - offer.seenAt), ownScan = offer.ownScan }
            end
        end
    end
    -- A row asking over its max price: the listing its reading found, that max price and
    -- what it was measured off, so a surface can say why the row asks.
    if type(row.overMax) == "table" then
        model.asks = {
            lowestCopper = row.overMax.lowestCopper,
            maxCopper = row.overMax.maxCopper,
            ageSeconds = ageOf(row.overMax.at),
            bait = row.overMax.bait,
            own = row.overMax.own,
            maxFrom = steps.referenceOf(BBB, row),
        }
    end
    -- A bag row skipped under the player's lowest price: the reading's lowest and
    -- that floor, for the sentence that says so, and the max price only where a
    -- whole-silver floor stands over it.
    if type(row.skipFigures) == "table" then
        model.skip = { lowestCopper = row.skipFigures.lowestCopper,
            minCopper = row.skipFigures.minCopper, maxCopper = row.skipFigures.maxCopper,
            vendorCopper = row.skipFigures.vendorCopper,
            vendorSilver = row.skipFigures.vendorSilver,
            nextCopper = row.skipFigures.nextCopper, offerCopper = row.skipFigures.offerCopper }
        -- The share of the min buyout the min price is, on Retail and WoW Forever.
        if steps.retailOrForever(BBB) then model.skip.minPercent = row.skipFigures.minPercent end
        -- How old the reading behind the lowest listing is, on Retail and WoW Forever.
        if steps.retailOrForever(BBB) then model.skip.ageSeconds = ageOf(row.skipFigures.at) end
    end
    -- The held post is the in-flight action itself.
    model.pending = heldFigures(row)
    -- Ready off the price quote until a live reading replaces it, saying what its live
    -- check waits on where the sweep or the spent budget holds it.
    if steps.quoted(BBB, row, model.estimate or false) then
        model.state, model.reason, model.sentence = "ready", nil, nil
        model.quoted = true
        if row.reason ~= "not_priced" then model.waits = row.reason end
    else
        model.held = steps.heldUnderMin(BBB, row)
        if steps.ownEstimate(BBB, row, model.estimate) then model.estimate.own = true end
    end
    -- A vendor pays more than posting it brings, and it is worth more still worn or broken down.
    local vendor = (model.skip or model.held or {}).vendorCopper
    if vendor ~= nil and isLocalUid(row.taskUid) then
        model.betterKept = steps.betterKept(BBB, row, vendor) or nil
    end
    -- A press this row would refuse for a stack the player locked is never offered.
    if model.state ~= "blocked" and model.state ~= "done" and steps.heldStop(BBB, row) then
        model.state, model.reason = "blocked", "player_locked"
        model.sentence = steps.otherStackText()
        model.quoted, model.waits, model.held, model.live = nil, nil, nil, nil
    end
    return model
end

--- The queue — the plan's rows in the plan's own order, then the rows the bags made,
--- most valuable first — as fresh per-call row models; a row the item lock hides is on
--- none (steps.lockHides).
function BBB:AHPostQueue()
    -- Nothing inside one read moves which market the rows' terms are kept under, so the
    -- read works it out once; the hold ends with the read, even one that raised.
    termsKeyHeld = self:AHPostTermsMarketKey() or false
    ownUnitsHeld = false
    local ok, out = pcall(function()
        ensureSynced(self)
        local rows = {}
        for _, row in ipairs(queue) do
            if not steps.lockedOut(row) then
                settleRow(self, row)
                rows[#rows + 1] = rowModel(row)
            end
        end
        return rows
    end)
    termsKeyHeld, ownUnitsHeld = nil, nil
    if not ok then error(out, 0) end
    return out
end

--- One row by its task uid, as a fresh model; nil for one the item lock hides.
function BBB:AHPostRow(taskUid)
    ensureSynced(self)
    local row = rowsByUid[taskUid]
    if not row or steps.lockedOut(row) then return nil end
    settleRow(self, row)
    return rowModel(row)
end

--- A search answer the coordinator claimed for `itemKey` (AHCoordinator.lua `finish`; Retail and
--- WoW Forever): where another lane asked (`family`: the cancel scan, Shopping, Watch), a row of
--- that item and version holding a reading of its own is crossed, so its press reads again
--- before it posts (rowFresh). Nothing of the other lane's answer is read.
function BBB:OnAHResultClaimed(itemKey, family)
    if family == "post" or not self:AHPostRetailOrForever() or type(itemKey) ~= "table" then
        return
    end
    local id = tonumber(itemKey.itemID)
    if id == nil then return end
    local level, suffix = tonumber(itemKey.itemLevel) or 0, tonumber(itemKey.itemSuffix) or 0
    for _, row in ipairs(queue) do
        if row.itemId == id and row.snap ~= nil and not row.pricing then
            local key = row.houseKey
            local same = (level == 0 and suffix == 0) or (type(key) == "table"
                and level == (tonumber(key.itemLevel) or 0)
                and suffix == (tonumber(key.itemSuffix) or 0))
            if same then row.crossed = true end
        end
    end
end

--- The version the bag row `taskUid` posts, as a record a read of the player's auctions can
--- be matched against once the row itself is gone (BBB:AHPostListsVersion): its item, and the
--- level and suffix of the house's own key for the row's stack, else of the version its link
--- names (a plain item: level and suffix nought). Nil for no such row.
function BBB:AHPostVersionOf(taskUid)
    local row = rowsByUid[taskUid]
    if type(row) ~= "table" or type(row.itemId) ~= "number" then return nil end
    local out = { itemId = row.itemId }
    local key, variant = row.houseKey, row.variant
    if type(key) == "table" then
        out.level, out.suffix = tonumber(key.itemLevel) or 0, tonumber(key.itemSuffix) or 0
    elseif variant == nil then
        out.level, out.suffix = 0, 0
    elseif type(variant) == "number" then
        out.suffix = variant
    else
        local wantLevel, wantSuffix = tostring(variant):match("^(%-?%d+)/(%-?%d+)$")
        out.level, out.suffix = tonumber(wantLevel), tonumber(wantSuffix)
        if out.level == nil or out.suffix == nil then return nil end
    end
    return out
end

--- Whether a row of the player's own auctions (BBB:AHOwnedSnapshot's) lists `version`
--- (BBB:AHPostVersionOf's record).
function BBB:AHPostListsVersion(version, owned)
    if type(version) ~= "table" or type(owned) ~= "table" or owned.itemId ~= version.itemId then
        return false
    end
    local level, suffix = tonumber(owned.itemLevel) or 0, tonumber(owned.itemSuffix) or 0
    if version.level ~= nil and level ~= version.level then return false end
    return suffix == version.suffix
end

-- The reservation ledger, as a fresh copy: session-only, never SavedVariables.
BBB._seams.AHPostReservations = function()
    local out = {}
    for key, units in pairs(reservations) do out[key] = units end
    return out
end

-- The clock the confirm kit and the surface age a press on (GetTime), or nil: a reading
-- stamped on it (`snap.on`, `live.readOn`) is judged by the lane and the press alike.
function steps.kitClock()
    if not callable(_G.GetTime) then return nil end
    local ok, value = pcall(_G.GetTime)
    if ok and type(value) == "number" then return value end
    return nil
end

-- Is this row's figure young enough to ARM? Event-driven first (a claimed search
-- result for this item crossing the row since its snapshot) and clock-driven
-- second, against the DERIVED window rather than a literal.
local function rowFresh(self, row)
    if row.state ~= "ready" then return false end
    -- A price the player typed is priced against no listing (snapshotPrice) and its
    -- deposit is read live at prepare: on Retail and WoW Forever no reading ages it.
    local current = BBB:AHPostRetailOrForever()
    if isLocalUid(row.taskUid) and type(row.action) == "table" and row.action.fixed
        and current then
        return true
    end
    if row.crossed then return false end
    local on, kit = type(row.live) == "table" and row.live.readOn or nil, steps.kitClock()
    if current and on ~= nil and kit ~= nil then
        return (kit - on) <= self:AHPostRevalidateMaxAge()
    end
    local now, at = frameClock(), row.pricedAt
    if now == nil or at == nil then return true end
    return (now - at) <= self:AHPostRevalidateMaxAge()
end

-- Whether a row stands on a reading of its own (priced, aged out, skipped under the
-- player's floor, or asking for a price over it): on Retail and WoW Forever a re-read that
-- reads nothing, or is cut short, leaves such a row as it stood (priceRow, searchRow).
function steps.standing(row)
    -- A typed price priced with no reading (steps.priceTyped) stands as a reading does.
    if row.snap == nil then
        return row.state == "ready" and isLocalUid(row.taskUid) and type(row.action) == "table"
            and row.action.fixed == true
    end
    return row.state == "ready" or row.state == "armed_stale" or row.state == "skipped"
        or (row.state == "deferred" and row.reason == "needs_price")
end

-- Whether a row holds a reading of the market a build keeps: a whole answer, taken on the
-- press's clock inside the window, that nothing has crossed since (Retail and WoW Forever).
function steps.readingStands(self, row)
    local snap = row.snap
    if type(snap) ~= "table" or not steps.standing(row) or row.crossed
        or snap.state == "unavailable" then
        return false
    end
    local on, kit = tonumber(snap.on), steps.kitClock()
    return on ~= nil and kit ~= nil and (kit - on) <= self:AHPostRevalidateMaxAge()
end

-- What a build keeps of a row's standing price and what that price was made for: its reading
-- (none for a price typed on a row nothing read, which the build prices again with no
-- search), the item and version, a task's shape and revision, and a bag row's terms.
function steps.heldPrice(row)
    return { snap = row.snap, itemId = row.itemId, variant = row.variant, shape = row.shape,
        revision = row.taskRevision, terms = termsKeyOf(row), typedFrom = row.typedFrom }
end

function steps.heldFits(held, row)
    return held.itemId == row.itemId and held.variant == row.variant and held.shape == row.shape
        and held.revision == row.taskRevision and held.terms == termsKeyOf(row)
end

-- Whether a search's answer read nothing about the market: refused by the arbiter, its
-- slot taken by a newer search, past the item's page allowance, or ended with no answer at
-- all (the client never answered, the search was cancelled, a fight, another addon's query).
steps.NO_READING = { throttled = true, item_pages_spent = true, timeout = true, cancelled = true,
    combat = true, invalidated_foreign = true }

function steps.readNothing(self, ok, reason)
    if ok then return false end
    if steps.NO_READING[reason] then return true end
    return callable(self.AHSearchPreempted) and self:AHSearchPreempted(reason) == true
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
    row.unread = nil
    row.overMax = nil
    -- The figure a press over the price quote agreed to lives only until the re-check it
    -- asked for lands (priceRow); any other move voids that press.
    if state ~= "armed_stale" then row.recheck = nil end
    row.splitStranded = nil
    row.skipFigures = nil
    row.funds = nil
    row.searchReason = nil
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
    -- Blocked only because the price past a bait stood on a tier nobody could name
    -- (steps.passBait): the bait setting the player moves decides it again. A press
    -- refused for any other reason stays refused.
    local baited = row.state == "blocked" and row.reason == "client_refused"
        and row.snap.readScope ~= nil and row.snap.scope ~= row.snap.readScope
    if row.state ~= "ready" and row.state ~= "skipped" and not waiting and not baited then
        return
    end
    if row.refKey == nil or row.refKey == referenceKeyOf(self, row) then return end
    -- A difference latched under another bait setting names figures this one no longer
    -- makes: it goes with the re-price, and the next press checks afresh.
    if type(row.snap.ladder) == "table" and row.snap.baitSetting ~= steps.baitSetting() then
        row.diff = nil
    end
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

--- Whether the market sweep holds this visit's searches, for the three auction-house
--- sections' bars, which cannot tell it from a spent budget by the gate's word alone.
--- Answers held, then whether the player's pause would take the sweep now and whether a
--- pause already waits on the page in hand (Scanner.lua GetScanProgress). A crawl parked
--- on a whole-market download is held and neither: it finishes first.
function BBB:AHSweepHold()
    if not callable(self.GetScanProgress) then return false, false, false end
    local ok, progress = pcall(self.GetScanProgress, self)
    if not ok or type(progress) ~= "table" or progress.running ~= true then
        return false, false, false
    end
    local can = callable(self.PauseScanForVisit)
    return true, can and progress.pausable == true, can and progress.pausing == true
end

--- The bars' words over that hold, resolved at the call: `which` is "title", "pausable"
--- (the way past is the pause), "pausing" (the pause waits on the page in hand) or
--- anything else (a hold no press can lift).
function BBB:AHSweepHoldText(which)
    if which == "title" then return label("AH_SWEEP_TITLE", "Market scan running") end
    if which == "pausing" then
        return label("AH_TAB_PAUSE_PENDING", "Pausing once the page in hand is read.")
    end
    local waits = label("AH_SWEEP_WAITS", "Your searches start when it finishes.")
    if which ~= "pausable" then return waits end
    return waits .. " " .. label("AH_SWEEP_PAUSE_HINT",
        "Pause it to search now; it carries on next visit.")
end

-- The cancel lane's shared owned read, as a fresh copy, or nil where there is none.
function steps.ownedRead(self)
    if not callable(self.AHOwnedSnapshot) then return nil end
    local ok, snapshot = pcall(self.AHOwnedSnapshot, self)
    if not ok or type(snapshot) ~= "table" then return nil end
    return snapshot
end

-- What this visit's owned reads listed of each item: the last whole read's rows
-- (noteWholeRead) and the auctions of the lane's own posts a slice since showed
-- (steps.keepShown), `{ at, serial, items }`, each item `{ count, ids, unnamed }` (`ids`:
-- auction id to its count; `count` and `unnamed`, where a row carried no id, the whole
-- read's alone), or nil.
local wholeListed = nil

-- Whether a stored owned read was taken before this visit began.
local function readBeforeVisit(snapshot)
    return type(visitStartedAt) == "number" and type(snapshot.at) == "number"
        and snapshot.at < visitStartedAt
end

-- Keep what a whole owned read of this visit lists of each item, for a slice stored after it.
local function noteWholeRead(snapshot)
    if type(snapshot) ~= "table" or snapshot.truncated or snapshot.incomplete
        or readBeforeVisit(snapshot) then
        return
    end
    if wholeListed ~= nil and snapshot.serial ~= nil and wholeListed.serial == snapshot.serial then
        return
    end
    local items = {}
    for _, row in ipairs(snapshot.rows or {}) do
        if row.itemId ~= nil and row.saleStatus ~= 1 then
            local item = items[row.itemId] or { count = 0, ids = {} }
            items[row.itemId] = item
            local count = tonumber(row.count) or 0
            item.count = item.count + count
            if row.auctionId ~= nil then item.ids[row.auctionId] = count else item.unnamed = true end
        end
    end
    wholeListed = { at = snapshot.at, serial = snapshot.serial, items = items }
end

-- Keep the auctions of a post of the lane's own that a slice of this visit shows, where its cap
-- hold or its place among the unshown posts ends on that slice: a later slice may leave them out.
function steps.keepShown(post, snapshot)
    local ids = post.auctionIds
    if type(ids) ~= "table" or type(snapshot) ~= "table"
        or not (snapshot.truncated or snapshot.incomplete) or readBeforeVisit(snapshot) then
        return
    end
    local kept = wholeListed
    if kept == nil or readBeforeVisit(kept) then kept = { at = snapshot.at, items = {} } end
    for _, row in ipairs(snapshot.rows or {}) do
        if row.itemId ~= nil and row.auctionId ~= nil and ids[row.auctionId]
            and row.saleStatus ~= 1 then
            local item = kept.items[row.itemId] or { count = 0, ids = {} }
            kept.items[row.itemId] = item
            item.ids[row.auctionId] = tonumber(row.count) or 0
        end
    end
    wholeListed = kept
end

-- This character's own listed quantity of one item, from the cancel lane's shared owned
-- read (§9.2 step 2). Nil where there is no read of this visit (none yet, or one stamped
-- before the visit began), and nil is never zero: both callers wait for the read
-- (awaitOwnedRead). A slice may leave the item's own rows out: it also counts the rows of
-- the last whole read of this visit it does not show, by auction id, or no less than that
-- read listed where its rows carried none, and the auctions of the lane's own posts a slice
-- since showed (steps.keepShown) it does not show.
local function listedQuantity(snapshot, itemId)
    if type(snapshot) ~= "table" then return nil end
    if readBeforeVisit(snapshot) then return nil end
    local total = 0
    for _, row in ipairs(snapshot.rows or {}) do
        if row.itemId == itemId and row.saleStatus ~= 1 then
            total = total + (tonumber(row.count) or 0)
        end
    end
    if not (snapshot.truncated or snapshot.incomplete) then
        noteWholeRead(snapshot)
        return total
    end
    local whole = wholeListed ~= nil and not readBeforeVisit(wholeListed)
        and wholeListed.items[itemId] or nil
    if whole == nil then return total end
    if whole.unnamed then return math.max(total, whole.count) end
    local shown = steps.listedIds(snapshot)
    for id, count in pairs(whole.ids) do
        if not shown[id] then total = total + count end
    end
    return total
end

-- The unit prices this visit's owned read shows the player listing, `itemId:unit` -> true.
function steps.ownUnits(self)
    local snapshot = steps.ownedRead(self)
    local units = {}
    if type(snapshot) ~= "table" or readBeforeVisit(snapshot) then return units end
    for _, owned in ipairs(snapshot.rows or {}) do
        local count = tonumber(owned.count) or 0
        if owned.itemId ~= nil and owned.saleStatus ~= 1 and count > 0 then
            units[owned.itemId .. ":" .. math.floor((tonumber(owned.buyoutCopper) or 0) / count)] = true
        end
    end
    return units
end

-- Whether this visit's owned read shows a listing of the player's own of `itemId` at the
-- unit price `unit`.
function steps.ownListedAt(self, itemId, unit)
    unit = positiveInt(unit)
    if not unit or itemId == nil then return false end
    local units = ownUnitsHeld
    if not units then
        units = steps.ownUnits(self)
        if ownUnitsHeld == false then ownUnitsHeld = units end
    end
    return units[itemId .. ":" .. unit] == true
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

-- What the row's own posts hold of its cap that the stored owned read does not count:
-- each post whose call went out holds its quantity (notePosted), less the units of its
-- auctions that read shows (steps.shownOf), since those the read counts itself. A read
-- that predates the post, or that the reader declared truncated or incomplete, shows
-- none of it, so it holds in full. A post the client refused releases its hold
-- (settleAttempt), and a hold the read shows whole is dropped as it is found.
--
-- Except a post the client is still listing as several auctions, which holds in full
-- until the post itself has settled, and a post whose window closed while its
-- multisell was still counting, until the client says the multisell ended
-- (observeTail): no read taken meanwhile can show what is still to come.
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

--- Whether the client's throttled-message gate admits a post now. Blizzard's own sell
--- frame posts nothing while `IsThrottledMessageSystemReady()` is false (CanPostItem's
--- ERR_GENERIC_THROTTLE), and the client shuts it for every message's round trip (the
--- owned read after a post, a search). Absent or raising reads open, as the buy lane's.
function BBB:AHPostGateOpen()
    if self:AHPostGeneration() ~= "modern" then return true end
    local ns = modernNamespace()
    if not ns or not callable(ns.IsThrottledMessageSystemReady) then return true end
    local ok, ready = guarded(ns.IsThrottledMessageSystemReady)
    if not ok then return true end
    return ready ~= false
end

--- Whether the lane still follows the run of auctions the post of `taskUid` set the client
--- listing (Retail and WoW Forever): its window open on the run, or its tail counting the run
--- past the window. Each event of the run keeps the window open, so the lane alone ends a run
--- that went quiet; the post's press waits on it meanwhile.
function BBB:AHPostFollowsRun(taskUid)
    if taskUid == nil or self:AHPostRetailOrForever() ~= true then return false end
    -- A run the house closed on is followed until the next visit's read settles it.
    if steps.awayRun ~= nil and steps.awayRun.taskUid == taskUid then return true end
    if not multisellListing() then return false end
    local row = multisellTail or attempt
    return row ~= nil and row.taskUid == taskUid
end

--- Whether the lane waits on a read of the player's auctions to settle a run gone quiet (Retail
--- and WoW Forever): the owned-list asker holds none of its asks back for the run meanwhile.
function BBB:AHPostAwaitsRead()
    return (multisellTail ~= nil and multisellTail.quietAt ~= nil) or steps.awayRun ~= nil
end

--- Whether the run of auctions the post of `taskUid` set listing has gone quiet past the lane's
--- wait (Retail and WoW Forever): it is followed still, and the house's close is the way out.
function BBB:AHPostQuiet(taskUid)
    local run = multisellTail
    return run ~= nil and taskUid ~= nil and run.taskUid == taskUid and run.quietAt ~= nil
        and self:AHPostRetailOrForever() == true
end

--- Whether the second press of `taskUid`'s post waits out the second the game may still refuse it
--- in (steps.awaitConfirmRefusal).
function BBB:AHPostConfirmWaits(taskUid)
    return attempt ~= nil and not attempt.done and attempt.confirmWait == true
        and taskUid ~= nil and attempt.taskUid == taskUid
end

--- How the run the house closed on over `taskUid` was settled at the next visit: "read" where
--- a read of the player's auctions showed it, "unsettled" where it could not; nil otherwise.
function BBB:AHPostAwayEnded(taskUid)
    return steps.awayEnded ~= nil and taskUid ~= nil and steps.awayEnded[taskUid] or nil
end

--- The item of the post the client is still listing as a multisell, or nil: what a
--- press refused meanwhile (`throttled`) is waiting on.
function BBB:AHPostListingItem()
    if not multisellListing() then return nil end
    if multisellTail ~= nil then return multisellTail.itemId end
    return attempt and attempt.itemId or nil
end

-- How many auctions a post stands for: the ones it lists, or what its settle believed
-- listed or still to list (settleAttempt, endTail), and none of a post that failed.
function steps.covers(post)
    if post.outcome == "failed" then return 0 end
    return tonumber(post.believed) or tonumber(post.listings) or 1
end

-- Whether an owned row has the item and quantity of one listing of the post.
function steps.sameListing(owned, post)
    return owned.itemId == post.itemId
        and (tonumber(owned.count) or 0) == (post.listingQty or post.quantity)
end

-- How many of one post's auctions a stored read shows, or nil where the read cannot say
-- (none, or one its reader declared truncated or incomplete). By the auction ids the
-- client announced, where they name every auction the post stands for once the ids the
-- read names as another listing are left out; otherwise by the post's exact figures over
-- its baseline (`ownedBefore`, which holds the earlier posts' auctions no read showed).
function steps.shownOf(post, snapshot)
    if type(snapshot) ~= "table" then return nil end
    local copper = post.listingCopper or post.totalCopper
    local ids = post.auctionIds
    local matches, ours, others = 0, 0, 0
    for _, owned in ipairs(snapshot.rows or {}) do
        local same = steps.sameListing(owned, post)
        if same and (tonumber(owned.buyoutCopper) or 0) == copper then matches = matches + 1 end
        -- An auction the read names by its id is the post's own, however much of it has sold.
        if ids ~= nil and owned.auctionId ~= nil and ids[owned.auctionId] then
            if owned.itemId == post.itemId then ours = ours + 1 else others = others + 1 end
        end
    end
    -- An auction the read names by id is shown whatever else the read lacks; a count
    -- over the baseline needs the whole list, so a slice shows nothing that way.
    if ids ~= nil and ids.n - others >= steps.covers(post) then return ours end
    if snapshot.truncated or snapshot.incomplete then return nil end
    return math.max(0, matches - (tonumber(post.ownedBefore) or 0))
end

-- The units a hold still holds against this read. A hold with no post behind it (a
-- second press the lane was no longer watching) holds until the visit ends.
function steps.heldUnits(hold, snapshot)
    if hold.released then return 0 end
    local qty = tonumber(hold.qty) or 0
    local post = hold.post
    if post == nil or stillListing(hold) then return qty end
    local per = tonumber(post.listingQty) or qty
    if per < 1 then return qty end
    local shown = math.min(steps.shownOf(post, snapshot) or 0, math.floor(qty / per))
    return math.max(0, qty - shown * per)
end

local function heldByOwnPosts(row, snapshot)
    local holds = row.capHolds
    if type(holds) ~= "table" then return 0 end
    local kept, total = {}, 0
    for _, hold in ipairs(holds) do
        local held = steps.heldUnits(hold, snapshot)
        if held > 0 then
            kept[#kept + 1] = hold
            total = total + held
        elseif hold.post ~= nil and not hold.released then
            steps.keepShown(hold.post, snapshot)
        end
    end
    row.capHolds = (#kept > 0) and kept or nil
    return total
end

-- The units of this visit's posts of the row's item by other rows (a bag row's, another
-- task's) that the read the cap is measured from cannot show yet: every listing of the item
-- counts against the cap, and on Retail and WoW Forever the read waits for the run to rest.
function steps.othersUnshown(row, snapshot)
    local total = 0
    for _, post in ipairs(unshownPosts) do
        if post.itemId == row.itemId and post.taskUid ~= row.taskUid then
            local covers = steps.covers(post)
            local shown = math.min(steps.shownOf(post, snapshot) or 0, covers)
            total = total + (covers - shown) * (tonumber(post.listingQty) or 1)
        end
    end
    return total
end

-- The posting cap a task-list row has left: `capQty` less this character's listed
-- quantity, less the row's own posts that read cannot count yet (heldByOwnPosts), since
-- the owned-list refresh may not have landed by the next press. Once a read counts those
-- posts it is the whole answer again and may raise the figure. Nil where there is no
-- read of this visit (listedQuantity).
local function capLeft(self, row, capQty)
    -- A slice (a row the client left out of its own count, a transient its own list
    -- tolerates) is still this visit's read: what it lists is a lower bound, and a row
    -- that waited for a whole list could wait the visit out.
    local snapshot = steps.ownedRead(self)
    local listed = listedQuantity(snapshot, row.itemId)
    if listed == nil then return nil end
    if self:AHPostRetailOrForever()
        and (steps.createdUnread(row) or steps.readUnconfirmed(self, snapshot)) then
        return nil
    end
    local remaining = capQty - listed - heldByOwnPosts(row, snapshot)
    if self:AHPostRetailOrForever() then remaining = remaining - steps.othersUnshown(row, snapshot) end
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
        -- address a task's: the one key a search addresses a version by is the house's
        -- own, read off a slot the player holds (variantOf).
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

-- What a task-list row was minted and painted from, as one comparable key: everything a
-- normalized block carries that the row shows or the post lists. The plan may change a
-- task's content without moving its revision, so the keep rule and the press compare this.
steps.SHAPE_FIELDS = { "stackSize", "numStacks", "qty", "keepQty", "durationCode", "character",
    "postCapQty", "minUnitCopper", "maxUnitCopper", "normalUnitCopper", "unitBuyoutCopper",
    "undercutCopper" }

function steps.shapeOf(action)
    if type(action) ~= "table" or type(action.itemKey) ~= "table" then return nil end
    local key = action.itemKey
    local parts = { tostring(key.itemId), tostring(key.variant),
        tostring(key.battlePetSpeciesID) }
    for _, field in ipairs(steps.SHAPE_FIELDS) do parts[#parts + 1] = tostring(action[field]) end
    local block = action.variantBlock
    if type(block) == "table" then
        local named = {}
        for name, value in pairs(block) do
            if type(value) == "table" then
                local list = {}
                for index, entry in ipairs(value) do list[index] = tostring(entry) end
                value = "{" .. table.concat(list, ",") .. "}"
            end
            named[#named + 1] = tostring(name) .. "=" .. tostring(value)
        end
        table.sort(named)
        for _, entry in ipairs(named) do parts[#parts + 1] = entry end
    end
    return table.concat(parts, "|")
end

-- ════════════════════════════════════════════════════════════════════════════
--  THE LOCAL SOURCE
-- ════════════════════════════════════════════════════════════════════════════
--
-- The player's own bags are a second source of rows, needing no plan: every auctionable
-- stack becomes one row per item identity, priced by a local default operation the
-- player edits in Settings (`db.profile.auctioning`) and by their own terms per row.
--   * A plan task wins its own quantity: what a plan row still means to post is held
--     back before the local row is sized, so a stack is never offered twice.
--   * A local row is not a task: its uid is `local:<identity>`, no plan accessor resolves
--     it and no receipt is written; it reaches the adapter through `BBB:LocalActionTask`
--     and the same freshness, price, bag and cap steps, prepare, arm and commit as a
--     plan row.
--   * The posted price is the live one (the own-excluded competing lowest less the
--     undercut, inside the operation's floor and ceiling); a row's estimate is display
--     only, re-read through `BBB:ItemPriceQuote` at every call.
--   * A price the player types is posted exactly; their last price, stack and duration
--     are remembered per market (`db.global.auctioningTerms`, a re-creatable cache).

-- ── The local default operation (db.profile.auctioning) ─────────────────────

-- The shipped defaults. Each is also the value a stored field falls back to when it
-- cannot be read, save the two undercuts on Retail and WoW Forever (BBB:AuctioningDefaults).
BBB.AUCTIONING_DEFAULTS = BBB.AUCTIONING_DEFAULTS or {
    undercut = 1,
    undercutSilver = 100,
    durationCode = "medium",
    floorPercent = 50,
    buyoutPercent = 95,
    ceilingPercent = 300,
    vendorFloor = true,
}

-- The widest percentage either bound takes: a hundred times the reference.
BBB.AUCTIONING_PERCENT_MAX = BBB.AUCTIONING_PERCENT_MAX or 10000

-- The seven fields and what each holds. CLOSED: a field outside it is refused rather
-- than stored, which is what keeps this player-authored store inside the eight fields
-- the SavedVariables budget bills it for. `floorPercent` and `ceilingPercent` are shares
-- of the item's value; `buyoutPercent` is the share of the held min buyout the min price
-- is also never under, read only where steps.buyoutFloor.
local DEFAULT_KINDS = {
    undercut = "money", undercutSilver = "money", durationCode = "duration",
    floorPercent = "percent", buyoutPercent = "percent", ceilingPercent = "percent",
    vendorFloor = "bool",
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

--- The local default operation as it stands: a fresh table of the seven fields, each
--- the stored value where it is readable and valid and the shipped default where it
--- is not. A stored floor above the stored ceiling reads as both defaults.
function BBB:AuctioningDefaults()
    local stored = defaultsSection(self)
    -- An undercut the player never set is none on Retail and WoW Forever: the game's own
    -- Sell tab says the later of two auctions at one price sells first, so Post matches.
    local match = steps.retailOrForever(self)
    local out = {}
    for field, fallback in pairs(BBB.AUCTIONING_DEFAULTS) do
        if match and (field == "undercut" or field == "undercutSilver") then fallback = 0 end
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

--- Whether the min price is also held to a share of the min buyout at the house in
--- reach, or with `anywhere` on this client at all (the Posting rules panel builds that
--- share's control for the second and shows it for the first).
function BBB:AuctioningFloorOffBuyout(anywhere)
    if anywhere == true then return steps.modernRules(self) end
    return steps.buyoutFloor(self)
end

-- The sentences a refused default says, one home each.
local DEFAULT_REFUSAL_TEXT = {
    invalid = function()
        return label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed.")
    end,
    -- `atLeast`: the share of value stands under that caption (steps.buyoutFloor), and
    -- the refusal names the control the player touched.
    order = function(atLeast)
        if atLeast then
            return label("AUC_DEFAULT_REFUSED_ORDER_AT_LEAST",
                "\"At least\" has to stay at or under your max price. Nothing was changed.")
        end
        return label("AUC_DEFAULT_REFUSED_ORDER",
            "Your min price has to stay at or under your max price. Nothing was changed.")
    end,
    unreadable = function()
        return label("AUC_DEFAULT_REFUSED_UNREADABLE",
            "Your auctioning settings could not be read. Nothing was changed. Type"
                .. " /reload, then try again.")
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
        return nil, "order", DEFAULT_REFUSAL_TEXT.order(steps.buyoutFloor(self))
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
    steps.boundMemo = nil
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
    local unit, stack, stacks, code, at, reading =
        packed:match("^(%d+),(%d+),(%d+),(%a+),(%d+)(.*)$")
    unit, stack, stacks, at = tonumber(unit), tonumber(stack), tonumber(stacks), tonumber(at)
    if not unit or unit < 1 or unit > moneyCeiling() then return nil end
    if not stack or stack < 1 or stack > 1000 then return nil end
    if not stacks or stacks < 1 or stacks > 1000 then return nil end
    if not code or DURATION_BAND[code] == nil then return nil end
    -- The whole reading of the house the post was priced over, where one was kept
    -- (steps.keepReading): the competing lowest, 0 for nobody else selling, and when it
    -- was read. An entry written before it was kept ends at `at`.
    local lowest, readAt = nil, nil
    if reading ~= "" then
        lowest, readAt = reading:match("^,(%d+),(%d+)$")
        lowest, readAt = tonumber(lowest), tonumber(readAt)
        if not lowest or lowest > moneyCeiling() or not readAt or readAt < 1 or readAt >= 2 ^ 53 then
            return nil
        end
    end
    return { unitCopper = unit, stackSize = stack, numStacks = stacks,
        durationCode = code, at = at, readAt = readAt,
        lowestCopper = (lowest ~= nil and lowest > 0) and lowest or nil }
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
    local terms = steps.marketTerms(self)
    if terms == nil then return nil end
    return parseTerms(terms[identityKey(itemId, variant)])
end

-- This character's market's entry in the store, or nil.
function steps.marketEntry(self)
    local market
    if termsKeyHeld ~= nil then
        market = termsKeyHeld or nil
    else
        market = self:AHPostTermsMarketKey()
    end
    if not market then return nil end
    local store = termsStore(self)
    local entry = store and store[market] or nil
    return type(entry) == "table" and entry or nil
end

-- This character's market's packed terms by identity, or nil.
function steps.marketTerms(self)
    local entry = steps.marketEntry(self)
    local terms = entry and entry.terms or nil
    if type(terms) ~= "table" then return nil end
    return terms
end

--- When this character last posted `itemId` on this market, in ServerNow's seconds, or nil
--- where no post is remembered. `suffix`, where given, names the house's suffix of the one
--- version asked about (0 the plain item); nil asks about every version.
function BBB:AHPostLastPostedAt(itemId, suffix)
    if not positiveInt(itemId) then return nil end
    local terms = steps.marketTerms(self)
    if terms == nil then return nil end
    local prefix, newest = tostring(itemId) .. ":", nil
    local want = suffix ~= nil and ("%.0f"):format(tonumber(suffix) or -1) or nil
    for identity, packed in pairs(terms) do
        if steps.versionAsked(identity, prefix, want) then
            local at = (parseTerms(packed) or {}).at
            if at ~= nil and (newest == nil or at > newest) then newest = at end
        end
    end
    return newest
end

-- Whether an identity names the item `prefix` opens and, where `want` is given, that
-- version of it. identityKey's shape, `<id>:<version>`, a version being `<suffix>` or
-- `<level>/<suffix>`.
function steps.versionAsked(identity, prefix, want)
    if type(identity) ~= "string" or identity:sub(1, #prefix) ~= prefix then return false end
    local version = identity:sub(#prefix + 1)
    return want == nil or version == want or version:match("^%d+/(%d+)$") == want
end

-- A row's remembered terms. Saved terms of a plain item may sit under its levelled
-- identity (`<id>:<level>/0`), which is read where the plain identity holds none.
function steps.rememberedFor(self, row)
    local terms = self:AHPostRememberedTerms(row.itemId, row.variant)
    local key = row.houseKey
    if terms ~= nil or row.variant ~= nil or type(key) ~= "table" or key.itemSuffix ~= 0
        or not positiveInt(key.itemLevel) or not steps.retailOrForever(self) then
        return terms
    end
    return self:AHPostRememberedTerms(row.itemId, ("%.0f/0"):format(key.itemLevel))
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

-- Hold the store to BBB.AUCTIONING_TERMS_MAX_MARKETS markets, the one written longest ago
-- going first and never `market`.
local function trimMarkets(store, market)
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
end

-- Remember what one post was made at, and the whole reading of the house it was priced
-- over where the lane kept one (`reading`, steps.keepReading's entry). Answers whether it
-- was written.
local function rememberTerms(self, itemId, variant, unit, stackSize, numStacks, durationCode,
    reading)
    if not positiveInt(itemId) or not positiveInt(unit) or unit > moneyCeiling() then
        return false
    end
    if not positiveInt(stackSize) or stackSize > 1000 then return false end
    if not positiveInt(numStacks) or numStacks > 1000 then return false end
    if DURATION_BAND[durationCode] == nil then return false end
    local market = self:AHPostTermsMarketKey()
    local now = termsNow(self)
    if not market or not now or not callable(self.GlobalTable) then return false end
    local ok, store = pcall(self.GlobalTable, self, "auctioningTerms")
    if not ok or type(store) ~= "table" then return false end
    local entry = store[market]
    if type(entry) ~= "table" or type(entry.terms) ~= "table" then
        entry = { terms = {} }
        store[market] = entry
    end
    -- `%.0f`, never `%d`: PUC 5.1's `%d` casts through a C `long`, 32 bits on Windows
    -- WoW, so a price of 214,748g or more would be written negative. A string written with
    -- `%d` below 2^31 is the same digits, so it still parses.
    local text = ("%.0f,%.0f,%.0f,%s,%.0f"):format(unit, stackSize, numStacks, durationCode, now)
    if type(reading) == "table" and positiveInt(reading.at) and reading.at < 2 ^ 53
        and (reading.lowest == nil
            or (positiveInt(reading.lowest) and reading.lowest <= moneyCeiling())) then
        text = text .. (",%.0f,%.0f"):format(reading.lowest or 0, reading.at)
    end
    entry.terms[identityKey(itemId, variant)] = text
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
    trimMarkets(store, market)
    return true, text
end

--- Note that a cancel of this character's took a listing of `itemId` down on this market,
--- now: a price read before it may still count that listing. `suffix` is the listing's house
--- suffix, nil where it named none (then it stands for every version). Answers whether it
--- was written.
function BBB:AHPostNoteCancelled(itemId, suffix)
    if not positiveInt(itemId) or not callable(self.GlobalTable) then return false end
    local market, now = self:AHPostTermsMarketKey(), termsNow(self)
    if not market or not now then return false end
    local ok, store = pcall(self.GlobalTable, self, "auctioningTerms")
    if not ok or type(store) ~= "table" then return false end
    local entry = store[market]
    if type(entry) ~= "table" or type(entry.terms) ~= "table" then
        entry = { terms = {} }
        store[market] = entry
    end
    if type(entry.cancels) ~= "table" then entry.cancels = {} end
    local version = tonumber(suffix)
    entry.cancels[tostring(itemId) .. ":" .. (version and ("%.0f"):format(version) or "*")] = now
    entry.at = now
    local perMarket = math.max(1, math.floor(tonumber(BBB.AUCTIONING_TERMS_MAX_PER_MARKET) or 300))
    local count = 0
    for _ in pairs(entry.cancels) do count = count + 1 end
    while count > perMarket do
        local key = oldestKey(entry.cancels, function(at) return tonumber(at) or 0 end)
        if key == nil then break end
        entry.cancels[key] = nil
        count = count - 1
    end
    trimMarkets(store, market)
    return true
end

--- When a cancel of this character's last took a listing of `itemId` down on this market,
--- in ServerNow's seconds, or nil. `suffix` is AHPostLastPostedAt's.
function BBB:AHPostLastCancelledAt(itemId, suffix)
    if not positiveInt(itemId) then return nil end
    local entry = steps.marketEntry(self)
    local cancels = entry and entry.cancels or nil
    if type(cancels) ~= "table" then return nil end
    local prefix, newest = tostring(itemId) .. ":", nil
    local want = suffix ~= nil and ("%.0f"):format(tonumber(suffix) or -1) or nil
    for key, at in pairs(cancels) do
        if type(key) == "string" and key:sub(1, #prefix) == prefix and type(at) == "number" then
            local version = key:sub(#prefix + 1)
            if (want == nil or version == "*" or version == want)
                and (newest == nil or at > newest) then
                newest = at
            end
        end
    end
    return newest
end

-- ── This session's whole readings of the house ──────────────────────────────
--
-- Kept per identity and market for a surface that judges the player's own listing by one
-- (AHPostLiveReading): the competing lowest with their own listings left out, and when it
-- was read. Only a reading an undercut may rest on is kept (the whole listing, or nobody
-- else selling), so a later partial one leaves the last whole one standing. The session's
-- own; a post remembers the one it was priced over with its terms (steps.rememberPost).
-- `ladder` is the reading's price levels where a bait can be judged over them.
steps.readings = {}

function steps.keepReading(self, row, state, lowest, scope, attested, ladder)
    if not steps.retailOrForever(self) or not positiveInt(row.itemId) then return end
    -- Nobody else selling is kept only where the search itself attests it (`attested`).
    local kept = nil
    if state == "empty" then
        if not attested then return end
    else
        kept = scope == "market" and positiveInt(lowest) or nil
        if not kept or kept > moneyCeiling() then return end
    end
    -- A goblin house's listings are never this market's.
    if callable(self.IsNeutralAuctionHouse) then
        local read, neutral = pcall(self.IsNeutralAuctionHouse, self)
        if not read or neutral == true then return end
    end
    local at, market = termsNow(self), self:AHPostTermsMarketKey()
    if not at or not market then return end
    local readings, key = steps.readings, market .. "|" .. identityKey(row.itemId, row.variant)
    readings[key] = { lowest = kept, at = at,
        ladder = kept ~= nil and type(ladder) == "table" and ladder or nil }
    local cap = math.max(1, math.floor(tonumber(BBB.AUCTIONING_TERMS_MAX_PER_MARKET) or 300))
    local count = 0
    for _ in pairs(readings) do count = count + 1 end
    while count > cap do
        local oldest = oldestKey(readings, function(reading) return reading.at end, key)
        if oldest == nil then break end
        readings[oldest] = nil
        count = count - 1
    end
end

-- The lowest a kept reading judges by and what it passed: the first price past a bait
-- under the setting in force, as a post is priced (steps.passBait). Third, true where that
-- price stands on a tier whose owner went unread and no level at or over it was read: then
-- no lowest is named.
function steps.readingLowest(reading)
    if type(reading.ladder) ~= "table" then return reading.lowest, nil end
    local probe = { head = reading.lowest, ladder = reading.ladder }
    steps.passBait(probe)
    local lowest = probe.lowest
    -- Priced at the player's own listing: what competes is the first price another seller
    -- holds past the run, or nobody.
    local note = steps.baitNote(probe)
    if probe.own then
        lowest = probe.past or nil
        if lowest ~= nil and note ~= nil then
            -- The note stands beside that price, so it is measured against it.
            local setting, far = steps.baitSetting(), 0
            for _, level in ipairs(reading.ladder) do
                if level.unit < probe.bait.ownCopper and setting
                    and (lowest - level.unit) * 100 >= setting * lowest then
                    far = far + level.units
                end
            end
            note.farUnits = far > 0 and far or note.farUnits
            note.percent = math.min(99,
                math.floor((lowest - note.lowCopper) * 100 / lowest + 0.5))
        end
    end
    if lowest ~= nil and probe.bait and (probe.bait.wallUnread or probe.bait.nextUnread) then
        -- That price stands on a tier whose owner went unread, which may be the
        -- account's own: a listing is judged against the first level over it that was read,
        -- and against none where none was.
        local read = nil
        for _, level in ipairs(reading.ladder) do
            if not level.unread and level.unit >= lowest then
                read = level.unit
                break
            end
        end
        if read == nil then return nil, note, true end
        lowest = read
    end
    return lowest, note
end

--- The newest whole reading of the house held for `itemId` on this character's market
--- (this session's, or the one a remembered post was priced over), as a fresh
--- `{ lowestCopper, at, bait }`: the cheapest competing unit price with the player's own
--- listings left out and a bait passed (nil where nobody else was selling), when it was
--- read, in ServerNow's seconds, and what it passed (steps.baitNote's). nil where none is
--- held. `suffix` is AHPostLastPostedAt's.
function BBB:AHPostLiveReading(itemId, suffix)
    if not positiveInt(itemId) or not steps.retailOrForever(self) then return nil end
    local market = self:AHPostTermsMarketKey()
    if not market then return nil end
    local prefix, newest = market .. "|" .. tostring(itemId) .. ":", nil
    local want = suffix ~= nil and ("%.0f"):format(tonumber(suffix) or -1) or nil
    for identity, reading in pairs(steps.readings) do
        if steps.versionAsked(identity, prefix, want)
            and (newest == nil or reading.at > newest.at) then
            newest = reading
        end
    end
    -- The reading a remembered post was priced over outlives the session with it.
    local terms = steps.marketTerms(self)
    if terms ~= nil then
        prefix = tostring(itemId) .. ":"
        for identity, packed in pairs(terms) do
            if steps.versionAsked(identity, prefix, want) then
                local kept = parseTerms(packed)
                if kept and kept.readAt and (newest == nil or kept.readAt > newest.at) then
                    newest = { lowest = kept.lowestCopper, at = kept.readAt }
                end
            end
        end
    end
    if newest == nil then return nil end
    local lowest, bait, unread = steps.readingLowest(newest)
    -- Nothing at or over that price was read: no listing is judged against this reading.
    if unread then return nil end
    return { lowestCopper = lowest, at = newest.at, bait = bait }
end

-- ── The player's own terms for a row, this session ──────────────────────────
--
-- Keyed by item identity, and held OUTSIDE the rows: a row is rebuilt on every visit
-- and every bag change, and what the player typed survives both. Never written to
-- SavedVariables — the price they post at is, through the remembered terms above.
local localTerms = {}

-- ── Item facts ──────────────────────────────────────────────────────────────

-- The item's own stack limit (GetItemInfo's eighth return) and vendor sell price (its
-- eleventh; none for a good no merchant buys, BBB:MerchantRefuses, `noValue` being a row's own
-- bagGroups flag), or nil for an item the client has not cached. `C_Item` first, the bare global
-- second: WoW Forever ships none of Retail's deprecation shims. `sellUnread`: the client answers
-- a vendor price no addon may read (a secret), which is not known, never none.
local function itemFacts(itemId, noValue)
    local ns = _G.C_Item
    local get = (type(ns) == "table" and callable(ns.GetItemInfo) and ns.GetItemInfo)
        or _G.GetItemInfo
    if not callable(get) then return nil end
    local ok, name, _, _, _, _, _, _, stackCount, _, _, sellPrice = pcall(get, itemId)
    if not ok or type(name) ~= "string" then return nil end
    local refused = callable(BBB.MerchantRefuses) and BBB:MerchantRefuses(itemId, nil, nil, noValue)
    local pays = BBB.PlainValue(sellPrice)
    return { maxStack = positiveInt(tonumber(stackCount)),
        sellPrice = not refused and positiveInt(tonumber(pays)) or nil,
        sellUnread = not refused and pays == nil and type(sellPrice) ~= "nil" or nil }
end

-- The largest stack ONE legacy post can list, or nil off the legacy house: a legacy post
-- stages one bag slot, so no more than the largest matching slot nor the item's own stack
-- limit. A task-list row keeps its own shape and posts it in presses of this size; a bag
-- row is shaped by the same two figures (resolveLocalShape).
local function legacyStackLimit(self, itemId, anchor)
    if self:AHPostGeneration() ~= "legacy" then return nil end
    local limit = type(anchor) == "table" and positiveInt(anchor.largest) or nil
    local facts = itemFacts(itemId)
    local maxStack = facts and facts.maxStack or nil
    if maxStack and (limit == nil or maxStack < limit) then limit = maxStack end
    return limit
end

-- ── What the item lock hides (ItemLock.lua, Retail and WoW Forever) ─────────

-- Whether the item stacks: true past one a stack, false at one, nil where the client cannot
-- say yet.
function steps.stacks(itemId)
    local ns = rawget(_G, "C_Item")
    local read = type(ns) == "table" and ns.GetItemMaxStackSizeByID or nil
    local size = nil
    if callable(read) then
        local ok, n = pcall(read, itemId)
        if ok then size = positiveInt(tonumber(BBB.PlainValue(n))) end
    end
    if size == nil then
        local facts = itemFacts(itemId)
        size = facts and facts.maxStack or nil
    end
    if size == nil then return nil end
    return size > 1
end

-- What the lock hides of a row, which is then on no list and in no count: "all" where no
-- carried stack of its item and version is free, "stack" where a free one stands beside a
-- locked one of a good the game picks the units of a post from (a commodity, one that
-- stacks, or one the client cannot say of yet); nil otherwise, a piece of gear keeping its
-- row for its free copies. A row done, or about another realm or character, is not about
-- these bags. A read that raised hides.
function steps.lockHides(self, row)
    if row.kind ~= nil or row.state == "done" or row.reason == "wrong_realm"
        or row.reason == "wrong_character" then
        return nil
    end
    local id = positiveInt(row.itemId) or positiveInt(row.displayItemId)
    if id == nil or not BBB.Containers.playerHeldKey(id) then return nil end
    local ok, anchor, why = pcall(anchorSlot, id, row.variant, nil, isLocalUid(row.taskUid))
    if not ok or (anchor == nil and why == "player_locked") then return "all" end
    if anchor == nil then return nil end
    if row.commodity == true or steps.stacks(id) ~= false then return "stack" end
    return nil
end

-- Whether a post still open on the row keeps it on the lists until that post settles.
function steps.lockKeeps(row)
    return (attempt ~= nil and not attempt.done and attempt.taskUid == row.taskUid)
        or steps.runHolds(row)
end

-- Whether the lock takes the row off every list and out of every count now.
function steps.lockedOut(row)
    return row.lockHidden ~= nil and not steps.lockKeeps(row)
end

-- A row the lock hides (`row.lockHidden`, steps.lockHides) keeps its state, its reading and
-- the player's skip for when it comes back; the lane's focus lets it go. No build searches it
-- and no focus takes it (steps.lockedOut), and its gates block it in the lock's word.
function steps.hideForLock(row)
    if row.lockHidden ~= nil and not steps.lockKeeps(row) and focusedUid == row.taskUid then
        focusedUid = nil
    end
end

-- ── The bag walk ────────────────────────────────────────────────────────────

-- Every auctionable stack in the carried bags, grouped by item identity (the item and
-- the version the house tells apart, variantOf): a soulbound slot, a stack the player
-- locked and a stack `BBB:SlotNeverListable` positively rules out (bind type, conjured)
-- are left out, and
-- every unknown fails toward showing — the client's own refusal is visible where a
-- hidden stack is not. A caged pet, a slot whose link the client has not handed over yet
-- and a version no house here addresses are kept as groups of their own, so they render
-- as blocked rows rather than vanish. Answers the groups, the order the walk met them
-- in, and how many stacks it left out for the lock alone.
local function bagGroups(self)
    local groups, order, lockCount = {}, {}, 0
    local api = BBB.Containers.readApi()
    if not api then return groups, order, lockCount end
    local memo = {}
    local never = callable(self.SlotNeverListable) and self.SlotNeverListable or nil
    local scratch = {}
    local modern = self:AHPostGeneration() == "modern"
    local forever = steps.foreverClient(self)
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        local slots = tonumber(api.slots(bag)) or 0
        for slot = 1, slots do
            local held = BBB.Containers.readSlot(api, bag, slot, scratch)
            local count, isBound = held and held.count, held and held.bound
            local id = positiveInt(held and held.itemId)
            local listable = id and count > 0 and isBound ~= true
                and not (never and never(self, bag, slot, id, isBound, memo))
            if listable and BBB.Containers.playerHeld(bag, slot) then
                lockCount = lockCount + 1
            elseif listable then
                -- Heard here, so that the reads that hold no stack count no vendor for it.
                local noValue = BBB.PlainValue(held.noValue)
                if noValue == true and callable(BBB.MerchantRefuses) then
                    BBB:MerchantRefuses(id, bag, slot)
                end
                local key, variant, kind, houseKey, priceVariant
                if id == PET_CAGE_ITEM_ID then
                    key, kind = "pet:" .. id, "pet"
                else
                    local slotVariant, status, slotKey = variantOf(held, modern)
                    if status == "ok" then
                        key, variant = identityKey(id, slotVariant), slotVariant
                        if slotVariant ~= nil then
                            priceVariant = steps.priceVariantOf(id, held.link) or false
                        end
                        -- The house is asked by the key the client named for the slot
                        -- wherever that key adds to the bare id, a plain item's included;
                        -- on WoW Forever a bare key too, so the search is exact and an
                        -- equippable plain item is not refused as ambiguous.
                        if slotKey ~= nil and (forever or slotKey.itemLevel ~= 0
                            or slotKey.itemSuffix ~= 0) then
                            houseKey = slotKey
                        end
                    elseif status == "pending" then
                        key, kind = "x:" .. id, "unresolved"
                    else
                        key, kind = "v:" .. id, "unaddressable"
                    end
                end
                local group = groups[key]
                if not group then
                    -- The first slot the walk met the item in, which is the slot the
                    -- commodity question is asked about (syncLocalRows): asked
                    -- with no slot, AHPostCommodityStatus walks the bags again for
                    -- one, once per item per sync.
                    group = { identity = key, itemId = id, variant = variant, kind = kind,
                        houseKey = houseKey, total = 0, largest = 0, bag = bag, slot = slot,
                        priceVariant = priceVariant, link = held.link }
                    groups[key] = group
                    order[#order + 1] = key
                elseif group.priceVariant ~= priceVariant then
                    -- Slots of one version whose links name different price variants.
                    group.priceVariant = false
                end
                group.total = group.total + count
                if count > group.largest then group.largest = count end
                -- One stack a merchant buys is enough for the row to keep his price.
                if noValue == false or group.noValue == nil then group.noValue = noValue end
            end
        end
    end
    return groups, order, lockCount
end

-- What a plan row still means to post and the identity it draws on: a row with an
-- action block, its total (planTotal), and a preview away from the house (the
-- block is withheld until it opens), its task's quantity under the item it names; each
-- less what its task has already listed at this revision (`posted`, or a preview's
-- `listedPrior`). nil for a row that holds nothing — a task the choke refused, or one the
-- search refused as ambiguous, will not post here.
local function planWant(row)
    if row.state == "blocked" and row.searchReason == "item_key_ambiguous" then return nil end
    local key, want
    if row.action and row.itemId then
        key = identityKey(row.itemId, row.variant)
        want = planTotal(row)
    elseif row.displayItemId and (row.preview or row.reason == "house_closed") then
        key = identityKey(row.displayItemId, nil)
        want = positiveInt(row.qty) or 0
    else
        return nil
    end
    want = want - (tonumber(row.posted) or tonumber(row.listedPrior) or 0)
    return key, want > 0 and want or 0
end

-- What the plan's rows still mean to post, per item identity (planWant), so a plan row
-- and the bag row of the same item never both name the same units.
local function planHolds()
    local holds = {}
    for _, row in ipairs(queue) do
        if not isLocalUid(row.taskUid) then
            local key, want = planWant(row)
            if key ~= nil and want > 0 then holds[key] = (holds[key] or 0) + want end
        end
    end
    return holds
end

-- A PRICE IS THE AUCTION'S IT WAS TYPED OR TAKEN FOR: once that version has been posted, the
-- next visit lets the price go, so an item that comes back is priced off the house again and
-- never Ready at the price that was beaten. Its stack and duration stay. `priceVisit` is the
-- visit it was set in, or posted in since (steps.rememberPost): it holds for every lot of that.
function steps.letGoPrice(self, row)
    local terms = localTerms[row.identity]
    if terms == nil or terms.unitCopper == nil or terms.priceVisit == visitStartedAt then return end
    local last = steps.rememberedFor(self, row)
    if last ~= nil and last.at >= (tonumber(terms.priceAt) or 0) then
        terms.unitCopper, terms.priceAt, terms.priceVisit = nil, nil, nil
    end
end

-- ── A local row's shape: stack, stack count and duration ────────────────────
--
-- The player's own terms first, then what they last posted the item at, then the
-- defaults: every stack a single slot can supply on the item paths (a legacy post
-- splits one stack out of ONE slot), the whole holding as one quantity on a commodity
-- (AUC-D9), the default duration. Every figure is clamped to what the bags hold now.
--
-- A commodity's remembered quantity is an amount of the player's own only where its entry
-- counts steps.OWN_AMOUNT stacks (a commodity posts as one): the rest were everything the
-- bags held (termsOf). `ownAmount` is that amount before the bags cut it short.
steps.OWN_AMOUNT = 2

local function resolveLocalShape(self, row)
    local terms = localTerms[row.identity] or {}
    local remembered = steps.rememberedFor(self, row)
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
    -- Until the game has said whether the item is a commodity, such an entry sizes nothing: its
    -- count is no count of stacks.
    if row.commodity == nil and remembered and remembered.numStacks == steps.OWN_AMOUNT
        and remembered.stackSize > 1 and steps.retailOrForever(self) then
        remembered = nil
    end
    local stackSize = positiveInt(terms.stackSize)
    local kept = remembered and remembered.stackSize or nil
    if row.commodity == true and (terms.everything or not steps.retailOrForever(self)
        or (remembered and remembered.numStacks ~= steps.OWN_AMOUNT)) then
        kept = nil
    end
    stackSize = stackSize or kept
    row.ownAmount = row.commodity == true and stackSize or nil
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
    return steps.rememberedFor(self, row)
end

-- The min buyout a row's worth is measured off: the quote's own, save one far under its own
-- reading's level (`buyoutFarUnder`), which gives way to that level or to none.
function steps.worthBuyout(quote)
    if not quote.buyoutFarUnder then return quote.buyout end
    return quote.buyoutLevel
end

-- The figure a local row's operation is measured off, what it is, and when it was read:
-- the delivered market value, else the quote's worth buyout, else the player's last posted
-- price; nil asks the player for a price. Never the listing the row undercuts (a floor
-- measured off it would follow a mispriced listing down); with nothing else, that listing
-- is only a suggestion (`suggestionFor`). `quote` is the row's own (steps.rowQuote): no
-- peer's figure, no figure the delivered row's verdict leaves unsupported, and for a
-- version of the item only its own variant's row.
local function localReference(quote, remembered)
    if quote and quote.market then return quote.market, "market", quote.marketAsOf end
    local buyout = quote and steps.worthBuyout(quote)
    if buyout then
        return buyout, quote.fromScan and "scan" or "buyout", quote.asOf
    end
    if remembered and remembered.unitCopper then
        return remembered.unitCopper, "last", remembered.at
    end
    return nil
end

-- What the house keeps of a sale, in basis points, as a vendor comparison assumes it:
-- CraftQueue.lua's reading of the house in reach (BBB:CraftCutBps), else the common cut.
function steps.cutBps(self)
    local bps = 500
    if callable(self.CraftCutBps) then
        local ok, read = pcall(self.CraftCutBps, self)
        read = ok and tonumber(read) or nil
        if read ~= nil and read == read and read >= 0 and read < 10000 then bps = read end
    end
    return bps
end

--- The house's cut, in basis points, that the vendor floor and every comparison with what a
--- vendor pays assume (steps.cutBps).
function BBB:AHPostVendorCutBps()
    return steps.cutBps(self)
end

-- The vendor floor before the house's grain: on Retail and WoW Forever the least unit price
-- whose proceeds after the house's cut are at least `vendor`, rounded up on the exact share
-- so that no rounding of the cut and no count sold nets under it; elsewhere `vendor` itself,
-- compared before the cut. Nil without a positive vendor price.
function steps.vendorFloor(self, vendor)
    vendor = positiveInt(vendor)
    if not vendor then return nil end
    if not steps.modernRules(self) then return vendor end
    local floor = math.ceil(vendor * 10000 / (10000 - steps.cutBps(self)))
    if floor > moneyCeiling() then floor = moneyCeiling() end
    return floor
end

--- The least unit price this house posts that the vendor floor allows for an item a vendor
--- pays `vendorCopper` for, on the house's grain (steps.vendorFloor), or nil without a
--- positive vendor price.
function BBB:AHPostVendorFloor(vendorCopper)
    local floor = steps.vendorFloor(self, vendorCopper)
    if not floor then return nil end
    local grain = self:AHPostPriceGrain()
    if grain > 1 then floor = math.ceil(floor / grain) * grain end
    return floor
end

-- The min price the player's share of a min buyout makes, and that share exactly. A share
-- that is a discount never forbids one undercut (on a whole-silver house a silver is more
-- than a twentieth of a cheap item), of at least one step of the grain: matching changes the
-- undercut, never the min price.
function steps.buyoutShare(buyout, defaults, grain)
    local exact = math.floor(buyout * defaults.buyoutPercent / 100)
    if defaults.buyoutPercent >= 100 then return exact, exact end
    local step = (grain > 1) and defaults.undercutSilver or defaults.undercut
    local once = buyout - math.max(step, grain)
    if grain > 1 then once = math.floor(once / grain) * grain end
    return (once >= 1 and once < exact) and once or exact, exact
end

-- What a price that follows a fallen market never goes under, in percent: of the held market
-- value, and with none held how far under the held min buyout (the bait step as shipped).
steps.FOLLOW_VALUE_PERCENT = 50
steps.FOLLOW_UNDER_PERCENT = 20

-- Whether a quote's min buyout was read after the row's own reading, to the server's second.
function steps.readSince(self, row, quote)
    local at = type(row.snap) == "table" and row.snap.readAt or nil
    local stamp = callable(self.QuoteFigureStamp) and self:QuoteFigureStamp(quote) or nil
    return at ~= nil and stamp ~= nil and stamp > at
end

-- THE MARKET THAT HAS FALLEN (Retail and WoW Forever, at the player's own house). A held min
-- buyout can be days old. Where the lowest listing of the row's own whole reading, past any
-- bait, stands under `share`, the min price that figure makes, and two or more other sellers
-- stand at it (BBB.SellersAt), that listing is the min buyout now. Never under the vendor
-- floor or the shares above, whatever they sell at; never over a min buyout read since the row
-- was (steps.readSince); and only while the share stands as shipped, since one the player set
-- is their own stop. Answers that listing and the least a post there may ask, on the house's
-- grain; nil where the row is priced as without it.
function steps.fallenTo(self, row, quote, defaults, grain, share)
    local snap = type(row) == "table" and row.snap or nil
    if type(snap) ~= "table" or snap.scope ~= "market" or snap.own or not callable(BBB.SellersAt)
        or defaults.buyoutPercent ~= BBB.AUCTIONING_DEFAULTS.buyoutPercent
        or steps.readSince(self, row, quote) then
        return nil
    end
    local lowest = positiveInt(snap.lowest)
    if not lowest or lowest >= share or BBB.SellersAt(snap.ladder, lowest, grain) < 2 then
        return nil
    end
    local worth, percent = positiveInt(quote.market), steps.FOLLOW_VALUE_PERCENT
    if not worth then worth, percent = quote.buyout, 100 - steps.FOLLOW_UNDER_PERCENT end
    local least = math.ceil(worth * math.max(percent, defaults.floorPercent) / 100)
    local facts = itemFacts(row.itemId, row.noValue)
    local vendor = steps.vendorFloor(self, facts and facts.sellPrice)
    if vendor and vendor > least then least = vendor end
    if grain > 1 then least = math.ceil(least / grain) * grain end
    if lowest < least then return nil end
    return lowest, least
end

-- The rule's own min price for a local row, before the vendor's price and the house's
-- grain, with the name and the instant of the figure that set it: the player's share of
-- the row's value (localReference), and where the held min buyout counts
-- (steps.buyoutFloor), save a far-under one, their share of it where larger
-- (steps.buyoutShare), or of the listing the market has fallen to (steps.fallenTo over
-- `row`, the bag row and its reading). The share never stands over the highest price the
-- house takes at or under `maximum`, the max price. The fourth answer is the share's percent
-- where the min price is exactly that share of the held min buyout; the fifth, that held
-- figure where the row follows a fallen market.
function steps.ruleFloor(self, quote, remembered, defaults, grain, maximum, row)
    local reference, kind, asOf = localReference(quote, remembered)
    if not reference then return nil end
    local minimum = math.floor(reference * defaults.floorPercent / 100)
    local buyout = quote and not quote.buyoutFarUnder and positiveInt(quote.buyout) or nil
    if buyout and steps.buyoutFloor(self) then
        local share, exact = steps.buyoutShare(buyout, defaults, grain)
        local cap = maximum
        if cap and grain > 1 then cap = math.floor(cap / grain) * grain end
        local fallen, least = steps.fallenTo(self, row, quote, defaults, grain, share)
        if fallen and (not cap or least <= cap) then
            local now = math.max(least, (steps.buyoutShare(fallen, defaults, grain)))
            return (cap and now > cap) and cap or now, "buyout", nil, nil, buyout
        end
        if cap and share > cap then share = cap end
        if share > minimum then
            return share, quote.fromScan and "scan" or "buyout", quote.asOf,
                share == exact and defaults.buyoutPercent or nil
        end
    end
    return minimum, kind, asOf
end

-- The least price a listing of the row's reading is offered at for one press
-- (UI/PostSteps.lua): the vendor floor where the rules keep one, and their share of what the
-- row is worth (localReference; half as shipped), on the house's grain, or nil where neither
-- is known. Not the min price: the press is the player's own word for a price under it, which
-- the bar then calls low.
function steps.matchFloor(self, row, quote)
    local defaults, grain = self:AuctioningDefaults(), self:AHPostPriceGrain()
    local reference = localReference(quote, rememberedPrice(self, row))
    local least = reference and math.floor(reference * defaults.floorPercent / 100) or 0
    local facts = defaults.vendorFloor and itemFacts(row.itemId, row.noValue) or nil
    local vendor = steps.vendorFloor(self, facts and facts.sellPrice)
    if vendor and vendor > least then least = vendor end
    if grain > 1 then least = math.ceil(least / grain) * grain end
    return least > 0 and least or nil
end

-- What a row nothing prices says and offers rests on beside its own reading, as part of its
-- reference key: the version's last sighting, and the item's cheapest held price.
function steps.unpricedKey(self, row)
    local seen, at = steps.lastSeen(self, row)
    local any = steps.anyVariant(self, row)
    return (seen and (":seen" .. tostring(seen) .. "@" .. tostring(at)) or "")
        .. (any and (":any" .. tostring(any)) or "")
end

-- What a row's reference is right now, as one comparable word: `fixed` for a price
-- the player typed, `none` where nothing prices it (with what its offer rests on), else the
-- reference's kind and figure, and the min buyout where steps.ruleFloor reads it. A row
-- priced under one key and read under another is re-priced (settleRow).
referenceKeyOf = function(self, row)
    local terms = localTerms[row.identity]
    if terms and positiveInt(terms.unitCopper) then return "fixed" end
    -- The bait setting in force is part of what a kept reading was priced under
    -- (steps.passBait): the switch or its percent moved, the row is priced again.
    local bait = ""
    if callable(self.BaitPercent) then
        local ok, percent = pcall(self.BaitPercent, self)
        bait = ":bait" .. tostring(ok and percent or nil)
    end
    local quote, remembered = steps.rowQuote(self, row), rememberedPrice(self, row)
    local reference, kind = localReference(quote, remembered)
    if not reference then return "none" .. steps.unpricedKey(self, row) .. bait end
    local key = kind .. ":" .. tostring(reference)
    local buyout = quote and not quote.buyoutFarUnder and quote.buyout
    if buyout and steps.buyoutFloor(self) then
        key = key .. ":" .. tostring(buyout) .. (steps.readSince(self, row, quote) and ":since" or "")
    end
    return key .. bait
end

-- What a bag row's floor and max price are measured off right now, for a surface that
-- names it by source and age: `{ kind, quote }` for a market value or a min buyout,
-- `{ kind, at }` for the last post, nil where nothing measures them.
function steps.referenceOf(self, row)
    local quote, remembered = steps.rowQuote(self, row), rememberedPrice(self, row)
    local reference, kind = localReference(quote, remembered)
    if not reference then return nil end
    if kind == "last" then return { kind = kind, at = remembered.at } end
    return { kind = kind, quote = quote }
end

-- The price the competing lowest less the player's undercut comes to, offered to a
-- row nothing else prices: `{ unitCopper, lowestCopper, at }`, or nil. Only off a
-- reading that can support an undercut (the whole listing, own listings excluded —
-- a `partial` or `owner_unknown` lowest may be the player's own), on the grain the
-- house posts, and never under the vendor floor where the rules say so.
local function suggestionFor(self, row, snap)
    if type(snap) ~= "table" or snap.scope ~= "market" then return nil end
    local lowest = positiveInt(snap.lowest)
    if not lowest then return nil end
    local defaults = self:AuctioningDefaults()
    local grain = self:AHPostPriceGrain()
    local undercut = (grain > 1) and defaults.undercutSilver or defaults.undercut
    local unit = lowest - undercut
    if snap.own then
        -- The player's own listing is matched, never undercut (steps.passBait).
        undercut, unit = 0, steps.ownMatch(self, lowest)
    elseif grain > 1 then
        unit = math.floor(unit / grain) * grain
    end
    if defaults.vendorFloor then
        local facts = itemFacts(row.itemId, row.noValue)
        if facts and facts.sellUnread then return nil end
        local floor = steps.vendorFloor(self, facts and facts.sellPrice)
        if floor and unit < floor then
            unit = (grain > 1) and (math.ceil(floor / grain) * grain) or floor
        end
    end
    if unit < grain then unit = grain end
    if unit > moneyCeiling() then return nil end
    return { unitCopper = unit, lowestCopper = lowest, at = snap.at,
        bait = steps.baitNote(snap), undercutCopper = undercut, own = snap.own }
end

-- The min buyout the newest sighting of a row's version saw, or a plain item's, its instant in
-- ServerNow's seconds and whether the player's own scan saw it, or nil: the lane's one read of
-- it, behind the delivery's own read-time chokes. What one seller asked for the version in the
-- player's newest scan prices no row (steps.rowQuote), so here it is that sighting.
function steps.lastSeen(self, row)
    local read = self.PriceVariantLastSeen
    if not callable(read) or (row.priceVariant == nil and steps.versioned(row)) then return nil end
    local ok, seen, at, own = pcall(read, self, row.itemId, row.priceVariant)
    if ok and seen == nil and row.priceVariant ~= nil then
        local quote = steps.quoteFor(self, row.itemId, row.priceVariant)
        if self:QuoteOfOneSeller(quote) then seen, at, own = quote.buyout, quote.asOf, true end
    end
    seen = ok and positiveInt(seen) or nil
    if not seen or type(at) ~= "number" then return nil end
    return seen, at, own == true or nil
end

-- The vendor floor over a figure no rule of the row's measures, in the shape
-- steps.vendorOver reads (`undercut`: what a post there would take off that figure), or nil
-- without a vendor's price or where the posting rules keep no floor; nil and true where his
-- price cannot be read.
function steps.vendorGuard(self, row, undercut)
    local facts = self:AuctioningDefaults().vendorFloor and itemFacts(row.itemId, row.noValue) or nil
    if facts and facts.sellUnread then return nil, true end
    local vendor = facts and facts.sellPrice or nil
    local floor = vendor and self:AHPostVendorFloor(vendor) or nil
    if not floor then return nil end
    return { vendorMinCopper = vendor, minUnitCopper = floor, undercutCopper = undercut }
end

-- What a row nothing prices says in place of an offer where a vendor pays more than the
-- listing its reading found brings (steps.vendorOver): that listing and what the vendor pays, as
-- a skip (applySnapshot). Nil where it is worth posting at, where nobody lists the item (a sale
-- to a merchant cannot be taken back, so an old price sends nothing there: steps.lastSeenOffer),
-- and on the Classic clients; nil too for a listing far under what the version was last seen at
-- (steps.farUnderSeen), where that brings more than the vendor: the listing is no measure of
-- it, and the sighting is the offer, the second answer.
function steps.unpricedVendor(self, row, snap)
    local lowest = snap.scope == "market" and positiveInt(snap.lowest) or nil
    if not lowest then return nil end
    local defaults = self:AuctioningDefaults()
    local undercut = (self:AHPostPriceGrain() > 1) and defaults.undercutSilver
        or defaults.undercut
    local guard = steps.vendorGuard(self, row, snap.own and 0 or undercut)
    local vendor = steps.vendorOver(self, guard, lowest)
    local seen = vendor and steps.farUnderSeen(self, row, lowest) and steps.lastSeenOffer(self, row)
    if seen then return nil, seen end
    return vendor and { lowestCopper = positiveInt(snap.bait and snap.head or lowest),
        minCopper = guard.minUnitCopper, vendorCopper = vendor, at = snap.at } or nil
end

-- The price offered to a row nothing prices where no listing gave one: the min buyout its
-- version's newest sighting saw, or a plain item's, on the house's grain and never under the
-- vendor floor. `{ unitCopper, seenCopper, seenAt, ownScan }` (steps.lastSeen), or nil. An
-- offer like suggestionFor's: the row posts only what the player takes or types. Where a vendor
-- pays more than the sighting brings nothing is on offer, and the second answer is that
-- sighting with what he pays (`vendorCopper`), for the row's line alone (steps.beside).
function steps.lastSeenOffer(self, row)
    local seen, at, own = steps.lastSeen(self, row)
    if not seen then return nil end
    local grain = self:AHPostPriceGrain()
    local unit = seen
    if grain > 1 then unit = math.floor(unit / grain) * grain end
    local guard, unread = steps.vendorGuard(self, row, 0)
    if unread then return nil end
    if guard and unit < guard.minUnitCopper then
        local vendor = steps.vendorOver(self, guard, seen)
        if vendor then
            return nil, { seenCopper = seen, seenAt = at, ownScan = own, vendorCopper = vendor }
        end
        unit = guard.minUnitCopper
    end
    if unit < grain then unit = grain end
    if unit > moneyCeiling() then return nil end
    return { unitCopper = unit, seenCopper = seen, seenAt = at, ownScan = own }
end

-- The min buyout held for the item whatever its version, and the quote it came from, or nil:
-- what a version nothing prices is measured against and named beside, never its price (WoW
-- Forever, at the player's own house, which the held figures describe).
function steps.anyVariant(self, row)
    if row.priceVariant == nil or not steps.foreverClient(self) or steps.goblinHouse(self) then
        return nil
    end
    local quote = steps.quoteFor(self, row.itemId)
    local copper = quote and positiveInt(steps.worthBuyout(quote)) or nil
    if not copper then return nil end
    return copper, quote
end

-- The least share of a version's last sighting its listing is posted at unasked, in percent.
steps.LISTED_SEEN_PERCENT = 70

-- Whether `lowest` stands under that share of what the row's version was last seen at; then the
-- sighting, its instant and whether the player's own scan saw it (steps.lastSeen's).
function steps.farUnderSeen(self, row, lowest)
    local seen, at, own = steps.lastSeen(self, row)
    return seen ~= nil and lowest * 100 < seen * steps.LISTED_SEEN_PERCENT, seen, at, own
end

-- THE PRICE OF A VERSION NOTHING HOLDS ONE FOR, WHERE IT IS LISTED NOW (steps.anyVariant's
-- client and house): the lowest listing of the row's own whole reading, which is of exactly
-- that version, where two or more other sellers stand behind it (one stranger's idea of a price
-- is an offer, however many auctions they put up), the item's cheapest held price does not
-- stand over it, and it is no less than LISTED_SEEN_PERCENT of what the version was last seen
-- at. Answers that listing, the min price (the cheapest held price) and when that was read; nil
-- leaves the listing an offer (suggestionFor). A version the player has posted is priced off
-- that post (localReference) and never comes here.
function steps.listedPrice(self, row)
    local snap = row.snap
    local lowest = type(snap) == "table" and snap.scope == "market" and not snap.own
        and positiveInt(snap.lowest) or nil
    if not lowest or not callable(BBB.SellersFrom) then return nil end
    local any, quote = steps.anyVariant(self, row)
    if not any or lowest < any or BBB.SellersFrom(snap.ladder, lowest) < 2
        or steps.farUnderSeen(self, row, lowest) then
        return nil
    end
    return lowest, any, quote.asOf
end

-- What the line of a row nothing prices names (UI/Auctioning.lua): with nothing on offer, a last
-- sighting a vendor beats and what he pays; beside a version's listing, the last sighting it
-- stands far under; else the item's cheapest held price in any version.
-- `{ kind, copper, quote | ageSeconds, vendorCopper }`, or nil.
function steps.beside(self, row)
    if row.fixedCopper ~= nil or row.snap == nil or row.overMax then return nil end
    local listed = row.state == "ready" and type(row.action) == "table"
        and row.action.basis == "listed"
    if not listed and not (row.state == "deferred" and row.reason == "needs_price") then return nil end
    local lowest = type(row.suggest) == "table" and positiveInt(row.suggest.lowestCopper) or nil
    -- A last-seen offer says where it came from by itself.
    if not listed and row.suggest ~= nil and lowest == nil then return nil end
    local said, seen, at, own, vendor
    if lowest ~= nil and row.priceVariant ~= nil then
        said, seen, at, own = steps.farUnderSeen(self, row, lowest)
    elseif lowest == nil and not listed then
        local _, under = steps.lastSeenOffer(self, row)
        if under then
            said, seen, at, own, vendor = true, under.seenCopper, under.seenAt, under.ownScan,
                under.vendorCopper
        end
    end
    local now = said and callable(BBB.ServerNow) and BBB:ServerNow() or nil
    if type(now) == "number" and now >= at then
        return { kind = "seen", copper = seen, ageSeconds = math.floor(now - at), ownScan = own,
            vendorCopper = vendor }
    end
    local any, quote = steps.anyVariant(self, row)
    return any and { kind = "any", copper = any, quote = quote } or nil
end

-- The row's operation as a WIRE-SHAPED post block — the shape `LocalActionTask`
-- validates, money as attributed `{copper, source}` leaves against the block's own
-- `srcs` legend — and the basis word naming what priced it (`fixed`, `market`,
-- `scan`, `buyout`, `last`, `listed`). Nil and `needs_price` where nothing prices it. After
-- the block and its basis: what the vendor pays where that is the min price, the rules' own
-- max price, the share's percent and the held min buyout steps.ruleFloor names.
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
    local basis, vendorMin, ruleMax, minPercent, followed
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
        local remembered = rememberedPrice(self, row)
        local reference, kind, asOf = localReference(quote, remembered)
        local maximum, minimum, minName, minAsOf, share
        if reference then
            maximum = math.floor(reference * defaults.ceilingPercent / 100)
            minimum, minName, minAsOf, share, followed = steps.ruleFloor(self, quote,
                remembered, defaults, grain, maximum, row)
        else
            reference, minimum, minAsOf = steps.listedPrice(self, row)
            if not reference then return nil, "needs_price" end
            kind, maximum, minName = "listed", reference, "buyout"
        end
        basis = kind
        local shareOf = share ~= nil and minimum or nil
        if defaults.vendorFloor then
            local facts = itemFacts(row.itemId, row.noValue)
            -- A price of these rules could bring less than a vendor whose own cannot be read pays.
            if facts and facts.sellUnread then return nil, "needs_price" end
            local vendor = facts and facts.sellPrice or nil
            local floor = steps.vendorFloor(self, vendor)
            -- At the same figure the vendor floor is the min price as much as the rule's
            -- is, and the row says the vendor's.
            if floor and (floor > minimum
                or (floor == minimum and steps.modernRules(self))) then
                minimum, minName, vendorMin = floor, "vendor", vendor
            end
        end
        if minimum < 1 then minimum = 1 end
        -- The rules' own max price, before the vendor floor raises it (localAction).
        ruleMax = maximum
        if maximum < minimum then maximum = minimum end
        -- On a house that posts whole silver the floor is the first postable figure at
        -- or over it, so the skip, "Use min price" and the post all name one price. The
        -- max price is not lifted with it: a floor the grain puts over the max price
        -- skips the row (AHPostUnitPrice) rather than posting over the max.
        if grain > 1 then minimum = math.ceil(minimum / grain) * grain end
        if minimum < grain then minimum = grain end
        -- The share of the min buyout is named only where it is the min price as posted.
        if shareOf ~= nil and minimum == shareOf and minName ~= "vendor" then minPercent = share end
        local normal = reference
        if normal < minimum then normal = minimum end
        if normal > maximum then normal = maximum end
        minLeaf = leaf(minimum, minName, minName == "vendor" and now or minAsOf)
        maxLeaf = leaf(maximum, kind, asOf)
        normalLeaf = leaf(normal, kind, asOf)
        undercut = (grain > 1) and defaults.undercutSilver or defaults.undercut
    end
    -- A version the key grammar cannot spell rides on the normalized action (localAction).
    local itemKey = "i:" .. tostring(row.itemId)
    if type(row.variant) == "number" then itemKey = itemKey .. ":" .. tostring(row.variant) end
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
    return block, basis, vendorMin, ruleMax, minPercent, followed
end

-- The row's operation, NORMALIZED (money as numbers) the way a plan row's is, with
-- the basis beside it and the wire block it came from. Nil and the word where nothing
-- prices the row.
local function localAction(self, row, quote)
    local block, basis, vendorMin, ruleMax, minPercent, followed = localBlock(self, row, quote)
    if not block then return nil, basis end
    local action = normalizeAction(block)
    if not action then return nil, "validation_failed" end
    action.itemKey.variant, action.itemKey.bagRow = row.variant, true
    action.fixed = basis == "fixed"
    action.basis = basis
    -- What the vendor pays, where that and no figure of the player's is the min price.
    action.vendorMinCopper = vendorMin
    -- The posting rules' own max price, the one the row's words name as the player's: under
    -- `maxUnitCopper` where the vendor floor raised that (steps.vendorRaised).
    action.ruleMaxCopper = ruleMax
    -- The posting rules' share of the min buyout, where the min price is exactly that share.
    action.minBuyoutPercent = minPercent
    -- The held min buyout of a row that follows a fallen market in its place (steps.fallenTo).
    action.followedCopper = followed
    -- A max price measured off one listing (a sweep's or a delivery's min buyout) or off
    -- the last post never cuts a live price short: the row asks (AHPostUnitPrice). Nor
    -- does a version's market value, which is one snapshot's few listings of it.
    action.maxAsks = basis ~= "fixed"
        and (basis ~= "market" or (steps.versioned(row) and steps.modernRules(self)))
    return action, basis, block
end

-- The shape a row with no price yet carries, so its gates and its search can run: a
-- focus is how it gets the one reading that may price it.
local function shapeOnly(row)
    return {
        itemKey = { itemId = row.itemId, variant = row.variant, bagRow = true },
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
-- `read`: the row's quote as the caller already read it (false for none), else nil.
estimateFor = function(self, row, read)
    -- A row listed in full posts nothing more, so it prices nothing either.
    if type(row) ~= "table" or row.state == "blocked" or row.state == "done" then
        return nil
    end
    -- A row whose live reading stands over a max price that asks shows the price on
    -- offer, never a figure no press posts (applySnapshot).
    if row.overMax then return nil end
    -- Nor one whose reading could not be taken, which asks for a price (Retail and WoW
    -- Forever): an empty answer it cannot tell from a failed read prices nothing.
    if row.unread and steps.retailOrForever(self) then return nil end
    -- A version's figure is never the item's quote (steps.rowQuote): its estimate is the
    -- player's price, their last one, or the plan's, and otherwise its own search.
    local quote = read
    if quote == nil then quote = steps.rowQuote(self, row) end
    quote = quote or nil
    local action, basis, taken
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
        -- shorter still, or its floor held it up (steps.heldToFloor), the line says that
        -- instead, so the figure never claims to be a buyout it is not.
        basis = "buyout"
        local undercut = tonumber(action.undercutCopper) or 0
        taken = undercut
        if positiveInt(unit) and type(action.maxUnitCopper) == "number"
            and quote.buyout - undercut > action.maxUnitCopper then
            basis = "ceiling"
        elseif positiveInt(unit) and unit > math.max(1, quote.buyout - undercut) then
            basis = "floor"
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
    if basis == "buyout" or basis == "market" or basis == "ceiling" or basis == "floor" then
        out.quote = quote
    end
    if basis == "ceiling" and steps.vendorRaised(action) then
        out.vendorHeld = steps.vendorHeld(self)
    elseif basis == "floor" and isLocalUid(row.taskUid) then
        out.vendorHeld = steps.vendorSetMin(self, action)
    end
    -- What was taken off the min buyout, so the line never calls a match an undercut.
    if basis == "buyout" then out.undercutCopper = taken end
    if basis == "last" then
        local remembered = steps.rememberedFor(self, row)
        out.at = remembered and remembered.at or nil
    end
    -- A price the player typed posts as typed, under every rule (localBlock); what it
    -- stands under by those rules is said, never applied: the rule's own min price
    -- (steps.ruleFloor) on the house's grain, which is what a skipped row names where no
    -- vendor's price sets its min price, and the vendor price where the rules keep a
    -- post above it and it is not that same figure (`vendorMore` where only the house's
    -- cut puts it under).
    if action.fixed then
        local defaults = self:AuctioningDefaults()
        local under = {}
        local remembered = rememberedPrice(self, row)
        local reference = localReference(quote, remembered)
        local grain = self:AHPostPriceGrain()
        local minimum
        if reference then
            local min, _, _, _, followed = steps.ruleFloor(self, quote, remembered, defaults,
                grain, math.floor(reference * defaults.ceilingPercent / 100), row)
            minimum, out.fallen = min, steps.farFallen(followed, unit, quote)
        end
        if minimum ~= nil and grain > 1 and steps.modernRules(self) then
            minimum = math.ceil(minimum / grain) * grain
        end
        if minimum ~= nil and minimum >= 1 and unit < minimum then under.minCopper = minimum end
        local facts = defaults.vendorFloor and itemFacts(row.itemId, row.noValue) or nil
        local vendor = facts and positiveInt(facts.sellPrice) or nil
        if vendor ~= nil and unit < vendor then
            if vendor ~= under.minCopper then under.vendorCopper = vendor end
        elseif vendor ~= nil and unit < steps.vendorFloor(self, vendor) then
            under.vendorMore = vendor
        end
        if next(under) ~= nil then out.under = under end
    end
    return out
end

-- What the bar warns of where a row follows a fallen market (steps.fallenTo) more than
-- FOLLOW_UNDER_PERCENT under the min buyout it holds: that figure and its quote, else nil.
function steps.farFallen(held, unit, quote)
    if not positiveInt(held) or not positiveInt(unit)
        or unit * 100 >= held * (100 - steps.FOLLOW_UNDER_PERCENT) then
        return nil
    end
    return { copper = held, quote = quote }
end

-- What the vendor pays, where the vendor floor (steps.vendorFloor) is the row's min price
-- and `lowest` less the undercut, on the house's grain, is under it: a post there nets less
-- than a vendor pays once the house takes its cut, which the row's words say in place of a
-- min price the player never set. Nil otherwise, and nil where the house's grain alone
-- lifts the vendor's price to a post that earns more than the vendor pays after the cut:
-- that min price is offered. Retail and WoW Forever only.
function steps.vendorOver(self, action, lowest)
    if not steps.modernRules(self) then return nil end
    local vendor = type(action) == "table" and positiveInt(action.vendorMinCopper) or nil
    local min = vendor and positiveInt(action.minUnitCopper) or nil
    lowest = positiveInt(lowest)
    if not min or not lowest then return nil end
    local grain = self:AHPostPriceGrain()
    local unit = math.max(1, lowest - (tonumber(action.undercutCopper) or 0))
    if grain > 1 then unit = math.floor(unit / grain) * grain end
    if unit >= min then return nil end
    local lifted = (grain > 1) and (math.ceil(vendor / grain) * grain) or vendor
    if lifted * (10000 - steps.cutBps(self)) > vendor * 10000 then return nil end
    return vendor
end

-- Whether the row's min price is the vendor's price the house's whole silver lifted to a
-- post that earns more than the vendor pays after the cut, where steps.vendorOver answered
-- nil for a row under it: its words name that figure as the vendor's price in whole silver,
-- never as a min price the player set. Retail and WoW Forever only.
function steps.vendorSilver(self, action)
    if not steps.modernRules(self) or self:AHPostPriceGrain() <= 1 then return nil end
    return type(action) == "table" and positiveInt(action.vendorMinCopper) ~= nil or nil
end

-- Whether the vendor floor raised the row's max price over the posting rules' own
-- (localBlock): a figure that max price holds is the vendor's (steps.vendorHeld), and the
-- max price the row's words name is the rules' own.
function steps.vendorRaised(action)
    return type(action) == "table" and positiveInt(action.vendorMinCopper) ~= nil
        and type(action.ruleMaxCopper) == "number" and type(action.maxUnitCopper) == "number"
        and action.maxUnitCopper > action.ruleMaxCopper
end

-- What a figure the vendor floor holds is, for its words: `cut` on Retail and WoW Forever,
-- the least price that brings the vendor's after the house's cut (steps.vendorFloor), and
-- `price` elsewhere, the vendor's price itself.
function steps.vendorHeld(self)
    return steps.modernRules(self) and "cut" or "price"
end

-- What a figure held up to a min price the vendor's price set is, for its words (localBlock
-- records `vendorMinCopper` only where the vendor floor, and no figure of the player's, is
-- the min price): `cut` where the house takes copper, the least price that brings the
-- vendor's after the house's cut, and `silver` where it posts whole silver, that price
-- lifted to a whole silver. Nil elsewhere, and on the Classic clients, whose rows keep the
-- min price's own words.
function steps.vendorSetMin(self, action)
    if not steps.modernRules(self) or type(action) ~= "table"
        or positiveInt(action.vendorMinCopper) == nil then
        return nil
    end
    return self:AHPostPriceGrain() > 1 and "silver" or "cut"
end

-- The reading's per-unit prices, cheapest first as its rows arrive ranked, with `unread`
-- naming the indexes of rows whose owner went unread (each may be the player's own, as the
-- head's is weighed): what a row skipped under its min price is offered against
-- (steps.skipOffer).
function steps.unitsOf(result)
    local rows = type(result) == "table" and result.rows or nil
    if type(rows) ~= "table" then return nil end
    local out = { unread = {} }
    for _, entry in ipairs(rows) do
        local count, buyout = tonumber(entry.count) or 0, tonumber(entry.buyoutCopper) or 0
        if count > 0 and buyout > 0 then
            out[#out + 1] = math.floor(buyout / count)
            if entry.hasAllInfo == false then out.unread[#out] = true end
            if #out >= 200 then break end
        elseif entry.hasAllInfo == false then
            -- Unread and unpriced: where it stands is unknown, so nothing past it is listed.
            break
        end
    end
    return out
end

-- What a bag row skipped under its min price is offered in that min price's place: the
-- price its rules would post if the listings under the min price were not there, which
-- is the cheapest listing at or over the min price less the undercut. Answers that listing
-- and the price. Nil where that price would land at or under the min price (as the lowest
-- listing's own does, so a row nothing was passed over for has none), where the max price
-- cuts it or asks, where a row whose owner went unread stands at or over the min price and
-- at or under that listing (it may be the player's own), or where the reading is not the
-- whole listing: the surface then offers the min price. Retail and WoW Forever only.
function steps.skipOffer(self, action, snap)
    if not steps.retailOrForever(self) or type(snap) ~= "table" or snap.scope ~= "market"
        or type(snap.units) ~= "table" then
        return nil
    end
    local min = type(action) == "table" and positiveInt(action.minUnitCopper) or nil
    if not min then return nil end
    local grain = self:AHPostPriceGrain()
    local units, unread = snap.units, snap.units.unread or {}
    for index, unit in ipairs(units) do
        if unit >= min then
            for at = index, #units do
                if units[at] > unit then break end
                if unread[at] then return nil end
            end
            local plain = unit - (tonumber(action.undercutCopper) or 0)
            if grain > 1 then plain = math.floor(plain / grain) * grain end
            local price = self:AHPostPrice(action, { state = "answered", lowest = unit,
                scope = "market" })
            if not positiveInt(price) or price ~= plain or price <= min then return nil end
            return unit, price
        end
    end
    return nil
end

-- How old the min buyout under a waiting bag row may be (steps.heldUnderMin): BootyBayBroker
-- Data's own figure, which the player's sweep does not lead, its daily file's cycle; any
-- other the held verdict's bound. The lane's quote already leaves another player's scan out.
function steps.heldMaxAge(quote)
    if quote.packaged == true and quote.fromScan ~= true then
        return tonumber(BBB.HELD_VERDICT_DATA_MAX_AGE_SECONDS)
    end
    return tonumber(BBB.HELD_VERDICT_MAX_AGE_SECONDS)
end

-- A bag row waiting for its search whose quoted min buyout, undercut, would price under
-- its min price: `{ lowestCopper, minCopper, vendorCopper, vendorSilver, quote }` (the
-- vendor's two as steps.vendorOver and steps.vendorSilver answer them), for display only,
-- and only while that figure is no older than its source allows (steps.heldMaxAge). At the
-- house, never where this visit's owned read is missing or shows the item listed: the
-- delivered min buyout may be the player's own listing, which the live reading leaves out.
-- Away from the house no read is taken, and the row's preview names the figure as its
-- estimate does. Nor, as My auctions' surface.heldVerdicts, where the player posted or
-- cancelled that version at or after the figure was read: the post's search read a newer
-- market, and the figure may count the listing the cancel took down.
function steps.heldUnderMin(self, row)
    if row.state ~= "deferred" or not steps.QUOTE_WAITS[row.reason]
        or row.live ~= nil or not isLocalUid(row.taskUid) or not steps.retailOrForever(self)
        or steps.goblinHouse(self) then
        return nil
    end
    local quote = steps.rowQuote(self, row)
    local lowest = quote and positiveInt(quote.buyout) or nil
    if lowest == nil then return nil end
    local at = callable(self.QuoteFigureStamp) and self:QuoteFigureStamp(quote) or nil
    local now = callable(self.ServerNow) and self:ServerNow() or nil
    local maxAge = steps.heldMaxAge(quote)
    if type(at) ~= "number" or type(now) ~= "number" or not maxAge or now - at > maxAge then
        return nil
    end
    local action = localAction(self, row, quote)
    if type(action) ~= "table" or action.needsPrice or action.fixed
        or not positiveInt(action.minUnitCopper) then
        return nil
    end
    local _, why = self:AHPostPrice(action, { state = "answered", lowest = lowest,
        scope = "market" })
    if why ~= BBB.AH_SKIP_REASON_BELOW_MIN then return nil end
    if steps.visitOpen then
        local listed = listedQuantity(steps.ownedRead(self), row.itemId)
        if listed == nil or listed > 0 then return nil end
    end
    local suffix = 0
    if row.priceVariant ~= nil then
        suffix = callable(self.ItemSuffixOfBonus) and self:ItemSuffixOfBonus(row.priceVariant) or nil
    end
    local posted = self:AHPostLastPostedAt(row.itemId, suffix)
    local cancelled = self:AHPostLastCancelledAt(row.itemId, suffix)
    if (type(posted) == "number" and posted >= at) or (type(cancelled) == "number" and cancelled >= at) then
        return nil
    end
    local vendor = steps.vendorOver(self, action, lowest)
    return { lowestCopper = lowest, minCopper = action.minUnitCopper, vendorCopper = vendor,
        vendorSilver = vendor == nil and steps.vendorSilver(self, action) or nil, quote = quote }
end

-- Whether a vendor pays more for a bag row than the min buyout its price sources hold brings
-- (steps.vendorOver). A held figure, so it is known before the visit has read anything: it orders
-- the list and a price check's searches, and is never the row's verdict. False at a goblin
-- house, whose listings that figure does not describe, and on the Classic clients.
function steps.vendorSays(self, row)
    local action = row.action
    if type(action) ~= "table" or action.fixed or not steps.modernRules(self)
        or steps.goblinHouse(self) then
        return false
    end
    local quote = steps.rowQuote(self, row)
    local buyout = quote and positiveInt(quote.buyout) or nil
    return buyout ~= nil and steps.vendorOver(self, action, buyout) ~= nil
end

-- Whether the stack of a bag row a vendor pays `vendor` for, more than posting it brings, is
-- better kept from him: where the one answer for the stack (BBB:StackSellAdvice) says to
-- disenchant it, or gives a reason for having no word (better than the piece worn, worth more in
-- materials, not read); or where it names no vendor (it is silent on a version nothing prices) and
-- this character's materials from it bring more than the vendor pays. Never a commodity. Read again
-- after a second: it reads the materials' prices. False without either reader, as off WoW Forever.
function steps.betterKept(self, row, vendor)
    if row.bag == nil or not callable(self.CanDisenchant) or not callable(self.DisenchantFigures)
        or not callable(self.StackSellAdvice) then
        return false
    end
    local now, held = steps.kitClock(), row.keeps
    if held ~= nil and now ~= nil and held.vendor == vendor and now >= held.at and now - held.at < 1 then
        return held.better
    end
    local ok, better = pcall(function()
        local breaks = self:CanDisenchant(row.itemId, row.link) == true
        if not breaks and row.commodity == true then return false end
        local advice, why = self:StackSellAdvice(row.itemId, row.bag, row.slot)
        if why ~= nil then return true end
        if advice == "disenchant" or advice == "vendor" then return advice == "disenchant" end
        if not breaks then return false end
        local made = self:DisenchantFigures(row.itemId, row.link)
        local brings = type(made) == "table" and tonumber(made.net or made.floor) or nil
        return brings ~= nil and brings > vendor
    end)
    better = ok and better == true
    row.keeps = now ~= nil and { at = now, vendor = vendor, better = better } or nil
    return better
end

-- ── The commodity verdict, per item, for the visit ─────────────────────────
--
-- The modern house answers commodity-or-item per item, so it is asked once per item
-- identity per visit, about the slot the bag walk found, and kept until the next
-- AUCTION_HOUSE_SHOW or a reload (asking at every sync would walk the bags per item). An
-- unanswered question is not kept.
local commodityVerdicts = {}

commodityOf = function(self, group)
    local cached = commodityVerdicts[group.identity]
    if cached ~= nil then return cached end
    local location = (group.bag ~= nil and group.slot ~= nil)
        and itemLocationFor(group.bag, group.slot) or nil
    local ok, status = pcall(self.AHPostCommodityStatus, self,
        { itemId = group.itemId, variant = group.variant, bagRow = true }, location)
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

-- The stacks the held leveling routes keep (Leveling.lua, WoW Forever), read once a derive,
-- or nil.
function steps.keptStacks(self)
    if not callable(self.LevelingKeptStacks) then return nil end
    local ok, walk = pcall(self.LevelingKeptStacks, self)
    if ok and type(walk) == "table" and type(walk.surplus) == "table" then return walk end
    return nil
end

-- What the held leveling routes still need of `itemId`, 0 for none.
function steps.keepNeed(self, itemId)
    if not callable(self.LevelingKeepCount) then return 0 end
    local ok, need = pcall(self.LevelingKeepCount, self, itemId)
    return ok and type(need) == "number" and need or 0
end

-- What a row may offer of a group: what the plan does not hold, and of a plain item a held
-- leveling route needs, only what is carried past that need; with no reading of the kept
-- stacks the need comes off the total, so no unit it covers is ever offered.
function steps.keepFree(self, keep, group, held)
    if group.kind ~= nil or group.variant ~= nil then return group.total - held end
    local surplus = keep and keep.surplus[group.itemId] or nil
    if type(surplus) ~= "number" then
        local need = steps.keepNeed(self, group.itemId)
        if need < 1 then return group.total - held end
        surplus = math.max(0, group.total - need)
    end
    return math.min(group.total, surplus) - held
end

-- What a row may offer of `total` carried, `held` of them the plan's, read now: the bags are
-- walked for the keep only where a held route needs the row's item at all.
function steps.keptFree(self, row, total, held)
    if row.kind ~= nil or row.variant ~= nil or steps.keepNeed(self, row.itemId) < 1 then
        return total - held
    end
    return steps.keepFree(self, steps.keptStacks(self), { total = total, itemId = row.itemId }, held)
end

-- Why a press lists fewer of a bag row's item than it carries: the keep's own clause.
function steps.keepText(self, row)
    if not callable(self.LevelingKeepText) then return nil end
    local ok, text = pcall(self.LevelingKeepText, self, row.itemId)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- On Retail and WoW Forever a bag row its own reading left aged (armed_stale, behind its
-- refresh) or blocked only because an undercut met a lowest whose owner went unread is priced
-- again from that reading as a ready row is (syncLocalRows).
function steps.pricedAgain(self, row)
    if not steps.retailOrForever(self) then return false end
    if row.state == "armed_stale" then return row.live ~= nil end
    return row.state == "blocked" and row.reason == "client_refused"
        and (row.snap.scope == "owner_unknown" or row.snap.scope == "partial")
end

-- Re-derive the rows the bags make, keeping the plan's rows exactly as they are. Answers
-- how many local rows the queue now holds. A row whose identity is still in the bags
-- keeps its state, its reading and the player's terms, while its count and shape follow
-- the bags; one whose identity left drops, unless a post attempt on it is still being
-- watched. New rows start waiting (`not_priced`), a caged pet and an unnameable variant
-- blocked. The bag rows follow the plan's, most valuable first, then by item id (on Retail
-- and WoW Forever at the visit's first derive only, below).
local function syncLocalRows(self)
    syncDirty = false
    local holds = planHolds()
    local groups, order, lockCount = bagGroups(self)
    steps.heldStacks = lockCount
    local hidden = steps.hiddenIndex(self)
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
        row.lockHidden = steps.lockHides(self, row)
        steps.hideForLock(row)
        -- A task-list row the lock blocked is gated again once the lock hides it no more (a free
        -- stack of its own version stands, or no stack of a good that stacks is locked) and no
        -- press of it would draw on a locked one.
        if row.lockHidden == nil and row.state == "blocked" and row.reason == "player_locked"
            and not steps.heldStop(self, row) then
            setState(self, row, "deferred", "not_priced")
        end
        row.bagShare, row.bagTotal, row.houseKey, row.noValue = nil, nil, nil, nil
        local key, want = planWant(row)
        if key ~= nil then
            if left[key] == nil then left[key] = groups[key] and groups[key].total or 0 end
            -- What the bags hold of the item, which the share is said against (display).
            row.bagTotal = groups[key] and groups[key].total or nil
            row.noValue = groups[key] and groups[key].noValue
            -- A task for the plain item asks the house by the key the client named for
            -- the slot it draws on, as that slot's own row does.
            if groups[key] and not steps.versioned(row) then
                row.houseKey = groups[key].houseKey
            end
            local share = math.min(want, left[key])
            left[key] = left[key] - share
            row.bagShare = share
        end
        -- A press of several draws on what the bags hold now (steps.severalCount).
        if row.have ~= nil and steps.several(row) then
            local found, anchor = pcall(anchorSlot, row.itemId, row.variant, nil, false)
            if found and type(anchor) == "table" then row.have = postableUnits(row, anchor.total) end
        end
    end
    local modern = self:AHPostGeneration() == "modern"
    local locals = {}
    local keep = steps.keptStacks(self)
    for _, key in ipairs(order) do
        local group = groups[key]
        local free = steps.keepFree(self, keep, group, holds[key] or 0)
        if free > 0 and not steps.hiddenIn(hidden, key) then
            local uid = LOCAL_UID_PREFIX .. key
            local row = previous[uid]
            previous[uid] = nil
            local fresh = row == nil
            if fresh then row = { taskUid = uid, identity = key } end
            row.itemId, row.variant, row.kind = group.itemId, group.variant, group.kind
            row.houseKey, row.priceVariant = group.houseKey, group.priceVariant or nil
            row.noValue = group.noValue
            -- The first slot and its own link: the version the row names and hovers.
            row.link = type(group.link) == "string" and group.link or nil
            row.bag, row.slot = group.bag, group.slot
            row.have, row.bagTotal, row.largest = free, group.total, group.largest
            row.planHold = holds[key] or 0
            -- A plan that came to hold more of the item since this row reserved keeps it:
            -- the bag row's share of the ledger shrinks to what it now has free.
            local over = (tonumber(row.reservedUnits) or 0) - free
            if over > 0 then
                local id = identityKey(row.itemId, row.variant)
                reservations[id] = math.max(0, (reservations[id] or 0) - over)
                if reservations[id] == 0 then reservations[id] = nil end
                row.reservedUnits = free
            end
            local facts = itemFacts(group.itemId)
            row.maxStack = facts and facts.maxStack or nil
            row.commodity = nil
            if modern and group.kind == nil then
                row.commodity = commodityOf(self, group)
            end
            row.lockHidden = steps.lockHides(self, row)
            if fresh then steps.letGoPrice(self, row) end
            local terms = localTerms[key]
            row.fixedCopper = terms and positiveInt(terms.unitCopper) or nil
            resolveLocalShape(self, row)
            if fresh then
                if group.kind == "pet" then
                    setState(self, row, "blocked", "adapter_unsupported")
                    row.sentence = label("AH_POST_BLOCK_CAGED_PET",
                        "caged pets are not supported yet; post them by hand")
                elseif group.kind == "unresolved" then
                    setState(self, row, "blocked", "variant_unresolved")
                elseif group.kind == "unaddressable" then
                    -- The game has said which version this is; no house here can be asked
                    -- about it (a bonus list on the legacy house, a key the client would
                    -- not name).
                    setState(self, row, "blocked", "adapter_unsupported")
                    row.sentence = steps.unaddressableText()
                else
                    setState(self, row, "deferred", "not_priced")
                end
            end
            if group.kind == nil then
                -- Bags that now hold enough bring a row their shortage blocked back:
                -- the refusal was about the bags, and the bags moved.
                if not fresh and row.state == "blocked" and (row.reason == "qty_short"
                    or row.reason == "item_absent"
                    or (row.reason == "player_locked" and row.lockHidden == nil)) then
                    setState(self, row, "deferred", "not_priced")
                end
                row.action = localAction(self, row, steps.rowQuote(self, row))
                    or shapeOnly(row)
                -- A standing reading re-prices under whatever moved — the bags, the
                -- defaults, the price sources — with no second search and at the
                -- reading's own age: the figure on the bar is always the post the next
                -- press lists, by the operation as it stands now.
                if not fresh and row.snap ~= nil and (row.state == "ready"
                    or row.state == "skipped"
                    or (row.state == "deferred" and row.reason == "needs_price")
                    or steps.pricedAgain(self, row)) then
                    local aged = row.state == "armed_stale"
                    applySnapshot(self, row, row.snap)
                    if aged and row.state == "ready" then
                        setState(self, row, "armed_stale", "price_stale")
                    end
                elseif not fresh and row.action.fixed and row.state == "ready"
                    and steps.typedAlone(self, row) then
                    steps.priceTyped(self, row)
                end
            end
            steps.hideForLock(row)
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
    -- On Retail and WoW Forever a row keeps the place the visit first gave it, so no
    -- bag event, item answer, delivery or post moves a row the player did not touch: the
    -- visit's first derive ranks by value, the rows a vendor pays more for after all others
    -- (steps.vendorSays), and a row new since then goes after every other (the new ones so
    -- ranked among themselves). A row that left gives its place up.
    local seats = nil
    if steps.retailOrForever(self) then
        seats = steps.rowSeats
        if seats == nil or seats.visit ~= visitStartedAt then
            seats = { visit = visitStartedAt, at = {}, last = 0 }
            steps.rowSeats = seats
        end
    end
    local value, vendor, ranked = {}, {}, {}
    for _, row in ipairs(locals) do
        if seats == nil or seats.at[row.taskUid] == nil then
            local estimate = estimateFor(self, row)
            value[row] = estimate and estimate.rowCopper or 0
            vendor[row] = steps.vendorSays(self, row)
            ranked[#ranked + 1] = row
        end
    end
    local function byValue(a, b)
        if vendor[a] ~= vendor[b] then return vendor[b] end
        if value[a] ~= value[b] then return value[a] > value[b] end
        return tostring(a.taskUid) < tostring(b.taskUid)
    end
    if seats == nil then
        table.sort(locals, byValue)
    else
        table.sort(ranked, byValue)
        local at = {}
        for _, row in ipairs(locals) do at[row.taskUid] = seats.at[row.taskUid] end
        for _, row in ipairs(ranked) do
            seats.last = seats.last + 1
            at[row.taskUid] = seats.last
        end
        seats.at = at
        table.sort(locals, function(a, b) return at[a.taskUid] < at[b.taskUid] end)
    end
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
    steps.boundMemo = nil
    return true
end

-- ── The items the player hid from the bags list (db.profile.auctionHidden) ──
--
-- A plain list of bag-row identities as identityKey writes them, in the order hidden:
-- what the player wrote, so never evicted, refused past its cap and written nil when
-- empty. A hide or a Show again adds or removes its own entries and keeps every other
-- entry in place, one this build cannot read included; a stored value this build cannot
-- write back whole is never written. Read on Retail and WoW Forever alone. Two identities
-- name the same item where the item and the house's suffix (0 the plain item) agree, and
-- the level too where both state one: Retail keys gear by its level, and an entry whose
-- key left the level out still covers every level.

steps.HIDDEN_CEILING = 200
steps.HIDDEN_POSITIONS = 400
steps.HIDDEN_IDENTITY_BYTES = 40

steps.hideText = {
    refused = function()
        return label("AUC_HIDE_REFUSED", "Only an item from your bags can be hidden.")
    end,
    full = function()
        return label("AUC_HIDE_FULL",
            "The hidden list is full. Show one again in Settings first.")
    end,
    unreadable = function()
        return label("AUC_HIDE_UNREADABLE",
            "Your hidden items could not be read. Nothing was changed.")
    end,
}

-- An identity's item id, suffix and the level its key states (nil for none), or nil for
-- text no bag row's identity could be.
function steps.hiddenParts(identity)
    if type(identity) ~= "string" or #identity > steps.HIDDEN_IDENTITY_BYTES then return nil end
    local id, version = identity:match("^(%d+):(.+)$")
    id = positiveInt(tonumber(id))
    if id == nil then return nil end
    local level, suffix = version:match("^(%d+)/(%-?%d+)$")
    if level == nil then suffix = version:match("^%-?%d+$") end
    suffix, level = tonumber(suffix), tonumber(level)
    if suffix == nil then return nil end
    if level == 0 then level = nil end
    return { id = id, suffix = suffix, level = level }
end

function steps.hiddenSame(a, b)
    return a.id == b.id and a.suffix == b.suffix
        and (a.level == nil or b.level == nil or a.level == b.level)
end

function steps.hiddenCap()
    local cap = BBB.StoredBound(BBB.AUCTION_HIDDEN_MAX, steps.HIDDEN_CEILING)
    return math.max(0, math.min(math.floor(cap), steps.HIDDEN_CEILING))
end

-- The stored list: `raw`, every entry in order, `readable`, the ones this build reads
-- (`{ identity, parts }`, each identity once), and `writable`, false where the table holds
-- more than a list this build reads whole. nil and true where it cannot be read at all.
function steps.hiddenStored(self)
    local db = self.db
    local ok, raw = pcall(function() return db.profile.auctionHidden end)
    if not ok then return nil, true end
    if raw == nil then return { raw = {}, readable = {}, writable = true }, false end
    if type(raw) ~= "table" then return nil, true end
    local read, store = pcall(function()
        local n = 0
        while n < steps.HIDDEN_POSITIONS and raw[n + 1] ~= nil do n = n + 1 end
        local keys = 0
        for _ in pairs(raw) do keys = keys + 1 end
        local out = { raw = {}, readable = {}, writable = keys == n }
        local seen = {}
        for i = 1, n do
            local value = raw[i]
            out.raw[i] = value
            local parts = steps.hiddenParts(value)
            if parts ~= nil and not seen[value] and #out.readable < steps.HIDDEN_CEILING then
                seen[value] = true
                out.readable[#out.readable + 1] = { identity = value, parts = parts }
            end
        end
        return out
    end)
    if not read then return nil, true end
    return store, false
end

function steps.storeHidden(self, list)
    local copy = nil
    if #list > 0 then
        copy = {}
        for i = 1, #list do copy[i] = list[i] end
    end
    local db = self.db
    return (pcall(function() db.profile.auctionHidden = copy end))
end

-- The hidden entries by item and suffix, `any` set where there is one; none off Retail
-- and WoW Forever.
function steps.hiddenIndex(self)
    local index = {}
    if not steps.retailOrForever(self) then return index end
    local store = steps.hiddenStored(self)
    for _, entry in ipairs(store and store.readable or {}) do
        local key = ("%.0f:%.0f"):format(entry.parts.id, entry.parts.suffix)
        index[key] = index[key] or {}
        index[key][#index[key] + 1] = entry.parts
        index.any = true
    end
    return index
end

function steps.hiddenIn(index, identity)
    if not index.any then return false end
    local parts = steps.hiddenParts(identity)
    if parts == nil then return false end
    for _, entry in ipairs(index[("%.0f:%.0f"):format(parts.id, parts.suffix)] or {}) do
        if steps.hiddenSame(entry, parts) then return true end
    end
    return false
end

-- Whether a bag row's item is one the player hid.
function steps.rowHidden(self, row)
    return isLocalUid(row.taskUid) and row.kind == nil
        and steps.hiddenIn(steps.hiddenIndex(self), row.identity)
end

-- A row just hidden leaves the queue at once, whatever a build is doing: it gives back
-- what it held, and the build walks past it. A row a post is still open on stays until
-- that post settles.
function steps.dropHidden(row)
    if attempt ~= nil and not attempt.done and attempt.taskUid == row.taskUid then return false end
    releaseRow(row)
    local out = {}
    for _, other in ipairs(queue) do
        if other ~= row then out[#out + 1] = other end
    end
    queue = out
    rowsByUid[row.taskUid] = nil
    if focusedUid == row.taskUid then focusedUid = nil end
    local build = buildRun
    if build ~= nil and type(build.rows) == "table" then
        for i = #build.rows, build.index, -1 do
            if build.rows[i] == row then table.remove(build.rows, i) end
        end
    end
    return true
end

-- The bags' rows follow at the next read, and every surface showing the list hears it.
function steps.hiddenChanged(self)
    syncDirty = true
    if callable(self.PreferenceChanged) then
        pcall(self.PreferenceChanged, self, "auctioning.hidden")
    end
end

--- The items hidden from the bags list, in the order hidden: `{ identity, itemId, suffix,
--- level }` each, `suffix` 0 for the plain item and `level` nil where the entry states
--- none. None off Retail and WoW Forever.
function BBB:AHPostHidden()
    local out = {}
    if not steps.retailOrForever(self) then return out end
    local store = steps.hiddenStored(self)
    for _, entry in ipairs(store and store.readable or {}) do
        out[#out + 1] = { identity = entry.identity, itemId = entry.parts.id,
            suffix = entry.parts.suffix, level = entry.parts.level }
    end
    return out
end

--- Whether the list holds its cap, so a hide would add nothing.
function BBB:AHPostHiddenFull()
    local store = steps.hiddenStored(self)
    return store ~= nil and #store.readable >= steps.hiddenCap()
end

--- The hidden list read once for a walk of the carried bags (BagHighlight.lua's ring and
--- the tooltip's "Auction it"): a function of (bag, slot, itemId, link) answering true where
--- the stack is of an item the player hid, named as its bag row names it (the house's key
--- for the slot, else its link), or nil where nothing is hidden. None off Retail and WoW
--- Forever.
function BBB:AHPostHiddenTest()
    local index = steps.hiddenIndex(self)
    if not index.any then return nil end
    local modern = self:AHPostGeneration() == "modern"
    return function(bag, slot, itemId, link)
        local id = positiveInt(tonumber(itemId))
        if id == nil or id == PET_CAGE_ITEM_ID or type(link) ~= "string" then return false end
        local version, status = variantOf({ link = link, bag = bag, slot = slot }, modern)
        if status ~= "ok" then version, status = steps.linkVersion(link) end
        return status == "ok" and steps.hiddenIn(index, identityKey(id, version))
    end
end

--- Hide a bag row from the bags list for good. Answers true, or nil, the refusal word
--- (`not_local`, `full`, `unreadable`) and the sentence. A task list's row, and a row
--- whose item the game has not named yet, is never hidden.
function BBB:AHPostHide(taskUid)
    if not steps.retailOrForever(self) then
        return nil, "not_local", steps.hideText.refused()
    end
    ensureSynced(self)
    local row = rowsByUid[taskUid]
    local parts = row and steps.hiddenParts(row.identity) or nil
    if not row or not isLocalUid(taskUid) or row.kind ~= nil or parts == nil then
        return nil, "not_local", steps.hideText.refused()
    end
    local store, unreadable = steps.hiddenStored(self)
    if unreadable or not store.writable then
        return nil, "unreadable", steps.hideText.unreadable()
    end
    local present = false
    for _, entry in ipairs(store.readable) do
        if steps.hiddenSame(entry.parts, parts) then present = true end
    end
    if not present then
        if #store.readable >= steps.hiddenCap() then
            return nil, "full", steps.hideText.full()
        end
        local list = store.raw
        list[#list + 1] = row.identity
        if not steps.storeHidden(self, list) then
            return nil, "unreadable", steps.hideText.unreadable()
        end
    end
    steps.dropHidden(row)
    steps.hiddenChanged(self)
    return true
end

--- Show a hidden item on the bags list again: every entry that names it goes. Answers
--- true (an item not hidden too), or nil, the refusal word (`invalid`, `unreadable`) and
--- the sentence.
function BBB:AHPostShowAgain(identity)
    local parts = steps.hiddenParts(identity)
    if parts == nil then return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid() end
    local store, unreadable = steps.hiddenStored(self)
    if unreadable or not store.writable then
        return nil, "unreadable", steps.hideText.unreadable()
    end
    local rest, found = {}, false
    for _, value in ipairs(store.raw) do
        local other = steps.hiddenParts(value)
        if other ~= nil and steps.hiddenSame(other, parts) then
            found = true
        else
            rest[#rest + 1] = value
        end
    end
    if not found then return true end
    if not steps.storeHidden(self, rest) then
        return nil, "unreadable", steps.hideText.unreadable()
    end
    steps.hiddenChanged(self)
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
            "Only an item from your bags takes your own price.")
    end
    if type(terms) ~= "table" then
        return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
    end
    if attempt ~= nil and not attempt.done and attempt.taskUid == taskUid then
        return nil, "in_flight", label("AUC_TERMS_REFUSED_IN_FLIGHT",
            "A post of this item is still being confirmed. Wait for it first.")
    end
    local current = localTerms[row.identity] or {}
    local nextTerms = {}
    for key, value in pairs(current) do nextTerms[key] = value end
    if terms.unitCopper == false then
        nextTerms.unitCopper, nextTerms.priceAt, nextTerms.priceVisit = nil, nil, nil
    elseif terms.unitCopper ~= nil then
        local copper = positiveInt(terms.unitCopper)
        if not copper or copper > moneyCeiling() then
            return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
        end
        local grain = self:AHPostPriceGrain()
        if grain > 1 then copper = math.floor(copper / grain) * grain end
        if copper < 1 then
            return nil, "too_low", label("AUC_TERMS_REFUSED_TOO_LOW",
                "This auction house takes whole silver. Type at least 1 silver.")
        end
        nextTerms.unitCopper, nextTerms.priceAt, nextTerms.priceVisit = copper,
            termsNow(self), visitStartedAt
    end
    if terms.stackSize ~= nil then
        local size = positiveInt(terms.stackSize)
        if not size or size > (row.stackCap or 1) then
            return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
        end
        -- All a commodity has to post, typed in full, is everything again, however many are
        -- carried next time.
        nextTerms.everything = (row.commodity == true and size == (row.stackCap or 1)
            and steps.retailOrForever(self)) or nil
        nextTerms.stackSize = nextTerms.everything == nil and size or nil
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
    steps.boundMemo = nil
    row.fixedCopper = nextTerms.unitCopper
    resolveLocalShape(self, row)
    row.diff = nil
    row.action = localAction(self, row, steps.rowQuote(self, row)) or shapeOnly(row)
    -- A standing reading prices the new terms at once, with no second search: the
    -- reading's own age is kept (`applySnapshot`), so the arming window still bounds
    -- the figure the player now sees.
    if row.snap ~= nil and (row.state == "ready" or row.state == "armed_stale"
        or row.state == "skipped"
        or (row.state == "deferred" and row.reason == "needs_price")
        or steps.pricedAgain(self, row)) then
        applySnapshot(self, row, row.snap)
    elseif steps.typedAlone(self, row) then
        -- A price typed for a row with no reading of its own is priced against no listing
        -- (snapshotPrice), with no search; taken back, the row waits as it did before.
        if row.action.fixed then
            if row.state == "deferred" then
                row.typedFrom = { reason = row.reason, suggest = row.suggest }
            end
            steps.priceTyped(self, row)
        elseif terms.unitCopper == false and current.unitCopper ~= nil then
            local was = row.typedFrom or {}
            row.typedFrom = nil
            setState(self, row, "deferred", was.reason or "not_priced")
            if was.reason == "needs_price" then row.suggest = was.suggest end
        end
    elseif row.state == "deferred" and row.reason == "needs_price"
        and not row.action.needsPrice then
        -- A price typed for a row nothing priced: it waits for the focus's reading.
        setState(self, row, "deferred", "not_priced")
    end
    return true
end

-- On Retail and WoW Forever, a bag row with no reading of its own that a typed price alone
-- prices: one waiting to be read or for the player's price, or one that price made ready.
-- A row its bags or a reservation hold back keeps waiting for them.
steps.TYPED_WAITS = { not_priced = true, needs_price = true, scan_running = true,
    budget_spent = true, price_stale = true }

function steps.typedAlone(self, row)
    if row.snap ~= nil or not self:AHPostRetailOrForever() then return false end
    if row.state == "deferred" then return steps.TYPED_WAITS[row.reason] == true end
    return row.state == "ready" or row.state == "armed_stale"
end

-- The typed price as the row's figure, read against nothing: no listing to undercut or to
-- warn under, and no reading kept on the row.
function steps.priceTyped(self, row)
    applySnapshot(self, row, { state = "empty", scope = "empty", at = frameClock(),
        on = steps.kitClock() })
end

-- Price one row from a search answer, and emit the floor's own receipt when the
-- market moved under the player's minimum.
local function priceRow(self, row, ok, result, reason)
    -- On Retail and WoW Forever a re-read that read nothing, or a bag row's cut short after
    -- its first page, never unprices a row: its state, reading and age stand.
    local current = self:AHPostRetailOrForever()
    local bagRow = isLocalUid(row.taskUid)
    if current and steps.standing(row) and (steps.readNothing(self, ok, reason)
        or (ok == true and bagRow and select(2, lowestOf(result)) == "partial")) then
        row.pricing = nil
        return
    end
    -- A fresh reading retires a latched difference. `row.diff` names the figure the
    -- player agreed to against the one a check computed, and a re-price replaces
    -- both — so a latch that outlived them would hold the row behind an acceptance
    -- press for a difference that no longer exists. Nothing is lost by dropping it:
    -- every check re-runs on the next press and re-latches whatever still stands.
    row.diff = nil
    row.pricing = nil
    -- The row's own reading lands: whatever another search said before it is behind it.
    row.crossed = nil
    -- The figure a press over the price quote agreed to, weighed against this reading
    -- alone (steps.checkFreshness).
    local recheck = row.recheck
    row.recheck = nil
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
    -- Nor is a search past the item's page allowance, which read nothing: a spent budget,
    -- as searchRow treats the visit's, never a market with nobody else selling.
    if not ok and reason == "item_pages_spent" then
        if row.state == "ready" and rowFresh(self, row) and self:AHPostRetailOrForever() then
            return "budget_spent"
        end
        setState(self, row, "deferred", "budget_spent")
        receipt(self, "task_blocked", row.taskUid, { reasonCode = "throttled" })
        return
    end
    if state == "unavailable" then
        -- A bag row keeps the reading as one that could not be taken and asks for a
        -- price (a typed price needs no lowest, applySnapshot); on the modern house the
        -- usual cause is an item nobody sells, whose zero-row answer the search refuses
        -- until this install has proven its query shape.
        if isLocalUid(row.taskUid) then
            row.snap = { state = "unavailable", reason = reason, at = frameClock() }
            return applySnapshot(self, row, row.snap, true)
        end
        -- An answer that never came is no refusal either (Retail and WoW Forever).
        if reason == "timeout" and self:AHPostRetailOrForever() then
            return setState(self, row, "deferred", "not_priced")
        end
        setState(self, row, "blocked", "client_refused")
        -- The search's own sentence where it has one ("this item has variants the
        -- auction house search cannot tell apart"): the wire word stays the block's,
        -- and "the game refused this post" named a post nobody made.
        local said = callable(self.AHSearchRefusalText) and self:AHSearchRefusalText(reason)
            or nil
        if type(said) == "string" then row.sentence = said end
        -- The search's own word, for a surface that words the way past it for posting.
        row.searchReason = type(reason) == "string" and reason or nil
        -- Such a task holds none of the bags' units now (planWant): the bags' rows follow.
        if row.searchReason == "item_key_ambiguous" then syncDirty = true end
        return
    end

    local lowest, scope, cold = lowestOf(state == "empty" and nil or result)
    -- A bag row's read cut short after its first page waits to be read again when picked,
    -- where blocking it would leave it dead for the visit.
    if current and bagRow and ok == true and scope == "partial" then
        return setState(self, row, "deferred", "not_priced")
    end
    row.coldRows = cold
    -- The reading, kept: a local row whose terms the player edits re-prices from it
    -- with no second search, and at the age it was read (applySnapshot). `head` is the
    -- cheapest listing as read and `ladder` what a bait is judged over (steps.passBait).
    row.snap = { state = state, lowest = lowest, scope = scope, cold = cold,
        at = frameClock(), on = steps.kitClock(), readAt = termsNow(self),
        units = steps.unitsOf(state == "empty" and nil or result),
        head = lowest, ladder = steps.ladderOf(state, scope, result) }
    steps.keepReading(self, row, state, lowest, scope,
        (ok == true and type(result) == "table" and result.soldOut == true)
            or (ok ~= true and reason == "own_auction_only"), row.snap.ladder)
    applySnapshot(self, row, row.snap, true)
    -- A live price other than the quote's figure that press agreed to stops on that
    -- difference, accepted on its own press as a recomputed price is (steps.checkPrice).
    local live = row.state == "ready" and row.live or nil
    if recheck ~= nil and live ~= nil and live.unitCopper ~= recheck then
        stopWithDiff(self, row, "price_moved", recheck, live.unitCopper)
    end
end

-- A market reading's price levels, kept where a bait can be judged over them
-- (BaitListing.lua, Retail and WoW Forever); nil on every other client and reading.
function steps.ladderOf(state, scope, result)
    if state == "empty" or scope ~= "market" or not callable(BBB.BaitLevelsOfSearchResult) then
        return nil
    end
    local ok, levels = pcall(BBB.BaitLevelsOfSearchResult, BBB, result)
    return ok and type(levels) == "table" and levels or nil
end

-- The lowest a kept reading is priced against, judged under the setting in force each
-- time the reading is priced: the first price past a bait, else the cheapest listing as
-- read. A bait is not the listing a post undercuts, and it rides the reading
-- (`snap.bait`) for the surface that says what was passed. A reading with no ladder is
-- left as it is.
function steps.passBait(snap)
    if type(snap.ladder) ~= "table" then return end
    local head, bait, own = snap.head, nil, nil
    if positiveInt(head) and callable(BBB.BaitOfLevels) then
        local ok, verdict = pcall(BBB.BaitOfLevels, BBB, snap.ladder)
        if ok and type(verdict) == "table" and positiveInt(verdict.wallCopper)
            and verdict.wallCopper > head then
            bait = verdict
        elseif callable(BBB.BaitSoleOfLevels) then
            -- Past the run nobody but the player sells near their price
            -- (BBB.BaitSoleVerdict): the row is priced at the player's own listing, which
            -- a post matches and never undercuts (BBB:AHPostPrice).
            local okSole, sole = pcall(BBB.BaitSoleOfLevels, BBB, snap.ladder)
            if okSole and type(sole) == "table" and positiveInt(sole.ownCopper)
                and sole.ownCopper > head then
                bait, own = sole, sole.ownCopper
            end
        end
    end
    snap.lowest, snap.bait = own or (bait and bait.wallCopper) or head, bait
    -- `own`: the lowest is the player's own listing. `past`: the first price another
    -- seller holds past the run, false where nobody does (steps.readingLowest).
    snap.own, snap.past = own ~= nil or nil, nil
    if own ~= nil then snap.past = positiveInt(bait.nextCopper) or false end
    snap.baitSetting = steps.baitSetting()
    -- The price past the bait stands on a tier whose owner went unread (it may hold the
    -- account's own units): priced as a reading whose cheapest listing is such a tier,
    -- which an undercut never rests on (BBB:AHPostPrice).
    snap.readScope = snap.readScope or snap.scope
    snap.scope = (bait and bait.wallUnread) and "owner_unknown" or snap.readScope
end

-- The bait setting in force, as one comparable value: the percent, or false where the
-- rule is off or absent.
function steps.baitSetting()
    if not callable(BBB.BaitPercent) then return false end
    local ok, percent = pcall(BBB.BaitPercent, BBB)
    return ok and percent or false
end

-- What a surface says of the bait a reading passed: how many units, how far under, and
-- the cheapest of them.
function steps.baitNote(snap)
    local bait = type(snap) == "table" and snap.bait or nil
    if type(bait) ~= "table" then return nil end
    return { units = bait.units, farUnits = bait.farUnits, percent = bait.percent,
        lowCopper = bait.lowCopper }
end

-- The price a snapshot supports for this row. A price the PLAYER typed is priced
-- against no competing lowest at all — floor, ceiling and normal are that one figure
-- and nothing undercuts it — so a cheaper listing never moves it; the reading's own
-- lowest is kept on the row for the bar's warning.
local function snapshotPrice(self, row, snap)
    local state, lowest, scope, own = snap.state, snap.lowest, snap.scope, snap.own
    if row.action and row.action.fixed then
        state, lowest, scope, own = "empty", nil, "empty", nil
    end
    return self:AHPostPrice(row.action, { state = state, lowest = lowest, scope = scope,
        own = own })
end

-- The sentence a bag row says when the reading behind it could not be taken.
local function unreadText()
    return label("AUC_NEEDS_PRICE_UNREAD",
        "No listings could be read for this item yet. Type the price you want.")
end

-- What decided a live figure: the player's own price (`fixed`), the competing lowest
-- less the undercut (`lowest`), the operation's highest price where that cut the
-- undercut figure short (`ceiling`), its lowest where that held the undercut figure up
-- (`floor`, steps.heldToFloor), or — with nobody else selling — the operation's normal
-- figure (`normal`).
local function liveBasis(action, lowest, price, own)
    if action.fixed then return "fixed" end
    if lowest == nil then return "normal" end
    local undercut = own and 0 or tonumber(action.undercutCopper) or 0
    if type(action.maxUnitCopper) == "number" and lowest - undercut > action.maxUnitCopper
        and price <= action.maxUnitCopper then
        return "ceiling"
    end
    if price > math.max(1, lowest - undercut) then return "floor" end
    return "lowest"
end

-- Turn one reading into the row's figure. `fromSearch` is the search answer's own
-- call; a re-price over a kept reading (a terms edit, a shape the bags moved) is not a
-- new observation, so it emits no receipt and keeps the reading's own instant.
applySnapshot = function(self, row, snap, fromSearch)
    if type(snap) ~= "table" then return end
    steps.passBait(snap)
    local lowest, scope, cold = snap.lowest, snap.scope, snap.cold
    if isLocalUid(row.taskUid) then
        -- A local row's operation is measured off the price sources at the moment it
        -- is priced — never off this reading's lowest, which is the figure it
        -- undercuts (localReference) — and the reference it was measured off is kept,
        -- so a read after that reference moved re-prices it (settleRow).
        row.refKey = referenceKeyOf(self, row)
        local action = localAction(self, row, steps.rowQuote(self, row))
        local unread = snap.state == "unavailable"
        if not action or (unread and not action.fixed) then
            row.action = action or shapeOnly(row)
            local worth, seen = nil, nil
            if not action then worth, seen = steps.unpricedVendor(self, row, snap) end
            if worth then
                -- A vendor pays more than the figure on offer would bring: the row says so,
                -- as a priced row in the same place does, and offers nothing.
                setState(self, row, "skipped", BBB.AH_SKIP_REASON_BELOW_MIN)
                row.skipFigures = worth
                return
            end
            setState(self, row, "deferred", "needs_price")
            if unread then
                row.sentence = unreadText()
                -- Which of the two waits this is, for a surface that words them apart.
                row.unread = true
                if not action then row.suggest = steps.lastSeenOffer(self, row) end
            else
                -- Nothing to measure a price against: the listing's own figure is
                -- OFFERED, else the version's last-seen one, and the row posts only what
                -- the player takes or types.
                row.suggest = seen or suggestionFor(self, row, snap) or steps.lastSeenOffer(self, row)
            end
            return
        end
        row.action = action
    end
    local price, priceReason = snapshotPrice(self, row, snap)
    if not price then
        if priceReason == "needs_price" then
            -- The listing less the undercut stands over a max price that asks: that
            -- figure is OFFERED, as it is to a row nothing prices, and the row posts only
            -- what the player takes or types.
            setState(self, row, "deferred", "needs_price")
            row.overMax = { lowestCopper = positiveInt(lowest), at = snap.at,
                maxCopper = positiveInt(row.action.ruleMaxCopper)
                    or positiveInt(row.action.maxUnitCopper), bait = steps.baitNote(snap),
                own = snap.own }
            row.suggest = suggestionFor(self, row, snap)
            return
        end
        if priceReason == BBB.AH_SKIP_REASON_BELOW_MIN then
            setState(self, row, "skipped", priceReason)
            -- A bag row keeps what it measured — the listing it would have undercut
            -- and the player's own lowest price that figure fell under — so its line
            -- can say so, and that a typed price (which no rule moves) posts it. The
            -- row itself still shows the estimate it would post at by the sources. A
            -- floor the house's grain put over the max price keeps the max price too,
            -- with a listing or without one, and names the rules' own max price; a min price
            -- the vendor's price set is named as that.
            local action = row.action
            if isLocalUid(row.taskUid) and type(action) == "table"
                and positiveInt(action.minUnitCopper) then
                local max = action.maxUnitCopper
                local over = type(max) == "number" and max < action.minUnitCopper
                if positiveInt(lowest) or over then
                    -- The line names the lowest listing: with a bait passed, the bait's own.
                    local figures = { lowestCopper = positiveInt(snap.bait and snap.head or lowest),
                        minCopper = action.minUnitCopper,
                        maxCopper = over and (positiveInt(action.ruleMaxCopper) or max) or nil,
                        vendorCopper = not over and steps.vendorOver(self, action, lowest) or nil,
                        minPercent = not over and action.minBuyoutPercent or nil,
                        at = snap.at }
                    if figures.vendorCopper == nil then
                        figures.vendorSilver = steps.vendorSilver(self, action)
                    end
                    if not over and figures.vendorCopper == nil then
                        figures.nextCopper, figures.offerCopper = steps.skipOffer(self, action, snap)
                    end
                    row.skipFigures = figures
                end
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

    -- The post this row's next press lists, which is what the figure describes: one stack
    -- on the item paths (AUC-D5), the collapsed `stackSize x numStacks` on a commodity
    -- (AUC-D9), and no more than a task-list row still owes (pressQuantity). The commodity
    -- status is the client's own live reading, contained, since this runs inside a search
    -- answer's callback.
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
        -- The same instant on the press's own clock (rowFresh).
        readOn = snap.on,
        unitCopper = price,
        quantity = quantity,
        totalCopper = price * quantity,
        coldRows = cold,
        -- What decided the figure, for the line that names its source: the player's
        -- own price, the competing lowest less the undercut, or — with nobody else
        -- selling — the operation's normal figure.
        basis = liveBasis(row.action, snap.own and steps.ownMatch(self, lowest) or lowest, price,
            snap.own),
        -- The lowest is the player's own listing, matched and never undercut (steps.passBait).
        own = snap.own,
        -- The undercut the operation carries, as the player set it: a line names this
        -- amount, never what the house's grain took off the price besides it.
        undercutCopper = snap.own and 0 or tonumber(row.action.undercutCopper) or 0,
        -- What the operation was measured off (a bag row's `market`, `buyout`,
        -- `scan`, `last`), for the line that names a figure the ceiling decided.
        reference = row.action.basis,
        -- A competing listing under the player's own price: a warning the bar says,
        -- never a substitution.
        cheaperCopper = (row.action.fixed and positiveInt(snap.head or lowest) ~= nil
            and (snap.head or lowest) < price) and (snap.head or lowest) or nil,
        -- The bait the reading passed, where the figure is the first price past it less
        -- the undercut: how many units and how far under, for the line that says so.
        bait = steps.baitNote(snap),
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
        -- On Retail and WoW Forever a re-read refused over a reading of the row's own ends
        -- the re-read and keeps the reading, its state and its age, whatever that age.
        if self:AHPostRetailOrForever() and steps.standing(row) then
            if done then done(false, why or "throttled") end
            return false, sweepRunning(self) and "scan_running" or "budget_spent"
        end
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
    -- This row's latest search: on Retail and WoW Forever one a newer search for the same
    -- row took the slot from leaves the row, its reading and `pricing` to that newer one.
    row.searchSeq = (row.searchSeq or 0) + 1
    local seq = row.searchSeq
    local kept = nil
    local started = self:AHSearch({
        itemId = row.itemId,
        -- The row's variant goes with its id, so the search's one identity rule
        -- ("one rule, one word, both lanes") runs for a post too: a legacy query for
        -- the base name matches no suffixed listing at all, and read as an empty
        -- house it priced a random-suffix item at its normal figure beside cheaper
        -- listings of the very same suffix. A bag row the modern house keys carries
        -- that key instead, which addresses its one version.
        suffixId = row.houseKey == nil and row.variant or nil,
        houseKey = row.houseKey,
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
            local superseded = row.searchSeq ~= seq and self:AHPostRetailOrForever()
            if not superseded then kept = priceRow(self, row, searchOk, result, searchReason) end
            if self:AHPostRetailOrForever() then steps.repaintSoon(self) end
            if done then
                if preempted then done(false, searchReason, superseded) else done(true, nil) end
            end
        end,
    })
    if not started and not handled then
        handled = true
        priceRow(self, row, false, nil, "adapter_disabled")
        if done then done(true, nil) end
    end
    -- A re-read refused over a reading it kept, said as the visit's spent budget is.
    if kept == "budget_spent" then return false, kept end
    return true
end

-- A search that ended with no answer (a timeout, a cancel) fires no client event a surface
-- repaints on, so every end of a posting search asks the surfaces for one repaint on the next
-- frame: the bar and the row's line then state the row as it now stands.
function steps.repaintSoon(self)
    if steps.repaintOwed or not callable(self.AuctioningRefresh) then return end
    steps.repaintOwed = true
    local function go()
        steps.repaintOwed = nil
        pcall(BBB.AuctioningRefresh, BBB)
    end
    if not (callable(BBB.ClientAfter) and BBB.ClientAfter(0, go)) then go() end
end

local buildNext
-- Defined with the focus below, and called by the build before it.
local rowGates, prewarmNext

-- A task row the bags moved under since the build gated it passes its gates again before its
-- search (Retail and WoW Forever): one they no longer stock gives its reservation back and
-- reads as the gates say, short or absent, and costs no search.
function steps.leftBags(self, row)
    if not buildRun.bagsMoved or isLocalUid(row.taskUid) or not steps.retailOrForever(self) then
        return false
    end
    releaseRow(row)
    return not rowGates(self, row)
end

-- A row is searched only over the stock it holds (Retail and WoW Forever): one whose reading
-- gave its share back (a re-read row skipped or blocked as the build kept it) passes its gates
-- again first, and one the stock no longer covers reads as the gates say and costs no search.
function steps.unheld(self, row)
    if row.reservedUnits ~= nil or not steps.retailOrForever(self) then return false end
    return not rowGates(self, row)
end

-- A row the build stops short of keeps what it stood on (Retail and WoW Forever): a reading of
-- its own, its line and what it offers. Any other row waits as the stop says.
function steps.unreached(self, row, state, reason)
    if steps.retailOrForever(self) and steps.standing(row) then return end
    setState(self, row, state, reason)
end

buildNext = function(self)
    if not buildRun or not buildRun.running then return end
    if steps.retailOrForever(self) then ensureSynced(self) end
    local row = buildRun.rows[buildRun.index]
    -- A row the player hid or locked since the build began costs no search, nor one the bags no
    -- longer make (ensureSynced re-derives them under a build on Retail and WoW Forever).
    while row ~= nil and (steps.rowHidden(self, row) or steps.lockedOut(row)
        or (steps.retailOrForever(self) and rowsByUid[row.taskUid] ~= row)
        or steps.leftBags(self, row) or steps.unheld(self, row)) do
        buildRun.index = buildRun.index + 1
        row = buildRun.rows[buildRun.index]
    end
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
            steps.unreached(self, buildRun.rows[index], "deferred", waiting)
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
            steps.unreached(self, buildRun.rows[index], "deferred", "not_priced")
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
    searchRow(self, row, "P0b", function(ran, _, superseded)
        if not ran then
            -- The shared rule refused, or another search took the slot (the row is
            -- then waiting, `not_priced`; a focus's own search for it still prices
            -- it). Every remaining row inherits that state, and no timer retries:
            -- reopening the auction house, or a focus on the row, is next — a build
            -- that searched on would take the slot back from the search that just took it.
            local state, reason = row.state, row.reason
            if superseded then state, reason = "deferred", "not_priced" end
            for index = buildRun.index, #buildRun.rows do
                steps.unreached(self, buildRun.rows[index], state, reason)
            end
            buildRun.running = false
            buildRun.reason = reason
            return
        end
        buildNext(self)
    end)
end

-- ── What each task has listed (db.global.ahActions.listed) ──────────────────
--
-- A task's running total of listed units, per revision, in the saved store: the server
-- keeps the highest progress it is told, so a total that restarted at a /reload would
-- under-report and re-offer the task. The plan's own `progress.qty` is not that total:
-- the server keeps one figure per task uid across revisions, so a recompile for the
-- units still owed carries the earlier revision's progress. What a row offers and when
-- its task completes come from this device's saved total alone; the plan's figure is
-- only the floor of the progress a result reports (settleAttempt).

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
-- over unchanged where its task survives as it was (steps.keeps), so a plan refresh does
-- not throw away a row mid-post. `lazy` is a read between builds: a task the choke
-- refuses only because the auction house is shut is left out rather than shown
-- blocked — away from the house the list is a preview of the bags — and the second
-- answer says the mint was incomplete, so the next read with the house open mints it.
-- A lazily minted row that will post waits `not_priced`; a build's rows take their
-- state from its own gates and searches, as they always did.
-- The item a task names, off its identity half (no money in it, answered whatever the
-- task's window or family switch says), for a row the choke handed no block. DISPLAY
-- ONLY, as `row.displayItemId`: `row.itemId` sizes bags, searches and remembers terms,
-- and a row with no block does none of those.
local function displayIdentity(self, row, taskUid)
    if not callable(self.WorkflowTaskIdentity) then return end
    local ok, identity = pcall(self.WorkflowTaskIdentity, self, taskUid)
    if not ok or type(identity) ~= "table" then return end
    local itemId = parseItemKey(identity.itemKey)
    if itemId ~= nil then row.displayItemId = itemId end
    if row.qty == nil then row.qty = positiveInt(tonumber(identity.qty)) end
end

-- Whether a row carried over still shows the task the plan now holds: its revision, and
-- its content, which a re-delivered plan can change under the same revision. A row minted
-- from a block is kept only while the choke still hands one of the same shape.
function steps.keeps(self, kept, task)
    if kept == nil or kept.preview or kept.taskRevision ~= task.revision then return false end
    if kept.title ~= task.title or kept.scopeKind ~= task.scopeKind
        or kept.scopeValue ~= task.scopeValue then
        return false
    end
    if kept.shape == nil then return true end
    local block = self:WorkflowActionTask(task.taskUid)
    local action = block and normalizeAction(block) or nil
    return action ~= nil and steps.shapeOf(action) == kept.shape
        and (task.requestedQty or action.qty) == kept.qty
end

local function mintPlanRows(self, keep, lazy)
    local rows, complete = {}, true
    if not callable(self.WorkflowTasks) then return rows, complete end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return rows, complete end
    local marketKey = self:AHPostMarketKey()
    for _, task in ipairs(tasks) do
        if task.kind == "post" then
            local kept = keep and keep[task.taskUid] or nil
            if steps.keeps(self, kept, task) then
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
                    if kept ~= nil and kept.preview and kept.taskRevision == task.revision then
                        row = kept
                    else
                        -- Away from the house the task is SHOWN, as a preview: named
                        -- from its identity, with its own quantity, and with no price, no
                        -- press and no search (it carries no block). It holds the bag
                        -- units its task has not yet listed at this revision, never
                        -- `posted`, which would read a part-listed task as done. The next
                        -- read with the house open mints it for real.
                        row.preview = true
                        displayIdentity(self, row, task.taskUid)
                        row.listedPrior = listedSoFar(self, task.taskUid, task.revision)
                        setState(self, row, "blocked", "house_closed")
                    end
                elseif lazy and elsewhere then
                    -- Another realm's or another character's task is not about these
                    -- bags: between builds it is left out rather than listed blocked
                    -- on every character the account plays. A build still lists it,
                    -- blocked with its own word, for the player who asked.
                    row = nil
                elseif not block then
                    -- Refused (posting switched off, a neutral house): still named, so
                    -- the player can tell which task waits.
                    displayIdentity(self, row, task.taskUid)
                    row.listedPrior = listedSoFar(self, task.taskUid, task.revision)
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
                        row.shape = steps.shapeOf(action)
                        row.itemId = action.itemKey.itemId
                        row.variant = action.itemKey.variant
                        row.stackSize = action.stackSize
                        row.numStacks = action.numStacks
                        row.qty = row.qty or action.qty
                        -- What the task has listed at this revision already, in an
                        -- earlier visit or before a reload: the row offers the rest.
                        local listed = listedSoFar(self, task.taskUid, task.revision)
                            + steps.awayUnits(task.taskUid, task.revision)
                        if listed > 0 then row.posted = listed end
                        -- A run of several followed from the visit before was of single items.
                        if steps.awayRun ~= nil and steps.awayRun.taskUid == task.taskUid then
                            row.commodity = false
                        end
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
-- visit), then re-derive the bags' rows when anything they are sized by moved. A running
-- build owns the plan's rows until it settles, and elsewhere than Retail and WoW Forever the
-- bags' rows too.
ensureSynced = function(self)
    if buildRun ~= nil and buildRun.running then
        -- On Retail and WoW Forever a build runs on past the player's pick, so the bags' rows
        -- and every row's share of the bags follow a bag event under it (buildNext passes a
        -- row that left); the plan's rows are minted again once it settles.
        if syncDirty and steps.retailOrForever(self) then
            syncLocalRows(self)
            buildRun.bagsMoved = true
        end
        return false
    end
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
            local was = keep[row.taskUid]
            if was ~= row then
                changed = true
                -- A row minted in its place gives back the stock the old one held, and keeps
                -- what it listed and the cap its posts hold, as a build's does.
                if was ~= nil then
                    releaseRow(was)
                    if was.taskRevision == row.taskRevision
                        and (tonumber(was.posted) or 0) > (tonumber(row.posted) or 0) then
                        row.posted = was.posted
                    end
                    row.capHolds = was.capHolds
                end
            end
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
    if syncDirty then syncLocalRows(self) end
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
    -- On Retail and WoW Forever a press keeps this visit's readings still inside the window,
    -- so a second press searches the rows the first could not reach (steps.readingStands);
    -- a reading that leaves its row unpostable is shown again and read again, after the rows
    -- that have none.
    local standing = nil
    if steps.retailOrForever(self) then
        standing = {}
        for _, row in ipairs(queue) do
            if steps.readingStands(self, row) or (row.snap == nil and steps.standing(row)) then
                standing[row.taskUid] = steps.heldPrice(row)
            end
        end
    end
    -- Except what the plan's rows listed this visit: the bags say nothing about a task's
    -- own share, so a re-minted row carries what went out (a refused post already gave
    -- its count back), at the same revision only, since a revised task is a new ask. And
    -- the cap its posts still hold (capLeft), at any revision: those listings are on the
    -- house whatever the task now asks.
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
    syncLocalRows(self)
    if #queue == 0 then return false, "no_tasks" end

    -- The pre-search gates, in one pass and in the queue's order, so the reservation
    -- ledger is filled by the rows the player sees first.
    local searchable, rereads, awaiting, kept = {}, {}, false, 0
    for _, row in ipairs(queue) do
        if row.action then
            local resolved = rowGates(self, row)
            local held = resolved and standing ~= nil and standing[row.taskUid] or nil
            if held ~= nil and steps.heldFits(held, row) then
                if held.snap ~= nil then
                    row.snap = held.snap
                    applySnapshot(self, row, row.snap)
                    if row.state == "ready" or row.state == "armed_stale" then
                        resolved, kept = false, kept + 1
                    else
                        resolved = false
                        rereads[#rereads + 1] = row
                    end
                elseif type(row.action) == "table" and row.action.fixed then
                    row.typedFrom = held.typedFrom
                    steps.priceTyped(self, row)
                    resolved, kept = false, kept + 1
                end
            end
            if resolved then searchable[#searchable + 1] = row end
            if row.state == "deferred" and row.reason == "owned_unread" then
                awaiting = true
            end
        end
    end

    -- The build's searches go first to the rows the price quote cannot make Ready, so a
    -- press that reaches its ceiling leaves unsearched only rows that show a figure already,
    -- and after both to the ones a vendor pays more for by the held figures.
    if steps.retailOrForever(self) then
        local quoted, vendor, order = {}, {}, {}
        for _, row in ipairs(searchable) do
            if steps.vendorSays(self, row) then
                vendor[#vendor + 1] = row
            elseif steps.quoted(self, row) then
                quoted[#quoted + 1] = row
            else
                order[#order + 1] = row
            end
        end
        for _, rows in ipairs({ quoted, vendor, rereads }) do
            for _, row in ipairs(rows) do order[#order + 1] = row end
        end
        searchable = order
    end

    local _, _, remaining = self:WorkflowSearchBudget()
    local ceiling = math.max(0, math.floor(tonumber(BBB.AH_QUEUE_BUILD_MAX_ITEMS) or 40))
    if type(remaining) == "number" and remaining < ceiling then ceiling = remaining end

    if #searchable == 0 and kept == 0 then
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
-- refusal, the bags, the reservation ledger and the account's own posting cap. A
-- focus re-runs them on a row the build deferred. Answers whether the row is
-- searchable.
rowGates = function(self, row)
    local action = row.action
    if not action then return false end
    -- A task listed in full this visit costs no search and holds no stock.
    if listedInFull(row) then
        setState(self, row, "done", "task_listed")
        return false
    end
    if steps.awayHolds(row) then
        setState(self, row, "deferred", "throttled")
        return false
    end

    -- Every caged pet auctions as one item id, and the wire's key tuple has one id
    -- cell — so silence here would conflate species in the search, in the render
    -- and in the post-observation diff alike.
    if row.itemId == PET_CAGE_ITEM_ID or action.itemKey.battlePetSpeciesID ~= nil then
        setState(self, row, "blocked", "adapter_unsupported")
        row.sentence = label("AH_POST_BLOCK_CAGED_PET",
            "caged pets are not supported yet; post them by hand")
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

    local anchor, anchorReason, anchorSentence = anchorSlot(row.itemId, row.variant, nil,
        isLocalUid(row.taskUid))
    if not anchor then
        setState(self, row, "blocked", anchorReason or "item_absent")
        if anchorSentence then row.sentence = anchorSentence end
        return false
    end
    if steps.heldStop(self, row, anchor) or steps.lockHides(self, row) then
        setState(self, row, "blocked", "player_locked")
        row.sentence = steps.otherStackText()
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
        local holds = planHolds()[row.identity] or 0
        local have = steps.keptFree(self, row, anchor.total, holds)
        if have < 0 then have = 0 end
        row.have = have
        if have < action.stackSize then
            setState(self, row, "blocked", "qty_short")
            if have < anchor.total - holds then row.sentence = steps.keepText(self, row) or row.sentence end
            return false
        end
        local key = identityKey(row.itemId, row.variant)
        local reserve = action.stackSize * action.numStacks
        if reserve > have then reserve = have end
        reservations[key] = (reservations[key] or 0) + reserve
        row.reservedUnits = reserve
        return true
    end
    -- What the bags hold for this task, less what its operation keeps back and what a held
    -- leveling route still needs.
    row.have = postableUnits(row, anchor.total)
    local routeFree = steps.keptFree(self, row, anchor.total, 0)
    local routeKept = routeFree < row.have
    if routeKept then row.have = routeFree > 0 and routeFree or 0 end
    -- What the task still owes, and so what its next stack is: a task that listed
    -- part of itself this visit needs no more than that part, from the bags or the cap
    -- (the press lists no more either, `steps.checkBags`).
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
        -- Measured against what ONE press lists: a stack on the item paths (every stack
        -- under multisell), and on a commodity the whole rest in one call (AUC-D9), as
        -- `steps.checkCap` measures it; the client's own reading, as the press takes it.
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
        if held == 0 then
            setState(self, row, "blocked", "qty_short")
            if routeKept then row.sentence = steps.keepText(self, row) or row.sentence end
        end
        return false
    end
    local reserve = wanted
    if reserve > free then reserve = free end
    reservations[key] = held + reserve
    row.reservedUnits = reserve
    return true
end

--- A read-only view of the queue, for the surface, `/bbb probe` and the harness.
function BBB:AHPostQueueState()
    ensureSynced(self)
    local counts = { ready = 0, deferred = 0, blocked = 0, skipped = 0, armed_stale = 0 }
    local pricing, localCount, throttled = 0, 0, 0
    -- A row the gate turned back is THROTTLED only while that gate is still shut and
    -- being waited on. Once it reopens the row is simply waiting to be picked again,
    -- and a flag that outlived the gate made every later query anybody sent — the
    -- owned read, a cancel scan, a shopping search — read as this tab throttling.
    local gateShut = callable(self.AHGateWaiting) and self:AHGateWaiting() == true
    -- Likewise a row deferred for the market sweep, once no sweep runs (finished, or the
    -- player paused it): it waits to be priced, as a stopped build's rows do, rather than
    -- saying a scan is running. The scanner is asked only where something waits on it.
    local swept = nil
    if buildRun ~= nil and buildRun.reason == "scan_running" then
        swept = not sweepRunning(self)
        if swept then buildRun.reason = nil end
    end
    -- A row the item lock hides is in no count (steps.lockHides).
    local shown = 0
    for _, row in ipairs(queue) do
        if row.state == "deferred" and row.reason == "scan_running" then
            if swept == nil then swept = not sweepRunning(self) end
            if swept then setState(self, row, "deferred", "not_priced") end
        end
        if row.throttled and not gateShut then row.throttled = nil end
        if not steps.lockedOut(row) then
            shown = shown + 1
            if row.pricing then pricing = pricing + 1 end
            if row.throttled then throttled = throttled + 1 end
            if isLocalUid(row.taskUid) then localCount = localCount + 1 end
            -- Bucketed, never indexed raw: a row the build has not reached carries no state,
            -- and `counts[nil]` raises in 5.1. `unqueued` is a tally bucket, not a row state.
            local state = row.state or "unqueued"
            counts[state] = (counts[state] or 0) + 1
        end
    end
    local _, ceiling, remaining = self:WorkflowSearchBudget()
    return {
        rows = shown,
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
        -- Whether the lane's own visit has begun: a surface may hear the house open first.
        visit = steps.visitOpen == true,
        budgetCeiling = ceiling,
        budgetRemaining = remaining,
        postCalls = postCalls,
        foreignRefusals = foreignRefusals,
        observing = attempt ~= nil and not attempt.done,
        pending = #self:AHPostPending(),
    }
end

--- What the item lock keeps off the lists (Retail and WoW Forever): `stacks`, how many
--- carried stacks a list would offer but for the lock, and `items`, `{ itemId, link }` each,
--- the goods whose free stacks are off them too for a locked stack beside them. None where
--- the lock did not load.
function BBB:AHPostLockHidden()
    local out = { stacks = 0, items = {} }
    ensureSynced(self)
    out.stacks = tonumber(steps.heldStacks) or 0
    local seen = {}
    for _, row in ipairs(queue) do
        local id = row.itemId or row.displayItemId
        if row.lockHidden == "stack" and steps.lockedOut(row) and id ~= nil and not seen[id] then
            seen[id] = true
            out.items[#out.items + 1] = { itemId = id, link = row.link }
        end
    end
    return out
end

-- ── Focus and the pre-warm ──────────────────────────────────────────────────

-- Give a row the focus, price it if it has none, and pre-warm the next one.
--
-- Advancing focus is UI guidance, which the assisted-execution boundary permits;
-- what it never does is arm a button. Answers whether the focus moved, and the
-- refusal word where it did not.
function BBB:AHPostFocus(taskUid, opts)
    ensureSynced(self)
    local row = rowsByUid[taskUid]
    if not row then return false, "validation_failed" end
    if steps.lockedOut(row) then return false, "player_locked" end
    row.armSpent = nil
    steps.asked = taskUid
    -- A row that will not post takes no focus: the lane's focus is work in flight
    -- (`AHPostQueueState().focusUid`), and a blocked, skipped or done row is none, so
    -- the row the player last focused keeps it (or the queue stays idle).
    if row.state == "blocked" or row.state == "skipped" or row.state == "done" then
        if row.state == "skipped" and type(opts) == "table" and opts.picked == true then
            steps.readSkipped(self, row)
        end
        return false, row.reason
    end
    focusedUid = taskUid
    -- `price = false` is a focus with nothing to search against — the auction house
    -- is shut and the list is a preview — so the row is selected and nothing else.
    if type(opts) == "table" and opts.price == false then return true, nil end
    -- The row's own search is still out: it prices the row, and another would only take
    -- its slot (Retail and WoW Forever; the other clients search again).
    local current = self:AHPostRetailOrForever()
    -- What a task's posting limit leaves is measured again for the pick, so its press stops only
    -- on a fall the bar has not shown (steps.checkCap).
    if current and row.capRemaining ~= nil and row.diff == nil then
        row.capRemaining = capLeft(self, row, row.action.postCapQty) or row.capRemaining
    end
    if row.pricing and current then return true, nil end
    -- A row no build has gated holds no stock yet (a row minted between builds, or
    -- one the bags made): its gates run now, before it costs a search.
    if row.action and row.reservedUnits == nil and row.state ~= "ready"
        and row.state ~= "armed_stale" then
        if not rowGates(self, row) then return false, row.reason end
    end
    -- `reread`: search again whatever the reading's age (a Refresh, or the advance onto the
    -- next stack of the item just posted, whose own listing the reading predates), on Retail
    -- and WoW Forever. Otherwise a row is read only with no reading of its own from this
    -- visit or one past the window (rowFresh).
    local reread = current and type(opts) == "table" and opts.reread == true
    local needsPrice = reread or row.state ~= "ready" or not rowFresh(self, row)
    if needsPrice then
        -- No pre-warm behind a search that lost its slot: the search that took it is
        -- the player's newer one, and the next row's would take it back.
        local _, kept = searchRow(self, row, "P0", function(ran)
            if ran and BBB.AH_POST_PREWARM_ENABLED then prewarmNext(BBB) end
        end)
        -- A re-read refused over a reading it kept: the focus moved, and the third answer
        -- says why nothing was read (`budget_spent` or `scan_running`).
        return true, nil, kept
    end
    if BBB.AH_POST_PREWARM_ENABLED then prewarmNext(self) end
    return true, nil
end

-- The player's own pick of a skipped row reads it again once its reading is older than the
-- kit's bound (Retail and WoW Forever): no Post stands over such a row, so the read takes no
-- click from the player. The focus follows only a reading that leaves the row postable, and
-- only while no other row was asked for since.
function steps.readSkipped(self, row)
    if row.pricing or not self:AHPostRetailOrForever() then return false end
    local snap, kit = row.snap, steps.kitClock()
    local on = type(snap) == "table" and tonumber(snap.on) or nil
    local bound = tonumber(type(self.UI) == "table" and self.UI.CONFIRM_FRESHNESS_MAX) or 30
    if on ~= nil and kit ~= nil and kit - on <= bound then return false end
    return searchRow(self, row, "P0", function()
        if rowsByUid[row.taskUid] ~= row or steps.asked ~= row.taskUid
            or (row.state ~= "ready" and row.state ~= "armed_stale") then
            return
        end
        -- A skipped row holds no stock: the gates take its share as a focus's would.
        if row.action and row.reservedUnits == nil and not rowGates(self, row) then return end
        focusedUid = row.taskUid
    end)
end

-- Issue the next row's search at P1 while the player reads the focused one, so
-- the arming gate is normally a cache hit rather than a round trip. P1 by
-- construction: a focus or a confirm-time re-price preempts it. Not on Retail or WoW
-- Forever, where a reading stands for minutes and every message the addon sends by
-- itself shuts the game's gate under the Post press on offer.
prewarmNext = function(self)
    if self:AHPostRetailOrForever() then return false end
    local seen = false
    for _, row in ipairs(queue) do
        if row.taskUid == focusedUid then
            seen = true
        elseif seen and row.action and row.state ~= "blocked" and row.state ~= "skipped"
            and row.state ~= "done" and not steps.rowHidden(self, row) then
            if row.state ~= "ready" or not rowFresh(self, row) then
                searchRow(self, row, "P1", nil)
            end
            return true
        end
    end
    return false
end

-- ── The observation window ──────────────────────────────────────────────────

local settleAttempt, armWindowDeadline

-- The owned-list events are not here: the listing is matched against the cancel lane's
-- stored read (`BBB:AHOwnedSnapshot`), which calls `BBB:OnAHPostOwnedRefreshed` once it
-- has stored; this frame would hear the event before the read refreshed.
--
-- The multisell events are: a modern item post of several is listed one auction after
-- another, and Blizzard's item sell frame follows it through
-- `AUCTION_MULTISELL_START(numRepetitions)`, `AUCTION_MULTISELL_UPDATE(createdCount,
-- totalToCreate)` and `AUCTION_MULTISELL_FAILURE`. No source says whether
-- `AUCTION_HOUSE_AUCTION_CREATED` also fires per auction, so the lane counts both and
-- takes the larger.
local OBSERVE_EVENTS = {
    "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_ERROR",
    "AUCTION_HOUSE_POST_WARNING", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN",
    "AUCTION_MULTISELL_START", "AUCTION_MULTISELL_UPDATE", "AUCTION_MULTISELL_FAILURE",
    "AUCTION_HOUSE_SHOW_ERROR",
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

-- How many auctions of ONE listing `(itemId, listingQty, listingCopper)` this visit's
-- posts listed that the stored read does not show: the read a press takes its baseline
-- from (`ownedBefore`) may predate an earlier post's auctions, which must not be counted
-- as the next post's. A post leaves the list once a read shows every auction it stands
-- for (steps.shownOf), and never on a read that does not.
local function unshownOf(self, itemId, listingQty, listingCopper)
    local snapshot = steps.ownedRead(self)
    local kept, total = {}, 0
    for _, post in ipairs(unshownPosts) do
        local covers = steps.covers(post)
        local unshown = covers - math.min(steps.shownOf(post, snapshot) or 0, covers)
        if unshown > 0 then
            kept[#kept + 1] = post
            if post.itemId == itemId and post.listingQty == listingQty
                and post.listingCopper == listingCopper then
                total = total + unshown
            end
        else
            steps.keepShown(post, snapshot)
        end
    end
    unshownPosts = kept
    return total
end

-- The auction a created event named for a post, at most one per auction the post lists.
function steps.noteCreatedId(row, auctionID)
    if type(auctionID) ~= "number" then return end
    -- The owned-list asker hears the same event, maybe after this frame (BBB:AHPostCreatedIsOwn).
    steps.claimedId = auctionID
    local ids = row.auctionIds
    if type(ids) ~= "table" then
        ids = { n = 0 }
        row.auctionIds = ids
    end
    if ids[auctionID] or ids.n >= (tonumber(row.listings) or 1) then return end
    ids[auctionID] = true
    ids.n = ids.n + 1
    -- Into My auctions and the sale record as it is made (SaleNotices.lua): the list itself is
    -- read again only once the run rests. The version is the suffix alone, a key's level left off
    -- (steps.versionOfKey).
    if callable(BBB.OwnAuctionCreated) then
        local suffix = tonumber((tostring(row.variant):match("(%d+)$")))
        pcall(BBB.OwnAuctionCreated, BBB, auctionID, { itemId = row.itemId, suffix = suffix,
            name = row.itemName, count = row.listingQty or row.quantity,
            unitCopper = row.unitCopper, duration = row.durationCode })
    end
end

-- A created event counted as the open post's own because the client's owned list could
-- not yet say what its auction was (createdIsAnother) is taken back once a stored read
-- names that auction as another item or quantity.
function steps.dropOtherIds(row, snapshot)
    local ids = row.auctionIds
    if type(ids) ~= "table" or ids.n < 1 or type(snapshot) ~= "table" then return end
    local dropped = 0
    for _, owned in ipairs(snapshot.rows or {}) do
        local id = owned.auctionId
        if id ~= nil and ids[id] and not steps.sameListing(owned, row) then
            ids[id] = nil
            ids.n = ids.n - 1
            dropped = dropped + 1
        end
    end
    if dropped < 1 then return end
    row.createdEvents = math.max(0, (tonumber(row.createdEvents) or 0) - dropped)
    row.createdCount = math.max(row.createdEvents, tonumber(row.multisellCount) or 0)
    if row.createdCount < 1 then row.created = nil end
end

-- How many of a run's auctions the stored read shows: the ones its created events named, where
-- they named any (another auction of the player's at the run's price is not the run's), else
-- the read's count of its listing over the press's baseline. Nil where there is no read.
function steps.tailSeen(self, row)
    local ids = row.auctionIds
    if type(ids) ~= "table" or ids.n < 1 then
        local matches = matchingOwned(self, row)
        if matches == nil then return nil end
        return matches - (tonumber(row.ownedBefore) or 0)
    end
    local snapshot = steps.ownedRead(self)
    if type(snapshot) ~= "table" then return nil end
    local seen = 0
    for _, owned in ipairs(snapshot.rows or {}) do
        if owned.auctionId ~= nil and ids[owned.auctionId] and steps.sameListing(owned, row) then
            seen = seen + 1
        end
    end
    return seen
end

-- The most owned rows one created event walks. The owned list is the character's own
-- and runs to hundreds, not thousands; the bound is what keeps an event handler from
-- walking whatever a replaced reader claims.
local CREATED_LOOKUP_MAX = 2000

-- A created event carries only an id. The owned list can rule it out by any mismatch,
-- but names it as the attempt's own (the second answer) only by all three figures.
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
            if quantity ~= nil and quantity ~= (row.listingQty or row.quantity) then return true end
            -- The modern list quotes one unit, even for a commodity stack. Only the
            -- stored snapshot uses the stack total (OwnedAuctionStackTotal).
            local unit = tonumber(info.buyoutAmount)
            if unit ~= nil and unit ~= row.unitCopper then return true end
            return false, id == row.itemId and quantity ~= nil and unit ~= nil
        end
    end
    return false
end

-- Whether the client's own owned list holds the auction a created event names: nil where the
-- list cannot be read, false where it reads and lacks it (one that moves only on a query's
-- answer has not taken it yet).
function steps.listHolds(auctionID)
    local ns = modernNamespace()
    if type(auctionID) ~= "number" or not ns or not callable(ns.GetNumOwnedAuctions)
        or not callable(ns.GetOwnedAuctionInfo) then
        return nil
    end
    local ok, count = pcall(ns.GetNumOwnedAuctions)
    if not ok or type(count) ~= "number" then return nil end
    for index = 1, math.min(count, CREATED_LOOKUP_MAX) do
        local read, info = pcall(ns.GetOwnedAuctionInfo, index)
        if read and type(info) == "table" and info.auctionID == auctionID then return true end
    end
    return false
end

-- Whether a refusal event's function name plainly names a call other than the lane's post
-- calls: an absent, empty or UNKNOWN() name names none.
function steps.namesAnother(fn)
    if type(fn) ~= "string" then return false end
    local text = fn:match("^%s*(.-)%s*$")
    if text == "" or text:upper() == "UNKNOWN()" then return false end
    return not text:find("Post", 1, true)
end

-- The item of the auction the client's own owned list names by `auctionID`, or nil.
function steps.ownedItemOf(auctionID)
    local ns = modernNamespace()
    if type(auctionID) ~= "number" or not ns or not callable(ns.GetNumOwnedAuctions)
        or not callable(ns.GetOwnedAuctionInfo) then
        return nil
    end
    local ok, count = pcall(ns.GetNumOwnedAuctions)
    if not ok or type(count) ~= "number" then return nil end
    for index = 1, math.min(count, CREATED_LOOKUP_MAX) do
        local read, info = pcall(ns.GetOwnedAuctionInfo, index)
        if read and type(info) == "table" and info.auctionID == auctionID then
            local key = info.itemKey
            local id = type(key) == "table" and key.itemID or nil
            return type(id) == "number" and id or nil
        end
    end
    return nil
end

-- A created event no post of this lane waits on (the player's own post in the game's Sell
-- tab, Retail and WoW Forever): until a stored owned read lists that auction, or the owned-list
-- asker no longer expects it (sold or cancelled), a capped row of its item, or of every item
-- where the owned list cannot name it, waits for a read (steps.createdUnread) rather than
-- measuring its cap on a count it knows is old (steps.readCreated).
function steps.noteForeignCreated(self, auctionID)
    if not self:AHPostRetailOrForever() then return end
    local unread = steps.unreadCreated or { ids = {} }
    local id = tonumber(auctionID)
    if id == nil then
        unread.unnamed = true
    else
        unread.ids[id] = steps.ownedItemOf(id) or true
    end
    steps.unreadCreated = unread
end

function steps.createdUnread(row)
    if steps.heldCreated ~= nil then return true end
    local unread = steps.unreadCreated
    if unread == nil then return false end
    if unread.unnamed then return true end
    for _, item in pairs(unread.ids) do
        if item == true or item == row.itemId then return true end
    end
    return false
end

-- A late answer for a post the red error closed failed (errorTail) whose auction the client's own
-- list cannot name yet (Retail and WoW Forever, a list that moves only on a query's answer): held,
-- neither the post's nor noted as another's, until a stored read names it (steps.settleHeld). The
-- cap waits on it as on a noted one (steps.createdUnread), and a watch that ends first notes it as
-- another's, as its event once did (steps.takeHeld).
steps.HELD_MAX = 64

function steps.holdCreated(self, auctionID, post)
    local held = steps.heldCreated or {}
    held[#held + 1] = { id = auctionID, post = post }
    if #held > steps.HELD_MAX then steps.noteForeignCreated(self, table.remove(held, 1).id) end
    steps.heldCreated = held
end

function steps.takeHeld(self, post)
    local held = steps.heldCreated
    if held == nil then return end
    local kept = {}
    for _, hold in ipairs(held) do
        if hold.post == post then
            steps.noteForeignCreated(self, hold.id)
        else
            kept[#kept + 1] = hold
        end
    end
    steps.heldCreated = (#kept > 0) and kept or nil
end

-- The auction ids the owned-list asker still expects a read to list (OwnedAuctions.lua's
-- created set: an id leaves it once a read lists it, or it sold or was cancelled), or nil
-- where no asker can say.
function steps.expectedCreated(self)
    if not callable(self.OwnedAuctionsState) then return nil end
    local ok, state = pcall(self.OwnedAuctionsState, self)
    if not ok or type(state) ~= "table" or type(state.created) ~= "table" then return nil end
    return state.created
end

function steps.listedIds(snapshot)
    local listed = {}
    for _, owned in ipairs(type(snapshot) == "table" and snapshot.rows or {}) do
        if owned.auctionId ~= nil then listed[owned.auctionId] = true end
    end
    return listed
end

-- A stored read lets an announced auction go once it lists it or the asker no longer expects
-- it, and an announcement that named none once nothing fresher is coming: a read the server
-- answered before its list held the auction is no evidence either way.
function steps.readCreated(self)
    local unread = steps.unreadCreated
    local snapshot = steps.ownedRead(self)
    if unread == nil or type(snapshot) ~= "table" then return end
    local listed = steps.listedIds(snapshot)
    local expected = steps.expectedCreated(self)
    for id in pairs(unread.ids) do
        if listed[id] or (expected ~= nil and not expected[id])
            or (expected == nil and not snapshot.pending) then
            unread.ids[id] = nil
        end
    end
    if unread.unnamed and not snapshot.pending then unread.unnamed = nil end
    if not unread.unnamed and next(unread.ids) == nil then steps.unreadCreated = nil end
end

-- Whether the auction is one a post of this lane's own counts (its created event named it).
function steps.ownsAuction(id)
    if steps.claimedId == id then return true end
    for _, post in ipairs(unshownPosts) do
        if type(post.auctionIds) == "table" and post.auctionIds[id] then return true end
    end
    return false
end

-- Whether the stored read is a slice the asker is still confirming (OwnedAuctions.lua
-- `contradicted`) for want of an auction the client announced and no post of this lane
-- counts: what it lists of an item may be short.
function steps.readUnconfirmed(self, snapshot)
    if type(snapshot) ~= "table" or snapshot.pending ~= true then return false end
    local expected = steps.expectedCreated(self)
    if expected == nil then return false end
    local listed = steps.listedIds(snapshot)
    for id in pairs(expected) do
        if not listed[id] and not steps.ownsAuction(id) then return true end
    end
    return false
end

-- Whether anything waits on the next owned read: a task row with a posting cap, or a post of
-- this visit the game never confirmed that no read has shown.
function steps.readAwaited(self)
    for _, row in ipairs(queue) do
        if type(row.action) == "table" and row.action.postCapQty ~= nil then return true end
    end
    local snapshot = steps.ownedRead(self)
    for _, post in ipairs(unshownPosts) do
        if post.outcome == "unknown" then
            local covers = steps.covers(post)
            if math.min(steps.shownOf(post, snapshot) or 0, covers) < covers then return true end
        end
    end
    return false
end

--- Whether a created event's owned read rests with the posting run's (Retail and WoW
--- Forever): the auction its observer just counted, one its open post or still-counting
--- multisell waits on that the client's owned list does not rule out, a late post
--- the list names as its own (errorTail), or anyone else's while no
--- read is waited on (steps.readAwaited). The owned-list asker rests its read only for these
--- (OwnedAuctions.lua `OnOwnedAuctionChanged`). True second for the very auction a post of the
--- lane counted, which is no other addon's.
function BBB:AHPostCreatedIsOwn(auctionID)
    local id = tonumber(auctionID)
    if id ~= nil and steps.claimedId == id then return true, true end
    local open = multisellTail
    if attempt ~= nil and not attempt.done and not attempt.awaiting then open = attempt end
    if open ~= nil then return not createdIsAnother(id, open) end
    if errorTail ~= nil then
        local another, named = createdIsAnother(id, errorTail)
        if named and not another then return true end
    end
    return not steps.readAwaited(self)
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

-- A press of several the house closed on before the game said its run ended (Retail and WoW
-- Forever, BBB:AHPostVisitClosed): the game may list it yet, so it is followed past the close as
-- an unfinished run is, unless the game already refused or failed it.
function steps.closedOnRun(row, seen)
    return row.closing == true and row.several == true and not row.refusal
        and not row.postError and not row.showError and not row.multisellFailed
        and seen < multisellTarget(row)
end

-- The record of a run's units neither shown listed nor proven unlisted
-- (BBB:AHPostRememberPending), kept until the game's own word or a read settles them
-- (steps.bookTail).
function steps.keepRecord(self, row)
    if row.pendingOrdinal ~= nil then return end
    local per = tonumber(row.listingQty) or 1
    local seen = math.max(tonumber(row.multisellCount) or 0, tonumber(row.createdEvents) or 0,
        tonumber(row.createdCount) or 0, tonumber(row.listedCount) or 0)
    local units = math.max(0, (tonumber(row.believed) or multisellTarget(row)) - seen) * per
    if units < 1 then return end
    row.pendingOrdinal = self:AHPostRememberPending({ taskUid = row.taskUid, itemId = row.itemId,
        quantity = units, totalCopper = (tonumber(row.unitCopper) or 0) * units, at = row.at })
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

-- The end of a multisell the window closed on (multisellTail, or `which`), as the client named
-- it: `finished` (its count reached its total), `failed` (FAILURE), or `quiet` (another
-- multisell began, or a whole window passed with no word). A press of several on Retail and WoW
-- Forever ends while the house is open on the client's own word alone; one the house closed on
-- ends at the next visit's read of the player's auctions (`read`, steps.settleAway), or
-- `unsettled` where that read cannot show it. A failure or a read gives the auctions the run
-- never created back to the task, as the settle gives back an unfinished post's; any other end
-- keeps them counted, as an unknown keeps its count. The task's running total takes the auctions
-- the client counted since the settle, and the cap hold stands for what the post now believes
-- listed, until a read shows those auctions (heldByOwnPosts).
local function endTail(self, how, which)
    local row = which or multisellTail
    if row == nil then return end
    if multisellTail == row then multisellTail = nil end
    row.tailArmed = nil
    local per = tonumber(row.listingQty) or 1
    local target = multisellTarget(row)
    local counted = math.max(tonumber(row.multisellCount) or 0,
        tonumber(row.createdEvents) or 0, tonumber(row.createdCount) or 0,
        tonumber(row.listedCount) or 0)
    if counted > target then counted = target end
    local before = tonumber(row.believed) or target
    local believed = (how == "failed" or how == "read") and counted or target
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
    local hold = row.capHold
    if hold ~= nil and not hold.released then
        hold.qty = believed * per
        if hold.qty <= 0 then
            hold.released = true
            row.capHold = nil
        end
    end
    -- The outcome the window closed on is what the press settles from once the tail ends, so it
    -- says what the client counted in the end.
    local closed = row.closedOn
    row.closedOn = nil
    if closed ~= nil and closed == lastOutcome and closed.outcome == "confirmed" and counted > 0 then
        local listings = tonumber(row.listings) or 1
        local whole = tonumber(row.depositWhole)
        closed.quantity = counted * per
        closed.totalCopper = (tonumber(row.unitCopper) or 0) * closed.quantity
        closed.depositCopper = (whole ~= nil and whole % listings == 0)
            and (whole / listings) * counted or nil
    end
    if self:AHPostRetailOrForever() then steps.bookTail(self, row, how, counted, closed) end
    local action = owner ~= nil and owner.action or nil
    if type(action) == "table" and action.postCapQty ~= nil then
        local measured = capLeft(self, owner, action.postCapQty)
        if measured ~= nil then owner.capRemaining = measured end
    end
    if row.several and owner ~= nil and owner.state ~= "done" and listedInFull(owner) then
        setState(self, owner, "done", "task_listed")
    end
    wakeThrottled(self)
    if row.several then steps.repaintSoon(self) end
end

-- The tail's own window: like the attempt's (armWindowDeadline), each event of the
-- multisell moves it, and it decides only what to record. A client with no clock ends
-- the tail at once, because no clock is not a licence to hold the lane's presses.
-- A press of several on Retail and WoW Forever is not ended by silence (steps.quietRun),
-- and is not called silent before twice the longest pause its run has already made.
local function armTailDeadline(self, row)
    row.tailArmed = (tonumber(row.tailArmed) or 0) + 1
    local armSeq = row.tailArmed
    local wait = math.max(0, tonumber(BBB.AH_POST_OBSERVE_TIMEOUT) or 10)
    if row.several then wait = math.max(wait, 2 * (tonumber(row.longestGap) or 0)) end
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        local ok = pcall(timer.After, wait, function()
            if multisellTail ~= row or row.tailArmed ~= armSeq then return end
            if row.several and BBB:AHPostRetailOrForever() then return steps.quietRun(BBB, row) end
            endTail(BBB, "quiet")
        end)
        if ok then return end
    end
    endTail(self, "quiet")
end

-- An event of a run of auctions: the pause before it, kept as the run's longest, and the end
-- of any silence the lane was reading the player's auctions over (steps.quietRun).
function steps.heard(row)
    local now = frameClock()
    if now ~= nil and row.heardAt ~= nil and now - row.heardAt > (tonumber(row.longestGap) or 0) then
        row.longestGap = now - row.heardAt
    end
    row.heardAt = now
    -- A quiet run heard again: its row stops naming the house's close as the way out.
    if row.quietAt ~= nil then
        row.quietAt = nil
        steps.repaintSoon(BBB)
    end
end

-- A press of several the client has gone silent on (Retail and WoW Forever): silence proves
-- nothing and ends nothing. The run is followed still, its units counted and every post of the
-- lane held; the player's auctions are read once, and what a read shows listed is booked
-- (steps.bookSoFar). From here the row says the house's close is the way out (BBB:AHPostQuiet).
function steps.quietRun(self, row)
    if row.quietAt ~= nil then return end
    row.quietAt = frameClock() or 0
    -- What a client does with one call of several is unread: past one run gone quiet, the rest of
    -- the session posts one a press (BBB:AHPostSeveralPerPress), said once (AHPostOneAPressNote).
    if not steps.quietSession then steps.quietSession, steps.quietNews = true, true end
    if callable(self.AHOwnedRead) then pcall(self.AHOwnedRead, self, { force = true }) end
    steps.repaintSoon(self)
end

-- What a run still followed has been counted listed, by the client's events or a read of the
-- player's auctions, booked once (the task's total, its receipt, the ledger); nothing goes back.
function steps.bookSoFar(self, row)
    local per = tonumber(row.listingQty) or 1
    local counted = math.min(multisellTarget(row), math.max(tonumber(row.multisellCount) or 0,
        tonumber(row.createdEvents) or 0, tonumber(row.createdCount) or 0,
        tonumber(row.listedCount) or 0))
    local added = counted * per - (tonumber(row.tallied) or 0)
    if added > 0 and type(row.taskUid) == "string" and not isLocalUid(row.taskUid) then
        local tally = tallyFor(self, row.taskUid, row.taskRevision)
        tally.qty = (tonumber(tally.qty) or 0) + added
        row.tallied = counted * per
    end
    steps.bookTail(self, row, "seen", counted, row.closedOn)
end

-- A press of several the house closed on while its run was unfinished (Retail and WoW Forever):
-- the client lists nothing with the house shut, so the run ends here, what it was counted listed
-- booked and the rest neither given back nor counted again, its record kept; nothing the client
-- says of it from now on is heard (row.deaf). A task row minted meanwhile counts it as on its way
-- (steps.awayUnits), and the next visit's first read of the player's auctions settles it
-- (steps.settleAway).
function steps.carry(self, row)
    local older = steps.awayRun
    if older ~= nil then
        -- One run is carried at a time: an older one no read settled keeps its record and count.
        steps.awayEnded = steps.awayEnded or {}
        steps.awayEnded[older.taskUid] = "unsettled"
        steps.keepCounted(older)
        endTail(self, "unsettled", older)
    end
    steps.bookSoFar(self, row)
    steps.keepRecord(self, row)
    row.deaf, row.tailArmed, row.quietAt = true, nil, nil
    if multisellTail == row then multisellTail = nil end
    steps.awayRun = row
end

-- A run the house closed on is settled by the first read of the player's auctions a later visit
-- answers: a whole one books what it lists of the run and gives the rest back (endTail "read");
-- one cut short, unfinished or lacking what the client announced books what it shows and gives
-- nothing back (endTail "unsettled"), the run's units staying counted for the session
-- (steps.awayUnits). A read with a fresher one asked for waits for that one.
function steps.settleAway(self)
    local row = steps.awayRun
    if row == nil or not steps.visitOpen or row.visitSerial == nil then return end
    local snapshot = steps.ownedRead(self)
    local serial = type(snapshot) == "table" and tonumber(snapshot.serial) or 0
    if type(snapshot) ~= "table" or snapshot.current == false or serial <= row.visitSerial then
        return
    end
    if snapshot.pending and snapshot.coming ~= false then
        -- The asker may hear its own answer after this lane does: looked at once more next frame.
        if row.waitedSerial ~= serial and callable(BBB.ClientAfter) then
            row.waitedSerial = serial
            BBB.ClientAfter(0, function() steps.settleAway(BBB) end)
        end
        return
    end
    local matches = matchingOwned(self, row)
    if matches ~= nil then
        row.listedCount = math.max(tonumber(row.listedCount) or 0,
            matches - (tonumber(row.ownedBefore) or 0))
    end
    local how = (snapshot.truncated or snapshot.incomplete or snapshot.pending) and "unsettled"
        or "read"
    steps.awayRun = nil
    steps.awayEnded = steps.awayEnded or {}
    steps.awayEnded[row.taskUid] = how
    if how == "unsettled" then steps.keepCounted(row) end
    endTail(self, how, row)
end

-- The events of a multisell the window closed on while the client was still counting
-- it. No post of the lane's own is open while it runs (multisellListing), so its count
-- is this post's, as it was inside the window.
local function observeTail(self, event, first, second)
    local row = multisellTail
    -- Past another multisell's start nothing the client says of a multisell is this run's own;
    -- a read of the player's auctions still books what it shows (steps.bookSoFar).
    if row.deaf then return end
    if event == "AUCTION_MULTISELL_FAILURE" then return endTail(self, "failed") end
    if event == "AUCTION_MULTISELL_START" then
        -- The client's own frame starts no multisell while one runs, so a new one means
        -- this one has stopped, having said no more than it did. On Retail and WoW Forever that
        -- ends nothing: the run is followed, deaf, until the house closes.
        if row.several and self:AHPostRetailOrForever() then
            row.deaf = true
            return steps.quietRun(self, row)
        end
        return endTail(self, "quiet")
    end
    if event == "AUCTION_MULTISELL_UPDATE" then
        local count = tonumber(first)
        if count ~= nil and count >= 1 then
            row.multisellCount = math.max(tonumber(row.multisellCount) or 0, math.floor(count))
        end
        local total = positiveInt(second)
        if total ~= nil then row.multisellTotal = total end
    elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
        if createdIsAnother(first, row) then return steps.noteForeignCreated(self, first) end
        row.createdEvents = (tonumber(row.createdEvents) or 0) + 1
        steps.noteCreatedId(row, first)
    else
        return
    end
    steps.heard(row)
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
-- of its posts never list at once. That leaves two overlaps it cannot tell apart: a hand
-- multisell begun between this lane's call and its START, and a hand post of the same item
-- and listing size created while observeTail follows a multisell its window closed on.
local function observeMultisell(self, row, event, first, second)
    if (tonumber(row.listings) or 1) <= 1 then return end
    -- While a run the house closed on is unsettled (Retail and WoW Forever), a multisell event
    -- before this press's own start is that run's, not this press's.
    if not row.multisellStarted and event ~= "AUCTION_MULTISELL_START" and steps.awayRun ~= nil
        and self:AHPostRetailOrForever() then
        return
    end
    if event == "AUCTION_MULTISELL_FAILURE" then
        -- The client stopped the multisell: what it created is the post, now.
        row.multisellFailed = true
        return settleAttempt(self)
    end
    steps.heard(row)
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
        local name = type(first) == "string" and first:match("^%s*(.-)%s*$"):lower() or nil
        if name ~= nil and name ~= tostring(ADDON_NAME):lower() then
            foreignRefusals = foreignRefusals + 1
        elseif name ~= nil and attempt ~= nil and not attempt.done
            and (attempt.unanswered or attempt.confirmWait) and not steps.namesAnother(second) then
            -- Ours, while the lane's one post call that could have been refused waits for it. A
            -- belief, not the game's word: the call's own answer may still name the post listed.
            local word = event == "ADDON_ACTION_FORBIDDEN" and "action_forbidden" or "action_blocked"
            local pending = attempt
            steps.refused(word)
            steps.fallBack(self, rowsByUid[pending.taskUid], pending, word)
            if pending.done and pending.outcome == "failed" and not pending.created and not pending.listed then
                -- Watched by the rule its own window kept: a second press's auction is its own
                -- unless the list names it another's; a call that answered nothing owns only
                -- one the list names as its own.
                pending.refusedWatch = pending.unanswered and "unanswered" or "confirm"
                steps.watchLate(pending, BBB.AH_POST_OBSERVE_TIMEOUT)
            end
        end
        return
    end
    -- A warning dialog raised a frame after a post this lane made (a legacy post it
    -- declined, a modern one the client holds): its Accept can confirm nothing (see
    -- `POST_WARNING` above), so it is taken down.
    -- Blizzard's own handler for this same event is what raises it and may run after
    -- this one, so it is taken down once the frame's handlers have all run, and only if no
    -- other post call closed the window meanwhile: one raised inside another addon's post
    -- call is that post's, and the hook hears that call only once it returns.
    -- Hiding a dialog that can confirm nothing moves nothing; it is not an action.
    if event == POST_WARNING and warningIsOurs() then
        local window = declinedWarningUntil
        local function takeDown()
            if declinedWarningUntil ~= window then return end
            declinedWarningUntil = nil
            hideWarningDialog()
        end
        local timer = _G.C_Timer
        if not (type(timer) == "table" and callable(timer.After)
            and pcall(timer.After, 0, takeDown)) then
            takeDown()
        end
        return
    end
    if not attempt or attempt.done then
        if multisellTail ~= nil then return observeTail(self, event, first, second) end
        -- A post closed failed on the red error alone whose own auction the owned list
        -- now names was listed after all: it is the attempt again, and this event its.
        if event ~= "AUCTION_HOUSE_AUCTION_CREATED" then return end
        local late = errorTail
        if late == nil then return steps.noteForeignCreated(self, first) end
        local another, named = createdIsAnother(first, late)
        if not another and not named and late.refusedWatch == nil and self:AHPostRetailOrForever()
            and steps.listHolds(first) == false then
            return steps.holdCreated(self, first, late)
        end
        if another or (not named and late.refusedWatch ~= "confirm") or not steps.reopenLate(self, late) then
            return steps.noteForeignCreated(self, first)
        end
    end
    if event == "AUCTION_HOUSE_AUCTION_CREATED" then
        -- While the client holds this post for the player's second press, nothing of
        -- ours exists yet: an auction created in that wait is somebody else's (the
        -- player posting by hand in the auction house's own window), for the same
        -- reason an owned-list move in it is.
        if attempt.awaiting then return steps.noteForeignCreated(self, first) end
        local another, named = createdIsAnother(first, attempt)
        -- A call that answered nothing owns only an auction the client's list names as its own.
        if another or (attempt.unanswered and not named) then
            return steps.noteForeignCreated(self, first)
        end
        if attempt.unanswered then steps.adoptUnanswered(self, attempt) end
        steps.heard(attempt)
        attempt.created = true
        -- A post the client lists as several auctions (a modern item post of twenty
        -- is twenty auctions of one) is settled by its LAST (advanceCreated).
        attempt.createdEvents = (attempt.createdEvents or 0) + 1
        steps.noteCreatedId(attempt, first)
        return advanceCreated(self, attempt)
    end
    if event == "AUCTION_MULTISELL_START" or event == "AUCTION_MULTISELL_UPDATE"
        or event == "AUCTION_MULTISELL_FAILURE" then
        -- While the client holds this post for the second press nothing of ours is
        -- being listed, so a multisell in that wait is the player's own, by hand; one beside
        -- a call that answered nothing names no auction it could be matched to.
        if attempt.awaiting or attempt.unanswered then return end
        return observeMultisell(self, attempt, event, first, second)
    end
    if event == "AUCTION_HOUSE_SHOW_ERROR" then
        -- The house's red error, by its code (`AuctionHouseError`): how the modern client
        -- says the server refused a post, which creates no auction. It names no auction,
        -- so an error raised by anything else inside the window reads the same: it is
        -- recorded and settles nothing, and the window closes `failed` on it only when
        -- nothing of the post was created or seen by then (settleAttempt). While the
        -- client holds the post for the second press, nothing of it was sent. A legacy
        -- post has no created event to outweigh it, and its client's errors stay unread.
        if attempt.awaiting or attempt.unanswered or self:AHPostGeneration() ~= "modern" then
            return
        end
        attempt.showError = true
        attempt.errorCode = tonumber(first)
        return
    end
    if event == "AUCTION_HOUSE_POST_ERROR" then
        -- While the client holds the post for the second press nothing of it was sent, so
        -- the error is another post's (the player's own in the game's sell frame), and so is
        -- one beside a call that answered nothing.
        if attempt.awaiting or attempt.unanswered then return end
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
            if rowGates(self, row) then resumed[#resumed + 1] = row end
        end
    end
    if #resumed == 0 then return end
    local build = buildRun
    local walking = build ~= nil and (build.running or build.reason == "complete"
        or build.reason == "owned_unread")
    for _, row in ipairs(resumed) do
        if row.taskUid == focusedUid then
            searchRow(self, row, "P0", function(ran)
                if ran and BBB.AH_POST_PREWARM_ENABLED then prewarmNext(BBB) end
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

-- The held late answers a stored read lets the client's own list name: one it names as its post's
-- own (its item, one listing's quantity and unit price) reopens that post as the
-- game's word that it was created, and any other is no post's (the read counts it). One the read
-- lacks goes as a note of it would (steps.readCreated): once the asker no longer awaits it.
function steps.settleHeld(self)
    local held = steps.heldCreated
    local snapshot = steps.ownedRead(self)
    if held == nil or type(snapshot) ~= "table" then return end
    local expected = steps.expectedCreated(self)
    local kept, own = {}, {}
    for _, hold in ipairs(held) do
        if steps.listHolds(hold.id) then
            local _, named = createdIsAnother(hold.id, hold.post)
            if named then own[#own + 1] = hold end
        elseif (expected ~= nil and expected[hold.id]) or (expected == nil and snapshot.pending) then
            kept[#kept + 1] = hold
        end
    end
    steps.heldCreated = (#kept > 0) and kept or nil
    for _, hold in ipairs(own) do steps.adoptHeld(self, hold) end
end

-- The read that named it counts it, as it counts any reopened post's listing (observeOwnedRead).
function steps.adoptHeld(self, hold)
    local post = hold.post
    if post == errorTail and not steps.reopenLate(self, post) then return end
    if attempt ~= post or post.done then return end
    post.created = true
    steps.noteCreatedId(post, hold.id)
    local ids = post.auctionIds
    post.listedCount = math.max(tonumber(post.listedCount) or 0, type(ids) == "table" and ids.n or 0)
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
    steps.dropOtherIds(attempt, steps.ownedRead(self))
    local matches = matchingOwned(self, attempt)
    local seen = (matches or 0) - (attempt.ownedBefore or 0)
    if matches ~= nil and seen > 0 then
        -- The list shows the post's own figures: a call that answered nothing went out.
        steps.adoptUnanswered(self, attempt)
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
--- handler calls this after it keeps a read): the watched post is matched against it
--- (the cap holds measure against it on their own, heldByOwnPosts), then the rows that
--- were waiting for it to measure their cap are gated again.
function BBB:OnAHPostOwnedRefreshed()
    noteWholeRead(steps.ownedRead(self))
    steps.readCreated(self)
    steps.settleHeld(self)
    -- A post closed failed on the red error alone that this read shows was listed after
    -- all is the attempt again, reopened before the read is matched so the read counts
    -- what the reopening noted.
    local late = errorTail
    if late ~= nil and (attempt == nil or attempt.done) then
        local matches = matchingOwned(self, late)
        if matches ~= nil and matches - (tonumber(late.ownedBefore) or 0) > 0 then
            steps.reopenLate(self, late)
        end
    end
    observeOwnedRead(self)
    -- A read showing every auction a multisell the window closed on set out to create is
    -- the end of it, as that read would have settled it inside the window.
    local tail = multisellTail
    local seen = tail ~= nil and steps.tailSeen(self, tail) or nil
    if seen ~= nil then
        tail.listedCount = math.max(tonumber(tail.listedCount) or 0, seen)
        if seen >= multisellTarget(tail) then endTail(self, "finished") end
    end
    if tail ~= nil and multisellTail == tail and tail.several and self:AHPostRetailOrForever() then
        steps.bookSoFar(self, tail)
    end
    steps.settleAway(self)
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

-- Whether every unit the post would have taken is still in the bags, against the total
-- its press read (`bagsBefore`): the evidence that a post the red error answered was
-- never listed. Bags that cannot be read are no evidence.
function steps.stackStayed(row)
    local before = tonumber(row.bagsBefore)
    if before == nil then return false end
    -- A bag row's version is read off the house's key, as its press read the bags.
    local bagRow = BBB:AHPostRetailOrForever() and isLocalUid(row.taskUid) or nil
    local ok, held = pcall(anchorSlot, row.itemId, row.variant, nil, bagRow)
    return ok and type(held) == "table" and (tonumber(held.total) or 0) >= before
end

-- The late-answer watch on a post closed failed on the red error alone, or on a refusal its
-- call's answer had yet to overrule (errorTail), bounded by AH_POST_LATE_ANSWER_SECONDS or the
-- given seconds; a client with no clock keeps none.
function steps.watchLate(row, seconds)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return end
    local ok = pcall(timer.After,
        math.max(0, tonumber(seconds) or tonumber(BBB.AH_POST_LATE_ANSWER_SECONDS) or 60), function()
            if errorTail ~= row then return end
            steps.takeHeld(BBB, row)
            errorTail = nil
        end)
    if ok then errorTail = row end
end

-- Close the outstanding attempt's window and record what happened. Idempotent.
-- Answers the outcome word it recorded, or nil where there was nothing outstanding.
settleAttempt = function(self)
    local row = attempt
    if not row or row.done then
        return lastOutcome and lastOutcome.outcome or nil
    end
    steps.takeHeld(self, row)

    -- One last look before concluding: the owned list may have refreshed while
    -- another module's handler ran ahead of ours. Skipped while the client is still
    -- holding the post for its second press, for the reason the observer skips it.
    -- A post the client lists as several auctions looks again whatever it has seen,
    -- because what it records is how many of them are up.
    local listings = tonumber(row.listings) or 1
    if not row.awaiting and ((not row.listed and not row.created) or listings > 1) then
        local matches = matchingOwned(self, row)
        local seen = (matches or 0) - (row.ownedBefore or 0)
        if matches ~= nil and seen > 0 then
            row.listed = true
            row.listedCount = math.max(tonumber(row.listedCount) or 0, seen)
        end
    end
    row.done = true

    -- Several auctions of which only some went up (the client's multisell stopped
    -- part way, or the window closed on it): the post is recorded as what was SEEN,
    -- never as the quantity asked, and the rest is given back below like a refusal —
    -- except what a multisell the client has not finished has yet to count, which is
    -- held (multisellUnfinished).
    local seenCount = math.max(tonumber(row.createdCount) or 0, tonumber(row.listedCount) or 0)
    local unfinished = listings > 1
        and (multisellUnfinished(row, seenCount) or steps.closedOnRun(row, seenCount))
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
        row.depositWhole = row.depositCopper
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
    elseif row.showError and not row.created and not row.listed and not unfinished
        and steps.stackStayed(row) then
        -- The client's red error inside the window, nothing of the post created or in the
        -- read by the time it closed, and its stack still in the bags: the server refused
        -- it. The error names no auction, so a post whose stack left the bags stays
        -- unknown, and a refused one is watched for a late answer (errorTail).
        outcome, reasonCode = "failed", "client_error"
        row.errorFailed = true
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
    if outcome == "failed" then steps.forgetRefused(self, row) end
    -- A press of several the game refused as a post, by its own error, before any of its
    -- auctions: the rest of the visit posts one a press (BBB:AHPostSeveralPerPress), and the
    -- failure's sentence says so once. Never a press of one, nor a refusal of the addon's call.
    if outcome == "failed" and row.several and listings > 1 and not row.created and not row.listed
        and not row.refusal and (row.postError or row.errorFailed or row.multisellFailed) then
        steps.oneAPress, steps.oneAPressNews = true, true
    end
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
        local standing = hold ~= nil and not hold.released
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

    -- What the post now stands for (steps.covers): the auctions it believes listed or
    -- still to list, which a read must show before its hold and its share of a later
    -- post's baseline (unshownOf) go.
    if outcome == "failed" or row.awaiting then believed = 0 end
    if listings > 1 then row.believed = believed end

    -- A post the client lists as several auctions may have listed fewer than it set out
    -- to, and a read may already show some: its cap is measured again on both.
    local hold = row.capHold
    if listings > 1 and hold ~= nil and not hold.released then
        local owner = rowsByUid[row.taskUid]
        local action = owner ~= nil and owner.action or nil
        if type(action) == "table" and action.postCapQty ~= nil then
            local measured = capLeft(self, owner, action.postCapQty)
            if measured ~= nil then owner.capRemaining = measured end
        end
    end

    -- Progress is what the task has listed in all, never this one post: the server keeps
    -- the highest progress it is told, so per-post counts would under-report. Only a
    -- listing that was seen counts, and the total never passes the request. The report
    -- never falls below the plan's own progress; the task's completion is this revision's
    -- own total meeting its ask (see `listedSoFar`).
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
    }, row.stamps)
    if outcome == "failed" then
        receipt(self, "task_blocked", row.taskUid,
            { reasonCode = row.blockReason or "client_refused" }, row.stamps)
    end

    -- The ledger evidence, on the `ledger` lane and through its own admission
    -- gate. A missing row is not a sale, for the same reason a missing row is not
    -- a failure: nothing observed, nothing booked.
    -- What of the post the receipt and the ledger now hold, for a run still counting (bookTail).
    if basis ~= nil then row.booked = tonumber(row.quantity) or 0 end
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
        retirePending(self, row.pendingOrdinal)
        row.pendingOrdinal = nil
    end

    -- The task's own completion, once the plan's requested quantity is met by
    -- observed progress (the running total above). Never on an unobserved post: the
    -- server reads a completion with no preceding result event as exact delivery.
    if completes then
        receipt(self, "task_completed", row.taskUid, {}, row.stamps)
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
        -- What a press of several set out to list, beside what it listed (`quantity`).
        asked = row.several and listings or nil,
        -- The house's own error code the post failed on, for its sentence.
        clientError = row.errorFailed and row.errorCode or nil,
    }
    attempt = nil
    -- A press of several ends on the client's multisell events, which no surface repaints
    -- on: the press settles on the next frame.
    if row.several then steps.repaintSoon(self) end
    -- A multisell the client is still counting is followed past the window to the end it
    -- names (observeTail), and the lane posts nothing until then.
    if unfinished and outcome ~= "failed" then
        multisellTail = row
        row.closedOn = lastOutcome
        armTailDeadline(self, row)
    else
        -- A press of several leaves its row listed in full only once its run has ended.
        local owner = rowsByUid[row.taskUid]
        if row.several and owner ~= nil and owner.state ~= "done" and listedInFull(owner) then
            setState(self, owner, "done", "task_listed")
        end
        wakeThrottled(self)
    end
    if row.errorFailed then steps.watchLate(row) end
    return outcome
end

-- What the client counted of a run after the lane's window closed on it (Retail and WoW
-- Forever, endTail `how`, `counted` auctions): each auction it created is booked once, in
-- the task's receipt and completion, the ledger and the outcome the press settles from
-- (`closed`), and a run the game ended leaves no unconfirmed post behind.
function steps.bookTail(self, row, how, counted, closed)
    local per = tonumber(row.listingQty) or 1
    local listings = tonumber(row.listings) or 1
    local units = counted * per
    local added = units - (tonumber(row.booked) or 0)
    local basis = math.max(tonumber(row.multisellCount) or 0, tonumber(row.createdEvents) or 0)
        >= counted and "client_event" or "confirm_time_unverified"
    local whole = tonumber(row.depositWhole) or tonumber(row.depositCopper)
    if added > 0 then
        row.booked = units
        if type(row.taskUid) == "string" and not isLocalUid(row.taskUid) then
            local tally = tallyFor(self, row.taskUid, row.taskRevision)
            local want = tonumber(row.requestedQty)
            local reported = math.max(tonumber(tally.qty) or 0,
                planProgress(self, row.taskUid, row.taskRevision))
            if want ~= nil and reported > want then reported = want end
            receipt(self, "action_result_observed", row.taskUid,
                { payload = { result = "confirmed", progress = { qty = reported } } }, row.stamps)
            if want ~= nil and (tonumber(tally.qty) or 0) >= want and not tally.completed then
                tally.completed = true
                receipt(self, "task_completed", row.taskUid, {}, row.stamps)
            end
        end
        if callable(self.RecordLedgerObservation) then
            pcall(self.RecordLedgerObservation, self, "post_observed", {
                basis = basis,
                itemId = row.itemId,
                itemName = row.itemName,
                qty = added,
                unitCopper = row.unitCopper,
                totalCopper = (tonumber(row.unitCopper) or 0) * added,
                depositCopper = createdShare(whole, added / per, listings),
            })
        end
    end
    if closed ~= nil and closed == lastOutcome then
        if how == "unsettled" then
            -- Part of the run is neither shown listed nor unlisted: the press ends unconfirmed.
            closed.outcome, closed.basis, closed.reasonCode = "unknown", nil, nil
        elseif counted > 0 and closed.outcome == "unknown" then
            closed.outcome, closed.basis = "confirmed", basis
            closed.quantity = units
            closed.totalCopper = (tonumber(row.unitCopper) or 0) * units
            closed.depositCopper = createdShare(whole, counted, listings)
        elseif counted < 1 and (how == "failed" or how == "read") then
            closed.outcome, closed.reasonCode, closed.basis = "failed", "client_error", nil
        end
    end
    if how == "failed" and counted < 1 and row.several and listings > 1 then
        steps.oneAPress, steps.oneAPressNews = true, true
    end
    -- A press of several's record goes only on the game's own word or a read; a run no read
    -- could settle keeps one for its units not yet shown.
    if how == "unsettled" then steps.keepRecord(self, row) end
    local settled = how == "finished" or how == "failed" or how == "read"
        or (not row.several and (counted > 0 or how ~= "quiet"))
    if row.pendingOrdinal ~= nil and settled then
        retirePending(self, row.pendingOrdinal)
        row.pendingOrdinal = nil
    end
end

-- The window's deadline. NOT a retry and not an action: the only thing it does is
-- decide what to record. A client with no clock to wait on closes the window now,
-- because no clock is not a licence to claim success.
--
-- Arming it again MOVES it: only the latest arm settles, which is how a post the
-- client lists as several auctions keeps its window open while they keep arriving.
armWindowDeadline = function(self, pending)
    pending.deadlineArmed = (tonumber(pending.deadlineArmed) or 0) + 1
    local armSeq = pending.deadlineArmed
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        return pcall(timer.After,
            math.max(0, tonumber(BBB.AH_POST_OBSERVE_TIMEOUT) or 10), function()
                if attempt ~= pending or pending.deadlineArmed ~= armSeq then return end
                settleAttempt(BBB)
            end)
    end
    settleAttempt(self)
    return false
end

-- The game refused the lane's own post call for this addon (Retail and WoW Forever): nothing
-- was posted, so the attempt closes failed with nothing booked, and the row stays as it
-- stood, its price and its stock with it, for the guided row's own press. The press settles
-- refused (`refused_by_client`), which moves the family to that row for the visit.
function steps.fallBack(self, row, pending, word)
    if pending ~= nil and attempt == pending and not pending.done then
        pending.refusal = true
        pending.blockReason = word
        settleAttempt(self)
    end
    if lastOutcome ~= nil and pending ~= nil and lastOutcome.taskUid == pending.taskUid then
        lastOutcome.reasonCode = "refused_by_client"
    end
    if row ~= nil then row.armSpent = nil end
    steps.repaintSoon(self)
end

-- A modern post call that answered nothing (Retail and WoW Forever): the press waits on the
-- game for AH_POST_REFUSAL_SECONDS, where a refusal naming this addon is the fallback
-- (observeHandler) and silence is the decline it always was. It decides only what to record.
function steps.awaitRefusal(self, pending)
    pending.unanswered = true
    local function decline()
        if attempt ~= pending or pending.done or not pending.unanswered then return end
        pending.refusal = true
        pending.blockReason = "client_refused"
        settleAttempt(BBB)
        local owner = rowsByUid[pending.taskUid]
        if owner ~= nil then setState(BBB, owner, "blocked", "client_refused") end
        steps.repaintSoon(BBB)
    end
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After)
        and pcall(timer.After, math.max(0, tonumber(BBB.AH_POST_REFUSAL_SECONDS) or 1), decline) then
        return
    end
    decline()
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

-- ── The confirmation ────────────────────────────────────────────────────────

-- A post whose call went out joins this visit's posts a read has yet to show
-- (unshownOf), once.
function steps.trackPost(post)
    for _, held in ipairs(unshownPosts) do
        if held == post then return end
    end
    unshownPosts[#unshownPosts + 1] = post
end

-- A post call went out for this row: what it listed no longer waits in the bags for
-- the row, and the bags' own rows are re-derived on the next read — the plan's hold
-- on its item shrank by exactly what the call listed. The attempt watching the call
-- keeps the count, so a post the client then refuses gives it back (settleAttempt);
-- and a task-list row that has now listed all its task asked for is done.
local function notePosted(self, row, quantity, pending)
    quantity = tonumber(quantity) or 0
    row.posted = (tonumber(row.posted) or 0) + quantity
    -- The cap the row last read is lowered by its own listing, so the next press does not
    -- read the player's own stack as an outside change. A listing the row did not make
    -- still lowers the live read below this, and stops.
    if type(row.capRemaining) == "number" then
        row.capRemaining = math.max(0, row.capRemaining - quantity)
    end
    -- And the listing holds the cap down until a read shows it (heldByOwnPosts): the next
    -- press may come before the client's owned-list refresh does, and a refresh that lands
    -- may predate the listing. The hold reads its evidence off the post itself.
    local hold = nil
    if quantity > 0 and type(row.action) == "table" and row.action.postCapQty ~= nil then
        hold = { qty = quantity, post = pending }
        row.capHolds = row.capHolds or {}
        row.capHolds[#row.capHolds + 1] = hold
    end
    if pending ~= nil then
        pending.notedQty, pending.capHold = quantity, hold
        steps.trackPost(pending)
    end
    syncDirty = true
    if listedInFull(row) then setState(self, row, "done", "task_listed") end
end

-- A call that answered nothing whose auction the client's own list names after all: it was
-- sent, so it is noted as any post whose call went out.
function steps.adoptUnanswered(self, pending)
    if not pending.unanswered then return end
    pending.unanswered = nil
    local row = rowsByUid[pending.taskUid]
    if row ~= nil then
        releaseRow(row)
        notePosted(self, row, pending.quantity, pending)
    end
    steps.rememberPost(self, pending)
    if attempt == pending and not pending.done then armWindowDeadline(self, pending) end
end

-- A post settleAttempt closed failed on the red error alone or on a refusal naming this addon,
-- shown listed after all (observeHandler, OnAHPostOwnedRefreshed): what the failure gave back
-- is noted again and the post is the open attempt once more, so it settles the way any post
-- does, once; its result then follows the failed one, as the game's word over the lane's belief.
-- Never over another open attempt: the lane watches one at a time.
function steps.reopenLate(self, row)
    errorTail = nil
    if attempt ~= nil and not attempt.done then return false end
    row.done, row.outcome, row.errorFailed = false, nil, nil
    row.showError, row.errorCode = nil, nil
    row.refusal, row.blockReason, row.refusedWatch = nil, nil, nil
    attempt = row
    steps.trackPost(row)
    steps.rememberPost(self, row)
    local owner = rowsByUid[row.taskUid]
    if owner ~= nil and not isLocalUid(owner.taskUid) then
        notePosted(self, owner, row.quantity, row)
    end
    armWindowDeadline(self, row)
    return true
end

-- The price, stack and duration a post is remembered at, per market
-- (`BBB:AHPostRememberedTerms`), taken as the post opens: the row's own stack shape, not
-- the one press's. A legacy row of three stacks of twenty is remembered as that, and a
-- commodity as its one collapsed quantity, or as the amount the player set for it
-- (steps.OWN_AMOUNT), whatever part of that the bags still held; a task's post of it leaves
-- that amount standing.
local function termsOf(row, prepared, durationCode)
    local stack = positiveInt(row.stackSize) or prepared.stackSize
    local stacks = positiveInt(row.numStacks) or 1
    if prepared.commodity then
        stack, stacks = prepared.quantity, 1
        local own = nil
        if steps.retailOrForever(BBB) then
            local held = not isLocalUid(row.taskUid) and steps.rememberedFor(BBB, row) or nil
            own = row.ownAmount or (held and held.numStacks == steps.OWN_AMOUNT and held.stackSize)
        end
        if own then stack, stacks = own, steps.OWN_AMOUNT end
    end
    if stack and stack > 1000 then stack = 1000 end
    return { unit = prepared.unitCopper, stack = stack, stacks = stacks, duration = durationCode }
end

-- Remember a post's terms once its call has gone out, with the whole reading it was
-- priced over where the lane kept one, and keep what they replaced: a post the server
-- then refuses gives it back (steps.forgetRefused). A post the client is holding for a
-- second press has sent nothing, and is remembered by the press that confirms it.
function steps.rememberPost(self, post)
    local terms = post.terms
    if type(terms) ~= "table" then return false end
    post.terms = nil
    local market, key = self:AHPostTermsMarketKey(), identityKey(post.itemId, post.variant)
    local held = steps.marketTerms(self)
    local before = held and held[key] or false
    local reading = market and steps.readings[market .. "|" .. key]
    -- Remembered as the post was priced: past a bait under the setting in force.
    if reading then
        local lowest, _, unread = steps.readingLowest(reading)
        reading = not unread and { lowest = lowest, at = reading.at } or nil
    end
    local ok, written = rememberTerms(self, post.itemId, post.variant, terms.unit, terms.stack,
        terms.stacks, terms.duration, reading)
    if ok then
        post.remembered = { market = market, key = key, before = before, text = written,
            terms = terms }
        local typed = localTerms[key]
        if typed ~= nil and typed.unitCopper ~= nil then typed.priceVisit = visitStartedAt end
    end
    return ok
end

-- A post the server refused listed nothing: the entry it wrote goes back to what stood
-- there, unless a later post has written it since.
function steps.forgetRefused(self, post)
    local kept = post.remembered
    post.remembered = nil
    if type(kept) ~= "table" or not callable(self.GlobalTable) then return end
    -- Kept on the post: one the client shows listed after all is remembered again
    -- (steps.reopenLate).
    post.terms = kept.terms
    local ok, store = pcall(self.GlobalTable, self, "auctioningTerms")
    local entry = ok and type(store) == "table" and store[kept.market] or nil
    if type(entry) == "table" and type(entry.terms) == "table"
        and entry.terms[kept.key] == kept.text then
        entry.terms[kept.key] = kept.before or nil
    end
end

-- Where the difference is recorded so the surface can render it and the next click
-- can accept it. Never a substitution: the reduced post is its own button.
stopWithDiff = function(self, row, kind, was, now, extra)
    row.diff = { kind = kind, was = was, now = now }
    -- What the sentence names beside the two figures (a shortfall's bag count and lane);
    -- never part of what an acceptance must match (`accepts`).
    if type(extra) == "table" then
        for key, value in pairs(extra) do row.diff[key] = value end
    end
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
    local held = row.diff
    return type(held) == "table" and held.kind == kind
        and held.was == was and held.now == now
end

-- The confirm's checks. `BBB:AHPostConfirm` runs them in order, and the first to stop is
-- the refusal the press meets. Each answers true, or the stop the confirm returns as it
-- is; what a check settles for the press (the stamps, the action, the price, the press's
-- shape) it leaves on `press`.

-- For a row the bags made: the terms the bar showed are the terms on
-- the row. An edit between the paint and the click is a stop, and the next
-- paint arms the press over the new figures.
function steps.checkTerms(self, row, opts, press)
    if opts.termsKey ~= nil and opts.termsKey ~= termsKeyOf(row) then
        return false, "revalidation_diff"
    end
    return true
end

-- For a row the bags made, with no market to check (the row was read off THIS
-- character's own bags): the plan choke's gates that are not about a plan, over a
-- block built NOW — from the price sources as they stand, the player's own terms and
-- the reading the row was priced from — so a window that closed or a default
-- that moved since the paint re-prices here and stops in `steps.checkPrice`.
function steps.checkLocalChoke(self, row, opts, press)
    local built, _, block = localAction(self, row, steps.rowQuote(self, row))
    if not built then
        row.action = shapeOnly(row)
        setState(self, row, "deferred", "needs_price")
        return false, "needs_price"
    end
    -- A row still asking over its max price keeps asking: only the player's own price,
    -- or a reading that prices it, moves it.
    if row.overMax and not built.fixed then return false, "needs_price" end
    local validated, blocked = self:LocalActionTask("post", block)
    if not validated then
        setState(self, row, "blocked", blocked or "validation_failed")
        return false, blocked or "validation_failed"
    end
    local action = built
    row.action = action
    press.action = action
    return true
end

-- The plan is readable, unexpired, and this row is still the row it
-- compiled: a recompile under the player is a different task.
function steps.checkStamps(self, row, opts, press)
    local taskUid = press.taskUid
    local stamps = ActionKit.planStamps(self, taskUid)
    if not stamps then return false, "plan_stale" end
    if row.taskRevision ~= nil and stamps.taskRevision ~= row.taskRevision then
        return false, "plan_stale"
    end
    press.stamps = stamps
    return true
end

-- The market this row was built for, against the one we are standing
-- in. Constructed, never the shipped realm key.
function steps.checkMarket(self, row, opts, press)
    if row.scopeKind == "realm_faction" and self:AHPostMarketKey() ~= nil
        and not scopeMatches(self, row.scopeValue) then
        return false, "wrong_realm"
    end
    return true
end

-- The choke, which is the SOLE route to an action block and carries
-- the kill switches, the capability probe, combat, the generation latch, the
-- scope, the character and the duration ladder.
function steps.checkChoke(self, row, opts, press)
    local taskUid = press.taskUid
    local block, blocked, _, cause = self:WorkflowActionTask(taskUid)
    row.neutralHouse = (not block and cause == "neutral_house") or nil
    if not block then
        setState(self, row, "blocked", blocked or "validation_failed")
        return false, blocked or "validation_failed"
    end
    local action = normalizeAction(block)
    if not action then return false, "validation_failed" end
    -- A block that is not the one the row was minted and painted from (the plan changed the
    -- task under the same revision), or a press armed over another one, posts nothing: the
    -- row drops its reading and its yes, and the next read mints it afresh, so a press
    -- lists only what is on screen.
    if steps.shapeOf(action) ~= row.shape
        or (opts.shapeKey ~= nil and opts.shapeKey ~= row.shape) then
        row.live, row.snap, row.diff, row.lowAck = nil, nil, nil, nil
        setState(self, row, "deferred", "not_priced")
        mintedSequence = false
        receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
        return false, "plan_changed"
    end
    row.action = action
    press.action = action
    return true
end

-- Freshness, and the click ISSUES NO QUERY. A search result cannot
-- arrive inside the handler that must make the post call, so a row whose figure
-- aged past the arming window is DISARMED here and nothing else happens: the
-- NEXT click re-prices it, and the one after that posts. Three presses for a
-- stale row, one for a warm one, and never a post at a price the player did not
-- just see. The auctioning surface asks for that re-price itself on this stop
-- (UI/Auctioning.lua `repriceFocused`), so its player's next press is the post.
function steps.checkFreshness(self, row, opts, press)
    -- A price the player typed over a reading of the row's own is held behind no re-read
    -- on Retail and WoW Forever, whatever that reading's age (rowFresh).
    if isLocalUid(row.taskUid) and type(row.action) == "table" and row.action.fixed
        and (row.state == "ready" or row.state == "armed_stale") and steps.standing(row)
        and self:AHPostRetailOrForever() then
        return true
    end
    if row.state == "armed_stale" then
        row.crossed = nil
        searchRow(self, row, "P0", nil)
        return false, "price_stale"
    end
    if not rowFresh(self, row) then
        -- A row the price quote alone made Ready posts nothing off that figure: it is held
        -- to its stock as a focus holds it, then re-checked like a stale reading, and the
        -- live price that check lands at is weighed against this press's (priceRow).
        local quoted = steps.quoted(self, row) ~= nil
        if quoted and row.reservedUnits == nil and not rowGates(self, row) then
            return false, row.reason
        end
        setState(self, row, "armed_stale", "price_stale")
        if quoted then row.recheck = positiveInt(tonumber(opts.unitCopper)) end
        return false, "price_stale"
    end
    return true
end

-- The price, recomputed from the row's own snapshot, against the one
-- the player agreed to. A price the player typed is recomputed as it was priced:
-- against no competing lowest (snapshotPrice).
function steps.checkPrice(self, row, opts, press)
    local taskUid = press.taskUid
    -- The bait setting moved since the row was priced: its reading is judged again
    -- before the price is checked, so the press stops on the difference.
    local snap = row.snap
    local priced = nil
    if type(snap) == "table" and type(snap.ladder) == "table"
        and snap.baitSetting ~= steps.baitSetting() then
        priced = row.live and row.live.unitCopper or nil
        applySnapshot(self, row, snap)
        if row.state ~= "ready" then
            if row.state == "skipped" then
                receipt(self, "task_skipped", taskUid, { reasonCode = row.reason })
            end
            return false, row.reason
        end
    end
    local price, priceReason = snapshotPrice(self, row, {
        state = "answered",
        lowest = row.live and row.live.lowestCopper or nil,
        scope = row.live and row.live.lowestScope or "empty",
        own = row.live and row.live.own or nil,
    })
    if not price then
        if priceReason == "needs_price" then
            -- The row's own reading, priced under the operation as it stands now, asks.
            setState(self, row, "deferred", "needs_price")
            applySnapshot(self, row, row.snap)
            return false, priceReason
        end
        if priceReason == BBB.AH_SKIP_REASON_BELOW_MIN then
            setState(self, row, "skipped", priceReason)
            receipt(self, "task_skipped", taskUid, { reasonCode = priceReason })
            return false, priceReason
        end
        setState(self, row, "blocked", priceReason or "validation_failed")
        return false, priceReason or "validation_failed"
    end
    -- A press that names no figure agreed to the one the row held before it was judged
    -- again.
    local shown = tonumber(opts.unitCopper) or priced
    if shown ~= nil and shown ~= price
        and not accepts(row, opts, "price_moved", shown, price) then
        return stopWithDiff(self, row, "price_moved", shown, price)
    end
    press.price = price
    return true
end

-- What this client itself holds for a task's item that `price` stands under: the vendor's
-- price, or the player's own floor percent of the delivered market value (never another
-- player's figure, and none for a version of the item: steps.rowQuote). The larger of the
-- two where it stands under both. Weighed for the item `action` lists (the row's own block
-- where none is given). Answers `{ basis, copper, quote? }`, or nil with nothing held to
-- compare.
function steps.standsUnder(self, row, price, action)
    action = action or row.action
    local key = type(action) == "table" and type(action.itemKey) == "table" and action.itemKey
        or nil
    if key == nil or type(price) ~= "number" then return nil end
    local under, bound = nil, 0
    local noValue = nil
    if key.itemId == row.itemId then noValue = row.noValue end
    local facts = itemFacts(key.itemId, noValue)
    local vendor = facts and facts.sellPrice or nil
    if vendor and price < vendor then
        under, bound = { basis = "vendor", copper = vendor }, vendor
    end
    local quote = steps.rowQuote(self, { itemId = key.itemId, variant = key.variant,
        action = action })
    local market = quote and positiveInt(quote.market) or nil
    if market then
        local floor = math.floor(market * self:AuctioningDefaults().floorPercent / 100)
        if price < floor and floor > bound then
            under = { basis = "market", copper = market, quote = quote }
        end
    end
    return under
end

-- A task list's price, against what this client holds for the item. The list's own floor
-- and ceiling are the list's, so a list that is wrong about an item's worth is wrong about
-- both: a price under the vendor's, or under the floor the player's own rules would set
-- off the market value, stops here with both figures, and posts on its own acknowledgement.
-- That yes is for this task at this revision, this item and quantity (the block's shape),
-- exactly this price and exactly that figure, and it stands while all of them do, so
-- another difference met after it never asks for it again.
function steps.checkValue(self, row, opts, press)
    if press.localRow then return true end
    local under = steps.standsUnder(self, row, press.price, press.action)
    if under == nil then return true end
    local yes = { uid = press.taskUid, revision = press.stamps and press.stamps.taskRevision,
        shape = steps.shapeOf(press.action), basis = under.basis, was = under.copper,
        now = press.price }
    local ack = row.lowAck
    if type(ack) == "table" and ack.uid == yes.uid and ack.revision == yes.revision
        and ack.shape == yes.shape and ack.basis == yes.basis and ack.was == yes.was
        and ack.now == yes.now then
        return true
    end
    if accepts(row, opts, "low_price", under.copper, press.price) then
        row.lowAck = yes
        return true
    end
    return stopWithDiff(self, row, "low_price", under.copper, press.price,
        { basis = under.basis, quote = under.quote })
end

-- The bags, at this row's exact variant identity. A short stack stops
-- and offers an explicitly reduced post as its OWN button: never a silent
-- substitution and never a dropped row.
function steps.checkBags(self, row, opts, press)
    local taskUid, localRow, action = press.taskUid, press.localRow, press.action
    local anchor, anchorReason, anchorSentence = anchorSlot(row.itemId, row.variant, nil,
        localRow)
    if not anchor then
        setState(self, row, "blocked", anchorReason or "item_absent")
        if anchorSentence then row.sentence = anchorSentence end
        if anchorReason == "player_locked" then
            receipt(self, "task_blocked", taskUid, { reasonCode = "locally_ignored" })
        end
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
    -- A task-list row asks the bags for what it has left to post (what it listed this
    -- visit is gone from the bags, notePosted), and lists no more than that
    -- (pressQuantity, which the bar and the deposit read show): the last stack is the part
    -- still owed, and a commodity lists its remainder in one call. A bag row is
    -- re-derived after every post.
    if not localRow then
        wanted = planTotal(row) - (tonumber(row.posted) or 0)
        if stackSize * numStacks > wanted then
            commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        end
        -- And on the legacy house no more than one bag slot stages (legacyStackLimit),
        -- re-read now. A limit that moves the press off the figure the bar was drawn
        -- from is a stack nobody was shown: short bags say so as the shortfall below,
        -- and otherwise the press stops and the next paint shows the new figure.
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
    -- What a held leveling route needs is never posted by any row, whatever it showed: a row
    -- the keep holds back says so, in the keep's own clause.
    local kept = nil
    if localRow then
        local held = planHolds()[row.identity] or 0
        available = steps.keptFree(self, row, anchor.total, held)
        if available < anchor.total - held then kept = steps.keepText(self, row) end
        if available < 0 then available = 0 end
    else
        available = postableUnits(row, available)
        local routeFree = steps.keptFree(self, row, anchor.total, 0)
        if routeFree < available then
            available = routeFree > 0 and routeFree or 0
            kept = steps.keepText(self, row)
        end
    end
    -- A press of several single items lists the count the bar drew it at, read live here
    -- (steps.severalCount): bags that hold fewer are a smaller press, never a difference.
    if steps.several(row) then
        if available < 1 then
            setState(self, row, "blocked", "qty_short")
            if kept then row.sentence = kept end
            return false, "qty_short"
        end
        -- What the bags hold now is what the next paint draws, whatever this press finds.
        row.have = available
        local n = steps.severalCount(self, row, leftQuantity(row), true, available)
        press.stackSize, press.numStacks, press.commodity = n, 1, false
        press.several = true
        press.bagsBefore = anchor.total
        return true
    end
    -- A task-list row's ITEM press lists one of the task's stacks (AUC-D5), not its
    -- remainder: bags short of the remainder but holding that stack are no change to
    -- this press, so it posts, and the detail line says what waits for more. The
    -- difference, where one stands, is drawn in the task's stack, before any one slot's
    -- limit, so its acceptance meets the same pair. Under multisell one press lists every
    -- stack, so there the remainder stays the measure.
    local left = wanted
    if available < wanted and not localRow and not BBB.AH_POST_MULTISELL_ENABLED then
        if commodity == nil then
            commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        end
        local taskStack = positiveInt(action.stackSize)
        if not commodity and taskStack ~= nil and taskStack < wanted then wanted = taskStack end
    end
    if available < wanted then
        -- What a reduced post would actually list, per lane: one stack per confirmation
        -- on the item paths (AUC-D5), the whole quantity in one collapsed call on a
        -- commodity (AUC-D9). The commodity status is derived live, as `AHPostPrepare`
        -- derives it; keeping the plan's `numStacks` on a commodity would ask for the
        -- original quantity again.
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
            if kept then row.sentence = kept end
            return false, "qty_short"
        end
        -- The reduced post is the figure the difference NAMED, never a fresh read of
        -- the bags: bags that moved under a standing difference are a new difference,
        -- drawn and confirmed on its own press.
        if not accepts(row, opts, "shortfall", wanted, reduced) then
            return stopWithDiff(self, row, "shortfall", wanted, reduced,
                { have = available, left = left, commodity = commodity == true, kept = kept })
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
    press.stackSize, press.numStacks, press.commodity = stackSize, numStacks, commodity
    -- What the bags held at the press: a post the red error answers is a refusal only
    -- while all of it is still there (steps.stackStayed).
    press.bagsBefore = anchor.total
    return true
end

-- The cap, re-read live less the row's own posts that read cannot count
-- yet (capLeft) — and never against no read at all: a row priced without its gates
-- (a pre-warm) reaches this press with none, and it stops and waits for the read
-- rather than posting past a cap the character may already have listed. A figure
-- that fell since the row last read it is a difference; one that rose is cap freed
-- meanwhile, and the press takes it.
function steps.checkCap(self, row, opts, press)
    local action, commodity = press.action, press.commodity
    local stackSize, numStacks = press.stackSize, press.numStacks
    if action.postCapQty ~= nil then
        local previous = row.capRemaining
        local remaining = capLeft(self, row, action.postCapQty)
        if remaining == nil then
            awaitOwnedRead(self, row)
            return false, "owned_unread"
        end
        if previous == nil then previous = remaining end
        row.capRemaining = remaining
        -- A press of several lists no more than the cap leaves.
        if press.several and remaining >= 1 and remaining < stackSize then
            stackSize = remaining
            press.stackSize = remaining
        end
        -- Against what this press lists, computed as `AHPostPrepare` computes it: one
        -- stack on the item paths, the collapsed `stackSize x numStacks` on a commodity.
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
    return true
end

-- A press of several lists the count the bar drew (`opts.quantity`): one that moved since
-- the paint (the bags, the cap, the purse or the client's own count) posts nothing, and the
-- next paint draws the new count to stand before a click.
function steps.checkCount(self, row, opts, press)
    local shown = tonumber(opts.quantity)
    if not press.several or shown == nil or shown == press.stackSize then return true end
    receipt(self, "task_blocked", press.taskUid, { reasonCode = "revalidation_diff" })
    return false, "revalidation_diff"
end

-- Post the focused row. **Call this from inside the OnClick handler of a button the
-- player pressed, and from nowhere else**: every post call is `#hwevent` + `#noscript`.
-- The revalidation issues no query, so a row whose figure aged past the arming window is
-- disarmed here and re-priced. `opts` is `{ unitCopper, acceptDiff }`: `unitCopper` is
-- the price the player agreed to, and a recomputation that disagrees stops;
-- `acceptDiff` accepts the latched difference (kind and both figures) and nothing wider;
-- `shapeKey`, where given, is the task-list row's block the press was armed over.
-- Answers whether the call was issued, the result or the refusal word, and the diff.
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
    -- Nothing is left past a press of this row the game may still refuse: it waits for that.
    if steps.runHolds(row) and leftQuantity(row) <= 0 then return false, "throttled" end
    -- A post sent into the shut message gate is queued or dropped by the client. Nothing
    -- is called and nothing about the row moves: the press comes back when the gate
    -- reopens, and the player's next press posts.
    if not self:AHPostGateOpen() then return false, "client_busy" end

    local press = { taskUid = taskUid, localRow = isLocalUid(taskUid) }
    local passed, word, diff
    if press.localRow then
        passed, word, diff = steps.checkTerms(self, row, opts, press)
        if passed then passed, word, diff = steps.checkLocalChoke(self, row, opts, press) end
    else
        passed, word, diff = steps.checkStamps(self, row, opts, press)
        if passed then passed, word, diff = steps.checkMarket(self, row, opts, press) end
        if passed then passed, word, diff = steps.checkChoke(self, row, opts, press) end
    end
    if passed then passed, word, diff = steps.checkFreshness(self, row, opts, press) end
    if passed then passed, word, diff = steps.checkPrice(self, row, opts, press) end
    if passed then passed, word, diff = steps.checkValue(self, row, opts, press) end
    if passed then passed, word, diff = steps.checkBags(self, row, opts, press) end
    if passed then passed, word, diff = steps.checkCap(self, row, opts, press) end
    if passed then passed, word, diff = steps.checkCount(self, row, opts, press) end
    if not passed then
        -- Only a difference stops with a third value (stopWithDiff).
        if diff ~= nil then return passed, word, diff end
        return passed, word
    end
    local stamps, action, price = press.stamps, press.action, press.price
    local stackSize, numStacks = press.stackSize, press.numStacks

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
        -- A locked slot holds the stack (Blizzard's own Sell slot, or another lock): nothing
        -- is sent and the row keeps its state, so the press is the player's again once the
        -- lock clears (BBB:AHPostStackHeld).
        if refusal and refusal.held then return false, refusal.held, refusal end
        local reason = refusal and refusal.reason or "validation_failed"
        local rowWord = refusal and refusal.playerLocked and "player_locked" or reason
        setState(self, row, "blocked", rowWord)
        if rowWord == "player_locked" then row.sentence = refusal.sentence end
        -- A refusal that names its figures (the deposit and the purse) says them on the
        -- row until its state next moves.
        if refusal and refusal.needed ~= nil and type(refusal.sentence) == "string" then
            row.sentence = refusal.sentence
            row.funds = { needed = refusal.needed, have = refusal.have }
        end
        receipt(self, "task_blocked", taskUid, { reasonCode = reason })
        return false, rowWord, refusal
    end

    -- The post the press lists is the one the row's figure was drawn for. Where the game
    -- names the item a commodity only after the reading that sized the row (or the other
    -- way round), the press would list another quantity than the bar shows: the row is
    -- priced again over its reading first, and the next press lists what it then shows.
    if (row.commodity == true) ~= (prepared.commodity == true) then
        if press.localRow then
            commodityVerdicts[row.identity] = prepared.commodity == true
            syncDirty = true
        end
        row.commodity = prepared.commodity == true
        applySnapshot(self, row, row.snap)
        return false, "price_stale"
    end

    local token, armReason = self:ArmAction("post", prepared)
    if not token then return false, armReason or "validation_failed" end

    -- A post the client is still holding for its second press is retired before this one
    -- opens: the lane watches one attempt at a time.
    if attempt ~= nil and not attempt.done and attempt.awaiting then
        retireHeld(self, attempt, attempt.taskUid == taskUid)
    end
    -- A post whose window still waits on the game is settled on what it saw before this one
    -- opens: its result is written (unknown where no listing showed yet, its count and its
    -- cap hold kept), and a read showing its listing later counts it as the earlier post's
    -- (unshownOf), never as this one's.
    if attempt ~= nil and not attempt.done then settleAttempt(self) end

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
        ownedBefore = ownedBefore + unshownOf(self, row.itemId, listingQty,
            prepared.unitCopper * listingQty)
    end
    local serverNow = callable(self.ServerNow) and self:ServerNow() or nil
    -- The lane watches one attempt at a time: a failed post's late-answer watch ends.
    if errorTail ~= nil then steps.takeHeld(self, errorTail) end
    errorTail = nil
    steps.oneAPressNews = nil
    if steps.quietNewsUid == taskUid then steps.quietNews, steps.quietNewsUid = nil, nil end
    attempt = {
        taskUid = taskUid,
        itemId = row.itemId,
        variant = row.variant,
        bagsBefore = press.bagsBefore,
        itemName = row.itemName,
        quantity = postedQty,
        unitCopper = prepared.unitCopper,
        totalCopper = prepared.unitCopper * postedQty,
        listingQty = listingQty,
        listingCopper = prepared.unitCopper * listingQty,
        listings = multisold and postedQty or 1,
        -- A press of several single items (steps.several): its refusal before any auction
        -- turns the rest of the visit to one a press.
        several = press.several or nil,
        -- The deposit the client answered for this post, where it is known before the
        -- call (the modern house reads it at prepare; the legacy one only once the
        -- stack is staged, and it is written below after the call): the modern client
        -- announces its created auctions inside the call, and a post that settled
        -- there recorded no deposit at all.
        depositCopper = prepared.depositCopper,
        requestedQty = row.qty,
        -- The revision the task's running total of listed units is kept for.
        taskRevision = stamps and stamps.taskRevision or row.taskRevision,
        -- The plan's stamps as the press read them, frozen for the outcome receipts: a
        -- settle that lands after the list expired or a live slot replaced it still
        -- belongs to the list the attempt was made under (as the buy lane's does).
        stamps = stamps,
        ownedBefore = ownedBefore or 0,
        at = (type(serverNow) == "number") and math.floor(serverNow) or nil,
        durationCode = action.durationCode,
        terms = termsOf(row, prepared, action.durationCode),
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
    if BBB.ProbeRunMark then BBB.ProbeRunMark("call", row.itemId, postedQty) end
    local ok, result = self:CommitAction("post", token)
    if BBB.ProbeRunMark then BBB.ProbeRunMark("answered", ok, result) end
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
            row.heldWarning = result.warningText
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
        -- The game refused this addon's call (Retail and WoW Forever): the row stays, and
        -- the press settles refused, which is the guided row's (steps.fallBack).
        if (reason == "action_blocked" or reason == "action_forbidden")
            and self:AHPostRetailOrForever() then
            steps.fallBack(self, row, pending, reason)
            return false, "refused_by_client"
        end
        if result.unanswered and stillOpen() then
            steps.awaitRefusal(self, pending)
            return true, result
        end
        if stillOpen() then
            attempt.refusal = true
            attempt.blockReason = reason
            settleAttempt(self)
        end
        local rowWord = result.refusal.playerLocked and "player_locked" or reason
        setState(self, row, "blocked", rowWord)
        if rowWord == "player_locked" then row.sentence = result.refusal.sentence end
        -- The refusal left a split portion in the bags, and the row says so
        -- (AUC-D10 step 8) until its state next moves: the surface's detail line
        -- words a row from its reason code, which cannot carry this.
        row.splitStranded = result.refusal.stagedSplit == true or nil
        if result.refusal.needed ~= nil and type(result.refusal.sentence) == "string" then
            row.sentence = result.refusal.sentence
            row.funds = { needed = result.refusal.needed, have = result.refusal.have }
        end
        return false, rowWord, result.refusal
    end

    -- The window's deadline is armed whatever this bookkeeping does, a raise included.
    local noted, noteError = pcall(function()
        releaseRow(row)
        -- A post the client refused inside its own call, whose error closed the window
        -- already, listed nothing.
        if not (pending.done and pending.outcome == "failed") then
            notePosted(self, row, pending.quantity, pending)
            steps.rememberPost(self, pending)
        end
    end)
    if stillOpen() then
        attempt.depositCopper = prepared.depositCopper
        armWindowDeadline(self, pending)
    end
    if not noted then error(noteError, 0) end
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
    -- One lane, one call, chosen by an explicit branch: `row.commodity and
    -- ns.ConfirmPostCommodity or ns.ConfirmPostItem` would take the item call on a
    -- client that exports `PostCommodity` but not `ConfirmPostCommodity`. A missing
    -- confirm is `adapter_unsupported`, visibly.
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
    -- The confirm is a message like the post: into a shut gate it is not sent, and the
    -- client keeps holding the post for the next press.
    if not self:AHPostGateOpen() then return false, "client_busy" end
    -- Nor while the units it lists are in a locked slot (steps.lockStop): a lock clears, so
    -- the client keeps holding the post for the press after it.
    local locked = steps.lockStop(row, held.quantity)
    if locked ~= nil then return false, locked end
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
    local stop, stopSentence = nil, nil
    local bagRow = isLocalUid(row.taskUid)
    local heldBag, heldSlot = steps.locationSlot(tuple[1])
    if heldBag == nil or not locationHolds(tuple[1], row.itemId, row.variant, bagRow) then
        stop = "item_absent"
    elseif BBB.Containers.playerHeld(heldBag, heldSlot) then
        stop = "player_locked"
    elseif (row.commodity or held.quantity > 1) and BBB.Containers.playerHeldKey(row.itemId) then
        stop, stopSentence = "player_locked", steps.otherStackText()
    else
        local anchor, anchorReason = anchorSlot(row.itemId, row.variant, nil, bagRow)
        if anchor == nil then
            stop = anchorReason or "item_absent"
        elseif postableUnits(row, anchor.total) < held.quantity then
            stop = "qty_short"
        elseif steps.keptFree(self, row, anchor.total,
            bagRow and (planHolds()[row.identity] or 0) or 0) < held.quantity then
            stop, stopSentence = "qty_short", steps.keepText(self, row)
        elseif pending ~= nil then
            pending.bagsBefore = anchor.total
        end
    end
    if stop ~= nil then
        if pending ~= nil and attempt == pending and not attempt.done then
            attempt.refusal = true
            attempt.blockReason = stop == "player_locked" and "locally_ignored" or stop
            settleAttempt(self)
        end
        setState(self, row, "blocked", stop)
        if stopSentence then row.sentence = stopSentence end
        return false, stop
    end

    -- On Retail and WoW Forever the confirm is read for the game's refusal as the post call
    -- is (steps.stageModern): refused in the call or a frame after it, the post falls back to
    -- its guided row with nothing booked.
    local modernRules = self:AHPostRetailOrForever()
    local token = modernRules and ActionKit.armCall(self, taskUid, row.commodity
        and "C_AuctionHouse.ConfirmPostCommodity" or "C_AuctionHouse.ConfirmPostItem") or nil
    if BBB.ProbeRunMark then BBB.ProbeRunMark("call", row.itemId, held.quantity) end
    local ok = pcall(fn, unpack(tuple, 1, tuple.n))
    if BBB.ProbeRunMark then BBB.ProbeRunMark("answered", ok) end
    local verdict = token ~= nil and ActionKit.refusalVerdict(self, token) or nil
    if verdict ~= nil then
        steps.refused(verdict)
        setState(self, row, "ready", nil)
        steps.fallBack(self, row, pending, verdict)
        return false, "refused_by_client"
    end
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
    -- The wait opens before the units are noted, so a task this press lists in full is not
    -- done while the game may still refuse it (steps.runHolds).
    local open = pending ~= nil and attempt == pending and not attempt.done
    if open and modernRules then steps.awaitConfirmRefusal(pending) end
    if not (pending ~= nil and pending.done and pending.outcome == "failed") then
        -- What the attempt recorded where one is open: a multisell that settled short
        -- inside the call listed only what it saw.
        notePosted(self, row, pending ~= nil and pending.quantity or held.quantity, pending)
        if pending ~= nil then steps.rememberPost(self, pending) end
    end
    -- A client that announced nothing still gets a deadline rather than an open
    -- window: silence closes at `unknown`, which is what a later reconciliation
    -- matches against.
    if open and attempt == pending and not attempt.done then armWindowDeadline(self, pending) end
    return true, nil
end

-- The wait a confirm call keeps for the game to name it refused for this addon a frame later
-- (Retail and WoW Forever, observeHandler); the call answers nothing either way, so the wait
-- ends with nothing decided, and a task its press listed in full is done then.
function steps.awaitConfirmRefusal(pending)
    pending.confirmWait = true
    local function done()
        if not pending.confirmWait then return end
        pending.confirmWait = nil
        local owner = rowsByUid[pending.taskUid]
        if owner ~= nil and owner.state ~= "done" and listedInFull(owner) then
            setState(BBB, owner, "done", "task_listed")
            steps.repaintSoon(BBB)
        end
    end
    local timer = _G.C_Timer
    if not (type(timer) == "table" and callable(timer.After)
        and pcall(timer.After, math.max(0, tonumber(BBB.AH_POST_REFUSAL_SECONDS) or 1), done)) then
        done()
    end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

--- The visit's start. A queue is session-scoped and rebuilt on every dock open:
--- a stale queue is exactly the wrong thing to keep.
function BBB:OnAHPostShow()
    -- The rows go, and their cap holds with them: a listing that sold or ended before
    -- any read showed it holds no cap past the visit it was posted in. So do the
    -- earlier posts a press's baseline counts (unshownOf), but a multisell the client
    -- is still counting.
    queue, rowsByUid, reservations = {}, {}, {}
    unshownPosts = multisellTail ~= nil and { multisellTail } or {}
    if steps.awayRun ~= nil then unshownPosts[#unshownPosts + 1] = steps.awayRun end
    buildRun, focusedUid = nil, nil
    commodityVerdicts = {}
    steps.houseKeys = {}
    -- An owned read stamped before this moment is the last visit's, and the cap waits
    -- for this visit's (listedQuantity).
    visitStartedAt = frameClock()
    steps.visitOpen = true
    steps.oneAPress, steps.oneAPressNews, steps.boundMemo = nil, nil, nil
    steps.unreadCreated, steps.claimedId, steps.heldCreated = nil, nil, nil
    -- The next read mints the plan's rows and walks the bags afresh. The player's own
    -- terms are not the queue's, and survive the visit.
    mintedSequence, syncDirty = false, true
    armObserver(self)
    -- A run the house closed on is settled by a read this visit takes (steps.settleAway).
    if steps.awayRun ~= nil then
        local snapshot = steps.ownedRead(self)
        steps.awayRun.visitSerial = type(snapshot) == "table" and tonumber(snapshot.serial) or 0
    end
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
    -- On Retail and WoW Forever a window still open is closed now as its deadline would close
    -- it. A call that answered nothing was never sent: it closes as the decline it was. A press
    -- of several the game may list yet is followed past the close (steps.carry).
    if self:AHPostRetailOrForever() then
        if attempt ~= nil and not attempt.done and not attempt.awaiting then
            if attempt.unanswered then
                attempt.refusal, attempt.blockReason = true, "client_refused"
            else
                attempt.closing = true
            end
            settleAttempt(self)
        end
        local tail = multisellTail
        if tail ~= nil then
            if tail.several then steps.carry(self, tail) else endTail(self, "quiet") end
        end
    end
    -- Away from the house nothing is ready to post, the price quote's figure included.
    steps.visitOpen = nil
    steps.unreadCreated, steps.heldCreated = nil, nil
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
            row.refKey, row.suggest, row.capHolds = nil, nil, nil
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
    -- A lock pressed or released reaches the rows with no bag event (syncLocalRows).
    if not steps.lockHeard then
        steps.lockHeard = BBB.Containers.onLockChange(function() syncDirty = true end)
    end
    return true
end
