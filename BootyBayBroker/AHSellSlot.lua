-- The game's Sell slot can suggest a different variant. Match only the variant in the slot.
-- A line under the box gives its
-- source and age or warns that a vendor pays more. Only post-hooks and `HookScript`, and no field
-- on a Blizzard table. The one write is `PriceInput:SetAmount`, never over a price the player set
-- or a stack they locked.

local _, BBB = ...

local BLIZZARD_ADDON = "Blizzard_AuctionHouseUI"
local COPPER_PER_SILVER = 100
local PREFERENCE = "sell.slot"
local SEEN_KEYS = 64
local BPS = 10000
local WARN_INK = "E0A33E"
local BOXES = { "GoldBox", "SilverBox", "CopperBox" }

-- From Blizzard_AuctionHouseSellFrame.xml: the line stands in the 15 units between the price box
-- and the Duration row, as wide as the sell frame's 363 less its padding of 11 and 10.
local LINE = { DROP = -4, HEIGHT = 10, WIDTH = 342, FONT = "GameFontDisableSmall",
    LEVEL = 10 }
-- Leave room for the taller Korean face above the Duration row.
if type(BBB.RetailVariantName) == "function" then LINE.DROP, LINE.HEIGHT = -3, 11 end

local function callable(value) return type(value) == "function" end

-- A contained call on an object that is not ours: `ok, result`.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local ok, fn = pcall(function() return object[method] end)
    if not ok or not callable(fn) then return false end
    return pcall(fn, object, ...)
end

local function field(object, name)
    if type(object) ~= "table" then return nil end
    local ok, value = pcall(function() return object[name] end)
    if ok then return value end
    return nil
end

local function answer(object, method, ...)
    local ok, value = call(object, method, ...)
    if ok then return value end
    return nil
end

local function copper(value)
    value = tonumber(BBB.PlainValue(value))
    if not value or value ~= value or value < 1 or value >= 2 ^ 53
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

local function amountOf(input)
    local value = tonumber(BBB.PlainValue(answer(input, "GetAmount")))
    if not value or value ~= value then return nil end
    return value
end

-- Nil where the client answered a secret: a slot that cannot be read is never written.
local function shown(object)
    local value = answer(object, "IsShown")
    if type(value) == "nil" then return false end
    value = BBB.PlainValue(value)
    if value == nil then return nil end
    return value == true
end

local function ns(name)
    local value = rawget(_G, name)
    if type(value) == "table" then return value end
    return nil
end

local function api(space, name)
    local t = ns(space)
    local fn = t and field(t, name) or nil
    if callable(fn) then return fn end
    return nil
end

local function ask(method, ...)
    local fn = BBB[method]
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, BBB, ...)
    if ok then return value end
    return nil
end

local function serverNow()
    local now = ask("ServerNow")
    if type(now) ~= "number" or now ~= now then return nil end
    return math.floor(now)
end

-- ── State ───────────────────────────────────────────────────────────────────

local state = {
    installed = false,
    -- A hook could not be installed, so the file does nothing.
    broken = false,
    host = nil,
    frame = nil,
    -- Blizzard's commodity sell frame, which gets the vendor warning and the lock's words only.
    commodities = nil,
    watcher = nil,
    line = nil,
    -- The sell frame the line stands under, nil while no line is drawn.
    lineOn = nil,
    -- The full text for the hover while the line is cut or shortened, and whether that hover is up.
    full = nil,
    tipShown = false,
    -- The price line's words for the item sell frame, and whether they name a figure this file put
    -- in the box.
    source = nil,
    sourceOurs = false,
    -- The same words as they follow a warning: the age first and no brand.
    sourceWarned = nil,
    -- Our own `SetAmount` is running, so its OnTextChanged is ours.
    writing = false,
    -- A look is due on the next frame.
    pending = false,
    -- Blizzard's pricing pass is running. A change to the box outside it is not Blizzard's.
    inPass = false,
    -- One item put in the slot: `location`, `box` (the figure this file last saw there), `prior`
    -- (the last one Blizzard set), `priorPick` (Blizzard took it from a row), `kind` and `quote`
    -- (our figure, "live" or "held", and what dates it) and `player` (the player set the box, so it
    -- is never written again).
    slot = nil,
    -- Per item key: a fingerprint of its rows and when they arrived (nil where no results event was
    -- heard). Kept across visits, because the client keeps its rows too.
    seen = {},
    seenCount = 0,
}

-- ── What the slot holds ─────────────────────────────────────────────────────

local function linkOf(location)
    local read = api("C_Item", "GetItemLink")
    if read then
        local ok, link = pcall(read, location)
        link = BBB.PlainValue(link)
        if ok and type(link) == "string" then return link end
    end
    local ok, bag, slot = call(location, "GetBagAndSlot")
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    local info = api("C_Container", "GetContainerItemInfo")
    if ok and type(bag) == "number" and type(slot) == "number" and info then
        local okInfo, record = pcall(info, bag, slot)
        record = BBB.PlainValue(record)
        local link = okInfo and type(record) == "table" and BBB.PlainValue(record.hyperlink) or nil
        if type(link) == "string" then return link end
    end
    return nil
end

