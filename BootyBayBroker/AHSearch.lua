-- AHSearch.lua — the two targeted per-item search adapters, behind the runtime
-- generation discriminator.
--
-- ONE FILE FOR TWO GENERATIONS, deliberately. `BBB:AuctionGeneration()` decides
-- which lane runs, and the dispatch has exactly one home so a later reader cannot
-- find a second answer. Nothing here asks which FLAVOR this is: the legacy globals
-- stay exported on a client running the modern auction house, so symbol presence
-- answers "does this build export it" and never "is that system live here".
--
-- NEVER A SCAN. Every result this file produces is bounded to ONE task's item, is
-- never banked in the scan store, never exported, never uploaded and never a
-- collector refresh signal (SHARED CONTEXT invariant 6). That is the whole reason
-- this file loads on all five clients while `Scanner.lua` loads on four, and
-- `addon/tests/test_ah_search.lua`'s zero-scan-store / zero-upload assertions are
-- the enforcing artifact `CLAUDE.md`'s `classic-only-scan-path` carve-out
-- names.
--
-- ── WHAT THIS FILE IS ACTUALLY GUARDING ─────────────────────────────────────
--
-- The client calls are small. The hazard is a SENTENCE: a surface that says
-- "nothing at or below your cap right now" from an arbitrary 200-row subset of a
-- 135,780-listing realm (the measurement above `Scanner.lua`'s `sprintRows`,
-- Nightslayer-US 2026-08-18) has made
-- a false statement on a money surface, and the player acts on it. So four separate
-- gates stand between a read and that sentence, and each of them fails to the
-- WEAKER claim rather than to the stronger one:
--
--   1. THE SORT TOOK. The legacy list is served in whatever order the server last
--      sorted it, so 200 unsorted rows are an arbitrary subset. The pin is the one
--      this repo already ships (`Scanner.lua`'s `pinListSort`), and "it took" is
--      CONFIRMED cheaply in-client — unit price non-decreasing across the rows we
--      read — never assumed.
--   2. THE WHOLE LISTING WAS READ. Legacy keys on `rowsRead == numTotal`; the
--      modern lane has no total at all and keys on `HasFull*SearchResults`. Absent
--      or false, the surface says "checked the first N listings" with NO total.
--   3. `numTotal` IS BELIEVABLE. Its own scope is `[H]` — the capability matrix
--      asks outright whether it is the realm-wide count or the query's — so an
--      absent, non-integral or smaller-than-`rowsRead` value fails to "checked N
--      listings" and never to "N of M".
--   4. THE QUERY SHAPE IS PROVEN ON THIS INSTALL. This addon has issued legacy
--      `QueryAuctionItems` only where its own crawl ships. Everywhere else the
--      argument positions are `[D?]`, so a zero-row first response REFUSES with
--      `search_shape_unverified` — at `numTotal > 0` and at `numTotal == 0` alike,
--      because a wrong argument position that answers zero is exactly the case the
--      gate's own boundary condition used to let through.
--
-- ── AND ONE REFUSAL THAT IS NOT ABOUT COVERAGE ──────────────────────────────
--
-- An item this client's auction search cannot tell apart from its variants is
-- refused BEFORE a query goes out, on both lanes. `GetAuctionItemInfo` has no
-- suffix return at all — its eighteen values are name, texture, count, quality,
-- canUse, level, levelColHeader, minBid, minIncrement, buyoutPrice, bidAmount,
-- highBidder, bidderFullName, owner, ownerFullName, saleStatus, itemId, hasAllInfo
-- — and every random-property suffix of an item shares one base id while every
-- caged battle pet is item 82800 with the species in the link
-- (`test_scanner.lua`'s `the_name_index_never_records_an_auction_rows_display_name`).
-- The modern house keys equippables by item level
-- and pets by species, which is why the item-key family exists at all. Buying a
-- different item than the one the player confirmed is worse than refusing, so this
-- refuses: `item_key_ambiguous`, generation-independent — for a suffix in the task's
-- key and for any variant its block names beside the key (`AHSearchVariantNamed`).
--
-- EVERY CLIENT CALL IS FEATURE-DETECTED AND CONTAINED. This file runs from a click
-- handler the client does not wrap and from inside the coordinator's own protected
-- span, so a raise here reaches Blizzard's frame dispatch. Reads go through
-- `BBB.ClientCall` (Constants.lua) or a local pcall; an absent API is an answer,
-- never an error.
local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Every one is `X or default` so a test can pin it and so a build that loads this
-- file twice keeps the first value (Constants.lua's stored-number rule).

-- The kill switch (D-H), read at CALL time, granting nothing: with it off every
-- request refuses `adapter_disabled` and the surfaces say so.
BBB.AH_SEARCH_ENABLED = BBB.AH_SEARCH_ENABLED ~= false

-- warcraft.wiki.gg/wiki/API_QueryAuctionItems: "the search string is limited to 63
-- bytes; a longer one might disconnect the player". BYTES, not characters — which
-- is why the localized fixtures exist at all: an ordinary ruRU or koKR item name
-- crosses this bound well before it crosses 63 characters.
BBB.AH_SEARCH_TEXT_MAX_BYTES = BBB.AH_SEARCH_TEXT_MAX_BYTES or 63

-- How many pages ONE request walks (about 200 legacy rows), and the hard ceiling on
-- everything a single task may walk in one auction-house visit however many times
-- the player presses "check more". Past the ceiling the surface says the listing is
-- larger than guided buying will walk and offers the auction house's own search.
BBB.AHC_MAX_PAGES = BBB.AHC_MAX_PAGES or 4
BBB.AHC_MAX_TOTAL_PAGES = BBB.AHC_MAX_TOTAL_PAGES or 20

-- How long an unresolved item name or item key is waited on before the request
-- refuses. Unknown -> wait -> refuse, NEVER guess: a name we invent queries for the
-- wrong thing and a commodity status we guess sends the wrong purchase API.
BBB.AHC_ITEM_INFO_WAIT = BBB.AHC_ITEM_INFO_WAIT or 3

-- The modern read cap per request, and how many `RequestMore*` calls one request
-- may spend. Each one is charged against the coordinator's rolling window, because
-- the throttled-message system counts them exactly as it counts a search.
BBB.AH_SEARCH_MAX_ROWS = BBB.AH_SEARCH_MAX_ROWS or 200
BBB.AH_SEARCH_MAX_REQUEST_MORE = BBB.AH_SEARCH_MAX_REQUEST_MORE or 2

-- The exact-integer bound every product formed here is guarded against. WoW's Lua
-- is doubles: `ECONOMY_PRICE_MAX_COPPER` is 10^12 and `ECONOMY_MAX_TASK_QTY` is
-- 10^6, so their product is 10^18 against 2^53 — three orders past the range in
-- which integer arithmetic is exact. Operational values sit far below it (the
-- Classic gold cap is 2^31-1, stacks are at most 200), so this is a guard rather
-- than a limit, and crossing it REFUSES rather than silently comparing wrongly.
BBB.MAX_EXACT_PRODUCT = BBB.MAX_EXACT_PRODUCT or 2 ^ 53

-- The item ids one id cannot address. A caged battle pet is auctioned as "Pet Cage"
-- and the species lives in the link, so this one id is thousands of different
-- animals with thousands of different prices.
BBB.AH_SEARCH_VARIANT_ITEM_IDS = BBB.AH_SEARCH_VARIANT_ITEM_IDS or { [82800] = true }

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- A reason outside these sets is a sentence no surface has. Published as ARRAYS
-- because the surfaces and the diagnostics iterate them.

local REFUSALS = {
    -- The client has not cached the item's name or key yet, and would not inside
    -- the wait. Distinct from "this item cannot be addressed": one is temporary.
    "item_info_unavailable",
    -- This client's auction search cannot tell this item apart from its variants.
    "item_key_ambiguous",
    -- The query shape on this (flavor, generation) has never returned a row we
    -- asked for, so a zero-row answer proves nothing about the market.
    "search_shape_unverified",
    -- The name does not fit the client's byte budget and the walk found nothing.
    "name_too_long_for_search",
    -- Every matching listing is the player's own.
    "own_auction_only",
    -- A number this file may not compute exactly, or a request with no item.
    "client_error",
    -- The kill switch, ours or the coordinator's.
    "adapter_disabled",
}
BBB.AH_SEARCH_REFUSALS = REFUSALS

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end

-- The coordinator's own readiness and cancellation words, which travel through this
-- file VERBATIM rather than being flattened into one of ours. `BBB:AHReadyText`
-- already has a sentence for each, and one home for "you are in combat" is what
-- stops the shopping surface minting a second way to say it.
local function coordinatorReason(self, reason)
    if type(reason) ~= "string" then return nil end
    for _, list in ipairs({ BBB.AHC_READY_REASONS, BBB.AHC_CANCEL_REASONS }) do
        for _, known in ipairs(list or {}) do
            if known == reason then return reason end
        end
    end
    return nil
end

-- What a surface is told when a request could not be issued: our own word where we
-- have one, the coordinator's where it does, and `adapter_disabled` only for a
-- refusal neither vocabulary spells.
local function refusalFor(self, reason)
    if REFUSAL_SET[reason] then return reason end
    return coordinatorReason(self, reason) or "adapter_disabled"
end

-- The coordinator's words for a search that LOST ITS SLOT: a newer search took it
-- (this file's one-at-a-time rule and the coordinator's band preemption both say
-- `task_changed`), the plan it served was replaced, or its surface went away.
local PREEMPTED = { task_changed = true, plan_replaced = true, surface_hidden = true }

--- Whether a refusal word says the search was pre-empted rather than answered or
--- refused. Nothing about the market, the item or the client is known from one: the
--- caller that lost the slot waits to be asked again, and starts no search of its own
--- from inside the callback, because that search would take the slot straight back
--- from the one that just took it.
function BBB:AHSearchPreempted(reason)
    return PREEMPTED[reason] == true
end

-- Why a task with rows was skipped anyway, and the distinction is the whole of
-- gate 2: `over_cap_only` is said of a WHOLE listing and `over_cap_in_sample` of a
-- subset. Reporting the first from the second is the false statement again.
BBB.AH_SEARCH_SKIP_REASONS = { "over_cap_only", "over_cap_in_sample" }

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

-- A protected read. Returns ok plus the first value, never a raise.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

local function positiveInt(value)
    local number = tonumber(value)
    if not number then return nil end
    if number ~= math.floor(number) then return nil end
    if number < 0 then return nil end
    return number
end

-- The frame clock, feature-detected in the order `Scanner.lua` uses it. A client
-- with neither answers 0, which makes every elapsed measurement zero — fail-OPEN on
-- pacing, so a clock we cannot read can never hold a player's button shut.
local function nowSeconds()
    local ok, value = guarded(_G.GetTimePreciseSec)
    if ok and type(value) == "number" then return value end
    ok, value = guarded(_G.GetTime)
    if ok and type(value) == "number" then return value end
    return 0
end

-- The longest prefix of `text` that is at most `maxBytes` bytes AND ends on a
-- codepoint boundary. The cut walks back off any continuation byte (0x80-0xBF).
--
-- A split sequence is not a cosmetic defect: the client matches bytes, a mangled
-- tail matches NOTHING, and the revalidation that follows then reports "listing
-- gone" for a listing sitting on the page in front of the player.
local function utf8SafePrefix(text, maxBytes)
    if type(text) ~= "string" or #text <= maxBytes then return text end
    local cut = maxBytes
    while cut > 0 do
        local nextByte = text:byte(cut + 1)
        if not (nextByte and nextByte >= 0x80 and nextByte <= 0xBF) then break end
        cut = cut - 1
    end
    return text:sub(1, cut)
end

-- The query text for an item name, and the ONE implementation of that rule here:
-- a UTF-8-complete prefix inside the client's byte budget, with `exactMatch` true
-- only when the WHOLE name fits — an exact match on a truncated name matches
-- nothing at all.
--
-- `name` is the client's own localized item name; the answer is
-- `{ text, bytes, exactMatch, truncated }`, or nil where there is no name to
-- query on.
function BBB:AHSearchQueryText(name)
    if type(name) ~= "string" or name == "" then return nil end
    local cap = math.max(1, math.floor(tonumber(BBB.AH_SEARCH_TEXT_MAX_BYTES) or 63))
    local fits = #name <= cap
    local text = fits and name or utf8SafePrefix(name, cap)
    return {
        text = text,
        bytes = #text,
        exactMatch = fits,
        truncated = not fits,
    }
end

-- ── Item identity ───────────────────────────────────────────────────────────

-- Whichever spelling of the item-info read this client publishes. `Names.lua`'s
-- probe, restated: the bare global is a CVar-gated deprecation alias on current
-- builds and Blizzard's own TOC says the shim retires, so the namespaced form is
-- asked for first.
local function itemInfoFn()
    local ns = _G.C_Item
    if type(ns) == "table" and callable(ns.GetItemInfo) then return ns.GetItemInfo end
    if callable(_G.GetItemInfo) then return _G.GetItemInfo end
    return nil
end

-- The client's own localized name for the item `itemId` names, or nil while it is
-- uncached.
function BBB:AHSearchItemName(itemId)
    local id = tonumber(itemId)
    if not id then return nil end
    local fn = itemInfoFn()
    if not fn then return nil end
    local ok, name = pcall(fn, id)
    if not ok or type(name) ~= "string" or name == "" then return nil end
    return name
end

-- Ask the client to load an item's data through the ONE loader that exists for it:
-- `C_Item.RequestLoadItemDataByID`. Feature-detected, and an absent one means "no way
-- to ask" rather than an error — the wait below still expires and the request still
-- refuses honestly, which is why there is no second arm here. The bare
-- `GetItemInfo` read `AHSearchItemName` already takes has the same cache-priming side
-- effect on the clients that lack the namespace, so nothing is left unrequested; it
-- is simply not a request this function makes, and the caller is told so by `false`.
local function requestItemData(itemId)
    local ns = _G.C_Item
    if type(ns) == "table" and callable(ns.RequestLoadItemDataByID) then
        pcall(ns.RequestLoadItemDataByID, itemId)
        return true
    end
    return false
end

-- Whether a task's own `variant` block names a variant of its item. Every field the
-- wire admits there names one — a random suffix, an item level, a pet species, a
-- bonus list (Bridge.lua's WORKFLOW_VARIANT_SPEC) — and this lane addresses an item
-- by its id alone on both houses, so any of them is a variant it cannot tell apart.
-- A zero or an empty list is the wire's "none"; a value this reader cannot read is
-- a name it cannot address, so it counts as one.
--
-- Published because the buy lane's check 4a asks the same question of the same
-- block: one rule is what keeps the two lanes from disagreeing about it.
function BBB:AHSearchVariantNamed(variant)
    if variant == nil then return false end
    if type(variant) ~= "table" then return true end
    for _, value in pairs(variant) do
        if type(value) == "table" then
            if next(value) ~= nil then return true end
        elseif tonumber(value) ~= 0 then
            return true
        end
    end
    return false
end

-- Whether this task's item can be addressed unambiguously by an auction search at
-- all, asked BEFORE any query on both generations.
--
-- Generation-independent on purpose. §9.3's legacy step 5 walked the whole
-- mechanism and found none: the row read carries no suffix, the base name is
-- shared by every variant by construction, and `exactMatch` on the base name
-- misses every suffixed row while `false` returns them undifferentiated. The
-- modern house keys the same items by item level and by battle-pet species. So one
-- rule, one word, both lanes.
--
-- Reads the `request` and answers whether the item can be addressed, with the
-- refusal word where it cannot.
function BBB:AHSearchIdentityRefusal(request)
    if type(request) ~= "table" then return false, "client_error" end
    local itemId = tonumber(request.itemId)
    if not itemId or itemId <= 0 or itemId ~= math.floor(itemId) then
        return false, "client_error"
    end
    -- A zero suffix is the wire's "no suffix", carried by every ordinary shopping
    -- row: refusing on it would refuse the whole list.
    local suffix = tonumber(request.suffixId)
    if suffix and suffix ~= 0 then return false, "item_key_ambiguous" end
    -- The block's own `variant` beside an unsuffixed key names one variant as surely
    -- as a suffixed key does. Worst where the name is too long for an exact match:
    -- the walk then ranks every variant under the one id together.
    if BBB:AHSearchVariantNamed(request.variant) then
        return false, "item_key_ambiguous"
    end
    local variants = BBB.AH_SEARCH_VARIANT_ITEM_IDS
    if type(variants) == "table" and variants[itemId] then
        return false, "item_key_ambiguous"
    end
    return true, nil
end

-- ── The shape proof (§9.3 steps 9 and 9a) ───────────────────────────────────
--
-- DERIVED FIRST, RECORDED SECOND, and the derivation is the interesting half: the
-- legacy query shape is proven on an install whose own crawl ships there, because
-- that crawl has been issuing `QueryAuctionItems` with these argument positions
-- against this client build for a year. `BBB.IsAuctionHouseScannable` is published
-- by `Scanner.lua` and by nothing else, so its presence answers "does this install
-- carry the crawl" without asking which flavor this is — the same rule
-- `Constants.lua`'s discriminator ladder follows one rung up.
--
-- Everywhere else the proof has to be EARNED: one search in this install returning
-- at least one row matching the id it asked for, recorded once per
-- (flavor, generation) in `db.global.shopping.shapeProven`. Until then every
-- zero-row response refuses rather than reporting an empty market.
local function shapeKey(self, generation)
    local flavorKey = "unplaced"
    local ok, value = guarded(self.ActionFlavorKey, self)
    if ok and type(value) == "string" then flavorKey = value end
    return flavorKey .. "/" .. tostring(generation or "unknown")
end

local sessionShapeProofs = {}

local function shapeStore(self)
    local ok, store = guarded(self.GlobalTable, self, "shopping")
    if not ok or type(store) ~= "table" then return nil end
    if type(store.shapeProven) ~= "table" then store.shapeProven = {} end
    return store.shapeProven
end

-- Whether a definitive "sold out" may be spoken on this flavor and the
-- `generation` named.
function BBB:AHSearchShapeProven(generation)
    -- SCOPED TO THE GENERATION THE CRAWL ACTUALLY RUNS ON. The derivation is "our own
    -- sweep has been issuing these argument positions here", which says nothing at
    -- all about the other auction house — and a realm that has rolled over answers
    -- false from the same predicate, which is the right answer twice over.
    if generation == "legacy" then
        local ok, scannable = guarded(self.IsAuctionHouseScannable, self)
        if ok and scannable == true then return true end
    end
    local key = shapeKey(self, generation)
    if sessionShapeProofs[key] then return true end
    local store = shapeStore(self)
    return (store and store[key]) == true
end

-- Record that this install's query shape, on the `generation` named, answered with
-- a row we asked for.
function BBB:AHSearchRecordShapeProof(generation)
    local key = shapeKey(self, generation)
    sessionShapeProofs[key] = true
    local store = shapeStore(self)
    if store then store[key] = true end
    return true
end

-- ── The account's own listings (§9.3 step 10a) ──────────────────────────────
--
-- READ LOCALLY AND NEVER GATED ON THE CHARACTERS LANE'S CONSENT: this is a display
-- and ranking decision about rows already on the player's screen, not a capture.
-- On legacy, `PlaceAuctionBid` against your own auction is refused by the client
-- with no documented success or failure event, so an own row that reached the buy
-- path would close its observation window at `unknown` — a money-adjacent record
-- for an action that never started.
local function ownNames(self)
    local names = {}
    local player = BBB:GetPlayerName()
    if type(player) == "string" and player ~= "" then
        names[player:lower()] = true
    end
    local db = self.db
    local roster = db and db.global and db.global.characters
    if type(roster) ~= "table" then return names end
    local regionOk, region = guarded(self.GetUploadRegionKey, self)
    if not regionOk then region = nil end
    local realmOk, realm = guarded(self.GetUploadRealmName, self)
    if not realmOk then realm = nil end
    if type(region) ~= "string" or type(realm) ~= "string" then return names end
    local prefix = region .. "/" .. realm .. "/"
    for key in pairs(roster) do
        if type(key) == "string" and key:sub(1, #prefix) == prefix then
            local name = key:sub(#prefix + 1)
            -- A character name is unique per realm whichever faction it plays, so
            -- the realm prefix is the whole scope this needs.
            if name ~= "" then names[name:lower()] = true end
        end
    end
    return names
end

-- Whether one seller string names this account. Both spellings are compared: a
-- Classic row carries a bare name, and a connected-realm one carries `Name-Realm`.
local function isOwnSeller(names, seller)
    if type(seller) ~= "string" or seller == "" then return false end
    local lowered = seller:lower()
    if names[lowered] then return true end
    local bare = lowered:match("^([^%-]+)%-")
    return bare ~= nil and names[bare] == true
end

-- ── Ranking (both generations) ──────────────────────────────────────────────
--
-- COMPARED IN TOTAL SPACE WITH NO DIVISION, so rounding can never admit a row above
-- the cap and two rows with the same unit price at different stack sizes cannot
-- come to disagree about which is cheaper. `a.buyout * b.count < b.buyout * a.count`
-- is exact while both products stay inside the double's integer range, which is
-- what `MAX_EXACT_PRODUCT` is for.
--
-- The order is total, not merely sufficient: `table.sort` is unstable, so a
-- comparator that called two distinct rows equal would return a different list for a
-- different input order — and the whole point of a ranked buy list is that the same
-- market ranks the same way every time. The last tie-break is therefore an
-- INTRINSIC row property (`auctionId`, else the page coordinates), never the input
-- index.
--
-- TWO DOMAINS, ONE NUMBER, so the fallback is NAMESPACED BELOW ZERO. Auction ids and
-- page coordinates are unrelated spaces, and the modern read is where they meet: a
-- row whose `auctionID` did not read answers nil there while its neighbours on the
-- same page read fine, so a row at page 0 index 5 and a row whose id IS 5 used to
-- produce the same key and the comparator called them equal. Real ids are
-- non-negative; the offset puts every synthetic key underneath all of them while
-- keeping page order inside the synthetic domain, so the order stays total AND the
-- pages still rank in the order they were read.
local SYNTHETIC_ORDER_BASE = -1e12

local function orderKey(entry, index)
    local auctionId = tonumber(entry.auctionId)
    if auctionId and auctionId >= 0 then return auctionId end
    local page = tonumber(entry.page) or 0
    local onPage = tonumber(entry.indexOnPage) or index
    return SYNTHETIC_ORDER_BASE + page * 100000 + onPage
end

local function productSafe(a, b)
    local ceiling = tonumber(BBB.MAX_EXACT_PRODUCT) or 2 ^ 53
    local left, right = tonumber(a) or 0, tonumber(b) or 0
    if left < 0 or right < 0 then return false end
    if left == 0 or right == 0 then return true end
    return left <= ceiling / right
end

-- Rank the eligible rows of one search and separate the ones above the cap.
--
-- Over-cap rows are RETAINED AND MARKED rather than dropped: they are attributable
-- to the current validated task and bounded to the current auction-house response,
-- so section 4.2 permits them, and they are what makes a cap legible instead of
-- mysterious.
--
-- `rows` is the read rows, own rows included, and `opts` is `{ capCopper, qty,
-- maxTotalCopper }`, `qty` the quantity still wanted. The answer is the eligible rows
-- ranked cheapest first, the over-cap rows beside them, and — where a product could
-- not be formed exactly — the refusal word instead of both.
--
-- `maxTotalCopper` is a plan's ceiling on the WHOLE purchase, which the buy lane
-- refuses past (AHBuy.lua check 8). A stack whose buyout breaks it is over the cap
-- however cheap each unit is, so it ranks with the over-cap rows, marked
-- `overCeiling`, rather than being armed for a press that must refuse it. A commodity
-- row is a price tier, not a purchase: what the purchase pays is the FILL, the wanted
-- units swept across the tiers at or under the cap cheapest first (AHBuy.lua's
-- `solveCommodityFill`), so the ceiling holds against that fill instead.
function BBB:AHSearchRank(rows, opts)
    opts = opts or {}
    local cap = tonumber(opts.capCopper)
    local ceiling = tonumber(opts.maxTotalCopper)
    local wanted = math.max(0, tonumber(opts.qty) or 0)
    local eligible, overCap = {}, {}
    for index, entry in ipairs(rows or {}) do
        local count = tonumber(entry.count) or 0
        local buyout = tonumber(entry.buyoutCopper)
        if entry.own or entry.bidOnly or not buyout or buyout <= 0 or count <= 0 then
            -- Not rankable: own rows are never armed, bid-only rows are not what
            -- guided buying buys, and a row we could not read is dropped rather
            -- than defaulted.
            entry.eligible = false
        else
            if cap and not productSafe(cap, count) then return nil, nil, "client_error" end
            entry.order = orderKey(entry, index)
            local overUnit = cap ~= nil and buyout > cap * count
            local overCeiling = ceiling ~= nil and entry.commodity ~= true
                and buyout > ceiling
            entry.overCeiling = (overCeiling and not overUnit) or nil
            if overUnit or overCeiling then
                entry.overCap = true
                overCap[#overCap + 1] = entry
            else
                entry.overCap = false
                eligible[#eligible + 1] = entry
            end
        end
    end
    -- ONE CHECK FOR EVERY CROSS-PRODUCT THE COMPARATOR WILL FORM. The largest
    -- buyout against the largest count bounds all of them, so the guard costs a
    -- linear pass rather than the quadratic one a per-pair check would — which on a
    -- five-hundred-row turn is a quarter of a million multiplications inside a
    -- click handler.
    local maxBuyout, maxCount = 0, 0
    for _, entry in ipairs(eligible) do
        if entry.buyoutCopper > maxBuyout then maxBuyout = entry.buyoutCopper end
        if entry.count > maxCount then maxCount = entry.count end
    end
    for _, entry in ipairs(overCap) do
        if entry.buyoutCopper > maxBuyout then maxBuyout = entry.buyoutCopper end
        if entry.count > maxCount then maxCount = entry.count end
    end
    if not productSafe(maxBuyout, maxCount) then return nil, nil, "client_error" end
    local function fills(entry)
        return wanted > 0 and (tonumber(entry.count) or 0) >= wanted
    end
    table.sort(eligible, function(a, b)
        local left = a.buyoutCopper * b.count
        local right = b.buyoutCopper * a.count
        if left ~= right then return left < right end
        local aFills, bFills = fills(a), fills(b)
        if aFills ~= bFills then return aFills end
        if aFills then
            -- Both fill the remaining quantity: the smallest total wins, which is
            -- the least over-delivery the player pays for.
            if a.buyoutCopper ~= b.buyoutCopper then
                return a.buyoutCopper < b.buyoutCopper
            end
        elseif a.count ~= b.count then
            -- Neither fills it: the one that gets closest wins.
            return a.count > b.count
        end
        return a.order < b.order
    end)
    -- THE COMMODITY FILL AGAINST THE CEILING. Over the tiers read, the fill is the
    -- least the lane's own can cost: the lane sweeps these tiers and any the read did
    -- not reach, cheapest first, for the same units. A fill past the ceiling is one
    -- no press can pay, so every tier ranks over the cap with it, marked, and nothing
    -- arms. A tier's buyout is its unit times its quantity exactly (the reader forms
    -- it that way), so the division is exact.
    if ceiling ~= nil then
        local left = wanted > 0 and wanted or math.huge
        local fill, tiers = 0, {}
        for _, entry in ipairs(eligible) do
            if entry.commodity == true then
                tiers[#tiers + 1] = entry
                if left > 0 then
                    local take = math.min(entry.count, left)
                    fill = fill + (entry.buyoutCopper / entry.count) * take
                    left = left - take
                end
            end
        end
        if #tiers > 0 and fill > ceiling then
            local kept = {}
            for _, entry in ipairs(eligible) do
                if entry.commodity == true then
                    entry.overCap, entry.overCeiling = true, true
                    overCap[#overCap + 1] = entry
                else
                    kept[#kept + 1] = entry
                end
            end
            eligible = kept
        end
    end
    table.sort(overCap, function(a, b)
        local left = a.buyoutCopper * b.count
        local right = b.buyoutCopper * a.count
        if left ~= right then return left < right end
        return a.order < b.order
    end)
    for _, entry in ipairs(eligible) do entry.eligible = true end
    for _, entry in ipairs(overCap) do entry.eligible = false end
    return eligible, overCap, nil
end

-- ── Sentences ───────────────────────────────────────────────────────────────
--
-- Resolved at CALL time, one home each, because the shopping, auctioning and
-- cancel surfaces all explain the same outcomes and three homes is how a player
-- comes to believe two of them are different states.

-- The player-facing sentence for a refusal. `reason` is a member of
-- `BBB.AH_SEARCH_REFUSALS`.
function BBB:AHSearchRefusalText(reason)
    if reason == "item_info_unavailable" then
        return BBB.LocaleLabel("AH_SEARCH_ITEM_INFO_UNAVAILABLE",
            "the game has not loaded this item yet; try again in a moment")
    elseif reason == "item_key_ambiguous" then
        return BBB.LocaleLabel("AH_SEARCH_ITEM_KEY_AMBIGUOUS",
            "the auction house search cannot tell this item's"
            .. " variants apart; use the auction house window")
    elseif reason == "search_shape_unverified" then
        return BBB.LocaleLabel("AH_SEARCH_SHAPE_UNVERIFIED",
            "the auction house answered in a way this addon has not"
            .. " seen before; use the auction house's own search")
    elseif reason == "name_too_long_for_search" then
        return BBB.LocaleLabel("AH_SEARCH_NAME_TOO_LONG",
            "this item's name is too long to search for from"
            .. " here; try the auction house's own search")
    elseif reason == "own_auction_only" then
        return BBB.LocaleLabel("AH_SEARCH_OWN_ONLY",
            "every listing for this item is your own")
    elseif reason == "client_error" then
        return BBB.LocaleLabel("AH_SEARCH_CLIENT_ERROR",
            "the game answered with numbers this addon cannot compare exactly")
    elseif reason == "adapter_disabled" then
        return BBB.LocaleLabel("AH_SEARCH_DISABLED",
            "auction-house searching is switched off")
    end
    return nil
end

-- How much of the listing this result actually read, said as weakly as the
-- evidence allows, out of the `result` a search answered with.
function BBB:AHSearchCoverageText(result)
    if type(result) ~= "table" then return nil end
    local read = tonumber(result.rowsRead) or 0
    -- One row gets its own words: "all 1 listings" and "the first 1 listings" read as
    -- a broken sentence on the surface a player buys from.
    if result.whole then
        if read == 1 then
            return BBB.LocaleLabel("AH_SEARCH_CHECKED_ONLY_ONE", "checked the only listing")
        end
        return BBB.FormatLabel("AH_SEARCH_CHECKED_ALL", "checked all %d listings", read)
    end
    if result.totalTrusted and result.numTotal then
        return BBB.FormatLabel("AH_SEARCH_CHECKED_OF", "checked %d of %d listings",
            read, result.numTotal)
    end
    if read == 1 then
        return BBB.LocaleLabel("AH_SEARCH_CHECKED_FIRST_ONE", "checked the first listing")
    end
    return BBB.FormatLabel("AH_SEARCH_CHECKED_SOME", "checked the first %d listings", read)
end

-- The outcome sentence for a search that found no row at or below the cap, or nil
-- where this result may not make that claim at all.
--
-- The bid-only count TRAVELS WITH IT because "nothing at or below your cap" is a
-- partial truth while the item is demonstrably on the auction house — a common
-- case on Classic realms, where a seller posting bid-only is posting to a market
-- guided buying does not buy in. Reads the `result` a search answered with.
function BBB:AHSearchOutcomeText(result)
    if type(result) ~= "table" then return nil end
    if not result.soldOut then return nil end
    local bidOnly = tonumber(result.bidOnlyCount) or 0
    if bidOnly == 1 then
        return BBB.FormatLabel("AH_SEARCH_SOLD_OUT_BID_ONLY_ONE",
            "nothing at or below your max price (%d bid-only"
            .. " listing not shown; guided buying buys at buyout)", bidOnly)
    end
    if bidOnly > 0 then
        return BBB.FormatLabel("AH_SEARCH_SOLD_OUT_BID_ONLY",
            "nothing at or below your max price (%d bid-only"
            .. " listings not shown; guided buying buys at buyout)", bidOnly)
    end
    return BBB.LocaleLabel("AH_SEARCH_SOLD_OUT",
        "nothing at or below your max price right now")
end

-- ── Session state ───────────────────────────────────────────────────────────
--
-- Per session, never saved beyond the shape proof above. One search at a time, which
-- mirrors the coordinator's own single-slot model: there is one query slot on the
-- legacy client and one in-flight request in the coordinator, so a second concurrent
-- search here would have nothing to run on.
local active = nil           -- the search in flight, or nil
local lastResult = nil       -- what the last completed search produced
local pageLedger = {}        -- pages spent per task identity THIS VISIT
local visitSpendSeen = 0     -- the coordinator's visit counter, last time we looked
local visitEpochSeen = nil   -- and its epoch, which changes when the visit does
local infoFrame = nil        -- the item-info wait's own frame
local infoWaiters = {}       -- itemId -> the search waiting on it
local infoArmed = false

-- The coordinator's view of the visit, read rather than heard. A published
-- predicate is a POLL, so the teardown happens where the value is consumed — the
-- shape `Bridge.currentBucket` already uses for an expiring bucket, and the reason
-- this file needs no event registration of its own for the visit at all.
local function settleVisit(self)
    local ok, state = guarded(self.AHCoordinatorState, self)
    if not ok or type(state) ~= "table" then return end
    -- THE EPOCH IS THE SIGNAL, and it is the only one available on every flavor: the
    -- coordinator bumps it on every `AUCTION_HOUSE_SHOW`, on the end of a visit it
    -- can see, and on a generation change. It cannot see the CLOSE on the three
    -- flavors where `Scanner.lua` owns that event (a surface registering it there
    -- would silently replace the crawl teardown), so an allowance is renewed at the
    -- next visit rather than at the end of the last one — which is the same moment
    -- from the player's side and needs no second registration to observe.
    local epoch = tonumber(state.epoch) or 0
    local spent = tonumber(state.visitSearches) or 0
    if epoch ~= visitEpochSeen or spent < visitSpendSeen
        or state.auctionHouseOpen == false then
        pageLedger = {}
    end
    visitEpochSeen = epoch
    visitSpendSeen = spent
end

-- Whose page allowance a request spends: the one a caller names (`pageIdentity`),
-- else its task's, else its item's. A caller that searches MANY items under one task
-- names each item's own, because under the task's one allowance every item past the
-- ceiling read nothing at all — the cancel sweep's twenty-first page onward.
local function taskIdentity(request)
    if type(request.pageIdentity) == "string" and request.pageIdentity ~= "" then
        return request.pageIdentity
    end
    if type(request.taskUid) == "string" and request.taskUid ~= "" then
        return request.taskUid
    end
    return "item:" .. tostring(request.itemId)
end

local function pagesSpent(identity)
    return tonumber(pageLedger[identity]) or 0
end

local function spendPage(identity)
    pageLedger[identity] = pagesSpent(identity) + 1
end

-- ── The item-info wait ──────────────────────────────────────────────────────
--
-- ARMED ONLY WHILE A SEARCH IS WAITING, which is the coordinator's own rule for its
-- completion events and holds here for the same reason: no callback outlives its
-- request, and the cheapest way to keep that rule is to leave nothing registered in
-- between. The frame is built on the FIRST wait rather than at load, so a session
-- that never searches gains no frame at all.
--
-- THE EVENT IS AN ACCELERATOR; THE DEADLINE IS THE GUARANTEE. A client that
-- publishes neither event still refuses honestly when the wait expires, which is
-- why the registrations are individually protected and their failure is not one.
local INFO_EVENTS = { "GET_ITEM_INFO_RECEIVED", "ITEM_KEY_ITEM_INFO_RECEIVED" }

local resolveInfoWait

local function disarmInfoEvents()
    if not infoArmed or not infoFrame then return end
    if not callable(infoFrame.UnregisterEvent) then return end
    for _, event in ipairs(INFO_EVENTS) do
        pcall(infoFrame.UnregisterEvent, infoFrame, event)
    end
    infoArmed = false
end

local function armInfoEvents(self)
    if infoArmed then return end
    if not infoFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, event, ...)
            pcall(resolveInfoWait, self, event, ...)
        end)
        infoFrame = frame
    end
    if not callable(infoFrame.RegisterEvent) then return end
    for _, event in ipairs(INFO_EVENTS) do
        -- One pcall PER registration: a client that publishes one of the two raises
        -- on the other, and a single protected block would lose the survivor.
        pcall(infoFrame.RegisterEvent, infoFrame, event)
    end
    infoArmed = true
end

local function clearWait(search)
    for id, waiter in pairs(infoWaiters) do
        if waiter == search then infoWaiters[id] = nil end
    end
    -- `next` states "is this table empty" directly; the loop that broke on its first
    -- iteration said the same thing and read as a walk.
    if next(infoWaiters) == nil then disarmInfoEvents() end
end

-- ── Completion ──────────────────────────────────────────────────────────────

local function finish(self, search, ok, result, reason)
    if search.done then return end
    search.done = true
    clearWait(search)
    if active == search then active = nil end
    if ok then
        lastResult = result
    else
        -- A refused search leaves NO result behind: a surface reading the last one
        -- would render live listing values against a search that did not happen.
        lastResult = nil
    end
    if callable(search.onDone) then
        pcall(search.onDone, ok, result, reason)
    end
end

-- ── Result assembly, shared by both lanes ───────────────────────────────────

-- Did the sort actually take? A cheap in-client check rather than a promise, taken
-- over the evidence that could DISPROVE it: every priced row read from the frame, in
-- the order read — ours and every same-named neighbour's alike, since the pinned sort
-- orders the whole list the query answered — its unit price never falling, compared
-- in total space so a 20-stack at the same unit price as a single is not a fall.
--
-- A CHECK THAT COMPARED NOTHING CONFIRMS NOTHING. Judged on our item's rows alone, a
-- single row "confirmed" the sort and a partial walk then spoke for the whole market.
-- So the reads fold each priced row in as they go (no row table is kept for it), every
-- comparison is counted, and a walk that read one priced row cannot tell: it reports
-- what it read rather than a market it never saw.
local function resetSortEvidence(search)
    search.sortLastBuyout, search.sortLastCount = nil, nil
    search.sortCompared, search.sortBroken = 0, false
end

local function noteSortEvidence(search, buyout, count)
    buyout, count = tonumber(buyout), tonumber(count)
    if not buyout or not count or buyout <= 0 or count <= 0 then return end
    local lastBuyout, lastCount = search.sortLastBuyout, search.sortLastCount
    if lastBuyout ~= nil then
        if not productSafe(lastBuyout, count) or not productSafe(buyout, lastCount)
            or buyout * lastCount < lastBuyout * count then
            search.sortBroken = true
        else
            search.sortCompared = (tonumber(search.sortCompared) or 0) + 1
        end
    end
    search.sortLastBuyout, search.sortLastCount = buyout, count
end

local function sortConfirmed(search)
    return search.sortBroken ~= true and (tonumber(search.sortCompared) or 0) > 0
end

local function completeSearch(self, search)
    local rows = search.rows
    local matched = search.matched

    -- TWO REFUSALS FOR ONE OBSERVATION, and the ORDER between them is a decision
    -- rather than an accident. Both can be true at once on an install that has never
    -- proven its query shape AND had to cut the item's name, and the more specific
    -- cause goes first: a name we could not send whole explains an empty answer
    -- without impugning the client's query shape at all, while "the auction house
    -- answered in a way this addon has not seen before" sends a player whose real
    -- problem is a 74-byte name to the wrong remedy.
    --
    -- The long-name arm needs the walk UNEXHAUSTED (§9.3 step 11): a cut name whose
    -- whole result set fit inside the window has told us about the market instead.
    if matched == 0 and search.truncated and not search.exhausted then
        return finish(self, search, false, nil, "name_too_long_for_search")
    end
    -- The shape gate, asked BEFORE anything is said about the market. Zero matching
    -- rows from an install whose query shape has never been proven is a statement
    -- about our query, not about the auction house — at `numTotal > 0` and at
    -- `numTotal == 0` alike.
    if matched == 0 and not search.shapeProven then
        return finish(self, search, false, nil, "search_shape_unverified")
    end
    if matched > 0 then self:AHSearchRecordShapeProof(search.generation) end

    -- Every matching row is the player's own. Refused rather than reported empty:
    -- the item IS on the auction house, and a surface saying otherwise is wrong in
    -- the direction that costs the player a sale.
    if matched > 0 and search.ownCount == matched then
        return finish(self, search, false, nil, "own_auction_only")
    end

    local eligible, overCap, rankReason = self:AHSearchRank(rows, {
        capCopper = search.capCopper, qty = search.qty,
        maxTotalCopper = search.maxTotalCopper,
    })
    if rankReason then return finish(self, search, false, nil, rankReason) end

    local numTotal = search.numTotal
    -- `numTotal`'s scope is [H]. Absent, non-integral or SMALLER than what we
    -- actually read are all one answer: it is not a number a sentence may quote.
    local totalTrusted = numTotal ~= nil and numTotal >= search.rowsRead
    local sorted = search.sortPinned and sortConfirmed(search)
    local whole
    if search.generation == "modern" then
        whole = search.hasFullResults == true
    else
        whole = totalTrusted and search.rowsRead >= numTotal
    end
    -- WHEN MAY A SUBSET SPEAK FOR THE MARKET? Only when the rows it read are the
    -- CHEAPEST rows and it found some of our item among them: with the sort pinned
    -- and confirmed to have taken, everything past the window is dearer than
    -- everything inside it, so "nothing at or below your cap" is true of the whole
    -- listing even though we read part of it. A sample that matched NOTHING proves
    -- nothing at all — our item may simply sit past the window — which is §9.3
    -- step 8's second clause and the reason `matched > 0` is in this condition.
    --
    -- A PLAN'S CEILING BREAKS THAT ORDER. The sort ranks by what each unit costs, the
    -- ceiling rules a stack out by what the whole stack costs, so a smaller stack past
    -- the window — dearer each, cheaper in all — can still fit both. A sample holding
    -- a row the ceiling alone ruled out says nothing of the rows it did not read.
    local ceilingRuledOut = false
    for _, entry in ipairs(overCap) do
        if entry.overCeiling then
            ceilingRuledOut = true
            break
        end
    end
    local sampleSpeaksForTheMarket = search.sortPinned and sorted and search.matched > 0
        and not ceilingRuledOut
    local soldOut = #eligible == 0 and search.shapeProven
        and (whole or sampleSpeaksForTheMarket)

    local result = {
        generation = search.generation,
        itemId = search.itemId,
        commodity = search.commodity or false,
        rows = eligible,
        overCap = overCap,
        matched = matched,
        rowsRead = search.rowsRead,
        numTotal = totalTrusted and numTotal or nil,
        totalTrusted = totalTrusted,
        whole = whole and true or false,
        sortPinned = search.sortPinned or false,
        sortConfirmed = sorted and true or false,
        shapeProven = search.shapeProven and true or false,
        soldOut = soldOut and true or false,
        ownCount = search.ownCount,
        bidOnlyCount = search.bidOnlyCount,
        droppedRows = search.droppedRows,
        pagesRead = search.pagesRead,
        pagesSpent = pagesSpent(search.identity),
        canCheckMore = (not whole)
            and pagesSpent(search.identity) < math.max(1, math.floor(
                tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20)),
        skipReason = nil,
        truncatedName = search.truncated or false,
        queryText = search.queryText,
        exactMatch = search.exactMatch,
    }
    if #eligible == 0 and #overCap > 0 then
        -- The sample/listing distinction, one word apart, and the weaker word is the
        -- default: only a whole listing may say "over your cap" of the market.
        result.skipReason = whole and "over_cap_only" or "over_cap_in_sample"
    end
    result.coverageText = self:AHSearchCoverageText(result)
    result.outcomeText = self:AHSearchOutcomeText(result)
    return finish(self, search, true, result, nil)
end

-- ── The legacy lane ─────────────────────────────────────────────────────────

-- The sort pin, and it is the call this repo ALREADY ships
-- (`Scanner.lua`'s `pinListSort`): `SortAuctionSetSort` sets the criteria the NEXT query
-- carries, which is exactly what a targeted search needs, while
-- `SortAuctionApplySort` re-sorts the frame the player is reading and is forbidden
-- there for that reason. Honours the owner knob `BBB.SCAN_PIN_SORT` and is
-- contained through `BBB.ClientCall`, so an absent global is an answer.
local SORT_PIN_ARGS = { "list", "unitprice", false }

local function pinSort(self)
    if BBB.SCAN_PIN_SORT == false then return false end
    if not callable(_G.SortAuctionSetSort) then return false end
    local ok = BBB.ClientCallAll(_G.SortAuctionSetSort,
        SORT_PIN_ARGS[1], SORT_PIN_ARGS[2], SORT_PIN_ARGS[3])
    return ok and true or false
end

-- The item id a legacy row is really for. Position 17 first; the link's item string
-- as the fallback. A caged pet's link is `|Hbattlepet:` and parses to NIL here,
-- which is the right answer: that row is not the item we asked for and the id it
-- shares with thousands of others has already refused above.
local function legacyRowItemId(index)
    local ok, values = pcall(function()
        return { _G.GetAuctionItemInfo("list", index) }
    end)
    if not ok then return nil, nil end
    local info = values
    local id = tonumber(info[17])
    if not id then
        local linkOk, link = guarded(_G.GetAuctionItemLink, "list", index)
        if linkOk and type(link) == "string" then
            id = tonumber(link:match("|Hitem:(%d+)")) or tonumber(link:match("item:(%d+)"))
        end
    end
    return id, info
end

local function readLegacyPage(self, search)
    local numBatch, numTotal = 0, nil
    local ok, batch, total = pcall(_G.GetNumAuctionItems, "list")
    if ok then
        numBatch = tonumber(batch) or 0
        numTotal = positiveInt(total)
    end
    search.numTotal = numTotal
    local budgetMs = 2
    local stateOk, state = guarded(self.AHCoordinatorState, self)
    if stateOk and type(state) == "table" then
        budgetMs = math.max(0, tonumber(state.workBudgetMs) or 2)
    end
    local startedAt = nowSeconds()
    local names = search.ownNames
    local read = 0
    for index = 1, numBatch do
        local id, info = legacyRowItemId(index)
        read = read + 1
        -- Every row the frame holds is evidence about the sort, ours or not.
        if info then noteSortEvidence(search, info[10], info[3]) end
        if id == search.itemId and info then
            local buyout = tonumber(info[10]) or 0
            local entry = {
                itemId = id,
                name = info[1],
                count = tonumber(info[3]) or 1,
                buyoutCopper = buyout,
                bidCopper = tonumber(info[8]) or 0,
                seller = info[15] or info[14],
                saleStatus = tonumber(info[16]) or 0,
                hasAllInfo = info[18] ~= false,
                page = search.page,
                indexOnPage = index,
                bidOnly = buyout <= 0,
                own = false,
            }
            entry.own = isOwnSeller(names, entry.seller)
            search.matched = search.matched + 1
            if entry.own then
                search.ownCount = search.ownCount + 1
            elseif entry.bidOnly then
                search.bidOnlyCount = search.bidOnlyCount + 1
            end
            search.rows[#search.rows + 1] = entry
        end
        -- THE WORK BUDGET IS ENFORCED HERE AND NOWHERE ELSE. The coordinator
        -- publishes the number and measures what the read cost, because only the
        -- code walking the rows can stop between two of them. A read that stopped
        -- early is RECORDED, so nothing downstream reports a partial page as the
        -- market.
        if budgetMs > 0 and (nowSeconds() - startedAt) * 1000 >= budgetMs
            and index < numBatch then
            search.budgetStopped = true
            break
        end
    end
    -- `rowsRead` is the number of rows read FROM THE FRAME, not the number surviving
    -- the client-side id filter. Under the other reading `rowsRead == numTotal` is
    -- unreachable for any name matching more than one item, and the sold-out
    -- sentence could never render at all.
    search.rowsRead = search.rowsRead + read
    return search.rows
end

local function issueLegacyPage(self, search)
    local ceiling = math.max(1, math.floor(tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20))
    if pagesSpent(search.identity) >= ceiling then
        search.exhausted = false
        return completeSearch(self, search)
    end
    local spec = {
        band = search.band,
        family = search.family,
        runToken = search.runToken,
        name = search.queryText,
        exactMatch = search.exactMatch,
        page = search.page,
        -- The adapter owns the paging retry, so the coordinator's own one-shot
        -- deferral is declined here rather than firing beside it: two re-arms for
        -- one page is two queries for one page.
        __deferredOnce = true,
        issue = function(request)
            search.sortPinned = pinSort(self) or search.sortPinned
            _G.QueryAuctionItems(request.name, nil, nil, request.page, nil, nil,
                false, request.exactMatch, nil)
        end,
        read = function() return readLegacyPage(self, search) end,
        onDone = function(ok, _rows, reason)
            if search.done then return end
            if not ok then
                if search.pagesRead > 0 then
                    -- A page we never got is coverage we do not have, and the
                    -- coverage sentence already says so. Report what was read.
                    search.exhausted = false
                    return completeSearch(self, search)
                end
                return finish(self, search, false, nil,
                    refusalFor(self, reason))
            end
            search.pagesRead = search.pagesRead + 1
            spendPage(search.identity)
            -- The FIRST response is the one the shape gate is about.
            if search.pagesRead == 1 and search.matched > 0 then
                search.shapeProven = true
            end
            local total = search.numTotal
            local exhausted = total ~= nil and search.rowsRead >= total
            search.exhausted = exhausted
            local walked = search.pagesRead
            local perRequest = math.max(1, math.floor(tonumber(BBB.AHC_MAX_PAGES) or 4))
            if exhausted or walked >= perRequest or search.budgetStopped then
                return completeSearch(self, search)
            end
            search.page = search.page + 1
            return issueLegacyPage(self, search)
        end,
    }
    local id, reason, retryAfter = self:AHRequest(spec)
    if id then return true end
    if reason == "throttled" and retryAfter and retryAfter > 0 and not search.retried then
        -- ONE re-attempt, at the moment the pacing gate is due to reopen. A second
        -- refusal is reported rather than re-armed: a self-re-arming retry against a
        -- window another addon keeps refreshing is starvation wearing a retry's hat.
        local timer = _G.C_Timer
        if type(timer) == "table" and callable(timer.After) then
            search.retried = true
            pcall(timer.After, retryAfter, function()
                if search.done then return end
                issueLegacyPage(self, search)
            end)
            return true
        end
    end
    if search.pagesRead > 0 then
        search.exhausted = false
        completeSearch(self, search)
        return true
    end
    finish(self, search, false, nil, refusalFor(self, reason))
    return false
end

-- The legacy targeted search. One item, up to `AHC_MAX_PAGES` pages, every row
-- filtered client-side by item id even under `exactMatch` — an exact match is a
-- NAME match, and suffix variants share a name by construction.
--
-- The `request` is `{ itemId, suffixId?, variant?, capCopper?, maxTotalCopper?, qty?,
-- band?, family?, taskUid?, onDone? }`. Answers whether a search started, and the refusal word
-- where none did.
function BBB:AHSearchLegacy(request)
    local search = request.__search
    if not search then return false, "client_error" end
    local name = self:AHSearchItemName(search.itemId)
    if not name then
        -- Uncached is the NORMAL case for a shopping list, which is by construction
        -- items the player does not hold. Ask, wait, and refuse honestly if the
        -- client still cannot answer.
        return self:AHSearchAwaitItemInfo(search, function()
            return self:AHSearchLegacy(request)
        end)
    end
    local built = self:AHSearchQueryText(name)
    if not built then return false, "client_error" end
    search.itemName = name
    search.queryText = built.text
    search.exactMatch = built.exactMatch
    search.truncated = built.truncated
    return issueLegacyPage(self, search)
end

-- ── The modern lane ─────────────────────────────────────────────────────────

local function modernNamespace()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    return ns
end

-- The three-way item-key ladder, and the three arms are three different client
-- facts rather than two nils wearing one coat:
--
--   (a) the info ANSWERS — `GetItemKeyInfo` is documented on every modern branch
--       and its struct carries both halves this lane needs: whether an id-only key
--       addresses the item (`isEquipment`, `isPet`, a battle-pet link: refuse), and
--       which result lane answers for it (`isCommodity`, non-nilable). A struct
--       that does not state `isCommodity` is a shape this reader cannot vouch for;
--   (b) the info is NIL WHILE THE FUNCTION EXISTS — not absent, merely uncached:
--       wait for the client to say it arrived, then refuse `item_info_unavailable`;
--   (c) the function is ABSENT — refuse for an item whose own class says it is
--       equipment, proceed for everything else, and let the results event the
--       client answers on name the lane (see readModernRows).
--
-- NOT `GetItemCommodityStatus`. That call takes an `ItemLocation` — a bag or
-- equipment slot — on every branch, and an item a shopping list names is by
-- construction one the player does not hold: handed an item key, the client raises
-- (the Forever beta did, PR #449's BBB-449-10), and every modern search died as
-- "this client has not loaded this item yet".
--
-- Answers the verdict, the refusal word where there is one, and the key info where
-- the client gave it.
local function itemKeyVerdict(self, ns, key, itemId)
    if not callable(ns.GetItemKeyInfo) then
        local fn = itemInfoFn()
        if fn then
            local ok, values = pcall(function() return { fn(itemId) } end)
            if ok then
                local class, equipSlot = values[6], values[9]
                if type(equipSlot) == "string" and equipSlot ~= "" and equipSlot ~= "INVTYPE_NON_EQUIP" then
                    return "refuse", "item_key_ambiguous"
                end
                if type(class) == "string" then
                    local lowered = class:lower()
                    if lowered == "weapon" or lowered == "armor" or lowered == "armour" then
                        return "refuse", "item_key_ambiguous"
                    end
                end
            end
        end
        return "proceed", nil
    end
    local ok, info = pcall(ns.GetItemKeyInfo, key)
    if not ok then return "refuse", "item_info_unavailable" end
    if info == nil then return "wait", nil end
    if type(info) ~= "table" then return "refuse", "item_info_unavailable" end
    if info.isEquipment == true or info.battlePetLink ~= nil or info.isPet == true then
        return "refuse", "item_key_ambiguous"
    end
    if type(info.isCommodity) ~= "boolean" then
        return "refuse", "search_shape_unverified"
    end
    return "proceed", nil, info
end

-- The time-left band, 1..4, in the ONE scale the legacy client, the owned-list
-- reader and the shopping column all use (Short, Medium, Long, Very Long). The
-- modern `Enum.AuctionHouseTimeLeftBand` is 0-based, so an item row's band is
-- shifted; a commodity row states `timeLeftSeconds` and no band at all, so it is
-- placed by the client's own band edges where `GetTimeLeftBandInfo` answers and by
-- the bands' published edges otherwise (under 30 min, 30 min – 2 h, 2 – 12 h, over
-- 12 h). A row that states neither states no band, and gets none.
local BAND_EDGES_SECONDS = { 30 * 60, 2 * 60 * 60, 12 * 60 * 60 }

local function bandFromEnum(value)
    local band = tonumber(value)
    if band == nil or band ~= math.floor(band) or band < 0 or band > 3 then return nil end
    return band + 1
end

local function bandFromSeconds(ns, value)
    local seconds = tonumber(value)
    if seconds == nil or seconds ~= seconds or seconds < 0 then return nil end
    if ns and callable(ns.GetTimeLeftBandInfo) then
        for band = 0, 3 do
            local ok, low, high = pcall(ns.GetTimeLeftBandInfo, band)
            low, high = tonumber(low), tonumber(high)
            if ok and low and high and seconds >= low and seconds <= high then
                return band + 1
            end
        end
    end
    for index, edge in ipairs(BAND_EDGES_SECONDS) do
        if seconds < edge then return index end
    end
    return #BAND_EDGES_SECONDS + 1
end

-- The two results events that name the COMMODITY lane. The client routes a search to
-- the lane its own item data says, so where no key-info function could say it first
-- (arm (c)), the event that answered is the client's classification — not a guess.
local COMMODITY_RESULT_EVENTS = {
    COMMODITY_SEARCH_RESULTS_UPDATED = true,
    COMMODITY_SEARCH_RESULTS_ADDED = true,
}

-- A COMMODITY row is a price TIER that pools every seller's units, and
-- `containsOwnerItem` (or an owner the name walk knows) says only that SOME of them
-- are this account's. Dropped whole as "own", a tier the player shares with a
-- competitor hid that competitor: the post lane priced off the next tier up, above
-- them, and the cancel scan called a listing they undercut "top listed". So the split
-- is the client's own count: `numOwnerItems`, a documented field of every commodity
-- result, is this character's units, and the rest of the tier competes at the tier's
-- price. This answers how many of them there are, or nil where the tier stays ours:
-- all of it is, or the client does not count our units. A tier with no count keeps
-- the old drop, because there is nothing to split it by and the one thing it is
-- known to hold is our own stock.
--
-- `owners[]` does not decide the split. Its shape on a commodity tier is unverified in
-- game (an empty list, or one naming only `player`, is as likely as a full one), and
-- reading a short list as "owner unknown" blocked the post row and the cancel verdict
-- for the ordinary state of a commodity seller. It is read for ONE thing, and that
-- only ever keeps a tier ours: a list naming every owner the tier counts
-- (`totalNumberOfOwners`), each of them this account, is an alt's units and not a
-- competitor's. The client lists this character as `player`.
local function sharedTierRest(names, info, quantity)
    local mine = tonumber(info.numOwnerItems)
    if mine == nil or mine ~= mine or mine < 0 or mine ~= math.floor(mine)
        or mine >= quantity then
        return nil
    end
    local total = tonumber(info.totalNumberOfOwners)
    if type(info.owners) == "table" and total ~= nil then
        local listed, ours = 0, true
        for _, owner in ipairs(info.owners) do
            listed = listed + 1
            if owner ~= "player" and not isOwnSeller(names, owner) then ours = false end
        end
        if ours and listed > 0 and total <= listed then return nil end
    end
    return quantity - mine
end

local function readModernRows(self, search, request)
    local ns = modernNamespace()
    if not ns then return search.rows end
    if search.commodity == nil then
        local event = type(request) == "table" and request.answeredBy or nil
        if event == nil then return search.rows end
        search.commodity = COMMODITY_RESULT_EVENTS[event] == true
    end
    local cap = math.max(1, math.floor(tonumber(BBB.AH_SEARCH_MAX_ROWS) or 200))
    local budgetMs = 2
    local stateOk, state = guarded(self.AHCoordinatorState, self)
    if stateOk and type(state) == "table" then
        budgetMs = math.max(0, tonumber(state.workBudgetMs) or 2)
    end
    -- IDEMPOTENT BY CONSTRUCTION. The `_ADDED` twin of each results event announces
    -- an append (the page a `RequestMore*` asked for), but the reader still re-reads
    -- the FULL set and never appends deltas: two events for one page then produce
    -- one list rather than a doubled one.
    search.rows = {}
    search.matched, search.ownCount, search.bidOnlyCount, search.droppedRows = 0, 0, 0, 0
    resetSortEvidence(search)
    local names = search.ownNames
    local count = 0
    if search.commodity then
        local ok, n = guarded(ns.GetNumCommoditySearchResults, search.itemId)
        count = ok and (tonumber(n) or 0) or 0
    else
        local ok, n = guarded(ns.GetNumItemSearchResults, search.itemKey)
        count = ok and (tonumber(n) or 0) or 0
    end
    local startedAt = nowSeconds()
    local read = 0
    for index = 1, math.min(count, cap) do
        local ok, info
        if search.commodity then
            ok, info = guarded(ns.GetCommoditySearchResultInfo, search.itemId, index)
        else
            ok, info = guarded(ns.GetItemSearchResultInfo, search.itemKey, index)
        end
        read = read + 1
        -- FIELD NAMES ARE PATCH-VOLATILE, so each one is presence- and type-checked
        -- and a row that cannot be read is DROPPED, never defaulted: a defaulted
        -- zero buyout is a free auction on a money surface.
        if not ok or type(info) ~= "table" then
            search.droppedRows = search.droppedRows + 1
        else
            local quantity = tonumber(info.quantity)
            local buyout
            if search.commodity then
                local unit = tonumber(info.unitPrice)
                if unit and quantity and productSafe(unit, quantity) then
                    buyout = unit * quantity
                end
            else
                buyout = tonumber(info.buyoutAmount)
                -- `buyoutAmount` is documented Nilable: an auction posted bid-only
                -- has none. That is a LISTING, and the bid-only rider on the sold-out
                -- sentence exists for it — but only a row that states a bid is one,
                -- because a row missing both figures is a shape this reader cannot
                -- vouch for and stays dropped.
                if buyout == nil
                    and (tonumber(info.minBid) ~= nil or tonumber(info.bidAmount) ~= nil) then
                    buyout = 0
                end
            end
            if not quantity or quantity <= 0 or buyout == nil then
                search.droppedRows = search.droppedRows + 1
            else
                local band
                if search.commodity then
                    band = bandFromSeconds(ns, info.timeLeftSeconds)
                else
                    band = bandFromEnum(info.timeLeft)
                end
                local entry = {
                    itemId = search.itemId,
                    count = quantity,
                    buyoutCopper = buyout,
                    bidCopper = tonumber(info.bidAmount) or tonumber(info.minBid) or 0,
                    auctionId = tonumber(info.auctionID),
                    timeLeft = band,
                    page = search.page,
                    indexOnPage = index,
                    commodity = search.commodity or false,
                    bidOnly = buyout <= 0,
                    own = info.containsOwnerItem == true,
                }
                if not entry.own and type(info.owners) == "table" then
                    for _, owner in ipairs(info.owners) do
                        if isOwnSeller(names, owner) then
                            entry.own = true
                            break
                        end
                    end
                end
                if entry.own and search.commodity then
                    local rest = sharedTierRest(names, info, quantity)
                    if rest ~= nil then
                        -- The competing units alone, at the tier's own unit price:
                        -- `buyout` was formed as unit times the whole quantity above,
                        -- so a smaller count stays exact.
                        entry.own = false
                        entry.count = rest
                        entry.buyoutCopper = tonumber(info.unitPrice) * rest
                        -- The CLIENT flagged the tier ours yet counted none of it as
                        -- ours: those two readings disagree, so the split is unknown
                        -- and the tier is the row whose owner went unread, which
                        -- neither lane acts on alone. A tier made ours only by the
                        -- owners[] walk (an alt on the roster) is a consistent reading.
                        if rest == quantity and info.containsOwnerItem == true then
                            entry.hasAllInfo = false
                        end
                    end
                end
                search.matched = search.matched + 1
                if entry.own then
                    search.ownCount = search.ownCount + 1
                elseif entry.bidOnly then
                    search.bidOnlyCount = search.bidOnlyCount + 1
                end
                search.rows[#search.rows + 1] = entry
                noteSortEvidence(search, buyout, quantity)
            end
        end
        if budgetMs > 0 and (nowSeconds() - startedAt) * 1000 >= budgetMs
            and index < math.min(count, cap) then
            search.budgetStopped = true
            break
        end
    end
    search.rowsRead = read
    local whole
    if search.commodity then
        local ok, full = guarded(ns.HasFullCommoditySearchResults, search.itemId)
        whole = ok and full == true
    else
        local ok, full = guarded(ns.HasFullItemSearchResults, search.itemKey)
        whole = ok and full == true
    end
    -- The predicate's ABSENCE is the weaker answer, not the stronger one: with no
    -- whole-listing predicate the surface says "checked the first N listings" and
    -- never claims the market is empty.
    search.hasFullResults = whole and true or false
    return search.rows
end

local function issueModernSearch(self, search)
    local ns = modernNamespace()
    if not ns then return finish(self, search, false, nil, "adapter_disabled") end
    local ceiling = math.max(1, math.floor(tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20))
    if pagesSpent(search.identity) >= ceiling then
        return completeSearch(self, search)
    end
    local spec = {
        band = search.band,
        family = search.family,
        runToken = search.runToken,
        itemKey = search.itemKey,
        resume = search.resume == true,
        __deferredOnce = true,
        issue = function()
            if search.resume then
                if search.commodity then
                    ns.RequestMoreCommoditySearchResults(search.itemId)
                else
                    ns.RequestMoreItemSearchResults(search.itemKey)
                end
            else
                ns.SendSearchQuery(search.itemKey, search.sorts, true)
            end
        end,
        read = function(request) return readModernRows(self, search, request) end,
        onDone = function(ok, _rows, reason)
            if search.done then return end
            if not ok then
                if search.pagesRead > 0 then return completeSearch(self, search) end
                return finish(self, search, false, nil,
                    refusalFor(self, reason))
            end
            search.pagesRead = search.pagesRead + 1
            spendPage(search.identity)
            if search.matched > 0 then search.shapeProven = true end
            if search.matched == 0 then
                -- A zero-row completion arriving right behind somebody else's
                -- results event is the false-sold-out case, and the coordinator is
                -- the only thing that saw the non-matching event.
                local trustOk, trustworthy = guarded(self.AHZeroRowsTrustworthy, self)
                if trustOk and trustworthy == false then
                    return finish(self, search, false, nil, "search_shape_unverified")
                end
            end
            local more = math.max(0, math.floor(
                tonumber(BBB.AH_SEARCH_MAX_REQUEST_MORE) or 2))
            if not search.hasFullResults and search.requestedMore < more
                and not search.budgetStopped then
                search.requestedMore = search.requestedMore + 1
                search.resume = true
                search.page = search.page + 1
                return issueModernSearch(self, search)
            end
            return completeSearch(self, search)
        end,
    }
    local id, reason, retryAfter = self:AHRequest(spec)
    if id then return true end
    if reason == "throttled" and retryAfter and retryAfter > 0 then
        -- THE CLIENT'S OWN GATE IS A WAIT, NOT A REFUSAL (owner report, WoW Forever,
        -- 2026-09-25). `IsThrottledMessageSystemReady()` is shut for the round trip of
        -- every throttled message anybody sends — Blizzard's own browse, the owned
        -- read, the replicate, our previous page — so a search that meets it is
        -- PARKED on the coordinator and goes out the moment the gate reopens, however
        -- long that takes. A one-shot retry a second later was a coin toss against a
        -- round trip, and the losing side ended the shopping run. The park spends no
        -- retry: it ends on the gate's own edge, the end of the visit, or a cancel.
        local gateOk, gateShut = guarded(self.AHGateWaiting, self)
        if gateOk and gateShut == true then
            local parkOk, parked = guarded(self.AHAwaitGate, self, function(reopened, why)
                if search.done then return end
                if reopened == true then return issueModernSearch(self, search) end
                if search.pagesRead > 0 then return completeSearch(self, search) end
                return finish(self, search, false, nil, refusalFor(self, why or "cancelled"))
            end)
            if parkOk and parked == true then return true end
        end
        if not search.retried then
            local timer = _G.C_Timer
            if type(timer) == "table" and callable(timer.After) then
                search.retried = true
                pcall(timer.After, retryAfter, function()
                    if search.done then return end
                    issueModernSearch(self, search)
                end)
                return true
            end
        end
    end
    if search.pagesRead > 0 then
        completeSearch(self, search)
        return true
    end
    finish(self, search, false, nil, refusalFor(self, reason))
    return false
end

-- The modern targeted search. The item key is built, its ambiguity is DETECTED
-- rather than guessed, the commodity status decides which result lane answers, and
-- the sort enum's absence refuses rather than sending an empty `sorts` — a query
-- with the wrong sorts "returns nothing and the failure is silent", which is
-- indistinguishable from an empty market and would render the sold-out sentence on
-- a malformed query. Takes the same `request` the legacy lane takes, and answers
-- whether a search started, with the refusal word where none did.
function BBB:AHSearchModern(request)
    local search = request.__search
    if not search then return false, "client_error" end
    local ns = modernNamespace()
    if not ns or not callable(ns.SendSearchQuery) then
        return finish(self, search, false, nil, "adapter_disabled") or false
    end
    if not search.itemKey then
        local built = nil
        if callable(ns.MakeItemKey) then
            local ok, key = pcall(ns.MakeItemKey, search.itemId)
            if ok and type(key) == "table" then built = key end
        end
        search.itemKey = built or { itemID = search.itemId }
    end
    local verdict, reason, keyInfo = itemKeyVerdict(self, ns, search.itemKey, search.itemId)
    if verdict == "refuse" then
        finish(self, search, false, nil, reason)
        return false, reason
    end
    if verdict == "wait" then
        return self:AHSearchAwaitItemInfo(search, function()
            -- The retry re-asks the ladder; a key that is still nil after the wait
            -- is `item_info_unavailable`, which is step 2's own discipline applied
            -- to the key and to the commodity status it carries. NEVER GUESS the
            -- status: a wrong guess sends the wrong read API and, worse, the wrong
            -- purchase API.
            local retryVerdict, retryReason = itemKeyVerdict(self, ns, search.itemKey, search.itemId)
            if retryVerdict == "refuse" then
                finish(self, search, false, nil, retryReason)
                return false, retryReason
            end
            if retryVerdict == "wait" then
                finish(self, search, false, nil, "item_info_unavailable")
                return false, "item_info_unavailable"
            end
            return self:AHSearchModern(request)
        end)
    end

    -- Which result lane answers: the key info's own `isCommodity` where the client
    -- gave one. Arm (c) leaves it unset, and the results event the client routes
    -- the answer to decides it at read time.
    if search.commodity == nil and type(keyInfo) == "table" then
        search.commodity = keyInfo.isCommodity == true
    end

    local enum = _G.Enum
    local order = type(enum) == "table" and enum.AuctionHouseSortOrder or nil
    if type(order) ~= "table" or order.Price == nil then
        finish(self, search, false, nil, "search_shape_unverified")
        return false, "search_shape_unverified"
    end
    search.sorts = { { sortOrder = order.Price, reverseSort = false } }
    -- The client itself splits the player's own listings out under
    -- `separateOwnerItems = true`, which is the modern half of step 10a;
    -- `containsOwnerItem` is the per-row check behind it.
    search.sortPinned = true
    return issueModernSearch(self, search)
end

-- ── The wait, shared by both lanes ──────────────────────────────────────────

-- Wait for the client to say an item's data arrived, then re-enter `retry`.
-- Bounded by `AHC_ITEM_INFO_WAIT`, after which the request refuses
-- `item_info_unavailable` — an honest refusal beats a query for a name we invented.
-- `search` is the in-flight search and `retry` the function to re-enter with.
function BBB:AHSearchAwaitItemInfo(search, retry)
    if search.waited then
        finish(self, search, false, nil, "item_info_unavailable")
        return false, "item_info_unavailable"
    end
    search.waited = true
    search.retry = retry
    -- What the deadline below judges: THIS wait, cleared the moment the item's info
    -- arrives (resolveInfoWait). "Has the search finished" is a different question —
    -- a walk whose info arrived can still be waiting on the pacer when the three
    -- seconds run out, and ending it then reported info that did arrive as missing.
    search.awaitingInfo = true
    infoWaiters[search.itemId] = search
    armInfoEvents(self)
    requestItemData(search.itemId)
    local timer = _G.C_Timer
    local seconds = math.max(0, tonumber(BBB.AHC_ITEM_INFO_WAIT) or 3)
    if type(timer) == "table" and callable(timer.After) then
        pcall(timer.After, seconds, function()
            if search.done or not search.awaitingInfo then return end
            finish(self, search, false, nil, "item_info_unavailable")
        end)
    else
        -- No clock to wait on is not a licence to guess.
        finish(self, search, false, nil, "item_info_unavailable")
        return false, "item_info_unavailable"
    end
    return true, nil
end

resolveInfoWait = function(self, _event, itemId)
    local id = tonumber(itemId)
    local search = id and infoWaiters[id] or nil
    -- Both events name the item they answer (`GET_ITEM_INFO_RECEIVED(itemID,
    -- success)`, `ITEM_KEY_ITEM_INFO_RECEIVED(itemID)`), so one naming another item
    -- is somebody else's data — a bag slot, a chat link — and ends no wait here.
    if id ~= nil and not search then return end
    if not search then
        -- An event that names no item at all cannot say whose data arrived, so a
        -- single outstanding waiter claims it. More than one and the deadline
        -- decides, which is the honest answer rather than a guess.
        local only, count = nil, 0
        for _, waiter in pairs(infoWaiters) do
            only = waiter
            count = count + 1
        end
        if count ~= 1 then return end
        search = only
    end
    if search.done then return end
    clearWait(search)
    search.awaitingInfo = false
    local retry = search.retry
    search.retry = nil
    if callable(retry) then pcall(retry) end
end

-- ── The entry point ─────────────────────────────────────────────────────────

-- Run one targeted per-item search for a task, on whichever generation this client
-- is actually running.
--
-- Returns as soon as the request is ISSUED; the result arrives through
-- `request.onDone(ok, result, reason)`, which is also where a refusal is reported.
-- A modern client whose results are already cached answers inside the client call
-- itself, so `onDone` may have fired before this returns — which is why the caller
-- reads the outcome from the callback rather than from the return.
--
-- Takes the lane's own `request` shape, and answers whether a search started plus
-- the refusal where none did — a member of `BBB.AH_SEARCH_REFUSALS`, or a
-- coordinator readiness reason.
function BBB:AHSearch(request)
    if type(request) ~= "table" then return false, "client_error" end
    settleVisit(self)
    -- EVERY refusal drops the last result, including the ones taken before a client
    -- call: a surface reading `AHSearchResult()` after one would otherwise render
    -- the previous task's live listing values against a search that did not happen.
    local function refuse(reason)
        lastResult = nil
        if callable(request.onDone) then pcall(request.onDone, false, nil, reason) end
        return false, reason
    end
    if BBB.AH_SEARCH_ENABLED ~= true then return refuse("adapter_disabled") end
    -- ES-SHOP-14's rider on the adapter contract: the CROSS-CUTTING search budget
    -- gates every targeted search, ahead of the client call and ahead of the
    -- item-info wait. `throttled` covers both facts it answers — a contribution
    -- sweep holding the one query slot, and a visit whose sixty searches are spent
    -- — and neither arms a timer: reopening the auction house is what restores it.
    -- An absent accessor fails OPEN, because this is an arbitration gate rather
    -- than a safety one and the coordinator's own pacing still stands behind it.
    local budgetOk, budgetAllowed, budgetReason = pcall(self.WorkflowSearchAllowed, self)
    if budgetOk and budgetAllowed == false then return refuse(budgetReason or "throttled") end
    local ok, reason = self:AHSearchIdentityRefusal(request)
    if not ok then return refuse(reason) end
    -- One search at a time, which mirrors the one query slot and the coordinator's
    -- one in-flight request. A second is not queued behind the first: the newest
    -- task is the one being answered, the first is TOLD it lost the slot, and the
    -- coordinator's own in-flight request goes with it — otherwise the new search
    -- asks for a slot our own previous one is still holding and is refused by us.
    if active and not active.done then
        finish(self, active, false, nil, "task_changed")
        pcall(self.AHCancel, self, nil, "task_changed")
    end
    -- THE CHEAP GATE FIRST, and it is not merely an optimisation: without it a
    -- search at a closed auction house, in combat, or on a client that exports no
    -- auction API at all would first park a three-second item-info wait and only
    -- then discover it could never have been issued. The PACING refusal is
    -- deliberately excluded — that one is a delay rather than an answer, and the
    -- coordinator's own one-shot deferral is what handles it.
    local ready, readyReason = self:AHReady(request.family)
    if not ready and readyReason ~= "throttled" then
        return refuse(refusalFor(self, readyReason))
    end

    local generation = "unknown"
    local genOk, value = guarded(self.AHGeneration, self)
    if genOk and type(value) == "string" then generation = value end

    local search = {
        itemId = tonumber(request.itemId),
        capCopper = tonumber(request.capCopper),
        maxTotalCopper = tonumber(request.maxTotalCopper),
        qty = tonumber(request.qty),
        band = request.band or "P0",
        family = request.family,
        runToken = request.runToken,
        taskUid = request.taskUid,
        onDone = request.onDone,
        generation = generation,
        page = tonumber(request.page) or 0,
        rows = {},
        rowsRead = 0,
        matched = 0,
        ownCount = 0,
        bidOnlyCount = 0,
        droppedRows = 0,
        pagesRead = 0,
        requestedMore = 0,
        sortPinned = false,
        exhausted = false,
    }
    resetSortEvidence(search)
    search.identity = taskIdentity(request)
    search.ownNames = ownNames(self)
    search.shapeProven = self:AHSearchShapeProven(generation)
    request.__search = search
    active = search
    lastResult = nil

    if generation == "legacy" then
        local started, refused = self:AHSearchLegacy(request)
        return started and true or false, refused
    end
    if generation == "modern" then
        local started, refused = self:AHSearchModern(request)
        return started and true or false, refused
    end
    finish(self, search, false, nil, "adapter_disabled")
    return false, "adapter_disabled"
end

-- Ask for the next page of the SAME result identity — the "check more" affordance,
-- bounded at `AHC_MAX_TOTAL_PAGES` per task per auction-house visit. Past the
-- ceiling this answers false and the surface says the listing is larger than guided
-- buying will walk. `request` is the same shape `AHSearch` takes.
function BBB:AHSearchMore(request)
    if type(request) ~= "table" then return false, "client_error" end
    settleVisit(self)
    local identity = taskIdentity(request)
    local ceiling = math.max(1, math.floor(tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20))
    if pagesSpent(identity) >= ceiling then return false, "over_page_ceiling" end
    local resumed = {}
    for key, value in pairs(request) do resumed[key] = value end
    resumed.__search = nil
    resumed.band = request.band or "P0b"
    resumed.page = pagesSpent(identity)
    return self:AHSearch(resumed)
end

--- What the last completed search produced, or nil. Any refusal clears it, and so
--- does the end of the visit — a player who searched an item and then walked away
--- from the auctioneer must not be left with live listing values on screen.
function BBB:AHSearchResult()
    settleVisit(self)
    return lastResult
end

--- A read-only view of the adapter's state, for `/bbb verify` and the harness.
function BBB:AHSearchState()
    settleVisit(self)
    local pages = {}
    for identity, spent in pairs(pageLedger) do pages[identity] = spent end
    return {
        enabled = BBB.AH_SEARCH_ENABLED == true,
        active = active ~= nil and not active.done,
        activeItemId = active and active.itemId or nil,
        hasResult = lastResult ~= nil,
        pagesByTask = pages,
        maxPages = math.max(1, math.floor(tonumber(BBB.AHC_MAX_PAGES) or 4)),
        maxTotalPages = math.max(1, math.floor(tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20)),
        infoWaitArmed = infoArmed,
        sortPinArgs = { SORT_PIN_ARGS[1], SORT_PIN_ARGS[2], SORT_PIN_ARGS[3] },
    }
end

-- ── The `/bbb verify` row ───────────────────────────────────────────────────
--
-- `search` is a read-only surface in the registry's family table (Actions.lua), and
-- this file is what carries it, so this file registers its row — at load, because for
-- a surface "the file loaded" is the whole fact the row reports. Without it the row
-- read `not_loaded` on every client, the reason reserved for a build that does not
-- carry the surface. The row's switch is this file's own kill switch, and its
-- generation is the verdict `BBB:AHSearch` routes by (the coordinator's view, then
-- the ladder). pcall'd because the registry raises on a second registration.
if callable(BBB.RegisterReadOnlySurface) then
    pcall(BBB.RegisterReadOnlySurface, BBB, "search", {
        enabled = function() return BBB.AH_SEARCH_ENABLED == true end,
        generation = function() return (BBB:WorkflowActionGeneration()) end,
    })
end
