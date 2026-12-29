-- The purchase itself, on both auction houses: the last check inside the click, the call to the
-- game, the watch on what came of it, and the match with the buyer's invoice.
local ADDON_NAME, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────

-- Shorter reads a slow server as silence; longer credits the next purchase to this one.
BBB.AH_BUY_OBSERVE_SECONDS = BBB.AH_BUY_OBSERVE_SECONDS or 10

-- How long a purchase ended by a client error still listens for its own completion (`watchLate`):
-- the error may have been another action's, and a purchase nobody booked would be offered again.
BBB.AH_BUY_LATE_WATCH_SECONDS = BBB.AH_BUY_LATE_WATCH_SECONDS or 60

-- How long after the call a refusal the game reports is still taken as that call's (Retail and WoW
-- Forever).
BBB.AH_BUY_REFUSAL_SECONDS = BBB.AH_BUY_REFUSAL_SECONDS or 1

-- Unconfirmed attempts kept. Without a bound, a player who never opens the mailbox grows the saved
-- file forever.
BBB.AH_BUY_PENDING_MAX = BBB.AH_BUY_PENDING_MAX or 200

-- Must stay above the 200 action tasks one plan may carry (`MAX_WORKFLOW_ACTION_TASKS`), whose rows
-- are never dropped.
BBB.AH_BUY_PROGRESS_MAX = BBB.AH_BUY_PROGRESS_MAX or 500

-- How long an unconfirmed attempt can still be matched with a buyer invoice: the mail comes late,
-- and the player may log off after shopping.
BBB.AH_BUY_INVOICE_MATCH_WINDOW = BBB.AH_BUY_INVOICE_MATCH_WINDOW or 48 * 60 * 60

-- How long a booked invoice is remembered. An auction house mail can sit unread for thirty days and
-- is seen again at every inbox read, so a claim forgotten sooner books the purchase twice.
BBB.AH_BUY_CLAIM_RETENTION = BBB.AH_BUY_CLAIM_RETENTION or 31 * 24 * 60 * 60

-- Claims kept in each of the two lists. Only a bound on the saved file: a claim that it drops before its
-- time books the purchase twice, so it stands far over the attempts'.
BBB.AH_BUY_CLAIMS_MAX = BBB.AH_BUY_CLAIMS_MAX or 1000

-- How far two readings of one invoice's expiry may differ, since `daysLeft` is coarse. It is two of
-- Mail.lua's 300-second identity buckets; the two must agree.
BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE = BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE or 10 * 60

-- An auction house mail expires thirty days after it was sent, so its expiry less this is when it
-- was sent.
BBB.AH_BUY_INVOICE_LIFETIME = BBB.AH_BUY_INVOICE_LIFETIME or 30 * 24 * 60 * 60

-- Past `capMaxAgeSeconds` a task's max price needs a second press; past this multiple of it nothing
-- buys.
BBB.AH_BUY_CAP_STALE_HARD_MULTIPLIER = BBB.AH_BUY_CAP_STALE_HARD_MULTIPLIER or 2

-- A max price the player did not type is questioned past this multiple of the figure held for the
-- item (check 8c).
BBB.AH_BUY_CAP_HELD_MULTIPLIER = BBB.AH_BUY_CAP_HELD_MULTIPLIER or 3

-- A unit past this percent of the figure held for the item is dear. An older figure than this
-- measures nothing.
BBB.AH_BUY_DEAR_PERCENT = BBB.AH_BUY_DEAR_PERCENT or 125
BBB.AH_BUY_HELD_FRESH_SECONDS = BBB.AH_BUY_HELD_FRESH_SECONDS or 24 * 60 * 60

-- One press buys a stackable of the player's own list where no unit of it is dear: the game's
-- quote, at or under the total the press showed, completes the purchase. Off, every stackable takes
-- two.
if BBB.AH_BUY_ONE_PRESS == nil then BBB.AH_BUY_ONE_PRESS = true end

-- A product past 2^53 is no longer exact, so it would compare wrongly without an error.
BBB.MAX_EXACT_PRODUCT = BBB.MAX_EXACT_PRODUCT or 2 ^ 53

-- How long to wait for the server's quote before the purchase is handed back; otherwise it would
-- stand on the client forever.
BBB.AH_BUY_QUOTE_WAIT_SECONDS = BBB.AH_BUY_QUOTE_WAIT_SECONDS or 5

-- Bounds the rows read for one fill, so a market with thousands of listings does not stall a frame.
BBB.AH_BUY_COMMODITY_MAX_ROWS = BBB.AH_BUY_COMMODITY_MAX_ROWS or 200

local LEGACY_BUY_CALL = "PlaceAuctionBid"
local MODERN_BID_CALL = "PlaceBid"
local COMMODITY_START_CALL = "StartCommoditiesPurchase"
local COMMODITY_CONFIRM_CALL = "ConfirmCommoditiesPurchase"

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- `BBB:AHBuyRefusalText` needs a sentence for every word here.

local REFUSALS = {
    "plan_stale",
    "not_available_here",
    "adapter_disabled", "adapter_unsupported", "ah_closed", "combat",
    "wrong_generation", "unsupported_client",
    -- The website marked the task as one that cannot be bought: no quantity, or no max price it
    -- could work out.
    "not_buyable",
    "item_key_ambiguous",
    "wrong_page",
    "listing_moved",
    "own_auction_only",
    "over_delivery_unconfirmed",
    "cap_exceeded", "cap_stale", "insufficient_funds",
    "cap_over_held",
    "copper_precision_unsupported",
    "over_cap_only", "nothing_remaining",
    "quote_unavailable", "throttle_not_ready", "quote_changed", "quote_expired",
    "self_found",
    -- The quote does not fit the rows the search read. The client is reading them again, and
    -- nothing can be paid until it answers.
    "listing_rechecking",
    "quantity_changed", "no_purchase_started",
    -- Another buy window took the client's one commodity purchase, so ours ended and must not be
    -- cancelled: the cancel would take back theirs.
    "superseded",
    "receipt_queue_full",
    "awaiting_client_confirmation",
    "throttled",
    "client_error",
    "list_changed", "cap_missing",
    "deal_unpriced", "deal_short",
}
BBB.AH_BUY_REFUSALS = REFUSALS

-- `unknown` is not a failure: the legacy house reports nothing, so it is the usual answer there.
BBB.AH_BUY_OUTCOMES = { "confirmed", "failed", "unknown" }

-- `protection_refused`: the client refused the call. `purchase_failed`: it took the call and then
-- said that nothing was bought.
BBB.AH_BUY_FAILURES = { "protection_refused", "purchase_failed" }

BBB.AH_BUY_RENDER_STATES = { "idle", "selected", "active", "unconfirmed" }

-- What must match for a row to be the listing the player saw, in the order compared. A field the
-- shown row lacks is skipped, as `auctionId` is on the legacy house.
local IDENTITY_FIELDS = {
    "itemId", "count", "buyoutCopper", "seller", "saleStatus", "auctionId",
}
BBB.AH_BUY_IDENTITY_FIELDS = IDENTITY_FIELDS

-- Where a line's max price came from, when the player did not type it.
local HELD_CAP_BASES = { market = true, buyout = true, synced = true }

-- On a line with no max price the bound is the price on screen, so going past it is told as a
-- listing that moved, never as a max price exceeded.
local OFFER_MOVED = { cap_exceeded = true, over_cap_only = true }
local FILL_MOVED = { maxTotal = "total", eligible = "quantity", quantity = "quantity" }
local function offerMoved(detail)
    local field = type(detail) == "table" and FILL_MOVED[detail.field] or nil
    if field == nil then return "listing_moved", { field = "offer" } end
    -- The quantity check puts what the rows hold in `was` and what the press asked in `now`.
    if detail.field == "quantity" then
        return "listing_moved", { field = field, was = detail.now, now = detail.was }
    end
    return "listing_moved", { field = field, was = detail.was, now = detail.now }
end

local function quoteMoved(standing, quoteTotal)
    local ceiling = tonumber(type(standing) == "table" and standing.maxTotalCopper or nil)
    if ceiling == nil then return offerMoved() end
    return "listing_moved", { field = "quoteTotal", was = ceiling, now = quoteTotal }
end

-- ── Small helpers ───────────────────────────────────────────────────────────

local ActionKit = BBB.ActionKit

local function callable(value)
    return type(value) == "function"
end

local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- The newer guards stay off the Classic editions, which get bug fixes only.
local function updatedClient(self)
    local ok, version = guarded(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

-- The market a claim or a pending row is stored under; the second answer is true where the client
-- has not named its upload realm yet (Retail and WoW Forever). A row keyed under a guessed realm
-- would not match its mail once the real one is known, so it names none, and `unkeyed` keeps it for
-- `BBB:AHBuyRepairRealmRows`.
local stand = { anywhere = {}, unkeyed = setmetatable({}, { __mode = "k" }) }

function stand.key(self)
    if callable(self.KnownRealmKey) then
        local okUpload, upload = guarded(self.GetUploadRealmName, self)
        if not okUpload or type(upload) ~= "string" or upload == "" then return nil, true end
        local ok, key = guarded(self.KnownRealmKey, self)
        if ok and type(key) == "string"
            and (key == upload or key:sub(1, #upload + 1) == upload .. "-") then
            return key, false
        end
        return nil, true
    end
    local ok, key = guarded(self.GetRealmKey, self)
    if ok and type(key) == "string" and key ~= "" then return key, false end
    return nil, false
end

-- Whether a claim stored under another realm's market still answers this mail: the upload realm can
-- change between a purchase and its mail (Retail and WoW Forever). Only for the same character and
-- the same house.
function stand.sameHouse(key, realmKey, character, who)
    if BBB.FIRST_OPEN ~= true or type(key) ~= "string" or type(realmKey) ~= "string" then
        return false
    end
    if type(character) ~= "string" or character ~= who then return false end
    return stand.house(key) == stand.house(realmKey)
end

function stand.house(key)
    local house = key:match("%-(%a+)$")
    if house == "Alliance" or house == "Horde" or house == "Neutral" then return house end
    return ""
end

-- Nil where the row names no market. The `UnknownRealm` placeholder in older saved rows counts as
-- none.
function stand.named(key)
    if BBB.FIRST_OPEN == true and type(key) == "string"
        and (key == "UnknownRealm" or key:find("^UnknownRealm%-") ~= nil) then
        return nil
    end
    return key
end

-- NaN compares false both ways, so an unchecked count could pass as no limit at all.
local function wholeCount(value)
    return type(value) == "number" and value == value and value >= 0 and value < math.huge
        and value == math.floor(value)
end

-- How many units of an item one letter holds where `units` do not fit in one, else nil. Asked and
-- kept at the purchase: at the mailbox the client may not have loaded the item yet.
function stand.room(item, units)
    local read = type(_G.C_Item) == "table" and _G.C_Item.GetItemMaxStackSizeByID or nil
    local stack = callable(read) and item ~= nil and BBB.PlainValue(BBB.ClientCall(read, item)) or nil
    if not wholeCount(stack) or stack < 1 then return nil end
    local slots = tonumber(_G.ATTACHMENTS_MAX_RECEIVE)
    local room = stack * (wholeCount(slots) and slots >= 1 and slots or 16)
    return (tonumber(units) or 0) > room and room or nil
end

-- Whether an invoice of `count` units for `paid` is of what is still to come of the purchase `held`:
-- of all of it, or, by the second answer, of one of the letters it comes in. All but the last are full
-- and state their share of the price, rounded; the last states the rest. `whole` and `total` are the
-- purchase's own from its first letter on, because what is left drifts by every rounding.
function stand.fits(held, count, paid)
    local left, owed = tonumber(held.count), tonumber(held.buyoutCopper)
    local whole, total = tonumber(held.whole) or left, tonumber(held.total) or owed
    if left == count and whole == left then return owed == paid, false end
    if not wholeCount(left) or not wholeCount(whole) or total == nil or left < count then
        return false, false
    end
    local room = tonumber(held.room) or stand.room(held.itemId or held.itemName, whole)
    if not room or whole <= room then return false, false end
    local last, off = whole % room, math.ceil(whole / room)
    if last > 0 and count == room then
        off = 1
    elseif count ~= (last > 0 and last or room) or (last > 0 and left % room ~= last) then
        return false, false
    end
    return math.abs(total * count / whole - paid) <= off, true
end

-- Takes a letter off the booked purchase it is of, which goes with its last one. Answers whether more
-- of it is to come, and whether it comes in several.
function stand.spend(booked, held, cells)
    local left = tonumber(held.count) - cells.count
    if left > 0 then
        held.whole, held.total = held.whole or held.count, held.total or held.buyoutCopper
        held.count, held.buyoutCopper = left, tonumber(held.buyoutCopper) - cells.paid
        return true, true
    end
    for index = #booked, 1, -1 do
        if booked[index] == held then table.remove(booked, index) end
    end
    return false, held.whole ~= nil
end

local function productSafe(a, b)
    local ceiling = tonumber(BBB.MAX_EXACT_PRODUCT) or 2 ^ 53
    local left, right = tonumber(a) or 0, tonumber(b) or 0
    if left < 0 or right < 0 then return false end
    if left == 0 or right == 0 then return true end
    return left <= ceiling / right
end

-- Item id and suffix of a key such as `i:2589` or `i:2589:12`. A key it cannot parse gives nil, and
-- the purchase is refused.
local function parseItemKey(key)
    if type(key) ~= "string" then return nil, nil end
    local id, suffix = key:match("^i:(%d+):(%d+)$")
    if id then return tonumber(id), tonumber(suffix) end
    id = key:match("^i:(%d+)$")
    if id then return tonumber(id), nil end
    return nil, nil
end

-- ── Which page is in the client's list frame ────────────────────────────────
--
-- The client has no call that tells the page, so a hook on `QueryAuctionItems` notes every request,
-- other addons' too. It runs when the query is sent, before the new page arrives; the worst that
-- does is refuse a buy. Retail has no such global, and hooking an absent one raises.
local loadedPage = nil
local pageTracked = false

do
    if callable(_G.hooksecurefunc) and callable(_G.QueryAuctionItems) then
        local ok = pcall(_G.hooksecurefunc, "QueryAuctionItems",
            function(_text, _minLevel, _maxLevel, page, _usable, _rarity, getAll)
                -- A `getAll` download is the whole listing in one batch, page 0 to the client.
                if getAll then
                    loadedPage = 0
                else
                    loadedPage = tonumber(page) or 0
                end
            end)
        pageTracked = ok and true or false
    end
end

-- ── The account's own listings (check 6b) ───────────────────────────────────
--
-- The client refuses a bid on your own auction without an event, so the purchase would end as
-- `unknown`.
--
-- One key for every spelling of a realm.
local function realmKeyOf(v)
    local name = BBB.PlausibleRealmName(v)
    return name and BBB.FoldCase((name:gsub("%p", ""))) or nil
end

-- A table as the key, so no seller's name can collide with it.
local HERE = {}

local function ownNames(self)
    local names = { [HERE] = {} }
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
    local realmOk, realm = guarded(self.GetUploadRealmName, self)
    if not regionOk or not realmOk then return names end
    if type(region) ~= "string" or type(realm) ~= "string" then return names end
    local prefix = region .. "/" .. realm .. "/"
    for key in pairs(roster) do
        if type(key) == "string" and key:sub(1, #prefix) == prefix then
            local name = key:sub(#prefix + 1)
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
    local bare, realm = seller:match("^([^%-]+)%-(.*)$")
    if bare == nil or not names[BBB.FoldCase(bare)] then return false end
    local here, key = names[HERE], realmKeyOf(realm)
    return key == nil or here == nil or next(here) == nil or here[key] == true
end

-- ── The addressed re-read (check 5), per generation ─────────────────────────
--
-- Tests read this count to prove that one press reads the one row it shows. A listing that moved up on
-- the modern house is looked up beside it, by its id, and takes no other's place.
local rowReads = 0

-- Positions in `GetAuctionItemInfo`'s 18 returns. None of them names a random suffix, so the row's
-- link is read as well.
local LEGACY_NAME, LEGACY_COUNT, LEGACY_BUYOUT = 1, 3, 10
local LEGACY_OWNER, LEGACY_OWNER_FULL, LEGACY_SALE_STATUS = 14, 15, 16
local LEGACY_ITEM_ID, LEGACY_HAS_ALL_INFO = 17, 18

local function readLegacyAddressedRow(_self, indexOnPage)
    local index = tonumber(indexOnPage)
    if not index or index < 1 or index ~= math.floor(index) then return nil end
    if not callable(_G.GetAuctionItemInfo) then return nil end
    rowReads = rowReads + 1
    local ok, info = pcall(function()
        return { _G.GetAuctionItemInfo("list", index) }
    end)
    if not ok or type(info) ~= "table" then return nil end
    local itemId = tonumber(info[LEGACY_ITEM_ID])
    -- Never default a missing field: a buyout of zero would be a free auction.
    if not itemId or info[LEGACY_HAS_ALL_INFO] == false then return nil end
    -- All random-suffix versions share one id, and only the link names the version. A link that
    -- names a suffix or another id, or that cannot be parsed, marks the row a version; a missing
    -- link marks nothing.
    local versioned = false
    local parse = BBB.Containers and BBB.Containers.ParseItemLink
    if callable(_G.GetAuctionItemLink) and callable(parse) then
        local okLink, link = pcall(_G.GetAuctionItemLink, "list", index)
        if okLink and type(link) == "string" and link ~= "" then
            local okParse, linkId, variant, representable = pcall(parse, link)
            versioned = not okParse or linkId ~= itemId
                or variant ~= nil or representable == false
        end
    end
    return {
        itemId = itemId,
        name = info[LEGACY_NAME],
        count = tonumber(info[LEGACY_COUNT]) or 0,
        buyoutCopper = tonumber(info[LEGACY_BUYOUT]) or 0,
        seller = info[LEGACY_OWNER_FULL] or info[LEGACY_OWNER],
        saleStatus = tonumber(info[LEGACY_SALE_STATUS]) or 0,
        indexOnPage = index,
        versioned = versioned,
    }
end

-- ── The modern re-read, and the two lanes behind it ─────────────────────────
--
-- The modern house sells stackables as a fill by quantity and everything else as single auctions.
-- The client decides which an item is.

local function modernNamespace()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    return ns
end

local function modernItemKey(itemId)
    local id = tonumber(itemId)
    if not id then return nil end
    local ns = modernNamespace()
    if ns and callable(ns.MakeItemKey) then
        local ok, key = guarded(ns.MakeItemKey, id)
        if ok and type(key) == "table" then return key end
    end
    return { itemID = id }
end

-- Nil where the client has no answer yet: a guess would pick the wrong buy call.
-- `GetItemCommodityStatus` is no substitute, since it takes a bag slot and raises on a key.
local function clientCommodityVerdict(itemId, key)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetItemKeyInfo) then return nil end
    key = key or modernItemKey(itemId)
    if not key then return nil end
    local ok, info = guarded(ns.GetItemKeyInfo, key)
    if not ok or type(info) ~= "table" then return nil end
    local commodity = BBB.PlainValue(info.isCommodity)
    if type(commodity) ~= "boolean" then return nil end
    return commodity
end

-- Reads a row by the search's own rule, so the re-read and the ranking agree. Answers whether none
-- of it is for sale to us, how many units are, and whether the row could not be read.
local function modernRowShare(self, info, commodity)
    local ok, own, competing, unread = pcall(self.AHSearchModernRowShare, self, info,
        commodity)
    if not ok then return true, 0, true end
    competing = tonumber(competing)
    if own ~= false or unread or competing == nil or competing <= 0 then return true, 0 end
    return false, competing
end


local function validIndex(value)
    local index = tonumber(value)
    if not index or index < 1 or index ~= math.floor(index) then return nil end
    return index
end

-- The name in a link's brackets, without the client's inline icon marks.
local function linkName(link)
    if type(link) ~= "string" then return nil end
    local text = link:match("|h%[(.-)%]|h")
    if not text then return nil end
    text = text:gsub("|A.-|a", ""):gsub("|T.-|t", "")
    text = text:match("^%s*(.-)%s*$")
    if text == "" then return nil end
    return text
end

-- The client's result for one auction, or nil.
local function modernResultOf(ns, key, auctionId)
    local okCount, count = guarded(ns.GetNumItemSearchResults, key)
    local most = math.max(1, math.floor(tonumber(BBB.AH_SEARCH_MAX_ROWS) or 200))
    for index = 1, math.min(okCount and tonumber(count) or 0, most) do
        local ok, info = guarded(ns.GetItemSearchResultInfo, key, index)
        if ok and type(info) == "table" and tonumber(info.auctionID) == auctionId then return info end
    end
    return nil
end

-- Reads the index the search recorded. The client takes a bought auction out of its results, which
-- moves the later ones up, so an auction that stands there no more is looked up by its `auctionID`,
-- which is absolute: no page rule is needed, and check 6 names what stands there where it is gone. A
-- `version` line is read under its own key, never the id-only one.
local function readModernItemRow(self, indexOnPage, row, version)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetItemSearchResultInfo) then return nil end
    local index = validIndex(indexOnPage)
    if not index or type(row) ~= "table" then return nil end
    local key
    if version ~= nil then
        key = version.key
        if key == nil and version.retailKey == nil and callable(self.AHSearchVersionKey) then
            local okKey, built = pcall(self.AHSearchVersionKey, self, tonumber(row.itemId),
                version.suffix)
            key = okKey and built or nil
        end
    else
        key = modernItemKey(row.itemId)
    end
    if not key then return nil end
    rowReads = rowReads + 1
    local ok, info = guarded(ns.GetItemSearchResultInfo, key, index)
    if version and version.retailKey then
        info = ok and self.RetailShopping.row(info) or nil
        if not info or info.auctionID ~= row.auctionId then return nil end
    end
    info = ok and type(info) == "table" and info or nil
    local auctionId = tonumber(row.auctionId)
    if auctionId ~= nil and (info == nil or tonumber(info.auctionID) ~= auctionId) then
        info = modernResultOf(ns, key, auctionId) or info
    end
    if info == nil then return nil end
    local quantity = tonumber(info.quantity)
    local buyout = tonumber(info.buyoutAmount)
    -- Never default a missing number: a buyout of zero would be a free auction.
    if not quantity or not buyout then return nil end
    -- A row of N is N auctions at `buyoutAmount` each.
    local perAuction = nil
    if buyout > 0 and quantity >= 1 then
        if not productSafe(buyout, quantity) then return nil end
        perAuction, buyout = buyout, buyout * quantity
    end
    return {
        itemId = tonumber(row.itemId),
        count = quantity,
        buyoutCopper = buyout,
        perAuctionCopper = perAuction,
        auctionId = tonumber(info.auctionID),
        own = (modernRowShare(self, info, false)),
        commodity = false,
        itemLink = info.itemLink,
        name = linkName(info.itemLink),
        itemKey = version ~= nil and info.itemKey or nil,
        keySent = version ~= nil and key or nil,
    }
end

-- Proves only that the response still holds what was shown. What is bought is solved over the whole
-- response, because the server fills across listings. A price shared with the player counts only
-- the other sellers' units.
local function readModernCommodityRow(self, indexOnPage, row)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetCommoditySearchResultInfo) then return nil end
    local index = validIndex(indexOnPage)
    if not index or type(row) ~= "table" then return nil end
    local itemId = tonumber(row.itemId)
    if not itemId then return nil end
    rowReads = rowReads + 1
    local ok, info = guarded(ns.GetCommoditySearchResultInfo, itemId, index)
    if not ok or type(info) ~= "table" then return nil end
    local quantity = tonumber(info.quantity)
    local unit = tonumber(info.unitPrice)
    if not quantity or not unit or not productSafe(unit, quantity) then return nil end
    local own, competing, unreadable = modernRowShare(self, info, true)
    -- A share that cannot be read is not called the player's own; the solve below stops at it.
    if unreadable then own, competing = false, quantity end
    local count = own and quantity or competing
    return {
        itemId = itemId,
        count = count,
        buyoutCopper = unit * count,
        unitCopper = unit,
        auctionId = tonumber(info.auctionID),
        own = own,
        commodity = true,
    }
end

local function readModernAddressedRow(self, indexOnPage, row, version)
    if type(row) == "table" and row.commodity == true then
        return readModernCommodityRow(self, indexOnPage, row)
    end
    return readModernItemRow(self, indexOnPage, row, version)
end

BBB.AH_BUY_READERS = BBB.AH_BUY_READERS
    or { legacy = readLegacyAddressedRow, modern = readModernAddressedRow }

-- ── The commodity quantity solve ────────────────────────────────────────────
--
-- `StartCommoditiesPurchase(itemID, N)` buys the cheapest N units at one total, so an average under
-- the max price can hide units far over it. N counts only units that are each at or under it.
-- `eligibleReads` is kept apart from `rowReads`, which has to stay at one a press.
local eligibleReads = 0

local function solveCommodityFill(self, itemId, capCopper, remaining, frozen)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetNumCommoditySearchResults)
        or not callable(ns.GetCommoditySearchResultInfo) or not callable(self.AHSearchBuyWalk) then
        return nil, "unsupported_client"
    end
    local okCount, count = guarded(ns.GetNumCommoditySearchResults, itemId)
    local rows = okCount and (tonumber(count) or 0) or 0
    local ceiling = math.max(1, math.floor(tonumber(BBB.AH_BUY_COMMODITY_MAX_ROWS) or 200))
    local units, eligible, ownUnits, aboveCap, cheapestOver = {}, 0, 0, 0, nil
    -- The player's own units are left out, and nothing is bought at or past a price the walk holds,
    -- since the server fills from the cheapest units up.
    local walk = self:AHSearchBuyWalk()
    local read = math.min(rows, ceiling)
    for position = 1, read do
        eligibleReads = eligibleReads + 1
        local ok, info = guarded(ns.GetCommoditySearchResultInfo, itemId, position)
        local class, open, unit, quantity = walk.row(ok and info or nil)
        if class == "own" then
            ownUnits = ownUnits + quantity
        elseif class == "open" then
            ownUnits = ownUnits + (quantity - open)
            if unit > capCopper then
                aboveCap = aboveCap + open
                if cheapestOver == nil or unit < cheapestOver then cheapestOver = unit end
            else
                eligible = eligible + open
                units[#units + 1] = { unit = unit, quantity = open, at = position }
            end
        end
    end
    local heldFrom, tierFrom = walk.finish(rows, read)
    local heldUnits, cheapestHeld = 0, nil
    if heldFrom ~= nil then
        local before = {}
        heldUnits, eligible = eligible, 0
        for _, entry in ipairs(units) do
            if entry.unit < heldFrom then
                before[#before + 1] = entry
                eligible = eligible + entry.quantity
            elseif cheapestHeld == nil or entry.unit < cheapestHeld then
                cheapestHeld = entry.unit
            end
        end
        heldUnits = heldUnits - eligible
        units = before
    end
    if eligible <= 0 then
        -- Say what stopped the fill: a held price below the other sellers' units (another of the
        -- player's characters, or a row that cannot be read), else the max price, else the player's
        -- own listing alone.
        local stop, at = nil, cheapestHeld
        if heldUnits <= 0 and cheapestOver ~= nil and heldFrom ~= nil
            and heldFrom <= cheapestOver then
            at = cheapestOver
        end
        if at ~= nil or (heldFrom ~= nil and cheapestOver == nil
            and (tierFrom ~= nil or ownUnits == 0)) then
            stop = (tierFrom ~= nil and (at == nil or at >= tierFrom)) and "tier" or "read"
        end
        if stop == "tier" then
            return nil, "own_auction_only", { held = true }
        elseif stop == "read" then
            return nil, "client_error", { field = "rows" }
        elseif ownUnits > 0 and aboveCap == 0 then
            return nil, "own_auction_only"
        end
        return nil, "over_cap_only"
    end
    -- The client answers cheapest first; sorted anyway, because check 8b compares the dearest unit
    -- bought.
    table.sort(units, function(a, b)
        if a.unit ~= b.unit then return a.unit < b.unit end
        return a.at < b.at
    end)
    -- Never fall back to every eligible unit: that is a quantity nobody asked for.
    if frozen == nil and remaining == nil then
        return nil, "client_error", { field = "quantity" }
    end
    local target = eligible
    if frozen ~= nil then
        target = frozen
    elseif remaining < target then
        target = remaining
    end
    if target <= 0 then return nil, "nothing_remaining", { remaining = remaining or 0 } end
    if target > eligible then
        -- The quantity is fixed once the purchase has begun. Lowering it here would buy an amount
        -- the player never saw.
        return nil, "cap_exceeded", { field = "eligible", was = target, now = eligible }
    end
    local left, total, marginal = target, 0, 0
    for _, entry in ipairs(units) do
        if left <= 0 then break end
        local take = entry.quantity
        if take > left then take = left end
        if not productSafe(entry.unit, take) then return nil, "client_error" end
        total = total + entry.unit * take
        marginal = entry.unit
        left = left - take
    end
    return {
        quantity = target,
        totalCopper = total,
        marginalUnitCopper = marginal,
        cheapestUnitCopper = units[1].unit,
        ladder = units,
    }
end

-- Filled in below, with the standing purchase.
local standingFrozenQuantity
-- The price and the total a standing purchase with no max price was begun at.
local standingOffer

-- A max price holding `{ reason = ... }` is one the website could not work out: nothing may buy on
-- it.
local function readCapCopper(action)
    local cap = type(action) == "table" and action.maxUnitCopper or nil
    if type(cap) ~= "table" or tonumber(cap.copper) == nil then
        return nil, "client_error",
            { field = "cap", blocked = type(cap) == "table" and cap.reason or nil }
    end
    return tonumber(cap.copper), nil, nil, cap
end

-- ── The store ───────────────────────────────────────────────────────────────
--
-- `progress` is what presses here bought for each task, `pending` the attempts still waiting for
-- their invoice. A row with `failedOnError` waits for its invoice too, but does not hold its task.
local function shoppingStore(self)
    local ok, store = guarded(self.GlobalTable, self, "shopping")
    if not ok or type(store) ~= "table" then return nil end
    return store
end

local function progressTable(self)
    local store = shoppingStore(self)
    if not store then return nil end
    if type(store.progress) ~= "table" then store.progress = {} end
    return store.progress
end

local function pendingTable(self)
    local store = shoppingStore(self)
    if not store then return nil end
    if type(store.pending) ~= "table" then store.pending = {} end
    return store.pending
end

-- Never creates the table, because painting must not change the saved file.
local function pendingRowsIfAny(self)
    local store = shoppingStore(self)
    if not store or type(store.pending) ~= "table" then return nil end
    return store.pending
end

-- The number of attempts this character still waits on and their bound, once the bound is reached;
-- nil where there is room. Other characters' attempts do not count, since only their own mail
-- settles them.
local function pendingFull(self)
    local rows = pendingRowsIfAny(self)
    if type(rows) ~= "table" then return nil end
    local key, unnamed = stand.key(self)
    local realmKey = unnamed and stand.anywhere or key
    local who = BBB:GetPlayerName()
    who = type(who) == "string" and who or nil
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.AH_BUY_PENDING_MAX, 200)))
    local window = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_MATCH_WINDOW, 48 * 60 * 60))
    local okNow, now = guarded(self.ServerNow, self)
    now = (okNow and type(now) == "number") and now or nil
    local open = 0
    for _, held in ipairs(rows) do
        local at = type(held) == "table" and tonumber(held.at) or nil
        if type(held) == "table" and not held.failedOnError
            and not (now and at and now - at > window) then
            local market = stand.named(held.realmFaction)
            if (market == nil or realmKey == stand.anywhere or market == realmKey)
                and (held.character == nil or held.character == who) then
                open = open + 1
            end
        end
    end
    if open < cap then return nil end
    return open, cap
