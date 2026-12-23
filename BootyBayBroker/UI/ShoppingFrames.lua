-- UI/ShoppingFrames.lua — guided buying's frames: each mount built (the list header, the
-- line editor's rows, the detail pane, the run strip), laid out in its wide or compact
-- mode, cleared and repainted, and registered with the window and the dock. It holds no
-- session state and reads no price: the selection, the snapshot, the stop, the quote and
-- every function that names them are UI/Shopping.lua's. That file loads first and shares
-- its names on `BBB._shoppingShared`; this one takes that table off BBB, binds the names
-- at load and hands back the six that file calls by name (`bindFrames`).

local _, BBB = ...

local UI = BBB.UI

-- Captured as a FUNCTION, resolved as a string at call time.
local label = BBB.LocaleLabel

-- Taken off BBB so no other addon can rebind Shopping.lua's painters through bindFrames.
local shopping = BBB._shoppingShared
BBB._shoppingShared = nil
local LAYOUT, TEXT, COLS = shopping.LAYOUT, shopping.TEXT, shopping.COLS
local DIFF, ACK = shopping.DIFF, shopping.ACK
local call, ask, themeSpace = shopping.call, shopping.ask, shopping.themeSpace
local setResolver, clearLabel = shopping.setResolver, shopping.clearLabel
local clearBlock, setShown, shownFlag = shopping.clearBlock, shopping.setShown, shopping.shownFlag
local own, views = shopping.own, shopping.views
local refillProvider, bindItem = shopping.refillProvider, shopping.bindItem
local isLocal, taskByUid = shopping.isLocal, shopping.taskByUid
local notePlanSequence, ackPromptLive = shopping.notePlanSequence, shopping.ackPromptLive
local viewIsVisible, mountBuyConfirm = shopping.viewIsVisible, shopping.mountBuyConfirm
local setBandRows, unitOf, stacksAt = shopping.setBandRows, shopping.unitOf, shopping.stacksAt
local releaseBuy, setSecondary = shopping.releaseBuy, shopping.setSecondary
local stopFor = shopping.stopFor
local paintView, paintTitle = shopping.paintView, shopping.paintTitle
local mirrorSelection, bindLatePainters = shopping.mirrorSelection, shopping.bindLatePainters

local SECTION_ID = "shopping"

-- ── Frame reads, the button captions and two of the clears ──────────────────

local themeRow = UI.Surface.themeRow

-- The money column width every band money cell takes, MEASURED from the worst case
-- (spec 2026-09-22 section 2.3).
local function moneyWidth()
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, width = pcall(UI.MoneyColumnWidth)
        if ok and type(width) == "number" and width > 0 then return width end
    end
    return 96
end

-- A region's rendered text width, or 0 for a region carrying nothing.
local function textWidth(region)
    if type(UI.TextWidth) ~= "function" or type(region) ~= "table" then return 0 end
    local ok, width = pcall(UI.TextWidth, region, 0)
    if ok and type(width) == "number" then return width end
    return 0
end

-- A frame's own width, or `fallback` where the client will not say.
local function frameWidth(frame, fallback)
    if type(frame) ~= "table" or type(frame.GetWidth) ~= "function" then return fallback end
    local ok, width = pcall(frame.GetWidth, frame)
    if ok and type(width) == "number" and width > 0 then return width end
    return fallback
end

-- The button captions, passed to the buttons as a (key, fallback) pair: the widget
-- resolves the pair at call time, and the resolver here is the shape test_locales reads.
local CAPTION = {
    SEARCH = function() return label("SHOP_SEARCH", "Search this item") end,
    TRY_AGAIN = function()
        return label("AH_BUY_TRY_AGAIN", "I checked my mail, start over")
    end,
    RUN_START = function() return label("SHOP_RUN_START", "Run the list") end,
    RUN_STOP = function() return label("SHOP_RUN_STOP", "Stop") end,
    REDUCE = function()
        return label("SHOP_REDUCE_REMAINING", "Subtract what I already have")
    end,
    ALREADY_STOCKED = function()
        return label("SHOP_ALREADY_STOCKED", "I have enough")
    end,
    ACK_OVER_DELIVERY = function()
        return label("SHOP_ACK_OVER_DELIVERY", "Buy the whole stack anyway")
    end,
    ACK_CAP_STALE = function()
        return label("SHOP_ACK_CAP_STALE", "Use this older max price anyway")
    end,
    ACK_CAP_OVER_HELD = function()
        return label("SHOP_ACK_CAP_OVER_HELD", "Use this high max price anyway")
    end,
    ACK_CAP_UNHELD = function()
        return label("SHOP_ACK_CAP_UNHELD", "Use this max price anyway")
    end,
    ACK_OFFER_OVER_HELD = function()
        return label("SHOP_ACK_OFFER_OVER_HELD", "Buy at this price anyway")
    end,
    -- The player's own lists: the header's presses and the line editor's.
    NEW_LIST = function() return label("SHOP_LIST_NEW", "New list") end,
    RENAME = function() return label("SHOP_LIST_RENAME", "Rename") end,
    DELETE = function() return label("SHOP_LIST_DELETE", "Delete") end,
    MOVE_UP = function() return label("SHOP_LIST_MOVE_UP", "Move list up") end,
    MOVE_DOWN = function() return label("SHOP_LIST_MOVE_DOWN", "Move list down") end,
    SAVE = function() return label("SHOP_LIST_SAVE", "Save") end,
    CANCEL = function() return label("SHOP_LIST_CANCEL", "Cancel") end,
    COPY = function() return label("SHOP_LIST_COPY", "Copy to my lists") end,
    USE_MARKET = function() return label("SHOP_USE_MARKET", "Use market value") end,
    USE_BUYOUT = function() return label("SHOP_USE_BUYOUT", "Use min buyout") end,
    SET_CAPS = function() return label("SHOP_SET_CAPS", "Set max prices") end,
    RESET_BOUGHT = function() return label("SHOP_RESET_BOUGHT", "Reset bought") end,
    REMOVE_LINE = function() return label("SHOP_REMOVE_LINE", "Remove from list") end,
    RUN_AT_HOUSE = function()
        return label("SHOP_RUN_AT_HOUSE", "Open the auction house to run the list.")
    end,
    COMBAT = function()
        return label("SHOP_COMBAT_BECAUSE", "Buy next works again when the fight ends.")
    end,
}

local function columnWidth(token)
    if COLS.kind[token] == "money" then return moneyWidth() end
    return COLS.width[token] or 80
end

local function clearMoney(region)
    if type(region) ~= "table" or type(region.SetCopper) ~= "function" then
        return false
    end
    region:SetCopper(nil)
    return true
end

local function clearNumber(region)
    if type(region) ~= "table" or type(region.SetNumber) ~= "function" then
        return false
    end
    region:SetNumber(nil)
    return true
end

-- The money form the pane's bar draws: spaced until its own width decides otherwise, as
-- the bar draws them, and spaced where there is no bar to say.
function own.paneTight(bar)
    if type(bar) == "table" and type(bar.MoneyTight) == "function" then
        local ok, tight = pcall(bar.MoneyTight, bar)
        if ok and type(tight) == "boolean" then return tight end
    end
    return false
end

-- ONE MONEY FORM ON A PANE: every figure the pane draws beside its bar takes the form the
-- bar draws (own.paneTight). Latched.
function own.setTight(detail, tight)
    tight = tight == true
    if detail._tight == tight then return end
    detail._tight = tight
    for index = 1, UI.SHOPPING_LISTING_ROWS do
        local row = detail.band[index]
        for _, token in ipairs(UI.SHOPPING_COLUMNS) do
            if COLS.kind[token] == "money" then call(row and row[token], "SetTight", tight) end
        end
    end
    call(detail.cap, "SetTight", tight)
    call(detail.ceiling, "SetTight", tight)
    call(detail.editRow and detail.editRow.capEcho, "SetTight", tight)
    for _, spec in ipairs(own.FIGURES) do
        local grid = detail[spec.grid]
        local row = grid ~= nil and type(grid.Row) == "function" and grid:Row(spec.id) or nil
        call(row and row.value, "SetTight", tight)
    end
end

-- ── The two stored preferences ──────────────────────────────────────────────
--
-- `db.profile.shopping` lives OUTSIDE `DB_DEFAULTS`, as `db.profile.ui` does: AceDB's
-- logout sweep strips fields equal to the default, so a default-seeded list would read
-- back as "never chosen". Nothing in the addon writes it; every read tolerates its
-- absence.

local function profileSection()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "shopping")
    if not ok or type(section) ~= "table" then return nil end
    return section
end

local COLUMN_SET = {}
for _, token in ipairs(UI.SHOPPING_COLUMNS) do COLUMN_SET[token] = true end

