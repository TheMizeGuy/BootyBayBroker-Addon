-- LevelingBanner.lua — the Leveling route's current step on a small banner the player moves
-- by dragging, so the route can be followed with the window shut. WoW Forever only:
-- `_Mainline.toc` lists it under the camelot tag, after LevelingView.lua, whose seam it takes at load.
--
-- One profession's step at a time, the one the Leveling page showed last or the one picked
-- here: the recipe, its points, its crafts and one clause the page has for it, with the page's
-- own Craft press (switched off with the page's), Shop missing and Directions, and two arrows
-- that only show the step before and after. It reads the route held through
-- BBB:LevelingBannerRoute, never a view model, and while the route's profession window is open
-- keeps the model its Craft press reads current through BBB:LevelingBannerRefresh, the page's
-- own build made quietly, so it starts no solve or walk; it names no price reader and draws no
-- money. Hidden until the player shows it from its Settings switch, `/bbb step` or the page's
-- Route options, which are one switch.

local _, BBB = ...

local shared = BBB._levelingBannerShared
BBB._levelingBannerShared = nil
if type(shared) ~= "table" then return end

local UI = BBB.UI
-- Captured as a function and resolved at call time: Locales\enUS.lua loads after this.
local label = BBB.LocaleLabel
local W = shared.words

-- The file's private functions and its state, in one table.
local F = { PAD = 8, HEADER = 26, LINE = 18, GAP = 4, PRESS_GAP = 6, ARROW = 20, CLOSE = 24,
    PRESS_HEIGHT = 22, WIDTH_MIN = 240, WIDTH_MAX = 340, PLACE_MAX = 4096, NAME_BYTES = 80,
    HOME_X = -24, HOME_Y = -380, PREF = "leveling.banner", LANE = "levelingBanner",
    view = 1, where = {}, gen = 0 }

function F.callable(value) return type(value) == "function" end

function F.call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    return pcall(fn, object, ...)
end

function F.ask(name, ...)
    local fn = BBB[name]
    if not F.callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

function F.isShown(region)
    if region == nil then return false end
    local ok, shown = F.call(region, "IsShown")
    return ok and BBB.PlainValue(shown) == true
end

function F.shown() return F.isShown(F.frame) end

-- On someone's screen: shown, and the game's interface with it.
function F.visible()
    local ok, visible = F.call(F.frame, "IsVisible")
    return ok and BBB.PlainValue(visible) == true
end

function F.setShown(region, shown)
    if region ~= nil then F.call(region, shown and "Show" or "Hide") end
end

function F.int(value, lo, hi)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value or value < lo or value > hi
        or value ~= math.floor(value) then
        return nil
    end
    return value
end

function F.number(value)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value then return nil end
    return value
end

-- ── The store: whether it is shown and where, the loot frame's pattern ──────

function F.store(create)
    if not F.callable(BBB.CharacterDb) then return nil end
    local ok, db = pcall(BBB.CharacterDb, create)
    if not ok or type(db) ~= "table" then return nil end
    local store = rawget(db, "levelingBanner")
    if store ~= nil then
        -- One this build did not write is never written over.
        if type(store) ~= "table" or rawget(store, "v") ~= 1 then return nil end
        return store
    end
    if not create then return nil end
    store = { v = 1 }
    db.levelingBanner = store
    return store
end

function F.isOpen()
    local store = F.store(false)
    return store ~= nil and store.open == true
end

function F.setOpen(on)
    if on then
        local store = F.store(true)
        if store == nil then return false end
        store.open = true
        return true
    end
    local store = F.store(false)
    if store ~= nil then store.open = nil end
    return true
end

function F.storedPlace()
    local store = F.store(false)
    if store == nil then return nil end
    local x, y = F.int(store.x, 0, F.PLACE_MAX), F.int(store.y, 0, F.PLACE_MAX)
    if x == nil or y == nil then return nil end
    return x, y
end

function F.setPlace(x, y)
    x, y = F.number(x), F.number(y)
    if x == nil or y == nil then return false end
    x = math.max(0, math.min(F.PLACE_MAX, math.floor(x + 0.5)))
    y = math.max(0, math.min(F.PLACE_MAX, math.floor(y + 0.5)))
    local store = F.store(true)
    if store == nil then return false end
    store.x, store.y = x, y
    return true
end

-- Where the player left it, kept on a screen smaller than the one it was left on; else its
-- home under the game's minimap.
function F.place()
    local frame, parent = F.frame, _G.UIParent
    F.call(frame, "ClearAllPoints")
    local x, y = F.storedPlace()
    if x == nil then
        F.call(frame, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", F.HOME_X, F.HOME_Y)
        return F.noteMoved()
    end
    local _, pw = F.call(parent, "GetWidth")
    local _, ph = F.call(parent, "GetHeight")
    local _, fw = F.call(frame, "GetWidth")
    local _, fh = F.call(frame, "GetHeight")
    pw, ph, fw, fh = F.number(pw), F.number(ph), F.number(fw) or 0, F.number(fh) or 0
    if pw ~= nil and pw > fw then x = math.min(x, math.floor(pw - fw)) end
    if ph ~= nil and ph > fh then y = math.max(math.min(y, math.floor(ph)), math.ceil(fh)) end
    F.call(frame, "SetPoint", "TOPLEFT", parent, "BOTTOMLEFT", x, y)
    F.noteMoved()
end

-- ── Words ───────────────────────────────────────────────────────────────────

F.TEXT = {
    prev = function() return label("CRAFT_LEVEL_BANNER_PREV", "Previous step") end,
    next = function() return label("CRAFT_LEVEL_BANNER_NEXT", "Next step") end,
    switch = function() return label("PREF_LEVELING_BANNER", "Leveling step banner") end,
    hint = function()
        return label("PREF_LEVELING_BANNER_HINT",
            "Shows the current step of your profession leveling route and its buttons, even when"
            .. " this window is closed.")
    end,
    page = function()
        local name = F.callable(UI.SectionLabel) and UI.SectionLabel("leveling") or nil
        return BBB.FormatLabel("CRAFT_OPEN_PROFESSION", "Open %s", name or "")
    end,
    profession = function() return label("CRAFT_COL_PROFESSION", "Profession") end,
}

function F.safe(text, bytes)
    text = BBB.PlainValue(text)
    if type(text) ~= "string" or text == "" then return nil end
    if #text > bytes then text = text:sub(1, bytes) end
    return text
end

-- The step's two lines: what it crafts (or the gap's own words) and its points and crafts.
function F.stepWords(route, step)
    if step.gap then
        local gap = { from = step.from, to = step.to, why = step.gapWhy, need = step.gapNeed }
        local title = step.gapWhy ~= nil and W.gap(gap) or BBB.FormatLabel("CRAFT_LEVEL_GAP_TITLE",
            "Nothing to craft from %d", math.floor(tonumber(step.from) or 0))
        return title, W.span(step.from, step.to)
    end
    return W.recipe(step), W.span(step.from, step.to) .. BBB.JoinSeparator() .. W.aboutCrafts(W.crafts(step))
end

-- At most one clause the page has for the step: the Status word it owes before its craft, else
-- on the current step of a painted route, that the mail holds the rest.
function F.clause(route, step)
    local word, state = shared.mark(route, step)
    if word ~= nil then return word, state end
    if step.current and route.vm ~= nil and not step.gap then
        local mail = W.mail(route.vm)
        if mail ~= nil then return mail, "info" end
    end
    return nil
end

-- What the banner says with no route to follow, in the page's words.
function F.stateTitle(route)
    if route == nil then return label("CRAFT_LEVEL_NONE_TITLE", "Nothing to level by crafting") end
    if route.state == "unread" or route.state == "at_cap" then
        return (W.state(route, route.state))
    end
    return label("CRAFT_LEVEL_NOTHING_TITLE", "No route yet")
end

-- ── Which profession ────────────────────────────────────────────────────────

-- The character's crafting professions, and those with a route held.
function F.professions()
    local profs = F.ask("LevelingProfessions")
    if type(profs) ~= "table" then return {}, {} end
    local routed = {}
    for _, prof in ipairs(profs) do
        if type(prof) == "table" and F.ask("LevelingHeld", prof.line) ~= nil then
            routed[#routed + 1] = prof
        end
    end
    return profs, routed
end

-- The profession the page showed last where the character has it, else the first with a route
-- held, else the first.
function F.chooseLine(profs, routed)
    local want = shared.pageLine()
    for _, prof in ipairs(profs) do
        if prof.line == want then return want end
    end
    if routed[1] ~= nil then return routed[1].line end
    return profs[1] and profs[1].line or nil
end

-- The banner's own pick is the page's: one profession across both.
function F.pick(line)
    F.view, F.said, F.saidShop = 1, nil, nil
    if F.callable(BBB.SelectLevelingProfession) then pcall(BBB.SelectLevelingProfession, BBB, line) end
    F.paint()
end

function F.openPicker()
    local press = F.frame and F.frame.header.pick
    if press == nil or not F.callable(UI.Menu) then return end
    if F.menu == nil then F.menu = UI.Menu(press, {}) or false end
    if not F.menu then return end
    if F.menu:IsOpen() then return F.menu:Close() end
    local entries = {}
    for _, prof in ipairs(F.routedProfs or {}) do
        local line = prof.line
        entries[#entries + 1] = { kind = "radio", text = F.safe(prof.name, F.NAME_BYTES) or "",
            checked = function() return F.line == line end, onPress = function() F.pick(line) end }
    end
    if #entries > 0 then F.menu:Open(entries, { below = press }) end
end

-- ── Layout ──────────────────────────────────────────────────────────────────

function F.width(region)
    if region == nil or not F.isShown(region) or not F.callable(UI.TextWidth) then return 0 end
    return UI.TextWidth(region, 0)
end

function F.pressWidth(press)
    if press == nil or not F.isShown(press) then return 0 end
    local ok, fit = F.call(press, "FitWidth")
    fit = ok and F.number(fit) or nil
    if fit == nil then
        local _, w = F.call(press, "GetWidth")
        fit = F.number(w) or 0
    end
    return fit
end

-- The presses shown on the bottom row, left to right: Directions and Shop missing, then the
-- press in the Craft place at the right end.
function F.rowPresses()
    local frame, out = F.frame, {}
    for _, press in ipairs({ frame.directions, frame.shop }) do
        if F.isShown(press) then out[#out + 1] = press end
    end
    return out
end

function F.craftShown()
    if F.isShown(F.frame.page) then return F.frame.page end
    if not F.craftAway and F.isShown(F.craftPlaced) then return F.craftPlaced end
    return nil
end

-- Every line measured, the banner as wide as its widest asks within its bounds; only the
-- recipe's name is ever cut, its whole name on its hover. The presses keep one row where it
-- holds them all, else each left press in turn takes a row above, Directions first.
function F.layout()
    local frame = F.frame
    if frame == nil then return end
    local header = frame.header
    local headWidth = F.width(header.title) + F.PAD + F.width(header.skill)
        + (F.isShown(header.pick) and (F.GAP + F.ARROW) or 0) + F.GAP + F.CLOSE
    local stepWidth = 2 * (F.ARROW + F.GAP) + F.width(frame.recipe)
    local widest = math.max(headWidth, stepWidth, F.width(frame.meta) + 2 * (F.ARROW + F.GAP))
    local presses, craft = F.rowPresses(), F.craftShown()
    local rowWidth = craft ~= nil and F.pressWidth(craft) or 0
    for _, press in ipairs(presses) do
        rowWidth = rowWidth + (rowWidth > 0 and F.PRESS_GAP or 0) + F.pressWidth(press)
    end
    local width = math.ceil(math.max(widest, math.min(rowWidth, F.WIDTH_MAX - 2 * F.PAD)) + 2 * F.PAD)
    width = math.max(F.WIDTH_MIN, math.min(F.WIDTH_MAX, width))
    F.call(frame, "SetWidth", width)
    local inner = width - 2 * F.PAD
    local y = F.HEADER
    -- The step: its arrows at the ends, the recipe between them.
    F.call(frame.prev, "ClearAllPoints")
    F.call(frame.prev, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD, -y)
    F.call(frame.next, "ClearAllPoints")
    F.call(frame.next, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -F.PAD, -y)
    -- With no step to show, no arrows: the words take the line from its start.
    local stepping = F.isShown(frame.prev)
    local indent = stepping and (F.ARROW + F.GAP) or 0
    F.call(frame.recipe, "ClearAllPoints")
    F.call(frame.recipe, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD + indent, -y)
    F.call(frame.recipe, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -(F.PAD + indent), -y)
    y = y + F.ARROW + F.GAP
    for _, region in ipairs({ frame.meta, frame.clause }) do
        if F.isShown(region) then
            F.call(region, "ClearAllPoints")
            F.call(region, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD + indent, -y)
            F.call(region, "SetWidth", inner - indent)
            local _, h = F.call(region, "GetStringHeight")
            h = F.number(h)
            y = y + math.max(F.LINE, h ~= nil and math.ceil(h) or F.LINE)
        end
    end
    -- The presses: one row where they fit, else a left press at a time on a row of its own above.
    local placed = {}
    for _, press in ipairs(presses) do placed[#placed + 1] = press end
    local need = craft ~= nil and F.pressWidth(craft) or 0
    for _, press in ipairs(placed) do need = need + (need > 0 and F.PRESS_GAP or 0) + F.pressWidth(press) end
    if #placed + (craft and 1 or 0) > 0 then y = y + F.GAP end
    while need > inner and #placed > 0 do
        local lead = table.remove(placed, 1)
        F.call(lead, "ClearAllPoints")
        F.call(lead, "SetPoint", "TOPLEFT", frame, "TOPLEFT", F.PAD, -y)
        y = y + F.PRESS_HEIGHT + F.GAP
        need = craft ~= nil and F.pressWidth(craft) or 0
        for _, press in ipairs(placed) do need = need + (need > 0 and F.PRESS_GAP or 0) + F.pressWidth(press) end
    end
    local x = F.PAD
    for _, press in ipairs(placed) do
        F.call(press, "ClearAllPoints")
        F.call(press, "SetPoint", "TOPLEFT", frame, "TOPLEFT", x, -y)
        x = x + F.pressWidth(press) + F.PRESS_GAP
    end
    F.craftY = craft ~= nil and y or nil
    if craft ~= nil then
        F.call(craft, "ClearAllPoints")
        F.call(craft, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -F.PAD, -y)
    end
    if #placed > 0 or craft ~= nil then y = y + F.PRESS_HEIGHT end
    F.call(frame, "SetHeight", y + F.PAD)
    F.noteMoved()
end

-- The press in the Craft place moved on screen (the banner's lines, its width, a drag): it
-- stands not ready for the dwell again where it now stands, as where it appeared. It hangs from
-- the banner's top right corner, F.craftY below it.
function F.noteMoved()
    local press, frame, where = F.craftPlaced, F.frame, nil
    if press ~= nil and not F.craftAway and F.isShown(press) and F.craftY ~= nil then
        local _, right = F.call(frame, "GetRight")
        local _, top = F.call(frame, "GetTop")
        right, top = F.number(right), F.number(top)
        if right ~= nil and top ~= nil then
            where = math.floor(right + 0.5) .. ":" .. math.floor(top + 0.5) .. ":" .. F.craftY
        end
    end
    local was = F.craftAt
    F.craftAt = where
    if was ~= nil and where ~= nil and was ~= where then F.ask("CraftLocalPressMoved", F.LANE) end
end

-- ── The Craft place ─────────────────────────────────────────────────────────
-- The craft family's own press of a lane of its own, painted by the page's own painter: its
-- request, its refusals, its dwell and the press that opens the profession's window are the
-- page's. CraftAdapter.lua hands either press here to stand in the place.

function F.placeCraft(press)
    local frame = F.frame
    if frame == nil or type(press) ~= "table" then return end
    local before = F.craftPlaced
    if before ~= nil and before ~= press then F.call(before, "Hide") end
    F.craftPlaced = press
    F.call(press, "SetParent", frame)
    local ok, fit = F.call(press, "FitWidth")
    fit = ok and F.number(fit) or nil
    if fit ~= nil and fit > 0 then F.call(press, "SetWidth", fit) end
    F.call(press, "SetHeight", F.PRESS_HEIGHT)
    if not F.craftAway then F.call(press, "Show") end
    if not F.painting then F.layout() end
end

-- The step a batch under way crafts: the current step of the model its press was armed from.
function F.batchStep()
    local vm = F.P ~= nil and F.P.vm or nil
    local first = type(vm) == "table" and type(vm.steps) == "table" and vm.steps[1] or nil
    return type(first) == "table" and first.key or nil
end

function F.phase()
    local press = F.ask("CraftLocalConfirmButton", F.LANE)
    local ok, phase = F.call(press, "Phase")
    return ok and phase or nil
end

-- The Craft place put away, and back. A press the game has keeps its batch: put away, it is
-- hidden and never disarmed.
function F.showCraft(shown)
    if F.craftAway == not shown then return end
    F.craftAway = not shown
    local phase = F.phase()
    if not shown and phase ~= "pending" and phase ~= "blizzard_confirm" then
        F.ask("CraftDisarmLocalConfirm", F.LANE)
    end
    F.setShown(F.craftPlaced, shown)
end

-- A second place of the page's Craft press, so it ships off with it: while the page's switch is
-- off the banner mounts neither press, and its window press follows the page's own switch.
function F.mountCraft(frame)
    if BBB.LEVELING_CRAFT_PRESS_ENABLED ~= true then return end
    if not (F.callable(BBB.CraftMountLocalConfirm) and F.callable(UI.Frame)) then return end
    local host = UI.Frame(frame)
    if host == nil then return end
    F.call(host, "Hide")
    frame.craftHost = host
    F.craftAway = true
    F.P = { lane = F.LANE, place = F.placeCraft, repaint = function() F.requestPaint() end,
        soon = function() F.requestPaint() end, before = function() F.said, F.saidShop = nil, nil end }
    local hooks = shared.addPlace(F.P)
    -- Its own batch settled: the next paint builds the model the next batch is made from.
    local settled = hooks.settled
    hooks.settled = function(...)
        if F.callable(settled) then settled(...) end
        F.requestPaint()
    end
    if F.callable(BBB.CraftLocalPressHooks) then BBB:CraftLocalPressHooks(F.LANE, hooks) end
    if not BBB:CraftMountLocalConfirm(host, nil, F.LANE) then return end
    local press = host.craftLocal
    if type(press) ~= "table" then return end
    F.placeCraft(press)
    F.call(press, "Hide")
    if F.callable(BBB.CraftOpenPress) then BBB:CraftOpenPress(F.LANE) end
end

-- ── Painting ────────────────────────────────────────────────────────────────

function F.hidePresses()
    local frame = F.frame
    F.setShown(frame.directions, false)
    F.setShown(frame.shop, false)
    F.setShown(frame.page, false)
    F.showCraft(false)
end

function F.paintDirections(route, step, line)
    local frame, held = F.frame, F.where
    local trains = shared.trainsAt(route, step)
    shared.holdWhere(held, line, route, trains and step or nil)
    local offered = trains and held.place ~= nil and held.travel ~= nil
    if offered and frame.directions._caption ~= held.travel then
        frame.directions._caption = held.travel
        local caption = shared.captions[held.travel] or shared.captions.trip
        frame.directions:SetKey(caption.key, caption.fallback)
    end
    F.setShown(frame.directions, offered)
    if offered then F.call(frame.directions, "FitWidth") end
end

-- Offered wherever the banner shows a route: its click builds what the page's own call needs
-- first. A model still current says why it waits, as the page's bar does.
function F.paintShop(route)
    local frame, vm = F.frame, route.vm
    F.setShown(frame.shop, true)
    local why, hint = nil, nil
    if vm ~= nil then
        local said, _, _, words = shared.shopWhy(vm, shared.listName(vm))
        why, hint = route.craft and said or nil, words
    end
    F.shopHint = hint
    if why ~= nil then
        F.shopWhyText = why
        frame.shop:SetReason("CRAFT_NEEDS_SHOP", F.shopWhyFn)
    else
        frame.shop:SetReason(nil)
    end
    F.call(frame.shop, "FitWidth")
end

-- `build`: the coalesced repaint, the one paint a frame that may build the model.
function F.paint(build)
    local frame = F.frame
    if frame == nil or not F.visible() then return end
    F.painting = true
    local ok, err = pcall(F.paintShown, frame, build == true)
    F.painting = nil
    F.layout()
    if not ok then error(err, 0) end
end

function F.paintShown(frame, build)
    local profs, routed = F.professions()
    F.routedProfs = routed
    local line = F.chooseLine(profs, routed)
    if line ~= F.line then F.line, F.view, F.said, F.saidShop = line, 1, nil, nil end
    -- The model the Craft press reads kept current while the route's profession window is
    -- open (BBB:LevelingBannerRefresh), never while a batch runs, and only for a press mounted.
    if build and line ~= nil and F.P ~= nil and not F.batchRuns() then
        F.ask("LevelingBannerRefresh", line)
    end
    local route = line ~= nil and F.ask("LevelingBannerRoute", line) or nil
    if type(route) ~= "table" then route = nil end
    F.route = route
    local header = frame.header
    header.title:SetUntrusted(route and W.profession(route) or "")
    header.skill:SetUntrusted(route and BBB.FormatLabel("CRAFT_LEVEL_SKILL", "%s / %s",
        shared.count(route.skill), shared.count(route.target)) or nil)
    F.setShown(header.pick, #routed > 1 or (#routed == 1 and routed[1].line ~= line))
    local steps = route ~= nil and route.state == "route" and route.steps or {}
    local current = steps[1]
    -- The view goes back to the current step when that step moves.
    local key = current and current.key or nil
    if key ~= F.currentKey then F.currentKey, F.view, F.said, F.saidShop = key, 1, nil, nil end
    if F.view > #steps then F.view = math.max(1, #steps) end
    local step = steps[F.view]
    if step == nil then
        frame.recipe:SetUntrusted(F.stateTitle(route))
        F.setShown(frame.meta, false)
        F.setShown(frame.clause, false)
        F.setShown(frame.prev, false)
        F.setShown(frame.next, false)
        F.hidePresses()
        F.setShown(frame.page, true)
        F.call(frame.page, "FitWidth")
        shared.holdWhere(F.where, line, route or {}, nil)
        return
    end
    local title, meta = F.stepWords(route, step)
    frame.recipe:SetUntrusted(title)
    frame.meta:SetUntrusted(meta)
    F.setShown(frame.meta, true)
    F.setShown(frame.prev, true)
    F.setShown(frame.next, true)
    frame.prev:SetUIEnabled(F.view > 1)
    frame.next:SetUIEnabled(F.view < #steps)
    -- The one line: what the last press said while it stands, else the step's clause.
    local held = F.saidShop
    local shop = route.vm ~= nil and type(route.vm.shop) == "table" and route.vm.shop or nil
    if held ~= nil and (shop == nil or held.short ~= tonumber(shop.short) or held.buy ~= tonumber(shop.buy)) then
        F.said, F.saidShop = nil, nil
    end
    local said = F.said
    local words, state
    if said ~= nil then words, state = said, "said" else words, state = F.clause(route, step) end
    frame.clause:SetUntrusted(words)
    shared.ink(frame.clause, state == "warn" and "warn" or "text.mid")
    F.setShown(frame.clause, words ~= nil)
    F.paintDirections(route, step, line)
    F.paintShop(route)
    -- Only the current step is ever crafted.
    if F.view ~= 1 then
        F.setShown(frame.page, false)
        F.showCraft(false)
    else
        F.paintCraftPlace(frame, route, line, build)
    end
end

function F.showPage(frame)
    F.showCraft(false)
    F.setShown(frame.page, true)
    F.call(frame.page, "FitWidth")
end

-- The Craft place on the current step: the craft family's press over a current model, as the
-- page paints it; with none, the press that opens the profession's window where it is shut,
-- and the Craft press not ready while a fight or a batch holds the build back. The press that
-- opens the page stands there only where no model can be built for the route held.
function F.paintCraftPlace(frame, route, line, build)
    -- No Craft place mounted: nothing stands there.
    if F.P == nil then return F.setShown(frame.page, false) end
    -- A press the game has keeps what it has, wherever the model stands, and stands only under
    -- the step its batch crafts while that is its own profession's current step.
    local press = F.ask("CraftLocalConfirmButton", F.LANE)
    local ok, phase = F.call(press, "Phase")
    if ok and (phase == "pending" or phase == "blizzard_confirm") then
        local plan = F.P.plan
        F.setShown(frame.page, false)
        return F.showCraft(type(plan) ~= "table" or (plan.lineId == line and F.batchStep() == F.currentKey))
    end
    if route.craft then
        F.setShown(frame.page, false)
        F.showCraft(true)
        shared.paintCraft(F.P, route.vm, route.vm.steps[1])
        return
    end
    if not route.unbuilt then
        F.setShown(frame.page, false)
        F.showCraft(true)
    end
    if route.unbuilt then return F.showPage(frame) end
    local open, child = F.ask("CraftOpenLineNames")
    if open ~= route.name and child ~= route.name then
        if F.ask("CraftOfferOpen", F.LANE, route.name, line) == true then return end
        -- The window press switched off: the Craft press says why it waits, as the page's does.
        if BBB.CRAFT_OPEN_PRESS_ENABLED ~= true and press ~= nil then
            return shared.greyCraft(F.P, press, F.ask("CraftRefusalText", "house_closed"))
        end
        return F.showPage(frame)
    end
    -- The window open and no model built yet: a paint that may not build asks for one that may.
    if not build then F.requestPaint() end
    if press ~= nil then shared.greyCraft(F.P, press, F.heldWhy()) end
end

-- Whether a batch from either Craft place, or any the craft family watches, is under way. A
-- press whose batch has ended is settled first, so the next batch's model need not wait for
-- that press's own look.
function F.batchRuns()
    for _, lane in ipairs({ F.LANE, shared.pageLane }) do
        F.ask("CraftSettleLocalPress", lane)
        local ok, phase = F.call(F.ask("CraftLocalConfirmButton", lane), "Phase")
        if ok and (phase == "pending" or phase == "blizzard_confirm") then return true end
    end
    return F.ask("CraftObserve") == "pending"
end

function F.inFight()
    local fight = rawget(_G, "InCombatLockdown")
    if not F.callable(fight) then return false end
    local ok, on = pcall(fight)
    return ok and BBB.PlainValue(on) == true
end

-- Why the Craft press waits for its model: a fight, else a batch under way.
function F.heldWhy()
    local why = F.inFight() and F.ask("CraftRefusalText", "in_combat") or nil
    return why or F.ask("CraftRefusalText", "throttled")
end

-- One repaint a frame for whatever asked, and none while hidden, the game's interface with it.
function F.requestPaint()
    if F.paintDue or F.frame == nil or not F.visible() then return end
    F.paintDue = true
    if F.callable(BBB.ClientAfter) and BBB.ClientAfter(0, F.paintFrame) then return end
    F.paintFrame()
end

function F.paintFrame()
    F.paintDue = nil
    F.paint(true)
end

-- ── The presses ─────────────────────────────────────────────────────────────

function F.onShop()
    local route = F.route
    if route == nil or route.state ~= "route" then return end
    -- The page's own call over a current model, never the page's build: one quiet build first,
    -- whatever the window. With none current it writes nothing and says why.
    F.ask("LevelingBannerRefresh", route.line, true)
    local listId, code, said = shared.shopMissing(route, shared.listName(route), true)
    if listId == nil and code == "no_route" and (F.inFight() or F.batchRuns()) then said = F.heldWhy() end
    -- What it says stands while the shopping count and total it was said over do.
    local now = F.ask("LevelingBannerRoute", route.line)
    local shop = type(now) == "table" and now.vm ~= nil and type(now.vm.shop) == "table" and now.vm.shop or nil
    F.said, F.saidShop = said, shop and { short = tonumber(shop.short), buy = tonumber(shop.buy) } or nil
    F.paint()
end

function F.onDirections()
    shared.travel(F.where)
    F.said, F.saidShop = F.where.refused, nil
    F.paint()
end

function F.onStep(delta)
    F.view, F.said, F.saidShop = F.view + delta, nil, nil
    F.paint()
end

function F.onPage()
    shared.openPage(F.line)
end

-- The close mark is the Settings row's switch.
function F.onClose()
    if F.callable(BBB.SetPreference) then
        local ok, done = pcall(BBB.SetPreference, BBB, F.PREF, false)
        if ok and done == true then return end
    end
    F.hide()
end

-- ── Building ────────────────────────────────────────────────────────────────

function F.onDragStop(frame)
    F.call(frame, "StopMovingOrSizing")
    F.call(frame, "SetUserPlaced", false)
    local _, left = F.call(frame, "GetLeft")
    local _, top = F.call(frame, "GetTop")
    if F.setPlace(left, top) then return F.place() end
    F.noteMoved()
end

function F.buildHeader(frame)
    local header = UI.Frame(frame, { height = F.HEADER,
        point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 }, { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } } })
    if header == nil then return nil end
    F.call(header, "EnableMouse", true)
    if F.call(frame, "SetMovable", true) and F.callable(header.RegisterForDrag) then
        pcall(header.RegisterForDrag, header, "LeftButton")
        F.call(header, "SetScript", "OnDragStart", function() F.call(frame, "StartMoving") end)
        F.call(header, "SetScript", "OnDragStop", function() F.onDragStop(frame) end)
    end
    header.title = UI.Label(header, { font = "head", color = "text.head",
        point = { "LEFT", header, "LEFT", F.PAD, 0 } })
    header.skill = UI.Label(header, { font = "small", color = "text.mid",
        point = { "LEFT", header.title, "RIGHT", F.PAD, 0 } })
    header.pick = UI.IconButton(header, { glyph = "chevronDown", size = F.ARROW,
        point = { "LEFT", header.skill, "RIGHT", F.GAP, 0 }, onClick = F.openPicker,
        tooltipFn = F.TEXT.profession })
    F.call(header.pick, "Hide")
    header.close = UI.Button(header, { kind = "ghost", native = true,
        templates = { "UIPanelCloseButton" }, caption = "CLOSE", sound = "windowClose",
        point = { "RIGHT", header, "RIGHT", -4, 0 }, onClick = F.onClose })
    if header.close ~= nil and F.callable(UI.NativeTemplate)
        and UI.NativeTemplate(header.close) ~= nil then
        F.call(header.close, "SetCaption", nil)
        F.call(header.close.caption, "Hide")
        F.call(header.close, "SetSize", F.CLOSE, F.CLOSE)
    elseif header.close ~= nil then
        F.call(header.close, "SetWidth", 64)
    end
    return header
end

function F.build()
    if F.frame ~= nil then return true end
    if not (F.callable(UI.Panel) and F.callable(UI.Frame) and F.callable(UI.Label)
        and F.callable(UI.Button) and F.callable(UI.IconButton)) then
        return false
    end
    local frame = UI.Panel(_G.UIParent, { width = F.WIDTH_MIN, height = 100 })
    if frame == nil then return false end
    F.call(frame, "Hide")
    F.call(frame, "EnableMouse", true)
    F.call(frame, "SetClampedToScreen", true)
    F.call(frame, "SetFrameStrata", "LOW")
    F.frame = frame
    frame.header = F.buildHeader(frame)
    if frame.header == nil then
        F.frame = nil
        return false
    end
    frame.prev = UI.IconButton(frame, { glyph = "chevronLeft", size = F.ARROW,
        onClick = function() F.onStep(-1) end, tooltipFn = F.TEXT.prev })
    frame.next = UI.IconButton(frame, { glyph = "chevronRight", size = F.ARROW,
        onClick = function() F.onStep(1) end, tooltipFn = F.TEXT.next })
    frame.recipe = UI.Label(frame, { font = "body", color = "text.hi" })
    F.call(frame.recipe, "SetHeight", F.ARROW)
    F.call(frame.recipe, "SetWordWrap", false)
    frame.meta = UI.Label(frame, { font = "small", color = "text.mid" })
    frame.clause = UI.Label(frame, { font = "small", color = "text.mid", wrap = true, maxLines = 3 })
    frame.directions = UI.Button(frame, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = "TRAVEL_GO", fallback = "Directions", onClick = F.onDirections })
    frame.shop = UI.Button(frame, { kind = "secondary", fit = true,
        key = "CRAFT_NEEDS_SHOP", fallback = "Shop missing", onClick = F.onShop })
    if frame.shop ~= nil then frame.shop._hintFn = function() return F.shopHint end end
    F.shopWhyFn = function() return F.shopWhyText end
    frame.page = UI.Button(frame, { kind = "primary", fit = true, onClick = F.onPage })
    if frame.page ~= nil then frame.page:SetWords(F.TEXT.page) end
    for _, region in ipairs({ frame.directions, frame.shop, frame.page }) do
        F.call(region, "SetHeight", F.PRESS_HEIGHT)
        F.call(region, "Hide")
    end
    F.mountCraft(frame)
    local okEvents, events = pcall(_G.CreateFrame, "Frame")
    F.events = okEvents and events or nil
    F.call(F.events, "SetScript", "OnEvent", function(_, event)
        if event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_CLOSE" then
            shared.forgetRows()
        end
        -- The screen's size or scale moved the banner on it: placed again at once, so its press
        -- stands the settle time where it now stands before the next paint.
        if F.SCREEN[event] then F.place() end
        F.requestPaint()
    end)
    F.call(frame, "SetScript", "OnHide", F.onHide)
    F.call(frame, "SetScript", "OnShow", F.onShow)
    -- A point gained, a route held or solved, an option changed, the bags: the model's own
    -- listeners, heard only while shown.
    if F.callable(BBB.LevelingWatch) then pcall(BBB.LevelingWatch, BBB, F.onModel) end
    shared.onPaint(F.requestPaint)
    return true
end

-- ── Showing and hiding ──────────────────────────────────────────────────────

-- The client ends every craft batch, whole or cut short, with UPDATE_TRADESKILL_CAST_STOPPED: a
-- batch from any press brings the Craft press it held back.
F.EVENTS = { "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "TRADE_SKILL_SHOW",
    "TRADE_SKILL_CLOSE", "UPDATE_TRADESKILL_CAST_STOPPED", "DISPLAY_SIZE_CHANGED", "UI_SCALE_CHANGED" }
-- A client without one of these refuses its registration, which F.listen's protected call
-- passes over.
F.SCREEN = { DISPLAY_SIZE_CHANGED = true, UI_SCALE_CHANGED = true }

function F.listen(on)
    if F.events == nil or F.heard == on then return end
    F.heard = on
    for _, event in ipairs(F.EVENTS) do
        F.call(F.events, on and "RegisterEvent" or "UnregisterEvent", event)
    end
end

-- Mounted as the banner appears, never on screen, so nothing moves under the pointer: a
-- switch typed on after the banner was built takes effect at its next showing.
function F.mountAsShown()
    local frame = F.frame
    if frame ~= nil and frame.craftHost == nil then F.mountCraft(frame) end
end

function F.show()
    if not F.build() then return false end
    if not F.setOpen(true) then return false end
    if not F.shown() then
        F.mountAsShown()
        F.showing = true
        F.call(F.frame, "Show")
        F.showing = nil
    end
    F.listen(true)
    shared.forgetRows()
    F.paint()
    F.place()
    return true
end

function F.hide()
    F.setOpen(false)
    if F.frame ~= nil then F.call(F.frame, "Hide") end
    return true
end

-- Shown again with its parent (the interface hidden and shown): drawn afresh.
function F.onShow()
    if F.showing then return end
    F.mountAsShown()
    F.listen(true)
    shared.forgetRows()
    F.paint()
end

-- Something the route reads changed. The recipe rows the Craft press reads go with the bags and
-- the recipes, whether or not the page was ever built to forget them.
function F.onModel(reason)
    if reason == "bags" or reason == "recipes" then shared.forgetRows() end
    F.requestPaint()
end

-- Hidden, it holds no press armed and hears nothing.
function F.onHide()
    F.paintDue, F.said, F.saidShop = nil, nil, nil
    F.listen(false)
    if F.menu then F.menu:Close() end
    F.showCraft(false)
    shared.holdWhere(F.where, nil, {}, nil)
end

-- ── The switch, the command and the page's menu entry ───────────────────────

if F.callable(BBB.RegisterPreference) then
    local bank = F.callable(BBB.PreferenceInfo) and BBB:PreferenceInfo("panel.bank") or nil
    BBB:RegisterPreference({
        -- On the bank panel's line and page, offered with it: the loot frame's line has no room
        -- for a third switch at the shipped window, and a line whose words run past the tab's
        -- second column would move every switch standing in it.
        id = F.PREF, page = type(bank) == "table" and bank.page or "game", group = "panels",
        kind = "toggle", default = false,
        beside = "panel.bank", command = "/bbb step",
        offered = function(self) return self:PreferenceOffered("panel.bank") end,
        read = function() return F.isOpen() end,
        write = function(_, on)
            if on then return F.show() end
            return F.hide()
        end,
        label = function() return label("PREF_LEVELING_KEEP_LABEL", "Leveling") end,
        text = F.TEXT.switch,
        hint = F.TEXT.hint,
    })
end

shared.menuEntry(function()
    return { kind = "check", text = F.TEXT.switch(), hint = F.TEXT.hint,
        checked = function() return F.isOpen() end,
        onToggle = function(on)
            if F.callable(BBB.SetPreference) then pcall(BBB.SetPreference, BBB, F.PREF, on == true) end
        end }
end)

-- Left shown, it comes back with the world: after a reload, a zone change or a login.
do
    local okFrame, watcher = pcall(_G.CreateFrame, "Frame")
    if okFrame and type(watcher) == "table" then
        F.call(watcher, "SetScript", "OnEvent", function()
            if F.isOpen() and not F.shown() then F.show() end
        end)
        F.call(watcher, "RegisterEvent", "PLAYER_ENTERING_WORLD")
    end
end

--- The banner once it was first shown, else nil: for a picture or a test to read.
function UI.LevelingBannerFrame()
    return F.frame
end

--- The profession and the key of the current step the banner shows on screen now, or nil.
function UI.LevelingBannerShows()
    if F.frame == nil or not F.visible() or F.view ~= 1 then return nil end
    return F.line, F.currentKey
end

--- `/bbb step`: the banner shown, or hidden where it stands, through its Settings switch.
--- Answers whether it moved.
function BBB.LevelingBannerToggle()
    if not F.callable(BBB.SetPreference) then return false end
    local ok, done = pcall(BBB.SetPreference, BBB, F.PREF, not F.shown())
    return ok and done == true
end
