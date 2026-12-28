-- Searches either auction house for one item. This is not a scan: the listings it reads are never
-- saved, exported or uploaded, so it is allowed on every edition. Only ListAlerts.lua keeps a price
-- of it, the cheapest of an item on a list. "Nothing is listed" may be said only where the whole
-- listing was read, or its cheapest part in an order the rows confirm.
local _, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────

BBB.AH_SEARCH_ENABLED = BBB.AH_SEARCH_ENABLED ~= false

-- In bytes, not characters. A longer search text can disconnect the player.
BBB.AH_SEARCH_TEXT_MAX_BYTES = BBB.AH_SEARCH_TEXT_MAX_BYTES or 63

-- Pages one request reads (50 rows each), and the most one task may read in a visit. Where searches
-- in a visit are not counted (Retail and WoW Forever), the second bounds a single search.
BBB.AHC_MAX_PAGES = BBB.AHC_MAX_PAGES or 4
BBB.AHC_MAX_TOTAL_PAGES = BBB.AHC_MAX_TOTAL_PAGES or 20

-- Seconds to wait for an item the client has not loaded. Past it the search is refused, because a
-- guess at whether it is a commodity would pick the wrong buy call.
BBB.AHC_ITEM_INFO_WAIT = BBB.AHC_ITEM_INFO_WAIT or 3

-- Every request for more rows counts against the house's message limit, like a search.
BBB.AH_SEARCH_MAX_ROWS = BBB.AH_SEARCH_MAX_ROWS or 200
BBB.AH_SEARCH_MAX_REQUEST_MORE = BBB.AH_SEARCH_MAX_REQUEST_MORE or 2

-- A product past 2^53 is no longer exact, so it is refused instead of compared wrongly.
BBB.MAX_EXACT_PRODUCT = BBB.MAX_EXACT_PRODUCT or 2 ^ 53

-- "Pet Cage" is one item id for every caged pet; the species is only in the link.
BBB.AH_SEARCH_VARIANT_ITEM_IDS = BBB.AH_SEARCH_VARIANT_ITEM_IDS or { [82800] = true }

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- `BBB:AHSearchRefusalText` needs a sentence for every word here.

local REFUSALS = {
    -- Temporary: the client has not loaded the item yet.
    "item_info_unavailable",
    "item_key_ambiguous",
    -- No search of this kind has returned a row on this client yet, so an answer without rows
    -- proves nothing.
    "search_shape_unverified",
    "name_too_long_for_search",
    "own_auction_only",
    "own_only_in_sample",
    "item_pages_spent",
    "client_error",
    "adapter_disabled",
}
BBB.AH_SEARCH_REFUSALS = REFUSALS

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end

local function coordinatorReason(self, reason)
    if type(reason) ~= "string" then return nil end
    for _, list in ipairs({ BBB.AHC_READY_REASONS, BBB.AHC_CANCEL_REASONS }) do
        for _, known in ipairs(list or {}) do
            if known == reason then return reason end
        end
    end
    return nil
end

local function refusalFor(self, reason)
    if REFUSAL_SET[reason] then return reason end
    return coordinatorReason(self, reason) or "adapter_disabled"
end

-- The coordinator's words for a search that lost its place to another.
local PREEMPTED = { task_changed = true, plan_replaced = true, surface_hidden = true }

--- True where the search was only pushed aside, so nothing is known. Do not search again from
--- inside the callback: that would take the place straight back.
function BBB:AHSearchPreempted(reason)
    return PREEMPTED[reason] == true
end

-- The first is said of a whole listing, the second of a part.
BBB.AH_SEARCH_SKIP_REASONS = { "over_cap_only", "over_cap_in_sample" }

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value)
    return type(value) == "function"
end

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

-- Answers 0 without a clock, so a missing one never keeps a button greyed.
local function nowSeconds()
    local ok, value = guarded(_G.GetTimePreciseSec)
    if ok and type(value) == "number" then return value end
    ok, value = guarded(_G.GetTime)
    if ok and type(value) == "number" then return value end
    return 0
end

-- Cuts between characters: half a UTF-8 sequence matches nothing, and a live listing would look
-- gone.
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

-- `exactMatch` only where the whole name fits, because a cut name matches nothing exactly.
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

-- The bare global is only an alias on current clients.
local function itemInfoFn()
    local ns = _G.C_Item
    if type(ns) == "table" and callable(ns.GetItemInfo) then return ns.GetItemInfo end
    if callable(_G.GetItemInfo) then return _G.GetItemInfo end
    return nil
end

-- Nil while the client has not loaded the item.
function BBB:AHSearchItemName(itemId)
    local id = tonumber(itemId)
    if not id then return nil end
    local fn = itemInfoFn()
    if not fn then return nil end
    local ok, name = pcall(fn, id)
    if not ok or type(name) ~= "string" or name == "" then return nil end
    return name
end

-- False where the client has no such call, so nothing was asked for.
local function requestItemData(itemId)
    local ns = _G.C_Item
    if type(ns) == "table" and callable(ns.RequestLoadItemDataByID) then
        pcall(ns.RequestLoadItemDataByID, itemId)
        return true
    end
    return false
end

-- Whether a task's `variant` names a version of its item, which a search by id cannot find. Zero
-- and an empty list mean none; a value that cannot be read counts as one. AHBuy.lua asks this too.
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

-- The cells Retail 12.2.0 adds to an item key. MakeItemKey takes neither, and a client without them has them absent,
-- which reads as 0.
local CRAFTED_CELLS = { "craftedSecondaryStat1", "craftedSecondaryStat2" }

local function keyNumber(value)
    if type(value) == "nil" then return 0 end
    return tonumber((BBB.PlainValue(value)))
end

