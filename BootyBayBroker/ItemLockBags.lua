-- ItemLockBags.lua: the item lock in Blizzard's own bag windows, on Retail and WoW Forever: the
-- padlocks, the lock mode, and the covers that keep a held stack from being sold or destroyed by a
-- click. ItemLockReach.lua does the same for other addons' bags. Write no key onto a Blizzard
-- frame: that taints the button the player's clicks use items through. Our state for each button
-- stays here in weak-keyed tables.

local _, BBB = ...

local B = {
    -- Left, bottom, right, top (in units from the padlock's bottom-left corner), sublevel, ink, and
    -- whether the part belongs to the shackle.
    PARTS = {
        { 0, 0, 12, 8, 3, "edge" },          -- the body's outline
        { 2, 7, 10, 15, 3, "edge", true },   -- the shackle's outline
        { 1, 1, 11, 7, 4, "fill" },          -- the body
        { 3, 8, 9, 14, 4, "fill", true },    -- the shackle
        { 5, 8, 7, 12, 6, "edge", true },    -- the shackle's opening
        { 5, 2, 7, 5, 6, "edge" },           -- the keyhole
    },
    -- The flash lies over the body and under the keyhole, so the lock still reads while it is lit.
    FLASH = { 1, 1, 11, 7, 5 },
    WIDTH = 12, HEIGHT = 15,
    -- From the button's top-right corner, in units: neither client's item button draws anything
    -- there.
    INSET = 2,
    FLASH_IN = 0.08, FLASH_OUT = 0.35,
    -- Under the pointer in the mode: the alpha of the padlock a click would add, and how far the
    -- shackle lifts on one a click would remove.
    GHOST = 0.45, LIFT = 3,
    -- The mode's button, in units. GAP is its distance left of the search box, clear of the box's
    -- left cap. CLEAR keeps its hit rectangle below the window's portrait button. INSET is used on
    -- the money row. Each GLYPH part is left, bottom, right, top, ink.
    TOGGLE = {
        SIZE = 18, GAP = 7, INSET = 3, WIDTH = 10, HEIGHT = 12, DIM = 0.45,
        CLEAR = { merged = 3, backpack = 1 },
        PULSE = 0.6, PULSE_LOW = 0.25,
        GLYPH = {
            { 0, 0, 10, 6, "body" },    -- the body
            { 1, 6, 3, 11, "body" },    -- the shackle's left bar
            { 7, 6, 9, 11, "body" },    -- its right bar
            { 1, 10, 9, 12, "body" },   -- its top
            { 4, 2, 6, 4, "hole" },     -- the keyhole
        },
    },
    -- The two corners each edge runs between, and the setter for its width.
    PICK_EDGES = {
        { "TOPLEFT", "TOPRIGHT", "SetHeight" }, { "BOTTOMLEFT", "BOTTOMRIGHT", "SetHeight" },
        { "TOPLEFT", "BOTTOMLEFT", "SetWidth" }, { "TOPRIGHT", "BOTTOMRIGHT", "SetWidth" },
    },
    -- The corner each side starts from, and whether it runs along the width or the height.
    SIDES = { { "TOPLEFT", "w" }, { "BOTTOMLEFT", "w" }, { "TOPLEFT", "h" }, { "TOPRIGHT", "h" } },
    FRAMES_DEFAULT = 13, MAX_FRAMES = 32, MAX_BUTTONS = 400, SLOT_CEILING = 400,
    -- How many StaticPopupN frames are looked for; the game makes four.
    MAX_DIALOGS = 16,
    -- While one of these is open a click on a bag item has a meaning of its own, so the mode stands
    -- down.
    MUTING_FRAMES = { "AuctionHouseFrame", "MailFrame", "TradeFrame" },
    MUTING_EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
        "TRADE_SHOW", "TRADE_CLOSED" },
    STYLE_EVENT = "INPUT_DEVICE_INTERFACE_TRANSITION",
    -- What a merchant cover lets through: all but the right button, which sells.
    PASSED = { "LeftButton", "MiddleButton", "Button4", "Button5" },
    -- `Enum.ItemQuality.Poor`, the quality Sell All Junk takes.
    POOR = 0,
    padlocks = setmetatable({}, { __mode = "k" }),  -- button -> its parts, or false
    laid = setmetatable({}, { __mode = "k" }),      -- button -> the ratio and look laid at
    lit = setmetatable({}, { __mode = "k" }),       -- button -> true while its padlock shows
    stamp = setmetatable({}, { __mode = "k" }),     -- button -> the walk that last lit it
    covers = setmetatable({}, { __mode = "k" }),    -- button -> its merchant cover, or false
    accepts = setmetatable({}, { __mode = "k" }),   -- a dialog's accept button -> its cover, or false
    guards = setmetatable({}, { __mode = "k" }),    -- button -> its targeting guard, or false
    picks = setmetatable({}, { __mode = "k" }),     -- button -> its pick cover, or false
    picked = setmetatable({}, { __mode = "k" }),    -- button -> the walk that last showed it
    owners = setmetatable({}, { __mode = "k" }),    -- cover of any kind -> its button
    shownFor = setmetatable({}, { __mode = "k" }),  -- cover of any kind -> { bag, slot, guid }
    passes = setmetatable({}, { __mode = "k" }),    -- cover -> true once the buttons pass
    tried = setmetatable({}, { __mode = "k" }),     -- cover -> the chance its pass was asked at
    hooked = setmetatable({}, { __mode = "k" }),    -- frame -> the hooks landed on it
    toggles = setmetatable({}, { __mode = "k" }),   -- bag window -> the mode's button, or false
    art = setmetatable({}, { __mode = "k" }),       -- the mode's button -> its plate and glyph
    anchored = setmetatable({}, { __mode = "k" }),  -- the mode's button -> the frame it is laid on
    hovered = setmetatable({}, { __mode = "k" }),   -- the mode's button -> true under the pointer
    pressed = setmetatable({}, { __mode = "k" }),   -- the mode's button -> true while held down
    at = {},          -- "bag:slot" -> the button lit for it at the last walk
    hookedJunk = {},  -- a junk setter's name -> the function hooked
    walk = 0,
    -- Raised when a merchant opens and when combat ends: a refused pass-through is asked for again
    -- once per value.
    chance = 0,
    pending = false,
    -- `choosing`: the mode is on. `host`: the bag window whose button turned it on, false when none
    -- did, nil while the mode is off.
    choosing = false,
    host = nil,
    -- "readonly" or "cap" after the lock refused, so further clicks do not repeat its chat line.
    refused = nil,
    -- Whether a spring-back waits for the next frame, and its route: "delete" once the delete
    -- question was asked.
    springing = false,
    springRoute = nil,
    -- The client sends PLAYER_REGEN_DISABLED before its lockdown starts and PLAYER_REGEN_ENABLED
    -- after it ends.
    fighting = false,
    -- Read at the last walk. `style` is "mouse", "gamepad" or "unknown"; `targeted` means a
    -- destroying spell waits for an item.
    style = "mouse",
    coverNow = false,
    targeted = false,
    -- A walk already ran in this frame, so Blizzard's paint pass repaints only its own window.
    walked = false,
    -- The slot the item on the cursor came from: the client names none for part of a split stack.
    source = nil,
    hover = nil,
    -- Ends the button's first-run pulse for the session.
    noticed = false,
    heard = {},
    toggleShown = false,
    -- Whether the cursor held something when last asked; nil until it is, and while the lock is off.
    cursorWas = nil,
    -- The bag and slot the game last asked its sell cursor for.
    asked = nil,
    -- Why the guard stands or not, from `B.targetRead`, for the trace.
    targetWhy = "none",
}

local function callable(value) return type(value) == "function" end

local function whole(value)
    return type(value) == "number" and value == value and value ~= math.huge
        and value ~= -math.huge and value == math.floor(value)
end

local function emptied(list)
    for key in pairs(list) do list[key] = nil end
    return list
end

function B.trace(kind, ...)
    local t = BBB.ItemLockTrace
    if type(t) == "table" and callable(t.note) then pcall(t.note, kind, ...) end
end

function B.traceRect(tag, name, frame)
    local t = BBB.ItemLockTrace
    if type(t) == "table" and callable(t.rect) and frame ~= nil then pcall(t.rect, tag, name, frame) end
end

-- Returns ok and the plain value, or false where the client answered with a secret.
function B.plain(value)
    if type(value) == "nil" then return true, nil end
    local held = BBB.PlainValue(value)
    if held == nil then return false end
    return true, held
end

function B.ask(name, ...)
    local fn = rawget(_G, name)
    if not callable(fn) then return false end
    local ok, value = pcall(fn, ...)
    if not ok then return false end
    return B.plain(value)
end

-- True, false, or nil where it cannot be read.
function B.frameShown(name)
    local frame = rawget(_G, name)
    if type(frame) ~= "table" then return false end
    if not callable(frame.IsShown) then return nil end
    local ok, shown = pcall(frame.IsShown, frame)
    if not ok then return nil end
    local plain, value = B.plain(shown)
    if not plain then return nil end
    return value == true
end

-- A merchant window that cannot be read counts as open, so the covers stay up.
function B.merchantShown() return B.frameShown("MerchantFrame") ~= false end

-- Whether the game says that the player deals with a merchant, or nil where it cannot be read.
-- Another addon may hide his window and keep the session, in which a right click and Sell All Junk
-- still sell.
function B.merchantSession()
    local manager, enum = rawget(_G, "C_PlayerInteractionManager"), rawget(_G, "Enum")
    local kinds = type(enum) == "table" and enum.PlayerInteractionType or nil
    if type(manager) ~= "table" or not callable(manager.IsInteractingWithNpcOfType)
        or type(kinds) ~= "table" or type(kinds.Merchant) == "nil" then
        return false
    end
    local ok, dealing = pcall(manager.IsInteractingWithNpcOfType, kinds.Merchant)
    local plain, value = false, nil
    if ok then plain, value = B.plain(dealing) end
    if not plain then return nil end
    return value == true
end

-- Whether a click may sell. Behind a window plainly shut a session in doubt counts as none, or a
-- locked item could be used nowhere.
function B.merchantOpen() return B.merchantShown() or B.merchantSession() == true end

function B.held(bag, slot)
    local containers = BBB.Containers
    return type(containers) == "table" and callable(containers.playerHeld)
        and containers.playerHeld(bag, slot) == true
end

-- For drawing only, so a failed read shows no padlock. The covers ask `B.held`, which fails closed.
function B.own(bag, slot)
    local lock = BBB.ItemLock
    if type(lock) ~= "table" or not callable(lock.own) then return false end
    local ok, own = pcall(lock.own, bag, slot)
    return ok and own == true
end

-- Whether the lock is moving stacks back itself. A failed read counts as no, so the spring-back
-- still runs.
function B.returning()
    local lock = BBB.ItemLock
    if type(lock) ~= "table" or not callable(lock.returning) then return false end
    local ok, busy = pcall(lock.returning)
    return ok and busy == true
