-- BlackMarket.lua — captures Black Market Auction House listings.
--
-- Listed ONLY in the _Mainline and _Mists TOCs (BMAH exists in-world only on
-- Retail and MoP Classic; TBC/Era clients carry the API but have no BMAH NPC).
-- Also runtime-gated: no-op when C_BlackMarket is absent. There is no background
-- scan — the getters return data only while the NPC UI is open:
--   BLACK_MARKET_OPEN -> C_BlackMarket.RequestItems()
--   BLACK_MARKET_ITEM_UPDATE -> GetNumItems()/GetItemInfoByIndex(i) 17-tuples
-- Each listing is captured to the C3 positional 11-tuple
-- {marketId,itemId,quantity,minBid,minIncrement,currBid,numBids,timeLeft,quality,name,hot}.

local ADDON_NAME, BBB = ...

BBB.BMAH_MAX_LISTINGS = BBB.BMAH_MAX_LISTINGS or 50

-- How stale a stocked snapshot must be before an empty read may replace it (see
-- the guard in OnBlackMarketItemUpdate). `prior.scannedAt` refreshes on every
-- stocked read, so an open frame keeps re-arming the window and a close-clear
-- transient is always inside it; an hour cannot be defeated that way yet is far
-- below the daily rotation cycle, so a real overnight empty is only ever delayed
-- to the next visit, never lost.
BBB.BMAH_EMPTY_SUPPRESS_SECONDS = BBB.BMAH_EMPTY_SUPPRESS_SECONDS or 3600

-- Minimum server-time separation between the FIRST and the confirming empty read of
-- a streak (see OnBlackMarketItemUpdate). Two empty reads are only corroboration if
-- they are two OBSERVATIONS: a single quick visit produces two of them about a
-- second apart — the frame's OnShow fires BLACK_MARKET_ITEM_UPDATE before
-- RequestItems' answer lands, and the client's list-clear on close fires it again —
-- with no stocked read in between to break the streak. Ten seconds is far longer
-- than that pair can span and far shorter than the gap between two genuine visits,
-- so a really-empty market clears it on the next read that matters and the FIRST
-- open-then-close pair of a streak cannot.
--
-- The FIRST pair is the honest limit of that claim, and the limit is worth stating
-- rather than discovering. `firstAt` is the streak's start and is never advanced,
-- while only a STOCKED read ends a streak — so once a streak is older than this
-- separation, every later empty read in it clears the clause on the strength of that
-- start alone, including the pre-answer read of a SECOND quick visit an hour later.
-- Two front halves can therefore corroborate each other. Re-anchoring the separation
-- on the previous empty read instead does not change it (consecutive visits are far
-- apart by construction, so both forms pass); what would is telling a pre-answer read
-- from a genuine empty one, and the client offers nothing to tell them apart with —
-- GetNumItems answers 0 for both, and per-visit scoping is unavailable for the reason
-- the streak comment in OnBlackMarketItemUpdate gives. The residue is deliberately
-- carried: it costs one realm's BMAH snapshot, the next read that carries items
-- clears the streak and replaces it, and companion BMAH observations are audit-only.
BBB.BMAH_EMPTY_MIN_SEPARATION = BBB.BMAH_EMPTY_MIN_SEPARATION or 10

