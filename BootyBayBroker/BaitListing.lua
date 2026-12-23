-- BaitListing.lua: tells a bait listing, a few cheap units put up far under the real price so that
-- sellers undercut them, from a price that really fell. Retail and WoW Forever.

local _, BBB = ...

local PREFERENCE = "sell.bait"
local PERCENT_PREFERENCE = "sell.bait.percent"

local function callable(value) return type(value) == "function" end

local function whole(value)
    value = tonumber(value)
    if not value or value ~= value or value < 1 or value >= 2 ^ 53
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

--- The bait at the head of a price ladder: a run of the cheapest levels at least `percent` under
--- the next price (a share of that higher price), where that price's band holds BBB.BAIT_WALL_RATIO
--- times the run's units. The first run is measured from its cheapest price, so a stray unit cannot
--- hide it; a longer one from its own top. `levels.own`, the player's listings, only add depth.
--- `wallCopper` is always another seller's price. `wallUnread`: the player's own account may hold
--- it, so do not undercut on it alone.
function BBB.BaitVerdict(levels, percent, grain)
    percent, grain = whole(percent), whole(grain) or 1
    if type(levels) ~= "table" or not percent or percent >= 100 then return nil end
    local ratio = whole(BBB.BAIT_WALL_RATIO) or 10
    local band = whole(BBB.BAIT_WALL_BAND_PERCENT) or 5
    local minStep = (whole(BBB.BAIT_MIN_STEP_GRAINS) or 3) * grain
    local count, total = #levels, 0
    local prices, held, unread = {}, {}, {}
    for index = 1, count do
        local level = levels[index]
        local unit = type(level) == "table" and whole(level.unit) or nil
        local units = type(level) == "table" and whole(level.units) or nil
        local at = #prices
        if not unit or not units or (at > 0 and unit < prices[at]) then return nil end
        if at > 0 and unit == prices[at] then
            held[at], unread[at] = held[at] + units, unread[at] or level.unread == true
        else
            prices[at + 1], held[at + 1], unread[at + 1] = unit, units, level.unread == true
        end
        total = total + units
    end
    count = #prices
    local own = {}
    if type(levels.own) == "table" then
        for _, level in ipairs(levels.own) do
            local unit = type(level) == "table" and whole(level.unit) or nil
            local units = unit and whole(level.units) or nil
            if units then
                own[#own + 1] = { unit, units }
                total = total + units
            end
        end
        table.sort(own, function(a, b) return a[1] < b[1] end)
    end
    local best, run = nil, 0
    for index = 1, count - 1 do
        run = run + held[index]
        -- No level above can hold `ratio` times a run this large.
        if run * (ratio + 1) > total then break end
        local price, wallPrice = prices[index], prices[index + 1]
        local base = best and price or prices[1]
        -- The prices above the run, cheapest first: the player's own under the next other seller's,
        -- then that one.
        for candidate = 1, #own + 1 do
            local mine = candidate <= #own
            local above = mine and own[candidate][1] or wallPrice
            -- The player's own price stands for the market only where another seller's is within
            -- the band over it.
            if not mine or (above > price and above < wallPrice
                and wallPrice * 100 <= above * (100 + band)) then
                local step = above - base
                if step >= minStep and step * 100 >= percent * above then
                    local wall, at = 0, index + 1
                    while at <= count and prices[at] * 100 <= above * (100 + band) do
                        wall = wall + held[at]
                        at = at + 1
                    end
                    for each = 1, #own do
                        local unit = own[each][1]
                        if unit >= above and unit * 100 <= above * (100 + band) then
                            wall = wall + own[each][2]
                        end
                    end
                    if wall >= ratio * run then
                        best = { levels = index, units = run, lowCopper = prices[1],
                            topCopper = price, wallCopper = wallPrice, wallUnits = wall,
                            wallUnread = unread[index + 1] or nil }
                        break
                    end
                end
            end
        end
    end
    if best then
        local wall, far = best.wallCopper, 0
        for index = 1, best.levels do
            if (wall - prices[index]) * 100 >= percent * wall then far = far + held[index] end
        end
        best.farUnits = far
        -- Never "100% lower": the cheapest unit still costs something.
        best.percent = math.min(99, math.floor((wall - best.lowCopper) * 100 / wall + 0.5))
    end
    return best
end

--- Asked where BBB.BaitVerdict finds nothing: cheap units under a price that only the player holds.
--- One seller's own stock proves no market, so the run may hold at most
--- BBB.BAIT_SOLE_MAX_RUN_UNITS. Answers `ownCopper` and never a `wallCopper`, since no other
--- seller's price stands there to pass to; `nextCopper` is the first one past the run.
function BBB.BaitSoleVerdict(levels, percent, grain)
    percent, grain = whole(percent), whole(grain) or 1
    if type(levels) ~= "table" or type(levels.own) ~= "table" or not percent or percent >= 100 then
        return nil
    end
    if BBB.BaitVerdict(levels, percent, grain) ~= nil then return nil end
    local ratio = whole(BBB.BAIT_WALL_RATIO) or 10
    local band = whole(BBB.BAIT_WALL_BAND_PERCENT) or 5
    local minStep = (whole(BBB.BAIT_MIN_STEP_GRAINS) or 3) * grain
    local most = whole(BBB.BAIT_SOLE_MAX_RUN_UNITS) or 20
    local prices, held, unread = {}, {}, {}
    for index = 1, #levels do
        local level = levels[index]
        local unit = type(level) == "table" and whole(level.unit) or nil
        local units = type(level) == "table" and whole(level.units) or nil
        local at = #prices
        if not unit or not units or (at > 0 and unit < prices[at]) then return nil end
        if at > 0 and unit == prices[at] then
            held[at], unread[at] = held[at] + units, unread[at] or level.unread == true
        else
            prices[at + 1], held[at + 1], unread[at + 1] = unit, units, level.unread == true
        end
    end
    local count = #prices
    local own = {}
    for _, level in ipairs(levels.own) do
        local unit = type(level) == "table" and whole(level.unit) or nil
        local units = unit and whole(level.units) or nil
        if units then own[#own + 1] = { unit, units } end
    end
    table.sort(own, function(a, b) return a[1] < b[1] end)
    for candidate = 1, #own do
        local price = own[candidate][1]
        if candidate == 1 or price ~= own[candidate - 1][1] then
            local run, last = 0, 0
            while last < count and prices[last + 1] < price do
                last = last + 1
                run = run + held[last]
            end
            -- Another seller at the player's price or within the band over it is BBB.BaitVerdict's
            -- to judge.
            local near = last < count and prices[last + 1] * 100 <= price * (100 + band)
            local step = last > 0 and price - prices[1] or 0
            if last > 0 and run <= most and not near and step >= minStep
                and step * 100 >= percent * price then
                local depth = 0
                for each = 1, #own do
                    local unit = own[each][1]
                    if unit >= price and unit * 100 <= price * (100 + band) then
                        depth = depth + own[each][2]
                    end
                end
                if depth >= ratio * run then
                    local far = 0
                    for index = 1, last do
                        if (price - prices[index]) * 100 >= percent * price then
                            far = far + held[index]
                        end
                    end
                    return { levels = last, units = run, lowCopper = prices[1],
                        topCopper = prices[last], ownCopper = price, ownUnits = depth,
                        nextCopper = prices[last + 1], nextUnread = unread[last + 1] or nil,
                        farUnits = far, percent = math.min(99,
                            math.floor((price - prices[1]) * 100 / price + 0.5)) }
                end
            end
        end
    end
    return nil
end

function BBB:BaitOffered()
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

--- The least step in force, a percent, or nil where the rule is off.
function BBB:BaitPercent()
    if not self:BaitOffered() or not callable(self.Preference) then return nil end
    local ok, on = pcall(self.Preference, self, PREFERENCE)
    if not ok or on ~= true then return nil end
    local okPercent, percent = pcall(self.Preference, self, PERCENT_PREFERENCE)
    percent = okPercent and whole(percent) or nil
    if not percent or percent >= 100 then return nil end
    return percent
end

local function grainOf(self)
    if not callable(self.AHPostPriceGrain) then return 1 end
    local ok, grain = pcall(self.AHPostPriceGrain, self)
    return ok and whole(grain) or 1
end

function BBB:BaitOfLevels(levels)
    local percent = self:BaitPercent()
    if not percent then return nil end
    return BBB.BaitVerdict(levels, percent, grainOf(self))
end

function BBB:BaitSoleOfLevels(levels)
    local percent = self:BaitPercent()
    if not percent then return nil end
    return BBB.BaitSoleVerdict(levels, percent, grainOf(self))
end

--- One search answer's price levels, or nil unless it surely holds the cheapest listings in order.
--- A row whose owner went unread still counts and marks its level `unread`: left out, the price
--- above a bait would vanish and the bait would be followed. Rows the search could not read are not
--- counted; at worst a post then waits, while refusing to judge would follow every bait in such an
--- answer.
function BBB:BaitLevelsOfSearchResult(result)
    if not self:BaitOffered() or type(result) ~= "table" or type(result.rows) ~= "table" then
        return nil
    end
    if result.whole ~= true
        and not (result.sortPinned == true and result.sortConfirmed == true) then
        return nil
    end
    -- A capped answer may lack the depth past a run.
    if result.capped == true then return nil end
    local levels = {}
    for _, row in ipairs(result.rows) do
        if type(row) ~= "table" then break end
        local count, buyout = whole(row.count), whole(row.buyoutCopper)
        if count and buyout then
            local unit = math.floor(buyout / count)
            local last = levels[#levels]
            if last and unit < last.unit then return nil end
            if unit < 1 then break end
            if last and last.unit == unit then
                last.units = last.units + count
            else
                last = { unit = unit, units = count }
                levels[#levels + 1] = last
            end
            if row.hasAllInfo == false then last.unread = true end
            if type(row.sellers) == "table" then
                last.sellers = last.sellers or {}
                for _, name in ipairs(row.sellers) do last.sellers[name] = true end
                last.sellerCount = math.max(last.sellerCount or 0, whole(row.sellers.count) or 0)
            end
        end
    end
    if type(result.ownLevels) == "table" and #result.ownLevels > 0 then
        levels.own = result.ownLevels
    end
    return levels
end

--- How many different other sellers hold levels from the price `from` up to `to`. Two levels'
--- unnamed sellers are never summed, since they may be the same people.
function BBB.SellersFrom(levels, from, to)
    from, to = whole(from), whole(to)
    if type(levels) ~= "table" or from == nil then return 0 end
    local seen, named, most = {}, 0, 0
    for _, level in ipairs(levels) do
        local unit = type(level) == "table" and whole(level.unit) or nil
        if unit and to and unit > to then break end
        if unit and unit >= from and level.unread ~= true then
            for name in pairs(type(level.sellers) == "table" and level.sellers or {}) do
                if not seen[name] then seen[name], named = true, named + 1 end
            end
            most = math.max(most, whole(level.sellerCount) or 0)
        end
    end
    return math.max(named, most)
end

--- How many of them stand at `copper`, or within the band or one price grain over it, since sellers
--- who undercut each other by the least step stand together.
function BBB.SellersAt(levels, copper, grain)
    copper = whole(copper)
    if copper == nil then return 0 end
    local band = whole(BBB.BAIT_WALL_BAND_PERCENT) or 5
    return BBB.SellersFrom(levels, copper,
        math.max(math.floor(copper * (100 + band) / 100), copper + (whole(grain) or 0)))
end

function BBB:BaitOfSearchResult(result)
    local levels = self:BaitLevelsOfSearchResult(result)
    if not levels then return nil end
    return self:BaitOfLevels(levels)
end

function BBB:BaitSoleOfSearchResult(result)
    local levels = self:BaitLevelsOfSearchResult(result)
    if not levels then return nil end
    return self:BaitSoleOfLevels(levels)
end