end

-- "unknown" where the read failed or was secret; a client without input styles is a mouse client.
function B.styleRead()
    local style = rawget(_G, "C_InputInterfaceStyle")
    local enum = rawget(_G, "Enum")
    local kinds = type(enum) == "table" and enum.InputDeviceInterfaceType or nil
    if type(style) ~= "table" or not callable(style.GetCurrentStyle) or type(kinds) ~= "table"
        or type(kinds.Gamepad) == "nil" then
        return "mouse"
    end
    local ok, current = pcall(style.GetCurrentStyle)
    if not ok then return "unknown" end
    local plain, value = B.plain(current)
    if not plain then return "unknown" end
    return value == kinds.Gamepad and "gamepad" or "mouse"
end

function B.slotOf(button)
    if type(button) ~= "table" or not callable(button.GetBagID) or not callable(button.GetID) then
        return nil
    end
    local okBag, bag = pcall(button.GetBagID, button)
    local okSlot, slot = pcall(button.GetID, button)
    if not okBag or not okSlot then return nil end
    local plainBag, b = B.plain(bag)
    local plainSlot, s = B.plain(slot)
    if not plainBag or not plainSlot or not whole(b) or not whole(s) or s < 1
        or s > B.SLOT_CEILING then
        return nil
    end
    return b, s
end

-- The keyring and the bank's bags are not carried, and the lock never holds a stack there.
function B.carried(bag)
    local containers = BBB.Containers
    if type(containers) ~= "table" or not callable(containers.carriedBags) then return false end
    local ok, list = pcall(containers.carriedBags)
    if not ok or type(list) ~= "table" then return false end
    for _, carried in ipairs(list) do
        if carried == bag then return true end
    end
    return false
end

function B.sound(key)
    local ui = BBB.UI
    if type(ui) == "table" and callable(ui.Sound) then pcall(ui.Sound, key) end
end

function B.call(name, ...)
    local fn = rawget(_G, name)
    if callable(fn) then pcall(fn, ...) end
end

-- ── The button and the mode ────────────────────────────────────────────────

-- A window that cannot be read counts as open.
function B.muted()
    for _, name in ipairs(B.MUTING_FRAMES) do
        if B.frameShown(name) ~= false then return true end
    end
    return false
end

-- Whether the frame, or the button under one of our covers, shows this slot in a Blizzard bag
-- window on screen.
function B.listed(frame, bag, slot)
    local button = B.owners[frame] or frame
    if type(button) ~= "table" then return false end
    local b, s = B.slotOf(button)
    if b == nil or b ~= bag or s ~= slot or not B.carried(bag) then return false end
    for _, window in ipairs(B.frames()) do
        if B.onScreen(window)
            and B.eachButton(window, function(candidate) return candidate == button end) then
            return true
        end
    end
    return false
end

function B.reaches(frame, bag, slot)
    return not B.muted() and B.listed(frame, bag, slot)
end

function B.on()
    local lock = BBB.ItemLock
    if type(lock) ~= "table" or not callable(lock.enabled) then return true end
    local ok, on = pcall(lock.enabled)
    return not ok or on ~= false
end

function B.occupied(bag, slot)
    local api = rawget(_G, "C_Container")
    if type(api) ~= "table" or not callable(api.GetContainerItemInfo) then return false end
    local ok, info = pcall(api.GetContainerItemInfo, bag, slot)
    if not ok then return false end
    local plain, value = B.plain(info)
    return plain and type(value) == "table"
end

function B.offered()
    return B.on() and B.style == "mouse"
end

-- The button is dimmed while this is false and the mode is off.
function B.ready()
    return not B.muted() and B.calm() and not B.cursorBusy()
end

-- A cursor that cannot be read counts as holding something.
function B.cursorBusy()
    local info = rawget(_G, "GetCursorInfo")
    if callable(info) then
        local ok, kind = pcall(info)
        if not ok then return true end
        local plain, value = B.plain(kind)
        return not plain or value ~= nil
    end
    if not callable(rawget(_G, "CursorHasItem")) then return false end
    local ok, has = B.ask("CursorHasItem")
    return not ok or has ~= false
end

function B.moneyRow(window)
    if type(window) ~= "table" then return nil end
    local money = rawget(window, "MoneyFrame")
    if type(money) ~= "table" or not B.visible(window) or not B.visible(money) then return nil end
    return money
end

-- "tool" and the search box, or "money" and the money row, or nil. The client puts its one search
-- box in the backpack or the merged bag.
function B.place(window)
    if type(window) ~= "table" or not B.visible(window) then return nil end
    -- A bag addon can keep Blizzard's window shown but out of sight, where nobody could see the
    -- button.
    if not BBB.OnScreen(window, false) then return nil end
    local box = rawget(_G, "BagItemSearchBox")
    if type(box) == "table" and callable(box.GetParent) and B.visible(box) then
        local ok, parent = pcall(box.GetParent, box)
        if ok and parent == window then return "tool", box end
    end
    local money = B.moneyRow(window)
    if money then return "money", money end
    return nil
end

function B.label(key, fallback)
    local read = BBB.LocaleLabel
    if not callable(read) then return fallback end
    local ok, text = pcall(read, key, fallback)
    return ok and type(text) == "string" and text or fallback
end

function B.tip(button)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" or not callable(tip.SetOwner) or not callable(tip.AddLine)
        or not callable(tip.Show) then
        return
    end
    if not pcall(tip.SetOwner, tip, button, "ANCHOR_TOP") then return end
    if callable(tip.ClearLines) then pcall(tip.ClearLines, tip) end
    local hi = { BBB.PaletteRGB("token", "text.hi", 0.95, 0.94, 0.92) }
    if B.choosing then
        pcall(tip.AddLine, tip, B.label("ITEM_LOCK_MODE_ON",
            "Click items to lock or unlock them. Click here when done."), hi[1], hi[2], hi[3], true)
    else
        local mid = { BBB.PaletteRGB("token", "text.mid", 0.73, 0.71, 0.66) }
        local why
        if not B.calm() then
            why = B.label("ITEM_LOCK_MODE_COMBAT", "Not in combat.")
        elseif B.muted() then
            why = B.label("ITEM_LOCK_MODE_MUTED", "Not with an auction house, mailbox or trade open.")
        elseif B.cursorBusy() then
            why = B.label("ITEM_LOCK_MODE_CURSOR", "Not with something on the cursor.")
        else
            why = B.label("ITEM_LOCK_MODE_HINT", "They keep their slot after Clean Up. A mouse"
                .. " click won't sell them, and the addon never sells, posts or mails them.")
        end
        pcall(tip.AddLine, tip, B.label("ITEM_LOCK_MODE", "Lock items"), hi[1], hi[2], hi[3])
        pcall(tip.AddLine, tip, why, mid[1], mid[2], mid[3], true)
    end
    pcall(tip.Show, tip)
    B.tipOwner = button
end

function B.untip(button)
    if B.tipOwner ~= button then return end
    B.tipOwner = nil
    local tip = rawget(_G, "GameTooltip")
    if type(tip) == "table" and callable(tip.Hide) then pcall(tip.Hide, tip) end
end

function B.holder(parent)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, parent)
    if not ok or type(frame) ~= "table" then return nil end
    if callable(frame.SetAllPoints) then pcall(frame.SetAllPoints, frame, parent) end
    return frame
end

function B.sides(frame, layer, sublevel)
    local list = {}
    for i = 1, 4 do
        local ok, side = pcall(frame.CreateTexture, frame, nil, layer, nil, sublevel)
        if not ok or type(side) ~= "table" or not callable(side.SetColorTexture) then return nil end
        list[i] = side
    end
    return list
end

-- Three nested plain frames lift the button above the money row's coins and rise with the window,
-- without setting a frame level. Each frame is hidden as soon as it is made, so an unfinished one
-- takes no click.
function B.toggleFor(window)
    local made = B.toggles[window]
    if made ~= nil then return made or nil end
    B.toggles[window] = false
    local inner = window
    for _ = 1, 3 do
        inner = B.holder(inner)
        if not inner then return nil end
    end
    local create = rawget(_G, "CreateFrame")
    local ok, button = pcall(create, "Button", nil, inner)
    if not ok or type(button) ~= "table" then return nil end
    pcall(button.Hide, button)
    if not callable(button.SetScript) or not callable(button.CreateTexture) then return nil end
    pcall(button.SetSize, button, B.TOGGLE.SIZE, B.TOGGLE.SIZE)
    local art = { glyph = {} }
    art.plate = B.part(button, 0, "BACKGROUND")
    art.edges = B.sides(button, "BORDER", 0)
    if not art.plate or not art.edges then return nil end
    for i, spec in ipairs(B.TOGGLE.GLYPH) do
        local part = B.part(button, spec[5] == "hole" and 3 or 2)
        if not part then return nil end
        art.glyph[i] = part
    end
    art.ring = B.holder(button)
    art.glow = art.ring and B.sides(art.ring, "OVERLAY", 0)
    if art.glow then
        pcall(art.ring.SetAllPoints, art.ring, button)
        pcall(art.ring.Hide, art.ring)
        art.pulse = B.pulseGroup(art.ring)
    end
    B.art[button] = art
    pcall(button.SetScript, button, "OnClick", function()
        B.noticed = true
        pcall(B.choose, window)
    end)
    pcall(button.SetScript, button, "OnMouseDown", function(self)
        B.pressed[self] = true
        pcall(B.paintToggle, self)
    end)
    pcall(button.SetScript, button, "OnMouseUp", function(self)
        B.pressed[self] = nil
        pcall(B.paintToggle, self)
    end)
    pcall(button.SetScript, button, "OnEnter", function(self)
        B.hovered[self] = true
        B.noticed = true
        pcall(B.paintToggle, self)
        pcall(B.tip, self)
    end)
    pcall(button.SetScript, button, "OnLeave", function(self)
        B.hovered[self], B.pressed[self] = nil, nil
        pcall(B.paintToggle, self)
        pcall(B.untip, self)
    end)
    B.toggles[window] = button
    return button
end

function B.pulseGroup(ring)
    if not callable(ring.CreateAnimationGroup) then return nil end
    local ok, group = pcall(ring.CreateAnimationGroup, ring)
    if not ok or type(group) ~= "table" or not callable(group.CreateAnimation) then return nil end
    if callable(group.SetLooping) then pcall(group.SetLooping, group, "BOUNCE") end
    local made, alpha = pcall(group.CreateAnimation, group, "Alpha")
    if not made or type(alpha) ~= "table" then return nil end
    pcall(alpha.SetFromAlpha, alpha, B.TOGGLE.PULSE_LOW)
    pcall(alpha.SetToAlpha, alpha, 1)
    pcall(alpha.SetDuration, alpha, B.TOGGLE.PULSE)
    return group
end

function B.kindOf(window)
    return window == rawget(_G, "ContainerFrameCombinedBags") and "merged" or "backpack"
end

