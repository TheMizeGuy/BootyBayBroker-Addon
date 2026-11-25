-- ItemLockReach.lua — the item lock where another addon draws the bags, Retail and WoW Forever
-- (`_Mainline.toc` alone lists it). Every bag addon's live item buttons are built from Blizzard's
-- ContainerFrameItemButtonTemplate and fill the game's tooltip through
-- GameTooltip:SetBagItem(bag, slot) on hover, as Blizzard's own do, and a cached view through
-- SetHyperlink; a post-hook on SetBagItem names the frame under the pointer, and where that frame
-- answers the template's GetBagID and GetID (the slot its own click uses) and they name a carried
-- slot, it is a bag item button of another addon's. Any other tooltip owner (Blizzard's equipment
-- flyout, the auction house's sell slot) is left alone. While the pointer stays on that button,
-- one frame of ours of each kind
-- lies over it, parented to UIParent and never to it: the pick cover while the lock mode is on,
-- the guard while a spell waits for an item target and the merchant cover at a merchant, each of
-- the two over a held stack alone, and a padlock over a lock's own stack (in the mode, what a
-- click does). Baganator and EllesmereUI's bags draw the padlock in their own buttons through
-- their public calls. The mode starts with no bag button of ours from `/bbb lock` or Settings'
-- press, and a frame of ours near the top of the screen shows it is on and ends it. Blizzard's
-- own bag buttons are ItemLockBags.lua's alone: nothing here is made for them. Bagnon's Clean Up,
-- which calls the sort through a reference of its own, tells the put-back through its
-- inventory's ServerSort. Not a price surface.
--
-- What it costs: a roaming cover takes every mouse button (letting the others through is a call
-- the client restricts in combat), so at a merchant a left click on a locked stack in another
-- addon's bags does nothing where it would pick it up. One button that stands for several stacks
-- (Baganator's grouping) acts for the one slot it names. A bag addon whose hover never calls
-- SetBagItem gets no cover.

local _, BBB = ...

local B = BBB._itemLockBagsShared
BBB._itemLockBagsShared = nil
if type(B) ~= "table" then return end

local R = {
    -- Levels over the hovered button: the covers over its children (EllesmereUI's text overlay
    -- stands 3 over it), the padlock over the covers.
    RAISE = 10, MARK_RAISE = 11, LEVEL_CEILING = 10000,
    -- A button taller than this in its own units is no item button nor list row: nothing lies
    -- over it. A list row is as wide as its window (EllesmereUI's List rows are 456 units).
    MAX_HEIGHT = 100,
    -- How far up a frame's parents are walked: for one of Blizzard's bag windows, or for the
    -- tooltip's owner a focused button hangs under.
    PARENTS = 8,
    -- The covers, in the order one is chosen where several apply.
    KINDS = { "pick", "guard", "merchant" },
    -- The Done frame: its top under the screen's top-centre widgets, its height and insets.
    DONE_TOP = 80, DONE_HEIGHT = 22, DONE_PAD = 6, DONE_GAP = 4,
    BAGANATOR_ID = "bootybaybroker_lock",
    EUI_NAME = "BootyBayBroker",
    -- The integrations' loads, the windows whose open or close changes whether the mode may
    -- start, and (REPAINT) what changes a cover's rule, each repainting a standing hover in its
    -- own event: a merchant, a spell's target, the cursor, a stack moved in the bags.
    EVENTS = { "ADDON_LOADED", "PLAYER_LOGIN", "BAG_UPDATE", "BAG_UPDATE_DELAYED",
        "MERCHANT_SHOW", "MERCHANT_CLOSED", "CURRENT_SPELL_CAST_CHANGED", "CURSOR_CHANGED",
        "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "AUCTION_HOUSE_SHOW",
        "AUCTION_HOUSE_CLOSED", "MAIL_SHOW", "MAIL_CLOSED", "TRADE_SHOW", "TRADE_CLOSED" },
    REPAINT = { BAG_UPDATE = true, BAG_UPDATE_DELAYED = true, MERCHANT_SHOW = true,
        MERCHANT_CLOSED = true, CURRENT_SPELL_CAST_CHANGED = true, CURSOR_CHANGED = true },
    kinds = setmetatable({}, { __mode = "k" }),   -- tooltip owner -> "blizzard" or "foreign"
    marks = setmetatable({}, { __mode = "k" }),   -- their button -> our padlock frame in it
    covers = {},    -- kind -> the roaming cover, or false where it could not be made
    -- The hovered button and the slot its GetBagID and GetID name, read again at every paint.
    owner = nil, bag = nil, slot = nil,
    shown = nil,    -- { kind, bag, slot, guid } of the cover up
    ctx = {},       -- what the last paint read: covering, targeted, choosing
    listeners = {},
    stale = false,  -- a repaint of the bag addons' padlocks waits for combat's end
    marksOn = nil,  -- whether the lock was on at the last repaint of their padlocks
}

local function callable(value) return type(value) == "function" end

local function whole(value)
    return type(value) == "number" and value == value and value ~= math.huge
        and value ~= -math.huge and value == math.floor(value)
end

function R.index(object, key) return object[key] end

-- A method of a frame of another's, called: its plain answer, or nil where it is absent, raised
-- or answered a secret.
function R.read(frame, name, ...)
    if type(frame) ~= "table" then return nil end
    local ok, fn = pcall(R.index, frame, name)
    if not ok or not callable(fn) then return nil end
    local done, value = pcall(fn, frame, ...)
    if not done then return nil end
    return BBB.PlainValue(value)
end

-- Whether the pointer is on the button: inside it and inside the nearest frame that clips it (a
-- scroll frame's visible part), and the mouse's focus (GetMouseFoci) on it, on a frame of its own
-- or on a cover of ours, so a frame over part of it (the bag's header over a row scrolled half
-- out) takes the pointer from it. No focus at all is none; where the list cannot be read the
-- button's own IsMouseMotionFocus decides.
function R.over(owner)
    return R.read(owner, "IsVisible") == true and R.read(owner, "IsMouseOver") == true
        and R.inClip(owner) and R.focused(owner)
end

-- Whether the pointer is inside the nearest frame over the button that clips its children; true
-- where none is found or its answer cannot be read.
function R.inClip(owner)
    local up = R.read(owner, "GetParent")
    for _ = 1, R.PARENTS do
        if type(up) ~= "table" then return true end
        if R.read(up, "DoesClipChildren") == true or R.read(up, "GetObjectType") == "ScrollFrame" then
            return R.read(up, "IsMouseOver") ~= false
        end
        up = R.read(up, "GetParent")
    end
    return true
end

function R.foci()
    local fn = rawget(_G, "GetMouseFoci")
    if not callable(fn) then return nil end
    local ok, list = pcall(fn)
    if not ok or type(list) ~= "table" then return nil end
    return list
end

-- Whether `frame` is `root` or hangs under it.
function R.within(frame, root)
    local up = frame
    for _ = 1, R.PARENTS do
        if up == root then return true end
        up = R.read(up, "GetParent")
        if type(up) ~= "table" then return false end
    end
    return false
end

function R.focused(owner)
    local list = R.foci()
    if list == nil then return R.read(owner, "IsMouseMotionFocus") ~= false end
    for _, frame in ipairs(list) do
        if type(frame) == "table" and (R.within(frame, owner) or R.ours(frame)) then return true end
    end
    return false
end

function R.ours(frame)
    if frame == R.mark then return true end
    for _, cover in pairs(R.covers) do
        if cover == frame then return true end
    end
    return false
end

-- The frame a cover lies over for the tooltip's owner, and the frame that names its slot: the
-- owner where it answers the template's GetBagID and GetID; else the frame under the mouse that
-- does and hangs under the owner (BetterBags' List rows name their holder as the owner); else,
-- where the owner takes the click itself, the whole owner with the child that names the slot (a
-- list row whose icon alone answers). Nil for anything else.
function R.buttonOf(owner)
    if owner == rawget(_G, "UIParent") or owner == rawget(_G, "WorldFrame") then return nil end
    local cover, source = owner, owner
    if B.slotOf(owner) == nil then
        cover, source = nil, nil
        for _, frame in ipairs(R.foci() or {}) do
            if type(frame) == "table" and B.slotOf(frame) ~= nil and R.within(frame, owner) then
                cover, source = frame, frame
                break
            end
        end
        if cover == nil and R.read(owner, "IsMouseClickEnabled") == true then
            local child = R.slotChild(owner, 2)
            if child ~= nil then cover, source = owner, child end
        end
    end
    if cover == nil or not R.buttonLike(cover) then return nil end
    return cover, source
end

-- The first frame under `frame`, `depth` levels down at most, that answers a bag slot.
function R.slotChild(frame, depth)
    local ok, kids = pcall(function() return { frame:GetChildren() } end)
    if not ok then return nil end
    for _, kid in ipairs(kids) do
        if type(kid) == "table" and B.slotOf(kid) ~= nil then return kid end
    end
    if depth > 1 then
        for _, kid in ipairs(kids) do
            local found = type(kid) == "table" and R.slotChild(kid, depth - 1) or nil
            if found then return found end
        end
    end
    return nil
end

-- Whether the frame hangs under one of Blizzard's bag windows, whose buttons ItemLockBags.lua
-- serves; read once a frame.
function R.blizzard(owner)
    local kind = R.kinds[owner]
    if kind ~= nil then return kind == "blizzard" end
    local windows = {}
    for _, window in ipairs(B.frames()) do windows[window] = true end
    local up, found = owner, false
    for _ = 1, R.PARENTS do
        if windows[up] then
            found = true
            break
        end
        up = R.read(up, "GetParent")
        if type(up) ~= "table" then break end
    end
    R.kinds[owner] = found and "blizzard" or "foreign"
    return found
end

function R.buttonLike(owner)
    if owner == rawget(_G, "UIParent") or owner == rawget(_G, "WorldFrame") then return false end
    local w, h = R.read(owner, "GetWidth"), R.read(owner, "GetHeight")
    return type(w) == "number" and type(h) == "number" and w > 0 and h > 0
        and h <= R.MAX_HEIGHT
end

-- ── The hover ───────────────────────────────────────────────────────────────

-- GameTooltip:SetBagItem, after the client ran it: a bag item button of another addon's showing
-- a carried slot is the hover the covers follow. The slot is the button's own (GetBagID, GetID),
-- the one ContainerFrameItemButton_OnClick uses. Any other fill ends the hover only where the
-- pointer has left its button: a fill by something else under the pointer leaves the cover.
-- A refresh of the hover that stands (the same button showing the same slot) does nothing: the
-- events and the lock's changes repaint it.
function R.filled(tooltip)
    -- The lock switched off: no hover is followed and nothing is read.
    if not B.on() then
        if R.owner ~= nil then R.leave() end
        return
    end
    local owner = R.read(tooltip, "GetOwner")
    if owner ~= nil and owner == R.owner then
        local b, s = B.slotOf(R.source or owner)
        if b ~= nil and b == R.bag and s == R.slot then return end
    end
    local cover, source
    if type(owner) == "table" and not R.blizzard(owner) then cover, source = R.buttonOf(owner) end
    local bag, slot
    if source ~= nil then bag, slot = B.slotOf(source) end
    if bag == nil or not B.carried(bag) then
        if R.owner ~= nil and not R.over(R.owner) then R.leave() end
        return
    end
    if cover == R.owner and source == R.source and bag == R.bag and slot == R.slot then return end
    if cover ~= R.owner then R.leave() end
    R.owner, R.source = cover, source
    R.paint()
end

function R.leave()
    R.owner, R.source, R.shown, R.laid, R.marked, R.markedLook = nil, nil, nil, nil, nil, nil
    if R.lifted then
        pcall(B.ink, R.lifted, nil)
        R.lifted = nil
    end
    for _, frame in pairs(R.covers) do
        if frame then pcall(frame.Hide, frame) end
    end
    if R.mark then
        B.hidePadlock(R.mark)
        pcall(R.mark.Hide, R.mark)
    end
    R.watch(false)
end

-- The hovered frame as its slot stands now: the cover its rule asks for, or none, and the
-- padlock.
function R.paint()
    local owner = R.owner
    if owner == nil then return end
    if not B.on() then return R.leave() end
    if not R.over(owner) then return R.leave() end
    local bag, slot = B.slotOf(R.source or owner)
    if bag == nil or not B.carried(bag) then return R.leave() end
    R.bag, R.slot = bag, slot
    local held, occupied = B.held(bag, slot), B.occupied(bag, slot)
    local covering, targeted, choosing = B.covering(), B.targeting(), B.choosing == true
    R.ctx.covering, R.ctx.targeted, R.ctx.choosing = covering, targeted, choosing
    local want = {
        pick = choosing and occupied and B.on() and not B.muted(),
        guard = held and targeted,
        merchant = held and covering,
    }
    -- The first that applies and could be made: a held stack stays covered where the pick
    -- cover could not be.
    local kind
    for _, name in ipairs(R.KINDS) do
        if want[name] and R.cover(name) then
            kind = name
            break
        end
    end
    for _, name in ipairs(R.KINDS) do
        local frame = R.covers[name]
        if frame and name ~= kind then pcall(frame.Hide, frame) end
    end
    local was = R.shown and R.shown.kind or nil
    if kind then
        local frame = R.covers[kind]
        local laid = R.laid
        -- Laid only where the button, the kind or the slot changed (or the frame was hidden).
        if laid == nil or laid.kind ~= kind or laid.owner ~= owner or laid.bag ~= bag
            or laid.slot ~= slot or not B.visible(frame) then
            R.lay(frame, owner, R.RAISE)
            if kind == "pick" then B.layPick(frame) end
            pcall(frame.Show, frame)
            R.laid = { kind = kind, owner = owner, bag = bag, slot = slot }
            B.traceRect("foreign", "owner", owner)
            B.traceRect("foreign", "cover", frame)
        end
        R.shown = { kind = kind, bag = bag, slot = slot, guid = B.guidAt(bag, slot) }
    else
        R.shown, R.laid = nil, nil
    end
    if kind ~= was then R.sellCursor(bag, slot) end
    local marked = R.paintMark(owner, held and B.own(bag, slot), choosing and occupied)
    -- Each frame only while a frame of ours stands over the button or a rule could raise one.
    R.watch(kind ~= nil or marked or covering or targeted or choosing)
end

-- The game's coin cursor asked again for the hovered stack once its cover came or went under the
-- pointer at a merchant: the bag window's post-hook on it shows the refusal over a cover
-- (B.coveredFor, through B.foreignCover), so the cursor follows the cover in that frame and not
-- at the tooltip's next refresh.
function R.sellCursor(bag, slot)
    if not B.merchantShown() then return end
    -- None where the game shows no coin (the bag window's reading: a spell targeting, the
    -- dressing room's key), with an item on the cursor, or in the merchant's repair mode, each
    -- read that fails counting as one.
    if not callable(B.coinCursorShows) or not B.coinCursorShows() or B.cursorBusy() then return end
    if callable(rawget(_G, "InRepairMode")) then
        local ok, repairing = B.ask("InRepairMode")
        if not ok or repairing ~= false then return end
    end
    local ns = rawget(_G, "C_Container")
    if type(ns) == "table" and callable(ns.ShowContainerSellCursor) then
        pcall(ns.ShowContainerSellCursor, bag, slot)
    end
end

-- Which roaming cover stands over `button` for the stack it shows now, in the bag window's
-- words ("pick", "guard", "cover"), or nil: what its refusal cursor asks (B.coveredFor).
function R.coverOver(button)
    local shown = R.shown
    if button == nil or button ~= R.owner or shown == nil then return nil end
    local frame = R.covers[shown.kind]
    if not frame or not B.visible(frame) then return nil end
    local bag, slot = B.slotOf(R.source or button)
    if bag ~= shown.bag or slot ~= shown.slot then return nil end
    return shown.kind == "merchant" and "cover" or shown.kind
end

-- The padlock over the hovered frame: a lock's own stack wears it (in the mode with its shackle
-- lifted: a click unlocks), a free stack in the mode a faint one (a click locks). None where a
-- bag addon draws ours in its own button.
function R.paintMark(owner, own, choosing)
    local look
    if own then
        look = choosing and "open" or "held"
    elseif choosing then
        look = "ghost"
    end
    local drawn = R.marks[owner]
    local theirs = drawn ~= nil and B.visible(drawn)
    -- The bag addon's own padlock is a frame of ours: in the mode it lifts its shackle too.
    if theirs and look == "open" then
        if B.ink(drawn, "open") then R.lifted = drawn end
    elseif R.lifted ~= nil then
        pcall(B.ink, R.lifted, nil)
        R.lifted = nil
    end
    if look ~= nil and not theirs then
        local mark = R.markFrame()
        if mark then
            if R.marked ~= owner or R.markedLook ~= look or not B.visible(mark) then
                R.lay(mark, owner, R.MARK_RAISE)
                B.ink(mark, look ~= "held" and look or nil)
                pcall(mark.Show, mark)
                R.marked, R.markedLook = owner, look
            end
            return true
        end
    end
    if R.mark then
        B.hidePadlock(R.mark)
        pcall(R.mark.Hide, R.mark)
    end
    R.marked, R.markedLook = nil, nil
    return false
end

-- A roaming frame laid over the owner, in its strata and above it, at its scale; again at every
-- paint, since a raised window moves the owner's level.
function R.lay(frame, owner, raise)
    local strata = R.read(owner, "GetFrameStrata")
    local level = R.read(owner, "GetFrameLevel")
    pcall(frame.SetFrameStrata, frame, type(strata) == "string" and strata or "MEDIUM")
    pcall(frame.SetFrameLevel, frame,
        math.min((whole(level) and level or 0) + raise, R.LEVEL_CEILING))
    local scale = R.read(owner, "GetEffectiveScale")
    local base = R.read(rawget(_G, "UIParent"), "GetEffectiveScale")
    local ratio = 1
    if type(scale) == "number" and type(base) == "number" and scale > 0 and base > 0
        and scale < math.huge and base < math.huge then
        ratio = scale / base
    end
    pcall(frame.SetScale, frame, ratio)
    pcall(frame.ClearAllPoints, frame)
    pcall(frame.SetAllPoints, frame, owner)
end

-- A plain frame of ours on UIParent, hidden; nil where the client cannot make it.
function R.plain(kind)
    local create, parent = rawget(_G, "CreateFrame"), rawget(_G, "UIParent")
    if not callable(create) or type(parent) ~= "table" then return nil end
    local ok, frame = pcall(create, kind or "Frame", nil, parent)
    if not ok or type(frame) ~= "table" or not callable(frame.SetScript) then return nil end
    pcall(frame.Hide, frame)
    return frame
end

-- The roaming cover of the kind, made on first need: it takes every button and leaves the hover
-- to the frame under it; the pick cover wears the mode's outline.
function R.cover(name)
    local made = R.covers[name]
    if made ~= nil then return made or nil end
    R.covers[name] = false
    local frame = R.plain()
    if not frame then return nil end
    local clicks = pcall(frame.SetMouseClickEnabled, frame, true)
    if not clicks then clicks = pcall(frame.EnableMouse, frame, true) end
    if not clicks then return nil end
    pcall(frame.SetMouseMotionEnabled, frame, false)
    if name == "pick" then
        local edges = {}
        for i = 1, 4 do
            local edge = B.part(frame, 0)
            if not edge or not callable(edge.SetHeight) or not callable(edge.SetWidth) then
                return nil
            end
            edges[i] = edge
        end
        B.art[frame] = { edges = edges }
    end
    pcall(frame.SetScript, frame, "OnMouseUp", function(_, mouseButton, upInside)
        pcall(R.clicked, name, mouseButton, upInside)
    end)
    R.covers[name] = frame
    return frame
end

function R.markFrame()
    if R.mark ~= nil then return R.mark or nil end
    R.mark = false
    local frame = R.plain()
    if not frame then return nil end
    pcall(frame.EnableMouse, frame, false)
    R.mark = frame
    return frame
end

-- A click a roaming cover took, the left or right button released over it, judged against the
-- stack it was shown for: in the mode it toggles that stack's lock; over a held stack it flashes
-- the padlock. A cover whose stack changed under it does nothing; the paint then follows.
function R.clicked(name, mouseButton, upInside)
    local shown = R.shown
    if upInside ~= false and (mouseButton == "LeftButton" or mouseButton == "RightButton")
        and shown ~= nil and shown.kind == name
        and B.guidAt(shown.bag, shown.slot) == shown.guid then
        local bag, slot = shown.bag, shown.slot
        if name == "pick" then
            if B.choosing and B.on() and not B.muted() and B.carried(bag)
                and B.occupied(bag, slot) then
                B.trace("pick", bag, slot, B.press(bag, slot) or "none", "foreign")
            end
        elseif B.held(bag, slot) then
            B.trace("cover", bag, slot, mouseButton, "foreign")
            if name == "guard" then B.trace("target", bag, slot, B.targetWhy, "foreign") end
            R.flash()
        end
    end
    R.paint()
end

function R.flash()
    local drawn = R.owner and R.marks[R.owner]
    if drawn and B.visible(drawn) then
        B.play(drawn)
    elseif R.mark then
        B.play(R.mark)
    end
end

-- Each frame while a hover stands: the pointer still on the frame, else the hover ends; the
-- frame dealt another slot, a merchant, a spell's target or the mode come or gone, a paint.
function R.tick()
    local owner = R.owner
    if owner == nil then return R.watch(false) end
    if not R.over(owner) then return R.leave() end
    local b, s = B.slotOf(R.source or owner)
    if b ~= R.bag or s ~= R.slot or B.covering() ~= R.ctx.covering or B.targeting() ~= R.ctx.targeted
        or (B.choosing == true) ~= R.ctx.choosing then
        R.paint()
    end
end

function R.watch(on)
    local frame = R.watcher
    if frame == nil then
        if not on then return end
        local create = rawget(_G, "CreateFrame")
        if not callable(create) then return end
        local ok, made = pcall(create, "Frame")
        if not ok or type(made) ~= "table" or not callable(made.SetScript) then return end
        R.watcher, frame = made, made
    end
    pcall(frame.SetScript, frame, "OnUpdate", on and R.tick or nil)
end

-- The game's tooltip hid: the hover ends where the pointer left its frame. It stands where
-- another addon hid the tooltip under the pointer, so a held stack stays covered.
function R.tipHidden()
    if R.owner ~= nil and not R.over(R.owner) then R.leave() end
end

-- ── The mode without our bag button ─────────────────────────────────────────

-- Why the mode cannot start, in the player's words, each resolved when it is read.
R.WHY = {
    off = function()
        local words = B.label("PREF_BAGS_LOCK_ENABLED", "Lock items in your bags")
        local ok, text = pcall(BBB.FormatLabel, "UI_SETTINGS_NEEDS", "Turn this on first: %s",
            words)
        return ok and type(text) == "string" and text or words
    end,
    combat = function() return B.label("ITEM_LOCK_MODE_COMBAT", "Not in combat.") end,
    gamepad = function()
        return B.label("ITEM_LOCK_MODE_GAMEPAD", "Not with the gamepad interface.")
    end,
    muted = function()
        return B.label("ITEM_LOCK_MODE_MUTED", "Not with an auction house, mailbox or trade open.")
    end,
    cursor = function()
        return B.label("ITEM_LOCK_MODE_CURSOR", "Not with something on the cursor.")
    end,
}

-- Why the mode cannot start now (one of R.WHY), or nil.
function R.refusal()
    if not B.on() then return R.WHY.off end
    if not B.calm() then return R.WHY.combat end
    if B.styleRead() ~= "mouse" then return R.WHY.gamepad end
    if B.muted() then return R.WHY.muted end
    if B.cursorBusy() then return R.WHY.cursor end
    return nil
end

-- Settings on the Locked items tab, where the lock's switch stands.
function R.showSwitch()
    local ui = BBB.UI
    if type(ui) == "table" and callable(ui.ShowSettings) then ui.ShowSettings("locks", "locks") end
end

-- The mode off where it is on; else on, on a bag window of Blizzard's that shows our button,
-- or with no window where none does. Answers whether it is on now and, where it could not start,
-- why (one of R.WHY).
function R.toggle(why)
    if B.choosing then
        B.stop(why)
        return false
    end
    local refusal = R.refusal()
    if refusal then return false, refusal end
    for _, window in ipairs(B.frames()) do
        local button = B.toggles[window]
        if button and B.visible(button) and B.place(window) ~= nil then
            B.begin(window, why)
            return B.choosing == true
        end
    end
    B.begin(false, why)
    return B.choosing == true
end

function R.finish()
    if B.choosing then B.stop("done") end
end

-- The Done frame: the padlock and the one word, the colours of the bag button while the mode is
-- on; its hover says what the mode does.
function R.doneFrame()
    if R.done ~= nil then return R.done or nil end
    R.done = false
    local button = R.plain("Button")
    if not button or not callable(button.CreateTexture) then return nil end
    pcall(button.SetFrameStrata, button, "DIALOG")
    pcall(button.SetHeight, button, R.DONE_HEIGHT)
    pcall(button.SetPoint, button, "TOP", rawget(_G, "UIParent"), "TOP", 0, -R.DONE_TOP)
    if callable(button.RegisterForClicks) then
        pcall(button.RegisterForClicks, button, "LeftButtonUp")
    end
    local art = { plate = B.part(button, 0, "BACKGROUND"), edges = B.sides(button, "BORDER", 0),
        glyph = {} }
    if not art.plate or not art.edges then return nil end
    for i, spec in ipairs(B.TOGGLE.GLYPH) do
        local part = B.part(button, spec[5] == "hole" and 3 or 2)
        if not part then return nil end
        art.glyph[i] = part
    end
    art.text = R.words(button)
    if not art.text then return nil end
    R.doneArt = art
    pcall(button.SetScript, button, "OnClick", function() pcall(R.finish) end)
    pcall(button.SetScript, button, "OnEnter", function(self) pcall(R.doneTip, self) end)
    pcall(button.SetScript, button, "OnLeave", function(self) pcall(B.untip, self) end)
    R.done = button
    return button
end

-- "Done" in the interface's own type where its kit loaded, else the game's.
function R.words(button)
    local ui = BBB.UI
    if type(ui) == "table" and callable(ui.Label) then
        local ok, label = pcall(ui.Label, button, { key = "ITEM_LOCK_DONE", fallback = "Done",
            font = "body", color = "accent.text" })
        if ok and type(label) == "table" then return label end
    end
    if not callable(button.CreateFontString) then return nil end
    local ok, text = pcall(button.CreateFontString, button, nil, "OVERLAY", "GameFontHighlight")
    if not ok or type(text) ~= "table" then return nil end
    pcall(text.SetText, text, B.label("ITEM_LOCK_DONE", "Done"))
    return text
end

-- The frame laid out and inked: the glyph in a square at the left, the word after it.
function R.paintDone(button)
    local art, t = R.doneArt, B.TOGGLE
    local accent = { BBB.PaletteRGB("token", "accent", 0.91, 0.69, 0.29) }
    local edge = { BBB.PaletteRGB("token", "accent.dim", 0.66, 0.49, 0.18) }
    local ink = { BBB.PaletteRGB("token", "accent.text", 0.10, 0.08, 0.04) }
    local h = R.DONE_HEIGHT
    local x0, y0 = R.DONE_PAD + (t.SIZE - t.WIDTH) / 2, (h - t.HEIGHT) / 2
    for i, spec in ipairs(t.GLYPH) do
        local part = art.glyph[i]
        pcall(part.ClearAllPoints, part)
        pcall(part.SetPoint, part, "BOTTOMLEFT", button, "BOTTOMLEFT", x0 + spec[1], y0 + spec[2])
        pcall(part.SetSize, part, spec[3] - spec[1], spec[4] - spec[2])
        local tone = spec[5] == "hole" and accent or ink
        pcall(part.SetColorTexture, part, tone[1], tone[2], tone[3], 1)
        pcall(part.Show, part)
    end
    pcall(art.plate.SetAllPoints, art.plate, button)
    pcall(art.plate.SetColorTexture, art.plate, accent[1], accent[2], accent[3], 1)
    pcall(art.plate.Show, art.plate)
    local text = art.text
    if callable(text.Refresh) then pcall(text.Refresh, text) end
    pcall(text.ClearAllPoints, text)
    local left = R.DONE_PAD + t.SIZE + R.DONE_GAP
    pcall(text.SetPoint, text, "LEFT", button, "LEFT", left, 0)
    local width = R.read(text, "GetStringWidth")
    local w = left + (type(width) == "number" and width > 0 and width < math.huge and width or 30)
        + R.DONE_PAD * 2
    pcall(button.SetWidth, button, math.ceil(w))
    B.laySides(art.edges, button, 0)
    for i, side in ipairs(art.edges) do
        pcall(side.SetColorTexture, side, edge[1], edge[2], edge[3], 1)
        pcall(side.SetSize, side, B.SIDES[i][2] == "w" and w or B.pixel(button),
            B.SIDES[i][2] == "w" and B.pixel(button) or h)
        pcall(side.Show, side)
    end
end

function R.doneTip(button)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" or not callable(tip.SetOwner) or not callable(tip.AddLine) then
        return
    end
    if not pcall(tip.SetOwner, tip, button, "ANCHOR_BOTTOM") then return end
    if callable(tip.ClearLines) then pcall(tip.ClearLines, tip) end
    local hi = { BBB.PaletteRGB("token", "text.hi", 0.95, 0.94, 0.92) }
    pcall(tip.AddLine, tip, B.label("ITEM_LOCK_MODE_ON",
        "Click items to lock or unlock them. Click here when done."), hi[1], hi[2], hi[3], true)
    if callable(tip.Show) then pcall(tip.Show, tip) end
    B.tipOwner = button
end

-- Shown while the mode is on and no bag window of Blizzard's shows our button to say so.
function R.syncDone()
    local want = B.choosing == true and not B.buttonShown()
    local button = want and R.doneFrame() or (R.done or nil)
    if not button then return end
    if want then
        R.paintDone(button)
        pcall(button.Show, button)
        if not R.placed then
            R.placed = true
            B.trace("place", "done", "top")
            B.traceRect("done", "button", button)
        end
    else
        B.untip(button)
        pcall(button.Hide, button)
    end
end

-- ── Baganator and EllesmereUI's bags ────────────────────────────────────────

-- Our padlock frame in another addon's button: as large as the padlock and its inset, so the
-- padlock lies where it lies in Blizzard's button once its top-right corner meets the button's.
function R.markIn(button, parent)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local ok, frame = pcall(create, "Frame", nil, parent)
    if not ok or type(frame) ~= "table" then return nil end
    pcall(frame.SetSize, frame, B.WIDTH + B.INSET, B.HEIGHT + B.INSET)
    pcall(frame.Hide, frame)
    R.marks[button] = frame
    return frame
end

-- Whether (bag, slot), as another addon's own record names it, holds a lock's own stack.
function R.ownAt(bag, slot)
    if not B.on() then return false end
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    return whole(bag) and whole(slot) and slot >= 1 and B.carried(bag) and B.held(bag, slot)
        and B.own(bag, slot)
end

-- Baganator's corner widget (Baganator.API.RegisterCornerWidget): onInit makes our frame for
-- each item button; onUpdate answers true or false, never nil, which would queue a retry.
-- details.itemLocation is a plain { bagID, slotIndex } on a live button and absent on a cached one.
function R.bagInit(itemButton)
    local ok, frame = pcall(R.markIn, itemButton, itemButton)
    if not ok or not frame then return nil end
    frame.padding = 0
    return frame
end

function R.bagShows(widget, details)
    local where = type(details) == "table" and details.itemLocation or nil
    if type(where) ~= "table" or not R.ownAt(where.bagID, where.slotIndex) then return false end
    return B.ink(widget, nil)
end

function R.bagUpdate(widget, details)
    local ok, show = pcall(R.bagShows, widget, details)
    return ok and show == true
end

function R.baganator()
    if R.bagTried then return end
    local root = rawget(_G, "Baganator")
    local ok, api = pcall(R.index, type(root) == "table" and root or {}, "API")
    if not ok or type(api) ~= "table" or not callable(api.RegisterCornerWidget) then return end
    R.bagTried = true
    local label = B.label("UI_SETTINGS_ITEM_LOCK", "Locked items")
    R.bagOn = pcall(api.RegisterCornerWidget, label, R.BAGANATOR_ID, R.bagUpdate, R.bagInit,
        { corner = "top_right", priority = 1 }, true) and api or nil
end

-- EllesmereUI's painter (EUI_Bags.RegisterItemOverlayIcon): run for every painted slot, its
-- data valid during the call alone; our frame hangs from the button's text overlay and is kept
-- here, never on the button. A placeholder (bag 0, slot 0) or a bank slot draws nothing.
function R.euiPaints(button, data)
    local show = type(data) == "table" and data.info ~= nil and R.ownAt(data.bag, data.slot)
    local mark = R.marks[button]
    if not show then
        if mark then pcall(mark.Hide, mark) end
        return
    end
    if mark == nil then
        local ok, overlay = pcall(R.index, button, "_textOverlay")
        local parent = ok and type(overlay) == "table" and overlay or button
        mark = R.markIn(button, parent)
        if not mark then return end
        pcall(mark.SetPoint, mark, "TOPRIGHT", parent, "TOPRIGHT", 0, 0)
    end
    if B.ink(mark, nil) then pcall(mark.Show, mark) end
end

function R.euiPaint(button, data)
    pcall(R.euiPaints, button, data)
end

function R.ellesmere()
    if R.euiTried then return end
    local bags = rawget(_G, "EUI_Bags")
    if type(bags) ~= "table" then return end
    local ok, register = pcall(R.index, bags, "RegisterItemOverlayIcon")
    if not ok or not callable(register) then return end
    R.euiTried = true
    R.euiOn = pcall(register, R.EUI_NAME, R.euiPaint) and bags or nil
end

-- Bagnon keeps its own reference to C_Container.SortBags, taken when it loads (before ours, its
-- folder sorting first), so our hook on the sort never hears its Clean Up: its inventory's
-- ServerSort, the default Clean Up, tells the put-back instead, as the player's own press.
function R.bagnon()
    if R.bagnonTried or not callable(BBB.ItemLockSortCalled) then return end
    local root = rawget(_G, "Bagnon")
    local ok, inventory = pcall(R.index, type(root) == "table" and root or {}, "Inventory")
    if not ok or type(inventory) ~= "table" then return end
    local found, sort = pcall(R.index, inventory, "ServerSort")
    local hook = rawget(_G, "hooksecurefunc")
    if not found or not callable(sort) or not callable(hook) then return end
    R.bagnonTried = true
    pcall(hook, inventory, "ServerSort", function()
        local called = BBB.ItemLockSortCalled
        if callable(called) then pcall(called, true) end
    end)
end

function R.integrate()
    pcall(R.baganator)
    pcall(R.ellesmere)
    pcall(R.bagnon)
end

-- A lock's change repaints the bag addons' padlocks through their own calls, out of combat: in
-- combat the repaint waits for its end.
function R.repaintMarks()
    if not R.bagOn and not R.euiOn then return end
    if not B.calm() then
        R.stale = true
        return
    end
    R.stale = false
    local api = R.bagOn
    if api and callable(api.RequestItemButtonsRefresh) then
        local root = rawget(_G, "Baganator")
        local ok, reasons = pcall(function() return root.Constants.RefreshReason end)
        local widgets = ok and type(reasons) == "table" and reasons.ItemWidgets or nil
        pcall(api.RequestItemButtonsRefresh, widgets ~= nil and { widgets } or nil)
    end
    local bags = R.euiOn
    if bags and R.read(bags, "IsVisible") == true then
        local ok, refresh = pcall(R.index, bags, "RefreshInventory")
        if ok and callable(refresh) then pcall(refresh, bags) end
    end
end

-- ── What the rest of the addon hears ────────────────────────────────────────

function R.tell(what)
    for _, fn in ipairs(R.listeners) do pcall(fn, what) end
end

function R.heard(what)
    -- Off, their padlocks came down with the notice that switched it off; nothing repaints them
    -- until it is on.
    if what == "lock" then
        local on = B.on()
        if on or R.marksOn ~= false then pcall(R.repaintMarks) end
        R.marksOn = on
    end
    pcall(R.syncDone)
    if R.owner ~= nil then pcall(R.paint) end
    R.tell(what)
end

R.ON_EVENT = {
    ADDON_LOADED = R.integrate,
    PLAYER_LOGIN = R.integrate,
    PLAYER_REGEN_ENABLED = function()
        if R.stale then pcall(R.repaintMarks) end
        R.tell("ready")
    end,
}

function R.event(event)
    local handler = R.ON_EVENT[event]
    if handler then pcall(handler) end
    if R.REPAINT[event] then
        if R.owner ~= nil then pcall(R.paint) end
    elseif event ~= "ADDON_LOADED" and event ~= "PLAYER_LOGIN"
        and event ~= "PLAYER_REGEN_ENABLED" then
        R.tell("ready")
    end
end

-- Settings' Locked items tab and `/bbb lock` (Core.lua) start and end the mode here.
BBB.ItemLockReach = {
    -- The mode off where it is on, else on: answers whether it is on and why it could not start.
    toggle = function(why)
        local ok, on, refusal = pcall(R.toggle, why or "settings")
        if not ok then return false end
        return on == true, refusal
    end,
    -- `/bbb lock`: the one line chat answers, or nil. Switched off, it also opens the switch.
    command = function()
        local on, refusal = BBB.ItemLockReach.toggle("command")
        if refusal then
            if refusal == R.WHY.off then pcall(R.showSwitch) end
            local ok, text = pcall(refusal)
            return ok and type(text) == "string" and text or nil
        end
        if on then
            return B.label("ITEM_LOCK_CHAT_MODE",
                "Click items to lock or unlock them. Type /bbb lock again when done.")
        end
        return nil
    end,
    -- Whether the mode is on, whether a bag window of Blizzard's shows our button, and why the
    -- mode could not start now (a function answering the words; nil where it could).
    state = function()
        local on = B.choosing == true
        local okShown, shown = pcall(B.buttonShown)
        local okWhy, why = pcall(R.refusal)
        return on, okShown and shown == true, (not on and okWhy) and why or nil
    end,
    -- `fn(what)` after the mode, our button's place, a lock or the mode's readiness changed.
    onChange = function(fn)
        if callable(fn) then R.listeners[#R.listeners + 1] = fn end
    end,
}

do
    B.heard[#B.heard + 1] = R.heard
    B.foreignCover = R.coverOver
    B.foreignHover = function() return R.owner end
    local tip, hook = rawget(_G, "GameTooltip"), rawget(_G, "hooksecurefunc")
    local fills = type(tip) == "table" and select(2, pcall(R.index, tip, "SetBagItem")) or nil
    if callable(hook) and callable(fills) then
        pcall(hook, tip, "SetBagItem", function(self) pcall(R.filled, self) end)
    end
    if type(tip) == "table" and callable(tip.HookScript) then
        pcall(tip.HookScript, tip, "OnHide", function() pcall(R.tipHidden) end)
    end
    local create = rawget(_G, "CreateFrame")
    if callable(create) then
        local ok, frame = pcall(create, "Frame")
        if ok and type(frame) == "table" and callable(frame.SetScript)
            and callable(frame.RegisterEvent) then
            R.events = frame
            pcall(frame.SetScript, frame, "OnEvent", function(_, event) pcall(R.event, event) end)
            for _, event in ipairs(R.EVENTS) do pcall(frame.RegisterEvent, frame, event) end
        end
    end
    R.integrate()
end
