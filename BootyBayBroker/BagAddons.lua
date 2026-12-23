-- Draws our marks in other addons' bag windows (Retail and WoW Forever). Only this file names a bag
-- addon's globals. Read what a slot holds now, never that addon's record of it. Write nothing onto
-- its frames, make ours out of combat, and guard every call either way. `BagFinder.lua` serves a
-- window that has no adapter here.

local _, BBB = ...

local function callable(value) return type(value) == "function" end

local function weak() return setmetatable({}, { __mode = "k" }) end

local A = {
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

function A.field(object, key)
    if type(object) ~= "table" then return nil end
    local ok, value = pcall(A.index, object, key)
    if ok then return value end
    return nil
end

-- A method of another addon's object: its first answer, read plain, or nil.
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

-- Another addon's slot, or nil unless both are whole numbers and the slot is 1 or more.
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

-- Made on first need. Nil where the feature does not want the slot or the frame could not be made,
-- and in combat unless `anyTime`.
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

-- The button names no carried stack now, so the feature forgets the frame at once.
function A.hide(id, frame)
    pcall(frame.Hide, frame)
    local forget = A.features[id] and A.features[id].hidden
    if callable(forget) then pcall(forget, frame) end
end

-- Once an adapter draws on a frame, what `BagFinder.lua` hung there goes.
function A.claim(kind, frame)
    if type(frame) ~= "table" or A.claimed[frame] == kind then return end
    A.claimed[frame] = kind
    for _, id in ipairs(A.order) do
        local found = A.framesOf(id, "found")[frame]
        if found then A.hide(id, found) end
    end
end

-- An addon that cannot be asked answers nil, which does not count as shut.
function A.shut(kind)
    local ok, shown = pcall(A[kind].shown)
    return ok and shown == false
end

-- `kind` and `holder` let the slot be read again from the button. For `onScreen` ask the window,
-- not the button: an addon may paint a button before it shows it.
function A.draw(id, key, parent, anchor, bag, slot, kind, holder)
    local frame, spec = A.framesOf(id, kind)[key], A.features[id]
    bag, slot = A.slot(bag, slot)
    if bag == nil or (spec.onScreen and A.shut(kind)) then
        if frame then A.hide(id, frame) end
        return
    end
    frame = frame or A.frameFor(id, kind, key, parent, anchor, false, bag, slot)
    if not frame then return end
    -- The button changed between a grid slot and a list row.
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

-- Baganator builds a button whenever it likes, so also in combat. Its corner widgets need a
-- `padding` field, set on our own frame.
function A.baganator.initer(id)
    return function(itemButton)
        local ok, frame = pcall(A.frameFor, id, "baganator", itemButton, itemButton, itemButton,
            true)
        if not ok or not frame then return nil end
        frame.padding = 0
        return frame
    end
end

-- True or false, never nil: nil makes Baganator ask again later. A cached button and a missing item
-- have no `itemLocation`.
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

-- Its corner widget stands where the player put it, so `BagFinder.lua` must not draw that feature
-- in these buttons too.
A.baganator.keeps = A.baganator.reached

-- ── EllesmereUI's bags ──────────────────────────────────────────────────────

A.ellesmere = { WINDOWS = { "EUI_Bags", "EUI_BagsReagent" } }

function A.ellesmere.bags()
    local bags = rawget(_G, "EUI_Bags")
    return type(bags) == "table" and bags or nil
end

-- Its bags publish the call from 9.3.1; older ones get only the hover. Hiding and showing the whole
-- interface repaints nothing, so each window's OnShow is heard too.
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

-- Runs for every painted slot; `data` is valid only during the call.
function A.ellesmere.painter(button, data) pcall(A.ellesmere.paint, button, data) end

-- In List view the button is as wide as the window and its overlay covers only the icon, so the art
-- goes round the overlay. In the grid it goes round the button.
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

-- The reagent window can stand alone, so each shown window is asked.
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
--
-- Their Clean Up and their own sort call the game through references taken before our hooks, so
-- `ServerSort` and the sort's `Stop` are hooked to tell the item lock when to put stacks back.

A.bagbrother = {
    ROOTS = { "Bagnon", "Bagnonium" },
    -- One sort module serves the bags and every bank, and its target is already cleared when `Stop`
    -- is heard, so a move in the carried bags is noted here first.
    moving = weak(),
    -- The last inventory button painted, by window; the window is found from it.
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
            -- A button copies its class's methods when the class is first bound. The inventory's
            -- class calls the base `UpdateSecondary` through Super, looked up at each call, so a
            -- hook on the base still reaches buttons bound earlier. A bound class without its own
            -- override keeps the old copy, so it is not hooked and the hover serves instead.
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

-- A cancelled sort counts too.
function A.bagbrother.stopped(sorting)
    if type(sorting) ~= "table" or A.bagbrother.moving[sorting] ~= true then return end
    A.bagbrother.moving[sorting] = nil
    A.bagbrother.sorted()
end

function A.bagbrother.updated(button) pcall(A.bagbrother.paint, button) end

-- Only the inventory's live buttons: in the bank, guild bank and vault `GetBag` can name a tab.
-- Their search dims the button and our frame with it.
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

-- Only where every hook that hears their sorts was installed.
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

-- The addon itself, or its module `name`; nil where any step gives no answer.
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

-- BetterBags does not guard its callbacks, so ours must catch their own errors. `RegisterMessage`
-- raises until its own init has run, so a failed call is tried again.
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

-- Keyed by the button the game's tooltip names, drawn on the one that shows the item. Its search
-- dims with an overlay and sends no message, so our ring stays bright there.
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

-- Needs a real context: with a plain string in its place the options would be lost.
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

-- Its Show draws only when a draw is waiting, so the opening itself is heard.
function A.betterbags.watch()
    if A.doneOf("betterbags").opened ~= nil then return end
    A.watch("betterbags", "opened", A.field(A.betterbags.backpack(), "frame"))
end

-- It sorts with the game's own sort, which the item lock hears.
function A.betterbags.sortsHeard() return A.betterbags.module() ~= nil end

-- ── What the rest of the addon calls ────────────────────────────────────────

function A.integrate()
    for _, name in ipairs(A.ADAPTERS) do pcall(A[name].integrate) end
end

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
    -- A registration an addon could not take earlier is tried again first.
    pcall(A.integrate)
    local asked = A.asked
    A.asked = {}
    for _, name in ipairs(A.ADAPTERS) do
        if A.draws(name, asked) then pcall(A[name].refresh) end
    end
end

-- Nil `id`: repaint what a fight held up.
function A.refresh(id)
    if id ~= nil then A.asked[id] = true end
    -- Only our own code draws on the buttons `BagFinder.lua` found, so they need not wait for a
    -- fight's end.
    local found = A.found
    if type(found) == "table" and callable(found.renew) then pcall(found.renew) end
    if A.pending then return end
    A.pending = true
    if not BBB.ClientAfter(0, A.flush) then A.flush() end
end

-- An adapter without that question counts as no.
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

-- True, false, or nil where none is known to be shown and one of them cannot be asked.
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

-- Hooked once per `name`.
function A.watch(kind, name, frame)
    local done, hookScript = A.doneOf(kind), A.field(frame, "HookScript")
    if done[name] ~= nil or not callable(hookScript) then return end
    done[name] = pcall(hookScript, frame, "OnShow", function() pcall(A.opened, kind) end) or nil
end

-- Judges the frames already in its buttons again. This asks nothing of the other addon, so it works
-- in combat. `BagFinder.lua` draws its own.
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

-- Whether another addon stands in for the game's bag window.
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
    -- One frame of ours per item button. `wants(bag, slot)`: make one for this slot; `paint`:
    -- whether to show it. Both get true last when `BagFinder.lua` asks, which can be often. `move`:
    -- lay it round another anchor. `hidden` and `opened` tell of a hide and of a window opening.
    -- `wanted()`: whether the feature is switched on. `onScreen`: judge only while the window
    -- shows. `dims`: dims with a searched button. `cornerId`, `corner`, `label()`: for Baganator.
    register = function(id, spec) pcall(A.register, id, spec) end,
    -- At most once a frame, and out of combat.
    refresh = function(id) pcall(A.refresh, id) end,
    -- Whether a loaded bag addon draws the feature now.
    reached = function(id)
        local ok, yes = pcall(A.reached, id)
        return ok and yes == true
    end,
    -- True, false, or nil where one of them cannot be asked.
    shown = function(id)
        local ok, yes = pcall(A.shown, id)
        if ok then return yes end
        return false
    end,
    -- Whether a bag addon may sort by picking stacks up where the item lock cannot hear it. The
    -- lock would take such a move for the player's own.
    sortMoves = function()
        local ok, yes = pcall(function() return A.replaced() and not A.any("sortsHeard") end)
        return ok and yes == true
    end,
    -- Another addon replaces the game's bag window, and none draws the feature.
    notReached = function(id)
        local ok, yes = pcall(function() return not A.reached(id) and A.replaced() end)
        return ok and yes == true
    end,
    -- For a window of ours that keeps clear of them.
    windows = function()
        local ok, list = pcall(A.windows)
        return ok and type(list) == "table" and list or {}
    end,
    -- The pointer is on another addon's item button: `BagFinder.lua` learns its window from it.
    seen = function(button)
        local found = A.found
        if type(found) == "table" and callable(found.seen) then pcall(found.seen, button) end
    end,
    -- The gap beside the button in units, false where nothing told it, nil for an adapter's button.
    gapOf = function(frame)
        local found = A.found
        if type(found) ~= "table" or A.kind[frame] ~= "found" then return nil end
        local ok, gap = pcall(found.gapOf, A.holder[frame])
        return ok and gap or false
    end,
    -- The carried slot that button names now, or nil.
    slotOf = function(frame)
        local ok, bag, slot = pcall(A.slotOf, frame)
        if ok then return bag, slot end
        return nil
    end,
    -- Whether a loaded addon already names, on item tooltips, the characters that hold the item.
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

-- `BagFinder.lua` takes this and clears it.
BBB._bagAddonsShared = A