function B.placeToggle(button, window, kind, anchor)
    if B.anchored[button] == anchor then return end
    pcall(button.ClearAllPoints, button)
    local t = B.TOGGLE
    if kind == "tool" then
        pcall(button.SetPoint, button, "RIGHT", anchor, "LEFT", -t.GAP, 0)
        local clear = t.CLEAR[B.kindOf(window)] or 0
        if callable(button.SetHitRectInsets) then
            -- Keeps the 20-unit target below the portrait while the artwork stays centred on the
            -- search box.
            pcall(button.SetHitRectInsets, button, -1, -1, clear, -2 - clear)
        end
    else
        pcall(button.SetPoint, button, "LEFT", anchor, "LEFT", t.INSET, 0)
        if callable(button.SetHitRectInsets) then
            -- The money row is 13 units high with four free above and three below. Grow left, away
            -- from the coins.
            pcall(button.SetHitRectInsets, button, -2, 0, -1.5, -0.5)
        end
    end
    B.anchored[button] = anchor
    local which = B.kindOf(window)
    B.trace("place", which, kind)
    B.traceRect(which, "window", window)
    B.traceRect(which, "search", rawget(_G, "BagItemSearchBox"))
    B.traceRect(which, "money", rawget(window, "MoneyFrame"))
    B.traceRect(which, "button", button)
    B.traceRect(which, "sort", rawget(_G, "BagItemAutoSortButton"))
end

-- One physical pixel, in the frame's units.
function B.pixel(frame)
    local ratio = B.ratio(frame)
    return math.max(math.floor(ratio + 0.5), 1) / ratio
end

function B.laySides(sides, frame, size)
    local line = B.pixel(frame)
    for i, side in ipairs(B.SIDES) do
        local edge = sides[i]
        pcall(edge.ClearAllPoints, edge)
        pcall(edge.SetPoint, edge, side[1], frame, side[1], 0, 0)
        if side[2] == "w" then
            pcall(edge.SetSize, edge, size, line)
        else
            pcall(edge.SetSize, edge, line, size)
        end
    end
end

-- Snapped to whole physical pixels, and moved one unit right and down while pressed.
function B.layToggle(button, art)
    local ratio = B.ratio(button)
    local down = B.pressed[button] == true
    local key = ratio .. (down and ":down" or "")
    if B.laid[button] == key then return end
    local t = B.TOGGLE
    local function snap(units) return math.floor(units * ratio + 0.5) / ratio end
    local nudge = down and 1 or 0
    local x0, y0 = snap((t.SIZE - t.WIDTH) / 2 + nudge), snap((t.SIZE - t.HEIGHT) / 2 - nudge)
    for i, spec in ipairs(t.GLYPH) do
        local part = art.glyph[i]
        local left, bottom = snap(spec[1]), snap(spec[2])
        pcall(part.ClearAllPoints, part)
        pcall(part.SetPoint, part, "BOTTOMLEFT", button, "BOTTOMLEFT", x0 + left, y0 + bottom)
        pcall(part.SetSize, part, snap(spec[3]) - left, snap(spec[4]) - bottom)
    end
    pcall(art.plate.ClearAllPoints, art.plate)
    pcall(art.plate.SetAllPoints, art.plate, button)
    B.laySides(art.edges, button, t.SIZE)
    if art.glow then B.laySides(art.glow, art.ring, t.SIZE) end
    B.laid[button] = key
end

-- A first hover, a press or any stored lock ends the pulse for the session.
function B.pulsing()
    if B.noticed or B.choosing or not B.ready() then return false end
    if B.lockCount() ~= 0 then
        B.noticed = true
        return false
    end
    return true
end

function B.paintToggle(button)
    local art = B.art[button]
    if not art then return end
    B.layToggle(button, art)
    local accent = { BBB.PaletteRGB("token", "accent", 0.91, 0.69, 0.29) }
    local ready = B.ready()
    local hot = B.hovered[button] and ready and not B.choosing
    local plate, edge, ink, hole
    if B.choosing then
        plate, edge = accent, { BBB.PaletteRGB("token", "accent.dim", 0.66, 0.49, 0.18) }
        ink = { BBB.PaletteRGB("token", "accent.text", 0.10, 0.08, 0.04) }
        hole = accent
    else
        plate = { BBB.PaletteRGB("token", "bg.card", 0.16, 0.18, 0.20) }
        edge = hot and accent or { BBB.PaletteRGB("token", "line.control", 0.48, 0.50, 0.54) }
        if hot then
            ink = { accent[1] + (1 - accent[1]) * 0.4, accent[2] + (1 - accent[2]) * 0.4,
                accent[3] + (1 - accent[3]) * 0.4 }
        else
            ink = accent
        end
        hole = plate
    end
    pcall(art.plate.SetColorTexture, art.plate, plate[1], plate[2], plate[3], 1)
    pcall(art.plate.Show, art.plate)
    for _, side in ipairs(art.edges) do
        pcall(side.SetColorTexture, side, edge[1], edge[2], edge[3], 1)
        pcall(side.Show, side)
    end
    for i, spec in ipairs(B.TOGGLE.GLYPH) do
        local tone = spec[5] == "hole" and hole or ink
        local part = art.glyph[i]
        pcall(part.SetColorTexture, part, tone[1], tone[2], tone[3], 1)
        pcall(part.Show, part)
    end
    if callable(button.SetAlpha) then
        pcall(button.SetAlpha, button, (ready or B.choosing) and 1 or B.TOGGLE.DIM)
    end
    if art.glow then
        local pulse = B.pulsing()
        for _, side in ipairs(art.glow) do
            pcall(side.SetColorTexture, side, accent[1], accent[2], accent[3], 1)
            pcall(side.Show, side)
        end
        pcall(pulse and art.ring.Show or art.ring.Hide, art.ring)
        local group = art.pulse
        if group then
            local read, playing = false, nil
            if callable(group.IsPlaying) then read, playing = pcall(group.IsPlaying, group) end
            playing = read and BBB.PlainValue(playing) == true
            if pulse and not playing and callable(group.Play) then
                pcall(group.Play, group)
            elseif not pulse and callable(group.Stop) then
                pcall(group.Stop, group)
            end
        end
    end
end

function B.paintToggles(offered)
    local shown = {}
    if offered then
        for _, window in ipairs(B.frames()) do
            local kind, anchor = B.place(window)
            local button = kind and B.toggleFor(window) or nil
            if button then
                B.placeToggle(button, window, kind, anchor)
                B.paintToggle(button)
                pcall(button.Show, button)
                shown[button] = true
            end
        end
    end
    for _, button in pairs(B.toggles) do
        if button and not shown[button] then
            B.hovered[button], B.pressed[button] = nil, nil
            B.untip(button)
            pcall(button.Hide, button)
        end
    end
    local any = next(shown) ~= nil
    if any ~= B.toggleShown then
        B.toggleShown = any
        B.told("button")
    end
end

-- `keep` leaves the pick covers up after a failed walk, which could not cover the held stacks under
-- them.
function B.quit(why, keep)
    local was = B.choosing
    B.choosing, B.host, B.refused = false, nil, nil
    B.hover = nil
    if not keep then
        for _, pick in pairs(B.picks) do
            if pick then pcall(pick.Hide, pick) end
        end
    end
    for _, button in pairs(B.toggles) do
        if button then
            pcall(B.paintToggle, button)
            if B.tipOwner == button then pcall(B.tip, button) end
        end
    end
    if was then
        B.sound("checkOff")
        B.trace("mode", "off", why or "press")
    end
    B.rewatch()
    if was then B.told("mode") end
end

-- Tells ItemLockReach.lua: "mode" when the mode turns on or off, "button" when the mode's button
-- appears or goes, "lock" when a lock changes, "cursor" when the cursor fills or empties.
function B.told(what)
    for _, fn in ipairs(B.heard) do pcall(fn, what) end
end

-- Whether the mode may start turns with the cursor filling or emptying. CURSOR_CHANGED also comes
-- with every hover, and may not come when the cursor is cleared, so a full one is watched.
function B.cursorTurned()
    local busy = B.cursorBusy()
    if busy == B.cursorWas then return end
    B.cursorWas = busy
    B.rewatch()
    for _, button in pairs(B.toggles) do
        if button and B.visible(button) then
            pcall(B.paintToggle, button)
            if B.tipOwner == button then pcall(B.tip, button) end
        end
    end
    B.told("cursor")
end

function B.buttonShown()
    for window, button in pairs(B.toggles) do
        if button and B.visible(button) and BBB.OnScreen(window, false) then return true end
    end
    return false
end

function B.stop(why)
    B.quit(why)
    B.run()
end

function B.may()
    return B.on() and B.styleRead() == "mouse" and B.ready()
end

-- `host` is the bag window whose button turned the mode on; with false, no window's close ends it.
function B.begin(host, why)
    B.choosing, B.host, B.refused = true, host, nil
    B.hostGone = nil
    B.sound("checkOn")
    B.trace("mode", "on", why)
    B.run()
    B.rewatch()
    B.told("mode")
end

function B.choose(window)
    if B.choosing then
        B.stop("press")
    elseif B.may() and B.place(window) ~= nil then
        B.begin(window, "press")
    end
    local button = B.toggles[window]
    if button and B.tipOwner == button then B.tip(button) end
end

-- Takes both mouse buttons and lets the hover through to the button under it.
function B.pick(button)
    local pick = B.picks[button]
    if pick ~= nil then return pick or nil end
    B.picks[button] = false
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, button)
    if not ok or type(frame) ~= "table" then return nil end
    pcall(frame.Hide, frame)
    if not callable(frame.SetScript) or not callable(frame.CreateTexture) then return nil end
    pcall(frame.SetAllPoints, frame, button)
    local clicks = pcall(frame.SetMouseClickEnabled, frame, true)
    if not clicks then clicks = pcall(frame.EnableMouse, frame, true) end
    if not clicks then return nil end
    pcall(frame.SetMouseMotionEnabled, frame, false)
    local edges = {}
    for i = 1, 4 do
        local edge = B.part(frame, 0)
        if not edge or not callable(edge.SetHeight) or not callable(edge.SetWidth) then
            return nil
        end
        edges[i] = edge
    end
    B.art[frame] = { edges = edges }
    pcall(frame.SetScript, frame, "OnMouseUp", function(self, mouseButton, upInside)
        pcall(B.pickClick, self, mouseButton, upInside)
    end)
    B.picks[button] = frame
    B.owners[frame] = button
    return frame
end

function B.layPick(pick)
    local ratio = B.ratio(pick)
    if B.laid[pick] == ratio then return end
    local line = math.max(math.floor(ratio + 0.5), 1) / ratio
    local accent = { BBB.PaletteRGB("token", "accent", 0.91, 0.69, 0.29) }
    for i, side in ipairs(B.PICK_EDGES) do
        local edge = B.art[pick].edges[i]
        pcall(edge.ClearAllPoints, edge)
        pcall(edge.SetPoint, edge, side[1], pick, side[1], 0, 0)
        pcall(edge.SetPoint, edge, side[2], pick, side[2], 0, 0)
        pcall(edge[side[3]], edge, line)
        pcall(edge.SetColorTexture, edge, accent[1], accent[2], accent[3], 1)
        pcall(edge.Show, edge)
    end
    B.laid[pick] = ratio
