-- Bags.lua — what the player is CARRYING, priced, at the foot of the bag window, and the
-- valuation walk the in-game menus share (BBB:ValueItemCounts).
--
-- The second sanctioned in-game price surface beside the tooltip, under the same gates:
-- BBB.IN_GAME_PRICE_DELIVERY_ENABLED is a kill switch, and every figure is read through
-- Bridge's public accessors, so a relic AppData.lua can never price a bag and the source
-- an item's buyout comes from is the tooltip's.
--
-- Unlike a tooltip, this line STAYS on screen, and a window ends by the clock, which fires
-- no event. So a draw ARMS ITS OWN RETRACTION at the earliest open deadline
-- (BBB:PriceSurfaceExpiresAt), or sooner where the oldest-price clause next reads
-- differently; the callback recomputes rather than blanks. No idle ticker: the line is
-- recomputed on a bag window's show or hide, BAG_UPDATE_DELAYED, /bbb bags, a change of
-- the player's own sweep, and that one instant. Slots are read through Containers.lua,
-- never Inventory.lua (an upload collector).
--
-- Where BagHighlight.lua loaded (Retail and WoW Forever) the line's figure is SPLIT: each
-- carried stack counts at its auction figure, or at what a vendor pays, or at its
-- disenchant value, or nowhere (`tallySplit`); the row inside the window shows the parts
-- on hover and carries the tickbox for the marks BagHighlight.lua paints.
-- BBB:ValueItemCounts keeps one total, and there counts every copy as the line does
-- (`held.outlet`); every other client keeps the one total.

local _, BBB = ...

-- ── Bound and never-listable items ──────────────────────────────────────────
-- Bind types that bind every copy on arrival: OnAcquire, Quest, ToWoWAccount, ToBnetAccount. Not
-- the Questitem class, which the houses do list. Every unknown counts as listable, because hiding
-- an unpriced item is the harmful direction here.
local NEVER_LISTED_BINDS = { [1] = true, [4] = true, [7] = true, [8] = true }

-- `C_Item` first: WoW Forever ships no deprecation shims.
local function bindNeverListed(itemId)
    local ns = _G.C_Item
    local getItemInfo = (type(ns) == "table" and ns.GetItemInfo) or _G.GetItemInfo
    if type(getItemInfo) ~= "function" then return false end
    -- name, link, quality, level, minLevel, type, subType, stackCount, equipLoc,
    -- texture, sellPrice, classID, subclassID, bindType
    local ok, name, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(getItemInfo, itemId)
    if not ok or type(name) ~= "string" or type(bindType) ~= "number" then return false end
    return NEVER_LISTED_BINDS[bindType] == true
end

-- ── Conjured: the item's own tooltip line ───────────────────────────────────

-- Item id -> true or false. An unreadable tooltip is not stored, so it is asked again.
local conjuredMemo = {}
local conjuredMemoSize = 0
local MAX_CONJURED_MEMO = 4096
-- Bounds a hooked `NumLines` that claims more; no real item tooltip is this long.
local MAX_TOOLTIP_LINES = 64
-- GameTooltipTemplate names its line strings after the frame, so the frame needs a name. nil until
-- needed, false once building it failed.
local SCAN_TOOLTIP_NAME = "BootyBayBrokerBagScanTooltip"
local scanTooltip = nil

