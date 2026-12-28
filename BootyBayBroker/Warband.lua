-- The Warband belongs to a region of the account. None of it goes in a character record.
local _, BBB = ...
local W = {}
BBB.Warband = W
local plain = BBB.PlainValue
local HOUR, KEEP_HOURS = 3600, 31 * 24
local REGIONS = { US = true, EU = true, KR = true, TW = true, CN = true }

local function integer(value, low, high)
    value = plain(value)
    if type(value) == "number" and value >= low and value <= high and value == math.floor(value) then
        return value
    end
    return nil
end

local function realmClock()
    return integer(BBB.ClientCall(_G.GetServerTime), 1, 4294967295)
end

local function regionKey()
    if BBB:GetGameVersion() ~= "retail" then return nil end
    local region = plain(BBB:GetUploadRegionKey())
    return REGIONS[region] and region or nil
end

local function ask(api, name, ...)
    if type(api) ~= "table" then return nil end
    return plain(BBB.ClientCall(api[name], ...))
end

-- An account in use by another login can show a bank the player cannot use.
local function openBank()
    local api, enum = _G.C_Bank, _G.Enum
    local types = type(enum) == "table" and enum.BankType
    local account = type(types) == "table" and integer(types.Account, 0, 64)
    if not account or ask(api, "CanUseBank", account) ~= true
        or ask(api, "CanViewBank", account) ~= true then return nil end
    return account
end

local function readBalance(now, region)
    local global = BBB.db and BBB.db.global
    local section = type(global) == "table" and rawget(global, "dashboard")
    local map = type(section) == "table" and rawget(section, "warband")
    local packed = type(map) == "table" and rawget(map, region)
    if type(packed) ~= "string" or #packed > 24000 then return nil end
    local out = { hours = {}, days = {}, dated = {} }
    for cell in packed:gmatch("[^;]+") do
        local stamp, amount = cell:match("^(%d+):(%d+)$")
        local at = integer(tonumber(stamp), 1, now)
        local copper = integer(tonumber(amount), 0, 2 ^ 53 - 1)
        if at and copper and at > (out.at or 0) then
            out.at, out.copper = at, copper
            local hour = math.floor(at / HOUR)
            out.hours[hour], out.dated[hour] = copper, cell
            out.days[BBB.LocalDayIndex(at)] = copper
        end
    end
    if out.at then return out end
    return nil
end

function BBB:WarbandGold()
    local now, region = realmClock(), regionKey()
    if now and region then return readBalance(now, region) end
    return nil
end

