-- AHSellSlot.lua — WoW Forever: the price the game's own Sell slot fills in for a piece of
-- gear is the cheapest listing of ANY of its variants (the sell search clears the key's
-- suffix and level, and the frame takes the cheapest row it loaded). Here that figure is
-- replaced by the min buyout of the variant in the slot, with one line of ours under the
-- box naming where the figure came from and how old it is. For any item in the Sell tab's
-- item or commodity frame, that line also warns while the price in the box would net less
-- after the house's cut than a vendor pays: ahead of our words where the box holds our
-- figure, in place of any other words. docs/addon-design.md decision 60.
-- Read-only toward Blizzard: only `hooksecurefunc` and `HookScript`, no field written on
-- any Blizzard table, no auction-house search of our own. The one write is
-- `PriceInput:SetAmount`, and only over a figure nobody typed or picked and never over a
-- stack the player locked; the warning writes nothing.

local _, BBB = ...

local BLIZZARD_ADDON = "Blizzard_AuctionHouseUI"
local COPPER_PER_SILVER = 100
local PREFERENCE = "sell.slot"
local SEEN_KEYS = 64
local BPS = 10000
local WARN_INK = "E0A33E"
local BOXES = { "GoldBox", "SilverBox", "CopperBox" }

-- The line's place, from Blizzard_AuctionHouseSellFrame.xml: PriceInput is a 200x30 row
-- of a VerticalLayoutFrame (spacing 15) whose MoneyInputFrame (33 tall, centred 2 below
-- the row's middle) hangs 3.5 under the row, and the Duration row starts 15 under it. The
-- line's top sits just under the box, its 10-point face inside the band; its width is the
-- sell frame's 363 less the layout's padding (11 and 10).
local LINE = { DROP = -4, HEIGHT = 10, WIDTH = 342, FONT = "GameFontDisableSmall",
    LEVEL = 10 }

local function callable(value) return type(value) == "function" end

-- A method call on an object we do not own, contained: `ok, result`.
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

-- A whole number of copper above zero, else nil.
local function copper(value)
    value = tonumber(value)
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

-- True or false, or nil where the client answered a secret: a slot that cannot be read is
-- never written.
local function shown(object)
    local value = answer(object, "IsShown")
    if value ~= nil and BBB.PlainValue(value) == nil then return nil end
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
    -- A hook that would not go in: the file stays inert.
    broken = false,
    host = nil,
    frame = nil,
    -- Blizzard's commodity sell frame, where the house has one: the warning alone.
    commodities = nil,
    watcher = nil,
    line = nil,
    -- The sell frame whose box the line stands under, nil while none is drawn.
    lineOn = nil,
    -- The line's whole words while it is cut or says a short form, for its hover; whether
    -- that hover is up.
    full = nil,
    tipShown = false,
    -- Decision 60's words for the item sell frame's line, nil for none, and whether they
    -- name a figure this file put in the box: the warning leads those as a clause, and
    -- stands in place of any other words while it holds.
    source = nil,
    sourceOurs = false,
    -- Our words' form after the warning's clause: the age first, without the brand.
    sourceWarned = nil,
    -- Inside our own SetAmount: its OnTextChanged is ours.
    writing = false,
    -- A look at the slot is due on the next frame.
    pending = false,
    -- Inside one of Blizzard's pricing passes (from its ClearSearchResultPrice to the
    -- pass's end): a change to the box or a row selected outside one is not Blizzard's.
    inPass = false,
    -- The slot this file looks after, one item put in it: `location` (its ItemLocation),
    -- `box` (what the box holds as far as this file knows: Blizzard's figure or ours),
    -- `prior` (the last figure Blizzard put there itself) and `priorPick` (that it was its
    -- pick of a row), `kind` and `quote` (ours: "live" or "held", and what dates it), and
    -- `player` (the player set the box: never touched again).
    slot = nil,
    -- Each sell-list key's rows as last read: `{ print, at }`, `at` when they arrived, nil
    -- where no results event has been heard for them. Kept across visits: the client keeps
    -- its rows too.
    seen = {},
    seenCount = 0,
}

-- ── What the slot holds ─────────────────────────────────────────────────────

local function linkOf(location)
    local read = api("C_Item", "GetItemLink")
    if read then
        local ok, link = pcall(read, location)
        if ok and type(link) == "string" then return link end
    end
    local ok, bag, slot = call(location, "GetBagAndSlot")
    local info = api("C_Container", "GetContainerItemInfo")
    if ok and type(bag) == "number" and type(slot) == "number" and info then
        local okInfo, record = pcall(info, bag, slot)
        if okInfo and type(record) == "table" and type(record.hyperlink) == "string" then
            return record.hyperlink
        end
    end
    return nil
end

-- The price variant a link names (Containers.PriceVariantOf), with the link's own id;
-- nil, nil for a link that names none.
local function variantOf(link)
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

-- The slot's item as one variant of gear that rolls them: `{ link, itemId, variant,
-- suffix, location }` (`suffix` the house's, nil where the shipped table cannot say).
local function slotVersion(frame)
    local ok, location = call(frame, "GetItem")
    if not ok or type(location) ~= "table" or answer(location, "IsValid") ~= true then
        return nil
    end
    local link = linkOf(location)
    local variant, itemId = variantOf(link)
    if not variant or not itemId or ask("ItemVersionKind", itemId) ~= "versions" then
        return nil
    end
    local okVersion, id, suffix = pcall(BBB.ItemVersionOfLink, BBB, link)
    if not okVersion or id ~= itemId or type(suffix) ~= "number" then suffix = nil end
    return { link = link, itemId = itemId, variant = variant, suffix = suffix,
        location = location }
end

-- ── The rows Blizzard loaded ────────────────────────────────────────────────

-- Whether one of the rows Blizzard loaded is the slot's variant: its link names it and
-- its key's suffix is none or the variant's own. A row with no link is not counted.
local function sameVersion(info, version)
    if type(info) ~= "table" or type(info.itemLink) ~= "string" then return false end
    local variant, id = variantOf(info.itemLink)
    if id ~= version.itemId or variant ~= version.variant then return false end
    local key = info.itemKey
    local suffix = type(key) == "table" and tonumber(key.itemSuffix or 0) or nil
    if suffix == nil then return false end
    return suffix == 0 or (version.suffix ~= nil and suffix == version.suffix)
end

-- One key's cells as one string.
local function keyIdentity(key)
    if type(key) ~= "table" then return nil end
    return ("%s:%s:%s:%s"):format(tonumber(key.itemID) or 0, tonumber(key.itemLevel) or 0,
        tonumber(key.itemSuffix) or 0, tonumber(key.battlePetSpeciesID) or 0)
end

local function fullSet(key)
    local full = api("C_AuctionHouse", "HasFullItemSearchResults")
    if not full then return false end
    local ok, all = pcall(full, key)
    return ok and all == true
end

-- Whether the context's first sort is by buyout, cheapest first, which loads the cheapest
-- rows first.
local function cheapestFirst(frame)
    local okContext, context = call(frame, "GetSearchContext")
    if not okContext or context == nil then return false end
    local sorts = answer(state.host, "GetSortsForContext", context)
    local first = type(sorts) == "table" and field(sorts, 1) or nil
    local enum = ns("Enum")
    local order = enum and field(enum, "AuctionHouseSortOrder") or nil
    local buyout = type(order) == "table" and field(order, "Buyout") or nil
    return type(first) == "table" and buyout ~= nil and field(first, "sortOrder") == buyout
        and field(first, "reverseSort") ~= true
end

-- The rows under the sell list's own key, each read once: `fn(info)` per row. Answers the
-- key, or nil where the list shows no key.
local function eachRow(frame, fn)
    local key = field(frame, "listDisplayedItemKey")
    if type(key) ~= "table" then return nil end
    local count, info = api("C_AuctionHouse", "GetNumItemSearchResults"),
        api("C_AuctionHouse", "GetItemSearchResultInfo")
    if not count or not info then return nil end
    local ok, n = pcall(count, key)
    n = ok and tonumber(n) or 0
    for i = 1, math.min(n, 5000) do
        local okRow, row = pcall(info, key, i)
        if okRow and type(row) == "table" then fn(row) end
    end
    return key
end

-- When the rows under `identity`, reading `print` now, arrived: the stamp they were seen
-- with while they read the same; rows that read otherwise arrived with a results event
-- (`heard`), and stay undated until one is heard. `fresh`: an answer under this very key.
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

-- What the rows Blizzard loaded say now, for the slot's variant where `version` is given:
-- `count`, `own` (the cheapest buyout of the variant's rows), `dearest` (the dearest
-- buyout of any row), `full`, `cheapestFirst`, `at` (when they arrived). nil where the
-- list shows no key. `heard`/`fresh` as dateRows takes them.
local function rowsReading(frame, version, heard, fresh)
    local reading, ids, sum, first, last = { count = 0 }, 0, 0, 0, 0
    local key = eachRow(frame, function(row)
        reading.count = reading.count + 1
        local id = tonumber(row.auctionID) or 0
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
    if version ~= nil and tonumber(key.itemID) ~= version.itemId then return nil end
    local identity = keyIdentity(key)
    -- `%.0f`, never `%d`: the client refuses an integer conversion at or past 2^31, and
    -- a few dozen auction ids add up past it.
    local print = ("%.0f:%.0f:%.0f:%.0f:%.0f"):format(reading.count, ids, sum, first, last)
    reading.at = dateRows(identity, print, heard, fresh)
    reading.identity = identity
    reading.full = fullSet(key)
    reading.cheapestFirst = cheapestFirst(frame)
    return reading
end

-- Whether Blizzard's figure `prior` is a row naming another variant of the slot's item and
-- no row of this variant at that price.
local function priorIsAnotherVariant(frame, version, prior)
    local other, own = false, false
    eachRow(frame, function(row)
        if copper(row.buyoutAmount) ~= prior then return end
        if sameVersion(row, version) then
            own = true
        elseif type(row.itemLink) == "string" then
            local variant, id = variantOf(row.itemLink)
            if id == version.itemId and variant ~= nil and variant ~= version.variant then
                other = true
            end
        end
    end)
    return other and not own
end

-- ── The held figure ─────────────────────────────────────────────────────────

-- Whether the open house is a WoW Forever goblin house, which the delivered figures (the
-- player's faction house's) do not describe.
local function goblinHouse()
    return ask("IsNeutralAuctionHouse") == true
end

-- The held figure: the delivered min buyout of exactly this variant, the player's own
-- sources' (another player's figure never prices a post), supported by its row, read
-- within HELD_VERDICT_MAX_AGE_SECONDS. Answers `copper, quote` with the quote led by it.
local function heldFigure(version)
    if goblinHouse() then return nil end
    local quote = ask("ItemPriceQuote", version.itemId, nil, version.variant)
    if type(quote) ~= "table" or quote.variantExact ~= true then return nil end
    if quote.fromPeer then
        local own = {}
        for key, value in pairs(quote) do own[key] = value end
        own.buyout, own.fromScan = quote.ownBuyout, quote.ownFromScan == true
        own.source, own.asOf = quote.ownSource, quote.ownAsOf
        own.fromPeer, own.peerFrom = false, nil
        own.buyoutUnsupported = quote.ownBuyoutUnsupported == true
        quote = own
    end
    local figure = copper(quote.buyout)
    if not figure or quote.buyoutUnsupported then return nil end
    local at, now = ask("QuoteFigureStamp", quote), ask("ServerNow")
    local maxAge = tonumber(BBB.HELD_VERDICT_MAX_AGE_SECONDS)
    if type(at) ~= "number" or type(now) ~= "number" or not maxAge or now - at > maxAge then
        return nil
    end
    return figure, quote
end

-- ── The decision ────────────────────────────────────────────────────────────

-- THE ONE RULE, a pure function of what is loaded now: `figure, kind`, or nil where the
-- box should hold Blizzard's own figure. Rows that hold the cheapest listing there is
-- (every row loaded, or cheapest first) price the variant from its own rows; where they
-- do not, the held figure does, only once the house has answered and only where nothing
-- loaded contradicts it: not above a loaded row of the variant, and, where a cheapest-
-- first part holds none of it, not under its dearest row (every listing left costs at
-- least that).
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

-- The figure as this house takes it: whole silver, at least one, where copper is not.
local function grain(value)
    local supports = api("C_AuctionHouse", "SupportsCopperValues")
    local ok, copperValues = false, false
    if supports then ok, copperValues = pcall(supports) end
    if ok and copperValues == true then return value end
    return math.max(COPPER_PER_SILVER, math.floor(value / COPPER_PER_SILVER) * COPPER_PER_SILVER)
end

-- ── The line ────────────────────────────────────────────────────────────────

local function tooltip() return ns("GameTooltip") end

-- A cut line says itself whole on hover.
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

-- Whether the line's text runs past its band: the client's own answer, else its whole
-- width against the band's.
local function lineCut(text)
    local cut = BBB.PlainValue(answer(text, "IsTruncated"))
    if cut ~= nil then return cut == true end
    local whole = tonumber(BBB.PlainValue(answer(text, "GetUnboundedStringWidth")))
    return whole ~= nil and whole == whole and whole > LINE.WIDTH
end

-- Draw the line under `frame`'s price box, on the house's own strata above the box:
-- `warning` in the warning ink, then `words` in the line's own ink, either alone. The
-- warning leads so that a band too narrow for both cuts the words, never the warning.
-- `whole`, where the words after a warning are a short form of other words, is what the
-- hover says after the warning, cut or not.
local function showLine(frame, words, warning, wholeWords)
    local parts = lineParts()
    local input = field(frame, "PriceInput")
    if not parts or type(input) ~= "table"
        or (type(words) ~= "string" and type(warning) ~= "string") then
        hideLine()
        return
    end
    local drawn = warning and BBB.PaletteText("state", "warn", WARN_INK, warning) or words
    local whole = warning or words
    if words and warning then
        drawn = BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", drawn, words)
        whole = BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", warning, wholeWords or words)
    end
    local holder = parts.frame
    call(holder, "ClearAllPoints")
    call(holder, "SetPoint", "TOPLEFT", input, "BOTTOMLEFT", 0, LINE.DROP)
    local strata = BBB.PlainValue(answer(state.host, "GetFrameStrata"))
    if type(strata) == "string" then call(holder, "SetFrameStrata", strata) end
    local level = tonumber(BBB.PlainValue(answer(input, "GetFrameLevel")))
    if level then call(holder, "SetFrameLevel", level + LINE.LEVEL) end
    call(parts.text, "SetText", drawn)
    call(holder, "Show")
    state.lineOn = frame
    local hover = lineCut(parts.text)
        or (warning ~= nil and wholeWords ~= nil and wholeWords ~= words)
    state.full = hover and whole or nil
    call(holder, "EnableMouse", hover)
    if not hover then
        onLineLeave()
    elseif state.tipShown then
        onLineEnter(holder)
    end
end

-- The line for a figure whose quote dates it, its age read now, and the words that follow
-- the vendor warning's clause: the age first, so a band too narrow for the clause and the
-- whole line cuts the source's tail and never the age. nil where none can be said.
local function lineFor(quote)
    local age = ask("PriceAgeText", quote, nil, true, true)
    if type(age) ~= "string" or age == "" then return nil end
    return BBB.FormatLabel("SELL_SLOT_OWN", "BootyBayBroker · this variant's min buyout · %s", age),
        BBB.FormatLabel("SELL_SLOT_OWN_WARNED", "%s · this variant's min buyout", age)
end

-- ── The pass ────────────────────────────────────────────────────────────────

local function enabled()
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    if ask("GetGameVersion") ~= "forever" then return false end
    return ask("Preference", PREFERENCE) == true
end

-- ── The vendor warning ──────────────────────────────────────────────────────

-- GetItemInfo's eleventh return for `arg`, read plain: whole copper, 0 where no vendor
-- buys it, nil where the client cannot say.
local function sellPriceOf(get, arg)
    local ok, name, _, _, _, _, _, _, _, _, _, price = pcall(get, arg)
    if not ok or BBB.PlainValue(name) == nil then return nil end
    price = tonumber(BBB.PlainValue(price))
    if not price or price ~= price or price < 0 or price >= 2 ^ 53 then return nil end
    return math.floor(price)
end

-- What a vendor pays for one of the item at `location`: its link's figure, else its id's.
local function vendorPays(location)
    local get = api("C_Item", "GetItemInfo")
    if not get and callable(rawget(_G, "GetItemInfo")) then get = rawget(_G, "GetItemInfo") end
    local link = BBB.PlainValue(linkOf(location))
    if not get or type(link) ~= "string" then return nil end
    local price = sellPriceOf(get, link)
    if price == nil then
        local id = tonumber(link:match("item:(%d+)"))
        price = id and sellPriceOf(get, id) or nil
    end
    return price
end

-- The warning for the unit price in `frame`'s box, or nil: a price under the floor the
-- poster keeps for what a vendor pays (AHPost.lua's AHPostVendorFloor), with what it nets
-- after the cut that floor assumes; then the same said without figures, naming the cut
-- where only the cut puts the price under the vendor's. Never with the bid row shown.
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
    -- Rounded down: the house cuts a whole sale, not each unit.
    local net = math.floor(price * (BPS - bps) / BPS)
    local netText, vendorText = ask("FormatChatMoney", net), ask("FormatChatMoney", vendor)
    if type(netText) ~= "string" or type(vendorText) ~= "string" then return nil end
    local clause = price >= vendor
        and BBB.LocaleLabel("AUC_SOURCE_VENDOR_MORE_CUT", "vendor pays more after cut")
        or BBB.LocaleLabel("AUC_SOURCE_VENDOR_MORE", "vendor pays more")
    return BBB.FormatLabel("SELL_SLOT_UNDER_VENDOR", "Nets %s after the cut · a vendor pays %s",
        netText, vendorText), clause
end

-- ── The item lock ───────────────────────────────────────────────────────────

-- The most slots one carried bag may claim before the walk below reads it as empty.
local HELD_SLOTS = 200

-- Whether another carried stack of the version `record` (bag, slot) holds is locked, where
-- its key cannot name the version: told apart by the one bonus list each link names, and
-- a version either link leaves unread counted as the same.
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

-- Whether `frame`'s slot holds a stack the player locked.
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

-- The lock's clause for `frame`'s slot: its stack locked (and true), or another carried
-- stack of its item; nil for neither. Not a price, so it stands with prices off.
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
        return BBB.LocaleLabel("ITEM_LOCK_OTHER_STACK", "A stack of this is locked.")
    end
    return nil
end

-- ── The line drawn ──────────────────────────────────────────────────────────

-- The one line under `frame`'s box: decision 60's words for the item sell frame, else
-- none. While the warning or the lock's clause holds, a figure this file put in the box keeps
-- its age and source after the clause, the age first, its whole words on hover; any other
-- price shows the warning's figures in place of any words. Over a locked stack the clause is
-- the line, alone. A line under another frame's box is left alone.
local function redraw(frame)
    if frame == nil then return end
    local held, own = heldWords(frame)
    if own then return showLine(frame, nil, held) end
    local words, warning, whole, ours = nil, nil, nil, false
    if enabled() and BBB.PlainValue(answer(frame, "IsVisible")) == true then
        local item = rawequal(frame, state.frame)
        words = item and state.source or nil
        ours = item and state.sourceOurs and words ~= nil
        local figures, clause = warningFor(frame)
        if figures ~= nil and ours then
            warning, whole = clause, words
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
    end
    if words ~= nil or warning ~= nil then
        showLine(frame, words, warning, whole)
    elseif state.lineOn == nil or rawequal(state.lineOn, frame) then
        hideLine()
    end
end

-- Decision 60's words for the item sell frame (nil for none), `ours` where they name the
-- figure this file put in the box, with their form after the vendor warning's clause, and
-- the line drawn again.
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
    -- With no key on the list there are no rows to ask, and the last answer stands.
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
    return ok and populates == true
end

local function write(input, value)
    state.writing = true
    call(input, "SetAmount", value)
    state.writing = false
end

-- The player (or anything but Blizzard's pass and this file) set the box of the slot in
-- `location`: that slot is never touched again.
local function playerOwns(location)
    local slot = state.slot
    if slot == nil or slot.location ~= location then
        slot = { location = location }
        state.slot = slot
    end
    slot.player = true
    setSource(state.frame, nil)
end

-- One look at the slot (`pass`: inside Blizzard's UpdatePriceSelection, so
-- GetSearchResultPrice is that pass's own pick). The box holds Blizzard's figure or ours;
-- the rule decides which, and the box is set to it where they differ.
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
    -- Who set the box since the last look, kept whether or not this file may write.
    if amount ~= slot.box then
        local pick = pass and copper(answer(frame, "GetSearchResultPrice")) or nil
        local default = tonumber(answer(frame, "GetDefaultPrice"))
        if amount ~= default and amount ~= pick then
            playerOwns(version.location)
            return
        end
        slot.box, slot.prior, slot.priorPick = amount, amount, amount ~= default
        slot.kind, slot.quote, slot.priorOther = nil, nil, nil
    end
    -- A locked stack takes no price of ours: the box keeps the game's.
    if ownHeld(frame) then
        setSource(frame, nil)
        return
    end
    if not enabled() or not autoPopulates()
        or shown(field(frame, "SecondaryPriceInput")) ~= false then
        setSource(frame, nil)
        return
    end
    -- No key on the list (Blizzard's OnHide clears it, and the Sell tab taken again searches
    -- nothing): no reading to decide by, so the box stays as it is and its line comes back.
    if field(frame, "listDisplayedItemKey") == nil then
        paint(frame, slot, version)
        return
    end
    local rows = rowsReading(frame, version, false, false)
    local held, heldQuote = nil, nil
    if rows ~= nil and not (rows.own ~= nil and (rows.full or rows.cheapestFirst)) then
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

-- `fn(...)` contained: one that raises takes the line away.
local function contained(fn, ...)
    if not pcall(fn, ...) then pcall(hideLine) end
end

-- A change to the box that is neither ours nor inside Blizzard's pass: the item put in
-- anew (SetItem writes its default with the new location already set), else the player.
-- Either way the line is drawn again for what the box holds now.
local function boxChanged()
    local slot = state.slot
    if slot ~= nil then
        local location = itemLocation()
        if location ~= nil and location == slot.location then return playerOwns(location) end
        state.slot = nil
    end
    setSource(state.frame, nil)
end

local function onBoxChanged()
    if state.writing or state.inPass then return end
    contained(boxChanged)
end

-- Blizzard's pricing pass starts with ClearSearchResultPrice.
local function onPassStart() state.inPass = true end

local function onPriceSelection(frame)
    local ok = state.broken ~= true and pcall(evaluate, frame, true)
    state.inPass = false
    if not ok then pcall(hideLine) end
end

-- A row selected outside a pass is the player's pick, where the list really took it (a
-- linking click is refused by Blizzard's own callback and selects nothing).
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

-- Rows arrived: those under the sell list's own key are dated, and a slot this file looks
-- after is looked at again, whatever key the event names. Blizzard prices on its own
-- UPDATED, before or after this frame hears it, so an UPDATED is looked at on the next
-- frame, after both; a page added is looked at now.
local function onResults(event, payload)
    -- No pass is running between events; a pass that raised left its marker behind.
    state.inPass = false
    local frame = state.frame
    if frame == nil or state.broken then return end
    local listKey = field(frame, "listDisplayedItemKey")
    local identity = keyIdentity(listKey)
    if identity == nil then return end
    rowsReading(frame, nil, true, keyIdentity(payload) == identity)
    if state.slot == nil or not shown(frame) then return end
    local after = api("C_Timer", "After")
    if event ~= "ITEM_SEARCH_RESULTS_UPDATED" or not after then return lookNow() end
    if state.pending then return end
    state.pending = pcall(after, 0, lookLater)
end

-- The house closed: the slot goes with it (the rows' dates stay, as the client's rows do).
local function onHouseHidden()
    state.slot, state.inPass, state.source, state.sourceOurs = nil, false, nil, false
    state.sourceWarned = nil
    hideLine()
end

-- The commodity frame's box moved, its item changed or it came into view.
local function onCommodityChanged()
    contained(redraw, state.commodities)
end

-- A sell frame hidden takes the line with it, where the line is under its box.
local function onSellFrameHidden(frame)
    if rawequal(state.lineOn, frame) then hideLine() end
end

local function onBidRowShown() onSellFrameHidden(state.frame) end

-- The bid row hidden again leaves the price box as it was: the line is drawn for it.
local function onBidRowHidden() contained(redraw, state.frame) end

local function hookScript(object, script, fn)
    if type(object) ~= "table" then return end
    call(object, "HookScript", script, fn)
end

-- The hooks, once, on the loaded frames: Blizzard's pricing pass and where it starts, the
-- sell list's selection, the box's three edit boxes, the bid row and the sell frame each
-- coming and going (the Buy tab and back keeps the slot) and the house closing; and, for
-- the warning, the commodity frame's three edit boxes, its item and its coming and going.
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
        if payload == BLIZZARD_ADDON then install() end
    elseif event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_ADDED" then
        onResults(event, payload)
    end
end

-- The switch or the kill switch moved: off, the line goes at once and the box and the
-- slot stay as they are; on again, the slot is looked at.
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

--- Watch for Blizzard_AuctionHouseUI (load-on-demand) and hook it once it is loaded,
--- now where it already is.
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
        -- A lock pressed or released with a sell frame open: the slot is looked at again and
        -- its clause drawn again.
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

--- Whether this client offers the Sell slot's price: WoW Forever, where the file loads.
function BBB:AHSellSlotOffered()
    if not self.IN_GAME_PRICE_DELIVERY_ENABLED then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever"
end