-- A clean copy of the house key of an item the player holds, or nil where it names another item or
-- a pet. A search by such a key finds one version; a key with the id alone finds them all.
function BBB:AHSearchHouseKey(key, itemId)
    key = BBB.PlainValue(key)
    if type(key) ~= "table" or keyNumber(key.itemID) ~= itemId then return nil end
    local level, suffix = keyNumber(key.itemLevel), keyNumber(key.itemSuffix)
    if not level or not suffix or level < 0 or level ~= math.floor(level)
        or suffix ~= math.floor(suffix) then
        return nil
    end
    if keyNumber(key.battlePetSpeciesID) ~= 0 then return nil end
    local clean = { itemID = itemId, itemLevel = level, itemSuffix = suffix }
    for _, cell in ipairs(CRAFTED_CELLS) do
        local stat = keyNumber(key[cell])
        if not stat or stat ~= math.floor(stat) then return nil end
        if stat ~= 0 then clean[cell] = stat end
    end
    return clean
end

-- Whether a search can find exactly this item, asked before any query. The legacy house shares one
-- name across versions; the modern one tells them apart by item level and suffix.
function BBB:AHSearchIdentityRefusal(request)
    if type(request) ~= "table" then return false, "client_error" end
    local itemId = tonumber(request.itemId)
    if not itemId or itemId <= 0 or itemId ~= math.floor(itemId) then
        return false, "client_error"
    end
    -- Zero means no suffix, and every ordinary shopping row carries it. Any other value names a
    -- version, one that is not a number included.
    local suffix = request.suffixId
    if suffix ~= nil and tonumber(suffix) ~= 0 then return false, "item_key_ambiguous" end
    if BBB:AHSearchVariantNamed(request.variant) then
        return false, "item_key_ambiguous"
    end
    if request.houseKey ~= nil and not BBB:AHSearchHouseKey(request.houseKey, itemId) then
        return false, "item_key_ambiguous"
    end
    -- A line for one version (0 is the plain item) is allowed only where the shipped table can
    -- prove which version a row is.
    local houseSuffix = request.houseSuffix
    if houseSuffix ~= nil then
        if type(houseSuffix) ~= "number" or houseSuffix ~= math.floor(houseSuffix)
            or houseSuffix < 0 or houseSuffix > 999999 or request.houseKey ~= nil
            or not callable(BBB.ItemSuffixBonus) then
            return false, "item_key_ambiguous"
        end
    end
    if request.retailKey ~= nil then
        if not self.RetailShopping or not self.RetailShopping.valid(itemId, request.retailKey)
            or request.houseKey ~= nil or houseSuffix ~= nil or request.commodity == true
            or request.family ~= "buy" or (request.band or "P0") ~= "P0" or request.runToken ~= nil
            or request.watch or type(request.taskUid) ~= "string" then
            return false, "item_key_ambiguous"
        end
        local line = self:ShoppingLocalLine(request.taskUid)
        if not line or line.watch or line.retailKey ~= request.retailKey then return false, "item_key_ambiguous" end
        return true, nil
    end
    local variants = BBB.AH_SEARCH_VARIANT_ITEM_IDS
    if (type(variants) == "table" and variants[itemId]) or (request.family == "buy"
        and callable(self.RetailRequiresVariant) and self.RetailRequiresVariant(itemId) == true) then
        return false, "item_key_ambiguous"
    end
    return true, nil
end

--- The key the client makes for one version, 0 being the plain item. Never build one by hand: the
--- house would answer it under another key.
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

local KEY_CELLS = { "itemID", "itemLevel", "itemSuffix", "battlePetSpeciesID", CRAFTED_CELLS[1], CRAFTED_CELLS[2] }

local function keyCellsEqual(a, b)
    a, b = BBB.PlainValue(a), BBB.PlainValue(b)
    if type(a) ~= "table" or type(b) ~= "table" then return false, true end
    for _, cell in ipairs(KEY_CELLS) do
        local left, right = keyNumber(a[cell]), keyNumber(b[cell])
        if left == nil or right == nil then return false, true end
        if left ~= right then return false end
    end
    return true
end

--- Retail and WoW Forever only.
function BBB:AHSearchChecksRowKeys()
    if not callable(self.GetGameVersion) then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

--- Whether a result row is the version a line names, proved by the row's own key and by the bonus
--- list in its link. The second answer is true where the version could not be read, and false where
--- it was read and is another. The search and the press in AHBuy.lua both ask this.
function BBB:AHSearchVersionProven(info, sentKey, itemId, houseSuffix, retailKey)
    if retailKey ~= nil then return self.RetailShopping.proven(info, sentKey, itemId, retailKey) end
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
-- The client answers a malformed query with no rows and no error. So "nothing listed" is believed
-- only where this kind of query is known to work: where the scan uses it, or once a search has
-- returned a row of the item it asked for.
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

function BBB:AHSearchShapeProven(generation)
    -- The scan uses the legacy query, so it proves nothing about the modern house.
    if generation == "legacy" then
        local ok, scannable = guarded(self.IsAuctionHouseScannable, self)
        if ok and scannable == true then return true end
    end
    local key = shapeKey(self, generation)
    if sessionShapeProofs[key] then return true end
    local store = shapeStore(self)
    return (store and store[key]) == true
end

function BBB:AHSearchRecordShapeProof(generation)
    local key = shapeKey(self, generation)
    sessionShapeProofs[key] = true
    local store = shapeStore(self)
    if store then store[key] = true end
    return true
end

-- ── The account's own listings ──────────────────────────────────────────────
--
-- The legacy house refuses a bid on your own auction without an event, so such a row must never
-- reach a purchase.
--
-- One key for every spelling of a realm.
local function realmKeyOf(v)
    local name = BBB.PlausibleRealmName(v)
    return name and BBB.FoldCase((name:gsub("%p", ""))) or nil
end

-- Tables as keys, so no seller's name can collide with them. `SIDE` is set where the names stand
-- for the whole account, not for one character.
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
            -- Names are unique in a realm across both factions, so the realm is enough.
            if name ~= "" then names[BBB.FoldCase(name)] = true end
        end
    end
    return names
