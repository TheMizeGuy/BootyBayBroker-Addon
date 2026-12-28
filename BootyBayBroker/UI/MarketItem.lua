-- UI/MarketItem.lua — the Market's item page (Retail and WoW Forever): a larger view of the
-- item picked in the Market, inside the Market, the one surface that browses. It names no
-- price reader: every figure comes through the seam UI/MarketFrames.lua hands it, the
-- model's one detail quote (UI/Market.lua) and its market value by day, and each figure
-- names its own source and age through the kit's chips. Beside the figures: what a vendor
-- pays, the player's stock at its Ledger cost and its own sales (LedgerProfit.lua), whether
-- this character knows a recipe that makes it, every version with a price of its
-- own (the one the player asked for leads the page), the star and its alert lines where the
-- alerts loaded, and two presses that move no money: Copy link (the item's page on the website,
-- selected for Ctrl+C) and Share (the item and the player's own prices put in the chat box, sent
-- only by the player).

local _, BBB = ...

local UI = BBB.UI
if type(UI) ~= "table" then return end

local label = BBB.LocaleLabel

local K = {}      -- every function of the file
local TEXT = {}   -- every string, as a resolver holding its literal key and fallback

-- How many versions are listed before the press that lists the rest.
K.FIRST_VERSIONS = 10
K.BY_DAY_PLOT = 28
K.BY_DAY_BOX = 14 + K.BY_DAY_PLOT + 14
-- The bytes one line of the game's chat holds.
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
TEXT.lastSold = function() return label("MARKET_ITEM_LAST_SOLD", "Last sold") end
TEXT.lastSoldAt = function(money, age)
    return BBB.FormatLabel("MARKET_ITEM_LAST_SOLD_AT", "%s each · %s", money, age)
end
TEXT.ownAuctions = function() return label("MARKET_ITEM_OWN_AUCTIONS", "Your auctions") end
TEXT.soldExpired = function(sold, expired)
    return BBB.FormatLabel("MARKET_ITEM_SOLD_EXPIRED", "%d sold, %d expired", sold, expired)
end
TEXT.you = function() return label("MARKET_ITEM_YOU", "you") end
TEXT.variants = function() return label("PREF_TOOLTIP_VARIANTS_LABEL", "Variants") end
TEXT.choose = function() return label("MARKET_RETAIL_VARIANTS", "Choose a variant") end
TEXT.nextPage = function() return label("MARKET_RETAIL_NEXT", "Next page") end
TEXT.back = function() return label("MARKET_BACK", "Back") end
TEXT.allVariants = function(n) return BBB.FormatLabel("MARKET_ITEM_ALL_VARIANTS", "Show all %d", n) end
TEXT.unnamed = function() return label("TOOLTIP_VARIANT_UNNAMED", "unnamed variant") end
TEXT.blackwater = function() return label("MARKET_ITEM_BLACKWATER", "Blackwater") end
TEXT.blackwaterKeeps = function(money, percent, units)
    return BBB.FormatLabel("MARKET_ITEM_BLACKWATER_KEEPS",
        "%s after the %d%% cut, before the deposit. %s listed there.", money, percent, units)
end
TEXT.usedIn = function(professions)
    return BBB.FormatLabel("MARKET_ITEM_USED_IN", "Used in: %s", professions)