-- A string that may be read, or nil: comparing a secret raises.
local function readableText(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" then return nil end
    return value
end

-- Whether `marker` is among the lines: true, false, or nil when line 1 (the item's name) is
-- missing, which means the tooltip was never filled.
local function linesCarry(count, marker, textAt, source)
    count = tonumber(count)
    if not count or count ~= count or count < 1 then return nil end
    if count > MAX_TOOLTIP_LINES then count = MAX_TOOLTIP_LINES end
    local first = readableText(textAt(source, 1))
    if not first or first == "" then return nil end
    for i = 1, math.floor(count) do
        if readableText(textAt(source, i)) == marker then return true end
    end
    return false
end

local function dataLineText(lines, i)
    local line = rawget(lines, i)
    if type(line) ~= "table" then return nil end
    return rawget(line, "leftText")
end

local function scanLineText(_, i)
    local fontString = rawget(_G, SCAN_TOOLTIP_NAME .. "TextLeft" .. i)
    if type(fontString) ~= "table" or type(fontString.GetText) ~= "function" then return nil end
    local ok, text = pcall(fontString.GetText, fontString)
    if not ok then return nil end
    return text
end

-- Built only where the client's own GameTooltip can fill from a bag slot.
local function privateTooltip()
    if scanTooltip ~= nil then return scanTooltip or nil end
    scanTooltip = false
    local shared = rawget(_G, "GameTooltip")
    if type(shared) ~= "table" or type(shared.SetBagItem) ~= "function" then return nil end
    local create = rawget(_G, "CreateFrame")
    if type(create) ~= "function" then return nil end
    local ok, tip = pcall(create, "GameTooltip", SCAN_TOOLTIP_NAME, nil, "GameTooltipTemplate")
    if not ok or type(tip) ~= "table" then return nil end
    scanTooltip = tip
    return tip
end

-- No getter says whether an item is conjured, so its tooltip line is read. True, false, or nil for
-- unreadable.
local function readConjured(bag, slot)
    local marker = readableText(rawget(_G, "ITEM_CONJURED"))
    if not marker or marker == "" then return nil end
    local ns = rawget(_G, "C_TooltipInfo")
    local getBagItem = type(ns) == "table" and ns.GetBagItem or nil
    if type(getBagItem) == "function" then
        local ok, data = pcall(getBagItem, bag, slot)
        if not ok or type(data) ~= "table" then return nil end
        local lines = rawget(data, "lines")
        if type(lines) ~= "table" then return nil end
        return linesCarry(#lines, marker, dataLineText, lines)
    end
    local tip = privateTooltip()
    if not tip then return nil end
    if type(tip.SetOwner) ~= "function" or type(tip.SetBagItem) ~= "function"
        or type(tip.NumLines) ~= "function" then
        return nil
    end
    local anchor = rawget(_G, "WorldFrame") or rawget(_G, "UIParent")
    if not pcall(tip.SetOwner, tip, anchor, "ANCHOR_NONE") then return nil end
    if type(tip.ClearLines) == "function" then pcall(tip.ClearLines, tip) end
    local answer = nil
    if pcall(tip.SetBagItem, tip, bag, slot) then
        local okCount, count = pcall(tip.NumLines, tip)
        if okCount then answer = linesCarry(count, marker, scanLineText, nil) end
    end
    if type(tip.Hide) == "function" then pcall(tip.Hide, tip) end
    return answer
end

local function isConjured(itemId, bag, slot)
    local known = conjuredMemo[itemId]
    if known ~= nil then return known end
    -- A counted row with no slot has no tooltip to read, so it counts as not conjured.
    if type(bag) ~= "number" or type(slot) ~= "number" then return false end
    local answer = readConjured(bag, slot)
    if answer ~= nil and conjuredMemoSize < MAX_CONJURED_MEMO then
        conjuredMemo[itemId] = answer
        conjuredMemoSize = conjuredMemoSize + 1
    end
    return answer == true
end

-- nil is no answer, not a secret.
local function secretAnswer(value)
    return value ~= nil and BBB.PlainValue(value) == nil
end

-- True only when the stack is known never to be listable. `memo` holds the item-level answer for
-- one walk.
local function neverListable(isBound, itemId, memo, bag, slot)
    -- A secret bind flag or id reads as bound: nothing is offered for auction on an unreadable
    -- value.
    if (isBound ~= nil and BBB.PlainValue(isBound) == nil)
        or (itemId ~= nil and BBB.PlainValue(itemId) == nil) then
        return true
    end
    if isBound == true then return true end
    local known = memo[itemId]
    if known == nil then
        known = bindNeverListed(itemId) or isConjured(itemId, bag, slot)
        memo[itemId] = known
    end
    return known
end

--- The same answer for the in-game menus. `memo` is the caller's table for one walk; without `bag`
--- and `slot` only the bind type is read.
function BBB:SlotNeverListable(bag, slot, itemId, isBound, memo)
    local id = tonumber(itemId)
    if not id then return false end
    if type(memo) ~= "table" then memo = {} end
    local ok, answer = pcall(neverListable, isBound, id, memo, bag, slot)
    return ok and answer == true
end

-- Bounds on what the client may claim. The bag-count globals are writable, and a loop to 1e9 when
-- the player opens a bag freezes the client.
local MAX_CONTAINER_SLOTS = 400
local MAX_STACK = 10000

-- NaN is tested before `math.floor`, because every bound comparison would let it pass.
local function stackOf(count)
    local n = tonumber(count)
    if not n or n ~= n then return nil end
    n = math.floor(n)
    if n < 1 or n > MAX_STACK then return nil end
    return n
end

-- Larger than `MAX_STACK`, because a row can be a total: a whole bank, an alt's snapshot.
local MAX_VALUED_COUNT = 10000000

-- The client's item ids are 32-bit. A NaN key raises "table index is NaN" and would blank the
-- total.
local MAX_VALUED_ITEM_ID = 2 ^ 31 - 1

local function valuedItemId(value)
    local id = tonumber(value)
    if not id or id ~= id or id < 1 or id > MAX_VALUED_ITEM_ID or id ~= math.floor(id) then
        return nil
    end
    return id
end

-- ── The valuation walk ──────────────────────────────────────────────────────
-- The bag line and the menus' held-item values feed one tally, so they cannot disagree.

local function newTally(split, boundRule)
    return {
        -- The bag line's parts. `vendorUnit` is what a vendor pays per item (false while unread),
        -- `lacking` the listable items no source prices, `added` the items counted in a part.
        split = split and { auction = 0, vendor = 0, disenchant = 0, vendorUnit = {},
            lacking = {}, added = {}, addedItems = 0 } or nil,
        -- Where one total counts a copy as the bag line does (`held.outlet`): the items a copy
        -- of which could be listed and counts nowhere, and those one of which counts; `unread` the
        -- rows whose vendor figure the client has yet to load, which are neither for want of it.
        -- One table for all of it: past sixteen names a tally takes twice the memory, each bag change.
        rule = boundRule and { unread = 0, lacking = {}, added = {}, asks = { count = 0 } } or nil,
        -- Item id -> a bound copy's disenchant figure and its stamp, false for none.
        yields = nil,
        total = 0,
        -- Item id -> 1 carried, 2 priced.
        carried = not split and {} or nil,
        carriedItems = 0, pricedItems = 0,
        -- Item id -> whether the item can never be listed.
        bindMemo = {},
        deliveredOpen = nil, scanOpen = nil, peerOpen = nil,
        -- The oldest stamp among the priced figures.
        oldestAt = nil,
        -- A scratch quote that every row overwrites, so no row's quote may be kept past `tallyRow`.
        quote = {},
    }
end

-- When the figure an item was valued at was read, or nil.
local function figureStamp(addon, basis, quote)
    if type(addon.QuoteFigureStamp) ~= "function" then return nil end
    local ok, at = pcall(addon.QuoteFigureStamp, addon, quote, basis)
    if not ok then return nil end
    return at
end

-- What a vendor pays for one of the stack, or nil while the client has not cached the item.
local function vendorUnit(addon, itemId, link, noValue)
    if type(addon.VendorSellValue) ~= "function" then return nil end
    local ok, value = pcall(addon.VendorSellValue, addon, itemId, link, noValue)
    if not ok or type(value) ~= "number" or value ~= value or value < 0
        or value == math.huge then
        return nil
    end
    return math.floor(value)
end

-- ── A bound copy: what a vendor pays, or its disenchant value ──────────────
-- On Retail and WoW Forever a bound copy never counts at an auction figure. It counts at what a
-- vendor pays, or at its disenchant value where the holder knows Disenchant and that is strictly
-- more.
local held = {}

-- Whether a copy counts by `held.outlet`: where the bag line splits.
function held.rule(addon) return type(addon.BagHighlightVerdict) == "function" end

-- How many items one reading asks the server about, of those the client holds no data on; the rest wait
-- for the next. Every read of such an item's data asks, a question about its bind type too.
held.ASKS = 100

function held.loaded(itemId)
    local items = _G.C_Item
    local cached = type(items) == "table" and items.IsItemDataCachedByID or nil
    if type(cached) ~= "function" then return true end
    local ok, loaded = pcall(cached, itemId)
    return not ok or BBB.PlainValue(loaded) ~= false
end

-- What a copy in no bag slot is told by without asking for more than the reading's share: whether the
-- client holds the item's data, what a vendor pays for one or nil, whether that is for want of the data, and
-- the copy's link, nil where the item may not be asked about. `asks` is what the reading has asked about,
-- `{ count, [itemId] = true }`, each item once; with none, only a bound copy's item is asked about.
function held.facts(addon, asks, itemId, isBound, link, noValue)
    local loaded = held.loaded(itemId)
    local may = loaded or asks == nil and isBound == true
    if not may and asks ~= nil and not asks[itemId] and asks.count < held.ASKS then
        asks[itemId], asks.count, may = true, asks.count + 1, true
    end
    if noValue == true then return loaded, 0, false, may and link or nil end
    local copper = nil
    if may then copper = vendorUnit(addon, itemId, link, noValue) end
    return loaded, copper, copper == nil and not loaded, may and link or nil
end

function held.selfDisenchants(addon)
    local known = addon.DisenchantKnownState
    if type(known) ~= "function" then return false end
    local ok, state = pcall(known, addon)
    return ok and state == "known"
end

function held.inCombat()
    local lockdown = _G.InCombatLockdown
    if type(lockdown) ~= "function" then return false end
    local ok, answer = pcall(lockdown)
    return ok and BBB.PlainValue(answer) == true
end

-- A price source that closes mid-walk ends the whole walk, or the total would mix sources.
function held.accept(tally, quote)
    if not quote then return false end
    if tally.deliveredOpen == nil then
        tally.deliveredOpen = quote.deliveredOpen == true
        tally.scanOpen = quote.scanOpen
        tally.peerOpen = quote.peerOpen
    end
    return not ((tally.deliveredOpen and not quote.deliveredOpen)
        or (tally.scanOpen and not quote.scanOpen) or (tally.peerOpen and not quote.peerOpen))
end

-- The average worth of a bracket's materials; one with no price adds nothing. With a tally it stops
-- where a source closed. Without one it also returns the quotes used, `partial` where a price was
-- missing.
function held.materials(addon, tally, row)
    local figures = not tally and {} or nil
    local copper, _, at, quote, basis = addon:DisenchantAverage(row, function(material)
        local unit, figure, read = addon:ItemUnitValue(material, tally and tally.quote)
        if tally and not held.accept(tally, read) then
            tally.closed = true
            return false
        end
        if figures and type(unit) == "number" and unit > 0 then
            figures[#figures + 1] = { read, figure }
        elseif figures then
            figures.partial = true
        end
        return unit, figure, read
    end)
    return copper, at, quote, basis, figures
end

-- The measured dungeon yield, used where the copy's own disenchant facts are missing.
function held.measured(addon, tally, itemId)
    local docs = addon.FarmDocuments
    if type(docs) ~= "table" or type(docs.disenchantYield) ~= "function" then return nil end
    local ok, material, units = pcall(docs.disenchantYield, itemId, held.inCombat())
    if not ok or type(material) ~= "number" or type(units) ~= "number" or units <= 0 then
        return nil
    end
    local unit, figure, quote = addon:ItemUnitValue(material, tally and tally.quote)
    if tally and not held.accept(tally, quote) then tally.closed = true end
    if type(unit) ~= "number" or unit <= 0 then return nil end
    return math.floor(units * unit + 1e-6), figureStamp(addon, figure, quote), quote, figure
end

function held.bound(addon, tally, itemId, vendor, disenchants, link)
    if disenchants ~= true then return vendor, "vendor" end
    local row, pending
    if type(addon.DisenchantBracket) == "function" then
        row, pending = addon:DisenchantBracket(itemId, link)
    end
    if pending and tally then tally.pending = true end
    if row == false then
        return vendor, "vendor", nil, nil, nil, nil, pending
    end
    local copper, at, quote, basis, figures
    if row then
        copper, at, quote, basis, figures = held.materials(addon, tally, row)
    elseif tally then
        local yields = tally.yields
        if yields == nil then
            yields = {}
            tally.yields = yields
        end
        local memo = yields[itemId]
        if memo == nil then
            copper, at = held.measured(addon, tally, itemId)
            yields[itemId] = copper and { copper, at } or false
        elseif memo then
            copper, at = memo[1], memo[2]
        end
    else
        copper, at, quote, basis = held.measured(addon, nil, itemId)
    end
    if copper and copper > vendor then
        return copper, "disenchant", at, quote, basis, figures, pending
    end
    return vendor, "vendor", nil, nil, nil, nil, pending
end

-- WHERE ONE COPY COUNTS, the one rule of the bag line, of the Dashboard's Item value and of the
-- list that sums to it: at `unit`, its auction figure, where a listing can take it and a vendor
-- pays no more; else a bound copy as held.bound answers, any other at what a vendor pays.
-- Answers the copper of one and "auction", "disenchant" or "vendor", then the rest of held.bound's.
function held.outlet(addon, tally, itemId, isBound, listable, unit, vendor, disenchants, link)
    if listable and type(unit) == "number" and unit > 0 and unit >= vendor then return unit, "auction" end
    if isBound == true and not listable then
        return held.bound(addon, tally, itemId, vendor, disenchants, link)
    end
    return vendor, "vendor"
end

-- The last walk met an item the client had not cached, so Blizzard's next paint pass walks again.
local walkMetUnread = false

-- Puts one stack in exactly one part: auction where it can be listed and the price is no less than
-- a vendor pays, else disenchant or vendor, else nowhere. An unread vendor value counts as 0. A WoW
-- Forever version priced at its item's figure (`fallback`) that a vendor outbids counts as
-- unpriced.
local function tallySplit(addon, tally, itemId, count, isBound, bag, slot, noValue, link,
                          unit, basis, quote, countKey, fallback, disenchants)
    local split = tally.split
    local priced = type(unit) == "number" and unit > 0
    local listable = not neverListable(isBound, itemId, tally.bindMemo, bag, slot)
    local vendor = 0
    if noValue ~= true then
        local key = link or itemId
        vendor = split.vendorUnit[key]
        if vendor == nil then
            vendor = vendorUnit(addon, itemId, link, noValue) or false
            split.vendorUnit[key] = vendor
        end
        if not vendor then walkMetUnread = true end
        vendor = vendor or 0
    end
    local counted = true
    local copper, kind, at = held.outlet(addon, tally, itemId, isBound, listable, unit, vendor,
        disenchants, link)
    if tally.pending then walkMetUnread = true end
    if tally.closed then return false end
    if kind == "auction" then
        split.auction = split.auction + copper * count
        at = figureStamp(addon, basis, quote)
    elseif kind == "disenchant" then
        split.disenchant = split.disenchant + copper * count
    elseif copper > 0 then
        split.vendor = split.vendor + copper * count
    else
        counted = false
    end
    if at and (tally.oldestAt == nil or at < tally.oldestAt) then tally.oldestAt = at end
    if listable and (not priced or (fallback and unit < vendor)) then
        split.lacking[countKey] = true
    end
    if counted and not split.added[countKey] then
        split.added[countKey] = true
        split.addedItems = split.addedItems + 1
    end
    return true
end

-- The price variant a stack's own link names, or nil.
local function stackPriceVariant(addon, itemId, link)
    if addon.RetailVariantKey then
        local key, id = addon.RetailVariantKey(link)
        if id == itemId then return key end
        return nil
    end
    local containers = addon.Containers
    local read = type(containers) == "table" and containers.PriceVariantOf or nil
    if not link or type(read) ~= "function" then return nil end
    local variant, linkId = read(link)
    if linkId == itemId then return variant end
    return nil
end

-- What a source prices one copy at: `unit, basis, quote, variant`, ItemUnitValue's answers for
-- the version its link names. A single seller's scan never values a version. Only a WoW Forever
-- suffix can fall back to the base item.
function held.unit(addon, itemId, link, into, retailKey)
    local retail = addon.RetailVariantKey
    local variant = retail and type(retailKey) == "string" and addon.RetailVariantItemId(retailKey) == itemId
        and retailKey or stackPriceVariant(addon, itemId, link)
    local unit, basis, quote = addon:ItemUnitValue(itemId, into, variant)
    -- False marks a real copy without a usable version, distinct from a deliberate item-only read.
    if retail and (type(link) ~= "nil" or type(retailKey) ~= "nil") then
        if (variant == nil and (type(retailKey) == "string" or addon.RetailRequiresVariant(itemId) ~= false))
            or (variant ~= nil and (not quote or not quote.variantExact or addon:QuoteOfOneSeller(quote))) then
            local open = quote and { deliveredOpen = quote.deliveredOpen, scanOpen = quote.scanOpen,
                peerOpen = quote.peerOpen }
            return nil, nil, open, variant
        end
    elseif type(variant) == "number" and addon:QuoteOfOneSeller(quote) then
        unit, basis, quote = addon:ItemUnitValue(itemId, into)
    end
    return unit, basis, quote, variant
end

-- Adds one row, or answers false when the whole total must be refused: every source open at the
-- first row must still be open. Items are counted once, not once per stack, and a variant with its
-- own figure is its own item. An unpriced item that can never be listed is not counted at all.
-- Under `rule` a row counts where `held.outlet` says. `disenchants`: the holder knows Disenchant.
local function tallyRow(addon, tally, itemId, count, isBound, bag, slot, noValue, link,
                        disenchants, retailKey)
    if bag ~= nil and retailKey == nil then retailKey = false end
    local unit, basis, quote, variant = held.unit(addon, itemId, link, tally.quote, retailKey)
    link = BBB.PlainValue(link)
    if not held.accept(tally, quote) then return false end
    local countKey = itemId
    if quote.variantExact then
        countKey = type(variant) == "string" and variant or itemId * 100000 + variant
    end
    if tally.split then
        return tallySplit(addon, tally, itemId, count, isBound, bag, slot, noValue, link,
            unit, basis, quote, countKey, variant ~= nil and quote.variantExact ~= true,
            disenchants)
    end
    local rule = tally.rule
    if rule then
        local loaded, vendor, unread, own = held.facts(addon, rule.asks, itemId, isBound, link, noValue)
        -- One the client holds no data on counts as one a listing can take until it does.
        local listable = not loaded and isBound ~= true
            or not neverListable(isBound, itemId, tally.bindMemo, bag, slot)
        local copper, kind, at = held.outlet(addon, tally, itemId, isBound, listable, unit, vendor or 0,
            disenchants, own)
        if tally.closed then return false end
        if unread then rule.unread = rule.unread + 1 end
        if copper > 0 then
            tally.total = tally.total + copper * count
            rule.added[countKey] = true
            if kind == "auction" then at = figureStamp(addon, basis, quote) end
            if at and (tally.oldestAt == nil or at < tally.oldestAt) then tally.oldestAt = at end
        elseif listable and not unread then
            rule.lacking[countKey] = true
        else
            return true
        end
        if not tally.carried[countKey] then
            tally.carried[countKey] = 1
            tally.carriedItems = tally.carriedItems + 1
        end
        return true
    end
    -- A zero unit is no price: it would add nothing and still drop the item from the unpriced
    -- count.
    local counts
    if type(unit) == "number" and unit > 0 then
        tally.total = tally.total + unit * count
        if tally.carried[countKey] ~= 2 then
            if not tally.carried[countKey] then tally.carriedItems = tally.carriedItems + 1 end
            tally.carried[countKey] = 2
            tally.pricedItems = tally.pricedItems + 1
        end
        local at = figureStamp(addon, basis, quote)
        if at and (tally.oldestAt == nil or at < tally.oldestAt) then tally.oldestAt = at end
        return true
    else
        counts = not neverListable(isBound, itemId, tally.bindMemo, bag, slot)
    end
    if counts and not tally.carried[countKey] then
        tally.carried[countKey] = 1
        tally.carriedItems = tally.carriedItems + 1
    end
    return true
end

-- The three answers every valuation gives: total copper, unpriced items, counted items;
-- then the oldest priced figure's stamp, which only the bag line reads. A split figure
-- answers its parts as a fifth, `{ auction, vendor, disenchant, vendorOnly }`: an item no
-- source prices is unpriced where it added nothing to any part, and one of `vendorOnly`
-- (carried at vendor price for want of an auction one) where it did. Under `rule` an
-- item is unpriced where a copy of it could be listed and none of it counts.
local function tallyResult(tally)
    local split = tally.split
    if not split then
        local unpriced = tally.carriedItems - tally.pricedItems
        local rule = tally.rule
        if rule then
            unpriced = 0
            for countKey in pairs(rule.lacking) do
                if not rule.added[countKey] then unpriced = unpriced + 1 end
            end
        end
        return tally.total, unpriced, tally.carriedItems, tally.oldestAt
    end
    local unpriced, vendorOnly = 0, 0
    for countKey in pairs(split.lacking) do
        if split.added[countKey] then
            vendorOnly = vendorOnly + 1
        else
            unpriced = unpriced + 1
        end
    end
    return split.auction + split.vendor + split.disenchant, unpriced,
        split.addedItems + unpriced, tally.oldestAt,
        { auction = split.auction, vendor = split.vendor, disenchant = split.disenchant,
            vendorOnly = vendorOnly }
end

-- A missing accessor costs the figure instead of raising out of a frame script.
local function canValue(addon)
    return type(addon.ItemUnitValue) == "function"
        and type(addon.GetPriceRow) == "function"
        and type(addon.FormatMoney) == "function"
end

--- Values rows of `{ itemId, count, isBound?, disenchants?, bag?, slot?, link?, noValue? }`,
--- `disenchants` true where the holder knows Disenchant. Answers total copper, distinct items
--- unpriced and distinct items counted, or nil when no source is open or one closed during the
--- walk. Fourth, how many rows wait for the client to load what a vendor pays: they count at their
--- auction figure or not at all, never as unpriced. Fifth, the items the game was asked about, to
--- hand to this reading's next call as `asks`, since one reading asks about `held.ASKS` at most.
function BBB:ValueItemCounts(counts, asks)
    if type(counts) ~= "table" or not canValue(self) then return nil end
    local tally = newTally(nil, held.rule(self))
    if type(asks) == "table" and tally.rule then tally.rule.asks = asks end
    local ok, total, unpriced, counted = pcall(function()
        for _, row in ipairs(counts) do
            if type(row) == "table" then
                local itemId = valuedItemId(row.itemId)
                local count = tonumber(row.count)
                if itemId and count and count == count then
                    count = math.floor(count)
                    if count >= 1 and count <= MAX_VALUED_COUNT then
                        if not tallyRow(self, tally, itemId, count, row.isBound,
                            row.bag, row.slot, row.noValue, row.link,
                            row.disenchants == true, row.retailKey) then
                            return nil
                        end
                    end
                end
            end
        end
        return tallyResult(tally)
    end)
    if not ok or type(total) ~= "number" then return nil end
    local rule = tally.rule
    return total, unpriced, counted, rule and rule.unread or 0, rule and rule.asks or nil
end

--- Whether a copy counts where the bag line counts it, a bound one at vendor or disenchant value
--- (Retail and WoW Forever: where BagHighlight.lua loaded). Reads no price.
function BBB:HeldCopyRule()
    return held.rule(self)
end

-- An unbound copy's answers, as BBB:HeldCopyValue gives them, of held.facts' own.
function held.loose(addon, itemId, link, loaded, vendor, unread, retailKey)
    local unit, basis, quote = held.unit(addon, itemId, link, nil, retailKey)
    local listable = not loaded or not neverListable(nil, itemId, {})
    local copper, kind = held.outlet(addon, nil, itemId, false, listable, unit, vendor or 0)
    if kind == "auction" then return unit, basis, quote, unread end
    if copper > 0 then return copper, "vendor" end
    return nil, nil, quote, unread
end

--- What one held copy counts for. Where the rule is in force, a bound one: the larger of what a
--- vendor pays and its disenchant value: copper (0 where neither), basis "vendor" or
--- "disenchant", oldest quote, pending item data, quote basis and contributing figures. An
--- unbound one: BBB:ItemUnitValue's answers for the version `link` names, or a vendor's figure
--- and "vendor" where he pays more or nobody prices it, nil where neither does; fourth, whether
--- the vendor's is unread. `asks`: what the reading this copy is one of has asked the game about
--- (BBB:ValueItemCounts), for a caller that goes through many; without it an unbound copy's item is not
--- asked about. Where the rule is not in force, BBB:ItemUnitValue(itemId)'s answers.
function BBB:HeldCopyValue(itemId, isBound, disenchants, link, noValue, asks, retailKey)
    local id = valuedItemId(itemId)
    if id == nil then return nil end
    if not held.rule(self) then return self:ItemUnitValue(id) end
    if type(link) ~= "nil" and retailKey == nil then retailKey = false end
    link = BBB.PlainValue(link)
    local loaded, vendor, unread, own = held.facts(self, asks, id, isBound, link, noValue)
    if isBound ~= true then
        local ok, copper, basis, quote, pending = pcall(held.loose, self, id, link, loaded, vendor, unread, retailKey)
        if not ok then return nil end
        return copper, basis, quote, pending
    end
    local ok, copper, basis, _, quote, figure, figures, pending =
        pcall(held.bound, self, nil, id, vendor or 0, disenchants, own)
    if not ok then return nil end
    return copper, basis, quote, vendor == nil or pending == true, figure, figures
end

-- Answers as `tallyResult`, or nil when no source is open. Carried bags only: a total that grew at a
-- banker would read as a bug.
local function carriedValue(addon)
    if not canValue(addon) then return nil end
    local containers = addon.Containers
    if type(containers) ~= "table" then return nil end
    local numSlots, slotItem = containers.numSlots, containers.slotItem
    if type(numSlots) ~= "function" or type(slotItem) ~= "function" then return nil end
    local rule = held.rule(addon)
    local tally = newTally(rule)
    local disenchants = rule and held.selfDisenchants(addon)
    walkMetUnread = false
    for _, bag in ipairs(containers.carriedBags()) do
        local slots = tonumber(BBB.PlainValue(numSlots(bag))) or 0
        if slots ~= slots or slots < 0 then slots = 0 end
        if slots > MAX_CONTAINER_SLOTS then slots = MAX_CONTAINER_SLOTS end
        for slot = 1, math.floor(slots) do
            local rawId, rawCount, isBound, noValue, link = slotItem(bag, slot)
            -- A slot that answers any of these as a secret adds to no figure.
            local itemId = tonumber(BBB.PlainValue(rawId))
            local stack = itemId and stackOf(BBB.PlainValue(rawCount))
            if itemId and stack and not secretAnswer(isBound) and not secretAnswer(noValue) then
                if not tallyRow(addon, tally, itemId, stack, isBound, bag, slot, noValue,
                    type(link) == "string" and link or nil, disenchants) then
                    return nil
                end
            end
        end
    end
    return tallyResult(tally)
end

-- Whether the auction page takes the stack (`hides`: the player's Hide list there) and nothing says
-- to keep it or to part with it elsewhere.
function held.postable(addon, hides, bag, slot, itemId, link)
    if addon.Containers.playerHeld(bag, slot) or addon:BagHighlightIsTool(itemId)
        or (hides ~= nil and hides(bag, slot, itemId, link)) or addon:VendorSellKept(itemId) then
        return false
    end
    local word, why = addon:StackSellAdvice(itemId, bag, slot)
    return (word == nil or word == "auction") and why ~= "upgrade" and why ~= "unread"
end

--- What the carried stacks the bag line counts at auction bring there together, less those the
--- auction page refuses, the player keeps or needs, and BBB:StackSellAdvice sends elsewhere:
--- `{ copper, stacks, at, quote, figure }`, the last three the oldest price's, or nil where there is
--- none. `turn`, where given, runs after every slot, outside any pcall: a caller that spreads the
--- walk over frames yields in it.
function BBB:BagsForAuction(turn)
    local containers, tally = self.Containers, { bindMemo = {} }
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or not canValue(self) or not held.rule(self) then return nil end
    local hides = self:AHPostHiddenTest()
    local out = { copper = 0, stacks = 0 }
    for _, bag in ipairs(containers.carriedBags()) do
        local slots = tonumber(BBB.PlainValue(containers.numSlots(bag))) or 0
        if slots ~= slots or slots < 0 then slots = 0 end
        for slot = 1, math.floor(math.min(slots, MAX_CONTAINER_SLOTS)) do
            local rawId, rawCount, isBound, noValue, link = containers.slotItem(bag, slot)
            local itemId = tonumber(BBB.PlainValue(rawId))
            local stack = itemId and stackOf(BBB.PlainValue(rawCount))
            link = BBB.PlainValue(link)
            if stack and not secretAnswer(isBound) and not secretAnswer(noValue)
                and not neverListable(isBound, itemId, tally.bindMemo, bag, slot) then
                local unit, basis, quote = held.unit(self, itemId, link, nil, false)
                if not held.accept(tally, quote) then return nil end
                local vendor = noValue ~= true and vendorUnit(self, itemId, link, noValue) or 0
                local _, kind = held.outlet(self, tally, itemId, isBound, true, unit, vendor)
                if kind == "auction" and held.postable(self, hides, bag, slot, itemId, link) then
                    out.copper, out.stacks = out.copper + unit * stack, out.stacks + 1
                    local at = figureStamp(self, basis, quote)
                    if at and (out.at == nil or at < out.at) then
                        out.at, out.quote, out.figure = at, quote, basis
                    end
                end
            end
            if turn ~= nil then turn() end
        end
    end
    return out.stacks > 0 and out or nil
end

-- Money goes through `BBB:FormatMoneyIcons`, never `GetCoinTextureString`, which drops zero
-- denominations.

-- Through `ProfileTable`, because AceDB's section read can raise. A plain boolean, so that a failed
-- `pcall` cannot hand back a truthy error object.
local function bagLineEnabled(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("bags")
    if not preference then return false end
    return preference.enabled and true or false
end

-- The label takes the font's gold, the figure white, a count or no-price sentence grey.
local bagInk = {}

function bagInk.figure(text)
    return "|cffffffff" .. text .. "|r"
end

function bagInk.note(text)
    return BBB.PaletteText("token", "text.mid", "b9b4a8", text)
end

-- Matches a clause's leading separator, which is not the same in every language: the Russian face
-- draws no middle dot.
function bagInk.leadingJoin()
    local mark = BBB.JoinSeparator():match("^%s*(.-)%s*$")
    return "^%s*" .. mark:gsub("%p", "%%%0") .. "%s*"
end

-- The form for the row inside the backpack: label, figure and count on lines of their own, so that
-- a wrap never splits a money figure. `sameLine` puts a short count on the figure's line.
local function stackedLine(figure, count, sameLine)
    local text = BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBayBroker · bag value: %s",
        "|n" .. figure)
    text = text:gsub("[ \t]+|n", "|n")
    if sameLine then
        text = text .. sameLine
    elseif count then
        text = text .. "|n" .. count
    end
    return text
end

-- A younger total names no age: WoW Forever's rows always age, and naming every age would be noise.
local OLDEST_PRICE_NAMED_AFTER_SECONDS = 86400
local STILL_AGE = { units = 2 }

-- When the oldest-price clause next reads differently: when it first appears, then each whole hour.
local function oldestClauseChangesAt(addon, oldestAt)
    if type(oldestAt) ~= "number" or type(addon.ServerNow) ~= "function" then return nil end
    local now = addon:ServerNow()
    if type(now) ~= "number" or now ~= now then return nil end
    local age = now - oldestAt
    if age <= OLDEST_PRICE_NAMED_AFTER_SECONDS then
        return oldestAt + OLDEST_PRICE_NAMED_AFTER_SECONDS + 1
    end
    return oldestAt + 3600 * (math.floor(age / 3600) + 1)
end

-- The clause, and the same clause broken before the age for a row narrower than it (nil where a
-- translation puts the age first).
local function oldestClause(addon, oldestAt)
    if type(oldestAt) ~= "number" or type(addon.ServerNow) ~= "function"
        or type(addon.AgeSinceText) ~= "function" then
        return nil
    end
    local now = addon:ServerNow()
    if type(now) ~= "number" or now ~= now
        or now - oldestAt <= OLDEST_PRICE_NAMED_AFTER_SECONDS then
        return nil
    end
    local age = addon:AgeSinceText(oldestAt, STILL_AGE)
    if type(age) ~= "string" then return nil end
    local broken = BBB.FormatLabel("BAG_OLDEST_PRICE", " · oldest price %s", "|n" .. age)
    local words, rest = broken:gsub(bagInk.leadingJoin(), ""):gsub("[ \t]+|n", "|n")
        :match("^(.-)|n(.+)$")
    local split
    if words and words:find("%S") then
        split = "|n" .. bagInk.note(words) .. "|n" .. bagInk.note(rest)
    end
    return BBB.FormatLabel("BAG_OLDEST_PRICE", " · oldest price %s", age), split
end

-- Returns, in order: the line, or nil for nothing to say; its stacked form; the short stacked form;
-- when the text next changes; the oldest-price line the stacked forms end on; that line broken in
-- two; the parts of a split figure. `footerForm` takes the first form that fits.
function BBB:BagValueText()
    -- Kill switch, read at call time.
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    -- An unreadable preference counts as off.
    local readable, enabled = pcall(bagLineEnabled, self)
    if not (readable and enabled) then return nil end
    local ok, total, unpriced, carried, oldestAt, parts = pcall(carriedValue, self)
    if not ok or type(total) ~= "number" or total ~= total then return nil end
    if type(unpriced) ~= "number" or type(carried) ~= "number" then return nil end
    if carried < 1 then return nil end
    -- A source is open and prices none of this. A zero figure would be a claim about the market, so
    -- the line names the count instead.
    if unpriced >= carried then
        local none
        if carried == 1 then
            none = BBB.FormatLabel("BAG_NONE_PRICED_ONE", "no price for %d item", carried)
        else
            none = BBB.FormatLabel("BAG_NONE_PRICED_MANY", "no prices for %d items", carried)
        end
        none = bagInk.note(none)
        return BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBayBroker · bag value: %s", none),
            stackedLine(none)
    end
    -- A clobbered `FormatMoneyIcons` costs the line instead of raising.
    if type(self.FormatMoneyIcons) ~= "function" then return nil end
    local text = self:FormatMoneyIcons(total)
    if not text then return nil end
    text = bagInk.figure(text)
    local line = BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBayBroker · bag value: %s", text)
    -- An incomplete subtotal says so, or one priced item beside twenty reads as the whole bag.
    local count
    if unpriced == 1 then
        count = BBB.FormatLabel("BAG_UNPRICED_ONE", " (%d item unpriced)", unpriced)
    elseif unpriced > 1 then
        count = BBB.FormatLabel("BAG_UNPRICED_MANY", " (%d items unpriced)", unpriced)
    end
    -- The stacked forms put the age on its own line, so its leading separator is dropped there.
    local ageSuffix, ageOwnLine, ageSplit = "", "", nil
    local okAge, clause, split = pcall(oldestClause, self, oldestAt)
    if okAge and type(clause) == "string" then
        local ageGap, ageWords = clause:match("^(%s*)(.-)$")
        ageSuffix = ageGap .. bagInk.note(ageWords)
        local own = ageWords:gsub(bagInk.leadingJoin(), "")
        ageOwnLine = "|n" .. bagInk.note(own)
        ageSplit = split
        -- For the hover, which names the same age.
        if type(parts) == "table" then parts.oldest = own end
    end
    local okNext, ageAt = pcall(oldestClauseChangesAt, self, oldestAt)
    if not okNext then ageAt = nil end
    if not count then
        return line .. ageSuffix, stackedLine(text) .. ageOwnLine, nil, ageAt, ageOwnLine,
            ageSplit, parts
    end
    -- The joining space stays outside the color, which keeps a translation's own spacing.
    local gap, words = count:match("^(%s*)(.-)$")
    line = line .. gap .. bagInk.note(words) .. ageSuffix
    local short = bagInk.note(BBB.FormatLabel("BAG_UNPRICED_SHORT", " · %d unpriced", unpriced))
    return line, stackedLine(text, bagInk.note(words)) .. ageOwnLine,
        stackedLine(text, nil, short) .. ageOwnLine, ageAt, ageOwnLine, ageSplit, parts
end

-- ── The line itself ─────────────────────────────────────────────────────────

-- A named frame becomes a global, so the name carries the addon's prefix.
local FRAME_NAME = "BootyBayBrokerBagValue"

local line = nil     -- our frame, once built; nil while it has not been
local built = false  -- one build attempt per session, whatever its outcome
local refresh        -- forward declaration: the OnEvent script closes over it

local function requestMarks()
    local request = BBB.RequestBagMarks
    if type(request) == "function" then pcall(request, BBB) end
end
local hookLayoutGlobals  -- and so does its ADDON_LOADED arm (`onLineEvent`)

-- Pooled container frames to consider: Classic ships 13, Retail fewer. The global is writable, so
-- the loop is bounded.
local CONTAINER_FRAMES_DEFAULT = 13
local MAX_CONTAINER_FRAMES = 32

-- For a client with no `C_Timer`: retracts the line once a price window closes.
local FALLBACK_TICK_SECONDS = 30

-- The one pending retraction, `{ deadline, live }`. `C_Timer.After` cannot be cancelled, so a hide
-- sets `live = false` and the callback does nothing.
local retraction = nil

-- The last walked figure and its instant. `OpenAllBags` shows several frames at once, so a show or
-- hide in the same instant reuses it instead of walking the bags again.
local lastDraw = nil

-- What `place` last laid out, so that the same words at the same width are not laid out again. Any
-- hide clears it.
local lastPlaced = nil

-- ── The row's tickbox and hover (Retail and WoW Forever) ────────────────────
-- Only the row inside the window takes the mouse. The line beneath a bag stands over the action
-- bars and would swallow their clicks.
local foot = {
    -- Blizzard's check art fills about two thirds of its frame, so its margin is the gap to the
    -- text. The box is the window's child because it is taller than a one-line row.
    BOX = 20,
    -- The width the box takes from the text.
    ROOM = 14,
    STATES = {
        { "SetNormalTexture", "Interface\\Buttons\\UI-CheckBox-Up" },
        { "SetPushedTexture", "Interface\\Buttons\\UI-CheckBox-Down" },
        { "SetHighlightTexture", "Interface\\Buttons\\UI-CheckBox-Highlight", "ADD" },
        { "SetCheckedTexture", "Interface\\Buttons\\UI-CheckBox-Check" },
    },
    button = nil,    -- the box once built; false where the client could not build it
    mounted = false, -- whether the row shows the box now
    wired = false,   -- whether the line's frame carries the hover's scripts
    parts = nil,     -- the drawn figure's parts (BagValueText's seventh), or nil
    tipOwner = nil,  -- which of our two frames last filled the shared tooltip
    recount = false, -- a walk is queued for an item Blizzard's pass found loaded
}

function foot.split()
    return type(BBB.BagHighlightVerdict) == "function"
end

function foot.room()
    return foot.mounted and foot.ROOM or 0
end

-- The shared tooltip, owned by `owner` and emptied, or nil where it cannot be filled.
function foot.openTip(owner, anchor)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
        or type(tip.AddLine) ~= "function" or type(tip.Show) ~= "function" then
        return nil
    end
    if not pcall(tip.SetOwner, tip, owner, anchor or "ANCHOR_LEFT") then return nil end
    return tip
end

-- Asks the tooltip itself: another addon may have taken it since this file filled it.
function foot.tipIsOurs(owner)
    if owner == nil or foot.tipOwner ~= owner then return false end
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" then return false end
    if type(tip.GetOwner) == "function" then
        local ok, current = pcall(tip.GetOwner, tip)
        if ok and BBB.PlainValue(current) ~= owner then return false end
    end
    return true
end

-- With no `owner`, whichever of our frames filled it last.
function foot.hideTip(owner)
    owner = owner or foot.tipOwner
    if not foot.tipIsOurs(owner) then return end
    foot.tipOwner = nil
    local tip = rawget(_G, "GameTooltip")
    if type(tip.Hide) == "function" then pcall(tip.Hide, tip) end
end

function foot.disenchantLine(tip, parts)
    if (tonumber(parts.disenchant) or 0) <= 0 then return end
    local figure = BBB:FormatMoneyIcons(parts.disenchant)
    if figure then
        BBB.UI.TooltipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_DISENCHANT", "Disenchant"), figure)
    end
end

function foot.fillParts(owner)
    local parts = type(BBB.FormatMoneyIcons) == "function" and foot.parts or nil
    local auction = parts and BBB:FormatMoneyIcons(parts.auction)
    local vendor = parts and BBB:FormatMoneyIcons(parts.vendor)
    local priced = auction and vendor
    if not priced and not foot.opens() then return end
    local tip = foot.openTip(owner)
    if not tip then return end
    BBB.UI.TooltipLine(tip, "title", foot.opens()
        and BBB.LocaleLabel("BAG_HOVER_OPEN", "Click: open Bag space")
        or BBB.LocaleLabel("BAG_HOVER_TITLE", "Bag value"))
    if priced then foot.partLines(tip, parts, auction, vendor) end
    pcall(tip.Show, tip)
    foot.tipOwner = owner
end

function foot.partLines(tip, parts, auction, vendor)
    BBB.UI.TooltipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_AUCTION", "Auction house"), auction)
    BBB.UI.TooltipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_VENDOR", "Vendor"), vendor)
    foot.disenchantLine(tip, parts)
    if type(parts.oldest) == "string" then BBB.UI.TooltipLine(tip, "note", parts.oldest) end
    if parts.vendorOnly == 1 then
        BBB.UI.TooltipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_ONE",
            "%d item has no auction price here and is counted at vendor price.",
            parts.vendorOnly))
    elseif parts.vendorOnly > 1 then
        BBB.UI.TooltipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_MANY",
            "%d items have no auction price here and are counted at vendor price.",
            parts.vendorOnly))
    end