end

-- The client reuses bag buttons for other stacks, so a click counts only for the stack the cover
-- was shown for.
function B.pickClick(pick, mouseButton, upInside)
    if (mouseButton ~= "LeftButton" and mouseButton ~= "RightButton") or upInside == false then
        return
    end
    local before = B.walk
    local bag, slot = B.slotOf(B.owners[pick])
    local shown = B.shownFor[pick]
    if shown ~= nil and bag ~= nil and bag == shown.bag and slot == shown.slot
        and B.guidAt(bag, slot) == shown.guid and B.choosing and B.on()
        and B.occupied(bag, slot) and B.reaches(pick, bag, slot) then
        B.trace("pick", bag, slot, B.press(bag, slot) or "none")
    end
    if B.walk == before then B.run() end
end

-- After a refusal the lock is not asked again, so its chat line is said once. At the cap a held
-- stack can still be released, and that clears the refusal.
function B.press(bag, slot)
    local lock = BBB.ItemLock
    if type(lock) ~= "table" or not callable(lock.toggle) then return nil end
    if B.refused == "readonly" or (B.refused == "cap" and not B.held(bag, slot)) then
        return B.refused
    end
    local ok, done, why = pcall(lock.toggle, bag, slot)
    if not ok then return "raised" end
    if why == "readonly" or why == "cap" then
        B.refused, B.capAt = why, B.lockCount()
    elseif done == "released" then
        B.refused = nil
    end
    if done == "held" then
        B.sound("checkOn")
    elseif done == "released" then
        B.sound("checkOff")
    end
    return done or why
end

-- Nil where the store cannot say. `count` comes first because `entries` builds a list.
function B.lockCount()
    local lock = BBB.ItemLock
    if type(lock) ~= "table" then return nil end
    if callable(lock.count) then
        local ok, n = pcall(lock.count)
        if ok and type(n) == "number" then return n end
    end
    if not callable(lock.entries) then return nil end
    local ok, list = pcall(lock.entries)
    return ok and type(list) == "table" and #list or nil
end

-- A lock released anywhere, Settings included, ends the refusal at the cap.
function B.capFreed()
    if B.refused ~= "cap" then return end
    local now = B.lockCount()
    if now == nil or B.capAt == nil or now < B.capAt then B.refused = nil end
end

function B.hidePick(button)
    local pick = B.picks[button]
    if pick then pcall(pick.Hide, pick) end
end

-- For the auction dock (`UI/AHDock.lua`).
BBB.ItemLockBags = { style = function() return B.styleRead() end }

-- ── The padlock ────────────────────────────────────────────────────────────

-- Physical pixels per unit.
function B.ratio(button)
    local theme = BBB.UI and BBB.UI.Theme
    if type(theme) == "table" and callable(theme.pixelRatio) then
        local ok, ratio = pcall(theme.pixelRatio, button)
        if ok and type(ratio) == "number" and ratio > 0 and ratio < math.huge then return ratio end
    end
    return 1
end

function B.part(button, sublevel, layer)
    local ok, made = pcall(button.CreateTexture, button, nil, layer or "ARTWORK", nil, sublevel)
    if not ok or type(made) ~= "table" then return nil end
    for _, method in ipairs({ "SetColorTexture", "SetPoint", "ClearAllPoints", "SetSize",
        "Show", "Hide" }) do
        if not callable(made[method]) then return nil end
    end
    pcall(made.Hide, made)
    return made
end

function B.flashGroup(flash)
    if not callable(flash.CreateAnimationGroup) then return nil end
    local ok, group = pcall(flash.CreateAnimationGroup, flash)
    if not ok or type(group) ~= "table" or not callable(group.CreateAnimation) then return nil end
    pcall(group.SetToFinalAlpha, group, true)
    for order, step in ipairs({ { 0, 1, B.FLASH_IN }, { 1, 0, B.FLASH_OUT } }) do
        local made, alpha = pcall(group.CreateAnimation, group, "Alpha")
        if not made or type(alpha) ~= "table" then return nil end
        pcall(alpha.SetFromAlpha, alpha, step[1])
        pcall(alpha.SetToAlpha, alpha, step[2])
        pcall(alpha.SetDuration, alpha, step[3])
        pcall(alpha.SetOrder, alpha, order)
    end
    return group
end

-- Nil where the client cannot make every part. The parts sit on ARTWORK, under the bag search's
-- dimming overlay, so a search dims them with the item.
function B.padlock(button)
    local lock = B.padlocks[button]
    if lock ~= nil then return lock or nil end
    B.padlocks[button] = false
    if not callable(button.CreateTexture) then return nil end
    lock = {}
    for i, spec in ipairs(B.PARTS) do
        local part = B.part(button, spec[5])
        if not part then return nil end
        lock[i] = part
    end
    local flash = B.part(button, B.FLASH[5])
    if not flash then return nil end
    pcall(flash.SetColorTexture, flash, 1, 1, 1, 1)
    if callable(flash.SetBlendMode) then pcall(flash.SetBlendMode, flash, "ADD") end
    if callable(flash.SetAlpha) then pcall(flash.SetAlpha, flash, 0) end
    lock.flash, lock.group = flash, B.flashGroup(flash)
    B.padlocks[button] = lock
    return lock
end

-- Every edge lands on a whole physical pixel, counted from the button's top-right corner.
function B.lay(button, lock, lift)
    local ratio = B.ratio(button)
    local key = ratio .. ":" .. lift
    if B.laid[button] == key then return end
    local function snap(units) return math.floor(units * ratio + 0.5) / ratio end
    local function place(part, spec, up)
        local right, left = snap(B.INSET + B.WIDTH - spec[3]), snap(B.INSET + B.WIDTH - spec[1])
        local top, bottom = snap(B.INSET + B.HEIGHT - spec[4] - up), snap(B.INSET + B.HEIGHT - spec[2] - up)
        pcall(part.ClearAllPoints, part)
        pcall(part.SetPoint, part, "TOPRIGHT", button, "TOPRIGHT", -right, -top)
        pcall(part.SetSize, part, left - right, bottom - top)
    end
    for i, spec in ipairs(B.PARTS) do place(lock[i], spec, spec[7] and lift or 0) end
    place(lock.flash, B.FLASH, 0)
    B.laid[button] = key
end

function B.hidePadlock(button)
    B.lit[button] = nil
    local lock = B.padlocks[button]
    if lock then
        for _, part in ipairs(lock) do pcall(part.Hide, part) end
        if lock.group and callable(lock.group.Stop) then pcall(lock.group.Stop, lock.group) end
        pcall(lock.flash.Hide, lock.flash)
    end
end

-- `look` is nil for a lock, "open" where a click unlocks, or "ghost" where a click locks.
function B.showPadlock(button, look)
    if not B.ink(button, look) then return false end
    B.lit[button] = true
    return true
end

-- Draws the padlock without marking it lit, so no walk takes it back.
function B.ink(button, look)
    local lock = B.padlock(button)
    if not lock then return false end
    B.lay(button, lock, look == "open" and B.LIFT or 0)
    local alpha = look == "ghost" and B.GHOST or 1
    local fill = { BBB.PaletteRGB("token", "accent", 0.91, 0.69, 0.29) }
    local edge = { BBB.PaletteRGB("token", "accent.text", 0.10, 0.08, 0.04) }
    for i, spec in ipairs(B.PARTS) do
        local ink = spec[6] == "fill" and fill or edge
        pcall(lock[i].SetColorTexture, lock[i], ink[1], ink[2], ink[3], alpha)
        pcall(lock[i].Show, lock[i])
    end
    pcall(lock.flash.Show, lock.flash)
    return true
end

function B.flash(button)
    if button and B.lit[button] then B.play(button) end
end

function B.play(frame)
    local lock = B.padlocks[frame]
    local group = lock and lock.group
    if not group then return end
    if callable(group.Stop) then pcall(group.Stop, group) end
    if callable(group.Play) then pcall(group.Play, group) end
end

-- The client may have given the button another slot since the last walk; then nothing flashes.
function B.flashAt(bag, slot)
    local button = B.at[bag .. ":" .. slot]
    local b, s = B.slotOf(button)
    if b == bag and s == slot then B.flash(button) end
end

-- ── The merchant cover and the guards ──────────────────────────────────────

function B.guidAt(bag, slot)
    local api, item = rawget(_G, "ItemLocation"), rawget(_G, "C_Item")
    if type(api) ~= "table" or not callable(api.CreateFromBagAndSlot) or type(item) ~= "table"
        or not callable(item.GetItemGUID) then
        return nil
    end
    local ok, location = pcall(api.CreateFromBagAndSlot, api, bag, slot)
    if not ok or type(location) ~= "table" then return nil end
    local read, guid = pcall(item.GetItemGUID, location)
    if not read then return nil end
    local plain, value = B.plain(guid)
    if not plain or type(value) ~= "string" or value == "" then return nil end
    return value
end

-- The client may have given the button another stack since the cover was shown. Then hide the cover
-- and repaint in this call, so no held stack stays uncovered for a frame.
function B.answer(cover, mouseButton, upInside)
    if upInside == false or (type(mouseButton) ~= "nil" and mouseButton ~= "LeftButton"
        and mouseButton ~= "RightButton") then
        return
    end
    local button = B.owners[cover]
    local bag, slot = B.slotOf(button)
    local shown = B.shownFor[cover]
    if shown == nil or bag == nil or bag ~= shown.bag or slot ~= shown.slot
        or B.guidAt(bag, slot) ~= shown.guid or not B.held(bag, slot) then
        pcall(cover.Hide, cover)
        B.run()
        return
    end
    B.trace("cover", bag, slot, mouseButton or "")
    if B.guards[button] == cover then B.trace("target", bag, slot, B.targetWhy) end
    B.flash(button)
end

-- Takes the clicks and lets the hover through to the button under it.
function B.coverIn(list, button)
    local cover = list[button]
    if cover ~= nil then return cover or nil end
    list[button] = false
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, button)
    if not ok or type(frame) ~= "table" then return nil end
    pcall(frame.Hide, frame)
    if not callable(frame.SetScript) then return nil end
    pcall(frame.SetAllPoints, frame, button)
    local clicks = pcall(frame.SetMouseClickEnabled, frame, true)
    if not clicks then clicks = pcall(frame.EnableMouse, frame, true) end
    if not clicks then return nil end
    pcall(frame.SetMouseMotionEnabled, frame, false)
    pcall(frame.SetScript, frame, "OnMouseUp", function(self, mouseButton, upInside)
        pcall(B.answer, self, mouseButton, upInside)
    end)
    list[button] = frame
    B.owners[frame] = button
    return frame