-- Returns the variant and the link's own item id, or nil, nil.
local function variantOf(link, key)
    if callable(BBB.RetailVariantKey) then return BBB.RetailVariantKey(link, key) end
    local C = BBB.Containers
    local read = type(C) == "table" and C.PriceVariantOf or nil
    if not callable(read) or type(link) ~= "string" then return nil, nil end
    local ok, variant, id = pcall(read, link)
    if not ok then return nil, nil end
    return variant, id
end

local function itemLocation()
    local ok, location = call(state.frame, "GetItem")
    if ok and type(location) == "table" then return location end
    return nil
end

-- Nil unless the item is gear that comes in variants. `suffix` is the auction house's own number,
-- nil where the shipped table does not have it.
local function slotVersion(frame)
    local ok, location = call(frame, "GetItem")
    location = BBB.PlainValue(location)
    if not ok or type(location) ~= "table" or BBB.PlainValue(answer(location, "IsValid")) ~= true then
        return nil
    end
    local key
    if callable(BBB.RetailVariantKey) then
        -- A broad equipment search can clear fields that still distinguish the held item.
        local read = api("C_AuctionHouse", "GetItemKeyFromItem")
        if not read then return nil end
        local got, held = pcall(read, location)
        key = got and BBB.PlainValue(held) or nil
        if type(key) ~= "table" then return nil end
    end
    local link = linkOf(location)
    local variant, itemId = variantOf(link, key)
    if type(variant) == "string" and itemId and BBB.RetailVariantItemId(variant) == itemId then
        return { link = link, itemId = itemId, variant = variant, location = location, retail = true }
    end
    if not variant or not itemId or ask("ItemVersionKind", itemId) ~= "versions" then
        return nil
    end
    local okVersion, id, suffix = pcall(BBB.ItemVersionOfLink, BBB, link)
    if not okVersion or id ~= itemId or type(suffix) ~= "number" then suffix = nil end
    return { link = link, itemId = itemId, variant = variant, suffix = suffix,
        location = location }
end

-- ── The rows Blizzard loaded ────────────────────────────────────────────────

-- A row without a link does not count.
local function sameVersion(info, version)
    if type(info) ~= "table" then return false end
    local link, key = BBB.PlainValue(info.itemLink), BBB.PlainValue(info.itemKey)
    if type(link) ~= "string" or type(key) ~= "table" then return false end
    local variant, id = variantOf(link, key)
    if id ~= version.itemId or variant ~= version.variant then return false end
    if version.retail then return BBB.PlainValue(info.quantity) == 1 end
    local suffix = tonumber(BBB.PlainValue(key.itemSuffix) or 0)
    if suffix == nil then return false end
    return suffix == 0 or (version.suffix ~= nil and suffix == version.suffix)
end

local function keyIdentity(key)
    if type(key) ~= "table" then return nil end
    local function part(name)
        local raw = key[name]
        if type(raw) == "nil" then return 0 end
        return tonumber(BBB.PlainValue(raw)) or "?"
    end
    local identity = ("%s:%s:%s:%s:%s:%s"):format(part("itemID"), part("itemLevel"), part("itemSuffix"),
        part("battlePetSpeciesID"), part("craftedSecondaryStat1"), part("craftedSecondaryStat2"))
    if identity:find("?", 1, true) then return nil end
    return identity
end

local function fullSet(key)
    local full = api("C_AuctionHouse", "HasFullItemSearchResults")
    if not full then return false end
    local ok, all = pcall(full, key)
    return ok and BBB.PlainValue(all) == true
end

-- Whether the list is sorted by buyout, cheapest first, so its first page holds the cheapest rows.
local function cheapestFirst(frame)
    local okContext, context = call(frame, "GetSearchContext")
    context = BBB.PlainValue(context)
    if not okContext or context == nil then return false end
    local sorts = BBB.PlainValue(answer(state.host, "GetSortsForContext", context))
    local first = type(sorts) == "table" and BBB.PlainValue(field(sorts, 1)) or nil
    local enum = ns("Enum")
    local order = enum and field(enum, "AuctionHouseSortOrder") or nil
    local buyout = type(order) == "table" and field(order, "Buyout") or nil
    local reverse = field(first, "reverseSort")
    if type(reverse) ~= "nil" and BBB.PlainValue(reverse) ~= false then return false end
    return type(first) == "table" and buyout ~= nil and BBB.PlainValue(field(first, "sortOrder")) == buyout
end

-- Returns the list's key, or nil where the list shows none.
local function eachRow(frame, fn)
    local key = BBB.PlainValue(field(frame, "listDisplayedItemKey"))
    if type(key) ~= "table" then return nil end
    local count, info = api("C_AuctionHouse", "GetNumItemSearchResults"),
        api("C_AuctionHouse", "GetItemSearchResultInfo")
    if not count or not info then return nil end
    local ok, n = pcall(count, key)
    n = ok and tonumber(BBB.PlainValue(n)) or 0
    if callable(BBB.RetailVariantKey) and (n > 5000 or n ~= math.floor(n) or n < 0) then return nil end
    for i = 1, math.min(n, 5000) do
        local okRow, row = pcall(info, key, i)
        row = BBB.PlainValue(row)
        if okRow and type(row) == "table" then
            fn(row)
        elseif callable(BBB.RetailVariantKey) then return nil end
    end
    return key
end

