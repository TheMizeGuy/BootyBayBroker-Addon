-- BagFinder.lua — the ring and the padlock in a bag addon no adapter of BagAddons.lua serves,
-- Retail and WoW Forever (`_Mainline.toc` alone lists it). Its slots are known by the game's own bag
-- item button (ContainerFrameItemButtonTemplate) and nothing else: one that answers the two
-- questions its click asks, GetBagID and GetID, and shows the picture of the stack in the carried
-- slot they name. A window is found by the first slot under the pointer (ItemLockReach.lua tells),
-- or by one look through the screen after the bag key opened another addon's window. One that held
-- F.SLOTS slots, or a button for every kind of thing carried, is a bag window: remembered for the
-- session, and followed while the bags show in it. A panel with less in it is let go.
--
-- A frame is asked whether it is forbidden before anything else, and nothing more where it is or
-- will not say. What one rendered frame may ask is bounded, and with the bags shut nothing runs.
-- Nothing is written or hooked onto a frame of theirs. Not a price surface.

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
    -- Frames looked at in one rendered frame; a hover's climb to a window not known yet (PARENTS
    -- more) may come on top.
    LOOKS = 100,
    -- The most frames one look through takes in all, and how many of a window's buttons that wear
    -- something of ours are asked again in one rendered frame, by turns, until one of them moved.
    REACH = 6000, WORN = 12,
    -- Seconds from the bag key to the look through the screen, and to a second one for a window
    -- still being built; how many of them a session makes where none finds a window.
    WAIT = 0.1, LATER = 1, TRIES = 6,
    -- Seconds between two looks through a window that shows, and how many of them wait for an addon
    -- that fills its window or paints its pictures late.
    PACE = 0.2, LATE = 10,
    PARENTS = 12,
    -- A frame with this share of the screen's height and this share of its width can be a UI suite's
    -- own screen, not a window.
    TALL = 0.9, WIDE = 0.45,
    -- Fewer slots are no bag window (a button for one item) but where they show every kind of thing
    -- carried: one that never held more rests until it opens again or another slot is met in it, at
    -- once where a look takes more than LOOKS frames.
    SLOTS = 5,
    -- A button this much wider than high is a list row: what we draw goes round its picture.
    ROW = 1.5,
    -- What the game's overlay leaves of a button a search ruled out.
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

-- Whether `n` more frames may be looked at in this rendered frame.
function F.room(n)
    local now = F.now()
    if now == nil then return false end
    if now ~= F.at then F.at, F.spent, F.bags = now, 0, nil end
    return F.spent + n <= F.LOOKS
end

-- Whether nothing more may be asked of `frame`: the first question of any.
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

-- A look through the shown frames of `stack` and under them, the last first, which F.advance takes
-- up again each rendered frame until it is done. `visit` is told each of the game's bag item
-- buttons, asks up to `need` - 1 more questions, and answers true to pass over what is left under
-- the same frame of `stack`, "under" to have what hangs in that button looked at too.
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

-- The carried slot a button names, or nil.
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

-- Whether the button shows the picture of the stack in the slot it names: another character's view
-- carries the same slot numbers and other pictures. nil for an empty slot, and for a button that
-- shows none: it is not painted yet, or a second one in it or beside it draws the stack.
function F.shows(button, bag, slot)
    local picture = F.picture(bag, slot)
    if not picture then return nil end
    local icon = A.read(button, "GetItemButtonIconTexture")
    local shown = number(A.read(icon, "GetTextureFileID")) or tonumber(A.read(icon, "GetTexture"))
    -- The game's own documents have the id never nil, so no file is a 0.
    if shown == nil or shown == 0 then return nil end
    return shown == picture
end

-- How strongly the button's picture is drawn: a search fades the picture, or lays one of the game's
-- two overlays over it, and neither reaches a frame hung in the button.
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

-- Whether the frame shows only what lies inside it, as a scroll area does.
function F.clips(frame)
    return A.read(frame, "DoesClipChildren") == true or A.read(frame, "GetObjectType") == "ScrollFrame"
end

-- The window a slot hangs in: the largest frame over it that is neither the screen nor a suite's own
-- frame, which is as high as the screen, or nearly as high and nearly as wide. The smallest that
-- holds every slot can be the inside of a scroll area, taller than its window and without the
-- title, and is no screen however long its list. Where nothing smaller holds the slot, a window as
-- high as the screen is one, short of its whole width. nil where there is none, and for the game's
-- own.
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

-- Each feature the finder draws: not one another adapter keeps to itself.
function F.features(body)
    for _, id in ipairs(A.order) do
        if not A.any("keeps", id) then body(id, A.features[id]) end
    end
end

