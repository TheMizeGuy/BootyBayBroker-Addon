-- BagAddons.lua — other addons' bag windows, Retail and WoW Forever (`_Mainline.toc` alone lists
-- it), and the one file that names a bag addon's global. A feature of ours registers what it
-- draws in an item button of theirs (the lock's padlock, the marks' ring); each adapter below
-- hands it the buttons its addon builds, through that addon's public call or the convention its
-- own plugins use, and asks that addon to repaint them:
--   Baganator     a corner widget (Baganator.API.RegisterCornerWidget) for a feature that names
--                 one, the lock;
--   EllesmereUI   one overlay painter (EUI_Bags.RegisterItemOverlayIcon, which its bags publish
--                 from 9.3.1), over its main and detached reagent windows, and their OnShow;
--   Bagnon and    a post-hook on their item class's UpdateSecondary, which their inventory's
--   Bagnonium     own calls through Super at every call; their Clean Up and their own sort call
--                 the game through references taken before ours, so each one's ServerSort, and
--                 its sort's Stop after a sort of the carried bags, tell the lock's put-back, as
--                 the player's own press;
--   BetterBags    its item/Updated and item/Clearing messages, and its backpack's OnShow.
-- A feature reads what the slot a button names holds now, never the addon's record of the item.
-- Nothing is written onto a frame of theirs; a frame of ours is made out of combat, save inside
-- Baganator's own init, and a repaint asked in combat waits for its end. Every call either way is
-- guarded, so a raise costs that addon alone. A window none of these serves is BagFinder.lua's,
-- which takes this file's private table at load. Not a price surface.

local _, BBB = ...

local function callable(value) return type(value) == "function" end

local function weak() return setmetatable({}, { __mode = "k" }) end

local A = {
    -- EllesmereUI's painter: the lock's name since it first drew there.
    PAINTER = "BootyBayBroker",
    ADAPTERS = { "baganator", "ellesmere", "bagbrother", "betterbags" },
    TELLS_HOLDERS = { "Bagnon", "BagBrother", "Syndicator", "Altoholic", "BagSync", "ArkInventory" },
    features = {}, order = {},
    done = {},          -- per adapter or root: which registration or hook landed, once each
    frames = {},        -- feature id -> adapter -> { [their button] = our frame, or false }
    anchor = weak(),    -- our frame -> the rectangle its art is laid against
    kind = weak(),      -- our frame -> the adapter that painted it
    holder = weak(),    -- our frame -> what that adapter re-reads its slot from
    bagAt = weak(), slotAt = weak(),   -- our frame -> the slot it was painted for
    claimed = weak(),   -- a frame of theirs an adapter draws on -> that adapter's name
    asked = {},         -- the features the next repaint is asked for
    pending = false,    -- it is asked for the next frame
    stale = false,      -- it waits for combat's end, or a frame of ours does
}

function A.index(object, key) return object[key] end

-- object[key], or nil where it is no table or the read raised.
function A.field(object, key)
    if type(object) ~= "table" then return nil end
    local ok, value = pcall(A.index, object, key)
    if ok then return value end
    return nil
end

-- A method of another addon's object called: its plain first answer, or nil.
function A.read(object, method, ...)
    local fn = A.field(object, method)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, object, ...)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

function A.whole(value)
    value = BBB.PlainValue(value)
    return type(value) == "number" and value == value and value > -math.huge
        and value < math.huge and value == math.floor(value)
end

-- A slot as another addon hands it: plain whole numbers, the slot from 1; else nil.
function A.slot(bag, slot)
    if not A.whole(bag) or not A.whole(slot) or slot < 1 then return nil end
    return bag, slot
end

function A.calm()
    local fn = rawget(_G, "InCombatLockdown")
    if not callable(fn) then return true end
    local ok, fighting = pcall(fn)
    return ok and BBB.PlainValue(fighting) == false
end

function A.doneOf(name)
    local done = A.done[name]
    if done == nil then
        done = {}
        A.done[name] = done
    end
    return done
end

function A.framesOf(id, kind)
    local byKind = A.frames[id]
    if byKind == nil then
        byKind = {}
        A.frames[id] = byKind
    end
    local list = byKind[kind]
    if list == nil then
        list = weak()
        byKind[kind] = list
    end
    return list
