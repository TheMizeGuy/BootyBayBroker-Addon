-- API.lua: the one table other addons may use, `BootyBayBrokerAPI`, on Retail and WoW Forever;
-- API.md documents it. Nothing here enumerates prices, raises an error, prints or writes saved
-- data.

local _, BBB = ...

-- Bound at load, so replacing a global, or setfenv on a published call, reaches nothing behind the
-- table. Client calls go through BBB, so no published call holds the global table.
local type, tonumber, rawget, rawequal = type, tonumber, rawget, rawequal
local pcall, xpcall, error, setmetatable = pcall, xpcall, error, setmetatable
local floor, min, huge = math.floor, math.min, math.huge
local find, match, gsub, remove = string.find, string.match, string.gsub, table.remove

-- A link's fields that name a version in WoW Forever: the suffix, and the number of marks behind the link.
local SUFFIX = "item:%d+:[^:|]*:[^:|]*:[^:|]*:[^:|]*:[^:|]*:[^:|0]"
local MARKS = "item:%d+" .. (":[^:|]*"):rep(11) .. ":[^:|0]"

-- Other addons compare against these words, so they must not change. "delivered" is a price the
-- desktop app put in the game. "scan" is a reading of this realm's auction house taken in this
-- client, by this addon or by another auction addon's full scan it read.
local SOURCE_DELIVERED = "delivered"
local SOURCE_SCAN = "scan"

-- The bound Bridge.lua holds an item id to.
local MAX_ITEM_ID = 2 ^ 31

-- A "continuous" quote can be the player's own scan or a delivery; `fromScan` tells which. Nil for
-- another player's scan, which has no word here.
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

-- The whole string must be one item string or link, because the readers in Containers find "item:"
-- anywhere in a text. A link's fields may hold letters: a crafted item's names its crafter, and a patch
-- can add one.
local function wholeItemText(text)
    text = gsub(text, ":Player%-%d+%-%x+", ":", 1)
    if find(text, "^item:%d+[%d:%-]*$") then return true end
    -- The colour in front, in whatever form this patch writes it.
    local body = match(text, "^|c[^|%s]*(|H.*)$") or text
    local closing = match(body, "^|Hitem:%d+[^|%[%]]*|h%[.-%]|h(.*)$")
    return closing == "" or closing == "|r"
end

-- The item id, then the version a link names: a WoW Forever suffix, or a Retail piece's level, quality
-- and stats. `false` marks a piece whose version cannot be read.
local function itemOf(item)
    item = BBB.PlainValue(item)
    local kind = type(item)
    if kind == "string" then
        local bare = tonumber(match(item, "^item:(%d+)$") or match(item, "^%d+$"))
        if bare then item, kind = bare, "number" end
    end
    if kind == "number" then
        if item >= 1 and item < MAX_ITEM_ID and item == floor(item) then return item end
        return nil
    end
    if kind ~= "string" or not wholeItemText(item) then return nil end
    local id = tonumber(match(item, "item:(%d+)"))
    if id < 1 or id >= MAX_ITEM_ID then return nil end
    if type(BBB.RetailRequiresVariant) == "function" then
        if BBB.RetailRequiresVariant(id) == false then return id end
        local key, keyId = BBB.RetailVariantKey(item)
        if key ~= nil and keyId == id then return id, key end
        pcall(BBB.AwaitItemData, id)
        return id, false
    end
    local containers = BBB.Containers
    if type(containers) == "table" and type(containers.PriceVariantOf) == "function" then
        local variant, linkId = containers.PriceVariantOf(item)
        if variant ~= nil and linkId == id then return id, variant end
        -- Gear a patch added: its link names a version, and our list does not know the item yet.
        if (find(item, SUFFIX) or find(item, MARKS)) and type(BBB.ItemVersionKind) == "function"
            and BBB:ItemVersionKind(id) == "plain" then
            return id, false
        end
    end
    return id
end

-- Returns `copper, source, stamp` with other players' scans left out. Where a peer's figure leads
-- the quote, the value rule is applied to the player's own sources instead.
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

