-- Draws the ring and the padlock in bag addons that BagAddons.lua has no adapter for, on Retail and
-- WoW Forever. It knows a slot only by the game's own bag item button
-- (`ContainerFrameItemButtonTemplate`). It writes and hooks nothing on another addon's frame, and
-- nothing runs while the bags are shut.

local _, BBB = ...

local A = BBB._bagAddonsShared
BBB._bagAddonsShared = nil
if type(A) ~= "table" then return end

local floor, max, min, huge = math.floor, math.max, math.min, math.huge

local function callable(value) return type(value) == "function" end

local function weak() return setmetatable({}, { __mode = "k" }) end

local function number(value)
    if type(value) == "number" and value == value and value > -huge and value < huge then return value end
    return nil
end

local F = {
    -- Frames looked at in one rendered frame; climbing from a hovered slot to a window not known
    -- yet may add `PARENTS`.
    LOOKS = 100,
    -- `REACH`: the most frames one look takes in. `WORN`: how many buttons we drew on are checked
    -- again in one rendered frame, by turns.
    REACH = 6000, WORN = 12,
    -- Seconds from the bag key to the look through the screen, and to a second look for a window
    -- still being built; then how many looks a session makes when none finds a window.
    WAIT = 0.1, LATER = 1, TRIES = 6,
    -- `PACE`: seconds between two looks through an open window. `LATE`: how many looks to wait for
    -- an addon that fills its window or paints its pictures late.
    PACE = 0.2, LATE = 10,
    PARENTS = 12,
    -- A frame that covers these shares of the screen's height and width can be a UI suite's own
    -- screen, not a window.
    TALL = 0.9, WIDE = 0.45,
    -- A window with fewer slots can be a button for one item, so it is no bag window unless it
    -- shows every kind of thing carried.
    SLOTS = 5,
    -- A button this much wider than high is a list row: what we draw goes round its picture.
    ROW = 1.5,
    -- Opacity of our art on a button that a search has ruled out.
    DIMMED = 0.2,
    MAX_SLOT = 400, PAIRS = 24,
    ASKS = { "GetBagID", "GetID", "GetItemButtonIconTexture", "HasItem" },
    OVERLAYS = { "searchOverlay", "ItemContextOverlay" },
    OPENERS = { "ToggleAllBags", "OpenAllBags", "ToggleBackpack", "OpenBackpack" },
    EVENTS = { "BAG_UPDATE", "BAG_UPDATE_DELAYED", "INVENTORY_SEARCH_UPDATE" },
    roots = weak(),     -- a window -> its record
    known = weak(),     -- a slot button -> its window's record, false where it hangs in none
    drawn = weak(),     -- a slot button -> the slot and strength it was last drawn for,
    drawnAt = weak(),   -- the `fresh` it was drawn at,
    round = weak(),     -- and what it was drawn round
    worn = weak(),      -- a slot button something of ours shows on -> the slot it was drawn for
    counted = weak(),   -- a slot button -> the look through its window that last counted it
    pictures = {},      -- bag -> slot -> the picture of the stack there, false for none
    fresh = 0,          -- moves where every button is to be drawn again
    spent = 0, tries = 0, running = false,
}

-- ── Looking ─────────────────────────────────────────────────────────────────

function F.now()
    local getTime = rawget(_G, "GetTime")
    if not callable(getTime) then return nil end
    local ok, now = pcall(getTime)
    return ok and number(BBB.PlainValue(now)) or nil
end

function F.room(n)
    local now = F.now()
    if now == nil then return false end
    if now ~= F.at then F.at, F.spent, F.bags = now, 0, nil end
    return F.spent + n <= F.LOOKS
end

-- Ask this first of any frame: one that is forbidden, or will not say, is asked nothing more.
function F.barred(frame)
    frame = BBB.PlainValue(frame)
    local ask = A.field(frame, "IsForbidden")
    if not callable(ask) then return true end
    F.spent = F.spent + 1
    local ok, forbidden = pcall(ask, frame)
    return not ok or BBB.PlainValue(forbidden) ~= false
end

