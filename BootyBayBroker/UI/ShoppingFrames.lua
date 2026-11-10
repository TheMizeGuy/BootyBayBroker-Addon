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
local own, views, provider = shopping.own, shopping.views, shopping.provider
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
        return label("AH_BUY_TRY_AGAIN", "Checked bags and mail: try again")
    end,
    RUN_START = function() return label("SHOP_RUN_START", "Run the list") end,
    RUN_STOP = function() return label("SHOP_RUN_STOP", "Stop") end,
    REDUCE = function()
        return label("SHOP_REDUCE_REMAINING", "Reduce remaining to what I have")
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
    RESET_BOUGHT = function() return label("SHOP_RESET_BOUGHT", "Reset bought") end,
    REMOVE_LINE = function() return label("SHOP_REMOVE_LINE", "Remove from list") end,
    RUN_AT_HOUSE = function()
        return label("SHOP_RUN_AT_HOUSE", "Open the auction house to run the list.")
    end,
    COMBAT = function()
        return label("SHOP_COMBAT_BECAUSE", "Buy next comes back when the fight ends.")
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

-- The question a live prompt asks, as a resolver, or nil.
local function ackQuestion(prompt)
    if prompt == nil then return nil end
    if prompt.kind == ACK.overDelivery then
        local count, remaining = prompt.count or 0, prompt.remaining or 0
        return function() return TEXT.overDelivery(count, remaining) end
    end
    if prompt.kind == ACK.capStale then
        -- Both spans in the shared age form ("2 h ago", "1 h"), never a minutes-only
        -- count that reads "1440m ago" for a day. The age keeps its next unit down, so
        -- it never reads as the allowance it is past.
        local ageSeconds, maxSeconds = prompt.ageSeconds or 0, prompt.maxAgeSeconds or 0
        return function()
            local age = BBB.AgeAgoText(ageSeconds, { units = 2 }) or ""
            local allowed = BBB.AgeSpanText(maxSeconds) or BBB.AgeAgoText(maxSeconds) or ""
            return TEXT.capStale(age, allowed)
        end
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