end
TEXT.inBags = function(n) return BBB.FormatLabel("AUC_SUB_HAVE", "%d in bags", n) end
TEXT.noPrice = function() return label("MARKET_ITEM_NO_PRICE", "no price") end
TEXT.byDay = function() return label("MARKET_LABEL_BY_DAY", "Market value by day") end
TEXT.needsApp = function() return label("MARKET_BY_DAY_APP", "This chart needs the desktop app.") end
TEXT.app = function() return label("UI_DASH_STATUS_APP", "Desktop app") end
TEXT.appSource = function() return label("AH_TAB_APP_SOURCE", "The desktop app is at bootybaybroker.com") end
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
    page.meta = UI.Label(page, { font = "small", color = "text.mid" })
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
    -- The stack scrolls its canvas, so its frame must clip it.
    local host = body:Host()
    if body.scrollFrame then K.call(body.scrollFrame, "SetClipsChildren", true) end
    local prices = UI.FieldRows(host, { labelMin = 110, foldSource = true, still = true })
    page.prices = prices
    if prices then
        prices:AddRow("buyout", { labelResolver = TEXT.buyout, kind = "money", chip = true })
        prices:AddRow("own", { labelResolver = TEXT.own, kind = "money", chip = true })
        prices:AddRow("market", { labelResolver = TEXT.market, kind = "money", chip = true,
            figure = "market" })
        if type(BBB.RetailVariantName) == "function" then
            prices:AddRow("usual", { labelResolver = function()
                return label("MARKET_DEAL_USUAL", "Usual price")
            end, kind = "money", chip = true, figure = "row" })
            prices:ShowRow("usual", false)
        end
        prices:AddRow("lastSeen", { labelResolver = TEXT.lastSeen, kind = "money", chip = true,
            figure = "row" })
        page.count = UI.Value(prices, { justify = "RIGHT" })
        prices:AddRow("auctions", { labelResolver = TEXT.auctions, kind = "control",
            control = page.count, inColumn = true, chip = true, figure = "row" })
        -- The panel's own two, in its words (`seam.trend`), on a client that draws them.
        if seam.trend ~= nil then
            prices:AddRow("sold", { labelResolver = seam.trend.sold, kind = "text", inColumn = true, chip = true,
                figure = "row" })
            prices:AddRow("change", { labelResolver = seam.trend.change, kind = "text", inColumn = true, chip = true,
                figure = "row" })
        end
        prices:AddRow("vendor", { labelResolver = TEXT.vendor, kind = "money" })
        local row = prices:AddRow("blackwater", { labelResolver = TEXT.blackwater, kind = "money",
            chip = true })
        prices:ShowRow("blackwater", false)
        K.buildGoblin(page, prices, row)
        body:Add(prices, { measure = true })
    end
    -- The versions: a heading, then a row a version, each figure with its own chip (K.versionRow),
    -- and the press that lists the rest.
    page.versionsHead = UI.TextBlock(host, { maxLines = 1, font = "small", color = "text.mid" })
    if page.versionsHead then body:Add(page.versionsHead, { measure = true }) end
    local maxLabel = type(BBB.RetailVariantName) == "function" and 380 or 260
    page.versions = UI.FieldRows(host, { labelMin = 110, labelMax = maxLabel, foldSource = true,
        still = true })
    page.vNames, page.vRows, page.vIds = {}, 0, {}
    if page.versions then body:Add(page.versions, { measure = true }) end
    local more = UI.Frame(host, {})
    page.more = more
    if more ~= nil then
        page.allVersions = UI.Button(more, { kind = "ghost", fit = true, height = ctrl,
            onClick = function()
                if page.retail then
                    page.vOffset = page.vOffset + K.FIRST_VERSIONS
                else
                    page.everyVersion = true
                end
                K.paint(page)
            end })
        K.call(page.allVersions, "SetWords", function()
            if page.retail then return TEXT.nextPage() end
            return TEXT.allVariants(page.vTotal or 0)
        end)
        if type(BBB.RetailVariantName) == "function" then
            page.previous = UI.Button(more, { kind = "ghost", fit = true, height = ctrl, onClick = function()
                page.vOffset = math.max(0, page.vOffset - K.FIRST_VERSIONS)
                K.paint(page)
            end })
            K.call(page.previous, "SetWords", TEXT.back)
            K.call(page.previous, "SetPoint", "TOPRIGHT", more, "TOPRIGHT", 0, 0)
        end
        K.call(page.allVersions, "SetPoint", "TOPLEFT", more, "TOPLEFT", 0, 0)
        body:Add(more, { height = ctrl })
    end
    local yours = UI.FieldRows(host, { labelMin = 110 })
    page.yours = yours
    if yours then
        page.haveValue = UI.Label(yours, { font = "body", color = "text.hi" })
        K.call(page.haveValue, "SetWordWrap", false)
        yours:AddRow("have", { labelResolver = TEXT.have, kind = "control",
            control = page.haveValue })
        yours:AddRow("cost", { labelResolver = TEXT.cost, kind = "money" })
        yours:AddRow("lastSold", { labelResolver = TEXT.lastSold, kind = "text" })
        yours:AddRow("ownAuctions", { labelResolver = TEXT.ownAuctions, kind = "text" })
        body:Add(yours, { measure = true })
    end
    page.used = UI.TextBlock(host, { maxLines = 2 })
    if page.used then body:Add(page.used, { measure = true }) end
    page.known = UI.TextBlock(host, { maxLines = 2 })
    if page.known then body:Add(page.known, { measure = true }) end
    K.buildAlerts(page, body, host)
    K.buildByDay(page, body, host)
    return K.methods(page)
end

-- The goblin house's row answers the pointer with what a sale there leaves: its label to its age.
function K.buildGoblin(page, prices, row)
    page.goblin = {}
    local hover = row ~= nil and row.label ~= nil and row.chip ~= nil and UI.Frame(prices, {}) or nil
    if hover == nil then return end
    page.goblinHover = hover
    K.call(hover, "SetPoint", "TOPLEFT", row.label, "TOPLEFT", 0, 0)
    K.call(hover, "SetPoint", "BOTTOMRIGHT", row.chip, "BOTTOMRIGHT", 0, 0)
    K.call(hover, "EnableMouse", true)
    if type(UI.AttachTooltip) == "function" then
        pcall(UI.AttachTooltip, hover, { captionFn = TEXT.blackwater,
            bodyFn = function() return page.goblinWords end })
    end
    K.shown(hover, false)
end