end

-- Takes every button until the client allows the pass-through, then only the right one.
function B.cover(button) return B.coverIn(B.covers, button) end

-- Takes every button: while a spell waits for an item, a left click uses the item on it.
function B.guard(button) return B.coverIn(B.guards, button) end

-- False where combat cannot be read.
function B.calm()
    if B.fighting then return false end
    local ok, fighting = B.ask("InCombatLockdown")
    return ok and fighting == false
end

-- `SetPassThroughButtons` is restricted in combat: the client blocks it, fires ADDON_ACTION_BLOCKED
-- inside the call and still returns normally. So it is called only out of combat and trusted only
-- when no block was heard.
function B.passing(cover)
    if B.passes[cover] then return true end
    if not callable(cover.SetPassThroughButtons) or B.tried[cover] == B.chance
        or not B.calm() then
        return false
    end
    B.tried[cover] = B.chance
    B.blocked, B.asking = false, true
    local ok = pcall(cover.SetPassThroughButtons, cover, unpack(B.PASSED))
    B.asking = false
    B.passes[cover] = (ok and not B.blocked) or nil
    return B.passes[cover] == true
end

function B.heardBlock()
    if B.asking then B.blocked = true end
end

function B.hideCover(button)
    local cover = B.covers[button]
    if cover then pcall(cover.Hide, cover) end
end

function B.hideGuard(button)
    local guard = B.guards[button]
    if guard then pcall(guard.Hide, guard) end
end

function B.hideCovers()
    for _, cover in pairs(B.covers) do
        if cover then pcall(cover.Hide, cover) end
    end
end

function B.hideGuards()
    for _, guard in pairs(B.guards) do
        if guard then pcall(guard.Hide, guard) end
    end
end

-- Disenchant, Prospecting and Milling, as in DestroyAdapter.lua's METHOD_SPELLS. Other spells that
-- target an item may reach a held stack.
B.DESTROY_SPELLS = { 13262, 31252, 51005 }

function B.currentSpellReader()
    local ns = rawget(_G, "C_Spell")
    if type(ns) == "table" and callable(ns.IsCurrentSpell) then return ns.IsCurrentSpell end
    local f = rawget(_G, "IsCurrentSpell")
    return callable(f) and f or nil
end

-- Whether the guard stands, and why. A targeting cursor that cannot be read sets no guard, so a
-- failed read never blocks ordinary use. Once the cursor is surely up, a spell that cannot be read
-- does set one.
function B.targetRead()
    if not callable(rawget(_G, "SpellIsTargeting")) then return false, "unread-targeting" end
    local read, cursor = B.ask("SpellIsTargeting")
    if not read then return false, "unread-targeting" end
    if not cursor then return false, "none" end
    local item = false
    for _, name in ipairs({ "SpellCanTargetItem", "SpellCanTargetItemID" }) do
        if callable(rawget(_G, name)) then
            local ok, value = B.ask(name)
            if not ok or value then
                item = true
                break
            end
        end
    end
    if not item then return false, "none" end
    local reader = B.currentSpellReader()
    if reader == nil then return true, "unread" end
    local unread = false
    for _, id in ipairs(B.DESTROY_SPELLS) do
        local ok, value = pcall(reader, id)
        local plain, current = false, nil
        if ok then plain, current = B.plain(value) end
        if not plain then
            unread = true
        elseif current then
            return true, "destroy"
        end
    end
    if unread then return true, "unread" end
    return false, "other"
end

-- Traces an unreadable targeting cursor once each time it starts.
function B.targeting()
    local on, why = B.targetRead()
    if why == "unread-targeting" and B.targetWhy ~= why then B.trace("target", "read", why) end
    B.targetWhy = why
    return on
end

-- ── Sell All Junk ───────────────────────────────────────────────────────────

-- The bag menu can leave a bag out of the sale. A failed read counts as included.
function B.junkExcluded(bag)
    local api = rawget(_G, "C_Container")
    if type(api) ~= "table" then return false end
    if bag == 0 then
        if not callable(api.GetBackpackSellJunkDisabled) then return false end
        local ok, off = pcall(api.GetBackpackSellJunkDisabled)
        local plain, value = false, nil
        if ok then plain, value = B.plain(off) end
        return plain and value == true
    end
    local enum = rawget(_G, "Enum")
    local flags = type(enum) == "table" and enum.BagSlotFlags or nil
    local flag = type(flags) == "table" and flags.ExcludeJunkSell or nil
    if type(flag) == "nil" or not callable(api.GetBagSlotFlag) then return false end
    local ok, on = pcall(api.GetBagSlotFlag, bag, flag)
    local plain, value = false, nil
    if ok then plain, value = B.plain(on) end
    return plain and value == true
end

-- Whether any lock may stand; a count that cannot be read counts as one.
function B.locking() return B.on() and B.lockCount() ~= 0 end

-- Whether a grey the player marked Keep holds back Blizzard's sale. Only where the merchant panel's
-- own Sell all is there to sell the other greys.
function B.keeping()
    if not callable(BBB.VendorSellsJunk) or not callable(BBB.VendorSellKeptKnown)
        or not callable(BBB.BagSpaceKept) then
        return false
    end
    local read, list, unreadable = pcall(BBB.BagSpaceKept, BBB)
    if not read or type(list) ~= "table" or unreadable == true or #list == 0 then return false end
    local ok, sells = pcall(BBB.VendorSellsJunk, BBB)
    return ok and sells == true
end

-- The greys Blizzard's Sell All Junk would take although they are locked or, with `kept`, marked
-- Keep. While any lock may stand, a bag, slot or quality that cannot be read is listed too, without
-- a name.
function B.heldJunk()
    local list, locks, keeps = {}, B.locking(), B.keeping()
    if not locks and not keeps then return list end
    local api, containers = rawget(_G, "C_Container"), BBB.Containers
    local unread = function(bag, slot)
        if locks then list[#list + 1] = { bag = bag, slot = slot } end
    end
    if type(api) ~= "table" or not callable(api.GetContainerItemInfo)
        or not callable(api.GetContainerNumSlots) or type(containers) ~= "table"
        or not callable(containers.carriedBags) then
        unread()
        return list
    end
    local ok, bags = pcall(containers.carriedBags)
    if not ok or type(bags) ~= "table" then
        unread()
        return list
    end
    for _, bag in ipairs(bags) do
        local read, count = pcall(api.GetContainerNumSlots, bag)
        local plain, slots = false, nil
        if read then plain, slots = B.plain(count) end
        if not plain or not whole(slots) then
            unread(bag)
        elseif not B.junkExcluded(bag) then
            for slot = 1, math.min(slots, B.SLOT_CEILING) do
                local got, info = pcall(api.GetContainerItemInfo, bag, slot)
                local clear, value = false, nil
                if got then clear, value = B.plain(info) end
                if not clear then
                    unread(bag, slot)
                elseif type(value) == "table" then
                    local held = locks and B.held(bag, slot)
                    local quality = BBB.PlainValue(value.quality)
                    if held and type(quality) == "nil" then
                        unread(bag, slot)
                    elseif quality == B.POOR and BBB.PlainValue(value.hasNoValue) ~= true
                        and (held or keeps and B.kept(value)) then
                        list[#list + 1] = { bag = bag, slot = slot, name = B.nameOf(value),
                            kept = not held or nil }
                    end
                end
            end
        end
    end
    return list
end

function B.kept(info)
    local id = BBB.PlainValue(info.itemID)
    if id == nil then return false end
    local ok, known = pcall(BBB.VendorSellKeptKnown, BBB, id)
    return ok and known == true
end

function B.nameOf(info)
    local item = rawget(_G, "C_Item")
    local id = BBB.PlainValue(info.itemID)
    if type(item) == "table" and callable(item.GetItemNameByID) and id ~= nil then
        local ok, name = pcall(item.GetItemNameByID, id)
        if ok and type(BBB.PlainValue(name)) == "string" then return name end
    end
    local link = BBB.PlainValue(info.hyperlink)
    return type(link) == "string" and link or ""
end

-- A cover over a button that would sell every grey: a press flashes the locked stacks, the hover
-- names what holds the sale back.
function B.junkFrame(button, where)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, button)
    if not ok or type(frame) ~= "table" or not callable(frame.SetScript) then return nil end
    pcall(frame.Hide, frame)
    pcall(frame.SetAllPoints, frame, button)
    local clicks = pcall(frame.EnableMouse, frame, true)
    if not clicks then return nil end
    pcall(frame.SetScript, frame, "OnMouseUp", function(_, _, upInside)
        if upInside == false then return end
        pcall(B.junkAnswer, where)
    end)
    pcall(frame.SetScript, frame, "OnEnter", function(self) pcall(B.junkTip, self) end)
    pcall(frame.SetScript, frame, "OnLeave", function(self) pcall(B.untip, self) end)
    return frame
end

function B.junkCover(button)
    if B.junk ~= nil then return B.junk or nil end
    B.junk = B.junkFrame(button, "button") or false
    return B.junk or nil
end

