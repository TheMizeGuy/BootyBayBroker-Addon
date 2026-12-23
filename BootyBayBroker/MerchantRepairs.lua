-- MerchantRepairs.lua — what the player's own purse paid the open merchant for repairs, read
-- off the game's own Repair All, whoever presses it. The client says nothing of the sum
-- afterwards, and a sale only the purse can prove (VendorHistory.lua's `reconcile`) needs it
-- apart. It repairs nothing, and guild money is no part of it.
local _, BBB = ...

local function callable(value) return type(value) == "function" end

local function clock()
    local ok, now = false, nil
    if callable(_G.GetTime) then ok, now = pcall(_G.GetTime) end
    return ok and BBB.PlainValue(now) or nil
end

-- `paid`: { copper, at } per repair since the merchant opened; `cost`: what repairing all would
-- cost as the durability last stood; `moved`: the durability changed since the last repair.
local R = { paid = {}, cost = 0, moved = true }

function R.price()
    if not callable(_G.GetRepairAllCost) then return 0 end
    local ok, copper = pcall(_G.GetRepairAllCost)
    copper = ok and tonumber(BBB.PlainValue(copper)) or 0
    return copper > 0 and copper < math.huge and copper or 0
end

-- The game's own Repair All, after it. The cost still reads as it stood until the server
-- answers; a second press before that answer is the same repair.
function R.repaired(guild)
    if BBB.PlainValue(guild) == true then return end
    local copper = R.price()
    if copper == 0 then copper = R.cost end
    if copper == 0 then return end
    if not R.moved then R.paid[#R.paid] = nil end
    R.paid[#R.paid + 1] = { copper = copper, at = clock() }
    R.moved = false
end

-- Another addon may repair in this same event, before this file hears it: what was paid in
-- this very frame is this merchant's.
function R.opened()
    local now, kept = clock(), {}
    for _, repair in ipairs(R.paid) do
        if now ~= nil and repair.at == now then kept[#kept + 1] = repair end
    end
    R.paid, R.cost, R.moved = kept, R.price(), #kept == 0
end

function R.durability() R.cost, R.moved = R.price(), true end

--- What the player's own purse paid for repairs at the merchant open now, or the last one, in
--- copper: 0 for nothing.
function BBB:MerchantRepairSpent()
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