-- A COPPER cell of the 11-tuple (wire: non-negative safe integer). An unreadable or
-- absent answer degrades to 0 exactly as the bare `or 0` in bmahRow always meant — but
-- that fallback never fired for a NON-FINITE answer, because NaN and the infinities
-- are truthy: a shifted decode could store one verbatim in the money cells, where it
-- serializes into SavedVariables as bare `nan`, reads back nil on reload, and the
-- desktop's exact-length tuple parser silently drops the row — while -inf raises
-- while the file loads, costing every table in it at once (Inventory.lua's stored-cell
-- block above `storedItemId` measured both shapes; this is the file's own marketID NaN
-- guard one page down, aimed at its money siblings).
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
    -- `marketID ~= marketID` is the NaN rejection its siblings already carry (the
    -- band-integrality check below, Bridge's row-id filter). Every comparison with
    -- NaN is false, so `not marketID or marketID <= 0` passes it — and a NaN then
    -- reaches `seen[row[1]] = #listings`, where it raises "table index is NaN"
    -- inside a safecalled handler: BMAH capture stops with one chat line while the
    -- desktop keeps reporting a healthy sync. A shifted 17-tuple, the decode drift
    -- this function's own mismatch detector exists for, is what puts a
    -- NaN-decoding value in this cell.
    if not marketID or marketID ~= marketID or marketID <= 0 then return nil end
    if type(name) ~= "string" then return nil end -- nil name = no auction at this index
    local itemId = type(link) == "string" and tonumber(link:match("item:(%d+)"))
    if not itemId or itemId <= 0 then return nil end
    -- Drop a zero/nil/non-numeric quantity: the server tuple schema requires
    -- quantity >= 1, and one bad listing 400s the WHOLE BMAH snapshot. A live BMAH
    -- listing always has quantity >= 1, so a non-positive value is never legitimate.
    --
    -- POLARITY. `not qty or qty <= 0` and `qty and qty > 0` agree for every real
    -- number and are OPPOSITE for NaN: every comparison against NaN is false, so the
    -- reject-form let NaN and +inf through where the accept-form its siblings use
    -- (OwnedAuctions' `qty and qty > 0`, Inventory's storedCount) rejects both. This
    -- was the one cell of the tuple with no non-finite rejection at all while
    -- marketID, the band, the quality and all four money cells carry one. `q ~= floor`
    -- catches NaN and a fraction but not an infinity, and the ceiling catches the
    -- infinities and an out-of-INT4 count but not NaN — both clauses are needed, and
    -- the ceiling is the wire's (`savedvars.rs` drops anything outside 1..INT4_MAX one
    -- layer down, which is a silent row loss the player is never told about).
    local qty = tonumber(quantity)
    if not qty or qty ~= qty or qty <= 0 or qty > BMAH_INT4_MAX
        or qty ~= math.floor(qty) then
        return nil
    end
    -- timeLeft is a BAND (wire: integer 0..4), not a duration. A value outside it
    -- means the 17-tuple decoded into the wrong cells — the same failure the
    -- decode-mismatch detector below catches from the other end — and the desktop
    -- DROPS such a row without a word, so the snapshot looks healthy in /bbb bmah
    -- while every listing vanishes at upload. Clamping a seconds value to 4 would
    -- manufacture an observation nobody made, so reject the row and let the
    -- detector speak. Both sibling collectors clamp their band; this cell had no
    -- range check at all.
    --
    -- A cell that is not a number at all is the STRONGEST such signal, so it must
    -- reject too: `or 0` sent it to the one value the range check accepts, and 0 is
    -- a meaningful wire value here (the BMAH exposes recently-completed auctions,
    -- which is why the protocol's BMAH tuple is min(0) where the AH and
    -- owned-auction tuples are min(1)) — so the fabrication was indistinguishable
    -- from a real observation. A nil band is never legitimate in a decodable tuple:
    -- Blizzard concatenates it unguarded into AUCTION_TIME_LEFT..timeLeft.
    local band = tonumber(timeLeft)
    if not band or band < 0 or band > 4 or band ~= math.floor(band) then return nil end
    -- quality (wire 0..8) is descriptive detail rather than identity, so degrade the
    -- FIELD instead of losing a real listing.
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

