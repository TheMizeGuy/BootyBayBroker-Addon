-- ReplicateScan.lua: the scan of a whole modern auction house through
-- `C_AuctionHouse.ReplicateItems`. One scan is a visit: it asks when the house opens, reads the
-- answer over many frames and stores it. Rules and reasons: docs/addon/scanning.md.

local _, BBB = ...

-- ScanSeal.lua takes this table off BBB once the last file has read it.
local shared = BBB._scanShared or {}
local records = shared.records

-- ── Bounds ──────────────────────────────────────────────────────────────────

-- The retry ends after this many passes in a row that resolved nothing. Rows still unresolved are a
-- hole in the snapshot.
local RESOLVE_IDLE_PASSES = 3

-- The longest the retry runs once the read is over: a client with nothing cached needs this long to
-- load a large house's items.
local RESOLVE_MAX_SECONDS = 60

-- `ITEM_DATA_LOAD_RESULT` usually resolves rows first; the timer covers a client that never sends
-- it.
local RESOLVE_TICK_SECONDS = 1

-- WoW Forever can send the list 1,024 listings at a time, with pauses of about a minute, and names
-- no total. So a count on an exact multiple may be a pause: it is asked again once a second, this
-- many times, and a list that still stands on one counts as cut short (`listUnproven`) and prices
-- nothing.
local LIST_BATCH = 1024
local LIST_SETTLE_CHECKS = 60

-- How long to wait for the server's answer, which may never come. The large houses of Retail and
-- WoW Forever answer more slowly. `late.readable` says which later answer is still read.
local ANSWER_DEADLINE_SECONDS = 120
local MODERN_ANSWER_DEADLINE_SECONDS = 300

-- After a dropped-message report, how long to wait for our own answer before asking again: the
-- report does not say which message was dropped, and a second request could replace the list during
-- the read.
local REPLICATE_RESEND_GRACE_SECONDS = 15

-- The server answers the whole account once in this time, across its characters and realms, and
-- ignores a request inside it without an error.
local REPLICATE_ALLOWANCE_SECONDS = 900

-- The event that says the message gate reopened may never come, so a waiting request also reads the
-- gate itself: once a second, and more slowly after this many reads.
local GATE_RECHECK_SECONDS = 1
local GATE_RECHECK_MAX = 30
local GATE_RECHECK_SLOW_SECONDS = 10

local floor = math.floor

-- The website's integer columns, and the largest whole number a Lua double is sure to hold exactly.
local INT4_MAX = 2147483647
local JS_SAFE_INTEGER_MAX = 9007199254740991

local function boundedInteger(value, minimum, maximum)
    if type(value) ~= "number" then return nil end
    local number = value
    if not number or number ~= number then return nil end
    if number < minimum or number > maximum then return nil end
    if number ~= floor(number) then return nil end
    return number
end

-- ── State ───────────────────────────────────────────────────────────────────

-- The visit in flight, or nil. A timer armed for an earlier `generation` does nothing.
local visit = nil
local generation = 0

local eventFrame = nil

-- This file heard the house open, and no close since.
local houseOpen = false

-- Markets whose scan was stored this session: the game writes saved data only at a reload or
-- logout. Emptied when the exports are withdrawn.
local unsavedKeys = {}

-- Tells our own request from another addon's in the hook on `ReplicateItems`.
local sendingOwn = false

-- Whole-market requests still owed an answer: another addon's, and ours. Either answer spends the
-- account's allowance, even after the visit gave up. Both are saved, since they outlive a /reload.
local foreignAsked = nil
local ownAsked = nil
local askedRestored = false

local replicateHooked = false

-- Set while a visit is being started again, so that it happens once.
local restart = { running = false }

local saidUnpriced = false

-- ── Reading the client without trusting it ──────────────────────────────────

-- MoP Classic ships both auction houses, so there the realm decides too.
local LANE_VERSIONS = { forever = true, retail = true, mists = true }

-- Asks the client which house the realm runs, never the edition alone. Anything but "modern"
-- refuses: a request spends the account's allowance whether or not the house answers.
local function replicateLaneSupported()
    local f = BBB.GetGameVersion
    if type(f) ~= "function" then return false end
    local ok, version = pcall(f, BBB)
    if not ok or not LANE_VERSIONS[version] then return false end
    -- A WoW Forever client whose build is not read yet also answers `retail`, so Retail needs its
    -- own proof.
    if version == "retail" then
        local own = BBB.RetailOwnScanMarket
        if type(own) ~= "function" or not shared.retail then return false end
        local read, market = pcall(own, BBB)
        if not read or market ~= true then return false end
    end
    local ladder = BBB.AuctionGeneration
    if type(ladder) ~= "function" then return false end
    local read, verdict = pcall(ladder, BBB)
    return read and verdict == "modern"
end

-- Indexing an absent namespace would raise before a caller's pcall.
local function houseCall(member)
    local house = rawget(_G, "C_AuctionHouse")
    if type(house) ~= "table" then return nil end
    local read, value = pcall(function() return house[member] end)
    if not read or type(value) ~= "function" then return nil end
    return value
end

local function retailOrForever()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

local function onForever()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and version == "forever"
end

local function answerDeadline()
    return retailOrForever() and MODERN_ANSWER_DEADLINE_SECONDS or ANSWER_DEADLINE_SECONDS
end

-- True, false, or nil where the client will not say. Callers take nil for open, or this client
-- could never scan.
local function throttleReady()
    local f = houseCall("IsThrottledMessageSystemReady")
    if not f then return nil end
    local ok, ready = pcall(f)
    if not ok then return nil end
    return BBB.PlainValue(ready) == true
end

local function answersTrue(method, ...)
    local f = BBB[method]
    if type(f) ~= "function" then return false end
    local ok, answer = pcall(f, BBB, ...)
    return ok and answer == true
end

-- Whether a scan here is filed as the goblin house's own market, `<Realm>-Neutral`: on WoW Forever,
-- where the house is read for certain, the desktop app takes such scans, and the scan is one that
-- is uploaded.
local function neutralHouseKeyed()
    if not replicateLaneSupported() then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if not ok or version ~= "forever" then return false end
    if not answersTrue("IsNeutralAuctionHouse") then return false end
    if not answersTrue("HelperNeutralHouseScans") then return false end
    local faction = BBB.ClientCall(BBB.GetUploadFaction, BBB)
    if faction ~= "Alliance" and faction ~= "Horde" then return false end
    if answersTrue("IsStandalone") then return false end
    local region = BBB.ClientCall(BBB.GetUploadRegionKey, BBB)
    if type(region) ~= "string" or answersTrue("LocalSweepOnlyMarket", region)
        or answersTrue("SweepKeptHere", region)
    then
        return false
    end
    return true
end

-- "Neutral" or nil. A scan kept for want of consent never gets the tag.
local function houseTag(dest)
    if dest ~= "kept" and neutralHouseKeyed() then return "Neutral" end
    return nil
end

-- Decided when the visit begins, so that listings read without consent are not uploaded after a
-- later one. "export" needs market consent, "kept" is WoW Forever without it, "local" is a market
-- that is never uploaded or an install without the desktop app, and nil means no scan.
local function sweepDestination(region)
    if answersTrue("ScanCollectionAllowed", region) then return "export" end
    if answersTrue("SweepKeptHere", region) then return "kept" end
    if answersTrue("ScanSweepAllowed", region) then return "local" end
    return nil
end

-- False is a withdrawal; a missing key only means not now.
local function marketRevoked()
    local ok, off = pcall(function()
        local p = rawget(BBB, "appInfo")
        return type(p) == "table" and p.marketCollectionEnabled == false
    end)
    return ok and off == true
end

-- Whether the consent this visit began under still holds. A withdrawal that came later ends it; one
-- in force from the start already keeps the scan on this computer. A visit that fails this once is
-- stored nowhere.
local function laneHolds(current)
    if current.spoiled then return false end
    -- The ruleset reset cleared it, and `settle` ends such a visit as "ruleset".
    if current.region == nil then return true end
    local holds = not marketRevoked() or current.underRevocation == true
    if holds and current.dest == "export" then
        holds = answersTrue("ScanCollectionAllowed", current.region)
    end
    if not holds then current.spoiled = true end
    return holds
end

-- "faction", "neutral", or nil where no house is open or it cannot be told.
local function houseKind()
    local read = shared.houseKind
    if type(read) ~= "function" then return nil end
    local ok, kind = pcall(read)
    return ok and kind or nil
end

-- The market key of the visit in flight, or nil. The realm and region reads can raise, which must
-- never stop a scan.
local function recordKey()
    local keyed, key = pcall(function()
        local region = BBB:GetUploadRegionKey()
        if not region then return nil end
        -- `GetRealmKey` calls an unreadable faction "Neutral", which is the goblin market's key.
        local faction = BBB:GetUploadFaction()
        if faction ~= "Alliance" and faction ~= "Horde" then return nil end
        if visit and visit.house == "Neutral" then
            local realm = BBB:GetUploadRealmName()
            return realm and (region .. "/" .. realm .. "-Neutral") or nil
        end
        -- A realm with no upload name: the key ScanStore.lua files the player's own scan under.
        if type(BBB.OwnScanRealm) == "function" and type(BBB.OwnScanKey) == "function"
            and not BBB:GetUploadRealmName() then
            local own = BBB:OwnScanKey(region)
            if own then return own end
        end
        -- Where IdentityRepair.lua loads, an unknown realm gets no key: `GetRealmKey` would answer
        -- a placeholder.
        if type(BBB.KnownRealmKey) == "function" then
            local known = BBB:KnownRealmKey()
            return known and (region .. "/" .. known) or nil
        end
        return region .. "/" .. BBB:GetRealmKey()
    end)
    return keyed and key or nil
end

-- Kept in `scanner.lastVisit` with the same field names as Scanner.lua's, so one reader serves
-- both. The desktop app does not read it.
local function beginVisitRecord()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    local record = {
        lane = "replicate",
        visitStartedAt = BBB:ServerNow(),
        -- Nil while the house is open.
        ahClosedAt = nil,
        key = recordKey(),
        listingsSeen = nil,
        rowsBanked = nil,
        unresolved = nil,
        stopReason = nil,
        addonVersion = BBB.version,
    }
    -- Another addon's answer takes the last visit's place only when it ends (`settleRecord`).
    if visit and visit.foreign then
        record.origin = "foreign"
    else
        scanner.lastVisit = record
    end
    return record
end

local function noteVisit(field, value)
    local record = visit and visit.record
    if record then record[field] = value end
end

-- For an interface that loaded after the house opened and so heard no event.
local function houseFrameShown()
    local frame = rawget(_G, "AuctionHouseFrame")
    if type(frame) ~= "table" then return false end
    local read, isShown = pcall(function() return frame.IsShown end)
    if not read or type(isShown) ~= "function" then return false end
    local ok, shown = pcall(isShown, frame)
    return ok and BBB.PlainValue(shown) and true or false
end

-- For an addon that keeps the game's own auction frame hidden. The namespace or the enum member may
-- be absent.
local function atAuctioneer()
    local read, f, kind = pcall(function()
        local manager, enum = rawget(_G, "C_PlayerInteractionManager"), rawget(_G, "Enum")
        local kinds = type(enum) == "table" and enum.PlayerInteractionType or nil
        return type(manager) == "table" and manager.IsInteractingWithNpcOfType or nil,
            type(kinds) == "table" and kinds.Auctioneer or nil
    end)
    if not read or type(f) ~= "function" or kind == nil then return false end
    local ok, answer = pcall(f, kind)
    return ok and answer == true
end

-- Whether an auction house is in sight, heard open or not.
local function houseSeenNow()
    if houseOpen then return true end
    local f = BBB.IsAuctionHouseOpen
    if type(f) == "function" then
        local ok, open = pcall(f, BBB)
        if ok and open == true then return true end
    end
    return houseFrameShown() or atAuctioneer()
end

shared.houseSeenNow = houseSeenNow

-- Its `lastReplicateAt` is the account's last answered request, on the server clock.
local function scannerSection()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    return scanner
end

-- Nil for an unreadable stamp or clock, and for a stamp in the future.
local function stampAge(stamp, now)
    local last = tonumber(stamp)
    if not last or type(now) ~= "number" or last ~= last or now ~= now then return nil end
    local age = now - last
    if age < 0 then return nil end
    return age
end

-- An older version kept a stamp per character (`lastReplicateBy`). The newest counts, since any
-- character's answer spends the account's allowance.
local function lastAnswerAge(scanner, now)
    local age = stampAge(scanner.lastReplicateAt, now)
    local stamps = scanner.lastReplicateBy
    if type(stamps) == "table" then
        for _, stamp in pairs(stamps) do
            local each = stampAge(stamp, now)
            if each and (not age or each < age) then age = each end
        end
    end
    return age
end

-- Seconds until the server answers again; nil when it would now, or when that cannot be told.
local function allowanceWait()
    local scanner = scannerSection()
    if not scanner then return nil end
    local age = lastAnswerAge(scanner, BBB:ServerNow())
    if not age or age >= REPLICATE_ALLOWANCE_SECONDS then return nil end
    return REPLICATE_ALLOWANCE_SECONDS - age
end

-- `foreign` marks another addon's answer, so that the last visit on record is not blamed for the
-- wait. `at` is when the server's window began, now by default.
local function stampAllowance(foreign, at)
    local scanner = scannerSection()
    if not scanner then return end
    local now = at or BBB:ServerNow()
    if type(now) ~= "number" or now ~= now then return end
    scanner.lastReplicateAt = now
    scanner.lastReplicateBy = nil
    scanner.lastReplicateForeign = foreign and true or nil
end

-- Another addon's scan becomes the last visit once it is stored, or once the player pressed Scan
-- during it. Its end is announced here, since nothing else reports one that stored nothing.
local function settleRecord(current, stored)
    if not current.foreign then return end
    local record = current.record
    local scanner = (stored or current.manual) and record and scannerSection()
    if scanner then
        if not houseOpen and record.ahClosedAt == nil then record.ahClosedAt = BBB:ServerNow() end
        scanner.lastVisit = record
    end
    if type(BBB.OnScanStateChanged) == "function" then pcall(BBB.OnScanStateChanged, BBB) end
end

-- Milliseconds, or nil where the client has no profiling clock.
local function profileNow()
    local clock = rawget(_G, "debugprofilestop")
    if type(clock) ~= "function" then return nil end
    local ok, now = pcall(clock)
    return ok and type(BBB.PlainValue(now)) == "number" and now or nil
end

-- Records work begun at `startedAt` for /bbb perf: the longest piece, and with `pack` the packing
-- total.
local function noteWork(startedAt, pack)
    local now = startedAt and visit and profileNow()
    if not now then return end
    local spent = now - startedAt
    if spent > (visit.worstTurnMs or 0) then visit.worstTurnMs = spent end
    if pack then visit.packMs = (visit.packMs or 0) + spent end
end

local function notifyScanState()
    if type(BBB.OnScanStateChanged) == "function" then
        pcall(BBB.OnScanStateChanged, BBB)
    end
end

-- On Retail and WoW Forever only an uploaded scan counts: a logout saves the rest, and nothing
-- outside the game waits for it.
local function noteUnsaved(record, localOnly)
    if type(record.key) ~= "string" or (localOnly and BBB.FIRST_OPEN == true) then return end
    unsavedKeys[record.key] = true
end

