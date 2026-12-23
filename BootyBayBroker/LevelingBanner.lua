-- LevelingBanner.lua — the Leveling route's current step on a small banner the player moves
-- by dragging, so the route can be followed with the window shut. WoW Forever only:
-- `_Mainline.toc` lists it under the camelot tag, after LevelingView.lua, whose seam it takes at load.
--
-- One profession's step at a time, the one the Leveling page showed last or the one picked
-- here: the recipe, its points, its crafts and one line of what it still asks, with the page's
-- own Craft press, the one that opens the profession's window, Shop missing and Directions, and
-- two arrows that only show the step before and after; at a trainer, the next lesson the route
-- needs, its fee and the press that learns it (TrainerPress.lua). It reads the route held through
-- BBB:LevelingBannerRoute, never a view model, and while the route's profession window is open
-- keeps the model its Craft press reads current through BBB:LevelingBannerRefresh, the page's
-- own build made quietly, so it starts no solve or walk; it names no price reader and draws no
-- money but that fee. The first press of Shop missing or Craft on a route brings it, beside the
-- game's quest list and never partly under our own window; it goes once the route is done, and its
-- close mark ends that for the character. The Settings switch, `/bbb step` and the page's check are
-- one switch, which shows it at any time.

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
    PRESS_HEIGHT = 22, WIDTH_MIN = 240, WIDTH_MAX = 340, PLACE_MAX = 4096, LINE_MAX = 99999,
    NAME_BYTES = 80,
    HOME_X = -24, HOME_Y = -380, TALLEST = 160, PREF = "leveling.banner", LANE = "levelingBanner",
    -- The game's quest list where it is laid out nowhere yet: its column under the minimap.
    QUESTS = { width = 260, top = 260 },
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
        store.open, store.done = true, nil
        return true
    end
    local store = F.store(false)
    if store ~= nil then store.open, store.done = nil, nil end
    return true
end

-- Whether a press on a route may bring it: this character never shut it, or it went by itself
-- with a route done (`done`). Shut by the player it leaves its store behind and stays away.
function F.mayCome()
    if not F.callable(BBB.CharacterDb) then return false end
    local ok, db = pcall(BBB.CharacterDb, true)
    if not ok or type(db) ~= "table" then return false end
    if rawget(db, "levelingBanner") == nil then return true end
    local store = F.store(false)
    return store ~= nil and store.done == true
end

function F.storedPlace()
    local store = F.store(false)
    if store == nil then return nil end
    local x, y = F.int(store.x, 0, F.PLACE_MAX), F.int(store.y, 0, F.PLACE_MAX)
    if x == nil or y == nil then return nil end
    return x, y
end

-- The profession whose route it follows, kept for the next session: only that route's end puts the
-- banner away.
function F.storedLine()
    local store = F.store(false)
    return store ~= nil and F.int(store.line, 1, F.LINE_MAX) or nil
end

function F.follow(line)
    F.followed = line
    local store = F.store(false)
    if store ~= nil and store.line ~= line then store.line = line end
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

-- A frame's left, right, top and bottom edges on the interface's own scale; nil where it has none.
function F.edges(frame)
    local _, left = F.call(frame, "GetLeft")
    local _, right = F.call(frame, "GetRight")
    local _, top = F.call(frame, "GetTop")
    left, right, top = F.number(left), F.number(right), F.number(top)
    if left == nil or right == nil or top == nil or right <= left then return nil end
    local _, own = F.call(frame, "GetEffectiveScale")
    local _, whole = F.call(_G.UIParent, "GetEffectiveScale")
    own, whole = F.number(own) or 1, F.number(whole) or 1
    local k = whole > 0 and own / whole or 1
    local _, bottom = F.call(frame, "GetBottom")
    return left * k, right * k, top * k, (F.number(bottom) or 0) * k
end

