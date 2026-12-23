-- AHSearch.lua — the two targeted per-item search adapters (legacy QueryAuctionItems,
-- modern C_AuctionHouse search), dispatched by BBB:AuctionGeneration() in one place;
-- nothing here asks which flavor this is.
-- Never a scan: every result is bounded to one task's item and never banked in the scan
-- store, exported, uploaded or a refresh signal (test_ah_search.lua's zero-store and
-- zero-upload assertions enforce it), which is why this file loads on every client. On
-- Retail and WoW Forever the answer to a search the player pressed or picked for is also
-- handed to AHSeen.lua, which holds the cheapest listing past any bait in memory for the
-- item tooltip alone.
-- The hazard is a false sentence on a money surface ("nothing at or below your cap"), so
-- four gates each fail to the weaker claim: (1) the sort took, confirmed in-client; (2)
-- the whole listing was read (legacy rowsRead == numTotal, modern HasFull*SearchResults);
-- (3) numTotal is believable; (4) the query shape is proven on this install, else a
-- zero-row answer refuses `search_shape_unverified`. An item the search cannot tell from
-- its variants (random suffixes, caged pets) refuses `item_key_ambiguous` before any
-- query. Every client call is feature-detected and contained.
local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Each `X or default` (Constants.lua's stored-number rule).

-- The kill switch, read at call time: with it off every request refuses
-- `adapter_disabled`.
BBB.AH_SEARCH_ENABLED = BBB.AH_SEARCH_ENABLED ~= false

-- The client's search-text bound, in bytes (a longer one can disconnect the player): a
-- localized name crosses it well before 63 characters.
BBB.AH_SEARCH_TEXT_MAX_BYTES = BBB.AH_SEARCH_TEXT_MAX_BYTES or 63

-- How many pages one request walks (about 200 legacy rows), and the ceiling on what one
-- task may walk per auction-house visit; past it the surface says the listing is larger
-- than guided buying will walk and offers the auction house's own search. Where no count
-- of searches ends a visit (Retail and WoW Forever) the ceiling bounds one search's own
-- walk instead (`ledgerPerSearch`).
BBB.AHC_MAX_PAGES = BBB.AHC_MAX_PAGES or 4
BBB.AHC_MAX_TOTAL_PAGES = BBB.AHC_MAX_TOTAL_PAGES or 20

-- How long an unresolved item name or key is waited on before the request refuses:
-- never guess, since a guessed commodity status sends the wrong purchase API.
BBB.AHC_ITEM_INFO_WAIT = BBB.AHC_ITEM_INFO_WAIT or 3

-- The modern read cap per request, and how many RequestMore* calls it may spend (each is
-- charged to the coordinator's window, like a search).
BBB.AH_SEARCH_MAX_ROWS = BBB.AH_SEARCH_MAX_ROWS or 200
BBB.AH_SEARCH_MAX_REQUEST_MORE = BBB.AH_SEARCH_MAX_REQUEST_MORE or 2

-- The exact-integer bound every product formed here is checked against: Lua numbers are
-- doubles, and the price and quantity ceilings multiply past 2^53. Crossing it refuses
-- rather than comparing wrongly.
BBB.MAX_EXACT_PRODUCT = BBB.MAX_EXACT_PRODUCT or 2 ^ 53

-- Item ids one id cannot address: a caged battle pet is "Pet Cage" with the species in
-- its link.
BBB.AH_SEARCH_VARIANT_ITEM_IDS = BBB.AH_SEARCH_VARIANT_ITEM_IDS or { [82800] = true }

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- A reason outside these sets is a sentence no surface has; arrays, since surfaces
-- iterate them.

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
    -- Every listing read is the player's own, on a read that was not the whole listing.
    "own_only_in_sample",
    -- The task's page allowance for this visit was spent before a page was read.
    "item_pages_spent",
    -- A number this file may not compute exactly, or a request with no item.
    "client_error",
    -- The kill switch, ours or the coordinator's.
    "adapter_disabled",
}
BBB.AH_SEARCH_REFUSALS = REFUSALS

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end

-- The coordinator's readiness and cancellation words travel through verbatim, so
-- BBB:AHReadyText stays their one sentence.
local function coordinatorReason(self, reason)
    if type(reason) ~= "string" then return nil end
    for _, list in ipairs({ BBB.AHC_READY_REASONS, BBB.AHC_CANCEL_REASONS }) do
        for _, known in ipairs(list or {}) do
            if known == reason then return reason end
        end
    end
    return nil
end

-- What a surface is told when a request could not be issued: our word, else the
-- coordinator's, else `adapter_disabled`.
local function refusalFor(self, reason)
    if REFUSAL_SET[reason] then return reason end
    return coordinatorReason(self, reason) or "adapter_disabled"
end

-- The coordinator's words for a search that lost its slot (a newer search, a replaced
-- plan, a hidden surface).
local PREEMPTED = { task_changed = true, plan_replaced = true, surface_hidden = true }

--- Whether a refusal word says the search was pre-empted. Nothing is known from one; the
--- caller waits to be asked again and starts no search from inside the callback, which
--- would take the slot straight back.
function BBB:AHSearchPreempted(reason)
    return PREEMPTED[reason] == true
end

-- Why a task with rows was skipped anyway: `over_cap_only` is said of a whole listing,
-- `over_cap_in_sample` of a subset (gate 2).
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

-- The frame clock, in Scanner.lua's order; with neither, 0, so an unreadable clock never
-- holds a player's button shut.
local function nowSeconds()
    local ok, value = guarded(_G.GetTimePreciseSec)
    if ok and type(value) == "number" then return value end
    ok, value = guarded(_G.GetTime)
    if ok and type(value) == "number" then return value end
    return 0
end

-- The longest prefix of `text` within `maxBytes` that ends on a codepoint boundary: a
-- split sequence matches nothing, and the revalidation would report a live listing gone.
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

-- The query text for an item name: a UTF-8-complete prefix inside the client's byte
-- budget, `exactMatch` only when the whole name fits (an exact match on a cut name
-- matches nothing). Answers `{ text, bytes, exactMatch, truncated }`, or nil.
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

-- Whichever spelling of the item-info read this client publishes, namespaced first (the
-- bare global is a deprecation alias on current builds).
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

-- Ask the client to load an item's data through C_Item.RequestLoadItemDataByID, if it
-- exists; without it the wait still expires and the request refuses honestly, and false
-- tells the caller nothing was requested.
local function requestItemData(itemId)
    local ns = _G.C_Item
    if type(ns) == "table" and callable(ns.RequestLoadItemDataByID) then
        pcall(ns.RequestLoadItemDataByID, itemId)
        return true
    end
    return false
end

-- Whether a task's own `variant` block names a variant of its item (a suffix, an item
-- level, a pet species, a bonus list): this lane addresses an item by id alone. A zero or
-- an empty list is "none"; an unreadable value counts as a variant. Shared with the buy
-- lane's check, so the two agree.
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

-- The modern house's own key for a slot the player holds (`key`, as
-- C_AuctionHouse.GetItemKeyFromItem answered it): `{ itemID, itemLevel, itemSuffix }`
-- for `itemId`, or nil where it names another item, a pet species or a cell that is no
-- whole number. The buy frame searches such a key whole and groups listings by it
-- (Blizzard_AuctionHouseFrame's SelectBrowseResult -> QueryItem), so it addresses one
-- version where an id-only key addresses them all. The one rule: the post lane reads a
-- held slot's key through it too.
function BBB:AHSearchHouseKey(key, itemId)
    if type(key) ~= "table" or tonumber(key.itemID) ~= itemId then return nil end
    local level, suffix = tonumber(key.itemLevel or 0), tonumber(key.itemSuffix or 0)
    if not level or not suffix or level < 0 or level ~= math.floor(level)
        or suffix ~= math.floor(suffix) then
        return nil
    end
    if (tonumber(key.battlePetSpeciesID or 0) or 1) ~= 0 then return nil end
    return { itemID = itemId, itemLevel = level, itemSuffix = suffix }
end

-- Whether this task's item can be addressed unambiguously by an auction search at all,
-- asked before any query on both generations: the legacy row read carries no suffix and
-- the base name is shared, and the modern house keys these items by item level and pet
-- species. Answers whether it can, with the refusal word where it cannot.
function BBB:AHSearchIdentityRefusal(request)
    if type(request) ~= "table" then return false, "client_error" end
    local itemId = tonumber(request.itemId)
    if not itemId or itemId <= 0 or itemId ~= math.floor(itemId) then
        return false, "client_error"
    end
    -- A zero suffix is the wire's "no suffix", carried by every ordinary shopping
    -- row: refusing on it would refuse the whole list. Anything else names a version,
    -- a string one included (a key the grammar cannot spell is still a version).
    local suffix = request.suffixId
    if suffix ~= nil and tonumber(suffix) ~= 0 then return false, "item_key_ambiguous" end
    -- A `variant` beside an unsuffixed key names a variant as surely as a suffixed key.
    if BBB:AHSearchVariantNamed(request.variant) then
        return false, "item_key_ambiguous"
    end
    if request.houseKey ~= nil and not BBB:AHSearchHouseKey(request.houseKey, itemId) then
        return false, "item_key_ambiguous"
    end
    -- A line's own version (the house's suffix, 0 for plain gear): one addressing at a
    -- time, and only where the shipped table can prove what the rows are.
    local houseSuffix = request.houseSuffix
    if houseSuffix ~= nil then
        if type(houseSuffix) ~= "number" or houseSuffix ~= math.floor(houseSuffix)
            or houseSuffix < 0 or houseSuffix > 999999 or request.houseKey ~= nil
            or not callable(BBB.ItemSuffixBonus) then
            return false, "item_key_ambiguous"
        end
    end
    local variants = BBB.AH_SEARCH_VARIANT_ITEM_IDS
    if type(variants) == "table" and variants[itemId] then
        return false, "item_key_ambiguous"
    end
    return true, nil
end