-- One row of the neutral house, a market of its own: its price and age, and on the hover what a
-- sale there leaves after that house's cut. The deposit there is not known, so nothing here says
-- where to sell.
function K.paintGoblin(page)
    local prices, seam = page.prices, page.seam
    if prices == nil or page.goblin == nil then return end
    local copper, at, units, scanned = nil, nil, nil, nil
    if type(seam.blackwater) == "function" then copper, at, units, scanned = seam.blackwater(page.id) end
    local on = type(copper) == "number" and type(at) == "number"
    page.goblinWords = nil
    if on then
        local q, bps = page.goblin, tonumber(BBB.CRAFT_AH_CUT_NEUTRAL_BPS) or 1500
        q.buyout, q.source, q.asOf, q.fromScan = copper, "continuous", at, scanned == true
        local count = tostring(units or 0)
        if type(BBB.GroupDigits) == "function" then count = BBB.GroupDigits(count) end
        page.goblinWords = TEXT.blackwaterKeeps(
            K.ask("FormatMoneyIcons", copper - math.floor(copper * bps / 10000)) or "",
            math.floor(bps / 100), count)
    end
    K.call(prices, "SetMoney", "blackwater", on and copper or nil)
    K.call(prices, "SetQuote", "blackwater", on and page.goblin or nil)
    K.call(prices, "ShowRow", "blackwater", on)
    K.shown(page.goblinHover, on)
end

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

-- The market value by day, where the delivery carries the item's line, its ends and its hover
-- the band's own (UI/MarketFrames.lua). Where the desktop app would bring one (K.appWouldBring), a
-- sentence that says so and a press to the app's address stand in the line's place.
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
    if box.line and type(page.seam.hoverByDay) == "function" then page.seam.hoverByDay(box.line, page) end
    page.byDayPoints = {}
    box.words = UI.Label(box, { font = "small", color = "text.low" })
    K.call(box.words, "SetResolver", TEXT.needsApp)
    box.app = UI.Button(box, { kind = "ghost", fit = true, height = K.control(),
        onClick = function() K.showAddress(BBB.APP_URL) end })
    K.call(box.app, "SetWords", TEXT.app)
    if box.app ~= nil then box.app._hintFn = TEXT.appSource end
    body:Add(box, { height = K.BY_DAY_BOX })
end

-- ── Reading ─────────────────────────────────────────────────────────────────

function K.methods(page)
    function page:ShowItem(id, text, variant)
        self.id = id
        local link, named = K.linkIn(text, id)
        self.variant = variant or named
        self.link = named == self.variant and link or nil
        self.everyVersion, self.vOffset = false, 0
        self.basis = K.costBasis(id)
        self.knownText, self.usedText = K.knownBy(id), K.usedIn(id)
        self.refusalText = nil
        if self.alerts then self.alerts.drawn = nil end
        K.paint(self)
        K.shown(self, true)
        K.call(self.body, "ScrollTo", 0)
        return true
    end
    -- The cursor in Alert below, its boxes scrolled into sight.
    function page:FocusAlert()
        local box = self.alerts
        if box == nil or box._miShown == false then return false end
        local top = K.call(self.body, "ChildTop", box)
        if type(top) == "number" then K.call(self.body, "Reveal", top, top + box.spec.height) end
        K.call(box.below, "SetFocus")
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

-- A hidden region still carries its text, so every figure is emptied with the page.
function K.clear(page)
    page.id, page.basis, page.knownText, page.refusalText = nil, nil, nil, nil
    page.usedText = nil
    page.link, page.variant, page.own, page.everyVersion, page.whose = nil, nil, false, false, nil
    K.call(page.item, "SetItem", nil)
    K.call(page.meta, "Clear")
    local prices = page.prices
    if prices then
        page.goblinWords = nil
        K.shown(page.goblinHover, false)
        for _, row in ipairs({ "buyout", "own", "market", "usual", "lastSeen", "auctions", "vendor",
            "blackwater" }) do
            K.call(prices, "SetMoney", row, nil)
            K.call(prices, "SetQuote", row, nil)
            K.call(prices, "ShowRow", row, false)
        end
        K.call(page.count, "BindCount", nil)
    end
    if page.versions then
        K.showVersions(page, {})
        K.call(page.versionsHead, "Clear")
    end
    if page.yours then
        K.call(page.haveValue, "SetUntrusted", "")
        K.call(page.yours, "SetMoney", "cost", nil)
        K.paintOwn(page, nil)
    end
    K.paintTrend(page, nil)
    K.call(page.known, "SetUntrusted", "")
    K.call(page.used, "SetUntrusted", "")
    local box = page.alerts
    if box ~= nil then
        K.call(box.below, "SetCopper", nil)
        K.call(box.above, "SetCopper", nil)
        box.drawn = nil
    end
    K.call(page.alertRefusal, "SetUntrusted", "")
    for k in pairs(page.byDayPoints or {}) do page.byDayPoints[k] = nil end
    local byDay = page.byDayBox
    page.byDayEnd = nil
    if byDay ~= nil then
        K.call(byDay.line, "Clear")
        page.seam.setWords(byDay.first, nil)
        page.seam.setWords(byDay.last, nil)
    end
end

-- The player's own min buyout, shown apart where a guildmate's leads the quote.
function K.ownQuote(page, q)
    local own = page.ownQ
    own.buyout, own.source, own.asOf = q.ownBuyout, q.ownSource, q.ownAsOf
    own.fromScan, own.fetchedAt, own.fromPeer, own.peerFrom = q.ownFromScan == true,
        q.fetchedAt, false, nil
    return own
end

