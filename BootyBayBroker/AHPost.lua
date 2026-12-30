-- AHPost.lua: posting auctions. One half ranks, prices and observes the rows; the other makes the
-- one protected call that lists an auction, always from a real click. The unit of each money
-- argument, where a mistake shows nowhere:
--   PostAuction(minBid, buyout, runTime, stackSize, numStacks, ack)   buyout = STACK TOTAL
--   C_AuctionHouse.PostItem(item, duration, quantity, bid, buyout)     PER ITEM, no bid
--   C_AuctionHouse.PostCommodity(item, duration, quantity, unitPrice)  PER UNIT

local ADDON_NAME, BBB = ...

local label = BBB.LocaleLabel

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- `X or default`, so a test can pin a value before this file loads.

-- How many presses one multi-stack `PostAuction` costs is unknown, so each click posts one stack.
BBB.AH_POST_MULTISELL_ENABLED = BBB.AH_POST_MULTISELL_ENABLED == true

-- Where the client takes no copper (AHPostPriceGrain), a price that is not whole silver fails silently.
BBB.COPPER_PER_SILVER = BBB.COPPER_PER_SILVER or 100

-- The least deposit WoW Forever's house charges for one auction, whatever its formula comes to.
BBB.FOREVER_MIN_DEPOSIT_COPPER = BBB.FOREVER_MIN_DEPOSIT_COPPER or 1

-- A modern post call that answered nothing waits this long for the game to report a refusal before
-- it counts as declined.
BBB.AH_POST_REFUSAL_SECONDS = BBB.AH_POST_REFUSAL_SECONDS or 1

-- Whether one Post press may list several identical single items on Retail and WoW Forever, read
-- at each call (BBB:AHPostSeveralPerPress); false makes every press list one.
if BBB.AH_POST_SEVERAL_ENABLED == nil then BBB.AH_POST_SEVERAL_ENABLED = true end

-- ── Closed vocabularies ─────────────────────────────────────────────────────

-- The website accepts only these words for a blocked task, and each needs a sentence in
-- REASON_TEXT.
BBB.AH_POST_BLOCK_REASONS = {
    "adapter_disabled", "adapter_unsupported", "wrong_generation", "wrong_character",
    "in_combat", "client_refused", "item_absent", "qty_short", "variant_unresolved",
    "cursor_stuck", "staging_mismatch", "insufficient_funds", "validation_failed",
    "action_blocked", "action_forbidden", "awaiting_client_confirmation", "locally_ignored",
}

local BLOCK_SET = {}
for _, reason in ipairs(BBB.AH_POST_BLOCK_REASONS) do BLOCK_SET[reason] = true end

-- The index 1-3 the post calls take, never hours.
local DURATION_BAND = { short = 1, medium = 2, long = 3 }

-- Every caged battle pet auctions as the Pet Cage item, so one id stands for thousands of pets at
-- as many prices.
local PET_CAGE_ITEM_ID = 82800

-- Functions, because Locales\enUS.lua loads after this file.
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

--- The sentence for a refusal, or nil for an unknown word, so no surface ever shows the word
--- itself.
function BBB:AHPostRefusalText(reason)
    local entry = type(reason) == "string" and REASON_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- A skip, not a block: the row says why and waits.
function BBB:AHPostSkipText()
    return label("AH_POST_SKIP_BELOW_MIN",
        "the price this would post at is under your min price")
end

--- The only refusal that changed anything: part of a split stack was left in the bags.
function BBB:AHPostSplitStrandedText()
    return label("AH_POST_SPLIT_STRANDED",
        "part of a stack was split off for this post and not used")
end

-- Neither half ends in punctuation, so they need the separator.
local function withSplitNote(sentence)
    local note = BBB:AHPostSplitStrandedText()
    if type(sentence) ~= "string" or sentence == "" then return note end
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", sentence, note)
end

-- ── Small helpers ───────────────────────────────────────────────────────────

local ActionKit = BBB.ActionKit

-- One table instead of many locals, to stay under Lua's limit of 200 locals in a chunk.
local steps = {}

local function callable(value)
    return type(value) == "function"
end

-- Every client read is guarded: this runs from a click handler, so a raise would reach the game's
-- error handler.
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

-- A refusal as every caller reads it. `player_locked` is reported to the website as
-- `locally_ignored`. That lock never clears by itself, so nothing waits on it.
local function refuse(reason, extra)
    local own = reason == "player_locked"
    local record = { reason = own and "locally_ignored"
        or (BLOCK_SET[reason] and reason or "validation_failed") }
    record.playerLocked = own or nil
    record.sentence = BBB:AHPostRefusalText(record.reason)
    -- A caller may replace the sentence with a more precise one, never the reason.
    for key, value in pairs(extra or {}) do
        if key ~= "reason" then record[key] = value end
    end
    return nil, record
end

-- A skip carries no `reason`: a block word would tell the website that the task cannot be done,
-- when only the market moved.
local function skipRecord()
    return {
        kind = "skip",
        skip = BBB.AH_SKIP_REASON_BELOW_MIN,
        sentence = BBB:AHPostSkipText(),
    }
end

-- ── The client surface, feature-detected per generation ─────────────────────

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

-- Nil where the client lacks any of the three. The deprecated `StartAuction` is not accepted
-- instead: its protection rules differ.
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

--- Whether this client can post at all; asks the server nothing.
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
-- Set only by a refusal of our own call, for the session.

local latched = false
-- Whether the action registry recorded the refusal too. Only then can the player's "try the button"
-- press lift the latch.
local latchFollowsRegistry = false

-- Lifts the latch once the registry says the player asked to try again.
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

function BBB:AHPostLatched()
    return latchStands()
end

local function latch(reason)
    latched = true
    latchFollowsRegistry = ActionKit.degrade(BBB, "post", reason)
end

-- A refusal of the modern post call itself: on Retail and WoW Forever the family moves to
-- its guided row through the registry and nothing is latched off, as buying falls back
-- (the press's own settle keeps the refusal for the visit); elsewhere the latch stands. A
-- refused press of several (`several`) turns off presses of several alone (settleAttempt), since
-- a press of one is another call.
function steps.refused(verdict, several)
    if several then return end
    if BBB:AHPostRetailOrForever() then
        ActionKit.degrade(BBB, "post", verdict)
        return
    end
    latch(verdict)
end

-- ── The money grain, and the unit at every boundary ─────────────────────────

-- The copper grain this client's post call accepts, and what decided it. `SupportsCopperValues`
-- does not exist on the legacy house, whose prices must not be floored for lack of it.
function BBB:AHPostPriceGrain()
    if self:AHPostGeneration() ~= "modern" then return 1, "legacy" end
    local ns = modernNamespace()
    local ok, supports = guarded(ns and ns.SupportsCopperValues)
    if ok and supports == true then return 1, "supports_copper" end
    if ok then return BBB.COPPER_PER_SILVER, "no_copper" end
    -- Unknown on the modern house: assume whole silver, since a copper price can fail silently.
    return BBB.COPPER_PER_SILVER, "unknown"
end

--- The deposit for `auctions` listings (default one) the client priced at `copper` in all, raised
--- on WoW Forever to its least per listing. A commodity post or a legacy stack is one listing; a
--- modern item post of N is N. Nil stays nil.
function BBB:AHHouseDeposit(copper, auctions)
    copper = tonumber(copper)
    if copper == nil then return nil end
    if not callable(self.GetGameVersion) then return copper end
    local ok, version = pcall(self.GetGameVersion, self)
    if not ok or version ~= "forever" then return copper end
    local least = (positiveInt(auctions) or 1) * (tonumber(BBB.FOREVER_MIN_DEPOSIT_COPPER) or 1)
    if copper < least then return least end
    return copper
end

-- The unit price the post will carry, or nil and why. The ceiling clamps, or asks the player
-- (`maxAsks`) where it came from a single listing or the last post, which would otherwise set the
-- price of every later post, or where the row's reading speaks against it. The grain rounds down,
-- since rounding up could pass the ceiling or undo the undercut. The floor refuses, and is checked
-- after the grain.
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

-- Answers the index 1-3 and its hours, or nil and the refusal word.
function BBB:AHPostDuration(code)
    local index = DURATION_BAND[code]
    if not index then return nil, "client_refused" end
    if not callable(self.WorkflowActionDurationHours) then return nil, "client_refused" end
    local ok, hours = pcall(self.WorkflowActionDurationHours, self, code)
    if not ok or type(hours) ~= "number" or hours <= 0 then return nil, "client_refused" end
    return index, hours
end

-- ── The bags: the anchor slot, and the variant identity that picks it ───────

-- Only the carried bags: container 5 is the first bank bag on the legacy layout, and the sell slot
-- cannot take a stack from there. Only a `bound` that is plainly true excludes a slot, since a
-- soulbound copy shares its id and link with an unbound one. The slot count is read raw, so a raise
-- is not taken for an empty bag.

-- `CreateFromBagAndSlot` is defined with a colon, so the table itself is passed as `self`.
local function itemLocationFor(bag, slot)
    local api = _G.ItemLocation
    if type(api) ~= "table" or not callable(api.CreateFromBagAndSlot) then return nil end
    local ok, handle = guarded(api.CreateFromBagAndSlot, api, bag, slot)
    if not ok or handle == nil then return nil end
    return handle
end

-- A version is what the house tells apart: the item key on the modern house, the link's random
-- suffix on the legacy one, where a negative suffix also needs the unique-id field. Matching the
-- item id alone would price one version against another and post the wrong stack. nil is the plain
-- item, a number is a suffix, and anything else is a string `a/b`, never with a `:`, which
-- separates the parts of a bag row's uid. `steps.houseKeys` holds the keys read this visit, by
-- link.
steps.houseKeys = {}

-- Whether the client holds an item's data; true where it cannot be asked.
function steps.itemLoaded(itemId)
    local ns = type(_G.C_Item) == "table" and _G.C_Item or {}
    local ok, cached = guarded(ns.IsItemDataCachedByID, itemId)
    if ok then return cached == true end
    local get = callable(ns.GetItemInfo) and ns.GetItemInfo or _G.GetItemInfo
    if not callable(get) then return true end
    local read, name = guarded(get, itemId)
    return read and type(name) == "string"
end

-- The house's own key for the item in a slot, or nil where it cannot be used. `pending`: the client
-- has not loaded the item yet.
function steps.houseKeyAt(bag, slot, itemId)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetItemKeyFromItem) then return nil end
    if not callable(BBB.AHSearchHouseKey) then return nil end
    local location = itemLocationFor(bag, slot)
    if location == nil then return nil end
    local ok, key = guarded(ns.GetItemKeyFromItem, location)
    if not ok then return nil end
    key = BBB.PlainValue(key)
    if key == nil and not steps.itemLoaded(itemId) then return nil, "pending" end
    return BBB:AHSearchHouseKey(key, itemId)
end

-- Whether the level in a held slot's key is just the item's own and names no version: always on WoW
-- Forever, where an item has one level, and for a commodity on Retail.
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
    return BBB.PlainValue(status) == (type(published) == "table" and published.Commodity or 2)
end

-- `%.0f`, never `%d`: Lua 5.1's `%d` casts through a 32-bit `long` on Windows. The crafted stats of a
-- key that has any (Retail 12.2.0) stand beside the level: `450.36.40/0`.
function steps.versionOfKey(key, ownLevel)
    local level, suffix = key.itemLevel, key.itemSuffix
    local first, second = key.craftedSecondaryStat1, key.craftedSecondaryStat2
    if first or second then
        return ("%.0f.%.0f.%.0f/%.0f"):format(level, first or 0, second or 0, suffix)
    end
    if suffix == 0 and (level == 0 or ownLevel) then return nil end
    if level == 0 and suffix >= 1 and suffix <= 99999 then return suffix end
    return ("%.0f/%.0f"):format(level, suffix)
end

-- The version a link names on the legacy house, and `ok`, `pending` (no readable link yet) or
-- `unaddressable` (a bonus list or a field that cannot be read).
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

-- The game has named the version, but no search here can ask about it.
function steps.unaddressableText()
    return label("AH_POST_BLOCK_VARIANT_UNADDRESSABLE",
        "this version of the item cannot be posted from here; post it by hand")
end

-- The stack is in Blizzard's own Sell slot.
function steps.sellSlotText()
    return label("AH_POST_ROW_SELL_SLOT",
        "it is in the auction house's Sell slot; post it there or take it out")
end

-- Locked by something else, such as a move or a trade, which will clear.
function steps.slotLockedText()
    return label("AH_POST_ROW_SLOT_LOCKED", "that stack is in use; try again in a moment")
end

-- A post of several units, or of a commodity, may draw on any stack of the item, so one stack the
-- player locked refuses it.
function steps.otherStackText()
    return label("ITEM_LOCK_OTHER_STACK", "Another stack is locked.")
end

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

-- The Sell slot is named only where the game's own sell frame holds one of the locked stacks.
function steps.lockedRefusal(anchor)
    if type(anchor) == "table" and anchor.sellHeld then
        return "sell_slot", steps.sellSlotText()
    end
    return "slot_locked", steps.slotLockedText()
end

function steps.retailNeedsKey(itemId)
    return callable(BBB.RetailRequiresVariant) and BBB.RetailRequiresVariant(itemId) == true
end

function steps.retailGear(itemId)
    if not callable(BBB.RetailItemHasOnePrice) or itemId == PET_CAGE_ITEM_ID then return false end
    local _, versioned = BBB:RetailItemHasOnePrice(itemId)
    return versioned == true
end

-- A key without a level can still name crafted stats. The link must independently prove
-- the piece's level and exactly those stats.
function steps.craftedKeyFits(link, key)
    if key.itemSuffix ~= 0 or not (key.craftedSecondaryStat1 or key.craftedSecondaryStat2)
        or not callable(BBB.RetailVariantKey) or not steps.retailGear(key.itemID) then return false end
    local exact, id = BBB.RetailVariantKey(link)
    if not exact or id ~= key.itemID then return false end
    local first, second = exact:match("^g:%d+:%d+:%d+:(%d+):(%d+)$")
    return tonumber(first) == (key.craftedSecondaryStat1 or 0)
        and tonumber(second) == (key.craftedSecondaryStat2 or 0)
end

-- The version a held slot posts as, its status (`ok`, `pending`, `unaddressable`) and the key it
-- was read from. Retail equipment can have a plain link even when the house must name its level.
local function variantOf(held, house)
    local link = held and held.link
    local needsKey = held and steps.retailNeedsKey(held.itemId)
    if not house then
        if needsKey then return nil, "unaddressable" end
        return steps.linkVersion(link)
    end
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parser) then return nil, "pending" end
    local id, variant, representable = parser(link)
    if not id then return nil, "pending" end
    if needsKey and id ~= held.itemId then return nil, "unaddressable" end
    local known = steps.houseKeys[link]
    if known and (not needsKey or (known.version and known.key.itemLevel > 0)) then
        return known.version, "ok", known.key
    end
    local key, unanswered = steps.houseKeyAt(held.bag, held.slot, id)
    if key == nil then
        if not needsKey and representable and variant == nil then return nil, "ok" end
        return nil, unanswered or "unaddressable"
    end
    local version = steps.versionOfKey(key, key.itemLevel ~= 0 and key.itemSuffix == 0
        and steps.levelIsOwn(held.bag, held.slot))
    if needsKey and (not version or (key.itemLevel == 0 and not steps.craftedKeyFits(link, key))) then
        return nil, "unaddressable"
    end
    steps.houseKeys[link] = { version = version, key = key }
    return version, "ok", key
end

-- Bag rows, and any string version, name the version by the modern house's key; a task from the
-- website names it as a link does.
function steps.byHouse(variant, bagRow)
    if BBB:AHPostGeneration() ~= "modern" then return false end
    return bagRow == true or type(variant) == "string"
end

function BBB:AHPostRetailOrForever()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

-- The client whose own Sell tab lists several single items from one click (its multisell): the
-- modern house of Retail and WoW Forever.
function steps.multisells(self)
    local modern = self:AHPostGeneration() == "modern"
    return modern and self:AHPostRetailOrForever() == true
end

--- Whether one Post press lists every identical single item of a bag row (steps.several), as the
--- game's own Sell tab does: until the server refuses such a press for the visit (steps.oneAPress),
--- or one is refused as an addon's call or goes quiet for the session (steps.oneASession), or
--- BBB.AH_POST_SEVERAL_ENABLED is off. BBB.AH_POST_MULTISELL_ENABLED is the legacy house's
--- switch, not this.
function BBB:AHPostSeveralPerPress()
    return BBB.AH_POST_SEVERAL_ENABLED == true and not steps.oneAPress and not steps.oneASession
        and steps.multisells(self)
end

-- Whether a row's press lists several at once: a bag row of single items whose every carried copy
-- is its own to list (`row.lot`, syncLocalRows), none kept back by a count the player typed
-- (`row.keptBack`). Each auction then uses up a copy of the row's, so no order of the game's events
-- lists one too many.
function steps.several(row)
    return row.lot ~= nil and row.commodity == false and positiveInt(row.stackSize) == 1
        and row.qty == row.have and BBB:AHPostSeveralPerPress()
end

-- Blizzard's modern Sell slot locks the item it holds. Posting that stack from here would empty the
-- slot under the game's own frame, whose deposit read then raises.
function steps.skipsLocked()
    local modern = BBB:AHPostGeneration() == "modern"
    return modern and BBB:AHPostRetailOrForever()
end

function steps.slotLocked(bag, slot, held)
    if held ~= nil and held.locked == true then return true end
    local ns = _G.C_Item
    if type(ns) ~= "table" or not callable(ns.IsLocked) then return false end
    local location = itemLocationFor(bag, slot)
    if location == nil then return false end
    local ok, locked = guarded(ns.IsLocked, location)
    return ok and locked == true
end

-- The bag slots the game's own sell frames hold, as `bag:slot` keys. Read only.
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

-- The slot a post stages from: the lowest unlocked one of the same item and version, or the first
-- that holds `want`, since a legacy post splits out of one slot. A stack the player locked never
-- counts. On the answer, `locked` means every matching slot is locked, `lockedUnits` are the units
-- in those, `total` counts all units, `largest` is the most one legacy post can stage, and
-- `sellHeld` says the game's sell frame holds one.
local function anchorSlot(itemId, variant, want, bagRow)
    local api = BBB.Containers.readApi()
    if not api then return nil, "item_absent" end
    local total, anchor, largest = 0, nil, 0
    local fit, lockedAnchor, lockedUnits, sellHeld = nil, nil, 0, false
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
                            lockedAnchor = lockedAnchor or { bag = bag, slot = slot, locked = true }
                        else
                            if not anchor then anchor = { bag = bag, slot = slot } end
                            if need and not fit and count >= need then fit = { bag = bag, slot = slot } end
                        end
                    end
                end
            end
        end
    end
    anchor = anchor or lockedAnchor
    if not anchor then
        if unreadable then return nil, "variant_unresolved" end
        if playerHeld then return nil, "player_locked" end
        if unaddressed then return nil, "adapter_unsupported", steps.unaddressableText() end
        return nil, "item_absent"
    end
    anchor = fit or anchor
    anchor.total = total
    anchor.lockedUnits = lockedUnits
    anchor.sellHeld = sellHeld or nil
    anchor.largest = largest
    return anchor
end

-- ── The bag slot, as the client addresses it ────────────────────────────────

-- Whether the location still holds the item at this version, since the bags may have been
-- reshuffled.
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
-- `GetAuctionSellItemInfo` gives only an id and a count, which an item of another random suffix
-- also matches. So the slot's link is read through a private tooltip that is never shown.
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

-- An unreadable slot is never taken for the right one.
local function sellSlotHolds(itemId, variant)
    local parser = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parser) then return false end
    local link = sellSlotLink()
    local slotVariant, status = steps.linkVersion(link)
    return parser(link) == itemId and status == "ok" and slotVariant == variant
end

-- ── Is this item a commodity? ───────────────────────────────────────────────

--- `commodity`, `item`, or nil and the refusal word. It chooses between two post calls, so both
--- client readers are asked and a disagreement refuses. With no such item in the bags only
--- `GetItemKeyInfo` can answer.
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
        -- Types are checked, because any addon can overwrite the global `Enum`. The numbers are the
        -- documented values.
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
    if infoOk and type(info) == "table" and type((BBB.PlainValue(info.isCommodity))) == "boolean" then
        crossed = info.isCommodity and "commodity" or "item"
    end
    if verdict == nil then
        if crossed == nil then return nil, "client_refused" end
        return crossed
    end
    if crossed ~= nil and crossed ~= verdict then return nil, "client_refused" end
    return verdict
end

-- ── The deposit ─────────────────────────────────────────────────────────────

-- The legacy deposit read answers for whatever is in the sell slot, so it must hold this post's
-- stack.
local function legacyStackStaged(itemId, stackSize)
    if not positiveInt(itemId) then return false end
    local ok, _, _, count, _, _, _, _, _, _, slotId = pcall(_G.GetAuctionSellItemInfo)
    if not ok or slotId ~= itemId then return false end
    if type(count) == "number" and positiveInt(stackSize) and count ~= stackSize then
        return false
    end
    return true
end

-- The whole post's deposit as the house charges it, or nil and `unknown`, or `unstaged` where the
-- legacy sell slot does not hold this post's stack yet. `bid` and `buyout` are stack totals.
-- `context` is `{ durationIndex, itemId, stackSize, numStacks, bid, buyout }` on legacy and `{
-- durationIndex, itemId | item, location?, quantity, commodity }` on modern.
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
    -- CalculateCommodityDeposit takes an item id, CalculateItemDeposit an ItemLocation; the wrong
    -- one raises.
    local itemId = positiveInt(context.itemId) or positiveInt(context.item)
    local ok, value
    if context.commodity then
        if not itemId then return nil, "unknown" end
        ok, value = guarded(ns.CalculateCommodityDeposit, itemId, index, context.quantity)
    else
        local location = context.location
        if location == nil and type(context.item) == "table" then location = context.item end
        if location == nil and itemId then
            -- The confirm bar knows only the item, so price the slot this post would stage from.
            local anchor = anchorSlot(itemId, context.variant, nil, context.bagRow)
            location = anchor and itemLocationFor(anchor.bag, anchor.slot) or nil
        end
        if location == nil then return nil, "unknown" end
        ok, value = guarded(ns.CalculateItemDeposit, location, index, context.quantity)
    end
    local deposit = ok and tonumber(value) or nil
    if deposit == nil or deposit < 0 then return nil, "unknown" end
    -- One commodity post is one auction; an item post of N is N.
    local auctions = context.commodity and 1 or positiveInt(context.quantity)
    return self:AHHouseDeposit(deposit, auctions)
end

-- Whether the player cannot cover the deposit, and the money read. An unread deposit still counts
-- as the house's least. Unreadable money refuses nothing: the client's own check then decides.
local function fundsShort(deposit, auctions)
    local need = deposit
    if need == nil then need = BBB:AHHouseDeposit(0, auctions) end
    if need == nil or need <= 0 then return false end
    local ok, money = guarded(_G.GetMoney)
    if not ok or type(money) ~= "number" then return false end
    return money < need, money
end

-- The sentence rounds the deposit up to whole silver as the game's own sell frame does; the check
-- used the exact figure.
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

--- Any refusal is `unavailable`: a query that did not run is not a market with no listings.
function BBB:AHPostSnapshotVerdict(ok, result, reason)
    if ok ~= true then return "unavailable", reason end
    if type(result) ~= "table" then return "unavailable", reason end
    local rows = result.rows
    if type(rows) ~= "table" or #rows == 0 then
        -- Every row was another version's, so the house did list something.
        if (tonumber(result.keyDropped) or 0) > 0 then return "unavailable", reason end
        -- No row of a listing that was not read to its end is not a listing without rows.
        if result.whole == false and result.soldOut ~= true then return "unavailable", reason end
        return "empty"
    end
    return "answered"
end

-- ── prepare: the adapter's own live revalidation ────────────────────────────

--- Checks everything the write needs against the client as it is now; nil and the refusal
--- otherwise.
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

    -- Refused before any client read: the website's item key has no species, so different pets
    -- would be taken for one another.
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
    if type(request.retailKey) ~= "nil" then
        if generation ~= "modern" or not itemKey.bagRow then return refuse("validation_failed") end
        if not callable(BBB.RetailVariantItemId) or BBB.RetailVariantItemId(request.retailKey) ~= itemId then
            return refuse("validation_failed")
        end
    end

    if ActionKit.inCombat("open") then return refuse("in_combat") end

    -- MatchesPlayerRegionCharacterKey compares, because the website writes the realm's display name
    -- and the client's key is normalized. An unreadable identity refuses.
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

    -- Found first: on the modern house the commodity status must be read against this slot's
    -- location, and against anything else the client raises.
    local variant = itemKey.variant
    local anchor, anchorReason, anchorSentence = anchorSlot(itemId, variant, action.stackSize,
        itemKey.bagRow)
    if not anchor then
        return refuse(anchorReason or "item_absent", { sentence = anchorSentence })
    end

    -- Checked again inside the click: a bag reshuffle can invalidate it while the total quantity
    -- still passes.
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

    local durationIndex = self:AHPostDuration(action.durationCode)
    if not durationIndex then return refuse("client_refused") end

    local stackSize = positiveInt(action.stackSize)
    if not stackSize then return refuse("validation_failed") end
    -- The item paths list one stack a click. A commodity is one call for the whole quantity.
    local numStacks = positiveInt(action.numStacks) or 1
    if not commodity and not BBB.AH_POST_MULTISELL_ENABLED then numStacks = 1 end

    local quantity = commodity and (stackSize * numStacks) or stackSize
    if (commodity or quantity > 1) and BBB.Containers.playerHeldKey(itemId) then
        return refuse("player_locked", { sentence = steps.otherStackText() })
    end
    if anchor.total < quantity then
        return refuse("qty_short", { have = anchor.total, want = quantity })
    end
    -- The post would need units that a locked slot holds.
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
        taskUid = request.taskUid,
        generation = generation,
        commodity = commodity,
        itemId = itemId,
        variant = variant,
        retailKey = request.retailKey,
        bagRow = itemKey.bagRow,
        bag = anchor.bag,
        slot = anchor.slot,
        stackSize = stackSize,
        numStacks = numStacks,
        quantity = quantity,
        -- One call of several of a bag row's single items (steps.several).
        several = request.several == true and not commodity and quantity > 1 or nil,
        unitCopper = price,
        durationIndex = durationIndex,
    }

    -- The legacy client answers for the stack in the sell slot, so `commit` reads it after staging.
    if generation == "modern" then
        prepared.item = handle
        prepared.depositCopper = self:AHPostDeposit({
            durationIndex = durationIndex, item = handle, itemId = itemId,
            quantity = quantity, commodity = commodity,
        })
        local short, purse = fundsShort(prepared.depositCopper, commodity and 1 or quantity)
        if short then return refuse("insufficient_funds", fundsRefusal(prepared.depositCopper, purse)) end
    end

    return prepared
end

-- ── commit: the one protected call, and the protocol that precedes it ──────
--
-- Reached only from a real OnClick. A test allows this file's bag moves only inside `commit`, so
-- the drop-back is written out there three times instead of shared.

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
-- When the house wants a warning acknowledged, its dialog's Accept re-posts only Blizzard's own
-- cached post, so for ours it does nothing. We never acknowledge it for the player. On legacy the
-- post stops and the row points at the house's own window; on modern the client holds the post for
-- the player's second press.
local POST_WARNING = "AUCTION_HOUSE_POST_WARNING"

-- How long after a declined post a late warning dialog counts as ours. Kept short, or it would take
-- down one the player raised in Blizzard's window.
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

local function warningIsOurs()
    local now = adapterClock()
    return declinedWarningUntil ~= nil and now ~= nil and now <= declinedWarningUntil
end

