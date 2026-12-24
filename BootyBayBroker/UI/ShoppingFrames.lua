-- The Shopping and Watch tabs' frames: building, layout, clearing and registering with the window
-- and the dock. Session state and prices belong to UI/Shopping.lua, which loads first and shares
-- its names through `BBB._shoppingShared`.

local _, BBB = ...

local UI = BBB.UI

-- The function, not its result: each string is resolved when it is drawn.
local label = BBB.LocaleLabel

-- Taken off BBB so no other addon can rebind Shopping.lua's painters.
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

-- The width of the widest money value the column can show.
local function moneyWidth()
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, width = pcall(UI.MoneyColumnWidth)
        if ok and type(width) == "number" and width > 0 then return width end
    end
    return 96
end

local function textWidth(region)
    if type(UI.TextWidth) ~= "function" or type(region) ~= "table" then return 0 end
    local ok, width = pcall(UI.TextWidth, region, 0)
    if ok and type(width) == "number" then return width end
    return 0
end

local function frameWidth(frame, fallback)
    if type(frame) ~= "table" or type(frame.GetWidth) ~= "function" then return fallback end
    local ok, width = pcall(frame.GetWidth, frame)
    if ok and type(width) == "number" and width > 0 then return width end
    return fallback
end

-- Resolvers, so each caption is read when it is drawn. tests/test_locales.lua reads this form.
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

-- Whether the pane's bar draws money without spaces; the figures beside it follow the bar.
function own.paneTight(bar)
    if type(bar) == "table" and type(bar.MoneyTight) == "function" then
        local ok, tight = pcall(bar.MoneyTight, bar)
        if ok and type(tight) == "boolean" then return tight end
    end
    return false
end

-- Every figure on the pane takes the money form its bar draws.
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
-- `db.profile.shopping` stays out of `DB_DEFAULTS`: AceDB strips fields equal to their default at
-- logout, so a saved choice equal to it would read back as never chosen.

local function profileSection()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "shopping")
    if not ok or type(section) ~= "table" then return nil end
    return section
end

local COLUMN_SET = {}
for _, token in ipairs(UI.SHOPPING_COLUMNS) do COLUMN_SET[token] = true end

-- The stored list comes from disk: unknown and repeated tokens are dropped, and an empty result
-- falls back to the default columns.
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

--- A fresh list each call, so no caller can change the stored one through it.
function BBB:ShoppingColumns()
    local section = profileSection()
    local chosen = section and validateColumns(section.columns) or nil
    if chosen ~= nil then return chosen end
    local out = {}
    for index, token in ipairs(UI.SHOPPING_DEFAULT_COLUMNS) do out[index] = token end
    return out
end

function BBB:ShoppingListWidth()
    local section = profileSection()
    local stored = section and tonumber(section.listWidth) or nil
    -- NaN compares false against every bound, so the clamp would let it through.
    if stored == nil or stored ~= stored then return UI.SHOPPING_LIST_WIDTH end
    if stored < UI.SHOPPING_LIST_MIN_WIDTH then return UI.SHOPPING_LIST_MIN_WIDTH end
    if stored > UI.SHOPPING_LIST_MAX_WIDTH then return UI.SHOPPING_LIST_MAX_WIDTH end
    return math.floor(stored)
end

-- ── The difference a stop shows ─────────────────────────────────────────────

-- The buy lane's refusals that mean the same as one of the difference panel's reasons. Any other
-- refusal is said in the lane's own sentence.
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

-- What moved in a listing decides the reason. A field missing here (seller, auction id, sale state)
-- means the listing is gone.
DIFF.moved = {
    buyoutCopper = "price_changed", count = "qty_changed", itemId = "item_changed",
    quoteTotal = "price_changed",
}

--- The difference panel's reason for a refusal, or nil where the lane's own sentence is said
--- instead.
function UI.ShoppingDiffReason(reason, detail)
    if type(reason) ~= "string" then return nil end
    -- At a neutral auction house the realm did match, so "built for another realm" would be wrong.
    if reason == "not_available_here" and type(detail) == "table"
        and detail.cause == "neutral_house" then
        return nil
    end
    if reason == "listing_moved" and type(detail) == "table" then
        return DIFF.moved[detail.field] or DIFF.reason[reason]
    end
    return DIFF.reason[reason]
end

-- Refusal fields onto the panel's own field keys. The panel cannot label a field missing here, so
-- none is drawn.
DIFF.field = {
    buyoutCopper = "totalPrice", total = "totalPrice", maxTotal = "totalPrice",
    quoteTotal = "totalPrice", unit = "unitPrice",
    count = "qty", quantity = "qty", eligible = "qty",
    seller = "slot", saleStatus = "slot", auctionId = "slot",
    itemId = "item",
    money = "funds",
    revision = "planFreshness",
}

DIFF.kind = { revision = "count" }

-- An auction id and a sale-state code mean nothing to a player, so neither is drawn.
DIFF.unshown = { auctionId = true, saleStatus = true }

-- Whether the purse covered the cost at the read and no longer does; only then is there a before
-- and after.
function own.fundsFell(detail, ctx)
    local cost = type(detail) == "table" and tonumber(detail.was) or nil
    local atRead = type(ctx) == "table" and tonumber(ctx.fundsAtRead) or nil
    return cost ~= nil and atRead ~= nil and atRead >= cost
end

BBB._seams.ShoppingDiffField = function(field)
    if type(field) ~= "string" then return nil end
    return DIFF.field[field]
end

-- The fields one stop draws, or nil. Each is a before and after of the same quantity, except a max
-- price stop, which sets the max price against the cost.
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
        -- Drawn as a before and after, the limit on the whole purchase would read as a max price
        -- that moved. The lane's sentence names both figures.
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
    -- The player edited this line on their own list after the pane was drawn.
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
    -- Name both items: a pair of item ids tells a player nothing.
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

-- A purse that never held the cost gets no reason; the lane's sentence names both figures.
function own.diffFor(reason, detail, ctx)
    local diffReason = UI.ShoppingDiffReason(reason, detail)
    if reason == "insufficient_funds" and not own.fundsFell(detail, ctx) then
        diffReason = nil
    end
    return { reason = diffReason, fields = diffFields(reason, detail, ctx) }
end

-- ── The acknowledgements ────────────────────────────────────────────────────

-- The age and the allowance in the stale max price question. The age keeps a lower unit the shared
-- form would drop ("1 h 30 s ago"), or it would read as equal to the allowance it has passed.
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

-- The question a prompt asks, as a resolver, or nil.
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

-- Sizes a button to its caption, between a floor and a ceiling.
local function fitPress(button, floor, ceiling, region)
    if type(button) ~= "table" then return nil end
    local width = math.floor(textWidth(region or button.caption) + 2 * LAYOUT.PRESS_PADDING + 0.5)
    if width < floor then width = floor end
    if ceiling ~= nil and width > ceiling then width = ceiling end
    call(button, "SetWidth", width)
    return width
end

-- Sizes a button to the widest caption it can carry, so it never changes width.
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

-- A stack child that only positions one line of regions. The layout sets `_shopHeight`, and the
-- stack reads it through `ContentHeight`.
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
    -- In the window the band already stands on the listings' well, and a second one would look like
    -- a recess in a recess.
    if detail.well == nil then band.well = UI.Frame(band, { material = "well" }) end
    local host = band.well or band
    detail.bandHost = host
    detail.bandHead = {}
    detail.band = {}
    -- Never shown: it measures the ladder's mark words.
    detail.markProbe = UI.Label(host, { font = "small" })
    call(detail.markProbe, "Hide")
    -- Every column is built, chosen or not: the client cannot destroy a frame, so rebuilding on
    -- each change would leak regions. The paint clears the ones not shown.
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
            -- The tests read the cells by this name.
            detail["band" .. index .. token] = cell
        end
        -- For the price steps on Retail and WoW Forever: a word marking the step, and a button over
        -- the row that picks it.
        row.mark = UI.Label(host, { font = "small", color = "text.mid", cell = true,
            width = 72, justify = "LEFT" })
        call(row.mark, "Hide")
        detail["band" .. index .. "mark"] = row.mark
        -- The button has no ground, which would cover the cells; its hover light is a texture
        -- beneath them.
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

-- The grid publishes each row under its id, so an id must not match a field the grid already has.
own.FIELD = { qty = "qtyField", cap = "capField", market = "market", buyout = "buyout" }

-- The market line's two figures, in drawing order. `ageRow` holds the source and age when they
-- stand under the figure, `field` is the quote's field, `figure` tells the chip whose age to say,
-- and `press` saves the figure as the max price.
own.FIGURES = {
    { grid = "marketGrid", ageRow = "marketAgeRow", id = own.FIELD.market,
      field = "market", figure = "market", press = "useMarket", label = TEXT.marketLabel },
    { grid = "buyoutGrid", ageRow = "buyoutAgeRow", id = own.FIELD.buyout,
      field = "buyout", press = "useBuyout", label = TEXT.buyoutLabel, gap = "xs" },
}

-- Room for the warning mark before the line under the max price box, so the warning is not said by
-- colour alone.
own.HINT_GLYPH_ROOM = 16

-- Takes the pointer's motion only, so clicks pass through, except on a client that cannot set
-- motion apart from the mouse.
function own.setHover(frame, on)
    if type(frame) ~= "table" or frame._shopHover == on then return end
    frame._shopHover = on
    if call(frame, "SetMouseMotionEnabled", on) == false then
        call(frame, "EnableMouse", on)
    end
end