end

-- Feature `id`'s frame for adapter `kind`'s button `key`, made on first need; nil where the feature
-- does not want (bag, slot), in combat (`anyTime` aside), or where it could not be made.
function A.frameFor(id, kind, key, parent, anchor, anyTime, bag, slot)
    local list = A.framesOf(id, kind)
    local frame = list[key]
    if frame ~= nil then return frame or nil end
    local spec = A.features[id]
    if spec == nil then return nil end
    if bag ~= nil and callable(spec.wants) then
        local ok, wanted = pcall(spec.wants, bag, slot, kind == "found")
        if not ok or wanted ~= true then return nil end
    end
    if not anyTime and not A.calm() then
        A.stale, A.asked[id] = true, true
        return nil
    end
    local ok, made = pcall(spec.make, key, parent, anchor)
    if not ok or type(made) ~= "table" then
        list[key] = false
        return nil
    end
    list[key] = made
    A.anchor[made] = anchor
    return made
end

-- Our frame hidden where their button names no carried stack now: the feature that drew it
-- forgets it at once.
function A.hide(id, frame)
    pcall(frame.Hide, frame)
    local forget = A.features[id] and A.features[id].hidden
    if callable(forget) then pcall(forget, frame) end
end

-- A frame of theirs an adapter draws on, or hides ours on, is that adapter's alone: what
-- BagFinder.lua hung there before goes.
function A.claim(kind, frame)
    if type(frame) ~= "table" or A.claimed[frame] == kind then return end
    A.claimed[frame] = kind
    for _, id in ipairs(A.order) do
        local found = A.framesOf(id, "found")[frame]
        if found then A.hide(id, found) end
    end
end

-- Whether adapter `kind`'s window is plainly shut. Each `shown` answers true, false, or nil where its
-- addon cannot be asked, as a build that keeps the window elsewhere: that one is not taken for shut.
function A.shut(kind)
    local ok, shown = pcall(A[kind].shown)
    return ok and shown == false
end

-- Feature `id` on their button for (bag, slot): shown where the feature answers true, else hidden.
-- `kind` and `holder` let the slot be read again from the button (BagAddons.slotOf). A feature
-- with `onScreen` is not judged while that window is shut, whose opening draws it. The window is
-- asked, not the button: an addon may paint one before it shows it.
function A.draw(id, key, parent, anchor, bag, slot, kind, holder)
    local frame, spec = A.framesOf(id, kind)[key], A.features[id]
    bag, slot = A.slot(bag, slot)
    if bag == nil or (spec.onScreen and A.shut(kind)) then
        if frame then A.hide(id, frame) end
        return
    end
    frame = frame or A.frameFor(id, kind, key, parent, anchor, false, bag, slot)
    if not frame then return end
    -- A grid slot turned list row, or back.
    if A.anchor[frame] ~= anchor then
        A.anchor[frame] = anchor
        pcall(spec.move, frame, anchor)
    end
    A.kind[frame], A.holder[frame], A.bagAt[frame], A.slotAt[frame] = kind, holder, bag, slot
    local ok, shown = pcall(spec.paint, frame, anchor, bag, slot, kind == "found")
    if ok and shown == true then pcall(frame.Show, frame) else pcall(frame.Hide, frame) end
end

function A.drawAll(key, parent, anchor, bag, slot, kind, holder)
    A.claim(kind, key)
    A.claim(kind, anchor)
    for _, id in ipairs(A.order) do
        pcall(A.draw, id, key, parent, anchor, bag, slot, kind, holder)
    end
end

function A.hideAll(key, kind)
    A.claim(kind, key)
    for _, id in ipairs(A.order) do
        local frame = A.framesOf(id, kind)[key]
        if frame then A.hide(id, frame) end
    end
end

-- ── Baganator ───────────────────────────────────────────────────────────────

A.baganator = {}

function A.baganator.root()
    local root = rawget(_G, "Baganator")
    return type(root) == "table" and root or nil
end

function A.baganator.api() return A.field(A.baganator.root(), "API") end

