-- AHBuy.lua — the guided-buying core (spec 04 §9.4-9.8): the final live revalidation,
-- the commit on each generation (legacy `PlaceAuctionBid`, the modern item and commodity
-- lanes), the observation window that decides what happened, and the deferred
-- confirmation from buyer invoices.
--
-- One click, one purchase: everything happens inside the OnClick of a button the player
-- pressed, and a refusal at any check stops (no fall-through to another listing, no
-- substitution, no retry). A legacy index addresses a page, not a market, so a winner on
-- another page is refused with a "load page N" press; the legacy lane has no success
-- event, so its silence is `unknown`, never failure.
local ADDON_NAME, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────
-- Each is `X or default`, so a test can pin it and a second load keeps the first value.

-- How long the outcome window stays open after the protected call (§9.5: 10 s on every
-- lane): shorter reads a slow server as silence, longer attributes the next purchase to
-- this one.
BBB.AH_BUY_OBSERVE_SECONDS = BBB.AH_BUY_OBSERVE_SECONDS or 10

-- How long an attempt the client's error closed `failed` still listens for its own
-- completion (`watchLate`): a buyout queued behind an error that was not its own can
-- clear after the window, and a purchase nobody booked leaves its task offering it again.
BBB.AH_BUY_LATE_WATCH_SECONDS = BBB.AH_BUY_LATE_WATCH_SECONDS or 60

-- How long after a modern item purchase's call the game may name it refused for this addon
-- and still be taken as that call's refusal (Retail and WoW Forever, `refusalWatch.heard`),
-- as the post lane's AH_POST_REFUSAL_SECONDS.
BBB.AH_BUY_REFUSAL_SECONDS = BBB.AH_BUY_REFUSAL_SECONDS or 1

