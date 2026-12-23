-- Farms.lua — WoW Forever only: the model of the Farm routes page's list. It takes the
-- yields document FarmYields.lua decodes and the mining loops FarmRoute.lua offers, keeps the
-- farms and loops that fit this character, prices each one's items once a paint with the
-- prices the addon already holds and orders them in one list by gold an hour; FarmsView.lua
-- draws what it answers. It holds the one valuation every row uses (BBB:FarmHourValue), the page's
-- filters in the per-character store, the hold on the farms that give one item, and the client
-- reads the page rests on, each through one door (F.ask for the client, F.shared and F.dot for
-- the addon's own accessors). Nothing
-- is decoded or ranked at login: the list is built while the page shows, and a price,
-- identity, skill or filter change only marks it dirty and tells the listeners. It also keeps,
-- in session memory alone, what the loot session credits on each map and the active time
-- there (Yours, BBB:FarmYours). It moves no money and answers numbers, ids, state words and
-- the client's own names, never a sentence.
local _, BBB = ...

local floor = math.floor
local type, pairs, ipairs, pcall, select = type, pairs, ipairs, pcall, select
local tostring, tonumber, sort, concat = tostring, tonumber, table.sort, table.concat

-- A kill area is elite at `ELITE_PCT` of its readings. It fits up to `OVER` levels above the
-- character, an elite one only from `UNDER` levels below. A thin-data factor under `THIN` marks the
-- row.
local C = {
    LEVEL_MAX = 60, SKILL_MAX = 999, MAP_MAX = 65535, COPPER_MAX = 10000000,
    ELITE_PCT = 10, OVER = 2, UNDER = 6, THIN = 90, UNMET_SHARE = 50,
    LEADS = 3, JACKPOTS = 4, STORE = 1, EPS = 1e-6,
    -- In yards: how near a chest counts for a farm's centre, and for a route's spots. `QUARTER` is
    -- the share of visits from which a node kind counts in Needs.
    NEAR_CHESTS = 300, ALONG_CHESTS = 150, QUARTER = 0.25,
    PLACEHOLDER = "UnknownRealm", MINING = 186, HERBALISM = 182,
    -- "This session", in seconds: the longest gap between two gains that still counts as active, by
    -- kind, and the active time before a rate is shown.
    YOURS_GAP = { k = 300, m = 900, h = 900 }, YOURS_RATE = 1800, YOURS_MAPS = 64, YOURS_KEYS = 200,
    ID_MAX = 2 ^ 31 - 1, COUNT_MAX = 1000000,
    LINES = { { id = 186, word = "mining", kind = "m" }, { id = 182, word = "herbalism", kind = "h" } },
    FACTION_BIT = { Alliance = 1, Horde = 2 },
    KINDS = { "k", "m", "h", "d" },
    OLD_KINDS = { "k", "m", "h" },
    ROUTES = { tight = 1, medium = 2, wide = 3 }, LOOP_BAND = { lvlMin = 0, lvlMax = 0 },
    -- One turn of a job: milliseconds, or units of work where no clock answers.
    TURN_MS = 4, TURN_WORK = 200,
}

local F = { listeners = {}, showing = false, dirty = true, zones = {}, checked = false }

local function callable(v) return type(v) == "function" end

local function whole(v, lo, hi)
    if type(v) ~= "number" or v ~= v or v ~= floor(v) or v < lo or v > hi then return nil end
    return v
end

-- ── The doors ───────────────────────────────────────────────────────────────

function F.member(name)
    local space, key = name:match("^([%w_]+)%.([%w_]+)$")
    if space == nil then
        local fn = rawget(_G, name)
        return callable(fn) and fn or nil
    end
    local t = rawget(_G, space)
    if type(t) ~= "table" then return nil end
    local ok, fn = pcall(function() return t[key] end)
    return ok and callable(fn) and fn or nil
end

-- A client answer can be a secret, which raises in any comparison, so every value is checked first.
local function plainAll(ok, ...)
    if not ok then return "raised" end
    local n = select("#", ...)
    for i = 1, n do
        local v = select(i, ...)
        if type(v) ~= "nil" and BBB.PlainValue(v) == nil then return "secret" end
    end
    return "read", ...
end

--- The one door to a client answer.
function F.ask(name, ...)
    local fn = F.member(name)
    if fn == nil then return "absent" end
    return plainAll(pcall(fn, ...))
end

--- Calls another file's method on the addon; nil where it is absent, raised or answered a secret.
function F.shared(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local state, a, b, c, d = plainAll(pcall(fn, BBB, ...))
    if state ~= "read" then return nil end
    return a, b, c, d
end

--- The same for a function called with a dot.
function F.dot(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local state, a, b = plainAll(pcall(fn, ...))
    if state ~= "read" then return nil end
    return a, b
end

-- ── Plausibility: a well-formed answer that cannot be true is not read ──────

F.rule = {
    level = function(v) return whole(v, 1, C.LEVEL_MAX) end,
    rank = function(v) return whole(v, 1, C.SKILL_MAX) end,
    slot = function(v) return whole(v, 1, 1000) end,
    line = function(v) return whole(v, 1, 1000000) end,
    map = function(v) return whole(v, 1, C.MAP_MAX) end,
    faction = function(v) return (v == "Alliance" or v == "Horde") and v or nil end,
    class = function(v)
        return type(v) == "string" and #v >= 1 and #v <= 16 and v:find("^[A-Z]+$") and v or nil
    end,
    text = function(v) return type(v) == "string" and v ~= "" and v or nil end,
    realm = function(v)
        return type(v) == "string" and v ~= "" and v ~= C.PLACEHOLDER and v or nil
    end,
    build = function(v) return type(v) == "string" and v:find("^%d+$") and v or nil end,
    copper = function(v) return whole(v, 0, C.COPPER_MAX) end,
}

function F.instanceId(map)
    if type(map) ~= "string" then return nil end
    local digits = map:match("^i:([1-9][0-9]*)$")
    if digits == nil or #digits > 5 then return nil end
    return whole(tonumber(digits), 1, C.MAP_MAX)
end

function F.zoneKey(map)
    return F.rule.map(map) ~= nil or F.instanceId(map) ~= nil
end

-- ── Identity ────────────────────────────────────────────────────────────────

-- "Neutral" is not taken as a faction: it is also the goblin auction house's key.
function F.identity()
    local missing = {}
    local realm = F.rule.realm(F.shared("GetKnownRealmName"))
    local region = F.rule.text(F.shared("GetUploadRegionKey"))
    local faction = F.rule.faction(F.shared("GetUploadFaction"))
    if realm == nil then missing[#missing + 1] = "realm" end
    if region == nil then missing[#missing + 1] = "region" end
    if faction == nil then missing[#missing + 1] = "faction" end
    return #missing == 0, missing, realm, faction
end

-- ── The store ───────────────────────────────────────────────────────────────

-- Nil where a newer version wrote the store, which is left as it is. A store that cannot be read,
-- or an older one, is replaced when `create` is set.
function F.store(create)
    local db = F.dot("CharacterDb", create == true)
    if type(db) ~= "table" then return nil end
    local store = db.farms
    local unread = type(store) ~= "table" or type(store.v) ~= "number" or store.v < C.STORE
    if unread then
        if not create then return nil end
        store = { v = C.STORE }
        db.farms = store
    end
    if store.v ~= C.STORE then return nil end
    return store
end

-- Whether this character's saved data says it last had gathering line `id`.
function F.held(id)
    local store = F.store(false)
    local held = store and type(store.held) == "string" and store.held or ""
    for each in held:gmatch("%d+") do
        if tonumber(each) == id then return true end
    end
    local db = F.dot("CharacterDb", false)
    local lines = type(db) == "table" and type(db.professions) == "table"
        and db.professions.lines or nil
    if type(lines) == "table" then
        for _, line in ipairs(lines) do
            if type(line) == "table" and line.id == id then return true end
        end
    end
    return false
end

function F.hold(id, on)
    local had = F.store(false)
    local held = had and type(had.held) == "string" and had.held or ""
    local ids, present = {}, false
    for each in held:gmatch("%d+") do
        local n = tonumber(each)
        if n == id then present = true end
        if n ~= id then ids[#ids + 1] = each end
    end
    if present == (on == true) then return end
    local store = F.store(true)
    if store == nil then return end
    if on then ids[#ids + 1] = tostring(id) end
    sort(ids)
    store.held = #ids > 0 and concat(ids, ",") or nil
end

-- ── The character ───────────────────────────────────────────────────────────

--- Answers "rank" and the rank, "none", or "unread". Empty slots are "unread" while the saved data
--- says the character had the line (see `F.skillsHeard` below).
function F.gathering(line)
    local state, a, b, c, d, e, f = F.ask("GetProfessions")
    if state == "absent" then
        local st, info = F.ask("C_SkillInfo.GetSkillLineInfoByID", line.id)
        local rank = st == "read" and type(info) == "table" and F.rule.rank(BBB.PlainValue(info.rank))
        if rank then return "rank", rank end
        return "unread"
    end
    if state ~= "read" then return "unread" end
    local name = F.rule.text(F.shared("LevelingLineName", line.id))
    local any = false
    -- `GetProfessions` answers nil for a slot the character does not fill.
    local slots = { a, b, c, d, e, f }
    for i = 1, 6 do
        local slot = slots[i]
        local index = F.rule.slot(slot)
        if slot ~= nil and index == nil then return "unread" end
        if index ~= nil then
            any = true
            local st, pname, _, rank, _, _, _, skillLine = F.ask("GetProfessionInfo", index)
            if st ~= "read" then return "unread" end
            local named, lineOf = F.rule.text(pname), F.rule.line(skillLine)
            if named == nil and lineOf == nil then return "unread" end
            if lineOf == line.id or (name ~= nil and named == name) then
                local held = F.rule.rank(rank)
                if held == nil then return "unread" end
                F.hold(line.id, true)
                return "rank", held
            end
        end
    end
    if not any and F.held(line.id) then
        -- Until `SKILL_LINES_CHANGED` fires, empty slots may only mean that the client has not
        -- loaded them.
        if not F.skillsHeard then return "unread" end
        F.hold(line.id, false)
        return "none"
    end
    if any then F.hold(line.id, false) end
    return "none"
end

function F.character(faction)
    local who = { lines = {}, missing = {} }
    local state, level = F.ask("UnitLevel", "player")
    who.level = state == "read" and F.rule.level(level) or nil
    -- `UnitLevel` can still answer the old level just after `PLAYER_LEVEL_UP`.
    if who.level ~= nil and F.levelUp ~= nil and F.levelUp > who.level then who.level = F.levelUp end
    who.faction = faction
    if who.level == nil then who.missing[#who.missing + 1] = "level" end
    if who.faction == nil then who.missing[#who.missing + 1] = "faction" end
    for _, line in ipairs(C.LINES) do
        local held, rank = F.gathering(line)
        who.lines[line.kind] = { state = held, rank = rank }
        if held == "unread" then who.missing[#who.missing + 1] = line.word end
    end
    return who
end

-- ── Turns: one ranking spread over frames ───────────────────────────────────

-- Call after each unit of work. It yields when the turn is used up, and does nothing outside a job.
function F.turn()
    local job = F.job
    if job == nil or job.t0 == nil or coroutine.running() ~= job.co then return end
    job.work = job.work + 1
    -- The first turn runs until one price has been read, so the page learns at once that a source
    -- its last paint used has closed.
    if job.memo.gated == true and not job.memo.probed then return end
    local spent = job.work - job.w0 >= C.TURN_WORK
    if job.t0 then
        local state, now = F.ask("debugprofilestop")
        if state ~= "read" or type(now) ~= "number" or now ~= now then
            job.t0 = false
        elseif now < job.t0 or now - job.t0 >= C.TURN_MS or (now == job.t0 and spent) then
            -- Any addon can restart this shared clock, so a clock that went back ends the turn.
            return coroutine.yield()
        else
            return
        end
    end
    if spent then coroutine.yield() end
end

--- Starts ranking in turns, so that the page never holds a frame. There is one job at a time, and
--- nothing runs until `BBB:FarmsJobTurn`.
function BBB:FarmsJob(memo)
    F.dirty = false
    pcall(F.check)
    local job = { memo = memo, work = 0, turns = 0 }
    job.co = coroutine.create(function() return F.build(memo) end)
    F.job = job
    return job
end

--- Answers "done" and the view model, "more" while turns are left, or "error".
function BBB:FarmsJobTurn(job)
    if type(job) ~= "table" then return "error" end
    if job.vm ~= nil then return "done", job.vm end
    if job.co == nil or coroutine.status(job.co) ~= "suspended" then return "error" end
    local state, t0 = F.ask("debugprofilestop")
    job.t0 = state == "read" and type(t0) == "number" and t0 == t0 and t0 or false
    job.w0 = job.work
    F.job = job
    local ok, vm = coroutine.resume(job.co)
    job.t0 = nil
    job.turns = job.turns + 1
    if not ok or (coroutine.status(job.co) == "dead" and type(vm) ~= "table") then
        job.co = nil
        if F.job == job then F.job = nil end
        return "error"
    end
    if coroutine.status(job.co) ~= "dead" then return "more" end
    job.vm, job.co = vm, nil
    if F.job == job then F.job = nil end
    return "done", vm
end

-- The first row of the page's order that is known to fit this character and draws a figure, whatever
-- the page's own filters hide: `{ row, stamp }`, `row` as the view model holds one and `stamp` its
-- oldest auction figure (F.oldestOf), or an empty table for none.
function F.first(memo)
    local rows, ctx = F.rank(memo)
    if ctx.memo.broken then return {} end
    for _, row in ipairs(rows) do
        if row.fits == true and BBB.FarmRound(row.copper) ~= nil then
            return { row = F.public(row), stamp = row.oldest }
        end
    end
    return {}
end

--- The job that ranks once for that first row, for the Dashboard's To do card: turns of
--- BBB:FarmsJobTurn, as the page's own, beside which it may run. The page's last paint, its filters
--- and what it has marked as changed stay as they are.
function BBB:FarmsFirstJob()
    local memo = self:FarmsPaintMemo()
    return { memo = memo, work = 0, turns = 0, co = coroutine.create(function() return F.first(memo) end) }
end

-- ── Values ──────────────────────────────────────────────────────────────────

-- Notes which price sources were open. One that closes during the paint breaks the memo, and its
-- figures must not be drawn.
function F.track(memo, quote)
    local delivered, scan = quote.deliveredOpen == true, quote.scanOpen == true
    local peer = quote.peerOpen == true
    if memo.open == nil then
        if memo.closed then memo.broken = true end
        memo.open = { delivered = delivered, scan = scan, peer = peer }
    elseif (memo.open.delivered and not delivered) or (memo.open.scan and not scan)
        or (memo.open.peer and not peer) then
        memo.broken = true
    end
end

-- Read once a paint for each basis. An auction figure whose source and age cannot be named is not
-- used. `gate` false reads no auction figure.
function F.read(memo, id, basis, gate)
    memo.items = memo.items or {}
    local slot = gate and basis or "none"
    local reads = memo.items[slot]
    if reads == nil then
        reads = {}
        memo.items[slot] = reads
    end
    local read = reads[id]
    if read ~= nil then return read end
    read = { outs = {} }
    if gate then
        F.turn()
        local sold, figures = F.shared("StackSaleFigures", id, nil, 1)
        memo.probed = true
        if type(figures) == "table" and type(figures.quote) == "table" then
            F.track(memo, figures.quote)
            local lead, used, other = figures.marketNet, basis, false
            if basis == "buyout" then lead = figures.buyoutNet end
            if lead == nil then
                used = basis == "buyout" and "market" or "buyout"
                if used == "market" then lead = figures.marketNet else lead = figures.buyoutNet end
                other = lead ~= nil
            end
            if type(lead) == "number" and lead > 0 then
                local figure = used == "market" and "market" or nil
                local age = F.rule.text(F.shared("PriceAgeText", figures.quote, figure, true))
                if age ~= nil then
                    local at = F.shared("QuoteFigureStamp", figures.quote, figure)
                    read.auction, read.basis, read.other, read.age = lead, used, other, age
                    read.quote, read.figure = figures.quote, figure
                    read.at = type(at) == "number" and at or 0
                end
            end
        else
            F.shared("CraftQuote", id, memo)
        end
        read.sold = F.rule.copper(sold)
    end
    reads[id] = read
    return read
end

-- `copper` is the larger of the auction and the vendor figure. The vendor figure comes from the
-- document, then the quote, then the client; 0 means that no vendor buys the item and ends the
-- search. `bare` (a loop's item) takes no vendor figure.
function F.item(memo, id, basis, docVendor, gate, bare)
    local read = F.read(memo, id, basis, gate)
    local key = docVendor
    if bare then key = "bare" elseif key == nil then key = false end
    local out = read.outs[key]
    if out ~= nil then return out end
    local vendor = nil
    if not bare then vendor = F.rule.copper(docVendor) end
    if vendor == nil and not bare then vendor = read.sold end
    if vendor == nil and not bare then
        if read.shop == nil then read.shop = F.rule.copper(F.shared("VendorSellValue", id)) or false end
        vendor = read.shop or nil
    end
    if vendor == 0 then vendor = nil end
    out = { auction = read.auction, basis = read.basis, other = read.other, age = read.age,
        at = read.at, quote = read.quote, figure = read.figure, vendor = vendor }
    if out.auction ~= nil and (vendor == nil or out.auction >= vendor) then
        out.copper = out.auction
    elseif vendor ~= nil then
        out.copper, out.basis = vendor, "vendor"
    end
    read.outs[key] = out
    return out
end

function F.ids(yield)
    local ids = {}
    for id, units in pairs(yield) do
        if type(id) == "number" and type(units) == "number" and units > 0 then ids[#ids + 1] = id end
    end
    sort(ids)
    return ids
end

-- `oldest` is the oldest auction figure the total counts, never one that a vendor's price beat.
function F.hourValue(yield, ctx, bare)
    local total, oldest, lacked = 0, nil, false
    local info = { unpriced = 0, vendorOnly = 0 }
    for _, id in ipairs(F.ids(yield)) do
        local fig = F.item(ctx.memo, id, ctx.basis, ctx.vendor and ctx.vendor[id], ctx.gate, bare)
        if fig.auction == nil then lacked = true end
        if fig.copper == nil then
            info.unpriced = info.unpriced + 1
        else
            total = total + yield[id] * fig.copper
            if fig.basis == "vendor" then info.vendorOnly = info.vendorOnly + 1 end
        end
        if fig.auction ~= nil and fig.basis ~= "vendor" and (oldest == nil or fig.at < oldest.at) then
            oldest = F.oldestOf(fig)
        end
    end
    return total, oldest, lacked, info
end

function F.oldestOf(fig)
    return { at = fig.at, text = fig.age, quote = fig.quote, figure = fig.figure,
        part = { figure = { copper = fig.auction, basis = fig.figure and "market" or "buyout",
            quote = fig.quote } } }
end

-- Asks the client before the document, unlike `F.item`: a hotfix can cut vendor pay after the
-- document was made. 0 means that no vendor buys it.
function F.dungeonVendor(memo, read, id, docVendor)
    local vendor = nil
    if read ~= nil then
        vendor = read.sold
    elseif memo.items ~= nil then
        for _, reads in pairs(memo.items) do
            local held = reads[id]
            if held ~= nil and held.sold ~= nil then
                vendor = held.sold
                break
            end
        end
    end
    if vendor == nil then
        memo.shop = memo.shop or {}
        if memo.shop[id] == nil then
            local shop = F.rule.copper(F.shared("VendorSellValue", id))
            memo.shop[id] = shop ~= nil and shop or false
        end
        if memo.shop[id] ~= false then vendor = memo.shop[id] end
    end
    if vendor == nil then vendor = F.rule.copper(docVendor) end
    if vendor == 0 then return nil end
    return vendor
end

-- Values a dungeon farm twice, the fields ending in 0 without Disenchant and those ending in 1 with
-- it.
function F.instanceValue(farm, ctx, disenchant)
    local pace = farm.pace
    local entries, yield = {}, {}
    local lacked, disenchants = false, false
    for _, it in ipairs(farm.steady or {}) do
        local read = F.read(ctx.memo, it.item, ctx.basis, ctx.gate)
        if read.auction == nil then lacked = true end
        local vendor = F.dungeonVendor(ctx.memo, read, it.item, it.vendor)
        local worth, source, src = nil, nil, nil
        if read.auction ~= nil and (vendor == nil or read.auction >= vendor) then
            worth, source, src = read.auction, read.basis, read
        elseif vendor ~= nil then
            worth, source = vendor, "vendor"
        end
        local perHour = it.units * pace
        yield[it.item] = perHour
        entries[#entries + 1] = { item = it.item, list = "steady", perHour = perHour,
            vendor = vendor, worth0 = worth, source0 = source, src0 = src,
            worth1 = worth, source1 = source, src1 = src }
    end
    for _, it in ipairs(farm.bound or {}) do
        local vendor = F.dungeonVendor(ctx.memo, nil, it.item, it.vendor)
        local worth0, source0 = vendor, vendor ~= nil and "vendor" or nil
        local matId = type(it.material) == "number" and it.material > 0 and it.material or nil
        local matRead = nil
        if matId ~= nil then
            disenchants = true
            matRead = F.read(ctx.memo, matId, ctx.basis, ctx.gate)
            if matRead.auction == nil then lacked = true end
        end
        local de = matRead ~= nil and matRead.auction ~= nil and it.materialUnits > 0
            and (it.materialUnits * matRead.auction) or nil
        local byMat = de ~= nil and (worth0 == nil or de > worth0)
        local perHour = it.units * pace
        yield[it.item] = perHour
        entries[#entries + 1] = { item = it.item, list = "bound", perHour = perHour,
            vendor = vendor, worth0 = worth0, source0 = source0, src0 = nil,
            worth1 = byMat and de or worth0,
            source1 = byMat and "disenchant" or source0,
            src1 = byMat and matRead or nil,
            material = byMat and matId or nil }
    end
    sort(entries, function(a, b) return a.item < b.item end)
    local items0, items1, unpriced0, unpriced1 = 0, 0, 0, 0
    local oldest0, oldest1 = nil, nil
    for _, e in ipairs(entries) do
        if e.worth0 == nil then
            unpriced0 = unpriced0 + 1
        else
            items0 = items0 + e.perHour * e.worth0
            if e.src0 ~= nil and (oldest0 == nil or e.src0.at < oldest0.at) then
                oldest0 = F.oldestOf(e.src0)
            end
        end
        if e.worth1 == nil then
            unpriced1 = unpriced1 + 1
        else
            items1 = items1 + e.perHour * e.worth1
            if e.src1 ~= nil and (oldest1 == nil or e.src1.at < oldest1.at) then
                oldest1 = F.oldestOf(e.src1)
            end
        end
    end
    local base = pace * (farm.coin + farm.grey + farm.gear)
    local hour0, hour1 = items0 + base, items1 + base
    local figure0 = floor(hour0 * farm.adjPct / 100 + C.EPS)
    local figure1 = floor(hour1 * farm.adjPct / 100 + C.EPS)
    local withEnch = disenchant == "known"
    return { rows = entries, yield = yield, items0 = items0, items1 = items1, base = base,
        hour0 = hour0, hour1 = hour1, figure0 = figure0, figure1 = figure1,
        unpriced0 = unpriced0, unpriced1 = unpriced1, oldest0 = oldest0, oldest1 = oldest1,
        disenchants = disenchants, withEnch = withEnch,
        hour = withEnch and hour1 or hour0, copper = withEnch and figure1 or figure0,
        oldest = withEnch and oldest1 or oldest0,
        unpriced = withEnch and unpriced1 or unpriced0, lacked = lacked }
end

function F.context(basis, vendor, memo)
    local ctx = { memo = type(memo) == "table" and memo or BBB:FarmsPaintMemo(), vendor = vendor }
    ctx.basis = (basis == "buyout" or basis == "market") and basis or BBB:FarmsBasis()
    ctx.on = BBB.IN_GAME_PRICE_DELIVERY_ENABLED == true
    local ok, missing, realm, faction = F.identity()
    ctx.identity = { ok = ok, missing = missing, realm = realm, faction = faction }
    ctx.gate = ctx.on and ok
    return ctx
end

-- The quote behind each age the page shows, so that `BBB:FarmsReword` can word it again without
-- ranking.
F.ages = setmetatable({}, { __mode = "k" })

-- A figure's still source-and-age words as the clock reads them now (`bare`: without "updated"); its
-- age alone where no one quote is behind it.
function F.words(src, bare)
    if src == nil then return nil end
    if src.quote == nil then return F.rule.text(F.shared("AgeSinceText", src.at)) end
    return F.rule.text(F.shared("PriceAgeText", src.quote, src.figure, true, bare == true))
end

-- An oldest figure as a header or a detail carries it: its stamp and its age ("22 m ago", the
-- source before it where that is a scan), no quote.
function F.stamp(oldest)
    if oldest == nil then return nil end
    local stamp = { at = oldest.at, text = F.words(oldest, true) or oldest.text }
    F.ages[stamp] = oldest
    return stamp
end

--- What an hour of `yield` (item id to units) is worth in copper, or nil where no figure may be
--- drawn.
--- - `basis` is "market" or "buyout", both after the auction house's cut; nil takes the character's
---   choice.
--- - `vendor` maps an item id to a vendor's pay for one; `bare` counts auction figures alone.
--- - Also answers the oldest auction figure counted and whether any item lacked one.
function BBB:FarmHourValue(yield, basis, vendor, memo, bare)
    if type(yield) ~= "table" then return nil, nil, true, { unpriced = 0, vendorOnly = 0 } end
    local ctx = F.context(basis, type(vendor) == "table" and vendor or nil, memo)
    if not ctx.on then return nil, nil, true, { unpriced = 0, vendorOnly = 0 } end
    local total, oldest, lacked, info = F.hourValue(yield, ctx, bare == true)
    if ctx.memo.broken then return nil, nil, true, info end
    return floor(total + 0.5), oldest, lacked, info
end

--- Rounds to two significant figures (46,490 is 46,000), and answers nil under one silver. Every
--- farm figure on screen goes through it.
function BBB.FarmRound(copper)
    if type(copper) ~= "number" or copper ~= copper or copper <= 0 or copper >= C.COPPER_MAX * 1000 then
        return nil
    end
    local step = 1
    while copper >= 100 * step do step = step * 10 end
    local shown = floor(copper / step + 0.5) * step
    return shown >= 100 and shown or nil
end

function BBB:FarmsPaintMemo()
    local memo = F.shared("CraftQuoteMemo")
    if type(memo) ~= "table" then
        memo = { figures = {}, reads = 0, open = nil, closed = false, broken = false }
    end
    memo.items = {}
    return memo
end

-- ── Farms ───────────────────────────────────────────────────────────────────

function F.document()
    local yields = BBB.FarmYields
    if type(yields) ~= "table" or not callable(yields.shipped) then return nil end
    local ok, doc = pcall(yields.shipped)
    return ok and type(doc) == "table" and doc or nil
end

function F.instancesDoc()
    local docs = rawget(BBB, "FarmDocuments")
    if type(docs) ~= "table" or not callable(docs.instancesInUse) then return nil end
    local ok, doc = pcall(docs.instancesInUse)
    if not ok then return nil end
    local plain = BBB.PlainValue(doc)
    if type(plain) ~= "table" then return nil end
    local farms = BBB.PlainValue(rawget(plain, "farms"))
    return type(farms) == "table" and plain or nil
end

function F.instancesListed()
    local docs = rawget(BBB, "FarmDocuments")
    if type(docs) ~= "table" or not callable(docs.instancesListed) then return false end
    local ok, listed = pcall(docs.instancesListed)
    return ok and listed == true
end

function F.disenchant()
    local word = F.shared("DisenchantKnownState")
    if word == "known" or word == "unlearned" or word == "unknown" then return word end
    return "unknown"
end

-- Whether the client can name a dungeon. No map has the id 65535, so a client that names it ignores
-- the id and would give every dungeon a wrong name. Only a clear answer is kept for the session.
function F.instanceNamesById()
    if F.unknownZone ~= nil then return F.unknownZone end
    local state, text = F.ask("GetRealZoneText", C.MAP_MAX)
    if state ~= "read" then return true end
    if text == nil or text == "" then
        F.unknownZone = true
        return true
    end
    if F.rule.text(text) ~= nil then
        F.unknownZone = false
        return false
    end
    return true
end

-- What of the mix this character can gather. A node of unknown skill counts in full, one above the
-- character's rank not at all.
function F.kinds(doc, farm, held)
    local out, at, unknown, unmet, total = {}, {}, 0, 0, 0
    for _, entry in ipairs(farm.mix) do
        local node = doc.nodes[entry.id]
        if node ~= nil then
            local counts = true
            if node.reqSkill == 0 then
                unknown = unknown + entry.pct
            elseif held.state == "rank" and node.reqSkill > held.rank then
                counts = false
                unmet = unmet + entry.pct
            end
            total = total + entry.pct
            -- A mix can name one node more than once.
            local kind = at[entry.id]
            if kind == nil then
                kind = { node = node, pct = 0, counts = counts }
                at[entry.id] = kind
                out[#out + 1] = kind
            end
            kind.pct = kind.pct + entry.pct
            kind.share = kind.pct / 100
        end
    end
    return out, unknown, unmet, total
end

-- A farm's units an hour by item (steady items alone), what an hour of its coin and vendor
-- goods brings, the vendor figures its document carries and, last, the units an hour of a
-- character who can gather every node kind (the first table where this one can).
function F.hourly(doc, farm, who)
    local yield, vendor, base = {}, {}, 0
    local extra, every = {}, yield
    local function add(list, scale)
        for _, it in ipairs(list) do
            yield[it.item] = (yield[it.item] or 0) + it.units * scale
            if it.vendor ~= nil and vendor[it.item] == nil then vendor[it.item] = it.vendor end
        end
    end
    if farm.kind == "k" then
        add(farm.steady, farm.pace)
        base = farm.pace * (farm.coin + farm.grey + farm.gear)
    else
        local kinds, unknown, unmet, total = F.kinds(doc, farm, who.lines[farm.kind] or { state = "unread" })
        for _, kind in ipairs(kinds) do
            if kind.counts then add(kind.node.steady, farm.pace * kind.share) end
        end
        if unmet > 0 then
            every = {}
            for _, kind in ipairs(kinds) do
                for _, it in ipairs(kind.node.steady) do
                    every[it.item] = (every[it.item] or 0) + it.units * farm.pace * kind.share
                end
            end
        end
        extra.unknown, extra.unmet, extra.total = unknown, unmet, total
    end
    return yield, base, vendor, extra, every
end

-- A kill area's creatures, the most killed first: { id, pct }, its share of the kills in whole
-- percent, one the document names twice as one. Of two that read alike the document lists first the
-- one killed more, so its order stands.
function F.creatures(farm)
    local out, at, first = {}, {}, {}
    for _, entry in ipairs(farm.mix) do
        local held = at[entry.id]
        if held ~= nil then
            held.pct = held.pct + entry.pct
        elseif entry.pct > 0 then
            held = { id = entry.id, pct = entry.pct }
            at[entry.id], out[#out + 1] = held, held
            first[held] = #out
        end
    end
    sort(out, function(a, b)
        if a.pct ~= b.pct then return a.pct > b.pct end
        return first[a] < first[b]
    end)
    return out
end

-- Answers whether the farm fits and why not; nil while the character is not read. High creatures
-- fail a kill area, but never a gathering farm.
function F.fit(farm, who, extra)
    local level = who.level
    if farm.kind == "d" then
        if level == nil then return false, "unread" end
        if level < farm.level then return false, "level" end
        if farm.method == 2 then
            if who.class == nil then return false, "unread" end
            if who.class ~= "ROGUE" then return false, "rogue" end
        end
        return true
    end
    if farm.kind == "k" then
        if level == nil or who.faction == nil then return nil end
        local bits = farm.flags % 4
        if bits ~= 0 and floor(bits / C.FACTION_BIT[who.faction]) % 2 == 0 then
            return false, "faction"
        end
        if farm.elitePct >= C.ELITE_PCT then
            if farm.lvlMax > 0 and farm.lvlMax > level - C.UNDER then return false, "elite" end
            return true
        end
        if farm.lvlMax > 0 and farm.lvlMax > level + C.OVER then return false, "level" end
        return true
    end
    local held = who.lines[farm.kind]
    if level == nil or held == nil or held.state == "unread" then return nil end
    if held.state == "none" then return false, "profession" end
    local total = extra.total or 0
    if total == 0 or (extra.unmet or 0) * 100 >= total * C.UNMET_SHARE then return false, "skill" end
    return true
end

function F.zone(map)
    local held = F.zones[map]
    if held ~= nil then return held end
    local instance = F.instanceId(map)
    local name
    if instance ~= nil then
        local state, text = F.ask("GetRealZoneText", instance)
        name = state == "read" and F.rule.text(text) or nil
    else
        local state, info = F.ask("C_Map.GetMapInfo", map)
        name = state == "read" and type(info) == "table" and F.rule.text(BBB.PlainValue(info.name)) or nil
    end
    F.zones[map] = name
    return name
end

function F.instanceRow(farm, ctx, who, disenchant)
    local zone = F.zone(farm.map)
    if zone == nil then return nil end
    local val = F.instanceValue(farm, ctx, disenchant)
    local row = { id = farm.id, kind = "d", map = farm.map, method = farm.method, farm = farm,
        yield = val.yield, val = val, vendor = {}, oldest = val.oldest, lacked = val.lacked,
        info = { unpriced = val.unpriced, vendorOnly = 0 }, extra = {} }
    row.figures = { without = ctx.figures and val.figure0 or nil,
        with = ctx.figures and val.figure1 or nil,
        ranks = val.withEnch and "with" or "without",
        disenchants = val.disenchants }
    if ctx.figures then
        row.hour = val.hour
        row.copper = val.copper
    end
    row.name = { zone = zone }
    row.fit = { level = farm.level, rogue = farm.method == 2 }
    row.needs = { level = farm.level, rogue = farm.method == 2 }
    row.fits, row.reason = F.fit(farm, who)
    row.adjPct, row.unpriced = farm.adjPct, val.unpriced > 0
    if farm.adjPct < C.THIN then
        row.mark = "thin"
    elseif val.unpriced > 0 then
        row.mark = "unpriced"
    end
    local ids = F.ids(val.yield)
    sort(ids, function(a, b)
        if val.yield[a] ~= val.yield[b] then return val.yield[a] > val.yield[b] end
        return a < b
    end)
    row.items = {}
    for i = 1, math.min(C.LEADS, #ids) do row.items[i] = ids[i] end
    return row
end

function F.instances(idoc, ctx, who)
    local out = {}
    if #idoc.farms == 0 or not F.instanceNamesById() then return out end
    local st, _, token = F.ask("UnitClass", "player")
    who.class = st == "read" and F.rule.class(token) or nil
    local disenchant = F.disenchant()
    for _, farm in ipairs(idoc.farms) do
        if type(farm) == "table" and farm.kind == "d" and type(farm.map) == "string" then
            local row = F.instanceRow(farm, ctx, who, disenchant)
            if row ~= nil then out[#out + 1] = row end
            F.turn()
        end
    end
    return out
end

function F.row(doc, farm, ctx, who)
    local yield, base, vendor, extra, every = F.hourly(doc, farm, who)
    ctx.vendor = vendor
    local itemsCopper, oldest, lacked, info = F.hourValue(yield, ctx)
    local row = { id = farm.id, kind = farm.kind, map = farm.map, farm = farm, yield = yield, every = every,
        vendor = vendor, oldest = oldest, lacked = lacked, info = info, extra = extra }
    if ctx.figures then
        local hour = itemsCopper + base
        row.hour = hour
        -- A float sum a hair under a whole copper counts as that copper.
        row.copper = floor(hour * farm.adjPct / 100 + C.EPS)
    end
    row.name = { zone = F.zone(farm.map),
        lead = farm.kind == "k" and farm.steady[1] and farm.steady[1].item or nil }
    if farm.kind == "k" then
        row.fit = { min = farm.lvlMin, max = farm.lvlMax }
    else
        row.fit = { profession = farm.kind == "m" and "mining" or "herbalism", danger = farm.lvlMax }
        if who.level ~= nil and farm.lvlMax > 0 and farm.lvlMax > who.level + C.OVER then
            row.fit.over = true
        end
    end
    if who.missing[1] == nil then row.fits, row.reason = F.fit(farm, who, extra) end
    row.adjPct, row.unpriced = farm.adjPct, info.unpriced > 0
    row.elite = farm.kind == "k" and farm.elitePct >= C.ELITE_PCT or nil
    if farm.kind ~= "k" then row.needs = F.needs(doc, farm, who) end
    if farm.x ~= 0 or farm.y ~= 0 then row.where = { x = farm.x, y = farm.y } end
    if farm.kind == "k" and farm.elitePct >= C.ELITE_PCT then
        row.mark = "elite"
    elseif (extra.unknown or 0) > 0 then
        row.mark = "skill"
    elseif farm.adjPct < C.THIN then
        row.mark = "thin"
    elseif info.unpriced > 0 then
        row.mark = "unpriced"
    end
    local ids = F.ids(yield)
    sort(ids, function(a, b)
        if yield[a] ~= yield[b] then return yield[a] > yield[b] end
        return a < b
    end)
    row.items = {}
    for i = 1, math.min(C.LEADS, #ids) do row.items[i] = ids[i] end
    return row
end

-- The website's Gold farms page sorts the same way, down to the rounding, so change both together.
-- `addon/tests/fixtures/farms/` holds the shared cases.
function F.before(a, b)
    local ac, bc = a.copper or -1, b.copper or -1
    if ac ~= bc then return ac > bc end
    local af, bf = a.farm or C.LOOP_BAND, b.farm or C.LOOP_BAND
    if af.lvlMin ~= bf.lvlMin then return af.lvlMin < bf.lvlMin end
    if af.lvlMax ~= bf.lvlMax then return af.lvlMax < bf.lvlMax end
    return F.bytesBefore(a.id, b.id)
end

-- Compares bytes, because Lua's `<` on strings follows the client's collation and the website's
-- order does not.
function F.bytesBefore(a, b)
    for i = 1, math.min(#a, #b) do
        local x, y = a:byte(i), b:byte(i)
        if x ~= y then return x < y end
    end
    return #a < #b
end

-- ── Loops ───────────────────────────────────────────────────────────────────

-- The least skill any node that holds the ore needs; 0 is unknown.
function F.oreSkills(doc)
    local need = {}
    for _, node in pairs(doc and doc.nodes or {}) do
        if node.prof == "m" then
            for _, it in ipairs(node.steady) do
                local held = need[it.item]
                if node.reqSkill > 0 and (held == nil or held == 0 or node.reqSkill < held) then
                    need[it.item] = node.reqSkill
                elseif held == nil then
                    need[it.item] = 0
                end
            end
        end
    end
    return need
end

function F.loopFit(needs, minable, who)
    local held = who.lines.m
    if who.level == nil or held == nil or held.state == "unread" then return nil end
    if held.state == "none" then return false, "profession" end
    if not minable or (held.state == "rank" and needs.skill ~= nil and held.rank < needs.skill) then
        return false, "skill"
    end
    return true
end

-- Leaves out what is above the character's rank and counts an unknown skill in full, as `F.kinds`
-- does.
function F.minable(yield, need, who)
    local held = who.lines.m or { state = "unread" }
    local out, any = {}, false
    for id, units in pairs(yield) do
        local req = need[id] or 0
        if not (held.state == "rank" and req > 0 and req > held.rank) then
            out[id], any = units, true
        end
    end
    return out, any
end

-- Nil for a route of the wrong shape. The figure is drawn only where every ore the character can
-- mine has an auction price, and never uses a vendor's.
function F.loop(map, route, ctx, who, need)
    if type(route) ~= "table" or C.ROUTES[route.id] == nil or type(route.yield) ~= "table"
        or type(route.items) ~= "table" then
        return nil
    end
    local lap, spots = route.lap, whole(route.spots, 1, C.COUNT_MAX)
    if type(lap) ~= "number" or lap ~= lap or lap <= 0 or lap >= 86400 or spots == nil then return nil end
    local yield, ores = {}, {}
    for id, units in pairs(route.yield) do
        if whole(id, 1, C.ID_MAX) and type(units) == "number" and units == units and units >= 0
            and units <= C.COUNT_MAX then
            yield[id] = units
        end
    end
    for _, ore in ipairs(route.items) do
        if whole(ore, 1, C.ID_MAX) then ores[#ores + 1] = ore end
    end
    ctx.vendor = nil
    local own, minable = F.minable(yield, need, who)
    local total, oldest, lacked, info = F.hourValue(own, ctx, true)
    local row = { id = ("r:%d:%s"):format(map, route.id), kind = "r", map = map, route = route.id,
        yield = own, every = yield, skills = need, vendor = {}, lap = lap, spots = spots, info = info, extra = {} }
    -- `places` and the centre are read only when asked for: reading a route's spots is slow, and
    -- ranking does not need them.
    local function places()
        local held = rawget(row, "places")
        if held == nil then
            held = route.places
            if type(held) ~= "table" or #held % 2 ~= 0 then held = {} end
            for _, v in ipairs(held) do
                if type(v) ~= "number" or v ~= v or v < 0 or v > 1 then
                    held = {}
                    break
                end
            end
            row.places = held
        end
        return held
    end
    setmetatable(row, { __index = function(_, k)
        if k == "places" then return places() end
    end })
    row.where = setmetatable({}, { __index = function(centre, k)
        if k ~= "x" and k ~= "y" then return nil end
        local held = places()
        if #held < 2 then return nil end
        local sx, sy, n = 0, 0, #held / 2
        for i = 1, #held - 1, 2 do sx, sy = sx + held[i], sy + held[i + 1] end
        centre.x, centre.y = floor(sx / n * 100 + 0.5), floor(sy / n * 100 + 0.5)
        return rawget(centre, k)
    end })
    if ctx.figures and not lacked and oldest ~= nil then
        row.copper, row.hour, row.oldest = floor(total + 0.5), total, oldest
    end
    row.name = { zone = F.zone(map), size = route.id }
    row.fit = { profession = "mining", danger = 0 }
    row.needs = F.loopNeeds(ores, yield, need)
    if who.missing[1] == nil then row.fits, row.reason = F.loopFit(row.needs, minable, who) end
    row.adjPct, row.unpriced = 100, lacked
    row.minutes = math.max(1, floor(lap / 60 + 0.5))
    row.mark = "modelled"
    sort(ores, function(a, b)
        local ay, by = own[a] or 0, own[b] or 0
        if ay ~= by then return ay > by end
        return a < b
    end)
    row.items = {}
    for _, ore in ipairs(ores) do
        if own[ore] ~= nil and #row.items < C.LEADS then row.items[#row.items + 1] = ore end
    end
    return row
end

-- The highest skill among ores that make up a quarter or more of the loop's units.
function F.loopNeeds(ores, yield, need)
    local total, skill, unknown = 0, 0, false
    for _, ore in ipairs(ores) do total = total + (yield[ore] or 0) end
    for _, ore in ipairs(ores) do
        if total > 0 and (yield[ore] or 0) / total >= C.QUARTER then
            local req = need[ore] or 0
            if req == 0 then
                unknown = true
            elseif req > skill then
                skill = req
            end
        end
    end
    return { profession = "mining", skill = skill > 0 and skill or nil, unknown = unknown }
end

function F.instanceLead(row, ctx)
    local best, bestGold, bestUnits = nil, -1, -1
    local val = row.val
    for _, e in ipairs(val.rows) do
        if e.perHour > 0 then
            local gold = -1
            if ctx.figures then
                local worth = val.withEnch and e.worth1 or e.worth0
                if worth ~= nil then gold = e.perHour * worth end
            end
            if gold > bestGold or (gold == bestGold and e.perHour > bestUnits) then
                best, bestGold, bestUnits = e.item, gold, e.perHour
            end
        end
    end
    return best
end

-- The item worth the most gold an hour, or the one with the most units where no figure may be read.
function F.leadOf(row, ctx)
    if row.kind == "d" then return F.instanceLead(row, ctx) end
    local best, bestGold, bestUnits = nil, -1, -1
    for _, id in ipairs(F.ids(row.yield)) do
        local units, gold = row.yield[id], -1
        if ctx.figures then
            local fig = F.item(ctx.memo, id, ctx.basis, row.vendor and row.vendor[id], ctx.gate,
                row.kind == "r")
            if fig.copper ~= nil then gold = units * fig.copper end
        end
        if gold > bestGold or (gold == bestGold and units > bestUnits) then
            best, bestGold, bestUnits = id, gold, units
        end
    end
    return best
end

-- For a farm whose nodes are all above the character's skill.
function F.mainNode(doc, farm)
    local best, share = nil, -1
    for _, kind in ipairs((F.kinds(doc, farm, { state = "unread" }))) do
        local first = kind.node.steady[1]
        if first ~= nil and kind.share > share then best, share = first.item, kind.share end
    end
    return best
end

-- For a loop with no ore the character can mine.
function F.mostUnits(yield)
    local best, most = nil, 0
    for _, id in ipairs(F.ids(yield)) do
        if yield[id] > most then best, most = id, yield[id] end
    end
    return best
end

function F.loops(doc, ctx, who)
    local rows, seen, need = {}, {}, nil
    local zones = F.shared("FarmRouteZones")
    if type(zones) ~= "table" then return rows end
    for _, raw in ipairs(zones) do
        local map = F.rule.map(raw)
        local routes = map and F.shared("FarmRoutes", map) or nil
        if type(routes) == "table" then
            need = need or F.oreSkills(doc)
            for _, route in ipairs(routes) do
                local row = F.loop(map, route, ctx, who, need)
                if row ~= nil and not seen[row.id] then
                    seen[row.id] = true
                    rows[#rows + 1] = row
                end
                F.turn()
            end
        end
    end
    return rows
end

function F.rank(memo)
    local doc = F.document()
    local ctx = F.context(nil, nil, memo)
    ctx.figures = ctx.on
    local who = F.character(ctx.identity.faction)
    -- Tells the page whether this paint may read a price at all.
    ctx.memo.gated = ctx.gate
    F.turn()
    local rows = {}
    if doc ~= nil then
        for _, farm in ipairs(BBB.FarmYields.allFarms(doc)) do
            rows[#rows + 1] = F.row(doc, farm, ctx, who)
            F.turn()
        end
    end
    for _, row in ipairs(F.loops(doc, ctx, who)) do rows[#rows + 1] = row end
    local idoc = F.instancesDoc()
    if idoc ~= nil then
        for _, row in ipairs(F.instances(idoc, ctx, who)) do rows[#rows + 1] = row end
    end
    -- A source closed during the paint, so every figure and its age go.
    if ctx.memo.broken then
        ctx.figures = false
        for _, row in ipairs(rows) do
            row.copper, row.hour, row.oldest = nil, nil, nil
            if row.figures ~= nil then row.figures.without, row.figures.with = nil, nil end
        end
    end
    -- A loop's hover shows its zone's measured mining farm beside the loop's own figure.
    local mining = {}
    for _, row in ipairs(rows) do
        if row.kind == "k" then
            row.lead = row.name.lead
        elseif row.kind == "d" then
            row.lead = F.instanceLead(row, ctx)
        else
            row.lead = F.leadOf(row, ctx)
            if row.lead == nil and row.kind == "r" then
                row.lead = F.mostUnits(row.every)
            elseif row.lead == nil then
                row.lead = F.mainNode(doc, row.farm)
            end
        end
        if row.kind == "m" then mining[row.map] = row end
    end
    for _, row in ipairs(rows) do
        if row.kind == "r" then row.measuredRow = mining[row.map] or false end
    end
    sort(rows, F.before)
    -- Kill areas of one zone with the same lead item are told apart by level band, then by
    -- position.
    local seen, banded = {}, {}
    for _, row in ipairs(rows) do
        if row.kind == "k" then
            local key = row.map .. ":" .. tostring(row.name.lead)
            seen[key] = (seen[key] or 0) + 1
        end
    end
    for _, row in ipairs(rows) do
        if row.kind == "k" and seen[row.map .. ":" .. tostring(row.name.lead)] > 1 then
            row.name.band = { min = row.farm.lvlMin, max = row.farm.lvlMax }
            row.bandKey = row.map .. ":" .. tostring(row.name.lead) .. ":" .. row.farm.lvlMin .. "-" .. row.farm.lvlMax
            banded[row.bandKey] = (banded[row.bandKey] or 0) + 1
        end
    end
    for _, row in ipairs(rows) do
        if row.bandKey ~= nil and banded[row.bandKey] > 1 and row.where ~= nil then
            row.name.where = { x = row.where.x, y = row.where.y }
        end
    end
    return rows, ctx, who, doc, idoc
end

function F.prices(ctx)
    if not ctx.on then return "off", "off" end
    if not ctx.identity.ok then return "unavailable" end
    if ctx.memo.broken then return "closed", F.shared("CraftNoFiguresLapsedCause") end
    if ctx.memo.open == nil then return "vendor_only", F.shared("CraftNoFiguresLapsedCause") end
    return "priced"
end

-- The player's own zone first, unnamed ones last.
function F.zoneList(maps)
    local here = BBB:FarmsPlayerMap()
    local out = {}
    for i, map in ipairs(maps) do out[i] = { map = map, name = F.zone(map) } end
    sort(out, function(a, b)
        if (a.map == here) ~= (b.map == here) then return a.map == here end
        if (a.name == nil) ~= (b.name == nil) then return a.name ~= nil end
        if a.name ~= nil and a.name ~= b.name then return a.name < b.name end
        local an, bn = type(a.map) == "number", type(b.map) == "number"
        if an ~= bn then return an end
        return a.map < b.map
    end)
    return out
end

-- A row as the view reads it. `copper` is nil where no figure is drawn. `fits` is nil while the
-- character is not read. `lap` is in seconds and `where` in whole map percent. `measured` belongs
-- to a loop: its zone's mining farm, or false where there is none.
function F.public(row)
    local measured = nil
    if row.kind == "r" then measured = row.measuredRow and { copper = row.measuredRow.copper } or false end
    local figures = nil
    if row.kind == "d" and type(row.figures) == "table" then
        figures = { without = row.figures.without, with = row.figures.with,
            ranks = row.figures.ranks, disenchants = row.figures.disenchants }
    end
    if row.kind == "k" and row.killed == nil then row.killed = F.creatures(row.farm) end
    local killed = row.killed and row.killed[1] or nil
    return { id = row.id, kind = row.kind, map = row.map, route = row.route, method = row.method,
        name = row.name, fit = row.fit, fits = row.fits, reason = row.reason, copper = row.copper,
        figures = figures, mark = row.mark, items = row.items, lap = row.lap, spots = row.spots,
        adjPct = row.adjPct, elite = row.elite, unpriced = row.unpriced, needs = row.needs,
        where = row.where, minutes = row.minutes, lead = row.lead, measured = measured,
        creature = killed and killed.id or nil }
end

-- How many of `item` an active hour row `row` gives after its thin-data factor, 0 for none, and
-- whether this character can gather it there: one whose nodes ask more skill is counted for a
-- character who has it.
function F.gives(row, item)
    local own, all = row.yield[item] or 0, (row.every or row.yield)[item] or 0
    return (own > 0 and own or all) * (row.adjPct or 100) / 100, own > 0
end

-- The least skill that gathers `item` at gathering farm or loop `row`; nil where none is known.
function F.asks(doc, row, item)
    local least = row.kind == "r" and row.skills[item] or 0
    for _, kind in ipairs(row.farm and F.kinds(doc, row.farm, { state = "unread" }) or {}) do
        local skill = kind.node.reqSkill
        for _, it in ipairs(kind.node.steady) do
            if it.item == item and skill > 0 and (least == 0 or skill < least) then least = skill end
        end
    end
    return least > 0 and least or nil
end

-- F.public's row under the item the list is held to, where it is held to one: how many of it the row
-- gives, and where this character lacks the skill for it there a row that does not fit, whose Needs is
-- the skill that item asks.
function F.listed(doc, row)
    local shown, item = F.public(row), F.only and F.only.item or nil
    if item == nil then return shown end
    local held, own = F.gives(row, item)
    shown.held = held
    if held > 0 and not own then
        shown.fits, shown.reason = false, "skill"
        shown.needs = { profession = row.fit.profession, skill = F.asks(doc, row, item) }
    end
    return shown
end

-- The rows of a list held to an item, the most of it an active hour first, the model's own order
-- (F.before) between two that give as many.
function F.byItem(rows)
    local at = {}
    for i, row in ipairs(rows) do at[row] = i end
    sort(rows, function(a, b)
        if a.held ~= b.held then return a.held > b.held end
        return at[a] < at[b]
    end)
end

function F.headerDate(doc, yieldFarms, idoc, dungeonFarms)
    local hasYield = yieldFarms > 0 and doc ~= nil
    local hasInst = dungeonFarms > 0 and idoc ~= nil
    if hasYield and hasInst then
        if type(idoc.to) == "string" and (type(doc.to) ~= "string" or F.bytesBefore(idoc.to, doc.to)) then
            return idoc
        end
        return doc
    end
    if hasYield then return doc end
    if hasInst then return idoc end
    return nil
end

function F.build(memo)
    local rows, ctx, who, doc, idoc = F.ranked(memo)
    F.turn()
    local dungeons = false
    for _, row in ipairs(rows) do
        if row.kind == "d" then dungeons = true break end
    end
    local filters = BBB:FarmsFilters(dungeons)
    local prices, cause = F.prices(ctx)
    local item = filters.item
    local vm = { prices = prices, cause = cause, rows = {}, routes = {}, dungeons = dungeons, item = item,
        fit = who.missing[1] and "unknown" or "read",
        fitMissing = who.missing, missing = prices == "unavailable" and ctx.identity.missing or nil }
    local anyFit, oldest, auction, yieldFarms, dungeonFarms, loops, figured = false, nil, false, 0, 0, 0, false
    local zones, zoned = {}, {}
    for _, row in ipairs(rows) do
        if row.kind == "d" then
            dungeonFarms = dungeonFarms + 1
        elseif row.kind ~= "r" then
            yieldFarms = yieldFarms + 1
        end
        -- Held to an item, a farm that does not give it is no part of the list: not its zones, nor
        -- whether anything fits.
        local held, own = nil, true
        if item ~= nil then held, own = F.gives(row, item) end
        local listed = held == nil or held > 0
        if listed and not zoned[row.map] then
            zoned[row.map] = true
            zones[#zones + 1] = row.map
        end
        -- The Mining filter also shows loops. A dungeon shows only for a character known to fit,
        -- while other farms show when the character cannot be read.
        local fits
        if row.kind == "d" then
            fits = not filters.fits or row.fits == true
        else
            fits = vm.fit == "unknown" or not filters.fits or (row.fits ~= false and own)
        end
        fits = fits and listed
        if fits then anyFit = true end
        local shown = nil
        if row.kind == "r" then
            shown = F.listed(doc, row)
            local routes = vm.routes[row.map] or {}
            routes[#routes + 1], vm.routes[row.map] = shown, routes
        end
        local kinded = filters.kinds[row.kind == "r" and "m" or row.kind]
        if kinded and (filters.zone == nil or row.map == filters.zone) then
            if fits then
                shown = shown or F.listed(doc, row)
                vm.rows[#vm.rows + 1] = shown
                if row.kind == "r" then loops = loops + 1 end
                -- Only a figure the page draws counts toward the age in the header.
                local drawn = BBB.FarmRound(row.copper) ~= nil
                if drawn then figured = true end
                if drawn and row.oldest ~= nil then
                    auction = true
                    if oldest == nil or row.oldest.at < oldest.at then oldest = row.oldest end
                end
                -- A loop's hover also draws its zone's measured farm.
                local measured = row.kind == "r" and row.measuredRow or nil
                if measured and BBB.FarmRound(measured.copper) ~= nil and measured.oldest ~= nil then
                    auction = true
                    if oldest == nil or measured.oldest.at < oldest.at then oldest = measured.oldest end
                end
            end
        end
    end
    if item ~= nil then
        F.byItem(vm.rows)
        for _, routes in pairs(vm.routes) do F.byItem(routes) end
    end
    vm.auction = auction
    vm.zone = filters.zone
    if filters.zone ~= nil and not zoned[filters.zone] then zones[#zones + 1] = filters.zone end
    vm.zones = F.zoneList(zones)
    -- "no_fit" means that nothing fits even with every kind and zone shown; "no_match" that a
    -- filter hid the rows.
    if #rows == 0 then
        vm.state = "no_farms"
    elseif #vm.rows > 0 then
        vm.state = "ranked"
    elseif not anyFit then
        vm.state = "no_fit"
    else
        vm.state = "no_match"
    end
    local stamp = F.stamp(oldest)
    if stamp == nil and figured and (prices == "priced" or prices == "vendor_only" or prices == "unavailable") then
        stamp = { vendor = true }
    end
    local farms = yieldFarms + dungeonFarms
    local dated = F.headerDate(doc, yieldFarms, idoc, dungeonFarms)
    vm.header = { farms = farms, shown = #vm.rows, loops = loops, stamp = stamp,
        to = dated and dated.to or nil, generated = dated and dated.generated or nil,
        realm = ctx.identity.realm, faction = ctx.identity.faction,
        display = F.rule.text(F.shared("GetDisplayRealmName")) }
    -- Until this rank is painted, the page still reads the one before it, so that one is kept. If
    -- this rank reads no prices, broke, or lost a source the last one had open, the old figures
    -- must go too: its memo is marked broken.
    local last = F.last
    local fresh = last ~= nil and not rawequal(last.ctx.memo, memo)
    local closed = fresh and (not ctx.gate or ctx.memo.broken or F.lost(last.ctx.memo.open, ctx.memo.open))
    if closed then last.ctx.memo.broken = true end
    F.prev = (fresh and not closed) and last or nil
    F.last = { rows = rows, ctx = ctx, who = who, doc = doc, idoc = idoc, vm = vm,
        broken = ctx.memo.broken == true }
    return vm
end

function F.lost(was, now)
    if type(was) ~= "table" or type(now) ~= "table" then return false end
    return (was.delivered and not now.delivered) or (was.scan and not now.scan) or (was.peer and not now.peer)
        or false
end

--- The page now draws `memo`'s paint, so the rank before it is let go.
function BBB:FarmsPainted(memo)
    if memo == nil or (F.last ~= nil and rawequal(F.last.ctx.memo, memo)) then F.prev = nil end
end

--- Call it only while the page shows. Values the view must handle:
--- - `state`: "ranked", "no_farms", "no_fit", "no_match" or "error" (nothing else is set).
--- - `prices`: "priced", "vendor_only" (no price source open), "unavailable" (`missing` names what
---   was not read), "off" or "closed". The last two draw no figure.
--- - `fit`: "unknown" while the character is not read; `fitMissing` says what is missing.
--- - `item`: where set, each row gives it, the most an hour first, and `held` says how many.
--- - `routes`: every zone's loops by map, whatever the filters leave out of the list.
function BBB:FarmsViewModel(memo)
    F.dirty = false
    pcall(F.check)
    local ok, vm = pcall(F.build, memo)
    if ok then return vm end
    return { state = "error", rows = {}, header = { farms = 0, shown = 0 } }
end

function F.holds(held, memo)
    return held ~= nil and memo ~= nil and rawequal(memo, held.ctx.memo) and (memo.broken == true) == held.broken
end

-- Reuses the rank `memo` was painted from, so that a detail shows the list's own figures; otherwise
-- ranks afresh.
function F.ranked(memo)
    local held = F.holds(F.last, memo) and F.last or F.holds(F.prev, memo) and F.prev or nil
    if held ~= nil then return held.rows, held.ctx, held.who, held.doc, held.idoc end
    return F.rank(memo)
end

-- `factor` is the thin-data factor in whole percent, which lowers `count`. `wordless` leaves out
-- the ages.
function F.yieldRows(yield, vendor, factor, ctx, bare, wordless)
    local rows, share = {}, (factor or 100) / 100
    for _, item in ipairs(F.ids(yield)) do
        local fig = F.item(ctx.memo, item, ctx.basis, vendor and vendor[item], ctx.gate, bare)
        local auction = ctx.figures and fig.basis ~= "vendor" and fig.copper ~= nil
        local count = yield[item] * share
        local copper = ctx.figures and fig.copper or nil
        local entry = { kind = "item", id = item, perHour = yield[item], count = count,
            copper = copper, gold = copper and count * copper or nil,
            basis = ctx.figures and fig.basis or nil, other = auction and fig.other == true,
            at = auction and fig.at or nil, vendor = fig.vendor }
        if auction and not wordless then
            entry.age, entry.short = F.words(fig) or fig.age, F.words(fig, true)
            F.ages[entry] = fig
        end
        rows[#rows + 1] = entry
    end
    sort(rows, function(a, b)
        local aw, bw = a.gold or -1, b.gold or -1
        if aw ~= bw then return aw > bw end
        return a.id < b.id
    end)
    return rows
end

-- The same rows for any `yield`. A view reads a breakdown through `BBB:FarmsDetail` instead.
function F.yieldRowsAt(yield, factor, vendor, memo)
    if type(yield) ~= "table" then return {} end
    local ctx = F.context(nil, type(vendor) == "table" and vendor or nil, memo)
    ctx.figures = ctx.on
    local rows = F.yieldRows(yield, ctx.vendor, factor, ctx)
    if ctx.memo.broken then
        for _, row in ipairs(rows) do row.copper, row.gold, row.age, row.short = nil, nil, nil, nil end
    end
    return rows
end

function F.instanceBreakdownRows(row, ctx, wordless)
    local val = row.val
    local factor = row.farm and row.farm.adjPct or 100
    local rows, share = {}, factor / 100
    for _, e in ipairs(val.rows) do
        if e.perHour > 0 then
            local worth = val.withEnch and e.worth1 or e.worth0
            local source = val.withEnch and e.source1 or e.source0
            local src = val.withEnch and e.src1 or e.src0
            local auction = ctx.figures and src ~= nil and worth ~= nil
            local count = e.perHour * share
            local copper = ctx.figures and worth or nil
            local basis = ctx.figures and source or nil
            local entry = { kind = "item", id = e.item, perHour = e.perHour, count = count,
                copper = copper, gold = copper and count * copper or nil, basis = basis,
                other = auction and src.other == true, at = auction and src.at or nil,
                vendor = e.vendor, material = basis == "disenchant" and e.material or nil }
            if auction and not wordless then
                entry.age, entry.short = F.words(src) or src.age, F.words(src, true)
                F.ages[entry] = src
            end
            rows[#rows + 1] = entry
        end
    end
    sort(rows, function(a, b)
        local aw, bw = a.gold or -1, b.gold or -1
        if aw ~= bw then return aw > bw end
        return a.id < b.id
    end)
    return rows
end

-- After the thin-data factor, so that the rows' gold adds up to the farm's figure.
function F.breakdown(row, ctx)
    local farm = row.farm
    local factor = farm and farm.adjPct or 100
    local rows = row.kind == "d" and F.instanceBreakdownRows(row, ctx)
        or F.yieldRows(row.yield, row.vendor, factor, ctx, row.kind == "r")
    if farm ~= nil and (farm.kind == "k" or farm.kind == "d") and ctx.figures then
        local kills = farm.pace * factor / 100
        local goods = farm.grey + farm.gear
        if farm.coin > 0 then
            rows[#rows + 1] = { kind = "coin", count = kills, copper = farm.coin, gold = kills * farm.coin }
        end
        if goods > 0 then
            rows[#rows + 1] = { kind = "goods", count = kills, copper = goods, gold = kills * goods }
        end
    end
    return rows
end

-- The highest skill among node kinds that hold a quarter or more of the visits.
function F.needs(doc, farm, who)
    local skill, unknown = 0, false
    for _, kind in ipairs((F.kinds(doc, farm, who.lines[farm.kind] or { state = "unread" }))) do
        if kind.share >= C.QUARTER then
            if kind.node.reqSkill == 0 then
                unknown = true
            elseif kind.node.reqSkill > skill then
                skill = kind.node.reqSkill
            end
        end
    end
    return { profession = farm.kind == "m" and "mining" or "herbalism", skill = skill > 0 and skill or nil,
        unknown = unknown }
end

-- Counts chests within `yards` of any of `points` (map fractions x1, y1, ...). Nil where the marks
-- are off or the map's size is not read.
function F.chests(map, points, yards)
    if type(points) ~= "table" or #points < 2 then return nil end
    local places = F.shared("ChestPlacesShown", map)
    if type(places) ~= "table" then return nil end
    local w, h = F.shared("FarmMapYards", map)
    if type(w) ~= "number" or type(h) ~= "number" or w <= 0 or h <= 0 then return nil end
    local count, reach = 0, yards * yards
    -- A quick test first: a chest outside this box is near none of the points.
    local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
    for j = 1, #points - 1, 2 do
        local x, y = points[j], points[j + 1]
        if x < x0 then x0 = x end
        if x > x1 then x1 = x end
        if y < y0 then y0 = y end
        if y > y1 then y1 = y end
    end
    x0, x1, y0, y1 = x0 - yards / w, x1 + yards / w, y0 - yards / h, y1 + yards / h
    for i = 1, #places - 1, 2 do
        local px, py = BBB.PlainValue(places[i]), BBB.PlainValue(places[i + 1])
        if type(px) == "number" and type(py) == "number" and px >= 0 and px <= 1 and py >= 0 and py <= 1
            and px >= x0 and px <= x1 and py >= y0 and py <= y1 then
            local cx, cy = px * w, py * h
            for j = 1, #points - 1, 2 do
                local dx, dy = points[j] * w - cx, points[j + 1] * h - cy
                if dx * dx + dy * dy <= reach then
                    count = count + 1
                    break
                end
            end
        end
    end
    return count
end

function F.onMap(rows, map)
    local n = 0
    for _, row in ipairs(rows) do
        if row.map == map then n = n + 1 end
    end
    return n
end

function F.chestsOf(ctx, row, points, yards)
    local memo = ctx.memo
    memo.farmChests = memo.farmChests or {}
    local held = memo.farmChests[row.id]
    if held == nil then
        held = F.chests(row.map, points, yards) or false
        memo.farmChests[row.id] = held
    end
    return held or nil
end

function F.detail(id, memo)
    local rows, ctx, who, doc = F.ranked(memo)
    local prices = F.prices(ctx)
    for _, row in ipairs(rows) do
        if row.id == id and row.kind == "r" then
            local out = F.listed(doc, row)
            out.prices, out.stamp, out.hover = prices, F.stamp(row.oldest), F.hoverStamp(row)
            out.lap, out.spots = row.lap, row.spots
            out.items = F.breakdown(row, ctx)
            out.yours = F.yoursOf(row, ctx)
            out.last, out.looting = F.lastRun(row.map, ctx.basis), F.looting(row.map)
            out.alone = F.onMap(rows, row.map) == 1
            out.where = { map = row.map }
            local places = row.places or {}
            if #places >= 2 then
                local sx, sy, n = 0, 0, #places / 2
                for i = 1, #places - 1, 2 do sx, sy = sx + places[i], sy + places[i + 1] end
                out.where.x, out.where.y = floor(sx / n * 100 + 0.5), floor(sy / n * 100 + 0.5)
            end
            out.chests = F.chestsOf(ctx, row, places, C.ALONG_CHESTS)
            return out
        elseif row.id == id then
            local farm = row.farm
            local out = F.listed(doc, row)
            out.prices = prices
            out.pace = floor(farm.pace * 10 + 0.5) / 10
            out.count = farm.pace * farm.adjPct / 100
            out.adjPct = farm.adjPct
            out.stamp = F.stamp(row.oldest)
            if row.hour ~= nil and farm.pace > 0 then out.unitCopper = floor(row.hour / farm.pace + C.EPS) end
            if farm.kind == "k" or farm.kind == "d" then
                out.coin, out.grey, out.gear = farm.coin, farm.grey, farm.gear
            end
            if farm.kind == "k" then out.creatures = F.creatures(farm) end
            out.items = F.breakdown(row, ctx)
            out.jackpot = F.jackpots(doc, farm, who, row.yield, ctx)
            out.yours = F.yoursOf(row, ctx)
            out.last, out.looting = F.lastRun(row.map, ctx.basis), F.looting(row.map)
            out.alone = F.onMap(rows, row.map) == 1
            if farm.kind ~= "d" then
                -- The document writes 0:0 for a farm without a place.
                local placed = farm.x ~= 0 or farm.y ~= 0
                out.where = { map = farm.map, x = placed and farm.x or nil, y = placed and farm.y or nil }
                if placed then out.chests = F.chestsOf(ctx, row, { farm.x / 100, farm.y / 100 }, C.NEAR_CHESTS) end
            end
            return out
        end
    end
    return nil
end

-- Rare drops at vendor pay, never an auction price and never part of the farm's figure. `listed`
-- are the items the breakdown already shows.
function F.jackpots(doc, farm, who, listed, ctx)
    local chance, vendor = {}, {}
    local function add(list, share)
        for _, it in ipairs(list) do
            chance[it.item] = (chance[it.item] or 0) + it.units * share
            if it.vendor ~= nil and vendor[it.item] == nil then vendor[it.item] = it.vendor end
        end
    end
    if farm.kind == "k" then
        add(farm.jackpot, 1)
    elseif farm.kind == "d" then
        add(farm.rare or {}, 1)
    elseif doc ~= nil then
        for _, kind in ipairs((F.kinds(doc, farm, who.lines[farm.kind] or { state = "unread" }))) do
            if kind.counts then add(kind.node.jackpot, kind.share) end
        end
    end
    local ids = {}
    for _, item in ipairs(F.ids(chance)) do
        if not (listed and (listed[item] or 0) > 0) then ids[#ids + 1] = item end
    end
    sort(ids, function(a, b)
        if chance[a] ~= chance[b] then return chance[a] > chance[b] end
        return a < b
    end)
    local out = {}
    for i = 1, math.min(C.JACKPOTS, #ids) do
        local item = ids[i]
        local pay = vendor[item]
        if farm.kind == "d" then
            if ctx ~= nil then
                pay = F.dungeonVendor(ctx.memo, nil, item, pay)
            elseif pay == 0 then
                pay = nil
            end
        end
        out[i] = { id = item, oneIn = math.max(1, floor(1 / chance[item] + 0.5)), vendor = pay }
    end
    return out
end

--- The row's fields, and for its detail:
--- - `pace`: units (a looted kill, a node visit) an active hour as measured; `count` the same after
---   the thin-data factor. `unitCopper`: what one unit brings, so `count` times that is the figure.
--- - `items`: the breakdown, the most gold first. `jackpot`: rare drops, one in `oneIn` units.
--- - `alone`: this is the only row on its map. `yours`: what the player looted there this session.
--- - `last`: the last finished run on that map, at that day's prices. `looting`: the running loot
---   session looted there; it outlives a `/reload`, which empties `yours`.
function BBB:FarmsDetail(id, memo)
    if type(id) ~= "string" then return nil end
    local ok, out = pcall(F.detail, id, memo)
    return ok and out or nil
end

-- The oldest auction figure a row's hover rests on, as a stamp: its own figure's, or, on a loop,
-- its zone's measured mining's where that one is older; nil where neither draws one.
function F.hoverStamp(row)
    local oldest = BBB.FarmRound(row.copper) ~= nil and row.oldest or nil
    local measured = row.kind == "r" and row.measuredRow or nil
    if measured and measured.oldest ~= nil and BBB.FarmRound(measured.copper) ~= nil
        and (oldest == nil or measured.oldest.at < oldest.at) then
        oldest = measured.oldest
    end
    return F.stamp(oldest)
end

--- A row's hover reads this rather than its whole detail: row `id`'s items under `memo` as
--- its detail's `items` lists them (no coin or vendor goods row, no words of age), and after
--- them the oldest auction figure behind what the hover says ({ at, text }, nil for none);
--- nil for an id no row holds.
function BBB:FarmsDrops(id, memo)
    if type(id) ~= "string" then return nil end
    local ok, out, stamp = pcall(function()
        local rows, ctx = F.ranked(memo)
        for _, row in ipairs(rows) do
            if row.id == id then
                local items
                if row.kind == "d" then
                    items = F.instanceBreakdownRows(row, ctx, true)
                else
                    local factor = row.farm and row.farm.adjPct or 100
                    items = F.yieldRows(row.yield, row.vendor, factor, ctx, row.kind == "r", true)
                end
                if ctx.memo.broken then
                    for _, entry in ipairs(items) do
                        entry.copper, entry.gold, entry.basis, entry.material = nil, nil, nil, nil
                    end
                    return items, nil
                end
                return items, F.hoverStamp(row)
            end
        end
        return nil
    end)
    if not ok then return nil end
    return out, stamp
end

--- The page's age tick: the words of `vm`'s stamp and of `detail` (a BBB:FarmsDetail answer:
--- its stamp, its items' ages and This session's stamp) said again in place as the clock reads
--- them now, from the figures their paint read: nothing is read or ranked. Answers whether the
--- stamp's words changed, whether an item's age did and whether the detail's own stamps did.
function BBB:FarmsReword(vm, detail)
    local ok, stamp, moved, dated = pcall(function()
        local function again(entry)
            local src = type(entry) == "table" and F.ages[entry] or nil
            if src == nil then return false end
            local words, any = F.words(src), false
            if entry.text ~= nil then
                local bare = F.words(src, true)
                if bare ~= nil and bare ~= entry.text then entry.text, any = bare, true end
            end
            if entry.age ~= nil and words ~= nil and words ~= entry.age then entry.age, any = words, true end
            if entry.short ~= nil then
                local short = F.words(src, true)
                if short ~= nil and short ~= entry.short then entry.short, any = short, true end
            end
            return any
        end
        local said = again(type(vm) == "table" and type(vm.header) == "table" and vm.header.stamp or nil)
        local shown, aged = false, false
        if type(detail) == "table" then
            local hover = again(detail.hover)
            aged = again(detail.stamp) or hover
            -- Not counted as a change: only its hover reads it.
            again(type(detail.yours) == "table" and detail.yours.stamp or nil)
            for _, entry in ipairs(type(detail.items) == "table" and detail.items or {}) do
                if again(entry) then shown = true end
            end
        end
        return said, shown, aged
    end)
    return ok and stamp == true, ok and moved == true, ok and dated == true
end

--- Whether this client offers the page: WoW Forever, not on the Hardcore ruleset.
function BBB:FarmsOffered()
    if F.shared("GetGameVersion") ~= "forever" then return false end
    return F.shared("IsForeverHardcore") ~= true
end

--- A Hardcore character can be recognised only after login, so `Core.lua`'s ruleset reset calls
--- this to take the page away.
function BBB:RetractRulesetFarms()
    local here = BBB:FarmsOffered()
    if here == (F.offeredTold ~= false) then return end
    F.offeredTold = here
    F.changed("ruleset")
end

--- A switch that cannot be read counts as on.
function BBB:FarmsOn() return F.shared("Preference", "farms") ~= false end

function BBB:FarmsSetOn(on) return F.shared("SetPreference", "farms", on == true) == true end

--- The website can take the page down through the farm off list. It then goes as if Farms were
--- switched off, with no message.
function BBB:FarmsWithheld()
    local docs = rawget(BBB, "FarmDocuments")
    if type(docs) ~= "table" or not callable(docs.withheld) then return false end
    local ok, off = pcall(docs.withheld)
    return ok and off == true
end

--- Reads only the documents' headers, so that login does not decode them.
function BBB:FarmsListed()
    local yields = BBB.FarmYields
    if type(yields) == "table" and callable(yields.listed) then
        local ok, listed = pcall(yields.listed)
        if ok and listed == true then return true end
    end
    return F.instancesListed()
end

--- Opens the documents if they are not open yet.
function BBB:FarmsHoldFarm()
    local doc = F.document()
    local yields = BBB.FarmYields
    if doc ~= nil and type(yields) == "table" and callable(yields.anyFarm) then
        local ok, any = pcall(yields.anyFarm, doc)
        if ok and any == true then return true end
    end
    local idoc = F.instancesDoc()
    return idoc ~= nil and #idoc.farms > 0
end

--- `x` and `y` are map fractions; a farm's centre is in whole percent.
function BBB:FarmAt(uiMap, x, y)
    if F.rule.map(uiMap) == nil or type(x) ~= "number" or type(y) ~= "number" then return false end
    local doc = F.document()
    if doc == nil then return false end
    local px, py = floor(x * 100 + 0.5), floor(y * 100 + 0.5)
    for _, farm in ipairs(BBB.FarmYields.farmsOf(doc, uiMap)) do
        if farm.x == px and farm.y == py then return true end
    end
    return false
end

-- ── Filters and the store ───────────────────────────────────────────────────

-- Choices saved before dungeons existed have no "d", so two of the three older kinds hidden still
-- means the third. "d" reads as "all" while no dungeon is listed, and the saved choice stays.
function F.kindOf(store, dungeonsListed)
    local off = store and type(store.off) == "string" and store.off or ""
    local hasD = off:find("d", 1, true) ~= nil
    local oldShown, oldCount = nil, 0
    for _, kind in ipairs(C.OLD_KINDS) do
        if off:find(kind, 1, true) then
            oldCount = oldCount + 1
        else
            oldShown = kind
        end
    end
    local picked
    if not hasD and oldCount == 2 then
        picked = oldShown
    else
        local shown = nil
        for _, kind in ipairs(C.KINDS) do
            if not off:find(kind, 1, true) then
                if shown ~= nil then return "all" end
                shown = kind
            end
        end
        picked = shown or "all"
    end
    if picked == "d" and not dungeonsListed then return "all" end
    return picked
end

--- The page's filters as this character keeps them: { kind ("all", or one of "k", "m", "h", "d";
--- a loop is a mining row), kinds = { k, m, h, d } (true shown), zone (uiMap or "i:<instance>"
--- held this session, nil for all), item (the one the list is held to, BBB:FarmsSetItem, nil for
--- none), fits ("Fits this character", on by default), basis ("market" by default, or "buyout") }.
--- While an item holds the list, its own kind and zone stand in the place of the page's, and so does
--- every farm asked for under it (BBB:FarmsShowUnfit).
function BBB:FarmsFilters(dungeons)
    local store = F.store(false)
    if dungeons == nil then
        dungeons = F.last ~= nil and F.last.vm ~= nil and F.last.vm.dungeons == true
    else
        dungeons = dungeons == true
    end
    local only, zone = F.only, F.zonePick
    local kind = F.kindOf(store, dungeons)
    if only ~= nil then
        kind, zone = only.kind, only.zone
        if kind == "d" and not dungeons then kind = "all" end
    end
    local kinds = {}
    for _, each in ipairs(C.KINDS) do kinds[each] = kind == "all" or kind == each end
    return { kind = kind, kinds = kinds, zone = zone, item = only and only.item or nil,
        fits = not (store and store.fitsOff == true or only and only.unfit == true),
        basis = store and store.basis == "buyout" and "buyout" or "market" }
end

function F.changed(reason)
    F.dirty = true
    for _, fn in ipairs(F.listeners) do pcall(fn, reason) end
end

--- Show one kind of row ("k", "m", "h", "d"; the mining loops with "m") or every kind ("all"):
--- stored as the kinds hidden, but kept with the item while one holds the list. Answers whether
--- it was written.
function BBB:FarmsSetKind(kind)
    if kind ~= "all" and kind ~= "k" and kind ~= "m" and kind ~= "h" and kind ~= "d" then return false end
    if F.only ~= nil then
        F.only.kind = kind
        F.changed("filters")
        return true
    end
    local store = F.store(true)
    if store == nil then return false end
    local off = ""
    if kind ~= "all" then
        for _, each in ipairs(C.KINDS) do
            if each ~= kind then off = off .. each end
        end
    end
    store.off = off ~= "" and off or nil
    F.changed("filters")
    return true
end

--- Kept in memory only, so a reload shows every zone again.
function BBB:FarmsSetZone(map)
    if map ~= nil and not F.zoneKey(map) then return false end
    if F.only ~= nil then F.only.zone = map else F.zonePick = map end
    F.changed("filters")
    return true
end

-- ── The farms that give one item ────────────────────────────────────────────

-- Every item a farm or a loop of the list gives an hour of, as a set, read off the documents once:
-- the first ask decodes the whole list. A dungeon whose name the client has not given is no row, so
-- while one is unnamed the set is read again at the next ask.
function F.given()
    if F.gave ~= nil then return F.gave end
    local out, named = {}, true
    local function take(list)
        for _, it in ipairs(list or {}) do
            if it.units > 0 then out[it.item] = true end
        end
    end
    local doc, idoc = F.document(), F.instancesDoc()
    for _, farm in ipairs(doc ~= nil and BBB.FarmYields.allFarms(doc) or {}) do
        if farm.pace > 0 then
            take(farm.steady)
            for _, entry in ipairs(farm.kind ~= "k" and farm.mix or {}) do
                if entry.pct > 0 and doc.nodes[entry.id] ~= nil then take(doc.nodes[entry.id].steady) end
            end
        end
    end
    for _, map in ipairs(F.shared("FarmRouteZones") or {}) do
        for _, route in ipairs(F.shared("FarmRoutes", map) or {}) do
            for item, units in pairs(route.yield) do
                if units > 0 then out[item] = true end
            end
        end
    end
    if idoc ~= nil and #idoc.farms > 0 and F.instanceNamesById() then
        for _, farm in ipairs(idoc.farms) do
            if F.zone(farm.map) == nil then
                named = false
            elseif farm.pace > 0 then
                take(farm.steady)
                take(farm.bound)
            end
        end
    end
    if named then F.gave = out end
    return out
end

--- Whether a farm or a loop of this session's list gives `item`, its rare drops aside: false where
--- the page is not offered, Farms is off or the list was taken down.
function BBB:FarmsGive(item)
    if whole(BBB.PlainValue(item), 1, C.ID_MAX) == nil then return false end
    if not (BBB:FarmsOffered() and BBB:FarmsOn()) or BBB:FarmsWithheld() then return false end
    local ok, given = pcall(F.given)
    return ok and given[item] == true
end

--- Hold the list to the farms that give `item`, of every kind and in every zone, the most of it an
--- active hour first, or let it go (nil), the page's own kind, zone and "Fits this character" standing
--- again. Kept in session memory alone. Answers whether it was taken: false for an item no farm gives.
function BBB:FarmsSetItem(item)
    if item == nil then
        if F.only == nil then return true end
        F.only = nil
    elseif BBB:FarmsGive(item) then
        F.only = { item = item, kind = "all" }
    else
        return false
    end
    F.changed("filters")
    return true
end

-- ── The filters the player sets ─────────────────────────────────────────────

--- Switch "Fits this character", held to an item or not. Answers whether it was written.
function BBB:FarmsSetFits(on)
    local store = F.store(true)
    if store == nil then return false end
    store.fitsOff = on == false or nil
    if F.only ~= nil then F.only.unfit = nil end
    F.changed("filters")
    return true
end

--- Show the farms that do not fit this character too: while an item holds the list only until it is
--- let go, the player's own switch untouched; else that switch off. Answers whether it was taken.
function BBB:FarmsShowUnfit()
    if F.only == nil then return BBB:FarmsSetFits(false) end
    F.only.unfit = true
    F.changed("filters")
    return true
end

function BBB:FarmsBasis()
    local store = F.store(false)
    return store and store.basis == "buyout" and "buyout" or "market"
end

function BBB:FarmsSetBasis(basis)
    if basis ~= "market" and basis ~= "buyout" then return false end
    local store = F.store(true)
    if store == nil then return false end
    store.basis = basis == "buyout" and "buyout" or nil
    F.changed("filters")
    return true
end

function BBB:FarmsPlayerMap()
    local state, map = F.ask("C_Map.GetBestMapForUnit", "player")
    return state == "read" and F.rule.map(map) or nil
end

-- ── Yours: what this player looted at each farm this session ─────────────────

-- Session memory alone, never written to any store: one record a map the player looted on,
-- which every farm on that map reads, at most YOURS_MAPS of them and YOURS_KEYS kinds of item
-- each. A map's clock runs while the player stands on it, in the world, alive, off a flight
-- and at no counter, and only while the price switch is on; a gain anywhere else is not
-- counted. A farm counts the stretch between two gains only where it is no longer than its
-- kind's gap. The session is the loot window's (LootSession.lua): its Pause rests every clock
-- here, its Reset empties the maps, and its Undo gives them back (`before`).
F.Y = { maps = {}, count = 0, map = nil, since = nil, counter = false, inWorld = true, before = nil }

function F.clock()
    local state, now = F.ask("GetTime")
    if state ~= "read" or type(now) ~= "number" or now ~= now or now < 0 or now >= 2 ^ 53 then
        return nil
    end
    return now
end

-- An answer that cannot be read stops the clock, so the rate never counts time that may have been
-- spent dead or flying.
function F.halted()
    local state, dead = F.ask("UnitIsDeadOrGhost", "player")
    if state == "raised" or state == "secret" or (state == "read" and dead ~= nil and dead ~= false) then
        return true
    end
    local st, taxi = F.ask("UnitOnTaxi", "player")
    return st == "raised" or st == "secret" or (st == "read" and taxi ~= nil and taxi ~= false)
end

function F.counting()
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED == true and BBB:FarmsOffered() and BBB:FarmsOn()
        and not BBB:FarmsWithheld()
end

function F.yoursMap()
    local Y = F.Y
    if Y.counter or not Y.inWorld or not F.counting() or F.shared("LootSessionPaused") == true or F.halted() then
        return nil
    end
    return BBB:FarmsPlayerMap()
end

function F.mapClock(rec, map, now)
    local Y = F.Y
    local e = rec.e
    if Y.map == map and now ~= nil and now >= Y.since then e = e + (now - Y.since) end
    return e
end

-- The clock stopped at `now`, the stretch it ran for banked.
function F.stopClock(now)
    local Y = F.Y
    local rec = Y.map ~= nil and Y.maps[Y.map] or nil
    if rec ~= nil and now ~= nil and now >= Y.since then rec.e = rec.e + (now - Y.since) end
    Y.map, Y.since = nil, nil
end

-- Starts, stops or moves the clock to where the player now stands.
function F.sync()
    local Y = F.Y
    if Y.map == nil and not F.counting() then return nil, nil end
    local now = F.clock()
    local map = now ~= nil and F.yoursMap() or nil
    if Y.map ~= nil and Y.map ~= map then F.stopClock(now) end
    if map ~= nil and Y.map == nil then Y.map, Y.since = map, now end
    return map, now
end

-- Made at the first gain, so that maps only crossed do not fill `YOURS_MAPS`.
function F.record(map)
    local Y = F.Y
    local rec = Y.maps[map]
    if rec == nil and Y.count < C.YOURS_MAPS then
        rec = { e = 0, last = 0, events = 0, kill = 0, gather = 0, coin = 0, items = {}, keys = 0 }
        Y.maps[map] = rec
        Y.count = Y.count + 1
    end
    return rec
end

-- The loot session's key is an item id, or "id:variant".
function F.keyId(key)
    if type(key) == "number" then return whole(key, 1, C.ID_MAX) end
    if type(key) ~= "string" or #key > 24 then return nil end
    local id = key:match("^(%d+):%d+$")
    return id and whole(tonumber(id), 1, C.ID_MAX) or nil
end

-- Map `map`'s This session reads otherwise now.
function F.tellYours(map)
    for _, fn in ipairs(F.listeners) do pcall(fn, "yours", map) end
end

-- One map's record before a Reset with what was counted since: the wait up to the Reset is one as any other.
function F.joined(was, since)
    if was == nil then return since end
    local wait = was.e - was.last
    was.kill = was.kill + since.kill + (wait <= C.YOURS_GAP.k and wait or 0)
    was.gather = was.gather + since.gather + (wait <= C.YOURS_GAP.h and wait or 0)
    was.last, was.e, was.events = was.e + since.last, was.e + since.e, was.events + since.events
    was.coin = math.min(C.COPPER_MAX * 1000, was.coin + since.coin)
    for item, n in pairs(since.items) do
        if was.items[item] == nil and was.keys < C.YOURS_KEYS then
            was.items[item], was.keys = 0, was.keys + 1
        end
        if was.items[item] ~= nil then was.items[item] = math.min(C.COUNT_MAX, was.items[item] + n) end
    end
    return was
end

-- The loot window's session was started over, or (`back`) given back with what came since: so are these maps.
function F.startOver(back)
    local Y, moved = F.Y, {}
    if Y.map ~= nil then F.stopClock(F.clock()) end
    local maps, before = Y.maps, Y.before or {}
    for _, of in ipairs({ maps, back and before or {} }) do
        for map in pairs(of) do moved[map] = true end
    end
    if back then
        for map, rec in pairs(maps) do before[map] = F.joined(before[map], rec) end
        Y.maps, Y.before = before, nil
    else
        Y.maps, Y.before = {}, maps
    end
    Y.count = 0
    for _ in pairs(Y.maps) do Y.count = Y.count + 1 end
    -- After a /reload the session may have looted here with nothing of it in the maps.
    local here = F.sync()
    if here ~= nil then moved[here] = true end
    for map in pairs(moved) do F.tellYours(map) end
end

-- What the loot session tells (BBB:LootSessionListen): an item stack or coin gained on the map the clock
-- runs for, a counter opening or closing, a choice of how an item counts, or its own clock and turn.
function F.hear(kind, a, b)
    if kind == "counter" then
        F.Y.counter = a == true
        F.sync()
        return
    end
    if kind == "clock" then
        F.sync()
        return
    end
    if kind == "reset" or kind == "undo" then return F.startOver(kind == "undo") end
    if kind == "worth" then
        -- The player chose how an item counts: every map's This session may read another figure.
        for map in pairs(F.Y.maps) do F.tellYours(map) end
        return
    end
    local map, now = F.sync()
    if map == nil then return end
    local item, n, copper
    if kind == "item" then
        item, n = F.keyId(a) and a or nil, whole(b, 1, C.COUNT_MAX)
        if item == nil or n == nil then return end
    elseif kind == "coin" then
        copper = whole(a, 1, C.COPPER_MAX)
        if copper == nil then return end
    else
        return
    end
    local rec = F.record(map)
    if rec == nil then return end
    if item ~= nil and rec.items[item] == nil and rec.keys >= C.YOURS_KEYS then return end
    local e = F.mapClock(rec, map, now)
    if rec.events > 0 then
        local gap = e - rec.last
        if gap >= 0 and gap <= C.YOURS_GAP.k then rec.kill = rec.kill + gap end
        if gap >= 0 and gap <= C.YOURS_GAP.h then rec.gather = rec.gather + gap end
    end
    rec.last, rec.events = e, rec.events + 1
    if item ~= nil then
        if rec.items[item] == nil then rec.keys = rec.keys + 1 end
        rec.items[item] = math.min(C.COUNT_MAX, (rec.items[item] or 0) + n)
    else
        rec.coin = math.min(C.COPPER_MAX * 1000, rec.coin + copper)
    end
    F.tellYours(map)
end

-- `n` of one looted key under this paint, as the loot window counts it (BBB:LootedWorth): its copper
-- and, where an auction figure is behind it, that figure's { at, age, quote, figure }, or of a piece at
-- its materials the oldest of their prices' { at }. At what a
-- vendor pays where that rule gives no answer, and at the farm's own figure for an item the farm's
-- yields list while the client does not say what it is.
function F.looted(row, ctx, key, id, n)
    local worth = F.shared("LootedWorth", key, n, ctx.gate and ctx.basis or "none")
    local ruled = type(worth) == "table" and (worth.kind ~= nil or worth.unread == true)
    if not ruled or (worth.kind == nil and worth.way == nil) then
        local listed = ruled and (row.yield[id] or 0) > 0
        local fig = F.item(ctx.memo, id, ctx.basis, row.vendor[id], listed and ctx.gate)
        return fig.copper ~= nil and n * fig.copper or 0,
            fig.auction ~= nil and fig.basis ~= "vendor" and fig or nil
    end
    local quote, at = type(worth.quote) == "table" and worth.quote or nil, worth.at
    if quote ~= nil then F.track(ctx.memo, quote) end
    if type(at) ~= "number" then at = nil end
    return whole(worth.value, 0, C.COPPER_MAX * C.COUNT_MAX) or 0,
        (quote ~= nil or at ~= nil) and { at = at or 0, quote = quote, figure = worth.figure } or nil
end

-- A farm's Yours under one paint: { copper, seconds, events, rate }, or nil where nothing was
-- looted on its map or no figure may be drawn: each item by the loot window's own rule at the
-- page's basis (F.looted), and the coin. Reads only.
function F.yoursOf(row, ctx)
    if row.kind == "d" then return nil end
    local rec = F.Y.maps[row.map]
    if rec == nil or rec.events < 1 or not ctx.on or ctx.memo.broken then return nil end
    local total, oldest = rec.coin, nil
    for key, n in pairs(rec.items) do
        local id = F.keyId(key)
        if id ~= nil then
            local copper, fig = F.looted(row, ctx, key, id, n)
            total = total + copper
            if fig ~= nil and (oldest == nil or fig.at < oldest.at) then
                oldest = { at = fig.at, text = fig.age, quote = fig.quote, figure = fig.figure }
            end
        end
    end
    if ctx.memo.broken then return nil end
    local seconds = floor(row.kind == "k" and rec.kill or rec.gather)
    local copper = floor(total + 0.5)
    return { copper = copper, seconds = seconds, events = rec.events, rate = F.rateOf(copper, seconds),
        stamp = F.stamp(oldest) }
end

-- Copper an active hour, once the seconds are enough for a rate; nil before.
function F.rateOf(copper, seconds)
    return seconds >= C.YOURS_RATE and floor(copper * 3600 / seconds) or nil
end

-- This character's last finished run on map `map`, as the loot window kept it (BBB:LootRuns) and in
-- F.yoursOf's shape: { copper, seconds, events, rate, at }, what it brought at that day's prices, `basis`
-- leading, and when it ended; nil where none is kept.
function F.lastRun(map, basis)
    local runs = F.rule.map(map) and F.shared("LootRuns", map) or nil
    local run = type(runs) == "table" and BBB.PlainValue(runs[1]) or nil
    if type(run) ~= "table" then return nil end
    local items = whole(BBB.PlainValue(basis == "buyout" and run.items or run.market), 0, C.COPPER_MAX * 1000)
    local coin = whole(BBB.PlainValue(run.coin), 0, C.COPPER_MAX * 1000)
    local seconds, at = whole(BBB.PlainValue(run.seconds), 1, C.ID_MAX), whole(BBB.PlainValue(run.at), 1, C.ID_MAX)
    if items == nil or coin == nil or items + coin < 1 or seconds == nil or at == nil then return nil end
    return { copper = items + coin, seconds = seconds, events = 1, rate = F.rateOf(items + coin, seconds), at = at }
end

-- Whether the loot window's session that goes on looted on map `map`.
function F.looting(map) return F.rule.map(map) ~= nil and F.shared("LootSessionOn", map) == true end

--- What the player looted on the farm's map this session, or nil where nothing was or no figure may
--- be drawn. `rate` is copper an active hour, nil in the first half hour of active time.
function BBB:FarmYours(id, memo)
    if type(id) ~= "string" then return nil end
    local ok, out = pcall(function()
        local rows, ctx = F.ranked(memo)
        for _, row in ipairs(rows) do
            if row.id == id then return F.yoursOf(row, ctx) end
        end
        return nil
    end)
    return ok and out or nil
end

--- How long a wait between two gains still counts as farming where the player stands: a kill area's
--- own gap, in seconds, within NEAR_CHESTS yards of the middle of one the list holds; nil anywhere
--- else, and where nothing is counted here. The loot window's clock asks it (LootSession.lua), only
--- of a wait that gap decides, since the first question opens the list.
function BBB:FarmWaitLimit()
    if not F.counting() then return nil end
    local yields, doc, map = BBB.FarmYields, F.document(), BBB:FarmsPlayerMap()
    if doc == nil or map == nil or not callable(yields.farmsOf) then return nil end
    local ok, farms = pcall(yields.farmsOf, doc, map)
    for _, farm in ipairs(ok and type(farms) == "table" and farms or {}) do
        -- A centre of 0:0 is the document's word for no place.
        if farm.kind == "k" and (farm.x ~= 0 or farm.y ~= 0) then
            local yards = F.shared("FarmPlaceYards", map, farm.x / 100, farm.y / 100)
            if type(yards) == "number" and yards <= C.NEAR_CHESTS then return C.YOURS_GAP.k end
        end
    end
    return nil
end

-- ── Listening ───────────────────────────────────────────────────────────────

--- Calls `fn(reason)` when what the list reads may have changed: "prices", "identity", "skills",
--- "filters", "farms" or "ruleset". `fn("yours", map)` means that only a detail on `map` changed.
function BBB:FarmsListen(fn)
    if not callable(fn) then return false end
    for _, held in ipairs(F.listeners) do
        if rawequal(held, fn) then return true end
    end
    F.listeners[#F.listeners + 1] = fn
    return true
end

function BBB:FarmsShowing(shown)
    F.showing = shown == true
    if not F.showing then F.prev = nil end
    return F.showing
end

-- ── The self-check (/bbb status) ────────────────────────────────────────────

function F.askable()
    local function word(state, plausible)
        if state ~= "read" then return state end
        return plausible ~= nil and "read" or "implausible"
    end
    local level, levelAt = F.ask("UnitLevel", "player")
    local slots, a, b, c, d, e, f = F.ask("GetProfessions")
    local held = true
    for _, slot in pairs({ a, b, c, d, e, f }) do
        if F.rule.slot(slot) == nil then held = nil end
    end
    local map, mapAt = F.ask("C_Map.GetBestMapForUnit", "player")
    local function own(value) return value ~= nil and "read" or "unread" end
    return {
        { key = "UnitLevel", state = word(level, F.rule.level(levelAt)) },
        { key = "GetProfessions", state = word(slots, held) },
        { key = "C_Map.GetBestMapForUnit", state = word(map, F.rule.map(mapAt)) },
        { key = "GetKnownRealmName", state = own(F.rule.realm(F.shared("GetKnownRealmName"))) },
        { key = "GetUploadRegionKey", state = own(F.rule.text(F.shared("GetUploadRegionKey"))) },
        { key = "GetUploadFaction", state = own(F.rule.faction(F.shared("GetUploadFaction"))) },
    }
end

function F.checkText()
    local parts = {}
    for _, entry in ipairs(F.askable()) do parts[#parts + 1] = entry.key .. "=" .. entry.state end
    return concat(parts, ";")
end

-- Runs once a session, and saves its answers only where this character already has a store.
function F.check()
    if F.checked or not BBB:FarmsOffered() then return end
    F.checked = true
    local state, _, build = F.ask("GetBuildInfo")
    build = state == "read" and F.rule.build(build) or "0"
    local session = { b = build, s = F.checkText() }
    F.session = session
    local store = F.store(false)
    if store == nil then return end
    local held = type(store.check) == "table" and store.check or {}
    if held.b ~= build then
        session.pb, session.p = held.b, held.s
    else
        session.pb, session.p = held.pb, held.p
    end
    store.check = { b = build, s = session.s, pb = session.pb, p = session.p }
end

local function parseCheck(text)
    local out = {}
    if type(text) ~= "string" then return out end
    for key, state in text:gmatch("([%w_%.]+)=(%a+)") do out[key] = state end
    return out
end

--- The `/bbb status` row: the client reads that fail now, and those that changed since the last
--- client build. Nil when there is nothing to say.
function BBB:FarmsCheckText()
    if not BBB:FarmsOffered() then return nil end
    F.check()
    local session = F.session
    if session == nil then return nil end
    local now, before = parseCheck(F.checkText()), parseCheck(session.p)
    local failed, changed = {}, {}
    local keys = {}
    for key in pairs(now) do keys[#keys + 1] = key end
    sort(keys)
    for _, key in ipairs(keys) do
        if now[key] ~= "read" then failed[#failed + 1] = key .. " (" .. now[key] .. ")" end
        if session.p ~= nil and before[key] ~= nil and before[key] ~= now[key] then
            changed[#changed + 1] = key
        end
    end
    local parts = {}
    if #failed > 0 then
        parts[#parts + 1] = BBB.FormatLabel("FARMS_STATUS_UNREAD", "Farm routes: not read %s",
            concat(failed, ", "))
    end
    if #changed > 0 then
        parts[#parts + 1] = BBB.FormatLabel("FARMS_STATUS_CHANGED",
            "Changed since build %s: %s", tostring(session.pb), concat(changed, ", "))
    end
    if #parts == 0 then return nil end
    return concat(parts, BBB.JoinSeparator())
end

-- ── What the page asks between paints ───────────────────────────────────────

function BBB:FarmsIdentityMissing()
    local _, missing = F.identity()
    return concat(missing, ",")
end

function BBB:FarmsZoneName(map)
    if not F.zoneKey(map) then return nil end
    return F.zone(map)
end

--- Lets a later paint without prices say that they ended.
function BBB:FarmsFiguresShown()
    F.shared("CraftNoteFiguresShown")
end

-- ── Wiring: listeners only mark the list dirty and say why ──────────────────

do
    local function prices() F.changed("prices") end
    F.shared("RegisterPriceSourcesListener", prices)
    F.shared("RegisterScanSnapshotListener", prices)
    F.shared("OnPreferenceChanged", function(id)
        if id == "farms" then F.changed("farms") end
    end)
    F.shared("LootSessionListen", F.hear)
    local state, frame = F.ask("CreateFrame", "Frame")
    if state == "read" and type(frame) == "table" then
        F.frame = frame
        pcall(frame.SetScript, frame, "OnEvent", function(_, event, level)
            if event == "PLAYER_ENTERING_WORLD" then
                F.Y.inWorld = true
                F.sync()
                F.changed("identity")
            elseif event == "PLAYER_LEAVING_WORLD" then
                F.Y.inWorld = false
                F.sync()
            elseif event == "PLAYER_LEVEL_UP" or event == "SKILL_LINES_CHANGED" then
                if event == "PLAYER_LEVEL_UP" then F.levelUp = F.rule.level(BBB.PlainValue(level)) end
                if event == "SKILL_LINES_CHANGED" then F.skillsHeard = true end
                F.changed("skills")
            else
                -- A death, a flight or a zone line can stop or move the session clock.
                F.sync()
            end
        end)
        pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
        pcall(frame.RegisterEvent, frame, "PLAYER_LEVEL_UP")
        pcall(frame.RegisterEvent, frame, "SKILL_LINES_CHANGED")
        pcall(frame.RegisterEvent, frame, "PLAYER_LEAVING_WORLD")
        pcall(frame.RegisterEvent, frame, "PLAYER_DEAD")
        pcall(frame.RegisterEvent, frame, "PLAYER_ALIVE")
        pcall(frame.RegisterEvent, frame, "PLAYER_UNGHOST")
        pcall(frame.RegisterEvent, frame, "PLAYER_CONTROL_LOST")
        pcall(frame.RegisterEvent, frame, "PLAYER_CONTROL_GAINED")
        pcall(frame.RegisterEvent, frame, "ZONE_CHANGED_NEW_AREA")
        pcall(frame.RegisterEvent, frame, "ZONE_CHANGED")
        pcall(frame.RegisterEvent, frame, "ZONE_CHANGED_INDOORS")
    end
end

BBB._farms = { F = F, C = C }