--- The house's key for one version of `itemId` (`houseSuffix` 0 for plain gear), as
--- C_AuctionHouse.MakeItemKey makes it with no level of ours (the game fills it in), or
--- nil where the client makes no key for exactly that item and suffix. Never a key built
--- by hand: one the game did not make is answered under another key.
function BBB:AHSearchVersionKey(itemId, houseSuffix)
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" or not callable(ns.MakeItemKey) then return nil end
    local ok, key
    if houseSuffix == 0 then
        ok, key = pcall(ns.MakeItemKey, itemId)
    else
        ok, key = pcall(ns.MakeItemKey, itemId, 0, houseSuffix)
    end
    if not ok or type(key) ~= "table" or tonumber(key.itemID) ~= itemId
        or tonumber(key.itemSuffix or 0) ~= houseSuffix
        or tonumber(key.battlePetSpeciesID or 0) ~= 0 then
        return nil
    end
    return key
end

local KEY_CELLS = { "itemID", "itemLevel", "itemSuffix", "battlePetSpeciesID" }

-- A key's four cells, an absent one read as 0.
local function keyCellsEqual(a, b)
    for _, cell in ipairs(KEY_CELLS) do
        local left, right = tonumber(a[cell] or 0), tonumber(b[cell] or 0)
        if left == nil or left ~= right then return false end
    end
    return true
end

--- Whether a search by a held slot's own house key holds each row to that key's item and
--- suffix: Retail and WoW Forever.
function BBB:AHSearchChecksRowKeys()
    if not callable(self.GetGameVersion) then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

--- Whether one item search row (`info`, as the client answered it) is the version a line
--- names: its own key equals `sentKey` (the key the rows were read under) in all four
--- cells, `sentKey` is `itemId`'s at `houseSuffix`, and its link names the item's own
--- bonus list for that suffix, or no bonus list for suffix 0. The second answer says the
--- version could not be read at all (no key, no link, a link that names two bonus lists or
--- one the shipped table gives no suffix), where false is a version read and found to be
--- another. The one rule the search's reader and the buy lane's press both ask.
function BBB:AHSearchVersionProven(info, sentKey, itemId, houseSuffix)
    if type(info) ~= "table" or type(info.itemKey) ~= "table" then return false, true end
    if type(sentKey) ~= "table" or type(houseSuffix) ~= "number" then return false, false end
    if not keyCellsEqual(info.itemKey, sentKey) or tonumber(sentKey.itemID) ~= itemId
        or tonumber(sentKey.itemSuffix or 0) ~= houseSuffix then
        return false, false
    end
    local versionOf = BBB.Containers and BBB.Containers.LinkVersionOf
    if type(info.itemLink) ~= "string" or not callable(versionOf) then return false, true end
    local ok, linkId, bonus = pcall(versionOf, info.itemLink)
    if not ok or linkId == nil or type(bonus) ~= "number" then return false, true end
    if bonus > 0 and not (callable(self.ItemSuffixOfBonus) and self:ItemSuffixOfBonus(bonus)) then
        return false, true
    end
    if linkId ~= itemId then return false, false end
    if houseSuffix == 0 then return bonus == 0, false end
    if bonus == 0 or not callable(self.ItemSuffixBonus) then return false, false end
    return bonus == self:ItemSuffixBonus(itemId, houseSuffix), false
end

-- ── The shape proof ─────────────────────────────────────────────────────────
--
-- The legacy query shape is proven where this install carries the crawl
-- (BBB.IsAuctionHouseScannable, published by Scanner.lua alone), which has been issuing
-- these argument positions on this client. Elsewhere it is earned: one search returning
-- a row for the id it asked, recorded per (flavor, generation) in
-- db.global.shopping.shapeProven. Until then a zero-row response refuses.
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
    -- Scoped to the generation the crawl runs on: its record says nothing about the other
    -- auction house.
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