end

function foot.fillRule(owner)
    local tip = foot.openTip(owner)
    if not tip then return end
    BBB.UI.TooltipLine(tip, "title",
        BBB.LocaleLabel("BAG_HIGHLIGHT_TICK_TITLE", "Highlight items worth auctioning"))
    if type(BBB.BagHighlightRuleText) == "function" then
        BBB.UI.TooltipLine(tip, "line", BBB:BagHighlightRuleText())
    end
    local profile = type(BBB.BagHighlightProfile) == "function" and BBB:BagHighlightProfile()
    if type(profile) == "table" then
        BBB.UI.TooltipLine(tip, "pair", BBB.LocaleLabel("BAG_HIGHLIGHT_TICK_PROFILE", "Profile"),
            profile.name)
    end
    pcall(tip.Show, tip)
    foot.tipOwner = owner
end

-- The box shows the stored setting, never its own last click.
function foot.sync()
    local box = foot.button
    if not box then return end
    local on = type(BBB.BagHighlightEnabled) == "function" and BBB:BagHighlightEnabled()
    pcall(box.SetChecked, box, on == true)
end

-- Through the preference registry where it can, so that the Settings page hears it. The box then
-- shows what was stored, so a refused write takes the click back.
function foot.click()
    local want = not (type(BBB.BagHighlightEnabled) == "function" and BBB:BagHighlightEnabled())
    if type(BBB.PreferenceOffered) == "function" and type(BBB.SetPreference) == "function"
        and BBB:PreferenceOffered("bags.highlight") then
        BBB:SetPreference("bags.highlight", want)
    elseif type(BBB.SetBagHighlightEnabled) == "function" then
        BBB:SetBagHighlightEnabled(want)
    end
    foot.sync()