-- One closing balance per hour, packed into a single string for the account file's constant limit.
local function capture()
    local now, region, account = realmClock(), regionKey(), openBank()
    if not now or not region or not account then return end
    local copper = integer(ask(_G.C_Bank, "FetchDepositedMoney", account), 0, 2 ^ 53 - 1)
    if not copper then return end
    local was = readBalance(now, region)
    local section = BBB:GlobalTable("dashboard")
    if not section then return end
    local cells, hour = {}, math.floor(now / HOUR)
    if was then
        local start = hour - KEEP_HOURS + 1
        local order, seed = {}, nil
        for index in pairs(was.hours) do
            if index < start then
                seed = math.max(index, seed or index)
            elseif index < hour then
                order[#order + 1] = index
            end
        end
        -- A quiet bank's last close before the range is the balance it opened with.
        if seed then cells[1] = was.dated[seed] end
        table.sort(order)
        for _, index in ipairs(order) do cells[#cells + 1] = was.dated[index] end
    end
    cells[#cells + 1] = ("%.0f:%.0f"):format(now, copper)
    if type(section.warband) ~= "table" then section.warband = {} end
    section.warband[region] = table.concat(cells, ";")
    if BBB.NotifyDashboardSeries then BBB:NotifyDashboardSeries() end
end

-- Keep character counts and individual charts unchanged. The first sight of the bank is no gain.
function W.includeGold(gold, range)
    local bank = BBB:WarbandGold()
    if not bank then return end
    gold.warband = { at = bank.at, copper = bank.copper }
    gold.now = (gold.now or 0) + bank.copper
    local cells = range.scale == "day" and bank.days or bank.hours
    local bucket, current, first, since
    for index, amount in pairs(cells) do
        if index < range.first and (bucket == nil or index > bucket) then
            bucket, current = index, amount
        end
    end
    for i, value in ipairs(gold.series.values) do
        local index = range.first + i - 1
        current = cells[index] or current
        if current and value ~= BBB.GOLD_SERIES_GAP then
            first, since = first or current, since or index
            gold.series.values[i] = value + current
        end
    end
    if gold.unmoved and first and first ~= bank.copper then
        gold.unmoved, gold.startBucket, gold.moved = nil, since, {}
        gold.start, gold.change = gold.now - bank.copper, 0
        if gold.start + first >= 10000 then gold.pct = 0 end
    end
    if first and gold.change and gold.start then
        gold.bankChange = bank.copper - first
        gold.change, gold.start = gold.change + gold.bankChange, gold.start + first
        if gold.pct then gold.pct = gold.change / gold.start * 100 end
    end
end

-- Stackable listings share a regional book. A total of several singles proves nothing.
function W.commodity(id, pending)
    if BBB.RetailRequiresVariant(id) ~= false then return false end
    local max = ask(_G.C_Item, "GetItemMaxStackSizeByID", id)
    if max == nil and pending then pending[id] = true end
    return integer(max, 2, 2147483647) ~= nil
end

-- Use the valuation's item-load allowance even for goods it cannot count yet.
function W.requestStacks(pending, asks)
    for id in pairs(pending) do
        if asks.count >= 100 then return end
        if not asks[id] and ask(_G.C_Item, "IsItemDataCachedByID", id) == false then
            asks[id], asks.count = true, asks.count + 1
            ask(_G.C_Item, "RequestLoadItemDataByID", id)
        end
    end
end

-- A character at another house can contribute just the commodities that may be listed.
function W.regionalPart(reading, carried, pending)
    local rows = {}
    for _, row in ipairs(reading.rows or {}) do
        if not (carried and row[3] == true) and not row.retailKey and W.commodity(row[1], pending) then
            rows[#rows + 1] = row
        end
    end
    if #rows > 0 then
        return { at = reading.at, partial = reading.partial, app = reading.app, rows = rows }
    end
    return nil
end

-- The addon keeps only the public version key, never a crafter or a pet name.
function W.version(id, link, house)
    local key, item = BBB.RetailVariantKey(plain(link), house)
    if item == id then return key end
    return nil
end

function W.checkedKey(id, key)
    if key and BBB.RetailVariantItemId(key) == id then return key end
    return nil
end

local function listen()
    local frame = plain(BBB.ClientCall(_G.CreateFrame, "Frame"))
    if type(frame) ~= "table" or type(frame.RegisterEvent) ~= "function" then return end
    local opened = false
    for _, event in ipairs({ "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "ACCOUNT_MONEY", "PLAYER_MONEY" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    pcall(frame.SetScript, frame, "OnEvent", function(_, event)
        if event == "BANKFRAME_CLOSED" then opened = false end
        if event == "BANKFRAME_OPENED" then opened = true end
        if opened then pcall(capture) end
    end)
end
listen()

-- The rule names an item, so a piece that needs a version or a pet cannot be picked by it.
function W.ruleItem(id)
    local items = _G.C_Item
    if type(items) ~= "table" or id == 82800 then return false end
    local ok, found, _, _, _, _, class = BBB.ClientCallAll(items.GetItemInfoInstant, id)
    class = integer(class, 0, 255)
    return ok and plain(found) == id and class ~= nil and class ~= 2 and class ~= 4 and class ~= 19
end

local function accepts(account, bag, slot)
    local make = _G.ItemLocation
    local where = ask(make, "CreateFromBagAndSlot", make, bag, slot)
    return type(where) == "table" and ask(_G.C_Bank, "IsItemAllowedInBankType", account, where) == true
end

local function accountTabs(account)
    local tabs = ask(_G.C_Bank, "FetchPurchasedBankTabIDs", account)
    if type(tabs) ~= "table" or #tabs == 0 or #tabs > 9 then return nil end
    local enum = plain(_G.Enum)
    local index = type(enum) == "table" and plain(enum.BagIndex)
    if type(index) ~= "table" then return nil end
    local out, seen, allowed = {}, {}, {}
    for n = 1, 9 do
        local tab = integer(index["AccountBankTab_" .. n], 6, BBB.Containers.MAX_CONTAINER_INDEX)
        if tab then allowed[tab] = true end
    end
    for _, id in ipairs(BBB.Containers.bankContainersToScan()) do allowed[id] = nil end
    for _, id in ipairs(BBB.Containers.carriedBags()) do allowed[id] = nil end
    for n, raw in pairs(tabs) do
        local id = plain(raw)
        if not integer(n, 1, #tabs) or not allowed[id] or seen[id] then return nil end
        seen[id], out[#out + 1] = true, id
    end
    if #out ~= #tabs then return nil end
    return out
end

-- A partial source could make a withdrawal too large. Keep locked goods in the count alone.
local function stock(api, bags, rules, account)
    local out = { byId = {}, byKey = {}, free = {}, room = {} }
    local slots = 0
    for _, bag in ipairs(bags) do
        local count = integer(ask(api, "GetContainerNumSlots", bag), 0, 4000)
        if not count or (not account and count == 0) then return nil end
        slots = slots + count
        if slots > 4096 then return nil end
        for slot = 1, count do
            local ok, info = BBB.ClientCallAll(api.GetContainerItemInfo, bag, slot)
            if not ok then return nil end
            if type(info) == "nil" then
                out.free[bag] = (out.free[bag] or 0) + 1
            else
                info = plain(info)
                if type(info) ~= "table" then return nil end
                local id = integer(info.itemID, 1, 2147483647)
                local n = integer(info.stackCount, 1, 10000)
                if not id or not n then return nil end
                if rules[id] then
                    local base = out.byId[id] or { total = 0, keys = {} }
                    out.byId[id], base.total = base, base.total + n
                    local key = "i:" .. id
                    local linkId, variant, exact = BBB.Containers.ParseItemLink(plain(info.hyperlink))
                    if plain(info.isLocked) ~= false or BBB.Containers.playerHeld(bag, slot) then
                        base.heldStacks = (base.heldStacks or 0) + 1
                    elseif exact and linkId == id and not variant and plain(info.isBound) == false
                        and W.ruleItem(id) and (not account or accepts(account, bag, slot)) then
                        local held = out.byKey[key] or { total = 0, largest = 0 }
                        out.byKey[key], base.keys[1] = held, key
                        held.total, held.largest = held.total + n, math.max(held.largest, n)
                        local max = integer(ask(_G.C_Item, "GetItemMaxStackSizeByID", id), 1, 10000)
                        if max and max > n then out.room[id] = (out.room[id] or 0) + max - n end
                    end
                end
            end
        end
    end
    if slots > 0 then return out end
    return nil
end

function BBB:WarbandStock(rules)
    local account = openBank()
    if not account then return nil end
    local tabs = accountTabs(account)
    local api = _G.C_Container
    if not tabs or type(api) ~= "table" then return nil end
    local bank = stock(api, tabs, rules)
    local bags = bank and stock(api, BBB.Containers.carriedBags(), rules, account)
    if not bags then return nil end
    return bank, bags
end

-- Reserve empty slots in rule order. A fresh read follows every drag.
function W.fit(route, id, stockTo)
    local ceiling = integer(ask(_G.C_Item, "GetItemMaxStackSizeByID", id), 1, 10000)
    if not ceiling then return false end
    local room = stockTo.room[id] or 0
    for bag, empty in pairs(stockTo.free) do
        if room >= route.qty then break end
        local acceptsItem = route.to == "warband_bank" or ask(BBB, "MoveBagTakes", bag, id) == true
        if empty > 0 and acceptsItem then
            local slots = math.min(empty, math.ceil((route.qty - room) / ceiling))
            stockTo.free[bag], room = empty - slots, room + slots * ceiling
        end
    end
    route.qty = math.min(room, route.qty)
    return route.qty > 0
end