-- A post made by someone else (Blizzard's Sell page, another addon) ends that window: the next
-- warning may be for that post, and its Accept works. `steps.posting` marks our own call.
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

-- Takes down the dialog our post raised. It can also come a frame later, so this opens the short
-- window for it. Answers whether it was up.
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

local function clientWarningText()
    local text = _G.CONFIRM_AUCTION_POSTING_TEXT
    return type(text) == "string" and text or nil
end

-- Carries the client's own text, since the dialog that shows it is taken down.
local function warningRecordExtras()
    return {
        warning = true,
        warningText = clientWarningText(),
        sentence = label("AH_POST_BLOCK_CLIENT_WARNING",
            "the auction house warned about posting right now, so nothing was posted;"
            .. " post it in the auction house's own window to accept the warning"),
    }
end

-- A bag event can come after the click. Bypass the link cache and check the actual
-- handle, plus every copy the game could choose when it lists several.
function steps.retailPostHolds(handle, itemId, quantity, key)
    if key == nil then return true end
    local house, api = modernNamespace(), BBB.Containers.readApi()
    local bag, slot = steps.locationSlot(handle)
    if bag == nil or not api or not house or not callable(BBB.RetailVariantKey) then return false end
    local function matches(held, location)
        if not held or held.itemId ~= itemId or held.bound or held.locked or held.count < 1
            or location == nil or BBB.Containers.playerHeld(held.bag, held.slot) then return false end
        local ok, live = guarded(house.GetItemKeyFromItem, location)
        live = ok and BBB.PlainValue(live) or nil
        return type(live) == "table" and BBB.RetailVariantKey(held.link, live) == key
    end
    if quantity > 1 then
        local count, scratch = 0, {}
        for _, at in ipairs(BBB.Containers.carriedBags()) do
            local slots = BBB.Containers.sizeOf(at)
            if slots == nil then return false end
            for i = 1, slots do
                local held, unread = BBB.Containers.readSlot(api, at, i, scratch, true)
                if unread then return false end
                if held and held.itemId == itemId and not held.bound then
                    if not matches(held, itemLocationFor(at, i)) then return false end
                    count = count + held.count
                end
            end
        end
        if count < quantity then return false end
    end
    return matches(BBB.Containers.readSlot(api, bag, slot, nil, true), handle)
end

-- The modern half of `commit`. The legacy half stays in `commit` itself, where its bag moves are
-- allowed.
function steps.stageModern(prepared)
    local surface = modernSurface(prepared.commodity)
    if not surface then return commitRefusal(prepared, "adapter_unsupported") end

    local handle = prepared.item
    if type(handle) == "table" and callable(handle.IsValid) then
        local ok, valid = pcall(handle.IsValid, handle)
        if not ok or valid ~= true then
            -- The bags were reshuffled since the row was built: find the slot again once, else
            -- stop.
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

    -- A location that names no slot could not be checked for the player's lock, so nothing is
    -- posted.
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
    -- Kept whole: a `needsConfirmation` answer must be confirmed with exactly these arguments. The
    -- nil is the bid, since we post with a buyout only.
    local tuple
    if prepared.commodity then
        tuple = { n = 4, handle, prepared.durationIndex, prepared.quantity,
            prepared.unitCopper }
    else
        tuple = { n = 5, handle, prepared.durationIndex, prepared.quantity,
            nil, prepared.unitCopper }
    end
    tuple.retailKey = prepared.retailKey
    declinedWarningUntil = nil
    -- A dialog already up belongs to a post the player made by hand, and its Accept works.
    local playersDialog = warningDialogUp()
    if not steps.retailPostHolds(handle, prepared.itemId, prepared.quantity, prepared.retailKey) then
        BBB:AHPostMarkDirty()
        return commitRefusal(prepared, "staging_mismatch")
    end
    local token = ActionKit.armCall(BBB, prepared.taskUid, call)
    steps.posting = true
    -- From here on an error of ours loses only the game's answer (BBB:AHPostConfirm).
    prepared.sent = true
    local called, answered = pcall(surface.post, unpack(tuple, 1, tuple.n))
    steps.posting = nil
    local verdict = ActionKit.refusalVerdict(BBB, token)
    if verdict then
        steps.refused(verdict, prepared.several)
        return commitResult(prepared, select(2, refuse(verdict, { call = call })),
            { call = call })
    end
    -- `true` asks for a second press by the player, so the row waits and carries the arguments for
    -- it. Never call `ConfirmPostItem` without that press. The player's own dialog is left alone.
    if called and answered == true then
        if not playersDialog then takeDeadWarningDown() end
        return commitResult(prepared,
            select(2, refuse("awaiting_client_confirmation", { call = call })),
            { call = call, needsConfirmation = true, pendingPost = tuple,
                warningText = clientWarningText() })
    end
    if not called or answered == nil then
        -- The modern call answers a boolean when it runs, so nil means it did not. The game may
        -- name the refusal a frame later, which steps.awaitRefusal waits for.
        return commitResult(prepared, select(2, refuse("client_refused", { call = call })),
            { call = call, unanswered = (called and BBB:AHPostRetailOrForever()) or nil })
    end
    return commitResult(prepared, nil, { call = call })
end

local function commit(prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(nil, "validation_failed")
    end
    if latchStands() then return commitRefusal(prepared, "adapter_unsupported") end

    -- The row may have been armed before the client said which kind of auction house it has.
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

        -- Whether the sell slot already holds exactly this stack. A match skips staging, so an
        -- unreadable version counts as no match.
        local slotOk, _, _, slotCount, _, _, _, _, _, _, slotId =
            pcall(_G.GetAuctionSellItemInfo)
        local alreadyStaged = slotOk and slotId == prepared.itemId
            and (slotCount == nil or slotCount == prepared.stackSize)
            and sellSlotHolds(prepared.itemId, prepared.variant)
        if slotOk and slotId ~= nil and not alreadyStaged then
            -- Another item is in the slot; ours never goes in on top of it.
            guarded(_G.CancelSell)
        end

        if not alreadyStaged then
            -- Whatever is on the cursor is the player's: refuse, never clear it.
            local cursorOk, kind = guarded(_G.GetCursorInfo)
            if cursorOk and kind ~= nil then
                return commitRefusal(prepared, "cursor_stuck")
            end

            -- Read the slot again: the bags may have been reshuffled since the row was built.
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
                -- `SplitContainerItem` puts the portion on the cursor, not in a free slot, so a
                -- ClearCursor before the click would drop it back.
                if not callable(splitCall) then
                    return commitRefusal(prepared, "adapter_unsupported")
                end
                local token = ActionKit.armCall(BBB, prepared.taskUid, "SplitContainerItem")
                guarded(splitCall, prepared.bag, prepared.slot, prepared.stackSize)
                local verdict = ActionKit.refusalVerdict(BBB, token)
                local held = select(2, guarded(_G.GetCursorInfo))
                if held == nil then
                    -- Nothing reached the cursor, so no stack was split. Only a refusal the client
                    -- named latches posting off.
                    if verdict then
                        latch(verdict)
                        return commitRefusal(prepared, "adapter_unsupported")
                    end
                    return commitRefusal(prepared, "client_refused")
                end
                splitStranded = true
            else
                -- The cursor was empty above, so this can only clear our own.
                if not callable(pickupCall) then
                    return commitRefusal(prepared, "adapter_unsupported")
                end
                guarded(_G.ClearCursor)
                local token = ActionKit.armCall(BBB, prepared.taskUid, "PickupContainerItem")
                guarded(pickupCall, prepared.bag, prepared.slot)
                local verdict = ActionKit.refusalVerdict(BBB, token)
                local held = select(2, guarded(_G.GetCursorInfo))
                if held == nil then
                    -- The client may refuse a pickup from addon code. Latch it and say so, instead
                    -- of leaving an empty sell slot.
                    latch(verdict or "adapter_unsupported")
                    return commitRefusal(prepared, "adapter_unsupported")
                end
            end

            guarded(_G.ClickAuctionSellItemButton)

            -- Read back what was staged. Only a count the client states is compared.
            local readOk, _, _, count, _, _, _, _, _, _, id = pcall(_G.GetAuctionSellItemInfo)
            if not readOk or id ~= prepared.itemId
                or (type(count) == "number" and count ~= prepared.stackSize) then
                -- CancelSell hands back a staged stack, but not a split portion still on the
                -- cursor. That gets one attempt to drop it on the slot it came from.
                guarded(_G.CancelSell)
                if splitStranded and select(2, guarded(_G.GetCursorInfo)) ~= nil then
                    local back = _G.C_Container
                    if type(back) == "table" and callable(back.PickupContainerItem) then
                        guarded(back.PickupContainerItem, prepared.bag, prepared.slot)
                    else
                        guarded(_G.PickupContainerItem, prepared.bag, prepared.slot)
                    end
                end
                guarded(_G.ClearCursor)
                return commitResult(prepared, select(2, refuse("staging_mismatch", {
                    stagedSplit = splitStranded,
                    sentence = splitStranded
                        and withSplitNote(BBB:AHPostRefusalText("staging_mismatch"))
                        or nil,
                })))
            end
        end

        -- The stack's total, for both the deposit read and `PostAuction`.
        local buyout = prepared.unitCopper * prepared.stackSize

        -- Our own stack is in the sell slot now, so the deposit read is about this post.
        local deposit = BBB:AHPostDeposit({
            durationIndex = prepared.durationIndex, itemId = prepared.itemId,
            stackSize = prepared.stackSize, numStacks = prepared.numStacks,
            bid = buyout, buyout = buyout,
        })
        prepared.depositCopper = deposit
        local short, purse = fundsShort(deposit, prepared.numStacks)
        if short then
            -- The stack is already split here too: name it, and make the same one attempt to drop
            -- the portion back.
            guarded(_G.CancelSell)
            if splitStranded and select(2, guarded(_G.GetCursorInfo)) ~= nil then
                local back = _G.C_Container
                if type(back) == "table" and callable(back.PickupContainerItem) then
                    guarded(back.PickupContainerItem, prepared.bag, prepared.slot)
                else
                    guarded(_G.PickupContainerItem, prepared.bag, prepared.slot)
                end
            end
            guarded(_G.ClearCursor)
            local extra = fundsRefusal(deposit, purse)
            extra.stagedSplit = splitStranded
            if splitStranded then
                extra.sentence = withSplitNote(extra.sentence
                    or BBB:AHPostRefusalText("insufficient_funds"))
            end
            return commitRefusal(prepared, "insufficient_funds", extra)
        end

        -- The last argument acknowledges the client's warning. Always false: only the player may
        -- accept it.
        local token = ActionKit.armCall(BBB, prepared.taskUid, "PostAuction")
        -- The legacy client usually answers nothing whether the post worked or not; the queue half
        -- finds out.
        declinedWarningUntil = nil
        prepared.sent = true
        local called, answered = pcall(surface.post, buyout, buyout, prepared.durationIndex,
            prepared.stackSize, prepared.numStacks, false)
        local verdict = ActionKit.refusalVerdict(BBB, token)
        -- Not ClearCursor yet: the drop-back below needs what is on the cursor.
        guarded(_G.CancelSell)

        -- False with no refusal named is the client's warning.
        local warned = false
        if called and answered == false and not verdict then
            warned = takeDeadWarningDown()
        end

        if verdict or not called or answered == false then
            if verdict then latch(verdict) end
            local reason = verdict or "client_refused"
            local extras = { stagedSplit = splitStranded, call = "PostAuction" }
            if warned then
                for key, value in pairs(warningRecordExtras()) do extras[key] = value end
            end
            local record = select(2, refuse(reason, extras))
            if splitStranded then
                -- CancelSell hands the portion back without merging it, so the sentence names the
                -- split. A portion still on the cursor gets one attempt to drop it back.
                record.sentence = withSplitNote(record.sentence)
                if select(2, guarded(_G.GetCursorInfo)) ~= nil then
                    local back = _G.C_Container
                    if type(back) == "table" and callable(back.PickupContainerItem) then
                        guarded(back.PickupContainerItem, prepared.bag, prepared.slot)
                    else
                        guarded(_G.PickupContainerItem, prepared.bag, prepared.slot)
                    end
                end
            end
            guarded(_G.ClearCursor)
            return commitResult(prepared, record, { call = "PostAuction" })
        end
        guarded(_G.ClearCursor)
        return commitResult(prepared, nil, { call = "PostAuction" })
    end

    return steps.stageModern(prepared)
end

-- ── The adapter ─────────────────────────────────────────────────────────────

local function enabled()
    -- Stays off after a refusal until the player asks to try again.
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

-- Records which kind of auction house the arm was made for; `commit` checks it again.
local function arm(prepared)
    if type(prepared) ~= "table" then return false end
    prepared.armToken = ActionKit.armCall(BBB, prepared.taskUid, nil)
    return true
end

BBB:RegisterActionAdapter({
    family = "post",
    enabled = enabled,
    describe = describe,
    arm = arm,
    commit = commit,
})

-- ═══ THE QUEUE HALF ═════════════════════════════════════════════════════════
--
-- Which row, at what price, when it may arm, and what happened afterwards. The lowest price leaves
-- out the player's own listings, or the price would walk itself down. A read that cannot support
-- the sums blocks the row. The press sends no query: a price too old disarms the row and the click
-- prices it again. No timer ever posts.

-- ── Queue tunables ──────────────────────────────────────────────────────────
--
-- Each is `X or default`, so a test can pin it and a second load keeps the first value.
-- A priced row keeps its reading for the visit and names its age: the arming window
-- (`AHPostRevalidateMaxAge`) is what keeps an old figure from posting.

-- How many rows one build prices ahead of the player; the rest are priced on focus.
BBB.AH_QUEUE_BUILD_MAX_ITEMS = BBB.AH_QUEUE_BUILD_MAX_ITEMS or 40

-- Shorter would read a slow server as silence; longer would take the player's next post for this
-- one.
BBB.AH_POST_OBSERVE_TIMEOUT = BBB.AH_POST_OBSERVE_TIMEOUT or 10

-- Longer than the outcome window, because the player is reading the game's warning. After it the
-- row stops offering the press, since nothing would watch the auction it lists.
BBB.AH_POST_AWAIT_TIMEOUT = BBB.AH_POST_AWAIT_TIMEOUT or 60

-- How long after a post failed on the house's error alone a late auction still counts as its. The
-- error names no auction, and a queued post can answer after the window; later than this the
-- auction may be another post's.
BBB.AH_POST_LATE_ANSWER_SECONDS = BBB.AH_POST_LATE_ANSWER_SECONDS or 60

-- Bounds the saved totals (`ahActions.listed`), one row per task revision posted. A row the current
-- plan still carries is never dropped.
BBB.AH_POST_LISTED_MAX = BBB.AH_POST_LISTED_MAX or 200

-- Retail and WoW Forever: how long a price reading stands before a press reads it again. The row
-- shows its age.
BBB.AH_POST_READING_MAX_AGE = BBB.AH_POST_READING_MAX_AGE or 300

-- Whether the next row's search runs while the player confirms this one, so that row can arm at
-- once.
BBB.AH_POST_PREWARM_ENABLED = BBB.AH_POST_PREWARM_ENABLED ~= false

-- ── Sentences ───────────────────────────────────────────────────────────────
--
-- Functions, because Locales\enUS.lua loads after this file.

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

function BBB:AHPostDeferText(reason)
    local entry = type(reason) == "string" and DEFER_TEXT[reason] or nil
    if not entry then return nil end
    return entry()
end

--- The sentence for an outcome the observation window closed on. Of a failed post, `clientError` is the
--- house's own error code it was refused with, and `stopped` why the lane stopped one that nobody refused
--- (steps.stopRun) and that the player's own list then shows none of (`AHPostOutcome()` has both).
function BBB:AHPostOutcomeText(outcome, clientError, stopped)
    if outcome == "confirmed" then
        return label("AH_POST_OUTCOME_CONFIRMED", "Listed")
    elseif outcome == "failed" and stopped == "locked" then
        return steps.otherStackText()
    elseif outcome == "failed" then
        local failed = stopped and label("AH_SEARCH_NO_ANSWER", "the auction house did not answer")
            or label("AH_POST_OUTCOME_FAILED", "the game refused the post; nothing was listed")
        -- A Retail self-found character cannot use the auction house: say it in the client's own
        -- words.
        local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseError or nil
        local selfFound = type(enum) == "table" and tonumber(enum.SelfFound) or nil
        local own = rawget(_G, "ERR_PLAYER_IS_SELF_FOUND_CANNOT_USE_AUCTION_HOUSE")
        if selfFound ~= nil and tonumber(clientError) == selfFound
            and type(own) == "string" and own ~= "" then
            failed = own
        end
        if steps.oneAPressNews then
            return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", failed,
                label("AH_POST_ONE_A_PRESS", "posting one at a time for now"))
        end
        return failed
    elseif outcome == "unknown" then
        -- "Price all items" reads the auctions again, which settles an unknown post.
        return label("AH_POST_OUTCOME_UNKNOWN",
            "the post could not be confirmed; check My auctions, then press Price all items"
            .. " to carry on")
    end
    return nil
end

function BBB:AHPostDiffText(diff)
    if type(diff) ~= "table" then return nil end
    if diff.kind == "shortfall" and type(diff.kept) == "string" then
        -- The bags hold enough, but some of it has to stay (BBB:NeededStacks).
        return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", diff.kept,
            BBB.FormatLabel("AH_POST_DIFF_SHORTFALL", "post %d instead of %d", diff.now or 0,
                diff.was or 0))
    elseif diff.kind == "shortfall" then
        -- An item press lists one stack, so "post 8 instead of 24" would read as a cut to a third.
        -- A commodity is listed in one call, so the short form is right there.
        if diff.commodity ~= true and tonumber(diff.have) ~= nil then
            return BBB.FormatLabel("AUC_DIFF_SHORT_BAGS",
                "your bags hold %d of the %d left to post; this press lists %d",
                tonumber(diff.have), tonumber(diff.left) or diff.was or 0, diff.now or 0)
        end
        return BBB.FormatLabel("AH_POST_DIFF_SHORTFALL",
            "post %d instead of %d", diff.now or 0, diff.was or 0)
    elseif diff.kind == "price_moved" then
        local ok, coins = pcall(BBB.FormatMoneyIcons, BBB, diff.now or 0)
        return BBB.FormatLabel("AH_POST_DIFF_PRICE_MOVED", "the price moved to %s each",
            (ok and type(coins) == "string") and coins or "")
    elseif diff.kind == "cap_reduced" then
        return BBB.FormatLabel("AH_POST_DIFF_CAP_REDUCED",
            "this task's posting limit allows %d more", diff.now or 0)
    elseif diff.kind == "low_price" then
        -- Two lines, so neither figure folds: the task list's price, then the vendor's or the
        -- market value with its age.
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

local function lowestUnknownText()
    return label("AH_POST_BLOCK_LOWEST_UNKNOWN",
        "the whole market could not be read; nothing was undercut")
end

-- Only refusals that no other table has a sentence for.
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
    -- The client's message queue is full; nothing was sent. This is the bar's sentence, never the
    -- row's state.
    client_busy = function()
        return label("AH_POST_ROW_CLIENT_BUSY",
            "Nothing posted: the auction house is busy with another request."
            .. " Press again in a moment.")
    end,
    -- A locked slot holds the stack. Nothing was sent and the row keeps its state.
    sell_slot = steps.sellSlotText,
    slot_locked = steps.slotLockedText,
    player_locked = function() return label("ITEM_LOCK_REASON", "Locked") end,
    cap_exceeded = function()
        return label("AH_POST_ROW_TASK_LIMIT",
            "this task's posting limit for this item is already reached")
    end,
    -- The row has listed all its task asked for.
    task_listed = function()
        return label("AH_POST_ROW_TASK_LISTED", "listed in full; nothing left to post")
    end,
}

--- The sentence for a row's refusal, whichever table names it. At a neutral house the row's reason
--- is `wrong_realm`, the only word the website accepts for it, so `row` says which one is meant.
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

-- Nil, not 0, without a clock: with 0 every reading would look fresh.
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

-- A money leaf is `{ copper, source }`, or `{ reason }` where there is no figure. That must never
-- read as 0, or a floor would let the row post at any price.
local function leafCopper(leaf)
    if type(leaf) ~= "table" then return nil end
    local copper = tonumber(leaf.copper)
    if copper == nil or copper ~= copper or copper < 0 then return nil end
    if copper ~= math.floor(copper) or copper >= 2 ^ 53 then return nil end
    return copper
end

-- `i:<id>` or `i:<id>:<suffix>`. A key that does not parse refuses the row; matching by id alone
-- could post another version.
local function parseItemKey(key)
    if type(key) ~= "string" then return nil, nil end
    local id, suffix = key:match("^i:(%d+):(%d+)$")
    if id then return tonumber(id), tonumber(suffix) end
    id = key:match("^i:(%d+)$")
    if id then return tonumber(id), nil end
    return nil, nil
end

-- Item and version: two random-suffix greens with one id are different stacks.
local function identityKey(itemId, variant)
    return tostring(itemId) .. ":" .. tostring(variant or 0)
end

-- ── Lane state ──────────────────────────────────────────────────────────────
--
-- For the session only: a stale queue or reservation must never be saved.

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
-- When this visit to the auction house began, by frameClock. The posting cap is never measured
-- against a read of the player's auctions from before it.
local visitStartedAt = nil
-- A post whose window closed while the client was still listing its run. It is followed to the end
-- the client names, and nothing else posts meanwhile.
local multisellTail = nil
-- A post whose window closed `failed` on the red error alone, or a stopped run nothing was seen
-- of (settleAttempt), watched for AH_POST_LATE_ANSWER_SECONDS: an auction the owned list
-- names as its own, or a read showing it, reopens it as the attempt (steps.reopenLate), which
-- books it once. Unlike multisellTail it holds no press back; a new press ends it.
local errorTail = nil
-- This visit's posts that the last read of the player's auctions does not show in full. A later
-- post of the same listing must count them itself.
local unshownPosts = {}
-- What each task was seen to list, `uid@revision` -> `{ qty, completed, at }`. Stands in only where
-- the saved store cannot be read.
local listedTally = {}
-- Set for one queue read, so it is worked out once and not per row; false where there is no market,
-- nil outside a read.
local termsKeyHeld = nil
-- The unit prices the player's own auctions show, for one queue read: false until first asked, nil
-- outside a read.
local ownUnitsHeld = nil

-- ── The arming window, DERIVED ──────────────────────────────────────────────

--- The slowest search round trip seen, in seconds. A fixed window would leave rows on a slow
--- auction house always out of date.
function BBB:AHPostObserveRoundTrip(seconds)
    local value = tonumber(seconds)
    if value == nil or value ~= value or value < 0 or value >= math.huge then
        return roundTripSeconds
    end
    if value > roundTripSeconds then roundTripSeconds = value end
    return roundTripSeconds
end

-- How old a priced row may be and still arm: the larger of a floor and four times the slowest round
-- trip, with a word for which one decided. On Retail and WoW Forever the floor is
-- AH_POST_READING_MAX_AGE, which the Post press also uses, so a press drawn as armed is not refused
-- as stale.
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

-- ── The market key ──────────────────────────────────────────────────────────

--- Built here, not read from BBB:GetRealmKey(), which drops the faction on Retail: the website
--- scopes every task by realm and faction.
function BBB:AHPostMarketKey()
    -- Nil while no realm is known. GetRealmName would answer a placeholder then.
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

--- The market the player's remembered terms are kept per: a WoW Forever goblin house is a
--- market of its own, `<Realm>-Neutral`, with the desktop app or without it, so its prices
--- never shape the faction house's rows; anywhere else the market key.
function BBB:AHPostTermsMarketKey()
    local market = self:AHPostMarketKey()
    if market == nil or not steps.goblinHouse(self) then return market end
    return (market:gsub("%-[^%-]*$", "")) .. "-Neutral"
end

-- ── The pricing rule ────────────────────────────────────────────────────────