-- When these rows arrived. Rows that read the same keep their time; changed rows get one only with
-- a results event (`heard`). `fresh`: the event named this very key.
local function dateRows(identity, print, heard, fresh)
    local rec = state.seen[identity]
    if rec == nil or rec.print ~= print then
        if rec == nil then
            state.seenCount = state.seenCount + 1
            if state.seenCount > SEEN_KEYS then state.seen, state.seenCount = {}, 1 end
        end
        rec = { print = print, at = heard and serverNow() or nil }
        state.seen[identity] = rec
    elseif fresh or (heard and rec.at == nil) then
        rec.at = serverNow()
    end
    return rec.at
end

-- `own` is the cheapest buyout of the slot's variant, `dearest` the dearest of any row. Nil where
-- the list shows no key.
local function rowsReading(frame, version, heard, fresh)
    local reading, ids, sum, first, last = { count = 0 }, 0, 0, 0, 0
    local key = eachRow(frame, function(row)
        reading.count = reading.count + 1
        local id = tonumber(BBB.PlainValue(row.auctionID)) or 0
        local buyout = copper(row.buyoutAmount)
        ids, sum, last = ids + id, sum + (buyout or 0), id
        if reading.count == 1 then first = id end
        if not buyout then return end
        if reading.dearest == nil or buyout > reading.dearest then reading.dearest = buyout end
        if version ~= nil and sameVersion(row, version)
            and (reading.own == nil or buyout < reading.own) then
            reading.own = buyout
        end
    end)
    if key == nil then return nil end
    if version ~= nil and tonumber(BBB.PlainValue(key.itemID)) ~= version.itemId then return nil end
    local identity = keyIdentity(key)
    if identity == nil then return nil end
    -- `%.0f`, never `%d`: the client refuses an integer conversion from 2^31 up, and a few dozen
    -- auction ids add up to more.
    local print = ("%.0f:%.0f:%.0f:%.0f:%.0f"):format(reading.count, ids, sum, first, last)
    reading.at = dateRows(identity, print, heard, fresh)
    reading.identity = identity
    reading.full = fullSet(key)
    reading.cheapestFirst = cheapestFirst(frame)
    return reading
end

-- Whether Blizzard's figure comes from a row of another variant and from none of this one.
local function priorIsAnotherVariant(frame, version, prior)
    local other, own = false, false
    eachRow(frame, function(row)
        if copper(row.buyoutAmount) ~= prior then return end
        if sameVersion(row, version) then
            own = true
        elseif type(BBB.PlainValue(row.itemLink)) == "string" then
            local variant, id = variantOf(BBB.PlainValue(row.itemLink), BBB.PlainValue(row.itemKey))
            if id == version.itemId and variant ~= nil and variant ~= version.variant then
                other = true
            end
        end
    end)
    return other and not own
end

-- ── The held figure ─────────────────────────────────────────────────────────

-- Our stored prices describe the player's faction house: not a goblin house, nor one the addon cannot
-- name, unless this visit's list shows that it is the player's.
local function awayHouse()
    return ask("IsNeutralAuctionHouse") == true
        or (ask("IsUnidentifiedAuctionHouse") == true and ask("OwnListAtHome") ~= true)
end

-- The stored min buyout of exactly this variant, from the player's own sources: neither another
-- player's figure nor one seller's price may set a post. Nil when it is older than
-- `HELD_VERDICT_MAX_AGE_SECONDS`.
local function heldFigure(version)
    if awayHouse() then return nil end
    local quote = ask("OwnItemPriceQuote", version.itemId, version.variant)
    if type(quote) ~= "table" or quote.variantExact ~= true
        or ask("QuoteOfOneSeller", quote) ~= false then
        return nil
    end
    local figure = copper(quote.buyout)
    if not figure or quote.buyoutUnsupported then return nil end
    local at, now = ask("QuoteFigureStamp", quote), ask("ServerNow")
    local maxAge = tonumber(BBB.HELD_VERDICT_MAX_AGE_SECONDS)
    if version.retail then
        local scan = quote.source == "scan" and quote.rowFromScan and quote.fromScan
            and quote.rowSource == "scan" and quote.rowAsOf == at
        if quote.notListed or quote.packaged or quote.fromPeer or quote.peerLed or quote.buyout ~= figure
            or (quote.source ~= "delivered" and not scan)
            or quote.asOf ~= at or (tonumber(quote.auctions) or 0) < 2
            or not now or not at or at > now then return nil end
        maxAge = math.min(maxAge or 0, 3600)
    end
    if type(at) ~= "number" or type(now) ~= "number" or not maxAge or now - at > maxAge then
        return nil
    end
    -- Read before the player's own last post or cancel of this version, it may be that very listing's
    -- price (as steps.heldStands in AHPost.lua).
    local suffix = 0
    if version.retail then
        suffix = nil
    elseif version.variant ~= nil then
        suffix = ask("ItemSuffixOfBonus", version.variant)
    end
    for _, act in ipairs({ "AHPostLastPostedAt", "AHPostLastCancelledAt" }) do
        local acted = ask(act, version.itemId, suffix)
        if type(acted) == "number" and acted >= at then return nil end
    end
    return figure, quote
end

-- ── The decision ────────────────────────────────────────────────────────────

