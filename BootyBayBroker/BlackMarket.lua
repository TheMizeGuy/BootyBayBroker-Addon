-- BlackMarket.lua — captures Black Market Auction House listings, only while the NPC UI
-- is open: BLACK_MARKET_OPEN -> C_BlackMarket.RequestItems(), then
-- BLACK_MARKET_ITEM_UPDATE -> GetNumItems()/GetItemInfoByIndex(i). Listed in the
-- _Mainline and _Mists TOCs only (TBC and Era carry the API but no BMAH NPC), and a no-op
-- without C_BlackMarket. Each listing is the positional 11-tuple
-- {marketId,itemId,quantity,minBid,minIncrement,currBid,numBids,timeLeft,quality,name,hot}.

local _, BBB = ...

BBB.BMAH_MAX_LISTINGS = BBB.BMAH_MAX_LISTINGS or 50

-- How stale a stocked snapshot must be before an empty read may replace it (see
-- OnBlackMarketItemUpdate); an hour is far below the daily rotation.
BBB.BMAH_EMPTY_SUPPRESS_SECONDS = BBB.BMAH_EMPTY_SUPPRESS_SECONDS or 3600

-- Minimum server-time separation between the first and the confirming empty read of a
-- streak: one quick visit yields two empty reads about a second apart (before
-- RequestItems answers, and at the close). Once a streak is older than this, a later
-- visit's pre-answer read still corroborates it; nothing tells the two apart, and the
-- cost is one snapshot until the next stocked read.
BBB.BMAH_EMPTY_MIN_SEPARATION = BBB.BMAH_EMPTY_MIN_SEPARATION or 10

-- A Copper cell (a non-negative safe integer): anything else, NaN and the infinities
-- included, degrades to 0, since a non-finite value serializes into SavedVariables
-- unreadably.
local function bmahCopper(value)
    local c = tonumber(value)
    if not c or c ~= c or c < 0 or c >= math.huge then return 0 end
    if c >= 2 ^ 53 or c ~= math.floor(c) then return 0 end
    return c
end

-- The wire's ceiling for the COUNT cells (Postgres int4), spelled the way
-- Inventory.lua spells its own. Money is a separate, wider shape — see bmahCopper.
local BMAH_INT4_MAX = 2 ^ 31 - 1

-- GetItemInfoByIndex / GetHotItem 17-tuple order (verified per-flavor):
-- name,texture,quantity,itemType,usable,level,levelType,sellerName,minBid,
-- minIncrement,currBid,youHaveHighBid,numBids,timeLeft,link,marketID,quality
local function bmahRow(hot, name, _texture, quantity, _itemType, _usable, _level,
                       _levelType, _sellerName, minBid, minIncrement, currBid,
                       _youHaveHighBid, numBids, timeLeft, link, marketID, quality)
    marketID = tonumber(marketID)
    -- Reject NaN too: it passes `<= 0` and would raise as a table index below.
    if not marketID or marketID ~= marketID or marketID <= 0 then return nil end
    if type(name) ~= "string" then return nil end -- nil name = no auction at this index
    local itemId = type(link) == "string" and tonumber(link:match("item:(%d+)"))
    if not itemId or itemId <= 0 then return nil end
    -- Drop a missing or non-positive quantity (the server needs >= 1, and one bad row
    -- fails the snapshot), in accept form so NaN and the infinities are rejected too,
    -- within the wire's INT4 range.
    local qty = tonumber(quantity)
    if not qty or qty ~= qty or qty <= 0 or qty > BMAH_INT4_MAX
        or qty ~= math.floor(qty) then
        return nil
    end
    -- timeLeft is a band (wire 0..4; 0 is a recently completed auction). A value outside
    -- it, or not a number, means the tuple decoded into the wrong cells: reject the row
    -- rather than fabricate a band, and let the decode-mismatch report speak.
    local band = tonumber(timeLeft)
    if not band or band < 0 or band > 4 or band ~= math.floor(band) then return nil end
    -- Quality (0..8) is descriptive, so degrade the field rather than lose the listing.
    local q = tonumber(quality) or 0
    if q < 0 or q > 8 or q ~= math.floor(q) then q = 0 end
    return {
        marketID,
        itemId,
        qty,
        bmahCopper(minBid),
        bmahCopper(minIncrement),
        bmahCopper(currBid),
        bmahCopper(numBids),
        band,
        q,
        name,
        hot and true or false,
    }
