-- API.lua — the table other addons may use, on Retail and WoW Forever: one read-only global,
-- BootyBayBrokerAPI, documented in API.md. GetItemPrice answers one item's figure through
-- the quote every in-game surface reads (BBB:ItemUnitValue), with the source that said it
-- and its age; PricesReady says whether a nil now means no price; RegisterForPriceUpdate
-- calls a function, with nothing, when those answers may have changed; IsPlayerLocked
-- answers the item lock for one carried slot. Nothing here enumerates, raises, prints or
-- writes saved data.

local _, BBB = ...

-- The globals every published call reads, bound at load: replacing one, or setfenv on a
-- published call, reaches nothing behind the table. The client's own calls are asked
-- through BBB, so no function here holds or reads the global table.
local type, tonumber, rawget, rawequal = type, tonumber, rawget, rawequal
local pcall, xpcall, error, setmetatable = pcall, xpcall, error, setmetatable
local floor, min, huge = math.floor, math.min, math.huge
local find, match, remove = string.find, string.match, table.remove

-- The words a figure's source is named by. Stable: a caller may compare against them.
-- SOURCE_DELIVERED: the prices the desktop app delivers into the game.
-- SOURCE_SCAN: a reading of this realm's auction house taken in this client: the addon's own
-- scan, or another auction addon's whole-market scan it read.
local SOURCE_DELIVERED = "delivered"
local SOURCE_SCAN = "scan"

-- The bound Bridge.lua holds an item id to.
local MAX_ITEM_ID = 2 ^ 31

-- This call's word for a quote's provenance: `fromScan` tells the player's own sweep from
-- the delivery where both are continuous. Another player's scan has no word here.
local function sourceWord(source, fromScan)
    if source == "scan" or (source == "continuous" and fromScan) then return SOURCE_SCAN end
    if source == "delivered" or source == "continuous" then return SOURCE_DELIVERED end
    return nil
end

-- Whole seconds since `at`, or nil where the stamp or the clock cannot date it.
local function ageOf(at)
    if type(at) ~= "number" or at ~= at or at < 1 or at >= 2 ^ 53 or at ~= floor(at) then
        return nil
    end
    local now = BBB:ServerNow()
    if type(now) ~= "number" or now ~= now or at > now then return nil end
    return floor(now - at)
end

-- Whether a string is an item string that is the whole argument, or one whole item hyperlink
-- with or without its colour escape: Containers' readers find "item:" anywhere in a string.
local function wholeItemText(text)
    if find(text, "^item:%d+[%d:%-]*$") then return true end
    local body = match(text, "^|c%x%x%x%x%x%x%x%x(.*)$") or match(text, "^|cn[%w_]*:(.*)$") or text
    local closing = match(body, "^|Hitem:%d+[%d:%-]*|h%[.-%]|h(.*)$")
    return closing == "" or closing == "|r"
end

