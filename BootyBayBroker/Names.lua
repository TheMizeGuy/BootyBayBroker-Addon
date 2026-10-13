-- Names.lua — incremental item id→name (+ vendor sell price) index for the desktop.
--
-- Item NAMES are public, localized game data (not player data): recording them is
-- consent-NEUTRAL and requires no collection lane. This module records id→name
-- pairs ONLY for items the user actually encounters through code paths that already
-- run — every item tooltip (any flavor, no consent), and opportunistically the bag
-- captures the inventory collector already iterates, the rows the owned-auction
-- readers store, the rows a browse scan sweeps, and the Black Market listings a
-- visit decodes. It NEVER performs a full in-game item-DB scan.
--
-- Every one of those callers passes an ID and lets this module resolve the name, so
-- one id is one string everywhere; see RecordItemName for why no shipped caller
-- supplies a name and why the arm that accepts one is nonetheless kept.
--
-- Alongside each name it records the item's VENDOR SELL PRICE (GetItemInfo return
-- 11, copper, per unit). That is STATIC GAME DATA published by the client — a fixed
-- constant of the item with no relationship to the auction house — not market data,
-- so it is outside the price sever that keeps AH prices off this device's surfaces.
-- It belongs here rather than on a per-character inventory row because it is
-- identical for every character and every stack: one id-keyed entry instead of one
-- cell × 3000 rows × 120 characters against the shared parser budget documented in
-- Collectors.lua, and no new cell on a positional tuple the desktop, the Zod
-- contract and the server all parse at an exact length.
--
-- The index lives under the existing SavedVariables DB (BootyBayBrokerDB.global.
-- itemNames) and, like every other SavedVariables table, is flushed to disk only on
-- /reload or logout — the desktop helper reads it then. It is:
--   * size-bounded  — at most BBB.ITEM_NAMES_MAX distinct ids PER LOCALE, so it can
--                     never grow the account-wide SavedVariables file toward the
--                     silent SAVED_VARIABLES_TOO_LARGE failure that would lose ALL of
--                     the addon's data. The CAP is the guarantee; the eviction ORDER
--                     is FIFO only WITHIN a session. The order array is in memory
--                     only and is rebuilt from `pairs(names)` on the first touch of
--                     each session (see cursorFor), so hash order — not insertion
--                     order — is what a /reload leaves behind, and the first
--                     eviction after one drops an arbitrary entry rather than the
--                     oldest. Deliberate: nothing reads recency (the desktop consumes
--                     `names` and `sell` and ignores everything beside them), and
--                     persisting a per-id insertion counter to recover true FIFO
--                     would spend the very SavedVariables budget the cap exists to
--                     protect. Do not restate this as unqualified FIFO.
--   * locale-aware  — item names differ per client locale, so each GetLocale() gets
--                     its own index and the desktop picks the matching one; at most
--                     BBB.MAX_NAME_LOCALES of them, which is the desktop's own
--                     ceiling rather than a number this file chose.
--
-- On-disk shape (per locale): { names = {[itemId]=name}, sell = {[itemId]=copper},
-- sellBuild = "<client build>" }, and nothing else. `sell` is ADDITIVE — it appears
-- only once a price has actually resolved, a reader that knows only `names` is
-- unaffected, and BBB.SV_SCHEMA does not move (that stamp guards the positional
-- tuples; this bucket has none). A sell price is not locale-varying, so a
-- multi-locale account stores it once per bucket it fills; that redundancy is the
-- price of keeping the value evictable together with the name it rides beside
-- instead of giving it a second cursor and a second shape for the desktop to read.
--
-- `sellBuild` is the THIRD persisted key and it is LOAD-BEARING on both sides, so it
-- must never be mistaken for another legacy leftover and added to
-- normalizeBucketShape's drop list. cursorFor writes it on a bucket's first touch each
-- session and wipes `sell` when it does not match the running client (see there);
-- dropping it would therefore wipe every price on every login. The desktop reads it
-- too — savedvars.rs parses it into ItemNameLocale::sell_build and price_lookup.rs
-- takes the newest stamp per game version and suppresses the vendor prices of every
-- bucket behind it — so an unstamped bucket also disarms that suppression and lets a
-- dormant install's pre-patch prices win the merge. What genuinely does not persist is
-- the eviction cursor (see `cursors` below): the desktop reads the two maps and this
-- stamp, and nothing else. A bucket written by an older build still carries
-- order/head/tail; those are dropped the first time it is touched.