end

function foot.build(frame)
    if foot.button ~= nil then return foot.button or nil end
    foot.button = false
    local create = rawget(_G, "CreateFrame")
    if type(create) ~= "function" then return nil end
    local ok, box = pcall(create, "CheckButton", nil, frame)
    if not ok or type(box) ~= "table" then return nil end
    for _, method in ipairs({ "SetChecked", "SetScript", "SetPoint", "ClearAllPoints",
        "SetSize", "Show", "Hide", "SetNormalTexture", "SetCheckedTexture" }) do
        if type(box[method]) ~= "function" then
            if type(box.Hide) == "function" then pcall(box.Hide, box) end
            return nil
        end
    end
    pcall(box.SetSize, box, foot.BOX, foot.BOX)
    for _, state in ipairs(foot.STATES) do
        if type(box[state[1]]) == "function" then
            pcall(box[state[1]], box, state[2], state[3])
        end
    end
    pcall(box.SetScript, box, "OnClick", function() pcall(foot.click) end)
    pcall(box.SetScript, box, "OnEnter", function(self) pcall(foot.fillRule, self) end)
    pcall(box.SetScript, box, "OnLeave", function(self) pcall(foot.hideTip, self) end)
    pcall(box.Hide, box)
    foot.button = box
    return box
end

-- Where the Bag space list did not load, a click on the row goes through to the window.
function foot.opens() return type(BBB.BagSpaceToggle) == "function" end

-- A release with an item on the cursor is left alone: the player is moving that item.
function foot.open(button, upInside)
    if button ~= "LeftButton" or upInside == false or not foot.opens()
        or BBB.Containers.cursorHeld() then
        return
    end
    BBB.BagSpaceToggle()
end

function foot.mount(frame, on)
    on = on and foot.split() and true or false
    if on and not foot.wired and type(frame.SetScript) == "function"
        and type(frame.EnableMouse) == "function" then
        foot.wired = pcall(frame.SetScript, frame, "OnEnter", function(self)
            pcall(foot.fillParts, self)
        end) and pcall(frame.SetScript, frame, "OnLeave", function(self)
            pcall(foot.hideTip, self)
        end) and pcall(frame.SetScript, frame, "OnMouseUp", function(_, button, upInside)
            pcall(foot.open, button, upInside)
        end)
    end
    if foot.wired then
        pcall(frame.EnableMouse, frame, on)
        if on and type(frame.SetMouseClickEnabled) == "function" then
            pcall(frame.SetMouseClickEnabled, frame, foot.opens())
        end
    end
    local box = on and foot.build(frame) or foot.button
    foot.mounted = on and box and true or false
    if foot.mounted then
        foot.sync()
        pcall(box.Show, box)
    else
        if box then pcall(box.Hide, box) end
        foot.hideTip()
    end
end

-- `inset` is where the text starts, from the row's left edge; `lift` raises the box above the row's
-- center.
function foot.anchor(frame, host, inset, lift)
    local box = foot.button
    if not (box and foot.mounted) then return end
    if type(box.SetParent) == "function" then pcall(box.SetParent, box, host) end
    if type(frame.GetFrameLevel) == "function" and type(box.SetFrameLevel) == "function" then
        local ok, level = pcall(frame.GetFrameLevel, frame)
        level = ok and tonumber(level) or nil
        if level and level >= 0 and level < math.huge then
            pcall(box.SetFrameLevel, box, level + 1)
        end
    end
    pcall(box.ClearAllPoints, box)
    pcall(box.SetPoint, box, "LEFT", frame, "LEFT", inset + foot.ROOM - foot.BOX, lift or 0)
end

-- The box is the window's child, so hiding the line does not hide it.
function foot.conceal()
    local box = foot.button
    if box then pcall(box.Hide, box) end
end

local function containerFrameCount()
    local published = tonumber(_G.NUM_CONTAINER_FRAMES)
    if not published or published ~= published or published < 1 then
        return CONTAINER_FRAMES_DEFAULT
    end
    published = math.floor(published)
    if published > MAX_CONTAINER_FRAMES then return MAX_CONTAINER_FRAMES end
    return published
end

local function isShown(frame)
    if type(frame) ~= "table" or type(frame.IsShown) ~= "function" then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and BBB.PlainValue(shown) and true or false
end

