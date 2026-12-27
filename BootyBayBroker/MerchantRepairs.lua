-- What the player's own purse paid the open merchant for repairs. The client never reports the sum,
-- and `VendorHistory.lua` has to take it out of a sale that only the change in the purse proves.
-- Guild money is not counted.
local _, BBB = ...

local function callable(value) return type(value) == "function" end

local function clock()
    local ok, now = false, nil
    if callable(_G.GetTime) then ok, now = pcall(_G.GetTime) end
    return ok and BBB.PlainValue(now) or nil
end

-- `paid`: { copper, at } per repair since the merchant opened. `cost`: the price of repairing all
-- when last read. `moved`: the last Repair All has been answered.
local R = { paid = {}, cost = 0, moved = true }

function R.price()
    if not callable(_G.GetRepairAllCost) then return 0 end
    local ok, copper = pcall(_G.GetRepairAllCost)
    copper = ok and tonumber(BBB.PlainValue(copper)) or 0
    return copper > 0 and copper < math.huge and copper or 0
end

-- Runs after the game's `RepairAllItems`. The cost keeps its old value until the server answers, so
-- a second press before that answer is the same repair.
function R.repaired(guild)
    local copper = R.price()
    if copper == 0 then copper = R.cost end
    if copper == 0 then return end
    if not R.moved then R.paid[#R.paid] = nil end
    R.paid[#R.paid + 1] = { copper = BBB.PlainValue(guild) == true and 0 or copper, at = clock() }
    R.moved = false
end

-- No call names a piece repaired with the repair cursor, but the price of repairing all falls by
-- what it cost. A Repair All still unanswered while something is left to repair was refused.
function R.look()
    local copper = R.price()
    local ok, cursor = false, nil
    if callable(_G.InRepairMode) then ok, cursor = pcall(_G.InRepairMode) end
    if ok and BBB.PlainValue(cursor) == true and copper < R.cost and (R.moved or copper > 0) then
        if not R.moved then R.paid[#R.paid] = nil end
        R.paid[#R.paid + 1] = { copper = R.cost - copper, at = clock() }
        R.moved = true
    end
    if R.moved then R.cost = copper end
end

-- Another addon may repair on this same event before this file hears it, so a repair paid in this
-- very frame belongs to this merchant.
function R.opened()
    local now, kept = clock(), {}
    for _, repair in ipairs(R.paid) do
        if now ~= nil and repair.at == now then kept[#kept + 1] = repair end
    end
    R.paid, R.cost, R.moved = kept, R.price(), #kept == 0
end

function R.durability()
    R.look()
    R.cost, R.moved = R.price(), true
end

--- In copper, for the merchant open now or the last one. The visit asks at every change of the bags
--- or the purse, because for a piece in the bags the client may name no change of durability.
function BBB:MerchantRepairSpent()
    R.look()
    local copper = 0
    for _, repair in ipairs(R.paid) do copper = copper + repair.copper end
    return copper
end

R.EVENTS = { MERCHANT_SHOW = R.opened, UPDATE_INVENTORY_DURABILITY = R.durability }

if callable(_G.RepairAllItems) and callable(_G.hooksecurefunc)
    and pcall(_G.hooksecurefunc, "RepairAllItems", function(guild) pcall(R.repaired, guild) end)
    and callable(_G.CreateFrame) then
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if ok and type(frame) == "table" and callable(frame.SetScript)
        and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event) pcall(R.EVENTS[event]) end)
        for event in pairs(R.EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    end
end