-- ── The account's own listings ──────────────────────────────────────────────
--
-- Read locally and never gated on the characters lane's consent: a display decision
-- about rows already on screen. Legacy PlaceAuctionBid on your own auction is refused
-- with no event, so an own row must never reach the buy path.
-- The key every spelling of one realm shares (Identity.lua's realmKey).
local function realmKeyOf(v)
    local name = BBB.PlausibleRealmName(v)
    return name and BBB.FoldCase((name:gsub("%p", ""))) or nil
end

-- Keys no seller string can be: where `names` keeps this realm's keys, and whether it stands for
-- the whole account, whose side OwnCharacters.lua names (the buy walk's `me` is one character).
local HERE, SIDE = {}, {}

local function ownNames(self)
    local names = { [HERE] = {}, [SIDE] = callable(self.IsOwnCharacter) }
    for _, read in ipairs({ self.GetUploadRealmName, self.GetDisplayRealmName }) do
        local ok, realm = guarded(read, self)
        local key = ok and realmKeyOf(realm) or nil
        if key then names[HERE][key] = true end
    end
    local player = BBB:GetPlayerName()
    if type(player) == "string" and player ~= "" then
        names[BBB.FoldCase(player)] = true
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
            if name ~= "" then names[BBB.FoldCase(name)] = true end
        end
    end
    return names
end

-- Whether one seller string names this account. Both spellings are compared: a
-- Classic row carries a bare name, and a connected-realm one carries `Name-Realm`, which
-- is this account's only on this realm. A suffix no realm can be, or no realm of ours read,
-- leaves the name to decide.
local function isOwnSeller(names, seller)
    if type(seller) ~= "string" or seller == "" then return false end
    if names[BBB.FoldCase(seller)] then return true end
    if names[SIDE] and BBB:IsOwnCharacter(seller) then return true end
    local bare, realm = seller:match("^([^%-]+)%-(.*)$")
    if bare == nil or not names[BBB.FoldCase(bare)] then return false end
    local here, key = names[HERE], realmKeyOf(realm)
    return key == nil or here == nil or next(here) == nil or here[key] == true
end

-- ── Ranking (both generations) ──────────────────────────────────────────────
--
-- Compared in total space with no division (`a.buyout * b.count < b.buyout * a.count`,
-- exact under MAX_EXACT_PRODUCT), so rounding never admits a row above the cap. The order
-- is total, since table.sort is unstable: the last tie-break is an intrinsic row property
-- (auctionId, else page coordinates). The coordinate fallback is offset below zero so it
-- can never collide with a real auction id.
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

-- Rank one search's eligible rows and separate those above the cap; over-cap rows are
-- kept and marked (attributable to the current task, they make a cap legible). `opts` is
-- `{ capCopper, qty, maxTotalCopper }`. Answers the ranked eligible rows, the over-cap
-- rows, and a refusal word where a product could not be formed exactly.
-- `maxTotalCopper` is a plan's whole-purchase ceiling (AHBuy.lua check 8): a stack whose
-- buyout breaks it ranks over the cap, marked `overCeiling`; a modern item row is held to
-- it by one auction (`perAuctionCopper`), what one press buys. For commodities the ceiling
-- holds against the fill (AHBuy.lua solveCommodityFill), not one tier.
function BBB:AHSearchRank(rows, opts)
    opts = opts or {}
    local cap = tonumber(opts.capCopper)
    local ceiling = tonumber(opts.maxTotalCopper)
    local wanted = math.max(0, tonumber(opts.qty) or 0)
    local eligible, overCap = {}, {}
    -- The cheapest tier whose owner went unread, for rows no reading stamped (`buyStop`).
    local tierHeld = nil
    for _, entry in ipairs(rows or {}) do
        local count, buyout = tonumber(entry.count) or 0, tonumber(entry.buyoutCopper)
        if entry.commodity == true and entry.ownerUnread == true and buyout ~= nil and count > 0
            and (tierHeld == nil or buyout / count < tierHeld) then
            tierHeld = buyout / count
        end
    end
    for index, entry in ipairs(rows or {}) do
        local count = tonumber(entry.count) or 0
        local buyout = tonumber(entry.buyoutCopper)
        if entry.own or entry.bidOnly or not buyout or buyout <= 0 or count <= 0 then
            -- Not rankable: own rows, bid-only rows, and unreadable rows (dropped, never
            -- defaulted).
            entry.eligible = false
        else
            if cap and not productSafe(cap, count) then return nil, nil, "client_error" end
            entry.order = orderKey(entry, index)
            local overUnit = cap ~= nil and buyout > cap * count
            -- One press on a row of single auctions pays one of them.
            local overCeiling = ceiling ~= nil and entry.commodity ~= true
                and (tonumber(entry.perAuctionCopper) or buyout) > ceiling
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
    -- Rows of single auctions all name one auction's price, so they compare by it with no
    -- product, in the same order the totals give. Any other search compares in total space,
    -- and one check bounds every cross-product the comparator forms (the largest buyout
    -- against the largest count), linear rather than quadratic.
    local perAuction = true
    local maxBuyout, maxCount = 0, 0
    for _, list in ipairs({ eligible, overCap }) do
        for _, entry in ipairs(list) do
            if tonumber(entry.perAuctionCopper) == nil then perAuction = false end
            if entry.buyoutCopper > maxBuyout then maxBuyout = entry.buyoutCopper end
            if entry.count > maxCount then maxCount = entry.count end
        end
    end
    if not perAuction and not productSafe(maxBuyout, maxCount) then
        return nil, nil, "client_error"
    end
    local function unitSides(a, b)
        if perAuction then
            return tonumber(a.perAuctionCopper), tonumber(b.perAuctionCopper)
        end
        return a.buyoutCopper * b.count, b.buyoutCopper * a.count
    end
    local function fills(entry)
        local press = entry.perAuctionCopper ~= nil and 1 or (tonumber(entry.count) or 0)
        return wanted > 0 and press >= wanted
    end
    table.sort(eligible, function(a, b)
        local left, right = unitSides(a, b)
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
    -- What the buy lane holds of each tier (`buyHold`, its walk's why): at or past a tier the
    -- account's other characters may sell in ("tier"), or past what the answer cannot say
    -- ("read"). The server fills from the cheapest units, so no purchase arms there
    -- (`BBB:AHSearchBuyRows`).
    for _, entry in ipairs(eligible) do
        local unit = entry.commodity == true and entry.buyoutCopper / entry.count or nil
        entry.buyHold = unit ~= nil and (entry.buyStop
            or (tierHeld ~= nil and unit >= tierHeld and "tier")) or nil
    end
    -- The commodity fill against the ceiling: a fill past it is one no press can pay, so
    -- every tier ranks over the cap, marked, and nothing arms. No unit the buy lane holds is
    -- part of the fill, as its own fill counts none (AHBuy.lua solveCommodityFill).
    if ceiling ~= nil then
        local left = wanted > 0 and wanted or math.huge
        local fill, tiers = 0, {}
        for _, entry in ipairs(eligible) do
            if entry.commodity == true then
                tiers[#tiers + 1] = entry
                if left > 0 and entry.buyHold == nil then
                    local take = math.min(entry.count, left)
                    fill = fill + entry.buyoutCopper / entry.count * take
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
        local left, right = unitSides(a, b)
        if left ~= right then return left < right end
        return a.order < b.order
    end)
    for _, entry in ipairs(eligible) do entry.eligible = true end
    for _, entry in ipairs(overCap) do entry.eligible = false end
    return eligible, overCap, nil
end

--- The ranked rows a purchase may arm, in rank order: those before the first row whose
--- owner went unread or the buy lane holds (`buyHold`). The buy lane never buys there,
--- and the server fills a stackable purchase from the cheapest units, so one sent for a
--- dearer tier would be filled through it. The post and cancel lanes read the whole of
--- `rows`.
function BBB:AHSearchBuyRows(rows)
    local out = {}
    for _, entry in ipairs(type(rows) == "table" and rows or {}) do
        if type(entry) ~= "table" or entry.ownerUnread == true or entry.buyHold ~= nil then
            break
        end
        out[#out + 1] = entry
    end
    return out
end

-- ── Sentences ───────────────────────────────────────────────────────────────
--
-- Resolved at call time, one home each, shared by every surface that explains an
-- outcome.

-- The sentence for a refusal (a member of BBB.AH_SEARCH_REFUSALS).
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
    elseif reason == "own_only_in_sample" then
        return BBB.LocaleLabel("AH_SEARCH_OWN_ONLY_IN_SAMPLE",
            "the search stopped partway, and every listing it checked is your own")
    elseif reason == "item_pages_spent" then
        return BBB.LocaleLabel("AH_SEARCH_ITEM_PAGES_SPENT",
            "this item cannot be searched again on this visit; close and reopen the"
            .. " auction house")
    elseif reason == "client_error" then
        return BBB.LocaleLabel("AH_SEARCH_CLIENT_ERROR",
            "the game answered with numbers this addon cannot compare exactly")
    elseif reason == "adapter_disabled" then
        return BBB.LocaleLabel("AH_SEARCH_DISABLED",
            "auction-house searching is switched off")
    elseif reason == "timeout" and BBB.FIRST_OPEN == true then
        return BBB.LocaleLabel("AH_SEARCH_NO_ANSWER", "the auction house did not answer")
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
    -- An answer of no rows that the client does not call whole claims nothing about the
    -- market, and "the first 0 listings" is no reading a player can act on (Retail and
    -- WoW Forever; the Classic manifests keep their sentence).
    if read == 0 and BBB.FIRST_OPEN == true then
        return BBB.LocaleLabel("AH_SEARCH_NONE_SENT", "the auction house sent no listings")
    end
    if read == 1 then
        return BBB.LocaleLabel("AH_SEARCH_CHECKED_FIRST_ONE", "checked the first listing")
    end
    return BBB.FormatLabel("AH_SEARCH_CHECKED_SOME", "checked the first %d listings", read)
end

-- The sentence for a search that found no row at or below the cap, or nil where the
-- result may not make that claim. The bid-only count travels with it: the item is on the
-- house, posted where guided buying does not buy.
function BBB:AHSearchOutcomeText(result)
    if type(result) ~= "table" then return nil end
    -- Rows set aside unread are not an empty market: the count is what can be said.
    local unread = tonumber(result.versionUnread) or 0
    if unread > 0 and type(result.rows) == "table" and #result.rows == 0 then
        if unread == 1 then
            return BBB.LocaleLabel("AH_SEARCH_VARIANT_UNREAD_ONE",
                "could not tell if 1 listing is this variant")
        end
        return BBB.FormatLabel("AH_SEARCH_VARIANT_UNREAD",
            "could not tell if %d listings are this variant", unread)
    end
    if not result.soldOut then return nil end
    local bidOnly = tonumber(result.bidOnlyCount) or 0
    -- A search that carried no max price says nothing of one (Retail and WoW Forever).
    if result.capped == false and BBB.FIRST_OPEN == true then
        if bidOnly == 1 then
            return BBB.FormatLabel("AH_SEARCH_NONE_BID_ONLY_ONE",
                "nothing to buy (%d bid-only listing not shown; guided buying buys at"
                .. " buyout)", bidOnly)
        end
        if bidOnly > 0 then
            return BBB.FormatLabel("AH_SEARCH_NONE_BID_ONLY",
                "nothing to buy (%d bid-only listings not shown; guided buying buys at"
                .. " buyout)", bidOnly)
        end
        return BBB.LocaleLabel("AH_SEARCH_NONE", "nothing to buy right now")
    end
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
-- Per session. One search at a time, like the coordinator's single slot.
local active = nil           -- the search in flight, or nil
local watchSearch = nil      -- Watch's one search in flight (BBB:AHSearchWatch), or nil
local lastResult = nil       -- what the last completed search produced
local pageLedger = {}        -- pages spent per task identity THIS VISIT
local visitSpendSeen = 0     -- the coordinator's visit counter, last time we looked
local visitEpochSeen = nil   -- and its epoch, which changes when the visit does
local infoFrame = nil        -- the item-info wait's own frame
local infoWaiters = {}       -- itemId -> the search waiting on it
local infoArmed = false

-- The coordinator's view of the visit, read rather than heard: the teardown happens where
-- the value is consumed, so no event registration is needed.
local function settleVisit(self)
    local ok, state = guarded(self.AHCoordinatorState, self)
    if not ok or type(state) ~= "table" then return end
    -- The coordinator's epoch is the signal on every flavor (bumped on every show, every
    -- close it sees, and a generation change), so an allowance renews at the next visit.
    local epoch = tonumber(state.epoch) or 0
    local spent = tonumber(state.visitSearches) or 0
    if epoch ~= visitEpochSeen or spent < visitSpendSeen
        or state.auctionHouseOpen == false then
        pageLedger = {}
    end
    visitEpochSeen = epoch
    visitSpendSeen = spent
end

-- Whose page allowance a request spends: the one a caller names (`pageIdentity`), else
-- its task's, else its item's. A caller searching many items names each one's own.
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

-- Whether the ledger bounds one search's walk rather than the visit's: where no count of
-- searches ends a visit, a fresh search of an identity owes nothing to the pages earlier
-- searches of it spent.
local function ledgerPerSearch(self)
    local ok, uncounted = guarded(self.AHVisitUncounted, self)
    return ok and uncounted == true
end

-- A request that walks on from a page an earlier search reached (the legacy "check more"
-- walk), rather than a search of its own.
local function continuesWalk(request)
    return (tonumber(request.page) or 0) > 0
end

local function spendPage(identity)
    pageLedger[identity] = pagesSpent(identity) + 1
end

-- ── The item-info wait ──────────────────────────────────────────────────────
--
-- Registered only while a search waits, on a frame built at the first wait. The event is
-- an accelerator; the deadline is the guarantee, so each registration is protected.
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
    if search.watch then
        -- Watch's answer is Watch's alone, never the last result a surface reads. It is
        -- told whether the client call went out, which a refusal word cannot say.
        if watchSearch == search then watchSearch = nil end
        if callable(search.onDone) then
            pcall(search.onDone, ok, result, reason, search.issued == true)
        end
        return
    end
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

-- Whether the surface a search was asked from says it is out of sight now (`request.inSight`).
local function outOfSight(search)
    if search.inSight == nil then return false end
    local ok, shown = pcall(search.inSight)
    return ok and shown == false
end

-- ── Result assembly, shared by both lanes ───────────────────────────────────

-- Did the sort take? Checked over every priced row read, in order, its unit price never
-- falling (compared in total space). A check that compared nothing confirms nothing: a
-- walk with one priced row reports what it read, not the market.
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

    -- Two refusals for one observation, the specific first: a name cut to fit, with the
    -- walk unexhausted, explains an empty answer without impugning the query shape.
    if matched == 0 and search.truncated and not search.exhausted then
        return finish(self, search, false, nil, "name_too_long_for_search")
    end
    -- The shape gate, before anything is said about the market.
    if matched == 0 and not search.shapeProven then
        return finish(self, search, false, nil, "search_shape_unverified")
    end
    if matched > 0 then self:AHSearchRecordShapeProof(search.generation) end

    local numTotal = search.numTotal
    -- `numTotal`'s scope is [H]. Absent, non-integral or SMALLER than what we
    -- actually read are all one answer: it is not a number a sentence may quote.
    local totalTrusted = numTotal ~= nil and numTotal >= search.rowsRead
    local whole
    if search.generation == "modern" then
        -- The client's whole set, read to its last row: a read the work budget or the row
        -- cap stopped short is a sample.
        whole = search.hasFullResults == true and not search.budgetStopped
            and search.rowsRead >= (tonumber(search.rowsHeld) or 0)
    else
        whole = totalTrusted and search.rowsRead >= numTotal
    end

    -- Every matching row is the player's own: refused rather than reported empty, and on
    -- the modern lane said of the rows read where they were not the whole listing.
    if matched > 0 and search.ownCount == matched then
        return finish(self, search, false, nil,
            (whole or search.generation ~= "modern") and "own_auction_only"
                or "own_only_in_sample")
    end

    local eligible, overCap, rankReason = self:AHSearchRank(rows, {
        capCopper = search.capCopper, qty = search.qty,
        maxTotalCopper = search.maxTotalCopper,
    })
    if rankReason then return finish(self, search, false, nil, rankReason) end

    local sorted = search.sortPinned and sortConfirmed(search)
    -- A subset speaks for the market only when it read the cheapest rows (the sort pinned
    -- and confirmed) and found some of our item among them; a sample that matched nothing
    -- proves nothing. A plan's ceiling breaks that order (a smaller stack past the window
    -- can fit the ceiling), so a sample holding a row the ceiling ruled out says nothing
    -- of the rows it did not read.
    local ceilingRuledOut = false
    for _, entry in ipairs(overCap) do
        if entry.overCeiling then
            ceilingRuledOut = true
            break
        end
    end
    local sampleSpeaksForTheMarket = search.sortPinned and sorted
        and search.matched > search.ownCount and not ceilingRuledOut
    local versionDropped = tonumber(search.versionDropped) or 0
    local versionUnread = tonumber(search.versionUnread) or 0
    -- A reading whose rows were set aside as other versions did not find the market empty.
    local soldOut = #eligible == 0 and search.shapeProven
        and (whole or sampleSpeaksForTheMarket) and versionDropped == 0 and versionUnread == 0

    -- The player's own buyout listings among the rows read, by unit price, cheapest first:
    -- what stands at a price whoever holds it (BaitListing.lua). Nil where there are none.
    local ownLevels = nil
    do
        local byUnit, units = {}, {}
        for _, entry in ipairs(rows) do
            local count = tonumber(entry.count) or 0
            local buyout = tonumber(entry.buyoutCopper) or 0
            local mine = entry.own and count or tonumber(entry.ownUnits) or 0
            if mine > 0 and count > 0 and buyout > 0 then
                local unit = math.floor(buyout / count)
                if unit >= 1 then
                    if byUnit[unit] == nil then units[#units + 1] = unit end
                    byUnit[unit] = (byUnit[unit] or 0) + mine
                end
            end
        end
        if #units > 0 then
            table.sort(units)
            ownLevels = {}
            for index, unit in ipairs(units) do
                ownLevels[index] = { unit = unit, units = byUnit[unit] }
            end
        end
    end

    local result = {
        generation = search.generation,
        itemId = search.itemId,
        commodity = search.commodity or false,
        rows = eligible,
        ownLevels = ownLevels,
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
        capped = search.capCopper ~= nil,
        ownCount = search.ownCount,
        bidOnlyCount = search.bidOnlyCount,
        droppedRows = search.droppedRows,
        versionDropped = versionDropped,
        versionUnread = versionUnread,
        keyDropped = tonumber(search.keyDropped) or 0,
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
    -- A press or a pick (band P0, not the cancel scan's) with no cap: a capped answer's rows
    -- stop at the cap, so the price past a bait could be missing from it.
    if search.generation == "modern" and search.band == "P0" and search.family ~= "cancel"
        and not search.watch and search.capCopper == nil and search.maxTotalCopper == nil
        and callable(self.AHSeenNoteSearch) then
        pcall(self.AHSeenNoteSearch, self, search.itemId,
            search.houseSuffix or (search.houseKey and search.houseKey.itemSuffix), result)
    end
    return finish(self, search, true, result, nil)
end

-- ── The legacy lane ─────────────────────────────────────────────────────────

-- The sort pin, Scanner.lua's pinListSort call: SortAuctionSetSort sets the criteria the
-- next query carries (never SortAuctionApplySort, which re-sorts the player's view).
-- Honours BBB.SCAN_PIN_SORT; contained through BBB.ClientCall.
local SORT_PIN_ARGS = { "list", "unitprice", false }

local function pinSort(self)
    if BBB.SCAN_PIN_SORT == false then return false end
    if not callable(_G.SortAuctionSetSort) then return false end
    local ok = BBB.ClientCallAll(_G.SortAuctionSetSort,
        SORT_PIN_ARGS[1], SORT_PIN_ARGS[2], SORT_PIN_ARGS[3])
    return ok and true or false
end

-- The item id a legacy row is for: return 17, else the link's item string. A caged pet's
-- battlepet link parses to nil, which is right: that id has already refused.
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
        -- The work budget is enforced here, where the rows are walked; a read that stopped
        -- early is recorded.
        if budgetMs > 0 and (nowSeconds() - startedAt) * 1000 >= budgetMs
            and index < numBatch then
            search.budgetStopped = true
            break
        end
    end
    -- Rows read from the frame, not rows surviving the id filter, or `rowsRead ==
    -- numTotal` could never hold for a shared name.
    search.rowsRead = search.rowsRead + read
    search.pageReads[search.page] = read
    return search.rows
end

-- ── The walk ends on the winner's page ──────────────────────────────────────
--
-- A legacy row is an index into the page the client's browse list holds, which after a
-- walk is the LAST page walked; a winner on an earlier page would arm a press that can
-- only stop on `wrong_page`. A search whose answer arms a purchase (`endOnWinnersPage`)
-- reads the winner's page once more, in place: its old rows go and its new ones are
-- ranked with the rest, on the same allowance and pacing as any page. A query that
-- cannot go reports the walk as read, and Load page stays the way to the winner.

-- The page the ranked winner sits on, where the walk ended elsewhere, or nil.
local function winnersPage(self, search)
    if not search.endOnWinnersPage or search.reread ~= nil or search.pagesRead < 2 then
        return nil
    end
    local eligible = self:AHSearchRank(search.rows, { capCopper = search.capCopper,
        qty = search.qty, maxTotalCopper = search.maxTotalCopper })
    if type(eligible) ~= "table" then return nil end
    local winner = self:AHSearchBuyRows(eligible)[1]
    local page = type(winner) == "table" and tonumber(winner.page) or nil
    if page == nil or page == search.page then return nil end
    return page
end

-- The re-read page's old rows and counts, taken out as its new answer is read. The sort
-- evidence restarts its chain at the page's first row: the page before it in the frame
-- is no longer the page before it in the walk.
local function dropPageRows(search, page)
    local kept = {}
    for _, entry in ipairs(search.rows) do
        if entry.page == page then
            search.matched = search.matched - 1
            if entry.own then
                search.ownCount = search.ownCount - 1
            elseif entry.bidOnly then
                search.bidOnlyCount = search.bidOnlyCount - 1
            end
        else
            kept[#kept + 1] = entry
        end
    end
    search.rows = kept
    search.rowsRead = math.max(0, search.rowsRead - (tonumber(search.pageReads[page]) or 0))
    search.sortLastBuyout, search.sortLastCount = nil, nil
end

local function issueLegacyPage(self, search)
    local ceiling = math.max(1, math.floor(tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20))
    if pagesSpent(search.identity) >= ceiling then
        -- Past the allowance with nothing read: no query, and no market either.
        if search.pagesRead == 0 then
            finish(self, search, false, nil, "item_pages_spent")
            return false, "item_pages_spent"
        end
        if search.reread == nil then search.exhausted = false end
        return completeSearch(self, search)
    end
    local spec = {
        band = search.band,
        family = search.family,
        runToken = search.runToken,
        name = search.queryText,
        exactMatch = search.exactMatch,
        page = search.page,
        -- The adapter owns the paging retry, so the coordinator's deferral is declined.
        __deferredOnce = true,
        issue = function(request)
            search.sortPinned = pinSort(self) or search.sortPinned
            _G.QueryAuctionItems(request.name, nil, nil, request.page, nil, nil,
                false, request.exactMatch, nil)
        end,
        read = function()
            if search.reread ~= nil then dropPageRows(search, search.reread) end
            return readLegacyPage(self, search)
        end,
        onDone = function(ok, _rows, reason)
            if search.done then return end
            if not ok then
                if search.pagesRead > 0 then
                    -- A page we never got is coverage we do not have, and the
                    -- coverage sentence already says so. Report what was read.
                    if search.reread == nil then search.exhausted = false end
                    return completeSearch(self, search)
                end
                return finish(self, search, false, nil,
                    refusalFor(self, reason))
            end
            if search.reread ~= nil then
                -- The winner's page, read again: a page of the allowance, not of the walk.
                spendPage(search.identity)
                return completeSearch(self, search)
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
                local page = winnersPage(self, search)
                if page == nil then return completeSearch(self, search) end
                search.reread, search.page = page, page
                return issueLegacyPage(self, search)
            end
            search.page = search.page + 1
            return issueLegacyPage(self, search)
        end,
    }
    local id, reason, retryAfter = self:AHRequest(spec)
    if id then return true end
    if reason == "throttled" and retryAfter and retryAfter > 0 and not search.retried then
        -- One re-attempt when the pacing gate reopens; a second refusal is reported, not
        -- re-armed.
        local timer = _G.C_Timer
        if type(timer) == "table" and callable(timer.After) then
            search.retried = true
            pcall(timer.After, retryAfter, function()
                if search.done then return end
                if outOfSight(search) then
                    return finish(self, search, false, nil, "surface_hidden")
                end
                issueLegacyPage(self, search)
            end)
            return true
        end
    end
    if search.pagesRead > 0 then
        if search.reread == nil then search.exhausted = false end
        completeSearch(self, search)
        return true
    end
    finish(self, search, false, nil, refusalFor(self, reason))
    return false
end

-- The legacy targeted search: one item, up to AHC_MAX_PAGES pages, every row filtered by
-- item id even under exactMatch (a name match, shared by suffix variants). `request` is
-- `{ itemId, suffixId?, variant?, capCopper?, maxTotalCopper?, qty?, band?, family?,
-- taskUid?, onDone? }`. Answers whether a search started, else the refusal word.
function BBB:AHSearchLegacy(request)
    local search = request.__search
    if not search then return false, "client_error" end
    -- The legacy query is a name, which no house key or version reaches.
    if search.houseKey or search.houseSuffix ~= nil then
        finish(self, search, false, nil, "item_key_ambiguous")
        return false, "item_key_ambiguous"
    end
    local name = self:AHSearchItemName(search.itemId)
    if not name then
        -- Uncached is normal for a shopping list (items not held): ask, wait, and refuse
        -- honestly if the client still cannot answer.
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

-- Whether the client holds an item's data, read with no message; a client with no such
-- read, or one that raised, is taken to hold it.
local function itemDataCached(itemId)
    local ns = _G.C_Item
    if type(ns) ~= "table" or not callable(ns.IsItemDataCachedByID) then return true end
    local ok, cached = pcall(ns.IsItemDataCachedByID, itemId)
    return not ok or BBB.PlainValue(cached) ~= false
end

-- The item keys whose last read the client answered, by their four cells: a read of one
-- sends nothing. Only a watch search's version ladder asks.
local heldKeys = {}

local function keyCells(key)
    return ("%s:%s:%s:%s"):format(tostring(key.itemID or 0), tostring(key.itemLevel or 0),
        tostring(key.itemSuffix or 0), tostring(key.battlePetSpeciesID or 0))
end

-- The item-key ladder, three client facts:
--   (a) GetItemKeyInfo answers: refuse an id-only key that cannot address the item
--       (equipment, pets), and take the result lane from `isCommodity`;
--   (b) it exists but answers nil (uncached): wait, then refuse `item_info_unavailable`;
--   (c) it is absent: refuse equipment by item class, else proceed, and let the results
--       event name the lane (see readModernRows).
-- Never GetItemCommodityStatus: it takes an ItemLocation (a slot the player holds), and
-- raises on an item key. `exact` is a house key (AHSearchHouseKey), whose item level and
-- suffix address the one version, so an equippable is no refusal there. Answers the
-- verdict, the refusal word, and the key info.
local function itemKeyVerdict(self, ns, key, itemId, exact)
    if not callable(ns.GetItemKeyInfo) then
        local fn = itemInfoFn()
        if fn and not exact then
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
    -- The guided search's wait hears an answer this read itself brings (resolveInfoWait).
    local guided = active ~= nil and not active.done and active.itemId == itemId
    if guided then armInfoEvents(self) end
    local ok, info = pcall(ns.GetItemKeyInfo, key)
    if guided and next(infoWaiters) == nil then disarmInfoEvents() end
    if not ok then return "refuse", "item_info_unavailable" end
    if type(key) == "table" then heldKeys[keyCells(key)] = type(info) == "table" or nil end
    if info == nil then
        -- A read that answers nothing may ask the server: Watch counts it as a message.
        if watchSearch ~= nil and not watchSearch.done then
            watchSearch.keyInfoMissed = true
            guarded(self.WatchKeyInfoMissed, self)
        end
        return "wait", nil
    end
    if type(info) ~= "table" then return "refuse", "item_info_unavailable" end
    if (info.isEquipment == true and not exact) or info.battlePetLink ~= nil
        or info.isPet == true then
        return "refuse", "item_key_ambiguous"
    end
    if type(info.isCommodity) ~= "boolean" then
        return "refuse", "search_shape_unverified"
    end
    return "proceed", nil, info
end

-- The time-left band, 1..4, in the one scale every reader uses. Modern item rows shift
-- the 0-based enum; commodity rows state seconds, placed by the client's band edges where
-- GetTimeLeftBandInfo answers, else these. A row stating neither gets no band.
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

-- The results events that name the commodity lane: where no key info could say it first
-- (arm c), the answering event is the client's own classification.
local COMMODITY_RESULT_EVENTS = {
    COMMODITY_SEARCH_RESULTS_UPDATED = true,
    COMMODITY_SEARCH_RESULTS_ADDED = true,
}

-- The client's own verdict on a row another of this account's characters sells
-- (Blizzard's AuctionHouseUtil.IsOwnedAuction): one owner flagged the account's, or two
-- flagged this character's and the account's. `containsAccountItem` never names this
-- character, which `containsOwnerItem` does.
local function accountOwnsRow(info)
    if info.containsAccountItem ~= true or type(info.owners) ~= "table" then return false end
    local owners = #info.owners
    return owners == 1 or (owners == 2 and info.containsOwnerItem == true)
end

-- A commodity row is a price tier pooling every seller's units, and `containsOwnerItem`
-- says only that some are ours. The split is the client's own count (`numOwnerItems`, this
-- character's units); the rest competes at the tier's price. Answers how many compete, or
-- nil where the tier stays ours (all of it, or no count to split by). `owners[]` decides
-- only one thing, keeping a tier ours: a list naming every owner the tier counts, each of
-- them this account (an alt's units, or the client's account verdict). The client lists
-- this character as `player`.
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
        if (ours or accountOwnsRow(info)) and listed > 0 and total <= listed then
            return nil
        end
    end
    return quantity - mine
end

-- How one modern row divides between this account and the market: whether all of it is
-- ours, how many of its units compete (the whole row, or a commodity tier's rest), and
-- whether its owner went unread. One rule for the ranker below and for the buy lane's
-- re-read and fill (`BBB:AHSearchModernRowShare`), so the two never disagree on a row.
local function modernRowShare(names, info, quantity, commodity)
    local account = info.containsAccountItem == true
    -- On a commodity tier the account flag says only that some units are an alt's.
    local own = info.containsOwnerItem == true or accountOwnsRow(info)
        or (commodity and account)
    if not own and type(info.owners) == "table" then
        for _, owner in ipairs(info.owners) do
            if isOwnSeller(names, owner) then
                own = true
                break
            end
        end
    end
    if not own then return false, quantity, false end
    if not commodity then return true, 0, false end
    local rest = sharedTierRest(names, info, quantity)
    if rest == nil then return true, 0, false end
    -- Flagged ours yet none counted this character's: an alt's units, or readings that
    -- disagree, in a number nobody can read, so the owner is unread and neither lane acts
    -- on the tier alone.
    return false, rest, rest == quantity and (info.containsOwnerItem == true or account)
end

-- The other sellers one modern row names, as a list with `count`, how many the game counts
-- there beyond this account (a row may count more owners than it names, and never fewer than
-- the names). Nil where nobody else can be told from the account: a row flagged as holding
-- another of its characters' auctions whose owners the roster names none of. The client lists
-- this character as `player`.
local function otherSellers(names, me, info)
    local owners = BBB.PlainValue(info.owners)
    local out, ours, alt = {}, 0, false
    for _, listed in ipairs(type(owners) == "table" and owners or {}) do
        local owner = BBB.PlainValue(listed)
        if owner == "player" then
            ours = ours + 1
        elseif isOwnSeller(names, owner) then
            ours = ours + 1
            alt = alt or BBB.FoldCase(owner) ~= me
        elseif type(owner) == "string" and owner ~= "" then
            out[#out + 1] = owner
        end
    end
    local account = BBB.PlainValue(info.containsAccountItem) == true
    if account and not alt then return nil end
    ours = math.max(ours, (BBB.PlainValue(info.containsOwnerItem) == true and 1 or 0)
        + (account and 1 or 0))
    out.count = math.max(#out, (tonumber(BBB.PlainValue(info.totalNumberOfOwners)) or 0) - ours)
    return out.count > 0 and out or nil
end

--- The account's share of one modern search result row (a `GetItemSearchResultInfo` or
--- `GetCommoditySearchResultInfo` table): whether all of it is ours, how many units
--- compete, and whether its owner went unread. Nil for a row with no readable quantity.
function BBB:AHSearchModernRowShare(info, commodity)
    if type(info) ~= "table" then return nil end
    local quantity = tonumber(info.quantity)
    if quantity == nil or quantity <= 0 then return nil end
    return modernRowShare(ownNames(self), info, quantity, commodity == true)
end

-- ── The buy lane's one reading of a commodity answer ────────────────────────
--
-- The server fills a stackable purchase from the cheapest units it sells, across a price's
-- owners as it likes, and never sells this character its own. So the buy lane reads every
-- tier one way, cheapest first: the ranker (readModernRows, BBB:AHSearchRank's marks and
-- BBB:AHSearchBuyRows) and AHBuy.lua's fill and its in-click recheck all walk it. A tier is
-- "own" (wholly this character's by its own count: skipped), "open" (units neither of the
-- client's two flags nor a name of the roster's says are the account's: counted, whatever the
-- length of the owners list, which only adds evidence), or "held" (anything else: no unit at
-- or past its price is part of a fill), with why: "tier" where the account's other characters
-- may sell in it, "read" where the answer contradicts itself or cannot say. Answers the
-- class, the units a fill may count, the price (nil where none reads) and the quantity.
local function buyTier(names, me, info)
    local price = tonumber(info.unitPrice)
    if price == nil or price <= 0 or price ~= math.floor(price) then
        return "held", 0, nil, nil, "read"
    end
    local quantity = tonumber(info.quantity)
    if quantity == nil or quantity <= 0 or quantity ~= math.floor(quantity)
        or not productSafe(price, quantity) then
        return "held", 0, price, nil, "read"
    end
    local mine, own = tonumber(info.numOwnerItems), info.containsOwnerItem == true
    if own and mine == quantity then return "own", 0, price, quantity end
    if info.containsAccountItem == true then return "held", 0, price, quantity, "tier" end
    local listed = false
    for _, owner in ipairs(type(info.owners) == "table" and info.owners or {}) do
        if owner == "player" or (me ~= nil and isOwnSeller(me, owner)) then
            listed = true
        elseif isOwnSeller(names, owner) then
            return "held", 0, price, quantity, "tier"
        end
    end
    if not own then
        if listed or (mine ~= nil and mine ~= 0) then return "held", 0, price, quantity, "read" end
        return "open", quantity, price, quantity
    end
    if mine == nil or mine <= 0 or mine >= quantity or mine ~= math.floor(mine) then
        return "held", 0, price, quantity, "read"
    end
    return "open", quantity - mine, price, quantity
end

local function priceOf(info) return tonumber(info.unitPrice) end

--- A walk of one commodity answer for the buy lane: `walk.row(info)` per row in the order
--- the client answers (nil for a row it would not hand over) answers that row's class, the
--- units a fill may count, its price and its quantity; `walk.finish(total, read)` answers
--- the cheapest price no unit at or past which is part of a fill (or nil), and the cheapest
--- held by a tier the account's other characters may sell in: a unit at or past that one is
--- held as "tier", any other held unit as "read". A row with no price holds from the last
--- price read before it (from nothing where none was), the rows past those read from the
--- last price read, and an answer out of price order around either from nothing.
function BBB:AHSearchBuyWalk()
    local names = ownNames(self)
    local player = BBB:GetPlayerName()
    local me = type(player) == "string" and player ~= ""
        and { [BBB.FoldCase(player)] = true, [HERE] = names[HERE] } or nil
    local walk, last, ordered, unseen = {}, nil, true, false
    local function hold(price, why)
        if walk.from == nil or price < walk.from then walk.from = price end
        if why == "tier" and (walk.tierFrom == nil or price < walk.tierFrom) then
            walk.tierFrom = price
        end
    end
    function walk.row(info)
        local class, units, price, quantity, why = "held", 0, nil, nil, "read"
        if type(info) == "table" then
            local ok
            ok, class, units, price, quantity, why = pcall(buyTier, names, me, info)
            if not ok then
                -- A share that cannot be read holds from its own price where that reads.
                local okPrice, read = pcall(priceOf, info)
                price = okPrice and read ~= nil and read > 0 and read == math.floor(read) and read or nil
                class, units, quantity, why = "held", 0, nil, "read"
            end
        end
        if price == nil then
            unseen = true
            hold(last or 0, "read")
            return "held", 0, nil, nil
        end
        if last ~= nil and price < last then ordered = false end
        last = price
        if class == "held" then hold(price, why) end
        return class, units, price, quantity
    end
    function walk.finish(total, read)
        if read < total then
            unseen = true
            hold(last or 0, "read")
        end
        if unseen and not ordered then hold(0, "read") end
        return walk.from, walk.tierFrom
    end
    return walk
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
    -- Idempotent: an `_ADDED` event re-reads the full set rather than appending, so two
    -- events for one page give one list.
    search.rows = {}
    search.matched, search.ownCount, search.bidOnlyCount, search.droppedRows = 0, 0, 0, 0
    search.versionDropped, search.versionUnread, search.keyDropped = 0, 0, 0
    local version = search.houseSuffix
    resetSortEvidence(search)
    local names = search.ownNames
    local player = BBB:GetPlayerName()
    local me = type(player) == "string" and BBB.FoldCase(player) or nil
    local count
    if search.commodity then
        local ok, n = guarded(ns.GetNumCommoditySearchResults, search.itemId)
        count = ok and (tonumber(n) or 0) or 0
    else
        local ok, n = guarded(ns.GetNumItemSearchResults, search.itemKey)
        count = ok and (tonumber(n) or 0) or 0
    end
    search.rowsHeld = count
    -- The buy lane's own reading of every row read (BBB:AHSearchBuyWalk), beside the rows
    -- every lane ranks.
    local walk = search.commodity and self:AHSearchBuyWalk() or nil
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
        if walk ~= nil then walk.row(ok and info or nil) end
        -- Field names are patch-volatile: each is checked, and an unreadable row is
        -- dropped, never defaulted (a zero buyout would read as free).
        if not ok or type(info) ~= "table" then
            search.droppedRows = search.droppedRows + 1
        else
            local quantity = tonumber(info.quantity)
            local buyout, perAuction
            if search.commodity then
                local unit = tonumber(info.unitPrice)
                if unit and quantity and productSafe(unit, quantity) then
                    buyout = unit * quantity
                end
            else
                buyout = tonumber(info.buyoutAmount)
                -- `buyoutAmount` is nilable (a bid-only posting): only a row stating a bid
                -- is a listing; one missing both stays dropped.
                if buyout == nil
                    and (tonumber(info.minBid) ~= nil or tonumber(info.bidAmount) ~= nil) then
                    buyout = 0
                elseif buyout ~= nil and buyout > 0 and quantity and quantity >= 1 then
                    -- An item row of N is N auctions of one item, each at `buyoutAmount`
                    -- (one purchase sends its auctionID and that amount): the row's total
                    -- is N times it, and a total that cannot be formed exactly is unread.
                    if productSafe(buyout, quantity) then
                        perAuction = buyout
                        buyout = buyout * quantity
                    else
                        buyout = nil
                    end
                end
            end
            local proven = true
            if version ~= nil and quantity and quantity > 0 and buyout ~= nil then
                -- Every row under a line's key is proven that line's version before it
                -- can rank; one that is not still says how the listing is sorted.
                local unreadVersion
                proven, unreadVersion = self:AHSearchVersionProven(info, search.itemKey,
                    search.itemId, version)
                if not proven then
                    if unreadVersion then
                        search.versionUnread = search.versionUnread + 1
                    else
                        search.versionDropped = search.versionDropped + 1
                    end
                    noteSortEvidence(search, buyout, quantity)
                end
            elseif quantity and quantity > 0 and buyout ~= nil and type(info.itemKey) == "table"
                and search.houseKey ~= nil and type(search.itemKey) == "table"
                and (tonumber(search.itemKey.itemSuffix) or 0) ~= 0
                and self:AHSearchChecksRowKeys() then
                -- A held slot's version, searched by the slot's own key: a row whose own
                -- key names another item, another suffix or a pet is another version's
                -- listing, never this one's competition. A key that names no item or no
                -- suffix says nothing either way, and the row stays.
                local own = info.itemKey
                local ownId, ownSuffix = tonumber(own.itemID), tonumber(own.itemSuffix) or 0
                if (ownId ~= nil and ownId ~= search.itemId)
                    or (ownSuffix ~= 0 and ownSuffix ~= tonumber(search.itemKey.itemSuffix))
                    or (tonumber(own.battlePetSpeciesID) or 0) ~= 0 then
                    proven = false
                    search.versionDropped = search.versionDropped + 1
                    search.keyDropped = (search.keyDropped or 0) + 1
                    noteSortEvidence(search, buyout, quantity)
                end
            end
            if not quantity or quantity <= 0 or buyout == nil then
                search.droppedRows = search.droppedRows + 1
            elseif proven then
                local band
                if search.commodity then
                    band = bandFromSeconds(ns, info.timeLeftSeconds)
                else
                    band = bandFromEnum(info.timeLeft)
                end
                local own, competing, unread =
                    modernRowShare(names, info, quantity, search.commodity == true)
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
                    own = own,
                    perAuctionCopper = perAuction,
                }
                if not own and competing ~= quantity then
                    -- The competing units alone, at the tier's unit price (exact), and
                    -- beside them how many of the tier are this character's.
                    entry.count = competing
                    entry.buyoutCopper = tonumber(info.unitPrice) * competing
                    entry.ownUnits = quantity - competing
                end
                if unread then entry.hasAllInfo, entry.ownerUnread = false, true end
                -- Whose the competing units are, for a price that has to be more than one
                -- seller's (BBB.SellersAt).
                if not own and not unread then entry.sellers = otherSellers(names, me, info) end
                if version ~= nil then
                    entry.houseSuffix, entry.itemLink = version, info.itemLink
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
    if walk ~= nil then
        -- Stamped on the rows, so a re-rank of what the reading offered (a line's edited
        -- max price) holds where this one did, the held tiers themselves not among them.
        local from, tierFrom = walk.finish(count, read)
        if from ~= nil then
            for _, entry in ipairs(search.rows) do
                if entry.buyoutCopper >= from * entry.count then
                    entry.buyStop = (tierFrom ~= nil and entry.buyoutCopper >= tierFrom * entry.count)
                        and "tier" or "read"
                end
            end
        end
    end
    local whole
    if search.commodity then
        local ok, full = guarded(ns.HasFullCommoditySearchResults, search.itemId)
        whole = ok and full == true
    else
        local ok, full = guarded(ns.HasFullItemSearchResults, search.itemKey)
        whole = ok and full == true
    end
    -- No whole-listing predicate is the weaker answer: "checked the first N listings".
    search.hasFullResults = whole and true or false
    return search.rows
end

-- ── A search the house never answered, sent once more ───────────────────────
--
-- Where the caller asked (`resendOnce`), a search the coordinator cancelled `timeout` with
-- nothing read goes out once more by itself, a second later: a query a timer paces, never an
-- action. Only while the caller still wants it (`resendWanted`) and no Post, Buy next or Cancel
-- next is on offer anywhere, since a message of ours would shut the game's gate under it (a
-- registry of presses that cannot be read counts as one on offer); at the second's end that is
-- asked again, and a search no longer wanted ends `timeout` as it would have.
local RESEND_FAMILIES = { buy = true, post = true, cancel = true }
local issueModernSearch

local function resendWanted(search)
    if search.done or active ~= search then return false end
    if callable(search.resendWanted) then
        local ok, wanted = pcall(search.resendWanted)
        if not ok or wanted ~= true then return false end
    end
    local ui = BBB.UI
    local read = type(ui) == "table" and ui.ConfirmPressOnOffer or nil
    if not callable(read) then return false end
    local ok, offered = pcall(read, RESEND_FAMILIES)
    return ok and offered == false
end

local function resendOnce(self, search)
    if search.resendOnce ~= true or search.resent then return false end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) or not resendWanted(search) then
        return false
    end
    search.resent = true
    local seconds = math.max(0, tonumber(BBB.AH_SEARCH_RESEND_SECONDS) or 1)
    return (pcall(timer.After, seconds, function()
        if search.done or active ~= search then return end
        if not resendWanted(search) then
            return finish(self, search, false, nil, refusalFor(self, "timeout"))
        end
        search.resume, search.page = false, 0
        issueModernSearch(self, search)
    end))
end

issueModernSearch = function(self, search)
    local ns = modernNamespace()
    if not ns then return finish(self, search, false, nil, "adapter_disabled") end
    -- A watch search is one first page outside the page ledger: it never pages, parks or
    -- retries, and its pacing is AHWatch.lua's own.
    local watching = search.watch == true
    local ceiling = math.max(1, math.floor(tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20))
    if not watching and pagesSpent(search.identity) >= ceiling then
        -- Past the allowance with nothing read: no query, and no market either.
        if search.pagesRead == 0 then
            finish(self, search, false, nil, "item_pages_spent")
            return false, "item_pages_spent"
        end
        return completeSearch(self, search)
    end
    local spec = {
        band = search.band,
        family = search.family,
        runToken = search.runToken,
        itemKey = search.itemKey,
        -- A version's answer is its own key's, never another suffix's of the item.
        exactKey = search.houseSuffix ~= nil,
        -- A held slot's key is answered under its own suffix (Retail and WoW Forever); a
        -- commodity's event names a plain item id, matched by that id.
        versionKey = search.houseKey ~= nil and search.commodity ~= true
            and self:AHSearchChecksRowKeys(),
        resume = search.resume == true,
        timeout = watching and search.timeout or nil,
        __deferredOnce = true,
        issue = function(request)
            if watching then
                search.issued = true
                -- Watch holds the id before the client call, which can answer inside it.
                if type(request) == "table" then guarded(search.onIssued, request.id) end
            end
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
                if reason == "timeout" and resendOnce(self, search) then return end
                return finish(self, search, false, nil,
                    refusalFor(self, reason))
            end
            search.pagesRead = search.pagesRead + 1
            if not watching then spendPage(search.identity) end
            if search.matched > 0 then search.shapeProven = true end
            if search.matched == 0 then
                -- A zero-row completion right behind a stranger's event is the
                -- false-sold-out case; only the coordinator saw that event.
                local trustOk, trustworthy = guarded(self.AHZeroRowsTrustworthy, self)
                if trustOk and trustworthy == false then
                    return finish(self, search, false, nil, "search_shape_unverified")
                end
            end
            local more = math.max(0, math.floor(
                tonumber(BBB.AH_SEARCH_MAX_REQUEST_MORE) or 2))
            if not watching and not search.hasFullResults and search.requestedMore < more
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
    if id then
        if watching then search.requestId = id end
        return true
    end
    if watching then
        finish(self, search, false, nil, refusalFor(self, reason))
        return false
    end
    if reason == "throttled" and retryAfter and retryAfter > 0 then
        -- The client's own gate is a wait, not a refusal: IsThrottledMessageSystemReady()
        -- is shut for every throttled message's round trip, so the search parks on the
        -- coordinator and goes out when the gate reopens, the visit ends, or it is cancelled.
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
                -- Sent only with its surface in sight; one out of sight ends preempted, for the
                -- surface to read again on its return.
                pcall(timer.After, retryAfter, function()
                    if search.done then return end
                    if outOfSight(search) then
                        return finish(self, search, false, nil, "surface_hidden")
                    end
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

-- The price sort the query carries, then the query; a missing sort enum refuses (wrong
-- sorts return nothing silently, which would read as sold out).
local function modernIssue(self, search)
    local enum = _G.Enum
    local order = type(enum) == "table" and enum.AuctionHouseSortOrder or nil
    if type(order) ~= "table" or order.Price == nil then
        finish(self, search, false, nil, "search_shape_unverified")
        return false, "search_shape_unverified"
    end
    search.sorts = { { sortOrder = order.Price, reverseSort = false } }
    -- `separateOwnerItems = true` splits the player's own listings out on the client.
    search.sortPinned = true
    return issueModernSearch(self, search)
end

-- A line's version (`search.houseSuffix`): the key the game makes, then the ladder read
-- for it. A level-0 key is an item the client has not loaded, whose query the house
-- would answer under another key, so it waits. A key info that answers nothing does not
-- wait (a version nobody has listed may never have one): every row is proven by its own
-- key and link instead, and gear is never a commodity. Answers `proceed`, `wait` or
-- `refuse` with its word.
local function versionLadder(self, ns, search)
    local key = self:AHSearchVersionKey(search.itemId, search.houseSuffix)
    if not key then return "refuse", "search_shape_unverified" end
    search.itemKey = key
    if tonumber(key.itemLevel or 0) == 0 then return "wait", nil end
    if not callable(ns.GetItemKeyInfo) then return "refuse", "search_shape_unverified" end
    -- A watch search reads only a key the client answered before: a read that answers
    -- nothing may ask the server, and Watch makes that read in a send slot of its own.
    if search.watch and not heldKeys[keyCells(key)] then
        search.keyUnread = true
        search.commodity = false
        return "proceed", nil
    end
    local verdict, reason, info = itemKeyVerdict(self, ns, key, search.itemId, true)
    if verdict == "refuse" then return verdict, reason end
    if verdict == "wait" then
        if search.watch then return "wait", nil end
        requestItemData(search.itemId)
    elseif info.isCommodity == true then
        return "refuse", "item_key_ambiguous"
    end
    search.commodity = false
    return "proceed", nil
end

-- The modern targeted search: the item key is built, its ambiguity detected, the
-- commodity status picks the result lane, and a missing sort enum refuses (wrong sorts
-- return nothing silently, which would read as sold out). Same `request` and answers as
-- the legacy lane.
function BBB:AHSearchModern(request)
    local search = request.__search
    if not search then return false, "client_error" end
    local ns = modernNamespace()
    if not ns or not callable(ns.SendSearchQuery) then
        return finish(self, search, false, nil, "adapter_disabled") or false
    end
    local exact = search.houseKey
    if search.houseSuffix ~= nil then
        local verdict, reason = versionLadder(self, ns, search)
        if verdict == "refuse" then
            finish(self, search, false, nil, reason)
            return false, reason
        end
        if verdict == "wait" then
            if search.watch then
                -- A key with no level is an item the client has not loaded, asked for as the
                -- turn's one message; a read that answered nothing was that message itself.
                if not search.keyInfoMissed then
                    requestItemData(search.itemId)
                    guarded(self.WatchItemDataAsked, self)
                end
                finish(self, search, false, nil, "item_info_unavailable")
                return false, "item_info_unavailable"
            end
            return self:AHSearchAwaitItemInfo(search, function()
                search.itemKey = nil
                return self:AHSearchModern(request)
            end)
        end
        return modernIssue(self, search)
    end
    if not search.itemKey then
        local built = nil
        if callable(ns.MakeItemKey) then
            local ok, key
            if exact then
                ok, key = pcall(ns.MakeItemKey, search.itemId, exact.itemLevel, exact.itemSuffix)
            else
                ok, key = pcall(ns.MakeItemKey, search.itemId)
            end
            if ok and type(key) == "table" then built = key end
        end
        search.itemKey = built or exact or { itemID = search.itemId }
    end
    if search.watch and not itemDataCached(search.itemId) then
        -- An item the client has not loaded is asked for as the turn's one message, its key
        -- unread, and the line is passed over until its next turn.
        requestItemData(search.itemId)
        guarded(self.WatchItemDataAsked, self)
        finish(self, search, false, nil, "item_info_unavailable")
        return false, "item_info_unavailable"
    end
    local verdict, reason, keyInfo = itemKeyVerdict(self, ns, search.itemKey, search.itemId,
        exact ~= nil)
    if verdict == "refuse" then
        finish(self, search, false, nil, reason)
        return false, reason
    end
    if verdict == "wait" and search.watch then
        -- Watch waits on nothing: the read that answered nothing was the turn's one
        -- message, and the line is passed over until its next turn.
        finish(self, search, false, nil, "item_info_unavailable")
        return false, "item_info_unavailable"
    end
    if verdict == "wait" then
        return self:AHSearchAwaitItemInfo(search, function()
            -- The retry re-asks the ladder; a key still nil is `item_info_unavailable`.
            -- Never guess the commodity status.
            local retryVerdict, retryReason = itemKeyVerdict(self, ns, search.itemKey,
                search.itemId, exact ~= nil)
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

    -- The result lane: the key info's `isCommodity`, else decided at read time (arm c).
    if search.commodity == nil and type(keyInfo) == "table" then
        search.commodity = keyInfo.isCommodity == true
    end
    return modernIssue(self, search)
end

-- ── The wait, shared by both lanes ──────────────────────────────────────────

-- Wait for the client to say an item's data arrived, then re-enter `retry`; past
-- AHC_ITEM_INFO_WAIT the request refuses `item_info_unavailable`.
function BBB:AHSearchAwaitItemInfo(search, retry)
    if search.waited then
        finish(self, search, false, nil, "item_info_unavailable")
        return false, "item_info_unavailable"
    end
    search.waited = true
    search.retry = retry
    -- What the deadline judges: this wait, cleared when the info arrives, not whether the
    -- search has finished (it may still wait on the pacer).
    search.awaitingInfo = true
    infoWaiters[search.itemId] = search
    armInfoEvents(self)
    requestItemData(search.itemId)
    if search.infoSeen and infoWaiters[search.itemId] == search then
        resolveInfoWait(self, nil, search.itemId)
        return true, nil
    end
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

resolveInfoWait = function(self, event, itemId)
    local id = tonumber(itemId)
    local search = id and infoWaiters[id] or nil
    -- Both events name their item, so one naming another item ends no wait here. The key
    -- event naming the guided search's own item before its wait answered the read that
    -- asked: the wait takes it at once.
    if id ~= nil and not search then
        if event == "ITEM_KEY_ITEM_INFO_RECEIVED" and active ~= nil and active.itemId == id then
            active.infoSeen = true
        end
        return
    end
    if not search then
        -- An event naming no item is claimed by a single outstanding waiter; with more,
        -- the deadline decides.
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

local newSearch

-- Run one targeted search for a task on whichever generation this client runs. Returns
-- once issued; the result arrives through `request.onDone(ok, result, reason)`, which a
-- cached modern answer may call before this returns. Answers whether a search started,
-- plus the refusal (BBB.AH_SEARCH_REFUSALS or a coordinator reason) where none did.
function BBB:AHSearch(request)
    if type(request) ~= "table" then return false, "client_error" end
    settleVisit(self)
    -- Every refusal drops the last result, so no surface renders it against a search that
    -- did not happen.
    local function refuse(reason)
        lastResult = nil
        if callable(request.onDone) then pcall(request.onDone, false, nil, reason) end
        return false, reason
    end
    if BBB.AH_SEARCH_ENABLED ~= true then return refuse("adapter_disabled") end
    -- The cross-cutting search rule gates every targeted search, ahead of the client
    -- call and the item-info wait; where a visit budget binds, reopening the auction house
    -- restores it. An absent accessor fails open (the coordinator's pacing still stands
    -- behind it).
    local budgetOk, budgetAllowed, budgetReason = pcall(self.WorkflowSearchAllowed, self)
    if budgetOk and budgetAllowed == false then return refuse(budgetReason or "throttled") end
    local ok, reason = self:AHSearchIdentityRefusal(request)
    if not ok then return refuse(reason) end
    -- One search at a time: the newest task is answered, the previous one is told it lost
    -- the slot, and its coordinator request goes too.
    if active and not active.done then
        finish(self, active, false, nil, "task_changed")
        pcall(self.AHCancel, self, nil, "task_changed")
    end
    -- The cheap gate first, so a search that could never be issued does not park an
    -- item-info wait. The pacing refusal is excluded: a delay the coordinator defers.
    local ready, readyReason = self:AHReady(request.family)
    if not ready and readyReason ~= "throttled" then
        return refuse(refusalFor(self, readyReason))
    end

    local generation = "unknown"
    local genOk, value = guarded(self.AHGeneration, self)
    if genOk and type(value) == "string" then generation = value end

    local search = newSearch(self, request, generation)
    request.__search = search
    active = search
    lastResult = nil
    if ledgerPerSearch(self) and not continuesWalk(request) then
        pageLedger[search.identity] = nil
    end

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

-- The search record both entry points build for a request on `generation`.
newSearch = function(self, request, generation)
    local search = {
        itemId = tonumber(request.itemId),
        houseKey = request.houseKey ~= nil
            and self:AHSearchHouseKey(request.houseKey, tonumber(request.itemId)) or nil,
        houseSuffix = tonumber(request.houseSuffix),
        versionDropped = 0,
        versionUnread = 0,
        capCopper = tonumber(request.capCopper),
        maxTotalCopper = tonumber(request.maxTotalCopper),
        qty = tonumber(request.qty),
        band = request.band or "P0",
        family = request.family,
        runToken = request.runToken,
        taskUid = request.taskUid,
        onDone = request.onDone,
        -- A search the house never answered is sent once more (resendOnce), modern only.
        resendOnce = request.resendOnce == true and not request.watch or nil,
        resendWanted = callable(request.resendWanted) and request.resendWanted or nil,
        -- Whether the asking surface is in sight, read before the window's one retry is sent.
        inSight = callable(request.inSight) and request.inSight or nil,
        generation = generation,
        page = tonumber(request.page) or 0,
        rows = {},
        rowsRead = 0,
        -- Rows each page answered, so a page read again replaces its own count.
        pageReads = {},
        -- A search whose answer arms a purchase ends on the winner's page (winnersPage).
        endOnWinnersPage = request.endOnWinnersPage == true,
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
    return search
end

--- Watch's search (AHWatch.lua): one first page for one line's item on the coordinator's
--- band W, read and ranked as BBB:AHSearch's is. It never cancels a search in flight,
--- spends the page ledger or the visit budget, pages, parks or retries, and is never the
--- last result a surface reads. Answers whether it started, the refusal word where it did
--- not, and the coordinator's request id; `request.onIssued(id)` hears that id before the
--- client call, and `request.onDone(ok, result, reason, issued)` is told whether the client
--- call went out.
function BBB:AHSearchWatch(request)
    if type(request) ~= "table" then return false, "client_error" end
    local function refuse(reason)
        if callable(request.onDone) then pcall(request.onDone, false, nil, reason, false) end
        return false, reason
    end
    if BBB.AH_SEARCH_ENABLED ~= true then return refuse("adapter_disabled") end
    local generation = "unknown"
    local genOk, value = guarded(self.AHGeneration, self)
    if genOk and type(value) == "string" then generation = value end
    if generation ~= "modern" then return refuse("adapter_disabled") end
    local ok, reason = self:AHSearchIdentityRefusal(request)
    if not ok then return refuse(reason) end
    if active and not active.done then return refuse("throttled") end
    if watchSearch and not watchSearch.done then return refuse("throttled") end
    local ready, readyReason = self:AHReady(request.family, true)
    if not ready then return refuse(refusalFor(self, readyReason)) end
    local search = newSearch(self, request, generation)
    search.watch = true
    search.band = "W"
    search.identity = "watch:" .. tostring(search.itemId) .. ":"
        .. tostring(search.houseSuffix or "-")
    search.timeout = tonumber(BBB.AHW_ANSWER_TIMEOUT) or 3
    search.onIssued = request.onIssued
    request.__search = search
    watchSearch = search
    local started, refused = self:AHSearchModern(request)
    request.keyUnread = search.keyUnread == true
    return started and true or false, refused, search.requestId
end

--- Watch's own read of one version's key, in a send slot of its own after a search went out
--- without it: `held` (the client answered, so nothing went out), `missed` (it answered
--- nothing, which may have asked the server), `refuse` and the word that search would have
--- refused with, or nil where the key has no level and nothing was read.
function BBB:AHSearchWatchKeyRead(itemId, houseSuffix)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetItemKeyInfo) then return "refuse", "search_shape_unverified" end
    local key = self:AHSearchVersionKey(itemId, houseSuffix)
    if not key then return "refuse", "search_shape_unverified" end
    if tonumber(key.itemLevel or 0) == 0 then return nil end
    local verdict, reason, info = itemKeyVerdict(self, ns, key, itemId, true)
    if verdict == "refuse" then return "refuse", reason end
    if verdict == "wait" then return "missed" end
    if info.isCommodity == true then return "refuse", "item_key_ambiguous" end
    return "held"
end

--- Whether the modern house can address `itemId` by its id alone, or with `houseSuffix`
--- that one version of it, read with no query and no wait: `proceed`, `wait` (the item is
--- asked for) or `refuse`; the refusal word; and whether it is a commodity, where the
--- client said (never, for a version). `known` reads only a key the client answered before
--- and asks for nothing, so a repaint may ask it: any other key answers `unknown`.
function BBB:AHSearchKeyVerdict(itemId, houseSuffix, known)
    local id = tonumber(itemId)
    if not id or id <= 0 or id ~= math.floor(id) then return "refuse", "client_error", nil end
    local ns = modernNamespace()
    if not ns then return "refuse", "adapter_disabled", nil end
    if houseSuffix ~= nil then
        if type(houseSuffix) ~= "number" or houseSuffix < 0
            or houseSuffix ~= math.floor(houseSuffix) then
            return "refuse", "item_key_ambiguous", nil
        end
        if known then
            local key = self:AHSearchVersionKey(id, houseSuffix)
            if not key then return "refuse", "search_shape_unverified", nil end
            if not heldKeys[keyCells(key)] then return "unknown", nil, nil end
        end
        -- Read as Watch reads, a known key that no longer answers asks for nothing.
        local verdict, reason = versionLadder(self, ns, { itemId = id, houseSuffix = houseSuffix,
            watch = known or nil })
        if verdict == "refuse" then return verdict, reason, nil end
        if verdict == "wait" then
            if not known then requestItemData(id) end
            return verdict, nil, nil
        end
        return verdict, nil, false
    end
    local key = nil
    if callable(ns.MakeItemKey) then
        local okKey, built = pcall(ns.MakeItemKey, id)
        if okKey and type(built) == "table" then key = built end
    end
    if known and not heldKeys[keyCells(key or { itemID = id })] then return "unknown", nil, nil end
    local verdict, reason, info = itemKeyVerdict(self, ns, key or { itemID = id }, id, false)
    if verdict == "wait" and not known then requestItemData(id) end
    local commodity = nil
    if verdict == "proceed" and type(info) == "table" then commodity = info.isCommodity == true end
    return verdict, reason, commodity
end

-- A copy of what the last completed search produced, or nil; any refusal and the end of
-- the visit clear it, so no live listing values outlive the visit. A copy, because the
-- surface draws from the same table.
BBB._seams.AHSearchResult = function()
    local seen = {}
    local function copy(value)
        if type(value) ~= "table" then return value end
        if seen[value] ~= nil then return seen[value] end
        local out = {}
        seen[value] = out
        for key, inner in pairs(value) do out[key] = copy(inner) end
        return out
    end
    return copy(lastResult)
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
        -- Read by Watch alone: `active` stays the player's own search.
        watchActive = watchSearch ~= nil and not watchSearch.done,
        hasResult = lastResult ~= nil,
        pagesByTask = pages,
        maxPages = math.max(1, math.floor(tonumber(BBB.AHC_MAX_PAGES) or 4)),
        maxTotalPages = math.max(1, math.floor(tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20)),
        -- True where a fresh search starts its identity's count at zero, so a count left
        -- by an earlier search refuses nothing.
        ledgerPerSearch = ledgerPerSearch(self),
        infoWaitArmed = infoArmed,
        sortPinArgs = { SORT_PIN_ARGS[1], SORT_PIN_ARGS[2], SORT_PIN_ARGS[3] },
    }
end

-- ── The `/bbb verify` row ───────────────────────────────────────────────────
--
-- This file carries the read-only `search` surface (Actions.lua), so it registers the
-- row at load; its switch is this file's kill switch and its generation the one AHSearch
-- routes by. pcall'd: the registry raises on a second registration.
if callable(BBB.RegisterReadOnlySurface) then
    pcall(BBB.RegisterReadOnlySurface, BBB, "search", {
        enabled = function() return BBB.AH_SEARCH_ENABLED == true end,
        generation = function() return (BBB:WorkflowActionGeneration()) end,
    })
end
