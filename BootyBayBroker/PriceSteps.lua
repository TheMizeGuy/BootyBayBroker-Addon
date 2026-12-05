-- PriceSteps.lua — one search answer's listings as price steps, and the two picks over them:
-- a step picked to buy gives a Shopping line its max price, a step picked to post gives a bag
-- row its post price. The steps are the answer the current task's own search read, every unit
-- at a price grouped, the player's own marked and a bait run marked by BaitListing.lua's rule;
-- nothing here reads a held price, sends a message or writes a store. Retail and WoW Forever.
-- docs/addon-design.md decision 110.

local _, BBB = ...

-- A whole number from 1 under 2^53, else nil.
local function whole(value)
    value = tonumber(value)
    if not value or value ~= value or value < 1 or value >= 2 ^ 53
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

-- Whether an answer holds the cheapest listings, so a run at its head can be judged: the
-- whole listing, or a pinned sort the rows confirmed (BBB:BaitLevelsOfSearchResult's test).
local function holdsHead(result)
    return result.whole == true or (result.sortPinned == true and result.sortConfirmed == true)
end

-- Whether the buy lane holds a row: a tier the account's other characters may sell in, or one
-- the answer cannot say (AHSearch.lua's `buyHold`, `buyStop` and `ownerUnread`).
local function heldRow(row)
    return row.buyHold ~= nil or row.buyStop ~= nil or row.ownerUnread == true
end

--- The steps of one modern search answer (AHSearch.lua's result), cheapest first, at most
--- `most` of them: `{ unit, units, own, listings, held, bait, unread }`. `units` is every
--- unit listed at that price, the player's own among them (`own`, from the answer's
--- `ownLevels`); `listings` how many auctions or tiers of other sellers make it up; `held`
--- where the buy lane never buys at that price (at or past the first row it holds); `bait`
--- where other sellers' units there are a bait run by BaitListing.lua's rule, judged over the
--- whole ladder and the player's own units as depth, at the setting in force; `unread` where a
--- tier there went unread. Rows over a line's max price are steps too: they are the same
--- answer's. Also answers the verdict the bait marks came from (`topCopper` its run's top),
--- else nil. Nil for an answer with no table of rows.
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
    -- The rule over the whole ladder, as Post reads it, before any step is cut.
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

--- The figure a pick to buy is held under where the line has no max price the player typed:
--- `multiple` times `ref`, check 8c's figure (AHBuy.lua): the item's held figure, else the
--- cheapest unit another seller lists. Answers the bound, or nil where there is no `ref`.
function BBB.PriceStepBuyBound(ref, multiple)
    ref = whole(ref)
    if ref == nil then return nil end
    return ref * (whole(multiple) or 3)
end

--- The max price a step picked to buy gives a Shopping line, or nil and why not. A pick never
--- raises a max price the line holds (`line.capCopper`); where the line has none, or one the
--- player did not type (`line.capBasis` other than "manual"), it is held at or under
--- BBB.PriceStepBuyBound(ref, multiple), so it never answers a question check 8c would ask; a
--- held step is never a max price. The figure is the step's own price, never another.
function BBB.PriceStepBuyCap(step, line, ref, multiple)
    local unit = type(step) == "table" and whole(step.unit) or nil
    if unit == nil then return nil, "unreadable" end
    if step.held then return nil, "held" end
    local cap = type(line) == "table" and whole(line.capCopper) or nil
    if cap ~= nil and unit > cap then return nil, "over_max" end
    local typed = cap ~= nil and (line.capBasis == nil or line.capBasis == "manual")
    if not typed then
        local bound = BBB.PriceStepBuyBound(ref, multiple)
        if bound == nil then return nil, "nothing_to_buy" end
        if unit > bound then return nil, "far_over" end
    end
    return unit
end

--- The post price a step picked to post gives a bag row, or nil and why not: the step's own
--- price, matched and never undercut, and never a step in or under a bait run (`verdict`,
--- BaitListing.lua's, its run's top `topCopper`).
function BBB.PriceStepPostPrice(step, verdict)
    local unit = type(step) == "table" and whole(step.unit) or nil
    if unit == nil then return nil, "unreadable" end
    local top = type(verdict) == "table" and whole(verdict.topCopper) or nil
    if top ~= nil and unit <= top then return nil, "bait" end
    return unit
end

--- The steps of a kept post reading (AHPost.lua's `ladder`: other sellers' levels cheapest
--- first, the player's own under `own`), cheapest first, at most `most`, in the shape
--- BBB:PriceStepsOf answers, `bait` marked from `verdict`, the bait the reading passed.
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