function A.baganator.integrate()
    local register = A.field(A.baganator.api(), "RegisterCornerWidget")
    if not callable(register) then return end
    local done = A.doneOf("baganator")
    for _, id in ipairs(A.order) do
        if done[id] == nil and type(A.features[id].cornerId) == "string"
            and callable(A.features[id].label) then
            local spec = A.features[id]
            local okLabel, label = pcall(spec.label)
            done[id] = pcall(register, okLabel and type(label) == "string" and label or id,
                spec.cornerId, A.baganator.updater(id), A.baganator.initer(id), spec.corner,
                true) == true
        end
    end
end

-- onInit: made whenever Baganator builds a button, its own timing; `padding` is the field its
-- corner contract reads, set on our own frame.
function A.baganator.initer(id)
    return function(itemButton)
        local ok, frame = pcall(A.frameFor, id, "baganator", itemButton, itemButton, itemButton,
            true)
        if not ok or not frame then return nil end
        frame.padding = 0
        return frame
    end
end

-- onUpdate: true or false, never nil, which would queue a retry. The slot is the live button's
-- itemLocation, absent on a cached button and on a missing item; Baganator shows the widget.
function A.baganator.updater(id)
    return function(widget, details)
        local ok, shown = pcall(A.baganator.shows, id, widget, details)
        return ok and shown == true
    end
end

function A.baganator.shows(id, widget, details)
    local where = A.field(details, "itemLocation")
    local bag, slot = A.slot(A.field(where, "bagID"), A.field(where, "slotIndex"))
    A.kind[widget], A.holder[widget], A.bagAt[widget], A.slotAt[widget] = "baganator", nil,
        bag, slot
    if bag == nil then return false end
    return A.features[id].paint(widget, A.anchor[widget], bag, slot) == true
end

function A.baganator.slotOf(_, frame) return A.bagAt[frame], A.slotAt[frame] end

function A.baganator.refresh()
    local ask = A.field(A.baganator.api(), "RequestItemButtonsRefresh")
    if not callable(ask) then return end
    local reason = A.field(A.field(A.field(A.baganator.root(), "Constants"), "RefreshReason"),
        "ItemWidgets")
    pcall(ask, reason ~= nil and { reason } or nil)
end

function A.baganator.reached(id) return A.doneOf("baganator")[id] == true end

-- What its corner widget draws stands where its owner put it, and nowhere else in its buttons.
A.baganator.keeps = A.baganator.reached

-- ── EllesmereUI's bags ──────────────────────────────────────────────────────

A.ellesmere = { WINDOWS = { "EUI_Bags", "EUI_BagsReagent" } }

function A.ellesmere.bags()
    local bags = rawget(_G, "EUI_Bags")
    return type(bags) == "table" and bags or nil
end

-- One painter for every feature; its bags before 9.3.1 publish no call, and get the hover. Its open
-- runs RefreshInventory, which paints the window; the interface hidden and shown again runs nothing
-- of its own, so each window's show is heard too.
function A.ellesmere.integrate()
    local done = A.doneOf("ellesmere")
    if done.painter == nil then
        local register = A.field(A.ellesmere.bags(), "RegisterItemOverlayIcon")
        if not callable(register) then return end
        done.painter = pcall(register, A.PAINTER, A.ellesmere.painter) == true
    end
    if not done.painter then return end
    for _, name in ipairs(A.ellesmere.WINDOWS) do A.watch("ellesmere", name, rawget(_G, name)) end
end

-- Run for every painted slot, its data valid during the call alone: a placeholder (no item)
-- and an empty slot draw nothing; a bank slot is no carried bag, which the features refuse.
function A.ellesmere.painter(button, data) pcall(A.ellesmere.paint, button, data) end

-- A List view row is a button the width of the window whose overlay covers its icon alone: the
-- art is laid round that icon. A grid slot's overlay is the button itself, laid round the button,
-- whose siblings tell the gap.
function A.ellesmere.paint(button, data)
    if type(button) ~= "table" then return end
    if A.field(data, "info") == nil then return A.hideAll(button, "ellesmere") end
    local overlay = A.field(button, "_textOverlay")
    local parent = type(overlay) == "table" and overlay or button
    local anchor = parent ~= button and A.field(button, "_lvIcon") ~= nil and overlay or button
    A.drawAll(button, parent, anchor, A.field(data, "bag"), A.field(data, "slot"), "ellesmere",
        button)
