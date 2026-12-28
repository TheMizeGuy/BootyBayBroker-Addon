-- Replay the buyer invoices that Mail.lua asks AHBuy.lua to claim.
local now, frame = 1000000, 0
local inbox, store, game
local b = {
    ActionKit = {}, _seams = {},
    GetGameVersion = function() return game end,
    GetPlayerName = function() return "Buyer" end,
    GetRealmKey = function() return "Realm" end,
    GlobalTable = function() return store end,
    ServerNow = function() return now end,
    StoredBound = function(v, fallback) return v or fallback end,
    ClientCall = function(fn, ...) if fn then return fn(...) end end,
    ClientCallAll = pcall,
    PlainValue = function(v) return v end,
}
function GetTime() return frame end
function GetInboxNumItems() return #inbox end
function GetInboxHeaderInfo(i)
    local m = inbox[i]
    return nil, nil, m.sender, m.subject, 0, 0, m.daysLeft
end
function GetInboxInvoiceInfo(i)
    local m = inbox[i]
    return m.invoiceType, m.itemName, nil, m.bid, m.count, 0, 0, nil, nil, nil, m.count, false
end
local constants = {}
assert(loadfile("BootyBayBroker/Constants.lua"))("BBB", constants)
b.InboxHeader = constants.InboxHeader
assert(loadfile("BootyBayBroker/Mail.lua"))("BBB", b)
assert(loadfile("BootyBayBroker/AHBuy.lua"))("BBB", b)

local function mail(count, bid, name)
    return { invoiceType = "buyer", itemName = name or "Ore", sender = "Auction House",
        subject = "Won: Ore (" .. count .. ")", count = count, bid = bid, daysLeft = 30 }
end

local function setup(...)
    frame, game, inbox = frame + 1, "forever", { ... }
    local booked = { itemName = "Ore", character = "Buyer", realmFaction = "Realm",
        at = now, count = 390, buyoutCopper = 454781 }
    store = { claims = { booked = { booked }, consumed = {} } }
    return booked
end

local function claimed(i) return b:AHBuyClaimsInvoice(inbox[i]) end
local a, c = mail(320, 373153), mail(70, 81628)
setup(a, c, mail(195, 85800, "Coal"))
assert(claimed(1) and claimed(2) and not claimed(3), "split purchase")
assert(#store.claims.booked == 0 and #store.claims.consumed == 2)
frame = frame + 1
assert(claimed(2) and claimed(1), "repeat sweep")
setup(c, a)
assert(claimed(1) and claimed(2), "reverse order")
setup(a)
assert(not claimed(1), "missing mail")
setup(a, mail(70, 81627))
assert(not claimed(1) and not claimed(2), "wrong total")
setup(a, mail(71, 81628))
assert(not claimed(1), "wrong quantity")
setup(a, c).character = "Other"
assert(not claimed(1), "other character")
setup(a, c).realmFaction = "Other"
assert(not claimed(1), "other market")
setup(a, c).at = now - 86400
assert(not claimed(1), "older purchase")
setup(a, c)
b.LedgerHoldsBuyerInvoice = function(_, invoice) return invoice.count == 70 end
assert(not claimed(1) and #store.claims.booked == 1, "already recorded mail")
b.LedgerHoldsBuyerInvoice = nil
setup(a, c)
store.claims.booked[2] = { itemName = "Ore", character = "Buyer", realmFaction = "Realm",
    at = now, count = 70, buyoutCopper = 81628 }
assert(not claimed(1) and claimed(2), "exact purchase takes precedence")
setup(a, c, mail(1, 1000))
assert(not claimed(1), "ambiguous group")
setup(a, mail(35, 40814), mail(35, 40814))
assert(claimed(2) and claimed(3) and claimed(1), "identical parts")
frame = frame + 1
assert(claimed(3) and claimed(1) and claimed(2), "repeat identical parts")
setup(a, c)
assert(not b:AHBuyClaimsInvoice({ invoiceType = "seller", itemName = a.itemName,
    count = a.count, bid = a.bid, sender = a.sender, subject = a.subject, daysLeft = 30 }))
assert(#store.claims.booked == 1 and #store.claims.consumed == 0)
setup(a, c)
game = "retail"
assert(not claimed(1), "Retail")
setup(mail(390, 454781))
assert(claimed(1), "single invoice")

-- Only the unrelated coal invoice should reach the ledger.
setup(a, c, mail(195, 85800, "Coal"))
GetServerTime = b.ServerNow
b.GetCharacterKey = b.GetPlayerName
b.GetUploadRealmName = b.GetRealmKey
b.EnsureCharacterEntry = function() return {} end
b.LedgerObservationSeen = function() return false end
local recorded = {}
function b:RecordLedgerObservation(kind, details)
    recorded[#recorded + 1] = details.itemName
    return true
end
b:CaptureMailGold()
assert(#store.claims.booked == 0 and #store.claims.consumed == 2)
assert(#recorded == 1 and recorded[1] == "Coal")
print("Purchase checks passed")