-- The unit price a row would post at, or nil and the word that stopped it. A query that never ran
-- blocks. An undercut of a `partial` or `owner_unknown` reading blocks too, since the listing may
-- be the player's own and the price would walk itself down. `snapshot` is `{ state, lowest, scope
-- }`.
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
        -- Nobody else is selling.
        candidate = tonumber(action.normalUnitCopper) or tonumber(action.unitBuyoutCopper)
        if candidate == nil then return nil, "validation_failed" end
    elseif snapshot.own == true then
        -- The lowest listing is the player's own: match it, never undercut it.
        candidate = steps.ownMatch(self, lowest)
    else
        candidate = lowest - undercut
        -- The game has no price under one copper.
        if candidate < 1 then candidate = 1 end
    end
    local price, why = self:AHPostUnitPrice(action, candidate)
    if why == BBB.AH_SKIP_REASON_BELOW_MIN and lowest ~= nil and self:AHPostRetailOrForever() then
        local held = steps.heldToFloor(self, action, lowest)
        if held ~= nil then return held end
    end
    return price, why
end

-- The first price the house takes at or over the player's own listing, so rounding never undercuts
-- it.
function steps.ownMatch(self, lowest)
    local grain = self:AHPostPriceGrain()
    if grain > 1 then return math.ceil(lowest / grain) * grain end
    return lowest
end

-- Where the undercut or the rounding alone took the price under the floor, post at the floor
-- instead, but never over the lowest listing or the ceiling. Nil leaves the skip standing.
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

-- Whether an answer with listings holds the house's cheapest ones: read to its end, or cheapest first by a sort
-- the house is seen to have taken, so that everything past the pages read is dearer.
function steps.cheapestRead(result)
    return result.whole == true or result.sortPinned == true and result.sortConfirmed == true
end

--- Whether one search's answer may stand as a reading on the page that did not ask it (AHPostTakeAnswer and
--- AHCancelTakeAnswer): it holds the cheapest listings of the version asked and none whose version went
--- unread, or it is the search's own word that nobody else sells.
function BBB:AHPostAnswerWhole(ok, result, reason)
    if ok ~= true then return reason == "own_auction_only" end
    if type(result) ~= "table" or (tonumber(result.versionUnread) or 0) > 0 then return false end
    if type(result.rows) ~= "table" or #result.rows == 0 then return result.soldOut == true end
    return steps.cheapestRead(result)
end

-- The lowest competing price per unit and how far it can be trusted. Rows arrive cheapest first, each
-- with a count and a buyout, without the player's own listings and those with a bid alone.
-- - `market`: the house's cheapest listings were read (steps.cheapestRead).
-- - `partial`: a capped read that cannot say so.
-- - `owner_unknown`: a row at that price has no owner yet, so it may be the player's own.
-- - `empty`: nobody else is selling.
local function lowestOf(result)
    if type(result) ~= "table" then return nil, "empty" end
    local rows = result.rows
    if type(rows) ~= "table" or #rows == 0 then return nil, "empty" end
    local lowest = math.floor(rows[1].buyoutCopper / rows[1].count)

    local scope = steps.cheapestRead(result) and "market" or "partial"

    -- The cheapest rows are the likeliest to have no owner yet, so only one at or below the lowest
    -- price counts. Refusing on any would block most rows on a busy realm.
    for _, row in ipairs(rows) do
        if row.hasAllInfo == false and math.floor(row.buyoutCopper / row.count) <= lowest then
            scope = "owner_unknown"
        end
    end
    return lowest, scope
end

-- ── The saved store ─────────────────────────────────────────────────────────

-- `listed` alone (tallyRows). A new account generation empties it, so nothing is carried over from the
-- old one.
local function actionStore(self)
    local generation = callable(self.CollectionGeneration)
        and self:CollectionGeneration() or nil
    if generation == nil then return nil end
    local ok, store = pcall(self.GlobalTable, self, "ahActions")
    if not ok or type(store) ~= "table" then return nil end
    if store.generation ~= generation then store.generation, store.listed = generation, nil end
    -- A log of unconfirmed posts that older saved files hold and nothing reads.
    store.pending, store.ordinal = nil, nil
    return store
end

-- ── Receipts ────────────────────────────────────────────────────────────────

-- A row the bags made writes no receipt. The last argument is the state the press was made under.
local receipt = ActionKit.taskReceipt

-- ── The rows ────────────────────────────────────────────────────────────────

-- Declared here because functions above their definitions call them; without this they would be nil
-- globals until the first call.
local setState, settleRow, stopWithDiff
local estimateFor, termsKeyOf, ensureSynced, applySnapshot, referenceKeyOf, commodityOf

-- A row made from the player's bags, not from a task list.
local LOCAL_UID_PREFIX = "local:"

local function isLocalUid(uid)
    return type(uid) == "string" and uid:sub(1, #LOCAL_UID_PREFIX) == LOCAL_UID_PREFIX
end

-- Never more than the task's `qty`, which the website does not tie to stack size times stack count.
local function planTotal(row)
    local total = (positiveInt(row.stackSize) or 0) * (positiveInt(row.numStacks) or 1)
    local asked = type(row.action) == "table" and positiveInt(row.action.qty) or nil
    if asked ~= nil and asked < total then total = asked end
    return total
end

-- How many units the row still means to post: a plan row's total (planTotal) less what it
-- has already listed this visit. A bag row is re-derived from the bags after every post,
-- so its shape is already what is left, none at all where a typed count keeps the rest.
local function leftQuantity(row)
    local left
    if isLocalUid(row.taskUid) then
        left = (positiveInt(row.stackSize) or 0) * (tonumber(row.numStacks) or 1)
    else
        left = planTotal(row) - (tonumber(row.posted) or 0)
    end
    if left < 0 then left = 0 end
    return left
end

-- How many of `total` units in the bags a row may list: a task-list row leaves the units
-- its operation keeps (`keepQty`) where they are, and a bag row those a typed count keeps
-- back (`keptBack`).
local function postableUnits(row, total)
    local units = (tonumber(total) or 0) - (tonumber(row.keptBack) or 0)
    if not isLocalUid(row.taskUid) and type(row.action) == "table" then
        units = units - (tonumber(row.action.keepQty) or 0)
    end
    if units < 0 then units = 0 end
    return units
end

-- The refusal word where a press of `quantity` would need units in a locked slot, or nil.
function steps.lockStop(row, quantity)
    if not steps.skipsLocked() then return nil end
    local ok, anchor = pcall(anchorSlot, row.itemId, row.variant, nil, isLocalUid(row.taskUid))
    if not ok or type(anchor) ~= "table" or (anchor.lockedUnits or 0) <= 0 then return nil end
    -- A second press replays its own location, so only that slot decides; free units elsewhere do
    -- not help.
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
    -- A locked piece may as well be one a typed count keeps back.
    local locked = math.max(0, anchor.lockedUnits - (tonumber(row.keptBack) or 0))
    if postableUnits(row, anchor.total - locked) >= (tonumber(quantity) or 1) then return nil end
    return (steps.lockedRefusal(anchor))
end

-- Whether a second press of this row is one the game may still refuse a frame later (Retail and
-- WoW Forever, steps.awaitConfirmRefusal).
function steps.confirmHolds(row)
    return attempt ~= nil and not attempt.done and attempt.confirmWait == true
        and attempt.taskUid == row.taskUid
end

--- The clause said once a session after a run went quiet made it one a press (steps.stopRun): on
--- the first bag row that would have listed several, until that row's press.
function BBB:AHPostOneAPressNote(taskUid)
    if not steps.quietNews or BBB.AH_POST_SEVERAL_ENABLED ~= true then return nil end
    local row = rowsByUid[taskUid]
    if row == nil or row.lot == nil or row.commodity ~= false or leftQuantity(row) <= 1 then
        return nil
    end
    steps.quietNewsUid = steps.quietNewsUid or taskUid
    if steps.quietNewsUid ~= taskUid then return nil end
    return label("AH_POST_ONE_A_PRESS", "posting one at a time for now")
end

-- Whether a row has nothing left to list: a task-list row that listed everything its task
-- asked for this visit, or a bag row of which a typed count keeps back all that is carried.
-- Such a row is DONE (setState): no reading, focus, gate or press makes it postable again,
-- because anything it listed now would be units nobody asked for.
local function listedInFull(row)
    local counts = tonumber(row.posted)
    if isLocalUid(row.taskUid) then counts = row.keptBack end
    return (counts or 0) > 0 and leftQuantity(row) <= 0 and not steps.confirmHolds(row)
end

-- The bag slots of a group whose every carried copy is its row's to list, with their one link,
-- or nil: `link` is the one every unbound copy of the item carries (false where they differ), and
-- none may be locked by the player, meant for a task list or needed by the character, since the
-- game picks the copies one call lists.
function steps.lotOf(self, group, link, free)
    if group.at == nil or not link or free ~= group.total or #group.at ~= 2 * group.total
        or BBB.Containers.playerHeldKey(group.itemId) then
        return nil
    end
    if callable(self.NeedCount) then
        local ok, need = pcall(self.NeedCount, self, group.itemId)
        if not ok or (tonumber(need) or 0) > 0 then return nil end
    end
    group.at.link = link
    return group.at
end

-- Whether a row's lot is whole still: none of its slots locked by the client (its Sell slot's
-- item is) and, on the press's own read (`live`), no unbound copy of the item with another link
-- or the player's lock taken in since the bags were walked.
function steps.lotWhole(row, live)
    local api = BBB.Containers.readApi()
    if api == nil then return false end
    if not live then
        for i = 1, #row.lot, 2 do
            local bag, slot = row.lot[i], row.lot[i + 1]
            if steps.slotLocked(bag, slot, BBB.Containers.readSlot(api, bag, slot)) then return false end
        end
        return true
    end
    if BBB.Containers.playerHeldKey(row.itemId) then return false end
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        for slot = 1, tonumber(api.slots(bag)) or 0 do
            local held = BBB.Containers.readSlot(api, bag, slot)
            if held ~= nil and held.itemId == row.itemId and held.bound ~= true
                and (held.link ~= row.lot.link or steps.slotLocked(bag, slot, held)) then
                return false
            end
        end
    end
    return true
end

-- What the client itself bounds a press of several to (Retail and WoW Forever), or nil: one
-- where the lot is not whole (steps.lotWhole), else its own count of the item where
-- GetAvailablePostCount answers a plain positive number, and what the purse covers at the
-- deposit of one auction. Read once a frame per row and purse unless `live` (the press's own
-- read), by the clock that stands still within one (steps.kitClock: the finer one never does); the
-- bags or the terms moving drop the memo.
function steps.clientBound(self, row, live)
    local now = steps.kitClock()
    local memo = steps.boundMemo
    local paid, purse = guarded(_G.GetMoney)
    if not live and memo ~= nil and now ~= nil and memo.at == now and memo.purse == purse
        and memo[row] ~= nil then
        return memo[row] or nil
    end
    local bound, location = nil, nil
    if steps.lotWhole(row, live) then
        local ok, anchor = pcall(anchorSlot, row.itemId, row.variant, nil, true)
        location = ok and type(anchor) == "table" and itemLocationFor(anchor.bag, anchor.slot) or nil
    else
        bound = 1
    end
    local ns = modernNamespace()
    if location ~= nil and ns ~= nil then
        local read, count = guarded(ns.GetAvailablePostCount, location)
        bound = read and positiveInt(tonumber(BBB.PlainValue(count))) or nil
        local code = type(row.action) == "table" and row.action.durationCode or row.durationCode
        local index = self:AHPostDuration(code)
        local one = index and self:AHPostDeposit({ durationIndex = index, item = location,
            itemId = row.itemId, quantity = 1, commodity = false }) or nil
        if one ~= nil and one > 0 and paid and type(purse) == "number" then
            local covered = math.floor(purse / one)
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

-- How many a press of several lists: what the row has left (`left`) and holds (`have` as the press
-- itself read it), no more than the client's own bound (steps.clientBound), and never under one
-- while anything is left, where a press of one meets the refusal it always did. The game picks the
-- copies, so while the player's lock is on one it is the one the handle names.
function steps.severalCount(self, row, left, live, have)
    if left < 1 then return left end
    if BBB.Containers.playerHeldKey(row.itemId) then return 1 end
    local n = left
    have = tonumber(have or row.have)
    if have ~= nil and have < n then n = have end
    if n > 1 then
        local bound = steps.clientBound(self, row, live)
        if bound ~= nil and bound < n then n = bound end
    end
    return math.max(1, n)
end

-- Units one press lists, never more than the row has left. `steps.checkBags` caps the press to the
-- same figure, so the bar, the deposit and the post agree.
local function pressQuantity(row)
    local left = leftQuantity(row)
    if row.commodity == true then
        return row.listingMax ~= nil and math.min(left, row.listingMax) or left
    end
    if steps.several(row) then return steps.severalCount(BBB, row, left) end
    local size = positiveInt(row.stackSize) or 0
    local limit = positiveInt(row.stackLimit)
    if limit and size > limit then size = limit end
    if size > left then size = left end
    return size
end

--- The refusal word the next press would meet for a locked slot, or nil once it has cleared.
function BBB:AHPostStackHeld(taskUid)
    local row = rowsByUid[taskUid]
    if not row then return nil end
    return steps.lockStop(row, math.max(1, pressQuantity(row)))
end

-- Whether the next press could draw on a stack the player locked. With `anchor`, a row whose
-- commodity status is not known yet asks the house.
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

-- The stack size and count one press posts: no more than the row still owes (`wanted`), nor than
-- one bag slot can stage (`limit`, legacy only). `steps.checkBags` and `rowGates` both use it, so
-- the gate and the press read one figure.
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

-- The figures of the post the client holds for a second press, read off the arguments that press
-- replays, so the bar cannot show one post and confirm another.
local function heldFigures(row)
    if not row.awaitingConfirmation then return nil end
    local tuple = row.pendingPost
    if type(tuple) ~= "table" then return nil end
    local quantity = positiveInt(tuple[3])
    -- Both are prices per unit.
    local money
    if row.commodity then money = positiveInt(tuple[4]) else money = positiveInt(tuple[5]) end
    if not quantity or not money then return nil end
    return { quantity = quantity, unitCopper = money, totalCopper = money * quantity,
        warningText = row.heldWarning, retailKey = tuple.retailKey }
end

-- Whole seconds by frameClock, or nil where either time is unreadable.
local function ageOf(at)
    local now = frameClock()
    if now == nil or type(at) ~= "number" or now < at then return nil end
    return math.floor(now - at)
end

function BBB:AHPostReadingAge(at)
    return ageOf(at)
end

-- An unpriced row's estimate from the price quote, for this visit. It prices what the row shows,
-- never what it posts: the press reads the market live first. `estimate` is the caller's own read,
-- `false` for none.
steps.QUOTE_WAITS = { not_priced = true, scan_running = true, budget_spent = true }
steps.QUOTE_BASES = { buyout = true, market = true, ceiling = true, floor = true }

-- The price quote is by item id alone, the cheapest of any version, so it is never the figure of a
-- row that names a version.
function steps.versioned(row)
    if row.variant ~= nil then return true end
    local block = type(row.action) == "table" and row.action.variantBlock or nil
    return block ~= nil and callable(BBB.AHSearchVariantNamed)
        and BBB:AHSearchVariantNamed(block) == true
end

-- Leaves out other players' scans, which may inform the player but never price a post, and any
-- figure the price data marks unsupported.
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
-- one is the player's to look at, as where nothing prices the version. None either for a bag row
-- its reading of a goblin house, or of one that may be (steps.unsoldAway), found nobody else selling:
-- the held figures are the player's own house's, and with no listing there to undercut they would be
-- the price. Nor, for the same reason, at any house where the delivery itself doubts them.
function steps.rowQuote(self, row)
    if steps.unsold(row) and (steps.goblinHouse(self) or steps.disputed(self, row))
        or steps.unsoldAway(self, row) then
        return nil
    end
    if not steps.versioned(row) then
        if steps.retailNeedsKey(row.itemId) then return nil end
        return steps.quoteFor(self, row.itemId)
    end
    if row.priceVariant == nil then return nil end
    local quote = steps.quoteFor(self, row.itemId, row.priceVariant)
    if quote and quote.variantExact == true and not self:QuoteOfOneSeller(quote) then
        return quote
    end
    return nil
end

-- A WoW Forever goblin house is a market of its own, which the faction house's figures do not
-- describe.
function steps.goblinHouse(self)
    if not callable(self.IsNeutralAuctionHouse) then return false end
    local ok, neutral = pcall(self.IsNeutralAuctionHouse, self)
    if not ok or neutral ~= true then return false end
    local read, version = pcall(self.GetGameVersion, self)
    return read and version == "forever"
end

-- Whether the open house is one the addon cannot name (WoW Forever): what it keeps of a sale and
-- whose prices it holds is not known.
function steps.unnamedHouse(self)
    if not callable(self.IsUnidentifiedAuctionHouse) then return false end
    local ok, unnamed = pcall(self.IsUnidentifiedAuctionHouse, self)
    return not ok or unnamed == true
end

-- Whether a bag row's reading found nobody else selling.
function steps.unsold(row)
    return type(row.snap) == "table" and row.snap.state == "empty" and isLocalUid(row.taskUid)
end

-- Whether the addon cannot name the open house and no auction on this visit's list shows that it is the
-- player's own.
function steps.unknownHouse(self)
    return steps.unnamedHouse(self) and not (callable(self.OwnListAtHome) and self:OwnListAtHome())
end

-- Whether the prices held, which are the player's own house's, are not known to describe the open one.
function steps.awayHouse(self)
    return steps.goblinHouse(self) or steps.unknownHouse(self)
end

function BBB:AHPostAwayHouse() return steps.awayHouse(self) end

-- Whether nobody else sells there what the row holds: nothing held for the player's own house is a
-- price there.
function steps.unsoldAway(self, row)
    return steps.unsold(row) and steps.unknownHouse(self)
end

-- Whether the delivery itself doubts the price of a plain good. It says nothing of one version of an item.
function steps.disputed(self, row)
    return not steps.versioned(row) and callable(self.PriceDisputed) and self:PriceDisputed(row.itemId) == true
end

function steps.foreverClient(self)
    if not callable(self.GetGameVersion) then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end

function steps.retailOrForever(self)
    if not callable(self.GetGameVersion) then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

function steps.modernRules(self)
    return steps.retailOrForever(self)
end

-- Whether the min price is also held to a share of the held min buyout. Not at a goblin house,
-- whose listings that figure does not describe.
function steps.buyoutFloor(self)
    return steps.modernRules(self) and not steps.goblinHouse(self)
end

-- For the sold-per-day cell only. nil where nothing was read, false where the read found none.
function steps.salesQuoteFor(self, row)
    if not steps.retailOrForever(self) or steps.awayHouse(self) then return nil end
    return steps.rowQuote(self, row) or false
end

function steps.quoted(self, row, estimate)
    if not steps.visitOpen or row.state ~= "deferred" or not steps.QUOTE_WAITS[row.reason]
        or row.live ~= nil or (steps.versioned(row) and steps.rowQuote(self, row) == nil)
        or steps.awayHouse(self) or steps.vendorsOwn(self, row) then
        return nil
    end
    if estimate == nil then estimate = estimateFor(self, row) end
    if type(estimate) ~= "table" then return nil end
    -- A price the player typed keeps the row ready while a quote also prices the item.
    if estimate.basis == "fixed" then
        local quote = steps.rowQuote(self, row)
        if not quote or not (quote.buyout or quote.market) then return nil end
        return estimate
    end
    if not steps.QUOTE_BASES[estimate.basis] then return nil end
    -- The min buyout may be the player's own listing, which a live reading leaves out.
    local quote = estimate.quote
    if estimate.basis == "buyout" and type(quote) == "table"
        and steps.ownListedAt(self, row.itemId, quote.buyout) then
        return nil
    end
    return estimate
end

-- Whether the estimate is the player's own listing with nothing undercut, which prices nothing.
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
        -- The reading could not be taken, which is not the same as nothing pricing the item.
        unread = row.unread,
        searchReason = row.searchReason,
        funds = row.funds and { needed = row.funds.needed, have = row.funds.have } or nil,
        qty = row.qty,
        stackSize = row.stackSize,
        numStacks = row.numStacks,
        durationHours = row.durationHours,
        capRemaining = row.capRemaining,
        -- What the next press lists and what the row still means to post, so a surface can say that
        -- a press lists only part.
        pressQty = pressQuantity(row),
        leftQty = leftQuantity(row),
        -- Whether that press lists every copy of a row of single items (steps.several).
        several = steps.several(row) or nil,
        -- Whether the bags hold more than one listing takes (steps.listingMax).
        inParts = row.commodity == true and row.listingMax ~= nil and (tonumber(row.have) or 0) > row.listingMax
            or nil,
        posted = not isLocalUid(row.taskUid) and tonumber(row.posted) or nil,
        -- The fields of a row made from the bags, nil on a task-list row, except `source`.
        source = isLocalUid(row.taskUid) and "local" or "plan",
        kind = row.kind,
        have = row.have,
        -- A bag row's free count, or a task-list row's share of the item (nil until the bags are
        -- read).
        bagShare = isLocalUid(row.taskUid) and row.have or row.bagShare,
        bagTotal = row.bagTotal,
        -- How many of a bag row's pieces a typed count keeps back (resolveLocalShape).
        keptBack = row.keptBack,
        stackCap = row.stackCap,
        stacksCap = row.stacksCap,
        durationCode = row.durationCode,
        commodity = row.commodity,
        pricing = row.pricing,
        -- Another search of the item has overtaken this reading.
        crossed = row.crossed or nil,
        termsKey = termsKeyOf(row),
        -- A press hands this back, and is stopped if the task has changed since.
        shapeKey = row.shape,
        fixedCopper = row.fixedCopper,
        -- Display only: the posted price is always read live.
        estimate = estimateFor(BBB, row, read),
        -- For the sold-per-day cell only.
        salesQuote = read or nil,
        -- When the good came back from the auction house (steps.markReturned), on the server's clock.
        returnedAt = row.returnedAt,
        -- For the prices UI/PostSteps.lua offers. Read only.
        ladder = row.snap and row.snap.ladder or nil,
        ladderBait = row.snap and row.snap.bait or nil,
        ladderAt = row.snap and row.snap.at or nil,
        -- What a version that nothing prices is compared with.
        beside = isLocalUid(row.taskUid) and steps.beside(BBB, row) or nil,
    }
    -- The least a price picked from that reading may be.
    if model.ladder ~= nil and isLocalUid(row.taskUid) then
        model.matchFloor = steps.matchFloor(BBB, row, read or steps.rowQuote(BBB, row))
    end
    if type(row.diff) == "table" then
        local diff = {}
        for key, value in pairs(row.diff) do diff[key] = value end
        model.diff = diff
    end
    if row.live then
        local live = {}
        for key, value in pairs(row.live) do live[key] = value end
        -- A post since the reading may have changed what the next press lists, so the quantity and
        -- total are worked out now.
        local quantity = pressQuantity(row)
        if quantity > 0 and positiveInt(live.unitCopper) then
            live.quantity = quantity
            live.totalCopper = live.unitCopper * quantity
        end
        live.ageSeconds = ageOf(live.lowestAt)
        -- Where the row is held to its max or min price: whether a vendor's price set that limit,
        -- or what the max was measured off.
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
        -- The same shape as the stop in steps.checkValue, so that a house where the player posts by
        -- hand shows the warning too.
        local under = not isLocalUid(row.taskUid) and positiveInt(live.unitCopper)
            and steps.standsUnder(BBB, row, live.unitCopper) or nil
        if under ~= nil then
            model.low = { kind = "low_price", basis = under.basis, was = under.copper,
                now = live.unitCopper, quote = under.quote }
        end
        -- Accepting a shortfall lists a smaller post, so its own total goes with it.
        local diff = model.diff
        if diff ~= nil and diff.kind == "shortfall" and positiveInt(diff.now)
            and positiveInt(live.unitCopper) then
            diff.totalCopper = live.unitCopper * diff.now
        end
    end
    -- The competing price less the undercut, offered to the player. The row posts nothing until
    -- they take or replace it.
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
            -- A last-seen price is read again each time, so it goes when its source closes, and it
            -- is shown only with its age.
            local offer = steps.lastSeenOffer(BBB, row)
            local now = offer and callable(BBB.ServerNow) and BBB:ServerNow() or nil
            if type(now) == "number" and now == now and now >= offer.seenAt then
                model.suggest = { unitCopper = offer.unitCopper, seenCopper = offer.seenCopper,
                    ageSeconds = math.floor(now - offer.seenAt), ownScan = offer.ownScan }
            end
        end
    end
    -- Why the row asks: the listing found, the max price it is over, and what that was measured
    -- off.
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
    -- Figures for the sentence that says why the row is skipped under the lowest price.
    if type(row.skipFigures) == "table" then
        model.skip = { lowestCopper = row.skipFigures.lowestCopper,
            minCopper = row.skipFigures.minCopper, maxCopper = row.skipFigures.maxCopper,
            vendorCopper = row.skipFigures.vendorCopper,
            vendorSilver = row.skipFigures.vendorSilver, moreCopper = row.skipFigures.moreCopper,
            nextCopper = row.skipFigures.nextCopper, offerCopper = row.skipFigures.offerCopper }
        -- The min price as a percent of the min buyout.
        if steps.retailOrForever(BBB) then model.skip.minPercent = row.skipFigures.minPercent end
        if steps.retailOrForever(BBB) then model.skip.ageSeconds = ageOf(row.skipFigures.at) end
    end
    -- With nobody else selling, what it would bring is reckoned by the figure held now.
    if model.skip and model.skip.lowestCopper == nil and model.skip.vendorCopper ~= nil then
        local quote = read or steps.rowQuote(BBB, row)
        model.skip.moreCopper = quote and steps.littleMore(BBB, row, model.skip.vendorCopper,
            steps.worthBuyout(quote) or quote.market) or nil
    end
    -- Away from the player's own house a held figure ranks the row (syncLocalRows) and is drawn
    -- nowhere.
    if model.estimate ~= nil and model.estimate.quote ~= nil and steps.awayHouse(BBB) then
        model.estimate = nil
    end
    model.pending = heldFigures(row)
    -- Ready off the price quote until a live reading replaces it. `waits` says what holds that
    -- reading back.
    if steps.quoted(BBB, row, model.estimate or false) then
        model.state, model.reason, model.sentence = "ready", nil, nil
        model.quoted = true
        if row.reason ~= "not_priced" then model.waits = row.reason end
    else
        -- What is the vendor's is under no min price of the player's, and no press posts it at the
        -- figure held, so none is drawn.
        model.held = steps.heldUnderMin(BBB, row)
        local his = (model.held or {}).vendorCopper == nil and steps.heldForVendor(BBB, row) or nil
        if his then model.held, model.estimate = his, nil end
        if steps.ownEstimate(BBB, row, model.estimate) then model.estimate.own = true end
    end
    -- A vendor pays more than posting, yet the piece is worth more worn or broken down.
    local vendor = (model.skip or model.held or {}).vendorCopper
    if vendor ~= nil and isLocalUid(row.taskUid) then
        local better, word = steps.betterKept(BBB, row, vendor,
            (model.skip or model.held).lowestCopper)
        model.betterKept = better and (word or true) or nil
    end
    -- Nor is one while it is not known what has to stay in the bags (steps.keepUnread): the row waits
    -- where it stands, its figure on it, as the second press of a held post does. Its reason has no
    -- sentence, since what is missing is a quest's and nothing of the item's.
    model.needUnread = steps.needUnread and steps.visitOpen or nil
    if model.needUnread and model.state == "ready" then
        model.state, model.reason, model.sentence, model.waits = "deferred", "need_unread", nil, nil
    end
    -- Never offer a press that a stack the player locked would refuse.
    if model.state ~= "blocked" and model.state ~= "done" and steps.heldStop(BBB, row) then
        model.state, model.reason = "blocked", "player_locked"
        model.sentence = steps.otherStackText()
        model.quoted, model.waits, model.held, model.live = nil, nil, nil, nil
    end
    return model
end

--- Fresh row models: the task list's rows in its order, then the bags' rows, most valuable first.
function BBB:AHPostQueue()
    -- Held for this read alone, even one that raises.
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
--- before it posts (rowFresh), and the reading kept of it prices no row any more
--- (steps.keptSnap). Of the other lanes' answers only the cancel scan's is read
--- (BBB:AHPostTakeAnswer).
function BBB:OnAHResultClaimed(itemKey, family)
    if family == "post" or not self:AHPostRetailOrForever() or type(itemKey) ~= "table" then
        return
    end
    local id = tonumber(itemKey.itemID)
    if id == nil then return end
    local level, suffix = tonumber(itemKey.itemLevel) or 0, tonumber(itemKey.itemSuffix) or 0
    local any = level == 0 and suffix == 0
    steps.retireReadings(self, id, not any and ("%.0f"):format(suffix) or nil)
    for _, row in ipairs(queue) do
        if row.itemId == id and row.snap ~= nil and not row.pricing
            and (any or steps.sameVersion(self, row.houseKey, itemKey)) then
            row.crossed = true
        end
    end
end

-- Whether `key`, the one the client names for a held piece (nil for a plain item), and `other` name one version. On
-- WoW Forever the suffix alone says so: an item has one level, which a held piece's key need not state.
function steps.sameVersion(self, key, other)
    key = type(key) == "table" and key or {}
    for _, cell in ipairs({ "itemSuffix", "craftedSecondaryStat1", "craftedSecondaryStat2" }) do
        if (tonumber(key[cell]) or 0) ~= (tonumber(other[cell]) or 0) then return false end
    end
    return (tonumber(key.itemLevel) or 0) == (tonumber(other.itemLevel) or 0) or steps.foreverClient(self)
end

--- The player bought some of an item, on a page of ours or the game's: what was read of it before is not what is
--- left, on either page. The game names the item alone, so every version's reading goes. Heard from the game's
--- own events (observeHandler), from our own purchases as they are booked (AHBuy.lua) and, for one it confirms
--- without naming the item, from Bought.lua.
function BBB:AHPostNoteBought(itemId)
    if itemId == nil then return end
    self:OnAHResultClaimed({ itemID = itemId }, "buy")
    if callable(self.AHCancelNoteBought) then self:AHCancelNoteBought(itemId) end
end

--- A Market link may distinguish pieces that the house puts on one bag row. The
--- whole row must be the requested version, even when its first link matches.
function BBB:AHPostRetailKey(taskUid)
    if not isLocalUid(taskUid) or not callable(self.RetailVariantKey) then return nil end
    ensureSynced(self)
    local row = rowsByUid[taskUid]
    if not row or steps.lockedOut(row) then return nil end
    local key, itemId = self.RetailVariantKey(row.link, row.houseKey)
    if key == nil or itemId ~= row.itemId then return nil end
    for link in pairs(row.otherLinks or {}) do
        if self.RetailVariantKey(link, row.houseKey) ~= key then return nil end
    end
    return key
end

--- The version a bag row posts, kept so the player's auctions can be matched after the row is gone:
--- the house's own key, which every version but the plain item has.
function BBB:AHPostVersionOf(taskUid)
    local row = rowsByUid[taskUid]
    if type(row) ~= "table" or type(row.itemId) ~= "number" then return nil end
    return { itemId = row.itemId, key = row.houseKey }
end

function BBB:AHPostListsVersion(version, owned)
    return type(version) == "table" and type(owned) == "table" and owned.itemId == version.itemId
        and steps.sameVersion(self, version.key, owned)
end

BBB._seams.AHPostReservations = function()
    local out = {}
    for key, units in pairs(reservations) do out[key] = units end
    return out
end

-- GetTime, the clock the confirm kit and the surface also age a press by. frameClock may be another
-- one.
function steps.kitClock()
    if not callable(_G.GetTime) then return nil end
    local ok, value = pcall(_G.GetTime)
    if ok and type(value) == "number" then return value end
    return nil
end

-- Whether the row's price is young enough to arm.
local function rowFresh(self, row)
    if row.state ~= "ready" then return false end
    -- A typed price rests on no listing, so on Retail and WoW Forever it never ages.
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

-- Whether a row stands on a reading of its own. On Retail and WoW Forever a new reading that fails
-- or is cut short leaves such a row as it was.
function steps.standing(row)
    -- A typed price with no reading stands too.
    if row.snap == nil then
        return row.state == "ready" and isLocalUid(row.taskUid) and type(row.action) == "table"
            and row.action.fixed == true
    end
    return row.state == "ready" or row.state == "armed_stale" or row.state == "skipped"
        or (row.state == "deferred" and row.reason == "needs_price")
end

-- Whether a build may keep this reading: whole, young enough and not crossed.
function steps.readingStands(self, row)
    local snap = row.snap
    if type(snap) ~= "table" or not steps.standing(row) or row.crossed
        or snap.state == "unavailable" then
        return false
    end
    local on, kit = tonumber(snap.on), steps.kitClock()
    return on ~= nil and kit ~= nil and (kit - on) <= self:AHPostRevalidateMaxAge()
end

-- What a build keeps of a row's price, and what that price was made for. With no `snap` it is a
-- typed price, priced again without a search.
function steps.heldPrice(row)
    return { snap = row.snap, itemId = row.itemId, variant = row.variant, shape = row.shape,
        revision = row.taskRevision, terms = termsKeyOf(row), typedFrom = row.typedFrom }
end

function steps.heldFits(held, row)
    return held.itemId == row.itemId and held.variant == row.variant and held.shape == row.shape
        and held.revision == row.taskRevision and held.terms == termsKeyOf(row)
end

-- The search never read the market, which is not the same as a market with no listings.
steps.NO_READING = { throttled = true, item_pages_spent = true, timeout = true, cancelled = true,
    invalidated_foreign = true }

function steps.readNothing(self, ok, reason)
    if ok then return false end
    return steps.NO_READING[reason] == true or steps.gaveWay(self, reason)
end

-- Whether a search gave way: to a newer one that took its slot, or to a fight, in which none goes out.
function steps.gaveWay(self, reason)
    return reason == "combat"
        or (callable(self.AHSearchPreempted) and self:AHSearchPreempted(reason) == true)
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
    -- A task-list row that has listed all its task asked for stays done, whatever tries to move it:
    -- a late search answer, a focus or a rebuild.
    if listedInFull(row) then
        -- A bag row that listed nothing this visit is done over the pieces a typed count keeps back.
        local here = not isLocalUid(row.taskUid) or steps.listedHere[row.taskUid]
        state, reason = "done", here and "task_listed" or "kept_back"
        row.diff = nil
    end
    row.state = state
    row.reason = reason
    row.unread = nil
    row.overMax = nil
    -- The price a press over a quote agreed to lives only until its re-check lands; any other move
    -- voids that press.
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
    -- An offered price belongs only to a row waiting for one. applySnapshot sets it after this
    -- call.
    if not (state == "deferred" and reason == "needs_price") then row.suggest = nil end
    -- A waiting row keeps its reserved units, or the row behind it could arm against the same
    -- stack.
    if state == "blocked" or state == "skipped" or state == "done" then releaseRow(row) end
end

-- Price sources close or change with no event, so a bag row is checked each time it is read. If its
-- reference is no longer the one it was priced from, it is priced again over the same reading, with
-- no search: a price never outlives the figure it came from.
settleRow = function(self, row)
    if not isLocalUid(row.taskUid) or row.snap == nil or row.awaitingConfirmation then
        return
    end
    if attempt ~= nil and not attempt.done and attempt.taskUid == row.taskUid then return end
    local waiting = row.state == "deferred" and row.reason == "needs_price"
    -- Blocked only because the price past a bait has no owner read yet (steps.passBait). A new bait
    -- setting may decide it again; any other refusal stands.
    local baited = row.state == "blocked" and row.reason == "client_refused"
        and row.snap.readScope ~= nil and row.snap.scope ~= row.snap.readScope
    if row.state ~= "ready" and row.state ~= "skipped" and not waiting and not baited then
        return
    end
    if row.refKey == nil or row.refKey == referenceKeyOf(self, row) then return end
    -- A difference drawn under another bait setting names figures that no longer hold.
    if type(row.snap.ladder) == "table" and row.snap.baitSetting ~= steps.baitSetting() then
        row.diff = nil
    end
    applySnapshot(self, row, row.snap)
end

-- ── The build ───────────────────────────────────────────────────────────────

-- Only for the sentence: the gate answers `throttled` for a sweep and for a spent budget alike.
local function sweepRunning(self)
    if not callable(self.GetScanProgress) then return false end
    local ok, progress = pcall(self.GetScanProgress, self)
    if not ok or type(progress) ~= "table" then return false end
    return progress.running == true
end

--- Whether the market scan holds this visit's searches, whether the player could pause it now, and
--- whether a pause already waits on the page in hand. A whole-market download can do neither; it
--- finishes first.
function BBB:AHSweepHold()
    if not callable(self.GetScanProgress) then return false, false, false end
    local ok, progress = pcall(self.GetScanProgress, self)
    if not ok or type(progress) ~= "table" or progress.running ~= true then
        return false, false, false
    end
    local can = callable(self.PauseScanForVisit)
    return true, can and progress.pausable == true, can and progress.pausing == true
end

--- `which` is "title", "pausable", "pausing", or anything else for a hold no press can lift.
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

-- The player's auctions as the cancel scan last read them, or nil.
function steps.ownedRead(self)
    if not callable(self.AHOwnedSnapshot) then return nil end
    local ok, snapshot = pcall(self.AHOwnedSnapshot, self)
    if not ok or type(snapshot) ~= "table" then return nil end
    return snapshot
end

-- What this visit's reads showed the player listing: the last whole read, plus auctions of our own
-- posts that a partial read showed since. `{ at, serial, items }`, each item `{ count, ids, unnamed
-- }`; `ids` maps auction id to count, and `unnamed` means a row had no id.
local wholeListed = nil

local function readBeforeVisit(snapshot)
    return type(visitStartedAt) == "number" and type(snapshot.at) == "number"
        and snapshot.at < visitStartedAt
end

-- Kept for a partial read stored after it.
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

-- Keeps our own auctions that a partial read shows, since a later partial read may leave them out.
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

-- This character's listed quantity of one item. Nil, which is never zero, without a read from this
-- visit. A partial read may leave rows out, so what the last whole read of the visit showed is
-- added, by auction id where it can be.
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

-- `itemId:unit` -> true.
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

-- A capped row with no read of the player's auctions waits for one instead of guessing.
-- BBB:OnAHPostOwnedRefreshed gates the row again; no timer is armed.
local function awaitOwnedRead(self, row)
    setState(self, row, "deferred", "owned_unread")
    -- Accepting a difference here would arm a row that cannot post. The new price draws it again if
    -- it still stands.
    row.diff = nil
    if callable(self.AHOwnedRead) then pcall(self.AHOwnedRead, self, {}) end
end

-- Each post holds its quantity of the cap until a read of the player's auctions shows it. A run the
-- client is still listing holds in full until it ends, since no read taken meanwhile can show what
-- is still to come.
local function stillListing(hold)
    if multisellTail ~= nil and multisellTail.capHold == hold then return true end
    return attempt ~= nil and not attempt.done and attempt.capHold == hold
        and (tonumber(attempt.listings) or 1) > 1
end

-- Whether the client is listing a post of this lane as a multisell right now: an open
-- multisold attempt whose call went out, or a settled one the client is still counting; never a
-- run the lane stopped, whose late auctions alone are waited for (steps.reopenLate).
-- Blizzard's own item sell frame posts nothing while a multisell runs (`CanPostItem`
-- reads `multisellInProgress`), and neither does this lane: the multisell events carry
-- no auction id, so a second post's would be indistinguishable from the first's.
local function multisellListing()
    if multisellTail ~= nil then return true end
    return attempt ~= nil and not attempt.done and not attempt.awaiting and not attempt.stopped
        and (tonumber(attempt.listings) or 1) > 1
end

--- Blizzard's own sell frame posts nothing while the client's message system is not ready, which
--- lasts for every message's round trip.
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
--- past the window, or the list asked what became of it (steps.awaitList). Each event of the run
--- keeps the window open, so the lane alone ends a run that went quiet; the post's press waits on
--- it meanwhile.
function BBB:AHPostFollowsRun(taskUid)
    if taskUid == nil or self:AHPostRetailOrForever() ~= true then return false end
    local asked = attempt ~= nil and not attempt.done and attempt.listAsked ~= nil
    if not asked and not multisellListing() then return false end
    local row = multisellTail or attempt
    return row ~= nil and row.taskUid == taskUid
end

--- The game may still refuse a second press for a moment (steps.awaitConfirmRefusal).
function BBB:AHPostConfirmWaits(taskUid)
    return attempt ~= nil and not attempt.done and attempt.confirmWait == true
        and taskUid ~= nil and attempt.taskUid == taskUid
end

--- What a press refused with `throttled` is waiting on.
function BBB:AHPostListingItem()
    if not multisellListing() then return nil end
    if multisellTail ~= nil then return multisellTail.itemId end
    return attempt and attempt.itemId or nil
end

-- How many auctions a post stands for: what it was believed to list, none for one that failed.
function steps.covers(post)
    if post.outcome == "failed" then return 0 end
    return tonumber(post.believed) or tonumber(post.listings) or 1
end

function steps.sameListing(owned, post)
    return owned.itemId == post.itemId
        and (tonumber(owned.count) or 0) == (post.listingQty or post.quantity)
end

-- How many of a post's auctions a read shows, or nil where it cannot say. By auction id where the
-- client named them all, else by rows with the post's exact figures over those that stood before it
-- (`ownedBefore`).
function steps.shownOf(post, snapshot)
    if type(snapshot) ~= "table" then return nil end
    local copper = post.listingCopper or post.totalCopper
    local ids = post.auctionIds
    local matches, ours, others = 0, 0, 0
    for _, owned in ipairs(snapshot.rows or {}) do
        local same = steps.sameListing(owned, post)
        if same and (tonumber(owned.buyoutCopper) or 0) == copper then matches = matches + 1 end
        -- An auction matched by id is the post's own, however much of it has sold.
        if ids ~= nil and owned.auctionId ~= nil and ids[owned.auctionId] then
            if owned.itemId == post.itemId then ours = ours + 1 else others = others + 1 end
        end
    end
    -- A partial read can show an auction by id, but a count over the baseline needs the whole list.
    if ids ~= nil and ids.n - others >= steps.covers(post) then return ours end
    if snapshot.truncated or snapshot.incomplete then return nil end
    return math.max(0, matches - (tonumber(post.ownedBefore) or 0))
end

-- Units a hold still holds. One with no post behind it holds until the visit ends.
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

-- Units of the same item posted by other rows this visit that the read does not show yet; they
-- count toward the cap too.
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

-- What a task-list row's posting cap has left: the cap less what the player lists and less our own
-- posts no read shows yet. Nil without a read from this visit.
local function capLeft(self, row, capQty)
    -- A partial read is accepted as a lower bound: waiting for a whole one could take the whole
    -- visit.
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

-- The website's block with money as plain numbers, read once here, so no later step can take a
-- missing figure for zero.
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
        -- Kept as sent, for the search's identity check: an item level or a bonus list names a
        -- version that no search can ask about.
        variantBlock = type(action.variant) == "table" and action.variant or nil,
        stackSize = stackSize,
        numStacks = tonumber(action.numStacks) or 1,
        qty = tonumber(action.qty) or stackSize,
        -- Units to leave in the bags. The website took them off bags that may be out of date, so
        -- every gate and press takes them off the live bags again.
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

-- Everything a row shows or posts, as one comparable key: a task's content may change without a new
-- revision.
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

-- ═══ THE LOCAL SOURCE ═════════════════════════════════════════════════════════
--
-- The player's own bags as a second source of rows, priced by the rules in Settings
-- (`db.profile.auctioning`) and the player's terms per row. A task-list row keeps its own units
-- first, so no stack is offered twice. A bag row's uid is `local:<identity>`; it writes no receipt
-- but passes every check a task-list row does. A typed price is posted exactly.

-- ── The local default operation (db.profile.auctioning) ─────────────────────

-- Also what an unreadable stored field falls back to.
BBB.AUCTIONING_DEFAULTS = BBB.AUCTIONING_DEFAULTS or {
    undercut = 1,
    undercutSilver = 100,
    durationCode = "medium",
    floorPercent = 50,
    buyoutPercent = 95,
    ceilingPercent = 300,
    vendorFloor = true,
}

-- A hundred times the reference.
BBB.AUCTIONING_PERCENT_MAX = BBB.AUCTIONING_PERCENT_MAX or 10000

-- Any other field is refused, which bounds the saved table. The floor and ceiling are shares of the
-- item's value; `buyoutPercent` is the share of the min buyout that the min price may never go
-- under (steps.buyoutFloor).
local DEFAULT_KINDS = {
    undercut = "money", undercutSilver = "money", durationCode = "duration",
    floorPercent = "percent", buyoutPercent = "percent", ceilingPercent = "percent",
    vendorFloor = "bool",
}

local function moneyCeiling()
    return tonumber(BBB.LOCAL_MAX_MONEY_COPPER) or 50000000000
end

local function wholeUpTo(value, high)
    return type(value) == "number" and value == value and value == math.floor(value)
        and value >= 0 and value <= high
end

local function defaultValid(field, value)
    local kind = DEFAULT_KINDS[field]
    if kind == "money" then return wholeUpTo(value, moneyCeiling()) end
    if kind == "percent" then return wholeUpTo(value, BBB.AUCTIONING_PERCENT_MAX) end
    if kind == "duration" then return type(value) == "string" and DURATION_BAND[value] ~= nil end
    if kind == "bool" then return type(value) == "boolean" end
    return false
end

local function defaultsSection(self)
    if not callable(self.ProfileTable) then return nil end
    return self:ProfileTable("auctioning")
end

--- A stored floor above the stored ceiling reads as both defaults.
function BBB:AuctioningDefaults()
    local stored = defaultsSection(self)
    -- No undercut unless the player sets one on Retail and WoW Forever: the game's own Sell tab
    -- says the later of two auctions at one price sells first, so matching is enough.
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

--- Whether the min price is also held to a share of the min buyout at the open house; with
--- `anywhere`, on this client at all.
function BBB:AuctioningFloorOffBuyout(anywhere)
    if anywhere == true then return steps.modernRules(self) end
    return steps.buyoutFloor(self)
end

local DEFAULT_REFUSAL_TEXT = {
    invalid = function()
        return label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed.")
    end,
    -- `atLeast`: the control the player touched carries that caption.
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

-- Set by anything that changes a bag row's size or price; the next read builds the rows again.
local syncDirty = true

--- Answers true, or nil, the refusal word and its sentence. A value out of bounds is refused, never
--- clamped.
function BBB:SetAuctioningDefault(field, value)
    if DEFAULT_KINDS[field] == nil or not defaultValid(field, value) then
        return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
    end
    local current = self:AuctioningDefaults()
    if (field == "floorPercent" and value > current.ceilingPercent)
        or (field == "ceilingPercent" and value < current.floorPercent) then
        return nil, "order", DEFAULT_REFUSAL_TEXT.order(steps.buyoutFloor(self))
    end
    -- Core.lua's defaults hold this table, so anything else there is a stored choice this build cannot
    -- read, and is never overwritten.
    local section = defaultsSection(self)
    if section == nil or not pcall(function() section[field] = value end) then
        return nil, "unreadable", DEFAULT_REFUSAL_TEXT.unreadable()
    end
    syncDirty = true
    steps.boundMemo = nil
    for _, row in ipairs(queue) do row.told = nil end
    return true
end

-- ── The remembered terms (db.global.auctioningTerms) ────────────────────────
--
-- One string per item identity and market, `unit,stack,stacks,duration,at`, and after it the
-- reading it was priced over, `lowest,readAt`. A cache the next post writes again, so it may be
-- dropped; past a cap the oldest goes first.

local function termsNow(self)
    local now = callable(self.ServerNow) and self:ServerNow() or nil
    if type(now) ~= "number" or now ~= now or now <= 0 or now >= 2 ^ 53 then return nil end
    return math.floor(now)
end

-- The most the website's task form, and so an item's row, takes for a stack. A good the house lists by the unit goes
-- up in one lot of any size.
steps.STACK_MAX, steps.LOT_MAX = 1000, 2147483647

local function parseTerms(packed)
    if type(packed) ~= "string" then return nil end
    local unit, stack, stacks, code, at, reading =
        packed:match("^(%d+),(%d+),(%d+),(%a+),(%d+)(.*)$")
    unit, stack, stacks, at = tonumber(unit), tonumber(stack), tonumber(stacks), tonumber(at)
    if not unit or unit < 1 or unit > moneyCeiling() then return nil end
    if not stack or stack < 1 or stack > steps.LOT_MAX then return nil end
    if not stacks or stacks < 1 or stacks > 1000 then return nil end
    if not code or DURATION_BAND[code] == nil then return nil end
    -- The competing lowest (0 where nobody else sold) and when it was read. Older entries lack
    -- both.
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

-- Never creates the table, so a player who never posts saves none.
local function termsStore(self)
    local db = self.db
    local ok, global = pcall(function() return db and db.global end)
    if not ok or type(global) ~= "table" then return nil end
    local store = rawget(global, "auctioningTerms")
    if type(store) ~= "table" then return nil end
    return store
end

--- The terms this item was last posted at on this market, or nil.
function BBB:AHPostRememberedTerms(itemId, variant)
    if not positiveInt(itemId) then return nil end
    local terms = steps.marketTerms(self)
    if terms == nil then return nil end
    return parseTerms(terms[identityKey(itemId, variant)])
end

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

function steps.marketTerms(self)
    local entry = steps.marketEntry(self)
    local terms = entry and entry.terms or nil
    if type(terms) ~= "table" then return nil end
    return terms
end

--- When this character last posted the item here, in server seconds, or nil. `suffix` names one
--- version (0 the plain item); nil asks about all. A post noted ahead of the clock is left out, or no
--- later price would judge the item until that time comes.
function BBB:AHPostLastPostedAt(itemId, suffix)
    if not positiveInt(itemId) then return nil end
    local terms = steps.marketTerms(self)
    if terms == nil then return nil end
    local prefix, newest = tostring(itemId) .. ":", nil
    local want = suffix ~= nil and ("%.0f"):format(tonumber(suffix) or -1) or nil
    for identity, packed in pairs(terms) do
        if steps.versionAsked(identity, prefix, want) then
            local at = (parseTerms(packed) or {}).at
            if at ~= nil and (newest == nil or at > newest) and self:HasPassed(at) then newest = at end
        end
    end
    return newest
end

-- An identity is `<id>:<version>`, a version `<suffix>` or `<level>/<suffix>` (steps.versionOfKey).
function steps.versionAsked(identity, prefix, want)
    if type(identity) ~= "string" or identity:sub(1, #prefix) ~= prefix then return false end
    local version = identity:sub(#prefix + 1)
    return want == nil or version == want or version:match("^[%d.]+/(%d+)$") == want
end

-- Saved terms of a plain item may sit under its levelled identity, `<id>:<level>/0`.
function steps.rememberedFor(self, row)
    local terms = self:AHPostRememberedTerms(row.itemId, row.variant)
    local key = row.houseKey
    if terms ~= nil or row.variant ~= nil or type(key) ~= "table" or key.itemSuffix ~= 0
        or not positiveInt(key.itemLevel) or not steps.retailOrForever(self) then
        return terms
    end
    return self:AHPostRememberedTerms(row.itemId, ("%.0f/0"):format(key.itemLevel))
end

-- Ties go by key, so eviction always picks the same one.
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

-- Drops the market written longest ago, never `market`.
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
-- was written: never at a house the addon cannot name, whose market is not known.
local function rememberTerms(self, itemId, variant, unit, stackSize, numStacks, durationCode,
    reading)
    if not positiveInt(itemId) or not positiveInt(unit) or unit > moneyCeiling() then
        return false
    end
    if steps.unnamedHouse(self) then return false end
    if not positiveInt(stackSize) or stackSize > steps.LOT_MAX then return false end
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
    -- `%.0f`, never `%d`: Lua 5.1's `%d` casts through a 32-bit `long` on Windows, so a price over
    -- 214,748g would be saved negative.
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

--- Notes that a cancel took a listing down now: a price read before it may still count that
--- listing. With no `suffix` it stands for every version.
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

--- In server seconds, or nil. `suffix` as in AHPostLastPostedAt.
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
                and (newest == nil or at > newest) and self:HasPassed(at) then
                newest = at
            end
        end
    end
    return newest
end

-- ── This session's whole readings of the house ──────────────────────────────
--
-- Kept per item and market, this lane's and the cancel scan's (BBB:AHPostTakeAnswer), to judge the
-- player's own listings by and to price a row with no reading of its own yet (steps.keptSnap). Only
-- a reading an undercut may rest on is kept, so a later partial one never replaces it. `ladder` is
-- its price levels, where a bait can be judged; `on`, `frame` and `units` are the snapshot's
-- (steps.snapOf).
steps.readings = {}

-- One search answer as a row keeps it: its lowest as read (`head`, and `lowest` until a bait is
-- passed), how far that is known, its unit prices, and when it was read on the lane's clock, on
-- the press's (`on`) and on the server's (`readAt`). `ladder` is what a bait is judged over
-- (steps.passBait).
function steps.snapOf(self, state, result)
    if state == "empty" then result = nil end
    local lowest, scope = lowestOf(result)
    return { state = state, lowest = lowest, scope = scope, at = frameClock(),
        on = steps.kitClock(), readAt = termsNow(self), units = steps.unitsOf(result),
        head = lowest, ladder = steps.ladderOf(state, scope, result) }
end

-- Whether what is read or posted at the open house is this market's own: not at a goblin house,
-- whose listings and prices are its own, nor at one the addon cannot name.
function steps.ownHouse(self)
    for _, asked in ipairs({ "IsNeutralAuctionHouse", "IsUnidentifiedAuctionHouse" }) do
        if callable(self[asked]) then
            local read, other = pcall(self[asked], self)
            if not read or other == true then return false end
        end
    end
    return true
end

function steps.keepReading(self, row, snap, attested)
    if not steps.retailOrForever(self) or not positiveInt(row.itemId) then return false end
    -- An empty market counts only where the search itself confirms it.
    local kept = nil
    if snap.state == "empty" then
        if not attested then return false end
    else
        kept = snap.scope == "market" and positiveInt(snap.lowest) or nil
        if not kept or kept > moneyCeiling() then return false end
    end
    if not steps.ownHouse(self) then return false end
    local market = self:AHPostTermsMarketKey()
    if not snap.readAt or not market then return false end
    local readings, key = steps.readings, market .. "|" .. identityKey(row.itemId, row.variant)
    readings[key] = { lowest = kept, at = snap.readAt,
        ladder = kept ~= nil and type(snap.ladder) == "table" and snap.ladder or nil,
        on = snap.on, frame = snap.at, units = snap.units }
    local cap = math.max(1, math.floor(tonumber(BBB.AUCTIONING_TERMS_MAX_PER_MARKET) or 300))
    local count = 0
    for _ in pairs(readings) do count = count + 1 end
    while count > cap do
        local oldest = oldestKey(readings, function(reading) return reading.at end, key)
        if oldest == nil then break end
        readings[oldest] = nil
        count = count - 1
    end
    if callable(self.UndercutsRead) then pcall(self.UndercutsRead, self, row.itemId) end
    return true
end

-- A newer search has read the house for an item, or for the one version `want` names
-- (steps.versionAsked): what is kept of it prices no row any more.
function steps.retireReadings(self, itemId, want)
    local market = self:AHPostTermsMarketKey()
    if not market then return end
    local prefix = market .. "|" .. tostring(itemId) .. ":"
    for identity, reading in pairs(steps.readings) do
        if steps.versionAsked(identity, prefix, want) then reading.on = nil end
    end
end

-- The reading kept of a row's own item and version at this house, as a snapshot to price it from
-- with no search: whole, inside the window a press may rest on (BBB:AHPostRevalidateMaxAge), no
-- other search of the item having overtaken it, and none of the player's posts of that version
-- made since. A cancel made since changes nothing in it, the player's own listings being left out,
-- except where it was priced at one of them (`own`). Nil otherwise.
function steps.keptSnap(self, row)
    local market = self:AHPostTermsMarketKey()
    if not market then return nil end
    local suffix = tostring(row.variant or 0):match("%d+$")
    local reading = steps.readings[market .. "|" .. identityKey(row.itemId, row.variant)]
    if row.variant ~= nil and steps.foreverClient(self) then
        -- A WoW Forever item has one level, which a search by the suffix alone does not state: of a
        -- version's readings under either name, the last that may still price it.
        local prefix = market .. "|" .. tostring(row.itemId) .. ":"
        for identity, held in pairs(steps.readings) do
            if held.on ~= nil and steps.versionAsked(identity, prefix, suffix)
                and (reading == nil or reading.on == nil or held.on > reading.on) then
                reading = held
            end
        end
    end
    local kit = steps.kitClock()
    if reading == nil or reading.on == nil or kit == nil
        or kit - reading.on > self:AHPostRevalidateMaxAge() or not steps.ownHouse(self) then
        return nil
    end
    local posted = self:AHPostLastPostedAt(row.itemId, suffix)
    if posted ~= nil and posted >= reading.at then return nil end
    local snap = { state = reading.lowest and "answered" or "empty", lowest = reading.lowest,
        scope = reading.lowest and "market" or "empty", at = reading.frame, on = reading.on,
        readAt = reading.at, units = reading.units, head = reading.lowest, ladder = reading.ladder }
    steps.passBait(snap)
    local cancelled = snap.own and self:AHPostLastCancelledAt(row.itemId, suffix) or nil
    if cancelled ~= nil and cancelled >= reading.at then return nil end
    return snap
end

--- The cancel scan's answer for one of the player's listings (Retail and WoW Forever), kept as
--- this lane's own reading of that item and version, so the item stands priced on the bags list
--- without a second search. `request` is that search's own address (AHSearch's `itemId`,
--- `suffixId`, `houseSuffix`, `houseKey`). Answers whether it was kept: an answer that is not whole
--- (BBB:AHPostAnswerWhole) is not, nor one whose cheapest seller went unread.
function BBB:AHPostTakeAnswer(request, ok, result, reason)
    if type(request) ~= "table" or not self:AHPostRetailOrForever()
        or not self:AHPostAnswerWhole(ok, result, reason) then
        return false
    end
    local variant = nil
    if type(request.houseKey) == "table" then
        variant = steps.versionOfKey(request.houseKey, false)
    elseif tonumber(request.houseSuffix) ~= nil then
        variant = tonumber(request.houseSuffix) > 0 and request.houseSuffix or nil
    elseif (tonumber(request.suffixId) or 0) ~= 0 then
        return false
    end
    local state = ok and self:AHPostSnapshotVerdict(ok, result) or "empty"
    if not steps.keepReading(self, { itemId = request.itemId, variant = variant },
        steps.snapOf(self, state, result), true) then
        return false
    end
    -- A row already on the list takes it at the next read of the queue.
    for _, row in ipairs(queue) do
        if row.itemId == request.itemId and isLocalUid(row.taskUid) then row.untaken, syncDirty = true, true end
    end
    return true
end

-- The lowest price a kept reading judges by, past any bait, and what it passed. The third answer is
-- true where no level at or over that price has a known owner; then no lowest is named.
function steps.readingLowest(reading)
    if type(reading.ladder) ~= "table" then return reading.lowest, nil end
    local probe = { head = reading.lowest, ladder = reading.ladder }
    steps.passBait(probe)
    local lowest = probe.lowest
    -- A post would match the player's own listing here, so what competes is the next seller's
    -- price, or nobody's.
    local note = steps.baitNote(probe)
    if probe.own then
        lowest = probe.past or nil
        if lowest ~= nil and note ~= nil then
            -- The note is shown beside that price, so it is measured against it.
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
        -- That price may be the player's own account's, so take the first level at or over it whose
        -- owner was read.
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

--- The newest whole reading held for the item on this market, `{ lowestCopper, at, bait }`, without
--- the player's own listings and past any bait; `lowestCopper` is nil where nobody else was
--- selling. `at` is in server seconds.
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
    -- The reading a remembered post was priced over outlives the session.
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
    if unread then return nil end
    return { lowestCopper = lowest, at = newest.at, bait = bait }
end

-- ── The player's own terms for a row, this session ──────────────────────────
--
-- Kept apart from the rows, which are built again on every visit and bag change. Never saved.
local localTerms = {}

-- ── Item facts ──────────────────────────────────────────────────────────────

-- Nil for an item the client has not cached. C_Item first: WoW Forever has none of Retail's old
-- global names. `link` is the stack's own, which prices that very piece: on Retail its bonus ids set
-- what a vendor pays. `sellUnread`: the client answers a secret for the vendor price, which means
-- unknown, never none.
local function itemFacts(itemId, noValue, link)
    local ns = _G.C_Item
    local get = (type(ns) == "table" and callable(ns.GetItemInfo) and ns.GetItemInfo)
        or _G.GetItemInfo
    if not callable(get) then return nil end
    local ok, name, _, _, _, _, _, _, stackCount, _, _, sellPrice = pcall(get, itemId)
    if not ok or type(name) ~= "string" then return nil end
    local refused = callable(BBB.MerchantRefuses) and BBB:MerchantRefuses(itemId, nil, nil, noValue)
    local pays = BBB.PlainValue(sellPrice)
    if link ~= nil and callable(BBB.VendorSellValue) then
        local read, own = pcall(BBB.VendorSellValue, BBB, itemId, link, noValue)
        if read and own ~= nil then pays = own end
    end
    return { maxStack = positiveInt(tonumber(stackCount)),
        sellPrice = not refused and positiveInt(tonumber(pays)) or nil,
        sellUnread = not refused and pays == nil and type(sellPrice) ~= "nil" or nil }
end

-- The largest stack one legacy post can list, since it stages a single bag slot; nil on other
-- houses.
local function legacyStackLimit(self, itemId, anchor)
    if self:AHPostGeneration() ~= "legacy" then return nil end
    local limit = type(anchor) == "table" and positiveInt(anchor.largest) or nil
    local facts = itemFacts(itemId)
    local maxStack = facts and facts.maxStack or nil
    if maxStack and (limit == nil or maxStack < limit) then limit = maxStack end
    return limit
end

-- ── What the item lock hides (ItemLock.lua, Retail and WoW Forever) ─────────

-- True past one a stack, false at one, nil where the client cannot say yet.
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

-- What the item lock hides of a row: "all" where no carried stack is free, "stack" where the game
-- could pick a locked one beside a free one, else nil. Gear keeps its row for the free copies. A
-- read that raised hides the row.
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

-- A post still open keeps its row on the lists until it settles.
function steps.lockKeeps(row)
    return attempt ~= nil and not attempt.done and attempt.taskUid == row.taskUid
end

function steps.lockedOut(row)
    return row.lockHidden ~= nil and not steps.lockKeeps(row)
end

-- A hidden row keeps its state, reading and skip for when it comes back; only the focus lets it go.
function steps.hideForLock(row)
    if row.lockHidden ~= nil and not steps.lockKeeps(row) and focusedUid == row.taskUid then
        focusedUid = nil
    end
end

-- ── The bag walk ────────────────────────────────────────────────────────────

-- Carried stacks that can be listed, grouped by item and version. An unknown is kept, since a
-- refusal from the client can be seen and a hidden stack cannot. Caged pets, links not loaded yet
-- and versions no search can ask about become groups of their own, shown as blocked rows. Also
-- answers the order met, how many stacks the lock alone left out and, where one press may list
-- several, the one link all unbound copies of an item carry (false: they differ). With `keep`
-- (steps.keptStacks) a group's `kept` counts its units in the stacks that stay.
local function bagGroups(self, keep)
    local groups, order, lockCount = {}, {}, 0
    local links = steps.multisells(self) and {} or nil
    local api = BBB.Containers.readApi()
    if not api then return groups, order, lockCount, links end
    local memo = {}
    local never = callable(self.SlotNeverListable) and self.SlotNeverListable or nil
    local scratch = {}
    local modern = self:AHPostGeneration() == "modern"
    local forever = steps.foreverClient(self)
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        local slots, stays = tonumber(api.slots(bag)) or 0, keep and keep.kept[bag] or nil
        for slot = 1, slots do
            local held = BBB.Containers.readSlot(api, bag, slot, scratch)
            local count, isBound = held and held.count, held and held.bound
            local id = positiveInt(held and held.itemId)
            if links and id and isBound ~= true then
                local link = type(held.link) == "string" and held.link
                if links[id] == nil then links[id] = link elseif links[id] ~= link then links[id] = false end
            end
            local listable = id and count > 0 and isBound ~= true
                and not (never and never(self, bag, slot, id, isBound, memo))
            if listable and BBB.Containers.playerHeld(bag, slot) then
                lockCount = lockCount + 1
            elseif listable then
                -- This call remembers that no merchant buys the item, for reads that hold no stack.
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
                        -- The house's own key where it says more than the id: a version, or the
                        -- level a plain item has. On WoW Forever always, so the search is exact
                        -- and a plain piece of gear is not refused as ambiguous.
                        if slotKey ~= nil and (forever or slotVariant ~= nil
                            or slotKey.itemLevel ~= 0) then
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
                    -- The slot is kept for the commodity question; without one, every item would
                    -- walk the bags again.
                    group = { identity = key, itemId = id, variant = variant, kind = kind,
                        houseKey = houseKey, total = 0, slots = 0, largest = 0, bag = bag, slot = slot,
                        priceVariant = priceVariant, link = held.link, quality = held.quality }
                    groups[key] = group
                    order[#order + 1] = key
                elseif group.priceVariant ~= priceVariant then
                    -- Slots of one version name different price variants, so none is used.
                    group.priceVariant = false
                end
                if BBB.IS_RETAIL and held.link ~= group.link then
                    group.otherLinks = group.otherLinks or {}
                    group.otherLinks[held.link or false] = true
                end
                if links and count == 1 and group.total > 0 and group.largest == 1 then
                    group.at = group.at or { group.bag, group.slot }
                    group.at[#group.at + 1], group.at[#group.at + 2] = bag, slot
                end
                group.total, group.slots = group.total + count, group.slots + 1
                if stays ~= nil and stays[slot] ~= nil then group.kept = (group.kept or 0) + count end
                if count > group.largest then group.largest = count end
                -- One stack a merchant buys is enough to keep the vendor's price.
                if noValue == false or group.noValue == nil then group.noValue = noValue end
            end
        end
    end
    return groups, order, lockCount, links
end

-- How many unbound copies of a bag row's version the bags hold, the player's lock on them or not; nil where
-- the bags cannot be read, or the version of a copy cannot.
function steps.copiesHeld(itemId, variant)
    local api = BBB.Containers.readApi()
    if api == nil then return nil end
    local n, house, scratch = 0, steps.byHouse(variant, true), {}
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        for slot = 1, tonumber(api.slots(bag)) or 0 do
            local held = BBB.Containers.readSlot(api, bag, slot, scratch)
            if held ~= nil and held.itemId == itemId and held.bound ~= true then
                local version, status = variantOf(held, house)
                if status ~= "ok" then return nil end
                if version == variant then n = n + held.count end
            end
        end
    end
    return n
end

-- The most of a good one listing takes, where its pile fills more bag slots than one listing draws
-- on (a listing past them drops the connection), however few lie in each, or nil: the game's own
-- count, which its Sell tab's Max button reads, else what the smallest of that many stacks hold,
-- never more than any choice of them does. A pile in fewer slots costs no question; its readers take
-- it for a commodity alone, gear going up a piece an auction.
steps.LISTING_SLOTS = 50

function steps.listingMax(self, group)
    if group.slots <= steps.LISTING_SLOTS or self:AHPostGeneration() ~= "modern" then return nil end
    local ns, location = modernNamespace(), itemLocationFor(group.bag, group.slot)
    local read, count = guarded(ns and location and ns.GetAvailablePostCount, location)
    count = read and positiveInt(tonumber(BBB.PlainValue(count))) or nil
    if count ~= nil then return count end
    local api, sizes = BBB.Containers.readApi(), {}
    for _, bag in ipairs(api and BBB.Containers.carriedBags() or {}) do
        for slot = 1, tonumber(api.slots(bag)) or 0 do
            local held = BBB.Containers.readSlot(api, bag, slot)
            if held ~= nil and held.itemId == group.itemId and held.bound ~= true
                and not BBB.Containers.playerHeld(bag, slot) then
                sizes[#sizes + 1] = held.count
            end
        end
    end
    table.sort(sizes)
    count = 0
    for i = 1, math.min(#sizes, steps.LISTING_SLOTS) do count = count + sizes[i] end
    return positiveInt(count)
end

-- What a task-list row still means to post and the identity it draws on. A preview away from the
-- house has no action block yet, so it counts its task's quantity. Nil for a row that will not post
-- here.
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

-- Per item identity, so a task-list row and a bag row never both offer the same units.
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

-- A COUNT TYPED FOR SINGLE PIECES, SMALLER THAN WHAT IS CARRIED, is two numbers: how many have yet to go
-- up (`toGo`, steps.countUp) and how many it leaves (`keptBack`). The first stands to the end of the visit
-- it is typed in or for. With those up, or that visit `over`, the others stay back, never more of them than
-- the bags still hold: a piece put on, sold or locked was a kept one, and keeps no other back in its place.
-- `groups`: the bags as walked (bagGroups).
function steps.trimKept(self, groups, over)
    local post = attempt ~= nil and not attempt.done and identityKey(attempt.itemId, attempt.variant) or nil
    for key, terms in pairs(localTerms) do
        local toGo = terms.toGo or 0
        if terms.keptBack ~= nil and (over or toGo == 0) and key ~= post and steps.multisells(self) then
            groups = groups or (bagGroups(self))
            local group, id = groups[key], key:match("^%d+")
            local held = group and group.total or 0
            -- A version the game has not named yet is still carried, and bags that hold more than the
            -- kept ones as the last is up have yet to give that one away.
            if (group or not (groups["x:" .. id] or groups["v:" .. id]))
                and (over or terms.toGo == nil or held <= terms.keptBack) then
                local kept = math.min(terms.keptBack, math.max(0, held - toGo))
                terms.toGo, terms.keptBack = nil, kept > 0 and kept or nil
            end
        end
    end
end

-- The house a typed price is for: its market on WoW Forever, false at one the addon cannot name; the
-- other clients have one house.
function steps.pricedAt(self)
    if not steps.foreverClient(self) then return true end
    return not steps.unnamedHouse(self) and self:AHPostTermsMarketKey()
end

-- A PRICE IS THE AUCTION'S IT WAS TYPED OR TAKEN FOR, at the house it was typed at (`givenBack`): each
-- visit there offers it and no other house does, till it is posted at. Once that version has been
-- posted, at whichever house (`pricePosted`, steps.rememberPost), the next visit lets the price go, so
-- an item that comes back is priced off the house again, never Ready at the price that was beaten; the
-- pieces a press left unlisted keep it (steps.giveBack). `priceVisit` is the visit it was set in, or
-- posted in since: it holds for every lot of that, and for that alone at a house the addon cannot
-- name. One typed away from every house is the next one's. The stack and the duration stay.
function steps.letGoPrice(self, row)
    local terms = localTerms[row.identity]
    if terms == nil or terms.priceVisit == visitStartedAt then return end
    local back, here, copper = terms.givenBack, steps.pricedAt(self), nil
    if back == nil and terms.unitCopper ~= nil and not terms.pricePosted then
        copper = terms.unitCopper
        back = { copper = copper, house = here }
    elseif back ~= nil and here ~= false and back.house == here then
        copper = back.copper
    end
    terms.unitCopper, terms.pricePosted, terms.givenBack = copper, nil, back
    terms.priceVisit = copper ~= nil and visitStartedAt or nil
end

-- The price that waits for the pieces a press left unlisted goes with the last of them, wherever they went
-- (Retail and WoW Forever). Asked at every bag change away from the house, and the bags are walked only while
-- such a price waits.
function steps.trimPrices(self)
    if not steps.retailOrForever(self) then return end
    for _, terms in pairs(localTerms) do
        local left = terms.givenBack ~= nil and terms.givenBack.left or nil
        if left and steps.copiesHeld(left.itemId, left.variant) == 0 then
            terms.unitCopper, terms.pricePosted, terms.priceVisit, terms.givenBack = nil, nil, nil, nil
        end
    end
end

-- ── What came back from the auction house (Retail and WoW Forever) ──────────
--
-- An auction of the player's own that ran out or was cancelled comes back by letter. What such a
-- letter brought since that version was last posted at this house, at most a day ago, stands
-- first at the next visit (syncLocalRows), its row carrying when it came (`row.returnedAt`).
steps.RETURNED_SECONDS = 86400

-- Those letters by item id, newest first, each `{ at, name }`: the good is the letter's own
-- attachment, the name its subject's. Read off the character's mail record once a visit.
function steps.returnedLetters(self)
    local held = steps.returnedRead
    if held ~= nil and held.visit == visitStartedAt then return held.byItem end
    local byItem, now = {}, termsNow(self)
    steps.returnedRead = { visit = visitStartedAt, byItem = byItem }
    if not now or not callable(self.MailHistoryRows) or not callable(self.MailHistoryReturn) then
        return byItem
    end
    local ok, rows = pcall(self.MailHistoryRows, self, { kind = "opened" })
    for _, letter in ipairs(ok and type(rows) == "table" and rows or {}) do
        local ended, name = nil, nil
        if letter.at <= now and now - letter.at <= steps.RETURNED_SECONDS then
            ended, name = self:MailHistoryReturn(letter.subject)
        end
        for _, item in ipairs(ended and letter.items or {}) do
            local list = byItem[item.itemId] or {}
            byItem[item.itemId] = list
            list[#list + 1] = { at = letter.at, name = name }
        end
    end
    return byItem
end

-- The name a bag row's stack goes by, as its link has it (without the mark a crafted reagent's
-- draws there), and a WoW Forever version's own; nil for what cannot be read.
function steps.rowNames(self, row)
    local link = type(row.link) == "string" and row.link or nil
    local name = link and link:match("|h%[(.-)%]|h") or nil
    if name then name = name:gsub("|A.-|a", ""):gsub("|T.-|t", ""):match("^%s*(.-)%s*$") end
    if not link or row.variant == nil or not callable(self.ItemVersionOfLink)
        or not callable(self.ItemVersionName) then
        return name, nil
    end
    local ok, id, suffix = pcall(self.ItemVersionOfLink, self, link)
    if not ok or id ~= row.itemId or type(suffix) ~= "number" or suffix <= 0 then return name, nil end
    local read, version = pcall(self.ItemVersionName, self, id, suffix)
    return name, read and type(version) == "string" and version or nil
end

-- Mark each bag row whose good came back. A version answers to its name alone, and only where one
-- carried row bears it; the plain good to the item the letter held, unless the letter names a
-- version of it.
function steps.markReturned(self, rows)
    local letters, named, plain = steps.returnedLetters(self), {}, {}
    for _, row in ipairs(rows) do
        row.returnedAt = nil
        if row.kind == nil and letters[row.itemId] ~= nil then
            local name, version = steps.rowNames(self, row)
            if row.variant == nil then plain[row.itemId] = { row = row, name = name } end
            for _, each in ipairs({ name or false, version or false }) do
                local key = row.itemId .. "|" .. tostring(each)
                if each and named[key] ~= row then
                    if named[key] == nil then named[key] = row else named[key] = false end
                end
            end
        end
    end
    for id, list in pairs(letters) do
        for _, letter in ipairs(list) do
            local row, own = named[id .. "|" .. tostring(letter.name)], plain[id]
            if row == nil and own ~= nil and not (own.name and #letter.name > #own.name
                and letter.name:sub(1, #own.name) == own.name) then
                row = own.row
            end
            if row and row.returnedAt == nil then
                local posted = steps.rememberedFor(self, row)
                if posted == nil or posted.at < letter.at then row.returnedAt = letter.at end
            end
        end
    end
end

-- ── A local row's shape: stack, stack count and duration ────────────────────
--
-- The player's own terms first, then what they last posted, then the defaults, all held to what the
-- bags have now. A commodity posts as one stack, so a remembered entry marks an amount the player
-- chose by a stack count of OWN_AMOUNT; any other means the whole holding. `ownAmount` is that
-- amount before the bags cut it.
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
    if row.commodity ~= true and cap > steps.STACK_MAX then cap = steps.STACK_MAX end
    if row.commodity == true and row.listingMax ~= nil and cap > row.listingMax then cap = row.listingMax end
    -- Until the game says whether the item is a commodity, such a count cannot be read as stacks.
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
    row.keptBack = nil
    if row.commodity == true then
        numStacks = 1
        stacksCap = 1
    elseif stackSize == 1 and steps.multisells(self) then
        -- Single items are listed one an auction, so a count remembered from presses of one says
        -- how many were left then, never how many the player wants up. A count they typed stands
        -- until that many are up, and from then on keeps the others back (steps.trimKept).
        numStacks = math.max(0, math.min(terms.toGo or stacksCap - (terms.keptBack or 0), stacksCap))
        row.keptBack = numStacks < stacksCap and stacksCap - numStacks or nil
    else
        numStacks = positiveInt(terms.numStacks) or (remembered and remembered.numStacks) or stacksCap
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

-- A positive whole second.
local function legendStamp(value, fallback)
    local n = tonumber(value)
    if n ~= nil and n == n and n > 0 and n < 2 ^ 53 then return math.floor(n) end
    return fallback
end

local function deliveryEnabled(self)
    return self.IN_GAME_PRICE_DELIVERY_ENABLED and true or false
end

-- The price the player last posted at. It may have come from a price source, so the switch that
-- turns those off hides it too. The remembered stack and duration are not prices and stay. Where the
-- delivery doubts the good's price and nobody else sells, nothing says that the last one still holds.
local function rememberedPrice(self, row)
    if not deliveryEnabled(self) or steps.unsoldAway(self, row)
        or steps.unsold(row) and steps.disputed(self, row) then
        return nil
    end
    return steps.rememberedFor(self, row)
end

-- The min buyout, or its reading's usual level where it stands far under that.
function steps.worthBuyout(quote)
    if not quote.buyoutFarUnder then return quote.buyout end
    return quote.buyoutLevel
end

-- What a bag row's rules are measured off, its kind and when it was read: the market value, else
-- the min buyout, else the player's last post; nil asks for a price. Never the listing being
-- undercut, or the floor would follow a mispriced listing down.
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

-- The cut most houses take, in basis points.
steps.COMMON_CUT_BPS = 500

-- The house's cut in basis points: CraftQueue.lua's figure, else the common five percent.
function steps.cutBps(self)
    local bps = steps.COMMON_CUT_BPS
    if callable(self.CraftCutBps) then
        local ok, read = pcall(self.CraftCutBps, self)
        read = ok and tonumber(read) or nil
        if read ~= nil and read == read and read >= 0 and read < 10000 then bps = read end
    end
    return bps
end

function BBB:AHPostVendorCutBps()
    return steps.cutBps(self)
end

--- Whether the open house's cut is known, so that a surface may say what a sale brings: false at an
--- auctioneer nothing names (BBB:IsUnidentifiedAuctionHouse), where the larger cut is assumed.
function BBB:AHPostCutKnown()
    return not steps.unnamedHouse(self)
end

-- The least unit price that brings at least what a vendor pays. On Retail and WoW Forever that is
-- after the house's cut, rounded up so no rounding or count nets less; elsewhere the vendor's price
-- itself.
function steps.vendorFloor(self, vendor)
    vendor = positiveInt(vendor)
    if not vendor then return nil end
    if not steps.modernRules(self) then return vendor end
    local floor = math.ceil(vendor * 10000 / (10000 - steps.cutBps(self)))
    if floor > moneyCeiling() then floor = moneyCeiling() end
    return floor
end

--- The same on the house's grain, or nil without a vendor price.
function BBB:AHPostVendorFloor(vendorCopper)
    local floor = steps.vendorFloor(self, vendorCopper)
    if not floor then return nil end
    local grain = self:AHPostPriceGrain()
    if grain > 1 then floor = math.ceil(floor / grain) * grain end
    return floor
end

-- The min price as a share of the min buyout, and that share exactly. A share under 100 always
-- leaves room for one undercut, since one silver can be more than the difference on a cheap item.
function steps.buyoutShare(buyout, defaults, grain)
    local exact = math.floor(buyout * defaults.buyoutPercent / 100)
    if defaults.buyoutPercent >= 100 then return exact, exact end
    local step = (grain > 1) and defaults.undercutSilver or defaults.undercut
    local once = buyout - math.max(step, grain)
    if grain > 1 then once = math.floor(once / grain) * grain end
    return (once >= 1 and once < exact) and once or exact, exact
end

-- Limits for following a fallen market, in percent: at least this much of the market value or, with
-- none held, at most this much under the min buyout.
steps.FOLLOW_VALUE_PERCENT = 50
steps.FOLLOW_UNDER_PERCENT = 20

-- Whether the min buyout was read after the row's own reading.
function steps.readSince(self, row, quote)
    local at = type(row.snap) == "table" and row.snap.readAt or nil
    local stamp = callable(self.QuoteFigureStamp) and self:QuoteFigureStamp(quote) or nil
    return at ~= nil and stamp ~= nil and stamp > at
end

-- A held min buyout can be days old. Where at least two other sellers stand at a price under the
-- min price `share`, on the house's money as the caller has it, that price counts as the min buyout now.
-- Never under the vendor floor or the limits above, and only while the player keeps the shipped
-- share, since one they set is their own stop. Answers that price and the least a post may ask, or
-- nil.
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
    local facts = itemFacts(row.itemId, row.noValue, row.link)
    local vendor = steps.vendorFloor(self, facts and facts.sellPrice)
    if vendor and vendor > least then least = vendor end
    if grain > 1 then least = math.ceil(least / grain) * grain end
    if lowest < least then return nil end
    return lowest, least
end

-- The rules' max price, never over the most a post of ours may ask.
function steps.ruleMax(reference, defaults)
    return math.min(math.floor(reference * defaults.ceilingPercent / 100), moneyCeiling())
end

-- Whether a bag row's reading speaks against the held market value whose max price is `maximum`: its lowest listing
-- stands over that and over the shipped max price, so that one the player lowered goes on cutting, and a second
-- seller stands behind it or the delivery doubts the value itself. One seller's listing alone may be a joke.
function steps.readingDisputes(self, row, quote, maximum)
    local snap = row.snap
    local lowest = type(snap) == "table" and snap.scope == "market" and positiveInt(snap.lowest)
    if not lowest or lowest <= maximum
        or lowest <= steps.ruleMax(quote.market, BBB.AUCTIONING_DEFAULTS) then
        return false
    end
    return not snap.own and callable(BBB.SellersFrom) and BBB.SellersFrom(snap.ladder, lowest) >= 2
        or steps.disputed(self, row)
end

-- The rules' min price before the vendor floor and the grain, with the figure that set it and when
-- it was read. It is never over what the house takes at or under `maximum`. The fourth answer is
-- the share's percent where the price is exactly that share; the fifth is the held min buyout where
-- the row follows a fallen market.
function steps.ruleFloor(self, quote, remembered, defaults, grain, maximum, row)
    local reference, kind, asOf = localReference(quote, remembered)
    if not reference then return nil end
    local minimum = math.floor(reference * defaults.floorPercent / 100)
    local buyout = quote and not quote.buyoutFarUnder and positiveInt(quote.buyout) or nil
    if buyout and steps.buyoutFloor(self) then
        local share, exact = steps.buyoutShare(buyout, defaults, grain)
        local cap = maximum
        if cap and grain > 1 then cap = math.floor(cap / grain) * grain end
        -- A listing is weighed against the min price the row is skipped under, the share on the
        -- house's grain (localBlock), save where the max price cuts that short.
        local lifted = math.ceil(share / grain) * grain
        if cap and lifted > cap then lifted = share end
        local fallen, least = steps.fallenTo(self, row, quote, defaults, grain, lifted)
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

-- The least price UI/PostSteps.lua offers for one press, or nil. Not the min price: the press is
-- the player's own word for a price under that, which the bar then calls low.
function steps.matchFloor(self, row, quote)
    local defaults, grain = self:AuctioningDefaults(), self:AHPostPriceGrain()
    local reference = localReference(quote, rememberedPrice(self, row))
    local least = reference and math.floor(reference * defaults.floorPercent / 100) or 0
    local facts = defaults.vendorFloor and itemFacts(row.itemId, row.noValue, row.link) or nil
    local vendor = steps.vendorFloor(self, facts and facts.sellPrice)
    if vendor and vendor > least then least = vendor end
    if grain > 1 then least = math.ceil(least / grain) * grain end
    return least > 0 and least or nil
end

-- What the offer of an unpriced row rests on besides its own reading.
function steps.unpricedKey(self, row)
    local seen, at = steps.lastSeen(self, row)
    local any = steps.anyVariant(self, row)
    return (seen and (":seen" .. tostring(seen) .. "@" .. tostring(at)) or "")
        .. (any and (":any" .. tostring(any)) or "")
end

-- What prices the row right now, as one comparable word. A row priced under another key is priced
-- again (settleRow), so everything that can move its price must be in here.
referenceKeyOf = function(self, row)
    local terms = localTerms[row.identity]
    if terms and positiveInt(terms.unitCopper) then return "fixed" end
    -- The bait setting decides which listing a kept reading is priced from.
    local bait = ""
    if callable(self.BaitPercent) then
        local ok, percent = pcall(self.BaitPercent, self)
        bait = ":bait" .. tostring(ok and percent or nil)
    end
    local quote, remembered = steps.rowQuote(self, row), rememberedPrice(self, row)
    local reference, kind = localReference(quote, remembered)
    if not reference then return "none" .. steps.unpricedKey(self, row) .. bait end
    local key = kind .. ":" .. tostring(reference)
    if steps.awayHouse(self) then key = key .. ":away" end
    if row.snap ~= nil and steps.disputed(self, row) then key = key .. ":disputed" end
    if steps.vendorsOwn(self, row) then key = key .. ":vendor" end
    local buyout = quote and not quote.buyoutFarUnder and quote.buyout
    if buyout and steps.buyoutFloor(self) then
        key = key .. ":" .. tostring(buyout) .. (steps.readSince(self, row, quote) and ":since" or "")
    end
    return key .. bait
end

-- What a bag row's min and max price are measured off, for a surface that names its source and age:
-- `{ kind, quote }`, or `{ kind, at }` for the last post.
function steps.referenceOf(self, row)
    local quote, remembered = steps.rowQuote(self, row), rememberedPrice(self, row)
    local reference, kind = localReference(quote, remembered)
    if not reference then return nil end
    if kind == "last" then return { kind = kind, at = remembered.at } end
    return { kind = kind, quote = quote }
end

-- The lowest competing price less the undercut, offered to a row nothing else prices. Only off a
-- whole reading, since otherwise that lowest may be the player's own.
local function suggestionFor(self, row, snap)
    if type(snap) ~= "table" or snap.scope ~= "market" then return nil end
    local lowest = positiveInt(snap.lowest)
    if not lowest then return nil end
    local defaults = self:AuctioningDefaults()
    local grain = self:AHPostPriceGrain()
    local undercut = (grain > 1) and defaults.undercutSilver or defaults.undercut
    local unit = lowest - undercut
    if snap.own then
        -- The player's own listing is matched, never undercut.
        undercut, unit = 0, steps.ownMatch(self, lowest)
    elseif grain > 1 then
        unit = math.floor(unit / grain) * grain
    end
    if defaults.vendorFloor then
        local facts = itemFacts(row.itemId, row.noValue, row.link)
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
-- player's newest scan prices no row (steps.rowQuote), so here it is that sighting. None at a
-- goblin house, which no sighting is of, nor where it may be one (steps.unsoldAway).
function steps.lastSeen(self, row)
    -- Retail's item-wide sighting is for display only.
    if self.RetailVariantKey then return nil end
    local read = self.PriceVariantLastSeen
    if not callable(read) or (row.priceVariant == nil and steps.versioned(row))
        or steps.goblinHouse(self) or steps.unsoldAway(self, row) then
        return nil
    end
    local ok, seen, at, own = pcall(read, self, row.itemId, row.priceVariant)
    if ok and seen == nil and row.priceVariant ~= nil then
        local quote = steps.quoteFor(self, row.itemId, row.priceVariant)
        if self:QuoteOfOneSeller(quote) then seen, at, own = quote.buyout, quote.asOf, true end
    end
    seen = ok and positiveInt(seen) or nil
    if not seen or type(at) ~= "number" then return nil end
    return seen, at, own == true or nil
end

-- The vendor floor for a figure none of the row's rules measured; nil without one. The second
-- answer is true where the vendor's price cannot be read.
function steps.vendorGuard(self, row, undercut)
    local facts = self:AuctioningDefaults().vendorFloor and itemFacts(row.itemId, row.noValue, row.link) or nil
    if facts and facts.sellUnread then return nil, true end
    local vendor = facts and facts.sellPrice or nil
    local floor = vendor and self:AHPostVendorFloor(vendor) or nil
    if not floor then return nil end
    return { vendorMinCopper = vendor, minUnitCopper = floor, undercutCopper = undercut }
end

-- Where a vendor pays more than the lowest listing found would bring, says so instead of offering a
-- price. If that listing is far under the version's last sighting, it is no measure, and the
-- sighting is offered as the second answer. Nil where nobody lists the item: a sale to a merchant
-- cannot be taken back, so an old price must not send it there.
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

-- The price offered where no listing gave one: the last sighting, never under the vendor floor. The
-- row posts only what the player takes or types. Where a vendor pays more, nothing is offered and
-- the second answer is that sighting with the vendor's price.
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

-- The item's cheapest held price in any version: what an unpriced version is compared with, never
-- its price. WoW Forever, at the player's own house.
function steps.anyVariant(self, row)
    if row.priceVariant == nil or not steps.foreverClient(self) or steps.goblinHouse(self)
        or steps.unsoldAway(self, row) then
        return nil
    end
    local quote = steps.quoteFor(self, row.itemId)
    local copper = quote and positiveInt(steps.worthBuyout(quote)) or nil
    if not copper then return nil end
    return copper, quote
end

-- A version listed for less than this percent of its last sighting is not posted at that price
-- unasked.
steps.LISTED_SEEN_PERCENT = 70

-- Whether `lowest` is under that share, then the sighting itself.
function steps.farUnderSeen(self, row, lowest)
    local seen, at, own = steps.lastSeen(self, row)
    return seen ~= nil and lowest * 100 < seen * steps.LISTED_SEEN_PERCENT, seen, at, own
end

-- The price of a version nothing else prices: its lowest listing, where at least two other sellers
-- stand behind it, it is not under the item's cheapest held price in any version, and not far under
-- its last sighting. One stranger's price is only an offer. Answers it, the min price and when that
-- was read.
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

-- What the line of an unpriced row names beside it: a sighting that a vendor beats or that its
-- listing stands far under, else the item's cheapest price in any version. `{ kind, copper, quote |
-- ageSeconds, vendorCopper }`, or nil.
function steps.beside(self, row)
    if row.fixedCopper ~= nil or row.snap == nil or row.overMax then return nil end
    local listed = row.state == "ready" and type(row.action) == "table"
        and row.action.basis == "listed"
    if not listed and not (row.state == "deferred" and row.reason == "needs_price") then return nil end
    local lowest = type(row.suggest) == "table" and positiveInt(row.suggest.lowestCopper) or nil
    -- A last-seen offer already says where it came from.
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

-- The bag row as a post block in the shape a website task has, which LocalActionTask validates, and
-- the word for what priced it; nil and `needs_price` where nothing does. Then the vendor's price
-- where it is the min price, the rules' own max price, steps.ruleFloor's last two answers and what the
-- good is worth where no post may ask that much. `untyped` leaves the player's own price out.
local function localBlock(self, row, quote, untyped)
    local terms = not untyped and localTerms[row.identity] or {}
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
    local basis, vendorMin, ruleMax, minPercent, followed, worth
    local minLeaf, maxLeaf, normalLeaf, undercut
    local fixed = positiveInt(terms.unitCopper)
    if fixed and grain > 1 then fixed = math.floor(fixed / grain) * grain end
    if fixed and fixed >= 1 then
        -- The player's own price exactly: min, max and normal are one figure, so no reading can
        -- move it.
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
            maximum = steps.ruleMax(reference, defaults)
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
            local facts = itemFacts(row.itemId, row.noValue, row.link)
            -- The vendor's price is unreadable, so these rules could post for less than a vendor
            -- pays.
            if facts and facts.sellUnread then return nil, "needs_price" end
            local vendor = facts and facts.sellPrice or nil
            local floor = steps.vendorFloor(self, vendor)
            -- At equal figures the row names the vendor's.
            if floor and (floor > minimum
                or (floor == minimum and steps.modernRules(self))) then
                minimum, minName, vendorMin = floor, "vendor", vendor
            end
        end
        if minimum < 1 then minimum = 1 end
        -- Before the vendor floor raises it.
        ruleMax = maximum
        if maximum < minimum then maximum = minimum end
        -- The min price goes up to the first figure the house can take. The max price is not raised
        -- with it: a min over the max skips the row instead of posting over the max.
        if grain > 1 then minimum = math.ceil(minimum / grain) * grain end
        if minimum < grain then minimum = grain end
        -- Named only where the min price as posted is exactly that share.
        if shareOf ~= nil and minimum == shareOf and minName ~= "vendor" then minPercent = share end
        local normal = reference
        if normal > moneyCeiling() then worth = normal end
        if normal < minimum then normal = minimum end
        if normal > maximum then normal = maximum end
        minLeaf = leaf(minimum, minName, minName == "vendor" and now or minAsOf)
        maxLeaf = leaf(maximum, kind, asOf)
        normalLeaf = leaf(normal, kind, asOf)
        undercut = (grain > 1) and defaults.undercutSilver or defaults.undercut
    end
    -- A version this key cannot spell, or a lot over the form's stack, travels on the normalized action
    -- (localAction).
    local itemKey = "i:" .. tostring(row.itemId)
    if type(row.variant) == "number" then itemKey = itemKey .. ":" .. tostring(row.variant) end
    local stackSize = positiveInt(row.stackSize) or 1
    local numStacks = positiveInt(row.numStacks) or 1
    local block = {
        itemKey = itemKey,
        qty = stackSize * numStacks,
        stackSize = math.min(stackSize, steps.STACK_MAX),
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
    return block, basis, vendorMin, ruleMax, minPercent, followed, worth
end

-- The row's operation, its basis and the wire block it came from, or nil and why nothing prices it.
local function localAction(self, row, quote)
    local block, basis, vendorMin, ruleMax, minPercent, followed, worth = localBlock(self, row, quote)
    if not block then return nil, basis end
    local action = normalizeAction(block)
    if not action then return nil, "validation_failed" end
    action.itemKey.variant, action.itemKey.bagRow = row.variant, true
    action.stackSize = positiveInt(row.stackSize) or 1
    action.fixed = basis == "fixed"
    action.basis = basis
    -- What the vendor pays, set only where that, and no figure of the player's, is the min price.
    action.vendorMinCopper = vendorMin
    -- The posting rules' own max price. The vendor floor can raise `maxUnitCopper` above it.
    action.ruleMaxCopper = ruleMax
    -- The rules' share of the min buyout, where the min price is exactly that share.
    action.minBuyoutPercent = minPercent
    -- The held min buyout of a row that follows a fallen market.
    action.followedCopper = followed
    if worth then action.normalUnitCopper = worth end
    -- A max price measured off a single listing or the last post never cuts a live price without
    -- asking. Nor does a version's market value, which rests on the few listings of one snapshot, the
    -- most a post may ask (steps.ruleMax), the own house's market value at another house, or one that the live
    -- listings speak against.
    action.maxAsks = basis ~= "fixed" and (basis ~= "market" or ruleMax >= moneyCeiling()
        or (steps.versioned(row) and steps.modernRules(self)) or steps.awayHouse(self)
        or steps.readingDisputes(self, row, quote, ruleMax))
    return action, basis, block
end

--- The min price the rules give bag row `taskUid` now, whatever price the player typed for it; nil
--- where nothing prices it.
function BBB:AHPostRulesMin(taskUid)
    local row = rowsByUid[taskUid]
    if row == nil or not isLocalUid(taskUid) then return nil end
    local block = localBlock(self, row, steps.rowQuote(self, row), true)
    return block and block.minUnitCopper.copper or nil
end

-- The shape of a row with no price yet, so that its gates and its search can run.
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

-- Armed with the confirm bar, so that terms edited between the paint and the click stop the post.
-- nil on a plan row.
termsKeyOf = function(row)
    if type(row) ~= "table" or not isLocalUid(row.taskUid) then return nil end
    return table.concat({ tostring(row.fixedCopper or ""), tostring(row.stackSize),
        tostring(row.numStacks), tostring(row.durationCode) }, ":")
end

-- What a row would post at by the held prices and the player's own figures, or nil. Read again at
-- every call and never stored on the row, so a figure goes the moment its price window closes.
-- `read` is the row's quote if the caller already has it, false for none.
estimateFor = function(self, row, read)
    if type(row) ~= "table" or row.state == "blocked" or row.state == "done" then
        return nil
    end
    -- A live price over a max price that asks: the row shows the price on offer, never a figure no
    -- press posts.
    if row.overMax then return nil end
    -- An empty answer that cannot be told from a failed read prices nothing; the row asks for a
    -- price.
    if row.unread and steps.retailOrForever(self) then return nil end
    -- A version is never priced from the plain item's quote.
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
        -- What the figure's words say it is: the min buyout less the undercut, or the ceiling or
        -- floor that changed it.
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
    -- So that the words never call a match an undercut.
    if basis == "buyout" then out.undercutCopper = taken end
    if basis == "last" then
        local remembered = steps.rememberedFor(self, row)
        out.at = remembered and remembered.at or nil
    end
    -- A typed price posts as typed. What it stands under by the rules (the min price, the vendor's
    -- price) is said, never applied. `vendorMore` means that only the house's cut puts it under the
    -- vendor's.
    if action.fixed then
        local defaults = self:AuctioningDefaults()
        local under = {}
        local remembered = rememberedPrice(self, row)
        local reference = localReference(quote, remembered)
        local grain = self:AHPostPriceGrain()
        local minimum
        if reference then
            local min, _, _, _, followed = steps.ruleFloor(self, quote, remembered, defaults,
                grain, steps.ruleMax(reference, defaults), row)
            minimum, out.fallen = min, steps.farFallen(followed, unit, quote)
        end
        if minimum ~= nil and grain > 1 and steps.modernRules(self) then
            minimum = math.ceil(minimum / grain) * grain
        end
        if minimum ~= nil and minimum >= 1 and unit < minimum then under.minCopper = minimum end
        local facts = defaults.vendorFloor and itemFacts(row.itemId, row.noValue, row.link) or nil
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

-- The held min buyout and its quote, where a row that follows a fallen market is more than
-- `FOLLOW_UNDER_PERCENT` below it; else nil.
function steps.farFallen(held, unit, quote)
    if not positiveInt(held) or not positiveInt(unit)
        or unit * 100 >= held * (100 - steps.FOLLOW_UNDER_PERCENT) then
        return nil
    end
    return { copper = held, quote = quote }
end

-- ── What a post that brings little stands under (Retail and WoW Forever) ────

-- The share of a plain good's market value a post under it is called low at, in percent.
steps.LOW_VALUE_PERCENT = 70

-- What one unit sold at `unit` falls short of, the first that is true: what making one costs this
-- character, what it paid for one, each against what the sale brings after the cut (the common one
-- where the house's is not known, so no doubt makes a price low); the good's market value at the
-- player's own house. A figure held for an item says nothing of one version of it.
function steps.lowPrice(self, row, unit)
    local cut = self:AHPostCutKnown() and steps.cutBps(self) or steps.COMMON_CUT_BPS
    local net = unit - math.floor(unit * cut / 10000)
    local made, at = nil, nil
    if callable(self.CraftCostEach) then made, at = self:CraftCostEach(row.itemId) end
    if positiveInt(made) and made > net then return { kind = "made", copper = made, at = at } end
    local deals = self.MarketDeals
    if steps.versioned(row) or type(deals) ~= "table" or not callable(deals.versionsDiffer)
        or deals.versionsDiffer(self, row.itemId) then
        return nil
    end
    local paid = callable(self.LedgerPaidEach) and positiveInt(self:LedgerPaidEach(row.itemId)) or nil
    if paid and paid > net then return { kind = "paid", copper = paid } end
    local quote = not steps.goblinHouse(self) and steps.rowQuote(self, row) or nil
    local market = quote and positiveInt(quote.market) or nil
    if market and unit * 100 < market * steps.LOW_VALUE_PERCENT then
        return { kind = "market", copper = market, quote = quote }
    end
    return nil
end

--- Why a post of the bag row `taskUid` at `unitCopper` each is a low one, or nil: `{ kind, copper, at,
--- quote }`, the figure in copper for one ("made", with when its oldest price was read; "paid";
--- "market", with its quote). What is not known says nothing. Asked for the row on the bar alone and
--- kept five seconds: it reads the character's record and prices a recipe.
function BBB:AHPostLowPrice(taskUid, unitCopper)
    local row, unit = rowsByUid[taskUid], positiveInt(unitCopper)
    if not row or not unit or not isLocalUid(taskUid) or row.kind ~= nil
        or not steps.modernRules(self) then
        return nil
    end
    local held, now = steps.lowRead, steps.kitClock()
    if held == nil or held.row ~= row or held.unit ~= unit or held.have ~= row.have or now == nil
        or now < held.at or now - held.at >= 5 then
        local ok, low = pcall(steps.lowPrice, self, row, unit)
        held = { row = row, unit = unit, have = row.have, at = now or 0, low = ok and low or nil }
        steps.lowRead = held
    end
    return held.low
end

-- What the vendor pays, where undercutting `lowest` would bring less than that after the house's
-- cut. Retail and WoW Forever only.
function steps.vendorOver(self, action, lowest)
    if not steps.modernRules(self) then return nil end
    local vendor = type(action) == "table" and positiveInt(action.vendorMinCopper) or nil
    local min = vendor and positiveInt(action.minUnitCopper) or nil
    lowest = positiveInt(lowest)
    if not min or not lowest then return nil end
    local grain = self:AHPostPriceGrain()
    local unit = math.max(1, lowest - (tonumber(action.undercutCopper) or 0))
    if grain > 1 then unit = math.floor(unit / grain) * grain end
    return unit < min and vendor or nil
end

-- Whether the min price is the vendor's price rounded up to whole silver, so that the row's words
-- do not call it a min price the player set. Ask only after `steps.vendorOver` answered nil.
function steps.vendorSilver(self, action)
    if not steps.modernRules(self) or self:AHPostPriceGrain() <= 1 then return nil end
    return type(action) == "table" and positiveInt(action.vendorMinCopper) ~= nil or nil
end

-- Whether the vendor floor raised the max price above the rules' own, which the row's words name.
function steps.vendorRaised(action)
    return type(action) == "table" and positiveInt(action.vendorMinCopper) ~= nil
        and type(action.ruleMaxCopper) == "number" and type(action.maxUnitCopper) == "number"
        and action.maxUnitCopper > action.ruleMaxCopper
end

-- What a figure held at the vendor floor is, for its words: `cut` is the least price that brings
-- the vendor's after the house's cut, `price` the vendor's price itself.
function steps.vendorHeld(self)
    return steps.modernRules(self) and "cut" or "price"
end

-- The same for a min price set by the vendor's price: `cut`, or `silver` where the house posts
-- whole silver and it was rounded up. nil where the min price keeps its own words.
function steps.vendorSetMin(self, action)
    if not steps.modernRules(self) or type(action) ~= "table"
        or positiveInt(action.vendorMinCopper) == nil then
        return nil
    end
    return self:AHPostPriceGrain() > 1 and "silver" or "cut"
end

-- Per-unit prices, cheapest first. `unread` marks the rows whose owner went unread, any of which
-- may be the player's own.
function steps.unitsOf(result)
    local rows = type(result) == "table" and result.rows or nil
    if type(rows) ~= "table" then return nil end
    local out = { unread = {} }
    for _, entry in ipairs(rows) do
        out[#out + 1] = math.floor(entry.buyoutCopper / entry.count)
        if entry.hasAllInfo == false then out.unread[#out] = true end
        if #out >= 200 then break end
    end
    return out
end

-- For a row skipped under its min price: the cheapest listing at or over that price, and that
-- listing less the undercut. nil where the result is no higher than the min price, where the max
-- price cuts it, where an unread owner at that price may be the player, or where the reading is not
-- the whole listing. Retail and WoW Forever only.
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

-- THE ONE ANSWER FOR A CARRIED STACK (BBB:StackSellAdvice, which its tooltip says) RULES ITS ROW TOO
-- where it is the vendor: he pays more than every figure held brings after the cut, or for grey goods
-- too little less. The row then reads "Vendor it", stands last and is passed by the run, before it is
-- looked up and after it. Retail and WoW Forever, while the rules keep the vendor floor; never over a
-- price the player typed, nor by the held figures at a house they do not describe (steps.awayHouse).

-- What he pays for one where that is the answer, else nil. Kept a second, or until a posting rule
-- moves, and asked only where the row's own figures come near him: it reads what the stack is needed
-- for and worth elsewhere.
function steps.vendorsOwn(self, row)
    if row.kind ~= nil or row.bag == nil or row.fixedCopper ~= nil then return nil end
    local now, held = steps.kitClock(), row.told or {}
    if held.at ~= nil and now ~= nil and now >= held.at and now - held.at < 1 then return held.vendor end
    local vendor, unit = nil, nil
    if steps.modernRules(self) and callable(self.StackSellAdvice) and callable(self.VendorIsBetter)
        and self:AuctioningDefaults().vendorFloor and not steps.awayHouse(self) then
        local facts, quote = itemFacts(row.itemId, row.noValue, row.link), steps.rowQuote(self, row)
        vendor = facts and facts.sellPrice or nil
        unit = quote and math.max(positiveInt(steps.worthBuyout(quote)) or 0, positiveInt(quote.market) or 0)
    end
    if vendor and (unit or 0) > 0 then
        local cut, have = steps.cutBps(self), positiveInt(row.have) or 1
        local total = unit * have
        local ok, word = pcall(function()
            return self:VendorIsBetter(row.quality, vendor * have, total - math.floor(total * cut / 10000),
                unit * (10000 - cut) < vendor * 10000)
                and self:StackSellAdvice(row.itemId, row.bag, row.slot) or nil
        end)
        if not ok or word ~= "vendor" then vendor = nil end
    else
        vendor = nil
    end
    held.at, held.vendor = now, vendor
    row.told = held
    return vendor
end

-- How little more than that vendor pays all of the row's good would bring with one going at `unit`,
-- after the cut; nil where it brings no more.
function steps.littleMore(self, row, vendor, unit)
    if not positiveInt(unit) then return nil end
    local have = positiveInt(row.have) or 1
    local total = unit * have
    return positiveInt(total - math.floor(total * steps.cutBps(self) / 10000) - vendor * have)
end

-- That vendor's price where the answer stands over the row's own reading: at the lowest listing it
-- found (BBB:SellAdviceHolds), and always where nobody else lists the good.
function steps.stillVendors(self, row, snap)
    local lowest = positiveInt(snap.lowest)
    if snap.scope ~= (lowest and "market" or "empty") then return nil end
    local vendor = steps.vendorsOwn(self, row)
    if not vendor or not lowest then return vendor end
    local ok, holds = pcall(self.SellAdviceHolds, self, "vendor", row.itemId, row.bag, row.slot, lowest)
    return ok and holds == true and vendor or nil
end

-- What a waiting row of the vendor's shows, in steps.heldUnderMin's shape: the min buyout held, or the
-- market value (`valueCopper`) where none is, and how little more it brings. Nil past the bounds of
-- that verdict (steps.heldAt, steps.heldStands): the row is then only not Ready (steps.quoted).
function steps.heldForVendor(self, row)
    if row.state ~= "deferred" or not steps.QUOTE_WAITS[row.reason] or row.live ~= nil then return nil end
    local vendor = steps.vendorsOwn(self, row)
    local quote = vendor and steps.rowQuote(self, row) or nil
    if not quote then return nil end
    local buyout = positiveInt(steps.worthBuyout(quote))
    local value = not buyout and positiveInt(quote.market) or nil
    local at = steps.heldAt(self, quote, value and "market" or nil)
    if not at or not steps.heldStands(self, row, at) then return nil end
    return { lowestCopper = buyout, valueCopper = value, vendorCopper = vendor,
        minCopper = type(row.action) == "table" and positiveInt(row.action.minUnitCopper) or nil,
        moreCopper = steps.littleMore(self, row, vendor, buyout or value), quote = quote }
end

-- How old a held min buyout may be: BootyBayBroker Data's own figure lasts its daily file's cycle,
-- any other the shorter bound.
function steps.heldMaxAge(quote)
    if quote.packaged == true and quote.fromScan ~= true then
        return tonumber(BBB.HELD_VERDICT_DATA_MAX_AGE_SECONDS)
    end
    return tonumber(BBB.HELD_VERDICT_MAX_AGE_SECONDS)
end

-- When a held figure (`figure`: BBB:QuoteFigureStamp's) was read, where it is no older than its
-- source allows for judging a waiting bag row (steps.heldMaxAge); nil otherwise.
function steps.heldAt(self, quote, figure)
    local at = callable(self.QuoteFigureStamp) and self:QuoteFigureStamp(quote, figure) or nil
    local now = callable(self.ServerNow) and self:ServerNow() or nil
    local maxAge = steps.heldMaxAge(quote)
    if type(at) ~= "number" or type(now) ~= "number" or not maxAge or now - at > maxAge then return nil end
    return at
end

-- Whether a figure read at `at` may still judge the row: at the house, never where this visit's owned
-- read is missing or shows the item listed: the delivered min buyout may be the player's own listing,
-- which the live reading leaves out. Away from the house no read is taken, and the row's preview names
-- the figure as its estimate does. Nor, as My auctions' surface.heldVerdicts, where the player posted
-- or cancelled that version since: the post's search read a newer market, and the figure may count the
-- listing the cancel took down.
function steps.heldStands(self, row, at)
    if steps.visitOpen then
        local listed = listedQuantity(steps.ownedRead(self), row.itemId)
        if listed == nil or listed > 0 then return false end
    end
    local suffix = 0
    if row.priceVariant ~= nil then
        suffix = callable(self.ItemSuffixOfBonus) and self:ItemSuffixOfBonus(row.priceVariant) or nil
    end
    local posted = self:AHPostLastPostedAt(row.itemId, suffix)
    local cancelled = self:AHPostLastCancelledAt(row.itemId, suffix)
    return not ((type(posted) == "number" and posted >= at)
        or (type(cancelled) == "number" and cancelled >= at))
end

-- A bag row waiting for its search whose quoted min buyout, undercut, would price under
-- its min price: `{ lowestCopper, minCopper, vendorCopper, vendorSilver, quote }` (the
-- vendor's two as steps.vendorOver and steps.vendorSilver answer them), for display only,
-- and only while that figure may judge it (steps.heldAt, steps.heldStands).
function steps.heldUnderMin(self, row)
    if row.state ~= "deferred" or not steps.QUOTE_WAITS[row.reason]
        or row.live ~= nil or not isLocalUid(row.taskUid) or not steps.retailOrForever(self)
        or steps.awayHouse(self) then
        return nil
    end
    local quote = steps.rowQuote(self, row)
    local lowest = quote and positiveInt(quote.buyout) or nil
    local at = lowest and steps.heldAt(self, quote) or nil
    if at == nil then return nil end
    local action = localAction(self, row, quote)
    if type(action) ~= "table" or action.needsPrice or action.fixed
        or not positiveInt(action.minUnitCopper) then
        return nil
    end
    local _, why = self:AHPostPrice(action, { state = "answered", lowest = lowest,
        scope = "market" })
    if why ~= BBB.AH_SKIP_REASON_BELOW_MIN or not steps.heldStands(self, row, at) then return nil end
    local vendor = steps.vendorOver(self, action, lowest)
    return { lowestCopper = lowest, minCopper = action.minUnitCopper, vendorCopper = vendor,
        vendorSilver = vendor == nil and steps.vendorSilver(self, action) or nil, quote = quote }
end

-- Whether a vendor pays more than the held min buyout brings. It orders the list and the searches
-- and is never the row's verdict. False away from the player's own house, whose listings that figure
-- describes.
function steps.vendorSays(self, row)
    local action = row.action
    if type(action) ~= "table" or action.fixed or not steps.modernRules(self)
        or steps.awayHouse(self) then
        return false
    end
    if steps.vendorsOwn(self, row) then return true end
    local quote = steps.rowQuote(self, row)
    local buyout = quote and positiveInt(quote.buyout) or nil
    return buyout ~= nil and steps.vendorOver(self, action, buyout) ~= nil
end

-- Whether the stack of a bag row a vendor pays `vendor` for, more than posting it brings, is
-- better kept from him: where the one answer for the stack (BBB:StackSellAdvice) says to
-- disenchant it, or gives a reason for having no word (better than the piece worn, worth more in
-- materials, not read); or where it names no vendor (it is silent on a version nothing prices) and
-- this character's materials from it bring more than the vendor pays. Never a commodity. The second
-- answer is "disenchant" where that answer is, or would be with the version going at `lowest`, the
-- listing the row was read at (BBB:SellAdviceHolds). Read again after a second: it reads the
-- materials' prices. False without either reader, as off WoW Forever.
function steps.betterKept(self, row, vendor, lowest)
    if row.bag == nil or not callable(self.CanDisenchant) or not callable(self.DisenchantFigures)
        or not callable(self.StackSellAdvice) then
        return false
    end
    local now, held = steps.kitClock(), row.keeps
    if held ~= nil and now ~= nil and held.vendor == vendor and held.lowest == lowest
        and now >= held.at and now - held.at < 1 then
        return held.better, held.word
    end
    local ok, better, word = pcall(function()
        local breaks = self:CanDisenchant() == true
        if not breaks and row.commodity == true then return false end
        local advice, why = self:StackSellAdvice(row.itemId, row.bag, row.slot)
        if why ~= nil then return true end
        if advice == "disenchant" then return true, advice end
        if advice == "vendor" or not breaks then return false end
        if lowest and callable(self.SellAdviceHolds)
            and self:SellAdviceHolds("disenchant", row.itemId, row.bag, row.slot, lowest) then
            return true, "disenchant"
        end
        local made = self:DisenchantFigures(row.itemId, row.link)
        local brings = type(made) == "table" and tonumber(made.net or made.floor) or nil
        return brings ~= nil and brings > vendor
    end)
    better = ok and better == true
    word = better and word or nil
    row.keeps = now ~= nil and { at = now, vendor = vendor, lowest = lowest, better = better, word = word }
        or nil
    return better, word
end

-- ── The commodity verdict, per item, for the visit ─────────────────────────
-- Asked once per item and visit, since asking at every sync would walk the bags per item. An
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

-- The task list the plan rows were made from: its number, false for none yet, and the device it was
-- numbered for, because a new sign-in counts from 1 again.
local minted = { sequence = false, device = nil }

local function currentPlan(self)
    if not callable(self.WorkflowPlanState) then return nil end
    local ok, state = pcall(self.WorkflowPlanState, self)
    if not ok or type(state) ~= "table" then return nil end
    return state.planSequence, state.deviceRef
end

-- The stacks that stay in the bags, for what the character needs or a Warehouse rule keeps
-- (BBB:NeededStacks), read once a derive; nil where none has to. Any other answer says only that it is
-- not known (`unread`).
function steps.keptStacks(self)
    if not callable(self.LevelingKeptStacks) then return nil end
    local ok, walk = pcall(self.LevelingKeptStacks, self)
    if ok and (walk == nil or type(walk) == "table" and type(walk.kept) == "table"
        and type(walk.surplus) == "table") then
        return walk
    end
    return { kept = {}, surplus = {}, unread = true }
end

-- Whether what has to stay cannot be read now (a quest just accepted, whose lines are on their way), so
-- that any stack may have to: no row is on offer meanwhile (rowModel) and no press posts one.
function steps.keepUnread(self, keep)
    if keep == nil then keep = steps.keptStacks(self) end
    steps.needUnread = type(keep) == "table" and keep.unread == true
    return steps.needUnread
end

-- How many units of `itemId` have to stay, 0 for none.
function steps.keepNeed(self, itemId)
    if not callable(self.LevelingKeepCount) then return 0 end
    local ok, need = pcall(self.LevelingKeepCount, self, itemId)
    return ok and type(need) == "number" and need or 0
end

-- What a row may offer of a group: what the plan does not hold, less what has to stay. Single pieces, so
-- every version of a green, go by the very stacks that stay (`group.kept`), and a good that stacks by
-- the units carried past them; with no reading of those the need comes off the total, so no unit it
-- covers is ever offered.
function steps.keepFree(self, keep, group, held)
    if group.kind ~= nil then return group.total - held end
    local surplus = keep and keep.surplus[group.itemId] or nil
    if type(surplus) ~= "number" then
        surplus = math.max(0, group.total - steps.keepNeed(self, group.itemId))
    elseif group.variant ~= nil or group.largest == 1 then
        surplus = group.total - (group.kept or 0)
    end
    return math.min(group.total, surplus) - held
end

-- What a row may offer of `total` carried, `held` of them the plan's and `largest` in the largest stack,
-- read now: the bags are walked for what stays only where some of the row's item has to at all.
function steps.keptFree(self, row, total, held, largest)
    if row.kind ~= nil or steps.keepNeed(self, row.itemId) < 1 then return total - held end
    local keep, kept = steps.keptStacks(self), 0
    local api, house = BBB.Containers.readApi(), steps.byHouse(row.variant, isLocalUid(row.taskUid))
    for bag, slots in pairs(api and keep and keep.kept or {}) do
        for slot, id in pairs(slots) do
            local stack = id == row.itemId and BBB.Containers.readSlot(api, bag, slot) or nil
            local version, status = nil, nil
            if stack and stack.bound ~= true then version, status = variantOf(stack, house) end
            if status == "ok" and version == row.variant then kept = kept + stack.count end
        end
    end
    return steps.keepFree(self, keep, { total = total, itemId = row.itemId, variant = row.variant,
        largest = largest, kept = kept }, held)
end

-- Why a press lists fewer of the item than the player carries.
function steps.keepText(self, row)
    if not callable(self.LevelingKeepText) then return nil end
    local ok, text = pcall(self.LevelingKeepText, self, row.itemId, row.link)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- Whether a bag row left aged, or blocked only because an owner went unread, is priced again from
-- its own reading. Retail and WoW Forever only.
function steps.pricedAgain(self, row)
    if not steps.retailOrForever(self) then return false end
    if row.state == "armed_stale" then return row.live ~= nil end
    return row.state == "blocked" and row.reason == "client_refused"
        and (row.snap.scope == "owner_unknown" or row.snap.scope == "partial")
end

-- Whether a bag row was refused over its own figures (a deposit the purse does not cover, a post no check lets
-- through): the refusal says nothing of other ones, which price the row again from what it stands on.
function steps.figuresRefused(row)
    return row.state == "blocked"
        and (row.reason == "insufficient_funds" or row.reason == "validation_failed")
end

-- `rows` in the order the player gave the list (BBB:AHPostSeatRows), where one stands: a row that
-- came since goes after every other, and one that left gives its place up.
function steps.inOrder(rows)
    local seats = steps.rowSeats
    local seated = seats ~= nil and seats.visit == visitStartedAt and seats.order or nil
    if seated == nil then return rows end
    local place = {}
    for index, row in ipairs(rows) do place[row] = seated[row.taskUid] or seats.ordered + index end
    table.sort(rows, function(a, b) return place[a] < place[b] end)
    seats.order, seats.ordered = {}, #rows
    for index, row in ipairs(rows) do seats.order[row.taskUid] = index end
    return rows
end

-- Whether a task-list row was blocked for want of its item and `group`, that item's stacks as walked, has what a
-- press of it needs now.
function steps.bagsSuffice(self, row, keep, group)
    if row.state ~= "blocked" or group == nil
        or (row.reason ~= "item_absent" and row.reason ~= "qty_short") then
        return false
    end
    local least = row.reason == "qty_short" and math.min(positiveInt(row.action.stackSize) or 1, leftQuantity(row)) or 1
    return math.min(postableUnits(row, group.total), steps.keepFree(self, keep, group, 0)) >= math.max(1, least)
end

-- Rebuilds the bag rows and leaves the plan's rows as they are, save one that waited for its item
-- (steps.bagsSuffice). A row whose item is still carried keeps its state, reading and terms; one whose
-- item is gone drops, unless a post of it is still open. Answers the number of bag rows.
local function syncLocalRows(self)
    syncDirty = false
    local holds = planHolds()
    local keep = steps.keptStacks(self)
    steps.keepUnread(self, keep or false)
    local groups, order, lockCount, links = bagGroups(self, keep)
    steps.heldStacks = lockCount
    steps.trimKept(self, groups)
    local hidden = steps.hiddenIndex(self)
    local plan, previous = {}, {}
    for _, row in ipairs(queue) do
        if isLocalUid(row.taskUid) then
            previous[row.taskUid] = row
        else
            plan[#plan + 1] = row
        end
    end
    -- Each plan row's share of the bags, in the plan's order, so that a plan row and the bag row of
    -- the same item never both claim the whole count.
    local left = {}
    for _, row in ipairs(plan) do
        row.lockHidden = steps.lockHides(self, row)
        steps.hideForLock(row)
        -- A plan row the item lock blocked waits again once no press of it would draw on a locked
        -- stack.
        if row.lockHidden == nil and row.state == "blocked" and row.reason == "player_locked"
            and not steps.heldStop(self, row) then
            setState(self, row, "deferred", "not_priced")
        end
        row.bagShare, row.bagTotal, row.houseKey, row.noValue, row.listingMax = nil, nil, nil, nil, nil
        local key, want = planWant(row)
        if key ~= nil then
            if left[key] == nil then left[key] = groups[key] and groups[key].total or 0 end
            -- For display.
            row.bagTotal = groups[key] and groups[key].total or nil
            row.noValue = groups[key] and groups[key].noValue
            row.listingMax = groups[key] and steps.listingMax(self, groups[key])
            -- The key the client named for the slot this row draws on, as the slot's own row uses.
            if groups[key] and not steps.versioned(row) then
                row.houseKey = groups[key].houseKey
            end
            local share = math.min(want, left[key])
            left[key] = left[key] - share
            row.bagShare = share
            if steps.bagsSuffice(self, row, keep, groups[key]) then setState(self, row, "deferred", "not_priced") end
        end
    end
    local modern = self:AHPostGeneration() == "modern"
    local locals = {}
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
            row.noValue, row.quality = group.noValue, group.quality
            -- The version the row names and hovers.
            row.link = type(group.link) == "string" and group.link or nil
            row.otherLinks = group.otherLinks
            row.bag, row.slot = group.bag, group.slot
            row.have, row.bagTotal, row.largest = free, group.total, group.largest
            row.listingMax = steps.listingMax(self, group)
            -- The plan may have come to hold more of the item since this row reserved, so the row's
            -- reservation shrinks to what is free.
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
            row.lot = links and row.commodity == false
                and steps.lotOf(self, group, links[group.itemId], free) or nil
            if fresh then steps.letGoPrice(self, row) end
            local terms, shown = localTerms[key], termsKeyOf(row)
            row.fixedCopper = terms and positiveInt(terms.unitCopper) or nil
            resolveLocalShape(self, row)
            local again = steps.figuresRefused(row) and termsKeyOf(row) ~= shown
            if fresh then
                if group.kind == "pet" then
                    setState(self, row, "blocked", "adapter_unsupported")
                    row.sentence = label("AH_POST_BLOCK_CAGED_PET",
                        "caged pets are not supported yet; post them by hand")
                elseif group.kind == "unresolved" then
                    setState(self, row, "blocked", "variant_unresolved")
                elseif group.kind == "unaddressable" then
                    -- The version is known, but no house here can be asked about it.
                    setState(self, row, "blocked", "adapter_unsupported")
                    row.sentence = steps.unaddressableText()
                else
                    setState(self, row, "deferred", "not_priced")
                end
            end
            if group.kind == nil then
                -- The refusal was about the bags, and the bags moved.
                if not fresh and row.state == "blocked" and (again or row.reason == "qty_short"
                    or row.reason == "item_absent"
                    or (row.reason == "player_locked" and row.lockHidden == nil)) then
                    setState(self, row, "deferred", "not_priced")
                end
                -- A typed count with none left to post ends its row, and bags that bring more of the
                -- item open it again.
                if row.state == "done" or listedInFull(row) then
                    row.snap = nil
                    setState(self, row, "deferred", "not_priced")
                end
                row.action = localAction(self, row, steps.rowQuote(self, row))
                    or shapeOnly(row)
                -- Reprices the standing reading, at its own age and with no new search, so that the
                -- bar always shows what the next press lists.
                if not fresh and row.snap ~= nil and (again or row.state == "ready"
                    or row.state == "skipped"
                    or (row.state == "deferred" and row.reason == "needs_price")
                    or steps.pricedAgain(self, row)) then
                    local aged = row.state == "armed_stale"
                    applySnapshot(self, row, row.snap)
                    if aged and row.state == "ready" then
                        setState(self, row, "armed_stale", "price_stale")
                    end
                elseif not fresh and row.action.fixed and (again or row.state == "ready")
                    and steps.typedAlone(self, row) then
                    steps.priceTyped(self, row)
                end
            end
            steps.hideForLock(row)
            locals[#locals + 1] = row
            rowsByUid[uid] = row
            if group.kind == nil then steps.takeKept(self, row) end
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
    -- visit's first derive ranks what came back from the auction house first
    -- (steps.markReturned), then by value, the rows a vendor pays more for after all others
    -- (steps.vendorSays), and a row new since then goes after every other (the new ones so
    -- ranked among themselves). A row that left gives its place up.
    local seats = nil
    if steps.retailOrForever(self) then
        steps.markReturned(self, locals)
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
        local back = a.returnedAt ~= nil
        if back ~= (b.returnedAt ~= nil) then return back end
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
    queue = steps.inOrder(out)
    return #locals
end

--- The player's own order for the list, from a click on one of its column heads (Retail and WoW
--- Forever): every row stands where `uids` names it until the next click or the visit's end, so
--- the page's picks and the run after a post walk what the player sees. No price, post or bag
--- event moves one. With no `uids` the rows stand as without a click. Answers whether it was taken.
function BBB:AHPostSeatRows(uids)
    local seats = steps.rowSeats
    if seats == nil or not steps.retailOrForever(self) then return false end
    if uids == nil then
        seats.order, syncDirty = nil, true
        return true
    end
    if type(uids) ~= "table" then return false end
    local order = {}
    for place, uid in ipairs(uids) do order[uid] = place end
    seats.order, seats.ordered, syncDirty = order, #uids, true
    return true
end

--- Whether an order of the player's own stands over the list.
function BBB:AHPostRowsSeated()
    local seats = steps.rowSeats
    return seats ~= nil and seats.visit == visitStartedAt and seats.order ~= nil
end

--- The rows are rebuilt at the next read.
function BBB:AHPostMarkDirty()
    syncDirty = true
    steps.boundMemo = nil
    -- Away from the house nothing reads the rows, and what a typed count keeps, or a typed price waits
    -- for, may leave the bags there.
    if not steps.visitOpen then
        steps.trimKept(self)
        steps.trimPrices(self)
    end
    return true
end

-- ── The items the player hid from the bags list (db.profile.auctionHidden) ──
-- A list of `identityKey` strings that the player wrote: never evicted, refused past its cap.
-- Entries this build cannot read are kept in place, and a table it cannot write back whole is never
-- written. Retail keys gear by its level, so an entry with no level covers every level.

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

-- The item id, suffix, level (nil for none) and crafted stats ("" for none) of an identity, or nil
-- where the text is not one.
function steps.hiddenParts(identity)
    if type(identity) ~= "string" or #identity > steps.HIDDEN_IDENTITY_BYTES then return nil end
    local id, version = identity:match("^(%d+):(.+)$")
    id = positiveInt(tonumber(id))
    if id == nil then return nil end
    local level, stats, suffix = version:match("^(%d+)([%d.]*)/(%-?%d+)$")
    if level == nil then suffix = version:match("^%-?%d+$") end
    suffix, level = tonumber(suffix), tonumber(level)
    if suffix == nil then return nil end
    if level == 0 then level = nil end
    return { id = id, suffix = suffix, level = level, stats = stats or "" }
end

-- Whether the stored entry covers the piece. One without crafted stats covers them all: a client before
-- Retail 12.2.0 named none, and nothing but Show again takes an item off the list.
function steps.hiddenSame(stored, piece)
    return stored.id == piece.id and stored.suffix == piece.suffix
        and (stored.stats == "" or stored.stats == piece.stats)
        and (stored.level == nil or piece.level == nil or stored.level == piece.level)
end

function steps.hiddenCap()
    local cap = BBB.StoredBound(BBB.AUCTION_HIDDEN_MAX, steps.HIDDEN_CEILING)
    return math.max(0, math.min(math.floor(cap), steps.HIDDEN_CEILING))
end

-- `raw` is every entry in order, `readable` those this build understands, `writable` false where
-- the table holds more than a plain list. nil and true where it cannot be read at all.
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

-- Empty off Retail and WoW Forever.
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

function steps.rowHidden(self, row)
    return isLocalUid(row.taskUid) and row.kind == nil
        and steps.hiddenIn(steps.hiddenIndex(self), row.identity)
end

-- Leaves at once, even during a build. A row with an open post stays until that post settles.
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

function steps.hiddenChanged(self)
    syncDirty = true
    if callable(self.PreferenceChanged) then
        pcall(self.PreferenceChanged, self, "auctioning.hidden")
    end
end

--- In the order hidden. `suffix` is 0 for the plain item, `level` nil where the entry states none.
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

function BBB:AHPostHiddenFull()
    local store = steps.hiddenStored(self)
    return store ~= nil and #store.readable >= steps.hiddenCap()
end

--- The hidden list read once for a walk of the bags: a test of (bag, slot, itemId, link), or nil
--- where nothing is hidden.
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

--- Answers true, or nil, the refusal word (`not_local`, `full`, `unreadable`) and its sentence.
--- Only a bag row the game has named can be hidden.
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

--- Removes every entry that names the item. Answers true (also when none does), or nil, the refusal
--- word and its sentence.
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
--- at exactly; `false` returns to the suggested price), `stackSize`, `numStacks` (0 keeps
--- single pieces back) and `durationCode`. Answers true, or nil, the refusal word and the sentence. A row with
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
    if terms.unitCopper ~= nil then nextTerms.givenBack = nil end
    if terms.unitCopper == false then
        nextTerms.unitCopper, nextTerms.pricePosted, nextTerms.priceVisit = nil, nil, nil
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
        nextTerms.unitCopper, nextTerms.pricePosted, nextTerms.priceVisit = copper, nil,
            visitStartedAt
        if steps.visitOpen then nextTerms.givenBack = { copper = copper, house = steps.pricedAt(self) } end
    end
    if terms.stackSize ~= nil then
        local size = positiveInt(terms.stackSize)
        if not size or size > (row.stackCap or 1) then
            return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
        end
        -- Typing all of a commodity means everything, however many are carried next time.
        nextTerms.everything = (row.commodity == true and size == (row.stackCap or 1)
            and steps.retailOrForever(self)) or nil
        nextTerms.stackSize = nextTerms.everything == nil and size or nil
    end
    if terms.numStacks ~= nil then
        local size = nextTerms.stackSize or row.stackSize or 1
        local cap = math.max(1, math.floor((row.have or 0) / size))
        local single = size == 1 and steps.multisells(self)
        local stacks = positiveInt(terms.numStacks) or (single and terms.numStacks == 0 and 0)
        if not stacks or stacks > cap then
            return nil, "invalid", DEFAULT_REFUSAL_TEXT.invalid()
        end
        -- Single items typed in full are all of them again, however many are carried next time; a
        -- smaller count, none included, keeps the others back (steps.trimKept).
        nextTerms.numStacks = not single and stacks or nil
        nextTerms.keptBack = single and stacks < cap and row.have - stacks or nil
        nextTerms.toGo = nextTerms.keptBack and stacks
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
    -- Other terms are another post, so a press that has ended holds them back no more.
    row.diff, row.armSpent = nil, nil
    row.action = localAction(self, row, steps.rowQuote(self, row)) or shapeOnly(row)
    -- One more typed on a row that was done opens it again (below), and none typed ends it.
    local again = row.state == "done" or steps.figuresRefused(row)
    if again or listedInFull(row) then setState(self, row, "deferred", "not_priced") end
    -- Prices the new terms from the standing reading, whose own age is kept.
    if row.snap ~= nil and (again or row.state == "ready" or row.state == "armed_stale"
        or row.state == "skipped"
        or (row.state == "deferred" and row.reason == "needs_price")
        or steps.pricedAgain(self, row)) then
        applySnapshot(self, row, row.snap)
    elseif steps.typedAlone(self, row) then
        -- Priced against no listing and with no search. Taking the price back returns the row to
        -- its earlier wait.
        if row.action.fixed then
            if row.state == "deferred" then
                row.typedFrom = row.typedFrom or { reason = row.reason, suggest = row.suggest }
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
        -- Now it has a price to work with, so it waits for the focus's reading.
        setState(self, row, "deferred", "not_priced")
    end
    -- A done or refused row took no focus when it was picked, so it takes it now.
    if again and row.state ~= "done" and steps.visitOpen then self:AHPostFocus(taskUid) end
    return true
end

-- Whether a typed price alone can price this bag row, which has no reading of its own. Rows held
-- back by the bags or a reservation keep waiting. Retail and WoW Forever only.
steps.TYPED_WAITS = { not_priced = true, needs_price = true, scan_running = true,
    budget_spent = true, price_stale = true }

function steps.typedAlone(self, row)
    if row.snap ~= nil or not self:AHPostRetailOrForever() then return false end
    if row.state == "deferred" then return steps.TYPED_WAITS[row.reason] == true end
    return row.state == "ready" or row.state == "armed_stale"
end

-- No reading is kept on the row, so there is no listing to undercut or to warn about.
function steps.priceTyped(self, row)
    applySnapshot(self, row, { state = "empty", scope = "empty", at = frameClock(),
        on = steps.kitClock() })
end

local function priceRow(self, row, ok, result, reason)
    -- On Retail and WoW Forever a re-read that read nothing, or a bag row's that was cut short,
    -- leaves the row's state, reading and age as they were.
    local current = self:AHPostRetailOrForever()
    local bagRow = isLocalUid(row.taskUid)
    if current and steps.standing(row) and (steps.readNothing(self, ok, reason)
        or (ok == true and bagRow and select(2, lowestOf(result)) == "partial")) then
        row.pricing = nil
        return
    end
    -- The latched difference compares two figures this reading replaces. The next press checks
    -- everything again and latches what still stands.
    row.diff = nil
    row.pricing = nil
    row.crossed = nil
    -- The figure a press over the quoted price agreed to, compared with this reading below.
    local recheck = row.recheck
    row.recheck = nil
    local state = self:AHPostSnapshotVerdict(ok, result, reason)
    -- Every listing being the player's own is a market with nobody else in it.
    if not ok and reason == "own_auction_only" then state = "empty" end
    -- A search that cannot run right now leaves the row waiting; the client did not refuse the
    -- item.
    if not ok and reason == "throttled" then
        -- Lets the surface say "throttling" for this row.
        row.throttled = true
        return setState(self, row, "deferred", "not_priced")
    end
    -- The search gave way or was called off: nothing was read and nothing refused.
    if not ok and (reason == "cancelled" or steps.gaveWay(self, reason)) then
        return setState(self, row, "deferred", "not_priced")
    end
    -- The item's page allowance was spent before anything was read, which is not an empty market.
    if not ok and reason == "item_pages_spent" then
        setState(self, row, "deferred", "budget_spent")
        receipt(self, "task_blocked", row.taskUid, { reasonCode = "throttled" })
        return
    end
    if state == "unavailable" then
        -- A bag row asks for a price instead. On the modern house the usual cause is an item nobody
        -- sells: its empty answer is refused until this install has proven its query shape.
        if isLocalUid(row.taskUid) then
            row.snap = { state = "unavailable", reason = reason, at = frameClock() }
            return applySnapshot(self, row, row.snap, true)
        end
        -- An answer that never came is no refusal.
        if reason == "timeout" and self:AHPostRetailOrForever() then
            return setState(self, row, "deferred", "not_priced")
        end
        setState(self, row, "blocked", "client_refused")
        -- The search's own sentence where it has one, because "the game refused this post" would
        -- name a post nobody made.
        local said = callable(self.AHSearchRefusalText) and self:AHSearchRefusalText(reason)
            or nil
        if type(said) == "string" then row.sentence = said end
        -- For a surface that words the way past it.
        row.searchReason = type(reason) == "string" and reason or nil
        -- This task no longer holds units in the bags, so the bag rows change.
        if row.searchReason == "item_key_ambiguous" then syncDirty = true end
        return
    end

    local snap = steps.snapOf(self, state, result)
    -- A read cut short waits to be read again when picked; blocking it would leave it dead for the
    -- visit.
    if current and bagRow and ok == true and snap.scope == "partial" then
        return setState(self, row, "deferred", "not_priced")
    end
    -- The reading, kept: a local row whose terms the player edits re-prices from it
    -- with no second search, and at the age it was read (applySnapshot).
    row.snap = snap
    if not steps.keepReading(self, row, snap,
        (ok == true and type(result) == "table" and result.soldOut == true)
            or (ok ~= true and reason == "own_auction_only")) then
        steps.retireReadings(self, row.itemId, tostring(row.variant or 0):match("%d+$"))
    end
    applySnapshot(self, row, snap, true)
    -- A live price other than the figure that press agreed to needs a press of its own.
    local live = row.state == "ready" and row.live or nil
    if recheck ~= nil and live ~= nil and live.unitCopper ~= recheck then
        stopWithDiff(self, row, "price_moved", recheck, live.unitCopper)
    end
    -- The same answer is the Undercuts check's reading of that version too (AHCancel.lua).
    if current and callable(self.AHCancelTakeAnswer) then
        pcall(self.AHCancelTakeAnswer, self, { itemId = row.itemId, houseKey = row.houseKey,
            suffixId = row.houseKey == nil and row.variant or nil }, ok, result, reason)
    end
end

-- The price levels a bait is judged over, or nil where BaitListing.lua did not load or the reading
-- is not a whole market.
function steps.ladderOf(state, scope, result)
    if state == "empty" or scope ~= "market" or not callable(BBB.BaitLevelsOfSearchResult) then
        return nil
    end
    local ok, levels = pcall(BBB.BaitLevelsOfSearchResult, BBB, result)
    return ok and type(levels) == "table" and levels or nil
end

-- Sets the lowest a reading is priced against: the first price past a bait, else the cheapest
-- listing. Judged each time, under the setting then in force. `snap.bait` says what was passed.
function steps.passBait(snap)
    if type(snap.ladder) ~= "table" then return end
    local head, bait, own = snap.head, nil, nil
    if positiveInt(head) and callable(BBB.BaitOfLevels) then
        local ok, verdict = pcall(BBB.BaitOfLevels, BBB, snap.ladder)
        if ok and type(verdict) == "table" and positiveInt(verdict.wallCopper)
            and verdict.wallCopper > head then
            bait = verdict
        elseif callable(BBB.BaitSoleOfLevels) then
            -- Past the bait only the player sells near their price: the row matches that listing
            -- and never undercuts it.
            local okSole, sole = pcall(BBB.BaitSoleOfLevels, BBB, snap.ladder)
            if okSole and type(sole) == "table" and positiveInt(sole.ownCopper)
                and sole.ownCopper > head then
                bait, own = sole, sole.ownCopper
            end
        end
    end
    snap.lowest, snap.bait = own or (bait and bait.wallCopper) or head, bait
    -- `own` means that the lowest is the player's own listing; `past` is the first price of another
    -- seller beyond the bait, false for none.
    snap.own, snap.past = own ~= nil or nil, nil
    if own ~= nil then snap.past = positiveInt(bait.nextCopper) or false end
    snap.baitSetting = steps.baitSetting()
    -- The tier past the bait has an unread owner, who may be the player, and an undercut never
    -- rests on such a tier.
    snap.readScope = snap.readScope or snap.scope
    snap.scope = (bait and bait.wallUnread) and "owner_unknown" or snap.readScope
end

-- The percent, or false where the rule is off or absent.
function steps.baitSetting()
    if not callable(BBB.BaitPercent) then return false end
    local ok, percent = pcall(BBB.BaitPercent, BBB)
    return ok and percent or false
end

function steps.baitNote(snap)
    local bait = type(snap) == "table" and snap.bait or nil
    if type(bait) ~= "table" then return nil end
    return { units = bait.units, farUnits = bait.farUnits, percent = bait.percent,
        lowCopper = bait.lowCopper }
end

-- A price the player typed is priced against no listing, so that a cheaper one never moves it. The
-- reading's own lowest stays on the row for the bar's warning.
local function snapshotPrice(self, row, snap)
    local state, lowest, scope, own = snap.state, snap.lowest, snap.scope, snap.own
    if row.action and row.action.fixed then
        state, lowest, scope, own = "empty", nil, "empty", nil
    end
    return self:AHPostPrice(row.action, { state = state, lowest = lowest, scope = scope,
        own = own })
end

local function unreadText()
    return label("AUC_NEEDS_PRICE_UNREAD",
        "No listings could be read for this item yet. Type the price you want.")
end

-- What decided a live figure: `fixed` is the player's price, `lowest` the cheapest listing less the
-- undercut, `ceiling` and `floor` a max or min price that changed it, `normal` nobody else selling.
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

-- `fromSearch` marks a new observation. Repricing a kept reading emits no receipt and keeps its
-- time.
applySnapshot = function(self, row, snap, fromSearch)
    if type(snap) ~= "table" then return end
    steps.passBait(snap)
    local lowest, scope = snap.lowest, snap.scope
    if isLocalUid(row.taskUid) then
        -- A bag row's limits come from the held prices, never from the lowest listing it undercuts.
        -- The reference is kept, so that a later read reprices the row once it has moved.
        row.refKey = referenceKeyOf(self, row)
        local action = localAction(self, row, steps.rowQuote(self, row))
        local unread = snap.state == "unavailable"
        if not action or (unread and not action.fixed) then
            row.action = action or shapeOnly(row)
            local worth, seen = nil, nil
            if not action then worth, seen = steps.unpricedVendor(self, row, snap) end
            if worth then
                -- A vendor pays more than the figure on offer would bring, so the row says so and
                -- offers nothing.
                setState(self, row, "skipped", BBB.AH_SKIP_REASON_BELOW_MIN)
                row.skipFigures = worth
                return
            end
            setState(self, row, "deferred", "needs_price")
            if unread then
                row.sentence = unreadText()
                -- Tells a failed reading apart from having nothing to price by, which surfaces word
                -- differently.
                row.unread = true
                if not action then row.suggest = steps.lastSeenOffer(self, row) end
            else
                -- Nothing to measure a price against: the figure is only offered, and the row posts
                -- what the player takes or types.
                row.suggest = seen or suggestionFor(self, row, snap) or steps.lastSeenOffer(self, row)
            end
            return
        end
        row.action = action
    end
    local his = isLocalUid(row.taskUid) and steps.stillVendors(self, row, snap) or nil
    if his then
        setState(self, row, "skipped", BBB.AH_SKIP_REASON_BELOW_MIN)
        row.skipFigures = { lowestCopper = positiveInt(snap.bait and snap.head or lowest),
            minCopper = row.action.minUnitCopper, vendorCopper = his,
            moreCopper = steps.littleMore(self, row, his, lowest), at = snap.at }
        return
    end
    local price, priceReason = snapshotPrice(self, row, snap)
    if not price then
        if priceReason == "needs_price" then
            -- The undercut figure is over a max price that asks, so it is only offered.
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
            -- Kept so that the row's line can say what the undercut figure fell under, and that a
            -- typed price would still post. Where whole-silver rounding put the min price over the
            -- max price, the max is kept too.
            local action = row.action
            if isLocalUid(row.taskUid) and type(action) == "table"
                and positiveInt(action.minUnitCopper) then
                local max = action.maxUnitCopper
                local over = type(max) == "number" and max < action.minUnitCopper
                if positiveInt(lowest) or over then
                    -- The cheapest listing as read, which is the bait itself where one was passed.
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

    -- What the next press lists: one stack on the item paths, the whole quantity for a commodity.
    -- In a `pcall`, because this can run inside a search answer's callback.
    local statusOk, status
    local known = nil
    if isLocalUid(row.taskUid) then known = commodityVerdicts[row.identity] end
    if known ~= nil then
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
        -- The same instant on the clock a press is checked by.
        readOn = snap.on,
        unitCopper = price,
        quantity = quantity,
        totalCopper = price * quantity,
        -- See `liveBasis`.
        basis = liveBasis(row.action, snap.own and steps.ownMatch(self, lowest) or lowest, price,
            snap.own),
        -- The lowest is the player's own listing, matched and never undercut.
        own = snap.own,
        -- As the player set it, without what whole-silver rounding also took off.
        undercutCopper = snap.own and 0 or tonumber(row.action.undercutCopper) or 0,
        -- What the row's limits were measured off: `market`, `buyout`, `scan` or `last`.
        reference = row.action.basis,
        -- A listing under the player's typed price: the bar warns and changes nothing.
        cheaperCopper = (row.action.fixed and positiveInt(snap.head or lowest) ~= nil
            and (snap.head or lowest) < price) and (snap.head or lowest) or nil,
        -- Set where the reading passed a bait.
        bait = steps.baitNote(snap),
    }
    row.pricedAt = snap.at
    setState(self, row, "ready", nil)
end

-- Asks the shared rule first: a sweep can start during a build, and another lane can spend the last
-- of the visit's searches.
local function searchRow(self, row, band, done)
    local allowed, why = self:WorkflowSearchAllowed()
    if not allowed then
        -- A re-read refused while the row has a reading keeps that reading, whatever its age.
        if self:AHPostRetailOrForever() and steps.standing(row) then
            if done then done(false, why or "throttled") end
            return false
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
    row.pricing = true
    row.throttled = nil
    -- On Retail and WoW Forever a newer search of the same row owns the row, its reading and
    -- `pricing`.
    row.searchSeq = (row.searchSeq or 0) + 1
    local seq, visit = row.searchSeq, visitStartedAt
    local started = self:AHSearch({
        itemId = row.itemId,
        -- Without the version, a legacy query for the base name matches no suffixed listing, reads
        -- as an empty house and prices the item beside cheaper listings of its own suffix. A bag
        -- row the modern house keys carries that key instead.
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
            -- A search that gave way reports that it did not run, so that nothing chained behind it
            -- goes out in its place. Its time measures no round trip.
            local gaveWay = not searchOk and steps.gaveWay(self, searchReason)
            if startedAt and frameClock() and not gaveWay then
                self:AHPostObserveRoundTrip(frameClock() - startedAt)
            end
            -- So does one the house closed on: a walk cut short answers with the pages it had read, and none of
            -- it is a reading of the house open next.
            local superseded = row.searchSeq ~= seq and self:AHPostRetailOrForever()
                or not steps.visitOpen or visitStartedAt ~= visit
            if not superseded then priceRow(self, row, searchOk, result, searchReason) end
            if self:AHPostRetailOrForever() then steps.repaintSoon(self) end
            if done then
                if gaveWay then done(false, searchReason, superseded) else done(true, nil) end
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

-- A search that times out or is cancelled fires no client event that a surface repaints on.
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

-- A task row whose stock left the bags since the build began gives its reservation back and costs
-- no search.
function steps.leftBags(self, row)
    if not buildRun.bagsMoved or isLocalUid(row.taskUid) or not steps.retailOrForever(self) then
        return false
    end
    releaseRow(row)
    return not rowGates(self, row)
end

-- A row whose reservation was given back passes its gates again before it costs a search.
function steps.unheld(self, row)
    if row.reservedUnits ~= nil or not steps.retailOrForever(self) then return false end
    return not rowGates(self, row)
end

-- A row the build did not reach keeps a reading it already has.
function steps.unreached(self, row, state, reason)
    if steps.retailOrForever(self) and steps.standing(row) then return end
    setState(self, row, state, reason)
end

buildNext = function(self)
    if not buildRun or not buildRun.running then return end
    if steps.retailOrForever(self) then ensureSynced(self) end
    local row = buildRun.rows[buildRun.index]
    -- Skips rows hidden, locked or gone from the bags since the build began.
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
    -- Before this build's own ceiling: with the visit's allowance spent that ceiling is zero, and
    -- the rows would say "not priced yet" instead of the real reason.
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
        -- The rest are priced when they take focus.
        for index = buildRun.index, #buildRun.rows do
            steps.unreached(self, buildRun.rows[index], "deferred", "not_priced")
        end
        buildRun.running = false
        buildRun.reason = "bounded"
        return
    end
    buildRun.index = buildRun.index + 1
    buildRun.searched = buildRun.searched + 1
    -- P0b, not P1: the player started this run, and the refresh floor of P1 would price only one
    -- row every three seconds.
    searchRow(self, row, "P0b", function(ran, _, superseded)
        if not ran then
            -- Refused, or it gave way. The remaining rows inherit the state and nothing retries,
            -- because going on would take the slot back from the player's newer search, or search in a
            -- fight.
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
-- A task's running total of listed units, per revision. It is saved because the server keeps the
-- highest progress it is told: a total restarted by a /reload would offer the task again. The
-- plan's own `progress.qty` carries over revisions, so it is only the floor of what a result
-- reports.

local function tallyKey(taskUid, revision)
    return tostring(taskUid) .. "@" .. tostring(revision)
end

-- The saved totals, or the session's where the store cannot be read. Only `create` makes the table,
-- so a player who never posts a task carries none.
local function tallyRows(self, create)
    local store = actionStore(self)
    if store == nil then return listedTally end
    if type(store.listed) ~= "table" then
        if not create then return nil end
        store.listed = {}
    end
    return store.listed
end

-- This device's saved total, never the plan's figure.
local function listedSoFar(self, taskUid, revision)
    local rows = tallyRows(self, false)
    local held = rows and rows[tallyKey(taskUid, revision)] or nil
    return type(held) == "table" and tonumber(held.qty) or 0
end

--- The same for a surface away from the auction house, where a task's row is only a preview.
function BBB:AHPostTaskListed(taskUid, revision)
    return listedSoFar(self, taskUid, revision)
end

-- The plan's figure, the floor of what a result reports and never of what a row offers.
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

-- Drops the oldest totals past the cap, but never `keep` or a task the plan still carries: without
-- its total a finished task would be offered again. Where the plan cannot be read nothing is
-- dropped.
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

-- Names a refused row's item from the task's identity, which carries no money and always answers.
-- Display only: `row.itemId` sizes bags and searches, so it stays unset.
local function displayIdentity(self, row, taskUid)
    if not callable(self.WorkflowTaskIdentity) then return end
    local ok, identity = pcall(self.WorkflowTaskIdentity, self, taskUid)
    if not ok or type(identity) ~= "table" then return end
    local itemId = parseItemKey(identity.itemKey)
    if itemId ~= nil then row.displayItemId = itemId end
    if row.qty == nil then row.qty = positiveInt(tonumber(identity.qty)) end
end

-- Whether the row still shows the task the plan now holds. A plan delivered again can change the
-- content under the same revision, so the content is compared too.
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
                -- Refused because the house is neutral: the task is still this character's, so it
                -- is listed, blocked, and says so.
                row.neutralHouse = (not block and cause == "neutral_house") or nil
                local elsewhere = not block and not row.neutralHouse
                    and (blocked == "wrong_realm" or blocked == "wrong_character")
                if lazy and not block and blocked == "house_closed" then
                    complete = false
                    if kept ~= nil and kept.preview and kept.taskRevision == task.revision then
                        row = kept
                    else
                        -- Away from the house a task is shown as a preview, with no price and no
                        -- press. It holds the units not yet listed, in `listedPrior` and never in
                        -- `posted`, which would read a part-listed task as done. The next read with
                        -- the house open replaces it.
                        row.preview = true
                        displayIdentity(self, row, task.taskUid)
                        row.listedPrior = listedSoFar(self, task.taskUid, task.revision)
                        setState(self, row, "blocked", "house_closed")
                    end
                elseif lazy and elsewhere then
                    -- Another realm's or character's task is left out between builds; a build lists
                    -- it, blocked.
                    row = nil
                elseif not block then
                    -- Still named, so that the player can tell which task waits.
                    displayIdentity(self, row, task.taskUid)
                    row.listedPrior = listedSoFar(self, task.taskUid, task.revision)
                    setState(self, row, "blocked", blocked or "validation_failed")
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
                        -- Listed in an earlier visit or before a reload, so the row offers only the
                        -- rest.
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

-- Brings the queue up to date before a read answers from it. A running build owns the plan's rows
-- until it settles.
ensureSynced = function(self)
    if buildRun ~= nil and buildRun.running then
        -- A build runs on past the player's pick, so the bag rows still follow bag events under it.
        if syncDirty and steps.retailOrForever(self) then
            syncLocalRows(self)
            buildRun.bagsMoved = true
        end
        return false
    end
    local sequence, device = currentPlan(self)
    if minted.sequence == false or sequence ~= minted.sequence or device ~= minted.device then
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
                -- The new row takes over what the old one listed and the cap its posts hold.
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
        queue = steps.inOrder(out)
        minted.sequence, minted.device = complete and sequence or false, device
        -- Only when the plan's rows changed, because with the house shut this runs on every read
        -- and a bag walk each time is too much.
        if changed then syncDirty = true end
    end
    if syncDirty then syncLocalRows(self) end
    return true
end

-- Builds the queue afresh: plan rows first, so that a task's stock is reserved before the bag rows
-- claim it. The player's own terms survive. Prices up to `AH_QUEUE_BUILD_MAX_ITEMS` rows. Answers
-- whether a build started, and the refusal word where none did.
function BBB:AHPostQueueBuild()
    -- Keeps this visit's readings that are still fresh, so that a second press reaches the rows the
    -- first could not. A reading that leaves its row unpostable is read again, after the rows with
    -- none.
    local standing = nil
    if steps.retailOrForever(self) then
        standing = {}
        for _, row in ipairs(queue) do
            if steps.readingStands(self, row) or (row.snap == nil and steps.standing(row)) then
                standing[row.taskUid] = steps.heldPrice(row)
            end
        end
    end
    -- What each task listed this visit carries over at the same revision only. The cap its posts
    -- hold carries over at any revision, because those listings are on the house all the same.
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
    minted.sequence, minted.device = currentPlan(self)
    syncLocalRows(self)
    if #queue == 0 then return false, "no_tasks" end

    -- The pre-search gates, in one pass and in the queue's order but for the plan's rows, which
    -- go first wherever the player's order stands them (BBB:AHPostSeatRows): a task's stock is
    -- reserved ahead of the bags' extra.
    local turns = {}
    for _, planned in ipairs({ true, false }) do
        for _, row in ipairs(queue) do
            if isLocalUid(row.taskUid) ~= planned then turns[#turns + 1] = row end
        end
    end
    local searchable, rereads, awaiting, kept = {}, {}, false, 0
    for _, row in ipairs(turns) do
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

    -- Rows with no usable quote first, so that a build that reaches its ceiling leaves unsearched
    -- only rows that already show a figure.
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
        -- Every row that could post waits for this visit's owned read. The idle build is kept, so
        -- that the read's arrival can resume it.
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

-- The gates a row passes before it costs a search. Answers whether the row is searchable.
rowGates = function(self, row)
    local action = row.action
    if not action then return false end
    if listedInFull(row) then
        setState(self, row, "done", "task_listed")
        return false
    end
    -- Every caged pet is auctioned as one item id, so species would be mixed up in the search, on
    -- screen and when the post is matched.
    if row.itemId == PET_CAGE_ITEM_ID or action.itemKey.battlePetSpeciesID ~= nil then
        setState(self, row, "blocked", "adapter_unsupported")
        row.sentence = label("AH_POST_BLOCK_CAGED_PET",
            "caged pets are not supported yet; post them by hand")
        return false
    end

    -- The legacy search needs a name, and an uncached item has none yet.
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
        -- A task with only an item id cannot reserve a piece the house keys by version.
        if anchorReason == "adapter_unsupported" and not isLocalUid(row.taskUid)
            and not steps.versioned(row) and steps.retailGear(row.itemId) then
            row.searchReason = "item_key_ambiguous"
            syncDirty = true
        end
        return false
    end
    if steps.heldStop(self, row, anchor) or steps.lockHides(self, row) then
        setState(self, row, "blocked", "player_locked")
        row.sentence = steps.otherStackText()
        return false
    end

    -- A bag row offers only what the plan's rows do not hold.
    if isLocalUid(row.taskUid) then
        -- A duration this client cannot resolve could never post, so it is not worth a search.
        if not self:AHPostDuration(action.durationCode) then
            setState(self, row, "blocked", "client_refused")
            return false
        end
        local holds = planHolds()[row.identity] or 0
        local have = steps.keptFree(self, row, anchor.total, holds, anchor.largest)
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
    -- Less what the operation keeps back and what has to stay in the bags (BBB:NeededStacks).
    row.have = postableUnits(row, anchor.total)
    local routeFree = steps.keptFree(self, row, anchor.total, 0, anchor.largest)
    local routeKept = routeFree < row.have
    if routeKept then row.have = routeFree > 0 and routeFree or 0 end
    -- Only what the task still owes, which is also all a press lists.
    local wanted = leftQuantity(row)
    -- The legacy house stages a post from one bag slot. Kept on the row so that the bar says the
    -- same.
    row.stackLimit = legacyStackLimit(self, row.itemId, anchor)
    local stack, stacks = itemPressShape(action.stackSize, action.numStacks, wanted,
        row.stackLimit)

    -- The owned read covers this character only, so it can lower the account's cap but never prove
    -- room. With no read this visit the row waits for one.
    if action.postCapQty ~= nil then
        local remaining = capLeft(self, row, action.postCapQty)
        if remaining == nil then
            awaitOwnedRead(self, row)
            return false
        end
        row.capRemaining = remaining
        -- Measured against one press: a stack, every stack under multisell, or all of a commodity.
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

    -- Short only because another row reserved the stock, a row waits instead of failing for a
    -- shortfall the player did not cause.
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

function BBB:AHPostQueueState()
    ensureSynced(self)
    local counts = { ready = 0, deferred = 0, blocked = 0 }
    local pricing, throttled = 0, 0
    -- Throttled only while the gate is shut. A flag that outlived it would make every other query
    -- look like this tab throttling.
    local gateShut = callable(self.AHGateWaiting) and self:AHGateWaiting() == true
    -- Once no sweep runs, a row deferred for one simply waits to be priced.
    local swept = nil
    if buildRun ~= nil and buildRun.reason == "scan_running" then
        swept = not sweepRunning(self)
        if swept then buildRun.reason = nil end
    end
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
            -- A row the build has not reached has no state, and `counts[nil]` raises.
            local state = row.state or "unqueued"
            counts[state] = (counts[state] or 0) + 1
        end
    end
    return {
        rows = shown,
        ready = counts.ready,
        deferred = counts.deferred,
        blocked = counts.blocked,
        pricing = pricing,
        throttled = throttled,
        building = buildRun ~= nil and buildRun.running == true,
        reason = buildRun and buildRun.reason or nil,
        searched = buildRun and buildRun.searched or 0,
        ceiling = buildRun and buildRun.ceiling or 0,
        -- How many rows this run will search, so that the words say "1 of 6" and never "1 of 40".
        toSearch = buildRun and math.min(buildRun.ceiling or 0, #(buildRun.rows or {})) or 0,
        focusUid = focusedUid,
        -- A surface may hear the house open before this lane does.
        visit = steps.visitOpen == true,
        postCalls = postCalls,
        foreignRefusals = foreignRefusals,
        observing = attempt ~= nil and not attempt.done,
    }
end

--- What the item lock keeps off the lists: `stacks`, the carried stacks it hides, and `items`, the
--- goods whose free stacks are hidden too because of a locked one beside them.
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

-- Gives a row the focus, prices it if it needs it, and searches the next one ahead. It never arms a
-- button. Answers whether the focus moved, and the refusal word where it did not.
function BBB:AHPostFocus(taskUid, opts)
    ensureSynced(self)
    local row = rowsByUid[taskUid]
    if not row then return false, "validation_failed" end
    if steps.lockedOut(row) then return false, "player_locked" end
    row.armSpent = nil
    steps.asked = taskUid
    -- A row that will not post takes no focus, because the focus means work in progress.
    if row.state == "blocked" or row.state == "skipped" or row.state == "done" then
        if row.state == "skipped" and type(opts) == "table" and opts.picked == true then
            steps.readSkipped(self, row)
        end
        return false, row.reason
    end
    focusedUid = taskUid
    -- The house is shut and the list is a preview, so there is nothing to search.
    if type(opts) == "table" and opts.price == false then return true, nil end
    -- The search already out prices the row; another would only take its slot.
    local current = self:AHPostRetailOrForever()
    -- Measured again for the pick, so that the press stops only on a fall the bar has not shown.
    if current and row.capRemaining ~= nil and row.diff == nil then
        row.capRemaining = capLeft(self, row, row.action.postCapQty) or row.capRemaining
    end
    if row.pricing and current then return true, nil end
    -- A row no build has gated holds no stock yet.
    if row.action and row.reservedUnits == nil and row.state ~= "ready"
        and row.state ~= "armed_stale" then
        if not rowGates(self, row) then return false, row.reason end
    end
    -- `reread` searches whatever the reading's age: a Refresh, or the next stack of an item just
    -- posted, whose own listing the reading predates.
    local reread = current and type(opts) == "table" and opts.reread == true
    local needsPrice = reread or row.state ~= "ready" or not rowFresh(self, row)
    if needsPrice then
        -- Nothing is searched ahead after a search that lost its slot, or it would take the slot
        -- back.
        searchRow(self, row, "P0", function(ran)
            if ran and BBB.AH_POST_PREWARM_ENABLED then prewarmNext(BBB) end
        end)
        return true, nil
    end
    if BBB.AH_POST_PREWARM_ENABLED then prewarmNext(self) end
    return true, nil
end

-- A bag row with no reading of its own, or one the cancel scan has just read again (`untaken`), is
-- priced from the reading kept of its item where that still stands (steps.keptSnap), through the
-- gates a search would have taken it through first. It holds no stock for that, which nobody has
-- asked it to post: a task list's row still to be gated has first claim. Retail and WoW Forever, at
-- an open house.
function steps.takeKept(self, row)
    local again = row.untaken
    row.untaken = nil
    if not steps.visitOpen or not steps.retailOrForever(self) or row.pricing
        or (row.snap ~= nil and not (again and steps.standing(row))) then
        return false
    end
    if row.snap == nil and (row.state ~= "deferred" or steps.QUOTE_WAITS[row.reason] ~= true) then return false end
    local snap = steps.keptSnap(self, row)
    if snap == nil or (row.snap ~= nil and row.snap.on == snap.on) then return false end
    if row.reservedUnits == nil then
        if not rowGates(self, row) then
            if row.state == "deferred" then setState(self, row, "deferred", "not_priced") end
            return false
        end
        releaseRow(row)
    end
    row.snap, row.crossed, row.diff, row.recheck = snap, nil, nil, nil
    applySnapshot(self, row, snap)
    return true
end

-- Picking a skipped row reads it again once its reading is older than the kit's bound. No Post
-- button stands over such a row, so the read takes no click from the player. The focus follows only
-- if the row became postable and no other was asked for since.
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
        -- A skipped row holds no stock.
        if row.action and row.reservedUnits == nil and not rowGates(self, row) then return end
        focusedUid = row.taskUid
    end)
end

-- Searches the next row while the player reads this one. Not on Retail or WoW Forever, where every
-- message the addon sends shuts the game's gate under the Post press on offer.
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

-- The owned-list events are missing on purpose: this frame would hear them before the stored read
-- is refreshed, so `BBB:OnAHPostOwnedRefreshed` is called instead. Whether
-- `AUCTION_HOUSE_AUCTION_CREATED` also fires for each auction of a multisell is unknown, so both
-- are counted and the larger is used.
local OBSERVE_EVENTS = {
    "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_ERROR",
    "AUCTION_HOUSE_POST_WARNING", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN",
    "AUCTION_MULTISELL_START", "AUCTION_MULTISELL_UPDATE", "AUCTION_MULTISELL_FAILURE",
    "AUCTION_HOUSE_SHOW_ERROR", "ITEM_PURCHASED", "COMMODITY_PURCHASED",
}

-- How many of the player's own listings match one listing of the attempt exactly, and whether the
-- read may lack some: it is short of rows, or this visit's has not come yet. The stored buyout is the
-- stack total. A modern item post of several is listed as that many single auctions.
local function matchingOwned(self, row)
    local snapshot = steps.ownedRead(self)
    if snapshot == nil then return nil, true end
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
    return matches, snapshot.truncated or snapshot.incomplete or not snapshot.current
end

-- How many auctions of this listing were posted this visit and are not in the stored read yet. The
-- next post's baseline must include them, or they would be counted as its own.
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

-- The auction a created event named, at most one per auction the post lists.
function steps.noteCreatedId(row, auctionID)
    if type(auctionID) ~= "number" then return end
    -- The owned-list asker hears the same event, maybe after this frame.
    steps.claimedId = auctionID
    local ids = row.auctionIds
    if type(ids) ~= "table" then
        ids = { n = 0 }
        row.auctionIds = ids
    end
    if ids[auctionID] or ids.n >= (tonumber(row.listings) or 1) then return end
    ids[auctionID] = true
    ids.n = ids.n + 1
    -- Told to My auctions and the sale record at once, because the list is read again only after
    -- the run. The version is the suffix alone, without a key's level.
    if callable(BBB.OwnAuctionCreated) then
        local suffix = tonumber((tostring(row.variant):match("(%d+)$")))
        pcall(BBB.OwnAuctionCreated, BBB, auctionID, { itemId = row.itemId, suffix = suffix,
            name = row.itemName, count = row.listingQty or row.quantity,
            unitCopper = row.unitCopper, duration = row.durationCode })
    end
end

-- The client's owned list could not say yet what these auctions were. Once a stored read names one
-- as another item or quantity, it is no longer counted.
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

-- How many of a run's auctions the stored read shows: by the ids its events named, else by count
-- over the press's baseline, which can include the player's other listings at that price. nil with
-- no read.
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

-- Bounds the walk of the owned list inside an event handler.
local CREATED_LOOKUP_MAX = 2000

-- A created event carries only an id. Any mismatch in the owned list rules it out; only item,
-- quantity and price together prove it is the attempt's own (the second answer).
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
            -- The live list quotes one unit, even for a commodity; only the stored snapshot holds
            -- stack totals.
            local unit = tonumber(info.buyoutAmount)
            if unit ~= nil and unit ~= row.unitCopper then return true end
            return false, id == row.itemId and quantity ~= nil and unit ~= nil
        end
    end
    return false
end

-- The press of several whose own an auction announced with no press open is: the one that ended
-- (settleAttempt) within the last second with fewer auctions named than it listed, since the game may
-- count the last of a run before it names it. Nil where the list names it as something else.
steps.LATE_NAME_SECONDS = 1
function steps.justEnded(auctionID)
    local run, now = steps.lastRun, frameClock()
    if run == nil or now == nil or now - run.at > steps.LATE_NAME_SECONDS then return nil end
    local ids = run.post.auctionIds
    if (ids and ids.n or 0) >= run.post.believed or createdIsAnother(auctionID, run.post) then return nil end
    return run.post
end

-- nil where the list cannot be read. False can also mean that the list, which moves only on a
-- query's answer, has not taken the auction yet.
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

-- Whether a refusal event names a call that is plainly not one of ours. An empty name or
-- `UNKNOWN()` does not.
function steps.namesAnother(fn)
    if type(fn) ~= "string" then return false end
    local text = fn:match("^%s*(.-)%s*$")
    if text == "" or text:upper() == "UNKNOWN()" then return false end
    return not text:find("Post", 1, true)
end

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

-- An auction no post of ours waits on, such as one from the game's Sell tab. Until a read lists it,
-- capped rows of its item wait instead of measuring the cap on an old count. Where the item cannot
-- be named, every capped row waits.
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

-- ── Created events the owned list cannot name yet ──
-- A late answer after an error closed the post as failed. It is held until a stored read names the
-- auction, and noted as someone else's if the watch ends first.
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

-- The auction ids the owned-list asker still expects to see, or nil where it cannot say.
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

--- A post confirmed by the game before the next owned read. Display only: a cancel needs
--- the actual listing, including bids and the quantity still up.
function BBB:AHPostConfirmedListings(snapshot)
    if #unshownPosts == 0 then return nil end
    local state = self:OwnedAuctionsState()
    if not state.houseOpen or not state.asking or next(state.created) == nil then return nil end
    local shown, out = steps.listedIds(snapshot), {}
    for _, post in ipairs(unshownPosts) do
        if post.outcome == "confirmed" then
            for id in pairs(post.auctionIds or {}) do
                if state.created[id] and not shown[id] then
                    shown[id] = true
                    out[#out + 1] = { auctionId = id, itemId = post.itemId,
                        count = post.listingQty, unitCopper = post.unitCopper, link = post.link }
                end
            end
        end
    end
    if #out > 0 then return out end
end

-- Lets an announced auction go once a read lists it or nobody expects it any more. A read answered
-- before the server's list held the auction proves nothing either way.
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

-- Whether a post of ours counts this auction.
function steps.ownsAuction(id)
    if steps.claimedId == id then return true end
    for _, post in ipairs(unshownPosts) do
        if type(post.auctionIds) == "table" and post.auctionIds[id] then return true end
    end
    return false
end

-- Whether the read may be short: the client announced an auction that it lacks and no post of ours
-- counts.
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

-- A task with a posting cap, or an unconfirmed post that no read has shown, waits on the next owned
-- read.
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
--- lane counted, before this frame heard of it or after (steps.justEnded), which is no other addon's.
function BBB:AHPostCreatedIsOwn(auctionID)
    local id = tonumber(auctionID)
    if id ~= nil and steps.claimedId == id then return true, true end
    local open = multisellTail
    if attempt ~= nil and not attempt.done and not attempt.awaiting then open = attempt end
    if open ~= nil then return not createdIsAnother(id, open) end
    if id ~= nil and steps.justEnded(id) ~= nil then return true, true end
    if errorTail ~= nil then
        local another, named = createdIsAnother(id, errorTail)
        if named and not another then return true end
    end
    return not steps.readAwaited(self)
end

-- The post's own count, or fewer where the client's multisell said that it would create fewer.
local function multisellTarget(row)
    local listings = tonumber(row.listings) or 1
    local total = positiveInt(row.multisellTotal)
    if total ~= nil and total < listings then return total end
    return listings
end

-- Whether the client's multisell is still going by its own word. It can be slower than the window,
-- so the auctions it has not counted are held and never offered again.
local function multisellUnfinished(row, seen)
    if row.multisellFailed then return false end
    if not row.multisellStarted and (tonumber(row.multisellCount) or 0) < 1 then
        return false
    end
    return seen < multisellTarget(row)
end

-- How many copies of a press of several have left the bags since its press, or nil where the bags
-- cannot say: each auction uses one up, so a copy that left is listed and one still there, the
-- player's lock on it or not, is not. Another run of auctions begun since (`deaf`) may have taken
-- copies too.
function steps.gone(row)
    local before = tonumber(row.bagsBefore)
    local now = before ~= nil and not row.deaf and steps.copiesHeld(row.itemId, row.variant) or nil
    if not now then return nil end
    return math.max(0, math.min(before - now, tonumber(row.listings) or 1))
end

-- The run of a press of several is stopped (`why`) where the game says nothing of it for the window's
-- whole wait ("silent"), the house closes ("closed") or the player locks a copy it could list
-- ("locked"), as Blizzard's own Sell tab stops one when it hides (Retail and WoW Forever), unless
-- another run has begun since (`deaf`) or was going before it and still is (`beside`). What of it
-- went up is settled then (settleAttempt), once the list has said so where nothing else has
-- (steps.awaitList), and the copies left are the row's to post again.
function steps.stopRun(row, why)
    row.stopped = why
    steps.strayRun, steps.runStopped = true, true
    local ns = modernNamespace()
    if not row.deaf and not row.beside and ns ~= nil then guarded(ns.CancelSell) end
end

-- A stopped run of which nothing is seen may have an auction on its way still, so it is not known to have
-- listed none: the player's own list, read anew, says what became of it, and the press waits for that read
-- (observeOwnedRead), as long again at the most. Answers whether it does.
function steps.awaitList(self, row)
    if row.created or row.listed or row.showError or steps.gone(row) ~= 0 or not callable(self.AHOwnedRead) then
        return false
    end
    local stored = steps.ownedRead(self)
    row.listAsked = stored ~= nil and stored.serial or 0
    local ok, sent, why = pcall(self.AHOwnedRead, self, { force = true })
    if row.done then return true end
    if not ok or (not sent and why ~= "in_flight" and why ~= "visit_query") then
        row.listAsked = nil
        return false
    end
    armWindowDeadline(self, row)
    return true
end

-- Created events and the multisell's own count describe the same auctions, so the larger is taken
-- and they are never added. Short of the target the deadline moves on, because the client lists the
-- auctions one after another.
local function advanceCreated(self, row)
    row.createdCount = math.max(tonumber(row.createdEvents) or 0,
        tonumber(row.multisellCount) or 0)
    if row.createdCount < multisellTarget(row) then
        if row.deadlineArmed then armWindowDeadline(self, row) end
        return
    end
    return settleAttempt(self)
end

-- Rows refused while our own multisell was listing wait to be priced again once it has ended.
local function wakeThrottled(self)
    for _, row in ipairs(queue) do
        if row.state == "deferred" and row.reason == "throttled" then
            setState(self, row, "deferred", "not_priced")
        end
    end
end

-- The end of a multisell the window closed on (multisellTail), as the client named it:
-- `finished` (its count reached its total), `failed` (FAILURE), or `quiet` (another multisell
-- began, or a whole window passed with no word). A failure gives the auctions the run never
-- created back to the task, as the settle gives back an unfinished post's; any other end keeps
-- them counted, as an unknown keeps its count. The task's running total takes the auctions the
-- client counted since the settle, and the cap hold stands for what the post now believes listed,
-- until a read shows those auctions (heldByOwnPosts).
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
    local believed = how == "failed" and counted or target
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
    -- The press settles from this outcome once the tail ends, so it takes the client's final count.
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
    wakeThrottled(self)
end

-- The tail's own window: like the attempt's (armWindowDeadline), each event of the
-- multisell moves it, and it decides only what to record. A client with no clock ends
-- the tail at once, because no clock is not a licence to hold the lane's presses.
local function armTailDeadline(self, row)
    row.tailArmed = (tonumber(row.tailArmed) or 0) + 1
    local armSeq = row.tailArmed
    local wait = math.max(0, tonumber(BBB.AH_POST_OBSERVE_TIMEOUT) or 10)
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        local ok = pcall(timer.After, wait, function()
            if multisellTail ~= row or row.tailArmed ~= armSeq then return end
            endTail(BBB, "quiet")
        end)
        if ok then return end
    end
    endTail(self, "quiet")
end

-- Follows a multisell the window closed on. No post of ours is open while it runs, so its count is
-- this post's.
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
        if createdIsAnother(first, row) then return steps.noteForeignCreated(self, first) end
        row.createdEvents = (tonumber(row.createdEvents) or 0) + 1
        steps.noteCreatedId(row, first)
    else
        return
    end
    local counted = math.max(tonumber(row.multisellCount) or 0, tonumber(row.createdEvents) or 0)
    if counted >= multisellTarget(row) then return endTail(self, "finished") end
    armTailDeadline(self, row)
end

-- Only for an attempt that lists several auctions. Multisell events carry no auction id, so they
-- count as ours only while our own multisell is open. Two overlaps cannot be told apart: a
-- multisell the player starts by hand before ours reports its START, and a hand post of the same
-- item and size while a run is followed past its window.
local function observeMultisell(self, row, event, first, second, again)
    if (tonumber(row.listings) or 1) <= 1 or row.deaf then return end
    -- A multisell event before this press's own start is another run's: the last word of one the
    -- lane stopped (steps.stopRun), else one the player has going in the game's own Sell tab.
    if not row.multisellStarted and event ~= "AUCTION_MULTISELL_START"
        and (row.several or steps.strayRun) then
        row.beside = row.beside or not steps.strayRun
        return
    end
    if event == "AUCTION_MULTISELL_FAILURE" then
        -- The client's answer to the lane's own stop, inside that call or after it: with no auction named yet
        -- one may be on its way still, and what follows the stop settles the post.
        if row.stopped and not row.created and not row.listed then return end
        -- What the client created before it stopped is the whole post.
        row.multisellFailed = true
        return settleAttempt(self)
    end
    if event == "AUCTION_MULTISELL_START" then
        -- The client's own frame starts no multisell while one runs, so a second start is another
        -- run's: from here nothing it says is this press's.
        if row.several and row.multisellStarted then
            row.deaf = true
            return
        end
        -- The game may list the stopped run on past the next press too.
        row.multisellStarted, row.strays, steps.strayRun, row.beside = true, steps.runStopped, nil, nil
        row.multisellTotal = row.multisellTotal or positiveInt(first)
        if row.deadlineArmed then armWindowDeadline(self, row) end
        return
    end
    local count, total = tonumber(first), positiveInt(second)
    -- A count toward another total than this press's start named is that of a run the lane stopped and
    -- the game lists on.
    if row.several and total ~= nil and row.multisellTotal ~= nil and total ~= row.multisellTotal then
        return
    end
    -- So may one toward the same total be, where it is ahead of the copies gone since this press. The bags can
    -- be a moment behind the count, so it is weighed once more. It is the press's own then where it goes on
    -- from the last one, as a copy that came in meanwhile hides one that left.
    local ahead = row.strays and count ~= nil and count > (steps.gone(row) or count)
    if ahead and not (again and count == (tonumber(row.multisellCount) or 0) + 1) then
        if not again then
            BBB.ClientAfter(BBB.AH_POST_REFUSAL_SECONDS, function()
                if attempt == row and not row.done then observeMultisell(BBB, row, event, first, second, true) end
            end)
        end
        return
    end
    if count ~= nil and count >= 1 then
        row.created = true
        row.multisellCount = math.max(tonumber(row.multisellCount) or 0, math.floor(count))
    end
    if total ~= nil then row.multisellTotal = total end
    return advanceCreated(self, row)
end

local function observeHandler(self, event, first, second)
    if event == "ITEM_PURCHASED" or event == "COMMODITY_PURCHASED" then
        return self:AHPostNoteBought(positiveInt(BBB.PlainValue(first)))
    end
    if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
        -- These events fire for every addon's violation. One that names another addon is only
        -- counted, or it would print a false refusal and switch our posting off for the session.
        local name = type(first) == "string" and first:match("^%s*(.-)%s*$"):lower() or nil
        if name ~= nil and name ~= tostring(ADDON_NAME):lower() then
            foreignRefusals = foreignRefusals + 1
        elseif name ~= nil and attempt ~= nil and not attempt.done
            and (attempt.unanswered or attempt.confirmWait) and not steps.namesAnother(second) then
            -- A belief, not the game's word: the call's own answer may still name the post as
            -- listed.
            local word = event == "ADDON_ACTION_FORBIDDEN" and "action_forbidden" or "action_blocked"
            local pending = attempt
            steps.refused(word, pending.several)
            steps.fallBack(self, rowsByUid[pending.taskUid], pending, word)
            if pending.done and pending.outcome == "failed" and not pending.created and not pending.listed then
                -- After a second press the late auction is ours unless the list names another's.
                -- After a call that answered nothing it is ours only if the list names it as ours.
                pending.refusedWatch = pending.unanswered and "unanswered" or "confirm"
                steps.watchLate(pending, BBB.AH_POST_OBSERVE_TIMEOUT)
            end
        end
        return
    end
    -- Takes down a warning dialog raised by our own post, whose Accept can confirm nothing. On the
    -- next frame, because Blizzard's handler for this event raises the dialog and may run after
    -- ours, and only if no other addon's post came in between, whose dialog it would then be.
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
        -- A post closed as failed on the error alone was listed after all, so it becomes the open
        -- attempt again.
        if event ~= "AUCTION_HOUSE_AUCTION_CREATED" then return end
        local ended = steps.justEnded(first)
        if ended ~= nil then return steps.noteCreatedId(ended, first) end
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
        -- Nothing of ours exists while the client waits for the second press, so this auction is
        -- another's.
        if attempt.awaiting then return steps.noteForeignCreated(self, first) end
        local another, named = createdIsAnother(first, attempt)
        -- A call that answered nothing owns only an auction the client's list names as its own;
        -- past another run's start (`deaf`) an auction may be that run's.
        if another or attempt.deaf or (attempt.unanswered and not named) then
            return steps.noteForeignCreated(self, first)
        end
        if attempt.unanswered then steps.adoptUnanswered(self, attempt) end
        attempt.created = true
        -- A modern item post of twenty is twenty auctions of one, settled by the last.
        attempt.createdEvents = (attempt.createdEvents or 0) + 1
        steps.noteCreatedId(attempt, first)
        return advanceCreated(self, attempt)
    end
    if event == "AUCTION_MULTISELL_START" or event == "AUCTION_MULTISELL_UPDATE"
        or event == "AUCTION_MULTISELL_FAILURE" then
        -- Nothing of ours is being listed then, so the multisell is one the player started by hand.
        if attempt.awaiting or attempt.unanswered then return end
        return observeMultisell(self, attempt, event, first, second)
    end
    if event == "AUCTION_HOUSE_SHOW_ERROR" then
        -- How the modern client says that the server refused a post. The error names no auction, so
        -- anything else can raise it too: it is only recorded, and `settleAttempt` weighs it when
        -- the window closes.
        if attempt.awaiting or attempt.unanswered or self:AHPostGeneration() ~= "modern" then
            return
        end
        attempt.showError = true
        attempt.errorCode = tonumber(first)
        return
    end
    if event == "AUCTION_HOUSE_POST_ERROR" then
        -- Nothing of ours was sent then, so the error is another post's.
        if attempt.awaiting or attempt.unanswered then return end
        attempt.postError = true
        -- During an unfinished multisell an error does not mean that the rest failed; FAILURE says
        -- that.
        local seen = math.max(tonumber(attempt.createdCount) or 0,
            tonumber(attempt.listedCount) or 0)
        if multisellUnfinished(attempt, seen) or (attempt.several and seen > 0) then
            if attempt.deadlineArmed then armWindowDeadline(self, attempt) end
            return
        end
        return settleAttempt(self)
    end
end

-- Gates the rows that waited for this read again and searches those that pass. One its task's limit
-- blocked, with room for a press by this read, waits to be picked instead: nobody asks for it now. A
-- build stopped for any other reason stays stopped, because searching on would take the slot from
-- whatever stopped it. Never posts.
local function resumeAwaitingRead(self)
    local resumed = {}
    for _, row in ipairs(queue) do
        if row.state == "deferred" and row.reason == "owned_unread" and row.action then
            releaseRow(row)
            setState(self, row, "deferred", "not_priced")
            if rowGates(self, row) then resumed[#resumed + 1] = row end
        elseif row.state == "blocked" and row.reason == "cap_exceeded" and row.action
            and capLeft(self, row, row.action.postCapQty) ~= nil then
            setState(self, row, "deferred", "not_priced")
            if rowGates(self, row) then releaseRow(row) end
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

-- Sorts the held late answers once the client's list can name them: one named as its post's own
-- reopens that post, any other is dropped, and one still missing waits while a read is expected to
-- list it.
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

-- Counted here, because the read that named it is the one now being handled.
function steps.adoptHeld(self, hold)
    local post = hold.post
    if post == errorTail and not steps.reopenLate(self, post) then return end
    if attempt ~= post or post.done then return end
    post.created = true
    steps.noteCreatedId(post, hold.id)
    local ids = post.auctionIds
    post.listedCount = math.max(tonumber(post.listedCount) or 0, type(ids) == "table" and ids.n or 0)
end

-- A list that moved without the attempt's exact figures says nothing about it, so the window stays
-- open.
local function observeOwnedRead(self)
    if not attempt or attempt.done then return end
    if attempt.awaiting then
        -- Nothing of ours is listed before the second press, so a change in the list is not ours.
        return
    end
    local stored = steps.ownedRead(self)
    steps.dropOtherIds(attempt, stored)
    -- The first whole read since the lane stopped a run ends it, on what that read and the bags show.
    if attempt.listAsked then
        if stored == nil or stored.serial == attempt.listAsked or not stored.current or stored.truncated
            or stored.incomplete then
            return
        end
        attempt.listRead = true
        return settleAttempt(self)
    end
    local matches = matchingOwned(self, attempt)
    local seen = (matches or 0) - (attempt.ownedBefore or 0)
    if matches ~= nil and seen > 0 then
        -- The list shows the post's figures, so the call that answered nothing did go out.
        steps.adoptUnanswered(self, attempt)
        local known = tonumber(attempt.listedCount) or 0
        attempt.listed = true
        attempt.listedCount = math.max(known, seen)
        -- A post the client lists as several auctions settles on the read that
        -- shows the last of them; a read showing some moves the deadline on, for a press of
        -- several only where it shows more than the one before.
        if math.max(seen, tonumber(attempt.createdCount) or 0) < multisellTarget(attempt) then
            if attempt.deadlineArmed and (not attempt.several or seen > known) then
                armWindowDeadline(self, attempt)
            end
            return
        end
        settleAttempt(self)
    end
end

--- Called by AHCancel.lua once it has stored a read of the player's auctions.
function BBB:OnAHPostOwnedRefreshed()
    noteWholeRead(steps.ownedRead(self))
    steps.readCreated(self)
    steps.settleHeld(self)
    -- Reopened before the read is matched, so that the read counts it.
    local late = errorTail
    if late ~= nil and (attempt == nil or attempt.done) then
        local matches = matchingOwned(self, late)
        if matches ~= nil and matches - (tonumber(late.ownedBefore) or 0) > 0 then
            steps.reopenLate(self, late)
        end
    end
    observeOwnedRead(self)
    -- A read that shows every auction of a followed run is the end of it.
    local tail = multisellTail
    local seen = tail ~= nil and steps.tailSeen(self, tail) or nil
    if seen ~= nil then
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
    -- One `pcall` each: `RegisterEvent` raises on an event this client does not publish.
    for _, event in ipairs(OBSERVE_EVENTS) do
        pcall(observeFrame.RegisterEvent, observeFrame, event)
    end
    observeEvents = true
end

-- The client answers one deposit for the whole post and charges it auction by auction. The created
-- part is known only where the whole splits evenly; otherwise no figure, never a guess.
local function createdShare(deposit, created, listings)
    deposit = tonumber(deposit)
    if deposit == nil or listings < 1 or deposit % listings ~= 0 then return nil end
    return (deposit / listings) * created
end

-- Whether every unit the press read is still in the bags, the evidence that a refused post was
-- never listed. Unreadable bags are no evidence.
function steps.stackStayed(row)
    local before = tonumber(row.bagsBefore)
    if before == nil then return false end
    -- A bag row's version is read off the house's key, as its press read it.
    local bagRow = BBB:AHPostRetailOrForever() and isLocalUid(row.taskUid) or nil
    local ok, held = pcall(anchorSlot, row.itemId, row.variant, nil, bagRow)
    return ok and type(held) == "table" and (tonumber(held.total) or 0) >= before
end

-- The late-answer watch (errorTail) on a post closed failed on the red error alone, a stopped run
-- nothing was seen of, or a refusal its call's answer had yet to overrule, bounded by
-- AH_POST_LATE_ANSWER_SECONDS or the given seconds; a client with no clock keeps none.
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

-- Closes the open attempt and records what happened. Safe to call twice. Answers the outcome word,
-- or nil.
settleAttempt = function(self)
    local row = attempt
    if not row or row.done then
        return lastOutcome and lastOutcome.outcome or nil
    end
    steps.takeHeld(self, row)

    -- One last look, because the list may have refreshed without our handler hearing it yet. A post
    -- of several always looks, since the count is what it records.
    local listings = tonumber(row.listings) or 1
    if not row.awaiting and ((not row.listed and not row.created) or listings > 1) then
        local matches = matchingOwned(self, row)
        local seen = (matches or 0) - (row.ownedBefore or 0)
        if matches ~= nil and seen > 0 then
            row.listed = true
            row.listedCount = math.max(tonumber(row.listedCount) or 0, seen)
        end
    end
    -- What the bags say of a press of several, whatever ended it (steps.gone).
    local left = nil
    if row.several and not row.awaiting then
        left = steps.gone(row)
        if left ~= nil and left > 0 then
            row.listed = true
            row.listedCount = math.max(tonumber(row.listedCount) or 0, left)
        end
    end
    row.done, row.listAsked = true, nil

    -- Several auctions of which only some went up (the client's multisell stopped
    -- part way, or the window closed on it): the post is recorded as what was SEEN,
    -- never as the quantity asked, and the rest is given back below like a refusal —
    -- except what a multisell the client has not finished has yet to count, which is
    -- held (multisellUnfinished). The run of a press of several has ended by now
    -- (steps.stopRun), so nothing of it is.
    local seenCount = math.max(tonumber(row.createdCount) or 0, tonumber(row.listedCount) or 0)
    local unfinished = listings > 1 and not row.several and multisellUnfinished(row, seenCount)
    -- How many auctions count as listed or still to list.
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
    elseif row.postError and not row.created and not unfinished
        and not (row.several and row.listed) then
        -- During an unfinished multisell an error says nothing of the auctions still to come. It names
        -- no post, so one from the game's own window can raise it too: the late watch stays.
        outcome, reasonCode = "failed", "client_error"
        row.errorFailed = steps.stackStayed(row)
    elseif (row.multisellFailed or (row.listRead and left == 0 and not row.showError))
        and not row.created and not row.listed then
        -- The client stopped the multisell before it said any auction was created,
        -- and no read shows one: nothing of this post is listed. Nor is anything of a run
        -- the lane stopped whose copies are all in the bags still when the list, read since, shows
        -- none. With no such read the run stays unknown.
        outcome, reasonCode = "failed", "client_error"
    elseif row.showError and not row.created and not row.listed and not unfinished
        and (left == 0 or steps.stackStayed(row)) then
        -- The error names no auction, so it counts as a refusal only if nothing was created or seen
        -- and the stack is still in the bags. A post whose stack left stays unknown.
        outcome, reasonCode = "failed", "client_error"
        row.errorFailed = true
    elseif row.created then
        outcome, basis = "confirmed", "client_event"
    elseif row.listed then
        -- A matching listing is strong evidence, but not the client saying that our call succeeded,
        -- and the legacy house never says so. The result stays unknown while the ledger books it on
        -- that basis.
        outcome, basis = "unknown", "confirm_time_unverified"
    end

    row.outcome = outcome
    steps.countUp(row)
    if outcome == "failed" then steps.forgetRefused(self, row) else steps.giveBack(row) end
    -- What makes the rest one a press (BBB:AHPostSeveralPerPress), said once: a press of several
    -- the server refused before any of its auctions, by its red error alone too, for the visit; one
    -- the game refused as this addon's call or went silent on, for the session. A refusal of another
    -- kind (combat, a bag moved), or an end beside another run, says nothing of presses of several.
    if row.several and not row.beside then
        if row.callRefused or (row.stopped == "silent" and not row.errorFailed) then
            if not steps.oneASession then
                steps.oneASession = true
                steps.oneAPressNews, steps.quietNews = outcome == "failed" or nil, outcome ~= "failed" or nil
            end
        elseif outcome == "failed" and not row.refusal and (row.errorFailed or not row.stopped) then
            steps.oneAPress, steps.oneAPressNews = true, true
        end
    end
    -- A refused post listed nothing, so its units go back to the task and its hold on the cap is
    -- released. A multisell gives back only what it did not list. An unknown keeps both, or the
    -- same units could be posted twice.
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
            -- A blocked row takes no focus, so a row blocked on the cap just freed goes back to the
            -- gates.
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

    -- A read must show these before the post's hold and its share of a later baseline go.
    if outcome == "failed" or row.awaiting then believed = 0 end
    if listings > 1 then row.believed = believed end
    local endedAt = frameClock()
    steps.lastRun = row.several and listings > 1 and endedAt and { post = row, at = endedAt } or nil

    -- Measured again, because fewer may be listed than was asked, and a read may already show some.
    local hold = row.capHold
    if listings > 1 and hold ~= nil and not hold.released then
        local owner = rowsByUid[row.taskUid]
        local action = owner ~= nil and owner.action or nil
        if type(action) == "table" and action.postCapQty ~= nil then
            local measured = capLeft(self, owner, action.postCapQty)
            if measured ~= nil then owner.capRemaining = measured end
        end
    end

    -- Progress is everything the task has listed, not this post, because the server keeps the
    -- highest figure it is told. Only a listing that was seen counts. The report never falls below
    -- the plan's own progress, but the task completes on this revision's total alone.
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
            -- `endTail` adds the rest of a multisell that is still counting.
            row.tallied = qty
            qty = tally.qty
            reported = math.max(qty, planProgress(self, row.taskUid, row.taskRevision))
        end
        if want ~= nil and reported > want then reported = want end
        payload.progress = { qty = reported }
        -- Once only, when the total meets the request.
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

    -- Nothing observed, nothing booked. `booked` is what the receipt and the ledger hold so far,
    -- for a run that is still counting.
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

    -- After the result event, never without one: the server reads a lone completion as exact
    -- delivery.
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
        -- Read at the click, the only moment a legacy post's deposit is known.
        depositCopper = row.depositCopper,
        -- What a press of several set out to list; `quantity` is what it listed.
        asked = row.several and listings or nil,
        -- The house's own error code the post failed on, or why it was stopped, for its sentence.
        clientError = row.errorFailed and row.errorCode or nil,
        stopped = outcome == "failed" and row.listRead and not row.errorFailed and row.stopped or nil,
    }
    attempt = nil
    -- No surface repaints on the client's multisell events.
    if row.several then steps.repaintSoon(self) end
    -- Followed to the end the client names, and nothing else is posted until then.
    if unfinished and outcome ~= "failed" then
        multisellTail = row
        row.closedOn = lastOutcome
        armTailDeadline(self, row)
    else
        wakeThrottled(self)
    end
    -- The first auction of a stopped run nothing was seen of may still come late.
    if row.errorFailed or (row.stopped and not row.created and not row.listed) then steps.watchLate(row) end
    return outcome
end

-- Books what the client counted after the window closed, each auction once: in the receipt, the
-- ledger and the outcome the press settles from.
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
        if counted > 0 and closed.outcome == "unknown" then
            closed.outcome, closed.basis = "confirmed", basis
            closed.quantity = units
            closed.totalCopper = (tonumber(row.unitCopper) or 0) * units
            closed.depositCopper = createdShare(whole, counted, listings)
        elseif counted < 1 and how == "failed" then
            closed.outcome, closed.reasonCode, closed.basis = "failed", "client_error", nil
        end
    end
end

-- The window's deadline decides only what to record. Arming it again moves it, which keeps the
-- window open while the auctions of a multisell keep arriving. Without a clock the window closes
-- now, because nothing proves success.
armWindowDeadline = function(self, pending)
    pending.deadlineArmed = (tonumber(pending.deadlineArmed) or 0) + 1
    local armSeq = pending.deadlineArmed
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        return pcall(timer.After,
            math.max(0, tonumber(BBB.AH_POST_OBSERVE_TIMEOUT) or 10), function()
                if attempt ~= pending or pending.deadlineArmed ~= armSeq then return end
                if pending.several and not pending.stopped then
                    steps.stopRun(pending, "silent")
                    if steps.awaitList(BBB, pending) then return end
                end
                settleAttempt(BBB)
            end)
    end
    settleAttempt(self)
    return false
end

-- The game refused the lane's own post call for this addon (Retail and WoW Forever): nothing
-- was posted, so the attempt closes failed with nothing booked, and the row stays as it
-- stood, its price and its stock with it, for the guided row's own press. The press settles
-- refused (`refused_by_client`), which moves the family to that row for the visit; a press of
-- several settles failed instead, and the row's next press lists one. Answers that word.
function steps.fallBack(self, row, pending, word)
    local several = pending ~= nil and pending.several == true
    if pending ~= nil and attempt == pending and not pending.done then
        pending.refusal, pending.callRefused = true, true
        pending.blockReason = word
        settleAttempt(self)
    end
    if row ~= nil then row.armSpent = nil end
    steps.repaintSoon(self)
    if several then return "client_error" end
    if lastOutcome ~= nil and pending ~= nil and lastOutcome.taskUid == pending.taskUid then
        lastOutcome.reasonCode = "refused_by_client"
    end
    return "refused_by_client"
end

-- The call answered nothing. Waits briefly for a refusal that names this addon; silence counts as a
-- decline.
function steps.awaitRefusal(self, pending)
    pending.unanswered = true
    local function decline()
        if attempt ~= pending or pending.done or not pending.unanswered then return end
        if pending.several then
            steps.fallBack(BBB, rowsByUid[pending.taskUid], pending, "client_refused")
            return
        end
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

-- Retires a post the client was holding for the second press: nothing of it was listed, and the row
-- checks its price again. `keepState` is for a row whose own press opens the next attempt. The
-- deadline below needs a clock; closing the wait at once would miss the auction that press lists.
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

function BBB:AHPostOutcome()
    if lastOutcome == nil then return nil end
    local out = {}
    for key, value in pairs(lastOutcome) do out[key] = value end
    return out
end

-- ── The confirmation ────────────────────────────────────────────────────────

-- Joins the posts a read has yet to show, once.
function steps.trackPost(post)
    for _, held in ipairs(unshownPosts) do
        if held == post then return end
    end
    unshownPosts[#unshownPosts + 1] = post
end

-- A post call went out for this row. The attempt keeps the count, so that a refusal can give it
-- back.
local function notePosted(self, row, quantity, pending)
    quantity = tonumber(quantity) or 0
    row.posted = (tonumber(row.posted) or 0) + quantity
    -- Lowered by its own listing, so that the next press does not read that as an outside change.
    if type(row.capRemaining) == "number" then
        row.capRemaining = math.max(0, row.capRemaining - quantity)
    end
    -- Holds the cap down until a read shows the listing, because the next press may come first and
    -- a read that lands may predate it.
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

-- The client's list names an auction for the call that answered nothing, so it was sent after all.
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
-- A run the lane stopped stays stopped: its auctions that land late are counted till the window
-- ends or the next press, by the game's word alone, since the bags may have changed since.
-- Never over another open attempt: the lane watches one at a time.
function steps.reopenLate(self, row)
    errorTail = nil
    if attempt ~= nil and not attempt.done then return false end
    row.done, row.outcome, row.errorFailed = false, nil, nil
    row.showError, row.postError, row.errorCode, row.bagsBefore = nil, nil, nil, nil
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

-- The terms a post is remembered by: the row's own stack shape, not the one press's. A commodity
-- keeps its whole quantity, or the amount the player set, even if the bags held less.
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
    return { unit = prepared.unitCopper, stack = stack, stacks = stacks, duration = durationCode }
end

-- Remembered once the call has gone out. The entry it replaces is kept, so that a refusal can put
-- it back.
function steps.rememberPost(self, post)
    local terms = post.terms
    if type(terms) ~= "table" then return false end
    post.terms, post.sent = nil, terms
    local market, key = self:AHPostTermsMarketKey(), identityKey(post.itemId, post.variant)
    local held = steps.marketTerms(self)
    local before = held and held[key] or false
    local reading = market and steps.readings[market .. "|" .. key]
    -- The lowest as the post was priced, past any bait.
    if reading then
        local lowest, _, unread = steps.readingLowest(reading)
        reading = not unread and { lowest = lowest, at = reading.at } or nil
    end
    local ok, written = rememberTerms(self, post.itemId, post.variant, terms.unit, terms.stack,
        terms.stacks, terms.duration, reading)
    if ok then
        post.remembered = { market = market, key = key, before = before, text = written }
    end
    -- What was typed for this auction goes with it: the price (steps.letGoPrice), and its pieces off the
    -- count (steps.countUp).
    local typed = localTerms[key]
    if typed ~= nil then
        post.typed = { terms = typed, posted = typed.pricePosted, back = typed.givenBack, price = typed.unitCopper,
            house = steps.pricedAt(self) }
        typed.givenBack = nil
        if typed.unitCopper ~= nil then typed.pricePosted, typed.priceVisit = true, visitStartedAt end
        if typed.keptBack ~= nil and isLocalUid(post.taskUid) then
            typed.toGo = typed.toGo or tonumber(post.requestedQty)
        end
        steps.countUp(post)
        steps.giveBack(post)
    end
    -- A house the addon cannot name may be the player's own after all: what was read there before
    -- this post is read again.
    if not ok and market and steps.unnamedHouse(self) then steps.readings[market .. "|" .. key] = nil end
    return ok
end

-- What a bag row's post listed comes off the count typed for its pieces as it ends, be that inside its own
-- call: till then the row stands as it was pressed. One that failed listed none of them. `listedHere`: the
-- bag rows this visit listed from.
steps.listedHere = {}
function steps.countUp(post)
    if not post.done or post.awaiting or post.outcome == "failed" or not isLocalUid(post.taskUid) then return end
    steps.listedHere[post.taskUid] = true
    local terms = post.typed ~= nil and post.typed.terms or nil
    if terms == nil or terms.toGo == nil then return end
    terms.toGo = math.max(0, terms.toGo - (tonumber(post.quantity) or 0))
    syncDirty = true
end

-- The pieces a press of several left in the bags, or may have, wait for the price typed for them
-- (steps.letGoPrice), be its end inside its own call or after it.
function steps.giveBack(post)
    local typed = post.typed
    local left = post.unlisted or (post.outcome == "unknown" and not post.listed)
    if not post.done or not post.several or not left or typed == nil or typed.price == nil then return end
    typed.terms.givenBack = { copper = typed.price, house = typed.house,
        left = { itemId = post.itemId, variant = post.variant } }
end

-- A post the server refused listed nothing: the entry it wrote goes back to what stood
-- there, unless a later post has written it since, and the price typed for it stands. Its terms
-- stay on the post: one the client shows listed after all is remembered again (steps.reopenLate).
function steps.forgetRefused(self, post)
    local kept, typed = post.remembered, post.typed
    post.remembered, post.typed, post.terms = nil, nil, post.sent or post.terms
    if typed ~= nil then typed.terms.pricePosted, typed.terms.givenBack = typed.posted, typed.back end
    if type(kept) ~= "table" or not callable(self.GlobalTable) then return end
    local ok, store = pcall(self.GlobalTable, self, "auctioningTerms")
    local entry = ok and type(store) == "table" and store[kept.market] or nil
    if type(entry) == "table" and type(entry.terms) == "table"
        and entry.terms[kept.key] == kept.text then
        entry.terms[kept.key] = kept.before or nil
    end
end

-- Recorded so that the bar can show it and the next press can accept it. The post is never changed
-- to fit.
stopWithDiff = function(self, row, kind, was, now, extra)
    row.diff = { kind = kind, was = was, now = now }
    -- Only for the sentence; `accepts` never compares it.
    if type(extra) == "table" then
        for key, value in pairs(extra) do row.diff[key] = value end
    end
    receipt(self, "task_blocked", row.taskUid, { reasonCode = "revalidation_diff" })
    return false, "revalidation_diff", row.diff
end

-- Whether this press accepts exactly the difference a check finds now, both figures included. An
-- acceptance never waives the check, or a second change would post at a figure nobody was shown.
local function accepts(row, opts, kind, was, now)
    if opts.acceptDiff ~= true then return false end
    local held = row.diff
    return type(held) == "table" and held.kind == kind
        and held.was == was and held.now == now
end

-- ── The confirm's checks ──
-- Run in order by `BBB:AHPostConfirm`; the first to stop is the refusal. Each answers true or that
-- stop, and leaves what it settled on `press`.

-- Terms edited between the paint and the click are a stop; the next paint shows the new figures.
function steps.checkTerms(self, row, opts, press)
    if type(opts.retailKey) ~= "nil" then
        local key = BBB.PlainValue(opts.retailKey)
        if type(key) ~= "string" or self:AHPostRetailKey(press.taskUid) ~= key then
            return false, "revalidation_diff"
        end
        press.retailKey = key
    end
    if opts.termsKey ~= nil and opts.termsKey ~= termsKeyOf(row) then
        return false, "revalidation_diff"
    end
    return true
end

-- The plan choke's gates for a bag row, over a block built now, so that a price window that closed
-- or a default that moved since the paint stops the press in `steps.checkPrice`.
function steps.checkLocalChoke(self, row, opts, press)
    local built, _, block = localAction(self, row, steps.rowQuote(self, row))
    if not built then
        row.action = shapeOnly(row)
        setState(self, row, "deferred", "needs_price")
        return false, "needs_price"
    end
    -- A row over its max price keeps asking until the player types a price or a new reading prices
    -- it.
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

-- A plan compiled again under the player holds a different task.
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

-- Check the market on the offer the player saw, even if a newer task has replaced it.
function steps.checkMarket(self, row, opts, press)
    if row.scopeKind == "realm_faction"
        and BBB.ClientCall(self.MatchesWorkflowScope, self, row.scopeKind, row.scopeValue) ~= true then
        return false, "wrong_realm"
    end
    return true
end

-- `WorkflowActionTask` is the only route to an action block; it holds the kill switches and the
-- scope and character checks.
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
    -- The plan changed the task under the same revision, or the press was armed over another block.
    -- Nothing is posted, and the row is made afresh, so that a press lists only what is on screen.
    if steps.shapeOf(action) ~= row.shape
        or (opts.shapeKey ~= nil and opts.shapeKey ~= row.shape) then
        row.live, row.snap, row.diff, row.lowAck = nil, nil, nil, nil
        setState(self, row, "deferred", "not_priced")
        minted.sequence = false
        receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
        return false, "plan_changed"
    end
    row.action = action
    press.action = action
    return true
end

-- The click sends no query, because an answer cannot arrive inside the handler that must make the
-- post call. A stale row is disarmed here and priced again, so nothing posts at a price the player
-- did not just see.
function steps.checkFreshness(self, row, opts, press)
    -- A typed price needs no fresh reading on Retail and WoW Forever.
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
        -- A row made ready by the quoted price alone posts nothing off it: it is searched first,
        -- and `priceRow` weighs the live price against the figure this press agreed to.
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

-- The price, computed again from the row's own reading, against the one the player agreed to.
function steps.checkPrice(self, row, opts, press)
    local taskUid = press.taskUid
    -- The bait setting moved since the row was priced, so its reading is judged again first.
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
            -- Under the operation as it stands now, the reading's price asks.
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
    -- A press that names no figure agreed to the one the row held before it was judged again.
    local shown = tonumber(opts.unitCopper) or priced
    if shown ~= nil and shown ~= price
        and not accepts(row, opts, "price_moved", shown, price) then
        return stopWithDiff(self, row, "price_moved", shown, price)
    end
    press.price = price
    return true
end

-- What this client holds that `price` stands under: the vendor's price, or the player's own floor
-- percent of the market value, the larger where both. Never another player's figure. Answers `{
-- basis, copper, quote? }` or nil.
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

-- A task list that is wrong about an item's worth is wrong about its own floor and ceiling too, so
-- a price under the vendor's or the player's own floor stops for a yes. That yes covers exactly
-- this task, revision, shape, price and figure, and is not asked for twice.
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

-- Short bags stop the press and offer the reduced post on a button of its own, never in silence.
function steps.checkBags(self, row, opts, press)
    local taskUid, localRow, action = press.taskUid, press.localRow, press.action
    -- A wait, not a refusal: the row stands as it is till what has to stay is known.
    if steps.keepUnread(self) then return false, "need_unread" end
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
    -- Read live, because it decides what one press lists and the plan may not know it.
    local commodity = nil
    -- Whether one bag slot now stages a different stack from the one the bar showed.
    local limitMoved = false
    -- A task-list row asks only for what it has left to post. Bag rows are rebuilt after every
    -- post.
    if not localRow then
        wanted = planTotal(row) - (tonumber(row.posted) or 0)
        if stackSize * numStacks > wanted then
            commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        end
        -- Read again now, because the legacy house stages a post from one bag slot. A limit that
        -- moves the press off the figure the bar showed stops it.
        local shownPress = pressQuantity(row)
        row.stackLimit = legacyStackLimit(self, row.itemId, anchor)
        -- A pile one listing cannot take whole goes up in parts (steps.listingMax).
        if row.commodity == true and row.listingMax ~= nil and row.listingMax < wanted then
            commodity, wanted = true, row.listingMax
        end
        if commodity then
            stackSize, numStacks = wanted, 1
        else
            stackSize, numStacks = itemPressShape(stackSize, numStacks, wanted,
                row.stackLimit)
        end
        limitMoved = pressQuantity(row) ~= shownPress
    end
    -- Read now: a bag row may post only what the plan's rows do not hold, a task-list row only what
    -- its operation does not keep back.
    local available = anchor.total
    -- What has to stay in the bags (BBB:NeededStacks) is never posted by any row.
    local kept = nil
    if localRow then
        local held = planHolds()[row.identity] or 0
        available = steps.keptFree(self, row, anchor.total, held, anchor.largest)
        if available < anchor.total - held then kept = steps.keepText(self, row) end
        available = postableUnits(row, available)
    else
        available = postableUnits(row, available)
        local routeFree = steps.keptFree(self, row, anchor.total, 0, anchor.largest)
        if routeFree < available then
            available = routeFree > 0 and routeFree or 0
            kept = steps.keepText(self, row)
        end
    end
    -- A press of several lists the count the bar drew it at, read live here
    -- (steps.severalCount): bags that hold fewer are a smaller press, never a difference.
    if steps.several(row) then
        if available < 1 then
            setState(self, row, "blocked", "qty_short")
            if kept then row.sentence = kept end
            return false, "qty_short"
        end
        -- For the next paint, whatever this press finds.
        row.have = available
        local n = steps.severalCount(self, row, leftQuantity(row), true, available)
        press.stackSize, press.numStacks, press.commodity = n, 1, false
        press.several = true
        press.bagsBefore = anchor.total
        return true
    end
    -- On the item paths one press lists one stack, so bags that hold that stack are enough, even if
    -- they are short of the task's remainder. Under multisell one press lists every stack.
    local left = wanted
    if available < wanted and not localRow and not BBB.AH_POST_MULTISELL_ENABLED then
        if commodity == nil then
            commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        end
        local taskStack = positiveInt(action.stackSize)
        if not commodity and taskStack ~= nil and taskStack < wanted then wanted = taskStack end
    end
    if available < wanted then
        -- What a reduced post would list: one stack on the item paths, the whole quantity for a
        -- commodity.
        if commodity == nil then
            commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        end
        local reduced = available
        if not commodity and reduced > stackSize then reduced = stackSize end
        -- Every unit left is kept back or held by the plan, and "post 0" is no offer.
        if reduced < 1 then
            setState(self, row, "blocked", "qty_short")
            if kept then row.sentence = kept end
            return false, "qty_short"
        end
        -- Posts the figure the difference named. Bags that moved since are a new difference.
        if not accepts(row, opts, "shortfall", wanted, reduced) then
            return stopWithDiff(self, row, "shortfall", wanted, reduced,
                { have = available, left = left, commodity = commodity == true, kept = kept })
        end
        stackSize = reduced
        -- One stack on both lanes, so that `AHPostPrepare` does not multiply the reduced figure up
        -- again.
        numStacks = 1
    elseif opts.acceptDiff == true and type(row.diff) == "table"
        and row.diff.kind == "shortfall" then
        -- The bags hold the whole ask again, so this press, which offered a reduced post, posts
        -- nothing. The row's own press comes back.
        row.diff = nil
        receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
        return false, "revalidation_diff"
    elseif limitMoved then
        -- One slot now stages another stack than the bar showed; the next paint shows it first.
        receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
        return false, "revalidation_diff"
    end
    press.stackSize, press.numStacks, press.commodity = stackSize, numStacks, commodity
    -- For `steps.stackStayed`: an error means a refusal only while all of this is still in the
    -- bags.
    press.bagsBefore = anchor.total
    return true
end

-- The cap, read again less the row's own posts that no read shows yet. With no read at all the
-- press waits, or it could post past the cap. A figure that fell is a difference; one that rose is
-- taken.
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
        -- Measured against what this press lists, as `AHPostPrepare` computes it.
        if commodity == nil then
            commodity = self:AHPostCommodityStatus(action.itemKey) == "commodity"
        end
        local pressStacks = numStacks
        if not commodity and not BBB.AH_POST_MULTISELL_ENABLED then pressStacks = 1 end
        -- Blocks before the cap's difference is offered, because a press that accepted it could
        -- never post.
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
-- the paint (the bags, a lock, the purse or the client's own count) posts nothing, and the
-- next paint walks the bags again and draws the new count to stand before a click.
function steps.checkCount(self, _, opts, press)
    local shown = tonumber(opts.quantity)
    if not press.several or shown == nil or shown == press.stackSize then return true end
    self:AHPostMarkDirty()
    return false, "revalidation_diff"
end

-- Posts the focused row. Call it only from the OnClick of a button the player pressed: the client's
-- post calls need a hardware event. `opts.unitCopper` is the price the player agreed to,
-- `acceptDiff` accepts the latched difference and nothing wider, `shapeKey` is the block the press
-- was armed over. Answers whether the call was issued, the result or the refusal word, and the
-- difference.
function BBB:AHPostConfirm(taskUid, opts)
    opts = opts or {}
    local row = rowsByUid[taskUid]
    if not row or not row.action then return false, "validation_failed" end
    if row.armSpent then return false, "needs_focus" end
    -- Anything more would be units the task never asked for.
    if listedInFull(row) then
        setState(self, row, "done", "task_listed")
        return false, "task_listed"
    end
    -- An earlier post is still listing as a multisell. A new attempt would replace it unsettled and
    -- take its remaining updates as its own.
    if multisellListing() then
        setState(self, row, "deferred", "throttled")
        return false, "throttled"
    end
    -- The rest of the task is in a press the game may still refuse, so wait for that.
    if steps.confirmHolds(row) and leftQuantity(row) <= 0 then return false, "throttled" end
    -- The client queues or drops a post sent into its shut message gate.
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
        -- Only a difference has a third value.
        if diff ~= nil then return passed, word, diff end
        return passed, word
    end
    local stamps, action, price = press.stamps, press.action, press.price
    local stackSize, numStacks = press.stackSize, press.numStacks

    -- `AHPostPrepare` checks everything live again before the one protected call.
    self:DescribeAction("post")
    local request = {
        taskUid = taskUid,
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
        retailKey = press.retailKey,
        several = press.several,
    }
    local prepared, refusal = self:AHPostPrepare(request)
    if not prepared then
        if refusal and refusal.kind == "skip" then
            setState(self, row, "skipped", refusal.skip)
            receipt(self, "task_skipped", taskUid, { reasonCode = refusal.skip })
            return false, refusal.skip
        end
        -- A locked slot holds the stack, for example Blizzard's own Sell slot. The row keeps its
        -- state, so the press works again once the lock clears.
        if refusal and refusal.held then return false, refusal.held, refusal end
        local reason = refusal and refusal.reason or "validation_failed"
        local rowWord = refusal and refusal.playerLocked and "player_locked" or reason
        setState(self, row, "blocked", rowWord)
        if rowWord == "player_locked" then row.sentence = refusal.sentence end
        -- The deposit and the purse, kept on the row until its state next moves.
        if refusal and refusal.needed ~= nil and type(refusal.sentence) == "string" then
            row.sentence = refusal.sentence
            row.funds = { needed = refusal.needed, have = refusal.have }
        end
        receipt(self, "task_blocked", taskUid, { reasonCode = reason })
        return false, rowWord, refusal
    end

    -- Whether an item is a commodity decides what a press lists. Where the game's answer changed
    -- since the row was sized, the row is priced again first, so that the press lists what the bar
    -- shows.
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

    -- Only one attempt is watched at a time, so a post still held for its second press is retired.
    if attempt ~= nil and not attempt.done and attempt.awaiting then
        retireHeld(self, attempt, attempt.taskUid == taskUid)
    end
    -- An earlier post still waiting is settled on what was seen. A later read that shows its
    -- listing counts it as that post's, never as this one's.
    if attempt ~= nil and not attempt.done then settleAttempt(self) end

    -- Sent before the protected call, as the record that an auction may now exist.
    receipt(self, "action_attempted", taskUid, {})

    -- A legacy stack and a commodity are one listing. A modern item post of N is N auctions of one
    -- item each, so that many are matched and counted.
    local postedQty = prepared.commodity and prepared.quantity or prepared.stackSize
    local multisold = prepared.generation == "modern" and not prepared.commodity
    local listingQty = multisold and 1 or postedQty
    local ownedBefore, short = matchingOwned(self, {
        itemId = row.itemId,
        listingQty = listingQty,
        listingCopper = prepared.unitCopper * listingQty,
    })
    -- Plus the earlier posts' auctions that the read does not show yet.
    if ownedBefore ~= nil then
        ownedBefore = ownedBefore + unshownOf(self, row.itemId, listingQty,
            prepared.unitCopper * listingQty)
    end
    -- Such a read may hide an auction just like this one, which the next would show as this post's. So
    -- none is counted over it: the modern house names its new auctions itself.
    if short and prepared.generation == "modern" then ownedBefore = math.huge end
    -- Only one attempt is watched at a time, so a failed post's late watch ends here.
    if errorTail ~= nil then steps.takeHeld(self, errorTail) end
    errorTail, steps.lastRun = nil, nil
    steps.oneAPressNews = nil
    if steps.quietNewsUid == taskUid then steps.quietNews, steps.quietNewsUid = nil, nil end
    attempt = {
        taskUid = taskUid,
        itemId = row.itemId,
        variant = row.variant,
        link = row.link,
        bagsBefore = press.bagsBefore,
        itemName = row.itemName,
        quantity = postedQty,
        unitCopper = prepared.unitCopper,
        totalCopper = prepared.unitCopper * postedQty,
        listingQty = listingQty,
        listingCopper = prepared.unitCopper * listingQty,
        listings = multisold and postedQty or 1,
        -- One call of several of a bag row's single items (steps.several).
        several = prepared.several,
        -- The modern client announces its auctions inside the call, so the deposit has to be set
        -- before it. The legacy one is known only once the stack is staged, and is written after
        -- the call.
        depositCopper = prepared.depositCopper,
        requestedQty = row.qty,
        taskRevision = stamps and stamps.taskRevision or row.taskRevision,
        -- Kept for the outcome receipts: a result that lands after the list expired still belongs
        -- to it.
        stamps = stamps,
        ownedBefore = ownedBefore or 0,
        durationCode = action.durationCode,
        terms = termsOf(row, prepared, action.durationCode),
        done = false,
    }
    armObserver(self)

    postCalls = postCalls + 1
    row.armSpent = true
    row.diff = nil
    -- The modern client can announce the auction inside the call, which settles the attempt there.
    -- Every write after the call has to ask `stillOpen` first.
    local pending = attempt
    local function stillOpen()
        return attempt ~= nil and attempt == pending and not attempt.done
    end
    if BBB.ProbeRunMark then BBB.ProbeRunMark("call", row.itemId, postedQty) end
    local ok, result = self:CommitAction("post", token)
    if BBB.ProbeRunMark then BBB.ProbeRunMark("answered", ok, result) end
    -- An error of ours once the game had the call: the post may be up, so it is watched as any other.
    if not ok and result == "commit_failed" and prepared.sent then ok, result = true, nil end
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
            -- The client asked for a second click, which only the player can give. The window stays
            -- open across it, because the auction it lists is this attempt's; closing it would lose
            -- that auction and offer the stack again. `armAwaitDeadline` bounds the wait.
            row.awaitingConfirmation = true
            row.commodity = prepared.commodity
            -- The arguments the client holds the post against. Never rebuilt from the row, which
            -- could have been priced again in between.
            row.pendingPost = type(result.pendingPost) == "table" and result.pendingPost or nil
            row.heldWarning = result.warningText
            row.armSpent = nil
            if stillOpen() then
                attempt.awaiting = true
                attempt.depositCopper = prepared.depositCopper
                armAwaitDeadline(pending)
            end
            -- `setState` drops `row.live`, but the bar still has to show the figures the player is
            -- confirming.
            local live = row.live
            setState(self, row, "blocked", reason)
            row.live = live
            receipt(self, "task_blocked", taskUid, { reasonCode = reason })
            return false, reason
        end
        -- The game refused this addon's call, so the guided row takes over.
        if (reason == "action_blocked" or reason == "action_forbidden")
            and self:AHPostRetailOrForever() then
            return false, steps.fallBack(self, row, pending, reason)
        end
        if result.unanswered and stillOpen() then
            steps.awaitRefusal(self, pending)
            return true, result
        end
        -- Nor does a call of several (`result.call`) refused inside itself block the row, whose next
        -- press lists one.
        if pending.several and result.call ~= nil and reason == "client_refused" then
            return false, steps.fallBack(self, row, pending, reason)
        end
        if stillOpen() then
            attempt.refusal = true
            attempt.blockReason = reason
            settleAttempt(self)
        end
        local rowWord = result.refusal.playerLocked and "player_locked" or reason
        setState(self, row, "blocked", rowWord)
        if rowWord == "player_locked" then row.sentence = result.refusal.sentence end
        -- The refusal left a split-off portion in the bags. The row's reason code cannot say so.
        row.splitStranded = result.refusal.stagedSplit == true or nil
        if result.refusal.needed ~= nil and type(result.refusal.sentence) == "string" then
            row.sentence = result.refusal.sentence
            row.funds = { needed = result.refusal.needed, have = result.refusal.have }
        end
        return false, rowWord, result.refusal
    end

    -- The deadline is armed even if this bookkeeping raises.
    local noted, noteError = pcall(function()
        releaseRow(row)
        -- A post refused inside its own call listed nothing.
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

-- The second click of a post the client is holding. Call it only from the player's own press.
-- `shown` is `{ quantity, unitCopper, retailKey? }` as the press showed them. Answers whether the confirm went
-- out, and the refusal word where it did not.
function BBB:AHPostConfirmPostItem(taskUid, shown)
    local row = rowsByUid[taskUid]
    if not row or not row.awaitingConfirmation then return false, "validation_failed" end
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return false, "adapter_unsupported" end
    -- Branched, because `a and b or c` would take the item call on a client that lacks
    -- `ConfirmPostCommodity`.
    local fn
    if row.commodity then
        fn = ns.ConfirmPostCommodity
    else
        fn = ns.ConfirmPostItem
    end
    if not callable(fn) then return false, "adapter_unsupported" end
    -- `ConfirmPost*` takes the same arguments as the post call.
    local tuple = row.pendingPost
    if type(tuple) ~= "table" or type(tuple.n) ~= "number" then
        return false, "validation_failed"
    end
    -- This press lists the auction, so it confirms only the quantity and price it showed. On a
    -- mismatch the client keeps holding the post.
    local held = heldFigures(row)
    if held == nil or type(shown) ~= "table" then return false, "validation_failed" end
    if tonumber(shown.quantity) ~= held.quantity or shown.retailKey ~= held.retailKey
        or tonumber(shown.unitCopper) ~= held.unitCopper then
        receipt(self, "task_blocked", taskUid, { reasonCode = "revalidation_diff" })
        return false, "revalidation_diff"
    end
    -- Into a shut gate the confirm would not be sent; the client keeps holding the post.
    if not self:AHPostGateOpen() then return false, "client_busy" end
    -- A lock clears, so the client keeps holding the post for a later press.
    local locked = steps.lockStop(row, held.quantity)
    if locked ~= nil then return false, locked end
    -- Nor while it is not known what of them has to stay, which passes too.
    if steps.keepUnread(self) then return false, "need_unread" end
    row.awaitingConfirmation = nil
    row.pendingPost = nil

    -- The window the first press opened: the created event settles that attempt.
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
    -- either stops and says so — nothing is called. Nor is it where the copies of a press of
    -- several are not all alike any more: the client picks them now.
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
            bagRow and (planHolds()[row.identity] or 0) or 0, anchor.largest) < held.quantity then
            stop, stopSentence = "qty_short", steps.keepText(self, row)
        elseif pending ~= nil then
            pending.bagsBefore = anchor.total
            if pending.several and not (row.lot ~= nil and steps.lotWhole(row, true)) then
                stop = "revalidation_diff"
            end
        end
    end
    if stop == nil and not steps.retailPostHolds(tuple[1], row.itemId, held.quantity, tuple.retailKey) then
        stop = "revalidation_diff"
    end
    if stop ~= nil then
        if pending ~= nil and attempt == pending and not attempt.done then
            attempt.refusal = true
            attempt.blockReason = stop == "player_locked" and "locally_ignored" or stop
            settleAttempt(self)
        end
        -- Copies no longer all alike: the row is sized anew, as at the first press (steps.checkCount).
        if stop == "revalidation_diff" then
            setState(self, row, "ready", nil)
            self:AHPostMarkDirty()
            return false, stop
        end
        setState(self, row, "blocked", stop)
        if stopSentence then row.sentence = stopSentence end
        return false, stop
    end

    -- Read for a refusal as the post call is. A refused one falls back to the guided row with
    -- nothing booked.
    local modernRules = self:AHPostRetailOrForever()
    local token = modernRules and ActionKit.armCall(self, taskUid, row.commodity
        and "C_AuctionHouse.ConfirmPostCommodity" or "C_AuctionHouse.ConfirmPostItem") or nil
    postCalls = postCalls + 1
    if BBB.ProbeRunMark then BBB.ProbeRunMark("call", row.itemId, held.quantity) end
    local ok = pcall(fn, unpack(tuple, 1, tuple.n))
    if BBB.ProbeRunMark then BBB.ProbeRunMark("answered", ok) end
    local verdict = token ~= nil and ActionKit.refusalVerdict(self, token) or nil
    if verdict ~= nil then
        steps.refused(verdict, pending ~= nil and pending.several)
        setState(self, row, "ready", nil)
        return false, steps.fallBack(self, row, pending, verdict)
    end
    if not ok then
        if pending ~= nil and attempt == pending and not attempt.done then
            attempt.refusal = true
            attempt.blockReason = "client_refused"
            settleAttempt(self)
        end
        return false, "client_refused"
    end

    -- Otherwise the row would keep offering the second press over a client that holds nothing.
    -- `ready` with the arm spent means that it arms again only on a fresh focus.
    row.armSpent = true
    local open = pending ~= nil and attempt == pending and not attempt.done
    -- The deadline is armed even if this bookkeeping raises.
    local noted, noteError = pcall(function()
        setState(self, row, "ready", nil)
        -- The wait opens before the units are noted, so a task this press lists in full is not
        -- done while the game may still refuse it (steps.confirmHolds).
        if open and modernRules then steps.awaitConfirmRefusal(pending) end
        if not (pending ~= nil and pending.done and pending.outcome == "failed") then
            -- A multisell that settled short inside the call listed only what it saw.
            notePosted(self, row, pending ~= nil and pending.quantity or held.quantity, pending)
            if pending ~= nil then steps.rememberPost(self, pending) end
        end
    end)
    -- Silence then closes the window as unknown.
    if open and attempt == pending and not attempt.done then armWindowDeadline(self, pending) end
    if not noted then error(noteError, 0) end
    return true, nil
end

-- The game can name a refused confirm a frame later. The wait decides nothing; a task its press
-- listed in full is done once it ends.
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

--- The visit's start: a queue lasts one visit.
function BBB:OnAHPostShow()
    -- The cap holds go with the rows, so a listing that ended before any read showed it holds no
    -- cap past its visit. Only a multisell still counting and a run carried over stay.
    queue, rowsByUid, reservations = {}, {}, {}
    unshownPosts = multisellTail ~= nil and { multisellTail } or {}
    buildRun, focusedUid = nil, nil
    commodityVerdicts = {}
    steps.houseKeys = {}
    -- An owned read from before this moment belongs to the last visit.
    visitStartedAt = frameClock()
    steps.visitOpen = true
    steps.oneAPress, steps.oneAPressNews, steps.boundMemo = nil, nil, nil
    steps.unreadCreated, steps.claimedId, steps.heldCreated, steps.listedHere = nil, nil, nil, {}
    -- The player's own terms survive the visit.
    minted.sequence, syncDirty = false, true
    armObserver(self)
    return true
end

--- The visit's end. Readings describe a house the player has left, so only the bag rows stay, each
--- with no reading.
function BBB:AHPostVisitClosed()
    buildRun, focusedUid = nil, nil
    reservations = {}
    -- On Retail and WoW Forever a window still open is closed now as its deadline would close
    -- it. A call that answered nothing was never sent: it closes as the decline it was. The run of
    -- a press of several is stopped (steps.stopRun).
    if self:AHPostRetailOrForever() then
        if attempt ~= nil and not attempt.done and not attempt.awaiting then
            if attempt.unanswered then
                attempt.refusal, attempt.blockReason = true, "client_refused"
            elseif attempt.several and not attempt.stopped then
                steps.stopRun(attempt, "closed")
            end
            settleAttempt(self)
        end
        endTail(self, "quiet")
    end
    -- Away from the house nothing is ready to post.
    steps.visitOpen = nil
    steps.unreadCreated, steps.heldCreated, steps.listedHere = nil, nil, {}
    local kept = {}
    for _, row in ipairs(queue) do
        row.reservedUnits = nil
        -- Closing the house drops a post held for the second press, so the row must stop offering
        -- it.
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
    minted.sequence, syncDirty = false, true
    steps.trimKept(self, nil, true)
    steps.trimPrices(self)
    return true
end

--- Asks the client nothing, because its auction API is published only later.
function BBB:InitAHPost()
    -- Priority 40, after the scanner, the owned-list reader and the cancel lane.
    pcall(self.AddEventListener, self, "AUCTION_HOUSE_SHOW", "OnAHPostShow", 40)
    armObserver(self)
    -- A lock pressed or released reaches the rows with no bag event (syncLocalRows). The game picks
    -- the copies a run lists, so a lock on its item stops one that is under way.
    if not steps.lockHeard then
        steps.lockHeard = BBB.Containers.onLockChange(function()
            syncDirty = true
            local run = attempt
            if run ~= nil and not run.done and run.several and not run.awaiting and not run.unanswered
                and not run.stopped and BBB.Containers.playerHeldKey(run.itemId) then
                steps.stopRun(run, "locked")
                if not steps.awaitList(BBB, run) then settleAttempt(BBB) end
            end
        end)
    end
    return true
end
