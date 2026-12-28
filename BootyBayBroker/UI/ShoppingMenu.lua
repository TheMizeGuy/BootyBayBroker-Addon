-- UI/ShoppingMenu.lua — Retail and WoW Forever: what the player does with a whole shopping list.
-- The menu beside New list (rename, copy as text, set the max prices, take off what is held, move,
-- delete), a list pasted into the finder, a list as the text to copy, Start over on a list bought in
-- full, and the entry in the game's own menu on an auction row. It takes the names UI/Shopping.lua
-- shares and hands its own to UI/ShoppingFrames.lua on `own`; the Classic manifests load no such file,
-- and their header keeps its presses.

local _, BBB = ...

local UI = BBB.UI
local label = BBB.LocaleLabel

local shopping = BBB._shoppingShared
local TEXT, own = shopping.TEXT, shopping.own
local call = shopping.call

-- ── The words ───────────────────────────────────────────────────────────────

function TEXT.menuHint()
    return label("SHOP_LIST_MENU", "Rename, copy, move or delete this list, and more")
end
function TEXT.copyText() return label("SHOP_LIST_COPY_TEXT", "Copy as text") end
function TEXT.takeHeld() return label("SHOP_LIST_TAKE_HELD", "Take off what I have") end
function TEXT.takeHeldHint()
    return label("SHOP_LIST_TAKE_HELD_HINT", "What is in your bags, bank and mail, off every line.")
end
function TEXT.takeHeldNone() return label("SHOP_LIST_TAKE_HELD_NONE", "There is nothing to take off.") end
function TEXT.listEmpty() return label("SHOP_LIST_EMPTY", "This list is empty.") end
function TEXT.pickListFirst() return label("SHOP_LIST_PICK_FIRST", "Pick a list or a line first.") end
function TEXT.copyHint()
    return label("SHOP_LIST_COPY_TEXT_HINT",
        "Press Ctrl+C (Cmd+C on a Mac) to copy it. Pasted into the box above a list, it is a list again.")
end
function TEXT.pastedName() return label("SHOP_LIST_PASTED_NAME", "Pasted list") end
function TEXT.pasted(count, listName)
    if count == 1 then
        return BBB.FormatLabel("SHOP_LIST_PASTED_ONE", "Added %d item to %s.", count, listName)
    end
    return BBB.FormatLabel("SHOP_LIST_PASTED", "Added %d items to %s.", count, listName)
end
function TEXT.pastedShort(count)
    if count == 1 then return BBB.FormatLabel("SHOP_LIST_PASTED_SHORT_ONE", "Added %d item.", count) end
    return BBB.FormatLabel("SHOP_LIST_PASTED_SHORT", "Added %d items.", count)
end
function TEXT.notFound(count) return BBB.FormatLabel("SHOP_LIST_NOT_FOUND", "Not found: %d.", count) end
function TEXT.took(count)
    if count == 1 then
        return BBB.FormatLabel("SHOP_LIST_TOOK_ONE", "Took what you have off %d item.", count)
    end
    return BBB.FormatLabel("SHOP_LIST_TOOK", "Took what you have off %d items.", count)
end
function TEXT.addToList() return label("SHOP_HOUSE_MENU_ADD", "Add to shopping list") end
function TEXT.houseAdded(itemName)
    return BBB.FormatLabel("SHOP_HOUSE_MENU_ADDED", "Added to your shopping list: %s.", itemName)
end
function TEXT.houseHeld(itemName)
    return BBB.FormatLabel("SHOP_HOUSE_MENU_HELD", "Already on your shopping list: %s.", itemName)
end
function TEXT.houseRefused(itemName)
    return BBB.FormatLabel("SHOP_HOUSE_MENU_REFUSED", "Not added to your shopping list: %s.", itemName)
end

-- ── The menu ────────────────────────────────────────────────────────────────

function own.buildMenuPress(view, header)
    header.menu = UI.IconButton(header, { glyph = "menu", size = view.press, glyphSize = 14,
        tooltipFn = TEXT.menuHint, onClick = function() own.openListMenu(view) end })
end

