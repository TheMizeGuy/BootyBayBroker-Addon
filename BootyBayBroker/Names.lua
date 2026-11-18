-- Names.lua — incremental item id→name (+ vendor sell price) index for the desktop.
--
-- Item names and vendor sell prices (GetItemInfo return 11, copper per unit) are
-- public, static game data, so recording them is consent-neutral and outside the price
-- sever. Recorded only for items met on paths that already run (tooltips, bag
-- captures, owned-auction rows, browse-scan rows, Black Market listings); never a
-- full item-DB scan. Every caller passes an id and this module resolves the name, so
-- one id is one string everywhere. The sell price lives here, once per id, rather than
-- as a cell on the positional inventory tuple.
--
-- Stored in db.global.itemNames, one bucket per GetLocale(), flushed on /reload or
-- logout: { names = {[id]=name}, sell = {[id]=copper}, sellBuild = "<client build>" }.
--   * At most BBB.ITEM_NAMES_MAX ids per locale. The CAP is the guarantee; eviction is
--     FIFO only within a session (the order is rebuilt from `pairs(names)` on each
--     session's first touch, so a /reload leaves hash order). No reader uses recency,
--     and persisting an insertion counter would spend the budget the cap protects.
--   * At most BBB.MAX_NAME_LOCALES buckets (the desktop's ceiling).
--   * `sell` is additive (only resolved prices) and does not move BBB.SV_SCHEMA.
--   * `sellBuild` is LOAD-BEARING on both sides: cursorFor wipes `sell` when it does not
--     match the running client, and the desktop (savedvars.rs ItemNameLocale::sell_build,
--     price_lookup.rs) suppresses vendor prices from buckets behind the newest stamp.
--     Never add it to normalizeBucketShape's drop list. Older buckets' order/head/tail
--     are dropped on first touch.

local _, BBB = ...

-- Per-locale cap on distinct ids; past it the earliest-added ids go, name and price
-- together. Collectors.lua's AGGREGATE BUDGET block bills it. Twin of the desktop's
-- MAX_ITEM_NAMES (savedvars.rs): move both together, since the desktop stops at its cap
-- while walking ids in ascending order and would silently drop the highest ids.
BBB.ITEM_NAMES_MAX = BBB.ITEM_NAMES_MAX or 20000

-- Twin of the desktop's MAX_NAME_LOCALES (same file). The desktop keeps the first 8
-- buckets in file order, which is hash order, so a ninth could drop the player's own
-- locale. Fails closed on creation (a ninth is refused and reported) rather than
-- evicting, which would need a per-bucket last-used stamp the desktop does not read.
BBB.MAX_NAME_LOCALES = BBB.MAX_NAME_LOCALES or 8

-- Client locale for this session, falling back to enUS. Through BBB.ClientCall: this
-- runs on every hover from the uncontained tooltip hook, where a raise would silently
-- stop the price line drawing.
local function currentLocale()
    local locale = BBB.ClientCall(_G.GetLocale)
    if type(locale) == "string" and locale ~= "" then return locale end
    return "enUS"
end

-- An item's localized name and vendor sell price from the client's item cache, in ONE
-- all-or-nothing call (both nil until the item is cached; uncached items are caught on
-- a later encounter). Prefers C_Item.GetItemInfo: the bare global is a deprecation
-- shim behind a CVar. The nine discards are returns 2..10, counted out so the price's
-- position is auditable. Returns (name, sellPrice).
local function resolveItem(itemId)
    -- Type-check the namespace before indexing it: the pcall below guards only the
    -- call. Same ladder as AHSearch.lua's itemInfoFn and VendorAdapter.lua's.
    local ns = _G.C_Item
    local getItemInfo = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if type(getItemInfo) ~= "function" then return nil end
    local ok, name, _, _, _, _, _, _, _, _, _, sellPrice = pcall(getItemInfo, itemId)
    -- A secret name or price is one this file cannot compare or store.
    if not (ok and type(name) == "string" and BBB.PlainValue(name) ~= nil and name ~= "") then
        return nil
    end
    -- 0 is real ("cannot be sold"); only a MISSING entry means unknown. Anything not a
    -- finite non-negative integer is dropped (math.floor(math.huge) is math.huge).
    sellPrice = tonumber(BBB.PlainValue(sellPrice))
    if sellPrice and (sellPrice < 0 or sellPrice >= 2 ^ 53 or sellPrice ~= math.floor(sellPrice)) then
        sellPrice = nil
    end
    return name, sellPrice
end

-- FIFO eviction bookkeeping per bucket, in MEMORY only: no reader consumes it, and
-- persisting it spent up to 40 000 SavedVariables slots per locale. Weak keys, so a
-- replaced bucket is not pinned by its cursor.
local cursors = setmetatable({}, { __mode = "k" })

-- This session's cursor for a bucket, adopting whatever `names` holds on first touch.
-- Adoption is the size guarantee: an id in `names` the order does not list would be
-- beyond eviction's reach. It also discards last session's order (`pairs` is hash
-- order), which is why FIFO holds only within a session.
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
    -- A client patch can change vendor prices while the bucket survives it, so the
    -- build the prices were resolved under is stamped and, on the first touch after a
    -- patch, `sell` is dropped and refilled lazily by the peek's heal path. Names stay.
    -- The build is GetBuildInfo's SECOND return, read through BBB.ClientCallAll because
    -- this runs on fail-soft capture paths with no containment above it; any failure
    -- degrades the stamp to "", which still converges.
    local _, _, build = BBB.ClientCallAll(_G.GetBuildInfo)
    local clientBuild = tostring(build or "")
    if bucket.sellBuild ~= clientBuild then
        bucket.sell = nil
        bucket.sellBuild = clientBuild
    end
    -- `sell` is a subset of `names` by construction, but a hand-edited file need not
    -- honour that, and an id in `sell` alone is beyond eviction's reach. Pruned on this
    -- once-per-session pass (clearing fields during `pairs` is defined).
    if type(bucket.sell) == "table" then
        for id in pairs(bucket.sell) do
            if bucket.names[id] == nil then bucket.sell[id] = nil end
        end
    end
    return cursor
end

-- Bring a bucket to the current shape on first touch: drop the eviction cursor builds
-- up to 0.2.1 persisted, and reset a non-table `sell` (a hand-edit) rather than trust
-- it. `sellBuild` stays (see the header). Read-then-write, so the common path reads.
local function normalizeBucketShape(bucket)
    if bucket.order ~= nil or bucket.head ~= nil or bucket.tail ~= nil then
        bucket.order, bucket.head, bucket.tail = nil, nil, nil
    end
    if bucket.sell ~= nil and type(bucket.sell) ~= "table" then
        bucket.sell = nil
    end
end

-- Evaluating `db.global` IS the raise on a SavedVariables whose `global` is a truthy
-- scalar (AceDB's copyDefaults), so RecordItemName calls this once under pcall before
-- any helper reads the section. A file-local, not a per-call closure: it runs on every
-- hover and bag slot.
local function globalSection(self)
    return self.db and self.db.global
end

-- The existing, well-shaped bucket for a locale, or nil, WITHOUT creating one. It
-- normalizes too, because the id-only callers that drive the index hardest stop at the
-- peek and never reach bucketFor.
local function existingBucket(self, locale)
    local global = globalSection(self)
    local byLocale = global and global.itemNames
    if type(byLocale) ~= "table" then return nil end
    local bucket = byLocale[locale]
    if type(bucket) ~= "table" or type(bucket.names) ~= "table" then return nil end
    normalizeBucketShape(bucket)
    return bucket
end

-- Whether a bucket for `locale` may still be created; on refusal, reports once per
-- session (latched on the addon object, never in SavedVariables).
local function localeSlotAvailable(self, byLocale, locale)
    local cap = BBB.StoredBound(BBB.MAX_NAME_LOCALES, 8)
    local n = 0
    for _ in pairs(byLocale) do n = n + 1 end
    if n < cap then return true end
    if not self._nameLocaleCapWarned and self.Print then
        self._nameLocaleCapWarned = true
        -- Localized: the only signal that a whole locale stopped filling.
        self:Print(BBB.FormatLabel("CMD_NAMES_LOCALE_CAP",
            "Item names for %s are not recorded: %d languages is the most.",
            tostring(locale), cap))
    end
    return false
end

-- The per-locale bucket, created if absent; a corrupt one is reset rather than
-- trusted. Nil when a NEW locale would pass MAX_NAME_LOCALES.
local function bucketFor(self, locale)
    -- A truthy non-table `itemNames` (a hand-edit) would make the write below raise.
    local global = globalSection(self)
    if type(global) ~= "table" then return nil end
    if type(global.itemNames) ~= "table" then
        global.itemNames = {}
    end
    local byLocale = global.itemNames
    local bucket = byLocale[locale]
    if type(bucket) ~= "table" or type(bucket.names) ~= "table" then
        -- Only a locale with no key at all is a NEW bucket; resetting a corrupt one
        -- reuses a slot that is already spent, so the cap must not block the heal.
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

-- Store a vendor price beside its name; called only where `names[itemId]` is written.
-- The map is created lazily, and an absent entry means "unknown", not "worthless".
local function recordSell(bucket, itemId, sell)
    if sell == nil then return end
    if type(bucket.sell) ~= "table" then bucket.sell = {} end
    bucket.sell[itemId] = sell
end

-- Record an item's id→name (and, when the lookup yields one, its vendor price) in the
-- current locale's index. Guards only on the DB existing, never on a collection flag.
-- Every shipped caller passes an id only. The optional `name` is AUTHORITATIVE (a
-- repeat refreshes with it) and records no price; it serves the tests and a future
-- caller holding the base item's own name (an auction row's name is not that). A
-- repeat id refreshes its name and price without reordering.
function BBB:RecordItemName(itemId, name)
    itemId = tonumber(itemId)
    -- The desktop's id range (savedvars.rs keeps 1..PG_INT4_MAX); the integrality check
    -- alone admits math.huge and 1e300.
    if not itemId or itemId <= 0 or itemId >= 2 ^ 31 or itemId ~= math.floor(itemId) then
        return
    end
    -- The section read can RAISE (a scalar `global`), and Tooltip.lua calls this bare
    -- above addPriceLine in a handler whose errors are hidden, so an unguarded read
    -- silently stopped the price line drawing. One guarded read covers the function:
    -- every later helper reaches the section only after it.
    local ok, global = pcall(globalSection, self)
    if not ok or type(global) ~= "table" then return end
    local locale = currentLocale()
    local sell = nil
    if type(name) ~= "string" or name == "" then
        -- Peek WITHOUT creating a bucket: the inventory pass re-offers every held id
        -- each capture, and an id whose name does not resolve must leave the DB
        -- untouched. The short-circuit needs BOTH halves: a name stored without a
        -- price (an older build, or a caller-supplied name) retries until the cached
        -- item answers both, price 0 included.
        local existing = existingBucket(self, locale)
        -- Adopt BEFORE peeking: adoption is what drops a pre-patch sell map.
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
    -- Locale cap reached (reported once by bucketFor), or — unreachable from here,
    -- since the guarded read above already returned — no `global` section at all.
    if not bucket then return end
    if bucket.names[itemId] ~= nil then
        bucket.names[itemId] = name -- refresh only (name may have resolved late)
        recordSell(bucket, itemId, sell)
        return
    end

    -- cursorFor adopts whatever `names` already holds, so it must run BEFORE the
    -- new id is written there: adopting after would list this id and appending
    -- would list it a second time.
    local cursor = cursorFor(bucket)
    cursor.tail = cursor.tail + 1
    cursor.order[cursor.tail] = itemId
    bucket.names[itemId] = name
    recordSell(bucket, itemId, sell)

    local cap = BBB.StoredBound(BBB.ITEM_NAMES_MAX, 20000)
    if cap < 1 then cap = 1 end
    -- Evict the oldest ids until within the cap; explicit head/tail keep `#` out of it.
    -- Both maps drop an id in one statement, so the cap bounds the pair.
    while (cursor.tail - cursor.head + 1) > cap do
        local oldId = cursor.order[cursor.head]
        cursor.order[cursor.head] = nil
        cursor.head = cursor.head + 1
        if oldId ~= nil then
            bucket.names[oldId] = nil
            if bucket.sell then bucket.sell[oldId] = nil end
        end
    end
    -- Amortized compaction: once the dead prefix reaches a full cap, rebuild `order`
    -- as a dense 1..N array so it can never grow without bound (O(cap), at most once
    -- per cap evictions).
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

-- This locale's bucket's `names`, read in place: rawget down every level, so nothing is
-- created, adopted or normalised, and a missing or broken level reads as nil.
local function savedNames(self)
    local db = type(self) == "table" and rawget(self, "db") or nil
    local global = type(db) == "table" and rawget(db, "global") or nil
    local byLocale = type(global) == "table" and rawget(global, "itemNames") or nil
    local bucket = type(byLocale) == "table" and rawget(byLocale, currentLocale()) or nil
    local names = type(bucket) == "table" and rawget(bucket, "names") or nil
    if type(names) ~= "table" then return nil end
    return names
end

--- The ids this locale's saved name index holds, into a caller-owned array: n.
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

--- This locale's saved name for an item, or nil.
function BBB:SavedItemName(itemId)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local names = savedNames(self)
    local name = names and rawget(names, id)
    if type(name) ~= "string" or name == "" then return nil end
    return name
end