-- Its home: beside the game's quest list, level with its top, on the side toward the middle of
-- the screen, or past it where the list stands at the left. Answers the corner it hangs by, which
-- the list holds still as the banner's width moves, and that corner's place; nil for no room.
function F.besideQuests()
    local parent, frame = _G.UIParent, F.frame
    local _, pw = F.call(parent, "GetWidth")
    local _, ph = F.call(parent, "GetHeight")
    local _, fh = F.call(frame, "GetHeight")
    pw, ph, fh = F.number(pw), F.number(ph), F.number(fh) or 0
    if pw == nil or ph == nil then return nil end
    local left, right, top = F.edges(rawget(_G, "ObjectiveTrackerFrame"))
    if left == nil then left, right, top = pw - F.QUESTS.width, pw, ph - F.QUESTS.top end
    top = math.floor(math.max(math.min(top, ph), fh))
    if left - F.PAD >= F.WIDTH_MAX then return "TOPRIGHT", math.floor(left - F.PAD), top end
    if pw - right - F.PAD >= F.WIDTH_MAX then return "TOPLEFT", math.ceil(right + F.PAD), top end
    return nil
end

-- Where the player left it, kept on a screen smaller than the one it was left on; else its home.
function F.place()
    local frame, parent = F.frame, _G.UIParent
    F.call(frame, "ClearAllPoints")
    local x, y = F.storedPlace()
    if x == nil then
        local corner, at, top = F.besideQuests()
        if corner ~= nil then
            F.call(frame, "SetPoint", corner, parent, "BOTTOMLEFT", at, top)
        else
            F.call(frame, "SetPoint", "TOPRIGHT", parent, "TOPRIGHT", F.HOME_X, F.HOME_Y)
        end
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

-- Whether the place it would take, at its widest, lies partly under our own open window.
function F.underWindow(win)
    local left, right, top, bottom = F.edges(win)
    if left == nil or not F.isShown(win) then return false end
    local x, y = F.storedPlace()
    if x == nil then
        local corner, at, level = F.besideQuests()
        if corner == nil then
            local _, pw = F.call(_G.UIParent, "GetWidth")
            local _, ph = F.call(_G.UIParent, "GetHeight")
            corner, at, level = "TOPRIGHT", (F.number(pw) or 0) + F.HOME_X, (F.number(ph) or 0) + F.HOME_Y
        end
        x, y = corner == "TOPRIGHT" and at - F.WIDTH_MAX or at, level
    end
    return x < right and x + F.WIDTH_MAX > left and y > bottom and y - F.TALLEST < top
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

-- What this character carries, counted once a paint.
function F.carried()
    if F.bags == nil then F.bags = F.ask("CraftCarried") or { byId = {} } end
    return F.bags
end

-- What the current step is short of most by the last plan, as the bags, the banks a craft draws on
-- and the mail stand now: "Linen Cloth  12 / 58"; or, where only the mail holds the rest, to collect
-- it. nil where nothing is missing, where no plan made at this skill stands, and while a batch runs,
-- whose every cast moves the count.
function F.shortWords(route, step)
    local vm = route.vm
    if F.batch or vm == nil or not step.current or vm.skill ~= route.skill then return nil end
    local item, have, need = F.ask("LevelingStepShort", route.line, F.carried())
    if item ~= nil then return W.held(shared.itemName(item), have, need), "warn" end
    if have ~= true then return nil end
    return label("CRAFT_LEVEL_COLLECT_MAIL", "Collect your mail."), "info"
end

-- The banner's words and their state, by what the player acts on first: what the step owes before
-- its craft, else what it is short of. The third answer is true where they say why nothing of the
-- current step can be crafted yet; the fourth is the better route waiting on the page, which stands
-- on a line of its own behind either.
function F.clause(route, step)
    local ahead = step.current and not step.gap
    local offer = ahead and route.offer
        and label("CRAFT_LEVEL_BANNER_OFFER", "The Leveling page has a better route.") or nil
    local word, state = shared.mark(route, step)
    if word ~= nil then return word, state, true, offer end
    if not ahead then return nil end
    local short, tone = F.shortWords(route, step)
    return short, tone, short ~= nil, offer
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

