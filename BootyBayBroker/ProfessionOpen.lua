-- The press that opens a profession's window by casting that profession's own spell through the
-- game's secure button. It never crafts. Retail and WoW Forever only.

local _, BBB = ...

local ActionKit = BBB.ActionKit
local S = BBB.SecurePress

local F = {}

F.FAMILY = "craft"
-- Seconds a click waits for its window. Casting the spell of a profession whose window is open
-- shuts it, so no second cast is made while one may be about to open.
F.WAIT = 1
-- Bounds on the slots GetProfessions may answer and on the spells read of one profession.
F.SLOTS, F.SPELLS = 12, 8
-- Skill lines whose spell of the same name opens no crafting window: Fishing's casts a line,
-- Archaeology's opens a page of its own.
F.NO_CRAFTS = { [356] = true, [794] = true }

F.EVENTS = { "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE", "TRADE_SKILL_LIST_UPDATE",
    "TRADE_SKILL_DATA_SOURCE_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "SKILL_LINES_CHANGED" }
-- Fired at every craft and filter too. Heard because WoW Forever's open window can change to
-- another profession with no TRADE_SKILL_SHOW.
F.OFTEN = { TRADE_SKILL_LIST_UPDATE = true, TRADE_SKILL_DATA_SOURCE_CHANGED = true }

F.places = {}    -- every place the press stands in
F.latch = {}     -- the refusal they share: one holds them all for the session
F.missed = {}    -- the skill lines whose last click opened nothing
F.wait = nil     -- the click under way, `{ line, name, at }`
F.fight = nil    -- a fight announced and not over: the event leads the client's own answer
F.absent = nil   -- this client has no such button
F.stood = nil    -- the skill line the game's window stood on when the surfaces were last told
F.none = nil     -- the last page to ask was told that the character has no profession to open
F.listener = nil
F.told = nil

-- ── What the client says ────────────────────────────────────────────────────

function F.whole(value)
    value = BBB.PlainValue(value)
    if type(value) == "number" and value == value and value == math.floor(value) then return value end
    return nil
end

function F.api(name)
    local ns = rawget(_G, "C_TradeSkillUI")
    local fn = type(ns) == "table" and ns[name] or nil
    return S.callable(fn) and fn or nil
end

function F.on()
    if not S.callable(BBB.ActionFamilyEnabled) then return false end
    local ok, on = pcall(BBB.ActionFamilyEnabled, BBB, F.FAMILY)
    return ok and on == true
end

function F.inFight()
    return F.fight == true or ActionKit.inCombat("closed")
end

-- This character's professions in the game's order, `{ name, line, count, offset }`: its skill
-- line, how many spells it has and where they stand in the spellbook. One the client does not
-- name whole is left out, and the second answer is then false: there may be more.
function F.professions()
    local out = {}
    local list, info = rawget(_G, "GetProfessions"), rawget(_G, "GetProfessionInfo")
    if not (S.callable(list) and S.callable(info)) then return out, false end
    local slots = { pcall(list) }
    local all = slots[1]
    -- An empty slot is a hole in the list, so `#` cannot be used.
    for i = 2, F.SLOTS + 1 do
        local index = F.whole(slots[i])
        local read = type(slots[i]) == "nil"
        if index ~= nil then
            local ok, name, _, _, _, count, offset, line = pcall(info, index)
            name = BBB.PlainValue(name)
            count, offset, line = F.whole(count), F.whole(offset), F.whole(line)
            read = ok and type(name) == "string" and name ~= "" and count and offset and line and true or false
            if read then out[#out + 1] = { name = name, line = line, count = count, offset = offset } end
        end
        all = all and read
    end
    return out, all
end

-- Whether the window of the profession of skill line `line` lists recipes once it was opened: not Fishing's
-- nor Archaeology's, nor by the recipe book a gathering one's, which may list none however often it is.
function F.listsRecipes(line)
    local comes = BBB.LevelingComesWithRecipe
    return not F.NO_CRAFTS[line] and not (S.callable(comes) and comes(BBB, line) == false)
end

-- The first spell the game says can show a crafting window; on a client without that call (Retail),
-- the one that bears the profession's name.
function F.spell(slot)
    local book = rawget(_G, "C_SpellBook")
    local read = type(book) == "table" and book.GetSpellBookItemInfo or nil
    if not S.callable(read) then return nil end
    local enum = rawget(_G, "Enum")
    local banks = type(enum) == "table" and enum.SpellBookSpellBank or nil
    local bank = type(banks) == "table" and banks.Player or 0
    local shows = F.api("CanTradeSkillShowCraftingUI")
    for i = 1, math.min(slot.count, F.SPELLS) do
        local ok, item = pcall(read, slot.offset + i, bank)
        local spell = ok and type(item) == "table" and F.whole(item.spellID) or nil
        if spell ~= nil and shows ~= nil then
            local said, can = pcall(shows, spell)
            if said and BBB.PlainValue(can) == true then return spell end
        elseif spell ~= nil and not F.NO_CRAFTS[slot.line]
            and BBB.PlainValue(item.name) == slot.name
            and BBB.PlainValue(item.isPassive) == false then
            return spell
        end
    end
    return nil
end

-- The skill line the game's window stands open on: 0 for none, nil where the client does not say.
function F.openLine()
    for _, name in ipairs({ "GetChildProfessionInfo", "GetBaseProfessionInfo" }) do
        local read = F.api(name)
        if read == nil then return nil end
        local ok, info = pcall(read)
        local id = ok and type(info) == "table" and F.whole(info.professionID) or nil
        if id == nil then return nil end
        if id ~= 0 then
            -- WoW Forever opens the profession's child line, which names its parent.
            if type(info.parentProfessionID) == "nil" then return id end
            local parent = F.whole(info.parentProfessionID)
            return parent == 0 and id or parent
        end
    end
    return 0
end

-- true, false, or nil where the client does not say.
function F.openOn(slot)
    local line = F.openLine()
    if line == nil then return nil end
    if line == 0 then return false end
    if line == slot.line then return true end
    if S.callable(BBB.CraftOpenLineNames) then
        local ok, name, child = pcall(BBB.CraftOpenLineNames, BBB)
        if ok and (BBB.PlainValue(name) == slot.name or BBB.PlainValue(child) == slot.name) then
            return true
        end
    end
    return false
end

-- The slot and the spell a press casts. nil also while the window is open or the client does not
-- say, since the spell would shut an open one.
function F.target(name, line)
    if not F.on() then return nil end
    for _, slot in ipairs(F.professions()) do
        if slot.name == name or (line ~= nil and slot.line == line) then
            if F.openOn(slot) ~= false then return nil end
            local spell = F.spell(slot)
            if spell == nil then return nil end
            return slot, spell
        end
    end
    return nil
end

-- As `F.target`, but nil too once the game refused the press or on a client without its button. A
-- fight only greys the press, so it does not count here.
function F.opens(name, line)
    if F.latch.word ~= nil or F.absent then return nil end
    return F.target(name, line)
end

-- ── A click under way ───────────────────────────────────────────────────────

function F.settle(now, passed)
    local wait = F.wait
    if wait == nil then return end
    if F.openOn(wait) == true then
        F.wait, F.missed[wait.line] = nil, nil
    elseif passed or (now ~= nil and now - wait.at >= F.WAIT) then
        F.wait, F.missed[wait.line] = nil, true
    end
end

-- One repaint a frame later, because the game shows and hides its window inside its own event.
function F.tell()
    if F.latch.word ~= nil then F.paintAll() end
    if F.told then return end
    F.told = true
    local function run()
        F.told, F.stood = nil, F.openLine()
        local seen = {}
        for _, place in ipairs(F.places) do
            local changed = place.changed
            if S.callable(changed) and not seen[changed] then
                seen[changed] = true
                pcall(changed)
            end
        end
    end
    if not BBB.ClientAfter(0, run) then run() end
end

-- Greys the press in a fight, while a click waits for its window, and once the game refused it.
function F.paint(place)
    if place.name == nil then return end
    if F.latch.word ~= nil then
        place.face:SetReason("CRAFT_BLOCKED_HOUSE_CLOSED", function()
            return BBB:CraftRefusalText("house_closed")
        end)
    elseif F.inFight() then
        place.face:SetReason("IN_COMBAT")
    elseif F.wait ~= nil then
        place.face:SetReason("UI_CONFIRM_NOT_READY", BBB.UI.NotReadyText())
    else
        place.face:SetReason(nil)
    end
end

function F.paintAll()
    for _, place in ipairs(F.places) do F.paint(place) end
end

function F.onEvent(_, event)
    if event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
        F.fight = event == "PLAYER_REGEN_DISABLED" or nil
        return F.paintAll()
    end
    if F.OFTEN[event] and F.openLine() == F.stood then return end
    -- Fired at every point of skill too: only the first profession learned changes what a page says.
    if event == "SKILL_LINES_CHANGED" and (not F.none or BBB:ProfessionNoneToOpen()) then return end
    if event == "TRADE_SKILL_SHOW" then F.missed = {} end
    F.settle(S.frameNow())
    F.tell()
end

function F.listen()
    if F.listener ~= nil then return end
    local create = rawget(_G, "CreateFrame")
    if not S.callable(create) then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" then return end
    F.listener, F.stood = frame, F.openLine()
    pcall(frame.SetScript, frame, "OnEvent", F.onEvent)
    for _, event in ipairs(F.EVENTS) do pcall(frame.RegisterEvent, frame, event) end
end

-- ── The click ───────────────────────────────────────────────────────────────

-- Everything is read again inside the click, since it may have changed after the last paint.
function F.choose(place, now)
    if place.name == nil or now == nil or F.inFight() or place.secure:held() ~= nil then
        return nil
    end
    F.settle(now)
    if F.wait ~= nil then return nil end
    local slot, spell = F.target(place.name, place.line)
    if slot == nil then return nil end
    pcall(place.face.Sound, place.face)
    return "cast", { spellId = spell, line = slot.line, name = slot.name }
end

function F.cast(armed)
    S.disarm(armed.token)
    local wait = { line = armed.target.line, name = armed.target.name, at = armed.at }
    F.wait = wait
    F.settle(armed.at)
    F.paintAll()
    -- Looks at the window again; it never casts.
    BBB.ClientAfter(F.WAIT, function()
        if F.wait ~= wait then return end
        F.settle(nil, true)
        F.paintAll()
        F.tell()
    end)
end

-- The game reports a refusal a frame after its click. One that names another call of this addon is
-- not this press's.
function F.refused(word, call)
    if F.wait == nil then return end
    local named = type(call) == "string" and call:match("([%w_]+)[%s%(%)]*$") or nil
    if named ~= nil and named ~= "UNKNOWN" and not named:find("^CastSpell") then return end
    F.wait, F.latch.word = nil, word
    F.tell()
end

-- ── A place ─────────────────────────────────────────────────────────────────

function F.words(name)
    return BBB.FormatLabel("CRAFT_OPEN_PROFESSION", "Open %s", name or "")
end

function F.withdraw(place)
    local stood = place.name ~= nil
    place.name, place.line = nil, nil
    place.secure:stand(false)
    -- A button drawn by its owner goes back to it as it was.
    if place.lent and stood then
        pcall(place.face.EnableMouse, place.face, true)
        place.face:SetReason(nil)
    end
end

function F.offer(place, name, line)
    F.settle(S.frameNow())
    local slot = F.opens(name, line)
    if slot == nil then
        F.withdraw(place)
        return false, false
    end
    if not place.secure:stand(true) then
        F.absent = true
        F.withdraw(place)
        return false, false
    end
    place.line = line
    if place.name ~= name then
        place.name = name
        if not place.lent then place.face:SetUntrusted(F.words(name)) end
    end
    F.paint(place)
    return true, F.missed[slot.line] == true
end

-- ── The public half ─────────────────────────────────────────────────────────

--- Returns a hidden button, or nil. Show it and call `press:Offer(name, line)` at each paint: it
--- returns whether the press stands and whether its last click opened nothing. Never put a ready
--- Craft press in its place: the second click of a double click would craft. `BBB:CraftOfferOpen`
--- holds Craft by itself; any other surface arms Craft first and then calls
--- `BBB:CraftLocalPressMoved(lane)`, which holds nothing while Craft is not armed. `options.face`
--- is a kit button already drawn, which the press is laid over; `options.pressed` runs inside the
--- click, for what that button does besides.
function BBB:ProfessionOpenPress(parent, options)
    options = type(options) == "table" and options or {}
    local face, UI = options.face, BBB.UI
    local lent = type(face) == "table"
    if not lent then
        if type(UI) ~= "table" or not S.callable(UI.Button) then return nil end
        local ok, made = pcall(UI.Button, parent, { kind = options.kind or "primary",
            width = options.width or 120, height = options.height, size = options.size,
            point = options.point, onClick = function() end })
        if not ok or type(made) ~= "table" then return nil end
        face = made
        pcall(face.Hide, face)
    end
    local place = { face = face, lent = lent, changed = options.changed }
    local function answer()
        if S.callable(options.pressed) then pcall(options.pressed) end
        F.tell()
    end
    place.secure = S.new({
        latch = F.latch,
        choose = function(now) return F.choose(place, now) end,
        -- A click the clock could not date still cast, so it waits like any other.
        cast = F.cast, unproved = F.cast, refused = F.refused, answer = answer,
    })
    place.secure.face = face
    F.places[#F.places + 1] = place
    if not lent then
        face._hintFn = function()
            return BBB.FormatLabel("CRAFT_OPEN_PROFESSION_HINT", "Opens your %s window.",
                place.name or "")
        end
    end
    function face.Offer(_, name, line) return F.offer(place, name, F.whole(line)) end
    function face.Withdraw() return F.withdraw(place) end
    F.listen()
    return face
end

--- The same press as `UI.StateView`'s `action`. Call `action:Aim(name, line)` at each paint; it
--- returns whether the press can open that window and whether its last click opened nothing.
function BBB:ProfessionOpenAction(changed)
    local action, press = {}, nil
    function action.captionResolver() return F.words(action.name) end
    -- The kit draws no button without a handler; the press laid over it takes every click.
    function action.onClick() end
    function action.over(button)
        if button == nil then
            if press ~= nil then press:Withdraw() end
            return
        end
        if press ~= button then
            if press ~= nil then press:Withdraw() end
            press = BBB:ProfessionOpenPress(nil, { face = button, changed = changed })
        end
        if not press:Offer(action.name, action.line) then pcall(button.Hide, button) end
    end
    function action.Aim(_, name, line)
        action.name, action.line = name, line
        F.settle(S.frameNow())
        local slot = F.opens(name, line)
        return slot ~= nil, slot ~= nil and F.missed[slot.line] == true
    end
    return action
end

--- Whether the press can open that window now; true in a fight, which only greys it.
function BBB:ProfessionCanOpen(name, line)
    return F.opens(name, F.whole(line)) ~= nil
end

--- Seconds left of the recipe's cooldown, or nil where none is known. Works with the window shut,
--- when the game's own read may answer nothing.
function BBB:ProfessionOpenCooldown(spellId)
    local id, now = F.whole(spellId), ActionKit.serverNow(BBB)
    if id == nil or now == nil or not S.callable(BBB.CooldownEnd) then return nil end
    local ok, at = pcall(BBB.CooldownEnd, BBB, "s:" .. id)
    if not ok or type(at) ~= "number" or at <= now then return nil end
    return at - now
end

--- Whether this character has no profession whose window would list a recipe, and so none to open for one:
--- none at all, or gathering ones alone. nil while the client does not name every one it has.
function BBB:ProfessionNoneToOpen()
    local list, all = F.professions()
    local ok, booked = pcall(BBB.LevelingProfessions, BBB)
    for _, slot in ipairs(ok and type(booked) == "table" and booked or {}) do list[#list + 1] = slot end
    F.none = all or nil
    for _, slot in ipairs(list) do
        if F.listsRecipes(slot.line) then F.none = false end
    end
    return F.none
end

--- The first of this character's professions that opens a crafting window and has never been read
--- here, or that of the skill line `line` alone: its name and skill line, or nil. Never a gathering one,
--- whose window may show no recipe the character knows and is then not read for being opened.
function BBB:ProfessionNeverRead(line)
    local read = {}
    local ok, lines = pcall(BBB.CraftKnownLines, BBB)
    for _, name in ipairs(ok and type(lines) == "table" and lines or {}) do read[name] = true end
    for _, slot in ipairs(F.professions()) do
        if not read[slot.name] and (line == nil or slot.line == line) and F.spell(slot) ~= nil
            and F.listsRecipes(slot.line) then
            return slot.name, slot.line
        end
    end
    return nil
end
