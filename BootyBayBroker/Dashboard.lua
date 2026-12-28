-- The dashboard's model, read by both UI/ViewDashboard.lua and `/bbb dashboard`: gold, profit and
-- item value across the account's characters. Other characters are read from two caches in
-- `db.global.dashboard`, `rollup` and `items`, because WoW loads each character's own file for that
-- character alone.

local _, BBB = ...

local HOUR = 3600
local DAY = 86400

-- The same windows as GoldSeries.lua, so a character read from its summary covers every range one
-- read live does.
local ROLLUP_HOURS = 168
local ROLLUP_DAYS = 90
-- The widest range the page offers.
local ROLLUP_ROW_SECONDS = 30 * DAY

local ROLLUP_VERSION = "1"
local ITEMS_VERSION = "1"

-- The gold series' mark for a bucket nobody read.
local function gapValue()
    local gap = BBB.GOLD_SERIES_GAP
    if type(gap) ~= "number" then return -1 end
    return gap
end

-- AppData.lua may lower a cap. It may never raise one past what the saved-file budget was measured
-- at.
local function capOf(name, shipped)
    local value = math.floor(BBB.StoredBound(BBB[name], shipped))
    if value < 1 or value > shipped then return shipped end
    return value
end

local function rollupCharacters() return capOf("DASHBOARD_ROLLUP_MAX_CHARACTERS", 50) end
local function rollupChars() return capOf("DASHBOARD_ROLLUP_MAX_CHARS", 8192) end
local function itemCharacters() return capOf("LOCAL_ITEMS_MAX_CHARACTERS", 50) end
local function itemChars() return capOf("LOCAL_ITEMS_MAX_CHARS", 65536) end

-- Each bounds a client answer that feeds a loop.
local MAX_PART_ROWS = 3000
local MAX_OWNED_ROWS = 500
local MAX_MAILS = 100
local MAX_ATTACHMENT_SLOTS = 16
local MAX_ITEM_ID = 2147483647
local MAX_COUNT = 10000000

-- ── Base-36 integers ────────────────────────────────────────────────────────
--
-- Decoded by hand: on the Windows client `tonumber(s, 36)` is 32 bits wide and cuts a balance off
-- at 429,496 gold.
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

-- Keeps empty fields, which `gmatch` would drop: a cell's position is its bucket.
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

-- The same for a reader that writes nothing under it: by the realm the character is known to be on
-- while the game does not confirm one (IdentityRepair.lua).
local function knownKey()
    local key = answer("KnownCharacterKey")
    if type(key) == "string" and key ~= "" then return key end
    return currentKey()
end

-- The auction house this client's prices are for, or nil where it cannot be named.
local function marketKey()
    local faction = answer("GetUploadFaction")
    if answer("GetUploadRegionKey") == nil or faction == nil then return nil end
    -- The key reads the faction again, and calls one the client does not name neutral.
    local key = answer("GetDataKey")
    if type(key) ~= "string" or key == "" or key:find("-Neutral", 1, true) and faction ~= "Neutral" then
        return nil
    end
    return key
end

local function localDay(at)
    local fn = BBB.LocalDayIndex
    if type(fn) ~= "function" then return math.floor(at / DAY) end
    local ok, index = pcall(fn, at)
    if ok and type(index) == "number" then return index end
    return math.floor(at / DAY)
end

-- Created only for a write, or every account file would gain an empty table.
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

-- The roster of characters, written only with the player's consent.
local function rosterTable()
    local db = BBB.db
    if type(db) ~= "table" then return nil end
    local ok, chars = pcall(function() return db.global.characters end)
    if not ok or type(chars) ~= "table" then return nil end
    return chars
end

local function keyParts(key)
    if type(key) ~= "string" then return nil, nil end
    local realm, name = key:match("^[^/]+/([^/]+)/(.+)$")
    return name, realm
end

-- A key's region token carries the ruleset ("HC-", "SoD-"). Era, SoD and Hardcore share one game
-- version, so only the token keeps their gold apart.
local function economyOf(key)
    if type(key) ~= "string" then return nil end
    return key:match("^([^/]+)/[^/]+/")
end

-- Gold never moves between game versions or region tokens.
local function inEconomy(key, version, mine, economy)
    return mine ~= nil and version == mine and economy ~= nil and economyOf(key) == economy
end

local function lastSeen(summaryAt, snapshotAt, entry)
    local at, snapshot = stampOf(summaryAt), stampOf(snapshotAt)
    local row = type(entry) == "table" and stampOf(entry.capturedAt) or nil
    if snapshot ~= nil and (at == nil or snapshot > at) then at = snapshot end
    if row ~= nil and (at == nil or row > at) then at = row end
    return at
end

-- What a character knew of itself at its last logout, the roll-up's last field:
-- `F:<class>,<level>,<A or H>,<1 or 0>,<skills>`. The fourth part is whether it knows Disenchant;
-- skills are `<line>.<rank>.<most>` joined by "/", or "-" for none. A part that could not be read
-- is empty, so unknown never reads as none.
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

-- Looks at what the character wrote of itself, then its snapshot's auction house
-- (`<region>/<realm>-<Faction>`), then its roster row.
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
local CHART_IDS = { gold = true, value = true }
-- An old stored setting may still hold these names.
local RETIRED_SCALE_RANGE = { hour = "1d", day = "30d" }

local function profileSection()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "dashboard")
    if ok and type(section) == "table" then return section end
    return nil
end

-- The player's own section, made where there is none; nil where the database holds no such table.
local function ownSection()
    local section = profileSection()
    if section ~= nil then return section end
    local db = BBB.db
    if type(db) ~= "table" or not pcall(function() db.profile.dashboard = {} end) then return nil end
    return profileSection()
end

--- Reads only: opening the page never writes a setting.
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

--- The one place that creates the stored section, so it exists only once the player has chosen
--- something.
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
    local section = ownSection()
    if section == nil then return false end
    section[field] = value
    if field == "range" then section.scale = nil end
    return true
end

-- ── The live session: this character's own readings ─────────────────────────
--
-- Keyed by character, because a relog without a /reload would otherwise carry one character's bank
-- into the next.
local session = { key = nil }

local parseItems -- defined with the item snapshot below

-- WHAT ANOTHER FILE KEEPS IN A CHARACTER'S SNAPSHOT, each a text of that file's own under its own
-- letter, which a reader that does not know it skips: the letters on their way to the character
-- (MailOnWay.lua), when its mail runs out (MailNotices.lua), what it is short of and what it needs
-- (OwnNeeds.lua), and what it bought and has not collected (Bought.lua, packed here); and how many slots
-- the stored bank answered for (bank.early). `ORDER` as they are written.
local notes = { LETTER = { onWay = "L", mailEnds = "X", short = "N", needs = "W", bought = "P", bankSlots = "T" },
    ORDER = { "onWay", "mailEnds", "short", "needs", "bought", "bankSlots" } }

function notes.read(packed, name)
    if type(packed) ~= "string" then return nil end
    return packed:match("|" .. notes.LETTER[name] .. ":([^|]+)")
end

-- A nil `text` removes the note.
function notes.put(packed, name, text)
    local kept = packed:gsub("|" .. notes.LETTER[name] .. ":[^|]*", "")
    return text ~= nil and kept .. "|" .. notes.LETTER[name] .. ":" .. text or kept
end

local function claimSession()
    local key = currentKey()
    if key == nil then return nil end
    if session.key == key then return session end
    answer("DashboardStartClean", key)
    session = { key = key, notes = {} }
    local map = storeMap("items", false)
    local packed = map and map[key]
    for _, name in ipairs(notes.ORDER) do session.notes[name] = notes.read(packed, name) end
    -- Before any mailbox is read here: what another character sent was sent by now.
    if session.notes.onWay ~= nil and serverNow() ~= nil then
        session.notes.onWay = answer("MailOnWaySettled", session.notes.onWay, nil, serverNow())
    end
    local stored = type(packed) == "string" and parseItems(packed) or nil
    if stored ~= nil then
        session.bags, session.bank = stored.parts.bags, stored.parts.bank
        session.auctions, session.away = stored.parts.auctions, stored.parts.away
        -- An older file has one list alone, of whichever house was read last: the goblins' ("n") is theirs.
        local first = session.away == nil and session.auctions ~= nil and session.auctions.rows[1] or nil
        if first ~= nil and (first[8] or ""):find("n", 1, true) then
            session.auctions, session.away = nil, session.auctions
        end
        session.mail = stored.parts.mail
        session.mailGold = stored.parts.mailGold
        session.sales = stored.sales
        session.disenchant, session.market = stored.disenchant, stored.market
    end
    return session
end

-- Whether the character knows Disenchant: the playing one by its spellbook, kept for its snapshot,
-- another by the snapshot it left.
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

-- Keeps only the numbers of the link: a name could hold one of the snapshot's separators.
local function copyLink(id, link)
    if type(link) ~= "string" or #link > 1024 then return nil end
    local item = link:match("item:([^|]+)")
    if item and #item <= 256 and item:match("^[%d:%-]+$") and tonumber(item:match("^%d+")) == id then
        return "item:" .. item
    end
end

-- The version an unbound copy's link names, of gear that comes in versions (ItemSuffixes.lua, so
-- WoW Forever alone), or nil. A bound copy's stands in the link it keeps.
local function copyVersion(id, link)
    if answer("ItemRollsSuffixes", id) ~= true then return nil end
    local _, suffix = answer("ItemVersionOfLink", BBB.PlainValue(link))
    return countOf(suffix, MAX_ITEM_ID)
end

-- A link with a bonus list, the thirteenth field its count: what a vendor pays rests on it.
local BONUS_LIST = "item:%d+" .. (":[^:|]*"):rep(11) .. ":[1-9]"

-- Answers true where it counted the slot. Inventory.lua feeds this counter too while it reads the
-- bank. Links and bound copies stay in the local snapshot and are never uploaded.
local function countSlot(byId, order, rawId, rawCount, isBound, noValue, rawLink)
    local id = itemIdOf(BBB.PlainValue(rawId))
    local count = countOf(BBB.PlainValue(rawCount), 10000)
    if not id or not count then return end
    if (not rawequal(isBound, nil) and BBB.PlainValue(isBound) == nil)
        or (not rawequal(noValue, nil) and BBB.PlainValue(noValue) == nil) then return end
    local bound = isBound == true
    local keep = type(BBB.HeldCopyRule) == "function" and BBB:HeldCopyRule()
    local suffix = not bound and copyVersion(id, rawLink) or nil
    local retailKey = BBB.Warband and BBB.Warband.version(id, rawLink) or nil
    -- An unbound copy's link stands for the session alone, where no version says what it is.
    local link = keep and copyLink(id, BBB.PlainValue(rawLink)) or nil
    if not bound and (suffix ~= nil or link == nil or not link:find(BONUS_LIST)) then link = nil end
    local unsold = keep and noValue == true or nil
    local key = id * 2 + (bound and 1 or 0)
    if link or unsold then key = key .. (unsold and "!" or ":") .. (link or "") end
    if suffix then key = key .. "~" .. suffix end
    if retailKey then key = key .. "~" .. retailKey end
    local row = byId[key]
    if row == nil then
        if #order >= MAX_PART_ROWS then return true end
        row = { id, 0, bound, link, unsold, suffix, retailKey = retailKey }
        byId[key] = row
        order[#order + 1] = row
    end
    row[2] = math.min(row[2] + count, MAX_COUNT)
    return true
end

function BBB:DashboardBankCounter()
    if type(self.HeldCopyRule) ~= "function" or not self:HeldCopyRule() then return nil end
    local rows, byId = {}, {}
    return rows, function(...) countSlot(byId, rows, ...) end
end

--- Keep `rows` as what the bank of the character playing held `at`, `slots` its width where the caller says it.
--- Answers whether they say anything new.
function BBB:DashboardStoreBank(rows, at, slots)
    local s = claimSession()
    if not s then return false end
    local previous = s.bank and s.bank.rows
    s.bank = { rows = rows, at = at }
    if slots ~= nil then s.notes.bankSlots = ("%d"):format(slots) end
    if not previous or #previous ~= #rows then return true end
    for i, row in ipairs(rows) do
        if previous[i].retailKey ~= row.retailKey then return true end
        for j = 1, 6 do
            if previous[i][j] ~= row[j] then return true end
        end
    end
    return false
end

-- The goods, how many slots answered beside them and whether the client left any of it unanswered.
local function walkContainers(list)
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.sizeOf) ~= "function"
        or type(containers.slotItem) ~= "function" then
        return nil
    end
    local byId, order, seen, unread = {}, {}, 0, false
    for _, bag in ipairs(list) do
        local slots = containers.sizeOf(bag)
        if slots == nil then unread, slots = true, 0 end
        seen = seen + slots
        for slot = 1, slots do
            local ok, rawId, rawCount, isBound, noValue, rawLink = pcall(containers.slotItem, bag, slot)
            unread = unread or not ok
            if ok and not countSlot(byId, order, rawId, rawCount, isBound, noValue, rawLink) then
                -- A slot that says anything holds something.
                unread = unread or type(rawId) ~= "nil" or type(rawCount) ~= "nil"
            end
        end
    end
    if seen == 0 or unread and #order == 0 then return nil end
    return order, seen, unread or nil
end

local function readBags()
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.carriedBags) ~= "function" then
        return nil
    end
    local ok, list = pcall(containers.carriedBags)
    if not ok or type(list) ~= "table" then return nil end
    local rows, _, partial = walkContainers(list)
    if rows == nil then return nil end
    return { at = serverNow(), rows = rows, partial = partial }
end

local function readBank()
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.bankContainersToScan) ~= "function" then
        return nil
    end
    local ok, list = pcall(containers.bankContainersToScan)
    if not ok or type(list) ~= "table" or #list == 0 then return nil end
    local rows, slots, partial = walkContainers(list)
    if rows == nil or partial then return nil end
    return { at = serverNow(), rows = rows }, slots
end

-- Sold listings are left out: that is money on its way, not an item.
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

-- The owner list answers only while this frame is open. Nil means it cannot be told, never that it
-- is shut.
local AUCTION_FRAMES = { "AuctionHouseFrame", "AuctionFrame" }

local function auctionHouseVisible()
    for _, name in ipairs(AUCTION_FRAMES) do
        local frame = _G[name]
        if type(frame) == "table" and type(frame.IsShown) == "function" then
            local ok, shown = pcall(frame.IsShown, frame)
            -- A secret answer reads as shut, so an empty list is refused rather than kept.
            if ok then return BBB.PlainValue(shown) and true or false end
        end
    end
    return nil
end

-- Whether the client has finished building the list. Where it cannot say, assume it has.
local function ownedResultsReady()
    local probe = auctionHouseMember("HasFullOwnedAuctionResults")
    if not probe then return true end
    local ok, full = pcall(probe)
    return (not ok) or full ~= false
end

-- A reading's `partial` says it may not be the whole list: the modern client still assembling it or leaving a row
-- out of its count, a legacy row whose item the client has not resolved (`hasAllInfo` false), or a batch short of the
-- server's total. The modern list comes through the reader every modern owned-list reader shares (OwnedAuctions.lua
-- ReadModernOwnedList). On Retail and WoW Forever a row also keeps when it ends, the version its item key names, its
-- auction number and its flags: "b" a bid on it, "n" not at the faction's house, "u" at one the addon cannot name.
-- Either reader answers second whether the client's list held any row, a sold one included, and the modern one third
-- which auctions it holds as sold.
-- `empty.at` is when the open house's list was first seen with nothing in it (BBB.AnswerStands).
local ownRow = { FIELDS = 8, empty = {} }