-- Builds before this one keyed db.global.bmah by the DISPLAY realm. On a realm
-- whose display and normalized names differ ("Area 52" vs "Area52") an upgraded
-- install therefore arrives holding "US/Area 52" while every new capture writes
-- "US/Area52", and nothing reconciles them. Two silent consequences: the
-- empty-read guard below consults only the new key, so it cannot see the prior
-- non-empty snapshot and the first zero-item update after the upgrade stores a
-- false empty; and the desktop keys its upload watermark by the map key, so the
-- two entries look like two separate markets.
--
-- Migrate at the point of use, which is the only place the live client can
-- normalize a realm name, and ONLY for the realm we are standing on: normalizing
-- another realm's display name needs THAT realm's client, which this session does
-- not have. Other realms' legacy keys are left to age out through PruneBmahKeys.
-- They are inert in the meantime — the desktop reads the region/realm FIELDS, not
-- the key, so a stale entry uploads as a duplicate observation the server dedupes —
-- and BMAH_MAX_KEYS bounds how many can accumulate.
-- Takes `self` rather than reading the file upvalue, like every identity read in the
-- handler that calls it: the display realm this key is built from has to come from the
-- same object the region and the normalized realm came from, or a migration decides
-- which snapshot survives on an identity half of it never asked about.
local function migrateLegacyRealmKey(self, bmah, region, key)
    local legacyKey = region .. "/" .. self:GetRealmDisplayName()
    -- On a realm whose two names match, the legacy key IS the current key. There is
    -- nothing to migrate, and deleting it would throw the snapshot away.
    if legacyKey == key then return end
    local legacy = bmah[legacyKey]
    if type(legacy) ~= "table" then return end
    -- Both present means a capture already ran on the new key since the upgrade:
    -- keep the more recent observation. scannedAt is the envelope's own timestamp;
    -- a missing or corrupt one sorts oldest, and an absent current record sorts
    -- below even that so a rename always wins.
    --
    -- Through BBB.NormalizeStamp (Collectors.lua), never a bare `tonumber(…) or 0`:
    -- both values come straight off disk, `tonumber` hands `0/0` and `1/0` back
    -- unchanged, and each breaks this comparison in its own direction. An infinity is
    -- greater than every real stamp, so an undatable legacy record won outright and
    -- overwrote a genuinely newer capture. A NaN answers false in both directions, so
    -- it lost even to the -1 sentinel — and the delete two lines down then ran anyway,
    -- which is not "the newer record wins" but the legacy snapshot destroyed. Sorting
    -- the whole non-finite set to the oldest position puts an undatable record exactly
    -- where the two printers and the two pruners over these tables already put it, and
    -- oldest still beats absent, which is all the sentinel ever meant.
    local legacyAt = BBB.NormalizeStamp(legacy, "scannedAt")
    local current = bmah[key]
    local currentAt = type(current) == "table"
        and BBB.NormalizeStamp(current, "scannedAt") or -1
    if legacyAt > currentAt then bmah[key] = legacy end
    bmah[legacyKey] = nil
end

