-- The item lock over another addon's bag buttons, Retail and WoW Forever: covers, a padlock and a
-- Done frame. Blizzard's own bag buttons belong to ItemLockBags.lua.

local _, BBB = ...

local B = BBB._itemLockBagsShared
BBB._itemLockBagsShared = nil
if type(B) ~= "table" then return end

local R = {
    -- Levels above the hovered button. The covers must clear its children (EllesmereUI's text
    -- overlay is 3 up), and the padlock must clear the covers.
    RAISE = 10, MARK_RAISE = 11, LEVEL_CEILING = 10000,
    -- In the button's own units; anything taller is no item button or list row. Width says nothing:
    -- a list row is as wide as its window.
    MAX_HEIGHT = 100,
    -- How many parents up a frame is followed.
    PARENTS = 8,
    -- In order of choice where several apply.
    KINDS = { "pick", "guard", "merchant" },
    -- The Done frame. `DONE_TOP` keeps it under the widgets at the screen's top centre.
    DONE_TOP = 80, DONE_HEIGHT = 22, DONE_PAD = 6, DONE_GAP = 4,
    -- What changes whether the mode may start. Those in `REPAINT` also change what lies over the
    -- hovered button.
    EVENTS = { "BAG_UPDATE", "BAG_UPDATE_DELAYED",
        "MERCHANT_SHOW", "MERCHANT_CLOSED", "CURRENT_SPELL_CAST_CHANGED", "CURSOR_CHANGED",
        "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "AUCTION_HOUSE_SHOW",
        "AUCTION_HOUSE_CLOSED", "MAIL_SHOW", "MAIL_CLOSED", "TRADE_SHOW", "TRADE_CLOSED" },
    REPAINT = { BAG_UPDATE = true, BAG_UPDATE_DELAYED = true, MERCHANT_SHOW = true,
        MERCHANT_CLOSED = true, CURRENT_SPELL_CAST_CHANGED = true, CURSOR_CHANGED = true },
    kinds = setmetatable({}, { __mode = "k" }),   -- tooltip owner -> "blizzard" or "foreign"
    marks = setmetatable({}, { __mode = "k" }),   -- their button -> our padlock frame in it
    covers = {},    -- kind -> the roaming cover, or false where it could not be made
    owner = nil, bag = nil, slot = nil,
    shown = nil,    -- { kind, bag, slot, guid } of the cover up
    ctx = {},       -- what the last paint read: covering, targeted, choosing
    listeners = {},
    marksOn = nil,  -- whether the lock was on at the last repaint of their padlocks
    pointedAt = nil,   -- the tooltip's owner R.pointed told of last
    strata = nil, level = nil,   -- the button's own, as the frames over it were last laid at
}

local function callable(value) return type(value) == "function" end

local function whole(value)
    return type(value) == "number" and value == value and value ~= math.huge
        and value ~= -math.huge and value == math.floor(value)
end

function R.index(object, key) return object[key] end

-- Calls a method of another addon's frame. Nil where it is absent, raises or answers a secret.
function R.read(frame, name, ...)
    if type(frame) ~= "table" then return nil end
    local ok, fn = pcall(R.index, frame, name)
    if not ok or not callable(fn) then return nil end
    local done, value = pcall(fn, frame, ...)
    if not done then return nil end
    return BBB.PlainValue(value)
end

-- The client bars addon code from a forbidden frame.
function R.open(frame) return R.read(frame, "IsForbidden") == false end

-- A row scrolled half out still reports the pointer over its hidden part, so the frame that clips
-- it and the mouse's focus are asked too.
function R.over(owner)
    return R.read(owner, "IsVisible") == true and R.read(owner, "IsMouseOver") == true
        and R.inClip(owner) and R.focused(owner)
end

-- True where no clipping frame is found or its answer cannot be read.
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

-- The frame a cover lies over, and the frame that names its slot. Usually both are the tooltip's
-- owner, but BetterBags' List rows name their holder as the owner, and in some list rows only the
-- icon names the slot while the whole row takes the click.
function R.buttonOf(owner)
    if owner == rawget(_G, "UIParent") or owner == rawget(_G, "WorldFrame") then return nil end
    local cover, source = owner, owner
    if B.slotOf(owner) == nil then
        cover, source = nil, nil
        for _, frame in ipairs(R.foci() or {}) do
            if type(frame) == "table" and R.open(frame) and B.slotOf(frame) ~= nil
                and R.within(frame, owner) then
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

function R.slotChild(frame, depth)
    local ok, kids = pcall(function() return { frame:GetChildren() } end)
    if not ok then return nil end
    for _, kid in ipairs(kids) do
        if type(kid) == "table" and R.open(kid) and B.slotOf(kid) ~= nil then return kid end
    end
    if depth > 1 then
        for _, kid in ipairs(kids) do
            local found = type(kid) == "table" and R.open(kid) and R.slotChild(kid, depth - 1) or nil
            if found then return found end
        end
    end
    return nil