-- In order of precedence: Retail's merged bag, then the pooled frames.
local function anchorCandidates()
    local candidates = {}
    candidates[#candidates + 1] = _G.ContainerFrameCombinedBags
    for i = 1, containerFrameCount() do
        candidates[#candidates + 1] = _G["ContainerFrame" .. i]
    end
    return candidates
end

-- A pooled container frame answers the id of the bag it holds.
local BACKPACK_BAG_ID = 0

local function frameID(frame)
    if type(frame.GetID) ~= "function" then return nil end
    local ok, id = pcall(frame.GetID, frame)
    return ok and id or nil
end

-- The window the line belongs to, and whether it sits inside (true) or hangs beneath (false).
-- Inside only where the player's money shows. Classic hands out frames in the order bags are
-- opened, so `ContainerFrame1` is not always the backpack. Asked on every draw, because both can
-- change.
local function bagAnchor()
    local combined = _G.ContainerFrameCombinedBags
    if isShown(combined) then return combined, true end
    local lowest
    for i = 1, containerFrameCount() do
        local frame = _G["ContainerFrame" .. i]
        if isShown(frame) then
            if frameID(frame) == BACKPACK_BAG_ID then return frame, true end
            lowest = lowest or frame
        end
    end
    return lowest, false
end

-- ── Room at the foot of the bag window ──────────────────────────────────────
-- The window grows by one row, as the client does for its currency row, and the change is put back
-- when the line leaves. Blizzard's layout passes undo it, so post-hooks redo it without tainting
-- them. The room stays after a close, because Blizzard stacks the windows at the next show before
-- any hook runs. Never call that pass from here: it would taint it.

-- Retail and WoW Forever's foot, from `ContainerFrameTokenWatcherMixin:UpdateCurrencyFrames`.
local PANEL_INSET_X = 8       -- the bottom row's left and right inset
local PANEL_INSET_BOTTOM = 8  -- and its distance from the bottom edge
local PANEL_ROW_GAP = 3       -- between two rows of that stack
local PANEL_TEXT_INSET = 4    -- the text's room inside the row, per side
local PANEL_TEXT_PAD = 2      -- and above and below it

-- Classic's currency strip. Art rows 0-7 are the top trim, 8-21 the bar, 22-31 the bottom trim.
local STRIP_ART = "Interface\\ContainerFrame\\UI-Backpack-TokenFrame"
local STRIP_ART_WIDTH, STRIP_ART_HEIGHT = 256, 32
local STRIP_X = 9             -- BackpackTokenFrame's BOTTOMLEFT offset
local STRIP_WIDTH = 183       -- and its width
local STRIP_TOP = 8           -- art rows above the bar
local STRIP_BAR = 14          -- the bar's own height, the least it is drawn at
local STRIP_BOTTOM = 10       -- art rows below the bar
local STRIP_OVERLAP = 10      -- 32 - BACKPACK_TOKENFRAME_HEIGHT (22)
local STRIP_TEXT_INSET = 10   -- the text's room inside the bar, per side
-- Two, so that the text stops where a currency strip above it ends.
local STRIP_TEXT_PAD = 2

-- Six lines in the tallest form, and one more for a line that still wraps.
local FOOTER_MAX_LINES = 7
-- See `place` for the forms and their order.
local FOOTER_FORMS = 9
-- The client's wrap and its measured width can disagree by a rounding step.
local FOOTER_FIT_SLACK = 2
-- One line of GameFontNormalSmall, for a client that cannot measure the text.
local FALLBACK_TEXT_HEIGHT = 12

local BOTTOM_EDGE = { BOTTOM = true, BOTTOMLEFT = true, BOTTOMRIGHT = true }
local MAX_POINTS = 8

-- nil for anything that is not a usable size, a secret included.
local function measure(region, method)
    if type(region) ~= "table" or type(region[method]) ~= "function" then return nil end
    local ok, value = pcall(region[method], region)
    value = ok and tonumber(BBB.PlainValue(value)) or nil
    if not value or value ~= value or value <= 0 or value == math.huge then return nil end
    return value
end

-- A modern client's `GetStringWidth` answers the cut width of a bounded string, so the unbounded
-- read comes first.
local function stringWidth(region)
    local kit = BBB.UI
    if type(kit) == "table" and type(kit.TextWidth) == "function" then
        local ok, width = pcall(kit.TextWidth, region)
        if ok and type(width) == "number" and width == width and width > 0
            and width < math.huge then
            return width
        end
    end
    return measure(region, "GetUnboundedStringWidth") or measure(region, "GetStringWidth")
end

local function near(a, b)
    return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 0.01
end

-- The window this file has grown: `{ host, base, set, moved }`, where `moved[frame][point]` is `{
-- base, set }`.
local grown = nil

-- nil when the client cannot say.
local function readPoints(region)
    if type(region) ~= "table" or type(region.GetNumPoints) ~= "function"
        or type(region.GetPoint) ~= "function" then
        return nil
    end
    local okCount, count = pcall(region.GetNumPoints, region)
    count = okCount and tonumber(BBB.PlainValue(count)) or 0
    if count < 1 or count > MAX_POINTS then return nil end
    local points = {}
    for i = 1, count do
        local ok, point, relativeTo, relativePoint, x, y = pcall(region.GetPoint, region, i)
        if not ok or type(point) ~= "string" then return nil end
        -- An anchor with a secret in it can be neither read nor set again.
        if secretAnswer(point) or secretAnswer(relativeTo) or secretAnswer(relativePoint)
            or secretAnswer(x) or secretAnswer(y) then
            return nil
        end
        points[i] = { point = point, relativeTo = relativeTo,
            relativePoint = relativePoint or point, x = tonumber(x) or 0, y = tonumber(y) or 0 }
    end
    return points
end

-- Moves the anchors on `host`'s bottom edge `by` up; one Blizzard moved since becomes a new base.
-- All points are cleared first, because a second `SetPoint` does not replace the first on every
-- client.
local function shiftRegion(host, region, by, moved)
    local points = readPoints(region)
    if not points then return end
    local prior = moved[region]
    local record, touched = {}, false
    for _, p in ipairs(points) do
        if p.relativeTo == host and BOTTOM_EDGE[p.relativePoint] then
            local was = prior and prior[p.point]
            local base = (was and near(p.y, was.set)) and was.base or p.y
            p.y = base + by
            record[p.point] = { base = base, set = p.y }
            touched = true
        end
    end
    if not touched or type(region.ClearAllPoints) ~= "function"
        or type(region.SetPoint) ~= "function" then
        moved[region] = nil
        return
    end
    if not pcall(region.ClearAllPoints, region) then
        moved[region] = nil
        return
    end
    for _, p in ipairs(points) do
        pcall(region.SetPoint, region, p.point, p.relativeTo, p.relativePoint, p.x, p.y)
    end
    moved[region] = record
end

-- Built without holes: Classic's backpack has no `MoneyFrame`.
local function bottomRegions(host)
    local regions = {}
    local money, tokens = host.MoneyFrame, _G.BackpackTokenFrame
    if type(money) == "table" then regions[#regions + 1] = money end
    if type(tokens) == "table" and tokens ~= money then regions[#regions + 1] = tokens end
    return regions
end

-- Puts back only what is still as this file set it.
local function shrinkHost()
    local was = grown
    if not was then return end
    grown = nil
    if near(measure(was.host, "GetHeight"), was.set) then
        pcall(was.host.SetHeight, was.host, was.base)
    end
    for region in pairs(was.moved) do shiftRegion(was.host, region, 0, was.moved) end
end

-- `fresh` means that Blizzard just set the height, so it is the new base.
local function growHost(host, pad, fresh)
    if grown and grown.host ~= host then shrinkHost() end
    local current = measure(host, "GetHeight")
    if not current or type(host.SetHeight) ~= "function" then return false end
    local base = current
    if grown and not fresh and near(current, grown.set) then base = grown.base end
    local want = base + pad
    if not near(current, want) and not pcall(host.SetHeight, host, want) then return false end
    grown = grown or { host = host, moved = {} }
    grown.base, grown.set = base, want
    for _, region in ipairs(bottomRegions(host)) do
        shiftRegion(host, region, pad, grown.moved)
    end
    return true
end

-- "panel" is the nine-slice window of Retail and WoW Forever, "strip" is Classic's fixed art.
local function footerStyle(host)
    if type(host.NineSlice) == "table" then return "panel" end
    return "strip"
end

local function showRegion(region, shown)
    if type(region) ~= "table" then return end
    local method
    if shown then method = region.Show else method = region.Hide end
    if type(method) == "function" then pcall(method, region) end
end

-- Three slices, so that the bar can stretch to the text.
local function stripArt(frame)
    if frame.stripArt then return frame.stripArt end
    if type(frame.CreateTexture) ~= "function" then return nil end
    local art = {}
    local slices = {
        { key = "top", from = 0, to = STRIP_TOP },
        { key = "bar", from = STRIP_TOP, to = STRIP_ART_HEIGHT - STRIP_BOTTOM },
        { key = "bottom", from = STRIP_ART_HEIGHT - STRIP_BOTTOM, to = STRIP_ART_HEIGHT },
    }
    for _, slice in ipairs(slices) do
        local ok, texture = pcall(frame.CreateTexture, frame, nil, "BACKGROUND")
        if not ok or type(texture) ~= "table" then return nil end
        if type(texture.SetTexture) == "function" then pcall(texture.SetTexture, texture, STRIP_ART) end
        if type(texture.SetTexCoord) == "function" then
            pcall(texture.SetTexCoord, texture, 0, STRIP_WIDTH / STRIP_ART_WIDTH,
                slice.from / STRIP_ART_HEIGHT, slice.to / STRIP_ART_HEIGHT)
        end
        art[slice.key] = texture
    end
    local function pin(texture, ...)
        if type(texture.SetPoint) == "function" then pcall(texture.SetPoint, texture, ...) end
    end
    pin(art.top, "TOPLEFT", frame, "TOPLEFT", 0, 0)
    pin(art.top, "TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    if type(art.top.SetHeight) == "function" then pcall(art.top.SetHeight, art.top, STRIP_TOP) end
    pin(art.bottom, "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    pin(art.bottom, "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    if type(art.bottom.SetHeight) == "function" then
        pcall(art.bottom.SetHeight, art.bottom, STRIP_BOTTOM)
    end
    pin(art.bar, "TOPLEFT", art.top, "BOTTOMLEFT", 0, 0)
    pin(art.bar, "BOTTOMRIGHT", art.bottom, "TOPRIGHT", 0, 0)
    frame.stripArt = art
    return art
end

local function showStripArt(frame, shown)
    local art = frame.stripArt
    if not art then return end
    showRegion(art.top, shown)
    showRegion(art.bar, shown)
    showRegion(art.bottom, shown)
end

-- A second string beside the hanging one, because no call takes a width off a string again on every
-- client.
local function footText(frame)
    if frame.footText then return frame.footText end
    if type(frame.CreateFontString) ~= "function" then return nil end
    local ok, fs = pcall(frame.CreateFontString, frame, nil, "ARTWORK", "GameFontNormalSmall")
    if not ok or type(fs) ~= "table" then return nil end
    if type(fs.SetJustifyH) == "function" then pcall(fs.SetJustifyH, fs, "CENTER") end
    if type(fs.SetWordWrap) == "function" then pcall(fs.SetWordWrap, fs, true) end
    if type(fs.SetMaxLines) == "function" then pcall(fs.SetMaxLines, fs, FOOTER_MAX_LINES) end
    frame.footText = fs
    return fs
end

local function setText(fs, text)
    if type(fs) == "table" and type(fs.SetText) == "function" then pcall(fs.SetText, fs, text) end
end

-- The form with its label broken after the brand, for a row narrower than the label, as in several
-- translations. nil where the label has no separator.
local function brandBroken(form)
    if type(form) ~= "string" then return nil end
    local label, rest = form:match("^(.-)|n(.+)$")
    if not label then return nil end
    local brand, name = label:match("^(.-)" .. BBB.JoinSeparator():gsub("%p", "%%%0") .. "(.+)$")
    if not brand or brand == "" then return nil end
    return brand .. "|n" .. name .. "|n" .. rest
end

-- The form with its oldest-price line swapped for the broken one, or nil.
local function ageBroken(form, own, split)
    if type(form) ~= "string" or type(split) ~= "string" or type(own) ~= "string"
        or own == "" or #form <= #own or form:sub(-#own) ~= own then
        return nil
    end
    return form:sub(1, #form - #own) .. split
end

-- The first form whose every line fits unwrapped, and its widest line. Where none fits, the one
-- that wraps to the least height, never the one-line form, which would wrap through the figure.
-- Asked on every layout, because the client shows a backpack before sizing it.
local function footerForm(frame, textWidth)
    local forms = frame.footForms
    if type(forms) ~= "table" then return nil end
    local stacked = forms[3] or forms[1]
    local probe = frame.hangText
    if type(probe) ~= "table" or type(probe.SetText) ~= "function" then return stacked end
    local chosen, widest
    for i = 1, FOOTER_FORMS do
        local form = forms[i]
        if type(form) == "string" then
            local fits = true
            widest = 0
            for part in (form .. "|n"):gmatch("(.-)|n") do
                setText(probe, part)
                local width = stringWidth(probe)
                if not width or width > textWidth - FOOTER_FIT_SLACK then
                    fits = false
                    break
                end
                if width > widest then widest = width end
            end
            if fits then
                chosen = form
                break
            end
        end
    end
    setText(probe, "")
    if chosen then return chosen, widest end
    local fs = frame.footText
    if type(fs) ~= "table" or type(fs.SetText) ~= "function" then return stacked end
    local best, bestHeight = stacked, nil
    for i = 2, FOOTER_FORMS do
        local form = forms[i]
        if type(form) == "string" then
            setText(fs, form)
            local height = measure(fs, "GetStringHeight")
            if height and (bestHeight == nil or height < bestHeight - 0.5) then
                best, bestHeight = form, height
            end
        end
    end
    return best
end

local function footerTextWidth(host)
    local hostWidth = measure(host, "GetWidth")
    if not hostWidth then return nil end
    if footerStyle(host) == "panel" then
        return hostWidth - 2 * PANEL_INSET_X - 2 * PANEL_TEXT_INSET
    end
    return STRIP_WIDTH - 2 * STRIP_TEXT_INSET
end

local function layoutFooter(frame, host, fresh)
    local fs = frame.footText
    local textWidth = footerTextWidth(host)
    if type(fs) ~= "table" or not textWidth or not measure(host, "GetHeight")
        or type(host.SetHeight) ~= "function" or type(frame.SetPoint) ~= "function"
        or type(frame.SetHeight) ~= "function" or type(fs.SetPoint) ~= "function" then
        return false
    end
    local style = footerStyle(host)
    if textWidth <= 0 then return false end
    if type(fs.SetWidth) == "function" then pcall(fs.SetWidth, fs, textWidth) end
    local form, widest = footerForm(frame, textWidth)
    -- Set on every layout, Blizzard's passes included, because `refresh` compares it with the
    -- window.
    frame.footWidth = textWidth
    -- The tickbox stands in the left margin, against the text, where the form leaves room (`gap` is
    -- its distance from the text's inset). Otherwise a form is chosen for the room beside the box.
    local shift, gap = 0, 0
    local room = foot.room()
    if room > 0 then
        if widest and widest <= textWidth - 2 * room then
            gap = math.floor((textWidth - widest) / 2 - room)
        else
            if textWidth - room <= 0 then return false end
            if type(fs.SetWidth) == "function" then pcall(fs.SetWidth, fs, textWidth - room) end
            form = footerForm(frame, textWidth - room)
            shift = room / 2
        end
    end
    if form then setText(fs, form) end
    local textHeight = measure(fs, "GetStringHeight") or FALLBACK_TEXT_HEIGHT

    if type(frame.SetParent) == "function" then pcall(frame.SetParent, frame, host) end
    -- Above the window's children, so that this strip's top trim covers the currency strip's bottom
    -- one.
    if type(host.GetFrameLevel) == "function" and type(frame.SetFrameLevel) == "function" then
        local ok, level = pcall(host.GetFrameLevel, host)
        level = ok and tonumber(level) or nil
        if level and level >= 0 and level < math.huge then
            pcall(frame.SetFrameLevel, frame, level + 2)
        end
    end
    -- A clamp would pull the row out of a window that is half off the screen.
    if type(frame.SetClampedToScreen) == "function" then
        pcall(frame.SetClampedToScreen, frame, false)
    end
    if type(frame.ClearAllPoints) == "function" then pcall(frame.ClearAllPoints, frame) end
    if type(fs.ClearAllPoints) == "function" then pcall(fs.ClearAllPoints, fs) end
    local pad
    if style == "panel" then
        local row = textHeight + 2 * PANEL_TEXT_PAD
        pcall(frame.SetPoint, frame, "BOTTOMLEFT", host, "BOTTOMLEFT",
            PANEL_INSET_X, PANEL_INSET_BOTTOM)
        pcall(frame.SetPoint, frame, "BOTTOMRIGHT", host, "BOTTOMRIGHT",
            -PANEL_INSET_X, PANEL_INSET_BOTTOM)
        pcall(frame.SetHeight, frame, row)
        pcall(fs.SetPoint, fs, "CENTER", frame, "CENTER", shift, 0)
        foot.anchor(frame, host, PANEL_TEXT_INSET + gap)
        showStripArt(frame, false)
        pad = row + PANEL_ROW_GAP
    else
        local bar = math.max(STRIP_BAR, textHeight + 2 * STRIP_TEXT_PAD)
        local height = STRIP_TOP + bar + STRIP_BOTTOM
        pcall(frame.SetPoint, frame, "BOTTOMLEFT", host, "BOTTOMLEFT", STRIP_X, 0)
        if type(frame.SetWidth) == "function" then pcall(frame.SetWidth, frame, STRIP_WIDTH) end
        pcall(frame.SetHeight, frame, height)
        pcall(fs.SetPoint, fs, "CENTER", frame, "BOTTOM", shift, STRIP_BOTTOM + bar / 2)
        foot.anchor(frame, host, STRIP_TEXT_INSET + gap, (STRIP_BOTTOM - STRIP_TOP) / 2)
        if stripArt(frame) then showStripArt(frame, true) end
        pad = height - STRIP_OVERLAP
    end
    return growHost(host, pad, fresh)
end

-- The pool can give a frame to another bag between layouts.
local function footerHost(host)
    return host == _G.ContainerFrameCombinedBags or frameID(host) == BACKPACK_BAG_ID
end

local function relayout(host, fresh)
    if not (grown and grown.host == host and line) or not footerHost(host) then return end
    pcall(layoutFooter, line, host, fresh)
end

local function stopTick(frame)
    if type(frame) == "table" and type(frame.SetScript) == "function" then
        pcall(frame.SetScript, frame, "OnUpdate", nil)
    end
end

local function standDownRetraction()
    if retraction then retraction.live = false end
end

-- `bagsClosed` keeps the room at the foot for the next open.
local function hideLine(bagsClosed)
    standDownRetraction()
    lastDraw = nil
    lastPlaced = nil
    foot.parts = nil
    foot.hideTip()
    foot.conceal()
    if not bagsClosed then shrinkHost() end
    if not line then return end
    stopTick(line)
    if type(line.Hide) == "function" then pcall(line.Hide, line) end
end

-- On Classic `ManageBackpackTokenFrame` arrives with the on-demand Blizzard_TokenUI, so each addon
-- load runs the layout hooks again.
local function onLineEvent(_, event)
    if event == "ADDON_LOADED" then
        if hookLayoutGlobals then hookLayoutGlobals() end
        return
    end
    if refresh then refresh(true) end
end

-- Checked before creating, since another addon may own the name, and after, since `CreateFrame`
-- must have published it.
local function buildLine()
    if type(_G.CreateFrame) ~= "function" then return nil end
    if _G[FRAME_NAME] ~= nil then return nil end
    local ok, frame = pcall(_G.CreateFrame, "Frame", FRAME_NAME, _G.UIParent)
    if not ok or type(frame) ~= "table" then return nil end
    if _G[FRAME_NAME] ~= frame then
        if type(frame.Hide) == "function" then pcall(frame.Hide, frame) end
        return nil
    end
    if type(frame.SetSize) == "function" then pcall(frame.SetSize, frame, 1, 1) end
    if type(frame.Hide) == "function" then pcall(frame.Hide, frame) end
    if type(frame.CreateFontString) == "function" then
        local okFs, fs = pcall(frame.CreateFontString, frame, nil, "ARTWORK", "GameFontNormalSmall")
        if okFs and type(fs) == "table" then
            if type(fs.SetPoint) == "function" then pcall(fs.SetPoint, fs, "CENTER", frame, "CENTER", 0, 0) end
            if type(fs.SetJustifyH) == "function" then pcall(fs.SetJustifyH, fs, "CENTER") end
            -- If this string is ever given a width, it cuts off instead of growing a second line
            -- under the bags.
            if type(fs.SetWordWrap) == "function" then pcall(fs.SetWordWrap, fs, false) end
            frame.hangText = fs
            frame.text = fs
        end
    end
    -- On the frame, never through AceEvent: Inventory.lua holds the same event there, and a second
    -- registration by the addon would replace the first.
    if type(frame.RegisterEvent) == "function" then
        pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
        pcall(frame.RegisterEvent, frame, "ADDON_LOADED")
    end
    if type(frame.SetScript) == "function" then
        pcall(frame.SetScript, frame, "OnEvent", onLineEvent)
    end
    return frame
end

local function ensureLine()
    if built then return line end
    built = true
    line = buildLine()
    return line
end

-- Ink can run past the measured box, and the clamp stops the frame at the screen's edge.
local TEXT_PAD = 1

-- Sized to the text, so that the screen clamp moves the whole line.
local function fitToText(frame)
    if type(frame.SetSize) ~= "function" then return end
    local width = stringWidth(frame.text)
    if not width then return end
    local height = measure(frame.text, "GetStringHeight") or 1
    pcall(frame.SetSize, frame, width + 2 * TEXT_PAD, height + 2 * TEXT_PAD)
end

local function useText(frame, active, text)
    local other = active == frame.footText and frame.hangText or frame.footText
    if other then
        showRegion(other, false)
        setText(other, "")
    end
    frame.text = active
    showRegion(active, true)
    setText(active, text)
end

-- For a window that is not the backpack's. The line is wider than the bag, so the client's clamp
-- keeps it on screen, and it applies after Blizzard has placed and scaled the bags. Only a
-- fallback, because the action bars usually stand there.
local function hangBeneath(frame, anchor, text)
    shrinkHost()
    foot.mount(frame, false)
    showStripArt(frame, false)
    useText(frame, frame.hangText, text)
    if type(frame.SetParent) == "function" then pcall(frame.SetParent, frame, anchor) end
    if type(frame.SetClampedToScreen) == "function" then
        pcall(frame.SetClampedToScreen, frame, true)
    end
    if type(frame.ClearAllPoints) == "function" then pcall(frame.ClearAllPoints, frame) end
    if type(frame.SetPoint) == "function" then
        pcall(frame.SetPoint, frame, "TOP", anchor, "BOTTOM", 0, -2)
    end
    fitToText(frame)
end

-- Re-parented on every draw, so that the line goes with its window. Answers whether it was laid out
-- inside.
local function place(frame, anchor, inside, text, stacked, short, ageOwn, ageSplit)
    if inside then
        local fs = footText(frame)
        if fs then
            -- In order of preference: one line, short, stacked; short and stacked with the label
            -- broken; then each of those last four with the age broken onto a line of its own.
            local forms = frame.footForms or {}
            forms[1], forms[2], forms[3] = text, short, stacked or text
            forms[4], forms[5] = brandBroken(short), brandBroken(stacked)
            forms[6], forms[7] = ageBroken(short, ageOwn, ageSplit),
                ageBroken(stacked, ageOwn, ageSplit)
            forms[8], forms[9] = ageBroken(forms[4], ageOwn, ageSplit),
                ageBroken(forms[5], ageOwn, ageSplit)
            frame.footForms = forms
            useText(frame, fs, stacked or text)
            foot.mount(frame, true)
            if layoutFooter(frame, anchor, false) then return true end
        end
    end
    hangBeneath(frame, anchor, text)
    return false
end

-- The client sends `OnUpdate` only to a shown frame, so a hidden line costs nothing.
local function installTick(frame)
    if type(frame.SetScript) ~= "function" then return end
    local elapsed = 0
    pcall(frame.SetScript, frame, "OnUpdate", function(_, delta)
        elapsed = elapsed + (tonumber(delta) or 0)
        if elapsed < FALLBACK_TICK_SECONDS then return end
        elapsed = 0
        refresh(true)
    end)
end

-- Redraws at the earliest deadline of the open sources, or at `ageAt`, when the oldest-price clause
-- changes. Early only costs a redraw; late leaves a closed source's figure on screen. A redraw
-- reuses the pending callback unless its deadline is earlier. An open-ended source has no deadline.
local function armRetraction(frame, ageAt)
    local deadline, openEnded
    if BBB.PriceSurfaceExpiresAt then
        deadline, openEnded = BBB:PriceSurfaceExpiresAt()
    end
    if type(ageAt) == "number" and ageAt == ageAt then
        if openEnded or (type(deadline) == "number" and ageAt < deadline) then
            deadline = ageAt
        end
    elseif openEnded then
        deadline = nil
    end
    if openEnded and type(deadline) ~= "number" then
        standDownRetraction()
        stopTick(frame)
        return
    end
    local now = BBB.ServerNow and BBB:ServerNow()
    -- Without a usable positive delay the fallback tick below takes over.
    if type(deadline) == "number" and type(now) == "number" then
        local delay = deadline - now
        -- NaN would pass as a delay without the first test.
        if delay == delay and delay > 0 then
            stopTick(frame)
            if retraction and retraction.deadline <= deadline then
                retraction.live = true
                return
            end
            local mine = { deadline = deadline, live = true }
            if BBB.ClientAfter(delay, function()
                if retraction == mine then retraction = nil end
                if mine.live then refresh(true) end
            end) then
                standDownRetraction()
                retraction = mine
                return
            end
        end
    end
    standDownRetraction()
    if openEnded then
        stopTick(frame)
        return
    end
    installTick(frame)
end

-- nil means that no remembered figure can be reused.
local function drawInstant()
    local frameTime = BBB.ClientCall(rawget(_G, "GetTime"))
    local serverNow = BBB.ServerNow and BBB:ServerNow() or nil
    if type(frameTime) ~= "number" or frameTime ~= frameTime
        or type(serverNow) ~= "number" then
        return nil
    end
    return frameTime, serverNow
end

-- The figure walked in this same instant, while the line is up.
local function reusableText(frame)
    if not lastDraw or not isShown(frame) then return nil end
    local frameTime, serverNow = drawInstant()
    if frameTime == nil or frameTime ~= lastDraw.frameTime
        or serverNow ~= lastDraw.serverNow then
        return nil
    end
    return lastDraw.text, lastDraw.stacked, lastDraw.short, lastDraw.ageOwn, lastDraw.ageSplit
end

-- On Retail and WoW Forever a bag addon may keep Blizzard's window shown but off the screen:
-- without points, at no scale, or under a hidden parent. While the whole interface is hidden the
-- line stays.
local function anchorDrawn(anchor)
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if not ok or (version ~= "retail" and version ~= "forever") then return true end
    if not BBB.OnScreen(rawget(_G, "UIParent"), true) then return true end
    return BBB.OnScreen(anchor, false)
end

-- The last read found the window shown but off the screen.
local readOffScreen = false

-- The only render path. `force` is passed by whatever can change the figure; without it a figure
-- from the same instant is reused.
refresh = function(force)
    -- Before any return: the marks do not need the line.
    requestMarks()
    local anchor, inside = bagAnchor()
    readOffScreen = anchor ~= nil and not anchorDrawn(anchor)
    if not anchor or readOffScreen then return hideLine(true) end
    local frame = ensureLine()
    if not (frame and frame.text) then return end
    local text, stacked, short, ageAt, ageOwn, ageSplit, parts
    if not force then text, stacked, short, ageOwn, ageSplit = reusableText(frame) end
    local walked = text == nil
    if walked then
        text, stacked, short, ageAt, ageOwn, ageSplit, parts = BBB:BagValueText()
        if not text then return hideLine() end
        foot.parts = type(parts) == "table" and type(parts.auction) == "number"
            and type(parts.vendor) == "number" and type(parts.vendorOnly) == "number"
            and parts or nil
        local frameTime, serverNow = drawInstant()
        lastDraw = frameTime and { text = text, stacked = stacked, short = short,
            ageOwn = ageOwn, ageSplit = ageSplit,
            frameTime = frameTime, serverNow = serverNow } or nil
    end
    -- Laid out again too when the row had to hang beneath, or when the window's width changed
    -- without a layout pass of Blizzard's.
    local placed = lastPlaced
    if not (placed and placed.anchor == anchor and placed.inside == inside
        and (placed.laidInside or not inside)
        and placed.text == text and placed.stacked == stacked and placed.short == short
        and (not inside or near(footerTextWidth(anchor), frame.footWidth))
        and isShown(frame)) then
        local laidInside = place(frame, anchor, inside, text, stacked, short, ageOwn, ageSplit)
        if type(frame.Show) == "function" then pcall(frame.Show, frame) end
        placed = placed or {}
        placed.anchor, placed.inside, placed.laidInside = anchor, inside, laidInside
        placed.text, placed.stacked, placed.short = text, stacked, short
        lastPlaced = placed
    end
    if walked then
        -- An open hover follows the figure.
        foot.sync()
        if foot.tipIsOurs(frame) then
            if foot.parts or foot.opens() then foot.fillParts(frame) else foot.hideTip(frame) end
        end
        armRetraction(frame, ageAt)
    end
end

-- ── What the bank holds (Retail and WoW Forever) ────────────────────────────
-- One line under the bank window with the character's own bank, never a Warband tab, priced as the
-- bag line prices the bags. It has its own frame, events and deadline, because the bank's
-- containers answer only while the bank is open.
local bank = {
    -- The line's right edge in from the window's, and the gap below the window.
    INSET = 8, GAP = 2,
    -- Listened for only while the bank is open.
    EVENTS = { "PLAYERBANKSLOTS_CHANGED", "BAG_UPDATE_DELAYED", "BANK_TABS_CHANGED",
        "GET_ITEM_INFO_RECEIVED" },
    open = false,     -- between BANKFRAME_OPENED and BANKFRAME_CLOSED
    frame = nil,      -- the line once built; false where it could not be
    events = nil,     -- the private event frame
    hooked = {},      -- bank windows whose OnShow and OnHide carry ours
    parts = nil,      -- the drawn figure's parts, for the hover
    due = nil,        -- the pending redraw at the figure's next deadline: { live }
    queued = false,   -- a redraw waits for the next frame
    unread = false,   -- the last walk met a vendor value the client had not cached
}

-- The bank's `carriedValue`. The bag walk's unread flag is saved and put back. A slot or container
-- that answers a secret adds nothing, instead of costing the whole bank its line.
function bank.value(addon)
    if not canValue(addon) then return nil end
    local containers = addon.Containers
    if type(containers) ~= "table" then return nil end
    local numSlots, slotItem = containers.numSlots, containers.slotItem
    local list = containers.bankContainersToScan
    if type(numSlots) ~= "function" or type(slotItem) ~= "function"
        or type(list) ~= "function" then
        return nil
    end
    local bagsUnread = walkMetUnread
    walkMetUnread = false
    local tally = newTally(true)
    local disenchants = held.selfDisenchants(addon)
    local ok, refused = pcall(function()
        for _, bag in ipairs(list()) do
            local sized, size = pcall(numSlots, bag)
            local slots = sized and tonumber(BBB.PlainValue(size)) or 0
            if slots ~= slots or slots < 0 then slots = 0 end
            if slots > MAX_CONTAINER_SLOTS then slots = MAX_CONTAINER_SLOTS end
            for slot = 1, math.floor(slots) do
                local rawId, rawCount, isBound, noValue, link = slotItem(bag, slot)
                local itemId = tonumber(BBB.PlainValue(rawId))
                local stack = itemId and stackOf(BBB.PlainValue(rawCount))
                link = BBB.PlainValue(link)
                if itemId and stack and not secretAnswer(isBound) and not secretAnswer(noValue)
                    and not tallyRow(addon, tally, itemId, stack, isBound, bag, slot, noValue,
                        type(link) == "string" and link or nil, disenchants) then
                    return true
                end
            end
        end
        return false
    end)
    bank.unread = walkMetUnread
    walkMetUnread = bagsUnread
    if not ok or refused then return nil end
    return tallyResult(tally)
end

-- Unlike `oldestClause`, names the age however young it is.
function bank.ageWords(addon, oldestAt)
    if type(oldestAt) ~= "number" or type(addon.AgeSinceText) ~= "function" then return nil end
    local age = addon:AgeSinceText(oldestAt, STILL_AGE)
    if type(age) ~= "string" then return nil end
    local words = BBB.FormatLabel("BAG_OLDEST_PRICE", " · oldest price %s", age)
        :gsub(bagInk.leadingJoin(), "")
    return words
end

--- The bank's line, its parts, and when the text next changes. nil while the bank is shut, the bag
--- line is switched off, or no source is open. `parts.oldest` is the oldest figure's age in words.
function BBB:BankValueText()
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or not bank.open or not foot.split() then
        return nil
    end
    local readable, enabled = pcall(bagLineEnabled, self)
    if not (readable and enabled) then return nil end
    local ok, total, unpriced, counted, oldestAt, parts = pcall(bank.value, self)
    if not ok or type(total) ~= "number" or total ~= total or type(unpriced) ~= "number"
        or type(counted) ~= "number" or type(parts) ~= "table" or counted < 1 then
        return nil
    end
    if unpriced >= counted then
        local none
        if counted == 1 then
            none = BBB.FormatLabel("BAG_NONE_PRICED_ONE", "no price for %d item", counted)
        else
            none = BBB.FormatLabel("BAG_NONE_PRICED_MANY", "no prices for %d items", counted)
        end
        return BBB.FormatLabel("BAG_BANK_TOTAL_LABEL", "BootyBayBroker · bank value: %s",
            bagInk.note(none))
    end
    if type(self.FormatMoneyIcons) ~= "function" then return nil end
    local money = self:FormatMoneyIcons(total)
    if not money then return nil end
    local drawn = BBB.FormatLabel("BAG_BANK_TOTAL_LABEL", "BootyBayBroker · bank value: %s",
        bagInk.figure(money))
    local count
    if unpriced == 1 then
        count = BBB.FormatLabel("BAG_UNPRICED_ONE", " (%d item unpriced)", unpriced)
    elseif unpriced > 1 then
        count = BBB.FormatLabel("BAG_UNPRICED_MANY", " (%d items unpriced)", unpriced)
    end
    if count then
        local gap, words = count:match("^(%s*)(.-)$")
        drawn = drawn .. gap .. bagInk.note(words)
    end
    local okAge, clause = pcall(oldestClause, self, oldestAt)
    if okAge and type(clause) == "string" then
        local gap, words = clause:match("^(%s*)(.-)$")
        drawn = drawn .. gap .. bagInk.note(words)
    end
    local okWords, words = pcall(bank.ageWords, self, oldestAt)
    parts.oldest = okWords and words or nil
    local okNext, ageAt = pcall(oldestClauseChangesAt, self, oldestAt)
    return drawn, parts, okNext and ageAt or nil
end

function bank.host()
    local host = rawget(_G, "BankFrame")
    if type(host) ~= "table" or not BBB.OnScreen(host, false) then return nil end
    return host
end

function bank.build()
    if bank.frame ~= nil then return bank.frame or nil end
    bank.frame = false
    local create = rawget(_G, "CreateFrame")
    if type(create) ~= "function" then return nil end
    local ok, frame = pcall(create, "Frame", nil, rawget(_G, "UIParent"))
    if not ok or type(frame) ~= "table" then return nil end
    showRegion(frame, false)
    if type(frame.CreateFontString) ~= "function" then return nil end
    local okFs, fs = pcall(frame.CreateFontString, frame, nil, "ARTWORK", "GameFontNormalSmall")
    if not okFs or type(fs) ~= "table" then return nil end
    if type(fs.SetPoint) == "function" then pcall(fs.SetPoint, fs, "CENTER", frame, "CENTER", 0, 0) end
    if type(fs.SetJustifyH) == "function" then pcall(fs.SetJustifyH, fs, "RIGHT") end
    if type(fs.SetWordWrap) == "function" then pcall(fs.SetWordWrap, fs, false) end
    frame.text = fs
    -- Motion only: a click falls through to what is under the line.
    if type(frame.SetScript) == "function" and type(frame.EnableMouse) == "function" then
        pcall(frame.SetScript, frame, "OnEnter", function(self) pcall(bank.fillParts, self) end)
        pcall(frame.SetScript, frame, "OnLeave", function(self) pcall(foot.hideTip, self) end)
        pcall(frame.EnableMouse, frame, true)
        if type(frame.SetMouseClickEnabled) == "function" then
            pcall(frame.SetMouseClickEnabled, frame, false)
        end
    end
    bank.frame = frame
    return frame
end

function bank.fillParts(owner)
    local parts = bank.parts
    if not parts or type(BBB.FormatMoneyIcons) ~= "function" then return end
    local auction = BBB:FormatMoneyIcons(parts.auction)
    local vendor = BBB:FormatMoneyIcons(parts.vendor)
    if not auction or not vendor then return end
    local tip = foot.openTip(owner, "ANCHOR_BOTTOM")
    if not tip then return end
    BBB.UI.TooltipLine(tip, "title", BBB.LocaleLabel("BAG_BANK_HOVER_TITLE", "Bank value"))
    BBB.UI.TooltipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_AUCTION", "Auction house"), auction)
    BBB.UI.TooltipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_VENDOR", "Vendor"), vendor)
    foot.disenchantLine(tip, parts)
    if type(parts.oldest) == "string" and (parts.auction > 0 or (parts.disenchant or 0) > 0) then
        BBB.UI.TooltipLine(tip, "note", parts.oldest)
    end
    if parts.vendorOnly == 1 then
        BBB.UI.TooltipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_ONE",
            "%d item has no auction price here and is counted at vendor price.",
            parts.vendorOnly))
    elseif parts.vendorOnly > 1 then
        BBB.UI.TooltipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_MANY",
            "%d items have no auction price here and are counted at vendor price.",
            parts.vendorOnly))
    end
    pcall(tip.Show, tip)
    foot.tipOwner = owner
end

function bank.hide()
    if bank.due then bank.due.live = false end
    bank.due, bank.parts = nil, nil
    local frame = bank.frame
    if not frame then return end
    foot.hideTip(frame)
    showRegion(frame, false)
end

-- Unlike `measure`, zero and negative values are valid here.
function bank.edge(frame, method)
    if type(frame) ~= "table" or type(frame[method]) ~= "function" then return nil end
    local ok, value = pcall(frame[method], frame)
    value = ok and BBB.PlainValue(value) or nil
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
        return nil
    end
    return value
end

-- What already hangs from the window's bottom edge: Retail's Bank and Warband tabs, and the toggle
-- of our own dock.
function bank.obstacles(host)
    local out = {}
    local function add(frame)
        if type(frame) ~= "table" or not isShown(frame) then return end
        local left, right = bank.edge(frame, "GetLeft"), bank.edge(frame, "GetRight")
        local top, bottom = bank.edge(frame, "GetTop"), bank.edge(frame, "GetBottom")
        if left and right and top and bottom then
            out[#out + 1] = { left = left, right = right, top = top, bottom = bottom }
        end
    end
    local okTabs, tabs = pcall(function() return host.TabSystem end)
    if okTabs then add(tabs) end
    local kit = BBB.UI
    local dock = type(kit) == "table" and type(kit.DockById) == "function" and kit.DockById("bank")
    if type(dock) == "table" and type(dock.Toggle_) == "function" then
        local ok, toggle = pcall(dock.Toggle_, dock)
        if ok then add(toggle) end
    end
    return out
end

-- The bottom-right corner, else the bottom-left, where nothing is in the way; else below the lowest
-- obstacle, at the right.
function bank.spot(host, width, height)
    local left, right = bank.edge(host, "GetLeft"), bank.edge(host, "GetRight")
    local bottom = bank.edge(host, "GetBottom")
    if not (width and left and right and bottom) then return "TOPRIGHT", -bank.INSET, -bank.GAP end
    local obstacles = bank.obstacles(host)
    local top = bottom - bank.GAP
    local spots = { { "TOPRIGHT", -bank.INSET, right - bank.INSET - width },
        { "TOPLEFT", bank.INSET, left + bank.INSET } }
    for _, spot in ipairs(spots) do
        local from, to = spot[3], spot[3] + width
        local clear = true
        for _, o in ipairs(obstacles) do
            if from < o.right and to > o.left and top - height < o.top and top > o.bottom then
                clear = false
            end
        end
        if clear then return spot[1], spot[2], -bank.GAP end
    end
    local lowest = bottom
    for _, o in ipairs(obstacles) do
        if o.bottom < lowest then lowest = o.bottom end
    end
    return "TOPRIGHT", -bank.INSET, -(bottom - lowest + bank.GAP)
end

function bank.place(frame, host, text)
    if type(frame.SetParent) == "function" then pcall(frame.SetParent, frame, host) end
    if type(host.GetFrameLevel) == "function" and type(frame.SetFrameLevel) == "function" then
        local ok, level = pcall(host.GetFrameLevel, host)
        level = ok and tonumber(BBB.PlainValue(level)) or nil
        if level and level >= 0 and level < math.huge then
            pcall(frame.SetFrameLevel, frame, level + 2)
        end
    end
    setText(frame.text, text)
    local width = stringWidth(frame.text)
    -- The client's font can draw a line taller than the height it reports.
    local height = (measure(frame.text, "GetStringHeight") or FALLBACK_TEXT_HEIGHT) + 4
    if width then
        width = width + 2 * TEXT_PAD
        if type(frame.SetSize) == "function" then pcall(frame.SetSize, frame, width, height) end
    end
    local point, x, y = bank.spot(host, width, height)
    if type(frame.ClearAllPoints) == "function" then pcall(frame.ClearAllPoints, frame) end
    if type(frame.SetPoint) == "function" then
        pcall(frame.SetPoint, frame, point, host, "BOTTOM" .. point:sub(4), x, y)
    end
end

function bank.arm(ageAt)
    if bank.due then bank.due.live = false end
    bank.due = nil
    local deadline, openEnded
    if type(BBB.PriceSurfaceExpiresAt) == "function" then
        deadline, openEnded = BBB:PriceSurfaceExpiresAt()
    end
    if openEnded or type(deadline) ~= "number" or (type(ageAt) == "number" and ageAt < deadline) then
        deadline = ageAt
    end
    local now = type(BBB.ServerNow) == "function" and BBB:ServerNow() or nil
    if type(deadline) ~= "number" or type(now) ~= "number" then return end
    local delay = deadline - now
    -- A deadline already past must not cause a redraw on every frame.
    if delay ~= delay or delay <= 0 then delay = FALLBACK_TICK_SECONDS end
    local mine = { live = true }
    if BBB.ClientAfter(delay, function()
        if mine.live then pcall(bank.refresh) end
    end) then
        bank.due = mine
    end
end

function bank.refresh()
    if not bank.open then return bank.hide() end
    local host = bank.host()
    if not host then return bank.hide() end
    local frame = bank.build()
    if not (frame and frame.text) then return end
    local text, parts, ageAt = BBB:BankValueText()
    if not text then return bank.hide() end
    bank.parts = type(parts) == "table" and type(parts.auction) == "number"
        and type(parts.vendor) == "number" and type(parts.vendorOnly) == "number"
        and parts or nil
    bank.place(frame, host, text)
    showRegion(frame, true)
    if foot.tipIsOurs(frame) then
        if bank.parts then bank.fillParts(frame) else foot.hideTip(frame) end
    end
    bank.arm(ageAt)
end

-- On the next frame: the bank window shows after the event that opens it, and a burst of bag events
-- walks once.
function bank.queue()
    if bank.queued or not bank.open then return end
    bank.queued = BBB.ClientAfter(0, function()
        bank.queued = false
        pcall(bank.refresh)
    end) and true or false
end

-- `HookScript` chains, so each script is hooked once per window. One that raised is tried again at
-- the next open.
function bank.hook(host)
    if type(host) ~= "table" or type(host.HookScript) ~= "function" then return end
    local landed = bank.hooked[host] or {}
    bank.hooked[host] = landed
    if not landed.OnShow then
        landed.OnShow = pcall(host.HookScript, host, "OnShow", function() pcall(bank.queue) end) or nil
    end
    if not landed.OnHide then
        landed.OnHide = pcall(host.HookScript, host, "OnHide", function() pcall(bank.hide) end) or nil
    end
end

function bank.listen(on)
    local events = bank.events
    if not events then return end
    for _, event in ipairs(bank.EVENTS) do
        local method = on and events.RegisterEvent or events.UnregisterEvent
        if type(method) == "function" then pcall(method, events, event) end
    end
end

function bank.onEvent(_, event, _, loaded)
    if event == "BANKFRAME_OPENED" then
        bank.open = true
        bank.hook(rawget(_G, "BankFrame"))
        bank.listen(true)
        bank.queue()
    elseif event == "BANKFRAME_CLOSED" or event == "PLAYER_ENTERING_WORLD" then
        bank.open = false
        bank.listen(false)
        bank.hide()
    elseif event ~= "GET_ITEM_INFO_RECEIVED" or (bank.unread and loaded ~= false) then
        -- An item the client refused is no news: another walk would only ask for it again.
        bank.queue()
    end
end

-- A frame of its own, because Inventory.lua and Dashboard.lua hold the same events for their reads.
function bank.wire()
    if bank.events ~= nil or not foot.split() then return end
    bank.events = false
    local create = rawget(_G, "CreateFrame")
    if type(create) ~= "function" then return end
    local ok, events = pcall(create, "Frame")
    if not ok or type(events) ~= "table" or type(events.RegisterEvent) ~= "function"
        or type(events.SetScript) ~= "function" then
        return
    end
    bank.events = events
    pcall(events.SetScript, events, "OnEvent", function(...) pcall(bank.onEvent, ...) end)
    for _, event in ipairs({ "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "PLAYER_ENTERING_WORLD" }) do
        pcall(events.RegisterEvent, events, event)
    end
end

-- ── A bag addon in place of Blizzard's window ───────────────────────────────
-- nil until read; true when the client was asked to open the bags and no Blizzard window came up on
-- the screen; false once one is seen there. A toggle that just closed the window (`bagWindowHid`)
-- or an open the client refused says nothing.
local bagWindowReplaced = nil
local bagWindowHid = false

-- `IsShown` is the frame's own flag and stays true under a hidden parent.
local function isVisible(frame)
    if type(frame) ~= "table" then return false end
    if type(frame.IsVisible) ~= "function" then return isShown(frame) end
    local ok, visible = pcall(frame.IsVisible, frame)
    return ok and BBB.PlainValue(visible) and true or false
end

-- The client opens no bags while the interface is hidden, the game menu is open or Retail's own
-- gate refuses. Anything unreadable answers no.
local function bagsOpenable()
    if not isVisible(rawget(_G, "UIParent")) then return false end
    local menuOpen = rawget(_G, "IsOptionFrameOpen")
    if type(menuOpen) == "function" then
        local ok, open = pcall(menuOpen)
        if not ok or open then return false end
    end
    local gate = rawget(_G, "ContainerFrame_AllowedToOpenBags")
    if type(gate) == "function" then
        local ok, allowed = pcall(gate)
        if not ok or not allowed then return false end
    end
    return true
end

-- `asked` means that the client was just asked to open the bags.
local function readBagWindow(asked)
    local anchor = bagAnchor()
    if anchor and BBB.OnScreen(anchor, false) then
        bagWindowReplaced = false
    elseif (anchor or (asked and not bagWindowHid)) and bagsOpenable() then
        bagWindowReplaced = true
    end
    if asked then bagWindowHid = false end
end

--- True, false, or nil while unread.
function BBB:BagWindowReplaced()
    pcall(readBagWindow, false)
    return bagWindowReplaced
end

--- Why the line has nowhere to show, or nil where it does or that is not known yet.
function BBB:BagLineNoticeText()
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    local readable, enabled = pcall(bagLineEnabled, self)
    if not (readable and enabled) then return nil end
    pcall(readBagWindow, false)
    if bagWindowReplaced ~= true then return nil end
    return BBB.LocaleLabel("CMD_BAGS_NO_WINDOW",
        "Your bag addon replaces the game's bag window, so the bag value line has nowhere"
        .. " to show.")
end

function BBB:RefreshBagValue()
    if refresh then refresh(true) end
    if bank.open then bank.refresh() end
end

function BBB:BankValueOffered()
    return foot.split()
end

-- The player's own scan changed, which is neither a bag event nor a deadline. Redraws on the next
-- frame, once for a burst.
local snapshotRedrawPending = false

function BBB:OnScanSnapshotChanged()
    if not snapshotRedrawPending and line and bagAnchor() then
        snapshotRedrawPending = BBB.ClientAfter(0, function()
            snapshotRedrawPending = false
            refresh(true)
        end)
    end
    -- The marks and the bank's line use the same prices, with or without a bag line.
    requestMarks()
    bank.queue()
    -- The pinned item window also stays on screen, so it needs the same redraw.
    if type(BBB.RefreshPinnedItemWindow) == "function" then
        pcall(BBB.RefreshPinnedItemWindow, BBB)
    end
end

-- Blizzard repaints a window once its items have loaded, so a walk that met an unread vendor value
-- is run again after it.
local function afterItemsPainted()
    requestMarks()
    if not walkMetUnread or foot.recount or not line or not bagAnchor() then return end
    walkMetUnread = false
    foot.recount = BBB.ClientAfter(0, function()
        foot.recount = false
        refresh(true)
    end) and true or false
end

-- `HookScript` chains, so a second pass would run twice per show. Recorded only once in place, so a
-- hook that raised is tried again.
local hooked = {}

-- Locals: `function name()` would publish a global.
local onBagFrameShown, onBagFrameHidden

-- Blizzard's layout passes that undo the row at the foot. `true` marks those that have just set the
-- window's height.
local LAYOUT_METHODS = {
    -- Retail and WoW Forever: counts the currency row in the height, not ours.
    UpdateFrameSize = true,
    -- Retail and WoW Forever: puts the currency and money rows back at (8, 8).
    UpdateCurrencyFrames = false,
}
local LAYOUT_GLOBALS = {
    -- Classic: the backpack's height, with or without the currency strip.
    ManageBackpackTokenFrame = true,
    -- Every edition: fills a window, and on Classic sets the backpack's height.
    ContainerFrame_GenerateFrame = false,
}
local hookedGlobals = {}

local function afterLayout(host, fresh)
    if host == nil and grown and frameID(grown.host) == BACKPACK_BAG_ID then host = grown.host end
    relayout(host, fresh)
end

local function hookLayout(frame, landed)
    for method, fresh in pairs(LAYOUT_METHODS) do
        if not landed[method] and type(frame[method]) == "function" then
            landed[method] = pcall(_G.hooksecurefunc, frame, method, function(self)
                afterLayout(self, fresh)
            end) or nil
        end
    end
end

-- Run again at every addon load, because `ManageBackpackTokenFrame` arrives on demand.
hookLayoutGlobals = function()
    if type(_G.hooksecurefunc) ~= "function" then return end
    for name, fresh in pairs(LAYOUT_GLOBALS) do
        if not hookedGlobals[name] and type(_G[name]) == "function" then
            hookedGlobals[name] = pcall(_G.hooksecurefunc, name, function(host)
                afterLayout(host, fresh)
                -- The client shows a window before it anchors it, so a first open reads as off the
                -- screen. It is anchored now, so read it again.
                if name == "ContainerFrame_GenerateFrame" and readOffScreen then
                    pcall(readBagWindow, false)
                    refresh()
                end
            end) or nil
        end
    end
end

local function hookAnchor(frame)
    if type(frame) ~= "table" then return end
    local landed = hooked[frame]
    if not landed then
        landed = {}
        hooked[frame] = landed
    end
    if type(frame.HookScript) == "function" then
        if not landed.OnShow then
            landed.OnShow = pcall(frame.HookScript, frame, "OnShow", onBagFrameShown) or nil
        end
        if not landed.OnHide then
            landed.OnHide = pcall(frame.HookScript, frame, "OnHide", onBagFrameHidden) or nil
        end
    end
    if type(_G.hooksecurefunc) == "function" then
        hookLayout(frame, landed)
        -- Blizzard repaints the item buttons here, so the marks follow it.
        if not landed.UpdateItems and type(frame.UpdateItems) == "function"
            and type(BBB.RequestBagMarks) == "function" then
            landed.UpdateItems = pcall(_G.hooksecurefunc, frame, "UpdateItems",
                afterItemsPainted) or nil
        end
    end
end

-- A bag addon may have replaced any of these; a post-hook on its replacement still follows the key
-- press.
local BAG_OPENERS = { "OpenAllBags", "ToggleAllBags", "OpenBackpack", "ToggleBackpack" }

local function afterBagsAsked()
    pcall(readBagWindow, true)
end

local function hookBagOpeners()
    if type(_G.hooksecurefunc) ~= "function" then return end
    for _, name in ipairs(BAG_OPENERS) do
        if not hookedGlobals[name] and type(_G[name]) == "function" then
            hookedGlobals[name] = pcall(_G.hooksecurefunc, name, afterBagsAsked) or nil
        end
    end
end

local function hookBagFrames()
    for _, frame in ipairs(anchorCandidates()) do hookAnchor(frame) end
    hookLayoutGlobals()
    hookBagOpeners()
end

-- The line is built here, so a client that never opens its bags carries no frame of ours.
onBagFrameShown = function()
    -- A frame missing at `InitBags` would otherwise stay unhooked for the session.
    hookBagFrames()
    pcall(readBagWindow, false)
    ensureLine()
    refresh()
end

onBagFrameHidden = function()
    bagWindowHid = true
    -- The line may have to move to another bag window that is still open.
    if line then refresh() else requestMarks() end
end

function BBB:InitBags()
    -- Disabling and enabling the addon runs this again.
    if self._bagsInited then return end
    self._bagsInited = true
    -- All of them: Retail switches between the merged bag and the pool without a reload, and on
    -- Classic any pooled frame can hold any bag.
    hookBagFrames()
    bank.wire()
    if foot.split() and type(self.OnPreferenceChanged) == "function" then
        self:OnPreferenceChanged(function(id)
            if id == "bags.highlight" or id == "bags.highlight.profiles" then
                foot.sync()
                requestMarks()
            end
        end)
    end
    -- With the bags already open no `OnShow` is coming.
    if bagAnchor() then onBagFrameShown() end
end
