-- Records the Black Market's listings while its window is open. Retail and MoP Classic only: TBC
-- and Era have the API but no Black Market NPC.

local _, BBB = ...

BBB.BMAH_MAX_LISTINGS = BBB.BMAH_MAX_LISTINGS or 50

-- An empty read replaces a stocked snapshot only once that snapshot is this old.
BBB.BMAH_EMPTY_SUPPRESS_SECONDS = BBB.BMAH_EMPTY_SUPPRESS_SECONDS or 3600

-- Seconds of server time between the first empty read and the one that confirms it. One visit alone
-- gives two about a second apart: before the listings arrive, and at the close.
BBB.BMAH_EMPTY_MIN_SEPARATION = BBB.BMAH_EMPTY_MIN_SEPARATION or 10

-- Anything but a whole number of copper becomes 0: SavedVariables cannot hold NaN or an infinity
-- readably.
local function bmahCopper(value)
    local c = tonumber(value)
    if not c or c ~= c or c < 0 or c >= math.huge then return 0 end
    if c >= 2 ^ 53 or c ~= math.floor(c) then return 0 end
    return c
end

-- The server stores counts as 32-bit integers.
local BMAH_INT4_MAX = 2 ^ 31 - 1

-- After `hot`, the order in which `GetItemInfoByIndex` and `GetHotItem` return their values.
local function bmahRow(hot, name, _texture, quantity, _itemType, _usable, _level,
                       _levelType, _sellerName, minBid, minIncrement, currBid,
                       _youHaveHighBid, numBids, timeLeft, link, marketID, quality)
    marketID = tonumber(marketID)
    -- Reject NaN too: it passes `<= 0` and would raise as a table index below.
    if not marketID or marketID ~= marketID or marketID <= 0 then return nil end
    if type(name) ~= "string" then return nil end -- nil name = no auction at this index
    local itemId = type(link) == "string" and tonumber(link:match("item:(%d+)"))
    if not itemId or itemId <= 0 then return nil end
    -- One bad quantity makes the server refuse the whole snapshot.
    local qty = tonumber(quantity)
    if not qty or qty ~= qty or qty <= 0 or qty > BMAH_INT4_MAX
        or qty ~= math.floor(qty) then
        return nil
    end
    -- A band from 0 to 4, where 0 is an auction that just ended. Anything else means the values
    -- were read into the wrong cells, so the row goes.
    local band = tonumber(timeLeft)
    if not band or band < 0 or band > 4 or band ~= math.floor(band) then return nil end
    -- Quality only describes the item, so a bad value does not cost the listing.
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

-- Older versions keyed by the realm's display name ("US/Area 52"), which no capture writes now.
-- Only the current realm's old key can be moved; the rest age out in `PruneBmahKeys`.
local function migrateLegacyRealmKey(self, bmah, region, key)
    local legacyKey = region .. "/" .. self:GetRealmDisplayName()
    if legacyKey == key then return end
    local legacy = bmah[legacyKey]
    if type(legacy) ~= "table" then return end
    -- A record with a corrupt time counts as the oldest, which still beats having none.
    local legacyAt = BBB.NormalizeStamp(legacy, "scannedAt")
    local current = bmah[key]
    local currentAt = type(current) == "table"
        and BBB.NormalizeStamp(current, "scannedAt") or -1
    if legacyAt > currentAt then bmah[key] = legacy end
    bmah[legacyKey] = nil
end

-- Lets the desktop app name items that may be seen nowhere else. By id only: a listing's own name
-- can be a caged pet's species, and `RecordItemName` would trust it.
local function recordListingNames(self, listings)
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
    -- `RegisterEvent` raises on an event the client does not have, so the one that could go missing
    -- comes last. The Black Market window also calls `RequestItems` itself when it opens.
    self:RegisterEvent("BLACK_MARKET_ITEM_UPDATE", "OnBlackMarketItemUpdate")
    pcall(self.RegisterEvent, self, "BLACK_MARKET_OPEN", "OnBlackMarketOpen")
