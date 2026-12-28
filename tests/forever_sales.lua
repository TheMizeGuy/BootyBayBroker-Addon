-- Run from the repository root with Lua 5.1 or later.
Enum = { AuctionHouseNotification = { AuctionSold = 1 } }
local constants = {}
assert(loadfile("BootyBayBroker/Constants.lua"))("BBB", constants)

local function check(game, qty, unit, amount, net, listFirst, split, anonymous, remaining)
    local event, line
    local rows = {}
    local function row(count, price, status)
        return { auctionID = 42, itemKey = { itemID = 123 }, itemLink = "|h[Test]|h",
            quantity = count, buyoutAmount = price, status = status }
    end
    local b = {
        _seams = {},
        LettersWide = constants.LettersWide,
        ClipLetters = constants.ClipLetters,
        GetGameVersion = function() return game end,
        PlainValue = function(v) return v end,
        StoredBound = function(v) return v end,
        ServerNow = function() return 100000 end,
        GetCharacterKey = function() return "player" end,
        ClientAfter = function() return false end,
        FormatLabel = function(_, fmt, ...) return string.format(fmt, ...) end,
        Print = function(_, value) line = value end,
    }
    CreateFrame = function()
        return { SetScript = function(_, _, fn) event = fn end, RegisterEvent = function() end }
    end
    assert(loadfile("BootyBayBroker/OwnedAuctions.lua"))("BBB", b)
    b.ReadModernOwnedList = function() return rows, #rows, true end
    assert(loadfile("BootyBayBroker/SaleNotices.lua"))("BBB", b)
    event(nil, "AUCTION_HOUSE_SHOW")
    local listed = qty + (remaining or 0)
    rows = { row(listed, unit, 0) }
    assert(b.OwnedAuctionStackTotal(rows[1], listed) == listed * unit)
    event(nil, "OWNED_AUCTIONS_UPDATED")
    local function sold()
        local number = 42
        if anonymous then number = nil end
        event(nil, "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION", 1, "Test", number)
    end
    if not listFirst then sold() end
    rows = { row(qty, amount, 1) }
    if split then
        rows = { row(split, split * unit, 1), row(qty - split, amount - split * unit, 1) }
    end
    if remaining then rows[#rows + 1] = row(remaining, unit, 0) end
    event(nil, "OWNED_AUCTIONS_UPDATED")
    if listFirst then sold() end
    if not net then
        assert(not line and not b:SaleNoticesComing())
        return
    end
    local coming = assert(b:SaleNoticesComing())
    assert(coming.count == 1 and coming.copper == net, tostring(line))
    assert(coming.entries[1].unit == unit and coming.entries[1].qty == qty)
    assert(line == string.format("Sold %d Test at %s each, %s after the cut", qty, unit, net), line)
    for _, sale in ipairs(rows) do
        assert(b.OwnedAuctionStackTotal(sale, sale.quantity) == sale.quantity * unit)
    end
end

check("forever", 29, 1159, 33611, 31931)
check("forever", 20, 965, 19300, 18335, true)
check("forever", 20, 965, 19300, 18335, false, 7)
check("forever", 20, 965, 19300, 18335, false, nil, true)
check("forever", 20, 965, 19300, 18335, false, nil, false, 4)
check("forever", 20, 965, 19301, nil)
check("forever", 20, 965, 19313, nil, false, 7)
check("retail", 20, 965, 965, 18335)
print("Sale checks passed")