-- Every read refills it whole, so pricing a bag of items makes no table per item.
local scratch = {}

local MAX_OWNERS, MAX_OWNER_BYTES = 64, 64
local COMBAT_WAIT, ITEM_DATA_WAIT, DEADLINE_MAX = 1, 0.3, 8 * 24 * 60 * 60

-- Bridge.lua's hand-off: it says when a price source moved and when the player's own price windows
-- next close.
local bridge = rawget(BBB, "_apiBridge")
BBB._apiBridge = nil

-- It only asks whether this realm's prices were read; reading them here would report a chunk that does
-- not load.
local function wereRead()
    if type(rawget(BBB, "db")) ~= "table" then return false end
    return type(BBB.PricesSettled) == "function" and BBB:PricesSettled() == true
end

-- Whether an answer now stands until the next update call.
local function settled()
    return not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or wereRead()
end

-- For the day a price of ours is wrong: a name in the website's list of switches (Actions.lua) takes our prices
-- out of other addons and leaves ours and the lock call alone. The switch that stops our own sales to a merchant
-- does it too, because a wrong price does its harm there and every desktop app can send that name.
local paused = false

-- Returns copper, source and age, and for `scopeOf` the item id and the version asked for.
local function answer(item)
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or paused or not wereRead() then return nil end
    local itemId, variant = itemOf(item)
    if itemId == nil or variant == false then return nil end
    local copper, basis, quote = BBB:ItemUnitValue(itemId, scratch, variant)
    if type(quote) ~= "table" then return nil end
    -- A link that names one version gets that version's own figure or nothing, and what a single
    -- auction of the player's scan asks for a version is no figure (`QuoteOfOneSeller`).
    if variant ~= nil and (quote.variantExact ~= true or BBB:QuoteOfOneSeller(quote)) then
        return nil
    end
    local figure, source, at = ownFigure(copper, basis, quote)
    if type(figure) ~= "number" or figure < 1 or figure >= 2 ^ 53
        or figure ~= floor(figure) or source == nil then
        return nil
    end
    return figure, source, ageOf(at), itemId, variant
end

-- Whose price `answer` gave. An item id of a Retail weapon or armor, or of a WoW Forever green, names no
-- version.
local function scopeOf(item)
    local figure, _, _, itemId, variant = answer(item)
    if figure == nil then return nil end
    if variant ~= nil then return "version" end
    local several = false
    if type(BBB.RetailRequiresVariant) == "function" then
        several = BBB.RetailRequiresVariant(itemId) ~= false
    elseif type(BBB.ItemRollsSuffixes) == "function" then
        several = BBB:ItemRollsSuffixes(itemId) == true
    end
    return several and "any" or "item"
end

local signal = { order = {}, byOwner = {}, count = 0, run = {}, wired = false,
    owed = false, armed = false, flushing = false, deadline = nil, gen = 0 }

-- Called from inside the failing callback, so the error's stack names the other addon's function.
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

-- Ignores its argument: the scan snapshot calls its listeners with the stored record.
function signal.trigger()
    if signal.count == 0 or not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return end
    signal.owed = true
    signal.arm(0)
end

--- Bridge.lua, at each policy that can have changed the switches and before it settles prices.
function BBB:PublicPricesPolicyChanged()
    local off = BBB:HelperActionFamilyDisabled("public_prices") == true or BBB:HelperActionFamilyDisabled("vendor_sell") == true
    if off == paused then return end
    paused = off
    signal.trigger()
end

-- Runs on a timer's own turn and waits out combat, where a callback's protected action could be
-- blamed on this addon.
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
        signal.running = run[i]
        local callback = byOwner[run[i]]
        run[i] = nil
        if callback then xpcall(callback, signal.report) end
        signal.running = nil
    end
    signal.flushing = false
    pcall(signal.armDeadline)
    if signal.owed then signal.arm(0) end
end

--- The name another addon registered its running price update under, or nil. A call the game blocks there
--- is that addon's, whichever of the two the game names.
function BBB.PriceUpdateRunning()
    return signal.running