-- ── A listing's variant (WoW Forever) ───────────────────────────────────────
--
-- A version is an item's random suffix ("of the Bear"), which its link names by a bonus list id. An
-- export carries it in a row's sixth cell where the desktop app reads that. A scan kept here files
-- each version's cheapest price in `visit.versions`, by item id times VERSION_KEY plus the bonus
-- list; `gone` holds the items with a listing whose version could not be told.
local variantRead = {}
local VERSION_KEY = 100000

-- The shipped suffix table's items as a set, or nil where the client has none (all but WoW
-- Forever).
function variantRead.items()
    local items = variantRead.listed
    if items ~= nil then return items or nil end
    items = false
    if type(BBB.ItemSuffixItemIds) == "function" then
        local ids = {}
        local ok, n = pcall(BBB.ItemSuffixItemIds, BBB, ids)
        if ok and type(n) == "number" and n > 0 then
            items = {}
            for i = 1, n do items[ids[i]] = true end
        end
    end
    variantRead.listed = items
    return items or nil
end

function variantRead.reads()
    return houseCall("GetReplicateItemLink")
end

function variantRead.reader()
    return visit.variants and variantRead.reads() or nil
end

-- A fresh delivery from the desktop app prices the versions itself.
local function keepsVersions()
    if type(shared.keepVersions) ~= "function" then return false end
    local ok, held = pcall(BBB.FreshDeliveryHeld, BBB)
    return ok and held == false
end

-- The bonus list the link names, only where the shipped table names the same one for this item.
function variantRead.confirmed(itemID, link)
    local id, bonus = BBB.Containers.LinkVersionOf(link)
    if id ~= itemID or not bonus or bonus < 1 then return nil end
    local suffix = BBB:ItemSuffixOfBonus(bonus)
    if suffix and BBB:ItemSuffixBonus(itemID, suffix) == bonus then return bonus end
    return nil
end

-- A link that is not loaded is counted, never waited for: the row is exported without its version,
-- so a version never makes an export incomplete.
function variantRead.of(index, itemID, linkAt)
    if not visit.variants[itemID] then return nil end
    local ok, link = pcall(linkAt, index)
    if ok and link == nil then
        visit.variantGaps = visit.variantGaps + 1
        return nil
    end
    local read, bonus = false, nil
    if ok then read, bonus = pcall(variantRead.confirmed, itemID, link) end
    if read and bonus then
        visit.variantRows = visit.variantRows + 1
        return bonus
    end
    visit.variantUnread = visit.variantUnread + 1
    return nil
end

-- `unit` is the buyout for one, 0 for a bid alone. A link that cannot be told could be any
-- version's, so the item then keeps no version's price. A link without a bonus list is the plain
-- item.
function variantRead.file(itemID, unit, link)
    local versions = visit.versions
    local ok, id, bonus = pcall(BBB.Containers.LinkVersionOf, link)
    if not ok or id ~= itemID then
        visit.variantUnread = visit.variantUnread + 1
        versions.gone[itemID] = true
        return
    end
    if bonus == 0 then return end
    local suffix = BBB:ItemSuffixOfBonus(bonus)
    if not suffix or BBB:ItemSuffixBonus(itemID, suffix) ~= bonus then
        visit.variantUnread = visit.variantUnread + 1
        return
    end
    visit.variantRows = visit.variantRows + 1
    if unit < 1 then return end
    local key = itemID * VERSION_KEY + bonus
    local held = versions.units[key]
    if held == nil or unit < held then versions.units[key] = unit end
    versions.counts[key] = (versions.counts[key] or 0) + 1
end

-- ── The extract ─────────────────────────────────────────────────────────────

-- What is left for later: items read by their figures alone, and our own answer after its visit
-- gave up.
local late = { TICK_SECONDS = 0.2, FIGHT_SECONDS = 5, READS_PER_TICK = 400, gen = 0 }

