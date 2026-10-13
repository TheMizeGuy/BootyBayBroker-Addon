-- AHBuy.lua — the guided-buying core: the final live revalidation, the legacy
-- `PlaceAuctionBid` commit, and the observation window that decides what actually
-- happened.
--
-- ONE CLICK, ONE PURCHASE, AND THE TEN CHECKS BETWEEN THEM. Everything this file
-- does happens inside the OnClick handler of a button the PLAYER pressed: the
-- revalidation, the protected call, and the arming of the window that observes it.
-- No timer invokes a purchase, nothing is queued behind a confirmation, and a
-- refusal at any check STOPS — it never falls through to the next listing, never
-- substitutes a neighbouring row, and never retries.
--
-- ── WHY THE CHECKS ARE IN THIS ORDER AND WHY THEY STOP ──────────────────────
--
-- Spec 04 section 9.6's table is the contract, and its order is a claim about what
-- a player is told when several things are wrong at once: the CHEAPEST and most
-- specific fact first, so "your task list expired" beats "that listing moved"
-- beats "you cannot afford it". Every check answers a closed word from
-- `BBB.AH_BUY_REFUSALS`, and the first failure returns — which is what makes
-- "each check fails in isolation and stops" a property a test can measure by
-- counting the client reads that did NOT happen.
--
-- ── THE TWO HAZARDS THIS FILE EXISTS FOR ────────────────────────────────────
--
--   1. A LEGACY INDEX ADDRESSES A PAGE, NOT A MARKET. The client's browse frame
--      holds ONE page (matrix section 1.1; `Scanner.lua`'s `responsePending` records
--      that during
--      an outstanding query the frame still holds the PREVIOUS page). A four-page
--      walk leaves the frame on page 3, so buying a page-0 winner by its
--      page-relative index buys whatever page 3 happens to hold at that index —
--      and for identical stacks from one seller, common on Classic, the identity
--      tuple even MATCHES. So every row carries `{page, indexOnPage}`, this file
--      tracks which page the client was last asked for, and a winner on another
--      page is refused with an explicit "load page N" press rather than bought.
--      That is TSM's published failure mode, reproduced by our own paging, and it
--      is refused here rather than fallen back on.
--   2. THE LEGACY LANE PUBLISHES NO SUCCESS EVENT. Section 9.5's table has exactly
--      one in-window positive signal: a `PLAYER_MONEY` DECREASE equal to the
--      total, with no other money event inside the window. Anything else —
--      silence, a different delta, a second money event, somebody else's
--      `ADDON_ACTION_BLOCKED` — is `unknown`, which is the honest value for "the
--      client stopped knowing". `unknown` is not zero and it is not failure: it
--      leaves the attempt outstanding, the surface says "check your bags and
--      mail", and ES-SHOP-18's buyer-invoice matcher retires it later.
--
-- EVERY CLIENT CALL IS FEATURE-DETECTED AND CONTAINED. This file runs from a click
-- handler the client does not wrap, so an unprotected raise here reaches Blizzard's
-- own frame dispatch. Reads go through `pcall`; an absent API is an answer.
local ADDON_NAME, BBB = ...

-- ── Tunables ────────────────────────────────────────────────────────────────
--
-- Every one is `X or default` so a test can pin it and so a build that loads this
-- file twice keeps the first value (Constants.lua's stored-number rule).

-- How long the outcome window stays open after the protected call (section 9.5's
-- table: 10 s on every lane). A window that closed sooner would read a slow
-- server as silence; one that stayed open longer would attribute the player's
-- NEXT purchase to this one.
BBB.AH_BUY_OBSERVE_SECONDS = BBB.AH_BUY_OBSERVE_SECONDS or 10

-- How many unconfirmed attempts the store carries (section 9.8's `pending`, 200).
-- The bound is what stops a legacy player who never opens their mailbox from
-- growing the saved file without limit.
BBB.AH_BUY_PENDING_MAX = BBB.AH_BUY_PENDING_MAX or 200

-- How many task rows the session accumulator `progress` keeps (section 9.8's 500).
-- Every task revision the player ever bought against leaves one row and nothing else
-- removes it, so without this bound the saved file grows with every shopping day.
--
-- The oldest row goes first, but never a row the RESIDENT plan still carries:
-- dropping that one re-opens a completed task (`pruneProgress` says why). That rule
-- is what keeps the bound safe, and this number is what keeps the rule from holding
-- the store over it. A plan admits at most 200 action tasks (Bridge.lua's
-- MAX_WORKFLOW_ACTION_TASKS), and only a task with an admitted action block can be
-- bought, so the rows one plan's own purchases write always fit under 500 with room
-- left for the rows of the plans before it.
BBB.AH_BUY_PROGRESS_MAX = BBB.AH_BUY_PROGRESS_MAX or 500

-- How long an outstanding attempt stays matchable against a buyer invoice
-- (section 9.5a's `AHC_INVOICE_MATCH_WINDOW`, spelled in this file's own
-- namespace because `AHC_*` belongs to the coordinator).
--
-- FORTY-EIGHT HOURS, not the six v2 proposed. Blizzard delays auction proceeds by
-- AT LEAST an hour and a mail sits for thirty days (`Mail.lua`'s header), so a six-hour
-- window expires exactly the attempts a player who logs off after shopping would
-- have confirmed on their next session — and an expired attempt is a purchase the
-- ledger never books on the one generation that has no other evidence.
BBB.AH_BUY_INVOICE_MATCH_WINDOW = BBB.AH_BUY_INVOICE_MATCH_WINDOW or 48 * 60 * 60

-- How long the lane remembers a buyer invoice it owns (`db.global.shopping.claims`):
-- the invoices it booked, and the purchases it booked whose invoice is still to
-- come. As long as an auction-house mail can sit unread (thirty days) and a day of
-- margin, because the mail lane asks about the same invoice on every inbox read
-- until the player takes it, and a forgotten claim is a purchase booked twice.
BBB.AH_BUY_CLAIM_RETENTION = BBB.AH_BUY_CLAIM_RETENTION or 31 * 24 * 60 * 60

-- How far apart two readings of ONE buyer invoice's expiry may fall and still be the
-- same mail (`isConsumed`). `daysLeft` is coarse, so a re-read drifts a little; a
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
    -- The server quoted more than the client's search rows show N costing at or under
    -- the cap, and the lane has asked the client to read those rows again: the
    -- purchase stands, nothing is payable until they answer, and the press after
    -- that is judged against the rows they bring (section 9.4a).
    "listing_rechecking",
    -- The player asked to confirm a quantity the server never quoted, or to
    -- confirm with no purchase standing at all.
    "quantity_changed", "no_purchase_started",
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
    -- The LOCAL lane's own two (a line on the player's own shopping list, owner
    -- 2026-09-25): the player edited or removed the line under the armed press, and a
    -- line with no max price on it — nothing arms until they set one.
    "list_changed", "cap_missing",
}
BBB.AH_BUY_REFUSALS = REFUSALS

local REFUSAL_SET = {}
for _, reason in ipairs(REFUSALS) do REFUSAL_SET[reason] = true end

-- What the observation window can conclude. `unknown` is FIRST-CLASS, not a
-- failure: on the legacy lane it is the EXPECTED outcome, which is why section
-- 9.6's render state (d) exists at all.
BBB.AH_BUY_OUTCOMES = { "confirmed", "failed", "unknown" }

-- Why a `failed` outcome failed. `protection_refused` is the client refusing the
-- call; `purchase_failed` is the client ACCEPTING it and then saying the purchase
-- did not happen, which only the commodity lane publishes an event for. They are
-- two words because they are two different next actions for the player.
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
-- TRACKED, because the client publishes no way to ASK. `GetNumAuctionItems`
-- answers a batch and a total and says nothing about which page produced them, so
-- the only honest source is the page our own side last requested — and a
-- post-hook on `QueryAuctionItems` sees every one of them, ours and the crawl's
-- and any other addon's alike (`BBB:InitScanner` installs the same hook for the
-- same reason).
--
-- CONSERVATIVE BY CONSTRUCTION. The hook fires when the query is ISSUED, and the
-- live client leaves the previous page in the frame until the server answers — so
-- between the two this file believes the frame holds the NEW page while it still
-- holds the old one. That direction refuses a buy that would have been fine; the
-- other direction buys a row that is not there any more, which is the whole
-- hazard.
--
-- Installed at FILE LOAD under `type(_G.QueryAuctionItems) == "function"` inside a
-- `pcall`: hooking an absent global RAISES, and Retail is exactly that client
-- (`QueryAuctionItems` gone since 8.3.0, matrix section 1.3). No hook means no
-- legacy lane at all, and `pageTracked` says so rather than the check quietly
-- passing.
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

-- Which page the client's browse frame is holding, or nil where this build
-- cannot know. Published for the surface's "load page N" affordance and for
-- `/bbb verify`. Answers that page, and the TRACKED flag — whether a hook is
-- watching at all, which is what tells an absent page from an unwatched one.
function BBB:AHBuyLoadedPage()
    return loadedPage, pageTracked
end

-- ── The account's own listings (check 6b) ───────────────────────────────────
--
-- READ LOCALLY AND NEVER GATED ON THE CHARACTERS LANE'S CONSENT: this is a
-- decision about a row already on the player's screen, not a capture. The client
-- refuses a bid on your own auction with no documented success or failure event,
-- so an own row that reached the buy path would close its window at `unknown` — a
-- money-adjacent record for an action that never started.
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
    local realmOk, realm = guarded(self.GetUploadRealmName, self)
    if not regionOk or not realmOk then return names end
    if type(region) ~= "string" or type(realm) ~= "string" then return names end
    local prefix = region .. "/" .. realm .. "/"
    for key in pairs(roster) do
        if type(key) == "string" and key:sub(1, #prefix) == prefix then
            local name = key:sub(#prefix + 1)
            if name ~= "" then names[name:lower()] = true end
        end
    end
    return names
end

-- Both spellings are compared: a Classic row carries a bare name and a
-- connected-realm one carries `Name-Realm`.
local function isOwnSeller(names, seller)
    if type(seller) ~= "string" or seller == "" then return false end
    local lowered = seller:lower()
    if names[lowered] then return true end
    local bare = lowered:match("^([^%-]+)%-")
    return bare ~= nil and names[bare] == true
end

-- ── The addressed re-read (check 5), per generation ─────────────────────────
--
-- ONE READ, ONE INDEX, AND THE COUNT IS PUBLISHED. "No neighbouring index is
-- read after a mismatch" is a property of this function plus the caller's
-- stop-on-first-failure discipline, and the counter is what makes it measurable
-- rather than a sentence: a substitution path would have to read index i+1, and
-- the count would say so.
local rowReads = 0

-- GetAuctionItemInfo's 18 returns, by position. Transcribed once here because the
-- positions are the whole contract of the read: name(1), count(3), minBid(8),
-- buyoutPrice(10), owner(14), ownerFullName(15), saleStatus(16), itemId(17),
-- hasAllInfo(18). No suffix return exists at any position, which is why
-- `AHSearch.lua` refuses a variant-bearing item before a query rather than
-- filtering on one here.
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
    return {
        itemId = itemId,
        name = info[LEGACY_NAME],
        count = tonumber(info[LEGACY_COUNT]) or 0,
        buyoutCopper = tonumber(info[LEGACY_BUYOUT]) or 0,
        seller = info[LEGACY_OWNER_FULL] or info[LEGACY_OWNER],
        saleStatus = tonumber(info[LEGACY_SALE_STATUS]) or 0,
        indexOnPage = index,
    }
end

-- ── The modern re-read, and the two lanes behind it ─────────────────────────
--
-- ONE PORT, TWO LANES. The modern house sells stackable goods through a
-- commodity fill and everything else as an addressed auction, and the client
-- decides which. The re-read is per lane because the client's own result getters
-- are, and everything ABOVE it — the ten checks, the diff, the receipts — stays
-- one ladder.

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

-- Whether the client itself says this item is a commodity, or nil where it has no
-- answer. Read off `GetItemKeyInfo`'s own `isCommodity` (non-nilable in the
-- generated documentation on every modern branch), because the other reader,
-- `GetItemCommodityStatus`, takes an `ItemLocation` — a bag slot the player holds —
-- and an item on a shopping list is by construction one they do not: handed a key
-- it raises. A struct the client has not resolved yet (nil), or one that does not
-- state the field, is nil here, not "item" — a guess in either direction picks a
-- client call.
local function clientCommodityVerdict(itemId)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetItemKeyInfo) then return nil end
    local key = modernItemKey(itemId)
    if not key then return nil end
    local ok, info = guarded(ns.GetItemKeyInfo, key)
    if not ok or type(info) ~= "table" then return nil end
    if type(info.isCommodity) ~= "boolean" then return nil end
    return info.isCommodity
end

-- Does any of a modern row's owners resolve to this account? The row carries the
-- client's own `containsOwnerItem` flag first; the name walk is the second half,
-- for the same reason the legacy lane compares both spellings.
local function modernRowIsOwn(self, info)
    if type(info) ~= "table" then return false end
    if info.containsOwnerItem == true then return true end
    if type(info.owners) ~= "table" then return false end
    local names = ownNames(self)
    for _, owner in ipairs(info.owners) do
        if isOwnSeller(names, owner) then return true end
    end
    return false
end

local function validIndex(value)
    local index = tonumber(value)
    if not index or index < 1 or index ~= math.floor(index) then return nil end
    return index
end

-- The addressed auction, by the SAME index the ranker recorded. A modern
-- `auctionID` is absolute, so the identity comparison above catches an index that
-- now addresses another listing — which is why this lane needs no page rule.
local function readModernItemRow(self, indexOnPage, row)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetItemSearchResultInfo) then return nil end
    local index = validIndex(indexOnPage)
    if not index or type(row) ~= "table" then return nil end
    local key = modernItemKey(row.itemId)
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
    return {
        itemId = tonumber(row.itemId),
        count = quantity,
        buyoutCopper = buyout,
        auctionId = tonumber(info.auctionID),
        own = modernRowIsOwn(self, info),
        commodity = false,
    }