end

local function progressKey(taskUid, revision)
    return tostring(taskUid) .. "@" .. tostring(revision)
end

-- Nil for a stamp that cannot be ordered. NaN or an infinity would keep its row forever while dated
-- rows were dropped.
local function progressStamp(row)
    local at = type(row) == "table" and row.at or nil
    if type(at) ~= "number" or at ~= at or at >= math.huge or at <= -math.huge then
        return nil
    end
    return at
end

-- A task's progress is the highest total under any of its revisions, because the website keeps the
-- task across a revision. `bookProgress` must count every write in `writes`, or this cache goes
-- stale.
local progressTotals = { rows = nil, writes = 0, seen = -1, byUid = nil }

-- The lowest key wins a tie, so one store always names the same row.
local function taskTotals(rows)
    local memo = progressTotals
    if memo.rows == rows and memo.seen == memo.writes then return memo.byUid end
    local byUid = {}
    for key, row in pairs(rows) do
        local uid = type(key) == "string" and key:match("^(.*)@[^@]*$") or nil
        local qty = type(row) == "table" and tonumber(row.qty) or nil
        if uid ~= nil and qty ~= nil and qty == qty then
            local best = byUid[uid]
            if best == nil or qty > best.qty or (qty == best.qty and key < best.key) then
                byUid[uid] = { qty = qty, key = key }
            end
        end
    end
    memo.rows, memo.seen, memo.byUid = rows, memo.writes, byUid
    return byUid
end

