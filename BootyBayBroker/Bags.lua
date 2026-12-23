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
-- BBB:ValueItemCounts keeps one total, and there counts a bound copy as the line does
-- (`held`); every other client keeps the one total.

local _, BBB = ...

-- ── Bound and never-listable items ──────────────────────────────────────────
--
-- On Retail and WoW Forever a bound copy counts at what a vendor pays for it, or at its
-- disenchant value where that is known and higher (`held`); on the Classic editions the
-- TOTAL prices a bound copy of a listed item at what it would cost to buy (a substitution
-- value). The UNPRICED COUNT leaves out an item no source priced when every stack of it is
-- POSITIVELY known never to be listable:
--   * the slot says `isBound == true` (ContainerItemInfo, on every supported client); or
--   * its bind type binds every copy on arrival: OnAcquire (1), Quest (4), ToWoWAccount (7)
--     or ToBnetAccount (8), GetItemInfo's fourteenth return; or
--   * it is CONJURED (the client refuses to list it), read off the item's own tooltip line
--     ITEM_CONJURED, since no getter exists: C_TooltipInfo.GetBagItem where published, else
--     a private hidden GameTooltip. Once per item per session.
-- EVERY UNKNOWN FAILS TOWARD COUNTING: here hiding is the harmful direction. Not used: the
-- Questitem class (the houses list it), Warbound-until-equipped (9), and limited-duration
-- items (no fixed tooltip text).
local NEVER_LISTED_BINDS = { [1] = true, [4] = true, [7] = true, [8] = true }

-- Does this item's bind type rule out every listing? False for every unreadable answer.
-- C_Item first: WoW Forever ships no deprecation shims.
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

-- Item id -> true or false for the session (the flag belongs to the item); an unreadable
-- tooltip is not stored, and the table is bounded.
local conjuredMemo = {}
local conjuredMemoSize = 0
local MAX_CONJURED_MEMO = 4096
-- No item tooltip is this long; a hooked NumLines claiming more is not walked further.
local MAX_TOOLTIP_LINES = 64
-- The private tooltip, named `^BootyBayBroker...` because GameTooltipTemplate names its
-- line strings after the frame. nil until needed; false once building it failed.
local SCAN_TOOLTIP_NAME = "BootyBayBrokerBagScanTooltip"
local scanTooltip = nil

-- A string that may be read, or nil: comparing a Patch 12 secret raises.
local function readableText(value)
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local ok, secret = pcall(isSecret, value)
        if not ok or secret then return nil end
    end
    if type(value) ~= "string" then return nil end
    return value
end