local function buildBand(detail)
    local band = lineRow(detail, LAYOUT.BAND_HEAD_HEIGHT + LAYOUT.BAND_ROW_HEIGHT)
    if band == nil then return nil end
    detail.bandFrame = band
    detail:Add(band, { measure = true })
    detail.bandTitle = UI.Label(band, { font = "small", color = "text.mid" })
    call(detail.bandTitle, "SetPoint", "TOPLEFT", band, "TOPLEFT", 0, 0)
    call(detail.bandTitle, "SetPoint", "TOPRIGHT", band, "TOPRIGHT", 0, 0)
    band.title = detail.bandTitle
    detail.bandHead = {}
    detail.band = {}
    -- ALL SEVEN built, whatever the player has chosen: WoW frames cannot be destroyed,
    -- so a band rebuilt on every column change would leak a full set of regions per
    -- change. The layout places the chosen ones that fit and the paint CLEARS the
    -- rest, which is rule 2 applied to a column the player turned off.
    for _, token in ipairs(UI.SHOPPING_COLUMNS) do
        local head = UI.Label(band, { font = "small", color = "text.low",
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
                cell = UI.MoneyText(band, opts)
            elseif kind == "number" then
                cell = UI.Value(band, opts)
            else
                opts.font = "small"
                opts.color = "text.mid"
                cell = UI.Label(band, opts)
            end
            row[token] = cell
            band["band" .. index .. token] = cell
            -- A named handle on the pane as well, which is what the suites read.
            detail["band" .. index .. token] = cell
        end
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
        captionFn = spec.label,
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
    local boxWidth = frameWidth(box, own.CAP_BOX_WIDTH)
    local chrome = boxWidth - frameWidth(placeholder, boxWidth - 8)
    if chrome < 0 then chrome = 8 end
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
    if drafting and copper ~= nil then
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
        clearLabel(source)
        return
    end
    local age = task.capSetAt and ask("ScanAgeText", task.capSetAt) or nil
    local basis = task.capBasis
    setResolver(source, function() return TEXT.localCapSource(basis, age) end)
end

-- ── The list header: the picker, the add box, and the list's own presses ────
--
-- Above the left list, in both mounts. The PICKER shows every row, the synced rows, or
-- one of the player's lists; its popup is built here and pooled, takes the room the list
-- gives up, scrolls past that, and is parented to the pane's root. The ADD BOX takes a
-- drag or a shift-click (UI.ItemDropTarget); a drag onto the list lands there too.
own.PICKER_ROW_HEIGHT = 20
own.HEADER_ROW = 24

function own.buildHeader(view, root)
    local header = UI.Frame(root, {})
    if header == nil then return nil end
    view.header = header
    view.container.header = header

    -- The picker reads as a dropdown (an input's ground and edge, the list's name, the
    -- disclosure wedge); its popup is this file's own, since it takes the list's place
    -- and scrolls.
    header.picker = UI.Button(header, {
        kind = "flat", width = 160, height = own.HEADER_ROW,
        onClick = function() own.togglePicker(view) end,
    })
    if header.picker ~= nil then
        local picker = header.picker
        picker.field = own.cue(picker, "bg.row", { { "TOPLEFT", picker, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", picker, "BOTTOMRIGHT", 0, 0 } })
        call(picker.field, "SetDrawLayer", "BACKGROUND", -2)
        call(picker.field, "Show")
        local theme = UI.Theme
        if type(theme) == "table" and type(theme.border) == "function" then
            pcall(theme.border, picker, "line.hard")
        end
        picker.chevron = own.wedge(picker, LAYOUT.PRESS_PADDING)
        picker.word = UI.Label(picker, { font = "body", color = "text.hi" })
        call(picker.word, "SetPoint", "LEFT", picker, "LEFT", LAYOUT.PRESS_PADDING, 0)
        call(picker.word, "SetPoint", "RIGHT", picker, "RIGHT",
            -(2 * LAYOUT.PRESS_PADDING + own.WEDGE_WIDTH), 0)
    end
    header.newList = UI.Button(header, {
        kind = "secondary", width = 90, height = own.HEADER_ROW,
        key = "SHOP_LIST_NEW", fallback = "New list",
        onClick = function() own.newListPress(view) end,
    })
    fitPress(header.newList, 70, 160)

    header.drop = UI.ItemDropTarget(header, {
        height = own.HEADER_ROW,
        onItem = function(itemId)
            BBB:ShoppingAddItem(itemId, 1)
            if header.drop ~= nil then header.drop:Clear() end
        end,
    })

    -- The name box, for a new list and a rename, with its caption before it: an
    -- empty field under the picker read as a second list dropdown.
    header.nameLabel = UI.Label(header, { font = "body", color = "text.mid" })
    setResolver(header.nameLabel, TEXT.nameLabel)
    header.nameBox = UI.EditBox(header, {
        height = own.HEADER_ROW, maxLetters = 48,
        placeholderKey = "SHOP_LIST_NAME_PLACEHOLDER", placeholderFallback = "Name the list",
        onEnter = function(text) own.commitName(text) end,
    })
    header.save = UI.Button(header, {
        kind = "primary", width = 70, height = own.HEADER_ROW,
        key = "SHOP_LIST_SAVE", fallback = "Save",
        onClick = function() own.commitName(header.nameBox and header.nameBox:GetContents()) end,
    })
    fitPress(header.save, 60, 120)
    header.cancel = UI.Button(header, {
        kind = "ghost", width = 70, height = own.HEADER_ROW,
        key = "SHOP_LIST_CANCEL", fallback = "Cancel",
        onClick = function()
            own.editing, own.confirmDelete = nil, nil
            BBB:ShoppingRefresh()
        end,
    })
    fitPress(header.cancel, 60, 120)

    -- The list's own presses.
    header.rename = UI.Button(header, {
        kind = "ghost", width = 80, height = own.HEADER_ROW,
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
    local function deletePress()
        local listId = own.contextListId()
        if listId == nil then return end
        if own.confirmDelete == listId then
            BBB:ShoppingDeleteList(listId)
        else
            own.confirmDelete, own.editing = listId, nil
            BBB:ShoppingRefresh()
        end
    end
    header.delete = UI.Button(header, {
        kind = "ghost", width = 80, height = own.HEADER_ROW,
        key = "SHOP_LIST_DELETE", fallback = "Delete",
        onClick = deletePress,
    })
    fitPress(header.delete, 60, 140)
    header.deleteConfirm = UI.Button(header, {
        kind = "danger", width = 80, height = own.HEADER_ROW,
        key = "SHOP_LIST_DELETE", fallback = "Delete",
        onClick = deletePress,
    })
    fitPress(header.deleteConfirm, 60, 140)
    header.moveUp = UI.Button(header, {
        kind = "ghost", width = 80, height = own.HEADER_ROW,
        key = "SHOP_LIST_MOVE_UP", fallback = "Move list up",
        onClick = function() BBB:ShoppingMoveList(own.contextListId(), -1) end,
    })
    fitPress(header.moveUp, 60, 140)
    header.moveDown = UI.Button(header, {
        kind = "ghost", width = 90, height = own.HEADER_ROW,
        key = "SHOP_LIST_MOVE_DOWN", fallback = "Move list down",
        onClick = function() BBB:ShoppingMoveList(own.contextListId(), 1) end,
    })
    fitPress(header.moveDown, 60, 140)
    header.copy = UI.Button(header, {
        kind = "secondary", width = 140, height = own.HEADER_ROW,
        key = "SHOP_LIST_COPY", fallback = "Copy to my lists",
        onClick = function() BBB:ShoppingCopySynced() end,
    })
    fitPress(header.copy, 110, 220)

    -- The confirm sentence and the message line, both wrapping.
    header.confirm = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.hi" })
    header.message = UI.TextBlock(header, { maxLines = 2, font = "small", color = "text.mid" })

    -- The picker's popup, on the pane's own root.
    local popup = UI.Frame(root, { bg = "bg.panel", border = "line.hard", strata = "DIALOG" })
    header.popup = popup
    if popup ~= nil then
        popup.rows = {}
        call(popup, "Hide")
        call(popup, "EnableMouseWheel", true)
        call(popup, "SetScript", "OnMouseWheel", function(_, delta)
            own.pickerOffset = (own.pickerOffset or 0) - (tonumber(delta) or 0)
            own.paintPicker(view)
        end)
        -- More lists than the room holds: a scroll bar says so, and drags.
        popup.scrollBar = UI.ScrollBar(popup, {
            point = { { "TOPRIGHT", popup, "TOPRIGHT", 0, 0 },
                { "BOTTOMRIGHT", popup, "BOTTOMRIGHT", 0, 0 } },
            onChange = function(offset)
                own.pickerOffset = offset
                own.paintPicker(view)
            end,
        })
    end
    return header
end

-- A flat cue on a picker row, as a TEXTURE on the row (a child frame would paint over
-- the row's own word), in a theme token, hidden until the row is the list showing.
function own.cue(row, token, points)
    if type(row) ~= "table" or type(row.CreateTexture) ~= "function" then return nil end
    local ok, texture = pcall(row.CreateTexture, row, nil, "BACKGROUND")
    if not ok or type(texture) ~= "table" then return nil end
    for _, p in ipairs(points) do call(texture, "SetPoint", p[1], p[2], p[3], p[4], p[5]) end
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.color) == "function" then
        local okColor, r, g, b, a = pcall(theme.color, token)
        if okColor and type(r) == "number" then call(texture, "SetColorTexture", r, g, b, a) end
    end
    call(texture, "Hide")
    return texture
end

-- The disclosure wedge a dropdown field carries at its right end, centred on the
-- field's middle, in text.mid: the atlas's chevron, whose stroke spans half its cell,
-- so a cell of WEDGE_CELL units draws a WEDGE_WIDTH-wide mark. Where the atlas cannot
-- draw, four one-unit bars narrowing downward. Never a font glyph, so no client face
-- has to draw a triangle.
own.WEDGE_WIDTH = 8
own.WEDGE_CELL = 16

-- One cell of the theme's glyph atlas as a texture on `parent`, `size` units square on
-- the pixel grid, tinted with `token`; nil where the theme names no such cell or the
-- client refused the file.
function own.glyph(parent, name, size, token)
    local theme = UI.Theme
    if type(parent) ~= "table" or type(parent.CreateTexture) ~= "function"
        or type(theme) ~= "table" or type(theme.glyph) ~= "function" then
        return nil
    end
    local okCell, cell = pcall(theme.glyph, name)
    if not okCell or type(cell) ~= "table" or type(cell.path) ~= "string" then return nil end
    local ok, texture = pcall(parent.CreateTexture, parent, nil, "ARTWORK")
    if not ok or type(texture) ~= "table" then return nil end
    if call(texture, "SetTexture", cell.path) == false then
        call(texture, "Hide")
        return nil
    end
    call(texture, "SetTexCoord", cell.left, cell.right, cell.top, cell.bottom)
    if type(theme.snap) == "function" then
        local okSize, snapped = pcall(theme.snap, parent, size)
        if okSize and type(snapped) == "number" and snapped > 0 then size = snapped end
    end
    call(texture, "SetSize", size, size)
    if type(UI.TintIcon) == "function" then pcall(UI.TintIcon, texture, token) end
    return texture
end

function own.wedge(button, inset)
    local chevron = own.glyph(button, "chevronDown", own.WEDGE_CELL, "text.mid")
    if chevron ~= nil then
        call(chevron, "SetPoint", "CENTER", button, "RIGHT", -(inset + own.WEDGE_WIDTH / 2), 0)
        return { chevron }
    end
    local bars, previous = {}, nil
    for _, width in ipairs({ 8, 6, 4, 2 }) do
        local points
        if previous == nil then
            points = { { "TOPRIGHT", button, "RIGHT", -inset, 2 } }
        else
            points = { { "TOP", previous, "BOTTOM", 0, 0 } }
        end
        local bar = own.cue(button, "text.mid", points)
        if bar == nil then break end
        call(bar, "SetDrawLayer", "ARTWORK")
        call(bar, "SetWidth", width)
        call(bar, "SetHeight", 1)
        call(bar, "Show")
        bars[#bars + 1] = bar
        previous = bar
    end
    return bars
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

-- One pooled popup row, built the first time the popup needs that many.
function own.pickerRow(view, index)
    local popup = view.header and view.header.popup
    if popup == nil then return nil end
    local row = popup.rows[index]
    if row ~= nil then return row end
    -- A row of the list, not a press: no box of its own (the accent bar and the fill
    -- mark the list showing), the hover ground alone under the pointer.
    row = UI.Button(popup, {
        kind = "ghost", border = false, height = own.PICKER_ROW_HEIGHT,
        onClick = function(self)
            local choice = self._choice
            own.pickerOpen = false
            if choice ~= nil then BBB:ShoppingPickList(choice) else BBB:ShoppingRefresh() end
        end,
    })
    if row == nil then return nil end
    row.word = UI.Label(row, { font = "body", color = "text.hi" })
    call(row.word, "SetPoint", "LEFT", row, "LEFT", LAYOUT.PRESS_PADDING, 0)
    call(row.word, "SetPoint", "RIGHT", row, "RIGHT", -LAYOUT.PRESS_PADDING, 0)
    -- The list showing is marked by TWO cues, never colour alone: an accent bar on
    -- the leading edge, a dropdown's select mark two physical pixels wide, and a fill
    -- from the bar's edge.
    row.accent = own.cue(row, "accent", { { "TOPLEFT", row, "TOPLEFT", 0, 0 },
        { "BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0 } })
    local theme = UI.Theme
    if row.accent ~= nil and (type(theme) ~= "table" or type(theme.SetPixelSize) ~= "function"
        or not pcall(theme.SetPixelSize, row.accent, 2, "w")) then
        call(row.accent, "SetWidth", 2)
    end
    row.fill = own.cue(row, "bg.active", { row.accent ~= nil
        and { "TOPLEFT", row.accent, "TOPRIGHT", 0, 0 } or { "TOPLEFT", row, "TOPLEFT", 0, 0 },
        { "BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0 } })
    popup.rows[index] = row
    return row
end

function own.togglePicker(view)
    own.pickerOpen = not own.pickerOpen
    own.pickerOffset = 0
    -- The layout places the run strip from the picker's state: at the column's foot
    -- under the open popup, under the card once it closes.
    if own.layoutView ~= nil and viewIsVisible(view) then pcall(own.layoutView, view) end
    own.paintPicker(view)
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

-- A tooltip register's colour (the kit's tip.head and tip.body tokens), or the
-- client's own tooltip colours where the theme did not load.
function own.tipColor(token, r, g, b)
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.color) == "function" then
        local ok, tr, tg, tb = pcall(theme.color, token)
        if ok and type(tr) == "number" then return tr, tg, tb end
    end
    return r, g, b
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
        if type(self._said) == "string" then
            local r, g, b = own.tipColor("tip.head", 1, 0.82, 0)
            pcall(tip.AddLine, tip, self._said, r, g, b)
        end
        local r, g, b = own.tipColor("tip.body", 1, 1, 1)
        for _, name in ipairs(names) do pcall(tip.AddLine, tip, name, r, g, b) end
        if type(tip.Show) == "function" then pcall(tip.Show, tip) end
    end)
    call(row, "SetScript", "OnLeave", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
        if type(tip.GetOwner) == "function" then
            local ok, owner = pcall(tip.GetOwner, tip)
            if ok and owner ~= nil and owner ~= self then return end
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

local function buildDetail(view, root)
    local detail = UI.Stack(root, { gap = "sm" })
    if detail == nil then return nil end
    view.detail = detail
    -- The handle the CONTAINER keeps: every fence walk follows non-underscore handles.
    view.container.detail = detail

    -- State (a)'s sentence, as the stack's first child. How tall it stands is the
    -- layout's to say (own.fitIdle): the stack reads this spec again on every reflow.
    detail.state = UI.StateView(detail, { height = LAYOUT.STATE_HEIGHT })
    detail._stateSpec = { height = LAYOUT.STATE_HEIGHT }
    detail:Add(detail.state, detail._stateSpec)

    -- The task's item, tall enough to be a target: it takes the pointer for the
    -- item's tooltip and the shift-click that links it.
    detail.item = UI.ItemCell(detail, { height = LAYOUT.ITEM_HEIGHT, size = LAYOUT.ITEM_ICON })
    detail:Add(detail.item, { height = LAYOUT.ITEM_HEIGHT })

    -- The list the task came from: website-authored, so one truncated line with its
    -- whole self on the hover (spec 2026-09-22 section 2.5).
    -- Two lines: a synced task's title, the website's own words for it, runs longer
    -- than a list's name.
    detail.listName = UI.TextBlock(detail, { maxLines = 2, font = "small",
        color = "text.mid" })
    detail:Add(detail.listName, { measure = true })

    -- The other lists the same item is on, on a line of their own under the list's name
    -- (joined onto the name, the count was what a long name cut off): up to two lines,
    -- its hover naming every one.
    local alsoRow = lineRow(detail, 0)
    detail.alsoOn = alsoRow
    if alsoRow ~= nil then
        detail:Add(alsoRow, { measure = true })
        alsoRow.words = UI.Label(alsoRow, { font = "small", color = "text.mid",
            wrap = true, maxLines = 2,
            point = { { "TOPLEFT", alsoRow, "TOPLEFT", 0, 0 },
                { "TOPRIGHT", alsoRow, "TOPRIGHT", 0, 0 } } })
        own.hoverAlsoOn(alsoRow)
    end

    -- The identity line: the lane's own progress, the player's own stock and the
    -- displayed remaining. Folded onto two lines where one cannot hold all three.
    local identity = lineRow(detail, LAYOUT.LINE_HEIGHT)
    detail.identity = identity
    detail:Add(identity, { measure = true })
    identity.quantity = UI.Label(identity, { font = "body", color = "text.hi" })
    identity.stock = UI.Label(identity, { font = "small", color = "text.mid" })
    identity.remaining = UI.Label(identity, { font = "small", color = "text.mid",
        justify = "RIGHT" })
    detail.quantity, detail.stock, detail.remaining =
        identity.quantity, identity.stock, identity.remaining

    -- A local line's editor, between what the line is and what the search found.
    local editorRegions = own.buildEditor(detail)

    -- The cap line: its label, the money and the legend entry's name and age, folded
    -- the same way.
    local capRow = lineRow(detail, LAYOUT.LINE_HEIGHT)
    detail.capRow = capRow
    detail:Add(capRow, { measure = true })
    capRow.capLabel = UI.Label(capRow, { font = "small", color = "text.mid" })
    -- The pane's figures in its one money style: the short table form the band draws.
    capRow.cap = UI.MoneyText(capRow, { mode = "table", justify = "LEFT", pad = false })
    -- The legend entry's source in the player's words and its age in the shared form,
    -- through the one renderer of a figure's attribution; no raw token reaches the screen.
    capRow.capSource = UI.SourceAgeChip(capRow)
    -- The plan's ceiling on the whole purchase, on its own line under the cap each,
    -- where the block sets one: the most a stack may cost in all, which the lane
    -- refuses past however cheap each unit is.
    capRow.ceilingLabel = UI.Label(capRow, { font = "small", color = "text.mid" })
    capRow.ceiling = UI.MoneyText(capRow, { mode = "table", justify = "LEFT", pad = false })
    detail.capLabel, detail.cap, detail.capSource =
        capRow.capLabel, capRow.cap, capRow.capSource
    detail.ceilingLabel, detail.ceiling = capRow.ceilingLabel, capRow.ceiling

    buildBand(detail)

    -- What happened to this task, or why it cannot be bought here.
    detail.outcome = UI.TextBlock(detail, { maxLines = 2, font = "body",
        color = "text.hi" })
    detail:Add(detail.outcome, { measure = true })

    -- The two stock presses (section 9.8). Plain buttons, deliberately: neither is an
    -- economically consequential action — one moves a display-only number and the
    -- other records a skip — so a confirmation shape would read as a third purchase
    -- affordance.
    local stockRow = lineRow(detail, LAYOUT.PRESS_HEIGHT)
    detail.stockRow = stockRow
    detail:Add(stockRow, { measure = true })
    stockRow.reduce = UI.Button(stockRow, {
        kind = "ghost", width = 200, height = LAYOUT.PRESS_HEIGHT,
        key = "SHOP_REDUCE_REMAINING", fallback = "Reduce remaining to what I have",
        onClick = function() BBB:ShoppingReduceRemaining() end,
    })
    fitPress(stockRow.reduce, 120, 260)
    stockRow.alreadyStocked = UI.Button(stockRow, {
        kind = "ghost", width = 160, height = LAYOUT.PRESS_HEIGHT,
        key = "SHOP_ALREADY_STOCKED", fallback = "I have enough",
        onClick = function() BBB:ShoppingAlreadyStocked() end,
    })
    fitPress(stockRow.alreadyStocked, 100, 220)
    detail.reduce, detail.alreadyStocked = stockRow.reduce, stockRow.alreadyStocked

    -- State (d)'s one press, a plain button and NOT a ConfirmButton: nothing economic
    -- happens, and a confirmation shape would read as a purchase affordance in the one
    -- state that has none. On its own row: the bar caps a secondary at 200, and this
    -- sentence must be readable. Stacked UNDER the bar (below), after the Not confirmed
    -- sentence it answers.
    local tryRow = lineRow(detail, LAYOUT.PRESS_HEIGHT)
    detail.tryRow = tryRow
    tryRow.tryAgain = UI.Button(tryRow, {
        kind = "secondary", width = 260, height = LAYOUT.PRESS_HEIGHT,
        -- AHBuy.lua's own key, resolved a second time rather than re-minted.
        key = "AH_BUY_TRY_AGAIN", fallback = "Checked bags and mail: try again",
        onClick = function() BBB:ShoppingAcknowledge() end,
    })
    fitPress(tryRow.tryAgain, 160, 356)
    call(tryRow.tryAgain, "SetPoint", "TOPLEFT", tryRow, "TOPLEFT", 0, 0)
    detail.tryAgain = tryRow.tryAgain

    -- The standing commodity quote, in words, with its money in the sentence.
    detail.quoteLine = UI.TextBlock(detail, { maxLines = 2, font = "small",
        color = "text.mid" })
    detail:Add(detail.quoteLine, { measure = true })

    -- What holds the bar at the wide pane's foot while it holds a press
    -- (own.barHoldsPress), so the room the item's rows leave stands between them and the
    -- bar. The compact pane gives that room as the gap before the bar (own.barGap).
    detail.spacer = UI.Frame(detail, {})
    detail:Add(detail.spacer, { fill = true, min = 0 })

    -- The action bar, the pane's last child. No Skip on its difference panel (the bar's
    -- own Skip is the one). ITS CONTEXT YIELDS: the band above draws the listing's count,
    -- each and total, so the press keeps its whole word and the item its whole name. A
    -- line the bar grows after the paint (combat, a stale reading) re-lays the pane and
    -- refits the dock, never from inside this file's own paint.
    detail.bar = UI.ActionBar(detail, { family = "buy", contextYields = true,
        -- The combat line names the press that comes back, as Auctioning's does; not over
        -- a guided row, where no Buy next comes back, so the kit's own line stands.
        combatSentence = function()
            local bar = detail.bar
            local primary = type(bar) == "table" and bar:Primary() or nil
            if call(primary, "Mechanism") == "player-executes" then return UI.CombatText() end
            return CAPTION.COMBAT()
        end,
        onHeightChanged = function()
            if own.inPaint or own.layoutView == nil then return end
            pcall(own.layoutView, view)
            own.refitDock()
        end,
    })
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
        onClick = function() BBB:ShoppingSearch() end,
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
        onClick = function() BBB:ShoppingSearch() end,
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

    for _, press in ipairs({ detail.search, detail.loadPage, detail.ack, detail.skip,
        detail.searchAgain, detail.dontBuy }) do
        call(press, "Hide")
    end

    -- Every region a paint clears and hides before it shows what its state renders,
    -- listed once rather than built per paint.
    detail._shopRegions = { detail.state, detail.item, detail.listName, alsoRow, identity,
        capRow, detail.bandFrame, detail.outcome, stockRow, tryRow, detail.quoteLine,
        detail.search, detail.loadPage, detail.ack, detail.skip, stockRow.reduce,
        stockRow.alreadyStocked, tryRow.tryAgain, detail.searchAgain, detail.dontBuy }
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

    local presses = {}
    for index, parent in ipairs({ strip, view.header }) do
        local press = parent ~= nil and UI.Button(parent, {
            kind = "secondary", width = 120, size = "lg", height = LAYOUT.PRESS_HEIGHT,
            key = "SHOP_RUN_START", fallback = "Run the list",
            onClick = function() own.runPress() end,
        }) or nil
        fitPressToWords(press, 90, 180, {
            { "SHOP_RUN_STOP", "Stop" },
            { "SHOP_RUN_START", "Run the list" },
        })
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
-- section's name at the TITLE step, as UI.SectionHeader draws every section's, and how
-- much of the list has been searched.
local function buildTitleRow(view, root)
    local row = UI.Frame(root, { height = LAYOUT.TITLE_HEIGHT })
    if row == nil then return nil end
    view.titleRow = row
    view.container.titleRow = row
    row.title = UI.Label(row, { font = "title", color = "text.hi",
        point = { "LEFT", row, "LEFT", 0, 0 } })
    call(row.title, "SetWordWrap", false)
    setResolver(row.title, TEXT.title)
    row.meta = UI.Label(row, { font = "small", color = "text.mid", justify = "RIGHT",
        point = { { "LEFT", row.title or row, row.title and "RIGHT" or "LEFT", 12, 0 },
            { "RIGHT", row, "RIGHT", 0, 0 } } })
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
    if view.dirty and viewIsVisible(view) then BBB:ShoppingRefresh() end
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
    -- What to do IN GAME, for an empty list (no list of the player's own, or one with
    -- nothing on it); never the shell's shared next step that points at the site.
    model.becauseResolver = function()
        if #own.lists() == 0 then return TEXT.emptyNoLists() end
        return TEXT.emptyList()
    end
    model.nextResolver = function()
        if #own.lists() == 0 then return TEXT.emptyNoListsNext() end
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

local function buildView(container, host)
    local view = { container = container, host = host, dock = isDockHost(host) }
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
    call(root, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, 0)
    call(root, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)

    if not view.dock then buildTitleRow(view, root) end
    own.buildHeader(view, root)

    -- The left column: the task list, and the run strip at its foot. Laid out by hand
    -- rather than stacked: the list is sized through its own `SetListSize`, which is
    -- the one resize that arms nothing, and a stack given an explicit size queues a
    -- reflow timer on every paint a section walk makes.
    view.emptyModel = emptyListModel(view)
    local list = UI.List(root, {
        width = BBB:ShoppingListWidth(), emptyState = view.emptyModel,
        -- The OPENING pool: the list sizes its rows from its frame from the first
        -- layout on, but a list built at zero would bind no row until then.
        height = UI.SHOPPING_LIST_HEIGHT - LAYOUT.STRIP_WIDE_HEIGHT,
        -- The list announces a selection by handing back ITSELF, so the ids are read
        -- off it rather than expected as an argument. A selection this file MIRRORED
        -- into the list is not the player's, and is not echoed back.
        onSelectionChanged = function(announced)
            if view.mirroring then return end
            local uid
            if type(announced) == "table" and type(announced.Selection) == "function" then
                local ok, ids = pcall(announced.Selection, announced)
                if ok and type(ids) == "table" then uid = ids[1] end
            end
            -- The click put the row under the pointer; nothing needs scrolling to it.
            view.scrolledTo = uid
            BBB:ShoppingSelect(uid)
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
-- rung), cut but whole on the grid's hover (own.hoverAge).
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

function own.layoutEditor(detail, width)
    local editRow = detail.editRow
    if editRow == nil then return end
    local press = LAYOUT.PRESS_HEIGHT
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
    -- The saved figure's source, under the box at the grid's value column.
    local sourceRow, source = detail.capSourceRow, editRow.capSource
    if sourceRow ~= nil and source ~= nil then
        local valueX = (type(editRow.LabelWidth) == "function" and editRow:LabelWidth() or 0)
            + themeSpace("md", 8)
        pin(source, "TOPLEFT", sourceRow, "TOPLEFT", valueX, -1)
        call(source, "SetWidth", math.max(1, width - valueX))
        -- The row keeps its height whether or not the line has a saved figure to
        -- name, so the market figures under it stay put from line to line; only the
        -- squeeze ladder's first rung takes it (own.squeezeEditor), and then it is
        -- down rather than a placed row of no height.
        local kept = shownFlag(source) and shownFlag(editRow)
        sourceRow._shopHeight = kept and LAYOUT.STRIP_LINE_HEIGHT or 0
        setShown(sourceRow, kept)
    end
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
        -- The two presses that fill the max price start at the left; the line's own
        -- two sit at the right end, Remove from list last, apart from the figures they
        -- do not touch: on the same row where the width holds all of them, else on a
        -- row of their own under the others.
        local gap = themeSpace("md", 8)
        local uses, actions = {}, {}
        for _, name in ipairs({ "useMarket", "useBuyout" }) do
            if shownFlag(presses[name]) then uses[#uses + 1] = name end
        end
        for _, name in ipairs({ "resetBought", "remove" }) do
            if shownFlag(presses[name]) then actions[#actions + 1] = name end
        end
        local function span(names)
            local total = 0
            for index, name in ipairs(names) do
                total = total + frameWidth(presses[name], 120) + (index > 1 and gap or 0)
            end
            return total
        end
        local used
        local y = 0
        if #uses > 0 and #actions > 0 and span(uses) + gap + span(actions) <= width then
            local x = 0
            for _, name in ipairs(uses) do
                pin(presses[name], "TOPLEFT", presses, "TOPLEFT", x, 0)
                x = x + frameWidth(presses[name], 120) + gap
            end
            used = press
        else
            local items = {}
            for _, name in ipairs(uses) do
                items[#items + 1] = own.item(presses, presses[name], frameWidth(presses[name], 120))
            end
            used = own.flow(presses, items, width, press)
            if used > 0 and #actions > 0 then y = used + themeSpace("sm", 4) end
        end
        -- Right-aligned in reading order, Reset bought before Remove from list: side by
        -- side where they fit, else stacked with Reset bought first; the rows are decided
        -- before anything is placed.
        local rowTop = y
        local last = y
        if span(actions) <= width then
            local x = width
            for index = #actions, 1, -1 do
                local name = actions[index]
                x = x - frameWidth(presses[name], 120)
                pin(presses[name], "TOPLEFT", presses, "TOPLEFT", math.max(0, x), -rowTop)
                x = x - gap
            end
        else
            for index, name in ipairs(actions) do
                if index > 1 then rowTop = rowTop + press + themeSpace("sm", 4) end
                pin(presses[name], "TOPLEFT", presses, "TOPLEFT",
                    math.max(0, width - frameWidth(presses[name], 120)), -rowTop)
                last = rowTop
            end
        end
        presses._shopHeight = #actions > 0 and math.max(used, last + press) or used
    end
end

-- The rungs a local line's editor gives up on a pane too short for it, in order: the
-- prose; the two presses that save a market figure; the market ages' own lines (back
-- beside their figures, cut but whole on hover); then the market line itself. NEVER: the
-- quantity and the max price (what a purchase is bounded by) and Reset bought and Remove
-- from list, since at the auction house this pane is the only place a line can be reset
-- or removed. Answers false past the last rung.
function own.squeezeEditor(detail, rung, width)
    local presses, market = detail.pressRow, detail.marketRow
    if rung == 1 then
        call(detail.editRow and detail.editRow.capSource, "Hide")
        call(market and market.ratio, "Hide")
    elseif rung == 2 then
        call(presses and presses.useBuyout, "Hide")
    elseif rung == 3 then
        call(presses and presses.useMarket, "Hide")
    elseif rung == 4 then
        detail._agesBeside = true
    elseif rung == 5 then
        own.hideMarket(detail)
        setShown(detail.noMarket, false)
    else
        return false
    end
    own.layoutEditor(detail, width)
    return true
end
-- The header, laid top to bottom at `width`; answers its height. `toggle` is the run
-- press where the compact mount carries it, at the right end of the press row (a row of
-- its own while the header names a list or asks about a delete).
function own.layoutHeader(view, width, squeeze, toggle)
    local header = view.header
    if type(header) ~= "table" then return 0 end
    -- A pane too short for the whole header gives up the add box first (a drag onto
    -- the list still lands), then the list's own row; the picker always stays.
    squeeze = squeeze or 0
    -- Every layout starts from the painted header, so a rung given up on a short pane
    -- comes back when the pane grows.
    if squeeze == 0 then own.paintHeader(view) end
    if squeeze >= 1 then call(header.drop, "Hide") end
    if squeeze >= 2 then
        for _, name in ipairs({ "nameLabel", "nameBox", "save", "cancel", "rename", "delete",
            "deleteConfirm", "moveUp", "moveDown", "copy", "confirm", "message" }) do
            call(header[name], "Hide")
        end
    end
    local row = own.HEADER_ROW
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local y = 0
    -- The picker takes what the New list press leaves (all of the row while the empty
    -- list offers that press itself).
    local newWidth = shownFlag(header.newList) and (frameWidth(header.newList, 90) + gap) or 0
    pin(header.newList, "TOPRIGHT", header, "TOPRIGHT", 0, 0)
    pin(header.picker, "TOPLEFT", header, "TOPLEFT", 0, 0)
    call(header.picker, "SetWidth", math.max(80, width - newWidth))
    y = y + row + small
    if shownFlag(header.drop) then
        pin(header.drop, "TOPLEFT", header, "TOPLEFT", 0, -y)
        call(header.drop, "SetWidth", width)
        y = y + row + small
    end
    local toggleWidth = toggle ~= nil and (frameWidth(toggle, 100) + gap) or 0
    local toggleTop = nil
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
        -- Naming a list or asking about a delete: the run press keeps a row of its own.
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

-- The run strip's two shapes. Wide: two rows level with the action bar's (the press
-- and, once a run has started, its progress bar; then the run's sentence and the
-- pace beside it). Compact: the press is the header's, and the strip is the progress
-- bar and the sentence, as tall as what it holds — nothing at all while a run has
-- nothing to say. Answers the strip's height.
local function layoutRunStrip(view, width, compact)
    local strip = view.runStrip
    if type(strip) ~= "table" then return 0 end
    local toggle, bar, progress, pace = strip.toggle, strip.bar, strip.progress, strip.pace
    local gap = themeSpace("md", 8)
    local track = view.runTrack == true
    local said = textWidth(progress.text) > 0
    local paceShown = shownFlag(pace) and textWidth(pace) > 0
    local paceWidth = paceShown and (textWidth(pace) + gap) or 0
    local height
    if compact then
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
            pin(pace, "TOPRIGHT", strip, "TOPRIGHT", 0, -y)
            y = y + math.max(LAYOUT.STRIP_LINE_HEIGHT, progress:ContentHeight() or 0)
        else
            call(pace, "Hide")
        end
        height = y
    else
        pin(toggle, "TOPLEFT", strip, "TOPLEFT", 0, 0)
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
        -- The sentence on the second row, where the bar says its own.
        local second = LAYOUT.PRESS_HEIGHT + 6
        pin(pace, "TOPRIGHT", strip, "TOPRIGHT", 0, -second)
        pin(progress, "TOPLEFT", strip, "TOPLEFT", 0, -second)
        call(progress, "SetWidth", width - paceWidth)
        progress:SetTextWidth(width - paceWidth)
        height = LAYOUT.STRIP_WIDE_HEIGHT
    end
    strip._shopHeight = height
    return height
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
        row._shopHeight = LAYOUT.PRESS_HEIGHT
    elseif frameWidth(reduce, 0) + gap + frameWidth(stocked, 0) <= width then
        pin(stocked, "TOPLEFT", reduce, "TOPRIGHT", gap, 0)
        row._shopHeight = LAYOUT.PRESS_HEIGHT
    else
        pin(stocked, "TOPLEFT", reduce, "BOTTOMLEFT", 0, -themeSpace("sm", 4))
        row._shopHeight = 2 * LAYOUT.PRESS_HEIGHT + themeSpace("sm", 4)
    end
end

-- The chosen columns laid LEFT TO RIGHT in the player's own order, a column the
-- width cannot hold dropped by priority (spec 2026-09-22 section 6: no horizontal
-- scroll anywhere). Answers the fitted list, kept on the pane's own table.
local function fitColumns(detail, width)
    local fitted = detail._bandColumns or {}
    for index = #fitted, 1, -1 do fitted[index] = nil end
    for index, token in ipairs(BBB:ShoppingColumns()) do fitted[index] = token end
    local gap = themeSpace("sm", 4)
    local function total()
        local sum = 0
        for index, token in ipairs(fitted) do
            sum = sum + columnWidth(token) + (index > 1 and gap or 0)
        end
        return sum
    end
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
    return fitted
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

-- Every band region CLEARED and hidden (rule 2): the columns the player turned off,
-- the rows the pane has no room for, and the whole band outside state (c).
local function clearBand(detail)
    clearLabel(detail.bandTitle)
    call(detail.bandTitle, "Hide")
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
        end
    end
end

-- The band's heads and cells placed for the fitted columns and rows, then filled.
local function fillBand(detail)
    clearBand(detail)
    local rows = detail._bandRows or 0
    if not detail._bandLive or rows <= 0 then return false end
    local band = own.bandEntries()
    local frame = detail.bandFrame
    local capCopper = detail._capCopper
    local gap = themeSpace("sm", 4)
    local x = 0
    local top = detail._bandTitleHeight or 0
    if top > 0 and type(detail.bandTitle) == "table" then
        setResolver(detail.bandTitle, own.bandTitle)
        call(detail.bandTitle, "Show")
    end
    for _, token in ipairs(detail._bandColumns or {}) do
        local width = columnWidth(token)
        local head = detail.bandHead[token]
        if head ~= nil then
            setResolver(head, COLS.text[token])
            pin(head, "TOPLEFT", frame, "TOPLEFT", x, -(top + 2))
            call(head, "Show")
        end
        for index = 1, math.min(rows, #band) do
            local cell = detail.band[index] and detail.band[index][token] or nil
            if cell ~= nil then
                pin(cell, "TOPLEFT", frame, "TOPLEFT", x,
                    -(top + LAYOUT.BAND_HEAD_HEIGHT + (index - 1) * LAYOUT.BAND_ROW_HEIGHT + 3))
                paintCell(cell, token, band[index], capCopper)
                call(cell, "Show")
            end
        end
        x = x + width + gap
    end
    return true
end

-- The gap the detail stack keeps before the bar: its own (nil), or the room the compact
-- pane leaves under the item's rows, which holds the bar at the pane's foot.
function own.barGap(detail, gap)
    local spec = detail._barSpec
    if type(spec) == "table" then spec.gap = gap end
end

-- The detail pane's content height with its fill and the bar's room stood down: what
-- it SHOWS.
local function measureDetail(detail)
    setShown(detail.spacer, false)
    own.barGap(detail, nil)
    return detail:Reflow() or 0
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
    spec.height = height or LAYOUT.STATE_HEIGHT
    local placement = height ~= nil and "center" or "top"
    if call(detail.state, "Placement") ~= placement then
        call(detail.state, "SetPlacement", placement)
    end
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
    local width = tonumber(UI.DOCK_COMPANION_WIDTH) or 380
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

-- What the compact mount declares: the tallest measured this visit, never under the
-- seeded budget, held under own.dockRoom. The slack goes to the list (layoutView), so a
-- selection moves neither the tabs nor the list's top; a taller state takes the squeeze
-- ladder (the band's rows, the add box and press row, the list's lines, the editor's
-- extras).
function own.noteCompactNeed(view, need, chrome)
    -- Seeded once, at the visit's first measurement: a header that later grows a line
    -- (a message, a question) is room the list gives up, not a reason to move the dock.
    local latched = view.compactLatch
    if latched == nil then
        latched = math.ceil(chrome + listHeightFor(UI.SHOPPING_COMPACT_LIST_ROWS)
            + UI.SHOPPING_COMPACT_DETAIL_BUDGET)
    end
    latched = math.max(latched, need)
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
    if dock ~= nil and type(dock.Selected) == "function"
        and dock:Selected() == SECTION_ID and type(dock.Refit) == "function" then
        pcall(dock.Refit, dock)
    end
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

layoutView = function(view)
    local root = view.root
    local width, height = sizeOf(view)
    if width == nil or height == nil or width <= 0 or height <= 0 then return false end
    local mode = view.forcedMode
        or ((width < UI.SHOPPING_WIDE_MIN_WIDTH) and "compact" or "wide")
    view.mode = mode
    local compact = mode == "compact"
    local gap = themeSpace("md", 8)
    local small = themeSpace("sm", 4)
    local top = 0
    if view.titleRow ~= nil then
        -- The band's own title row, or the title's line where a large text scale makes
        -- that taller (UI.SectionHeader's rule): a 24-unit row hung the title over the
        -- header under it.
        local titleHeight = LAYOUT.TITLE_HEIGHT
        local line = math.ceil(UI.TextHeight(view.titleRow.title, 0))
        if line > titleHeight then titleHeight = line end
        place(view.titleRow, root, 0, 0, width, titleHeight)
        top = titleHeight + small
    end
    local detail = view.detail
    local listWidth = width
    -- Nothing to show beside an empty list: the list and its empty view take the whole
    -- width.
    local empty = #provider.rows == 0 and not BBB:ShoppingRunState().running
    local detailShown = not (empty and not compact)
    if detailShown and view._detailDown then
        -- The bar heard no size while its pane was down: it is told its width again
        -- below, now that it can lay its rows out.
        if type(detail.bar) == "table" then detail.bar._shopWidth = nil end
    end
    view._detailDown = not detailShown
    setShown(detail, detailShown)
    if not compact then
        -- The player's own width, less whatever would leave the detail narrower than
        -- the compact pane: the list gives way before the pane the action lives in.
        listWidth = math.max(UI.SHOPPING_LIST_MIN_WIDTH, math.min(BBB:ShoppingListWidth(),
            width - gap - UI.SHOPPING_COMPACT_WIDTH))
    end
    local detailWidth = compact and width or (width - listWidth - gap)
    -- The header keeps the list's own width; an empty list spans the section while
    -- the pane beside it, down, keeps its own place and width.
    local headerWidth = listWidth
    local detailLeft = listWidth + gap
    if empty and not compact then listWidth = width end
    -- What the next paint fits the band against before this layout runs again.
    view.detailWidth = detailWidth

    -- The widths every measured line folds against, before anything is measured.
    local strip = view.runStrip
    -- The compact mount carries the run press in the header's press row (the header's
    -- own twin of the strip's press); the wide one at the strip's head.
    local toggle = nil
    if strip ~= nil then
        local offered = view.runOffered == true
        setShown(strip.toggle, offered and not compact)
        setShown(view.header and view.header.run, offered and compact)
        if offered and compact then toggle = view.header.run end
    end
    local stripHeight = layoutRunStrip(view, listWidth, compact)
    detail.listName:SetTextWidth(detailWidth)
    own.layoutAlsoOn(detail, detailWidth)
    detail.outcome:SetTextWidth(detailWidth)
    detail.quoteLine:SetTextWidth(detailWidth)
    layoutIdentity(detail, detailWidth)
    own.layoutEditor(detail, detailWidth)
    layoutCap(detail, detailWidth)
    layoutStockPresses(detail, detailWidth)
    fitColumns(detail, detailWidth)
    -- The list header, above the list at the list's own width.
    local headerHeight = own.layoutHeader(view, headerWidth, 0, toggle)
    local headerSpace = headerHeight > 0 and (headerHeight + small) or 0
    place(view.header, root, 0, -top, headerWidth, math.max(1, headerHeight))
    setShown(detail.listName, detail._listNameLive == true)
    setShown(detail.alsoOn, detail._alsoLive == true)
    -- The bar fits its row to the width it last heard, so it is told here, LATCHED,
    -- before the pane is measured; its anchors still decide its rectangle.
    local bar = detail.bar
    if detailShown and type(bar) == "table" and bar._shopWidth ~= detailWidth then
        bar._shopWidth = detailWidth
        call(bar, "SetWidth", detailWidth)
    end

    local wanted = 0
    if detail._bandLive then
        wanted = math.min(#own.bandEntries(),
            compact and LAYOUT.COMPACT_BAND_ROWS or UI.SHOPPING_LISTING_ROWS)
    end
    local rows = wanted
    setBandRows(detail, rows)

    if compact then
        -- The list takes what the detail leaves of the height the dock holds for the
        -- visit. Where the list would fall under its floor (every row of a list of three
        -- or fewer, three of a longer one) the band gives up rows first, then the add
        -- box, the list name, the editor's prose and Use presses, and only then the
        -- list's own press row; the list never falls under one row, nor shows part of one.
        own.fitIdle(detail, nil)
        local stripSpace = stripHeight > 0 and (stripHeight + small) or 0
        local pitch = listPitch(view)
        local listMin = listHeightFor(math.max(1, math.min(3, #provider.rows)), pitch)
        local function listRoom(need)
            return height - top - headerSpace - need - stripSpace - small
        end
        local need = measureDetail(detail)
        local chrome = top + headerSpace + stripSpace + small
        view.compactNeed = math.max(UI.SHOPPING_COMPACT_MIN_HEIGHT,
            math.ceil(chrome + listHeightFor(UI.SHOPPING_COMPACT_LIST_ROWS) + need))
        if view.dock then
            own.measureChrome(view, height)
            own.noteCompactNeed(view, view.compactNeed, chrome)
        end
        while rows > 1 and listRoom(need) < listMin do
            rows = rows - 1
            setBandRows(detail, rows)
            need = measureDetail(detail)
        end
        local squeeze = 0
        local function squeezeHeader(rung)
            if squeeze >= rung or listRoom(need) >= listMin then return end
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
        end
        squeezeHeader(1)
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
                and own.squeezeEditor(detail, rung + 1, detailWidth) do
                rung = rung + 1
                need = measureDetail(detail)
            end
        end
        squeezeEditor(3, listMin)
        squeezeHeader(2)
        squeezeEditor(5, listHeightFor(1, pitch))
        local listHeight = math.max(listRoom(need), listHeightFor(1, pitch))
        -- Whole rows only where the list holds more than it has room for.
        local fits = math.floor((listHeight - listHeightFor(0)) / pitch)
        if fits < #provider.rows then
            listHeight = listHeightFor(math.max(1, fits), pitch)
        end
        -- A short list's card ends at its rows. Not while the picker takes the list's
        -- room (header._pickRoom).
        local cardNeed = #provider.rows > 0 and not own.pickerOpen
            and tonumber(call(view.list, "NeedHeight")) or nil
        local fitted = false
        if cardNeed ~= nil and cardNeed > 0
            and math.ceil(cardNeed) < listHeight then
            if view.header ~= nil then view.header._pickRoom = listHeight end
            listHeight = math.max(listHeightFor(1, pitch), math.ceil(cardNeed))
            fitted = true
        end
        local listTop = top + headerSpace
        -- A list that shrank under the selection scrolls it back into view on this
        -- repaint (mirrorSelection), however the selection was made.
        if view._listHeight ~= nil and listHeight < view._listHeight then
            view.scrolledTo = nil
        end
        view._listHeight = listHeight
        if not fitted and view.header ~= nil then view.header._pickRoom = listHeight end
        placeList(view.list, root, 0, -listTop, width, listHeight)
        setShown(strip, stripHeight > 0)
        if stripHeight > 0 then
            place(strip, root, 0, -(listTop + listHeight + small), width, stripHeight)
        end
        -- THE SELECTED ITEM'S ROWS FOLLOW THE CARD as one block, and a bar holding a
        -- press keeps the pane's foot, where its presses stay put as the list grows and
        -- shrinks: the room a short list leaves stands between the block and the bar.
        -- That room is the gap before the bar, not the spacer's fill: the block's top
        -- moves with the list, and the stack hears its new height only on the client's
        -- next layout, so a fill would be measured against the old one.
        local detailTop = listTop + listHeight + small + stripSpace
        pinBox(detail, root, 0, detailTop, 0, 0)
        setShown(detail.spacer, false)
        local room = height - detailTop - need
        if room > 0 and not shownFlag(detail.state) and own.barHoldsPress(detail.bar) then
            own.barGap(detail, small + room)
        end
        detail:Reflow()
    else
        pinBox(detail, root, detailLeft, top, 0, 0)
        if shownFlag(detail.state) then
            -- An idle pane is its state view alone: nothing beside it to measure or
            -- squeeze, and no bar under it for the spacer to push to the foot. It stands
            -- at the pane's top, level with the list's header, not adrift in the
            -- middle of the column.
            own.fitIdle(detail, nil)
            setShown(detail.spacer, false)
            own.barGap(detail, nil)
        else
            -- Less the gap the stack keeps before the spacer that pushes the bar to the
            -- foot: a pane that measured exactly full ran the bar that gap past its foot.
            local detailHeight = height - top - small
            local need = measureDetail(detail)
            while rows > 1 and need > detailHeight do
                rows = rows - 1
                setBandRows(detail, rows)
                need = measureDetail(detail)
            end
            -- A pane of fixed height (the legacy house's tab) too short for a local
            -- line's whole editor: the list name goes first, then the editor's extras.
            if need > detailHeight and own.hideListLines(detail) then
                need = measureDetail(detail)
            end
            local rung = 0
            while need > detailHeight
                and own.squeezeEditor(detail, rung + 1, detailWidth) do
                rung = rung + 1
                need = measureDetail(detail)
            end
            setShown(detail.spacer, own.barHoldsPress(detail.bar))
        end
        detail:Reflow()
        -- THE RUN STRIP FOLLOWS THE CARD: a list card ends at its rows, and the
        -- strip under it starts a gap below them rather than at the section's foot,
        -- hundreds of units under a short list. A list taller than the room keeps the
        -- strip at the foot and scrolls. The action bar beside it holds the pane's foot:
        -- its presses move money and never hop under the pointer. An empty list's view
        -- keeps the whole column; so does the list picker while it is open, which takes
        -- the list's room (`header._pickRoom`) and must not cover the strip's press.
        local stripShown = strip ~= nil and shownFlag(strip)
        local listBottom = height
        local listTop = top + headerSpace
        if stripShown then
            local stripTop = math.max(listTop + listHeightFor(1) + small,
                height - stripHeight)
            if view.header ~= nil then view.header._pickRoom = stripTop - small - listTop end
            local need = #provider.rows > 0 and not own.pickerOpen
                and tonumber(call(view.list, "NeedHeight")) or nil
            if need ~= nil and need > 0 then
                local fitted = listTop + math.max(listHeightFor(1), math.ceil(need)) + small
                if fitted < stripTop then stripTop = fitted end
            end
            place(strip, root, 0, -stripTop, listWidth, stripHeight)
            listBottom = stripTop - small
        else
            if view.header ~= nil then view.header._pickRoom = height - listTop end
        end
        placeList(view.list, root, 0, -(top + headerSpace), listWidth,
            math.max(listHeightFor(1), listBottom - top - headerSpace))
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
function own.clearEditor(detail)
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
        if editRow.qty ~= nil and editRow.qty.box ~= nil and own.qtyDraftBox ~= editRow.qty then
            editRow.qty.box:SetContents("")
        end
        if editRow.cap ~= nil and type(editRow.cap.SetCopper) == "function" then
            if own.capDraftBox ~= editRow.cap then editRow.cap:SetCopper(nil) end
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
        detail._agesBeside = nil
    end
    clearBlock(detail.capHint)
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
    pcall(BBB.ShoppingRefresh, BBB)
end

-- The picker's popup: as many entries as the room the list gives up holds, from the
-- offset the wheel or the scroll bar set, the list showing marked.
-- A picker row's list name and count; a name too long for `room` gives up its middle
-- ("Raid consumables…guild 3 (1 item)"): the count is never the part cut, and the end
-- that tells two similar lists apart stays.
function own.fitPickEntry(word, name, count, room)
    word:SetUntrusted(TEXT.pickEntry(name, count))
    if type(name) ~= "string" or room <= 0 or textWidth(word) <= room then return end
    -- Whole characters, never half of a multi-byte one.
    local chars = {}
    for char in name:gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = char end
    local tail = math.min(8, math.floor(#chars / 3))
    local head = #chars - tail
    while head > 1 and textWidth(word) > room do
        head = head - 1
        local first = table.concat(chars, "", 1, head):gsub("%s+$", "")
        local last = table.concat(chars, "", #chars - tail + 1, #chars):gsub("^%s+", "")
        word:SetUntrusted(TEXT.pickEntry(first .. "…" .. last, count))
    end
end

function own.paintPicker(view)
    local header = view.header
    local popup = header and header.popup
    if popup == nil then return end
    if not own.pickerOpen or not viewIsVisible(view) then
        -- Closed, its rows keep no word: a hidden row is still on the tree (rule 2).
        for _, row in ipairs(popup.rows) do
            row._choice = nil
            clearLabel(row.word)
            call(row, "Hide")
        end
        call(popup, "Hide")
        call(view.list, "Show")
        return
    end
    local choices = BBB:ShoppingListChoices()
    -- THE PICKER TAKES THE LIST'S PLACE while it is open: the list stands down under
    -- it rather than a menu drawn over rows and presses the player can still reach.
    local list = view.list
    local height = own.PICKER_ROW_HEIGHT
    -- The room the list's column holds (layoutView's `header._pickRoom`), not the card the
    -- list has fitted to its rows.
    local listHeight = tonumber(header._pickRoom) or 0
    if listHeight <= 0 and type(list) == "table" and type(list.GetHeight) == "function" then
        local ok, value = pcall(list.GetHeight, list)
        if ok and type(value) == "number" then listHeight = value end
    end
    local room = math.floor(listHeight / height)
    local visible = math.min(#choices, math.max(3, room))
    local offset = math.max(0, math.min(own.pickerOffset or 0, #choices - visible))
    own.pickerOffset = offset
    local width = frameWidth(list, frameWidth(header, 160))
    local bar = popup.scrollBar
    local scrolls = false
    if bar ~= nil then
        scrolls = bar:SetRange(#choices, visible) == true
        bar:SetTrackHeight(math.max(1, visible) * height)
        bar:SetOffset(offset)
    end
    local rowWidth = scrolls and (width - (UI.SCROLLBAR_WIDTH or 12)) or width
    for index = 1, visible do
        local row = own.pickerRow(view, index)
        local choice = choices[offset + index]
        if row ~= nil and choice ~= nil then
            row._choice = choice.id
            row.word:SetResolver(nil)
            own.fitPickEntry(row.word, choice.label, choice.count,
                rowWidth - 2 * LAYOUT.PRESS_PADDING)
            local current = choice.id == own.filter
            setShown(row.accent, current)
            setShown(row.fill, current)
            call(row, "ClearAllPoints")
            call(row, "SetPoint", "TOPLEFT", popup, "TOPLEFT", 0, -(index - 1) * height)
            call(row, "SetWidth", rowWidth)
            call(row, "Show")
        end
    end
    for index = visible + 1, #popup.rows do
        local row = popup.rows[index]
        row._choice = nil
        clearLabel(row.word)
        call(row, "Hide")
    end
    call(popup, "ClearAllPoints")
    call(popup, "SetPoint", "TOPLEFT", list or header, list and "TOPLEFT" or "BOTTOMLEFT", 0, 0)
    call(popup, "SetWidth", width)
    call(popup, "SetHeight", math.max(1, visible) * height)
    call(list, "Hide")
    call(popup, "Show")
    call(popup, "Raise")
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
                drop:TakeCursorItem()
            end)
        end
    end
end

local function clearDetail(detail)
    own.clearEditor(detail)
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
local function stopSentence(current)
    local reason, detail = current.reason, current.detail
    local ceilingStop = reason == "cap_exceeded" and type(detail) == "table"
        and detail.field == "maxTotal"
    if UI.ShoppingDiffReason(reason, detail) ~= nil and reason ~= "quote_changed"
        and reason ~= "listing_moved" and not current.fundsNeverCovered
        and not ceilingStop then
        return nil
    end
    -- A quote that moved under the held purchase: the difference row beside the bar
    -- carries both figures, so the sentence says what the press does with it.
    if reason == "quote_changed" then return TEXT.quoteMoved end
    local text = ask("AHBuyRefusalText", reason, detail)
    if type(text) ~= "string" or text == "" then return nil end
    return function() return text end
end

-- Paint the standing stop onto the bar: its sentence, and the press that clears it.
local function paintStopOn(view, task)
    local detail = view.detail
    local bar = detail.bar
    local current = stopFor(task)
    if current == nil or type(bar) ~= "table" then return false end
    if call(bar:Primary(), "Phase") ~= "review" then return false end
    if current.ack ~= nil then
        local question = ackQuestion(ackPromptLive())
        if question == nil then return false end
        -- A question is not a difference: the panel comes down and the question takes
        -- the state line, with its answer as the secondary press.
        call(bar, "ClearDiff")
        bar:SetState("guided", { becauseResolver = question })
        if current.ack == ACK.overDelivery then
            call(detail.ack, "SetKey", "SHOP_ACK_OVER_DELIVERY", "Buy the whole stack anyway")
        else
            call(detail.ack, "SetKey", "SHOP_ACK_CAP_STALE", "Use this older max price anyway")
        end
        setSecondary(bar, detail.ack)
        return true
    end
    local sentence = stopSentence(current)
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
        call(bar:Primary(), "SetReason", "AH_BUY_LISTING_MOVED",
            "that listing changed while you were reading it; search again")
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
    bar:SetState("review", { becauseResolver = stopSentence(current) })
    return true
end

-- The run strip, repainted with everything else. Every figure on it comes off
-- `BBB:ShoppingRunState()`, so the numbers a test derives and the numbers a player
-- reads are the same two.
local function paintRunStrip(view)
    local strip = view.runStrip
    if type(strip) ~= "table" then return false end
    local state = BBB:ShoppingRunState()
    -- Nothing to run: no press that could only do nothing, and no empty track under
    -- it. A run in flight keeps its Stop whatever the list holds. The track shows once
    -- a run has counted something; the compact strip itself shows only while it has
    -- a track or a sentence (layoutView decides, from what this paint wrote).
    local offered = state.running or #provider.rows > 0
    view.runOffered = offered and true or false
    local compact = view.mode == "compact"
    setShown(strip.toggle, offered and not compact)
    setShown(view.header and view.header.run, offered and compact)
    setShown(strip, offered)
    view.runTrack = state.running or (tonumber(state.total) or 0) > 0
    -- A run started while buy is switched off for this addon release, or away from the
    -- auction house, could only refuse, so the press greys with the reason; a running
    -- list keeps its Stop.
    local releaseOff = not state.running and ask("ActionFamilyReleaseOff", "buy") == true
    local away = false
    if not state.running and not releaseOff then
        -- Unpaced: a paint searches nothing, so it must not arm a wait on the client's gate.
        local _, why = ask("AHReady", "buy", true)
        away = why == "ah_closed"
    end
    for _, toggle in ipairs({ strip.toggle, view.header and view.header.run or false }) do
        if toggle and type(toggle.SetKey) == "function" then
            if state.running then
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
    if refused ~= nil then
        strip.progress:SetResolver(function() return own.runRefusalText(refused) end)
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
    elseif state.stopped == "done" then
        strip.progress:SetResolver(TEXT.runDone)
        sentenceOnly = true
    else
        local searchedCount, total = state.searched, state.total
        strip.progress:SetResolver(function()
            return TEXT.runProgress(searchedCount, total)
        end)
    end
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

-- A mount off screen lets go of the task its press held (so the visible mount can arm
-- it), takes its values off the tree, drops any stop it showed, and waits for its OnShow.
-- A stop past stage one hands the client its purchase back first, as a reselect does
-- (abandonReviews): disarmed, no press could finish or decline it.
local function releaseHidden(view)
    view.dirty = true
    local detail = view.detail
    if type(detail) ~= "table" then return end
    for _, button in ipairs({ detail.buy, detail.buyCommodity }) do
        if call(button, "Phase") == "review" then
            local stage = call(button, "Stage")
            if type(stage) == "number" and stage > 1 then ask("AHBuyCancelPurchase") end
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

local function repaint(view)
    if not viewIsVisible(view) then
        releaseHidden(view)
        return false
    end
    view.dirty = false
    if view.list ~= nil then
        pcall(own.prepareEmpty, view)
        -- The SAME provider every time: the list keeps its scroll, filter, sort and
        -- selection.
        pcall(view.list.SetProvider, view.list, provider)
        -- An empty list's view stands in the middle of the room the list has, which
        -- is the whole section while there is nothing to show beside it.
        call(view.list.stateView, "SetPlacement", "center")
    end
    pcall(paintRunStrip, view)
    pcall(paintView, view)
    pcall(own.paintHeader, view)
    pcall(own.paintPicker, view)
    pcall(paintTitle, view)
    pcall(layoutView, view)
    pcall(mirrorSelection, view)
    pcall(own.hookDrops, view)
    -- A market figure on the pane is retracted the moment the window that licensed
    -- it closes: one callback while shown, stood down when no figure is drawn. Each
    -- figure's age is its own UI.SourceAgeChip's to move (`ownAges`), so a source with
    -- no window to close (WoW Forever's) arms no whole-pane repaint to move them.
    if view.marketShown and type(UI.ArmPriceRetraction) == "function" then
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
    refillProvider()
    -- A write reached from inside these paints (a box losing the keyboard as its row
    -- hides) repaints on the next frame rather than re-entering this loop.
    local outer = own.inPaint
    own.inPaint = true
    local ok, err = pcall(function()
        for _, view in ipairs(views) do repaint(view) end
    end)
    own.inPaint = outer
    if not ok then error(err, 0) end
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
