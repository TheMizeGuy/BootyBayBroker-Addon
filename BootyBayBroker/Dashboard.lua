-- Dashboard.lua — the dashboard's model: ONE read both the window section
-- (UI/ViewDashboard.lua) and the `/bbb dashboard` chat read-out render, so the two can
-- never disagree. It builds no frame of its own beyond one hidden event listener, and
-- it writes only the two local caches it owns.
--
-- WHAT IT ANSWERS (owner decisions 2026-09-25, docs/superpowers/specs/
-- 2026-09-25-ingame-local-first-overhaul.md): the player's gold and profit ACROSS THE
-- ACCOUNT by default, with a per-character filter and never summed across economies
-- (a game version and its region token: Era, Season of Discovery and Hardcore apart,
-- US apart from EU); what the items they hold are worth, counting bags, bank, their
-- own listings and the mailbox, each part with its age and each character priced
-- only at its own auction house; and what is waiting in each section. Everything is
-- local. Nothing here crosses the wire.
--
-- THE API:
--   BBB:DashboardModel(rangeId, scope)  range "1d" | "3d" | "7d" | "30d"
--                                       (GoldSeries.lua's ranges), scope "all" (every
--                                       character in this economy, the default)
--                                       or a character key. Answers { range, scope,
--                                       characters, gold, ledger, items, auctions,
--                                       todo, status }; each block is built under its
--                                       own pcall, so one unreadable store costs one
--                                       block and says so.
--   BBB:DashboardItemsValue(scope)      the items block alone — bank, bags, own
--                                       listings and the mailbox — valued through
--                                       `BBB:ValueItemCounts` and `BBB:ItemUnitValue`
--                                       only (Bags.lua, Bridge.lua)
--   BBB:DashboardCharacters()           the characters in this economy, for the
--                                       scope picker
--   BBB:DashboardStoredView()           the stored range and scope, read-only
--   BBB:StoreDashboardView(field, v)    a PLAYER choice of range or scope
--   BBB:DashboardRefreshRollup()        packs this character's roll-up and item
--                                       snapshot now (also run as the character
--                                       leaves the world)
--
-- THE STORES, account-wide in `db.global.dashboard`, billed in Collectors.lua's
-- LOCAL-FIRST block, never read by the helper, and both RE-CREATABLE — rungs on
-- SavedVarsBudget.lua's logout ladder, rebuilt from each character's own stores the
-- next time that character plays:
--   rollup[<characterKey>] = "<packed>"  ONE string per character: its game version,
--     name and realm, its last balance, 168 hours and 90 local days of
--     { close gold, sold, bought, fees }, and its newest ledger rows until the string
--     is full. At most BBB.DASHBOARD_ROLLUP_MAX_CHARACTERS characters, each at most
--     BBB.DASHBOARD_ROLLUP_MAX_CHARS.
--   items[<characterKey>] = "<packed>"   ONE string per character: its bags, bank,
--     own listings and mailbox as counted rows, each part with the instant it was
--     read. At most BBB.LOCAL_ITEMS_MAX_CHARACTERS characters, each at most
--     BBB.LOCAL_ITEMS_MAX_CHARS.
-- A packed string is ONE constant-table literal whatever it carries, which is why the
-- account file can afford one per character (SavedVarsBudget.lua's header states the
-- 262,143-literal ceiling this is measured against). The player's view settings are
-- two scalars in `db.profile.dashboard` (range, scope), created on the first change,
-- never on open.
--
-- WHY A ROLL-UP AT ALL. A character's gold history (GoldSeries.lua) and its ledger
-- (Ledger.lua) live in the PER-CHARACTER file, which WoW loads for that character
-- alone. So an account-wide chart needs each character to leave a summary where the
-- others can read it: the account file. The character playing is always read live
-- from its own stores; every other one from the summary it left last time it played.
--
-- WHY THE ITEMS ARE READ HERE. The consented collectors (Inventory.lua,
-- OwnedAuctions.lua, Mail.lua) write what the helper uploads, under the characters
-- grant. The items value is local and ungated (owner 2026-09-25), so this file keeps
-- its own reading of the four places an item can be — read-only client calls, on the
-- client's own events, and never uploaded. Where a consented reading is newer (a
-- character that has not played since this build), it is used in its place. The
-- mailbox and the listings are read under the refusals their consented readers
-- learned (Mail.lua, OwnedAuctions.lua): an empty answer from a mailbox or house
-- that is shut, or a list the client has not finished, never replaces a reading.
--
-- THE PRICE FENCE: tests/support/price_fence.lua allows THIS file (and
-- UI/ViewDashboard.lua) to read prices at the QUOTE tier: `BBB:ValueItemCounts` and
-- `BBB:ItemUnitValue`, for the items the player holds and nothing else. Gold, the
-- ledger and the characters' balances are the player's own money and read no price.
-- The kill switch is read first: with `BBB.IN_GAME_PRICE_DELIVERY_ENABLED` off the
-- items block makes no price call at all.

local ADDON_NAME, BBB = ...

-- ── Shape constants ─────────────────────────────────────────────────────────

local HOUR = 3600
local DAY = 86400

-- The two windows the roll-up carries: GoldSeries.lua's own (168 hours, 90 days), so
-- a character read from its summary covers every range a character read live does.
local ROLLUP_HOURS = 168
local ROLLUP_DAYS = 90
-- How far back the roll-up's ledger rows reach: the widest range the page offers.
local ROLLUP_ROW_SECONDS = 30 * DAY

local ROLLUP_VERSION = "1"
local ITEMS_VERSION = "1"

-- The not-observed sentinel of the gold series, read from the module that owns it.
local function gapValue()
    local gap = BBB.GOLD_SERIES_GAP
    if type(gap) ~= "number" then return -1 end
    return gap
end

-- A cap read through the shipped value and never above it: a desktop-written
-- AppData.lua may lower a cache, never lift it past what the budget was measured at.
local function capOf(name, shipped)
    local value = math.floor(BBB.StoredBound(BBB[name], shipped))
    if value < 1 or value > shipped then return shipped end
    return value
end

local function rollupCharacters() return capOf("DASHBOARD_ROLLUP_MAX_CHARACTERS", 50) end
local function rollupChars() return capOf("DASHBOARD_ROLLUP_MAX_CHARS", 8192) end
local function itemCharacters() return capOf("LOCAL_ITEMS_MAX_CHARACTERS", 50) end
local function itemChars() return capOf("LOCAL_ITEMS_MAX_CHARS", 65536) end

-- The most rows one part of the item snapshot keeps, and the most listings and mails
-- one reading walks: each a bound on a client answer that feeds a loop.
local MAX_PART_ROWS = 3000
local MAX_OWNED_ROWS = 500
local MAX_MAILS = 100
local MAX_ATTACHMENT_SLOTS = 16
local MAX_ITEM_ID = 2147483647
local MAX_COUNT = 10000000

-- ── Base-36 integers ────────────────────────────────────────────────────────
--
-- Every number in a packed string is a base-36 integer: 2^53 copper is eleven
-- characters rather than sixteen, which is what lets a busy character's summary fit
-- its cap. Decoded by hand rather than through `tonumber(s, 36)`, whose C routine
-- (strtoul) is 32 bits wide on the client's Windows build and would clamp a gold
-- balance past 429,496 gold.
local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"
local DIGIT_VALUE = {}
for i = 1, #DIGITS do DIGIT_VALUE[DIGITS:byte(i)] = i - 1 end
local SAFE = 2 ^ 53