-- Is `marker` among `texts(i)` for i in 1..count? True, false, or nil when line 1 (the
-- item's name) is not there to prove the tooltip was actually filled.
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

-- Line i's left text in a C_TooltipInfo data table.
local function dataLineText(lines, i)
    local line = rawget(lines, i)
    if type(line) ~= "table" then return nil end
    return rawget(line, "leftText")
end

-- Line i's left text on the private tooltip.
local function scanLineText(_, i)
    local fontString = rawget(_G, SCAN_TOOLTIP_NAME .. "TextLeft" .. i)
    if type(fontString) ~= "table" or type(fontString.GetText) ~= "function" then return nil end
    local ok, text = pcall(fontString.GetText, fontString)
    if not ok then return nil end
    return text
end

-- The private tooltip, built on first use, only where the client's own GameTooltip can
-- fill from a bag slot.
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

-- True, false, or nil (unreadable) for the item in (bag, slot).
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
    -- A counted row with no slot has no tooltip to read: unknown, so it counts.
    if type(bag) ~= "number" or type(slot) ~= "number" then return false end
    local answer = readConjured(bag, slot)
    if answer ~= nil and conjuredMemoSize < MAX_CONJURED_MEMO then
        conjuredMemo[itemId] = answer
        conjuredMemoSize = conjuredMemoSize + 1
    end
    return answer == true
end

-- Whether the client answered `value` as a secret: a nil is no answer, not a secret.
local function secretAnswer(value)
    return value ~= nil and BBB.PlainValue(value) == nil
end

-- Is this stack positively never listable? `memo` holds the item-level answer (bind type,
-- then the conjured line) for the walk in progress.
local function neverListable(isBound, itemId, memo, bag, slot)
    -- A bind flag or id the client answers as a secret reads as bound: nothing is offered
    -- for auction on a value nobody could read.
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

--- Is the stack in (bag, slot) POSITIVELY never listable? Published for the in-game menus:
--- the post list leaves out what the house would refuse. `memo` is the caller's per-walk
--- table; `bag` and `slot` may be nil for a counted row, which reads the bind type alone.
--- True only on a positive reading.
function BBB:SlotNeverListable(bag, slot, itemId, isBound, memo)
    local id = tonumber(itemId)
    if not id then return false end
    if type(memo) ~= "table" then memo = {} end
    local ok, answer = pcall(neverListable, isBound, id, memo, bag, slot)
    return ok and answer == true
end

-- Ceilings on what the CLIENT may claim, several times clear of any real limit:
-- NUM_BAG_SLOTS and friends are writable globals, and `for i = 1, 1e9` on the path the
-- player reaches by pressing B is a frozen client.
local MAX_CONTAINER_SLOTS = 400
local MAX_STACK = 10000

-- Carried containers, through Containers.lua's bounded read. CARRIED ONLY: a total that
-- grew by the bank while the player stood at a banker would read as a bug.
local function bagsToScan()
    local containers = BBB.Containers
    if type(containers) == "table" and type(containers.carriedBags) == "function" then
        return containers.carriedBags()
    end
    return { 0, 1, 2, 3, 4 }
end

-- How many of this item the slot holds, or nil. NaN is tested BEFORE math.floor: the floor
-- of NaN is NaN, and every bound comparison would pass it.
local function stackOf(count)
    local n = tonumber(count)
    if not n or n ~= n then return nil end
    n = math.floor(n)
    if n < 1 or n > MAX_STACK then return nil end
    return n
end

-- What one of an item is worth is BBB:ItemUnitValue's (Bridge.lua): the arbitrated min
-- buyout above zero, else the delivered market value above zero, less a figure the
-- delivered row's own verdict leaves unsupported. Buyout first, as the tooltip leads; the
-- buyout arrives arbitrated between delivery and the player's sweep, so this surface and
-- the tooltip read one figure, and differ only where the tooltip shows a listing that
-- values nothing.

-- The largest count one VALUED ROW may carry: a row handed to ValueItemCounts can be a
-- total (a bank's worth, an alt's snapshot), and a count multiplies a price.
local MAX_VALUED_COUNT = 10000000

-- An item id a valued row may carry: a positive whole number in the client's 32-bit id
-- space. A NaN key raises "table index is NaN" and would blank the whole total.
local MAX_VALUED_ITEM_ID = 2 ^ 31 - 1

local function valuedItemId(value)
    local id = tonumber(value)
    if not id or id ~= id or id < 1 or id > MAX_VALUED_ITEM_ID or id ~= math.floor(id) then
        return nil
    end
    return id
end

-- ── The valuation walk, published ───────────────────────────────────────────
--
-- The bag line's total and the in-game menus' held-item values are ONE computation: a
-- running tally fed one counted row at a time, by the bag walk slot by slot or by
-- BBB:ValueItemCounts from a list.

local function newTally(split, boundRule)
    return {
        -- The bag line's parts where the figure is split, else nil: `vendorUnit` is
        -- what a vendor pays per item (false while unread), `lacking` the items a
        -- listable stack of which no source prices, `added` those counted in a part.
        split = split and { auction = 0, vendor = 0, disenchant = 0, vendorUnit = {},
            lacking = {}, added = {}, addedItems = 0 } or nil,
        -- Where one total counts a bound copy as the bag line does (`held`): the items an
        -- unbound copy of which no source prices and could be listed.
        boundRule = boundRule or nil,
        lacking = boundRule and {} or nil, lackingItems = 0,
        -- Item id -> a bound copy's disenchant figure for the walk (false for none), made at
        -- the first one asked (`held.bound`).
        yields = nil,
        total = 0,
        -- One entry per id, 1 carried and 2 priced.
        carried = not split and {} or nil,
        carriedItems = 0, pricedItems = 0,
        -- Item id -> the item-level half of neverListable, asked once per item.
        bindMemo = {},
        deliveredOpen = nil, scanOpen = nil, peerOpen = nil,
        -- The oldest stamp among the priced figures, or nil.
        oldestAt = nil,
        -- The one quote every row is read into (ItemUnitValue's `into`): no row's quote
        -- is kept past tallyRow.
        quote = {},
    }
end

-- When the figure ItemUnitValue valued an item at was read (Bridge.lua QuoteFigureStamp:
-- the market value's own stamp where that is the figure, else the leading figure's, an
-- undated delivery by its fetch). nil when unstateable.
local function figureStamp(addon, basis, quote)
    if type(addon.QuoteFigureStamp) ~= "function" then return nil end
    local ok, at = pcall(addon.QuoteFigureStamp, addon, quote, basis)
    if not ok then return nil end
    return at
end

-- What a vendor pays for one of the stack (VendorHistory.lua, resolved at call time; the
-- slot's own `link` and `noValue` where there are any), or nil while the client has not cached
-- the item.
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
--
-- On Retail and WoW Forever a copy the slot flags bound counts at what a vendor pays for
-- it, never at an auction figure, or at what disenchanting it brings where the character
-- holding it knows Disenchant and the materials are worth strictly more.
local held = {}

-- Whether a bound copy counts at vendor or disenchant value: where the bag line splits.
function held.rule(addon) return type(addon.BagHighlightVerdict) == "function" end

-- Whether the character playing knows Disenchant (DestroyAdapter.lua, resolved at call time).
function held.selfDisenchants(addon)
    local known = addon.DisenchantKnownState
    if type(known) ~= "function" then return false end
    local ok, state = pcall(known, addon)
    return ok and state == "known"
end

-- Whether the client says it is in combat; an unreadable answer is not.
function held.inCombat()
    local lockdown = _G.InCombatLockdown
    if type(lockdown) ~= "function" then return false end
    local ok, answer = pcall(lockdown)
    return ok and BBB.PlainValue(answer) == true
end

-- A closed source invalidates the entire walk, even mid-bracket.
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

-- The average of a bracket's materials (BBB:DisenchantAverage), one with no price adding
-- nothing. A tally reads each into its one scratch quote and ends where a source closed;
-- without one the contributing quotes come back, `partial` where a material had no price.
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

-- Keep the measured dungeon yield when the copy's facts are absent.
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

-- Whether the last split walk met a vendor value the client had not cached; Blizzard's
-- next paint pass then walks again (`afterItemsPainted`).
local walkMetUnread = false

-- One stack of the split figure, an exact partition: at its AUCTION figure where it can
-- be listed, a source prices it and that is no less than a vendor pays; else, for a stack
-- that can never be listed, at its DISENCHANT value where `held.bound` takes it; else at
-- what a VENDOR pays; else nowhere. A stack the client says no vendor buys, and an unread
-- vendor value, count as a vendor paying nothing. The oldest stamp is over the auction and
-- disenchant parts only. The vendor figure is the stack's own, so it is remembered by the
-- slot's link. A WoW Forever version priced at its item's figure (`fallback`) that a vendor
-- outbids has no price of its own here, and is counted with the stacks no source prices.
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
    if listable and priced and unit >= vendor then
        split.auction = split.auction + unit * count
        local at = figureStamp(addon, basis, quote)
        if at and (tally.oldestAt == nil or at < tally.oldestAt) then tally.oldestAt = at end
    else
        local copper, kind, at = vendor, "vendor", nil
        if not listable and isBound == true then
            copper, kind, at = held.bound(addon, tally, itemId, vendor, disenchants, link)
            if tally.pending then walkMetUnread = true end
            if tally.closed then return false end
        end
        if kind == "disenchant" then
            split.disenchant = split.disenchant + copper * count
            if at and (tally.oldestAt == nil or at < tally.oldestAt) then tally.oldestAt = at end
        elseif copper > 0 then
            split.vendor = split.vendor + copper * count
        else
            counted = false
        end
    end
    if listable and (not priced or (fallback and unit < vendor)) then
        split.lacking[countKey] = true
    end
    if counted and not split.added[countKey] then
        split.added[countKey] = true
        split.addedItems = split.addedItems + 1
    end
    return true
end

-- The WoW Forever price variant a stack's own link names for `itemId`, or nil: such a
-- stack is valued at its variant's figure wherever the delivery holds one.
local function stackPriceVariant(addon, itemId, link)
    local containers = addon.Containers
    local read = type(containers) == "table" and containers.PriceVariantOf or nil
    if not link or type(read) ~= "function" then return nil end
    local variant, linkId = read(link)
    if linkId == itemId then return variant end
    return nil
end

-- Add one counted row to the tally, or answer false when the WHOLE total must be refused.
-- The open sources are re-asked on every row and never held: EACH source open at the first
-- row must still be open, or a lapse mid-walk would mix delivered and scanned figures into
-- a total wrong about the bag. The unit is the distinct ITEM, never the row: six stacks of
-- one unlisted item are one unpriced item, and a price variant valued by its own figure is
-- an item of its own. An unpriced item is not carried when every stack is positively
-- never listable; a priced one always is. Where the tally counts a bound copy as the bag
-- line does (`boundRule`), a bound row counts at `held.bound`'s figure and never at its
-- auction one; `disenchants` says the holder knows Disenchant.
local function tallyRow(addon, tally, itemId, count, isBound, bag, slot, noValue, link,
                        disenchants)
    local variant = stackPriceVariant(addon, itemId, link)
    local unit, basis, quote = addon:ItemUnitValue(itemId, tally.quote, variant)
    -- What one seller asks for a version is no worth: it counts at the item's cheapest of any.
    if variant ~= nil and addon:QuoteOfOneSeller(quote) then
        unit, basis, quote = addon:ItemUnitValue(itemId, tally.quote)
    end
    if not held.accept(tally, quote) then return false end
    local countKey = quote.variantExact and itemId * 100000 + variant or itemId
    if tally.split then
        return tallySplit(addon, tally, itemId, count, isBound, bag, slot, noValue, link,
            unit, basis, quote, countKey, variant ~= nil and quote.variantExact ~= true,
            disenchants)
    end
    if tally.boundRule and isBound == true then
        local vendor = noValue ~= true and vendorUnit(addon, itemId, link, noValue) or 0
        local copper, _, at = held.bound(addon, tally, itemId, vendor, disenchants, link)
        if tally.closed then return false end
        if copper > 0 then
            tally.total = tally.total + copper * count
            if at and (tally.oldestAt == nil or at < tally.oldestAt) then tally.oldestAt = at end
            if not tally.carried[countKey] then
                tally.carried[countKey] = 1
                tally.carriedItems = tally.carriedItems + 1
            end
        end
        return true
    end
    -- A zero unit is no price either; counting it would add nothing yet take the item out
    -- of the unpriced count.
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
        if counts and tally.boundRule and not tally.lacking[countKey] then
            tally.lacking[countKey] = true
            tally.lackingItems = tally.lackingItems + 1
        end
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
-- (carried at vendor price for want of an auction one) where it did. Under `boundRule` an
-- item is unpriced where an unbound copy of it no source prices could be listed.
local function tallyResult(tally)
    local split = tally.split
    if not split then
        return tally.total,
            tally.boundRule and tally.lackingItems or tally.carriedItems - tally.pricedItems,
            tally.carriedItems, tally.oldestAt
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

-- Can this client value anything? A missing or clobbered accessor costs the figure,
-- never a raise out of a frame script.
local function canValue(addon)
    return type(addon.ItemUnitValue) == "function"
        and type(addon.GetPriceRow) == "function"
        and type(addon.FormatMoney) == "function"
end

--- Value rows `{ itemId, count, isBound?, disenchants?, bag?, slot?, link?, noValue? }`: answers
--- `total, unpriced, counted` (copper, distinct items no open source priced, distinct items
--- counted), or nil when no source is open or one that was open at the first row has
--- closed. A row may be a total up to MAX_VALUED_COUNT; `bag` and `slot` only identify a
--- conjured item. Where BBB:HeldCopyRule holds, a row with `isBound` true counts as
--- BBB:HeldCopyValue values it (`disenchants` true: the holder knows Disenchant). An
--- unreadable id or count is skipped. Total by construction (a raise answers nil), and the
--- bag line's own computation, so a menu cannot disagree with it.
function BBB:ValueItemCounts(counts)
    if type(counts) ~= "table" or not canValue(self) then return nil end
    local ok, total, unpriced, counted = pcall(function()
        local tally = newTally(nil, held.rule(self))
        for _, row in ipairs(counts) do
            if type(row) == "table" then
                local itemId = valuedItemId(row.itemId)
                local count = tonumber(row.count)
                if itemId and count and count == count then
                    count = math.floor(count)
                    if count >= 1 and count <= MAX_VALUED_COUNT then
                        if not tallyRow(self, tally, itemId, count, row.isBound,
                            row.bag, row.slot, row.noValue, row.isBound and row.link or nil,
                            row.disenchants == true) then
                            return nil
                        end
                    end
                end
            end
        end
        return tallyResult(tally)
    end)
    if not ok or type(total) ~= "number" then return nil end
    return total, unpriced, counted
end

--- Whether a bound copy counts at vendor or disenchant value on this client (Retail and WoW
--- Forever: where BagHighlight.lua loaded). Reads no price.
function BBB:HeldCopyRule()
    return held.rule(self)
end

--- What one held copy counts for. Where the rule is in force and isBound == true: the larger
--- of what a vendor pays and its disenchant value: copper (0 where neither), basis "vendor"
--- or "disenchant", oldest quote, pending item data, quote basis and contributing figures.
--- An unbound copy keeps BBB:ItemUnitValue(itemId)'s answers.
function BBB:HeldCopyValue(itemId, isBound, disenchants, link, noValue)
    local id = valuedItemId(itemId)
    if id == nil then return nil end
    if isBound ~= true or not held.rule(self) then return self:ItemUnitValue(id) end
    local vendor = 0
    if noValue ~= true then vendor = vendorUnit(self, id, BBB.PlainValue(link), noValue) end
    local ok, copper, basis, _, quote, figure, figures, pending =
        pcall(held.bound, self, nil, id, vendor or 0, disenchants, link)
    if not ok then return nil end
    return copper, basis, quote, vendor == nil or pending == true, figure, figures
end

-- The whole carried total, unpriced items and carried items, or nil when no source is
-- open. A slot whose read finds no open source ends the walk in nil (the silence /bbb
-- status explains), so an unpriced item is one an open source does not price. A bag of
-- only what no house lists carries 0 items and draws no line. Split where the bag
-- highlight's model loaded (`tallySplit`), with the parts as a fifth answer.
local function carriedValue(addon)
    if not canValue(addon) then return nil end
    -- Containers.lua's slot reads, resolved at call time and type-tested.
    local containers = addon.Containers
    if type(containers) ~= "table" then return nil end
    local numSlots, slotItem = containers.numSlots, containers.slotItem
    if type(numSlots) ~= "function" or type(slotItem) ~= "function" then return nil end
    local rule = held.rule(addon)
    local tally = newTally(rule)
    local disenchants = rule and held.selfDisenchants(addon)
    walkMetUnread = false
    for _, bag in ipairs(bagsToScan()) do
        local slots = tonumber(BBB.PlainValue(numSlots(bag))) or 0
        if slots ~= slots or slots < 0 then slots = 0 end
        if slots > MAX_CONTAINER_SLOTS then slots = MAX_CONTAINER_SLOTS end
        for slot = 1, math.floor(slots) do
            local rawId, rawCount, isBound, noValue, link = slotItem(bag, slot)
            -- A slot whose id, count, bind flag or no-vendor flag the client answers as a
            -- secret adds to no figure.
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

-- Money renders through Bridge.lua's BBB:FormatMoneyIcons, never GetCoinTextureString,
-- which drops zero denominations.

-- Is the player's bag line switched on? A plain boolean, false for every unreadable
-- answer, through Bridge:ProfileTable for Tooltip.lua tooltipLineEnabled's reason (AceDB's
-- section read can raise); the call is contained. A boolean, so a failed pcall cannot hand
-- back a truthy error object.
local function bagLineEnabled(addon)
    local preference = addon.ProfileTable and addon:ProfileTable("bags")
    if not preference then return false end
    return preference.enabled and true or false
end

-- The line's registers: the label in the font's gold, the money figure white, a count or
-- no-price sentence in the secondary grey.
local bagInk = {}

function bagInk.figure(text)
    return "|cffffffff" .. text .. "|r"
end

function bagInk.note(text)
    if type(BBB.PaletteText) == "function" then
        return BBB.PaletteText("token", "text.mid", "b9b4a8", text)
    end
    return "|cffb9b4a8" .. text .. "|r"
end

-- The pattern of a clause's leading join in this client's language (BBB.JoinSeparator: the
-- Russian face draws no middle dot), with the spaces around it.
function bagInk.leadingJoin()
    local mark = BBB.JoinSeparator():match("^%s*(.-)%s*$")
    return "^%s*" .. mark:gsub("%p", "%%%0") .. "%s*"
end

-- The same line for the row INSIDE the backpack: label, figure and unpriced count each on
-- a line of their own (`|n`), so a wrap never splits a money figure. `count` may ride the
-- figure's line instead (the short form): pass it as `sameLine`.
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

-- Past a day old, the oldest priced figure's age as the clause the line appends (" · oldest
-- price 5 d ago"), or nil. A younger total names none, so a delivery or sweep read today
-- adds no clause: WoW Forever's rows always age, and naming every age would be noise.
local OLDEST_PRICE_NAMED_AFTER_SECONDS = 86400
local STILL_AGE = { units = 2 }

-- The next instant the clause reads differently, or nil: when it first appears, else the
-- age's next whole hour (STILL_AGE names days and hours).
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

-- The clause, and the same clause broken between its words and the age for a stacked
-- form whose row is narrower than the clause ("oldest price|n2 d 5 h ago"; nil where a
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

-- The rendered line, or nil when there is nothing this client may say. A second return is
-- the stacked form for the row inside the backpack, a third (with an unpriced count) the
-- short form; the row takes the first that fits (footerForm); a fourth the instant the
-- oldest-price clause next reads differently; a fifth and sixth the oldest-price line the
-- stacked forms end on and its broken twin (nil where there is none to break); a seventh,
-- beside a split figure only, its parts `{ auction, vendor, disenchant, vendorOnly, oldest }`:
-- the money parts sum to the figure, and `oldest` is the oldest-price words the line ends
-- on, nil where it names none. Total by construction: this runs from frame scripts with
-- errors hidden, so the pcall is what makes it safe anywhere.
-- The only entry point this file publishes for a figure; the frame plumbing is file-local.
function BBB:BagValueText()
    -- KILL SWITCH, read at call time; it grants nothing. Constants.lua loads first, so an
    -- addon without it returns here before any other cross-file call.
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    -- The player's switch, resolved inside one containment; unreadable fails closed.
    local readable, enabled = pcall(bagLineEnabled, self)
    if not (readable and enabled) then return nil end
    -- No open source, no line: /bbb status explains a closed window.
    local ok, total, unpriced, carried, oldestAt, parts = pcall(carriedValue, self)
    if not ok or type(total) ~= "number" or total ~= total then return nil end
    if type(unpriced) ~= "number" or type(carried) ~= "number" then return nil end
    -- Nothing carried, nothing to say.
    if carried < 1 then return nil end
    -- A SOURCE IS OPEN AND PRICES NONE OF THIS: the line names the count instead of a
    -- figure (a zero figure would be a claim about the market). Counted in both forms,
    -- since `carried` counts only what a house could list.
    if unpriced >= carried then
        local none
        if carried == 1 then
            none = BBB.FormatLabel("BAG_NONE_PRICED_ONE", "no price for %d item", carried)
        else
            none = BBB.FormatLabel("BAG_NONE_PRICED_MANY", "no prices for %d items", carried)
        end
        -- Grey, not the figure's white: it stands where a value would and is not one.
        none = bagInk.note(none)
        return BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBayBroker · bag value: %s", none),
            stackedLine(none)
    end
    -- A clobbered FormatMoneyIcons must cost the line, not raise mid-decorate.
    if type(self.FormatMoneyIcons) ~= "function" then return nil end
    local text = self:FormatMoneyIcons(total)
    if not text then return nil end
    text = bagInk.figure(text)
    local line = BBB.FormatLabel("BAG_TOTAL_LABEL", "BootyBayBroker · bag value: %s", text)
    -- An incomplete subtotal says so, or one priced item beside twenty reads as the whole
    -- bag. Only an aggregate count, never names or ids.
    local count
    if unpriced == 1 then
        count = BBB.FormatLabel("BAG_UNPRICED_ONE", " (%d item unpriced)", unpriced)
    elseif unpriced > 1 then
        count = BBB.FormatLabel("BAG_UNPRICED_MANY", " (%d items unpriced)", unpriced)
    end
    -- The oldest figure's age ends the line, and has a line of its own in the stacked
    -- forms, its joining " · " dropped there. The fifth and sixth returns are that own
    -- line and its broken twin, for the row's narrower forms (`place`).
    local ageSuffix, ageOwnLine, ageSplit = "", "", nil
    local okAge, clause, split = pcall(oldestClause, self, oldestAt)
    if okAge and type(clause) == "string" then
        local ageGap, ageWords = clause:match("^(%s*)(.-)$")
        ageSuffix = ageGap .. bagInk.note(ageWords)
        local own = ageWords:gsub(bagInk.leadingJoin(), "")
        ageOwnLine = "|n" .. bagInk.note(own)
        ageSplit = split
        -- The hover names the same age under the parts it qualifies.
        if type(parts) == "table" then parts.oldest = own end
    end
    local okNext, ageAt = pcall(oldestClauseChangesAt, self, oldestAt)
    if not okNext then ageAt = nil end
    if not count then
        return line .. ageSuffix, stackedLine(text) .. ageOwnLine, nil, ageAt, ageOwnLine,
            ageSplit, parts
    end
    -- The joining space stays outside the colour, keeping a translation's own spacing.
    local gap, words = count:match("^(%s*)(.-)$")
    line = line .. gap .. bagInk.note(words) .. ageSuffix
    local short = bagInk.note(BBB.FormatLabel("BAG_UNPRICED_SHORT", " · %d unpriced", unpriced))
    return line, stackedLine(text, bagInk.note(words)) .. ageOwnLine,
        stackedLine(text, nil, short) .. ageOwnLine, ageAt, ageOwnLine, ageSplit, parts
end

-- ── The line itself ─────────────────────────────────────────────────────────

-- CreateFrame publishes a named frame as a global, and run.lua's cross-suite frame sweep
-- tolerates only `^BootyBayBroker` and `^AuctionFrame[A-Z]`.
local FRAME_NAME = "BootyBayBrokerBagValue"

local line = nil     -- our frame, once built; nil while it has not been
local built = false  -- one build attempt per session, whatever its outcome
local refresh        -- forward declaration: the OnEvent script closes over it

-- Ask BagHighlight.lua to repaint its marks, where it loaded (Retail and WoW Forever).
local function requestMarks()
    local request = BBB.RequestBagMarks
    if type(request) == "function" then pcall(request, BBB) end
end
local hookLayoutGlobals  -- and so does its ADDON_LOADED arm (`onLineEvent`)

-- Pooled container frames to consider (Classic ships 13, Retail fewer), bounded because the
-- global is writable and bounds a loop.
local CONTAINER_FRAMES_DEFAULT = 13
local MAX_CONTAINER_FRAMES = 32

-- The fallback tick on a client with no C_Timer: coarse, only to retract a closed
-- window's line, and installed only while the line is shown.
local FALLBACK_TICK_SECONDS = 30

-- The ONE retraction pending: `{ deadline, live }`, nil once it ran. C_Timer.After cannot
-- be cancelled, so a redraw against the same or a later deadline keeps it, and a hide
-- stands it down (`live = false`) so the callback walks no bags.
local retraction = nil

-- The figure last walked and its instant (the frame clock and the server clock):
-- OpenAllBags shows several frames in one frame, so a show or hide in the SAME instant
-- re-anchors this figure instead of walking again. Anything that can change it walks.
local lastDraw = nil

-- What `place` last laid out (window, inside or beneath, every form): a walk that answers
-- the same words for the same window at the width the row was shaped for (`footWidth`)
-- lays nothing out again. Blizzard's own passes redo the row through hookLayout; any hide
-- forgets it.
local lastPlaced = nil

-- ── The row's tickbox and hover (Retail and WoW Forever) ────────────────────
--
-- Where the figure is split, the row INSIDE the window takes the pointer: hovering it
-- shows the two parts the walk produced, and a tickbox at its left end turns the bag
-- highlight on and off through the Settings registry's own cell. Never on the line hung
-- beneath a bag: that band holds the action bars, and a frame taking the mouse there
-- would take their clicks. A client that cannot build the box draws the row without it.
local foot = {
    -- The box's frame. Blizzard's own check art (UICheckButtonArtTemplate's) draws the
    -- box in about two thirds of it, so the art's clear margin is the gap to the text and
    -- the drawn box stays inside a one-line row. The frame is the window's child, not the
    -- row's: it is taller than a one-line row, and goes with the window all the same.
    BOX = 20,
    -- What the box takes from the text's width: its frame ends that far past the text's
    -- inset, so in the tightest row the drawn box stands on the money row's left edge.
    ROOM = 14,
    -- Each state's setter and its file.
    STATES = {
        { "SetNormalTexture", "Interface\\Buttons\\UI-CheckBox-Up" },
        { "SetPushedTexture", "Interface\\Buttons\\UI-CheckBox-Down" },
        { "SetHighlightTexture", "Interface\\Buttons\\UI-CheckBox-Highlight", "ADD" },
        { "SetCheckedTexture", "Interface\\Buttons\\UI-CheckBox-Check" },
    },
    -- The palette token and fallback channels of each tooltip role, for a client where
    -- the kit's writer (UI/Widgets.lua TooltipLine) did not load.
    INK = {
        title = { "tip.body", 1, 1, 1 }, line = { "tip.head", 1, 0.82, 0 },
        pair = { "text.mid", 0.73, 0.71, 0.66 }, note = { "text.low", 0.58, 0.56, 0.52 },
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

function foot.tipLine(tip, role, text, figure)
    if type(text) ~= "string" or text == "" then return end
    local kit = BBB.UI
    if type(kit) == "table" and type(kit.TooltipLine) == "function" then
        local ok, wrote = pcall(kit.TooltipLine, tip, role, text, figure)
        if ok and wrote then return end
    end
    local ink = foot.INK[role]
    local r, g, b = BBB.PaletteRGB("token", ink[1], ink[2], ink[3], ink[4])
    if figure and type(tip.AddDoubleLine) == "function" then
        pcall(tip.AddDoubleLine, tip, text, figure, r, g, b, 1, 1, 1)
    else
        pcall(tip.AddLine, tip, text, r, g, b, true)
    end
end

-- The shared tooltip, handed to `owner` and emptied, or nil where it cannot be filled.
function foot.openTip(owner, anchor)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
        or type(tip.AddLine) ~= "function" or type(tip.Show) ~= "function" then
        return nil
    end
    if not pcall(tip.SetOwner, tip, owner, anchor or "ANCHOR_LEFT") then return nil end
    return tip
end

-- Is the shared tooltip up and `owner`'s? The tooltip's own answer where it gives one:
-- another addon may have taken it since this file filled it.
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

-- Hide the tooltip where `owner` (either of our frames for nil) still holds it.
function foot.hideTip(owner)
    owner = owner or foot.tipOwner
    if not foot.tipIsOurs(owner) then return end
    foot.tipOwner = nil
    local tip = rawget(_G, "GameTooltip")
    if type(tip.Hide) == "function" then pcall(tip.Hide, tip) end
end

-- The hovers' third figure, where bound items counted at their disenchant value.
function foot.disenchantLine(tip, parts)
    if (tonumber(parts.disenchant) or 0) <= 0 then return end
    local figure = BBB:FormatMoneyIcons(parts.disenchant)
    if figure then
        foot.tipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_DISENCHANT", "Disenchant"), figure)
    end
end

-- The row's hover: what a click on it does over the parts of the figure on screen, as the walk
-- answered them; with nothing priced there are none, and the click is all it says.
function foot.fillParts(owner)
    local parts = type(BBB.FormatMoneyIcons) == "function" and foot.parts or nil
    local auction = parts and BBB:FormatMoneyIcons(parts.auction)
    local vendor = parts and BBB:FormatMoneyIcons(parts.vendor)
    local priced = auction and vendor
    if not priced and not foot.opens() then return end
    local tip = foot.openTip(owner)
    if not tip then return end
    -- The line under the pointer says it is the bag value, so the title says what a click does.
    foot.tipLine(tip, "title", foot.opens()
        and BBB.LocaleLabel("BAG_HOVER_OPEN", "Click: open Bag space")
        or BBB.LocaleLabel("BAG_HOVER_TITLE", "Bag value"))
    if priced then foot.partLines(tip, parts, auction, vendor) end
    pcall(tip.Show, tip)
    foot.tipOwner = owner
end

-- The row hover's figures and what they leave out.
function foot.partLines(tip, parts, auction, vendor)
    foot.tipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_AUCTION", "Auction house"), auction)
    foot.tipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_VENDOR", "Vendor"), vendor)
    foot.disenchantLine(tip, parts)
    if type(parts.oldest) == "string" then foot.tipLine(tip, "note", parts.oldest) end
    if parts.vendorOnly == 1 then
        foot.tipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_ONE",
            "%d item has no auction price here and is counted at vendor price.",
            parts.vendorOnly))
    elseif parts.vendorOnly > 1 then
        foot.tipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_MANY",
            "%d items have no auction price here and are counted at vendor price.",
            parts.vendorOnly))
    end
end

-- The tickbox's hover: what it does, the rule in force and its profile.
function foot.fillRule(owner)
    local tip = foot.openTip(owner)
    if not tip then return end
    foot.tipLine(tip, "title",
        BBB.LocaleLabel("BAG_HIGHLIGHT_TICK_TITLE", "Highlight items worth auctioning"))
    if type(BBB.BagHighlightRuleText) == "function" then
        foot.tipLine(tip, "line", BBB:BagHighlightRuleText())
    end
    local profile = type(BBB.BagHighlightProfile) == "function" and BBB:BagHighlightProfile()
    if type(profile) == "table" then
        foot.tipLine(tip, "pair", BBB.LocaleLabel("BAG_HIGHLIGHT_TICK_PROFILE", "Profile"),
            profile.name)
    end
    pcall(tip.Show, tip)
    foot.tipOwner = owner
end

-- The box shows the setting, never its own last click.
function foot.sync()
    local box = foot.button
    if not box then return end
    local on = type(BBB.BagHighlightEnabled) == "function" and BBB:BagHighlightEnabled()
    pcall(box.SetChecked, box, on == true)
end

-- The press: through the registry where it offers the switch, so the Settings page
-- hears it; the box then shows what was stored, so a refused write unticks itself.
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

-- The box, built on first need (`foot.anchor` hands it to the window).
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

-- Whether a click on the row opens the Bag space list (UI/BagSpaceFrame.lua, Retail and WoW
-- Forever); where it does not, the row lets it through to the window.
function foot.opens() return type(BBB.BagSpaceToggle) == "function" end

-- The left button let go over the row it was pressed on: the list shown, or hidden again. One
-- let go with an item on the cursor is the player's own business with that item.
function foot.open(button, upInside)
    if button ~= "LeftButton" or upInside == false or not foot.opens()
        or BBB.Containers.cursorHeld() then
        return
    end
    BBB.BagSpaceToggle()
end

-- Give the row inside a window its hover, its click and its box, or (`on` false) take them away.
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

-- The box in `host`, ending where the text's room begins (`inset` from the row's left
-- edge, and ROOM past it), `lift` above the row's own centre and one level over the row.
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

-- The box goes with the line: it is the window's child, so the line's own hide does not
-- take it.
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

-- Every frame this file will hook, in precedence order: retail's merged bag frame
-- first, then the pooled container frames by index.
local function anchorCandidates()
    local candidates = {}
    candidates[#candidates + 1] = _G.ContainerFrameCombinedBags
    for i = 1, containerFrameCount() do
        candidates[#candidates + 1] = _G["ContainerFrame" .. i]
    end
    return candidates
end

-- The backpack's bag id: a pooled frame holding it answers GetID() == 0 on every flavor
-- (ContainerFrame_GenerateFrame stamps the bag id onto the frame).
local BACKPACK_BAG_ID = 0

local function frameID(frame)
    if type(frame.GetID) ~= "function" then return nil end
    local ok, id = pcall(frame.GetID, frame)
    return ok and id or nil
end

-- Where the line belongs, and whether it sits INSIDE (true) or hangs beneath (false); nil
-- when no bag window is shown. Inside the window that shows the player's money: retail's
-- merged bag while shown, else the shown pooled frame holding the BACKPACK. Otherwise it
-- hangs beneath the LOWEST-INDEXED shown container frame (the bottom of Classic's stack).
-- Pooled, not bag-bound: Classic allocates frames by open order (ContainerFrame_GetOpenFrame),
-- so ContainerFrame1 is not "the backpack". Re-asked on every draw: the merged-bag setting
-- and the pool both change in a session.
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
--
-- The line sits INSIDE the window in a row of its own under the money row, and the window
-- grows by that row, the way the client grows it for the currency row:
--   * Mainline and Forever: a nine-slice panel whose foot is a stack anchored to the
--     BOTTOM edge (ContainerFrameTokenWatcherMixin:UpdateCurrencyFrames puts the currency
--     row at (8, 8) and the money row above it); the line takes the (8, 8) slot.
--   * Classic, TBC and MoP Classic: fixed art anchored to the TOP; ManageBackpackTokenFrame
--     makes the frame 22 taller and hangs BackpackTokenFrame's strip at (9, 0). The line
--     takes that shape exactly, and a currency strip moves up above it.
-- Every change is put back when the line goes off or moves, where it is still ours, and
-- redone after Blizzard's own layout passes through post-hooks (hookLayout), which leave
-- Blizzard's calls untainted. The room survives a close: Blizzard's column pass runs at
-- the next show before any hook, and must count the row. Unverified without a client: a
-- first open of a session is measured without the row and can overrun a full column by
-- one row until the client's next pass; calling that pass from here would taint it.

-- Mainline's foot (ContainerFrameTokenWatcherMixin:UpdateCurrencyFrames).
local PANEL_INSET_X = 8       -- the bottom row's left and right inset
local PANEL_INSET_BOTTOM = 8  -- and its distance from the bottom edge
local PANEL_ROW_GAP = 3       -- between two rows of that stack
local PANEL_TEXT_INSET = 4    -- the text's room inside the row, per side
local PANEL_TEXT_PAD = 2      -- and above and below it

-- Classic's strip (BackpackTokenFrame's art rows: 0-7 overlap and top trim, 8-21 the black
-- bar, 22-31 the bottom trim and shadow).
local STRIP_ART = "Interface\\ContainerFrame\\UI-Backpack-TokenFrame"
local STRIP_ART_WIDTH, STRIP_ART_HEIGHT = 256, 32
local STRIP_X = 9             -- BackpackTokenFrame's BOTTOMLEFT offset
local STRIP_WIDTH = 183       -- and its width
local STRIP_TOP = 8           -- art rows above the bar
local STRIP_BAR = 14          -- the bar's own height, the least it is drawn at
local STRIP_BOTTOM = 10       -- art rows below the bar
local STRIP_OVERLAP = 10      -- 32 - BACKPACK_TOKENFRAME_HEIGHT (22)
local STRIP_TEXT_INSET = 10   -- the text's room inside the bar, per side
-- Above and below: two, so the text stops where a currency strip above ends.
local STRIP_TEXT_PAD = 2

-- A figure that does not fit wraps rather than truncating: the tallest form's six lines
-- (brand, label, figure, unpriced count, and the oldest price's words and age) and one
-- more for a line that still wraps.
local FOOTER_MAX_LINES = 7
-- The forms the row picks from: one line, short, stacked, then short and stacked with the
-- label broken after the brand; then each of those four with the oldest price's age on a
-- line below its words.
local FOOTER_FORMS = 9
-- The margin a form's line must clear to be drawn unwrapped: the client's wrap and its
-- measured width can disagree by a rounding step.
local FOOTER_FIT_SLACK = 2
-- One line of GameFontNormalSmall, for a client that cannot measure the text.
local FALLBACK_TEXT_HEIGHT = 12

-- The frames stacked on a bag window's bottom edge (Mainline's money row; the currency row,
-- published as BackpackTokenFrame on both families). Only bottom-edge anchors move.
local BOTTOM_EDGE = { BOTTOM = true, BOTTOMLEFT = true, BOTTOMRIGHT = true }
local MAX_POINTS = 8

-- One measurement, or nil for anything not a usable size (missing method, raise, NaN,
-- infinity, non-positive, a secret).
local function measure(region, method)
    if type(region) ~= "table" or type(region[method]) ~= "function" then return nil end
    local ok, value = pcall(region[method], region)
    value = ok and tonumber(BBB.PlainValue(value)) or nil
    if not value or value ~= value or value <= 0 or value == math.huge then return nil end
    return value
end

-- A string's WHOLE width however it is bounded, or nil: a modern client answers
-- GetStringWidth with the CUT width of a bounded string. The kit's UI.TextWidth where
-- loaded, else the same two methods in the same order.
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

-- The window this file has grown and what it changed: `{ host, base, set, moved }`, where
-- `moved[frame][point] = { base, set }`. nil while no window is.
local grown = nil

-- Every anchor `region` holds, as the client answers them, or nil when it cannot say.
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
        -- An anchor the client hands back in secrets is one this file can neither read nor
        -- set again.
        if secretAnswer(point) or secretAnswer(relativeTo) or secretAnswer(relativePoint)
            or secretAnswer(x) or secretAnswer(y) then
            return nil
        end
        points[i] = { point = point, relativeTo = relativeTo,
            relativePoint = relativePoint or point, x = tonumber(x) or 0, y = tonumber(y) or 0 }
    end
    return points
end

-- Move every anchor `region` holds on `host`'s bottom edge `by` up, recording it in
-- `moved`; an anchor Blizzard moved since is a new base. The set is rewritten after
-- ClearAllPoints, since a second SetPoint is not a replacement on every client.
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

-- A list with no holes: Classic's backpack has no MoneyFrame key.
local function bottomRegions(host)
    local regions = {}
    local money, tokens = host.MoneyFrame, _G.BackpackTokenFrame
    if type(money) == "table" then regions[#regions + 1] = money end
    if type(tokens) == "table" and tokens ~= money then regions[#regions + 1] = tokens end
    return regions
end

-- Put back what `grown` changed, where it is still what this file set.
local function shrinkHost()
    local was = grown
    if not was then return end
    grown = nil
    if near(measure(was.host, "GetHeight"), was.set) then
        pcall(was.host.SetHeight, was.host, was.base)
    end
    for region in pairs(was.moved) do shiftRegion(was.host, region, 0, was.moved) end
end

-- Make `host` `pad` taller at its foot. `fresh` says Blizzard just set the height, so it
-- is the base; otherwise a height still equal to ours keeps its base.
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

-- The foot's shape: "panel" (Mainline's nine-slice, which grows) or "strip" (Classic art).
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

-- The strip's art in three slices, the bar stretched to the text; built on first need.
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

-- The wrapping string for inside, beside the hanging one (`buildLine`): no client call
-- puts a width back to "none" the same way everywhere.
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

-- Lay the line out inside `host`'s foot and grow the window. false when the window cannot
-- be measured or grown, and the caller hangs the line beneath it instead.
local function setText(fs, text)
    if type(fs) == "table" and type(fs.SetText) == "function" then pcall(fs.SetText, fs, text) end
end

-- A stacked or short form with its LABEL broken after the brand, for a row narrower than
-- the label (several translations are), at the first join every locale's BAG_TOTAL_LABEL
-- carries (BBB.JoinSeparator). nil for a one-line form or a label with no separator.
local function brandBroken(form)
    if type(form) ~= "string" then return nil end
    local label, rest = form:match("^(.-)|n(.+)$")
    if not label then return nil end
    local brand, name = label:match("^(.-)" .. BBB.JoinSeparator():gsub("%p", "%%%0") .. "(.+)$")
    if not brand or brand == "" then return nil end
    return brand .. "|n" .. name .. "|n" .. rest
end

-- The stacked forms with the oldest price's own line swapped for its broken twin, or nil.
local function ageBroken(form, own, split)
    if type(form) ~= "string" or type(split) ~= "string" or type(own) ~= "string"
        or own == "" or #form <= #own or form:sub(-#own) ~= own then
        return nil
    end
    return form:sub(1, #form - #own) .. split
end

-- Which form the row inside `host` draws: the first whose EVERY line fits unwrapped, each
-- measured with the hanging string (no width, so exactly its text). Re-asked on every
-- layout, since the client shows a backpack before sizing it. Where none fits, the stacked
-- form that wraps into the least height on the row's own string (the one-line form is
-- left out: it would wrap through the figure). Unmeasurable: stacked. A form that fits
-- answers its widest line too.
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

-- The width the text gets inside `host`'s foot, or nil where it cannot be measured.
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
    -- Recorded by every layout, Blizzard's passes included, since the form fits this width.
    frame.footWidth = textWidth
    -- The tickbox stands in the row's left margin where the form leaves it one, hard
    -- against the text, and the row reads as it does without a box. A form too wide for
    -- that is chosen again in the room beside the box, and drawn centred in that room.
    -- `gap` is how far the box stands from the text's own inset.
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
    -- Above the window's own children, so the strip's top trim draws over the currency
    -- strip's bottom one.
    if type(host.GetFrameLevel) == "function" and type(frame.SetFrameLevel) == "function" then
        local ok, level = pcall(host.GetFrameLevel, host)
        level = ok and tonumber(level) or nil
        if level and level >= 0 and level < math.huge then
            pcall(frame.SetFrameLevel, frame, level + 2)
        end
    end
    -- No clamp: it could only pull the row out of a window half off the screen.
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

-- Can `host` carry the row now? The pool re-deals frames between layouts.
local function footerHost(host)
    return host == _G.ContainerFrameCombinedBags or frameID(host) == BACKPACK_BAG_ID
end

-- Blizzard redid a window's layout: redo the row if it is the window the line is in.
local function relayout(host, fresh)
    if not (grown and grown.host == host and line) or not footerHost(host) then return end
    pcall(layoutFooter, line, host, fresh)
end

-- Stop the fallback tick (also when a draw switches to a real timer).
local function stopTick(frame)
    if type(frame) == "table" and type(frame.SetScript) == "function" then
        pcall(frame.SetScript, frame, "OnUpdate", nil)
    end
end

local function standDownRetraction()
    if retraction then retraction.live = false end
end

-- `bagsClosed` keeps the room at the foot for the next open; every other hide gives it
-- back.
local function hideLine(bagsClosed)
    -- Stand the retraction down, so a callback due after any hide walks no bags. The
    -- remembered figure goes too: after a hide nothing is re-anchored without a walk.
    standDownRetraction()
    lastDraw = nil
    lastPlaced = nil
    -- The hover goes with the figure it itemises, and the tickbox with the row.
    foot.parts = nil
    foot.hideTip()
    foot.conceal()
    if not bagsClosed then shrinkHost() end
    if not line then return end
    stopTick(line)
    if type(line.Hide) == "function" then pcall(line.Hide, line) end
end

-- The line's own events. A bag event always walks. ADDON_LOADED only re-runs the layout
-- hook sweep: on Classic, ManageBackpackTokenFrame lives in the on-demand Blizzard_TokenUI,
-- and an unhooked call after it loads would drop the line's row.
local function onLineEvent(_, event)
    if event == "ADDON_LOADED" then
        if hookLayoutGlobals then hookLayoutGlobals() end
        return
    end
    if refresh then refresh(true) end
end

-- Build the line once; nil, permanently, where the client cannot carry it. Cooperate or
-- stand down: the name is checked before creating (another addon may own it) and after
-- (CreateFrame must have published it); an unclaimed frame is hidden and dropped.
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
            -- Declares the hanging string one line: today it has no width and extends, but
            -- given one it truncates rather than growing a line under the bags. The string
            -- inside the backpack wraps (`footText`).
            if type(fs.SetWordWrap) == "function" then pcall(fs.SetWordWrap, fs, false) end
            frame.hangText = fs
            frame.text = fs
        end
    end
    -- BAG_UPDATE_DELAYED on the FRAME, never through AceEvent: Inventory.lua holds it with
    -- AceEvent, and a second addon-level registration would replace one of the two. Hidden
    -- frames still receive events, so a change with the bags shut costs one early-out.
    -- ADDON_LOADED too (`onLineEvent`).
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

-- Room around the text per side: ink can run past the measured box, and the clamp stops
-- the frame at the screen's edge.
local TEXT_PAD = 1

-- The line's frame, sized to its text so the screen clamp moves the whole line; centred,
-- which also hangs the text just below the bag's edge.
local function fitToText(frame)
    if type(frame.SetSize) ~= "function" then return end
    local width = stringWidth(frame.text)
    if not width then return end
    local height = measure(frame.text, "GetStringHeight") or 1
    pcall(frame.SetSize, frame, width + 2 * TEXT_PAD, height + 2 * TEXT_PAD)
end

-- Switch the frame to one of its two strings, and give that one the figure.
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

-- BENEATH a bag window, the fallback for one that is not the backpack's. The line is wider
-- than the bag and the default cluster sits at the screen's right edge, so the client's
-- own clamp keeps it on screen; it applies after Blizzard places and scales the bags,
-- where a position read in OnShow could be stale. The band below a bag window holds the
-- action bars on a default layout, which is why this is only the fallback.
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

-- Put the line where bagAnchor says: inside the foot, or beneath where the window cannot
-- take a row. Re-parented every draw, so it vanishes with its window even without OnHide.
-- Answers whether the row inside was laid out.
local function place(frame, anchor, inside, text, stacked, short, ageOwn, ageSplit)
    if inside then
        local fs = footText(frame)
        if fs then
            -- The forms the row picks from on every layout.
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

-- The fallback retraction with no C_Timer: a coarse OnUpdate tick, only on a SHOWN frame,
-- which the client stops dispatching when hidden.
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

-- Arm the withdrawal of the figure just drawn at the EARLIEST open deadline
-- (BBB:PriceSurfaceExpiresAt, each half through its own choke), because a window ends by
-- the clock, which fires no event. The callback recomputes, so waking early costs a redraw;
-- waking late would leave a closed source's figure on screen. An open-ended source has no
-- deadline and arms no poll. `ageAt`, when the oldest-price clause next reads
-- differently, is a deadline too: the only one on an open-ended surface, and never a
-- reason for the poll. ONE pending callback, reused by every redraw whose deadline is the
-- same or later; only an EARLIER deadline arms another and stands the old one down.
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
    -- Through BBB.ClientAfter. A deadline or clock the accessors could not answer is no
    -- delay, and a non-positive one means the window closed meanwhile: the tick takes it.
    if type(deadline) == "number" and type(now) == "number" then
        local delay = deadline - now
        -- NaN passes both comparisons below.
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

-- The two clocks a remembered figure is stamped with, or nil (then every trigger walks).
local function drawInstant()
    local frameTime = BBB.ClientCall(rawget(_G, "GetTime"))
    local serverNow = BBB.ServerNow and BBB:ServerNow() or nil
    if type(frameTime) ~= "number" or frameTime ~= frameTime
        or type(serverNow) ~= "number" then
        return nil
    end
    return frameTime, serverNow
end

-- The figure walked in THIS instant while the line is up (every form), or nil.
local function reusableText(frame)
    if not lastDraw or not isShown(frame) then return nil end
    local frameTime, serverNow = drawInstant()
    if frameTime == nil or frameTime ~= lastDraw.frameTime
        or serverNow ~= lastDraw.serverNow then
        return nil
    end
    return lastDraw.text, lastDraw.stacked, lastDraw.short, lastDraw.ageOwn, lastDraw.ageSplit
end

-- On Retail and WoW Forever, whether the window the line would sit in stands on the screen
-- (BBB.OnScreen): a bag addon may keep Blizzard's shown with no points, at a scale of nothing
-- or under a hidden parent. With the whole interface out of sight the line stays as it was.
local function anchorDrawn(anchor)
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if not ok or (version ~= "retail" and version ~= "forever") then return true end
    if not BBB.OnScreen(rawget(_G, "UIParent"), true) then return true end
    return BBB.OnScreen(anchor, false)
end

-- The last read found the window shown and off the screen.
local readOffScreen = false

-- Recompute and draw, or hide: the ONE render path, so the line is only ever what the
-- accessors answered a moment ago. `force` is every trigger that can change the figure; a
-- show or hide in the same instant re-anchors the last figure. `ensureLine` runs before
-- the walk, so a client with nowhere to draw walks nothing.
refresh = function(force)
    -- Whatever moves the line can move a mark; the marks do not need the line.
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
    -- A row that could not be laid out inside (hung beneath instead) is retried on the
    -- next draw, as is one whose window changed width with no layout pass of Blizzard's.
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
        -- A hover left open follows the figure, or goes where it has nothing left to say.
        foot.sync()
        if foot.tipIsOurs(frame) then
            if foot.parts or foot.opens() then foot.fillParts(frame) else foot.hideTip(frame) end
        end
        armRetraction(frame, ageAt)
    end
end

-- ── What the bank holds (Retail and WoW Forever) ────────────────────────────
--
-- The bag line's split walk over the character's own bank containers (Containers.lua
-- bankContainersToScan: never a Warband tab), one line hung under the bank window's bottom
-- edge (`bank.spot`), under the bag line's switch. It reads only the bank this character
-- has open, so nothing is added across characters or game versions. Its own frame, events
-- and deadline, so the bag line's draw state is never shared: the bank's containers answer
-- only between BANKFRAME_OPENED and BANKFRAME_CLOSED. Built only where the split loaded;
-- the Classic manifests get nothing. The line is the window's child, so a window another
-- addon keeps out of sight takes it along, and one off the screen is walked for nothing.
local bank = {
    -- The line's room under the window: its right edge in from the window's, and the gap.
    INSET = 8, GAP = 2,
    -- What the walk listens for while the bank is open, beside the open and close edges.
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

-- The split total over the open bank, as carriedValue answers it for the bags. The bag
-- line's unread flag is the bag walk's own, so it is put back as it was. A slot any of whose
-- reads is a secret adds to neither part and a container whose size is one adds nothing, so
-- one such answer never costs the rest of the bank its line.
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

-- The oldest auction figure's age as the hover names it, whatever its age: "oldest price
-- 12 m ago". nil where it cannot be said.
function bank.ageWords(addon, oldestAt)
    if type(oldestAt) ~= "number" or type(addon.AgeSinceText) ~= "function" then return nil end
    local age = addon:AgeSinceText(oldestAt, STILL_AGE)
    if type(age) ~= "string" then return nil end
    local words = BBB.FormatLabel("BAG_OLDEST_PRICE", " · oldest price %s", age)
        :gsub(bagInk.leadingJoin(), "")
    return words
end

--- What the open bank holds, priced as the bag line prices the bags: the line, its parts
--- `{ auction, vendor, disenchant, vendorOnly, oldest }` (the money parts sum to the figure,
--- `oldest` the oldest auction or disenchant figure's age in words, nil where none counted),
--- and the instant the line next reads differently. nil while the bank is shut, where the
--- bag line's switch or the kill switch is off, where no source is open or nothing there can
--- be valued, and on every client where the bag value is not split. Total by construction.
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

-- The bank window the line hangs under while it stands on the screen; nil otherwise.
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
    -- The pointer's motion only: a click falls through to whatever is under the line.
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

-- The hover: the figure's parts, the oldest auction or disenchant figure's age and what a
-- vendor carried for want of an auction figure.
function bank.fillParts(owner)
    local parts = bank.parts
    if not parts or type(BBB.FormatMoneyIcons) ~= "function" then return end
    local auction = BBB:FormatMoneyIcons(parts.auction)
    local vendor = BBB:FormatMoneyIcons(parts.vendor)
    if not auction or not vendor then return end
    local tip = foot.openTip(owner, "ANCHOR_BOTTOM")
    if not tip then return end
    foot.tipLine(tip, "title", BBB.LocaleLabel("BAG_BANK_HOVER_TITLE", "Bank value"))
    foot.tipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_AUCTION", "Auction house"), auction)
    foot.tipLine(tip, "pair", BBB.LocaleLabel("BAG_HOVER_VENDOR", "Vendor"), vendor)
    foot.disenchantLine(tip, parts)
    if type(parts.oldest) == "string" and (parts.auction > 0 or (parts.disenchant or 0) > 0) then
        foot.tipLine(tip, "note", parts.oldest)
    end
    if parts.vendorOnly == 1 then
        foot.tipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_ONE",
            "%d item has no auction price here and is counted at vendor price.",
            parts.vendorOnly))
    elseif parts.vendorOnly > 1 then
        foot.tipLine(tip, "note", BBB.FormatLabel("BAG_HOVER_VENDOR_ONLY_MANY",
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

-- One screen edge of a frame, or nil: any plain finite number, zero included.
function bank.edge(frame, method)
    if type(frame) ~= "table" or type(frame[method]) ~= "function" then return nil end
    local ok, value = pcall(frame[method], frame)
    value = ok and BBB.PlainValue(value) or nil
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
        return nil
    end
    return value
end

-- What hangs from the bank window's bottom edge where the line would go, as rectangles:
-- the window's own tab row (Retail's Bank and Warband tabs) and the toggle of our dock
-- beside the bank.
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

-- Under the window's bottom-right corner, else its bottom-left, wherever the line meets
-- nothing that hangs there; else under the lowest of those, at the right.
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
    -- Two units a side above and below: the client's face can draw a line taller than the
    -- height it reports.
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

-- The redraw at the figure's next deadline: a price window's close, or the instant the
-- oldest-price words read differently. One pending; a redraw stands the last one down.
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
    -- A deadline already past is a source the walk still drew: the coarse fallback, never a
    -- redraw a frame.
    if delay ~= delay or delay <= 0 then delay = FALLBACK_TICK_SECONDS end
    local mine = { live = true }
    if BBB.ClientAfter(delay, function()
        if mine.live then pcall(bank.refresh) end
    end) then
        bank.due = mine
    end
end

-- Walk the open bank and draw, or hide: the one render path.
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

-- A redraw on the next frame, coalesced: the bank window shows after the event that
-- opens it, and a burst of bag events walks once.
function bank.queue()
    if bank.queued or not bank.open then return end
    bank.queued = BBB.ClientAfter(0, function()
        bank.queued = false
        pcall(bank.refresh)
    end) and true or false
end

-- HookScript chains, so each script is hooked once per window, and one that raised is
-- tried again at the next open.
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

function bank.onEvent(_, event)
    if event == "BANKFRAME_OPENED" then
        bank.open = true
        bank.hook(rawget(_G, "BankFrame"))
        bank.listen(true)
        bank.queue()
    elseif event == "BANKFRAME_CLOSED" or event == "PLAYER_ENTERING_WORLD" then
        bank.open = false
        bank.listen(false)
        bank.hide()
    elseif event ~= "GET_ITEM_INFO_RECEIVED" or bank.unread then
        bank.queue()
    end
end

-- The bank's events, on a frame of this file's own: Inventory.lua and Dashboard.lua hold
-- the bank's edges for their own reads.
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
--
-- A bag addon opens a window of its own and keeps Blizzard's off the screen (never lets it
-- show, or holds it under a hidden parent), so the line has no window to sit in and the
-- player is told why. `bagWindowReplaced` is nil until read, true when the client was
-- asked to open the bags and no Blizzard bag window came up on screen, false once one is
-- seen there. Never a reading: a toggle that just CLOSED Blizzard's window (an OnHide
-- since the last reading, `bagWindowHid`), or an open the client refused.
local bagWindowReplaced = nil
local bagWindowHid = false

-- IsShown is the frame's own flag; a window under a hidden parent answers it and is on
-- nobody's screen.
local function isVisible(frame)
    if type(frame) ~= "table" then return false end
    if type(frame.IsVisible) ~= "function" then return isShown(frame) end
    local ok, visible = pcall(frame.IsVisible, frame)
    return ok and BBB.PlainValue(visible) and true or false
end

-- Could the client open a bag window now? A hidden interface opens none, nor does an
-- open game menu or Retail's own gate when it refuses; anything unreadable answers no.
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

-- One reading. `asked`: the client was just asked to open the bags.
local function readBagWindow(asked)
    local anchor = bagAnchor()
    if anchor and BBB.OnScreen(anchor, false) then
        bagWindowReplaced = false
    elseif (anchor or (asked and not bagWindowHid)) and bagsOpenable() then
        bagWindowReplaced = true
    end
    if asked then bagWindowHid = false end
end

--- Whether a bag addon keeps Blizzard's bag window off the screen: true, false, or nil while
--- unread (BagAddons.lua asks, for the Settings hovers).
function BBB:BagWindowReplaced()
    pcall(readBagWindow, false)
    return bagWindowReplaced
end

--- The sentence for /bbb bags and /bbb status while the line is switched on and a bag
--- addon keeps Blizzard's bag window off the screen, or nil (also while unread).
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

-- Redraw on demand, for /bbb bags (Core.lua) and the Settings switch. A trigger, not an
-- accessor: every path runs BagValueText, so it cannot produce a figure the gates refused.
function BBB:RefreshBagValue()
    if refresh then refresh(true) end
    if bank.open then bank.refresh() end
end

--- Whether this client draws the bank's worth under the bank window (the Settings hint).
function BBB:BankValueOffered()
    return foot.split()
end

-- The player's own sweep changed (Scanner.lua: the scan-fresh snapshot adopted, withdrawn
-- or re-keyed), which is neither a bag event nor a deadline. A trigger like
-- RefreshBagValue, deferred to the next frame and coalesced, and queued only while a bag
-- window is shown.
local snapshotRedrawPending = false

function BBB:OnScanSnapshotChanged()
    if not snapshotRedrawPending and line and bagAnchor() then
        snapshotRedrawPending = BBB.ClientAfter(0, function()
            snapshotRedrawPending = false
            refresh(true)
        end)
    end
    -- The marks stand on the same sources, with or without a line, and so does the bank's.
    requestMarks()
    bank.queue()
    -- The pinned item window is the other surface left standing (Tooltip.lua).
    if type(BBB.RefreshPinnedItemWindow) == "function" then
        pcall(BBB.RefreshPinnedItemWindow, BBB)
    end
end

-- Blizzard's paint pass over a window's item buttons. Its window runs it once the items
-- it shows have loaded, so a figure walked while a vendor value was unread is walked
-- again after it: once, on the next frame, and only then.
local function afterItemsPainted()
    requestMarks()
    if not walkMetUnread or foot.recount or not line or not bagAnchor() then return end
    walkMetUnread = false
    foot.recount = BBB.ClientAfter(0, function()
        foot.recount = false
        refresh(true)
    end) and true or false
end

-- Hooks landed, per frame and script. HookScript CHAINS, so a second pass would run twice
-- per show; keyed by the frame, recorded only once in place, so a raising hook is retried.
local hooked = {}

-- Forward-declared as locals: `function name()` would publish a global.
local onBagFrameShown, onBagFrameHidden

-- Blizzard's layout passes that would take back the row at the foot, post-hooked through
-- hooksecurefunc (untainted) and keyed like the scripts. `true` marks the passes that have
-- just SET the window's height.
local LAYOUT_METHODS = {
    -- Mainline's SetSize from CalculateHeight: the currency row counted, ours not.
    UpdateFrameSize = true,
    -- Mainline's currency and money rows re-anchored at (8, 8).
    UpdateCurrencyFrames = false,
}
local LAYOUT_GLOBALS = {
    -- Classic's backpack height, with or without the currency strip.
    ManageBackpackTokenFrame = true,
    -- Both families: a window filled; Classic sets the backpack's height in it.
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

-- Run at every bag window's show and every addon load (ManageBackpackTokenFrame arrives on
-- demand).
hookLayoutGlobals = function()
    if type(_G.hooksecurefunc) ~= "function" then return end
    for name, fresh in pairs(LAYOUT_GLOBALS) do
        if not hookedGlobals[name] and type(_G[name]) == "function" then
            hookedGlobals[name] = pcall(_G.hooksecurefunc, name, function(host)
                afterLayout(host, fresh)
                -- It shows a window before it anchors it, so a first open read it off the
                -- screen: laid out now, the window, the line and the marks are read again.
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
        -- Blizzard's own paint pass over a window's item buttons (Mainline's
        -- ContainerFrameMixin:UpdateItems): the marks follow it, where they are painted,
        -- and so does a figure walked before an item loaded (`afterItemsPainted`).
        if not landed.UpdateItems and type(frame.UpdateItems) == "function"
            and type(BBB.RequestBagMarks) == "function" then
            landed.UpdateItems = pcall(_G.hooksecurefunc, frame, "UpdateItems",
                afterItemsPainted) or nil
        end
    end
end

-- Blizzard's bag-open functions, each followed by a reading (readBagWindow), keyed like
-- the layout passes. Feature-detected one by one: a bag addon may have replaced any of
-- them, and a post-hook on its replacement still follows the press.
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

-- The bag window opened. The frame is built here, not at InitBags, so a client that never
-- opens its bags carries no named frame of ours.
onBagFrameShown = function()
    -- A second chance at the wiring, one idempotent sweep: a frame missing at InitBags would
    -- otherwise stay unhooked for the session.
    hookBagFrames()
    pcall(readBagWindow, false)
    ensureLine()
    refresh()
end

onBagFrameHidden = function()
    bagWindowHid = true
    -- Not ensureLine: a hide draws nothing. It still refreshes, since the line may move to
    -- a lower-indexed sibling still on screen.
    if line then refresh() else requestMarks() end
end

function BBB:InitBags()
    -- A disable/enable cycle can run this again; the per-frame guard makes it free.
    if self._bagsInited then return end
    self._bagsInited = true
    -- Every candidate is hooked: retail switches between the merged bag and the pool
    -- without a reload, and on Classic any pooled frame can hold a bag.
    hookBagFrames()
    bank.wire()
    -- The bag highlight's switch and rules, changed from the tickbox or the Settings
    -- page: the box shows the setting and the marks follow it.
    if foot.split() and type(self.OnPreferenceChanged) == "function" then
        self:OnPreferenceChanged(function(id)
            if id == "bags.highlight" or id == "bags.highlight.profiles" then
                foot.sync()
                requestMarks()
            end
        end)
    end
    -- Enabled mid-session with the bags already open: no OnShow is coming, and the
    -- player would see nothing until they closed and reopened them.
    if bagAnchor() then onBagFrameShown() end
end
