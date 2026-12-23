-- What a recipe takes beside its materials: a station, tools, casting time, a cooldown. Retail and
-- WoW Forever only. WoW Forever's shipped book names them. The game's own answer, which greys its
-- Create button, overrules the book and the bags, so a station standing nearby is nothing to buy.
-- Retail has only the game's answer.

local _, BBB = ...

-- `book` caches what the book says a recipe needs. `NONE` is shared and never written to. `looks`:
-- what each place on screen waits for (`BBB:CraftLook`).
local N = { WORN_SLOTS = 19, book = {}, NONE = {}, looks = {} }

local function callable(value) return type(value) == "function" end

function N.kindOf(code)
    local kinds = rawget(_G, "Enum")
    kinds = type(kinds) == "table" and kinds.RecipeRequirementType or nil
    kinds = type(kinds) == "table" and kinds or { SpellFocus = 0, Totem = 1, Area = 2 }
    if code == kinds.SpellFocus then return "station" end
    if code == kinds.Totem then return "tool" end
    return code == kinds.Area and "place" or nil
end

--- What the game says the recipe needs here and now, or nil where no profession is open or any part
--- of the answer cannot be read.
function BBB:CraftRequirements(key)
    local spell = type(key) == "string" and tonumber(key:match("^s:(%d+)$")) or nil
    local api = rawget(_G, "C_TradeSkillUI")
    local read = type(api) == "table" and api.GetRecipeRequirements or nil
    if spell == nil or not callable(read) or not callable(self.CraftOpenLine)
        or self:CraftOpenLine() == nil then
        return nil
    end
    local ok, answer = pcall(read, spell)
    answer = ok and BBB.PlainValue(answer) or nil
    if type(answer) ~= "table" then return nil end
    local out = {}
    for index = 1, #answer do
        local entry = BBB.PlainValue(answer[index])
        if type(entry) ~= "table" then return nil end
        local met, name = BBB.PlainValue(entry.met), BBB.PlainValue(entry.name)
        if type(met) ~= "boolean" then return nil end
        out[index] = { met = met, kind = N.kindOf(BBB.PlainValue(entry.type)),
            name = type(name) == "string" and name ~= "" and name or nil }
    end
    return out
end

