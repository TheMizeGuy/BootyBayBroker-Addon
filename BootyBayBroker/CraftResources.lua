-- Retail profession currencies. The timer estimates a full bar, never the balance used for a craft.
local _, BBB = ...
local plain = BBB.PlainValue
local MAX_RESOURCE_BYTES = 2048
local MAX_LINES, MAX_ID, MAX_TIME = 12, 2147483647, 9999999999
local R = {}
BBB._craftResources = R

local function read(space, method, ...)
    local api = rawget(_G, space)
    if type(api) == "table" then return plain(BBB.ClientCall(api[method], ...)) end
end

local function whole(value, limit)
    value = plain(value)
    if type(value) == "number" and value >= 0 and value <= limit and math.floor(value) == value then
        return value
    end
end

local function id(value)
    local n = whole(value, MAX_ID)
    if n and n > 0 then return n end
end

local function currency(which)
    local info = read("C_CurrencyInfo", "GetCurrencyInfo", which)
    if type(info) == "table" and id(info.currencyID) == which then return info end
end

-- Weekly caps, when present, are on the underlying currency, not the unspent trait points.
local function knowledge(line, now, out)
    local spec = read("C_ProfSpecs", "GetCurrencyInfoForSkillLine", line)
    local points = type(spec) == "table" and whole(spec.numAvailable, 1000000) or nil
    local name = type(spec) == "table" and plain(spec.currencyName)
    if not points or type(name) ~= "string" or name == "" then return end
    out.points, out.week, out.reset = points, nil, nil
    local tabs = read("C_ProfSpecs", "GetSpecTabIDsForSkillLine", line)
    local traits = rawget(_G, "C_Traits")
    if type(tabs) ~= "table" or type(traits) ~= "table" then return end
    for i = 1, math.min(12, #tabs) do
        local tab = id(tabs[i])
        local root = tab and id(read("C_ProfSpecs", "GetRootPathForTab", tab))
        local spend = root and id(read("C_ProfSpecs", "GetSpendCurrencyForPath", root))
        if spend then
            local ok, _, _, which = BBB.ClientCallAll(traits.GetTraitCurrencyInfo, spend)
            local key = ok and id(which)
            local info = key and currency(key)
            if info and plain(info.canEarnPerWeek) == true then
                local limit = id(info.maxWeeklyQuantity)
                local earned = limit and whole(info.quantityEarnedThisWeek, limit)
                local left = id(read("C_DateAndTime", "GetSecondsUntilWeeklyReset"))
                if earned and left and left <= 8 * 86400 then
                    out.week, out.reset = limit - earned, now + left
                    return
                end
            end
        end
    end
end

local function concentration(line, now, out)
    local which = id(read("C_TradeSkillUI", "GetConcentrationCurrencyID", line)) or out.currency
    local info = which and currency(which)
    if not info then return end
    local maximum = id(info.maxQuantity)
    local have = maximum and whole(info.quantity, maximum)
    if not have then return end
    local cycle, rate = id(info.rechargingCycleDurationMS), id(info.rechargingAmountPerCycle)
    local ends
    if have == maximum then
        ends = math.min(out.ends or 0, now)
        if not out.ends or out.ends == 0 then out.told = true end
    elseif cycle and rate then
        local duration = math.ceil(math.ceil((maximum - have) / rate) * cycle / 1000)
        if duration <= 365 * 86400 then
            ends = now + duration
            -- Rereading the same amount cannot postpone the next recharge tick.
            if out.have == have and out.maximum == maximum and out.cycle == cycle and out.rate == rate
                and out.ends and out.ends > now then ends = out.ends end
            out.told = nil
        end
    end
    out.currency, out.have, out.maximum, out.cycle, out.rate = which, have, maximum, cycle, rate
    out.at, out.ends = now, ends
end

local FIELDS = { "line", "parent", "currency", "have", "maximum", "cycle", "rate", "at", "ends",
    "points", "week", "reset" }

local function encode(list)
    local rows, total = {}, 0
    table.sort(list, function(a, b) return a.line < b.line end)
    for _, row in ipairs(list) do
        local parts = {}
        for i, field in ipairs(FIELDS) do parts[i] = tostring(row[field] or "-") end
        local text = table.concat(parts, ",") .. "," .. (row.told and "1" or "0") .. "," .. row.name
        if total + #text + 1 > MAX_RESOURCE_BYTES or #rows == MAX_LINES then break end
        rows[#rows + 1], total = text, total + #text + 1
    end
    return #rows > 0 and table.concat(rows, ";") or nil
end

local function parse(text)
    if type(text) ~= "string" or #text > MAX_RESOURCE_BYTES then return {} end
    local result, seen = {}, {}
    for part in text:gmatch("[^;]+") do
        local values, row = {}, {}
        for value in part:gmatch("[^,]+") do values[#values + 1] = value end
        if #values ~= #FIELDS + 2 or #result == MAX_LINES then return {} end
        for i, key in ipairs(FIELDS) do
            if values[i] ~= "-" then
                row[key] = whole(tonumber(values[i]), MAX_TIME)
                if not row[key] then return {} end
            end
        end
        row.told, row.name = values[#FIELDS + 1] == "1", values[#FIELDS + 2]
        if not id(row.line) or seen[row.line] or #row.name > 96 or row.name:find("[|\r\n]")
            or (row.currency and (not id(row.currency) or not id(row.maximum) or not row.have
                or row.have > row.maximum or not row.at)) then return {} end
        result[#result + 1], seen[row.line] = row, true
    end
    if encode(result) ~= text then return {} end
    return result
end

local function observe(list, now)
    local found = {}
    for _, row in ipairs(list) do found[row.line] = true end
    local function add(info)
        if type(info) ~= "table" then return end
        local line, parent = id(info.professionID), id(info.parentProfessionID)
        local name = plain(info.professionName)
        if not line or found[line] or not id(info.skillLevel) or type(name) ~= "string" or name == ""
            or #name > 96 or name:find("[,;|\r\n]") then return end
        local row = { line = line, parent = parent, name = name }
        concentration(line, now, row)
        knowledge(line, now, row)
        if not row.currency and not row.points then return end
        found[line], list[#list + 1] = true, row
    end
    add(read("C_TradeSkillUI", "GetChildProfessionInfo"))
    local children = read("C_TradeSkillUI", "GetChildProfessionInfos")
    if type(children) == "table" then
        for i = 1, math.min(32, #children) do add(plain(children[i])) end
    end
end

function R.refresh(C, now, discover)
    local _, entry = C.crafts(C.who())
    local before = entry and entry.resources
    if not before and not discover then return false end
    local list = parse(before)
    local skills = C.skills()
    for i = #list, 1, -1 do
        local row = list[i]
        if row.parent and skills and next(skills) and not skills[row.parent] and not skills[row.line] then
            table.remove(list, i)
        else
            concentration(row.line, now, row)
            knowledge(row.line, now, row)
        end
    end
    if discover and C.ask("CraftForeignWindow") == false and C.ask("CraftOpenLine") then observe(list, now) end
    local after = encode(list)
    if before == after then return false end
    entry = entry or C.entry(now)
    if entry then entry.resources, C.stale = after, true end
    return entry ~= nil
end

local function focusName(row)
    return row.name .. BBB.JoinSeparator() .. BBB.LocaleLabel("CRAFT_RESOURCE_FOCUS", "Concentration")
end

local function estimate(row, now)
    if not row.cycle or row.cycle <= 0 or not row.rate then return row.have end
    local cycles = math.floor(math.max(0, now - row.at) * 1000 / row.cycle)
    return math.min(row.maximum, row.have + cycles * row.rate)
end

function R.rows(entry, now)
    local rows = {}
    for _, row in ipairs(parse(entry.resources)) do
        if row.currency then
            local full = row.ends ~= nil and row.ends <= now
            local have = full and row.maximum or estimate(row, now)
            local amount = ("%d / %d"):format(have, row.maximum)
            rows[#rows + 1] = { line = "c:" .. row.line, name = focusName(row),
                amount = have ~= row.have and "~" .. amount or amount,
                at = row.at, ready = full, ends = row.ends, told = row.told }
        end
        if row.points then
            local amount = BBB.FormatLabel("CRAFT_QUALITY_HAVE", "%d available", row.points)
            local reset = row.reset and row.reset > now and row.reset or nil
            if reset and row.week then
                amount = amount .. BBB.JoinSeparator() .. BBB.FormatLabel("CRAFT_RESOURCE_WEEK", "%d left this week", row.week)
            end
            rows[#rows + 1] = { line = "k:" .. row.line,
                name = row.name .. BBB.JoinSeparator() .. BBB.LocaleLabel("CRAFT_RESOURCE_KNOWLEDGE", "Knowledge"),
                amount = amount, ready = false, ends = reset, told = true, weekly = true }
        end
    end
    return rows
end

function R.told(entry, line, now)
    if not entry or not entry.resources then return end
    local list = parse(entry.resources)
    for _, row in ipairs(list) do
        if (not line or "c:" .. row.line == line) and row.ends and row.ends <= now and not row.told then
            row.told = true
            entry.resources = encode(list)
        end
    end
end
