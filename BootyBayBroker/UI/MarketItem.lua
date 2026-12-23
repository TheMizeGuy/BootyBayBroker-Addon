-- UI/MarketItem.lua — the Market's item page (Retail and WoW Forever): a larger view of the
-- item picked in the Market, inside the Market, the one surface that browses. It names no
-- price reader: every figure comes through the seam UI/MarketFrames.lua hands it, the
-- model's one detail quote (UI/Market.lua) and its market value by day, and each figure
-- names its own source and age through the kit's chips. Beside the figures: what a vendor
-- pays, the player's stock at its Ledger cost (Ledger.lua's own records, no price), whether
-- this character knows a recipe that makes it, on WoW Forever the version named by the link the
-- player gave the Market and each he carries, the star and its alert lines where the alerts
-- loaded, and two presses that move no money: Copy link (the item's page on the website, selected
-- for Ctrl+C) and Share (the item and the player's own prices put in the chat box, sent only by the
-- player).

local _, BBB = ...

local UI = BBB.UI
if type(UI) ~= "table" then return end

local label = BBB.LocaleLabel

local K = {}      -- every function of the file
local TEXT = {}   -- every string, as a resolver holding its literal key and fallback

-- At most this many versions are listed.
K.MAX_VERSIONS = 6
K.BY_DAY_PLOT = 28
-- What one line of the game's chat holds, in bytes.
K.CHAT_LINE = 255

-- ── Words ───────────────────────────────────────────────────────────────────

TEXT.buyout = function() return label("MARKET_COL_BUYOUT", "Min buyout") end
TEXT.own = function() return label("MARKET_ITEM_OWN_BUYOUT", "Your own min buyout") end
TEXT.market = function() return label("MARKET_COL_MARKET", "Market value") end
TEXT.lastSeen = function() return label("MARKET_LABEL_LAST_SEEN", "Last seen") end
TEXT.auctions = function() return label("MARKET_COL_AUCTIONS", "Auctions") end
TEXT.vendor = function() return label("MARKET_ITEM_VENDOR", "Vendor pays") end
TEXT.have = function() return label("MARKET_LABEL_HAVE", "You have") end
TEXT.cost = function() return label("MARKET_ITEM_COST", "Average cost") end
TEXT.you = function() return label("MARKET_ITEM_YOU", "you") end
TEXT.versions = function() return label("MARKET_ITEM_VERSIONS", "Your versions") end
TEXT.variants = function() return label("PREF_TOOLTIP_VARIANTS_LABEL", "Variants") end
TEXT.noPrice = function() return label("MARKET_ITEM_NO_PRICE", "no price") end
TEXT.byDay = function() return label("MARKET_LABEL_BY_DAY", "Market value by day") end
TEXT.below = function() return label("MARKET_ITEM_ALERT_BELOW", "Alert below") end
TEXT.above = function() return label("MARKET_ITEM_ALERT_ABOVE", "Alert above") end
TEXT.set = function() return label("MARKET_ITEM_ALERT_SET", "Set") end
TEXT.clear = function() return label("MARKET_ITEM_ALERT_CLEAR", "Clear") end
TEXT.star = function() return label("MARKET_STAR", "Star") end
TEXT.unstar = function() return label("MARKET_UNSTAR", "Unstar") end
TEXT.copy = function() return label("MARKET_ITEM_COPY_LINK", "Copy link") end
TEXT.share = function() return label("MARKET_ITEM_SHARE", "Share") end
TEXT.shareHint = function()
    return label("MARKET_ITEM_SHARE_HINT", "Puts this item in your chat box for you to send.")
end
TEXT.shareBuyout = function(money)
    return BBB.FormatLabel("MARKET_ITEM_SHARE_BUYOUT", "min buyout %s", money)
end
TEXT.shareMarket = function(money)
    return BBB.FormatLabel("MARKET_ITEM_SHARE_MARKET", "market value %s", money)
end
TEXT.shareAny = function(figures)
    return BBB.FormatLabel("MARKET_ITEM_SHARE_ANY", "any variant: %s", figures)
end

function TEXT.join(a, b)
    return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", a, b)
end

-- ── Small helpers ───────────────────────────────────────────────────────────

function K.call(object, method, ...)
    if type(object) ~= "table" then return nil end
    local fn = object[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, object, ...)
    if not ok then return nil end
    return value
end

function K.ask(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

function K.space(token, fallback)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.space) ~= "function" then return fallback end
    local ok, value = pcall(t.space, token)
    return (ok and type(value) == "number") and value or fallback
end

function K.control()
    local t = UI.Theme
    if type(t) == "table" and type(t.control) == "function" then
        local ok, value = pcall(t.control, "md")
        if ok and type(value) == "number" then return value end
    end
    return 22
end

function K.shown(region, shown)
    if type(region) ~= "table" or region._miShown == shown then return end
    region._miShown = shown
    K.call(region, shown and "Show" or "Hide")
end