local ADDON_NAME, BBB = ...

-- Cap on distinct item ids retained PER LOCALE. ~20k covers a very active player's
-- lifetime of hovered/held items many times over; beyond it the least-recently-
-- ADDED ids are evicted (FIFO), name and vendor price together. A name is ~30-60
-- bytes and a price a short integer, so a full locale is a low-MB ceiling — far
-- under the character/inventory caps' worst case. Collectors.lua's AGGREGATE BUDGET
-- block bills the pair on every ceiling; the figures live there and nowhere else.
--
-- 20000 is also the desktop's MAX_ITEM_NAMES (desktop/src-tauri/src/savedvars.rs).
-- Move both numbers together: the desktop stops reading at its cap while iterating
-- a map keyed by item id in ASCENDING order, so raising this side alone would
-- silently keep the 20000 lowest ids and drop every modern-expansion item above
-- them.
BBB.ITEM_NAMES_MAX = BBB.ITEM_NAMES_MAX or 20000

-- Twin of the desktop's MAX_NAME_LOCALES (same file). It keeps whichever 8 buckets
-- appear FIRST in the file — luaval's map_str preserves insertion order and WoW
-- serializes string-keyed tables in hash order, so past eight the surviving set is
-- nondeterministic and can drop the locale the player is actually using: their
-- names vanish from the desktop's search and reappear after some later logout.
-- Each surplus bucket also spends up to ~40 000 nodes of the whole-file parser
-- ceiling that Collectors.lua budgets the other collectors against.
--
-- FAIL CLOSED on creation rather than evicting: an eviction would have to choose
-- which locale to sacrifice, and the only honest basis for that choice (a
-- last-used stamp per bucket) is an on-disk shape change with a desktop side. The
-- eight already on disk keep working; the ninth is refused and reported.
BBB.MAX_NAME_LOCALES = BBB.MAX_NAME_LOCALES or 8

-- Client locale for this session ("enUS", "deDE", "ruRU", …). Resolved at call time
-- (it is stable per session but the lookup is free) and fail-safe to enUS so a
-- client that cannot answer still keys somewhere deterministic.
--
-- Through BBB.ClientCall rather than the `_G.X and X()` shape that accessor was
-- published to retire: RecordItemName contains its `globalSection` read and NOTHING
-- after it, and Tooltip.lua calls RecordItemName bare, above addPriceLine, on both
-- the modern and the legacy arm. A truthy non-function over this global — another
-- addon assigning a table across it — therefore raised out of a hook the client runs
-- with Lua errors hidden, and the price line stopped drawing with no signal at all.
-- This is the every-hover half of that pair: every RecordItemName call reaches here,
-- while the build stamp below is memoized per bucket.
local function currentLocale()
    local locale = BBB.ClientCall(_G.GetLocale)
    if type(locale) == "string" and locale ~= "" then return locale end
    return "enUS"
end