end

-- The addressed commodity row. It proves the response the surface ranked still
-- holds what it showed; the QUANTITY this lane actually buys is solved over the
-- whole response below, because the server sweeps the fill across listings and
-- the addon chooses no rows at all.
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
    return {
        itemId = itemId,
        count = quantity,
        buyoutCopper = unit * quantity,
        unitCopper = unit,
        auctionId = tonumber(info.auctionID),
        own = modernRowIsOwn(self, info),
        commodity = true,
    }
end

local function readModernAddressedRow(self, indexOnPage, row)
    if type(row) == "table" and row.commodity == true then
        return readModernCommodityRow(self, indexOnPage, row)
    end
    return readModernItemRow(self, indexOnPage, row)
end

-- The re-read port, keyed by generation. Both readers ship here, so the ten
-- checks stay ONE ladder rather than two that can drift.
BBB.AH_BUY_READERS = BBB.AH_BUY_READERS
    or { legacy = readLegacyAddressedRow, modern = readModernAddressedRow }

--- How many addressed row reads this session has performed. Published so "no
--- neighbouring index is read" is a number rather than a promise.
function BBB:AHBuyRowReads()
    return rowReads
end

-- ── The commodity quantity solve (section 9.4a) ─────────────────────────────
--
-- WHERE THE PER-UNIT CAP ACTUALLY BINDS. `StartCommoditiesPurchase(itemID, N)`
-- buys the server's cheapest N units swept across listings at a blended total, so
-- comparing only `total <= cap * N` passes whenever cheap units drag the mean
-- under the cap — 150 units at 0.5g plus 50 at 5g against a 2g cap is a quarter
-- of the order bought at 2.5x the number the player configured. So N is solved
-- from the units that are INDIVIDUALLY at or under the cap, and the marginal unit
-- price is carried out for the confirm-time check.
--
-- OWNER UNITS ARE EXCLUDED from `eligible`, because the server will not sell the
-- player their own stock: counting them solves N over quantity that cannot fill,
-- and the fill then comes from rows above the cap or falls short.
local eligibleReads = 0

--- How many commodity result rows the quantity solve has read this session.
--- Counted apart from the addressed re-reads: a fill is arithmetic over the whole
--- response, and folding it into `AHBuyRowReads` would make "exactly one index was
--- read" unmeasurable on the lane that still owes it.
function BBB:AHBuyEligibleReads()
    return eligibleReads
end

local function solveCommodityFill(self, itemId, capCopper, remaining, frozen)
    local ns = modernNamespace()
    if not ns or not callable(ns.GetNumCommoditySearchResults)
        or not callable(ns.GetCommoditySearchResultInfo) then
        return nil, "unsupported_client"
    end
    local okCount, count = guarded(ns.GetNumCommoditySearchResults, itemId)
    local rows = okCount and (tonumber(count) or 0) or 0
    local ceiling = math.max(1, math.floor(tonumber(BBB.AH_BUY_COMMODITY_MAX_ROWS) or 200))
    local units, eligible, ownUnits, aboveCap = {}, 0, 0, 0
    for position = 1, math.min(rows, ceiling) do
        eligibleReads = eligibleReads + 1
        local ok, info = guarded(ns.GetCommoditySearchResultInfo, itemId, position)
        if ok and type(info) == "table" then
            local unit = tonumber(info.unitPrice)
            local quantity = tonumber(info.quantity)
            if unit and quantity and unit > 0 and quantity > 0 then
                if unit > capCopper then
                    aboveCap = aboveCap + quantity
                elseif modernRowIsOwn(self, info) then
                    ownUnits = ownUnits + quantity
                else
                    eligible = eligible + quantity
                    units[#units + 1] = { unit = unit, quantity = quantity, at = position }
                end
            end
        end
    end
    if eligible <= 0 then
        -- Two different sentences, because they have two different answers: raise
        -- your cap, or wait for somebody else to list.
        if ownUnits > 0 and aboveCap == 0 then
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
        eligible = eligible,
        ownUnits = ownUnits,
        aboveCapUnits = aboveCap,
    }
end

-- The standing two-stage purchase lives with the observation window further down;
-- the ladder has to ask it whether N is already frozen, so the reader is declared
-- here and filled in there.
local standingFrozenQuantity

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
-- `unknown`. Neither is a state CLAIM: the server's derivation from receipts is
-- authoritative on the next plan, and the local counter is a session bound and a
-- display hint (section 9.6). `stockOffset` lives in the same table and is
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

-- ONE TASK, ONE RUNNING TOTAL, WHICHEVER REVISION BOOKED IT. The site mints a buy
-- task per list line and item (`generated_key`), so a task uid never names another
-- item, and it keeps the task's progress across a revision bump. This store is keyed
-- by revision all the same, so a bump before the /reload that uploads a purchase's
-- receipt (which the site then files as superseded) left the new revision's row empty
-- and the plan at the site's 0: read at the new revision alone, the units this client
-- had already bought were offered, and bought, again. So a task's session progress is
-- the highest total any of its rows holds.
--
-- Read on every list refill for every task, so the walk is made once per change of
-- the store rather than per question: `bookProgress` is the only writer and counts
-- each write in `writes`, and a store replaced outright is a different table.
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

-- Hold `progress` to AH_BUY_PROGRESS_MAX rows, oldest `at` first (an undatable row
-- before every dated one, a tie broken by key so one store always loses the same
-- rows), and never:
--   * `keep`, the row the caller just wrote;
--   * a row a task the resident plan still carries reads: its own revision's, and
--     the one holding its highest total. `AHBuyRemaining` reads the larger of the
--     plan's progress and that total, and the plan's figure is constant for the
--     session — so dropping that row would let a completed task be bought again,
--     the reload hole this store exists to close. A lower row of the same task, at
--     any revision, says nothing the kept one does not. The resident rows can hold
--     the store over a bound set below their count; the plan's own task ceilings
--     (Bridge.lua) bound that overrun, and the shipped bound sits above the one
--     that counts (see AH_BUY_PROGRESS_MAX).
-- A caller that cannot read the plan drops nothing: it cannot tell which rows are
-- safe to drop, and the next write that can read one trims the store back.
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

-- The quantity still wanted: `requestedQty − max(plan progress, session
-- progress)`.
--
-- THE `max` IS THE FIX FOR THE RELOAD HOLE. The plan chunk reaches the game only
-- after a `/reload`, so `plan.progress.qty` is a CONSTANT for the whole session:
-- reading it alone would let a player complete a 200-unit task and complete it
-- again, repeatedly, passing all ten checks each time.
--
-- `local.stockOffset` is NOT part of this, in these words, because the press
-- that writes it ("reduce remaining to N") is a DISPLAY affordance: folding it in
-- would let a player with the items already banked emit a completion for a task
-- on which no purchase occurred, and the server reads a completion with no
-- preceding result event as exact delivery.
--
-- `task` is a record from `BBB:WorkflowTasks()`; the answer is the remaining
-- quantity, and nil where the task declares none.
--
-- `action`, where the caller holds the task's validated block, is the FAIL-CLOSED
-- half: a task that declares no quantity is bounded by the block's own `qty` rather
-- than by nothing. Unbounded, the commodity solve took every eligible unit on the
-- house as the quantity to buy, and the addressed lanes bought stack after stack
-- with no remainder ever reaching zero.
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
-- Resolved at CALL time, one home each: `Locales\enUS.lua` loads after this file,
-- so a label captured at module load is nil for the whole session.

-- The player-facing sentence for a refusal, or nil for a token outside the set.
-- Nil rather than the token: a surface that rendered `cap_exceeded` is a surface
-- nobody proof-read, and one that renders nothing is a test failure.
--
-- `reason` is a member of `BBB.AH_BUY_REFUSALS` and `detail` the third answer of
-- `BBB:AHBuyRevalidate`.
--
-- A copper figure as the coin text every money surface shows, or nil for a value
-- the shared formatter refuses (so the sentence without numbers is used instead).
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

function BBB:AHBuyRefusalText(reason, detail)
    if reason == "plan_stale" then
        return BBB.LocaleLabel("AH_BUY_PLAN_STALE",
            "your task list changed; the desktop app"
            .. " fetches a fresh one; /reload picks it up")
    elseif reason == "not_available_here" then
        -- The task's own realm, faction and character, at a neutral house: not another
        -- realm's task, and the player's fix is the faction house, not another toon.
        if type(detail) == "table" and detail.cause == "neutral_house"
            and callable(self.WorkflowNeutralHouseText) then
            return self:WorkflowNeutralHouseText()
        end
        return BBB.LocaleLabel("AH_BUY_NOT_AVAILABLE_HERE",
            "this task belongs to another realm or another character")
    elseif reason == "adapter_disabled" then
        return BBB.LocaleLabel("AH_BUY_DISABLED",
            "guided buying is turned off")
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
            "this realm's auction house is not the one this attempt spoke to")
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
        return BBB.LocaleLabel("AH_BUY_LISTING_MOVED",
            "that listing changed while you were reading it; search again")
    elseif reason == "own_auction_only" then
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
    elseif reason == "quote_unavailable" then
        return BBB.LocaleLabel("AH_BUY_QUOTE_UNAVAILABLE",
            "the game did not quote a price for that quantity")
    elseif reason == "throttle_not_ready" then
        return BBB.LocaleLabel("AH_BUY_THROTTLE_NOT_READY",
            "the auction house is still catching up; the button arms itself")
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
        return BBB.LocaleLabel("AH_BUY_LISTING_RECHECKING",
            "the price is above what your search showed; checking the listings again")
    elseif reason == "quantity_changed" then
        return BBB.LocaleLabel("AH_BUY_QUANTITY_CHANGED",
            "the quantity changed, so the purchase was cancelled; start it again")
    elseif reason == "no_purchase_started" then
        return BBB.LocaleLabel("AH_BUY_NO_PURCHASE_STARTED",
            "there is no purchase waiting to be confirmed")
    elseif reason == "receipt_queue_full" then
        return BBB.LocaleLabel("AH_BUY_RECEIPT_QUEUE_FULL",
            "your purchase log is full; /reload before buying more")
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
            "the purchase could not be confirmed; check your bags and mail")
    end
    return nil