function ownRow.cells(row, a, at, neutral)
    if type(BBB.OwnedAuctionEndsAt) == "function" then
        local ok, endsAt = pcall(BBB.OwnedAuctionEndsAt, a, at)
        row[5] = ok and endsAt or nil
    end
    if BBB.Warband then row.retailKey = BBB.Warband.version(row[1], a.itemLink, a.itemKey) end
    local suffix = countOf(BBB.PlainValue(a.itemKey.itemSuffix), MAX_ITEM_ID)
    row[6], row[7] = suffix or 0, countOf(BBB.PlainValue(a.auctionID), SAFE - 1)
    row[8] = ((copperOf(BBB.PlainValue(a.bidAmount)) or 0) > 0 and "b" or "") .. (neutral and "n" or "")
end

-- By the row's own end where one was kept, else by its time-left band and when the list was read.
function ownRow.over(row, readAt, now)
    if row[5] ~= nil then return now ~= nil and row[5] <= now end
    if type(BBB.OwnedAuctionEnded) ~= "function" then return false end
    local ok, over = pcall(BBB.OwnedAuctionEnded, row[4], readAt, now)
    return ok and over == true
end

-- Of a character's `rows`, the ones that left since they were read, by what the addon heard while it
-- played (SaleNotices.lua SaleNoticesStanding): `{ [row] = "sold", "ended" or "cancelled" }`.
-- `packed`: the record another character left ("" for none), nil for the one playing.
function ownRow.gone(rows, packed)
    if BBB.FIRST_OPEN ~= true or packed == "" then return {} end
    local asked, back, out = {}, {}, {}
    for i, row in ipairs(rows) do
        asked[i] = { auctionId = row[7], endsAt = row[5] }
        back[asked[i]] = row
    end
    for asking, what in pairs(answer("SaleNoticesStanding", asked, packed) or {}) do
        if what ~= "some" then out[back[asking]] = what end
    end
    return out
end

-- ON WOW FOREVER THE PLAYER'S AUCTIONS ARE TWO LISTS, each with its own time: `auctions`, his faction's
-- house, and `away`, the goblins', since the game sends the open house's alone. Every other client has the
-- first. Every reader of them goes through ownRow.both, every reading through ownRow.file.

-- Which of the two the open house's auctions are in, or those of the one that shut last; nil for a house the
-- addon cannot name, until a list of that visit shows whose it is (`ownRow.shown`, by ownRow.file).
function ownRow.listNow()
    local elsewhere, goblins = answer("OwnListElsewhere")
    if BBB.FIRST_OPEN ~= true or elsewhere ~= true then return "auctions" end
    return goblins == true and "away" or ownRow.shown
end

--- Whether the player's auctions as the game listed them last are up at his faction's house, as they always are but on
--- WoW Forever. There a house the addon cannot name is his once a list of the visit held an auction he had at his own.
function BBB:OwnListAtHome()
    return ownRow.listNow() == "auctions"
end