-- Nil keeps Blizzard's figure, also while the house has not answered. Loaded rows price the variant
-- when they surely hold its cheapest listing: all are loaded, or they are sorted cheapest first.
-- Otherwise the stored price does, unless a loaded row contradicts it. It may not be above a row of
-- this variant. In a list sorted cheapest first that shows none of this variant, it may not be
-- below the dearest loaded row, because every listing not loaded costs at least that.
local function decide(rows, held)
    if rows == nil or (rows.count == 0 and not rows.full) then return nil end
    local trusted = rows.full or rows.cheapestFirst
    if rows.own ~= nil and trusted then return rows.own, "live" end
    if held == nil or (rows.own ~= nil and held > rows.own) then return nil end
    if rows.own == nil and not rows.full and rows.cheapestFirst and rows.dearest ~= nil
        and held < rows.dearest then
        return nil
    end
    return held, "held"
end

-- Where the house takes no copper, round down to whole silver, at least one.
local function grain(value)
    local supports = api("C_AuctionHouse", "SupportsCopperValues")
    local ok, copperValues = false, false
    if supports then ok, copperValues = pcall(supports) end
    if ok and BBB.PlainValue(copperValues) == true then return value end
    return math.max(COPPER_PER_SILVER, math.floor(value / COPPER_PER_SILVER) * COPPER_PER_SILVER)
end

-- ── The line ────────────────────────────────────────────────────────────────

local function tooltip() return ns("GameTooltip") end

local function onLineEnter(holder)
    local tip = tooltip()
    if tip == nil or type(state.full) ~= "string" then return end
    call(tip, "SetOwner", holder, "ANCHOR_BOTTOMLEFT")
    call(tip, "AddLine", state.full, 1, 1, 1, true)
    call(tip, "Show")
    state.tipShown = true
end

local function onLineLeave()
    if not state.tipShown then return end
    state.tipShown = false
    call(tooltip(), "Hide")
end

local function lineParts()
    if state.line ~= nil then return state.line or nil end
    state.line = false
    local create, parent = rawget(_G, "CreateFrame"), rawget(_G, "UIParent")
    if not callable(create) or parent == nil then return nil end
    local ok, holder = pcall(create, "Frame", nil, parent)
    if not ok or type(holder) ~= "table" then return nil end
    local okText, text = call(holder, "CreateFontString", nil, "OVERLAY", LINE.FONT)
    if not okText or type(text) ~= "table" then return nil end
    call(holder, "SetSize", LINE.WIDTH, LINE.HEIGHT)
    call(text, "SetAllPoints", holder)
    call(text, "SetJustifyH", "LEFT")
    call(text, "SetJustifyV", "TOP")
    call(text, "SetWordWrap", false)
    call(holder, "EnableMouse", false)
    call(holder, "SetScript", "OnEnter", onLineEnter)
    call(holder, "SetScript", "OnLeave", onLineLeave)
    call(holder, "Hide")
    state.line = { frame = holder, text = text }
    return state.line
end

local function hideLine()
    local parts = state.line
    state.lineOn, state.full = nil, nil
    if parts then
        onLineLeave()
        call(parts.frame, "EnableMouse", false)
        call(parts.frame, "Hide")
        call(parts.text, "SetText", "")
    end
end

-- Whether the line's text runs past its band: its whole width against the band's, else the
-- client's own answer.
local function lineCut(text)
    local whole = tonumber(BBB.PlainValue(answer(text, "GetUnboundedStringWidth")))
    if whole ~= nil and whole == whole then return whole > LINE.WIDTH end
    return BBB.PlainValue(answer(text, "IsTruncated")) == true
end

-- `warning` in the warning ink, then `words` in the line's own, either alone.
local function lineText(warning, words)
    if warning == nil then return words end
    local drawn = BBB.PaletteText("state", "warn", WARN_INK, warning)
    if words == nil then return drawn end
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", drawn, words)
end

-- Draw the line under `frame`'s price box, on the house's own strata above the box. The
-- warning leads so that a band too narrow for both cuts the words, never the warning.
-- `whole`, where the words after a warning are a short form of other words, is what the
-- hover says after the warning, cut or not. `short`, the warning in fewer words, stands in
-- its place where the band cuts the line, and the hover keeps the longer.
local function showLine(frame, words, warning, wholeWords, short)
    local parts = lineParts()
    local input = field(frame, "PriceInput")
    if not parts or type(input) ~= "table"
        or (type(words) ~= "string" and type(warning) ~= "string") then
        hideLine()
        return
    end
    local whole = warning or words
    if words and warning then
        whole = BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", warning, wholeWords or words)
    end
    local holder = parts.frame
    call(holder, "ClearAllPoints")
    call(holder, "SetPoint", "TOPLEFT", input, "BOTTOMLEFT", 0, LINE.DROP)
    local strata = BBB.PlainValue(answer(state.host, "GetFrameStrata"))
    if type(strata) == "string" then call(holder, "SetFrameStrata", strata) end
    local level = tonumber(BBB.PlainValue(answer(input, "GetFrameLevel")))
    if level then call(holder, "SetFrameLevel", level + LINE.LEVEL) end
    call(parts.text, "SetText", lineText(warning, words))
    call(holder, "Show")
    state.lineOn = frame
    local hover = lineCut(parts.text)
        or (warning ~= nil and wholeWords ~= nil and wholeWords ~= words)
    if short ~= nil and lineCut(parts.text) then call(parts.text, "SetText", lineText(short, words)) end
    state.full = hover and whole or nil
    call(holder, "EnableMouse", hover)
    if not hover then
        onLineLeave()
    elseif state.tipShown then
        onLineEnter(holder)
    end