-- Resolve an item's localized name AND vendor sell price from the client's item
-- cache, in ONE call. GetItemInfo's first return is the localized name and its
-- eleventh is the vendor sell price in copper, per unit; both are nil until the
-- client has cached the item (item info resolves asynchronously), and the call is
-- all-or-nothing, so a resolved name means a resolved price. A tooltip that is
-- currently showing — or an item sitting in the player's bags — is already cached,
-- so the common capture paths resolve synchronously; anything uncached is simply
-- skipped and caught on a later encounter. pcall-guarded so a hostile/odd argument
-- can never throw out of a capture path.
-- The bare `GetItemInfo` global is not a real API on any current client: it is an
-- alias created by Blizzard_DeprecatedItemScript behind the loadDeprecationFallbacks
-- CVar, and that addon's own TOC says the shims go away at the next expansion. A
-- player who turns the CVar off — or anyone at all, once it is removed — would get
-- nil for every item, and since this function fails soft, the index would simply
-- stop filling with no error and no log line. Prefer the namespaced form.
--
-- Returns (name, sellPrice). The nine discards between them are GetItemInfo returns
-- 2..10 (link, quality, item level, min level, type, subtype, stack count, equip
-- location, texture) — counted out rather than reached with select() so the
-- position of the price is auditable at the call site, the same way the owned- and
-- browse-auction readers destructure their tuples.
local function resolveItem(itemId)
    -- THE NAMESPACE'S TYPE before its first index. The pcall below guards the CALL;
    -- the resolution above it read as ordinary code, so `_G.C_Item and
    -- _G.C_Item.GetItemInfo` raised one line ahead of the containment for any truthy
    -- non-table a co-resident addon left there — in a function whose header promises
    -- it can never throw out of a capture path. Containment starts at the first
    -- client READ. Same ladder as AHSearch.lua's itemInfoFn and VendorAdapter.lua's.
    local ns = _G.C_Item
    local getItemInfo = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if type(getItemInfo) ~= "function" then return nil end
    local ok, name, _, _, _, _, _, _, _, _, _, sellPrice = pcall(getItemInfo, itemId)
    if not (ok and type(name) == "string" and name ~= "") then return nil end
    -- 0 is a real answer ("this item cannot be sold to a vendor") and is kept as
    -- one: the desktop must be able to tell a worthless item from an unknown one,
    -- and only a MISSING entry means unknown. Anything that is not a finite,
    -- non-negative integer is dropped instead of stored — the same shape rule
    -- RecordItemName applies to ids, and math.floor(math.huge) is math.huge, so the
    -- integrality check alone would admit an infinity.
    sellPrice = tonumber(sellPrice)
    if sellPrice and (sellPrice < 0 or sellPrice >= 2 ^ 53 or sellPrice ~= math.floor(sellPrice)) then
        sellPrice = nil
    end
    return name, sellPrice
end

-- FIFO eviction bookkeeping, per bucket, in MEMORY only. The desktop reads `names`
-- and `sell` and ignores everything beside them, while the order array is allowed
-- to reach twice the cap before compaction — so persisting it spent up to 40 000
-- slots per locale of the account-wide SavedVariables budget on data no reader
-- consumes, and that budget's overflow loses every table in the file, not just
-- this one.
-- Weak keys: a bucket that is replaced (corrupt reset, or a locale the player stops
-- using) must not be pinned alive by its cursor.
local cursors = setmetatable({}, { __mode = "k" })