end

--- Why a `failed` outcome failed, in the player's own terms. Two words, two
--- sentences: a client that refused the call is a client this family cannot run
--- on, and a client that accepted it and then reported the purchase failed is a
--- market that moved. Nil for a word outside `BBB.AH_BUY_FAILURES`.
function BBB:AHBuyFailureText(failure)
    if failure == "protection_refused" then
        return BBB.LocaleLabel("AH_BUY_PROTECTION_REFUSED",
            "the game refused the action; it is not supported here")
    elseif failure == "purchase_failed" then
        return BBB.LocaleLabel("AH_BUY_PURCHASE_FAILED",
            "the auction house did not complete that purchase")
    end
    return nil
end

--- The caption of render state (d)'s one affordance. It is deliberately NOT a
--- Buy button: re-arming normally lets the player buy again something they may
--- already have bought, and disarming permanently strands a genuinely failed one.
function BBB:AHBuyTryAgainText()
    return BBB.LocaleLabel("AH_BUY_TRY_AGAIN",
        "I checked my bags and mail — try again")
end

-- How many bytes of a stored character name the sentence below renders. Room for a
-- WoW Forever name, which is a first and a last name; anything longer came from a
-- hand-edited saved file.
local UNCONFIRMED_ELSEWHERE_NAME_MAX = 48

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
-- REGISTERED LAZILY, on the first question anybody asks this lane, and that is a
-- deliberate reading of `Actions.lua`'s own contract rather than a convenience.
-- The registry is per-session state: `test_action_adapter_contract.lua` pins that
-- NOTHING is registered at file load, because a registry that was a shipped
-- constant would answer `available` for an adapter whose file this client no
-- longer loads. So the lane registers itself the first time it is asked anything,
-- which is also the first moment its answer could matter.
--
-- The eight fields are the registry's contract. `prepare`, `arm`, `commit` and
-- `observe` are thin: this file's own entry points carry the ten checks and the
-- window, and the registry's job is that gate 3 of the plan choke can see a
-- family that exists here.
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

local function taskRecord(self, uid)
    if not callable(self.WorkflowTasks) then return nil end
    local ok, tasks = guarded(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil end
    for _, task in ipairs(tasks) do
        if task.taskUid == uid then return task end
    end
    return nil
end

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

-- The final live revalidation: section 9.6's ten checks, in its order, first
-- failure wins and STOPS.
--
-- Reads only. Nothing here writes to the store, emits a receipt or touches a
-- protected call, so a surface may run it to decide whether to arm a button and
-- `BBB:AHBuyConfirm` runs it AGAIN inside the click handler — which is the whole
-- point of a *final* revalidation.
--
-- The `request` is `{ taskUid, row, taskRevision?, overDeliveryAck?, capStaleAck?,
-- armGeneration? }`. The answer is the prepared record — everything the commit
-- needs and nothing it does not — or the refusal, a member of
-- `BBB.AH_BUY_REFUSALS`, with the diff or the affordance's own numbers beside it.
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
    return sharedChecks(self, request, uid, row, inputs)
end

-- ── The PLAN lane's checks 1-4 ──────────────────────────────────────────────
--
-- Split out of `AHBuyRevalidate` when the local lane landed. Unchanged in order and
-- in words: the plan is readable, the row was not recompiled, the scope and the
-- assigned character are this client's, and the plan choke hands out the block.
planInputs = function(self, request, uid)
    -- Check 1. The plan is readable, unexpired and clocked.
    if not callable(self.WorkflowPlanState) then return nil, "plan_stale" end
    local okState, state = guarded(self.WorkflowPlanState, self)
    if not okState or type(state) ~= "table" or state.status ~= "active" then
        return nil, "plan_stale"
    end
    local task = taskRecord(self, uid)
    if not task then return nil, "plan_stale" end

    -- Check 2. The row was not recompiled under the player between the render and
    -- the click. A caller that never recorded a revision cannot be asked about it.
    if request.taskRevision ~= nil and request.taskRevision ~= task.revision then
        return nil, "plan_stale",
            { field = "revision", was = request.taskRevision, now = task.revision }
    end

    -- Check 3. The task's scope against this client, through Bridge's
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

    return {
        lane = "plan",
        task = task,
        action = action,
        family = family,
        taskRevision = task.revision,
        planSequence = state.planSequence,
        deviceRef = state.deviceRef,
        remaining = remaining,
    }
end

-- ── The LOCAL lane's checks L1-L3 ───────────────────────────────────────────
--
-- A line on the player's OWN shopping list (ShoppingLists.lua; owner 2026-09-25,
-- "shopping lists should also be buildable in game"). No plan is read here, and that
-- is the point rather than an omission: this lane buys with the website unreachable,
-- the helper never installed, task sync off and no `/reload` since the last sync.
--
-- WHAT REPLACES CHECKS 1-4, one for one, and nothing is dropped that is not about a
-- plan:
--   L1  the line still exists and is the revision the player was shown (the plan's
--       checks 1-2: a line edited or removed under an armed press STOPS and shows
--       which field moved, `list_changed`);
--   L3  the line carries the player's own max price (a local line with none arms
--       nothing: `cap_missing`), and something is still wanted on it;
--   L2  every gate of the plan choke that is not ABOUT the plan, through
--       `BBB:LocalActionTask` — combat, the settled house generation, the family's
--       kill switch, the capability probe, the house open, the block's own shape
--       under the money ceiling. Checks 3 and 3b have no counterpart: the line was
--       built on this account and is bought on the character at the house.
--
-- The cap it hands on is the FIXED copper figure the player saved on the line. Never
-- a market read: the purchase gate is always the number the player set and saw,
-- and this file reads no price at all (tests/support/price_fence.lua).
local function localBuyBlock(self, line, listName)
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
        maxUnitCopper = { copper = line.capCopper, source = 0 },
        srcs = { { name = "your max price", asOf = stamp } },
    }
end

localInputs = function(self, request, uid)
    -- L1.
    local line = nil
    if callable(self.ShoppingLocalLine) then
        local okLine, found = guarded(self.ShoppingLocalLine, self, uid)
        if okLine and type(found) == "table" then line = found end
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

    -- L3.
    if tonumber(line.capCopper) == nil then
        return nil, "cap_missing", { field = "cap", lane = "local" }
    end
    if (tonumber(line.remaining) or 0) <= 0 then
        return nil, "nothing_remaining", { remaining = 0, lane = "local" }
    end

    -- L2.
    if not callable(self.LocalActionTask) then return nil, "adapter_unsupported" end
    local action, blocked, family =
        self:LocalActionTask("buy", localBuyBlock(self, line, line.listName))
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
    }
end