end

-- One timer for the next moment one of the player's own price windows closes, set again whenever
-- that moment moves. A replaced timer does nothing (`gen`), and one that wakes early sets itself
-- again.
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

-- At the first registration, so it costs nothing while no other addon asks.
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

-- Retail reads a piece's level from item data the client may still have to load. Each item is waited for
-- once a session, and its data tells the callers to ask again.
local awaited = {}

function BBB.AwaitItemData(id)
    local items = rawget(_G, "C_Item")
    if awaited[id] ~= nil or signal.count == 0 or type(items) ~= "table"
        or type(items.IsItemDataCachedByID) ~= "function"
        or BBB.PlainValue(items.IsItemDataCachedByID(id)) ~= false then
        return
    end
    awaited[id] = true
    BBB:AddEventListener("ITEM_DATA_LOAD_RESULT", "OnAwaitedItemData")
    BBB:AddEventListener("GET_ITEM_INFO_RECEIVED", "OnAwaitedItemData")
    items.RequestLoadItemDataByID(id)
end

function BBB:OnAwaitedItemData(_, id, loaded)
    id = BBB.PlainValue(id)
    if type(id) ~= "number" or awaited[id] ~= true or BBB.PlainValue(loaded) == false then return end
    awaited[id] = false
    -- A full bag loads piece by piece, so one call tells of all that came in this while.
    signal.owed = true
    signal.arm(ITEM_DATA_WAIT)
end

local function whole(value)
    return type(value) == "number" and value == floor(value)
        and value ~= huge and value ~= -huge
end

-- Asks the lock check that writes nothing.
local function lockedAt(bag, slot)
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    if not whole(bag) or not whole(slot) then return false end
    local containers = BBB.Containers
    if type(containers) ~= "table" or type(containers.playerHeldAskedLean) ~= "function" then return true end
    return containers.playerHeldAskedLean(bag, slot) == true
end

local API = { VERSION = 1 }

-- The published table, which a colon call passes as its first argument.
local proxy = {}

--- BootyBayBrokerAPI.GetItemPrice(item) -> copper, source, ageSeconds
--- `item`: an item id or an item link. One nil for anything not answered.
function API.GetItemPrice(item)
    local ok, copper, source, age = pcall(answer, item)
    if not ok or copper == nil then return nil end
    return copper, source, age
end

--- BootyBayBrokerAPI.GetItemPriceScope(item) -> "version", "any", "item" or nil
--- Whose price GetItemPrice gives for `item`: the version its link names, any version of an item that
--- comes in versions, or an item with one price. Nil where GetItemPrice answers nil.
function API.GetItemPriceScope(item)
    local ok, scope = pcall(scopeOf, item)
    if not ok then return nil end
    return scope
end

local function holds()
    return type(bridge) == "table" and type(bridge.holds) == "function" and bridge.holds(BBB) == true and not paused
end

--- BootyBayBrokerAPI.HasPrices() -> boolean
--- Whether any price is held for this character's auction house that GetItemPrice could give.
function API.HasPrices()
    local ok, any = pcall(holds)
    return ok and any == true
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

--- Puts the table back where another addon took its place, such as one its author tested with: every
--- caller would read that addon's prices, and its "not locked", under our name. The report names it.
function BBB.KeepPublicTable()
    local planted = next(proxy)
    if rawequal(rawget(_G, "BootyBayBrokerAPI"), proxy) and planted == nil then return end
    local writer
    if type(rawget(_G, "issecurevariable")) == "function" then
        local ok, _, name = pcall(_G.issecurevariable, planted ~= nil and proxy or _G, planted or "BootyBayBrokerAPI")
        writer = ok and BBB.PlainValue(name) or nil
    end
    for key in pairs(proxy) do rawset(proxy, key, nil) end
    _G.BootyBayBrokerAPI = proxy
    signal.trigger()
    if type(BBB.NoteFault) == "function" then
        BBB.NoteFault("startup", "put back after " .. tostring(writer or "another addon") .. " replaced it",
            "BootyBayBrokerAPI")
    end
end