end

-- Returns the line and its short form for after a warning, which puts the age first so that it is
-- never the part cut off. Nil where no age can be told.
local function lineFor(quote)
    local age = ask("PriceAgeText", quote, nil, true, true)
    if type(age) ~= "string" or age == "" then return nil end
    return BBB.FormatLabel("SELL_SLOT_OWN", "BootyBayBroker · this variant's min buyout · %s", age),
        BBB.FormatLabel("SELL_SLOT_OWN_WARNED", "%s · this variant's min buyout", age)
end

-- ── The pass ────────────────────────────────────────────────────────────────

local function enabled()
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    if not ask("AHSellSlotOffered") then return false end
    return ask("Preference", PREFERENCE) == true
end

-- ── The vendor warning ──────────────────────────────────────────────────────

-- The eleventh return of `GetItemInfo`: whole copper, 0 where no vendor buys the item, nil where
-- the client cannot say.
local function sellPriceOf(get, arg)
    local ok, name, _, _, _, _, _, _, _, _, _, price = pcall(get, arg)
    if not ok or BBB.PlainValue(name) == nil then return nil end
    price = tonumber(BBB.PlainValue(price))
    if not price or price ~= price or price < 0 or price >= 2 ^ 53 then return nil end
    return math.floor(price)
end

-- 0 for goods every merchant refuses (`BBB:MerchantRefuses`), whatever price the client gives.
local function vendorPays(location)
    local get = api("C_Item", "GetItemInfo")
    if not get and callable(rawget(_G, "GetItemInfo")) then get = rawget(_G, "GetItemInfo") end
    local link = BBB.PlainValue(linkOf(location))
    if not get or type(link) ~= "string" then return nil end
    local id = tonumber(link:match("item:(%d+)"))
    local _, bag, slot = call(location, "GetBagAndSlot")
    if ask("MerchantRefuses", id, BBB.PlainValue(bag), BBB.PlainValue(slot)) then return 0 end
    local price = sellPriceOf(get, link)
    if price == nil and not callable(BBB.RetailVariantName) then price = id and sellPriceOf(get, id) or nil end
    return price
end

