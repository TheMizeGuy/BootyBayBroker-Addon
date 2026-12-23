-- ItemLockBags.lua — the item lock in Blizzard's bag windows, Retail and WoW Forever
-- (`_Mainline.toc` alone lists it). A padlock button of ours on the bag window's tool row,
-- left of its search box (on its money row where it shows no search box), turns the lock mode
-- on and off; while it is on, a frame of ours over each occupied slot's button in Blizzard's
-- bag windows takes the click and toggles that stack's lock at once (another addon's bag
-- window is ItemLockReach.lua's; a bag that is not carried is not reached). The mode ends on the second press,
-- the window's close, combat, a window that mutes it, the gamepad interface or the lock
-- switched off; every choice stands. A held stack carries a padlock inside its button; while a
-- merchant is open a held stack takes no right-click (a cover of ours stops it: outside the
-- mode the merchant cover, in it the pick cover, or the merchant cover where no pick cover
-- stands) and cannot ride the cursor (it springs back); while a spell that destroys what it
-- targets (Disenchant, Prospecting, Milling) waits for an item a held stack takes no click at
-- all (the guard); dragged out of the bags it goes back before the game's delete question can
-- be answered; and neither Sell All Junk nor the accept of its open question takes a press
-- while it would sell a held stack. Not a price surface: nothing here reads a price, so it
-- draws with prices off.
-- The padlock stands in the button's top-right corner, where neither build's item button
-- anchors anything (the count is bottom-right; the junk coin, the upgrade arrow and the
-- crafting-quality pip top-left).
-- The padlock is drawn on the ARTWORK layer, under the search's dimming overlay, so a
-- search dims it with the item and asks no repaint.
--
-- NOTHING IS WRITTEN ONTO A BLIZZARD FRAME: a key set from addon code taints the button the
-- player's clicks use items through. The padlock is the button's own CreateTexture, the covers
-- frames of ours parented to the button and the mode's button a frame of ours under two plain
-- frames of ours on the bag window, each kept here, keyed weakly.

local _, BBB = ...

