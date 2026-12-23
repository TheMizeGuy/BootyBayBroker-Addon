-- One search answer's listings as price steps, and the rules for picking a step as a Shopping
-- line's max price or a bag row's post price. Reads no held price, sends nothing and stores
-- nothing.

local _, BBB = ...

local function whole(value)
    value = tonumber(value)
    if not value or value ~= value or value < 1 or value >= 2 ^ 53
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

-- Whether the answer holds the cheapest listings: the whole listing, or a pinned sort the rows
-- confirmed. Without them the head of the ladder cannot be judged for bait.
local function holdsHead(result)
    return result.whole == true or (result.sortPinned == true and result.sortConfirmed == true)
end

-- Whether the buy lane refuses this row: the account's other characters may be its seller, or the
-- answer cannot say who is.
local function heldRow(row)
    return row.buyHold ~= nil or row.buyStop ~= nil or row.ownerUnread == true
end

--- The steps of a modern search answer, cheapest first, at most `most` of them: `{ unit, units,
--- own, listings, held, bait, unread }`. `units` includes the player's own (`own`); `listings`
--- counts other sellers' only; `held` marks a price the buy lane never buys at. Rows over the
--- line's max price are steps too. The second answer is the bait verdict behind the `bait` marks.
function BBB:PriceStepsOf(result, most)
    if type(result) ~= "table" or type(result.rows) ~= "table" then return nil end
    local byUnit, prices, heldFrom = {}, {}, nil
    local function stepAt(unit)
        local step = byUnit[unit]
        if step == nil then
            step = { unit = unit, units = 0, own = 0, listings = 0, others = 0 }
            byUnit[unit] = step
            prices[#prices + 1] = unit
        end
        return step
    end
    for _, list in ipairs({ result.rows, result.overCap }) do
        for _, row in ipairs(type(list) == "table" and list or {}) do
            local count = type(row) == "table" and whole(row.count) or nil
            local buyout = count and whole(row.buyoutCopper) or nil
            if buyout and row.own ~= true and row.bidOnly ~= true then
                local unit = math.floor(buyout / count)
                if unit >= 1 then
                    local step = stepAt(unit)
                    step.others = step.others + count
                    step.listings = step.listings
                        + (tonumber(row.perAuctionCopper) ~= nil and count or 1)
                    if row.hasAllInfo == false or row.ownerUnread == true then step.unread = true end
                    if heldRow(row) and (heldFrom == nil or unit < heldFrom) then heldFrom = unit end
                end
            end
        end
    end
    local own = type(result.ownLevels) == "table" and result.ownLevels or nil
    for _, level in ipairs(own or {}) do
        local unit = type(level) == "table" and whole(level.unit) or nil
        local units = unit and whole(level.units) or nil
        if units then
            local step = stepAt(unit)
            step.own = step.own + units
        end
    end
    table.sort(prices)
    local steps = {}
    for index, unit in ipairs(prices) do
        local step = byUnit[unit]
        step.units = step.others + step.own
        step.held = (heldFrom ~= nil and unit >= heldFrom) or nil
        steps[index] = step
    end
    -- Judged over the whole ladder, before `most` cuts any step off.
    local verdict = nil
    if holdsHead(result) then
        local levels = {}
        for _, step in ipairs(steps) do
            if step.others > 0 then
                levels[#levels + 1] = { unit = step.unit, units = step.others,
                    unread = step.unread == true or nil }
            end
        end
        if own ~= nil and #own > 0 then levels.own = own end
        local ok, found = pcall(self.BaitOfLevels, self, levels)
        verdict = ok and type(found) == "table" and found or nil
        if verdict == nil and levels.own ~= nil then
            ok, found = pcall(self.BaitSoleOfLevels, self, levels)
            verdict = ok and type(found) == "table" and found or nil
        end
    end
    local top = verdict and whole(verdict.topCopper) or nil
    local out = {}
    local bound = whole(most) or #steps
    for index = 1, math.min(#steps, bound) do
        local step = steps[index]
        step.bait = (top ~= nil and step.others > 0 and step.unit <= top) or nil
        step.others = nil
        out[index] = step
    end
    return out, verdict
end

--- The most a pick may set where the player typed no max price: `multiple` (3 by default) times
--- `ref`, the item's held figure or else the cheapest unit another seller lists. It must match the
--- far-over-price check in AHBuy.lua.
function BBB.PriceStepBuyBound(ref, multiple)
    ref = whole(ref)
    if ref == nil then return nil end
    return ref * (whole(multiple) or 3)
end

--- The max price a step picked to buy gives a Shopping line, or nil and why not. A pick never
--- raises a max price the line holds (`line.capCopper`); where the line has none, or one the
--- player did not type (BBB:ShoppingCapIsTyped), it is held at or under
--- BBB.PriceStepBuyBound(ref, multiple), so it never answers a question check 8c would ask; a
--- held step is never a max price. The figure is the step's own price, never another.
function BBB.PriceStepBuyCap(step, line, ref, multiple)
    local unit = type(step) == "table" and whole(step.unit) or nil
    if unit == nil then return nil, "unreadable" end
    if step.held then return nil, "held" end
    local cap = type(line) == "table" and whole(line.capCopper) or nil
    if cap ~= nil and unit > cap then return nil, "over_max" end
    if cap == nil or not BBB:ShoppingCapIsTyped(line) then
        local bound = BBB.PriceStepBuyBound(ref, multiple)
        if bound == nil then return nil, "nothing_to_buy" end
        if unit > bound then return nil, "far_over" end
    end
    return unit
end

--- The post price a picked step gives, or nil and why not: the step's own price, never undercut,
--- and never a step in or under a bait run.
function BBB.PriceStepPostPrice(step, verdict)
    local unit = type(step) == "table" and whole(step.unit) or nil
    if unit == nil then return nil, "unreadable" end
    local top = type(verdict) == "table" and whole(verdict.topCopper) or nil
    if top ~= nil and unit <= top then return nil, "bait" end
    return unit
end

--- The same steps from a post reading AHPost.lua kept: other sellers' levels cheapest first, the
--- player's own under `levels.own`. `verdict` is the bait that reading passed.
function BBB.PriceStepsOfLevels(levels, verdict, most)
    if type(levels) ~= "table" then return nil end
    local byUnit, prices = {}, {}
    local function stepAt(unit)
        local step = byUnit[unit]
        if step == nil then
            step = { unit = unit, units = 0, own = 0, listings = 0, others = 0 }
            byUnit[unit] = step
            prices[#prices + 1] = unit
        end
        return step
    end
    for _, level in ipairs(levels) do
        local unit = type(level) == "table" and whole(level.unit) or nil
        local units = unit and whole(level.units) or nil
        if units then
            local step = stepAt(unit)
            step.others = step.others + units
            if level.unread == true then step.unread = true end
        end
    end
    for _, level in ipairs(type(levels.own) == "table" and levels.own or {}) do
        local unit = type(level) == "table" and whole(level.unit) or nil
        local units = unit and whole(level.units) or nil
        if units then
            local step = stepAt(unit)
            step.own = step.own + units
        end
    end
    table.sort(prices)
    local top = type(verdict) == "table" and whole(verdict.topCopper) or nil
    local out, bound = {}, whole(most) or #prices
    for index = 1, math.min(#prices, bound) do
        local step = byUnit[prices[index]]
        step.units = step.others + step.own
        step.bait = (top ~= nil and step.others > 0 and step.unit <= top) or nil
        step.others = nil
        out[index] = step
    end
    return out
end