-- This session's cursor for a bucket, adopting whatever `names` already holds the
-- first time the bucket is touched. That adoption IS the size guarantee: an id
-- present in `names` but not described by the order array is unreachable by the
-- eviction walk, so a file whose two halves disagree — a hand-edited one, a partial
-- restore, or one written under a larger cap — had no bound at all.
--
-- Adoption also DISCARDS the previous session's ordering, because `pairs` walks the
-- hash, not insertion order. That is the whole reason the header states the cap as
-- the guarantee and FIFO as within-session only: the eviction order survives no
-- /reload, and no reader depends on it.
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
    -- A client patch can change an item's vendor price while this bucket outlives
    -- the upgrade (SavedVariables survive both client and addon builds), and the
    -- complete-entry peek would then keep the pre-patch value until FIFO eviction
    -- happened to reach it. Stamp the build the prices were resolved under; on the
    -- first touch after a patch, drop the sell map and let the peek's own heal
    -- path refill it lazily — an id whose name is stored without a price re-resolves
    -- on its next encounter, price 0 included. Names stay: a rename is cosmetic,
    -- and the refresh path already overwrites a stored name on every resolve.
    -- Through BBB.ClientCallAll, in its TUPLE form because the build is
    -- GetBuildInfo's SECOND return, and through the hardened accessor rather than a
    -- truthiness probe for the reason currentLocale states: cursorFor runs inside the
    -- tooltip/bag/auction capture paths, which are fail-soft by contract and carry no
    -- containment above this line. Absent, non-callable and throwing all degrade the
    -- stamp to "" — constant per client — so it still converges, and a client that
    -- later answers mismatches "" exactly once.
    local _, _, build = BBB.ClientCallAll(_G.GetBuildInfo)
    local clientBuild = tostring(build or "")
    if bucket.sellBuild ~= clientBuild then
        bucket.sell = nil
        bucket.sellBuild = clientBuild
    end
    -- `sell` is a strict subset of `names` BY CONSTRUCTION — recordSell writes it
    -- only where a name is written, and the eviction walk below clears both in one
    -- statement — but a hand-edited or partially restored file need not honour
    -- that, and an id in `sell` alone is invisible to the eviction walk (which
    -- enumerates `names`). It would then never be dropped, so the map would have no
    -- bound at all, and the desktop would carry a vendor value for an item it has
    -- no name for. Prune on the same once-per-bucket-per-session pass that adopts
    -- the entries, rather than paying a scan per call: clearing existing fields
    -- during a `pairs` traversal is defined behaviour.
    if type(bucket.sell) == "table" then
        for id in pairs(bucket.sell) do
            if bucket.names[id] == nil then bucket.sell[id] = nil end
        end
    end
    return cursor
end

-- Bring a bucket to the current on-disk shape the first time it is touched.
--
-- THREE keys are the shape — names, sell, sellBuild — and only the first two are maps.
-- `sellBuild` is emphatically not a fourth legacy leftover to drop here: cursorFor
-- writes it, and both it and the desktop read it (see the header for what dropping it
-- would cost on each side).
--
-- Builds up to 0.2.1 persisted the eviction cursor: drop it, since no reader ever
-- consumed it and cursorFor rebuilds the live one from `names` anyway. And a
-- hand-edited file can leave `sell` a truthy NON-table scalar, which the write path
-- would then index — the same corruption bucketFor already defends the top-level
-- itemNames index against, with the same answer: reset rather than trust. Both
-- checks are read-then-write so the common path stays reads.
local function normalizeBucketShape(bucket)
    if bucket.order ~= nil or bucket.head ~= nil or bucket.tail ~= nil then
        bucket.order, bucket.head, bucket.tail = nil, nil, nil
    end
    if bucket.sell ~= nil and type(bucket.sell) ~= "table" then
        bucket.sell = nil
    end
end

-- Resolving `db.global` IS the raise, never the guard against it: AceDB throws
-- while the section is being EVALUATED (dbmt.__index -> copyDefaults) on a
-- SavedVariables whose `global` is a truthy scalar — a hand-edit or a partial
-- restore. Every helper below reads the section through this, and RecordItemName
-- resolves it once, under pcall, before any of them run.
--
-- A file-local rather than an inline closure at the call site: RecordItemName runs
-- from the tooltip hook on every hover and from the inventory pass on every bag
-- slot, so a per-call closure would allocate on both of the hottest paths in the
-- module.
local function globalSection(self)
    return self.db and self.db.global
end

-- The existing, well-shaped bucket for a locale, or nil — WITHOUT creating one.
-- Both entry paths normalize through here, because the normalization above used to
-- live in bucketFor alone and the peek path below never reaches it: every caller
-- that drives the index hardest (bags, tooltip, owned auctions) passes an id and no
-- name, so their calls for an id the index already holds complete short-circuit at
-- the peek. An upgraded, saturated bucket therefore re-serialized its dead cursor on
-- every logout until the player happened to meet an id they had never seen.
local function existingBucket(self, locale)
    local global = globalSection(self)
    local byLocale = global and global.itemNames
    if type(byLocale) ~= "table" then return nil end
    local bucket = byLocale[locale]
    if type(bucket) ~= "table" or type(bucket.names) ~= "table" then return nil end
    normalizeBucketShape(bucket)
    return bucket