-- ── Checks 4a-10, one body for both lanes ───────────────────────────────────
sharedChecks = function(self, request, uid, row, inputs)
    local action, family = inputs.action, inputs.family
    local isPlan = inputs.lane == "plan"

    -- The purchase MODE, which every lane here spends as a buyout: the legacy
    -- `PlaceAuctionBid` and the modern `PlaceBid` are both handed the row's whole
    -- buyout, and a commodity fill has no bid at all. The wire admits `bid` (spec 02),
    -- so a block asking for one would have paid the full buyout for a task that meant
    -- to bid. Refused, with its own sentence, until a lane places a bid.
    if action.mode ~= nil and action.mode ~= "buyout" then
        return nil, "adapter_unsupported", { field = "mode", was = action.mode }
    end

    -- Check 4a. The item the TASK names, read off its own key rather than trusted to
    -- the search that ranked the row. A random-suffix key names ONE variant, and no
    -- read this lane makes can tell the variants of an id apart (the legacy row read
    -- has no suffix return; an id-only modern key addresses them all), so that task
    -- is refused here whatever row it is handed, in the search's own word — and so
    -- is an id the search refuses as a variant container, a caged pet, and a block
    -- whose own `variant` names one beside an unsuffixed key. The row must also be
    -- the task's own item: a row ranked for another task re-reads as itself and
    -- matches its own identity tuple, which check 6 cannot see past.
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

    local okReady, ready, readyReason = pcall(self.AHReady, self, "buy")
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

    -- Check 4c. The evidence queue can still take this purchase's rows. Section
    -- 9.7's all-protected case: at the declared cap with nothing droppable left,
    -- the next money row would be refused, and a purchase whose result cannot be
    -- recorded is one the site will never learn about. Refusing to ARM is the only
    -- branch that neither drops money evidence nor grows the file without bound,
    -- and it is a pre-attempt stop, so it writes nothing itself.
    --
    -- Only for a lane that may write to the queue: with the tasks grant revoked no
    -- receipt is written at all, and a queue an earlier session left full is
    -- nothing to refuse a purchase for. Asked here as well as inside the capacity
    -- predicate, so neither reading alone decides it.
    --
    -- PLAN ONLY: a line on the player's own list writes no task-lane receipt at all
    -- (there is no task), so a full queue is nothing to refuse it for.
    local okSync, syncAllowed = guarded(self.TaskSyncAllowed, self)
    local writesReceipts = isPlan and not (okSync and syncAllowed == false)
    if writesReceipts and callable(self.WorkflowReceiptCapacity) then
        local okRoom, capacity = guarded(self.WorkflowReceiptCapacity, self)
        if okRoom and type(capacity) == "table" and capacity.full == true then
            return nil, "receipt_queue_full",
                { rows = capacity.rows, cap = capacity.cap }
        end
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
        local live = clientCommodityVerdict(row.itemId)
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
        -- NO TRACKER, NO LEGACY LANE. `loadedPage` moves only through the post-hook
        -- above, so on a build where the install did not take it stays nil for the
        -- session and the comparison below would pass every row on every page. This
        -- refusal is what makes the tracker's own header true ("No hook means no
        -- legacy lane at all, and `pageTracked` says so rather than the check
        -- quietly passing"): hazard 1 is that identical stacks from one seller
        -- match the identity tuple field for field, so check 6 does not catch an
        -- index that addressed the wrong page.
        if not pageTracked then
            return nil, "wrong_page", { page = rowPage, loaded = nil, tracked = false }
        end
        -- INSTALLED AND NEVER FIRED, which is the same fail-open one state later:
        -- the hook moves `loadedPage` when a query is ISSUED, so until the first
        -- one it is nil while the frame may hold any page at all — a `/reload` in
        -- front of an open auction house leaves the client showing what it was
        -- showing and this file's tracker starting again from nothing. Whether the
        -- client keeps that list across the reload does not have to be settled to
        -- decide this: the only safe answer to "which page is loaded" is the one
        -- the hook saw, and it has seen none. Refusing here costs a search the
        -- player was about to run anyway, and the search is what fires the hook.
        if loadedPage == nil then
            return nil, "wrong_page", { page = rowPage, loaded = nil, tracked = true }
        end
        if loadedPage ~= rowPage then
            return nil, "wrong_page", { page = rowPage, loaded = loadedPage }
        end
    end

    -- Check 5. A fresh, single-purpose re-read of the ADDRESSED row — never a
    -- walk, never a neighbour.
    local reader = BBB.AH_BUY_READERS[generation]
    if not callable(reader) then return nil, "unsupported_client" end
    local okRead, fresh = pcall(reader, self, row.indexOnPage, row)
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

    -- Check 6b. Not the player's own listing.
    local names = ownNames(self)
    if fresh.own == true or row.own == true or isOwnSeller(names, fresh.seller) then
        return nil, "own_auction_only", { field = "seller", now = fresh.seller }
    end

    local count = tonumber(fresh.count) or 0
    local total = tonumber(fresh.buyoutCopper) or 0
    if count <= 0 or total <= 0 then return nil, "listing_moved" end

    local remaining = inputs.remaining

    -- Check 7 on the commodity lane, and it comes FIRST here because the quantity
    -- IS the solve: the addressed row was informational, the server sweeps the
    -- fill across listings, and section 9.4a's N is `min(taskRemaining, eligible)`
    -- over the units individually at or under the cap. The cap the solve needs is
    -- read here on this lane alone; the addressed lane still reads it at check 8.
    local fill = nil
    if commodity then
        local capForFill, capReason, capDetail = readCapCopper(action)
        if not capForFill then return nil, capReason, capDetail end
        local frozen = standingFrozenQuantity(uid)
        local solved, solveReason, solveDetail =
            solveCommodityFill(self, fresh.itemId, capForFill, remaining, frozen)
        if not solved then return nil, solveReason, solveDetail end
        -- A player-chosen N, honoured only DOWNWARD and only before stage one:
        -- the stepper is live in the ranked state and frozen the moment
        -- `StartCommoditiesPurchase` has quoted a particular (item, N) pair.
        local asked = tonumber(request.quantity)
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
                    solveCommodityFill(self, fresh.itemId, capForFill, remaining, asked)
                if not narrowed then return nil, narrowReason, narrowDetail end
                solved = narrowed
            end
        end
        fill = solved
        count = solved.quantity
        total = solved.totalCopper
    end

    -- Check 7. Quantity against the REMAINDER, and it is a confirmation rather
    -- than a refusal (committed rule D24: over-delivery is recorded, never refused
    -- and never clamped). A legacy stack is indivisible, so refusing here would
    -- leave a task for 10 units facing only 20-stacks permanently unfulfillable
    -- with no failure state at all. A commodity fill is divisible, so its N never
    -- exceeds the remainder and this never fires on that lane.
    local overDelivery = false
    if remaining ~= nil and count > remaining then
        overDelivery = true
        if request.overDeliveryAck ~= true then
            return nil, "over_delivery_unconfirmed",
                { count = count, remaining = remaining }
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

    -- Check 9. Funds, with NO rounding margin. An absent `GetMoney` fails closed:
    -- a purchase the player cannot afford is refused by the client anyway, and
    -- guessing "they can" spends a hardware event on a no-op.
    local okMoney, money = guarded(_G.GetMoney)
    if not okMoney or type(money) ~= "number" or money < total then
        return nil, "insufficient_funds",
            { field = "money", was = total, now = okMoney and money or nil }
    end

    -- Check 10. Copper-precision legality on the addressed modern lane, where the
    -- addon passes the amount. A commodity total is the SERVER's own figure and no
    -- price crosses the call at all, so the documented silent rounding cannot
    -- reach it.
    --
    -- The grain on a client without copper values is the SILVER, not the gold:
    -- Blizzard's own money input hides only the copper field there, its price
    -- sanitiser rounds to `COPPER_PER_SILVER`, and the silent failure is a non-zero
    -- copper digit. `BBB.COPPER_PER_SILVER` is the post lane's grain too (declared in
    -- AHPost.lua), read at call time so one value decides both.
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
        generation = generation,
        family = family,
        itemId = fresh.itemId,
        -- The name a buyer invoice will carry, resolved while it is warm: the legacy
        -- row states it, and the modern rows carry none, so the client's own item
        -- name stands in there. Without it a modern purchase's invoice could never
        -- be matched to it — neither confirmed nor claimed.
        itemName = fresh.name or row.name or clientItemName(self, fresh.itemId),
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
        -- The generation this attempt was validated under, so a commit armed at
        -- render time can be asked whether it still describes this client.
        armGeneration = request.armGeneration or generation,
    }
end

-- ── The observation window (section 9.5) ────────────────────────────────────

local attempt = nil          -- the outstanding attempt, or nil
local lastOutcome = nil      -- what the last closed window concluded
local observeFrame = nil
local observeArmed = nil     -- the events this frame currently holds, or nil
local buyCalls = 0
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
local ITEM_CONFIRM_EVENTS = { "ITEM_PURCHASED", "AUCTION_HOUSE_PURCHASE_COMPLETED" }
local ITEM_WATCH_EVENTS = { "BID_ADDED" }
local COMMODITY_CONFIRM_EVENTS = { "COMMODITY_PURCHASE_SUCCEEDED" }
local COMMODITY_FAIL_EVENTS = { "COMMODITY_PURCHASE_FAILED" }

-- WHAT EACH SIGNAL'S ONE ARGUMENT IS, from AuctionHouseDocumentation and named
-- once, because the filter that keeps somebody else's purchase out of this
-- attempt's window is only as good as this table: `ITEM_PURCHASED(itemID)` names an
-- ITEM, while `BID_ADDED(bidID)` and `AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID)`
-- name an AUCTION. Comparing an auction id against an item id would drop every
-- signal on one lane and let every foreign one through on the other. The two
-- commodity outcomes carry NOTHING, so the ten-second window is their only filter.
local SIGNAL_IDENTITY = {
    ITEM_PURCHASED = "itemId",
    AUCTION_HOUSE_PURCHASE_COMPLETED = "auctionId",
    BID_ADDED = "auctionId",
}

-- Is this signal about THIS attempt? An id the attempt does not hold, or a
-- payload that carries none, cannot answer the question — and the window is
-- already bounded to ten seconds, so accepting is the honest default there.
local function signalIsOurs(row, event, first)
    local field = SIGNAL_IDENTITY[event]
    if field == nil then return true end
    local named = tonumber(first)
    local mine = tonumber(row[field])
    if named == nil or mine == nil then return true end
    return named == mine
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