function F.isSlot(frame)
    for _, name in ipairs(F.ASKS) do
        if not callable(A.field(frame, name)) then return false end
    end
    return true
end

-- The game's own bag windows, whose buttons BagHighlight.lua and ItemLockBags.lua draw on.
function F.stock()
    local out = {}
    for i = 0, 32 do
        local frame = rawget(_G, i == 0 and "ContainerFrameCombinedBags" or "ContainerFrame" .. i)
        if type(frame) == "table" then out[frame] = true end
    end
    return out
end

function F.children(frame)
    local get = A.field(frame, "GetChildren")
    if not callable(get) then return {} end
    local ok, list = pcall(function() return { get(frame) } end)
    return ok and list or {}
end

-- A look through the shown frames of `stack` and their children, last first, spread over rendered
-- frames by F.advance. `visit` gets each bag item button and may ask `need` - 1 more questions. It
-- returns true to skip the rest under the same frame of `stack`, or "under" to look inside the
-- button too.
function F.walk(stack, need, visit)
    return { stack = stack, n = #stack, top = #stack, looks = 0, need = need, visit = visit,
        stock = F.stock() }
end

function F.advance(walk)
    local stack = walk.stack
    while walk.n > 0 and walk.looks < F.REACH do
        if not F.room(walk.need) then return false end
        local frame = stack[walk.n]
        stack[walk.n] = nil
        walk.n, walk.looks = walk.n - 1, walk.looks + 1
        walk.top = min(walk.top, walk.n)
        if not F.barred(frame) and not walk.stock[frame] and A.read(frame, "IsVisible") == true then
            local met = not F.isSlot(frame) and "under" or walk.visit(frame)
            if met == "under" then
                for _, child in ipairs(F.children(frame)) do
                    walk.n = walk.n + 1
                    stack[walk.n] = child
                end
            elseif met then
                for i = walk.n, walk.top + 1, -1 do stack[i] = nil end
                walk.n = walk.top
            end
        end
    end
    return true
end

-- ── A slot and its picture ──────────────────────────────────────────────────

function F.carried(bag)
    if F.bags == nil then
        F.bags = {}
        local containers = BBB.Containers
        local ok, list = false, nil
        if type(containers) == "table" and callable(containers.carriedBags) then
            ok, list = pcall(containers.carriedBags)
        end
        for _, carried in ipairs(ok and type(list) == "table" and list or {}) do F.bags[carried] = true end
    end
    return F.bags[bag] == true
end

function F.slotOf(button)
    local bag, slot = A.slot(A.read(button, "GetBagID"), A.read(button, "GetID"))
    if bag == nil or slot > F.MAX_SLOT or not F.carried(bag) then return nil end
    return bag, slot
end

function F.picture(bag, slot)
    local held = F.pictures[bag]
    if held == nil then
        held = {}
        F.pictures[bag] = held
    end
    if held[slot] == nil then
        local read = A.field(rawget(_G, "C_Container"), "GetContainerItemInfo")
        local ok, info = false, nil
        if callable(read) then ok, info = pcall(read, bag, slot) end
        held[slot] = ok and number(BBB.PlainValue(A.field(info, "iconFileID"))) or false
    end
    return held[slot]
end

-- Another character's view has the same slot numbers but other pictures, which is how this tells
-- them apart. nil for an empty slot, and for a button with no picture: it is not painted yet, or
-- another button in it or beside it draws the stack.
function F.shows(button, bag, slot)
    local picture = F.picture(bag, slot)
    if not picture then return nil end
    local icon = A.read(button, "GetItemButtonIconTexture")
    local shown = number(A.read(icon, "GetTextureFileID")) or tonumber(A.read(icon, "GetTexture"))
    -- The client documents the file id as never nil, so a texture with no file answers 0.
    if shown == nil or shown == 0 then return nil end
    return shown == picture
end

-- A search fades the picture or lays one of the game's two overlays over it, and neither reaches a
-- frame of ours on the button.
function F.strength(button)
    local alpha = number(A.read(A.read(button, "GetItemButtonIconTexture"), "GetAlpha")) or 1
    for _, key in ipairs(F.OVERLAYS) do
        if A.read(A.field(button, key), "IsShown") == true then alpha = min(alpha, F.DIMMED) end
    end
    return max(0, min(1, alpha))