-- How many unconfirmed attempts the store carries (section 9.8's `pending`, 200).
-- The bound is what stops a legacy player who never opens their mailbox from
-- growing the saved file without limit.
BBB.AH_BUY_PENDING_MAX = BBB.AH_BUY_PENDING_MAX or 200

-- How many task rows the session accumulator `progress` keeps (§9.8). The oldest goes
-- first, never a row the resident plan still carries (`pruneProgress`); a plan admits at
-- most 200 action tasks (WorkflowPlan.lua's MAX_WORKFLOW_ACTION_TASKS), so one plan's
-- rows always fit under this bound.
BBB.AH_BUY_PROGRESS_MAX = BBB.AH_BUY_PROGRESS_MAX or 500

-- How long an outstanding attempt stays matchable against a buyer invoice (§9.5a's
-- `AHC_INVOICE_MATCH_WINDOW`, spelled in this file's namespace): 48 hours, because
-- proceeds are delayed at least an hour and a player who logs off after shopping
-- confirms on the next session.
BBB.AH_BUY_INVOICE_MATCH_WINDOW = BBB.AH_BUY_INVOICE_MATCH_WINDOW or 48 * 60 * 60

-- How long the lane remembers a buyer invoice it owns (`db.global.shopping.claims`):
-- the invoices it booked, and the purchases it booked whose invoice is still to
-- come. As long as an auction-house mail can sit unread (thirty days) and a day of
-- margin, because the mail lane asks about the same invoice on every inbox read
-- until the player takes it, and a forgotten claim is a purchase booked twice.
BBB.AH_BUY_CLAIM_RETENTION = BBB.AH_BUY_CLAIM_RETENTION or 31 * 24 * 60 * 60

-- How far apart two readings of ONE buyer invoice's expiry may fall and still be the
-- same mail (`markAnswers`). `daysLeft` is coarse, so a re-read drifts a little; a
-- separate purchase's invoice was sent at another time. Two of Mail.lua's 300-second
-- identity buckets: its own match adopts one bucket either side for the same drift.
BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE = BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE or 10 * 60

-- How long an auction-house mail sits before it expires: thirty days (the matrix,
-- section 5.3). A buyer invoice's expiry less this is when it was SENT, which is
-- what ties it to the purchase it confirms (`takeBooked`).
BBB.AH_BUY_INVOICE_LIFETIME = BBB.AH_BUY_INVOICE_LIFETIME or 30 * 24 * 60 * 60

-- Past `capMaxAgeSeconds` the confirm affordance needs a SECOND explicit press;
-- past this multiple of it the button disarms outright (section 9.6 check 8a).
BBB.AH_BUY_CAP_STALE_HARD_MULTIPLIER = BBB.AH_BUY_CAP_STALE_HARD_MULTIPLIER or 2

-- Past this multiple of the figure held for the item, a max price the player did not type
-- needs its own explicit press before it buys (check 8c). Three, the post lane's own
-- ceiling over its reference (AUCTIONING_DEFAULTS.ceilingPercent).
BBB.AH_BUY_CAP_HELD_MULTIPLIER = BBB.AH_BUY_CAP_HELD_MULTIPLIER or 3

-- A unit past this percent of the item's own held figure is dear, and a figure held longer
-- than this many seconds measures nothing (BBB:AHBuyDearLimit, Retail and WoW Forever).
BBB.AH_BUY_DEAR_PERCENT = BBB.AH_BUY_DEAR_PERCENT or 125
BBB.AH_BUY_HELD_FRESH_SECONDS = BBB.AH_BUY_HELD_FRESH_SECONDS or 24 * 60 * 60

-- One press buys a stackable of the player's own list where no unit of it is dear (Retail and
-- WoW Forever; UI/Shopping.lua's finish): the game's quote, at or under the total the press
-- showed, completes the purchase that press began. Off, every stackable takes two presses.
if BBB.AH_BUY_ONE_PRESS == nil then BBB.AH_BUY_ONE_PRESS = true end

-- The exact-integer bound every product formed here is guarded against, shared
-- with `AHSearch.lua` for the reason a second copy would be a second answer:
-- `cap * count` is compared against a total, and a product past 2^53 compares
-- wrongly rather than loudly.
BBB.MAX_EXACT_PRODUCT = BBB.MAX_EXACT_PRODUCT or 2 ^ 53

-- How long the lane waits for the server's quote after stage one before it gives
-- up and cancels (section 9.4 step 2's `AHC_QUOTE_WAIT`). A wait that never ended
-- would leave a purchase standing on the client with the surface armed over it.
BBB.AH_BUY_QUOTE_WAIT_SECONDS = BBB.AH_BUY_QUOTE_WAIT_SECONDS or 5

-- How many commodity result rows the quantity solve reads (section 9.4a's
-- `eligible` sum). Bounded for the same reason every other client walk in this
-- addon is: a market with ten thousand listings must not cost the player's frame.
BBB.AH_BUY_COMMODITY_MAX_ROWS = BBB.AH_BUY_COMMODITY_MAX_ROWS or 200

-- The four write calls, named once each. The arm token carries the name so the
-- `ADDON_ACTION_*` correlation can tell OUR refusal from another lane's, and
-- Bridge normalises both spellings on the way in.
local LEGACY_BUY_CALL = "PlaceAuctionBid"
local MODERN_BID_CALL = "PlaceBid"
local COMMODITY_START_CALL = "StartCommoditiesPurchase"
local COMMODITY_CONFIRM_CALL = "ConfirmCommoditiesPurchase"

-- ── Closed vocabularies ─────────────────────────────────────────────────────
--
-- Published as ARRAYS because the surfaces iterate them (the rule every other
-- vocabulary in this program follows). A word outside these sets is a sentence no
-- surface has.

local REFUSALS = {
    -- Checks 1 and 2: the plan is gone, expired, or the row was recompiled under
    -- the player.
    "plan_stale",
    -- Checks 3 and 3b: another realm-faction, or another character.
    "not_available_here",
    -- Check 4, in the three shapes the choke and the coordinator answer.
    "adapter_disabled", "adapter_unsupported", "ah_closed", "combat",
    "wrong_generation", "unsupported_client",
    -- Check 4's other half: the block the choke handed out is one the server
    -- compiled `blocked` (spec 04 section 5.4: no quantity, no cap, or a cap it
    -- could not resolve). It renders and it never arms.
    "not_buyable",
    -- Check 4a: the task's own key names a variant no read this lane makes can tell
    -- apart — the search's own word for the same fact.
    "item_key_ambiguous",
    -- Check 4b: the winner is on a page the client's frame is not holding.
    "wrong_page",
    -- Checks 5 and 6: the addressed row is not the row that was ranked.
    "listing_moved",
    -- Check 6b: the addressed row is the player's own listing.
    "own_auction_only",
    -- Check 7: legal, and it needs the player's explicit acknowledgement first.
    "over_delivery_unconfirmed",
    -- Checks 8, 8a and 9.
    "cap_exceeded", "cap_stale", "insufficient_funds",
    -- Check 8c: legal, and a max price far over the figure held for the item needs the
    -- player's explicit acknowledgement first.
    "cap_over_held",
    -- Check 10, the item lane's documented silent failure.
    "copper_precision_unsupported",
    -- Section 9.4a's quantity solve: nothing under the cap, and nothing left to
    -- buy on a task whose remainder is spent. `own_auction_only` above carries
    -- the third arm — every unit at or under the cap was the player's own.
    "over_cap_only", "nothing_remaining",
    -- The commodity two-stage's own four (section 9.4 steps 3, 5, 7, 8). Each
    -- names a fact the player has a different answer to: the client quoted
    -- nothing, the client is not ready yet, the server re-priced under them, or
    -- the quote they were looking at aged out.
    "quote_unavailable", "throttle_not_ready", "quote_changed", "quote_expired",
    -- Retail's answer to a self-found character's stage one in place of a quote: the
    -- auction house is not theirs to use (COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND).
    "self_found",
    -- The server quoted more than the client's search rows show N costing at or under
    -- the cap, and the lane has asked the client to read those rows again: the
    -- purchase stands, nothing is payable until they answer, and the press after
    -- that is judged against the rows they bring (section 9.4a).
    "listing_rechecking",
    -- The player asked to confirm a quantity the server never quoted, or to
    -- confirm with no purchase standing at all.
    "quantity_changed", "no_purchase_started",
    -- Another buy window (Blizzard's Buy Now, its dialog closing, another addon) took
    -- the client's one commodity purchase while ours stood, so ours ended uncancelled.
    "superseded",
    -- Section 9.7's all-protected case: the evidence queue is full of money rows
    -- and a new purchase would have nowhere to record itself.
    "receipt_queue_full",
    -- The last purchase's observation window is still open. The lane observes ONE
    -- attempt at a time, and the wire already names this state.
    "awaiting_client_confirmation",
    -- The cross-cutting rules (CONTEXT's adapter contract): a spent search budget
    -- or a sweep holding the slot.
    "throttled",
    -- A number this file may not compute exactly, a request with no row, or a
    -- block whose cap this build cannot read.
    "client_error",
    -- The local lane's own two (a line on the player's own shopping list): the line
    -- edited or removed under the armed press, and a line with no max price on it.
    "list_changed", "cap_missing",
    -- A deal line's own two (check D1): what a vendor pays for one cannot be read, or it no
    -- longer clears the minimum profit over the listing.
    "deal_unpriced", "deal_short",
}
BBB.AH_BUY_REFUSALS = REFUSALS

-- What the observation window can conclude. `unknown` is FIRST-CLASS, not a
-- failure: on the legacy lane it is the EXPECTED outcome, which is why section
-- 9.6's render state (d) exists at all.
BBB.AH_BUY_OUTCOMES = { "confirmed", "failed", "unknown" }

-- Why a `failed` outcome failed. `protection_refused` is the client refusing the
-- call; `purchase_failed` is the client ACCEPTING it and then saying the purchase
-- did not happen (the commodity lane's failure event, the item lane's auction-house
-- error). They are two words because they are two different next actions for the player.
BBB.AH_BUY_FAILURES = { "protection_refused", "purchase_failed" }

-- Section 9.6's four render states, in the order a task walks them.
BBB.AH_BUY_RENDER_STATES = { "idle", "selected", "active", "unconfirmed" }

-- The identity tuple check 6 compares, in the order it compares them. Named as
-- data so the diff panel and the check cannot come to disagree about which fields
-- make a listing the same listing.
-- `auctionId` is the modern lane's own half of the tuple and it compares only
-- where a row states one, so the legacy rows (which carry none) are unaffected:
-- one comparison, not two ladders.
local IDENTITY_FIELDS = {
    "itemId", "count", "buyoutCopper", "seller", "saleStatus", "auctionId",
}
BBB.AH_BUY_IDENTITY_FIELDS = IDENTITY_FIELDS

-- The bases of a line's max price that check 8c holds against the item's figure: every
-- one but the price the player typed (ShoppingLists.lua's BASES).
local HELD_CAP_BASES = { market = true, buyout = true, synced = true }

-- Where the bound is an offer (a line with no max price), a purchase past it is the
-- listing no longer being the one the pane showed, and is said so; past a fill the pane
-- showed, naming what moved from what it showed (`detail`, the refusal it stands for).
local OFFER_MOVED = { cap_exceeded = true, over_cap_only = true }
local FILL_MOVED = { maxTotal = "total", eligible = "quantity", quantity = "quantity" }
local function offerMoved(detail)
    local field = type(detail) == "table" and FILL_MOVED[detail.field] or nil
    if field == nil then return "listing_moved", { field = "offer" } end
    -- The quantity check states what the rows hold as `was` and the press's as `now`.
    if detail.field == "quantity" then
        return "listing_moved", { field = field, was = detail.now, now = detail.was }
    end
    return "listing_moved", { field = field, was = detail.was, now = detail.now }
end

-- A server quote past such a line's bound: against the fill's total where the pane showed
-- one (`standing.maxTotalCopper`), else the offer alone.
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

-- A protected read. Returns ok plus the first value, never a raise.
local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- The clients addon updates reach: the lane's newer guards stay off the Classic manifests.
local function updatedClient(self)
    local ok, version = guarded(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

-- The market the claim and pending rows record, GetRealmKey's shape. Where
-- IdentityRepair.lua supplies the realm keys (Retail and WoW Forever) only the upload realm
-- keys one: a client that names none answers nil and `unnamed`, whatever realm it knows,
-- since a claim keyed under a realm the session only knew would not answer its mail once the
-- realm settled elsewhere. Its rows then name no market, which counts as here for their own
-- character, and its matches refuse none (`stand.anywhere`). `unkeyed` holds this session's
-- rows written so, for `BBB:AHBuyRepairRealmRows` to key once the realm is named.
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

-- Whether a claim keyed under `key`, another realm's market than `realmKey`, the one its mail
-- is booked under, answers that mail all the same: on Retail and WoW Forever, for its own
-- character (`character`, the mail's `who`) where the house is the same, a faction's, the
-- neutral one or Retail's one, since the upload realm may change between a purchase and its
-- mail.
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

-- The market a stored row names, or nil where it names none. On Retail and WoW Forever the
-- realm placeholder an earlier build stamped names no market either, so such a row answers
-- for its own character anywhere, as one with no market does, whether or not the repair has
-- re-keyed it.
function stand.named(key)
    if BBB.FIRST_OPEN == true and type(key) == "string"
        and (key == "UnknownRealm" or key:find("^UnknownRealm%-") ~= nil) then
        return nil
    end
    return key
end

-- A remaining shown the lane can hold a purchase to: a whole number of zero or more. Anything
-- else (NaN, a fraction, a string) would compare false both ways and be read as no bound.
local function wholeCount(value)
    return type(value) == "number" and value == value and value >= 0 and value < math.huge
        and value == math.floor(value)
end

local function productSafe(a, b)
    local ceiling = tonumber(BBB.MAX_EXACT_PRODUCT) or 2 ^ 53
    local left, right = tonumber(a) or 0, tonumber(b) or 0
    if left < 0 or right < 0 then return false end
    if left == 0 or right == 0 then return true end
    return left <= ceiling / right
end

-- The item id inside a canonical item key (`i:2589`, `i:2589:12`), plus the suffix
-- where the key carries one. A key this build cannot parse yields nil, which is a
-- purchase REFUSED rather than an item id matched on a guess.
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
-- Tracked, because the client publishes no way to ask: a post-hook on
-- `QueryAuctionItems` sees every page request (ours, the crawl's, other addons'), as
-- `BBB:InitScanner`'s does. Conservative: the hook fires when a query is issued while the
-- frame keeps the previous page until the server answers, which refuses a buy rather than
-- buying a row that is gone. Installed at file load only where the global exists (hooking
-- an absent one raises; Retail has none), and `pageTracked` says whether it is.
local loadedPage = nil
local pageTracked = false

do
    if callable(_G.hooksecurefunc) and callable(_G.QueryAuctionItems) then
        local ok = pcall(_G.hooksecurefunc, "QueryAuctionItems",
            function(_text, _minLevel, _maxLevel, page, _usable, _rarity, getAll)
                -- A `getAll` download is the whole listing in one batch, which is
                -- page 0 by the client's own arithmetic.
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
-- Read locally and never gated on the characters lane's consent: a decision about a row
-- on the player's screen, not a capture. The client refuses a bid on your own auction
-- with no event, so an own row would close its window at `unknown`.
-- The key every spelling of one realm shares (Identity.lua's realmKey).
local function realmKeyOf(v)
    local name = BBB.PlausibleRealmName(v)
    return name and BBB.FoldCase((name:gsub("%p", ""))) or nil
end

-- Where `names` keeps this realm's keys: a key no seller string can be.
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

-- Both spellings are compared: a Classic row carries a bare name and a
-- connected-realm one carries `Name-Realm`, which is this account's only on this realm. A
-- suffix no realm can be, or no realm of ours read, leaves the name to decide.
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
-- One read, one index, and the count is published: a substitution path would read index
-- i+1, and the count would say so.
local rowReads = 0

-- GetAuctionItemInfo's 18 returns, by position. Transcribed once here because the
-- positions are the whole contract of the read: name(1), count(3), minBid(8),
-- buyoutPrice(10), owner(14), ownerFullName(15), saleStatus(16), itemId(17),
-- hasAllInfo(18). No suffix return exists at any position, which is why
-- `AHSearch.lua` refuses a variant-bearing item before a query and the row's link is
-- read beside these.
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
    -- A row missing its id or its `hasAllInfo` flag is DROPPED, never defaulted:
    -- a defaulted zero buyout is a free auction on a money surface.
    if not itemId or info[LEGACY_HAS_ALL_INFO] == false then return nil end
    -- The id is shared by every random-suffix version of an item, and the link is the
    -- one read that names the version: a link naming a suffix, one the parser cannot
    -- vouch for, one whose id is unreadable and one naming another id all mark the row a
    -- version (check 6c), since none of them shows the row is the task's plain item. An
    -- absent link marks nothing.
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
-- The modern house sells stackable goods through a commodity fill and everything else as
-- an addressed auction, and the client decides which. The re-read is per lane; every
-- check above it is one ladder.

local function modernNamespace()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    return ns
end

-- The id-only item key this wave is scoped to. `MakeItemKey` is the client's own
-- constructor; where it is absent the plain table is the same key the search
-- adapter queried with, and every item an id-only key cannot address was already
-- refused there with `item_key_ambiguous`.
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

-- Whether the client says this item is a commodity (`GetItemKeyInfo`'s `isCommodity`),
-- or nil where it has no answer. `GetItemCommodityStatus` takes a bag slot and raises on
-- a key; an unresolved struct is nil, not "item", since a guess picks a client call.
-- `key` is a version line's own key, so no other key of the item is read.
local function clientCommodityVerdict(itemId, key)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetItemKeyInfo) then return nil end
    key = key or modernItemKey(itemId)
    if not key then return nil end
    local ok, info = guarded(ns.GetItemKeyInfo, key)
    if not ok or type(info) ~= "table" then return nil end
    if type(info.isCommodity) ~= "boolean" then return nil end
    return info.isCommodity
end

-- How many of a modern row's units are for sale to us, by the search adapter's own rule
-- (`BBB:AHSearchModernRowShare`: the client's flags, its count of this character's units
-- and the name walk), so the addressed re-read reads a row exactly as the ranker that
-- offered it did. Answers whether none of it is, how many are, and whether the rule could
-- not read it at all (then none is).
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

-- The name a listing's own link shows: its bracketed text with the client's inline
-- atlas and texture marks taken out, or nil.
local function linkName(link)
    if type(link) ~= "string" then return nil end
    local text = link:match("|h%[(.-)%]|h")
    if not text then return nil end
    text = text:gsub("|A.-|a", ""):gsub("|T.-|t", "")
    text = text:match("^%s*(.-)%s*$")
    if text == "" then return nil end
    return text
end

-- The addressed auction, by the SAME index the ranker recorded. A modern
-- `auctionID` is absolute, so the identity comparison above catches an index that
-- now addresses another listing — which is why this lane needs no page rule.
-- `version` (`{ suffix, key }`) is a version line's: the row is read under that line's
-- own key, never the item's id-only key, and carries its key for check 6v.
local function readModernItemRow(self, indexOnPage, row, version)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetItemSearchResultInfo) then return nil end
    local index = validIndex(indexOnPage)
    if not index or type(row) ~= "table" then return nil end
    local key
    if version ~= nil then
        key = version.key
        if key == nil and callable(self.AHSearchVersionKey) then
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
    if not ok or type(info) ~= "table" then return nil end
    local quantity = tonumber(info.quantity)
    local buyout = tonumber(info.buyoutAmount)
    -- A row missing either number is DROPPED, never defaulted, exactly as the
    -- search adapter drops it: a defaulted zero buyout is a free auction on a
    -- money surface.
    if not quantity or not buyout then return nil end
    -- The search's own reading: a row of N is N auctions at `buyoutAmount` each, so the
    -- identity tuple compares the same total.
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

-- The addressed commodity row. It proves the response the surface ranked still
-- holds what it showed; the QUANTITY this lane actually buys is solved over the
-- whole response below, because the server sweeps the fill across listings and
-- the addon chooses no rows at all. A tier shared with the player reads as its
-- competing units at the tier's price, the row the ranker offered.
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
    -- A share the rule cannot read is not called the player's own here: the fill holds the
    -- tier as an answer it cannot read.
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

-- The re-read port, keyed by generation. Both readers ship here, so the ten
-- checks stay ONE ladder rather than two that can drift.
BBB.AH_BUY_READERS = BBB.AH_BUY_READERS
    or { legacy = readLegacyAddressedRow, modern = readModernAddressedRow }

-- ── The commodity quantity solve (section 9.4a) ─────────────────────────────
--
-- `StartCommoditiesPurchase(itemID, N)` buys the server's cheapest N units at a blended
-- total, so `total <= cap * N` passes whenever cheap units drag the mean under the cap.
-- N is solved from the units individually at or under the cap, with the marginal unit
-- price carried out for the confirm-time check. The player's own units are excluded
-- from `eligible`: the server will not sell them.
-- How many commodity result rows the quantity solve has read this session
-- (`AHBuyState().eligibleReads`). Counted apart from the addressed re-reads: a fill is
-- arithmetic over the whole response, and folding it into `rowReads` would make "exactly
-- one index was read" unmeasurable on the lane that still owes it.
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
    -- Every tier read as the ranker read it for this lane (BBB:AHSearchBuyWalk): this
    -- character's own skipped, other sellers' units counted, and no unit at or past the
    -- cheapest price the walk holds part of a fill, since the server fills from the cheapest.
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
        -- The refusal names what stopped the fill: a hold before the other sellers' units
        -- (`at`, the cheapest it stopped, under the max price or else over it) or with none,
        -- as the account's tier where one holds them, else as an answer it cannot read; else
        -- the max price over them; else this character's own listing alone.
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
            return nil, "own_auction_only", { ownUnits = ownUnits, held = true }
        elseif stop == "read" then
            return nil, "client_error", { field = "rows" }
        elseif ownUnits > 0 and aboveCap == 0 then
            return nil, "own_auction_only", { ownUnits = ownUnits }
        end
        return nil, "over_cap_only",
            { eligible = 0, ownUnits = ownUnits, aboveCapUnits = aboveCap }
    end
    -- The client answers cheapest-first, and this sorts anyway: the marginal unit
    -- is the number check 8b compares, and one out-of-order response would make it
    -- the wrong number. Ties break on position so the order is total.
    table.sort(units, function(a, b)
        if a.unit ~= b.unit then return a.unit < b.unit end
        return a.at < b.at
    end)
    -- NEVER "every eligible unit". A purchase with no remainder to solve for and no
    -- quantity already frozen is refused rather than sized to the whole house: that
    -- is a number no player configured (`BBB:AHBuyRemaining` bounds a task that
    -- declares none by its block, so this arm is the structural stop behind it).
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
        -- A FROZEN N whose units are no longer under the cap. Lowering N here is
        -- exactly the silent re-solve section 9.4a forbids, so it refuses and
        -- shows the diff instead.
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
        eligible = eligible,
        ownUnits = ownUnits,
        aboveCapUnits = aboveCap,
        -- The units the fill walked, cheapest first, so a fill's step reads this solve's own
        -- reading of the rows and no second one.
        ladder = units,
    }
end

-- The standing two-stage purchase lives with the observation window further down;
-- the ladder has to ask it whether N is already frozen, so the reader is declared
-- here and filled in there.
local standingFrozenQuantity
-- Likewise the offer a standing purchase with no max price was begun at, and its ceiling.
local standingOffer

-- The cap leaf, read once and read the same way by both callers. A leaf carrying
-- `{reason = ...}` is the compiler saying it could not resolve a cap: nothing
-- renders and nothing arms.
local function readCapCopper(action)
    local cap = type(action) == "table" and action.maxUnitCopper or nil
    if type(cap) ~= "table" or tonumber(cap.copper) == nil then
        return nil, "client_error",
            { field = "cap", blocked = type(cap) == "table" and cap.reason or nil }
    end
    return tonumber(cap.copper), nil, nil, cap
end

-- ── The store (section 9.8) ─────────────────────────────────────────────────
--
-- `db.global.shopping.progress` is the SESSION accumulator check 7 reads, and
-- `db.global.shopping.pending` holds the attempts whose window closed at
-- `unknown`, and those the client's error closed `failed` (`failedOnError`, held for
-- their invoice alone: they hold no task). Neither is a state CLAIM: the server's
-- derivation from receipts is authoritative on the next plan, and the local counter is
-- a session bound and a display hint (section 9.6). `stockOffset` lives in the same table and is
-- deliberately read by NEITHER — see `BBB:AHBuyRemaining`.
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

-- The same rows for a read, or nil where none were ever written: a paint asking which
-- state a task is in leaves the saved store as it found it.
local function pendingRowsIfAny(self)
    local store = shoppingStore(self)
    if not store or type(store.pending) ~= "table" then return nil end
    return store.pending
end

-- How many attempts that may have bought this character holds at this market, and their
-- bound, where they fill it: each still inside the match window (an undatable one, or any
-- without a clock, counts), and none an error closed. Nil where there is room. Another
-- character's attempts do not count: only their own mail settles them.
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

-- A progress row's `at` as an orderable number, or nil where the row has none: a
-- missing stamp, NaN, an infinity, a string, or a row that is not a table. Nil
-- sorts OLDEST, for the reason Collectors.lua's normalizeStamp gives: NaN compares
-- false in both directions and an infinity compares newest forever, so either one
-- would pin its slot while a dated row was dropped in its place.
local function progressStamp(row)
    local at = type(row) == "table" and row.at or nil
    if type(at) ~= "number" or at ~= at or at >= math.huge or at <= -math.huge then
        return nil
    end
    return at
end

-- One task, one running total, whichever revision booked it: the site mints a buy task
-- per list line and item and keeps its progress across a revision bump, so a task's
-- session progress is the highest total any of its rows holds. Walked once per change of
-- the store: `bookProgress` is the only writer and counts each write in `writes`.
local progressTotals = { rows = nil, writes = 0, seen = -1, byUid = nil }

-- `{ [taskUid] = { qty, key } }`: each task's highest row and the key it sits under,
-- the lowest key on a tie so one store always names the same row.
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

-- The progress keys of every task the resident plan carries, or nil where no plan
-- can be read (expired, clockless, never accepted). The same `WorkflowTasks` read
-- `taskRecord` makes, so it is the plan the purchase itself was checked against.
-- Each task's own revision's row, and the row holding its highest total wherever
-- that sits: the one `AHBuySessionProgress` answers with after a revision bump.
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

-- Hold `progress` to AH_BUY_PROGRESS_MAX rows, oldest `at` first (an undated row before
-- every dated one, ties by key), never dropping `keep` or a row a resident task reads (its
-- own revision's, and the one holding its highest total): dropping that would let a
-- completed task be bought again. The plan's own task ceilings bound the overrun that
-- resident rows can cause. A caller that cannot read the plan drops nothing.
local function pruneProgress(self, rows, keep)
    -- Through StoredBound, the form every ceiling in this addon takes: `tonumber(x)
    -- or 500` hands a NaN or an infinity back, and against either the walk below
    -- dropped every row it could or none at all.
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

--- What this session has recorded as bought for a task, or 0: the highest running
--- total any revision of it booked (`progressTotals` says why not this revision's
--- alone).
function BBB:AHBuySessionProgress(taskUid, revision)
    local rows = progressTable(self)
    if not rows then return 0 end
    local row = rows[progressKey(taskUid, revision)]
    local qty = type(row) == "table" and tonumber(row.qty) or 0
    local best = taskTotals(rows)[tostring(taskUid)]
    if best ~= nil and best.qty > qty then qty = best.qty end
    return qty
end

-- The quantity still wanted: `requestedQty − max(plan progress, session progress)`. The
-- `max` closes the reload hole: the plan chunk is constant for the session, so reading it
-- alone would let a completed task be bought again. `local.stockOffset` is not part of
-- it: it is a display affordance, and folding it in would let a player emit a completion
-- for a task on which no purchase occurred. `action`, where held, is the fail-closed bound
-- for a task that declares no quantity. Nil where the task declares none.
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
-- Resolved at call time, one home each: `Locales\enUS.lua` loads after this file.

-- A copper figure as the coin text every money surface shows, or nil for a value the
-- shared formatter refuses (the sentence without numbers is used instead).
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

-- How many bytes of a stored character name a sentence of this lane renders. Room for a
-- WoW Forever name, which is a first and a last name; anything longer came from a
-- hand-edited saved file.
local UNCONFIRMED_ELSEWHERE_NAME_MAX = 48

-- The player-facing sentence for a refusal (a `BBB.AH_BUY_REFUSALS` member, with
-- `detail` the third answer of `BBB:AHBuyRevalidate`), or nil for a token outside the
-- set: a rendered token is a typo, and nothing rendered fails a test.
function BBB:AHBuyRefusalText(reason, detail)
    if reason == "plan_stale" then
        -- The live slots can carry the new list in without a reload, as the other
        -- surfaces' plan-stale sentences say.
        return BBB.LocaleLabel("AH_BUY_PLAN_STALE",
            "your task list is out of date; the next one from the desktop app can load on its own,"
            .. " or right away after a reload")
    elseif reason == "not_available_here" then
        -- The task's own realm, faction and character, at a neutral house: not another
        -- realm's task, and the player's fix is the faction house, not another toon.
        if type(detail) == "table" and detail.cause == "neutral_house"
            and callable(self.WorkflowNeutralHouseText) then
            return self:WorkflowNeutralHouseText()
        end
        -- A task for another character names whose it is, as the task's own row does:
        -- check 3b's assigned name, or the name in check 3's `<REGION>:<Name>-<Realm>-
        -- <Faction>` key (a character name carries no hyphen). A key no name can be
        -- taken from, or the player's own name (read unanswered when the check ran),
        -- names nobody; so does any name while the player's own does not read.
        -- Plan text off disk, so its `|` escapes are stripped before it renders.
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
        -- A bid is a mode no lane here places, which is not "buying is not supported":
        -- the same task at buyout would be.
        if type(detail) == "table" and detail.field == "mode" then
            return BBB.LocaleLabel("AH_BUY_BID_UNSUPPORTED",
                "this task asks for a bid, and guided buying buys only at buyout")
        end
        return BBB.LocaleLabel("AH_BUY_UNSUPPORTED",
            "buying is not supported here")
    elseif reason == "not_buyable" then
        -- One sentence per diagnosis the server names, because each has its own
        -- cure; a reason this build does not know says only that nothing arms.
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
        -- The search's own key: one fact, one sentence, whichever lane says it.
        return BBB.LocaleLabel("AH_SEARCH_ITEM_KEY_AMBIGUOUS",
            "the auction house search cannot tell this item's"
            .. " variants apart; use the auction house window")
    elseif reason == "wrong_page" then
        -- The untracked build gets its own sentence, because "load page N" is a
        -- press that CANNOT clear this refusal there: with no page tracker the
        -- check refuses again the moment the page arrives, and an instruction the
        -- player can follow forever without effect is worse than saying so.
        if type(detail) == "table" and detail.tracked == false then
            return BBB.LocaleLabel("AH_BUY_PAGE_UNTRACKED",
                "the game will not say which page the auction house is showing,"
                .. " so buying from the list is off here")
        end
        -- Installed and unfired: a page number would be a guess, so the sentence
        -- names the press that ENDS the guessing instead. A search is what the
        -- tracker watches, so the refusal clears itself on the next one.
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
        -- A fill a tier of the account's other characters stopped (solveCommodityFill).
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
        -- The plan's ceiling on the whole purchase (check 8's `maxTotal`, and the
        -- commodity quote held to it) names both figures: a ceiling is not a cap that
        -- moved, and the player cannot tell which cap was broken without them.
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
        -- The cost against the purse where the refusal carries both (check 9 names
        -- the total as `was` and the money as `now`): "not enough gold" with neither
        -- figure leaves the player to work out by how much.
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
        -- Self-found in the client's own sentence, as Blizzard's buy dialog says it; a client
        -- without that sentence sends no self-found answer.
        local own = reason == "self_found"
            and rawget(_G, "ERR_PLAYER_IS_SELF_FOUND_CANNOT_USE_AUCTION_HOUSE") or nil
        if type(own) == "string" and own ~= "" then return own end
        return BBB.LocaleLabel("AH_BUY_QUOTE_UNAVAILABLE",
            "the game did not quote a price for that quantity")
    elseif reason == "throttle_not_ready" then
        return BBB.LocaleLabel("AH_BUY_THROTTLE_NOT_READY",
            "the auction house is still busy; try again in a moment")
    elseif reason == "quote_changed" then
        -- BOTH figures where the refusal carries them, as money; the sentence with
        -- no numbers where it does not — a caller that asks with the bare word (the
        -- quote line's own blocked text) must not read "from 0 to 0".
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
        -- A quote under the estimate is read again too, and is not "above" it.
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
        -- The pending store full of attempts that may have bought: their mail settles them.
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

--- The sentence for an outcome the window closed on.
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

--- Why a `failed` outcome failed, in the player's own terms. Two words, two
--- sentences: a client that refused the call is a client this family cannot run
--- on, and a client that accepted it and then reported the purchase failed is a
--- market that moved. `clientError` is the auction house's own error code where it gave
--- one (`AHBuyOutcome().clientError`). Nil for a word outside `BBB.AH_BUY_FAILURES`.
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
        -- Retail's self-found refusal in the client's own sentence, as its auction house says it.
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

--- State (d)'s sentence where the attempt holding the task is ANOTHER character's at
--- this market (`BBB:AHBuyRenderState` says why it holds): whose purchase the task
--- waits on, and where it is settled. Nothing on this character can settle it, so
--- no press goes with it. `character` is the attempt's own stored name.
function BBB:AHBuyUnconfirmedElsewhereText(character)
    -- From the saved file, so a stray `|` escape is stripped before it renders.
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
--
-- Registered lazily, on the first question asked of this lane: the registry is
-- per-session state, and an entry registered at load would answer `available` for an
-- adapter whose file this client no longer loads. The entry is thin: this file's own
-- entry points carry the ten checks and the window.
local registered = false

local function describeBuy()
    -- Capability only: never a number, never a server request. `/bbb verify` may
    -- call this at any time.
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
        -- The idle verdict, and it carries no number by construction: a verdict
        -- with a price in it would make an idle panel a price surface.
        dryRun = function(task)
            if type(task) ~= "table" then return "no_task" end
            local row = describeBuy()
            if not row.available then return "unknown" end
            return "ready"
        end,
        -- The registry's `prepare` is the surface's door into the ten checks.
        prepare = function(request) return BBB:AHBuyRevalidate(request) end,
        -- Nothing is configured on a secure frame for this family: the legacy buy
        -- is an ordinary call from our own OnClick (mechanism `insecure-call`), so
        -- the arm is bookkeeping the registry owns.
        arm = function() return true end,
        commit = function(prepared) return BBB:AHBuyCommit(prepared) end,
        observe = function() return BBB:AHBuyOutcome() end,
    })
end

--- Register the buy family with `Actions.lua` if it is not already there.
--- Idempotent and never raises. Published so `/bbb verify` and the surface can
--- ask for the family's row without performing a purchase.
function BBB:AHBuyEnsureAdapter()
    ensureRegistered(self)
    return self:ActionAdapter("buy") ~= nil
end

-- ── The revalidation (section 9.6) ──────────────────────────────────────────

-- The plan-choke word to ours. The choke answers in the wire's `task_blocked`
-- vocabulary and this is where the two meet: a reason that names a fact this
-- surface has a sentence for keeps its meaning, and everything else is
-- `client_error` — never the raw token, which renders as nothing.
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

-- The coordinator's readiness word to ours. `throttled` is deliberately absent:
-- it is the QUERY pacer's refusal and a buy spends no query token, so holding a
-- purchase for it would refuse a click the client would have accepted.
local READY_REFUSALS = {
    ah_closed = "ah_closed",
    combat = "combat",
    adapter_disabled = "adapter_disabled",
    generation_unknown = "wrong_generation",
    unsupported_client = "unsupported_client",
}

local taskRecord = ActionKit.taskRecord

-- The legend entry a money leaf's `source` names. The legend is 0-based on the
-- wire and 1-based in the table, exactly as `Bridge.lua`'s own validator reads it,
-- and `asOf` is EPOCH SECONDS in the chunk where the wire carries ISO-8601.
local function legendAsOf(action, source)
    local srcs = type(action) == "table" and action.srcs or nil
    if type(srcs) ~= "table" then return nil end
    local index = tonumber(source)
    if index == nil then return nil end
    local entry = srcs[index + 1]
    if type(entry) ~= "table" then return nil end
    return tonumber(entry.asOf), entry.name
end

-- Does this client accept copper amounts on the modern bid call? ABSENT MEANS
-- NO, which is the fail-closed reading: a non-zero copper digit on such a client
-- is a documented SILENT failure, and a buyout cannot be rounded — it must be
-- paid exactly — so refusing it is the only honest branch. Check 10 says which
-- totals that refuses: the ones that are not whole silver.
local function supportsCopperValues()
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return false end
    local fn = ns.SupportsCopperValues
    if not callable(fn) then return false end
    local ok, value = guarded(fn)
    return ok and value == true
end

-- The client's own name for an item, through the search lane's reader, or nil.
local function clientItemName(self, itemId)
    if not callable(self.AHSearchItemName) then return nil end
    local ok, name = guarded(self.AHSearchItemName, self, itemId)
    if not ok or type(name) ~= "string" or name == "" then return nil end
    return name
end

-- The two lanes' own checks and the shared half, defined below the entry point.
local planInputs, localInputs, sharedChecks

-- The final live revalidation: §9.6's ten checks in its order (the cheapest and most
-- specific fact first), first failure wins and stops. Reads only; `BBB:AHBuyConfirm`
-- runs it again inside the click. `request` is `{ taskUid, row, taskRevision?,
-- overDeliveryAck?, capStaleAck?, held?, capOverHeldAck?, capUnheldAck?, armGeneration?,
-- shownRemaining? }`,
-- `held` being `{ copper, basis, source, asOf, fromScan?, fetchedAt? }`, the item's figure
-- the surface read at the press, or `false` where it read and nothing prices the item;
-- `capOverHeldAck` the yes as `{ held, cap }` and `capUnheldAck` the max price a yes with
-- nothing held was given for; answers the prepared record, or a
-- `BBB.AH_BUY_REFUSALS` member with the diff or the affordance's own numbers.
function BBB:AHBuyRevalidate(request)
    ensureRegistered(self)
    if type(request) ~= "table" then return nil, "client_error" end
    local uid = request.taskUid
    if type(uid) ~= "string" or uid == "" then return nil, "client_error" end
    local row = request.row
    if type(row) ~= "table" then return nil, "client_error" end

    -- THE LANE IS DECIDED ONCE, HERE, and the two resolvers share a shape so neither
    -- can be reached through the other's door (CraftAdapter.lua's split, the
    -- precedent). Everything from check 4a down reads one `inputs` table.
    local resolve = request.lane == "local" and localInputs or planInputs
    local inputs, laneReason, laneDetail = resolve(self, request, uid)
    if not inputs then return nil, laneReason, laneDetail end
    local prepared, reason, detail = sharedChecks(self, request, uid, row, inputs)
    if prepared == nil and inputs.offerCopper ~= nil and OFFER_MOVED[reason] then
        return nil, offerMoved(inputs.ceiling ~= nil and detail or nil)
    end
    -- Fewer units left at the max price than the fill the press showed.
    if prepared == nil and inputs.shownTotal ~= nil and reason == "cap_exceeded"
        and type(detail) == "table" and detail.field == "quantity" then
        return nil, offerMoved(detail)
    end
    return prepared, reason, detail
end

-- ── The PLAN lane's checks 1-4 ──────────────────────────────────────────────
--
-- The plan is readable, the row was not recompiled, the scope and the assigned character
-- are this client's, and the plan choke hands out the block.
planInputs = function(self, request, uid)
    -- Check 1. The plan is readable, unexpired and clocked.
    if ActionKit.planState(self) == nil then return nil, "plan_stale" end
    local task = taskRecord(self, uid)
    if not task then return nil, "plan_stale" end

    -- Check 2. The row was not recompiled under the player between the render and
    -- the click. A caller that never recorded a revision cannot be asked about it.
    if request.taskRevision ~= nil and request.taskRevision ~= task.revision then
        return nil, "plan_stale",
            { field = "revision", was = request.taskRevision, now = task.revision }
    end

    -- Check 3. The task's scope against this client, through WorkflowPlan.lua's
    -- `MatchesWorkflowScope`: the predicate the choke's gate 4 asks, so the two
    -- gates read every scope kind the same way — a realm-faction key in its three
    -- readings (market key, data key, the site's display spelling), a character key
    -- `<REGION>:<Name>-<Realm>-<Faction>`, a game version. Fails CLOSED on a scope
    -- vocabulary this build does not know: a row whose scope cannot be compared may
    -- belong to another realm entirely. The diff's `now` is the value this client
    -- compared against, in the same shape as `was`.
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
            -- `was` is the game version the task named that this client is not: its
            -- own `scopeGameVersion` where that is what disagreed (a realm or
            -- character key is never a version), else a game-version scope's value.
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

    -- Check 3b. The assigned character, for a task that names one. A restock or
    -- crafting-deficit list bought on the wrong toon is the difference the whole
    -- assignment exists for.
    if task.assignedCharacter ~= nil then
        local okName, name = guarded(self.GetPlayerName, self)
        if not okName then name = nil end
        if type(name) ~= "string" or name ~= task.assignedCharacter then
            return nil, "not_available_here",
                { field = "character", was = task.assignedCharacter,
                  now = name }
        end
    end

    -- Check 4. The adapter, the client window and the fight, through the plan
    -- choke — the SOLE route to an `action` block. Its gates cover the kill
    -- switches, the capability probe, the window and combat; the coordinator's own
    -- readiness answers the two facts the choke does not ask about.
    if not callable(self.WorkflowActionTask) then return nil, "adapter_unsupported" end
    local action, blocked, family, cause = self:WorkflowActionTask(uid)
    if not action then
        -- `cause` is the choke's fourth answer (a neutral house, where the scope
        -- itself matched): kept beside the word so the refusal says which it was.
        return nil, CHOKE_REFUSALS[blocked] or "client_error",
            { blocked = blocked, cause = cause }
    end
    if family ~= "buy" then return nil, "client_error", { blocked = "wrong_family" } end
    -- A block the server compiled `blocked` is a task that RENDERS and has no Buy
    -- affordance (spec 04 section 5.4), and the server relies on exactly that: a line
    -- with no quantity compiles `qty = 1` as a placeholder beside a resolved cap, so
    -- an armed press here bought against a number nobody configured. The choke
    -- admits the field and hands the block out, so the refusal is this lane's.
    if action.blocked ~= nil then
        local why = type(action.blocked) == "table" and action.blocked.reason or nil
        return nil, "not_buyable", { field = "blocked", blocked = why }
    end

    -- A task whose remainder is spent has nothing left to buy, on every lane and
    -- before any row is read — the local lane's L3 twin. Left to check 7, a stack
    -- against a remainder of 0 read as an over-delivery the player could acknowledge,
    -- and the acknowledged press bought another stack for a finished task.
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
    }
end

-- ── The LOCAL lane's checks L1-L3 ───────────────────────────────────────────
--
-- A line on the player's own shopping list (ShoppingLists.lua). No plan is read: this
-- lane buys with the website unreachable and task sync off. Checks 1-4 become:
--   L1  the line still exists at the revision shown (else `list_changed`, naming the field);
--   L3  it carries the player's own max price and still wants some. A Watch item may
--       carry none: its purchase is then bounded by the offer, the unit price of the
--       listing the press was shown. On Retail and WoW Forever so may any other line
--       (anyPriceOffer); anywhere else a line with none is `cap_missing`;
--   L2  every plan-choke gate not about the plan, through `BBB:LocalActionTask`.
-- The cap handed on is the fixed copper figure the player saved on the line, or that
-- listing's own price, never a market read: this file reads no price
-- (tests/support/price_fence.lua).
local function localBuyBlock(self, line, listName, offerCopper, ceiling)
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
        maxUnitCopper = { copper = offerCopper or line.capCopper, source = 0 },
        maxTotalCopper = ceiling and { copper = ceiling, source = 0 } or nil,
        srcs = { { name = offerCopper and "the listing's price" or "your max price",
            asOf = stamp } },
    }
end

-- What one unit of `row` costs as the search stated it, exactly: one auction of a modern
-- item row, one unit of a commodity tier. Nil for any other row, a legacy stack included.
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

-- A FILL'S STEP: the first listing of the fill, cheapest first, priced at least the player's
-- bait percent over the fill's first unit and reached by the fill. A press buys the units under
-- it; the rest is the next press's own fill, shown before it. A bait is not passed here: its
-- cheap units are the part. Off with the bait switch, and where the rule does not load.
-- `began`: per item, the lowest unit price a press started buying a cheap part at, for the
-- session (a stale low price only adds a question). `cut`: the lines whose fill was cut this
-- visit, since a line is cut once a visit and its rest is one fill, held to `began` by check 8c.
-- `parts`: the lines whose last first press started buying a cheap part; only the client's
-- confirmation of that purchase cuts the line, since a part that bought nothing used no cut.
local fillStep = { began = {}, cut = {}, parts = {} }

-- The part of `solved` under its step, or nil where the fill has no step or line `uid` was
-- cut this visit.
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
        -- A price the step cannot be compared with exactly is past it.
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

-- The lowest unit price this session's presses started buying item `itemId`'s cheap part at.
function fillStep.beganFor(itemId)
    return itemId ~= nil and fillStep.began[itemId] or nil
end

-- The units of `solved` at or under `limit`, the dearest unit that is not dear, with the rest
-- they leave; nil where every unit is, or none. Unlike a step it cuts nothing for the visit:
-- the rest is dear, and the next press's own fill starts there.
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
    -- A line's cut is kept only while the house's close can end it.
    if fillStep.hearsClose() then fillStep.parts[request.taskUid] = true end
end

-- A purchase the client confirmed in its window: where it was a line's cheap part, the line is
-- cut for the rest of the visit.
function fillStep.bought(row)
    local uid = row.taskUid
    if row.lane ~= "local" or uid == nil or not fillStep.parts[uid] then return end
    fillStep.parts[uid] = nil
    fillStep.cut[uid] = true
end

-- Whether the house's close is heard, on one frame of the lane's own made at most once (the
-- fan-out would re-register events other files bind bare); the close ends the visit's cuts.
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

--- The fill a first press asks for on a line of the player's own list (Retail and WoW
--- Forever), over the commodity rows the client holds: the cheapest units other sellers list,
--- at or under the line's max price where it has one, as many as the line still wants and the
--- remaining shown allows. With `limitCopper`, the dearest unit that is not dear beside the
--- price held for the item, only the units up to it, where any is; with none held, on a line
--- with no max price, only the units under the fill's step where it has one (`fillStep`).
--- Arithmetic over the client's response, never a query. `request` is `{ taskUid, row,
--- shownRemaining?, limitCopper? }`; answers `{ quantity, totalCopper, marginalUnitCopper,
--- cheapestUnitCopper, limitCopper? }`, with `restQuantity` and `restUnitCopper` (the units
--- the fill takes past there and the price they start from) where the press stops short of
--- it, or nil and the solve's refusal.
function BBB:AHBuyFill(request)
    if type(request) ~= "table" or not updatedClient(self) then return nil, "client_error" end
    local row = request.row
    if type(row) ~= "table" or row.commodity ~= true then return nil, "client_error" end
    local okLine, line = guarded(self.ShoppingLocalLine, self, request.taskUid)
    local onePress = BBB.AH_BUY_ONE_PRESS ~= false
    if not okLine or type(line) ~= "table" or line.watch == true
        or (tonumber(line.capCopper) ~= nil and not onePress) then
        return nil, "cap_missing", { field = "cap", lane = "local" }
    end
    local cap = tonumber(line.capCopper)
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

--- The dearest unit price, in copper, that is not dear beside `held`, the supported figure
--- held for the item: AH_BUY_DEAR_PERCENT of it, or under a max price the player typed the
--- multiple check 8c asks at. One reading of it for the press, the Cost column and Set max
--- prices. nil for no figure.
function BBB:AHBuyDearLimit(held, typed)
    local copper = tonumber(held)
    if copper == nil or copper < 1 or copper ~= math.floor(copper) then return nil end
    local percent = typed and 100 * (tonumber(BBB.AH_BUY_CAP_HELD_MULTIPLIER) or 3)
        or tonumber(BBB.AH_BUY_DEAR_PERCENT) or 125
    if not productSafe(copper, percent) then return nil end
    return math.floor(copper * percent / 100)
end

--- What `wanted` units cost up the listings a reading just made: `{ quantity, totalCopper,
--- cheapestUnitCopper, marginalUnitCopper }`, with `quantity` under `wanted` where fewer are
--- listed, or nil and the solve's word. A stackable is solved over the rows the client holds,
--- a fill's dear rest included; an item's auctions are taken off `rows`, cheapest first, a
--- stack that sells whole at its whole price.
--- `capCopper`, where the line has a max price, is the most one unit may cost. Arithmetic
--- over answers already read, never a query, and nothing is armed over it.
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

-- What such a line buys under, read at L3: a standing purchase's own offer and ceiling,
-- else one auction of an item row at exactly its price, else the fill the press showed (its
-- dearest unit, its total and its quantity). A click that showed no fill buys none; a read
-- alone (`readOnly`) takes the fill the rows make now. Answers the offer, the ceiling and the
-- quantity, or nil plus a refusal and its detail.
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

-- Which of the addon's presses a purchase is made through, named on its Ledger row's side for
-- the Ledger's profit: a deal of Watch's Deals mode, a line of Watch's list, a line of a list
-- made from the Market's deals (the line carries its list's `origin`), else Shopping's.
-- Retail and WoW Forever alone: the Classic manifests keep no press record.
local function pressOf(self, inputs)
    if not updatedClient(self) then return nil end
    if inputs.lane ~= "local" then return "shopping" end
    if inputs.deal ~= nil then return "watch_deals" end
    local line = inputs.line
    if type(line) ~= "table" then return "shopping" end
    if line.watch == true then return "watch" end
    if line.origin == "deals" then return "market_deals" end
    return "shopping"
end

localInputs = function(self, request, uid)
    -- L1. A line on the player's own list, else a deal line of Watch's Deals mode.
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
        -- WHICH field moved, where the press said what it showed: the cap before the
        -- quantity, because the cap is the number the purchase is bounded by.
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

    -- L3. The offer of a standing purchase is the one its first press was held to: the
    -- rows under a commodity fill move, and the bound does not move with them.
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
    -- A line with a max price is held to the fill its press showed, its quantity and its total,
    -- until the client holds the purchase, whose own quote ladder judges it from there.
    local shownTotal = nil
    local shownFill = request.shownFill
    if offerCopper == nil and line.watch ~= true and type(shownFill) == "table"
        and type(request.row) == "table" and request.row.commodity == true
        and BBB.AH_BUY_ONE_PRESS ~= false and updatedClient(self)
        and standingFrozenQuantity(uid) == nil then
        fillQuantity, shownTotal = tonumber(shownFill.quantity), tonumber(shownFill.totalCopper)
        if fillQuantity == nil or shownTotal == nil then
            return nil, "client_error", { field = "fill", lane = "local" }
        end
    end

    -- D1. A deal line, read again inside the click: never a commodity; and what a vendor pays
    -- for one now, less the price the press is bounded by, still clears the minimum profit
    -- read now. Every read fails closed.
    if deal ~= nil then
        if BBB.AHW_ENABLED == false or BBB.AHW_DEALS_ENABLED == false then
            return nil, "adapter_disabled", { field = "deals", lane = "local" }
        end
        local row = request.row
        if row.commodity == true then
            return nil, "item_key_ambiguous", { field = "commodity", lane = "local" }
        end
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
        -- Inside the click a deal's bid is never sent into the game's shut message gate, where
        -- it would be lost.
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

    return {
        lane = "local",
        line = line,
        action = action,
        family = family,
        taskRevision = line.rev,
        remaining = line.remaining,
        requestedQty = line.qty,
        -- The one version a Watch line names, from the stored line alone: the row the
        -- surface hands back is compared against it, never trusted.
        version = line.suffix ~= nil and { suffix = line.suffix } or nil,
        offerCopper = offerCopper,
        deal = deal,
        -- A fill the press showed, on a line with no max price: its total and quantity.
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

    -- The purchase MODE, which every lane here spends as a buyout: the legacy
    -- `PlaceAuctionBid` and the modern `PlaceBid` are both handed a buyout (a legacy
    -- stack's, one modern auction's), and a commodity fill has no bid at all. The wire
    -- admits `bid` (spec 02), so a block asking for one would have paid the full buyout
    -- for a task that meant to bid. Refused, with its own sentence, until a lane places
    -- a bid.
    if action.mode ~= nil and action.mode ~= "buyout" then
        return nil, "adapter_unsupported", { field = "mode", was = action.mode }
    end

    -- Check 4a. The item the task names, read off its own key rather than trusted to the
    -- search. No read this lane makes tells the variants of an id apart, so a suffixed
    -- key, a variant-container id, a caged pet, or a block naming a variant beside an
    -- unsuffixed key is refused here in the search's own word. The row must also be the
    -- task's own item, which check 6's tuple cannot see past.
    local taskItemId, taskSuffix = parseItemKey(action.itemKey)
    if taskItemId == nil then
        return nil, "client_error", { field = "itemKey", now = action.itemKey }
    end
    local variants = BBB.AH_SEARCH_VARIANT_ITEM_IDS
    if (taskSuffix ~= nil and taskSuffix ~= 0)
        or (type(variants) == "table" and variants[taskItemId]) then
        return nil, "item_key_ambiguous", { field = "itemKey", was = action.itemKey }
    end
    -- The search's own predicate, so both lanes read one rule. A client without it
    -- cannot vouch for a variant, so a block that carries one is refused there too.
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

    -- A read-only revalidation reads readiness unpaced: it never marks the gate waited on.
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

    -- Check 4v. A version line buys only on the modern house, never a commodity, and only
    -- a row its own version's search ranked; a version's row never arms a line with none.
    local version = inputs.version
    if version ~= nil then
        if generation ~= "modern" or row.commodity == true or action.commodity == true then
            return nil, "item_key_ambiguous", { field = "version" }
        end
        if tonumber(row.houseSuffix) ~= version.suffix then
            return nil, "listing_moved", { field = "version", unread = false }
        end
        local okKey, key = guarded(self.AHSearchVersionKey, self, taskItemId, version.suffix)
        version = { suffix = version.suffix, key = okKey and key or nil }
    elseif row.houseSuffix ~= nil then
        return nil, "listing_moved", { field = "version", unread = false }
    end

    -- Check 4c. The evidence queue can still take this purchase's rows (§9.7's
    -- all-protected case): refusing to arm neither drops money evidence nor grows the
    -- file, and writes nothing. Only for a lane that writes receipts: a plan row with
    -- the tasks grant held (a revoked grant writes none, and a local line has no task).
    local okSync, syncAllowed = guarded(self.TaskSyncAllowed, self)
    local writesReceipts = isPlan and not (okSync and syncAllowed == false)
    if writesReceipts and callable(self.WorkflowReceiptCapacity) then
        local okRoom, capacity = guarded(self.WorkflowReceiptCapacity, self)
        if okRoom and type(capacity) == "table" and capacity.full == true then
            return nil, "receipt_queue_full",
                { rows = capacity.rows, cap = capacity.cap }
        end
    end
    -- Check 4d. The pending store can still take this purchase's row should its window close
    -- at `unknown`: it never makes room from an attempt that may have bought.
    local waiting, room = pendingFull(self)
    if waiting then
        return nil, "receipt_queue_full", { field = "pending", rows = waiting, cap = room }
    end

    -- Which of the modern house's two lanes this row belongs to, decided by the
    -- client and never by the flavor. The row states the class the search read off
    -- this same client; the plan's own hint and the client's live verdict are
    -- compared against it, and a CONTRADICTION refuses rather than picking one —
    -- the two lanes are two different calls, and guessing spends a hardware event
    -- on the wrong one.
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
        elseif version.key ~= nil then
            live = clientCommodityVerdict(row.itemId, version.key)
        end
        if live ~= nil and live ~= commodity then
            return nil, "unsupported_client",
                { field = "commodity", was = commodity, now = live }
        end
    end

    -- Check 4b. LEGACY ONLY, because a modern `auctionID` is absolute and a legacy
    -- index is page-relative. A winner on another page was never armed: the
    -- surface offers "load page N" and one press loads it, so no index crosses a
    -- round trip.
    local rowPage = tonumber(row.page)
    if generation == "legacy" then
        if rowPage == nil then
            return nil, "wrong_page", { page = 0, loaded = loadedPage }
        end
        -- No tracker, no legacy lane: `loadedPage` moves only through the post-hook, so
        -- without it every row would pass the page check, and identical stacks match
        -- the identity tuple field for field.
        if not pageTracked then
            return nil, "wrong_page", { page = rowPage, loaded = nil, tracked = false }
        end
        -- Installed and never fired is the same state: until the first query the frame
        -- may hold any page (a /reload at an open house), and the only safe answer is
        -- the one the hook saw. The refusal costs a search the player was about to run,
        -- and that search fires the hook.
        if loadedPage == nil then
            return nil, "wrong_page", { page = rowPage, loaded = nil, tracked = true }
        end
        if loadedPage ~= rowPage then
            return nil, "wrong_page", { page = rowPage, loaded = loadedPage }
        end
    end

    -- ONCE A COMMODITY PURCHASE STANDS, THE ADDRESSED ROW IS ONLY INFORMATIONAL: the
    -- server quoted a fill across the whole response, and the rows under it move (the
    -- cheapest tier bought down or gone, read again by the lane's own recheck). From
    -- stage two the purchase is judged by the solve over the rows below and the quote
    -- ladder in `BBB:AHBuyConfirm` (both caps, `unprovenFill`, `quote_changed` naming the
    -- two totals), never by one row's identity; the solve leaves the player's own units
    -- out. Click one still re-reads and compares the row.
    local fresh, count, total
    if commodity and standingFrozenQuantity(uid) ~= nil then
        fresh = { itemId = taskItemId }
    else
        -- Check 5. A fresh, single-purpose re-read of the ADDRESSED row — never a
        -- walk, never a neighbour.
        local reader = BBB.AH_BUY_READERS[generation]
        if not callable(reader) then return nil, "unsupported_client" end
        local okRead
        okRead, fresh = pcall(reader, self, row.indexOnPage, row, version)
        if not okRead or type(fresh) ~= "table" then return nil, "listing_moved" end

        -- Check 6. The identity tuple, field by field, in one declared order.
        -- SUBSTITUTION IS NEVER OFFERED: a positional index after a server round trip
        -- addresses an unknown object, so a mismatch stops and shows the diff rather
        -- than scanning for "the same listing" one row over.
        for _, field in ipairs(IDENTITY_FIELDS) do
            local was, now = row[field], fresh[field]
            if was ~= nil and was ~= now then
                return nil, "listing_moved", { field = field, was = was, now = now }
            end
        end

        -- Check 6v, required: the fresh row is the line's own version by its own key and
        -- link, whatever the ranked row states. A client that cannot prove it buys nothing.
        if version ~= nil then
            local okProof, proven, unread = pcall(self.AHSearchVersionProven, self, fresh,
                fresh.keySent, taskItemId, version.suffix)
            if not okProof or proven ~= true then
                return nil, "listing_moved", { field = "version", unread = unread == true }
            end
        elseif generation == "modern" and not commodity and callable(self.ItemSuffixOfBonus)
            and type(fresh.itemLink) == "string" then
            -- Check 6w: where a link's bonus list is a version (the shipped table is
            -- loaded), a line with none never pays for a listing whose link names one.
            local versionOf = BBB.Containers and BBB.Containers.LinkVersionOf
            local okLink, _, bonus, why = pcall(versionOf, fresh.itemLink)
            if not okLink or (tonumber(bonus) or 0) > 0 or why == "many" then
                return nil, "item_key_ambiguous", { field = "variant", was = action.itemKey }
            end
        end

        -- Check 6c. The task's key names no version (check 4a), so a listing whose own
        -- link names one is not the task's item, whatever id it shares.
        if fresh.versioned == true then
            return nil, "item_key_ambiguous", { field = "variant", was = action.itemKey }
        end

        -- Check 6b. Not the player's own listing.
        local names = ownNames(self)
        if fresh.own == true or row.own == true or isOwnSeller(names, fresh.seller) then
            return nil, "own_auction_only", { field = "seller", now = fresh.seller }
        end

        count = tonumber(fresh.count) or 0
        total = tonumber(fresh.buyoutCopper) or 0
        if count <= 0 or total <= 0 then return nil, "listing_moved" end
        -- A modern item row is single auctions: the purchase is one of them, at its own
        -- price, so checks 7 to 10 bound one item and PlaceBid pays one buyoutAmount.
        if generation == "modern" and not commodity then
            count, total = 1, tonumber(fresh.perAuctionCopper)
            if total == nil or total <= 0 then return nil, "listing_moved" end
        end
    end

    local remaining = inputs.remaining
    -- The remaining the surface showed where it showed less than the lane's own (the stock
    -- offset UI/Shopping.lua's "Reduce remaining" stores): the press may buy that much and
    -- no more. It only bounds this purchase; progress and completion never read it.
    local bound = remaining
    local shown = request.shownRemaining
    if shown ~= nil and not wholeCount(shown) then
        return nil, "client_error", { field = "shownRemaining" }
    end
    if shown ~= nil and (bound == nil or shown < bound) then
        if shown < 1 then return nil, "nothing_remaining", { remaining = 0, field = "shown" } end
        bound = shown
    end

    -- Check 7 on the commodity lane, and it comes FIRST here because the quantity
    -- IS the solve: the addressed row was informational, the server sweeps the
    -- fill across listings, and section 9.4a's N is `min(taskRemaining, eligible)`
    -- over the units individually at or under the cap, taskRemaining being the bound.
    -- The cap the solve needs is read here on this lane alone; the addressed lane still
    -- reads it at check 8.
    local fill = nil
    if commodity then
        local capForFill, capReason, capDetail = readCapCopper(action)
        if not capForFill then return nil, capReason, capDetail end
        local frozen = standingFrozenQuantity(uid)
        local solved, solveReason, solveDetail =
            solveCommodityFill(self, fresh.itemId, capForFill, bound, frozen)
        if not solved then return nil, solveReason, solveDetail end
        -- A player-chosen N, honoured only DOWNWARD and only before stage one:
        -- the stepper is live in the ranked state and frozen the moment
        -- `StartCommoditiesPurchase` has quoted a particular (item, N) pair.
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

    -- A commodity fill is divisible, so one past the bound (a standing purchase's frozen N
    -- over what is wanted now) is a quantity that changed, never an over-delivery a yes covers.
    if commodity and bound ~= nil and count > bound then
        return nil, "quantity_changed", { was = count, now = bound }
    end

    -- Check 7. Quantity against the remainder (the bound above), as a confirmation rather
    -- than a refusal: over-delivery is recorded, never refused or clamped, since a legacy
    -- stack is indivisible.
    local overDelivery = false
    if bound ~= nil and count > bound then
        overDelivery = true
        if request.overDeliveryAck ~= true then
            return nil, "over_delivery_unconfirmed",
                { count = count, remaining = bound }
        end
    end

    -- Check 8. The cost bound, compared in total space with no division so a
    -- rounding step can never admit a row above the cap.
    local capCopper, capReason, capDetail, cap = readCapCopper(action)
    if not capCopper then return nil, capReason, capDetail end
    if not productSafe(capCopper, count) then return nil, "client_error" end
    local allowed = capCopper * count
    if total > allowed then
        return nil, "cap_exceeded", { field = "total", was = allowed, now = total }
    end
    -- The plan's ceiling on the WHOLE purchase, where the block sets one. On the
    -- commodity lane `total` is our estimate over the cached search while the confirm
    -- pays the server's quote, so the ceiling travels on the prepared record and
    -- check 8b holds that figure to it as well.
    local maxTotal = action.maxTotalCopper
    local ceiling = type(maxTotal) == "table" and tonumber(maxTotal.copper) or nil
    -- A leaf with no number is a ceiling the plan set and the compiler could not
    -- resolve (`{reason = ...}`), and it is `readCapCopper`'s rule, not "no ceiling":
    -- nothing arms, in the unresolved unit cap's own shape.
    if maxTotal ~= nil and ceiling == nil then
        return nil, "client_error",
            { field = "cap", blocked = type(maxTotal) == "table" and maxTotal.reason or nil }
    end
    if ceiling ~= nil and total > ceiling then
        return nil, "cap_exceeded", { field = "maxTotal", was = ceiling, now = total }
    end

    -- Check 8a. Cap freshness. Past `capMaxAgeSeconds` the confirm affordance
    -- shows the age and needs a SECOND explicit press; past the hard multiple it
    -- disarms, because a cap nobody has refreshed in a month is not a number to
    -- spend money against however many times the player presses.
    -- PLAN ONLY: the player's own cap is not a plan-delivered figure with an age a
    -- plan declares, and the pane shows the market's drift beside it instead.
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

    -- Check 8c. A max price the player did not type (a plan's, or a line's copied from a
    -- synced list or saved from a figure) against the figure the surface read for this
    -- item at the press (`request.held`, never another player's; `false` where it read
    -- and nothing prices the item). Past the multiple the press asks, and only a yes
    -- naming that figure and that max price answers it. With nothing held it asks too,
    -- answered only by a yes naming that max price. A comparison, never a cap: the
    -- purchase is still bounded by the max price alone. An offer (a Watch item with no
    -- max price) is held the same way against a figure, and asks nothing where none is
    -- held: the listing's price is on the pane, and nobody chose a bound to question.
    local line = inputs.line
    local offered = inputs.offerCopper ~= nil
    -- A deal's price is held to what a vendor pays (D1), never to a figure here.
    if inputs.deal == nil
        and (isPlan or offered or (type(line) == "table" and HELD_CAP_BASES[line.capBasis])) then
        local held = type(request.held) == "table" and request.held or nil
        local heldCopper = held and tonumber(held.copper) or nil
        if heldCopper and (heldCopper < 1 or heldCopper ~= math.floor(heldCopper)) then
            held, heldCopper = nil, nil
        end
        local multiple = math.max(1, math.floor(tonumber(BBB.AH_BUY_CAP_HELD_MULTIPLIER) or 3))
        -- A yes that says which question it answered answers that one alone.
        local given = type(request.capOverHeldAck) == "table" and request.capOverHeldAck or nil
        if heldCopper and productSafe(heldCopper, multiple) and capCopper > heldCopper * multiple
            and not (given and given.kind ~= "spread" and given.held == heldCopper
                and given.cap == capCopper) then
            return nil, "cap_over_held", {
                capCopper = capCopper, heldCopper = heldCopper, multiple = multiple,
                basis = held.basis, source = held.source, asOf = held.asOf,
                fromScan = held.fromScan, fetchedAt = held.fetchedAt,
                offer = offered or nil, fill = inputs.ceiling ~= nil or nil,
            }
        end
        -- A fill the press shows with nothing held for the item: its dearest unit against
        -- its cheapest, or against the price this session's presses started buying the item's
        -- cheap part at (`fillStep`), asked before the first press, answered by a yes naming
        -- both.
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
        if not offered and heldCopper == nil and request.held ~= nil
            and request.capUnheldAck ~= capCopper then
            return nil, "cap_over_held", { capCopper = capCopper, unheld = true }
        end
    end

    -- Check 9. Funds, with NO rounding margin. An absent `GetMoney` fails closed:
    -- a purchase the player cannot afford is refused by the client anyway, and
    -- guessing "they can" spends a hardware event on a no-op.
    local okMoney, money = guarded(_G.GetMoney)
    if not okMoney or type(money) ~= "number" or money < total then
        return nil, "insufficient_funds",
            { field = "money", was = total, now = okMoney and money or nil }
    end

    -- Check 10. Copper-precision legality on the addressed modern lane, where the addon
    -- passes the amount (a commodity total is the server's own). Without copper values
    -- the grain is the silver: Blizzard's price sanitiser rounds to `COPPER_PER_SILVER`,
    -- the post lane's grain, read at call time.
    local grain = math.max(1, math.floor(tonumber(BBB.COPPER_PER_SILVER) or 100))
    if generation == "modern" and not commodity and not supportsCopperValues()
        and (total % grain) ~= 0 then
        return nil, "copper_precision_unsupported", { field = "total", now = total }
    end

    return {
        -- Which lane validated this, so the commit, the observation window, the
        -- pending row and the invoice match each record the purchase where it
        -- belongs: a plan's receipts and session progress, or the player's own line.
        lane = inputs.lane,
        taskUid = uid,
        taskRevision = inputs.taskRevision,
        planSequence = inputs.planSequence,
        deviceRef = inputs.deviceRef,
        requestedQty = inputs.requestedQty,
        -- The figures the pane showed for a local line, carried so the commodity
        -- lane's second click revalidates against exactly what the first one saw.
        lineQty = request.lineQty,
        lineCap = request.lineCap,
        -- The figure check 8c held the cap against and the yes it took, so a record
        -- handed back to the commit is held the same way.
        held = request.held,
        capOverHeldAck = request.capOverHeldAck,
        capUnheldAck = request.capUnheldAck,
        -- The remaining the surface showed, so a record handed back to the commit is
        -- re-checked against the same bound.
        shownRemaining = shown,
        generation = generation,
        family = family,
        press = pressOf(self, inputs),
        itemId = fresh.itemId,
        -- The name a buyer invoice will carry, resolved while it is warm: the legacy
        -- row states it, and the modern rows carry none, so the client's own item
        -- name stands in there. Without it a modern purchase's invoice could never
        -- be matched to it — neither confirmed nor claimed.
        itemName = fresh.name or row.name or clientItemName(self, fresh.itemId),
        -- A version's invoice may name the item's base name rather than the version's
        -- (`invoiceGap`), so a version line's purchase carries both.
        baseName = inputs.version ~= nil and clientItemName(self, fresh.itemId) or nil,
        page = rowPage,
        indexOnPage = tonumber(row.indexOnPage),
        auctionId = tonumber(row.auctionId),
        -- The row this was validated against, carried so the commodity lane's
        -- second click can run the same ten checks against the same listing
        -- rather than asking the surface to hold it across a server round trip.
        row = row,
        count = count,
        totalCopper = total,
        unitCopper = math.ceil(total / count),
        capCopper = capCopper,
        -- Set where the cap is a Watch item's offer and no max price of the player's.
        offerCopper = inputs.offerCopper,
        maxTotalCopper = ceiling,
        capAsOf = asOf,
        remaining = remaining,
        overDelivery = overDelivery,
        mode = action.mode,
        -- The commodity half. `totalCopper` above is the solve over the cached
        -- search response: the figure click 1 shows and the player agrees to. What
        -- click 2 pays is the server's quote, and a quote above this figure stops
        -- and shows both before any press can pay it — unless it is past the cap
        -- for N or the ceiling above, which no press pays (check 8b).
        commodity = commodity,
        quantity = commodity and count or nil,
        eligibleUnits = fill and fill.eligible or nil,
        marginalUnitCopper = fill and fill.marginalUnitCopper or nil,
        cheapestUnitCopper = fill and fill.cheapestUnitCopper or nil,
        -- Whether the press itself may be finished by the game's quote, and the dearest unit
        -- it was allowed: a dear one waits for a press of its own, whatever the surface asked.
        onePress = (request.onePress == true and commodity and inputs.lane == "local"
            and BBB.AH_BUY_ONE_PRESS ~= false and updatedClient(self)
            and tonumber(request.limitCopper) ~= nil and fill ~= nil
            and fill.marginalUnitCopper <= tonumber(request.limitCopper)) or nil,
        limitCopper = tonumber(request.limitCopper),
        -- The generation this attempt was validated under, so a commit armed at
        -- render time can be asked whether it still describes this client.
        armGeneration = request.armGeneration or generation,
    }
end

-- ── The observation window (section 9.5) ────────────────────────────────────

local attempt = nil          -- the outstanding attempt, or nil
local lastOutcome = nil      -- what the last closed window concluded
-- Why the standing two-stage purchase last ended, for the surface (the commodity two-stage
-- below); declared here so the window's close can say a confirm's window closed.
local lastPurchaseEnd = nil
local observeFrame = nil
local observeArmed = nil     -- the events this frame currently holds, or nil
local buyCalls = 0           -- money calls issued, across all three lanes
-- The game's refusals of any addon's protected call, heard by an item attempt's window on
-- Retail and WoW Forever: the arm token lives one frame, and the client may report one later.
-- `foreign` counts those naming another addon.
local refusalWatch = { events = { "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }, foreign = 0 }

-- The item call as the game may name it in a refusal. The item press attributes a refusal by
-- the same names (UI/Shopping.lua mountBuyConfirm), so the lane and the press take the same ones.
BBB.AH_BUY_ITEM_CALLS = { "C_AuctionHouse.PlaceBid", "PlaceBid", "C_AuctionHouse.PlaceBid()",
    "PlaceBid()" }
-- Commodity purchases OPENED (stage one), counted apart from the money calls: the two
-- stages are two clicks, and a commodity run adds one to each.
local startCalls = 0
-- A per-session ordinal in every attempt key: the server clock is floored to the
-- second, and two attempts on one task inside one second would otherwise share the
-- key the pending rows, the invoice match and the "I checked" press address.
local attemptSeq = 0

local settleAttempt
-- Defined with the invoice claims below (section 9.5a), which is where the rows it
-- writes are read.
local rememberBooked

-- Whether an attempt's observation window is still open. The lane holds ONE, and a
-- second money call inside it would overwrite it: the first attempt would never
-- write its result, never reach the pending rows, and never count toward its task.
local function attemptOutstanding()
    return attempt ~= nil and not attempt.done
end

-- The money movement every lane records, and the per-lane signals section 9.5's
-- table names. `BID_ADDED` is deliberately NOT a confirmation: it says the bid
-- reached the server, and an auction that did not clear at buyout is `unknown`
-- (decision O12), which is the honest word rather than a purchase nobody saw.
local MONEY_EVENT = "PLAYER_MONEY"
local ITEM_CONFIRM_EVENTS = { "AUCTION_HOUSE_PURCHASE_COMPLETED" }
-- `ITEM_PURCHASED` names the item, never the listing, so another listing of the same
-- item bought in the window raises it too: it confirms only beside this listing's own
-- payment (`itemPurchasePaid`).
local ITEM_WATCH_EVENTS = { "BID_ADDED", "ITEM_PURCHASED" }
-- The client's answer to a buyout it did not perform, which Blizzard's own buyout dialog
-- waits on beside the success. It carries an error code and no auction, so one raised by
-- another auction-house action in the window looks the same: it is recorded and weighed
-- when the window closes (`settleAttempt`), never settled on.
local ITEM_ERROR_EVENTS = { "AUCTION_HOUSE_SHOW_ERROR" }
local COMMODITY_CONFIRM_EVENTS = { "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASED" }
local COMMODITY_FAIL_EVENTS = { "COMMODITY_PURCHASE_FAILED" }

-- WHAT EACH SIGNAL'S ONE ARGUMENT IS, from AuctionHouseDocumentation and named
-- once, because the filter that keeps somebody else's purchase out of this
-- attempt's window is only as good as this table: `ITEM_PURCHASED(itemID)` and
-- `COMMODITY_PURCHASED(itemID, quantity)` name an ITEM, while `BID_ADDED(bidID)` and
-- `AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID)` name an AUCTION. Comparing an auction id
-- against an item id would drop every signal on one lane and let every foreign one
-- through on the other. The commodity success and failure carry NOTHING: the window and
-- the client-purchase watch (`noteClientPurchase`) are their only filter.
local SIGNAL_IDENTITY = {
    ITEM_PURCHASED = "itemId",
    COMMODITY_PURCHASED = "itemId",
    AUCTION_HOUSE_PURCHASE_COMPLETED = "auctionId",
    BID_ADDED = "auctionId",
}

-- Is this signal about THIS attempt? True where it names the attempt's own id, false
-- where it names another, nil where it names nothing (no payload, or an id the attempt
-- does not hold). The window is bounded to ten seconds, so nothing is accepted there
-- unless the window learned that the client's one purchase changed hands. Once it did,
-- the item alone could be either purchase's: `COMMODITY_PURCHASED` is ours only on our
-- own quantity too, and a pair a hand Start in the window also named could be either.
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

-- Whether `ITEM_PURCHASED`, heard for this attempt's item, is this listing's purchase: a
-- payment of exactly its total in the window, which heard no error and nothing naming
-- another listing or item.
local function itemPurchasePaid(row)
    if not row.itemNamed or row.erroredBy ~= nil or (row.foreignSignals or 0) > 0 then
        return false
    end
    for _, delta in ipairs(row.deltas) do
        if delta == row.totalCopper then return true end
    end
    return false
end

-- Whether the purse moved at all inside an attempt's window.
local function moneyMoved(row)
    for _, delta in ipairs(row.deltas) do
        if delta ~= 0 then return true end
    end
    return false
end

-- When an item attempt opened now stops taking a refusal as its own; nil with no frame clock,
-- which takes none.
function refusalWatch.deadline()
    local ok, now = guarded(_G.GetTime)
    if not ok or type(now) ~= "number" then return nil end
    return now + math.max(0, tonumber(BBB.AH_BUY_REFUSAL_SECONDS) or 1)
end

-- A call name as the refusal record keeps it (Probe.lua's cut), as the press compares it.
function refusalWatch.cut(name)
    local ok, held = guarded(BBB.ProtectionActionToken, BBB, name)
    if ok and type(held) == "string" then return held end
    return name
end

-- Whether a refusal's `action` names the item call.
function refusalWatch.named(action)
    if type(action) ~= "string" then return false end
    local said = refusalWatch.cut(action)
    for _, name in ipairs(BBB.AH_BUY_ITEM_CALLS) do
        if refusalWatch.cut(name) == said then return true end
    end
    return false
end

-- Whether anything in the window says the purchase happened: a confirmation, a signal naming
-- this listing, or the purse moving. A refusal is the attempt's only while nothing does.
function refusalWatch.bought(row)
    return row.confirmedBy ~= nil or row.namedOurs == true or moneyMoved(row)
end

-- Closes the outstanding item attempt refused, in the refusal's own `word`, unless the purchase
-- showed itself. Answers whether it did.
function refusalWatch.take(row, word)
    if refusalWatch.bought(row) then return false end
    row.refusedLate = word
    settleAttempt(BBB)
    return true
end

-- A refusal heard while an item attempt's window is open. One naming another addon is counted
-- and nothing more; one naming this addon and the item call inside AH_BUY_REFUSAL_SECONDS of
-- it closes the attempt refused, nothing bought and nothing left unconfirmed, as the post
-- lane's steps.fallBack does; the press settles refused (its `calls`), which is the guided row's.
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

-- Armed only while an attempt is outstanding, on a private unnamed frame: AceEvent binds
-- one callback per (addon, event), so a fan-out registration would replace Gold.lua's
-- `PLAYER_MONEY`. A lane with an explicit success or failure event settles on it; the
-- legacy lane has none and runs to the deadline.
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
                -- An event naming ANOTHER listing is somebody else's purchase, and
                -- attributing it here would confirm one that never happened. On the
                -- commodity lane it also says the client's one purchase was theirs.
                local ours = signalIsOurs(attempt, event, first, second)
                if ours == false then
                    attempt.foreignSignals = (attempt.foreignSignals or 0) + 1
                    if attempt.commodity then attempt.foreignPurchase = true end
                    return
                end
                -- A signal naming nothing, once the client's purchase changed hands
                -- inside the window, may be the other purchase's.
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
    -- One `pcall` per registration: `RegisterEvent` raises on an event the client
    -- does not publish, and a client missing one of them still closes its window
    -- honestly at `unknown`.
    for _, event in ipairs(events) do
        if pcall(observeFrame.RegisterEvent, observeFrame, event) then
            armed[event] = true
        end
    end
    observeArmed = armed
end

-- The events one attempt listens to, by lane.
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

-- Record an attempt whose window closed at `unknown`, for §9.6 state (d) and the
-- invoice matcher. Bounded for each character at each market: room is made from rows no
-- invoice can confirm any more, then from attempts an error closed (they hold no task),
-- oldest first, and never from an attempt that may have bought, whose row holds its line
-- (`pendingFull` refuses the press while this character's fill its bound).
local function rememberPending(self, row)
    local rows = pendingTable(self)
    if not rows then return end
    -- Through StoredBound, like `pruneProgress`: `#rows >= cap` against a NaN or an
    -- infinity never holds, and the store then grew without limit.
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