local B = {
    -- The padlock's parts in units from its own bottom-left corner: left, bottom, right,
    -- top, sublevel, ink and whether it is the shackle's.
    PARTS = {
        { 0, 0, 12, 8, 3, "edge" },          -- the body's outline
        { 2, 7, 10, 15, 3, "edge", true },   -- the shackle's outline
        { 1, 1, 11, 7, 4, "fill" },          -- the body
        { 3, 8, 9, 14, 4, "fill", true },    -- the shackle
        { 5, 8, 7, 12, 6, "edge", true },    -- the shackle's opening
        { 5, 2, 7, 5, 6, "edge" },           -- the keyhole
    },
    -- The flash: a light over the body and under its keyhole, so the lock still reads while
    -- it is lit; at rest unseen.
    FLASH = { 1, 1, 11, 7, 5 },
    WIDTH = 12, HEIGHT = 15,
    -- From the button's right and top edges, in units.
    INSET = 2,
    FLASH_IN = 0.08, FLASH_OUT = 0.35,
    -- In the mode, the stack under the pointer: what a click there makes (a padlock at GHOST
    -- alpha) or undoes (the shackle lifted LIFT units).
    GHOST = 0.45, LIFT = 3,
    -- The mode's button: a square of SIZE units. On the tool row its right edge stands GAP
    -- left of the search box, centred on it, where Blizzard stands its own 18-unit search
    -- icon (ContainerFrame.xml's SearchBoxIcon), clear of the box's left cap, which hangs 5
    -- units past it; its hit rectangle stops CLEAR units short of the top, where the window's
    -- portrait button (50 x 40) reaches. On the money row it stands INSET in from the left
    -- end. Its glyph's parts in units from the glyph's bottom-left corner (left, bottom,
    -- right, top, ink: the body's or the keyhole's), the glyph centred in the square. DIM is
    -- its alpha while a press can start nothing; the pulse runs its outline between PULSE_LOW
    -- and full over PULSE seconds and back.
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
    -- The pick cover's outline, one unit wide: the two corners each edge runs between and
    -- the measure that sets its width.
    PICK_EDGES = {
        { "TOPLEFT", "TOPRIGHT", "SetHeight" }, { "BOTTOMLEFT", "BOTTOMRIGHT", "SetHeight" },
        { "TOPLEFT", "BOTTOMLEFT", "SetWidth" }, { "TOPRIGHT", "BOTTOMRIGHT", "SetWidth" },
    },
    -- An outline's four sides, from a frame's own corners: the corner and the measure that
    -- sets its width.
    SIDES = { { "TOPLEFT", "w" }, { "BOTTOMLEFT", "w" }, { "TOPLEFT", "h" }, { "TOPRIGHT", "h" } },
    FRAMES_DEFAULT = 13, MAX_FRAMES = 32, MAX_BUTTONS = 400, SLOT_CEILING = 400,
    -- The game's question frames, StaticPopup1 onwards (GameDialog.xml makes four), read up to.
    MAX_DIALOGS = 16,
    -- The windows in which the mode stands down and its button starts nothing: each gives a
    -- click on a bag item a meaning of its own.
    MUTING_FRAMES = { "AuctionHouseFrame", "AuctionFrame", "MailFrame", "TradeFrame" },
    -- Their open and close edges, each asking a repaint on the next frame.
    MUTING_EVENTS = { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
        "TRADE_SHOW", "TRADE_CLOSED" },
    -- The input style's change, registered only where the client confirms it.
    STYLE_EVENT = "INPUT_DEVICE_INTERFACE_TRANSITION",
    -- The buttons a merchant cover lets through once it may: all but the right, which sells.
    PASSED = { "LeftButton", "MiddleButton", "Button4", "Button5" },
    -- Enum.ItemQuality.Poor: what Sell All Junk takes (ContainerFrameItemButtonMixin's
    -- UpdateJunkItem).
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
    -- Bumped by a merchant's show and by combat's end: a refused pass-through is asked
    -- again once a chance.
    chance = 0,
    pending = false,
    -- The mode: on, and the bag window whose button turned it on.
    choosing = false,
    host = nil,
    -- The mode's last refusal from the lock ("readonly" or "cap"), which spares the next
    -- clicks a chat line each.
    refused = nil,
    -- A spring-back waits for the next frame, and the route it will take: "delete" once the
    -- delete question asked in that frame.
    springing = false,
    springRoute = nil,
    -- From PLAYER_REGEN_DISABLED to PLAYER_REGEN_ENABLED, which the client sends before its
    -- lockdown starts and after it ends.
    fighting = false,
    -- The last walk's readings: the input style ("mouse", "gamepad" or "unknown"), whether
    -- merchant covers stand and whether a spell waits for an item target.
    style = "mouse",
    coverNow = false,
    targeted = false,
    -- A walk ran in this frame (cleared on the next): Blizzard's pass then paints its window
    -- alone.
    walked = false,
    -- The slot the last pickup or split that filled an empty cursor took from: the cursor's
    -- own read names no slot for a split's part.
    source = nil,
    -- The bag item button under the pointer while the mode is on.
    hover = nil,
    -- The button was hovered or pressed this session, or a lock was seen: its first-run pulse
    -- stops for the session.
    noticed = false,
    -- B.told's listeners, and whether a bag window showed the mode's button at the last walk.
    heard = {},
    toggleShown = false,
    -- The (bag, slot) the game last asked its sell cursor for, until the pointer leaves it.
    asked = nil,
    -- Which reading decided the guard at the last read of the spell's target (B.targetRead).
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

-- The lock's trace (ItemLockTrace.lua), resolved at call time: absent or off it costs nothing.
function B.trace(kind, ...)
    local t = BBB.ItemLockTrace
    if type(t) == "table" and callable(t.note) then pcall(t.note, kind, ...) end
end

function B.traceRect(tag, name, frame)
    local t = BBB.ItemLockTrace
    if type(t) == "table" and callable(t.rect) and frame ~= nil then pcall(t.rect, tag, name, frame) end
end

-- A client answer through the secret predicate: ok and the plain value, or false where it
-- raised, was absent or answered a secret.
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

-- Whether the named frame reads shown: true, false, or nil where it cannot be read.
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

-- A merchant window that cannot be read counts as open: its covers stand.
function B.merchantShown() return B.frameShown("MerchantFrame") ~= false end

function B.held(bag, slot)
    local containers = BBB.Containers
    return type(containers) == "table" and callable(containers.playerHeld)
        and containers.playerHeld(bag, slot) == true
end

-- Whether (bag, slot) holds a lock's own stack, the one its padlock is drawn on. The padlock
-- is display alone, so a read that fails draws none; the covers read B.held, which fails closed.
function B.own(bag, slot)
    local lock = BBB.ItemLock
    if type(lock) ~= "table" or not callable(lock.own) then return false end
    local ok, own = pcall(lock.own, bag, slot)
    return ok and own == true
end

-- Whether the put-back is issuing its own pickups; a read that raised is not, so the
-- spring-back still runs.
function B.returning()
    local lock = BBB.ItemLock
    if type(lock) ~= "table" or not callable(lock.returning) then return false end
    local ok, busy = pcall(lock.returning)
    return ok and busy == true
end

-- The input style (InputUtil.IsGamepadUIEnabled's reading): "gamepad", "mouse", or
-- "unknown" where it raised or answered a secret. A client with no style is the mouse's.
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

-- The (bag, slot) a button shows, or nil.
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

-- Whether `bag` is a carried container (Containers.lua `carriedBags`): the keyring and the
-- bank's are not, and the lock never holds a stack there.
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

-- The interface's own sounds (UI/Material.lua UI.Sound), silent where the player turned them off.
function B.sound(key)
    local ui = BBB.UI
    if type(ui) == "table" and callable(ui.Sound) then pcall(ui.Sound, key) end
end

-- A global the client publishes, called with `...`; nothing where it is absent or raised.
function B.call(name, ...)
    local fn = rawget(_G, name)
    if callable(fn) then pcall(fn, ...) end
end

-- ── D6: the button and the mode ────────────────────────────────────────────

-- Whether a window that gives a click on a bag item a meaning of its own reads shown, or
-- cannot be read.
function B.muted()
    for _, name in ipairs(B.MUTING_FRAMES) do
        if B.frameShown(name) ~= false then return true end
    end
    return false
end

-- Whether the frame, or the button a cover of ours stands over, is the button for (bag, slot)
-- in one of Blizzard's bag windows on screen.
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

-- Whether a click on the frame in the mode toggles the lock of (bag, slot).
function B.reaches(frame, bag, slot)
    return not B.muted() and B.listed(frame, bag, slot)
end

-- Whether the lock is switched on (ItemLock.lua enabled); off, the mode is not offered.
function B.on()
    local lock = BBB.ItemLock
    if type(lock) ~= "table" or not callable(lock.enabled) then return true end
    local ok, on = pcall(lock.enabled)
    return not ok or on ~= false
end

-- Whether (bag, slot) holds a stack.
function B.occupied(bag, slot)
    local api = rawget(_G, "C_Container")
    if type(api) ~= "table" or not callable(api.GetContainerItemInfo) then return false end
    local ok, info = pcall(api.GetContainerItemInfo, bag, slot)
    if not ok then return false end
    local plain, value = B.plain(info)
    return plain and type(value) == "table"
end

-- Whether the mode's button stands at all: the lock on and the mouse's interface.
function B.offered()
    return B.on() and B.style == "mouse"
end

-- Whether a press may start the mode now: no window that mutes it and combat known to be off.
-- Where it may not, the button stands dimmed.
function B.ready()
    return not B.muted() and B.calm()
end

-- Whether the cursor holds anything (GetCursorInfo, else CursorHasItem); a read that cannot be
-- made plain holds something.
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

-- A bag window's money row where the window and the row read on screen, else nil.
function B.moneyRow(window)
    if type(window) ~= "table" then return nil end
    local money = rawget(window, "MoneyFrame")
    if type(money) ~= "table" or not B.visible(window) or not B.visible(money) then return nil end
    return money
end

-- Where the window offers the mode's button: "tool" and the search box where the box is the
-- window's and on screen (ContainerFrameMixin:UpdateSearchBox gives it to the backpack or
-- the merged bag), else "money" and the money row, else nil.
function B.place(window)
    if type(window) ~= "table" or not B.visible(window) then return nil end
    -- The mode's button only where the window stands on the screen (BBB.OnScreen): one a bag
    -- addon keeps shown out of sight would hide it, and with it the Done frame's cue.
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

-- The mode's button's hover, above it so it covers no item: what a press does now, or why
-- it does nothing.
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

-- A plain frame of ours over the parent, made shown and mouse-free; nil where the client
-- cannot make it.
function B.holder(parent)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, parent)
    if not ok or type(frame) ~= "table" then return nil end
    if callable(frame.SetAllPoints) then pcall(frame.SetAllPoints, frame, parent) end
    return frame
end

-- Four one-unit sides along the frame's edges, each a texture on the layer.
function B.sides(frame, layer, sublevel)
    local list = {}
    for i = 1, 4 do
        local ok, side = pcall(frame.CreateTexture, frame, nil, layer, nil, sublevel)
        if not ok or type(side) ~= "table" or not callable(side.SetColorTexture) then return nil end
        list[i] = side
    end
    return list
end

-- The mode's button for the window, made on first need; nil where the client cannot make it.
-- It hangs under three plain frames of ours on the window, so it stands four levels over the
-- window, two over the money row's coins, and rises with the window when the window is raised:
-- no level is set by hand. Each frame made here is hidden at once, so one left unfinished takes
-- no click.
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

-- The first-run pulse: the outline between PULSE_LOW and full and back, looping.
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

-- The window's kind for the record and for the portrait button's reach.
function B.kindOf(window)
    return window == rawget(_G, "ContainerFrameCombinedBags") and "merged" or "backpack"
end

-- The button laid on the window's tool row or money row. Its hit rectangle on the tool row
-- stops where the window's portrait button reaches.
function B.placeToggle(button, window, kind, anchor)
    if B.anchored[button] == anchor then return end
    pcall(button.ClearAllPoints, button)
    local t = B.TOGGLE
    if kind == "tool" then
        pcall(button.SetPoint, button, "RIGHT", anchor, "LEFT", -t.GAP, 0)
        local clear = t.CLEAR[B.kindOf(window)] or 0
        if callable(button.SetHitRectInsets) then
            -- Keep the 20-unit target below the portrait, with the artwork centred on Search.
            pcall(button.SetHitRectInsets, button, -1, -1, clear, -2 - clear)
        end
    else
        pcall(button.SetPoint, button, "LEFT", anchor, "LEFT", t.INSET, 0)
        if callable(button.SetHitRectInsets) then
            -- The 13-unit money row has four units above it and three below. Grow left, away from the coins.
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

-- One physical pixel of the frame, in units.
function B.pixel(frame)
    local ratio = B.ratio(frame)
    return math.max(math.floor(ratio + 0.5), 1) / ratio
end

-- An outline's four sides laid along the frame's edges, one pixel wide.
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

-- The plate, its outline and the glyph laid from the button's bottom-left corner: the glyph's
-- origin snapped to a whole physical pixel once and each part laid from it on whole pixels, one
-- unit right and down while the button is held. Again only when the ratio or the press moved.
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

-- Whether the button pulses: out of combat, where a press may start the mode, until its first
-- hover or press this session or a lock seen, which ends it for the session however many locks
-- stand after.
function B.pulsing()
    if B.noticed or B.choosing or not B.ready() then return false end
    if B.lockCount() ~= 0 then
        B.noticed = true
        return false
    end
    return true
end

-- The plate is the kit's dark surface with a muted edge and the glyph is the accent's gold,
-- the padlock a held stack wears; under the pointer the glyph brightens and the edge lights;
-- in the mode the plate fills with the accent and the glyph turns dark; where a press starts
-- nothing the whole button is dimmed.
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
    if callable(button.SetAlpha) then pcall(button.SetAlpha, button, ready and 1 or B.TOGGLE.DIM) end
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

-- Each window's button laid where it offers one and shown while the mode is offered, every
-- other one hidden.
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

-- The mode off, its covers hidden (left standing with `keep`, where a failed walk could not
-- cover the held stacks under them) and its button and its open hover at rest now; the caller
-- repaints the rest.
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

-- Whoever listens (ItemLockReach.lua): told "mode" when the mode turns on or off, "button" when
-- whether a bag window of Blizzard's shows the mode's button changes, "lock" on a lock's change.
function B.told(what)
    for _, fn in ipairs(B.heard) do pcall(fn, what) end
end

-- Whether a bag window of Blizzard's shows the mode's button now.
function B.buttonShown()
    for window, button in pairs(B.toggles) do
        if button and B.visible(button) and BBB.OnScreen(window, false) then return true end
    end
    return false
end

-- The mode off, and the bags as they stand without it, the merchant's covers back.
function B.stop(why)
    B.quit(why)
    B.run()
end

-- Whether the mode may start now: the lock on, combat known to be off, the mouse's interface,
-- no window that mutes it and nothing on the cursor.
function B.may()
    return B.on() and B.calm() and B.styleRead() == "mouse" and not B.muted()
        and not B.cursorBusy()
end

-- The mode on. `host` is the bag window whose button turned it on, or false for none (the
-- mode then ends by every other path but that window's close).
function B.begin(host, why)
    B.choosing, B.host, B.refused = true, host, nil
    B.hostGone = nil
    B.sound("checkOn")
    B.trace("mode", "on", why)
    B.run()
    B.rewatch()
    B.told("mode")
end

-- A press of the mode's button on the window: on where it may start (never in combat, nor
-- where combat cannot be read, nor with anything on the cursor), off where it is on.
function B.choose(window)
    if B.choosing then
        B.stop("press")
    elseif B.may() and B.place(window) ~= nil then
        B.begin(window, "press")
    end
    local button = B.toggles[window]
    if button and B.tipOwner == button then B.tip(button) end
end

-- The pick cover over the button, made on demand: it takes either mouse button, passes the
-- hover to the button under it and wears an accent outline.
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

-- The outline one unit wide, snapped to whole physical pixels, again only when the ratio moved.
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

-- A click the pick cover took, the left or right button released over it: the lock of the
-- stack it was shown for toggles at once. A pooled button dealt another stack before the
-- repaint toggles nothing; the repaint in the same call covers each stack's own button.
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

-- One toggle in the mode, with its sound: what the lock did, or why it did nothing. Once the
-- store refused as read-only nothing more is asked, and once it refused at the cap only a held
-- stack is, until one is released, so each refusal's chat line is said once.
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

-- How many locks the store holds, or nil where it cannot say; IL.count where it answers, which
-- builds no list.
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

-- A lock released anywhere (Settings' Unlock among them) ends the cap's refusal.
function B.capFreed()
    if B.refused ~= "cap" then return end
    local now = B.lockCount()
    if now == nil or B.capAt == nil or now < B.capAt then B.refused = nil end
end

function B.hidePick(button)
    local pick = B.picks[button]
    if pick then pcall(pick.Hide, pick) end
end

-- What the module offers the rest of the addon (Settings' Locked items tab): start the mode on
-- the first bag window on screen that offers its button, end it, and whether it is on. With no
-- bag window open a start does nothing and answers false. And the input style now, for the
-- auction dock (UI/AHDock.lua).
BBB.ItemLockBags = {
    style = function() return B.styleRead() end,
    startMode = function()
        if B.choosing then return true end
        local ok = pcall(function()
            B.style = B.styleRead()
            if not B.offered() then return end
            for _, window in ipairs(B.frames()) do
                if B.place(window) ~= nil then
                    B.choose(window)
                    return
                end
            end
        end)
        return ok and B.choosing == true
    end,
    stopMode = function()
        if B.choosing then pcall(B.stop, "settings") end
    end,
    choosing = function() return B.choosing == true end,
}

-- ── D7: the padlock ─────────────────────────────────────────────────────────

-- Physical pixels per unit of the button (the kit's own reading), else 1.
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

-- The flash's animation: up and back down, ending unseen.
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

-- The button's padlock, made on first need; nil where the client cannot make it whole.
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

-- Lay the parts at the button's pixel ratio from its top-right corner, each edge on a
-- whole physical pixel from that corner, the shackle lifted by `lift` units; again only when
-- the ratio or the lift moved.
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

-- The padlock on the button: as a lock wears it, or in the mode under the pointer "open" (its
-- shackle lifted: a click unlocks) or "ghost" (faint: a click locks).
function B.showPadlock(button, look)
    if not B.ink(button, look) then return false end
    B.lit[button] = true
    return true
end

-- The padlock drawn on the frame as `look`, which no walk takes back.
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

-- A brief brighten of the padlock on the button: the answer to a stopped click.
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

-- The padlock on the button lit for (bag, slot) at the last walk, where that button still shows
-- (bag, slot): a pooled button dealt elsewhere since flashes nothing.
function B.flashAt(bag, slot)
    local button = B.at[bag .. ":" .. slot]
    local b, s = B.slotOf(button)
    if b == bag and s == slot then B.flash(button) end
end

-- ── D13: the merchant cover and the guards ──────────────────────────────────

-- The GUID of the stack in (bag, slot), or nil.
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

-- A click a cover took, the right button or one it does not let through released over it: it
-- flashes the padlock. Only for the stack it was shown for: a pooled button dealt another slot
-- before the repaint hides its cover, does nothing and repaints in the same call, so the held
-- stack is not left uncovered for a frame.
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

-- A cover over the button, made on demand into the table given: it takes clicks, passes the
-- hover to the button under it and answers through B.answer.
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

-- The button's merchant cover: it takes the right button, and the others once that restricted
-- call is allowed; until then it takes them all.
function B.cover(button) return B.coverIn(B.covers, button) end

-- The button's guard while a destroying spell waits for an item target: it takes every button,
-- since a left click there uses the item on the spell (ContainerFrameItemButton_OnClick).
function B.guard(button) return B.coverIn(B.guards, button) end

-- Whether combat is known to be off.
function B.calm()
    if B.fighting then return false end
    local ok, fighting = B.ask("InCombatLockdown")
    return ok and fighting == false
end

-- Whether the cover lets the other buttons through. SetPassThroughButtons is restricted in
-- combat, where the client blocks the call (ADDON_ACTION_BLOCKED, heard inside it) and returns
-- normally, so it is made out of combat only, it passes only where no block was heard, and a
-- refusal is asked again once a chance.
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

-- A blocked call, heard inside our own: it is that call's.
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

-- The spells whose item target destroys the item, DestroyAdapter.lua's METHOD_SPELLS
-- (Disenchant, Prospecting, Milling). Every other spell's target (an enchant, Feed Pet, Pick
-- Lock) passes to the held stack.
B.DESTROY_SPELLS = { 13262, 31252, 51005 }

-- The client's reading of the current spell, read as DestroyAdapter.lua reads it.
function B.currentSpellReader()
    local ns = rawget(_G, "C_Spell")
    if type(ns) == "table" and callable(ns.IsCurrentSpell) then return ns.IsCurrentSpell end
    local f = rawget(_G, "IsCurrentSpell")
    return callable(f) and f or nil
end

-- Whether the guard stands now, and which reading decided, read in an order where a read that
-- fails never blocks ordinary use: a targeting cursor (SpellIsTargeting) plainly down stands none
-- ("none"), and one that cannot be read stands none either ("unread-targeting": nothing says a
-- spell waits). With it plainly up, an item target (SpellCanTargetItem, SpellCanTargetItemID,
-- which ContainerFrameItemButton_OnClick asks before it uses the item) plainly refused by both
-- stands none ("none"); else one of B.DESTROY_SPELLS plainly current guards ("destroy"), all of
-- them plainly not current stand none ("other"), and a current spell that cannot be read guards
-- ("unread"), which so stands only while a targeting cursor is certainly up.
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

-- The reading now; a targeting cursor that cannot be read is told to the trace once each time
-- it starts.
function B.targeting()
    local on, why = B.targetRead()
    if why == "unread-targeting" and B.targetWhy ~= why then B.trace("target", "read", why) end
    B.targetWhy = why
    return on
end

-- ── Sell All Junk ───────────────────────────────────────────────────────────

-- Whether the client leaves the bag out of Sell All Junk (the bag menu's flag:
-- GetBackpackSellJunkDisabled, GetBagSlotFlag ExcludeJunkSell); a read that fails does not.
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

-- Whether a held grey may stand: the lock on, and a lock stored or none that can be counted.
function B.locking() return B.on() and B.lockCount() ~= 0 end

-- Whether a grey the player keeps (Bag space's Keep) holds the junk sale back: a kept list that
-- reads and is not empty, and the merchant panel's own Sell all there for the other greys
-- (VendorHistory.lua). With the lock on or off, and whether or not that panel is open.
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

-- The carried stacks Sell All Junk may not take, being locked or, marked `kept`, the player's to
-- keep: poor quality with a sale value (ContainerFrameItemButtonMixin:UpdateJunkItem), outside a
-- bag the player left out. Each { bag, slot, name, kept }. While any lock may stand it fails
-- closed: a bag, slot or quality it cannot read is listed as a held grey with no name (and no
-- slot where the bag was not read). A kept grey is only ever one that reads.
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

-- Whether the player keeps the item a container answer names.
function B.kept(info)
    local id = BBB.PlainValue(info.itemID)
    if id == nil then return false end
    local ok, known = pcall(BBB.VendorSellKeptKnown, BBB, id)
    return ok and known == true
end

-- A stack's name for the junk cover's hover, from its container answer.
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

-- A cover of ours over a button that would sell every carried grey, made hidden: it takes the
-- press and the hover, flashes the padlocks of the locked stacks it would sell and names every
-- stack that holds it back. `where` names the button for the trace.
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

-- The cover over Blizzard's Sell All Junk button, made on first need.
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

-- The game's Sell All Junk question (MerchantFrame_OnSellAllJunkButtonClicked's
-- GENERIC_CONFIRMATION, its data naming the merchant's own confirm or its text) on screen now,
-- `extra` (a dialog frame in its own show) among them where it is one.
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
    -- No list of the shown dialogs: every question frame on screen, by name and as hooked.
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

-- A dialog's accept button (GameDialogMixin:GetButton1), or nil.
function B.acceptOf(dialog)
    if not callable(dialog.GetButton1) then return nil end
    local ok, button = pcall(dialog.GetButton1, dialog)
    return ok and type(button) == "table" and button or nil
end

-- The cover over a Sell All Junk question's accept, made on first need. An open question is
-- covered, not hidden: StaticPopup_Hide runs the dialog's OnHide (StaticPopup_OnHide, then
-- StaticPopup_CollapseTable's write to the shared shownDialogFrames list) in the caller's
-- taint, which Blizzard's own comment there names.
function B.acceptCover(button)
    local cover = B.accepts[button]
    if cover ~= nil then return cover or nil end
    cover = B.junkFrame(button, "accept") or false
    B.accepts[button] = cover
    return cover or nil
end

-- Every frame the game shows a question in, its show and hide heard from load. A
-- GENERIC_CONFIRMATION takes only a frame of StaticPopup_Show's pool (StaticPopup.lua's
-- dialogFrames: it has no reserved frame), which every non-reserved dialog joins at its own load
-- through StaticPopup_AddDialog (GameDialogMixin:OnLoad): StaticPopup1 to 4 of GameDialog.xml,
-- before any addon. StaticPopup_Show hides the frame it takes where it shows and then calls its
-- Show, so its OnShow runs on every show, however the question was opened.
function B.hookDialog(dialog)
    if type(dialog) ~= "table" or not callable(dialog.HookScript) or B.hooked[dialog] then return end
    B.hooked[dialog] = { dialog = true }
    pcall(dialog.HookScript, dialog, "OnShow", function(self) pcall(B.junkFallback, self) end)
    pcall(dialog.HookScript, dialog, "OnHide", function(self) pcall(B.dialogGone, self) end)
end

-- A question frame hidden takes its accept's cover with it, so the frame's next question
-- starts bare until its own show asks.
function B.dialogGone(dialog)
    local accept = B.acceptOf(dialog)
    local cover = accept and B.accepts[accept]
    if cover then
        pcall(cover.Hide, cover)
        B.untip(cover)
    end
end

-- StaticPopup1 onwards as they stand, and any frame joining the pool later.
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
    -- The locked stacks under their word, then the kept ones under theirs.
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
        -- The game's button does nothing here: which press sells the rest.
        pcall(tip.AddLine, tip, B.label("ITEM_LOCK_JUNK_KEPT", "Sell all in BootyBayBroker skips it."),
            mid[1], mid[2], mid[3])
    end
    pcall(tip.Show, tip)
    B.tipOwner = cover
end

-- While Sell All Junk would sell a locked stack or one the player keeps, a cover stands over the
-- accept of each of its questions on screen (`extra`, a frame in its own show, among them),
-- whatever the merchant session reads, and over its button while a merchant may be open. The
-- button's cover is its child, so it leaves and comes back with the button (the Buyback tab
-- hides it).
function B.paintJunk(extra)
    -- With no lock that stands and nothing kept, no grey is held back: whatever stands comes
    -- down and nothing is read.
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
    local session = B.junkSession()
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

-- Whether a merchant's session may be open for Sell All Junk: its window may show, or the game
-- says the player deals with a merchant (C_PlayerInteractionManager), as with a bag addon that
-- hides the window and keeps the session, where SellAllJunkItems still sells. A reading that
-- cannot be made plain may be open.
function B.junkSession()
    if B.merchantShown() then return true end
    local manager, enum = rawget(_G, "C_PlayerInteractionManager"), rawget(_G, "Enum")
    local kinds = type(enum) == "table" and enum.PlayerInteractionType or nil
    if type(manager) ~= "table" or not callable(manager.IsInteractingWithNpcOfType)
        or type(kinds) ~= "table" or type(kinds.Merchant) == "nil" then
        return false
    end
    local ok, dealing = pcall(manager.IsInteractingWithNpcOfType, kinds.Merchant)
    if not ok then return true end
    local plain, value = B.plain(dealing)
    return not plain or value == true
end

-- Where the junk lane's paint fails while any lock may stand, its covers stand: over the
-- button and over each question's accept it can find. A kept grey alone covers nothing then.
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

-- The bag menu's Sell All Junk exclusion, heard once per setter: the covers follow a bag let
-- back into the sale.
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

-- On screen: IsVisible where the frame has it, since a window a bag addon holds under a
-- hidden parent answers IsShown and is on nobody's screen.
function B.visible(frame)
    if type(frame) ~= "table" then return false end
    local read = frame.IsVisible
    if not callable(read) then read = frame.IsShown end
    if not callable(read) then return false end
    local ok, answer = pcall(read, frame)
    return ok and BBB.PlainValue(answer) == true
end

-- Blizzard's bag windows: the merged bag and the pooled ContainerFrameN.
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

-- A window on screen that enumerates its item buttons. A window Blizzard has not sized is
-- left: its GetBagSize writes the size, and a write from here would taint it.
function B.onScreen(frame)
    return B.visible(frame) and callable(frame.EnumerateValidItems)
        and type(frame.size) == "number"
end

-- Each item button the frame lists, to visit until it answers true; true where one did.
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

-- Which cover of ours stands over the button for the stack it shows now ("pick", "guard" or
-- "cover"), or nil: what the refusal cursor asks, so it is never shown where a click still
-- reaches the game (a stack no cover stands on). Another addon's button is answered by
-- ItemLockReach.lua's roaming covers (B.foreignCover, where that file loaded).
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

-- Whether held stacks wear the merchant's cover now: a merchant that may be open and an
-- interface not known to be the gamepad's (a style that cannot be read keeps them).
function B.covering()
    return B.merchantShown() and B.style ~= "gamepad"
end

-- The item button's hover, heard once per button: in the mode the stack under the pointer
-- shows what a click there does.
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

-- One button as its slot stands now: a pick cover where the mode is on and it holds a carried
-- stack; a padlock where it holds a lock's own stack, open under the pointer in the mode, and a
-- faint one over a free stack under the pointer there; and over a held stack with no pick cover
-- the guard while a spell waits for an item target, else the merchant cover at a merchant (in
-- the mode too, failing closed where the pick cover could not be made or the slot not read).
-- What stops a click comes first and the look after it, each part of the look protected, so
-- a look that fails leaves the stack covered.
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

-- The guard or the merchant cover over a held stack with no pick cover, else neither.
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

-- A button whose paint raised: at a merchant or under a destroying spell's target its stack is
-- covered as a held one is, read or not.
function B.failButton(button, cover)
    B.stamp[button] = B.walk
    local frame = B.targeted and B.guard(button) or (cover and B.cover(button)) or nil
    if not frame then return end
    local bag, slot = B.slotOf(button)
    B.shownFor[frame] = bag and { bag = bag, slot = slot, guid = B.guidAt(bag, slot) } or nil
    if not B.targeted then B.passing(frame) end
    pcall(frame.Show, frame)
end

-- Why the mode cannot stand now, or nil. A mode no bag window turned on has no host to lose.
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
    -- What this walk did not light goes dark, its covers with it.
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

-- The game's questions that delete the item on the cursor (GameDialogDefs.lua).
B.DELETE_QUESTIONS = { "DELETE_ITEM", "DELETE_GOOD_ITEM", "DELETE_QUEST_ITEM", "DELETE_GOOD_QUEST_ITEM" }

-- Whether one of the delete questions is on screen.
function B.deleteAsked()
    local visible = rawget(_G, "StaticPopup_Visible")
    if not callable(visible) then return false end
    for _, which in ipairs(B.DELETE_QUESTIONS) do
        local ok, name = pcall(visible, which)
        if ok and type(name) ~= "nil" then return true end
    end
    return false
end

-- The switch turned on in the middle of a visit: what the merchant's open, a destroying spell's
-- target and the delete question would have done had it been on then.
function B.switchedOn()
    if B.merchantShown() then
        B.merchantOpened()
    elseif B.targeting() then
        B.run()
    end
    if B.deleteAsked() then B.springSoon("delete") end
end

-- The lock switched off: the mode ends and every frame of ours comes down, once; until it is on
-- again a walk reads nothing.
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

-- The walk now. One that fails leaves no padlock and ends the mode, but never takes a
-- merchant cover, a guard or the junk cover away while its cause may stand: it fails closed.
-- A recovery that fails too ends the mode and leaves every cover where it stood.
function B.run()
    B.pending = false
    if pcall(B.paint) then return end
    if not pcall(B.recover) and B.choosing then pcall(B.quit, "paint_failed", true) end
end

function B.recover()
    for button in pairs(B.lit) do B.hidePadlock(button) end
    local merchant = B.merchantShown()
    local targeting = B.targeting()
    B.coverNow, B.targeted = merchant, targeting
    if merchant or targeting then B.fallback(targeting) end
    if not merchant then B.hideCovers() end
    if not targeting then B.hideGuards() end
    B.junkFallback()
    if B.choosing then B.quit("paint_failed", merchant or targeting) else B.rewatch() end
end

-- After a failed walk at a merchant or under a destroying spell's target: each stack that may be
-- held takes the guard (under the target) or the merchant cover, and a pick cover goes only from
-- a stack now covered or read free.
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

-- Marks this frame as one whose walk painted a window, so Blizzard's paint pass later in it
-- paints only its own; the mark goes on the next. A walk that painted no window marks none,
-- and arms nothing.
function B.walkedNow()
    if B.walked then return end
    B.walked = true
    if not BBB.ClientAfter(0, B.nextFrame) then B.walked = false end
end

function B.nextFrame() B.walked = false end

-- Whether one of Blizzard's bag windows is on screen.
function B.bagsShown()
    for _, frame in ipairs(B.frames()) do
        if B.visible(frame) then return true end
    end
    return false
end

-- A repaint where one of Blizzard's bag windows is on screen.
function B.requestShown()
    if B.on() and B.bagsShown() then B.request() end
end

-- Repaint on the next frame, however many callers ask before it; a walk that runs before
-- then answers them all.
function B.request()
    if B.pending then return end
    B.pending = true
    if not BBB.ClientAfter(0, B.later) then B.run() end
end

function B.later()
    if B.pending then B.run() end
end

-- Blizzard's paint pass on one window: the walk in that pass, since a pooled button it
-- dealt another slot would carry the last slot's padlock and cover until the next frame; a
-- window whose pass follows another walk in the same frame paints its own buttons now and
-- leaves the rest to the next frame's walk, unless the input style or the spell's target moved
-- since that walk, which every window's covers read: then every window is walked now. Off, a
-- pass paints nothing; the first after the switch walks, which takes the bags down.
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

-- While a merchant may be open, the mode is on or a guard stands, the input style and the
-- spell's target are read every frame, so turning the gamepad interface on or off moves the
-- covers at once and a guard never outlives its spell by more than a frame; in the mode so
-- are a window that mutes it and the host's place, either of which ends it.
function B.watchStyle()
    if B.styleRead() ~= B.style or B.targeting() ~= B.targeted
        or (B.choosing and (B.muted() or (B.host ~= false and B.place(B.host) == nil))) then
        B.run()
    end
end

function B.watch(on)
    local frame = B.listener
    if frame then pcall(frame.SetScript, frame, "OnUpdate", on and B.watchStyle or nil) end
end

function B.rewatch()
    B.watch(B.on() and (B.choosing or B.targeted or B.merchantShown()))
end

-- The merchant shut: every merchant cover goes now, then the walk.
function B.merchantGone()
    B.hideCovers()
    if B.junk then pcall(B.junk.Hide, B.junk) end
    B.rewatch()
    if B.on() then B.request() end
end

-- ── D14: the spring-back ────────────────────────────────────────────────────

-- The (bag, slot) an ItemLocation names, or nil for none (a worn item's) or a secret.
function B.bagSlot(location)
    if type(location) ~= "table" or not callable(location.GetBagAndSlot) then return nil end
    local ok, bag, slot = pcall(location.GetBagAndSlot, location)
    if not ok then return nil end
    local plainBag, b = B.plain(bag)
    local plainSlot, s = B.plain(slot)
    if not plainBag or not plainSlot or not whole(b) or not whole(s) then return nil end
    return b, s
end

-- Whether the cursor reads empty, plainly.
function B.cursorEmpty()
    if not callable(rawget(_G, "CursorHasItem")) then return false end
    local ok, has = B.ask("CursorHasItem")
    return ok and has == false
end

-- The slot the item on the cursor came from: the cursor's own read where it names one, else
-- (a split's part, which names none) the slot the pickup that filled the cursor named.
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

-- A held stack on the cursor goes back where it came from, read again when it runs: while a
-- merchant may be open, and for the delete question wherever it is asked.
function B.springBack(route, bag, slot)
    if (route ~= "delete" and not B.merchantShown()) or B.returning() then return end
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

-- The spring-back on the next frame, for a cursor filled any way the post-hooks below do not
-- see and for the delete question: CURSOR_CHANGED and DELETE_ITEM_CONFIRM are heard inside the
-- client's own call, where clearing the cursor is not done. The flag stands until the run is
-- over, so the run's own clear asks for no second; the delete question asked while one waits
-- turns the waiting one into the delete question's, which runs wherever it is asked.
function B.springSoon(route)
    if not B.on() then return end
    route = route or "soon"
    if B.springing then
        if route == "delete" then B.springRoute = "delete" end
        return
    end
    if route ~= "delete" and not B.merchantShown() then return end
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

-- A held stack the player picks up or splits at a merchant goes back once the client's call
-- has returned, before anything else the same input does can drop it on the merchant. The
-- slot the call names is kept while the cursor holds what it took.
B.PICKUPS = { "PickupContainerItem", "SplitContainerItem" }

-- A split always takes from its own slot onto an empty cursor (Blizzard opens the split window
-- only then); a pickup names the cursor's source only where the cursor was empty before it.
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

-- The game's coin cursor over a stack at a merchant (ShowContainerSellCursor, asked from the
-- item button's OnEnter and OnUpdate): kept for the button under the pointer, which our hover
-- hook names after the game's own OnEnter has run.
function B.sellCursor(bag, slot)
    if not B.on() then
        B.asked = nil
        return
    end
    B.asked = whole(bag) and whole(slot) and { bag = bag, slot = slot } or nil
    B.refuseCursor(B.hover)
    if callable(B.foreignHover) then pcall(B.refuseCursor, B.foreignHover()) end
end

-- Whether the game shows its coin cursor over a bag item now: never while a spell targets or
-- the dress-up modifier is held (ContainerFrameItemButtonMixin:OnEnter), and the refusal is not
-- drawn over an item on the cursor or the merchant's repair cursor (InRepairMode). A reading that
-- cannot be made plain answers no, so the game's own cursor stands.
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

-- Over a stack the game just asked its coin cursor for, where a cover of ours stands
-- (B.coveredFor): the refusal cursor the merchant shows for a purchase it refuses
-- (MerchantFrame.lua's BUY_ERROR_CURSOR) over a merchant cover or guard, and none at all over
-- the mode's pick cover. Anywhere else, and wherever the game shows no coin now, the game's
-- cursor stands.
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

-- Blizzard's paint pass, the window's show (the pass can wait there on item data, with the
-- buttons already dealt), its hide and its re-deal of a window already shown
-- (ContainerFrameMixin:UpdateItemSlots, which ContainerFrame_GenerateFrame calls before the
-- show and OpenBag_Individual's forced open on a shown window with no show at all), each
-- hooked once. The hide of the window whose button turned the mode on ends the mode unless the
-- window is back by the next frame.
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

-- The covers stand in the frame the merchant opens, before any click can reach a stack. With the
-- lock off only the junk sale's do, for a grey the player keeps.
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

-- The host's hide ends the mode on the next frame where the host is not back: a bag equipped
-- or removed closes the merged bag and opens it again in one call
-- (ContainerFrameSettingsManager:OnBagContainerUpdate).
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

-- A bag event at a merchant or under a spell's target: the covers move with the stacks in that
-- event, before any click of the next frame can reach a held stack whose button last showed
-- another.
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
    -- A spell's item target that came with no CURRENT_SPELL_CAST_CHANGED is read here too.
    CURSOR_CHANGED = function()
        if not B.on() then return end
        if B.cursorEmpty() then B.source = nil end
        B.springSoon("soon")
        if B.targeting() ~= B.targeted and (B.merchantShown() or B.bagsShown()) then B.run() end
    end,
    -- Dragged out of the bags, a held stack goes back before the game's question can be
    -- answered: each delete dialog hides itself once the cursor is empty (GameDialogDefs.lua).
    DELETE_ITEM_CONFIRM = function() B.springSoon("delete") end,
    -- A spell that waits for an item target (Blizzard's bag hears the same event to open the
    -- bags for it, ContainerFrame.lua's CURRENT_SPELL_CAST_CHANGED): the guards stand at once
    -- where it destroys.
    CURRENT_SPELL_CAST_CHANGED = function()
        if B.on() and B.targeting() ~= B.targeted then B.run() end
    end,
    ADDON_ACTION_BLOCKED = function() B.heardBlock() end,
    -- Combat ends the mode before the lockdown starts; no restricted call is made after it.
    -- Outside the mode its button dims.
    PLAYER_REGEN_DISABLED = function()
        B.fighting = true
        if B.choosing then B.stop("combat") else B.requestShown() end
    end,
    -- A pass-through refused in combat is set now, and the button is lit again.
    PLAYER_REGEN_ENABLED = function()
        B.fighting = false
        B.chance = B.chance + 1
        if not B.on() then return end
        if B.merchantShown() then B.request() else B.requestShown() end
    end,
    PLAYER_LEAVING_WORLD = function()
        if B.choosing then B.stop("world") end
    end,
}
for _, event in ipairs(B.MUTING_EVENTS) do B.EVENTS[event] = B.requestShown end

-- Events not every client publishes, each with its handler: registered, and so heard, only
-- where the client confirms it. Without the bag menu's flag event the junk cover repaints on
-- the menu's own setters (B.hookJunk) and the other events.
B.CONFIRMED_EVENTS = {
    -- A bag let back into Sell All Junk (or left out) from the bag menu.
    BAG_SLOT_FLAGS_UPDATED = function() B.paintJunk() end,
    [B.STYLE_EVENT] = B.requestShown,
}

-- What the client says of the event (C_EventUtils.IsEventValid): true or false where it
-- answers plainly, nil where it publishes no such call, the call raised or it answered a secret.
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
            -- Every client publishes these: each is registered unless the client denies it.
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
    -- A Keep or Stop keeping, and the merchant panel's own switch, move no bag.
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
            -- What is held at a merchant or under a spell's target is covered in the call that
            -- changed it, whoever changed it; elsewhere the next frame's walk paints it. A walk
            -- this call already ran painted it.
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

-- The lock under another addon's bags (ItemLockReach.lua) takes this file's private table.
BBB._itemLockBagsShared = B