end

-- Older builds keyed db.global.bmah by the display realm ("US/Area 52"), so an upgraded
-- install holds a key no new capture writes, invisible to the empty-read guard. Migrate
-- at the point of use, for the realm we stand on only (normalizing another realm's name
-- needs its client); other legacy keys age out through PruneBmahKeys.
local function migrateLegacyRealmKey(self, bmah, region, key)
    local legacyKey = region .. "/" .. self:GetRealmDisplayName()
    -- When the two names match, the legacy key is the current one.
    if legacyKey == key then return end
    local legacy = bmah[legacyKey]
    if type(legacy) ~= "table" then return end
    -- Both present: keep the more recent observation. NormalizeStamp sorts an undatable
    -- record oldest (an infinity would always win, a NaN always lose and still be
    -- deleted); oldest still beats absent (-1).
    local legacyAt = BBB.NormalizeStamp(legacy, "scannedAt")
    local current = bmah[key]
    local currentAt = type(current) == "table"
        and BBB.NormalizeStamp(current, "scannedAt") or -1
    if legacyAt > currentAt then bmah[key] = legacy end
    bmah[legacyKey] = nil
end

-- Feed the item-name index from this update's listings (consent-free, local only), so a
-- Black Market item, often obtainable nowhere else, resolves to a name on the desktop. By
-- id only: a listing's name is the auction's display name (a caged pet's species), and a
-- supplied name is authoritative in RecordItemName. An id that resolves nothing records
-- nothing and is asked again on the next update. Once per unique id.
local function recordListingNames(self, listings)
    -- Callability, not presence: a truthy non-function would raise and cost the snapshot.
    if type(self.RecordItemName) ~= "function" then return end
    local seen = {}
    for _, row in ipairs(listings) do
        local itemId = row[2]
        if itemId and not seen[itemId] then
            seen[itemId] = true
            self:RecordItemName(itemId)
        end
    end
end

function BBB:InitBlackMarket()
    if not self:BmahCollectionAllowed() then return end
    if not _G.C_BlackMarket then return end -- feature absent on this client
    -- Capture handler first, the frame's event last and pcall'd: RegisterEvent raises on
    -- an event the client does not publish, and BLACK_MARKET_OPEN is the plausible
    -- retirement (the frame's own OnShow still calls RequestItems).
    self:RegisterEvent("BLACK_MARKET_ITEM_UPDATE", "OnBlackMarketItemUpdate")
    pcall(self.RegisterEvent, self, "BLACK_MARKET_OPEN", "OnBlackMarketOpen")
end

-- The namespace's type, not its truthiness: a non-table value another addon left there
-- would raise inside the swallowing safecall.
local function blackMarketApi()
    local C = _G.C_BlackMarket
    if type(C) ~= "table" then return nil end
    return C
end

function BBB:OnBlackMarketOpen()
    if not self:BmahCollectionAllowed() then return end
    local C = blackMarketApi()
    if C == nil then return end
    if type(C.RequestItems) == "function" then
        C.RequestItems()
    end
end

function BBB:OnBlackMarketItemUpdate()
    local region = self:GetUploadRegionKey()
    if not region or not self:BmahCollectionAllowed(region) then return end
    local C = blackMarketApi()
    if C == nil then return end
    -- Through ClientCall (a truthy non-function member would raise); an unreadable or
    -- non-finite count reads as zero listings.
    local num = tonumber(BBB.ClientCall(C.GetNumItems)) or 0
    if num ~= num or num < 0 or num >= math.huge then num = 0 end
    num = math.floor(num)
    -- The cap through StoredBound: AppData.lua loads after this file and can leave a
    -- non-numeric value.
    local cap = BBB.StoredBound(BBB.BMAH_MAX_LISTINGS, 50)
    local seen = {}
    local listings = {}
    -- Bound the walk itself (cap * 4): the cap break never advances while rows fail to
    -- decode, and the event re-fires on every bid. A missing GetItemInfoByIndex walks no
    -- rows, into the decode-mismatch report; a raising getter costs its row only.
    local byIndex = C.GetItemInfoByIndex
    local walk = type(byIndex) == "function" and math.min(num, cap * 4) or 0
    local function answered(ok, ...)
        if not ok then return nil end
        return ...
    end
    for i = 1, walk do
        if #listings >= cap then break end
        local row = bmahRow(false, answered(BBB.ClientCallAll(byIndex, i)))
        if row then
            listings[#listings + 1] = row
            seen[row[1]] = #listings -- marketID -> index, so the hot row can merge
        end
    end
    -- Listings reported but none decoded is a tuple-shape failure, not an empty market:
    -- storing it would upload a false empty forever. Refuse, and say so once.
    if num > 0 and #listings == 0 then
        if not self._bmahDecodeWarned then
            self._bmahDecodeWarned = true
            -- Through the locale table: the player's only account of this failure.
            self:Print(BBB.FormatLabel("CMD_BMAH_DECODE_FAILED",
                "The Black Market reported %d listings but none"
                .. " could be read. Nothing was stored.", num))
        end
        return
    end
    -- The hot item comes from a separate getter and is normally one of the indexed rows:
    -- merge its flag into that row rather than dropping the duplicate. Only when the
    -- indexed read found listings: an empty market has no hot auction, and a lone hot row
    -- would store a one-listing snapshot over a full one.
    if num > 0 and type(C.GetHotItem) == "function" then
        local hot = bmahRow(true, answered(BBB.ClientCallAll(C.GetHotItem)))
        if hot then
            local at = seen[hot[1]]
            if at then
                listings[at][11] = true
            elseif #listings < cap then
                listings[#listings + 1] = hot
                seen[hot[1]] = #listings
            end
        end
    end

    -- Names before the identity bails (a name is public item data, not a market
    -- envelope) and after the hot merge.
    recordListingNames(self, listings)

    -- Fail closed on realm identity: an unresolved realm would key and upload under a
    -- realm the ingest service cannot map.
    local normalizedRealm = self:GetUploadRealmName()
    if not normalizedRealm then return end
    -- No envelope without an honest timestamp: the desktop skips a whole record with a
    -- non-positive scannedAt.
    local scannedAt = self:ServerNow()
    if not scannedAt then return end
    -- GlobalTable, not `or {}`: a truthy non-table scalar on disk would make the write raise.
    local bmah = self:GlobalTable("bmah")
    if not bmah then return end
    -- Keyed by the normalized realm (the display name can key one realm two ways); the
    -- `realm` field stays the display name the desktop uploads.
    local key = region .. "/" .. normalizedRealm
    -- Before anything reads bmah[key] (see migrateLegacyRealmKey).
    migrateLegacyRealmKey(self, bmah, region, key)
    -- An empty read is either the market not readable yet (before RequestItems answers,
    -- or at the close) or a really emptied market (BLACK_MARKET_NO_ITEMS). A first-ever
    -- empty is recorded. Over a stocked snapshot an empty needs both corroboration (two
    -- consecutive empty reads at least BMAH_EMPTY_MIN_SEPARATION apart) and staleness (the
    -- stocked reading older than BMAH_EMPTY_SUPPRESS_SECONDS). The streak is per market
    -- key and session-local; not keyed on BLACK_MARKET_OPEN, unverified on Retail.
    local streaks = self._bmahEmptyStreak
    if type(streaks) ~= "table" then
        streaks = {}
        self._bmahEmptyStreak = streaks
    end
    if #listings == 0 then
        -- {n = consecutive empty reads, firstAt = server time of the first of them}.
        local streak = streaks[key]
        if type(streak) ~= "table" then
            streak = { n = 0, firstAt = scannedAt }
            streaks[key] = streak
        end
        streak.n = streak.n + 1
        local prior = bmah[key]
        if type(prior) == "table" and type(prior.listings) == "table"
            and #prior.listings > 0 then
            local window = BBB.StoredBound(BBB.BMAH_EMPTY_SUPPRESS_SECONDS, 3600)
            local separation = BBB.StoredBound(BBB.BMAH_EMPTY_MIN_SEPARATION, 10)
            -- A clock that moved backwards suppresses (the safe direction). The prior's
            -- stamp goes through NormalizeStamp, so a corrupt one cannot freeze it forever.
            if streak.n < 2
                or (scannedAt - streak.firstAt) < separation
                or (scannedAt - BBB.NormalizeStamp(prior, "scannedAt")) < window then
                return
            end
        end
    else
        streaks[key] = nil
    end
    -- Identity through `self`; the addon statics (version, schema) on BBB.
    local realm = self:GetRealmDisplayName()
    -- What the client advertised, so a partial read differs from a smaller market;
    -- omitted, never fabricated, when the count is not a whole non-negative number.
    local advertised = (num == num and num >= 0 and num < math.huge
        and num == math.floor(num)) and num or nil
    bmah[key] = {
        region = region,
        realm = realm,
        gameVersion = self:GetGameVersion(), -- pool slug: 'retail' | 'mists'
        -- Which addon build produced this snapshot; helpers read keys by name.
        addonVersion = BBB.version,
        -- On-disk shape version: the 11-cell tuples are read with an exact-length parser.
        svSchema = BBB.SV_SCHEMA,
        collectionGeneration = self:CollectionGeneration(),
        scannedAt = scannedAt,
        listings = listings,
        -- Local-only, like the owned-auction record's `unattributable`: BmahReport is
        -- strict, and the desktop reads envelope keys by name.
        listingsTotal = advertised,
        -- Counted after the hot merge; true at exactly the cap, over-declaring on purpose.
        truncated = (#listings >= cap)
            or (advertised ~= nil and #listings < advertised),
    }
    -- The key set needs its own eviction; listings are capped per key.
    self:PruneBmahKeys(key)
    -- One line per market key per session, after the write: the event re-fires on every
    -- bid, so per-event printing would nag. The budget records what was announced, so a
    -- provisional "0 listings" line is upgraded once by the stocked capture behind it.
    local announced = self._bmahCaptureAnnounced
    if type(announced) ~= "table" then
        announced = {}
        self._bmahCaptureAnnounced = announced
    end
    local n = #listings
    local level = n > 0 and "stocked" or "empty"
    local already = announced[key]
    if not already or (already == "empty" and level == "stocked") then
        announced[key] = level
        local phrase = n == 1
            and BBB.FormatLabel("CMD_BMAH_LISTINGS_ONE", "%d listing", n)
            or BBB.FormatLabel("CMD_BMAH_LISTINGS_MANY", "%d listings", n)
        -- The sync tail, feature-detected (SavedVariables reach disk only on /reload,
        -- logout and quit).
        local hint = (self.SyncHintText and self:SyncHintText()) or ""
        -- Trimmed after formatting, so an absent hint leaves no trailing space and a
        -- translation keeps its "%s" placement.
        local text = BBB.FormatLabel("CMD_BMAH_CAPTURED",
            "Black Market: %s recorded for %s. %s", phrase, key, hint)
        self:Print((text:gsub("%s+$", "")))
    end
end