-- VALIDATED ON READ: the stored list came off disk and the surface has to render
-- SOMETHING. Unknown tokens and duplicates are dropped, and a list that validates to
-- nothing falls back to the shipped default.
local function validateColumns(stored)
    local out, seen = {}, {}
    if type(stored) ~= "table" then return nil end
    for _, token in ipairs(stored) do
        if type(token) == "string" and COLUMN_SET[token] and not seen[token] then
            seen[token] = true
            out[#out + 1] = token
        end
    end
    if #out == 0 then return nil end
    return out
end

--- The listing columns this player has chosen, in their own order. A FRESH list per
--- call, so a caller cannot rewrite the stored preference through it.
function BBB:ShoppingColumns()
    local section = profileSection()
    local chosen = section and validateColumns(section.columns) or nil
    if chosen ~= nil then return chosen end
    local out = {}
    for index, token in ipairs(UI.SHOPPING_DEFAULT_COLUMNS) do out[index] = token end
    return out
end

--- The left pane's width, clamped into section 9.8a's band on READ.
function BBB:ShoppingListWidth()
    local section = profileSection()
    local stored = section and tonumber(section.listWidth) or nil
    -- A nan compares false against every bound, so it takes the default rather
    -- than the clamp.
    if stored == nil or stored ~= stored then return UI.SHOPPING_LIST_WIDTH end
    if stored < UI.SHOPPING_LIST_MIN_WIDTH then return UI.SHOPPING_LIST_MIN_WIDTH end
    if stored > UI.SHOPPING_LIST_MAX_WIDTH then return UI.SHOPPING_LIST_MAX_WIDTH end
    return math.floor(stored)
end

-- ── The difference a stop shows (spec 2026-09-22 section 2.4, item 3) ────────

-- AHBuy.lua's refusal words mapped onto the diff panel's closed reason set, only where
-- they MEAN the same; anything else is said in the LANE's own sentence on the state line
-- (`wrong_page`, the acknowledgements, a listing that was the player's own).
DIFF.reason = {
    plan_stale = "plan_stale",
    not_available_here = "realm_changed",
    listing_moved = "listing_gone",
    cap_exceeded = "cap_exceeded",
    insufficient_funds = "funds_short",
    client_error = "identity_unprovable",
    quote_changed = "quote_changed",
    quantity_changed = "qty_changed",
}

-- A moved listing is said by WHAT moved (AHBuy.lua check 6's identity field): a
-- re-priced stack is a price change, a smaller one a quantity change; a field with no
-- counterpart (seller, auction id, sale state) is the listing gone. An unexplained
-- commodity quote (`quoteTotal`) is the total price moving past what the rows proved.
DIFF.moved = {
    buyoutCopper = "price_changed", count = "qty_changed", itemId = "item_changed",
    quoteTotal = "price_changed",
}

--- The diff panel's reason for one of the buy lane's refusal words, read with the
--- refusal's detail where the word alone does not say it, or nil where the catalog
--- ships none and the lane's own sentence is said instead.
function UI.ShoppingDiffReason(reason, detail)
    if type(reason) ~= "string" then return nil end
    -- A neutral house is not another realm: the task's own scope matched, so the stop
    -- draws no "built for another realm" diff and says the lane's own sentence instead.
    if reason == "not_available_here" and type(detail) == "table"
        and detail.cause == "neutral_house" then
        return nil
    end
    if reason == "listing_moved" and type(detail) == "table" then
        return DIFF.moved[detail.field] or DIFF.reason[reason]
    end
    return DIFF.reason[reason]
end

-- AHBuy.lua's refusal `field` onto the diff panel's own field keys (the panel names
-- only its ten). A field with no counterpart is not drawn: a row the panel cannot
-- label is a row the player cannot read.
DIFF.field = {
    buyoutCopper = "totalPrice", total = "totalPrice", maxTotal = "totalPrice",
    quoteTotal = "totalPrice", unit = "unitPrice",
    count = "qty", quantity = "qty", eligible = "qty",
    seller = "slot", saleStatus = "slot", auctionId = "slot",
    itemId = "item",
    money = "funds",
    revision = "planFreshness",
}

-- How a drawn field renders where the lane's value is not the panel's default kind.
DIFF.kind = { revision = "count" }

-- The two identity fields whose values mean nothing to a player: an auction's own id
-- and the client's sale-state code. Drawn as a pair of integers they read as numbers
-- to compare; the stop's sentence already says the listing went, so no row is drawn.
DIFF.unshown = { auctionId = true, saleStatus = true }

-- Whether a funds stop is the purse having FALLEN (the purse at the read covered the
-- cost, the purse now does not): only then is there a before and after.
function own.fundsFell(detail, ctx)
    local cost = type(detail) == "table" and tonumber(detail.was) or nil
    local atRead = type(ctx) == "table" and tonumber(ctx.fundsAtRead) or nil
    return cost ~= nil and atRead ~= nil and atRead >= cost
end

-- The panel field one of the lane's refusal fields is drawn as, or nil.
BBB._seams.ShoppingDiffField = function(field)
    if type(field) ~= "string" then return nil end
    return DIFF.field[field]
end

-- The fields one stop draws, or nil. Every pair is a before and after of one quantity: a
-- moved listing or recompiled task (the value shown against the one held now); a price
-- the server moved (agreed against the server's); a purse that FELL (`ctx.fundsAtRead`
-- against now; a purse that never held the cost is said in words, own.fundsFell); a cap
-- breach (the most the cap allows against the cost).
local function diffFields(reason, detail, ctx)
    if type(detail) ~= "table" then return nil end
    if reason == "insufficient_funds" then
        if not own.fundsFell(detail, ctx) then return nil end
        return { { key = "funds", kind = "money",
            was = tonumber(ctx.fundsAtRead), now = tonumber(detail.now) } }
    end
    if reason == "cap_exceeded" then
        if detail.field == "quantity" or detail.field == "eligible" then
            return { { key = "qty", kind = "count", was = detail.was, now = detail.now } }
        end
        if detail.field == "unit" then
            return { { key = "unitPrice", kind = "money", was = detail.was, now = detail.now } }
        end
        -- The ceiling on the whole purchase is not the total's "before": the pair
        -- read as a cap that moved. The lane's sentence names both figures instead.
        if detail.field == "maxTotal" then return nil end
        if detail.was ~= nil or detail.now ~= nil then
            return { { key = "cap", kind = "money", was = detail.was, now = detail.now } }
        end
        return nil
    end
    if reason == "quote_changed" then
        return { { key = "totalPrice", kind = "money", was = detail.was, now = detail.now } }
    end
    if reason == "quantity_changed" then
        return { { key = "qty", kind = "count", was = detail.was, now = detail.now } }
    end
    -- A line on the player's own list, edited under the press: the figure the pane
    -- showed against the one the line holds now.
    if reason == "list_changed" then
        if detail.field == "cap" then
            return { { key = "cap", kind = "money", was = detail.was, now = detail.now } }
        end
        if detail.field == "qty" then
            return { { key = "qty", kind = "count", was = detail.was, now = detail.now } }
        end
        return nil
    end
    if DIFF.unshown[detail.field] then return nil end
    -- A slot now holding another item names both items, in the client's own words
    -- (or "#id" while the client has not answered one): "Item 2589 -> 2592" is a
    -- difference nobody can read.
    if detail.field == "itemId" then
        local was, now = tonumber(detail.was), tonumber(detail.now)
        return { { key = "item", kind = "text",
            was = was and own.itemName(was) or nil, now = now and own.itemName(now) or nil } }
    end
    local key = DIFF.field[detail.field]
    if key == nil then return nil end
    return { { key = key, kind = DIFF.kind[detail.field],
        was = detail.was, now = detail.now } }
end

-- The diff a lane refusal draws: its catalog reason — none for a purse that never
-- held the cost, where the lane's sentence names both figures instead — and its
-- fields.
function own.diffFor(reason, detail, ctx)
    local diffReason = UI.ShoppingDiffReason(reason, detail)
    if reason == "insufficient_funds" and not own.fundsFell(detail, ctx) then
        diffReason = nil
    end
    return { reason = diffReason, fields = diffFields(reason, detail, ctx) }
end

-- ── The two acknowledgements (AHBuy.lua checks 7 and 8a) ────────────────────

-- The two spans the stale max price question writes, both in the shared age form ("2 h ago",
-- "1 h"), never a minutes-only count that reads "1440m ago" for a day. The age is its two
-- largest units that are not none ("1 d 1 m ago", "1 d 30 s ago", "1 h 30 s ago") where the
-- shared form would drop the lower one, so it never reads as the allowance it is past.
function own.capStaleSpans(ageSeconds, maxSeconds)
    ageSeconds = tonumber(ageSeconds) or 0
    local age = BBB.AgeAgoText(ageSeconds, { units = 2 }) or ""
    local whole = math.floor(ageSeconds)
    local days, hours = math.floor(whole / 86400), math.floor(whole / 3600) % 24
    local minutes, seconds = math.floor(whole / 60) % 60, whole % 60
    local unit = BBB.DurationUnitText
    local top, lower = nil, nil
    if days > 0 and hours == 0 then
        top = unit("day", days)
        lower = (minutes > 0 and unit("minute", minutes))
            or (seconds > 0 and unit("second", seconds)) or nil
    elseif days == 0 and hours > 0 and minutes == 0 and seconds > 0 then
        top, lower = unit("hour", hours), unit("second", seconds)
    end
    if top ~= nil and lower ~= nil then
        age = BBB.FormatLabel("UI_AGE_AGO", "%s ago", top .. " " .. lower)
    end
    return age, BBB.AgeSpanText(maxSeconds) or BBB.AgeAgoText(maxSeconds) or ""
end

BBB._seams.ShoppingCapStaleSpans = function(ageSeconds, maxSeconds)
    return own.capStaleSpans(tonumber(ageSeconds) or 0, tonumber(maxSeconds) or 0)
end

-- The question a live prompt asks, as a resolver, or nil.
local function ackQuestion(prompt)
    if prompt == nil then return nil end
    if prompt.kind == ACK.overDelivery then
        local count, remaining = prompt.count or 0, prompt.remaining or 0
        return function() return TEXT.overDelivery(count, remaining) end
    end
    if prompt.kind == ACK.capStale then
        local ageSeconds = tonumber(prompt.ageSeconds) or 0
        local maxSeconds = tonumber(prompt.maxAgeSeconds) or 0
        return function() return TEXT.capStale(own.capStaleSpans(ageSeconds, maxSeconds)) end
    end
    if prompt.kind == ACK.capOverHeld and prompt.fill then
        local multiple = prompt.multiple or tonumber(BBB.AH_BUY_CAP_HELD_MULTIPLIER) or 3
        local basis = type(prompt.held) == "table" and prompt.held.basis or nil
        local cap, spread, began = prompt.capCopper, prompt.spread == true, prompt.began
        return function() return TEXT.fillOverHeld(multiple, basis, cap, spread, began) end
    end
    if prompt.kind == ACK.capOverHeld then
        local held, figure = prompt.heldCopper, prompt.held
        local multiple = prompt.multiple or tonumber(BBB.AH_BUY_CAP_HELD_MULTIPLIER) or 3
        local offer = prompt.offer == true
        return function()
            return TEXT.capOverHeld(multiple, figure and figure.basis, held,
                own.heldAgeText(figure), offer)
        end
    end
    if prompt.kind == ACK.capUnheld then
        local cap = prompt.capCopper
        return function() return TEXT.capUnheld(cap) end
    end
    return nil
end

-- ── One view ────────────────────────────────────────────────────────────────

-- A press sized to its caption in this client's font, between a floor and a ceiling.
local function fitPress(button, floor, ceiling, region)
    if type(button) ~= "table" then return nil end
    local width = math.floor(textWidth(region or button.caption) + 2 * LAYOUT.PRESS_PADDING + 0.5)
    if width < floor then width = floor end
    if ceiling ~= nil and width > ceiling then width = ceiling end
    call(button, "SetWidth", width)
    return width
end

-- The widest of several captions one press may carry, measured on its own region.
local function fitPressToWords(button, floor, ceiling, words)
    if type(button) ~= "table" then return nil end
    local widest = floor
    for _, word in ipairs(words) do
        if type(button.SetKey) == "function" then button:SetKey(word[1], word[2]) end
        local width = fitPress(button, floor, ceiling)
        if type(width) == "number" and width > widest then widest = width end
    end
    call(button, "SetWidth", widest)
    return widest
end

-- A stack child that is only a positioning box for one line of regions: its height
-- is what the layout decided it needs, and the stack measures it through that.
local lineRowHeight = function(self) return self._shopHeight or 0 end

local function lineRow(parent, height)
    local frame = UI.Frame(parent, {})
    if frame == nil then return nil end
    frame._shopHeight = height
    frame.ContentHeight = lineRowHeight
    return frame
end

local function buildBand(detail, parent)
    local band = lineRow(parent, LAYOUT.BAND_HEAD_HEIGHT + LAYOUT.BAND_ROW_HEIGHT)
    if band == nil then return nil end
    detail.bandFrame = band
    detail._bandSpec = { measure = true }
    parent:Add(band, detail._bandSpec)
    detail.bandTitle = UI.Label(band, { font = "small", color = "text.head" })
    call(detail.bandTitle, "SetPoint", "TOPLEFT", band, "TOPLEFT", 0, 0)
    call(detail.bandTitle, "SetPoint", "TOPRIGHT", band, "TOPRIGHT", 0, 0)
    band.title = detail.bandTitle
    -- The heads and the rows stand on a well of their own under the caption, as the
    -- list's rows do; a build that cannot make one keeps them on the band. In the window
    -- the band already stands on the listings' well, and a well inside it would be a
    -- second recess.
    if detail.well == nil then band.well = UI.Frame(band, { material = "well" }) end
    local host = band.well or band
    detail.bandHost = host
    detail.bandHead = {}
    detail.band = {}
    -- Measures the ladder's mark words; never shown.
    detail.markProbe = UI.Label(host, { font = "small" })
    call(detail.markProbe, "Hide")
    -- ALL SEVEN built, whatever the player has chosen: WoW frames cannot be destroyed,
    -- so a band rebuilt on every column change would leak a full set of regions per
    -- change. The layout places the chosen ones that fit and the paint CLEARS the
    -- rest, which is rule 2 applied to a column the player turned off.
    for _, token in ipairs(UI.SHOPPING_COLUMNS) do
        local head = UI.Label(host, { font = "small", color = "text.low",
            width = columnWidth(token), justify = COLS.justify[token] })
        detail.bandHead[token] = head
        band["head" .. token] = head
    end
    for index = 1, UI.SHOPPING_LISTING_ROWS do
        local row = {}
        for _, token in ipairs(UI.SHOPPING_COLUMNS) do
            local kind = COLS.kind[token]
            local opts = { width = columnWidth(token), justify = COLS.justify[token] }
            local cell
            if kind == "money" then
                opts.mode = "table"
                cell = UI.MoneyText(host, opts)
            elseif kind == "number" then
                cell = UI.Value(host, opts)
            else
                opts.font = "small"
                opts.color = "text.mid"
                cell = UI.Label(host, opts)
            end
            row[token] = cell
            band["band" .. index .. token] = cell
            -- A named handle on the pane as well, which is what the suites read.
            detail["band" .. index .. token] = cell
        end
        -- The ladder's (Retail and WoW Forever, own.ladderSteps): a word marking the step,
        -- and the row itself a press that picks it, under the cells it lies over.
        row.mark = UI.Label(host, { font = "small", color = "text.mid", cell = true,
            width = 72, justify = "LEFT" })
        call(row.mark, "Hide")
        detail["band" .. index .. "mark"] = row.mark
        -- A press of no ground of its own: a ground on it would cover the cells, so its light
        -- under the pointer is a texture on the well, beneath them.
        row.hit = UI.Button(host, { kind = "ghost", border = false, material = false,
            sound = false, height = LAYOUT.BAND_ROW_HEIGHT,
            onClick = function(self) own.pickPressed(self) end })
        row.light = own.rowLight(host)
        if row.hit ~= nil then
            row.hit._hintFn = function() return own.stepHint(row.hit._step) end
            row.hit._light = row.light
            call(row.hit, "HookScript", "OnEnter", own.stepLightOn)
            call(row.hit, "HookScript", "OnLeave", own.stepLightOff)
            call(row.hit, "HookScript", "OnHide", own.stepLightOff)
            call(row.hit, "Hide")
        end
        detail["band" .. index .. "hit"] = row.hit
        detail.band[index] = row
    end
    return band
end

-- ── The line editor (a line on the player's own list) ───────────────────────

own.MARKET_ROW_HEIGHT = 20

-- The editor grid's rows, by id: plain data ids the grid does not already answer to
-- (a row is published on the grid under its id, beside the stepper and the box).
own.FIELD = { qty = "qtyField", cap = "capField", market = "market", buyout = "buyout" }

-- The market line's two figures, in the order they are drawn. Each is a grid of one
-- row (`grid`, its row's `id`), the row under it that holds its source and age when
-- they stand there (`ageRow`), the quote's field it shows (`field`), the chip's own
-- word for whose age to say (`figure`), and the press that saves it as the max price.
own.FIGURES = {
    { grid = "marketGrid", ageRow = "marketAgeRow", id = own.FIELD.market,
      field = "market", figure = "market", press = "useMarket", label = TEXT.marketLabel },
    { grid = "buyoutGrid", ageRow = "buyoutAgeRow", id = own.FIELD.buyout,
      field = "buyout", press = "useBuyout", label = TEXT.buyoutLabel, gap = "xs" },
}

-- The room the mark before a line under the max price box takes: the warn state's
-- glyph in its own hue, beside words in the primary text colour, so the reason is not
-- the faintest line on the pane and is never said by colour alone.
own.HINT_GLYPH_ROOM = 16

-- Whether a frame takes the pointer's motion (and where the client cannot say so
-- apart, the mouse): for a row whose hover says more than the row can.
function own.setHover(frame, on)
    if type(frame) ~= "table" or frame._shopHover == on then return end
    frame._shopHover = on
    if call(frame, "SetMouseMotionEnabled", on) == false then
        call(frame, "EnableMouse", on)
    end
end

-- A market figure's source and age on its grid's hover, for the one shape that can
-- still cut them: a pane too short to stand them under their figures keeps them
-- beside (own.squeezeEditor), and a sentence wider than the room there is cut. The
-- grid takes the pointer only while that is so (own.layoutAges).
function own.hoverAge(grid, spec)
    if type(UI.AttachTooltip) ~= "function" or type(grid) ~= "table" then return false end
    -- The sentence as drawn (GetText), not the chip's own latch: the harness keeps its
    -- shown flag in a field of the same name.
    return (pcall(UI.AttachTooltip, grid, {
        -- The row's label as drawn: a variant line's floor is labelled for any variant.
        captionFn = function()
            local row = type(grid._rows) == "table" and grid._rows[spec.id] or nil
            local text = row ~= nil and call(row.label, "GetText") or nil
            if type(text) == "string" and text ~= "" then return text end
            return spec.label()
        end,
        bodyFn = function()
            local text = call(grid.ageChip, "GetText")
            return type(text) == "string" and text or nil
        end,
    }))
end

-- The market line taken down as one: the two figures, the rows under them and the
-- ratio's row (the squeeze ladder's last rung, and a line with no figure to show).
function own.hideMarket(detail)
    for _, spec in ipairs(own.FIGURES) do
        local grid = detail[spec.grid]
        if grid ~= nil and type(grid.ShowRow) == "function" then
            grid:ShowRow(spec.id, false)
        end
        setShown(grid, false)
        setShown(grid ~= nil and grid.ageChip or nil, false)
        setShown(detail[spec.ageRow], false)
    end
    setShown(detail.marketRow, false)
end

-- The cap box at its declared width, or wider where its placeholder needs it: the
-- box's own chrome (its insets and its coin mark) is what it keeps beside the words.
own.CAP_BOX_WIDTH = 104

function own.fitCapBox(box, row)
    local placeholder = box and box.placeholder
    if placeholder == nil then return end
    -- Coin boxes draw no hint: the field is as wide as its three boxes and coins.
    if type(UI.MoneyInCoins) == "function" and UI.MoneyInCoins(box) then
        local coins = UI.MoneyInputWidth(box, own.CAP_BOX_WIDTH)
        if type(row) == "table" and row.controlWidth ~= coins then row.controlWidth = coins end
        return
    end
    local boxWidth = frameWidth(box, own.CAP_BOX_WIDTH)
    -- The room beside the words, off their anchors: their own width is not resolved
    -- before the box is first placed.
    local chrome = 0
    local okCount, count = pcall(placeholder.GetNumPoints, placeholder)
    for index = 1, (okCount and tonumber(count)) or 0 do
        local ok, point, _, _, x = pcall(placeholder.GetPoint, placeholder, index)
        if ok and type(x) == "number" and type(point) == "string" then
            if point:find("LEFT$") then chrome = chrome + x end
            if point:find("RIGHT$") then chrome = chrome - x end
        end
    end
    if chrome <= 0 then chrome = 8 end
    local want = math.max(own.CAP_BOX_WIDTH, math.ceil(textWidth(placeholder) + chrome))
    if want ~= boxWidth then call(box, "SetWidth", want) end
    -- The grid places the box at the width its row declares.
    if type(row) == "table" and row.controlWidth ~= want then row.controlWidth = want end
end

-- THE AMOUNT THE BOX READ, beside it, only while the box holds a draft differing from the
-- saved figure; meanwhile the saved figure's source is cleared from the shared slot. With
-- no amount the echo hides (its muted dash beside an empty box reads as a price).
function own.echo(editRow, copper)
    local echo = editRow and editRow.capEcho
    if echo == nil then return end
    local row = taskByUid(own.editorKey)
    local saved = isLocal(row) and row.capCopper or nil
    local drafting = own.capDraftBox ~= nil and own.capDraftBox == editRow.cap
        and copper ~= saved
    -- Coin boxes say the amount themselves.
    if drafting and copper ~= nil
        and not (type(UI.MoneyInCoins) == "function" and UI.MoneyInCoins(editRow.cap)) then
        echo:SetCopper(copper)
        call(echo, "Show")
    else
        clearMoney(echo)
        call(echo, "Hide")
    end
    if drafting then
        clearLabel(editRow.capSource)
    else
        own.paintCapSource(editRow, row)
    end
    return drafting
end

-- The saved max price's source and when it was set, in the cap row's source slot.
function own.paintCapSource(editRow, task)
    local source = editRow and editRow.capSource
    if source == nil then return end
    if not isLocal(task) or task.capCopper == nil then
        -- Coin boxes draw no hint: the words an empty box showed stand on this line.
        if isLocal(task) and editRow._capHint ~= nil and type(UI.MoneyInCoins) == "function"
            and UI.MoneyInCoins(editRow.cap) then
            setResolver(source, editRow._capHint)
        else
            clearLabel(source)
        end
        return
    end
    local age = task.capSetAt and ask("ScanAgeText", task.capSetAt) or nil
    local basis = task.capBasis
    if basis == "market" and task.origin == "deals" then basis = "deal" end
    setResolver(source, function() return TEXT.localCapSource(basis, age) end)
end

-- ── The list header: the picker, the add box, and the list's own presses ────
--
-- Above the left list, in both mounts. The PICKER shows every row, the synced rows, or
-- one of the player's lists. The ADD BOX takes a drag or a shift-click
-- (UI.ItemDropTarget); a drag onto the list lands there too.
-- One press height on a mount: the theme's bar step in the window, the inline step in a
-- dock.
function own.pressHeight(view)
    local dock = type(view) == "table" and view.dock
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.control) == "function" then
        local ok, height = pcall(theme.control, dock and "md" or "lg")
        if ok and type(height) == "number" and height > 0 then return height end
    end
    return dock and 22 or LAYOUT.PRESS_HEIGHT
end

-- The picker's list never opens narrower than this, nor wider than PICKER_MAX: a list's
-- longest name and its count stand whole at the shipped faces.
own.PICKER_WIDTH = 160
own.PICKER_MAX = 480

-- Whether `holder`, the edit box holding the keyboard, is the view's finder box or sits in
-- its line's Quantity or Max price field.
function own.holdsKeyboard(view, holder)
    local detail = view.detail
    local editRow = type(detail) == "table" and detail.editRow or nil
    local finder = view.finder
    local box = type(finder) == "table" and finder.box or nil
    local qty = type(editRow) == "table" and editRow.qty or nil
    local cap = type(editRow) == "table" and editRow.cap or nil
    local up = holder
    for _ = 1, 6 do
        if type(up) ~= "table" then return false end
        if up == box or (qty ~= nil and up == qty) or (cap ~= nil and up == cap) then return true end
        up = call(up, "GetParent")
    end
    return false
end

function own.buildHeader(view, root)
    local header = UI.Frame(root, {})
    if header == nil then return nil end
    view.header = header
    view.container.header = header
    local press = view.press

    header.newList = UI.Button(header, {
        kind = "secondary", width = 90, height = press,
        key = "SHOP_LIST_NEW", fallback = "New list",
        onClick = function() own.newListPress(view) end,
    })
    local newWidth = fitPress(header.newList, 70, 160) or 90

    -- The picker is the kit's dropdown: every row, the synced rows, or one of the
    -- player's lists, its list filled by own.paintPicker and never narrower than the
    -- field this mount lays out beside New list.
    local column = BBB:ShoppingListWidth()
    local mount = view.dock and call(view.host, "Mode")
    if view.dock and mount ~= "embedded" and mount ~= "pane" then
        column = tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.SHOPPING_COMPACT_WIDTH
    end
    header.picker = UI.Dropdown(header, {
        dynamic = true, items = {}, width = own.PICKER_WIDTH, height = press,
        popupWidth = math.max(own.PICKER_WIDTH, column - newWidth - themeSpace("md", 8)),
        popupMaxWidth = own.PICKER_MAX,
        -- Every choice the room under the field holds (every row, the synced rows, each
        -- list), not the kit's dozen: the wheel reaches only what the screen cannot hold.
        maxRows = 2 + (tonumber(BBB.SHOPPING_LOCAL_LISTS_MAX) or 50),
        onSelect = function(id) BBB:ShoppingPickList(id) end,
    })
    if header.picker ~= nil then
        -- The handles the pane has always published: the field's words and its list.
        header.picker.word = call(header.picker, "EnsureCaption")
        header.popup = header.picker.popup
    end

    -- On Retail and WoW Forever the box is the finder (UI/WatchFinder.lua): a typed name or
    -- number lists matches over the list, and a pick puts the line on it and reads it
    -- (own.findPick). A shift-click reaches it while the tab is in view and no edit box holds
    -- the keyboard but its own, Quantity's or Max price's (own.holdsKeyboard), so a run of
    -- shift-clicks adds a line each. On WoW Forever it finds gear by its versions, as Watch's
    -- does. Elsewhere it is the drop target, taking links alone.
    if not view.twin and own.updatedClient() and type(UI.WatchFinder) == "function" then
        local ok, finder = pcall(UI.WatchFinder, header, {
            height = press, listParent = root, hostPlaces = true,
            badges = false, byItem = not own.versionLines(), releaseHidden = true,
            heldPrices = function() return ask("GetGameVersion") == "forever" end,
            placeholder = TEXT.findPlaceholder, hint = TEXT.findHint,
            onPick = function(itemId, link, suffix) return own.findPick(itemId, link, suffix) end,
            onChange = function() own.scheduleRefresh() end,
        })
        if ok and type(finder) == "table" and type(finder.box) == "table" then
            header.finder, view.finder = finder, finder
            view.container.finder, view.container.finderList = finder, finder.list
            header.drop = finder.box
            if type(UI.TakeLinksInView) == "function" then
                UI.TakeLinksInView(finder.box, function() return viewIsVisible(view) end,
                    function(holder) return own.holdsKeyboard(view, holder) end)
            end
        end
    end
    if header.drop == nil then
        header.drop = UI.ItemDropTarget(header, {
            height = press,
            onItem = function(itemId)
                BBB:ShoppingAddItem(itemId, 1)
                if header.drop ~= nil then header.drop:Clear() end
            end,
        })
    end

    -- The name box, for a new list and a rename, with its caption before it: an
    -- empty field under the picker read as a second list dropdown.
    header.nameLabel = UI.Label(header, { font = "body", color = "text.mid" })
    setResolver(header.nameLabel, TEXT.nameLabel)
    header.nameBox = UI.EditBox(header, {
        height = press, maxLetters = 48,
        placeholderKey = "SHOP_LIST_NAME_PLACEHOLDER", placeholderFallback = "Name the list",
        onChange = function(text) if own.editing then own.editing.text = text end end,
        onEnter = function(text) own.commitName(text) end,
    })
    header.save = UI.Button(header, {
        kind = "primary", width = 70, height = press,
        key = "SHOP_LIST_SAVE", fallback = "Save",
        onClick = function() own.commitName(header.nameBox and header.nameBox:GetContents()) end,
    })
    fitPress(header.save, 60, 120)
    header.cancel = UI.Button(header, {
        kind = "ghost", width = 70, height = press,
        key = "SHOP_LIST_CANCEL", fallback = "Cancel",
        onClick = function()
            own.editing, own.confirmDelete = nil, nil
            BBB:ShoppingRefresh()
        end,
    })
    fitPress(header.cancel, 60, 120)

    -- The list's own presses.
    header.rename = UI.Button(header, {
        kind = "ghost", width = 80, height = press,
        key = "SHOP_LIST_RENAME", fallback = "Rename",
        onClick = function()
            own.editing = { mode = "rename", listId = own.contextListId() }
            own.confirmDelete = nil
            BBB:ShoppingRefresh()
            call(header.nameBox, "SetFocus")
        end,
    })
    fitPress(header.rename, 60, 140)
    -- TWO PRESSES on our own frame, never a StaticPopup (shared Blizzard state): a quiet
    -- one asks, then the DANGER press deletes beside a quiet Cancel.
    header.delete = UI.Button(header, {
        kind = "ghost", width = 80, height = press,
        key = "SHOP_LIST_DELETE", fallback = "Delete",
        onClick = function() own.deletePress(view, false) end,
    })
    fitPress(header.delete, 60, 140)
    header.deleteConfirm = UI.Button(header, {
        kind = "danger", width = 80, height = press,
        key = "SHOP_LIST_DELETE", fallback = "Delete",
        onClick = function() own.deletePress(view, true) end,
    })
    fitPress(header.deleteConfirm, 60, 140)
    header.moveUp = UI.Button(header, {
        kind = "ghost", width = 80, height = press,
        key = "SHOP_LIST_MOVE_UP", fallback = "Move list up",
        onClick = function() BBB:ShoppingMoveList(own.contextListId(), -1) end,
    })
    fitPress(header.moveUp, 60, 140)
    header.moveDown = UI.Button(header, {
        kind = "ghost", width = 90, height = press,
        key = "SHOP_LIST_MOVE_DOWN", fallback = "Move list down",
        onClick = function() BBB:ShoppingMoveList(own.contextListId(), 1) end,
    })
    fitPress(header.moveDown, 60, 140)
    header.copy = UI.Button(header, {
        kind = "secondary", width = 140, height = press,
        key = "SHOP_LIST_COPY", fallback = "Copy to my lists",
        onClick = function() BBB:ShoppingCopySynced() end,
    })
    fitPress(header.copy, 110, 220)
    -- On Retail and WoW Forever the fill press is built with the rest, so the press row's room
    -- is measured with it from the first layout (own.pressBand).
    if own.updatedClient() and own.fillListClient() and own.fillPress(view) ~= nil then
        call(header.fillCaps, "Hide")
    end

    -- The confirm sentence and the message line, both wrapping; on Retail and WoW Forever the
    -- message is one line whose room the header always keeps, the whole on its hover.
    header.confirm = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.hi" })
    local oneLine = own.updatedClient()
    header.message = UI.TextBlock(header, { maxLines = oneLine and 1 or 2, font = "small",
        color = "text.mid" })
    if oneLine and header.message ~= nil then
        -- Never shown: it measures that one line.
        header.messageRoom = UI.TextBlock(header, { maxLines = 1, font = "small",
            color = "text.mid" })
        call(header.messageRoom, "Hide")
    end

    return header
end

-- The list's press that sets its empty max prices, built the first time a paint offers it
-- (Retail and WoW Forever), so no other client carries it. Its hover says what it sets them
-- to, and after a press how many lines that left (own.fillHint), at once under the pointer.
function own.fillPress(view)
    local header = view.header
    if type(header) ~= "table" then return nil end
    if header.fillCaps == nil then
        header.fillCaps = UI.Button(header, {
            kind = "secondary", width = 140, height = view.press,
            key = "SHOP_SET_CAPS", fallback = "Set max prices",
            onClick = function(self)
                local under = rawget(self, "_hovered") == true
                BBB:ShoppingFillListCaps()
                if type(UI.RefreshTooltip) == "function" then UI.RefreshTooltip(self, under) end
            end,
        })
        fitPress(header.fillCaps, 110, 240)
        header.fillCaps._hintFn = function() return own.fillHint() or own.setCapsText() end
    end
    return header.fillCaps
end

function own.commitName(text)
    local editing = own.editing
    if editing == nil then return end
    if editing.mode == "rename" and editing.listId ~= nil then
        BBB:ShoppingRenameList(editing.listId, text)
    else
        BBB:ShoppingCreateList(text)
    end
end

-- A string that came off disk (a list's name, or a sentence carrying one), through
-- the one sanitizer, for the one place this file hands such a string to something
-- other than a widget's own untrusted setter: a tooltip's lines. FAIL CLOSED, like
-- the widgets: no sanitizer, no line.
function own.safeText(text, bytes)
    local echo = BBB.SafeEcho
    if type(echo) ~= "function" or type(text) ~= "string" then return nil end
    local ok, safe = pcall(echo, text, bytes or UI.UNTRUSTED_DEFAULT_BYTES or 480)
    if ok and type(safe) == "string" and safe ~= "" then return safe end
    return nil
end

-- One line of ours on the shared tooltip, by role, through the kit's one writer
-- (UI.TooltipLine: the client's white title, gold line); plain where a build has none.
function own.tipLine(tip, role, text)
    if type(UI.TooltipLine) == "function" then return UI.TooltipLine(tip, role, text) end
    return (pcall(tip.AddLine, tip, text))
end

-- The "also on" row's hover: the line as drawn, then every other list the item is on,
-- ONE TO A TOOLTIP LINE. The row takes the pointer only while there is a rest to show
-- (motion only, since nothing under it takes a click). Lines were sanitized at paint.
function own.hoverAlsoOn(row)
    call(row, "SetScript", "OnEnter", function(self)
        local tip = _G.GameTooltip
        local names = self._names
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
            or type(tip.AddLine) ~= "function" or type(names) ~= "table" or #names == 0 then
            return
        end
        pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
        if type(self._said) == "string" then own.tipLine(tip, "title", self._said) end
        for _, name in ipairs(names) do own.tipLine(tip, "line", name) end
        if type(tip.Show) == "function" then pcall(tip.Show, tip) end
    end)
    call(row, "SetScript", "OnLeave", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
        if type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            if ok and owner ~= nil then
                owner = BBB.PlainValue(owner)
                if owner == nil or owner ~= self then return end
            end
        end
        pcall(tip.Hide, tip)
    end)
    return true
end

-- A wrapping line's height at the width it has been given: what its words fold to,
-- never more than `maxLines` of them, and nothing for a line with no words.
function own.linesHeight(region, maxLines)
    if type(UI.TextHeight) ~= "function" then return 0 end
    local ok, height = pcall(UI.TextHeight, region, 0)
    if not ok or type(height) ~= "number" or height <= 0 then return 0 end
    local line = call(region, "GetLineHeight")
    if type(line) ~= "number" or line <= 0 then line = LAYOUT.STRIP_LINE_HEIGHT end
    return math.ceil(math.min(height, (maxLines or 1) * line))
end

-- A WINDOW SURFACE HOLDING A RUN OF THE PANE'S ROWS: a frame wearing `material`, one
-- child of the pane's stack, and the stack inside it that lays those rows out, standing
-- the surface's pad in from its edges (own.setSurfacePad). Measured as its rows' height
-- and both pads, or `_shopFill` where the layout holds it taller (the listings' well down
-- to the bar); the inner stack is told its width by the pane's own measuring pass and kept
-- as tall as its rows, so none stands outside it.
function own.surfaceStack(detail, material)
    local frame = UI.Frame(detail, { material = material })
    if frame == nil then return nil end
    local stack = UI.Stack(frame, { gap = "sm" })
    if stack == nil then
        call(frame, "Hide")
        return nil
    end
    frame.stack = stack
    frame._shopPad = 0
    function frame:SetTextWidth(width)
        local w = tonumber(width)
        if w == nil or w ~= w or w <= 0 then return false end
        self._shopWidth = w
        local inner = math.max(1, w - 2 * self._shopPad)
        if self._shopInnerW ~= inner then
            self._shopInnerW = inner
            call(self.stack, "SetWidth", inner)
        end
        return true
    end
    function frame:ContentHeight()
        local inner = self.stack:Reflow() or 0
        if self._shopInner ~= inner then
            self._shopInner = inner
            call(self.stack, "SetHeight", math.max(1, inner))
        end
        local height = inner > 0 and (inner + 2 * self._shopPad) or 0
        self._shopNatural = height
        return math.max(height, self._shopFill or 0)
    end
    return frame
end

-- THE WELL'S SENTENCE NEVER CROSSES A PRESS: centred in the whole well while the well
-- holds nothing else, and in the room under the stock presses while they stand in it.
-- Latched on the presses and the well's pad.
function own.standPrompt(detail)
    local prompt, well = detail.prompt, detail.well
    if prompt == nil or well == nil then return false end
    local row = shownFlag(detail.stockRow) and detail.stockRow or nil
    local pad = tonumber(well._shopPad) or 0
    local key = row ~= nil and pad or false
    if detail._promptUnder == key then return false end
    detail._promptUnder = key
    call(prompt, "ClearAllPoints")
    if row ~= nil then
        call(prompt, "SetPoint", "TOPLEFT", row, "BOTTOMLEFT", -pad, 0)
    else
        call(prompt, "SetPoint", "TOPLEFT", well, "TOPLEFT", 0, 0)
    end
    call(prompt, "SetPoint", "BOTTOMRIGHT", well, "BOTTOMRIGHT", 0, 0)
    return true
end

-- The pad both window surfaces keep inside their edges: the theme's `md` step in the wide
-- pane, `sm` where the narrow window stacks the pane under the list and every unit is a
-- row the list keeps. LATCHED.
function own.setSurfacePad(detail, pad)
    for _, surface in ipairs({ detail.card or false, detail.well or false }) do
        if surface and surface._shopPad ~= pad then
            surface._shopPad = pad
            call(surface.stack, "ClearAllPoints")
            call(surface.stack, "SetPoint", "TOPLEFT", surface, "TOPLEFT", pad, -pad)
            if surface._shopWidth ~= nil then
                local width = surface._shopWidth
                surface._shopWidth = nil
                surface:SetTextWidth(width)
            end
        end
    end
    -- The well's sentence is placed off its rows, which just moved with the pad.
    own.standPrompt(detail)
end

-- Both surfaces worn at `pad`, or stood down at 0: their grounds hidden, their rows at the
-- pane's own edges. LATCHED.
function own.setSurfaces(detail, pad)
    own.setSurfacePad(detail, pad)
    for _, surface in ipairs({ detail.card or false, detail.well or false }) do
        if surface and surface._shopWorn ~= (pad > 0) then
            surface._shopWorn = pad > 0
            call(surface.surface, "SetShown", pad > 0)
        end
    end
end

-- The pad the window's surfaces keep inside their edges, 0 on a mount without them.
function own.surfacePad(detail)
    local surface = detail.card or detail.well
    return surface ~= nil and surface._shopPad or 0
end

-- ── Watch's presses (WoW Forever) ───────────────────────────────────────────
--
-- Each is a click handler and nothing else: Start watching is the only place Watch is
-- started from, and no timer, frame script or event reaches it.

function own.watchStartPress(view)
    if own.watchSettling(own.watchStartMovedAt) then return end
    if own.dealsShown() then
        local box = view.header and view.header.profitBox
        if own.watchFocused(box) then call(box, "ClearFocus") end
        if own.dealsSaid then return BBB:ShoppingRefresh() end
    end
    local started = BBB:WatchStart()
    -- A press Start refused repaints, so the greyed press and its reason say why.
    if not started then BBB:ShoppingRefresh() end
end

function own.watchStopPress()
    own.watchStartMovedAt = own.watchNow()
    BBB:WatchStop("player")
end

-- A CLICK MEANT FOR THE PRESS BEFORE IT DOES NOTHING: Start watching takes Stop watching's
-- caption, and the header's Stop comes and goes as Watch starts and stops, so a click
-- within the confirm settle of that change (the second click of a double click, or one
-- aimed at a Stop that just went) is dropped.
function own.watchNow()
    local get = _G.GetTime
    if type(get) ~= "function" then return nil end
    local ok, now = pcall(get)
    return ok and tonumber(now) or nil
end

function own.watchSettling(at, seconds)
    local now = own.watchNow()
    return at ~= nil and now ~= nil and (now - at) < (seconds or UI.CONFIRM_SETTLE_SECONDS or 0.4)
end

function own.watchRunning()
    local state = ask("WatchState")
    return type(state) == "table" and state.running == true
end

function own.watchDismissPress(detail)
    local hit = own.watchHit
    if type(hit) == "table" and own.watchBuying(detail, hit.taskUid) then
        BBB:ShoppingRefresh()
        return
    end
    -- Not this one stands where Stop watching stood a frame before the listing landed: a
    -- click inside the listing's own dwell was aimed at that, and lets nothing go.
    local dwell = type(hit) == "table" and hit.dwell or nil
    if type(dwell) == "table" then
        local now = own.watchNow()
        if dwell.at == nil or (now ~= nil and now - dwell.at < (tonumber(dwell.seconds) or 0)) then
            return
        end
    end
    BBB:WatchDismiss()
end

-- The Watch tab's one press while Watch runs, in its header: it stops Watch and nothing
-- else. A click inside the settle of the press's last change of words does nothing, so a
-- double click on Start watching never stops what it started.
function own.watchTogglePress()
    if own.watchSettling(own.watchToggleMovedAt) then return end
    local state = ask("WatchState")
    if type(state) == "table" and state.running == true then own.watchStopPress() end
end

-- A switch of the Watch tab pressed. A click within the settle of the press above it (the
-- second click of a double click on Start watching or Stop watching), or
-- within the dwell after a listing ended (the switches come up where Not this one and
-- Buy next stood, and Buy next is a press players repeat), flips nothing: the box goes
-- back to what the setting says.
function own.watchSwitchPress(id, on)
    if own.watchSettling(own.watchStartMovedAt)
        or own.watchSettling(own.watchHitEndedAt, tonumber(BBB.AHW_DWELL) or 1)
        or BBB:SetPreference(id, on) ~= true then
        BBB:ShoppingRefresh()
    end
end

-- Deals' chips, ticks and minimum profit (Deals, WoW Forever). Each is refused while
-- Watch runs, and the chips and ticks grey then.
function own.dealsModePress(id)
    BBB:SetWatchMode(id)
    own.scheduleRefresh()
end

function own.dealsTickPress(id, on)
    BBB:SetWatchDealsCategory(id, on)
    own.scheduleRefresh()
end

-- Enter in the minimum profit box, or the keyboard leaving it: the amount is written
-- through the store, and one the setting refuses stays in the box with its reason under
-- it. An empty box puts the stored figure back.
function own.dealsProfitEntered(copper, valid, leaving)
    if valid == false then
        own.dealsSaid, own.dealsSaidFor = TEXT.capInvalid(), nil
    elseif copper == nil then
        own.dealsSaid = nil
    elseif not (leaving and own.dealsSaid ~= nil and own.dealsSaidFor == copper) then
        local ok, word, sentence = BBB:SetWatchDealsMinProfit(copper)
        if ok then
            own.dealsSaid = nil
        elseif word == "unreadable" and sentence ~= nil then
            own.dealsSaid, own.dealsSaidFor = sentence, copper
        else
            own.dealsSaid = sentence or label("AUC_DEFAULT_REFUSED_INVALID",
                "That is not a value this setting takes. Nothing was changed.")
            own.dealsSaidFor = copper
        end
    end
    own.scheduleRefresh()
end

function own.dealsProfitHint()
    return label("SHOP_DEALS_PROFIT_HINT", "What a vendor pays, less the listing's price.")
end

function own.dealsProfitReason() return own.dealsSaid end

-- Watch's two switches under its idle pane: the sound and the chat line of a listing
-- found, the same two settings the Settings page holds.
function own.buildWatchSwitches(view, detail)
    if view.kind ~= "watch" or not own.watchOffered() or type(UI.CheckBox) ~= "function" then
        return
    end
    local row = lineRow(detail, 0)
    if row == nil then return end
    detail.watchSwitches = row
    local height = themeRow("header", 22)
    row._switchHeight = height
    -- A short word on the row; the Settings page's own caption for the switch on its hover.
    local function switch(id, words, caption, y)
        local box = UI.CheckBox(row, {
            row = true, fit = true, height = height, text = words,
            point = { "TOPLEFT", row, "TOPLEFT", 0, -y },
            onToggle = function(on) own.watchSwitchPress(id, on) end,
        })
        if box ~= nil then box._prefId, box._hintFn = id, caption end
        return box
    end
    row.sound = switch("watch.sound", function()
        return label("SHOP_WATCH_SWITCH_SOUND", "Sound")
    end, function()
        return label("PREF_WATCH_SOUND", "Play a sound when Watch finds a listing")
    end, 0)
    row.chat = switch("chat.watch", function()
        return label("SHOP_WATCH_SWITCH_CHAT", "Chat line")
    end, function()
        return label("PREF_CHAT_WATCH", "Say in chat when Watch finds a listing")
    end, height)
    detail:Add(row, { measure = true })
    call(row, "Hide")
end

-- The switches as the settings stand, shown under Watch's idle view (not beside an empty
-- list).
function own.paintWatchSwitches(view)
    local detail = view.detail
    local row = type(detail) == "table" and detail.watchSwitches or nil
    if row == nil then return end
    detail._switchesLive = detail._watchIdle == true
    setShown(row, detail._switchesLive)
    if not detail._switchesLive then return end
    for _, box in ipairs({ row.sound or false, row.chat or false }) do
        if box then
            call(box, "SetChecked", BBB:Preference(box._prefId) == true)
            call(box, "Refresh")
            if BBB:PreferenceUsable(box._prefId) == true then
                call(box, "SetReason", nil)
            else
                call(box, "SetReason", "SHOP_WATCH_SOUND_NEEDS",
                    "Turn on Sounds on the Settings page first.")
            end
        end
    end
end

-- The switches' row as tall as the two it holds, or down.
function own.layoutWatchSwitches(detail)
    local row = detail.watchSwitches
    if row == nil then return end
    local live = detail._switchesLive == true
    setShown(row, live)
    row._shopHeight = live and 2 * (row._switchHeight or 0) or 0
end

-- The Watch tab's first rung on a pane too short: the switches go (the Settings page still
-- holds them) before a row of the list does. Answers whether they were up.
function own.dropWatchSwitches(detail)
    local row = detail.watchSwitches
    if row == nil or not shownFlag(row) then return false end
    setShown(row, false)
    row._shopHeight = 0
    return true
end

-- The spend bound's hover, over its line in Watch's ready view: how the bound is reckoned.
-- A frame of its own, since a text region takes no pointer.
function own.buildWatchSpendHover(view, detail)
    local line = type(detail.state) == "table" and detail.state.nextStep or nil
    if view.kind ~= "watch" or line == nil or type(UI.AttachTooltip) ~= "function" then return end
    local hover = UI.Frame(detail.state, {})
    if hover == nil then return end
    detail.watchSpendHover = hover
    call(hover, "SetPoint", "TOPLEFT", line, "TOPLEFT", 0, 0)
    call(hover, "SetPoint", "BOTTOMRIGHT", line, "BOTTOMRIGHT", 0, 0)
    call(hover, "EnableMouse", true)
    UI.AttachTooltip(hover, { bodyFn = TEXT.watchSpendHint })
    call(hover, "Hide")
end

-- A deal's own rows on the Watch tab (Deals, WoW Forever), in the editor's place: Vendor
-- pays, its source on hover, and Profit.
function own.buildDealBlock(view, detail, block)
    if view.kind ~= "watch" or type(BBB.WatchDealsOffered) ~= "function" then return end
    local row = lineRow(block, 0)
    if row == nil then return end
    detail.dealBlock = row
    block:Add(row, { measure = true })
    row.vendorLabel = UI.Label(row, { key = "SHOP_DEALS_VENDOR", fallback = "Vendor pays",
        font = "small", color = "text.mid" })
    row.vendor = UI.MoneyText(row, { mode = "table", justify = "LEFT", pad = false })
    row.profitLabel = UI.Label(row, { key = "SHOP_DEALS_PROFIT_ROW", fallback = "Profit",
        font = "small", color = "text.mid" })
    row.profit = UI.MoneyText(row, { mode = "table", justify = "LEFT", pad = false })
    row.vendorHover = UI.Frame(row, {})
    if type(UI.AttachTooltip) == "function" and row.vendorHover ~= nil then
        UI.AttachTooltip(row.vendorHover, { bodyFn = function() return own.dealVendorHint() end })
    end
    call(row, "Hide")
end

local function buildDetail(view, root)
    local detail = UI.Stack(root, { gap = "sm" })
    if detail == nil then return nil end
    view.detail = detail
    detail._press = view.press
    -- Which kind of mount the pane is on: the editor and the paint read it.
    detail._kind = view.kind
    -- The handle the CONTAINER keeps: every fence walk follows non-underscore handles.
    view.container.detail = detail

    -- State (a)'s sentence, as the stack's first child. How tall it stands is the
    -- layout's to say (own.fitIdle): the stack reads this spec again on every reflow.
    detail.state = UI.StateView(detail, { height = LAYOUT.STATE_HEIGHT, well = true })
    detail._stateSpec = { height = LAYOUT.STATE_HEIGHT }
    detail:Add(detail.state, detail._stateSpec)
    own.buildWatchSpendHover(view, detail)
    own.buildWatchSwitches(view, detail)

    -- The task's item, tall enough to be a target: it takes the pointer for the
    -- item's tooltip and the shift-click that links it.
    -- The pane's heading: the item's name in the heading face.
    detail.item = UI.ItemCell(detail, { height = LAYOUT.ITEM_HEIGHT, size = LAYOUT.ITEM_ICON,
        font = "head" })
    detail:Add(detail.item, { height = LAYOUT.ITEM_HEIGHT })

    -- In the window the item's rows stand on a card under its heading and what the
    -- auction house said of it on a well down to the bar; a dock's pane keeps them on
    -- its own ground, every row a child of the pane's stack.
    local block, offers = detail, detail
    if not view.dock then
        detail.card = own.surfaceStack(detail, "card")
        if detail.card ~= nil then
            detail:Add(detail.card, { measure = true })
            block = detail.card.stack
        end
        detail.well = own.surfaceStack(detail, "well")
        if detail.well ~= nil then
            detail._wellSpec = { measure = true }
            detail:Add(detail.well, detail._wellSpec)
            offers = detail.well.stack
        end
    end

    -- The list the task came from: website-authored, so one truncated line with its
    -- whole self on the hover (spec 2026-09-22 section 2.5).
    -- Two lines: a synced task's title, the website's own words for it, runs longer
    -- than a list's name.
    detail.listName = UI.TextBlock(block, { maxLines = 2, font = "small",
        color = "text.mid" })
    block:Add(detail.listName, { measure = true })

    -- The other lists the same item is on, on a line of their own under the list's name
    -- (joined onto the name, the count was what a long name cut off): up to two lines,
    -- its hover naming every one.
    local alsoRow = lineRow(block, 0)
    detail.alsoOn = alsoRow
    if alsoRow ~= nil then
        block:Add(alsoRow, { measure = true })
        alsoRow.words = UI.Label(alsoRow, { font = "small", color = "text.mid",
            wrap = true, maxLines = 2,
            point = { { "TOPLEFT", alsoRow, "TOPLEFT", 0, 0 },
                { "TOPRIGHT", alsoRow, "TOPRIGHT", 0, 0 } } })
        own.hoverAlsoOn(alsoRow)
    end

    -- The identity line: the lane's own progress, the player's own stock and the
    -- displayed remaining. Folded onto two lines where one cannot hold all three.
    local identity = lineRow(block, LAYOUT.LINE_HEIGHT)
    detail.identity = identity
    block:Add(identity, { measure = true })
    identity.quantity = UI.Label(identity, { font = "body", color = "text.hi" })
    identity.stock = UI.Label(identity, { font = "small", color = "text.mid" })
    identity.remaining = UI.Label(identity, { font = "small", color = "text.mid",
        justify = "RIGHT" })
    detail.quantity, detail.stock, detail.remaining =
        identity.quantity, identity.stock, identity.remaining

    -- A local line's editor, between what the line is and what the search found.
    local editorRegions = own.buildEditor(detail, block)
    own.buildDealBlock(view, detail, block)

    -- The cap line: its label, the money and the legend entry's name and age, folded
    -- the same way.
    local capRow = lineRow(block, LAYOUT.LINE_HEIGHT)
    detail.capRow = capRow
    detail._capSpec = { measure = true }
    block:Add(capRow, detail._capSpec)
    capRow.capLabel = UI.Label(capRow, { font = "small", color = "text.mid" })
    -- The pane's figures in its one money style: the short table form the band draws.
    capRow.cap = UI.MoneyText(capRow, { mode = "table", justify = "LEFT", pad = false })
    -- The legend entry's source in the player's words and its age in the shared form,
    -- through the one renderer of a figure's attribution; no raw token reaches the screen.
    -- Said as the task list's, in Auctioning's words, so it never reads as the figure this
    -- install holds for the item.
    capRow.capSource = UI.SourceAgeChip(capRow, {
        lead = function() return label("AUC_PLAN_TERMS", "set by your task list") end,
    })
    -- The plan's ceiling on the whole purchase, on its own line under the cap each,
    -- where the block sets one: the most a stack may cost in all, which the lane
    -- refuses past however cheap each unit is.
    capRow.ceilingLabel = UI.Label(capRow, { font = "small", color = "text.mid" })
    capRow.ceiling = UI.MoneyText(capRow, { mode = "table", justify = "LEFT", pad = false })
    detail.capLabel, detail.cap, detail.capSource =
        capRow.capLabel, capRow.cap, capRow.capSource
    detail.ceilingLabel, detail.ceiling = capRow.ceilingLabel, capRow.ceiling

    buildBand(detail, offers)

    -- What happened to this task, or why it cannot be bought here.
    detail.outcome = UI.TextBlock(offers, { maxLines = 2, font = "body",
        color = "text.hi" })
    detail._outcomeSpec = { measure = true }
    offers:Add(detail.outcome, detail._outcomeSpec)
    -- The well's lone sentence before a search (not searched yet, or why the line
    -- cannot be bought) as the kit's state, centred in the well; the dock has no well.
    if detail.well ~= nil then
        -- Inset by a hair: a short pane's well holds the line it held before, no taller.
        detail.prompt = UI.StateView(detail.well, { placement = "center",
            inset = themeSpace("xs", 2),
            point = { { "TOPLEFT", detail.well, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", detail.well, "BOTTOMRIGHT", 0, 0 } } })
        call(detail.prompt, "Hide")
        -- It says one sentence: no empty next-step row is laid past a one-line well.
        call(detail.prompt and detail.prompt.nextStep, "Hide")
        -- The well holds at least the sentence the state says, as the line it was held:
        -- under its rows where the stock presses stand in it (own.standPrompt).
        local natural = detail.well.ContentHeight
        function detail.well.ContentHeight(well)
            local height = natural(well)
            local prompt = detail.prompt
            if prompt ~= nil and shownFlag(prompt) and prompt.because ~= nil then
                local need = UI.TextHeight(prompt.because, 0) + 2 * themeSpace("xs", 2)
                if shownFlag(detail.stockRow) then
                    need = need + (well._shopNatural or 0)
                end
                -- Part of what the well holds: the pane's fill (own.fillWell) stands on
                -- top of it, or the bar stops short of the pane's foot by the difference.
                if need > (well._shopNatural or 0) then well._shopNatural = need end
                if need > height then height = need end
            end
            return height
        end
    end

    -- The two stock presses (section 9.8). Plain buttons, deliberately: neither is an
    -- economically consequential action — one lowers the remaining shown, which only
    -- ever lowers what Buy next buys, and the other records a skip — so a confirmation
    -- shape would read as a third purchase affordance.
    local stockRow = lineRow(offers, view.press)
    detail.stockRow = stockRow
    offers:Add(stockRow, { measure = true })
    stockRow.reduce = UI.Button(stockRow, {
        kind = "ghost", width = 200, height = view.press,
        key = "SHOP_REDUCE_REMAINING", fallback = "Subtract what I already have",
        onClick = function() BBB:ShoppingReduceRemaining() end,
    })
    fitPress(stockRow.reduce, 120, 260)
    stockRow.alreadyStocked = UI.Button(stockRow, {
        kind = "ghost", width = 160, height = view.press,
        key = "SHOP_ALREADY_STOCKED", fallback = "I have enough",
        onClick = function() BBB:ShoppingAlreadyStocked() end,
    })
    -- Its plate hugs its word, the padding in from each side, as the kit's fitted presses do.
    fitPress(stockRow.alreadyStocked, tonumber(UI.BUTTON_FIT_FLOOR) or 64, 220)
    detail.reduce, detail.alreadyStocked = stockRow.reduce, stockRow.alreadyStocked

    -- State (d)'s one press, a plain button and NOT a ConfirmButton: nothing economic
    -- happens, and a confirmation shape would read as a purchase affordance in the one
    -- state that has none. On its own row: the bar caps a secondary at 200, and this
    -- sentence must be readable. Stacked UNDER the bar (below), after the Not confirmed
    -- sentence it answers.
    local tryRow = lineRow(detail, view.press)
    detail.tryRow = tryRow
    tryRow.tryAgain = UI.Button(tryRow, {
        kind = "secondary", width = 260, height = view.press,
        -- AHBuy.lua's own key, resolved a second time rather than re-minted.
        key = "AH_BUY_TRY_AGAIN", fallback = "I checked my mail, start over",
        onClick = function() BBB:ShoppingAcknowledge() end,
    })
    fitPress(tryRow.tryAgain, 160, 356)
    call(tryRow.tryAgain, "SetPoint", "TOPLEFT", tryRow, "TOPLEFT", 0, 0)
    detail.tryAgain = tryRow.tryAgain

    -- The standing commodity quote, in words, with its money in the sentence.
    detail.quoteLine = UI.TextBlock(offers, { maxLines = 2, font = "small",
        color = "text.mid" })
    offers:Add(detail.quoteLine, { measure = true })
    -- On Retail and WoW Forever the auction house's pane keeps that line's room while a line
    -- is picked (own.holdQuoteRoom), so the quote coming moves nothing over it.
    if own.updatedClient() then
        detail.quoteRoom = UI.Frame(offers, {})
        detail._quoteRoomSpec = { height = 0 }
        offers:Add(detail.quoteRoom, detail._quoteRoomSpec)
        call(detail.quoteRoom, "Hide")
        detail.quoteProbe = UI.TextBlock(offers, { maxLines = 2, font = "small",
            color = "text.mid" })
        call(detail.quoteProbe, "Hide")
    end

    -- The stack's fill, kept down: the room the item's rows leave stands between them
    -- and the bar as the gap before the bar (own.barGap), which is exact in the frame of
    -- the layout where a fill is measured against the stack's last height.
    detail.spacer = UI.Frame(detail, {})
    detail:Add(detail.spacer, { fill = true, min = 0 })

    -- The action bar, the pane's last child. No Skip on its difference panel (the bar's
    -- own Skip is the one). ITS CONTEXT YIELDS: the band above draws the listing's count,
    -- each and total, so the press keeps its whole word and the item its whole name. THE
    -- PANE TAKES THE BAR'S HEIGHT (OnHeight): the bar keeps the pane's foot and hugs what
    -- it shows, and a row it takes or gives after the paint (combat, a stale reading)
    -- re-lays the pane and refits the dock, never from inside this file's own paint.
    detail.bar = UI.ActionBar(detail, { family = "buy", contextYields = true, splitName = true,
        -- Watch's states swap Enable Buy next and Buy next: one place for both.
        tryAtPrimary = view.kind == "watch",
        -- The combat line names the press that comes back, as Auctioning's does; not over
        -- a guided row, where no Buy next comes back, so the kit's own line stands.
        combatSentence = function()
            local bar = detail.bar
            local primary = type(bar) == "table" and bar:Primary() or nil
            if call(primary, "Mechanism") == "player-executes" then return UI.CombatText() end
            return CAPTION.COMBAT()
        end,
    })
    call(detail.bar, "OnHeight", function()
        if own.inPaint or own.layoutView == nil then return end
        pcall(own.layoutView, view)
        own.refitDock()
    end)
    -- Read again on every reflow: the gap before the bar is the layout's to say.
    detail._barSpec = { measure = true }
    detail:Add(detail.bar, detail._barSpec)
    detail:Add(tryRow, { measure = true })
    local bar = detail.bar
    local secondarySlot = bar and bar.slots and bar.slots.secondary or detail
    local tertiarySlot = bar and bar.slots and bar.slots.tertiary or detail
    local secondaryMax = UI.ACTION_BAR_SECONDARY_MAX or 200

    detail.search = UI.Button(secondarySlot, {
        kind = "secondary", width = 150,
        key = "SHOP_SEARCH", fallback = "Search this item",
        onClick = function() own.searchHere() end,
    })
    fitPress(detail.search, 110, secondaryMax)

    -- "Load page N": a plain button (a page load is a search, not a purchase), its word
    -- carrying the page number.
    detail.loadPage = UI.Button(secondarySlot, {
        kind = "secondary", width = 110,
        onClick = function() BBB:ShoppingLoadPage() end,
    })
    if detail.loadPage ~= nil then
        detail.loadPage.word = UI.Label(detail.loadPage, { font = "body",
            color = "text.hi", justify = "CENTER" })
        call(detail.loadPage.word, "SetPoint", "CENTER", detail.loadPage, "CENTER", 0, 0)
        -- Sized once for the widest page the band can name, then CLEARED: a number
        -- left on a hidden press is still on the tree (rule 2).
        setResolver(detail.loadPage.word, function() return TEXT.loadPage(98) end)
        fitPress(detail.loadPage, 100, secondaryMax, detail.loadPage.word)
        clearLabel(detail.loadPage.word)
    end

    -- The acknowledgement press. A plain button for the reason the unconfirmed
    -- state's is one: saying yes to a fact is not the purchase. Its caption is set
    -- per question at paint time, so one press covers both.
    detail.ack = UI.Button(secondarySlot, {
        kind = "secondary", width = 200,
        key = "SHOP_ACK_OVER_DELIVERY", fallback = "Buy the whole stack anyway",
        onClick = function() BBB:ShoppingAcknowledgeListing() end,
    })
    fitPressToWords(detail.ack, 120, secondaryMax, {
        { "SHOP_ACK_OVER_DELIVERY", "Buy the whole stack anyway" },
        { "SHOP_ACK_CAP_STALE", "Use this older max price anyway" },
        { "SHOP_ACK_CAP_OVER_HELD", "Use this high max price anyway" },
        { "SHOP_ACK_CAP_UNHELD", "Use this max price anyway" },
        { "SHOP_ACK_OFFER_OVER_HELD", "Buy at this price anyway" },
    })

    -- Skip, the one tertiary, in the shared caption vocabulary.
    detail.skip = UI.Button(tertiarySlot, {
        kind = "ghost", width = 70, caption = "SKIP",
        onClick = function() BBB:ShoppingSkip() end,
    })
    fitPress(detail.skip, 60, UI.ACTION_BAR_TERTIARY_MAX or 200)

    -- Search this item once a row is armed, on the tertiary row beside Skip; its own
    -- press, since a press lives in the slot it was built into.
    detail.searchAgain = UI.Button(tertiarySlot, {
        kind = "secondary", width = 150,
        key = "SHOP_SEARCH", fallback = "Search this item",
        onClick = function() own.searchHere() end,
    })
    fitPress(detail.searchAgain, 110, UI.ACTION_BAR_TERTIARY_MAX or 200)

    -- The way out of a risen quote held at Complete purchase: the purchase the client
    -- holds is handed back and the press returns to the reading (nothing is bought).
    detail.dontBuy = UI.Button(tertiarySlot, {
        kind = "ghost", width = 90,
        key = "SHOP_DONT_BUY", fallback = "Don't buy",
        onClick = function() BBB:ShoppingDeclineQuote() end,
    })
    fitPress(detail.dontBuy, 70, UI.ACTION_BAR_TERTIARY_MAX or 200)

    -- Watch's listing let go (the Watch tab), in Search this item's place: the listing is
    -- not shown again this visit and Watch goes on. Buys nothing.
    if view.kind == "watch" and own.watchOffered() then
        detail.watchDismiss = UI.Button(tertiarySlot, {
            kind = "ghost", width = 110,
            key = "SHOP_WATCH_DISMISS", fallback = "Not this one",
            onClick = function() own.watchDismissPress(detail) end,
        })
        fitPress(detail.watchDismiss, 80, UI.ACTION_BAR_TERTIARY_MAX or 200)
    end

    for _, press in ipairs({ detail.search, detail.loadPage, detail.ack, detail.skip,
        detail.searchAgain, detail.dontBuy, detail.watchDismiss or false }) do
        call(press, "Hide")
    end

    -- Every region a paint clears and hides before it shows what its state renders,
    -- listed once rather than built per paint.
    detail._shopRegions = { detail.state, detail.item, detail.listName, alsoRow, identity,
        capRow, detail.bandFrame, detail.outcome, detail.prompt or false, stockRow, tryRow,
        detail.quoteLine,
        detail.search, detail.loadPage, detail.ack, detail.skip, stockRow.reduce,
        stockRow.alreadyStocked, tryRow.tryAgain, detail.searchAgain, detail.dontBuy,
        detail.watchDismiss or false, detail.watchSwitches or false }
    for _, region in ipairs(editorRegions) do
        detail._shopRegions[#detail._shopRegions + 1] = region
    end

    mountBuyConfirm(view)
    return detail
end

-- The left pane's run strip (the press, the bar and section 9.6a's two figures), UNDER
-- the list so its first row stays first. The compact mount moves the press into the
-- header's press row (a twin), so the strip shows only while a run has something to say.
function own.runPress()
    local state = BBB:ShoppingRunState()
    if state.running then
        BBB:ShoppingRunStop()
        return
    end
    -- A run that could not start says why on the strip: the press stays offered (the
    -- next visit, the next second, is when it can), and a press that did nothing with
    -- nothing on screen reads as broken.
    local started, why, retryAfter = BBB:ShoppingRunStart()
    if not started then
        own.runRefusal = { reason = why, retryAfter = tonumber(retryAfter) }
        BBB:ShoppingRefresh()
    end
end

local function buildRunStrip(view, root)
    local strip = lineRow(root, LAYOUT.STRIP_WIDE_HEIGHT)
    if strip == nil then return nil end
    view.runStrip = strip
    view.container.runStrip = strip

    -- On the Watch tab the press is Watch's own Start or Stop and nothing else, one width
    -- for both words so it never moves.
    local watching = view.kind == "watch"
    local presses = {}
    for index, parent in ipairs({ strip, view.header }) do
        local press
        if parent ~= nil and watching then
            press = UI.Button(parent, {
                kind = "secondary", width = 60, height = view.press,
                key = "SHOP_WATCH_START", fallback = "Start watching",
                onClick = function()
                    if own.watchRunning() then own.watchTogglePress() else own.watchStartPress(view) end
                end,
            })
            fitPressToWords(press, 60, 180, { { "SHOP_WATCH_STOP", "Stop watching" },
                { "SHOP_WATCH_START", "Start watching" } })
        elseif parent ~= nil then
            press = UI.Button(parent, {
                kind = "secondary", width = 120, height = view.press,
                key = "SHOP_RUN_START", fallback = "Run the list",
                onClick = function() own.runPress() end,
            })
            fitPressToWords(press, 90, 180, {
                { "SHOP_RUN_STOP", "Stop" },
                { "SHOP_RUN_START", "Run the list" },
            })
        end
        call(press, "Hide")
        presses[index] = press
    end
    strip.toggle = presses[1]
    if view.header ~= nil then view.header.run = presses[2] end
    strip.bar = UI.ProgressBar(strip, { width = 40, height = LAYOUT.STRIP_BAR_HEIGHT })
    strip.progress = UI.TextBlock(strip, { maxLines = 2, font = "small",
        color = "text.mid" })
    strip.pace = UI.Label(strip, { font = "small", color = "text.low", justify = "RIGHT" })
    return strip
end
-- The section title row, the window mount's only (the dock's tab names the surface): the
-- kit's section header, the section's name at the TITLE step and how much of the list has
-- been searched as its meta.
local function buildTitleRow(view, root)
    local row = UI.SectionHeader(root, {})
    if row == nil then return nil end
    view.titleRow = row
    view.container.titleRow = row
    setResolver(row.title, TEXT.title)
    return row
end

local function isDockHost(host)
    return type(host) == "table" and type(host.Refit) == "function"
end

-- Every size change of the pane reaches the layout, one repaint per frame.
--
-- LAID OUT IN THE HANDLER, not queued: a size change moves geometry and nothing the
-- paint decided, so it costs a layout pass and no timer. A mount off screen only
-- remembers the size and is laid out when it is next painted.
local layoutView

local function onRootSize(self, width, height)
    self._shopW, self._shopH = tonumber(width), tonumber(height)
    local view = self._shopView
    if view == nil then return end
    -- A size handed over while the mount is still being built is only RECORDED: the
    -- panes do not exist yet, and the build's own refresh lays it out at this size.
    if not view.built then
        view.dirty = true
        return
    end
    if viewIsVisible(view) then
        pcall(layoutView, view)
    else
        view.dirty = true
    end
end

-- A mount that went dirty off screen is painted IN its OnShow (rule 8). The handler also
-- listens on the frames the HOST shows (the container's parent, and the dock's content),
-- since a show may be dispatched only on the frame whose own flag changed; whichever
-- fires first paints, and the others find the mount clean.
local function onMountShown(view)
    if view.dirty and viewIsVisible(view) then
        -- The Watch tab back on screen: a listing left standing runs its dwell again.
        if view.kind == "watch" then own.watchShownAgain() end
        BBB:ShoppingRefresh()
    end
end

local function watchShows(view, container, host)
    local frames = { container }
    local parent = call(container, "GetParent")
    if type(parent) == "table" then frames[#frames + 1] = parent end
    if view.dock then
        local content = call(host, "Content")
        if type(content) == "table" then frames[#frames + 1] = content end
    end
    for _, frame in ipairs(frames) do
        if type(frame.HookScript) == "function" then
            pcall(frame.HookScript, frame, "OnShow", function() onMountShown(view) end)
            -- The Watch tab lets go of its press the moment it leaves the screen, and a
            -- Shopping mount of its standing purchase.
            if view.kind == "watch" then
                pcall(frame.HookScript, frame, "OnHide", function()
                    own.watchMountHidden(view)
                end)
            else
                pcall(frame.HookScript, frame, "OnHide", function()
                    own.shopMountHidden(view)
                end)
            end
        end
    end
end

-- The list's own empty view: the shell's shared title for an empty section, with this
-- surface's own sentence and next step. Read at build, when Window.lua has published
-- the model; every row is a resolver, so the words are still resolved at paint time —
-- which is what lets one model say "no list yet" and, a press later, "this list is
-- empty".
local function emptyListModel(view)
    local model = {}
    local shared = type(UI.StateModel) == "function"
        and select(2, pcall(UI.StateModel, "empty", SECTION_ID)) or nil
    if type(shared) == "table" then
        for key, value in pairs(shared) do model[key] = value end
    end
    -- By its own key: for a section the dock holds the shared title is the hand-off's.
    model.titleResolver = function()
        return label("UI_SECTION_EMPTY_TITLE_SHOPPING", "Nothing to buy")
    end
    -- What to do IN GAME, for an empty list (no list of the player's own, or one with
    -- nothing on it); never the shell's shared next step that points at the site.
    -- The title says the list is empty; the line under it is the one way to fill it.
    model.becauseResolver = function() return "" end
    -- With no list, the box above says how to start one in its own placeholder.
    model.nextResolver = function()
        if #own.lists() == 0 then return "" end
        return TEXT.emptyListNext()
    end
    -- With no list at all, the next step is also a press: the header's New list.
    view.newListAction = {
        captionResolver = CAPTION.NEW_LIST,
        onClick = function() own.newListPress(view) end,
    }
    return model
end

-- The New list press, from the header or from the empty view.
function own.newListPress(view)
    own.editing = { mode = "new" }
    own.confirmDelete = nil
    own.say(nil)
    BBB:ShoppingRefresh()
    call(view.header and view.header.nameBox, "SetFocus")
end

-- The list's empty view as this paint shows it: centred in the section, and offering
-- New list while the player has no list of their own (the header hides its own then,
-- own.emptyOffersNewList). Set before the list repaints, which is when it reads the
-- model.
function own.prepareEmpty(view)
    local model = view.emptyModel
    if model == nil then return end
    model.action = own.emptyOffersNewList() and view.newListAction or nil
end

-- The Watch tab's empty list: one line, where to add an item (the finder's box says the
-- ways on its hover).
function own.watchEmptyModel()
    return {
        becauseResolver = function()
            return label("SHOP_WATCH_EMPTY", "Add an item with the box above.")
        end,
    }
end

-- A pick in the finder: the item goes on Watch's list (or is the one already there), and
-- the watch list, back in the rectangle the result row stood in, takes no click for the
-- settle that follows (the second click of a double click).
function own.watchPick(itemId, link, suffix)
    local key, code = BBB:ShoppingWatchAdd(itemId, link, suffix)
    if key ~= nil then own.watchPickedAt = own.watchNow() end
    return key ~= nil, code
end

-- The finder's own line while its results show.
own.WATCH_FIND_WORDS = {
    loading = function()
        return label("SHOP_WATCH_FIND_MORE_LOADING", "Reading more names…")
    end,
    capped = function()
        return label("SHOP_WATCH_FIND_MORE", "More matches: type more of the name.")
    end,
}

-- The Watch tab's header: the item finder; while Watch runs, in its place, that the list
-- is fixed, beside the tab's own Stop (the run strip's twin); and the line the last add or
-- refusal is said on.
function own.buildWatchHeader(view, root)
    local header = UI.Frame(root, {})
    if header == nil then return nil end
    view.header = header
    view.container.header = header
    if type(UI.WatchFinder) == "function" then
        local ok, finder = pcall(UI.WatchFinder, header, {
            height = view.press, listParent = root, hostPlaces = true,
            onPick = function(itemId, link, suffix)
                return own.watchPick(itemId, link, suffix)
            end,
            onChange = function() own.scheduleRefresh() end,
        })
        if ok and type(finder) == "table" and type(finder.box) == "table" then
            header.finder, view.finder = finder, finder
            -- Handles the container keeps, so a fence walk reaches the box and the results.
            view.container.finder, view.container.finderList = finder, finder.list
            -- A drag released over the watch list lands in the finder's box (own.hookDrops).
            header.drop = finder.box
            -- The message under the box stands until the player's next keystroke in it.
            call(finder.box, "HookScript", "OnTextChanged", function(_, userInput)
                if userInput == true and own.watchMessage ~= nil then
                    own.watchSay(nil)
                    own.scheduleRefresh()
                end
            end)
        end
    end
    header.fixedLine = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.mid" })
    header.message = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.mid" })
    -- Never shown: it measures the finder's own lines (own.finderLineRoom).
    header.messageRoom = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.mid" })
    call(header.fixedLine, "Hide")
    call(header.message, "Hide")
    call(header.messageRoom, "Hide")
    own.buildDealsHead(view, root, header)
    return header
end

-- Deals' part of the tab (WoW Forever, the pane inside the house alone): the mode choice
-- on the header's first row, the minimum profit in the finder's place, and the two
-- category ticks in the watch list's rectangle. Built where the engine loaded, drawn only
-- where it offers Deals.
function own.buildDealsHead(view, root, header)
    if type(BBB.WatchDealsOffered) ~= "function" or type(UI.ChipGroup) ~= "function" then
        return
    end
    local modes = UI.ChipGroup(header, { height = view.press, selected = "list",
        chips = {
            { id = "list", key = "SHOP_DEALS_MODE_LIST", fallback = "My list" },
            { id = "deals", key = "SHOP_DEALS_MODE_DEALS", fallback = "Deals" },
        },
        onSelect = function(id) own.dealsModePress(id) end })
    header.modes = modes
    if modes ~= nil then
        local chip = modes:Chip("deals")
        if chip ~= nil then
            chip._hintFn = function()
                return label("SHOP_DEALS_MODE_HINT", "Listings a vendor pays more for than they cost.")
            end
        end
        call(modes, "Hide")
    end
    header.profitLabel = UI.Label(header, { key = "SHOP_DEALS_PROFIT", fallback = "Minimum profit",
        font = "body", color = "text.mid" })
    -- The words' hover: what the minimum measures.
    header.profitHover = UI.Frame(header, {})
    if header.profitHover ~= nil and type(UI.AttachTooltip) == "function" then
        UI.AttachTooltip(header.profitHover, { bodyFn = own.dealsProfitHint })
    end
    header.profitBox = UI.MoneyInput(header, { width = 110, height = view.press, inlineEcho = true,
        onChange = function(copper, valid)
            if own.dealsSaid and own.watchFocused(header.profitBox) and valid
                and (not copper or (copper >= 1 and copper <= BBB.AHW_DEALS_MIN_PROFIT_MAX)) then
                own.dealsSaid, own.dealsSaidFor = nil, nil
                own.scheduleRefresh()
            end
        end,
        onEnter = function(copper, valid) own.dealsProfitEntered(copper, valid) end,
        onMode = function() own.scheduleRefresh() end })
    -- Never empty for long (Enter or leaving puts the stored figure back): no example amount.
    call(header.profitBox and header.profitBox.placeholder, "SetResolver", function() return "" end)
    call(header.profitBox, "HookScript", "OnEditFocusLost", function(box)
        own.dealsProfitEntered(box:GetCopper(), box:IsValid(), true)
    end)
    -- A refused amount's reason, under the box it stays in.
    header.profitSaid = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.mid" })
    for _, region in ipairs({ header.profitLabel, header.profitHover, header.profitBox,
        header.profitSaid }) do
        call(region, "Hide")
    end
    local ticks = UI.Frame(root, {})
    view.dealTicks = ticks
    view.container.dealTicks = ticks
    if ticks == nil or type(UI.CheckBox) ~= "function" then return end
    for _, id in ipairs({ "weapons", "armor" }) do
        ticks[id] = UI.CheckBox(ticks, { row = true, checked = true, height = view.press,
            onToggle = function(on) own.dealsTickPress(id, on) end })
    end
    call(ticks, "Hide")
end

-- The room the finder's own line takes at `width`: the taller of its two sentences. While
-- the finder draws rows it is held whether the line says something or not, so the rows
-- under it never move as names finish loading.
function own.finderLineRoom(header, width)
    local probe = header.messageRoom
    if probe == nil then return 0 end
    probe:SetTextWidth(width)
    local room = 0
    for _, words in pairs(own.WATCH_FIND_WORDS) do
        probe:SetResolver(words)
        room = math.max(room, probe:ContentHeight() or 0)
    end
    probe:Clear()
    return room
end

-- `kind` is "shopping" (the window's section and the dock's Shopping tab) or "watch" (the
-- dock's Watch tab on WoW Forever): one build, one state and one buy pane for both.
local function buildView(container, host, kind)
    local view = { container = container, host = host, dock = isDockHost(host),
        kind = kind or "shopping" }
    local watching = view.kind == "watch"
    view.press = own.pressHeight(view)
    -- The pane's own root, filling the container: the frame whose size the layout
    -- reads. The size script is installed BEFORE the anchors, so the client's first
    -- layout reaches it, and the root is the view's before either: a container already
    -- sized hands the root its size inside the anchoring itself, and the handler
    -- records it until the view is whole (onRootSize, `view.built`).
    local root = UI.Frame(container, {})
    if root == nil then return nil end
    view.root = root
    container.root = root
    root._shopView = view
    call(root, "SetScript", "OnSizeChanged", onRootSize)
    -- The names' width is measured again each time the view comes into sight: on Retail and
    -- WoW Forever as it does, not at whatever paint comes next. Shown again inside the visit it
    -- was shown in, the separate window keeps what its header gave way (own.resetRooms).
    call(root, "HookScript", "OnShow", function()
        view._namesWidth = nil
        if type(view.runStrip) == "table" then view.runStrip._paceRoom = nil end
        local visit = own.visitNow()
        own.resetRooms(view, view._shownIn == visit)
        view._shownIn = visit
        if view.built and own.updatedClient() and viewIsVisible(view) then
            pcall(layoutView, view)
        end
    end)
    -- A root built on screen hears no OnShow for that first showing.
    view._shownIn = own.visitNow()
    call(root, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, 0)
    call(root, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)

    if watching then
        own.buildWatchHeader(view, root)
        view.provider = own.ensureWatchProvider()
    else
        if not view.dock then buildTitleRow(view, root) end
        own.buildHeader(view, root)
        view.provider = shopping.provider
    end

    -- The left column: the task list, and the run strip at its foot. Laid out by hand
    -- rather than stacked: the list is sized through its own `SetListSize`, which is
    -- the one resize that arms nothing, and a stack given an explicit size queues a
    -- reflow timer on every paint a section walk makes.
    view.emptyModel = watching and own.watchEmptyModel() or emptyListModel(view)
    local list = UI.List(root, {
        width = watching and (tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.SHOPPING_COMPACT_WIDTH)
            or BBB:ShoppingListWidth(),
        emptyState = view.emptyModel,
        -- A list with nothing to show is the pane: its state stands centred in the well.
        stateFill = true,
        -- The OPENING pool: the list sizes its rows from its frame from the first
        -- layout on, but a list built at zero would bind no row until then.
        height = UI.SHOPPING_LIST_HEIGHT - LAYOUT.STRIP_WIDE_HEIGHT,
        -- The list announces a selection by handing back ITSELF, so the ids are read
        -- off it rather than expected as an argument. A selection this file MIRRORED
        -- into the list is not the player's, and is not echoed back.
        onSelectionChanged = function(announced)
            if view.mirroring then return end
            -- Just after a finder pick put this list back under the pointer, a click
            -- selects nothing: the list shows the selection the pick made.
            if watching and own.watchSettling(own.watchPickedAt) then
                pcall(mirrorSelection, view)
                return
            end
            local uid
            if type(announced) == "table" and type(announced.Selection) == "function" then
                local ok, ids = pcall(announced.Selection, announced)
                if ok and type(ids) == "table" then uid = ids[1] end
            end
            -- On Retail and WoW Forever a click on the selected line keeps it: the list
            -- shows the selection again and nothing else moves.
            local held = not watching and uid == nil and own.updatedClient()
                and own.viewTask(view) or nil
            if held ~= nil and view.provider.indexOf[held.taskUid] ~= nil then
                -- One a merchant sells for less, brought up by itself, is now the player's pick.
                if own.atMerchant(held) then
                    own.asked = held.taskUid
                    own.scheduleRefresh()
                end
                pcall(mirrorSelection, view)
                return
            end
            -- The click put the row under the pointer; nothing needs scrolling to it.
            view.scrolledTo = uid
            if watching then
                BBB:ShoppingSelect(uid)
            else
                own.playerPicked = uid
                own.pick(uid)
            end
        end,
    })
    view.list = list
    container.list = list
    buildRunStrip(view, root)
    buildDetail(view, root)

    watchShows(view, container, host)
    views[#views + 1] = view
    -- Whole: a size change lays the mount out from here on.
    view.built = true
    return view
end

-- ── The layout (spec 2026-09-22 section 3.3) ────────────────────────────────

-- The pane's size: what the client last said (OnSizeChanged), else what it answers now,
-- else the size the mount DECLARES (the dock's contract, or the window's default well),
-- so an unlaid pane is laid out at its declared size and re-laid at the first change.
local function declaredSize(view)
    if view.dock then
        if view.forcedMode == "compact" then
            return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.SHOPPING_COMPACT_WIDTH,
                view.compactDeclared or view.compactNeed or UI.SHOPPING_COMPACT_MIN_HEIGHT
        end
        return BBB:ShoppingListWidth() + themeSpace("md", 8) + UI.SHOPPING_DETAIL_MIN_WIDTH,
            UI.SHOPPING_LIST_HEIGHT
    end
    local pad = tonumber(UI.WINDOW_CONTENT_PADDING) or 12
    return (tonumber(UI.WINDOW_DEFAULT_WIDTH) or 880)
            - (tonumber(UI.WINDOW_SIDEBAR_WIDTH) or 168) - 2 * pad,
        (tonumber(UI.WINDOW_DEFAULT_HEIGHT) or 720) - (tonumber(UI.WINDOW_TITLE_BAR_HEIGHT) or 28)
            - (tonumber(UI.WINDOW_STATUS_BAR_HEIGHT) or 22) - 2 * pad
end

local function sizeOf(view)
    local frame = view.root
    local width, height = frame._shopW, frame._shopH
    if width == nil then width = frameWidth(frame, nil) end
    if height == nil and type(frame.GetHeight) == "function" then
        local ok, h = pcall(frame.GetHeight, frame)
        if ok and type(h) == "number" and h > 0 then height = h end
    end
    if width == nil or height == nil then
        local declaredWidth, declaredHeight = declaredSize(view)
        width, height = width or declaredWidth, height or declaredHeight
    end
    return width, height
end

-- Pin a block at one corner with an explicit size, LATCHED: a layout pass that lands
-- every block where it already is re-anchors nothing.
local function place(frame, relativeTo, x, y, width, height)
    if type(frame) ~= "table" then return end
    if frame._shopX ~= x or frame._shopY ~= y or frame._shopRel ~= relativeTo then
        frame._shopX, frame._shopY, frame._shopRel = x, y, relativeTo
        call(frame, "ClearAllPoints")
        call(frame, "SetPoint", "TOPLEFT", relativeTo, "TOPLEFT", x, y)
    end
    if frame._shopBoxWidth ~= width then
        frame._shopBoxWidth = width
        call(frame, "SetWidth", width)
    end
    if frame._shopBoxHeight ~= height then
        frame._shopBoxHeight = height
        call(frame, "SetHeight", height)
    end
end

-- The detail stack, pinned on TWO corners to the pane with the insets the layout
-- chose, LATCHED. Its size follows the pane rather than being set, so the stack
-- re-flows itself when the pane really changes size and a repaint that lands every
-- block where it already is re-anchors and resizes nothing.
local function pinBox(frame, relativeTo, left, top, right, bottom)
    if type(frame) ~= "table" then return end
    if frame._shopInsetL == left and frame._shopInsetT == top
        and frame._shopInsetR == right and frame._shopInsetB == bottom
        and frame._shopRel == relativeTo then
        return
    end
    frame._shopInsetL, frame._shopInsetT = left, top
    frame._shopInsetR, frame._shopInsetB, frame._shopRel = right, bottom, relativeTo
    call(frame, "ClearAllPoints")
    call(frame, "SetPoint", "TOPLEFT", relativeTo, "TOPLEFT", left, -top)
    call(frame, "SetPoint", "BOTTOMRIGHT", relativeTo, "BOTTOMRIGHT", -right, bottom)
end

-- The task list at one corner, sized through the list's own `SetListSize` (frame, body
-- and row pool in one step, nothing queued). LATCHED. ONE AXIS AT A TIME when both move:
-- the list's own one-frame debounce keeps the last size it heard, so height first at the
-- current width, then the width.
local function placeList(list, relativeTo, x, y, width, height)
    if type(list) ~= "table" then return end
    if list._shopX ~= x or list._shopY ~= y or list._shopRel ~= relativeTo then
        list._shopX, list._shopY, list._shopRel = x, y, relativeTo
        call(list, "ClearAllPoints")
        call(list, "SetPoint", "TOPLEFT", relativeTo, "TOPLEFT", x, y)
    end
    if list._shopBoxWidth == width and list._shopBoxHeight == height then return end
    local currentWidth = frameWidth(list, width)
    if currentWidth ~= width and list._shopBoxHeight ~= height then
        call(list, "SetListSize", currentWidth, height)
    end
    list._shopBoxWidth, list._shopBoxHeight = width, height
    call(list, "SetListSize", width, height)
end

-- Re-anchor a region at one point, LATCHED on the arguments.
local function pin(region, point, relativeTo, relativePoint, x, y)
    if type(region) ~= "table" then return end
    if region._shopPinPoint == point and region._shopPinTo == relativeTo
        and region._shopPinRel == relativePoint and region._shopPinX == x
        and region._shopPinY == y then
        return
    end
    region._shopPinPoint, region._shopPinTo, region._shopPinRel = point, relativeTo,
        relativePoint
    region._shopPinX, region._shopPinY = x, y
    call(region, "ClearAllPoints")
    call(region, "SetPoint", point, relativeTo, relativePoint, x, y)
end

-- ── The header's and the editor's layout ────────────────────────────────────

-- Place `items` left to right inside `row`, wrapping where the next does not fit, so no
-- word is cut and nothing overlaps. Each item is `{ width, place = function(x, y) }`.
-- Answers the height used (0 for none).
function own.flow(row, items, width, lineHeight)
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local x, y, lines = 0, 0, 0
    for _, item in ipairs(items) do
        if lines == 0 then lines = 1 end
        if x > 0 and x + item.width > width then
            x, y, lines = 0, y + lineHeight + small, lines + 1
        end
        item.place(x, y)
        x = x + item.width + gap
    end
    if lines == 0 then return 0 end
    return lines * lineHeight + (lines - 1) * small
end

-- One region as a flow item, `dy` down from its line's top.
function own.item(row, region, width, dy)
    return {
        width = width,
        place = function(x, y) pin(region, "TOPLEFT", row, "TOPLEFT", x, -(y + (dy or 0))) end,
    }
end

-- A label and its value as one item, so the two never land on different lines.
function own.pair(row, labelRegion, valueRegion, valueWidth, labelDy, valueDy)
    local gap = themeSpace("sm", 4)
    local labelWidth = textWidth(labelRegion)
    return {
        width = labelWidth + gap + valueWidth,
        place = function(x, y)
            pin(labelRegion, "TOPLEFT", row, "TOPLEFT", x, -(y + (labelDy or 0)))
            pin(valueRegion, "TOPLEFT", row, "TOPLEFT", x + labelWidth + gap,
                -(y + (valueDy or 0)))
        end,
    }
end

-- WHERE EACH MARKET FIGURE'S SOURCE AND AGE STAND: beside the figure where every shown
-- sentence fits the room left, with a tenth to spare (a Forever age counts seconds);
-- else each under its own figure at the value column, folding before it is cut; both
-- figures take one shape. A pane too short for those lines once it gave up the prose and
-- the Use presses keeps the ages beside (detail._agesBeside, own.squeezeEditor's fourth
-- rung; the auction house's pane takes it first, own.PANE_RUNGS), cut but whole on the grid's
-- hover (own.hoverAge).
function own.layoutAges(detail, width)
    local editRow = detail.editRow
    if editRow == nil then return false end
    local sm, md = themeSpace("sm", 4), themeSpace("md", 8)
    local valueX = (type(editRow.LabelWidth) == "function" and editRow:LabelWidth() or 0) + md
    local room = width - valueX - moneyWidth() - sm
    local live, under = {}, false
    for index, spec in ipairs(own.FIGURES) do
        local grid = detail[spec.grid]
        local row = grid ~= nil and type(grid.Row) == "function" and grid:Row(spec.id) or nil
        local shown = row ~= nil and row.shown == true and grid.ageChip ~= nil
            and shownFlag(grid)
        live[index] = shown and row or nil
        if shown then
            local need = textWidth(grid.ageChip)
            if need + math.ceil(need / 10) > room then under = true end
        end
    end
    if detail._agesBeside then under = false end
    local line = LAYOUT.STRIP_LINE_HEIGHT
    for index, spec in ipairs(own.FIGURES) do
        local grid, ageRow = detail[spec.grid], detail[spec.ageRow]
        local chip = grid ~= nil and grid.ageChip or nil
        local row = live[index]
        -- Shown with its figure and down with it: the chip is the pane's child.
        setShown(chip, row ~= nil)
        if row ~= nil and under and ageRow ~= nil then
            -- The figure starts at the value column with its age under it, as every
            -- other value on the pane does.
            call(row.value, "SetJustifyH", "LEFT")
            call(chip, "SetWordWrap", true)
            call(chip, "SetMaxLines", 2)
            call(chip, "ClearAllPoints")
            call(chip, "SetPoint", "TOPLEFT", ageRow, "TOPLEFT", valueX, 0)
            call(chip, "SetWidth", math.max(1, width - valueX))
            -- One line's room, or two where the sentence folds; then the gap a row of
            -- the grid keeps before the next label.
            ageRow._shopHeight = math.max(line, own.linesHeight(chip, 2)) + themeSpace("xs", 2)
            setShown(ageRow, true)
            own.setHover(grid, false)
        else
            -- A figure that is not shown keeps its chip where it was, hidden: it is
            -- cleared, not placed, when its line leaves the pane.
            if chip ~= nil and row ~= nil and row.value ~= nil then
                call(row.value, "SetJustifyH", "RIGHT")
                call(chip, "SetWordWrap", false)
                call(chip, "ClearAllPoints")
                call(chip, "SetPoint", "LEFT", row.value, "RIGHT", sm, 0)
                call(chip, "SetPoint", "RIGHT", grid, "RIGHT", 0, 0)
            end
            if ageRow ~= nil then
                ageRow._shopHeight = 0
                setShown(ageRow, false)
            end
            -- Beside the figure and wider than the room there: the hover says it whole.
            own.setHover(grid, row ~= nil and chip ~= nil and textWidth(chip) > room)
        end
    end
    return under
end

-- WHETHER A PANE `height` TALL IS SHORT: it could not stand a searched line's rows (the
-- item, the count, the two edit lines, the line's presses, one listing) over the bar at
-- its most (UI.ActionBarMostHeight). Read off the mount alone, never off what the pane
-- shows, so every state of one mount answers alike.
function own.shortPane(detail, height, width)
    local editRow = detail.editRow
    if editRow == nil or type(UI.ActionBarMostHeight) ~= "function" then return false end
    local gap = themeSpace("sm", 4)
    local rows = LAYOUT.ITEM_HEIGHT + LAYOUT.LINE_HEIGHT + editRow:ContentHeight()
        + (detail._press or LAYOUT.PRESS_HEIGHT) + LAYOUT.BAND_TITLE_HEIGHT
        + LAYOUT.BAND_HEAD_HEIGHT + LAYOUT.BAND_ROW_HEIGHT + LAYOUT.BAND_FOOT
    return height < rows + 5 * gap + UI.ActionBarMostHeight(width, 2, 1, false)
end

-- The room at the right end of the edit line holding `field`'s control.
function own.roomBeside(detail, field, width)
    local editRow = detail.editRow
    local row = editRow:Row(field)
    local md = themeSpace("md", 8)
    return width - editRow:LabelWidth() - md - (row and tonumber(row.controlWidth) or 0) - md
end

-- `press` sized to its caption (`floor` to the fit's ceiling), and on an edit line no wider
-- than the room there, its caption cut and said whole on hover (UI.Button).
function own.fitLinePress(press, floor, room)
    local natural = fitPress(press, floor, 260)
    local cut = room ~= nil and natural ~= nil and natural > room
    if cut then call(press, "SetWidth", math.max(1, math.floor(room))) end
    -- A centred caption is bounded only by a width of its own (0: unbounded again).
    call(press and press.caption, "SetWidth",
        cut and math.max(1, math.floor(room) - 2 * LAYOUT.PRESS_PADDING) or 0)
end

-- The auction house's pane (`detail._inPane`) stands the line's two presses at their edit
-- lines too, wherever the pane's four presses would not share one row at `width` and each
-- stands whole beside its line: a function of the pane's width and its words, never of what
-- the line shows now.
function own.paneLinesBeside(detail, width)
    local presses = detail.pressRow
    local lines, row = presses and presses._onLines, presses and presses._onRow
    if detail._inPane ~= true or lines == nil or row == nil or detail.editRow == nil then
        return false
    end
    local gap = themeSpace("md", 8)
    local four = frameWidth(presses.useMarket, 120) + gap + frameWidth(presses.useBuyout, 120)
        + 2 * gap + frameWidth(row.resetBought, 120) + gap + frameWidth(row.remove, 120)
    if four <= width then return false end
    own.fitLinePress(lines.resetBought, 90, nil)
    own.fitLinePress(lines.remove, 100, nil)
    return frameWidth(lines.resetBought, 0) <= own.roomBeside(detail, own.FIELD.qty, width)
        and frameWidth(lines.remove, 0) <= own.roomBeside(detail, own.FIELD.cap, width)
end

-- WHERE THE LINE'S TWO PRESSES STAND. On a short pane (own.shortPane) each stands at the
-- right end of an edit line, Reset bought on the quantity's and Remove from list on the
-- max price's, cut to the room there in a language whose captions are longer: the row they
-- stood on is room the bar needs, and they stand there in every state, so neither moves
-- when the bar grows. The typed amount's echo then stands under its box, on the source's
-- line. Elsewhere they keep their own row. `pressRow` and `capEcho` name the presses and
-- the echo in use; the others are down. LATCHED.
function own.standLinePresses(detail, width)
    local editRow, presses = detail.editRow, detail.pressRow
    local rowHeight = themeRow("header", 22)
    local beside = (detail._shortPane == true or own.paneLinesBeside(detail, width))
        and presses._onLines ~= nil and (detail._press or rowHeight) <= rowHeight
    if beside then
        own.fitLinePress(presses._onLines.resetBought, 90,
            own.roomBeside(detail, own.FIELD.qty, width))
        own.fitLinePress(presses._onLines.remove, 100,
            own.roomBeside(detail, own.FIELD.cap, width))
    end
    if detail._linesBeside == beside then return beside end
    detail._linesBeside = beside
    local pair = beside and presses._onLines or presses._onRow
    if pair ~= nil and presses.remove ~= pair.remove then
        call(presses.resetBought, "Hide")
        call(presses.remove, "Hide")
        presses.resetBought, presses.remove = pair.resetBought, pair.remove
        local task = taskByUid(own.editorKey)
        if isLocal(task) and shownFlag(editRow) then own.paintLinePresses(detail, task) end
    end
    local echo = beside and editRow._echoUnder or editRow._echoBeside
    if echo ~= nil and editRow.capEcho ~= echo then
        clearMoney(editRow.capEcho)
        call(editRow.capEcho, "Hide")
        editRow.capEcho = echo
        call(echo, "SetTight", detail._tight == true)
        local box = editRow.cap
        if own.editorKey ~= nil and box ~= nil then
            own.echo(editRow, box:IsValid() and box:GetCopper() or nil)
        end
    end
    return beside
end

function own.layoutEditor(detail, width)
    local editRow = detail.editRow
    if editRow == nil then return end
    local press = detail._press
    -- ONE LABEL COLUMN ACROSS THE EDITOR'S GRIDS, as wide as the widest of their four
    -- labels whether or not a market figure is shown, so the max price box keeps its x
    -- on a line with no price and every value on the pane starts at one x.
    local grids = { { editRow, own.FIELD.qty }, { editRow, own.FIELD.cap } }
    for _, spec in ipairs(own.FIGURES) do
        local grid = detail[spec.grid]
        if grid ~= nil and type(grid.Row) == "function" then
            grids[#grids + 1] = { grid, spec.id }
        end
    end
    if type(editRow.Row) == "function" then
        local widest = 0
        for _, pair in ipairs(grids) do
            local row = pair[1]:Row(pair[2])
            local w = row and textWidth(row.label) or 0
            if w > widest then widest = w end
        end
        widest = math.min(UI.FIELD_LABEL_MAX or 180,
            math.max(UI.FIELD_LABEL_MIN or 110, math.ceil(widest)))
        -- Each grid is handed the shared column as its label floor, through the
        -- grid's own setter, which lays the grid out again only when the floor moves.
        for _, pair in ipairs(grids) do
            if type(pair[1].SetLabelMin) == "function" then pair[1]:SetLabelMin(widest) end
        end
    end
    -- The grid lays itself out on its own rows; it is told again here because the
    -- box may have grown for its placeholder since its last pass.
    if shownFlag(editRow) and type(editRow.Layout) == "function" then editRow:Layout() end
    local beside = own.standLinePresses(detail, width)
    -- The saved figure's source, under the box at the grid's value column.
    local sourceRow, source = detail.capSourceRow, editRow.capSource
    if sourceRow ~= nil and source ~= nil then
        local valueX = (type(editRow.LabelWidth) == "function" and editRow:LabelWidth() or 0)
            + themeSpace("md", 8)
        pin(source, "TOPLEFT", sourceRow, "TOPLEFT", valueX, -1)
        call(source, "SetWidth", math.max(1, width - valueX))
        -- The echo that stands on this line holds it up while it reads a draft back.
        local under = editRow._echoUnder
        if under ~= nil then pin(under, "LEFT", sourceRow, "LEFT", valueX, 0) end
        local echoed = beside and under ~= nil and shownFlag(under)
        -- The row keeps its height whether or not the line has a saved figure to
        -- name, so the market figures under it stay put from line to line; only the
        -- squeeze ladder's first rung takes it (own.squeezeEditor), and then it is
        -- down rather than a placed row of no height.
        local kept = (shownFlag(source) or echoed) and shownFlag(editRow)
        sourceRow._shopHeight = kept and LAYOUT.STRIP_LINE_HEIGHT or 0
        setShown(sourceRow, kept)
    end
    own.layoutWatchLine(detail, width)
    call(detail.capHint, "SetTextWidth", width)
    own.layoutAges(detail, width)
    local market = detail.marketRow
    if market ~= nil then
        local ratio = shownFlag(market.ratio) and textWidth(market.ratio) > 0
        market._shopHeight = ratio and own.MARKET_ROW_HEIGHT or 0
    end
    call(detail.noMarket, "SetTextWidth", width)
    local presses = detail.pressRow
    if shownFlag(presses) then
        -- ONE LEFT EDGE for the pane's press rows. The two presses that fill the max
        -- price lead; the line's own two follow in reading order, Remove from list last,
        -- a group's gap after them on the same row where the width holds all four, else
        -- on the row under them from the rows' own edge.
        local gap = themeSpace("md", 8)
        local uses, actions = {}, {}
        for _, name in ipairs({ "useMarket", "useBuyout" }) do
            if shownFlag(presses[name]) then uses[#uses + 1] = name end
        end
        for _, name in ipairs({ "resetBought", "remove" }) do
            if not beside and shownFlag(presses[name]) then actions[#actions + 1] = name end
        end
        if beside then
            -- Each centred on its own line, as the grid centres the line's control.
            local mid = themeRow("header", 22) / 2
            pin(presses.resetBought, "RIGHT", editRow, "TOPRIGHT", 0, -mid)
            pin(presses.remove, "RIGHT", editRow, "TOPRIGHT", 0, -(editRow:ContentHeight() - mid))
        end
        local function span(names)
            local total = 0
            for index, name in ipairs(names) do
                total = total + frameWidth(presses[name], 120) + (index > 1 and gap or 0)
            end
            return total
        end
        local used
        local y, x = 0, 0
        if #uses > 0 and #actions > 0 and span(uses) + 2 * gap + span(actions) <= width then
            for _, name in ipairs(uses) do
                pin(presses[name], "TOPLEFT", presses, "TOPLEFT", x, 0)
                x = x + frameWidth(presses[name], 120) + gap
            end
            x = x + gap
            used = press
        else
            local items = {}
            for _, name in ipairs(uses) do
                items[#items + 1] = own.item(presses, presses[name], frameWidth(presses[name], 120))
            end
            used = own.flow(presses, items, width, press)
            if used > 0 and #actions > 0 then y = used + themeSpace("sm", 4) end
        end
        -- In reading order, Reset bought before Remove from list: side by side where
        -- they fit, else stacked with Reset bought first; the rows are decided before
        -- anything is placed.
        local rowTop = y
        local last = y
        if x + span(actions) <= width then
            for _, name in ipairs(actions) do
                pin(presses[name], "TOPLEFT", presses, "TOPLEFT", x, -rowTop)
                x = x + frameWidth(presses[name], 120) + gap
            end
        else
            for index, name in ipairs(actions) do
                if index > 1 then rowTop = rowTop + press + themeSpace("sm", 4) end
                pin(presses[name], "TOPLEFT", presses, "TOPLEFT", 0, -rowTop)
                last = rowTop
            end
        end
        presses._shopHeight = #actions > 0 and math.max(used, last + press) or used
        -- A row left holding no press is down, not a shown box with nowhere to stand.
        if presses._shopHeight <= 0 then setShown(presses, false) end
    end
end

-- On Retail and WoW Forever the auction house's pane takes own.squeezeEditor's rungs with the
-- market ages' own lines first (back beside their figures, still drawn, and under them again
-- where a later rung leaves the room), then the prose, and the presses after every line of
-- words.
own.PANE_RUNGS = { 4, 1, 2, 3, 5, 6 }

-- The prose the pane's ladder took whole comes back by rank where the pane holds it (`fits`):
-- the max price's own line, then the percent line; never while a press is down. Answers
-- whether the prose stands whole, which the ages' own lines and the list's wait on.
function own.proseBack(detail, width, fits)
    local down = detail._proseDown
    if down == nil then return true end
    if detail._pressTaken then return false end
    local lines = { source = detail.editRow and detail.editRow.capSource,
        ratio = detail.marketRow and detail.marketRow.ratio }
    for _, name in ipairs({ "source", "ratio" }) do
        if down[name] then
            call(lines[name], "Show")
            own.layoutEditor(detail, width)
            if not fits() then
                call(lines[name], "Hide")
                own.layoutEditor(detail, width)
                return false
            end
            down[name] = nil
        end
    end
    detail._proseDown = nil
    return true
end

-- The rungs a local line's editor gives up on a pane too short for it, in order: the
-- prose; the two presses that save a market figure; the market ages' own lines (back
-- beside their figures, cut but whole on hover); the market line itself; last, the
-- pane's gaps, closed to a hair (a longer translation's stop, two lines of it under a
-- draft being typed). NEVER: the quantity and the max price (what a purchase is bounded
-- by) and Reset bought and Remove from list, since at the auction house this pane is the
-- only place a line can be reset or removed. Answers false past the last rung.
function own.squeezeEditor(detail, rung, width)
    local presses, market = detail.pressRow, detail.marketRow
    if rung == 1 then
        local source = detail.editRow and detail.editRow.capSource
        local down = detail._proseDown or {}
        down.source = down.source or shownFlag(source)
        down.ratio = down.ratio or shownFlag(market and market.ratio)
        detail._proseDown = down
        call(source, "Hide")
        call(market and market.ratio, "Hide")
        -- A watch item's own line goes with the prose: the list's status word still says it.
        setShown(detail.watchLineRow, false)
    elseif rung == 2 then
        detail._pressTaken = true
        call(presses and presses.useBuyout, "Hide")
    elseif rung == 3 then
        detail._pressTaken = true
        call(presses and presses.useMarket, "Hide")
    elseif rung == 4 then
        detail._agesBeside = true
    elseif rung == 5 then
        own.hideMarket(detail)
        setShown(detail.noMarket, false)
    elseif rung == 6 then
        own.hairGaps(detail)
    else
        return false
    end
    own.layoutEditor(detail, width)
    return true
end
-- The header, laid top to bottom at `width`; answers its height. `toggle` is the run
-- press where the compact mount carries it, at the right end of the press row (a row of
-- its own while the header names a list or asks about a delete).
function own.layoutHeader(view, width, squeeze, toggle, fresh)
    local header = view.header
    if type(header) ~= "table" then return 0 end
    -- A pane too short for the whole header gives up the fill press first (each line keeps
    -- its own Use min buyout), then the add box (a drag onto the list still lands), then the
    -- list's own row; the picker always stays.
    squeeze = squeeze or 0
    -- Every layout starts from the painted header, so a rung given up on a short pane
    -- comes back when the pane grows.
    -- (`fresh`: a layout that starts at a rung the showing holds paints first too.)
    if squeeze == 0 or fresh then own.paintHeader(view) end
    -- On a short screen the separate window's header gives its spare line up as it opens
    -- (view._roomsGiven, layoutView): its sentence then stands under the list (own.awayLine).
    local given = own.heldCompact(view) and view._roomsGiven == true
    if squeeze == 0 or fresh then
        header._lineAway = given and shownFlag(header.message) or nil
        if given then call(header.message, "Hide") end
    end
    if squeeze >= 1 then call(header.fillCaps, "Hide") end
    if squeeze >= 2 then
        -- Hiding the field releases the name index. Keep only the words across a resize.
        if header.finder and header.finder:Typed() then view.foldedQuery = header.drop:Query() end
        call(header.drop, "Hide")
    end
    local naming = squeeze >= 3 and own.editing ~= nil
    if naming then
        call(header.picker, "Hide")
        call(header.nameLabel, "Hide")
    elseif squeeze >= 3 then
        -- Past the list's own row the sentence goes with it, wherever it would stand.
        header._lineAway = nil
        for _, name in ipairs({ "nameLabel", "nameBox", "save", "cancel", "rename", "delete",
            "deleteConfirm", "moveUp", "moveDown", "fillCaps", "copy", "confirm", "message" }) do
            call(header[name], "Hide")
        end
    end
    local row = view.press
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local y = 0
    -- The picker takes what the New list press leaves (all of the row while the empty
    -- list offers that press itself). Where the name it shows could not stand whole beside
    -- that press, the picker takes the whole row and New list stands on a row of its own
    -- under it, so the list's presses keep their row. Every name the picker offers is
    -- measured at the most items it can hold, so neither another list nor an add moves the
    -- header. A pane short enough to give up the list's row (rung 3) stands New list beside
    -- the picker again, and so do the Classic manifests, whose picker cuts its name as before.
    local newWidth = shownFlag(header.newList) and (frameWidth(header.newList, 90) + gap) or 0
    -- Once under the picker, New list stays there for the visit, so a list measured wider on a
    -- later showing moves no row under the header.
    local newDown = squeeze < 3 and newWidth > 0 and own.updatedClient()
        and (view._newDownIn == own.visitNow() or own.pickerNeed(view) > width - newWidth)
    if newDown then view._newDownIn = own.visitNow() end
    pin(header.picker, "TOPLEFT", header, "TOPLEFT", 0, 0)
    if newDown then
        call(header.picker, "SetWidth", width)
        y = y + row + small
        pin(header.newList, "TOPLEFT", header, "TOPLEFT", 0, -y)
    else
        pin(header.newList, "TOPRIGHT", header, "TOPRIGHT", 0, 0)
        call(header.picker, "SetWidth", math.max(80, width - newWidth))
    end
    if not naming then y = y + row + small end
    if shownFlag(header.drop) then
        pin(header.drop, "TOPLEFT", header, "TOPLEFT", 0, -y)
        call(header.drop, "SetWidth", width)
        y = y + row + small
    end
    local toggleTop = nil
    -- ONE HEIGHT FOR THE VISIT on Retail and WoW Forever: the press row keeps the room its
    -- every press takes and the message its one line, whatever the moment draws there, so
    -- no row of the list under the header moves on a pick, an add or a sentence. The
    -- separate window's header holds it too at the rung the visit's first layout gave it
    -- (own.heldCompact), with its run press's width kept beside the press row whether or not
    -- the press is offered.
    local held = squeeze < 3 and own.heldCompact(view)
    local steady = (squeeze == 0 and own.steadyHeader(view)) or held
    local kept = toggle or (held and header.run or nil)
    local toggleWidth = kept ~= nil and (frameWidth(kept, 100) + gap) or 0
    local band = steady and own.pressBand(header, width - toggleWidth, row, squeeze >= 1,
        held and #own.lists() <= 1) or 0
    -- At the auction house that room is kept for the visit, as New list's place is: a list measured
    -- wider on a later showing can flow the presses into fewer rows.
    if steady and view.dock == true then
        local key = tostring(own.visitNow()) .. ":" .. squeeze
        if view._bandIn == key then band = math.max(band, view._bandHeld) end
        view._bandIn, view._bandHeld = key, band
    end
    -- Beside a name box or a question the run press takes the band's second row.
    local keptRow = (held and kept ~= nil and not given) and (row + small) or 0
    if keptRow > 0 then band = math.max(band, row + keptRow) end
    local bandTop = y
    if shownFlag(header.nameBox) then
        local saveWidth, cancelWidth = frameWidth(header.save, 70), frameWidth(header.cancel, 70)
        local labelWidth = shownFlag(header.nameLabel) and (textWidth(header.nameLabel) + gap) or 0
        pin(header.nameLabel, "TOPLEFT", header, "TOPLEFT", 0, -(y + 5))
        pin(header.nameBox, "TOPLEFT", header, "TOPLEFT", labelWidth, -y)
        call(header.nameBox, "SetWidth",
            math.max(80, width - labelWidth - saveWidth - cancelWidth - 2 * gap))
        pin(header.cancel, "TOPRIGHT", header, "TOPRIGHT", 0, -y)
        pin(header.save, "TOPRIGHT", header.cancel, "TOPLEFT", -gap, 0)
        y = y + row + small
    elseif shownFlag(header.confirm) then
        -- The question and its two answers on the press row, so asking moves nothing;
        -- a long question folds inside the row's height.
        local cancelWidth = frameWidth(header.cancel, 70)
        local deleteWidth = frameWidth(header.deleteConfirm, 70)
        pin(header.cancel, "TOPRIGHT", header, "TOPRIGHT", 0, -y)
        pin(header.deleteConfirm, "TOPRIGHT", header.cancel, "TOPLEFT", -gap, 0)
        local room = math.max(40, width - cancelWidth - deleteWidth - 3 * gap)
        header.confirm:SetTextWidth(room)
        call(header.confirm, "SetWidth", room)
        -- A steady header's question stays inside the room its press row keeps: where its
        -- lines would pass that room, one line, the whole on its hover.
        if own.updatedClient() then
            header.confirm:SetMaxLines(nil)
            if steady and (header.confirm:ContentHeight() or 0) > band - keptRow then
                header.confirm:SetMaxLines(1)
            end
        end
        local height = header.confirm:ContentHeight() or 0
        call(header.confirm, "SetHeight", height)
        local used = math.max(row, height)
        pin(header.confirm, "TOPLEFT", header, "TOPLEFT", 0,
            -(y + math.max(0, math.floor((used - height) / 2))))
        y = y + used + small
    else
        local items = {}
        for _, name in ipairs({ "rename", "delete", "fillCaps", "moveUp", "moveDown", "copy" }) do
            if shownFlag(header[name]) then
                items[#items + 1] = {
                    width = frameWidth(header[name], 80),
                    place = function(x, top)
                        pin(header[name], "TOPLEFT", header, "TOPLEFT", x, -(y + top))
                    end,
                }
            end
        end
        local used = own.flow(header, items, width - toggleWidth, row)
        if toggle ~= nil then
            toggleTop = y
            if used < row then used = row end
        end
        if used > 0 then y = y + used + small end
    end
    if toggle ~= nil and toggleTop == nil then
        -- Naming a list or asking about a delete: the run press keeps a row of its own.
        toggleTop = y
        y = y + row + small
    end
    if steady then y = math.max(y, bandTop + band + small) end
    -- Past the list's row the held header keeps the run press's row, offered or not.
    if toggleTop == nil and squeeze >= 3 and header.run ~= nil and own.heldCompact(view) then
        y = y + row + small
    end
    if toggle ~= nil then pin(toggle, "TOPRIGHT", header, "TOPRIGHT", 0, -toggleTop) end
    local lineRoom = (steady and not given) and own.messageLine(header, width) or 0
    if shownFlag(header.message) or lineRoom > 0 then
        local height = 0
        if shownFlag(header.message) then
            header.message:SetTextWidth(width)
            call(header.message, "SetWidth", width)
            pin(header.message, "TOPLEFT", header, "TOPLEFT", 0, -y)
            -- An add too long for the one line says it without the list's name, which the
            -- picker beside it already shows; only then is the item's name cut.
            if lineRoom > 0 and textWidth(header.message.text) > width then
                local short = own.addedShort(own.message and own.message.text)
                if short ~= nil then header.message:SetUntrusted(short) end
            end
            height = header.message:ContentHeight() or 0
            call(header.message, "SetHeight", height)
        end
        y = y + math.max(height, lineRoom) + small
    end
    local height = math.max(0, y - small)
    header._shopHeight = height
    return height
end

-- Whether `view` is the separate window's Shopping tab on Retail and WoW Forever, whose header
-- holds its room from the visit's first layout (own.layoutHeader), as the pane's does. The
-- window's own narrow layout is not: the player sizes it.
function own.heldCompact(view)
    return type(view) == "table" and view.dock == true and view.mode == "compact"
        and view.kind ~= "watch" and own.updatedClient()
end

-- The header's sentence where the separate window's header gave its line up (own.layoutHeader):
-- its room under the list at `width` with the gap after it, or 0.
function own.awayLine(view, width)
    local header = view.header
    local line = type(header) == "table" and header.message or nil
    if line == nil or not header._lineAway then return 0 end
    line:SetTextWidth(width)
    call(line, "SetWidth", width)
    local height = line:ContentHeight() or 0
    call(line, "SetHeight", height)
    return height > 0 and (height + themeSpace("sm", 4)) or 0
end

-- That sentence under the list, `y` down from the root's top.
function own.placeAwayLine(view, root, y, width, space)
    local line = view.header and view.header.message
    if line == nil or not view.header._lineAway then return end
    if space <= 0 then
        call(line, "Hide")
        return
    end
    call(line, "SetWidth", width)
    pin(line, "TOPLEFT", root, "TOPLEFT", 0, -y)
    call(line, "Show")
end

-- An add's sentence (TEXT.added) said without its list's name, or nil for any other.
function own.addedShort(text)
    if type(text) ~= "string" then return nil end
    for _, list in ipairs(own.lists()) do
        local mark = TEXT.added("\001", tostring(list.name or ""))
        local at = mark:find("\001", 1, true)
        local head, tail = mark:sub(1, (at or 1) - 1), mark:sub((at or 0) + 1)
        if at ~= nil and #text > #head + #tail and text:sub(1, #head) == head
            and text:sub(#text - #tail + 1) == tail then
            return BBB.FormatLabel("SHOP_ITEM_ADDED_SHORT", "Added %s.",
                text:sub(#head + 1, #text - #tail))
        end
    end
    return nil
end

-- The width the picker needs to show every choice it offers whole at the most items each can
-- hold (a list's own cap, every row's for the other choices), or 0 where it cannot say: one
-- answer whichever list is in view, so the header holds one form for every list.
function own.pickerNeed(view)
    local header = view.header
    local picker = header and header.picker
    if type(picker) ~= "table" or type(picker.FitWidth) ~= "function" then return 0 end
    local ok, fit = pcall(picker.FitWidth, picker)
    if not ok or type(fit) ~= "number" then return 0 end
    -- Never shown: it measures each name as the picker writes it, through the untrusted call.
    if header.pickerRoom == nil then
        header.pickerRoom = UI.Label(header, { font = "body", hideOnRefusal = false }) or false
        if header.pickerRoom then pin(header.pickerRoom, "TOPLEFT", header, "TOPLEFT", 0, 0) end
        call(header.pickerRoom, "Hide")
    end
    local caption, probe = picker.caption, header.pickerRoom
    if caption == nil or not probe then return fit end
    local chrome = fit - UI.TextWidth(caption, 0)
    local widest = 0
    for _, choice in ipairs(BBB:ShoppingListChoices()) do
        local most = choice.listId ~= nil and (tonumber(BBB.SHOPPING_LOCAL_LINES_PER_LIST_MAX) or 150)
            or (tonumber(BBB.SHOPPING_LOCAL_LINES_TOTAL_MAX) or 1500)
        probe:SetUntrusted(TEXT.pickEntry(choice.label, math.max(tonumber(choice.count) or 0, most)))
        widest = math.max(widest, UI.TextWidth(probe, 0))
    end
    probe:Clear()
    if widest <= 0 then return fit end
    return math.ceil(chrome + widest)
end

-- The height the header's press row keeps on Retail and WoW Forever: the row its five list
-- presses flow into at `width`, which every other form of that row (a name box, a delete
-- question held to it, the copy press) fits inside; `noFill` leaves the fill press out, and
-- `oneList` the two move presses, which the separate window draws in no state while the player
-- has one list (the steady mounts draw them greyed).
function own.pressBand(header, width, row, noFill, oneList)
    local skip = { fillCaps = noFill, moveUp = oneList, moveDown = oneList }
    local items = {}
    for _, name in ipairs({ "rename", "delete", "fillCaps", "moveUp", "moveDown" }) do
        if header[name] ~= nil and not skip[name] then
            items[#items + 1] = { width = frameWidth(header[name], 80), place = function() end }
        end
    end
    return math.max(row, own.flow(header, items, width, row))
end

-- The room of the header's one message line at `width` (0 where the header keeps none),
-- measured as the line stands: a sentence on one line, and one cut to it.
function own.messageLine(header, width)
    local probe = header.messageRoom
    if probe == nil then return 0 end
    probe:SetTextWidth(width)
    local room = 0
    for _, words in ipairs({ TEXT.findPlaceholder, TEXT.findHint }) do
        probe:SetResolver(words)
        room = math.max(room, probe:ContentHeight() or 0)
    end
    probe:Clear()
    return room
end

-- The width the add box needs for its hint whole: the hint's words and the box's insets on
-- both sides of it. 0 with no box.
function own.dropNeed(view)
    local box = type(view.header) == "table" and view.header.drop or nil
    local hint = type(box) == "table" and box.placeholder or nil
    if type(hint) ~= "table" or type(hint.GetPoint) ~= "function" then return 0 end
    local ok, _, _, _, inset = pcall(hint.GetPoint, hint, 1)
    inset = ok and tonumber(inset) or 0
    return math.ceil(textWidth(hint) + 2 * math.abs(inset))
end
-- Whether the finder box's hint, whole at `width`, would be cut with `less` taken from the
-- box: the box's own margins are what it leaves the hint at full width.
function own.watchHintCut(box, width, less)
    local hint = box.placeholder
    local room = frameWidth(hint, nil)
    if room == nil then return false end
    return textWidth(hint) > room - less
end

-- The Watch tab's header at `width`; answers its height. The finder's box, or while Watch
-- runs the sentence that its list is fixed, with `toggle` (the tab's Start or Stop) at its
-- right. Then the message line, while it says something.
function own.layoutWatchHeader(view, width, toggle)
    local header = view.header
    if type(header) ~= "table" then return 0 end
    local gap, small = themeSpace("md", 8), themeSpace("sm", 4)
    -- Deals (the pane inside the house): the mode choice on a row of its own with the tab's
    -- press at its right, so neither moves when the mode does; the rows under it take the
    -- whole width.
    local top = 0
    if shownFlag(header.modes) then
        header.modes:Layout()
        pin(header.modes, "TOPLEFT", header, "TOPLEFT", 0, 0)
        if toggle ~= nil then pin(toggle, "TOPRIGHT", header, "TOPRIGHT", 0, 0) end
        toggle = nil
        top = view.press + small
        if view._dealsShown then return own.layoutDealsRow(view, width, top) end
    end
    local y = top
    local fixed = header.fixedLine
    local box = header.finder ~= nil and header.finder.box or nil
    local toggleWidth = toggle ~= nil and (frameWidth(toggle, 60) + gap) or 0
    -- The press shares the first row only where the box's hint stays whole beside it; else
    -- it stands at the right of a row of its own under the first, in every state, so it
    -- never moves. Decided while the box is on screen and kept while it is not.
    if shownFlag(box) then
        pin(box, "TOPLEFT", header, "TOPLEFT", 0, -top)
        call(box, "SetWidth", width)
        header._pressBelow = toggle ~= nil and own.watchHintCut(box, width, toggleWidth)
    end
    local below = toggle ~= nil and header._pressBelow == true
    local beside = (toggle ~= nil and not below) and toggleWidth or 0
    local used = 0
    if shownFlag(box) then
        if beside > 0 then call(box, "SetWidth", math.max(40, width - beside)) end
        used = view.press
    elseif shownFlag(fixed) or toggle ~= nil then
        local height = 0
        if shownFlag(fixed) then
            local room = math.max(40, width - beside)
            fixed:SetTextWidth(room)
            call(fixed, "SetWidth", room)
            height = fixed:ContentHeight() or 0
            call(fixed, "SetHeight", height)
        end
        used = math.max(toggle ~= nil and view.press or 0, height)
        pin(fixed, "TOPLEFT", header, "TOPLEFT", 0,
            -(top + math.max(0, math.floor((used - height) / 2))))
    end
    if used > 0 or toggle ~= nil then y = y + used + small end
    if toggle ~= nil then pin(toggle, "TOPRIGHT", header, "TOPRIGHT", 0, below and -y or 0) end
    if below then y = y + view.press + small end
    local finder = header.finder
    local room = 0
    local state = finder ~= nil and shownFlag(box) and finder:State() or nil
    if state == "results" or state == "id_loading" then
        room = own.finderLineRoom(header, width)
    end
    if shownFlag(header.message) or room > 0 then
        local height = 0
        if shownFlag(header.message) then
            header.message:SetTextWidth(width)
            call(header.message, "SetWidth", width)
            pin(header.message, "TOPLEFT", header, "TOPLEFT", 0, -y)
            height = header.message:ContentHeight() or 0
            call(header.message, "SetHeight", height)
        end
        y = y + math.max(height, room) + small
    end
    local height = math.max(0, y - small)
    header._shopHeight = height
    return height
end

-- A deal's own rows at `width`: two figures under their words, one column for both; the row
-- is as tall as they are.
function own.layoutDealBlock(detail, width)
    local row = detail.dealBlock
    if row == nil or not shownFlag(row) then return end
    local gap = themeSpace("md", 8)
    local line = LAYOUT.LINE_HEIGHT
    local column = math.ceil(math.max(textWidth(row.vendorLabel), textWidth(row.profitLabel))) + gap
    local y = 0
    local function figure(labelRegion, money)
        pin(labelRegion, "LEFT", row, "TOPLEFT", 0, -(y + math.floor(line / 2)))
        pin(money, "LEFT", row, "TOPLEFT", column, -(y + math.floor(line / 2)))
        y = y + line
    end
    figure(row.vendorLabel, row.vendor)
    place(row.vendorHover, row, 0, 0, math.max(1, math.min(width, column + textWidth(row.vendor))), line)
    if row._profitLive then figure(row.profitLabel, row.profit) end
    row._shopHeight = y
    call(row, "SetHeight", y)
end

-- Deals' second header row under the chips: the minimum profit's words and its box, and a
-- refused amount's reason under them. Answers the header's height.
function own.layoutDealsRow(view, width, top)
    local header = view.header
    local gap, small = themeSpace("md", 8), themeSpace("sm", 4)
    local labelRegion, box = header.profitLabel, header.profitBox
    local words = math.ceil(textWidth(labelRegion))
    local boxWidth = UI.MoneyInputWidth(box, 110)
    local mid = -(top + math.floor(view.press / 2))
    pin(labelRegion, "LEFT", header, "TOPLEFT", 0, mid)
    place(header.profitHover, header, 0, -top, words, view.press)
    local x = math.min(words + gap, math.max(0, width - boxWidth))
    pin(box, "TOPLEFT", header, "TOPLEFT", x, -top)
    call(box, "SetWidth", boxWidth)
    call(box and box.echo, "SetWidth", math.max(1, width - x - boxWidth - small))
    local y = top + view.press + small
    local said = header.profitSaid
    if shownFlag(said) then
        said:SetTextWidth(width)
        call(said, "SetWidth", width)
        pin(said, "TOPLEFT", header, "TOPLEFT", 0, -y)
        local height = said:ContentHeight() or 0
        call(said, "SetHeight", height)
        y = y + height + small
    end
    local height = math.max(0, y - small)
    header._shopHeight = height
    return height
end

-- Deals' two ticks in the watch list's rectangle, one row each at its top.
function own.placeDealTicks(view, root, x, y, width)
    local ticks = view.dealTicks
    if ticks == nil or not shownFlag(ticks) then return false end
    local rowHeight, small = view.press, themeSpace("sm", 4)
    local rows = 0
    for _, id in ipairs({ "weapons", "armor" }) do
        local tick = ticks[id]
        if shownFlag(tick) then
            local fit = math.min(width, tonumber(call(tick, "Measure")) or width)
            place(tick, ticks, 0, -rows * (rowHeight + small), fit, rowHeight)
            rows = rows + 1
        end
    end
    place(ticks, root, x, y, width, math.max(1, rows * (rowHeight + small)))
    return true
end

-- The list's height for `rows` rows under its header, at `pitch` (listPitch).
local function listHeightFor(rows, pitch)
    return themeRow("header", 22) + rows * (pitch or UI.SHOPPING_LIST_ROW_HEIGHT)
end

-- The row height the list draws: it follows the player's density (compact rows are 16).
local function listPitch(view)
    local list = type(view) == "table" and view.list or nil
    return (type(list) == "table" and tonumber(list._rowHeight))
        or themeRow(nil, UI.SHOPPING_LIST_ROW_HEIGHT)
end

-- The run strip's two shapes. Wide: two rows, the press (and, once a run has started,
-- its progress bar) and the run's sentence with the pace beside it. At the window's foot
-- they stand as the action bar stands its own, the sentence over the press and the press
-- level with the bar's press row; under a dock tab's list the press leads. Compact: the press is the header's, and the strip is the progress
-- bar and the sentence, as tall as what it holds — nothing at all while a run has
-- nothing to say. Answers the strip's height.
local function layoutRunStrip(view, width, compact, barWidth)
    local strip = view.runStrip
    if type(strip) ~= "table" then return 0 end
    local toggle, bar, progress, pace = strip.toggle, strip.bar, strip.progress, strip.pace
    local gap = themeSpace("md", 8)
    local track = view.runTrack == true
    local said = textWidth(progress.text) > 0
    local paceShown = shownFlag(pace) and textWidth(pace) > 0
    local paceWidth = paceShown and (textWidth(pace) + gap) or 0
    local height
    if not compact and own.watchInPane(view) then
        return own.layoutWatchStrip(view, width, barWidth)
    elseif compact then
        local y = 0
        if track then
            pin(bar, "TOPLEFT", strip, "TOPLEFT", 0, 0)
            call(bar, "SetWidth", width)
            call(bar, "Show")
            y = LAYOUT.STRIP_BAR_HEIGHT + themeSpace("sm", 4)
        else
            call(bar, "Hide")
        end
        if said then
            pin(progress, "TOPLEFT", strip, "TOPLEFT", 0, -y)
            call(progress, "SetWidth", width - paceWidth)
            progress:SetTextWidth(width - paceWidth)
            if own.fitSum ~= nil then own.fitSum(strip, width - paceWidth) end
            if track then
                pin(pace, "TOPRIGHT", strip, "TOPRIGHT", 0, -y)
            else
                -- With no track over it (Watch's strip) the strip's top is the line's: the
                -- figure is centred on the sentence's first line so it stands inside it.
                pin(pace, "RIGHT", strip, "TOPRIGHT", 0, -(y + LAYOUT.STRIP_LINE_HEIGHT / 2))
            end
            y = y + math.max(LAYOUT.STRIP_LINE_HEIGHT, progress:ContentHeight() or 0)
        else
            call(pace, "Hide")
        end
        height = y
    else
        -- Level with the action bar's press row at the pane's foot, at that row's height
        -- for the bar's width.
        local press = view.press
        if type(UI.ActionBarRowHeight) == "function" and barWidth ~= nil then
            press = tonumber(UI.ActionBarRowHeight(barWidth)) or press
        end
        if strip._pressHeight ~= press then
            strip._pressHeight = press
            call(toggle, "SetHeight", press)
        end
        -- The auction house's pane stands it as the window does, the sentence a step
        -- clear of the press.
        local pane = own.inPane(view)
        local footed = not view.dock or pane
        local pressTop = 0
        -- In the pane the count the pace stands beside keeps one width: the pace's widest form
        -- is set aside from the run's first count, so the pace appearing moves nothing; the
        -- sentence's kept room is measured at that width for the visit.
        local roomWidth = width - paceWidth
        if pane and own.updatedClient() then
            roomWidth = width - own.paceRoom(strip) - gap
            paceWidth = strip._paced and (width - roomWidth) or 0
        end
        call(progress, "SetWidth", width - paceWidth)
        progress:SetTextWidth(width - paceWidth)
        if own.fitSum ~= nil then own.fitSum(strip, width - paceWidth) end
        local over = themeSpace("xs", 2)
        if pane then over = themeSpace("sm", 4) end
        -- In the pane a sentence over the press may fold to a second line: the strip keeps
        -- that line's room in every state, so the list over it never gives a line up as the
        -- sentence comes and goes, and the sentence stands on the press.
        local lines = LAYOUT.STRIP_LINE_HEIGHT
        local stands = lines
        if pane then
            stands = math.max(lines, progress:ContentHeight() or 0)
            lines = math.max(stands, own.stripRoom(strip, roomWidth))
        end
        height = LAYOUT.STRIP_WIDE_HEIGHT
        if footed then
            local foot = tonumber(call(view.detail and view.detail.bar, "Foot")) or 0
            height = height + math.ceil(lines - LAYOUT.STRIP_LINE_HEIGHT)
            pressTop = height - foot - press
        end
        pin(toggle, "TOPLEFT", strip, "TOPLEFT", 0, -pressTop)
        local pressWidth = frameWidth(toggle, 120)
        -- No empty track before a run: a bar with nothing measured on it read as a
        -- control that did nothing.
        if track then
            pin(bar, "LEFT", toggle, "RIGHT", gap, 0)
            call(bar, "SetWidth", math.max(20, width - pressWidth - gap))
            call(bar, "Show")
        else
            call(bar, "Hide")
        end
        -- The sentence over the press at the foot, where the bar says its own; under it
        -- in a dock's tab.
        local second = press + 6
        if footed then
            second = math.max(0, pressTop - math.ceil(stands) - over)
        end
        pin(pace, "TOPRIGHT", strip, "TOPRIGHT", 0, -second)
        pin(progress, "TOPLEFT", strip, "TOPLEFT", 0, -second)
    end
    strip._shopHeight = height
    return height
end
-- The width of the pace's widest form in the strip's own face, measured once a showing.
function own.paceRoom(strip)
    if strip._paceRoom ~= nil then return strip._paceRoom end
    if strip.paceProbe == nil then
        strip.paceProbe = UI.Label(strip, { font = "small" }) or false
        if strip.paceProbe then pin(strip.paceProbe, "TOPLEFT", strip, "TOPLEFT", 0, 0) end
        call(strip.paceProbe, "Hide")
    end
    local probe = strip.paceProbe
    if not probe then return 0 end
    setResolver(probe, function() return TEXT.runPace(99900) end)
    strip._paceRoom = textWidth(probe)
    clearLabel(probe)
    return strip._paceRoom
end

-- The room of the strip's sentence at its two lines at `width`, measured once a width.
function own.stripRoom(strip, width)
    if strip.roomProbe == nil then
        strip.roomProbe = UI.TextBlock(strip, { maxLines = 2, font = "small" }) or false
        call(strip.roomProbe, "Hide")
    end
    local probe = strip.roomProbe
    if not probe or width == nil or width <= 0 then return 0 end
    if strip._roomWidth ~= width then
        probe:SetTextWidth(width)
        probe:SetResolver(function() return TEXT.runThrottled(99) .. " " .. TEXT.runDone() end)
        strip._roomWidth, strip._roomHeight = width, probe:ContentHeight() or 0
        probe:Clear()
    end
    return strip._roomHeight
end

-- Whether three regions' words fit one line of `width`, with the gaps between them.
local function fitsOneLine(first, second, third, width)
    local gap = themeSpace("md", 8)
    local needs = textWidth(first) + gap + textWidth(second)
    if third ~= nil and textWidth(third) > 0 then needs = needs + gap + textWidth(third) end
    return needs <= width
end

-- The identity line and the cap line, one line each where their words fit and two
-- where they do not: a fitted line never cuts a word short.
local function layoutIdentity(detail, width)
    local row = detail.identity
    local quantity, stock, remaining = row.quantity, row.stock, row.remaining
    pin(quantity, "TOPLEFT", row, "TOPLEFT", 0, -3)
    pin(remaining, "TOPRIGHT", row, "TOPRIGHT", 0, -4)
    if fitsOneLine(quantity, stock, remaining, width) then
        pin(stock, "TOPLEFT", quantity, "TOPRIGHT", themeSpace("md", 8), -1)
        row._shopHeight = LAYOUT.LINE_HEIGHT
    else
        pin(stock, "TOPLEFT", row, "TOPLEFT", 0, -(LAYOUT.SECOND_LINE + 3))
        row._shopHeight = LAYOUT.FOLDED_HEIGHT
    end
end

local function layoutCap(detail, width)
    local row = detail.capRow
    local capLabel, cap, capSource = row.capLabel, row.cap, row.capSource
    pin(capLabel, "TOPLEFT", row, "TOPLEFT", 0, -4)
    pin(cap, "TOPLEFT", capLabel, "TOPRIGHT", 6, 1)
    if fitsOneLine(capLabel, cap, capSource, width) then
        pin(capSource, "TOPLEFT", cap, "TOPRIGHT", themeSpace("md", 8), 0)
        row._shopHeight = LAYOUT.LINE_HEIGHT
    else
        pin(capSource, "TOPLEFT", row, "TOPLEFT", 0, -(LAYOUT.SECOND_LINE + 4))
        row._shopHeight = LAYOUT.FOLDED_HEIGHT
    end
    -- The ceiling on the whole purchase takes a line of its own under the rest.
    if shownFlag(row.ceiling) then
        local top = row._shopHeight
        pin(row.ceilingLabel, "TOPLEFT", row, "TOPLEFT", 0, -(top + 2))
        pin(row.ceiling, "TOPLEFT", row.ceilingLabel, "TOPRIGHT", 6, 1)
        row._shopHeight = top + LAYOUT.SECOND_LINE
    end
end

-- The two stock presses side by side, or one under the other where they do not fit.
local function layoutStockPresses(detail, width)
    local row = detail.stockRow
    local reduce, stocked = row.reduce, row.alreadyStocked
    local gap = themeSpace("md", 8)
    local reduceShown = shownFlag(reduce)
    pin(reduce, "TOPLEFT", row, "TOPLEFT", 0, 0)
    if not reduceShown then
        pin(stocked, "TOPLEFT", row, "TOPLEFT", 0, 0)
        row._shopHeight = detail._press
    elseif frameWidth(reduce, 0) + gap + frameWidth(stocked, 0) <= width then
        pin(stocked, "TOPLEFT", reduce, "TOPRIGHT", gap, 0)
        row._shopHeight = detail._press
    else
        pin(stocked, "TOPLEFT", reduce, "BOTTOMLEFT", 0, -themeSpace("sm", 4))
        row._shopHeight = 2 * detail._press + themeSpace("sm", 4)
    end
end

-- The room the band's well keeps beside its first and after its last column; none where
-- the band stands on the window's listings well, whose own pad is that room.
own.BAND_INSET = 8

function own.bandInset(detail)
    if detail.well ~= nil then return 0 end
    return own.BAND_INSET
end

-- The chosen columns laid LEFT TO RIGHT in the player's own order, a column the
-- width cannot hold dropped by priority (spec 2026-09-22 section 6: no horizontal
-- scroll anywhere). Answers the fitted list, kept on the pane's own table.
local function fitColumns(detail, width)
    local fitted = detail._bandColumns or {}
    for index = #fitted, 1, -1 do fitted[index] = nil end
    -- A step of the ladder is every listing at one price: no seller or time left of its own,
    -- and a mark of its own after the figures.
    local first = own.bandEntries()[1]
    local ladder = type(first) == "table" and first.step == true
    for _, token in ipairs(BBB:ShoppingColumns()) do
        if not (ladder and (token == "seller" or token == "timeLeft")) then
            fitted[#fitted + 1] = token
        end
    end
    if ladder then fitted[#fitted + 1] = "mark" end
    own.measureBandHeads(detail)
    local gap = themeSpace("sm", 4)
    local function total()
        local sum = 0
        for index, token in ipairs(fitted) do
            sum = sum + own.bandColumnWidth(detail, token) + (index > 1 and gap or 0)
        end
        return sum
    end
    width = width - 2 * own.bandInset(detail)
    detail._bandInner = width
    while #fitted > 1 and total() > width do
        local victim = nil
        for index, token in ipairs(fitted) do
            local priority = COLS.priority[token] or 2
            if priority > 1 and (victim == nil
                or priority >= (COLS.priority[fitted[victim]] or 2)) then
                victim = index
            end
        end
        if victim == nil then break end
        table.remove(fitted, victim)
    end
    detail._bandColumns = fitted
    -- What the fitted columns leave of the well goes between them, in whole units, so
    -- the last one ends at the well's own inset.
    detail._bandSpread = #fitted > 1
        and math.max(0, math.floor((width - total()) / (#fitted - 1))) or 0
    return fitted
end

-- Each column's width on the band: its own, or its head's words where a translation makes
-- them wider, so the head is never cut while the band has the room.
function own.measureBandHeads(detail)
    local widths = detail._bandWidths or {}
    detail._bandWidths = widths
    for _, token in ipairs(UI.SHOPPING_COLUMNS) do
        local width = columnWidth(token)
        local head = detail.bandHead and detail.bandHead[token] or nil
        if head ~= nil then
            setResolver(head, COLS.text[token])
            local need = math.ceil(textWidth(head))
            if need > width then width = need end
        end
        widths[token] = width
    end
    -- The ladder's mark column, as wide as its widest word in the player's language.
    local probe = detail.markProbe
    local mark = 0
    if probe ~= nil then
        for _, word in pairs(own.STEP_MARKS) do
            setResolver(probe, word)
            mark = math.max(mark, math.ceil(textWidth(probe)))
        end
        clearLabel(probe)
    end
    widths.mark = math.max(mark, 24)
end

function own.bandColumnWidth(detail, token)
    local widths = detail._bandWidths
    return (widths ~= nil and widths[token]) or columnWidth(token)
end

-- One cell, by column token. Every arm answers from the CURRENT response or from the
-- current task's own compiled cap, and nothing else reaches this function.
local function paintCell(cell, token, entry, capCopper)
    if type(cell) ~= "table" then return end
    if token == "unitPrice" then
        if type(cell.SetCopper) == "function" then cell:SetCopper(unitOf(entry)) end
    elseif token == "total" then
        if type(cell.SetCopper) == "function" then
            cell:SetCopper(tonumber(entry.buyoutCopper))
        end
    elseif token == "capHeadroom" then
        -- The room left under the cap, per unit: arithmetic over the permitted pair.
        -- A row at or over the cap has no headroom to show.
        local unit, headroom = unitOf(entry), nil
        if capCopper ~= nil and unit ~= nil and capCopper > unit then
            headroom = capCopper - unit
        end
        if type(cell.SetCopper) == "function" then cell:SetCopper(headroom) end
    elseif token == "quantity" then
        if type(cell.SetNumber) == "function" then
            cell:SetNumber(tonumber(entry.count))
        end
    elseif token == "stacks" then
        if type(cell.SetNumber) == "function" then cell:SetNumber(stacksAt(entry)) end
    elseif token == "timeLeft" then
        local resolver = COLS.timeLeft[tonumber(entry.timeLeft) or 0]
        if resolver ~= nil then setResolver(cell, resolver) end
    elseif token == "seller" then
        -- The seller's own character name, off the client's response: the untrusted
        -- path, like every other name this addon renders.
        if type(cell.SetUntrusted) == "function" and type(entry.seller) == "string" then
            cell:SetUntrusted(entry.seller)
        end
    end
end

-- ── The ladder's marks and presses ──────────────────────────────────────────

-- A step's mark in its word and ink, or the cell cleared.
function own.paintMark(cell, step)
    local mark = own.stepMark(step)
    if mark == nil then
        clearLabel(cell)
        return
    end
    call(cell, "SetInk", own.STEP_INK[mark] or "text.mid")
    setResolver(cell, own.STEP_MARKS[mark])
end

-- A step's press offered, or greyed with why it takes no click.
function own.armStep(hit, step)
    local why = own.stepWhy(step)
    if why == nil then
        call(hit, "SetReason", nil)
    else
        call(hit, "SetReason", why[1], why[2])
    end
end

-- The light under the pointer on a step: a texture on the well under the cells, which a
-- ground on the press would cover.
function own.rowLight(host)
    if type(host) ~= "table" or type(host.CreateTexture) ~= "function" then return nil end
    local ok, texture = pcall(host.CreateTexture, host, nil, "BORDER")
    if not ok or type(texture) ~= "table" then return nil end
    local r, g, b = 0.19, 0.2, 0.22
    if type(BBB.PaletteRGB) == "function" then r, g, b = BBB.PaletteRGB("token", "bg.hover", r, g, b) end
    call(texture, "SetColorTexture", r, g, b, 1)
    call(texture, "Hide")
    return texture
end

function own.stepLightOn(hit)
    local light = hit._light
    if light == nil or not hit:IsUIEnabled() then return end
    call(light, "ClearAllPoints")
    call(light, "SetAllPoints", hit)
    call(light, "Show")
end

function own.stepLightOff(hit)
    if hit._light ~= nil then call(hit._light, "Hide") end
end

-- Every band region CLEARED and hidden (rule 2): the columns the player turned off,
-- the rows the pane has no room for, and the whole band outside state (c). `keepHits`: a
-- fill that places the step presses again leaves them standing, so a repaint takes no hover
-- from under the pointer; the fill hides what it does not place (own.placeSteps).
local function clearBand(detail, keepHits)
    clearLabel(detail.bandTitle)
    call(detail.bandTitle, "Hide")
    call(detail.bandFrame.well, "Hide")
    for _, token in ipairs(UI.SHOPPING_COLUMNS) do
        clearLabel(detail.bandHead[token])
        call(detail.bandHead[token], "Hide")
    end
    for index = 1, UI.SHOPPING_LISTING_ROWS do
        local row = detail.band[index]
        if row ~= nil then
            for _, token in ipairs(UI.SHOPPING_COLUMNS) do
                local kind = COLS.kind[token]
                if kind == "money" then
                    clearMoney(row[token])
                elseif kind == "number" then
                    clearNumber(row[token])
                else
                    clearLabel(row[token])
                end
                call(row[token], "Hide")
            end
            clearLabel(row.mark)
            call(row.mark, "Hide")
            if row.hit ~= nil and not keepHits then
                row.hit._step = nil
                call(row.hit, "Hide")
            end
        end
    end
end

-- The step presses over the band's first `count` rows of `band` (the ladder's steps; any
-- other row has none), and every other press hidden and emptied.
function own.placeSteps(detail, band, count, top)
    local frame, inset = detail.bandHost, own.bandInset(detail)
    for index = 1, UI.SHOPPING_LISTING_ROWS do
        local hit = detail.band[index] and detail.band[index].hit or nil
        local step = index <= count and band[index] or nil
        if hit ~= nil and type(step) == "table" and step.step then
            hit._step = step
            call(hit, "SetSize", math.max(1, (detail._bandInner or 0)), LAYOUT.BAND_ROW_HEIGHT)
            pin(hit, "TOPLEFT", frame, "TOPLEFT", inset,
                -(top + LAYOUT.BAND_HEAD_HEIGHT + (index - 1) * LAYOUT.BAND_ROW_HEIGHT))
            own.armStep(hit, step)
            call(hit, "Show")
        elseif hit ~= nil then
            hit._step = nil
            call(hit, "Hide")
        end
    end
end

-- The band's heads and cells placed for the fitted columns and rows, then filled.
local function fillBand(detail)
    clearBand(detail, true)
    local rows = detail._bandRows or 0
    if not detail._bandLive or rows <= 0 then
        own.placeSteps(detail, {}, 0, 0)
        return own.standPaneWell(detail)
    end
    local band = own.bandEntries()
    local frame = detail.bandHost
    local capCopper = detail._capCopper
    local gap = themeSpace("sm", 4) + (detail._bandSpread or 0)
    local x = own.bandInset(detail)
    local title = detail._bandTitleHeight or 0
    if title > 0 and type(detail.bandTitle) == "table" then
        setResolver(detail.bandTitle, own.bandTitle)
        call(detail.bandTitle, "Show")
    end
    -- The well under the caption, as tall as its heads and the rows the pane fits.
    local well = detail.bandFrame.well
    if well ~= nil then
        if well._shopTitle ~= title then
            well._shopTitle = title
            call(well, "ClearAllPoints")
            call(well, "SetPoint", "TOPLEFT", detail.bandFrame, "TOPLEFT", 0, -title)
            call(well, "SetPoint", "TOPRIGHT", detail.bandFrame, "TOPRIGHT", 0, -title)
        end
        local tall = (detail.bandFrame._shopHeight or 0) - title
        if well._shopTall ~= tall then
            well._shopTall = tall
            call(well, "SetHeight", math.max(1, tall))
        end
        call(well, "Show")
    end
    local top = well ~= nil and 0 or title
    for _, token in ipairs(detail._bandColumns or {}) do
        local width = own.bandColumnWidth(detail, token)
        local head = detail.bandHead[token]
        if head ~= nil then
            setResolver(head, COLS.text[token])
            call(head, "SetWidth", width)
            pin(head, "TOPLEFT", frame, "TOPLEFT", x, -(top + 2))
            call(head, "Show")
        end
        for index = 1, math.min(rows, #band) do
            local cell = detail.band[index] and detail.band[index][token] or nil
            if cell ~= nil then
                call(cell, "SetWidth", width)
                pin(cell, "TOPLEFT", frame, "TOPLEFT", x,
                    -(top + LAYOUT.BAND_HEAD_HEIGHT + (index - 1) * LAYOUT.BAND_ROW_HEIGHT + 3))
                if token == "mark" then
                    own.paintMark(cell, band[index])
                else
                    paintCell(cell, token, band[index], capCopper)
                end
                call(cell, "Show")
            end
        end
        x = x + width + gap
    end
    -- Each step of the ladder is a press over its row: it picks the step, or says why not.
    own.placeSteps(detail, band, math.min(rows, #band), top)
    return true
end

-- The gap the detail stack keeps before the bar: its own (nil), or the room the compact
-- pane leaves under the item's rows, which holds the bar at the pane's foot.
function own.barGap(detail, gap)
    local spec = detail._barSpec
    if type(spec) == "table" then spec.gap = gap end
end

-- The gap before each group of the pane (the editor, the plan's cap, the offers, the
-- outcome): the stack reads these specs again on every reflow.
function own.groupGaps(detail, gap)
    for _, name in ipairs({ "_editSpec", "_capSpec", "_bandSpec", "_outcomeSpec",
        "_wellSpec" }) do
        local spec = detail[name]
        if type(spec) == "table" then spec.gap = gap end
    end
    detail._groupGap = gap
end

-- The auction house's pane and the separate window on Retail and WoW Forever (`pane`) stand
-- the bar's line on a row of its own over the press row wherever the presses that stand beside
-- Buy next under the line (Skip or Don't buy, and Search this item) share that row with it
-- (UI.ActionBar's SetContextRow): the line then keeps its unit price and "each" in every state,
-- and the bar is no taller for it. A stop's answer in the secondary slot is no part of the test: beside it the line
-- already stands on its own row and Search this item under the answer, as before.
-- Elsewhere the bar keeps its own choice.
function own.standBarLine(detail, pane)
    local bar = detail.bar
    if type(bar) ~= "table" or type(bar.SetContextRow) ~= "function" then return end
    local set = nil
    if pane then
        set = detail._lineSet
        if set == nil then
            set = { tertiaries = { { detail.skip, detail.dontBuy }, { detail.searchAgain } } }
            detail._lineSet = set
        end
    end
    bar:SetContextRow(set)
end

-- Every gap of the pane, the groups' and its rows', closed to a hair.
function own.hairGaps(detail)
    local hair = themeSpace("xs", 2)
    own.groupGaps(detail, hair)
    detail._gap = hair
end

-- The bar's snug form (`snug`) stands its line beside its presses. In the auction house's
-- pane (`ahPane`) a line standing on a row of its own keeps that row: the bar closes up only
-- where its line already stands beside them. Answers whether the form changed.
function own.closeBar(bar, snug, ahPane)
    if snug and ahPane and call(bar, "IsSnug") ~= true and call(bar, "IsContextUp") == true then
        snug = false
    end
    return call(bar, "SetSnug", snug) == true
end

-- The window's two surfaces at the pane's width, their fill stood down: the card shown
-- while it holds a row with height, the listings' well while the pane shows a task (and
-- then always placed, so its gap is counted before the layout fills it).
function own.fitSurfaces(detail)
    local card, well = detail.card, detail.well
    if card == nil and well == nil then return end
    -- The width the pane's own pass hands its measured children, so the two never differ.
    local width = tonumber(detail:Width()) or detail._shopColumn
    if card ~= nil then
        card._shopFill = nil
        if width ~= nil then card:SetTextWidth(width) end
        setShown(card, (card:ContentHeight() or 0) > 0)
    end
    if well ~= nil then
        local task = shownFlag(detail.item)
        if width ~= nil then well:SetTextWidth(width) end
        -- The narrow window's empty well stands down, so the list above takes its room
        -- (own.wellBack brings it back with what the list leaves).
        well._shopFill = nil
        local yielded = task and detail._wellYields == true and (well:ContentHeight() or 0) <= 0
        detail._wellYielded = yielded or nil
        well._shopFill = (task and not yielded) and 1 or nil
        setShown(well, task and not yielded)
    end
end

-- The listings' well held `room` taller than its rows, so it meets the bar at the
-- pane's foot. Answers whether the pane has one to hold.
function own.fillWell(detail, room)
    local well = detail.well
    if well == nil or not shownFlag(well) then return false end
    well._shopFill = math.max(1, well._shopNatural or 0) + math.max(0, room)
    return true
end

-- Whether the view stands in the auction house's own frame (UI/AHPane.lua), asked of the
-- dock it was built on at every layout: one content tree serves every mount. The Watch
-- tab keeps its own layout there.
function own.inPane(view)
    return view.dock == true and view.kind ~= "watch" and call(view.host, "Mode") == "pane"
end

-- The Watch tab in the auction house's own frame: its list's width (own.watchListWidth), its
-- strip (own.layoutWatchStrip) and its idle view, the column's well, are the pane's.
function own.watchInPane(view)
    return view.dock == true and view.kind == "watch" and call(view.host, "Mode") == "pane"
end

-- The watch list takes every unit the item's pane can spare above the width the companion
-- draws that pane at: a piece of gear named with its variant is the longest name a row holds.
function own.watchListWidth(width, gap)
    return math.max(UI.SHOPPING_LIST_MIN_WIDTH, math.min(UI.SHOPPING_LIST_MAX_WIDTH,
        width - gap - UI.SHOPPING_COMPACT_WIDTH))
end

-- THE WATCH LIST'S SECOND LINE, in the auction house's pane alone: where a variant's whole
-- name is wider than the names' column can get, every row takes a line under its cells and
-- a variant's suffix stands there whole (Shopping.lua's bindItem). The line follows what the
-- list holds, never the words its rows say now nor a column the list dropped for them
-- (own.watchNamesRoom).
function own.fitWatchSubline(view, pane)
    local list = view.list
    if type(list) ~= "table" or type(list.SetSubline) ~= "function" then return end
    local want = pane == true and own.watchNamesFold(view)
    if (call(list, "HasSubline") == true) ~= want then list:SetSubline(want) end
end

-- THE SHOPPING LIST'S SECOND LINE, in the auction house's pane on WoW Forever, as Watch's: where
-- a whole name is wider than the room its name column is sure of (own.shopNamesRoom),
-- every row takes a line under its cells and the version's words stand there whole (Shopping.lua's
-- bindItem). Once it stands it holds until the view is shown again or resized (own.resetRooms), so
-- a search answering or a status word changing never moves a row.
function own.fitShopSubline(view, pane)
    local list = view.list
    if type(list) ~= "table" or type(list.SetSubline) ~= "function" then return end
    local want, changed = false, false
    if pane == true and own.versionLines() then want, changed = own.shopNamesFold(view) end
    if want then
        view._sublineHeld = true
    elseif pane == true and view._sublineHeld then
        want = true
    end
    if (call(list, "HasSubline") == true) ~= want then
        list:SetSubline(want)
    elseif want and changed then
        list:Refresh()
    end
end

-- The least the names' column gets at the list's width, read from the declaration alone: the set
-- own.fitNames chose (whose item floor the list keeps by dropping a column), every other column
-- at its ceiling, so no status word or count the rows say now moves it.
own.shopLeastSets = setmetatable({}, { __mode = "k" })

function own.shopNamesRoom(view)
    local list = view.list
    local width = tonumber(call(list, "LaidWidth")) or tonumber(call(list, "GetWidth"))
    if width == nil or width <= 0 or type(UI.ListDeclaredWidth) ~= "function" then return nil end
    local set = view._columns or own.baseColumns(view.provider)
    local least = own.shopLeastSets[set]
    if least == nil then
        least = {}
        for index, column in ipairs(set) do
            if column.key == "status" or column.key == "qty" then
                local copy = {}
                for key, value in pairs(column) do copy[key] = value end
                copy.sample, copy.floorSample = nil, nil
                copy.width = column.maxWidth or column.width
                column = copy
            end
            least[index] = column
        end
        own.shopLeastSets[set] = least
    end
    local floor = UI.SHOPPING_LIST_ITEM_MIN_WIDTH
    for _, column in ipairs(least) do
        if column.key == "item" then floor = tonumber(column.minWidth) or floor end
    end
    local ok, whole = pcall(UI.ListDeclaredWidth, least)
    if not ok or tonumber(whole) == nil then return nil end
    return math.max(floor, width - whole + floor)
end

-- A name added after the pane opened cannot widen the list under the pointer. One the names'
-- column holds whole as laid (`laid`) keeps its one line; a longer one is cut where `room`, the
-- least that column gets, holds its head.
local function splitPlainName(probe, name, room, laid)
    probe:SetUntrusted(name)
    if textWidth(probe) <= math.max(room, laid) then return false end
    local cut
    for space in name:gmatch("()%s+") do
        probe:SetUntrusted(name:sub(1, space - 1))
        if textWidth(probe) > room then break end
        cut = space
    end
    if not cut then return false end
    return { head = name:sub(1, cut - 1), below = name:sub(cut + 1) }
end

function own.shopNamesFold(view)
    local list, provider = view.list, view.provider
    local rows = type(provider) == "table" and provider.rows or nil
    if type(rows) ~= "table" or #rows == 0 then return false end
    local row = call(list, "RowAt", 1)
    local cell = type(row) == "table" and type(row.cells) == "table" and row.cells.item or nil
    local width = own.shopNamesRoom(view)
    local probe = own.nameProbe(view)
    if width == nil or width <= 0 or not probe then return false end
    local inset = tonumber(call(cell, "NameInset")) or themeRow(nil, 20)
    local room = width - inset
    local laid = (tonumber(call(list, "ColumnWidth", "item")) or 0) - inset
    local uids = {}
    for index, task in ipairs(rows) do uids[index] = tostring(task.taskUid) end
    local lines = table.concat(uids, "\1")
    local changed = view._foldRoom ~= room or not view._nameFolds
    if changed then
        view._foldRoom, view._nameFolds, view._foldLaid = room, {}, laid
    elseif lines ~= view._foldLines and laid < (view._foldLaid or laid) then
        -- A line added or removed narrowed the names' column under the widest it was laid since
        -- the names were read (`_foldLaid`): a name read as fitting is read again, and a folded
        -- one stays folded. A count or a status changing alone re-reads nothing.
        for itemId, split in pairs(view._nameFolds) do
            if split == false then view._nameFolds[itemId] = nil end
        end
        view._foldLaid = laid
    end
    view._foldLaid = math.max(view._foldLaid or laid, laid)
    view._foldLines = lines
    provider.nameFolds = view._nameFolds
    local folds = false
    for index, task in ipairs(rows) do
        local suffix, itemId = tonumber(task.suffix), provider.itemIds[index]
        if itemId ~= nil and (suffix == nil or suffix == 0) and view._openingNames
            and not view._openingNames[itemId] then
            local split = provider.nameFolds[itemId]
            if split == nil then
                -- BindItem draws a trusted string. Saved names must stay on the normal SetItem path.
                local name = ask("AHSearchItemName", itemId)
                split = type(name) == "string" and splitPlainName(probe, name, room, laid) or false
                provider.nameFolds[itemId] = split
                if split then changed = true end
            end
            if split then folds = true end
        elseif not folds and suffix ~= nil and suffix > 0 and itemId ~= nil then
            local name, _, tail = ask("ItemVersionName", itemId, suffix)
            if type(name) == "string" and tail ~= nil then
                probe:SetUntrusted(name)
                folds = textWidth(probe) > room
            end
        end
    end
    clearLabel(probe)
    return folds, changed
end

-- The least the names' column can get at the list's width: every column standing, each
-- figure column as wide as what the list's items draw (the max price spaced), Status at its
-- ceiling; never under the column's own floor, which the list keeps by dropping a column.
-- Read from the declaration (UI.ListDeclaredWidth), never from the columns as laid.
function own.watchNamesRoom(list, provider)
    local width = tonumber(call(list, "LaidWidth")) or tonumber(call(list, "GetWidth"))
    if width == nil or width <= 0 or type(UI.ListDeclaredWidth) ~= "function" then return nil end
    if own.watchLeastColumns == nil then
        local columns = {}
        for index, column in ipairs(own.baseColumns(provider)) do
            if column.key == "status" then
                local copy = {}
                for key, value in pairs(column) do copy[key] = value end
                copy.sample, copy.width = nil, UI.SHOPPING_LIST_STATUS_MAX_WIDTH
                column = copy
            end
            columns[index] = column
        end
        own.watchLeastColumns = columns
    end
    local ok, whole = pcall(UI.ListDeclaredWidth, own.watchLeastColumns)
    if not ok or tonumber(whole) == nil then return nil end
    local floor = UI.SHOPPING_LIST_ITEM_MIN_WIDTH
    return math.max(floor, width - whole + floor)
end

-- On Retail and WoW Forever, the list's width that holds whole every name it held when the
-- view came into sight, beside the quantity and status columns (Max price gives way first):
-- measured at the first layout in sight, again once the list goes from no rows to some or a
-- name that stood as its id resolves (own.nameHeard), and kept until the view is shown again;
-- it never narrows meanwhile, so a line added, picked or removed moves nothing under the
-- pointer. 0 while out of sight or with no named line.
function own.namesNeed(view)
    local kept = view._namesWidth
    local rows = type(view.provider) == "table" and view.provider.rows or nil
    local arrived = view._namesEmpty and type(rows) == "table" and #rows > 0
    if kept ~= nil and not arrived and not view._namesAgain then return kept end
    if not viewIsVisible(view) then return kept or 0 end
    view._namesAgain = nil
    view._namesWidth = math.max(kept or 0, own.measureNames(view))
    return view._namesWidth
end

-- A name that stood as its id has resolved (GET_ITEM_INFO_RECEIVED, which the client sends
-- only for an item it had not cached): a view listing that item measures its kept width
-- again at its next layout.
function own.nameHeard(itemId)
    if itemId == nil then return end
    for _, view in ipairs(views) do
        local unread = view._namesUnread
        local listed = type(view.provider) == "table" and type(view.provider.itemSet) == "table"
            and view.provider.itemSet[itemId]
        if (type(unread) == "table" and unread[itemId]) or listed then
            if type(unread) == "table" then unread[itemId] = nil end
            view._namesAgain = true
        end
    end
end

-- The view's measuring label for names: never shown, and anchored so it holds a rectangle.
function own.nameProbe(view)
    if view.nameProbe == nil then
        view.nameProbe = UI.Label(view.root, { font = "body" }) or false
        if view.nameProbe then pin(view.nameProbe, "TOPLEFT", view.root, "TOPLEFT", 0, 0) end
        call(view.nameProbe, "Hide")
    end
    return view.nameProbe
end

function own.measureNames(view)
    local list, provider = view.list, view.provider
    view._nameFolds = nil
    local rows = type(provider) == "table" and provider.rows or nil
    view._namesEmpty = type(rows) ~= "table" or #rows == 0
    view._namesUnread = nil
    if type(rows) ~= "table" or #rows == 0 or type(provider.columns) ~= "table"
        or type(UI.ListDeclaredWidth) ~= "function" then
        return 0
    end
    local whole = own.declaredWithout(own.baseColumns(provider), "cap")
    if whole == nil then return 0 end
    view._namesRest = whole - UI.SHOPPING_LIST_ITEM_MIN_WIDTH
    local opening = (view._namesWidth or 0) == 0 and own.inPane(view) and own.versionLines()
    if opening then view._openingNames = {} end
    local probe = own.nameProbe(view)
    if not probe then return 0 end
    local widest = 0
    for index in ipairs(rows) do
        local itemId = provider.itemIds and provider.itemIds[index]
        if itemId ~= nil and (opening or not view._openingNames or view._openingNames[itemId]) then
            if opening then view._openingNames[itemId] = true end
            local name = own.itemName(itemId)
            if name == "#" .. tostring(itemId) then
                view._namesUnread = view._namesUnread or {}
                view._namesUnread[itemId] = true
            end
            probe:SetUntrusted(name)
            widest = math.max(widest, textWidth(probe))
        end
    end
    clearLabel(probe)
    if widest <= 0 then return 0 end
    local row = call(list, "RowAt", 1)
    local cell = type(row) == "table" and type(row.cells) == "table" and row.cells.item or nil
    local inset = tonumber(call(cell, "NameInset")) or themeRow(nil, 20)
    return math.ceil(whole - UI.SHOPPING_LIST_ITEM_MIN_WIDTH + inset + widest)
end

-- The column set a provider was built with, before any floor this file raised (own.fitNames).
own.columnBases = setmetatable({}, { __mode = "k" })

function own.baseColumns(provider)
    local base = own.columnBases[provider]
    if base == nil then
        base = provider.columns
        own.columnBases[provider] = base
    end
    return base
end

-- The width `columns` declare with the column `key` left out, or nil (UI.ListDeclaredWidth).
function own.declaredWithout(columns, key)
    if type(UI.ListDeclaredWidth) ~= "function" then return nil end
    local kept = {}
    for _, column in ipairs(columns) do
        if column.key ~= key then kept[#kept + 1] = column end
    end
    local ok, whole = pcall(UI.ListDeclaredWidth, kept)
    return ok and tonumber(whole) or nil
end

-- `base` with the item column's floor raised to `need`, never past `most`; `base` itself
-- where that is no more than the floor it declares. One set a floor, kept.
own.floorSets = setmetatable({}, { __mode = "k" })

function own.floorColumns(base, need, most)
    local floor = math.min(math.ceil(need), math.floor(most))
    if floor <= UI.SHOPPING_LIST_ITEM_MIN_WIDTH then return base end
    local sets = own.floorSets[base]
    if sets == nil then
        sets = {}
        own.floorSets[base] = sets
    end
    if sets[floor] == nil then
        local copy = {}
        for index, column in ipairs(base) do
            if column.key == "item" then
                local raised = {}
                for key, value in pairs(column) do raised[key] = value end
                raised.minWidth = floor
                column = raised
            end
            copy[index] = column
        end
        sets[floor] = copy
    end
    return sets[floor]
end

-- The widest name Watch's rows draw on their first line (a variant's head where the list
-- folds its suffix under it), with the cell's inset: 0 with none.
function own.watchHeadsNeed(view)
    local list, provider = view.list, view.provider
    local rows = type(provider) == "table" and provider.rows or nil
    if type(rows) ~= "table" or #rows == 0 then return 0 end
    local probe = own.nameProbe(view)
    if not probe then return 0 end
    local folded = call(list, "HasSubline") == true
    local widest = 0
    for index, task in ipairs(rows) do
        local itemId, suffix = provider.itemIds[index], tonumber(task.suffix)
        if itemId ~= nil then
            local name = nil
            if suffix ~= nil and suffix > 0 then
                local got, _, tail = ask("ItemVersionName", itemId, suffix)
                if type(got) == "string" and got ~= "" then
                    name = (folded and tail ~= nil) and got:sub(1, #got - #tail) or got
                end
            end
            probe:SetUntrusted(name or own.itemName(itemId))
            widest = math.max(widest, textWidth(probe))
        end
    end
    clearLabel(probe)
    if widest <= 0 then return 0 end
    local row = call(list, "RowAt", 1)
    local cell = type(row) == "table" and type(row.cells) == "table" and row.cells.item or nil
    return (tonumber(call(cell, "NameInset")) or themeRow(nil, 20)) + widest
end

-- ON RETAIL AND WOW FOREVER A LIST'S NAMES KEEP THEIR ROOM BEFORE THE COLUMN THAT GIVES WAY
-- FOR THEM: Shopping's Max price, where the list cannot grow for the names it held when it came
-- into sight (own.namesNeed), and Watch's quantity in the auction house's pane, under the names
-- its rows draw. The item column's floor is what the names need, never more than the list leaves
-- it beside the columns that stay, so nothing else gives way; elsewhere the declared set.
function own.fitNames(view, listWidth, wide, watchPane)
    local provider, list = view.provider, view.list
    if type(provider) ~= "table" or type(list) ~= "table" or type(provider.columns) ~= "table" then
        return
    end
    local base = own.baseColumns(provider)
    local set = base
    if view.kind == "watch" then
        local need = (watchPane and own.updatedClient()) and own.watchHeadsNeed(view) or 0
        local whole = need > 0 and own.declaredWithout(base, "qty") or nil
        if whole ~= nil then
            set = own.floorColumns(base, need,
                listWidth - whole + UI.SHOPPING_LIST_ITEM_MIN_WIDTH)
        end
    elseif wide then
        local need, rest = view._namesWidth, view._namesRest
        if need ~= nil and need > 0 and rest ~= nil then
            set = own.floorColumns(base, need - rest, listWidth - rest)
        end
    end
    view._columns = set
    if provider.columns ~= set then
        provider.columns = set
        pcall(list.SetProvider, list, provider)
    end
end

function own.watchNamesFold(view)
    local list, provider = view.list, view.provider
    local rows = type(provider) == "table" and provider.rows or nil
    if type(rows) ~= "table" or #rows == 0 then return false end
    local row = call(list, "RowAt", 1)
    local cell = type(row) == "table" and type(row.cells) == "table" and row.cells.item or nil
    local inset = tonumber(call(cell, "NameInset")) or themeRow(nil, 20)
    local room = own.watchNamesRoom(list, provider)
    if room == nil then return false end
    room = room - inset
    local probe = own.nameProbe(view)
    if not probe then return false end
    local folds = false
    for index, task in ipairs(rows) do
        local suffix, itemId = tonumber(task.suffix), provider.itemIds[index]
        if not folds and suffix ~= nil and suffix > 0 and itemId ~= nil then
            local name, _, tail = ask("ItemVersionName", itemId, suffix)
            if type(name) == "string" and tail ~= nil then
                probe:SetUntrusted(name)
                folds = textWidth(probe) > room
            end
        end
    end
    clearLabel(probe)
    return folds
end

-- Watch's strip in the pane: its sentence at the column's foot, centred on the action bar's
-- press row beside it (the tab's press is in its header), taller where the sentence folds;
-- no height at all while it says nothing. Answers the strip's height.
function own.layoutWatchStrip(view, width, barWidth)
    local strip = view.runStrip
    local progress = strip.progress
    call(strip.bar, "Hide")
    if textWidth(progress.text) <= 0 then
        strip._shopHeight = 0
        return 0
    end
    local press = view.press
    if type(UI.ActionBarRowHeight) == "function" and barWidth ~= nil then
        press = tonumber(UI.ActionBarRowHeight(barWidth)) or press
    end
    local foot = tonumber(call(view.detail and view.detail.bar, "Foot")) or 0
    call(progress, "SetWidth", width)
    progress:SetTextWidth(width)
    local lines = math.ceil(math.max(LAYOUT.STRIP_LINE_HEIGHT, progress:ContentHeight() or 0))
    pin(progress, "TOPLEFT", strip, "TOPLEFT", 0, -math.max(0, math.floor((press - lines) / 2)))
    local height = math.max(press, lines) + foot
    strip._shopHeight = height
    return height
end

-- THE PANE'S LISTINGS WELL is the band's own: it takes the room the item's rows leave,
-- down to the rows over the bar, holding the listings, the line's lone sentence centred
-- (own.wellPrompt), or nothing. Answers whether it took the room.
function own.fillPaneWell(view, detail, room)
    local band = detail.bandFrame
    if band == nil or not own.inPane(view) or not shownFlag(detail.item) then return false end
    -- A pane over by no more than the gap before the bar closes that gap: the well keeps
    -- its rows and the bar its foot.
    if room < 0 then own.barGap(detail, math.max(0, (tonumber(detail._gap) or 0) + room)) end
    room = math.max(0, room)
    local natural = shownFlag(band) and (band._shopHeight or 0) or 0
    if natural > 0 then
        band._shopHeight = natural + room
    else
        -- Shown now, so the stack's gap before it comes out of the room.
        local spec = detail._bandSpec
        local gap = tonumber(spec and spec.gap) or tonumber(detail._gap) or themeSpace("sm", 4)
        if room - gap < LAYOUT.LINE_HEIGHT then return false end
        band._shopHeight = room - gap
        setShown(band, true)
    end
    detail._paneWell = true
    return true
end

-- The kit's state a listings well says a lone sentence in, centred: the window's own, or
-- in the pane one on the band's well, made at its first use there. `paneOnly` answers the
-- pane's alone; nil on any other mount.
function own.wellPrompt(view, paneOnly)
    local detail = view.detail
    if not paneOnly and detail.prompt ~= nil then return detail.prompt end
    if not own.inPane(view) then return nil end
    if detail.panePrompt ~= nil then return detail.panePrompt end
    local well = detail.bandFrame and detail.bandFrame.well
    if well == nil then return nil end
    local prompt = UI.StateView(well, { placement = "center", inset = themeSpace("xs", 2),
        point = { { "TOPLEFT", well, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", well, "BOTTOMRIGHT", 0, 0 } } })
    if prompt == nil then return nil end
    call(prompt, "Hide")
    call(prompt.nextStep, "Hide")
    detail.panePrompt = prompt
    detail._shopRegions[#detail._shopRegions + 1] = prompt
    return prompt
end

-- The pane's lone sentence holds the band's well open at the sentence's own height
-- before the layout gives it the room.
function own.standPanePrompt(view, detail)
    local prompt = detail.panePrompt
    if prompt == nil or detail._bandLive or not shownFlag(prompt) or not own.inPane(view) then
        return
    end
    local need = math.max(LAYOUT.LINE_HEIGHT, UI.TextHeight(prompt.because, 0))
        + 2 * themeSpace("xs", 2)
    detail.bandFrame._shopHeight = math.ceil(need)
    setShown(detail.bandFrame, true)
end

-- The band's well with no listing in it, at the height the layout gave the band: drawn
-- only round the line's lone sentence. Where the bar says what there is to say, the band
-- keeps the room and draws nothing, so the rows under it keep their places.
function own.standPaneWell(detail)
    local band = detail.bandFrame
    local well = band and band.well
    if not detail._paneWell or well == nil or not shownFlag(band) then return false end
    if not shownFlag(detail.panePrompt) then return false end
    if well._shopTitle ~= 0 then
        well._shopTitle = 0
        call(well, "ClearAllPoints")
        call(well, "SetPoint", "TOPLEFT", band, "TOPLEFT", 0, 0)
        call(well, "SetPoint", "TOPRIGHT", band, "TOPRIGHT", 0, 0)
    end
    local tall = band._shopHeight or 0
    if well._shopTall ~= tall then
        well._shopTall = tall
        call(well, "SetHeight", math.max(1, tall))
    end
    call(well, "Show")
    return false
end

-- THE QUOTE LINE'S ROOM in the auction house's pane on Retail and WoW Forever: while a line
-- is picked, the spacer under the quote line stands what the line leaves of the room its
-- longest sentence takes, so the listings well over it holds one height through a purchase.
function own.holdQuoteRoom(detail)
    local spacer, spec = detail.quoteRoom, detail._quoteRoomSpec
    if spacer == nil or spec == nil then return end
    local room = 0
    if detail._inPane and shownFlag(detail.item) and not detail._quoteGiven then
        room = own.quoteRoom(detail)
    end
    local line = shownFlag(detail.quoteLine) and (detail.quoteLine:ContentHeight() or 0) or 0
    if line > 0 then
        spec.gap, spec.height = 0, room - line
    else
        spec.gap, spec.height = nil, room
    end
    setShown(spacer, spec.height > 0)
end

-- THE VISIT'S ROOMS in the auction house's pane on Retail and WoW Forever: the quote line's
-- room, then the bar's own row for its line and its room between rows (its snug form, which
-- keeps the state line a search or a wait is said on). Where a state laid out with no purchase
-- on its way would cost the item's rows a line or a press for them, they give way in that
-- order, each only where the state leaves it empty and before the visit's first purchase, so
-- a purchase, the walk after it and every pick after that keep the quote line and the bar where
-- they stood; the bar's only while its line holds no figures. What gave way stays given until
-- the view leaves the screen or the pane changes size.
own.ROOM_QUOTE, own.ROOM_SNUG = 1, 2

function own.roomLevel(view)
    return view._roomLevel or 0
end

-- `kept`: the separate window's plan (what its header gave way) stands, the visit's own.
function own.resetRooms(view, kept)
    view._roomLevel, view._roomsHeld, view._sublineHeld = nil, nil, nil
    if not kept then view._compactPlan, view._rowsAsked, view._roomsGiven = nil, nil, nil end
    if type(view.detail) == "table" then view.detail._quoteGiven = nil end
end

-- Whether a purchase stands on the pane or is on its way: its quote, or a press past Buy next.
function own.purchaseOn(detail)
    if shownFlag(detail.quoteLine) then return true end
    for _, press in ipairs({ detail.buy, detail.buyCommodity }) do
        local phase, stage = call(press, "Phase"), call(press, "Stage")
        if phase == "pending" or phase == "review" or phase == "blizzard_confirm"
            or (type(stage) == "number" and stage > 1) then
            return true
        end
    end
    return false
end

-- Whether the bar's line holds a press's figures beside its item.
function own.lineFigures(bar)
    for _, region in ipairs({ bar.contextQty, bar.contextUnit, bar.contextTotal }) do
        if shownFlag(region) then return true end
    end
    return false
end

-- The next room given back, where the state leaves it empty. Answers whether one was.
function own.raiseRooms(view, detail, bar)
    if own.purchaseOn(detail) then
        view._roomsHeld = true
        return false
    end
    if view._roomsHeld then return false end
    local level = own.roomLevel(view) + 1
    if level > own.ROOM_SNUG then return false end
    if level == own.ROOM_SNUG and own.lineFigures(bar) then return false end
    view._roomLevel = level
    detail._quoteGiven = true
    if level == own.ROOM_SNUG then
        call(bar, "SetKeepLine", true, true)
        call(bar, "SetSnug", true)
    end
    return true
end

-- The quote line's sentences at the figures of a large purchase, for the room it keeps; the
-- sentence with no countdown only on a client that cannot say how long a quote stands.
own.QUOTE_WORDS = {
    function() return TEXT.quoteServer(999, 99999999, 30) end,
    function() return TEXT.quoteRanOut(999, 99999999) end,
    function() return TEXT.quoteEstimate(999, 99999999) end,
}
own.QUOTE_NO_CLOCK = function() return TEXT.quoteServer(999, 99999999, nil) end

-- The height the quote line's longest sentence takes at the pane's width, measured once a
-- width.
function own.quoteRoom(detail)
    local probe = detail.quoteProbe
    local width = tonumber(call(detail, "Width")) or detail._shopColumn
    if probe == nil or width == nil then return 0 end
    width = width - 2 * (tonumber(detail._padding) or 0)
    if width <= 0 then return 0 end
    if detail._quoteRoomWidth ~= width then
        probe:SetTextWidth(width)
        local most = 0
        local house = rawget(_G, "C_AuctionHouse")
        local clock = type(house) == "table" and type(house.GetQuoteDurationRemaining) == "function"
        for index = 1, #own.QUOTE_WORDS + 1 do
            local words = own.QUOTE_WORDS[index] or (not clock and own.QUOTE_NO_CLOCK) or nil
            if words ~= nil then
                probe:SetResolver(words)
                most = math.max(most, probe:ContentHeight() or 0)
            end
        end
        probe:Clear()
        detail._quoteRoomWidth, detail._quoteRoomHeight = width, math.ceil(most)
    end
    return detail._quoteRoomHeight
end

-- The detail pane's content height with its fill and the bar's room stood down: what
-- it SHOWS.
local function measureDetail(detail)
    own.holdQuoteRoom(detail)
    setShown(detail.spacer, false)
    own.barGap(detail, nil)
    own.fitSurfaces(detail)
    return detail:Reflow() or 0
end

-- The empty well own.fitSurfaces stood down, back where the pane's rows still end inside
-- `limit` with it. Answers the pane's height then, or nil where it stays down.
function own.wellBack(detail, limit)
    if not detail._wellYielded then return nil end
    detail._wellYields = nil
    local need = measureDetail(detail)
    if need <= limit then return need end
    detail._wellYields = true
    measureDetail(detail)
    return nil
end

-- The auction house's pane keeps the item's rows where every other state stands them:
-- what the ladder took comes back where `height` holds it, the list's own lines first (only
-- once the prose stands `whole`: the picker already names the list), then the group gaps at
-- the widest step (the bar closing up for them where it must, unless `held`: the visit's rooms
-- decide its form), and the listings well under them takes the rest. Answers what the pane
-- needs then.
function own.paneGiveBack(detail, bar, height, need, held, whole)
    local listed, also = detail._listNameLive == true, detail._alsoLive == true
    if whole ~= false and ((listed and not shownFlag(detail.listName))
        or (also and not shownFlag(detail.alsoOn))) then
        setShown(detail.listName, listed)
        setShown(detail.alsoOn, also)
        local now = measureDetail(detail)
        if now > height then
            own.hideListLines(detail)
            now = measureDetail(detail)
        end
        need = now
    end
    local was = detail._groupGap or themeSpace("sm", 4)
    local snug = call(bar, "IsSnug") == true
    local tried = false
    for _, step in ipairs({ themeSpace("lg", 12), themeSpace("md", 8) }) do
        if step <= was then break end
        tried = true
        own.groupGaps(detail, step)
        local now = measureDetail(detail)
        if now > height and not snug and not held and own.closeBar(bar, true, true) then
            now = measureDetail(detail)
        end
        if now <= height then return now end
        if not snug then call(bar, "SetSnug", false) end
        own.groupGaps(detail, was)
    end
    return tried and measureDetail(detail) or need
end

-- Whether the bar holds a press: what the pane's foot is kept for, so the press stays
-- put as the rows above it come and go. A bar holding none (an unconfirmed attempt's
-- receipt and warning) is one more row of the item it describes.
function own.barHoldsPress(bar)
    if type(call(bar, "Primary")) == "table" or type(call(bar, "Secondary")) == "table" then
        return true
    end
    local tertiaries = call(bar, "Tertiaries")
    return type(tertiaries) == "table" and #tertiaries > 0
end

-- "Nothing selected" is a short block at the pane's top, level with the list's header,
-- in both shapes; a `height` centres the block in that much room.
function own.fitIdle(detail, height)
    local spec = detail._stateSpec
    if type(spec) ~= "table" then return end
    local placement = height ~= nil and "center" or "top"
    -- Watch's view (own.paintWatchIdle) stands as tall as its words need, never shorter.
    local need = own.watchIdleNeed(detail, placement)
    spec.height = math.max(height or LAYOUT.STATE_HEIGHT, need or 0)
    if need ~= nil then
        call(detail.state, "SetHeight", spec.height)
        call(detail.state, "Layout")
    end
    if call(detail.state, "Placement") ~= placement then
        call(detail.state, "SetPlacement", placement)
    end
end

-- The room Watch's view in the idle pane needs at `placement`, its reason at its most
-- lines: measured in a room taller than any pane, then held to it. nil for any other view.
own.WATCH_IDLE_ROOM = 1000

function own.watchIdleNeed(detail, placement)
    local state = detail.state
    if not detail._watchIdle or type(state) ~= "table" then return nil end
    if call(state, "Placement") ~= placement then call(state, "SetPlacement", placement) end
    call(state, "SetHeight", own.WATCH_IDLE_ROOM)
    call(state, "Layout")
    local need = tonumber(call(state, "ContentHeight"))
    return need ~= nil and math.ceil(need) or nil
end

-- A watch item's own line at `width`: its words fold at it, and the row is as tall as they
-- fold to (two lines at most).
function own.layoutWatchLine(detail, width)
    local row = detail.watchLineRow
    if row == nil or row.hint == nil then return end
    pin(row.hint, "TOPLEFT", row, "TOPLEFT", 0, 0)
    call(row.hint, "SetWidth", math.max(1, width))
    row._shopHeight = (shownFlag(row) and textWidth(row.hint) > 0)
        and own.linesHeight(row.hint, 2) or 0
end

-- The "also on" line at the pane's width: its words fold at it, and the row is as
-- tall as they fold to (two lines at most).
function own.layoutAlsoOn(detail, width)
    local row = detail.alsoOn
    if row == nil or row.words == nil then return end
    call(row.words, "SetWidth", width)
    row._shopHeight = own.linesHeight(row.words, 2)
end

-- The list the line is on and the other lists it is on, taken down together on a
-- pane too short for them: the two lines a short pane gives up first. Answers
-- whether either was up.
function own.hideListLines(detail)
    local was = shownFlag(detail.listName) or shownFlag(detail.alsoOn)
    setShown(detail.listName, false)
    setShown(detail.alsoOn, false)
    return was
end

-- ── The compact mount's height, held for the visit ──────────────────────────

-- The dock's chrome around the surface (title, tab row, gaps, padding): measured off the
-- dock's fitted panel, else as AHDock.lua builds it.
own.DOCK_CHROME = 86

-- The room the screen leaves the surface inside the dock, or nil where the client
-- will not say how tall the screen is.
function own.screenRoom(view)
    local parent = _G.UIParent
    if type(parent) ~= "table" or type(parent.GetHeight) ~= "function" then return nil end
    local ok, screen = pcall(parent.GetHeight, parent)
    if not ok or type(screen) ~= "number" or screen <= 0 then return nil end
    local gap = tonumber(UI.DOCK_COMPANION_GAP) or 4
    return math.floor(screen - 2 * gap - (view.dockChrome or own.DOCK_CHROME))
end

-- A frame's left, right and bottom edges in UIParent's units, or nil where the client
-- will not say. READ ONLY: the frames read here are the dock's, the auction house's
-- and the minimap's, and each is asked for its edges and nothing else.
function own.edges(frame)
    if type(frame) ~= "table" then return nil end
    local left, right = call(frame, "GetLeft"), call(frame, "GetRight")
    local bottom = call(frame, "GetBottom")
    if type(left) ~= "number" or type(right) ~= "number" or type(bottom) ~= "number" then
        return nil
    end
    local scale, root = call(frame, "GetEffectiveScale"), call(_G.UIParent, "GetEffectiveScale")
    local ratio = 1
    if type(scale) == "number" and type(root) == "number" and root > 0 then
        ratio = scale / root
    end
    return left * ratio, right * ratio, bottom * ratio
end

-- The column the companion stands in, left and right in UIParent's units: where the
-- player dragged it, else where AHDock.lua's ladder puts a 380-wide companion beside
-- this house (UI.DockSide: a column on either side, or the overlap rung at the
-- screen's right edge). nil for a band above or below the house, or a house the
-- client cannot measure: there is no corner to keep clear of.
function own.dockColumn(view)
    local dock = view.host
    if type(dock) ~= "table" then return nil end
    -- The panel's real width: a tab row its compact width cannot hold widens the companion.
    local width = frameWidth(dock.panel, nil) or tonumber(UI.DOCK_COMPANION_WIDTH) or 380
    local gap = tonumber(UI.DOCK_COMPANION_GAP) or 4
    if call(dock, "Side") == "moved" then
        local left, right = own.edges(dock.panel)
        return left, right
    end
    local host = call(dock, "Host")
    if type(host) ~= "table" or type(UI.DockSide) ~= "function" then return nil end
    local ok, side = pcall(UI.DockSide, host, width)
    if not ok then return nil end
    local hostLeft, hostRight = own.edges(host)
    if side == "right" and hostRight ~= nil then
        return hostRight + gap, hostRight + gap + width
    elseif side == "left" and hostLeft ~= nil then
        return hostLeft - gap - width, hostLeft - gap
    elseif side == "clamp" then
        local screen = frameWidth(_G.UIParent, nil)
        if screen ~= nil then return screen - gap - width, screen - gap end
    end
    return nil
end

-- The lowest bottom edge the corner's residents reach in the column [left, right]:
-- the minimap cluster, or the minimap where the client publishes no cluster, and the
-- launcher on its ring (the ones AHDock.lua's overlap rung keeps clear of). nil where
-- none of them stands there.
function own.cornerBottom(left, right)
    local lowest = nil
    local function note(frame)
        if type(frame) ~= "table" or call(frame, "IsVisible") ~= true then return false end
        local l, r, b = own.edges(frame)
        if l == nil or r <= left or l >= right then return false end
        if lowest == nil or b < lowest then lowest = b end
        return true
    end
    if not note(_G.MinimapCluster) then note(_G.Minimap) end
    note(type(UI.LauncherFrame) == "function" and UI.LauncherFrame() or nil)
    return lowest
end

-- The room the dock can give: the screen's, and where the minimap stands in the dock's
-- column only what is under it. AHDock.lua starts the dock below the corner's residents
-- only when the whole dock fits under them (the dock never covers them).
function own.dockRoom(view)
    local room = own.screenRoom(view)
    if room == nil then return nil end
    local left, right = own.dockColumn(view)
    if left == nil then return room end
    local corner = own.cornerBottom(left, right)
    if corner == nil then return room end
    local gap = tonumber(UI.DOCK_COMPANION_GAP) or 4
    return math.min(room,
        math.floor(corner - 2 * gap - (view.dockChrome or own.DOCK_CHROME)))
end

-- The Shopping tab's header as the separate window holds it, built hidden on the Watch tab and
-- never shown, for a window that opens on Watch before the Shopping tab is built: its press
-- row and run press measure as the tab's own do. nil where it cannot be built.
function own.shoppingTwin(view)
    if view._shoppingTwin ~= nil then return view._shoppingTwin or nil end
    view._shoppingTwin = false
    local root = UI.Frame(view.root, {})
    if root == nil then return nil end
    call(root, "Hide")
    local twin = { container = {}, host = view.host, dock = true, kind = "shopping",
        mode = "compact", twin = true, root = root }
    twin.press = own.pressHeight(twin)
    if own.buildHeader(twin, root) == nil then return nil end
    buildRunStrip(twin, root)
    view._shoppingTwin = twin
    return twin
end

-- The chrome the Shopping tab's steady header takes over its list in the separate window at
-- `width` (layoutView's `chrome` with no run on), measured on its twin; 0 without one.
function own.twinChrome(view, width)
    local twin = own.shoppingTwin(view)
    if twin == nil or type(width) ~= "number" then return 0 end
    local height = own.layoutHeader(twin, width, 0, nil, true)
    local small = themeSpace("sm", 4)
    return height > 0 and (height + 2 * small) or small
end

-- What the compact mount declares: the tallest measured this visit, never under the
-- seeded budget, held under own.dockRoom. The slack goes to the list (layoutView), so a
-- selection moves neither the tabs nor the list's top; a taller state takes the squeeze
-- ladder (the band's rows, the add box and press row, the list's lines, the editor's
-- extras).
function own.noteCompactNeed(view, need, chrome, width)
    -- Seeded once, at the visit's first measurement: a header that later grows a line
    -- (a message, a question) is room the list gives up, not a reason to move the dock.
    local latched = view.compactLatch
    -- On Retail and WoW Forever the height is decided once, as the window opens, by the first
    -- tab measured, and the other tab holds it: no state after it resizes the window.
    local once = own.updatedClient()
    -- That height is the taller tab's: Watch opened first seeds it with the Shopping tab's
    -- steady header as well (own.twinChrome).
    if once and latched == nil and view.kind == "watch" then
        chrome = math.max(chrome, own.twinChrome(view, width))
    end
    if latched == nil or not once then
        latched = math.max(latched or math.ceil(chrome
            + listHeightFor(UI.SHOPPING_COMPACT_LIST_ROWS) + UI.SHOPPING_COMPACT_DETAIL_BUDGET), need)
        -- The dock's sibling tab (Shopping beside Watch) holds the same height for the visit,
        -- so the companion's foot stays where it is as the player goes between them.
        for _, other in ipairs(views) do
            if other ~= view and other.dock and other.compactLatch ~= nil then
                latched = once and other.compactLatch or math.max(latched, other.compactLatch)
            end
        end
    end
    view.compactLatch = latched
    local room = own.dockRoom(view)
    if room ~= nil and latched > room then
        latched = math.max(room, UI.SHOPPING_COMPACT_MIN_HEIGHT)
    end
    view.compactDeclared = latched
    return latched
end

-- The dock sizes its companion from this surface's own measurement.
function own.refitDock()
    local dock = type(UI.DockById) == "function" and UI.DockById("auction") or nil
    if dock == nil or type(dock.Selected) ~= "function" or type(dock.Refit) ~= "function" then
        return
    end
    -- Either tab this file builds: each holds a height of its own for the visit.
    local selected = dock:Selected()
    if selected == SECTION_ID or selected == "watch" then pcall(dock.Refit, dock) end
end

-- The dock's chrome as the dock drew it: its panel's height less the surface's.
function own.measureChrome(view, height)
    local panel = type(view.host) == "table" and view.host.panel or nil
    if type(panel) ~= "table" or type(panel.GetHeight) ~= "function" then return end
    local ok, panelHeight = pcall(panel.GetHeight, panel)
    if not ok or type(panelHeight) ~= "number" or panelHeight <= height then return end
    local chrome = panelHeight - height
    if chrome > 0 and chrome < 200 then view.dockChrome = math.ceil(chrome) end
end

-- Every row of the pane folded at `width`, the width of the column they stand in.
function own.layoutRows(detail, width)
    detail.listName:SetTextWidth(width)
    own.layoutAlsoOn(detail, width)
    detail.outcome:SetTextWidth(width)
    detail.quoteLine:SetTextWidth(width)
    layoutIdentity(detail, width)
    own.layoutEditor(detail, width)
    own.layoutDealBlock(detail, width)
    layoutCap(detail, width)
    layoutStockPresses(detail, width)
    fitColumns(detail, width)
    own.layoutWatchSwitches(detail)
end

-- The finder's results in the watch list's own rectangle while they show, the watch list
-- back in it when they do not: showing them moves nothing above or under the list.
function own.placeFinder(view, root, x, y, width, height)
    -- Deals' ticks stand in the list's rectangle in its place.
    local deals = own.placeDealTicks(view, root, x, y, width)
    local finder = view.finder
    local results = finder ~= nil and finder.list or nil
    if type(results) ~= "table" then
        if deals then setShown(view.list, false) end
        return
    end
    local visible = shownFlag(finder.box) and not deals
    if visible and view.foldedQuery then
        local query = view.foldedQuery
        view.foldedQuery = nil
        if not finder:Typed() then finder.box:SetQuery(query) end
    end
    local showing = visible and finder:Showing() == true
    if showing then placeList(results, root, x, y, width, height) end
    setShown(results, showing)
    setShown(view.list, not showing and not deals)
end

-- THE SURFACES ARE THE FIRST THING A SHORT PANE GIVES UP, after its gaps: a card and a
-- well are decoration, a row of the list or of the band is not. Standing down, their
-- rows keep their places at the pane's own width, on no ground. Answers the rows' width.
function own.standDownSurfaces(view, detail)
    own.setSurfaces(detail, 0)
    local width = detail._shopColumn
    view.detailWidth = width
    own.layoutRows(detail, width)
    return width
end

layoutView = function(view)
    local root = view.root
    local width, height = sizeOf(view)
    if width == nil or height == nil or width <= 0 or height <= 0 then return false end
    -- A pane of another size decides its rooms again (own.raiseRooms).
    local size = width .. "x" .. height
    if view._roomSize ~= size then
        if view._roomSize ~= nil then own.resetRooms(view) end
        view._roomSize = size
    end
    local mode = view.forcedMode
        or ((width < UI.SHOPPING_WIDE_MIN_WIDTH) and "compact" or "wide")
    view.mode = mode
    local compact = mode == "compact"
    -- The separate window's Shopping tab on Retail and WoW Forever holds its header's room, its
    -- bar's line and its height for the visit (own.heldCompact); what a short screen gives way
    -- is decided at the showing's first layout and held with them (view._compactPlan).
    local held = own.heldCompact(view)
    local plan = held and view._compactPlan or nil
    -- Until a paint has laid the showing out, what gives way is worked out afresh each layout:
    -- a layout the client runs before the paint reads the last state's bar.
    if held and plan == nil and not view._roomsRestart then view._roomsGiven = nil end
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local top = 0
    local titleRow = view.titleRow
    if titleRow ~= nil then
        -- At the section's width first, so the header bounds its meta against it; then as
        -- tall as the header lays its first row out (the title's own line where a large
        -- text scale makes that taller than the row).
        place(titleRow, root, 0, 0, width, titleRow._shopBoxHeight or LAYOUT.TITLE_HEIGHT)
        local titleHeight = tonumber(call(titleRow, "Layout")) or LAYOUT.TITLE_HEIGHT
        place(titleRow, root, 0, 0, width, titleHeight)
        top = titleHeight + small
    end
    local detail = view.detail
    local listWidth = width
    local watching = view.kind == "watch"
    local shown = view.provider.rows
    -- Nothing to show beside an empty list: the list and its empty view take the whole
    -- width.
    local empty = #shown == 0 and not view._dealsShown
        and (watching or not BBB:ShoppingRunState().running)
    local detailShown = not (empty and not compact)
    if detailShown and view._detailDown then
        -- The bar heard no size while its pane was down: it is told its width again
        -- below, now that it can lay its rows out.
        if type(detail.bar) == "table" then detail.bar._shopWidth = nil end
    end
    view._detailDown = not detailShown
    setShown(detail, detailShown)
    local watchPane = not compact and watching and own.watchInPane(view)
    if watchPane then
        listWidth = own.watchListWidth(width, gap)
    elseif not compact then
        -- The player's own width, less whatever would leave the detail narrower than
        -- the compact pane: the list gives way before the pane the action lives in.
        listWidth = math.max(UI.SHOPPING_LIST_MIN_WIDTH, math.min(BBB:ShoppingListWidth(),
            width - gap - UI.SHOPPING_COMPACT_WIDTH))
        -- The auction house's pane holds the add box's hint whole on its one line.
        if own.inPane(view) then
            listWidth = math.max(listWidth,
                math.min(own.dropNeed(view), width - gap - UI.SHOPPING_COMPACT_WIDTH))
        end
        -- On Retail and WoW Forever the list is wide enough for the names it held when the
        -- visit began, whole (own.namesNeed), within the detail's own least width.
        if own.updatedClient() then
            listWidth = math.max(listWidth,
                math.min(own.namesNeed(view), width - gap - UI.SHOPPING_COMPACT_WIDTH))
        end
    end
    local detailWidth = compact and width or (width - listWidth - gap)
    -- The header keeps the list's own width; an empty list spans the section while
    -- the pane beside it, down, keeps its own place and width.
    local headerWidth = listWidth
    local detailLeft = listWidth + gap
    -- On Retail and WoW Forever an empty list keeps the list's own width, so its first line
    -- moves nothing; elsewhere it spans the section.
    if empty and not compact and (watching or not own.steadyHeader(view)) then
        listWidth = width
    end
    -- The rows' own width: the pane's, less the pad the window's surfaces keep inside
    -- their edges. The bar stands on no surface and keeps the pane's.
    local surfaced = detail.well ~= nil
    if surfaced then own.setSurfaces(detail, compact and small or gap) end
    local rowsWidth = detailWidth - 2 * own.surfacePad(detail)
    detail._shopColumn = detailWidth
    -- What the next paint fits the band against before this layout runs again.
    view.detailWidth = rowsWidth
    -- The bar fits its row to the width it last heard, so it is told here, LATCHED,
    -- before the pane is measured; its anchors still decide its rectangle.
    local bar = detail.bar
    if detailShown and type(bar) == "table" and bar._shopWidth ~= detailWidth then
        bar._shopWidth = detailWidth
        call(bar, "SetWidth", detailWidth)
    end
    own.setTight(detail, own.paneTight(bar))
    -- The separate window's bar asks for its line's row (and the quiet presses' row the kit
    -- keeps with it) from the first painted state of the showing that stands a quiet press,
    -- so a bar that has stood none is no taller for it.
    if held and (plan ~= nil or own.inPaint) and shownFlag(bar)
        and #(call(bar, "Tertiaries") or {}) > 0 then
        view._rowsAsked = true
    end
    if detailShown then
        own.standBarLine(detail, (not compact and own.inPane(view))
            or (held and view._rowsAsked == true))
    end

    -- The widths every measured line folds against, before anything is measured.
    local strip = view.runStrip
    -- The compact mount carries the run press in the header's press row (the header's
    -- own twin of the strip's press); the wide one at the strip's head.
    local toggle = nil
    if strip ~= nil then
        local offered = view.runOffered == true
        -- The Watch tab's press lives in its header on every mount.
        local headed = compact or watching
        setShown(strip.toggle, offered and not headed)
        setShown(view.header and view.header.run, offered and headed)
        if offered and headed then toggle = view.header.run end
    end
    local stripHeight = layoutRunStrip(view, listWidth, compact, detailWidth)
    -- Watch's strip in the pane is its sentence alone: nothing while it has none.
    if watchPane then setShown(strip, stripHeight > 0) end
    -- The compact pane is as tall as the dock holds for it, never short of its bar.
    detail._shortPane = not compact
        and own.shortPane(detail, height - top - (surfaced and 0 or small), detailWidth)
    detail._inPane = not compact and own.inPane(view)
    own.holdQuoteRoom(detail)
    -- A short pane's height is fixed, so its bar stands at its least there, by the mount.
    call(bar, "SetFixed", detail._shortPane == true)
    -- On Retail and WoW Forever a Shopping mount's bar (the auction house's pane, the window,
    -- the separate window) keeps its state line's row: a wait named, an outcome or a refusal
    -- comes and goes on it with nothing moving.
    call(bar, "SetKeepLine", (not compact and not watching and own.updatedClient())
        or (held and not view._roomsGiven), own.roomLevel(view) >= own.ROOM_SNUG)
    own.layoutRows(detail, rowsWidth)
    -- The list header, above the list at the list's own width.
    local headerHeight
    if watching then
        headerHeight = own.layoutWatchHeader(view, headerWidth, toggle)
    else
        headerHeight = own.layoutHeader(view, headerWidth, plan and plan.rung or 0, toggle, true)
    end
    local headerSpace = headerHeight > 0 and (headerHeight + small) or 0
    place(view.header, root, 0, -top, headerWidth, math.max(1, headerHeight))
    setShown(detail.listName, detail._listNameLive == true)
    setShown(detail.alsoOn, detail._alsoLive == true)

    local wanted = 0
    if detail._bandLive then
        wanted = math.min(#own.bandEntries(),
            compact and LAYOUT.COMPACT_BAND_ROWS or UI.SHOPPING_LISTING_ROWS)
    end
    local rows = wanted
    setBandRows(detail, rows)
    -- The pane's well a previous pass held open with no listing in it goes, until this
    -- pass gives it the room again.
    if detail._paneWell and not detail._bandLive then setShown(detail.bandFrame, false) end
    detail._paneWell = nil
    local pane = not compact and own.inPane(view)
    if pane then own.standPanePrompt(view, detail) end
    -- Retail and WoW Forever: the narrow window's list takes the room an empty well holds.
    detail._wellYields = compact and surfaced and BBB.FIRST_OPEN == true or nil

    if compact then
        -- The list takes what the detail leaves of the height the dock holds for the
        -- visit. Where the list would fall under its floor (every row of a list of three
        -- or fewer, three of a longer one) the band gives up rows first, then the add
        -- box, the list name, the editor's prose and Use presses, and only then the
        -- list's own press row; the list never falls under one row, nor shows part of one.
        -- The window's idle view is measured at the short block's height, centred as the
        -- room under the list will hold it.
        own.fitIdle(detail, surfaced and LAYOUT.STATE_HEIGHT or nil)
        -- The separate window's first painted layout of a showing gives way in the order below
        -- and keeps what it gave (its rooms, the header's rung, the bar's form) while it stands;
        -- every later state takes its room from the list's foot.
        local deciding = held and plan == nil
        call(bar, "SetSnug", plan ~= nil and plan.snug == true)
        local stripSpace = stripHeight > 0 and (stripHeight + small) or 0
        local lineSpace = own.awayLine(view, width)
        local pitch = listPitch(view)
        local listMin = listHeightFor(math.max(1, math.min(3, #shown)), pitch)
        local function listRoom(need)
            return height - top - headerSpace - need - stripSpace - lineSpace - small
        end
        detail._gap = small
        own.groupGaps(detail, gap)
        local need = measureDetail(detail)
        local chrome = top + headerSpace + stripSpace + small
        view.compactNeed = math.max(UI.SHOPPING_COMPACT_MIN_HEIGHT,
            math.ceil(chrome + listHeightFor(UI.SHOPPING_COMPACT_LIST_ROWS) + need))
        if view.dock then
            own.measureChrome(view, height)
            -- The Watch tab's header is the finder's one row where Shopping's idle header is
            -- two (the picker over the add box): seeded with the row it does not draw, and with
            -- the Shopping tab's own where Watch opens first, the sibling tabs hold one height
            -- and the list has the room.
            own.noteCompactNeed(view, view.compactNeed,
                chrome + (watching and (view.press + small) or 0), width)
        end
        local listWant = listHeightFor(math.max(1,
            math.min(UI.SHOPPING_COMPACT_LIST_ROWS, #shown)), pitch)
        if watching and listRoom(need) < listWant and own.dropWatchSwitches(detail) then
            need = measureDetail(detail)
        end
        -- The groups close up before the pane gives anything up, then the surfaces.
        if listRoom(need) < listMin then
            own.groupGaps(detail, small)
            need = measureDetail(detail)
        end
        if surfaced and listRoom(need) < listMin then
            rowsWidth = own.standDownSurfaces(view, detail)
            need = measureDetail(detail)
        end
        local squeeze = plan and plan.rung or 0
        -- A header held for the visit keeps its rung's room and every press on it: past its
        -- first layout the list gives its rows at its foot instead, down to one.
        local function squeezeHeader(rung, floor)
            -- The Watch tab's header has no row to give up.
            if watching or (held and not deciding) or squeeze >= rung
                or listRoom(need) >= (floor or listMin) then
                return
            end
            local squeezed = own.layoutHeader(view, listWidth, rung, toggle)
            if squeezed >= headerHeight then
                -- Nothing gained (the run press keeps the row the list's presses share):
                -- the header goes back to the rung it was on.
                own.layoutHeader(view, listWidth, 0, toggle)
                if squeeze > 0 then own.layoutHeader(view, listWidth, squeeze, toggle) end
                return
            end
            squeeze = rung
            headerHeight = squeezed
            headerSpace = headerHeight > 0 and (headerHeight + small) or 0
            place(view.header, root, 0, -top, listWidth, math.max(1, headerHeight))
            lineSpace = own.awayLine(view, width)
        end
        -- The separate window's kept room goes before any control: the header's spare line (its
        -- sentence then stands under the list) and the bar's kept state line, as the pane's kept
        -- rooms give way (own.raiseRooms). Given, the layout starts again from the top, so the
        -- bar and the header are laid out as every later layout of the showing lays them.
        if deciding and not view._roomsGiven and listRoom(need) < listWant then
            view._roomsGiven, view._roomsRestart = true, true
            pcall(layoutView, view)
            view._roomsRestart = nil
            return true
        end
        -- The fill press goes first, as each line keeps its own Use min buyout, so the
        -- room it took never costs the bar its line. Then the bar closes up (no room over
        -- or between its rows, its line beside its presses) before the list gives up a row
        -- of those it is sized to show, and so before the band's rows and the header's add
        -- box: a row outranks the room.
        if shownFlag(view.header and view.header.fillCaps) then squeezeHeader(1, listWant) end
        if (deciding or not held) and listRoom(need) < listWant and shownFlag(bar)
            and call(bar, "SetSnug", true) then
            need = measureDetail(detail)
        end
        while rows > 1 and listRoom(need) < listMin do
            rows = rows - 1
            setBandRows(detail, rows)
            need = measureDetail(detail)
        end
        squeezeHeader(2)
        if listRoom(need) < listMin and own.hideListLines(detail) then
            need = measureDetail(detail)
        end
        -- A local line's editor gives up its extras (own.squeezeEditor's rungs) before
        -- the list loses a row it shows, the prose and the Use presses before the list's
        -- own press row, the ages' own lines and the market lines only where the list
        -- would fall under one row. A taller pane brings them back on the next paint.
        local rung = 0
        local function squeezeEditor(last, floor)
            while rung < last and listRoom(need) < floor
                and own.squeezeEditor(detail, rung + 1, rowsWidth) do
                rung = rung + 1
                need = measureDetail(detail)
            end
        end
        if held then
            -- The prose at the list's floor as elsewhere, then (on the showing's first layout) the
            -- list's own row; under one row the ages' and market lines and the gaps, then the
            -- bar's snug form; a Use press only past all of them. Every layout of the showing
            -- takes the same rungs, so a state laid out again lands where it stood.
            local one, taken = listHeightFor(1, pitch), {}
            for _, step in ipairs({ { 1, listMin }, { "row", listMin }, { 4, one }, { 5, one },
                { 6, one }, { "snug", one }, { 2, one }, { 3, one } }) do
                if listRoom(need) < step[2] and not taken[step[1]] then
                    taken[step[1]] = true
                    if step[1] == "row" then
                        squeezeHeader(3)
                    elseif step[1] == "snug" then
                        if shownFlag(bar) and call(bar, "SetSnug", true) then
                            need = measureDetail(detail)
                        end
                    elseif own.squeezeEditor(detail, step[1], rowsWidth) then
                        need = measureDetail(detail)
                    end
                end
            end
        else
            squeezeEditor(3, listMin)
            squeezeHeader(3)
            squeezeEditor(5, listHeightFor(1, pitch))
        end
        if deciding and own.inPaint then
            view._compactPlan = { rung = squeeze, snug = call(bar, "IsSnug") == true }
        end
        local listHeight = math.max(listRoom(need), listHeightFor(1, pitch))
        -- Whole rows only where the list holds more than it has room for.
        local fits = math.floor((listHeight - listHeightFor(0)) / pitch)
        if fits < #shown then
            listHeight = listHeightFor(math.max(1, fits), pitch)
        end
        -- A short list's card ends at its rows in the window, whose listings well takes
        -- the room under the item; a dock's list well takes it down to the item's rows.
        local cardNeed = surfaced and #shown > 0
            and tonumber(call(view.list, "NeedHeight")) or nil
        if cardNeed ~= nil and cardNeed > 0
            and math.ceil(cardNeed) < listHeight then
            listHeight = math.max(listHeightFor(1, pitch), math.ceil(cardNeed))
        end
        local listTop = top + headerSpace
        -- A list that shrank under the selection scrolls it back into view on this
        -- repaint (mirrorSelection), however the selection was made.
        if view._listHeight ~= nil and listHeight < view._listHeight then
            view.scrolledTo = nil
        end
        view._listHeight = listHeight
        placeList(view.list, root, 0, -listTop, width, listHeight)
        own.placeFinder(view, root, 0, -listTop, width, listHeight)
        own.placeAwayLine(view, root, listTop + listHeight + small, width, lineSpace)
        setShown(strip, stripHeight > 0)
        if stripHeight > 0 then
            place(strip, root, 0, -(listTop + listHeight + small + lineSpace), width, stripHeight)
        end
        -- THE SELECTED ITEM'S ROWS FOLLOW THE LIST as one block, and a bar holding a
        -- press keeps the pane's foot, where its presses stay put as the list grows and
        -- shrinks. What room is left (the window's, where the listings well does not
        -- take it; a dock's, under one row) is the gap before the bar, not the spacer's
        -- fill: the block's top moves with the list, and the stack hears its new height
        -- only on the client's next layout, so a fill would be measured against the old one.
        local detailTop = listTop + listHeight + small + stripSpace + lineSpace
        pinBox(detail, root, 0, detailTop, 0, 0)
        setShown(detail.spacer, false)
        local room = height - detailTop - need
        need = room > 0 and own.wellBack(detail, height - detailTop) or need
        room = height - detailTop - need
        if surfaced and shownFlag(detail.state) then
            -- The window's idle view takes the room under the list (less a bar a held run
            -- keeps up under it), its block centred.
            own.fitIdle(detail, (detail._stateSpec.height or LAYOUT.STATE_HEIGHT)
                + math.max(0, room))
        elseif surfaced and own.fillWell(detail, room) then
            -- The listings' well takes that room, down to the bar.
            own.barGap(detail, nil)
        elseif room > 0 and not shownFlag(detail.state) and own.barHoldsPress(detail.bar) then
            own.barGap(detail, small + room)
        end
        detail:Reflow()
    else
        pinBox(detail, root, detailLeft, top, 0, 0)
        if shownFlag(detail.state) then
            -- An idle pane is its state view alone: nothing beside it to measure or
            -- squeeze, and no bar under it for the spacer to push to the foot. In a dock's
            -- tab it stands at the pane's top, level with the list's header; in the window
            -- and the auction house's pane it is the column's well, its block centred, as
            -- the list's own states are (Watch's switches under it, at the foot).
            local welled = surfaced or pane or watchPane
            own.fitIdle(detail, welled and LAYOUT.STATE_HEIGHT or nil)
            call(bar, "SetSnug", false)
            own.fitSurfaces(detail)
            setShown(detail.spacer, false)
            own.barGap(detail, nil)
            if welled then
                -- The room the short block leaves, less a bar a held run keeps up under it.
                local need = detail:Reflow() or 0
                own.fitIdle(detail, (detail._stateSpec.height or LAYOUT.STATE_HEIGHT)
                    + math.max(0, height - top - need))
            end
        else
            local detailHeight = height - top
            -- The auction house's pane measures its bar as it stands with room: the snug
            -- form keeps the bar's line beside its presses, so what it saves misreads a bar
            -- whose line takes a row of its own when roomy.
            local ahPane = pane or watchPane
            -- On Retail and WoW Forever the Shopping pane's bar closes up by the visit's
            -- rooms alone (own.raiseRooms), never by one state's need.
            local roomed = pane and own.updatedClient()
            local function heldSnug()
                return roomed and own.roomLevel(view) >= own.ROOM_SNUG
            end
            if ahPane then call(bar, "SetSnug", heldSnug()) end
            -- Measured as if the bar stood roomy, until the rung that closes it up: what
            -- its snug form gives back is counted in while it stands snug.
            local function roomyNeed()
                local need = measureDetail(detail)
                if call(bar, "IsSnug") == true and shownFlag(bar) and not heldSnug() then
                    need = need + (tonumber(call(bar, "SnugSaves")) or 0)
                end
                return need
            end
            local onWell = false
            local function limitNow()
                return detailHeight + (onWell and 0 or detail._gap)
            end
            -- Every step before the item's rows give up a line, from the widest gaps.
            local function fitBeforeLines()
                if rows ~= wanted then
                    rows = wanted
                    setBandRows(detail, rows)
                end
                detail._gap = small
                own.groupGaps(detail, themeSpace("lg", 12))
                local need = roomyNeed()
                if need > detailHeight then
                    own.groupGaps(detail, small)
                    need = roomyNeed()
                end
                if surfaced and need > detailHeight then
                    rowsWidth = own.standDownSurfaces(view, detail)
                    need = roomyNeed()
                end
                -- THE BAR CLOSES UP before the pane gives up a row: its room over and between
                -- its rows is decoration, as the surfaces are.
                if not roomed then own.closeBar(bar, need > detailHeight, ahPane) end
                need = measureDetail(detail)
                -- THE GAP BEFORE THE BAR goes next, where the pane's rows stand on no well:
                -- a pane over by less than that gap keeps every row and line it has.
                onWell = detail.well ~= nil and shownFlag(detail.well)
                -- The auction house's pane closes its gaps to a hair before any row or line goes.
                if ahPane and need > limitNow() then
                    own.hairGaps(detail)
                    need = measureDetail(detail)
                end
                local limit = limitNow()
                while rows > 1 and need > limit do
                    rows = rows - 1
                    setBandRows(detail, rows)
                    need = measureDetail(detail)
                end
                return need
            end
            local need = fitBeforeLines()
            if roomed and own.purchaseOn(detail) then view._roomsHeld = true end
            -- The kept rooms the state leaves empty give way before a line or a press does.
            while roomed and need > limitNow() and own.raiseRooms(view, detail, bar) do
                need = fitBeforeLines()
            end
            -- A pane of fixed height (the legacy house's tab) too short for a local
            -- line's whole editor: the list name goes first, then the editor's extras.
            if need > limitNow() and own.hideListLines(detail) then
                need = measureDetail(detail)
            end
            -- The Shopping pane's editor gives its lines way in its own order (own.PANE_RUNGS).
            local order = roomed and own.PANE_RUNGS or nil
            local taken = 0
            while need > limitNow() do
                local rung = order ~= nil and order[taken + 1] or (taken + 1)
                if rung == nil or not own.squeezeEditor(detail, rung, rowsWidth) then break end
                taken = taken + 1
                need = measureDetail(detail)
            end
            -- There the prose comes back by rank first (own.proseBack), then the ages go back under
            -- their figures where it left the room.
            local whole = true
            if order ~= nil then
                whole = own.proseBack(detail, rowsWidth, function()
                    return measureDetail(detail) <= limitNow()
                end)
                need = measureDetail(detail)
            end
            if order ~= nil and taken == 2 and whole and detail._agesBeside then
                detail._agesBeside = nil
                own.layoutEditor(detail, rowsWidth)
                need = measureDetail(detail)
                if need > limitNow() then
                    detail._agesBeside = true
                    own.layoutEditor(detail, rowsWidth)
                    need = measureDetail(detail)
                end
            end
            -- Past every rung the pane's bar closes up after all, its line beside its presses.
            if ahPane and need > limitNow() and call(bar, "SetSnug", true) then
                need = measureDetail(detail)
            end
            -- Room the rungs after it left goes back to the bar, unless the roomy bar
            -- then takes more than it named (its context line's own row).
            if call(bar, "IsSnug") == true and not heldSnug() then
                local saves = tonumber(call(bar, "SnugSaves")) or 0
                if need + saves <= detailHeight and call(bar, "SetSnug", false) then
                    need = measureDetail(detail)
                    if need > detailHeight and call(bar, "SetSnug", true) then
                        need = measureDetail(detail)
                    end
                end
            end
            if pane then need = own.paneGiveBack(detail, bar, detailHeight, need, roomed, whole) end
            -- THE BAR KEEPS THE PANE'S FOOT, to the unit, in every state: the window's
            -- listings well fills the room above it, and the auction house's pane its
            -- band's well; a dock's pane gives that room as the gap before the bar, down
            -- to none. A bar that floated a few units over the foot in one state had its
            -- presses somewhere else in the next.
            local room = detailHeight - need
            if not own.fillWell(detail, room) and not own.fillPaneWell(view, detail, room)
                and room ~= 0 and room >= -detail._gap
                and own.barHoldsPress(detail.bar) then
                own.barGap(detail, detail._gap + room)
            end
        end
        detail:Reflow()
        -- THE RUN STRIP AT THE FOOT: in the window and the auction house's pane the list's
        -- well fills its column down to the strip, whose press row stands level with the
        -- action bar's beside it. Another dock's tab keeps the strip a gap under the
        -- list's card, its rows ending there; a list taller than the room keeps the strip
        -- at the foot and scrolls. The action bar holds the pane's foot: its presses move
        -- money and never hop under the pointer. An empty list's view keeps the whole column.
        local stripShown = strip ~= nil and shownFlag(strip)
        -- On Retail and WoW Forever an empty list keeps the strip's room, so the list's foot
        -- stands where its first line finds it.
        local stripKept = stripShown or (strip ~= nil and not watching and own.steadyHeader(view))
        local listBottom = height
        local listTop = top + headerSpace
        if stripKept then
            local stripTop = math.max(listTop + listHeightFor(1) + small,
                height - stripHeight)
            local need = (view.dock and not pane and not watchPane and #shown > 0)
                and tonumber(call(view.list, "NeedHeight")) or nil
            if need ~= nil and need > 0 then
                local fitted = listTop + math.max(listHeightFor(1), math.ceil(need)) + small
                if fitted < stripTop then stripTop = fitted end
            end
            if stripShown then place(strip, root, 0, -stripTop, listWidth, stripHeight) end
            listBottom = stripTop - small
        end
        placeList(view.list, root, 0, -(top + headerSpace), listWidth,
            math.max(listHeightFor(1), listBottom - top - headerSpace))
        own.placeFinder(view, root, 0, -(top + headerSpace), listWidth,
            math.max(listHeightFor(1), listBottom - top - headerSpace))
    end
    -- Shopping's second line is decided beside the column set own.fitNames chose.
    if watching then
        own.fitWatchSubline(view, watchPane)
        own.fitNames(view, listWidth, not compact and own.updatedClient(), watchPane)
    else
        own.fitNames(view, listWidth, not compact and own.updatedClient(), watchPane)
        own.fitShopSubline(view, pane)
    end
    if wanted > 0 then view.bandRows = rows end
    fillBand(detail)
    return true
end
-- For the closures built before this point (the bar's height hook).
own.layoutView = layoutView

-- ── The paint ───────────────────────────────────────────────────────────────

-- The bar's context fields, CLEARED (rule 2): the bar hides a field it is not handed
-- and keeps its text, and a hidden money region is still on the tree.
local function clearBarContext(bar)
    if type(bar) ~= "table" then return end
    if type(bar.contextItem) == "table" and type(bar.contextItem.SetItem) == "function" then
        bar.contextItem:SetItem(nil)
    end
    clearLabel(bar.contextQty)
    clearMoney(bar.contextUnit)
    clearMoney(bar.contextTotal)
    clearBlock(bar.contextNote)
    call(bar, "ClearContext")
end

-- Everything the current state does not render is CLEARED first (rule 2).
-- ── The editor and the header, painted ──────────────────────────────────────

-- The editor's values CLEARED (rule 2): a market figure, the cap and the quantity leave
-- the tree with the line.
function own.clearEditor(detail, editing)
    own.painting = true
    local editRow = detail.editRow
    -- The grid's rows come and go many times in one paint; the stack is re-laid once,
    -- by the layout that follows, rather than on every row (each pass re-placed the
    -- action bar under it).
    if editRow ~= nil then editRow._inStackPass = true end
    if editRow ~= nil then
        clearLabel(editRow.capSource)
        -- A draft the player is typing stays in its box: the paint that follows
        -- decides whether it still belongs to the line on the editor.
        if not editing and editRow.qty ~= nil and editRow.qty.box ~= nil and own.qtyDraftBox ~= editRow.qty then
            editRow.qty.box:SetContents("")
        end
        if editRow.cap ~= nil and type(editRow.cap.SetCopper) == "function" then
            if not editing and own.capDraftBox ~= editRow.cap then editRow.cap:SetCopper(nil) end
            clearLabel(editRow.cap.placeholder)
            call(editRow.cap.echo, "Hide")
        end
        if own.capDraftBox ~= editRow.cap then
            clearMoney(editRow.capEcho)
            call(editRow.capEcho, "Hide")
        end
        -- The market figures leave the tree with their rows (rule 2), and each one's
        -- source and age with it.
        for _, spec in ipairs(own.FIGURES) do
            local grid = detail[spec.grid]
            if grid ~= nil then
                grid._inStackPass = true
                grid:SetMoney(spec.id, nil)
                if grid.ageChip ~= nil then grid.ageChip:SetQuote(nil) end
            end
        end
        own.hideMarket(detail)
        -- A paint starts from the whole editor: a rung a short pane took comes back
        -- with the next paint, the ages' place under their figures among them.
        detail._agesBeside, detail._proseDown, detail._pressTaken = nil, nil, nil
    end
    clearBlock(detail.capHint)
    if detail.watchLineRow ~= nil then clearLabel(detail.watchLineRow.hint) end
    local market = detail.marketRow
    if market ~= nil then
        clearLabel(market.ratio)
        call(market.ratio, "Hide")
    end
    clearBlock(detail.noMarket)
    if detail.pressRow ~= nil then
        for _, name in ipairs({ "useMarket", "useBuyout", "resetBought", "remove" }) do
            call(detail.pressRow[name], "Hide")
        end
    end
    call(detail.capHint, "Hide")
    if editRow ~= nil then editRow._inStackPass = nil end
    for _, spec in ipairs(own.FIGURES) do
        if detail[spec.grid] ~= nil then detail[spec.grid]._inStackPass = nil end
    end
    own.painting = false
end

-- The retraction's own repaint: the figures a closed window no longer licenses go,
-- and anything still open is drawn again and re-armed on its own deadline.
function own.retract()
    if own.dropYards ~= nil then own.dropYards() end
    pcall(BBB.ShoppingRefresh, BBB)
end

-- The picker's list and its choice, handed over only when either moved: a repaint over
-- the same lists rebinds no row. A filter no list answers to shows the first choice.
function own.paintPicker(view)
    local picker = view.header and view.header.picker
    if picker == nil then return end
    local choices = BBB:ShoppingListChoices()
    local shown = picker._shopChoices
    local same = shown ~= nil and #shown == #choices and picker:Selected() == own.filter
    if same then
        for index, choice in ipairs(choices) do
            local was = shown[index]
            if was.id ~= choice.id or was.label ~= choice.label or was.count ~= choice.count then
                same = false
                break
            end
        end
    end
    if same then return end
    local items = {}
    for index, choice in ipairs(choices) do
        items[index] = { id = choice.id, untrusted = TEXT.pickEntry(choice.label, choice.count) }
    end
    picker._shopChoices = choices
    picker:SetItems(items, own.filter)
end

-- A drag released over the list lands in the add box: the rows own the mouse, so
-- each recycled row, and the list itself, hands the cursor's item over.
function own.hookDrops(view)
    local list, drop = view.list, view.header and view.header.drop
    if type(list) ~= "table" or drop == nil then return end
    local frames = { list }
    if type(list.Frames) == "function" then
        local ok, rows = pcall(list.Frames, list)
        if ok and type(rows) == "table" then
            for _, row in ipairs(rows) do frames[#frames + 1] = row end
        end
    end
    for _, frame in ipairs(frames) do
        if type(frame) == "table" and not frame._shopDropHooked
            and type(frame.HookScript) == "function" then
            frame._shopDropHooked = true
            pcall(frame.HookScript, frame, "OnReceiveDrag", function()
                -- While Watch runs its list is fixed and the finder's box is out of sight:
                -- the drop is refused before the box can hold it as a query.
                if view.kind == "watch" and own.watchRunning() then
                    own.refuseFixed()
                    return
                end
                drop:TakeCursorItem()
            end)
        end
    end
end

local function clearDetail(detail, editing)
    own.clearEditor(detail, editing)
    clearBlock(detail.listName)
    if detail.alsoOn ~= nil then
        -- The words and the hover's lines both: a hidden row is still on the tree.
        clearLabel(detail.alsoOn.words)
        detail.alsoOn._said, detail.alsoOn._names = nil, nil
    end
    detail._alsoLive = false
    clearLabel(detail.quantity)
    clearLabel(detail.stock)
    clearLabel(detail.remaining)
    clearLabel(detail.capLabel)
    if type(detail.capSource) == "table" and type(detail.capSource.SetLegend) == "function" then
        detail.capSource:SetLegend(nil)
    else
        clearLabel(detail.capSource)
    end
    clearMoney(detail.cap)
    clearLabel(detail.ceilingLabel)
    clearMoney(detail.ceiling)
    setShown(detail.ceilingLabel, false)
    setShown(detail.ceiling, false)
    clearBlock(detail.outcome)
    clearBlock(detail.quoteLine)
    if detail.loadPage ~= nil then clearLabel(detail.loadPage.word) end
    bindItem(detail.item, nil, nil)
    detail._bandLive, detail._capCopper, detail._listNameLive = false, nil, false
    detail._switchesLive, detail._paneWell = false, nil
    clearBand(detail)
    -- The editor's row is NOT hidden here and shown again by the paint: hiding the
    -- row takes the keyboard from the box the player is typing in. paintView shows
    -- or hides it once, for the state it paints.
    for _, region in ipairs(detail._shopRegions or {}) do
        if region ~= detail.editRow then setShown(region, false) end
    end
    clearBarContext(detail.bar)
    -- A difference this file drew itself (own.paintGoneStop) comes down with the
    -- paint that drew it; one a press in review drew is that press's to take down.
    if detail._stopDiff then
        detail._stopDiff = nil
        call(detail.bar, "ClearDiff")
    end
end

-- The lane's sentence wherever it carries more than the catalog's: a page number,
-- both figures of a rise, or a word the catalog has no reason for. nil where the
-- catalog's own reason sentence is already the right one.
local function stopSentence(current, watching)
    local reason, detail = current.reason, current.detail
    local ceilingStop = reason == "cap_exceeded" and type(detail) == "table"
        and detail.field == "maxTotal"
    if UI.ShoppingDiffReason(reason, detail) ~= nil and reason ~= "quote_changed"
        and reason ~= "listing_moved" and not current.fundsNeverCovered
        and not ceilingStop then
        return nil
    end
    -- The item is being read again by itself (own.readLost): nothing for the player to do.
    if current.rereading then
        return function() return label("AH_POST_DEFER_PRICE_STALE", "re-checking the price") end
    end
    -- A quote that moved under the held purchase: the difference row beside the bar
    -- carries both figures, so the sentence says what the press does with it.
    if reason == "quote_changed" then return TEXT.quoteMoved end
    local words = watching and own.watchStopWords(reason, detail) or nil
    if words ~= nil then return words end
    local text = ask("AHBuyRefusalText", reason, detail)
    if type(text) ~= "string" or text == "" then return nil end
    return function() return text end
end

-- The lane's stops about the line, said of the item on the Watch tab: nil for any other.
function own.watchStopWords(reason, detail)
    if reason == "list_changed" and not (type(detail) == "table" and detail.field == "removed") then
        return function()
            return label("SHOP_WATCH_ITEM_CHANGED",
                "you changed this item; check the new numbers, then press again")
        end
    end
    local pair = nil
    if reason == "nothing_remaining" and type(detail) == "table" and detail.lane == "local" then
        pair = own.WATCH_REASONS.done
    end
    if pair == nil then return nil end
    return function() return label(pair[1], pair[2]) end
end

-- Paint the standing stop onto the bar: its sentence, and the press that clears it.
local function paintStopOn(view, task)
    local detail = view.detail
    local bar = detail.bar
    local current = stopFor(task)
    if current == nil or type(bar) ~= "table" then return false end
    if call(bar:Primary(), "Phase") ~= "review" then return false end
    if current.ack ~= nil then
        -- The item's figure is a price on screen: it stands only while still held, and
        -- it is retracted with the window that licensed it.
        if current.ack == ACK.capOverHeld or current.ack == ACK.capUnheld then
            if not own.heldStands(task.taskUid) then return false end
            if current.ack == ACK.capOverHeld then view.marketShown = true end
        end
        local question = ackQuestion(ackPromptLive())
        if question == nil then return false end
        -- A question is not a difference: the panel comes down and the question takes
        -- the state line, with its answer as the secondary press.
        call(bar, "ClearDiff")
        bar:SetState("guided", { becauseResolver = question })
        if current.ack == ACK.overDelivery then
            call(detail.ack, "SetKey", "SHOP_ACK_OVER_DELIVERY", "Buy the whole stack anyway")
        elseif current.ack == ACK.capOverHeld then
            local prompt = ackPromptLive()
            if prompt ~= nil and prompt.offer == true then
                call(detail.ack, "SetKey", "SHOP_ACK_OFFER_OVER_HELD", "Buy at this price anyway")
            else
                call(detail.ack, "SetKey", "SHOP_ACK_CAP_OVER_HELD",
                    "Use this high max price anyway")
            end
        elseif current.ack == ACK.capUnheld then
            call(detail.ack, "SetKey", "SHOP_ACK_CAP_UNHELD", "Use this max price anyway")
        else
            call(detail.ack, "SetKey", "SHOP_ACK_CAP_STALE", "Use this older max price anyway")
        end
        setSecondary(bar, detail.ack)
        return true
    end
    local sentence = stopSentence(current, view.kind == "watch")
    local refusal = current.detail
    if current.reason == "wrong_page" and type(refusal) == "table"
        and refusal.tracked ~= false and refusal.loaded ~= nil
        and tonumber(refusal.page) ~= nil and detail.loadPage ~= nil then
        -- No field moved (the listing is on a page the client is not holding): the
        -- empty panel comes down, the state line names the page, and the secondary
        -- loads it.
        local page = tonumber(refusal.page)
        call(bar, "ClearDiff")
        setResolver(detail.loadPage.word, function() return TEXT.loadPage(page) end)
        setSecondary(bar, detail.loadPage)
    end
    if sentence ~= nil then
        -- A purse that never held the cost is not something that changed: the stop is
        -- titled for what it is, over the lane's cost-against-purse sentence.
        bar:SetState("review", { becauseResolver = sentence,
            titleResolver = current.fundsNeverCovered and TEXT.fundsShortTitle or nil })
    end
    if current.readingGone then
        -- The review cannot pass (its row went with the reading): the press greys with
        -- the reason on its hover, Search this item is the next step, the difference
        -- stays until the player moves.
        call(bar:Primary(), "SetReason", own.goneReason(current))
    end
    return true
end

-- A STOP THAT TOOK THE READING WITH IT, OVER A PRESS THAT HAS ALREADY ENDED: click two
-- refused `listing_moved` ends the press `failed`, so paintStopOn (which speaks for a
-- press in review) has nothing to speak for. The bar says the stop itself (the lane's
-- sentence, titled by what moved, and its difference, drawn here and taken down by the
-- next paint), over a greyed press with Search this item the next step.
function own.paintGoneStop(view, task)
    local detail = view.detail
    local bar = detail and detail.bar
    local current = stopFor(task)
    if current == nil or not current.readingGone or type(bar) ~= "table" then
        return false
    end
    if type(current.diff) == "table" and call(bar, "ShowDiff", current.diff) == true then
        detail._stopDiff = true
    end
    bar:SetState("review", { becauseResolver = stopSentence(current, view.kind == "watch") })
    return true
end

-- What Watch's strip says under `view`'s list: nil while Watch neither runs nor has a stop
-- to say. ONLY WHAT THE PANE DOES NOT: with no item selected the pane holds the count, a
-- hold and a stop's reason, and with a listing found it holds the listing, so the strip
-- keeps the measured spacing and the gate's wait; with an item selected the pane is that
-- item's editor, and the strip says the hold, or that Watch stopped by itself.
function own.watchStrip(view)
    if not own.watchOffered() then return nil end
    local state = ask("WatchState")
    if type(state) ~= "table" then return nil end
    local phase = state.phase
    local paneSays = type(view) == "table" and own.viewTask(view) == nil
        and #view.provider.rows > 0
    if phase == "stopped" and state.lastStop ~= nil then
        local reason = state.lastStop.reason
        local seen = "stopped:" .. tostring(reason)
        -- The paint that first shows the stop moves Start watching under the pointer.
        if own.watchSeen ~= seen then own.watchStartMovedAt = own.watchNow() end
        own.watchSeen = seen
        return { sentence = not paneSays and reason ~= "player" and TEXT.watchStoppedTitle or nil }
    end
    if state.running ~= true then
        own.watchSeen = nil
        return nil
    end
    local gate = own.watchGateShown(state)
    local count, millis, hold = tonumber(state.lines) or 0, tonumber(state.paceMillis) or 0, nil
    -- Until a second search measures it, the spacing Watch keeps.
    local sent = type(state.stats) == "table" and tonumber(state.stats.sent) or 0
    if millis <= 0 and sent >= 1 then millis = tonumber(state.spacingMillis) or 0 end
    -- Said to the nearest 100 ms, so a spacing that drifts by a few milliseconds leaves the
    -- words, and the surface, as they are.
    millis = math.floor(millis / own.WATCH_PACE_STEP + 0.5) * own.WATCH_PACE_STEP
    if phase == "held" then hold = state.hold end
    own.watchSeen = table.concat({ phase, tostring(hold), tostring(gate), count, millis }, ":")
    own.armWatchTick()
    -- Shopping takes the listing before Watch names it, in the paint that shows it.
    if phase == "hit" or own.watchHit ~= nil then return { running = true } end
    if hold ~= nil then
        return { running = true, sentence = not paneSays
            and function() return ask("WatchHoldText", hold) or "" end or nil }
    end
    if gate then
        return { running = true, sentence = function() return ask("WatchHoldText", "gate") or "" end }
    end
    return { running = true,
        sentence = millis > 0 and function() return TEXT.runPace(millis) end or nil }
end

own.WATCH_PACE_STEP = 100

-- The game's gate read shut for a second at least, so the strip does not flicker with
-- every search the gate takes.
own.WATCH_GATE_SAY_AFTER = 1

function own.watchGateShown(state)
    if state.gateWaiting ~= true then
        own.watchGateSince = nil
        return false
    end
    local now = type(_G.GetTime) == "function" and _G.GetTime() or 0
    own.watchGateSince = own.watchGateSince or now
    return now - own.watchGateSince >= own.WATCH_GATE_SAY_AFTER
end

-- WHILE WATCH RUNS THE STRIP KEEPS UP WITH IT: the engine repaints the surface when a
-- listing or a stop comes, not when its hold or its pace moves, so once a second the
-- strip's words are read again and the surface repaints only when they changed. It
-- redraws words and arms nothing; it stops with the session, or with the Watch tab out of
-- sight.
own.WATCH_TICK_SECONDS = 1

function own.armWatchTick()
    if own.watchTicking then return end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return end
    if pcall(timer.After, own.WATCH_TICK_SECONDS, own.watchTick) then own.watchTicking = true end
end

function own.watchTick()
    own.watchTicking = false
    local said = own.watchSeen
    local state = ask("WatchState")
    if type(state) ~= "table" or state.running ~= true then return end
    if not own.watchViewVisible() then return end
    own.watchStrip()
    if own.watchSeen ~= said then
        BBB:ShoppingRefresh()
    else
        own.armWatchTick()
    end
end

-- The run strip, repainted with everything else. Every figure on it comes off
-- `BBB:ShoppingRunState()`, so the numbers a test derives and the numbers a player
-- reads are the same two.
local function paintRunStrip(view)
    local strip = view.runStrip
    if type(strip) ~= "table" then return false end
    local state = BBB:ShoppingRunState()
    if not state.running and state.otherList then state.searched, state.total = 0, 0 end
    -- Nothing to run: no press that could only do nothing, and no empty track under
    -- it. A run in flight keeps its Stop whatever the list holds. The track shows once
    -- a run has counted something; the compact strip itself shows only while it has
    -- a track or a sentence (layoutView decides, from what this paint wrote).
    local offered = state.running or #view.provider.rows > 0
    view.runOffered = offered and true or false
    local compact = view.mode == "compact"
    setShown(strip.toggle, offered and not compact)
    setShown(view.header and view.header.run, offered and compact)
    setShown(strip, offered)
    view.runTrack = state.running or (tonumber(state.total) or 0) > 0
    -- A run started while buy is switched off for this addon release, or away from the
    -- auction house, could only refuse, so the press greys with the reason; a running
    -- list keeps its Stop.
    local stopping = state.running
    local releaseOff = not stopping and ask("ActionFamilyReleaseOff", "buy") == true
    local away = false
    if not stopping and not releaseOff then
        -- Unpaced: a paint searches nothing, so it must not arm a wait on the client's gate.
        local _, why = ask("AHReady", "buy", true)
        away = why == "ah_closed"
    end
    for _, toggle in ipairs({ strip.toggle, view.header and view.header.run or false }) do
        if toggle and type(toggle.SetKey) == "function" then
            if stopping then
                toggle:SetKey("SHOP_RUN_STOP", "Stop")
            else
                toggle:SetKey("SHOP_RUN_START", "Run the list")
            end
        end
        if releaseOff then
            call(toggle, "SetReason", "SHOP_RELEASE_OFF", "Buying from lists is paused for now;"
                .. " buy in the auction house's own window meanwhile.")
        elseif away then
            call(toggle, "SetReason", "SHOP_RUN_AT_HOUSE",
                "Open the auction house to run the list.")
        else
            call(toggle, "SetReason", nil)
        end
    end
    if strip.bar ~= nil and type(strip.bar.SetProgress) == "function" then
        strip.bar:SetProgress(state.searched, state.total)
    end
    -- The last Run the list press that could not start, in its own words, until the
    -- next run starts or the visit moves.
    local refused = not state.running and own.runRefusal or nil
    strip._paced = nil
    if own.hideSum ~= nil then own.hideSum(strip) end
    if refused ~= nil then
        strip.progress:SetResolver(function() return own.runRefusalText(refused) end)
        clearLabel(strip.pace)
        call(strip.pace, "Hide")
        return true
    end
    -- What the list costs, in every state that is not the run's own to say (Retail and WoW
    -- Forever; UI/ShoppingCosts.lua): away from the house too, where the greyed press's hover
    -- names the house.
    if own.paintSum ~= nil and not state.running and state.stopped ~= "throttled"
        and own.paintSum(strip, compact) then
        clearLabel(strip.pace)
        call(strip.pace, "Hide")
        return true
    end
    if state.total == 0 then
        -- The greyed press's reason on the surface, not on its hover alone: with nothing
        -- selected no bar says the house is shut.
        if away and offered then
            strip.progress:SetResolver(CAPTION.RUN_AT_HOUSE)
        else
            clearBlock(strip.progress)
        end
        clearLabel(strip.pace)
        call(strip.pace, "Hide")
        return true
    end
    local sentenceOnly = false
    if state.stopped == "throttled" then
        -- The pacer's own figure where there is one, said in seconds.
        local seconds = tonumber(state.retryAfter)
        if seconds ~= nil then seconds = math.floor(seconds) end
        strip.progress:SetResolver(function() return TEXT.runThrottled(seconds) end)
        sentenceOnly = true
    elseif state.stopped == "done" and own.summed then
        clearBlock(strip.progress)
        sentenceOnly = true
    elseif state.stopped == "done" then
        strip.progress:SetResolver(TEXT.runDone)
        sentenceOnly = true
    else
        local searchedCount, total = state.searched, state.total
        strip.progress:SetResolver(function()
            return TEXT.runProgress(searchedCount, total)
        end)
    end
    strip._paced = not sentenceOnly or nil
    if state.searched > 0 and not sentenceOnly then
        local millis = state.paceMillis
        setResolver(strip.pace, function() return TEXT.runPace(millis) end)
        call(strip.pace, "Show")
    else
        clearLabel(strip.pace)
        call(strip.pace, "Hide")
    end
    return true
end

-- The Watch tab's strip: Watch's one line (own.watchStrip) while a session runs or its
-- last stop has something to say. The tab's press stands in its header in every state:
-- Stop watching while Watch runs, else Start watching, greyed with Start's reason.
function own.paintWatchStrip(view)
    local strip = view.runStrip
    if type(strip) ~= "table" then return false end
    local watch = own.watchStrip(view)
    local watching = watch ~= nil and watch.running == true
    -- The paint that changes the press's words moves another press under the pointer.
    if own.watchToggleWas ~= nil and own.watchToggleWas ~= watching then
        own.watchToggleMovedAt = own.watchNow()
    end
    own.watchToggleWas = watching
    view.runOffered = true
    view.runTrack = false
    local press = view.header and view.header.run
    setShown(strip.toggle, false)
    setShown(press, true)
    if press ~= nil and type(press.SetKey) == "function" then
        if watching then
            press:SetKey("SHOP_WATCH_STOP", "Stop watching")
        else
            press:SetKey("SHOP_WATCH_START", "Start watching")
        end
    end
    if press and not watching and own.dealsShown() and own.dealsSaid then
        press:SetReason("AUC_DEFAULT_REFUSED_INVALID", own.dealsProfitReason)
    else
        own.watchReason(press, not watching and (own.watchDraftHold() or own.watchStartRefusal()) or nil)
    end
    setShown(strip, watch ~= nil)
    clearLabel(strip.pace)
    call(strip.pace, "Hide")
    if watch == nil or watch.sentence == nil then
        clearBlock(strip.progress)
        return true
    end
    strip.progress:SetResolver(watch.sentence)
    return true
end

-- The Watch tab's header: the finder's box; while Watch runs, in its place, that the list
-- is fixed (the paint that first finds it running empties the finder and lets a Shopping
-- reading go). The message line says the last add or refusal, else the finder's own line
-- while it shows rows (its other states say theirs in the list's place).
function own.paintWatchHeader(view)
    local header = view.header
    if type(header) ~= "table" then return end
    local running = own.watchRunning()
    local finder = header.finder
    if running then
        if not view.watchRunSeen then
            view.watchRunSeen = true
            if finder ~= nil then finder:Clear() end
            own.watchSay(nil)
            own.watchLetShoppingReadingGo()
        end
        -- A query in a box the player cannot see would hold Watch on typing for good.
        if finder ~= nil and (finder:Typed() or finder:Showing()) then finder:Clear() end
        setResolver(header.fixedLine, own.watchFixedWords)
        call(header.fixedLine, "Show")
    else
        -- What was said while Watch ran (that its list is fixed) is no longer true.
        if view.watchRunSeen then own.watchSay(nil) end
        view.watchRunSeen = nil
        clearBlock(header.fixedLine)
        call(header.fixedLine, "Hide")
    end
    if finder ~= nil then setShown(finder.box, not running) end
    clearBlock(header.message)
    call(header.message, "Hide")
    if own.watchMessage ~= nil then
        header.message:SetUntrusted(own.watchMessage.text)
        call(header.message, "Show")
    elseif finder ~= nil and finder:State() == "results" then
        local words = (finder:Loading() and own.WATCH_FIND_WORDS.loading)
            or (finder:Capped() and own.WATCH_FIND_WORDS.capped) or nil
        if words ~= nil then
            setResolver(header.message, words)
            call(header.message, "Show")
        end
    end
    own.paintDealsHead(view, running)
end

-- Deals' head (the pane inside the house alone): the chips on every mode; on Deals, the
-- minimum profit in the finder's place and the ticks in the list's. While Watch runs none
-- of them takes a change, each saying so on hover.
own.DEALS_FIXED = { "SHOP_DEALS_FIXED", "Stop Watch to change this." }

function own.paintDealsHead(view, running)
    local header = view.header
    local modes = header.modes
    if modes == nil then return end
    local offered = own.dealsOffered()
    local deals = offered and own.dealsShown()
    setShown(modes, offered)
    view._dealsShown = deals
    if offered then
        modes:Select(deals and "deals" or "list", true)
        for _, id in ipairs({ "list", "deals" }) do
            local chip = modes:Chip(id)
            if chip ~= nil then
                if running then chip:SetReason(own.DEALS_FIXED[1], own.DEALS_FIXED[2])
                else chip:SetReason(nil) end
            end
        end
    end
    local box = header.profitBox
    for _, region in ipairs({ header.profitLabel, header.profitHover, box }) do
        setShown(region, deals)
    end
    if deals then
        -- The finder and its lines give way to the minimum profit.
        if header.finder ~= nil then setShown(header.finder.box, false) end
        clearBlock(header.fixedLine)
        call(header.fixedLine, "Hide")
        clearBlock(header.message)
        call(header.message, "Hide")
        call(box, "SetLocked", running, own.DEALS_FIXED[1], own.DEALS_FIXED[2])
        if running then own.dealsSaid = nil end
        if own.dealsSaid == nil and not own.watchFocused(box) then
            local copper = ask("WatchDealsMinProfit")
            if box:GetCopper() ~= copper then box:SetCopper(copper) end
        end
    end
    local said = deals and (own.dealsSaid or own.dealsProfitHint()) or nil
    if said ~= nil then
        header.profitSaid:SetUntrusted(said)
    else
        clearBlock(header.profitSaid)
    end
    setShown(header.profitSaid, said ~= nil)
    local ticks = view.dealTicks
    setShown(ticks, deals)
    if not deals or ticks == nil then return end
    local cats = ask("WatchDealsCategories")
    local byId = {}
    for _, cat in ipairs(type(cats) == "table" and cats or {}) do byId[cat.id] = cat end
    for _, id in ipairs({ "weapons", "armor" }) do
        local tick, cat = ticks[id], byId[id]
        if tick ~= nil then
            setShown(tick, cat ~= nil)
            if cat ~= nil then
                if tick._said ~= cat.name then
                    tick._said = cat.name
                    tick:SetUntrusted(cat.name)
                end
                tick:SetChecked(cat.on == true)
                if running then tick:SetReason(own.DEALS_FIXED[1], own.DEALS_FIXED[2])
                else tick:SetReason(nil) end
            end
        end
    end
end

own.watchFixedWords = own.watchSaying("WatchRefusalText", "fixed")

-- A mount off screen lets go of the task its press held (so the visible mount can arm
-- it), takes its values off the tree, drops any stop it showed, and waits for its OnShow.
-- A stop past stage one hands the client its purchase back first, as a reselect does
-- (abandonReviews): disarmed, no press could finish or decline it.
local function releaseHidden(view)
    view.foldedQuery = nil
    if own.confirmDelete and own.confirmDelete.view == view then own.confirmDelete = nil end
    view.dirty = true
    local detail = view.detail
    if type(detail) ~= "table" then return end
    for _, button in ipairs({ detail.buy, detail.buyCommodity }) do
        local phase, stage = call(button, "Phase"), call(button, "Stage")
        if phase == "review" then
            if type(stage) == "number" and stage > 1 then ask("AHBuyCancelPurchase") end
            call(button, "Disarm")
        elseif phase == "armed" and type(stage) == "number" and stage > 1
            and own.updatedClient() then
            -- Complete purchase on a mount off the screen: its purchase is handed back (only
            -- its own, the client's one purchase may be another mount's) and the press stands
            -- down, letting go of the line.
            local ctx = call(button, "Context")
            local quote = ask("AHBuyQuote")
            if type(ctx) == "table" and type(quote) == "table" and quote.taskUid == ctx.taskUid then
                ask("AHBuyCancelPurchase")
            end
            call(button, "Disarm")
        else
            releaseBuy(button)
        end
    end
    clearDetail(detail)
    if view.runStrip ~= nil then
        clearBlock(view.runStrip.progress)
        clearLabel(view.runStrip.pace)
    end
end

-- The Watch tab out of sight holds nothing armed: beyond what any hidden mount lets go
-- of, a press standing armed past its first stage (a commodity at Complete purchase)
-- hands the client its purchase back. A press waiting on the game is left alone: its
-- purchase is on its way, and the lane observes it.
function own.releaseWatchMount(view)
    local detail = view.detail
    if type(detail) == "table" then
        for _, button in ipairs({ detail.buy or false, detail.buyCommodity or false }) do
            local stage = button and call(button, "Stage") or nil
            if type(stage) == "number" and stage > 1 and call(button, "Phase") == "armed" then
                ask("AHBuyCancelPurchase")
                call(button, "Disarm")
            end
        end
    end
    releaseHidden(view)
end

-- A Shopping mount's hide hooks (watchShows) on Retail and WoW Forever: once it is off screen,
-- what its repaint there lets go of is let go of at once, Complete purchase standing on it
-- included.
function own.shopMountHidden(view)
    if not own.updatedClient() or viewIsVisible(view) then return end
    releaseHidden(view)
    own.sighted = own.shopInSight()
end

-- The Watch view's hide hooks (watchShows): whichever fires, once the tab is off screen.
function own.watchMountHidden(view)
    if not viewIsVisible(view) then own.releaseWatchMount(view) end
end

local function repaint(view)
    if not viewIsVisible(view) then
        if view.kind == "watch" then
            own.releaseWatchMount(view)
        else
            releaseHidden(view)
        end
        return false
    end
    view.dirty = false
    if view.list ~= nil then
        pcall(own.prepareEmpty, view)
        -- The SAME provider every time: the list keeps its scroll, filter, sort and
        -- selection; and this view's own column set (own.fitNames).
        if view._columns ~= nil then view.provider.columns = view._columns end
        pcall(view.list.SetProvider, view.list, view.provider)
        -- An empty list's view stands in the middle of the room the list has, which
        -- is the whole section while there is nothing to show beside it.
        call(view.list.stateView, "SetPlacement", "center")
    end
    local watching = view.kind == "watch"
    pcall(watching and own.paintWatchStrip or paintRunStrip, view)
    pcall(paintView, view)
    pcall(watching and own.paintWatchHeader or own.paintHeader, view)
    pcall(paintTitle, view)
    pcall(layoutView, view)
    pcall(mirrorSelection, view)
    pcall(own.hookDrops, view)
    -- A market figure on the pane is retracted the moment the window that licensed
    -- it closes: one callback while shown, stood down when no figure is drawn. Each
    -- figure's age is its own UI.SourceAgeChip's to move (`ownAges`), so a source with
    -- no window to close (WoW Forever's) arms no whole-pane repaint to move them.
    if (view.marketShown or (not watching and own.heldShown))
        and type(UI.ArmPriceRetraction) == "function" then
        pcall(UI.ArmPriceRetraction, view.root, own.retract, true)
    elseif type(UI.StandDownPriceRetraction) == "function" then
        pcall(UI.StandDownPriceRetraction, view.root)
    end
    return true
end

--- Repaint every mounted view. Called by this file's own presses and by the events
--- below; nothing polls.
function BBB:ShoppingRefresh()
    notePlanSequence()
    own.settle()
    -- With the Watch tab on screen Watch searches over the page a Shopping reading read,
    -- whenever that reading landed: it goes before any mount arms a press over it.
    if own.watchViewVisible() then own.watchLetShoppingReadingGo() end
    refillProvider()
    -- A write reached from inside these paints (a box losing the keyboard as its row
    -- hides) repaints on the next frame rather than re-entering this loop.
    local outer = own.inPaint
    own.inPaint = true
    own.watchPaneSeen = nil
    local ok, err = pcall(function()
        for _, view in ipairs(views) do repaint(view) end
    end)
    own.inPaint = outer
    if not ok then error(err, 0) end
    own.settleWatchHit()
    -- A mount on screen hears the client's item names arrive (own.syncItemInfo).
    for _, view in ipairs(views) do
        if viewIsVisible(view) then
            own.syncItemInfo(true)
            break
        end
    end
    -- The dock sizes its companion from this surface's own measurement, which grows
    -- only past the height held for the visit (a stop taller than any seen before).
    own.refitDock()
    return #views
end

-- ── The registration ────────────────────────────────────────────────────────

-- The six UI/Shopping.lua calls by name, bound before anything can be built.
shopping.bindFrames({
    fitPress = fitPress, lineRow = lineRow, fitColumns = fitColumns, fillBand = fillBand,
    clearDetail = clearDetail, paintStopOn = paintStopOn,
})

local function viewFor(container)
    for _, view in ipairs(views) do
        if view.container == container then return view end
    end
    return nil
end

-- The compact mount's held height for the visit (own.noteCompactNeed): what it declares
-- to the dock, and the tallest it has measured, nil once the house closed.
BBB._seams.ShoppingCompactHold = function(container)
    local view = viewFor(container)
    if view == nil then return nil end
    return view.compactDeclared, view.compactLatch
end

-- The dock's compact inner width: the dock's own published number where it ships one.
local function compactWidth()
    return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.SHOPPING_COMPACT_WIDTH
end

local function isCompact(container, mode)
    if mode == "compact" then return true end
    if mode ~= nil then return false end
    local view = viewFor(container)
    return view ~= nil and view.forcedMode == "compact"
end

local entry = {
    -- Inner dimensions, before the dock's chrome: the COMPACT mount (the dock's 380-px
    -- companion) is 356 wide and as tall as its stack needs; a mount in no mode keeps the
    -- wide shape.
    contentWidth = function(container, mode)
        if isCompact(container, mode) then return compactWidth() end
        return BBB:ShoppingListWidth() + themeSpace("md", 8)
            + UI.SHOPPING_DETAIL_MIN_WIDTH
    end,
    contentHeight = function(container, mode)
        if isCompact(container, mode) then
            -- The height held for the visit (own.noteCompactNeed), not the state on
            -- screen: a selection never resizes the dock or moves its tabs.
            local view = viewFor(container)
            return (view and (view.compactDeclared or view.compactNeed))
                or UI.SHOPPING_COMPACT_MIN_HEIGHT
        end
        return UI.SHOPPING_LIST_HEIGHT
    end,
    contentMinimum = true,
    -- The dock's mode call ("compact" for the companion, "wide" for the embedded well); a
    -- window section chooses by its width. Laid out in the call, nothing queued; a mount
    -- off screen is laid out at its next paint.
    layout = function(container, mode)
        local view = viewFor(container)
        if view == nil then return false end
        if mode ~= "wide" and mode ~= "compact" then mode = nil end
        view.forcedMode = mode
        if viewIsVisible(view) then
            pcall(layoutView, view)
        else
            view.dirty = true
        end
        return true
    end,
    build = function(container, host)
        local view = buildView(container, host)
        if view == nil then return false end
        bindLatePainters(view)
        BBB:ShoppingRefresh()
        return true
    end,
    activate = function()
        BBB:ShoppingRefresh()
        return true
    end,
    tabKey = "UI_NAV_SHOPPING",
    tabFallback = "Shopping",
}

if type(UI.RegisterSection) == "function" then
    pcall(UI.RegisterSection, SECTION_ID, entry)
end
if type(UI.RegisterDockSurface) == "function" then
    pcall(UI.RegisterDockSurface, SECTION_ID, entry)
end

-- The Watch tab (WoW Forever): a dock tab with no window section, built as the second
-- kind of this file's view. Registered on every client and inert where Watch's engine
-- did not load: the dock offers the tab, and this builds, only there.
own.watchEntry = {
    contentWidth = entry.contentWidth, contentHeight = entry.contentHeight,
    contentMinimum = true, layout = entry.layout,
    build = function(container, host)
        if not own.watchOffered() then return false end
        local view = buildView(container, host, "watch")
        if view == nil then return false end
        bindLatePainters(view)
        BBB:ShoppingRefresh()
        return true
    end,
    tabKey = "UI_DOCK_TAB_WATCH", tabFallback = "Watch",
}
if type(UI.RegisterDockOnlySurface) == "function" then
    pcall(UI.RegisterDockOnlySurface, "watch", own.watchEntry)
end
