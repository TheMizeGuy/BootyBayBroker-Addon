-- BaitListing.lua — a bait listing: a few cheap units far under the first price that has
-- real quantity behind it. The game's Sell tab fills in the cheapest price and a post
-- undercuts it, so whoever follows the bait sells far under the market to the one who
-- listed it. Here is the one rule that tells a bait from a price that really fell, and
-- its reading of a search answer; the Sell tab (AHSellBait.lua), Post next (AHPost.lua)
-- and the undercut verdict (AHCancel.lua) all price by it. Retail and WoW Forever.
-- docs/addon-design.md decision 65.

local _, BBB = ...

local PREFERENCE = "sell.bait"
local PERCENT_PREFERENCE = "sell.bait.percent"

local function callable(value) return type(value) == "function" end

-- A whole number above zero, else nil.
local function whole(value)
    value = tonumber(value)
    if not value or value ~= value or value < 1 or value >= 2 ^ 53
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

--- THE RULE, a pure function of a ladder's head. `levels` is the listings other sellers
--- hold, cheapest first, as `{ unit = copper per unit, units = how many }`; `percent` the
--- step, `grain` the house's price grain. The bait is a run of the cheapest levels with a
--- price above it that stands at least `percent` (and BBB.BAIT_MIN_STEP_GRAINS of the
--- grain) over the run, where the levels within BBB.BAIT_WALL_BAND_PERCENT over that price
--- hold at least BBB.BAIT_WALL_RATIO times the run's units. The shortest such run is
--- measured from its CHEAPEST price, so a stray unit between a bait and the price above
--- cannot hide it; a longer one must step that far from its own top, so the levels of the
--- price above are never taken for more bait while a thin layer under a deeper price is
--- passed with the first. The ratio keeps a layer worth following from being passed.
---
--- `levels.own`, where given, is the player's own listings in the same shape. They only
--- ever add depth: their units count toward what stands above a run, and a price of the
--- player's own just under the next other seller's (that one within the band over it) is
--- tried as the price above before it, so a seller whose own stock is most of the
--- market's depth is not sent after a bait under it. They are never bait, and never turn
--- off a verdict the other sellers' levels reach alone. With no other seller above the run
--- there is no price to pass to, and the answer is nil: BBB.BaitSoleVerdict judges that ladder.
---
--- Answers nil, or the run: `levels` and `units` in it, `farUnits`, those of them listed
--- at least `percent` under `wallCopper`, its `lowCopper` and `topCopper`, `wallCopper`,
--- the first price above it ANOTHER seller holds, the `wallUnits` that stand above it,
--- `percent`, how far under that price its cheapest unit is, and `wallUnread` where the
--- level at that price is marked `unread` (its owner may be the player's own account: a
--- caller that undercuts it must not act on it alone).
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
            -- One price is one level, however a caller split it.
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
        -- The prices above the run, cheapest first: the player's own that stand under the
        -- next other seller's, then that one.
        for candidate = 1, #own + 1 do
            local mine = candidate <= #own
            local above = mine and own[candidate][1] or wallPrice
            -- The player's own price stands for the market only where another seller's
            -- stands within the band over it: that one is the price named.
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

--- THE SECOND RULE, asked only where the first answers nil: past a run of cheap units nobody
--- but the player is selling near their price. `levels` and `levels.own` as
--- BBB.BaitVerdict's. The run is every level other sellers hold under one of the player's
--- own prices, tried cheapest first; it is a bait where that price stands at least
--- `percent` (and the least step) over the run's cheapest unit, the run holds no more than
--- BBB.BAIT_SOLE_MAX_RUN_UNITS, the player's own units within the band over it hold the
--- ratio times the run's, and no other seller stands within that band at or over it: that
--- ladder is the first rule's.
---
--- Answers nil, or the run as BBB.BaitVerdict's (`levels`, `units`, `lowCopper`,
--- `topCopper`, `farUnits` and `percent`, measured against the player's price) with
--- `ownCopper`, that price, `ownUnits`, the player's units that stand there, and
--- `nextCopper`, the first price another seller holds past the run (nil where nobody
--- does), `nextUnread` where that level is marked `unread`. Never a `wallCopper`: no
--- other seller's price stands there to pass to.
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
            -- Another seller at the player's price or within the band over it is the
            -- first rule's to judge, with the player's units as depth.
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

--- Whether this client has the rule: Retail and WoW Forever, where the file loads.
function BBB:BaitOffered()
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