end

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

-- Told even while the lock is off: the ring on items worth auctioning needs it too.
function R.pointed(owner)
    if owner == R.pointedAt or type(owner) ~= "table" or R.blizzard(owner) then return end
    R.pointedAt = owner
    local _, source = R.buttonOf(owner)
    local reach = BBB.BagAddons
    if source ~= nil and type(reach) == "table" and callable(reach.seen) then reach.seen(source) end
end

-- Runs after `GameTooltip:SetBagItem`, which bag addons call on hover as Blizzard's buttons do. The
-- slot is the button's own `GetBagID` and `GetID`, the one its click uses. Another fill while the
-- pointer is still on the button leaves the cover, or a held stack would lose it.
function R.filled(tooltip)
    local owner = R.read(tooltip, "GetOwner")
    if owner ~= nil and not R.open(owner) then owner = nil end
    pcall(R.pointed, owner)
    if not B.on() then
        if R.owner ~= nil then R.leave() end
        return
    end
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

function R.paint()
    local owner = R.owner
    if owner == nil then return end
    if not B.on() then return R.leave() end
    if not R.over(owner) then return R.leave() end
    local bag, slot = B.slotOf(R.source or owner)
    if bag == nil or not B.carried(bag) then return R.leave() end
    R.bag, R.slot = bag, slot
    -- The window went up or down under the pointer: what stands over the button is laid again.
    if R.moved(owner) then R.laid, R.marked = nil, nil end
    R.strata, R.level = R.read(owner, "GetFrameStrata"), R.read(owner, "GetFrameLevel")
    local held, occupied = B.held(bag, slot), B.occupied(bag, slot)
    local covering, targeted, choosing = B.covering(), B.targeting(), B.choosing == true
    R.ctx.covering, R.ctx.targeted, R.ctx.choosing = covering, targeted, choosing
    local want = {
        pick = choosing and occupied and B.on() and not B.muted(),
        guard = held and targeted,
        merchant = held and covering,
    }
    -- Where the pick cover could not be made, a held stack still gets one of the others.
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
        -- Laid only where the button, its level, the kind or the slot changed (or the frame was
        -- hidden).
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
    R.watch(kind ~= nil or marked or covering or targeted or choosing)
end

-- Asks for the game's coin cursor again when a cover comes or goes, so that ItemLockBags.lua's hook
-- on that call corrects the cursor now and not at the tooltip's next refresh.
function R.sellCursor(bag, slot)
    if not B.merchantShown() then return end
    -- Not where the game would show no coin. A read that fails counts as such a case.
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

-- Named as ItemLockBags.lua names its covers: "pick", "guard" or "cover".
function R.coverOver(button)
    local shown = R.shown
    if button == nil or button ~= R.owner or shown == nil then return nil end
    local frame = R.covers[shown.kind]
    if not frame or not B.visible(frame) then return nil end
    local bag, slot = B.slotOf(R.source or button)
    if bag ~= shown.bag or slot ~= shown.slot then return nil end
    return shown.kind == "merchant" and "cover" or shown.kind
end

-- "held": the lock's own stack. "open": the same in the mode, where a click unlocks it. "ghost": a
-- free stack in the mode, where a click locks it. Nothing where the bag addon's button already
-- wears our padlock.
function R.paintMark(owner, own, choosing)
    local look
    if own then
        look = choosing and "open" or "held"
    elseif choosing then
        look = "ghost"
    end
    local drawn = R.worn(owner)
    local theirs = drawn ~= nil and B.visible(drawn)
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

-- Whether the button stands in another strata or at another level than its frames of ours were laid
-- at: a raised window moves both.
function R.moved(owner)
    return R.read(owner, "GetFrameLevel") ~= R.level or R.read(owner, "GetFrameStrata") ~= R.strata
end

-- A roaming frame laid over the owner, in its strata and above it, at its scale.
function R.lay(frame, owner, raise)
    local strata, level = R.strata, R.level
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

-- The roaming frames hang from `UIParent`, never from another addon's button.
function R.plain(kind)
    local create, parent = rawget(_G, "CreateFrame"), rawget(_G, "UIParent")
    if not callable(create) or type(parent) ~= "table" then return nil end
    local ok, frame = pcall(create, kind or "Frame", nil, parent)
    if not ok or type(frame) ~= "table" or not callable(frame.SetScript) then return nil end
    pcall(frame.Hide, frame)
    return frame
end

-- Takes every mouse button, because letting some through is a call the client restricts in combat.
-- So at a merchant a left click on a held stack does not pick it up.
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

-- Acts only if the stack the cover was shown for is still in the slot.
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

-- In a list row the padlock may sit in the child that names the slot.
function R.worn(owner) return R.source and R.marks[R.source] or R.marks[owner] end