-- Both as one reading, each row with when it was read (`at`), and the list each is of (`of`): dated as the newer
-- list, until ownRow.date has seen which of the rows are still up.
function ownRow.both(home, away)
    if home == nil or away == nil then return home or away end
    local rows, of = {}, {}
    for _, list in ipairs({ home, away }) do
        for _, row in ipairs(list.rows) do rows[#rows + 1], row.at, of[row] = row, list.at, list end
    end
    local newer = (home.at or 0) >= (away.at or 0) and home or away
    return { at = newer.at, rows = rows, partial = newer.partial, of = of }
end

-- The two together are as old as the older, and may be as short of the whole as either, of the lists with one of
-- `up`, the auctions still up: a house with nothing up ages nothing.
function ownRow.date(both, up)
    if both.of == nil or #up == 0 then return end
    both.at, both.partial = nil, nil
    for _, row in ipairs(up) do
        local list = both.of[row]
        both.at, both.partial = math.min(both.at or list.at or 0, list.at or 0), both.partial or list.partial
    end
end

-- Keep `reading` in the place of the list of the house it came from; an auction it holds stands in no other. A
-- house with no name is the one whose list holds one of its auctions. Where neither does, its own join the
-- goblins' list, marked "u", and leave it only by their number.
function ownRow.file(s, reading)
    local into, sent = ownRow.listNow(), {}
    for _, row in ipairs(reading.rows) do
        if row[7] ~= nil then sent[row[7]] = true end
    end
    -- What a list holds beside the reading's auctions, or of that what a house with no name sent; nothing that
    -- ended a letter's life ago.
    local oldest = (reading.at or 0) - 30 * DAY
    local function beside(list, unnamed)
        local rows = {}
        for _, row in ipairs(list and list.rows or {}) do
            if not (row[7] ~= nil and sent[row[7]]) and (row[5] or oldest) >= oldest
                and (not unnamed or (row[8] or ""):find("u", 1, true)) then
                rows[#rows + 1] = row
            end
        end
        return rows
    end
    local home, held = s.auctions, s.away
    for part, list in pairs(into == nil and { auctions = home, away = held } or {}) do
        for _, row in ipairs(list.rows) do
            if row[7] ~= nil and sent[row[7]] and not (row[8] or ""):find("u", 1, true) then into = part end
        end
    end
    ownRow.shown = into
    local homeRows, rows, at = beside(home), beside(held, into == "away"), held and held.at
    if into == "auctions" then
        for _, row in ipairs(reading.rows) do row[8] = row[8] and row[8]:gsub("n", "") end
        s.auctions = reading
        if held ~= nil then s.away = { at = at, rows = rows, partial = held.partial } end
        return
    end
    if home ~= nil then s.auctions = { at = home.at, rows = homeRows, partial = home.partial } end
    if into == nil and next(sent) == nil then return end
    if into == "away" or #rows == 0 then at = reading.at end
    for _, row in ipairs(reading.rows) do
        if into == nil then row[8] = (row[8] or "") .. "u" end
        if into ~= nil or row[7] ~= nil then rows[#rows + 1] = row end
    end
    s.away = { at = at, rows = rows, partial = into == nil and held ~= nil and held.partial or reading.partial }
end

-- The stored list of the open house (nil for none), its rows but for what the addon heard leave, and how many of those
-- can still be up.
function ownRow.standing(s)
    local into, rows, up = ownRow.listNow(), {}, 0
    local list, now = into ~= nil and s[into] or nil, serverNow()
    local gone = list ~= nil and ownRow.gone(list.rows) or nil
    for _, row in ipairs(list ~= nil and list.rows or {}) do
        if gone[row] == nil then
            rows[#rows + 1] = row
            if not ownRow.over(row, list.at, now) then up = up + 1 end
        end
    end
    return list, rows, up
end

--- How many that is, for OwnedAuctions.lua, which keeps no list itself without the characters grant.
function BBB:DashboardOwnUp()
    local s = claimSession()
    return s ~= nil and select(3, ownRow.standing(s)) or 0
end

-- The house can list an auction seconds after the game announced it, so a list without it is short, not proof that it
-- is gone (OwnedAuctions.lua `created`). Its stored row joins the reading; one with no row leaves the reading partial.
-- `sold`: the auctions the list holds as sold, which the reading leaves out.
function ownRow.announced(s, reading, sold)
    if BBB.FIRST_OPEN ~= true or sold == nil then return end
    local state, into, missing = answer("OwnedAuctionsState"), ownRow.listNow(), {}
    local stored = s[into or "away"]
    for id in pairs(type(state) == "table" and type(state.created) == "table" and state.created or {}) do
        if not sold[id] then missing[id] = true end
    end
    for _, row in ipairs(reading.rows) do
        if row[7] ~= nil then missing[row[7]] = nil end
    end
    if next(missing) == nil then return end
    for _, row in ipairs(stored ~= nil and stored.rows or {}) do
        if row[7] ~= nil and missing[row[7]] and #reading.rows < MAX_OWNED_ROWS then
            missing[row[7]] = nil
            -- What stands at a house with no name stays there without it (ownRow.file).
            if into ~= nil then row.at, reading.rows[#reading.rows + 1] = nil, row end
        end
    end
    if next(missing) ~= nil then reading.partial = true end
end

local function readOwnedModern()
    if type(BBB.ReadModernOwnedList) ~= "function" then return nil end
    local ready = ownedResultsReady()
    local ok, list, _, complete = pcall(BBB.ReadModernOwnedList, MAX_OWNED_ROWS)
    if not ok or type(list) ~= "table" then return nil end
    local rows, at, cut, sold = {}, serverNow(), false, {}
    local neutral = BBB.FIRST_OPEN == true and answer("OwnListElsewhere") == true
    for _, raw in ipairs(list) do
        local a = BBB.PlainValue(raw)
        if a == nil or (type(a) == "table" and type(a.status) ~= "nil" and BBB.PlainValue(a.status) == nil) then
            cut = true
        elseif type(a) == "table" and tonumber(BBB.PlainValue(a.status)) == 1 then
            sold[countOf(BBB.PlainValue(a.auctionID), SAFE - 1) or 0] = true
        elseif type(a) == "table" then
            local itemKey = BBB.PlainValue(a.itemKey)
            local id = type(itemKey) == "table" and itemIdOf(BBB.PlainValue(itemKey.itemID)) or nil
            local qty = countOf(BBB.PlainValue(a.quantity))
            if id and qty then
                if #rows >= MAX_OWNED_ROWS then
                    cut = true
                    break
                end
                local band = nil
                if type(BBB.OwnedAuctionTimeLeftBand) == "function" then
                    local fine, value = pcall(BBB.OwnedAuctionTimeLeftBand, a)
                    if fine then band = tonumber(value) end
                end
                -- The client's figure is per unit; this is the stack total.
                local total = 0
                if type(BBB.OwnedAuctionStackTotal) == "function" then
                    local fine, value = pcall(BBB.OwnedAuctionStackTotal, a, qty)
                    if fine then total = copperOf(value) or 0 else cut = true end
                end
                local row = { id, qty, total, band or 0 }
                if BBB.FIRST_OPEN == true then ownRow.cells(row, a, at, neutral) end
                rows[#rows + 1] = row
            else
                cut = true
            end
        end
    end
    return { at = at, rows = rows, partial = not ready or complete ~= true or cut or nil }, #list > 0, sold
end

local function readOwnedLegacy()
    local ok, num, total = BBB.ClientCallAll(_G.GetNumAuctionItems, "owner")
    num = ok and tonumber(num) or nil
    if num == nil or num ~= num or num < 0 then return nil end
    num = math.floor(num)
    local walk = math.min(num, 4 * MAX_OWNED_ROWS)
    local partial = (tonumber(total) or num) > num or num > walk
    local rows = {}
    for i = 1, walk do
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
                if #rows >= MAX_OWNED_ROWS then
                    partial = true
                    break
                end
                local band = 0
                local timed, left = BBB.ClientCallAll(_G.GetAuctionItemTimeLeft, "owner", i)
                if timed and tonumber(left) then band = math.floor(tonumber(left)) end
                rows[#rows + 1] = { id, qty, copperOf(buyout) or 0, band }
            end
        end
    end
    return { at = serverNow(), rows = rows, partial = partial or nil }, num > 0
end

local function readOwned()
    local api = ownedApi()
    if api == "modern" then return readOwnedModern() end
    if api == "legacy" then return readOwnedLegacy() end
    return nil
end

-- A mail with a COD charge is not the player's until paid, so neither its items nor its money
-- count. Read only on `MAIL_INBOX_UPDATE`: before the server answers, the client reports no mail at
-- all.
local function inboxItemId(index, slot, rawId)
    local id = itemIdOf(rawId)
    if id then return id end
    local ok, link = BBB.ClientCallAll(_G.GetInboxItemLink, index, slot)
    link = BBB.PlainValue(link)
    if not ok or type(link) ~= "string" then return nil end
    return itemIdOf(link:match("item:(%d+)"))
end

local function readMailbox()
    local ok, num, total = BBB.ClientCallAll(_G.GetInboxNumItems)
    num = ok and tonumber(BBB.PlainValue(num)) or nil
    if num == nil or num ~= num or num < 0 then return nil end
    num = math.floor(num)
    -- A secret total counts as none.
    local truncated = (tonumber(BBB.PlainValue(total)) or num) > num or num > MAX_MAILS
    num = math.min(num, MAX_MAILS)
    local slots = tonumber(_G.ATTACHMENTS_MAX_RECEIVE) or MAX_ATTACHMENT_SLOTS
    if slots ~= slots or slots < 1 then slots = MAX_ATTACHMENT_SLOTS end
    slots = math.min(math.floor(slots), MAX_ATTACHMENT_SLOTS)
    local byId, rows, money = {}, {}, 0
    for i = 1, num do
        local fine, silent, _, _, sender, subject, rawMoney, cod, daysLeft, itemCount = BBB.InboxHeader(i)
        local charge = tonumber((BBB.PlainValue(cod))) or (cod == nil and 0 or nil)
        local copper = copperOf(BBB.PlainValue(rawMoney)) or (rawMoney == nil and 0 or nil)
        truncated = truncated or silent
        if not fine or charge == nil or copper == nil then
            truncated = true
        elseif charge <= 0 then
            money = money + copper
            -- A header with no item count is a mail with nothing attached.
            local spoke = sender ~= nil or subject ~= nil or rawMoney ~= nil or cod ~= nil
                or daysLeft ~= nil
            local want = tonumber(BBB.PlainValue(itemCount))
            if want == nil then want = (itemCount == nil and spoke) and 0 or slots end
            local seen = 0
            for slot = 1, slots do
                if seen >= want then break end
                local got, name, rawId, _, count, _, _, isCurrency =
                    BBB.ClientCallAll(_G.GetInboxItem, i, slot)
                if got and (name ~= nil or rawId ~= nil) then
                    seen = seen + 1
                    -- A currency is answered like an item, with its own number in the id's place.
                    local currency = BBB.PlainValue(isCurrency)
                    local id = not currency and inboxItemId(i, slot, BBB.PlainValue(rawId)) or nil
                    local n = countOf(BBB.PlainValue(count))
                    if not currency and (id == nil or n == nil) then truncated = true end
                    if id and n then
                        local retailKey
                        if BBB.Warband and BBB.RetailRequiresVariant(id) then
                            retailKey = BBB.Warband.version(id, BBB.ClientCall(_G.GetInboxItemLink, i, slot))
                        end
                        local row = byId[retailKey or id]
                        if row == nil and #rows < MAX_PART_ROWS then
                            row = { id, 0, retailKey = retailKey }
                            byId[retailKey or id] = row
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

-- The part letters, in the order they are written. A reader that predates `away` skips it.
local PART_LETTERS = { bags = "B", bank = "K", auctions = "A", away = "O", mail = "M", mailGold = "G" }
local PART_BY_LETTER = { B = "bags", K = "bank", A = "auctions", O = "away", M = "mail", G = "mailGold" }
local PART_ORDER = { "bags", "bank", "auctions", "away", "mail", "mailGold" }

local function packRow(part, row)
    if part == "auctions" or part == "away" then
        local cell = enc(row[1]) .. "," .. enc(row[2]) .. "," .. enc(row[3]) .. "," .. enc(row[4] or 0)
        -- Older builds read only the first four fields, so new ones go after them.
        if row[7] == nil then return cell end
        return cell .. "," .. enc(row[5]) .. "," .. enc(row[6]) .. "," .. enc(row[7]) .. ","
            .. (row[8] or "") .. (row.retailKey and "," .. row.retailKey or "")
    elseif part == "mail" then
        return enc(row[1]) .. "," .. enc(row[2]) .. (row.retailKey and "," .. row.retailKey or "")
    end
    if row.retailKey then
        return table.concat({ enc(row[1]), enc(row[2]), row[3] and "1" or "",
            row[3] and copyLink(row[1], row[4]) or "", row[5] and "1" or "", row.retailKey }, ",")
    end
    local cell = enc(row[1]) .. "," .. enc(row[2]) .. (row[3] and ",1" or "")
    if row[3] and (row[4] or row[5]) then
        return cell .. "," .. (copyLink(row[1], row[4]) or "") .. (row[5] and ",1" or "")
    end
    -- In the link's place, which a reader that predates it leaves on an unbound copy.
    if not row[3] and (row[5] or row[6]) then
        return cell .. ",," .. (row[6] and enc(row[6]) or "") .. (row[5] and ",1" or "")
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

-- The auction house the snapshot was priced at: "D:<data key>". An older reader skips a letter it
-- does not know.
local MARKET_LETTER = "D"
-- SaleNotices.lua's own record, "S:<payload>". Written last, and only where it fits.
local SALES_LETTER = "S"
-- Whether the character knows Disenchant: "E:1", "E:0", or absent where unknown.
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
                if part == "auctions" or part == "away" then
                    rows[#rows + 1] = { id, count, copperOf(dec(f[3])) or 0, dec(f[4]) or 0,
                        dec(f[5]), dec(f[6]), dec(f[7]), f[8] }
                elseif part == "mail" then
                    rows[#rows + 1] = { id, count }
                else
                    local bound = f[3] == "1"
                    rows[#rows + 1] = { id, count, bound, bound and copyLink(id, f[4]) or nil,
                        f[5] == "1" or nil, not bound and countOf(dec(f[4]), MAX_ITEM_ID) or nil }
                end
                if BBB.Warband then
                    local column = (part == "auctions" or part == "away") and 9 or part == "mail" and 3 or 6
                    rows[#rows].retailKey = BBB.Warband.checkedKey(id, f[column])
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
        elseif head == notes.LETTER.bought then
            out.bought = notes.unpackBought(payload)
        else
            local part = head and PART_BY_LETTER[head:sub(1, 1)] or nil
            if part then out.parts[part] = unpackPart(part, head, payload) end
        end
    end
    return out
end

-- What a character bought and has not collected, `{ itemId, units, at }` each, `at` its oldest purchase's:
-- "<item>,<units>,<at>;...", nil for nothing.
function notes.packBought(list)
    local cells = {}
    for i, row in ipairs(list) do cells[i] = enc(row[1]) .. "," .. enc(row[2]) .. "," .. enc(row[3]) end
    return #cells > 0 and table.concat(cells, ";") or nil
end

function notes.unpackBought(text)
    local out = {}
    for _, cell in ipairs(split(text, ";")) do
        local f = split(cell, ",")
        local id, units, at = itemIdOf(dec(f[1])), countOf(dec(f[2])), stampOf(dec(f[3]))
        if id and units and at then out[#out + 1] = { id, units, at } end
    end
    return out
end

-- Drops the characters written longest ago, never `keep`.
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

-- The item value sampler's state: a sample armed by an item reading that moved, and prices
-- that moved since the last one (its arm and its sample are set with the events below).
-- `owed` the ids the last model asked the client to load and has not heard of, `came` whether one of them
-- came since the page was told, `told` those an item-data arrival repainted for this session, `waited` how
-- many samples in a row were put off for a vendor figure still unread, `listen` set by the event frame below.
local valueWatch = { armed = false, items = false, repriced = false, owed = {}, came = false, told = {}, waited = 0 }

local function notifyItems()
    if valueWatch.arm ~= nil then valueWatch.arm() end
    if type(BBB.NotifyDashboardItems) == "function" then
        pcall(BBB.NotifyDashboardItems, BBB)
    end
end

-- By this file or by the consented collector, whichever was later.
local function mailReadAt(c)
    local own = c.current and claimSession() or (c.items and c.items.parts) or {}
    local entry = type(c.roster) == "table" and c.roster or {}
    local at = nil
    for _, reading in ipairs({ own.mail or {}, own.mailGold or {}, { at = entry.mailGoldAt },
        type(entry.mail) == "table" and entry.mail or {} }) do
        local stamp = stampOf(reading.at)
        if stamp ~= nil and (at == nil or stamp > at) and BBB:HasPassed(stamp) then at = stamp end
    end
    return at
end

-- Letters that the last mailbox reading covers are no longer on their way.
local function settleLetters(s)
    if s.notes.onWay == nil then return end
    local roster = rosterTable()
    s.notes.onWay = answer("MailOnWaySettled", s.notes.onWay,
        mailReadAt({ key = s.key, current = true, roster = roster and roster[s.key] }), serverNow())
end

-- And where its gold came from and went (GoldSources.lua).
notes.LETTER.gold, notes.ORDER[#notes.ORDER + 1] = "C", "gold"

function BBB:DashboardNote(key, name)
    if notes.LETTER[name] == nil then return nil end
    if key == currentKey() then
        local s = claimSession()
        return s and s.notes[name] or nil
    end
    local map = storeMap("items", false)
    return notes.read(map and map[key], name)
end

--- A nil `text` removes the note. When the character was last seen does not change. Answers whether
--- anything did.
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

function BBB:DashboardMailReadAt(key)
    if type(key) ~= "string" then return nil end
    local items, roster = storeMap("items", false), rosterTable()
    local current = key == currentKey()
    return mailReadAt({ key = key, current = current, roster = roster and roster[key],
        items = not current and items and parseItems(items[key]) or nil })
end

local function writeItems()
    local s = claimSession()
    if s == nil then return false end
    if type(BBB.GoldSourcesNote) == "function" then s.notes.gold = answer("GoldSourcesNote") end
    local bags = readBags()
    if bags ~= nil then s.bags = bags end
    settleLetters(s)
    if type(BBB.OwnShortNote) == "function" then s.notes.short, s.notes.needs = answer("OwnShortNote") end
    s.notes.bought = notes.packBought(notes.boughtBy({ current = true }))
    local parts = { bags = s.bags, bank = s.bank, auctions = s.auctions, away = s.away, mail = s.mail,
        mailGold = s.mailGold, notes = s.notes }
    local sales = answer("SaleNoticesPacked")
    if type(sales) == "string" then
        parts.sales = sales
        s.sales = sales
    end
    -- The gold's sources stand beside a reading, never in its place.
    local any = parts.sales ~= nil
    for name in pairs(s.notes) do
        if name ~= "gold" then any = true end
    end
    for _, part in ipairs(PART_ORDER) do
        if parts[part] ~= nil then any = true end
    end
    if not any then
        -- Nothing was read this session, so keep the earlier snapshot, but drop the notes this
        -- session let go of.
        local map = storeMap("items", false)
        local packed = map and map[s.key]
        if type(packed) ~= "string" or packed:match("^([^|]*)|") ~= ITEMS_VERSION then return false end
        for _, name in ipairs(notes.ORDER) do packed = notes.put(packed, name, s.notes[name]) end
        map[s.key] = packed
        return true
    end
    -- Another character's page may price these items only at the same auction house.
    s.market = marketKey() or s.market
    parts.market = s.market
    -- If the spellbook cannot be read at logout, the session's last answer stands.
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

-- What a row of the ledger is to the cards. `KIND`: the trades, by who with; the names of the auction
-- house's are those its letters use.
local traded = { KIND = {
    sale_invoice_observed = "house", purchase_observed = "house", sale_invoice_recovered = "house",
    vendor_sale_observed = "merchant", vendor_purchase_observed = "merchant",
} }

function traded.sale(row)
    return (row.kind == "sale_invoice_observed" and not row.buyer)
        or (row.kind == "sale_invoice_recovered" and not row.buyer)
        or row.kind == "vendor_sale_observed"
end

function traded.purchase(row)
    return (row.kind == "sale_invoice_observed" and row.buyer)
        or (row.kind == "sale_invoice_recovered" and row.buyer)
        or row.kind == "purchase_observed" or row.kind == "vendor_purchase_observed"
end

-- What an auction cost beside its sale: a sale's letter brings a deposit back that a post had paid.
function traded.cost(row)
    return row.kind == "post_observed" or row.kind == "cancel_observed"
end

-- `n` such rows more in `into`: how many sales and purchases there were, and how many of the sales at the
-- auction house.
function traded.count(into, row, n)
    if traded.purchase(row) then
        into.bought = (into.bought or 0) + n
    elseif traded.sale(row) then
        into.sold = (into.sold or 0) + n
        if traded.KIND[row.kind] == "house" then into.house = (into.house or 0) + n end
    end
end

-- A seller's and a buyer's invoice are the same kind with opposite money, hence two letters. A craft and a
-- letter sent are on no card, so they have none.
local KIND_CODE = {
    sale_invoice_observed = "s", purchase_observed = "p", post_observed = "P",
    cancel_observed = "c", vendor_sale_observed = "v", vendor_purchase_observed = "w",
    sale_invoice_recovered = "r",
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

-- The id of a row's item. A mailbox sale names its item without one, so it takes the id another of `rows` gives
-- that name. A name with two ids (Retail's quality tiers) gives none.
function traded.idsByName(rows)
    local ids = {}
    for _, row in ipairs(rows) do
        if row.itemId ~= nil and type(row.itemName) == "string" then
            local held = ids[row.itemName]
            if held == nil then
                ids[row.itemName] = row.itemId
            elseif held ~= row.itemId then
                ids[row.itemName] = false
            end
        end
    end
    return function(row)
        if row.itemId == nil and row.itemName ~= nil then return ids[row.itemName] or nil end
        return row.itemId
    end
end

-- Without what a dead Hardcore character traded, whose file this one took over (Ledger.lua).
local function ledgerRows()
    local summary = answer("LedgerSummary", { living = true })
    if type(summary) ~= "table" or type(summary.rows) ~= "table" then return nil end
    return summary
end

-- Why the ledger records nothing here, or nil where it does. Without a reason, a zero would read as
-- "nothing was sold".
local function ledgerNotRecording()
    if type(BBB.LedgerSummary) ~= "function" then return "unreadable" end
    if BBB.LEDGER_ENABLED == false then return "off" end
    return nil
end

-- "u" is of a version that recorded nothing without the desktop app: the character's next play brings its figures.
local LEDGER_CODE = { unreadable = "x", off = "o" }
local CODE_LEDGER = { x = "unreadable", o = "off", u = "unplayed" }

-- Absolute bucket index to balance, then index to whether that balance is the purse alone, with the
-- mailbox unknown.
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

-- The newer of this file's reading and the roster's. The second answer says that part of the
-- mailbox is missing.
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

function BBB:DashboardStoredSales()
    local s = claimSession()
    return s and s.sales or nil
end

function BBB:DashboardMailGold()
    local key = currentKey()
    if key == nil then return nil, nil end
    return knownMailGold(key)
end

-- Only a whole mailbox counts: gold plus part of the mail is a wrong balance.
local function countedMail(key)
    local copper, partial = knownMailGold(key)
    if partial then return nil end
    return copper
end

-- A cell's first four fields always stand, and of the rest what comes before the last one filled.
local function packCells(cells, first, last)
    local out = {}
    local function some(n) return (n or 0) ~= 0 and enc(n) or "" end
    for index = first, last do
        local c = cells[index]
        if c == nil then
            out[#out + 1] = ",,,"
        else
            local fields = { c.g and enc(c.g) or "", some(c.s), some(c.b), some(c.f), c.m and "1" or "",
                c.v ~= nil and enc(c.v) or "", some(c.sold), some(c.bought), some(c.house) }
            for i = #fields, 5, -1 do
                if fields[i] ~= "" then break end
                fields[i] = nil
            end
            out[#out + 1] = table.concat(fields, ",")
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

-- `teardown`: the world is being left, when the client can answer 0 for the gold.
local function liveGold(teardown)
    local copper, at = answer("LocalGoldNow", teardown)
    return copperOf(copper), stampOf(at)
end

local function textField(value)
    if type(value) ~= "string" then return "" end
    return (value:gsub("[|;]", ""))
end

-- A roll-up as one string. Each bucket is `{ g, s, b, f, m, v, sold, bought, house }`: closing gold, sold,
-- bought, fees, whether that gold is the purse alone, closing item value, how many sales and purchases, and how
-- many of the sales at the auction house. `r.alone` says the same of `r.gold` as `m`, and is nil for a summary
-- that does not say. The field "v" marks the balance as a checked read (`teardownZero`). `r.short`: trades are
-- missing among the rows. Nil when the buckets alone overfill the cap.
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
    -- The buckets are always complete, so only the rows are cut to fit, the last of them first. The "1"
    -- field says that a trade is not among them.
    local budget = rollupChars() - #head - #tail - 8
    local cells, used, cut, names, named = {}, 0, r.short == true, {}, {}
    for _, row in ipairs(r.rows or {}) do
        local code = rowCode(row)
        if code then
            local cell = enc(row.at) .. "," .. code .. "," .. enc(row.itemId or 0) .. ","
                .. enc(row.qty or 0) .. "," .. enc(row.signedNet or 0)
            -- A row with no item id carries its name last; everything after the fifth comma is the
            -- name.
            local id, name = row.itemId, textField(row.itemName)
            if id == nil and name ~= "" then cell = cell .. "," .. name end
            if used + #cell + 1 > budget then
                cut = cut or traded.KIND[row.kind] ~= nil
                break
            end
            cells[#cells + 1] = cell
            used = used + #cell + 1
            if id ~= nil and name ~= "" and traded.KIND[row.kind] == "house" and not named[id] then
                named[id], names[#names + 1] = true, { cell = #cells, name = name }
            end
        end
    end
    -- And an item with an id once, in the room that is left: a third character's letters may name it without one.
    for _, each in ipairs(names) do
        if used + #each.name + 1 <= budget then
            cells[each.cell], used = cells[each.cell] .. "," .. each.name, used + #each.name + 1
        end
    end
    local packed = head .. "|" .. table.concat(cells, ";") .. "|" .. (cut and "1" or "") .. tail
    if #packed > rollupChars() then
        -- Too long even with no rows: drop the days and keep the hours.
        fields[10] = ""
        packed = table.concat(fields, "|") .. "||1" .. tail
        if #packed > rollupChars() then return nil end
    end
    return packed
end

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
        -- No trusted live balance: use the newest recorded one.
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

    -- `count` rows of one bucket that `row` sums into it.
    local function enter(cells, index, first, last, row, count)
        if index < first or index > last then return end
        local c = cellAt(cells, index)
        c.s, c.b, c.f = (c.s or 0) + (tonumber(row.sale) or 0), (c.b or 0) + (tonumber(row.purchase) or 0),
            (c.f or 0) + (tonumber(row.cost) or 0)
        traded.count(c, row, count)
    end
    -- `costs`: one an item and hour, or day where no range counts that by the hour.
    local rows, costs, short = {}, {}, false
    local notRecording = ledgerNotRecording()
    local summary = notRecording == nil and ledgerRows() or nil
    if notRecording == nil and summary == nil then notRecording = "unreadable" end
    if summary ~= nil then
        local idOf = traded.idsByName(summary.rows)
        for _, row in ipairs(answer("LedgerGone", "hour") or {}) do
            enter(hours, row.index, hourFirst, hourLast, row, row.count)
        end
        for _, row in ipairs(answer("LedgerGone", "day") or {}) do
            enter(days, row.index, dayFirst, dayLast, row, row.count)
            short = short or traded.KIND[row.kind] ~= nil and row.index > dayLast - ROLLUP_ROW_SECONDS / DAY
        end
        for _, row in ipairs(summary.rows) do
            local at = stampOf(row.at)
            if at ~= nil then
                local h = math.floor(at / HOUR)
                local d = localDay(at)
                enter(hours, h, hourFirst, hourLast, row, 1)
                enter(days, d, dayFirst, dayLast, row, 1)
                if at >= now - ROLLUP_ROW_SECONDS and rowCode(row) then
                    local kept = { at = at, kind = row.kind, buyer = row.buyer, itemId = idOf(row),
                        itemName = row.itemName, qty = row.qty, signedNet = row.signedNet }
                    local good = kept.itemId or kept.itemName
                    if not traded.cost(row) then
                        rows[#rows + 1] = kept
                    elseif good ~= nil and row.signedNet ~= 0 then
                        local cell = ("%s/%d/%s"):format(h >= hourFirst and h or "", d, tostring(good))
                        local held = costs[cell]
                        costs[cell] = held or kept
                        if held then
                            held.at, held.signedNet = math.max(held.at, at), held.signedNet + row.signedNet
                        end
                    end
                end
            end
        end
    end
    -- The newest first, and what auctions cost in the room the trades leave.
    for _, row in pairs(costs) do rows[#rows + 1] = row end
    table.sort(rows, function(a, b)
        if traded.cost(a) ~= traded.cost(b) then return traded.cost(b) end
        if a.at ~= b.at then return a.at > b.at end
        return tostring(a.itemId or a.itemName) < tostring(b.itemId or b.itemName)
    end)

    local name = answer("GetPlayerName") or select(1, keyParts(key))
    local realm = answer("GetDisplayRealmName") or select(2, keyParts(key))
    return packRollupFields({
        gv = gameVersion(), at = now, gold = gold, mail = mail, goldAt = goldAt, alone = alone,
        lastHour = hourLast, lastDay = dayLast, hours = hours, days = days, rows = rows,
        name = name, realm = realm, ledger = notRecording, facts = answer("OwnCharacterFacts"), short = short,
    })
end

-- Its second answer: whether any cell says how many trades there were.
local function parseCells(text, last)
    local out, counted = {}, false
    if type(text) ~= "string" or text == "" or last == nil then return out, counted end
    local cells = split(text, ";")
    local first = last - #cells + 1
    for i, cell in ipairs(cells) do
        if cell ~= ",,," then
            local f = split(cell, ",")
            local c = { g = copperOf(dec(f[1])), s = dec(f[2]) or 0, b = dec(f[3]) or 0,
                f = dec(f[4]) or 0, m = f[5] == "1" or nil, v = copperOf(dec(f[6])),
                sold = countOf(dec(f[7])), bought = countOf(dec(f[8])), house = countOf(dec(f[9])) }
            out[first + i - 1], counted = c, counted or c.sold ~= nil or c.bought ~= nil
        end
    end
    return out, counted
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
        -- Absent on an older summary, whose ledger did record.
        ledger = CODE_LEDGER[f[15] or ""],
        vouched = f[17] == "v",
        facts = facts.parse(f[18]),
    }
    -- Absent on an older summary: whether mail was counted is unknown.
    if f[16] == "u" then out.alone = true elseif f[16] == "w" then out.alone = false end
    local byHour, byDay
    out.hours, byHour = parseCells(f[9], out.lastHour)
    out.days, byDay = parseCells(f[10], out.lastDay)
    -- An older version's says only by its rows how many trades there were.
    out.counted = byHour or byDay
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

--- `teardown` when the world is being left. Answers whether the roll-up was written.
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

-- Parsed again only when the stored string changes. Shared: read only.
local rollupCache, itemsCache = {}, {}

local function cachedParse(cache, key, packed, parse)
    local held = cache[key]
    if held ~= nil and held.packed == packed then return held.parsed end
    local parsed = parse(packed)
    cache[key] = { packed = packed, parsed = parsed }
    return parsed
end

-- Once WoW Forever says the realm is Hardcore, removes what this character stored under its normal
-- key, or its gold and items would count in the normal economy on the other characters' pages.
function BBB:RetractRulesetDashboard()
    local key = answer("KeyBeforeHardcore")
    if not key then return end
    self:DropDashboardCharacter(key)
    answer("DropCooldowns", key)
    answer("DropKnownRecipes", key)
    answer("ForgetGearRecord", key)
    answer("MoveGoldSeries", key, knownKey())
end

local characterGold

local function newestOtherReading(cells, closing)
    local newest = nil
    for index, cell in pairs(cells) do
        if cell.g ~= nil and index ~= closing and (newest == nil or index > newest) then
            newest = index
        end
    end
    return newest
end

-- As the world is left `GetMoney` can answer 0, and older summaries stored that 0 unchecked. It is
-- taken as false where the roster holds a positive balance at least as new as every other reading
-- in the summary.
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

-- Every character of the running economy that the player has not forgotten. `place` is what the
-- characters of one side share: on WoW Forever ruleset and faction, because its inner realm names
-- mean nothing to a player, elsewhere the realm.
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
    -- A key spells a realm without spaces. Show the client's own spelling where any record has it.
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
        -- A snapshot does not say its game version, so it joins only a character another store has
        -- placed here.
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
    -- The playing character first, then the richest by the balance shown.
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

--- For the scope picker, in the order of the Characters table. `gold` is nil where no balance is
--- known.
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

-- A summary's first and last fields, a snapshot's first, and of a snapshot what became of its
-- auctions, kept while the string is unchanged: one question can ask after every character, and
-- reading each whole would cost a frame.
local heads = { rollup = {}, items = {}, auctions = {}, FRONT = 256, BACK = 400 }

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

-- `{ parts = { auctions, away, mail, mailGold }, sales }`: the mailbox's two parts by their times alone.
function heads.readAuctions(packed)
    if packed:match("^([^|]*)|") ~= ITEMS_VERSION then return nil end
    local function listed(part)
        local head, payload = packed:match("|(" .. PART_LETTERS[part] .. "[^:|]*):([^|]*)")
        return head and unpackPart(part, head, payload) or nil
    end
    local function readAt(part)
        local at = packed:match("|" .. PART_LETTERS[part] .. "([^:|~]*)")
        return at and { at = dec(at) } or nil
    end
    return { parts = { auctions = listed("auctions"), away = listed("away"),
        mail = readAt("mail"), mailGold = readAt("mailGold") },
        sales = packed:match("|" .. SALES_LETTER .. ":([^|]+)") }
end

function heads.of(cache, key, packed, read)
    if type(packed) ~= "string" then return nil end
    return cachedParse(cache, key, packed, read)
end

function BBB:DropDashboardCharacter(key)
    for _, name in ipairs({ "rollup", "items" }) do
        local map = storeMap(name, false)
        if map ~= nil then map[key] = nil end
    end
    for _, cache in ipairs({ rollupCache, itemsCache, heads.rollup, heads.items, heads.auctions }) do
        cache[key] = nil
    end
end

-- The key cleaned this session. A record that still proves the deleted character must not take what
-- the new one has learnt since.
local cleaned = nil

--- Where the character playing was made again under a deleted one's name, drops what only that one held
--- or knew: its items, recipes, cooldowns, marks and purchases on the way. Its gold history and trades
--- stay, being the player's own. The roll-up names the last one played under the key. Answers whether
--- it dropped anything.
function BBB:DashboardStartClean(key)
    if cleaned == key then return false end
    local _, _, class = BBB.ClientCallAll(_G.UnitClass, "player")
    local before = self:DashboardKnownCharacter(key, key)
    if not BBB.CharacterRecordRecreated(before, (BBB.PlainValue(BBB.ClientCall(_G.UnitLevel, "player"))),
        (BBB.PlainValue(class))) then return false end
    cleaned = key
    for _, name in ipairs({ "DropDashboardCharacter", "DropKnownRecipes", "DropCooldowns", "ForgetHouseMarks",
        "BoughtForget" }) do
        answer(name, key)
    end
    -- The record the desktop app reads is replaced there, which its next capture would do only later.
    answer("EnsureCharacterEntry", true)
    return true
end

-- What the account's stores say of one character of the running economy (`me`, the key of the
--- character playing), none of them read whole: `{ key, name, at, class, level, faction,
--- disenchant, skills, market, roster }`, each nil where nothing on record says it, or nil for a
--- character no store places here.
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
        faction = facts.factionOf(own, snapshot.market, entry), disenchant = knows, skills = own.skills,
        market = snapshot.market, roster = entry }
end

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

-- Absolute bucket index to balance, then index to whether it is the purse alone. The second is nil
-- for an older summary that does not say.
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
        -- The false 0 was also written into the closing hour and day.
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

-- Answers the balance, roughly when, and whether it is the purse alone.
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

-- Gold, mail, when, and whether the balance is the purse alone (nil where unknown). For another
-- character, the newer of its summary and its roster row.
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
        -- The newest recorded balance, which already includes any mail that was counted.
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
        -- A day too early on purpose; the bucket index decides.
        since = now - size * seconds - DAY,
    }
end

local function bucketOf(range, at)
    if range.scale == "day" then return localDay(at) end
    return math.floor(at / HOUR)
end

-- How many days the chart carries a character's last balance before leaving it out.
BBB.GOLD_CARRY_DAYS = 14

-- When a reading was filed: an hour cell at its hour's start, a day cell as its local
-- day (its time inside the day is unknown), a balance at its own instant. One table a cell
-- for the session, read only: an open page asks for the same week at every repaint.
local cellMark
do
    local made = { hour = {}, day = {} }
    cellMark = function(scale, index)
        local mark = made[scale][index]
        if mark == nil then
            mark = scale == "day" and { day = index } or { at = index * HOUR }
            made[scale][index] = mark
        end
        return mark
    end
end

local function markDay(mark)
    return mark.day or localDay(mark.at)
end

-- On the same day, a reading with a time counts as newer than a day cell.
local function newerMark(a, b)
    if b == nil then return true end
    if a.at ~= nil and b.at ~= nil then return a.at > b.at end
    local da, db = markDay(a), markDay(b)
    if da ~= db then return da > db end
    return a.at ~= nil
end

-- Counted in local days where either side is only a day, else in seconds from the bucket's start,
-- as the website does.
local function pastHorizon(mark, index, range, days)
    if days == nil then return false end
    if range.scale == "day" then return index - markDay(mark) > days end
    if mark.day ~= nil then return localDay(index * HOUR) - mark.day > days end
    return index * HOUR - mark.at > days * DAY
end

-- One character across the range, by bucket: `lane` its balance, carried forward from its last
-- reading; `observed` whether the bucket has a reading of its own; `marks` when the newest reading
-- was taken; `alone` whether that one is the purse alone.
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

-- Letters from the player's other characters, read once per character. `NONE` is shared: never
-- write to it.
local NONE = {}

local function lettersTo(c)
    if c.letters == nil then
        local kept = answer("DashboardNote", c.key, "onWay")
        c.letters = kept ~= nil and answer("MailOnWayLetters", kept, mailReadAt(c), serverNow()) or NONE
    end
    return c.letters
end

-- What was mailed to `c`, by bucket: `extra` what was on its way, `sent` when the newest of it was
-- sent, `brought` what a mailbox reading there took in, which is no money made. The third answer is
-- what is on its way now.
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

-- Where a character's change starts.
local starts = {}

-- The bucket it is counted from: the one its start stands in, or the last hour of the day whose close
-- that is, where no hour before the range's own is kept.
function starts.bucket(range, mark, index)
    local hour = index
    if range.scale == "hour" and mark ~= nil and mark.day ~= nil then
        while hour > index - 26 and localDay(hour * HOUR) > mark.day do hour = hour - 1 end
    end
    return hour
end

-- Whether that start, filed at `mark`, is from before the mailbox was first read whole, at `at`: from an
-- earlier day where the day is all that is known of it, else from no later than the same hour.
function starts.beforeMail(mark, at)
    if mark.day ~= nil then return mark.day < localDay(at) end
    return mark.at <= at
end

-- The sum over the buckets after `from`, up to `to`.
local function broughtIn(brought, from, to)
    local sum = 0
    for i, value in pairs(brought) do
        if i > from and i <= to then sum = sum + value end
    end
    return sum
end

local COUNTED = { contributing = true, carried = true }

-- How much the mailbox alone moved the balance on the day it came into view or left it. A day
-- cell's step holds a whole day's trading as well, so the hours are asked. Nil where they do not
-- reach back far enough or do not say whether mail was counted.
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

-- The balance at bucket `since`, stated the way the one at `to` was read: with the mailbox or
-- without. Mail coming into view is not money made, so the step at the first such change is taken
-- out, less any letters read into it. Where that is the mailbox's very first reading, what it found
-- is on record (GoldSources.lua) and only that is taken out. A step in the wrong direction is
-- ignored, since a mailbox is never negative. The start can fall below zero where a range ends on
-- the purse alone.
local function laneStart(l, range, since, to)
    local first, last = l.alone[since], l.alone[to]
    if first == nil or last == nil or first == last then return l.lane[since] end
    local prev = since
    for i = since + 1, to do
        if COUNTED[l.state[i]] then
            if l.alone[i] ~= nil and l.alone[i] ~= first then
                local step = l.lane[i] - l.lane[prev] - (first and broughtIn(l.brought, since, i) or 0)
                local found, at = nil, nil
                if first and l.c ~= nil then found, at = answer("GoldSourcesFound", l.c.key) end
                local read = found ~= nil and bucketOf(range, at) - range.first + 1 or nil
                if read ~= nil and read <= i and starts.beforeMail(l.marks[since], at) then
                    step = found - broughtIn(l.brought, since, read)
                elseif range.scale == "day" and l.c ~= nil then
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

-- The balance per bucket, by the website's rules. A character counts at its reading
-- ("contributing"), then at its last one ("carried") until `GOLD_CARRY_DAYS` have passed
-- ("dropped"); before its first it is "unobserved". A bucket nobody counts in is a gap, never zero.
-- Letters between the player's characters count from the hour they were sent, or the money would
-- vanish on the way. `source` folds the item value the same way.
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
    local now, mailNow, historyFrom = 0, 0, nil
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
            if first ~= nil and (historyFrom == nil or first < historyFrom) then
                historyFrom = first
            end
            if gold == nil then balanceAlone = alone[n] end
            -- Before its first reading a character stands at that reading, less the letters it took
            -- in, which count as on their way until then.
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
            -- The playing character is read now, not carried.
            if c.current and gold ~= nil then observed[n] = true end
            -- The balance is a reading too: a roster balance has no bucket of its own to be dated
            -- by.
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
                alone = alone, marks = marks, name = c.name or c.key, c = c }
        end
    end
    for i = 1, n do
        if historyFrom == nil or i < historyFrom then
            -- Before the first recorded reading the chart shows nothing.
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
    -- Who joins or leaves the total, by name: the chart steps there though no money moved, and its
    -- hover says whose step it is.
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
    -- Characters in the headline but not in the newest bucket: their balance is too old or has no
    -- date.
    local leftOut = {}
    if historyFrom ~= nil then
        for _, l in ipairs(lanes) do
            if not COUNTED[l.state[n]] then leftOut[#leftOut + 1] = l.name end
        end
    end
    local block = {
        series = { values = values, carried = carried, counts = counts, events = events,
            firstBucket = range.first, seconds = range.seconds },
        characters = #lanes,
        -- How the newest bucket stands.
        coverage = { days = days, contributing = counts.contributing[n],
            carried = counts.carried[n], dropped = counts.dropped[n], leftOut = leftOut },
    }
    if #lanes > 0 then block.now = now end
    -- The part of the gold that waits in mailboxes.
    if mailNow > 0 then block.mail = mailNow end
    -- One character whose balance has not moved since its history began: no line to draw and no
    -- change to state.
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
    -- The change counts each character from the first bucket it stands in, so joining or leaving
    -- the total is no gain or loss. Start plus change always gives the end.
    local from, to = nil, nil
    for i = historyFrom or (n + 1), n do
        if values[i] ~= gap then
            from = from or i
            to = i
        end
    end
    if from ~= nil then
        local start, ends, belowZero, moved = 0, 0, false, {}
        for _, l in ipairs(lanes) do
            if COUNTED[l.state[to]] then
                local since = from
                while not COUNTED[l.state[since]] do since = since + 1 end
                -- A letter in the bucket that brought the character into view arrived within the
                -- range.
                local waiting, brought = l.extra[since > from and since - 1 or since] or 0, 0
                local own = laneStart(l, range, since, to) + waiting
                if since > from then brought = math.max(0, math.min(own, l.brought[since] or 0)) end
                own = own - brought
                if own < 0 then belowZero = true end
                start = start + own
                ends = ends + l.lane[to] + (l.extra[to] or 0)
                moved[#moved + 1] = { key = l.c and l.c.key,
                    since = starts.bucket(range, l.marks[since], range.first + since - 1),
                    change = l.lane[to] + (l.extra[to] or 0) - own,
                    letters = (l.extra[to] or 0) - waiting + brought }
            end
        end
        -- Each counted character's own part of the change, the bucket it is counted from, and what of it
        -- is letters mailed to it that no reading of its mailbox after that bucket holds.
        block.moved = moved
        block.start = start
        block.startBucket = range.first + from - 1
        block.change = ends - start
        -- No percentage from a start under one gold, nor from one that counts a character below
        -- zero, a balance it never had.
        if start >= 10000 and not belowZero then block.pct = block.change / start * 100 end
    end
    return block
end

-- ── The gold goal ───────────────────────────────────────────────────────────

-- The player's own choice beside the range, on Retail and WoW Forever: copper, one for each region
-- and game version, since gold never moves between two of them, and below zero once it was reached:
-- the next login takes that one away. PACE: the shortest span whose change says how fast the rest
-- comes; FAR: the longest wait named.
local goals = { MOST = 9999999 * 10000, PACE = 20 * HOUR, FAR = 365 * DAY }

function goals.key()
    local version, economy = gameVersion(), economyOf(currentKey())
    if BBB.FIRST_OPEN ~= true or version == nil or economy == nil then return nil end
    return version .. ":" .. economy
end

-- The goal for this client's gold and whether it was reached since the login, or nil for none.
function goals.read()
    local key, section = goals.key(), profileSection()
    local kept = key ~= nil and section ~= nil and section.goals or nil
    kept = type(kept) == "table" and tonumber(kept[key]) or nil
    local copper = kept ~= nil and copperOf(math.abs(kept)) or nil
    if copper == nil or copper < 1 or copper > goals.MOST then return nil end
    return copper, kept < 0
end

function goals.write(key, copper)
    local section = ownSection()
    if section == nil then return false end
    if type(section.goals) ~= "table" then section.goals = {} end
    section.goals[key] = copper
    if next(section.goals) == nil then section.goals = nil end
    return true
end

--- The gold goal for this region and game version in copper, or nil for none.
function BBB:DashboardGoal()
    return (goals.read())
end

--- Set it, or with nil or nothing over zero clear it. False for an amount that is none, and on the
--- Classic manifests.
function BBB:SetDashboardGoal(copper)
    local key = goals.key()
    if key == nil then return false end
    if copper ~= nil then
        copper = copperOf(copper)
        if copper == nil or copper > goals.MOST then return false end
    end
    return goals.write(key, copper ~= nil and copper > 0 and copper or nil)
end

-- What is missing of the goal and how long it takes at the range's own pace: `{ want, have, left,
-- seconds }`, `left` 0 once reached, `seconds` nil where the change is not up or covers too short a
-- span to go by. Only the gold on the side being played counts (WoW Forever's; every character's
-- on Retail), since gold on another buys nothing here. `shown` are the model's characters.
local function goalBlock(gold, range, chars, shown, now)
    local want, reached = goals.read()
    if want == nil then return nil end
    local side, moved, have, change = nil, {}, 0, 0
    for _, lane in ipairs(gold.moved or NONE) do moved[lane.key or ""] = lane.change end
    for _, c in ipairs(chars) do
        if c.current then side = c.side end
    end
    for i, c in ipairs(chars) do
        if side == nil or c.side == side then
            have = have + (shown[i].gold or 0) + (shown[i].mail or 0)
            change = change + (moved[c.key] or 0)
        end
    end
    if gold.warband then
        have, change = have + gold.warband.copper, change + (gold.bankChange or 0)
    end
    local left = math.max(0, want - have)
    if reached or left == 0 then
        if not reached then goals.write(goals.key(), -want) end
        return { want = want, have = have, left = 0 }
    end
    local span = 0
    if gold.startBucket ~= nil then
        span = range.scale == "day" and (range.last - gold.startBucket) * DAY or now - gold.startBucket * HOUR
    end
    local seconds = change > 0 and span >= goals.PACE and left / change * span or nil
    if seconds ~= nil and seconds > goals.FAR then seconds = nil end
    return { want = want, have = have, left = left, seconds = seconds }
end

-- ── The ledger ──────────────────────────────────────────────────────────────

-- How many buckets one bar of the sales chart covers.
local FLOW_GROUP = { ["1d"] = 1, ["3d"] = 6, ["7d"] = 24, ["30d"] = 1 }

-- `moved`: the gold block's, for what of these rows its change holds (GoldSources.lua).
local function ledgerBlock(range, chars, moved)
    local tally = answer("GoldSourcesTally", range, moved)
    local block = {
        sales = 0, purchases = 0, fees = 0, net = 0,
        sources = tally and tally.parts,
        buckets = { sales = {}, spent = {} }, top = {}, recent = {},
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
        block.buckets.spent[i] = block.buckets.spent[i] + purchase + cost
        return true
    end
    local counts = { sold = 0, bought = 0, house = 0 }
    -- The ledger's rows are shared and read only, so they are held by reference and never written
    -- to. `known`: all there are of anybody shown, whose names say an item's id.
    local rows, ats, who, inScope, known = {}, {}, {}, 0, {}
    -- The Ledger page holds only the playing character's rows, so only those can be opened there.
    local playing = nil
    -- A ledger that records nothing answers zeros, so the block says why instead of showing them as
    -- trading.
    local recorded, reasons, mine, mineRecorded = 0, {}, nil, false
    for _, c in ipairs(chars) do
        if c.current then
            local why = ledgerNotRecording()
            local from = math.min(tally and tally.from or range.since, range.since)
            local summary = why == nil and ledgerRows() or nil
            if why == nil and summary == nil then why = "unreadable" end
            if why ~= nil then
                reasons[why] = (reasons[why] or 0) + 1
                mine = why
            else
                recorded = recorded + 1
                mineRecorded = true
                playing = c.key
                -- Whether a trade is on record at all, whatever the range (firstOpen).
                block.traded = type(summary.classes) == "table" and summary.classes.trades or nil
                for _, row in ipairs(summary.rows) do
                    known[#known + 1] = row
                    local at = stampOf(row.at)
                    local index = at ~= nil and at >= from and bucketOf(range, at) or nil
                    if index ~= nil and tally then tally.row(c.key, index, row) end
                    if index ~= nil and addBucket(index, tonumber(row.sale) or 0,
                        tonumber(row.purchase) or 0, tonumber(row.cost) or 0) then
                        inScope = inScope + 1
                        rows[inScope], ats[inScope], who[inScope] = row, at, c.key
                        traded.count(counts, row, 1)
                    end
                end
                -- What left the full ledger for newer rows counts in the sums, and no card can list it.
                for _, row in ipairs(answer("LedgerGone", range.scale) or NONE) do
                    if tally then tally.row(c.key, row.index, row) end
                    if addBucket(row.index, row.sale, row.purchase, row.cost) then
                        traded.count(counts, row, row.count)
                        block.partial = block.partial or traded.KIND[row.kind] ~= nil or nil
                    end
                end
                -- A version that added none of it up dated the newest of it all the same.
                local state = answer("LedgerState")
                local gaveUp = type(state) == "table" and stampOf(state.unsummedAt) or nil
                if gaveUp ~= nil and bucketOf(range, gaveUp) >= range.first then block.partial = true end
            end
        elseif c.rollup ~= nil and c.rollup.ledger ~= nil then
            reasons[c.rollup.ledger] = (reasons[c.rollup.ledger] or 0) + 1
        elseif c.rollup ~= nil then
            recorded = recorded + 1
            local source = range.scale == "hour" and c.rollup.hours or c.rollup.days
            -- `missing`: the trades of the range that no row of the summary lists. `oldest`: how far back its rows go.
            local missing, oldest = 0, nil
            for index, cell in pairs(source) do
                if addBucket(index, cell.s or 0, cell.b or 0, cell.f or 0) then
                    for name, n in pairs(counts) do counts[name] = n + (cell[name] or 0) end
                    missing = missing + (cell.sold or 0) + (cell.bought or 0)
                end
                if tally then tally.cell(c.key, index, cell) end
            end
            for _, row in ipairs(c.rollup.rows) do
                known[#known + 1] = row
                local index = bucketOf(range, row.at)
                if tally then tally.kept(c.key, index, row) end
                if index >= range.first and index <= range.last then
                    inScope = inScope + 1
                    rows[inScope], ats[inScope], who[inScope] = row, row.at, c.key
                    if not c.rollup.counted then traded.count(counts, row, 1) end
                    if traded.KIND[row.kind] then missing = missing - 1 end
                end
                if oldest == nil or row.at < oldest then oldest = row.at end
            end
            -- Totals are whole then, item lines are not. An older version's summary says only that it was cut.
            if c.rollup.counted then
                block.partial = block.partial or missing > 0 or nil
            elseif c.rollup.truncated and (oldest == nil or oldest > range.since + DAY) then
                block.partial = true
            end
        end
    end
    block.net = block.sales - block.purchases - block.fees
    block.soldCount, block.boughtCount, block.soldAuctions = counts.sold, counts.bought, counts.house
    -- The playing character's reason comes first. "ok" once any character's ledger records; "full" is
    -- "ok" where the store had to refuse rows; "unplayed" where there is nothing to go by.
    local refused, nearFull = 0, nil
    if mine == nil and mineRecorded then
        local state = answer("LedgerState")
        if type(state) == "table" and state.localOnly == true then
            local count = tonumber(state.localRefused)
            if count ~= nil and count == count and count > 0 and count < 2 ^ 53 then
                refused = math.floor(count)
            end
            -- The store is the playing character's, so say how full it is only where that ledger
            -- counts here.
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
    elseif recorded > 0 then
        block.status = "ok"
        block.nearFull = nearFull
    elseif reasons.unreadable then
        block.status = "unreadable"
    elseif reasons.off then
        block.status = "off"
    else
        block.status = "unplayed"
    end

    -- Bars sum the same buckets as the totals. A grouped bar follows the player's own clock, so the
    -- first and last can be short: `spans` says how many buckets each holds.
    local per = FLOW_GROUP[range.id] or 1
    local flow = { sales = {}, spent = {}, starts = {}, spans = {}, seconds = range.seconds,
        per = per, buckets = range.buckets }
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
    -- Deposits that came back can be more than all a bar paid out: it stops at zero.
    for i, spent in ipairs(flow.spent) do flow.spent[i] = math.max(0, spent) end
    block.flow = flow

    local idOf, byItem, order, costs = traded.idsByName(known), {}, {}, {}
    for i = 1, inScope do
        local row = rows[i]
        local sale, purchase = traded.sale(row), traded.purchase(row)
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
            -- What these rows show only bought from a merchant (food, arrows, thread) is no trade: it
            -- counts in the sums and stands on neither the Top items nor the Recent card.
            if row.kind ~= "vendor_purchase_observed" then item.traded = true end
            if item.itemName == nil then item.itemName = row.itemName end
            if who[i] == playing then item.played = true end
            item.character = item.character or who[i]
        elseif key ~= nil and traded.cost(row) then
            costs[key] = (costs[key] or 0) + (tonumber(row.signedNet) or 0)
        end
    end
    for key, item in pairs(byItem) do
        -- Bought and never sold at a net of nothing: rebuilt from the mail history, which holds no price. What
        -- its posts cost since is no price of it either.
        item.unpriced = item.net == 0 and item.soldQty == 0 or nil
        item.net = item.net + (costs[key] or 0)
    end
    table.sort(order, function(a, b)
        if a.unpriced ~= b.unpriced then return b.unpriced == true end
        if a.net ~= b.net then return a.net > b.net end
        if (a.itemId or 0) ~= (b.itemId or 0) then return (a.itemId or 0) < (b.itemId or 0) end
        return tostring(a.itemName) < tostring(b.itemName)
    end)
    for i = 1, #order do
        if order[i].traded and #block.top < 8 then block.top[#block.top + 1] = order[i] end
    end

    -- Positions in `rows`.
    local trades = {}
    for i = 1, inScope do
        local row = rows[i]
        local listed = traded.KIND[row.kind]
        if row.kind == "vendor_purchase_observed" then
            local item = byItem[idOf(row) or row.itemName]
            listed = item ~= nil and item.traded
        end
        if listed then trades[#trades + 1] = i end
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

-- What a character bought at the auction house and has not collected, `{ itemId, units, at }` each, by item:
-- the one playing's as Bought.lua has it, another's as it left the world, less what the game keeps no longer.
function notes.boughtBy(c)
    local out = {}
    if c.current then
        local units, since = answer("BoughtComingItems")
        for id, n in pairs(units or NONE) do out[#out + 1] = { id, n, since[id] } end
        table.sort(out, function(a, b) return a[1] < b[1] end)
        return out
    end
    local oldest = (serverNow() or 0) - 30 * DAY
    for _, row in ipairs(c.items and c.items.bought or NONE) do
        if row[3] > oldest then out[#out + 1] = row end
    end
    return out
end

-- The mail part with what waits in the mailbox beside what its last reading holds, each such row with
-- when it was sent (`at`): what the character bought, as far as that is more than the reading holds of the
-- item, since the two tell of one mail; and the letters on their way to it (MailOnWay.lua), which come on
-- top. Where no mailbox was ever read, the part is theirs, dated by the last of them, and says it is not
-- the whole mailbox.
local function withWaiting(c, held)
    local bought, letters = c.boughtApart and NONE or notes.boughtBy(c), c.recorded and NONE or lettersTo(c)
    if #bought == 0 and #letters == 0 then return held end
    local rows, read, at = {}, {}, nil
    local function waits(id, units, sent)
        rows[#rows + 1], at = { id, units, at = sent }, math.max(at or 0, sent)
    end
    for i, row in ipairs(held and held.rows or NONE) do
        rows[i], read[row[1]] = row, (read[row[1]] or 0) + row[2]
    end
    for _, row in ipairs(bought) do
        local more = row[2] - (read[row[1]] or 0)
        if more > 0 then waits(row[1], more, row[3]) end
    end
    for _, letter in ipairs(letters) do
        for _, row in ipairs(letter.read == nil and letter.rows or NONE) do waits(row[1], row[2], letter.at) end
    end
    if at == nil then return held end
    if held == nil then return { at = at, rows = rows, partial = true } end
    return { at = held.at, rows = rows, partial = held.partial }
end

-- One character's item parts, each `{ at, rows }` or nil: this file's own reading,
-- else the consented collectors' where theirs is the newer. What waits in the character's mailbox since
-- counts as in its mail (withWaiting), but for two askers: a figure put on record holds no letter
-- (`c.recorded`), which the charts add at its own hours, and one that counts the purchases itself gets
-- none of them (`c.boughtApart`).
local function characterParts(c)
    if c.parts ~= nil then return c.parts end
    -- Two readers weighed by time: one whose time lies ahead of the clock says nothing of when it was.
    local function when(at) return at ~= nil and BBB:HasPassed(at) and at or 0 end
    local parts = {}
    c.parts = parts
    -- A realm the game does not confirm claims no session: the character playing then stands by the
    -- one it had, else by what it last wrote, with its bags as they lie.
    local s = c.current and (claimSession() or session.key == c.key and session) or nil
    local from = s or c.items and c.items.parts or NONE
    parts.bags, parts.bank, parts.mail = from.bags, from.bank, from.mail
    parts.auctions = ownRow.both(from.auctions, from.away)
    if c.current then
        parts.bags = readBags() or parts.bags
        if s ~= nil then s.bags = parts.bags end
    end
    local entry = c.roster
    if type(entry) == "table" then
        local inventory = entry.inventory
        local capturedAt = stampOf(entry.capturedAt)
        if type(inventory) == "table" and type(inventory.items) == "table" then
            -- Bags and bank are taken separately, each only where the collector's is newer.
            local invAt = stampOf(inventory.at) or capturedAt
            local bankAt = stampOf(inventory.bankAt) or invAt
            local takeBags = parts.bags == nil or when(invAt) > when(parts.bags.at)
            local takeBank = inventory.includesBank == true
                and (parts.bank == nil or when(bankAt) > when(parts.bank.at))
            if takeBags or takeBank then
                -- Take the bound copies already counted in the other half off this one.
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
                            -- The row says how many copies are bound, not where: count them in the
                            -- bags first, then in the bank.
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
                -- `app`: its rows keep no word on whether a merchant buys the copy (partCounts).
                if takeBags then parts.bags = { at = invAt, rows = bags, app = true } end
                if takeBank then parts.bank = { at = bankAt, rows = bank, app = true } end
            end
        end
        local auctions = entry.auctions
        if type(auctions) == "table" and type(auctions.entries) == "table" then
            local at = stampOf(auctions.at) or capturedAt
            -- This file's own reading of the same answer keeps more of each listing, so on Retail
            -- the row stands in only where it is newer by more than the moment the collector files
            -- it later, and on WoW Forever, where it is one house's list and this file keeps two,
            -- only where this file has none.
            local lead = BBB.FIRST_OPEN ~= true and 0 or gameVersion() == "forever" and math.huge or 60
            if parts.auctions == nil or when(at) > when(parts.auctions.at) + lead then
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
            if parts.mail == nil or when(at) > when(parts.mail.at) then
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
    -- A listing past its end of life, or one its character heard sold, expired or cancelled, is not
    -- at the house: dropped from a copy, so the reading itself (`parts.listed`) stays what it was.
    local listings = parts.auctions
    parts.listed = listings
    if listings ~= nil then
        local now, live, dropped = serverNow(), {}, false
        local gone = ownRow.gone(listings.rows or {}, not c.current and (c.items and c.items.sales or "") or nil)
        for _, row in ipairs(listings.rows or {}) do
            if gone[row] ~= nil or ownRow.over(row, row.at or listings.at, now) then
                dropped = true
            else
                live[#live + 1] = row
            end
        end
        ownRow.date(listings, live)
        if dropped then
            parts.auctions = { at = listings.at, rows = live, partial = listings.partial }
        end
    end
    -- A letter lives thirty days at most, so nothing is left of a mailbox read longer ago.
    local letters = parts.mail and stampOf(parts.mail.at)
    if letters ~= nil and (serverNow() or 0) - letters >= 30 * DAY then parts.mail = nil end
    parts.mail = withWaiting(c, parts.mail)
    return parts
end

local ITEM_PARTS = { "bags", "bank", "auctions", "mail" }

--- For OwnCharacters.lua's index: read afresh, and not kept here.
function BBB:DashboardHeldParts(key)
    local items, roster = storeMap("items", false), rosterTable()
    local entry = roster and roster[key]
    return characterParts({ key = key, items = items and parseItems(items[key]) or nil,
        roster = type(entry) == "table" and entry or nil })
end

--- What waits in the mailbox of the character playing, by item: its last reading with what was mailed to
--- it since, and that alone; nil where neither is on record. What it bought and has not collected is the
--- caller's to add. Kept until a reading or a letter moves, for a caller that asks an item at a time:
--- shared, read only. Reads no price and walks no bag.
function BBB:DashboardOwnMail()
    local s, roster = claimSession(), rosterTable()
    if s == nil then return nil end
    local entry, kept = roster and roster[s.key], s.ownMail
    if type(entry) ~= "table" then entry = NONE end
    -- What a letter's life ends is looked for once an hour.
    local hour = math.floor((serverNow() or 0) / HOUR)
    if kept == nil or kept.mail ~= s.mail or kept.gold ~= s.mailGold or kept.row ~= entry.mail
        or kept.rowGold ~= entry.mailGoldAt or kept.letters ~= s.notes.onWay or kept.hour ~= hour then
        kept = { mail = s.mail, gold = s.mailGold, row = entry.mail, rowGold = entry.mailGoldAt,
            letters = s.notes.onWay, hour = hour, sent = {} }
        s.ownMail = kept
        local mail = characterParts({ key = s.key, boughtApart = true,
            items = { parts = { mail = s.mail, mailGold = s.mailGold } },
            roster = { mail = entry.mail, mailGoldAt = entry.mailGoldAt } }).mail
        kept.all = mail and {} or nil
        for _, row in ipairs(mail and mail.rows or NONE) do
            kept.all[row[1]] = math.min((kept.all[row[1]] or 0) + row[2], MAX_COUNT)
            if row.at then kept.sent[row[1]] = math.min((kept.sent[row[1]] or 0) + row[2], MAX_COUNT) end
        end
    end
    return kept.all, kept.sent
end

--- The same of the character playing as this session has read them, neither what is still on its way to its
--- mailbox nor what it bought and has not collected in it; nil while the client cannot name it.
function BBB:DashboardOwnParts()
    local key, roster = currentKey(), rosterTable()
    if key == nil then return nil end
    local entry = roster and roster[key]
    return characterParts({ key = key, current = true, recorded = true, boughtApart = true,
        roster = type(entry) == "table" and entry or nil })
end

--- The character playing's last reading of its own listings, on WoW Forever at the faction's house and at
--- the goblins' together, as the items block reads it (`characterParts`), the ended ones left in on Retail
--- and WoW Forever: `{ at, rows, partial }`, each row `{ itemId, count, stackTotal, band, endsAt, suffix,
--- auctionId, flags }` with `at` where the two were read at different times, or nil where none was ever
--- read. A row the read kept no end of is dropped once its band is over. A copy; reads no price.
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
        if row[5] ~= nil or not ownRow.over(row, row.at or listings.at, now) then
            local copy = { at = row.at }
            for field = 1, ownRow.FIELDS do copy[field] = row[field] end
            rows[#rows + 1] = copy
        end
    end
    return { at = listings.at, rows = rows, partial = listings.partial }
end

--- The last reading another character took of its own listings, the ended ones left in: `{ at, rows,
--- partial }`, a row as DashboardOwnListings answers one, or nil for none; then SaleNotices.lua's
--- record beside it, packed, and when that character's mailbox was last read. Its bags and bank are
--- not read, nor a price. Shared: read only.
function BBB:DashboardListingsOf(key)
    local items, roster = storeMap("items", false), rosterTable()
    local entry = roster and roster[key]
    if type(entry) ~= "table" then entry = nil end
    local held = heads.of(heads.auctions, key, items and items[key], heads.readAuctions) or { parts = {} }
    local parts = characterParts({ key = key, recorded = true,
        items = { parts = { auctions = held.parts.auctions, away = held.parts.away }, sales = held.sales },
        roster = entry and { auctions = entry.auctions, capturedAt = entry.capturedAt } or nil })
    return parts.listed, held.sales, mailReadAt({ key = key, items = held, roster = entry })
end

--- Adds a new post to the reading at once; the next read of the list replaces it. Answers whether
--- it was new.
function BBB:DashboardOwnPost(post)
    local s, into = claimSession(), ownRow.listNow()
    -- A house whose list was never read has one from its first post on, short of whatever else is up there.
    if s ~= nil and into ~= "auctions" and s.away == nil and s.auctions ~= nil then
        s.away = { at = serverNow(), rows = {}, partial = true }
    end
    local reading = s ~= nil and s[into or "away"] or nil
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
        post.auctionId, into == "auctions" and "" or into == nil and "nu" or "n" }
    notifyItems()
    return true
end

--- This character's carried and banked counts by item id, read as the items block reads them
--- (`characterParts`): `{ [itemId] = count }` and whether a bank reading stands behind them,
--- or nil where the client cannot name the character or read its bags; then what its last
--- readings of its own auctions and its mailbox hold, `{ [itemId] = count }`, with what is on its
--- way there but for what it bought since, which the caller has from the ledger, and when the mailbox was
--- last read (nil for never). Reads no price.
function BBB:DashboardHeldCounts()
    local key = currentKey()
    if key == nil then return nil end
    local roster = rosterTable()
    local entry = type(roster) == "table" and roster[key] or nil
    local parts = characterParts({ key = key, current = true, boughtApart = true,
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

-- The link that names version `suffix` of an item, made once each: a page asks at every read.
local versionLinks = {}
local function versionLink(id, suffix)
    local key = id * 10000000 + suffix
    if versionLinks[key] == nil then
        versionLinks[key] = answer("ItemVersionString", id, suffix) or false
    end
    return versionLinks[key] or nil
end

-- The rows one part contributes to a value: `{ itemId, count, isBound, disenchants, key, link,
-- noValue }`, `knows` whether the holder knows Disenchant and `key` one per figure: item, bind
-- state, that, and the version or the link a copy is told apart by. `noValue` is the copy's own
-- flag, true where no merchant buys it, and nil for one nothing says that of: a listing, a letter
-- and the desktop app's record. The item's own answer stands there (VendorHistory.lua).
local function partCounts(part, reading, into, knows)
    -- A listing or a mailed item is tradeable by construction.
    local carried = part == "bags" or part == "bank"
    for _, row in ipairs(reading.rows or {}) do
        local bound = carried and row[3] == true
        local link, noValue = carried and row[4] or nil, nil
        if carried and not reading.app then noValue = row[5] == true end
        local key = row[1] * 8 + (bound and (knows and 2 or 1) or 0) + (noValue == nil and 4 or 0)
        if link or noValue then key = key .. (noValue and "!" or ":") .. (link or "") end
        local suffix = not bound and part ~= "mail" and countOf(row[6], MAX_ITEM_ID) or nil
        if suffix and link == nil then
            link = versionLink(row[1], suffix)
            if link then key = key .. "~" .. suffix end
        end
        if row.retailKey then key = key .. "~" .. row.retailKey end
        into[#into + 1] = {
            itemId = row[1], count = row[2], isBound = bound or nil,
            retailKey = row.retailKey or false,
            disenchants = bound and knows or nil, key = key, link = link, noValue = noValue,
        }
    end
end

-- `entries` keep bound and unbound copies apart, because they are valued differently; `items` sum
-- both for the ranking.
local function mergeHeld()
    local merge = { entries = {}, items = {}, byKey = {}, byId = {} }
    function merge.add(rows)
        for _, row in ipairs(rows) do
            local entry = merge.byKey[row.key]
            if entry == nil then
                entry = { itemId = row.itemId, count = 0, isBound = row.isBound,
                    disenchants = row.disenchants, key = row.key, link = row.link, noValue = row.noValue,
                    retailKey = row.retailKey }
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

-- `asks`: what this reading has asked the game about so far (BBB:ValueItemCounts).
local function valueOf(counts, asks)
    if #counts == 0 then return 0, 0, 0 end
    return answer("ValueItemCounts", counts, asks)
end

-- "regional" prices only commodities. "here" prices the entire auction market.
local function marketOf(c, here, me, side)
    if c.current then return "here" end
    if here == nil then return "unknown" end
    if BBB.Warband then return answer("RetailHoldingMarket", me, c.key) or "unknown" end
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

-- Whether one character stands where this client's prices are for, whatever was ever read of its
-- goods: by marketOf, else by its realm.
local function standsHere(c, here, me, side)
    local market = marketOf(c, here, me, side)
    if market ~= "unknown" then return market == "here" end
    if here == nil or me == nil or economyOf(c.key) ~= economyOf(me) then return false end
    local _, realm = keyParts(c.key)
    local _, myRealm = keyParts(me)
    return realm ~= nil and realm == myRealm
end

--- The characters whose goods the Item value of All characters counts, for Holdings.lua: the one
--- playing first, the others last seen first, `{ key, name, current, at, records }` each. `records`
--- are the stored readings its goods come from, the same ones for as long as nothing wrote them
--- anew; none is read whole here. Nil where the client names no character on a realm it is known to
--- be on.
function BBB:DashboardHeldCharacters()
    local me = knownKey()
    if me == nil then return nil end
    local here, out = marketKey(), {}
    local _, side = answer("CharacterSide", me, answer("GetUploadFaction"))
    local items = storeMap("items", false) or NONE
    for _, head in ipairs(self:DashboardKnownCharacters(me)) do
        local _, theirs = answer("CharacterSide", head.key, head.faction)
        local market = marketOf({ key = head.key, side = theirs, items = head, roster = head.roster },
            here, me, side)
        if (market == "here" or market == "regional")
            and answer("CharacterForgotten", head.key, head.at or 0) ~= true then
            local row, name = head.roster or NONE, head.name
            if BBB.Warband then
                local _, realm = keyParts(head.key)
                local _, home = keyParts(me)
                if realm and realm ~= home then name = name .. "-" .. realm end
            end
            out[#out + 1] = { key = head.key, name = name, at = head.at, regional = market == "regional" or nil,
                records = { items[head.key] or false, row.inventory or false, row.auctions or false,
                    row.mail or false } }
        end
    end
    table.sort(out, function(a, b)
        if (a.at or 0) ~= (b.at or 0) then return (a.at or 0) > (b.at or 0) end
        return a.key < b.key
    end)
    table.insert(out, 1, { key = me, name = answer("GetPlayerName") or keyParts(me), current = true,
        at = serverNow(), records = NONE })
    return out
end

--- One character's goods as the items block counts them, for Holdings.lua: `{ place, at, partial,
--- rows }` for each of the four places a reading stands behind, a row what partCounts makes of the
--- stored one, with the `suffix` a listing or an unbound copy names and, where it is not the place's own,
--- when it was read, or sent for goods still in the mail (`at`).
function BBB:DashboardHeldRows(key, regional, pending)
    local me = knownKey()
    local roster, items = rosterTable(), storeMap("items", false)
    local c = { key = key, current = key ~= nil and key == me }
    if c.current then
        local entry = roster and roster[key]
        c.roster = type(entry) == "table" and entry or nil
    else
        local head = self:DashboardKnownCharacter(key, me)
        if head == nil then return {} end
        c.roster = head.roster
    end
    if not c.current or currentKey() == nil then
        c.items = items and items[key] and cachedParse(itemsCache, key, items[key], parseItems) or nil
    end
    local knows = answer("HeldCopyRule") == true and disenchants(c)
    local parts, out = characterParts(c), {}
    for _, part in ipairs(ITEM_PARTS) do
        local reading = parts[part]
        if regional and reading and BBB.Warband then
            reading = BBB.Warband.regionalPart(reading, part == "bags" or part == "bank", pending)
        end
        if reading ~= nil then
            local rows = {}
            partCounts(part, reading, rows, knows)
            for i, row in ipairs(rows) do
                row.at, row.suffix = reading.rows[i].at, reading.rows[i][6]
            end
            out[#out + 1] = { place = part, at = reading.at, partial = reading.partial, rows = rows }
        end
    end
    return out
end

-- Where the market value was used because the min buyout was refused, a copy that names the market
-- value's source and age, so the words match the figure.
local function valuedQuote(quote, basis)
    if basis ~= "market" or type(quote) ~= "table" or quote.buyout == nil then return quote end
    local led = {}
    for key, value in pairs(quote) do led[key] = value end
    led.buyout, led.fromScan, led.fromPeer, led.peerFrom = nil, false, false, nil
    led.source, led.asOf = quote.marketSource, quote.marketAsOf
    return led
end

-- A total is dated by its oldest price. `spread`: the prices have different ages; `mixed`: they
-- come from more than one source.
local function oldestQuote(quotes)
    local oldest, oldestAt, sources, stamps = nil, nil, {}, {}
    local nSources, nStamps = 0, 0
    for _, quote in ipairs(quotes) do
        if type(quote) == "table" then
            -- The player's own scan counts as a source of its own.
            local kind = quote.source ~= nil
                and (tostring(quote.source) .. (quote.fromScan and ":scan" or "")) or nil
            if kind ~= nil and not sources[kind] then
                sources[kind] = true
                nSources = nSources + 1
            end
            -- Prices with no date of their own are dated by when they were fetched.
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

--- The items block (`DashboardModel(...).items`): `{ state, total, unpriced, quote, spread, mixed,
--- parts, top, byCharacter, perCharacter, elsewhere, pool, rule, read, stand }`; `read` of the
--- `stand` characters these prices are for ever had their goods read; `state` is
--- "off", "closed" (`pool` false where the realm has no source), "elsewhere", "empty" or
--- "ok"; `rule` true where a copy counts as the bag line counts it (BBB:HeldCopyRule); `posts` true
--- where the character playing carries something that counts at its auction figure.
local function itemsBlock(chars)
    local block = { parts = {}, top = {}, byCharacter = {}, perCharacter = {} }
    local here, me = marketKey(), currentKey()
    local _, side = answer("CharacterSide", me, answer("GetUploadFaction"))
    local rule = answer("HeldCopyRule") == true
    block.rule = rule or nil
    local merge = mergeHeld()
    local partRows = {}
    local owed = {}
    local charRows, charParts = {}, {}
    local anyReading, anyHere, elsewhere = false, false, 0
    for _, c in ipairs(chars) do
        local parts = characterParts(c)
        local knows = rule and disenchants(c)
        local market, regional
        local mine, ages = {}, {}
        for _, part in ipairs(ITEM_PARTS) do
            local reading = parts[part]
            if reading ~= nil then
                anyReading = true
                if market == nil then
                    market = marketOf(c, here, me, side)
                    regional = market == "regional"
                    if regional then market = "elsewhere" end
                end
                ages[part] = { at = reading.at, partial = reading.partial or nil }
                if regional then
                    reading = BBB.Warband.regionalPart(reading, part == "bags" or part == "bank", owed)
                    if reading then market, block.regional = "here", true end
                end
                if market == "here" and reading then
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
            block.perCharacter[c.key] = { market = market, parts = ages, regional = regional or nil }
            if market ~= "here" then elsewhere = elsewhere + 1 end
        end
        if market == "here" then
            charRows[c.key] = mine
            merge.add(mine)
        end
    end
    block.read, block.stand = 0, 0
    for _, c in ipairs(chars) do
        local detail = block.perCharacter[c.key]
        if (detail and detail.market == "here") or standsHere(c, here, me, side) then
            block.stand = block.stand + 1
            if detail ~= nil and (detail.parts.bags ~= nil or detail.parts.bank ~= nil) then
                block.read = block.read + 1
            end
        end
    end
    if elsewhere > 0 then block.elsewhere = elsewhere end
    if not anyReading then
        block.state = "empty"
        return block
    end
    -- Check the price switch before asking for any price.
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then
        block.state = "off"
        return block
    end
    -- An unread stack size can keep the last item out of the valuation walk altogether.
    local loads
    if next(owed) ~= nil then
        valueWatch.owed, valueWatch.came = owed, false
        if valueWatch.listen then valueWatch.listen() end
        loads = { count = 0 }
        BBB.Warband.requestStacks(owed, loads)
    end
    if not anyHere then
        block.state = "elsewhere"
        return block
    end
    local total, unpriced, _, _, asks = valueOf(merge.entries, loads)
    if type(total) ~= "number" then
        block.state = "closed"
        -- A realm with no price source at all (Classic Era in China) needs other words: a scan
        -- there brings nothing.
        if answer("HasPricePool") == false and answer("LocalSweepOnlyMarket") ~= true then
            block.pool = false
        end
        return block
    end
    block.state = "ok"
    block.total, block.unpriced, block.asks = total, unpriced, asks

    -- Each entry is valued once and then multiplied out by part and character. An item's value is
    -- the sum of its entries.
    local unit, quotes, valued = {}, {}, {}
    valueWatch.owed, valueWatch.came = owed, false
    for _, entry in ipairs(merge.entries) do
        local copper, basis, quote, notRead, figure, materials =
            answer("HeldCopyValue", entry.itemId, entry.isBound, entry.disenchants, entry.link, entry.noValue,
                asks, entry.retailKey)
        entry.basis, entry.unread = basis, notRead == true
        if notRead == true and (asks == nil or asks[entry.itemId]) then owed[entry.itemId] = true end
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
    if next(owed) ~= nil and valueWatch.listen ~= nil then valueWatch.listen() end
    -- WHICH ITEMS THE VALUE LEAVES OUT, by the count's own rule (BBB:ValueItemCounts): an
    -- item of which nothing counts, unless every stack of it is one no house would list or its
    -- vendor figure is still on its way.
    local unpricedRows, bindMemo, lacking = {}, {}, {}
    for _, entry in ipairs(merge.entries) do
        if unit[entry.key] == nil and entry.basis ~= "vendor" and entry.basis ~= "disenchant"
            and not (rule and (entry.unread or merge.byId[entry.itemId].value)) then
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
    for _, row in ipairs(charParts[me] and charParts[me].bags or NONE) do
        local basis = merge.byKey[row.key].basis
        if unit[row.key] ~= nil and basis ~= "vendor" and basis ~= "disenchant" then block.posts = true end
    end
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
    -- As many as the page's Top items card has rows for; the hovers name the first five.
    for i = 1, math.min(#ranked, BBB.FIRST_OPEN == true and 6 or 5) do
        local item = ranked[i]
        local lead = item.lead
        block.top[i] = { itemId = item.itemId, count = item.count, value = item.value,
            unit = unit[lead.key], basis = lead.basis, quote = quotes[lead.key] }
    end
    block.quote, block.spread, block.mixed = oldestQuote(valued)
    return block
end

-- ── The item value by hour and day (Retail and WoW Forever) ─────────────────

-- Absolute bucket index to value. The second answer is always nil: item values carry no purse-alone
-- mark as gold balances do, so a change in whether mail was read is never taken out of them.
-- `valueFlags` says what a value left out.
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

-- What each bucket's value left out (no bank, no mail, unpriced items), carried forward with it.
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
    -- Prices moved only at the reading itself, so that flag is not carried.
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

-- The item value per bucket, for the characters priced at this auction house. Carried without a
-- limit, and the newest point is the tile's own total.
local function valueBlock(range, chars, items, now)
    if type(items) ~= "table" or items.state ~= "ok" then
        return { state = type(items) == "table" and items.state or "error" }
    end
    local here = {}
    for _, c in ipairs(chars) do
        local detail = items.perCharacter[c.key]
        if type(detail) == "table" and detail.market == "here" then
            -- Its recorded total also included gear at its own house. Only the live subtotal applies.
            here[#here + 1] = detail.regional and { key = c.key, name = c.name, letters = NONE } or c
        end
    end
    local block = goldBlock(range, here, {
        cells = valueCells,
        figure = function(c) return items.byCharacter[c.key], nil, now, nil end,
        worth = function(letter)
            local rows = {}
            partCounts("mail", letter, rows)
            return (valueOf(rows, items.asks))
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

-- The character playing's item value now, as its own scope's tile values it, its flag word and
-- whether a vendor figure in it is still on its way; nil where no price is open, where
-- BootyBayBroker Data priced any of it (decision 113: its prices are never written to a saved
-- variable) or where nothing was ever read.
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
    local total, unpriced, unread, _
    if #counts == 0 then
        local _, _, open = answer("PriceSurfaceExpiresAt")
        if open ~= true then return nil end
        total, unpriced = 0, 0
    else
        total, unpriced, _, unread = valueOf(counts)
        if type(total) ~= "number" then return nil end
    end
    -- Check every price that was used, disenchant materials included.
    if answer("PackagedPricesOpen") == true then
        for _, held in ipairs(merge.entries) do
            local copper, basis, quote, _, figure, materials =
                answer("HeldCopyValue", held.itemId, held.isBound, held.disenchants, held.link, held.noValue,
                    nil, held.retailKey)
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
    return total, flags, (tonumber(unread) or 0) > 0
end

-- File one item value sample, under the kill switch before any price call. Answers false where it
-- waits for the next one: a vendor figure still on its way would file a low sum. Three times at
-- most, since the game never answers for some items.
local function sampleValue(repriced)
    if BBB.FIRST_OPEN ~= true or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    local ok, total, flags, unread = pcall(ownValue)
    if not ok or total == nil then return nil end
    if unread and valueWatch.waited < 3 then
        valueWatch.waited = valueWatch.waited + 1
        return false
    end
    valueWatch.waited = 0
    if repriced then flags = flags + BBB.VALUE_FLAG_REPRICED end
    return answer("RecordItemValueSample", total, serverNow(), flags)
end

-- ── Your auctions ───────────────────────────────────────────────────────────

-- Dated by the oldest reading among characters that list something, or by the newest where nobody
-- does.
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
                -- Ending within two hours. `turns` is when the card next changes by itself.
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
            if reading.partial then block.partial = true end
        end
    end
    if block.count == 0 then block.at = newest end
    -- The client announced a listing that no reading has shown yet, so the count may be short.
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

-- Reads the sidebar's own badges, so the card never disagrees with them.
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
            expiresAt = tonumber(plan.expiresAt),
        }
    else
        block.plan = { status = "none" }
    end
    return block
end

-- ── Status ──────────────────────────────────────────────────────────────────

-- Only once the app has really written this install: a placeholder kept across updates can name a
-- version that never did.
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
        -- A realm with no auction data at all: no scan can run, so there are no prices either.
        block.noMarket = answer("HasSweepLane") == false
        -- A scan the desktop app has already taken keeps its age.
        local at = answer("LastScanSavedAt")
        if type(at) == "number" then block.lastScanAt = at end
        -- Where no scan can run, the page must not say "Your own scan: never" or promise one.
        block.sweeps = answer("ScanSweepAllowed") == true
        if block.lastScanAt == nil and not block.sweeps then block.scanner = false end
        -- The page says that the house is scanned on opening only while this is on.
        block.autoscan = answer("AutoscanEnabled") == true
    end
    block.app = appVersion()
    -- Not the same as knowing its version: an older app writes none.
    block.appWritten = answer("CollectionPolicyUnwritten") == false
    -- Standalone means that no app ever wrote this install; one replaced by hand is still the
    -- app's.
    block.standalone = answer("IsStandalone") == true
    block.pricesOff = not BBB.IN_GAME_PRICE_DELIVERY_ENABLED
    -- Whether the app brings this realm's prices without a scan, so the player is not told to scan
    -- for them.
    block.delivered = not block.pricesOff and answer("PricesDeliveredWithoutScan") == true
        and (answer("IsScanUploadSupported") == true or answer("RetailOwnScanMarket") == true)
    -- What the game does not say about this character, and since when. Without it nothing can be
    -- uploaded.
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

-- An account's first visit to the page: one character, no trade, listing, sale on its way or scan
-- on record, whatever the range holds, and a ledger that reads. The page shows its first steps then
-- (UI/ViewDashboard.lua), and the second answer, whether this character's gold ever moved on record,
-- says whether its chart has something to draw on any range.
local function firstOpen(model)
    if (tonumber(model.allCharacters) or 1) > 1 or model.coming ~= nil then return false end
    local ledger = type(model.ledger) == "table" and model.ledger or { state = "error" }
    if ledger.state == "error" then return false end
    if ledger.status ~= nil and ledger.status ~= "ok" and ledger.status ~= "full" then return false end
    if ledger.traded or (tonumber(ledger.trades) or 0) > 0 or #(ledger.top or {}) > 0 then return false end
    if type(model.auctions) == "table" and model.auctions.state == "numbers" then return false end
    if type(model.status) ~= "table" or model.status.lastScanAt ~= nil then return false end
    local key, first = currentKey(), nil
    for _, scale in ipairs(key ~= nil and { "hour", "day" } or NONE) do
        for _, value in pairs((ownSeries(key, scale)) or NONE) do
            first = first or value
            if value ~= first then return true, true end
        end
    end
    return true, false
end

-- Whether any source prices this realm, for the page's Price data line. Asked only where prices
-- were needed anyway or on a first open. Retail and WoW Forever only.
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

--- `scope` is "all" or a character key; an unknown key reads as "all". `opts.value` adds
--- `model.value`, `opts.prices` adds `model.status.priced` and `.newest`; both on Retail and WoW
--- Forever only.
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
    -- Whether the characters stand in more than one place, for the hover.
    local first = nil
    for _, c in ipairs(list) do
        if first ~= nil and c.place ~= nil and c.place ~= first then model.severalPlaces = true end
        first = first or c.place
    end
    for i, c in ipairs(chars) do
        local gold, mail, at = characterGold(c)
        local _, _, onWay = lettersLane(c, range, letterGold)
        if onWay > 0 then mail = (mail or 0) + onWay end
        -- Seen, balance or not: a new character whose 0 was never confirmed still left a summary.
        local seen = at
        local packed = c.rollup and stampOf(c.rollup.at)
        if packed ~= nil and (seen == nil or packed > seen) then seen = packed end
        local captured = type(c.roster) == "table" and stampOf(c.roster.capturedAt) or nil
        if captured ~= nil and (seen == nil or captured > seen) then seen = captured end
        -- No stored time may be later than now.
        if c.current or (seen ~= nil and seen > now) then seen = now end
        model.characters[i] = { key = c.key, name = c.name, realm = c.realm,
            current = c.current, gold = gold, mail = mail, at = at, seen = seen,
            place = c.place, placeText = c.placeText, ruled = c.ruled }
    end
    model.gold = guarded(goldBlock, range, chars)
    if chosen == "all" and model.gold.state ~= "error" then
        if BBB.Warband then BBB.Warband.includeGold(model.gold, range) end
        local ok, block = pcall(goalBlock, model.gold, range, chars, model.characters, now)
        model.goal = ok and block or nil
    end
    model.ledger = guarded(ledgerBlock, range, chars, model.gold.moved)
    model.items = guarded(itemsBlock, chars)
    if type(model.items) == "table" and type(model.items.byCharacter) == "table" then
        for _, c in ipairs(model.characters) do
            c.value = model.items.byCharacter[c.key]
        end
    end
    if type(opts) == "table" and opts.value == true and BBB.FIRST_OPEN == true then
        model.value = guarded(valueBlock, range, chars, model.items, now)
    end
    model.auctions = guarded(auctionsBlock, chars, model.ledger)
    model.todo = guarded(todoBlock)
    model.status = guarded(statusBlock)
    -- Sale gold on its way is known for the playing character alone.
    if chosen == "all" or chosen == currentKey() then model.coming = answer("SaleNoticesComing") end
    model.firstOpen, model.goldMoved = firstOpen(model)
    priceState(model, opts)
    return model
end

--- For a sidebar badge that changes while the page is open; it moves no other figure.
function BBB:DashboardTodo()
    return guarded(todoBlock)
end

-- ── The events this file listens for ────────────────────────────────────────
--
-- A frame of its own, because AceEvent keeps one handler per event and addon and would replace
-- those of Inventory.lua, Mail.lua, OwnedAuctions.lua and Gold.lua.

local EVENTS = {
    "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD",
    "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "PLAYERBANKSLOTS_CHANGED",
    "AUCTION_HOUSE_SHOW", "OWNED_AUCTIONS_UPDATED", "AUCTION_OWNED_LIST_UPDATE",
    "MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_SUCCESS", "CLOSE_INBOX_ITEM", "MAIL_CLOSED",
}

-- Seconds: at most one item value sample a minute.
local VALUE_DEBOUNCE = 60

-- The bank, which answers only while its frame is open. `open` is a belief, `readAt` the leading-edge
-- throttle's (the first change of a burst is read at once, the rest once it is over or the frame shuts),
-- `slots` how many answered at this visit's last reading, `owed` whether a change is still unread,
-- `bare` whether the open bank held nothing at that one, and `narrow` a first reading that waits (bank.early).
local bank = { open = false, narrow = {} }
local pending = {}

-- The mailbox, read as Mail.lua reads it: the inbox answers 0 for a mailbox it cannot
-- read, indistinguishable from an emptied one. `open` is a belief (MAIL_SHOW until
-- MAIL_CLOSED or PLAYER_ENTERING_WORLD), `vouched` an update since this visit's MAIL_SHOW,
-- `readAt` / `armed` the leading-edge throttle. An empty read while not believed open, or
-- any zero at the close, is refused: a stale reading heals, a stored zero does not. A zero at the
-- close stands only where the open inbox said it at the last change whose read was put off
-- (`emptied`), and once this visit read a letter (`listed`): it holds none before its list comes either, so before
-- that letter a zero is kept only once it has stood (`empty`, Mail.lua InboxStandsEmpty).
local mail = { open = false, vouched = false, readAt = nil, armed = false, empty = {} }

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

-- With consent to collect characters, the collectors read the same places into the roster, and the
-- model uses that.
local function ownReadsNeeded()
    local fn = BBB.CharacterCollectionAllowed
    if type(fn) ~= "function" then return true end
    local ok, allowed = pcall(fn, BBB)
    return not (ok and allowed == true)
end

-- A bag change reads no bag: the model and the teardown snapshot read the bags where they
-- use them. The bank is read while its frame is open (bank.read). Either way an open page repaints.
local function refreshBags()
    bank.read()
    notifyItems()
end

-- While the bank is open the collector's bank reading comes a moment late, so a repaint would count
-- moved items twice or not at all.
local function bagsFollowable()
    return ownReadsNeeded() or not bank.open
end

local handlers = {}

-- The sample a moved reading owes, taken once the minute is out, and the one prices that
-- moved owe, taken with the next one or as the world is left (a delivery arms no timer of
-- its own); flagged repriced where no item reading moved since the last. One that waits stays owed.
function valueWatch.sample()
    if not (valueWatch.armed or valueWatch.repriced) then return end
    if sampleValue(valueWatch.repriced and not valueWatch.items) == false then return end
    valueWatch.armed, valueWatch.items, valueWatch.repriced = false, false, false
end

function valueWatch.arm()
    if BBB.FIRST_OPEN ~= true then return end
    valueWatch.items, valueWatch.armed = true, true
    later("value", VALUE_DEBOUNCE, valueWatch.sample)
end

-- A delivery is announced by the one, the player's own scan by the other, which loads after this file.
function valueWatch.hear(name)
    if type(BBB[name]) ~= "function" then return false end
    return pcall(BBB[name], BBB, function()
        if BBB.FIRST_OPEN == true then valueWatch.repriced = true end
    end)
end
valueWatch.hear("RegisterPriceSourcesListener")

-- What was bought waits in the mailbox from then on.
if type(BBB.BoughtWatch) == "function" then pcall(BBB.BoughtWatch, BBB, notifyItems) end

-- On Retail and WoW Forever a login opens the page on all characters, and with no goal reached before
-- it; a /reload keeps the character picked and that word.
function goals.login()
    local section = BBB.FIRST_OPEN == true and profileSection() or nil
    if section == nil then return end
    section.scope = nil
    for key, copper in pairs(type(section.goals) == "table" and section.goals or NONE) do
        if (tonumber(copper) or -1) < 0 then goals.write(key, nil) end
    end
end

handlers.PLAYER_ENTERING_WORLD = function(login)
    valueWatch.scans = valueWatch.scans or valueWatch.hear("RegisterScanSnapshotListener")
    bank.open = false
    -- No mailbox window survives a loading screen.
    mail.open, mail.vouched, mail.armed = false, false, false
    if BBB.PlainValue(login) == true then goals.login() end
    -- Asked again here, since a claim made earlier may have read no level yet.
    if session.key ~= nil and answer("DashboardStartClean", session.key) then session = {} end
    claimSession()
end

-- Written here and not on `PLAYER_LOGOUT`, when SavedVarsBudget.lua measures the account file: a
-- later write would escape its count. The client can answer 0 gold by now, so Gold.lua is told that
-- this is a teardown.
handlers.PLAYER_LEAVING_WORLD = function()
    -- A frame still up shuts with no event of its own.
    pcall(bank.shut)
    pcall(mail.shut)
    pcall(valueWatch.sample)
    BBB:DashboardRefreshRollup(true)
end

-- Nothing to read, so only the page is told; it waits and does nothing while hidden.
handlers.BAG_UPDATE_DELAYED = function()
    if bank.open and ownReadsNeeded() then
        bank.moved(true)
    elseif bagsFollowable() then
        notifyItems()
    end
end
-- A slot at a time, before the bags' own word that the move is whole.
handlers.PLAYERBANKSLOTS_CHANGED = function()
    if bank.open and ownReadsNeeded() then bank.moved(false) end
end

handlers.BANKFRAME_OPENED = function()
    bank.open, bank.slots, bank.owed, bank.narrow.at = true, nil, false, nil
    -- Under the grant the collector files the bank at once as the frame opens.
    bank.read()
    -- The visit's first change is read at once, however soon it comes.
    bank.readAt = nil
    notifyItems()
end

handlers.BANKFRAME_CLOSED = function() bank.shut() end

-- What the model asked the client to load has come: one repaint for all of it, once the client has answered
-- for each or, where it never does for one, ten seconds after the first; and one re-read an item a session.
function valueWatch.arrived()
    if not valueWatch.came then return end
    valueWatch.came = false
    notifyItems()
end

handlers.GET_ITEM_INFO_RECEIVED = function(itemId, success)
    local id = tonumber(BBB.PlainValue(itemId))
    if id == nil or not valueWatch.owed[id] then return end
    valueWatch.owed[id] = nil
    if (type(success) == "nil" or BBB.PlainValue(success) == true) and not valueWatch.told[id] then
        valueWatch.told[id], valueWatch.came = true, true
    end
    if not valueWatch.came then return end
    if next(valueWatch.owed) == nil then valueWatch.arrived() else later("itemdata", 10, valueWatch.arrived) end
end

-- Partial readings refused in a row since the auction house opened.
local ownedRefusals = 0

-- A listings reading is kept only when it can be the player's list. One without a row while the frame is shut is a
-- dropped list (`StoreOwnedAuctions` refuses the same), and a partial one with nothing up is never kept. Any other
-- partial one is kept past the collector's own refusal budget (OWNED_AUCTIONS_PENDING_SKIP_MAX): the client re-fires as
-- it finishes, but a list that never finishes would keep the first reading all session. An empty one where auctions
-- were up may be a list the client has not filled yet. It is believed once OwnedAuctions.lua, which hears the same
-- answer and says so by the next frame (`judged`), expects no other, or once it has stood: while the player posts, that
-- file asks for none.
local function ownedChanged(judged)
    -- On Retail and WoW Forever My auctions needs more of each listing than the collector keeps.
    if not ownReadsNeeded() and BBB.FIRST_OPEN ~= true then return end
    local s = claimSession()
    if s == nil then return end
    local reading, held, sold = readOwned()
    if reading == nil then return end
    if not held and auctionHouseVisible() == false then return end
    if held or #reading.rows > 0 then
        ownRow.empty.at = nil
    else
        local list, standing, up = ownRow.standing(s)
        local state = up > 0 and answer("OwnedAuctionsState") or nil
        if type(state) == "table" and state.arm == "modern" and state.houseOpen then
            -- SaleNotices.lua takes this list for whole, and no longer knows then what had left before it.
            list.rows = standing
            if judged ~= true then return later("owned", 0, function() ownedChanged(true) end) end
            if state.expecting and type(BBB.AnswerStands) == "function" and not BBB.AnswerStands(ownRow.empty,
                BBB.StoredBound(BBB.OWNED_AUCTIONS_SETTLE_SECONDS, 3), function() ownedChanged(true) end) then
                return
            end
        end
    end
    if not reading.partial then
        ownedRefusals = 0
    elseif #reading.rows == 0 then
        return
    elseif s[ownRow.listNow() or "auctions"] ~= nil then
        ownedRefusals = ownedRefusals + 1
        if ownedRefusals <= BBB.StoredBudget(BBB.OWNED_AUCTIONS_PENDING_SKIP_MAX) then return end
    end
    ownRow.announced(s, reading, sold)
    ownRow.file(s, reading)
    -- The collector tells the open page itself.
    if ownReadsNeeded() then notifyItems() end
end

handlers.OWNED_AUCTIONS_UPDATED = ownedChanged
handlers.AUCTION_OWNED_LIST_UPDATE = ownedChanged
handlers.AUCTION_HOUSE_SHOW = function() ownedRefusals, ownRow.shown, ownRow.empty.at = 0, nil, nil end

-- In seconds.
local function clockSeconds()
    for _, name in ipairs({ "GetTime", "time" }) do
        local value = tonumber(BBB.ClientCall(_G[name]))
        if value ~= nil and value == value then return value end
    end
    return 0
end

-- Read the open bank into the session, unless the consented collector does. As its frame shuts (`atClose`)
-- the bank may answer in part, or for every slot with nothing in it: nothing narrower than this visit's last
-- reading stands then, nor an empty one the open bank did not say itself. Answers whether it says anything new.
function bank.read(atClose)
    if not bank.open or not ownReadsNeeded() then return false end
    local reading, slots = readBank()
    if reading == nil then return false end
    if atClose and (slots < (bank.slots or 0) or #reading.rows == 0 and not bank.bare) then return false end
    if bank.early(slots) then return false end
    bank.readAt, bank.slots, bank.owed = clockSeconds(), slots, false
    return BBB:DashboardStoreBank(reading.rows, reading.at, slots)
end

-- Bank bags and tabs that the client has not loaded yet answer for no slot, as a bag slot without a bag does. So a
-- visit's first reading that is narrower than the stored bank waits, and is looked at again once it has stood, by the
-- rule of Inventory.lua's `scanBankIntoCache`.
function bank.early(slots)
    local s = claimSession()
    if bank.slots ~= nil or s == nil or s.bank == nil or slots >= (tonumber(s.notes.bankSlots) or 0)
        or type(BBB.AnswerStands) ~= "function" then
        return false
    end
    return not BBB.AnswerStands(bank.narrow, math.max(0, BBB.StoredBound(BBB.BANK_NARROW_MIN_SEPARATION, 10)), function()
        if bank.open and bank.slots == nil then refreshBags() end
    end)
end

-- Whether every slot of the open bank is empty; it stops at the first that is not, and raises at one the
-- client hides.
function bank.empty()
    local containers = BBB.Containers
    for _, bag in ipairs(containers.bankContainersToScan()) do
        for slot = 1, containers.numSlots(bag) do
            if containers.slotItem(bag, slot) ~= nil then return false end
        end
    end
    return true
end

-- Goods moved at the open bank, `whole` once the bags have all of a move.
function bank.moved(whole)
    local throttle, since = math.max(0, BBB.StoredBound(BBB.BANK_RESCAN_THROTTLE, 0.5)), bank.readAt
    bank.owed, bank.bare = true, false
    if whole and (since == nil or clockSeconds() - since >= throttle) then return refreshBags() end
    local ok, bare = pcall(bank.empty)
    bank.bare = ok and bare
    later("bags", throttle, refreshBags)
end

-- The bank's frame shuts: a change since its last reading is read now, and nothing where there was none.
function bank.shut()
    if bank.owed and bank.read(true) then notifyItems() end
    bank.open = false
end

local function mailThrottle()
    return math.max(0, BBB.StoredBound(BBB.MAIL_RESCAN_THROTTLE, 0.5))
end

-- Answers whether it wrote.
local function readMailInto(s, atClose)
    local items, gold, count = readMailbox()
    if items == nil then return false end
    if count == 0 and (atClose and not mail.emptied or not mail.open) then return false end
    mail.armed = false
    if count > 0 then
        mail.listed, mail.empty.at = true, nil
    elseif not mail.listed and type(BBB.InboxStandsEmpty) == "function"
        and not BBB.InboxStandsEmpty(mail.empty, function()
            if mail.open and session == s and ownReadsNeeded() then readMailInto(s, false) end
        end) then
        return false
    end
    s.mail, s.mailGold, s.goldReadAt = items, gold, clockSeconds()
    notifyItems()
    return true
end

-- Gold taken as the mailbox shut, which no reading saw leave its letter (Mail.lua, by whose rule it goes off the
-- roster's): it goes off this file's own reading too.
if type(BBB.MailGoldLeft) == "function" then
    local fromRoster = BBB.MailGoldLeft
    function BBB:MailGoldLeft(copper, at, listed)
        local changed = fromRoster(self, copper, at, listed)
        local s = ownReadsNeeded() and claimSession() or nil
        local held, gold, moved = s and s.mailGold, copperOf(copper), tonumber(at)
        if held == nil or held.copper == nil or s.goldReadAt == nil or gold == nil or moved == nil
            or moved < s.goldReadAt and not (listed and not held.partial) then
            return changed
        end
        s.mailGold = { at = serverNow(), copper = math.max(0, held.copper - gold), partial = held.partial }
        notifyItems()
        return true
    end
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
    -- What the open inbox says now, for a close before the read that is owed.
    mail.emptied = mail.listed
        and tonumber((BBB.PlainValue((BBB.ClientCall(_G.GetInboxNumItems))))) == 0
    if mail.armed then return end
    mail.armed = true
    -- Tied to the session, so that a character switch never files one character's mailbox under the
    -- next. With no timer the read stays owed, and `MAIL_CLOSED` makes it.
    local owner = s
    BBB.ClientAfter(throttle, function()
        if not mail.armed or session ~= owner then return end
        mail.readAt = clockSeconds()
        readMailInto(owner, false)
    end)
end

handlers.MAIL_SHOW = function()
    mail.open, mail.vouched, mail.armed, mail.listed, mail.emptied = true, false, false, false, false
    -- A new visit's first update reads at once.
    mail.readAt, mail.empty.at = nil, nil
end

handlers.MAIL_INBOX_UPDATE = function()
    -- Also fires for mail arriving far from any mailbox, when the inbox answers nothing.
    if not mail.open then return end
    mail.vouched = true
    if not ownReadsNeeded() then return end
    readMailThrottled()
end

-- Taking, returning or deleting a mail changes the inbox. The client fires an update too; this
-- catches a late one.
local function mailChanged()
    if not (mail.open and mail.vouched) or not ownReadsNeeded() then return end
    readMailThrottled()
end
handlers.MAIL_SUCCESS = mailChanged
handlers.CLOSE_INBOX_ITEM = mailChanged

function mail.shut()
    if mail.armed and mail.open and ownReadsNeeded() then
        local s = claimSession()
        if s ~= nil then readMailInto(s, true) end
    end
    mail.open, mail.vouched, mail.armed = false, false, false
end

handlers.MAIL_CLOSED = function()
    mail.shut()
    local s = claimSession()
    if s ~= nil then settleLetters(s) end
end

BBB._seams.DashboardSessionState = function()
    local s = session
    local out = { key = s.key, bankOpen = bank.open, mailOpen = mail.open }
    for _, part in ipairs(PART_ORDER) do
        local reading = s[part]
        if reading ~= nil then
            out[part] = { at = reading.at, rows = reading.rows and #reading.rows or nil,
                copper = reading.copper, partial = reading.partial }
        end
    end
    return out
end

-- For the tests.
BBB._seams.DashboardCodec = function()
    return {
        enc = enc, dec = dec, parseRollup = parseRollup, parseItems = parseItems,
        packRollup = packRollupFields, packItems = packItems,
        hours = ROLLUP_HOURS, days = ROLLUP_DAYS,
    }
end

do
    -- In a block of its own, because Lua allows a file 200 locals.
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
            -- Listen only while an item figure needs the client's data.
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
