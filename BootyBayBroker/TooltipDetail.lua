-- TooltipDetail.lua — Retail and WoW Forever (`_Mainline.toc` alone lists it): the rows the long form,
-- a held Shift, adds under an item tooltip's prices. The block hands it every figure (Tooltip.lua's
-- `fill`), so it names no price reader; a cost to make is the crafting quote's.
local _, BBB = ...

local D = {
    -- The last item's cost and its oldest price, kept for a second of refills.
    cost = { id = nil, at = nil, copper = nil, stamp = nil },
}

local function callable(value) return type(value) == "function" end

local function label(key, fallback) return BBB.LocaleLabel(key, fallback) end

-- One of the addon's own answers, or nothing where it has none or it raised.
local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

local function whole(value)
    return type(value) == "number" and value == value and value >= 1 and value < 2 ^ 53
        and math.floor(value) or nil
end

-- ── The two ways to sell the stack ──────────────────────────────────────────

-- What a vendor pays is there to be compared: with no auction sum beside it, it would speak for the
-- vendor where the word says "Auction it", or repeat the game's own Sell Price line.
function D.sums(write, fill)
    if fill.bag == nil then return end
    local auction, vendor = fill.ways()
    if auction == nil then return end
    write.figure(label("TOOLTIP_DETAIL_AUCTION", "auction, after the cut"), auction,
        vendor ~= nil and vendor > auction)
    if vendor then
        write.figure(label("TOOLTIP_DETAIL_VENDOR", "vendor"), vendor, auction >= vendor)
    end
end

-- ── What disenchanting gives ────────────────────────────────────────────────

-- First of all these rows: the block's own last one names the materials, dates the oldest of their
-- prices and says what they bring together.
function D.materials(write, fill)
    local made = fill.materials
    if type(made) ~= "table" then return end
    for _, part in ipairs(made.parts) do
        local amount = part.min == part.max and ("%d"):format(part.min)
            or BBB.FormatLabel("TOOLTIP_DETAIL_AMOUNT", "%d to %d", part.min, part.max)
        local text = ("%s, %s%s%d%%"):format(BBB:CraftReagentName({ itemId = part.itemId }), amount,
            BBB.JoinSeparator(), math.floor(part.chance + 0.5))
        if not write.figure(text, part.unit) then
            write.pair(text, label("TOOLTIP_VARIANT_UNPRICED", "no price"), true)
        end
    end
end

-- ── What it costs to make ───────────────────────────────────────────────────

-- The recipes that make `itemId`: the shipped book's on WoW Forever, on Retail the ones this character
-- knows; nil for none.
function D.makers(itemId)
    if ask("GetGameVersion") == "forever" then return ask("LevelingBookRecipesMaking", itemId), true end
    return ask("CraftMakersOf", itemId), false
end

-- The same in the shape the crafting page prices.
function D.recipes(itemId)
    local out = {}
    local makers, book = D.makers(itemId)
    if book then
        local side = ask("GetUploadFaction")
        for _, made in ipairs(makers or {}) do
            local r = made.recipe
            if not r.orphan and (r.side == nil or r.side == side) then
                local reagents = {}
                for i, need in ipairs(r.reagents) do reagents[i] = { itemId = need.item, qty = need.qty } end
                -- By its key the price finds what the player chose to make or buy on the Recipes page.
                out[#out + 1] = { reagents = reagents, outputItemId = itemId, outputQty = r.output.qty,
                    key = "s:" .. r.spell }
            end
        end
        return out
    end
    for _, known in ipairs(makers or {}) do
        out[#out + 1] = { reagents = known.reagents, outputItemId = itemId, outputQty = known.makes, key = known.key }
    end
    return out
end

-- The least one of `itemId` costs to make and when the oldest price behind it was read; nil where no
-- recipe makes it or none is wholly priced.
function D.costOf(itemId)
    local least, stamp
    for _, recipe in ipairs(D.recipes(itemId)) do
        local memo = BBB:CraftQuoteMemo(ask("CraftOverlayBasis"), nil, true)
        local sums = BBB:CraftRowMath(recipe, memo)
        local makes = whole(recipe.outputQty) or 1
        if type(sums.cost) == "number" and BBB:CraftQuotesUsable(memo) then
            local each = math.floor(sums.cost / makes + 0.5)
            if least == nil or each < least then
                local _, _, at = ask("CraftOldestText", { parts = sums.parts }, "bare")
                least, stamp = each, at
            end
        end
    end
    return whole(least), stamp
end

function D.toMake(write, itemId, fill)
    local held, clock = D.cost, rawget(_G, "GetTime")
    local now = callable(clock) and tonumber(clock()) or nil
    if held.id ~= itemId or now == nil or held.at == nil or now < held.at or now - held.at >= 1 then
        held.id, held.at, held.copper, held.stamp = itemId, now, nil, nil
        local ok, copper, stamp = pcall(D.costOf, itemId)
        if ok then held.copper, held.stamp = copper, stamp end
    end
    local money = held.copper and BBB:FormatMoneyIcons(held.copper)
    if type(money) ~= "string" then return end
    write.note(BBB.FormatLabel("TOOLTIP_DETAIL_COST", "costs %s each to make", money) .. fill.older(held.stamp))
end

-- ── What you paid ───────────────────────────────────────────────────────────

-- An item that comes in versions has none: the Ledger's rows name the item, not the version.
function D.paid(write, itemId)
    local deals = BBB.MarketDeals
    if type(deals) ~= "table" or not callable(deals.versionsDiffer) or deals.versionsDiffer(BBB, itemId) then
        return
    end
    local copper = whole(ask("LedgerPaidEach", itemId))
    if copper then write.figure(label("TOOLTIP_DETAIL_PAID", "you paid, each"), copper) end
end

-- Whether the long form can add a row to this hover, which is then built again as its key goes down
-- and up.
function D.adds(itemId, fill)
    return fill.bag ~= nil or fill.materials ~= nil or ask("LedgerHolds", itemId) == true
        or (D.makers(itemId)) ~= nil
end

local function detailRows(_, itemId, write, fill)
    if ask("TooltipSellShown") ~= true then return end
    if D.adds(itemId, fill) then write.foldsOut() end
    if not fill.long then return end
    D.materials(write, fill)
    D.sums(write, fill)
    D.toMake(write, itemId, fill)
    D.paid(write, itemId)
end

if callable(BBB.RegisterTooltipRows) then BBB:RegisterTooltipRows(detailRows, "detail") end
