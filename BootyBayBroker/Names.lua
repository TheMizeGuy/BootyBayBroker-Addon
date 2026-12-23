-- Item names and vendor prices the client has shown, saved per language in `db.global.itemNames`
-- for the desktop app: `{ names = {[id]=name}, sell = {[id]=copper}, sellBuild = "<client build>"
-- }`. Filled only from paths that already meet an item, never by a scan of all items. `sellBuild`
-- must stay: the desktop app drops vendor prices from buckets behind the newest build.

local _, BBB = ...

-- Must match the desktop's `MAX_ITEM_NAMES` (savedvars.rs), which stops at its cap in ascending id
-- order and would silently lose the highest ids. The saved-file budget counts these too.
BBB.ITEM_NAMES_MAX = BBB.ITEM_NAMES_MAX or 20000

-- Must match the desktop's `MAX_NAME_LOCALES`: it keeps the first 8 buckets in file order, so a
-- ninth could push out the player's own language. A ninth is refused, never swapped in.
BBB.MAX_NAME_LOCALES = BBB.MAX_NAME_LOCALES or 8

-- Runs on every hover from the tooltip hook, where an error would silently stop the price line.
local function currentLocale()
    local locale = BBB.ClientCall(_G.GetLocale)
    if type(locale) == "string" and locale ~= "" then return locale end
    return "enUS"
end

-- Name and vendor price in copper, both nil until the client has the item cached. The global
-- `GetItemInfo` is only a deprecated fallback; the price is its eleventh value.
local function resolveItem(itemId)
    local ns = _G.C_Item
    local getItemInfo = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if type(getItemInfo) ~= "function" then return nil end
    local ok, name, _, _, _, _, _, _, _, _, _, sellPrice = pcall(getItemInfo, itemId)
    -- A secret value can be neither compared nor stored.
    if not (ok and type(name) == "string" and BBB.PlainValue(name) ~= nil and name ~= "") then
        return nil
    end
    -- 0 means the item cannot be sold; only a missing price is unknown.
    sellPrice = tonumber(BBB.PlainValue(sellPrice))
    if sellPrice and (sellPrice < 0 or sellPrice >= 2 ^ 53 or sellPrice ~= math.floor(sellPrice)) then
        sellPrice = nil
    end
    return name, sellPrice
end

-- The order ids are dropped in, kept in memory only: saving it cost up to 40,000 entries per
-- language. Weak keys, so a replaced bucket can be freed.
local cursors = setmetatable({}, { __mode = "k" })

-- Lists every id already in `names`, or it could never be dropped at the cap. The order starts anew
-- each session, because `pairs` has none.
local function cursorFor(bucket)
    local cursor = cursors[bucket]
    if cursor then return cursor end
    local order, n = {}, 0
    for id in pairs(bucket.names) do
        n = n + 1
        order[n] = id
    end
    cursor = { order = order, head = 1, tail = n }
    cursors[bucket] = cursor
    -- A client patch can change vendor prices, so prices from another build are dropped and filled
    -- in again later; names stay.
    local _, _, build = BBB.ClientCallAll(_G.GetBuildInfo)
    local clientBuild = tostring(build or "")
    if bucket.sellBuild ~= clientBuild then
        bucket.sell = nil
        bucket.sellBuild = clientBuild
    end
    -- A price without a name, as after a hand edit, could never be dropped at the cap.
    if type(bucket.sell) == "table" then
        for id in pairs(bucket.sell) do
            if bucket.names[id] == nil then bucket.sell[id] = nil end
        end
    end
    return cursor
end

-- Drops the order older builds saved, and a `sell` that is not a table.
local function normalizeBucketShape(bucket)
    if bucket.order ~= nil or bucket.head ~= nil or bucket.tail ~= nil then
        bucket.order, bucket.head, bucket.tail = nil, nil, nil
    end
    if bucket.sell ~= nil and type(bucket.sell) ~= "table" then
        bucket.sell = nil
    end
end

-- Reading `db.global` itself raises in AceDB when the saved value is not a table, so
-- `RecordItemName` calls this once under `pcall` before anything else reads it.
local function globalSection(self)
    return self.db and self.db.global
end

-- Never creates a bucket.
local function existingBucket(self, locale)
    local global = globalSection(self)
    local byLocale = global and global.itemNames
    if type(byLocale) ~= "table" then return nil end
    local bucket = byLocale[locale]
    if type(bucket) ~= "table" or type(bucket.names) ~= "table" then return nil end
    normalizeBucketShape(bucket)
    return bucket
end

local function localeSlotAvailable(self, byLocale, locale)
    local cap = BBB.StoredBound(BBB.MAX_NAME_LOCALES, 8)
    local n = 0
    for _ in pairs(byLocale) do n = n + 1 end
    if n < cap then return true end
    if not self._nameLocaleCapWarned and self.Print then
        self._nameLocaleCapWarned = true
        self:Print(BBB.FormatLabel("CMD_NAMES_LOCALE_CAP",
            "Item names for %s are not recorded: %d languages is the most.",
            tostring(locale), cap))
    end
    return false
