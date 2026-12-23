-- Dashboard.lua — the dashboard's model: the one read both UI/ViewDashboard.lua and the
-- `/bbb dashboard` chat read-out render, so they never disagree. Gold and profit across
-- the account (never summed across economies: game version plus region token), the worth
-- of items held in bags, bank, own listings and mail (each character priced only at its
-- own house) and, on Retail and WoW Forever, its record by hour and day, and what waits in
-- each section. Local only; nothing crosses the wire.
-- It owns two re-creatable caches in `db.global.dashboard` (`rollup` and `items`, one
-- packed string per character, so the account file pays one constant each): other
-- characters' gold and ledger live in per-character files WoW loads for them alone. Which of
-- them stand on this character's side, and which the player forgot, is OwnCharacters.lua's.
-- Prices only at the quote tier (`BBB:ValueItemCounts`, `BBB:HeldCopyValue`), for held items.

local _, BBB = ...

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
-- Every number in a packed string is base-36 (2^53 copper in eleven characters), decoded
-- by hand: `tonumber(s, 36)` uses a 32-bit strtoul on the Windows client and clamps a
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
    local ok, a, b, c, d, e, f = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c, d, e, f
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

-- The economy a character key belongs to: its region token, which carries the ruleset
-- prefix ("HC-", "SoD-") as well as US or EU. Era, SoD and Hardcore share one game
-- version, so the token is what keeps their gold apart.
local function economyOf(key)
    if type(key) ~= "string" then return nil end
    return key:match("^([^/]+)/[^/]+/")
end

-- Whether another character's record belongs to the running economy: gold never moves
-- between game versions or region tokens.
local function inEconomy(key, version, mine, economy)
    return mine ~= nil and version == mine and economy ~= nil and economyOf(key) == economy
end

-- When a stored character was last seen: the newest of its summary's, its snapshot's and its
-- roster row's stamps.
local function lastSeen(summaryAt, snapshotAt, entry)
    local at, snapshot = stampOf(summaryAt), stampOf(snapshotAt)
    local row = type(entry) == "table" and stampOf(entry.capturedAt) or nil
    if snapshot ~= nil and (at == nil or snapshot > at) then at = snapshot end
    if row ~= nil and (at == nil or row > at) then at = row end
    return at
end

-- WHAT A CHARACTER KNEW OF ITSELF as it left the world (OwnCharacters.lua, so on Retail and
-- WoW Forever), a roll-up's last field: `F:<class>,<level>,<A or H>,<1 or 0>,<skills>`. The
-- fourth part is whether it knows Disenchant; the skills are `<line>.<rank>.<most>` joined by
-- "/", and "-" for no profession at all. A part nobody could read is empty, so unknown never
-- reads as none.
local facts = { SKILLS = 16, LINE = 99999, RANK = 9999, LEVEL = 999, CLASS_BYTES = 20,
    LETTER = { Alliance = "A", Horde = "H" }, FACTION = { A = "Alliance", H = "Horde" } }

function facts.whole(value, most)
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n > most or n ~= math.floor(n) then return nil end
    return n
end

function facts.class(value)
    if type(value) == "string" and #value <= facts.CLASS_BYTES and value:find("^%u+$") then
        return value
    end
    return nil
end

function facts.pack(f)
    if type(f) ~= "table" then return "" end
    local skills = ""
    if type(f.skills) == "table" then
        local lines = {}
        for line, held in pairs(f.skills) do
            local id = facts.whole(line, facts.LINE)
            local rank = type(held) == "table" and facts.whole(held.rank, facts.RANK) or nil
            local most = type(held) == "table" and facts.whole(held.max, facts.RANK) or nil
            if id and rank and most then lines[#lines + 1] = { id, rank, most } end
        end
        table.sort(lines, function(a, b) return a[1] < b[1] end)
        for i, line in ipairs(lines) do lines[i] = ("%d.%d.%d"):format(line[1], line[2], line[3]) end
        for i = #lines, facts.SKILLS + 1, -1 do lines[i] = nil end
        skills = next(f.skills) == nil and "-" or table.concat(lines, "/")
    end
    local level = facts.whole(f.level, facts.LEVEL)
    return ("|F:%s,%s,%s,%s,%s"):format(facts.class(f.class) or "", level and ("%d"):format(level) or "",
        facts.LETTER[f.faction or ""] or "",
        f.disenchant == true and "1" or f.disenchant == false and "0" or "", skills)
end

function facts.parse(text)
    if type(text) ~= "string" then return nil end
    local class, level, side, knows, skills = text:match("^F:([^,]*),([^,]*),([^,]*),([^,]*),([^,]*)$")
    if class == nil then return nil end
    local out = { class = facts.class(class), level = facts.whole(level, facts.LEVEL),
        faction = facts.FACTION[side] }
    if knows ~= "" then out.disenchant = knows == "1" end
    if skills ~= "" then
        out.skills = {}
        for line, rank, most in skills:gmatch("(%d+)%.(%d+)%.(%d+)") do
            out.skills[tonumber(line)] = { rank = tonumber(rank), max = tonumber(most) }
        end
        if skills ~= "-" and next(out.skills) == nil then out.skills = nil end
    end
    return out
end

-- The faction a stored character's records name: what it wrote of itself, the house its
-- snapshot was read beside (`<region>/<realm>-<Faction>`), then its roster row. nil where
-- none of them does.
function facts.factionOf(own, market, entry)
    if type(own) == "table" and own.faction ~= nil then return own.faction end
    local house = type(market) == "string" and market:match("%-(%a+)$") or nil
    if house ~= nil and facts.LETTER[house] ~= nil then return house end
    local row = type(entry) == "table" and entry.faction or nil
    return type(row) == "string" and row ~= "" and row or nil
end

-- ── The player's own view settings ──────────────────────────────────────────

local RANGE_IDS = { ["1d"] = true, ["3d"] = true, ["7d"] = true, ["30d"] = true }
local DEFAULT_RANGE = "7d"
-- What the chart plots: the gold, or the item value (Retail and WoW Forever).
local CHART_IDS = { gold = true, value = true }
-- The two windows the graph offered before the ranges, as a stored choice may still
-- name them, and the range each now opens on.
local RETIRED_SCALE_RANGE = { hour = "1d", day = "30d" }

local function profileSection()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "dashboard")
    if ok and type(section) == "table" then return section end
    return nil
end

--- The stored range, scope and chart, READ ONLY: an open never writes. A retired scale
--- choice maps to its range; anything unreadable is the week of gold, across the account.
function BBB:DashboardStoredView()
    local section = profileSection()
    local range, scope, chart = DEFAULT_RANGE, "all", "gold"
    if section ~= nil then
        if type(section.range) == "string" and RANGE_IDS[section.range] then
            range = section.range
        elseif type(section.scale) == "string" and RETIRED_SCALE_RANGE[section.scale] then
            range = RETIRED_SCALE_RANGE[section.scale]
        end
        if type(section.scope) == "string" and section.scope ~= "" then
            scope = section.scope
        end
        if type(section.chart) == "string" and CHART_IDS[section.chart] then chart = section.chart end
    end
    return { range = range, scope = scope, chart = chart }
end

--- A PLAYER choice of range, scope or chart, which is the one thing that creates the
--- section: the rule `db.profile.ui` follows, so an open never rewrites a stored
--- choice. The retired scale key goes with the first range choice.
function BBB:StoreDashboardView(field, value)
    if field == "range" then
        if type(value) ~= "string" or not RANGE_IDS[value] then return false end
    elseif field == "scope" then
        if type(value) ~= "string" or value == "" or #value > 160 then return false end
    elseif field == "chart" then
        if type(value) ~= "string" or not CHART_IDS[value] then return false end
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
-- Keyed to the character playing, so a relog without a /reload never carries one
-- character's bank into the next; seeded from its stored snapshot at first use.
local session = { key = nil }

local parseItems -- defined with the item snapshot below

-- WHAT ANOTHER FILE KEEPS IN A CHARACTER'S SNAPSHOT, each a text of that file's own under its own
-- letter, which a reader that does not know it skips: the letters on their way to the character
-- (MailOnWay.lua) and when its mail runs out (MailNotices.lua). `ORDER` as they are written.
local notes = { LETTER = { onWay = "L", mailEnds = "X" }, ORDER = { "onWay", "mailEnds" } }

function notes.read(packed, name)
    if type(packed) ~= "string" then return nil end
    return packed:match("|" .. notes.LETTER[name] .. ":([^|]+)")
end

-- `packed` with `text` as that note, nil for none.
function notes.put(packed, name, text)
    local kept = packed:gsub("|" .. notes.LETTER[name] .. ":[^|]*", "")
    return text ~= nil and kept .. "|" .. notes.LETTER[name] .. ":" .. text or kept
end

local function claimSession()
    local key = currentKey()
    if key == nil then return nil end
    if session.key == key then return session end
    session = { key = key, seeded = false, notes = {} }
    local map = storeMap("items", false)
    local packed = map and map[key]
    for _, name in ipairs(notes.ORDER) do session.notes[name] = notes.read(packed, name) end
    local stored = type(packed) == "string" and parseItems(packed) or nil
    if stored ~= nil then
        session.bank = stored.parts.bank
        session.auctions = stored.parts.auctions
        session.mail = stored.parts.mail
        session.mailGold = stored.parts.mailGold
        session.sales = stored.sales
        session.disenchant = stored.disenchant
    end
    session.seeded = true
    return session
end

-- Whether a character knows Disenchant, by its own answer. The character playing: the
-- spellbook's live answer, as the bag and bank lines read it; a "known" or "unlearned" one is
-- also kept on the session, which its snapshot records (writeItems). Another character: its
-- snapshot's.
local function disenchants(c)
    if not c.current then return c.items ~= nil and c.items.disenchant == "known" end
    local state = answer("DisenchantKnownState")
    if state == "known" or state == "unlearned" then
        local s = claimSession()
        if s ~= nil then s.disenchant = state end
    end
    return state == "known"
end

-- ── Reading the four places an item can be ──────────────────────────────────

-- Keep only the numeric item string. A display name or a snapshot delimiter must not travel.
local function copyLink(id, link)
    if type(link) ~= "string" or #link > 1024 then return nil end
    local item = link:match("item:([^|]+)")
    if item and #item <= 256 and item:match("^[%d:%-]+$") and tonumber(item:match("^%d+")) == id then
        return "item:" .. item
    end
end