-- What the menu offers, for the list the header acts on (own.contextListId). An entry with nothing to
-- act on stays, greyed, and says why under the pointer.
function own.listMenu(view)
    local listId = own.contextListId()
    local list, index = own.listById(listId)
    local none = list == nil and TEXT.pickListFirst or nil
    local out = {}
    local function entry(text, onPress, why, hint)
        why = none or why
        out[#out + 1] = { text = text, onPress = onPress, disabled = why ~= nil, hint = why or hint }
    end
    entry(label("SHOP_LIST_RENAME", "Rename"), function() own.renamePress(view) end)
    entry(TEXT.copyText(), function() own.showListText(listId) end,
        own.listTasks(listId)[1] == nil and TEXT.listEmpty or nil)
    entry(label("SHOP_SET_CAPS", "Set max prices"), function() BBB:ShoppingFillListCaps(listId, true) end,
        own.caplessLines(listId, true)[1] == nil and function()
            return label("SHOP_FILL_NONE", "Every line has a max price.")
        end or nil,
        function() return own.fillHint() or own.setCapsText() end)
    entry(TEXT.takeHeld(), function() own.takeAllPress(listId) end,
        list ~= nil and not own.listHeld(listId) and TEXT.takeHeldNone or nil, TEXT.takeHeldHint)
    out[#out + 1] = { kind = "gap" }
    entry(label("SHOP_LIST_MOVE_UP", "Move list up"), function() BBB:ShoppingMoveList(listId, -1) end,
        (index or 1) <= 1 and function() return label("SHOP_LIST_AT_TOP", "Already the first list.") end
        or nil)
    entry(label("SHOP_LIST_MOVE_DOWN", "Move list down"), function() BBB:ShoppingMoveList(listId, 1) end,
        (index or 0) >= #own.lists() and function()
            return label("SHOP_LIST_AT_BOTTOM", "Already the last list.")
        end or nil)
    out[#out + 1] = { kind = "gap" }
    entry(label("SHOP_LIST_DELETE", "Delete"), function() own.deletePress(view, false) end)
    return out
end

function own.openListMenu(view)
    local press = view.header and view.header.menu
    if press == nil then return false end
    view.listMenu = view.listMenu or UI.Menu(press, {})
    if view.listMenu:IsOpen() then return view.listMenu:Close() end
    -- What stands typed in the editor is the line's before the menu reads the list.
    own.settleDrafts()
    return view.listMenu:Open(own.listMenu(view), { below = press })
end

-- What taking off did, on the header's line.
function own.takeAllPress(listId)
    BBB:ShoppingTakeAllHeld(listId, function(count)
        own.say(count > 0 and TEXT.took(count) or TEXT.takeHeldNone(), count > 0 and "ok" or "error")
    end)
end

-- ── A list as text ──────────────────────────────────────────────────────────

-- A row for each line of list `listId` with something left to buy and how much, or for every line and
-- its whole amount where nothing is; items and amounts alone, never a price.
function own.textRows(listId)
    local rows, tasks, open = {}, own.listTasks(listId), false
    for _, task in ipairs(tasks) do open = open or own.wants(task) end
    for _, task in ipairs(tasks) do
        if not open or own.wants(task) then
            rows[#rows + 1] = { itemId = task.itemId, suffix = task.suffix, retailKey = task.retailKey,
                qty = open and own.leftOf(task) or task.requestedQty,
                name = (own.versionName(task.itemId, task.suffix, task.retailKey)) }
        end
    end
    return rows
end

function own.showListText(listId)
    local rows, list = own.textRows(listId), own.listById(listId)
    if list == nil or #rows == 0 then return false end
    return UI.ShowCopyText({ title = list.name, text = BBB.ListText.write(list.name, rows),
        hint = TEXT.copyHint })
end

-- ── A list pasted, or typed and entered, into the finder ────────────────────

-- The finder's `onList`: the empty list of the player's own on show takes it, else a new list of the
-- text's own name, a number after it where one has that name, so no list they have is changed and a
-- list pasted twice is two. A green that comes in versions is an item only by its version, an amount of 0
-- asks for nothing, and one no line can hold is not taken. Its first line comes up, and the header says
-- how many went on, with every other on the line's hover. Answers false where the store takes none of it,
-- whose sentence the header says.
function own.takeList(list)
    local rows, missing = {}, {}
    for _, text in ipairs(list.missing) do missing[#missing + 1] = text end
    local most = tonumber(BBB.SHOPPING_LOCAL_MAX_QTY) or 99999
    for _, row in ipairs(list.rows) do
        local suffix, word = nil, nil
        local retailKey = row.retailKey or own.retailPick(row.itemId, row.link)
        if row.qty > most then
            word = "qty_invalid"
        elseif own.versionLines() then
            suffix, word = own.versionOfPick(row.itemId, row.link, row.suffix)
        elseif (row.link ~= nil and own.linkNamesSuffix(row.link))
            or (BBB.RetailShopping and row.itemId == 82800 and not retailKey) then
            word = "ambiguous"
        end
        if word ~= nil then
            missing[#missing + 1] = row.text
        elseif row.qty > 0 then
            rows[#rows + 1] = { itemId = row.itemId, qty = row.qty, suffix = suffix, retailKey = retailKey }
        end
    end
    local shown = own.listById(own.filterListId(own.filter))
    local fills = shown ~= nil and #shown.lines == 0 and shown.origin ~= "deals"
    local name = fills and shown.name or own.freeName(list.title or TEXT.pastedName())
    -- Words that would have named a new list name nothing on one that has its name.
    if fills and list.guessed ~= nil then table.insert(missing, 1, list.guessed) end
    local listId, count, sentence = nil, "item_invalid", nil
    if #rows > 0 and name ~= nil then
        own.settleDrafts()
        listId, count, sentence = BBB:ShoppingLocalAddItems(name, rows)
    end
    if listId == nil then
        own.say(sentence or (#missing > 0 and TEXT.notFound(#missing)) or (#rows == 0 and TEXT.listEmpty())
            or count, "error")
        BBB:ShoppingRefresh()
        return false
    end
    own.viewCache = nil
    BBB:ShoppingShowList(listId, rows)
    own.say(TEXT.pasted(count, name))
    own.message.short = TEXT.pastedShort(count)
    if #missing > 0 then
        local rest = " " .. TEXT.notFound(#missing)
        own.message.text, own.message.short = own.message.text .. rest, own.message.short .. rest
        own.message.names = missing
    end
    BBB:ShoppingRefresh()
    return true
end

-- The names a tooltip holds before it runs down the screen.
local NAMES_SHOWN = 20

-- The header's line takes the pointer while what it says left names out, and lists them, one a line.
function own.messageHover(line)
    local names = own.message ~= nil and own.message.names or nil
    if not line._namesHooked then
        line._namesHooked = true
        call(line, "HookScript", "OnEnter", function(self)
            local tip, held = _G.GameTooltip, own.message
            if held == nil or held.names == nil or type(tip) ~= "table" then return end
            call(tip, "SetOwner", self, "ANCHOR_TOP")
            own.tipLine(tip, "title", TEXT.notFound(#held.names))
            for index = 1, math.min(#held.names, NAMES_SHOWN) do
                own.tipLine(tip, "line", own.safeText(held.names[index]) or "")
            end
            if #held.names > NAMES_SHOWN then own.tipLine(tip, "line", "…") end
            call(tip, "Show")
        end)
    end
    -- The kit's own hover, for a sentence cut short, is told again once the names are gone.
    if names ~= nil then
        line._shopHover = nil
        own.setHover(line, true)
    elseif line._shopHover then
        own.setHover(line, false)
        line._hover = nil
        line:Fit()
    end
end

-- ── Start over ──────────────────────────────────────────────────────────────

-- The run press reads Start over while the one list of the player's own on show has nothing left to
-- buy (own.finishedList), at the auction house or away from it. It takes no click in the first moment
-- after its word changed either way over the same list on show: that click was meant for the word it had.
function own.noteOver(over)
    if own.overWas ~= over and own.overFor == own.filter then own.overMovedAt = own.watchNow() end
    own.overWas, own.overFor = over, own.filter
end

-- Answers whether the press was Start over's to take.
function own.overPress()
    local listId = own.finishedList()
    local moved = own.overMovedAt
    if moved ~= nil and own.watchNow() - moved < (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4) then
        return true
    end
    if listId == nil then return false end
    if BBB:ShoppingStartOver(listId) == 0 then
        own.say(TEXT.listHeld(), "error")
        BBB:ShoppingRefresh()
    end
    return true
end

-- ── The game's own menu on an auction row ───────────────────────────────────

-- A cage or piece of Retail gear needs the listing link as well as the house key.
function own.houseItem(owner)
    local key, link
    if type(owner) == "table" then
        if type(owner.GetItemKey) == "function" then
            key = BBB.PlainValue(call(owner, "GetItemKey"))
        end
        if (key == nil or BBB.RetailShopping) and type(owner.GetRowData) == "function" then
            local row = BBB.PlainValue(call(owner, "GetRowData"))
            if type(row) == "table" then
                key, link = key or BBB.PlainValue(row.itemKey), BBB.PlainValue(row.itemLink)
            end
        end
    end
    if type(key) ~= "table" then return nil end
    local function number(value) return tonumber((BBB.PlainValue(value))) or 0 end
    local itemId, suffix = number(key.itemID), number(key.itemSuffix)
    if itemId <= 0 then return nil end
    if BBB.RetailShopping and type(BBB.RetailVariantKey) == "function" and link then
        local retailKey = BBB.RetailVariantKey(link, key)
        if retailKey then return itemId, nil, retailKey end
    end
    if number(key.battlePetSpeciesID) > 0 then return nil end
    return itemId, own.versionLines() and suffix > 0 and suffix or nil
end

-- One of the item goes on the list an add fills, a line that still wants some of it left as it is; the player
-- stays on the game's page, so the answer is one short chat line: why, where the list took none of it.
function own.addFromHouse(itemId, suffix, retailKey)
    local key, held, why = BBB:ShoppingAddItem(itemId, 1, nil, nil, suffix,
        { keep = true, notDeals = true, retailKey = retailKey })
    local said = key == nil and TEXT.houseRefused or held == "held" and TEXT.houseHeld or TEXT.houseAdded
    call(BBB, "Print", key == nil and why or said(own.versionName(itemId, suffix, retailKey)))
    return key
end

do
    local menu = rawget(_G, "Menu")
    if type(menu) == "table" and type(menu.ModifyMenu) == "function" then
        pcall(menu.ModifyMenu, "MENU_AUCTION_HOUSE_FAVORITE", function(owner, root)
            local itemId, suffix, retailKey = own.houseItem(owner)
            if itemId == nil or type(root) ~= "table" then return end
            root:CreateButton(TEXT.addToList(), function() own.addFromHouse(itemId, suffix, retailKey) end)
        end)
    end
end
