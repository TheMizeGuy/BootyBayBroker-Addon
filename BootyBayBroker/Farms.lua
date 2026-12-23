-- Farms.lua — WoW Forever only: the model of the Farm routes page's list. It takes the
-- yields document FarmYields.lua decodes and the mining loops FarmRoute.lua offers, keeps the
-- farms and loops that fit this character, prices each one's items once a paint with the
-- prices the addon already holds and orders them in one list by gold an hour; FarmsView.lua
-- draws what it answers. It holds the one valuation every row uses (BBB:FarmHourValue), the page's
-- filters in the per-character store, and the client reads the page rests on, each through
-- one door (F.ask for the client, F.shared and F.dot for the addon's own accessors). Nothing
-- is decoded or ranked at login: the list is built while the page shows, and a price,
-- identity, skill or filter change only marks it dirty and tells the listeners. It also keeps,
-- in session memory alone, what the loot session credits on each map and the active time
-- there (Yours, BBB:FarmYours). It moves no money and answers numbers, ids, state words and
-- the client's own names, never a sentence.
local _, BBB = ...

local floor = math.floor
local type, pairs, ipairs, pcall, select = type, pairs, ipairs, pcall, select
local tostring, tonumber, sort, concat = tostring, tonumber, table.sort, table.concat

-- The page's bounds. A level in [1, LEVEL_MAX]; a rank in [1, SKILL_MAX]. A kill area is
-- elite at ELITE_PCT of its readings, fits at its band's top within OVER levels of the
-- character, and an elite one only UNDER levels below. A gathering farm's danger more than
-- OVER levels above the character is marked on its row and never fails its fit. A factor
-- under THIN marks a row.
local C = {
    LEVEL_MAX = 60, SKILL_MAX = 999, MAP_MAX = 65535, COPPER_MAX = 10000000,
    ELITE_PCT = 10, OVER = 2, UNDER = 6, THIN = 90, UNMET_SHARE = 50,
    LEADS = 3, JACKPOTS = 4, STORE = 1, EPS = 1e-6,
    -- A chest counts for a farm within NEAR_CHESTS yards of its centre, for a route within
    -- ALONG_CHESTS of one of its spots; a node kind decides Needs from QUARTER of the visits.
    NEAR_CHESTS = 300, ALONG_CHESTS = 150, QUARTER = 0.25,
    PLACEHOLDER = "UnknownRealm", MINING = 186, HERBALISM = 182,
    -- Yours: the estimator's gap a kind counts between two gains, the active seconds a rate
    -- waits for, and the session's bounds.
    YOURS_GAP = { k = 300, m = 900, h = 900 }, YOURS_RATE = 1800, YOURS_MAPS = 64, YOURS_KEYS = 200,
    ID_MAX = 2 ^ 31 - 1, COUNT_MAX = 1000000,
    LINES = { { id = 186, word = "mining", kind = "m" }, { id = 182, word = "herbalism", kind = "h" } },
    FACTION_BIT = { Alliance = 1, Horde = 2 },
    KINDS = { "k", "m", "h", "d" },
    OLD_KINDS = { "k", "m", "h" },
    -- A loop's sizes, in the order the page names them; a loop row has no level band.
    ROUTES = { tight = 1, medium = 2, wide = 3 }, LOOP_BAND = { lvlMin = 0, lvlMax = 0 },
    -- A job's turn: TURN_MS milliseconds of the client's clock, or TURN_WORK units of work (an
    -- item read, a row) where no clock answers.
    TURN_MS = 4, TURN_WORK = 200,
}

-- The file's private state: the listeners, whether the page shows, the zones' names as the
-- client gave them, the session's self-check, the level a level-up named.
local F = { listeners = {}, showing = false, dirty = true, zones = {}, checked = false }

local function callable(v) return type(v) == "function" end

local function whole(v, lo, hi)
    if type(v) ~= "number" or v ~= v or v ~= floor(v) or v < lo or v > hi then return nil end
    return v
end

-- ── The doors ───────────────────────────────────────────────────────────────

-- A client global by its literal name ("UnitLevel", "C_Map.GetMapInfo"), or nil.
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

-- Every answer of one call, each through the secret predicate: "read" and the answers, or
-- "absent" (no such call), "raised" or "secret".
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

--- The door to another file's accessor on the addon (a method); nil where it is absent or
--- raised, and the answers otherwise, each through the secret predicate.
function F.shared(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local state, a, b, c, d = plainAll(pcall(fn, BBB, ...))
    if state ~= "read" then return nil end
    return a, b, c, d
end

--- The same for a dot function of the addon.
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

-- ── Identity: the three tests, decided before any shared cause is asked ─────

-- Which of realm, region and faction are read: `ok, missing, realm, faction`. The realm test
-- is the known realm, the one price reads are keyed by (BBB:GetKnownRealmName, nil while no
-- realm is known), never the placeholder; the faction Alliance or Horde ("Neutral"
-- is also the goblin house's key, so it is never taken as named).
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

-- This character's farm store, or nil: absent and `create` false, or a newer version's
-- (left as it is). A store no version could read, or an older one, is replaced on `create`.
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

-- Whether this character's own record says it last held gathering line `id`: the page's
-- store, else the professions store's lines.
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

-- Write `id` into (`on`) or out of this character's record of the lines it holds.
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

--- One gathering line as this character holds it: "rank" and the rank, "none", or "unread"
--- (the calls absent or raising, a slot or rank that cannot be true, or no slot at all where
--- this character's own record says it held the line).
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
    -- The six slots by position: a slot the character does not fill answers nil.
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
            -- A slot the game lists but names nothing in is not read.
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
        -- Before the game says its skill lines changed, slots read empty may be slots not read
        -- yet; once it has, every slot read empty is a character with no profession.
        if not F.skillsHeard then return "unread" end
        F.hold(line.id, false)
        return "none"
    end
    if any then F.hold(line.id, false) end
    return "none"
end

-- The character as the filter reads it: { level, faction, lines = { [186] = { state, rank } },
-- missing = { "level", "faction", "mining", "herbalism" } }.
function F.character(faction)
    local who = { lines = {}, missing = {} }
    local state, level = F.ask("UnitLevel", "player")
    who.level = state == "read" and F.rule.level(level) or nil
    -- The level a level-up named, where UnitLevel still answers the one before it.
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

-- ── Turns: one paint's rank spread over frames ──────────────────────────────

-- One unit of a job's work done inside its turn: the turn yields where its clock or its work
-- is spent. Anywhere else (a rank asked outright, a detail, a hover) it does nothing.
function F.turn()
    local job = F.job
    if job == nil or job.t0 == nil or coroutine.running() ~= job.co then return end
    job.work = job.work + 1
    -- A rank that may read a figure reads one before its first turn can end, so the page knows
    -- at once whether a source its last paint read from has closed (FarmsView's V.lapsed).
    if job.memo.gated == true and not job.memo.probed then return end
    local spent = job.work - job.w0 >= C.TURN_WORK
    if job.t0 then
        local state, now = F.ask("debugprofilestop")
        if state ~= "read" or type(now) ~= "number" or now ~= now then
            -- A clock that stops answering: the rest of this turn is counted by its work.
            job.t0 = false
        elseif now < job.t0 or now - job.t0 >= C.TURN_MS or (now == job.t0 and spent) then
            -- Another addon may restart the shared clock, so one that went back ends the turn; one
            -- that stands still ends it by the work done.
            return coroutine.yield()
        else
            return
        end
    end
    if spent then coroutine.yield() end
end

--- A paint's view model built in turns, the page's way to rank without holding a frame: the
--- job for `memo` (BBB:FarmsPaintMemo), which becomes the one job there is. Nothing runs until
--- BBB:FarmsJobTurn.
function BBB:FarmsJob(memo)
    F.dirty = false
    pcall(F.check)
    local job = { memo = memo, work = 0, turns = 0 }
    job.co = coroutine.create(function() return F.build(memo) end)
    F.job = job
    return job
end

--- One turn of `job`: "done" and the view model BBB:FarmsViewModel would answer, "more" where
--- it waits for its next turn, or "error" where the model raised.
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

-- ── Values ──────────────────────────────────────────────────────────────────

-- The memo's open and broken, as BBB:CraftQuote keeps them, for a quote read beside it.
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

-- One item's auction read this paint under one basis, kept on the memo: { auction, basis,
-- other, age, at, quote, figure, sold, outs }. An auction figure whose source and age cannot
-- be said is not read. `gate` false reads no auction figure.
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

-- One item's figure this paint: { copper, auction, basis, other, age, at, quote, figure,
-- vendor }, `copper` the larger of the auction and vendor figures (nil: neither), `basis`
-- "market", "buyout" or "vendor". The vendor figure is the document's, else the quote's,
-- else the client's; a first answer of 0 is an item no vendor buys, and no figure. `bare`, a
-- loop's item, takes no vendor figure at all.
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

-- The ids of `yield` in ascending order, those with units above zero.
function F.ids(yield)
    local ids = {}
    for id, units in pairs(yield) do
        if type(id) == "number" and type(units) == "number" and units > 0 then ids[#ids + 1] = id end
    end
    sort(ids)
    return ids
end

-- FarmHourValue's arithmetic under a context already decided: { memo, basis, gate, vendor }.
-- The oldest figure is the oldest auction figure the total counts, never one a vendor beat.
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

-- Client-first vendor pay for dungeon rows: 0 means no vendor buys it; document fallback only on nil.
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

-- Dual valuation of one dungeon farm line (without and with Enchanting) in ascending item id order.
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

-- The paint's pricing context: whether figures may be drawn at all, the identity tests read
-- once, and whether auction figures may be read.
function F.context(basis, vendor, memo)
    local ctx = { memo = type(memo) == "table" and memo or BBB:FarmsPaintMemo(), vendor = vendor }
    ctx.basis = (basis == "buyout" or basis == "market") and basis or BBB:FarmsBasis()
    ctx.on = BBB.IN_GAME_PRICE_DELIVERY_ENABLED == true
    local ok, missing, realm, faction = F.identity()
    ctx.identity = { ok = ok, missing = missing, realm = realm, faction = faction }
    ctx.gate = ctx.on and ok
    return ctx
end

-- Each stamp and item row a paint answers, weakly, to the figure behind its words (a quote and
-- which of its figures): the page's age tick says them again from there (BBB:FarmsReword).
F.ages = setmetatable({}, { __mode = "k" })

-- A figure's still source-and-age words as the clock reads them now (`bare`: without "updated").
function F.words(src, bare)
    if src == nil or src.quote == nil then return nil end
    return F.rule.text(F.shared("PriceAgeText", src.quote, src.figure, true, bare == true))
end

-- An oldest figure as a header or a detail carries it: its stamp and its words, no quote.
function F.stamp(oldest)
    if oldest == nil then return nil end
    local stamp = { at = oldest.at, text = F.words(oldest) or oldest.text }
    F.ages[stamp] = oldest
    return stamp
end

--- The worth of an hour of items: `yield` maps an item id to its units an hour, `basis`
--- is "market" (market value after the house's cut) or "buyout" (min buyout after the cut),
--- nil for this character's own choice (BBB:FarmsBasis). `vendor`, where given, maps an item
--- id to what a vendor pays for one (the yields document's figure). `memo` is a paint's
--- (BBB:FarmsPaintMemo), so every read of one paint shares one open and broken state.
--- Answers `copper, oldest, lacked, info`: the copper an hour (each item at the larger of its
--- auction figure and its vendor figure), nil where no figure may be drawn (the kill switch,
--- a source that closed during the paint); `oldest`, the oldest auction figure behind it,
--- `{ at, text, quote, figure, part }` (`at` its stamp, 0 where undated; `text` its still
--- source-and-age words; `quote` and `figure` what a source-and-age chip takes; `part` a
--- CraftQuote-shaped figure for BBB:CraftOldestText), nil where no auction figure counts;
--- `lacked`, true where any item had no auction figure; `info`, `{ unpriced, vendorOnly }`,
--- how many items had no figure at all and how many only a vendor's. `bare` true is a loop's
--- hour: each item at its auction figure alone, no vendor figure.
function BBB:FarmHourValue(yield, basis, vendor, memo, bare)
    if type(yield) ~= "table" then return nil, nil, true, { unpriced = 0, vendorOnly = 0 } end
    local ctx = F.context(basis, type(vendor) == "table" and vendor or nil, memo)
    if not ctx.on then return nil, nil, true, { unpriced = 0, vendorOnly = 0 } end
    local total, oldest, lacked, info = F.hourValue(yield, ctx, bare == true)
    if ctx.memo.broken then return nil, nil, true, info end
    return floor(total + 0.5), oldest, lacked, info
end

--- A farm figure as every farm surface draws it, the list's rows, the detail and the route
--- cards alike: copper rounded to the nearest at two significant figures (46,490 is 46,000,
--- 4g 60s; 114,000 is 110,000, 11g), never cut down and never three figures; nil for no
--- number or under a silver once rounded.
function BBB.FarmRound(copper)
    if type(copper) ~= "number" or copper ~= copper or copper <= 0 or copper >= C.COPPER_MAX * 1000 then
        return nil
    end
    local step = 1
    while copper >= 100 * step do step = step * 10 end
    local shown = floor(copper / step + 0.5) * step
    return shown >= 100 and shown or nil
end

--- A fresh memo for one paint of the list, its detail and its cards.
function BBB:FarmsPaintMemo()
    local memo = F.shared("CraftQuoteMemo")
    if type(memo) ~= "table" then
        memo = { figures = {}, reads = 0, open = nil, closed = false, broken = false }
    end
    memo.items = {}
    return memo
end

-- ── Farms ───────────────────────────────────────────────────────────────────

-- The decoded document, opened on first use: the document, or nil.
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

-- Plain string or nil for id 65535 is cached for the session; secret, raise, absent or other
-- shape stays uncached and is re-asked at the next paint.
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

-- The node kinds of a gathering farm as this character can gather them: each mix entry's
-- share and node, whether it counts (an unknown skill counts in full; a known one only at or
-- under the character's rank), the shares of unknown and unmet skill, and the mix's whole.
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
            -- A node the mix names more than once is one kind, its shares added.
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
-- goods brings, and the vendor figures its document carries.
function F.hourly(doc, farm, who)
    local yield, vendor, base = {}, {}, 0
    local extra = {}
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
        extra.unknown, extra.unmet, extra.total = unknown, unmet, total
    end
    return yield, base, vendor, extra
end

-- Whether a farm fits this character, and why not: `fits, reason` (nil fits while unread). A
-- kill area's creatures are the farm, so its level and elite share decide; a gathering farm
-- rests on its profession and skill alone, its creatures' danger never failing it.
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
    -- No kind to gather, or kinds of known unmet skill holding half the mix or more.
    local total = extra.total or 0
    if total == 0 or (extra.unmet or 0) * 100 >= total * C.UNMET_SHARE then return false, "skill" end
    return true
end

-- A zone's name as the client gives it, kept once read (`i:<instance>` via GetRealZoneText).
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

-- One farm's row and the figures behind it.
function F.row(doc, farm, ctx, who)
    local yield, base, vendor, extra = F.hourly(doc, farm, who)
    ctx.vendor = vendor
    local itemsCopper, oldest, lacked, info = F.hourValue(yield, ctx)
    local row = { id = farm.id, kind = farm.kind, map = farm.map, farm = farm, yield = yield,
        vendor = vendor, oldest = oldest, lacked = lacked, info = info, extra = extra }
    if ctx.figures then
        local hour = itemsCopper + base
        row.hour = hour
        -- A float sum a hair under a whole copper is that copper.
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

-- The model's order: gold an hour after the factor, then the band, then the id by bytes. A gathering
-- farm's band is its danger alone, so of two tied on gold the one whose creatures fit the
-- character comes first.
function F.before(a, b)
    local ac, bc = a.copper or -1, b.copper or -1
    if ac ~= bc then return ac > bc end
    local af, bf = a.farm or C.LOOP_BAND, b.farm or C.LOOP_BAND
    if af.lvlMin ~= bf.lvlMin then return af.lvlMin < bf.lvlMin end
    if af.lvlMax ~= bf.lvlMax then return af.lvlMax < bf.lvlMax end
    return F.bytesBefore(a.id, b.id)
end

-- Whether string `a` comes before `b` byte by byte, the shorter first where one begins the other:
-- Lua's own string order follows the client's collation, which the order the website holds is not.
function F.bytesBefore(a, b)
    for i = 1, math.min(#a, #b) do
        local x, y = a:byte(i), b:byte(i)
        if x ~= y then return x < y end
    end
    return #a < #b
end

-- ── Loops ───────────────────────────────────────────────────────────────────

-- The skill each ore needs, as the document's mining nodes say: the least known skill of a
-- node whose steady items hold it, 0 (unknown) where none says one.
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

-- A loop's fit: it fits only where the player meets the skill its Needs names (F.loopNeeds)
-- and can mine one of its items at least, so it fails only for want of Mining or of skill,
-- never for its creatures.
function F.loopFit(needs, minable, who)
    local held = who.lines.m
    if who.level == nil or held == nil or held.state == "unread" then return nil end
    if held.state == "none" then return false, "profession" end
    if not minable or (held.state == "rank" and needs.skill ~= nil and held.rank < needs.skill) then
        return false, "skill"
    end
    return true
end

-- The units of a loop's yield this character can mine, by the rule F.kinds holds a gathering
-- farm's nodes to: an item whose known skill is over the character's rank is left out, one of
-- unknown skill counts in full. Answers them and whether any is left.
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

-- One loop of zone `map` as a row, or nil for one that breaks the route core's shape. Its
-- figure is BBB:FarmHourValue's arithmetic over the units of it this character can mine
-- (F.minable) at the paint's basis, with no vendor figure, drawn only where every one of those
-- items has an auction figure.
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
    -- The ores the row weighs are its yield's items, each of them an ore its spots name: an ore
    -- with no units adds nothing to its Needs or its items, and its spots are not read to rank it.
    for _, ore in ipairs(route.items) do
        if whole(ore, 1, C.ID_MAX) then ores[#ores + 1] = ore end
    end
    ctx.vendor = nil
    local own, minable = F.minable(yield, need, who)
    local total, oldest, lacked, info = F.hourValue(own, ctx, true)
    local row = { id = ("r:%d:%s"):format(map, route.id), kind = "r", map = map, route = route.id,
        yield = own, every = yield, vendor = {}, lap = lap, spots = spots, info = info, extra = {} }
    -- The row's places are the route's own and its centre theirs, both read only where a caller
    -- asks for them.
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

-- What a loop needs, decided as a gathering farm's Needs is: Mining, and the highest skill an
-- ore holding a quarter or more of the loop's units needs (F.oreSkills); `unknown` where such
-- an ore's is not known.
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

-- A row's lead item: the most gold an hour at the paint's figures, by units an hour where no
-- figure may be read, the lower id on a tie; nil where its yield lists no item.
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

-- A gathering farm's main drop where its yield lists none (no node kind within the
-- character's skill): the first item of its largest node kind that lists one, nil where none.
function F.mainNode(doc, farm)
    local best, share = nil, -1
    for _, kind in ipairs((F.kinds(doc, farm, { state = "unread" }))) do
        local first = kind.node.steady[1]
        if first ~= nil and kind.share > share then best, share = first.item, kind.share end
    end
    return best
end

-- A loop's main drop where it can mine none of its ores: the ore of the most modelled units an
-- hour, the lower id on a tie; nil where it lists none.
function F.mostUnits(yield)
    local best, most = nil, 0
    for _, id in ipairs(F.ids(yield)) do
        if yield[id] > most then best, most = id, yield[id] end
    end
    return best
end

-- Every loop the route core offers, zone by zone (BBB:FarmRouteZones, BBB:FarmRoutes), as
-- rows under the paint's context; none where it offers none.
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

-- Every farm of the document as rows under one paint: `rows, ctx, who, identity`.
function F.rank(memo)
    local doc = F.document()
    local ctx = F.context(nil, nil, memo)
    ctx.figures = ctx.on
    local who = F.character(ctx.identity.faction)
    -- Whether this paint may read a figure at all, for the page beside a paint that drew one.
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
    -- A figure taken back takes its age with it.
    if ctx.memo.broken then
        ctx.figures = false
        for _, row in ipairs(rows) do
            row.copper, row.hour, row.oldest = nil, nil, nil
            if row.figures ~= nil then row.figures.without, row.figures.with = nil, nil end
        end
    end
    -- Each row's lead by its gold (a kill area's the one its name leads with), and each loop's
    -- zone's mining farm, whose measured figure its hover sets beside the loop's.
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
    -- Two kill areas of one zone under one lead tell themselves apart by their bands, and where
    -- the bands are one too, by their centres.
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

-- The prices state of a paint, and the cause words where no auction figure is drawn.
function F.prices(ctx)
    if not ctx.on then return "off", "off" end
    if not ctx.identity.ok then return "unavailable" end
    if ctx.memo.broken then return "closed", F.shared("CraftNoFiguresLapsedCause") end
    if ctx.memo.open == nil then return "vendor_only", F.shared("CraftNoFiguresLapsedCause") end
    return "priced"
end

-- The zone filter's choices: `maps` as { map, name }, the player's own zone first, then by
-- the client's name, the unnamed last.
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

-- The row as the view reads it.
function F.public(row)
    local measured = nil
    if row.kind == "r" then measured = row.measuredRow and { copper = row.measuredRow.copper } or false end
    local figures = nil
    if row.kind == "d" and type(row.figures) == "table" then
        figures = { without = row.figures.without, with = row.figures.with,
            ranks = row.figures.ranks, disenchants = row.figures.disenchants }
    end
    return { id = row.id, kind = row.kind, map = row.map, route = row.route, method = row.method,
        name = row.name, fit = row.fit, fits = row.fits, reason = row.reason, copper = row.copper,
        figures = figures, mark = row.mark, items = row.items, lap = row.lap, spots = row.spots,
        adjPct = row.adjPct, elite = row.elite, unpriced = row.unpriced, needs = row.needs,
        where = row.where, minutes = row.minutes, lead = row.lead, measured = measured }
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
    local vm = { prices = prices, cause = cause, rows = {}, dungeons = dungeons,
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
        if not zoned[row.map] then
            zoned[row.map] = true
            zones[#zones + 1] = row.map
        end
        -- A loop is a mining row: the Mining choice shows it. A dungeon row fails closed on its own fit.
        local fits
        if row.kind == "d" then
            fits = not filters.fits or row.fits == true
        else
            fits = vm.fit == "unknown" or not filters.fits or row.fits ~= false
        end
        if fits then anyFit = true end
        local kinded = filters.kinds[row.kind == "r" and "m" or row.kind]
        if kinded and (filters.zone == nil or row.map == filters.zone) then
            if fits then
                vm.rows[#vm.rows + 1] = F.public(row)
                if row.kind == "r" then loops = loops + 1 end
                -- Only a figure the page draws counts toward the stamp (BBB.FarmRound); the order
                -- above is the raw figure's.
                local drawn = BBB.FarmRound(row.copper) ~= nil
                if drawn then figured = true end
                if drawn and row.oldest ~= nil then
                    auction = true
                    if oldest == nil or row.oldest.at < oldest.at then oldest = row.oldest end
                end
                -- A loop's hover sets its zone's measured mining beside its figure.
                local measured = row.kind == "r" and row.measuredRow or nil
                if measured and BBB.FarmRound(measured.copper) ~= nil and measured.oldest ~= nil then
                    auction = true
                    if oldest == nil or measured.oldest.at < oldest.at then oldest = measured.oldest end
                end
            end
        end
    end
    vm.auction = auction
    vm.zone = filters.zone
    if filters.zone ~= nil and not zoned[filters.zone] then zones[#zones + 1] = filters.zone end
    vm.zones = F.zoneList(zones)
    -- No fit only where nothing fits with every kind and every zone shown; a list a filter
    -- emptied is no match.
    if #rows == 0 then
        vm.state = "no_farms"
    elseif #vm.rows > 0 then
        vm.state = "ranked"
    elseif not anyFit then
        vm.state = "no_fit"
    else
        vm.state = "no_match"
    end
    -- Vendor value only where a row shown draws a figure and none of them an auction one.
    local stamp = F.stamp(oldest)
    if stamp == nil and figured and (prices == "priced" or prices == "vendor_only" or prices == "unavailable") then
        stamp = { vendor = true }
    end
    -- A table that holds no farm, the empty one beside the addon among them, dates nothing.
    local farms = yieldFarms + dungeonFarms
    local dated = F.headerDate(doc, yieldFarms, idoc, dungeonFarms)
    vm.header = { farms = farms, shown = #vm.rows, loops = loops, stamp = stamp,
        to = dated and dated.to or nil, generated = dated and dated.generated or nil,
        realm = ctx.identity.realm, faction = ctx.identity.faction,
        display = F.rule.text(F.shared("GetDisplayRealmName")) }
    -- The rank before is held only for the frames between this rank and its paint, while the page
    -- reads its last paint's, and never where this rank reads no figure, broke or lost a source the
    -- one before had open: that paint's figures go, its memo reading as closed from now on.
    local last = F.last
    local fresh = last ~= nil and not rawequal(last.ctx.memo, memo)
    local closed = fresh and (not ctx.gate or ctx.memo.broken or F.lost(last.ctx.memo.open, ctx.memo.open))
    if closed then last.ctx.memo.broken = true end
    F.prev = (fresh and not closed) and last or nil
    F.last = { rows = rows, ctx = ctx, who = who, doc = doc, idoc = idoc, vm = vm,
        broken = ctx.memo.broken == true }
    return vm
end

-- Whether a source open in `was` (a memo's open sources) is closed in `now`.
function F.lost(was, now)
    if type(was) ~= "table" or type(now) ~= "table" then return false end
    return (was.delivered and not now.delivered) or (was.scan and not now.scan) or (was.peer and not now.peer)
        or false
end

--- The page draws the paint of `memo` now (nil: none): the rank before the latest is no longer
--- held for it.
function BBB:FarmsPainted(memo)
    if memo == nil or (F.last ~= nil and rawequal(F.last.ctx.memo, memo)) then F.prev = nil end
end

--- The list's view model, built from `memo` (a fresh one where none is given). Call it only
--- while the page shows (BBB:FarmsShowing). Answers:
---   state     "ranked"; "no_farms" (no farm and no loop: the document refused or holding no
---             farm, and no route offered); "no_fit" (no row of any kind or zone fits this
---             character, "Fits this character" on); "no_match" (rows fit, and the kind or the
---             zone filtered out every one); "error" (the model raised: nothing else is set)
---   prices    "priced" (auction figures drawn); "vendor_only" (no price source open);
---             "unavailable" (realm, region or faction not read: `missing` names which);
---             "off" (the addon's price switch) or "closed" (a source closed during the paint):
---             under these two no row carries a figure; for these two and "vendor_only"
---             `cause` is BBB:CraftNoFiguresLapsedCause()'s word
---   missing   for "unavailable": a list of "realm", "region", "faction", in that order
---   cause     for "off" and "closed"
---   auction   true where any row's figure holds an auction figure (arm the retraction)
---   zone      the zone the list is held to this session (BBB:FarmsSetZone), nil for all
---   zones     the zone filter's choices, { map, name } each: every zone with a row, whatever
---             the filters, and the one held to, the player's own first
---   fit       "read", or "unknown" when the level, the faction or a gathering line is not
---             read: every farm is then shown and `fitMissing` names what was not read
---             ("level", "faction", "mining", "herbalism")
---   header    { farms, shown, loops, stamp, to, generated, realm, faction, display }: how many
---             farms the document holds, how many rows show and how many of those are loops;
---             `stamp` the oldest auction figure
---             among the rows shown ({ at, text }), or { vendor = true } where only
---             vendor value is drawn, or nil; the table's date and when it was made (nil where it
---             holds no farm); the realm
---             and faction the figures are for (nil where unread); `display` the realm as the
---             game spells it, for words a player reads (nil where unread)
---   rows      the farms and the loops in one order, the model's (gold an hour after the
---             thin-data factor, then the level band, a gathering farm's being its danger and a
---             loop having none, then the id), each row:
---     id        the row's id: a farm's ("k:<map>:<creature>", "m:<map>:0", "h:<map>:0") or a
---               loop's ("r:<map>:<size>")
---     kind      "k" (kill area), "m" (mining), "h" (herbalism) or "r" (a mining loop the route
---               core offers, BBB:FarmRoutes; the Mining chip shows and hides it with the
---               mining farms)
---     map       the uiMap id
---     route     a loop's size, "tight", "medium" or "wide"; nil for a farm
---     name      { zone, lead, band, where } for a farm: the zone's name from the client (nil
---               while unread), the lead item id (a kill area's first steady item; nil: coin and
---               vendor goods, or a gathering farm) and, where two kill areas of one zone share
---               a name, { min, max } to tell them apart, and where they share that too, their
---               centre { x, y }; { zone, size } for a loop, `size` its route
---     fit       { min, max } (a kill area's level band, 0 unknown) or { profession = "mining" |
---               "herbalism", danger = <level, 0 unknown>, over = true where that danger is
---               more than 2 levels above the character's (nil while the level is not read) };
---               a loop's is { profession = "mining", danger = 0 }
---     fits      true, false, or nil while the character is not read; a loop's is decided as a
---               mining farm's, its ores standing for the mix at the skill the document's
---               mining nodes need for each
---     reason    why it does not fit: "level", "elite", "faction" (a kill area's), "profession",
---               "skill" (a gathering farm's or a loop's, whose creatures never fail it); nil
---     copper    gold an hour in copper after the thin-data factor, or nil where none is drawn;
---               a loop's is BBB:FarmHourValue's over its own modelled units, with no factor
---               and no vendor figure, nil unless every one of its items has an auction figure
---     mark      the one mark that applies, first of "elite", "skill" (a node's skill not
---               known), "thin" (the thin-data factor under 90%), "unpriced" (an item with no
---               figure); nil; a loop's is always "modelled", its figure being a model's
---     items     up to three leading item ids, the most units an hour first: a loop's ores
---     lead      the item of the most gold an hour at the paint's figures (of the most units
---               where none may be read); a gathering farm whose yield lists none (no node kind
---               within the character's skill) its largest node kind's first item, a loop that
---               can mine none of its ores the ore of the most modelled units an hour; nil where
---               there is none
---     adjPct    the thin-data factor in whole percent (a loop's 100)
---     unpriced  true where an item had no figure (a loop's: no auction figure)
---     elite     true for a kill area whose readings are elite at ELITE_PCT or more
---     needs     a gathering farm's or a loop's { profession, skill, unknown }: the highest
---               skill its main node kinds (a loop's main ores) need, `unknown` where one's is
---               not known
---     where     { x, y }, its centre in whole map percent (a loop's spots'); nil for none
---     minutes   a loop's lap in whole minutes, one at the least
---     measured  a loop's zone's mining farm as { copper } (nil copper where none is drawn), or
---               false where its zone has none
function BBB:FarmsViewModel(memo)
    F.dirty = false
    pcall(F.check)
    local ok, vm = pcall(F.build, memo)
    if ok then return vm end
    return { state = "error", rows = {}, header = { farms = 0, shown = 0 } }
end

-- Whether `held` (F.last or F.prev) is the rank of `memo` as it stands.
function F.holds(held, memo)
    return held ~= nil and memo ~= nil and rawequal(memo, held.ctx.memo) and (memo.broken == true) == held.broken
end

-- The rank a detail reads: the paint's own where `memo` is that paint's (the latest rank or the
-- one before it), else a fresh one.
function F.ranked(memo)
    local held = F.holds(F.last, memo) and F.last or F.holds(F.prev, memo) and F.prev or nil
    if held ~= nil then return held.rows, held.ctx, held.who, held.doc, held.idoc end
    return F.rank(memo)
end

-- A yield's items as rows under a paint's context, the most gold an hour first: { kind = "item",
-- id, perHour, count, copper, gold, basis, other, age, vendor, short }, `count` its units an
-- hour lowered by `factor` (whole percent) and `gold` count times `copper`, nil where no
-- figure is drawn.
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

-- The rows of an hour of `yield` (item id to units an hour), priced as a farm's, under
-- `memo` (a paint's, BBB:FarmsPaintMemo) at this character's basis: each item's units an
-- hour lowered by `factor` (whole percent, 100 where nil), what one is worth and their
-- product, as F.yieldRows answers them, the most gold first. `vendor` maps an item id to
-- what a vendor pays (a yields document's figure). Every figure is nil where none may be
-- drawn. The model's own: a view reads a breakdown through BBB:FarmsDetail alone.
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

-- A farm's breakdown: its items, then a kill area's or dungeon farm's coin and vendor goods a
-- unit at its units an hour, each after the thin-data factor, so the gold sums to its figure.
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

-- What Needs says of a gathering farm: its profession and the highest skill a node kind
-- holding a quarter of the visits or more asks; `unknown` where such a kind's is not known.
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

-- The chests of the kinds the map shows now within `yards` of one of `points` (map fractions
-- x1, y1, ...) on map `map`; nil where the marks are off or not offered, or the map's size is
-- not read.
function F.chests(map, points, yards)
    if type(points) ~= "table" or #points < 2 then return nil end
    local places = F.shared("ChestPlacesShown", map)
    if type(places) ~= "table" then return nil end
    local w, h = F.shared("FarmMapYards", map)
    if type(w) ~= "number" or type(h) ~= "number" or w <= 0 or h <= 0 then return nil end
    local count, reach = 0, yards * yards
    -- The points' box widened by the reach: a place outside it is near none of them.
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
        -- One place that is no pair of map fractions costs that place alone.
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

-- How many rows of the rank stand on map `map`.
function F.onMap(rows, map)
    local n = 0
    for _, row in ipairs(rows) do
        if row.map == map then n = n + 1 end
    end
    return n
end

-- The chests near `row` (F.chests), counted once a paint on its memo.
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

-- The detail of one row: a farm's breakdown, jackpots, place and chests; a loop's lap, items,
-- centre and chests.
function F.detail(id, memo)
    local rows, ctx, who, doc = F.ranked(memo)
    local prices = F.prices(ctx)
    for _, row in ipairs(rows) do
        if row.id == id and row.kind == "r" then
            local out = F.public(row)
            out.prices, out.stamp = prices, F.stamp(row.oldest)
            out.lap, out.spots = row.lap, row.spots
            out.items = F.breakdown(row, ctx)
            out.yours = F.yoursOf(row, ctx)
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
            local out = F.public(row)
            out.prices = prices
            out.pace = floor(farm.pace * 10 + 0.5) / 10
            out.count = farm.pace * farm.adjPct / 100
            out.adjPct = farm.adjPct
            out.stamp = F.stamp(row.oldest)
            if row.hour ~= nil and farm.pace > 0 then out.unitCopper = floor(row.hour / farm.pace + C.EPS) end
            if farm.kind == "k" or farm.kind == "d" then
                out.coin, out.grey, out.gear = farm.coin, farm.grey, farm.gear
            elseif doc ~= nil then
                out.needs = F.needs(doc, farm, who)
            end
            out.items = F.breakdown(row, ctx)
            out.jackpot = F.jackpots(doc, farm, who, row.yield, ctx)
            out.yours = F.yoursOf(row, ctx)
            out.alone = F.onMap(rows, row.map) == 1
            if farm.kind ~= "d" then
                -- A centre of 0:0 is the document's word for no place.
                local placed = farm.x ~= 0 or farm.y ~= 0
                out.where = { map = farm.map, x = placed and farm.x or nil, y = placed and farm.y or nil }
                if placed then out.chests = F.chestsOf(ctx, row, { farm.x / 100, farm.y / 100 }, C.NEAR_CHESTS) end
            end
            return out
        end
    end
    return nil
end

-- A farm's jackpot items at vendor pay: one in how many units (at least one), never an
-- auction figure, and none its breakdown already lists (`listed`, its yield).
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

--- The detail of row `id` from `memo` (the list's own rank where `memo` is its paint's), or
--- nil for an id no row holds. A loop's ("r:<map>:<size>") carries id, kind, map, route, name,
--- fit, fits, reason, mark, copper, prices, stamp, items (every one of its items, as below, at
--- no factor), yours, alone, chests, where ({ map, x, y }, x and y its spots' centre in whole
--- map percent, nil where it has none) and `lap` (seconds) and `spots`, its spot count. A
--- farm's:
---   id, kind, map, name, fit, fits, reason, mark, copper   as on its row
---   prices      the list's prices state
---   unitCopper  what one unit (a looted kill, a node visit) brings, before the factor; nil
---               where no figure is drawn
---   pace        units an active solo hour, as measured (one decimal)
---   count       units an active hour after the thin-data factor: count times unitCopper is
---               the figure
---   adjPct      the thin-data factor in whole percent (100, 90, 75, 50); thin when under 90
---   coin, grey, gear   a kill area's copper a looted kill in coin, poor items and gear at
---               vendor pay; nil for a gathering farm
---   needs       a gathering farm's { profession, skill, unknown }: the highest skill a node
---               kind holding a quarter of its visits or more asks, `unknown` where such a
---               kind's is not known; nil for a kill area
---   items       the figure's breakdown, the most gold first (F.yieldRowsAt's rows): every
---               item { kind = "item", id, perHour, count, copper, gold, basis, other, age,
---               vendor, short } with its units an hour as measured and after the factor, what
---               one is worth (nil: no figure), count times that, "market", "buyout" or
---               "vendor", `other` true where the basis asked for had none, the auction
---               figure's own source-and-age words (nil for a vendor figure), the vendor
---               figure and `short`, those words without "updated"; then a kill area's
---               { kind = "coin" } and { kind = "goods" } with `count` its kills an hour after
---               the factor, `copper` a kill's coin or vendor goods and `gold`. Where the
---               figure is drawn, the gold of every row sums to it before its rounding
---   jackpot     up to four { id, oneIn, vendor }: one in how many units drops it, and what a
---               vendor pays (never an auction figure)
---   where       { map, x, y }, the whole map percent of the farm's centre; x and y nil
---               where the document gives none (a centre of 0:0)
---   chests      how many chest places of the kinds the map shows lie within 300 yards of the
---               centre (a loop's: within 150 yards of one of its spots); nil where the marks
---               are off or not offered, or there is no centre
---   alone       true where this is the only row of the rank on its map
---   stamp       the oldest auction figure behind its figures, as the header's: { at, text }
---   yours       what this player looted on the farm's map this session, as BBB:FarmYours
---               answers it under the same memo; nil before the first gain or where no figure
---               may be drawn
function BBB:FarmsDetail(id, memo)
    if type(id) ~= "string" then return nil end
    local ok, out = pcall(F.detail, id, memo)
    return ok and out or nil
end

--- A row's hover reads this rather than its whole detail: row `id`'s items under `memo` as
--- its detail's `items` lists them (no coin or vendor goods row, no words of age), and nothing
--- else; nil for an id no row holds.
function BBB:FarmsDrops(id, memo)
    if type(id) ~= "string" then return nil end
    local ok, out = pcall(function()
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
                end
                return items
            end
        end
        return nil
    end)
    return ok and out or nil
end

--- The page's age tick: the words of `vm`'s stamp and of `detail` (a BBB:FarmsDetail answer:
--- its stamp, its items' ages and This session's stamp) said again in place as the clock reads
--- them now, from the figures their paint read: nothing is read or ranked. Answers whether the
--- stamp's words changed and whether an item's age did.
function BBB:FarmsReword(vm, detail)
    local ok, stamp, moved = pcall(function()
        local function again(entry)
            local src = type(entry) == "table" and F.ages[entry] or nil
            if src == nil then return false end
            local words, any = F.words(src), false
            if entry.text ~= nil and words ~= nil and words ~= entry.text then entry.text, any = words, true end
            if entry.age ~= nil and words ~= nil and words ~= entry.age then entry.age, any = words, true end
            if entry.short ~= nil then
                local short = F.words(src, true)
                if short ~= nil and short ~= entry.short then entry.short, any = short, true end
            end
            return any
        end
        local said = again(type(vm) == "table" and type(vm.header) == "table" and vm.header.stamp or nil)
        local shown = false
        if type(detail) == "table" then
            again(detail.stamp)
            -- This session's stamp is read where its hover asks: only the items' ages are drawn.
            again(type(detail.yours) == "table" and detail.yours.stamp or nil)
            for _, entry in ipairs(type(detail.items) == "table" and detail.items or {}) do
                if again(entry) then shown = true end
            end
        end
        return said, shown
    end)
    return ok and stamp == true, ok and moved == true
end

--- Whether this client offers the page: WoW Forever, not on the Hardcore ruleset.
function BBB:FarmsOffered()
    if F.shared("GetGameVersion") ~= "forever" then return false end
    return F.shared("IsForeverHardcore") ~= true
end

--- Core.lua's ruleset reset: where the page's own test answers otherwise than it last did (a
--- Hardcore reading that came after login), the listeners hear "ruleset", and the page, the
--- routes and the chest marks each ask it again.
function BBB:RetractRulesetFarms()
    local here = BBB:FarmsOffered()
    if here == (F.offeredTold ~= false) then return end
    F.offeredTold = here
    F.changed("ruleset")
end

--- Whether Farms is on (Preferences.lua's "farms", the page and the chest marks together):
--- anything but a stored off reads on, an unreadable switch included.
function BBB:FarmsOn() return F.shared("Preference", "farms") ~= false end

--- Turn Farms on or off as the Settings page's switch does. Answers whether it was written.
function BBB:FarmsSetOn(on) return F.shared("SetPreference", "farms", on == true) == true end

--- Whether the farm off list in use takes the page down (FarmDocuments.lua): its sidebar row,
--- the chest button and every mark go as Farms switched off takes them, with nothing said.
function BBB:FarmsWithheld()
    local docs = rawget(BBB, "FarmDocuments")
    if type(docs) ~= "table" or not callable(docs.withheld) then return false end
    local ok, off = pcall(docs.withheld)
    return ok and off == true
end

--- Whether a copy of the yields document lists a farm (FarmYields.lua): read off its header
--- before the document in use is opened, then whether that one holds a farm. The page is
--- registered where one does or where the routes are offered.
function BBB:FarmsListed()
    local yields = BBB.FarmYields
    if type(yields) == "table" and callable(yields.listed) then
        local ok, listed = pcall(yields.listed)
        if ok and listed == true then return true end
    end
    return F.instancesListed()
end

--- Whether the yields or instances document in use holds a farm, opening where not open yet.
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

--- Whether a farm of the yields document in use stands on map `uiMap` with its centre at map
--- fractions `x`, `y` (where a farm's trip leads, its whole map percent over a hundred).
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

-- The one kind the store shows: "k", "m", "h" or "d", else "all". A pre-dungeon choice with
-- no "d" and two of k/m/h hidden stays the remaining one; a stored choice leaving only "d"
-- reads as "all" while no named dungeon row is listed, store untouched.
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
--- held this session, nil for all), fits ("Fits this character", on by default), basis ("market"
--- by default, or "buyout") }.
function BBB:FarmsFilters(dungeons)
    local store = F.store(false)
    if dungeons == nil then
        dungeons = F.last ~= nil and F.last.vm ~= nil and F.last.vm.dungeons == true
    else
        dungeons = dungeons == true
    end
    local kind = F.kindOf(store, dungeons)
    local kinds = {}
    for _, each in ipairs(C.KINDS) do kinds[each] = kind == "all" or kind == each end
    return { kind = kind, kinds = kinds, zone = F.zonePick, fits = not (store and store.fitsOff == true),
        basis = store and store.basis == "buyout" and "buyout" or "market" }
end

function F.changed(reason)
    F.dirty = true
    for _, fn in ipairs(F.listeners) do pcall(fn, reason) end
end

--- Show one kind of row ("k", "m", "h", "d"; the mining loops with "m") or every kind ("all"):
--- stored as the kinds hidden. Answers whether it was written.
function BBB:FarmsSetKind(kind)
    if kind ~= "all" and kind ~= "k" and kind ~= "m" and kind ~= "h" and kind ~= "d" then return false end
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

--- Hold the list to zone `map` this session (uiMap or `i:<instance>`), or to every zone (nil).
--- Kept in session memory alone: a reload shows every zone. Answers whether it was taken.
function BBB:FarmsSetZone(map)
    if map ~= nil and not F.zoneKey(map) then return false end
    F.zonePick = map
    F.changed("filters")
    return true
end

--- Switch "Fits this character". Answers whether it was written.
function BBB:FarmsSetFits(on)
    local store = F.store(true)
    if store == nil then return false end
    store.fitsOff = on == false or nil
    F.changed("filters")
    return true
end

--- The basis every figure leads with: "market" or "buyout".
function BBB:FarmsBasis()
    local store = F.store(false)
    return store and store.basis == "buyout" and "buyout" or "market"
end

--- Choose the basis ("market" or "buyout"). Answers whether it was written.
function BBB:FarmsSetBasis(basis)
    if basis ~= "market" and basis ~= "buyout" then return false end
    local store = F.store(true)
    if store == nil then return false end
    store.basis = basis == "buyout" and "buyout" or nil
    F.changed("filters")
    return true
end

--- The uiMap the player stands in, read through the page's guard, or nil.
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
-- kind's gap.
F.Y = { maps = {}, count = 0, map = nil, since = nil, counter = false, inWorld = true }

-- The frame clock in seconds, or nil.
function F.clock()
    local state, now = F.ask("GetTime")
    if state ~= "read" or type(now) ~= "number" or now ~= now or now < 0 or now >= 2 ^ 53 then
        return nil
    end
    return now
end

-- Whether the player is dead or a ghost, or on a flight: a plain false, nothing or no such
-- call is neither; a true, a secret, a raise or any other answer stops the clock.
function F.halted()
    local state, dead = F.ask("UnitIsDeadOrGhost", "player")
    if state == "raised" or state == "secret" or (state == "read" and dead ~= nil and dead ~= false) then
        return true
    end
    local st, taxi = F.ask("UnitOnTaxi", "player")
    return st == "raised" or st == "secret" or (st == "read" and taxi ~= nil and taxi ~= false)
end

-- Whether Yours counts at all: the page offered, Farms on and not taken down.
function F.counting()
    return BBB.IN_GAME_PRICE_DELIVERY_ENABLED == true and BBB:FarmsOffered() and BBB:FarmsOn()
        and not BBB:FarmsWithheld()
end

-- The map whose clock may run now, or nil.
function F.yoursMap()
    local Y = F.Y
    if Y.counter or not Y.inWorld or not F.counting() or F.halted() then return nil end
    return BBB:FarmsPlayerMap()
end

-- A map's clock at `now`: its banked seconds, and the stretch running since the last sync.
function F.mapClock(rec, map, now)
    local Y = F.Y
    local e = rec.e
    if Y.map == map and now ~= nil and now >= Y.since then e = e + (now - Y.since) end
    return e
end

-- The clock started, stopped or moved to another map as the player now stands: answers the
-- map it runs for and the time read, each nil where none.
function F.sync()
    local Y = F.Y
    -- Nothing counts and no clock runs: no client read at all.
    if Y.map == nil and not F.counting() then return nil, nil end
    local now = F.clock()
    local map = now ~= nil and F.yoursMap() or nil
    if Y.map ~= nil and Y.map ~= map then
        local rec = Y.maps[Y.map]
        if rec ~= nil and now ~= nil and now >= Y.since then rec.e = rec.e + (now - Y.since) end
        Y.map, Y.since = nil, nil
    end
    if map ~= nil and Y.map == nil then Y.map, Y.since = map, now end
    return map, now
end

-- The record of the map the clock runs for, made at its first gain: YOURS_MAPS are the maps
-- looted on, never those only crossed. nil where none may be made.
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

-- An item key as the loot session counts it, its item id, or nil.
function F.keyId(key)
    if type(key) == "number" then return whole(key, 1, C.ID_MAX) end
    if type(key) ~= "string" or #key > 24 then return nil end
    local id = key:match("^(%d+):%d+$")
    return id and whole(tonumber(id), 1, C.ID_MAX) or nil
end

-- One credit from the loot session (BBB:LootSessionListen): an item stack or coin gained on the
-- map the clock runs for, or a counter opening or closing.
function F.hear(kind, a, b)
    if kind == "counter" then
        F.Y.counter = a == true
        F.sync()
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
    for _, fn in ipairs(F.listeners) do pcall(fn, "yours", map) end
end

-- What an item is for the valuation, kept on the paint's memo: "gear" (a weapon or armor
-- piece), "grey" (poor quality), "plain", or false where the client does not say.
function F.goods(memo, id)
    memo.goods = memo.goods or {}
    local held = memo.goods[id]
    if held ~= nil then return held end
    local st, _, _, _, _, _, answer = F.ask("C_Item.GetItemInfoInstant", id)
    local class = st == "read" and whole(answer, 0, 1000) or nil
    local kind = false
    if class == 2 or class == 4 then
        kind = "gear"
    else
        local sq, quality = F.ask("C_Item.GetItemQualityByID", id)
        quality = sq == "read" and whole(quality, 0, 10) or nil
        if quality == 0 then
            kind = "grey"
        elseif class ~= nil and quality ~= nil then
            kind = "plain"
        end
    end
    memo.goods[id] = kind
    return kind
end

-- A farm's Yours under one paint: { copper, seconds, events, rate }, or nil where nothing was
-- looted on its map or no figure may be drawn. Each item the farm's yields list at the larger
-- of its auction figure and what a vendor pays, as the farm's own figure values it; a poor
-- item and a weapon or armor piece at vendor pay alone; anything else the same as a listed
-- item where the client says what it is, else at vendor pay; and the coin. Reads only.
function F.yoursOf(row, ctx)
    if row.kind == "d" then return nil end
    local rec = F.Y.maps[row.map]
    if rec == nil or rec.events < 1 or not ctx.on or ctx.memo.broken then return nil end
    local total, oldest = rec.coin, nil
    for key, n in pairs(rec.items) do
        local id = F.keyId(key)
        if id ~= nil then
            local kind = F.goods(ctx.memo, id)
            local auction = kind == "plain" or (kind == false and (row.yield[id] or 0) > 0)
            local fig = F.item(ctx.memo, id, ctx.basis, row.vendor[id], auction and ctx.gate)
            if fig.copper ~= nil then total = total + n * fig.copper end
            if fig.auction ~= nil and fig.basis ~= "vendor" and (oldest == nil or fig.at < oldest.at) then
                oldest = { at = fig.at, text = fig.age, quote = fig.quote, figure = fig.figure }
            end
        end
    end
    if ctx.memo.broken then return nil end
    local seconds = floor(row.kind == "k" and rec.kill or rec.gather)
    local copper = floor(total + 0.5)
    local rate = seconds >= C.YOURS_RATE and floor(copper * 3600 / seconds) or nil
    return { copper = copper, seconds = seconds, events = rec.events, rate = rate, stamp = F.stamp(oldest) }
end

--- What this player looted at farm `id` this session, at the page's valuation under `memo`
--- (a fresh paint's where none is given): `{ copper, seconds, events, rate }`, `copper` the
--- items at this character's basis (BBB:FarmsBasis) and the coin, `seconds` the active time
--- by the farm's kind's gap (300 s for a kill area, 900 s for a gathering farm), `events` the
--- gains counted, `rate` copper an active hour from 1,800 active seconds on and nil before,
--- `stamp` the oldest auction figure behind it ({ at, text }, nil where none counts);
--- nil where nothing was looted on the farm's map this session, the id is not the document's,
--- or no figure may be drawn. Reads only, and nothing of it is saved.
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

-- ── Listening ───────────────────────────────────────────────────────────────

--- `fn(reason)` whenever what the list reads may have changed: "prices", "identity",
--- "skills", "filters", "farms" (Farms switched either way), "ruleset" (BBB:FarmsOffered
--- answering otherwise at a ruleset reset). The view repaints; nothing is ranked here.
--- `fn("yours", map)` when a gain is counted on `map`: only a detail on that map changed.
function BBB:FarmsListen(fn)
    if not callable(fn) then return false end
    for _, held in ipairs(F.listeners) do
        if rawequal(held, fn) then return true end
    end
    F.listeners[#F.listeners + 1] = fn
    return true
end

--- The view says whether the page is on screen; the list is ranked only while it is.
function BBB:FarmsShowing(shown)
    F.showing = shown == true
    if not F.showing then F.prev = nil end
    return F.showing
end

-- ── The self-check (/bbb status) ────────────────────────────────────────────

-- The answers the page rests on that can be asked with no window open, each read as the page
-- reads it: "read", or "absent", "raised", "secret", "implausible" for a client call, and
-- "unread" for an accessor of the addon that answered nothing usable.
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

-- The askable reads as one line: "UnitLevel=read;...".
function F.checkText()
    local parts = {}
    for _, entry in ipairs(F.askable()) do parts[#parts + 1] = entry.key .. "=" .. entry.state end
    return concat(parts, ";")
end

-- The session's self-check, run once at the page's first paint or the first /bbb status where
-- the page is offered: kept for the session, and written beside the last build's answers only
-- into a store this character already has.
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

--- The /bbb status row for the page's reads, each read as it is asked: those that fail now,
--- and those whose answer changed since the last client build, or nil when there is nothing
--- to say or the page is not offered.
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

--- Which of realm, region and faction are not read now, as one word list ("realm,faction");
--- "" where all three are. The page asks it while it shows prices unavailable.
function BBB:FarmsIdentityMissing()
    local _, missing = F.identity()
    return concat(missing, ",")
end

--- The client's name for zone `map` (uiMap or `i:<instance>`), read through the page's guard, or nil.
function BBB:FarmsZoneName(map)
    if not F.zoneKey(map) then return nil end
    return F.zone(map)
end

--- The page drew an auction figure: a later paint with none says the prices ended.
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
                -- Yours' clock: a death, a flight, a zone line crossed.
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