end

-- Whether a bucket for `locale` may still be created. Reports once per session on
-- refusal: an index that simply stops filling is the kind of silence this codebase
-- treats as a defect, and the tooltip hook that drives it fires constantly, so the
-- message must not repeat. The latch lives on the addon object (like BlackMarket's
-- _bmahDecodeWarned), never in SavedVariables.
local function localeSlotAvailable(self, byLocale, locale)
    local cap = BBB.StoredBound(BBB.MAX_NAME_LOCALES, 8)
    local n = 0
    for _ in pairs(byLocale) do n = n + 1 end
    if n < cap then return true end
    if not self._nameLocaleCapWarned and self.Print then
        self._nameLocaleCapWarned = true
        -- Through the locale table like every other chat line: this is the ONLY
        -- signal a player gets that a whole lane has stopped filling, and written at
        -- the call site it was the one such signal no translator would ever be
        -- offered — on a client whose own locale is the reason it fired.
        self:Print(BBB.FormatLabel("CMD_NAMES_LOCALE_CAP",
            "Item names are already indexed for %d languages, the most the"
            .. " desktop app reads. Names for %s are not being recorded.",
            cap, tostring(locale)))
    end
    return false
end

-- Fetch (and normalize the shape of) the per-locale bucket, creating it if absent.
-- Defensive against a hand-edited/corrupt SavedVariables file: a bucket whose core
-- tables are the wrong type is reset rather than trusted. Returns nil when a NEW
-- locale would exceed MAX_NAME_LOCALES (see that constant): the caller records
-- nothing in that case rather than filing a bucket the desktop may never read.
local function bucketFor(self, locale)
    -- A plain `or {}` guard is not enough: a corrupt, TRUTHY non-table scalar
    -- (e.g. a hand-edited `itemNames = "bad"`) survives it, and the write-index
    -- below (`itemNames[locale] = bucket`) then throws on a string value. Reset any
    -- non-table top-level index to a fresh table first.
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

-- Store an item's vendor sell price beside its name. Called ONLY from the two
-- places that write bucket.names[itemId], and the eviction walk clears both maps in
-- one statement, so a `sell` entry that `names` does not describe cannot be
-- produced here — cursorFor prunes the ones a corrupt file brings in. The map is
-- created lazily so a bucket that never resolved a price still serializes exactly
-- one key, and an absent entry keeps meaning "unknown" rather than "worthless".
local function recordSell(bucket, itemId, sell)
    if sell == nil then return end
    if type(bucket.sell) ~= "table" then bucket.sell = {} end
    bucket.sell[itemId] = sell
end