function R.flash()
    local drawn = R.owner and R.worn(R.owner)
    if drawn and B.visible(drawn) then
        B.play(drawn)
    elseif R.mark then
        B.play(R.mark)
    end
end

-- Each frame while a hover stands: the pointer still on the frame, else the hover ends; the
-- frame dealt another slot or raised, a merchant, a spell's target or the mode come or gone, a
-- paint.
function R.tick()
    local owner = R.owner
    if owner == nil then return R.watch(false) end
    if not R.over(owner) then return R.leave() end
    local b, s = B.slotOf(R.source or owner)
    if b ~= R.bag or s ~= R.slot or B.covering() ~= R.ctx.covering or B.targeting() ~= R.ctx.targeted
        or (B.choosing == true) ~= R.ctx.choosing or R.moved(owner) then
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

-- Another addon may hide the tooltip under the pointer; the cover then stays.
function R.tipHidden()
    if R.owner ~= nil and not R.over(R.owner) then R.leave() end
end

-- ── The mode without our bag button ─────────────────────────────────────────

-- Functions, so that the words are looked up when they are shown.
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

function R.refusal()
    if not B.on() then return R.WHY.off end
    if not B.calm() then return R.WHY.combat end
    if B.styleRead() ~= "mouse" then return R.WHY.gamepad end
    if B.muted() then return R.WHY.muted end
    if B.cursorBusy() then return R.WHY.cursor end
    return nil
end

function R.showSwitch()
    local ui = BBB.UI
    if type(ui) == "table" and callable(ui.ShowSettings) then ui.ShowSettings("locks", "locks") end
end

-- Answers whether the mode is on now and, where it could not start, the reason from `R.WHY`. The
-- mode starts on a Blizzard bag window that shows our button, else with no window.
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

-- Falls back to the game's font where our interface did not load.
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

-- ── The padlock in another addon's own buttons (BagAddons.lua) ───────────────

-- As large as the padlock with its inset, so that corner on corner the padlock lies where it does
-- in Blizzard's button.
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

function R.ownAt(bag, slot)
    if not B.on() then return false end
    bag, slot = BBB.PlainValue(bag), BBB.PlainValue(slot)
    return whole(bag) and whole(slot) and slot >= 1 and B.carried(bag) and B.held(bag, slot)
        and B.own(bag, slot)
end

-- `key` is the frame the tooltip names on hover, or its child that names the slot.
function R.lockMake(key, parent, anchor)
    local frame = R.markIn(key, parent)
    if frame then R.lockMove(frame, anchor) end
    return frame
end

function R.lockMove(frame, anchor)
    pcall(frame.ClearAllPoints, frame)
    pcall(frame.SetPoint, frame, "TOPRIGHT", anchor, "TOPRIGHT", 0, 0)
end

function R.lockPaint(frame, _, bag, slot)
    return R.ownAt(bag, slot) and B.ink(frame, nil) == true
end

function R.repaintMarks()
    local reach = BBB.BagAddons
    if type(reach) == "table" and callable(reach.refresh) then pcall(reach.refresh, "lock") end
end

-- ── What the rest of the addon hears ────────────────────────────────────────

function R.tell(what)
    for _, fn in ipairs(R.listeners) do pcall(fn, what) end
end

function R.heard(what)
    -- The notice that switched the lock off already took their padlocks down, so nothing repaints
    -- until it is on again.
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
    PLAYER_REGEN_ENABLED = function() R.tell("ready") end,
}

function R.event(event)
    local handler = R.ON_EVENT[event]
    if handler then pcall(handler) end
    if R.REPAINT[event] then
        if R.owner ~= nil then pcall(R.paint) end
    elseif event ~= "PLAYER_REGEN_ENABLED" then
        R.tell("ready")
    end
end

BBB.ItemLockReach = {
    toggle = function(why)
        local ok, on, refusal = pcall(R.toggle, why or "settings")
        if not ok then return false end
        return on == true, refusal
    end,
    -- Returns the line for chat, or nil.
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
    -- Returns whether the mode is on, whether a Blizzard bag window shows our button, and a
    -- function giving the words for why the mode cannot start, or nil.
    state = function()
        local on = B.choosing == true
        local okShown, shown = pcall(B.buttonShown)
        local okWhy, why = pcall(R.refusal)
        return on, okShown and shown == true, (not on and okWhy) and why or nil
    end,
    -- Calls `fn(what)` when the mode, our button's place, a lock or whether the mode may start has
    -- changed.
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
    local reach = BBB.BagAddons
    if type(reach) == "table" and callable(reach.register) then
        reach.register("lock", {
            cornerId = "bootybaybroker_lock",
            corner = { corner = "top_right", priority = 1 },
            label = function() return B.label("UI_SETTINGS_ITEM_LOCK", "Locked items") end,
            make = R.lockMake, move = R.lockMove, paint = R.lockPaint, wants = R.ownAt,
            wanted = BBB.Containers.playerHoldsAny, dims = true,
        })
    end
end