-- The item id an argument names, and the WoW Forever price variant a link names
-- (Containers.PriceVariantOf, the tooltip's own reader), or nil.
local function itemOf(item)
    item = BBB.PlainValue(item)
    if type(item) == "string" and find(item, "^%d+$") then item = tonumber(item) end
    if type(item) == "number" then
        if item >= 1 and item < MAX_ITEM_ID and item == floor(item) then return item end
        return nil
    end
    local containers = BBB.Containers
    if type(item) ~= "string" or type(containers) ~= "table"
        or type(containers.ParseItemLink) ~= "function" or not wholeItemText(item) then
        return nil
    end
    local id = containers.ParseItemLink(item)
    if type(id) ~= "number" then return nil end
    if type(containers.PriceVariantOf) == "function" then
        local variant, linkId = containers.PriceVariantOf(item)
        if variant ~= nil and linkId == id then return id, variant end
    end
    return id
end

-- The value rule's figure with another player's scan left out: `copper, source, stamp`.
-- Where a peer's figure leads the quote, ItemUnitValue's rule over the player's own
-- sources (the quote's own* fields); nil where those price nothing.
local function ownFigure(copper, basis, quote)
    if quote.fromPeer == true then
        local buyout = quote.ownBuyout
        if type(buyout) == "number" and buyout > 0 and quote.ownBuyoutUnsupported ~= true then
            local own = buyout
            if quote.ownBuyoutFarUnder == true then own = quote.ownBuyoutLevel end
            if own ~= nil then
                return own, sourceWord(quote.ownSource, quote.ownFromScan == true), quote.ownAsOf
            end
        end
        if quote.market ~= nil and quote.marketUnsupported ~= true then
            return quote.market, sourceWord(quote.marketSource, false), quote.marketAsOf
        end
        return nil
    end
    if basis == "market" then
        return copper, sourceWord(quote.marketSource, false), quote.marketAsOf
    end
    return copper, sourceWord(quote.source, quote.fromScan == true), quote.asOf
end

-- The quote each call reads into, refilled whole by every read: a caller pricing a bag of
-- items makes no table per item.
local scratch = {}

local MAX_OWNERS, MAX_OWNER_BYTES = 64, 64
local COMBAT_WAIT, DEADLINE_MAX = 1, 8 * 24 * 60 * 60

-- Bridge.lua's seam for this file: what tells it a price source moved, and when the
-- player's own windows next close.
local bridge = rawget(BBB, "_apiBridge")
BBB._apiBridge = nil

-- Whether an answer now stands until the next update call: the in-game prices are switched
-- off (every answer is nil), or the addon's own settle has read this realm's prices, its
-- saved data loaded. Never the read that decodes a chunk, which would report one that does
-- not load.
local function settled()
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return true end
    if type(rawget(BBB, "db")) ~= "table" then return false end
    return type(BBB.PricesSettled) == "function" and BBB:PricesSettled() == true
end

local function answer(item)
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or not settled() then return nil end
    local itemId, variant = itemOf(item)
    if itemId == nil then return nil end
    local copper, basis, quote = BBB:ItemUnitValue(itemId, scratch, variant)
    if type(quote) ~= "table" then return nil end
    -- A link naming one variant answers that variant's own figure, or nothing.
    if variant ~= nil and quote.variantExact ~= true then return nil end
    local figure, source, at = ownFigure(copper, basis, quote)
    if type(figure) ~= "number" or figure < 1 or figure >= 2 ^ 53
        or figure ~= floor(figure) or source == nil then
        return nil
    end
    return figure, source, ageOf(at)
end

-- The update call's state: the owners in registration order, each one's callback, and the
-- round owed, armed or running.
local signal = { order = {}, byOwner = {}, count = 0, run = {}, wired = false,
    owed = false, armed = false, flushing = false, deadline = nil, gen = 0 }

-- A callback's error, handed to the client's error handler from inside the failing call, so
-- its stack names the caller's function.
function signal.report(err)
    return BBB.ClientFault(err)
end

function signal.inCombat()
    return BBB.ClientInCombat()
end

function signal.arm(delay)
    if signal.armed or signal.flushing then return end
    signal.armed = BBB.ClientAfter(delay, signal.flush) == true
end

-- A price source of the player's own moved. Reads no argument: the scan snapshot's
-- registry calls its listeners with the stored envelope.
function signal.trigger()
    if signal.count == 0 or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    signal.owed = true
    signal.arm(0)
end

-- A round, on a timer's own turn: never while not ready, and held through combat, where a
-- callback's protected action would be blamed on this addon.
function signal.flush()
    signal.armed = false
    if signal.count == 0 or not signal.owed then return end
    local ok, ready = pcall(settled)
    if not ok or ready ~= true then return end
    if signal.inCombat() then
        signal.arm(COMBAT_WAIT)
        return
    end
    signal.owed, signal.flushing = false, true
    local run, order, byOwner = signal.run, signal.order, signal.byOwner
    local n = #order
    for i = 1, n do run[i] = order[i] end
    for i = 1, n do
        local callback = byOwner[run[i]]
        run[i] = nil
        if callback then xpcall(callback, signal.report) end
    end
    signal.flushing = false
    pcall(signal.armDeadline)
    if signal.owed then signal.arm(0) end
end

-- One timer for the next instant a window of the player's own closes, re-armed whenever
-- that instant moves; a timer a newer one replaced does nothing. It wakes at that instant
-- itself, where the window's open test (now < its end) already fails; one that wakes early
-- re-arms.
function signal.armDeadline()
    if signal.count == 0 or type(bridge) ~= "table" or type(bridge.endsAt) ~= "function" then
        return
    end
    local ok, at = pcall(bridge.endsAt, BBB)
    at = ok and BBB.PlainValue(at) or nil
    local now = BBB:ServerNow()
    if type(at) ~= "number" or at ~= at or type(now) ~= "number" or now ~= now or at <= now then
        at = nil
    end
    if at == signal.deadline then return end
    signal.gen = signal.gen + 1
    signal.deadline = nil
    if at == nil then return end
    local mine = signal.gen
    local armed = BBB.ClientAfter(min(at - now, DEADLINE_MAX), function()
        if signal.gen ~= mine then return end
        signal.deadline = nil
        local clock = BBB:ServerNow()
        if type(clock) == "number" and clock < at then
            pcall(signal.armDeadline)
        else
            signal.trigger()
        end
    end)
    if armed then signal.deadline = at end
end

-- Joined at the first registration, so an install no other addon asks costs nothing.
function signal.wire()
    if signal.wired then return end
    signal.wired = true
    if type(bridge) == "table" then bridge.moved = signal.trigger end
    local listen = BBB.RegisterScanSnapshotListener
    if type(listen) == "function" then pcall(listen, BBB, signal.trigger) end
end

local function register(owner, callback)
    owner, callback = BBB.PlainValue(owner), BBB.PlainValue(callback)
    if type(owner) ~= "string" or owner == "" or #owner > MAX_OWNER_BYTES
        or type(callback) ~= "function" then
        return false
    end
    local added = signal.byOwner[owner] == nil
    if added then
        if signal.count >= MAX_OWNERS then return false end
        signal.count = signal.count + 1
        signal.order[signal.count] = owner
    end
    signal.byOwner[owner] = callback
    signal.wire()
    if added then
        local ok, ready = pcall(settled)
        if ok and ready == true then pcall(signal.armDeadline) end
    end
    return true
end

local function unregister(owner)
    owner = BBB.PlainValue(owner)
    if type(owner) ~= "string" or signal.byOwner[owner] == nil then return false end
    signal.byOwner[owner] = nil
    for i = 1, signal.count do
        if signal.order[i] == owner then
            remove(signal.order, i)
            break
        end
    end
    signal.count = signal.count - 1
    if signal.count == 0 then
        signal.owed, signal.deadline = false, nil
        signal.gen = signal.gen + 1
    end
    return true
end

local function whole(value)
    return type(value) == "number" and value == floor(value)
        and value ~= huge and value ~= -huge
end

-- The item lock's answer for one carried slot, through the predicate's write-free twin.
local function lockedAt(bag, slot)
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    if not whole(bag) or not whole(slot) then return false end
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.playerHeldAskedLean) ~= "function" then
        return false
    end
    return containers.playerHeldAskedLean(bag, slot) == true
end

local API = { VERSION = 1 }

-- The published table, which a colon call hands back as its first argument.
local proxy = {}

--- BootyBayBrokerAPI.GetItemPrice(item) -> copper, source, ageSeconds
--- `item`: an item id or an item link. One nil for anything not answered.
function API.GetItemPrice(item)
    local ok, copper, source, age = pcall(answer, item)
    if not ok or copper == nil then return nil end
    return copper, source, age
end

--- BootyBayBrokerAPI.PricesReady() -> boolean
function API.PricesReady()
    local ok, ready = pcall(settled)
    return ok and ready == true
end

--- BootyBayBrokerAPI.RegisterForPriceUpdate(owner, callback) -> boolean
function API.RegisterForPriceUpdate(owner, callback)
    local ok, registered = pcall(register, owner, callback)
    return ok and registered == true
end

--- BootyBayBrokerAPI.UnregisterForPriceUpdate(owner) -> boolean
function API.UnregisterForPriceUpdate(owner)
    local ok, removed = pcall(unregister, owner)
    return ok and removed == true
end

--- BootyBayBrokerAPI.IsPlayerLocked(bag, slot) -> boolean; a read that raised answers true.
--- A colon call is read as the dot call: a "not locked" from it would let a seller sell.
function API.IsPlayerLocked(bag, slot, colonSlot)
    if rawequal(bag, proxy) then bag, slot = slot, colonSlot end
    local ok, locked = pcall(lockedAt, bag, slot)
    if not ok then return true end
    return locked == true
end

local function refuse()
    error("BootyBayBrokerAPI is read-only", 2)
end

_G.BootyBayBrokerAPI = setmetatable(proxy, { __index = API, __metatable = false, __newindex = refuse })
