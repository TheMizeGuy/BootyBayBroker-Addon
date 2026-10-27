-- OwnedAuctions.lua — captures the character's own auction listings into
-- entry.auctions, replaced wholesale each capture. Two paths, one predicate
-- (useLegacyOwnedApi) choosing both the query and its completion event:
--   modern: C_AuctionHouse.QueryOwnedAuctions -> OWNED_AUCTIONS_UPDATED -> GetOwnedAuctions
--   legacy: GetOwnerAuctionItems -> AUCTION_OWNED_LIST_UPDATE -> GetAuctionItemInfo("owner")
-- A row is {itemId, quantity, buyoutCopper, bidCopper, timeLeftBand 1..4, status 0|1}.
-- `at`, `listingsTotal` and `truncated` cross the wire (protocol.rs AuctionCapture), whose
-- schema is strict: an undeclared field rejects the whole chunk.

local _, BBB = ...

BBB.OWNED_AUCTIONS_MAX = BBB.OWNED_AUCTIONS_MAX or 500

-- Seconds a completed owner-list capture suppresses further re-reads (see coalesce).
BBB.OWNED_AUCTIONS_DEBOUNCE = BBB.OWNED_AUCTIONS_DEBOUNCE or 2

-- How many "results still assembling" reads one visit may refuse before reading anyway,
-- on either arm (the modern readiness predicate, the legacy hasAllInfo): a "not yet" that
-- never ends would otherwise silence the lane. Not a paging budget.
BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX = BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX or 3

local function clampBand(v)
    v = tonumber(v) or 1
    -- A nil or out-of-range band becomes 1: the wire has no "unknown" (1..4), and keeping
    -- a real listing beats dropping it. Both readers pin a sold row to 1 as well.
    if v < 1 then return 1 elseif v > 4 then return 4 else return v end
end

-- AuctionEntryTuple[6] is 0 | 1; the desktop drops any other value.
local function clampStatus(v)
    return (tonumber(v) == 1) and 1 or 0
end