end

-- ── A window ────────────────────────────────────────────────────────────────

-- A frame's width and height in the screen's units, or nil.
function F.size(frame)
    local width, height = number(A.read(frame, "GetWidth")), number(A.read(frame, "GetHeight"))
    local own = number(A.read(frame, "GetEffectiveScale"))
    local base = number(A.read(rawget(_G, "UIParent"), "GetEffectiveScale"))
    if not width or not height or not own or not base or own <= 0 or base <= 0 then return nil end
    return width * own / base, height * own / base
end

function F.clips(frame)
    return A.read(frame, "DoesClipChildren") == true or A.read(frame, "GetObjectType") == "ScrollFrame"
end

-- The window a slot hangs in: the largest frame over it that is neither the screen nor a UI suite's
-- screen-sized frame. The smallest frame that holds every slot will not do: it can be the inside of
-- a scroll area, without the title and taller than its window. A window as high as the screen
-- counts only when nothing smaller holds the slot. nil for the game's own bags.
function F.rootOf(button)
    local screenWidth, screenHeight = F.size(rawget(_G, "UIParent"))
    local wide, tall = F.size(button)
    if not screenWidth or not wide then return nil end
    local root, screen, stock = nil, nil, F.stock()
    local up = A.read(button, "GetParent")
    for _ = 1, F.PARENTS do
        if up == nil or up == rawget(_G, "UIParent") or up == rawget(_G, "WorldFrame")
            or F.barred(up) then
            break
        end
        if stock[up] then return nil end
        if F.clips(up) then screen = nil end
        local width, height = F.size(up)
        if width then
            local whole = width >= F.TALL * screenWidth
            if height >= F.TALL * screenHeight and width >= F.WIDE * screenWidth
                and (whole or height > screenHeight - 1) then
                screen = not whole and screen ~= false and up or false
            elseif screen == nil and width >= wide and height >= tall then
                root = up
            end
        end
        up = A.read(up, "GetParent")
    end
    return root or screen or nil
end
A.rootOf = F.rootOf

function F.features(body)
    for _, id in ipairs(A.order) do
        if not A.any("keeps", id) then body(id, A.features[id]) end
    end
end

function F.wanted()
    local any = false
    F.features(function(_, spec)
        local ok, yes = true, true
        if callable(spec.wanted) then ok, yes = pcall(spec.wanted) end
        any = any or (ok and yes == true)
    end)
    return any
end

function F.record(root)
    local record = F.roots[root]
    if record == nil then
        -- `size`: slots in the last look. `live`: they were this character's. `counts`: it is a bag
        -- window (F.settle). `hides`: it was seen to hide itself. `page`: the part that hides as
        -- the bags shut, where the window itself stays (F.page).
        record = { root = root, buttons = {}, code = {}, n = 0, size = 0, counts = false, live = false,
            wearing = {}, turn = 0, look = 0 }
        F.roots[root] = record
    end
    return record
end

function F.visible(record) return A.read(record.page or record.root, "IsVisible") == true end

-- A window can stay on screen when the bags in it shut, as a UI suite's frame or one of several
-- pages. When a look meets no slot, the largest hidden frame over an earlier slot becomes the page
-- to watch; one that stays hidden while slots show elsewhere is dropped.
function F.page(record)
    if record.met then
        if not F.visible(record) then record.page = nil end
        return
    end
    local page, up = nil, record.buttons[1]
    for _ = 1, F.PARENTS do
        up = A.read(up, "GetParent")
        if up == nil or F.barred(up) then return end
        if up == record.root then
            record.page = page or record.page
            return
        end
        if A.read(up, "IsShown") == false then page = up end
    end
end