end

-- A row shows a bare name, or `Name-Realm` on connected realms. Where the realm cannot be read, the
-- name alone decides.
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
-- Totals are compared by cross-multiplying, never by dividing, so rounding cannot let a row over
-- the max price through. `table.sort` is not stable, so every tie needs a last word: the auction
-- id, else the row's place, kept below zero so that it never equals a real id.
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

-- Answers the rows within the max price, ranked, the rows over it, and a refusal where a product
-- would not be exact. `maxTotalCopper` limits the whole purchase: a legacy stack counts at its
-- price, a modern row at that of one auction, and stackables are held to it as one fill.
function BBB:AHSearchRank(rows, opts)
    opts = opts or {}
    local cap = tonumber(opts.capCopper)
    local ceiling = tonumber(opts.maxTotalCopper)
    local wanted = math.max(0, tonumber(opts.qty) or 0)
    local eligible, overCap = {}, {}
    -- The cheapest price whose owner could not be read.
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
            -- Never default an unreadable row: a buyout of zero would look free.
            entry.eligible = false
        else
            if cap and not productSafe(cap, count) then return nil, nil, "client_error" end
            entry.order = orderKey(entry, index)
            local overUnit = cap ~= nil and buyout > cap * count
            -- A row of N single auctions costs one of them a press.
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
    -- Rows of single auctions compare by the price of one. For any other, the largest buyout times
    -- the largest count bounds every product the sort forms.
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
            -- Both fill the quantity: the smaller total buys the least too much.
            if a.buyoutCopper ~= b.buyoutCopper then
                return a.buyoutCopper < b.buyoutCopper
            end
        elseif a.count ~= b.count then
            return a.count > b.count
        end
        return a.order < b.order
    end)
    -- Marks the prices no purchase may reach, because the server fills from the cheapest units up:
    -- "tier" where another of the player's characters may be selling, "read" where the answer
    -- cannot be trusted.
    for _, entry in ipairs(eligible) do
        local unit = entry.commodity == true and entry.buyoutCopper / entry.count or nil
        entry.buyHold = unit ~= nil and (entry.buyStop
            or (tierHeld ~= nil and unit >= tierHeld and "tier")) or nil
    end
    -- A fill over the limit on the whole purchase cannot be paid, so all its prices count as over
    -- it. Held units are never part of the fill, as in AHBuy.lua's `solveCommodityFill`.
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

--- The rows a purchase may start from: those before the first held or unread one. The server fills
--- from the cheapest units, so a purchase for a dearer row would go through the held one. Posting
--- and cancelling read all `rows`.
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

-- Nil for a word outside `BBB.AH_SEARCH_REFUSALS`.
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

-- Says how much of the listing was read, and never more than that.
function BBB:AHSearchCoverageText(result)
    if type(result) ~= "table" then return nil end
    local read = tonumber(result.rowsRead) or 0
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
    -- The client does not call this empty answer whole, so it says nothing about the market. The
    -- Classic editions keep their older sentence.
    if read == 0 and BBB.FIRST_OPEN == true then
        return BBB.LocaleLabel("AH_SEARCH_NONE_SENT", "the auction house sent no listings")
    end
    if read == 1 then
        return BBB.LocaleLabel("AH_SEARCH_CHECKED_FIRST_ONE", "checked the first listing")
    end
    return BBB.FormatLabel("AH_SEARCH_CHECKED_SOME", "checked the first %d listings", read)
end

-- Nil where the search may not say that nothing is listed. Listings with a bid only are counted,
-- because the item is there but cannot be bought at a buyout.
function BBB:AHSearchOutcomeText(result)
    if type(result) ~= "table" then return nil end
    -- Rows whose version could not be read do not make an empty market.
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
    -- Without a max price the sentence must not mention one. The Classic editions keep theirs.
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
local active = nil           -- the search in flight, or nil
local watchSearch = nil      -- Watch's one search in flight (BBB:AHSearchWatch), or nil
local lastResult = nil       -- what the last completed search produced
local pageLedger = {}        -- pages spent per task identity THIS VISIT
local visitSpendSeen = 0     -- the coordinator's visit counter, last time we looked
local visitEpochSeen = nil   -- and its epoch, which changes when the visit does
local infoFrame = nil        -- the item-info wait's own frame
local infoWaiters = {}       -- itemId -> the search waiting on it
local infoArmed = false

local function settleVisit(self)
    local ok, state = guarded(self.AHCoordinatorState, self)
    if not ok or type(state) ~= "table" then return end
    -- A new epoch means a new visit, which starts the page count again.
    local epoch = tonumber(state.epoch) or 0
    local spent = tonumber(state.visitSearches) or 0
    if epoch ~= visitEpochSeen or spent < visitSpendSeen
        or state.auctionHouseOpen == false then
        pageLedger = {}
    end
    visitEpochSeen = epoch
    visitSpendSeen = spent
end

-- Whose page count a request uses. A caller that searches many items names one for each.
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

-- Where searches in a visit are not counted, the pages of an earlier search do not count against a
-- new one.
local function ledgerPerSearch(self)
    local ok, uncounted = guarded(self.AHVisitUncounted, self)
    return ok and uncounted == true
end

-- A legacy "check more" that goes on from a page already reached.
local function continuesWalk(request)
    return (tonumber(request.page) or 0) > 0
end

local function spendPage(identity)
    pageLedger[identity] = pagesSpent(identity) + 1
end

-- ── The item-info wait ──────────────────────────────────────────────────────
--
-- The events may never come; the deadline ends the wait either way.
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
        -- One `pcall` each: a client without one of the events raises, and the other must still be
        -- registered.
        pcall(infoFrame.RegisterEvent, infoFrame, event)
    end
    infoArmed = true
end