-- Book `count` more units against a plan task and answer its new running total and the
-- total before. The total starts from the larger of the plan's figure and this store's
-- (`BBB:AHBuyRemaining`'s maximum), at the task's highest row whatever revision the
-- purchase names. It is what a receipt reports: the server keeps the highest progress it
-- is told (`GREATEST(stored, reported)`), so a per-purchase count would understate it.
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

-- The task's own completion, ONCE: on the purchase that carried its running total
-- across the quantity the plan asked for. A pre-attempt display affordance never
-- reaches the counter (see BBB:AHBuyRemaining), so a completion here always has
-- purchases behind it.
local function completeIfReached(self, row, requested, total, before)
    requested = tonumber(requested)
    if requested == nil or total < requested or before >= requested then return end
    receipt(self, "task_completed", {
        planSequence = row.planSequence,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        deviceRef = row.deviceRef,
    })
end

-- A purchase the client confirmed, booked once: the task's running total and its result
-- row (or the player's own line), the ledger evidence, and its buyer invoice remembered as
-- already booked. Reached from the window's own success, and from a completion heard after
-- an error closed the window (`watchLate`).
local function bookConfirmed(self, row)
    -- The quantity the CLIENT AGREED TO: the stack that was addressed, or on the
    -- commodity lane the N that was passed to the confirm call. Never the quantity a
    -- success event happened to carry and never a bag delta — inferring one from bags
    -- is prohibited by the spec in those words, because mail delivery, stack merging
    -- and concurrent loot all move bags.
    if row.lane == "local" then
        -- THE LOCAL LANE WRITES NO TASK-LANE RECEIPT: there is no task. The purchase is
        -- recorded on the player's own line instead.
        if callable(self.ShoppingLocalRecordBought) then
            pcall(self.ShoppingLocalRecordBought, self, row.taskUid, row.count)
        end
        -- A deal line is booked on Watch's Deals mode, whatever the surface reports after it.
        if callable(self.WatchDealBought) and type(row.taskUid) == "string" then
            pcall(self.WatchDealBought, self, row.taskUid, row.count)
        end
    else
        -- Booked FIRST, so the result row carries the task's running total
        -- (`bookProgress` says why the server needs the total, not this count).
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
    -- The ledger evidence, on the `ledger` lane through its own admission gate,
    -- independently of the receipt above: the client confirmed this purchase, so it is
    -- booked here rather than hours later from its invoice.
    local total, count = tonumber(row.totalCopper), tonumber(row.count)
    if callable(self.RecordLedgerObservation) and total and count then
        pcall(self.RecordLedgerObservation, self, "purchase_observed", {
            basis = "client_event",
            itemId = row.itemId,
            itemName = row.itemName,
            qty = count,
            totalCopper = total,
            -- Only where the division is EXACT, as on the invoice path.
            unitCopper = (count > 0 and total % count == 0) and (total / count) or nil,
            press = row.press,
        })
    end
    -- Every lane sends a buyer invoice afterwards (the commodity lane included, on WoW
    -- Forever), and that invoice is this purchase, already booked: remembered so
    -- neither this lane's sweep nor the mail lane books it a second time.
    if total and count then
        local realmKey, unnamed = stand.key(self)
        local who = BBB:GetPlayerName()
        local okNow, now = guarded(self.ServerNow, self)
        local held = {
            itemName = row.itemName,
            baseName = row.baseName,
            count = count,
            buyoutCopper = total,
            realmFaction = realmKey,
            character = (type(who) == "string" and who ~= "") and who or nil,
            at = (okNow and type(now) == "number") and math.floor(now) or row.at,
        }
        if unnamed then stand.unkeyed[held] = true end
        rememberBooked(self, held, (okNow and type(now) == "number") and math.floor(now) or nil)
    end
end

-- The row an invoice can confirm an attempt by, for §9.6 state (d) and the invoice
-- matcher. `failedOnError` marks an attempt the client's error closed `failed`: it holds
-- no task (`BBB:AHBuyPending` leaves it out), and only its invoice reads it.
local function pendingRow(self, row, failedOnError)
    local isLocal = row.lane == "local"
    local realmKey, unnamed = stand.key(self)
    local who = BBB:GetPlayerName()
    local held = {
        attemptKey = row.attemptKey,
        failedOnError = failedOnError or nil,
        -- The lane the attempt was made on, so the invoice that confirms it
        -- later credits the player's own line rather than writing a receipt.
        lane = isLocal and "local" or nil,
        taskUid = row.taskUid,
        taskRevision = row.taskRevision,
        -- The plan identity, frozen HERE. Section 9.5a emits the confirmation
        -- against the ORIGINAL attempt's key, and the match happens minutes to
        -- hours later — by which time the resident plan is very likely another
        -- sequence, or gone. Reading it then would attribute one plan's purchase
        -- to another's task.
        planSequence = row.planSequence,
        deviceRef = row.deviceRef,
        -- The quantity the task asked for, frozen with the rest, so the invoice
        -- that confirms this attempt hours later can say whether it completed
        -- the task without reading a plan that has likely moved on.
        requestedQty = (not isLocal) and row.requestedQty or nil,
        itemId = row.itemId,
        itemName = row.itemName,
        baseName = row.baseName,
        count = row.count,
        buyoutCopper = row.totalCopper,
        press = row.press,
        at = row.at,
        -- WHOSE mailbox may confirm this. `pending` is account-wide while an
        -- invoice is read on one character standing at one mailbox, and Classic
        -- auction houses are faction-split — so without these an alt could
        -- confirm a purchase made on another realm's other faction.
        realmFaction = realmKey,
        character = (type(who) == "string" and who ~= "") and who or nil,
    }
    if unnamed then stand.unkeyed[held] = true end
    return held
end

-- ── The late completion ─────────────────────────────────────────────────────
--
-- AUCTION_HOUSE_SHOW_ERROR names no auction, so the error that closed an item-lane
-- attempt `failed` may be another action's, with our buyout still queued behind it. For
-- `AH_BUY_LATE_WATCH_SECONDS` after its window the attempt listens on a frame of its own:
-- the completion naming its auction books it, and so does its item named beside a payment
-- of exactly its total, heard while no other attempt is open and nothing has named
-- another auction. Past the watch its pending row is what the buyer invoice confirms.
local late = { rows = {}, frame = nil, armed = false }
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

-- Once: the flagged pending row is retired first, and where it is already gone (an
-- invoice confirmed the attempt) nothing is booked twice. A booking spends the payment
-- and item every other watched attempt heard.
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
        -- Two watched attempts on one item could each take the same purchase.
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

-- WHAT LEFT THE PURSE FOR A COMMODITY PURCHASE, where it can be pinned on this purchase
-- alone: `ConfirmCommoditiesPurchase` takes no price, so the server charges its own quote
-- at that instant, which need not be the one confirmed. One movement in the window (a
-- delta heard, or the purse's fall the client has not announced yet), a debit, and
-- nothing in the window naming another purchase; else nil, and the quote stands.
-- The debit must be one this purchase could make: the quote, or no less than N of the
-- cheapest unit the confirm's solve admitted and no more than check 8b lets N cost (the
-- cap for N, and the plan's ceiling where it sets one). Outside that band the movement is
-- somebody else's (a deposit, postage, a debit netted with an income), and the purchase's
-- own fall may still be to come.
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

-- Close the outstanding attempt's window and record what happened: on the window's own
-- deadline, the client's success or failure event, or a refusal at the call site.
-- Idempotent: a settled attempt settles once. Answers the outcome word it recorded, or
-- nil where there was nothing outstanding.
settleAttempt = function(self)
    local row = attempt
    if not row or row.done then return lastOutcome and lastOutcome.outcome or nil end
    row.done = true
    disarmObserver()

    local outcome, failure, wireReason = "unknown", nil, nil
    local errorClosed = false

    -- The refusal question FIRST. A client that refused the call did not perform
    -- it, whatever the money did — and a refusal that is ours is a VISIBLE failure
    -- rather than the silent `unknown` invariant 9 exists to prevent.
    local okRefusal, refusal = guarded(self.WorkflowActionRefusal, self, row.token)
    if okRefusal and refusal ~= nil and refusal ~= "unknown" then
        outcome, failure, wireReason = "failed", "protection_refused", refusal
    elseif row.confirmedBy then
        -- THE CLIENT SAID SO. Only the modern lanes publish an event that means
        -- "this purchase happened", and where one arrived it outranks every
        -- inference, a refusal reported after the call included: a money delta is
        -- evidence, a success event is testimony.
        outcome = "confirmed"
    elseif row.refusedLate ~= nil then
        outcome, failure, wireReason = "failed", "protection_refused", row.refusedLate
    elseif row.failedBy then
        outcome, failure, wireReason = "failed", "purchase_failed", "unknown_failure"
    elseif row.erroredBy and not moneyMoved(row) and not row.namedOurs then
        -- The client said the purchase did not happen, nothing in the window named it
        -- and no money moved. The error names no auction, so the attempt stays
        -- claimable: its completion heard late (`watchLate`), or its invoice.
        row.failedBy = row.erroredBy
        outcome, failure, wireReason = "failed", "purchase_failed", "unknown_failure"
        errorClosed = true
    elseif next(row.confirmEvents) == nil then
        -- THE ONLY IN-WINDOW POSITIVE SIGNAL ON THE LEGACY LANE. Exactly one money
        -- movement, exactly equal to what the listing cost. A second money event
        -- inside the window means something else moved money too, and attributing
        -- the pair to this purchase would write a figure nobody observed into
        -- ledger evidence. A lane that HAS a success event never falls back to
        -- this rule: silence there is silence, not a purchase.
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

    -- THE LOCAL LANE WRITES NO TASK-LANE RECEIPT, in any outcome: there is no task.
    local isLocal = row.lane == "local"

    if outcome == "confirmed" then
        -- The charge, where it differs from the quote, is what is booked, remembered for
        -- the buyer invoice and said; the quote rides along so the bar names both. Where
        -- the purse pins no charge on the purchase, the quote is booked and the charge is
        -- marked unconfirmed.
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
        -- Two failures, two shapes on the wire. A refused call is `client_error` on the
        -- result row, with `action_blocked` or `action_forbidden` on the `task_blocked`
        -- row beside it; a purchase the client accepted and then reported failed settles
        -- `failed` / `unknown_failure` on the result row alone (no `task_blocked` word
        -- exists for it). Neither names a family: this is one attempt's fact.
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
        -- UNKNOWN IS NOT ZERO: no `progress` field at all, and the attempt stays
        -- outstanding so render state (d) can show it.
        details.payload = { result = "unknown" }
        receipt(self, "action_result_observed", details)
    end
    if outcome == "unknown" or errorClosed then
        rememberPending(self, pendingRow(self, row, errorClosed))
    end
    if errorClosed then watchLate(row) end
    -- A stackable's confirm whose window closed on anything but the game's refusal of it left
    -- the client nothing to hand back: no refusal reported later acts on it
    -- (BBB:AHBuyRefusedConfirm).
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
        -- A confirmed commodity purchase only: whether `totalCopper` is what left the purse.
        chargeConfirmed = row.chargeConfirmed,
        deltas = #row.deltas,
        commodity = row.commodity or false,
        signal = row.confirmedBy or row.failedBy or nil,
        clientError = row.clientError,
    }
    attempt = nil
    return outcome
end

--- PLAYER_LOGOUT, which a /reload fires too, through the Collectors fan-out ahead of the
--- saved-data budget: an attempt whose window is still open rests unconfirmed, so the next
--- session holds its line rather than offering it again.
function BBB:OnAHBuyLogout()
    if attemptOutstanding() then settleAttempt(self) end
end

--- What the last closed observation window concluded, as a fresh record.
function BBB:AHBuyOutcome()
    if lastOutcome == nil then return nil end
    local out = {}
    for key, value in pairs(lastOutcome) do out[key] = value end
    return out
end

-- ── The commit (section 10.2) ───────────────────────────────────────────────

-- One money call, three lanes: the attempt record, the attempt receipt, the arm token,
-- the observation window and its deadline are identical whichever call is about to be
-- made. `invoke` is the only thing that differs, and it is called exactly once.
local function issueMoneyCall(self, prepared, callName, fn, ...)
    local args = { ... }
    local argc = select("#", ...)
    -- The attempt's own identity, frozen before the call so the outcome, the
    -- pending row and (later) the invoice match all key off ONE value.
    local okNow, now = guarded(self.ServerNow, self)
    attemptSeq = attemptSeq + 1
    local attemptKey = ("%s%s@%s:%s:%d#%d"):format(
        prepared.lane == "local" and "local:" or "", prepared.taskUid,
        tostring(prepared.taskRevision), tostring(prepared.planSequence),
        (okNow and type(now) == "number") and math.floor(now) or 0, attemptSeq)

    -- The attempt receipt goes out BEFORE the protected call, because after it the
    -- only honest thing to say is "we do not know": it is the record that money
    -- MAY have moved. A PLAN task only: a line on the player's own list has no task
    -- for a task-lane receipt to be about, and its record is the line's own count.
    local isLocal = prepared.lane == "local"
    -- The pending-action token, taken before anything of the attempt is written, so a raise
    -- in it leaves no receipt and no open window behind. Set before the protected call so
    -- the global `ADDON_ACTION_*` events are attributed to THIS call and to nothing else;
    -- both spellings of the function name normalise to one token inside Bridge, so a client
    -- reporting `C_AuctionHouse.PlaceAuctionBid` is still ours.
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
        -- The confirm's own solve and caps, which bound the charge `commodityCharge` books.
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
    if updatedClient(self) and callable(self.AddEventListener) then
        pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnAHBuyLogout")
    end

    local pending = attempt
    pending.token = token

    buyCalls = buyCalls + 1
    -- ONE CALL. Not a loop, not a retry, not a queue drain: whatever the client
    -- answers, this click is spent. A client that answers its success event inside
    -- the call has already settled this attempt by the time it returns, which is
    -- why everything below reads `pending` rather than the live slot.
    pcall(fn, unpack(args, 1, argc))

    -- The synchronous half of the refusal question. A client that reports the
    -- refusal at the call site has already answered; one that reports it on a
    -- later frame is caught when the window closes.
    local okRefusal, refusal = guarded(self.WorkflowActionRefusal, self, pending.token)
    if okRefusal and refusal ~= nil and refusal ~= "unknown" then
        if attempt == pending then settleAttempt(self) end
        return true, prepared
    end
    if pending.done then return true, prepared end

    -- The window's deadline. NOT a retry and not an action: the only thing it does
    -- is decide what to record.
    local timer = _G.C_Timer
    if type(timer) == "table" and callable(timer.After) then
        local seconds = math.max(0, tonumber(BBB.AH_BUY_OBSERVE_SECONDS) or 10)
        pcall(timer.After, seconds, function()
            if attempt ~= pending then return end
            settleAttempt(self)
        end)
    else
        -- No clock to wait on is not a licence to claim success.
        settleAttempt(self)
    end
    return true, prepared
end

-- ── The commodity two-stage (section 9.4 steps 1-9) ─────────────────────────
--
-- Two clicks, one purchase, and a server round trip between them: stage one asks the
-- server to quote `(itemID, N)`, stage two pays it. N is frozen at click 1 (any change
-- needs a fresh click 1); the confirm arms only on a live quote with the
-- throttled-message system ready (the client restricts `StartCommoditiesPurchase`, not
-- `ConfirmCommoditiesPurchase`). The server's `COMMODITY_PRICE_UPDATED` total is the
-- quote, believed whatever its averaged unit says; an event without one quotes nothing. A
-- rise stops once, showing both figures, and only the next press at the new figure pays
-- it; a total above the cap for N, or the plan's `maxTotalCopper`, hands the purchase back.

local purchase = nil            -- the standing two-stage purchase, or nil
local quoteFrame = nil
local quoteArmed = nil
-- Our own Start or Cancel in flight, `{ kind, itemId?, quantity? }`, saved and restored
-- around each call so a nested one (a quote answered inside our Start that cancels)
-- leaves the outer marker standing for the outer call's hook (`noteClientPurchase`).
local ownCall = nil
local hookedHouse = nil         -- the namespace whose two purchase calls are hooked

-- The client signals that move a standing purchase. `AUCTION_HOUSE_CLOSED` is
-- teardown: a quote outliving the window it was taken in is a purchase the player
-- can no longer see.
local QUOTE_EVENTS = {
    "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE",
    -- Retail's answer to a self-found character in place of a quote; a client that does not
    -- publish it refuses this registration alone.
    "COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_CLOSED",
    -- The client's commodity rows were read again, which is what a recheck waits on
    -- (`maybeRecheck`).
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

-- ABSENT MEANS READY, with the rolling window as the sole gate (section 10.1's
-- standing absence rule): a client that publishes no readiness predicate has no
-- readiness state to wait for, and refusing forever there would disarm the lane on
-- every client that never had the gate.
local function throttleReady()
    local ns = modernNamespace()
    if not ns or not callable(ns.IsThrottledMessageSystemReady) then return true end
    local ok, ready = guarded(ns.IsThrottledMessageSystemReady)
    if not ok then return true end
    return ready == true
end

-- Seconds left on the standing quote, or nil where this client publishes none.
local function quoteSecondsLeft()
    local ns = modernNamespace()
    if not ns or not callable(ns.GetQuoteDurationRemaining) then return nil end
    local ok, value = guarded(ns.GetQuoteDurationRemaining)
    if not ok then return nil end
    return tonumber(value)
end

-- Give the client its purchase back and forget ours. Every exit from the standing
-- state goes through here, so a cancelled purchase can never leave the client
-- holding a quote this addon has stopped tracking. A purchase another window took
-- (`noteClientPurchase`) is already forgotten, so this never cancels theirs.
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

-- The quote's total, or nil where the event carried none this addon can pay
-- exactly: a positive whole number of copper inside the exact-integer range. The
-- event's UNIT is not consulted — on a blended fill it is an integer average that
-- no multiplication turns back into the total the server charges.
local function readQuoteTotal(value)
    local total = tonumber(value)
    if total == nil or total ~= total or total <= 0 or total ~= math.floor(total) then
        return nil
    end
    if total > (tonumber(BBB.MAX_EXACT_PRODUCT) or 2 ^ 53) then return nil end
    return total
end

-- One quote, and only the server's. An event that carries no readable total
-- quotes nothing: the figure held before it is no longer the server's either, so
-- it goes too, and the affordance stands down until a quote this addon can stand
-- behind arrives — or the wait deadline hands the purchase back.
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

-- The standing difference between the figure the player agreed to and the one
-- the server is asking, as `{ was, now }`, or nil where they agree.
local function quoteDiff(standing)
    local quote = standing and standing.quote
    if not quote then return nil end
    if standing.agreedCopper == quote.totalCopper then return nil end
    return { was = standing.agreedCopper, now = quote.totalCopper }
end

-- Whether the server is asking more than the player agreed to, and the confirm has
-- not yet stopped to show them that figure. A purchase whose agreed figure is
-- unknown counts as risen: nothing says the player saw any number at all.
local function riseUnshown(standing)
    local quote = standing and standing.quote
    if not quote then return false end
    local agreed = standing.agreedCopper
    if agreed ~= nil and quote.totalCopper <= agreed then return false end
    return standing.shownChange ~= quote.totalCopper
end

-- Check 8b's aggregate half against the frozen caps, for the read-time arm: the
-- `{ field, was, now }` of a breach, `false` where the product is not exact, or nil.
-- The cap for N first, then the plan's ceiling on the whole purchase: both bind the
-- figure the confirm would pay, so a quote past either is a breach and never a rise.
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

-- A quote over the total a line with no max price showed: the rows are read again before the
-- purchase goes back, and where its units, none dear, add up to that quote, it stands at the new
-- figure for the press that sees both. An item nothing prices has no such second look.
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
    -- The press solves these rows again, and pays the quote it stands over (riseUnshown).
    standing.maxTotalCopper = solved.totalCopper
end

-- The recheck standing for the quote the purchase holds NOW, or nil: one made for an
-- earlier figure says nothing about this one.
local function recheckFor(standing)
    local quote = standing and standing.quote
    local held = standing and standing.recheck
    if not quote or type(held) ~= "table" or held.total ~= quote.totalCopper then
        return nil
    end
    return held
end

-- Check 8b's per-unit half, which no figure the server sends can prove: the `{ field,
-- was, now }` of a quote above what N costs over the units the search rows show at or
-- under the cap, and the refusal word, or nil where the rows explain the quote (a blended
-- total under `cap x N` can still include units above the cap). `proven` is the confirm's
-- own solve; the read-time arm re-solves only for a quote that differs from the click-1
-- estimate. A quote above it is held to the larger of the estimate (what the player
-- agreed to) and the fresh solve, so a cheaper row refresh is not a moved listing. One
-- below it is paid only over rows read after it, where the frozen-N solve finds every unit
-- at or under the cap and adds up to at least the quote: a cheaper blend can still hold a
-- unit far over the cap, and rows that add up to less than the quote do not explain it.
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
-- `unprovenFill` proves a rise only over the rows the client holds, which may simply be
-- older than the quote. So before a rise is handed back, and before a quote under the
-- estimate is paid at all, the lane asks the client to re-read that item's rows
-- (`RefreshCommoditySearchResults`, one throttled message on the coordinator's budget),
-- once per quoted figure, holding the purchase under `listing_rechecking`; the next press
-- is judged against the answer. A read, never a press. With no refresh, a spent budget or
-- no answer, either quote is handed back as `listing_moved`.

-- The surfaces that paint a standing purchase, told that its state moved on an event
-- they do not hear, through their published refresh method (the coordinator's
-- `READINESS_SURFACES` precedent).
local function announcePurchase(self)
    local fn = self.ShoppingRefresh
    if callable(fn) then pcall(fn, self) end
end

-- Whether the standing quote waits on a re-read of the rows: asked for, or waiting for
-- the client's gate to let it go out, and not yet answered.
local function recheckPending(standing)
    local held = recheckFor(standing)
    return held ~= nil and (held.state == "requested" or held.state == "waiting")
end

-- Send the recheck, or say why it cannot go. Its state after the attempt:
-- `requested` (sent; `answered` once the rows arrive, possibly inside the call),
-- `waiting` (the client's gate or the coordinator's window is shut for now; the ready
-- event tries again) or `failed` (no refresh on this client, the visit's budget spent,
-- or a raise).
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
            -- A countdown is a wait that frees itself; none is a visit's budget spent,
            -- which only reopening the auction house frees.
            held.state = retryAfter ~= nil and "waiting" or "failed"
            return
        end
    end
    held.state = "requested"
    -- Set BEFORE the call: a client holding the answer delivers it inside the call.
    local sent = pcall(ns.RefreshCommoditySearchResults, standing.itemId)
    if not sent and held.state == "requested" then held.state = "failed" end
end

-- Ask for a recheck of the standing quote if it needs one: under the click-1 estimate,
-- or above the figure the player agreed to, inside both caps (a breach is a breach
-- whatever the rows say) and above what the rows the client holds show N costing; and not
-- already asked about.
-- Run on the quote's own event, never on a read.
local function maybeRecheck(self)
    local standing = purchase
    if not standing or not standing.quote or recheckFor(standing) ~= nil then return end
    if capBreach(standing) ~= nil and not fillStep.mayRise(standing) then return end
    if unprovenFill(self, standing) == nil then
        -- A figure that needs no recheck retires one asked about an earlier figure:
        -- the purchase may be armed over this one, and that recheck's deadline would
        -- hand it back as a listing that moved.
        standing.recheck = nil
        return
    end
    local held = { total = standing.quote.totalCopper, state = "waiting" }
    standing.recheck = held
    sendRecheck(self, standing, held)
    if held.state == "failed" then return end
    -- The rows get the quote's own wait to answer. Past it the purchase is handed back
    -- exactly as it was before the recheck existed: the deadline CANCELS and never
    -- acts, like the quote wait's.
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

-- The client's gate reopened: a recheck that was waiting for it goes out now.
local function retryRecheck(self)
    local held = recheckFor(purchase)
    if held == nil or held.state ~= "waiting" or not throttleReady() then return end
    sendRecheck(self, purchase, held)
    if held.state == "failed" then announcePurchase(self) end
end

-- The client's rows for an item were read again. Any results event for the item the
-- purchase is buying answers its recheck: whoever asked, the rows are newer than the
-- quote they are checking.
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

-- WHOSE PURCHASE THE CLIENT HOLDS. One, whoever started it, and nothing it says names
-- it, so the two calls that change it are post-hooked. A Start or Cancel that is not
-- ours (Blizzard's Buy Now, its dialog hiding, another addon) ends a standing purchase
-- of ours as `superseded` WITHOUT a cancel, since the client's purchase is somebody
-- else's now, and after a foreign Start an attempt in its window takes no outcome that
-- names nothing as its own. State only: the pane is told on the next frame, never from
-- inside the caller's secure call.
local function noteClientPurchase(kind, itemId, quantity)
    local mine = ownCall
    if mine ~= nil and mine.kind == kind and (kind == "cancel"
        or (mine.itemId == tonumber(itemId) and mine.quantity == tonumber(quantity))) then
        return
    end
    if kind == "start" and attempt ~= nil and not attempt.done and attempt.commodity then
        attempt.superseded = true
        -- The pair it named: a purchase the client then names by that same pair could
        -- be either (`signalIsOurs`).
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
        -- A fresh purchase of ours for the same task, opened before this frame, stands.
        if purchase ~= nil and purchase.taskUid == standing.taskUid then return end
        if purchase == nil then disarmQuoteWatch() end
        if callable(BBB.ShoppingPurchaseSuperseded) then
            pcall(BBB.ShoppingPurchaseSuperseded, BBB, standing.taskUid)
        end
        announcePurchase(BBB)
    end)
end

-- Once per namespace table. `hooksecurefunc` raises on a member the client does not
-- publish, so each is guarded; where neither takes, the window is the only filter.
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
                    -- The listings behind the quote are gone. There is no figure to
                    -- confirm at, so the purchase ends rather than standing armed
                    -- over nothing.
                    cancelPurchase(BBB, "quote_unavailable")
                elseif event == "COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND" then
                    -- No quote will come: a self-found character may not buy here.
                    cancelPurchase(BBB, "self_found")
                elseif event == "AUCTION_HOUSE_CLOSED" then
                    cancelPurchase(BBB, "ah_closed")
                end
                -- The ready event arms nothing: the arm is evaluated at READ time. It
                -- lets a recheck that was waiting for the gate go out, and asks the
                -- surface that question again, since nothing else repaints a pane
                -- still saying the game is catching up.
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

-- Stage one. NOT a money call: it asks the server for a price and moves nothing,
-- so it writes no attempt receipt — the record that money may have moved belongs
-- to the call that may move it.
local function startCommodityPurchase(self, prepared)
    local ns = modernNamespace()
    if not ns or not callable(ns.StartCommoditiesPurchase)
        or not callable(ns.ConfirmCommoditiesPurchase) then
        return false, "unsupported_client"
    end
    watchClientPurchase(ns)
    -- The client holds ONE quote, so a purchase already standing is cancelled
    -- before another is opened rather than quoted over.
    if purchase then cancelPurchase(self, "quantity_changed") end
    local okNow, now = guarded(self.ServerNow, self)
    local standing = {
        -- The lane and the line figures the pane showed, so click two revalidates
        -- the same line the same way click one did.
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
        -- What the player agreed to: the total the button showed when they pressed
        -- click 1. A server total above it stops once and shows both; the press
        -- that follows at the new figure is what moves it.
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
        -- The client refused stage one. NOTHING economic happened — no money call
        -- was made — so no attempt/result pair is written; the block is the visible
        -- record, and the family degrades to the mechanism the player can still
        -- use rather than re-running a call the client just refused. A plan task
        -- only: a line on the player's own list has no task to block.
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

    -- The quote's own deadline. It CANCELS and never acts: a purchase the server
    -- never quoted must not sit on the client forever, and nothing here can arm.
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

-- The standing commodity purchase as the surface renders it, or nil plus the record of
-- how the last one ended. The arm is evaluated here, at read time, never by a timer. A
-- standing purchase answers `armed` and, where not, the `reason` (a
-- `BBB.AH_BUY_REFUSALS` member) with its `reasonDetail`; `requote` is the standing
-- `{ was, now }` between the agreed figure and the server's, and `agreedCopper` the agreed
-- figure. The last end is `{ reason, taskUid, itemId, quantity }`: `reason` a refusal
-- word, `submitted` where the confirm call went out, `settled` once that call's window
-- closed on anything but the game's refusal of it, or nil where the player cancelled.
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
        -- The refusals the confirm would make over the server's figure, named here
        -- so the pane says them before the press rather than after it.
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
            -- The rows are being read again; the figure behind the refusal is only
            -- what the old rows show.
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

--- The quote's own event as a surface's press hears it, before this file's own listener may
--- have: recorded now exactly as that listener records it (the listener's second hearing
--- changes nothing), so the pane can draw the server's figure inside the same event.
function BBB:AHBuyHearQuote(unit, total)
    if not purchase then return false end
    recordQuote(self, unit, total)
    maybeRecheck(self)
    return purchase ~= nil and purchase.quote ~= nil
end

--- The client read `itemId`'s rows again, as a surface's press hears it, before this file's own
--- listener may have: noted now as that listener notes it, whose second hearing changes nothing.
function BBB:AHBuyHearRows(itemId)
    if not purchase then return false end
    noteRowsRead(self, itemId)
    return true
end

--- The surface drew both figures of the standing quote's rise, the total its press showed and
--- `total`: the next press at exactly that figure is the player's yes to it. Answers whether
--- that rise stands.
function BBB:AHBuyRiseShown(taskUid, total)
    if purchase == nil or purchase.taskUid ~= taskUid or purchase.quote == nil
        or purchase.quote.totalCopper ~= tonumber(total) or not riseUnshown(purchase) then
        return false
    end
    purchase.shownChange = purchase.quote.totalCopper
    return true
end

-- Give the client its standing purchase back — teardown, a dismissal, or a cap
-- breach the surface saw first. Idempotent and never raises. Answers whether
-- anything was cancelled.
function BBB:AHBuyCancelPurchase(reason)
    return cancelPurchase(self, type(reason) == "string" and reason or nil)
end

--- A step the client refused, as the press's own refusal probe attributed it (Retail and WoW
--- Forever). An item purchase's attempt still open for `taskUid` settles refused, unless the
--- purchase showed itself in its window (refusalWatch.take). A second step's attempt settles
--- refused rather than unknown, and the purchase the client still holds, which this file let
--- go of as the confirm went out, is handed back once. A purchase whose window already closed
--- otherwise is not acted on. `word` is the refusal's own (`action_blocked` or
--- `action_forbidden`). Answers whether it was.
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

--- Whether the lane's item attempt for `taskUid` has shown its purchase (refusalWatch.bought:
--- a confirmation, the listing named ours or the purse moved) while its window is open, or its
--- window closed confirmed (Retail and WoW Forever). A refusal heard then settles nothing, on
--- the press as on the lane.
function BBB:AHBuyAttemptShown(taskUid)
    if not updatedClient(self) or taskUid == nil then return false end
    local row = attempt
    if row == nil then
        -- The window closed confirmed before the press heard of it: the purchase happened.
        local last = lastOutcome
        return last ~= nil and last.taskUid == taskUid and last.commodity ~= true
            and last.outcome == "confirmed"
    end
    if row.commodity or row.taskUid ~= taskUid then return false end
    return refusalWatch.bought(row) == true
end

--- Whether the game's message gate admits a purchase's message now: the readiness read
--- click two waits on, absent or raising read open.
function BBB:AHBuyGateOpen()
    return throttleReady()
end

-- Click 2: pay the quote the player is looking at. **Call this from inside the OnClick
-- handler of a button the player pressed**, or with `onePress` from that press's own finish
-- over the game's answer to it (UI/Confirm.lua): the client does not restrict
-- `ConfirmCommoditiesPurchase`, so nothing else keeps it from a timer. Every refusal
-- happens before the call. `request` is `{ taskUid?, taskRevision?,
-- quantity?, totalCopper?, row?, onePress? }`, where `quantity` and `totalCopper` are what
-- the surface showed, and a mismatch stops. `onePress` pays only what the first press itself
-- agreed to: a purchase begun as one, at or under the total it showed. Answers whether the
-- call was issued, the prepared record or the refusal word, and the detail.
function BBB:AHBuyConfirm(request)
    ensureRegistered(self)
    if type(request) ~= "table" then return false, "client_error" end
    if not purchase then return false, "no_purchase_started" end
    if request.taskUid ~= nil and request.taskUid ~= purchase.taskUid then
        return false, "no_purchase_started", { taskUid = purchase.taskUid }
    end
    -- ONE ATTEMPT AT A TIME: the purchase stands, and the press that follows the
    -- last window's close pays it.
    if attemptOutstanding() then return false, "awaiting_client_confirmation" end

    -- N FROZEN AT CLICK 1. A different quantity is not a quantity the server
    -- quoted, so the purchase is cancelled and the player starts again — the one
    -- branch that cannot confirm at a pair the server never priced.
    local asked = tonumber(request.quantity)
    if asked ~= nil and asked ~= purchase.quantity then
        local was = purchase.quantity
        cancelPurchase(self, "quantity_changed")
        return false, "quantity_changed", { was = was, now = asked }
    end
    -- The remaining the surface shows now (its stock offset), read in this click: a frozen
    -- N past it is handed back rather than paid.
    local shown = request.shownRemaining
    if shown ~= nil and not wholeCount(shown) then
        return false, "client_error", { field = "shownRemaining" }
    end
    if shown ~= nil and purchase.quantity > shown then
        local was = purchase.quantity
        cancelPurchase(self, "quantity_changed")
        return false, "quantity_changed", { was = was, now = shown }
    end

    -- The server's figure or nothing: a purchase whose quote carried no total this
    -- addon can read has nothing to pay at, and no estimate stands in for one.
    if not purchase.quote then
        return false, purchase.reason or "quote_unavailable"
    end
    local left = quoteSecondsLeft()
    if left ~= nil and left <= 0 then
        cancelPurchase(self, "quote_expired")
        return false, "quote_expired"
    end
    if not throttleReady() then
        -- The click is refused BEFORE the call, so no hardware event is spent on a
        -- no-op; the affordance arms itself again on the client's ready event.
        return false, "throttle_not_ready"
    end

    -- The final live revalidation, again, immediately before the money call. N
    -- stays frozen — the solve reads the standing purchase's own quantity — so a
    -- market that moved under the player refuses rather than re-solving quietly.
    -- The figure read at this press (`false`: nothing prices the item now), else the
    -- one click one was held against.
    local heldNow = request.held
    if heldNow == nil then heldNow = purchase.held end
    local prepared, reason, detail = self:AHBuyRevalidate({
        -- The STANDING purchase's lane, never the caller's: the lane click one was
        -- validated on is the lane click two is.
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
    -- The first press's own finish pays what that press was shown and no more, and no unit
    -- that has turned dear since: the purchase stands, and a press of its own decides.
    if request.onePress == true and (purchase.onePress ~= true or purchase.agreedCopper == nil
        or purchase.quote.totalCopper > purchase.agreedCopper
        or (tonumber(prepared.marginalUnitCopper) or math.huge) > (purchase.limitCopper or 0)) then
        return false, "quote_changed",
            { was = purchase.agreedCopper, now = purchase.quote.totalCopper }
    end

    -- Check 8b, against the SERVER's quote: the total the player is about to pay,
    -- and the marginal unit price inside the live fill, both against the per-unit
    -- cap, then the total against the plan's own ceiling. FIRST among the price
    -- checks, because no acknowledgement makes a total over a cap payable — asking
    -- the player to accept it would be a question with no yes.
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
    -- The ladder held the ceiling to our estimate at click 1; this is the figure the
    -- call charges. Refused and handed back here, before the rise rule below could
    -- treat it as a price the next press may agree to.
    local ceiling = tonumber(prepared.maxTotalCopper)
    if ceiling ~= nil and quoteTotal > ceiling then
        local word, diff = "cap_exceeded", { field = "maxTotal", was = ceiling, now = quoteTotal }
        if prepared.offerCopper ~= nil then word, diff = quoteMoved(prepared, quoteTotal) end
        cancelPurchase(self, word)
        return false, word, diff
    end
    -- The per-unit half against the solve this revalidation just made: a quote the
    -- rows cannot show at or under the cap is handed back, never a rise to agree to —
    -- unless those rows are being read again, when the purchase STANDS and nothing is
    -- paid: the press after they answer is judged against the rows they bring.
    local unproven, unprovenReason = unprovenFill(self, purchase, prepared.totalCopper)
    if unproven and recheckPending(purchase) then
        return false, "listing_rechecking", unproven
    end
    if unproven then
        cancelPurchase(self, unprovenReason)
        return false, unprovenReason, unproven
    end
    -- NEVER CONFIRM AT A PRICE THE PLAYER HAS NOT SEEN, in two shapes. The figure
    -- the surface states it rendered must be the one the client is holding; and a
    -- server total above the figure the player agreed to stops ONCE, naming both,
    -- before any press can pay it. Neither cancels: the new figure is on the pane
    -- now, and the press that follows at exactly that figure is the player's yes.
    local seen = tonumber(request.totalCopper)
    if seen ~= nil and seen ~= quoteTotal then
        return false, "quote_changed", { was = seen, now = quoteTotal }
    end
    if riseUnshown(purchase) then
        purchase.shownChange = quoteTotal
        return false, "quote_changed", { was = purchase.agreedCopper, now = quoteTotal }
    end
    if purchase.agreedCopper == nil or quoteTotal > purchase.agreedCopper then
        -- The rise was shown on the last press; this one must state the figure it
        -- is agreeing to, or it has agreed to nothing.
        if seen ~= quoteTotal then
            return false, "quote_changed", { was = purchase.agreedCopper, now = quoteTotal }
        end
        purchase.agreedCopper = quoteTotal
    end
    -- Funds against the quote, with no rounding margin.
    local okMoney, money = guarded(_G.GetMoney)
    if not okMoney or type(money) ~= "number" or money < quoteTotal then
        cancelPurchase(self, "insufficient_funds")
        return false, "insufficient_funds",
            { field = "money", was = quoteTotal, now = okMoney and money or nil }
    end

    -- What the player confirmed is what the attempt records, so the pending row and
    -- the outcome carry the quote rather than the estimate that armed the button.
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
    -- `submitted`, never `confirmed`: this says the call went to the client, and
    -- what the client then did is the observation window's answer. A word here that
    -- read as a purchase would let a surface print "bought" over an attempt that
    -- closed at `unknown`.
    lastPurchaseEnd = { reason = "submitted", taskUid = prepared.taskUid,
        itemId = itemId, quantity = quantity }
    -- The confirm call is handed the SAME pair `Start` was handed, and it is the
    -- only place this addon calls it.
    return issueMoneyCall(self, prepared, COMMODITY_CONFIRM_CALL,
        ns.ConfirmCommoditiesPurchase, itemId, quantity)
end

-- Buy the revalidated listing. **Call this from inside the OnClick handler of a button
-- the player pressed, and from nowhere else**: `PlaceAuctionBid` is `#hwevent`. The
-- revalidation runs again here, immediately before the call, and a mismatch stops.
-- `request` is `BBB:AHBuyRevalidate`'s shape or a record it returned; answers whether
-- the call was issued, the prepared record or the refusal word, and the diff.
local function commitPress(self, request)
    ensureRegistered(self)
    -- ONE ATTEMPT AT A TIME, checked before anything moves — a refused press must
    -- not cancel a purchase standing for this task either. The last attempt's
    -- window closes on its own clock (a modern success event closes it at once),
    -- and the next press after that is taken.
    if attemptOutstanding() then return false, "awaiting_client_confirmation" end
    -- A FRESH CLICK 1 RESTARTS. Pressing Start again is the only way to change a
    -- frozen N, so a purchase standing for this task is handed back to the client
    -- BEFORE the ladder runs — otherwise the stale quote would freeze the new
    -- solve at the old quantity and the player's change would silently not happen.
    -- No reason word: the player did this on purpose and the new purchase replaces
    -- the record a moment later.
    if type(request) == "table" and purchase
        and purchase.taskUid == request.taskUid then
        cancelPurchase(self, nil)
    end
    -- A prepared record is re-validated from its own request shape: the caller
    -- may hand back what `AHBuyRevalidate` gave it, and the ten checks still run.
    local prepared, reason, detail = self:AHBuyRevalidate(request)
    if not prepared then return false, reason, detail end

    -- The arm the surface made earlier still describes this client. A verdict that
    -- MOVED between the render and the click refuses with the specific word rather
    -- than falling into the `client_error` bucket.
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
        -- The modern house addresses an AUCTION, not an index into a page, and a
        -- result row that carries no `auctionID` cannot be addressed at all. That
        -- is a fact about this client's result shape — the field names are
        -- patch-volatile and the search adapter drops what it cannot read — so the
        -- family is unsupported here rather than bought at a guess.
        local auctionId = tonumber(prepared.auctionId)
        if auctionId == nil then return false, "unsupported_client" end
        return issueMoneyCall(self, prepared, MODERN_BID_CALL,
            ns.PlaceBid, auctionId, prepared.totalCopper)
    end
    if not callable(_G.PlaceAuctionBid) then return false, "unsupported_client" end

    return issueMoneyCall(self, prepared, LEGACY_BUY_CALL,
        _G.PlaceAuctionBid, "list", prepared.indexOnPage, prepared.totalCopper)
end

-- The press itself: its revalidation runs as the click's own (`committing`), so check D1 asks
-- the game's message gate before a deal's bid.
function BBB:AHBuyCommit(request)
    if type(request) ~= "table" then return commitPress(self, request) end
    -- A read-only request is a reading, never a purchase.
    if request.readOnly == true then return false, "client_error" end
    request.committing = true
    -- Every exit, a raise included, leaves the request as it came.
    local done, ok, why, detail = pcall(function()
        local a, b, c = commitPress(self, request)
        if a then fillStep.note(self, request) end
        return a, b, c
    end)
    request.committing = nil
    if not done then error(ok, 0) end
    return ok, why, detail
end

-- ── "Load page N" (section 9.2I item 3) ─────────────────────────────────────

-- Read one loaded legacy page for `itemId`, in the row shape the ranker takes.
-- Bounded to the page in the frame: it reads the client's own batch and nothing
-- past it.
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

-- Load the page a winner actually sits on, as a P0 coordinator query, and hand
-- back its rows so the surface can re-rank and re-arm.
--
-- ONE PRESS LOADS, ONE PRESS BUYS. No index crosses a round trip: this issues the
-- query and the caller re-selects from the rows it answers with.
--
-- The `request` is `{ itemId, page, taskUid?, onDone? }`. Answers whether the
-- query started, and the refusal word where it did not.
function BBB:AHBuyLoadPage(request)
    ensureRegistered(self)
    if type(request) ~= "table" then return false, "client_error" end
    local itemId = tonumber(request.itemId)
    local page = tonumber(request.page)
    if not itemId or not page or page < 0 or page ~= math.floor(page) then
        return false, "client_error"
    end
    -- A page load IS a targeted search, so it spends the cross-cutting budget and
    -- refuses on a sweep exactly as a search does.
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

-- ── Render state (section 9.6's four states) ────────────────────────────────

-- Whether an outstanding attempt was made at THIS market. A row written before the
-- field existed makes no claim about where it was made, so it counts as here.
local function pendingIsThisMarket(held, realmKey)
    local key = stand.named(held.realmFaction)
    return key == nil or realmKey == stand.anywhere or key == realmKey
end

-- Whether an outstanding attempt is THIS client's: made on this character at this
-- market. `pending` is account-wide, and so are the player's own lists, whose line
-- keys are the same on every character — while the evidence that settles an
-- attempt (its bags, its mailbox, its buyer invoice) is the one character's that
-- made it. The invoice match scopes by the same two fields, and a row written
-- before they existed makes no claim about whose it was, so it counts as here.
local function pendingIsHere(held, realmKey, character)
    return pendingIsThisMarket(held, realmKey)
        and (held.character == nil or held.character == character)
end

--- The attempts whose window closed at `unknown`, oldest first, as fresh records (an
--- attempt the client's error closed is kept for its invoice alone, and not listed).
--- `opts.here = true` keeps only this character's at this market: the only ones
--- state (d)'s "I checked" press may retire. `opts.market = true` keeps every
--- character's at this market: the ones that hold a task in state (d).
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

-- Which of §9.6's four states a task is in. `unconfirmed` outranks `active`: a task with
-- an outstanding attempt must not offer a directly armed Buy. Held by the market,
-- retired by the character: an alt's attempt at this market holds the task here too
-- (nothing is booked until its invoice is read in that alt's mailbox), but state (d)'s
-- press reads this character's attempts alone (`AHBuyPending({ here = true })`), since
-- only the character that made one can check its bags and mail. `opts` carries
-- `{ searched = boolean }`.
function BBB:AHBuyRenderState(taskUid, opts)
    if type(taskUid) ~= "string" or taskUid == "" then return "idle" end
    for _, held in ipairs(self:AHBuyPending({ market = true })) do
        if held.taskUid == taskUid then return "unconfirmed" end
    end
    if type(opts) == "table" and opts.searched == true then return "active" end
    return "selected"
end

-- State (d)'s press, after the player checked bags and mail: retires one outstanding
-- attempt and returns the task to state (c), the only way out of state (d) besides the
-- invoice match. Takes the attempt's key; answers whether one was retired.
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

-- ── The deferred confirmation (section 9.5a) ────────────────────────────────
--
-- The legacy lane's only real evidence: its in-window signal is usually absent, so most
-- guided purchases close at `unknown` until the buyer invoice (`GetInboxInvoiceInfo`, no
-- item id) is matched on `(itemName, count, bid, invoiceType == "buyer")`. The money is
-- `bid`, the amount paid, never `buyout` (a stackable's `buyout` cell is its count on the
-- modern house). The reader lives here, on this file's own private frame, because
-- `InitMail` runs only under the characters grant and gating on it would cross-gate
-- consent lanes. One owner per buyer invoice: Mail.lua asks `BBB:AHBuyClaimsInvoice`
-- first, and what this lane owns is persisted (`claims`). The walk runs only while
-- `db.global.shopping.pending` is non-empty.

-- The separator the consumed mark joins its components with: ASCII RECORD
-- SEPARATOR, which no client string carries, so two different mails cannot join to
-- one key by concatenation.
local INVOICE_KEY_SEPARATOR = "\30"

local invoiceReads = 0
local invoiceMatches = 0
local invoiceFaults = 0
local invoiceApi = "unread"
local invoiceFrame = nil

-- The inbox read the claim is answering for (`currentRead`): this file's sweep and
-- Mail.lua's pass walk the same inbox on one MAIL_INBOX_UPDATE, and each mail of it gets
-- one answer whichever walk asks.
local inboxRead = {}

-- ── The claims this lane owns (`db.global.shopping.claims`) ──────────────────
--
-- Two bounded arrays, both pruned by `AH_BUY_CLAIM_RETENTION` and capped at
-- `AH_BUY_PENDING_MAX`, oldest first:
--
--   consumed — the buyer invoices already turned into a booking, as `{ digest,
--              expiry, realmFaction, character, at, boughtAt }`. The digest is of the
--              mail's own `(sender, subject, itemName, count, bid)` — matrix section
--              6.4's rule, never a `messageIndex`, because taking or deleting a mail
--              renumbers every later one — so no mail text reaches the account-wide saved
--              file; `expiry` is the mail's own expiry instant, and the character and
--              market are whose mailbox it was read in (`markAnswers` says why all
--              three). `boughtAt`, when the booking or attempt it came from was made,
--              picks its own invoice from twins it answers (`assignTwins`).
--   booked   — purchases this lane booked when their own window confirmed them, as
--              `{ itemName, count, buyoutCopper, realmFaction, character, at }`: the
--              invoice for each is still to come, and it is already booked.
--              `buyoutCopper` is what the purchase cost in total — the name is the
--              stored field's, kept so rows a previous version saved still match —
--              and it is compared against the invoice's `bid`, the amount paid.
--              `at` is when it was bought, which dates the invoice that can be its
--              own (`sentForBooking`).
local function claimTables(self)
    local store = shoppingStore(self)
    if not store then return nil, nil end
    if type(store.claims) ~= "table" then store.claims = {} end
    local claims = store.claims
    if type(claims.consumed) ~= "table" then claims.consumed = {} end
    if type(claims.booked) ~= "table" then claims.booked = {} end
    return claims.consumed, claims.booked
end

-- Drop what aged out (only where a clock can say so) and what a hand edit left
-- that is not a row, then hold the array at the cap.
local function pruneClaims(rows, now)
    -- Both bounds through StoredBound, like `pruneProgress`: against a NaN window or
    -- cap neither comparison below ever holds, and on PUC-Rio `math.max(0, nan)` is 0
    -- — a window that drops every claim, and a forgotten claim books a purchase twice.
    local retention = math.max(0,
        BBB.StoredBound(BBB.AH_BUY_CLAIM_RETENTION, 31 * 24 * 60 * 60))
    for index = #rows, 1, -1 do
        local row = rows[index]
        local at = type(row) == "table" and tonumber(row.at) or nil
        if type(row) ~= "table" or (now and at and (now - at) > retention) then
            table.remove(rows, index)
        end
    end
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.AH_BUY_PENDING_MAX, 200)))
    while #rows > cap do table.remove(rows, 1) end
end

-- A digest of one mail's identity: two polynomial hashes under two primes below
-- 2^31, so every step stays an exact double on every client and the result is
-- rendered with `tostring` rather than a `%x` whose integer width differs by
-- platform. Stable across sessions, which is all a mark needs.
local function digestOf(text)
    local a, b = 0, 0
    for index = 1, #text do
        local byte = string.byte(text, index)
        a = (a * 31 + byte) % 2147483647
        b = (b * 37 + byte) % 2147483629
    end
    return tostring(a) .. ":" .. tostring(b)
end

-- The instant a mail expires, from its header's `daysLeft`, or nil where either
-- reading is missing or out of contract. `daysLeft` counts down from a FIXED instant,
-- so the instant is stable across reads while `daysLeft` is not — the same reason
-- Mail.lua derives its own identity from it.
local function invoiceExpiry(now, daysLeft)
    local days = tonumber(daysLeft)
    if not now or not days or days ~= days or days < 0 or days >= math.huge then
        return nil
    end
    return now + math.floor(days * 86400)
end

-- Could a mail expiring at `expiry` have been sent by `at` (a booked purchase's time, or
-- when a mark with no expiry was written)? A buyer invoice is sent when the purchase is
-- made, so its expiry less the mail's lifetime dates it however late it is read; without
-- this a booked row would claim any later invoice with the same cells. An upper bound
-- only, and a wide one (the match window plus the mark's tolerance); a missing reading
-- matches, the direction that books a purchase once rather than twice.
local function sentForBooking(at, expiry)
    at = tonumber(at)
    if at == nil or expiry == nil then return true end
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local window = math.max(0,
        BBB.StoredBound(BBB.AH_BUY_INVOICE_MATCH_WINDOW, 48 * 60 * 60))
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    return expiry - lifetime <= at + window + tolerance
end

-- Was a mail expiring at `expiry` sent no earlier than a purchase booked at `at` could
-- have sent it? A booked purchase's invoice is sent when the purchase is made, so an
-- older identical invoice still in the mailbox is not this booking's. Same window and
-- tolerance as the upper bound.
local function sentAfterBooking(at, expiry)
    at = tonumber(at)
    if at == nil or expiry == nil then return true end
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local window = math.max(0,
        BBB.StoredBound(BBB.AH_BUY_INVOICE_MATCH_WINDOW, 48 * 60 * 60))
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    return expiry - lifetime >= at - window - tolerance
end

-- Was a mail expiring at `expiry` sent no earlier than an outstanding attempt made at
-- `at`, within the mark's tolerance? Tighter than `sentAfterBooking`, because the two err
-- in opposite directions: refusing a booked purchase's own invoice lets the mail lane
-- book it twice, while taking the wrong invoice for an unbooked attempt credits units
-- nobody bought. An unconfirmed attempt costs a press; a double credit costs a wrong
-- ledger. A missing reading matches.
local function sentSinceAttempt(at, expiry)
    at = tonumber(at)
    if at == nil or expiry == nil then return true end
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    return expiry - lifetime >= at - tolerance
end

-- Could this mark be this mail's? The same mail, not the same five cells: the digest of
-- the five cells agrees, the expiry agrees within `AH_BUY_INVOICE_EXPIRY_TOLERANCE` (a
-- separate purchase was sent at another time), and it was read in this character's
-- mailbox at this market. A field either side cannot state matches. A mark with no
-- expiry is dated by when it was written (`sentForBooking`).
local function markAnswers(row, mail, tolerance)
    if type(row) ~= "table" or row.digest ~= mail.digest then return false end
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

-- The mark this lane turned this mail into a booking with, or nil: of the marks that
-- answer it and that no other mail of this inbox read took (`used`), the one whose expiry
-- is nearest. One mark is one booking, so it answers ONE mail per read: two purchases whose
-- identical invoices expire inside the tolerance of each other are two mails, and the
-- second is left to its own booking, its own attempt or the mail lane. Taken into `used`
-- unless `peek`.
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

local function markConsumed(self, mail, now, boughtAt)
    local consumed = claimTables(self)
    if not consumed then return nil end
    local row = {
        digest = mail.digest,
        expiry = mail.expiry,
        realmFaction = mail.realmKey ~= stand.anywhere and mail.realmKey or nil,
        character = mail.character,
        at = now,
        boughtAt = tonumber(boughtAt),
    }
    if mail.realmKey == stand.anywhere then stand.unkeyed[row] = true end
    consumed[#consumed + 1] = row
    pruneClaims(consumed, now)
    return row
end

-- A purchase this lane booked when its own window confirmed it, remembered so the
-- invoice that follows it is claimed rather than booked a second time. A row with
-- no item name could never be matched, so it is not kept.
rememberBooked = function(self, row, now)
    if type(row) ~= "table" or type(row.itemName) ~= "string" or row.itemName == "" then
        return
    end
    local _, booked = claimTables(self)
    if not booked then return end
    booked[#booked + 1] = row
    pruneClaims(booked, now)
end

-- How far from when a mail expiring at `expiry` was sent the booked purchase or outstanding
-- attempt `held` was made, or nil when that mail cannot be its invoice: the same item,
-- count and amount paid, in the mailbox and market it was made from (an alt's mailbox, or
-- the other faction's market, never answers for it; a `claim` of its own character, another
-- realm's of the same house, does: stand.sameHouse), sent no later than the match window
-- after it (`sentForBooking`) and no earlier than `notBefore` allows.
local function invoiceGap(held, cells, expiry, notBefore, claim)
    if type(held) ~= "table"
        or (held.itemName ~= cells.itemName
            and (held.baseName == nil or held.baseName ~= cells.itemName))
        or tonumber(held.count) ~= cells.count
        or tonumber(held.buyoutCopper) ~= cells.paid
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

-- The booked purchase this invoice belongs to, taken off the list (left on it under
-- `peek`), or false: of the rows it could be the invoice of, the one bought nearest to
-- when it was sent, so two identical purchases a day apart each keep their own invoice.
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
    if not peek then table.remove(booked, best) end
    return held
end

-- One mail's identity, or nil where a component is missing (a key that dropped one would
-- collide with every mail missing it). Two mails identical in all five components share
-- one key and are told apart by expiry (`markAnswers`) and, inside one inbox read, by
-- place (`assignTwins`): a stored occurrence ordinal would shift as the first is
-- collected, the direction that credits a purchase twice. The money
-- component is `bid`, the cell the match compares; on the legacy house a claimed
-- invoice's `bid` equals its `buyout`, so marks saved earlier digest the same.
local function invoiceKey(sender, subject, itemName, count, paid)
    if type(sender) ~= "string" or sender == "" then return nil end
    if type(subject) ~= "string" or subject == "" then return nil end
    if type(itemName) ~= "string" or itemName == "" then return nil end
    local S = INVOICE_KEY_SEPARATOR
    return sender .. S .. subject .. S .. itemName .. S
        .. tostring(count) .. S .. tostring(paid)
end

-- Read one inbox slot's invoice through Mail.lua's arity-gated reader. A client fault
-- (absent, not callable, raising) is what `invoiceApi` reports; a mail with no invoice
-- or a drifted tail is DATA, never a fault. Only `invoiceType`, `itemName`, `count` and
-- `bid` (the amount paid; the section header says why never `buyout`) are used:
-- `playerName` is the counterparty and this lane neither stores nor hashes it.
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

-- Does the ledger already hold this mail as a purchase — the mail lane's buyer
-- `sale_invoice_observed`, booked when the player read it before? Such a mail is
-- somebody's purchase already, and an attempt confirmed from it books that purchase a
-- second time. Asked of the ledger's own store (`BBB:LedgerHoldsBuyerInvoice`), dated
-- by the mail's expiry within the mark's tolerance; a build without the accessor, or
-- one that raises, holds nothing.
local function ledgerHoldsMail(self, itemName, count, paid, expiry)
    if not callable(self.LedgerHoldsBuyerInvoice) then return false end
    local ok, held = pcall(self.LedgerHoldsBuyerInvoice, self, {
        itemName = itemName,
        count = count,
        bidCopper = paid,
        expiryEpoch = expiry,
        expiryTolerance = math.max(0,
            BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600)),
    })
    return ok and held == true
end

-- The outstanding attempts an invoice may confirm, with every row past the match window
-- dropped on the way (§9.8); nil without a store or a clock.
local function livePending(self, now)
    local rows = pendingRowsIfAny(self)
    if type(rows) ~= "table" then return nil end
    -- FAIL CLOSED ON AN UNKNOWN CLOCK. A match with no clock could not tell a
    -- purchase made ten minutes ago from one made last month, and both lanes would
    -- refuse the evidence anyway (`WorkflowReceipts` mints no row without a clock
    -- and the ledger gate answers `no_server_clock`) — so consuming the attempt
    -- would retire it in exchange for nothing at all.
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

-- Whether the attempt `held` took this invoice through its base name alone while another
-- line's attempt could own it too: two versions of one item share that name, and the
-- invoice names neither, so it confirms neither and the player's own check settles both.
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

-- The outstanding attempt this invoice belongs to, or nil: of the attempts it could be
-- the invoice of (`invoiceGap`, no earlier than the attempt less the mark's tolerance,
-- `sentSinceAttempt`), the one made nearest to when the mail was sent, the oldest on a
-- tie. Inside that tolerance the ledger decides (`ledgerHoldsMail`), except under `peek`,
-- which only asks whether an attempt could be this mail's. A row with no `itemName`
-- never matches.
local function matchPending(self, cells, expiry, peek)
    local rows = livePending(self, cells.now)
    if not rows then return nil, nil end
    local best, bestGap
    for index = 1, #rows do
        local gap = invoiceGap(rows[index], cells, expiry, sentSinceAttempt)
        if gap and (best == nil or gap < bestGap) then best, bestGap = index, gap end
    end
    if best == nil then return nil, nil end
    if sharedBaseName(rows, rows[best], cells, expiry) then return nil, nil end
    -- Asked only once a row matched, so an inbox of mails no attempt could own costs
    -- the ledger's store nothing.
    if not peek and ledgerHoldsMail(self, cells.itemName, cells.count, cells.paid, expiry) then
        return nil, nil
    end
    return rows[best], best
end

-- Tell both lanes, then retire the attempt. The two emissions are independent: a player
-- who granted one lane and declined the other gets exactly the one granted. `basis` is
-- `client_event` (the invoice is the client stating the purchase happened), and the row
-- carries the attempt's item id, since the invoice returns none.
local function confirmFromInvoice(self, held, index, count, paid)
    local rows = pendingRowsIfAny(self)
    if type(rows) == "table" and rows[index] == held then table.remove(rows, index) end
    -- Its goods are in this mailbox: nothing lists them to be bought again.
    if callable(self.BoughtProved) then pcall(self.BoughtProved, self, held.itemId, count) end

    -- A LOCAL attempt credits the player's own line and writes no task-lane receipt;
    -- the ledger row below is written for both lanes.
    if held.lane == "local" then
        if callable(self.ShoppingLocalRecordBought) then
            pcall(self.ShoppingLocalRecordBought, self, held.taskUid, count)
        end
        -- A deal's purchase is booked on its line too, as a late completion's is
        -- (`bookConfirmed`).
        if callable(self.WatchDealBought) and type(held.taskUid) == "string" then
            pcall(self.WatchDealBought, self, held.taskUid, count)
        end
    else
        -- Booked against the task, exactly as an in-window confirmation is, so the next
        -- /reload does not re-offer the units. The count is the invoice's, the only
        -- quantity anything outside this addon confirmed; never a bag delta.
        local total, before = bookProgress(self, held.taskUid, held.taskRevision, count)
        receipt(self, "action_result_observed", {
            planSequence = held.planSequence,
            taskUid = held.taskUid,
            taskRevision = held.taskRevision,
            deviceRef = held.deviceRef,
            payload = { result = "confirmed", progress = { qty = total } },
        })
        -- Against the quantity the attempt was made for, frozen on the pending row
        -- when the window closed: a row an older build wrote carries none, and
        -- claims no completion.
        completeIfReached(self, held, held.requestedQty, total, before)
    end

    if callable(self.RecordLedgerObservation) then
        pcall(self.RecordLedgerObservation, self, "purchase_observed", {
            basis = "client_event",
            itemId = held.itemId,
            itemName = held.itemName,
            qty = count,
            totalCopper = paid,
            -- Only where the division is EXACT. The invoice states one figure for
            -- the whole stack, and a rounded per-unit price is arithmetic nobody
            -- observed — which is the one thing a ledger may not carry.
            unitCopper = (count > 0 and paid % count == 0) and (paid / count) or nil,
            press = held.press,
        })
    end
end

-- The inbox read a question belongs to, started afresh when the frame or the inbox size
-- moves (or the inbox's contents, `claimInvoice`): both walks of one MAIL_INBOX_UPDATE
-- share it, and a later read answers again from the claims as they stand.
local function freshRead(key)
    return { key = key, used = {}, assigned = {}, cursor = {} }
end

local function currentRead()
    local frame = BBB.ClientCall(_G.GetTime)
    local ok, size = BBB.ClientCallAll(_G.GetInboxNumItems)
    local key = tostring(frame) .. INVOICE_KEY_SEPARATOR .. tostring(ok and size or nil)
    if inboxRead.key ~= key then inboxRead = freshRead(key) end
    return inboxRead
end

-- The open inbox as one read sees it: each buyer invoice in walk order, under the ceiling
-- both walks use, with its mark digest, its header's own `daysLeft` reading (which picks
-- out the mail a question is about), the expiry that reading names, and the cells Mail.lua
-- keys an identity on beyond the digest's (`claimsLast`). Nil where the inbox does not
-- answer.
local function inboxCensus(now)
    local ok, rawNum = BBB.ClientCallAll(_G.GetInboxNumItems)
    local n = ok and tonumber(rawNum) or nil
    if not n or n ~= n or n < 1 then return nil end
    local walk = math.min(math.floor(n),
        math.max(0, BBB.StoredBound(BBB.MAIL_MAX_MAILS, 100)))
    local census = {}
    for i = 1, walk do
        local headerOk, _, _, sender, subject, _, _, daysLeft =
            BBB.ClientCallAll(_G.GetInboxHeaderInfo, i)
        local invoice = headerOk and callable(BBB.ReadInboxInvoice)
            and BBB.ReadInboxInvoice(i) or nil
        if type(invoice) == "table" and invoice.invoiceType == "buyer" then
            local count, paid = tonumber(invoice.count), tonumber(invoice.bid)
            local key = count and paid
                and invoiceKey(sender, subject, invoice.itemName, count, paid)
            if key then
                local S = INVOICE_KEY_SEPARATOR
                census[#census + 1] = { index = i, digest = digestOf(key),
                    reading = tonumber(daysLeft), expiry = invoiceExpiry(now, daysLeft),
                    mailCells = tostring(invoice.buyout) .. S .. tostring(invoice.deposit)
                        .. S .. tostring(invoice.consignment) }
            end
        end
    end
    return census
end

-- Which census entry a question is about: the sweep names its index; the mail lane's
-- question carries its reading, and twins with one reading are taken in inbox order from
-- where the last such question left off, a walk that starts again starting from the first.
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

-- One mail's claim: a mark that answers it (not under `claimsOnly`), else a purchase this
-- lane booked when its window confirmed it, else an outstanding attempt it confirms, booked
-- NOW. A mark it takes or writes goes into `used`, spent for the rest of the read.
local function claimMail(self, used, cells, expiry, claimsOnly)
    local mail = { digest = cells.digest, expiry = expiry, realmKey = cells.realmKey,
        character = cells.who }
    if not claimsOnly and consumedMark(self, mail, used) then return true end
    local booking = takeBooked(self, cells, expiry)
    if booking then
        local row = markConsumed(self, mail, cells.now, booking.at)
        if row then used[row] = true end
        return true
    end
    local held, index = matchPending(self, cells, expiry)
    if held then
        local row = markConsumed(self, mail, cells.now, held.at)
        if row then used[row] = true end
        invoiceMatches = invoiceMatches + 1
        confirmFromInvoice(self, held, index, cells.count, cells.paid)
        return true
    end
    return false
end

-- Give each claim (`options`: `{ entry, row, gap, order }`) to the twin nearest it,
-- closest pair first: a twin answers one claim and a claim one twin. On a tie the later
-- twin, then the claim made first. `take` books the pair.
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

-- Twins Mail.lua cannot tell apart (the same identity cells in one of its 300-second
-- buckets) are interchangeable to it, and it lets a claimed invoice hold an identity it
-- finds: a claimed mail walked ahead of an unclaimed twin would take the identity the twin
-- was booked under, and the twin would mint, and book, another. So among such twins the
-- claims go to the last in walk order.
local function claimsLast(read, twins)
    local groups, keys = {}, {}
    for _, entry in ipairs(twins) do
        if entry.expiry then
            local key = entry.mailCells .. INVOICE_KEY_SEPARATOR
                .. tostring(math.floor(entry.expiry / 300))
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

-- Answer every twin in the census (the mails with this digest) at once. Each claim goes to
-- the twin nearest it (`bindNearest`): a booking or an attempt, and a mark written for
-- one (`boughtAt`), to the mail sent nearest to when that purchase was made; an older
-- mark to the mail whose expiry is nearest its own. So an older identical purchase the
-- mail lane already booked never keeps a later one's claim, even one it took while that
-- purchase's own invoice was still on its way. Marks first, then bookings, then the
-- attempts left, which the ledger still vets.
local function assignTwins(self, read, cells)
    local twins = {}
    for _, entry in ipairs(read.census) do
        if entry.digest == cells.digest and read.assigned[entry.index] == nil then
            twins[#twins + 1] = entry
        end
    end
    local function mailOf(entry)
        return { digest = cells.digest, expiry = entry.expiry, realmKey = cells.realmKey,
            character = cells.who }
    end
    local function markTaken(option)
        local row = markConsumed(self, mailOf(option.entry), cells.now, option.row.at)
        if row then read.used[row] = true end
    end
    local consumed, booked = claimTables(self)
    if consumed then
        local tolerance = math.max(0,
            BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
        local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
        local options = {}
        for _, entry in ipairs(twins) do
            local mail = mailOf(entry)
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
                    options[#options + 1] = { entry = entry, row = row, order = order,
                        gap = gap }
                end
            end
        end
        bindNearest(read, options, function(option) read.used[option.row] = true end)

        pruneClaims(booked, cells.now)
        options = {}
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
        local taken = bindNearest(read, options, markTaken)
        for index = #booked, 1, -1 do
            if taken[booked[index]] then table.remove(booked, index) end
        end
    end

    local rows = livePending(self, cells.now)
    if rows then
        local options = {}
        for _, entry in ipairs(twins) do
            if read.assigned[entry.index] == nil then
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
        end
        bindNearest(read, options, function(option)
            markTaken(option)
            invoiceMatches = invoiceMatches + 1
            for index, held in ipairs(rows) do
                if held == option.row then
                    confirmFromInvoice(self, held, index, cells.count, cells.paid)
                    break
                end
            end
        end)
    end

    for _, entry in ipairs(twins) do
        if read.assigned[entry.index] == nil then read.assigned[entry.index] = false end
    end
    claimsLast(read, twins)
end

-- Does this lane own this buyer invoice? The ONE answer both readers of an invoice
-- share — this lane's own sweep and the mail lane's question — so whichever of them
-- reads it first, the purchase is booked once:
--
--   1. an invoice already turned into a booking is ours, and books nothing more;
--   2. one whose purchase this lane booked when its window confirmed it is ours,
--      and books nothing more;
--   3. one that confirms an attempt still outstanding is ours, and is booked NOW.
--
-- Anything else is not ours. Each mark, booking and attempt answers ONE mail of an inbox
-- read, the twin nearest it (`assignTwins`). A mail the open inbox does not
-- show has no read to be counted in, so it is answered on its own by every mark that
-- could be its: the direction that never books a purchase twice. Answers exactly true or
-- false. `daysLeft` is the mail header's own, which dates the mail (`markAnswers` says
-- why that matters); `index` is where the sweep read it. `used` is the claims a pass over
-- mails no inbox read shows (a booking of held invoices) has spent: each answers one of
-- them, as each answers one twin of a read. `claimsOnly` asks such a pass's question of
-- the bookings and attempts alone, never of the marks.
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

    -- The mail as the mark knows it: what it says, when it expires, and whose
    -- mailbox it is in.
    local cells = { digest = digestOf(key), itemName = itemName, count = count, paid = paid,
        now = now, realmKey = unnamed and stand.anywhere or realmKey, who = who }
    local expiry = invoiceExpiry(now, daysLeft)
    local mail = { digest = cells.digest, expiry = expiry, realmKey = cells.realmKey,
        character = who }
    -- Nothing could own it: answered without a second look at the inbox.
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
        -- The inbox changed inside one frame: a census that now shows the mail starts a
        -- read of its own.
        local fresh = freshRead(read.key)
        fresh.census = inboxCensus(now) or false
        entry = fresh.census and locateMail(fresh, cells.digest, reading, index)
        if entry then inboxRead, read = fresh, fresh end
    end
    if entry then
        if read.assigned[entry.index] == nil then assignTwins(self, read, cells) end
        return read.assigned[entry.index] == true
    end
    return claimMail(self, {}, cells, expiry)
end

--- Whether the guided-buying lane owns this BUYER invoice — booked it already, or
--- books it now — so the mail lane books nothing for it. `invoice` is the mail
--- lane's own reading: `{ invoiceType, itemName, count, bid, sender, subject,
--- daysLeft, used, claimsOnly }`, where `bid` is the invoice's amount paid, `daysLeft` the
--- header's (it dates the mail, so a later identical purchase is not taken for this one),
--- `used`, where present, the claims spent so far by a pass over mails no inbox read shows,
--- and `claimsOnly` a held mail asked again, which no mark answers. Answers exactly `true`
--- or `false`, and never raises into the caller's walk.
function BBB:AHBuyClaimsInvoice(invoice)
    if type(invoice) ~= "table" then return false end
    local used = type(invoice.used) == "table" and invoice.used or nil
    local ok, claimed = pcall(claimInvoice, self, invoice.invoiceType, invoice.sender,
        invoice.subject, invoice.itemName, invoice.count, invoice.bid, invoice.daysLeft, nil,
        used, invoice.claimsOnly == true)
    return ok and claimed == true
end

--- IdentityRepair.lua's pass over this lane's rows once the realm is known (`ctx` is
--- its context). Only on an established identity (`ctx.legacy`: the upload realm is the
--- known realm and the faction is read), so the market a row takes is the upload realm's and
--- never a realm only known, which another could replace before its mail is read: a row this
--- session wrote naming no market takes it, and so does a row an earlier build stamped with
--- the realm placeholder where the row is this character's, no character of its name stands
--- anywhere else and it can still answer a mail: an attempt inside the invoice match window,
--- a claim inside the claim retention, so its invoice is claimed (or its attempt confirmed) as
--- one. Answers how many rows it keyed.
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
        -- A claim answers its mail for as long as it is kept, so one left under the
        -- placeholder lets the mail lane book that purchase again.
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

-- The bounded walk, run once per vouched inbox update.
local function sweepInvoices(self)
    local rows = pendingRowsIfAny(self)
    -- THE ARM. No outstanding attempt this mailbox can confirm, no inbox read — the
    -- purpose limitation section 9.5a states, and the reason an ordinary mailbox visit
    -- costs a player who never uses guided buying, or an alt of one who does, exactly
    -- nothing. Only an attempt inside the match window (`livePending`, which drops the
    -- rest) made on this character at this market can be confirmed here: any other's
    -- invoice is read in another mailbox (`invoiceGap`).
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
    local n = tonumber(rawNum)
    if not n or n ~= n or n < 1 then return end
    -- The same ceiling the mail lane walks under, read through the shared stored
    -- rule so a pinned value reaches both — and with the same shipped fallback
    -- (`Mail.lua`'s 100, the modern engine's inbox size), so a stored value the rule
    -- refuses cannot leave this walk at 50 while the mail lane's covers 100.
    local cap = math.max(0, BBB.StoredBound(BBB.MAIL_MAX_MAILS, 100))
    local walk = math.min(math.floor(n), cap)

    for i = 1, walk do
        if #rows == 0 then return end
        invoiceReads = invoiceReads + 1
        -- The header's seventh return is `daysLeft`, which dates the mail for the mark.
        local headerOk, _, _, sender, subject, _, _, daysLeft =
            BBB.ClientCallAll(_G.GetInboxHeaderInfo, i)
        local invoiceType, itemName, count, paid = readInvoice(i)
        -- `buyer` and nothing else: a sale of ours is not a purchase, and a
        -- `seller_temp_invoice` is a placeholder the ledger's own producer counts
        -- and books nowhere. The claim is the same one the mail lane asks.
        if headerOk and invoiceType == "buyer" then
            claimInvoice(self, invoiceType, sender, subject, itemName, count, paid,
                daysLeft, i)
        end
    end
end

--- Wire the deferred confirmation. Called from `Core.lua`'s own arm, on every
--- flavor and behind NO consent gate — the lanes this feeds are gated where they
--- are recorded, and a wiring gated on `characters` is exactly what section 9.5a
--- forbids.
---
--- FEATURE-DETECTED AND CONTAINED end to end: a build with no `CreateFrame`, no
--- `RegisterEvent` or no mail events wires nothing and says so through
--- `BBB._introspect.AHBuyInvoiceState`, rather than raising inside `Core.lua`'s ladder.
function BBB:InitAHBuyInvoices()
    if invoiceFrame == nil then
        if not callable(_G.CreateFrame) then return end
        local okFrame, frame = pcall(_G.CreateFrame, "Frame")
        if not okFrame or type(frame) ~= "table" then return end
        invoiceFrame = frame
    end
    local frame = invoiceFrame
    if not callable(frame.SetScript) or not callable(frame.RegisterEvent) then return end
    -- Re-asserted on every wiring rather than latched: an AceAddon
    -- :Disable() -> :Enable() cycle drops registrations while this table survives
    -- in memory, and a cached "already registered" belief is stale the moment that
    -- happens (Collectors.lua states the same trade at length).
    pcall(frame.SetScript, frame, "OnEvent", function()
        -- Contained: this runs on the client's own event dispatch, so a raise here
        -- would reach Blizzard's mail UI. Counted rather than silent, because a
        -- reader that stopped answering is exactly what a diagnostic has to say.
        local okSweep = pcall(sweepInvoices, BBB)
        if not okSweep then invoiceFaults = invoiceFaults + 1 end
    end)
    pcall(frame.RegisterEvent, frame, "MAIL_INBOX_UPDATE")
end

-- What the deferred confirmation has done this session, as counts and one word about
-- the reader: no money figure, nothing that identifies a counterparty.
BBB._seams.AHBuyInvoiceState = function()
    -- Read in place, never through claimTables, which creates what it does not find.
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
        -- The owned invoices and the booked purchases awaiting theirs, as counts.
        consumed = consumed and #consumed or 0,
        booked = booked and #booked or 0,
        windowSeconds = math.max(0,
            tonumber(BBB.AH_BUY_INVOICE_MATCH_WINDOW) or 48 * 60 * 60),
    }
end

--- A read-only view of the lane, for the surface and the harness.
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
        -- The standing purchase, as a fact rather than as its numbers: the figures
        -- belong to `BBB:AHBuyQuote`, which is the one place they are labelled.
        purchase = purchase ~= nil and {
            taskUid = purchase.taskUid,
            itemId = purchase.itemId,
            quantity = purchase.quantity,
            quoted = purchase.quote ~= nil,
        } or nil,
    }
end