-- `code` is (bag * 1000 + slot) * 100 plus the picture's strength in twentieths, or 0 for no
-- carried stack. Returns "under" for a button with no picture of its own, so that F.walk looks
-- inside it.
function F.note(record, button)
    F.known[button], record.met = record, true
    if A.claimed[button] then
        record.slots = record.slots + 1
        return
    end
    local bag, slot = F.slotOf(button)
    if bag == nil then return end
    local shows, code = F.shows(button, bag, slot), 0
    local bare = shows == nil and F.picture(bag, slot) ~= false
    if not bare then record.slots = record.slots + 1 end
    if shows == true then
        record.agree = record.agree + 1
        code = (bag * 1000 + slot) * 100 + floor(F.strength(button) * 20 + 0.5)
    elseif shows == false then
        record.differ = record.differ + 1
    end
    record.n = record.n + 1
    record.buttons[record.n], record.code[record.n] = button, code
    -- The last look did not count it, so its slot may hold another stack by now.
    if F.counted[button] ~= record.look - 1 then F.drawn[button] = nil end
    F.counted[button] = record.look
    return bare and "under" or nil
end

-- Compares pictures, because some addons show one button for many stacks. This lets the window of a
-- character with few goods count as a bag window.
function F.showsAll(record)
    local numSlots, shown, any = A.field(BBB.Containers, "numSlots"), {}, false
    for i = 1, record.n do
        local index = floor(record.code[i] / 100)
        if index > 0 then shown[F.picture(floor(index / 1000), index % 1000)] = true end
    end
    F.carried(0)
    for bag in pairs(F.bags) do
        local ok, slots = pcall(numSlots, bag)
        for slot = 1, min(ok and number(BBB.PlainValue(slots)) or 0, F.MAX_SLOT) do
            local picture = F.picture(bag, slot)
            if picture and not shown[picture] then return false end
            any = any or picture ~= false
        end
    end
    return any
end

function F.anchorOf(button)
    local width, height = number(A.read(button, "GetWidth")), number(A.read(button, "GetHeight"))
    if not width or not height or width <= height * F.ROW then return button end
    return A.read(button, "GetItemButtonIconTexture") or button
end

function F.rect(region)
    local get = A.field(region, "GetRect")
    if not callable(get) then return nil end
    local ok, left, bottom, width, height = pcall(get, region)
    if not ok then return nil end
    left, bottom = number(BBB.PlainValue(left)), number(BBB.PlainValue(bottom))
    width, height = number(BBB.PlainValue(width)), number(BBB.PlainValue(height))
    if not left or not bottom or not width or not height then return nil end
    return { left, bottom, width, height }
end

-- The room between two neighbours in a row or a column, 0 where they touch; nil for no neighbours.
function F.between(a, b)
    local across, size
    if math.abs(a[2] - b[2]) < 0.5 then
        across, size = max(b[1] - a[1] - a[3], a[1] - b[1] - b[3]), a[3]
    elseif math.abs(a[1] - b[1]) < 0.5 then
        across, size = max(b[2] - a[2] - a[4], a[2] - b[2] - b[4]), a[4]
    end
    if across == nil or across <= -1 or across >= size then return nil end
    return max(0, across)
end

