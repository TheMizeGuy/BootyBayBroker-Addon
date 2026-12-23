-- ProfessionOpen.lua — the press that opens a profession's window by casting that profession's own
-- spell through the game's own button (SecurePress.lua). Retail and WoW Forever only:
-- `_Mainline.toc` alone lists it. A surface offers it where a craft waits on nothing but that
-- window, and says its own sentence where the press cannot stand or opened nothing. It opens a
-- window and never crafts, and nothing it meets reaches the craft family's own latch.

local _, BBB = ...

local ActionKit = BBB.ActionKit
local S = BBB.SecurePress

-- The file's private functions and its session state, never saved.
local F = {}

-- With crafting switched off there is nothing to open a window for.
F.FAMILY = "craft"
-- How long a click waits for its window, in seconds. The spell of a profession whose window is
-- open shuts it, so no second cast is made while one may be about to open.
F.WAIT = 1
-- How many slots GetProfessions may answer, and how many spells of one are read.
F.SLOTS, F.SPELLS = 12, 8
-- Skill lines whose spell of the same name opens no crafting window: Fishing's casts a line,
-- Archaeology's opens a page of its own.
F.NO_CRAFTS = { [356] = true, [794] = true }

F.EVENTS = { "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE", "TRADE_SKILL_LIST_UPDATE",
    "TRADE_SKILL_DATA_SOURCE_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }
-- Fired at every craft and filter too, and heard because WoW Forever's open window takes another
-- profession with no TRADE_SKILL_SHOW: only the profession it stands on counts.
F.OFTEN = { TRADE_SKILL_LIST_UPDATE = true, TRADE_SKILL_DATA_SOURCE_CHANGED = true }

F.places = {}    -- every place the press stands in
F.latch = {}     -- the refusal they share: one holds them all for the session
F.missed = {}    -- the skill lines whose last click opened nothing
F.wait = nil     -- the click under way, `{ line, name, at }`
F.fight = nil    -- a fight announced and not over: the event leads the client's own answer
F.absent = nil   -- this client has no such button
F.stood = nil    -- the skill line the game's window stood on when the surfaces were last told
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

-- Crafting's switches, the website's own among them.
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
-- name whole is left out.
function F.professions()
    local out = {}
    local list, info = rawget(_G, "GetProfessions"), rawget(_G, "GetProfessionInfo")
    if not (S.callable(list) and S.callable(info)) then return out end
    local slots = { pcall(list) }
    -- An empty slot is a hole, so the walk is bounded.
    for i = 2, F.SLOTS + 1 do
        local index = F.whole(slots[i])
        if index ~= nil then
            local ok, name, _, _, _, count, offset, line = pcall(info, index)
            name = BBB.PlainValue(name)
            count, offset, line = F.whole(count), F.whole(offset), F.whole(line)
            if ok and type(name) == "string" and name ~= "" and count and offset and line then
                out[#out + 1] = { name = name, line = line, count = count, offset = offset }
            end
        end
    end
    return out
end

-- The spell that opens a profession's window: the first of its own the game says can show a
-- crafting window, or, on a client without that call (Retail), the one that bears its name.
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

-- The skill line the game's window stands open on, read as Blizzard's own tabs read it: 0 for
-- none, nil where the client does not say.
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

-- Whether that window stands open on profession `slot` (`{ name, line }`): true, false, or nil
-- where the client does not say.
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

-- What a press over profession `name` (skill line `line`, where known) casts: its slot and the
-- spell. nil where crafting is off, this character has no such profession, its window is open or
-- the client does not say, or it has no spell that opens one.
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

-- Whether this press can open that window now, as the same two answers: nil too once the game refused
-- the press and on a client without its button. A fight greys the press and is no part of it.
function F.opens(name, line)
    if F.latch.word ~= nil or F.absent then return nil end
    return F.target(name, line)
end

-- ── A click under way ───────────────────────────────────────────────────────

-- What became of it: its window opened, or its second passed without one.
function F.settle(now, passed)
    local wait = F.wait
    if wait == nil then return end
    if F.openOn(wait) == true then
        F.wait, F.missed[wait.line] = nil, nil
    elseif passed or (now ~= nil and now - wait.at >= F.WAIT) then
        F.wait, F.missed[wait.line] = nil, true
    end
end

-- One repaint for every surface that holds the press, a frame after what moved it: the game puts
-- its window up and away inside its own event.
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

-- The face as it can be pressed now: greyed in a fight and while a click waits for its window, and
-- once the game refused the press, in the words that then stand, until its surface takes it away.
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

-- Everything read again inside the click: the switches, the fight, the refusal, the click before
-- this one, the window and the spell. A click that may do nothing says nothing; the surface paints
-- again after each.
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
    -- A look at the window, not another cast.
    BBB.ClientAfter(F.WAIT, function()
        if F.wait ~= wait then return end
        F.settle(nil, true)
        F.paintAll()
        F.tell()
    end)
end

-- A refusal the game reports a frame after the click it belongs to. One that names another call of
-- this addon's is not this press's.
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
    -- A button the kit drew for its owner goes back to it as it was.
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

--- A press that opens the window of one of this character's professions with that profession's
--- own spell. `parent` is the frame it stands in; `options`:
---   width, height, size, point, kind   the kit button's own ("primary" where no kind is named)
---   face      a kit button already drawn, which the press is laid over instead of building one
---   changed   called when what the press may say has moved by itself: a profession's window opened
---             or shut, a click opened none within a second, the game refused it. The surface
---             paints again.
--- Answers the button, hidden, or nil. The surface shows it and asks it at each paint:
---   press:Offer(name, line)   stand over profession `name` (skill line `line`, where known), only
---                             where the bags cover a craft that is not cooling. Answers whether it
---                             stands, and whether its last click opened nothing, which the surface
---                             then says in its own words. False where its window is open, this
---                             character has no such profession, crafting is switched off or the
---                             game refused the press this session.
---   press:Withdraw()          it stands no more
--- It is greyed in a fight and for the second a click waits for its window. It holds nothing that
--- takes its place: a Craft press ready there at once would craft on the second click of a double
--- click. A lane of the craft adapter's offers it through `BBB:CraftOfferOpen`, which holds and greys
--- Craft for the settle time. A surface that offers it by itself calls
--- `BBB:CraftLocalPressMoved(lane)` whenever Craft takes the place, after arming it: an idle press is
--- not held, and only a lane with hooks is drawn not ready meanwhile.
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
    place.secure = S.new({
        latch = F.latch,
        choose = function(now) return F.choose(place, now) end,
        -- A click the clock could not date cast all the same, so it waits as any other.
        cast = F.cast, unproved = F.cast, refused = F.refused, answer = F.tell,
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

--- The same press as an empty page's next step (UI.StateView's `action`): the kit draws the
--- button and the press is laid over it. `changed` as above. `action:Aim(name, line)` says at each
--- paint which profession it opens, and answers whether it can and whether its last click opened
--- nothing.
function BBB:ProfessionOpenAction(changed)
    local action, press = {}, nil
    function action.captionResolver() return F.words(action.name) end
    -- The kit offers no button without one; the press over it takes every click.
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

--- Whether the press can open the window of profession `name` (skill line `line`, where known) now,
--- as an offer, an empty page's next step and the queue's choice of a row ask it: false where
--- `press:Offer` would answer so, true in a fight, which only greys the press.
function BBB:ProfessionCanOpen(name, line)
    return F.opens(name, F.whole(line)) ~= nil
end

--- Seconds left of recipe `spellId`'s cooldown by the one answer every surface goes by
--- (BBB:CooldownEnd), for a shut window, where the game's own read may answer nothing: nil where none
--- is known to run. The press is not worth its place over a recipe that is cooling.
function BBB:ProfessionOpenCooldown(spellId)
    local id, now = F.whole(spellId), ActionKit.serverNow(BBB)
    if id == nil or now == nil or not S.callable(BBB.CooldownEnd) then return nil end
    local ok, at = pcall(BBB.CooldownEnd, BBB, "s:" .. id)
    if not ok or type(at) ~= "number" or at <= now then return nil end
    return at - now
end

--- The first of this character's professions that opens a crafting window and has never been read
--- here: its name and skill line, or nil.
function BBB:ProfessionNeverRead()
    local read = {}
    local ok, lines = pcall(BBB.CraftKnownLines, BBB)
    for _, name in ipairs(ok and type(lines) == "table" and lines or {}) do read[name] = true end
    for _, slot in ipairs(F.professions()) do
        if not read[slot.name] and F.spell(slot) ~= nil then return slot.name, slot.line end
    end
    return nil
end