-- A pane too short to put the source and age under their figure keeps them beside it, where they
-- can be cut; the hover then says them whole.
function own.hoverAge(grid, spec)
    if type(UI.AttachTooltip) ~= "function" or type(grid) ~= "table" then return false end
    -- Read the drawn text, not the chip's own fields: the test harness keeps its shown flag under
    -- the same name.
    return (pcall(UI.AttachTooltip, grid, {
        -- As drawn, because a line for any variant words the label differently.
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

-- Hides the figures, their age rows and the ratio's row together.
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

-- The max price box's usual width; it widens where its placeholder needs more.
own.CAP_BOX_WIDTH = 104

function own.fitCapBox(box, row)
    local placeholder = box and box.placeholder
    if placeholder == nil then return end
    -- Coin boxes draw no placeholder, so their own width decides.
    if type(UI.MoneyInCoins) == "function" and UI.MoneyInCoins(box) then
        local coins = UI.MoneyInputWidth(box, own.CAP_BOX_WIDTH)
        if type(row) == "table" and row.controlWidth ~= coins then row.controlWidth = coins end
        return
    end
    local boxWidth = frameWidth(box, own.CAP_BOX_WIDTH)
    -- Taken from the anchors, because the placeholder has no resolved width until the box is first
    -- placed.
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
    -- The grid places the box at its row's `controlWidth`.
    if type(row) == "table" and row.controlWidth ~= want then row.controlWidth = want end
end

-- Shows the amount read from an unsaved draft beside the box. With no amount it hides, because its
-- dash beside an empty box reads as a price.
function own.echo(editRow, copper)
    local echo = editRow and editRow.capEcho
    if echo == nil then return end
    local row = taskByUid(own.editorKey)
    local saved = isLocal(row) and row.capCopper or nil
    local drafting = own.capDraftBox ~= nil and own.capDraftBox == editRow.cap
        and copper ~= saved
    -- Coin boxes already show the amount.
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

-- Where the saved max price came from and when it was set.
function own.paintCapSource(editRow, task)
    local source = editRow and editRow.capSource
    if source == nil then return end
    if not isLocal(task) or task.capCopper == nil then
        -- What the leveling route counted one at, on a line its press wrote.
        if own.paintCounted ~= nil and own.paintCounted(source, task) then return end
        -- Coin boxes draw no placeholder, so its words go on this line.
        if isLocal(task) and editRow._capHint ~= nil and type(UI.MoneyInCoins) == "function"
            and UI.MoneyInCoins(editRow.cap) then
            setResolver(source, editRow._capHint)
        else
            clearLabel(source)
        end
        return
    end
    local from = ask("ShoppingCapFrom", task)
    -- A deal's names when the figures behind it were read, which is not when the press wrote it.
    local age = from ~= "deal" and task.capSetAt and ask("ScanAgeText", task.capSetAt) or nil
    setResolver(source, function() return TEXT.localCapSource(from, age) end)
end

-- ── The list header: the picker, the add box, and the list's own buttons ────
function own.pressHeight(view)
    local dock = type(view) == "table" and view.dock
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.control) == "function" then
        local ok, height = pcall(theme.control, dock and "md" or "lg")
        if ok and type(height) == "number" and height > 0 then return height end
    end
    return dock and 22 or LAYOUT.PRESS_HEIGHT
end

-- The narrowest and widest the picker's open list gets; at the widest a longest name and its count
-- still fit whole.
own.PICKER_WIDTH = 160
own.PICKER_MAX = 480

-- Whether `holder`, the edit box with the keyboard, is this view's finder box or its Quantity or
-- Max price field.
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
    -- field this mount lays out beside New list and the list's menu.
    if own.buildMenuPress ~= nil then newWidth = newWidth + themeSpace("sm", 4) + press end
    local column = BBB:ShoppingListWidth()
    local mount = view.dock and call(view.host, "Mode")
    if view.dock and mount ~= "embedded" and mount ~= "pane" then
        column = tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.SHOPPING_COMPACT_WIDTH
    end
    header.picker = UI.Dropdown(header, {
        dynamic = true, items = {}, width = own.PICKER_WIDTH, height = press,
        popupWidth = math.max(own.PICKER_WIDTH, column - newWidth - themeSpace("md", 8)),
        popupMaxWidth = own.PICKER_MAX,
        -- Room for every choice: with fewer rows the player would have to scroll to find a list.
        maxRows = 2 + (tonumber(BBB.SHOPPING_LOCAL_LISTS_MAX) or 50),
        onSelect = function(id) BBB:ShoppingPickList(id) end,
    })
    if header.picker ~= nil then
        -- The tests read the picker's words by the first name.
        header.picker.word = call(header.picker, "EnsureCaption")
        header.popup = header.picker.popup
    end

    -- On Retail and WoW Forever the box is the finder (UI/WatchFinder.lua): a typed name or
    -- number lists matches over the list, and a pick puts the line on it and reads it
    -- (own.findPick), as many as the amount typed beside it; a list pasted or typed into it goes on
    -- a list whole (own.takeList). A shift-click reaches it while the tab is in view and no edit box
    -- holds the keyboard but its own, Quantity's or Max price's (own.holdsKeyboard), so a run of
    -- shift-clicks adds a line each. On WoW Forever it finds gear by its versions, as Watch's
    -- does. Elsewhere it is the drop target, taking links alone.
    if not view.twin and own.updatedClient() and type(UI.WatchFinder) == "function" then
        local ok, finder = pcall(UI.WatchFinder, header, {
            height = press, listParent = root, hostPlaces = true,
            badges = false, byItem = not own.versionLines(), releaseHidden = true,
            heldPrices = function() return ask("GetGameVersion") == "forever" end,
            amounts = true, goodsFirst = true, recipes = true,
            placeholder = TEXT.findPlaceholder, hint = TEXT.findHint,
            figure = own.versionLines() and own.versionFigure or nil,
            onPick = function(itemId, link, suffix, qty)
                return own.findPick(itemId, link, suffix, qty)
            end,
            onList = function(list) return own.takeList(list) end,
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

    -- Captioned, because an empty field under the picker reads as a second list menu.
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

    -- The list's own presses: on Retail and WoW Forever one menu beside New list holds them
    -- (UI/ShoppingMenu.lua).
    if own.buildMenuPress ~= nil then
        own.buildMenuPress(view, header)
    else
        own.buildListPresses(view, header)
    end
    -- Two buttons on our own frame, not a StaticPopup, which is shared Blizzard state: one asks,
    -- the red one deletes.
    header.deleteConfirm = UI.Button(header, {
        kind = "danger", width = 80, height = press,
        key = "SHOP_LIST_DELETE", fallback = "Delete",
        onClick = function() own.deletePress(view, true) end,
    })
    fitPress(header.deleteConfirm, 60, 140)
    header.copy = UI.Button(header, {
        kind = "secondary", width = 140, height = press,
        key = "SHOP_LIST_COPY", fallback = "Copy to my lists",
        onClick = function() BBB:ShoppingCopySynced() end,
    })
    fitPress(header.copy, 110, 220)

    -- The confirm sentence and the message line, both wrapping; on Retail and WoW Forever the
    -- question may take the row under its own, and the message is one line whose room the header
    -- always keeps, the whole on its hover.
    local oneLine = own.updatedClient()
    header.confirm = UI.TextBlock(header, { maxLines = oneLine and 3 or 2, font = "small",
        color = "text.hi" })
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

-- The list's name asked for in the box, for a rename.
function own.renamePress(view)
    own.editing = { mode = "rename", listId = own.contextListId() }
    own.confirmDelete = nil
    BBB:ShoppingRefresh()
    call(view.header and view.header.nameBox, "SetFocus")
end

-- The Classic manifests' four presses on the list showing, in a row over it.
function own.buildListPresses(view, header)
    local press = view.press
    header.rename = UI.Button(header, {
        kind = "ghost", width = 80, height = press,
        key = "SHOP_LIST_RENAME", fallback = "Rename",
        onClick = function() own.renamePress(view) end,
    })
    fitPress(header.rename, 60, 140)
    header.delete = UI.Button(header, {
        kind = "ghost", width = 80, height = press,
        key = "SHOP_LIST_DELETE", fallback = "Delete",
        onClick = function() own.deletePress(view, false) end,
    })
    fitPress(header.delete, 60, 140)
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

-- A list's name comes from disk. Widgets clean such text themselves, but a tooltip line does not,
-- so it goes through `BBB.SafeEcho` here. No cleaner, no line.
function own.safeText(text, bytes)
    local echo = BBB.SafeEcho
    if type(echo) ~= "function" or type(text) ~= "string" then return nil end
    local ok, safe = pcall(echo, text, bytes or UI.UNTRUSTED_DEFAULT_BYTES or 480)
    if ok and type(safe) == "string" and safe ~= "" then return safe end
    return nil
end

function own.tipLine(tip, role, text)
    if type(UI.TooltipLine) == "function" then return UI.TooltipLine(tip, role, text) end
    return (pcall(tip.AddLine, tip, text))
end

-- The other lists the item is on, one to a tooltip line. The names were already cleaned at paint.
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

-- A wrapped line's height at its current width, for at most `maxLines` lines; 0 with no words.
function own.linesHeight(region, maxLines)
    if type(UI.TextHeight) ~= "function" then return 0 end
    local ok, height = pcall(UI.TextHeight, region, 0)
    if not ok or type(height) ~= "number" or height <= 0 then return 0 end
    local line = call(region, "GetLineHeight")
    if type(line) ~= "number" or line <= 0 then line = LAYOUT.STRIP_LINE_HEIGHT end
    return math.ceil(math.min(height, (maxLines or 1) * line))
end

-- A frame wearing `material` around an inner stack of the pane's rows, set in by a pad. Its height
-- is the rows and both pads, or `_shopFill` where the layout holds it taller.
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

-- The sentence is centred in the well, or in the room under the stock buttons while they show, so
-- it never crosses them.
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
    -- The sentence is placed off the rows, which just moved with the pad.
    own.standPrompt(detail)
end

-- A pad of 0 hides both grounds and sets the rows at the pane's own edges.
function own.setSurfaces(detail, pad)
    own.setSurfacePad(detail, pad)
    for _, surface in ipairs({ detail.card or false, detail.well or false }) do
        if surface and surface._shopWorn ~= (pad > 0) then
            surface._shopWorn = pad > 0
            call(surface.surface, "SetShown", pad > 0)
        end
    end
end

function own.surfacePad(detail)
    local surface = detail.card or detail.well
    return surface ~= nil and surface._shopPad or 0
end

-- ── Watch's buttons (WoW Forever) ───────────────────────────────────────────
-- Click handlers only: no timer, frame script or event may start Watch.

function own.watchStartPress(view)
    if own.watchSettling(own.watchStartMovedAt) then return end
    if own.dealsShown() then
        local box = view.header and view.header.profitBox
        if own.watchFocused(box) then call(box, "ClearFocus") end
        if own.dealsSaid then return BBB:ShoppingRefresh() end
    end
    local started = BBB:WatchStart()
    -- A refused start repaints, so the grey button and its reason show why.
    if not started then BBB:ShoppingRefresh() end
end

function own.watchStopPress()
    own.watchStartMovedAt = own.watchNow()
    BBB:WatchStop("player")
end

-- Watch's buttons take each other's place, so a click just after a change (the second of a double
-- click) was aimed at the old one and is dropped.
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
    -- Not this one stands where Stop watching stood a moment ago, so a click during the listing's
    -- dwell was not meant for it.
    local dwell = type(hit) == "table" and hit.dwell or nil
    if type(dwell) == "table" then
        local now = own.watchNow()
        if dwell.at == nil or (now ~= nil and now - dwell.at < (tonumber(dwell.seconds) or 0)) then
            return
        end
    end
    BBB:WatchDismiss()
end

-- Only ever stops Watch, and ignores a double click on Start watching.
function own.watchTogglePress()
    if own.watchSettling(own.watchToggleMovedAt) then return end
    local state = ask("WatchState")
    if type(state) == "table" and state.running == true then own.watchStopPress() end
end

-- A click just after Start watching or Stop watching (the second of a double click) changes
-- nothing. Nor does one within the dwell after a listing ended: the switches come up where Not this
-- one and Buy next stood, and players press Buy next repeatedly. The box then goes back to what the
-- setting says.
function own.watchSwitchPress(id, on)
    if own.watchSettling(own.watchStartMovedAt)
        or own.watchSettling(own.watchHitEndedAt, tonumber(BBB.AHW_DWELL) or 1)
        or BBB:SetPreference(id, on) ~= true then
        BBB:ShoppingRefresh()
    end
end

function own.dealsModePress(id)
    BBB:SetWatchMode(id)
    own.scheduleRefresh()
end

function own.dealsTickPress(id, on)
    BBB:SetWatchDealsCategory(id, on)
    own.scheduleRefresh()
end

-- Enter, or the keyboard leaving the box, saves the amount. A refused amount stays in the box with
-- its reason; an empty box restores the saved one.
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

-- The same two settings as on the Settings page, shown under Watch's idle pane.
function own.buildWatchSwitches(view, detail)
    if view.kind ~= "watch" or not own.watchOffered() or type(UI.CheckBox) ~= "function" then
        return
    end
    local row = lineRow(detail, 0)
    if row == nil then return end
    detail.watchSwitches = row
    local height = themeRow("header", 22)
    row._switchHeight = height
    -- A short word on the row; the Settings page's full caption on the hover.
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

function own.layoutWatchSwitches(detail)
    local row = detail.watchSwitches
    if row == nil then return end
    local live = detail._switchesLive == true
    setShown(row, live)
    row._shopHeight = live and 2 * (row._switchHeight or 0) or 0
end

-- On a pane too short the switches go before a list row does, since the Settings page also has
-- them. Answers whether they were up.
function own.dropWatchSwitches(detail)
    local row = detail.watchSwitches
    if row == nil or not shownFlag(row) then return false end
    setShown(row, false)
    row._shopHeight = 0
    return true
end

-- A text region takes no pointer, so a frame over the line carries the hover.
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

-- For a deal on the Watch tab, in the editor's place.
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
    detail._kind = view.kind
    -- Under this name so the tests' walk over the container reaches the pane.
    view.container.detail = detail

    -- The stack reads this spec again on every reflow; `own.fitIdle` changes the height in it.
    detail.state = UI.StateView(detail, { height = LAYOUT.STATE_HEIGHT, well = true })
    detail._stateSpec = { height = LAYOUT.STATE_HEIGHT }
    detail:Add(detail.state, detail._stateSpec)
    own.buildWatchSpendHover(view, detail)
    own.buildWatchSwitches(view, detail)

    detail.item = UI.ItemCell(detail, { height = LAYOUT.ITEM_HEIGHT, size = LAYOUT.ITEM_ICON,
        font = "head" })
    detail:Add(detail.item, { height = LAYOUT.ITEM_HEIGHT })

    -- In the window the item's rows stand on a card and the auction house's answers on a well; in a
    -- dock every row stands directly on the pane's stack.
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

    -- Two lines, because a synced task's title from the website runs longer than a list's name.
    detail.listName = UI.TextBlock(block, { maxLines = 2, font = "small",
        color = "text.mid" })
    block:Add(detail.listName, { measure = true })

    -- On its own line, because joined to a long list name it was cut off.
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

    -- Folds onto two lines where one cannot hold all three.
    local identity = lineRow(block, LAYOUT.LINE_HEIGHT)
    detail.identity = identity
    block:Add(identity, { measure = true })
    identity.quantity = UI.Label(identity, { font = "body", color = "text.hi" })
    identity.stock = UI.Label(identity, { font = "small", color = "text.mid" })
    identity.remaining = UI.Label(identity, { font = "small", color = "text.mid",
        justify = "RIGHT" })
    detail.quantity, detail.stock, detail.remaining =
        identity.quantity, identity.stock, identity.remaining

    local editorRegions = own.buildEditor(detail, block)
    own.buildDealBlock(view, detail, block)
    if view.feed ~= nil then view.feed:buildBlock(detail, lineRow(block, 0), block) end

    local capRow = lineRow(block, LAYOUT.LINE_HEIGHT)
    detail.capRow = capRow
    detail._capSpec = { measure = true }
    block:Add(capRow, detail._capSpec)
    capRow.capLabel = UI.Label(capRow, { font = "small", color = "text.mid" })
    capRow.cap = UI.MoneyText(capRow, { mode = "table", justify = "LEFT", pad = false })
    -- Says that the task list set this price, so it never reads as this item's current price.
    capRow.capSource = UI.SourceAgeChip(capRow, {
        lead = function() return label("AUC_PLAN_TERMS", "set by your task list") end,
    })
    -- The most the whole purchase may cost, where the plan sets one. The buy lane refuses past it
    -- however cheap each unit is.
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
    -- The well's only sentence before a search; a dock has no well.
    if detail.well ~= nil then
        detail.prompt = UI.StateView(detail.well, { placement = "center",
            inset = themeSpace("xs", 2),
            point = { { "TOPLEFT", detail.well, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", detail.well, "BOTTOMRIGHT", 0, 0 } } })
        call(detail.prompt, "Hide")
        -- Without this the empty next-step row runs past a one-line well.
        call(detail.prompt and detail.prompt.nextStep, "Hide")
        -- The well must hold at least this sentence, and it stands under the stock buttons where
        -- they show.
        local natural = detail.well.ContentHeight
        function detail.well.ContentHeight(well)
            local height = natural(well)
            local prompt = detail.prompt
            if prompt ~= nil and shownFlag(prompt) and prompt.because ~= nil then
                local need = UI.TextHeight(prompt.because, 0) + 2 * themeSpace("xs", 2)
                if shownFlag(detail.stockRow) then
                    need = need + (well._shopNatural or 0)
                end
                -- Counted into the natural height, because `own.fillWell` adds its fill on top of
                -- it; otherwise the bar stops short of the pane's foot.
                if need > (well._shopNatural or 0) then well._shopNatural = need end
                if need > height then height = need end
            end
            return height
        end
    end

    -- Plain buttons, because a confirming one would read as another way to buy: one only lowers
    -- what is left to buy, the other skips the line.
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
    fitPress(stockRow.alreadyStocked, tonumber(UI.BUTTON_FIT_FLOOR) or 64, 220)
    detail.reduce, detail.alreadyStocked = stockRow.reduce, stockRow.alreadyStocked

    -- A plain button, because nothing is bought. It has its own row because the bar would cut its
    -- caption, and stands under the bar, after the sentence it answers.
    local tryRow = lineRow(detail, view.press)
    detail.tryRow = tryRow
    tryRow.tryAgain = UI.Button(tryRow, {
        kind = "secondary", width = 260, height = view.press,
        -- AHBuy.lua's own key.
        key = "AH_BUY_TRY_AGAIN", fallback = "I checked my mail, start over",
        onClick = function()
            -- On a feed's tab it comes up by itself where Not this one stood: a click meant for that one.
            if view.feed ~= nil and own.watchSettling(detail._unsureAt) then return end
            BBB:ShoppingAcknowledge()
        end,
    })
    fitPress(tryRow.tryAgain, 160, 356)
    call(tryRow.tryAgain, "SetPoint", "TOPLEFT", tryRow, "TOPLEFT", 0, 0)
    detail.tryAgain = tryRow.tryAgain

    detail.quoteLine = UI.TextBlock(offers, { maxLines = 2, font = "small",
        color = "text.mid" })
    offers:Add(detail.quoteLine, { measure = true })
    -- On Retail and WoW Forever the auction house's pane keeps the quote line's room while a line
    -- is picked, so an arriving quote moves nothing.
    if own.updatedClient() then
        detail.quoteRoom = UI.Frame(offers, {})
        detail._quoteRoomSpec = { height = 0 }
        offers:Add(detail.quoteRoom, detail._quoteRoomSpec)
        call(detail.quoteRoom, "Hide")
        detail.quoteProbe = UI.TextBlock(offers, { maxLines = 2, font = "small",
            color = "text.mid" })
        call(detail.quoteProbe, "Hide")
    end

    -- The room the rows leave goes into the gap before the bar (`own.barGap`), because a stack's
    -- fill is measured against its last height and would be a frame late.
    detail.spacer = UI.Frame(detail, {})
    detail:Add(detail.spacer, { fill = true, min = 0 })

    -- The bar may gain or lose a row after the paint (combat, a stale reading). `OnHeight` then
    -- lays the pane out again, but never from inside this file's own paint.
    detail.bar = UI.ActionBar(detail, { family = "buy", contextYields = true, splitName = true,
        -- Watch's states, and a feed's, swap Enable Buy next and Buy next: one place for both.
        tryAtPrimary = view.kind == "watch" or view.feed ~= nil,
        -- Names the button that comes back after combat; on a row the player buys by hand no Buy
        -- next comes back, so the shared line stands.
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
    -- Read again on every reflow; the layout sets the gap in it.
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
    -- On a feed's tab it stands between two presses on every row's bar (own.feedPresses): one word, and the
    -- rest on its hover.
    if view.feed ~= nil and detail.search ~= nil then
        detail.search:SetKey("UI_SEARCH_PLACEHOLDER_SHORT", "Search")
        detail.search._hintFn = function() return label("SHOP_SEARCH", "Search this item") end
        fitPress(detail.search, 56, secondaryMax)
    end

    -- A page load is a search, not a purchase, so this is a plain button.
    detail.loadPage = UI.Button(secondarySlot, {
        kind = "secondary", width = 110,
        onClick = function() BBB:ShoppingLoadPage() end,
    })
    if detail.loadPage ~= nil then
        detail.loadPage.word = UI.Label(detail.loadPage, { font = "body",
            color = "text.hi", justify = "CENTER" })
        call(detail.loadPage.word, "SetPoint", "CENTER", detail.loadPage, "CENTER", 0, 0)
        -- Sized once for a two-digit page, then cleared: a number left on a hidden button is still
        -- on the pane.
        setResolver(detail.loadPage.word, function() return TEXT.loadPage(98) end)
        fitPress(detail.loadPage, 100, secondaryMax, detail.loadPage.word)
        clearLabel(detail.loadPage.word)
    end

    -- A plain button: accepting a fact is not the purchase. The paint sets the caption for each
    -- question.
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

    detail.skip = UI.Button(tertiarySlot, {
        kind = "ghost", width = 70, caption = "SKIP",
        onClick = function() BBB:ShoppingSkip() end,
    })
    fitPress(detail.skip, 60, UI.ACTION_BAR_TERTIARY_MAX or 200)

    -- The same search once a row is ready to buy; a second button, because one belongs to the slot
    -- it was built in.
    detail.searchAgain = UI.Button(tertiarySlot, {
        kind = "secondary", width = 150,
        key = "SHOP_SEARCH", fallback = "Search this item",
        onClick = function() own.searchHere() end,
    })
    fitPress(detail.searchAgain, 110, UI.ACTION_BAR_TERTIARY_MAX or 200)

    -- Turns down a quote that rose while Complete purchase waited. The client's pending purchase is
    -- cancelled and nothing is bought.
    detail.dontBuy = UI.Button(tertiarySlot, {
        kind = "ghost", width = 90,
        key = "SHOP_DONT_BUY", fallback = "Don't buy",
        onClick = function() BBB:ShoppingDeclineQuote() end,
    })
    fitPress(detail.dontBuy, 70, UI.ACTION_BAR_TERTIARY_MAX or 200)

    -- Lets Watch's listing go for this visit, and Watch goes on. Buys nothing.
    if view.kind == "watch" and own.watchOffered() then
        detail.watchDismiss = UI.Button(tertiarySlot, {
            kind = "ghost", width = 110,
            key = "SHOP_WATCH_DISMISS", fallback = "Not this one",
            onClick = function() own.watchDismissPress(detail) end,
        })
        fitPress(detail.watchDismiss, 80, UI.ACTION_BAR_TERTIARY_MAX or 200)
    elseif view.feed ~= nil then
        detail.watchDismiss = UI.Button(tertiarySlot, {
            kind = "ghost", width = 110,
            key = "SHOP_WATCH_DISMISS", fallback = "Not this one",
            onClick = function() own.feedDismiss(detail) end,
        })
        fitPress(detail.watchDismiss, 80, UI.ACTION_BAR_TERTIARY_MAX or 200)
        if detail.watchDismiss ~= nil then
            detail.watchDismiss._hintFn = function() return view.feed:dismissHint() end
        end
    end

    for _, press in ipairs({ detail.search, detail.loadPage, detail.ack, detail.skip,
        detail.searchAgain, detail.dontBuy, detail.watchDismiss or false }) do
        call(press, "Hide")
    end

    -- Everything a paint clears and hides before it shows its state's parts.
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

-- ── The run strip ───────────────────────────────────────────────────────────
-- It stands under the list so the first row stays first. The compact mount has the button in its
-- header instead.
function own.runPress()
    local state = BBB:ShoppingRunState()
    if state.running then
        BBB:ShoppingRunStop()
        return
    end
    -- On a list with nothing left to buy the press reads Start over (UI/ShoppingMenu.lua).
    if own.overPress ~= nil and own.overPress() then return end
    -- The button stays offered because a later press can work, so a refusal must say why.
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

    -- On the Watch tab the button is Watch's own Start or Stop, one width for both words so it
    -- never moves.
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
                own.overPress ~= nil and { "SHOP_RUN_OVER", "Start over" } or nil,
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
-- The window's title row only; in the dock the tab names the section.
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

-- Laid out here, not queued: a size change alters only positions, so it needs no paint and no
-- timer. A hidden mount is laid out when it is next painted.
local layoutView

local function onRootSize(self, width, height)
    self._shopW, self._shopH = tonumber(width), tonumber(height)
    local view = self._shopView
    if view == nil then return end
    -- The panes do not exist yet; the build's own refresh lays them out at this size.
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

-- A mount that changed while hidden is painted in its OnShow. The host's frames are hooked too,
-- because the client may send OnShow only to the frame whose own flag changed.
local function onMountShown(view)
    if view.dirty and viewIsVisible(view) then
        -- A listing left standing starts its dwell again.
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
            -- Hiding the tab lets go of Watch's listing press, or of a Shopping mount's pending
            -- purchase.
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

-- The shared empty view with this tab's own words. Each row is a resolver, so one model can say "no
-- list yet" and later "this list is empty".
local function emptyListModel(view)
    local model = {}
    local shared = type(UI.StateModel) == "function"
        and select(2, pcall(UI.StateModel, "empty", SECTION_ID)) or nil
    if type(shared) == "table" then
        for key, value in pairs(shared) do model[key] = value end
    end
    -- Its own key: for a section in the dock the shared title speaks of the hand-off.
    model.titleResolver = function()
        return label("UI_SECTION_EMPTY_TITLE_SHOPPING", "Nothing to buy")
    end
    -- The shared next step points at the website; here the player needs the one thing to do in the
    -- game.
    model.becauseResolver = function() return "" end
    -- With no list, a Classic client's box above says how to start one in its own placeholder.
    model.nextResolver = function()
        if #own.lists() == 0 and not own.updatedClient() then return "" end
        return TEXT.emptyListNext()
    end
    view.newListAction = {
        captionResolver = CAPTION.NEW_LIST,
        onClick = function() own.newListPress(view) end,
    }
    return model
end

function own.newListPress(view)
    own.editing = { mode = "new" }
    own.confirmDelete = nil
    own.say(nil)
    BBB:ShoppingRefresh()
    call(view.header and view.header.nameBox, "SetFocus")
end

-- Set before the list repaints, which is when it reads the model. The header hides its own New list
-- button while this one shows.
function own.prepareEmpty(view)
    local model = view.emptyModel
    if model == nil then return end
    model.action = own.emptyOffersNewList() and view.newListAction or nil
end

function own.watchEmptyModel()
    return {
        becauseResolver = function()
            return label("SHOP_WATCH_EMPTY", "Add an item with the box above.")
        end,
    }
end

-- The list comes back where the results stood, so `watchPickedAt` lets it ignore the second click
-- of a double click.
function own.watchPick(itemId, link, suffix)
    local key, code = BBB:ShoppingWatchAdd(itemId, link, suffix)
    if key ~= nil then own.watchPickedAt = own.watchNow() end
    return key ~= nil, code
end

-- The words typed as a phrase to watch, and what its row in the finder says of the list; nil for none.
function own.watchPhraseWord(text, items)
    local phrase, held = ask("ShoppingLocalWatchPhraseOf", text)
    -- What stacks is watched as itself: no phrase finds it.
    local other = items[1] == nil
    for _, itemId in ipairs(items) do other = other or ask("WatchItemStacks", itemId) ~= true end
    if phrase == nil or not other then return nil end
    local list = own.watchList()
    local full = list ~= nil and #list.lines >= (tonumber(BBB.AHW_MAX_LINES) or 10)
    return phrase, held ~= nil and "listed" or full and "full" or "add"
end

function own.watchPhrasePick(text)
    local key = BBB:ShoppingWatchPhrase(text)
    if key ~= nil then own.watchPickedAt = own.watchNow() end
    return key ~= nil
end

own.WATCH_FIND_WORDS = {
    loading = function()
        return label("SHOP_WATCH_FIND_MORE_LOADING", "Reading more names…")
    end,
    capped = function()
        return label("SHOP_WATCH_FIND_MORE", "More matches: type more of the name.")
    end,
    none = function() return label("SHOP_WATCH_FIND_NONE", "No match.") end,
}

-- The finder; while Watch runs, a line saying the list is fixed and the Stop button take its place.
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
            phraseWord = own.watchPhraseWord, onPhrase = own.watchPhrasePick,
            onChange = function() own.scheduleRefresh() end,
        })
        if ok and type(finder) == "table" and type(finder.box) == "table" then
            header.finder, view.finder = finder, finder
            -- Under these names so the tests' walk over the container reaches them.
            view.container.finder, view.container.finderList = finder, finder.list
            -- A drag released over the watch list also lands in this box.
            header.drop = finder.box
            -- The message under the box stands until the player next types in it.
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
    -- Never shown: it measures the finder's own lines.
    header.messageRoom = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.mid" })
    call(header.fixedLine, "Hide")
    call(header.message, "Hide")
    call(header.messageRoom, "Hide")
    own.buildDealsHead(view, root, header)
    return header
end

-- Deals' part of the Watch tab: the mode choice, the minimum profit in the finder's place, and the
-- two category ticks where the list stood.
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
    -- No example amount: the box is hardly ever empty, since leaving it restores the saved figure.
    call(header.profitBox and header.profitBox.placeholder, "SetResolver", function() return "" end)
    call(header.profitBox, "HookScript", "OnEditFocusLost", function(box)
        own.dealsProfitEntered(box:GetCopper(), box:IsValid(), true)
    end)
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

-- The height of the taller of the finder's two sentences. It is kept while the finder shows rows,
-- so they do not move as names finish loading.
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

-- `kind` is "shopping" (the window's section and the dock's Shopping tab), "watch" (the
-- dock's Watch tab on WoW Forever) or a feed's id (its Deals and Upgrades tabs,
-- UI/HouseFeeds.lua, which builds the header and the list's rows itself): one build, one
-- state and one buy pane for all.
local function buildView(container, host, kind)
    local view = { container = container, host = host, dock = isDockHost(host),
        kind = kind or "shopping" }
    for _, feed in ipairs(own.feeds) do
        if feed.id == view.kind then view.feed = feed end
    end
    local watching = view.kind == "watch"
    view.press = own.pressHeight(view)
    -- Set `root._shopView` and the size script before the anchors: anchoring to a container that
    -- already has a size fires `OnSizeChanged` at once.
    local root = UI.Frame(container, {})
    if root == nil then return nil end
    view.root = root
    container.root = root
    root._shopView = view
    call(root, "SetScript", "OnSizeChanged", onRootSize)
    -- Text widths are measured again each time the view is shown. Within one visit a window reopened
    -- keeps the room its header gave up, and the auction house's pane the list's width, which decides
    -- the header's form.
    call(root, "HookScript", "OnShow", function()
        local visit = own.visitNow()
        local again = view._shownIn == visit
        view._namesLeast = again and own.inPane(view)
            and math.max(view._namesLeast or 0, view._namesWidth or 0) or 0
        view._namesWidth = nil
        if type(view.runStrip) == "table" then view.runStrip._paceRoom = nil end
        own.resetRooms(view, again)
        view._shownIn = visit
        if view.built and own.updatedClient() and viewIsVisible(view) then
            pcall(layoutView, view)
        end
    end)
    -- A root built while on screen gets no OnShow for that first showing.
    view._shownIn = own.visitNow()
    call(root, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, 0)
    call(root, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)

    if view.feed ~= nil then
        view.feed:build(view, root)
    elseif watching then
        own.buildWatchHeader(view, root)
        view.provider = own.ensureWatchProvider()
    else
        if not view.dock then buildTitleRow(view, root) end
        own.buildHeader(view, root)
        view.provider = shopping.provider
    end

    -- ── The left column: the list and the run strip ─────────────────────────────
    -- Placed by hand, not in a stack: a stack given a size queues a reflow timer on every paint,
    -- and the list's own `SetListSize` queues nothing.
    view.emptyModel = view.feed ~= nil and view.feed:emptyModel(view)
        or watching and own.watchEmptyModel() or emptyListModel(view)
    local list = UI.List(root, {
        width = (watching or view.feed ~= nil) and (tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.SHOPPING_COMPACT_WIDTH)
            or BBB:ShoppingListWidth(),
        emptyState = view.emptyModel,
        stateFill = true,
        -- Only the first height: a list built at zero height would show no row until the first
        -- layout.
        height = UI.SHOPPING_LIST_HEIGHT - LAYOUT.STRIP_WIDE_HEIGHT,
        -- The list passes itself, not the selected ids. A selection this file copied into the list
        -- is not the player's, so it is not sent back.
        onSelectionChanged = function(announced)
            if view.mirroring then return end
            -- The list has just come back under the pointer after a finder pick, so this click
            -- selects nothing.
            if watching and own.watchSettling(own.watchPickedAt) then
                pcall(mirrorSelection, view)
                return
            end
            local uid
            if type(announced) == "table" and type(announced.Selection) == "function" then
                local ok, ids = pcall(announced.Selection, announced)
                if ok and type(ids) == "table" then uid = ids[1] end
            end
            -- On Retail and WoW Forever a click on the selected line keeps it selected.
            local held = not watching and uid == nil and own.updatedClient()
                and own.viewTask(view) or nil
            if held ~= nil and view.provider.indexOf[held.taskUid] ~= nil then
                if held.feed ~= nil then own.feedAgain(held) end
                -- A line that was brought up because a merchant sells it for less is now the
                -- player's own pick.
                if own.atMerchant(held) then
                    own.asked = held.taskUid
                    own.scheduleRefresh()
                end
                pcall(mirrorSelection, view)
                return
            end
            -- The clicked row is already in view, so nothing scrolls to it.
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
    if view.feed ~= nil then call(list, "SetSubline", true) else buildRunStrip(view, root) end
    buildDetail(view, root)

    watchShows(view, container, host)
    views[#views + 1] = view
    view.built = true
    return view
end

-- ── The layout ──────────────────────────────────────────────────────────────

-- A pane the client has not laid out yet uses the size its mount declares, and is laid out again at
-- the first size change.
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

-- Places a block, and touches nothing when it already stands there.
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

-- Pinned on two corners, so the stack follows the pane's size and reflows only when that really
-- changes.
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

-- When both sizes change, the height goes first at the current width: the list's one-frame debounce
-- keeps only the last size it was given.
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

-- Anchors a region at one point, and touches nothing when it is already there.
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

-- Lays `items` left to right in `row`, wrapping where the next does not fit. Answers the height
-- used.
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

-- A region as an item for `own.flow`, `dy` below its line's top.
function own.item(row, region, width, dy)
    return {
        width = width,
        place = function(x, y) pin(region, "TOPLEFT", row, "TOPLEFT", x, -(y + (dy or 0))) end,
    }
end

-- A label and its value as one item, so they never land on different lines.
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

-- Each figure's source and age stand beside it where all of them fit with a tenth to spare, because
-- a Forever age counts seconds; else each stands under its figure. A pane too short for that keeps
-- them beside, cut, and whole on the hover.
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
        -- The chip is the pane's child, so hiding its grid does not hide it.
        setShown(chip, row ~= nil)
        if row ~= nil and under and ageRow ~= nil then
            call(row.value, "SetJustifyH", "LEFT")
            call(chip, "SetWordWrap", true)
            call(chip, "SetMaxLines", 2)
            call(chip, "ClearAllPoints")
            call(chip, "SetPoint", "TOPLEFT", ageRow, "TOPLEFT", valueX, 0)
            call(chip, "SetWidth", math.max(1, width - valueX))
            ageRow._shopHeight = math.max(line, own.linesHeight(chip, 2)) + themeSpace("xs", 2)
            setShown(ageRow, true)
            own.setHover(grid, false)
        else
            -- A hidden figure's chip stays where it was; it is cleared when its line leaves the
            -- pane.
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
            own.setHover(grid, row ~= nil and chip ~= nil and textWidth(chip) > room)
        end
    end
    return under
end

-- Whether a pane this tall cannot hold a searched line's rows over the action bar at its tallest.
-- It depends on the mount alone, so every state of one mount answers alike.
function own.shortPane(detail, height, width)
    local editRow = detail.editRow
    if editRow == nil or type(UI.ActionBarMostHeight) ~= "function" then return false end
    local gap = themeSpace("sm", 4)
    local rows = LAYOUT.ITEM_HEIGHT + LAYOUT.LINE_HEIGHT + editRow:ContentHeight()
        + (detail._press or LAYOUT.PRESS_HEIGHT) + LAYOUT.BAND_TITLE_HEIGHT
        + LAYOUT.BAND_HEAD_HEIGHT + LAYOUT.BAND_ROW_HEIGHT + LAYOUT.BAND_FOOT
    return height < rows + 5 * gap + UI.ActionBarMostHeight(width, 2, 1, false)
end

-- The room to the right of `field`'s control on its edit line.
function own.roomBeside(detail, field, width)
    local editRow = detail.editRow
    local row = editRow:Row(field)
    local md = themeSpace("md", 8)
    return width - editRow:LabelWidth() - md - (row and tonumber(row.controlWidth) or 0) - md
end

-- Sizes a button to its caption, or to `room` where that is less; the button then says its caption
-- whole on the hover.
function own.fitLinePress(press, floor, room)
    local natural = fitPress(press, floor, 260)
    local cut = room ~= nil and natural ~= nil and natural > room
    if cut then call(press, "SetWidth", math.max(1, math.floor(room))) end
    -- A centred caption is cut only at a width of its own; 0 removes the limit.
    call(press and press.caption, "SetWidth",
        cut and math.max(1, math.floor(room) - 2 * LAYOUT.PRESS_PADDING) or 0)
end

-- Whether the auction house's pane puts the line's two buttons beside their edit lines: where all
-- four buttons do not fit one row and both fit whole there. It depends only on the width and the
-- words.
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

-- On a short pane Reset bought and Remove from list stand at the right end of the edit lines in
-- every state, because the action bar needs their row. The typed amount's echo then stands under
-- its box.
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

-- The press that takes what is held off the line, at the right end of the quantity's, inside Reset
-- bought where that stands there too (`beside`); down where the line has no room for it whole.
function own.standTakeHeld(detail, width, beside)
    local editRow = detail.editRow
    local press = editRow.takeHeld
    if press == nil or not shownFlag(press) then return end
    local gap, height = themeSpace("md", 8), themeRow("header", 22)
    local wide = fitPress(press, 60, 200) or frameWidth(press, 90)
    local room = own.roomBeside(detail, own.FIELD.qty, width)
    local reset = beside and shownFlag(detail.pressRow.resetBought) and detail.pressRow.resetBought or nil
    if reset ~= nil then room = room - frameWidth(reset, 90) - gap end
    if wide > room then
        call(press, "Hide")
        return
    end
    call(press, "SetHeight", height)
    pin(press, "RIGHT", editRow, "TOPRIGHT", reset ~= nil and -(frameWidth(reset, 90) + gap) or 0, -height / 2)
end

function own.layoutEditor(detail, width)
    local editRow = detail.editRow
    if editRow == nil then return end
    local press = detail._press
    -- One label column for all the editor's grids, hidden figures included, so the max price box
    -- does not move on a line without a price.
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
        for _, pair in ipairs(grids) do
            if type(pair[1].SetLabelMin) == "function" then pair[1]:SetLabelMin(widest) end
        end
    end
    -- Laid out again because the box may have grown for its placeholder.
    if shownFlag(editRow) and type(editRow.Layout) == "function" then editRow:Layout() end
    local beside = own.standLinePresses(detail, width)
    own.standTakeHeld(detail, width, beside)
    local sourceRow, source = detail.capSourceRow, editRow.capSource
    if sourceRow ~= nil and source ~= nil then
        local valueX = (type(editRow.LabelWidth) == "function" and editRow:LabelWidth() or 0)
            + themeSpace("md", 8)
        pin(source, "TOPLEFT", sourceRow, "TOPLEFT", valueX, -1)
        call(source, "SetWidth", math.max(1, width - valueX))
        -- What the leveling route counted folds in two where that is too narrow for it.
        local folded = own.foldCounted ~= nil and own.foldCounted(source, math.max(1, width - valueX)) or 0
        local under = editRow._echoUnder
        if under ~= nil then pin(under, "LEFT", sourceRow, "LEFT", valueX, 0) end
        local echoed = beside and under ~= nil and shownFlag(under)
        -- The row keeps its height with nothing to say, so the figures under it stay put from line
        -- to line. Only the first step of `own.squeezeEditor` takes it.
        local kept = (shownFlag(source) or echoed) and shownFlag(editRow)
        sourceRow._shopHeight = kept and math.max(LAYOUT.STRIP_LINE_HEIGHT, folded) or 0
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
        -- The two buttons that fill the max price come first, then the line's own two, on one row
        -- where all four fit.
        local gap = themeSpace("md", 8)
        local uses, actions = {}, {}
        for _, name in ipairs({ "useMarket", "useBuyout" }) do
            if shownFlag(presses[name]) then uses[#uses + 1] = name end
        end
        for _, name in ipairs({ "resetBought", "remove" }) do
            if not beside and shownFlag(presses[name]) then actions[#actions + 1] = name end
        end
        if beside then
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
        -- Side by side where they fit, else stacked with Reset bought first.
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
        -- A row with no button left is hidden, not shown empty.
        if presses._shopHeight <= 0 then setShown(presses, false) end
    end
end

-- The order of `own.squeezeEditor`'s steps in the auction house's pane on Retail and WoW Forever:
-- the ages move beside their figures first, and buttons go only after the text.
own.PANE_RUNGS = { 4, 1, 2, 3, 5, 6 }

-- Brings back the text the squeeze took, the max price's line first, while the pane still holds it
-- (`fits`). Answers whether all of it is back.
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

-- What a pane too short for the editor gives up, one step at a time; false past the last. The
-- quantity, the max price, Reset bought and Remove from list never go: the first two limit a
-- purchase, and at the auction house a line can be reset or removed only here.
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
        -- The list's status word still says it.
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
-- its own while the header names a list or asks about a delete). Retail and WoW Forever's is
-- own.layoutListHeader; the rest is the Classic manifests'.
function own.layoutHeader(view, width, squeeze, toggle, fresh)
    local header = view.header
    if type(header) ~= "table" then return 0 end
    if header.menu ~= nil then
        return own.layoutListHeader(view, width, squeeze or 0, toggle, fresh)
    end
    -- A pane too short for the whole header gives up the add box (a drag onto the list
    -- still lands), then the list's own row; the picker always stays.
    squeeze = squeeze or 0
    -- Starts from the painted header, so what a short pane gave up comes back when it grows.
    -- `fresh` is a layout that starts at a later step.
    if squeeze == 0 or fresh then own.paintHeader(view) end
    if squeeze >= 2 then call(header.drop, "Hide") end
    local naming = squeeze >= 3 and own.editing ~= nil
    if naming then
        call(header.picker, "Hide")
        call(header.nameLabel, "Hide")
    elseif squeeze >= 3 then
        for _, name in ipairs({ "nameLabel", "nameBox", "save", "cancel", "rename", "delete",
            "deleteConfirm", "moveUp", "moveDown", "copy", "confirm", "message" }) do
            call(header[name], "Hide")
        end
    end
    local row = view.press
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local y = 0
    -- The picker takes what the New list press leaves (all of the row while the empty
    -- list offers that press itself).
    local newWidth = shownFlag(header.newList) and (frameWidth(header.newList, 90) + gap) or 0
    pin(header.picker, "TOPLEFT", header, "TOPLEFT", 0, 0)
    pin(header.newList, "TOPRIGHT", header, "TOPRIGHT", 0, 0)
    call(header.picker, "SetWidth", math.max(80, width - newWidth))
    if not naming then y = y + row + small end
    if shownFlag(header.drop) then
        pin(header.drop, "TOPLEFT", header, "TOPLEFT", 0, -y)
        call(header.drop, "SetWidth", width)
        y = y + row + small
    end
    local toggleTop = nil
    local toggleWidth = toggle ~= nil and (frameWidth(toggle, 100) + gap) or 0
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
        -- The question and its answers use the button row, so asking moves nothing.
        local cancelWidth = frameWidth(header.cancel, 70)
        local deleteWidth = frameWidth(header.deleteConfirm, 70)
        pin(header.cancel, "TOPRIGHT", header, "TOPRIGHT", 0, -y)
        pin(header.deleteConfirm, "TOPRIGHT", header.cancel, "TOPLEFT", -gap, 0)
        local room = math.max(40, width - cancelWidth - deleteWidth - 3 * gap)
        header.confirm:SetTextWidth(room)
        call(header.confirm, "SetWidth", room)
        local height = header.confirm:ContentHeight() or 0
        call(header.confirm, "SetHeight", height)
        local used = math.max(row, height)
        pin(header.confirm, "TOPLEFT", header, "TOPLEFT", 0,
            -(y + math.max(0, math.floor((used - height) / 2))))
        y = y + used + small
    else
        local items = {}
        for _, name in ipairs({ "rename", "delete", "moveUp", "moveDown", "copy" }) do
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
        -- While a list is named or a delete asked about, the run button has a row of its own.
        toggleTop = y
        y = y + row + small
    end
    if toggle ~= nil then pin(toggle, "TOPRIGHT", header, "TOPRIGHT", 0, -toggleTop) end
    if shownFlag(header.message) then
        header.message:SetTextWidth(width)
        call(header.message, "SetWidth", width)
        pin(header.message, "TOPLEFT", header, "TOPLEFT", 0, -y)
        local height = header.message:ContentHeight() or 0
        call(header.message, "SetHeight", height)
        y = y + height + small
    end
    local height = math.max(0, y - small)
    header._shopHeight = height
    return height
end

-- The header on Retail and WoW Forever; answers its height. Everything has a place of its own
-- whatever is drawn, so no row of the list under it moves on a pick, an add or a sentence. Where a
-- list's name could not stand whole beside New list and the menu, those go to a row of their own
-- for the visit. `toggle` is the run press where the compact mount carries it; the separate window
-- keeps its room even while it is not offered (own.heldCompact). A pane too short gives up the
-- finder's box (`squeeze` 2), then the line and the presses' own row (3).
function own.layoutListHeader(view, width, squeeze, toggle, fresh)
    local header = view.header
    if squeeze == 0 or fresh then own.paintHeader(view) end
    local held = own.heldCompact(view)
    -- On a short screen the separate window's message moves under the list (`own.awayLine`).
    local given = held and view._roomsGiven == true
    if squeeze == 0 or fresh then
        header._lineAway = given and shownFlag(header.message) or nil
        if given then call(header.message, "Hide") end
    end
    local row, gap, small = view.press, themeSpace("md", 8), themeSpace("sm", 4)
    -- Hiding the field releases the name index: only its words are kept, across a resize.
    local function foldBox()
        if header.finder and header.finder:Typed() then view.foldedQuery = header.drop:Query() end
        call(header.drop, "Hide")
    end
    if squeeze >= 2 then foldBox() end
    if squeeze >= 3 then
        header._lineAway = nil
        call(header.message, "Hide")
        call(header.copy, "Hide")
    end
    local presses = frameWidth(header.newList, 90) + small + frameWidth(header.menu, row)
    local beside = presses + gap
    local down = squeeze < 3
        and (view._newDownIn == own.visitNow() or own.pickerNeed(view) > width - beside)
    if down then view._newDownIn = own.visitNow() end
    pin(header.picker, "TOPLEFT", header, "TOPLEFT", 0, 0)
    call(header.picker, "SetWidth", down and width or math.max(80, width - beside))
    if down then
        pin(header.newList, "TOPLEFT", header, "TOPLEFT", 0, -(row + small))
        pin(header.menu, "TOPLEFT", header.newList, "TOPRIGHT", small, 0)
    else
        pin(header.menu, "TOPRIGHT", header, "TOPRIGHT", 0, 0)
        pin(header.newList, "TOPRIGHT", header.menu, "TOPLEFT", -small, 0)
    end
    local y = (down and 2 or 1) * (row + small)
    local kept = toggle or (held and header.run) or nil
    local runWidth = kept ~= nil and (frameWidth(kept, 100) + gap) or 0
    local runUnder = down and presses + runWidth <= width

    if shownFlag(header.nameBox) then
        local answers = frameWidth(header.save, 70) + frameWidth(header.cancel, 70) + 2 * gap
        pin(header.nameBox, "TOPLEFT", header, "TOPLEFT", 0, 0)
        call(header.nameBox, "SetWidth", math.max(80, width - answers))
        pin(header.cancel, "TOPRIGHT", header, "TOPRIGHT", 0, 0)
        pin(header.save, "TOPRIGHT", header.cancel, "TOPLEFT", -gap, 0)
    elseif shownFlag(header.confirm) then
        local answers = frameWidth(header.deleteConfirm, 70) + frameWidth(header.cancel, 70) + 2 * gap
        pin(header.cancel, "TOPRIGHT", header, "TOPRIGHT", 0, 0)
        pin(header.deleteConfirm, "TOPRIGHT", header.cancel, "TOPLEFT", -gap, 0)
        local words = header.confirm
        words:SetMaxLines(nil)
        local room = math.max(40, width - math.max(answers, runUnder and runWidth or 0))
        words:SetTextWidth(room)
        call(words, "SetWidth", room)
        -- More than one line takes the row under it: the presses' own, else the box's, which stands
        -- down. As many as that holds.
        local height = words:ContentHeight() or 0
        if height > row then
            if not down and shownFlag(header.drop) then foldBox() end
            local most = not down and squeeze >= 2 and row or 2 * row + small
            for lines = 2, 1, -1 do
                if height <= most then break end
                words:SetMaxLines(lines)
                height = words:ContentHeight() or 0
            end
        end
        call(words, "SetHeight", height)
        pin(words, "TOPLEFT", header, "TOPLEFT", 0, -math.max(0, math.floor((row - height) / 2)))
    end

    if squeeze < 2 or shownFlag(header.copy) then
        local copyWidth = shownFlag(header.copy) and (frameWidth(header.copy, 110) + gap) or 0
        pin(header.copy, "TOPRIGHT", header, "TOPRIGHT", 0, -y)
        pin(header.drop, "TOPLEFT", header, "TOPLEFT", 0, -y)
        call(header.drop, "SetWidth", math.max(80, width - copyWidth))
        own.shortHint(view, copyWidth > 0 and width - copyWidth or nil)
        y = y + row + small
    end

    local runTop = runUnder and (row + small) or nil
    local lineRoom = (squeeze < 3 and not given and (held or own.steadyHeader(view)))
        and own.messageLine(header, width) or 0
    local line = header.message
    local lineWidth = math.max(40, width - (runTop == nil and runWidth or 0))
    local height = 0
    if shownFlag(line) then
        line:SetTextWidth(lineWidth)
        call(line, "SetWidth", lineWidth)
        -- An add too long for the one line says it without the list's name, which the picker
        -- over it already shows; only then is the item's name cut.
        if textWidth(line.text) > lineWidth then
            local short = own.message and (own.message.short or own.addedShort(own.message.text)) or nil
            if short ~= nil then line:SetUntrusted(short) end
        end
        own.messageHover(line)
        height = line:ContentHeight() or 0
        call(line, "SetHeight", height)
    end
    local used = math.max(height, lineRoom)
    if runTop == nil and kept ~= nil then
        runTop, used = y, math.max(used, row)
    end
    if shownFlag(line) then
        pin(line, "TOPLEFT", header, "TOPLEFT", 0, -(y + math.max(0, math.floor((used - height) / 2))))
    end
    if used > 0 then y = y + used + small end
    if toggle ~= nil then pin(toggle, "TOPRIGHT", header, "TOPRIGHT", 0, -runTop) end
    local total = math.max(0, y - small)
    header._shopHeight = total
    return total
end

-- Whether this is the separate window's Shopping tab, whose header keeps its room for the visit.
-- The main window's narrow layout is not, because the player sizes it.
function own.heldCompact(view)
    return type(view) == "table" and view.dock == true and view.mode == "compact"
        and view.kind == "shopping" and own.updatedClient()
end

-- The room the header's message takes under the list where the header gave its line up, or 0.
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

-- The message for an added item without its list's name, or nil for any other message.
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

-- The width that shows every choice whole at the most items it can hold, or 0 where it cannot be
-- measured. It is the same for every list, so the header keeps one form.
function own.pickerNeed(view)
    local header = view.header
    local picker = header and header.picker
    if type(picker) ~= "table" or type(picker.FitWidth) ~= "function" then return 0 end
    local ok, fit = pcall(picker.FitWidth, picker)
    if not ok or type(fit) ~= "number" then return 0 end
    -- Never shown: it measures each name the way the picker draws it.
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

-- The height kept for the header's one message line, or 0 where it keeps none.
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
-- both sides of it. 0 with no box; while it wears its short one (own.shortHint), what it needed before.
function own.dropNeed(view)
    if view._hintShort then return view._dropNeed end
    local box = type(view.header) == "table" and view.header.drop or nil
    local hint = type(box) == "table" and box.placeholder or nil
    if type(hint) ~= "table" or type(hint.GetPoint) ~= "function" then return 0 end
    local ok, _, _, _, inset = pcall(hint.GetPoint, hint, 1)
    inset = ok and tonumber(inset) or 0
    view._dropNeed = math.ceil(textWidth(hint) + 2 * math.abs(inset))
    return view._dropNeed
end

-- Beside the synced lists' copy press the finder's box, `room` wide, may not hold its hint whole: it
-- wears the short one then. Never the kit's "Search": here that asks the auction house.
function own.shortHint(view, room)
    local hint = view.header.finder ~= nil and view.header.drop.placeholder or nil
    if hint == nil then return end
    local short = room ~= nil and own.dropNeed(view) > room
    if (view._hintShort or false) == short then return end
    view._hintShort = short
    hint:SetResolver(short and TEXT.findShort or TEXT.findPlaceholder)
end

-- Whether the hint would be cut if the box, now at `width`, lost `less` of it.
function own.watchHintCut(box, width, less)
    local hint = box.placeholder
    local room = frameWidth(hint, nil)
    if room == nil then return false end
    return textWidth(hint) > room - less
end

-- Lays out the Watch tab's header at `width` and answers its height. While Watch runs, a line
-- saying the list is fixed takes the finder's place.
function own.layoutWatchHeader(view, width, toggle)
    local header = view.header
    if type(header) ~= "table" then return 0 end
    local gap, small = themeSpace("md", 8), themeSpace("sm", 4)
    -- The mode choice has a row of its own with the tab's button, so neither moves when the mode
    -- changes.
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
    -- The button shares the first row only where the box's hint stays whole beside it. This is
    -- decided while the box shows and kept while it does not, so the button never moves.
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

-- Two figures beside their words, in one column.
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

-- The minimum profit's label and box under the mode choice, with a refused amount's reason below.
-- Answers the header's height.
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

-- The two category ticks stand where the watch list was.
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

local function listHeightFor(rows, pitch)
    return themeRow("header", 22) + rows * (pitch or UI.SHOPPING_LIST_ROW_HEIGHT)
end

-- The list's row height, which follows the player's density setting.
local function listPitch(view)
    local list = type(view) == "table" and view.list or nil
    return (type(list) == "table" and tonumber(list._rowHeight))
        or themeRow(nil, UI.SHOPPING_LIST_ROW_HEIGHT)
end

-- Answers the strip's height. Wide, it holds the button, the progress bar and the sentence with the
-- pace. Compact, the header has the button, and the strip has no height while a run has nothing to
-- say.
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
                -- Centred on the sentence's first line, so the figure does not stand out over the
                -- strip's top.
                pin(pace, "RIGHT", strip, "TOPRIGHT", 0, -(y + LAYOUT.STRIP_LINE_HEIGHT / 2))
            end
            y = y + math.max(LAYOUT.STRIP_LINE_HEIGHT, progress:ContentHeight() or 0)
        else
            call(pace, "Hide")
        end
        height = y
    else
        -- At the pane's foot the button is as tall as the action bar's row and level with it.
        local press = view.press
        if type(UI.ActionBarRowHeight) == "function" and barWidth ~= nil then
            press = tonumber(UI.ActionBarRowHeight(barWidth)) or press
        end
        if strip._pressHeight ~= press then
            strip._pressHeight = press
            call(toggle, "SetHeight", press)
        end
        local pane = own.inPane(view)
        local footed = not view.dock or pane
        local pressTop = 0
        -- In the pane the pace's widest form is set aside from the start, so its appearing moves
        -- nothing.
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
        -- In the pane the strip always keeps room for a second line of the sentence, so the list
        -- above never gives a row up.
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
        -- No empty bar before a run: it looks like a control that does nothing.
        if track then
            pin(bar, "LEFT", toggle, "RIGHT", gap, 0)
            call(bar, "SetWidth", math.max(20, width - pressWidth - gap))
            call(bar, "Show")
        else
            call(bar, "Hide")
        end
        -- At the foot the sentence stands over the button, as the action bar does it; in a dock's
        -- tab it stands under it.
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
-- The width of the pace's widest form, measured once each time the view is shown.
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

-- The height of the strip's longest sentence at `width`.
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

-- Whether the three regions' words fit one line of `width`, gaps included.
local function fitsOneLine(first, second, third, width)
    local gap = themeSpace("md", 8)
    local needs = textWidth(first) + gap + textWidth(second)
    if third ~= nil and textWidth(third) > 0 then needs = needs + gap + textWidth(third) end
    return needs <= width
end

-- Two lines where the words do not fit one, so no word is cut.
local function layoutIdentity(detail, width)
    local row = detail.identity
    local quantity, stock, remaining = row.quantity, row.stock, row.remaining
    -- Who else holds the item, where the stock's line has no room for it.
    local under, tall
    if own.fitOthers ~= nil then under, tall = own.fitOthers(detail, width) end
    pin(quantity, "TOPLEFT", row, "TOPLEFT", 0, -3)
    pin(remaining, "TOPRIGHT", row, "TOPRIGHT", 0, -4)
    if fitsOneLine(quantity, stock, remaining, width) then
        pin(stock, "TOPLEFT", quantity, "TOPRIGHT", themeSpace("md", 8), -1)
        row._shopHeight = LAYOUT.LINE_HEIGHT
    else
        pin(stock, "TOPLEFT", row, "TOPLEFT", 0, -(LAYOUT.SECOND_LINE + 3))
        row._shopHeight = LAYOUT.FOLDED_HEIGHT
    end
    if under ~= nil then
        pin(under, "TOPLEFT", row, "TOPLEFT", 0, -(row._shopHeight + 1))
        row._shopHeight = row._shopHeight + tall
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
    -- The limit on the whole purchase has a line of its own.
    if shownFlag(row.ceiling) then
        local top = row._shopHeight
        pin(row.ceilingLabel, "TOPLEFT", row, "TOPLEFT", 0, -(top + 2))
        pin(row.ceiling, "TOPLEFT", row.ceilingLabel, "TOPRIGHT", 6, 1)
        row._shopHeight = top + LAYOUT.SECOND_LINE
    end
end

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

-- Room beside the first and last columns; none in the window, where the listings' well already pads
-- them.
own.BAND_INSET = 8

function own.bandInset(detail)
    if detail.well ~= nil then return 0 end
    return own.BAND_INSET
end

-- The chosen columns in the player's order. Where the width cannot hold them all, columns drop by
-- priority, since nothing here scrolls sideways.
local function fitColumns(detail, width)
    local fitted = detail._bandColumns or {}
    for index = #fitted, 1, -1 do fitted[index] = nil end
    -- A price step groups every listing at one price, so it has no seller or time left, but it has
    -- a mark.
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
    -- Spare width goes between the columns in whole units, so the last one ends at the inset.
    detail._bandSpread = #fitted > 1
        and math.max(0, math.floor((width - total()) / (#fitted - 1))) or 0
    return fitted
end

-- A column widens for its heading where a translation is longer.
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

-- Draws only the current response's values and this task's own max price.
local function paintCell(cell, token, entry, capCopper)
    if type(cell) ~= "table" then return end
    if token == "unitPrice" then
        if type(cell.SetCopper) == "function" then cell:SetCopper(unitOf(entry)) end
    elseif token == "total" then
        if type(cell.SetCopper) == "function" then
            cell:SetCopper(tonumber(entry.buyoutCopper))
        end
    elseif token == "capHeadroom" then
        -- What is left under the max price per unit; nothing at or over it.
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
        -- A seller's name is another player's text, so it takes the untrusted path.
        if type(cell.SetUntrusted) == "function" and type(entry.seller) == "string" then
            cell:SetUntrusted(entry.seller)
        end
    end
end

-- ── The price steps' marks and buttons ──────────────────────────────────────

function own.paintMark(cell, step)
    local mark = own.stepMark(step)
    if mark == nil then
        clearLabel(cell)
        return
    end
    call(cell, "SetInk", own.STEP_INK[mark] or "text.mid")
    setResolver(cell, own.STEP_MARKS[mark])
end

-- Enables a step's button, or greys it with the reason.
function own.armStep(hit, step)
    local why = own.stepWhy(step)
    if why == nil then
        call(hit, "SetReason", nil)
    else
        call(hit, "SetReason", why[1], why[2])
    end
end

-- A texture beneath the cells, since a ground on the button would cover them.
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

-- Clears and hides every region of the band. `keepHits` leaves the step buttons up for a fill that
-- places them again, so a repaint does not end the hover under the pointer.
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

-- Places a button over each price step in the first `count` rows, and hides and empties the rest.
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
    if own.inkUnits ~= nil then own.inkUnits(detail, band, math.min(rows, #band)) end
    own.placeSteps(detail, band, math.min(rows, #band), top)
    return true
end

-- The gap before the bar: nil for the stack's own, or the room the compact pane leaves, which keeps
-- the bar at the pane's foot.
function own.barGap(detail, gap)
    local spec = detail._barSpec
    if type(spec) == "table" then spec.gap = gap end
end

-- The gap before each group of the pane; the stack reads these specs again on every reflow.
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
-- (UI.ActionBar's SetContextRow): the line then stands whole in every state, and the bar is no
-- taller for it. A stop's answer in the secondary slot is no part of the test: beside it the line
-- already stands on its own row and Search this item under the answer, as before. On a feed's tab
-- each press has a place of its own (own.feedPresses); elsewhere the bar keeps its own choice.
function own.standBarLine(detail, pane)
    local bar = detail.bar
    if type(bar) ~= "table" or type(bar.SetContextRow) ~= "function" then return end
    local set = nil
    if detail._feed ~= nil then
        set = own.feedPresses(detail)
    elseif pane then
        set = detail._lineSet
        if set == nil then
            set = { tertiaries = { { detail.skip, detail.dontBuy }, { detail.searchAgain } } }
            detail._lineSet = set
        end
    end
    bar:SetContextRow(set)
end

-- The presses a feed's rows stand on the bar, each in its place (UI.ActionBar's SetContextRow): Not this one,
-- or a risen quote's Don't buy, at the left, Buy next at the right and Search against it.
function own.feedPresses(detail)
    if detail._lineSet == nil then
        detail._lineSet = { places = true, tertiaries = { { detail.watchDismiss, detail.dontBuy } },
            secondaries = { detail.search } }
    end
    return detail._lineSet
end

-- A feed's list in the auction house's pane takes what the detail beside it can spare, up to the feed's own
-- `listMost`: that is as wide as its presses' whole captions ask, one width in every state, and at the least
-- FEED_DETAIL.
own.FEED_DETAIL = 316

function own.feedListWidth(view, room)
    local need = tonumber(call(view.detail.bar, "PlacesNeed", own.feedPresses(view.detail)))
        or UI.SHOPPING_COMPACT_WIDTH
    return math.max(UI.SHOPPING_LIST_MIN_WIDTH, math.min(view.feed.listMost or room,
        room - math.max(own.FEED_DETAIL, math.min(UI.SHOPPING_COMPACT_WIDTH, need))))
end

function own.hairGaps(detail)
    local hair = themeSpace("xs", 2)
    own.groupGaps(detail, hair)
    detail._gap = hair
end

-- A snug bar puts its line beside its buttons. In the auction house's pane a line already on its
-- own row stays there. Answers whether the form changed.
function own.closeBar(bar, snug, ahPane)
    if snug and ahPane and call(bar, "IsSnug") ~= true and call(bar, "IsContextUp") == true then
        snug = false
    end
    return call(bar, "SetSnug", snug) == true
end

-- Sizes the window's card and well to the pane. The card shows while a row in it has height, the
-- well while the pane shows a task.
function own.fitSurfaces(detail)
    local card, well = detail.card, detail.well
    if card == nil and well == nil then return end
    -- The width the stack gives its own children, so the two always agree.
    local width = tonumber(detail:Width()) or detail._shopColumn
    if card ~= nil then
        card._shopFill = nil
        if width ~= nil then card:SetTextWidth(width) end
        setShown(card, (card:ContentHeight() or 0) > 0)
    end
    if well ~= nil then
        local task = shownFlag(detail.item)
        if width ~= nil then well:SetTextWidth(width) end
        -- In the narrow window an empty well is hidden so the list gets its room; `own.wellBack`
        -- restores it.
        well._shopFill = nil
        local yielded = task and detail._wellYields == true and (well:ContentHeight() or 0) <= 0
        detail._wellYielded = yielded or nil
        well._shopFill = (task and not yielded) and 1 or nil
        setShown(well, task and not yielded)
    end
end

-- Makes the listings' well taller by `room`, so it meets the bar at the foot. Answers whether there
-- is a well.
function own.fillWell(detail, room)
    local well = detail.well
    if well == nil or not shownFlag(well) then return false end
    well._shopFill = math.max(1, well._shopNatural or 0) + math.max(0, room)
    return true
end

-- Whether the view stands in the auction house's own frame (UI/AHPane.lua), asked of the
-- dock it was built on at every layout: one content tree serves every mount. The Watch
-- tab and the feeds' keep their own layout there.
function own.inPane(view)
    return view.dock == true and view.kind == "shopping" and call(view.host, "Mode") == "pane"
end

-- The Watch tab, or a feed's, in the auction house's own frame: its list's width
-- (own.watchListWidth), its strip (own.layoutWatchStrip) and its idle view, the column's well,
-- are the pane's.
function own.watchInPane(view)
    return view.dock == true and view.kind ~= "shopping" and call(view.host, "Mode") == "pane"
end

-- The list gets all the width the item's pane can spare, because a gear version's name is the
-- longest thing in a row.
function own.watchListWidth(width, gap)
    return math.max(UI.SHOPPING_LIST_MIN_WIDTH, math.min(UI.SHOPPING_LIST_MAX_WIDTH,
        width - gap - UI.SHOPPING_COMPACT_WIDTH))
end

-- In the auction house's pane every row gets a second line for the version's words when one
-- version's name is too wide. This depends on the listed items, never on what the rows say now, so
-- rows do not change height.
function own.fitWatchSubline(view, pane)
    local list = view.list
    if type(list) ~= "table" or type(list.SetSubline) ~= "function" then return end
    local want = pane == true and own.watchNamesFold(view)
    if (call(list, "HasSubline") == true) ~= want then list:SetSubline(want) end
end

-- The same second line for Shopping on WoW Forever. Once shown it stays until the view is shown
-- again or resized, so an arriving answer never moves a row.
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

-- The least width the name column can get, from the declared columns with Status and quantity at
-- their widest, so nothing the rows say now changes it.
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

-- Splits a name into two lines, or answers false where it fits as laid. A name added after the pane
-- opened cannot widen the list under the pointer.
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
        -- A line added or removed made the name column narrower, so names read as fitting are read
        -- again; a split name stays split. A new count or status alone does not get here.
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
                -- BindItem draws trusted text, so only a name from the client may be split here;
                -- saved names stay on `SetItem`.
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

-- The least width the name column can get, from the declared columns with Status at its widest,
-- never from the columns as laid.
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

-- On Retail and WoW Forever, the list width that shows whole every name listed when the view was
-- opened, beside quantity and status. It never narrows until the view is shown again, nor in the
-- auction house's pane until the next visit (`_namesLeast`), so changing a line moves nothing under
-- the pointer. 0 while hidden or with no named line.
function own.namesNeed(view)
    local kept, least = view._namesWidth, view._namesLeast or 0
    local rows = type(view.provider) == "table" and view.provider.rows or nil
    local arrived = view._namesEmpty and type(rows) == "table" and #rows > 0
    if kept ~= nil and not arrived and not view._namesAgain then return math.max(kept, least) end
    if not viewIsVisible(view) then return math.max(kept or 0, least) end
    view._namesAgain = nil
    view._namesWidth = math.max(kept or 0, own.measureNames(view))
    return math.max(view._namesWidth, least)
end

-- `GET_ITEM_INFO_RECEIVED` comes only for an item the client had not cached. A view that showed the
-- item's id instead of a name measures its width again.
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

-- Never shown, but anchored: a label without an anchor has no rectangle to measure.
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

-- A provider's own columns, before `own.fitNames` raised any minimum width.
own.columnBases = setmetatable({}, { __mode = "k" })

function own.baseColumns(provider)
    local base = own.columnBases[provider]
    if base == nil then
        base = provider.columns
        own.columnBases[provider] = base
    end
    return base
end

-- The width `columns` declare without the column `key`, or nil.
function own.declaredWithout(columns, key)
    if type(UI.ListDeclaredWidth) ~= "function" then return nil end
    local kept = {}
    for _, column in ipairs(columns) do
        if column.key ~= key then kept[#kept + 1] = column end
    end
    local ok, whole = pcall(UI.ListDeclaredWidth, kept)
    return ok and tonumber(whole) or nil
end

-- `base` with the item column at least `need` wide, but never past `most`. The copies are cached,
-- one for each width.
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

-- The width of the widest name on the first line of Watch's rows, or 0. A version's own words do
-- not count where they stand on the second line.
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

-- On Retail and WoW Forever names keep their room and one other column gives way: Max price on
-- Shopping, quantity on Watch in the auction house's pane.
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

-- Watch's strip in the auction house's pane: only its sentence, level with the action bar's
-- buttons, and no height without one. Answers the strip's height.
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

-- In the auction house's pane the band's well takes the room the item's rows leave, down to the
-- bar. Answers whether it did.
function own.fillPaneWell(view, detail, room)
    local band = detail.bandFrame
    if band == nil or not own.inPane(view) or not shownFlag(detail.item) then return false end
    -- A pane too tall by less than the gap before the bar closes that gap, so the well keeps its
    -- rows.
    if room < 0 then own.barGap(detail, math.max(0, (tonumber(detail._gap) or 0) + room)) end
    room = math.max(0, room)
    local natural = shownFlag(band) and (band._shopHeight or 0) or 0
    if natural > 0 then
        band._shopHeight = natural + room
    else
        -- Showing the band now adds the stack's gap before it, which comes out of the room.
        local spec = detail._bandSpec
        local gap = tonumber(spec and spec.gap) or tonumber(detail._gap) or themeSpace("sm", 4)
        if room - gap < LAYOUT.LINE_HEIGHT then return false end
        band._shopHeight = room - gap
        setShown(band, true)
    end
    detail._paneWell = true
    return true
end

-- The state view that centres a lone sentence in the listings' well: the window's own, or in the
-- auction house's pane one made when first needed. `paneOnly` asks for the pane's alone.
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

-- Keeps the well tall enough for its sentence before the layout gives it more room.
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

-- Draws the empty well only around a sentence. Without one the band keeps its room and draws
-- nothing, so the rows under it stay put.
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

-- In the auction house's pane on Retail and WoW Forever a spacer keeps the room of the longest
-- quote line while a line is picked, so the well keeps one height through a purchase.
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

-- The auction house's pane on Retail and WoW Forever keeps room for the quote line and for the
-- bar's own line. Where the item's rows need it, these give way in that order, but only while empty
-- and before the visit's first purchase, so nothing moves once buying starts. They stay given until
-- the view is hidden or resized.
own.ROOM_QUOTE, own.ROOM_SNUG = 1, 2

function own.roomLevel(view)
    return view._roomLevel or 0
end

-- `kept` leaves the separate window's plan for the visit as it is.
function own.resetRooms(view, kept)
    view._roomLevel, view._roomsHeld, view._sublineHeld = nil, nil, nil
    if not kept then view._compactPlan, view._rowsAsked, view._roomsGiven = nil, nil, nil end
    if type(view.detail) == "table" then view.detail._quoteGiven = nil end
end

-- Whether a purchase is shown or on its way: a quote, or a button past Buy next.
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

-- Whether the bar's line shows a quantity or price beside its item.
function own.lineFigures(bar)
    for _, region in ipairs({ bar.contextQty, bar.contextUnit, bar.contextTotal }) do
        if shownFlag(region) then return true end
    end
    return false
end

-- Gives up the next kept room if it is empty now. Answers whether one was given.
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

-- The quote line's sentences at large figures, used to measure its room. The one without a
-- countdown counts only where the client cannot say how long a quote stands.
own.QUOTE_WORDS = {
    function() return TEXT.quoteServer(999, 99999999, 30) end,
    function() return TEXT.quoteRanOut(999, 99999999) end,
    function() return TEXT.quoteEstimate(999, 99999999) end,
}
own.QUOTE_NO_CLOCK = function() return TEXT.quoteServer(999, 99999999, nil) end

-- The height of the longest quote line, measured once for each width.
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

-- The height of what the pane shows, without its spacer or the gap before the bar.
local function measureDetail(detail)
    own.holdQuoteRoom(detail)
    setShown(detail.spacer, false)
    own.barGap(detail, nil)
    own.fitSurfaces(detail)
    return detail:Reflow() or 0
end

-- Shows the empty well again where the pane still fits `limit` with it. Answers the pane's height
-- then, or nil.
function own.wellBack(detail, limit)
    if not detail._wellYielded then return nil end
    detail._wellYields = nil
    local need = measureDetail(detail)
    if need <= limit then return need end
    detail._wellYields = true
    measureDetail(detail)
    return nil
end

-- Gives back what a short pane gave up, where `height` holds it: the list's lines first, once the
-- text is `whole` again, then the widest group gaps that fit. `held` leaves the bar's form alone.
-- Answers the height the pane then needs.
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

-- The bar keeps the pane's foot only while it holds a button, so that button never moves; a bar
-- without one is just another row of the item.
function own.barHoldsPress(bar)
    if type(call(bar, "Primary")) == "table" or type(call(bar, "Secondary")) == "table" then
        return true
    end
    local tertiaries = call(bar, "Tertiaries")
    return type(tertiaries) == "table" and #tertiaries > 0
end

-- "Nothing selected" stands at the pane's top, level with the list's header; with a `height` it is
-- centred in that much room.
function own.fitIdle(detail, height)
    local spec = detail._stateSpec
    if type(spec) ~= "table" then return end
    local placement = height ~= nil and "center" or "top"
    -- Watch's idle view is never shorter than its words need.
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

-- Measured in a room taller than any pane. nil for any other view.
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

function own.layoutWatchLine(detail, width)
    local row = detail.watchLineRow
    if row == nil or row.hint == nil then return end
    pin(row.hint, "TOPLEFT", row, "TOPLEFT", 0, 0)
    call(row.hint, "SetWidth", math.max(1, width))
    row._shopHeight = (shownFlag(row) and textWidth(row.hint) > 0)
        and own.linesHeight(row.hint, 2) or 0
end

function own.layoutAlsoOn(detail, width)
    local row = detail.alsoOn
    if row == nil or row.words == nil then return end
    call(row.words, "SetWidth", width)
    row._shopHeight = own.linesHeight(row.words, 2)
end

-- The two lines a short pane gives up first. Answers whether either was up.
function own.hideListLines(detail)
    local was = shownFlag(detail.listName) or shownFlag(detail.alsoOn)
    setShown(detail.listName, false)
    setShown(detail.alsoOn, false)
    return was
end

-- ── The compact mount's height, held for the visit ──────────────────────────

-- The height of the dock's own parts around this surface, used until a drawn dock has been
-- measured.
own.DOCK_CHROME = 86

-- The height the screen leaves for this surface inside the dock, or nil where the client will not
-- say.
function own.screenRoom(view)
    local parent = _G.UIParent
    if type(parent) ~= "table" or type(parent.GetHeight) ~= "function" then return nil end
    local ok, screen = pcall(parent.GetHeight, parent)
    if not ok or type(screen) ~= "number" or screen <= 0 then return nil end
    local gap = tonumber(UI.DOCK_COMPANION_GAP) or 4
    return math.floor(screen - 2 * gap - (view.dockChrome or own.DOCK_CHROME))
end

-- A frame's edges in UIParent's units, or nil. Only reads: these frames belong to the auction
-- house, the minimap and the dock.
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

-- The left and right edges of the dock's column: where the player dragged it, else where AHDock.lua
-- will put it. nil where it stands above or below the auction house, or the client cannot measure.
function own.dockColumn(view)
    local dock = view.host
    if type(dock) ~= "table" then return nil end
    -- The drawn panel can be wider than its default, because a long tab row widens it.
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

-- The lowest bottom edge of the minimap and our launcher button where they stand in this column, or
-- nil. AHDock.lua keeps clear of the same frames.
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

-- The dock never covers the minimap, so where the minimap stands in its column only the room below
-- counts.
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

-- A hidden Shopping header, never shown. A window that opens on Watch uses it to measure the height
-- the Shopping tab will need.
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

-- The height the Shopping tab's header takes above its list at `width`, or 0 where it cannot be
-- measured.
function own.twinChrome(view, width)
    local twin = own.shoppingTwin(view)
    if twin == nil or type(width) ~= "number" then return 0 end
    local height = own.layoutHeader(twin, width, 0, nil, true)
    local small = themeSpace("sm", 4)
    return height > 0 and (height + 2 * small) or small
end

-- The height the compact mount declares to the dock: the tallest needed this visit, within
-- `own.dockRoom`. Keeping it means a selection moves neither the tabs nor the list; a state that
-- needs more squeezes the pane.
function own.noteCompactNeed(view, need, chrome, width)
    -- Seeded only once: when the header later grows a line, the list gives up room and the dock
    -- does not move.
    local latched = view.compactLatch
    -- On Retail and WoW Forever the first tab measured decides the height for the visit, and the
    -- other tab follows it.
    local once = own.updatedClient()
    -- Watch opened first must also allow for the taller Shopping header.
    if once and latched == nil and view.kind ~= "shopping" then
        chrome = math.max(chrome, own.twinChrome(view, width))
    end
    if latched == nil or not once then
        latched = math.max(latched or math.ceil(chrome
            + listHeightFor(UI.SHOPPING_COMPACT_LIST_ROWS) + UI.SHOPPING_COMPACT_DETAIL_BUDGET), need)
        -- Both tabs keep one height, so the window's foot does not move between them.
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

-- The dock takes its height from this surface's measurement.
function own.refitDock()
    local dock = type(UI.DockById) == "function" and UI.DockById("auction") or nil
    if dock == nil or type(dock.Selected) ~= "function" or type(dock.Refit) ~= "function" then
        return
    end
    -- Any tab this file builds: each holds a height of its own for the visit.
    local selected = dock:Selected()
    for _, view in ipairs(views) do
        if view.dock and view.kind == selected then return (pcall(dock.Refit, dock)) end
    end
end

function own.measureChrome(view, height)
    local panel = type(view.host) == "table" and view.host.panel or nil
    if type(panel) ~= "table" or type(panel.GetHeight) ~= "function" then return end
    local ok, panelHeight = pcall(panel.GetHeight, panel)
    if not ok or type(panelHeight) ~= "number" or panelHeight <= height then return end
    local chrome = panelHeight - height
    if chrome > 0 and chrome < 200 then view.dockChrome = math.ceil(chrome) end
end

-- Folds every row of the pane to `width`.
function own.layoutRows(detail, width)
    detail.listName:SetTextWidth(width)
    own.layoutAlsoOn(detail, width)
    detail.outcome:SetTextWidth(width)
    detail.quoteLine:SetTextWidth(width)
    layoutIdentity(detail, width)
    own.layoutEditor(detail, width)
    own.layoutDealBlock(detail, width)
    if detail._feed ~= nil then detail._feed:layoutBlock(detail, width) end
    layoutCap(detail, width)
    layoutStockPresses(detail, width)
    fitColumns(detail, width)
    own.layoutWatchSwitches(detail)
end

-- The finder's results take the watch list's place while they show, so nothing around it moves.
function own.placeFinder(view, root, x, y, width, height)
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

-- On a short pane the card and the well go before any row, since they are decoration. Answers the
-- rows' new width.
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
    -- A pane of a new size decides again what gives way.
    local size = width .. "x" .. height
    if view._roomSize ~= size then
        if view._roomSize ~= nil then own.resetRooms(view) end
        view._roomSize = size
    end
    local mode = view.forcedMode
        or ((width < UI.SHOPPING_WIDE_MIN_WIDTH) and "compact" or "wide")
    view.mode = mode
    local compact = mode == "compact"
    -- The separate window on Retail and WoW Forever keeps its header, bar and height for the visit.
    -- What a short screen gives up is decided at the first layout and kept in `view._compactPlan`.
    local held = own.heldCompact(view)
    local plan = held and view._compactPlan or nil
    -- A layout that runs before the first paint still sees the last state's bar, so nothing is kept
    -- until a paint has laid the view out.
    if held and plan == nil and not view._roomsRestart then view._roomsGiven = nil end
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local top = 0
    local titleRow = view.titleRow
    if titleRow ~= nil then
        -- The width goes first, because the header fits its text to it; then the height the header
        -- asks for, which a large text scale can raise.
        place(titleRow, root, 0, 0, width, titleRow._shopBoxHeight or LAYOUT.TITLE_HEIGHT)
        local titleHeight = tonumber(call(titleRow, "Layout")) or LAYOUT.TITLE_HEIGHT
        place(titleRow, root, 0, 0, width, titleHeight)
        top = titleHeight + small
    end
    local detail = view.detail
    local listWidth = width
    -- A feed's tab is laid out as Watch's is: a header of its own over the list, and no run.
    local watching = view.kind ~= "shopping"
    local shown = view.provider.rows
    -- An empty list and its message take the whole width.
    local empty = #shown == 0 and not view._dealsShown
        and (watching or not BBB:ShoppingRunState().running)
    local detailShown = not (empty and not compact)
    if detailShown and view._detailDown then
        -- A hidden bar hears no size change, so its width is set again below.
        if type(detail.bar) == "table" then detail.bar._shopWidth = nil end
    end
    view._detailDown = not detailShown
    setShown(detail, detailShown)
    local watchPane = not compact and watching and own.watchInPane(view)
    if watchPane and view.feed ~= nil then
        listWidth = own.feedListWidth(view, width - gap)
    elseif watchPane then
        listWidth = own.watchListWidth(width, gap)
    elseif not compact then
        -- The player's chosen width, but the list gives way before the item's pane gets too narrow.
        listWidth = math.max(UI.SHOPPING_LIST_MIN_WIDTH, math.min(BBB:ShoppingListWidth(),
            width - gap - UI.SHOPPING_COMPACT_WIDTH))
        -- Wide enough for the add box's whole hint.
        if own.inPane(view) then
            listWidth = math.max(listWidth,
                math.min(own.dropNeed(view), width - gap - UI.SHOPPING_COMPACT_WIDTH))
        end
        -- Wide enough for the names listed when the visit began (Retail and WoW Forever).
        if own.updatedClient() then
            listWidth = math.max(listWidth,
                math.min(own.namesNeed(view), width - gap - UI.SHOPPING_COMPACT_WIDTH))
        end
    end
    local detailWidth = compact and width or (width - listWidth - gap)
    -- The header keeps the list's own width even where an empty list takes the whole section.
    local headerWidth = listWidth
    local detailLeft = listWidth + gap
    -- On Retail and WoW Forever an empty list keeps its width, so adding the first line moves
    -- nothing.
    if empty and not compact and (watching or not own.steadyHeader(view)) then
        listWidth = width
    end
    -- The rows stand inside the surfaces' pad; the bar keeps the pane's full width.
    local surfaced = detail.well ~= nil
    if surfaced then own.setSurfaces(detail, compact and small or gap) end
    local rowsWidth = detailWidth - 2 * own.surfacePad(detail)
    detail._shopColumn = detailWidth
    -- The next paint fits the band to this before the layout runs again.
    view.detailWidth = rowsWidth
    -- The bar fits its row to the last width it was given, so set it before the pane is measured.
    local bar = detail.bar
    if detailShown and type(bar) == "table" and bar._shopWidth ~= detailWidth then
        bar._shopWidth = detailWidth
        call(bar, "SetWidth", detailWidth)
    end
    own.setTight(detail, own.paneTight(bar))
    -- Asked only from the first painted state that has a button there, so a bar that never had one
    -- is no taller.
    if held and (plan ~= nil or own.inPaint) and shownFlag(bar)
        and #(call(bar, "Tertiaries") or {}) > 0 then
        view._rowsAsked = true
    end
    if detailShown then
        own.standBarLine(detail, (not compact and own.inPane(view))
            or (held and view._rowsAsked == true))
    end

    local strip = view.runStrip
    -- The compact mount has the run button in its header; the wide one has it on the strip.
    local toggle = nil
    if strip ~= nil then
        local offered = view.runOffered == true
        -- The Watch tab's button is in its header on every mount.
        local headed = compact or watching
        setShown(strip.toggle, offered and not headed)
        setShown(view.header and view.header.run, offered and headed)
        if offered and headed then toggle = view.header.run end
    end
    local stripHeight = layoutRunStrip(view, listWidth, compact, detailWidth)
    if watchPane then setShown(strip, stripHeight > 0) end
    detail._shortPane = not compact
        and own.shortPane(detail, height - top - (surfaced and 0 or small), detailWidth)
    detail._inPane = not compact and own.inPane(view)
    own.holdQuoteRoom(detail)
    -- A short pane's height is fixed, so the bar keeps its smallest form there.
    call(bar, "SetFixed", detail._shortPane == true)
    -- On Retail and WoW Forever the bar keeps the row of its state line, so a wait or a refusal
    -- comes and goes without moving anything.
    call(bar, "SetKeepLine", (not compact and not watching and own.updatedClient())
        or (held and not view._roomsGiven), own.roomLevel(view) >= own.ROOM_SNUG)
    own.layoutRows(detail, rowsWidth)
    local headerHeight
    if view.feed ~= nil then
        headerHeight = view.feed:layoutHeader(view, headerWidth)
    elseif watching then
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
    -- Hides a well the last pass held open with no listing in it, until this pass gives it room
    -- again.
    if detail._paneWell and not detail._bandLive then setShown(detail.bandFrame, false) end
    detail._paneWell = nil
    local pane = not compact and own.inPane(view)
    if pane then own.standPanePrompt(view, detail) end
    -- On Retail and WoW Forever the narrow window's list takes the room of an empty well.
    detail._wellYields = compact and surfaced and BBB.FIRST_OPEN == true or nil

    if compact then
        -- The list takes what the item's pane leaves. Where it would fall under its floor (three
        -- rows, or all of a shorter list), the band gives up rows first, then the add box, the list
        -- lines, the editor's text and extra buttons, and last the list's own button row. The list
        -- always keeps one whole row.
        own.fitIdle(detail, surfaced and LAYOUT.STATE_HEIGHT or nil)
        -- The first painted layout of a visit decides what gives way and keeps it; later states
        -- take their room from the list's foot.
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
            -- Watch's header is one row shorter than Shopping's, so its seed adds a row and both
            -- tabs keep one height.
            own.noteCompactNeed(view, view.compactNeed,
                chrome + (watching and (view.press + small) or 0), width)
        end
        local listWant = listHeightFor(math.max(1,
            math.min(UI.SHOPPING_COMPACT_LIST_ROWS, #shown)), pitch)
        if watching and listRoom(need) < listWant and own.dropWatchSwitches(detail) then
            need = measureDetail(detail)
        end
        -- The gaps close first, then the surfaces go, before any row is given up.
        if listRoom(need) < listMin then
            own.groupGaps(detail, small)
            need = measureDetail(detail)
        end
        if surfaced and listRoom(need) < listMin then
            rowsWidth = own.standDownSurfaces(view, detail)
            need = measureDetail(detail)
        end
        local squeeze = plan and plan.rung or 0
        -- A header kept for the visit gives up nothing after its first layout; the list then gives
        -- rows at its foot.
        local function squeezeHeader(rung, floor)
            if watching or (held and not deciding) or squeeze >= rung
                or listRoom(need) >= (floor or listMin) then
                return
            end
            local squeezed = own.layoutHeader(view, listWidth, rung, toggle)
            if squeezed >= headerHeight then
                -- Nothing gained, because the run button still needs that row, so the header goes
                -- back.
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
        -- The rooms kept empty go before any control. The layout then starts again, so the header
        -- and the bar are laid out as every later layout will do it.
        if deciding and not view._roomsGiven and listRoom(need) < listWant then
            view._roomsGiven, view._roomsRestart = true, true
            pcall(layoutView, view)
            view._roomsRestart = nil
            return true
        end
        -- The bar closes up (no room over or between its rows, its line beside its presses)
        -- before the list gives up a row of those it is sized to show, and so before the
        -- band's rows and the header's add box: a row outranks the room.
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
        -- The editor gives up its extras before the list loses a row, but its market lines only
        -- when the list would fall under one row. The next paint on a taller pane restores them.
        local rung = 0
        local function squeezeEditor(last, floor)
            while rung < last and listRoom(need) < floor
                and own.squeezeEditor(detail, rung + 1, rowsWidth) do
                rung = rung + 1
                need = measureDetail(detail)
            end
        end
        if held then
            -- The kept window's order. Every layout of the visit takes the same steps, so a state
            -- laid out again lands where it stood.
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
        -- Show whole rows only when the list has more than fit.
        local fits = math.floor((listHeight - listHeightFor(0)) / pitch)
        if fits < #shown then
            listHeight = listHeightFor(math.max(1, fits), pitch)
        end
        -- In the window a short list ends at its rows, and the listings' well takes the room.
        local cardNeed = surfaced and #shown > 0
            and tonumber(call(view.list, "NeedHeight")) or nil
        if cardNeed ~= nil and cardNeed > 0
            and math.ceil(cardNeed) < listHeight then
            listHeight = math.max(listHeightFor(1, pitch), math.ceil(cardNeed))
        end
        local listTop = top + headerSpace
        -- A list that got shorter scrolls its selection back into view on this repaint.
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
        -- The item's rows follow the list, and a bar with a button keeps the pane's foot. The spare
        -- room goes into the gap before the bar, because the stack learns its new height only at
        -- the client's next layout and a fill would use the old one.
        local detailTop = listTop + listHeight + small + stripSpace + lineSpace
        pinBox(detail, root, 0, detailTop, 0, 0)
        setShown(detail.spacer, false)
        local room = height - detailTop - need
        need = room > 0 and own.wellBack(detail, height - detailTop) or need
        room = height - detailTop - need
        if surfaced and shownFlag(detail.state) then
            -- The window's idle view takes the room under the list, centred.
            own.fitIdle(detail, (detail._stateSpec.height or LAYOUT.STATE_HEIGHT)
                + math.max(0, room))
        elseif surfaced and own.fillWell(detail, room) then
            own.barGap(detail, nil)
        elseif room > 0 and not shownFlag(detail.state) and own.barHoldsPress(detail.bar) then
            own.barGap(detail, small + room)
        end
        detail:Reflow()
    else
        pinBox(detail, root, detailLeft, top, 0, 0)
        if shownFlag(detail.state) then
            -- An idle pane is its state view alone: at the pane's top in a dock tab, centred in the
            -- column in the window and the auction house's pane.
            local welled = surfaced or pane or watchPane
            own.fitIdle(detail, welled and LAYOUT.STATE_HEIGHT or nil)
            call(bar, "SetSnug", false)
            own.fitSurfaces(detail)
            setShown(detail.spacer, false)
            own.barGap(detail, nil)
            if welled then
                -- The room the short block leaves, less the bar where it still shows below.
                local need = detail:Reflow() or 0
                own.fitIdle(detail, (detail._stateSpec.height or LAYOUT.STATE_HEIGHT)
                    + math.max(0, height - top - need))
            end
        else
            local detailHeight = height - top
            -- Measure the bar in its roomy form: a snug bar puts its line beside its buttons, so
            -- what it saves is wrong for a bar whose line has its own row.
            local ahPane = pane or watchPane
            -- On Retail and WoW Forever this pane's bar closes up only through `own.raiseRooms`,
            -- never for one state's need.
            local roomed = pane and own.updatedClient()
            local function heldSnug()
                return roomed and own.roomLevel(view) >= own.ROOM_SNUG
            end
            if ahPane then call(bar, "SetSnug", heldSnug()) end
            -- The pane's height with a roomy bar, whichever form the bar has now.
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
                -- The bar's spare room is decoration, so it goes before any row.
                if not roomed then own.closeBar(bar, need > detailHeight, ahPane) end
                need = measureDetail(detail)
                -- Where the rows stand on no well, the gap before the bar may go too.
                onWell = detail.well ~= nil and shownFlag(detail.well)
                -- The auction house's pane shrinks all its gaps before any row goes.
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
            -- Rooms kept empty go before a line or a button does.
            while roomed and need > limitNow() and own.raiseRooms(view, detail, bar) do
                need = fitBeforeLines()
            end
            -- On a pane of fixed height the list's lines go first, then the editor's extras.
            if need > limitNow() and own.hideListLines(detail) then
                need = measureDetail(detail)
            end
            -- The Shopping pane has its own order.
            local order = roomed and own.PANE_RUNGS or nil
            local taken = 0
            while need > limitNow() do
                local rung = order ~= nil and order[taken + 1] or (taken + 1)
                if rung == nil or not own.squeezeEditor(detail, rung, rowsWidth) then break end
                taken = taken + 1
                need = measureDetail(detail)
            end
            -- Where room is left again, the text comes back first, then the ages under their
            -- figures.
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
            -- With nothing else left to give up, the bar closes up after all.
            if ahPane and need > limitNow() and call(bar, "SetSnug", true) then
                need = measureDetail(detail)
            end
            -- Room left over goes back to the bar, unless the roomy bar needs more than it said it
            -- saved.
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
            -- The bar stands exactly at the pane's foot in every state, so its buttons never move
            -- between states. The well takes the spare room, or the gap before the bar where there
            -- is no well.
            local room = detailHeight - need
            if not own.fillWell(detail, room) and not own.fillPaneWell(view, detail, room)
                and room ~= 0 and room >= -detail._gap
                and own.barHoldsPress(detail.bar) then
                own.barGap(detail, detail._gap + room)
            end
        end
        detail:Reflow()
        -- The run strip stands at the column's foot, level with the action bar. In another dock tab
        -- it follows a short list instead.
        local stripShown = strip ~= nil and shownFlag(strip)
        -- On Retail and WoW Forever an empty list keeps the strip's room, so its foot does not move
        -- when the first line is added.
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
    -- Shopping's second line depends on the columns `own.fitNames` chose, so it is decided after
    -- them.
    if view.feed ~= nil then
        view.feed:laidOut(view)
    elseif watching then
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
-- For the bar's height hook, which is built before `layoutView` exists.
own.layoutView = layoutView

-- ── The paint ───────────────────────────────────────────────────────────────

-- The bar hides a field it is not given but keeps its text, and a price must not stay on a hidden
-- region.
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

-- ── The editor and the header, painted ──────────────────────────────────────

-- Hidden regions are emptied too, so no price or quantity of the last line stays on the pane.
function own.clearEditor(detail, editing)
    own.painting = true
    local editRow = detail.editRow
    -- Rows change many times in one paint; this makes the stack lay itself out once, afterwards.
    if editRow ~= nil then editRow._inStackPass = true end
    if editRow ~= nil then
        clearLabel(editRow.capSource)
        -- Keep what the player is typing; the paint that follows decides whether it still belongs
        -- to this line.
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
        for _, spec in ipairs(own.FIGURES) do
            local grid = detail[spec.grid]
            if grid ~= nil then
                grid._inStackPass = true
                grid:SetMoney(spec.id, nil)
                if grid.ageChip ~= nil then grid.ageChip:SetQuote(nil) end
            end
        end
        own.hideMarket(detail)
        -- Each paint starts from the whole editor, so what a short pane gave up comes back.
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

-- Runs when a price on the pane goes out of date: it is dropped, and what is still valid is drawn
-- and timed again.
function own.retract()
    if own.dropYards ~= nil then own.dropYards() end
    pcall(BBB.ShoppingRefresh, BBB)
end

-- Handed over only when the lists or the choice changed, so a repaint rebinds no row.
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

-- The rows take the mouse, so each one, and the list itself, passes a dropped item on to the add
-- box.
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
                -- The list is fixed while Watch runs, and the hidden box would keep the item as a
                -- search.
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
        -- A hidden row still holds its hover's lines, so they go too.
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
    -- Never hide the editor's row here, even to show it again: hiding it takes the keyboard from
    -- the box the player is typing in.
    for _, region in ipairs(detail._shopRegions or {}) do
        if region ~= detail.editRow then setShown(region, false) end
    end
    clearBarContext(detail.bar)
    -- Only a difference this file drew comes down here; one drawn by a button in review is that
    -- button's to remove.
    if detail._stopDiff then
        detail._stopDiff = nil
        call(detail.bar, "ClearDiff")
    end
end

-- The lane's sentence where it says more than the panel's reason, or nil where that reason is
-- enough.
local function stopSentence(current, watching)
    if type(current.sentence) == "function" then return current.sentence end
    local reason, detail = current.reason, current.detail
    local ceilingStop = reason == "cap_exceeded" and type(detail) == "table"
        and detail.field == "maxTotal"
    if UI.ShoppingDiffReason(reason, detail) ~= nil and reason ~= "quote_changed"
        and reason ~= "listing_moved" and not current.fundsNeverCovered
        and not ceilingStop then
        return nil
    end
    -- The item is being read again by itself, so the player has nothing to do.
    if current.rereading then
        return function() return label("AH_POST_DEFER_PRICE_STALE", "re-checking the price") end
    end
    -- The difference row already shows both figures, so the sentence says what the button does now.
    if reason == "quote_changed" then return TEXT.quoteMoved end
    local words = watching and own.watchStopWords(reason, detail) or nil
    if words ~= nil then return words end
    local text = ask("AHBuyRefusalText", reason, detail)
    if type(text) ~= "string" or text == "" then return nil end
    return function() return text end
end

-- The Watch tab's wording for a stop about the line, or nil for any other stop.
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

-- Puts the standing stop on the bar: its sentence and the button that answers it.
local function paintStopOn(view, task)
    local detail = view.detail
    local bar = detail.bar
    local current = stopFor(task)
    if current == nil or type(bar) ~= "table" then return false end
    if call(bar:Primary(), "Phase") ~= "review" then return false end
    if current.ack ~= nil then
        -- These questions rest on this item's price, so each stands only while that price is still
        -- valid.
        if current.ack == ACK.capOverHeld or current.ack == ACK.capUnheld then
            if not own.heldStands(task.taskUid) then return false end
            if current.ack == ACK.capOverHeld then view.marketShown = true end
        end
        local question = ackQuestion(ackPromptLive())
        if question == nil then return false end
        -- A question is not a difference, so the panel comes down and the question takes the state
        -- line.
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
        -- Nothing changed: the listing is on a page the client is not holding, so the button loads
        -- that page.
        local page = tonumber(refusal.page)
        call(bar, "ClearDiff")
        setResolver(detail.loadPage.word, function() return TEXT.loadPage(page) end)
        setSecondary(bar, detail.loadPage)
    end
    if sentence ~= nil then
        -- A purse that never held the cost is not a change, so this stop has its own title.
        bar:SetState("review", { becauseResolver = sentence,
            titleResolver = current.fundsNeverCovered and TEXT.fundsShortTitle or nil })
    end
    if current.readingGone then
        -- The row went with the reading, so this review cannot pass; Search this item is the next
        -- step.
        call(bar:Primary(), "SetReason", own.goneReason(current))
    end
    return true
end

-- A stop after the press has already ended, so there is no press in review for `paintStopOn`. The
-- bar shows the stop itself, with Search this item as the next step.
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

-- What Watch's strip says, or nil. It never repeats the pane: with no item selected the pane says
-- the count, a hold or a stop's reason; with one selected the strip says the hold, or that Watch
-- stopped.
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
        -- This paint puts Start watching under the pointer.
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
    -- Until a second search gives a measured pace, use the spacing Watch keeps.
    local sent = type(state.stats) == "table" and tonumber(state.stats.sent) or 0
    if millis <= 0 and sent >= 1 then millis = tonumber(state.spacingMillis) or 0 end
    -- Rounded, so a drift of a few milliseconds does not repaint the surface.
    millis = math.floor(millis / own.WATCH_PACE_STEP + 0.5) * own.WATCH_PACE_STEP
    if phase == "held" then hold = state.hold end
    -- While a category's pages are read, the page stands in the pace's place.
    local deals = type(state.deals) == "table" and state.deals or nil
    local category, page = deals and deals.category or nil, deals and deals.page or nil
    own.watchSeen = table.concat({ phase, tostring(hold), tostring(gate), count,
        category ~= nil and category .. page or millis }, ":")
    own.armWatchTick()
    -- `own.watchHit` can be set before Watch's own phase says "hit".
    if phase == "hit" or own.watchHit ~= nil then return { running = true } end
    if hold ~= nil then
        return { running = true, sentence = not paneSays
            and function() return ask("WatchHoldText", hold) or "" end or nil }
    end
    if gate then
        return { running = true, sentence = function() return ask("WatchHoldText", "gate") or "" end }
    end
    if category ~= nil then
        return { running = true, sentence = function() return TEXT.watchPage(category, page) end }
    end
    return { running = true,
        sentence = millis > 0 and function() return TEXT.runPace(millis) end or nil }
end

own.WATCH_PACE_STEP = 100

-- The game's gate must stay shut this long before the strip says so, or it would flicker with every
-- search.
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

-- Watch repaints the surface for a listing or a stop, but not for a hold or its pace, so the
-- strip's words are read again once a second. This only redraws words; it searches nothing.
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

local function paintRunStrip(view)
    local strip = view.runStrip
    if type(strip) ~= "table" then return false end
    local state = BBB:ShoppingRunState()
    if not state.running and state.otherList then state.searched, state.total = 0, 0 end
    -- With nothing to run there is no button and no empty bar, but a run in progress always keeps
    -- its Stop.
    local offered = state.running or #view.provider.rows > 0
    view.runOffered = offered and true or false
    local compact = view.mode == "compact"
    setShown(strip.toggle, offered and not compact)
    setShown(view.header and view.header.run, offered and compact)
    setShown(strip, offered)
    view.runTrack = state.running or (tonumber(state.total) or 0) > 0
    -- A run that could only be refused has a grey button with the reason; a running one keeps its
    -- Stop.
    local stopping = state.running
    -- Start over takes a click wherever the player stands: it searches nothing itself.
    local over = not stopping and own.finishedList() ~= nil
    if own.noteOver ~= nil then own.noteOver(over) end
    local releaseOff = not stopping and not over and ask("ActionFamilyReleaseOff", "buy") == true
    local away = false
    if not stopping and not releaseOff and not over then
        -- `true` skips the pacing check: a paint searches nothing, so it must not start a wait on
        -- the client's gate.
        local _, why = ask("AHReady", "buy", true)
        away = why == "ah_closed"
    end
    for _, toggle in ipairs({ strip.toggle, view.header and view.header.run or false }) do
        if toggle and type(toggle.SetKey) == "function" then
            if stopping then
                toggle:SetKey("SHOP_RUN_STOP", "Stop")
            elseif over then
                toggle:SetKey("SHOP_RUN_OVER", "Start over")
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
    -- Why the last Run the list press could not start, until the next run or visit.
    local refused = not state.running and own.runRefusal or nil
    strip._paced = nil
    if own.hideSum ~= nil then own.hideSum(strip) end
    if refused ~= nil then
        strip.progress:SetResolver(function() return own.runRefusalText(refused) end)
        clearLabel(strip.pace)
        call(strip.pace, "Hide")
        return true
    end
    -- What the list costs, on Retail and WoW Forever, whenever the run itself has nothing to say.
    if own.paintSum ~= nil and not state.running and state.stopped ~= "throttled"
        and own.paintSum(strip, compact) then
        clearLabel(strip.pace)
        call(strip.pace, "Hide")
        return true
    end
    if state.total == 0 then
        -- Said on the strip too: with nothing selected no bar says that the auction house is
        -- closed.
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

-- Watch's one line on the strip, and Start watching or Stop watching in the header.
function own.paintWatchStrip(view)
    local strip = view.runStrip
    if type(strip) ~= "table" then return false end
    local watch = own.watchStrip(view)
    local watching = watch ~= nil and watch.running == true
    -- New words on the button mean a click already on its way was meant for the old ones.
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

-- The finder's box, or while Watch runs a line saying the list is fixed. The message line says the
-- last add or refusal, else the finder's own line.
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
        -- Words left in the hidden box would hold Watch on "typing" for good.
        if finder ~= nil and (finder:Typed() or finder:Showing()) then finder:Clear() end
        setResolver(header.fixedLine, own.watchFixedWords)
        call(header.fixedLine, "Show")
    else
        -- That the list is fixed is no longer true.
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
            or (finder:Capped() and own.WATCH_FIND_WORDS.capped)
            or (finder:Unmatched() and own.WATCH_FIND_WORDS.none) or nil
        if words ~= nil then
            setResolver(header.message, words)
            call(header.message, "Show")
        end
    end
    own.paintDealsHead(view, running)
end

-- While Watch runs none of these can change, and each says so on its hover.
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

-- A mount off screen lets go of its line so the visible mount can take it, and drops its values. A
-- purchase past its first stage is cancelled with the client first, because no button is left to
-- finish or decline it.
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
            -- Cancel only this mount's own purchase: the client holds one at a time, and it may be
            -- another mount's.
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

-- A purchase standing at Complete purchase is cancelled when the tab is hidden. One already waiting
-- on the game is left alone, and the buy lane follows it.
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

-- On Retail and WoW Forever a hidden Shopping mount lets go at once, a purchase standing at
-- Complete purchase included.
function own.shopMountHidden(view)
    if not own.updatedClient() or viewIsVisible(view) then return end
    releaseHidden(view)
    if view.feed ~= nil then
        view.feed.sighted = false
        view.feed:shown(false)
        return
    end
    own.sighted = own.shopInSight()
    if not own.sighted then own.overFor = nil end
    -- A Quantity box hidden with the keyboard puts back the figure it opened with, though what was typed
    -- is the line's already: no draft of it stands, and the next paint writes the line's own.
    local editRow = type(view.detail) == "table" and view.detail.editRow or nil
    if editRow ~= nil and own.qtyDraftBox ~= nil and own.qtyDraftBox == editRow.qty then
        own.qtyDraftKey, own.qtyDraftBox, own.qtyRefused = nil, nil, nil
    end
end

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
        if view.feed ~= nil then
            pcall(view.feed.prepareEmpty, view.feed, view)
        else
            pcall(own.prepareEmpty, view)
        end
        -- The same provider every time, so the list keeps its scroll, sort and selection.
        if view._columns ~= nil then view.provider.columns = view._columns end
        pcall(view.list.SetProvider, view.list, view.provider)
        call(view.list.stateView, "SetPlacement", "center")
    end
    local watching = view.kind == "watch"
    pcall(watching and own.paintWatchStrip or paintRunStrip, view)
    pcall(paintView, view)
    if view.feed ~= nil then
        pcall(view.feed.paintHeader, view.feed, view)
    else
        pcall(watching and own.paintWatchHeader or own.paintHeader, view)
    end
    pcall(paintTitle, view)
    pcall(layoutView, view)
    pcall(mirrorSelection, view)
    pcall(own.hookDrops, view)
    -- A price on the pane is taken down when the time it may be shown ends. Each age chip updates
    -- itself (`true`), so a price without an end arms no repaint of the whole pane.
    if (view.marketShown or (view.kind == "shopping" and own.heldShown))
        and type(UI.ArmPriceRetraction) == "function" then
        pcall(UI.ArmPriceRetraction, view.root, own.retract, true)
    elseif type(UI.StandDownPriceRetraction) == "function" then
        pcall(UI.StandDownPriceRetraction, view.root)
    end
    return true
end

--- Repaints every mounted view. Runs from clicks and events; nothing polls.
function BBB:ShoppingRefresh()
    notePlanSequence()
    own.settle()
    -- Watch searches over the page a Shopping reading came from, so that reading goes before any
    -- button is armed on it.
    if own.watchViewVisible() then own.watchLetShoppingReadingGo() end
    refillProvider()
    -- A write from inside these paints (a box losing the keyboard as its row hides) then repaints
    -- on the next frame instead of re-entering this loop.
    local outer = own.inPaint
    own.inPaint = true
    own.watchPaneSeen = nil
    local ok, err = pcall(function()
        for _, view in ipairs(views) do repaint(view) end
    end)
    own.inPaint = outer
    if not ok then error(err, 0) end
    own.settleWatchHit()
    -- Item names are listened for only while a mount is on screen.
    for _, view in ipairs(views) do
        if viewIsVisible(view) then
            own.syncItemInfo(true)
            break
        end
    end
    own.refitDock()
    return #views
end

-- ── The registration ────────────────────────────────────────────────────────

-- Bound before any view can be built.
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

-- For the tests: the height declared to the dock, and the tallest measured this visit (nil once the
-- auction house closes).
BBB._seams.ShoppingCompactHold = function(container)
    local view = viewFor(container)
    if view == nil then return nil end
    return view.compactDeclared, view.compactLatch
end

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
    -- Inner sizes, before the dock's own parts.
    contentWidth = function(container, mode)
        if isCompact(container, mode) then return compactWidth() end
        return BBB:ShoppingListWidth() + themeSpace("md", 8)
            + UI.SHOPPING_DETAIL_MIN_WIDTH
    end,
    contentHeight = function(container, mode)
        if isCompact(container, mode) then
            -- The height kept for the visit, not the state on screen, so a selection never resizes
            -- the dock.
            local view = viewFor(container)
            return (view and (view.compactDeclared or view.compactNeed))
                or UI.SHOPPING_COMPACT_MIN_HEIGHT
        end
        return UI.SHOPPING_LIST_HEIGHT
    end,
    contentMinimum = true,
    -- The dock sets "compact" or "wide"; a window section chooses by its width.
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

-- The Watch tab (WoW Forever): a dock tab without a window section. It is registered on every
-- client and builds only where Watch's engine loaded.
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
    -- The Deals and Upgrades tabs: a tab each, where UI/HouseFeeds.lua loaded and offers it.
    for _, feed in ipairs(own.feeds) do
        pcall(UI.RegisterDockOnlySurface, feed.id, {
            contentWidth = entry.contentWidth, contentHeight = entry.contentHeight,
            contentMinimum = true, layout = entry.layout,
            offered = function(building) return feed:offered(building) end,
            build = function(container, host)
                local view = feed:offered() and buildView(container, host, feed.id) or nil
                if view == nil then return false end
                bindLatePainters(view)
                BBB:ShoppingRefresh()
                return true
            end,
            tabKey = feed.tabKey, tabFallback = feed.tabFallback,
        })
    end
end