local function clearWait(search)
    for id, waiter in pairs(infoWaiters) do
        if waiter == search then infoWaiters[id] = nil end
    end
    if next(infoWaiters) == nil then disarmInfoEvents() end
end

-- ── Completion ──────────────────────────────────────────────────────────────

local function finish(self, search, ok, result, reason)
    if search.done then return end
    search.done = true
    clearWait(search)
    if active == search then active = nil end
    if search.watch then
        -- Watch's answer never becomes the last result other tabs read. A refusal word does not say
        -- whether the search went out, so Watch is told.
        if watchSearch == search then watchSearch = nil end
        if callable(search.onDone) then
            pcall(search.onDone, ok, result, reason, search.issued == true)
        end
        return
    end
    if ok then
        lastResult = result
    else
        -- Clear the last result, or a tab would show listings for a search that never ran.
        lastResult = nil
    end
    -- Fourth, whether the house answered at all: a refusal can be of what it answered.
    if callable(search.onDone) then
        pcall(search.onDone, ok, result, reason, (tonumber(search.pagesRead) or 0) > 0)
    end
end

local function outOfSight(search)
    if search.inSight == nil then return false end
    local ok, shown = pcall(search.inSight)
    return ok and shown == false
end

-- ── Result assembly, shared by both lanes ───────────────────────────────────