end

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
    local num = tonumber(BBB.ClientCall(C.GetNumItems)) or 0
    if num ~= num or num < 0 or num >= math.huge then num = 0 end
    num = math.floor(num)
    -- `AppData.lua` loads after this file and can leave a cap that is not a number.
    local cap = BBB.StoredBound(BBB.BMAH_MAX_LISTINGS, 50)
    local seen = {}
    local listings = {}
    -- Rows that do not decode never count toward the cap, and the event fires on every bid, so the
    -- walk has a bound of its own.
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
    -- The client reported listings and none could be read. Stored, that would upload as an empty
    -- market.
    if num > 0 and #listings == 0 then
        if not self._bmahDecodeWarned then
            self._bmahDecodeWarned = true
            self:Print(BBB.FormatLabel("CMD_BMAH_DECODE_FAILED",
                "The Black Market's %d listings could not be read, so nothing was stored.", num))
        end
        return
    end
    -- The hot item is normally one of the rows above, so its flag goes on that row. With no rows it
    -- is not asked for: a lone hot row would replace a full snapshot.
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

    -- Before the returns below: a name is worth keeping even when the realm or the time is unknown.
    recordListingNames(self, listings)

    -- The server cannot place a snapshot whose realm is unknown.
    local normalizedRealm = self:GetUploadRealmName()
    if not normalizedRealm then return end
    -- The desktop app skips a record with no valid time.
    local scannedAt = self:ServerNow()
    if not scannedAt then return end
    local bmah = self:GlobalTable("bmah")
    if not bmah then return end
    -- The display name can spell one realm two ways, so the key uses the normalized name. The
    -- `realm` field keeps the display name, which the desktop app uploads.
    local key = region .. "/" .. normalizedRealm
    -- Must run before anything reads `bmah[key]`.
    migrateLegacyRealmKey(self, bmah, region, key)
    -- An empty read can mean the listings have not arrived, the window is closing, or the market is
    -- empty. So it replaces a stocked snapshot only when two such reads in a row are far enough
    -- apart and the snapshot is old. The streak does not lean on `BLACK_MARKET_OPEN`, which is
    -- unverified on Retail.
    local streaks = self._bmahEmptyStreak
    if type(streaks) ~= "table" then
        streaks = {}
        self._bmahEmptyStreak = streaks
    end
    if #listings == 0 then
        -- `n` empty reads in a row, the first at server time `firstAt`.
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
            -- A clock that moved backwards keeps the stocked snapshot too. A corrupt stored time
            -- counts as the oldest, so it cannot keep the snapshot forever.
            if streak.n < 2
                or (scannedAt - streak.firstAt) < separation
                or (scannedAt - BBB.NormalizeStamp(prior, "scannedAt")) < window then
                return
            end
        end
    else
        streaks[key] = nil
    end
    local realm = self:GetRealmDisplayName()
    -- How many listings the client reported, so a partial read can be told from a smaller market.
    local advertised = (num == num and num >= 0 and num < math.huge
        and num == math.floor(num)) and num or nil
    bmah[key] = {
        region = region,
        realm = realm,
        gameVersion = self:GetGameVersion(), -- pool slug: 'retail' | 'mists'
        addonVersion = BBB.version,
        -- Names the shape of the rows, which the desktop app reads by position and exact length.
        svSchema = BBB.SV_SCHEMA,
        collectionGeneration = self:CollectionGeneration(),
        scannedAt = scannedAt,
        listings = listings,
        -- Stays on this computer: the upload's format refuses fields it does not know.
        listingsTotal = advertised,
        -- Also true at exactly the cap: it may report a cut that did not happen, never hide one.
        truncated = (#listings >= cap)
            or (advertised ~= nil and #listings < advertised),
    }
    self:PruneBmahKeys(key)
    -- Once a session for each market, because the event fires again on every bid.
    local announced = self._bmahCaptureAnnounced
    if type(announced) ~= "table" then
        announced = {}
        self._bmahCaptureAnnounced = announced
    end
    local n = #listings
    if n > 0 and not announced[key] then
        announced[key] = true
        local phrase = n == 1
            and BBB.FormatLabel("CMD_BMAH_LISTINGS_ONE", "%d listing", n)
            or BBB.FormatLabel("CMD_BMAH_LISTINGS_MANY", "%d listings", n)
        self:Print(BBB.FormatLabel("CMD_BMAH_CAPTURED", "Black Market: %s recorded for %s.",
            phrase, key))
    end
end