-- The gap the window leaves between slots: the least beside any of the first few, twice the room a
-- list row leaves round its picture, or twice what a clipping frame leaves at its sides.
function F.measure(record)
    local rects, gap = {}, nil
    local function least(value) gap = gap and min(gap, value) or value end
    for i = 1, min(record.n, F.PAIRS) do
        local button = record.buttons[i]
        local anchor = F.anchorOf(button)
        local rect = F.rect(anchor)
        if rect then
            local row = anchor ~= button and F.rect(button) or nil
            if row then
                least(2 * max(0, min(rect[1] - row[1], rect[2] - row[2],
                    row[1] + row[3] - rect[1] - rect[3], row[2] + row[4] - rect[2] - rect[4])))
            end
            for _, other in ipairs(rects) do
                local between = F.between(rect, other)
                if between then least(between) end
            end
            rects[#rects + 1] = rect
        end
    end
    local up = record.buttons[1]
    for _ = 1, F.PARENTS do
        up = A.read(up, "GetParent")
        if up == nil or F.barred(up) then break end
        if F.clips(up) then
            local clip = F.rect(up)
            for _, rect in ipairs(clip and rects or {}) do
                local side = min(rect[1] - clip[1], clip[1] + clip[3] - rect[1] - rect[3])
                if side > -1 then least(2 * max(0, side)) end
            end
            break
        end
        if up == record.root then break end
    end
    return gap
end

-- `index` is bag * 1000 + slot, or 0 to take our art down.
function F.draw(button, index, strength, anchor)
    local bag, slot = floor(index / 1000), index % 1000
    F.worn[button] = nil
    F.features(function(id, spec)
        local frame = A.framesOf(id, "found")[button]
        if index == 0 then
            if frame then A.hide(id, frame) end
            return
        end
        A.draw(id, button, button, anchor, bag, slot, "found", button)
        frame = A.framesOf(id, "found")[button]
        if frame and spec.dims then pcall(frame.SetAlpha, frame, strength) end
        if frame and A.read(frame, "IsShown") == true then F.worn[button] = index end
    end)
end

-- The slots are this character's when most show the pictures of what the carried slots hold. When
-- the gap changed, every button we drew on is drawn again: an addon can turn its grid into a list
-- with the bags open.
function F.settle(record)
    record.live, record.size = record.agree > record.differ, record.n
    record.counts = record.counts or record.live and (record.slots >= F.SLOTS or F.showsAll(record))
    local on, wearing, moved = record.live and record.counts and F.wanted(), 0, false
    if on then
        local gap, was = F.measure(record), record.gap
        if gap == nil or was == nil then moved = gap ~= was else moved = math.abs(gap - was) > 0.05 end
        if moved then record.gap = gap end
    end
    for i = 1, record.n do
        local button = record.buttons[i]
        local code = on and record.code[i] or 0
        local again = F.drawn[button] ~= code or F.drawnAt[button] ~= F.fresh
        if not again and F.worn[button] ~= nil then again = moved or F.round[button] ~= F.anchorOf(button) end
        if again then
            -- A look can take several rendered frames, so this button may have been given another
            -- slot since.
            if code > 0 then
                local bag, slot = F.slotOf(button)
                if bag == nil or bag * 1000 + slot ~= floor(code / 100) or not F.shows(button, bag, slot) then
                    code, record.again = 0, true
                end
            end
            local anchor = code > 0 and F.anchorOf(button) or nil
            F.drawn[button], F.drawnAt[button], F.round[button] = code, F.fresh, anchor
            F.draw(button, floor(code / 100), code % 100 / 20, anchor)
        end
        if F.worn[button] ~= nil then
            wearing = wearing + 1
            record.wearing[wearing] = button
        end
    end
    for i = #record.wearing, wearing + 1, -1 do record.wearing[i] = nil end
end

-- Takes our art off buttons this look did not count: one may come back for another stack.
function F.strip(record)
    for i = 1, #record.wearing do
        local button = record.wearing[i]
        if F.counted[button] ~= record.look then
            F.drawn[button] = nil
            F.draw(button, 0)
        end
    end
end

-- Takes our art off a button that now names another slot or shows another picture. A few are asked
-- by turns, but scrolling a list changes them all, so one that moved has the rest asked at once.
function F.check(record)
    local list, moved = record.wearing, false
    local left = min(#list, F.WORN)
    while left > 0 and F.room(1) do
        left, record.turn = left - 1, record.turn % #list + 1
        local button = list[record.turn]
        local index = F.worn[button]
        if index ~= nil then
            local bag, slot
            if not F.barred(button) then bag, slot = F.slotOf(button) end
            if bag == nil or bag * 1000 + slot ~= index or not F.shows(button, bag, slot) then
                F.drawn[button] = nil
                F.draw(button, 0)
                if not moved then moved, left = true, #list end
            end
        end
    end
    return moved
end

function F.follow(record)
    local now = F.now()
    if now == nil then return end
    if F.check(record) then record.nextAt, record.again = nil, true end
    if record.walk == nil then
        if record.nextAt ~= nil and now < record.nextAt then return end
        record.n, record.agree, record.differ, record.again = 0, 0, 0, false
        record.look, record.slots, record.met = record.look + 1, 0, false
        record.walk = F.walk({ record.root }, 1, function(button) return F.note(record, button) end)
    end
    -- F.measure climbs from a slot to the window, up to `PARENTS` frames.
    if not F.advance(record.walk) or not F.room(F.PARENTS) then return end
    local large = record.walk.looks > F.LOOKS
    record.walk = nil
    F.strip(record)
    F.settle(record)
    F.page(record)
    F.hang(record)
    local found = record.live and record.counts
    record.blank = found and 0 or record.blank + 1
    local late = record.blank >= F.LATE
    record.dear = not record.counts and record.n < F.SLOTS and (large or late)
    -- Stop following: it costs too much for the few slots it holds, its bags are shut, or we have
    -- nothing to draw on it.
    if record.dear or (not record.met and (late and not record.hides or not F.visible(record)))
        or (not F.wanted() and (found or late)) then
        return F.rest(record)
    end
    record.nextAt = not record.again and now + F.PACE or nil
end

-- ── The clockwork ───────────────────────────────────────────────────────────

function F.tick()
    local busy = false
    for _, record in pairs(F.roots) do
        if record.active then
            -- When a page of the window hid, only a look can tell shut bags from a turn to another
            -- page.
            if A.read(record.root, "IsVisible") == true then
                busy = true
                F.follow(record)
            else
                record.hides = record.hides or A.read(record.root, "IsShown") == false
                F.rest(record)
            end
        end
    end
    -- The looks left in this rendered frame go to the search of the screen, until it finds a
    -- window.
    if F.sweep ~= nil then
        busy = true
        if F.advance(F.sweep) or F.done or F.found() then F.sweep = nil end
    end
    if not busy then F.run(false) end
end

function F.heard(event, bag)
    if event == "BAG_UPDATE" then
        bag = BBB.PlainValue(bag)
        if bag ~= nil then F.pictures[bag] = nil else F.pictures = {} end
    end
    for _, record in pairs(F.roots) do record.nextAt, record.again = nil, true end
end

-- Hears rendered frames and bag events only while there is a window to follow or a screen to
-- search.
function F.run(on)
    if F.running == on then return end
    if F.driver == nil then
        local create = rawget(_G, "CreateFrame")
        local ok, frame = false, nil
        if callable(create) then ok, frame = pcall(create, "Frame") end
        F.driver = ok and type(frame) == "table" and callable(frame.SetScript) and frame or false
        if F.driver then
            pcall(F.driver.SetScript, F.driver, "OnEvent", function(_, ...) pcall(F.heard, ...) end)
        end
    end
    if not F.driver then return end
    F.running = on
    for _, event in ipairs(F.EVENTS) do
        local method = on and F.driver.RegisterEvent or F.driver.UnregisterEvent
        if callable(method) then pcall(method, F.driver, event) end
    end
    pcall(F.driver.SetScript, F.driver, "OnUpdate", on and function() pcall(F.tick) end or nil)
end

function F.rest(record) record.active, record.walk = false, nil end

-- A frame of ours inside their window hears it open, so theirs needs no hook. It is one unit large
-- and ignored by layout, so it cannot resize the window. It is made and moved only out of combat;
-- the end of a fight tries again.
function F.hang(record)
    local home = record.page or record.root
    if record.hub == false or record.home == home or not A.calm() then return end
    record.home = home
    local hub = record.hub
    if hub == nil then
        record.hub = false
        local create = rawget(_G, "CreateFrame")
        if not callable(create) then return end
        local ok, made = pcall(create, "Frame", nil, home)
        if not ok or type(made) ~= "table" then return end
        hub, record.hub = made, made
        hub.ignoreInLayout = true
        pcall(hub.SetSize, hub, 1, 1)
        pcall(hub.SetScript, hub, "OnShow", function() pcall(F.opened, record) end)
        pcall(hub.SetScript, hub, "OnHide", function() record.nextAt, record.again = nil, true end)
    else
        pcall(hub.SetParent, hub, home)
        pcall(hub.ClearAllPoints, hub)
    end
    pcall(hub.SetPoint, hub, "CENTER", home, "CENTER", 0, 0)
end

function F.wake(record)
    if record.dear then return end
    F.hang(record)
    if not record.active then F.pictures, record.blank = {}, 0 end
    record.active, record.nextAt, record.again = true, nil, true
    F.run(true)
end

-- Every button is drawn again: what stands on them was judged before the window shut.
function F.opened(record)
    record.dear = false
    F.fresh = F.fresh + 1
    F.wake(record)
    A.opened("found")
end

-- ── Finding ─────────────────────────────────────────────────────────────────

-- The slot button under the pointer: its window is looked through if it is not known yet, or if it
-- was at rest with no slots.
function F.seen(button)
    F.bags = nil
    local record = F.known[button]
    if record and record.size == 0 and not record.active then return F.wake(record) end
    if type(button) ~= "table" or record ~= nil or A.claimed[button] or F.barred(button)
        or not F.isSlot(button) or F.slotOf(button) == nil then
        return
    end
    local root = F.rootOf(button)
    F.known[button] = root and F.record(root) or false
    if root then
        F.known[button].dear = false
        F.wake(F.known[button])
    end
end

function F.opens(record) return record.counts and record.size > 0 and F.visible(record) end

function F.found()
    for _, record in pairs(F.roots) do
        if record.counts then return true end
    end
    return false
end

-- Looks through the screen, newest frames first, once another addon's bag window came up and none
-- is known. A second window of that addon is found only by the pointer.
function F.search()
    F.done = F.done or F.found()
    if F.done or F.tries >= F.TRIES or F.sweep ~= nil or not A.replaced() then return end
    F.tries = F.tries + 1
    -- F.seen asks the button again and each frame over it.
    F.sweep = F.walk(F.children(rawget(_G, "UIParent")), F.PARENTS + 2, function(button)
        if A.claimed[button] then F.done = true end
        F.seen(button)
        return F.known[button] and true or false
    end)
    F.run(true)
end

-- The game was asked to open its bags.
function F.asked()
    if F.waiting or F.done or F.tries >= F.TRIES then return end
    F.waiting = BBB.ClientAfter(F.WAIT, function()
        F.waiting = false
        pcall(F.search)
        BBB.ClientAfter(F.LATER, function() pcall(F.search) end)
    end) and true or false
end

function F.listen()
    local hook = rawget(_G, "hooksecurefunc")
    if F.listening or not callable(hook) then return end
    F.listening = true
    for _, name in ipairs(F.OPENERS) do
        if callable(rawget(_G, name)) then pcall(hook, name, function() pcall(F.asked) end) end
    end
end

-- ── What BagAddons.lua asks ─────────────────────────────────────────────────

A.found = {
    seen = F.seen,
    slotOf = function(button)
        local record = F.known[button]
        if not record or not record.live then return nil end
        local bag, slot = F.slotOf(button)
        if bag == nil or not F.shows(button, bag, slot) then return nil end
        return bag, slot
    end,
    gapOf = function(button)
        local record = F.known[button]
        return record and record.gap or nil
    end,
    reached = function(id) return F.found() and not A.any("keeps", id) end,
    -- A window can go to rest because nothing of ours was wanted on it, so `live` says nothing sure
    -- about one at rest, and it counts as this character's.
    shown = function()
        for _, record in pairs(F.roots) do
            if (record.live or not record.active) and F.opens(record) then return true end
        end
        return false
    end,
    windows = function()
        local out = {}
        for root, record in pairs(F.roots) do
            if F.opens(record) then out[#out + 1] = root end
        end
        return out
    end,
    -- Draws every button again at the next look through each open window.
    renew = function()
        F.fresh = F.fresh + 1
        for _, record in pairs(F.roots) do
            if F.visible(record) then F.wake(record) end
        end
    end,
}
A.ADAPTERS[#A.ADAPTERS + 1] = "found"

do
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        pcall(frame.SetScript, frame, "OnEvent", function(_, event)
            if event == "PLAYER_LOGIN" then
                pcall(F.listen)
            else
                -- A window found during a fight has no frame of ours in it yet to hear it open.
                for _, record in pairs(F.roots) do pcall(F.visible(record) and F.wake or F.hang, record) end
            end
        end)
        pcall(frame.RegisterEvent, frame, "PLAYER_LOGIN")
        pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_ENABLED")
    end
end