-- Whether the rows came in price order, which the client does not confirm. A single priced row
-- compares with nothing and so confirms nothing.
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

    -- Must come before the shape check: a name cut to fit explains an empty answer by itself.
    if matched == 0 and search.truncated and not search.exhausted then
        return finish(self, search, false, nil, "name_too_long_for_search")
    end
    -- Before anything is said about the market.
    if matched == 0 and not search.shapeProven then
        return finish(self, search, false, nil, "search_shape_unverified")
    end
    if matched > 0 then self:AHSearchRecordShapeProof(search.generation) end

    local numTotal = search.numTotal
    -- A total smaller than what was read is not a number to show.
    local totalTrusted = numTotal ~= nil and numTotal >= search.rowsRead
    local whole
    if search.generation == "modern" then
        -- A read that the time budget or the row limit cut short is only a part, and so is one with a
        -- row nobody could read.
        whole = search.hasFullResults == true and not search.budgetStopped and search.droppedRows == 0
            and search.rowsRead >= (tonumber(search.rowsHeld) or 0)
    else
        whole = totalTrusted and search.rowsRead >= numTotal
    end

    -- Every matching row is the player's own: refused rather than reported empty, and on
    -- the modern lane said of the rows read where they were not the whole listing. Not beside
    -- a row whose version went unread: that one may be anybody's, and the answer says so.
    if matched > 0 and search.ownCount == matched and (tonumber(search.versionUnread) or 0) == 0 then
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
    -- A part speaks for the market only when it surely held the cheapest rows and some of them were
    -- this item. A limit on the whole purchase breaks that: a smaller stack further down could
    -- still fit it.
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
    -- Rows set aside as other versions mean that the market was not empty.
    local soldOut = #eligible == 0 and search.shapeProven
        and (whole or sampleSpeaksForTheMarket) and versionDropped == 0 and versionUnread == 0

    -- The player's own listings by unit price, cheapest first, for BaitListing.lua.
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
        retailKey = search.retailKey,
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
        -- Only a whole listing may be said to be over the max price.
        result.skipReason = whole and "over_cap_only" or "over_cap_in_sample"
    end
    result.coverageText = self:AHSearchCoverageText(result)
    result.outcomeText = self:AHSearchOutcomeText(result)
    local suffix = search.houseSuffix or (search.houseKey and search.houseKey.itemSuffix)
    -- Only a search the player asked for, and only without a max price: one that stops at a max
    -- price could miss the real price above a bait.
    local kept = false
    if search.generation == "modern" and search.band == "P0" and search.family ~= "cancel"
        and not search.watch and search.capCopper == nil and search.maxTotalCopper == nil
        and search.retailKey == nil and callable(self.AHSeenNoteSearch) then
        kept = select(2, pcall(self.AHSeenNoteSearch, self, search.itemId, suffix, result)) == true
    end
    -- Every answer the player is shown, capped or not; Watch shows none with nothing under its cap.
    if search.generation == "modern" and search.family ~= "cancel"
        and (not search.watch or #eligible > 0) and callable(self.ListAlertsNoteSearch) then
        pcall(self.ListAlertsNoteSearch, self, search.itemId, suffix, result, kept, search.retailKey)
    end
    return finish(self, search, true, result, nil)
end

-- ── The legacy lane ─────────────────────────────────────────────────────────

-- Sets the order the next query asks for. Never `SortAuctionApplySort`, which sorts the player's
-- own view again.
local SORT_PIN_ARGS = { "list", "unitprice", false }

local function pinSort(self)
    if BBB.SCAN_PIN_SORT == false then return false end
    if not callable(_G.SortAuctionSetSort) then return false end
    local ok = BBB.ClientCallAll(_G.SortAuctionSetSort,
        SORT_PIN_ARGS[1], SORT_PIN_ARGS[2], SORT_PIN_ARGS[3])
    return ok and true or false
end

-- The id from return 17, else from the row's link.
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
        -- Every row says something about the order, whichever item it is.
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
        if budgetMs > 0 and (nowSeconds() - startedAt) * 1000 >= budgetMs
            and index < numBatch then
            search.budgetStopped = true
            break
        end
    end
    -- Counts every row read, not only this item's, or it could never reach `numTotal` for a shared
    -- name.
    search.rowsRead = search.rowsRead + read
    search.pageReads[search.page] = read
    return search.rows
end

-- ── The walk ends on the winner's page ──────────────────────────────────────
--
-- A legacy row can be bought only while its page is loaded, and a walk ends on the last page. So a
-- search that leads to a purchase loads the page of its best row again and ranks that page's new
-- rows with the rest. If that query cannot go out, the player can still press Load page.

-- Nil where the best row is on the page already loaded.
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

-- Takes out a page's old rows before its new ones are read. The price order is then checked from
-- that page's first row, since the page before it is no longer its neighbour in the walk.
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
        -- Nothing was read, so nothing can be said about the market.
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
        -- This file retries by itself, so the coordinator must not defer the query too.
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
                    -- A later page did not come; report what was read.
                    if search.reread == nil then search.exhausted = false end
                    return completeSearch(self, search)
                end
                return finish(self, search, false, nil,
                    refusalFor(self, reason))
            end
            if search.reread ~= nil then
                spendPage(search.identity)
                return completeSearch(self, search)
            end
            search.pagesRead = search.pagesRead + 1
            spendPage(search.identity)
            -- Only the first answer proves the query shape.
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
        -- Tried once more when the message limit allows it; a second refusal is reported.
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

-- Rows are filtered by item id even with `exactMatch`, because versions of an item share its name.
-- Answers whether a search started, else the refusal.
function BBB:AHSearchLegacy(request)
    local search = request.__search
    if not search then return false, "client_error" end
    -- The legacy house searches by name, which cannot name a version.
    if search.houseKey or search.houseSuffix ~= nil or search.retailKey ~= nil then
        finish(self, search, false, nil, "item_key_ambiguous")
        return false, "item_key_ambiguous"
    end
    local name = self:AHSearchItemName(search.itemId)
    if not name then
        -- Often the case for items the player does not hold.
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

-- Sends no message. A client without this call is taken to have the item loaded.
local function itemDataCached(itemId)
    local ns = _G.C_Item
    if type(ns) ~= "table" or not callable(ns.IsItemDataCachedByID) then return true end
    local ok, cached = pcall(ns.IsItemDataCachedByID, itemId)
    return not ok or BBB.PlainValue(cached) ~= false
end

-- Keys the client has answered before, so reading one again sends nothing.
local heldKeys = {}

local function keyCells(key)
    local cells = {}
    for index, cell in ipairs(KEY_CELLS) do cells[index] = tostring(key[cell] or 0) end
    return table.concat(cells, ":")
end

-- Whether the modern house can search this key, and whether the item is a commodity. No answer from
-- the client yet means wait, never guess. Without `GetItemKeyInfo`, gear is refused by its class
-- and the results event later names the kind. Never use `GetItemCommodityStatus`: it takes a bag
-- slot and raises on a key. `exact` is a full house key, which may name gear.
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
    -- The answer may arrive inside this call, so listen before it.
    local guided = active ~= nil and not active.done and active.itemId == itemId
    if guided then armInfoEvents(self) end
    local ok, info = pcall(ns.GetItemKeyInfo, key)
    if guided and next(infoWaiters) == nil then disarmInfoEvents() end
    if not ok then return "refuse", "item_info_unavailable" end
    if type(key) == "table" then heldKeys[keyCells(key)] = type(info) == "table" or nil end
    if info == nil then
        -- A read without an answer may have asked the server, so Watch counts it as a message.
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
    if type((BBB.PlainValue(info.isCommodity))) ~= "boolean" then
        return "refuse", "search_shape_unverified"
    end
    return "proceed", nil, info
end

-- Where nothing said earlier whether the item is a commodity, the event that answers does.
local COMMODITY_RESULT_EVENTS = {
    COMMODITY_SEARCH_RESULTS_UPDATED = true,
    COMMODITY_SEARCH_RESULTS_ADDED = true,
}

-- Whether another of the player's characters owns the row, by the same rule as Blizzard's
-- `AuctionHouseUtil.IsOwnedAuction`. `containsAccountItem` never means this character;
-- `containsOwnerItem` does.
local function accountOwnsRow(info)
    if info.containsAccountItem ~= true or type(info.owners) ~= "table" then return false end
    local owners = #info.owners
    return owners == 1 or (owners == 2 and info.containsOwnerItem == true)
end

-- A commodity row pools all sellers at one price. Answers how many units are other sellers', or nil
-- where the row counts as ours: no usable `numOwnerItems`, or an owners list that names every owner
-- and all of them are this account's. The client lists this character as `player`.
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

-- Whether a row is all ours, how many units others sell, and whether its owner could not be read.
-- AHBuy.lua reads rows by this too, so the two never disagree.
local function modernRowShare(names, info, quantity, commodity)
    local account = info.containsAccountItem == true
    -- For a commodity the flag says only that some units are another character's.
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
    -- Flagged as ours, yet no unit counted as this character's: how many are the account's is
    -- unknown.
    return false, rest, rest == quantity and (info.containsOwnerItem == true or account)
end

-- The other sellers a row names, with `count`, which may be higher because a row can count more
-- owners than it names. Nil where they cannot be told from the player's other characters. The
-- client lists this character as `player`.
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

--- Nil for a row without a readable quantity.
function BBB:AHSearchModernRowShare(info, commodity)
    if type(info) ~= "table" then return nil end
    local quantity = tonumber(info.quantity)
    if quantity == nil or quantity <= 0 then return nil end
    return modernRowShare(ownNames(self), info, quantity, commodity == true)
end

-- ── The buy lane's one reading of a commodity answer ────────────────────────
-- The server fills from the cheapest units, whoever sells them, but never sells a character its
-- own.
-- - "own": all units are this character's, so the row is skipped.
-- - "open": the units that no flag or name gives to the account may be bought.
-- - "held": nothing at or past this price may be bought, because another of the player's characters
--   may sell here ("tier") or the answer contradicts itself ("read").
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

--- Walks one commodity answer for a purchase. Call `row` for each row in the client's order, nil
--- included, then `finish`, which gives the price from which nothing may be bought and the one from
--- which that is because of another character. An unreadable row holds from the last price before
--- it, and so do rows left unread; if the prices were also out of order, nothing may be bought.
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
                -- The price may still be readable; hold from there.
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
    -- Reads the whole set again at every event, so two events for one page do not double the rows.
    search.rows = {}
    search.matched, search.ownCount, search.bidOnlyCount, search.droppedRows = 0, 0, 0, 0
    search.versionDropped, search.versionUnread, search.keyDropped = 0, 0, 0
    local version = search.houseSuffix
    local auctions = search.retailKey and {} or nil
    resetSortEvidence(search)
    local names = search.ownNames
    local player = BBB:GetPlayerName()
    local me = type(player) == "string" and BBB.FoldCase(player) or nil
    -- A row nobody could read, and, ahead of the cheapest one read, a cheaper listing it may be.
    local function dropRow()
        search.droppedRows = search.droppedRows + 1
        if search.matched == 0 then search.sortBroken = true end
    end
    local answered, count
    if search.commodity then
        answered, count = guarded(ns.GetNumCommoditySearchResults, search.itemId)
    else
        answered, count = guarded(ns.GetNumItemSearchResults, search.itemKey)
    end
    count = answered and tonumber((BBB.PlainValue(count))) or nil
    if count == nil then
        count = 0
        dropRow()
    end
    search.rowsHeld = count
    local walk = search.commodity and self:AHSearchBuyWalk() or nil
    local heldRetail = search.houseKey ~= nil and not search.commodity
        and (BBB.INTERFACE or 0) >= 120200 and self:GetGameVersion() == "retail"
    local startedAt = nowSeconds()
    local read = 0
    for index = 1, math.min(count, cap) do
        local ok, info
        if search.commodity then
            ok, info = guarded(ns.GetCommoditySearchResultInfo, search.itemId, index)
        else
            ok, info = guarded(ns.GetItemSearchResultInfo, search.itemKey, index)
            if auctions then info = self.RetailShopping.row(info, auctions) end
        end
        read = read + 1
        if walk ~= nil then walk.row(ok and info or nil) end
        -- Never default a missing field: a buyout of zero would look free.
        if not ok or type(info) ~= "table" then
            dropRow()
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
                -- No `buyoutAmount` but a bid means a listing with a bid only.
                if buyout == nil
                    and (tonumber(info.minBid) ~= nil or tonumber(info.bidAmount) ~= nil) then
                    buyout = 0
                elseif buyout ~= nil and buyout > 0 and quantity and quantity >= 1 then
                    -- An item row of N is N auctions at `buyoutAmount` each.
                    if productSafe(buyout, quantity) then
                        perAuction = buyout
                        buyout = buyout * quantity
                    else
                        buyout = nil
                    end
                end
            end
            local proven = true
            if (version ~= nil or search.retailKey) and quantity and quantity > 0 and buyout ~= nil then
                -- Only a row proven to be the line's version may rank. Any other still shows how
                -- the listing is sorted.
                local unreadVersion
                proven, unreadVersion = self:AHSearchVersionProven(info, search.itemKey,
                    search.itemId, version, search.retailKey)
                if not proven then
                    if unreadVersion then
                        search.versionUnread = search.versionUnread + 1
                    else
                        search.versionDropped = search.versionDropped + 1
                    end
                    noteSortEvidence(search, buyout, quantity)
                end
            elseif heldRetail and quantity and quantity > 0 and buyout ~= nil then
                -- Crafted gear can share an item level and have no suffix at all.
                local unread
                proven, unread = keyCellsEqual(info.itemKey, search.itemKey)
                if not proven then
                    if unread then
                        search.versionUnread = search.versionUnread + 1
                    else
                        search.versionDropped = search.versionDropped + 1
                        search.keyDropped = search.keyDropped + 1
                    end
                    noteSortEvidence(search, buyout, quantity)
                end
            elseif quantity and quantity > 0 and buyout ~= nil and type(info.itemKey) == "table"
                and search.houseKey ~= nil and type(search.itemKey) == "table"
                and (tonumber(search.itemKey.itemSuffix) or 0) ~= 0
                and self:AHSearchChecksRowKeys() then
                -- Searched by the key of an item the player holds: a row whose own key names
                -- another version does not compete with it. A key that names no item or suffix
                -- proves nothing, so that row stays.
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
                dropRow()
            elseif proven then
                local own, competing, unread =
                    modernRowShare(names, info, quantity, search.commodity == true)
                local entry = {
                    itemId = search.itemId,
                    count = quantity,
                    buyoutCopper = buyout,
                    bidCopper = tonumber(info.bidAmount) or tonumber(info.minBid) or 0,
                    auctionId = tonumber(info.auctionID),
                    page = search.page,
                    indexOnPage = index,
                    commodity = search.commodity or false,
                    bidOnly = buyout <= 0,
                    own = own,
                    perAuctionCopper = perAuction,
                }
                if not own and competing ~= quantity then
                    -- Only the other sellers' units, at the same unit price.
                    entry.count = competing
                    entry.buyoutCopper = tonumber(info.unitPrice) * competing
                    entry.ownUnits = quantity - competing
                end
                if unread then entry.hasAllInfo, entry.ownerUnread = false, true end
                -- For `BBB.SellersAt`, which asks whether a price is more than one seller's.
                if not own and not unread then entry.sellers = otherSellers(names, me, info) end
                if version ~= nil or search.retailKey then
                    entry.houseSuffix, entry.itemLink, entry.retailKey = version, info.itemLink, search.retailKey
                    if search.retailKey then entry.itemKey = search.itemKey end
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
        -- Kept on the rows, so ranking them again after the player edits the max price still stops
        -- at the same price.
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
        whole = ok and BBB.PlainValue(full) == true
    end
    -- A client without this call gets the weaker sentence, "checked the first N listings".
    search.hasFullResults = whole and true or false
    if auctions and auctions.conflict then
        search.rows, search.matched, search.versionUnread = {}, 0, read
    elseif auctions then
        self.RetailShopping.remember(search, request)
    end
    return search.rows
end

-- ── A search the house never answered, sent once more ───────────────────────
--
-- Only where the caller asked, once, a second later, and never while a Post, Buy next or Cancel
-- next stands ready: a message of ours would make the player's click do nothing. Where the buttons
-- cannot be read, one counts as ready. All this is asked again before it is sent.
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
    -- A Watch search reads one page, outside the page count, and never retries; AHWatch.lua paces
    -- it.
    local watching = search.watch == true
    local ceiling = math.max(1, math.floor(tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20))
    if not watching and pagesSpent(search.identity) >= ceiling then
        -- Nothing was read, so nothing can be said about the market.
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
        -- Another version's answer must not count as this one's.
        exactKey = search.houseSuffix ~= nil or search.retailKey ~= nil,
        retailVariant = search.retailKey ~= nil,
        -- Not for a commodity, whose event names only the item id.
        versionKey = search.houseKey ~= nil and search.commodity ~= true
            and self:AHSearchChecksRowKeys(),
        resume = search.resume == true,
        timeout = watching and search.timeout or nil,
        __deferredOnce = true,
        issue = function(request)
            if watching then
                search.issued = true
                -- Before the call, because the answer may come inside it.
                if type(request) == "table" then guarded(search.onIssued, request.id) end
            end
            if search.resume then
                if search.commodity then
                    ns.RequestMoreCommoditySearchResults(search.itemId)
                else
                    ns.RequestMoreItemSearchResults(search.itemKey)
                end
            else
                if self.RetailShopping then self.RetailShopping.forget(search.itemId) end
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
                -- No rows right after another addon's search may be its answer, not ours.
                local trustOk, trustworthy = guarded(self.AHZeroRowsTrustworthy, self)
                if trustOk and trustworthy == false then
                    return finish(self, search, false, nil, "search_shape_unverified")
                end
            end
            local more = math.max(0, math.floor(
                tonumber(BBB.AH_SEARCH_MAX_REQUEST_MORE) or 2))
            if not watching and not search.retailKey and not search.hasFullResults and search.requestedMore < more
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
    if watching or search.retailKey then
        finish(self, search, false, nil, refusalFor(self, reason))
        return false
    end
    if reason == "throttled" and retryAfter and retryAfter > 0 then
        -- The house is shut for every message until the last one is answered. That is a wait, not a
        -- refusal: the search goes out when it opens again.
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
                -- Not sent once the tab is out of sight; the tab searches again when it returns.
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

-- A wrong sort returns no rows and no error, which would read as an empty market, so a client
-- without the enum is refused.
local function modernIssue(self, search)
    local enum = _G.Enum
    local order = type(enum) == "table" and enum.AuctionHouseSortOrder or nil
    if type(order) ~= "table" or order.Price == nil then
        finish(self, search, false, nil, "search_shape_unverified")
        return false, "search_shape_unverified"
    end
    search.sorts = { { sortOrder = order.Price, reverseSort = false } }
    -- The `true` in `SendSearchQuery` lists the player's own auctions apart from the others.
    search.sortPinned = true
    return issueModernSearch(self, search)
end

-- For a line of one version. A key with item level 0 means that the client has not loaded the item,
-- and the house would answer it under another key, so wait. A key without info does not wait,
-- because a version nobody listed may never have any; each row is proven by its own key and link
-- instead.
local function versionLadder(self, ns, search)
    local key = self:AHSearchVersionKey(search.itemId, search.houseSuffix)
    if not key then return "refuse", "search_shape_unverified" end
    search.itemKey = key
    if tonumber(key.itemLevel or 0) == 0 then return "wait", nil end
    if not callable(ns.GetItemKeyInfo) then return "refuse", "search_shape_unverified" end
    -- Reading an unknown key may send a message, so Watch does it on a turn of its own.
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

function BBB:AHSearchModern(request)
    local search = request.__search
    if not search then return false, "client_error" end
    local ns = modernNamespace()
    if not ns or not callable(ns.SendSearchQuery) then
        return finish(self, search, false, nil, "adapter_disabled") or false
    end
    local exact = search.houseKey
    if search.retailKey ~= nil then
        search.itemKey = self.RetailShopping.key(search.itemId, search.retailKey)
        if not self.RetailShopping.listable(search.itemKey) then
            finish(self, search, false, nil, "item_info_unavailable")
            return false, "item_info_unavailable"
        end
        search.commodity = false
        return modernIssue(self, search)
    end
    if search.houseSuffix ~= nil then
        local verdict, reason = versionLadder(self, ns, search)
        if verdict == "refuse" then
            finish(self, search, false, nil, reason)
            return false, reason
        end
        if verdict == "wait" then
            if search.watch then
                -- Asks for an item the client has not loaded, which is Watch's one message this
                -- turn. If the key read already sent one, nothing more is asked.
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
            for _, cell in ipairs(built and exact and CRAFTED_CELLS or {}) do
                if exact[cell] ~= nil then built[cell] = exact[cell] end
            end
        end
        search.itemKey = built or exact or { itemID = search.itemId }
    end
    if search.watch and not itemDataCached(search.itemId) then
        -- The request for the item is Watch's one message this turn; the line waits for its next
        -- one.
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
        -- Watch never waits: the read was its one message this turn.
        finish(self, search, false, nil, "item_info_unavailable")
        return false, "item_info_unavailable"
    end
    if verdict == "wait" then
        return self:AHSearchAwaitItemInfo(search, function()
            -- Never guess whether it is a commodity; still no answer means a refusal.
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

    -- Without key info this stays open until the results event names the kind.
    if search.commodity == nil and type(keyInfo) == "table" then
        search.commodity = keyInfo.isCommodity == true
    end
    return modernIssue(self, search)
end

-- ── The wait, shared by both lanes ──────────────────────────────────────────

-- Runs `retry` once the item has loaded, or refuses after `AHC_ITEM_INFO_WAIT` seconds. A search
-- waits only once.
function BBB:AHSearchAwaitItemInfo(search, retry)
    if search.waited then
        finish(self, search, false, nil, "item_info_unavailable")
        return false, "item_info_unavailable"
    end
    search.waited = true
    search.retry = retry
    -- The deadline ends this wait only. A search whose item has loaded may still be waiting to go
    -- out.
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
        finish(self, search, false, nil, "item_info_unavailable")
        return false, "item_info_unavailable"
    end
    return true, nil
end

resolveInfoWait = function(self, event, itemId)
    local id = tonumber(itemId)
    local search = id and infoWaiters[id] or nil
    -- The answer for the player's own search may arrive before its wait began; `infoSeen` keeps it.
    if id ~= nil and not search then
        if event == "ITEM_KEY_ITEM_INFO_RECEIVED" and active ~= nil and active.itemId == id then
            active.infoSeen = true
        end
        return
    end
    if not search then
        -- An event that names no item is taken only when a single search waits.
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
    if outOfSight(search) then return finish(self, search, false, nil, "surface_hidden") end
    if callable(retry) then pcall(retry) end
end

-- ── The entry point ─────────────────────────────────────────────────────────

local newSearch

-- Answers whether a search started, else the refusal. The result goes to `request.onDone(ok,
-- result, reason)`, which may run before this returns.
function BBB:AHSearch(request)
    if type(request) ~= "table" then return false, "client_error" end
    settleVisit(self)
    -- Clear the last result, so no tab shows it for a search that never ran.
    local function refuse(reason)
        lastResult = nil
        if callable(request.onDone) then pcall(request.onDone, false, nil, reason) end
        return false, reason
    end
    if BBB.AH_SEARCH_ENABLED ~= true then return refuse("adapter_disabled") end
    -- Asked before any call to the client. Without this function the coordinator still paces
    -- searches.
    local budgetOk, budgetAllowed, budgetReason = pcall(self.WorkflowSearchAllowed, self)
    if budgetOk and budgetAllowed == false then return refuse(budgetReason or "throttled") end
    local ok, reason = self:AHSearchIdentityRefusal(request)
    if not ok then return refuse(reason) end
    -- One search at a time: the newest wins, and the one before is told so.
    if active and not active.done then
        finish(self, active, false, nil, "task_changed")
        pcall(self.AHCancel, self, nil, "task_changed")
    end
    -- Checked first, so a search that cannot go out does not start a wait for item data.
    -- `throttled` is only a delay.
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

newSearch = function(self, request, generation)
    local search = {
        itemId = tonumber(request.itemId),
        houseKey = request.houseKey ~= nil
            and self:AHSearchHouseKey(request.houseKey, tonumber(request.itemId)) or nil,
        houseSuffix = tonumber(request.houseSuffix),
        retailKey = request.retailKey,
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
        resendOnce = request.resendOnce == true and not request.watch and not request.retailKey or nil,
        resendWanted = callable(request.resendWanted) and request.resendWanted or nil,
        inSight = callable(request.inSight) and request.inSight or nil,
        generation = generation,
        page = tonumber(request.page) or 0,
        rows = {},
        rowsRead = 0,
        -- Rows each page gave, so a page read again replaces its own count.
        pageReads = {},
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

--- Watch's search for one line: one page, which never cancels another search, counts no pages,
--- never retries, and is never the last result a tab reads. `onIssued(id)` runs before the client
--- is called, and `onDone` gets a fourth value, whether the search went out. Answers whether it
--- started, the refusal and the request id.
function BBB:AHSearchWatch(request)
    if type(request) ~= "table" then return false, "client_error" end
    if request.retailKey ~= nil then return false, "item_key_ambiguous" end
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

--- Watch's read of one version's key, on a turn of its own. Answers `held` (nothing was sent),
--- `missed` (the read may have asked the server), `refuse` with its word, or nil where the item is
--- not loaded and nothing was read.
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

--- Whether the modern house can search this item, or one version of it, without sending a search:
--- `proceed`, `wait` or `refuse`, then the refusal and whether it is a commodity. With `known` it
--- sends nothing at all, so painting may ask it; a key not read before answers `unknown`.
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
        -- `watch` keeps this from asking for the item where `known` is set.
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

-- A deep copy, because the tab draws from the same table.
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

function BBB:AHSearchState()
    settleVisit(self)
    local pages = {}
    for identity, spent in pairs(pageLedger) do pages[identity] = spent end
    return {
        enabled = BBB.AH_SEARCH_ENABLED == true,
        active = active ~= nil and not active.done,
        activeItemId = active and active.itemId or nil,
        -- Apart from `active`, which stays the player's own search.
        watchActive = watchSearch ~= nil and not watchSearch.done,
        hasResult = lastResult ~= nil,
        pagesByTask = pages,
        maxPages = math.max(1, math.floor(tonumber(BBB.AHC_MAX_PAGES) or 4)),
        maxTotalPages = math.max(1, math.floor(tonumber(BBB.AHC_MAX_TOTAL_PAGES) or 20)),
        -- True where a new search starts its page count at zero, so an old count refuses nothing.
        ledgerPerSearch = ledgerPerSearch(self),
        infoWaitArmed = infoArmed,
        sortPinArgs = { SORT_PIN_ARGS[1], SORT_PIN_ARGS[2], SORT_PIN_ARGS[3] },
    }
end

-- ── The `/bbb verify` row ───────────────────────────────────────────────────
--
-- In a `pcall`, because the registry raises on a second registration.
if callable(BBB.RegisterReadOnlySurface) then
    pcall(BBB.RegisterReadOnlySurface, BBB, "search", {
        enabled = function() return BBB.AH_SEARCH_ENABLED == true end,
        generation = function() return (BBB:WorkflowActionGeneration()) end,
    })
end