function K.place(frame, parent, x, y, width, height)
    if type(frame) ~= "table" then return end
    K.call(frame, "ClearAllPoints")
    K.call(frame, "SetPoint", "TOPLEFT", parent, "TOPLEFT", x, y)
    if width ~= nil then K.call(frame, "SetWidth", width) end
    if height ~= nil then K.call(frame, "SetHeight", height) end
end

-- ── Building ────────────────────────────────────────────────────────────────

function K.build(parent, seam)
    if type(seam) ~= "table" or type(seam.quote) ~= "function" then return nil end
    local page = UI.Frame(parent, {})
    if page == nil then return nil end
    page.seam, page.q, page.ownQ, page.shareQ, page.vq = seam, {}, {}, {}, {}
    local ctrl = K.control()
    page.item = UI.ItemCell(page, { interactive = true, size = "large", font = "head" })
    page.star = UI.Button(page, { kind = "secondary", fit = true, height = ctrl,
        onClick = function() K.toggleStar(page) end })
    page.copy = UI.Button(page, { kind = "secondary", fit = true, height = ctrl,
        onClick = function() K.copyLink(page) end })
    K.call(page.copy, "SetWords", TEXT.copy)
    page.share = UI.Button(page, { kind = "secondary", fit = true, height = ctrl,
        onClick = function() K.share(page) end })
    K.call(page.share, "SetWords", TEXT.share)
    if type(UI.AttachTooltip) == "function" and page.share ~= nil then
        pcall(UI.AttachTooltip, page.share, { bodyFn = TEXT.shareHint,
            reasonFn = function() return page.share:Reason() end })
    end
    local body = UI.Stack(page, { scroll = true, gap = "md", scrollBand = "auto" })
    page.body = body
    if body == nil then return nil end
    -- What scrolls is on the stack's canvas, clipped to its frame.
    local host = body:Host()
    if body.scrollFrame then K.call(body.scrollFrame, "SetClipsChildren", true) end
    local prices = UI.FieldRows(host, { labelMin = 110, foldSource = true, still = true })
    page.prices = prices
    if prices then
        prices:AddRow("buyout", { labelResolver = TEXT.buyout, kind = "money", chip = true })
        prices:AddRow("own", { labelResolver = TEXT.own, kind = "money", chip = true })
        prices:AddRow("market", { labelResolver = TEXT.market, kind = "money", chip = true,
            figure = "market" })
        prices:AddRow("lastSeen", { labelResolver = TEXT.lastSeen, kind = "money", chip = true,
            figure = "row" })
        page.count = UI.Value(prices, { width = 44, justify = "LEFT" })
        prices:AddRow("auctions", { labelResolver = TEXT.auctions, kind = "control",
            control = page.count, controlWidth = 44, chip = true, figure = "row" })
        prices:AddRow("vendor", { labelResolver = TEXT.vendor, kind = "money" })
        body:Add(prices, { measure = true })
    end
    -- The versions: a heading, then a row a version, each figure with its own chip.
    page.versionsHead = UI.TextBlock(host, { maxLines = 1, font = "small", color = "text.mid" })
    if page.versionsHead then body:Add(page.versionsHead, { measure = true }) end
    local versions = UI.FieldRows(host, { labelMin = 110, labelMax = 260, foldSource = true,
        still = true })
    page.versions, page.vNames = versions, {}
    if versions then
        for i = 1, K.MAX_VERSIONS do
            versions:AddRow("v" .. i, { kind = "money", chip = true,
                labelResolver = function() return page.vNames[i] or "" end })
        end
        body:Add(versions, { measure = true })
    end
    local yours = UI.FieldRows(host, { labelMin = 110 })
    page.yours = yours
    if yours then
        page.haveValue = UI.Label(yours, { font = "body", color = "text.hi" })
        K.call(page.haveValue, "SetWordWrap", false)
        yours:AddRow("have", { labelResolver = TEXT.have, kind = "control",
            control = page.haveValue })
        yours:AddRow("cost", { labelResolver = TEXT.cost, kind = "money" })
        body:Add(yours, { measure = true })
    end
    page.known = UI.TextBlock(host, { maxLines = 2 })
    if page.known then body:Add(page.known, { measure = true }) end
    K.buildAlerts(page, body, host)
    K.buildByDay(page, body, host)
    return K.methods(page)
end

