-- LedgerHoldings.lua — the Ledger's Bought view on Retail and WoW Forever: each item this
-- character bought at the auction house and still carries or banks, what the units on record
-- cost on average (LedgerProfit.lua's BBB:LedgerCostBasis), what one brings now and the gain
-- between the two. `_Mainline.toc` alone lists this file.
--
-- It moves nothing, saves nothing and decides nothing: UI/ViewHoldings.lua draws what it answers,
-- and the tooltip's "You paid" reads the cost. It reads prices through StackSaleFigures and HeldCopyValue
-- and asks none with the price lane switched off. The held counts are the
-- Dashboard's (BBB:DashboardHeldCounts): the carried bags and the last bank reading. Before the first
-- one the view says that the bank is not counted, and "You paid" goes by the client's own count.

local _, BBB = ...

if BBB.LEDGER_HOLDINGS_ENABLED == nil then BBB.LEDGER_HOLDINGS_ENABLED = true end

local H = {}

function H.callable(value) return type(value) == "function" end

function H.read(name, ...)
    local fn = BBB[name]
    if not H.callable(fn) then return nil end
    local ok, a, b, c, d, e = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c, d, e
end

-- What one unit brings at auction after the cut: the min buyout's net, else the market value's; or
-- nil and why. An item that comes in versions gets no figure, since neither its records nor its
-- counts name a version.
function H.figure(itemId, memo)
    local held = memo.figures[itemId]
    if held ~= nil then return held or nil, memo.why[itemId] end
    local figure, why = nil, nil
    if H.read("ItemVersionKind", itemId) == "versions" then
        why = "versions"
    else
        local ok, _, figures = pcall(BBB.StackSaleFigures, BBB, itemId, nil, 1)
        if ok and type(figures) == "table" then
            local copper, basis = tonumber(figures.buyoutNet), nil
            if copper == nil then copper, basis = tonumber(figures.marketNet), "market" end
            if copper ~= nil and copper > 0 then
                local age = H.read("PriceAgeText", figures.quote, basis, true, true)
                if type(age) == "string" and age ~= "" then
                    figure = { copper = copper, age = age, basis = basis or "buyout",
                        at = H.read("QuoteFigureStamp", figures.quote, basis) }
                end
            end
        end
    end
    memo.figures[itemId], memo.why[itemId] = figure or false, why
    return figure, why
end

-- Cost records do not say which copies were bought, so the costed units take the held copies' mixed
-- value. The total is kept beside the rounded mean so the share is rounded only once.
function H.heldFigure(id, held, copies, memo)
    if not copies then return H.figure(id, memo) end
    local left, total, basis, at, age = held, 0, nil, nil, nil
    for _, row in ipairs(copies) do
        local unit, kind, quote, unread, figure =
            H.read("HeldCopyValue", id, true, memo.knows, row[4], row[5])
        if unread then
            H.pending[id] = true
            return nil
        end
        if type(unit) ~= "number" then return nil end
        total, left = total + unit * row[2], left - row[2]
        if basis == nil then basis = kind elseif basis ~= kind then basis = "mixed" end
        if kind == "disenchant" then
            local stamp = H.read("QuoteFigureStamp", quote, figure)
            if at == nil or (stamp and stamp < at) then
                at, age = stamp, H.read("PriceAgeText", quote, figure, true, true)
            end
        end
    end
    if left > 0 then
        local auction, why = H.figure(id, memo)
        if not auction then return nil, why end
        total, basis = total + left * auction.copper, "mixed"
        if at == nil or (auction.at and auction.at < at) then at, age = auction.at, auction.age end
    end
    return { copper = math.floor(total / held + 0.5), total = total, basis = basis, at = at, age = age }
end

-- How `held` units stand against `item`'s record, with `away` more in the last readings of the
-- auctions and the mailbox. Answers how many units have a cost, how many on record no reading
-- accounts for (nil for none), and whether those are too many to state an average.
function H.standing(item, held, away)
    local costed, gap = held < item.units and held or item.units, item.units - held
    local explained = away + (item.boughtSince or 0)
    if gap <= explained then return costed, nil, false end
    return costed, gap - explained, (gap - explained) * 3 > item.units
end

--- Whether this character carries or banks any of `itemId`, then how many by the client's count; true
--- alone where the client will not say.
function BBB:LedgerHolds(itemId)
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and items.GetItemCount or nil
    if not H.callable(read) then return true end
    local ok, held = pcall(read, itemId, true, false, true)
    held = ok and BBB.PlainValue(held) or nil
    if type(held) ~= "number" then return true end
    return held > 0, held
end

--- What this character paid on average for one of `itemId`, in copper, where the record covers every
--- unit it carries and banks and the Bought view would say it; else nil. The record is walked for an
--- item it holds alone, and once in a few seconds for every item together, since a tooltip asks it
--- five times a second.
function BBB:LedgerPaidEach(itemId)
    if BBB.LEDGER_HOLDINGS_ENABLED == false then return nil end
    local holds, all = self:LedgerHolds(itemId)
    if not holds then return nil end
    local clock = rawget(_G, "GetTime")
    local now = H.callable(clock) and tonumber(clock()) or nil
    if H.paid == nil or now == nil or now < H.paidAt or now - H.paidAt >= 5 then
        local counts, bankRead, away, mailAt = H.read("DashboardHeldCounts")
        local basis = H.read("LedgerCostBasis", tonumber(mailAt) or 0)
        H.paid = { counts = counts or {}, away = away or {}, bankUnread = bankRead == false,
            items = type(basis) == "table" and basis.items or {} }
        H.paidAt = now or 0
    end
    local item, held = H.paid.items[itemId], tonumber(H.paid.counts[itemId]) or 0
    if H.paid.bankUnread then held = math.max(held, all or 0) end
    if item == nil or not item.auction or held <= 0 or item.units <= 0 then return nil end
    local costed, _, withheld = H.standing(item, held, tonumber(H.paid.away[itemId]) or 0)
    if costed < held or withheld then return nil end
    return math.floor(item.cost / item.units + 0.5)
end

--- The Bought view, or nil where the Ledger cannot be read; money is integer copper. `average` and
--- `invested` cover the held units with a price paid on record (`costed`); `uncosted` are the rest,
--- but for those looted or made. `unrecorded` counts units on record that no reading accounts for;
--- past a third of the record the row is `withheld` and shows no `gain`, which would be wrong. The
--- totals `invested` and `worth` cover only the `counted` rows, those with a gain. `realised` is
--- what goods bought at auction earned over `sales`, goods no longer held included.
function BBB:LedgerHoldings(list)
    if BBB.LEDGER_HOLDINGS_ENABLED == false then return nil end
    H.pending = {}
    local counts, bankRead, away, mailAt, bound = H.read("DashboardHeldCounts")
    local basis = H.read("LedgerCostBasis", tonumber(mailAt) or 0)
    if type(basis) ~= "table" or type(basis.items) ~= "table" then return nil end
    if type(away) ~= "table" then away = {} end
    local pricesOff = BBB.IN_GAME_PRICE_DELIVERY_ENABLED == false
        or not H.callable(BBB.StackSaleFigures)
    local model = { rows = {}, invested = 0, worth = 0, counted = 0, leftOut = 0,
        leftOutGain = false, realised = basis.resold or 0, sales = basis.resales or 0,
        uncosted = 0, bankRead = bankRead == true }
    local memo, oldest = { figures = {}, why = {} }, nil
    if not pricesOff and bound and next(bound) then
        memo.knows = H.read("DisenchantKnownState") == "known"
    end
    for id, item in pairs(basis.items) do
        local held = type(counts) == "table" and tonumber(counts[id]) or 0
        if item.auction and held > 0 then
            local costed, unrecorded, withheld = H.standing(item, held, tonumber(away[id]) or 0)
            local row = { itemId = id, itemName = item.itemName, held = held, costed = costed,
                uncosted = math.max(0, held - costed - item.made - item.looted), realised = item.resold }
            if costed > 0 then
                row.average = math.floor(item.cost / item.units + 0.5)
                row.invested = item.cost
                if costed < item.units then
                    row.invested = math.floor(item.cost * costed / item.units + 0.5)
                end
            end
            if unrecorded ~= nil then row.unrecorded, row.withheld = unrecorded, withheld end
            if not pricesOff then row.now, row.why = H.heldFigure(id, held, bound and bound[id], memo) end
            local now = row.now
            if now ~= nil and row.invested ~= nil and not row.withheld then
                local worth = now.copper * costed
                if now.total then
                    local remainder = now.total % held
                    worth = math.floor(now.total / held) * costed
                        + math.floor((remainder * costed + math.floor(held / 2)) / held)
                end
                row.gain = worth - row.invested
                model.invested = model.invested + row.invested
                model.worth = model.worth + worth
                model.counted = model.counted + 1
                local older = now.at ~= nil and (oldest == nil or oldest.at == nil
                    or now.at < oldest.at)
                if oldest == nil or older then oldest = now end
            elseif row.invested ~= nil then
                model.leftOut = model.leftOut + 1
                if now ~= nil then model.leftOutGain = true end
            end
            model.uncosted = model.uncosted + row.uncosted
            model.rows[#model.rows + 1] = row
        end
    end
    table.sort(model.rows, function(a, b)
        local x, y = a.invested or 0, b.invested or 0
        if x ~= y then return x > y end
        return a.itemId < b.itemId
    end)
    model.oldest = oldest and oldest.age or nil
    if list then H.follow(list, model.rows) end
    return model
end

function H.repaint()
    H.read("RefreshLedgerView")
end

-- A row can have a price but no cost, so the totals alone cannot decide this.
function H.follow(list, rows)
    local ui = BBB.UI
    if type(ui) ~= "table" then return end
    for _, row in ipairs(rows) do
        if row.now and row.now.age and H.callable(ui.ArmPriceRetraction) then
            ui.ArmPriceRetraction(list, H.repaint)
            return
        end
    end
    if H.callable(ui.StandDownPriceRetraction) then ui.StandDownPriceRetraction(list) end
end

-- A private frame: a Bought view on screen is drawn again when the bags or the bank move
-- (BBB:NotifyLedgerHoldings, which does nothing while another view shows).
H.EVENTS = { "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED", "PLAYERBANKSLOTS_CHANGED",
    "GET_ITEM_INFO_RECEIVED" }

function H.start()
    local create = rawget(_G, "CreateFrame")
    if not H.callable(create) then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" or not H.callable(frame.RegisterEvent) then return end
    for _, event in ipairs(H.EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    if H.callable(frame.SetScript) then
        pcall(frame.SetScript, frame, "OnEvent", function(_, event, itemId, success)
            if event == "GET_ITEM_INFO_RECEIVED" then
                local id = BBB.PlainValue(itemId)
                if not H.pending or not id or not H.pending[id] then return end
                H.pending[id] = nil
                if BBB.PlainValue(success) ~= true then return end
            end
            H.read("NotifyLedgerHoldings")
        end)
    end
end

H.start()