local function enc(n)
    n = tonumber(n)
    if n == nil or n ~= n or n >= SAFE or n <= -SAFE then return "" end
    n = math.floor(n)
    if n == 0 then return "0" end
    local negative = n < 0
    if negative then n = -n end
    local out = {}
    while n > 0 do
        local digit = n % 36
        out[#out + 1] = DIGITS:sub(digit + 1, digit + 1)
        n = (n - digit) / 36
    end
    local text = {}
    if negative then text[1] = "-" end
    for i = #out, 1, -1 do text[#text + 1] = out[i] end
    return table.concat(text)
end

local function dec(text)
    if type(text) ~= "string" or text == "" then return nil end
    local first, negative = 1, false
    if text:byte(1) == 45 then first, negative = 2, true end
    local length = #text - first + 1
    if length < 1 or length > 11 then return nil end
    local value = 0
    for i = first, #text do
        local digit = DIGIT_VALUE[text:byte(i)]
        if digit == nil then return nil end
        value = value * 36 + digit
    end
    if value >= SAFE then return nil end
    return negative and -value or value
end

-- Split on one separator character, keeping empty fields: `("a;;b"):gmatch` would
-- drop them, and a packed cell's position IS its bucket.
local function split(text, sep)
    local out = {}
    if type(text) ~= "string" then return out end
    local from = 1
    while true do
        local at = text:find(sep, from, true)
        if not at then
            out[#out + 1] = text:sub(from)
            return out
        end
        out[#out + 1] = text:sub(from, at - 1)
        from = at + 1
    end
end

-- ── Reading, without trusting ───────────────────────────────────────────────

local function copperOf(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n >= SAFE then return nil end
    return math.floor(n)
end

local function countOf(value, ceiling)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 1 or n > (ceiling or MAX_COUNT) then return nil end
    return math.floor(n)
end

local function itemIdOf(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 1 or n > MAX_ITEM_ID or n ~= math.floor(n) then return nil end
    return n
end

local function stampOf(value)
    local n = tonumber(value)
    if n == nil or n ~= n or n <= 0 or n >= SAFE then return nil end
    return math.floor(n)
end

local function answer(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c, d
end

local function serverNow()
    return stampOf(answer("ServerNow"))
end

local function gameVersion()
    local version = answer("GetGameVersion")
    if type(version) == "string" and version ~= "" then return version end
    return nil
end

local function currentKey()
    local key = answer("GetCharacterKey")
    if type(key) == "string" and key ~= "" then return key end
    return nil
end

-- The auction house this client prices from: the data key the delivered prices and
-- the player's own sweep are filed under (Bridge.lua `dataKey`'s live arm, which
-- refuses a client that cannot name its upload region). nil where it cannot be named.
local function marketKey()
    if answer("GetUploadRegionKey") == nil then return nil end
    local key = answer("GetDataKey")
    if type(key) == "string" and key ~= "" then return key end
    return nil
end

local function localDay(at)
    local fn = BBB.LocalDayIndex
    if type(fn) ~= "function" then return math.floor(at / DAY) end
    local ok, index = pcall(fn, at)
    if ok and type(index) == "number" then return index end
    return math.floor(at / DAY)
end

-- The account file's own sub-table, or nil where the database cannot be read. Never
-- CREATED here: a read that made the table would put a key in every account file
-- whether or not anything was ever recorded.
local function dashboardGlobal(create)
    local db = BBB.db
    if type(db) ~= "table" then return nil end
    local ok, global = pcall(function() return db.global end)
    if not ok or type(global) ~= "table" then return nil end
    local section = rawget(global, "dashboard")
    if type(section) ~= "table" then
        if not create then return nil end
        section = {}
        global.dashboard = section
    end
    return section
end

local function storeMap(name, create)
    local section = dashboardGlobal(create)
    if section == nil then return nil end
    local map = rawget(section, name)
    if type(map) ~= "table" then
        if not create then return nil end
        map = {}
        section[name] = map
    end
    return map
end

-- The roster the consented collectors write (`db.global.characters`), guarded the
-- way every reader of it is: the read itself is pcall'd.
local function rosterTable()
    local db = BBB.db
    if type(db) ~= "table" then return nil end
    local ok, chars = pcall(function() return db.global.characters end)
    if not ok or type(chars) ~= "table" then return nil end
    return chars
end

-- The name and realm a character key spells: "<region>/<realm>/<name>".
local function keyParts(key)
    if type(key) ~= "string" then return nil, nil end
    local realm, name = key:match("^[^/]+/([^/]+)/(.+)$")
    return name, realm
end

-- The ECONOMY a character key belongs to: its region token, which carries the special
-- ruleset's prefix (Constants.lua `specialModePrefix`: "HC-" for Hardcore, "SoD-" for
-- Season of Discovery) as well as US or EU. Plain Era, Season of Discovery and
-- Hardcore all answer the one game version, "classic-era", and a WoW Forever
-- Hardcore character answers "forever" beside a normal one; the token is what keeps
-- their gold apart, because gold never moves between them.
local function economyOf(key)
    if type(key) ~= "string" then return nil end
    return key:match("^([^/]+)/[^/]+/")
end

-- ── The player's own view settings ──────────────────────────────────────────

local RANGE_IDS = { ["1d"] = true, ["3d"] = true, ["7d"] = true, ["30d"] = true }
local DEFAULT_RANGE = "7d"
-- The two windows the graph offered before the ranges, as a stored choice may still
-- name them, and the range each now opens on.
local RETIRED_SCALE_RANGE = { hour = "1d", day = "30d" }

local function profileSection()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "dashboard")
    if ok and type(section) == "table" then return section end
    return nil
end

--- The stored range and scope, READ ONLY: an open never writes. A retired scale
--- choice maps to its range; anything unreadable is the week, across the account.
function BBB:DashboardStoredView()
    local section = profileSection()
    local range, scope = DEFAULT_RANGE, "all"
    if section ~= nil then
        if type(section.range) == "string" and RANGE_IDS[section.range] then
            range = section.range
        elseif type(section.scale) == "string" and RETIRED_SCALE_RANGE[section.scale] then
            range = RETIRED_SCALE_RANGE[section.scale]
        end
        if type(section.scope) == "string" and section.scope ~= "" then
            scope = section.scope
        end
    end
    return { range = range, scope = scope }
end

--- A PLAYER choice of range or scope, which is the one thing that creates the
--- section: the rule `db.profile.ui` follows, so an open never rewrites a stored
--- choice. The retired scale key goes with the first range choice.
function BBB:StoreDashboardView(field, value)
    if field == "range" then
        if type(value) ~= "string" or not RANGE_IDS[value] then return false end
    elseif field == "scope" then
        if type(value) ~= "string" or value == "" or #value > 160 then return false end
    else
        return false
    end
    local section = profileSection()
    if section == nil then
        local db = self.db
        if type(db) ~= "table" then return false end
        if not pcall(function() db.profile.dashboard = {} end) then return false end
        section = profileSection()
        if section == nil then return false end
    end
    section[field] = value
    if field == "range" then section.scale = nil end
    return true
end

-- ── The live session: this character's own readings ─────────────────────────
--
-- What this file has read of the character playing, in RAM, keyed to that character:
-- a character switch inside one addon load (a relog without a /reload) must not carry
-- one character's bank into the next one's snapshot. Seeded from the character's own
-- stored snapshot at first use, so a bank read in an earlier session survives a login
-- that has not been to a banker yet.
local session = { key = nil }

local parseItems -- defined with the item snapshot below

local function claimSession()
    local key = currentKey()
    if key == nil then return nil end
    if session.key == key then return session end
    session = { key = key, seeded = false }
    local map = storeMap("items", false)
    local packed = map and map[key]
    local stored = type(packed) == "string" and parseItems(packed) or nil
    if stored ~= nil then
        session.bank = stored.parts.bank
        session.auctions = stored.parts.auctions
        session.mail = stored.parts.mail
        session.mailGold = stored.parts.mailGold
    end
    session.seeded = true
    return session
end

-- ── Reading the four places an item can be ──────────────────────────────────

-- The carried containers: backpack, the equipped bags and the reagent bag where this
-- client has one — the walk the bag line and Inventory.lua make, through the same
-- container map.
local function carriedBags()
    local containers = BBB.Containers
    local bags = { 0 }
    local slots = 4
    if type(containers) == "table" and type(containers.bagSlotCount) == "function" then
        slots = containers.bagSlotCount(_G.NUM_BAG_SLOTS) or 4
    end
    for i = 1, slots do bags[#bags + 1] = i end
    if type(containers) == "table" and type(containers.hasReagentBag) == "function"
        and containers.hasReagentBag() then
        local enum = _G.Enum
        local bagIndex = type(enum) == "table" and enum.BagIndex or nil
        local published = type(bagIndex) == "table" and type(containers.containerIndex) == "function"
            and containers.containerIndex(bagIndex.ReagentBag) or nil
        bags[#bags + 1] = published or 5
    end
    return bags
end

-- Walk a list of containers into counted rows, one per item: `{ itemId, count,
-- bound }` where `bound` is true only when EVERY stack of the item is bound (the rule
-- the value read counts unpriced items by). Answers nil for a read that saw no slot at
-- all, which is the client not answering rather than an empty bag.
local function walkContainers(list)
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.numSlots) ~= "function"
        or type(containers.slotItem) ~= "function" then
        return nil
    end
    local byId, order, seen = {}, {}, 0
    for _, bag in ipairs(list) do
        local okSlots, slots = pcall(containers.numSlots, bag)
        slots = okSlots and tonumber(slots) or 0
        if slots ~= slots or slots < 0 then slots = 0 end
        if slots > 400 then slots = 400 end
        seen = seen + slots
        for slot = 1, math.floor(slots) do
            local ok, rawId, rawCount, isBound = pcall(containers.slotItem, bag, slot)
            local id = ok and itemIdOf(rawId) or nil
            local count = ok and countOf(rawCount, 10000) or nil
            if id and count then
                local row = byId[id]
                if row == nil then
                    if #order < MAX_PART_ROWS then
                        row = { id, 0, true }
                        byId[id] = row
                        order[#order + 1] = row
                    end
                end
                if row ~= nil then
                    row[2] = math.min(row[2] + count, MAX_COUNT)
                    if isBound ~= true then row[3] = false end
                end
            end
        end
    end
    if seen == 0 then return nil end
    return order
end

local function readBags()
    local rows = walkContainers(carriedBags())
    if rows == nil then return nil end
    return { at = serverNow(), rows = rows }
end

local function readBank()
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.bankContainersToScan) ~= "function" then
        return nil
    end
    local ok, list = pcall(containers.bankContainersToScan)
    if not ok or type(list) ~= "table" or #list == 0 then return nil end
    local rows = walkContainers(list)
    if rows == nil then return nil end
    return { at = serverNow(), rows = rows }
end

-- The owned listings, on whichever house this client runs. Active rows only: a SOLD
-- row is money on its way to the mailbox, not an item.
local function auctionHouseMember(name)
    local ns = _G.C_AuctionHouse
    if type(ns) ~= "table" then return nil end
    local fn = ns[name]
    if type(fn) ~= "function" then return nil end
    return fn
end

local function ownedApi()
    local generation = answer("AuctionGeneration")
    if generation == "modern" and auctionHouseMember("GetOwnedAuctions") then return "modern" end
    if generation == "legacy" and type(_G.GetNumAuctionItems) == "function" then return "legacy" end
    if auctionHouseMember("GetOwnedAuctions") then return "modern" end
    if type(_G.GetNumAuctionItems) == "function" then return "legacy" end
    return nil
end

-- Blizzard's own auction frame, per house. The owner-list getters answer only while
-- it is up (OwnedAuctions.lua `auctionHouseVisible`, the same probe): true open, false
-- shut, nil where this client publishes no frame this file recognises, which is
-- "cannot tell" and never "shut".
local AUCTION_FRAMES = { "AuctionHouseFrame", "AuctionFrame" }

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

-- Has the modern client finished assembling the owned list? An absent or raising
-- probe is "cannot tell", which reads as ready (OwnedAuctions.lua `ownedResultsReady`).
local function ownedResultsReady()
    local probe = auctionHouseMember("HasFullOwnedAuctionResults")
    if not probe then return true end
    local ok, full = pcall(probe)
    return (not ok) or full ~= false
end

-- A reading's `partial` says it may not be the whole list: the modern client still
-- assembling it, a legacy row whose item the client has not resolved (`hasAllInfo`
-- false: "we could read 40 of them" and not "you have 40"), or a batch short of the
-- server's total.
local function readOwnedModern()
    local getter = auctionHouseMember("GetOwnedAuctions")
    if not getter then return nil end
    local ready = ownedResultsReady()
    local ok, list = pcall(getter)
    if not ok or type(list) ~= "table" then return nil end
    local rows = {}
    for i = 1, math.min(#list, MAX_OWNED_ROWS) do
        local a = list[i]
        if type(a) == "table" and tonumber(a.status) ~= 1 then
            local id = type(a.itemKey) == "table" and itemIdOf(a.itemKey.itemID) or nil
            local qty = countOf(a.quantity)
            if id and qty then
                local band = nil
                if type(BBB.OwnedAuctionTimeLeftBand) == "function" then
                    local fine, value = pcall(BBB.OwnedAuctionTimeLeftBand, a)
                    if fine then band = tonumber(value) end
                end
                -- The listing's STACK TOTAL from the client's per-unit figure, the
                -- derivation every modern owned reader shares
                -- (`OwnedAuctions.lua` OwnedAuctionStackTotal).
                local total = 0
                if type(BBB.OwnedAuctionStackTotal) == "function" then
                    local fine, value = pcall(BBB.OwnedAuctionStackTotal, a, qty)
                    if fine then total = copperOf(value) or 0 end
                end
                rows[#rows + 1] = { id, qty, total, band or 0 }
            end
        end
    end
    local partial = (not ready) or #list > MAX_OWNED_ROWS
    return { at = serverNow(), rows = rows, partial = partial or nil }
end

local function readOwnedLegacy()
    local ok, num, total = BBB.ClientCallAll(_G.GetNumAuctionItems, "owner")
    num = ok and tonumber(num) or nil
    if num == nil or num ~= num or num < 0 then return nil end
    num = math.floor(num)
    local partial = (tonumber(total) or num) > num or num > MAX_OWNED_ROWS
    num = math.min(num, MAX_OWNED_ROWS)
    local rows = {}
    for i = 1, num do
        -- name,texture,count,quality,canUse,level,levelColHeader,minBid,minIncrement,
        -- buyoutPrice,bidAmount,highBidder,bidderFullName,owner,ownerFullName,
        -- saleStatus,itemId,hasAllInfo
        local fine, _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, saleStatus, itemId,
            hasAllInfo = BBB.ClientCallAll(_G.GetAuctionItemInfo, "owner", i)
        if fine and hasAllInfo == false then
            partial = true
        elseif fine and tonumber(saleStatus) ~= 1 then
            local id = itemIdOf(itemId)
            local qty = countOf(count)
            if id and qty then
                local band = 0
                local timed, left = BBB.ClientCallAll(_G.GetAuctionItemTimeLeft, "owner", i)
                if timed and tonumber(left) then band = math.floor(tonumber(left)) end
                rows[#rows + 1] = { id, qty, copperOf(buyout) or 0, band }
            end
        end
    end
    return { at = serverNow(), rows = rows, partial = partial or nil }
end

local function readOwned()
    local api = ownedApi()
    if api == "modern" then return readOwnedModern() end
    if api == "legacy" then return readOwnedLegacy() end
    return nil
end

-- The mailbox: the items waiting in it and the money attached to it, read the way
-- Mail.lua reads them (a mail carrying a COD is not the player's until it is paid, so
-- neither its items nor its money count). Only on MAIL_INBOX_UPDATE: between the
-- mailbox opening and the server's answer the client reports no mail at all.
local function inboxItemId(index, slot, rawId)
    local id = itemIdOf(rawId)
    if id then return id end
    local ok, link = BBB.ClientCallAll(_G.GetInboxItemLink, index, slot)
    if not ok or type(link) ~= "string" then return nil end
    return itemIdOf(link:match("item:(%d+)"))
end

local function readMailbox()
    local ok, num, total = BBB.ClientCallAll(_G.GetInboxNumItems)
    num = ok and tonumber(num) or nil
    if num == nil or num ~= num or num < 0 then return nil end
    num = math.floor(num)
    local truncated = (tonumber(total) or num) > num or num > MAX_MAILS
    num = math.min(num, MAX_MAILS)
    local slots = tonumber(_G.ATTACHMENTS_MAX_RECEIVE) or MAX_ATTACHMENT_SLOTS
    if slots ~= slots or slots < 1 then slots = MAX_ATTACHMENT_SLOTS end
    slots = math.min(math.floor(slots), MAX_ATTACHMENT_SLOTS)
    local byId, rows, money = {}, {}, 0
    for i = 1, num do
        local fine, _, _, _, _, rawMoney, cod, _, itemCount =
            BBB.ClientCallAll(_G.GetInboxHeaderInfo, i)
        if not fine then
            truncated = true
        elseif (tonumber(cod) or 0) <= 0 then
            money = money + (copperOf(rawMoney) or 0)
            local want = tonumber(itemCount) or slots
            local seen = 0
            for slot = 1, slots do
                if seen >= want then break end
                local got, name, rawId, _, count = BBB.ClientCallAll(_G.GetInboxItem, i, slot)
                if got and (name ~= nil or rawId ~= nil) then
                    seen = seen + 1
                    local id = inboxItemId(i, slot, rawId)
                    local n = countOf(count)
                    if id and n then
                        local row = byId[id]
                        if row == nil and #rows < MAX_PART_ROWS then
                            row = { id, 0 }
                            byId[id] = row
                            rows[#rows + 1] = row
                        end
                        if row then row[2] = math.min(row[2] + n, MAX_COUNT) end
                    end
                end
            end
        end
    end
    local at = serverNow()
    return { at = at, rows = rows, partial = truncated or nil },
        { at = at, copper = money, partial = truncated or nil }, num
end

-- ── The item snapshot, packed ───────────────────────────────────────────────

-- The part letters, in the order they are written.
local PART_LETTERS = { bags = "B", bank = "K", auctions = "A", mail = "M", mailGold = "G" }
local PART_BY_LETTER = { B = "bags", K = "bank", A = "auctions", M = "mail", G = "mailGold" }
local PART_ORDER = { "bags", "bank", "auctions", "mail", "mailGold" }

local function packRow(part, row)
    if part == "auctions" then
        return enc(row[1]) .. "," .. enc(row[2]) .. "," .. enc(row[3]) .. "," .. enc(row[4] or 0)
    elseif part == "mail" then
        return enc(row[1]) .. "," .. enc(row[2])
    end
    return enc(row[1]) .. "," .. enc(row[2]) .. (row[3] and ",1" or "")
end

local function packPart(part, reading, budget)
    if type(reading) ~= "table" then return nil end
    local head = PART_LETTERS[part] .. enc(reading.at or 0)
    if part == "mailGold" then
        return head .. (reading.partial and "~" or "") .. ":" .. enc(reading.copper or 0)
    end
    local cells, used, cut = {}, #head + 2, reading.partial and true or false
    for _, row in ipairs(reading.rows or {}) do
        local cell = packRow(part, row)
        if used + #cell + 1 > budget then
            cut = true
            break
        end
        cells[#cells + 1] = cell
        used = used + #cell + 1
    end
    return head .. (cut and "~" or "") .. ":" .. table.concat(cells, ";")
end

-- The auction house a snapshot was read beside, as one field: "D:<data key>". Its
-- letter is no part's, so a reader that predates it skips it.
local MARKET_LETTER = "D"

local function packItems(parts, at)
    local cap = itemChars()
    local out = { ITEMS_VERSION, enc(at or 0) }
    local used = #out[1] + #out[2] + 1
    if type(parts.market) == "string" and parts.market ~= "" and #parts.market <= 160 then
        local field = MARKET_LETTER .. ":" .. (parts.market:gsub("[|;]", ""))
        out[#out + 1] = field
        used = used + #field + 1
    end
    for _, part in ipairs(PART_ORDER) do
        local packed = packPart(part, parts[part], cap - used - 1)
        if packed ~= nil and used + #packed + 1 <= cap then
            out[#out + 1] = packed
            used = used + #packed + 1
        end
    end
    return table.concat(out, "|")
end

local function unpackPart(part, head, payload)
    local partial = head:sub(-1) == "~"
    if partial then head = head:sub(1, -2) end
    local at = dec(head:sub(2))
    if part == "mailGold" then
        return { at = at, copper = copperOf(dec(payload)), partial = partial or nil }
    end
    local rows = {}
    if payload ~= "" then
        for _, cell in ipairs(split(payload, ";")) do
            local f = split(cell, ",")
            local id, count = itemIdOf(dec(f[1])), countOf(dec(f[2]))
            if id and count then
                if part == "auctions" then
                    rows[#rows + 1] = { id, count, copperOf(dec(f[3])) or 0, dec(f[4]) or 0 }
                elseif part == "mail" then
                    rows[#rows + 1] = { id, count }
                else
                    rows[#rows + 1] = { id, count, f[3] == "1" }
                end
            end
        end
    end
    return { at = at, rows = rows, partial = partial or nil }
end

parseItems = function(packed)
    if type(packed) ~= "string" then return nil end
    local fields = split(packed, "|")
    if fields[1] ~= ITEMS_VERSION then return nil end
    local out = { at = dec(fields[2]), parts = {} }
    for i = 3, #fields do
        local head, payload = fields[i]:match("^([^:]*):(.*)$")
        if head == MARKET_LETTER then
            if payload ~= "" then out.market = payload end
        else
            local part = head and PART_BY_LETTER[head:sub(1, 1)] or nil
            if part then out.parts[part] = unpackPart(part, head, payload) end
        end
    end
    return out
end

-- Bound a per-character map to its cap, dropping the least recently written first and
-- never `keep` (the character playing). The stamp is the packed string's own.
local function pruneMap(map, cap, keep, stampOf2)
    local n = 0
    for _ in pairs(map) do n = n + 1 end
    while n > cap do
        local oldest, oldestAt = nil, nil
        for key, packed in pairs(map) do
            if key ~= keep then
                local at = stampOf2(packed) or 0
                if oldest == nil or at < oldestAt or (at == oldestAt and key < oldest) then
                    oldest, oldestAt = key, at
                end
            end
        end
        if oldest == nil then return end
        map[oldest] = nil
        n = n - 1
    end
end

local function itemsStamp(packed)
    if type(packed) ~= "string" then return nil end
    return dec(packed:match("^[^|]*|([^|]*)"))
end

-- The generation the view reads to know the items moved since it last drew.
local itemsGeneration = 0

local function notifyItems()
    itemsGeneration = itemsGeneration + 1
    if type(BBB.NotifyDashboardItems) == "function" then
        pcall(BBB.NotifyDashboardItems, BBB)
    end
end

-- Write this character's snapshot to the account file.
local function writeItems()
    local s = claimSession()
    if s == nil then return false end
    local bags = readBags()
    if bags ~= nil then s.bags = bags end
    local parts = { bags = s.bags, bank = s.bank, auctions = s.auctions, mail = s.mail,
        mailGold = s.mailGold }
    local any = false
    for _, part in ipairs(PART_ORDER) do
        if parts[part] ~= nil then any = true end
    end
    if not any then return false end
    -- Which auction house these items are priced at, so another character's page
    -- values them only against that house's prices (itemsBlock).
    parts.market = marketKey()
    local map = storeMap("items", true)
    if map == nil then return false end
    map[s.key] = packItems(parts, serverNow())
    pruneMap(map, itemCharacters(), s.key, itemsStamp)
    return true
end

-- ── The roll-up, packed ─────────────────────────────────────────────────────

-- The row kinds, one letter each. A seller invoice and a buyer invoice are the same
-- store kind with opposite money, so they take two letters.
local KIND_CODE = {
    sale_invoice_observed = "s", purchase_observed = "p", post_observed = "P",
    cancel_observed = "c", vendor_sale_observed = "v", vendor_purchase_observed = "w",
    mail_sent_observed = "m", craft_observed = "k",
}
local CODE_KIND = {}
for kind, code in pairs(KIND_CODE) do CODE_KIND[code] = kind end
CODE_KIND.b = "sale_invoice_observed"

local function rowCode(row)
    if row.kind == "sale_invoice_observed" and row.buyer then return "b" end
    return KIND_CODE[row.kind]
end

local function ledgerRows(filter)
    local summary = answer("LedgerSummary", filter)
    if type(summary) ~= "table" or type(summary.rows) ~= "table" then return nil end
    return summary
end

-- Why this character's ledger records nothing here, or nil where it does. The store
-- (Ledger.lua `ledgerStore` / `readableStore`) is scoped to the desktop app's
-- collection generation and neither writes nor reads a row without one — except in
-- standalone mode, where no desktop app has ever written this install and the rows
-- land in a local store of their own (Ledger.lua "Standalone mode") — and the addon's
-- own switch (`BBB.LEDGER_ENABLED`) closes it too. Each is a different sentence from
-- "nothing was sold": the summary answers zeros in all three, and a zero there would
-- read as a fact about the player's trading.
--   "unreadable"  the ledger's reader is missing
--   "off"         transaction recording is switched off in the addon
--   "unrecorded"  no collection generation and not standalone (a helper-written
--                 install whose policy is not loaded), so no row is written
local function ledgerNotRecording()
    if type(BBB.LedgerSummary) ~= "function" then return "unreadable" end
    if BBB.LEDGER_ENABLED == false then return "off" end
    if answer("CollectionGeneration") == nil and answer("LedgerDestination") ~= "local" then
        return "unrecorded"
    end
    return nil
end

-- The one-letter form a roll-up carries, so another character's page can say the
-- same about the summary it left.
local LEDGER_CODE = { unreadable = "x", off = "o", unrecorded = "u" }
local CODE_LEDGER = { x = "unreadable", o = "off", u = "unrecorded" }

-- This character's gold series on one scale, as absolute index -> value.
local function ownSeries(key, scale)
    local series = answer("GoldSeries", key, scale)
    if type(series) ~= "table" or type(series.values) ~= "table" then return nil end
    local first = tonumber(series.firstBucket)
    if first == nil then return nil end
    local gap = gapValue()
    local cells = {}
    for i = 1, #series.values do
        local v = tonumber(series.values[i])
        if v ~= nil and v ~= gap and v >= 0 then cells[first + i - 1] = v end
    end
    return cells
end

-- The mailbox gold this character is known to hold: this file's own reading, else
-- the consented roster's, whichever is newer; nil where neither exists. The second
-- answer says the reading does not cover the whole mailbox.
local function knownMailGold(key)
    local s = session.key == key and session or nil
    local own = s and s.mailGold or nil
    local roster = rosterTable()
    local entry = roster and roster[key]
    local rosterAt = type(entry) == "table" and stampOf(entry.mailGoldAt) or nil
    local rosterCopper = type(entry) == "table" and copperOf(entry.mailGold) or nil
    if own ~= nil and own.copper ~= nil and (rosterAt == nil or (own.at or 0) >= rosterAt) then
        return own.copper, own.partial == true
    end
    if rosterCopper ~= nil then
        return rosterCopper, type(entry) == "table" and entry.mailGoldTruncated == true
    end
    return nil, nil
end

--- The live mailbox gold this file read, for Gold.lua's local sampler.
function BBB:DashboardMailGold()
    local key = currentKey()
    if key == nil then return nil, nil end
    return knownMailGold(key)
end

local function packCells(cells, first, last)
    local out = {}
    for index = first, last do
        local c = cells[index]
        if c == nil then
            out[#out + 1] = ",,,"
        else
            out[#out + 1] = (c.g and enc(c.g) or "") .. ","
                .. ((c.s or 0) ~= 0 and enc(c.s) or "") .. ","
                .. ((c.b or 0) ~= 0 and enc(c.b) or "") .. ","
                .. ((c.f or 0) ~= 0 and enc(c.f) or "")
        end
    end
    return table.concat(out, ";")
end

local function cellAt(cells, index)
    local c = cells[index]
    if c == nil then
        c = {}
        cells[index] = c
    end
    return c
end

-- The live balance of the character playing, through Gold.lua's own vouched read.
local function liveGold()
    local copper = answer("LocalGoldNow")
    return copperOf(copper)
end

local function textField(value)
    if type(value) ~= "string" then return "" end
    return (value:gsub("[|;]", ""))
end

-- One roll-up as its packed string, from its parts: `r.hours` and `r.days` map an
-- absolute bucket index to `{ g, s, b, f }` (close gold, sold, bought, fees), over the
-- ROLLUP_HOURS hours ending at `r.lastHour` and the ROLLUP_DAYS days ending at
-- `r.lastDay`; `r.rows` are ledger rows newest first. Answers nil for a summary whose
-- buckets alone overfill the cap even without its days.
local function packRollupFields(r)
    local fields = {
        ROLLUP_VERSION, r.gv or "", enc(r.at or 0), r.gold and enc(r.gold) or "",
        r.mail and enc(r.mail) or "", enc(r.goldAt or r.at or 0), enc(r.lastHour or 0),
        enc(r.lastDay or 0),
        packCells(r.hours or {}, (r.lastHour or 0) - ROLLUP_HOURS + 1, r.lastHour or 0),
        packCells(r.days or {}, (r.lastDay or 0) - ROLLUP_DAYS + 1, r.lastDay or 0),
    }
    local head = table.concat(fields, "|")
    local tail = "|" .. textField(r.name) .. "|" .. textField(r.realm)
        .. "|" .. (LEDGER_CODE[r.ledger] or "")
    -- THE ROWS FILL WHAT IS LEFT, newest first, and say when they stopped short: the
    -- buckets above are complete by construction, the rows are the part of a busy
    -- character's month the cap can cut, and a reader summing them has to know.
    local budget = rollupChars() - #head - #tail - 8
    local cells, used, cut = {}, 0, false
    for _, row in ipairs(r.rows or {}) do
        local code = rowCode(row)
        if code then
            local cell = enc(row.at) .. "," .. code .. "," .. enc(row.itemId or 0) .. ","
                .. enc(row.qty or 0) .. "," .. enc(row.signedNet or 0)
            -- A row with no id (a sale booked from its mailbox invoice) carries its
            -- name as a trailing sixth field, else it reached the other characters'
            -- pages nameless. Everything after the fifth comma is the name, so a
            -- comma inside it survives; a reader that predates the field reads five.
            local name = row.itemId == nil and textField(row.itemName) or ""
            if name ~= "" then cell = cell .. "," .. name end
            if used + #cell + 1 > budget then
                cut = true
                break
            end
            cells[#cells + 1] = cell
            used = used + #cell + 1
        end
    end
    local packed = head .. "|" .. table.concat(cells, ";") .. "|" .. (cut and "1" or "") .. tail
    if #packed > rollupChars() then
        -- A summary the buckets alone overfill (a balance of absurd digits in every
        -- cell) keeps the hours and drops the days rather than being refused whole.
        fields[10] = ""
        packed = table.concat(fields, "|") .. "||1" .. tail
        if #packed > rollupChars() then return nil end
    end
    return packed
end

-- This character's roll-up, from its own stores.
local function packRollup(key, now)
    local hourLast = math.floor(now / HOUR)
    local hourFirst = hourLast - ROLLUP_HOURS + 1
    local dayLast = localDay(now)
    local dayFirst = dayLast - ROLLUP_DAYS + 1
    local hours, days = {}, {}
    local hourly = ownSeries(key, "hour") or {}
    for index, value in pairs(hourly) do
        if index >= hourFirst and index <= hourLast then cellAt(hours, index).g = value end
    end
    local daily = ownSeries(key, "day") or {}
    for index, value in pairs(daily) do
        if index >= dayFirst and index <= dayLast then cellAt(days, index).g = value end
    end
    local mail = knownMailGold(key)
    local gold, goldAt = liveGold(), now
    if gold == nil then
        -- The newest recorded balance, where the live read cannot vouch for one.
        local newest = nil
        for index in pairs(hourly) do
            if newest == nil or index > newest then newest = index end
        end
        if newest ~= nil then
            gold, goldAt, mail = hourly[newest], newest * HOUR, nil
        end
    elseif next(hourly) ~= nil or next(daily) ~= nil then
        cellAt(hours, hourLast).g = gold + (mail or 0)
        cellAt(days, dayLast).g = gold + (mail or 0)
    end

    local rows = {}
    local notRecording = ledgerNotRecording()
    local summary = notRecording == nil and ledgerRows() or nil
    if notRecording == nil and summary == nil then notRecording = "unreadable" end
    if summary ~= nil then
        for _, row in ipairs(summary.rows) do
            local at = stampOf(row.at)
            if at ~= nil then
                local h = math.floor(at / HOUR)
                local d = localDay(at)
                local sale, purchase, cost = tonumber(row.sale) or 0, tonumber(row.purchase) or 0,
                    tonumber(row.cost) or 0
                if h >= hourFirst and h <= hourLast then
                    local c = cellAt(hours, h)
                    c.s, c.b, c.f = (c.s or 0) + sale, (c.b or 0) + purchase, (c.f or 0) + cost
                end
                if d >= dayFirst and d <= dayLast then
                    local c = cellAt(days, d)
                    c.s, c.b, c.f = (c.s or 0) + sale, (c.b or 0) + purchase, (c.f or 0) + cost
                end
                if at >= now - ROLLUP_ROW_SECONDS and rowCode(row) then rows[#rows + 1] = row end
            end
        end
    end
    table.sort(rows, function(a, b) return (a.at or 0) > (b.at or 0) end)

    local name = answer("GetPlayerName") or select(1, keyParts(key))
    local realm = answer("GetDisplayRealmName") or select(2, keyParts(key))
    return packRollupFields({
        gv = gameVersion(), at = now, gold = gold, mail = mail, goldAt = goldAt,
        lastHour = hourLast, lastDay = dayLast, hours = hours, days = days, rows = rows,
        name = name, realm = realm, ledger = notRecording,
    })
end

local function parseCells(text, last)
    local out = {}
    if type(text) ~= "string" or text == "" or last == nil then return out end
    local cells = split(text, ";")
    local first = last - #cells + 1
    for i, cell in ipairs(cells) do
        if cell ~= ",,," then
            local f = split(cell, ",")
            local c = { g = copperOf(dec(f[1])), s = dec(f[2]) or 0, b = dec(f[3]) or 0,
                f = dec(f[4]) or 0 }
            out[first + i - 1] = c
        end
    end
    return out
end

local function parseRollup(packed)
    if type(packed) ~= "string" then return nil end
    local f = split(packed, "|")
    if f[1] ~= ROLLUP_VERSION then return nil end
    local out = {
        gv = f[2] ~= "" and f[2] or nil,
        at = dec(f[3]), gold = copperOf(dec(f[4])), mail = copperOf(dec(f[5])),
        goldAt = dec(f[6]), lastHour = dec(f[7]), lastDay = dec(f[8]),
        truncated = f[12] == "1",
        name = f[13] ~= "" and f[13] or nil, realm = f[14] ~= "" and f[14] or nil,
        -- Absent on a summary packed before the field existed: that one recorded.
        ledger = CODE_LEDGER[f[15] or ""],
    }
    out.hours = parseCells(f[9], out.lastHour)
    out.days = parseCells(f[10], out.lastDay)
    out.rows = {}
    if f[11] ~= nil and f[11] ~= "" then
        for _, cell in ipairs(split(f[11], ";")) do
            local r = split(cell, ",")
            local kind = CODE_KIND[r[2] or ""]
            local at = stampOf(dec(r[1]))
            if kind and at then
                local name = #r > 5 and table.concat(r, ",", 6) or ""
                out.rows[#out.rows + 1] = {
                    at = at, kind = kind, buyer = r[2] == "b" or nil,
                    itemId = itemIdOf(dec(r[3])), qty = dec(r[4]),
                    signedNet = dec(r[5]) or 0, itemName = name ~= "" and name or nil,
                }
            end
        end
    end
    return out
end

local function rollupStamp(packed)
    if type(packed) ~= "string" then return nil end
    local f = split(packed, "|")
    return dec(f[3])
end

--- Pack this character's roll-up and item snapshot into the account file now.
--- Answers true when the roll-up was written.
function BBB:DashboardRefreshRollup()
    local key = currentKey()
    local now = serverNow()
    if key == nil or now == nil then return false end
    local ok, packed = pcall(packRollup, key, now)
    local wrote = false
    if ok and type(packed) == "string" then
        local map = storeMap("rollup", true)
        if map ~= nil then
            map[key] = packed
            pruneMap(map, rollupCharacters(), key, rollupStamp)
            wrote = true
        end
    end
    pcall(writeItems)
    return wrote
end

-- ── The characters on this game version ─────────────────────────────────────

-- Parsed summaries, kept while their packed string is unchanged: a repaint re-reads
-- the account file's strings, and re-parsing fifty 8 KB summaries on every range press
-- would be most of a repaint's cost. A string that changed (a character's next
-- logout) is parsed once again. The parse is a pure read, so a parsed table is shared
-- only with readers that do not write to it (the model copies what it keeps).
local rollupCache, itemsCache = {}, {}

local function cachedParse(cache, key, packed, parse)
    local held = cache[key]
    if held ~= nil and held.packed == packed then return held.parsed end
    local parsed = parse(packed)
    cache[key] = { packed = packed, parsed = parsed }
    return parsed
end

-- Every character this computer knows in the running ECONOMY: the one playing, every
-- roll-up, every item snapshot and every roster row on the same game version AND the
-- same region token (`economyOf`). Gold never moves between game versions, between
-- Era, Season of Discovery and Hardcore, or between US and EU, so a character in
-- another economy is in no total here. A client that cannot name its own character
-- cannot place itself in one, and reads no other character at all.
local function collectCharacters()
    local mine = gameVersion()
    local me = currentKey()
    local myEconomy = economyOf(me)
    local byKey, list = {}, {}
    local function add(key, gv)
        if type(key) ~= "string" or key == "" then return nil end
        if key ~= me then
            if mine == nil or gv ~= mine then return nil end
            if myEconomy == nil or economyOf(key) ~= myEconomy then return nil end
        end
        local c = byKey[key]
        if c == nil then
            local name, realm = keyParts(key)
            c = { key = key, name = name or key, realm = realm, current = key == me }
            byKey[key] = c
            list[#list + 1] = c
        end
        return c
    end
    if me ~= nil then
        local c = add(me, mine)
        c.name = answer("GetPlayerName") or c.name
        c.realm = answer("GetDisplayRealmName") or c.realm
    end
    local rollups = storeMap("rollup", false)
    for key, packed in pairs(rollups or {}) do
        local parsed = key ~= me and cachedParse(rollupCache, key, packed, parseRollup) or nil
        if parsed ~= nil then
            local c = add(key, parsed.gv)
            if c then
                c.rollup = parsed
                c.name = parsed.name or c.name
                c.realm = parsed.realm or c.realm
            end
        end
    end
    local roster = rosterTable()
    for key, entry in pairs(roster or {}) do
        if type(entry) == "table" then
            local c = add(key, entry.gameVersion)
            if c then
                c.roster = entry
                if type(entry.name) == "string" and not c.current and c.rollup == nil then
                    c.name = entry.name
                end
                if type(entry.realm) == "string" and c.realm == nil then c.realm = entry.realm end
            end
        end
    end
    local items = storeMap("items", false)
    for key, packed in pairs(items or {}) do
        -- An item snapshot carries no game version of its own, so it joins only a
        -- character another store already placed on this one.
        local c = byKey[key]
        if c ~= nil and key ~= me then c.items = cachedParse(itemsCache, key, packed, parseItems) end
    end
    -- The character playing first, then the richest: a long roster's table and picker
    -- show the characters that carry the account before the ones that do not.
    local function worth(c)
        local held = c.rollup and c.rollup.gold or nil
        if held == nil and type(c.roster) == "table" then held = copperOf(c.roster.gold) end
        return held or 0
    end
    for _, c in ipairs(list) do c.worth = worth(c) end
    table.sort(list, function(a, b)
        if a.current ~= b.current then return a.current end
        if a.worth ~= b.worth then return a.worth > b.worth end
        return tostring(a.name) < tostring(b.name)
    end)
    return list, byKey
end

--- The characters on this game version, the one playing first: `{ key, name, realm,
--- current }` each, for the scope picker.
function BBB:DashboardCharacters()
    local list = collectCharacters()
    local out = {}
    for i, c in ipairs(list) do
        out[i] = { key = c.key, name = c.name, realm = c.realm, current = c.current }
    end
    return out
end

-- ── Gold ────────────────────────────────────────────────────────────────────

-- One character's readings on one scale as absolute index -> balance.
local function characterCells(c, scale)
    if c.current then
        local own = ownSeries(c.key, scale) or {}
        return own
    end
    local out = {}
    local parsed = c.rollup
    if parsed ~= nil then
        local source = scale == "hour" and parsed.hours or parsed.days
        for index, cell in pairs(source) do
            if cell.g ~= nil then out[index] = cell.g end
        end
    end
    return out
end

-- A character's newest recorded balance and roughly when: the newest hour, else the
-- newest day (dated at its start). nil where it has recorded none.
local function newestReading(c)
    for _, scale in ipairs({ "hour", "day" }) do
        local cells = characterCells(c, scale)
        local newest = nil
        for index in pairs(cells) do
            if newest == nil or index > newest then newest = index end
        end
        if newest ~= nil then
            return cells[newest], newest * (scale == "hour" and HOUR or DAY)
        end
    end
    return nil, nil
end

-- What one character holds now, and since when: the live read for the character
-- playing; otherwise the newer of its own summary and the consented roster row.
local function characterGold(c)
    if c.current then
        local gold = liveGold()
        local mail = knownMailGold(c.key)
        if gold ~= nil then return gold, mail, serverNow() end
    end
    local gold, mail, at = nil, nil, nil
    if c.rollup ~= nil and c.rollup.gold ~= nil then
        gold, mail, at = c.rollup.gold, c.rollup.mail, c.rollup.goldAt or c.rollup.at
    end
    local entry = c.roster
    if type(entry) == "table" then
        local rosterGold = copperOf(entry.gold)
        local rosterAt = stampOf(entry.goldAt) or stampOf(entry.capturedAt)
        if rosterGold ~= nil and (gold == nil or (rosterAt or 0) > (at or 0)) then
            gold, mail, at = rosterGold, copperOf(entry.mailGold), rosterAt
        end
    end
    if gold == nil then
        -- No balance read or left behind (the character playing, on a client whose
        -- live read has not vouched yet; an alt whose summary carries readings and no
        -- closing balance): its own newest recorded one, which already counts the
        -- mailbox the recorder counted.
        gold, at = newestReading(c)
        mail = nil
    end
    return gold, mail, at
end

local RANGE_FALLBACK = {
    ["1d"] = { scale = "hour", buckets = 24 }, ["3d"] = { scale = "hour", buckets = 72 },
    ["7d"] = { scale = "hour", buckets = 168 }, ["30d"] = { scale = "day", buckets = 30 },
}

local function rangeSpec(rangeId, now)
    local spec = nil
    local ranges = answer("GoldSeriesRanges")
    for _, r in ipairs(type(ranges) == "table" and ranges or {}) do
        if type(r) == "table" and r.id == rangeId then spec = r end
    end
    spec = spec or RANGE_FALLBACK[rangeId] or RANGE_FALLBACK[DEFAULT_RANGE]
    local scale = spec.scale == "day" and "day" or "hour"
    local seconds = scale == "day" and DAY or HOUR
    local size = tonumber(spec.buckets) or 24
    local last = scale == "day" and localDay(now) or math.floor(now / HOUR)
    local first = last - size + 1
    return {
        id = RANGE_IDS[rangeId] and rangeId or DEFAULT_RANGE, scale = scale,
        seconds = seconds, buckets = size, first = first, last = last,
        -- Every row since this instant is a candidate; the bucket index then decides.
        since = now - size * seconds - DAY,
        labelUtc = scale == "day" or nil,
    }
end

local function bucketOf(range, at)
    if range.scale == "day" then return localDay(at) end
    return math.floor(at / HOUR)
end

-- One character's readings across the range: `lane[i]` its balance in bucket i, its
-- newest reading carried forward because a balance stands until it moves, nil before
-- its first; `observed[i]` where bucket i holds a reading of its own. The seed is the
-- newest reading before the window, so a quiet character stands from the window's
-- first bucket; a day reading seeds an hour range when the hours hold nothing that old.
local function readingLane(c, range)
    local cells = characterCells(c, range.scale)
    local seed, seedIndex = nil, nil
    for index, value in pairs(cells) do
        if index < range.first and (seedIndex == nil or index > seedIndex) then
            seed, seedIndex = value, index
        end
    end
    if seed == nil and range.scale == "hour" then
        local days = characterCells(c, "day")
        local firstDay = localDay(range.first * HOUR)
        for index, value in pairs(days) do
            if index < firstDay and (seedIndex == nil or index > seedIndex) then
                seed, seedIndex = value, index
            end
        end
    end
    local lane, observed = {}, {}
    local running = seed
    for i = 1, range.buckets do
        local reading = cells[range.first + i - 1]
        if reading ~= nil then
            running = reading
            observed[i] = true
        end
        lane[i] = running
    end
    return lane, observed
end

-- The account's (or one character's) balance per bucket over the range.
--
-- EVERY BUCKET SUMS THE SAME CHARACTERS: each one with a known balance, in every
-- bucket from the first that any character has a reading for. A character stands in
-- the buckets before its own first reading at its EARLIEST known balance (that first
-- reading, or, with none in the window, the balance it holds now), held flat: a
-- character whose history starts inside the range, or who is known only by the
-- balance it left (a roll-up with no cells, a roster row), adds a flat band rather
-- than arriving in one bucket as a cliff. The change is therefore the sum of each
-- character's own movement and never a balance appearing, and the last bucket is
-- every character's balance now, so the chart and the headline cannot disagree
-- about it.
--
-- A bucket before any character had a reading is a gap, never a zero, and a first
-- session's live balance alone is not a history: with no reading anywhere there is
-- no chart and no change, only the balance.
local function goldBlock(range, chars)
    local gap = gapValue()
    local n = range.buckets
    local values, carried = {}, {}
    for i = 1, n do values[i] = gap end
    local lanes = {}
    local now, mailNow, nowAt, historyFrom = 0, 0, nil, nil
    for _, c in ipairs(chars) do
        local gold, mail, at = characterGold(c)
        local lane, observed = readingLane(c, range)
        local first = nil
        for i = 1, n do
            if lane[i] ~= nil then
                first = i
                break
            end
        end
        local balance = gold ~= nil and (gold + (mail or 0)) or lane[n]
        if balance ~= nil then
            now = now + balance
            if gold ~= nil then mailNow = mailNow + (mail or 0) end
            if at ~= nil and (nowAt == nil or at < nowAt) then nowAt = at end
            if first ~= nil and (historyFrom == nil or first < historyFrom) then
                historyFrom = first
            end
            local earliest = first ~= nil and lane[first] or balance
            for i = 1, (first or (n + 1)) - 1 do lane[i] = earliest end
            lane[n] = balance
            -- The character playing is READ in its last bucket, not carried into it.
            if c.current and gold ~= nil then observed[n] = true end
            lanes[#lanes + 1] = { lane = lane, observed = observed }
        end
    end
    if historyFrom ~= nil then
        for i = historyFrom, n do
            local sum = 0
            for _, l in ipairs(lanes) do
                sum = sum + l.lane[i]
                if not l.observed[i] then carried[i] = true end
            end
            values[i] = sum
        end
    end
    local block = {
        series = { values = values, carried = carried, firstBucket = range.first,
            lastBucket = range.last, seconds = range.seconds, labelUtc = range.labelUtc },
        characters = #lanes,
    }
    if #lanes > 0 then block.now = now end
    -- The part of "gold now" waiting in mailboxes, so the headline can say so.
    if mailNow > 0 then block.mail = mailNow end
    block.nowAt = nowAt
    -- THE CHANGE IS THE CHART'S OWN: its last bucket less its first, over the same
    -- characters, so it is what moved and nothing that merely came into view.
    if historyFrom ~= nil then
        local start, last = values[historyFrom], values[n]
        block.start = start
        block.startBucket = range.first + historyFrom - 1
        block.change = last - start
        if start > 0 then block.pct = (last - start) / start * 100 end
    end
    return block
end

-- ── The ledger ──────────────────────────────────────────────────────────────

-- The row kinds a "sales and purchases" list shows: money for goods, in or out.
local TRADE_KIND = {
    sale_invoice_observed = true, purchase_observed = true,
    vendor_sale_observed = true, vendor_purchase_observed = true,
}

local function isSale(row)
    return (row.kind == "sale_invoice_observed" and not row.buyer)
        or row.kind == "vendor_sale_observed"
end

local function isPurchase(row)
    return (row.kind == "sale_invoice_observed" and row.buyer)
        or row.kind == "purchase_observed" or row.kind == "vendor_purchase_observed"
end

-- How many of a range's buckets one bar of the sales-and-purchases chart stands for.
local FLOW_GROUP = { ["1d"] = 1, ["3d"] = 6, ["7d"] = 24, ["30d"] = 1 }

local function ledgerBlock(range, chars)
    local block = {
        sales = 0, purchases = 0, fees = 0, net = 0, soldCount = 0, boughtCount = 0,
        buckets = { sales = {}, spent = {} }, top = {}, recent = {}, rowsSeen = 0,
    }
    for i = 1, range.buckets do
        block.buckets.sales[i], block.buckets.spent[i] = 0, 0
    end
    local function addBucket(index, sale, purchase, cost)
        local i = index - range.first + 1
        if i < 1 or i > range.buckets then return false end
        block.sales = block.sales + sale
        block.purchases = block.purchases + purchase
        block.fees = block.fees + cost
        block.buckets.sales[i] = block.buckets.sales[i] + sale
        -- Spent is what left the player's pocket: purchases and the house's cut, net of
        -- a deposit that came back (a cancel's refund can make one bucket's fee
        -- negative, and the bar then stands shorter rather than below zero).
        local spent = purchase + cost
        if spent < 0 then spent = 0 end
        block.buckets.spent[i] = block.buckets.spent[i] + spent
        return true
    end
    local rows = {}
    -- Which characters' ledgers are in the figures, and why the others are not: a
    -- ledger that records nothing here answers zeros, and the block says so rather
    -- than drawing them as the player's trading.
    local recorded, reasons, mine, mineRecorded = 0, {}, nil, false
    for _, c in ipairs(chars) do
        if c.current then
            local why = ledgerNotRecording()
            local summary = why == nil and ledgerRows({ since = range.since }) or nil
            if why == nil and summary == nil then why = "unreadable" end
            if why ~= nil then
                reasons[why] = (reasons[why] or 0) + 1
                mine = why
            else
                recorded = recorded + 1
                mineRecorded = true
                for _, row in ipairs(summary.rows) do
                    local at = stampOf(row.at)
                    if at ~= nil then
                        local inRange = addBucket(bucketOf(range, at), tonumber(row.sale) or 0,
                            tonumber(row.purchase) or 0, tonumber(row.cost) or 0)
                        if inRange then
                            rows[#rows + 1] = {
                                at = at, kind = row.kind, buyer = row.buyer, itemId = row.itemId,
                                itemName = row.itemName, qty = tonumber(row.qty),
                                signedNet = tonumber(row.signedNet) or 0, character = c.key,
                                played = true,
                            }
                        end
                    end
                end
            end
        elseif c.rollup ~= nil and c.rollup.ledger ~= nil then
            reasons[c.rollup.ledger] = (reasons[c.rollup.ledger] or 0) + 1
        elseif c.rollup ~= nil then
            recorded = recorded + 1
            local source = range.scale == "hour" and c.rollup.hours or c.rollup.days
            for index, cell in pairs(source) do
                addBucket(index, cell.s or 0, cell.b or 0, cell.f or 0)
            end
            local oldest = nil
            for _, row in ipairs(c.rollup.rows) do
                local index = bucketOf(range, row.at)
                if index >= range.first and index <= range.last then
                    rows[#rows + 1] = {
                        at = row.at, kind = row.kind, buyer = row.buyer, itemId = row.itemId,
                        itemName = row.itemName, qty = tonumber(row.qty),
                        signedNet = row.signedNet or 0, character = c.key,
                    }
                end
                if oldest == nil or row.at < oldest then oldest = row.at end
            end
            -- A summary whose rows stopped short of the range's start: its totals above
            -- are whole, its item lines are not.
            if c.rollup.truncated and (oldest == nil or oldest > range.since + DAY) then
                block.partial = true
            end
        end
    end
    block.net = block.sales - block.purchases - block.fees
    block.rowsSeen = #rows
    -- THE BLOCK'S STATUS. The character playing speaks first: its reason is this
    -- install's (the generation and the switch are the install's, so no character
    -- here records while it does not), and an unreadable store is a fault to state,
    -- never to fold into a total of the others. Otherwise "ok" once any character
    -- in scope has a ledger this page reads, its figures being those characters'
    -- (`notRecorded` counts the rest); else the strongest reason among the summaries
    -- (an unreadable store, recording switched off, no collection generation); and
    -- "unplayed" for a scope of characters that have left no summary yet (known only
    -- from the roster), whose trading this computer has never seen.
    --
    -- "full" is "ok" with a WARNING: the figures stand, but the character playing runs
    -- standalone (Ledger.lua "Standalone mode") and its full local store has refused
    -- `refused` rows, so they leave out that many transactions. Never "ok", which would
    -- claim the profit is the whole of the player's trading; never a reason in place of
    -- the figures, which would hide the trading it did keep. The count is the store's
    -- own (`BBB:LedgerState`): its rows lost for good are spent once its rows age out
    -- or the player clears room, and a refused mail sale counts until a later mailbox
    -- visit records it.
    local notRecorded = 0
    for _, count in pairs(reasons) do notRecorded = notRecorded + count end
    local refused = 0
    if mine == nil and mineRecorded then
        local state = answer("LedgerState")
        if type(state) == "table" and state.standalone == true then
            local count = tonumber(state.localRefused)
            if count ~= nil and count == count and count > 0 and count < 2 ^ 53 then
                refused = math.floor(count)
            end
        end
    end
    if mine ~= nil then
        block.status = mine
    elseif recorded > 0 and refused > 0 then
        block.status = "full"
        block.refused = refused
        if notRecorded > 0 then block.notRecorded = notRecorded end
    elseif recorded > 0 then
        block.status = "ok"
        if notRecorded > 0 then block.notRecorded = notRecorded end
    elseif reasons.unreadable then
        block.status = "unreadable"
    elseif reasons.off then
        block.status = "off"
    elseif reasons.unrecorded then
        block.status = "unrecorded"
    else
        block.status = "unplayed"
    end
    block.unreadable = block.status == "unreadable" or nil

    -- THE FLOW BARS PARTITION THE RANGE: a day of hours one bar an hour, three days in
    -- the local day's six-hour quarters, a week in local days, a month one bar a day.
    -- Grouped from the same buckets the totals are summed from, so the bars always add
    -- up to the Sold and Spent figures under them. A grouped bar is a block of the
    -- player's OWN clock (BBB.LocalBlockIndex, GoldSeries.lua), not `per` hours counted
    -- from the range's first: counted from there, a week's bar ran from the current
    -- hour to the same hour the next day, so it straddled two dates, stood half across
    -- the midnight labels, and its hover named only its first hour. The range's two
    -- ends are then part-blocks, and `spans` says how many buckets each bar holds.
    local per = FLOW_GROUP[range.id] or 1
    local flow = { sales = {}, spent = {}, starts = {}, spans = {}, seconds = range.seconds,
        labelUtc = range.labelUtc, per = per, buckets = range.buckets }
    local localBlock = BBB.LocalBlockIndex
    local blockSeconds = per * range.seconds
    local function blockOf(i)
        if per <= 1 then return i end
        local at = (range.first + i - 1) * range.seconds
        if type(localBlock) == "function" then
            local ok, index = pcall(localBlock, at, blockSeconds)
            if ok and type(index) == "number" then return index end
        end
        return math.floor(at / blockSeconds)
    end
    local bar, key = 0, nil
    for i = 1, range.buckets do
        local k = blockOf(i)
        if bar == 0 or k ~= key then
            bar, key = bar + 1, k
            flow.sales[bar], flow.spent[bar], flow.spans[bar] = 0, 0, 0
            flow.starts[bar] = range.first + i - 1
        end
        flow.sales[bar] = flow.sales[bar] + block.buckets.sales[i]
        flow.spent[bar] = flow.spent[bar] + block.buckets.spent[i]
        flow.spans[bar] = flow.spans[bar] + 1
    end
    block.flow = flow

    -- A SALE HAS A NAME AND NO ID: a mailbox invoice names its item and carries no id
    -- (Mail.lua), so a row keyed by id alone left every sale out of Top items. An
    -- id-less row takes the id another row in scope files under the same name (a
    -- purchase, a post: the player's own client named both), and is keyed by its
    -- name where none does. ONLY ONE id: Retail's quality-tier reagents are distinct
    -- ids under one name, and a name two ids share says nothing about which tier
    -- sold (`false` marks it). A craft's name is its recipe's, never an item's.
    local idByName = {}
    for _, row in ipairs(rows) do
        if row.itemId ~= nil and type(row.itemName) == "string"
            and row.kind ~= "craft_observed" then
            local held = idByName[row.itemName]
            if held == nil then
                idByName[row.itemName] = row.itemId
            elseif held ~= row.itemId then
                idByName[row.itemName] = false
            end
        end
    end
    local byItem, order = {}, {}
    block.soldAuctions = 0
    for _, row in ipairs(rows) do
        if row.itemId == nil and row.itemName ~= nil then
            row.itemId = idByName[row.itemName] or nil
        end
        if row.kind == "sale_invoice_observed" and not row.buyer then
            block.soldAuctions = block.soldAuctions + 1
        end
        if isSale(row) then block.soldCount = block.soldCount + 1 end
        if isPurchase(row) then block.boughtCount = block.boughtCount + 1 end
        local key = row.itemId or row.itemName
        if key ~= nil and (isSale(row) or isPurchase(row)) then
            local item = byItem[key]
            if item == nil then
                item = { itemId = row.itemId, itemName = row.itemName, net = 0, soldQty = 0,
                    boughtQty = 0 }
                byItem[key] = item
                order[#order + 1] = item
            end
            item.net = item.net + row.signedNet
            if isSale(row) then item.soldQty = item.soldQty + (row.qty or 0) end
            if isPurchase(row) then item.boughtQty = item.boughtQty + (row.qty or 0) end
            if item.itemName == nil then item.itemName = row.itemName end
            -- The character playing traded it: the Ledger, which holds only their
            -- rows, has something to drill into.
            if row.played then item.played = true end
        end
    end
    table.sort(order, function(a, b)
        if a.net ~= b.net then return a.net > b.net end
        if (a.itemId or 0) ~= (b.itemId or 0) then return (a.itemId or 0) < (b.itemId or 0) end
        return tostring(a.itemName) < tostring(b.itemName)
    end)
    for i = 1, math.min(#order, 8) do block.top[i] = order[i] end

    local trades = {}
    for _, row in ipairs(rows) do
        if TRADE_KIND[row.kind] then trades[#trades + 1] = row end
    end
    table.sort(trades, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return (a.itemId or 0) < (b.itemId or 0)
    end)
    for i = 1, math.min(#trades, 12) do block.recent[i] = trades[i] end
    block.trades = #trades
    return block
end

-- ── The items the player holds ──────────────────────────────────────────────

-- One character's item parts, each `{ at, rows }` or nil: this file's own reading,
-- else the consented collectors' where theirs is the newer.
local function characterParts(c)
    if c.parts ~= nil then return c.parts end
    local parts = {}
    c.parts = parts
    if c.current then
        local s = claimSession()
        if s ~= nil then
            local bags = readBags()
            if bags ~= nil then s.bags = bags end
            parts.bags, parts.bank, parts.auctions, parts.mail =
                s.bags, s.bank, s.auctions, s.mail
        end
    elseif c.items ~= nil then
        parts.bags, parts.bank = c.items.parts.bags, c.items.parts.bank
        parts.auctions, parts.mail = c.items.parts.auctions, c.items.parts.mail
    end
    local entry = c.roster
    if type(entry) == "table" then
        local inventory = entry.inventory
        local capturedAt = stampOf(entry.capturedAt)
        if type(inventory) == "table" and type(inventory.items) == "table" then
            -- The consented reading's two halves, each taken only where it is the newer:
            -- the character playing always has its bags read live, and its bank only on
            -- a visit this file made itself.
            local invAt = stampOf(inventory.at) or capturedAt
            local bankAt = stampOf(inventory.bankAt) or invAt
            local takeBags = parts.bags == nil or (invAt or 0) > (parts.bags.at or 0)
            local takeBank = inventory.includesBank == true
                and (parts.bank == nil or (bankAt or 0) > (parts.bank.at or 0))
            if takeBags or takeBank then
                local bags, bank = {}, {}
                for _, row in ipairs(inventory.items) do
                    if type(row) == "table" then
                        local id, total = itemIdOf(row[1]), countOf(row[2])
                        local bankCount = tonumber(row[4]) or 0
                        local unbound = tonumber(row[3]) or 0
                        if id and total then
                            local carried = total - bankCount
                            if carried > 0 then
                                bags[#bags + 1] = { id, carried, unbound <= 0 }
                            end
                            if bankCount > 0 then
                                bank[#bank + 1] = { id, bankCount, unbound <= 0 }
                            end
                        end
                    end
                end
                if takeBags then parts.bags = { at = invAt, rows = bags } end
                if takeBank then parts.bank = { at = bankAt, rows = bank } end
            end
        end
        local auctions = entry.auctions
        if type(auctions) == "table" and type(auctions.entries) == "table" then
            local at = stampOf(auctions.at) or capturedAt
            if parts.auctions == nil or (at or 0) > (parts.auctions.at or 0) then
                local rows = {}
                for _, row in ipairs(auctions.entries) do
                    if type(row) == "table" and tonumber(row[6]) ~= 1 then
                        local id, qty = itemIdOf(row[1]), countOf(row[2])
                        if id and qty then
                            rows[#rows + 1] = { id, qty, copperOf(row[3]) or 0, tonumber(row[5]) or 0 }
                        end
                    end
                end
                parts.auctions = { at = at, rows = rows,
                    partial = auctions.truncated == true or nil }
            end
        end
        local mail = entry.mail
        if type(mail) == "table" and type(mail.items) == "table" then
            local at = stampOf(mail.at)
            if parts.mail == nil or (at or 0) > (parts.mail.at or 0) then
                local rows = {}
                for _, row in ipairs(mail.items) do
                    if type(row) == "table" then
                        local id, n = itemIdOf(row[1]), countOf(row[2])
                        if id and n then rows[#rows + 1] = { id, n } end
                    end
                end
                parts.mail = { at = at, rows = rows, partial = mail.truncated or nil }
            end
        end
    end
    -- A LISTING PAST ITS END OF LIFE is no longer at the house. The owner list is
    -- re-read only at an auction house, so an expired listing stayed an active row
    -- while its items came home in the mailbox — valued twice, the listing plus the
    -- mail — and one that sold since valued its items beside the money in the gold
    -- tile.
    -- Ended by the rule the auctions location block applies (Locations.lua
    -- `BBB.OwnedAuctionEnded`), and dropped from a copy: the session's own reading
    -- is what the snapshot packs, and it stays the reading it was.
    local listings = parts.auctions
    local ended = BBB.OwnedAuctionEnded
    if listings ~= nil and type(ended) == "function" then
        local now, live, dropped = serverNow(), {}, false
        for _, row in ipairs(listings.rows or {}) do
            local ok, over = pcall(ended, row[4], listings.at, now)
            if ok and over == true then
                dropped = true
            else
                live[#live + 1] = row
            end
        end
        if dropped then
            parts.auctions = { at = listings.at, rows = live, partial = listings.partial }
        end
    end
    return parts
end

local ITEM_PARTS = { "bags", "bank", "auctions", "mail" }

-- The rows one part contributes to a value: `{ itemId, count, isBound }`.
local function partCounts(part, reading, into)
    for _, row in ipairs(reading.rows or {}) do
        into[#into + 1] = {
            itemId = row[1], count = row[2],
            -- A listing or a mailed item is tradeable by construction.
            isBound = (part == "bags" or part == "bank") and row[3] == true or nil,
        }
    end
end

local function valueOf(counts)
    if #counts == 0 then return 0, 0, 0 end
    return answer("ValueItemCounts", counts)
end

-- Whether one character's holdings are priced by THIS client's prices: "here", or
-- "elsewhere" (another realm, the other faction's house where the house is split,
-- another region or ruleset), or "unknown". Every price the quote reads answers for
-- the auction house the character PLAYING stands at, so an alt at another house
-- valued through it would be priced from a market it cannot sell into.
--
-- The alt's own snapshot names its house (`packItems`' market field). A character
-- with none — known only from the consented roster, not played since this build —
-- is placed by what its roster row says: the same region token and realm as the
-- character playing and, on a faction-split house (Classic, WoW Forever), the same
-- faction. Anything it cannot place is not priced here.
local function marketOf(c, here, me)
    if c.current then return "here" end
    if here == nil then return "unknown" end
    local items = c.items
    if items ~= nil and type(items.market) == "string" then
        return items.market == here and "here" or "elsewhere"
    end
    local entry = c.roster
    if type(entry) ~= "table" or me == nil then return "unknown" end
    local _, realm = keyParts(c.key)
    local _, myRealm = keyParts(me)
    if economyOf(c.key) ~= economyOf(me) or realm == nil or realm ~= myRealm then
        return "elsewhere"
    end
    if BBB.IS_CLASSIC then
        local faction = answer("GetUploadFaction")
        if type(entry.faction) ~= "string" or type(faction) ~= "string" then return "unknown" end
        if entry.faction ~= faction then return "elsewhere" end
    end
    return "here"
end

-- The quote among `quotes` whose figure is the OLDEST, and what the set says about
-- its sources: `spread` when the figures were not all read at one instant, `mixed`
-- when they came from more than one source (a sweep of the player's own beside a
-- delivery, say). A total summing items of different ages states the oldest, so the
-- age it names is one no price in it is older than.
local function oldestQuote(quotes)
    local oldest, oldestAt, sources, stamps = nil, nil, {}, {}
    local nSources, nStamps = 0, 0
    for _, quote in ipairs(quotes) do
        if type(quote) == "table" then
            -- The player's own sweep is a source of its own even where it shares the
            -- delivery's kind (WoW Forever's sweep and delivery are both continuous).
            local kind = quote.source ~= nil
                and (tostring(quote.source) .. (quote.fromScan and ":scan" or "")) or nil
            if kind ~= nil and not sources[kind] then
                sources[kind] = true
                nSources = nSources + 1
            end
            local at = tonumber(quote.asOf)
            if at ~= nil then
                if not stamps[at] then
                    stamps[at] = true
                    nStamps = nStamps + 1
                end
                if oldestAt == nil or at < oldestAt then oldest, oldestAt = quote, at end
            elseif oldest == nil then
                oldest = quote
            end
        end
    end
    return oldest, nStamps > 1, nSources > 1
end

local itemsBlock

--- The items block for one scope: `{ state, total, unpriced, counted, quote, spread,
--- mixed, parts, top, byCharacter, perCharacter, elsewhere, pool }`. `state` is
--- "off" (the kill switch), "closed" (no price source is open; `pool` false where
--- this realm has none at all), "elsewhere" (everything read is held at another
--- auction house), "empty" (nothing held has been read) or "ok".
function BBB:DashboardItemsValue(scope)
    local list = collectCharacters()
    local chars = {}
    for _, c in ipairs(list) do
        if scope == nil or scope == "all" or scope == c.key then chars[#chars + 1] = c end
    end
    return itemsBlock(chars)
end

itemsBlock = function(chars)
    local block = { parts = {}, top = {}, byCharacter = {}, perCharacter = {},
        generation = itemsGeneration }
    local here, me = marketKey(), currentKey()
    -- Every part's rows, merged across the characters priced here, and each
    -- character's own.
    local merged, byId = {}, {}
    local partRows = {}
    local charRows, charParts = {}, {}
    local anyReading, anyHere, elsewhere = false, false, 0
    for _, c in ipairs(chars) do
        local parts = characterParts(c)
        local market = nil
        local mine, ages = {}, {}
        for _, part in ipairs(ITEM_PARTS) do
            local reading = parts[part]
            if reading ~= nil then
                anyReading = true
                market = market or marketOf(c, here, me)
                ages[part] = { at = reading.at, partial = reading.partial or nil }
                if market == "here" then
                    anyHere = true
                    local info = block.parts[part]
                    if info == nil then
                        info = { at = reading.at, oldest = reading.at, characters = 0 }
                        block.parts[part] = info
                    end
                    info.characters = info.characters + 1
                    if reading.at ~= nil then
                        if info.at == nil or reading.at > info.at then info.at = reading.at end
                        if info.oldest == nil or reading.at < info.oldest then
                            info.oldest = reading.at
                        end
                    end
                    if reading.partial then info.partial = true end
                    partRows[part] = partRows[part] or {}
                    partCounts(part, reading, partRows[part])
                    local own = {}
                    partCounts(part, reading, own)
                    for _, row in ipairs(own) do mine[#mine + 1] = row end
                    charParts[c.key] = charParts[c.key] or {}
                    charParts[c.key][part] = own
                end
            end
        end
        if market ~= nil then
            block.perCharacter[c.key] = { market = market, parts = ages }
            if market ~= "here" then elsewhere = elsewhere + 1 end
        end
        if market == "here" then
            charRows[c.key] = mine
            for _, row in ipairs(mine) do
                local held = byId[row.itemId]
                if held == nil then
                    held = { itemId = row.itemId, count = 0, isBound = true }
                    byId[row.itemId] = held
                    merged[#merged + 1] = held
                end
                held.count = math.min(held.count + row.count, MAX_COUNT)
                if row.isBound ~= true then held.isBound = false end
            end
        end
    end
    block.items = #merged
    if elsewhere > 0 then block.elsewhere = elsewhere end
    if not anyReading then
        block.state = "empty"
        return block
    end
    -- THE KILL SWITCH FIRST, at call time: switched off, this block makes no price
    -- call at all rather than one that answers nothing.
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
        block.state = "off"
        return block
    end
    if not anyHere then
        block.state = "elsewhere"
        return block
    end
    local counts = {}
    for i, held in ipairs(merged) do
        counts[i] = { itemId = held.itemId, count = held.count,
            isBound = held.isBound and true or nil }
    end
    local total, unpriced, counted = valueOf(counts)
    if type(total) ~= "number" then
        block.state = "closed"
        -- A realm with no price source at all (plain Classic Era, Hardcore) is a
        -- different sentence from a window that is shut right now: a scan there
        -- opens nothing.
        if answer("HasPricePool") == false then block.pool = false end
        return block
    end
    block.state = "ok"
    block.total, block.unpriced, block.counted = total, unpriced, counted

    -- The breakdowns: each item's own value once, through the one value rule, then
    -- multiplied out per part, per character and for the five largest holdings.
    local unit, quotes, valued = {}, {}, {}
    for _, held in ipairs(merged) do
        local copper, basis, quote = answer("ItemUnitValue", held.itemId)
        if type(copper) == "number" and copper > 0 then
            unit[held.itemId] = copper
            quotes[held.itemId] = quote
            valued[#valued + 1] = quote
            held.value = copper * held.count
            held.basis = basis
        end
    end
    local function sum(rows)
        local s = 0
        for _, row in ipairs(rows or {}) do s = s + (unit[row.itemId] or 0) * row.count end
        return s
    end
    local function rowQuotes(rows)
        local out, seen = {}, {}
        for _, row in ipairs(rows or {}) do
            local quote = quotes[row.itemId]
            if quote ~= nil and not seen[row.itemId] then
                seen[row.itemId] = true
                out[#out + 1] = quote
            end
        end
        return out
    end
    for part, rows in pairs(partRows) do block.parts[part].value = sum(rows) end
    for key, rows in pairs(charRows) do
        block.byCharacter[key] = sum(rows)
        local detail = block.perCharacter[key]
        if detail ~= nil then
            detail.value = block.byCharacter[key]
            for part, own in pairs(charParts[key] or {}) do
                if detail.parts[part] then detail.parts[part].value = sum(own) end
            end
            detail.quote, detail.spread, detail.mixed = oldestQuote(rowQuotes(rows))
        end
    end
    local ranked = {}
    for _, held in ipairs(merged) do
        if held.value then ranked[#ranked + 1] = held end
    end
    table.sort(ranked, function(a, b)
        if a.value ~= b.value then return a.value > b.value end
        return a.itemId < b.itemId
    end)
    for i = 1, math.min(#ranked, 5) do
        local held = ranked[i]
        block.top[i] = { itemId = held.itemId, count = held.count, value = held.value,
            unit = unit[held.itemId], basis = held.basis, quote = quotes[held.itemId] }
    end
    -- THE FIGURE'S SOURCE AND AGE ARE ITS OLDEST PRICE'S. A total summing many items
    -- can lean on prices of different ages (a WoW Forever delivery ages each item on
    -- its own; a sweep of the player's own and a delivery mix per item), and the age
    -- a total states must be one no price in it is older than. `spread` and `mixed`
    -- say whether that single age tells the whole story.
    block.quote, block.spread, block.mixed = oldestQuote(valued)
    return block
end

-- ── Your auctions ───────────────────────────────────────────────────────────

local function auctionsBlock(chars, ledger)
    local block = { count = 0, asked = 0, short = 0, characters = 0 }
    if type(ledger) == "table" then block.sold = ledger.soldAuctions end
    local read = false
    for _, c in ipairs(chars) do
        local parts = characterParts(c)
        local reading = parts.auctions
        if reading ~= nil then
            read = true
            local mine = 0
            for _, row in ipairs(reading.rows or {}) do
                block.count = block.count + 1
                block.asked = block.asked + (row[3] or 0)
                if (tonumber(row[4]) or 0) >= 1 and (tonumber(row[4]) or 0) <= 2 then
                    block.short = block.short + 1
                end
                mine = mine + 1
            end
            if mine > 0 then block.characters = block.characters + 1 end
            if reading.at ~= nil and (block.at == nil or reading.at < block.at) then
                block.at = reading.at
            end
            -- A reading that may be short of the whole list says so beside its count.
            if reading.partial then block.partial = true end
        end
    end
    if read then
        block.state = "numbers"
    elseif ownedApi() == nil then
        block.state = "client"
    else
        block.state = "pending"
    end
    return block
end

-- ── To do ───────────────────────────────────────────────────────────────────

-- The sections whose own nav badge feeds the card, in the sidebar's order. The card
-- reads each through the shell's read-only seam, so it can never disagree with the
-- badge the player sees beside the section's name.
local function todoBlock()
    local block = { rows = {} }
    local UI = BBB.UI
    local sections = type(UI) == "table" and UI.WINDOW_SECTIONS or nil
    local badge = type(UI) == "table" and UI.SectionBadgeState or nil
    if type(sections) == "table" and type(badge) == "function" then
        for _, id in ipairs(sections) do
            if id ~= "dashboard" and id ~= "settings" then
                local ok, state, count = pcall(badge, id)
                if ok and type(state) == "string" then
                    block.rows[#block.rows + 1] = { section = id, state = state,
                        count = tonumber(count) }
                end
            end
        end
    end
    local plan = answer("WorkflowPlanState")
    if type(plan) == "table" then
        block.plan = {
            status = plan.status or "none", sequence = tonumber(plan.planSequence),
            expiresAt = tonumber(plan.expiresAt), tasks = tonumber(plan.taskCount),
        }
    else
        block.plan = { status = "none" }
    end
    block.plan.syncOn = answer("TaskSyncAllowed") == true
    return block
end

-- ── Status ──────────────────────────────────────────────────────────────────

-- The desktop's version, sanitized, and only once the app has written this install:
-- a placeholder file preserved across addon updates can still name one it never
-- wrote (A3-6). Fails closed where the sanitizer is missing.
local function appVersion()
    if answer("CollectionPolicyUnwritten") ~= false then return nil end
    local info = BBB.appInfo
    if type(info) ~= "table" or type(info.appVersion) ~= "string" or info.appVersion == "" then
        return nil
    end
    if type(BBB.SafeEcho) ~= "function" then return nil end
    local ok, safe = pcall(BBB.SafeEcho, info.appVersion)
    if ok and type(safe) == "string" and safe ~= "" then return safe end
    return nil
end

local function statusBlock()
    local block = { scanner = type(BBB.GetLastScanAt) == "function" }
    if block.scanner then
        local at = answer("GetLastScanAt")
        if type(at) == "number" then block.lastScanAt = at end
    end
    block.app = appVersion()
    -- Whether the desktop app has written this install at all, which is a different
    -- fact from the version it names: an older helper writes a policy with no version.
    block.appWritten = answer("CollectionPolicyUnwritten") == false
    -- Whether the addon runs standalone: no desktop app has EVER written this install,
    -- which is a different fact again from "not written now" — a hand-replaced install
    -- is unwritten and still the app's. Bridge.lua's `BBB:IsStandalone` is the one
    -- definition.
    block.standalone = answer("IsStandalone") == true
    return block
end

-- ── The model ───────────────────────────────────────────────────────────────

local function guarded(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    return { state = "error" }
end

--- The dashboard for one range and scope. `scope` is "all" or a character key on
--- this game version; a key this computer does not hold reads as "all".
function BBB:DashboardModel(rangeId, scope)
    local now = serverNow() or math.floor(tonumber(BBB.ClientCall(_G.time)) or 0)
    local range = rangeSpec(type(rangeId) == "string" and rangeId or DEFAULT_RANGE, now)
    local list = collectCharacters()
    local chars = {}
    local chosen = "all"
    for _, c in ipairs(list) do
        if scope == c.key then chosen = c.key end
    end
    for _, c in ipairs(list) do
        if chosen == "all" or chosen == c.key then chars[#chars + 1] = c end
    end
    local model = {
        range = range, scope = chosen, now = now, characters = {},
        allCharacters = #list,
    }
    for i, c in ipairs(chars) do
        local gold, mail, at = characterGold(c)
        model.characters[i] = { key = c.key, name = c.name, realm = c.realm,
            current = c.current, gold = gold, mail = mail, at = at }
    end
    model.gold = guarded(goldBlock, range, chars)
    model.ledger = guarded(ledgerBlock, range, chars)
    model.items = guarded(itemsBlock, chars)
    if type(model.items) == "table" and type(model.items.byCharacter) == "table" then
        for _, c in ipairs(model.characters) do
            c.value = model.items.byCharacter[c.key]
        end
    end
    model.auctions = guarded(auctionsBlock, chars, model.ledger)
    model.todo = guarded(todoBlock)
    model.status = guarded(statusBlock)
    model.itemsGeneration = itemsGeneration
    return model
end

--- The model's To do block alone, read now: the sections' own badges and the task
--- list. The page reads it again when a sidebar badge moves under it, which changes
--- no other figure on the page.
function BBB:DashboardTodo()
    return guarded(todoBlock)
end

-- ── The events this file listens for ────────────────────────────────────────
--
-- ONE hidden frame of its own, never an AceEvent registration: AceEvent binds one
-- handler per (addon, event), and every event below already has a handler elsewhere
-- in this addon (Inventory.lua, Mail.lua, OwnedAuctions.lua, Gold.lua) that a second
-- registration would silently replace. Each registration is pcall'd: a client that
-- does not know an event raises on RegisterEvent, and that costs the one reading.
--
-- Nothing here reads on a timer of its own accord. A bag change is re-read a moment
-- after the client's own delayed bag event settles; everything else is read on the
-- event that says it changed.

local EVENTS = {
    "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD",
    "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "PLAYERBANKSLOTS_CHANGED",
    "OWNED_AUCTIONS_UPDATED", "AUCTION_OWNED_LIST_UPDATE",
    "MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_SUCCESS", "CLOSE_INBOX_ITEM", "MAIL_CLOSED",
}

local BAG_DEBOUNCE = 1

local bankOpen = false
local pending = {}

-- THE MAILBOX, read the way Mail.lua reads it and for its reasons. The inbox answers
-- 0 mails for a mailbox it cannot read — shut, or not yet answered after MAIL_SHOW —
-- which is indistinguishable from one the player has just emptied, and a 0 stored
-- here is the mail gold gone from the Gold tile, the mailed items gone from the item
-- value, and the empty reading saved for every other character's page at logout.
--   mail.open      a MAIL_SHOW has been seen and neither MAIL_CLOSED nor
--                  PLAYER_ENTERING_WORLD since: a BELIEF, and only those two retract it
--   mail.vouched   a MAIL_INBOX_UPDATE has landed since this visit's MAIL_SHOW, so the
--                  list the inbox answers from has been built
--   mail.readAt    the throttle's clock: the first update of a burst reads AT ONCE
--                  (leading edge), the rest arm one read a moment later
--   mail.armed     that later read is owed; MAIL_CLOSED flushes it while the inbox may
--                  still answer, and it is dropped if the mailbox shut first
-- A read is refused when it finds no mail and the mailbox is not believed open, and
-- the one read taken AT the close refuses a zero outright: at that instant an inbox
-- that has stopped answering and one emptied a moment ago look the same, and keeping
-- the last reading costs a staleness the next visit heals where storing the zero
-- erases a real mailbox.
local mail = { open = false, vouched = false, readAt = nil, armed = false }

local function later(slot, delay, fn)
    if pending[slot] then return end
    pending[slot] = true
    local scheduled = BBB.ClientAfter and BBB.ClientAfter(delay, function()
        pending[slot] = nil
        pcall(fn)
    end)
    if not scheduled then
        pending[slot] = nil
        pcall(fn)
    end
end

-- Whether this file's own readings are needed this session. Under the characters
-- grant the consented collectors (Inventory.lua, OwnedAuctions.lua, Mail.lua) read the
-- same bank, listings and mailbox into the roster on the same events, and the model
-- reads those (characterParts) — so this file stands down rather than walking the
-- same containers and lists a second time on every event.
local function ownReadsNeeded()
    local fn = BBB.CharacterCollectionAllowed
    if type(fn) ~= "function" then return true end
    local ok, allowed = pcall(fn, BBB)
    return not (ok and allowed == true)
end

local function refreshBags()
    local s = claimSession()
    if s == nil then return end
    local bags = readBags()
    if bags ~= nil then s.bags = bags end
    if bankOpen then
        local bank = readBank()
        if bank ~= nil then s.bank = bank end
    end
    notifyItems()
end

local handlers = {}

handlers.PLAYER_ENTERING_WORLD = function()
    bankOpen = false
    -- A zone change, a portal, an instance or a login: no mailbox frame survives it.
    mail.open, mail.vouched, mail.armed = false, false, false
    claimSession()
end

-- The one write that matters: SavedVariables are serialized after the character
-- leaves the world (a logout, a quit or a /reload), and this fires ahead of
-- PLAYER_LOGOUT on each of them. NOT on PLAYER_LOGOUT itself, deliberately:
-- SavedVarsBudget.lua's logout net measures the account file on that event, and a
-- write landing after its count would be a literal the net never saw.
handlers.PLAYER_LEAVING_WORLD = function() BBB:DashboardRefreshRollup() end

handlers.BAG_UPDATE_DELAYED = function()
    if ownReadsNeeded() then later("bags", BAG_DEBOUNCE, refreshBags) end
end
handlers.PLAYERBANKSLOTS_CHANGED = function()
    if bankOpen and ownReadsNeeded() then later("bags", BAG_DEBOUNCE, refreshBags) end
end

handlers.BANKFRAME_OPENED = function()
    bankOpen = true
    if not ownReadsNeeded() then return end
    local s = claimSession()
    if s == nil then return end
    local bank = readBank()
    if bank ~= nil then s.bank = bank end
    notifyItems()
end

handlers.BANKFRAME_CLOSED = function() bankOpen = false end

-- A listings reading is kept only when it can be the player's list. An EMPTY one
-- with the auction frame shut is the client having dropped the list, not the player
-- having sold everything (OwnedAuctions.lua `StoreOwnedAuctions` refuses the same),
-- and a PARTIAL one never replaces a reading already held: the client re-fires the
-- event as it finishes the list, and that event carries the whole of it. A partial
-- reading with nothing before it stands, flagged, unless it read nothing at all.
local function ownedChanged()
    if not ownReadsNeeded() then return end
    local s = claimSession()
    if s == nil then return end
    local reading = readOwned()
    if reading == nil then return end
    if #reading.rows == 0 and auctionHouseVisible() == false then return end
    if reading.partial and (#reading.rows == 0 or s.auctions ~= nil) then return end
    s.auctions = reading
    notifyItems()
end

handlers.OWNED_AUCTIONS_UPDATED = ownedChanged
handlers.AUCTION_OWNED_LIST_UPDATE = ownedChanged

-- The throttle's clock, in seconds: the client's frame clock where it has one.
local function clockSeconds()
    for _, name in ipairs({ "GetTime", "time" }) do
        local value = tonumber(BBB.ClientCall(_G[name]))
        if value ~= nil and value == value then return value end
    end
    return 0
end

local function mailThrottle()
    return math.max(0, BBB.StoredBound(BBB.MAIL_RESCAN_THROTTLE, 0.5))
end

-- Read the mailbox into the session, under the two refusals above. Answers whether
-- it wrote.
local function readMailInto(s, atClose)
    local items, gold, count = readMailbox()
    if items == nil then return false end
    if count == 0 and (atClose or not mail.open) then return false end
    s.mail, s.mailGold = items, gold
    mail.armed = false
    notifyItems()
    return true
end

local function readMailThrottled()
    local s = claimSession()
    if s == nil then return end
    local throttle = mailThrottle()
    local now = clockSeconds()
    if mail.readAt == nil or now - mail.readAt >= throttle then
        mail.readAt = now
        readMailInto(s, false)
        return
    end
    if mail.armed then return end
    mail.armed = true
    -- The session this read is owed to: a character switch before it fires must not
    -- file one character's mailbox under the next.
    -- With no timer on this client the arm stays set, and MAIL_CLOSED's flush pays it.
    local owner = s
    BBB.ClientAfter(throttle, function()
        if not mail.armed or session ~= owner then return end
        if not mail.open then
            mail.armed = false
            return
        end
        mail.readAt = clockSeconds()
        readMailInto(owner, false)
    end)
end

handlers.MAIL_SHOW = function()
    mail.open, mail.vouched, mail.armed = true, false, false
    -- A new visit's first update reads at once, whatever the last visit's did.
    mail.readAt = nil
end

handlers.MAIL_INBOX_UPDATE = function()
    -- Also fired for mail arriving far from any mailbox, where the inbox answers
    -- nothing: only an update inside a visit is a reading.
    if not mail.open then return end
    mail.vouched = true
    if not ownReadsNeeded() then return end
    readMailThrottled()
end

-- A take (MAIL_SUCCESS) or a mail returned or deleted (CLOSE_INBOX_ITEM) changed the
-- inbox under the open mailbox; each also rebuilds the list and fires the update,
-- and these only make sure a late echo still lands inside the visit.
local function mailChanged()
    if not (mail.open and mail.vouched) or not ownReadsNeeded() then return end
    readMailThrottled()
end
handlers.MAIL_SUCCESS = mailChanged
handlers.CLOSE_INBOX_ITEM = mailChanged

handlers.MAIL_CLOSED = function()
    if mail.armed and mail.open and ownReadsNeeded() then
        local s = claimSession()
        if s ~= nil then readMailInto(s, true) end
    end
    mail.open, mail.vouched, mail.armed = false, false, false
end

--- The event entry point, published so the suites can drive it the way the client
--- does; the frame below is its only caller in game.
function BBB:DashboardOnEvent(event, ...)
    local handler = handlers[event]
    if handler == nil then return false end
    local ok = pcall(handler, ...)
    return ok
end

--- What this file has read of the character playing, for the suites: a copy of each
--- part's row count and stamp.
function BBB:DashboardSessionState()
    local s = session
    local out = { key = s.key, generation = itemsGeneration, bankOpen = bankOpen,
        mailOpen = mail.open }
    for _, part in ipairs(PART_ORDER) do
        local reading = s[part]
        if reading ~= nil then
            out[part] = { at = reading.at, rows = reading.rows and #reading.rows or nil,
                copper = reading.copper, partial = reading.partial }
        end
    end
    return out
end

-- Codecs published for the suites' round-trip cases only.
BBB._dashboardCodec = {
    enc = enc, dec = dec, parseRollup = parseRollup, parseItems = parseItems,
    packRollup = packRollupFields, packItems = packItems,
    hours = ROLLUP_HOURS, days = ROLLUP_DAYS,
}

do
    local create = _G.CreateFrame
    if type(create) == "function" then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and type(frame.RegisterEvent) == "function" then
            for _, event in ipairs(EVENTS) do pcall(frame.RegisterEvent, frame, event) end
            if type(frame.SetScript) == "function" then
                pcall(frame.SetScript, frame, "OnEvent", function(_, event, ...)
                    BBB:DashboardOnEvent(event, ...)
                end)
            end
            BBB._dashboardEventFrame = frame
        end
    end
end