-- Allow a third row for the buttons when the input and its echo need the width.
function K.buildAlerts(page, body, host)
    local box = UI.Frame(host, {})
    if box == nil then return end
    page.alerts = box
    local ctrl = K.control()
    box.belowLabel = UI.Label(box, { font = "body", color = "text.mid" })
    K.call(box.belowLabel, "SetResolver", TEXT.below)
    box.aboveLabel = UI.Label(box, { font = "body", color = "text.mid" })
    K.call(box.aboveLabel, "SetResolver", TEXT.above)
    if type(UI.MoneyInput) == "function" then
        local function input()
            local field = UI.MoneyInput(box, { height = ctrl, inlineEcho = true,
                onEnter = function() K.setLines(page) end,
                onMode = function()
                    if box.inner then
                        K.layoutAlerts(page, box.inner)
                        K.call(body, "Reflow")
                    end
                end })
            K.call(field and field.placeholder, "SetResolver", function() return "" end)
            return field
        end
        box.below, box.above = input(), input()
    end
    box.set = UI.Button(box, { kind = "secondary", fit = true, height = ctrl,
        onClick = function() K.setLines(page) end })
    K.call(box.set, "SetWords", TEXT.set)
    box.clear = UI.Button(box, { kind = "ghost", fit = true, height = ctrl,
        onClick = function() K.clearLines(page) end })
    K.call(box.clear, "SetWords", TEXT.clear)
    box.spec = { height = 2 * ctrl + K.space("sm", 4) }
    body:Add(box, box.spec)
    -- Why a star or a line the player pressed for was not kept.
    page.alertRefusal = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.hi" })
    if page.alertRefusal then
        body:Add(page.alertRefusal, { measure = true })
        K.shown(page.alertRefusal, false)
    end
end

-- The market value by day, where the delivery carries the item's line (decision 82's
-- figures, drawn as the band draws them).
function K.buildByDay(page, body, host)
    if type(UI.PriceLine) ~= "function" then return end
    local box = UI.Frame(host, {})
    if box == nil then return end
    page.byDayBox = box
    box.title = UI.Label(box, { font = "small", color = "text.mid" })
    K.call(box.title, "SetResolver", TEXT.byDay)
    box.line = UI.PriceLine(box, {})
    box.first = UI.Label(box, { font = "small", color = "text.low" })
    box.last = UI.Label(box, { font = "small", color = "text.low", justify = "RIGHT" })
    page.byDayPoints = {}
    body:Add(box, { height = 14 + K.BY_DAY_PLOT + 14 })
end

-- ── Reading ─────────────────────────────────────────────────────────────────

function K.methods(page)
    function page:ShowItem(id, text)
        self.id = id
        self.link, self.variant = K.linkIn(text, id)
        self.basis = K.costBasis(id)
        self.knownText = K.knownBy(id)
        self.refusalText = nil
        if self.alerts then self.alerts.drawn = nil end
        K.paint(self)
        K.shown(self, true)
        K.call(self.body, "ScrollTo", 0)
        return true
    end
    function page:Refresh()
        if self.id == nil then return false end
        K.paint(self)
        return true
    end
    function page:Close()
        K.shown(self, false)
        K.clear(self)
        return true
    end
    function page:Place(parent, x, y, width, height)
        K.place(self, parent, x, y, width, height)
        K.layout(self, width, height)
        return true
    end
    K.shown(page, false)
    return page
end

-- Every figure and word the page drew goes with it: a hidden region still carries its text.
function K.clear(page)
    page.id, page.basis, page.knownText, page.refusalText = nil, nil, nil, nil
    page.link, page.variant = nil, nil
    K.call(page.item, "SetItem", nil)
    local prices = page.prices
    if prices then
        for _, row in ipairs({ "buyout", "own", "market", "lastSeen", "auctions", "vendor" }) do
            K.call(prices, "SetMoney", row, nil)
            K.call(prices, "SetQuote", row, nil)
            K.call(prices, "ShowRow", row, false)
        end
        K.call(page.count, "BindCount", nil)
    end
    if page.versions then
        for i = 1, K.MAX_VERSIONS do
            page.vNames[i] = nil
            K.call(page.versions, "SetMoney", "v" .. i, nil)
            K.call(page.versions, "SetQuote", "v" .. i, nil)
            K.call(page.versions, "ShowRow", "v" .. i, false)
        end
        K.call(page.versionsHead, "Clear")
    end
    if page.yours then
        K.call(page.haveValue, "SetUntrusted", "")
        K.call(page.yours, "SetMoney", "cost", nil)
    end
    K.call(page.known, "SetUntrusted", "")
    local box = page.alerts
    if box ~= nil then
        K.call(box.below, "SetCopper", nil)
        K.call(box.above, "SetCopper", nil)
        box.drawn = nil
    end
    K.call(page.alertRefusal, "SetUntrusted", "")
    for k in pairs(page.byDayPoints or {}) do page.byDayPoints[k] = nil end
    local byDay = page.byDayBox
    if byDay ~= nil then
        K.call(byDay.line, "Clear")
        K.call(byDay.first, "SetUntrusted", "")
        K.call(byDay.last, "SetUntrusted", "")
    end
end

-- The player's own min buyout as its own figure, where a guildmate's leads the quote.
function K.ownQuote(page, q)
    local own = page.ownQ
    own.buyout, own.source, own.asOf = q.ownBuyout, q.ownSource, q.ownAsOf
    own.fromScan, own.fetchedAt, own.fromPeer, own.peerFrom = q.ownFromScan == true,
        q.fetchedAt, false, nil
    return own
end

