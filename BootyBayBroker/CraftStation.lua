-- CraftStation.lua — Retail and WoW Forever: what a recipe takes beside its materials: the camp
-- station it is made at, its tools, its time and its cooldown. WoW Forever's shipped book
-- (LevelingBook.lua) names them; the bags and what the character wears say which are held; and while
-- a profession is open the game's own answer, the one its Create button is greyed by, overrules
-- both, so a station standing beside the character is nothing to buy. Retail ships no book: only the
-- game's answer is read there. It crafts nothing, buys nothing and reads no price but a lacking
-- item's.
-- `_Mainline.toc` alone lists it.

local _, BBB = ...

-- `WORN_SLOTS`: the character's equipment slots. `book`: what the book says a recipe needs, kept,
-- since the book never changes. `NONE`: nothing lacking, never written to. `looks`: what each place on
-- screen waits for (BBB:CraftLook).
local N = { WORN_SLOTS = 19, book = {}, NONE = {}, looks = {} }

local function callable(value) return type(value) == "function" end

-- The game's requirement kinds: a station or anvil to stand by, a tool to hold, a place to be in; nil
-- where it does not say which.
function N.kindOf(code)
    local kinds = rawget(_G, "Enum")
    kinds = type(kinds) == "table" and kinds.RecipeRequirementType or nil
    kinds = type(kinds) == "table" and kinds or { SpellFocus = 0, Totem = 1, Area = 2 }
    if code == kinds.SpellFocus then return "station" end
    if code == kinds.Totem then return "tool" end
    return code == kinds.Area and "place" or nil
end

--- What the game says the recipe `key` ("s:<spell>") needs on this character or near it,
--- `{ { name, met, kind } }` with `kind` "station", "tool", "place" or nil for one it does not say; nil
--- where no profession is open, the client has no such call, or any of the answer is missing or cannot
--- be read.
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

--- The game's own line for what the recipe `key` needs and this character lacks here and now
--- ("Requires: Anvil"), or nil where every need is met or the game gives no answer.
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

-- What the book says the recipe `key` needs, the station first: each entry the item bought for it,
-- every item that serves (a better rod for a plain one), whether it is the station and whether the
-- item binds when picked up. A station the book names no item for is left out.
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

-- The items this character wears, by id, read once for a bag reading.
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

-- Whether the game's answer `said` leaves no need of `kind` unmet, one it names of no kind counted: true
-- too where it names none, since its own Create then asks for none. nil for no answer or an empty one,
-- which says nothing.
function N.met(said, kind)
    if said == nil or #said == 0 then return nil end
    for _, need in ipairs(said) do
        if not need.met and (need.kind == kind or need.kind == nil) then return false end
    end
    return true
end

-- The open window's profession in the shipped book, by the client's own ids for it, or false; read once
-- a reading of the bags.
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

-- What the game says of `need`, one of the recipe `key`'s `needs`: true where it is here or not asked
-- for, false where it is missing, nil where it gives no answer or the recipe is not the open
-- profession's. A need alone of its kind gets one answer in every recipe that names it, so it is asked
-- once a bag reading (hundreds of recipes name one hammer).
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

--- The station and the tools the recipe `key` needs that this character neither carries nor wears
--- and the game does not say are there: `{ { itemId, items, station, bop } }`, the station first
--- (read them only). Empty where nothing is lacking or the book names nothing. `carried` is a
--- BBB:CraftCarried reading. The second answer is whether the game answered for each of them: one it
--- did not may stand near all the same.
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
--- carries and wears: in its banks or mail or on another character. Read once a reading of the bags.
function BBB:CraftNeedStored(need, carried)
    carried.stored = carried.stored or {}
    local held = carried.stored[need.itemId]
    if held == nil then
        local wanted, units = {}, 0
        for _, item in ipairs(need.items) do wanted[item] = true end
        for _, place in pairs(callable(self.CraftStoredCounts) and self:CraftStoredCounts(wanted) or {}) do
            units = units + place.bank + place.alts
        end
        held = units > 0
        carried.stored[need.itemId] = held
    end
    return held
end

--- What the recipe `key` still takes once, however often it is made: the price by `memo` of the station
--- and the tools it lacks and nobody of the account holds, but for those in `got` ({ [itemId] = true },
--- bought already for another craft). nil where one of them cannot be bought or has no price.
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

--- The camp station among `lacks` (CraftLacks' answer) and its figure by `memo`, nil for one with no
--- price; nothing where no station is lacking.
function BBB:CraftStationLacked(lacks, memo)
    local need = type(lacks) == "table" and lacks[1] or nil
    if need == nil or not need.station then return nil end
    return need.itemId, callable(self.CraftQuote) and self:CraftQuote(need.itemId, memo, true) or nil
end

-- ── Looking again ───────────────────────────────────────────────────────────
-- No event says that the character walked up to an anvil or a station, or away from one. While a press
-- or a row on screen waits for one alone, the game is asked again each second, and the place painted
-- once its answer has changed. One timer for every place, and none while nothing on screen waits.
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

--- What `place`, a table of the caller's own with `visible()` and `repaint()`, waits for by its last
--- paint: `wants`, `{ { key, said } }`, each a recipe and what BBB:CraftNeedText said of it. It is painted
--- again within a second of any of those answers changing; nil or an empty list waits for nothing.
function BBB:CraftLook(place, wants)
    N.looks[place] = type(wants) == "table" and #wants > 0 and wants or nil
    if N.looks[place] ~= nil then N.lookSoon() end
end

--- How long one craft of the recipe `key` casts, in seconds, by the shipped book, with `sums`
--- (CraftRowMath's) the making of the parts its cost counts as made included; nil where the book does
--- not time it.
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

--- The seconds the cooldown of the recipe `key` still runs for this character, or nil: none runs, or
--- none is known. Not asked for a recipe the shipped book gives none.
function BBB:CraftCooling(key)
    if not callable(self.CooldownEnd) or not callable(self.ServerNow) then return nil end
    local recipe = callable(self.CraftBookRecipe) and self:CraftBookRecipe(key) or nil
    if recipe ~= nil and recipe.cooldown == nil then return nil end
    local readyAt, now = tonumber((self:CooldownEnd(key))), tonumber((self:ServerNow()))
    if readyAt == nil or now == nil or readyAt <= now then return nil end
    return readyAt - now
end

--- A batch one of our craft presses started has ended, `seconds` after the click: past a minute the
--- game's taskbar icon flashes, on WoW Forever, since the player may be looking elsewhere.
function BBB:CraftBatchEnded(seconds)
    if (tonumber(seconds) or 0) <= 60 or not callable(self.GetGameVersion)
        or self:GetGameVersion() ~= "forever" then
        return false
    end
    BBB.ClientCall(rawget(_G, "FlashClientIcon"))
    return true
end
