-- LedgerHoldings.lua — the Ledger's Holdings view on Retail and WoW Forever: each item this
-- character bought at the auction house and still carries or banks, what the units on record
-- cost on average (Ledger.lua's BBB:LedgerCostBasis), what one brings now and the gain
-- between the two. `_Mainline.toc` alone lists this file.
--
-- It moves nothing, saves nothing and decides nothing: the Ledger's view draws what it answers,
-- and the tooltip's "You paid" reads the cost. It reads prices through StackSaleFigures and HeldCopyValue
-- and asks none with the price lane switched off. The held counts are the
-- Dashboard's (BBB:DashboardHeldCounts): the carried bags and the last bank reading.

local _, BBB = ...

if BBB.LEDGER_HOLDINGS_ENABLED == nil then BBB.LEDGER_HOLDINGS_ENABLED = true end

local H = {}

function H.callable(value) return type(value) == "function" end

-- One of this addon's own reads, pcall'd: absent, raising or not callable answer nil.
function H.read(name, ...)
    local fn = BBB[name]
    if not H.callable(fn) then return nil end
    local ok, a, b, c, d, e = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c, d, e
end

-- What one unit brings at auction after the cut, with its source and age, or nil and why: the
-- min buyout's net where there is one, else the market value's. A WoW Forever item that comes
-- in versions is priced by none of them, since neither its rows nor its counts name one.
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

-- Cost records name no individual copies. Use the held mix for the costed share,
-- rounding the share only once even when the displayed mean needs rounding too.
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

-- How `held` units stand against `item`'s record (LedgerCostBasis), `away` more of them in the last
-- readings of the auctions and the mailbox: how many the record gives a cost; how many on record no
-- reading accounts for, nil for none; and whether those are too many for the average to be said.
function H.standing(item, held, away)
    local costed, gap = held < item.units and held or item.units, item.units - held
    local explained = away + (item.boughtSince or 0)
    if gap <= explained then return costed, nil, false end
    return costed, gap - explained, (gap - explained) * 3 > item.units
end

--- Whether the client says this character carries or banks any of `itemId`; true where it will not say.
function BBB:LedgerHolds(itemId)
    local items = rawget(_G, "C_Item")
    local read = type(items) == "table" and items.GetItemCount or nil
    if not H.callable(read) then return true end
    local ok, held = pcall(read, itemId, true, false, true)
    held = ok and BBB.PlainValue(held) or nil
    return type(held) ~= "number" or held > 0
end

--- What this character paid on average for one of `itemId`, in copper, where the record covers every
--- unit it carries and banks and the Holdings view would say it; else nil. The record is walked for an
--- item it holds alone, and once in a few seconds for every item together, since a tooltip asks it
--- five times a second.
function BBB:LedgerPaidEach(itemId)
    if BBB.LEDGER_HOLDINGS_ENABLED == false or not self:LedgerHolds(itemId) then return nil end
    local clock = rawget(_G, "GetTime")
    local now = H.callable(clock) and tonumber(clock()) or nil
    if H.paid == nil or now == nil or now < H.paidAt or now - H.paidAt >= 5 then
        local counts, _, away, mailAt = H.read("DashboardHeldCounts")
        local basis = H.read("LedgerCostBasis", tonumber(mailAt) or 0)
        H.paid = { counts = counts or {}, away = away or {},
            items = type(basis) == "table" and basis.items or {} }
        H.paidAt = now or 0
    end
    local item, held = H.paid.items[itemId], tonumber(H.paid.counts[itemId]) or 0
    if item == nil or not item.auction or held <= 0 or item.units <= 0 then return nil end
    local costed, _, withheld = H.standing(item, held, tonumber(H.paid.away[itemId]) or 0)
    if costed < held or withheld then return nil end
    return math.floor(item.cost / item.units + 0.5)
end

--- The Holdings view: `{ rows = { row }, invested, worth, counted, leftOut, leftOutGain,
--- realised, sales, unmatched, uncosted, oldest, bankRead, pricesOff }`, or nil where the Ledger
--- cannot be read. A row is `{ itemId, itemName, held, costed, uncosted, average, invested,
--- now = { copper, age, basis }, gain, units, unrecorded, withheld, realised, why }` in integer
--- copper: `costed` the held units the records give a cost (the lesser of held and on record),
--- `average` and `invested` nil where none has, `now` nil where nothing prices the item.
--- `unrecorded` counts the units on record that neither the bags and bank hold nor the last
--- readings of the player's auctions and mailbox, nor a purchase since that mailbox reading (any
--- purchase, where no mailbox was ever read): they left by a way no record names, so the average
--- is over the `units` on record, and past a third of those the row is `withheld` and shows no
--- `gain` rather than a wrong one. `invested`
--- and `worth` (`now` over the costed units) total the same rows, the `counted` ones with a
--- gain; `leftOut` counts the rows with a cost they leave out, `leftOutGain` true where one of
--- those has a price. `realised` is every row's, positions closed included, and `oldest` the
--- age of the oldest price behind `worth`. Rows by what they cost, most first: no price orders
--- them.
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
        leftOutGain = false, realised = basis.realised or 0, sales = basis.sales or 0,
        unmatched = basis.unmatched or 0, uncosted = 0, bankRead = bankRead == true,
        pricesOff = pricesOff }
    local memo, oldest = { figures = {}, why = {} }, nil
    if not pricesOff and bound and next(bound) then
        memo.knows = H.read("DisenchantKnownState") == "known"
    end
    for id, item in pairs(basis.items) do
        local held = type(counts) == "table" and tonumber(counts[id]) or 0
        if item.auction and held > 0 then
            local costed, unrecorded, withheld = H.standing(item, held, tonumber(away[id]) or 0)
            local row = { itemId = id, itemName = item.itemName, held = held, costed = costed,
                uncosted = held - costed, realised = item.realised, units = item.units }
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

-- Some rows have a current quote but no cost, so the totals alone cannot decide this.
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

-- A private frame: a Holdings view on screen is drawn again when the bags or the bank move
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