-- Feed the public item-name index from the listings this update decoded, so a Black
-- Market item resolves to a name (and a vendor sell price) on the desktop instead of
-- a bare id. This lane is the one whose stock is routinely obtainable NOWHERE else —
-- removed mounts, TCG loot, retired transmog — so until this existed such an item was
-- unresolvable by construction: it is never held, never hovered outside this frame,
-- and never on a Classic browse scan.
--
-- ID-ONLY, like every other caller (Tooltip, Inventory, OwnedAuctions, Scanner), and
-- NOT cell 10's `name`. Scanner.lua removed exactly that read and says why: a supplied
-- name is AUTHORITATIVE in RecordItemName and refreshes the id on every repeat, while
-- an auction row's name is the AUCTION's display name — a caged pet carries its
-- species name under the shared cage item id — so whichever row was read last won an
-- entry the desktop reads as one string per id. Deferring to the lookup also fills the
-- vendor sell price a supplied name skips, and is EXPECTED to resolve on the same
-- read: the frame is displaying that name, and Blizzard's own panel treats a nil one
-- as "not available yet". That is an inference about the live client, not a fact this
-- repo establishes — `GetItemInfoByIndex`'s relationship to the item cache is
-- documented nowhere, and the harness drives the two through separate knobs — so the
-- FAIL-SOFT path is what carries the case where it does not hold: an id that resolves
-- nothing records nothing (no bucket, no half-entry, no raise) and re-pays one lookup
-- on the next update, which the frame re-fires on every bid, so it converges as the
-- async cache fills. Pinned by
-- an_uncached_black_market_item_records_nothing_and_converges_later.
--
-- One lookup per UNIQUE id, never per row: one item can hold several listings, and
-- this runs on every BLACK_MARKET_ITEM_UPDATE, which re-fires as other players bid.
-- Guarded on the method the way Inventory's and OwnedAuctions' call sites are, so a
-- raw-repo build without Names.lua still captures listings.
--
-- It adds no consent check of its own, exactly like those four siblings: the index is
-- local-only public game data with no upload lane, and the rows exist at all only
-- because the capture the player consented to read them — the same relationship the
-- browse-scan feed has to a consented scan.
local function recordListingNames(self, listings)
    -- CALLABILITY, not presence (#308). A truthy non-function passes an `if` and then
    -- raises at the call, and this whole feed runs ABOVE the envelope write below — so
    -- the raise costs the market snapshot, not just the names, inside a safecall that
    -- swallows it. `AppData.lua` is desktop-written and executes as ordinary addon Lua,
    -- which is where such a value comes from.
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
    -- CAPTURE FIRST, the frame's own event LAST and pcall'd. RegisterEvent RAISES on
    -- an event the client does not publish and AceAddon's safecall protects the
    -- CALLER rather than the remaining steps, so registration order decides what a
    -- retirement costs — and this pair had the risk inverted onto the handler that
    -- actually captures. OwnedAuctions.lua states the same rule from the other side
    -- (it was this file's collection that an unconditional registration took down),
    -- and Core.lua's NEUTRAL_FACTION_SELECT_RESULT is the same pcall shape.
    --
    -- BLACK_MARKET_OPEN is the frame-tied half and the plausible retirement: this
    -- file already records at OnBlackMarketItemUpdate's foot that retail drives the
    -- Black Market through PlayerInteractionFrameManager and no longer references
    -- that event anywhere. Its loss is TOLERABLE for the reason recorded there — the
    -- frame's own OnShow calls RequestItems, so BLACK_MARKET_ITEM_UPDATE still
    -- arrives — which is exactly why it is the one that may fail. Losing the capture
    -- handler instead would be a silent, total outage of the lane.
    self:RegisterEvent("BLACK_MARKET_ITEM_UPDATE", "OnBlackMarketItemUpdate")
    pcall(self.RegisterEvent, self, "BLACK_MARKET_OPEN", "OnBlackMarketOpen")
end

-- THE NAMESPACE'S TYPE, not its truthiness — the other half of the rule
-- recordListingNames states above it. Testing the global for truthiness and then
-- indexing it short-circuits on nil and false alone, so a
-- function, a number or a boolean left there by a co-resident addon reached the
-- index and RAISED inside a safecalled handler that swallows it: the lane went
-- silent with no error and no chat line while the desktop kept reporting a healthy
-- sync. The lane arms only on a client that publishes the namespace
-- (InitBlackMarket), so the shape this reaches is a mid-session replacement.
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
    -- Through BBB.ClientCall, never a truthiness probe (A4-16, the #308 rule): a truthy
    -- non-function a co-resident addon leaves on the member was CALLED and raised
    -- inside this safecalled handler, silencing the lane. An unreadable count, and one
    -- that is not a finite non-negative number, reads as zero listings.
    local num = tonumber(BBB.ClientCall(C.GetNumItems)) or 0
    if num ~= num or num < 0 or num >= math.huge then num = 0 end
    num = math.floor(num)
    -- Read the cap the way PruneBmahKeys reads BMAH_MAX_KEYS. `BBB.BMAH_MAX_LISTINGS
    -- = BBB.BMAH_MAX_LISTINGS or 50` runs at this file's LOAD, and AppData.lua —
    -- desktop-written, executed as ordinary addon Lua — loads after it in every TOC
    -- that carries it, so a later assignment survives that default. A non-numeric
    -- one made the loop bound throw inside a safecalled handler that swallows it:
    -- the lane would stop with no error and no chat line while the desktop kept
    -- reporting a healthy sync.
    local cap = BBB.StoredBound(BBB.BMAH_MAX_LISTINGS, 50)
    local seen = {}
    local listings = {}
    -- The `#listings >= cap` break below is not a bound on the WALK: it never
    -- advances when rows fail to decode, so a bogus count drove that many
    -- GetItemInfoByIndex calls per event — and the event re-fires on every bid.
    -- Real counts are in the tens, and an index past the cap can only contribute a
    -- row that gets dropped, so clamp the walk while keeping the raw `num` for the
    -- decode-mismatch message, which must still name the count the client reported.
    --
    -- Feature-detected like its three siblings in this file — RequestItems above,
    -- GetNumItems on the line that reads `num`, GetHotItem below — and it was the only
    -- one that was not. A client publishing C_BlackMarket with GetNumItems but a
    -- renamed or removed GetItemInfoByIndex made `walk` positive and the first
    -- iteration raise `attempt to call a nil value` inside the safecalled
    -- BLACK_MARKET_ITEM_UPDATE handler, which swallows it: the lane stopped with no
    -- error, no chat line, and /bbb bmah kept rendering the last snapshot — the exact
    -- silent outage the decode-mismatch report below exists to make loud. Walking zero
    -- rows instead routes it straight into that report, which is what a client
    -- advertising listings nobody can read IS. Each row is read through
    -- BBB.ClientCallAll too, so a getter that raises costs that row, not the handler.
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
    -- "Nothing was there" and "nothing survived decoding" must never serialize to
    -- the same payload. The client reporting N > 0 items while every single row is
    -- rejected is a TUPLE-SHAPE failure — Blizzard reordering GetItemInfoByIndex's
    -- 17 returns shifts `link` into the marketID position, so every row fails the
    -- first guard. Writing the snapshot anyway records a genuine observation of an
    -- EMPTY Black Market, uploads it, and repeats forever: /bbb bmah would report
    -- "1 snapshot, 0 listings" while the frame in front of the player shows items.
    -- Refuse the write instead, and say so once — the capture path is otherwise
    -- deliberately silent because this event re-fires continuously.
    if num > 0 and #listings == 0 then
        if not self._bmahDecodeWarned then
            self._bmahDecodeWarned = true
            -- Through the locale table like every other chat line: the capture path
            -- is otherwise deliberately silent, so this sentence is the only account
            -- a player gets of a tuple-shape failure, and it was the one such
            -- sentence a translation could not reach.
            self:Print(BBB.FormatLabel("CMD_BMAH_DECODE_FAILED",
                "the Black Market reported %d listings but none could be read —"
                .. " nothing was stored.", num))
        end
        return
    end
    -- The hot item comes from a separate getter, and on a real visit it is normally
    -- one of the auctions the indexed list already returned (Blizzard's own
    -- BlackMarketFrame_UpdateHotItem reads GetHotItem for its panel). `seen` used to
    -- record presence only, so the collision was resolved by DISCARDING the hot
    -- variant — and the surviving listed row keeps hot = false, which nothing ever
    -- back-fills. The result was a `hot` column that was false on every uploaded row
    -- forever. When the duplicate carries information the survivor lacks, merge into
    -- the survivor instead of dropping it.
    --
    -- Gated on `num > 0`, because the merge runs BEFORE the empty-read guard below
    -- and that guard tests the POST-merge count. An update whose indexed read
    -- produced nothing — an empty list, or a nil GetNumItems, which Blizzard's own
    -- BlackMarketFrame_OnEvent guards for twice — while GetHotItem still answered
    -- therefore stored a ONE-listing snapshot, with a newer scannedAt, over a full
    -- one. An auction set with no auctions has no hot auction, so a hot row from
    -- such a read manufactures an observation nobody made; Blizzard's own
    -- UpdateHotItem never hides a shown panel, so hot state really can outlive the
    -- list it came from. This also protects the no-prior-snapshot case, which
    -- gating the guard alone would not.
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

    -- Above the identity bails below, and after the hot merge so the highlighted
    -- listing is included: those bails refuse the ENVELOPE, which is an upload record
    -- about a market and needs a realm and a date, while a name is public game data
    -- about an item the player is looking at. The tooltip feed records one with no
    -- envelope at all.
    --
    -- It is BELOW the decode-mismatch bail, though, so an update where the client
    -- reported listings and NONE of them decoded records nothing here either — that
    -- bail RETURNS, so this line is not merely skipped over but unreached, and there
    -- would be no id to record anyway. A test that drives only refused rows therefore
    -- never reaches this call and can say nothing about it; the never-decode test
    -- carries one decodable row for exactly that reason.
    recordListingNames(self, listings)

    -- Fail closed on realm identity, exactly as on region: the realm names the
    -- market this snapshot describes, and an unresolved one would key and upload
    -- under a realm the ingest service cannot map.
    local normalizedRealm = self:GetUploadRealmName()
    if not normalizedRealm then return end
    -- An envelope with no honest timestamp is not stored: the wire requires a
    -- positive integer and the desktop skips the WHOLE record on a non-positive
    -- scannedAt, so an `or 0` fallback silently deleted this realm's snapshot from
    -- the lane instead of failing loudly.
    local scannedAt = self:ServerNow()
    if not scannedAt then return end
    -- GlobalTable, not `or {}`: a truthy non-table scalar from a hand-edited or
    -- partially recovered SavedVariables survives `or`, and the write below then
    -- throws inside a safecalled event handler that swallows it.
    local bmah = self:GlobalTable("bmah")
    if not bmah then return end
    -- Keyed by the NORMALIZED realm, like every character key. The display name was
    -- unstable: GetRealmDisplayName falls back to the normalized form when the
    -- GetRealmName global is unavailable, so one realm could key two different ways
    -- across sessions and accumulate two snapshots of the same market. The `realm`
    -- FIELD below stays the display name — that is what the desktop reads and
    -- uploads; the key is addon-internal.
    local key = region .. "/" .. normalizedRealm
    -- Before anything READS bmah[key]: an upgraded install's snapshot for this realm
    -- is still filed under the old display-name key, and the guard below would miss
    -- it (see migrateLegacyRealmKey).
    migrateLegacyRealmKey(self, bmah, region, key)
    -- "The market is empty" and "the market is not readable yet" arrive as the same
    -- zero-item event: BLACK_MARKET_ITEM_UPDATE can fire before RequestItems' answer
    -- lands, and again after the client clears the list. Recording the empty one
    -- WINS downstream — it carries a newer scannedAt — and tells the server this
    -- realm's Black Market is empty. A first-ever empty observation is still
    -- recorded, which is what an unstocked realm looks like and what
    -- empty_bmah_records_valid_observation pins.
    --
    -- But an emptied market is a REAL, designed state, not only a transient: BMAH
    -- listings run for a day, the supply is per-realm, Blizzard ships a
    -- BLACK_MARKET_NO_ITEMS panel for it, and docs/ingest-service-spec.md calls an
    -- empty listing set a valid observation. Suppressing on "a non-empty prior
    -- exists" alone — with no age or corroboration bound — therefore froze such a
    -- realm on a stale count forever, since nothing but key eviction or a market
    -- revocation ever clears the prior. Require BOTH kinds of evidence before an
    -- empty may replace a stocked snapshot:
    --   * corroboration — two CONSECUTIVE empty reads, SEPARATED by at least
    --     BMAH_EMPTY_MIN_SEPARATION. Consecutiveness alone was not enough: ONE quick
    --     open-then-close produces two empty reads about a second apart with no
    --     stocked read between them to break the streak, so a single short visit
    --     could satisfy it and fabricate an empty market over a day-old stocked
    --     snapshot. The separation is what makes the pair two OBSERVATIONS rather
    --     than the two ends of one frame event, so the streak records WHEN its first
    --     empty read happened and not merely how many there have been. That covers a
    --     streak's FIRST pair; BMAH_EMPTY_MIN_SEPARATION states which case an aged
    --     streak still admits and why nothing available here closes it.
    --   * staleness — the stocked reading must be older than the suppression window
    -- The streak is session-local (an addon-object field, like _bmahDecodeWarned)
    -- and never persisted: it is evidence about THIS session's reads, and a
    -- persisted one would let a single empty read from a past session combine with
    -- a single one from today. It is keyed by market key and bounded by the number
    -- of markets one session can visit.
    --
    -- Deliberately NOT a per-visit flag set on BLACK_MARKET_OPEN: Retail's UI drives
    -- the frame through PlayerInteractionFrameManager and no longer references that
    -- event anywhere, so its liveness there cannot be established from source and
    -- only a live client can settle it. Nothing here may depend on it — capture
    -- itself does not, since BLACK_MARKET_ITEM_UPDATE is what the frame's own
    -- OnShow -> RequestItems triggers on both flavors.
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
            -- A clock that moved BACKWARDS since the first empty read fails both
            -- elapsed tests and suppresses, which is the safe direction: the cost is
            -- one more visit before a real empty is recorded, against overwriting a
            -- stocked snapshot on evidence the addon cannot date.
            --
            -- The prior's own stamp goes through BBB.NormalizeStamp for the reason
            -- the migration above does, and this site is where the bare form did the
            -- most damage: `now - (1/0)` is -inf, which is below every window
            -- forever, so a stocked snapshot carrying one corrupt cell could never be
            -- aged out by ANY empty observation — the exact "froze such a realm on a
            -- stale count forever" failure the corroboration rule below was written
            -- to end. Normalized to the oldest position instead, an undatable prior
            -- is replaceable once the two empty reads corroborate each other, which
            -- is the only evidence this decision ever really rested on.
            if streak.n < 2
                or (scannedAt - streak.firstAt) < separation
                or (scannedAt - BBB.NormalizeStamp(prior, "scannedAt")) < window then
                return
            end
        end
    else
        streaks[key] = nil
    end
    -- Through `self`, like the region, the normalized realm, the consent gate and the
    -- generation above it: this envelope's identity is answered by ONE object. The
    -- namespace statics beside them (BBB.version, BBB.SV_SCHEMA) stay on BBB, since
    -- they describe the addon rather than the market in front of it.
    local realm = self:GetRealmDisplayName()
    -- What the client ADVERTISED, beside the rows that survived decoding. Without it a
    -- snapshot that read 8 of 12 listings was byte-identical to a market that really
    -- holds 8: bmahRow drops a row for five separate reasons and the walk breaks
    -- silently at the cap, while only the ALL-fail case ever spoke (the decode-mismatch
    -- line above). Both sibling lanes already declare partiality this way —
    -- OwnedAuctions writes listingsTotal/truncated, Mail writes truncated — and this
    -- was the one that never got it.
    --
    -- OMITTED, never fabricated, when the client's own count is unusable: `num` is
    -- `tonumber(...) or 0` off a client call, so it can be NaN or an infinity, and a
    -- stored 0 beside real rows would read as a shortfall that never happened. Whole
    -- and non-negative for the same reason AuctionCompletenessText holds its own total
    -- to that shape — "%d of %d" truncates a float into a confident wrong number.
    local advertised = (num == num and num >= 0 and num < math.huge
        and num == math.floor(num)) and num or nil
    bmah[key] = {
        region = region,
        realm = realm,
        gameVersion = self:GetGameVersion(), -- pool slug: 'retail' | 'mists'
        -- Which ADDON build produced this snapshot (#143), matching the level
        -- Scanner.lua stamps it on a scan export. Helpers that predate the field
        -- ignore it: the reader pulls keys by name, so an unread key is inert.
        addonVersion = BBB.version,
        -- On-disk shape version (see Constants.lua), a NAMED field for the same
        -- reason: the 11-cell listing tuples are read with an exact-length parser.
        svSchema = BBB.SV_SCHEMA,
        collectionGeneration = self:CollectionGeneration(),
        scannedAt = scannedAt,
        listings = listings,
        -- LOCAL-ONLY, exactly as `unattributable` is on the owned-auction record. The
        -- accepting `BmahReport` is `.strict()`, so an undeclared field 400s the whole
        -- chunk; the desktop's parse layer reads envelope keys BY NAME, so an unread
        -- key is inert there — the property `addonVersion` above already relies on,
        -- and the reason this needs no SV_SCHEMA bump (no tuple arity moved).
        listingsTotal = advertised,
        -- Counted AFTER the hot-item merge, so a highlighted row the indexed walk
        -- missed is not reported as a shortfall. True at exactly the cap, where
        -- nothing need have been dropped, under the rule OwnedAuctions states: over-
        -- declaring a slice costs a reader little, under-declaring one costs the truth.
        truncated = (#listings >= cap)
            or (advertised ~= nil and #listings < advertised),
    }
    -- This table was the only one with no eviction path at all: listings are capped
    -- per market key, the KEY SET was not, and nothing but an explicit market
    -- revocation ever removed one.
    self:PruneBmahKeys(key)
    -- ONE LINE PER MARKET KEY PER SESSION, and the cadence is the whole point.
    --
    -- This capture used to be silent by design, on the reasoning that
    -- BLACK_MARKET_ITEM_UPDATE re-fires continuously while the frame stays open
    -- (live currBid/numBids as other players bid) so printing here would nag the
    -- player on every refresh. That reasoning is correct about PER-EVENT printing and
    -- was measured against nothing else — no cheaper cadence was tried — so the lane
    -- spoke to the player only when it BROKE (the decode-failure line above), while
    -- its success was invisible unless they already knew an undocumented subcommand.
    -- On Retail that was the whole story: no auction panel ships there either.
    --
    -- Budgeted on an addon-object table keyed by market key, exactly like
    -- `_bmahDecodeWarned` beside it, so the worst case is one line per market visited
    -- in a session (realistically one or two) and a re-fire costs nothing. NOT keyed
    -- on BLACK_MARKET_OPEN: this file records twenty lines above that Retail drives
    -- the frame through PlayerInteractionFrameManager and that event's liveness there
    -- cannot be established from source. A session budget sidesteps the question
    -- entirely rather than resting on it.
    --
    -- After the write and the prune, so the line describes a snapshot that is really
    -- on the table — every earlier refusal in this function has already returned.
    --
    -- The budget records WHAT was announced, not merely that something was: on a
    -- realm with no prior snapshot the pre-answer zero-item event is written and
    -- announced ("0 listings recorded"), and a boolean budget then silenced the
    -- real stocked capture landing a second later — the only confirmation that
    -- session ever showed was the provisional one. A stocked capture corrects an
    -- "empty" line exactly once; the correction only ever upgrades.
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
        -- The sync tail, feature-detected like every other Core formatter the
        -- collectors render: SavedVariables reach disk on /reload, logout and quit
        -- and at no other moment, so a confirmation without it is the true statement
        -- that leads a player to look for their data in the desktop app too early.
        local hint = (self.SyncHintText and self:SyncHintText()) or ""
        -- TRIMMED, because the empty hint is a real state: this file ships in
        -- _Mainline/_Mists and the feature-detect above is the honest admission that
        -- Core's formatter may be absent, and the template's trailing " %s" then
        -- leaves the sentence ending in a space. A trailing space is invisible in
        -- chat and visible the moment anyone copies the line into a bug report — and
        -- the sibling surface (Collectors' PrintSyncHint) already refuses to print
        -- an absent hint at all rather than printing a blank for it.
        --
        -- Trimmed AFTER the format rather than composed by hand, so the "%s" stays a
        -- conversion the translation may move: an instruction-first wording keeps
        -- working, and only the whitespace around it is normalized.
        local text = BBB.FormatLabel("CMD_BMAH_CAPTURED",
            "Black Market: %s recorded for %s. %s", phrase, key, hint)
        self:Print((text:gsub("%s+$", "")))
    end
end