-- The warning for the unit price in `frame`'s box, or nil: a price under the floor the
-- poster keeps for what a vendor pays (AHPost.lua's AHPostVendorFloor), with what it nets
-- after the cut that floor assumes; then the same said without figures, naming the cut
-- where only the cut puts the price under the vendor's; then that without the cut, for a band
-- too narrow. Never with the bid row shown.
local function warningFor(frame)
    if shown(field(frame, "SecondaryPriceInput")) ~= false then return nil end
    local okItem, location = call(frame, "GetItem")
    if not okItem or type(location) ~= "table"
        or BBB.PlainValue(answer(location, "IsValid")) ~= true then
        return nil
    end
    local price = copper(amountOf(field(frame, "PriceInput")))
    local vendor = vendorPays(location)
    if not price or not vendor or vendor < 1 then return nil end
    local floor = copper(ask("AHPostVendorFloor", vendor))
    local bps = tonumber(ask("AHPostVendorCutBps"))
    if not floor or not bps or bps ~= bps or bps < 0 or bps >= BPS or price >= floor then
        return nil
    end
    -- Rounded down, because the house takes its cut from the whole sale and not from each unit.
    local net = math.floor(price * (BPS - bps) / BPS)
    local netText, vendorText = ask("FormatChatMoney", net), ask("FormatChatMoney", vendor)
    if type(netText) ~= "string" or type(vendorText) ~= "string" then return nil end
    local short = BBB.LocaleLabel("AUC_SOURCE_VENDOR_MORE", "a vendor pays more")
    local clause = price >= vendor
        and BBB.LocaleLabel("AUC_SOURCE_VENDOR_MORE_CUT", "a vendor pays more after the cut") or short
    return BBB.FormatLabel("SELL_SLOT_UNDER_VENDOR", "Nets %s after the cut · a vendor pays %s",
        netText, vendorText), clause, short
end

-- ── The item lock ───────────────────────────────────────────────────────────

-- More slots than this in one bag is read as an empty bag.
local HELD_SLOTS = 200

-- Another carried stack of the same variant, compared by link because the item key cannot name the
-- variant. A variant that cannot be read counts as the same.
local function heldVersion(C, read, bag, slot, record)
    local _, version = C.LinkVersionOf(record.link)
    local scratch = {}
    for _, each in ipairs(C.carriedBags()) do
        for at = 1, C.slotCountOf(read, each, HELD_SLOTS) do
            local live = (each ~= bag or at ~= slot) and C.readSlot(read, each, at, scratch) or nil
            if live ~= nil and live.itemId == record.itemId then
                local _, other = C.LinkVersionOf(live.link)
                if (version == nil or other == nil or other == version) and C.playerHeld(each, at) then
                    return true
                end
            end
        end
    end
    return false
end

local function ownHeld(frame)
    local C = BBB.Containers
    if type(C) ~= "table" then return false end
    local okItem, location = call(frame, "GetItem")
    if not okItem or type(location) ~= "table"
        or BBB.PlainValue(answer(location, "IsValid")) ~= true then
        return false
    end
    local ok, bag, slot = call(location, "GetBagAndSlot")
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    return ok and type(bag) == "number" and type(slot) == "number" and C.playerHeld(bag, slot)
end

-- Returns the lock's words, and true where it is this very stack. Not a price, so it shows with
-- prices off.
local function heldWords(frame)
    local C = BBB.Containers
    if BBB.PlainValue(answer(frame, "IsVisible")) ~= true or type(C) ~= "table" then return nil end
    local okItem, location = call(frame, "GetItem")
    if not okItem or type(location) ~= "table"
        or BBB.PlainValue(answer(location, "IsValid")) ~= true then
        return nil
    end
    local ok, bag, slot = call(location, "GetBagAndSlot")
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    if not ok or type(bag) ~= "number" or type(slot) ~= "number" then return nil end
    if C.playerHeld(bag, slot) then
        return BBB.LocaleLabel("ITEM_LOCK_THIS_STACK", "This item is locked."), true
    end
    local readApi = C.readApi and C.readApi()
    local okRead, record = false, nil
    if readApi then okRead, record = pcall(C.readSlot, readApi, bag, slot) end
    if not okRead or type(record) ~= "table" then return nil end
    local other
    if record.key == nil and record.linkId ~= nil then
        local okWalk, held = pcall(heldVersion, C, readApi, bag, slot, record)
        other = not okWalk or held
    else
        local key = record.key or (record.itemId and "i:" .. record.itemId)
        other = key ~= nil and C.playerHeldKey(key)
    end
    if other then
        return BBB.LocaleLabel("ITEM_LOCK_OTHER_STACK", "Another stack is locked.")
    end
    return nil
end

-- ── The line drawn ──────────────────────────────────────────────────────────

-- A locked stack's words stand alone. A warning or the lock goes before a figure of ours; a warning
-- replaces any other words. A line under another frame's box is left alone.
local function redraw(frame)
    if frame == nil then return end
    local held, own
    -- Retail's lock notice already stands under the Create Auction button in AHSellBait.
    if not callable(BBB.RetailVariantName) then
        held, own = heldWords(frame)
    elseif ownHeld(frame) then
        if state.lineOn == frame then hideLine() end
        return
    end
    if own then return showLine(frame, nil, held) end
    local words, warning, whole, ours, short = nil, nil, nil, false, nil
    if enabled() and BBB.PlainValue(answer(frame, "IsVisible")) == true then
        local item = rawequal(frame, state.frame)
        words = item and state.source or nil
        ours = item and state.sourceOurs and words ~= nil
        local figures, clause, brief = warningFor(frame)
        if figures ~= nil and ours then
            warning, whole, short = clause, words, brief
            words = state.sourceWarned or words
        elseif figures ~= nil then
            words, warning = nil, figures
        end
    end
    if held ~= nil then
        if warning == nil then
            whole = words
            if ours then words = state.sourceWarned or words end
        end
        warning = warning and BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", held, warning) or held
        short = short and BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", held, short) or nil
    end
    if words ~= nil or warning ~= nil then
        showLine(frame, words, warning, whole, short)
    elseif state.lineOn == nil or rawequal(state.lineOn, frame) then
        hideLine()
    end
end

local function setSource(frame, words, ours, warned)
    state.source, state.sourceOurs = words, ours == true and words ~= nil
    state.sourceWarned = state.sourceOurs and warned or nil
    redraw(frame)
end

local function paint(frame, slot, version)
    if slot.kind ~= nil then
        local words, warned = lineFor(slot.quote)
        setSource(frame, words, true, warned)
        return
    end
    -- With no key on the list there are no rows to ask, so the last answer stands.
    if field(frame, "listDisplayedItemKey") ~= nil then
        slot.priorOther = slot.priorPick and priorIsAnotherVariant(frame, version, slot.prior)
            or false
    end
    if slot.priorOther then
        setSource(frame, BBB.LocaleLabel("SELL_SLOT_OTHER",
            "BootyBayBroker · that price is another variant's"))
    else
        setSource(frame, nil)
    end
end

local function autoPopulates()
    local auto = api("C_AuctionHouse", "ShouldAutoPopulatePrice")
    if not auto then return false end
    local ok, populates = pcall(auto)
    return ok and BBB.PlainValue(populates) == true
end

local function write(input, value)
    state.writing = true
    call(input, "SetAmount", value)
    state.writing = false
end

-- Someone other than Blizzard's pass and this file set the box, so this slot is never written
-- again.
local function playerOwns(location)
    local slot = state.slot
    if slot == nil or slot.location ~= location then
        slot = { location = location }
        state.slot = slot
    end
    slot.player = true
    setSource(state.frame, nil)
end

-- `pass`: called inside Blizzard's `UpdatePriceSelection`, so `GetSearchResultPrice` is that pass's
-- own pick.
local function evaluate(frame, pass)
    local input = field(frame, "PriceInput")
    local version = BBB.PlainValue(answer(frame, "IsVisible")) == true and slotVersion(frame)
        or nil
    if version == nil or type(input) ~= "table" then
        if itemLocation() == nil then state.slot = nil end
        setSource(frame, nil)
        return
    end
    local slot = state.slot
    if slot == nil or slot.location ~= version.location then
        slot = { location = version.location }
        state.slot = slot
    end
    local amount = amountOf(input)
    if slot.player or amount == nil then
        setSource(frame, nil)
        return
    end
    -- Who set the box since the last look, noted even while this file may not write.
    if amount ~= slot.box then
        local pick = pass and copper(answer(frame, "GetSearchResultPrice")) or nil
        local default = tonumber(BBB.PlainValue(answer(frame, "GetDefaultPrice")))
        if amount ~= default and amount ~= pick then
            playerOwns(version.location)
            return
        end
        slot.box, slot.prior, slot.priorPick = amount, amount, amount ~= default
        slot.kind, slot.quote, slot.priorOther = nil, nil, nil
    end
    -- The box keeps the game's price for a locked stack.
    if ownHeld(frame) then
        setSource(frame, nil)
        return
    end
    if not enabled() or not autoPopulates()
        or shown(field(frame, "SecondaryPriceInput")) ~= false then
        setSource(frame, nil)
        return
    end
    -- Blizzard clears the key when the frame hides and does not search again when the tab returns,
    -- so there is nothing to decide by: the box stays and its line comes back.
    if field(frame, "listDisplayedItemKey") == nil then
        paint(frame, slot, version)
        return
    end
    local rows = rowsReading(frame, version, false, false)
    if rows and version.retail then
        local now = serverNow()
        if not now or not rows.at or now < rows.at or now - rows.at > 60 then rows = nil end
    end
    local held, heldQuote = nil, nil
    if rows ~= nil and not (rows.own ~= nil and (rows.full or rows.cheapestFirst))
        and not (version.retail and rows.full and not rows.own) then
        held, heldQuote = heldFigure(version)
    end
    local figure, kind = decide(rows, held)
    local quote = kind == "live" and { source = "continuous", asOf = rows.at } or heldQuote
    if figure ~= nil and lineFor(quote) == nil then figure, kind = nil, nil end
    local target = figure ~= nil and grain(figure) or slot.prior
    if target ~= amount then write(input, target) end
    slot.box, slot.kind, slot.quote = target, kind, figure ~= nil and quote or nil
    paint(frame, slot, version)
end

-- ── The hooks ───────────────────────────────────────────────────────────────

-- A look that raises takes the line away.
local function contained(fn, ...)
    if not pcall(fn, ...) then pcall(hideLine) end
end

-- A change that is neither ours nor Blizzard's: a new item, whose location is already set when
-- `SetItem` writes the default, or else the player.
local function boxChanged()
    local slot = state.slot
    if slot ~= nil then
        local location = itemLocation()
        if location ~= nil and location == slot.location then return playerOwns(location) end
        state.slot = nil
    end
    setSource(state.frame, nil)
end

-- The client tells of a text that code set on the next frame, when neither flag stands any more. Then the box still holds
-- the figure this file last saw there; any other is another addon's, which counts as the player's.
local function toldLate(slot, userInput)
    return userInput == false and slot ~= nil and not slot.player and slot.box ~= nil
        and amountOf(field(state.frame, "PriceInput")) == slot.box
end

local function onBoxChanged(_, userInput)
    if state.writing or state.inPass or toldLate(state.slot, BBB.PlainValue(userInput)) then return end
    contained(boxChanged)
end

-- Blizzard's pricing pass starts with this call.
local function onPassStart() state.inPass = true end

local function onPriceSelection(frame)
    local ok = state.broken ~= true and pcall(evaluate, frame, true)
    state.inPass = false
    if not ok then pcall(hideLine) end
end

-- A row chosen outside a pass is the player's pick, if the list really selected it: a click that
-- links the item selects nothing.
local function onRowSelected(list, row)
    if state.inPass or row == nil or not rawequal(answer(list, "GetSelectedEntry"), row) then
        return
    end
    local location = itemLocation()
    if location ~= nil then contained(playerOwns, location) end
end

local function lookNow()
    local frame = state.frame
    if frame == nil or state.broken or not shown(frame) then return end
    if not pcall(evaluate, frame, false) then pcall(hideLine) end
end

local function lookLater()
    state.pending = false
    lookNow()
end

-- Blizzard prices on the same UPDATED event, before or after this frame hears it, so look on the
-- next frame. An added page is looked at now.
local function onResults(event, payload)
    -- A pass that raised can leave `inPass` set.
    state.inPass = false
    local frame = state.frame
    if frame == nil or state.broken then return end
    local listKey = field(frame, "listDisplayedItemKey")
    local identity = keyIdentity(listKey)
    if identity == nil then return end
    local same = keyIdentity(BBB.PlainValue(payload)) == identity
    if callable(BBB.RetailVariantName) and not same then return end
    rowsReading(frame, nil, true, same)
    if state.slot == nil or not shown(frame) then return end
    local after = api("C_Timer", "After")
    if event ~= "ITEM_SEARCH_RESULTS_UPDATED" or not after then return lookNow() end
    if state.pending then return end
    state.pending = pcall(after, 0, lookLater)
end

-- The rows' times stay, as the client's rows do.
local function onHouseHidden()
    state.slot, state.inPass, state.source, state.sourceOurs = nil, false, nil, false
    state.sourceWarned = nil
    hideLine()
end

local function onCommodityChanged()
    contained(redraw, state.commodities)
end

local function onSellFrameHidden(frame)
    if rawequal(state.lineOn, frame) then hideLine() end
end

local function onBidRowShown() onSellFrameHidden(state.frame) end

-- The price box did not change while the bid row stood, so only the line is drawn again.
local function onBidRowHidden() contained(redraw, state.frame) end

local function hookScript(object, script, fn)
    if type(object) ~= "table" then return end
    call(object, "HookScript", script, fn)
end

-- Blizzard's pricing pass, the list's selection, the price boxes, and the frames and bid row
-- showing and hiding. Installed once. The commodity frame is hooked for its line only.
local function install()
    if state.installed then return true end
    local host = ns("AuctionHouseFrame")
    local frame = host and field(host, "ItemSellFrame") or nil
    local list = host and field(host, "ItemSellList") or nil
    local hook = rawget(_G, "hooksecurefunc")
    if type(frame) ~= "table" or type(list) ~= "table" or not callable(hook)
        or not callable(field(frame, "UpdatePriceSelection"))
        or not callable(field(frame, "ClearSearchResultPrice"))
        or not callable(field(list, "SetSelectedEntry")) then
        return false
    end
    state.installed, state.host, state.frame = true, host, frame
    state.broken = not (pcall(hook, frame, "ClearSearchResultPrice", onPassStart)
        and pcall(hook, list, "SetSelectedEntry", onRowSelected)
        and pcall(hook, frame, "UpdatePriceSelection", onPriceSelection))
    local money = field(field(frame, "PriceInput"), "MoneyInputFrame")
    for _, box in ipairs(BOXES) do hookScript(field(money, box), "OnTextChanged", onBoxChanged) end
    hookScript(field(frame, "SecondaryPriceInput"), "OnShow", onBidRowShown)
    hookScript(field(frame, "SecondaryPriceInput"), "OnHide", onBidRowHidden)
    hookScript(frame, "OnShow", lookNow)
    hookScript(frame, "OnHide", onSellFrameHidden)
    hookScript(host, "OnHide", onHouseHidden)
    local goods = field(host, "CommoditiesSellFrame")
    if type(goods) == "table" then
        state.commodities = goods
        local goodsMoney = field(field(goods, "PriceInput"), "MoneyInputFrame")
        for _, box in ipairs(BOXES) do
            hookScript(field(goodsMoney, box), "OnTextChanged", onCommodityChanged)
        end
        hookScript(goods, "OnShow", onCommodityChanged)
        hookScript(goods, "OnHide", onSellFrameHidden)
        if callable(field(goods, "SetItem")) then pcall(hook, goods, "SetItem", onCommodityChanged) end
    end
    call(state.watcher, "RegisterEvent", "ITEM_SEARCH_RESULTS_UPDATED")
    call(state.watcher, "RegisterEvent", "ITEM_SEARCH_RESULTS_ADDED")
    return true
end

local function addonLoaded(name)
    local fn = api("C_AddOns", "IsAddOnLoaded") or rawget(_G, "IsAddOnLoaded")
    if not callable(fn) then return false end
    local ok, loaded = pcall(fn, name)
    return ok and (loaded == true or loaded == 1)
end

local function onWatcherEvent(_, event, payload)
    if event == "ADDON_LOADED" then
        if BBB.PlainValue(payload) == BLIZZARD_ADDON then install() end
    elseif event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_ADDED" then
        onResults(event, payload)
    end
end

-- Switched off, the line goes and the price in the box stays.
local function onSwitched(id)
    if id ~= nil and id ~= PREFERENCE then return end
    if not enabled() then
        hideLine()
        contained(redraw, state.frame)
        return onCommodityChanged()
    end
    lookNow()
    onCommodityChanged()
end

--- Blizzard_AuctionHouseUI loads on demand, so wait for it unless it is already there.
function BBB:InitAHSellSlot()
    if state.watcher == nil then
        state.watcher = false
        local create = rawget(_G, "CreateFrame")
        local ok, frame = false, nil
        if callable(create) then ok, frame = pcall(create, "Frame") end
        if ok and type(frame) == "table" then
            call(frame, "SetScript", "OnEvent", onWatcherEvent)
            call(frame, "RegisterEvent", "ADDON_LOADED")
            state.watcher = frame
        end
        ask("OnPreferenceChanged", onSwitched)
        ask("RegisterPriceSourcesListener", onSwitched)
        -- It is handed the market's key, which `onSwitched` would take for another setting's name.
        ask("RegisterScanSnapshotListener", function() onSwitched() end)
        -- No price or item event follows a change of a lock.
        local C = BBB.Containers
        if type(C) == "table" and callable(C.onLockChange) then
            C.onLockChange(function()
                lookNow()
                contained(redraw, state.frame)
                onCommodityChanged()
            end)
        end
    end
    if addonLoaded(BLIZZARD_ADDON) then install() end
    return state.installed
end

function BBB:AHSellSlotOffered()
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "forever" or version == "retail")
end