-- Inventory feeds this same counter while it owns the bank walk. Only the local
-- snapshot keeps copy details, never the roster's four-cell upload rows.
local function countSlot(byId, order, rawId, rawCount, isBound, noValue, rawLink)
    local id = itemIdOf(BBB.PlainValue(rawId))
    local count = countOf(BBB.PlainValue(rawCount), 10000)
    if not id or not count then return end
    if (not rawequal(isBound, nil) and BBB.PlainValue(isBound) == nil)
        or (not rawequal(noValue, nil) and BBB.PlainValue(noValue) == nil) then return end
    local bound = isBound == true
    local keep = bound and type(BBB.HeldCopyRule) == "function" and BBB:HeldCopyRule()
    local link = keep and copyLink(id, rawLink) or nil
    local unsold = keep and noValue == true or nil
    local key = id * 2 + (bound and 1 or 0)
    if link or unsold then key = key .. (unsold and "!" or ":") .. (link or "") end
    local row = byId[key]
    if row == nil then
        if #order >= MAX_PART_ROWS then return end
        row = { id, 0, bound, link, unsold }
        byId[key] = row
        order[#order + 1] = row
    end
    row[2] = math.min(row[2] + count, MAX_COUNT)
end

function BBB:DashboardBankCounter()
    if type(self.HeldCopyRule) ~= "function" or not self:HeldCopyRule() then return nil end
    local rows, byId = {}, {}
    return rows, function(...) countSlot(byId, rows, ...) end
end

function BBB:DashboardStoreBank(rows, at)
    local s = claimSession()
    if not s then return false end
    local previous = s.bank and s.bank.rows
    s.bank = { rows = rows, at = at }
    if not previous or #previous ~= #rows then return true end
    for i, row in ipairs(rows) do
        for j = 1, 5 do
            if previous[i][j] ~= row[j] then return true end
        end
    end
    return false
end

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
            local ok, rawId, rawCount, isBound, noValue, rawLink = pcall(containers.slotItem, bag, slot)
            if ok then countSlot(byId, order, rawId, rawCount, isBound, noValue, rawLink) end
        end
    end
    if seen == 0 then return nil end
    return order
end

-- The carried containers, through the same container map the bag line and Inventory.lua
-- read, resolved and contained as readBank's list is.
local function readBags()
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.carriedBags) ~= "function" then
        return nil
    end
    local ok, list = pcall(containers.carriedBags)
    if not ok or type(list) ~= "table" then return nil end
    local rows = walkContainers(list)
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
            -- A secret answer reads as shut, so an empty reading is refused, not kept.
            if ok then return BBB.PlainValue(shown) and true or false end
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
-- assembling it or leaving a row out of its count, a legacy row whose item the client
-- has not resolved (`hasAllInfo` false: "we could read 40 of them" and not "you have
-- 40"), or a batch short of the server's total. The modern list comes through the reader
-- every modern owned-list reader shares (OwnedAuctions.lua ReadModernOwnedList).
-- On Retail and WoW Forever a row also keeps when it ends, the version its item key names, its
-- auction number and its flags: "b" a bid on it, "n" read at a neutral house.
local ownRow = { FIELDS = 8 }

function ownRow.cells(row, a, at, neutral)
    if type(BBB.OwnedAuctionEndsAt) == "function" then
        local ok, endsAt = pcall(BBB.OwnedAuctionEndsAt, a, at)
        row[5] = ok and endsAt or nil
    end
    local suffix = countOf(BBB.PlainValue(a.itemKey.itemSuffix), MAX_ITEM_ID)
    row[6], row[7] = suffix or 0, countOf(BBB.PlainValue(a.auctionID), SAFE - 1)
    row[8] = ((copperOf(BBB.PlainValue(a.bidAmount)) or 0) > 0 and "b" or "") .. (neutral and "n" or "")
end

-- Whether a listing's row is over at `now`, by its own end where the read kept one, else by its
-- band and when the list was read (Locations.lua OwnedAuctionEnded).
function ownRow.over(row, readAt, now)
    if row[5] ~= nil then return now ~= nil and row[5] <= now end
    if type(BBB.OwnedAuctionEnded) ~= "function" then return false end
    local ok, over = pcall(BBB.OwnedAuctionEnded, row[4], readAt, now)
    return ok and over == true
end

-- Of the character playing's `rows`, the ones that left since they were read, by what the addon
-- heard (SaleNotices.lua SaleNoticesStanding): `{ [row] = "sold", "ended" or "cancelled" }`.
function ownRow.gone(rows)
    if BBB.FIRST_OPEN ~= true then return {} end
    local asked, back, out = {}, {}, {}
    for i, row in ipairs(rows) do
        asked[i] = { auctionId = row[7], endsAt = row[5] }
        back[asked[i]] = row
    end
    for asking, what in pairs(answer("SaleNoticesStanding", asked) or {}) do
        if what ~= "some" then out[back[asking]] = what end
    end
    return out
end

local function readOwnedModern()
    if type(BBB.ReadModernOwnedList) ~= "function" then return nil end
    local ready = ownedResultsReady()
    local ok, list, held, complete = pcall(BBB.ReadModernOwnedList, MAX_OWNED_ROWS)
    if not ok or type(list) ~= "table" then return nil end
    local rows, at = {}, serverNow()
    local neutral = BBB.FIRST_OPEN == true and answer("IsNeutralAuctionHouse") == true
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
                local row = { id, qty, total, band or 0 }
                if BBB.FIRST_OPEN == true then ownRow.cells(row, a, at, neutral) end
                rows[#rows + 1] = row
            end
        end
    end
    local partial = (not ready) or complete ~= true or (tonumber(held) or 0) > MAX_OWNED_ROWS
        or #list > MAX_OWNED_ROWS
    return { at = at, rows = rows, partial = partial or nil }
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
    num = ok and tonumber(BBB.PlainValue(num)) or nil
    if num == nil or num ~= num or num < 0 then return nil end
    num = math.floor(num)
    -- A total handed back as a secret is no total, as Mail.lua's sweep reads it.
    local truncated = (tonumber(BBB.PlainValue(total)) or num) > num or num > MAX_MAILS
    num = math.min(num, MAX_MAILS)
    local slots = tonumber(_G.ATTACHMENTS_MAX_RECEIVE) or MAX_ATTACHMENT_SLOTS
    if slots ~= slots or slots < 1 then slots = MAX_ATTACHMENT_SLOTS end
    slots = math.min(math.floor(slots), MAX_ATTACHMENT_SLOTS)
    local byId, rows, money = {}, {}, 0
    for i = 1, num do
        local fine, _, _, sender, subject, rawMoney, cod, daysLeft, itemCount =
            BBB.ClientCallAll(_G.GetInboxHeaderInfo, i)
        if not fine then
            truncated = true
        elseif (tonumber(cod) or 0) <= 0 then
            money = money + (copperOf(rawMoney) or 0)
            -- A header that answered with no count is a mail with nothing attached, as
            -- Mail.lua's observeAttachments reads it: no slot is probed.
            local spoke = sender ~= nil or subject ~= nil or rawMoney ~= nil or cod ~= nil
                or daysLeft ~= nil
            local want = tonumber(BBB.PlainValue(itemCount))
            if want == nil then want = (itemCount == nil and spoke) and 0 or slots end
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
        local cell = enc(row[1]) .. "," .. enc(row[2]) .. "," .. enc(row[3]) .. "," .. enc(row[4] or 0)
        -- A reader that predates these takes the first four and leaves them.
        if row[7] == nil then return cell end
        return cell .. "," .. enc(row[5]) .. "," .. enc(row[6]) .. "," .. enc(row[7]) .. ","
            .. (row[8] or "")
    elseif part == "mail" then
        return enc(row[1]) .. "," .. enc(row[2])
    end
    local cell = enc(row[1]) .. "," .. enc(row[2]) .. (row[3] and ",1" or "")
    if row[3] and (row[4] or row[5]) then
        return cell .. "," .. (copyLink(row[1], row[4]) or "") .. (row[5] and ",1" or "")
    end
    return cell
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
-- SaleNotices.lua's own record and the sale gold on its way, packed by that file, last and
-- only where it fits: "S:<payload>".
local SALES_LETTER = "S"
-- Whether the character knows Disenchant, where a bound copy counts at vendor or disenchant
-- value: "E:1" known, "E:0" unlearned, absent where unknown.
local DISENCHANT_LETTER = "E"

local function packItems(parts, at)
    local cap = itemChars()
    local out = { ITEMS_VERSION, enc(at or 0) }
    local used = #out[1] + #out[2] + 1
    if type(parts.market) == "string" and parts.market ~= "" and #parts.market <= 160 then
        local field = MARKET_LETTER .. ":" .. (parts.market:gsub("[|;]", ""))
        out[#out + 1] = field
        used = used + #field + 1
    end
    local knows = parts.disenchant == "known" and "1" or parts.disenchant == "unlearned" and "0"
    if knows then
        local field = DISENCHANT_LETTER .. ":" .. knows
        out[#out + 1] = field
        used = used + #field + 1
    end
    for _, name in ipairs(notes.ORDER) do
        local text = parts.notes and parts.notes[name]
        if text ~= nil and used + #text + 3 <= cap then
            out[#out + 1] = notes.LETTER[name] .. ":" .. text
            used = used + #text + 3
        end
    end
    for _, part in ipairs(PART_ORDER) do
        local packed = packPart(part, parts[part], cap - used - 1)
        if packed ~= nil and used + #packed + 1 <= cap then
            out[#out + 1] = packed
            used = used + #packed + 1
        end
    end
    if type(parts.sales) == "string" and parts.sales ~= "" and not parts.sales:find("|", 1, true) then
        local field = SALES_LETTER .. ":" .. parts.sales
        if used + #field + 1 <= cap then out[#out + 1] = field end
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
                    rows[#rows + 1] = { id, count, copperOf(dec(f[3])) or 0, dec(f[4]) or 0,
                        dec(f[5]), dec(f[6]), dec(f[7]), f[8] }
                elseif part == "mail" then
                    rows[#rows + 1] = { id, count }
                else
                    local bound = f[3] == "1"
                    rows[#rows + 1] = { id, count, bound, bound and copyLink(id, f[4]) or nil,
                        bound and f[5] == "1" or nil }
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
        elseif head == SALES_LETTER then
            if payload ~= "" then out.sales = payload end
        elseif head == DISENCHANT_LETTER then
            if payload == "1" then
                out.disenchant = "known"
            elseif payload == "0" then
                out.disenchant = "unlearned"
            end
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

-- The item value sampler's state: a sample armed by an item reading that moved, and prices
-- that moved since the last one (its arm and its sample are set with the events below).
-- `unread` the ids whose vendor figure the last model met uncached, `told` those an item-data
-- arrival repainted for this session, `listen` set by the event frame below.
local valueWatch = { armed = false, items = false, repriced = false, unread = {}, told = {} }

local function notifyItems()
    itemsGeneration = itemsGeneration + 1
    if valueWatch.arm ~= nil then valueWatch.arm() end
    if type(BBB.NotifyDashboardItems) == "function" then
        pcall(BBB.NotifyDashboardItems, BBB)
    end
end

-- When the mailbox of a character was last read, by this file or by the consented collector.
local function mailReadAt(c)
    local own = c.current and claimSession() or (c.items and c.items.parts) or {}
    local entry = type(c.roster) == "table" and c.roster or {}
    local at = nil
    for _, reading in ipairs({ own.mail or {}, own.mailGold or {}, { at = entry.mailGoldAt },
        type(entry.mail) == "table" and entry.mail or {} }) do
        local stamp = stampOf(reading.at)
        if stamp ~= nil and (at == nil or stamp > at) then at = stamp end
    end
    return at
end

-- The mailbox was read: the letters it answers for are on their way no longer.
local function settleLetters(s)
    if s.notes.onWay == nil then return end
    local roster = rosterTable()
    s.notes.onWay = answer("MailOnWaySettled", s.notes.onWay,
        mailReadAt({ key = s.key, current = true, roster = roster and roster[s.key] }), serverNow())
end

--- What another file keeps with the character stored under `key` (`notes`), or nil.
function BBB:DashboardNote(key, name)
    if notes.LETTER[name] == nil then return nil end
    if key == currentKey() then
        local s = claimSession()
        return s and s.notes[name] or nil
    end
    local map = storeMap("items", false)
    return notes.read(map and map[key], name)
end

--- Keep `text` there, nil for none. Nothing else on record of the character moves, when it was last
--- seen included; of the one playing it is written with the rest as the world is left. Answers
--- whether it changed.
function BBB:DashboardKeepNote(key, name, text)
    if notes.LETTER[name] == nil or type(key) ~= "string" then return false end
    if type(text) ~= "string" or text == "" or text:find("|", 1, true) then text = nil end
    if key == currentKey() then
        local s = claimSession()
        if s.notes[name] == text then return false end
        s.notes[name] = text
    else
        local map = storeMap("items", text ~= nil)
        local packed = map and map[key]
        if packed == nil and text ~= nil and map ~= nil then packed = ITEMS_VERSION .. "|0" end
        if type(packed) ~= "string" or notes.read(packed, name) == text
            or packed:match("^([^|]*)|") ~= ITEMS_VERSION then
            return false
        end
        local kept = notes.put(packed, name, text)
        if #kept > itemChars() then return false end
        map[key] = kept
        pruneMap(map, itemCharacters(), currentKey(), itemsStamp)
    end
    if name == "onWay" then notifyItems() end
    return true
end

--- When the mailbox of the character stored under `key` was last read, or nil.
function BBB:DashboardMailReadAt(key)
    if type(key) ~= "string" then return nil end
    local items, roster = storeMap("items", false), rosterTable()
    local current = key == currentKey()
    return mailReadAt({ key = key, current = current, roster = roster and roster[key],
        items = not current and items and parseItems(items[key]) or nil })
end

-- Write this character's snapshot to the account file.
local function writeItems()
    local s = claimSession()
    if s == nil then return false end
    local bags = readBags()
    if bags ~= nil then s.bags = bags end
    settleLetters(s)
    local parts = { bags = s.bags, bank = s.bank, auctions = s.auctions, mail = s.mail,
        mailGold = s.mailGold, notes = s.notes }
    local sales = answer("SaleNoticesPacked")
    if type(sales) == "string" then
        parts.sales = sales
        s.sales = sales
    end
    local any = parts.sales ~= nil or next(s.notes) ~= nil
    for _, part in ipairs(PART_ORDER) do
        if parts[part] ~= nil then any = true end
    end
    if not any then
        -- What an earlier session read stays, but no note this one let go of.
        local map = storeMap("items", false)
        local packed = map and map[s.key]
        if type(packed) ~= "string" or packed:match("^([^|]*)|") ~= ITEMS_VERSION then return false end
        for _, name in ipairs(notes.ORDER) do packed = notes.put(packed, name, nil) end
        map[s.key] = packed
        return true
    end
    -- Which auction house these items are priced at, so another character's page
    -- values them only against that house's prices (itemsBlock).
    parts.market = marketKey()
    -- An unreadable spellbook at logout keeps the session's last answer.
    if answer("HeldCopyRule") == true then
        disenchants({ current = true })
        parts.disenchant = s.disenchant
    end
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
    mail_sent_observed = "m", craft_observed = "k", sale_invoice_recovered = "r",
}
local CODE_KIND = {}
for kind, code in pairs(KIND_CODE) do CODE_KIND[code] = kind end
CODE_KIND.b = "sale_invoice_observed"
CODE_KIND.R = "sale_invoice_recovered"

local function rowCode(row)
    if row.kind == "sale_invoice_observed" and row.buyer then return "b" end
    if row.kind == "sale_invoice_recovered" and row.buyer then return "R" end
    return KIND_CODE[row.kind]
end

local function ledgerRows(filter)
    local summary = answer("LedgerSummary", filter)
    if type(summary) ~= "table" or type(summary.rows) ~= "table" then return nil end
    return summary
end

-- Why this character's ledger records nothing here, or nil where it does: the store is
-- scoped to the app's collection generation (or its standalone store) and closed by
-- `BBB.LEDGER_ENABLED`, and a zero must not read as "nothing was sold". "unreadable" (no
-- reader), "off" (the switch) or "unrecorded" (no generation and not standalone).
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

-- This character's gold series on one scale, as absolute index -> value, and index ->
-- true where the reading is the purse alone (GoldSeries' mail-unknown flag) and false
-- where it counts the whole mailbox.
local function ownSeries(key, scale)
    local series = answer("GoldSeries", key, scale)
    if type(series) ~= "table" or type(series.values) ~= "table" then return nil end
    local first = tonumber(series.firstBucket)
    if first == nil then return nil end
    local gap = gapValue()
    local bit = tonumber(BBB.GOLD_FLAG_MAIL_UNKNOWN) or 1
    local flags = type(series.flags) == "table" and series.flags or {}
    local cells, alone = {}, {}
    for i = 1, #series.values do
        local v = tonumber(series.values[i])
        if v ~= nil and v ~= gap and v >= 0 then
            cells[first + i - 1] = v
            local flag = tonumber(flags[i]) or 0
            alone[first + i - 1] = math.floor(flag / bit) % 2 == 1
        end
    end
    return cells, alone
end

-- This character's item value series on one scale, as absolute index -> value.
local function ownValueCells(key, scale)
    local series = answer("ItemValueSeries", key, scale)
    if type(series) ~= "table" or type(series.values) ~= "table" then return {} end
    local first = tonumber(series.firstBucket)
    if first == nil then return {} end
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

--- SaleNotices.lua's packed record as this character's snapshot last held it, or nil.
function BBB:DashboardStoredSales()
    local s = claimSession()
    return s and s.sales or nil
end

--- The live mailbox gold this file read, for Gold.lua's local sampler.
function BBB:DashboardMailGold()
    local key = currentKey()
    if key == nil then return nil, nil end
    return knownMailGold(key)
end

-- The mailbox gold a balance may count: only a whole read. Gold plus part of the mail
-- is a wrong balance, which the gold history never files (GoldSeries.lua).
local function countedMail(key)
    local copper, partial = knownMailGold(key)
    if partial then return nil end
    return copper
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
                .. ((c.f or 0) ~= 0 and enc(c.f) or "") .. (c.v ~= nil
                    and ("," .. (c.m and "1" or "") .. "," .. enc(c.v)) or (c.m and ",1" or ""))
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

-- The live balance of the character playing and when it was read, through Gold.lua's
-- own vouched read; `teardown` as Gold.lua's LocalGoldNow.
local function liveGold(teardown)
    local copper, at = answer("LocalGoldNow", teardown)
    return copperOf(copper), stampOf(at)
end

local function textField(value)
    if type(value) ~= "string" then return "" end
    return (value:gsub("[|;]", ""))
end

-- One roll-up as its packed string: `r.hours` / `r.days` map a bucket index to
-- `{ g, s, b, f, m, v }` (close gold, sold, bought, fees, `m` where that gold is the
-- purse alone, and the closing item value, a sixth field a 0.85 reader skips) ending at
-- `r.lastHour` / `r.lastDay`; `r.alone` says the same of `r.gold`, and its presence
-- that every cell's `m` was stated; `r.rows` are ledger rows newest first. The closing
-- `v` says the balance is a vouched read (`teardownZero`), and `r.facts` follow it (facts.pack).
-- nil when the buckets alone overfill the cap.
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
        .. "|" .. (r.alone == true and "u" or r.alone == false and "w" or "") .. "|v"
        .. facts.pack(r.facts)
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
            -- A row with no id (a sale from its mailbox invoice) carries its name as a
            -- trailing sixth field; everything after the fifth comma is the name.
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
local function packRollup(key, now, teardown)
    local hourLast = math.floor(now / HOUR)
    local hourFirst = hourLast - ROLLUP_HOURS + 1
    local dayLast = localDay(now)
    local dayFirst = dayLast - ROLLUP_DAYS + 1
    local hours, days = {}, {}
    local hourly, hourAlone = ownSeries(key, "hour")
    hourly, hourAlone = hourly or {}, hourAlone or {}
    for index, value in pairs(hourly) do
        if index >= hourFirst and index <= hourLast then
            local c = cellAt(hours, index)
            c.g, c.m = value, hourAlone[index] or nil
        end
    end
    local daily, dayAlone = ownSeries(key, "day")
    daily, dayAlone = daily or {}, dayAlone or {}
    for index, value in pairs(daily) do
        if index >= dayFirst and index <= dayLast then
            local c = cellAt(days, index)
            c.g, c.m = value, dayAlone[index] or nil
        end
    end
    for _, scale in ipairs({ { "hour", hours, hourFirst, hourLast }, { "day", days, dayFirst, dayLast } }) do
        for index, value in pairs(ownValueCells(key, scale[1])) do
            if index >= scale[3] and index <= scale[4] then cellAt(scale[2], index).v = value end
        end
    end
    local mail = countedMail(key)
    local gold, goldAt = liveGold(teardown)
    goldAt = goldAt or now
    local alone = nil
    if gold == nil then
        -- The newest recorded balance, where the live read cannot vouch for one.
        local newest = nil
        for index in pairs(hourly) do
            if newest == nil or index > newest then newest = index end
        end
        if newest ~= nil then
            gold, goldAt, mail, alone = hourly[newest], newest * HOUR, nil, hourAlone[newest]
        end
    else
        alone = mail == nil
        if next(hourly) ~= nil or next(daily) ~= nil then
            local hour, day = cellAt(hours, hourLast), cellAt(days, dayLast)
            hour.g, hour.m = gold + (mail or 0), alone or nil
            day.g, day.m = hour.g, hour.m
        end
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
        gv = gameVersion(), at = now, gold = gold, mail = mail, goldAt = goldAt, alone = alone,
        lastHour = hourLast, lastDay = dayLast, hours = hours, days = days, rows = rows,
        name = name, realm = realm, ledger = notRecording, facts = answer("OwnCharacterFacts"),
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
                f = dec(f[4]) or 0, m = f[5] == "1" or nil, v = copperOf(dec(f[6])) }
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
        vouched = f[17] == "v",
        facts = facts.parse(f[18]),
    }
    -- Absent on a summary packed before the field existed: its cells state no basis.
    if f[16] == "u" then out.alone = true elseif f[16] == "w" then out.alone = false end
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
                    at = at, kind = kind, buyer = (r[2] == "b" or r[2] == "R") or nil,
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
--- `teardown` when the world is being left. Answers true when the roll-up was written.
function BBB:DashboardRefreshRollup(teardown)
    local key = currentKey()
    local now = serverNow()
    if key == nil or now == nil then return false end
    local ok, packed = pcall(packRollup, key, now, teardown)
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

-- Parsed summaries, kept while their packed string is unchanged (re-parsing every
-- summary on each range press would dominate a repaint). Shared read-only.
local rollupCache, itemsCache = {}, {}

local function cachedParse(cache, key, packed, parse)
    local held = cache[key]
    if held ~= nil and held.packed == packed then return held.parsed end
    local parsed = parse(packed)
    cache[key] = { packed = packed, parsed = parsed }
    return parsed
end

-- Withdraw this character's roll-up and item snapshot under the NORMAL WoW Forever key
-- once the client positively reports Hardcore, as Collectors.lua RetractRulesetCharacter
-- withdraws its record: kept, they would count this character's gold and items in the
-- normal economy on every other character's page. For Core's ResetRulesetIdentity.
function BBB:RetractRulesetDashboard()
    if type(self.ForeverRulesetHardcore) ~= "function" or not self:ForeverRulesetHardcore() then
        return
    end
    local region = self:GetUploadRegionKey()
    local base = type(region) == "string" and region:match("^HC%-(%u%u)$") or nil
    if not base then return end
    local key = self:GetCharacterKey(base)
    if not key then return end
    self:DropDashboardCharacter(key)
    -- What else it wrote of itself in the account file under that key.
    answer("DropCooldowns", key)
    answer("ForgetGearRecord", key)
end

-- Defined with the gold below.
local characterGold

-- The newest bucket holding a balance other than `closing`, or nil.
local function newestOtherReading(cells, closing)
    local newest = nil
    for index, cell in pairs(cells) do
        if cell.g ~= nil and index ~= closing and (newest == nil or index > newest) then
            newest = index
        end
    end
    return newest
end

-- Whether an alt's summary closes on a 0 GetMoney answered as the world was torn down.
-- A summary not marked vouched took the live read as it was packed, into its balance and
-- its closing hour and day. Its roster row refutes that 0 where it holds a positive
-- balance read no earlier than every other reading the summary holds.
local function teardownZero(c)
    local parsed, entry = c.rollup, c.roster
    if parsed == nil or parsed.vouched or parsed.gold ~= 0 then return false end
    if parsed.at == nil or parsed.goldAt ~= parsed.at then return false end
    if type(entry) ~= "table" or (copperOf(entry.gold) or 0) <= 0 then return false end
    local rosterAt = stampOf(entry.goldAt) or stampOf(entry.capturedAt)
    if rosterAt == nil then return false end
    local hour = newestOtherReading(parsed.hours, parsed.lastHour)
    local day = newestOtherReading(parsed.days, parsed.lastDay)
    return (hour == nil or math.floor(rosterAt / HOUR) >= hour)
        and (day == nil or localDay(rosterAt) >= day)
end

-- Every character this computer knows in the running economy (`inEconomy`), less those the
-- player forgot (OwnCharacters.lua). A client that cannot name its own character reads no other.
-- `place` is what one character's side shares and another's does not, `placeText` its words: on
-- WoW Forever the ruleset and faction, never the inner realm name (`ruled`), else the realm.
local function collectCharacters()
    local mine = gameVersion()
    local me = currentKey()
    local myEconomy = economyOf(me)
    local byKey, list = {}, {}
    local function add(key, gv)
        if type(key) ~= "string" or key == "" then return nil end
        if key ~= me and not inEconomy(key, gv, mine, myEconomy) then return nil end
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
    -- One realm, one name: a realm only a key spells (squashed, as the client's normalized
    -- call answers it) takes the client's spelling where any record of that realm carries it,
    -- the character playing's first.
    local spelled = {}
    local function spell(realm)
        local same = BBB.PlausibleRealmName(realm)
        if same ~= nil and same ~= realm and spelled[same] == nil then spelled[same] = realm end
    end
    for _, c in ipairs(list) do
        spell(c.realm)
        if type(c.roster) == "table" then spell(c.roster.realm) end
    end
    for _, c in ipairs(list) do
        local same = BBB.PlausibleRealmName(c.realm)
        if same ~= nil and spelled[same] ~= nil then c.realm = spelled[same] end
    end
    local items = storeMap("items", false)
    for key, packed in pairs(items or {}) do
        -- An item snapshot carries no game version of its own, so it joins only a
        -- character another store already placed on this one.
        local c = byKey[key]
        if c ~= nil and key ~= me then c.items = cachedParse(itemsCache, key, packed, parseItems) end
    end
    local kept = {}
    for _, c in ipairs(list) do
        local at = lastSeen(c.rollup and c.rollup.at, c.items and c.items.at, c.roster)
        if c.current or answer("CharacterForgotten", c.key, at or 0) ~= true then
            kept[#kept + 1] = c
            local faction = c.current and answer("GetUploadFaction")
                or facts.factionOf(c.rollup and c.rollup.facts, c.items and c.items.market, c.roster)
            c.ruled, c.place, c.placeText = answer("CharacterSide", c.key, faction)
            c.side = c.place
            if not c.ruled and c.realm ~= nil then
                c.place, c.placeText = BBB.PlausibleRealmName(c.realm) or c.realm, c.realm
            end
        else
            byKey[c.key] = nil
        end
    end
    list = kept
    -- The character playing first, then the richest: a long roster's table and picker
    -- show the characters that carry the account before the ones that do not, ordered
    -- by the balance they show (the newer of the summary and the roster row).
    for _, c in ipairs(list) do
        c.teardownZero = teardownZero(c)
        local ok, gold = pcall(characterGold, c)
        c.shown = ok and gold or nil
        c.worth = type(c.shown) == "number" and c.shown or 0
    end
    table.sort(list, function(a, b)
        if a.current ~= b.current then return a.current end
        if a.worth ~= b.worth then return a.worth > b.worth end
        return tostring(a.name) < tostring(b.name)
    end)
    return list, byKey
end

--- The characters on this game version, the one playing first and then the richest:
--- `{ key, name, realm, current, gold, place, placeText }` each, for the scope picker, `gold`
--- the balance the Characters table shows (nil where none is known), the last two as
--- collectCharacters answers them.
function BBB:DashboardCharacters()
    local list = collectCharacters()
    local out = {}
    for i, c in ipairs(list) do
        out[i] = { key = c.key, name = c.name, realm = c.realm, current = c.current,
            gold = c.shown, place = c.place, placeText = c.placeText }
    end
    return out
end

-- ── The stored characters, read by their first and last fields ──────────────

-- A summary's first and last fields and a snapshot's first, kept while the string is unchanged:
-- one question can ask after every character, and reading each whole would cost a frame.
local heads = { rollup = {}, items = {}, FRONT = 256, BACK = 400 }

function heads.readRollup(packed)
    local version, gv, at = packed:match("^([^|]*)|([^|]*)|([^|]*)|")
    if version ~= ROLLUP_VERSION then return nil end
    return { gv = gv, at = dec(at), facts = facts.parse(packed:match("|(F:[^|]*)$", -heads.BACK)) }
end

function heads.readItems(packed)
    local front = packed:sub(1, heads.FRONT)
    local version, at = front:match("^([^|]*)|([^|]*)")
    if version ~= ITEMS_VERSION then return nil end
    return { at = dec(at), market = front:match("|" .. MARKET_LETTER .. ":([^|]*)"),
        knows = front:match("|" .. DISENCHANT_LETTER .. ":([01])") }
end

function heads.of(cache, key, packed, read)
    if type(packed) ~= "string" then return nil end
    return cachedParse(cache, key, packed, read)
end

--- Take one character's summary and item snapshot off the account file, and what was read of
--- them: the withdrawal above, and a character the player forgot (OwnCharacters.lua).
function BBB:DropDashboardCharacter(key)
    for _, name in ipairs({ "rollup", "items" }) do
        local map = storeMap(name, false)
        if map ~= nil then map[key] = nil end
    end
    for _, cache in ipairs({ rollupCache, itemsCache, heads.rollup, heads.items }) do cache[key] = nil end
end

--- What the account's stores say of one character of the running economy (`me`, the key of the
--- character playing), none of them read whole: `{ key, name, at, class, level, faction,
--- disenchant, skills }`, each nil where nothing on record says it, or nil for a character no
--- store places here.
function BBB:DashboardKnownCharacter(key, me)
    if type(key) ~= "string" then return nil end
    local mine, economy = gameVersion(), economyOf(me)
    local rollups, items, roster = storeMap("rollup", false), storeMap("items", false), rosterTable()
    local summary = heads.of(heads.rollup, key, rollups and rollups[key], heads.readRollup)
    if summary ~= nil and not inEconomy(key, summary.gv, mine, economy) then summary = nil end
    local entry = roster and roster[key]
    if type(entry) ~= "table" or not inEconomy(key, entry.gameVersion, mine, economy) then entry = nil end
    if summary == nil and entry == nil then return nil end
    local snapshot = heads.of(heads.items, key, items and items[key], heads.readItems) or {}
    local own = summary and summary.facts or {}
    local knows = own.disenchant
    if knows == nil and snapshot.knows ~= nil then knows = snapshot.knows == "1" end
    return { key = key, name = keyParts(key) or key,
        at = lastSeen(summary and summary.at, snapshot.at, entry),
        class = own.class or (entry and facts.class(entry.class)),
        level = own.level or (entry and facts.whole(entry.level, facts.LEVEL)),
        faction = facts.factionOf(own, snapshot.market, entry), disenchant = knows, skills = own.skills }
end

--- Every other character of the running economy, as DashboardKnownCharacter answers each.
function BBB:DashboardKnownCharacters(me)
    local out, seen = {}, {}
    for _, map in pairs({ storeMap("rollup", false) or false, rosterTable() or false }) do
        for key in pairs(map or {}) do
            if key ~= me and not seen[key] then
                seen[key] = true
                out[#out + 1] = self:DashboardKnownCharacter(key, me)
            end
        end
    end
    return out
end

-- ── Gold ────────────────────────────────────────────────────────────────────

-- One character's readings on one scale as absolute index -> balance, and index -> true
-- where that balance is the purse alone (false where it counts the whole mailbox); the
-- second is nil for a summary packed before it stated either.
local function characterCells(c, scale)
    if c.current then
        local own, alone = ownSeries(c.key, scale)
        return own or {}, alone
    end
    local out, alone = {}, nil
    local parsed = c.rollup
    if parsed ~= nil then
        if parsed.alone ~= nil then alone = {} end
        local source = scale == "hour" and parsed.hours or parsed.days
        -- A teardown's 0 was written into the closing hour and day too.
        local closing = c.teardownZero and parsed[scale == "hour" and "lastHour" or "lastDay"]
        for index, cell in pairs(source) do
            if cell.g ~= nil and index ~= closing then
                out[index] = cell.g
                if alone then alone[index] = cell.m == true end
            end
        end
    end
    return out, alone
end

-- A character's newest recorded balance, roughly when, and whether it is the purse
-- alone: the newest hour, else the newest day (dated at its start). nil where it has
-- recorded none.
local function newestReading(c)
    for _, scale in ipairs({ "hour", "day" }) do
        local cells, alone = characterCells(c, scale)
        local newest = nil
        for index in pairs(cells) do
            if newest == nil or index > newest then newest = index end
        end
        if newest ~= nil then
            return cells[newest], newest * (scale == "hour" and HOUR or DAY),
                alone and alone[newest]
        end
    end
    return nil, nil, nil
end

-- What one character holds now, and since when: the live read for the character
-- playing; otherwise the newer of its own summary and the consented roster row. The
-- fourth answer is whether that balance is the purse alone, nil where unstated.
characterGold = function(c)
    if c.current then
        local gold = liveGold()
        local mail = countedMail(c.key)
        if gold ~= nil then return gold, mail, serverNow(), mail == nil end
    end
    local gold, mail, at, alone = nil, nil, nil, nil
    if c.rollup ~= nil and c.rollup.gold ~= nil and not c.teardownZero then
        gold, mail, at = c.rollup.gold, c.rollup.mail, c.rollup.goldAt or c.rollup.at
        alone = c.rollup.alone
    end
    local entry = c.roster
    if type(entry) == "table" then
        local rosterGold = copperOf(entry.gold)
        local rosterAt = stampOf(entry.goldAt) or stampOf(entry.capturedAt)
        if rosterGold ~= nil and (gold == nil or (rosterAt or 0) > (at or 0)) then
            gold, at = rosterGold, rosterAt
            mail = entry.mailGoldTruncated ~= true and copperOf(entry.mailGold) or nil
            alone = mail == nil
        end
    end
    if gold == nil then
        -- No balance read or left behind (the character playing, on a client whose
        -- live read has not vouched yet; an alt whose summary carries readings and no
        -- closing balance): its own newest recorded one, which already counts the
        -- mailbox the recorder counted.
        gold, at, alone = newestReading(c)
        mail = nil
    end
    return gold, mail, at, alone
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

-- How long the account's gold chart carries a character's last balance, the website's
-- ECONOMY_GOLD_CARRY_DAYS: past it the character leaves that bucket's total.
BBB.GOLD_CARRY_DAYS = 14

-- When a reading was filed: an hour cell at its hour's start, a day cell as its local
-- day (its time inside the day is unknown), a balance at its own instant.
local function cellMark(scale, index)
    if scale == "day" then return { day = index } end
    return { at = index * HOUR }
end

local function markDay(mark)
    return mark.day or localDay(mark.at)
end

-- Whether reading `a` is newer than `b`; an instant beats a day cell of its own day.
local function newerMark(a, b)
    if b == nil then return true end
    if a.at ~= nil and b.at ~= nil then return a.at > b.at end
    local da, db = markDay(a), markDay(b)
    if da ~= db then return da > db end
    return a.at ~= nil
end

-- Whether a reading is past the carry horizon at absolute bucket `index`: in local days
-- where either side is a day (the 30-day range, a day cell standing before a range of
-- hours), else in seconds from the bucket's start, the website's measure.
local function pastHorizon(mark, index, range, days)
    if days == nil then return false end
    if range.scale == "day" then return index - markDay(mark) > days end
    if mark.day ~= nil then return localDay(index * HOUR) - mark.day > days end
    return index * HOUR - mark.at > days * DAY
end

-- One character's readings across the range: `lane[i]` its balance in bucket i, carried
-- forward from the newest reading before the window (nil before its first); `observed[i]`
-- where bucket i holds a reading of its own; `marks[i]` when the newest reading at or
-- before bucket i was filed; `alone[i]` whether that reading is the purse alone. `cellsOf`
-- reads the cells (characterCells, or the item value's).
local function readingLane(c, range, cellsOf)
    local cells, cellsAlone = cellsOf(c, range.scale)
    local seed, seedIndex, seedMark, seedAlone = nil, nil, nil, nil
    for index, value in pairs(cells) do
        if index < range.first and (seedIndex == nil or index > seedIndex) then
            seed, seedIndex = value, index
        end
    end
    if seedIndex ~= nil then
        seedMark, seedAlone = cellMark(range.scale, seedIndex), cellsAlone and cellsAlone[seedIndex]
    end
    if seed == nil and range.scale == "hour" then
        local days, daysAlone = cellsOf(c, "day")
        local firstDay = localDay(range.first * HOUR)
        for index, value in pairs(days) do
            if index < firstDay and (seedIndex == nil or index > seedIndex) then
                seed, seedIndex = value, index
            end
        end
        if seedIndex ~= nil then
            seedMark, seedAlone = cellMark("day", seedIndex), daysAlone and daysAlone[seedIndex]
        end
    end
    local lane, observed, marks, alone = {}, {}, {}, {}
    local running, mark, basis = seed, seedMark, seedAlone
    for i = 1, range.buckets do
        local index = range.first + i - 1
        local reading = cells[index]
        if reading ~= nil then
            running, mark = reading, cellMark(range.scale, index)
            basis = cellsAlone and cellsAlone[index]
            observed[i] = true
        end
        lane[i], marks[i], alone[i] = running, mark, basis
    end
    return lane, observed, marks, alone
end

-- The letters mailed to `c` by the player's other characters that a chart or a total may count
-- (MailOnWay.lua), read once a character. `NONE` stands for no letters, and for what no letter
-- adds: read it only.
local NONE = {}

local function lettersTo(c)
    if c.letters == nil then
        local kept = answer("DashboardNote", c.key, "onWay")
        c.letters = kept ~= nil and answer("MailOnWayLetters", kept, mailReadAt(c), serverNow()) or NONE
    end
    return c.letters
end

-- What was mailed to `c` as the range sees it, each letter at what `worth` says: `extra[i]` what was
-- on its way in bucket i, `sent[i]` the newest of those letters as a mark, what is on its way now, and
-- `brought[i]` what the letters held that a reading of the mailbox in bucket i answered for: that
-- reading holds them, and no money was made by it.
local function lettersLane(c, range, worth)
    local letters = lettersTo(c)
    if #letters == 0 then return NONE, NONE, 0, NONE end
    local extra, sent, brought, now = {}, {}, {}, 0
    for _, letter in ipairs(letters) do
        local value = worth(letter) or 0
        if value > 0 then
            if letter.read == nil then now = now + value end
            local first = math.min(bucketOf(range, letter.at) - range.first + 1, range.buckets)
            local last = letter.read and bucketOf(range, letter.read) - range.first or range.buckets
            if letter.read ~= nil then brought[last + 1] = (brought[last + 1] or 0) + value end
            for i = math.max(1, first), math.min(last, range.buckets) do
                extra[i] = (extra[i] or 0) + value
                if sent[i] == nil or sent[i].at < letter.at then sent[i] = { at = letter.at } end
            end
        end
    end
    return extra, sent, now, brought
end

local function letterGold(letter) return letter.copper end

-- What `brought` holds in the buckets after `from` up to `to`.
local function broughtIn(brought, from, to)
    local sum = 0
    for i, value in pairs(brought) do
        if i > from and i <= to then sum = sum + value end
    end
    return sum
end

-- A state a bucket's total counts the character in.
local COUNTED = { contributing = true, carried = true }

-- The step at the first change of mail basis inside a day-scale flip, read from the
-- hours: a day cell closes on its day's last reading, so the step between an alone day
-- and a whole one holds a whole day of trading besides the mailbox coming into view,
-- and the hours say which hour the mailbox did, less the letters it was read to hold since
-- the day `since` closed. nil where the hours do not reach back to `dayBefore`'s close or
-- state no basis.
local function hourlyFlipStep(c, dayBefore, dayAfter, fromAlone, since)
    local cells, alone = characterCells(c, "hour")
    if alone == nil then return nil end
    local order = {}
    for index in pairs(cells) do order[#order + 1] = index end
    table.sort(order)
    local covered, prev = false, nil
    for _, index in ipairs(order) do
        local day = localDay(index * HOUR)
        if day == nil or day > dayAfter then return nil end
        if day <= dayBefore then
            covered = true
        elseif covered and prev ~= nil and alone[prev] == fromAlone
            and alone[index] ~= fromAlone then
            local step = cells[index] - cells[prev]
            for _, letter in ipairs(fromAlone and lettersTo(c) or {}) do
                local read = letter.read
                if read ~= nil and localDay(read) > since and math.floor(read / HOUR) <= index then
                    step = step - letterGold(letter)
                end
            end
            return step
        end
        prev = index
    end
    return nil
end

-- One counted lane's balance at bucket `since`, stated on the basis of its reading at
-- `to`. A purse-alone reading is no smaller balance than a whole one, only a narrower
-- view of it, so where the two ends differ the first change of basis after `since`
-- bridges them: the step there is the mailbox coming into view (or going out of it), less
-- the letters read into it since (lettersLane), never money made or spent. A mailbox is
-- never negative, so a step against the grain (a purchase in the same hour as the mailbox
-- read) bridges nothing. Every whole reading is exact, so a range ending on one never
-- changes by more than it ends on. A range ending on the purse alone can start below zero
-- on that basis: mail gold that arrived in the range and stayed in the mailbox left view
-- with the rest of it.
local function laneStart(l, range, since, to)
    local first, last = l.alone[since], l.alone[to]
    if first == nil or last == nil or first == last then return l.lane[since] end
    local prev = since
    for i = since + 1, to do
        if COUNTED[l.state[i]] then
            if l.alone[i] ~= nil and l.alone[i] ~= first then
                local step = l.lane[i] - l.lane[prev] - (first and broughtIn(l.brought, since, i) or 0)
                if range.scale == "day" and l.c ~= nil then
                    step = hourlyFlipStep(l.c, range.first + prev - 1, range.first + i - 1,
                        first, range.first + since - 1) or step
                end
                if first then return l.lane[since] + math.max(0, step) end
                return l.lane[since] - math.max(0, -step)
            end
            prev = i
        end
    end
    return l.lane[since]
end

-- The account's (or one character's) balance per bucket over the range, the website's
-- fold: a bucket counts each character at its reading there ("contributing"), at its
-- last reading while that is no older than BBB.GOLD_CARRY_DAYS ("carried"), not at all
-- past it ("dropped"), and not at all before its first reading ("unobserved"). A bucket
-- no character counts in is a gap, never a zero; with no reading, no chart. The headline
-- is every character's newest balance whatever its age, as the site's purses are.
-- What one of the player's characters mailed another counts from the hour it was sent
-- (lettersLane): it left one balance and has not been read into the other yet.
-- `source` (the item value's) names other cells, each character's figure now (its letters
-- counted), what a letter is worth and the carry days (nil: no horizon); nil folds the gold.
local function goldBlock(range, chars, source)
    local gap = gapValue()
    local days = BBB.GOLD_CARRY_DAYS
    local cellsOf, figureOf, worth = characterCells, characterGold, letterGold
    if source ~= nil then
        cellsOf, figureOf, worth, days = source.cells, source.figure, source.worth, source.days
    end
    local n = range.buckets
    local values, carried = {}, {}
    local counts = { contributing = {}, carried = {}, dropped = {}, unobserved = {} }
    for i = 1, n do
        values[i] = gap
        counts.contributing[i], counts.carried[i], counts.dropped[i] = 0, 0, 0
        counts.unobserved[i] = 0
    end
    local lanes = {}
    local now, mailNow, nowAt, historyFrom = 0, 0, nil, nil
    for _, c in ipairs(chars) do
        local gold, mail, at, balanceAlone = figureOf(c)
        local lane, observed, marks, alone = readingLane(c, range, cellsOf)
        local extra, sent, onWay, brought = lettersLane(c, range, worth)
        if source ~= nil and gold ~= nil then gold = gold - onWay end
        local first = nil
        for i = 1, n do
            if lane[i] ~= nil then
                first = i
                break
            end
        end
        local balance = gold ~= nil and (gold + (mail or 0)) or lane[n]
        if balance == nil and onWay > 0 then balance = 0 end
        if balance ~= nil then
            now = now + balance + onWay
            mailNow = mailNow + (gold ~= nil and mail or 0) + onWay
            if at ~= nil and (nowAt == nil or at < nowAt) then nowAt = at end
            if first ~= nil and (historyFrom == nil or first < historyFrom) then
                historyFrom = first
            end
            if gold == nil then balanceAlone = alone[n] end
            -- Before its first reading a character stands at what that said, less the letters it
            -- answered for, which count on their way until then.
            local earliest, earliestAlone, readAt = balance, balanceAlone, n
            if first ~= nil then
                earliest, earliestAlone, readAt = lane[first], alone[first], first
            elseif at ~= nil then
                readAt = math.min(n, bucketOf(range, at) - range.first + 1)
            end
            for i = 1, (first or (n + 1)) - 1 do
                lane[i] = math.max(0, earliest - broughtIn(brought, i, readAt))
                alone[i] = earliestAlone
            end
            lane[n], alone[n] = balance, balanceAlone
            -- The character playing is READ in its last bucket, not carried into it.
            if c.current and gold ~= nil then observed[n] = true end
            -- The balance is a reading too: read in its own bucket, and standing from it
            -- on wherever it is the newest. A roster balance has no cell to be dated by.
            if at ~= nil then
                local own = { at = at }
                local k = bucketOf(range, at) - range.first + 1
                for i = math.max(1, k), n do
                    if newerMark(own, marks[i]) then
                        marks[i], lane[i], alone[i] = own, balance, balanceAlone
                    end
                end
                if k >= 1 and k <= n then observed[k] = true end
            end
            for i, mark in pairs(sent) do
                if newerMark(mark, marks[i]) then marks[i] = mark end
            end
            local state = {}
            for i = 1, n do
                local mark = marks[i]
                if observed[i] then
                    state[i] = "contributing"
                elseif mark == nil then
                    state[i] = "unobserved"
                elseif pastHorizon(mark, range.first + i - 1, range, days) then
                    state[i] = "dropped"
                else
                    state[i] = "carried"
                end
            end
            lanes[#lanes + 1] = { lane = lane, extra = extra, brought = brought, state = state,
                alone = alone, name = c.name or c.key, c = c }
        end
    end
    for i = 1, n do
        if historyFrom == nil or i < historyFrom then
            -- Before any recorded reading the chart has no history: nobody is counted.
            counts.unobserved[i] = #lanes
        else
            local sum, counted = 0, false
            for _, l in ipairs(lanes) do
                local state = l.state[i]
                counts[state][i] = counts[state][i] + 1
                if COUNTED[state] then
                    sum, counted = sum + l.lane[i] + (l.extra[i] or 0), true
                    if state == "carried" then carried[i] = true end
                end
            end
            if counted then values[i] = sum end
        end
    end
    -- WHO JOINS OR LEAVES THE TOTAL, by name, where a character is counted in a bucket and
    -- not in the one before (a first reading, or one after a gap past the horizon) or the
    -- reverse: the chart steps there though no money moved, and its hover says whose step.
    local events = {}
    for i = (historyFrom or n) + 1, n do
        for _, l in ipairs(lanes) do
            local was, is = COUNTED[l.state[i - 1]] == true, COUNTED[l.state[i]] == true
            if was ~= is then
                local event = events[i] or { joins = {}, leaves = {} }
                events[i] = event
                local names = is and event.joins or event.leaves
                names[#names + 1] = l.name
            end
        end
    end
    -- Whose balance the headline counts and the newest bucket does not: one past the
    -- horizon, or one known with no date to stand in any bucket.
    local leftOut = {}
    if historyFrom ~= nil then
        for _, l in ipairs(lanes) do
            if not COUNTED[l.state[n]] then leftOut[#leftOut + 1] = l.name end
        end
    end
    local block = {
        series = { values = values, carried = carried, counts = counts, events = events,
            firstBucket = range.first, lastBucket = range.last, seconds = range.seconds,
            labelUtc = range.labelUtc },
        characters = #lanes,
        -- How the chart's newest bucket stands, the site's `coverage`, and who it leaves out.
        coverage = { days = days, contributing = counts.contributing[n],
            carried = counts.carried[n], dropped = counts.dropped[n], leftOut = leftOut },
    }
    if #lanes > 0 then block.now = now end
    -- The part of "gold now" waiting in mailboxes, so the headline can say so.
    if mailNow > 0 then block.mail = mailNow end
    block.nowAt = nowAt
    -- A HISTORY THAT BEGAN IN THE RANGE AND HAS NOT MOVED: one character's balance, the
    -- same in every bucket since. There is no line to draw and no change to state yet.
    local unmoved = #lanes == 1 and historyFrom ~= nil and historyFrom > 1 and next(events) == nil
    local first = nil
    for i = historyFrom or (n + 1), n do
        if unmoved and values[i] ~= gap then
            first = first or values[i]
            if values[i] ~= first then unmoved = false end
        end
    end
    if unmoved and first ~= nil then
        block.unmoved = true
        return block
    end
    -- THE CHANGE IS WHAT MOVED: each character counted in the chart's last drawn bucket,
    -- from the first drawn bucket it is counted in, so a character coming into view or
    -- leaving it past the horizon is neither a gain nor a loss. Each is its last balance
    -- less its first, both on the basis of the last (laneStart), so the change and the
    -- start always add up to where the range ends.
    local from, to = nil, nil
    for i = historyFrom or (n + 1), n do
        if values[i] ~= gap then
            from = from or i
            to = i
        end
    end
    if from ~= nil then
        local start, ends, belowZero = 0, 0, false
        for _, l in ipairs(lanes) do
            if COUNTED[l.state[to]] then
                local since = from
                while not COUNTED[l.state[since]] do since = since + 1 end
                -- A letter in the bucket that brought the character into view came in the range, read
                -- there already or still on its way.
                local own = laneStart(l, range, since, to)
                    + (l.extra[since > from and since - 1 or since] or 0)
                if since > from then own = own - math.max(0, math.min(own, l.brought[since] or 0)) end
                if own < 0 then belowZero = true end
                start = start + own
                ends = ends + l.lane[to] + (l.extra[to] or 0)
            end
        end
        block.start = start
        block.startBucket = range.first + from - 1
        block.change = ends - start
        -- A percentage of a start under one gold is no proportion a player can use, nor is
        -- one of a sum that holds a character's start below zero: no balance it ever had.
        if start >= 10000 and not belowZero then block.pct = block.change / start * 100 end
    end
    return block
end

-- ── The ledger ──────────────────────────────────────────────────────────────

-- The row kinds a "sales and purchases" list shows: money for goods, in or out.
local TRADE_KIND = {
    sale_invoice_observed = true, purchase_observed = true,
    vendor_sale_observed = true, vendor_purchase_observed = true,
    sale_invoice_recovered = true,
}

local function isSale(row)
    return (row.kind == "sale_invoice_observed" and not row.buyer)
        or (row.kind == "sale_invoice_recovered" and not row.buyer)
        or row.kind == "vendor_sale_observed"
end

local function isPurchase(row)
    return (row.kind == "sale_invoice_observed" and row.buyer)
        or (row.kind == "sale_invoice_recovered" and row.buyer)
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
    -- THE ROWS IN SCOPE ARE READ WHERE THEY LIE. The ledger's records and an alt's summary
    -- rows are shared and read-only, so the block holds each by reference, with its
    -- instant and its character's key beside it, and never writes one; it builds a row
    -- of its own only for the few it hands the page (`recent`).
    local rows, ats, who, inScope = {}, {}, {}, 0
    -- The character playing, once their own ledger is in the figures: the Ledger holds
    -- only their rows, so only theirs can be drilled into.
    local playing = nil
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
                playing = c.key
                for _, row in ipairs(summary.rows) do
                    local at = stampOf(row.at)
                    if at ~= nil and addBucket(bucketOf(range, at), tonumber(row.sale) or 0,
                        tonumber(row.purchase) or 0, tonumber(row.cost) or 0) then
                        inScope = inScope + 1
                        rows[inScope], ats[inScope], who[inScope] = row, at, c.key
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
                    inScope = inScope + 1
                    rows[inScope], ats[inScope], who[inScope] = row, row.at, c.key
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
    block.rowsSeen = inScope
    -- The block's status: the playing character's reason first (it is the install's), an
    -- unreadable store stated rather than folded; else "ok" once any character in scope
    -- records (`notRecorded` counts the rest), else the strongest summary reason, else
    -- "unplayed". "full" is "ok" with a warning: a standalone store refused `refused` rows.
    local notRecorded = 0
    for _, count in pairs(reasons) do notRecorded = notRecorded + count end
    local refused, nearFull = 0, nil
    if mine == nil and mineRecorded then
        local state = answer("LedgerState")
        if type(state) == "table" and state.localOnly == true then
            local count = tonumber(state.localRefused)
            if count ~= nil and count == count and count > 0 and count < 2 ^ 53 then
                refused = math.floor(count)
            end
            -- The store is the playing character's, so its share is said only where
            -- their own ledger is in the figures.
            local cap, held = tonumber(state.localCapacity), tonumber(state.localRows)
            if state.localNearFull == true and cap ~= nil and cap > 0 and held ~= nil then
                nearFull = math.floor(100 * held / cap)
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
        block.nearFull = nearFull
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

    -- The flow bars partition the range (hours, six-hour quarters, local days) from the
    -- same buckets the totals sum, so the bars add up to Sold and Spent. A grouped bar is a
    -- block of the player's own clock (BBB.LocalBlockIndex), so the range's ends are
    -- part-blocks and `spans` says how many buckets each bar holds.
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
    local bar, barBlock = 0, nil
    for i = 1, range.buckets do
        local k = blockOf(i)
        if bar == 0 or k ~= barBlock then
            bar, barBlock = bar + 1, k
            flow.sales[bar], flow.spent[bar], flow.spans[bar] = 0, 0, 0
            flow.starts[bar] = range.first + i - 1
        end
        flow.sales[bar] = flow.sales[bar] + block.buckets.sales[i]
        flow.spent[bar] = flow.spent[bar] + block.buckets.spent[i]
        flow.spans[bar] = flow.spans[bar] + 1
    end
    block.flow = flow

    -- A mailbox sale names its item and carries no id, so an id-less row takes the one id
    -- another row in scope files under that name, else is keyed by name. A name two ids
    -- share (Retail's quality tiers) yields none (`false`); a craft's name is the recipe's.
    local idByName = {}
    for i = 1, inScope do
        local row = rows[i]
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
    local function idOf(row)
        local id = row.itemId
        if id == nil and row.itemName ~= nil then id = idByName[row.itemName] or nil end
        return id
    end
    local byItem, order = {}, {}
    block.soldAuctions = 0
    for i = 1, inScope do
        local row = rows[i]
        if (row.kind == "sale_invoice_observed" or row.kind == "sale_invoice_recovered")
            and not row.buyer then
            block.soldAuctions = block.soldAuctions + 1
        end
        local sale, purchase = isSale(row), isPurchase(row)
        if sale then block.soldCount = block.soldCount + 1 end
        if purchase then block.boughtCount = block.boughtCount + 1 end
        local id = idOf(row)
        local key = id or row.itemName
        if key ~= nil and (sale or purchase) then
            local item = byItem[key]
            if item == nil then
                item = { itemId = id, itemName = row.itemName, net = 0, soldQty = 0,
                    boughtQty = 0 }
                byItem[key] = item
                order[#order + 1] = item
            end
            local qty = tonumber(row.qty) or 0
            item.net = item.net + (tonumber(row.signedNet) or 0)
            if sale then item.soldQty = item.soldQty + qty end
            if purchase then item.boughtQty = item.boughtQty + qty end
            if item.itemName == nil then item.itemName = row.itemName end
            -- The character playing traded it: the Ledger has something to drill into.
            if who[i] == playing then item.played = true end
        end
    end
    table.sort(order, function(a, b)
        if a.net ~= b.net then return a.net > b.net end
        if (a.itemId or 0) ~= (b.itemId or 0) then return (a.itemId or 0) < (b.itemId or 0) end
        return tostring(a.itemName) < tostring(b.itemName)
    end)
    for i = 1, math.min(#order, 8) do block.top[i] = order[i] end

    -- The trades, newest first, as places in `rows`.
    local trades = {}
    for i = 1, inScope do
        if TRADE_KIND[rows[i].kind] then trades[#trades + 1] = i end
    end
    table.sort(trades, function(a, b)
        if ats[a] ~= ats[b] then return ats[a] > ats[b] end
        return (idOf(rows[a]) or 0) < (idOf(rows[b]) or 0)
    end)
    for i = 1, math.min(#trades, 12) do
        local at = trades[i]
        local row = rows[at]
        block.recent[i] = {
            at = ats[at], kind = row.kind, buyer = row.buyer, itemId = idOf(row),
            itemName = row.itemName, qty = tonumber(row.qty),
            signedNet = tonumber(row.signedNet) or 0, character = who[at],
            played = who[at] == playing or nil,
        }
    end
    block.trades = #trades
    return block
end

-- ── The items the player holds ──────────────────────────────────────────────

-- The mail part with the goods on their way to the character (MailOnWay.lua) beside what its last
-- mailbox reading holds, each such row with its letter's time (`at`). Where no mailbox was ever read,
-- the part is theirs, dated by the last of them, and says it is not the whole mailbox.
local function withLetters(c, held)
    local letters = lettersTo(c)
    if #letters == 0 then return held end
    local rows, at = {}, nil
    for _, row in ipairs(held and held.rows or {}) do rows[#rows + 1] = row end
    for _, letter in ipairs(letters) do
        if letter.read == nil and #letter.rows > 0 then
            at = letter.at
            for _, row in ipairs(letter.rows) do rows[#rows + 1] = { row[1], row[2], at = at } end
        end
    end
    if at == nil then return held end
    if held == nil then return { at = at, rows = rows, partial = true } end
    return { at = held.at, rows = rows, partial = held.partial }
end

-- One character's item parts, each `{ at, rows }` or nil: this file's own reading,
-- else the consented collectors' where theirs is the newer. What is on its way to the character
-- counts as in its mail, but for `c.recorded`: a figure put on record holds readings alone.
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
                -- Where only one half is the row's, the bound copies the other half's own
                -- reading holds of an item are taken off the row's.
                local kept = nil
                if takeBags ~= takeBank then
                    kept = {}
                    local held = takeBags and parts.bank or parts.bags
                    for _, row in ipairs(held and held.rows or {}) do
                        if row[3] == true then kept[row[1]] = (kept[row[1]] or 0) + row[2] end
                    end
                end
                local bags, bank = {}, {}
                for _, row in ipairs(inventory.items) do
                    if type(row) == "table" then
                        local id, total = itemIdOf(row[1]), countOf(row[2])
                        local bankCount = tonumber(row[4]) or 0
                        local unbound = tonumber(row[3]) or 0
                        if id and total then
                            local carried = total - bankCount
                            -- The row records how many are unbound, not where: read whole, its
                            -- bound copies go to the bags first and the rest to the bank.
                            if unbound ~= unbound or unbound < 0 then unbound = 0 end
                            local bound = total - math.min(math.floor(unbound), total)
                            if kept ~= nil then bound = math.max(0, bound - (kept[id] or 0)) end
                            local carriedBound = carried > 0 and math.min(bound, carried) or 0
                            local bankBound = bankCount > 0
                                and math.min(kept ~= nil and bound or bound - carriedBound, bankCount)
                                or 0
                            if carried > 0 then
                                if carriedBound > 0 then
                                    bags[#bags + 1] = { id, carriedBound, true }
                                end
                                if carried > carriedBound then
                                    bags[#bags + 1] = { id, carried - carriedBound, false }
                                end
                            end
                            if bankCount > 0 then
                                if bankBound > 0 then bank[#bank + 1] = { id, bankBound, true } end
                                if bankCount > bankBound then
                                    bank[#bank + 1] = { id, bankCount - bankBound, false }
                                end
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
            -- This file's own reading of the same answer keeps more of each listing, so on Retail
            -- and WoW Forever the row stands in only where it is newer by more than the moment
            -- the collector files it later.
            local lead = BBB.FIRST_OPEN == true and 60 or 0
            if parts.auctions == nil or (at or 0) > (parts.auctions.at or 0) + lead then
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
    -- A listing past its end of life, or one the character playing heard sold, expired or
    -- cancelled, is not at the house: dropped from a copy, so the session's own reading
    -- (`parts.listed`) stays what it was.
    local listings = parts.auctions
    parts.listed = listings
    if listings ~= nil then
        local now, live, dropped = serverNow(), {}, false
        local gone = c.current and ownRow.gone(listings.rows or {}) or {}
        for _, row in ipairs(listings.rows or {}) do
            if gone[row] ~= nil or ownRow.over(row, listings.at, now) then
                dropped = true
            else
                live[#live + 1] = row
            end
        end
        if dropped then
            parts.auctions = { at = listings.at, rows = live, partial = listings.partial }
        end
    end
    -- A letter lives thirty days at most: of a mailbox read longer ago than that, nothing is left.
    local letters = parts.mail and stampOf(parts.mail.at)
    if letters ~= nil and (serverNow() or 0) - letters >= 30 * DAY then parts.mail = nil end
    if not c.recorded then parts.mail = withLetters(c, parts.mail) end
    return parts
end

local ITEM_PARTS = { "bags", "bank", "auctions", "mail" }

--- Another character's goods as the items block reads them (`characterParts`): `{ bags, bank,
--- auctions, mail }`, each `{ at, rows }` or nil. Read afresh and kept nowhere here, for
--- OwnCharacters.lua's index, which takes one character a frame.
function BBB:DashboardHeldParts(key)
    local items, roster = storeMap("items", false), rosterTable()
    local entry = roster and roster[key]
    return characterParts({ key = key, items = items and parseItems(items[key]) or nil,
        roster = type(entry) == "table" and entry or nil })
end

--- The character playing's last reading of its own listings, as the items block reads it
--- (`characterParts`), the ended ones left in on Retail and WoW Forever: `{ at, rows, partial }`,
--- each row `{ itemId, count, stackTotal, band, endsAt, suffix, auctionId, flags }`, or nil where
--- none was ever read. A row the read kept no end of is dropped once its band is over. A copy;
--- reads no price.
function BBB:DashboardOwnListings()
    local key = currentKey()
    if key == nil then return nil end
    local roster = rosterTable()
    local entry = type(roster) == "table" and roster[key] or nil
    local parts = characterParts({ key = key, current = true,
        roster = type(entry) == "table" and entry or nil })
    local listings = parts.listed
    if type(listings) ~= "table" then return nil end
    local rows, now = {}, serverNow()
    for _, row in ipairs(listings.rows or {}) do
        if row[5] ~= nil or not ownRow.over(row, listings.at, now) then
            local copy = {}
            for field = 1, ownRow.FIELDS do copy[field] = row[field] end
            rows[#rows + 1] = copy
        end
    end
    return { at = listings.at, rows = rows, partial = listings.partial }
end

--- One of the character's own posts (SaleNotices.lua OwnAuctionCreated: `{ itemId, count, total,
--- endsAt, suffix, auctionId }`), written into its reading as it is made; the next read of the
--- list replaces it. Answers whether it was new.
function BBB:DashboardOwnPost(post)
    local s = claimSession()
    local reading = s ~= nil and s.auctions or nil
    if type(reading) ~= "table" or type(reading.rows) ~= "table" or post.auctionId == nil
        or #reading.rows >= MAX_OWNED_ROWS then
        return false
    end
    for _, row in ipairs(reading.rows) do
        if row[7] == post.auctionId then return false end
    end
    local now = serverNow()
    local left = post.endsAt and now and post.endsAt - now or nil
    reading.rows[#reading.rows + 1] = { post.itemId, post.count, post.total,
        left ~= nil and left <= 12 * HOUR and 3 or 4, post.endsAt, post.suffix or 0,
        post.auctionId, answer("IsNeutralAuctionHouse") == true and "n" or "" }
    notifyItems()
    return true
end

--- This character's carried and banked counts by item id, read as the items block reads them
--- (`characterParts`): `{ [itemId] = count }` and whether a bank reading stands behind them,
--- or nil where the client cannot name the character or read its bags; then what its last
--- readings of its own auctions and its mailbox hold, `{ [itemId] = count }`, with what is on its
--- way there, and when the mailbox was last read (nil for never). Reads no price.
function BBB:DashboardHeldCounts()
    local key = currentKey()
    if key == nil then return nil end
    local roster = rosterTable()
    local entry = type(roster) == "table" and roster[key] or nil
    local parts = characterParts({ key = key, current = true,
        roster = type(entry) == "table" and entry or nil })
    if parts.bags == nil and parts.bank == nil then return nil end
    local counts, away, bound = {}, {}, {}
    for _, pair in ipairs({ { counts, parts.bags }, { counts, parts.bank },
        { away, parts.auctions }, { away, parts.mail } }) do
        local into = pair[1]
        for _, row in ipairs(pair[2] and pair[2].rows or {}) do
            local id, n = row[1], row[2]
            if id ~= nil and type(n) == "number" then
                into[id] = math.min((into[id] or 0) + n, MAX_COUNT)
                if into == counts and row[3] == true then
                    local copies = bound[id] or {}
                    copies[#copies + 1] = row
                    bound[id] = copies
                end
            end
        end
    end
    return counts, parts.bank ~= nil, away, mailReadAt({ key = key, current = true, roster = entry }), bound
end

-- The rows one part contributes to a value: `{ itemId, count, isBound, disenchants, key }`,
-- `knows` whether the holder knows Disenchant and `key` one per item, bind state and that.
local function partCounts(part, reading, into, knows)
    for _, row in ipairs(reading.rows or {}) do
        -- A listing or a mailed item is tradeable by construction.
        local bound = (part == "bags" or part == "bank") and row[3] == true
        local key = row[1] * 4 + (bound and (knows and 2 or 1) or 0)
        if bound and (row[4] or row[5]) then
            key = key .. (row[5] and "!" or ":") .. (row[4] or "")
        end
        into[#into + 1] = {
            itemId = row[1], count = row[2], isBound = bound or nil,
            disenchants = bound and knows or nil, key = key,
            link = bound and row[4] or nil, noValue = bound and row[5] == true,
        }
    end
end

-- The entries are ValueItemCounts rows. Only the ranking sums by item id.
local function mergeHeld()
    local merge = { entries = {}, items = {}, byKey = {}, byId = {} }
    function merge.add(rows)
        for _, row in ipairs(rows) do
            local entry = merge.byKey[row.key]
            if entry == nil then
                entry = { itemId = row.itemId, count = 0, isBound = row.isBound,
                    disenchants = row.disenchants, key = row.key, link = row.link, noValue = row.noValue }
                merge.byKey[row.key] = entry
                merge.entries[#merge.entries + 1] = entry
            end
            entry.count = math.min(entry.count + row.count, MAX_COUNT)
            local item = merge.byId[row.itemId]
            if item == nil then
                item = { itemId = row.itemId, count = 0 }
                merge.byId[row.itemId] = item
                merge.items[#merge.items + 1] = item
            end
            item.count = math.min(item.count + row.count, MAX_COUNT)
        end
    end
    return merge
end

local function valueOf(counts)
    if #counts == 0 then return 0, 0, 0 end
    return answer("ValueItemCounts", counts)
end

-- Whether one character's holdings are priced by this client's prices: "here",
-- "elsewhere" (another realm, faction house, region or ruleset) or "unknown"; every quote
-- answers for the playing character's house. On WoW Forever a house is a side's
-- (OwnCharacters.lua), whatever inner realm names its characters are filed under. A character
-- without its own snapshot is placed by its roster row; anything unplaceable is not priced here.
local function marketOf(c, here, me, side)
    if c.current then return "here" end
    if here == nil then return "unknown" end
    if c.side ~= nil and side ~= nil then return c.side == side and "here" or "elsewhere" end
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

-- The quote a valued item is sourced and dated by. Where the value is the market value
-- under a buyout the value rule refused, a copy led by the market value, so the figure's
-- sentence and the oldest-price pick name the figure that was used.
local function valuedQuote(quote, basis)
    if basis ~= "market" or type(quote) ~= "table" or quote.buyout == nil then return quote end
    local led = {}
    for key, value in pairs(quote) do led[key] = value end
    led.buyout, led.fromScan, led.fromPeer, led.peerFrom = nil, false, false, nil
    led.source, led.asOf = quote.marketSource, quote.marketAsOf
    return led
end

-- The quote among `quotes` whose figure is oldest, plus `spread` (not all read at one
-- instant) and `mixed` (more than one source): a total states an age no price in it is
-- older than.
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
            -- An undated delivery by its fetch (Bridge.lua QuoteFigureStamp), the latest
            -- its rows can be from.
            local at = answer("QuoteFigureStamp", quote)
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

--- The items block (`DashboardModel(...).items`): `{ state, total, unpriced, counted, quote,
--- spread, mixed, parts, top, byCharacter, perCharacter, elsewhere, pool, rule }`; `state` is
--- "off", "closed" (`pool` false where the realm has no source), "elsewhere", "empty" or
--- "ok"; `rule` true where a bound copy counts at vendor or disenchant value
--- (BBB:HeldCopyRule).
local function itemsBlock(chars)
    local block = { parts = {}, top = {}, byCharacter = {}, perCharacter = {},
        generation = itemsGeneration }
    local here, me = marketKey(), currentKey()
    local _, side = answer("CharacterSide", me, answer("GetUploadFaction"))
    local rule = answer("HeldCopyRule") == true
    block.rule = rule or nil
    -- Every part's rows, merged across the characters priced here, and each
    -- character's own.
    local merge = mergeHeld()
    local partRows = {}
    local charRows, charParts = {}, {}
    local anyReading, anyHere, elsewhere = false, false, 0
    for _, c in ipairs(chars) do
        local parts = characterParts(c)
        local knows = rule and disenchants(c)
        local market = nil
        local mine, ages = {}, {}
        for _, part in ipairs(ITEM_PARTS) do
            local reading = parts[part]
            if reading ~= nil then
                anyReading = true
                market = market or marketOf(c, here, me, side)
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
                    local shared, own = partRows[part] or {}, {}
                    partRows[part] = shared
                    partCounts(part, reading, own, knows)
                    for _, row in ipairs(own) do
                        mine[#mine + 1] = row
                        shared[#shared + 1] = row
                    end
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
            merge.add(mine)
        end
    end
    block.items = #merge.items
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
    local total, unpriced, counted = valueOf(merge.entries)
    if type(total) ~= "number" then
        block.state = "closed"
        -- A realm with no price source at all (Classic Era in China) is a different
        -- sentence from a window that is shut right now: a scan there opens nothing. The
        -- own-sweep markets (LocalSweepOnlyMarket) have no pool, but a scan prices them.
        if answer("HasPricePool") == false and answer("LocalSweepOnlyMarket") ~= true then
            block.pool = false
        end
        return block
    end
    block.state = "ok"
    block.total, block.unpriced, block.counted = total, unpriced, counted

    -- The breakdowns: each entry's own value once, through the one value rule
    -- (BBB:HeldCopyValue), then multiplied out per part, per character and for the five
    -- largest holdings; an item's value is its entries' sum, led by its largest.
    local unit, quotes, valued = {}, {}, {}
    local unread = {}
    valueWatch.unread = unread
    for _, entry in ipairs(merge.entries) do
        local copper, basis, quote, notRead, figure, materials =
            answer("HeldCopyValue", entry.itemId, entry.isBound, entry.disenchants, entry.link, entry.noValue)
        entry.basis = basis
        if notRead == true then unread[entry.itemId] = true end
        if type(copper) == "number" and copper > 0 then
            unit[entry.key] = copper
            quote = quote ~= nil and valuedQuote(quote, figure or basis) or nil
            quotes[entry.key] = quote
            if materials then
                entry.materials = {}
                for _, pair in ipairs(materials) do
                    local used = valuedQuote(pair[1], pair[2])
                    valued[#valued + 1] = used
                    entry.materials[#entry.materials + 1] = used
                end
                if materials.partial then block.partialMaterials = true end
            elseif quote ~= nil then
                valued[#valued + 1] = quote
            end
            entry.value = copper * entry.count
            local item = merge.byId[entry.itemId]
            item.value = (item.value or 0) + entry.value
            local lead = item.lead
            if lead == nil or entry.value > lead.value
                or (entry.value == lead.value and tostring(entry.key) < tostring(lead.key)) then
                item.lead = entry
            end
        end
    end
    if next(unread) ~= nil and valueWatch.listen ~= nil then valueWatch.listen() end
    -- WHICH ITEMS THE VALUE LEAVES OUT, by the count's own rule (BBB:ValueItemCounts): an
    -- item no price reaches, unless every stack of it is one no house would list. A bound
    -- copy valued at vendor or disenchant value is not left out.
    local unpricedRows, bindMemo, lacking = {}, {}, {}
    for _, entry in ipairs(merge.entries) do
        if unit[entry.key] == nil and entry.basis ~= "vendor" and entry.basis ~= "disenchant" then
            local miss = lacking[entry.itemId]
            if miss == nil then
                miss = { itemId = entry.itemId, count = 0, lacks = false }
                lacking[entry.itemId] = miss
                unpricedRows[#unpricedRows + 1] = miss
            end
            miss.count = math.min(miss.count + entry.count, MAX_COUNT)
            if answer("SlotNeverListable", nil, nil, entry.itemId, entry.isBound, bindMemo) ~= true then
                miss.lacks = true
            end
        end
    end
    local listed = {}
    for _, miss in ipairs(unpricedRows) do
        if miss.lacks then listed[#listed + 1] = miss end
    end
    table.sort(listed, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.itemId < b.itemId
    end)
    block.unpricedTop = {}
    for i = 1, math.min(#listed, 5) do
        block.unpricedTop[i] = { itemId = listed[i].itemId, count = listed[i].count }
    end
    local function sum(rows)
        local s = 0
        for _, row in ipairs(rows or {}) do s = s + (unit[row.key] or 0) * row.count end
        return s
    end
    local function rowQuotes(rows)
        local out, seen = {}, {}
        for _, row in ipairs(rows or {}) do
            local quote = quotes[row.key]
            if quote ~= nil and not seen[row.key] then
                seen[row.key] = true
                local materials = merge.byKey[row.key].materials
                if materials then
                    for _, used in ipairs(materials) do out[#out + 1] = used end
                else
                    out[#out + 1] = quote
                end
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
    for _, item in ipairs(merge.items) do
        if item.value then ranked[#ranked + 1] = item end
    end
    table.sort(ranked, function(a, b)
        if a.value ~= b.value then return a.value > b.value end
        return a.itemId < b.itemId
    end)
    for i = 1, math.min(#ranked, 5) do
        local item = ranked[i]
        local lead = item.lead
        block.top[i] = { itemId = item.itemId, count = item.count, value = item.value,
            unit = unit[lead.key], basis = lead.basis, quote = quotes[lead.key] }
    end
    -- The figure's source and age are its oldest price's (`oldestQuote`).
    block.quote, block.spread, block.mixed = oldestQuote(valued)
    return block
end

-- ── The item value by hour and day (Retail and WoW Forever) ─────────────────

-- One character's recorded item values on one scale, as absolute index -> value: the
-- character playing's own series, an alt's roll-up cells. No basis, so never bridged.
local function valueCells(c, scale)
    if c.current then return ownValueCells(c.key, scale), nil end
    local out = {}
    local parsed = c.rollup
    if parsed ~= nil then
        for index, cell in pairs(scale == "hour" and parsed.hours or parsed.days) do
            if cell.v ~= nil then out[index] = cell.v end
        end
    end
    return out, nil
end

-- The flag word behind each bucket of the range: its newest own reading's at or before it,
-- as the lane carries that reading's value; the last bucket's said of the tile's own figure.
local function valueFlags(range, key, items)
    local own, seed = {}, nil
    local series = answer("ItemValueSeries", key, range.scale)
    local first = type(series) == "table" and tonumber(series.firstBucket) or nil
    if first ~= nil and type(series.flags) == "table" and type(series.values) == "table" then
        local gap = gapValue()
        for i, flag in ipairs(series.flags) do
            local index = first + i - 1
            if series.values[i] ~= gap then
                own[index] = tonumber(flag) or 0
                if index < range.first and (seed == nil or index > seed) then seed = index end
            end
        end
    end
    -- A carried bucket keeps what its reading left out, never that prices moved at it.
    local repriced = BBB.VALUE_FLAG_REPRICED
    local flags, current = {}, seed and own[seed] or nil
    for i = 1, range.buckets do
        local mine = own[range.first + i - 1]
        if mine ~= nil then
            current, flags[i] = mine, mine
        elseif current ~= nil then
            flags[i] = math.floor(current / repriced) % 2 == 1 and current - repriced or current
        end
    end
    local detail = items.perCharacter[key]
    local parts = type(detail) == "table" and detail.parts or {}
    local live = 0
    if parts.bank == nil then live = live + BBB.VALUE_FLAG_NO_BANK end
    if parts.mail == nil or parts.mail.partial then live = live + BBB.VALUE_FLAG_NO_MAIL end
    if (tonumber(items.unpriced) or 0) > 0 then live = live + BBB.VALUE_FLAG_UNPRICED end
    flags[range.buckets] = live
    return flags
end

-- The item value per bucket over the range: the gold's fold over the characters the tile
-- prices here (so never across houses, editions or regions), each counted at its own
-- recorded values, carried with no horizon, and now at the tile's figure for it; the
-- newest point is the tile's own total. Only while the tile draws a figure.
local function valueBlock(range, chars, items, now)
    if type(items) ~= "table" or items.state ~= "ok" then
        return { state = type(items) == "table" and items.state or "error" }
    end
    local here = {}
    for _, c in ipairs(chars) do
        local detail = items.perCharacter[c.key]
        if type(detail) == "table" and detail.market == "here" then here[#here + 1] = c end
    end
    local block = goldBlock(range, here, {
        cells = valueCells,
        figure = function(c) return items.byCharacter[c.key], nil, now, nil end,
        worth = function(letter)
            local rows = {}
            partCounts("mail", letter, rows)
            return (valueOf(rows))
        end,
    })
    block.state = "ok"
    local gap = gapValue()
    local values = block.series.values
    local n = #values
    if n > 0 and values[n] ~= gap then
        values[n] = items.total
        block.now = items.total
        if block.unmoved then
            for i = 1, n do
                if values[i] ~= gap and values[i] ~= items.total then block.unmoved = nil end
            end
        end
    end
    block.dataPriced = answer("PackagedPricesOpen") == true or nil
    if #here == 1 and here[1].current then block.series.flags = valueFlags(range, here[1].key, items) end
    return block
end

-- The character playing's item value now, as its own scope's tile values it, and its flag
-- word; nil where no price is open, where BootyBayBroker Data priced any of it (decision 113:
-- its prices are never written to a saved variable) or where nothing was ever read.
local function ownValue()
    local key = currentKey()
    if key == nil then return nil end
    local roster = rosterTable()
    local entry = roster and roster[key]
    local parts = characterParts({ key = key, current = true, recorded = true,
        roster = type(entry) == "table" and entry or nil })
    local knows = answer("HeldCopyRule") == true and disenchants({ current = true })
    local merge, any = mergeHeld(), false
    for _, part in ipairs(ITEM_PARTS) do
        if parts[part] ~= nil then
            any = true
            local rows = {}
            partCounts(part, parts[part], rows, knows)
            merge.add(rows)
        end
    end
    if not any then return nil end
    local counts = merge.entries
    local total, unpriced
    if #counts == 0 then
        local _, _, open = answer("PriceSurfaceExpiresAt")
        if open ~= true then return nil end
        total, unpriced = 0, 0
    else
        total, unpriced = valueOf(counts)
        if type(total) ~= "number" then return nil end
    end
    -- Each entry's own figure, as the tile values it: a disenchant material Data prices
    -- refuses the sample, a bound copy's unused auction figure does not.
    if answer("PackagedPricesOpen") == true then
        for _, held in ipairs(merge.entries) do
            local copper, basis, quote, _, figure, materials =
                answer("HeldCopyValue", held.itemId, held.isBound, held.disenchants, held.link, held.noValue)
            if materials then
                for _, pair in ipairs(materials) do
                    local used = valuedQuote(pair[1], pair[2])
                    if used.packaged and not used.fromScan then return nil end
                end
            end
            local led = type(copper) == "number" and copper > 0 and quote ~= nil
                and valuedQuote(quote, figure or basis) or nil
            if type(led) == "table" and led.packaged == true and not led.fromScan then return nil end
        end
    end
    local flags = 0
    if parts.bank == nil then flags = flags + BBB.VALUE_FLAG_NO_BANK end
    if parts.mail == nil or parts.mail.partial then flags = flags + BBB.VALUE_FLAG_NO_MAIL end
    if (tonumber(unpriced) or 0) > 0 then flags = flags + BBB.VALUE_FLAG_UNPRICED end
    return total, flags
end

-- File one item value sample, under the kill switch before any price call.
local function sampleValue(repriced)
    if BBB.FIRST_OPEN ~= true or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    local ok, total, flags = pcall(ownValue)
    if not ok or total == nil then return nil end
    if repriced then flags = flags + BBB.VALUE_FLAG_REPRICED end
    return answer("RecordItemValueSample", total, serverNow(), flags)
end

-- ── Your auctions ───────────────────────────────────────────────────────────

-- The card is dated by the oldest reading among the characters whose listings it counts: a
-- character that lists nothing adds no figure, so its reading cannot age them. Where none
-- lists anything, the newest reading says the nothing.
local function auctionsBlock(chars, ledger)
    local block = { count = 0, asked = 0, short = 0, characters = 0 }
    if type(ledger) == "table" then block.sold = ledger.soldAuctions end
    local read, newest = false, nil
    for _, c in ipairs(chars) do
        local parts = characterParts(c)
        local reading = parts.auctions
        if reading ~= nil then
            read = true
            local mine, now = 0, serverNow()
            for _, row in ipairs(reading.rows or {}) do
                block.count = block.count + 1
                block.asked = block.asked + (row[3] or 0)
                -- Two hours or less: by its own end where the read kept one, else by its band.
                -- `turns` is when such an end next moves the card with nothing else changed.
                local band, ends = tonumber(row[4]) or 0, row[5]
                if ends ~= nil and now ~= nil then
                    band = ends - now <= 2 * HOUR and 2 or 4
                    local turn = band == 4 and ends - 2 * HOUR or ends
                    if block.turns == nil or turn < block.turns then block.turns = turn end
                end
                if band >= 1 and band <= 2 then block.short = block.short + 1 end
                mine = mine + 1
            end
            if mine > 0 then block.characters = block.characters + 1 end
            if mine > 0 and reading.at ~= nil and (block.at == nil or reading.at < block.at) then
                block.at = reading.at
            end
            if reading.at ~= nil and (newest == nil or reading.at > newest) then newest = reading.at end
            -- A reading that may be short of the whole list says so beside its count.
            if reading.partial then block.partial = true end
        end
    end
    if block.count == 0 then block.at = newest end
    -- A listing the client's own events announced and no read has shown yet: the count
    -- may be short while the asker is still chasing it, on every install.
    if type(BBB.OwnedAuctionsState) == "function" then
        local fine, state = pcall(BBB.OwnedAuctionsState, BBB)
        if fine and type(state) == "table" and (tonumber(state.pendingCreated) or 0) > 0 then
            block.partial = true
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

-- The desktop's version, sanitized, and only once the app has written this install (a
-- placeholder preserved across updates can name one it never wrote). Fails closed.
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
        -- A Classic client whose realm has no market at all: no sweep can run, for the
        -- upload or for the player's own prices (HasSweepLane), so no price source
        -- either. Read off the lane matrix, not the price surface, since every
        -- surface's model asks this.
        block.noMarket = answer("HasSweepLane") == false
        -- Dated as /bbb status dates it (ScanStore.lua LastScanSavedAt): a scan the desktop
        -- app has taken away keeps its age.
        local at = answer("LastScanSavedAt")
        if type(at) == "number" then block.lastScanAt = at end
        -- Whether a sweep can run here (Bridge.lua ScanSweepAllowed: a market with no
        -- lane and a shut one run none): "Your own scan: never" and the first step's
        -- promise that the house is scanned when it opens hold only then, as /bbb status
        -- and the auction panel gate them. A scan that did run keeps its age.
        block.sweeps = answer("ScanSweepAllowed") == true
        if block.lastScanAt == nil and not block.sweeps then block.scanner = false end
        -- The automatic sweep in force (Bridge.lua AutoscanEnabled), as Core's status line
        -- reads it: the first step says the house is scanned on opening only while it is.
        block.autoscan = answer("AutoscanEnabled") == true
    end
    block.app = appVersion()
    -- Whether the desktop app has written this install at all, which is a different
    -- fact from the version it names: an older helper writes a policy with no version.
    block.appWritten = answer("CollectionPolicyUnwritten") == false
    -- Standalone (no app has ever written this install) differs from "not written now":
    -- a hand-replaced install is unwritten and still the app's. `BBB:IsStandalone` decides.
    block.standalone = answer("IsStandalone") == true
    -- The price switch, whether or not anything is held to price.
    block.pricesOff = not BBB.IN_GAME_PRICE_DELIVERY_ENABLED
    -- Whether the desktop app delivers this scanning realm's prices with no scan (Bridge.lua
    -- PricesDeliveredWithoutScan), so no sentence sends the player to scan for them; under
    -- an older app the scan still prices the realm. Read off the lane matrix (a scan lane
    -- and a price pool share one region rule on every scanning edition), not the price
    -- surface, and never under the price switch.
    block.delivered = not block.pricesOff and answer("PricesDeliveredWithoutScan") == true
        and (answer("IsScanUploadSupported") == true or answer("RetailOwnScanMarket") == true)
    -- An identity that cannot key an upload (Notices.lua, Retail and WoW Forever): its
    -- state, the parts the game does not name, and since when.
    local health = answer("IdentityHealth")
    if type(health) == "table" and type(health.missing) == "table" then
        local missing = {}
        for i, part in ipairs(health.missing) do
            if type(part) == "string" then missing[#missing + 1] = part end
            if i >= 4 then break end
        end
        block.identity = { state = health.state, fault = health.fault, missing = missing,
            prices = (health.prices == "realm" or health.prices == "character") and health.prices
                or nil, since = stampOf(health.since) }
    end
    return block
end

-- ── The model ───────────────────────────────────────────────────────────────

local function guarded(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    return { state = "error" }
end

-- An account's first visit to the page: one character, no trade, listing or scan on record,
-- and a ledger that reads. The page shows its first steps then (UI/ViewDashboard.lua).
local function firstOpen(model)
    if (tonumber(model.allCharacters) or 1) > 1 then return false end
    local ledger = type(model.ledger) == "table" and model.ledger or { state = "error" }
    if ledger.state == "error" then return false end
    if ledger.status ~= nil and ledger.status ~= "ok" and ledger.status ~= "full" then return false end
    if (tonumber(ledger.trades) or 0) > 0 or #(ledger.top or {}) > 0 then return false end
    if type(model.auctions) == "table" and model.auctions.state == "numbers" then return false end
    return type(model.status) == "table" and model.status.lastScanAt == nil
end

-- Whether any source prices this realm now, and its newest price (Core.lua NewestPriceQuote),
-- for the Price data line where nothing held dates a price. Asked only where the model already
-- asked the price surface for what is held, or on a first open, whose card must say whether any
-- price is in; never under the price switch. The page's own (`opts.prices`): a read-out prints
-- no such line. Retail and WoW Forever only: the Classic manifests keep the released dash.
local function priceState(model, opts)
    if BBB.FIRST_OPEN ~= true then return end
    if not (type(opts) == "table" and opts.prices == true) then return end
    local status = model.status
    if type(status) ~= "table" or status.state == "error" or status.pricesOff then return end
    local items = type(model.items) == "table" and model.items or {}
    if items.state ~= "ok" and not model.firstOpen then return end
    status.priced = answer("HasPrices") == true
    if status.priced then status.newest = answer("NewestPriceQuote") end
end

--- The dashboard for one range and scope. `scope` is "all" or a character key on
--- this game version; a key this computer does not hold reads as "all". `opts.value` adds
--- the item value by hour and day (`model.value`) on Retail and WoW Forever; `opts.prices` the
--- realm's own price state for the page's Price data line (`model.status.priced`, `.newest`).
function BBB:DashboardModel(rangeId, scope, opts)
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
    -- Whether the account's characters stand in more than one place, for a hover on one of them.
    local first = nil
    for _, c in ipairs(list) do
        if first ~= nil and c.place ~= nil and c.place ~= first then model.severalPlaces = true end
        first = first or c.place
    end
    for i, c in ipairs(chars) do
        local gold, mail, at = characterGold(c)
        local _, _, onWay = lettersLane(c, range, letterGold)
        if onWay > 0 then mail = (mail or 0) + onWay end
        -- When the character was last seen, balance or not: a level-1 alt whose 0 was
        -- never vouched still left its summary and its roster row behind.
        local seen = at
        local packed = c.rollup and stampOf(c.rollup.at)
        if packed ~= nil and (seen == nil or packed > seen) then seen = packed end
        local captured = type(c.roster) == "table" and stampOf(c.roster.capturedAt) or nil
        if captured ~= nil and (seen == nil or captured > seen) then seen = captured end
        -- The character playing is seen now, and no stamp off disk is newer than now.
        if c.current or (seen ~= nil and seen > now) then seen = now end
        model.characters[i] = { key = c.key, name = c.name, realm = c.realm,
            current = c.current, gold = gold, mail = mail, at = at, seen = seen,
            place = c.place, placeText = c.placeText, ruled = c.ruled }
    end
    model.gold = guarded(goldBlock, range, chars)
    model.ledger = guarded(ledgerBlock, range, chars)
    model.items = guarded(itemsBlock, chars)
    if type(model.items) == "table" and type(model.items.byCharacter) == "table" then
        for _, c in ipairs(model.characters) do
            c.value = model.items.byCharacter[c.key]
        end
    end
    -- The item value by hour and day, for a caller that draws it (`opts.value`).
    if type(opts) == "table" and opts.value == true and BBB.FIRST_OPEN == true then
        model.value = guarded(valueBlock, range, chars, model.items, now)
    end
    model.auctions = guarded(auctionsBlock, chars, model.ledger)
    model.todo = guarded(todoBlock)
    model.status = guarded(statusBlock)
    model.firstOpen = firstOpen(model)
    priceState(model, opts)
    -- Sale gold on its way is the character playing's alone.
    if chosen == "all" or chosen == currentKey() then model.coming = answer("SaleNoticesComing") end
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
-- One hidden frame, never AceEvent, which binds one handler per (addon, event) and would
-- replace Inventory.lua's, Mail.lua's, OwnedAuctions.lua's and Gold.lua's. Each
-- RegisterEvent is pcall'd. Nothing is read on a timer of its own accord.

local EVENTS = {
    "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD",
    "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "PLAYERBANKSLOTS_CHANGED",
    "AUCTION_HOUSE_SHOW", "OWNED_AUCTIONS_UPDATED", "AUCTION_OWNED_LIST_UPDATE",
    "MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_SUCCESS", "CLOSE_INBOX_ITEM", "MAIL_CLOSED",
}

local BAG_DEBOUNCE = 1
-- At most one item value sample a minute while items move.
local VALUE_DEBOUNCE = 60

local bankOpen = false
local pending = {}

-- The mailbox, read as Mail.lua reads it: the inbox answers 0 for a mailbox it cannot
-- read, indistinguishable from an emptied one. `open` is a belief (MAIL_SHOW until
-- MAIL_CLOSED or PLAYER_ENTERING_WORLD), `vouched` an update since this visit's MAIL_SHOW,
-- `readAt` / `armed` the leading-edge throttle. An empty read while not believed open, or
-- any zero at the close, is refused: a stale reading heals, a stored zero does not.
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

-- Whether this file's own readings are needed: under the characters grant the consented
-- collectors read the same places into the roster, which the model reads instead.
local function ownReadsNeeded()
    local fn = BBB.CharacterCollectionAllowed
    if type(fn) ~= "function" then return true end
    local ok, allowed = pcall(fn, BBB)
    return not (ok and allowed == true)
end

-- A bag change reads no bag: the model and the teardown snapshot read the bags where they
-- use them. The bank answers only while its frame is open, so this file reads it then,
-- unless the consented collector does. Either way an open page repaints.
local function refreshBags()
    local s = claimSession()
    if s == nil then return end
    if bankOpen and ownReadsNeeded() then
        local bank = readBank()
        if bank ~= nil then s.bank = bank end
    end
    notifyItems()
end

-- Under the characters grant the bank the page values is the collector's, filed on its
-- own debounce: a page repainted while items move between the bags and the bank would
-- value the bags live against a bank that has not heard of them yet.
local function bagsFollowable()
    return ownReadsNeeded() or not bankOpen
end

local handlers = {}

-- The sample a moved reading owes, taken once the minute is out, and the one prices that
-- moved owe, taken with the next one or as the world is left (a delivery arms no timer of
-- its own); flagged repriced where no item reading moved since the last.
function valueWatch.sample()
    if not (valueWatch.armed or valueWatch.repriced) then return end
    local repriced = valueWatch.repriced and not valueWatch.items
    valueWatch.armed, valueWatch.items, valueWatch.repriced = false, false, false
    sampleValue(repriced)
end

function valueWatch.arm()
    if BBB.FIRST_OPEN ~= true then return end
    valueWatch.items, valueWatch.armed = true, true
    later("value", VALUE_DEBOUNCE, valueWatch.sample)
end

if type(BBB.RegisterPriceSourcesListener) == "function" then
    pcall(BBB.RegisterPriceSourcesListener, BBB, function()
        if BBB.FIRST_OPEN == true then valueWatch.repriced = true end
    end)
end

handlers.PLAYER_ENTERING_WORLD = function()
    bankOpen = false
    -- A zone change, a portal, an instance or a login: no mailbox frame survives it.
    mail.open, mail.vouched, mail.armed = false, false, false
    claimSession()
end

-- SavedVariables serialize after the character leaves the world, and this fires before
-- PLAYER_LOGOUT on every path; not on PLAYER_LOGOUT itself, where SavedVarsBudget.lua's
-- net measures the account file and a later write would be a literal it never saw.
-- GetMoney can answer 0 during the teardown with no money event, so this is a teardown
-- read: Gold.lua answers an unvouched one with the last balance it vouched for.
handlers.PLAYER_LEAVING_WORLD = function()
    pcall(valueWatch.sample)
    BBB:DashboardRefreshRollup(true)
end

-- With nothing to read, a change only tells the page, whose own notice is debounced and
-- arms nothing while it is out of sight.
handlers.BAG_UPDATE_DELAYED = function()
    if bankOpen and ownReadsNeeded() then
        later("bags", BAG_DEBOUNCE, refreshBags)
    elseif bagsFollowable() then
        notifyItems()
    end
end
handlers.PLAYERBANKSLOTS_CHANGED = function()
    if bankOpen and ownReadsNeeded() then later("bags", BAG_DEBOUNCE, refreshBags) end
end

handlers.BANKFRAME_OPENED = function()
    bankOpen = true
    -- The collector files the bank at once as the frame opens.
    if not ownReadsNeeded() then return notifyItems() end
    local s = claimSession()
    if s == nil then return end
    local bank = readBank()
    if bank ~= nil then s.bank = bank end
    notifyItems()
end

handlers.BANKFRAME_CLOSED = function() bankOpen = false end

-- A bound copy's vendor figure the model met unread has arrived: one repaint for the
-- arrivals of two seconds, and one re-read an item a session.
handlers.GET_ITEM_INFO_RECEIVED = function(itemId, success)
    local id = tonumber(itemId)
    if id == nil or not valueWatch.unread[id] then return end
    valueWatch.unread[id] = nil
    if success == false or valueWatch.told[id] then return end
    valueWatch.told[id] = true
    later("itemdata", 2, notifyItems)
end

-- Partial readings refused over a held one since the house opened or a whole reading
-- landed.
local ownedRefusals = 0

-- A listings reading is kept only when it can be the player's list: an empty one with
-- the frame shut is a dropped list (`StoreOwnedAuctions` refuses the same), an empty
-- partial one is never kept, and a partial one replaces a held reading only past the
-- collector's own refusal budget (OWNED_AUCTIONS_PENDING_SKIP_MAX): the client re-fires
-- as it finishes, but a list that never finishes would keep the first reading all session.
local function ownedChanged()
    -- The collector's row keeps too little of a listing for My auctions, whose list this is on
    -- Retail and WoW Forever.
    if not ownReadsNeeded() and BBB.FIRST_OPEN ~= true then return end
    local s = claimSession()
    if s == nil then return end
    local reading = readOwned()
    if reading == nil then return end
    if #reading.rows == 0 and auctionHouseVisible() == false then return end
    if not reading.partial then
        ownedRefusals = 0
    elseif #reading.rows == 0 then
        return
    elseif s.auctions ~= nil then
        ownedRefusals = ownedRefusals + 1
        if ownedRefusals <= BBB.StoredBudget(BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX) then return end
    end
    s.auctions = reading
    -- Where the collector files the same answer, it tells the open page itself.
    if ownReadsNeeded() then notifyItems() else itemsGeneration = itemsGeneration + 1 end
end

handlers.OWNED_AUCTIONS_UPDATED = ownedChanged
handlers.AUCTION_OWNED_LIST_UPDATE = ownedChanged
handlers.AUCTION_HOUSE_SHOW = function() ownedRefusals = 0 end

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
    local s = claimSession()
    if s ~= nil then settleLetters(s) end
end

-- What this file has read of the character playing: a copy of each part's row count and
-- stamp (Introspect.lua publishes it).
BBB._seams.DashboardSessionState = function()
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

-- The pure codecs, for the suites' round-trip cases and their store planters.
BBB._seams.DashboardCodec = function()
    return {
        enc = enc, dec = dec, parseRollup = parseRollup, parseItems = parseItems,
        packRollup = packRollupFields, packItems = packItems,
        hours = ROLLUP_HOURS, days = ROLLUP_DAYS,
    }
end

do
    -- The event entry point; the frame below is its only caller. Scoped to this block,
    -- so it costs the main chunk no local.
    local function onEvent(event, ...)
        local handler = handlers[event]
        if handler == nil then return false end
        local ok = pcall(handler, ...)
        return ok
    end
    local create = _G.CreateFrame
    if type(create) == "function" then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and type(frame.RegisterEvent) == "function" then
            for _, event in ipairs(EVENTS) do pcall(frame.RegisterEvent, frame, event) end
            -- The item-data event only once the model meets a vendor figure unread.
            valueWatch.listen = function()
                valueWatch.listen = nil
                pcall(frame.RegisterEvent, frame, "GET_ITEM_INFO_RECEIVED")
            end
            if type(frame.SetScript) == "function" then
                pcall(frame.SetScript, frame, "OnEvent", function(_, event, ...)
                    onEvent(event, ...)
                end)
            end
        end
    end
end