--- The game's own words for what is lacking ("Requires: Anvil"), or nil.
function BBB:CraftNeedText(key)
    local names, unmet = {}, false
    for _, need in ipairs(self:CraftRequirements(key) or N.NONE) do
        if not need.met then
            unmet = true
            names[#names + 1] = need.name
        end
    end
    if not unmet then return nil end
    if #names == 0 then
        return BBB.LocaleLabel("CRAFT_BLOCKED_GENERIC", "this craft cannot start yet.")
    end
    local joined = table.concat(names, ", ")
    local form = BBB.PlainValue(rawget(_G, "PROFESSIONS_REQUIRED_TOOLS"))
    if type(form) == "string" then
        local ok, text = pcall(string.format, form, joined)
        if ok then return (text:gsub("|cn[^:|]*:", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
    end
    return BBB.FormatLabel("CRAFT_LEVEL_NEEDS_TOOL", "Needs: %s", joined)
end

-- The station first. `itemId` is the item to buy, `items` all that serve (a better rod for a plain
-- one), `bop` that it binds when picked up. A station with no item in the book is left out.
function N.needsOf(self, key)
    local held = N.book[key]
    if held ~= nil then return held end
    local recipe = callable(self.CraftBookRecipe) and self:CraftBookRecipe(key) or nil
    local out = {}
    if recipe ~= nil and recipe.station ~= nil then
        local station = self:LevelingBookStation(recipe.station)
        if type(station) == "table" and station.item ~= nil then
            out[1] = { itemId = station.item, items = { station.item }, station = true }
        end
    end
    for _, category in ipairs(recipe ~= nil and recipe.tools or N.NONE) do
        local tool = self:LevelingBookTool(category)
        if type(tool) == "table" then
            out[#out + 1] = { itemId = tool.item, items = tool.items, bop = tool.bop == true }
        end
    end
    N.book[key] = #out > 0 and out or N.NONE
    return N.book[key]
end

function N.wornOf(carried)
    if carried.worn ~= nil then return carried.worn end
    local worn = {}
    local read = rawget(_G, "GetInventoryItemLink")
    local parse = type(BBB.Containers) == "table" and BBB.Containers.ParseItemLink or nil
    if callable(read) and callable(parse) then
        for slot = 1, N.WORN_SLOTS do
            local ok, link = pcall(read, "player", slot)
            link = ok and BBB.PlainValue(link) or nil
            local id = type(link) == "string" and parse(link) or nil
            if id ~= nil then worn[id] = true end
        end
    end
    carried.worn = worn
    return worn
end

function N.holds(carried, items)
    for _, item in ipairs(items) do
        if (tonumber(carried.byId[item]) or 0) > 0 then return true end
    end
    for _, item in ipairs(items) do
        if N.wornOf(carried)[item] then return true end
    end
    return false
end

-- Whether nothing of `kind` is missing. An unmet need of unknown kind counts as missing. Nil for an
-- empty answer, which says nothing.
function N.met(said, kind)
    if said == nil or #said == 0 then return nil end
    for _, need in ipairs(said) do
        if not need.met and (need.kind == kind or need.kind == nil) then return false end
    end
    return true
end

-- The open window's profession as the shipped book numbers it, or false.
function N.openBook(self, carried)
    if carried.openBook ~= nil then return carried.openBook end
    carried.openBook = false
    local api = rawget(_G, "C_TradeSkillUI")
    for _, read in ipairs(type(api) == "table" and { "GetChildProfessionInfo", "GetBaseProfessionInfo" } or {}) do
        local info = BBB.ClientCall(api[read])
        for _, field in ipairs(type(info) == "table" and { "parentProfessionID", "professionID" } or {}) do
            local id = tonumber(BBB.PlainValue(info[field]))
            if not carried.openBook and id ~= nil and id > 0 and callable(self.LevelingBookLine)
                and self:LevelingBookLine(id) ~= nil then
                carried.openBook = id
            end
        end
    end
    return carried.openBook
end

-- Whether the game says `need` is here; nil where it does not say. When a recipe has only one need
-- of the kind, the answer holds for every recipe that names it, so it is asked once per bag
-- reading: hundreds of recipes name one hammer.
function N.here(self, key, needs, need, carried)
    local kind, alone = need.station and "station" or "tool", true
    for _, other in ipairs(needs) do
        if other ~= need and (other.station == true) == (need.station == true) then alone = false end
    end
    carried.needs = carried.needs or {}
    local here = nil
    if alone then here = carried.needs[need.itemId] end
    if here ~= nil then return here end
    local open = N.openBook(self, carried)
    if open and self:LevelingBookLineOfSpell(tonumber(key:match("%d+"))) ~= open then return nil end
    here = N.met(self:CraftRequirements(key), kind)
    if alone then carried.needs[need.itemId] = here end
    return here
end

--- The station and tools the recipe needs that are not carried, worn or nearby, station first. Read
--- only. The second answer is false where the game did not say for one of them, so it may be nearby
--- after all.
function BBB:CraftLacks(key, carried)
    local out, answered = N.NONE, true
    if type(key) ~= "string" or type(carried) ~= "table" or type(carried.byId) ~= "table" then
        return out, false
    end
    local needs = N.needsOf(self, key)
    for _, need in ipairs(needs) do
        local here = N.holds(carried, need.items) or N.here(self, key, needs, need, carried)
        if not here then
            if out == N.NONE then out = {} end
            out[#out + 1] = need
            answered = answered and here ~= nil
        end
    end
    return out, answered
end

--- Whether the account holds what serves `need`, one of CraftLacks' answers, past what this character
--- carries and wears: in its banks or mail or on another character. The second answer is the item another
--- character has where this one has none that serves. Read once a reading of the bags.
function BBB:CraftNeedStored(need, carried)
    carried.stored = carried.stored or {}
    local held = carried.stored[need.itemId]
    if held == nil then
        local wanted = {}
        held = { near = false }
        for _, item in ipairs(need.items) do wanted[item] = true end
        for item, place in pairs(callable(self.CraftStoredCounts) and self:CraftStoredCounts(wanted) or {}) do
            held.near = held.near or place.bank > 0
            if place.alts > 0 and (held.other == nil or item < held.other) then held.other = item end
        end
        carried.stored[need.itemId] = held
    end
    return held.near or held.other ~= nil, not held.near and held.other or nil
end

--- What the recipe costs once, however often it is made: the station and tools nobody of the
--- account holds, less those in `got` (bought already). Nil where one cannot be bought or has no
--- price.
function BBB:CraftOwes(key, carried, memo, got)
    local owed = 0
    for _, need in ipairs((self:CraftLacks(key, carried))) do
        if not (got ~= nil and got[need.itemId]) and not self:CraftNeedStored(need, carried) then
            local figure = not need.bop and self:CraftQuote(need.itemId, memo, true) or nil
            if figure == nil then return nil end
            owed = owed + figure.copper
        end
    end
    return owed
end

--- The camp station among `lacks` and its price; the price is nil where nothing gives one.
function BBB:CraftStationLacked(lacks, memo)
    local need = type(lacks) == "table" and lacks[1] or nil
    if need == nil or not need.station then return nil end
    return need.itemId, callable(self.CraftQuote) and self:CraftQuote(need.itemId, memo, true) or nil
end

-- ── Looking again ───────────────────────────────────────────────────────────
--
-- No event says that the character walked up to an anvil or away from it. So while something on
-- screen waits for one, the game is asked once a second.
function N.look()
    N.due = nil
    local moved, waits = {}, false
    for place, wants in pairs(N.looks) do
        local same = place.visible()
        for _, want in ipairs(same and wants or N.NONE) do
            if BBB:CraftNeedText(want.key) ~= want.said then
                moved[#moved + 1], same = place, false
                break
            end
        end
        if same then waits = true else N.looks[place] = nil end
    end
    if waits then N.lookSoon() end
    for _, place in ipairs(moved) do place.repaint() end
end

function N.lookSoon()
    if N.due == nil then N.due = BBB.ClientAfter(1, N.look) and true or nil end
end

--- Repaints `place` within a second of any answer in `wants` ({ { key, said } }, `said` from
--- `BBB:CraftNeedText`) changing. `place` has `visible()` and `repaint()`. Nil or an empty list
--- stops it.
function BBB:CraftLook(place, wants)
    N.looks[place] = type(wants) == "table" and #wants > 0 and wants or nil
    if N.looks[place] ~= nil then N.lookSoon() end
end

--- One craft's casting in seconds, with that of the made parts in `sums`. Nil where the book gives
--- no time.
function BBB:CraftSeconds(key, sums)
    local recipe = callable(self.CraftBookRecipe) and self:CraftBookRecipe(key) or nil
    local cast = recipe ~= nil and tonumber(recipe.cast) or nil
    if cast == nil or cast <= 0 then return nil end
    for _, part in ipairs(type(sums) == "table" and sums.parts or N.NONE) do
        local figure = part.figure
        if type(figure) == "table" and figure.basis == "made" then
            cast = cast + (tonumber(figure.seconds) or 0) * (tonumber(part.qty) or 0)
        end
    end
    return cast
end

--- Seconds until the recipe's cooldown ends, or nil where none runs or none is known.
function BBB:CraftCooling(key)
    if not callable(self.CooldownEnd) or not callable(self.ServerNow) then return nil end
    local recipe = callable(self.CraftBookRecipe) and self:CraftBookRecipe(key) or nil
    if recipe ~= nil and recipe.cooldown == nil then return nil end
    local readyAt, now = tonumber((self:CooldownEnd(key))), tonumber((self:ServerNow()))
    if readyAt == nil or now == nil or readyAt <= now then return nil end
    return readyAt - now
end

--- After a batch longer than a minute WoW Forever's taskbar icon flashes, since the player may be
--- looking elsewhere.
function BBB:CraftBatchEnded(seconds)
    if (tonumber(seconds) or 0) <= 60 or not callable(self.GetGameVersion)
        or self:GetGameVersion() ~= "forever" then
        return false
    end
    BBB.ClientCall(rawget(_G, "FlashClientIcon"))
    return true
end
