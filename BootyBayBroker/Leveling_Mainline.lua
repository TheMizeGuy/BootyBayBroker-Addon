-- Retail's Leveling tab. The profession window decides what is learned and what still gives points.
-- The matching ability in the selected expansion supplies the future skill bands.
local _, BBB = ...
local book = BBB._retailBands
BBB._retailBands = nil
local tab = BBB._retailLevelingTab
BBB._retailLevelingTab = nil
if BBB:GetGameVersion() ~= "retail" or not book then return end

local M = {}

local plain = BBB.PlainValue
local function read(fn, ...)
    return plain(BBB.ClientCall(fn, ...))
end

local function whole(value, low, high)
    local n = plain(value)
    if type(n) == "number" and n >= low and n <= high and n % 1 == 0 then return n end
end

local function words(value)
    local text = plain(value)
    if type(text) == "string" and text ~= "" then return text end
end

-- Decode just one of the strings, indexed by the ability, since one spell can name two recipes.
local decoded, held
local function bands(id)
    if held ~= id then
        held, decoded = id, { spells = {} }
        for ability, spell, min, yellow, grey, points in book[id].bands:gmatch(
                "(%d+),(%d+),(%d+),(%d+),(%d+),(%d+)") do
            decoded.spells[tonumber(spell)] = true
            decoded[tonumber(ability)] = { spell = tonumber(spell), min = tonumber(min),
                yellow = tonumber(yellow), grey = tonumber(grey), points = tonumber(points) }
        end
    end
    return decoded
end

local OTHER = { "IsTradeSkillLinked", "IsTradeSkillGuild", "IsTradeSkillGuildMember",
    "IsNPCCrafting", "IsDataSourceChanging" }

local function window()
    local api = plain(rawget(_G, "C_TradeSkillUI"))
    if type(api) ~= "table" or BBB.ClientInCombat() then return end
    if api.IsTradeSkillReady ~= nil and read(api.IsTradeSkillReady) ~= true then return end
    for _, method in ipairs(OTHER) do
        local fn = api[method]
        if fn ~= nil and read(fn) ~= false then return end
    end
    if BBB:CraftForeignWindow() then return end
    local info = read(api.GetChildProfessionInfo)
    if type(info) ~= "table" then return end
    local active = whole(info.professionID, 1, 100000)
    if not active then return end
    local parent = whole(info.parentProfessionID, 1, 100000)
    if not parent then parent = book[active] and book[active].parent or active end
    return api, info, parent
end