-- The profession the page showed last this session, else the one the banner followed when it was
-- last on screen, else the one the page remembers; else the first with a route held, else the first.
function F.chooseLine(profs, routed)
    local now, before = shared.pageLine()
    for _, want in ipairs({ now or 0, F.storedLine() or 0, before or 0 }) do
        for _, prof in ipairs(profs) do
            if prof.line == want then return want end
        end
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
-- press in the Craft place at the right end (Craft, the one that opens the profession's window, a
-- trainer's lesson, or the one that opens the page).
function F.rowPresses()
    local frame, out = F.frame, {}
    for _, press in ipairs({ frame.directions, frame.shop }) do
        if F.isShown(press) then out[#out + 1] = press end
    end
    return out
end

function F.craftShown()
    for _, press in ipairs({ F.frame.page or false, F.frame.learn or false }) do
        if press and F.isShown(press) then return press end
    end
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
    if stepping or F.isShown(frame.recipe) then y = y + F.ARROW + F.GAP end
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
-- page's, and either press is handed here to stand in the place.

-- Whether the game refused the craft to addons this session: the craft family then builds a bar's
-- row for its press, which has no place here.
function F.refused(press)
    local ok, mechanism = F.call(press, "Mechanism")
    return ok and mechanism == "player-executes"
end

-- A click that made nothing says why on the banner's line until the next press or step: the craft
-- family writes those words beside its press, a line this place does not show. One that crafts is
-- drawn in the click, which takes them off.
F.watched = setmetatable({}, { __mode = "k" })
function F.watchStops(press)
    if F.watched[press] or not F.callable(press.Phase) then return end
    F.watched[press] = true
    F.call(press, "HookScript", "OnClick", function()
        local phase = F.phase()
        if phase == "pending" then return F.paint() end
        if phase ~= "review" then return end
        local host = F.frame.craftHost
        local ok, words = F.call(host and host.craftLocalReason, "GetText")
        if not ok or type(words) ~= "string" or words == "" then return end
        -- The step may have moved under the click: the words stand over the one it is now.
        local route = F.ask("LevelingBannerRoute", F.line)
        local first = type(route) == "table" and route.state == "route" and route.steps[1] or nil
        if first ~= nil then F.currentKey = first.key end
        F.said, F.saidShop = UI.OpenOnCapital(words), nil
        F.setLine(F.said)
        F.layout()
    end)
end

function F.placeCraft(press)
    local frame = F.frame
    if frame == nil or type(press) ~= "table" then return end
    F.watchStops(press)
    local before = F.craftPlaced
    if before ~= nil and before ~= press then F.call(before, "Hide") end
    F.craftPlaced = press
    F.call(press, "SetParent", frame)
    local ok, fit = F.call(press, "FitWidth")
    fit = ok and F.number(fit) or nil
    if fit ~= nil and fit > 0 then F.call(press, "SetWidth", fit) end
    F.call(press, "SetHeight", F.PRESS_HEIGHT)
    if F.refused(press) then
        F.call(press, "Hide")
        if before ~= press then F.requestPaint() end
    elseif not F.craftAway then
        F.call(press, "Show")
    end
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
    if not shown and F.P ~= nil then F.P.missed = nil end
    F.setShown(F.craftPlaced, shown)
end

-- A second place of the page's Craft press, under the page's own switch: off, the banner mounts
-- neither that press nor the one that opens the profession's window.
function F.mountCraft(frame)
    if BBB.LEVELING_CRAFT_PRESS_ENABLED ~= true then return end
    if not (F.callable(BBB.CraftMountLocalConfirm) and F.callable(UI.Frame)) then return end
    local host = UI.Frame(frame)
    if host == nil then return end
    F.call(host, "Hide")
    frame.craftHost = host
    F.craftAway = true
    F.P = { lane = F.LANE, place = F.placeCraft, carried = F.carried,
        visible = function() return F.visible() and not F.craftAway end,
        repaint = function() F.requestPaint() end, soon = function() F.requestPaint() end,
        before = function() F.said, F.saidShop = nil, nil end }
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
end

-- ── Painting ────────────────────────────────────────────────────────────────

-- Every press put away but `keep`, and with `craft` the Craft place, which stand on: hidden and shown
-- again they would lose a click under way.
function F.hidePresses(keep, craft)
    for _, key in ipairs({ "directions", "shop", "page", "learn" }) do
        local press = F.frame[key]
        if press ~= keep then F.setShown(press, false) end
    end
    if not craft then F.showCraft(false) end
end

-- What the last press said, or the clause; `state` "warn" is amber. `whole` for words the label is
-- to draw as they are: a trainer's fee, whose coins are art, or two lines.
function F.setLine(words, state, whole)
    local line = F.frame.clause
    if whole and words ~= nil then
        line:SetResolver(function() return words end)
    else
        line:SetUntrusted(words)
    end
    shared.ink(line, state == "warn" and "warn" or "text.mid")
    F.setShown(line, words ~= nil)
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
        local said, words = shared.shopWhy(vm, shared.listName(vm))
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
    F.painting, F.bags = true, nil
    local ok, err = pcall(F.paintShown, frame, build == true)
    F.painting, F.bags = nil, nil
    F.layout()
    if not ok then error(err, 0) end
end

function F.paintShown(frame, build)
    local profs, routed = F.professions()
    F.routedProfs = routed
    local lesson = F.lesson()
    local line = lesson ~= nil and lesson.line or F.chooseLine(profs, routed)
    if line ~= F.line then
        F.line, F.view = line, 1
        F.unsay()
    end
    F.batch = F.batchRuns()
    -- The model the Craft press reads kept current while the route's profession window is
    -- open (BBB:LevelingBannerRefresh), never while a batch runs, and only for a press mounted.
    if build and line ~= nil and F.P ~= nil and not F.batch then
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
    if F.ends(route) then return F.finish() end
    if current ~= nil then F.follow(line) end
    -- The view goes back to the current step when that step moves.
    local key = current and current.key or nil
    if key ~= F.currentKey then
        F.currentKey, F.view = key, 1
        F.unsay()
    end
    if F.view > #steps then F.view = math.max(1, #steps) end
    F.setShown(frame.recipe, true)
    if lesson ~= nil then
        shared.holdWhere(F.where, line, route or {}, nil)
        return F.paintLesson(frame, lesson)
    end
    if F.lessonKey ~= nil then
        F.lessonKey = nil
        F.unsay()
    end
    F.setShown(frame.learn, false)
    local step = steps[F.view]
    if step == nil then
        local rank = route ~= nil and route.rankNext and W.nextRank(route, route.maxRank) or nil
        frame.recipe:SetUntrusted(F.stateTitle(route))
        F.setShown(frame.recipe, rank == nil)
        F.setShown(frame.meta, false)
        F.setShown(frame.prev, false)
        F.setShown(frame.next, false)
        local opens = rank == nil and F.offerUnread(route, line)
        F.hidePresses(frame.page, opens)
        F.setShown(frame.page, not opens)
        if opens then
            F.setLine(F.P.missed and W.openByHand(route) or nil)
        else
            F.setLine(rank, "warn", true)
            F.call(frame.page, "FitWidth")
        end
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
    local held, now = F.saidShop, F.shopCount(route)
    if held ~= nil and (held.short ~= now.short or held.buy ~= now.buy) then F.said, F.saidShop = nil, nil end
    local words, state, owes, offer = F.clause(route, step)
    F.paintDirections(route, step, line)
    F.paintShop(route)
    -- Only the current step is ever crafted.
    F.pageStands = nil
    if F.view ~= 1 then
        F.showCraft(false)
    elseif F.paintCraftPlace(route, step, line, build, owes == true) == true then
        -- What the bags cover is made in the game's window: that before what the rest is short of.
        words, state = UI.OpenOnCapital(W.byHand()), nil
    end
    if offer ~= nil then words, state = words and words .. "\n" .. offer or offer, words and state or "info" end
    F.setShown(frame.page, F.pageStands == true)
    -- What the last press said stands before the step's own line.
    local said = F.said or (F.P ~= nil and F.P.missed and W.openedNothing()) or nil
    if said ~= nil then words, state = said, nil end
    F.setLine(words, state, said == nil or said == F.saidLesson)
end

-- What a route is short of and what that costs, by its last plan; empty where none stands.
function F.shopCount(route)
    local vm = type(route) == "table" and route.vm or nil
    local shop = vm ~= nil and type(vm.shop) == "table" and vm.shop or {}
    return { short = tonumber(shop.short), buy = tonumber(shop.buy) }
end

-- What the last press said, let go with what it was said over; what a trainer's press refused stands
-- on while his window does.
function F.unsay()
    if F.said == nil or F.said ~= F.saidLesson then F.said, F.saidShop = nil, nil end
end

-- ── At a trainer ────────────────────────────────────────────────────────────

-- The next lesson a route held needs of the trainer whose window is open (TrainerPress.lua).
function F.lesson()
    local offer = F.ask("TrainerLearnOffer")
    if type(offer) ~= "table" or offer.spellId == nil or F.safe(offer.name, F.NAME_BYTES) == nil then
        return nil
    end
    return offer
end

-- Whether the lesson drawn has stood the settle time: the press takes no click before it has.
function F.lessonStood()
    local now = F.number(BBB.ClientCall(rawget(_G, "GetTime")))
    if now == nil then return false end
    if F.lessonAt == nil then F.lessonAt = now end
    return now - F.lessonAt >= (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0)
end

function F.lessonMark(lesson)
    return lesson ~= nil and tostring(lesson.spellId) .. ":" .. tostring(lesson.fee) or nil
end

-- The lesson in the step's place: its name, its fee and the one press that learns it.
function F.paintLesson(frame, lesson)
    local key = F.lessonMark(lesson)
    if F.lessonKey ~= key then
        F.lessonKey, F.lessonAt = key, nil
        F.unsay()
    end
    F.offered = lesson
    frame.recipe:SetUntrusted(F.safe(lesson.name, F.NAME_BYTES))
    local fee = BBB.FormatLabel("CRAFT_LEVEL_BANNER_FEE", "Fee: %s", shared.money(lesson.fee) or "")
    frame.meta:SetResolver(function() return fee end)
    F.setShown(frame.meta, true)
    F.setShown(frame.prev, false)
    F.setShown(frame.next, false)
    F.hidePresses(frame.learn)
    F.setShown(frame.learn, true)
    F.call(frame.learn, "FitWidth")
    -- `pending`: the game has not answered the lesson last bought; `early`: the trainer's press
    -- takes no click yet either.
    local stood = F.lessonStood()
    if lesson.pending or lesson.early or not stood then
        frame.learn:SetReason("UI_CONFIRM_NOT_READY", UI.NotReadyText())
    else
        frame.learn:SetReason(nil)
    end
    if not stood and F.callable(BBB.ClientAfter) then
        BBB.ClientAfter(tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0, F.requestPaint)
    end
    F.setLine(F.said, nil, true)
end

-- The purchase is the trainer press's own: it reads the lesson, its fee and the gold again.
function F.onLearn()
    local lesson = F.offered
    if lesson == nil or F.lessonKey == nil or not F.lessonStood() then return end
    local learned, _, said = F.ask("TrainerLearnPress", lesson)
    F.said, F.saidShop = learned ~= true and said or nil, nil
    F.saidLesson = F.said
    F.paint()
end

function F.showPage()
    F.showCraft(false)
    F.pageStands = true
    F.call(F.frame.page, "FitWidth")
end

-- The Craft place on the current step: the craft family's press over a current model, as the
-- page paints it; with none, the press that opens the profession's window where it is shut and
-- the bags cover a craft, and the Craft press not ready while a fight or a batch holds the build
-- back. Nothing stands there while the step's own line says what it owes (`owes`), nor once the
-- game refused the craft to addons, and then it answers true: the player crafts the step in the
-- game's window. The press that opens the page stands there only where no model can be built for
-- the route held.
function F.paintCraftPlace(route, step, line, build, owes)
    -- No Craft place mounted: nothing stands there.
    if F.P == nil then return end
    -- A press the game has keeps what it has, wherever the model stands, and stands only under
    -- the step its batch crafts while that is its own profession's current step.
    local press = F.ask("CraftLocalConfirmButton", F.LANE)
    local ok, phase = F.call(press, "Phase")
    if ok and (phase == "pending" or phase == "blizzard_confirm") then
        local plan = F.P.plan
        return F.showCraft(type(plan) ~= "table" or (plan.lineId == line and F.batchStep() == F.currentKey))
    end
    if route.craft then
        F.showCraft(true)
        local covered = shared.paintCraft(F.P, route.vm, route.vm.steps[1]) ~= false
        local byHand = F.refused(press) and F.craftPlaced == press
        if byHand or (owes and not covered) then F.showCraft(false) end
        return byHand and covered
    end
    if route.unbuilt then return F.showPage() end
    local toLearn = step.gap or step.learn ~= nil or step.rank ~= nil
        or (type(step.tools) == "table" and step.tools[1] ~= nil)
    if toLearn then return F.showCraft(false) end
    -- What the press would make, by the bags as they are: another profession may make it.
    local plan = F.planOf(route, step, line)
    local name, craftLine = plan and plan.line or route.name, plan and plan.craftLine or line
    local open, child = F.ask("CraftOpenLineNames")
    local shut = open ~= name and child ~= name
    if shut and not F.covered(plan, step, line) then return F.showCraft(false) end
    F.showCraft(true)
    if shut then
        if shared.offerOpen(F.P, name, craftLine) then return end
        -- No press opens it here: the Craft press says why it waits, as the page's does.
        return F.greyCraft(press, F.ask("CraftRefusalText", "house_closed"))
    end
    -- The window open and no model built yet: a paint that may not build asks for one that may.
    if not build then F.requestPaint() end
    F.greyCraft(press, F.heldWhy())
end

-- The press that opens the window of a profession never opened here, in the Craft place, where no batch
-- the game has keeps it: whether it stands.
function F.offerUnread(route, line)
    if F.P == nil or route == nil or route.state ~= "unread"
        or F.ask("ProfessionCanOpen", route.name, line) ~= true then
        return false
    end
    local phase = F.phase()
    if phase == "pending" or phase == "blizzard_confirm" then return false end
    F.showCraft(true)
    if shared.offerOpen(F.P, route.name, line) then return true end
    F.showCraft(false)
    return false
end

-- What the Craft press makes of the step drawn, while the last model built still stands for it.
function F.planOf(route, step, line)
    local first = route.vm ~= nil and type(route.vm.steps) == "table" and route.vm.steps[1] or nil
    if type(first) ~= "table" or first.key ~= step.key then return nil end
    local plan = F.ask("LevelingCraftStep", line, F.carried())
    return type(plan) == "table" and plan or nil
end

function F.covered(plan, step, line)
    if plan ~= nil then return F.ask("LevelingPlanCovered", plan, F.carried()) ~= false end
    return F.ask("LevelingStepCovered", line, step.recipe, F.carried()) ~= false
end

function F.greyCraft(press, why)
    if press == nil then return end
    if F.refused(press) then return F.showCraft(false) end
    F.placeCraft(press)
    shared.greyCraft(F.P, press, why)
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
    -- What it says stands while the shopping count and total it was said over do, and until the
    -- first goods come (F.onModel).
    F.said, F.saidShop = said, F.shopCount(F.ask("LevelingBannerRoute", route.line))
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
    frame.clause = UI.Label(frame, { font = "small", color = "text.mid", wrap = true, maxLines = 4 })
    frame.directions = UI.Button(frame, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = "TRAVEL_GO", fallback = "Directions", onClick = F.onDirections })
    frame.shop = UI.Button(frame, { kind = "secondary", fit = true,
        key = "CRAFT_NEEDS_SHOP", fallback = "Shop missing", onClick = F.onShop })
    if frame.shop ~= nil then frame.shop._hintFn = function() return F.shopHint end end
    F.shopWhyFn = function() return F.shopWhyText end
    frame.page = UI.Button(frame, { kind = "primary", fit = true, onClick = F.onPage })
    if frame.page ~= nil then frame.page:SetWords(F.TEXT.page) end
    frame.learn = UI.Button(frame, { kind = "primary", fit = true,
        key = "CRAFT_LEVEL_MARK_LEARN", fallback = "Learn", onClick = F.onLearn })
    for _, region in ipairs({ frame.directions, frame.shop, frame.page, frame.learn }) do
        F.call(region, "SetHeight", F.PRESS_HEIGHT)
        F.call(region, "Hide")
    end
    F.mountCraft(frame)
    local okEvents, events = pcall(_G.CreateFrame, "Frame")
    F.events = okEvents and events or nil
    F.call(F.events, "SetScript", "OnEvent", function(_, event)
        if event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_CLOSE" then
            shared.forgetRows()
        elseif event == "TRAINER_CLOSED" and F.saidLesson ~= nil then
            F.said, F.saidLesson = F.said ~= F.saidLesson and F.said or nil, nil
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
    if F.callable(BBB.TrainerNeedsWatch) then pcall(BBB.TrainerNeedsWatch, BBB, F.requestPaint) end
    shared.onPaint(F.requestPaint)
    return true
end

-- ── Showing and hiding ──────────────────────────────────────────────────────

-- The client ends every craft batch, whole or cut short, with UPDATE_TRADESKILL_CAST_STOPPED: a
-- batch from any press brings the Craft press it held back.
F.EVENTS = { "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "TRADE_SKILL_SHOW",
    "TRADE_SKILL_CLOSE", "UPDATE_TRADESKILL_CAST_STOPPED", "TRAINER_SHOW", "TRAINER_UPDATE",
    "TRAINER_CLOSED", "DISPLAY_SIZE_CHANGED", "UI_SCALE_CHANGED" }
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

function F.show()
    F.awaits = nil
    if not F.build() then return false end
    if not F.setOpen(true) then return false end
    if not F.shown() then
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
    F.followed, F.awaits = nil, nil
    if F.frame ~= nil then F.call(F.frame, "Hide") end
    return true
end

-- What a press of Shop missing or Craft on a route calls, on the page and here. Where our own window
-- would cover part of it, it comes once that window closes.
function F.bring()
    if F.shown() or not F.mayCome() then return false end
    local win = F.callable(UI.WindowFrame) and UI.WindowFrame() or nil
    if not F.underWindow(win) then return F.show() end
    F.awaits = win
    if F.hooked ~= win then
        F.hooked = win
        -- Hidden with the game's interface it is still open.
        F.call(win, "HookScript", "OnHide", function()
            if F.awaits ~= win or F.isShown(win) then return end
            F.awaits = nil
            if not F.shown() and F.mayCome() then F.show() end
        end)
    end
    return false
end

-- Whether the route it followed is done: it goes, until a press on another brings it. One that waits
-- on nothing but the next rank stays until that is trained.
function F.ends(route)
    return type(route) == "table" and route.done and not route.rankNext and F.followed == route.line
end

-- The route it followed is done: it goes by itself, and the next press on a route brings it back.
function F.finish()
    F.hide()
    local store = F.store(false)
    if store ~= nil then store.done = true end
end

-- Shown again with its parent (the interface hidden and shown): drawn afresh.
function F.onShow()
    if F.showing then return end
    F.listen(true)
    shared.forgetRows()
    F.paint()
end

-- Something the route reads changed. The recipe rows the Craft press reads go with the bags and
-- the recipes, whether or not the page was ever built to forget them; goods in the bags or the mail
-- end what Shop missing said, and the count of what is still short has the line back.
function F.onModel(reason)
    if reason == "bags" or reason == "recipes" then shared.forgetRows() end
    if F.saidShop ~= nil and (reason == "bags" or reason == "coming") then F.said, F.saidShop = nil, nil end
    F.requestPaint()
end

-- Hidden, it holds no press armed and hears nothing.
function F.onHide()
    F.paintDue, F.said, F.saidShop, F.saidLesson = nil, nil, nil, nil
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

shared.onFollow(F.bring)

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
            if not F.isOpen() or F.shown() then return end
            -- Left on a route that is done, it goes as it would have then.
            F.followed = F.storedLine()
            F.show()
        end)
        F.call(watcher, "RegisterEvent", "PLAYER_ENTERING_WORLD")
    end
end

--- The banner once it was first shown, else nil: for a picture or a test to read.
function UI.LevelingBannerFrame()
    return F.frame
end

--- The profession and the key of the current step the banner shows on screen now, or nil: its route
--- done, it goes at its next paint and says no more of it.
function UI.LevelingBannerShows()
    if F.frame == nil or not F.visible() or F.view ~= 1 then return nil end
    if F.ends(F.ask("LevelingBannerRoute", F.line)) then return nil end
    return F.line, F.currentKey
end

--- `/bbb step`: the banner shown, or hidden where it stands, through its Settings switch.
--- Answers whether it moved.
function BBB.LevelingBannerToggle()
    if not F.callable(BBB.SetPreference) then return false end
    local ok, done = pcall(BBB.SetPreference, BBB, F.PREF, not F.shown())
    return ok and done == true
end