-- The rows the current plan's tasks read, or nil where no plan can be read: each task's own
-- revision, and the row with its highest total.
local function residentProgressKeys(self, rows)
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = guarded(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    local totals = taskTotals(rows)
    local keys = {}
    for _, task in ipairs(tasks) do
        if type(task) == "table" and task.taskUid ~= nil then
            keys[progressKey(task.taskUid, task.revision)] = true
            local best = totals[tostring(task.taskUid)]
            if best ~= nil then keys[best.key] = true end
        end
    end
    return keys
end

-- Oldest rows go first, never `keep` or one a current task reads: without it a finished task could
-- be bought again. If the plan cannot be read, nothing is dropped.
local function pruneProgress(self, rows, keep)
    -- `StoredBound`, because a NaN or an infinity in the setting would drop every row or none.
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.AH_BUY_PROGRESS_MAX, 500)))
    local count = 0
    for _ in pairs(rows) do count = count + 1 end
    if count <= cap then return end
    local resident = residentProgressKeys(self, rows)
    if resident == nil then return end
    local candidates = {}
    for key, row in pairs(rows) do
        if key ~= keep and not resident[key] then
            candidates[#candidates + 1] =
                { key = key, name = tostring(key), at = progressStamp(row) }
        end
    end
    table.sort(candidates, function(a, b)
        if a.at ~= b.at then
            if a.at == nil then return true end
            if b.at == nil then return false end
            return a.at < b.at
        end
        return a.name < b.name
    end)
    for _, entry in ipairs(candidates) do
        if count <= cap then break end
        rows[entry.key] = nil
        count = count - 1
    end
end

function BBB:AHBuySessionProgress(taskUid, revision)
    local rows = progressTable(self)
    if not rows then return 0 end
    local row = rows[progressKey(taskUid, revision)]
    local qty = type(row) == "table" and tonumber(row.qty) or 0
    local best = taskTotals(rows)[tostring(taskUid)]
    if best ~= nil and best.qty > qty then qty = best.qty end
    return qty
end

-- The quantity still wanted, or nil where the task names none. The higher of the plan's progress
-- and ours counts, because the plan does not change until a new one loads. Never subtract
-- `stockOffset` here: a task would complete without a purchase.
function BBB:AHBuyRemaining(task, action)
    if type(task) ~= "table" then return nil end
    local requested = tonumber(task.requestedQty)
    if requested == nil and type(task.progress) == "table" then
        requested = tonumber(task.progress.requestedQty)
    end
    if requested == nil and type(action) == "table" then
        requested = tonumber(action.qty)
    end
    if requested == nil then return nil end
    local planQty = 0
    if type(task.progress) == "table" then planQty = tonumber(task.progress.qty) or 0 end
    local sessionQty = self:AHBuySessionProgress(task.taskUid, task.revision)
    local done = planQty
    if sessionQty > done then done = sessionQty end
    local remaining = requested - done
    if remaining < 0 then remaining = 0 end
    return remaining
end

-- ── Sentences ───────────────────────────────────────────────────────────────
--
-- Looked up at call time, because `Locales\enUS.lua` loads after this file.

-- Nil for a value the formatter refuses; the caller then uses the sentence without figures.
local function moneyText(self, copper)
    if callable(self.FormatMoneyIcons) then
        local ok, text = pcall(self.FormatMoneyIcons, self, copper)
        if ok and type(text) == "string" then return text end
    end
    if callable(self.FormatMoney) then
        local ok, text = pcall(self.FormatMoney, self, copper)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

-- In bytes. Holds a WoW Forever name, which is a first and a last name; anything longer is a
-- damaged saved file.
local UNCONFIRMED_ELSEWHERE_NAME_MAX = 48

-- Nil for a word outside `BBB.AH_BUY_REFUSALS`. `detail` is the third answer of
-- `BBB:AHBuyRevalidate`.
function BBB:AHBuyRefusalText(reason, detail)
    if reason == "plan_stale" then
        return BBB.LocaleLabel("AH_BUY_PLAN_STALE",
            "your task list is out of date; the next one from the desktop app can load on its own,"
            .. " or right away after a reload")
    elseif reason == "not_available_here" then
        -- The task is this character's; only the neutral house is wrong.
        if type(detail) == "table" and detail.cause == "neutral_house"
            and callable(self.WorkflowNeutralHouseText) then
            return self:WorkflowNeutralHouseText()
        end
        -- Names the character from an assigned name or a `<REGION>:<Name>-<Realm>-<Faction>` key,
        -- and nobody where that name is the player's own or theirs cannot be read. The text comes
        -- from a file, so `SafeEcho` strips its `|` escapes.
        if type(detail) == "table" and detail.field == "character"
            and type(detail.was) == "string" and detail.was ~= "" then
            local raw = detail.was:match("^%a+:([^%-]+)%-")
            if raw == nil and not detail.was:find("^%a+:") then raw = detail.was end
            local okName, player = guarded(self.GetPlayerName, self)
            if raw ~= nil and (not okName or type(player) ~= "string" or raw == player) then
                raw = nil
            end
            local name = raw and BBB.SafeEcho(raw, UNCONFIRMED_ELSEWHERE_NAME_MAX) or ""
            if name ~= "" then
                return BBB.FormatLabel("AH_BUY_NOT_AVAILABLE_CHARACTER_NAMED",
                    "this task belongs to %s", name)
            end
        end
        return BBB.LocaleLabel("AH_BUY_NOT_AVAILABLE_HERE",
            "this task belongs to another realm or another character")
    elseif reason == "adapter_disabled" then
        return (BBB.ActionFamilyReleaseOffText and BBB:ActionFamilyReleaseOffText("buy"))
            or BBB.LocaleLabel("AH_BUY_SWITCHED_OFF", "guided buying is switched off")
    elseif reason == "adapter_unsupported" or reason == "unsupported_client" then
        if type(detail) == "table" and detail.field == "mode" then
            return BBB.LocaleLabel("AH_BUY_BID_UNSUPPORTED",
                "this task asks for a bid, and guided buying buys only at buyout")
        end
        return BBB.LocaleLabel("AH_BUY_UNSUPPORTED",
            "buying is not supported here")
    elseif reason == "not_buyable" then
        local why = type(detail) == "table" and detail.blocked or nil
        if why == "no_qty_configured" then
            return BBB.LocaleLabel("AH_BUY_NOT_BUYABLE_QTY",
                "this task sets no quantity, so nothing is bought for it")
        elseif why == "no_cap_configured" or why == "cap_unresolved" then
            return BBB.LocaleLabel("AH_BUY_NOT_BUYABLE_CAP",
                "this task has no max price to buy under, so nothing is bought for it")
        end
        return BBB.LocaleLabel("AH_BUY_NOT_BUYABLE", "nothing can be bought for this task")
    elseif reason == "ah_closed" then
        return BBB.LocaleLabel("AH_BUY_AH_CLOSED", "open the auction house first")
    elseif reason == "combat" then
        return BBB.LocaleLabel("AH_BUY_COMBAT", "not while you are in combat")
    elseif reason == "wrong_generation" then
        return BBB.LocaleLabel("AH_BUY_WRONG_GENERATION",
            "the addon lost track of the auction house, so reopen it and search again")
    elseif reason == "item_key_ambiguous" then
        return BBB.LocaleLabel("AH_SEARCH_ITEM_KEY_AMBIGUOUS",
            "the auction house search cannot tell this item's"
            .. " variants apart; use the auction house window")
    elseif reason == "wrong_page" then
        -- Without the page hook, loading the page would never clear this refusal, so do not tell
        -- the player to.
        if type(detail) == "table" and detail.tracked == false then
            return BBB.LocaleLabel("AH_BUY_PAGE_UNTRACKED",
                "the game will not say which page the auction house is showing,"
                .. " so buying from the list is off here")
        end
        -- The hook has seen no query yet. The next search tells it the page.
        if type(detail) == "table" and detail.tracked == true and detail.loaded == nil then
            return BBB.LocaleLabel("AH_BUY_PAGE_UNKNOWN",
                "search again so the page is known")
        end
        local page = (type(detail) == "table" and tonumber(detail.page) or 0) + 1
        return BBB.FormatLabel("AH_BUY_WRONG_PAGE",
            "load page %d to buy this listing", page)
    elseif reason == "listing_moved" then
        if type(detail) == "table" and detail.field == "version" then
            if detail.unread then
                return BBB.LocaleLabel("AH_BUY_VARIANT_UNREAD",
                    "that listing's variant could not be read")
            end
            return BBB.LocaleLabel("AH_BUY_OTHER_VARIANT",
                "that listing is another variant of this item")
        end
        return BBB.LocaleLabel("AH_BUY_LISTING_MOVED",
            "that listing changed while you were reading it; search again")
    elseif reason == "own_auction_only" then
        -- Another of the player's characters sells at the price the fill stopped at.
        if type(detail) == "table" and detail.held == true then
            return BBB.LocaleLabel("SHOP_BUY_HELD_TIER", "Another of your characters is selling"
                .. " at the cheapest price; buy in the auction house's own window or cancel"
                .. " that listing.")
        end
        return BBB.LocaleLabel("AH_BUY_OWN_AUCTION",
            "that listing is your own")
    elseif reason == "over_delivery_unconfirmed" then
        local count = type(detail) == "table" and tonumber(detail.count) or 0
        local remaining = type(detail) == "table" and tonumber(detail.remaining) or 0
        return BBB.FormatLabel("AH_BUY_OVER_DELIVERY",
            "this buys %d; you asked for %d more", count, remaining)
    elseif reason == "cap_exceeded" then
        if type(detail) == "table" and detail.field == "maxTotal" then
            local cost, ceiling = moneyText(self, detail.now), moneyText(self, detail.was)
            if cost and ceiling then
                return BBB.FormatLabel("AH_BUY_CAP_EXCEEDED_TOTAL",
                    "this costs %s, more than the %s you set for the whole purchase",
                    cost, ceiling)
            end
        end
        return BBB.LocaleLabel("AH_BUY_CAP_EXCEEDED",
            "that costs more than your max price allows")
    elseif reason == "cap_stale" then
        return BBB.LocaleLabel("AH_BUY_CAP_STALE",
            "your max price has not been refreshed lately; check it before you buy")
    elseif reason == "cap_over_held" then
        if type(detail) == "table" and detail.unheld == true then
            return BBB.LocaleLabel("AH_BUY_CAP_UNHELD",
                "the addon has no price for this item, so your max price cannot be compared;"
                .. " check it before you buy")
        end
        local multiple = type(detail) == "table" and tonumber(detail.multiple)
            or tonumber(BBB.AH_BUY_CAP_HELD_MULTIPLIER) or 3
        if type(detail) == "table" and detail.offer == true then
            return BBB.FormatLabel("AH_BUY_OFFER_OVER_HELD",
                "this listing is over %d times your in-game market value or min buyout for"
                .. " this item; check it before you buy", multiple)
        end
        return BBB.FormatLabel("AH_BUY_CAP_OVER_HELD",
            "your max price is over %d times your in-game market value or min buyout for"
            .. " this item; check it before you buy", multiple)
    elseif reason == "insufficient_funds" then
        local cost = type(detail) == "table" and moneyText(self, detail.was) or nil
        local purse = type(detail) == "table" and moneyText(self, detail.now) or nil
        if cost and purse then
            return BBB.FormatLabel("AH_BUY_INSUFFICIENT_FUNDS_NAMED",
                "this costs %s and you have %s", cost, purse)
        end
        return BBB.LocaleLabel("AH_BUY_INSUFFICIENT_FUNDS",
            "you do not have enough gold for this")
    elseif reason == "copper_precision_unsupported" then
        return BBB.LocaleLabel("AH_BUY_COPPER_PRECISION",
            "the game accepts only whole silver for this purchase")
    elseif reason == "over_cap_only" then
        return BBB.LocaleLabel("AH_BUY_OVER_CAP_ONLY",
            "nothing at or below your max price right now")
    elseif reason == "nothing_remaining" then
        if type(detail) == "table" and detail.field == "shown" then
            return BBB.LocaleLabel("SHOP_BUY_STOCK_COVERS", "You already have enough.")
        end
        if type(detail) == "table" and detail.lane == "local" then
            return BBB.LocaleLabel("SHOP_BUY_LINE_DONE",
                "Everything on this line is bought. Raise the"
                .. " quantity or press Reset bought.")
        end
        return BBB.LocaleLabel("AH_BUY_NOTHING_REMAINING",
            "you have already bought everything this task asked for")
    elseif reason == "list_changed" then
        if type(detail) == "table" and detail.field == "removed" then
            return BBB.LocaleLabel("SHOP_BUY_LINE_REMOVED",
                "that item is no longer on your list, so nothing was bought")
        end
        return BBB.LocaleLabel("SHOP_BUY_LINE_CHANGED",
            "you changed this line; check the new numbers, then press again")
    elseif reason == "cap_missing" then
        return BBB.LocaleLabel("SHOP_BUY_CAP_MISSING",
            "Set a max price for this line first.")
    elseif reason == "deal_unpriced" then
        return BBB.LocaleLabel("AH_BUY_DEAL_UNPRICED",
            "the vendor's price for this item is not known yet")
    elseif reason == "deal_short" then
        return BBB.LocaleLabel("AH_BUY_DEAL_SHORT",
            "this listing no longer makes your minimum profit at a vendor")
    elseif reason == "quote_unavailable" or reason == "self_found" then
        -- The client's own sentence, as Blizzard's buy window shows it.
        local own = reason == "self_found"
            and rawget(_G, "ERR_PLAYER_IS_SELF_FOUND_CANNOT_USE_AUCTION_HOUSE") or nil
        if type(own) == "string" and own ~= "" then return own end
        return BBB.LocaleLabel("AH_BUY_QUOTE_UNAVAILABLE",
            "the game did not quote a price for that quantity")
    elseif reason == "throttle_not_ready" then
        return BBB.LocaleLabel("AH_BUY_THROTTLE_NOT_READY",
            "the auction house is still busy; try again in a moment")
    elseif reason == "quote_changed" then
        -- Callers may ask with the bare word, which must not read "from 0 to 0".
        local was = type(detail) == "table" and moneyText(self, detail.was) or nil
        local now = type(detail) == "table" and moneyText(self, detail.now) or nil
        if was and now then
            return BBB.FormatLabel("AH_BUY_QUOTE_CHANGED",
                "the price moved from %s to %s; check it before you confirm", was, now)
        end
        return BBB.LocaleLabel("AH_BUY_QUOTE_CHANGED_UNNAMED",
            "the price changed; check it before you confirm")
    elseif reason == "quote_expired" then
        return BBB.LocaleLabel("AH_BUY_QUOTE_EXPIRED",
            "that quote expired; start the purchase again")
    elseif reason == "listing_rechecking" then
        -- A quote under the estimate is checked again too, and is not "above" it.
        local was = type(detail) == "table" and tonumber(detail.was) or nil
        local now = type(detail) == "table" and tonumber(detail.now) or nil
        if was ~= nil and now ~= nil and now < was then
            return BBB.LocaleLabel("AH_POST_DEFER_PRICE_STALE", "re-checking the price")
        end
        return BBB.LocaleLabel("AH_BUY_LISTING_RECHECKING",
            "the price is above what your search showed; checking the listings again")
    elseif reason == "quantity_changed" then
        return BBB.LocaleLabel("AH_BUY_QUANTITY_CHANGED",
            "the quantity changed, so the purchase was cancelled; start it again")
    elseif reason == "no_purchase_started" then
        return BBB.LocaleLabel("AH_BUY_NO_PURCHASE_STARTED",
            "there is no purchase waiting to be confirmed")
    elseif reason == "superseded" then
        return BBB.LocaleLabel("AH_BUY_SUPERSEDED",
            "another buy window took over this purchase; search again")
    elseif reason == "receipt_queue_full" then
        -- The store of unconfirmed attempts is full; only their mail makes room.
        if type(detail) == "table" and detail.field == "pending" then
            return self:AHBuyOutcomeText("unknown")
        end
        return BBB.LocaleLabel("AH_BUY_RECEIPT_QUEUE_FULL",
            "there is no room to record this until the desktop app syncs; /reload, then"
                .. " try again")
    elseif reason == "awaiting_client_confirmation" then
        return BBB.LocaleLabel("AH_BUY_AWAITING_CONFIRMATION",
            "the last purchase is still being confirmed; press again in a moment")
    elseif reason == "throttled" then
        return BBB.LocaleLabel("AH_BUY_THROTTLED",
            "the auction house is busy; try again in a moment")
    elseif reason == "client_error" then
        return BBB.LocaleLabel("AH_BUY_CLIENT_ERROR",
            "the game answered with numbers this addon cannot compare exactly")
    end
    return nil
end

function BBB:AHBuyOutcomeText(outcome)
    if outcome == "confirmed" then
        return BBB.LocaleLabel("AH_BUY_CONFIRMED", "bought")
    elseif outcome == "failed" then
        return BBB.LocaleLabel("AH_BUY_PROTECTION_REFUSED",
            "the game refused the action; it is not supported here")
    elseif outcome == "unknown" then
        return BBB.LocaleLabel("AH_BUY_UNCONFIRMED",
            "the purchase could not be confirmed; if it went through, it waits in your"
            .. " mail: check it before trying again")
    end
    return nil
end

--- `clientError` is the auction house's own error code, where it gave one.
function BBB:AHBuyFailureText(failure, clientError)
    if failure == "protection_refused" then
        return BBB.LocaleLabel("AH_BUY_PROTECTION_REFUSED",
            "the game refused the action; it is not supported here")
    elseif failure == "purchase_failed" then
        local enum = type(_G.Enum) == "table" and _G.Enum.AuctionHouseError or nil
        local notFound = type(enum) == "table" and tonumber(enum.ItemNotFound) or nil
        if notFound ~= nil and tonumber(clientError) == notFound then
            return BBB.LocaleLabel("AH_BUY_SOLD_FIRST",
                "somebody else bought that listing first; search again")
        end
        -- The client's own sentence, as its auction house shows it.
        local selfFound = type(enum) == "table" and tonumber(enum.SelfFound) or nil
        local own = rawget(_G, "ERR_PLAYER_IS_SELF_FOUND_CANNOT_USE_AUCTION_HOUSE")
        if selfFound ~= nil and tonumber(clientError) == selfFound
            and type(own) == "string" and own ~= "" then
            return own
        end
        return BBB.LocaleLabel("AH_BUY_PURCHASE_FAILED",
            "the auction house did not complete that purchase")
    end
    return nil
end

--- For a task held by another character's purchase. Nothing here can settle it, so no press goes
--- with it.
function BBB:AHBuyUnconfirmedElsewhereText(character)
    -- The name comes from the saved file, so its `|` escapes are stripped.
    local name = type(character) == "string"
        and BBB.SafeEcho(character, UNCONFIRMED_ELSEWHERE_NAME_MAX) or ""
    if name == "" then
        return BBB.LocaleLabel("AH_BUY_UNCONFIRMED_ELSEWHERE_UNNAMED",
            "waiting on another character's purchase that could not be"
            .. " confirmed; check that character's bags and mail")
    end
    return BBB.FormatLabel("AH_BUY_UNCONFIRMED_ELSEWHERE",
        "waiting on a purchase by %s that could not be"
        .. " confirmed; check that character's bags and mail", name)
end

-- ── The registry entry ──────────────────────────────────────────────────────
local registered = false

local function describeBuy()
    -- `/bbb verify` may call this at any time, so it only looks at what the client has and sends
    -- nothing.
    local generation = "unknown"
    local ok, verdict = guarded(BBB.WorkflowActionGeneration, BBB)
    if ok and type(verdict) == "string" then generation = verdict end
    if generation ~= "legacy" and generation ~= "modern" then
        return { available = false, reason = "generation_mismatch", generation = generation }
    end
    if generation == "legacy" then
        if not callable(_G.PlaceAuctionBid) or not callable(_G.GetAuctionItemInfo) then
            return { available = false, reason = "api_absent", generation = generation }
        end
    else
        local ns = _G.C_AuctionHouse
        if type(ns) ~= "table" or not callable(ns.PlaceBid) then
            return { available = false, reason = "api_absent", generation = generation }
        end
    end
    return { available = true, reason = "ok", generation = generation }
end

local function ensureRegistered(self)
    if registered then return end
    registered = true
    if not callable(self.RegisterActionAdapter) then return end
    if callable(self.ActionAdapter) then
        local ok, held = guarded(self.ActionAdapter, self, "buy")
        if ok and held ~= nil then return end
    end
    pcall(self.RegisterActionAdapter, self, {
        family = "buy",
        enabled = function() return true end,
        describe = describeBuy,
        -- The buy is an ordinary call from our own click, so there is no secure button to set up.
        arm = function() return true end,
        commit = function(prepared) return BBB:AHBuyCommit(prepared) end,
    })
end

--- Registers the buy family once and never raises, so `/bbb verify` can ask about it without a
--- purchase.
function BBB:AHBuyEnsureAdapter()
    ensureRegistered(self)
    return self:ActionAdapter("buy") ~= nil
end

-- ── The revalidation ────────────────────────────────────────────────────────

-- A word missing here becomes `client_error`, because an unknown one would render as nothing.
local CHOKE_REFUSALS = {
    plan_stale = "plan_stale",
    wrong_realm = "not_available_here",
    wrong_character = "not_available_here",
    adapter_disabled = "adapter_disabled",
    adapter_unsupported = "adapter_unsupported",
    house_closed = "ah_closed",
    in_combat = "combat",
    wrong_generation = "wrong_generation",
}

-- `throttled` is left out on purpose: it paces searches, and a buy sends none.
local READY_REFUSALS = {
    ah_closed = "ah_closed",
    combat = "combat",
    adapter_disabled = "adapter_disabled",
    generation_unknown = "wrong_generation",
    unsupported_client = "unsupported_client",
}

local taskRecord = ActionKit.taskRecord

-- `source` counts from 0 and the table from 1. `asOf` is in epoch seconds here.
local function legendAsOf(action, source)
    local srcs = type(action) == "table" and action.srcs or nil
    if type(srcs) ~= "table" then return nil end
    local index = tonumber(source)
    if index == nil then return nil end
    local entry = srcs[index + 1]
    if type(entry) ~= "table" then return nil end
    return tonumber(entry.asOf), entry.name
end

-- An absent function means no. On such a client a buyout with copper in it fails without a word,
-- and it cannot be rounded because it must be paid exactly.
local function supportsCopperValues()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return false end
    local fn = ns.SupportsCopperValues
    if not callable(fn) then return false end
    local ok, value = guarded(fn)
    return ok and value == true
end

local function clientItemName(self, itemId)
    if not callable(self.AHSearchItemName) then return nil end
    local ok, name = guarded(self.AHSearchItemName, self, itemId)
    if not ok or type(name) ~= "string" or name == "" then return nil end
    return name
end

local planInputs, localInputs, sharedChecks

-- The version a purchase is held to, from the stored line or the task alone; the row is compared with it and never
-- trusted.
local function versionFor(self, itemId, suffix)
    if callable(self.ShoppingHouseSuffix) then suffix = self:ShoppingHouseSuffix(itemId, suffix) end
    return suffix ~= nil and { suffix = suffix } or nil
end

-- Every check before a purchase; the first that fails stops it, and nothing is changed. The click
-- runs it again. Two parts of `request` are easy to misread:
-- - `held` is the item's figure `{ copper, basis, source, asOf, ... }` as read at the press, and
--   `false` where the tab looked and nothing prices the item.
-- - `capOverHeldAck` is the yes as `{ held, cap }`, `capUnheldAck` the max price a yes was given
--   for with no figure held.
function BBB:AHBuyRevalidate(request)
    ensureRegistered(self)
    if type(request) ~= "table" then return nil, "client_error" end
    local uid = request.taskUid
    if type(uid) ~= "string" or uid == "" then return nil, "client_error" end
    local row = request.row
    if type(row) ~= "table" then return nil, "client_error" end

    -- The lane is decided once, here, so a task can never be bought through a list line's checks or
    -- the other way round.
    local resolve = request.lane == "local" and localInputs or planInputs
    local inputs, laneReason, laneDetail = resolve(self, request, uid)
    if not inputs then return nil, laneReason, laneDetail end
    local prepared, reason, detail = sharedChecks(self, request, uid, row, inputs)
    if prepared == nil and inputs.offerCopper ~= nil and OFFER_MOVED[reason] then
        return nil, offerMoved(inputs.ceiling ~= nil and detail or nil)
    end
    -- Fewer units are left at the max price than the press showed.
    if prepared == nil and inputs.shownTotal ~= nil and reason == "cap_exceeded"
        and type(detail) == "table" and detail.field == "quantity" then
        return nil, offerMoved(detail)
    end
    return prepared, reason, detail
end

-- ── The plan lane's checks 1-4 ──────────────────────────────────────────────
planInputs = function(self, request, uid)
    -- Check 1. The plan can be read and has not expired.
    if ActionKit.planState(self) == nil then return nil, "plan_stale" end
    local task = taskRecord(self, uid)
    if not task then return nil, "plan_stale" end

    -- Check 2. The task was not rewritten between the paint and the click.
    if request.taskRevision ~= nil and request.taskRevision ~= task.revision then
        return nil, "plan_stale",
            { field = "revision", was = request.taskRevision, now = task.revision }
    end

    -- Check 3. The task is meant for this realm, character and game version. A scope this build
    -- does not know is refused, because it may belong to another realm. `now` in the answer has the
    -- same shape as `was`.
    local okScope, inScope, axis = false, nil, nil
    if callable(self.MatchesWorkflowScope) then
        okScope, inScope, axis = pcall(self.MatchesWorkflowScope, self,
            task.scopeKind, task.scopeValue, task.scopeGameVersion)
    end
    if not okScope or inScope ~= true then
        if okScope and (axis == "realm" or axis == "character") then
            local now
            if task.scopeKind == "character" then
                local okKey, key = guarded(self.GetPlayerRegionCharacterKey, self)
                now = okKey and key or nil
            else
                local okMarket, marketKey = guarded(self.GetMarketKey, self)
                local okKey, realmKey = guarded(self.GetRealmKey, self)
                now = (okMarket and type(marketKey) == "string") and marketKey
                    or (okKey and realmKey) or nil
            end
            return nil, "not_available_here",
                { field = axis, was = task.scopeValue, now = now }
        end
        if okScope and axis == "game_version" then
            -- `was` is the task's own game version where that is what disagreed, never its realm or
            -- character key.
            local okVersion, version = guarded(self.WorkflowScopeGameVersion, self)
            if not okVersion then version = nil end
            local was = task.scopeValue
            if task.scopeGameVersion ~= nil and task.scopeGameVersion ~= version then
                was = task.scopeGameVersion
            end
            return nil, "not_available_here",
                { field = "game_version", was = was, now = version }
        end
        return nil, "not_available_here", { field = "scope", was = task.scopeKind }
    end

    -- Check 3b. The character the task is assigned to, where it names one.
    if task.assignedCharacter ~= nil then
        local okName, name = guarded(self.GetPlayerName, self)
        if not okName then name = nil end
        if type(name) ~= "string" or name ~= task.assignedCharacter then
            return nil, "not_available_here",
                { field = "character", was = task.assignedCharacter,
                  now = name }
        end
    end

    -- Check 4. `WorkflowActionTask` is the only way to a task's `action`, and it checks the
    -- switches, the client's abilities, the open house and combat.
    if not callable(self.WorkflowActionTask) then return nil, "adapter_unsupported" end
    local action, blocked, family, cause = self:WorkflowActionTask(uid)
    if not action then
        -- `cause` tells a neutral house from another realm's task.
        return nil, CHOKE_REFUSALS[blocked] or "client_error",
            { blocked = blocked, cause = cause }
    end
    if family ~= "buy" then return nil, "client_error", { blocked = "wrong_family" } end
    -- The website marks a task it could not work out as `blocked` and still sends it. One with no
    -- quantity carries `qty = 1` as a placeholder, so a press must never act on it.
    if action.blocked ~= nil then
        local why = type(action.blocked) == "table" and action.blocked.reason or nil
        return nil, "not_buyable", { field = "blocked", blocked = why }
    end
    -- "I have enough" closes this revision without changing its bought count.
    local read, skipped = guarded(self.ShoppingIsSkipped, self, task)
    if not read then return nil, "client_error" end
    if skipped then return nil, "not_buyable", { field = "blocked", blocked = "already_done" } end

    -- Must come before check 7, which would read a stack for a finished task as an over-delivery
    -- that the player could accept.
    local remaining = self:AHBuyRemaining(task, action)
    if remaining ~= nil and remaining <= 0 then
        return nil, "nothing_remaining", { remaining = 0 }
    end

    local stamps = self:WorkflowReceiptStamps(uid, task.revision) or {}
    return {
        lane = "plan",
        task = task,
        action = action,
        family = family,
        taskRevision = task.revision,
        planSequence = stamps.planSequence,
        deviceRef = stamps.deviceRef,
        remaining = remaining,
        version = versionFor(self, (parseItemKey(action.itemKey))),
    }
end

-- ── The local lane's checks L1-L3 ───────────────────────────────────────────
-- L1: the line is still as it was shown. L3: it still wants some and has a max price; a Watch line,
-- and on Retail and WoW Forever any line, may have none and is then bound by the price the press
-- showed. L2: every check of `WorkflowActionTask` that is not about the plan. The website is never
-- needed, and no market price is read here (tests/support/price_fence.lua).

-- The checker bounds an amount by the most that a website or a player may name. A price the listing itself asks may be
-- higher, so it goes in at that bound, and localInputs puts it back on the action.
local function localBuyBlock(self, line, listName, offerCopper, ceiling)
    local most = tonumber(BBB.LOCAL_MAX_MONEY_COPPER) or 50000000000
    local stamp = tonumber(line.capSetAt)
    if not stamp or stamp <= 0 then
        local okNow, now = guarded(self.ServerNow, self)
        stamp = (okNow and type(now) == "number" and now > 0) and math.floor(now) or 1
    end
    local name = type(listName) == "string" and listName ~= "" and listName or "list"
    return {
        itemKey = "i:" .. tostring(line.itemId),
        qty = line.remaining,
        mode = "buyout",
        sourcing = "ah",
        listName = name,
        maxUnitCopper = { copper = offerCopper and math.min(offerCopper, most) or line.capCopper, source = 0 },
        maxTotalCopper = ceiling and { copper = math.min(ceiling, most), source = 0 } or nil,
        srcs = { { name = offerCopper and "the listing's price" or "your max price",
            asOf = stamp } },
    }
end

-- Nil where a unit has no exact price of its own, as in a legacy stack.
local function rowUnitCopper(row)
    local perAuction = tonumber(row.perAuctionCopper)
    if perAuction ~= nil then
        if perAuction >= 1 and perAuction == math.floor(perAuction) then return perAuction end
        return nil
    end
    if row.commodity ~= true then return nil end
    local count, total = tonumber(row.count), tonumber(row.buyoutCopper)
    if not count or not total or count < 1 or total < 1 or total % count ~= 0 then return nil end
    return total / count
end

-- Where a line has no max price, one press buys only the units below the first price that is the
-- player's bait percent over the cheapest. The next press buys the rest.
-- - `began`: the lowest unit price a cheap part was started at, per item, for the session.
-- - `cut`: lines split this visit. A line is split once, or slowly climbing prices cost many
--   clicks.
-- - `parts`: lines whose cheap part was started; only a confirmed purchase moves one to `cut`.
local fillStep = { began = {}, cut = {}, parts = {} }

-- Nil where there is no jump in price, or line `uid` was already split this visit.
function fillStep.part(self, solved, uid)
    if uid ~= nil and fillStep.cut[uid] then return nil end
    local okPercent, percent = guarded(self.BaitPercent, self)
    percent = okPercent and tonumber(percent) or nil
    local ladder = type(solved) == "table" and solved.ladder or nil
    local wanted = type(solved) == "table" and tonumber(solved.quantity) or nil
    if percent == nil or percent < 1 or wanted == nil or type(ladder) ~= "table"
        or ladder[1] == nil then
        return nil
    end
    local first = ladder[1].unit
    local step = productSafe(first, 100 + percent) and first * (100 + percent) or nil
    local left, took, total, top = wanted, 0, 0, 0
    for _, entry in ipairs(ladder) do
        if left <= 0 then return nil end
        -- A price that cannot be compared exactly counts as past the jump.
        local past = not productSafe(entry.unit, 100)
            or (step == nil and entry.unit > first)
            or (step ~= nil and entry.unit * 100 >= step)
        if past then
            if took < 1 then return nil end
            return { quantity = took, totalCopper = total, marginalUnitCopper = top,
                restQuantity = wanted - took, restUnitCopper = entry.unit }
        end
        local take = math.min(entry.quantity, left)
        took, total, top, left = took + take, total + entry.unit * take, entry.unit, left - take
    end
    return nil
end

function fillStep.beganFor(itemId)
    return itemId ~= nil and fillStep.began[itemId] or nil
end

-- The units at or under `limit`, or nil where all or none of them are. Unlike the step above, this
-- does not count as the line's one split.
function fillStep.upTo(solved, limit)
    local wanted, took, total, top = solved.quantity, 0, 0, 0
    for _, entry in ipairs(solved.ladder) do
        if took >= wanted then return nil end
        if entry.unit > limit then
            if took < 1 then return nil end
            return { quantity = took, totalCopper = total, marginalUnitCopper = top,
                restQuantity = wanted - took, restUnitCopper = entry.unit }
        end
        local take = math.min(entry.quantity, wanted - took)
        took, total, top = took + take, total + entry.unit * take, entry.unit
    end
    return nil
end

function fillStep.note(self, request)
    if request.taskUid ~= nil then fillStep.parts[request.taskUid] = nil end
    local shown = request.shownFill
    if request.lane ~= "local" or type(shown) ~= "table" or shown.limitCopper ~= nil
        or (tonumber(shown.restQuantity) or 0) < 1 then
        return
    end
    local unit = tonumber(shown.cheapestUnitCopper)
    local okLine, line = guarded(self.ShoppingLocalLine, self, request.taskUid)
    local itemId = okLine and type(line) == "table" and tonumber(line.itemId) or nil
    if unit == nil or unit < 1 or itemId == nil then return end
    local before = fillStep.beganFor(itemId)
    if before == nil or unit < before then fillStep.began[itemId] = unit end
    -- A split is remembered only while the closing of the house can end it.
    if fillStep.hearsClose() then fillStep.parts[request.taskUid] = true end
end

function fillStep.bought(row)
    local uid = row.taskUid
    if row.lane ~= "local" or uid == nil or not fillStep.parts[uid] then return end
    fillStep.parts[uid] = nil
    fillStep.cut[uid] = true
end

-- On a frame of its own, because a second AceEvent handler for this event would replace another
-- file's.
function fillStep.hearsClose()
    if fillStep.frame == nil then
        fillStep.frame = false
        local ok, frame = false, nil
        if callable(_G.CreateFrame) then ok, frame = pcall(_G.CreateFrame, "Frame") end
        if ok and type(frame) == "table" and callable(frame.RegisterEvent)
            and callable(frame.SetScript)
            and pcall(frame.SetScript, frame, "OnEvent", function()
                fillStep.cut, fillStep.parts = {}, {}
            end) then
            fillStep.frame = frame
            fillStep.listening = pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_CLOSED")
        end
    end
    return fillStep.listening == true
end

--- What a first press on a line of the player's own list, or on a stackable of Watch's, would buy,
--- from the rows the client already holds; it sends no search. `limitCopper`, the dearest unit that
--- is not dear, stops the fill there. With no such limit and no max price it stops where the price
--- jumps (`fillStep`), but a Watch item with no max price is bounded by `row`'s own price, the
--- listing Watch found. `restQuantity` and `restUnitCopper` are what is left past the stop and the
--- price it starts at. Nil and a refusal where nothing can be bought.
function BBB:AHBuyFill(request)
    if type(request) ~= "table" or not updatedClient(self) then return nil, "client_error" end
    local row = request.row
    if type(row) ~= "table" or row.commodity ~= true then return nil, "client_error" end
    local okLine, line = guarded(self.ShoppingLocalLine, self, request.taskUid)
    local onePress = BBB.AH_BUY_ONE_PRESS ~= false
    local cap = okLine and type(line) == "table" and tonumber(line.capCopper) or nil
    if cap == nil and okLine and type(line) == "table" and line.watch == true then
        cap = rowUnitCopper(row)
    end
    if not okLine or type(line) ~= "table" or (line.watch == true and cap == nil)
        or (cap ~= nil and not onePress) then
        return nil, "cap_missing", { field = "cap", lane = "local" }
    end
    local itemId = tonumber(line.itemId)
    if itemId == nil or tonumber(row.itemId) ~= itemId then
        return nil, "listing_moved", { field = "itemId", was = itemId, now = tonumber(row.itemId) }
    end
    local bound = tonumber(line.remaining)
    local shown = tonumber(request.shownRemaining)
    if shown ~= nil and (bound == nil or shown < bound) then bound = shown end
    if bound == nil or bound < 1 then
        return nil, "nothing_remaining", { remaining = 0, lane = "local" }
    end
    local solved, why, detail = solveCommodityFill(self, itemId, cap or math.huge,
        math.floor(bound), nil)
    if not solved then return nil, why, detail end
    local limit = onePress and tonumber(request.limitCopper) or nil
    local fill = { quantity = solved.quantity, totalCopper = solved.totalCopper,
        marginalUnitCopper = solved.marginalUnitCopper,
        cheapestUnitCopper = solved.cheapestUnitCopper, limitCopper = limit }
    local part = nil
    if limit ~= nil then
        part = fillStep.upTo(solved, limit)
    elseif cap == nil then
        part = fillStep.part(self, solved, request.taskUid)
    end
    if part ~= nil then
        fill.quantity, fill.totalCopper = part.quantity, part.totalCopper
        fill.marginalUnitCopper = part.marginalUnitCopper
        fill.restQuantity, fill.restUnitCopper = part.restQuantity, part.restUnitCopper
    end
    return fill
end

--- The dearest unit price that is not dear beside `held`, or nil without a figure. Under a max
--- price the player typed, the limit is the multiple check 8c asks at.
function BBB:AHBuyDearLimit(held, typed)
    local copper = tonumber(held)
    if copper == nil or copper < 1 or copper ~= math.floor(copper) then return nil end
    local percent = typed and 100 * (tonumber(BBB.AH_BUY_CAP_HELD_MULTIPLIER) or 3)
        or tonumber(BBB.AH_BUY_DEAR_PERCENT) or 125
    if not productSafe(copper, percent) then return nil end
    return math.floor(copper * percent / 100)
end

--- What `wanted` units would cost, from rows already read; it sends nothing and nothing is bought
--- on it. `quantity` is lower than `wanted` where fewer are listed. A legacy stack counts at its
--- whole price.
function BBB:AHBuyCost(request)
    if type(request) ~= "table" or not updatedClient(self) then return nil, "client_error" end
    local wanted = tonumber(request.wanted)
    local cap = tonumber(request.capCopper) or math.huge
    if wanted == nil or wanted < 1 then return nil, "nothing_remaining" end
    if request.commodity == true then
        local solved, why, detail = solveCommodityFill(self, tonumber(request.itemId), cap,
            math.floor(wanted), nil)
        if not solved then return nil, why, detail end
        return { quantity = solved.quantity, totalCopper = solved.totalCopper,
            cheapestUnitCopper = solved.cheapestUnitCopper,
            marginalUnitCopper = solved.marginalUnitCopper }
    end
    local units = {}
    for at, row in ipairs(type(request.rows) == "table" and request.rows or {}) do
        local unit, count, stack = rowUnitCopper(row), tonumber(row.count), nil
        if unit == nil and count ~= nil and count >= 1 then
            stack = tonumber(row.buyoutCopper)
            unit = stack and math.ceil(stack / count)
        end
        if unit ~= nil and count ~= nil and count >= 1 and unit <= cap then
            units[#units + 1] = { unit = unit, count = count, stack = stack, at = at }
        end
    end
    table.sort(units, function(a, b)
        if a.unit ~= b.unit then return a.unit < b.unit end
        return a.at < b.at
    end)
    local left, total, top = math.floor(wanted), 0, nil
    for _, entry in ipairs(units) do
        if left < 1 then break end
        local take = math.min(entry.count, left)
        if not productSafe(entry.unit, take) then return nil, "client_error" end
        total, top, left = total + (entry.stack or entry.unit * take), entry.unit, left - take
    end
    if top == nil then return nil, "over_cap_only" end
    return { quantity = math.floor(wanted) - left, totalCopper = total,
        cheapestUnitCopper = units[1].unit, marginalUnitCopper = top }
end

-- What a line with no max price is bound by: unit price, total and quantity, or nil and a refusal.
-- A standing purchase keeps the bounds it began with; a stackable takes the ones the press showed.
-- A click that showed none buys nothing; only a read (`readOnly`) may work them out from the rows
-- now.
local function anyPriceOffer(self, request, uid)
    local offer, ceiling = standingOffer(uid)
    if offer ~= nil then return offer, ceiling end
    local row = request.row
    if type(row) ~= "table" then return nil end
    if row.commodity ~= true then return rowUnitCopper(row) end
    local shown = request.shownFill
    if type(shown) ~= "table" then
        local fill, why, detail = self:AHBuyFill(request)
        if not fill then return nil, nil, nil, why, detail end
        if request.readOnly ~= true then
            return nil, nil, nil, "listing_moved", { field = "total", now = fill.totalCopper }
        end
        shown = fill
    end
    local unit = tonumber(shown.marginalUnitCopper)
    local total, count = tonumber(shown.totalCopper), tonumber(shown.quantity)
    if not unit or not total or not count or unit < 1 or total < 1 or count < 1
        or unit ~= math.floor(unit) or total ~= math.floor(total) or count ~= math.floor(count) then
        return nil
    end
    return unit, total, count
end

-- Which of the addon's tabs the purchase was pressed in, for the Ledger's profit figures. Nil on
-- the Classic editions, which keep no such record.
local function pressOf(self, inputs)
    if not updatedClient(self) then return nil end
    if inputs.lane ~= "local" then return "shopping" end
    if inputs.deal ~= nil then return inputs.deal.phrase and "watch" or "watch_deals" end
    local line = inputs.line
    if type(line) ~= "table" then return "shopping" end
    if line.watch == true then return "watch" end
    if line.origin == "deals" then return "market_deals" end
    return "shopping"
end

localInputs = function(self, request, uid)
    -- L1. A line of the player's own list, else one of Watch's Deals mode.
    local line, deal = nil, nil
    if callable(self.ShoppingLocalLine) then
        local okLine, found = guarded(self.ShoppingLocalLine, self, uid)
        if okLine and type(found) == "table" then line = found end
    end
    if not line and callable(self.WatchDealLine) then
        local okDeal, found = guarded(self.WatchDealLine, self, uid)
        if okDeal and type(found) == "table" and type(found.deal) == "table" then
            line, deal = found, found.deal
        end
    end
    if not line then
        return nil, "list_changed", { field = "removed", lane = "local" }
    end
    local shown = tonumber(request.taskRevision)
    if shown ~= nil and shown ~= tonumber(line.rev) then
        -- Names what changed, the max price first, since that is what bounds the purchase.
        local wasCap, wasQty = tonumber(request.lineCap), tonumber(request.lineQty)
        if request.lineCap ~= nil and wasCap ~= line.capCopper then
            return nil, "list_changed",
                { field = "cap", was = wasCap, now = line.capCopper, lane = "local" }
        end
        if wasQty ~= nil and wasQty ~= line.qty then
            return nil, "list_changed",
                { field = "qty", was = wasQty, now = line.qty, lane = "local" }
        end
        return nil, "list_changed",
            { field = "revision", was = shown, now = line.rev, lane = "local" }
    end

    -- L3. A standing purchase keeps the bound its first press had, because the rows under it move.
    local offerCopper, ceiling, fillQuantity = nil, nil, nil
    if tonumber(line.capCopper) == nil then
        local why, detail = nil, nil
        if line.watch == true then
            offerCopper = standingOffer(uid)
            if offerCopper == nil and type(request.row) == "table" then
                offerCopper = rowUnitCopper(request.row)
            end
        elseif updatedClient(self) then
            offerCopper, ceiling, fillQuantity, why, detail = anyPriceOffer(self, request, uid)
        end
        if offerCopper == nil then
            if why ~= nil then return nil, why, detail end
            return nil, "cap_missing", { field = "cap", lane = "local" }
        end
    end
    if (tonumber(line.remaining) or 0) <= 0 then
        return nil, "nothing_remaining", { remaining = 0, lane = "local" }
    end
    -- A line with a max price, and Watch's stackable without one, is held to the fill its press
    -- showed, its quantity and its total, until the client holds the purchase, whose own quote ladder
    -- judges it from there.
    local shownTotal = nil
    local shownFill = request.shownFill
    if (offerCopper == nil or line.watch == true) and type(shownFill) == "table"
        and type(request.row) == "table" and request.row.commodity == true
        and BBB.AH_BUY_ONE_PRESS ~= false and updatedClient(self)
        and standingFrozenQuantity(uid) == nil then
        fillQuantity, shownTotal = tonumber(shownFill.quantity), tonumber(shownFill.totalCopper)
        if fillQuantity == nil or shownTotal == nil then
            return nil, "client_error", { field = "fill", lane = "local" }
        end
    end

    -- D1. A deal is checked again inside the click: never a commodity, and what a vendor pays, less
    -- the price, must still clear the minimum profit. A figure that cannot be read refuses.
    if deal ~= nil then
        if BBB.AHW_ENABLED == false or BBB.AHW_DEALS_ENABLED == false then
            return nil, "adapter_disabled", { field = "deals", lane = "local" }
        end
        local row = request.row
        if row.commodity == true then
            return nil, "item_key_ambiguous", { field = "commodity", lane = "local" }
        end
        -- What a phrase of Watch's list found is bounded by the listing's own price alone.
        if deal.phrase == nil then
            local bound = offerCopper or tonumber(line.capCopper)
            local okFigure, figure = false, nil
            if callable(self.WatchDealVendorUnit) then
                okFigure, figure = pcall(self.WatchDealVendorUnit, self, line.itemId,
                    row.itemLink, deal.bonus)
            end
            figure = okFigure and BBB.PlainValue(figure) or nil
            local okLeast, least = guarded(self.WatchDealsMinProfit, self)
            least = okLeast and BBB.PlainValue(least) or nil
            local exact = tonumber(BBB.MAX_EXACT_PRODUCT) or 2 ^ 53
            if type(figure) ~= "number" or figure ~= math.floor(figure) or figure < 0
                or figure > exact or type(least) ~= "number" or least ~= math.floor(least)
                or least < 1 or least > exact or type(bound) ~= "number" then
                return nil, "deal_unpriced", { field = "figure", lane = "local" }
            end
            if bound + least > figure then
                local atHit = tonumber(deal.figure)
                return nil, "deal_short", { field = "profit", was = atHit and atHit - bound or nil,
                    now = figure - bound, least = least, lane = "local" }
            end
        end
        -- A bid sent while the house is still busy with another message is lost.
        if request.committing == true then
            local okGate, open = guarded(self.AHBuyGateOpen, self)
            if okGate and open == false then
                return nil, "throttle_not_ready", { field = "gate", lane = "local" }
            end
        end
    end

    -- L2.
    if not callable(self.LocalActionTask) then return nil, "adapter_unsupported" end
    local action, blocked, family =
        self:LocalActionTask("buy", localBuyBlock(self, line, line.listName, offerCopper, ceiling))
    if not action then
        return nil, CHOKE_REFUSALS[blocked] or "client_error",
            { blocked = blocked, lane = "local" }
    end
    if family ~= "buy" then return nil, "client_error", { blocked = "wrong_family" } end
    if offerCopper ~= nil then action.maxUnitCopper.copper = offerCopper end
    if ceiling ~= nil then action.maxTotalCopper.copper = ceiling end

    return {
        lane = "local",
        line = line,
        action = action,
        family = family,
        taskRevision = line.rev,
        remaining = line.remaining,
        requestedQty = line.qty,
        version = line.retailKey and { retailKey = line.retailKey } or versionFor(self, line.itemId, line.suffix),
        offerCopper = offerCopper,
        deal = deal,
        ceiling = ceiling,
        fillQuantity = fillQuantity,
        shownTotal = shownTotal,
        fillBegan = ceiling ~= nil and fillStep.beganFor(tonumber(line.itemId)) or nil,
    }
end

-- ── Checks 4a-10, one body for both lanes ───────────────────────────────────
sharedChecks = function(self, request, uid, row, inputs)
    local action, family = inputs.action, inputs.family
    local isPlan = inputs.lane == "plan"

    -- Every lane pays the full buyout, so a task that asks for a bid is refused instead of
    -- overpaid.
    if action.mode ~= nil and action.mode ~= "buyout" then
        return nil, "adapter_unsupported", { field = "mode", was = action.mode }
    end

    -- Check 4a. Only a local line naming an exact Retail version can buy a cage or Retail gear.
    local taskItemId, taskSuffix = parseItemKey(action.itemKey)
    if taskItemId == nil then
        return nil, "client_error", { field = "itemKey", now = action.itemKey }
    end
    local variants = BBB.AH_SEARCH_VARIANT_ITEM_IDS
    local retailKey = inputs.version and inputs.version.retailKey
    if (taskSuffix ~= nil and taskSuffix ~= 0)
        or (not retailKey and ((type(variants) == "table" and variants[taskItemId])
            or (callable(self.RetailRequiresVariant) and self.RetailRequiresVariant(taskItemId) == true))) then
        return nil, "item_key_ambiguous", { field = "itemKey", was = action.itemKey }
    end
    -- A client without this function cannot vouch for a variant, so a task that names one is
    -- refused there.
    if action.variant ~= nil then
        local okVariant, named = guarded(self.AHSearchVariantNamed, self, action.variant)
        if not okVariant or named ~= false then
            return nil, "item_key_ambiguous", { field = "variant", was = action.itemKey }
        end
    end
    if tonumber(row.itemId) ~= taskItemId then
        return nil, "listing_moved",
            { field = "itemId", was = taskItemId, now = tonumber(row.itemId) }
    end

    -- A read-only check must not mark the message gate as waited on.
    local okReady, ready, readyReason = pcall(self.AHReady, self, "buy",
        request.readOnly == true)
    if okReady and ready ~= true and readyReason ~= "throttled" then
        return nil, READY_REFUSALS[readyReason] or "unsupported_client",
            { blocked = readyReason }
    end

    local generation = "unknown"
    local okGen, verdict = guarded(self.WorkflowActionGeneration, self)
    if okGen and type(verdict) == "string" then generation = verdict end
    if generation ~= "legacy" and generation ~= "modern" then
        return nil, "wrong_generation"
    end

    -- Check 4v. A line for one version buys only on the modern house, and only a row found by that
    -- version's own search. Such a row never serves a line that names no version.
    local version = inputs.version
    if version ~= nil then
        if generation ~= "modern" or row.commodity == true or action.commodity == true then
            return nil, "item_key_ambiguous", { field = "version" }
        end
        if retailKey then
            local shop = self.RetailShopping
            if not shop or row.houseSuffix ~= nil or not shop.current(row, uid, taskItemId, retailKey)
                or request.taskRevision ~= inputs.taskRevision or not okReady or ready ~= true then
                return nil, "listing_moved", { field = "version", unread = true }
            end
            version.key = shop.key(taskItemId, retailKey)
            if not shop.matches(row.itemKey, version.key) or not shop.listable(version.key) then
                return nil, "item_key_ambiguous", { field = "version" }
            end
        else
            if row.retailKey ~= nil or tonumber(row.houseSuffix) ~= version.suffix then
                return nil, "listing_moved", { field = "version", unread = false }
            end
            local okKey, key = guarded(self.AHSearchVersionKey, self, taskItemId, version.suffix)
            version = { suffix = version.suffix, key = okKey and key or nil }
        end
    elseif row.houseSuffix ~= nil or row.retailKey ~= nil or row.retailRead ~= nil then
        return nil, "listing_moved", { field = "version", unread = false }
    end

    -- Check 4c. With the receipt queue full, the purchase could not be recorded, so it is refused.
    -- Only a task writes receipts, and only while task sync is allowed.
    local okSync, syncAllowed = guarded(self.TaskSyncAllowed, self)
    local writesReceipts = isPlan and not (okSync and syncAllowed == false)
    if writesReceipts and callable(self.WorkflowReceiptCapacity) then
        local okRoom, capacity = guarded(self.WorkflowReceiptCapacity, self)
        if okRoom and type(capacity) == "table" and capacity.full == true then
            return nil, "receipt_queue_full",
                { rows = capacity.rows, cap = capacity.cap }
        end
    end
    -- Check 4d. Room must be left to keep this purchase should it end unconfirmed; attempts that
    -- may have bought are never dropped to make some.
    local waiting, room = pendingFull(self)
    if waiting then
        return nil, "receipt_queue_full", { field = "pending", rows = waiting, cap = room }
    end

    -- Commodity or single auction: the row, the task and the client must agree. They are two
    -- different calls, so a contradiction is refused, never guessed.
    local commodity = false
    if generation == "modern" then
        commodity = row.commodity == true
        if action.commodity ~= nil and (action.commodity == true) ~= commodity then
            return nil, "unsupported_client",
                { field = "commodity", was = action.commodity, now = commodity }
        end
        local live
        if version == nil then
            live = clientCommodityVerdict(row.itemId)
        elseif retailKey then
            live = false
        elseif version.key ~= nil then
            live = clientCommodityVerdict(row.itemId, version.key)
        end
        if live ~= nil and live ~= commodity then
            return nil, "unsupported_client",
                { field = "commodity", was = commodity, now = live }
        end
    end

    -- Check 4b, legacy house only: there an index means a place on the loaded page. Otherwise the
    -- tab offers to load the right page, and the player presses again.
    local rowPage = tonumber(row.page)
    if generation == "legacy" then
        if rowPage == nil then
            return nil, "wrong_page", { page = 0, loaded = loadedPage }
        end
        -- Without the hook every row would pass, and two identical stacks match in every field of
        -- check 6.
        if not pageTracked then
            return nil, "wrong_page", { page = rowPage, loaded = nil, tracked = false }
        end
        -- The hook has seen no query yet, for example after a /reload at an open house, so the page
        -- is unknown.
        if loadedPage == nil then
            return nil, "wrong_page", { page = rowPage, loaded = nil, tracked = true }
        end
        if loadedPage ~= rowPage then
            return nil, "wrong_page", { page = rowPage, loaded = loadedPage }
        end
    end

    -- Once a commodity purchase stands, the shown row no longer matters: the server quoted a fill
    -- across all listings, and the rows under it move. The solve and the quote checks in
    -- `BBB:AHBuyConfirm` judge it from here.
    local fresh, count, total
    if commodity and standingFrozenQuantity(uid) ~= nil then
        fresh = { itemId = taskItemId }
    else
        -- Check 5. Read the shown row again, and no other.
        local reader = BBB.AH_BUY_READERS[generation]
        if not callable(reader) then return nil, "unsupported_client" end
        local okRead
        okRead, fresh = pcall(reader, self, row.indexOnPage, row, version)
        if not okRead or type(fresh) ~= "table" then return nil, "listing_moved" end

        -- Check 6. On a mismatch stop and show the difference. Never look for one that only looks the
        -- same: after a round trip an index may point at anything.
        for _, field in ipairs(IDENTITY_FIELDS) do
            local was, now = row[field], fresh[field]
            if was ~= nil and was ~= now then
                return nil, "listing_moved", { field = field, was = was, now = now }
            end
        end

        -- Check 6v. The listing must prove by its own key and link that it is the line's version,
        -- whatever the shown row says.
        if version ~= nil then
            local okProof, proven, unread = pcall(self.AHSearchVersionProven, self, fresh,
                fresh.keySent, taskItemId, version.suffix, retailKey)
            if not okProof or proven ~= true or (retailKey and (fresh.itemLink ~= row.itemLink
                or fresh.perAuctionCopper ~= row.perAuctionCopper)) then
                return nil, "listing_moved", { field = "version", unread = unread == true }
            end
        elseif generation == "modern" and not commodity and callable(self.ItemSuffixOfBonus)
            and type(fresh.itemLink) == "string" then
            -- Check 6w. A line that names no version never pays for a listing whose link names one.
            local versionOf = BBB.Containers and BBB.Containers.LinkVersionOf
            local okLink, _, bonus, why = pcall(versionOf, fresh.itemLink)
            if not okLink or (tonumber(bonus) or 0) > 0 or why == "many" then
                return nil, "item_key_ambiguous", { field = "variant", was = action.itemKey }
            end
        end

        -- Check 6c. The same for the legacy house, where only the link tells the versions of one id
        -- apart.
        if fresh.versioned == true then
            return nil, "item_key_ambiguous", { field = "variant", was = action.itemKey }
        end

        local names = ownNames(self)
        if fresh.own == true or row.own == true or isOwnSeller(names, fresh.seller) then
            return nil, "own_auction_only", { field = "seller", now = fresh.seller }
        end

        count = tonumber(fresh.count) or 0
        total = tonumber(fresh.buyoutCopper) or 0
        if count <= 0 or total <= 0 then return nil, "listing_moved" end
        -- A modern row of N is N auctions; one press buys one of them, at its own price.
        if generation == "modern" and not commodity then
            count, total = 1, tonumber(fresh.perAuctionCopper)
            if total == nil or total <= 0 then return nil, "listing_moved" end
        end
    end

    local remaining = inputs.remaining
    -- The tab may show less than the task still wants ("Subtract what I already have"). That bounds
    -- this purchase and never counts as progress.
    local bound = remaining
    local shown = request.shownRemaining
    if shown ~= nil and not wholeCount(shown) then
        return nil, "client_error", { field = "shownRemaining" }
    end
    if shown ~= nil and (bound == nil or shown < bound) then
        if shown < 1 then return nil, "nothing_remaining", { remaining = 0, field = "shown" } end
        bound = shown
    end

    -- Check 7 for a commodity. It needs the max price first, because the quantity is solved from
    -- the units at or under it.
    local fill = nil
    if commodity then
        local capForFill, capReason, capDetail = readCapCopper(action)
        if not capForFill then return nil, capReason, capDetail end
        local frozen = standingFrozenQuantity(uid)
        local solved, solveReason, solveDetail =
            solveCommodityFill(self, fresh.itemId, capForFill, bound, frozen)
        if not solved then return nil, solveReason, solveDetail end
        -- The player's own quantity may only lower the fill, and only before
        -- `StartCommoditiesPurchase` has a quote for one.
        local asked = inputs.fillQuantity or tonumber(request.quantity)
        if frozen == nil and asked ~= nil then
            if asked < 1 or asked ~= math.floor(asked) then
                return nil, "client_error", { field = "quantity", now = asked }
            end
            if asked > solved.quantity then
                return nil, "cap_exceeded",
                    { field = "quantity", was = solved.quantity, now = asked }
            end
            if asked < solved.quantity then
                local narrowed, narrowReason, narrowDetail =
                    solveCommodityFill(self, fresh.itemId, capForFill, bound, asked)
                if not narrowed then return nil, narrowReason, narrowDetail end
                solved = narrowed
            end
        end
        if frozen == nil and inputs.shownTotal ~= nil and solved.totalCopper > inputs.shownTotal then
            return nil, "listing_moved", { field = "total", was = inputs.shownTotal,
                now = solved.totalCopper }
        end
        fill = solved
        count = solved.quantity
        total = solved.totalCopper
    end

    -- A fill can be made smaller, so too many units means that the quantity changed, not an
    -- over-delivery to accept.
    if commodity and bound ~= nil and count > bound then
        return nil, "quantity_changed", { was = count, now = bound }
    end

    -- Check 7. A legacy stack cannot be split, so one larger than what is wanted is asked about,
    -- not refused.
    local overDelivery = false
    if bound ~= nil and count > bound then
        overDelivery = true
        if request.overDeliveryAck ~= true then
            return nil, "over_delivery_unconfirmed",
                { count = count, remaining = bound }
        end
    end

    -- Check 8. Totals are compared, never unit prices: a rounded division could let a dearer row
    -- through.
    local capCopper, capReason, capDetail, cap = readCapCopper(action)
    if not capCopper then return nil, capReason, capDetail end
    if not productSafe(capCopper, count) then return nil, "client_error" end
    local allowed = capCopper * count
    if total > allowed then
        return nil, "cap_exceeded", { field = "total", was = allowed, now = total }
    end
    -- The limit on the whole purchase. Check 8b holds the server's quote to it as well, because
    -- `total` here is only our estimate for a commodity.
    local maxTotal = action.maxTotalCopper
    local ceiling = type(maxTotal) == "table" and tonumber(maxTotal.copper) or nil
    -- A limit without a number is one the website could not work out, never "no limit".
    if maxTotal ~= nil and ceiling == nil then
        return nil, "client_error",
            { field = "cap", blocked = type(maxTotal) == "table" and maxTotal.reason or nil }
    end
    if ceiling ~= nil and total > ceiling then
        return nil, "cap_exceeded", { field = "maxTotal", was = ceiling, now = total }
    end

    -- Check 8a, tasks only. A max price past `capMaxAgeSeconds` needs a second press; past the hard
    -- multiple no press buys on it. The player's own max price has no age.
    local maxAge = isPlan and tonumber(action.capMaxAgeSeconds) or nil
    local asOf = legendAsOf(action, cap.source)
    if maxAge and asOf then
        local okNow, now = guarded(self.ServerNow, self)
        if okNow and type(now) == "number" and now > 0 then
            local age = now - asOf
            local hard = maxAge * math.max(1,
                tonumber(BBB.AH_BUY_CAP_STALE_HARD_MULTIPLIER) or 2)
            if age > hard then
                return nil, "cap_stale",
                    { ageSeconds = age, maxAgeSeconds = maxAge, hard = true }
            end
            if age > maxAge and request.capStaleAck ~= true then
                return nil, "cap_stale",
                    { ageSeconds = age, maxAgeSeconds = maxAge, hard = false }
            end
        end
    end

    -- Check 8c. A max price the player did not type is compared with the figure held for the item,
    -- never one from another player's scan. Past the multiple the press asks, and a yes counts only
    -- for that figure and that max price. With nothing held it asks too, except on a line with no
    -- max price: that price is on screen, and nobody chose a limit to doubt.
    local line = inputs.line
    local offered = inputs.offerCopper ~= nil
    -- One auction under a max price the player typed is compared the same way, by its own price, on
    -- Retail and WoW Forever; with nothing held it asks nothing. A stackable that dear takes a
    -- second press of its own instead (UI/Shopping.lua).
    local piece = nil
    if not isPlan and not offered and not commodity and updatedClient(self) and type(line) == "table"
        and not HELD_CAP_BASES[line.capBasis] then
        piece = math.floor(total / count)
    end
    -- A deal is held to what a vendor pays (D1) instead.
    if (inputs.deal == nil or inputs.deal.phrase ~= nil) and (isPlan or offered or piece ~= nil
        or (type(line) == "table" and HELD_CAP_BASES[line.capBasis])) then
        local held = type(request.held) == "table" and request.held or nil
        local heldCopper = held and tonumber(held.copper) or nil
        if heldCopper and (heldCopper < 1 or heldCopper ~= math.floor(heldCopper)) then
            held, heldCopper = nil, nil
        end
        local multiple = math.max(1, math.floor(tonumber(BBB.AH_BUY_CAP_HELD_MULTIPLIER) or 3))
        -- A yes given to one of the two questions below never answers the other.
        local given = type(request.capOverHeldAck) == "table" and request.capOverHeldAck or nil
        local judged = piece or capCopper
        if heldCopper and productSafe(heldCopper, multiple) and judged > heldCopper * multiple
            and not (given and given.kind ~= "spread" and given.held == heldCopper
                and given.cap == judged) then
            return nil, "cap_over_held", {
                capCopper = judged, heldCopper = heldCopper, multiple = multiple,
                basis = held.basis, source = held.source, asOf = held.asOf,
                fromScan = held.fromScan, fetchedAt = held.fetchedAt,
                offer = offered or piece ~= nil or nil, fill = inputs.ceiling ~= nil or nil,
            }
        end
        -- With no figure held, a fill's dearest unit is compared with its cheapest, or with the
        -- price its cheap part began at.
        if offered and heldCopper == nil and fill ~= nil and inputs.ceiling ~= nil
            and standingFrozenQuantity(uid) == nil then
            local cheapest = tonumber(fill.cheapestUnitCopper)
            local began = tonumber(inputs.fillBegan)
            local fromBegan = began ~= nil and (cheapest == nil or began < cheapest)
            if fromBegan then cheapest = began end
            if cheapest ~= nil and productSafe(cheapest, multiple)
                and capCopper > cheapest * multiple
                and not (given and given.kind ~= "held" and given.held == cheapest
                    and given.cap == capCopper) then
                return nil, "cap_over_held", { capCopper = capCopper, heldCopper = cheapest,
                    multiple = multiple, offer = true, fill = true, spread = true,
                    began = fromBegan or nil }
            end
        end
        -- `held` is false where the surface looked and nothing prices the item, nil where it did
        -- not look.
        if not offered and piece == nil and heldCopper == nil and request.held ~= nil
            and request.capUnheldAck ~= capCopper then
            return nil, "cap_over_held", { capCopper = capCopper, unheld = true }
        end
    end

    -- Check 9. A purse that cannot be read counts as too small.
    local okMoney, money = guarded(_G.GetMoney)
    if not okMoney or type(money) ~= "number" or money < total then
        return nil, "insufficient_funds",
            { field = "money", was = total, now = okMoney and money or nil }
    end

    -- Check 10. Only for single auctions, where we pass the amount; a commodity's total is the
    -- server's.
    local grain = math.max(1, math.floor(tonumber(BBB.COPPER_PER_SILVER) or 100))
    if generation == "modern" and not commodity and not supportsCopperValues()
        and (total % grain) ~= 0 then
        return nil, "copper_precision_unsupported", { field = "total", now = total }
    end

    return {
        lane = inputs.lane,
        taskUid = uid,
        taskRevision = inputs.taskRevision,
        planSequence = inputs.planSequence,
        deviceRef = inputs.deviceRef,
        requestedQty = inputs.requestedQty,
        -- Carried so the second click on a commodity checks against what the first one showed.
        lineQty = request.lineQty,
        lineCap = request.lineCap,
        held = request.held,
        capOverHeldAck = request.capOverHeldAck,
        capUnheldAck = request.capUnheldAck,
        shownRemaining = shown,
        generation = generation,
        family = family,
        press = pressOf(self, inputs),
        itemId = fresh.itemId,
        -- The invoice names the item, so without a name it could never be matched. Modern rows
        -- carry none.
        itemName = fresh.name or row.name or clientItemName(self, fresh.itemId),
        -- A version's invoice may carry only the item's base name.
        baseName = inputs.version ~= nil and clientItemName(self, fresh.itemId) or nil,
        page = rowPage,
        indexOnPage = tonumber(row.indexOnPage),
        auctionId = tonumber(row.auctionId),
        -- For the second click on a commodity, which runs the same checks on the same row.
        row = row,
        count = count,
        totalCopper = total,
        unitCopper = math.ceil(total / count),
        capCopper = capCopper,
        -- Set where the bound is the price on screen, not a max price of the player's.
        offerCopper = inputs.offerCopper,
        maxTotalCopper = ceiling,
        remaining = remaining,
        overDelivery = overDelivery,
        mode = action.mode,
        -- For a commodity `totalCopper` is our estimate, which the player agrees to at the first
        -- click. The second pays the server's quote, and a higher one stops and shows both first.
        commodity = commodity,
        quantity = commodity and count or nil,
        marginalUnitCopper = fill and fill.marginalUnitCopper or nil,
        cheapestUnitCopper = fill and fill.cheapestUnitCopper or nil,
        -- Whether the game's quote may complete this press. A dear unit always waits for a press of
        -- its own, whatever the tab asked.
        onePress = (request.onePress == true and commodity and inputs.lane == "local"
            and BBB.AH_BUY_ONE_PRESS ~= false and updatedClient(self)
            and tonumber(request.limitCopper) ~= nil and fill ~= nil
            and fill.marginalUnitCopper <= tonumber(request.limitCopper)) or nil,
        limitCopper = tonumber(request.limitCopper),
        armGeneration = request.armGeneration or generation,
    }
end

-- ── The observation window ──────────────────────────────────────────────────

local attempt = nil          -- the outstanding attempt, or nil
local lastOutcome = nil      -- what the last closed window concluded
local lastPurchaseEnd = nil
local observeFrame = nil
local observeArmed = nil     -- the events this frame currently holds, or nil
local buyCalls = 0           -- money calls issued, across all three lanes
-- The client may report a refused call a frame or more later, after the arm token is gone (Retail
-- and WoW Forever). `foreign` counts refusals of other addons.
local refusalWatch = { events = { "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }, foreign = 0 }

-- Every way the game may name the call in a refusal. UI/Shopping.lua's button uses the same list.
BBB.AH_BUY_ITEM_CALLS = { "C_AuctionHouse.PlaceBid", "PlaceBid", "C_AuctionHouse.PlaceBid()",
    "PlaceBid()" }
local startCalls = 0
-- Part of every attempt key: the server clock counts whole seconds, so two attempts within one
-- would share a key.
local attemptSeq = 0

local settleAttempt
local rememberBooked

-- Only one attempt is watched at a time. A second call inside the window would replace the first,
-- which would then never be recorded.
local function attemptOutstanding()
    return attempt ~= nil and not attempt.done
end

-- `BID_ADDED` is no confirmation: it says that the bid arrived, not that it won.
local MONEY_EVENT = "PLAYER_MONEY"
local ITEM_CONFIRM_EVENTS = { "AUCTION_HOUSE_PURCHASE_COMPLETED" }
-- `ITEM_PURCHASED` names the item, not the listing, so it counts only beside a payment of exactly
-- this listing's price.
local ITEM_WATCH_EVENTS = { "BID_ADDED", "ITEM_PURCHASED" }
-- Carries an error code and no auction, so another action may have raised it. It is noted and
-- weighed when the window closes, never acted on at once.
local ITEM_ERROR_EVENTS = { "AUCTION_HOUSE_SHOW_ERROR" }
local COMMODITY_CONFIRM_EVENTS = { "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASED" }
local COMMODITY_FAIL_EVENTS = { "COMMODITY_PURCHASE_FAILED" }

-- Which id each event's first argument is. Mixed up, one lane would drop every signal and the other
-- take everyone's. A commodity's success and failure events carry nothing.
local SIGNAL_IDENTITY = {
    ITEM_PURCHASED = "itemId",
    COMMODITY_PURCHASED = "itemId",
    AUCTION_HOUSE_PURCHASE_COMPLETED = "auctionId",
    BID_ADDED = "auctionId",
}

-- True for this attempt's own id, false for another, nil where the event cannot tell. Once another
-- commodity purchase took over inside the window, the item alone no longer proves ours, so the
-- quantity must match too, and no other start may have named the same pair.
local function signalIsOurs(row, event, first, second)
    local field = SIGNAL_IDENTITY[event]
    if field == nil then return nil end
    local named = tonumber(first)
    local mine = tonumber(row[field])
    if named == nil or mine == nil then return nil end
    if named ~= mine then return false end
    if event == "COMMODITY_PURCHASED" and (row.superseded or row.foreignPurchase) then
        local count = tonumber(second)
        if count == nil then return nil end
        if count ~= tonumber(row.count) then return false end
        for _, start in ipairs(row.foreignStarts or {}) do
            if start.itemId == named and start.quantity == count then return nil end
        end
    end
    return true
end

-- A payment of exactly the price, with no error and nothing in the window naming another purchase.
local function itemPurchasePaid(row)
    if not row.itemNamed or row.erroredBy ~= nil or (row.foreignSignals or 0) > 0 then
        return false
    end
    for _, delta in ipairs(row.deltas) do
        if delta == row.totalCopper then return true end
    end
    return false
end

local function moneyMoved(row)
    for _, delta in ipairs(row.deltas) do
        if delta ~= 0 then return true end
    end
    return false
end

-- Nil without a frame clock; then no refusal is taken as this attempt's.
function refusalWatch.deadline()
    local ok, now = guarded(_G.GetTime)
    if not ok or type(now) ~= "number" then return nil end
    return now + math.max(0, tonumber(BBB.AH_BUY_REFUSAL_SECONDS) or 1)
end

-- Shortened as the refusal record stores it, or the two would never compare equal.
function refusalWatch.cut(name)
    local ok, held = guarded(BBB.ProtectionActionToken, BBB, name)
    if ok and type(held) == "string" then return held end
    return name
end

function refusalWatch.named(action)
    if type(action) ~= "string" then return false end
    local said = refusalWatch.cut(action)
    for _, name in ipairs(BBB.AH_BUY_ITEM_CALLS) do
        if refusalWatch.cut(name) == said then return true end
    end
    return false
end

-- A refusal is believed only while nothing says that the purchase happened.
function refusalWatch.bought(row)
    return row.confirmedBy ~= nil or row.namedOurs == true or moneyMoved(row)
end

-- Answers whether the attempt was closed as refused.
function refusalWatch.take(row, word)
    if refusalWatch.bought(row) then return false end
    row.refusedLate = word
    settleAttempt(BBB)
    return true
end

-- Closes the attempt as refused only when the game names this addon and the item call, within
-- `AH_BUY_REFUSAL_SECONDS`. Another addon's refusal is only counted.
function refusalWatch.heard(event, addonName, action)
    local row = attempt
    if row == nil or row.done or row.refusalUntil == nil or type(addonName) ~= "string" then return end
    if addonName ~= ADDON_NAME then
        refusalWatch.foreign = refusalWatch.foreign + 1
        return
    end
    if not refusalWatch.named(action) then return end
    local ok, now = guarded(_G.GetTime)
    if not ok or type(now) ~= "number" or now > row.refusalUntil then return end
    refusalWatch.take(row, event == "ADDON_ACTION_FORBIDDEN" and "action_forbidden"
        or "action_blocked")
end

local function disarmObserver()
    if not observeArmed or not observeFrame then return end
    if callable(observeFrame.UnregisterEvent) then
        for event in pairs(observeArmed) do
            pcall(observeFrame.UnregisterEvent, observeFrame, event)
        end
    end
    observeArmed = nil
end

-- On a private frame, because AceEvent keeps one handler per event and ours would replace
-- Gold.lua's `PLAYER_MONEY`. The legacy house has no event to settle on and waits out the window.
local function armObserver(self, events)
    if not observeFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, event, first, second)
            pcall(function()
                if not attempt or attempt.done then return end
                if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
                    return refusalWatch.heard(event, first, second)
                end
                if event == MONEY_EVENT then
                    local okMoney, money = guarded(_G.GetMoney)
                    if not okMoney or type(money) ~= "number" then return end
                    local delta = attempt.money - money
                    attempt.money = money
                    attempt.deltas[#attempt.deltas + 1] = delta
                    if itemPurchasePaid(attempt) then
                        attempt.confirmedBy = "ITEM_PURCHASED"
                        settleAttempt(BBB)
                    end
                    return
                end
                -- Another purchase's event; counting it would confirm one that never happened. For
                -- a commodity it also means the client's one purchase was theirs.
                local ours = signalIsOurs(attempt, event, first, second)
                if ours == false then
                    attempt.foreignSignals = (attempt.foreignSignals or 0) + 1
                    if attempt.commodity then attempt.foreignPurchase = true end
                    return
                end
                -- Once the client's purchase changed hands, an event that names nothing may be the
                -- other one's.
                if ours == nil and (attempt.superseded or attempt.foreignPurchase) then
                    attempt.foreignSignals = (attempt.foreignSignals or 0) + 1
                    return
                end
                attempt.signals[#attempt.signals + 1] = event
                if ours then
                    attempt.namedOurs = true
                    if event == "ITEM_PURCHASED" then attempt.itemNamed = true end
                end
                if attempt.confirmEvents[event] then
                    attempt.confirmedBy = event
                    settleAttempt(BBB)
                elseif attempt.failEvents[event] then
                    attempt.failedBy = event
                    settleAttempt(BBB)
                elseif attempt.errorEvents[event] and attempt.erroredBy == nil then
                    attempt.erroredBy = event
                    attempt.clientError = tonumber(first)
                elseif itemPurchasePaid(attempt) then
                    attempt.confirmedBy = event
                    settleAttempt(BBB)
                end
            end)
        end)
        observeFrame = frame
    end
    if not callable(observeFrame.RegisterEvent) then return end
    disarmObserver()
    local armed = {}
    -- `RegisterEvent` raises on an event the client does not have, so each has its own `pcall`; the
    -- window still closes without it.
    for _, event in ipairs(events) do
        if pcall(observeFrame.RegisterEvent, observeFrame, event) then
            armed[event] = true
        end
    end
    observeArmed = armed
end

local function observationPlan(prepared)
    local watch = { MONEY_EVENT }
    local confirm, fail, errors = {}, {}, {}
    local function add(list, target)
        for _, event in ipairs(list) do
            watch[#watch + 1] = event
            if target then target[event] = true end
        end
    end
    if prepared.generation == "modern" then
        if prepared.commodity then
            add(COMMODITY_CONFIRM_EVENTS, confirm)
            add(COMMODITY_FAIL_EVENTS, fail)
        else
            add(ITEM_CONFIRM_EVENTS, confirm)
            add(ITEM_WATCH_EVENTS, nil)
            add(ITEM_ERROR_EVENTS, errors)
        end
    end
    return watch, confirm, fail, errors
end

local receipt = ActionKit.receipt

-- Keeps an unconfirmed attempt for its invoice. Room is made first from rows too old to match one,
-- then from attempts an error closed, and never from one that may have bought: its row holds the
-- line.
local function rememberPending(self, row)
    local rows = pendingTable(self)
    if not rows then return end
    -- `StoredBound`, because a NaN or an infinity in the setting would let the store grow without
    -- limit.
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.AH_BUY_PENDING_MAX, 200)))
    local window = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_MATCH_WINDOW, 48 * 60 * 60))
    local okNow, now = guarded(self.ServerNow, self)
    now = (okNow and type(now) == "number") and now or tonumber(row.at)
    for _, spent in ipairs({
        function(held)
            local at = tonumber(held.at)
            return now ~= nil and at ~= nil and now - at > window
        end,
        function(held) return held.failedOnError == true end,
    }) do
        local index = 1
        while #rows >= cap and index <= #rows do
            local held = rows[index]
            if type(held) ~= "table" or spent(held) then
                table.remove(rows, index)
            else
                index = index + 1
            end
        end
    end
    rows[#rows + 1] = row
end

-- Adds `count` units to a task and answers its new running total and the one before. A receipt must
-- report the total: the website keeps the highest number it is told, so one purchase's count would
-- understate the task.
local function bookProgress(self, taskUid, revision, count)
    local key = progressKey(taskUid, revision)
    local rows = progressTable(self)
    local before = self:AHBuySessionProgress(taskUid, revision)
    local task = taskRecord(self, taskUid)
    if type(task) == "table" and type(task.progress) == "table" then
        local planned = tonumber(task.progress.qty) or 0
        if planned > before then before = planned end
    end
    local total = before + (tonumber(count) or 0)
    if rows then
        local okNow, now = guarded(self.ServerNow, self)
        rows[key] = { qty = total, at = okNow and now or nil }
        progressTotals.writes = progressTotals.writes + 1
        pruneProgress(self, rows, key)
        progressTotals.writes = progressTotals.writes + 1
    end
    return total, before
end

-- Sends the completion once, on the purchase that took the total past what the task asked for.
local function completeIfReached(self, row, requested, total, before)
    requested = tonumber(requested)
    if requested == nil or total < requested or before >= requested then return end
    receipt(self, "task_completed", {
        planSequence = row.planSequence,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        deviceRef = row.deviceRef,
        accountGeneration = row.accountGeneration,
    })
end

local function ledgerStored(self, details)
    local ok, stored = pcall(self.RecordLedgerObservation, self, "purchase_observed", details)
    return ok and stored == true
end

local function bookConfirmed(self, row)
    -- What was read of the good before is not what the house holds now. The game may confirm by the auction
    -- or the payment alone, which names no item to the pages that keep such a reading.
    if callable(self.AHPostNoteBought) then pcall(self.AHPostNoteBought, self, tonumber(row.itemId)) end
    -- `count` is what the call was made for, never an event's figure or a change in the bags: mail,
    -- loot and stacking move those too.
    if row.lane == "local" then
        -- A line on the player's own list has no task, so it writes no receipt.
        if callable(self.ShoppingLocalRecordBought) then
            pcall(self.ShoppingLocalRecordBought, self, row.taskUid, row.count)
        end
        if callable(self.WatchDealBought) and type(row.taskUid) == "string" then
            pcall(self.WatchDealBought, self, row.taskUid, row.count)
        end
    else
        -- Booked first, because the result reports the new running total.
        local total, before = bookProgress(self, row.taskUid, row.taskRevision, row.count)
        receipt(self, "action_result_observed", {
            planSequence = row.planSequence,
            taskUid = row.taskUid,
            taskRevision = row.taskRevision,
            deviceRef = row.deviceRef,
            payload = { result = "confirmed", progress = { qty = total } },
        })
        completeIfReached(self, row, row.requestedQty, total, before)
    end
    -- The ledger hears of it now, not hours later from the invoice. Where it refuses the row, the
    -- invoice is left to the mail code.
    local total, count = tonumber(row.totalCopper), tonumber(row.count)
    local stored = true
    if callable(self.RecordLedgerObservation) and total and count then
        stored = ledgerStored(self, {
            basis = "client_event",
            itemId = row.itemId,
            itemName = row.itemName,
            qty = count,
            totalCopper = total,
            -- Only where the division is exact.
            unitCopper = (count > 0 and total % count == 0) and (total / count) or nil,
            press = row.press,
        })
    end
    -- A buyer invoice follows every purchase, commodities included. Remember this one, so that
    -- neither this file nor the mail books it again.
    if total and count and stored then
        local realmKey, unnamed = stand.key(self)
        local who = BBB:GetPlayerName()
        local okNow, now = guarded(self.ServerNow, self)
        local held = {
            itemName = row.itemName,
            itemId = row.itemName == nil and row.itemId or nil,
            baseName = row.baseName,
            count = count,
            buyoutCopper = total,
            room = stand.room(row.itemId, count),
            realmFaction = realmKey,
            character = (type(who) == "string" and who ~= "") and who or nil,
            at = (okNow and type(now) == "number") and math.floor(now) or row.at,
        }
        if unnamed then stand.unkeyed[held] = true end
        rememberBooked(self, held, (okNow and type(now) == "number") and math.floor(now) or nil)
    end
end

-- `failedOnError` marks an attempt an error closed: it holds no task, and only its invoice reads
-- it.
local function pendingRow(self, row, failedOnError)
    local isLocal = row.lane == "local"
    local realmKey, unnamed = stand.key(self)
    local who = BBB:GetPlayerName()
    local held = {
        attemptKey = row.attemptKey,
        failedOnError = failedOnError or nil,
        lane = isLocal and "local" or nil,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        -- Stored now, because the invoice comes hours later, when another plan may be loaded and
        -- its tasks would be credited.
        planSequence = row.planSequence,
        deviceRef = row.deviceRef,
        accountGeneration = (not isLocal) and callable(self.WorkflowListGeneration)
            and self:WorkflowListGeneration(row.deviceRef, row.planSequence) or nil,
        requestedQty = (not isLocal) and row.requestedQty or nil,
        itemId = row.itemId,
        itemName = row.itemName,
        baseName = row.baseName,
        count = row.count,
        buyoutCopper = row.totalCopper,
        room = stand.room(row.itemId, row.count),
        press = row.press,
        at = row.at,
        -- Only this character's mailbox at this market may confirm the purchase; the store is
        -- shared by the whole account.
        realmFaction = realmKey,
        character = (type(who) == "string" and who ~= "") and who or nil,
    }
    if unnamed then stand.unkeyed[held] = true end
    return held
end

-- ── The late completion ─────────────────────────────────────────────────────
--
-- `AUCTION_HOUSE_SHOW_ERROR` names no auction, so the error that closed an attempt may belong to
-- another action while our buyout is still on its way. For `AH_BUY_LATE_WATCH_SECONDS` the attempt
-- is booked if its auction is named, or if its item is named beside a payment of exactly its price
-- and nothing else could explain that. After that only the invoice can confirm it.
-- `errored` names, by auction, the attempt an error closed last: an auction sells once, so a new
-- attempt on it takes over whatever the client still says of it.
local late = { rows = {}, frame = nil, armed = false, errored = {} }
local LATE_EVENTS = { MONEY_EVENT, "ITEM_PURCHASED", "AUCTION_HOUSE_PURCHASE_COMPLETED" }

local function releaseLate(entry)
    for index = #late.rows, 1, -1 do
        if late.rows[index] == entry then table.remove(late.rows, index) end
    end
    if #late.rows > 0 or not late.armed then return end
    late.armed = false
    if callable(late.frame.UnregisterEvent) then
        for _, event in ipairs(LATE_EVENTS) do
            pcall(late.frame.UnregisterEvent, late.frame, event)
        end
    end
end

-- Books once: if the pending row is already gone, its invoice was matched. The payment and item
-- this used no longer count for any other watched attempt.
local function bookLate(self, entry, signal)
    releaseLate(entry)
    for _, other in ipairs(late.rows) do other.paid, other.itemNamed = false, false end
    local row = entry.row
    local rows = pendingRowsIfAny(self)
    if type(rows) == "table" then
        local found = false
        for index = #rows, 1, -1 do
            local held = rows[index]
            if type(held) == "table" and held.attemptKey == row.attemptKey then
                table.remove(rows, index)
                found = true
            end
        end
        if not found then return end
    end
    bookConfirmed(self, row)
    if lastOutcome and lastOutcome.attemptKey == row.attemptKey then
        lastOutcome.outcome, lastOutcome.failure, lastOutcome.reasonCode =
            "confirmed", nil, nil
        lastOutcome.signal = signal
    end
    local refresh = self.ShoppingRefresh
    if callable(refresh) then pcall(refresh, self) end
end

-- Bought.lua notes every confirm it hears, ours too; a refused one is owed no answer.
local function notBought(self, row)
    if row.commodity and callable(self.BoughtRefused) then
        pcall(self.BoughtRefused, self, tonumber(row.itemId), tonumber(row.count))
    end
end

-- The new attempt on the same auction stands for the errored one from here: its watch ends as the call
-- goes out, and its pending row goes once the new one is booked or kept itself.
function late.retried(self, row, settled)
    if row.auctionId == nil then return end
    for index = #late.rows, 1, -1 do
        local entry = late.rows[index]
        if entry and entry.row ~= row and entry.row.auctionId == row.auctionId then releaseLate(entry) end
    end
    local key = settled and late.errored[row.auctionId] or nil
    if key == nil then return end
    late.errored[row.auctionId] = nil
    local rows = pendingRowsIfAny(self)
    for index = type(rows) == "table" and #rows or 0, 1, -1 do
        if type(rows[index]) == "table" and rows[index].attemptKey == key then table.remove(rows, index) end
    end
end

local function hearLate(event, first)
    local busy, named = attemptOutstanding(), tonumber(first)
    local money
    if event == MONEY_EVENT then
        local okMoney, now = guarded(_G.GetMoney)
        if not okMoney or type(now) ~= "number" then return end
        money = now
    end
    local hit, signal, perItem = nil, nil, {}
    for _, entry in ipairs(late.rows) do
        local row = entry.row
        if event == MONEY_EVENT then
            local paid = entry.money ~= nil and entry.money - money == row.totalCopper
            entry.money = money
            if busy then entry.tainted = true elseif paid then entry.paid = true end
        elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" and named ~= nil then
            if named == tonumber(row.auctionId) then
                hit, signal = entry, event
            else
                entry.tainted = true
            end
        elseif event == "ITEM_PURCHASED" and named ~= nil and named == tonumber(row.itemId) then
            if busy then entry.tainted = true else entry.itemNamed = true end
        end
        local item = row.itemId or false
        perItem[item] = (perItem[item] or 0) + 1
    end
    if hit == nil then
        -- Two watched attempts on one item could each claim the same purchase, so neither may.
        for _, entry in ipairs(late.rows) do
            if entry.paid and entry.itemNamed and not entry.tainted
                and perItem[entry.row.itemId or false] == 1 then
                hit, signal = entry, "ITEM_PURCHASED"
                break
            end
        end
    end
    if hit then bookLate(BBB, hit, signal) end
end

local function watchLate(row)
    local seconds = math.max(0, tonumber(BBB.AH_BUY_LATE_WATCH_SECONDS) or 60)
    local timer = _G.C_Timer
    if seconds <= 0 or type(timer) ~= "table" or not callable(timer.After) then return end
    if not late.frame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" or not callable(frame.RegisterEvent)
            or not callable(frame.SetScript) then
            return
        end
        frame:SetScript("OnEvent", function(_frame, event, first)
            pcall(hearLate, event, first)
        end)
        late.frame = frame
    end
    local okMoney, money = guarded(_G.GetMoney)
    local entry = { row = row, money = (okMoney and type(money) == "number") and money or nil }
    late.rows[#late.rows + 1] = entry
    while #late.rows > 8 do table.remove(late.rows, 1) end
    if not late.armed then
        late.armed = true
        for _, event in ipairs(LATE_EVENTS) do
            pcall(late.frame.RegisterEvent, late.frame, event)
        end
    end
    pcall(timer.After, seconds, function() releaseLate(entry) end)
end

-- What the purchase really cost, or nil where the purse cannot tell. `ConfirmCommoditiesPurchase`
-- takes no price, so the server may charge another sum than it quoted. Only a single movement of
-- the purse counts, and only one this purchase could make: the quote, or between N of its cheapest
-- unit and the most the max price allows. Anything else may be a deposit or postage.
local function commodityCharge(row)
    if (row.foreignSignals or 0) > 0 or row.superseded or row.foreignPurchase then return nil end
    local okMoney, money = guarded(_G.GetMoney)
    if not okMoney or type(money) ~= "number" then return nil end
    local moves, debit = 0, nil
    for _, delta in ipairs(row.deltas) do
        if delta ~= 0 then moves, debit = moves + 1, delta end
    end
    local unheard = row.money - money
    if unheard ~= 0 then moves, debit = moves + 1, unheard end
    if moves ~= 1 or debit == nil or debit <= 0 then return nil end
    if debit == row.totalCopper then return debit end
    local count, cheapest = tonumber(row.count), tonumber(row.cheapestUnitCopper)
    local cap, ceiling = tonumber(row.capCopper), tonumber(row.maxTotalCopper)
    if count == nil or cheapest == nil or cap == nil then return nil end
    if debit < cheapest * count or debit > cap * count then return nil end
    if ceiling ~= nil and debit > ceiling then return nil end
    return debit
end

-- Closes the window and records what happened. Safe to call again.
settleAttempt = function(self)
    local row = attempt
    if not row or row.done then return lastOutcome and lastOutcome.outcome or nil end
    row.done = true
    disarmObserver()

    local outcome, failure, wireReason = "unknown", nil, nil
    local errorClosed = false

    -- A refused call bought nothing, whatever the purse did.
    local okRefusal, refusal = guarded(self.WorkflowActionRefusal, self, row.token)
    if okRefusal and refusal ~= nil and refusal ~= "unknown" then
        outcome, failure, wireReason = "failed", "protection_refused", refusal
    elseif row.confirmedBy then
        -- The client's own success event outranks everything inferred, a refusal reported later
        -- included.
        outcome = "confirmed"
    elseif row.refusedLate ~= nil then
        outcome, failure, wireReason = "failed", "protection_refused", row.refusedLate
    elseif row.failedBy then
        outcome, failure, wireReason = "failed", "purchase_failed", "unknown_failure"
    elseif row.erroredBy and not moneyMoved(row) and not row.namedOurs then
        -- The error names no auction, so the attempt can still be claimed by a late completion or
        -- its invoice.
        row.failedBy = row.erroredBy
        outcome, failure, wireReason = "failed", "purchase_failed", "unknown_failure"
        errorClosed = true
    elseif next(row.confirmEvents) == nil then
        -- The legacy house has no success event. Its only proof is one movement of the purse, of
        -- exactly the price; with a second one, nobody can say which was this purchase. A lane that
        -- has a success event never falls back on this.
        if #row.deltas == 1 and row.deltas[1] == row.totalCopper then
            outcome = "confirmed"
        end
    end

    local details = {
        planSequence = row.planSequence,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        deviceRef = row.deviceRef,
    }

    local isLocal = row.lane == "local"

    if outcome == "confirmed" then
        -- Books what left the purse where that differs from the quote. Where the purse cannot tell,
        -- the quote is booked and marked as not confirmed.
        if row.commodity then
            local charged = commodityCharge(row)
            row.chargeConfirmed = charged ~= nil
            if charged ~= nil and charged ~= row.totalCopper then
                row.quotedCopper, row.totalCopper = row.totalCopper, charged
            end
        end
        fillStep.bought(row)
        bookConfirmed(self, row)
    elseif outcome == "failed" then
        -- The receiver knows two shapes: a refused call is `client_error` with a `task_blocked` row
        -- beside it, and a failed purchase is a result row alone.
        if not isLocal then
            local refused = failure == "protection_refused"
            details.payload = { result = "failed" }
            details.reasonCode = refused and "client_error" or wireReason
            receipt(self, "action_result_observed", details)
            if refused then
                receipt(self, "task_blocked", {
                    planSequence = row.planSequence,
                    taskUid = row.taskUid,
                    taskRevision = row.taskRevision,
                    deviceRef = row.deviceRef,
                    reasonCode = wireReason,
                })
            end
        end
    elseif not isLocal then
        -- No `progress` field: unknown is not zero.
        details.payload = { result = "unknown" }
        receipt(self, "action_result_observed", details)
    end
    if outcome ~= "failed" or errorClosed then late.retried(self, row, true) end
    if outcome == "unknown" or errorClosed then
        rememberPending(self, pendingRow(self, row, errorClosed))
    end
    if failure == "protection_refused" then notBought(self, row) end
    if errorClosed then
        if row.auctionId ~= nil then late.errored[row.auctionId] = row.attemptKey end
        watchLate(row)
    end
    -- The client holds no purchase any more, so a refusal reported later must not act on it.
    local ended = lastPurchaseEnd
    if row.commodity and failure ~= "protection_refused" and type(ended) == "table"
        and ended.reason == "submitted" and ended.taskUid == row.taskUid then
        ended.reason = "settled"
    end

    lastOutcome = {
        outcome = outcome,
        lane = isLocal and "local" or "plan",
        failure = failure,
        reasonCode = wireReason,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        attemptKey = row.attemptKey,
        count = row.count,
        totalCopper = row.totalCopper,
        quotedCopper = row.quotedCopper,
        -- Commodities only: whether `totalCopper` is what left the purse.
        chargeConfirmed = row.chargeConfirmed,
        deltas = #row.deltas,
        commodity = row.commodity or false,
        signal = row.confirmedBy or row.failedBy or nil,
        clientError = row.clientError,
    }
    attempt = nil
    return outcome
end

--- A /reload fires PLAYER_LOGOUT too. An attempt still open is stored as unconfirmed, so the next
--- session does not offer its line again. Must run before the saved data is trimmed.
function BBB:OnAHBuyLogout()
    if attemptOutstanding() then settleAttempt(self) end
end

function BBB:AHBuyOutcome()
    if lastOutcome == nil then return nil end
    local out = {}
    for key, value in pairs(lastOutcome) do out[key] = value end
    return out
end

-- ── The commit ──────────────────────────────────────────────────────────────

-- The one place that calls the game to spend gold. `fn` is called exactly once.
local function issueMoneyCall(self, prepared, callName, fn, ...)
    local args = { ... }
    local argc = select("#", ...)
    local okNow, now = guarded(self.ServerNow, self)
    attemptSeq = attemptSeq + 1
    local attemptKey = ("%s%s@%s:%s:%d#%d"):format(
        prepared.lane == "local" and "local:" or "", prepared.taskUid,
        tostring(prepared.taskRevision), tostring(prepared.planSequence),
        (okNow and type(now) == "number") and math.floor(now) or 0, attemptSeq)

    -- A local line has no task to write a receipt about.
    local isLocal = prepared.lane == "local"
    -- Armed before anything is written, so an error in it leaves no receipt behind, and before the
    -- call, so a refusal is credited to this call. The receipt also goes out before the call: from
    -- then on gold may have moved.
    local token = self:ArmWorkflowAction(prepared.taskUid, callName)
    if not isLocal then
        receipt(self, "action_attempted", {
            planSequence = prepared.planSequence,
            taskUid = prepared.taskUid,
            taskRevision = prepared.taskRevision,
            deviceRef = prepared.deviceRef,
        })
    end

    local okMoney, money = guarded(_G.GetMoney)
    local requestedQty = nil
    if isLocal then
        requestedQty = tonumber(prepared.requestedQty)
    else
        local task = taskRecord(self, prepared.taskUid)
        if type(task) == "table" then
            requestedQty = tonumber(task.requestedQty)
            if requestedQty == nil and type(task.progress) == "table" then
                requestedQty = tonumber(task.progress.requestedQty)
            end
        end
    end

    local watch, confirmEvents, failEvents, errorEvents = observationPlan(prepared)
    local hearsRefusal = prepared.generation == "modern" and not prepared.commodity
        and updatedClient(self)
    if hearsRefusal then
        for _, event in ipairs(refusalWatch.events) do watch[#watch + 1] = event end
    end
    attempt = {
        attemptKey = attemptKey,
        lane = isLocal and "local" or "plan",
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        itemId = prepared.itemId,
        itemName = prepared.itemName,
        baseName = prepared.baseName,
        press = prepared.press,
        auctionId = prepared.auctionId,
        count = prepared.count,
        totalCopper = prepared.totalCopper,
        commodity = prepared.commodity or false,
        -- These bound the charge `commodityCharge` accepts.
        cheapestUnitCopper = prepared.cheapestUnitCopper,
        capCopper = prepared.capCopper,
        maxTotalCopper = prepared.maxTotalCopper,
        requestedQty = requestedQty,
        money = (okMoney and type(money) == "number") and money or 0,
        deltas = {},
        signals = {},
        confirmEvents = confirmEvents,
        failEvents = failEvents,
        errorEvents = errorEvents,
        at = (okNow and type(now) == "number") and math.floor(now) or nil,
        refusalUntil = hearsRefusal and refusalWatch.deadline() or nil,
        done = false,
    }
    armObserver(self, watch)
    if callable(self.AddEventListener) then
        pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnAHBuyLogout")
    end

    local pending = attempt
    pending.token = token
    -- Another window's purchase still waits for its answer, which names nothing and may come first.
    if pending.commodity and callable(self.BoughtUnanswered) then
        local okOthers, others = pcall(self.BoughtUnanswered, self)
        for _, other in ipairs(okOthers and type(others) == "table" and others or {}) do
            pending.foreignPurchase = true
            pending.foreignStarts = pending.foreignStarts or {}
            table.insert(pending.foreignStarts, { itemId = other.item, quantity = other.qty })
        end
    end

    late.retried(self, pending)

    buyCalls = buyCalls + 1
    -- Never retried. The client may fire its success event inside the call, which settles the
    -- attempt and empties `attempt`, so read `pending` below.
    pcall(fn, unpack(args, 1, argc))

    -- A refusal the client reports later is caught when the window closes.
    local okRefusal, refusal = guarded(self.WorkflowActionRefusal, self, pending.token)
    if okRefusal and refusal ~= nil and refusal ~= "unknown" then
        -- Settled inside the call, it was so before Bought.lua's hook noted the confirm.
        if attempt == pending then settleAttempt(self) else notBought(self, pending) end
        return true, prepared
    end
    if pending.done then return true, prepared end

    -- The deadline only decides what to record; it never buys.
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        local seconds = math.max(0, tonumber(BBB.AH_BUY_OBSERVE_SECONDS) or 10)
        pcall(timer.After, seconds, function()
            if attempt ~= pending then return end
            settleAttempt(self)
        end)
    else
        -- Without a timer the purchase ends as unknown, never as bought.
        settleAttempt(self)
    end
    return true, prepared
end

-- ── The commodity two-stage ─────────────────────────────────────────────────
--
-- Stage one asks the server to quote a quantity, stage two pays the quote. The quantity is fixed at
-- the first click. What is paid is the total in `COMMODITY_PRICE_UPDATED`; the unit price beside it
-- is a rounded average. A higher total stops once and shows both figures; one past the max price is
-- handed back.

local purchase = nil            -- the standing two-stage purchase, or nil
local quoteFrame = nil
local quoteArmed = nil
-- Our own Start or Cancel while it runs, so that the hook below can tell it from another window's.
-- Saved and restored around each call, because a quote may arrive inside our Start and cancel it.
local ownCall = nil
local hookedHouse = nil         -- the namespace whose two purchase calls are hooked

local QUOTE_EVENTS = {
    "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE",
    -- Retail only. Each event is registered by itself, so a client without this one keeps the rest.
    "COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_CLOSED",
    "COMMODITY_SEARCH_RESULTS_UPDATED",
}

standingFrozenQuantity = function(taskUid)
    if not purchase or purchase.taskUid ~= taskUid then return nil end
    return purchase.quantity
end

standingOffer = function(taskUid)
    if not purchase or purchase.taskUid ~= taskUid then return nil end
    return tonumber(purchase.offerCopper), tonumber(purchase.maxTotalCopper)
end

local function disarmQuoteWatch()
    if not quoteArmed or not quoteFrame then return end
    if callable(quoteFrame.UnregisterEvent) then
        for event in pairs(quoteArmed) do
            pcall(quoteFrame.UnregisterEvent, quoteFrame, event)
        end
    end
    quoteArmed = nil
end

-- A client without this function has no gate to wait for, so its absence means ready.
local function throttleReady()
    local ns = modernNamespace()
    if not ns or not callable(ns.IsThrottledMessageSystemReady) then return true end
    local ok, ready = guarded(ns.IsThrottledMessageSystemReady)
    if not ok then return true end
    return ready == true
end

-- Nil where the client does not say.
local function quoteSecondsLeft()
    local ns = modernNamespace()
    if not ns or not callable(ns.GetQuoteDurationRemaining) then return nil end
    local ok, value = guarded(ns.GetQuoteDurationRemaining)
    if not ok then return nil end
    return tonumber(value)
end

-- Hands the purchase back to the client. Every way out goes through here, or the client would keep
-- a quote nobody tracks. One that another window took over is already forgotten, so theirs is never
-- cancelled.
local function cancelPurchase(self, reason)
    if not purchase then return false end
    local ended = {
        reason = reason,
        taskUid = purchase.taskUid,
        itemId = purchase.itemId,
        quantity = purchase.quantity,
    }
    purchase = nil
    disarmQuoteWatch()
    local ns = modernNamespace()
    if ns and callable(ns.CancelCommoditiesPurchase) then
        local outer = ownCall
        ownCall = { kind = "cancel" }
        pcall(ns.CancelCommoditiesPurchase)
        ownCall = outer
    end
    lastPurchaseEnd = ended
    return true
end

-- Nil unless the total is a positive whole number that can be paid exactly.
local function readQuoteTotal(value)
    local total = tonumber(value)
    if total == nil or total ~= total or total <= 0 or total ~= math.floor(total) then
        return nil
    end
    if total > (tonumber(BBB.MAX_EXACT_PRODUCT) or 2 ^ 53) then return nil end
    return total
end

-- An event without a readable total also voids the quote before it, which is no longer the server's
-- either.
local function recordQuote(self, _unit, rawTotal)
    if not purchase then return end
    local total = readQuoteTotal(rawTotal)
    if not total then
        purchase.quote = nil
        purchase.reason = "quote_unavailable"
        return
    end
    purchase.reason = nil
    local okNow, now = guarded(self.ServerNow, self)
    purchase.quote = {
        totalCopper = total,
        unitCopper = math.ceil(total / math.max(1, purchase.quantity)),
        source = "quote",
        at = (okNow and type(now) == "number") and math.floor(now) or nil,
    }
end

local function quoteDiff(standing)
    local quote = standing and standing.quote
    if not quote then return nil end
    if standing.agreedCopper == quote.totalCopper then return nil end
    return { was = standing.agreedCopper, now = quote.totalCopper }
end

-- True while the quote is above the agreed figure and the player has not been shown it. With no
-- agreed figure it counts as risen.
local function riseUnshown(standing)
    local quote = standing and standing.quote
    if not quote then return false end
    local agreed = standing.agreedCopper
    if agreed ~= nil and quote.totalCopper <= agreed then return false end
    return standing.shownChange ~= quote.totalCopper
end

-- Check 8b: whether the quote is over the max price for this quantity or the limit on the whole
-- purchase. Answers the breach, `false` where the product is not exact, or nil.
local function capBreach(standing)
    local quote = standing and standing.quote
    local cap = tonumber(standing and standing.capCopper)
    if not quote or cap == nil then return nil end
    if not productSafe(cap, standing.quantity) then return false end
    local allowed = cap * standing.quantity
    if quote.totalCopper > allowed then
        return { field = "quoteTotal", was = allowed, now = quote.totalCopper }
    end
    local ceiling = tonumber(standing.maxTotalCopper)
    if ceiling ~= nil and quote.totalCopper > ceiling then
        return { field = "maxTotal", was = ceiling, now = quote.totalCopper }
    end
    return nil
end

-- On a line with no max price, a quote over the total shown is not handed back at once: the rows
-- are read again, and if its units add up to the quote with none of them dear, the purchase stands
-- for a press that sees both figures.
function fillStep.mayRise(standing)
    return standing ~= nil and standing.offerCopper ~= nil and standing.maxTotalCopper ~= nil
        and tonumber(standing.limitCopper) ~= nil and BBB.AH_BUY_ONE_PRESS ~= false
end

function fillStep.raise(self, standing)
    local quote = standing and standing.quote
    if quote == nil or not fillStep.mayRise(standing) or quote.totalCopper <= standing.maxTotalCopper then
        return
    end
    local solved = solveCommodityFill(self, standing.itemId, standing.limitCopper, nil,
        standing.quantity)
    if solved == nil or solved.totalCopper < quote.totalCopper then return end
    standing.offerCopper, standing.capCopper = solved.marginalUnitCopper, solved.marginalUnitCopper
    standing.maxTotalCopper = solved.totalCopper
end

-- Nil where the recheck was made for an earlier quote.
local function recheckFor(standing)
    local quote = standing and standing.quote
    local held = standing and standing.recheck
    if not quote or type(held) ~= "table" or held.total ~= quote.totalCopper then
        return nil
    end
    return held
end

-- Whether the rows fail to explain the quote: a total under the max price can still hide units far
-- over it. A quote above our estimate must be covered by what the rows cost now. One below it is
-- paid only after the rows were read again and add up to at least the quote. Answers the difference
-- and the refusal, or nil where they explain it.
local function unprovenFill(self, standing, proven)
    local quote = standing and standing.quote
    if not quote then return nil end
    local estimate = tonumber(standing.estimateCopper)
    if estimate ~= nil and quote.totalCopper < estimate then
        local held = recheckFor(standing)
        if held == nil or held.state ~= "answered" then
            return { field = "quoteTotal", was = estimate, now = quote.totalCopper },
                "listing_moved"
        end
    elseif estimate ~= nil and quote.totalCopper <= estimate then
        return nil
    end
    if proven == nil then
        local cap = tonumber(standing.capCopper)
        local solved, reason, detail = nil, "client_error", nil
        if cap ~= nil then
            solved, reason, detail = solveCommodityFill(self, standing.itemId, cap, nil,
                standing.quantity)
        end
        if not solved then return detail or {}, reason end
        proven = solved.totalCopper
    end
    proven = tonumber(proven)
    if proven ~= nil and quote.totalCopper <= proven then return nil end
    return { field = "quoteTotal", was = proven, now = quote.totalCopper }, "listing_moved"
end

-- ── The recheck: read the rows again before handing a rise back ─────────────
--
-- The rows may simply be older than the quote. So the client is asked once per quoted figure to
-- read them again, and the purchase waits as `listing_rechecking`. This only reads; the next press
-- is judged by the answer. Without an answer the purchase is handed back.

local function announcePurchase(self)
    local fn = self.ShoppingRefresh
    if callable(fn) then pcall(fn, self) end
end

local function recheckPending(standing)
    local held = recheckFor(standing)
    return held ~= nil and (held.state == "requested" or held.state == "waiting")
end

-- Leaves `held.state` as `requested`, `waiting` (the house is busy; the ready event tries again),
-- `answered` or `failed`.
local function sendRecheck(self, standing, held)
    local ns = modernNamespace()
    if not ns or not callable(ns.RefreshCommoditySearchResults) then
        held.state = "failed"
        return
    end
    if callable(self.AHTakeToken) then
        local ok, spent, _, retryAfter = pcall(self.AHTakeToken, self, "modern")
        if not ok then
            held.state = "failed"
            return
        end
        if spent ~= true then
            -- With a time to retry after, the wait ends by itself. Without one, the visit's budget
            -- is spent until the house is reopened.
            held.state = retryAfter ~= nil and "waiting" or "failed"
            return
        end
    end
    held.state = "requested"
    -- Set before the call, because the client may deliver the answer inside it.
    local sent = pcall(ns.RefreshCommoditySearchResults, standing.itemId)
    if not sent and held.state == "requested" then held.state = "failed" end
end

-- Call only on the quote's own event, never while painting, because it can send a message.
local function maybeRecheck(self)
    local standing = purchase
    if not standing or not standing.quote or recheckFor(standing) ~= nil then return end
    if capBreach(standing) ~= nil and not fillStep.mayRise(standing) then return end
    if unprovenFill(self, standing) == nil then
        -- Drop a recheck made for an earlier figure, or its deadline would hand back a purchase
        -- that is now fine.
        standing.recheck = nil
        return
    end
    local held = { total = standing.quote.totalCopper, state = "waiting" }
    standing.recheck = held
    sendRecheck(self, standing, held)
    if held.state == "failed" then return end
    -- The deadline only hands the purchase back; it never buys.
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        local seconds = math.max(0, tonumber(BBB.AH_BUY_QUOTE_WAIT_SECONDS) or 5)
        pcall(timer.After, seconds, function()
            if purchase ~= standing or standing.recheck ~= held then return end
            if held.state ~= "requested" and held.state ~= "waiting" then return end
            cancelPurchase(self, "listing_moved")
            announcePurchase(self)
        end)
    end
end

local function retryRecheck(self)
    local held = recheckFor(purchase)
    if held == nil or held.state ~= "waiting" or not throttleReady() then return end
    sendRecheck(self, purchase, held)
    if held.state == "failed" then announcePurchase(self) end
end

-- Rows anybody asked for count, since they are newer than the quote.
local function noteRowsRead(self, itemId)
    local standing = purchase
    local held = recheckFor(standing)
    if held == nil or (held.state ~= "requested" and held.state ~= "waiting") then return end
    local id = tonumber(itemId)
    if id ~= nil and id ~= standing.itemId then return end
    held.state = "answered"
    fillStep.raise(self, standing)
    announcePurchase(self)
end

-- The client holds one commodity purchase for every window and never says whose, so its Start and
-- Cancel calls are hooked. When another window makes one, ours is over: forget it and never cancel
-- it. The tab is told on the next frame, not inside the other caller's secure call.
local function noteClientPurchase(kind, itemId, quantity)
    local mine = ownCall
    if mine ~= nil and mine.kind == kind and (kind == "cancel"
        or (mine.itemId == tonumber(itemId) and mine.quantity == tonumber(quantity))) then
        return
    end
    if kind == "start" and attempt ~= nil and not attempt.done and attempt.commodity then
        attempt.superseded = true
        -- A purchase the client later names by this same pair could be either one.
        local starts = attempt.foreignStarts or {}
        starts[#starts + 1] = { itemId = tonumber(itemId), quantity = tonumber(quantity) }
        attempt.foreignStarts = starts
    end
    local standing = purchase
    if not standing then return end
    purchase = nil
    lastPurchaseEnd = { reason = "superseded", taskUid = standing.taskUid,
        itemId = standing.itemId, quantity = standing.quantity }
    local timer = _G.C_Timer
    if type(timer) ~= "table" or not callable(timer.After) then return end
    pcall(timer.After, 0, function()
        -- Leaves alone a new purchase of ours that began before this frame.
        if purchase ~= nil and purchase.taskUid == standing.taskUid then return end
        if purchase == nil then disarmQuoteWatch() end
        if callable(BBB.ShoppingPurchaseSuperseded) then
            pcall(BBB.ShoppingPurchaseSuperseded, BBB, standing.taskUid)
        end
        announcePurchase(BBB)
    end)
end

-- `hooksecurefunc` raises on a function the client lacks, so each is guarded.
local function watchClientPurchase(ns)
    if hookedHouse == ns or not callable(_G.hooksecurefunc) then return end
    hookedHouse = ns
    if callable(ns.StartCommoditiesPurchase) then
        pcall(_G.hooksecurefunc, ns, "StartCommoditiesPurchase", function(itemId, quantity)
            pcall(noteClientPurchase, "start", itemId, quantity)
        end)
    end
    if callable(ns.CancelCommoditiesPurchase) then
        pcall(_G.hooksecurefunc, ns, "CancelCommoditiesPurchase", function()
            pcall(noteClientPurchase, "cancel")
        end)
    end
end

local function armQuoteWatch(self)
    if not quoteFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, event, first, second)
            pcall(function()
                if not purchase then return end
                if event == "COMMODITY_PRICE_UPDATED" then
                    recordQuote(BBB, first, second)
                    maybeRecheck(BBB)
                elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
                    noteRowsRead(BBB, first)
                elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
                    retryRecheck(BBB)
                    announcePurchase(BBB)
                elseif event == "COMMODITY_PRICE_UNAVAILABLE" then
                    cancelPurchase(BBB, "quote_unavailable")
                elseif event == "COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND" then
                    cancelPurchase(BBB, "self_found")
                elseif event == "AUCTION_HOUSE_CLOSED" then
                    cancelPurchase(BBB, "ah_closed")
                end
                -- The ready event buys nothing. It lets a waiting recheck go out and repaints the
                -- tab, which nothing else would do.
            end)
        end)
        quoteFrame = frame
    end
    if not callable(quoteFrame.RegisterEvent) then return end
    disarmQuoteWatch()
    local armed = {}
    for _, event in ipairs(QUOTE_EVENTS) do
        if pcall(quoteFrame.RegisterEvent, quoteFrame, event) then armed[event] = true end
    end
    quoteArmed = armed
end

-- Stage one moves no gold, so it writes no attempt receipt.
local function startCommodityPurchase(self, prepared)
    local ns = modernNamespace()
    if not ns or not callable(ns.StartCommoditiesPurchase)
        or not callable(ns.ConfirmCommoditiesPurchase) then
        return false, "unsupported_client"
    end
    watchClientPurchase(ns)
    -- The client holds one quote, so hand the old one back first.
    if purchase then cancelPurchase(self, "quantity_changed") end
    local okNow, now = guarded(self.ServerNow, self)
    local standing = {
        lane = prepared.lane,
        lineQty = prepared.lineQty,
        lineCap = prepared.lineCap,
        held = prepared.held,
        capOverHeldAck = prepared.capOverHeldAck,
        capUnheldAck = prepared.capUnheldAck,
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        itemId = prepared.itemId,
        itemName = prepared.itemName,
        quantity = prepared.quantity or prepared.count,
        capCopper = prepared.capCopper,
        offerCopper = prepared.offerCopper,
        maxTotalCopper = prepared.maxTotalCopper,
        onePress = prepared.onePress,
        limitCopper = prepared.limitCopper,
        estimateCopper = prepared.totalCopper,
        -- The total on the button at the first click. Only a press at a new figure changes it.
        agreedCopper = prepared.totalCopper,
        shownChange = nil,
        row = prepared.row,
        at = (okNow and type(now) == "number") and math.floor(now) or nil,
    }
    purchase = standing
    lastPurchaseEnd = nil
    armQuoteWatch(self)
    startCalls = startCalls + 1
    standing.token = self:ArmWorkflowAction(prepared.taskUid, COMMODITY_START_CALL)
    local outer = ownCall
    ownCall = { kind = "start", itemId = tonumber(prepared.itemId),
        quantity = tonumber(standing.quantity) }
    pcall(ns.StartCommoditiesPurchase, prepared.itemId, standing.quantity)
    ownCall = outer

    local okRefusal, refusal = guarded(self.WorkflowActionRefusal, self, standing.token)
    if okRefusal and refusal ~= nil and refusal ~= "unknown" then
        -- The client refused to start the purchase, so nothing was spent. The family falls back to
        -- the guided row.
        if prepared.lane ~= "local" then
            receipt(self, "task_blocked", {
                planSequence = prepared.planSequence,
                taskUid = prepared.taskUid,
                taskRevision = prepared.taskRevision,
                deviceRef = prepared.deviceRef,
                reasonCode = refusal,
            })
        end
        if callable(self.DegradeActionMechanism) then
            pcall(self.DegradeActionMechanism, self, "buy", refusal)
        end
        cancelPurchase(self, "protection_refused")
        return false, "unsupported_client", { blocked = refusal }
    end

    -- The deadline only hands the purchase back; it never buys.
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        local seconds = math.max(0, tonumber(BBB.AH_BUY_QUOTE_WAIT_SECONDS) or 5)
        pcall(timer.After, seconds, function()
            if purchase ~= standing or standing.quote then return end
            cancelPurchase(self, "quote_unavailable")
        end)
    end
    return true, prepared
end

-- The standing purchase as the tab draws it, or nil and how the last one ended. Whether it can be
-- paid (`armed`) is worked out here, at each read. An ended one's `reason` is a refusal word,
-- `submitted` once the confirm went out, `settled` once its window closed without a refusal, or nil
-- where the player cancelled.
function BBB:AHBuyQuote()
    if not purchase then
        if lastPurchaseEnd == nil then return nil, nil end
        local ended = {}
        for key, value in pairs(lastPurchaseEnd) do ended[key] = value end
        return nil, ended
    end
    local left = quoteSecondsLeft()
    local armed, reason, reasonDetail = true, nil, nil
    if not purchase.quote then
        armed, reason = false, purchase.reason or "quote_unavailable"
    elseif left ~= nil and left <= 0 then
        armed, reason = false, "quote_expired"
    else
        -- The refusals the confirm would make, so the tab shows them before the press.
        local breach = capBreach(purchase)
        local unproven, unprovenReason = nil, nil
        if breach == nil then unproven, unprovenReason = unprovenFill(self, purchase) end
        if breach == false then
            armed, reason = false, "client_error"
        elseif breach and fillStep.mayRise(purchase) and recheckPending(purchase) then
            armed, reason, reasonDetail = false, "listing_rechecking",
                { field = "quoteTotal", was = purchase.agreedCopper, now = purchase.quote.totalCopper }
        elseif breach then
            armed, reason, reasonDetail = false, "cap_exceeded", breach
            if purchase.offerCopper ~= nil then
                reason, reasonDetail = quoteMoved(purchase, purchase.quote.totalCopper)
            end
        elseif unproven and recheckPending(purchase) then
            armed, reason, reasonDetail = false, "listing_rechecking", unproven
        elseif unproven then
            armed, reason, reasonDetail = false, unprovenReason, unproven
            if purchase.offerCopper ~= nil and OFFER_MOVED[unprovenReason] then
                reason, reasonDetail = offerMoved(purchase.maxTotalCopper ~= nil and unproven or nil)
            end
        elseif riseUnshown(purchase) then
            armed, reason = false, "quote_changed"
            reasonDetail = { was = purchase.agreedCopper, now = purchase.quote.totalCopper }
        elseif not throttleReady() then
            armed, reason = false, "throttle_not_ready"
        end
    end
    local out = {
        lane = purchase.lane or "plan",
        taskUid = purchase.taskUid,
        taskRevision = purchase.taskRevision,
        itemId = purchase.itemId,
        itemName = purchase.itemName,
        quantity = purchase.quantity,
        capCopper = purchase.capCopper,
        estimateCopper = purchase.estimateCopper,
        agreedCopper = purchase.agreedCopper,
        onePress = purchase.onePress,
        armed = armed,
        reason = reason,
        reasonDetail = reasonDetail,
        expiresIn = left,
    }
    if purchase.quote then
        out.totalCopper = purchase.quote.totalCopper
        out.unitCopper = purchase.quote.unitCopper
        out.totalSource = purchase.quote.source
        out.at = purchase.quote.at
    end
    out.requote = quoteDiff(purchase)
    return out
end

--- For a press that hears the quote's event before this file's own frame does. Recording it twice
--- changes nothing.
function BBB:AHBuyHearQuote(unit, total)
    if not purchase then return false end
    recordQuote(self, unit, total)
    maybeRecheck(self)
    return purchase ~= nil and purchase.quote ~= nil
end

--- The same for the rows being read again.
function BBB:AHBuyHearRows(itemId)
    if not purchase then return false end
    noteRowsRead(self, itemId)
    return true
end

--- The tab has drawn both figures, so the next press at exactly `total` is the player's yes to it.
--- Answers whether the rise still stands.
function BBB:AHBuyRiseShown(taskUid, total)
    if purchase == nil or purchase.taskUid ~= taskUid or purchase.quote == nil
        or purchase.quote.totalCopper ~= tonumber(total) or not riseUnshown(purchase) then
        return false
    end
    purchase.shownChange = purchase.quote.totalCopper
    return true
end

-- Safe to call when nothing stands. Answers whether anything was cancelled.
function BBB:AHBuyCancelPurchase(reason)
    return cancelPurchase(self, type(reason) == "string" and reason or nil)
end

--- The button learned that the game refused its step (Retail and WoW Forever). An open attempt is
--- closed as refused unless the purchase showed itself, and a commodity purchase the client still
--- holds is handed back once. One whose window already closed is left alone. `word` is
--- `action_blocked` or `action_forbidden`.
function BBB:AHBuyRefusedConfirm(taskUid, word)
    local row = attempt
    if updatedClient(self) and row ~= nil and not row.done and not row.commodity
        and row.refusalUntil ~= nil and taskUid ~= nil and row.taskUid == taskUid then
        return refusalWatch.take(row, type(word) == "string" and word or "action_blocked")
    end
    local ended = lastPurchaseEnd
    if not updatedClient(self) or purchase ~= nil or type(ended) ~= "table"
        or ended.reason ~= "submitted" or ended.taskUid == nil or ended.taskUid ~= taskUid then
        return false
    end
    ended.reason = "protection_refused"
    if row ~= nil and not row.done and row.commodity and row.taskUid == taskUid then
        row.refusedLate = type(word) == "string" and word or "action_blocked"
        settleAttempt(self)
    end
    local ns = modernNamespace()
    if ns and callable(ns.CancelCommoditiesPurchase) then
        local outer = ownCall
        ownCall = { kind = "cancel" }
        pcall(ns.CancelCommoditiesPurchase)
        ownCall = outer
    end
    return true
end

--- Whether the purchase has shown itself, in which case a refusal heard now settles nothing (Retail
--- and WoW Forever).
function BBB:AHBuyAttemptShown(taskUid)
    if not updatedClient(self) or taskUid == nil then return false end
    local row = attempt
    if row == nil then
        local last = lastOutcome
        return last ~= nil and last.taskUid == taskUid and last.commodity ~= true
            and last.outcome == "confirmed"
    end
    if row.commodity or row.taskUid ~= taskUid then return false end
    return refusalWatch.bought(row) == true
end

--- True where the client has no gate or cannot say.
function BBB:AHBuyGateOpen()
    return throttleReady()
end

-- The second click: pays the quote on screen. Call it only from the OnClick of a button the player
-- pressed, or with `onePress` from that press's own finish (UI/Confirm.lua). The client does not
-- restrict `ConfirmCommoditiesPurchase`, so nothing else keeps a timer from paying. `quantity` and
-- `totalCopper` in `request` are what the tab showed, and a mismatch stops. `onePress` never pays
-- more than the total the first press showed.
function BBB:AHBuyConfirm(request)
    ensureRegistered(self)
    if type(request) ~= "table" then return false, "client_error" end
    if not purchase then return false, "no_purchase_started" end
    if request.taskUid ~= nil and request.taskUid ~= purchase.taskUid then
        return false, "no_purchase_started", { taskUid = purchase.taskUid }
    end
    if attemptOutstanding() then return false, "awaiting_client_confirmation" end

    -- The server quoted the first quantity only, so another one needs a new start.
    local asked = tonumber(request.quantity)
    if asked ~= nil and asked ~= purchase.quantity then
        local was = purchase.quantity
        cancelPurchase(self, "quantity_changed")
        return false, "quantity_changed", { was = was, now = asked }
    end
    -- What the player still wants may have dropped since the first click; then the purchase is
    -- handed back.
    local shown = request.shownRemaining
    if shown ~= nil and not wholeCount(shown) then
        return false, "client_error", { field = "shownRemaining" }
    end
    if shown ~= nil and purchase.quantity > shown then
        local was = purchase.quantity
        cancelPurchase(self, "quantity_changed")
        return false, "quantity_changed", { was = was, now = shown }
    end

    -- Never pay on our own estimate.
    if not purchase.quote then
        return false, purchase.reason or "quote_unavailable"
    end
    local left = quoteSecondsLeft()
    if left ~= nil and left <= 0 then
        cancelPurchase(self, "quote_expired")
        return false, "quote_expired"
    end
    if not throttleReady() then
        -- Stop before the call: sent now, it would do nothing.
        return false, "throttle_not_ready"
    end

    -- All checks again, right before the call. The solve reads the standing purchase's own
    -- quantity, so a market that moved is refused, never solved anew.
    local heldNow = request.held
    if heldNow == nil then heldNow = purchase.held end
    local prepared, reason, detail = self:AHBuyRevalidate({
        lane = purchase.lane,
        lineQty = purchase.lineQty,
        lineCap = purchase.lineCap,
        taskUid = purchase.taskUid,
        taskRevision = request.taskRevision or purchase.taskRevision,
        row = request.row or purchase.row,
        overDeliveryAck = request.overDeliveryAck,
        capStaleAck = request.capStaleAck,
        held = heldNow,
        capOverHeldAck = request.capOverHeldAck or purchase.capOverHeldAck,
        capUnheldAck = request.capUnheldAck or purchase.capUnheldAck,
        armGeneration = request.armGeneration,
        shownRemaining = request.shownRemaining,
    })
    if not prepared then
        cancelPurchase(self, reason)
        return false, reason, detail
    end
    if prepared.quantity ~= purchase.quantity then
        cancelPurchase(self, "quantity_changed")
        return false, "quantity_changed",
            { was = purchase.quantity, now = prepared.quantity }
    end
    -- The first press's own finish pays only what that press showed, and no unit that has turned
    -- dear since.
    if request.onePress == true and (purchase.onePress ~= true or purchase.agreedCopper == nil
        or purchase.quote.totalCopper > purchase.agreedCopper
        or (tonumber(prepared.marginalUnitCopper) or math.huge) > (purchase.limitCopper or 0)) then
        return false, "quote_changed",
            { was = purchase.agreedCopper, now = purchase.quote.totalCopper }
    end

    -- Check 8b, on the server's quote. It comes before the rise check, because no yes can make a
    -- total over the max price payable.
    local quoteTotal = purchase.quote.totalCopper
    if not productSafe(prepared.capCopper, prepared.quantity) then
        cancelPurchase(self, "client_error")
        return false, "client_error"
    end
    local allowed = prepared.capCopper * prepared.quantity
    if quoteTotal > allowed then
        local word, diff = "cap_exceeded",
            { field = "quoteTotal", was = allowed, now = quoteTotal }
        if prepared.offerCopper ~= nil then word, diff = quoteMoved(prepared, quoteTotal) end
        cancelPurchase(self, word)
        return false, word, diff
    end
    local marginal = tonumber(prepared.marginalUnitCopper)
    if marginal and marginal > prepared.capCopper then
        local word, diff = "cap_exceeded",
            { field = "unit", was = prepared.capCopper, now = marginal }
        if prepared.offerCopper ~= nil then word, diff = quoteMoved(prepared, quoteTotal) end
        cancelPurchase(self, word)
        return false, word, diff
    end
    -- Check 8 held only our estimate to this limit; the quote is what the call charges.
    local ceiling = tonumber(prepared.maxTotalCopper)
    if ceiling ~= nil and quoteTotal > ceiling then
        local word, diff = "cap_exceeded", { field = "maxTotal", was = ceiling, now = quoteTotal }
        if prepared.offerCopper ~= nil then word, diff = quoteMoved(prepared, quoteTotal) end
        cancelPurchase(self, word)
        return false, word, diff
    end
    -- Rows that do not explain the quote hand the purchase back, unless they are being read again:
    -- then it stands and nothing is paid.
    local unproven, unprovenReason = unprovenFill(self, purchase, prepared.totalCopper)
    if unproven and recheckPending(purchase) then
        return false, "listing_rechecking", unproven
    end
    if unproven then
        cancelPurchase(self, unprovenReason)
        return false, unprovenReason, unproven
    end
    -- Never pay a price the player has not seen. The total on screen must be the one the client
    -- holds, and a total above the agreed one stops once and shows both. Neither cancels: the next
    -- press at that figure is the yes.
    local seen = tonumber(request.totalCopper)
    if seen ~= nil and seen ~= quoteTotal then
        return false, "quote_changed", { was = seen, now = quoteTotal }
    end
    if riseUnshown(purchase) then
        purchase.shownChange = quoteTotal
        return false, "quote_changed", { was = purchase.agreedCopper, now = quoteTotal }
    end
    if purchase.agreedCopper == nil or quoteTotal > purchase.agreedCopper then
        -- The rise was shown at the last press; this one must name the figure it agrees to.
        if seen ~= quoteTotal then
            return false, "quote_changed", { was = purchase.agreedCopper, now = quoteTotal }
        end
        purchase.agreedCopper = quoteTotal
    end
    local okMoney, money = guarded(_G.GetMoney)
    if not okMoney or type(money) ~= "number" or money < quoteTotal then
        cancelPurchase(self, "insufficient_funds")
        return false, "insufficient_funds",
            { field = "money", was = quoteTotal, now = okMoney and money or nil }
    end

    prepared.totalCopper = quoteTotal
    prepared.unitCopper = purchase.quote.unitCopper
    prepared.totalSource = purchase.quote.source
    local ns = modernNamespace()
    if not ns or not callable(ns.ConfirmCommoditiesPurchase) then
        cancelPurchase(self, "unsupported_client")
        return false, "unsupported_client"
    end
    local itemId, quantity = purchase.itemId, purchase.quantity
    purchase = nil
    disarmQuoteWatch()
    -- `submitted`, not bought: the observation window decides that.
    lastPurchaseEnd = { reason = "submitted", taskUid = prepared.taskUid,
        itemId = itemId, quantity = quantity }
    return issueMoneyCall(self, prepared, COMMODITY_CONFIRM_CALL,
        ns.ConfirmCommoditiesPurchase, itemId, quantity)
end

-- Buys the checked listing. Call it only from the OnClick of a button the player pressed:
-- `PlaceAuctionBid` needs a hardware event. `request` may be a record that `BBB:AHBuyRevalidate`
-- returned; every check runs again either way.
local function commitPress(self, request)
    ensureRegistered(self)
    -- Before anything else, so that a refused press does not cancel a standing purchase.
    if attemptOutstanding() then return false, "awaiting_client_confirmation" end
    -- Hand back this task's standing purchase before the checks; otherwise the new press would be
    -- solved at its old quantity.
    if type(request) == "table" and purchase
        and purchase.taskUid == request.taskUid then
        cancelPurchase(self, nil)
    end
    local prepared, reason, detail = self:AHBuyRevalidate(request)
    if not prepared then return false, reason, detail end

    -- Refuse if the client no longer matches what the button was armed for.
    if callable(self.WorkflowActionArmHolds) then
        local okHolds, holds, holdReason =
            pcall(self.WorkflowActionArmHolds, self, { generation = prepared.armGeneration })
        if okHolds and holds ~= true then
            return false, CHOKE_REFUSALS[holdReason] or "wrong_generation"
        end
    end

    if prepared.generation == "modern" then
        if prepared.commodity then return startCommodityPurchase(self, prepared) end
        local ns = modernNamespace()
        if not ns or not callable(ns.PlaceBid) then return false, "unsupported_client" end
        -- Without its `auctionID` a modern listing cannot be named, so nothing is bought at a
        -- guess.
        local auctionId = tonumber(prepared.auctionId)
        if auctionId == nil then return false, "unsupported_client" end
        if request.row.retailKey then self.RetailShopping.forget(request.row.itemId) end
        return issueMoneyCall(self, prepared, MODERN_BID_CALL,
            ns.PlaceBid, auctionId, prepared.totalCopper)
    end
    if not callable(_G.PlaceAuctionBid) then return false, "unsupported_client" end

    return issueMoneyCall(self, prepared, LEGACY_BUY_CALL,
        _G.PlaceAuctionBid, "list", prepared.indexOnPage, prepared.totalCopper)
end

-- `committing` tells check D1 to ask whether the house is ready before it sends a deal's bid.
function BBB:AHBuyCommit(request)
    if type(request) ~= "table" then return commitPress(self, request) end
    if request.readOnly == true then return false, "client_error" end
    request.committing = true
    -- Clears `committing` on every way out, an error included.
    local done, ok, why, detail = pcall(function()
        local a, b, c = commitPress(self, request)
        if a then fillStep.note(self, request) end
        return a, b, c
    end)
    request.committing = nil
    if not done then error(ok, 0) end
    return ok, why, detail
end

-- ── "Load page N" ───────────────────────────────────────────────────────────

local function readLoadedPage(itemId, page)
    local wanted = tonumber(itemId)
    local rows = {}
    if not wanted then return rows end
    local okCount, batch = pcall(_G.GetNumAuctionItems, "list")
    if not okCount then return rows end
    local numBatch = tonumber(batch) or 0
    local names = ownNames(BBB)
    for index = 1, numBatch do
        local entry = readLegacyAddressedRow(BBB, index)
        if entry and entry.itemId == wanted then
            entry.page = tonumber(page) or loadedPage or 0
            entry.bidOnly = entry.buyoutCopper <= 0
            entry.own = isOwnSeller(names, entry.seller)
            rows[#rows + 1] = entry
        end
    end
    return rows
end

-- Loads the page a listing is on. One press loads and the next one buys, from the rows this hands
-- to `onDone`; an index never outlives the page it was read on.
function BBB:AHBuyLoadPage(request)
    ensureRegistered(self)
    if type(request) ~= "table" then return false, "client_error" end
    local itemId = tonumber(request.itemId)
    local page = tonumber(request.page)
    if not itemId or not page or page < 0 or page ~= math.floor(page) then
        return false, "client_error"
    end
    -- It is a search like any other, so it uses the same budget and is refused during a scan.
    if callable(self.WorkflowSearchAllowed) then
        local okAllowed, allowed, why = pcall(self.WorkflowSearchAllowed, self)
        if okAllowed and allowed == false then return false, why or "throttled" end
    end
    if not callable(self.AHSearchItemName) or not callable(self.AHSearchQueryText) then
        return false, "unsupported_client"
    end
    local name = self:AHSearchItemName(itemId)
    if type(name) ~= "string" or name == "" then return false, "client_error" end
    local built = self:AHSearchQueryText(name)
    if type(built) ~= "table" then return false, "client_error" end

    local id, reason = self:AHRequest({
        band = "P0",
        family = "buy",
        name = built.text,
        exactMatch = built.exactMatch,
        page = page,
        issue = function(req)
            _G.QueryAuctionItems(req.name, nil, nil, req.page, nil, nil, false,
                req.exactMatch, nil)
        end,
        read = function()
            return readLoadedPage(itemId, page)
        end,
        onDone = function(ok, rows, why)
            if callable(request.onDone) then
                pcall(request.onDone, ok, rows, why)
            end
        end,
    })
    if id then return true, nil end
    return false, reason or "throttled"
end

-- ── Render state ────────────────────────────────────────────────────────────

-- A row that names no market counts as here.
local function pendingIsThisMarket(held, realmKey)
    local key = stand.named(held.realmFaction)
    return key == nil or realmKey == stand.anywhere or key == realmKey
end

-- The store and the lists are shared by the account, but only the character that bought can prove
-- it, from their own mailbox. A row that names no character counts as this one's.
local function pendingIsHere(held, realmKey, character)
    return pendingIsThisMarket(held, realmKey)
        and (held.character == nil or held.character == character)
end

--- Unconfirmed attempts, oldest first, as copies; those an error closed are left out. `opts.here`:
--- only this character's, the ones the player may lift here. `opts.market`: every character's at
--- this market, the ones that hold a task.
function BBB:AHBuyPending(opts)
    local out = {}
    local rows = pendingRowsIfAny(self)
    if type(rows) ~= "table" then return out end
    local here = type(opts) == "table" and opts.here == true
    local market = type(opts) == "table" and opts.market == true
    local realmKey, character
    if here or market then
        local key, unnamed = stand.key(self)
        realmKey = unnamed and stand.anywhere or key
        local who = BBB:GetPlayerName()
        character = type(who) == "string" and who or nil
    end
    for _, held in ipairs(rows) do
        if type(held) == "table" and not held.failedOnError
            and (not here or pendingIsHere(held, realmKey, character))
            and (not market or pendingIsThisMarket(held, realmKey)) then
            local copy = {}
            for key, value in pairs(held) do copy[key] = value end
            out[#out + 1] = copy
        end
    end
    return out
end

-- `unconfirmed` comes first, because a held task must not offer Buy next again. Another character's
-- attempt at this market holds it too, but only that character can lift it.
function BBB:AHBuyRenderState(taskUid, opts)
    if type(taskUid) ~= "string" or taskUid == "" then return "idle" end
    for _, held in ipairs(self:AHBuyPending({ market = true })) do
        if held.taskUid == taskUid then return "unconfirmed" end
    end
    if type(opts) == "table" and opts.searched == true then return "active" end
    return "selected"
end

-- For the press after the player checked the mail. Answers whether the attempt was found and
-- lifted.
function BBB:AHBuyAcknowledgeUnconfirmed(attemptKey)
    if type(attemptKey) ~= "string" then return false end
    local rows = pendingRowsIfAny(self)
    if type(rows) ~= "table" then return false end
    for index = #rows, 1, -1 do
        local held = rows[index]
        if type(held) == "table" and held.attemptKey == attemptKey then
            table.remove(rows, index)
            return true
        end
    end
    return false
end

-- ── The deferred confirmation ───────────────────────────────────────────────
--
-- The legacy house rarely proves a purchase at once; the buyer's invoice does it later. It is
-- matched by name, count and `bid`, the price paid. Never use `buyout`, which holds the count for a
-- stackable on the modern house. Mail.lua asks `BBB:AHBuyClaimsInvoice` before it books an invoice,
-- so each one is booked once.

-- A character no client text contains, so two different mails can never join to the same key.
local INVOICE_KEY_SEPARATOR = "\30"

local invoiceReads = 0
local invoiceMatches = 0
local invoiceFaults = 0
local invoiceApi = "unread"
local invoiceFrame = nil

-- The sweep here and Mail.lua both walk the inbox on one MAIL_INBOX_UPDATE; a mail gets the same
-- answer from both.
local inboxRead = {}

-- ── The claims (`db.global.shopping.claims`) ────────────────────────────────
--
-- - `consumed`: invoices already booked. `digest` keeps the mail's text out of the saved file, and
--   a mail's index is never stored because it shifts when another mail is taken.
-- - `booked`: purchases booked from their own window, whose invoice is still to come.
--   `buyoutCopper` is the total paid, compared with the invoice's `bid`. Where it comes in several
--   letters of `room` units, `count` and `buyoutCopper` are what is still to come (`stand.fits`).
local function claimTables(self)
    local store = shoppingStore(self)
    if not store then return nil, nil end
    if type(store.claims) ~= "table" then store.claims = {} end
    local claims = store.claims
    if type(claims.consumed) ~= "table" then claims.consumed = {} end
    if type(claims.booked) ~= "table" then claims.booked = {} end
    return claims.consumed, claims.booked
end

local function pruneClaims(rows, now)
    -- `StoredBound`, because on some clients `math.max(0, nan)` is 0: that would drop every claim
    -- and book purchases twice.
    local retention = math.max(0,
        BBB.StoredBound(BBB.AH_BUY_CLAIM_RETENTION, 31 * 24 * 60 * 60))
    for index = #rows, 1, -1 do
        local row = rows[index]
        local at = type(row) == "table" and tonumber(row.at) or nil
        if type(row) ~= "table" or (now and at and (now - at) > retention) then
            table.remove(rows, index)
        end
    end
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.AH_BUY_CLAIMS_MAX, 1000)))
    while #rows > cap do table.remove(rows, 1) end
end

-- Two hashes with primes below 2^31, so every step is exact in a double and gives the same text on
-- every client. `%x` would not.
local function digestOf(text)
    local a, b = 0, 0
    for index = 1, #text do
        local byte = string.byte(text, index)
        a = (a * 31 + byte) % 2147483647
        b = (b * 37 + byte) % 2147483629
    end
    return tostring(a) .. ":" .. tostring(b)
end

-- When the mail expires. That moment is fixed while `daysLeft` counts down, so it is the same at
-- every read.
local function invoiceExpiry(now, daysLeft)
    local days = tonumber(daysLeft)
    if not now or not days or days ~= days or days < 0 or days >= math.huge then
        return nil
    end
    return now + math.floor(days * 86400)
end

-- Whether a mail was sent early enough to belong to a purchase made at `at`. Without this a booked
-- purchase would claim any later invoice that looks the same. A missing date matches, because
-- booking once is safer than twice.
local function sentForBooking(at, expiry)
    at = tonumber(at)
    if at == nil or expiry == nil then return true end
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local window = math.max(0,
        BBB.StoredBound(BBB.AH_BUY_INVOICE_MATCH_WINDOW, 48 * 60 * 60))
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    return expiry - lifetime <= at + window + tolerance
end

-- The same for an older mail: one sent well before the purchase is not its invoice.
local function sentAfterBooking(at, expiry)
    at = tonumber(at)
    if at == nil or expiry == nil then return true end
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local window = math.max(0,
        BBB.StoredBound(BBB.AH_BUY_INVOICE_MATCH_WINDOW, 48 * 60 * 60))
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    return expiry - lifetime >= at - window - tolerance
end

-- Stricter than `sentAfterBooking`, because the wrong invoice here credits units nobody bought,
-- while a missed one costs the player only a press.
local function sentSinceAttempt(at, expiry)
    at = tonumber(at)
    if at == nil or expiry == nil then return true end
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    return expiry - lifetime >= at - tolerance
end

-- Whether a stored claim and a mail are the same: same text, expiry within the tolerance, same
-- mailbox. A field either side lacks counts as a match. One whose letter has left (`gone`) answers no
-- other with goods in it.
local function markAnswers(row, mail, tolerance)
    if type(row) ~= "table" or row.digest ~= mail.digest or (row.gone and not mail.empty) then
        return false
    end
    local key = stand.named(row.realmFaction)
    if key ~= nil and mail.realmKey ~= nil and mail.realmKey ~= stand.anywhere
        and key ~= mail.realmKey
        and not stand.sameHouse(key, mail.realmKey, row.character, mail.character) then
        return false
    end
    if row.character ~= nil and mail.character ~= nil and row.character ~= mail.character then
        return false
    end
    local held = tonumber(row.expiry)
    if held == nil then return sentForBooking(row.at, mail.expiry) end
    return mail.expiry == nil or math.abs(held - mail.expiry) <= tolerance
end

-- The claim nearest to this mail's expiry. A claim answers one mail in each inbox read (`used`), so
-- the invoices of two identical purchases are not both taken for one. `peek` only looks.
local function consumedMark(self, mail, used, peek)
    local consumed = claimTables(self)
    if not consumed then return nil end
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    local best, bestGap
    for _, row in ipairs(consumed) do
        if not used[row] and markAnswers(row, mail, tolerance) then
            local held = tonumber(row.expiry)
            local gap = (held and mail.expiry) and math.abs(held - mail.expiry) or math.huge
            if best == nil or gap < bestGap then best, bestGap = row, gap end
        end
    end
    if best and not peek then used[best] = true end
    return best
end

-- `part`: one of several letters of its purchase.
local function markConsumed(self, mail, now, boughtAt, part)
    local consumed = claimTables(self)
    if not consumed then return nil end
    local row = {
        digest = mail.digest,
        expiry = mail.expiry,
        realmFaction = mail.realmKey ~= stand.anywhere and mail.realmKey or nil,
        character = mail.character,
        at = now,
        boughtAt = tonumber(boughtAt),
        part = part or nil,
    }
    if mail.realmKey == stand.anywhere then stand.unkeyed[row] = true end
    consumed[#consumed + 1] = row
    pruneClaims(consumed, now)
    return row
end

rememberBooked = function(self, row, now)
    local _, booked = claimTables(self)
    if not booked then return end
    booked[#booked + 1] = row
    pruneClaims(booked, now)
end

-- A purchase booked before the client knew the item's name (`claim`) is told by its id's name now,
-- which a version's name holds too. Still without one any item matches: once is safer than twice.
local function sameItem(held, cells, claim)
    if held.itemName ~= nil then
        return held.itemName == cells.itemName
            or (held.baseName ~= nil and held.baseName == cells.itemName)
    end
    if not claim then return false end
    local name = clientItemName(BBB, held.itemId)
    return name == nil or cells.itemName:find(name, 1, true) ~= nil
end

-- Seconds between when `held` was bought and when the mail was sent, or nil where the mail cannot
-- be its invoice: item, count, price paid, character and market must agree, and the dates must fit.
-- `claim` also accepts the same house under another realm's name, and like `parts` a letter that
-- brings a part of it.
local function invoiceGap(held, cells, expiry, notBefore, claim, parts)
    if type(held) ~= "table" or not sameItem(held, cells, claim) then return nil end
    local fits, part = stand.fits(held, cells.count, cells.paid)
    if not fits or (part and not claim and not parts)
        or not (pendingIsHere(held, cells.realmKey, cells.who) or (claim and stand.sameHouse(
            stand.named(held.realmFaction), cells.realmKey, held.character, cells.who)))
        or not sentForBooking(held.at, expiry) or not notBefore(held.at, expiry) then
        return nil
    end
    local at = tonumber(held.at)
    if at == nil or expiry == nil then return math.huge end
    return math.abs(expiry - BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
        - at)
end

-- Takes the purchase made nearest to when the mail was sent, so identical purchases a day apart
-- each keep their own invoice. `peek` leaves it on the list. The second answer is `markConsumed`'s
-- `part`.
local function takeBooked(self, cells, expiry, peek)
    local _, booked = claimTables(self)
    if not booked then return false end
    pruneClaims(booked, cells.now)
    local best, bestGap
    for index, held in ipairs(booked) do
        local gap = invoiceGap(held, cells, expiry, sentAfterBooking, true)
        if gap and (best == nil or gap < bestGap) then best, bestGap = index, gap end
    end
    if best == nil then return false end
    local held = booked[best]
    if peek then return held end
    return held, select(2, stand.spend(booked, held, cells))
end

-- Nil where a part is missing, since a shorter key would match every mail that lacks it. Identical
-- mails share a key; their expiry and their place in the inbox tell them apart.
local function invoiceKey(sender, subject, itemName, count, paid)
    if type(sender) ~= "string" or sender == "" then return nil end
    if type(subject) ~= "string" or subject == "" then return nil end
    if type(itemName) ~= "string" or itemName == "" then return nil end
    local S = INVOICE_KEY_SEPARATOR
    return sender .. S .. subject .. S .. itemName .. S
        .. tostring(count) .. S .. tostring(paid)
end

-- `invoiceApi` reports only a fault of the client; a mail without an invoice is not one.
-- `playerName` in the invoice is another player, so it is never kept.
local function readInvoice(index)
    local invoice, fault = BBB.ReadInboxInvoice(index)
    if fault == "absent" or fault == "not_callable" or fault == "raised" then
        invoiceApi = fault
        return nil
    end
    invoiceApi = "present"
    if not invoice then return nil end
    return invoice.invoiceType, invoice.itemName, invoice.count, invoice.bid
end

-- Whether the ledger already booked this mail as a purchase; confirming an attempt from it would
-- book it twice.
local function ledgerHoldsMail(self, itemName, count, paid, expiry, before, nearerThan)
    if not callable(self.LedgerHoldsBuyerInvoice) then return false end
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    local ok, held = pcall(self.LedgerHoldsBuyerInvoice, self, {
        itemName = itemName,
        count = count,
        bidCopper = paid,
        expiryEpoch = expiry,
        bookedBefore = before,
        expiryTolerance = nearerThan and math.min(tolerance, nearerThan - 1) or tolerance,
    })
    return ok and held == true
end

local function livePending(self, now)
    local rows = pendingRowsIfAny(self)
    if type(rows) ~= "table" then return nil end
    -- Without a clock, nothing tells a purchase made just now from one made last month, and neither
    -- the receipt nor the ledger would accept it.
    if not now then return nil end
    local window = math.max(0, tonumber(BBB.AH_BUY_INVOICE_MATCH_WINDOW) or 48 * 60 * 60)
    for index = #rows, 1, -1 do
        local held = rows[index]
        local at = type(held) == "table" and tonumber(held.at) or nil
        if type(held) ~= "table" or (at and (now - at) > window) then
            table.remove(rows, index)
        end
    end
    return rows
end

-- Two versions of an item share one base name. If the invoice carries only that and could belong to
-- two lines, it confirms neither.
local function sharedBaseName(rows, held, cells, expiry)
    if held.itemName == cells.itemName then return false end
    for _, other in ipairs(rows) do
        if other ~= held and type(other) == "table" and other.taskUid ~= held.taskUid
            and invoiceGap(other, cells, expiry, sentSinceAttempt) then
            return true
        end
    end
    return false
end

-- The attempt made nearest to when the mail was sent, unless the ledger already holds that mail.
-- `peek` skips the ledger, and also finds one this may be a letter of (`stand.prove`).
local function matchPending(self, cells, expiry, peek)
    local rows = livePending(self, cells.now)
    if not rows then return nil, nil end
    local best, bestGap
    for index = 1, #rows do
        local gap = invoiceGap(rows[index], cells, expiry, sentSinceAttempt, nil, peek)
        if gap and (best == nil or gap < bestGap) then best, bestGap = index, gap end
    end
    if best == nil then return nil, nil end
    if sharedBaseName(rows, rows[best], cells, expiry) then return nil, nil end
    -- Asked last, because it walks the ledger's store.
    if not peek and ledgerHoldsMail(self, cells.itemName, cells.count, cells.paid, expiry) then
        return nil, nil
    end
    return rows[best], best
end

-- Answers whether the ledger holds it now; where not, its invoices are left to the mail code.
local function confirmFromInvoice(self, held, index)
    local rows = pendingRowsIfAny(self)
    if type(rows) == "table" and rows[index] == held then table.remove(rows, index) end
    local count, paid = tonumber(held.count), tonumber(held.buyoutCopper)
    -- The goods are in this mailbox, so they no longer count as still to be bought.
    if callable(self.BoughtProved) then pcall(self.BoughtProved, self, held.itemId, count) end

    if held.lane == "local" then
        if callable(self.ShoppingLocalRecordBought) then
            pcall(self.ShoppingLocalRecordBought, self, held.taskUid, count)
        end
        if callable(self.WatchDealBought) and type(held.taskUid) == "string" then
            pcall(self.WatchDealBought, self, held.taskUid, count)
        end
    else
        -- The count is the invoice's, never a change in the bags.
        local total, before = bookProgress(self, held.taskUid, held.taskRevision, count)
        receipt(self, "action_result_observed", {
            planSequence = held.planSequence,
            taskUid = held.taskUid,
            taskRevision = held.taskRevision,
            deviceRef = held.deviceRef,
            accountGeneration = held.accountGeneration,
            payload = { result = "confirmed", progress = { qty = total } },
        })
        completeIfReached(self, held, held.requestedQty, total, before)
    end

    if callable(self.RecordLedgerObservation) then
        return ledgerStored(self, {
            basis = "client_event",
            itemId = held.itemId,
            itemName = held.itemName,
            qty = count,
            totalCopper = paid,
            -- Only where the division is exact: a rounded unit price is a figure nobody saw.
            unitCopper = (count > 0 and paid % count == 0) and (paid / count) or nil,
            press = held.press,
        })
    end
    return true
end

-- Both walks of one MAIL_INBOX_UPDATE share a read; a new frame or another inbox size starts a new
-- one.
local function freshRead(key)
    return { key = key, used = {}, assigned = {}, cursor = {} }
end

local function currentRead()
    local frame = BBB.PlainValue(BBB.ClientCall(_G.GetTime))
    local ok, size = BBB.ClientCallAll(_G.GetInboxNumItems)
    local key = tostring(frame) .. INVOICE_KEY_SEPARATOR .. tostring(ok and BBB.PlainValue(size) or nil)
    if inboxRead.key ~= key then inboxRead = freshRead(key) end
    return inboxRead
end

function stand.invoiceHeader(index)
    local ok, silent, _, _, sender, subject, _, _, days, count, _, _, _, _, _, hidden = BBB.InboxHeader(index)
    return ok and not silent and not hidden, sender, subject, days, count
end

-- A take settles one sender and subject. A missing price on an unrelated letter says nothing about it.
local function inboxCensus(now, family)
    local ok, rawNum, total = BBB.ClientCallAll(_G.GetInboxNumItems)
    local n = ok and tonumber(BBB.PlainValue(rawNum)) or nil
    if not n or n < 0 or n ~= math.floor(n) or n == math.huge then return nil, false end
    local cut = (tonumber(BBB.PlainValue(total)) or n) > n
    local readable = BBB.MailFieldsReadable(total)
    if n == 0 then return nil, readable, cut end
    local walk = math.min(math.floor(n),
        math.max(0, BBB.StoredBound(BBB.MAIL_MAX_MAILS, 100)))
    local census = {}
    for i = 1, walk do
        local headerOk, sender, subject, daysLeft, attached = stand.invoiceHeader(i)
        local relevant = not family or type(sender) ~= "string" or type(subject) ~= "string" or sender == "" or subject == ""
            or family == digestOf(sender .. INVOICE_KEY_SEPARATOR .. subject)
        local invoice, fault
        if relevant and headerOk and callable(BBB.ReadInboxInvoice) then
            invoice, fault = BBB.ReadInboxInvoice(i)
        end
        if relevant and not invoice and fault ~= "no_invoice" then readable = false end
        if type(invoice) == "table" and invoice.invoiceType == "buyer" then
            local count, paid = tonumber(invoice.count), tonumber(invoice.bid)
            local key = count and paid
                and invoiceKey(sender, subject, invoice.itemName, count, paid)
            if key then
                local S = INVOICE_KEY_SEPARATOR
                census[#census + 1] = { index = i, digest = digestOf(key),
                    itemName = invoice.itemName, count = count, paid = paid,
                    empty = (tonumber(attached) or 0) < 1,
                    reading = tonumber(daysLeft), expiry = invoiceExpiry(now, daysLeft),
                    mailCells = tostring(invoice.buyout) .. S .. tostring(invoice.deposit)
                        .. S .. tostring(invoice.consignment) }
            else
                readable = false
            end
        end
    end
    return census, readable and walk == n, cut
end

-- Mail.lua's question carries no index. Identical mails are handed out in inbox order, each after
-- the last one, starting over at the end.
local function locateMail(read, digest, reading, index)
    if index then
        for _, entry in ipairs(read.census) do
            if entry.index == index and entry.digest == digest then return entry end
        end
        return nil
    end
    if reading == nil or reading ~= reading then return nil end
    local cursors = read.cursor[digest] or {}
    read.cursor[digest] = cursors
    local after, first = cursors[reading] or 0, nil
    for _, entry in ipairs(read.census) do
        if entry.digest == digest and entry.reading == reading then
            first = first or entry
            if entry.index > after then
                cursors[reading] = entry.index
                return entry
            end
        end
    end
    if first then cursors[reading] = first.index end
    return first
end

-- For a mail the open inbox does not show, whose goods may be taken by now. A claim that is taken or
-- written here is spent for the rest of the read.
local function claimMail(self, used, cells, expiry, claimsOnly)
    local mail = { digest = cells.digest, expiry = expiry, realmKey = cells.realmKey,
        character = cells.who, empty = true }
    if not claimsOnly and consumedMark(self, mail, used) then return true end
    local booking, part = takeBooked(self, cells, expiry)
    if booking then
        local row = markConsumed(self, mail, cells.now, booking.at, part)
        if row then used[row] = true end
        return true
    end
    local held, index = matchPending(self, cells, expiry)
    if held then
        invoiceMatches = invoiceMatches + 1
        if not confirmFromInvoice(self, held, index) then return false end
        local row = markConsumed(self, mail, cells.now, held.at)
        if row then used[row] = true end
        return true
    end
    return false
end

-- Pairs each claim with the nearest mail, closest first; no mail and no claim is used twice. On a
-- tie the later mail wins, then the older claim.
local function bindNearest(read, options, take)
    table.sort(options, function(a, b)
        if a.gap ~= b.gap then return a.gap < b.gap end
        if a.entry.index ~= b.entry.index then return a.entry.index > b.entry.index end
        return a.order < b.order
    end)
    local taken = {}
    for _, option in ipairs(options) do
        if read.assigned[option.entry.index] == nil and not taken[option.row] then
            taken[option.row] = true
            read.assigned[option.entry.index] = true
            take(option)
        end
    end
    return taken
end

-- Only invoices with the same expiry are interchangeable to the ledger.
local function claimsLast(read, digest)
    local groups, keys = {}, {}
    for _, entry in ipairs(read.census) do
        if entry.digest == digest and entry.expiry then
            local key = entry.mailCells .. INVOICE_KEY_SEPARATOR
                .. tostring(entry.expiry)
            if not groups[key] then
                groups[key] = {}
                keys[#keys + 1] = key
            end
            groups[key][#groups[key] + 1] = entry
        end
    end
    for _, key in ipairs(keys) do
        local group, claimed = groups[key], 0
        for _, entry in ipairs(group) do
            if read.assigned[entry.index] then claimed = claimed + 1 end
        end
        for position, entry in ipairs(group) do
            read.assigned[entry.index] = position > #group - claimed
        end
    end
end

-- Of all identical mails at once, or an older purchase that Mail.lua already booked could take a later
-- one's claim, those that the claims answer: invoices already booked, then the letters of booked
-- purchases. Answers the mails left over.
function stand.claimed(self, read, cells)
    local twins = {}
    for _, entry in ipairs(read.census) do
        if entry.digest == cells.digest and read.assigned[entry.index] == nil then
            twins[#twins + 1] = entry
        end
    end
    local consumed, booked = claimTables(self)
    if not consumed then return twins end
    local tolerance = math.max(0,
        BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local options = {}
    for _, entry in ipairs(twins) do
        local mail = stand.mail(cells, entry)
        for order, row in ipairs(consumed) do
            if not read.used[row] and markAnswers(row, mail, tolerance) then
                local held = tonumber(row.expiry)
                local bought = tonumber(row.boughtAt)
                local gap = math.huge
                if bought and entry.expiry then
                    gap = math.abs(entry.expiry - lifetime - bought)
                elseif held and entry.expiry then
                    gap = math.abs(held - entry.expiry)
                end
                -- An emptied letter leaves the claims that still wait to its twins.
                options[#options + 1] = { entry = entry, row = row, order = order,
                    gap = row.gone and -1 or gap }
            end
        end
    end
    bindNearest(read, options, function(option)
        read.used[option.row], option.entry.claim = true, option.row
    end)

    pruneClaims(booked, cells.now)
    -- One purchase may have several letters alike, and a pass gives it one of them.
    local more
    repeat
        more, options = false, {}
        for _, entry in ipairs(twins) do
            if read.assigned[entry.index] == nil then
                for order, held in ipairs(booked) do
                    local gap = invoiceGap(held, cells, entry.expiry, sentAfterBooking, true)
                    if gap then
                        options[#options + 1] = { entry = entry, row = held, order = order,
                            gap = gap }
                    end
                end
            end
        end
        bindNearest(read, options, function(option)
            -- A hand purchase can leave before our letter arrives. Keep our booking for another
            -- pass if the older letter's own receipt fits its send time better.
            local entry, at = option.entry, tonumber(option.row.at)
            if entry.expiry and at and entry.expiry - lifetime < at
                and ledgerHoldsMail(self, cells.itemName, cells.count, cells.paid,
                    entry.expiry, at, option.gap) then
                read.assigned[entry.index], more = false, true
                return
            end
            local rest, part = stand.spend(booked, option.row, cells)
            more = more or rest
            stand.taken(self, read, cells, option.entry, option.row.at, part)
        end)
    until not more
    local left = {}
    for _, entry in ipairs(twins) do
        if read.assigned[entry.index] == nil then left[#left + 1] = entry end
    end
    return left
end

function stand.mail(cells, entry)
    return { digest = entry.digest, expiry = entry.expiry, realmKey = cells.realmKey,
        character = cells.who, empty = entry.empty }
end

function stand.taken(self, read, cells, entry, boughtAt, part)
    local row = markConsumed(self, stand.mail(cells, entry), cells.now, boughtAt, part)
    if row then read.used[row], entry.claim = true, row end
    read.assigned[entry.index] = true
end

function stand.cells(cells, entry)
    return { digest = entry.digest, itemName = entry.itemName, count = entry.count,
        paid = entry.paid, now = cells.now, realmKey = cells.realmKey, who = cells.who }
end

-- The letters that bring all of the open attempt `held`, or nil. One of them proves nothing: another
-- purchase of as many units at that price reads the same.
function stand.letters(self, read, held, cells)
    local rest, set, taken = {}, {}, {}
    for key, value in pairs(held) do rest[key] = value end
    rest.whole, rest.total = tonumber(held.count), tonumber(held.buyoutCopper)
    if stand.unkeyed[held] then stand.unkeyed[rest] = true end
    repeat
        local best, bestGap
        for _, entry in ipairs(read.census) do
            if not taken[entry] and read.assigned[entry.index] == nil then
                local gap = invoiceGap(rest, stand.cells(cells, entry), entry.expiry,
                    sentSinceAttempt, nil, true)
                if gap and (best == nil or gap <= bestGap) then best, bestGap = entry, gap end
            end
        end
        if best == nil or ledgerHoldsMail(self, best.itemName, best.count, best.paid, best.expiry) then
            return nil
        end
        taken[best], set[#set + 1] = true, best
        rest.count, rest.buyoutCopper = rest.count - best.count, rest.buyoutCopper - best.paid
    until rest.count <= 0
    return rest.buyoutCopper == 0 and set or nil
end

-- Books the open attempts whose letters are all here, `cells` among them.
function stand.prove(self, read, cells, rows)
    local others = {}
    for index = #rows, 1, -1 do
        local held = rows[index]
        if sameItem(held, cells) and select(2, stand.fits(held, cells.count, cells.paid)) then
            -- What a claim answers proves nothing more.
            for _, entry in ipairs(read.census) do
                if entry.itemName == cells.itemName and entry.digest ~= cells.digest then
                    others[entry.digest] = stand.cells(cells, entry)
                    stand.claimed(self, read, others[entry.digest])
                end
            end
            local set = stand.letters(self, read, held, cells)
            if set then
                invoiceMatches = invoiceMatches + 1
                local booked = confirmFromInvoice(self, held, index)
                for _, entry in ipairs(set) do
                    if booked then
                        stand.taken(self, read, cells, entry, held.at, true)
                    else
                        read.assigned[entry.index] = false
                    end
                end
            end
        end
    end
    return others
end

-- Then the open attempts, which the ledger must still allow.
local function assignTwins(self, read, cells)
    local twins = stand.claimed(self, read, cells)
    local rows, others = livePending(self, cells.now), {}
    if rows then
        local options = {}
        for _, entry in ipairs(twins) do
            local open
            for order, held in ipairs(rows) do
                local gap = invoiceGap(held, cells, entry.expiry, sentSinceAttempt)
                if gap and sharedBaseName(rows, held, cells, entry.expiry) then gap = nil end
                if gap and open == nil then
                    open = not ledgerHoldsMail(self, cells.itemName, cells.count,
                        cells.paid, entry.expiry)
                end
                if gap and open then
                    options[#options + 1] = { entry = entry, row = held, order = order,
                        gap = gap }
                end
            end
        end
        bindNearest(read, options, function(option)
            invoiceMatches = invoiceMatches + 1
            for index, held in ipairs(rows) do
                if held == option.row then
                    if confirmFromInvoice(self, held, index) then
                        stand.taken(self, read, cells, option.entry, held.at)
                    else
                        read.assigned[option.entry.index] = false
                    end
                    break
                end
            end
        end)
        others = stand.prove(self, read, cells, rows)
    end

    for _, entry in ipairs(twins) do
        if read.assigned[entry.index] == nil then read.assigned[entry.index] = false end
    end
    claimsLast(read, cells.digest)
    -- A letter taken as proof may have twins, and is given its place among them before it is asked of.
    for _, other in pairs(others) do
        for _, entry in ipairs(read.census) do
            if entry.digest == other.digest and read.assigned[entry.index] == nil then
                assignTwins(self, read, other)
                break
            end
        end
        claimsLast(read, other.digest)
    end
end

-- The invoice of an attempt still in its window is here before the client's answer: the window closes
-- now, so that the mail proves it and nothing heard later books it again.
local function closeForMail(self, cells, expiry)
    local row = attempt
    if row == nil or row.done or not sentSinceAttempt(row.at, expiry)
        or (row.itemName ~= nil and row.itemName ~= cells.itemName and row.baseName ~= cells.itemName)
        or not stand.fits({ itemId = row.itemId, count = row.count, buyoutCopper = row.totalCopper },
            cells.count, cells.paid) then
        return
    end
    settleAttempt(self)
end

-- Whether a buyer invoice is ours: already booked, belonging to a purchase booked from its window,
-- or proving an open attempt, which is then booked now. A mail the open inbox does not show is
-- answered by any claim that fits, because booking once is safer than twice. `used` holds the
-- claims spent by a pass over such mails; `claimsOnly` leaves the already booked invoices out of
-- the question.
local function claimInvoice(self, invoiceType, sender, subject, itemName, count, paid,
                            daysLeft, index, used, claimsOnly)
    if invoiceType ~= "buyer" then return false end
    count, paid = tonumber(count), tonumber(paid)
    if not count or not paid then return false end
    local key = invoiceKey(sender, subject, itemName, count, paid)
    if not key then return false end

    local realmKey, unnamed = stand.key(self)
    local who = BBB:GetPlayerName()
    who = type(who) == "string" and who or nil
    local okNow, now = guarded(self.ServerNow, self)
    now = (okNow and type(now) == "number" and now > 0) and math.floor(now) or nil

    local cells = { digest = digestOf(key), itemName = itemName, count = count, paid = paid,
        now = now, realmKey = unnamed and stand.anywhere or realmKey, who = who }
    local expiry = invoiceExpiry(now, daysLeft)
    closeForMail(self, cells, expiry)
    local mail = { digest = cells.digest, expiry = expiry, realmKey = cells.realmKey,
        character = who, empty = true }
    -- Nothing could own it, so the inbox is not read a second time.
    if (claimsOnly or not consumedMark(self, mail, used or {}, true))
        and not takeBooked(self, cells, expiry, true)
        and not matchPending(self, cells, expiry, true)
    then
        return false
    end
    if used or claimsOnly then return claimMail(self, used or {}, cells, expiry, claimsOnly) end

    local read = currentRead()
    if read.census == nil then read.census = inboxCensus(now) or false end
    local reading = tonumber(daysLeft)
    local entry = read.census and locateMail(read, cells.digest, reading, index)
    if not entry and read.census then
        -- The inbox changed within this frame.
        local fresh = freshRead(read.key)
        fresh.census = inboxCensus(now) or false
        entry = fresh.census and locateMail(fresh, cells.digest, reading, index)
        if entry then inboxRead, read = fresh, fresh end
    end
    if entry then
        if read.assigned[entry.index] == nil then assignTwins(self, read, cells) end
        -- claimsLast orders indistinguishable invoices for the ledger. A take names the actual
        -- letter, which may precede an empty twin still listed under the same header.
        if index then return entry.claim ~= nil, entry.claim end
        return read.assigned[entry.index] == true
    end
    return claimMail(self, {}, cells, expiry)
end

--- Asked by the mail code before it books a buyer invoice: true means that it must not. `bid` is
--- the amount paid and `daysLeft` the mail header's. `used` and `claimsOnly` are explained at
--- `claimInvoice`. Never raises.
function BBB:AHBuyClaimsInvoice(invoice)
    if type(invoice) ~= "table" then return false end
    local used = type(invoice.used) == "table" and invoice.used or nil
    local ok, claimed = pcall(claimInvoice, self, invoice.invoiceType, invoice.sender,
        invoice.subject, invoice.itemName, invoice.count, invoice.bid, invoice.daysLeft, nil,
        used, invoice.claimsOnly == true)
    return ok and claimed == true
end

--- The claim to retire when this letter leaves, and the invoice quantity, even for a purchase
--- made by hand. The player may take only some of its stacks this visit.
function BBB:AHBuyOwnsLetter(index, listedAt, listedRemaining)
    local ok, sender, subject, daysLeft = stand.invoiceHeader(index)
    local invoiceType, itemName, count, paid = readInvoice(index)
    count, paid = tonumber(count), tonumber(paid)
    if not ok or invoiceType ~= "buyer" or not count or not paid then return nil end
    local claimed, ours, mark = pcall(claimInvoice, self, invoiceType, sender, subject, itemName, count, paid,
        daysLeft, index)
    if not claimed or not ours then return nil, count end
    local okNow, now = guarded(self.ServerNow, self)
    now = (okNow and type(now) == "number" and now > 0) and math.floor(now) or nil
    local expiry = invoiceExpiry(now, daysLeft)
    local realmKey, unnamed = stand.key(self)
    local who = BBB:GetPlayerName()
    local letter = { digest = digestOf(invoiceKey(sender, subject, itemName, count, paid)),
        family = digestOf(sender .. INVOICE_KEY_SEPARATOR .. subject),
        expiry = expiry, at = now, realmKey = unnamed and stand.anywhere or realmKey,
        character = type(who) == "string" and who or nil }
    mark = mark or consumedMark(self, letter, {}, true)
    if not mark then return nil, count end
    -- A frozen countdown can mimic a later purchase, but only a replacement gains time.
    local bought = tonumber(mark.boughtAt)
    if listedAt and bought and listedAt < bought then
        if not listedRemaining or not expiry or expiry - now <= listedRemaining + 1 then return nil, count end
    end
    letter.part = mark.part
    -- A matching hand purchase can stay visible after the claimed part has left.
    if mark.part then letter.visible = stand.alike(inboxRead.census, letter, now) end
    return letter, count
end

-- How many listed letters with goods in them read like this one, and with `now`, the time of the list, expire with it
-- too. Two readings of one expiry differ by up to five seconds, and a countdown can stand still in an open mailbox.
function stand.alike(census, letter, now)
    local n = 0
    for _, entry in ipairs(census or {}) do
        local off = now and letter.at and entry.expiry and letter.expiry and entry.expiry - letter.expiry
        if entry.digest == letter.digest and not entry.empty
            and (not off or math.abs(off) <= 5 or math.abs(off - (now - letter.at)) <= 1) then n = n + 1 end
    end
    return n
end

--- Which of the letters `AHBuyOwnsLetter` told of has left, or nil: the open inbox lists fewer like it, with
--- goods in them, than there are claims, or than expired with it at the click. Its claim then answers no later one, since
--- a second purchase soon after the first has the same words. One alone, because one letter has left and
--- the list may leave others out.
function BBB:AHBuyLetterLeft(letters)
    local consumed = claimTables(self)
    if type(letters) ~= "table" or not consumed then return nil end
    -- Read anew, because this frame's reading may be older than the take.
    local okNow, now = guarded(self.ServerNow, self)
    now = (okNow and type(now) == "number" and now > 0) and math.floor(now) or nil
    local census, readable, cut = inboxCensus(now, letters[1] and letters[1].family)
    if not readable then return nil end
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    -- One whose own date shows fewer comes first: another purchase at the same price stands in the same count.
    for turn = 1, 2 do
        for _, letter in ipairs(letters) do
            local claims = 0
            for _, row in ipairs(turn == 2 and consumed or {}) do
                if markAnswers(row, letter, tolerance) then claims = claims + 1 end
            end
            local missing
            if turn == 1 then
                missing = stand.alike(census, letter, now) < (letter.visible or 0)
            else
                missing = stand.alike(census, letter) < claims
            end
            local mark = missing and consumedMark(self, letter, {}, true) or nil
            if mark ~= nil and (mark.part or not cut) then
                mark.gone = true
                -- The others clicked beside it stand with one less. A later click may have counted without it already.
                for _, other in ipairs(letters) do
                    if other ~= letter and other.visible and stand.alike({ letter }, other, letter.at) > 0 then
                        other.visible = math.max(other.visible, letter.visible or 0) - 1
                    end
                end
                return letter
            end
        end
    end
    return nil
end

--- IdentityRepair.lua calls this once the upload realm is known. Rows of this session that named no
--- market get it now. Older rows under the `UnknownRealm` placeholder get it only where they are
--- surely this character's and an invoice could still match them. Answers how many rows changed.
function BBB:AHBuyRepairRealmRows(ctx)
    if type(ctx) ~= "table" or type(ctx.realmKey) ~= "string" then return 0 end
    local store = select(2, pcall(function() return self.db.global.shopping end))
    if type(store) ~= "table" then return 0 end
    local claims = type(store.claims) == "table" and store.claims or {}
    local window = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_MATCH_WINDOW, 48 * 60 * 60))
    local retention = math.max(0,
        BBB.StoredBound(BBB.AH_BUY_CLAIM_RETENTION, 31 * 24 * 60 * 60))
    local now = tonumber(ctx.now)
    local keyed = 0
    for name, rows in pairs({ pending = store.pending, booked = claims.booked,
        consumed = claims.consumed }) do
        -- A claim left under the placeholder would let the mail code book that purchase again.
        local reach = name == "pending" and window or retention
        if type(rows) == "table" then
            for _, row in ipairs(rows) do
                if type(row) == "table" then
                    local at = tonumber(row.at)
                    if ctx.legacy == true and stand.unkeyed[row] and row.realmFaction == nil then
                        row.realmFaction = ctx.realmKey
                        keyed = keyed + 1
                        stand.unkeyed[row] = nil
                    elseif ctx.legacy == true and row.realmFaction == ctx.placeholderRealmKey
                        and row.character == ctx.name and now and at and now - at <= reach
                        and ctx.nameDecidable then
                        row.realmFaction = ctx.realmKey
                        keyed = keyed + 1
                    end
                end
            end
        end
    end
    return keyed
end

local function sweepInvoices(self)
    local rows = pendingRowsIfAny(self)
    -- Only this character's own attempt at this market can be confirmed here. Without one the inbox
    -- is not read at all.
    if type(rows) ~= "table" or #rows == 0 then return end
    local okNow, now = guarded(self.ServerNow, self)
    now = (okNow and type(now) == "number" and now > 0) and math.floor(now) or nil
    if type(livePending(self, now)) ~= "table" then return end
    local key, unnamed = stand.key(self)
    local realmKey = unnamed and stand.anywhere or key
    local who = BBB:GetPlayerName()
    who = type(who) == "string" and who or nil
    local owed = false
    for _, held in ipairs(rows) do
        if type(held) == "table" and pendingIsHere(held, realmKey, who) then
            owed = true
            break
        end
    end
    if not owed then return end

    local ok, rawNum = BBB.ClientCallAll(_G.GetInboxNumItems)
    if not ok then return end
    local n = tonumber(BBB.PlainValue(rawNum))
    if not n or n ~= n or n < 1 then return end
    -- The same limit and fallback as Mail.lua, so both walks cover the same mails.
    local cap = math.max(0, BBB.StoredBound(BBB.MAIL_MAX_MAILS, 100))
    local walk = math.min(math.floor(n), cap)

    for i = 1, walk do
        if #rows == 0 then return end
        invoiceReads = invoiceReads + 1
        local headerOk, sender, subject, daysLeft = stand.invoiceHeader(i)
        local invoiceType, itemName, count, paid = readInvoice(i)
        -- Never `seller_temp_invoice` or a sale: only `buyer` is a purchase.
        if headerOk and invoiceType == "buyer" then
            claimInvoice(self, invoiceType, sender, subject, itemName, count, paid,
                daysLeft, i)
        end
    end
end

--- Needs no consent of its own, because what it finds is checked against consent where it is
--- recorded. A client without mail events wires nothing.
function BBB:InitAHBuyInvoices()
    if invoiceFrame == nil then
        if not callable(_G.CreateFrame) then return end
        local okFrame, frame = pcall(_G.CreateFrame, "Frame")
        if not okFrame or type(frame) ~= "table" then return end
        invoiceFrame = frame
    end
    local frame = invoiceFrame
    if not callable(frame.SetScript) or not callable(frame.RegisterEvent) then return end
    -- Registered again at every call, because disabling and enabling the addon drops registrations.
    pcall(frame.SetScript, frame, "OnEvent", function()
        -- An error here would reach the game's mail window, so it is caught and counted.
        local okSweep = pcall(sweepInvoices, BBB)
        if not okSweep then invoiceFaults = invoiceFaults + 1 end
    end)
    pcall(frame.RegisterEvent, frame, "MAIL_INBOX_UPDATE")
end

-- Counts only: no price, and nothing that names another player.
BBB._seams.AHBuyInvoiceState = function()
    -- Read directly, because `claimTables` creates what it does not find.
    local ok, store = pcall(function() return BBB.db.global.shopping end)
    local claims = ok and type(store) == "table" and type(store.claims) == "table"
        and store.claims or {}
    local consumed = type(claims.consumed) == "table" and claims.consumed or nil
    local booked = type(claims.booked) == "table" and claims.booked or nil
    return {
        armed = invoiceFrame ~= nil,
        api = invoiceApi,
        reads = invoiceReads,
        matches = invoiceMatches,
        faults = invoiceFaults,
        consumed = consumed and #consumed or 0,
        booked = booked and #booked or 0,
        windowSeconds = math.max(0,
            tonumber(BBB.AH_BUY_INVOICE_MATCH_WINDOW) or 48 * 60 * 60),
    }
end

function BBB:AHBuyState()
    local outstanding = nil
    if attempt and not attempt.done then
        outstanding = {
            attemptKey = attempt.attemptKey,
            taskUid = attempt.taskUid,
            count = attempt.count,
            totalCopper = attempt.totalCopper,
            moneyEvents = #attempt.deltas,
            commodity = attempt.commodity or false,
            signals = #attempt.signals,
        }
    end
    return {
        registered = self:ActionAdapter("buy") ~= nil,
        loadedPage = loadedPage,
        pageTracked = pageTracked,
        rowReads = rowReads,
        eligibleReads = eligibleReads,
        buyCalls = buyCalls,
        startCalls = startCalls,
        observing = attempt ~= nil and not attempt.done,
        observeArmed = observeArmed ~= nil,
        foreignRefusals = refusalWatch.foreign,
        attempt = outstanding,
        pending = #self:AHBuyPending(),
        outcome = lastOutcome and lastOutcome.outcome or nil,
        observeSeconds = math.max(0, tonumber(BBB.AH_BUY_OBSERVE_SECONDS) or 10),
        quoteWaitSeconds = math.max(0, tonumber(BBB.AH_BUY_QUOTE_WAIT_SECONDS) or 5),
        purchase = purchase ~= nil and {
            taskUid = purchase.taskUid,
            itemId = purchase.itemId,
            quantity = purchase.quantity,
            quoted = purchase.quote ~= nil,
        } or nil,
    }
end