-- Whether any of them would draw: the ring's box is ticked, or a stack is locked.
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
        -- `size` the slots of the last look, `live` whether they were this character's, `counts`
        -- whether it is a bag window (F.settle), `hides` whether it was seen to hide itself, `page` what
        -- of it hides as the bags shut where it does not (F.page).
        record = { root = root, buttons = {}, code = {}, n = 0, size = 0, counts = false, live = false,
            wearing = {}, turn = 0, look = 0 }
        F.roots[root] = record
    end
    return record
end

-- Whether the bags show in it, as far as is known.
function F.visible(record) return A.read(record.page or record.root, "IsVisible") == true end

-- A look that met no slot: the window can stay on the screen as the bags in it shut, being a suite's
-- frame or one of several pages. What hid then, the largest frame over a slot of the look before, is
-- what shows as they open again; one that stays hidden while slots show elsewhere is not.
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

-- One slot of the window as it stands: what it names and how strongly it shows that, as one number,
-- 0 where it shows no carried stack. "under" where it shows no picture of its own (F.walk).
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
    -- One the look before did not count is drawn anew: its slot may hold another stack since.
    if F.counted[button] ~= record.look - 1 then F.drawn[button] = nil end
    F.counted[button] = record.look
    return bare and "under" or nil
end

-- Whether the slots of this look show every kind of thing carried, by its picture: all the window of
-- an addon that stands one button for many stacks has for a character with few goods.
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

-- What our art goes round: the button, or a list row's picture.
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

-- The gap the window lays between its slots: the least beside any of the first few, twice the room
-- a list row leaves round its picture, and twice what a clipping frame leaves at its sides; nil
-- where nothing says.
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

-- What we draw on one button, round `anchor`, for the slot `index` names; 0 takes it down.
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

-- A look through the window done. Its slots are this character's where most show the pictures of
-- what the carried slots hold; each button that changed is drawn, and all of them where the room
-- between them did: an addon can turn its grid into a list, or space it anew, with the bags open.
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
            -- A look can take several rendered frames: one dealt anew since is left to the next.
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

-- What wore something of ours and is no slot of this look, put away by its addon or naming no carried
-- slot now, keeps none of it: it may come back for another stack.
function F.strip(record)
    for i = 1, #record.wearing do
        local button = record.wearing[i]
        if F.counted[button] ~= record.look then
            F.drawn[button] = nil
            F.draw(button, 0)
        end
    end
end

-- A button something of ours shows on that names another slot now, or shows another picture, loses
-- it. A few are asked by turns; a list that is scrolled deals them all anew, so one that moved has
-- the rest asked in the same rendered frame. Answers whether any had.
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
    -- F.measure climbs once from the slots to the window.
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
    -- Let go; the bags in it shut, or its slots put away for good; or nothing of ours wanted on it.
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
            -- Where a page of it hid, a look tells bags shut from another page turned to.
            if A.read(record.root, "IsVisible") == true then
                busy = true
                F.follow(record)
            else
                record.hides = record.hides or A.read(record.root, "IsShown") == false
                F.rest(record)
            end
        end
    end
    -- What is left of the rendered frame's looks goes to the look through the screen, until a window
    -- is found.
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

-- Every rendered frame and the bags' events, only while a window that shows is followed or the
-- screen is looked through.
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

-- A frame of ours in their window, or in the page of it that hides, hears the bags show, with no hook
-- on it: one unit large, and of no weight in a window sized by what it holds. Made and moved out of
-- combat, so the end of a fight tries again.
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

-- What stands on its buttons was judged before it shut.
function F.opened(record)
    record.dear = false
    F.fresh = F.fresh + 1
    F.wake(record)
    A.opened("found")
end

-- ── Finding ─────────────────────────────────────────────────────────────────

-- A slot button of another addon's: its window, where it is not known yet, is looked through, and so
-- is one at rest since it held no slot.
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

-- Whether it is a bag window with slots showing in it.
function F.opens(record) return record.counts and record.size > 0 and F.visible(record) end

-- Whether a bag window of this character's was found.
function F.found()
    for _, record in pairs(F.roots) do
        if record.counts then return true end
    end
    return false
end

-- Where another addon's window came up and none is known, the screen is looked through, its newest
-- frames first. A slot an adapter draws on is found already. A second window of one addon's is left
-- to the pointer.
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
    -- A window at rest, nothing of ours wanted as it was last looked through, is not known to be
    -- another character's still.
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
    -- Every button is to be drawn again, at the next look through each window that shows.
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
                -- A window found in the fight has nothing of ours to hear it open yet.
                for _, record in pairs(F.roots) do pcall(F.visible(record) and F.wake or F.hang, record) end
            end
        end)
        pcall(frame.RegisterEvent, frame, "PLAYER_LOGIN")
        pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_ENABLED")
    end
end