end

function A.ellesmere.slotOf(button)
    return A.read(button, "GetBagID"), A.read(button, "GetID")
end

-- Each window that shows, the detached reagent bag too; RefreshInventory is its own to call.
function A.ellesmere.refresh()
    if A.doneOf("ellesmere").painter ~= true then return end
    for _, name in ipairs(A.ellesmere.WINDOWS) do
        local window = rawget(_G, name)
        if type(window) == "table" and A.read(window, "IsVisible") == true then
            local refresh = A.field(window, "RefreshInventory")
            if callable(refresh) then pcall(refresh, window) end
        end
    end
end

function A.ellesmere.reached() return A.doneOf("ellesmere").painter == true end

function A.ellesmere.shown()
    if A.doneOf("ellesmere").painter ~= true then return false end
    local any = nil
    for _, name in ipairs(A.ellesmere.WINDOWS) do
        local shown = A.read(rawget(_G, name), "IsVisible")
        if shown == true then return true end
        if shown == false then any = false end
    end
    return any
end

function A.ellesmere.windows()
    return { rawget(_G, A.ellesmere.WINDOWS[1]) or false, rawget(_G, A.ellesmere.WINDOWS[2]) or false }
end

-- ── Bagnon and Bagnonium (one core, two globals) ────────────────────────────

A.bagbrother = {
    ROOTS = { "Bagnon", "Bagnonium" },
    -- One sort module serves the inventory, the bank, the guild bank and the vault, and its
    -- target is cleared before a post-hook on Stop runs: a move it made in the carried bags is
    -- noted here, by module, until that Stop.
    moving = weak(),
    -- The inventory button painted last, by frontend: its window is found from it.
    painted = setmetatable({}, { __mode = "v" }),
}

function A.bagbrother.integrate()
    for _, name in ipairs(A.bagbrother.ROOTS) do pcall(A.bagbrother.root, name) end
end

function A.bagbrother.root(name)
    local root = rawget(_G, name)
    local hook = rawget(_G, "hooksecurefunc")
    if type(root) ~= "table" or not callable(hook) then return end
    local done = A.doneOf(name)
    if callable(BBB.ItemLockSortCalled) then
        if done.serverSort == nil then
            local inventory = A.field(root, "Inventory")
            if callable(A.field(inventory, "ServerSort")) then
                done.serverSort = pcall(hook, inventory, "ServerSort", A.bagbrother.sorted) == true
            end
        end
        local sorting = A.field(root, "Sorting")
        if done.move == nil and callable(A.field(sorting, "Move")) then
            done.move = pcall(hook, sorting, "Move", A.bagbrother.moved) == true
        end
        if done.stop == nil and callable(A.field(sorting, "Stop")) then
            done.stop = pcall(hook, sorting, "Stop", A.bagbrother.stopped) == true
        end
    end
    if done.paint == nil then
        local item = A.field(root, "Item")
        if callable(A.field(item, "UpdateSecondary")) then
            local class = A.field(root, "ContainerItem")
            if type(class) ~= "table" then class = item end
            -- A button copies its class's methods at the class's first bind. The inventory's
            -- class overrides UpdateSecondary and calls the base's through Super, looked up at
            -- each call, so a hook on the base reaches buttons bound before it; a bound class
            -- with no override of its own left them the base's copy, and the hover stands in.
            local read, bound = pcall(rawget, class, "__bindList")
            local okOwn, own = pcall(rawget, class, "UpdateSecondary")
            local reaches = class ~= item and okOwn and callable(own)
            if not read or (bound ~= nil and not reaches) then
                done.paint = false
            else
                done.paint = pcall(hook, item, "UpdateSecondary", A.bagbrother.updated) == true
            end
        end
    end
end

function A.bagbrother.sorted()
    local called = BBB.ItemLockSortCalled
    if callable(called) then pcall(called, true) end
end

function A.bagbrother.moved(sorting) pcall(A.bagbrother.note, sorting) end

function A.bagbrother.note(sorting)
    if type(sorting) == "table"
        and BBB.PlainValue(A.field(A.field(sorting, "target"), "id")) == "inventory" then
        A.bagbrother.moving[sorting] = true
    end