-- Record an item's id→name mapping — and, when the lookup produces one, its vendor
-- sell price — in the current locale's index. Consent-neutral: guards only on the DB
-- existing, never on a collection flag — item names and vendor prices are public game
-- data.
--
-- ALL FIVE production callers pass an ID ONLY and let this resolve the name: the
-- tooltip hook, the inventory bag pass, both owned-auction readers, the browse scan
-- and the Black Market capture. `name` is optional and, as of #296, no shipped caller
-- supplies it — the browse scan, which used to and was this doc's example, was
-- converted because an auction row's name is the AUCTION's display name rather than
-- the base item's, and the arm below treats a supplied name as AUTHORITATIVE (the
-- repeat branch REFRESHES with it). One id must be one string everywhere; see the file
-- header.
--
-- The arm is kept rather than deleted because it is how the id-shape, locale-cap and
-- eviction tests drive this function without standing up a GetItemInfo double for
-- every case, and because a future caller holding a name that IS the base item's would
-- be legitimate. Its contract, unchanged: a caller that passes a name records no price
-- — the price rides the lookup, and that lookup is exactly what such a caller is
-- avoiding; a later id-only encounter fills it in.
--
-- New ids append to the FIFO order and evict the oldest once the per-locale cap is
-- exceeded; a repeat id refreshes only its name (e.g. a name that resolved late)
-- and its price, never reorders, so `order` holds each id exactly once.
function BBB:RecordItemName(itemId, name)
    itemId = tonumber(itemId)
    -- The upper bound is the desktop's own: savedvars.rs keeps ids in
    -- 1..PG_INT4_MAX and drops the rest without a word. math.floor(math.huge) is
    -- math.huge and math.floor(1e300) is 1e300, so the integrality check admits
    -- both — an unbounded id spent an index slot and a SavedVariables line on a key
    -- no reader keeps. Bridge.lua's validGeneration comment already asserts this
    -- module applies that shape; now it does.
    if not itemId or itemId <= 0 or itemId >= 2 ^ 31 or itemId ~= math.floor(itemId) then
        return
    end
    -- Consent-neutral — this guards only on the DB existing — but the read itself
    -- can THROW, and this line used to be the throw rather than the guard. It is the
    -- one hot hook with no wrapper around it: Tooltip.lua calls noteItemName ABOVE
    -- addPriceLine on both the modern and the legacy arm (deliberately — it argues
    -- that ordering at length, and the ordering is not the defect), and a WoW script
    -- handler runs with Lua errors hidden by default. So on an account whose `global`
    -- section is a scalar, every hover raised HERE and the in-game PRICE LINE simply
    -- never drew, on a client whose `/bbb status` still reported the window open —
    -- the addon contradicting what the player was looking at, with no error shown.
    -- The three sibling readers of this exact cell (Core:CharacterSummaryText and
    -- both `/bbb status` reads) already pcall it; this one did not.
    --
    -- One guarded read covers the whole function: existingBucket and bucketFor reach
    -- the section only through globalSection, and both run strictly after this
    -- returns.
    local ok, global = pcall(globalSection, self)
    if not ok or type(global) ~= "table" then return end
    -- Stable for the whole call, and the lookup used to run twice per newly
    -- recorded id.
    local locale = currentLocale()
    local sell = nil
    if type(name) ~= "string" or name == "" then
        -- Peek WITHOUT creating a bucket. The inventory pass re-offers every id it
        -- iterates on each capture — up to BBB.INVENTORY_MAX_ITEMS of them, on a
        -- 30 s debounce — and resolving first meant a pcall, a GetItemInfo and a
        -- redundant SavedVariables write for each one whose name is already stored
        -- and cannot have changed. Peeking rather than reordering the resolve keeps
        -- the contract that an id whose name will not resolve leaves the DB
        -- untouched (no bucket is created for it) — existingBucket normalizes an
        -- existing bucket's shape without ever creating one.
        --
        -- The short-circuit takes BOTH halves, not just the name. An id whose name
        -- is stored without a price is either from a build before prices existed or
        -- from a caller that passed the name, and a name-only test would strand
        -- every such id: the player's most-held items keep their name forever, so
        -- they would be exactly the ones that never gained a value. Retrying costs
        -- one lookup per encounter until the client has the item cached, which is
        -- precisely what an id with no name already costs, and it converges — a
        -- cached item answers both halves at once, price 0 included.
        local existing = existingBucket(self, locale)
        -- Adopt BEFORE peeking: adoption is once-per-bucket-per-session and it is
        -- what drops a pre-patch sell map (sellBuild stamp above in cursorFor). A
        -- peek that skipped adoption would short-circuit on a price the client no
        -- longer stands behind for the whole session.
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
    -- Evict the oldest ids (front of the FIFO) until within the cap. head/tail are
    -- explicit so the front holes never make Lua's `#` ambiguous. Both maps are
    -- keyed by the same id and dropped in the same statement: an id can never
    -- survive in one and not the other, so the cap bounds the pair rather than the
    -- names alone.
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