-- Ledger.lua's average cost of the units on record, a record and never a price.
function K.costBasis(id)
    local basis = K.ask("LedgerCostBasis")
    local item = type(basis) == "table" and type(basis.items) == "table" and basis.items[id] or nil
    if type(item) ~= "table" or not item.auction or (tonumber(item.units) or 0) <= 0
        or type(item.cost) ~= "number" then
        return nil
    end
    return math.floor(item.cost / item.units + 0.5)
end

-- Whether this character knows a recipe that makes the item, from its own walk, by the
-- recipes its windows have shown making it. Who else on the account knows one is To learn's
-- alone to read.
function K.knownBy(id)
    local store = K.ask("CraftSchematicStore")
    if type(store) ~= "table" or type(store.rows) ~= "table" then return nil end
    for key, row in pairs(store.rows) do
        if type(row) == "table" and row.resultItemId == id and K.ask("CraftKnownLineOf", key) ~= nil then
            return BBB.FormatLabel("MARKET_ITEM_KNOWN_BY", "Known by: %s", TEXT.you())
        end
    end
    return nil
end

-- A version's name off a link of it.
function K.nameIn(link, variant) return link:match("%[(.-)%]") or tostring(variant) end

-- On WoW Forever, the version the page was opened for (`link` names `linked`: the one Share means),
-- then those of the item the player carries, at most K.MAX_VERSIONS together: each version's own
-- figure and chip where the delivery holds one, else no figure. A version is named by its link's
-- words. The third answer says whether he carries every one of them.
function K.versionsOf(id, link, linked)
    local containers = BBB.Containers
    local versionOf = type(containers) == "table" and containers.PriceVariantOf or nil
    if type(versionOf) ~= "function" or K.ask("ItemVersionKind", id) ~= "versions" then
        return {}, {}, true
    end
    local bags = type(containers.carriedBags) == "function" and containers.carriedBags() or { 0 }
    local found, order, his = {}, {}, linked == nil
    if linked ~= nil then found[linked], order[1] = K.nameIn(link, linked), linked end
    local plain = BBB.PlainValue
    for _, bag in ipairs(bags) do
        -- Every answer the client hands back is read through the predicate first: a secret
        -- is no value, so its slot is passed over.
        local okN, n = pcall(containers.numSlots, bag)
        n = okN and tonumber(plain(n)) or nil
        if type(n) ~= "number" or n ~= n or n < 0 or n > 1000 then n = 0 end
        for slot = 1, n do
            local ok, itemId, _, _, _, held = pcall(containers.slotItem, bag, slot)
            itemId, held = ok and plain(itemId) or nil, ok and plain(held) or nil
            if type(itemId) == "number" and itemId == id and type(held) == "string" then
                local okV, variant = pcall(versionOf, held)
                variant = okV and plain(variant) or nil
                if variant ~= nil and variant == linked then his = true end
                if type(variant) == "number" and found[variant] == nil
                    and #order < K.MAX_VERSIONS then
                    found[variant] = K.nameIn(held, variant)
                    order[#order + 1] = variant
                end
            end
        end
    end
    return order, found, his
end

-- A version's own words: its link's name past the item's name, which the page's head
-- already shows (before it on a client that puts the suffix first), else the whole name.
function K.versionWords(id, full)
    local items = _G.C_Item
    local read = type(items) == "table" and items.GetItemNameByID or nil
    if type(read) ~= "function" then return full end
    local ok, base = pcall(read, id)
    base = ok and BBB.PlainValue(base) or nil
    if type(base) ~= "string" or base == "" or #full <= #base + 1 then return full end
    if full:sub(1, #base + 1) == base .. " " then return full:sub(#base + 2) end
    if full:sub(-#base - 1) == " " .. base then return full:sub(1, #full - #base - 1) end
    return full
end

function K.paintVersions(page, id)
    local grid = page.versions
    if grid == nil then return end
    local order, found, his = K.versionsOf(id, page.link, page.variant)
    for i = 1, K.MAX_VERSIONS do
        local variant = order[i]
        local rowId = "v" .. i
        if variant == nil then
            page.vNames[i] = nil
            K.call(grid, "SetMoney", rowId, nil)
            K.call(grid, "SetQuote", rowId, nil)
            K.call(grid, "ShowRow", rowId, false)
        else
            local into = page.vq[i] or {}
            page.vq[i] = into
            local q = page.seam.quote(id, into, variant)
            -- A name off a link: its escape bars taken out, the words the game drew kept.
            local name = K.versionWords(id, (found[variant]:gsub("|", "")))
            local exact = q ~= nil and q.variantExact == true
            local figure = exact and (q.buyout or q.market) or nil
            page.vNames[i] = figure and name or TEXT.join(name, TEXT.noPrice())
            K.call(grid, "SetMoney", rowId, figure)
            K.call(grid, "SetQuote", rowId, figure and q or nil, (exact and not q.buyout) and "market" or nil)
            K.call(grid, "ShowRow", rowId, true)
            local row = K.call(grid, "Row", rowId)
            if type(row) == "table" and row.label ~= nil then K.call(row.label, "Refresh") end
        end
    end
    local any = #order > 0
    K.call(page.versionsHead, any and "SetResolver" or "Clear",
        any and (his and TEXT.versions or TEXT.variants) or nil)
    K.shown(page.versionsHead, any)
    K.shown(grid, any)
end

function K.paint(page)
    local id, seam = page.id, page.seam
    if id == nil then return end
    K.call(page.item, "SetItem", id, seam.qualityOf and seam.qualityOf(id) or nil)
    local q = seam.quote(id, page.q)
    local prices = page.prices
    local priced = q ~= nil and (q.buyout ~= nil or q.market ~= nil)
    if prices then
        K.call(prices, "SetMoney", "buyout", priced and q.buyout or nil)
        K.call(prices, "SetQuote", "buyout", (priced and q.buyout) and q or nil)
        K.call(prices, "ShowRow", "buyout", priced and q.buyout ~= nil)
        local own = priced and q.fromPeer and q.ownBuyout ~= nil
        K.call(prices, "SetMoney", "own", own and q.ownBuyout or nil)
        K.call(prices, "SetQuote", "own", own and K.ownQuote(page, q) or nil)
        K.call(prices, "ShowRow", "own", own)
        K.call(prices, "SetMoney", "market", priced and q.market or nil)
        K.call(prices, "SetQuote", "market", (priced and q.market) and q or nil, "market")
        K.call(prices, "ShowRow", "market", priced and q.market ~= nil)
        local seenFigure = priced and q.lastSeen or nil
        K.call(prices, "SetMoney", "lastSeen", seenFigure)
        K.call(prices, "SetQuote", "lastSeen", seenFigure and q or nil, "row")
        K.call(prices, "ShowRow", "lastSeen", seenFigure ~= nil)
        local count = priced and q.auctions or nil
        K.call(page.count, "BindCount", count)
        K.call(prices, "SetQuote", "auctions", count and q or nil, "row")
        K.call(prices, "ShowRow", "auctions", count ~= nil)
        local vendor = K.ask("VendorSellValue", id)
        vendor = type(vendor) == "number" and vendor > 0 and vendor or nil
        K.call(prices, "SetMoney", "vendor", vendor)
        K.call(prices, "ShowRow", "vendor", vendor ~= nil)
    end
    K.paintVersions(page, id)
    K.paintShare(page)
    local bags, all = 0, 0
    if type(seam.counts) == "function" then bags, all = seam.counts(id) end
    local have = nil
    if (all or 0) > 0 then
        have = (all > bags) and BBB.FormatLabel("MARKET_HAVE_BOTH", "%d in bags, %d in the bank",
            bags, all - bags) or BBB.FormatLabel("AUC_SUB_HAVE", "%d in bags", bags)
    end
    if page.yours then
        K.call(page.haveValue, "SetUntrusted", have or "")
        K.call(page.yours, "ShowRow", "have", have ~= nil)
        K.call(page.yours, "SetMoney", "cost", page.basis)
        K.call(page.yours, "ShowRow", "cost", page.basis ~= nil)
        K.shown(page.yours, have ~= nil or page.basis ~= nil)
    end
    K.call(page.known, "SetUntrusted", page.knownText or "")
    K.shown(page.known, page.knownText ~= nil)
    K.paintStar(page)
    K.paintByDay(page)
    K.call(page.body, "Reflow")
end

-- ── The star and its lines (PriceAlerts.lua) ────────────────────────────────

function K.key(page)
    local seam = page.seam
    if page.id == nil or type(seam.alertsOn) ~= "function" or not seam.alertsOn() then return nil end
    -- An item whose versions differ has no one figure for a line to judge.
    if type(seam.starOffered) == "function" and not seam.starOffered(page.id) then return nil end
    local key = K.ask("AlertItemKey", page.id, nil)
    return key
end

-- A line box is written only when the stored line moved or the page's item did, and never
-- while it holds the keyboard, so a repaint never takes what the player is typing.
function K.paintBox(box, field, key, copper)
    local input = box[field]
    if input == nil then return end
    local drawn = box.drawn
    if drawn ~= nil and drawn.key == key and drawn[field] == copper then return end
    if BBB.PlainValue(K.call(input, "HasFocus")) == true then return end
    K.call(input, "SetCopper", copper)
    if box.drawn == nil or box.drawn.key ~= key then box.drawn = { key = key } end
    box.drawn[field] = copper
end

function K.paintStar(page)
    local key = K.key(page)
    K.shown(page.star, key ~= nil)
    K.shown(page.alerts, key ~= nil)
    local refusal = key ~= nil and page.refusalText or nil
    K.call(page.alertRefusal, "SetUntrusted", refusal or "")
    K.shown(page.alertRefusal, refusal ~= nil)
    if key == nil then return end
    local on = K.ask("IsStarred", key) == true
    K.call(page.star, "SetWords", on and TEXT.unstar or TEXT.star)
    local box = page.alerts
    if box ~= nil then
        local below, above = K.ask("GetAlertLines", key)
        K.paintBox(box, "below", key, below)
        K.paintBox(box, "above", key, above)
    end
end

-- A write's answer: its refusal's sentence stands under the boxes until the next press.
function K.answer(page, ok, why, clear)
    if clear and ok and page.alerts then
        for _, input in ipairs({ page.alerts.below, page.alerts.above }) do
            K.call(input, "SetCopper", nil)
            K.call(input, "ClearFocus")
        end
        page.alerts.drawn = nil
    end
    page.refusalText = (ok == false and type(why) == "string" and why ~= "") and why or nil
    K.paint(page)
end

function K.toggleStar(page)
    local key = K.key(page)
    if key == nil then return end
    local remove = K.ask("IsStarred", key) == true
    local ok, why = K.ask("SetStarred", key, not remove)
    K.answer(page, ok, why, remove)
end

-- A box that does not read stays as typed and writes nothing.
function K.setLines(page)
    local key, box = K.key(page), page.alerts
    if key == nil or box == nil then return end
    for _, field in ipairs({ box.below, box.above }) do
        if K.call(field, "IsValid") == false then
            return K.answer(page, false, K.call(field, "InvalidReason"))
        end
    end
    K.answer(page, K.ask("SetAlertLines", key, K.call(box.below, "GetCopper"),
        K.call(box.above, "GetCopper")))
end

function K.clearLines(page)
    local key = K.key(page)
    if key == nil then return end
    local ok, why = K.ask("SetAlertLines", key, nil, nil)
    K.answer(page, ok, why, true)
end

-- ── The market value by day ─────────────────────────────────────────────────

function K.paintByDay(page)
    local box, seam = page.byDayBox, page.seam
    if box == nil then return end
    local series, endDay = nil, nil
    if type(seam.byDayHeld) == "function" and seam.byDayHeld() and type(seam.byDay) == "function" then
        series, endDay = seam.byDay(page.id, page.byDayPoints)
    end
    local on = type(series) == "table" and type(endDay) == "number"
    K.shown(box, on)
    if not on then return end
    K.call(box.line, "Set", series)
    local first = UI.ShortDate and UI.ShortDate((endDay - 13) * 86400, "!") or ""
    local last = UI.ShortDate and UI.ShortDate(endDay * 86400, "!") or ""
    K.call(box.first, "SetUntrusted", first or "")
    K.call(box.last, "SetUntrusted", last or "")
end

-- ── Copy link and Share ─────────────────────────────────────────────────────

-- The item's page on the website, by the game the client is.
function K.url(id)
    local version = K.ask("GetGameVersion")
    local slug = version == "forever" and "forever" or (version == "retail" and "retail" or nil)
    local base = type(BBB.WEBSITE_URL) == "string" and BBB.WEBSITE_URL or nil
    if slug == nil or base == nil or type(id) ~= "number" then return nil end
    return ("%s/%s/item/%d"):format(base, slug, id)
end

function K.copyLink(page)
    local address = K.url(page.id)
    if address == nil or type(UI.ShowWebsiteAddress) ~= "function" then return false end
    return UI.ShowWebsiteAddress(address) == true
end

-- The whole link of item `id` in `text`, a chat link the player gave the Market, and the version it
-- names (WoW Forever); nil for none.
function K.linkIn(text, id)
    text = BBB.PlainValue(text)
    if type(text) ~= "string" then return nil end
    for link in text:gmatch("|c[^|]*|Hitem:[^|]*|h%[.-%]|h|r") do
        if tonumber(link:match("|Hitem:(%d+)")) == id then
            local read = type(BBB.Containers) == "table" and BBB.Containers.PriceVariantOf or nil
            local ok, variant = false, nil
            if type(read) == "function" then ok, variant = pcall(read, link) end
            return link, ok and variant or nil
        end
    end
    return nil
end

-- Whether the item comes in versions its one held figure does not tell apart, on either client.
function K.comesInVersions(id)
    local deals = BBB.MarketDeals
    if type(deals) ~= "table" or type(deals.versionsDiffer) ~= "function" then return false end
    local ok, differ = pcall(deals.versionsDiffer, BBB, id)
    return ok and differ == true
end

-- The player's own figures for what Share links, the min buyout first, each in words with its age.
-- Never a guildmate's, a listing far under the usual price, a market value nothing supports, nor
-- such a min buyout where a market value can stand for it; and under a link's version that
-- version's own or none.
function K.shareFigures(page)
    local out, q = {}, page.seam.quote(page.id, page.shareQ, page.variant)
    if q == nil or (page.variant ~= nil and q.variantExact ~= true) then return out end
    local function add(words, copper, source, at)
        if type(copper) ~= "number" or copper < 1 then return end
        local money = K.ask("FormatChatMoney", copper)
        local age = K.ask("AgeSinceText", at)
        -- Dated by its arrival alone, a delivery never says when the market was read.
        if at == nil and source == "delivered" then
            age = K.ask("AgeSinceText", q.fetchedAt)
            age = age and BBB.FormatLabel("TOOLTIP_DELIVERY_FETCHED_AGED", "delivered %s", age)
        end
        if type(money) == "string" and type(age) == "string" then
            out[#out + 1] = { words = words(money), age = age }
        end
    end
    local market = not q.marketUnsupported and q.market or nil
    if not (q.ownBuyoutFarUnder or (market and q.ownBuyoutUnsupported)) then
        add(TEXT.shareBuyout, q.ownBuyout, q.ownSource, q.ownAsOf)
    end
    add(TEXT.shareMarket, market, q.marketSource, q.marketAsOf)
    return out
end

-- The first `n` of those figures under our name, dated once where they are as old as each other.
function K.shareWords(figures, n, versions)
    local once, words = true, {}
    for i = 2, n do once = once and figures[i].age == figures[1].age end
    for i = 1, n do
        words[i] = once and figures[i].words or (figures[i].words .. ", " .. figures[i].age)
    end
    local said = table.concat(words, BBB.JoinSeparator())
    if versions then said = TEXT.shareAny(said) end
    return ("%s (%s)"):format(said, once and "BootyBayBroker, " .. figures[1].age or "BootyBayBroker")
end

-- The line Share puts in the chat box: the link the player gave the Market, its version and all,
-- else the item's, and his own figures. Where the line has no room for both, the market value is
-- left out, never the link. nil where he has none. Never sent by the addon.
function K.shareText(page)
    local link = page.link or (type(UI.WholeItemLink) == "function" and UI.WholeItemLink(page.id))
    local figures = K.shareFigures(page)
    if type(link) ~= "string" or #figures == 0 then return nil end
    local versions = page.variant == nil and K.comesInVersions(page.id)
    local text
    for n = #figures, 1, -1 do
        text = link .. BBB.JoinSeparator() .. K.shareWords(figures, n, versions)
        if #text <= K.CHAT_LINE then return text end
    end
    return text
end

function K.paintShare(page)
    if #K.shareFigures(page) > 0 then
        K.call(page.share, "SetReason", nil)
    elseif page.variant ~= nil then
        K.call(page.share, "SetReason", "MARKET_ITEM_SHARE_NONE_VARIANT",
            "You have no price of your own for this variant.")
    else
        K.call(page.share, "SetReason", "MARKET_ITEM_SHARE_NONE",
            "You have no price of your own for this item.")
    end
end

-- Into the chat line the player has open, handed the keyboard as the client does for a link,
-- else a chat line opened holding it; never sent. Never through the client's link inserter,
-- which writes into a focused macro, recipe search or Communities box first and, with no chat
-- line open, into the auction house's search box. The opener is named its chat frame: with
-- none it writes into the client's focus override, a Communities box that took the keyboard.
-- Answers whether the client took it.
function K.toChat(text)
    if type(text) ~= "string" or text == "" then return false end
    local util = rawget(_G, "ChatFrameUtil")
    if type(util) ~= "table" then util = nil end
    local active = util and util.GetActiveWindow or rawget(_G, "ChatEdit_GetActiveWindow")
    if type(active) == "function" then
        local ok, line = pcall(active)
        line = ok and BBB.PlainValue(line) or nil
        if type(line) == "table" and type(line.Insert) == "function"
            and pcall(line.Insert, line, text) then
            K.call(line, "SetFocus")
            return true
        end
    end
    local open = util and util.OpenChat or rawget(_G, "ChatFrame_OpenChat")
    if type(open) ~= "function" then return false end
    local frame = nil
    local last = util and util.GetLastActiveWindow or rawget(_G, "ChatEdit_GetLastActiveWindow")
    if type(last) == "function" then
        local ok, box = pcall(last)
        box = ok and BBB.PlainValue(box) or nil
        local owner = type(box) == "table" and BBB.PlainValue(box.chatFrame) or nil
        if BBB.PlainValue(K.call(owner, "IsShown")) == true then frame = owner end
    end
    if frame == nil then frame = BBB.PlainValue(rawget(_G, "DEFAULT_CHAT_FRAME")) end
    if type(frame) ~= "table" then return false end
    return (pcall(open, text, frame))
end

function K.share(page)
    local text = page.id and K.shareText(page) or nil
    if text == nil then return false end
    return K.toChat(text)
end

-- ── Layout ──────────────────────────────────────────────────────────────────

-- The head: the item, then Star, Copy link and Share on its right where the name keeps
-- room, else on a row of their own under it. The body scrolls under the head.
function K.layout(page, width, height)
    local md, sm, ctrl = K.space("md", 8), K.space("sm", 4), K.control()
    local row = tonumber(UI.ITEM_CELL_LARGE) or 32
    local presses, need = {}, 0
    for _, press in ipairs({ page.share, page.copy, page.star }) do
        if press ~= nil and press._miShown ~= false then
            local w = math.ceil(tonumber(K.call(press, "FitWidth")) or 80)
            presses[#presses + 1] = { press = press, w = w }
            need = need + w + sm
        end
    end
    local inner = width - 2 * md
    local below = inner - need < 160
    local headH = row + (below and (sm + ctrl) or 0)
    local right = width - md
    for _, entry in ipairs(presses) do
        right = right - entry.w
        local y = below and -(md + row + sm) or -(md + (row - ctrl) / 2)
        K.place(entry.press, page, right, y, entry.w, ctrl)
        right = right - sm
    end
    local itemRight = below and (width - md) or (right - md)
    K.place(page.item, page, md, -md, math.max(48, itemRight - md), row)
    K.layoutAlerts(page, inner)
    K.layoutByDay(page, inner)
    local top = md + headH + md
    K.place(page.body, page, md, -top, inner, math.max(1, height - top))
    K.call(page.body, "Reflow")
end

-- Use a full gold, silver and copper amount in the field's body face. The
-- table's narrower number face and smaller price range would clip the echo.
function K.alertFieldSample() return K.ask("FormatMoney", BBB.LOCAL_MAX_MONEY_COPPER - 1) end
function K.alertCoinSample() return K.ask("FormatMoneyIcons", BBB.LOCAL_MAX_MONEY_COPPER - 1) end

function K.alertWidths(box, sm, md)
    if type(UI.MoneyInCoins) == "function" and UI.MoneyInCoins(box.below) then
        return UI.MoneyInputWidth(box.below, 110), 0
    end
    if not box.probe then
        box.probe = UI.Label(box, { font = "body", hideOnRefusal = false })
        K.call(box.probe, "Hide")
    end
    local probe = box.probe
    if not probe or type(UI.TextWidth) ~= "function" then return 110, 144 end
    probe:SetResolver(K.alertFieldSample)
    local field = math.ceil(UI.TextWidth(probe, 0)) + 2 * md
    probe:SetResolver(K.alertCoinSample)
    local echo = math.ceil(UI.TextWidth(probe, 0)) + md
    probe:Clear()
    return math.max(110, field), echo + sm
end

function K.layoutAlerts(page, inner)
    local box = page.alerts
    if box == nil then return end
    box.inner = inner
    local sm, md, ctrl = K.space("sm", 4), K.space("md", 8), K.control()
    local labelW = 0
    for _, region in ipairs({ box.belowLabel, box.aboveLabel }) do
        local w = type(UI.TextWidth) == "function" and UI.TextWidth(region, 0) or 80
        if w > labelW then labelW = w end
    end
    labelW = math.ceil(labelW)
    local boxW, echo = K.alertWidths(box, sm, md)
    local x = labelW + md
    K.place(box.belowLabel, box, 0, -(ctrl - 14) / 2, labelW, 14)
    K.place(box.below, box, x, 0, boxW, ctrl)
    K.place(box.aboveLabel, box, 0, -(ctrl + sm) - (ctrl - 14) / 2, labelW, 14)
    K.place(box.above, box, x, -(ctrl + sm), boxW, ctrl)
    local px = x + boxW + echo + md
    local setW = math.ceil(tonumber(K.call(box.set, "FitWidth")) or 48)
    local clearW = math.ceil(tonumber(K.call(box.clear, "FitWidth")) or 48)
    local line = ctrl + sm
    if px + setW + sm + clearW > inner then
        px, line = math.min(x, math.max(0, inner - setW - sm - clearW)), 2 * line
    end
    local room = math.max(1, inner - x - boxW - sm)
    K.call(box.below and box.below.echo, "SetWidth", room)
    local above = line > ctrl + sm and room or math.min(room, math.max(1, echo - sm))
    K.call(box.above and box.above.echo, "SetWidth", above)
    K.place(box.set, box, px, -line, setW, ctrl)
    K.place(box.clear, box, px + setW + sm, -line, clearW, ctrl)
    box.spec.height = line + ctrl
end

function K.layoutByDay(page, inner)
    local box = page.byDayBox
    if box == nil then return end
    K.place(box.title, box, 0, 0, inner, 14)
    K.place(box.line, box, 0, -14, inner, K.BY_DAY_PLOT)
    local half = math.floor(inner / 2)
    K.place(box.first, box, 0, -(14 + K.BY_DAY_PLOT), half, 14)
    K.place(box.last, box, inner - half, -(14 + K.BY_DAY_PLOT), half, 14)
end

-- ── The one published table ─────────────────────────────────────────────────

--- The item page's builder, for UI/MarketFrames.lua: `build(parent, seam)` answers a frame
--- with ShowItem(id, text), Refresh(), Place(parent, x, y, width, height) and Close(), or nil.
--- `text`, optional: what the player gave the Market to look for, whose link of that item Share
--- names, version and all.
--- `seam` carries `quote(id, into, variant)`, `byDay(id, into)`, `byDayHeld()`,
--- `qualityOf(id)`, `counts(id)` and `alertsOn()`.
UI.MarketItemPage = { build = K.build }
-- Share's way into the chat line, which the Ledger's Profit view takes too.
UI.PutInChatLine = K.toChat