-- The average cost of the units on record (LedgerProfit.lua), a record and never a price. Nil for an
-- item that comes in versions: the Ledger records the item, not the version.
function K.costBasis(id)
    if K.comesInVersions(id) then return nil end
    local basis = K.ask("LedgerCostBasis")
    local item = type(basis) == "table" and type(basis.items) == "table" and basis.items[id] or nil
    if type(item) ~= "table" or not item.auction or (tonumber(item.units) or 0) <= 0
        or type(item.cost) ~= "number" then
        return nil
    end
    return math.floor(item.cost / item.units + 0.5)
end

-- The professions with a recipe that takes the item and how many each has, by the recipes the addon
-- ships (WoW Forever): "Tailoring 24, Leatherworking 3"; nil where none does.
function K.usedIn(id)
    local words = {}
    for _, use in ipairs(K.ask("LevelingBookUses", id) or {}) do
        local name = K.ask("LevelingLineName", use.line)
        if type(name) == "string" and name ~= "" then words[#words + 1] = name .. " " .. use.recipes end
    end
    return #words > 0 and TEXT.usedIn(table.concat(words, ", ")) or nil
end

-- This character only: who else on the account knows a recipe is for To learn to show.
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

-- What a version is called past the item's name, which the page's head already shows: the game's
-- own words for it, else those of a link of it, else that it has none.
function K.versionWords(id, variant, link)
    if type(variant) == "string" then
        local name, tail = BBB.RetailVariantName(variant)
        if id == 82800 then return name end
        return tail and tail:sub(#BBB.JoinSeparator() + 1) or TEXT.unnamed()
    end
    local suffix = K.ask("ItemSuffixOfBonus", variant)
    local words = suffix ~= nil and K.ask("ItemSuffixName", suffix) or nil
    if type(words) == "string" then return words end
    local full = type(link) == "string" and link:match("%[(.-)%]") or nil
    if full == nil or full == "" then return TEXT.unnamed() end
    full = full:gsub("|", "")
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

-- The versions of the item in the character's bags: how many of each, and a link of it.
function K.carriedVersions(id)
    local out, containers, plain = {}, BBB.Containers, BBB.PlainValue
    local versionOf = BBB.RetailVariantKey or (type(containers) == "table" and containers.PriceVariantOf)
    if type(versionOf) ~= "function" then return out end
    local bags = type(containers.carriedBags) == "function" and containers.carriedBags() or { 0 }
    for _, bag in ipairs(bags) do
        -- A slot read may answer a secret, so each answer goes through `BBB.PlainValue` and a
        -- secret slot is passed over.
        local okN, n = pcall(containers.numSlots, bag)
        n = okN and tonumber(plain(n)) or nil
        if type(n) ~= "number" or n ~= n or n < 0 or n > 1000 then n = 0 end
        for slot = 1, n do
            local ok, itemId, _, _, _, link = pcall(containers.slotItem, bag, slot)
            itemId, link = ok and plain(itemId) or nil, ok and plain(link) or nil
            if type(itemId) == "number" and itemId == id and type(link) == "string" then
                local okV, variant = pcall(versionOf, link)
                variant = okV and plain(variant) or nil
                if type(variant) == "number" or type(variant) == "string" and BBB.RetailVariantItemId(variant) == id then
                    local entry = out[variant] or { n = 0, link = link }
                    out[variant], entry.n = entry, entry.n + 1
                end
            end
        end
    end
    return out
end

-- Listed ones first, the cheapest on top; then those with a market value alone; then those nothing
-- prices.
function K.versionBefore(a, b)
    local ra = a.buyout and 1 or (a.market and 2 or 3)
    local rb = b.buyout and 1 or (b.market and 2 or 3)
    if ra ~= rb then return ra < rb end
    local fa, fb = a.buyout or a.market or 0, b.buyout or b.market or 0
    if fa ~= fb then return fa < fb end
    return a.variant < b.variant
end

-- A cage can have thousands of listings. Keep the ordered keys and read only the visible page.
function K.retailPage(page, carried, n)
    local keys = page.vIds
    local have = {}
    for key in pairs(carried) do have[key] = true end
    if page.variant then have[page.variant] = true end
    for i = 1, n do have[keys[i]] = nil end
    for key in pairs(have) do
        n = n + 1
        keys[n] = key
    end
    page.vTotal = n
    if page.vOffset >= n then page.vOffset = 0 end
    local rows = {}
    for i = page.vOffset + 1, math.min(n, page.vOffset + K.FIRST_VERSIONS) do
        local key = keys[i]
        local index, held = #rows + 1, carried[key]
        page.vq[index] = page.vq[index] or {}
        local q = page.seam.quote(page.id, page.vq[index], key)
        if not q or q.variantExact ~= true then q = nil end
        rows[index] = { variant = key, link = held and held.link, held = held and held.n,
            words = K.versionWords(page.id, key), q = q, buyout = q and q.buyout }
    end
    return rows
end

-- Versions named by the delivery, a carried item or the link the player gave the Market.
function K.versionsOf(page)
    local id, seam = page.id, page.seam
    page.retail = type(BBB.RetailVariantName) == "function"
    if type(seam.versionIds) ~= "function" then return {} end
    if page.retail then
        local n = seam.versionIds(id, page.vIds)
        if n == 0 and not page.variant and not K.comesInVersions(id) then page.vTotal = 0 return {} end
        return K.retailPage(page, K.carriedVersions(id), n)
    end
    if K.ask("ItemVersionKind", id) ~= "versions" then return {} end
    local carried, list, at = K.carriedVersions(id), {}, {}
    local function add(variant, keep)
        local entry = at[variant]
        if entry == nil then
            entry = { variant = variant }
            at[variant], list[#list + 1] = entry, entry
        end
        entry.keep = entry.keep or keep
    end
    for i = 1, seam.versionIds(id, page.vIds) do add(page.vIds[i]) end
    if page.variant ~= nil then add(page.variant, true) end
    for variant in pairs(carried) do add(variant, true) end
    for i, entry in ipairs(list) do
        page.vq[i] = page.vq[i] or {}
        local q = seam.quote(id, page.vq[i], entry.variant)
        if q ~= nil and q.variantExact == true then
            entry.q, entry.buyout, entry.market = q, q.buyout, q.market
        end
        local held = carried[entry.variant]
        entry.held = held and held.n or nil
        entry.words = K.versionWords(id, entry.variant, held and held.link
            or (entry.variant == page.variant and page.link or nil))
    end
    table.sort(list, K.versionBefore)
    return list
end

-- The rows on show: every version once the player asked, else the first K.FIRST_VERSIONS, the
-- carried and the linked always among them.
function K.firstVersions(list, every)
    if every or #list <= K.FIRST_VERSIONS then return list end
    local room, out = K.FIRST_VERSIONS, {}
    for _, entry in ipairs(list) do
        if entry.keep then room = room - 1 end
    end
    for _, entry in ipairs(list) do
        if entry.keep and #out < K.FIRST_VERSIONS then
            out[#out + 1] = entry
        elseif not entry.keep and room > 0 then
            room, out[#out + 1] = room - 1, entry
        end
    end
    return out
end

function K.pickVariant(page, index)
    local entry = page.vShown and page.vShown[index]
    if not page.retail or not entry or not page.id then return end
    page.variant, page.link, page.refusalText = entry.variant, entry.link, nil
    if page.alerts then
        K.call(page.alerts.below, "ClearFocus")
        K.call(page.alerts.above, "ClearFocus")
        page.alerts.drawn = nil
    end
    K.paint(page)
    K.call(page.body, "ScrollTo", 0)
    if page.seam.pickVariant then page.seam.pickVariant(page.variant) end
end

function K.versionRow(page, i)
    local rowId = "v" .. i
    if i > page.vRows then
        page.vRows = i
        local row = K.call(page.versions, "AddRow", rowId, { kind = "money", chip = true,
            labelCell = page.retail == true,
            labelResolver = function() return page.vNames[i] or "" end })
        if page.retail and row and row.label and row.chip then
            row.pick = UI.Frame(page.versions, {})
            K.call(row.pick, "SetPoint", "TOPLEFT", row.label, "TOPLEFT", 0, 0)
            K.call(row.pick, "SetPoint", "BOTTOMRIGHT", row.chip, "BOTTOMRIGHT", 0, 0)
            K.call(row.pick, "EnableMouse", true)
            K.call(row.pick, "SetScript", "OnMouseUp", function(_, mouse)
                if mouse == "LeftButton" then K.pickVariant(page, i) end
            end)
            if type(UI.AttachTooltip) == "function" then
                pcall(UI.AttachTooltip, row.pick, { bodyFn = function() return page.vNames[i] end })
            end
        end
    end
    return rowId
end

-- `shown` in the grid's rows, each figure with its own chip, the rows after them emptied. Every
-- write lays the whole grid out, so it is laid out once, at the end.
function K.showVersions(page, shown)
    local grid = page.versions
    page.vShown = shown
    local layout = grid.Layout
    grid.Layout = function() end
    for i = 1, math.max(#shown, page.vRows) do
        local entry, rowId = shown[i], K.versionRow(page, i)
        local figure = entry and (entry.buyout or entry.market) or nil
        local name = entry and entry.words or nil
        if entry ~= nil and entry.held then name = TEXT.join(name, TEXT.inBags(entry.held)) end
        if entry ~= nil and figure == nil then name = TEXT.join(name, TEXT.noPrice()) end
        page.vNames[i] = name
        K.call(grid, "SetMoney", rowId, figure)
        -- `false` and not nil, which would leave the chip on what its row showed before.
        K.call(grid, "SetQuote", rowId, figure and entry.q or nil,
            (figure and not entry.buyout) and "market" or false)
        K.call(grid, "ShowRow", rowId, entry ~= nil)
        local row = K.call(grid, "Row", rowId)
        if type(row) == "table" and row.label ~= nil then
            K.call(row.label, "Refresh")
            if row.pick then
                K.shown(row.pick, entry ~= nil)
                K.call(row.label, "SetInk", entry and entry.variant == page.variant and "text.hi" or "accent")
            end
        end
    end
    grid.Layout = layout
    K.call(grid, "Layout")
end

function K.paintVersions(page)
    if page.versions == nil then return end
    local list = K.versionsOf(page)
    local shown = K.firstVersions(list, page.everyVersion)
    K.showVersions(page, shown)
    local any = #list > 0
    local heading = page.retail and TEXT.choose or TEXT.variants
    if page.retail and page.vTotal > K.FIRST_VERSIONS then
        heading = function()
            return TEXT.join(TEXT.choose(), ("%d–%d / %d"):format(page.vOffset + 1,
                page.vOffset + #shown, page.vTotal))
        end
    end
    K.call(page.versionsHead, any and "SetResolver" or "Clear", any and heading or nil)
    K.shown(page.versionsHead, any)
    K.shown(page.versions, any)
    if not page.retail then page.vTotal = #list end
    K.call(page.allVersions, "Refresh")
    K.shown(page.previous, page.retail and page.vOffset > 0)
    K.shown(page.allVersions, (page.vOffset or 0) + #shown < page.vTotal)
    K.shown(page.more, #shown < page.vTotal)
end

function K.paint(page)
    local id, seam = page.id, page.seam
    if id == nil then return end
    local q = seam.quote(id, page.q, page.variant)
    local prices = page.prices
    local retail = type(page.variant) == "string"
    local priced = q ~= nil and (q.buyout ~= nil or q.market ~= nil
        or type(seam.pastListing) == "function" and seam.pastListing(q) == true)
    page.own = retail or priced and page.variant ~= nil and q.variantExact == true
    seam.bindName(page.item, id, page.own and page.variant or nil, page.link)
    page.whose = priced and seam.versionMeta(id, page.variant, page.own) or nil
    K.placeHead(page)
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
        if prices.usual then
            local usual = retail and priced and q.usualBuyout or nil
            K.call(prices, "SetMoney", "usual", usual)
            local source = usual and q or nil
            if usual and q.fromScan then
                source = { rowAsOf = q.usualAsOf, rowSource = "delivered" }
            end
            K.call(prices, "SetQuote", "usual", source, "row")
            K.call(prices, "ShowRow", "usual", usual ~= nil)
        end
        local seenFigure = priced and q.lastSeen or nil
        K.call(prices, "SetMoney", "lastSeen", seenFigure)
        K.call(prices, "SetQuote", "lastSeen", seenFigure and q or nil, "row")
        K.call(prices, "ShowRow", "lastSeen", seenFigure ~= nil)
        K.paintTrend(page, priced and q or nil)
        local count = priced and q.auctions or nil
        K.call(page.count, "BindCount", count)
        K.call(prices, "SetQuote", "auctions", count and q or nil, "row")
        K.call(prices, "ShowRow", "auctions", count ~= nil)
        local mixed = type(BBB.RetailVariantName) == "function" and K.comesInVersions(id)
        local vendor = not retail and not mixed and K.ask("VendorSellValue", id, page.own and page.link or nil)
        vendor = type(vendor) == "number" and vendor > 0 and vendor or nil
        K.call(prices, "SetMoney", "vendor", vendor)
        K.call(prices, "ShowRow", "vendor", vendor ~= nil)
        K.paintGoblin(page)
    end
    K.paintVersions(page)
    K.paintShare(page)
    local bags, all = 0, 0
    -- What is counted is of any version: beside one version's price the list below counts it.
    if type(seam.counts) == "function" and not page.own then bags, all = seam.counts(id) end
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
        local own = K.paintOwn(page, not retail and K.ask("LedgerOwnAuctions", id, page.link))
        K.shown(page.yours, have ~= nil or page.basis ~= nil or own)
    end
    K.call(page.used, "SetUntrusted", page.usedText or "")
    K.shown(page.used, page.usedText ~= nil)
    K.call(page.known, "SetUntrusted", page.knownText or "")
    K.shown(page.known, page.knownText ~= nil)
    K.paintStar(page)
    K.paintByDay(page, priced)
    if prices and priced and type(seam.shareAges) == "function" then seam.shareAges(prices, q) end
    K.call(page.body, "Reflow")
end

-- What an estimate says sells a day and how its price moved, as the panel says them; no row for a
-- figure the delivery does not hold.
function K.paintTrend(page, q)
    local prices, trend = page.prices, page.seam.trend
    if prices == nil or trend == nil then return end
    local sold, change
    if q ~= nil then sold, change = trend.words(q) end
    for id, text in pairs({ sold = sold or false, change = change or false }) do
        K.call(prices, "SetValueText", id, text or nil)
        K.call(prices, "SetQuote", id, text and q or nil, "row")
        K.call(prices, "ShowRow", id, text ~= false)
    end
end

-- How the item sold for this character, from its own records (LedgerProfit.lua): its last auction
-- sale, and how many of its auctions sold and how many ran out. Answers whether a row shows.
function K.paintOwn(page, own)
    local last, ended = nil, nil
    if type(own) == "table" then
        local money = own.unit ~= nil and K.ask("FormatMoneyIcons", own.unit) or nil
        local age = own.at ~= nil and K.ask("AgeSinceText", own.at) or nil
        if money ~= nil and age ~= nil then last = TEXT.lastSoldAt(money, age) end
        if own.sold ~= nil and own.sold + own.expired > 0 then ended = TEXT.soldExpired(own.sold, own.expired) end
    end
    K.call(page.yours, "SetValueText", "lastSold", last)
    K.call(page.yours, "ShowRow", "lastSold", last ~= nil)
    K.call(page.yours, "SetValueText", "ownAuctions", ended)
    K.call(page.yours, "ShowRow", "ownAuctions", ended ~= nil)
    return last ~= nil or ended ~= nil
end

-- ── The star and its lines (PriceAlerts.lua) ────────────────────────────────

function K.key(page)
    local seam = page.seam
    if page.id == nil or type(seam.alertsOn) ~= "function" or not seam.alertsOn() then return nil end
    -- An item whose versions differ has no one figure for a line to judge.
    if type(seam.starOffered) == "function" and not seam.starOffered(page.id, page.variant) then return nil end
    local key = K.ask("AlertItemKey", page.id, type(page.variant) == "string" and page.variant or nil)
    return key
end

-- Written only when the stored line or the item moved, and never while the box holds the keyboard,
-- so a repaint never takes what the player is typing.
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

-- A refusal's sentence stands under the boxes until the next press.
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

-- Whether the desktop app would bring this realm its lines and never wrote to this install: on WoW
-- Forever where prices are delivered, and not on a Mac, where the app does not run.
function K.appWouldBring()
    return K.ask("GetGameVersion") == "forever" and K.ask("CanReceivePriceDelivery") == true
        and K.ask("IsStandalone") == true and K.ask("GameRunsOnMac") ~= true
end

function K.paintByDay(page, priced)
    local box, seam = page.byDayBox, page.seam
    if box == nil then return end
    local series, endDay = nil, nil
    -- The line is the item's, never one version's.
    if not page.own and type(seam.byDayHeld) == "function" and seam.byDayHeld()
        and type(seam.byDay) == "function" then
        series, endDay = seam.byDay(page.id, page.byDayPoints)
    end
    local on = type(series) == "table" and type(endDay) == "number"
    local app = not on and priced and not page.own and K.appWouldBring()
    K.shown(box, on or app)
    K.shown(box.line, on)
    K.shown(box.first, on)
    K.shown(box.last, on)
    K.shown(box.words, app)
    K.shown(box.app, app)
    page.byDayEnd = on and endDay or nil
    if not on then return end
    K.call(box.line, "Set", series)
    K.sayEnds(page)
end

function K.sayEnds(page)
    local box, seam = page.byDayBox, page.seam
    if box.inner == nil or type(seam.sayEnds) ~= "function" then return end
    seam.sayEnds(page, box.first, box.last, box, 0, -(14 + K.BY_DAY_PLOT), box.inner, 14)
end

-- ── Copy link and Share ─────────────────────────────────────────────────────

-- A realm as the website spells it in an address: lower case, spaces as hyphens, and nothing but
-- letters and digits between them.
function K.realmSlug(name)
    if type(name) ~= "string" then return nil end
    local slug = BBB.FoldCase(name):gsub("%s+", "-"):gsub("[^a-z0-9%-]", ""):gsub("%-+", "-")
    slug = slug:gsub("^%-", ""):gsub("%-$", "")
    return slug ~= "" and slug or nil
end

-- The regions the website's item page takes.
K.WEB_REGIONS = { US = "us", EU = "eu", KR = "kr", TW = "tw" }

-- The player's own house in that page's address: the region, and on WoW Forever the realm, whose name
-- says Hardcore, and the faction. "" where the site has no page for it, which would show another
-- region's prices without a word, or the game has not named the realm.
function K.house(version)
    local key = K.ask("GetUploadRegionKey") or ""
    local region = K.WEB_REGIONS[key:match("^HC%-(%u%u)$") or key]
    if region == nil then return "" end
    if version ~= "forever" then return "?region=" .. region end
    if K.ask("ForeverRegionOpen", key) ~= true then return "" end
    local realm = K.realmSlug(K.ask("GetDisplayRealmName"))
    if realm == nil then return "" end
    local faction = K.ask("GetUploadFaction")
    faction = faction == "Alliance" and "&faction=alliance" or (faction == "Horde" and "&faction=horde" or "")
    return "?region=" .. region .. "&realm=" .. realm .. faction
end

-- The item's page on the website, by the game the client is, opened on the player's own house.
function K.url(id)
    local version = K.ask("GetGameVersion")
    local slug = version == "forever" and "forever" or (version == "retail" and "retail" or nil)
    local base = type(BBB.WEBSITE_URL) == "string" and BBB.WEBSITE_URL or nil
    if slug == nil or base == nil or type(id) ~= "number" then return nil end
    return ("%s/%s/item/%d%s"):format(base, slug, id, K.house(slug))
end

function K.showAddress(address)
    if address == nil or type(UI.ShowWebsiteAddress) ~= "function" then return false end
    return UI.ShowWebsiteAddress(address) == true
end

function K.copyLink(page) return K.showAddress(K.url(page.id)) end

-- The link of item `id` in what the player gave the Market, and the version it names.
function K.linkIn(text, id)
    text = BBB.PlainValue(text)
    if type(text) ~= "string" then return nil end
    for link in text:gmatch("|c[^|]*|Hitem:[^|]*|h%[.-%]|h|r") do
        if tonumber(link:match("|Hitem:(%d+)")) == id then
            local read = BBB.RetailVariantKey or (type(BBB.Containers) == "table" and BBB.Containers.PriceVariantOf)
            local ok, variant = false, nil
            if type(read) == "function" then ok, variant = pcall(read, link) end
            return link, ok and variant or nil
        end
    end
    return nil
end

-- Whether the item comes in versions its one held figure does not tell apart.
function K.comesInVersions(id)
    local deals = BBB.MarketDeals
    if type(deals) ~= "table" or type(deals.versionsDiffer) ~= "function" then return false end
    local ok, differ = pcall(deals.versionsDiffer, BBB, id)
    return ok and differ == true
end

-- What Share may say: the player's own figures, never a guildmate's, a listing far under the usual
-- price or an unsupported market value. An unsupported min buyout is left out where a market value
-- can stand for it. Under a link's version, that version's own figures or none.
function K.shareFigures(page)
    local out, q = {}, page.seam.quote(page.id, page.shareQ, page.variant)
    if q == nil or (page.variant ~= nil and q.variantExact ~= true) then return out end
    local function add(words, copper, source, at)
        if type(copper) ~= "number" or copper < 1 then return end
        local money = K.ask("FormatChatMoney", copper)
        local age = K.ask("AgeSinceText", at)
        -- A delivery dated by its arrival alone does not say when the market was read.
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

-- Dated once where every figure is the same age.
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

-- The line Share puts in the chat box, which only the player sends; nil without a figure of the
-- player's own. Where the line has no room for both figures the market value is left out, never the
-- link.
function K.shareText(page)
    local link = page.link or (page.variant == nil and type(UI.WholeItemLink) == "function"
        and UI.WholeItemLink(page.id))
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
    K.shown(page.share, type(page.variant) ~= "string" or page.link ~= nil)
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

-- Writes into the open chat line, else opens one; never sends. The client's own link inserter is
-- not used: it writes into a focused macro, recipe search or Communities box first and, with no
-- chat line open, into the auction house's search box. The opener is given its chat frame, because
-- without one it writes into a Communities box that took the keyboard.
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
-- room and what has no price is named, else on a row of their own under it. The body scrolls under
-- the head.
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
    local form = select(3, page.seam.shareRow(page.item, row, inner - need - md, page.whose))
    local below = inner - need < 160 or (form or 0) > 2
    if type(page.variant) == "string" and page.item then
        local head = UI.TextWidth(page.item.text, 0)
        local tail = tonumber(page.item._tailNatural) or 0
        below = below or head + tail + row + 2 * md > inner - need
    end
    local headH = row + (below and (sm + ctrl) or 0)
    local right = width - md
    for _, entry in ipairs(presses) do
        right = right - entry.w
        local y = below and -(md + row + sm) or -(md + (row - ctrl) / 2)
        K.place(entry.press, page, right, y, entry.w, ctrl)
        right = right - sm
    end
    page.headRoom = (below and (width - md) or (right - md)) - md
    K.placeHead(page)
    K.layoutAlerts(page, inner)
    K.layoutByDay(page, inner)
    local top = md + headH + md
    K.place(page.body, page, md, -top, inner, math.max(1, height - top))
    K.call(page.body, "Reflow")
end

-- The item's name and the words that say whose its figures are, over the room the presses leave.
function K.placeHead(page)
    local cell, room, md = page.item, page.headRoom, K.space("md", 8)
    if cell == nil or room == nil then return end
    local row = tonumber(UI.ITEM_CELL_LARGE) or 32
    local cellW, words = page.seam.shareRow(cell, row, room, page.whose)
    K.place(cell, page, md, -md, cellW, row)
    K.call(cell, "SetCellWidth", cellW)
    K.call(page.meta, words ~= nil and "SetUntrusted" or "Clear", words)
    K.place(page.meta, page, 2 * md + cellW, -(md + (row - 14) / 2), math.max(1, room - cellW - md), 14)
end

-- Measured with the largest amount in the box's own face: the table's narrower number face would
-- clip the echo.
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
    K.place(box.words, box, 0, -14, inner, 14)
    K.place(box.app, box, 0, K.control() - K.BY_DAY_BOX)
    box.inner = inner
    K.sayEnds(page)
end

-- ── The one published table ─────────────────────────────────────────────────

--- `build(parent, seam)` answers a frame with `ShowItem(id, text, variant)`, `Refresh()`,
--- `Place(parent, x, y, width, height)` and `Close()`, or nil. `text`, optional, is what the player
--- gave the Market to look for: Share names its link of the item, version and all. `variant` is the
--- version the page is for, where no link says it. `seam` is F.pageSeam's (UI/MarketFrames.lua).
UI.MarketItemPage = { build = K.build, carriedVersions = K.carriedVersions }
UI.PutInChatLine = K.toChat