--- The step in force, a percent, or nil where the rule is off: another client, the
--- player's switch, or a setting that cannot be read.
function BBB:BaitPercent()
    if not self:BaitOffered() or not callable(self.Preference) then return nil end
    local ok, on = pcall(self.Preference, self, PREFERENCE)
    if not ok or on ~= true then return nil end
    local okPercent, percent = pcall(self.Preference, self, PERCENT_PREFERENCE)
    percent = okPercent and whole(percent) or nil
    if not percent or percent >= 100 then return nil end
    return percent
end

-- The house's price grain, one copper where nothing says otherwise.
local function grainOf(self)
    if not callable(self.AHPostPriceGrain) then return 1 end
    local ok, grain = pcall(self.AHPostPriceGrain, self)
    return ok and whole(grain) or 1
end

--- The rule over levels a caller read itself (the Sell tab's own list), at the step and
--- the grain in force. Nil where the rule is off.
function BBB:BaitOfLevels(levels)
    local percent = self:BaitPercent()
    if not percent then return nil end
    return BBB.BaitVerdict(levels, percent, grainOf(self))
end

--- The second rule over levels a caller read itself, at the step and the grain in force.
function BBB:BaitSoleOfLevels(levels)
    local percent = self:BaitPercent()
    if not percent then return nil end
    return BBB.BaitSoleVerdict(levels, percent, grainOf(self))
end

--- One search answer's price levels (AHSearch.lua's result: rows own-excluded, bid-only
--- excluded, cheapest first), for the rule to judge now or later, with the player's own
--- listings as `own` (the answer's `ownLevels`). Only an answer that holds the cheapest
--- listings has any: the whole listing or a pinned and confirmed sort. A row whose owner
--- went unread (a tier that holds an alt's units) still stands at its price for every
--- buyer, so its units count and its level is marked `unread`: left out, the price above
--- a bait would vanish and the bait would be followed. A row the search set aside (one it
--- could not read, a piece of gear whose version it could not tell) is not in the answer
--- and is not counted: a listing behind one is at worst passed, and a post then waits,
--- where refusing to judge would follow every bait in such an answer. Each level also keeps
--- who sells at it (`sellers`, by name, and `sellerCount`; BBB.SellersAt). Nil where the
--- client has no rule or the answer cannot be judged.
function BBB:BaitLevelsOfSearchResult(result)
    if not self:BaitOffered() or type(result) ~= "table" or type(result.rows) ~= "table" then
        return nil
    end
    if result.whole ~= true
        and not (result.sortPinned == true and result.sortConfirmed == true) then
        return nil
    end
    -- A capped answer's rows stop at its cap, so the depth past a run may be missing.
    if result.capped == true then return nil end
    local levels = {}
    for _, row in ipairs(result.rows) do
        if type(row) ~= "table" then break end
        local count, buyout = whole(row.count), whole(row.buyoutCopper)
        if count and buyout then
            local unit = math.floor(buyout / count)
            local last = levels[#levels]
            -- Rows out of order are no ladder: judged short, a run and its wall could be any.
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

--- How many different other sellers a reading's levels (BBB:BaitLevelsOfSearchResult's) hold
--- from the price `from` up, to `to` where given. Counted by name across the levels, so one
--- seller's two listings are one seller; a level the game counts more sellers at than it names
--- counts those, and two levels are never summed, since the unnamed ones may be the same
--- people. A level whose owner went unread names nobody.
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

--- How many of them stand at `copper`: at that price, or over it by no more than
--- BBB.BAIT_WALL_BAND_PERCENT or one step of the house's `grain`, since sellers who undercut each
--- other by the least the house takes stand together.
function BBB.SellersAt(levels, copper, grain)
    copper = whole(copper)
    if copper == nil then return 0 end
    local band = whole(BBB.BAIT_WALL_BAND_PERCENT) or 5
    return BBB.SellersFrom(levels, copper,
        math.max(math.floor(copper * (100 + band) / 100), copper + (whole(grain) or 0)))
end

--- The rule over one search answer, at the step in force.
function BBB:BaitOfSearchResult(result)
    local levels = self:BaitLevelsOfSearchResult(result)
    if not levels then return nil end
    return self:BaitOfLevels(levels)
end

--- The second rule over one search answer, at the step in force.
function BBB:BaitSoleOfSearchResult(result)
    local levels = self:BaitLevelsOfSearchResult(result)
    if not levels then return nil end
    return self:BaitSoleOfLevels(levels)
end