end

-- Resets a corrupt bucket. Nil when a new language would pass `MAX_NAME_LOCALES`.
local function bucketFor(self, locale)
    -- After a hand edit `itemNames` may be no table, and the write below would raise.
    local global = globalSection(self)
    if type(global) ~= "table" then return nil end
    if type(global.itemNames) ~= "table" then
        global.itemNames = {}
    end
    local byLocale = global.itemNames
    local bucket = byLocale[locale]
    if type(bucket) ~= "table" or type(bucket.names) ~= "table" then
        -- A corrupt bucket already has its slot, so the cap must not stop its reset.
        if bucket == nil and not localeSlotAvailable(self, byLocale, locale) then
            return nil
        end
        bucket = { names = {} }
        byLocale[locale] = bucket
        return bucket
    end
    normalizeBucketShape(bucket)
    return bucket
end

-- No entry means the price is unknown, not zero.
local function recordSell(bucket, itemId, sell)
    if sell == nil then return end
    if type(bucket.sell) ~= "table" then bucket.sell = {} end
    bucket.sell[itemId] = sell
end

-- Pass only the id: the client's own name is then used. A `name` passed in overrides it and must be
-- the base item's, which an auction row's name may not be.
function BBB:RecordItemName(itemId, name)
    itemId = tonumber(itemId)
    -- The desktop keeps ids up to 2^31 - 1.
    if not itemId or itemId <= 0 or itemId >= 2 ^ 31 or itemId ~= math.floor(itemId) then
        return
    end
    -- Can raise on a damaged file, and Tooltip.lua calls this unprotected just before it adds the
    -- price line.
    local ok, global = pcall(globalSection, self)
    if not ok or type(global) ~= "table" then return end
    local locale = currentLocale()
    local sell = nil
    if type(name) ~= "string" or name == "" then
        -- An id whose name is not cached yet must leave the saved data untouched. Skip only when
        -- name and price are both known; a name alone is tried again.
        local existing = existingBucket(self, locale)
        -- First, because it drops prices from before a patch.
        if existing then cursorFor(existing) end
        local seen = existing and existing.names[itemId]
        if type(seen) == "string" and seen ~= ""
            and existing.sell and existing.sell[itemId] ~= nil then
            return
        end
        name, sell = resolveItem(itemId)
    end
    if type(name) ~= "string" or name == "" then return end

    local bucket = bucketFor(self, locale)
    if not bucket then return end
    if bucket.names[itemId] ~= nil then
        bucket.names[itemId] = name -- refresh only (name may have resolved late)
        recordSell(bucket, itemId, sell)
        return
    end

    -- Before the new id goes into `names`, or it would be listed twice.
    local cursor = cursorFor(bucket)
    cursor.tail = cursor.tail + 1
    cursor.order[cursor.tail] = itemId
    bucket.names[itemId] = name
    recordSell(bucket, itemId, sell)

    local cap = BBB.StoredBound(BBB.ITEM_NAMES_MAX, 20000)
    if cap < 1 then cap = 1 end
    while (cursor.tail - cursor.head + 1) > cap do
        local oldId = cursor.order[cursor.head]
        cursor.order[cursor.head] = nil
        cursor.head = cursor.head + 1
        if oldId ~= nil then
            bucket.names[oldId] = nil
            if bucket.sell then bucket.sell[oldId] = nil end
        end
    end
    -- Rebuilds `order` once its emptied front reaches a full cap, so it cannot grow without end.
    if cursor.head > cap then
        local compact, n = {}, 0
        for i = cursor.head, cursor.tail do
            n = n + 1
            compact[n] = cursor.order[i]
        end
        cursor.order = compact
        cursor.head = 1
        cursor.tail = n
    end
end

-- `rawget` at every level, so reading creates and changes nothing.
local function savedNames(self)
    local db = type(self) == "table" and rawget(self, "db") or nil
    local global = type(db) == "table" and rawget(db, "global") or nil
    local byLocale = type(global) == "table" and rawget(global, "itemNames") or nil
    local bucket = type(byLocale) == "table" and rawget(byLocale, currentLocale()) or nil
    local names = type(bucket) == "table" and rawget(bucket, "names") or nil
    if type(names) ~= "table" then return nil end
    return names
end

--- Fills `into`, clears what is left of it and answers how many.
function BBB:SavedItemNameIds(into)
    if type(into) ~= "table" then return 0 end
    local n = 0
    local names = savedNames(self)
    if names ~= nil then
        for id, name in pairs(names) do
            if type(id) == "number" and type(name) == "string" and name ~= "" then
                n = n + 1
                into[n] = id
            end
        end
    end
    for i = #into, n + 1, -1 do into[i] = nil end
    return n
end

function BBB:SavedItemName(itemId)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local names = savedNames(self)
    local name = names and rawget(names, id)
    if type(name) ~= "string" or name == "" then return nil end
    return name
end