end

-- The end of a sort, a cancelled one too, tells the put-back where it moved the carried bags.
function A.bagbrother.stopped(sorting)
    if type(sorting) ~= "table" or A.bagbrother.moving[sorting] ~= true then return end
    A.bagbrother.moving[sorting] = nil
    A.bagbrother.sorted()
end

function A.bagbrother.updated(button) pcall(A.bagbrother.paint, button) end

-- The inventory's live buttons alone: a cached view, and the bank's, guild's and vault's
-- buttons, whose GetBag can name a tab, get nothing. Their search dims the button itself, and
-- our frame in it with it, both ways.
function A.bagbrother.paint(button)
    if type(button) ~= "table" then return end
    local frame = A.field(button, "frame")
    if A.read(button, "IsCached") == true or A.field(frame, "id") ~= "inventory" then
        return A.hideAll(button, "bagbrother")
    end
    A.bagbrother.painted[frame] = button
    A.drawAll(button, button, button, A.read(button, "GetBag"), A.read(button, "GetID"),
        "bagbrother", button)
end

function A.bagbrother.windows()
    local out = {}
    for _, button in pairs(A.bagbrother.painted) do
        out[#out + 1] = callable(A.rootOf) and A.rootOf(button) or nil
    end
    return out
end

function A.bagbrother.slotOf(button)
    if A.read(button, "IsCached") == true
        or BBB.PlainValue(A.field(A.field(button, "frame"), "id")) ~= "inventory" then
        return nil
    end
    return A.read(button, "GetBag"), A.read(button, "GetID")
end

function A.bagbrother.refresh()
    for _, name in ipairs(A.bagbrother.ROOTS) do
        if A.doneOf(name).paint == true then
            local frames = A.field(rawget(_G, name), "Frames")
            local update = A.field(frames, "Update")
            if callable(update) then pcall(update, frames) end
        end
    end
end

function A.bagbrother.reached()
    for _, name in ipairs(A.bagbrother.ROOTS) do
        if A.doneOf(name).paint == true and type(rawget(_G, name)) == "table" then return true end
    end
    return false
end

-- Its inventory window's show lays out and updates every button.
function A.bagbrother.shown()
    local any = false
    for _, name in ipairs(A.bagbrother.ROOTS) do
        if A.doneOf(name).paint == true then
            local frames = A.field(rawget(_G, name), "Frames")
            if A.read(frames, "IsShown", "inventory") == true then return true end
            if not callable(A.field(frames, "IsShown")) then any = nil end
        end
    end
    return any
end

-- Their Clean Up and their own sort both tell the put-back where the hooks that hear them
-- landed: Clean Up's where the frontend has one, and both of its sort's.
function A.bagbrother.sortsHeard()
    for _, name in ipairs(A.bagbrother.ROOTS) do
        local root, done = rawget(_G, name), A.doneOf(name)
        if type(root) == "table" and done.move == true and done.stop == true
            and (done.serverSort == true
                or not callable(A.field(A.field(root, "Inventory"), "ServerSort"))) then
            return true
        end
    end
    return false
end

-- ── BetterBags ──────────────────────────────────────────────────────────────

A.betterbags = {}

-- The addon, or its module `name`, through AceAddon; nil where any step does not answer.
function A.betterbags.module(name)
    local stub = rawget(_G, "LibStub")
    if stub == nil then return nil end
    local okAce, ace = pcall(stub, "AceAddon-3.0", true)
    local getAddon = okAce and A.field(ace, "GetAddon") or nil
    if not callable(getAddon) then return nil end
    local okAddon, addon = pcall(getAddon, ace, "BetterBags", true)
    if not okAddon or type(addon) ~= "table" then return nil end
    if name == nil then return addon end
    local getModule = A.field(addon, "GetModule")
    if not callable(getModule) then return nil end
    local okModule, module = pcall(getModule, addon, name, true)
    if okModule and type(module) == "table" then return module end
    return nil
end

-- Its messages are dispatched unguarded: every callback of ours catches its own raise. Its
-- RegisterMessage raises until its own init has run, so each one is latched on success alone
-- and tried again at the next announcement.
function A.betterbags.integrate()
    local done = A.doneOf("betterbags")
    A.betterbags.watch()
    if done.updated and done.clearing then return end
    local events = A.betterbags.module("Events")
    local register = A.field(events, "RegisterMessage")
    if not callable(register) then return end
    if not done.updated then
        done.updated = pcall(register, events, "item/Updated", A.betterbags.onUpdated) or nil
    end
    if not done.clearing then
        done.clearing = pcall(register, events, "item/Clearing", A.betterbags.onClearing) or nil
    end
end

function A.betterbags.onUpdated(_, item, decoration)
    pcall(A.betterbags.paint, item, decoration)
end

function A.betterbags.onClearing(_, item)
    local key = A.field(item, "button")
    if type(key) == "table" then pcall(A.hideAll, key, "betterbags") end
end

function A.betterbags.data(item)
    local get = A.field(item, "GetItemData")
    if not callable(get) then return nil end
    local ok, data = pcall(get, item)
    if ok and type(data) == "table" then return data end
    return nil
end

-- Keyed by the button the game's tooltip names on hover; drawn on the template button below it
-- that draws the item. Its search shows that button's own overlay with no message or client
-- event, which reaches nothing of ours: the ring is not dimmed there.
function A.betterbags.paint(item, decoration)
    A.betterbags.watch()
    local key = A.field(item, "button")
    if type(key) ~= "table" then return end
    local data = A.betterbags.data(item)
    local anchor = type(decoration) == "table" and decoration or key
    if data == nil or BBB.PlainValue(A.field(data, "isItemEmpty")) == true then
        A.claim("betterbags", anchor)
        return A.hideAll(key, "betterbags")
    end
    A.drawAll(key, anchor, anchor, A.field(data, "bagid"), A.field(data, "slotid"), "betterbags",
        item)
end

function A.betterbags.slotOf(item)
    local data = A.betterbags.data(item)
    if data == nil or BBB.PlainValue(A.field(data, "isItemEmpty")) == true then return nil end
    return BBB.PlainValue(A.field(data, "bagid")), BBB.PlainValue(A.field(data, "slotid"))
end

-- A full draw of every button; a plain string in place of the context would drop the options.
function A.betterbags.refresh()
    if A.doneOf("betterbags").updated ~= true then return end
    local events, context = A.betterbags.module("Events"), A.betterbags.module("Context")
    local send, new = A.field(events, "SendMessage"), A.field(context, "New")
    if not callable(send) or not callable(new) then return end
    local ok, ctx = pcall(new, context, A.PAINTER)
    if ok and type(ctx) == "table" then
        pcall(send, events, ctx, "bags/Redraw", { buttons = true })
    end
end

function A.betterbags.reached() return A.doneOf("betterbags").updated == true end

function A.betterbags.backpack()
    return A.field(A.field(A.betterbags.module(), "Bags"), "Backpack")
end

function A.betterbags.shown()
    if not A.betterbags.reached() then return false end
    local backpack = A.betterbags.backpack()
    if not callable(A.field(backpack, "IsShown")) then return nil end
    return A.read(backpack, "IsShown") == true
end

function A.betterbags.windows() return { A.field(A.betterbags.backpack(), "frame") or false } end

-- Its backpack's Show draws only where a draw waits, so the features hear it open and ask for
-- what they did not ask while it was shut.
function A.betterbags.watch()
    if A.doneOf("betterbags").opened ~= nil then return end
    A.watch("betterbags", "opened", A.field(A.betterbags.backpack(), "frame"))
end

-- Its one sort is the game's, which the put-back hears.
function A.betterbags.sortsHeard() return A.betterbags.module() ~= nil end

-- ── What the rest of the addon calls ────────────────────────────────────────

function A.integrate()
    for _, name in ipairs(A.ADAPTERS) do pcall(A[name].integrate) end
end

-- Whether adapter `name` draws one of the features `asked` in its addon's buttons.
function A.draws(name, asked)
    for id in pairs(asked) do
        local ok, reaches = pcall(A[name].reached, id)
        if ok and reaches == true then return true end
    end
    return false
end

function A.flush()
    A.pending = false
    if not A.calm() then
        A.stale = true
        return
    end
    A.stale = false
    -- A registration an addon could not take yet is offered again before it is asked to repaint.
    pcall(A.integrate)
    local asked = A.asked
    A.asked = {}
    for _, name in ipairs(A.ADAPTERS) do
        if A.draws(name, asked) then pcall(A[name].refresh) end
    end
end

-- `id` nil: for what a fight held up.
function A.refresh(id)
    if id ~= nil then A.asked[id] = true end
    -- The buttons BagFinder.lua found are read and drawn by us alone, so no fight holds them.
    local found = A.found
    if type(found) == "table" and callable(found.renew) then pcall(found.renew) end
    if A.pending then return end
    A.pending = true
    if not BBB.ClientAfter(0, A.flush) then A.flush() end
end

-- Whether some adapter answers true; one with no such question answers nothing.
function A.any(question, ...)
    for _, name in ipairs(A.ADAPTERS) do
        local ask = A[name][question]
        if callable(ask) then
            local ok, yes = pcall(ask, ...)
            if ok and yes == true then return true end
        end
    end
    return false
end

function A.reached(id)
    return A.features[id] ~= nil and A.any("reached", id)
end

-- Whether a bag addon that draws feature `id` shows a window of its own now; nil where none is known
-- to and one of them cannot be asked.
function A.shown(id)
    if A.features[id] == nil then return false end
    local any = false
    for _, name in ipairs(A.ADAPTERS) do
        local adapter = A[name]
        if callable(adapter.shown) and callable(adapter.reached) then
            local okReach, reaches = pcall(adapter.reached, id)
            local okShown, shown = pcall(adapter.shown)
            if okReach and reaches == true and okShown then
                if shown == true then return true end
                if shown == nil then any = nil end
            end
        end
    end
    return any
end

-- The bag windows of other addons that stand on the screen.
function A.windows()
    local out, seen = {}, {}
    for _, name in ipairs(A.ADAPTERS) do
        local ask = A[name].windows
        local ok, list = false, nil
        if callable(ask) then ok, list = pcall(ask) end
        for _, frame in ipairs(ok and type(list) == "table" and list or {}) do
            if type(frame) == "table" and not seen[frame] and BBB.OnScreen(frame, false) then
                seen[frame] = true
                out[#out + 1] = frame
            end
        end
    end
    return out
end

-- `kind`'s window `frame` is heard as it shows, hooked once; `name` keeps that.
function A.watch(kind, name, frame)
    local done, hookScript = A.doneOf(kind), A.field(frame, "HookScript")
    if done[name] ~= nil or not callable(hookScript) then return end
    done[name] = pcall(hookScript, frame, "OnShow", function() pcall(A.opened, kind) end) or nil
end

-- A window of `kind`'s opened: what hangs in its buttons already is judged again, which asks nothing
-- of that addon and so waits for no fight's end, and each feature that asks is told. BagFinder.lua
-- draws its own.
function A.opened(kind)
    for _, id in ipairs(A.order) do
        for key, frame in pairs(kind ~= "found" and A.framesOf(id, kind) or {}) do
            if frame then
                local bag, slot = A.slotOf(frame)
                pcall(A.draw, id, key, key, A.anchor[frame], bag, slot, kind, A.holder[frame])
            end
        end
        local opened = A.features[id].opened
        if callable(opened) then pcall(opened, kind) end
    end
end

-- Another addon holds the game's bag window, as Bags.lua reads it.
function A.replaced()
    local read = BBB.BagWindowReplaced
    if not callable(read) then return false end
    local ok, yes = pcall(read, BBB)
    return ok and yes == true
end

function A.register(id, spec)
    if type(id) ~= "string" or A.features[id] ~= nil or type(spec) ~= "table"
        or not callable(spec.make) or not callable(spec.paint) then
        return
    end
    A.features[id] = spec
    A.order[#A.order + 1] = id
    A.integrate()
end

function A.slotOf(frame)
    local kind = A.kind[frame]
    local adapter = kind and A[kind]
    if not adapter then return nil end
    local bag, slot = adapter.slotOf(A.holder[frame], frame)
    return A.slot(bag, slot)
end

BBB.BagAddons = {
    -- A feature draws one frame of ours in each of another addon's item buttons. `id` is "lock"
    -- or "mark"; `spec` carries make(key, parent, anchor), move(frame, anchor) which lays it round
    -- another rectangle, paint(frame, anchor, bag, slot) ->
    -- boolean, wants(bag, slot) where a frame is made only for a slot it would show on (both are
    -- handed true last where BagFinder.lua asks, whose looks follow each other within a second),
    -- hidden(frame) told when an adapter hides one of its frames, opened(kind) told when a bag
    -- addon's window that does not repaint at its every show does, wanted() where the feature can be
    -- switched off, onScreen where it is judged only while that addon's window shows, dims where a
    -- search that dims the button dims it, and cornerId, corner and label() where Baganator takes it
    -- as a corner widget. Registering twice keeps the first.
    register = function(id, spec) pcall(A.register, id, spec) end,
    -- Ask every bag addon that draws feature `id` to repaint its item buttons, once a frame, out of
    -- combat.
    refresh = function(id) pcall(A.refresh, id) end,
    -- Whether some loaded bag addon draws the feature in its own buttons now.
    reached = function(id)
        local ok, yes = pcall(A.reached, id)
        return ok and yes == true
    end,
    -- Whether a bag addon that draws the feature shows a window of its own now: true, false, or nil
    -- where one cannot be asked.
    shown = function(id)
        local ok, yes = pcall(A.shown, id)
        if ok then return yes end
        return false
    end,
    -- Another addon holds the game's bag window and is none whose every sort the lock's put-back
    -- hears: its own sort may move a locked stack by pickups, which the lock reads as a hand's.
    sortMoves = function()
        local ok, yes = pcall(function() return A.replaced() and not A.any("sortsHeard") end)
        return ok and yes == true
    end,
    -- Another addon holds the game's bag window and no adapter draws the feature there.
    notReached = function(id)
        local ok, yes = pcall(function() return not A.reached(id) and A.replaced() end)
        return ok and yes == true
    end,
    -- The other addons' bag windows on the screen, for a window of ours that keeps clear of them.
    windows = function()
        local ok, list = pcall(A.windows)
        return ok and type(list) == "table" and list or {}
    end,
    -- A bag item button of another addon's the pointer is on: BagFinder.lua learns its window.
    seen = function(button)
        local found = A.found
        if type(found) == "table" and callable(found.seen) then pcall(found.seen, button) end
    end,
    -- The gap, in units, BagFinder.lua read beside the button a frame of ours hangs in, false where
    -- nothing said; nil for an adapter's button.
    gapOf = function(frame)
        local found = A.found
        if type(found) ~= "table" or A.kind[frame] ~= "found" then return nil end
        local ok, gap = pcall(found.gapOf, A.holder[frame])
        return ok and gap or false
    end,
    -- The carried slot the button a frame of ours hangs in names now, or nil.
    slotOf = function(frame)
        local ok, bag, slot = pcall(A.slotOf, frame)
        if ok then return bag, slot end
        return nil
    end,
    -- Whether an addon is loaded whose own line on item tooltips names the characters that hold
    -- the item.
    tellsHolders = function()
        local addOns = rawget(_G, "C_AddOns")
        local loaded = type(addOns) == "table" and A.field(addOns, "IsAddOnLoaded") or rawget(_G, "IsAddOnLoaded")
        if not callable(loaded) then return false end
        for _, name in ipairs(A.TELLS_HOLDERS) do
            local ok, is = pcall(loaded, name)
            if ok and BBB.PlainValue(is) == true then return true end
        end
        return false
    end,
}

do
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.SetScript)
            and callable(frame.RegisterEvent) then
            A.events = frame
            pcall(frame.SetScript, frame, "OnEvent", function(_, event)
                if event == "PLAYER_REGEN_ENABLED" then
                    if A.stale then pcall(A.refresh) end
                else
                    pcall(A.integrate)
                end
            end)
            for _, event in ipairs({ "ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_REGEN_ENABLED" }) do
                pcall(frame.RegisterEvent, frame, event)
            end
        end
    end
end

-- Taken, and cleared, by BagFinder.lua.
BBB._bagAddonsShared = A