-- A count the client answered with, as a finite non-negative integer, else nil ("the
-- client did not answer"): NaN, a negative, an infinity or a fraction corrupts a walk.
local function ownedCount(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

-- A Copper cell: a non-negative safe integer, 0 meaning no bid. Anything else (NaN and the
-- infinities included) degrades to 0, keeping the row; a non-finite value would serialize
-- into SavedVariables unreadably.
local function ownedCopper(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge then return 0 end
    if n >= 2 ^ 53 or n ~= math.floor(n) then return 0 end
    return n
end

-- One member of the modern auction namespace, type-tested before it indexes, so a value
-- another addon left on C_AuctionHouse cannot raise.
local function auctionHouseMember(member)
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    local value = ns[member]
    if type(value) ~= "function" then return nil end
    return value
end

-- The bands' edges (30 min, 2 h, 12 h), for a client that states seconds but publishes no
-- GetTimeLeftBandInfo.
local OWNED_BAND_EDGES_SECONDS = { 30 * 60, 2 * 60 * 60, 12 * 60 * 60 }

-- The 1..4 time-left band of one modern OwnedAuctionInfo, or nil, shared with
-- AHCancel.lua so the two agree. Seconds first and the band only as a fallback, as
-- Blizzard's own owned-list column reads them (the band alone put every listing on a
-- Forever client at band 1); seconds are placed by the client's band edges where it
-- publishes them. A sold row answers nil: its seconds count down to the mail.
function BBB.OwnedAuctionTimeLeftBand(info)
    if type(info) ~= "table" then return nil end
    if tonumber(info.status) == 1 then return nil end
    local seconds = tonumber(info.timeLeftSeconds)
    if seconds ~= nil and seconds == seconds and seconds >= 0 and seconds < math.huge then
        local edges = auctionHouseMember("GetTimeLeftBandInfo")
        if edges ~= nil then
            for band = 0, 3 do
                local ok, low, high = pcall(edges, band)
                low, high = tonumber(low), tonumber(high)
                if ok and low and high and seconds >= low and seconds <= high then
                    return band + 1
                end
            end
        end
        for index, edge in ipairs(OWNED_BAND_EDGES_SECONDS) do
            if seconds < edge then return index end
        end
        return #OWNED_BAND_EDGES_SECONDS + 1
    end
    -- Enum.AuctionHouseTimeLeftBand is 0..3; the wire's scale is 1..4.
    local band = tonumber(info.timeLeft)
    if band == nil or band ~= math.floor(band) or band < 0 or band > 3 then return nil end
    return band + 1
end

-- The stack total of one modern OwnedAuctionInfo holding `quantity` units, shared by every
-- modern owned-list reader. On the modern house buyoutAmount is a unit price (a commodity
-- states one unit; an item listing holds one unit), so the total is unit price times
-- quantity. A money cell by ownedCopper's rule.
function BBB.OwnedAuctionStackTotal(info, quantity)
    if type(info) ~= "table" then return 0 end
    local count = ownedCount(quantity)
    if not count then return 0 end
    return ownedCopper(ownedCopper(info.buyoutAmount) * count)
end

-- The hour where the Long band ends, which the words for bands 3 and 4 name: 8 on Classic
-- Era, 12 on TBC, Mists and the modern house. Asked of the client: the modern house's
-- GetTimeLeftBandInfo(Long) edge, or the legacy AUCTION_TIME_LEFT4_DETAIL string (one
-- number in every locale). The generation picks the source, not namespace presence.
function BBB.AuctionLongBandEdgeHours()
    local fallback = OWNED_BAND_EDGES_SECONDS[3] / 3600
    local generation = nil
    if type(BBB.AuctionGeneration) == "function" then
        local ok, answer = pcall(BBB.AuctionGeneration, BBB)
        if ok then generation = answer end
    end
    if generation == "modern" then
        local edges = auctionHouseMember("GetTimeLeftBandInfo")
        if edges ~= nil then
            -- Enum.AuctionHouseTimeLeftBand.Long is 2.
            local ok, _, high = pcall(edges, 2)
            high = ok and tonumber(high) or nil
            if high and high > 2 * 60 * 60 and high < math.huge then
                return math.floor(high / 3600 + 0.5)
            end
        end
        return fallback
    end
    local detail = _G.AUCTION_TIME_LEFT4_DETAIL
    if type(detail) == "string" then
        local hours = tonumber(detail:match("%d+"))
        if hours and hours > 2 and hours <= 48 then return hours end
    end
    return fallback
end

-- Which owned-auction API this realm uses. IsUsingLegacyAuctionClient is Blizzard's own
-- discriminator (UIParent loads its auction UI by it); presence proves nothing, since
-- C_AuctionHouse is exported on Classic builds running the legacy house. pcall'd.
local function useLegacyOwnedApi()
    local probe = _G.IsUsingLegacyAuctionClient
    if type(probe) == "function" then
        local ok, isLegacy = pcall(probe)
        if ok then return isLegacy and true or false end
    end
    -- No predicate: Retail has had no legacy auction API since 8.3.0; elsewhere the legacy
    -- owner-list call's presence decides.
    if BBB.IS_RETAIL then return false end
    return _G.GetOwnerAuctionItems ~= nil
end

-- Blizzard's own auction frame per generation: the owner-list getters answer only while
-- it is up, so the frame is the readability signal (Scanner owns AUCTION_HOUSE_CLOSED, and
-- AceEvent binds one handler per event).
local AUCTION_FRAMES = { "AuctionHouseFrame", "AuctionFrame" }

-- true = open, false = closed, nil = no recognised frame ("cannot tell", never "closed").
local function auctionHouseVisible()
    for _, name in ipairs(AUCTION_FRAMES) do
        local frame = _G[name]
        if type(frame) == "table" and type(frame.IsShown) == "function" then
            local ok, shown = pcall(frame.IsShown, frame)
            if ok then return shown and true or false end
        end
    end
    return nil
end

-- ── Burst coalescing ────────────────────────────────────────────────────────
-- The owner-list events re-fire on every post, cancel, buyout and expiry, each a full
-- N-row re-read. The list is readable only while the frame is open, so the capture runs
-- on the leading edge and suppresses the rest of the burst; one trailing re-read catches
-- dropped events. An empty read against a shut frame is refused on both edges.
local suppressing = false
local droppedDuringWindow = false
-- The readers walk and store; requeryOwnedAuctions only asks the server. Within a window,
-- `windowCaptured` says a reader has run and `pendingRead` holds the strongest dropped one.
local windowCaptured = false
local pendingRead = nil
-- Bumped on every reset and captured by each trailing timer: C_Timer.After cannot be
-- cancelled, so a stale timer must not touch the next visit's window.
local coalesceGeneration = 0
-- Readiness refusals this visit (the modern arm's gate).
local pendingSkips = 0
-- The legacy arm's twin (hasAllInfo refusals), on its own counter.
local incompleteSkips = 0
-- One fault report per session: a client that throws on a row throws on every re-read.
local readFaultReported = false

-- Everything that means "mid-visit", cleared together.
local function resetCoalescer()
    suppressing = false
    droppedDuringWindow = false
    windowCaptured = false
    pendingRead = nil
    pendingSkips = 0
    incompleteSkips = 0
    coalesceGeneration = coalesceGeneration + 1
end

-- Run a read without letting a throw escape or latch the window: one throwing row must not
-- cost the rest of the visit.
local function protectedRead(self, read, trailing)
    local ok, err = pcall(read, self, trailing)
    if not ok and not readFaultReported then
        readFaultReported = true
        -- `self`, not the BBB upvalue (they coincide only because Core registers BBB as
        -- the AceAddon object), and a next action for the player.
        self:Print(BBB.FormatLabel("CMD_FAULT_OWNER_READ",
            "Owner list read failed (reported once): %s", tostring(err))
            .. BBB.LocaleLabel("CMD_FAULT_REPORT",
                " — please report it at bootybaybroker.com."))
    end
    return ok
end

-- `capturing` says whether `read` is one of the two readers rather than the re-query.
local function coalesce(self, read, capturing)
    if suppressing then
        -- A window the re-query opened has read nothing, so the first reader inside it
        -- becomes the leading edge; deferring it would lose the capture if the frame
        -- closed within the window.
        if capturing and not windowCaptured then
            windowCaptured = true
            protectedRead(self, read, false)
            return
        end
        droppedDuringWindow = true
        -- A read supersedes a queued re-query.
        if capturing then pendingRead = read end
        return
    end
    suppressing = true
    droppedDuringWindow = false
    windowCaptured = capturing and true or false
    pendingRead = nil
    local generation = coalesceGeneration
    protectedRead(self, read, false)
    -- The shipped window when unreadable, never 0 (which removes the debounce); an
    -- explicit 0 means no debounce.
    local delay = BBB.StoredBound(BBB.OWNED_AUCTIONS_DEBOUNCE, 2)
    if delay <= 0 then
        suppressing = false
        return
    end
    local scheduled = BBB.ClientAfter(delay, function()
        -- A stale timer owns none of this: its visit ended at a reset.
        if generation ~= coalesceGeneration then return end
        suppressing = false
        if droppedDuringWindow then
            droppedDuringWindow = false
            local trailingRead = pendingRead or read
            pendingRead = nil
            protectedRead(self, trailingRead, true)
        end
    end)
    -- No timer armed, no window: an unarmed timer would leave `suppressing` latched.
    if not scheduled then suppressing = false end
end

function BBB:InitOwnedAuctions()
    -- A fresh Init is not inside a visit, so no window may survive it.
    resetCoalescer()
    -- Priority 10, behind the scanner (0): the scanner's first query slot is
    -- time-critical, the owner list is not.
    self:AddEventListener("AUCTION_HOUSE_SHOW", "OnOwnedAuctionsShow", 10)
    -- Register only the chosen path's completion event, keyed off the same predicate:
    -- RegisterEvent raises on an event the client does not publish (Retail has no
    -- AUCTION_OWNED_LIST_UPDATE), inside OnEnable ahead of the Black Market wiring.
    -- _ownedApi records the API taken: "none" means this ran and found none (reportable),
    -- nil that it never ran.
    self._ownedApi = "none"
    if useLegacyOwnedApi() then
        if _G.GetOwnerAuctionItems then
            self._ownedApi = "legacy"
            self:RegisterEvent("AUCTION_OWNED_LIST_UPDATE", "OnOwnedAuctionsLegacyUpdate")
        end
    -- Through the shared member read, which cannot raise.
    elseif auctionHouseMember("QueryOwnedAuctions") then
        self._ownedApi = "modern"
        self:RegisterEvent("OWNED_AUCTIONS_UPDATED", "OnOwnedAuctionsModernUpdate")
        -- Without the scanner (Retail) the AUCTION_HOUSE_CLOSED slot is free, so the window
        -- closes deterministically; probed by the scanner's handler, not the flavor.
        if not self.OnAuctionHouseClosed then
            self:AddEventListener("AUCTION_HOUSE_CLOSED", "OnOwnedAuctionsClosed")
        end
        -- The client's own post and cancel events, a second way for a visit's changes to
        -- reach the ledger in case OWNED_AUCTIONS_UPDATED does not re-fire; through the
        -- coalescer they cost one query per burst. `AUCTION_CANCELED` is Blizzard's
        -- spelling. pcall'd separately: one unknown name must not cost the other.
        pcall(self.AddEventListener, self, "AUCTION_HOUSE_AUCTION_CREATED",
            "OnOwnedAuctionChanged")
        pcall(self.AddEventListener, self, "AUCTION_CANCELED", "OnOwnedAuctionChanged")
    end
end

-- Retail only, and only where nothing else claims the event — see InitOwnedAuctions.
function BBB:OnOwnedAuctionsClosed()
    resetCoalescer()
end

function BBB:OnOwnedAuctionsShow()
    -- A new visit ends the previous visit's window.
    resetCoalescer()
    if useLegacyOwnedApi() then
        if _G.GetOwnerAuctionItems then GetOwnerAuctionItems() end
    else
        local query = auctionHouseMember("QueryOwnedAuctions")
        if query then query({}) end
    end
end

-- Ask the client for the owner list again (modern only). Its own pcall: a declined query
-- loses nothing, so it is not reported as a read fault.
local function requeryOwnedAuctions()
    local query = auctionHouseMember("QueryOwnedAuctions")
    if type(query) ~= "function" then return end
    pcall(query, {})
end

-- A post or cancellation the client reported (modern). Through the coalescer, which
-- ranks callers: this one asks and stores nothing, so it can open a window but never own it.
function BBB:OnOwnedAuctionChanged()
    coalesce(self, requeryOwnedAuctions, false)
end

-- Feed the item-name index from a capture's rows, once per unique id, so an owned listing
-- resolves to a name on the desktop. Declared above both readers.
local function recordEntryNames(self, entries)
    -- Callability, not presence: a truthy non-function would raise and lose the capture.
    if type(self.RecordItemName) ~= "function" then return end
    local seen = {}
    for _, row in ipairs(entries) do
        local itemId = row[1]
        if itemId and not seen[itemId] then
            seen[itemId] = true
            self:RecordItemName(itemId)
        end
    end
end

-- Has the client finished assembling the owned result set? Absent or throwing reads as
-- ready: "not ready" forever would be a silent outage. Declared above readModern, which
-- records the answer.
local function ownedResultsReady()
    local probe = auctionHouseMember("HasFullOwnedAuctionResults")
    if type(probe) ~= "function" then return true end
    local ok, full = pcall(probe)
    return (not ok) or full ~= false
end

local function readModern(self, trailing)
    if auctionHouseMember("GetOwnedAuctions") == nil then return end
    -- Asked by the read itself: a trailing or forced read runs after the gate's answer.
    local ready = ownedResultsReady()
    -- The cap through StoredBound: AppData.lua loads after this file and can leave a
    -- non-numeric value.
    local cap = BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500)
    local list = C_AuctionHouse.GetOwnedAuctions() or {}
    local entries = {}
    for _, a in ipairs(list) do
        if #entries >= cap then break end
        -- A caged battle pet keys to the Pet Cage item (82800): the wire has one id cell.
        local itemId = a.itemKey and tonumber(a.itemKey.itemID)
        -- A zero or missing quantity (a lingering sold row) would fail the upload schema.
        local qty = tonumber(a.quantity)
        if itemId and itemId > 0 and qty and qty > 0 then
            entries[#entries + 1] = {
                itemId,
                qty,
                -- The stack total (OwnedAuctionStackTotal).
                BBB.OwnedAuctionStackTotal(a, qty),
                -- The current high bid for the whole stack, 0 when nobody has bid.
                ownedCopper(a.bidAmount),
                -- Seconds first; no band (a sold row included) is 1.
                clampBand(BBB.OwnedAuctionTimeLeftBand(a)),
                clampStatus(a.status),
            }
        end
    end
    recordEntryNames(self, entries)
    self:StoreOwnedAuctions("modern", entries, trailing, {
        -- A ledger total only while the client says the set is complete: a page count
        -- would override `truncated` in both completeness ladders, which prefer an exact
        -- covered total.
        listingsTotal = ready and #list or nil,
        truncated = (not ready) or (#entries >= cap),
    })
end

local function readLegacy(self, trailing)
    -- Both returns: the second is the server's total, recorded as `truncated` when it
    -- exceeds the readable batch (whether the owner batch caps is unsettled), never a
    -- reason to refuse the capture. A refused or non-count answer refuses the read
    -- instead: it would look exactly like a genuine empty ledger and store a phantom mass
    -- cancellation over a live one. Reported once per session.
    local countOk, rawNum, rawTotal = BBB.ClientCallAll(_G.GetNumAuctionItems, "owner")
    local num
    if countOk then num = ownedCount(rawNum) end
    if num == nil then
        if not self._ownedCountWarned then
            self._ownedCountWarned = true
            self:Print(BBB.FormatLabel("CMD_OWNED_COUNT_UNREADABLE",
                "The owner-list count could not be read. Nothing was stored."))
        end
        return
    end
    -- An unreadable total degrades to `num`, the only count there is.
    local total = ownedCount(rawTotal) or num
    -- The cap through StoredBound (see readModern).
    local cap = BBB.StoredBound(BBB.OWNED_AUCTIONS_MAX, 500)
    -- A bound on the walk itself: `#entries >= cap` never advances while rows are being
    -- dropped, so a bogus `num` would drive that many full reads per event. cap * 4 leaves
    -- room for refused rows; the raw counts stay for listingsTotal.
    local walk = math.min(num, cap * 4)
    local entries = {}
    local incomplete = false
    -- Rows neither source could name: counted, never folded into `incomplete` (which
    -- refuses the capture), or one unreadable row type would wedge the lane.
    local unattributable = nil
    for i = 1, walk do
        if #entries >= cap then break end
        -- name,texture,count,quality,canUse,level,levelColHeader,minBid,minIncrement,
        -- buyoutPrice,bidAmount,highBidder,bidderFullName,owner,ownerFullName,
        -- saleStatus,itemId,hasAllInfo, through ClientCallAll (the leading `_` is pcall's
        -- ok flag); a refusal yields nils and the row falls to the unattributable arm.
        local _, _, _, count, _, _, _, _, _, _, buyout, bid,
              _, _, _, _, saleStatus, apiItemId, hasAllInfo =
            BBB.ClientCallAll(_G.GetAuctionItemInfo, "owner", i)
        -- Return 17 is itemID in the signature with hasAllInfo at 18, and it decides
        -- correctness: a caged pet's link is a battlepet link the item pattern cannot
        -- read. The link parse is the fallback.
        local itemId = tonumber(apiItemId)
        if not (itemId and itemId > 0) then
            -- Through ClientCall: an unreadable link makes this row unattributable.
            local link = BBB.ClientCall(_G.GetAuctionItemLink, "owner", i)
            itemId = (type(link) == "string") and tonumber(link:match("item:(%d+)")) or nil
        end
        local status = clampStatus(saleStatus)
        -- GetAuctionItemTimeLeft is a band for an active row but the mail delivery
        -- countdown (seconds) for a sold one, as Blizzard's owner tab reads it, so only an
        -- active row asks; a sold row takes clampBand's 1, matching the modern reader.
        local band = nil
        if status == 0 then
            band = BBB.ClientCall(_G.GetAuctionItemTimeLeft, "owner", i)
        end
        count = tonumber(count)
        if hasAllInfo == false then
            -- The client has not resolved this row; skipping it would pass a partial list
            -- as complete.
            incomplete = true
        elseif itemId and itemId > 0 and count and count > 0 then
            entries[#entries + 1] = {
                itemId,
                count,
                ownedCopper(buyout),
                -- Return 11, the current high bid for the stack (0 with no bidder). The
                -- asking bid is not substituted: that would erase "nobody bid" versus "bid
                -- at the asking price", and the modern row has no minBid.
                ownedCopper(bid),
                clampBand(band), -- an active row's band is already 1..4
                status,
            }
        elseif not (itemId and itemId > 0) then
            unattributable = (unattributable or 0) + 1
        end
    end
    -- Keep the prior complete capture rather than store a partial read: the event
    -- re-fires as rows resolve. Bounded by OWNED_AUCTIONS_PENDING_SKIP_MAX per visit (a
    -- row that never resolves must not refuse every capture); past it, store what resolved
    -- as a slice. StoredBudget: an unreadable budget is 0.
    if incomplete then
        incompleteSkips = incompleteSkips + 1
        if incompleteSkips <= BBB.StoredBudget(BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX) then
            return
        end
    end
    -- Rows counted and none attributable is a tuple-shape failure, never "no auctions":
    -- declared a slice, which StoreOwnedAuctions refuses when empty. `num > 0` is what a
    -- genuine empty ledger clears.
    local unreadable = num > 0 and #entries == 0
    if unreadable and not self._ownedDecodeWarned then
        self._ownedDecodeWarned = true
        -- Once per session: otherwise the lane fails silently while the desktop syncs a
        -- stale snapshot.
        self:Print(BBB.FormatLabel("CMD_OWNED_DECODE_FAILED",
            "The owner list reported %d auctions but none"
            .. " could be read. Nothing was stored.", num))
    end
    recordEntryNames(self, entries)
    self:StoreOwnedAuctions("legacy", entries, trailing, {
        -- `total` stays on a forced read: it is still a ledger count, so the ladders
        -- render "stored of total".
        listingsTotal = total,
        -- A client advertising more rows than the walk visits makes these entries a slice.
        truncated = (total > num) or (num > walk) or (#entries >= cap) or incomplete
            or unreadable,
        unattributable = unattributable,
    })
end

function BBB:OnOwnedAuctionsModernUpdate()
    -- Gate before the coalescer: an event fired while the result set assembles would
    -- store a partial or empty ledger over a real one, and gating inside the read would
    -- spend the window on a read that stored nothing. Bounded per visit by
    -- OWNED_AUCTIONS_PENDING_SKIP_MAX; the forced read records no total and sets truncated.
    if not ownedResultsReady() then
        -- No paging request: no client publishes one for the owned list (only browse,
        -- commodity and item searches page). The next OWNED_AUCTIONS_UPDATED is the client's.
        pendingSkips = pendingSkips + 1
        if pendingSkips <= BBB.StoredBudget(BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX) then
            return
        end
    end
    coalesce(self, readModern, true)
end

function BBB:OnOwnedAuctionsLegacyUpdate()
    coalesce(self, readLegacy, true)
end

-- `stats` is optional {listingsTotal, truncated, unattributable} from the reader that
-- produced `entries`, in the shape ScanStore.lua's StoreExport already uses.
function BBB:StoreOwnedAuctions(api, entries, trailing, stats)
    -- A zero-row capture is either the player's last auction gone with the frame open
    -- (real data) or the frame shut and the list dropped (no answer, which would erase a
    -- live ledger). Refuse only the second, on a positive reading of "closed", either edge.
    if #entries == 0 and auctionHouseVisible() == false then return end
    -- Nor store an empty capture its reader declared a slice: that is no answer, and the
    -- completeness flags describe rows, they cannot restore them.
    if #entries == 0 and stats and stats.truncated then return end
    local entry = self:EnsureCharacterEntry()
    if not entry then return end
    entry.auctions = {
        api = api,
        entries = entries,
        -- When this block was observed (the record's capturedAt is re-stamped by other
        -- collectors); omitted without a clock rather than zeroed.
        at = self:ServerNow(),
        -- listingsTotal is what the client advertised; truncated says the rows are a slice
        -- (true at exactly OWNED_AUCTIONS_MAX, over-declaring on purpose).
        listingsTotal = stats and stats.listingsTotal or nil,
        truncated = stats and stats.truncated or false,
        -- Rows the client answered for and no source could name. Absent when none.
        unattributable = stats and stats.unattributable or nil,
    }
    -- Refresh the location record's auctions block where the ledger changes. Contained:
    -- a raise there must not cost the stored ledger.
    if type(self.OnLocationsOwnedAuctions) == "function" then
        pcall(self.OnLocationsOwnedAuctions, self)
    end
end