function late.note(itemID)
    if visit.metUnloaded[itemID] then return end
    visit.metUnloaded[itemID] = true
    visit.loadLater[#visit.loadLater + 1] = itemID
end

-- Only an export carries the time left.
local function rowReaders()
    return houseCall("GetReplicateItemInfo"),
        not visit.keptHere and houseCall("GetReplicateItemTimeLeft") or nil
end

-- The client answers count, buyout and bid before the item's data loads, and a real listing has a
-- buyout or a bid.
local function figured(count, buyoutPrice, minBid)
    return type(count) == "number" and count >= 1
        and ((type(buyoutPrice) == "number" and buyoutPrice > 0)
            or (type(minBid) == "number" and minBid > 0))
end

-- `GetReplicateItemInfo` answers 18 values: 3 is the count, 8 the opening bid and 10 the buyout of
-- the whole stack, 17 the item id, 18 whether the item is loaded. Answers the row, whether it
-- resolved, the item id, `unnamed` (the client gave no id, so the listing could be any item's) and
-- `loading` (it waits on the client, rather than holding impossible values). On WoW Forever the
-- figures are taken before the item loads, since a client can stop loading items in a large house.
-- Only an export's row that needs its link for a version waits.
local function extractRow(index, info, timeLeftAt, linkAt)
    if not info then return nil, false, nil, true, true end
    local ok, _, _, count, _, _, _, _, minBid, _, buyoutPrice, _, _, _, _, _, _,
        itemID, hasAllInfo = pcall(info, index)
    if not ok then return nil, false, nil, true, true end
    local unnamed = type(itemID) ~= "number" or itemID ~= itemID or itemID <= 0
    itemID = boundedInteger(itemID, 1, INT4_MAX)
    local unloaded = hasAllInfo == false
    local early = visit.keptHere
        or (visit.wholeItems and not (visit.variants and visit.variants[itemID]))
    -- An upload trusts an early buyout alone: a bid may only be the part that came first.
    if unloaded and not (early and itemID
        and figured(count, buyoutPrice, visit.keptHere and minBid or 0)) then
        return nil, false, itemID, unnamed, true
    end
    count = boundedInteger(count, 1, INT4_MAX)
    if not itemID then return nil, false, nil, unnamed end
    if not count then return nil, false, itemID end
    buyoutPrice = boundedInteger(buyoutPrice, 0, JS_SAFE_INTEGER_MAX)
    minBid = boundedInteger(minBid, 0, JS_SAFE_INTEGER_MAX)
    if not buyoutPrice or not minBid then return nil, false, itemID end
    -- Prices for one unit. A listing with a bid alone is kept at a buyout of 0, which means no
    -- buyout, never free: it still counts as market depth.
    local unitBuyout = floor(buyoutPrice / count)
    local timeLeft = nil
    if timeLeftAt then
        local read, band = pcall(timeLeftAt, index)
        timeLeft = read and band or nil
        if unloaded and timeLeft == nil then return nil, false, itemID, nil, true end
    end
    -- Held to 1..4: a 0 would fail the upload.
    local band = records.timeLeftBand
    local row = {
        itemID,
        count,
        unitBuyout,
        floor(minBid / count),
        band and band(timeLeft) or 1,
    }
    if visit.versions then
        if linkAt and visit.variants[itemID] then
            local read, link = false, nil
            if not unloaded then read, link = pcall(linkAt, index) end
            if read and link ~= nil then
                variantRead.file(itemID, unitBuyout, link)
            else
                variantRead.wait(index, itemID, unitBuyout)
            end
        elseif unloaded then
            late.note(itemID)
        end
        return row, true, itemID
    end
    if unloaded then
        late.note(itemID)
        return row, true, itemID
    end
    -- Set only when there is one: even a nil at a sixth key would grow the row's table, and every
    -- row is held until the scan is stored.
    local variant = linkAt and variantRead.of(index, itemID, linkAt)
    if variant then row[6] = variant end
    return row, true, itemID
end

local function keepLow(scan, id, unit)
    local held = scan.priceMap[id]
    if not held or unit < held then scan.priceMap[id] = unit end
end

if shared.retail then shared.retail.keepLow = keepLow end

-- The price is noted even for a row past the export's limit: the list is in no price order, so a
-- part of it proves no item's cheapest.
local function bankRow(row)
    local itemID, unit = row[1], row[3]
    -- A bid alone prices nothing.
    if unit > 0 then keepLow(visit, itemID, unit) end
    local rows = visit.rows
    -- Checked before the append, so a market that exactly fills the limit stays whole. Where whole
    -- items are exported, the rows past it are still held, for that choice and for the store's
    -- level pass.
    if #rows >= visit.rowCap then
        visit.truncated = true
        if not visit.wholeItems then return end
    elseif visit.packer and not visit.packLater then
        -- Packed as it is read where the desktop app takes packed rows. A read finished at the
        -- close packs later, in turns.
        visit.packer:add(row[1], row[2], row[3], row[4], row[5], row[6])
    end
    rows[#rows + 1] = row
    local count = visit.itemRows[itemID]
    if not count then
        visit.itemOrder[#visit.itemOrder + 1] = itemID
        count = 0
    end
    visit.itemRows[itemID] = count + 1
end

-- ── The sweep's garbage, given back ─────────────────────────────────────────
--
-- A large scan leaves garbage that the client's own collector reaches only minutes later. On WoW
-- Forever the collector is stepped a little each frame, out of combat, until two cycles finish: the
-- first may have been under way already, and the second takes what the scan left.
BBB.SCAN_COLLECT_MIN_ROWS = BBB.SCAN_COLLECT_MIN_ROWS or 60000
local collect = { SLICE_MS = 2, STEP_KB = 64, STEPS_MAX = 256, CYCLES = 2, SECONDS = 10,
    WAIT_SECONDS = 300, gen = 0, run = nil }

function collect.clock()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    if type(now) ~= "number" or now ~= now then return nil end
    return now
end

-- A client that will not say counts as fighting.
function collect.fighting()
    local combat = rawget(_G, "InCombatLockdown")
    if type(combat) ~= "function" then return false end
    local ok, fighting = pcall(combat)
    return (not ok) or BBB.PlainValue(fighting) ~= false
end

function collect.next(gen)
    if not BBB.ClientAfter(0, function() collect.turn(gen) end) then collect.run = nil end
end

-- The rows are no garbage while the store's level pass still reads them, so the steps wait for it.
function collect.turn(gen)
    local run = collect.run
    if gen ~= collect.gen or run == nil then return end
    local now = collect.clock()
    local step = rawget(_G, "collectgarbage")
    if now == nil or collect.fighting() or type(step) ~= "function" then
        collect.run = nil
        return
    end
    if run.startedAt == nil then
        if type(records.levelPassPending) == "function" and records.levelPassPending() then
            if now - run.armedAt >= collect.WAIT_SECONDS then
                collect.run = nil
                return
            end
            return collect.next(gen)
        end
        run.startedAt = now
    elseif now - run.startedAt >= collect.SECONDS then
        collect.run = nil
        return
    end
    local startedAt = profileNow()
    for _ = 1, collect.STEPS_MAX do
        local ok, finished = pcall(step, "step", collect.STEP_KB)
        if not ok then
            collect.run = nil
            return
        end
        if finished then
            run.cycles = run.cycles + 1
            if run.cycles >= collect.CYCLES then
                collect.run = nil
                return
            end
        end
        local at = startedAt and profileNow()
        if not at or at - startedAt >= collect.SLICE_MS then break end
    end
    collect.next(gen)
end

function collect.start(rows)
    if rows < BBB.StoredBound(BBB.SCAN_COLLECT_MIN_ROWS, 60000) or collect.fighting()
        or type(rawget(_G, "collectgarbage")) ~= "function" then
        return
    end
    local now = collect.clock()
    if now == nil then return end
    collect.gen = collect.gen + 1
    collect.run = { armedAt = now, cycles = 0 }
    collect.next(collect.gen)
end

-- ── The items a scan met unloaded ───────────────────────────────────────────
--
-- What a merchant pays is part of an item's data, which a scan kept on this computer does not wait
-- for but Watch's Deals and the Market need. So the game is asked to load the missing items once
-- the scan is over, or while the next one waits for the player to rest, a few at a time and never
-- in a fight.
BBB.SCAN_LOADS_PER_TICK = BBB.SCAN_LOADS_PER_TICK or 40

function late.call(name)
    local ok, fn = pcall(function() return _G.C_Item[name] end)
    return ok and type(fn) == "function" and fn or nil
end

function late.next(gen, ids, at, pause)
    BBB.ClientAfter(pause or late.TICK_SECONDS, function()
        if gen ~= late.gen then return end
        if collect.fighting() then return late.next(gen, ids, at, late.FIGHT_SECONDS) end
        local load, held = late.call("RequestLoadItemDataByID"), late.call("IsItemDataCachedByID")
        if load == nil then return end
        local left = math.max(1, floor(BBB.StoredBound(BBB.SCAN_LOADS_PER_TICK, 40)))
        local stop = math.min(#ids, at + late.READS_PER_TICK - 1)
        while at <= stop and left > 0 do
            local ok, loaded = false, nil
            if held then ok, loaded = pcall(held, ids[at]) end
            if not ok or BBB.PlainValue(loaded) ~= true then
                pcall(load, ids[at])
                left = left - 1
            end
            at = at + 1
        end
        if at <= #ids then late.next(gen, ids, at) end
    end)
end

function late.start(ids)
    if #ids == 0 then return end
    late.gen = late.gen + 1
    late.next(late.gen, ids, 1)
end

function late.startHeld()
    late.start(shared.openScanItems())
end

-- ── Settling ────────────────────────────────────────────────────────────────

-- A diagnostic in the saved data, so only a few.
local UNRESOLVED_ITEM_IDS_MAX = 10

-- Items the client refused to load come first.
local function unresolvedItemIds(current)
    local ids, named = {}, {}
    local function add(itemID)
        if itemID and not named[itemID] and #ids < UNRESOLVED_ITEM_IDS_MAX then
            named[itemID] = true
            ids[#ids + 1] = itemID
        end
    end
    for i = 1, #current.refusedItems do add(current.refusedItems[i]) end
    for i = 1, #current.pending do
        local entry = current.pending[i]
        if not (entry.done or entry.link) then add(entry.itemID) end
    end
    return ids
end

local function maxRows()
    return records.maxRows()
end

-- The client is frozen while an unbounded read runs, and this bounds that freeze. Listings past it
-- stay unread.
local UNBOUNDED_READ_ROWS_MAX = 250000

-- For the tests: `rowCap` is the export's limit, `holdCap` the rows held (nil where all are) and
-- `tailRows` what an unbounded read takes past the limit.
if type(BBB._seams) == "table" then
    BBB._seams.ReplicateRowBounds = function()
        local rowCap = maxRows()
        return { rowCap = rowCap, holdCap = not records.sweepIsFeed() and rowCap or nil,
            tailRows = floor(rowCap / 4), unboundedReadRows = UNBOUNDED_READ_ROWS_MAX }
    end
end

-- WoW Forever exports every listing of an item or none: the website prices each item from the rows
-- it receives and keeps its last price for the others. Items are taken in the order first seen
-- while they fit. A listing never read, or one with no item id, could be any item's, so then
-- nothing is kept. Answers the rows (none for `factsOnly`), their number, and whether every listing
-- was read and named.
local function keepWholeItems(current, factsOnly)
    local partial = current.partialItems
    -- A read that raised has already stepped past the listing it raised on, so its position alone
    -- proves nothing.
    local vouched = not current.readRaised and not current.listUnproven
        and not (current.readCursor and current.readCursor <= current.readLast)
    for i = 1, #current.refusedItems do partial[current.refusedItems[i]] = true end
    for i = 1, #current.pending do
        local entry = current.pending[i]
        if not (entry.done or entry.link) then
            if entry.itemID then
                partial[entry.itemID] = true
            elseif entry.unnamed then
                vouched = false
            end
        end
    end
    local admitted, total = {}, 0
    if vouched then
        local order, counts, cap = current.itemOrder, current.itemRows, current.rowCap
        for i = 1, #order do
            local itemID = order[i]
            local count = counts[itemID]
            if not partial[itemID] and total + count <= cap then
                admitted[itemID] = true
                total = total + count
            end
        end
    end
    if factsOnly then return nil, total, vouched end
    local rows = current.rows
    local held = #rows
    if total == held then return rows, total, vouched end
    local kept, n = {}, 0
    for i = 1, held do
        local row = rows[i]
        if admitted[row[1]] then
            n = n + 1
            kept[n] = row
        end
    end
    return kept, n, vouched
end

-- The prices that may be published, whether every listing was read, and how many items are
-- withheld. A listing never read, or one with no item id, could be any item's cheapest and
-- withholds every price; an unresolved one withholds its own item's.
local function publishablePrices(current)
    if current.tailUnread or current.readRaised or current.listUnproven
        or (current.readCursor or 0) <= (current.readLast or -1)
    then
        return {}, false, 0
    end
    local map, gone, withheld = current.priceMap, {}, 0
    local function drop(itemID)
        map[itemID] = nil
        if not gone[itemID] then
            gone[itemID] = true
            withheld = withheld + 1
        end
    end
    for i = 1, #current.refusedItems do drop(current.refusedItems[i]) end
    for i = 1, #current.pending do
        local entry = current.pending[i]
        if not (entry.done or entry.link) then
            if entry.itemID then
                drop(entry.itemID)
            elseif entry.unnamed then
                return {}, false, 0
            else
                -- An id no item can have undercuts nothing, but the listing still went unread.
                withheld = withheld + 1
            end
        end
    end
    return map, true, withheld
end

-- Ends the visit, stores what may be stored, and answers the reason it ended on, which a refusal
-- may have changed. `complete` says that every listing was read. A visit with no rows leaves the
-- export on disk alone.
local settle
local readTurn
local settlePrices

-- Answers whether every row is packed. `unbounded` ignores the limits of a turn.
local function packCatchUp(unbounded)
    local packer, rows = visit.packer, visit.choice and visit.choice[3] or visit.rows
    local last = math.min(#rows, visit.rowCap)
    local done = packer:count()
    local rowBudget = 4 * math.max(1, BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500))
    local budgetMs = BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)
    local clock = rawget(_G, "debugprofilestop")
    if type(clock) ~= "function" then clock = nil end
    local startedAt = clock and clock()
    local processed = 0
    while done < last do
        if not unbounded then
            if processed >= rowBudget then return false end
            if clock and processed > 0 and processed % 2 == 0
                and clock() - startedAt >= budgetMs
            then
                return false
            end
        end
        done = done + 1
        processed = processed + 1
        local row = rows[done]
        packer:add(row[1], row[2], row[3], row[4], row[5], row[6])
    end
    return true
end

-- Packs the rest a frame at a time, then settles as was asked.
local function packTurn(forGeneration)
    if not visit or visit.generation ~= forGeneration or not visit.settleOwed then return end
    local startedAt = profileNow()
    local done = packCatchUp(false)
    noteWork(startedAt, true)
    if not done then
        if BBB.ClientAfter and BBB.ClientAfter(0, function() packTurn(forGeneration) end) then
            return
        end
        packCatchUp(true)
    end
    local owed = visit.settleOwed
    visit.settleOwed = nil
    visit.turnStartedAt = startedAt
    settle(owed[1], owed[2])
end

-- The Scan tab shows its own ending (`shown`), and a visit ended before its request went out
-- (`quiet`) says nothing.
local function sayNotSaved(current)
    if current.manual and not current.shown and not current.quiet then
        BBB:Print(BBB.LocaleLabel("SCANMSG_SCAN_FAILED", "Scan failed, so nothing was saved."))
    end
end

-- An automatic scan ends silently, with one exception: where nothing prices the realm yet, the
-- first that priced nothing says why, once a session.
local function sayUnpriced(current, text)
    if saidUnpriced or current.manual or current.foreign or not retailOrForever()
        or (shared.scanChatSwitchedOff and shared.scanChatSwitchedOff()) then
        return
    end
    local ok, priced = pcall(BBB.HasPrices, BBB)
    if not ok or priced ~= false then return end
    saidUnpriced = true
    BBB:Print(text)
end

-- The consent this visit began under is gone, so nothing is stored. A withdrawal also clears the
-- scanner section, so then no record goes back into it.
local function settleSpoiled()
    local current = visit
    visit = nil
    generation = generation + 1
    if onForever() and not current.priceOnly then pcall(collect.start, #current.rows) end
    local read = current.priceOnly and (current.readCursor or 0) or current.listingsSeen
    local record = current.record
    if record then
        record.listingsSeen = current.listingsSeen
        record.rowsBanked = current.priceOnly and read or #current.rows
        record.unresolved = current.unresolved
        -- Ended unsent in order to begin again, which is no failure.
        record.stopReason = current.quiet and "lane-moved" or "no-consent"
    end
    if not current.quiet and (not current.foreign or current.manual) then
        records.settleEmpty(current.manual, "no-consent", read)
    end
    sayNotSaved(current)
    if not current.revoked then
        settleRecord(current, false)
        if current.quiet then notifyScanState() end
    elseif current.foreign then
        notifyScanState()
    end
    return "no-consent"
end

local function listCountNow()
    local count = houseCall("GetNumReplicateItems")
    if not count then return nil end
    local ok, n = pcall(count)
    n = ok and BBB.PlainValue(n) or nil
    n = type(n) == "number" and n or nil
    if not n or n ~= n or n < 0 or n >= 2 ^ 53 then return nil end
    return floor(n)
end

-- The game keeps the old list until the new one arrives, and the event does not say which it is.
-- While the message gate is shut and the count is still what it was before the request (`before`),
-- the event is taken for the old list's and looked at again a second later.
local function oldListStands(request)
    if (request.before or 0) < 1 or (not sendingOwn and throttleReady() ~= false)
        or listCountNow() ~= request.before then
        return false
    end
    if not request.heldBack then
        request.heldBack = BBB.ClientAfter and BBB.ClientAfter(GATE_RECHECK_SECONDS, function()
            request.heldBack = nil
            if (request == visit or request == foreignAsked) and not request.read then
                BBB:OnReplicateListUpdate()
            end
        end) or nil
    end
    return true
end

-- Whether WoW Forever has sent the whole list: "more" where it grew and may be read on, "wait"
-- where its end may be a pause, nil where the read may end. `listUnproven` marks an end that was
-- never proven.
local function listEnd(canWait)
    local seen = visit.listingsSeen
    -- An empty answer is an ending of its own, never a pause.
    local onEdge = seen > 0 and seen % LIST_BATCH == 0
    local n = listCountNow()
    -- Off a multiple of LIST_BATCH the last part has arrived, so the list is whole.
    if n == nil or n < seen then
        if onEdge then visit.listUnproven = true end
        return nil
    end
    if n > seen then
        if not canWait then
            visit.listUnproven = true
            return nil
        end
        visit.listingsSeen, visit.readLast = n, n - 1
        if visit.keptHere then visit.rowCap = n end
        visit.grew, visit.endChecks = true, 0
        noteVisit("listingsSeen", n)
        return "more"
    end
    if not onEdge and not visit.grew then return nil end
    local checks = visit.endChecks or 0
    if canWait and checks < (onEdge and LIST_SETTLE_CHECKS or 1) then
        visit.endChecks = checks + 1
        return "wait"
    end
    if onEdge then visit.listUnproven = true end
    return nil
end

-- Asks the count once more before the export is chosen, since a part may have landed while rows
-- were resolving. Answers false where the read went on.
local function endStands()
    if not onForever() or not visit.read or not visit.readFinished or visit.choice
        or visit.tailUnread or visit.readRaised or visit.listUnproven or not visit.region then
        return true
    end
    local ending = listEnd(not (visit.readUnbounded or visit.packNow or visit.noTurns))
    if ending == nil then return true end
    -- Retires the retry's armed pass.
    visit.readFinished, visit.resolveArm = false, (visit.resolveArm or 0) + 1
    readTurn(visit.generation)
    return false
end

settle = function(stopReason, complete)
    if not visit then return nil end
    if visit.spoiled then return settleSpoiled() end
    if visit.priceOnly then return settlePrices(stopReason, complete) end
    if not endStands() then return stopReason end
    if visit.listUnproven then
        stopReason, complete = "replicate-unresolved", false
        visit.unresolved = math.max(0, visit.listingsSeen - #visit.rows)
    end
    -- Chosen once, although a settle that waits for the packing comes back here. The kept rows are
    -- not those packed on the way, so they are packed again.
    if not visit.choice then
        local exportRows, kept, vouched = visit.rows, #visit.rows, false
        if not complete and visit.wholeItems then
            exportRows, kept, vouched = keepWholeItems(visit, visit.keptHere)
        end
        local chosen = kept ~= #visit.rows
        visit.choice = { chosen, vouched, exportRows, kept }
        if chosen and visit.packer then
            visit.packer = records.newPacker()
            visit.packLater = visit.packer and true or nil
        end
    end
    -- Rows read at the close are packed over later frames, so that the close does not freeze for
    -- both.
    if visit.packLater and visit.packer and not visit.settleOwed then
        local unbounded = visit.packNow
        local startedAt = profileNow()
        local done = packCatchUp(unbounded)
        noteWork(startedAt, true)
        if not done then
            visit.settleOwed = { stopReason, complete }
            local forGeneration = visit.generation
            if BBB.ClientAfter and BBB.ClientAfter(0, function() packTurn(forGeneration) end) then
                return stopReason
            end
            visit.settleOwed = nil
            packCatchUp(true)
        end
    end
    local current = visit
    -- Cleared before anything can raise, so a visit never settles twice.
    visit = nil
    generation = generation + 1
    if onForever() then
        pcall(collect.start, #current.rows)
        pcall(late.start, current.loadLater)
    end
    -- Another addon's scan that nobody here asked for reports nothing.
    local reported = not current.foreign or current.manual
    local chosen, vouched = current.choice[1], current.choice[2]
    -- The rows of the export; the store's level pass reads `current.rows`, every row held.
    local rows, kept = current.choice[3] or current.rows, current.choice[4]
    local record = current.record
    local prices, whole, withheld = publishablePrices(current)
    local listingsRead = current.readCursor or 0
    local writesLocal = current.foreign or current.dest == "kept" or current.dest == "local"
    -- A whole read with no item small enough for one upload keeps its prices on this computer. A
    -- goblin house's scan prices nothing in this client, so it has none to keep.
    local pricesOnly = not writesLocal and current.house == nil and kept == 0 and whole
        and next(prices) ~= nil
    if pricesOnly then writesLocal = true end
    if record then
        record.listingsSeen = current.listingsSeen
        record.listingsRead = current.read and listingsRead or nil
        record.rowsBanked = kept
        record.listUnproven = current.listUnproven
        record.unresolved = current.unresolved
        record.stopReason = stopReason
        -- Set before any surface hears that the visit ended.
        if current.closeRead and current.tailUnread then record.cutByClose = true end
        if (current.unresolved or 0) > 0 then
            record.unresolvedItemIds = unresolvedItemIds(current)
            record.loadRefusedItems = #current.refusedItems
        end
        -- Listings read with their version, with a link not loaded, and with a link that told
        -- nothing.
        if current.variants then
            record.variantRows = current.variantRows
            record.variantGaps = current.variantGaps
            record.variantUnread = current.variantUnread
        end
    end
    local region = current.region
    -- The ruleset reset cleared the region. Checked before the empty ending, so that an empty visit
    -- says so too.
    if not region then
        if record then record.stopReason = "ruleset" end
        -- `settleAnswerTimeout` words an unanswered visit.
        if current.manual and current.read and shared.rulesetRefusalText then
            local seen = tonumber(current.listingsSeen) or 0
            local read = seen >= 1 and type(BBB.ListingPhrase) == "function"
                and BBB:ListingPhrase(seen) or nil
            BBB:Print(shared.rulesetRefusalText(read))
        end
        if reported then records.settleEmpty(current.manual, "ruleset") end
        settleRecord(current, false)
        return "ruleset"
    end
    -- A whole read kept on this computer keeps its prices even where no row was kept.
    if kept == 0 and not (writesLocal and whole and next(prices) ~= nil) then
        if record and current.read and not whole then record.priced = "none" end
        if current.listUnproven and current.manual then
            BBB:Print(BBB.LocaleLabel("UI_DOCK_SCAN_NOTHING_PRICED",
                "The scan could not read every listing, so nothing was priced."))
        elseif chosen and current.manual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_WHOLE_ITEM",
                "No item was read in full; your last saved scan is kept."))
        elseif stopReason == "replicate-empty" and current.manual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_EMPTY",
                "Scan finished: no listings (the auction house is empty or not ready)."))
        elseif current.read and not whole then
            sayUnpriced(current, BBB.LocaleLabel("UI_DOCK_SCAN_NOTHING_PRICED",
                "The scan could not read every listing, so nothing was priced."))
        end
        if reported then
            records.settleEmpty(current.manual, chosen and "no-whole-item" or nil,
                listingsRead)
        end
        settleRecord(current, false)
        return stopReason
    end
    -- Asked again at the write, since the consent may have ended during the read.
    if not BBB:ScanSweepAllowed(region) or not laneHolds(current) then
        if record then record.stopReason = "no-consent" end
        if reported then
            records.settleEmpty(current.manual, "no-consent", listingsRead)
        end
        sayNotSaved(current)
        settleRecord(current, false)
        return "no-consent"
    end
    -- Another addon's answer that priced nothing never replaces the prices already held.
    if record and not whole then record.priced = "none" end
    if current.foreign and next(prices) == nil then
        if current.manual then
            BBB:Print(BBB.LocaleLabel("SCANMSG_NO_WHOLE_ITEM",
                "No item was read in full; your last saved scan is kept."))
            records.settleEmpty(true, "no-whole-item", listingsRead)
        end
        settleRecord(current, false)
        return stopReason
    end
    -- Once a WoW Forever install has read a faction house, a scan is filed under the faction only
    -- where the house was read as one when the request went out; another addon's request carries
    -- its own reading. Asked at the write, since a later opening may have given that proof.
    if current.house == nil then
        local kind = current.houseKind
        if current.foreign then kind = current.askedKind end
        if kind ~= "faction" and answersTrue("FactionHouseReadProven") then
            if record then record.stopReason = "unidentified-answer" end
            if reported then records.settleEmpty(current.manual, nil, listingsRead) end
            settleRecord(current, false)
            return "unidentified-answer"
        end
    end
    local storeStartedAt = profileNow()
    local stored, refused, sharedRows = records.store(rows, {
        region = region,
        -- As read with the request: the house may have closed long since.
        house = current.house,
        -- The website's name for a whole-market read.
        scanType = "getAll",
        startedAt = current.startedAt,
        readAt = current.readAt,
        manual = current.manual,
        priceMap = prices,
        levelRows = current.rows,
        versions = current.versions,
        localOnly = writesLocal,
        origin = current.foreign and "foreign" or current.dest == "kept" and "kept" or nil,
        packer = not pricesOnly and current.packer or nil,
        -- A scan kept here counts every listing it priced.
        rowCount = ((current.keptHere or pricesOnly) and whole) and listingsRead or nil,
        read = listingsRead,
        priced = whole and "whole" or "none",
        withheld = whole and withheld or nil,
        stats = {
            complete = complete and true or false,
            -- Whole items are chosen only after every listing was read, so this counts as a full
            -- read for the rule that keeps the better scan, however few rows are left.
            walked = vouched,
            -- One answer counts as one page.
            pagesSeen = 1,
            listingsTotal = current.listingsSeen,
            stopReason = stopReason,
            seen = current.listingsSeen,
        },
    })
    -- The store refused the ruleset, but surfaces heard of it before this record said so; they are
    -- told again below.
    if refused == "ruleset" then
        stopReason = "ruleset"
        if record then record.stopReason = "ruleset" end
    end
    if record and stored and whole then
        record.priced, record.withheldItems = "whole", withheld
        record.sharedRows = pricesOnly and 0 or sharedRows
    end
    -- Another addon's scan is never uploaded, so no reload is owed for it.
    if stored and record and not current.foreign then
        noteUnsaved(record, writesLocal)
        -- Surfaces heard from the store before the record was filled in, so they are told again.
        notifyScanState()
    end
    settleRecord(current, stored)
    if refused == "ruleset" and not current.foreign then notifyScanState() end
    local storedAt = storeStartedAt and profileNow()
    if storedAt and (stored or reported) then
        local spent = storedAt - storeStartedAt
        local turn = current.turnStartedAt and (storedAt - current.turnStartedAt) or 0
        records.noteTiming(math.max(current.worstTurnMs or 0, spent, turn),
            (current.packMs or 0) + spent)
    end
    return stopReason
end

-- The queue is empty: decides which ending that is.
local function settleRead()
    -- A settle can come back here with the visit already gone.
    if not visit then return end
    if visit.listUnproven then
        visit.unresolved = math.max(0, visit.listingsSeen - #visit.rows)
        settle("replicate-unresolved", false)
        return
    end
    if visit.truncated then
        settle("replicate-row-cap", false)
        return
    end
    if visit.listingsSeen == 0 then
        settle("replicate-empty", false)
        return
    end
    -- Complete only where every listing the house counted was kept.
    if #visit.rows ~= visit.listingsSeen then
        visit.unresolved = math.max(0, visit.listingsSeen - #visit.rows)
        settle("replicate-unresolved", false)
        return
    end
    settle("replicate-complete", true)
end

-- ── The Retail read ─────────────────────────────────────────────────────────
--
-- Item id, count and buyout answer before item data loads. Only a whole read can be shared.
-- An unnamed listing withholds every price. An unreadable version withholds its own item's.

-- The client drops its item answers past about 2,000 rows in one frame, so a setting may lower this
-- and never raise it.
BBB.SCAN_PRICE_ROWS_PER_TICK = BBB.SCAN_PRICE_ROWS_PER_TICK or 2000
local PRICE_ROWS_PER_TURN_MAX = 2000
local PRICE_TURN_MS_MAX = 4
-- As many as one stored chunk holds.
local PRICE_PAIRS_PER_TURN = 2000
-- A list seen to grow must keep its count this long before the read is whole.
local PRICE_SETTLE_SECONDS = 0.5

-- Rows and time budget for one frame.
local function priceTurnBounds()
    local rows = BBB.StoredBound(BBB.SCAN_PRICE_ROWS_PER_TICK, PRICE_ROWS_PER_TURN_MAX)
    if rows > PRICE_ROWS_PER_TURN_MAX then rows = PRICE_ROWS_PER_TURN_MAX end
    if rows < 1 then rows = 1 end
    local ms = BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)
    if ms > PRICE_TURN_MS_MAX then ms = PRICE_TURN_MS_MAX end
    return floor(rows), ms
end

local storePrices

local function packPriceTurn(forGeneration)
    if not visit or visit.generation ~= forGeneration or not visit.packing then return end
    shared.retail.checkCapture(visit)
    local _, budgetMs = priceTurnBounds()
    local startedAt = profileNow()
    local done = visit.packing:step(PRICE_PAIRS_PER_TURN,
        startedAt and function() return (profileNow() or startedAt) - startedAt >= budgetMs end)
    noteWork(startedAt, true)
    if not done then
        if BBB.ClientAfter and BBB.ClientAfter(0, function() packPriceTurn(forGeneration) end) then
            return
        end
        -- No timer: pack the rest now, bounded by the items priced.
        visit.packing:step(math.huge)
    end
    storePrices()
end

-- Ends a price-only visit. Only a whole read is stored; otherwise the prices on disk stand. A list
-- that went away is reported for an automatic scan too, since the allowance it spent is the
-- account's.
settlePrices = function(stopReason, complete)
    if not visit then return nil end
    if visit.packing then return visit.priceStop end
    if complete and visit.unnamed > 0 then
        visit.unresolved = visit.unnamed
        stopReason, complete = "replicate-unresolved", false
    end
    if complete then
        for itemID in pairs(visit.withheld) do visit.priceMap[itemID] = nil end
        -- Another addon's answer that prices nothing replaces nothing.
        if visit.foreign and next(visit.priceMap) == nil and visit.retail.keys == 0 then complete = false end
    end
    if complete then
        visit.packing = shared.retail.packer(visit, records.newSummaryPacker(visit.priceMap))
        visit.priceStop = stopReason
        local forGeneration = visit.generation
        if not (BBB.ClientAfter and BBB.ClientAfter(0, function() packPriceTurn(forGeneration) end))
        then
            visit.packing:step(math.huge)
            return storePrices()
        end
        return stopReason
    end
    local current = visit
    visit = nil
    generation = generation + 1
    local read = current.readCursor or 0
    local record = current.record
    if record then
        record.listingsSeen = current.listingsSeen
        record.rowsBanked = 0
        record.unresolved = current.unresolved
        record.stopReason = stopReason
    end
    if stopReason == "replicate-list-gone" then
        -- The player's chat switch silences an automatic scan, and another addon's scan is not ours
        -- to report.
        if current.manual or not (current.foreign
            or (shared.scanChatSwitchedOff and shared.scanChatSwitchedOff())) then
            BBB:Print(BBB.LocaleLabel("SCANMSG_LIST_GONE",
                "The auction house stopped answering, so the scan priced nothing."))
        end
    elseif current.read then
        local unread = BBB.LocaleLabel("UI_DOCK_SCAN_NOTHING_PRICED",
            "The scan could not read every listing, so nothing was priced.")
        if current.manual then BBB:Print(unread) else sayUnpriced(current, unread) end
    end
    if not current.foreign or current.manual then
        records.settleEmpty(current.manual, read > 0 and "sweep-failed" or nil, read)
    end
    settleRecord(current, false)
    return stopReason
end

storePrices = function()
    local current = visit
    visit = nil
    generation = generation + 1
    local stopReason, rows = current.priceStop, current.readCursor or 0
    if current.foreign and not next(current.priceMap) and (current.retail.priced or 0) == 0 then
        settleRecord(current, false)
        return stopReason
    end
    local record = current.record
    if record then
        record.listingsSeen = current.listingsSeen
        record.rowsBanked = rows
        record.unresolved = 0
        record.stopReason = stopReason
    end
    -- Asked again at the write, as in `settle`.
    if not current.region or not BBB:ScanSweepAllowed(current.region)
        or not laneHolds(current)
    then
        if record then record.stopReason = "no-consent" end
        if not current.foreign or current.manual then
            records.settleEmpty(current.manual, "no-consent", rows)
        end
        sayNotSaved(current)
        settleRecord(current, false)
        return "no-consent"
    end
    -- The list may have grown again while the local summaries were packing.
    if current.retail.capture then
        local total = listCountNow()
        if total and total > 0 and total ~= rows then current.retail.capture = nil end
    end
    local storeStartedAt = profileNow()
    local stored, _, sharedRows = records.store({}, {
        region = current.region,
        scanType = "getAll",
        startedAt = current.startedAt,
        readAt = current.readAt,
        manual = current.manual,
        priceMap = current.priceMap,
        ownedPrices = true,
        versions = current.retail,
        retailVisit = current,
        localOnly = current.foreign or current.dest == "kept" or current.dest == "local",
        origin = current.foreign and "foreign" or current.dest == "kept" and "kept" or nil,
        summaryPacked = current.packing:chunks(),
        rowCount = rows,
        stats = {
            complete = true,
            walked = true,
            pagesSeen = 1,
            listingsTotal = current.listingsSeen,
            stopReason = stopReason,
            seen = current.listingsSeen,
        },
    })
    if stored and record and type(record.key) == "string" and not current.foreign then
        noteUnsaved(record, not sharedRows)
        notifyScanState()
    end
    settleRecord(current, stored)
    local storedAt = storeStartedAt and profileNow()
    if storedAt and (stored or not current.foreign or current.manual) then
        local spent = storedAt - storeStartedAt
        records.noteTiming(math.max(current.worstTurnMs or 0, spent),
            (current.packMs or 0) + spent)
    end
    return stopReason
end

-- Nil where absent; every item then counts as existing.
local function existenceReader()
    local ns = rawget(_G, "C_Item")
    if type(ns) ~= "table" then return nil end
    local read, f = pcall(function() return ns.DoesItemExistByID end)
    return read and type(f) == "function" and f or nil
end

-- The client may drop the list when the house closes, so its count is asked every turn and after
-- the last row. A larger count is rows still arriving; a smaller one, or none, means the list is
-- gone.
local function listStillAnswers()
    local count = houseCall("GetNumReplicateItems")
    if not count then return false end
    local ok, n = pcall(count)
    n = ok and boundedInteger(tonumber(BBB.PlainValue(n)), 0, INT4_MAX)
    if not n then return false end
    if n > visit.listingsSeen then
        visit.listingsSeen, visit.readLast = n, n - 1
        visit.grew = true
        noteVisit("listingsSeen", n)
    end
    return n == visit.listingsSeen
end

-- Answers true when every row is read, false when more are to come, "gone" when the list no longer
-- answers.
local function readPriceRows()
    local info = houseCall("GetReplicateItemInfo")
    if not info or not listStillAnswers() then return "gone" end
    local rowBudget, budgetMs = priceTurnBounds()
    local exists, classes = existenceReader(), records.itemClassReader()
    local linkAt = variantRead.reads()
    local plain, scan = BBB.PlainValue, visit.retail
    local timeLeftAt = shared.retail.checkCapture(visit) and houseCall("GetReplicateItemTimeLeft")
    local verdicts, withheld = visit.verdicts, visit.withheld
    local cursor, last = visit.readCursor, visit.readLast
    local unnamed, startedAt, processed = visit.unnamed, profileNow(), 0
    while processed < rowBudget do
        if startedAt and processed > 0 and processed % 8 == 0
            and (profileNow() or startedAt) - startedAt >= budgetMs then break end
        if cursor > last then
            if scan.waiting == 0 and (not scan.capture or scan.cursor > #scan.indexes) then break end
            -- Leave at least one frame between the first and last read of an unloaded link.
            if cursor ~= visit.readCursor then break end
            shared.retail.retry(visit, linkAt)
        else
            local _, _, count, _, _, _, _, minBid, _, buyout, _, _, _, _, _, _, itemID, loaded = info(cursor)
            itemID = boundedInteger(plain(itemID), 1, INT4_MAX)
            count = boundedInteger(plain(count), 0, INT4_MAX)
            local absent = type(buyout) == "nil"
            buyout = boundedInteger(plain(buyout), 0, JS_SAFE_INTEGER_MAX)
            minBid = boundedInteger(plain(minBid), 0, JS_SAFE_INTEGER_MAX)
            local simple, version, waiting
            if not itemID then
                unnamed = unnamed + 1
            elseif not count or (not buyout and not absent)
                or (count > 0 and (buyout or 0) == 0 and (minBid or 0) == 0) then
                shared.retail.withhold(visit, itemID)
            elseif count > 0 and (not withheld[itemID] or scan.capture) then
                local kind = verdicts[itemID]
                if kind == nil then
                    local base, exact = records.ownScanPriceable(itemID, classes)
                    kind = base or (exact and "version") or false
                    if kind and exists then
                        local read, answer = pcall(exists, itemID)
                        if read and plain(answer) == false then kind = false end
                    end
                    verdicts[itemID] = kind
                end
                if kind then
                    simple = kind == true
                    version, waiting = shared.retail.listing(visit, cursor, itemID, count,
                        buyout or 0, minBid, simple, linkAt, plain(loaded))
                end
            end
            if scan.capture then
                shared.retail.captureLot(scan, timeLeftAt, cursor, itemID, count, absent and 0 or buyout,
                    minBid, simple, version, waiting)
            end
            cursor = cursor + 1
        end
        processed = processed + 1
    end
    visit.readCursor, visit.unnamed = cursor, unnamed
    if cursor <= last or scan.waiting > 0
        or (scan.capture and scan.cursor <= #scan.indexes) then return false end
    if processed > 0 then
        if not listStillAnswers() then return "gone" end
        if cursor <= visit.readLast then return false end
    end
    return true
end

-- ── The answer deadline ─────────────────────────────────────────────────────
local function frameNow()
    local now = BBB.ClientCall(rawget(_G, "GetTime"))
    if type(now) ~= "number" or now ~= now or now == math.huge or now == -math.huge then
        return nil
    end
    return now
end

-- The larger of the two clocks' readings, since the server clock can lag. Nil when neither reads.
local function answerWaited()
    local waited
    local armedAt, now = visit.answerArmedAt, BBB:ServerNow()
    if type(armedAt) == "number" and type(now) == "number" then waited = now - armedAt end
    local armedFrame, frame = visit.answerArmedFrame, frameNow()
    if armedFrame and frame and (not waited or frame - armedFrame > waited) then
        waited = frame - armedFrame
    end
    return waited
end

-- Never once the answer came, nor where the wait cannot be measured.
local function answerOverdue()
    if not visit or visit.read then return false end
    local waited = answerWaited()
    return waited ~= nil and waited >= answerDeadline()
end

-- `announce` is true when the timer ran out, false when a fresh scan follows. Each ending of a scan
-- the player asked for has its own sentence, since not every one is helped by a retry. A house that
-- answered with no listings has still spent the allowance, which is stamped here.
local function settleAnswerTimeout(announce)
    if not visit then return end
    local manual = visit.manual
    if visit.emptyHeard and ownAsked and throttleReady() ~= false then
        stampAllowance(nil, ownAsked.at)
    end
    -- A dropped message is the likeliest cause, so the record names it.
    local ended = settle(visit.dropSeen and "throttle-dropped" or "replicate-timeout", false)
    if announce and not manual and houseOpen and ended ~= "ruleset" then
        sayUnpriced({}, BBB.LocaleLabel("SCANMSG_ANSWER_TIMEOUT_LONG",
            "No listings arrived in five minutes, so the scan was cancelled."))
    end
    if not (announce and manual) then return end
    if ended == "ruleset" then
        if shared.rulesetRefusalText then BBB:Print(shared.rulesetRefusalText(nil)) end
    elseif retailOrForever() then
        BBB:Print(BBB.LocaleLabel("SCANMSG_ANSWER_TIMEOUT_LONG",
            "No listings arrived in five minutes, so the scan was cancelled."))
    else
        BBB:Print(BBB.LocaleLabel("SCANMSG_ANSWER_TIMEOUT",
            "No listings arrived in two minutes, so the scan was cancelled."))
    end
end

-- Armed when the request starts to wait at the gate, and again when it goes out. C_Timer cannot
-- cancel, so `answerArm` retires the older timer. A timer that fires early waits out the rest.
-- StartReplicateScan checks the deadline as well, for a client that refuses the timer.
local armAnswerDeadline

local function answerDeadlineReached(forGeneration, forArm)
    if not visit then return end
    if visit.generation ~= forGeneration then return end
    if visit.answerArm ~= forArm then return end
    if visit.read then return end
    local waited = answerWaited()
    local deadline = answerDeadline()
    if waited == nil or waited >= deadline then
        settleAnswerTimeout(true)
        return
    end
    armAnswerDeadline(math.max(1, deadline - waited), true)
end

armAnswerDeadline = function(seconds, rearm)
    if not visit then return false end
    if not rearm then
        visit.answerArm = (visit.answerArm or 0) + 1
        visit.answerArmedAt = BBB:ServerNow()
        visit.answerArmedFrame = frameNow()
    end
    local forGeneration, forArm = visit.generation, visit.answerArm
    local armed = BBB.ClientAfter
        and BBB.ClientAfter(tonumber(seconds) or answerDeadline(), function()
            answerDeadlineReached(forGeneration, forArm)
        end)
    return armed and true or false
end

-- ── The bounded resolve retry ───────────────────────────────────────────────

-- `C_Item.RequestLoadItemDataByID`, or false. Looked up once a visit.
local function itemLoader()
    local loader = visit.itemLoader
    if loader == nil then
        loader = false
        local ns = rawget(_G, "C_Item")
        if type(ns) == "table" then
            local read, f = pcall(function() return ns.RequestLoadItemDataByID end)
            if read and type(f) == "function" then loader = f end
        end
        visit.itemLoader = loader
    end
    return loader
end

-- Filed by item as well, because the load event names one item, and reading the whole queue for
-- each would be quadratic. An item is asked for when its first row is queued, so it loads during
-- the read.
local function queueEntry(entry)
    local itemID = entry.itemID
    visit.pending[#visit.pending + 1] = entry
    visit.pendingCount = visit.pendingCount + 1
    if itemID then
        local bucket = visit.pendingByItem[itemID]
        if not bucket then
            bucket = {}
            visit.pendingByItem[itemID] = bucket
        end
        bucket[#bucket + 1] = entry
        if not visit.wanted[itemID] then
            visit.wanted[itemID] = true
            local loader = itemLoader()
            if loader then pcall(loader, itemID) end
        end
    end
end

local function queuePending(index, itemID, tail, unnamed)
    queueEntry({ index = index, itemID = itemID, tail = tail or nil, unnamed = unnamed or nil })
    -- Counted apart: a row past the limit is still owed its price, but the export did not lose it.
    if tail then visit.tailPendingCount = visit.tailPendingCount + 1 end
end

-- The listing is kept and priced; only its version still waits for the link.
function variantRead.wait(index, itemID, unit)
    queueEntry({ index = index, itemID = itemID, link = true, unit = unit })
    visit.linkCount = visit.linkCount + 1
end

-- `untold`: the link never came, so the item keeps no version's price from this scan.
local function settleLink(entry, untold)
    entry.done = true
    visit.pendingCount, visit.linkCount = visit.pendingCount - 1, visit.linkCount - 1
    if untold then
        visit.variantGaps = visit.variantGaps + 1
        visit.versions.gone[entry.itemID] = true
    end
end

local function dropLinks()
    if visit.linkCount == 0 then return end
    for i = 1, #visit.pending do
        local entry = visit.pending[i]
        if entry.link and not entry.done then settleLink(entry, true) end
    end
end

-- Answers whether the entry left the queue and, if not, whether it still waits on the client.
local function retryEntry(entry, info, timeLeftAt, linkAt)
    if entry.done then return true end
    if entry.link then
        local ok, link = false, nil
        if linkAt then ok, link = pcall(linkAt, entry.index) end
        if not ok or link == nil then return false, true end
        settleLink(entry)
        variantRead.file(entry.itemID, entry.unit, link)
        return true
    end
    local row, _, itemID, _, loading = extractRow(entry.index, info, timeLeftAt, linkAt)
    -- A second answer can replace the list under the queue. A row that now names another item is
    -- not the queued listing, so the queued item counts as refused: it is neither exported whole
    -- nor priced.
    if entry.itemID and itemID and itemID ~= entry.itemID then
        entry.done = true
        visit.pendingCount = visit.pendingCount - 1
        if entry.tail then visit.tailPendingCount = visit.tailPendingCount - 1 end
        if not visit.replaced[entry.itemID] then
            visit.replaced[entry.itemID] = true
            visit.refusedItems[#visit.refusedItems + 1] = entry.itemID
        end
        return true
    end
    if not row then return false, loading end
    entry.done = true
    visit.pendingCount = visit.pendingCount - 1
    if entry.tail then visit.tailPendingCount = visit.tailPendingCount - 1 end
    bankRow(row)
    return true
end

-- Answers the entries still queued.
local function retryList(list)
    local info, timeLeftAt = rowReaders()
    local linkAt = variantRead.reader()
    local remaining = {}
    for i = 1, #list do
        local entry = list[i]
        if not retryEntry(entry, info, timeLeftAt, linkAt) then
            remaining[#remaining + 1] = entry
        end
    end
    return remaining
end

-- An item's rows wait on one load, so the first that still waits stands for the others in this
-- pass. A row with impossible values waits for nothing, and a missing link says nothing of a row
-- whose figures have not come.
local function sweepPending()
    local info, timeLeftAt = rowReaders()
    local linkAt = variantRead.reader()
    local list, remaining, waiting, linkless = visit.pending, {}, {}, {}
    local last = #list
    for i = 1, last do
        local entry = list[i]
        local itemID = entry.itemID
        if not (itemID and (waiting[itemID] or entry.link and linkless[itemID])) then
            local left, loading = retryEntry(entry, info, timeLeftAt, linkAt)
            if not left and loading and itemID then
                (entry.link and linkless or waiting)[itemID] = true
            end
        end
        if not entry.done then remaining[#remaining + 1] = entry end
    end
    -- A row kept in this pass may have queued its link past the pass's end.
    for i = last + 1, #list do remaining[#remaining + 1] = list[i] end
    visit.pending = remaining
    return visit.pendingCount
end

local function sweepItem(itemID)
    local bucket = visit.pendingByItem[itemID]
    if not bucket then return end
    local remaining = retryList(bucket)
    visit.pendingByItem[itemID] = (#remaining > 0) and remaining or nil
end

-- The client could not load the item at all, as for one that does not exist. The export lacks its
-- rows, so the visit ends unresolved and its record names the item.
local function refuseItem(itemID)
    local bucket = visit.pendingByItem[itemID]
    visit.pendingByItem[itemID] = nil
    if not bucket then return end
    local refused = 0
    for i = 1, #bucket do
        local entry = bucket[i]
        if entry.link and not entry.done then
            settleLink(entry, true)
        elseif not entry.done then
            entry.done = true
            refused = refused + 1
            if entry.tail then visit.tailPendingCount = visit.tailPendingCount - 1 end
        end
    end
    if refused == 0 then return end
    visit.pendingCount = visit.pendingCount - refused
    visit.refusedItems[#visit.refusedItems + 1] = itemID
end

-- Counted from the start of the retry, not of the read, or a long read would leave it no pass.
local function resolveDeadlineReached()
    local now = BBB:ServerNow()
    local startedAt = visit.resolveStartedAt
    if type(now) ~= "number" or type(startedAt) ~= "number" then return false end
    return (now - startedAt) >= RESOLVE_MAX_SECONDS
end

local finishOrWait

-- Progress includes the rows the load event resolved between two passes, which is most of them.
local function armResolveTick(forGeneration)
    -- Retires a pass armed before the read went on (`endStands`).
    visit.resolveArm = (visit.resolveArm or 0) + 1
    local forArm = visit.resolveArm
    local armed = BBB.ClientAfter and BBB.ClientAfter(RESOLVE_TICK_SECONDS, function()
        if not visit or visit.generation ~= forGeneration or visit.settleOwed
            or visit.resolveArm ~= forArm then
            return
        end
        sweepPending()
        local progressed = visit.pendingCount < visit.pendingAtPass
        visit.idlePasses = progressed and 0 or visit.idlePasses + 1
        visit.pendingAtPass = visit.pendingCount
        finishOrWait()
        if progressed and visit and visit.generation == forGeneration then
            notifyScanState()
        end
    end)
    if armed then return true end
    -- No timer: settle on what was read rather than wait for an event that may never come.
    visit.noTurns = true
    dropLinks()
    if visit.pendingCount == 0 then
        settleRead()
    else
        settle("replicate-unresolved", false)
    end
    return false
end

-- `final` is a logout, after which no pass can run.
finishOrWait = function(final)
    if not visit then return end
    local outstanding = visit.pendingCount
    if outstanding == 0 then
        visit.unresolved = 0
        settleRead()
        return
    end
    if final or visit.idlePasses >= RESOLVE_IDLE_PASSES or resolveDeadlineReached() then
        dropLinks()
        outstanding = visit.pendingCount
        -- Only rows within the export's limit count as lost. An unresolved one past it still
        -- withholds its item's price.
        local tail = visit.tailPendingCount
        if outstanding - tail == 0 then
            visit.unresolved = 0
            settleRead()
            return
        end
        visit.unresolved = outstanding - tail
        settle("replicate-unresolved", false)
        return
    end
    armResolveTick(visit.generation)
end

-- ── The market read ─────────────────────────────────────────────────────────

-- One turn of the read; true once it is over. An unbounded read, for when no later turn will come,
-- takes up to a quarter of the row limit past it and never more than UNBOUNDED_READ_ROWS_MAX rows.
-- If it leaves any (`tailUnread`), no price is published and WoW Forever exports nothing.
local function readRows()
    local info, timeLeftAt = rowReaders()
    local linkAt = variantRead.reader()
    local rowBudget = math.max(1, BBB.StoredBound(BBB.SCAN_ROWS_PER_TICK, 500))
    local budgetMs = BBB.StoredBound(BBB.SCAN_WORK_BUDGET_MS, 2)
    local clock = rawget(_G, "debugprofilestop")
    if type(clock) ~= "function" then clock = nil end
    local startedAt = clock and clock()
    local unbounded = visit.readUnbounded
    local tailAllowance = math.floor(visit.rowCap / 4)
    local tailRead = 0
    local processed = 0
    -- Whole items need every listing, so a list too long for one frame would keep nothing: read
    -- none of it.
    if unbounded and visit.wholeItems
        and visit.readLast - visit.readCursor + 1 > UNBOUNDED_READ_ROWS_MAX then
        visit.tailUnread = true
        return true
    end
    -- The client's indexes start at 0.
    while visit.readCursor <= visit.readLast do
        -- Past the limit the read goes on, for the prices and for whole items.
        local pastCap = #visit.rows >= visit.rowCap
        if pastCap then visit.truncated = true end
        if unbounded then
            if processed >= UNBOUNDED_READ_ROWS_MAX then
                visit.tailUnread = true
                return true
            end
            if pastCap then
                if tailRead >= tailAllowance then
                    visit.tailUnread = true
                    return true
                end
                tailRead = tailRead + 1
            end
        else
            if processed >= rowBudget then return false end
            -- Every other row, because reading the clock is a call into the client too.
            if clock and processed > 0 and processed % 2 == 0
                and clock() - startedAt >= budgetMs
            then
                return false
            end
        end
        local index = visit.readCursor
        visit.readCursor = index + 1
        processed = processed + 1
        local row, resolved, itemID, unnamed = extractRow(index, info, timeLeftAt, linkAt)
        if row then
            bankRow(row)
        elseif not resolved then
            queuePending(index, itemID, pastCap, unnamed)
        end
    end
    return true
end

local function finishRead()
    local early = visit.refusedDuringRead
    if early then
        for i = 1, #early do refuseItem(early[i]) end
        visit.refusedDuringRead = nil
    end
    notifyScanState()
    -- A list never proven whole keeps nothing, so no row is worth resolving.
    if visit.listUnproven then
        settleRead()
        return
    end
    visit.resolveStartedAt = BBB:ServerNow()
    visit.idlePasses = 0
    visit.pendingAtPass = visit.pendingCount
    finishOrWait()
end

-- Settles with what was read, never as complete; without this the visit would never end.
local function settleRaisedRead(forGeneration)
    if not visit or visit.generation ~= forGeneration then return end
    if visit.priceOnly then
        visit.unresolved = math.max(0,
            (tonumber(visit.listingsSeen) or 0) - (visit.readCursor or 0))
        settlePrices("replicate-unresolved", false)
        return
    end
    visit.unresolved = math.max(0, (tonumber(visit.listingsSeen) or 0) - #visit.rows)
    -- It raised while settling: the export was chosen for a read that had not raised.
    if visit.choice then
        visit.choice, visit.settleOwed, visit.packer, visit.packLater = nil, nil, nil, nil
    end
    -- What was read before the raise proves no item's cheapest.
    visit.readRaised = true
    settle("replicate-unresolved", false)
end

-- One turn of the read, and the timer for the next. Without a timer the rest is read now,
-- unbounded.
readTurn = function(forGeneration)
    if not visit or visit.generation ~= forGeneration then return end
    -- A close or logout may finish the read while a turn is still armed, which would then finish it
    -- twice.
    if visit.readFinished then return end
    local turnVisit = visit
    local ok, finished = pcall(function()
        local startedAt = profileNow()
        local read = readRows()
        noteWork(startedAt)
        if not read then return false end
        if onForever() and not visit.tailUnread then
            -- An unbounded read has no later turn, so a list that grew under it is unproven.
            local ending = listEnd(not visit.readUnbounded)
            if ending == "more" then return false end
            if ending == "wait" then return "wait" end
        end
        visit.readFinished = true
        -- Lets the settle weigh this whole turn for /bbb perf.
        turnVisit.turnStartedAt = startedAt
        finishRead()
        return true
    end)
    if not ok then settleRaisedRead(forGeneration) end
    turnVisit.turnStartedAt = nil
    if not ok then return end
    if finished == true or not visit or visit.generation ~= forGeneration then return end
    notifyScanState()
    if finished == "wait" then
        local waited = BBB.ClientAfter and BBB.ClientAfter(RESOLVE_TICK_SECONDS, function()
            readTurn(forGeneration)
        end)
        if not waited then
            visit.readUnbounded = true
            readTurn(forGeneration)
        end
        return
    end
    local armed = BBB.ClientAfter and BBB.ClientAfter(0, function()
        readTurn(forGeneration)
    end)
    if not armed then
        visit.readUnbounded = true
        readTurn(forGeneration)
    end
end

-- "hold" once after each growth, "wait" while the count stands on a multiple of LIST_BATCH,
-- "unproven" where a list that grew still does after the waits, or the house closed during them,
-- and nil where the read is whole. A list never seen to grow is taken as whole after the wait.
local function priceEnd()
    local seen = visit.listingsSeen
    if visit.grew and visit.heldCount ~= seen then return "hold" end
    if seen < 1 or seen % LIST_BATCH ~= 0 then return nil end
    if visit.edgeCount ~= seen then visit.edgeCount, visit.endChecks = seen, 0 end
    if not houseOpen then return "unproven" end
    if visit.endChecks >= LIST_SETTLE_CHECKS then return visit.grew and "unproven" or nil end
    visit.endChecks = visit.endChecks + 1
    return "wait"
end

-- One turn of the price-only read, and the timer for the next. Without a timer the read ends there,
-- since part of a list prices nothing.
local priceTurn
priceTurn = function(forGeneration)
    if not visit or visit.generation ~= forGeneration or visit.readFinished
        or visit.holding
    then
        return
    end
    local turnVisit = visit
    local ok, ended = pcall(function()
        local startedAt = profileNow()
        local read = readPriceRows()
        noteWork(startedAt)
        if read == false then return false end
        local ending = read == true and priceEnd() or nil
        if ending == "hold" or ending == "wait" then return ending end
        visit.readFinished = true
        notifyScanState()
        if read == "gone" then
            settlePrices("replicate-list-gone", false)
        elseif ending == "unproven" then
            settlePrices("replicate-unresolved", false)
        else
            settlePrices("replicate-complete", true)
        end
        return true
    end)
    if not ok then
        settleRaisedRead(forGeneration)
        return
    end
    if ended == true or not visit or visit ~= turnVisit then return end
    notifyScanState()
    local armed
    if ended == "hold" or ended == "wait" then
        visit.holding, visit.heldCount = true, visit.listingsSeen
        local pause = ended == "hold" and PRICE_SETTLE_SECONDS or RESOLVE_TICK_SECONDS
        armed = BBB.ClientAfter and BBB.ClientAfter(pause, function()
            if not visit or visit.generation ~= forGeneration or not visit.holding then return end
            visit.holding = nil
            priceTurn(forGeneration)
        end)
    else
        armed = BBB.ClientAfter and BBB.ClientAfter(0, function() priceTurn(forGeneration) end)
    end
    if not armed then settlePrices("replicate-cut-short", false) end
end

-- Reads the rest in this frame, because no later turn is sure to come: a /reload closes the house
-- and then drops every timer. After a close (`packLater`) the rows are packed over later frames. A
-- price-only read is left to go on for as long as the list answers.
local function completeReadNow(packLater)
    if not visit or not visit.read or visit.readFinished or visit.priceOnly then return end
    visit.readUnbounded = true
    if packLater then
        -- Listings left unread now are the close's doing, which the record says.
        visit.closeRead = true
        if visit.packer then visit.packLater = true end
    end
    readTurn(visit.generation)
end

-- Ends the visit in this frame, because its later turns will not run: the read, the packing and one
-- last pass of the retry.
local function finishVisitNow()
    if not visit then return end
    if visit.priceOnly then
        -- A finished read is packed and stored now; an unfinished one publishes nothing. A visit
        -- with no answer yet is left as it is.
        if visit.packing then
            visit.packing:step(math.huge)
            storePrices()
        elseif visit.read and not visit.readFinished then
            settlePrices("replicate-cut-short", false)
        end
        return
    end
    visit.packNow = true
    completeReadNow()
    if visit and visit.settleOwed then
        local owed = visit.settleOwed
        visit.settleOwed = nil
        settle(owed[1], owed[2])
        return
    end
    if visit and visit.readFinished then
        sweepPending()
        finishOrWait(true)
    end
end

-- From 0 to 2^53, whatever the client answered; a fraction rounds down.
local function wholeCount(n)
    if n ~= n or n <= 0 then return 0 end
    if n >= 2 ^ 53 then return 2 ^ 53 end
    return floor(n)
end

local function readMarket()
    local count = houseCall("GetNumReplicateItems")
    local total = 0
    if count then
        local ok, n = pcall(count)
        total = wholeCount((ok and tonumber(BBB.PlainValue(n))) or 0)
    end
    -- The client can fire an update on an old list. A matching count alone cannot date it.
    if visit.retail and (not visit.ownRequestSeen or visit.before == nil or visit.before == total) then
        visit.retail.capture = nil
    end
    visit.listingsSeen = total
    visit.readCursor = 0
    visit.readLast = total - 1
    -- Nothing is exported, so there is no limit and every listing is held.
    if visit.keptHere then visit.rowCap = total end
    noteVisit("listingsSeen", total)
    if visit.priceOnly then
        priceTurn(visit.generation)
    else
        readTurn(visit.generation)
    end
end

-- ── Asking for the market ───────────────────────────────────────────────────

local function sayNeutralHouse()
    BBB:Print(BBB.LocaleLabel("SCANMSG_NEUTRAL_HOUSE",
        "Neutral auction houses are not scanned: use your faction's."))
end

local function sayUnidentifiedHouse()
    BBB:Print(BBB.LocaleLabel("SCANMSG_UNIDENTIFIED_HOUSE",
        "Can't tell which auction house this is. Use your faction's."))
end

local function sayAllowanceWait(wait)
    BBB:Print(BBB.FormatLabel("SCANMSG_REPLICATE_WAIT",
        "One whole-market scan every 15 min: the next in %d min.",
        math.max(1, math.ceil(wait / 60))))
end

-- Wired by the first request, not at login: the house may be known only later, and no request may
-- go out with nobody listening. A private frame, because AceEvent keeps one handler per event and
-- other modules use two of these.
local function wireEvents()
    if eventFrame or type(_G.CreateFrame) ~= "function" then return end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" or type(frame.RegisterEvent) ~= "function"
        or type(frame.SetScript) ~= "function"
    then
        return
    end
    frame:SetScript("OnEvent", function(_, event, ...)
        -- Contained, since a raw OnEvent script runs in the client's own dispatch.
        if event == "REPLICATE_ITEM_LIST_UPDATE" then
            pcall(BBB.OnReplicateListUpdate, BBB)
        elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
            pcall(BBB.OnReplicateThrottleReady, BBB)
        elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
            pcall(BBB.OnReplicateThrottleDropped, BBB)
        elseif event == "ITEM_DATA_LOAD_RESULT" then
            pcall(BBB.OnReplicateItemDataLoaded, BBB, event, ...)
        end
    end)
    eventFrame = frame
    -- One pcall each: registering an unknown event raises.
    for _, event in ipairs({
        "REPLICATE_ITEM_LIST_UPDATE",
        "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
        "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
        "ITEM_DATA_LOAD_RESULT",
    }) do
        pcall(frame.RegisterEvent, frame, event)
    end
end

-- `kind` is `houseKind`, false where the house could not be told, nil where it was not noted.
local function noteAsked(region, house, kind)
    return { at = BBB:ServerNow(), frame = frameNow(), region = region, house = house,
        kind = kind }
end

local function notedKind(kind)
    if kind == "faction" or kind == "neutral" or kind == false or kind == "mixed" then
        return kind
    end
    return nil
end

-- The frame clock is not saved: it means nothing in the next session.
local function saveAsked(prefix, asked)
    local scanner = scannerSection()
    if not scanner then return end
    scanner[prefix .. "At"] = asked and asked.at or nil
    scanner[prefix .. "Region"] = asked and asked.region or nil
    scanner[prefix .. "House"] = asked and asked.house or nil
    scanner[prefix .. "Unread"] = asked and asked.unread or nil
    -- Only WoW Forever uses the kind.
    if onForever() then scanner[prefix .. "Kind"] = asked and notedKind(asked.kind) end
end

local function savedAsked(scanner, prefix)
    local at = tonumber(scanner[prefix .. "At"])
    local age = stampAge(at, BBB:ServerNow())
    if not at or (age and age >= REPLICATE_ALLOWANCE_SECONDS) then
        saveAsked(prefix, nil)
        return nil
    end
    local region, house = scanner[prefix .. "Region"], scanner[prefix .. "House"]
    -- The opening it could still have been read at is over.
    local unread = scanner[prefix .. "Unread"] == true or nil
    return { at = at, region = type(region) == "string" and region or nil,
        house = house == "Neutral" and house or nil, unread = unread, closed = unread,
        kind = notedKind(scanner[prefix .. "Kind"]), restored = true }
end

-- A request whose window has run out is dropped. The events are wired for one that comes back, so
-- that its answer is heard.
local function restoreAsked()
    if askedRestored then return end
    local scanner = scannerSection()
    if not scanner then return end
    askedRestored = true
    ownAsked = ownAsked or savedAsked(scanner, "ownAsked")
    foreignAsked = foreignAsked or savedAsked(scanner, "foreignAsked")
    if ownAsked or foreignAsked then wireEvents() end
end

local function setOwnAsked(asked)
    ownAsked = asked
    saveAsked("ownAsked", asked)
end

local function setForeignAsked(asked)
    foreignAsked = asked
    saveAsked("foreignAsked", asked)
end

-- Another addon may ask before Scanner.lua has read the house, so the request's market is filled in
-- here, while the same opening lasts. After a close it can no longer be known.
local function readForeignAsked()
    local asked = foreignAsked
    if not asked or not asked.unread or asked.closed then return end
    if not answersTrue("IsAuctionHouseOpen") then return end
    if not asked.atOpen and (asked.frame == nil or asked.frame ~= frameNow()) then return end
    local region = BBB.ClientCall(BBB.GetUploadRegionKey, BBB)
    if type(region) ~= "string" then return end
    asked.region, asked.house, asked.unread, asked.atOpen = region, houseTag(), nil, nil
    asked.kind = houseKind() or false
    saveAsked("foreignAsked", asked)
end

-- By the server clock, else the frame clock, else the whole window.
local function askedWait(asked)
    local age = stampAge(asked.at, BBB:ServerNow())
    if not age then
        local frame = frameNow()
        age = asked.frame and frame and frame >= asked.frame and frame - asked.frame or 0
    end
    return REPLICATE_ALLOWANCE_SECONDS - age
end

-- What a noted request says of its house on WoW Forever: "faction", "goblin", "unnamed" (it could
-- not be told, on an install that has read a faction house), "mixed" (requests to two markets met
-- in the one slot), or nil for a note without a kind, which is compared by region and tag alone.
local function noteClass(asked)
    local kind = asked.kind
    if kind == "mixed" or kind == "faction" then return kind end
    if kind == "neutral" then return "goblin" end
    if kind == false then
        return answersTrue("FactionHouseReadProven") and "unnamed" or "faction"
    end
    return nil
end

-- Whether `asked` names the market of the note already held. A held note without a kind gives way
-- to any. A new one without a kind replaces only a faction note, which holds back no visit to the
-- faction house. Otherwise tag and class must agree.
local function sameMarket(held, asked)
    local heldClass, askedClass = noteClass(held), noteClass(asked)
    if heldClass == nil then return true end
    if askedClass == nil then return heldClass == "faction" end
    return held.house == asked.house and heldClass == askedClass
end

-- Seconds until this market may be asked, or nil for now. The answer event names no request, so
-- while another market's answer is owed the next list may be that market's, and would be filed
-- under this one. A request to the same market passes. An unread note counts as this market, unless
-- on WoW Forever its class says that it was another house.
local function otherMarketWait(region, house)
    restoreAsked()
    readForeignAsked()
    local forever = onForever()
    local longest = nil
    local function owed(asked)
        if not asked then return end
        local unread = asked.unread
        local same = (asked.region == region or (unread and asked.region == nil))
            and (asked.house == house or (unread and asked.house == nil))
        if same and forever then
            local class = noteClass(asked)
            if house == nil then
                same = class == nil or class == "faction"
            elseif unread and class ~= nil then
                same = class == "goblin"
            end
        end
        if same then return end
        local wait = askedWait(asked)
        if wait > 0 and (not longest or wait > longest) then longest = wait end
    end
    owed(ownAsked)
    owed(foreignAsked)
    return longest
end

-- The hook on `ReplicateItems`: a request we did not send. The server ignores one inside the
-- allowance window, so only one outside it is noted. WoW Forever keeps one slot: requests to two
-- markets make a "mixed" note, which holds every visit until its window ends and is never read.
local function noteForeignRequest()
    if sendingOwn then
        if visit and visit.retail and visit.retail.capture then
            if visit.ownRequestSeen then visit.retail.capture = nil end
            visit.ownRequestSeen = true
        end
        return
    end
    -- The answer identifies no sender, even if the competing request was to this same house.
    if visit and visit.retail then visit.retail.capture = nil end
    if not replicateLaneSupported() or allowanceWait() then return end
    local region = BBB.ClientCall(BBB.GetUploadRegionKey, BBB)
    local atOpen = answersTrue("IsAuctionHouseOpen")
    local asked = noteAsked(region, houseTag())
    local forever = onForever()
    if type(region) ~= "string" or not atOpen then
        asked.house, asked.unread, asked.atOpen = nil, true, atOpen or nil
        if forever and atOpen then asked.kind = houseKind() or false end
    else
        asked.kind = houseKind() or false
    end
    if forever then
        restoreAsked()
        readForeignAsked()
        local held = foreignAsked
        if held and askedWait(held) > 0 and not sameMarket(held, asked) then
            asked = noteAsked(asked.region, nil, "mixed")
        end
    end
    asked.before = retailOrForever() and listCountNow() or nil
    setForeignAsked(asked)
    wireEvents()
end

-- Reads the gate again while a request waits, in case the event never comes. The answer deadline
-- ends the visit and with it the reads.
local function armGateRecheck()
    if not visit or visit.gateRecheckArmed then return end
    local seconds = (visit.gateRechecks or 0) >= GATE_RECHECK_MAX and GATE_RECHECK_SLOW_SECONDS
        or GATE_RECHECK_SECONDS
    local forGeneration = visit.generation
    visit.gateRecheckArmed = true
    local armed = BBB.ClientAfter and BBB.ClientAfter(seconds, function()
        if not visit or visit.generation ~= forGeneration then return end
        visit.gateRecheckArmed = false
        if not visit.waitingForThrottle or visit.requested or visit.read then return end
        visit.gateRechecks = (visit.gateRechecks or 0) + 1
        if throttleReady() == false then
            armGateRecheck()
            return
        end
        pcall(BBB.OnReplicateThrottleReady, BBB)
    end)
    if not armed then visit.gateRecheckArmed = false end
end

-- Asked before the request, so that the allowance is not spent on rows the store would refuse
-- because the realm or faction cannot be read. With `current`, the visit in hand ends unsent.
local function identityRefused(manual, current)
    if BBB.FIRST_OPEN ~= true or type(shared.identityBankable) ~= "function" then return false end
    local ok, bankable = pcall(shared.identityBankable)
    if ok and bankable then return false end
    if current then settle("identity", false) end
    if manual then
        BBB:Print(BBB.LocaleLabel("SCANMSG_IDENTITY_NOT_ASKED",
            "Not scanned: realm or faction could not be read."))
    end
    records.settleEmpty(manual, "identity")
    return true
end

local beginVisit
local requestMarket

-- The scan's destination changed before its request went out, so it begins again, once, under the
-- consent as it now stands. Answers whether a request is in flight.
local function beginAgain(announce)
    local old = visit
    old.spoiled, old.quiet = true, true
    settle("no-consent", false)
    if restart.running or not (old.manual or BBB:AutoscanEnabled() == true) then return false end
    restart.running = true
    local ok, sent = pcall(function()
        if not beginVisit(old.manual) then return false end
        visit.shown = old.shown
        return requestMarket(announce)
    end)
    restart.running = false
    return ok and sent == true
end

-- Answers whether anything is now in flight. `announce` is for a typed command, which has no window
-- to show the state.
requestMarket = function(announce)
    if not visit or visit.requested then return true end
    -- A repeat needs the consent the visit began under. A first request needs the destination it
    -- began with.
    if visit.region == nil then
        -- It could never be stored, so it must not spend the allowance.
        settle("ruleset", false)
        return false
    elseif visit.sent then
        if not laneHolds(visit) or not answersTrue("ScanSweepAllowed", visit.region) then
            visit.spoiled = true
            settle("no-consent", false)
            return false
        end
    elseif sweepDestination(visit.region) ~= visit.dest then
        return beginAgain(announce)
    end
    -- On WoW Forever a first request takes the tag and kind of the house open now, so that the
    -- checks below judge the house really asked. A repeat keeps the house it first asked.
    if not visit.resent and onForever() then
        local kind = houseKind()
        if answersTrue("IsAuctionHouseOpen") then
            local tag = houseTag(visit.dest)
            if tag ~= visit.house or kind ~= visit.houseKind then
                visit.house, visit.houseKind = tag, kind
                if visit.record then visit.record.key = recordKey() end
            end
        end
    end
    -- Every request passes here, so a visit that waited and was carried to a goblin house ends
    -- unsent.
    if not visit.house and answersTrue("IsNeutralAuctionHouse") then
        local manual = visit.manual
        settle("neutral-house", false)
        if manual then sayNeutralHouse() end
        return false
    end
    -- The listings of a house that cannot be named could be any market's.
    if answersTrue("IsUnidentifiedAuctionHouse") then
        settle("unidentified-house", false)
        if announce then sayUnidentifiedHouse() end
        return false
    end
    if identityRefused(visit.manual, true) then return false end
    -- Not for a repeat. While a first request waited, another answer may have spent the allowance,
    -- or another market may be owed one.
    if not visit.resent then
        local wait = allowanceWait() or otherMarketWait(visit.region, visit.house)
        if wait then
            local manual = visit.manual
            settle("allowance-spent", false)
            if manual then sayAllowanceWait(wait) end
            return false
        end
    end
    local replicate = houseCall("ReplicateItems")
    if not replicate then
        -- There is nothing to fall back to: item searches may not be used to read a whole house.
        settle("no-replicate-api", false)
        return false
    end
    -- Before the wait as well: the gate's reopening is heard on the same frame.
    wireEvents()
    local gate = throttleReady()
    if gate == false then
        visit.waitingForThrottle = true
        armGateRecheck()
        -- Only at the first wait, or repeated ones could put the deadline off without end.
        if visit.answerArm == nil then armAnswerDeadline() end
        if announce then
            BBB:Print(BBB.LocaleLabel("SCANMSG_THROTTLE_BUSY",
                "Can't query the auction house right now. Wait a few seconds."))
        end
        notifyScanState()
        return true
    end
    visit.waitingForThrottle = false
    visit.requested, visit.sent = true, true
    -- A request sent through an open gate has left the client, so a drop reported later is another
    -- sender's. MoP Classic is left out: there a drop always earns one repeat.
    visit.sentOpen = gate == true and retailOrForever()
    -- The list loaded now, which an event may still find before the answer comes (`oldListStands`).
    visit.before = retailOrForever() and listCountNow() or nil
    if visit.retail then shared.retail.checkCapture(visit) end
    sendingOwn = true
    local ok = pcall(replicate)
    sendingOwn = false
    if not ok then
        settle("replicate-refused", false)
        return false
    end
    local ownKind
    if onForever() then ownKind = visit.houseKind or false end
    local asked = noteAsked(visit.region, visit.house, ownKind)
    asked.before, asked.dest, asked.manual = visit.before, visit.dest, visit.manual
    setOwnAsked(asked)
    -- The server owes the answer from here, so the deadline starts afresh.
    armAnswerDeadline()
    if announce then
        BBB:Print(BBB.LocaleLabel("SCANMSG_START_FULL", "Reading the whole auction house…"))
    end
    -- The wait for the answer is the longest part of a scan, so surfaces hear of it now.
    notifyScanState()
    return true
end

-- Answers the visit, or nil. `foreign`: another addon's answer is already in hand, so there is no
-- request and no allowance to wait for.
beginVisit = function(manual, foreign)
    if not replicateLaneSupported() then return nil end
    local region = BBB:GetUploadRegionKey()
    -- A market whose ruleset cannot be confirmed is one the store would refuse, so it must not
    -- spend the allowance. A refusal can change the region, so it is read again.
    if region and type(BBB.ConfirmRulesetKey) == "function"
        and not BBB:ConfirmRulesetKey(region) then
        region = BBB:GetUploadRegionKey()
        if region and not BBB:ConfirmRulesetKey(region) then region = nil end
    end
    if not region or not BBB:ScanSweepAllowed(region) then
        if manual then
            if not region or not BBB:HasSweepLane(region) then
                BBB:Print(BBB.LocaleLabel("STATUS_SCAN_UNSUPPORTED",
                    "Auction scan sharing is not available for this game version or region")
                    .. ".")
            elseif BBB:CollectionPolicyUnwritten() then
                -- The desktop app has not written a policy yet.
                BBB:Print(BBB:PolicyUnwrittenText() .. ".")
            else
                BBB:Print(BBB.LocaleLabel("STATUS_SCAN_SHARING_OFF",
                    "Auction scans are not collected; open the BootyBayBroker"
                    .. " desktop app and follow its prompts, then /reload") .. ".")
            end
        end
        return nil
    end
    if identityRefused(manual) then return nil end
    -- A request away from an auctioneer spends the allowance on nothing.
    if manual and not houseSeenNow() then
        BBB:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
            "Open the auction house first. A scan reads the auctioneer's listing."))
        return nil
    end
    -- A goblin house is a market of its own: where it cannot be filed as one, no visit starts.
    -- Another addon's answer has no destination, since it always stays on this computer.
    local dest = not foreign and sweepDestination(region) or nil
    local house = houseTag(dest)
    if not house and answersTrue("IsNeutralAuctionHouse") then
        if manual then sayNeutralHouse() end
        return nil
    end
    -- Its listings could be any market's.
    if answersTrue("IsUnidentifiedAuctionHouse") then
        if manual then sayUnidentifiedHouse() end
        return nil
    end
    -- Nothing is asked inside the allowance window, or while another market is owed its answer.
    if foreign then
        if house then return nil end
    else
        local wait = allowanceWait() or otherMarketWait(region, house)
        if wait then
            if manual then sayAllowanceWait(wait) end
            return nil
        end
    end
    -- There is one visit at a time, and the new request replaces the list that the old one's queued
    -- rows would be read from.
    if visit and visit.read then finishVisitNow() end
    generation = generation + 1
    -- Read once, so that the whole visit works to one limit.
    local rowCap = maxRows()
    -- WoW Forever exports whole items. Elsewhere an incomplete scan is exported as far as it fits,
    -- and still earns the player delivered prices.
    local wholeItems = records.sweepIsFeed()
    -- The limit bounds only what an upload carries, so a scan kept here has none.
    local keptHere = wholeItems and (foreign or dest == "kept" or dest == "local") or nil
    local priceOnly = answersTrue("RetailOwnScanMarket", region)
    -- Versions are read for an upload whose desktop app takes them, or for a scan kept here that
    -- keeps their prices.
    local variants = nil
    if keptHere then
        variants = keepsVersions() and variantRead.reads() and variantRead.items() or nil
    elseif wholeItems and not priceOnly and type(records.variantsOpen) == "function"
        and records.variantsOpen() then
        variants = variantRead.items()
    end
    visit = {
        generation = generation,
        region = region,
        priceOnly = priceOnly or nil,
        foreign = foreign or nil,
        dest = dest,
        -- For the price-only read: whether each item is priced, asked at its first listing with a
        -- buyout, items with an impossible listing, and listings that named no item.
        verdicts = priceOnly and {} or nil,
        withheld = priceOnly and {} or nil,
        retail = priceOnly and shared.retail.begin() or nil,
        unnamed = 0,
        -- "Neutral" for a goblin house filed as its own market, else nil. Read again only while the
        -- request is unsent.
        house = house,
        -- An opening or a repeat belongs to this visit only at the house its request went to.
        houseKind = houseKind(),
        manual = manual and true or false,
        -- Begun after a withdrawal, so the scan stays on this computer anyway.
        underRevocation = marketRevoked() or nil,
        startedAt = BBB:ServerNow(),
        requested = false,
        waitingForThrottle = false,
        -- Set at the house's answer, as is `readAt`, its time, which dates the scan.
        read = false,
        rowCap = not keptHere and rowCap or nil,
        wholeItems = wholeItems,
        keptHere = keptHere,
        truncated = false,
        -- An unbounded read left listings unread, so no price is published.
        tailUnread = false,
        rows = {},
        pending = {},
        pendingByItem = {},
        pendingCount = 0,
        -- How many of them lie past the export's limit.
        tailPendingCount = 0,
        -- Items the client refused to load, then those whose queued listing the list no longer
        -- holds.
        refusedItems = {},
        replaced = {},
        wanted = {},
        -- Items read by their figures alone, whose data is asked for once the scan is over.
        metUnloaded = {},
        loadLater = {},
        priceMap = {},
        -- Set only where the desktop app takes packed rows and this visit exports some.
        packer = not priceOnly and not foreign and dest ~= "kept" and not keptHere
            and records.newPacker() or nil,
        variants = variants,
        -- What a scan kept here files its versions in, and how many queued entries wait for a link
        -- alone.
        versions = variants and keptHere and { units = {}, counts = {}, gone = {} } or nil,
        linkCount = 0,
        variantRows = 0,
        variantGaps = 0,
        variantUnread = 0,
        -- What `keepWholeItems` chooses from.
        itemRows = {},
        itemOrder = {},
        partialItems = {},
        listingsSeen = 0,
        unresolved = 0,
        resolveStartedAt = nil,
    }
    if priceOnly and manual and not foreign and replicateHooked
        and not (ownAsked and askedWait(ownAsked) > 0)
        and not (foreignAsked and askedWait(foreignAsked) > 0) then
        shared.retail.startCapture(visit)
    end
    visit.record = beginVisitRecord()
    return visit
end

-- ── Event handlers ──────────────────────────────────────────────────────────

-- Call only while the gate reads open, so that `requested` is not cleared for a request that cannot
-- go out.
local function sendParkedRequest()
    visit.requested = false
    requestMarket(visit.manual and not visit.shown)
    notifyScanState()
end

function BBB:OnReplicateAuctionHouseShow()
    if not replicateLaneSupported() then return end
    -- The ruleset checkpoint (Core.lua) comes before the scan may wait for a rest: a price held
    -- under the market the session began in would hold it back, and stand on screen meanwhile.
    if type(self.OnRulesetCheckpoint) == "function" then pcall(self.OnRulesetCheckpoint, self) end
    -- Set before the checks below: a visit already under way belongs to this opening even where no
    -- new one may start.
    houseOpen = true
    readForeignAsked()
    local tag, kind = houseTag(visit and visit.dest), houseKind()
    -- A request not sent yet will ask this house, so it takes this house's tag and kind.
    if visit and not visit.requested then
        visit.house, visit.houseKind = tag, kind
        if visit.record then visit.record.key = recordKey() end
    end
    -- At the house it asked, a visit still owed or reading its answer belongs to this opening too:
    -- a second request could replace the list during the read. A house that cannot be told never
    -- takes over a faction house's visit, nor the reverse.
    local owed = visit and visit.requested and not visit.read and not answerOverdue()
    if visit and tag == visit.house and kind == visit.houseKind and (visit.read or owed) then
        if visit.record then visit.record.ahClosedAt = nil end
        -- A repeat held back at the close goes out now, since nothing at an opening is sure to
        -- raise the event it waits for.
        if visit.waitingForThrottle and not visit.read and throttleReady() ~= false then
            sendParkedRequest()
        end
        return
    end
    -- The answer still owed is another house's, so this one is asked nothing.
    if owed then return end
    -- Checked here because Scanner.lua stands down on this client before its own check. A scan the
    -- player asks for ignores it.
    if not self:AutoscanEnabled() then return end
    -- A scan that is not uploaded can wait until the player rests: ScanRest.lua starts it later.
    if not visit and type(shared.restBeforeScan) == "function" and shared.restBeforeScan() then
        if onForever() then pcall(late.startHeld) end
        return
    end
    if not beginVisit(false) then return end
    requestMarket()
    notifyScanState()
end

function BBB:StartReplicateScan(manual, shown)
    if not replicateLaneSupported() then return end
    -- Checked here too, for a client whose timer never fired. Silent, since a fresh scan follows.
    if visit and answerOverdue() then settleAnswerTimeout(false) end
    if visit then
        -- Already running: it now reports to the player, and nothing more is asked.
        if manual then
            visit.manual = true
            visit.shown = shown == true
            if not visit.requested then
                -- Still waiting at the gate: the press tries it again.
                requestMarket(not visit.shown)
            elseif not visit.shown then
                self:Print(BBB.LocaleLabel("SCANMSG_ALREADY_RUNNING",
                    "A scan is already running. It will report when it finishes."))
            end
        end
        return
    end
    -- The Scan tab's own press over a spent allowance reads the house page by page instead
    -- (BrowseWalk.lua); a press while one reads asks nothing more.
    if manual and shown == true and type(self.BrowseWalkState) == "function" then
        local okState, walking = pcall(self.BrowseWalkState, self)
        if not okState or walking ~= nil then return end
        local okOffer, offered = pcall(self.BrowseWalkOffered, self)
        if okOffer and offered == true then
            pcall(self.StartBrowseWalk, self)
            return
        end
    end
    if not beginVisit(manual and true or false) then return end
    visit.shown = manual and shown == true
    requestMarket(manual and not visit.shown)
    notifyScanState()
end

-- True only after a close was seen, so a request waiting since before the first opening, or across
-- a /reload at the house, is not taken for one sent away.
local function houseSeenClosed()
    local f = BBB.IsAuctionHouseOpen
    if type(f) ~= "function" then return false end
    local ok, open = pcall(f, BBB)
    return ok and open == false
end

local function atVisitsHouse()
    return houseTag(visit.dest) == visit.house and houseKind() == visit.houseKind
end

function BBB:OnReplicateThrottleReady()
    if not visit or not visit.waitingForThrottle or visit.read then return end
    if throttleReady() == false then return end
    -- No auctioneer to ask: a first request ends unsent and spends nothing, a repeat waits for the
    -- next opening.
    if houseSeenClosed() then
        if not visit.requested then
            local manual = visit.manual
            settle("ah-closed", false)
            if manual then
                BBB:Print(BBB.LocaleLabel("SCANMSG_NEEDS_AUCTION_HOUSE",
                    "Open the auction house first. A scan reads the auctioneer's listing."))
            end
        end
        return
    end
    -- A repeat waits for the house it first asked.
    if visit.requested and not atVisitsHouse() then return end
    -- An event held back while the gate was shut turns out to be the answer, so nothing is asked
    -- again.
    if visit.requested and visit.heldBack then
        BBB:OnReplicateListUpdate()
        if not visit or visit.read then return end
    end
    sendParkedRequest()
end

local function resendAfterDrop()
    if not visit or not visit.requested or visit.read then return end
    if throttleReady() == false or houseSeenClosed() or not atVisitsHouse() then
        -- `requested` stays set, since the first request may still be answered.
        visit.waitingForThrottle = true
    else
        visit.requested = false
        requestMarket(false)
    end
    notifyScanState()
end

-- The event does not say whose message was dropped. A request sent through an open gate had already
-- left the client, so the drop is another sender's. Any other may be the one lost: it goes out
-- again, once, if no answer comes within the grace.
function BBB:OnReplicateThrottleDropped()
    if not visit or not visit.requested or visit.read then return end
    if visit.sentOpen then return end
    visit.dropSeen = true
    if visit.resent then return end
    visit.resent = true
    local forGeneration, forArm = visit.generation, visit.answerArm
    local armed = BBB.ClientAfter
        and BBB.ClientAfter(REPLICATE_RESEND_GRACE_SECONDS, function()
            if visit and visit.generation == forGeneration and visit.answerArm == forArm then
                resendAfterDrop()
            end
        end)
    if not armed then resendAfterDrop() end
end

-- Dates the last visit's record: /bbb status takes an undated one for a visit in progress.
function BBB:OnReplicateAuctionHouseClosed()
    if not replicateLaneSupported() then return end
    houseOpen = false
    if foreignAsked and foreignAsked.unread then foreignAsked.closed = true end
    if ownAsked then ownAsked.closed = true end
    -- First, while the answer can still be read.
    completeReadNow(true)
    local scanner = scannerSection()
    local record = scanner and scanner.lastVisit
    if type(record) ~= "table" or record.lane ~= "replicate" then return end
    if record.ahClosedAt ~= nil then return end
    record.ahClosedAt = BBB:ServerNow()
end

function BBB:OnReplicatePlayerLogout()
    if shared.retail then shared.retail.checkStore() end
    if not replicateLaneSupported() then return end
    finishVisitNow()
end

-- Read as the player's own scan only where its market is certain: noted this session, at this same
-- house, never at a goblin house, and with no other market owed an answer.
local function foreignReadable(asked)
    if type(asked) ~= "table" or asked.unread or asked.restored or asked.house ~= nil then
        return false
    end
    if asked.kind == nil or asked.kind == "neutral" then return false end
    -- An install that has read a faction house accepts only a request noted at one. Retail's
    -- reading names no house.
    if asked.kind ~= "faction" and answersTrue("FactionHouseReadProven") then return false end
    if not retailOrForever() or not houseSeenNow() then return false end
    local region = BBB.ClientCall(BBB.GetUploadRegionKey, BBB)
    if type(region) ~= "string" or region ~= asked.region or houseTag() ~= nil
        or (houseKind() or false) ~= asked.kind then
        return false
    end
    return otherMarketWait(region, nil) == nil
end

-- Whether another addon's request may still be answered.
shared.sweepDestination = sweepDestination
function shared.foreignScanOwed()
    local age = foreignAsked and stampAge(foreignAsked.at, BBB:ServerNow())
    return age ~= nil and age <= answerDeadline()
end

-- Opened as already answered: the same reader, limits and whole-read rule, and nothing is sent. A
-- visit of ours that waits unsent ends quietly, and a player who asked for it gets this one.
local function readForeign(asked)
    local waited = visit
    if waited then
        waited.spoiled, waited.quiet = true, true
        settle("no-consent", false)
    end
    if not beginVisit(false, true) then return end
    visit.requested, visit.read, visit.readAt = true, true, visit.startedAt
    visit.askedKind = asked.kind
    if waited then visit.manual, visit.shown = waited.manual, waited.shown end
    local forGeneration = visit.generation
    if not pcall(readMarket) then settleRaisedRead(forGeneration) end
end

-- Our own answer that came after its visit gave up is read where it can be no other list: the same
-- opening, market and destination, no other request, and a count that differs from the list before.
function late.readable(own)
    if visit or foreignAsked or own.restored or own.closed or not houseOpen
        or not retailOrForever() or own.before == nil or listCountNow() == own.before then
        return false
    end
    local region = BBB.ClientCall(BBB.GetUploadRegionKey, BBB)
    if type(region) ~= "string" or region ~= own.region or sweepDestination(region) ~= own.dest
        or houseTag(own.dest) ~= own.house then
        return false
    end
    return not onForever() or (houseKind() or false) == own.kind
end

-- The scan keeps the request's time, by which the desktop app judges the consent.
function late.read(own)
    -- An empty answer to this same request may have stamped the allowance already.
    local scanner = scannerSection()
    if scanner and scanner.lastReplicateAt == own.at then scanner.lastReplicateAt = nil end
    if not beginVisit(false) then return end
    visit.manual, visit.startedAt = own.manual, own.at
    visit.requested, visit.sent, visit.read, visit.readAt = true, true, true, BBB:ServerNow()
    local forGeneration = visit.generation
    if not pcall(readMarket) then settleRaisedRead(forGeneration) end
end

-- During a read the client can fire this thousands of times a frame, so that case returns before
-- any client call. On Retail and WoW Forever an event with no listings is no answer: a slow house
-- fires dozens before its list comes. An answer to another addon's request, or to ours after its
-- visit gave up, spends the allowance too; ours is stamped at the time it was asked, or an old list
-- fired again would put the next scan off.
function BBB:OnReplicateListUpdate()
    restoreAsked()
    if visit and visit.requested and visit.read then return end
    if retailOrForever() and (listCountNow() or 0) < 1 then
        if visit and visit.requested then visit.emptyHeard = true end
        return
    end
    if not visit or not visit.requested then
        local now, own, asked = BBB:ServerNow(), ownAsked, foreignAsked
        local age = asked and stampAge(asked.at, now)
        local ownAge = own and stampAge(own.at, now)
        if age and age <= answerDeadline() then
            if oldListStands(asked) then return end
            local readable = not (visit and visit.sent) and foreignReadable(asked)
            setForeignAsked(nil)
            setOwnAsked(nil)
            stampAllowance(true)
            if readable then readForeign(asked) end
            notifyScanState()
        elseif ownAge and ownAge < REPLICATE_ALLOWANCE_SECONDS then
            local readable = late.readable(own)
            -- The old list's event does not end the wait for the new one.
            if readable or own.restored or own.closed or listCountNow() ~= own.before then
                setOwnAsked(nil)
            end
            if readable then pcall(late.read, own) end
            stampAllowance(nil, own.at)
            notifyScanState()
        end
        return
    end
    if oldListStands(visit) then return end
    setForeignAsked(nil)
    setOwnAsked(nil)
    visit.read = true
    local forGeneration = visit.generation
    -- Once `read` is set the answer deadline no longer ends the visit, so a raise has to.
    local ok = pcall(function()
        visit.readAt = BBB:ServerNow()
        stampAllowance()
        -- The consent may have ended while the answer was awaited.
        if not laneHolds(visit) then
            settle("no-consent", false)
            return
        end
        readMarket()
    end)
    if not ok then settleRaisedRead(forGeneration) end
end

-- A load can empty the queue before the read ends; the read's last turn then settles it.
function BBB:OnReplicateItemDataLoaded(_, itemID, success)
    if not visit or visit.pendingCount == 0 or visit.settleOwed then return end
    itemID = tonumber(itemID)
    -- The event fires for every addon's items.
    if not itemID or not visit.wanted[itemID] then return end
    -- Only false is a refusal; a missing value is not.
    if success == false then
        if visit.readFinished then
            refuseItem(itemID)
        else
            -- Kept until the read ends, so that the item's later rows are dropped too.
            local early = visit.refusedDuringRead or {}
            visit.refusedDuringRead = early
            early[#early + 1] = itemID
        end
    else
        sweepItem(itemID)
    end
    if visit.pendingCount == 0 and visit.readFinished then
        visit.unresolved = 0
        settleRead()
    end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

-- Both listeners check the house themselves, because it may be known only after login.
function BBB:InitReplicateScan()
    if shared.retail then shared.retail.checkStore() end
    -- `RegisterEvent` would replace another module's handler for the same event.
    if type(self.AddEventListener) == "function" then
        self:AddEventListener("AUCTION_HOUSE_SHOW", "OnReplicateAuctionHouseShow", 10)
        -- Scanner.lua forwards the close.
        self:AddEventListener("PLAYER_LOGOUT", "OnReplicatePlayerLogout")
    end
    -- Hears another addon's whole-market request, which spends the same allowance.
    local hook = rawget(_G, "hooksecurefunc")
    if not replicateHooked and type(hook) == "function" and houseCall("ReplicateItems") then
        replicateHooked = pcall(hook, rawget(_G, "C_AuctionHouse"), "ReplicateItems",
            function() pcall(noteForeignRequest) end)
    end
    restoreAsked()
    -- No key means that this session's exports were withdrawn.
    shared.registerExportStoredListener(function(key)
        if key == nil then unsavedKeys = {} end
    end)
end

-- The desktop app's policy changed during the session.
function BBB:ReplicateLaneMoved()
    if shared.retail then
        if not shared.retail.checkStore() then unsavedKeys = {} end
        if visit then shared.retail.checkCapture(visit) end
    end
    if not visit then return end
    -- A withdrawal ends the visit at once, unless it was already in force when the visit began.
    if marketRevoked() then
        if visit.underRevocation then return end
        visit.spoiled, visit.revoked = true, true
        settle("no-consent", false)
        return
    end
    visit.underRevocation = nil
    if visit.read and not laneHolds(visit) then settle("no-consent", false) end
end

function BBB:ReplicateLaneSupported()
    return replicateLaneSupported()
end

-- Whether the open goblin house is scanned as its own market. `IsNeutralAuctionHouse` answers true
-- there as well.
function BBB:NeutralHouseKeyed()
    return neutralHouseKeyed()
end

-- For a changed WoW Forever ruleset reading: a visit without its region ends as "ruleset" and
-- stores nothing.
function BBB:ResetReplicateVisitRegion()
    if not visit or not visit.region then return end
    local agrees = true
    if type(BBB.RulesetAgrees) == "function" then
        local ok, answer = pcall(BBB.RulesetAgrees, BBB, visit.region)
        agrees = ok and answer == true
    end
    if not agrees then visit.region = nil end
end

-- Whether a scan stored under `key` still needs a reload or logout to be saved.
function BBB:ReplicateSweepUnsaved(key)
    return type(key) == "string" and unsavedKeys[key] == true
end

-- Seconds until the account's allowance refills, or nil.
function BBB:ReplicateThrottleWait()
    if not replicateLaneSupported() then return nil end
    return allowanceWait()
end

-- Whether another addon's answer spent the current allowance window, so that the last visit on
-- record is not that window's.
function BBB:ReplicateWindowForeign()
    if not replicateLaneSupported() or not allowanceWait() then return false end
    local scanner = scannerSection()
    return scanner ~= nil and scanner.lastReplicateForeign == true
end

-- False where no last scan is on record. A goblin house has none in this client.
local function lastListings()
    if visit.lastListings == nil then
        local n = visit.house == nil and BBB.ClientCall(BBB.GetLastScanListings, BBB) or nil
        visit.lastListings = type(n) == "number" and n >= 1 and n or false
    end
    return visit.lastListings
end

function BBB:ReplicateScanState()
    if not visit then return nil end
    local keepOpen = nil
    local seen = tonumber(visit.listingsSeen) or 0
    local waiting = visit.pendingCount - visit.linkCount
    -- While more parts may come the game names no total, so the measure is this house's last scan;
    -- a first scan has none.
    local arriving = visit.read and not visit.readFinished and seen > 0
        and seen % LIST_BATCH == 0 and retailOrForever()
    local last = arriving and lastListings()
    local expected = math.max(seen, last or 0)
    local percent = nil
    if visit.read and seen > 0 and (last or not arriving) then
        percent = floor(math.max(0, (visit.readCursor or 0) - waiting) * 100 / expected)
    end
    if visit.read and not visit.readFinished then
        local remaining = (tonumber(visit.listingsSeen) or 0) - (visit.readCursor or 0)
        if visit.priceOnly then
            keepOpen = remaining > 0
        elseif visit.keptHere then
            keepOpen = remaining > UNBOUNDED_READ_ROWS_MAX
        else
            local cap = visit.rowCap
            keepOpen = remaining > math.min(UNBOUNDED_READ_ROWS_MAX,
                math.max(0, cap - #visit.rows) + floor(cap / 4))
        end
        -- A close would cut a pause between two parts.
        if arriving and not visit.priceOnly then keepOpen = true end
    end
    return {
        region = visit.region,
        manual = visit.manual,
        requested = visit.requested,
        waitingForThrottle = visit.waitingForThrottle,
        read = visit.read and true or false,
        foreign = visit.foreign and true or false,
        -- A price-only visit holds no rows, so this is the listings read.
        rows = visit.priceOnly and (visit.readCursor or 0) or #visit.rows,
        listingsRead = visit.readCursor or 0,
        -- Whether closing the house now would leave listings unread.
        keepOpen = keepOpen,
        -- A row that waits for its link alone is already priced.
        pending = waiting,
        -- Nil before the answer, and while there is nothing to measure against.
        listingsExpected = expected,
        percent = percent,
        -- Whether `listingsSeen` is only what has come so far.
        arriving = arriving or nil,
        -- Everything sent so far is read, and the house may send more.
        more = visit.read and not visit.readFinished and seen > 0
            and (visit.readCursor or 0) >= seen or nil,
        listingsSeen = visit.listingsSeen,
    }
end

-- While another addon's scan is read, the last visit on record is an older one.
function BBB:ReplicateVisitRuns(record)
    return visit ~= nil and record ~= nil and visit.record == record
end

local function copyIds(list)
    if type(list) ~= "table" then return nil end
    local out = {}
    for i = 1, math.min(#list, UNRESOLVED_ITEM_IDS_MAX) do out[i] = list[i] end
    return out
end

-- The last visit's record as a copy. `lane` says which scanner wrote it.
function BBB:ReplicateLastVisit()
    if type(BBB.GlobalTable) ~= "function" then return nil end
    local ok, scanner = pcall(BBB.GlobalTable, BBB, "scanner")
    if not ok or type(scanner) ~= "table" then return nil end
    local record = scanner.lastVisit
    if type(record) ~= "table" then return nil end
    return {
        lane = record.lane,
        visitStartedAt = record.visitStartedAt,
        ahClosedAt = record.ahClosedAt,
        key = record.key,
        listingsSeen = record.listingsSeen,
        -- `priced` is "whole" where every listing was read and stored, "none" where a read that
        -- stopped short priced nothing. `sharedRows` counts the rows of the export.
        listingsRead = record.listingsRead,
        priced = record.priced,
        -- Closing the house cut the read short.
        cutByClose = record.cutByClose,
        withheldItems = record.withheldItems,
        sharedRows = record.sharedRows,
        rowsBanked = record.rowsBanked,
        unresolved = record.unresolved,
        unresolvedItemIds = copyIds(record.unresolvedItemIds),
        loadRefusedItems = record.loadRefusedItems,
        variantRows = record.variantRows,
        variantGaps = record.variantGaps,
        variantUnread = record.variantUnread,
        stopReason = record.stopReason,
        addonVersion = record.addonVersion,
        -- "foreign": another addon's answer.
        origin = record.origin,
    }
end