-- ARMED ONLY WHILE AN ATTEMPT IS OUTSTANDING, on a PRIVATE UNNAMED frame.
-- `Gold.lua` already consumes `PLAYER_MONEY` through the shared fan-out, and
-- AceEvent binds ONE callback per (addon, event) — so a fan-out registration here
-- would silently replace whichever module registered first, and the failure would
-- be the gold lane going quiet rather than anything visible on this one.
--
-- The lanes differ ONLY in which events they listen to. A client that publishes an
-- explicit success or failure has told us what happened, so that attempt settles
-- on the event rather than at the deadline; the legacy lane has no such event and
-- its window runs to the end.
local function armObserver(self, events)
    if not observeFrame then
        if not callable(_G.CreateFrame) then return end
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if not ok or type(frame) ~= "table" then return end
        if not callable(frame.RegisterEvent) or not callable(frame.SetScript) then return end
        frame:SetScript("OnEvent", function(_frame, event, first)
            pcall(function()
                if not attempt or attempt.done then return end
                if event == MONEY_EVENT then
                    local okMoney, money = guarded(_G.GetMoney)
                    if not okMoney or type(money) ~= "number" then return end
                    local delta = attempt.money - money
                    attempt.money = money
                    attempt.deltas[#attempt.deltas + 1] = delta
                    return
                end
                -- An event naming ANOTHER listing is somebody else's purchase, and
                -- attributing it here would confirm one that never happened.
                if not signalIsOurs(attempt, event, first) then
                    attempt.foreignSignals = (attempt.foreignSignals or 0) + 1
                    return
                end
                attempt.signals[#attempt.signals + 1] = event
                if attempt.confirmEvents[event] then
                    attempt.confirmedBy = event
                    settleAttempt(BBB)
                elseif attempt.failEvents[event] then
                    attempt.failedBy = event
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
    local confirm, fail = {}, {}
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
        end
    end
    return watch, confirm, fail
end

local function receipt(self, event, details)
    if not callable(self.StoreWorkflowReceipt) then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

-- Record an attempt whose window closed at `unknown`, so section 9.6's render
-- state (d) has the attempt's own facts to show and ES-SHOP-18's invoice matcher
-- has something to match against. Bounded, oldest first.
local function rememberPending(self, row)
    local rows = pendingTable(self)
    if not rows then return end
    -- Through StoredBound, like `pruneProgress`: `#rows >= cap` against a NaN or an
    -- infinity never holds, and the store then grew without limit.
    local cap = math.max(1, math.floor(BBB.StoredBound(BBB.AH_BUY_PENDING_MAX, 200)))
    while #rows >= cap do table.remove(rows, 1) end
    rows[#rows + 1] = row
end

-- Book `count` more units against a PLAN task and answer its new running total, and
-- the total it stood at before them.
--
-- THE TOTAL STARTS FROM WHAT ALREADY COUNTS: the larger of the resident plan's own
-- figure for the task and this store's, the same maximum `BBB:AHBuyRemaining` reads
-- — so a purchase on top of units the plan already says were bought (another
-- device's, or this one's before a reload) adds to them rather than restarting from
-- this session's zero. Both are the TASK's, whatever revision the purchase names:
-- the site keeps a task's progress across a revision bump and this store answers
-- with the task's highest row, so an invoice that confirms an attempt made at an
-- older revision adds to the units bought since as well.
--
-- AND THE TOTAL IS WHAT A RECEIPT REPORTS. The server keeps the HIGHEST progress it
-- is told (spec 02, Wave 3 D16; the backend's `ADVANCE_TASK_PROGRESS_SQL` is
-- `GREATEST(stored, reported)`), so a task bought as two stacks of twenty that
-- reported 20 and 20 stayed at 20 of 40 on the site, in every later plan's progress,
-- and in the remainder any device without this row then offered again. AHPost.lua
-- and VendorAdapter.lua report their running totals for the same reason.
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

-- Close the outstanding attempt's window and record what happened.
--
-- Called by the window's own deadline, and published so a surface (and a test)
-- can settle without waiting. Idempotent: a settled attempt settles once. Answers
-- the outcome word it recorded, or nil where there was nothing outstanding.
function BBB:AHBuySettle()
    return settleAttempt(self)
end

settleAttempt = function(self)
    local row = attempt
    if not row or row.done then return lastOutcome and lastOutcome.outcome or nil end
    row.done = true
    disarmObserver()

    local outcome, failure, wireReason = "unknown", nil, nil

    -- The refusal question FIRST. A client that refused the call did not perform
    -- it, whatever the money did — and a refusal that is ours is a VISIBLE failure
    -- rather than the silent `unknown` invariant 9 exists to prevent.
    local okRefusal, refusal = guarded(self.WorkflowActionRefusal, self, row.token)
    if okRefusal and refusal ~= nil and refusal ~= "unknown" then
        outcome, failure, wireReason = "failed", "protection_refused", refusal
    elseif row.confirmedBy then
        -- THE CLIENT SAID SO. Only the modern lanes publish an event that means
        -- "this purchase happened", and where one arrived it outranks every
        -- inference: a money delta is evidence, a success event is testimony.
        outcome = "confirmed"
    elseif row.failedBy then
        outcome, failure, wireReason = "failed", "purchase_failed", "unknown_failure"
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
    -- A confirmed purchase is recorded on the player's own line instead, and the
    -- ledger row below is written for both lanes on the ledger's own consent.
    local isLocal = row.lane == "local"

    if outcome == "confirmed" then
        -- The quantity the CLIENT AGREED TO: the stack that was addressed, or on
        -- the commodity lane the N that was passed to the confirm call. Never the
        -- quantity a success event happened to carry and never a bag delta —
        -- inferring one from bags is prohibited by the spec in those words,
        -- because mail delivery, stack merging and concurrent loot all move bags.
        if isLocal then
            if callable(self.ShoppingLocalRecordBought) then
                pcall(self.ShoppingLocalRecordBought, self, row.taskUid, row.count)
            end
        else
            -- Booked FIRST, so the result row carries the task's running total
            -- (`bookProgress` says why the server needs the total, not this count).
            local total, before = bookProgress(self, row.taskUid, row.taskRevision,
                row.count)
            details.payload = { result = "confirmed", progress = { qty = total } }
            receipt(self, "action_result_observed", details)
            completeIfReached(self, row, row.requestedQty, total, before)
        end
        -- The ledger evidence, on the `ledger` lane and through its own admission
        -- gate, independently of the receipt above (ruling D-B.2). The client
        -- confirmed this purchase in its window, so this is where it is booked: a
        -- confirmed purchase used to reach the ledger only through its buyer
        -- invoice, which arrives hours later and is read only at a mailbox.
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
            })
        end
        -- Every lane sends a buyer invoice afterwards, and that invoice is this
        -- purchase — already booked. Remembered, so neither this lane's sweep nor the
        -- mail lane books it a second time. The commodity lane INCLUDED: it used to be
        -- skipped on the belief that a commodity purchase mails no invoice, but the
        -- owner's WoW Forever mailbox (2026-09-25) holds "Auction won" invoices for
        -- stackable purchases (two Light Leather, three Coarse Thread), and
        -- Blizzard's live and forever MailFrame.lua both render a buyer invoice for a
        -- commodity purchase (`commerceAuction`, and "multiple sellers" where the
        -- fill swept several). Skipped, the mail lane booked every such invoice beside
        -- this row.
        if total and count then
            local okRealm, realmKey = guarded(self.GetRealmKey, self)
            local who = BBB:GetPlayerName()
            local okNow, now = guarded(self.ServerNow, self)
            rememberBooked(self, {
                itemName = row.itemName,
                count = count,
                buyoutCopper = total,
                realmFaction = (okRealm and type(realmKey) == "string" and realmKey ~= "")
                    and realmKey or nil,
                character = (type(who) == "string" and who ~= "") and who or nil,
                at = (okNow and type(now) == "number") and math.floor(now) or row.at,
            }, (okNow and type(now) == "number") and math.floor(now) or nil)
        end
    elseif outcome == "failed" then
        -- TWO FAILURES, TWO SHAPES ON THE WIRE. A refused CALL is `client_error` in
        -- the `action_result_observed` vocabulary, and the SPECIFIC fact
        -- (`action_blocked` versus `action_forbidden`) travels on the `task_blocked`
        -- row beside it, which is the vocabulary that carries both. A purchase the
        -- client ACCEPTED and then reported failed (the commodity lane's own event)
        -- is not a refusal: it settles `failed` / `unknown_failure` on the result row
        -- alone (spec 02, as the craft lane settles a cast the client fails), because
        -- `unknown_failure` is no `task_blocked` word and the receipt store refused
        -- that row, so the site heard only a mislabelled refusal. Neither row names a
        -- family: this is a fact about ONE attempt, not about the whole lane, so the
        -- family-wide dedupe must not fold it.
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
    else
        -- UNKNOWN IS NOT ZERO: no `progress` field at all, and the attempt stays
        -- outstanding so render state (d) can show it.
        if not isLocal then
            details.payload = { result = "unknown" }
            receipt(self, "action_result_observed", details)
        end
        local okRealm, realmKey = guarded(self.GetRealmKey, self)
        local who = BBB:GetPlayerName()
        rememberPending(self, {
            attemptKey = row.attemptKey,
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
            count = row.count,
            buyoutCopper = row.totalCopper,
            at = row.at,
            -- WHOSE mailbox may confirm this. `pending` is account-wide while an
            -- invoice is read on one character standing at one mailbox, and Classic
            -- auction houses are faction-split — so without these an alt could
            -- confirm a purchase made on another realm's other faction.
            realmFaction = (okRealm and type(realmKey) == "string" and realmKey ~= "")
                and realmKey or nil,
            character = (type(who) == "string" and who ~= "") and who or nil,
        })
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
        deltas = #row.deltas,
        commodity = row.commodity or false,
        signal = row.confirmedBy or row.failedBy or nil,
    }
    attempt = nil
    return outcome
end

--- What the last closed observation window concluded, as a fresh record.
function BBB:AHBuyOutcome()
    if lastOutcome == nil then return nil end
    local out = {}
    for key, value in pairs(lastOutcome) do out[key] = value end
    return out
end

-- ── The commit (section 10.2) ───────────────────────────────────────────────

-- Buy the revalidated listing. **Call this from inside the OnClick handler of a
-- button the player pressed, and from nowhere else**: `PlaceAuctionBid` is
-- `#hwevent` since 2.0, so a call from a timer or a callback is refused by the
-- client and the hardware event is spent on nothing.
--
-- ONE CLICK PERFORMS ONE PURCHASE. The revalidation runs again here, immediately
-- before the protected call, because a *final* revalidation that ran at render
-- time is not final — and a mismatch STOPS rather than buying the row that moved.
--
-- `request` is the same shape `BBB:AHBuyRevalidate` takes, or a prepared record it
-- already returned. The answer is whether the call was issued, the prepared record
-- on success or the refusal word instead of it, and the diff behind a refusal.
--
-- ONE MONEY CALL, THREE LANES. The attempt record, the attempt receipt, the arm
-- token, the observation window and its deadline are IDENTICAL whichever call is
-- about to be made — which is the whole reason the modern lanes are arms of this
-- file rather than a second one. `invoke` is the only thing that differs, and it
-- is called exactly once.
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

    local watch, confirmEvents, failEvents = observationPlan(prepared)
    attempt = {
        attemptKey = attemptKey,
        lane = isLocal and "local" or "plan",
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        itemId = prepared.itemId,
        itemName = prepared.itemName,
        auctionId = prepared.auctionId,
        count = prepared.count,
        totalCopper = prepared.totalCopper,
        commodity = prepared.commodity or false,
        requestedQty = requestedQty,
        money = (okMoney and type(money) == "number") and money or 0,
        deltas = {},
        signals = {},
        confirmEvents = confirmEvents,
        failEvents = failEvents,
        at = (okNow and type(now) == "number") and math.floor(now) or nil,
        done = false,
    }
    armObserver(self, watch)

    -- The pending-action token, set immediately before the protected call so the
    -- global `ADDON_ACTION_*` events can be attributed to THIS call and to nothing
    -- else. Both spellings of the function name normalise to one token inside
    -- Bridge, so a client reporting `C_AuctionHouse.PlaceAuctionBid` is still ours.
    local pending = attempt
    pending.token = self:ArmWorkflowAction(prepared.taskUid, callName)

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
-- TWO CLICKS, ONE PURCHASE, AND A SERVER ROUND TRIP BETWEEN THEM. Stage one asks
-- the server to quote a particular `(itemID, N)` pair; the quote comes back on a
-- later frame; stage two pays it. Everything hard about this lane lives in the gap:
--
--   * THE PRICE CAN MOVE. A second `COMMODITY_PRICE_UPDATED` between the stages is
--     the server re-quoting, and confirming at a figure the player never saw is
--     exactly what "stop and show the diff" exists to prevent. So the confirm
--     compares the figure the CALLER states against the standing quote and refuses
--     when they differ, rather than paying whatever is current.
--   * N IS FROZEN AT CLICK 1. The quote is a property of the pair that was passed,
--     so a lowered N between the stages would confirm a quantity the server never
--     quoted. Any change cancels the purchase and needs a fresh click 1, and the
--     confirm call is only ever handed the quantity `Start` was handed.
--   * READINESS SITS BETWEEN THE STAGES. `ConfirmCommoditiesPurchase` is
--     `#hwevent`, so a click spent while the throttled-message system is shut is a
--     LOST hardware event and a no-op the observation window would then have to
--     record as `unknown` on a purchase that never started. The affordance arms
--     only when a live total exists and the system says it is ready, and it
--     re-arms on the client's own ready event.
--   * THE SERVER'S TOTAL IS THE QUOTE. `COMMODITY_PRICE_UPDATED(updatedUnitPrice,
--     updatedTotalPrice)` is documented on every modern branch, and a purchase
--     sweeps the cheapest N across price tiers, so the total is a blended sum N
--     need not divide and the unit beside it is only an integer average. The
--     total is believed whatever the unit says; an event without one quotes
--     NOTHING, and no estimate over the cached search ever stands in for it —
--     `ConfirmCommoditiesPurchase` takes no price and charges the server's figure,
--     so a number of ours on the confirm is a number nobody will be charged.
--   * A RISE STOPS ONCE AND SHOWS BOTH FIGURES. The player agreed at click 1 to
--     the total the button showed then. A server total above it refuses
--     `quote_changed` naming both, the purchase stands, and only the NEXT press at
--     the new figure pays it; a total above the cap for N, or above the plan's own
--     ceiling on the whole purchase (`maxTotalCopper`), refuses `cap_exceeded` and
--     hands the purchase back, because no acknowledgement makes either payable.

local purchase = nil            -- the standing two-stage purchase, or nil
local lastPurchaseEnd = nil     -- why the last one ended, for the surface
local quoteFrame = nil
local quoteArmed = nil

-- The client signals that move a standing purchase. `AUCTION_HOUSE_CLOSED` is
-- teardown: a quote outliving the window it was taken in is a purchase the player
-- can no longer see.
local QUOTE_EVENTS = {
    "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_CLOSED",
    -- The client's commodity rows were read again, which is what a recheck waits on
    -- (`maybeRecheck`).
    "COMMODITY_SEARCH_RESULTS_UPDATED",
}

standingFrozenQuantity = function(taskUid)
    if not purchase or purchase.taskUid ~= taskUid then return nil end
    return purchase.quantity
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
-- holding a quote this addon has stopped tracking.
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
        pcall(ns.CancelCommoditiesPurchase)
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

-- Check 8b's PER-UNIT half, which no figure the server sends can prove: the
-- `{ field, was, now }` of a quote above what N costs over the units the client's
-- search rows show at or under the cap, and the refusal word — or nil where the rows
-- explain the quote.
--
-- THE BLENDED TOTAL IS NOT THE CAP. `total <= cap x N` passes whenever cheap units
-- drag the mean under the cap, and the quote's unit is only that mean, so a fill
-- that took units the rows no longer show at or under the cap read as an ordinary
-- rise (section 9.4a's own worked example: 150 at 50 and 50 at 500 is 32,500, under
-- 200 x 200), and the press after the stop paid it. The solve over the rows is the
-- only per-unit evidence there is, so a quote above it is handed back for a fresh
-- search rather than shown as a rise: the listings behind it moved, and nothing
-- says to what.
--
-- `proven` is the confirm's own solve (its revalidation, N frozen). The read-time
-- arm passes none, and solves the rows again only for a quote above the click-1
-- estimate, which is that same solve over the same rows until they refresh.
--
-- BOTH ARMS HOLD THE QUOTE TO THE LARGER OF THE TWO: the click-1 estimate, which is
-- what the rows proved at the press the player agreed to, and the fresh solve. A
-- quote at or under the estimate is a figure the player already said yes to, so a
-- row refresh that came in CHEAPER (the market moved in their favour) is not a
-- listing that moved; the confirm used to hold that quote to the cheaper solve alone,
-- and handed back a purchase the pane had just shown armed.
local function unprovenFill(self, standing, proven)
    local quote = standing and standing.quote
    if not quote then return nil end
    local estimate = tonumber(standing.estimateCopper)
    if estimate ~= nil and quote.totalCopper <= estimate then return nil end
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
-- `unprovenFill` can only prove a rise over the rows the client HOLDS, and nothing
-- says the client re-reads them between `Start` and `Confirm`. A server total above
-- them is either a fill the rows would show above the cap, or rows that are simply
-- older than the quote, and handing every such rise back as `listing_moved` made a
-- one-copper re-quote on a liquid market a manual search, a click and a cancel, over
-- and over. So before a rise is handed back the lane asks the client to read that
-- item's rows again (`RefreshCommoditySearchResults`, feature-detected, one throttled
-- message charged to the coordinator's budget like any other), once per quoted figure,
-- and holds the purchase meanwhile under `listing_rechecking`. When the rows answer,
-- the NEXT press is judged against them: a rise they explain keeps its own rule (stop
-- once, then the press at the shown figure pays it), and one they still cannot explain
-- is handed back. Nothing here presses anything — the request is a read, sent from the
-- client's own events, and every purchase is still the player's press after the full
-- revalidation. A client with no refresh, a spent budget, a call that raised, or rows
-- that do not answer inside the quote wait fall back to what there was before: the
-- rise is handed back as `listing_moved`.

-- The surfaces that paint a standing purchase, told that its state moved on an event
-- they do not hear. Asked by their published refresh method, never assumed — the
-- coordinator's `READINESS_SURFACES` precedent.
local function announcePurchase(self)
    local fn = self.ShoppingRefresh
    if callable(fn) then pcall(fn, self) end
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

-- Ask for a recheck of the standing quote if it needs one: above the figure the
-- player agreed to, inside both caps (a breach is a breach whatever the rows say),
-- above what the rows the client holds show N costing, and not already asked about.
-- Run on the quote's own event, never on a read.
local function maybeRecheck(self)
    local standing = purchase
    if not standing or not standing.quote or recheckFor(standing) ~= nil then return end
    if capBreach(standing) ~= nil then return end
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
    announcePurchase(self)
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
                elseif event == "COMMODITY_PRICE_UNAVAILABLE" then
                    -- The listings behind the quote are gone. There is no figure to
                    -- confirm at, so the purchase ends rather than standing armed
                    -- over nothing.
                    cancelPurchase(BBB, "quote_unavailable")
                elseif event == "AUCTION_HOUSE_CLOSED" then
                    cancelPurchase(BBB, "ah_closed")
                end
                -- The ready event arms nothing: the arm is evaluated at READ time,
                -- so the next question the surface asks sees it. It only lets a
                -- recheck that was waiting for the gate go out.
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
        taskUid = prepared.taskUid,
        taskRevision = prepared.taskRevision,
        planSequence = prepared.planSequence,
        deviceRef = prepared.deviceRef,
        itemId = prepared.itemId,
        itemName = prepared.itemName,
        quantity = prepared.quantity or prepared.count,
        capCopper = prepared.capCopper,
        maxTotalCopper = prepared.maxTotalCopper,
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
    pcall(ns.StartCommoditiesPurchase, prepared.itemId, standing.quantity)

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

-- The standing commodity purchase as the surface renders it, or nil plus the
-- record of how the last one ended.
--
-- The arm is evaluated HERE, at read time, so an expired quote and a client that
-- has not caught up are both answered by the question rather than by a timer that
-- fired at some other moment.
--
-- A standing purchase answers `armed` and, where it is not, the `reason` word (a
-- member of `BBB.AH_BUY_REFUSALS`) with its `reasonDetail` — `{ was, now }` for a
-- rise the confirm has not yet shown, the cap figures for a breach. `requote` is
-- the standing `{ was, now }` between the figure the player agreed to and the
-- server's, and `agreedCopper` the agreed figure itself.
--
-- The record of how the last one ended is `{ reason, taskUid, itemId, quantity }`,
-- where `reason` is a member of `BBB.AH_BUY_REFUSALS` (so the surface has a
-- sentence for it), `submitted` where the confirm call went out, or nil where the
-- player cancelled it themselves.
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
        elseif breach then
            armed, reason, reasonDetail = false, "cap_exceeded", breach
        elseif unproven and recheckPending(purchase) then
            -- The rows are being read again; the figure behind the refusal is only
            -- what the old rows show.
            armed, reason, reasonDetail = false, "listing_rechecking", unproven
        elseif unproven then
            armed, reason, reasonDetail = false, unprovenReason, unproven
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

-- Give the client its standing purchase back — teardown, a dismissal, or a cap
-- breach the surface saw first. Idempotent and never raises. Answers whether
-- anything was cancelled.
function BBB:AHBuyCancelPurchase(reason)
    return cancelPurchase(self, type(reason) == "string" and reason or nil)
end

-- Click 2: pay the quote the player is looking at.
--
-- **Call this from inside the OnClick handler of a button the player pressed.**
-- `ConfirmCommoditiesPurchase` is `#hwevent`, and every refusal below happens
-- BEFORE the call so a spent click always either buys or explains itself.
--
-- The `request` is `{ taskUid?, taskRevision?, quantity?, totalCopper?, row? }`,
-- where `quantity` and `totalCopper` are what the SURFACE showed and a mismatch
-- with what the client is holding stops the purchase. The answer is whether the
-- confirm call was issued, the prepared record on success or the refusal word
-- instead of it, and the detail behind a refusal.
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
        armGeneration = request.armGeneration,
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
        cancelPurchase(self, "cap_exceeded")
        return false, "cap_exceeded",
            { field = "quoteTotal", was = allowed, now = quoteTotal }
    end
    local marginal = tonumber(prepared.marginalUnitCopper)
    if marginal and marginal > prepared.capCopper then
        cancelPurchase(self, "cap_exceeded")
        return false, "cap_exceeded",
            { field = "unit", was = prepared.capCopper, now = marginal }
    end
    -- The ladder held the ceiling to our estimate at click 1; this is the figure the
    -- call charges. Refused and handed back here, before the rise rule below could
    -- treat it as a price the next press may agree to.
    local ceiling = tonumber(prepared.maxTotalCopper)
    if ceiling ~= nil and quoteTotal > ceiling then
        cancelPurchase(self, "cap_exceeded")
        return false, "cap_exceeded",
            { field = "maxTotal", was = ceiling, now = quoteTotal }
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

function BBB:AHBuyCommit(request)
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

--- How many MONEY calls this session has issued, across all three lanes.
--- Published so "one click, one buy" is a number a test reads rather than a
--- sentence — and so "two clicks, one commodity purchase" is one too: a commodity
--- run adds exactly one here and one to `BBB:AHBuyStartCount`.
function BBB:AHBuyCallCount()
    return buyCalls
end

--- How many commodity purchases this session has OPENED (stage one). Counted
--- apart from the money calls because the two stages are two clicks and the
--- difference between them is the whole point of this lane.
function BBB:AHBuyStartCount()
    return startCalls
end

-- ── "Load page N" (section 9.2I item 3) ─────────────────────────────────────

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
            return BBB:AHBuyReadPage(itemId, page)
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

--- Read one loaded legacy page for `itemId`, in the row shape the ranker takes.
--- Bounded to the page in the frame: it reads the client's own batch and nothing
--- past it.
function BBB:AHBuyReadPage(itemId, page)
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

-- ── Render state (section 9.6's four states) ────────────────────────────────

-- Whether an outstanding attempt was made at THIS market. A row written before the
-- field existed makes no claim about where it was made, so it counts as here.
local function pendingIsThisMarket(held, realmKey)
    return held.realmFaction == nil or held.realmFaction == realmKey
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

--- The attempts whose window closed at `unknown`, oldest first, as fresh records.
--- `opts.here = true` keeps only this character's at this market: the only ones
--- state (d)'s "I checked" press may retire. `opts.market = true` keeps every
--- character's at this market: the ones that hold a task in state (d).
function BBB:AHBuyPending(opts)
    local out = {}
    local rows = pendingTable(self)
    if type(rows) ~= "table" then return out end
    local here = type(opts) == "table" and opts.here == true
    local market = type(opts) == "table" and opts.market == true
    local realmKey, character
    if here or market then
        local okRealm, key = guarded(self.GetRealmKey, self)
        realmKey = (okRealm and type(key) == "string") and key or nil
        local who = BBB:GetPlayerName()
        character = type(who) == "string" and who or nil
    end
    for _, held in ipairs(rows) do
        if type(held) == "table"
            and (not here or pendingIsHere(held, realmKey, character))
            and (not market or pendingIsThisMarket(held, realmKey)) then
            local copy = {}
            for key, value in pairs(held) do copy[key] = value end
            out[#out + 1] = copy
        end
    end
    return out
end

-- Which of section 9.6's four states a task is in.
--
-- `unconfirmed` OUTRANKS `active`, which is the whole point of state (d): a task
-- with an outstanding attempt must not offer a directly-armed Buy, because
-- re-arming normally lets the player pay twice for something they may already
-- have bought.
--
-- HELD BY THE MARKET, RETIRED BY THE CHARACTER. An attempt an alt made at this
-- market holds the task here too: nothing is booked for it until its buyer invoice
-- is read in that alt's mailbox, so the remainder still counts its units, and the
-- ten checks never read this table — this state is the only thing between the
-- player and paying for them twice. But state (d)'s one press retires the attempt,
-- and only the character that made it can check its bags and mail: an alt's press
-- used to delete another character's row, whose buyer invoice then matched
-- nothing and whose purchase was never credited. So the press reads this
-- character's attempts alone (`AHBuyPending({ here = true })`), and a surface
-- shows another character's hold with no press at all. An attempt at another
-- market holds nothing here: it bought on another auction house.
--
-- Asked of `taskUid`, with `opts` carrying `{ searched = boolean }` where the
-- caller knows whether a search has run.
function BBB:AHBuyRenderState(taskUid, opts)
    if type(taskUid) ~= "string" or taskUid == "" then return "idle" end
    for _, held in ipairs(self:AHBuyPending({ market = true })) do
        if held.taskUid == taskUid then return "unconfirmed" end
    end
    if type(opts) == "table" and opts.searched == true then return "active" end
    return "selected"
end

--- Whether a directly-armed Buy affordance is legal for this task right now.
--- False in state (d) by construction.
function BBB:AHBuyArmable(taskUid, opts)
    return self:AHBuyRenderState(taskUid, opts) ~= "unconfirmed"
end

-- The player's "I checked my bags and mail — try again" press: retires one
-- outstanding attempt and returns the task to state (c). The ONLY way out of
-- state (d) from the surface — the other way is ES-SHOP-18's invoice match,
-- which retires it without the player having to say anything. Takes the attempt's
-- own key and answers whether one was retired.
function BBB:AHBuyAcknowledgeUnconfirmed(attemptKey)
    if type(attemptKey) ~= "string" then return false end
    local rows = pendingTable(self)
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
-- THE LEGACY LANE'S ONLY REAL EVIDENCE. Section 9.5's table gives the legacy
-- generation one in-window positive signal and it is usually absent, so nearly
-- every guided purchase on TBC/MoP/Era closes at `unknown` — and the ledger
-- (an owner-goal item) would inherit systematic holes on three of the four live
-- flavors. The client's own answer is `GetInboxInvoiceInfo`, which matrix section
-- 6.2 rates the sturdiest operation in the whole matrix: present on every flavor
-- with an ancient, stable signature. It returns NO item id, so the match is
-- `(itemName, count, bid, invoiceType == "buyer")`, name to name, with the name
-- resolved at attempt time where it is warm by construction.
--
-- THE MONEY IS `bid`, THE AMOUNT PAID, NEVER `buyout`. Blizzard's own MailFrame.lua
-- shows `bid` under "Amount paid" on a buyer invoice on every branch (live, forever
-- and all three classic ones) and never shows `buyout` there. On the legacy house a
-- guided purchase buys at buyout, so the two cells agree and either would do; on WoW
-- Forever's modern house they do not: the owner's own invoices (2026-09-25) carry
-- `bid` 198 and `buyout` 2 for two Light Leather, `bid` 90 and `buyout` 3 for three
-- Coarse Thread — the `buyout` cell of a stackable's invoice is its COUNT — and only
-- the non-stackable Compact Shotgun had the two equal. Compared against `buyout`,
-- no guided purchase of a stackable ever matched its invoice, and the mail lane then
-- booked that invoice beside the purchase this lane had already booked: one
-- purchase, two rows.
--
-- WHY THIS FILE READS THE INBOX AND `Mail.lua` IS UNTOUCHED. `Mail.lua` stays the
-- sole producer of `sale_invoice_observed` (program C-04) and its issue #173 scope
-- refusal stays intact; nothing here writes a row of that kind. But `Core.lua`
-- wires `InitMail` only inside `CharacterCollectionAllowed()` /
-- `LocalGoldCaptureAllowed()`, so a player who granted `tasks` + `ledger` and
-- declined `characters` has no mail sweep running at all — and hanging the
-- confirmation off it would gate one consent lane on another's grant, which
-- invariant 7 (ADR 0022 D5) forbids outright. So the reader is here, on this
-- file's own event frame, and the two lanes it feeds are gated independently:
-- `action_result_observed` on `tasks`, `purchase_observed` on `ledger`.
--
-- A PRIVATE FRAME, NEVER AceEvent. AceEvent binds ONE callback per (addon, event),
-- so a registration through it — or through Collectors' `AddEventListener` fan-out
-- on its way past — would displace whatever other handler this addon holds for
-- `MAIL_INBOX_UPDATE` (the mail lane's capture). A private frame costs nobody else
-- theirs; `AHCancel.lua` builds its own for the same reason.
--
-- ONE OWNER PER BUYER INVOICE. The mail lane (`Mail.lua`) observes the same buyer
-- invoice and would book it as a buyer `sale_invoice_observed` beside this lane's
-- `purchase_observed`: two purchase rows for one auction. So it asks
-- `BBB:AHBuyClaimsInvoice` first, and exactly `true` means this lane has booked, or
-- now books, that invoice. What this lane owns is persisted (`claims`), because the
-- invoice sits in the mailbox until the player takes it and the question is asked
-- again on every inbox read — across a `/reload` too.
--
-- AND IT COSTS AN ORDINARY MAILBOX VISIT NOTHING. The walk runs only while
-- `db.global.shopping.pending` is non-empty — no outstanding attempt, no inbox
-- read — and stops the moment the last attempt is retired.

-- The tail a readable invoice answers with. Twelve, and a client answering
-- anything else has drifted: a drifted tuple reads SHIFTED money into a money row,
-- so it is refused rather than guessed at. `Probe.lua`'s `PROBES` row for it pins the
-- same number
-- against the same API.
local INVOICE_ARITY = 12

-- The separator the consumed mark joins its components with: ASCII RECORD
-- SEPARATOR, which no client string carries, so two different mails cannot join to
-- one key by concatenation.
local INVOICE_KEY_SEPARATOR = "\30"

local invoiceReads = 0
local invoiceMatches = 0
local invoiceFaults = 0
local invoiceApi = "unread"
local invoiceFrame = nil

-- ── The claims this lane owns (`db.global.shopping.claims`) ──────────────────
--
-- Two bounded arrays, both pruned by `AH_BUY_CLAIM_RETENTION` and capped at
-- `AH_BUY_PENDING_MAX`, oldest first:
--
--   consumed — the buyer invoices already turned into a booking, as `{ digest,
--              expiry, realmFaction, character, at }`. The digest is of the mail's own
--              `(sender, subject, itemName, count, bid)` — matrix section 6.4's rule,
--              never a `messageIndex`, because taking or deleting a mail renumbers
--              every later one — so no mail text reaches the account-wide saved file;
--              `expiry` is the mail's own expiry instant, and the character and market
--              are whose mailbox it was read in (`isConsumed` says why all three).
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

-- Could a mail expiring at `expiry` have been sent by `at`: the invoice of a purchase
-- booked at `at`, or the mail a mark with no expiry of its own was written at `at` for?
--
-- A BUYER INVOICE IS SENT WHEN THE PURCHASE IS MADE, so its expiry less the mail's
-- lifetime says when it was bought, however late it is read. A booked row is kept
-- for the whole retention, because its invoice may sit unread that long; matched on
-- its four cells alone it then took ANY later invoice with the same cells. That
-- happens whenever the mark answers for the row's own invoice instead of the row:
-- two identical purchases a minute apart are one mark (`isConsumed`), so the second
-- row is never taken, and it waited to claim the next identical purchase — one the
-- player made by hand days later, which then neither lane booked. A mark is dated
-- the same way: it was written when its mail was READ, so that mail was sent before.
--
-- AN UPPER BOUND ONLY, and a wide one: sent no later than the invoice match window
-- after `at`, plus the mark's tolerance. The window stands in for the delivery delay
-- and for a `daysLeft` whose resolution no client documents (spec 06, O5); a mail
-- that lives less than thirty days only reads as sent EARLIER, which the bound lets
-- through. What it refuses is a mail sent days after `at`. A missing reading on
-- either side does not tell the two apart, so it matches: the direction that books
-- a purchase once rather than twice.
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
-- have sent it? The booked row's side of the question only: a mark is written when its
-- mail is READ, so its mail may have been sent any time before, but a booked
-- purchase's invoice is sent when the purchase is made. Without this bound an older
-- identical invoice still in the mailbox (a hand purchase of the same stack, days
-- earlier) took the new purchase's booking, and the new purchase's own invoice then
-- matched nothing and was booked a second time by the mail lane. The same window
-- and tolerance as the upper bound, so a lifetime a little under thirty days still
-- matches the purchase's own mail.
local function sentAfterBooking(at, expiry)
    at = tonumber(at)
    if at == nil or expiry == nil then return true end
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local window = math.max(0,
        BBB.StoredBound(BBB.AH_BUY_INVOICE_MATCH_WINDOW, 48 * 60 * 60))
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    return expiry - lifetime >= at - window - tolerance
end

-- Was a mail expiring at `expiry` sent no earlier than an OUTSTANDING attempt made at
-- `at`, give or take the mark's tolerance? The attempt's side of the question, and a
-- tighter one than a booked row's (`sentAfterBooking`), because the two err in
-- opposite directions:
--
--   * a booked purchase is already on the ledger, so refusing its own invoice lets
--     the mail lane book it a second time — that bound keeps the whole window of
--     slack for a `daysLeft` whose resolution no client documents (spec 06, O5);
--   * an attempt is a purchase nobody has booked, so taking the wrong invoice books
--     units nobody bought against the task and gives that mail's own purchase a
--     second ledger row, while refusing the right one leaves the attempt in section
--     9.6's state (d) for the player to acknowledge, and the mail lane books the
--     invoice once. An unconfirmed attempt costs a press; a double credit costs a
--     wrong ledger.
--
-- An attempt's invoice is sent when the attempt is made: `at` is the instant just
-- before its money call, so its own mail reads as sent at or after it, within the
-- same tolerance a re-read of one mail's expiry drifts by. A mail that reads as sent
-- earlier than that is another purchase — the hand purchase of the same stack a day
-- before, still unread in the mailbox. A mail that lives less than thirty days, or a
-- `daysLeft` coarser than the tolerance, reads as sent earlier and is refused: the
-- direction above that costs a press. A missing reading matches, as everywhere here.
local function sentSinceAttempt(at, expiry)
    at = tonumber(at)
    if at == nil or expiry == nil then return true end
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    return expiry - lifetime >= at - tolerance
end

-- Is this mail one this lane already turned into a booking?
--
-- THE SAME MAIL, NOT THE SAME FIVE CELLS. The question is asked again on every inbox
-- read while the invoice sits unread, which is all the mark is for. Keyed on the five
-- cells alone it answered "ours" for 31 days to every later invoice that shared them
-- — a second stack of the same item bought by hand at the same price, on this
-- character or any alt — and that purchase was booked by neither lane. So a mark
-- matches a mail only when:
--   * the digest of the five cells agrees;
--   * the expiry agrees within `AH_BUY_INVOICE_EXPIRY_TOLERANCE`, which is how a
--     separate purchase differs (its mail was sent at another time), while a re-read
--     of the same mail drifts by no more than the coarse `daysLeft` allows — Mail.lua
--     adopts one 300-second bucket either side for the same drift;
--   * it was read in this character's mailbox, at this market.
-- A field either side cannot state (a caller that read no expiry, a realm key the
-- client would not give) does not tell the two apart, so it matches: what every mark
-- meant before, and the direction that books a purchase once rather than twice.
--
-- A MARK THAT STATES NO EXPIRY IS DATED BY WHEN IT WAS WRITTEN. Every mark 0.35.1
-- wrote is `{ digest, at }` alone, so matched as a wildcard it went on swallowing a
-- later hand purchase with the same five cells, on any character, for the whole
-- retention after the upgrade. Its mail was already in the mailbox at `at`, so a mail
-- sent more than the invoice match window after that (`sentForBooking`) is another
-- purchase — every one made two days after the upgrade at the latest. Dated rather
-- than dropped early: its own mail may still sit unread, and a mark forgotten while
-- it does is a purchase the mail lane books a second time.
--
-- THE TRADE THAT REMAINS: two identical purchases whose invoices expire within the
-- tolerance of each other are one mark, so the second stays with whoever holds its
-- attempt (state (d) for a guided one) rather than being credited twice. Where both
-- were booked in their own windows, the second booked row outlives its invoice, and
-- `sentForBooking` keeps it from claiming a purchase made days later.
local function isConsumed(self, mail)
    local consumed = claimTables(self)
    if not consumed then return false end
    local tolerance = math.max(0, BBB.StoredBound(BBB.AH_BUY_INVOICE_EXPIRY_TOLERANCE, 600))
    for _, row in ipairs(consumed) do
        if type(row) == "table" and row.digest == mail.digest
            and (row.realmFaction == nil or mail.realmKey == nil
                or row.realmFaction == mail.realmKey)
            and (row.character == nil or mail.character == nil
                or row.character == mail.character) then
            local held = tonumber(row.expiry)
            if held == nil then
                if sentForBooking(row.at, mail.expiry) then return true end
            elseif mail.expiry == nil or math.abs(held - mail.expiry) <= tolerance then
                return true
            end
        end
    end
    return false
end

local function markConsumed(self, mail, now)
    local consumed = claimTables(self)
    if not consumed then return end
    consumed[#consumed + 1] = {
        digest = mail.digest,
        expiry = mail.expiry,
        realmFaction = mail.realmKey,
        character = mail.character,
        at = now,
    }
    pruneClaims(consumed, now)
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

-- The oldest booked purchase this invoice belongs to, taken off the list — or false.
-- Scoped like the pending match: an alt's mailbox, or the other faction's market,
-- never answers for this one; and dated by the mail's own expiry (`sentForBooking`).
local function takeBooked(self, itemName, count, paid, now, realmKey, character, expiry)
    local _, booked = claimTables(self)
    if not booked then return false end
    pruneClaims(booked, now)
    -- Of the rows this mail could be the invoice of, the one bought nearest to when the
    -- mail was sent: two identical purchases a day apart each keep their own invoice.
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local sent = expiry and (expiry - lifetime) or nil
    local best, bestGap
    for index, held in ipairs(booked) do
        if held.itemName == itemName
            and tonumber(held.count) == count
            and tonumber(held.buyoutCopper) == paid
            and pendingIsHere(held, realmKey, character)
            and sentForBooking(held.at, expiry)
            and sentAfterBooking(held.at, expiry)
        then
            local at = tonumber(held.at)
            local gap = (sent and at) and math.abs(sent - at) or math.huge
            if best == nil or gap < bestGap then best, bestGap = index, gap end
        end
    end
    if best == nil then return false end
    table.remove(booked, best)
    return true
end

-- One mail's identity, or nil where a component is missing. A key that dropped a
-- component would collide with every other mail missing the same one.
--
-- THE CONSERVATIVE END OF ONE TRADE, stated because the cost is real. Two mails
-- identical in all five components — two stacks of the same item won at the same
-- price from the same seller, whose subjects the client composes identically —
-- share one key, and the mark (`isConsumed`) tells them apart only by their expiry.
-- Two sent within its tolerance of each other are one mark, so the second confirms
-- nothing and its attempt rests in section 9.6's state (d) until the player presses
-- "I checked". Distinguishing them would need an occurrence ordinal within the walk
-- (which is what `Mail.lua`'s own observation key carries), and an ordinal shifts
-- the moment the first of the pair is collected — which is the direction that
-- credits a purchase TWICE. An unconfirmed attempt costs a press; a double credit
-- costs a wrong ledger.
--
-- THE MONEY COMPONENT IS `bid`, the cell the match compares. On the legacy house a
-- claimed invoice's `bid` equals its `buyout` (guided buying buys at buyout), so every
-- mark a previous version saved there digests to the same key it did. On the modern
-- house a stackable's `buyout` cell is its COUNT, so a key built on it made every
-- purchase of the same stack size the same mail, and one claimed purchase answered
-- "ours" for each later one of that size for the whole retention window.
local function invoiceKey(sender, subject, itemName, count, paid)
    if type(sender) ~= "string" or sender == "" then return nil end
    if type(subject) ~= "string" or subject == "" then return nil end
    if type(itemName) ~= "string" or itemName == "" then return nil end
    local S = INVOICE_KEY_SEPARATOR
    return sender .. S .. subject .. S .. itemName .. S
        .. tostring(count) .. S .. tostring(paid)
end

-- pcall's results WITH the arity. `select("#", ...)` is the only way to tell a
-- twelve-return client from an eleven-return one whose twelfth cell is nil, and it
-- has to be taken AT the call — a table built from the results has already lost it.
local function countedCall(...)
    return select("#", ...), ...
end

-- Read one inbox slot's invoice, arity-gated.
--
-- The five client shapes are kept apart because they are five different facts: an
-- absent global, a non-callable one, a raising one, a tail that is not twelve, and
-- a mail carrying no invoice at all — which is the ordinary state of most of a
-- mailbox and is DATA, never a fault. Only `itemName`, `count`, `bid` (the amount
-- paid; the section header says why never `buyout`) and `invoiceType` are
-- destructured; `playerName` is the counterparty and this lane neither stores nor
-- hashes it, and the money-delay cells say nothing a match uses.
local function readInvoice(index)
    local getter = _G.GetInboxInvoiceInfo
    if getter == nil then invoiceApi = "absent" return nil end
    if type(getter) ~= "function" then invoiceApi = "not_callable" return nil end
    local n, ok, invoiceType, itemName, _, bid, _, _, _, _, _, _, count =
        countedCall(BBB.ClientCallAll(getter, index))
    if not ok then invoiceApi = "raised" return nil end
    invoiceApi = "present"
    local arity = n - 1
    if arity < 1 or invoiceType == nil then return nil end
    if arity ~= INVOICE_ARITY then return nil end
    return invoiceType, itemName, count, bid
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

-- The outstanding attempt this invoice belongs to, or nil.
--
-- Of the attempts this mail could be the invoice of, the one made nearest to when
-- the mail was sent, the oldest on a tie: the first attempt a player made is the
-- first invoice the auction house sends. DATED BY THE ATTEMPT, because an attempt's
-- invoice is sent when the attempt was made: an older identical invoice still in the
-- mailbox (a hand purchase of the same stack the day before) is not this attempt's,
-- and taking it booked units nobody bought against the task and gave that hand
-- purchase a second ledger row beside the mail lane's. Sent no later than the window
-- after the attempt (`sentForBooking`) and no earlier than the attempt itself, less
-- the mark's tolerance (`sentSinceAttempt` says why that side is tighter than a
-- booked row's). Inside that tolerance the send time cannot tell two mails apart, so
-- THE LEDGER DOES: a mail it already holds as a purchase is refused whatever its date
-- (`ledgerHoldsMail`). Rows past the window are dropped on the way past — section
-- 9.8's "swept by age" — and a row with no `itemName` never matches at all: where
-- the name was unavailable at attempt time the honest outcome is an unmatched
-- attempt (section 9.6 state (d)), never a credit taken on a weaker key.
local function matchPending(self, itemName, count, paid, now, realmKey, character, expiry)
    local rows = pendingTable(self)
    if type(rows) ~= "table" then return nil, nil end
    -- FAIL CLOSED ON AN UNKNOWN CLOCK. A match with no clock could not tell a
    -- purchase made ten minutes ago from one made last month, and both lanes would
    -- refuse the evidence anyway (`WorkflowReceipts` mints no row without a clock
    -- and the ledger gate answers `no_server_clock`) — so consuming the attempt
    -- would retire it in exchange for nothing at all.
    if not now then return nil, nil end
    local window = math.max(0, tonumber(BBB.AH_BUY_INVOICE_MATCH_WINDOW) or 48 * 60 * 60)
    for index = #rows, 1, -1 do
        local held = rows[index]
        local at = type(held) == "table" and tonumber(held.at) or nil
        if type(held) ~= "table" or (at and (now - at) > window) then
            table.remove(rows, index)
        end
    end
    local lifetime = BBB.StoredBound(BBB.AH_BUY_INVOICE_LIFETIME, 30 * 24 * 60 * 60)
    local sent = expiry and (expiry - lifetime) or nil
    local best, bestGap
    for index = 1, #rows do
        local held = rows[index]
        if held.itemName == itemName
            and tonumber(held.count) == count
            and tonumber(held.buyoutCopper) == paid
            -- The same scope state (d) reads (`pendingIsHere`): an alt's mailbox,
            -- or the other faction's market, never confirms this attempt.
            and pendingIsHere(held, realmKey, character)
            and sentForBooking(held.at, expiry)
            and sentSinceAttempt(held.at, expiry)
        then
            local at = tonumber(held.at)
            local gap = (sent and at) and math.abs(sent - at) or math.huge
            if best == nil or gap < bestGap then best, bestGap = index, gap end
        end
    end
    if best == nil then return nil, nil end
    -- Asked only once a row matched, so an inbox of mails no attempt could own costs
    -- the ledger's store nothing.
    if ledgerHoldsMail(self, itemName, count, paid, expiry) then return nil, nil end
    return rows[best], best
end

-- Tell both lanes, then retire the attempt.
--
-- The two emissions are INDEPENDENT (ruling D-B.2): a player who granted one and
-- declined the other gets exactly the one they granted, and neither refusal
-- silences the other. `basis` is `client_event` because an invoice is the client
-- stating that this purchase happened — not the unverified confirm-time claim the
-- other admissible basis is for. The row carries the ATTEMPT's item id, since the
-- invoice returns none.
local function confirmFromInvoice(self, held, index, count, paid)
    local rows = pendingTable(self)
    if type(rows) == "table" and rows[index] == held then table.remove(rows, index) end

    -- A LOCAL attempt credits the player's own line and writes no task-lane receipt;
    -- the ledger row below is written for both lanes.
    if held.lane == "local" then
        if callable(self.ShoppingLocalRecordBought) then
            pcall(self.ShoppingLocalRecordBought, self, held.taskUid, count)
        end
    else
        -- BOOKED AGAINST THE TASK, exactly as an in-window confirmation is. The
        -- invoice is this purchase's only confirmation on the legacy house, and one
        -- that reached the receipt and the ledger but not the task's own count left
        -- the remainder where it was: after the next /reload (which clears the
        -- surface's unknown latch) the same units were offered, and bought, again.
        -- The count is the quantity the INVOICE states, which is the only quantity
        -- anything outside this addon has confirmed. Never a bag delta: mail
        -- delivery, stack merging and concurrent loot all move bags, and the spec
        -- prohibits inferring a quantity from them in those words.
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
        })
    end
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
-- Anything else is not ours. Answers exactly true or false. `daysLeft` is the mail
-- header's own, which dates the mail (`isConsumed` says why that matters).
local function claimInvoice(self, invoiceType, sender, subject, itemName, count, paid,
                            daysLeft)
    if invoiceType ~= "buyer" then return false end
    count, paid = tonumber(count), tonumber(paid)
    if not count or not paid then return false end
    local key = invoiceKey(sender, subject, itemName, count, paid)
    if not key then return false end

    local okRealm, realmKey = guarded(self.GetRealmKey, self)
    realmKey = (okRealm and type(realmKey) == "string") and realmKey or nil
    local who = BBB:GetPlayerName()
    who = type(who) == "string" and who or nil
    local okNow, now = guarded(self.ServerNow, self)
    now = (okNow and type(now) == "number" and now > 0) and math.floor(now) or nil

    -- The mail as the mark knows it: what it says, when it expires, and whose
    -- mailbox it is in.
    local mail = { digest = digestOf(key), expiry = invoiceExpiry(now, daysLeft),
        realmKey = realmKey, character = who }
    if isConsumed(self, mail) then return true end

    if takeBooked(self, itemName, count, paid, now, realmKey, who, mail.expiry) then
        markConsumed(self, mail, now)
        return true
    end
    local held, index = matchPending(self, itemName, count, paid, now, realmKey, who,
        mail.expiry)
    if held then
        markConsumed(self, mail, now)
        invoiceMatches = invoiceMatches + 1
        confirmFromInvoice(self, held, index, count, paid)
        return true
    end
    return false
end

--- Whether the guided-buying lane owns this BUYER invoice — booked it already, or
--- books it now — so the mail lane books nothing for it. `invoice` is the mail
--- lane's own reading: `{ invoiceType, itemName, count, bid, sender, subject,
--- daysLeft }`, where `bid` is the invoice's amount paid and `daysLeft` the header's
--- (it dates the mail, so a later identical purchase is not taken for this one).
--- Answers exactly `true` or `false`, and never raises into the caller's walk.
function BBB:AHBuyClaimsInvoice(invoice)
    if type(invoice) ~= "table" then return false end
    local ok, claimed = pcall(claimInvoice, self, invoice.invoiceType, invoice.sender,
        invoice.subject, invoice.itemName, invoice.count, invoice.bid, invoice.daysLeft)
    return ok and claimed == true
end

-- The bounded walk, run once per vouched inbox update.
local function sweepInvoices(self)
    local rows = pendingTable(self)
    -- THE ARM. No outstanding attempt, no inbox read — the purpose limitation
    -- section 9.5a states, and the reason an ordinary mailbox visit costs a player
    -- who never uses guided buying exactly nothing.
    if type(rows) ~= "table" or #rows == 0 then return end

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
                daysLeft)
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
--- `BBB:AHBuyInvoiceState`, rather than raising inside `Core.lua`'s ladder.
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

--- What the deferred confirmation has done this session, for `/bbb verify`, the
--- surface and the harness. Counts and one word about the reader — no money
--- figure, and nothing that could identify a counterparty.
function BBB:AHBuyInvoiceState()
    local consumed, booked = claimTables(self)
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

--- A read-only view of the lane, for `/bbb verify`, the surface and the harness.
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
