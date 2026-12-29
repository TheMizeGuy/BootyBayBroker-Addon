-- A Retail farm document is private to this session. The page takes the reader at load.
local _, BBB = ...
local bridge = BBB._farmDocumentsBridge
BBB._farmDocumentsBridge = nil
if not bridge then return end
local M = {}
BBB._retailFarmModel = M

local plain, call = BBB.PlainValue, BBB.ClientCall
local MAX, MAX_ID, MAX_BYTES = 9007199254740991, 2147483647, 1048576
local AGE = 7 * 86400
local REGIONS = { us = "US", eu = "EU", kr = "KR", tw = "TW" }
local GATHER = { mining = true, herbalism = true, skinning = true, fishing = true }
local FLIGHT = { mining = "m", herbalism = "h", combined = "mh" }
local SIZES = { tight = { 6, 8 }, medium = { 12, 16 }, wide = { 24, 32 } }
local RESETS = { weekly = true, daily = true, repeatable = true }
local DESTROY = { disenchant = "disenchant", prospecting = "prospect", milling = "mill" }

local function number(text, lo, hi)
    if not text or #text > 16 or not text:match("^[0-9]+$") or (#text > 1 and text:byte() == 48) then return end
    local value = tonumber(text)
    if value >= lo and value <= (hi or MAX_ID) then return value end
end