-- The game's own names include the expansion. Never combine ranks from two skill lines.
local function lines(api, active, parent, wanted)
    local list, found = {}, {}
    local function add(info)
        if type(info) ~= "table" then return end
        local id, name = whole(info.professionID, 1, 100000), words(info.professionName)
        if not name or not book[id] or book[id].parent ~= parent or found[id] then return end
        local cap = whole(info.maxSkillLevel, 1, 300)
        local skill = cap and whole(info.skillLevel, 1, cap)
        if not skill then return end
        local line = { id = id, name = name, skill = skill, cap = cap }
        list[#list + 1], found[id] = line, line
    end
    add(active)
    local other = read(api.GetChildProfessionInfos)
    if type(other) == "table" then
        for i = 1, math.min(#other, BBB.PROFESSIONS_MAX_SKILL_LINES) do add(plain(other[i])) end
    end
    return list, found[wanted] or list[1]
end

local function recipe(api, tier, index, entry)
    local spell = whole(entry.recipeID, 1, 2147483647)
    if not index.spells[spell] or entry.family ~= "modern" or entry.learned ~= true
        or entry.key ~= "s:" .. spell or read(api.IsRecipeInSkillLine, spell, tier.id) ~= true then return end
    local info = read(api.GetRecipeInfo, spell)
    if type(info) ~= "table" or plain(info.recipeID) ~= spell or plain(info.learned) ~= true
        or plain(info.disabled) ~= false or plain(info.canSkillUp) ~= true
        or plain(info.isRecraft) ~= false or plain(info.isDummyRecipe) ~= false
        or plain(info.isGatheringRecipe) ~= false or plain(info.isSalvageRecipe) ~= false then return end
    local ability = whole(info.skillLineAbilityID, 1, 2147483647)
    local band, name = index[ability], words(info.name)
    if not band or band.spell ~= spell or not name or tier.skill < band.min or tier.skill >= band.grey then return end
    local difficulty, points = whole(info.relativeDifficulty, 0, 2), whole(info.numSkillUps, 1, 10)
    -- A hotfix, or a different rank of the recipe: never extend an old orange band past the game's.
    if not difficulty or not points or plain(info.maxTrivialLevel) ~= band.grey
        or (difficulty == 0) ~= (tier.skill < band.yellow)
        or (difficulty == 0 and points ~= band.points) then return end
    local ends = BBB:CraftRecipeCooldown(spell, true)
    if type(ends) == "number" and ends > (BBB:ServerNow() or 0) then return end
    return { ability = ability, key = entry.key, item = whole(entry.resultItemId, 1, 2147483647),
        name = name, points = points, first = plain(info.firstCraft) == true,
        yellow = band.yellow, grey = band.grey, orange = difficulty == 0 }
end

local function byCost(a, b)
    if (a.cost == nil) ~= (b.cost == nil) then return b.cost == nil end
    if a.cost ~= b.cost then return a.cost < b.cost end
    return a.ability < b.ability
end

local function choices(api, tier)
    local rows, seen, index = {}, {}, bands(tier.id)
    local memo = BBB:CraftQuoteMemo(BBB:CraftOverlayBasis(), nil, true)
    memo.make = false
    -- Crafting's own incremental reader already fetched the schematics, including quality alternatives.
    local live = BBB:CraftLiveRows()
    if type(live) ~= "table" or BBB:CraftLiveLine() ~= BBB:CraftOpenLine() then return rows, false end
    for i = 1, math.min(#live, BBB.PROFESSIONS_MAX_RECIPES_PER_CHARACTER) do
        local entry = live[i]
        local row = recipe(api, tier, index, entry)
        if row and not seen[row.key] then
            seen[row.key], rows[#rows + 1] = true, row
            if not entry.tooManyReagents and not entry.reagentsUnreadable then
                local sums = BBB:CraftRowMath({ key = row.key, reagents = entry.reagents }, memo)
                row.cost = whole(sums.cost, 1, BBB.LOCAL_MAX_MONEY_COPPER)
                if row.cost then row.sums = sums end
            end
        end
    end
    local priced = BBB:CraftQuotesUsable(memo)
    if not priced then
        for _, row in ipairs(rows) do row.cost, row.sums = nil, nil end
    end
    table.sort(rows, byCost)
    return rows, priced
end

-- Reach furthest on orange crafts, then spend least. One craft can jump over several skill levels.
local function paths(rows, skill, goal)
    local best = {}
    for at = goal - 1, skill, -1 do
        local furthest, least, fewest, choice, after = at
        for _, row in ipairs(rows) do
            if row.cost and at < row.yellow then
                local nextSkill = math.min(at + row.points, goal)
                local tail = best[nextSkill]
                local reach = tail and tail.reach or nextSkill
                local cost = row.cost + (tail and tail.cost or 0)
                local count = 1 + (tail and tail.count or 0)
                if reach > furthest or (reach == furthest and (cost < least
                    or (cost == least and (count < fewest
                        or (count == fewest and row.ability < choice.ability))))) then
                    furthest, least, fewest, choice, after = reach, cost, count, row, nextSkill
                end
            end
        end
        if choice then
            best[at] = { reach = furthest, cost = least, count = fewest, row = choice, after = after }
        end
    end
    return best
end

-- Yellow and green cost one attempt at a time. Neither a craft count nor a total is known then.
function M.plan(rows, skill, goal)
    local steps, at = {}, skill
    local best = paths(rows, skill, goal)
    while at < goal do
        local path, row, after = best[at]
        if path then
            row, after = path.row, path.after
        else
            for _, candidate in ipairs(rows) do
                if candidate.cost and at < candidate.grey and (not row or byCost(candidate, row)) then
                    row = candidate
                end
            end
            if not row then break end
            after = math.min(row.grey, goal)
        end
        local step = steps[#steps]
        if not step or step.row ~= row or not path then
            step = { row = row, from = at, crafts = path and 0 or nil }
            steps[#steps + 1] = step
        end
        step.to = after
        if path then
            step.crafts = step.crafts + 1
            step.cost = step.crafts * row.cost
        end
        at = after
    end
    local full = best[skill] and best[skill].reach == goal
    return steps, full and best[skill].cost or nil, at
end

function M.guide(wanted, target)
    local guide = { tiers = {}, rows = {}, steps = {} }
    local api, active, parent = window()
    if not api then return guide end
    guide.tiers, guide.tier = lines(api, active, parent, wanted)
    local tier = guide.tier
    if not tier or tier.skill == tier.cap then return guide end
    local goal = tier.id == wanted and whole(target, 1, tier.cap) or tier.cap
    guide.goal, guide.complete = math.max(goal, tier.skill), goal <= tier.skill
    guide.rows, guide.priced = choices(api, tier)
    if not guide.complete then
        guide.steps, guide.total, guide.reached = M.plan(guide.rows, tier.skill, guide.goal)
    end
    return guide
end

-- Recheck the player's book on the click. Opening our Recipes view performs no game action.
function M.open(tier, row)
    local api, active, parent = window()
    if not api then return false end
    local _, current = lines(api, active, parent, tier.id)
    if not current or current.id ~= tier.id or current.skill ~= tier.skill then return false end
    local entry = BBB:CraftLiveRow(row.key)
    local now = entry and recipe(api, current, bands(current.id), entry)
    return now ~= nil and now.ability == row.ability and BBB:ShowCraftRecipe(row.key)
end

if tab and type(BBB.RegisterCraftingPane) == "function" then
    tab.model = M
    BBB:RegisterCraftingPane(tab)
end