function B.junkAnswer(where)
    local list = B.heldJunk()
    B.trace("junk", #list, where or "button")
    for _, stack in ipairs(list) do
        if stack.slot and not stack.kept then B.flashAt(stack.bag, stack.slot) end
    end
    if #list == 0 then
        if B.on() then B.run() else pcall(B.paintJunk) end
    end
end

-- Finds the open Sell All Junk question. The game asks it through its shared GENERIC_CONFIRMATION,
-- so its data is what tells it apart. `extra` is a dialog still in its own OnShow.
function B.junkQuestions(extra)
    local out, seen = {}, {}
    local confirm = rawget(_G, "MerchantFrame_OnSellAllJunkButtonConfirmed")
    local text = rawget(_G, "SELL_ALL_JUNK_ITEMS_POPUP")
    local function visit(dialog)
        if type(dialog) ~= "table" or seen[dialog] or dialog.which ~= "GENERIC_CONFIRMATION" then
            return
        end
        local data = dialog.data
        if type(data) == "table" and ((callable(confirm) and data.callback == confirm)
            or (type(text) == "string" and data.text == text)) then
            seen[dialog] = true
            out[#out + 1] = dialog
        end
    end
    if extra ~= nil then pcall(visit, extra) end
    local each = rawget(_G, "StaticPopup_ForEachShownDialog")
    if callable(each) then
        pcall(each, function(dialog) pcall(visit, dialog) end)
        return out
    end
    -- Without the client's list of shown dialogs, look through the frames by name and those hooked.
    for i = 1, B.MAX_DIALOGS do
        local dialog = rawget(_G, "StaticPopup" .. i)
        if type(dialog) ~= "table" then break end
        if B.visible(dialog) then pcall(visit, dialog) end
    end
    for dialog, landed in pairs(B.hooked) do
        if type(landed) == "table" and landed.dialog and B.visible(dialog) then pcall(visit, dialog) end
    end
    return out
end

function B.acceptOf(dialog)
    if not callable(dialog.GetButton1) then return nil end
    local ok, button = pcall(dialog.GetButton1, dialog)
    return ok and type(button) == "table" and button or nil
end

-- Cover an open question, never hide it: `StaticPopup_Hide` would write the game's shared dialog
-- list from our tainted code.
function B.acceptCover(button)
    local cover = B.accepts[button]
    if cover ~= nil then return cover or nil end
    cover = B.junkFrame(button, "accept") or false
    B.accepts[button] = cover
    return cover or nil
end

-- The game reuses a few popup frames and calls Show for every question, so OnShow is heard however
-- one was opened.
function B.hookDialog(dialog)
    if type(dialog) ~= "table" or not callable(dialog.HookScript) or B.hooked[dialog] then return end
    B.hooked[dialog] = { dialog = true }
    pcall(dialog.HookScript, dialog, "OnShow", function(self) pcall(B.junkFallback, self) end)
    pcall(dialog.HookScript, dialog, "OnHide", function(self) pcall(B.dialogGone, self) end)
end

-- The frame is reused, so its next question must start without this cover.
function B.dialogGone(dialog)
    local accept = B.acceptOf(dialog)
    local cover = accept and B.accepts[accept]
    if cover then
        pcall(cover.Hide, cover)
        B.untip(cover)
    end
end

-- The frames that exist now, and any that join the pool later.
function B.hookDialogs()
    for i = 1, B.MAX_DIALOGS do
        local dialog = rawget(_G, "StaticPopup" .. i)
        if type(dialog) ~= "table" then break end
        B.hookDialog(dialog)
    end
    local hook, add = rawget(_G, "hooksecurefunc"), rawget(_G, "StaticPopup_AddDialog")
    if not B.hookedAdd and callable(hook) and callable(add) then
        B.hookedAdd = true
        pcall(hook, "StaticPopup_AddDialog", function(dialog) pcall(B.hookDialog, dialog) end)
    end
end

function B.junkTip(cover)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" or not callable(tip.SetOwner) or not callable(tip.AddLine)
        or not callable(tip.Show) then
        return
    end
    if not pcall(tip.SetOwner, tip, cover, "ANCHOR_RIGHT") then return end
    if callable(tip.ClearLines) then pcall(tip.ClearLines, tip) end
    local reason = { BBB.PaletteRGB("token", "accent", 0.91, 0.69, 0.29) }
    local mid = { BBB.PaletteRGB("token", "text.mid", 0.73, 0.71, 0.66) }
    local locked, kept = {}, {}
    for _, stack in ipairs(B.heldJunk()) do
        local names = stack.kept and kept or locked
        names[#names + 1] = type(stack.name) == "string" and stack.name or ""
    end
    local function group(words, names)
        pcall(tip.AddLine, tip, words, reason[1], reason[2], reason[3])
        for _, name in ipairs(names) do
            if name ~= "" then pcall(tip.AddLine, tip, name, mid[1], mid[2], mid[3]) end
        end
    end
    if #locked > 0 or #kept == 0 then group(B.label("ITEM_LOCK_REASON", "Locked"), locked) end
    if #kept > 0 then
        group(B.label("VENDOR_DOCK_KEPT", "Kept"), kept)
        -- Blizzard's button does nothing here, so say which one sells the rest.
        pcall(tip.AddLine, tip, B.label("ITEM_LOCK_JUNK_KEPT", "Sell all in BootyBayBroker skips it."),
            mid[1], mid[2], mid[3])
    end
    pcall(tip.Show, tip)
    B.tipOwner = cover
end

-- Covers the button only while a merchant may be open, but an open question's accept always. The
-- button's cover is its child, so it hides with the button on the Buyback tab.
function B.paintJunk(extra)
    if not B.locking() and not B.keeping() then
        if B.junk then
            pcall(B.junk.Hide, B.junk)
            B.untip(B.junk)
        end
        for _, over in pairs(B.accepts) do
            if over then
                pcall(over.Hide, over)
                B.untip(over)
            end
        end
        return
    end
    local questions = B.junkQuestions(extra)
    -- This cover lies on the junk sale alone, so a session in doubt counts as open.
    local session = B.merchantShown() or B.merchantSession() ~= false
    local held = (session or #questions > 0) and #B.heldJunk() > 0
    local want = held and session
    local button = rawget(_G, "MerchantSellAllJunkButton")
    local cover = want and type(button) == "table" and B.junkCover(button) or B.junk
    if cover then
        pcall(want and cover.Show or cover.Hide, cover)
        if not want then B.untip(cover) end
    end
    local shown = {}
    if held then
        for _, dialog in ipairs(questions) do
            local accept = B.acceptOf(dialog)
            local over = accept and B.acceptCover(accept)
            if over then
                shown[over] = true
                pcall(over.Show, over)
            end
        end
    end
    for _, over in pairs(B.accepts) do
        if over and not shown[over] then
            pcall(over.Hide, over)
            B.untip(over)
        end
    end
end

-- When painting fails while a lock may stand, the covers go up anyway.
function B.junkFallback(extra)
    if pcall(B.paintJunk, extra) or not B.locking() then return end
    local button = rawget(_G, "MerchantSellAllJunkButton")
    local cover = type(button) == "table" and B.junkCover(button) or nil
    if cover then pcall(cover.Show, cover) end
    local ok, questions = pcall(B.junkQuestions, extra)
    for _, dialog in ipairs(ok and questions or {}) do
        local accept = B.acceptOf(dialog)
        local over = accept and B.acceptCover(accept)
        if over then pcall(over.Show, over) end
    end
end

-- Follows a bag the player lets back into the sale from the bag menu.
function B.hookJunk()
    local hook = rawget(_G, "hooksecurefunc")
    local ns = rawget(_G, "C_Container")
    for _, name in ipairs({ "SetBackpackSellJunkDisabled", "SetBagSlotFlag" }) do
        if callable(hook) and type(ns) == "table" and callable(ns[name])
            and B.hookedJunk[name] ~= ns[name] then
            pcall(hook, ns, name, function() pcall(B.paintJunk) end)
            B.hookedJunk[name] = ns[name]
        end
    end
end

-- ── The walk ────────────────────────────────────────────────────────────────

-- `IsVisible`, because a window that a bag addon keeps under a hidden parent still answers
-- `IsShown`.
function B.visible(frame)
    if type(frame) ~= "table" then return false end
    local read = frame.IsVisible
    if not callable(read) then read = frame.IsShown end
    if not callable(read) then return false end
    local ok, answer = pcall(read, frame)
    return ok and BBB.PlainValue(answer) == true
end

function B.frames()
    local out = {}
    local count = tonumber(rawget(_G, "NUM_CONTAINER_FRAMES"))
    if not count or count ~= count or count < 1 then count = B.FRAMES_DEFAULT end
    count = math.min(math.floor(count), B.MAX_FRAMES)
    for i = 0, count do
        local frame = i == 0 and rawget(_G, "ContainerFrameCombinedBags")
            or rawget(_G, "ContainerFrame" .. i)
        if type(frame) == "table" then out[#out + 1] = frame end
    end
    return out
end

-- Skips a window Blizzard has not sized yet: its `GetBagSize` writes the size, and from here that
-- write would taint it.
function B.onScreen(frame)
    return B.visible(frame) and callable(frame.EnumerateValidItems)
        and type(frame.size) == "number"
end

-- Stops, and answers true, at the first button for which `visit` does.
function B.eachButton(frame, visit)
    local ok, iterator, state, index = pcall(frame.EnumerateValidItems, frame)
    if not ok or not callable(iterator) then return false end
    for _ = 1, B.MAX_BUTTONS do
        local read, nextIndex, button = pcall(iterator, state, index)
        if not read or type(nextIndex) == "nil" then return false end
        index = nextIndex
        if visit(button) then return true end
    end
    return false
end

-- Which of our covers takes a click on the stack this button shows now, or nil. `B.foreignCover` is
-- ItemLockReach.lua's answer for other addons' buttons.
function B.coveredFor(button)
    if type(button) ~= "table" then return nil end
    local bag, slot = B.slotOf(button)
    if bag == nil then return nil end
    for _, kind in ipairs({ "pick", "guard", "cover" }) do
        local list = kind == "pick" and B.picks or kind == "guard" and B.guards or B.covers
        local cover = list[button]
        local shown = cover and B.shownFor[cover]
        if shown and shown.bag == bag and shown.slot == slot and B.visible(cover) then return kind end
    end
    if callable(B.foreignCover) then
        local ok, kind = pcall(B.foreignCover, button)
        if ok and (kind == "pick" or kind == "guard" or kind == "cover") then return kind end
    end
    return nil
end

-- An input style that cannot be read keeps the covers.
function B.covering()
    return B.merchantOpen() and B.style ~= "gamepad"
end

function B.hookHover(button)
    local landed = B.hooked[button]
    if landed or not callable(button.HookScript) then return end
    B.hooked[button] = { hover = true }
    pcall(button.HookScript, button, "OnEnter", function(self)
        B.hover = self
        if B.choosing then pcall(B.paintButton, self, B.covering()) end
        pcall(B.refuseCursor, self)
    end)
    pcall(button.HookScript, button, "OnLeave", function(self)
        if B.hover == self then B.hover, B.asked = nil, nil end
        if B.choosing or B.lit[self] then pcall(B.paintButton, self, B.covering()) end
    end)
end

-- What stops a click comes before the look, so a failed look still leaves the stack covered.
function B.paintButton(button, cover)
    B.hookHover(button)
    local bag, slot = B.slotOf(button)
    local pick = B.choosing and bag ~= nil and B.carried(bag) and B.occupied(bag, slot)
        and B.pick(button) or nil
    if pick then
        B.picked[button] = B.walk
        B.shownFor[pick] = { bag = bag, slot = slot, guid = B.guidAt(bag, slot) }
        pcall(pick.Show, pick)
    else
        B.hidePick(button)
    end
    local held = bag ~= nil and B.held(bag, slot)
    if held then B.stamp[button] = B.walk end
    B.coverButton(button, bag, slot, held and not pick, cover)
    if pick then pcall(B.layPick, pick) end
    local under = pick ~= nil and B.hover == button
    if held and B.own(bag, slot) then
        local ok, lit = pcall(B.showPadlock, button, under and "open" or nil)
        if ok and lit then B.at[bag .. ":" .. slot] = button end
    elseif under then
        B.stamp[button] = B.walk
        pcall(B.showPadlock, button, "ghost")
    else
        B.hidePadlock(button)
    end
end

function B.coverButton(button, bag, slot, bare, cover)
    if not bare then
        B.hideCover(button)
        B.hideGuard(button)
        return
    end
    local guard = B.targeted and B.guard(button) or nil
    if guard then
        B.hideCover(button)
        B.shownFor[guard] = { bag = bag, slot = slot, guid = B.guidAt(bag, slot) }
        pcall(guard.Show, guard)
        return
    end
    B.hideGuard(button)
    local frame = cover and B.cover(button) or nil
    if frame then
        B.passing(frame)
        B.shownFor[frame] = { bag = bag, slot = slot, guid = B.guidAt(bag, slot) }
        pcall(frame.Show, frame)
    else
        B.hideCover(button)
    end
end

function B.paintWindow(frame, cover)
    B.eachButton(frame, function(button)
        if not pcall(B.paintButton, button, cover) then pcall(B.failButton, button, cover) end
    end)
end

-- Painting failed, so the stack is covered as if it were held.
function B.failButton(button, cover)
    B.stamp[button] = B.walk
    local frame = B.targeted and B.guard(button) or (cover and B.cover(button)) or nil
    if not frame then return end
    local bag, slot = B.slotOf(button)
    B.shownFor[frame] = bag and { bag = bag, slot = slot, guid = B.guidAt(bag, slot) } or nil
    if not B.targeted then B.passing(frame) end
    pcall(frame.Show, frame)
end

-- Why the mode must end now, or nil.
function B.unfit()
    if not B.on() then return "lock_off" end
    if B.style ~= "mouse" then return "gamepad" end
    if B.muted() then return "muted" end
    if not B.calm() then return "combat" end
    if B.host ~= false and B.place(B.host) == nil then return "host" end
    return nil
end

function B.paint()
    B.walk = B.walk + 1
    B.wasOn = B.on()
    if not B.wasOn then
        if not B.resting then B.rest() end
        return
    end
    B.resting = false
    emptied(B.at)
    B.style = B.styleRead()
    B.targeted = B.targeting()
    if B.choosing then
        local why = B.unfit()
        if why then B.quit(why) end
    end
    local cover = B.covering()
    B.coverNow = cover
    for _, frame in ipairs(B.frames()) do
        B.hook(frame)
        if B.onScreen(frame) then
            B.walkedNow()
            B.paintWindow(frame, cover)
        end
    end
    -- Whatever this walk did not light or cover is hidden.
    for button in pairs(B.lit) do
        if B.stamp[button] ~= B.walk then B.hidePadlock(button) end
    end
    for button, frame in pairs(B.covers) do
        if frame and B.stamp[button] ~= B.walk then pcall(frame.Hide, frame) end
    end
    for button, frame in pairs(B.guards) do
        if frame and B.stamp[button] ~= B.walk then pcall(frame.Hide, frame) end
    end
    for button, pick in pairs(B.picks) do
        if pick and B.picked[button] ~= B.walk then pcall(pick.Hide, pick) end
    end
    B.paintJunk()
    pcall(B.paintToggles, B.offered())
    B.rewatch()
end

-- The game's questions that delete the item on the cursor.
B.DELETE_QUESTIONS = { "DELETE_ITEM", "DELETE_GOOD_ITEM", "DELETE_QUEST_ITEM", "DELETE_GOOD_QUEST_ITEM" }

function B.deleteAsked()
    local visible = rawget(_G, "StaticPopup_Visible")
    if not callable(visible) then return false end
    for _, which in ipairs(B.DELETE_QUESTIONS) do
        local ok, name = pcall(visible, which)
        if ok and type(name) ~= "nil" then return true end
    end
    return false
end

-- The lock was switched on in the middle of a visit: do what the merchant's opening, a waiting
-- spell and the delete question would have done.
function B.switchedOn()
    if B.merchantOpen() then
        B.merchantOpened()
    elseif B.targeting() then
        B.run()
    end
    if B.deleteAsked() then B.springSoon("delete") end
end

-- Takes everything down once. Until the lock is on again a walk reads nothing.
function B.rest()
    if B.choosing then B.quit("lock_off") end
    for button in pairs(B.lit) do B.hidePadlock(button) end
    B.hideCovers()
    B.hideGuards()
    for _, pick in pairs(B.picks) do
        if pick then pcall(pick.Hide, pick) end
    end
    pcall(B.paintJunk)
    pcall(B.paintToggles, false)
    B.coverNow, B.targeted, B.asked, B.source = false, false, nil, nil
    B.resting = true
    B.rewatch()
end

-- A failed walk drops the padlocks and ends the mode, but keeps every cover whose cause may still
-- stand. If the recovery fails too, all covers stay.
function B.run()
    B.pending = false
    if pcall(B.paint) then return end
    if not pcall(B.recover) and B.choosing then pcall(B.quit, "paint_failed", true) end
end

function B.recover()
    for button in pairs(B.lit) do B.hidePadlock(button) end
    local merchant = B.merchantOpen()
    local targeting = B.targeting()
    B.coverNow, B.targeted = merchant, targeting
    if merchant or targeting then B.fallback(targeting) end
    if not merchant then B.hideCovers() end
    if not targeting then B.hideGuards() end
    B.junkFallback()
    if B.choosing then B.quit("paint_failed", merchant or targeting) else B.rewatch() end
end

-- After a failed walk, covers every stack not known to be free. A pick cover goes only once another
-- cover stands or the stack reads free.
function B.fallback(targeting)
    for _, frame in ipairs(B.frames()) do
        pcall(function()
            if not B.onScreen(frame) then return end
            B.eachButton(frame, function(button) pcall(B.fallbackButton, button, targeting) end)
        end)
    end
end

function B.fallbackButton(button, targeting)
    local bag, slot = B.slotOf(button)
    local ok, held = true, true
    if bag ~= nil then ok, held = pcall(B.held, bag, slot) end
    if ok and held == false then
        B.hideCover(button)
        B.hideGuard(button)
        B.hidePick(button)
        return
    end
    local frame
    if targeting then frame = B.guard(button) else frame = B.cover(button) end
    if not frame then return end
    B.shownFor[frame] = bag and { bag = bag, slot = slot, guid = B.guidAt(bag, slot) } or nil
    if not targeting then B.passing(frame) end
    if pcall(frame.Show, frame) then B.hidePick(button) end
end

-- Without a timer to clear it on the next frame, the mark is not set.
function B.walkedNow()
    if B.walked then return end
    B.walked = true
    if not BBB.ClientAfter(0, B.nextFrame) then B.walked = false end
end

function B.nextFrame() B.walked = false end

function B.bagsShown()
    for _, frame in ipairs(B.frames()) do
        if B.visible(frame) then return true end
    end
    return false
end

function B.requestShown()
    if B.on() and B.bagsShown() then B.request() end
end

-- Repaints on the next frame, once for all callers; a walk that runs sooner answers them.
function B.request()
    if B.pending then return end
    B.pending = true
    if not BBB.ClientAfter(0, B.later) then B.run() end
end

function B.later()
    if B.pending then B.run() end
end

-- Runs inside Blizzard's paint pass: a reused button would otherwise wear its last slot's cover
-- until the next frame. After a walk in the same frame only this window is painted, unless the
-- input style or the spell's target changed, which every window's covers depend on.
function B.repaint(frame)
    if not B.on() then
        if not B.resting then B.run() end
        return
    end
    if B.walked and B.styleRead() == B.style and B.targeting() == B.targeted then
        B.coverNow = B.covering()
        if B.onScreen(frame) then pcall(B.paintWindow, frame, B.coverNow) end
        B.request()
    else
        B.run()
    end
end

-- Runs every frame while it matters, so a change of input style moves the covers, and a cover ends
-- with its merchant and a guard with its spell, each within a frame.
function B.watchStyle()
    if B.cursorWas then B.cursorTurned() end
    if B.styleRead() ~= B.style or B.targeting() ~= B.targeted
        or (B.coverNow and not B.merchantOpen())
        or (B.choosing and (B.muted() or (B.host ~= false and B.place(B.host) == nil))) then
        B.run()
    end
end

function B.watch(on)
    local frame = B.listener
    if frame then pcall(frame.SetScript, frame, "OnUpdate", on and B.watchStyle or nil) end
end

function B.rewatch()
    B.watch(B.on() and (B.choosing or B.targeted or B.cursorWas or B.merchantOpen()))
end

function B.merchantGone()
    B.hideCovers()
    if B.junk then pcall(B.junk.Hide, B.junk) end
    B.rewatch()
    if B.on() then B.request() end
end

-- ── The spring-back ────────────────────────────────────────────────────────

-- Nil for a worn item, which has no bag, and for a secret.
function B.bagSlot(location)
    if type(location) ~= "table" or not callable(location.GetBagAndSlot) then return nil end
    local ok, bag, slot = pcall(location.GetBagAndSlot, location)
    if not ok then return nil end
    local plainBag, b = B.plain(bag)
    local plainSlot, s = B.plain(slot)
    if not plainBag or not plainSlot or not whole(b) or not whole(s) then return nil end
    return b, s
end

-- False where the cursor cannot be read.
function B.cursorEmpty()
    if not callable(rawget(_G, "CursorHasItem")) then return false end
    local ok, has = B.ask("CursorHasItem")
    return ok and has == false
end

-- The cursor names no slot for part of a split stack; then use the slot its pickup named.
function B.cursorSource(bag, slot)
    if B.cursorEmpty() then return nil end
    local cursor = rawget(_G, "C_Cursor")
    if type(cursor) == "table" and callable(cursor.GetCursorItem) then
        local ok, location = pcall(cursor.GetCursorItem)
        if ok then
            local b, s = B.bagSlot(location)
            if b ~= nil then return b, s end
        end
    end
    if whole(bag) and whole(slot) then return bag, slot end
    local source = B.source
    if source then return source.bag, source.slot end
    return nil
end

-- Puts a held stack on the cursor back: at a merchant, or anywhere for the delete question.
function B.springBack(route, bag, slot)
    if (route ~= "delete" and not B.merchantOpen()) or B.returning() then return end
    local b, s = B.cursorSource(bag, slot)
    if b == nil or not B.held(b, s) then return end
    local clear = rawget(_G, "ClearCursor")
    if not callable(clear) or not pcall(clear) then return end
    B.source = nil
    local lock = BBB.ItemLock
    if type(lock) == "table" and callable(lock.sprungBack) then pcall(lock.sprungBack, b, s) end
    B.trace("spring", route or "soon", b, s, B.cursorEmpty())
    if route == "delete" then B.trace("delete", b, s) end
    B.flashAt(b, s)
end

-- Waits a frame because CURSOR_CHANGED and DELETE_ITEM_CONFIRM fire inside the client's own call,
-- where the cursor must not be cleared. The flag stays up until the run ends, so its own clear asks
-- for no second one.
function B.springSoon(route)
    if not B.on() then return end
    route = route or "soon"
    if B.springing then
        if route == "delete" then B.springRoute = "delete" end
        return
    end
    if route ~= "delete" and not B.merchantOpen() then return end
    B.springRoute = route
    B.springing = BBB.ClientAfter(0, function()
        local due = B.springRoute or "soon"
        B.springRoute = nil
        pcall(B.springBack, due)
        B.springing = false
    end) and true or false
    if not B.springing then
        B.springRoute = nil
        B.springBack(route)
    end
end

-- Hooked so a held stack goes back before the same input can drop it on the merchant.
B.PICKUPS = { "PickupContainerItem", "SplitContainerItem" }

-- A split always starts with an empty cursor; a pickup names the source only if the cursor was
-- empty before it.
function B.pickedUp(name, bag, slot)
    if not B.on() then
        B.source = nil
        return
    end
    if B.cursorEmpty() then
        B.source = nil
    elseif whole(bag) and whole(slot) and (B.source == nil or name == "SplitContainerItem") then
        B.source = { bag = bag, slot = slot }
    end
    B.springBack("hook", bag, slot)
end

function B.hookPickups()
    local ns, hook = rawget(_G, "C_Container"), rawget(_G, "hooksecurefunc")
    if type(ns) ~= "table" or not callable(hook) then return end
    for _, name in ipairs(B.PICKUPS) do
        if callable(ns[name]) then
            pcall(hook, ns, name, function(bag, slot)
                pcall(B.pickedUp, name, BBB.PlainValue(bag), BBB.PlainValue(slot))
            end)
        end
    end
    if callable(ns.ShowContainerSellCursor) then
        pcall(hook, ns, "ShowContainerSellCursor", function(bag, slot)
            pcall(B.sellCursor, BBB.PlainValue(bag), BBB.PlainValue(slot))
        end)
    end
end

-- The game asks for its coin cursor from the button's OnEnter, before our hover hook runs, so the
-- slot is kept for that hook.
function B.sellCursor(bag, slot)
    if not B.on() then
        B.asked = nil
        return
    end
    B.asked = whole(bag) and whole(slot) and { bag = bag, slot = slot } or nil
    B.refuseCursor(B.hover)
    if callable(B.foreignHover) then pcall(B.refuseCursor, B.foreignHover()) end
end

-- The game shows no coin while a spell targets or the dress-up modifier is held. A read that fails
-- answers no, so the game's cursor stays.
function B.coinCursorShows()
    if B.cursorBusy() then return false end
    if callable(rawget(_G, "InRepairMode")) then
        local ok, repairing = B.ask("InRepairMode")
        if not ok or repairing then return false end
    end
    if callable(rawget(_G, "SpellIsTargeting")) then
        local ok, targeting = B.ask("SpellIsTargeting")
        if not ok or targeting then return false end
    end
    local modified = rawget(_G, "IsModifiedClick")
    if callable(modified) then
        local read, value = pcall(modified, "DRESSUP")
        if not read then return false end
        local plain, held = B.plain(value)
        if not plain or held then return false end
    end
    return true
end

-- Shows the merchant's refusal cursor over a covered stack and the plain cursor over a pick cover.
function B.refuseCursor(button)
    local asked = B.asked
    if not asked or type(button) ~= "table" or not B.coinCursorShows() then return end
    local bag, slot = B.slotOf(button)
    if bag ~= asked.bag or slot ~= asked.slot then return end
    local kind = B.coveredFor(button)
    if kind == "pick" then
        B.call("ResetCursor")
    elseif kind then
        B.call("SetCursor", "BUY_ERROR_CURSOR")
    end
end

-- ── Hooks and events ────────────────────────────────────────────────────────

-- OnShow is hooked too, because the paint pass can wait on item data after the buttons were given
-- their slots. So is `UpdateItemSlots`, which can change the slots of a window already shown.
function B.hook(frame)
    if type(frame) ~= "table" then return end
    local landed = B.hooked[frame]
    if not landed then
        landed = {}
        B.hooked[frame] = landed
    end
    if not landed.OnShow and callable(frame.HookScript) then
        landed.OnShow = pcall(frame.HookScript, frame, "OnShow", function(window)
            if not B.on() then return end
            if B.onScreen(window) then pcall(B.paintWindow, window, B.covering()) end
            B.request()
        end) or nil
    end
    if not landed.OnHide and callable(frame.HookScript) then
        landed.OnHide = pcall(frame.HookScript, frame, "OnHide", function(window)
            pcall(B.windowHidden, window)
        end) or nil
    end
    local hook = rawget(_G, "hooksecurefunc")
    if not landed.UpdateItems and callable(hook) and callable(frame.UpdateItems) then
        landed.UpdateItems = pcall(hook, frame, "UpdateItems", function(window)
            pcall(B.repaint, window)
        end) or nil
    end
    if not landed.UpdateItemSlots and callable(hook) and callable(frame.UpdateItemSlots) then
        landed.UpdateItemSlots = pcall(hook, frame, "UpdateItemSlots", function(window)
            if B.onScreen(window) then pcall(B.repaint, window) end
        end) or nil
    end
end

function B.hookMerchant()
    local frame = rawget(_G, "MerchantFrame")
    if type(frame) ~= "table" or not callable(frame.HookScript) then return end
    local landed = B.hooked[frame]
    if not landed then
        landed = {}
        B.hooked[frame] = landed
    end
    if not landed.OnShow then
        landed.OnShow = pcall(frame.HookScript, frame, "OnShow", function()
            pcall(B.merchantOpened)
        end) or nil
    end
    if not landed.OnHide then
        landed.OnHide = pcall(frame.HookScript, frame, "OnHide", function()
            pcall(B.merchantGone)
        end) or nil
    end
end

-- Covers go up in the frame the merchant opens, before a click can land. With the lock off only the
-- junk sale is covered, for greys marked Keep.
function B.merchantOpened()
    B.chance = B.chance + 1
    B.wasOn = B.on()
    if not B.wasOn then
        B.hookJunk()
        B.hookDialogs()
        pcall(B.paintJunk)
        return
    end
    B.hookMerchant()
    B.hookJunk()
    B.hookDialogs()
    B.springBack("open")
    B.run()
end

-- Waits a frame: equipping or removing a bag closes the merged bag and opens it again in one call.
function B.windowHidden(window)
    if B.choosing and window == B.host then
        B.hostGone = window
        if not BBB.ClientAfter(0, B.hostCheck) then B.hostCheck() end
    elseif B.on() then
        B.request()
    end
end

function B.hostCheck()
    local gone = B.hostGone
    B.hostGone = nil
    if gone == nil or not B.choosing or gone ~= B.host then return end
    if not B.visible(gone) then B.stop("close") else B.run() end
end

-- Covers move in this event, before a click can reach a held stack in its new slot.
function B.bagsMoved()
    if B.on() and (B.coverNow or B.targeted or B.choosing) then
        B.run()
    else
        pcall(B.paintJunk)
    end
end

B.EVENTS = {
    MERCHANT_SHOW = B.merchantOpened,
    MERCHANT_CLOSED = B.merchantGone,
    BAG_UPDATE_DELAYED = function() B.bagsMoved() end,
    -- Also catches a spell's target that came without CURRENT_SPELL_CAST_CHANGED.
    CURSOR_CHANGED = function()
        if not B.on() then
            B.cursorWas = nil
            return
        end
        B.cursorTurned()
        if B.cursorEmpty() then B.source = nil end
        B.springSoon("soon")
        if B.targeting() ~= B.targeted and (B.merchantOpen() or B.bagsShown()) then B.run() end
    end,
    -- Each delete question hides itself once the cursor is empty.
    DELETE_ITEM_CONFIRM = function() B.springSoon("delete") end,
    CURRENT_SPELL_CAST_CHANGED = function()
        if B.on() and B.targeting() ~= B.targeted then B.run() end
    end,
    ADDON_ACTION_BLOCKED = function() B.heardBlock() end,
    -- Fires before the lockdown starts, so ending the mode makes no restricted call in combat.
    PLAYER_REGEN_DISABLED = function()
        B.fighting = true
        if B.choosing then B.stop("combat") else B.requestShown() end
    end,
    -- Asks again for the pass-throughs refused in combat.
    PLAYER_REGEN_ENABLED = function()
        B.fighting = false
        B.chance = B.chance + 1
        if not B.on() then return end
        if B.merchantOpen() then B.request() else B.requestShown() end
    end,
    PLAYER_LEAVING_WORLD = function()
        if B.choosing then B.stop("world") end
    end,
}
for _, event in ipairs(B.MUTING_EVENTS) do B.EVENTS[event] = B.requestShown end

-- Not every client has these events, so each is registered only where the client confirms it.
B.CONFIRMED_EVENTS = {
    BAG_SLOT_FLAGS_UPDATED = function() B.paintJunk() end,
    [B.STYLE_EVENT] = B.requestShown,
}

-- True or false, or nil where the client cannot say.
function B.eventValid(event)
    local utils = rawget(_G, "C_EventUtils")
    if type(utils) ~= "table" or not callable(utils.IsEventValid) then return nil end
    local ok, valid = pcall(utils.IsEventValid, event)
    if not ok then return nil end
    local plain, value = B.plain(valid)
    if not plain or type(value) ~= "boolean" then return nil end
    return value
end

do
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.SetScript)
            and callable(frame.RegisterEvent) then
            B.listener = frame
            pcall(frame.SetScript, frame, "OnEvent", function(_, event, ...)
                local handler = B.EVENTS[event]
                if handler then pcall(handler, ...) end
            end)
            -- Every client has these, so only a plain "no" leaves one out.
            for event in pairs(B.EVENTS) do
                if B.eventValid(event) ~= false then pcall(frame.RegisterEvent, frame, event) end
            end
            for event, handler in pairs(B.CONFIRMED_EVENTS) do
                if B.eventValid(event) == true then
                    B.EVENTS[event] = handler
                    pcall(frame.RegisterEvent, frame, event)
                end
            end
        end
    end
    for _, frame in ipairs(B.frames()) do B.hook(frame) end
    B.hookMerchant()
    B.hookPickups()
    B.hookJunk()
    B.hookDialogs()
    -- Neither marking a grey Keep nor the merchant panel's switch fires a bag event.
    local space = BBB.BagSpace
    if type(space) == "table" and callable(space.onKeptChange) then
        space.onKeptChange(function() pcall(B.paintJunk) end)
    end
    if callable(BBB.OnPreferenceChanged) then
        BBB:OnPreferenceChanged(function(id)
            if id == "panel.merchant" then pcall(B.paintJunk) end
        end)
    end
    local lock = BBB.ItemLock
    if type(lock) == "table" and callable(lock.onChange) then
        lock.onChange(function()
            local on, walk = B.on(), B.walk
            B.capFreed()
            if on and B.wasOn ~= true then pcall(B.switchedOn) end
            B.wasOn = on
            if B.choosing and not on then B.stop("lock_off") end
            -- At a merchant, under a waiting spell or in the mode, the covers change in this same
            -- call; elsewhere on the next frame.
            if B.walk == walk then
                pcall(B.paintJunk)
                if on and (B.coverNow or B.targeted or B.choosing) then
                    B.run()
                elseif on or not B.resting then
                    B.request()
                end
            end
            B.springSoon("soon")
            if callable(BBB.RequestBagMarks) then pcall(BBB.RequestBagMarks, BBB) end
            B.told("lock")
        end)
    end
end

-- Private to ItemLockReach.lua.
BBB._itemLockBagsShared = B