local function split(text, separator, limit)
    local parts, from = {}, 1
    while #parts < limit do
        local at = text:find(separator, from, true)
        if not at then
            parts[#parts + 1] = text:sub(from)
            return parts
        end
        parts[#parts + 1], from = text:sub(from, at - 1), at + 1
    end
    return {}
end

local function header(nextLine)
    if nextLine() ~= "retailfarms 1" or nextLine() ~= "edition=retail" then return end
    local region = REGIONS[nextLine():match("^region=(%l%l)$")]
    local realm = number(nextLine():match("^realm=(%d+)$"), 0)
    local patch = nextLine():match("^patch=([%d.]+)$")
    local major, minor, fix = (patch or ""):match("^(%d+)%.(%d+)%.(%d+)$")
    local generated = number(nextLine():match("^generated=(%d+)$"), 1, 4102444800)
    -- A delivery schedule can reveal the player's plan. Discard it wherever supplied.
    local floor = nextLine()
    if floor == "speed=daily" or floor == "speed=hourly" then floor = nextLine() end
    if not region or not realm or not number(major, 1, 999) or not number(minor, 0, 999)
        or not number(fix, 0, 999) or not generated or floor ~= "floor=3" then return end
    return { region = region, realm = realm, patch = patch, generated = generated,
        groups = {}, zones = {}, gives = {} }
end

local function profession(text, method)
    local p = split(text, ":", 5)
    if #p ~= 5 or p[1] ~= method then return end
    local lo, hi, tool, line = number(p[2], 1, 65535), number(p[3], 1, 65535), number(p[4], 0), number(p[5], 1)
    if not ((p[2] == "-" and p[3] == "-") or (lo and hi and lo <= hi)) or (p[4] ~= "-" and not tool)
        or (p[5] ~= "-" and not line) then return end
    return { method = method, low = lo, high = hi, tool = tool, line = line }
end

local function farm(f, doc)
    if #f ~= 25 then return end
    local kind, first, second = f[2]
    local run = kind == "dungeon" or kind == "raid"
    if kind == "combined" then
        first, second = profession(f[9], "mining"), profession(f[10], "herbalism")
        if not first or not second then return end
    elseif GATHER[kind] then
        first = profession(f[9], kind)
        if not first or f[10] ~= "-" then return end
    elseif not (run or kind == "kill") or f[9] ~= "-" or f[10] ~= "-" then
        return
    end
    local map, difficulty, expansion = number(f[3], 1), number(f[4], 0), number(f[5], 0, 255)
    local low, high = number(f[7], 1, 255), number(f[8], 1, 255)
    local runs, days = number(f[13], 3), number(f[14], run and 3 or 2, 28)
    local elapsed, seconds = number(f[15], run and 1 or 7200), number(f[16], 0, 86400)
    if not map or not difficulty or not expansion or not low or not high or low > high
        or not runs or not days or runs < days or not elapsed or not seconds then return end
    if run then
        -- Expansion zero is the original game. Never offer a solo run in the patch's own expansion.
        if f[6] ~= "1" or expansion >= tonumber(doc.patch:match("^%d+")) - 1 or difficulty == 0
            or f[11] ~= "run" or not RESETS[f[12]] or seconds == 0 then return end
    elseif f[6] ~= "0" or difficulty ~= 0 or f[11] ~= "hour" or f[12] ~= "-" or seconds ~= 0 then
        return
    end
    local coin, vendor = number(f[17], 0, MAX), number(f[18], 0, MAX)
    local commodity, gear = number(f[19], 0, MAX), number(f[20], 0, MAX)
    local total, lower, upper = number(f[21], 1, MAX), number(f[22], 0, MAX), number(f[23], 0, MAX)
    local count = number(f[25], 0, 1024)
    if not coin or not vendor or not commodity or not gear or not total or not lower or not upper
        or lower > upper or not number(f[24], 0, 1) or not count or coin + vendor + commodity + gear ~= total
        or (doc.realm == 0 and gear > 0) then return end
    return { kind = kind, map = map, difficulty = difficulty, expansion = expansion, low = low, high = high,
        first = first, second = second, run = run, reset = f[12], runs = runs, days = days, elapsed = elapsed,
        seconds = seconds, coin = coin, vendor = vendor, commodity = commodity, gear = gear, total = total,
        lower = lower, upper = upper, partial = f[24] == "1", items = {}, count = count }
end

local function items(row, doc, nextLine)
    local used, remaining = {}, { vendor = row.vendor, commodity = row.commodity, gear = row.gear }
    for i = 1, row.count do
        local f = split(nextLine(), ",", 6)
        if #f ~= 6 or f[1] ~= "I" then return false end
        local id, variant, basis = number(f[2], 1), f[3], f[4]
        local units, copper = number(f[5], 0, MAX), number(f[6], 1, MAX)
        local key = f[2] .. ":" .. variant
        if not id or id == 82800 or used[key] or not units or not copper or not remaining[basis]
            or copper > remaining[basis] then return false end
        if variant == "-" then
            if basis == "gear" then return false end
            variant = nil
        elseif basis == "commodity" or not variant:match("^g:") or BBB.RetailVariantItemId(variant) ~= id then
            return false
        end
        row.items[i] = { id = id, variant = variant, basis = basis, units = units, copper = copper }
        used[key], remaining[basis], doc.gives[id] = true, remaining[basis] - copper, true
    end
    return remaining.vendor == 0 and remaining.commodity == 0 and remaining.gear == 0
end

local function point(sx, sy, methods)
    local x, y = number(sx, 50, 9950), number(sy, 50, 9950)
    if not x or not y or x % 100 ~= 50 or y % 100 ~= 50 then return end
    if methods == "m" or methods == "h" or methods == "mh" then return x * 10000 + y end
end

local function spot(f, doc)
    if #f ~= 5 then return false end
    local zone, methods = doc.zones[number(f[2], 1)], f[5]
    local key = point(f[3], f[4], methods)
    if not zone or not key or zone.spots[key] then return false end
    local routes = zone.routes
    if not routes.combined and ((methods ~= "h" and not routes.mining)
        or (methods ~= "m" and not routes.herbalism)) then return false end
    zone.spots[key] = methods
    for kind, list in pairs(zone.places) do
        if kind == "combined" or methods == "mh" or FLIGHT[kind] == methods then list[#list + 1] = key end
    end
    return true
end

local function route(f, doc)
    if #f < 13 then return false end
    local zone, kind, size = doc.zones[number(f[2], 1)], f[3], f[4]
    local routes, bounds = zone and zone.routes[kind], SIZES[size]
    local distance, seconds, stops = number(f[5], 1), number(f[6], 0), #f - 7
    if not routes or routes[size] or not bounds or not distance or not seconds or f[7] ~= f[#f]
        or stops < bounds[1] or stops > bounds[2] then return false end
    local path, seen, mines, herbs = {}, {}, 0, 0
    for i = 7, #f - 1 do
        local x, y, methods = f[i]:match("^(%d+):(%d+):(%l+)$")
        local key = point(x, y, methods)
        local supported = key and zone.spots[key]
        if not supported or seen[key] or (supported ~= "mh" and supported ~= methods)
            or (kind ~= "combined" and FLIGHT[kind] ~= methods) then return false end
        path[#path + 1], seen[key] = key, true
        if methods ~= "h" then mines = mines + 1 end
        if methods ~= "m" then herbs = herbs + 1 end
    end
    if kind == "combined" and math.min(mines, herbs) * 4 < stops then return false end
    routes[size] = { points = path, distance = distance, seconds = seconds }
    return true
end

local function salvage(f, yields)
    if #f < 14 or not DESTROY[f[2]] then return false end
    local id, grade, variant = number(f[3], 1), number(f[4], 0, 5), f[5]
    local quantity, casts = number(f[8], 1, 1000), number(f[13], 200, 250000)
    if not id or id == 82800 or not grade or not quantity or not casts
        or not number(f[6], 0, 255) or not number(f[7], 1) or not number(f[9], 1, 255)
        or not number(f[10], 1) or not number(f[11], 1, 65535) or not number(f[12], 0) then return false end
    if f[2] == "disenchant" then
        if grade ~= 0 or quantity ~= 1 or not variant:match("^g:")
            or BBB.RetailVariantItemId(variant) ~= id then return false end
    elseif variant ~= "-" then
        return false
    end
    local key = table.concat(f, ",", 2, 12)
    if yields[key] then return false end
    local materials, seen = {}, {}
    for i = 14, #f do
        local a, b, c, d = f[i]:match("^(%d+):(%d+):(%d+):(%d+)$")
        local item, tier, hits = number(a, 1), number(b, 0, 5), number(c, 20, casts)
        local units = hits and number(d, hits, hits * 32000)
        if not item or item == id or item == 82800 or seen[item] or not tier or not units then return false end
        seen[item] = true
        materials[#materials + 1] = { id = item, grade = tier, hits = hits, units = units }
    end
    yields[key] = { casts = casts, materials = materials }
    return true
end

local function before(a, b)
    if a.total ~= b.total then return a.total > b.total end
    return a.map < b.map
end

local function add(doc, groups, seen, f, row)
    local identity = table.concat(f, ",", 2, 10)
    if seen[identity] then return false end
    seen[identity] = true
    local key = row.kind .. "," .. table.concat(f, ",", 4, 12)
    local group = groups[key]
    if not group then
        group = { rows = {} }
        groups[key], doc.groups[#doc.groups + 1] = group, group
    end
    group.rows[#group.rows + 1] = row
    if FLIGHT[row.kind] then
        local zone = doc.zones[row.map] or { spots = {}, routes = {}, places = {} }
        doc.zones[row.map] = zone
        zone.routes[row.kind], zone.places[row.kind] = {}, {}
    end
    return true
end

function M.decode(text, incremental)
    if type(text) ~= "string" or #text > MAX_BYTES or text:sub(-1) ~= "\n" then return end
    local from, work = 1, 0
    local function nextLine()
        local at = text:find("\n", from, true)
        if not at or at - from > 1024 then return "" end
        local line = text:sub(from, at - 1)
        from, work = at + 1, work + 1
        if incremental and work >= 96 then
            work = 0
            coroutine.yield()
        end
        return line
    end
    local doc = header(nextLine)
    if not doc then return end
    local groups, seen, farms, drops, spots, routes = {}, {}, 0, 0, 0, 0
    local line = nextLine()
    while line:sub(1, 2) == "F," do
        local f = split(line, ",", 25)
        local row = farm(f, doc)
        if not row or farms >= 2048 or drops + row.count > 16384 or not add(doc, groups, seen, f, row)
            or not items(row, doc, nextLine) then return end
        farms, drops = farms + 1, drops + row.count
        line = nextLine()
    end
    while line:sub(1, 2) == "S," do
        if spots >= 40000 or not spot(split(line, ",", 5), doc) then return end
        spots, line = spots + 1, nextLine()
    end
    while line:sub(1, 2) == "R," do
        if routes >= 2048 or not route(split(line, ",", 39), doc) then return end
        routes, line = routes + 1, nextLine()
    end
    local counts = { "N", farms, drops, spots, routes }
    local yields = 0
    while line:sub(1, 2) == "Y," do
        local fields = split(line, ",", 45)
        doc.yields = doc.yields or {}
        if doc.realm ~= 0 or yields >= 2048 or not salvage(fields, doc.yields) then return end
        work, yields = work + #fields - 13, yields + 1
        line = nextLine()
    end
    if yields > 0 then counts[6] = yields end
    if farms + yields == 0 or from ~= #text + 1 or line ~= table.concat(counts, ",") then return end
    for _, group in ipairs(doc.groups) do
        table.sort(group.rows, before)
    end
    return doc
end

local held, active, regional, generation, key, fault = {}
local function authorized()
    return BBB.FARM_DOCUMENTS_DELIVERY_ENABLED == true and BBB:GetGameVersion() == "retail"
        and BBB:AppInfoRefusal() == nil and BBB:MarketCollectionConsented()
        and BBB:CollectionGeneration() == generation
end

local function usable(doc, market)
    if not doc or not authorized() then return false end
    local now = BBB:ServerNow()
    return now ~= nil and now >= doc.generated and now - doc.generated < AGE
        and plain(call(_G.GetBuildInfo)) == doc.patch and BBB:GetUploadRegionKey() == doc.region
        and ((doc.realm == 0 and market == doc.region)
            or (doc.realm > 0 and market ~= doc.region and BBB:GetUploadRealmName() and market == BBB:GetDataKey()))
end

function M.current()
    if active and not usable(active, key) then active, fault = nil, "expired" end
    return active
end

function BBB:RetailDestroyAvailable()
    if regional and not usable(regional, regional.region) then regional = nil end
    return regional ~= nil
end

local function integer(n, lo, hi)
    return type(n) == "number" and n >= lo and n <= (hi or MAX_ID) and n == math.floor(n)
end

local function match(doc, row, input)
    if type(input) ~= "table" or not DESTROY[input.method] or DESTROY[input.method] ~= row.method
        or row.itemId ~= input.sourceId or row.spellId ~= input.spell or row.minStack ~= input.inputQuantity
        or not integer(input.sourceId, 1) or not integer(input.inputQualityTier, 0, 5)
        or not integer(input.expansion, 0, 255) or not integer(input.spell, 1)
        or not integer(input.inputQuantity, 1, 1000) or not integer(row.count, input.inputQuantity)
        or not integer(input.playerLevel, 1, 255) or not integer(input.skillLineId, 1)
        or not integer(input.skill, 1, 65535) or not integer(input.toolId, 0) then return end
    local variant = input.inputVariantKey
    if input.method == "disenchant" then
        if row.count ~= 1 or BBB.RetailVariantItemId(variant) ~= row.itemId then return end
    elseif variant ~= nil then
        return
    end
    local identity = table.concat({ input.method, input.sourceId, input.inputQualityTier, variant or "-",
        input.expansion, input.spell, input.inputQuantity, input.playerLevel, input.skillLineId, input.skill,
        input.toolId }, ",")
    return doc.yields[identity]
end

-- Bridge.FormatMoney also bounds every figure the page can draw.
local MAX_COPPER = 10 ^ 12
local function price(result, id, variant, now)
    if not variant and BBB.RetailRequiresVariant(id) ~= false then return end
    local quote = BBB:OwnItemPriceQuote(id, variant)
    if type(quote) ~= "table" or quote.fromPeer or quote.notListed or quote.buyoutUnsupported
        or quote.buyoutFarUnder or not integer(quote.buyout, 1, MAX_COPPER)
        or (variant and (quote.variantExact ~= true or BBB:QuoteOfOneSeller(quote))) then return end
    local at, source = quote.asOf, quote.source
    if not integer(at, 1, now) or now - at >= BBB.HELD_VERDICT_MAX_AGE_SECONDS then return end
    if source == "delivered" then
        if not integer(quote.auctions, 1) then return end
    elseif source ~= "scan" then
        return
    end
    if not result.oldest or at < result.oldest then result.oldest, result.oldestSource = at, source end
    if not result.newest or at > result.newest then result.newest, result.newestSource = at, source end
    return quote.buyout
end

-- Round the entire basket once. Split off whole gold before multiplying by basis points.
local function afterCut(sum, casts, bps)
    local gross = math.floor(sum / casts)
    if (sum - gross * casts) * 2 >= casts then gross = gross + 1 end
    return gross - math.floor(gross / 10000) * bps - math.floor((gross % 10000) * bps / 10000)
end

function BBB:RetailDestroyFigures(row, recipes)
    if not self:RetailDestroyAvailable() or type(row) ~= "table" then return end
    local doc, now = regional, self:ServerNow()
    local input = call(self.RetailDestroyInput, self, row, recipes)
    local cell = match(doc, row, input)
    if not cell or not now or not self:AHPostCutKnown() then return end
    local bps = self:AHPostVendorCutBps()
    if not integer(bps, 0, 9999) then return end
    local result = { generated = doc.generated, casts = cell.casts, materials = {},
        inputQuantity = input.inputQuantity, grade = input.inputQualityTier, variant = input.inputVariantKey,
        expansion = input.expansion, spellId = input.spell, playerLevel = input.playerLevel,
        skillLineId = input.skillLineId, skill = input.skill, toolId = input.toolId }
    local sum = 0
    for i, material in ipairs(cell.materials) do
        local unit = price(result, material.id, nil, now)
        if not unit or unit > math.floor((MAX - sum) / material.units) then return end
        sum = sum + unit * material.units
        result.materials[i] = { id = material.id, grade = material.grade, units = material.units, hits = material.hits }
    end
    result.net = afterCut(sum, cell.casts, bps)
    if result.net > MAX_COPPER then return end
    local unit = price(result, input.sourceId, input.inputVariantKey, now)
    if unit then
        result.cost = unit * input.inputQuantity
        if result.cost > MAX_COPPER then return end
        result.margin = result.net - result.cost
    end
    local ends = self:PriceSurfaceExpiresAt()
    if not ends or not self:RetailDestroyAvailable() then return end
    result.expiresAt = math.min(ends, doc.generated + AGE, result.oldest + self.HELD_VERDICT_MAX_AGE_SECONDS)
    local checked = self:ServerNow()
    if checked and checked >= result.newest and checked < result.expiresAt then return result end
end

-- Only the desktop writer's quoted literal with escaped LF. Never compile a document.
function bridge.retail(market, chunk)
    if BBB.FARM_DOCUMENTS_DELIVERY_ENABLED ~= true or type(market) ~= "string" or #market > 256 then return end
    if held[market] ~= nil or type(chunk) ~= "string" or #chunk > 2 * MAX_BYTES + 9
        or chunk:sub(1, 8) ~= 'return "' or chunk:sub(-1) ~= '"' then
        held[market] = false
        return
    end
    held[market] = chunk
end

local function present(market, chunk)
    local function refuse(reason)
        if market == key then fault = reason end
    end
    if not chunk or chunk:find("\n", 1, true) then return refuse("envelope") end
    local text = chunk:sub(9, -2):gsub("\\n", "\n")
    if #text > MAX_BYTES or text:find("[^A-Za-z0-9 =,:.%-\n]") then return refuse("envelope") end
    local job = coroutine.create(function() return M.decode(text, true) end)
    local function turn()
        if not authorized() then return refuse("policy") end
        local ok, doc = coroutine.resume(job)
        if ok and coroutine.status(job) == "suspended" then
            if not BBB.ClientAfter(0, turn) then refuse("timer") end
            return
        end
        if not ok or not doc then return refuse("decode") end
        if not usable(doc, market) then return refuse("scope") end
        local yields = doc.yields
        doc.yields = nil
        if market == key and #doc.groups > 0 then
            active = doc
            if M.ready then M.ready() end
        end
        if yields then
            regional = { realm = 0, region = doc.region, patch = doc.patch, generated = doc.generated, yields = yields }
            call(BBB.UI and BBB.UI.RepaintOpenSection)
        end
    end
    turn()
end

function BBB:FarmDocumentsStatusRows()
    if not key then return end
    local doc = M.current()
    if not doc and not fault then return end
    local part = BBB.LocaleLabel("PREF_FARMS_LABEL", "Farms")
    local what = doc and BBB.FormatLabel("CMD_STATUS_FARM_DELIVERED", "delivered %s",
        self:AgeSinceText(doc.generated)) or BBB.LocaleLabel("CMD_STATUS_FARM_NONE", "none")
    local row = BBB.FormatLabel("CMD_STATUS_FARM_ROW", "Farm data, %s: %s", part, what)
    if fault then row = BBB.FormatLabel("CMD_STATUS_FARM_REFUSED", "%s · refused: %s", row, fault) end
    return { row }
end

local function login(frame, event)
    bridge.retail = nil
    if not held then return end
    local region, realm = BBB:GetUploadRegionKey(), BBB:GetUploadRealmName()
    if event == "PLAYER_LOGIN" and (not region or not realm) then return end
    frame:UnregisterAllEvents()
    local exact = region and realm and BBB:GetDataKey()
    if exact and held[exact] ~= nil then key = exact
    elseif region and held[region] ~= nil then key = region end
    local chunk = key and held[key]
    local extra = region and key ~= region and held[region]
    held = nil
    if key then
        generation = BBB:CollectionGeneration()
        if not authorized() then fault = "policy" return end
        present(key, chunk)
        -- Realm farms take precedence, but only the regional document carries salvage yields.
        if extra and extra:find("\\nY,", 1, true) then present(region, extra) end
    end
end

local frame = plain(call(_G.CreateFrame, "Frame"))
if frame then
    frame:RegisterEvent("PLAYER_LOGIN")
    frame:RegisterEvent("PLAYER_ENTERING_WORLD")
    frame:SetScript("OnEvent", login)
end

local function api(name, fn)
    local namespace = plain(rawget(_G, name))
    return type(namespace) == "table" and plain(rawget(namespace, fn)) or nil
end

function M.locked()
    local ok, state = BBB.ClientCallAll(_G.InCombatLockdown)
    if not ok then return true end
    return type(state) ~= "nil" and plain(state) ~= false
end

-- Instance MapIDs are not UiMap IDs. Never pin a zone centre as if it were a gathering place.
function M.open(row)
    if not M.current() or row.run or M.locked() then return false end
    local ok = BBB.ClientCallAll(api("C_Map", "OpenWorldMap"), row.map)
    local world = plain(rawget(_G, "WorldMapFrame"))
    return ok and type(world) == "table" and plain(call(world.IsShown, world)) == true
end

function M.pin(row, pointKey)
    local doc = M.current()
    local zone = doc and doc.zones[row.map]
    if row.run or not zone or not zone.spots[pointKey] or M.locked()
        or plain(call(api("C_Map", "CanSetUserWaypointOnMap"), row.map)) ~= true then return false end
    local x, y = math.floor(pointKey / 10000) / 10000, pointKey % 10000 / 10000
    local waypoint = plain(call(api("UiMapPoint", "CreateFromCoordinates"), row.map, x, y))
    if not waypoint or plain(call(api("C_Map", "SetUserWaypoint"), waypoint)) ~= true then return false end
    call(api("C_SuperTrack", "SetSuperTrackedUserWaypoint"), true)
    return true
end
