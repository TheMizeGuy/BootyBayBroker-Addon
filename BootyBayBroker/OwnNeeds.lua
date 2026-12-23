-- OwnNeeds.lua — Retail and WoW Forever only (no other manifest lists this file): what each of the
-- player's characters is short of, for the others to send, what of its goods it needs itself, and whose
-- professions use a kind of material. MailLocal.lua lists from the first and the last, OwnCharacters.lua
-- and Crafting.lua count by the second.
--
-- As a character leaves the world it notes, in its own Dashboard snapshot, what its craft queue and held
-- leveling routes lack past all it has itself (the note "short"): its bags, its bank, its mailbox and
-- what it bought and has not collected (Needs.lua counts); and how many units of each good all that needs
-- it takes (the note "needs"). The others of its side read the first less what was mailed there since
-- (MailOnWay.lua). Both are as old as that character's last logout; nothing uploads or shares them.
local _, BBB = ...

local S = {
    NOTE = "short", NEEDS = "needs", VERSION = "1",
    -- A character unseen for longer is short of nothing here, and is no choice for a kind.
    UNSEEN = 30 * 86400,
    -- The most a note takes of its snapshot, and the most units of one good.
    BYTES = 4000, UNITS = 1000000,
    -- A profession uses a kind that two in five of its recipes take, and fifty of them at least: the
    -- gathering professions and First Aid have a handful.
    SHARE = 0.4, LEAST = 50,
    -- The game's drawer for goods of no kind (gems, dyes, oils), which every profession takes some of.
    OTHER = "7:11",
    -- What stands for the kind of a good the client does not know yet; `kinds`, by item, those it does.
    UNREAD = "?", kinds = {},
    -- The most a merchant asks, in copper, for a good that every character buys for itself: a gold on WoW
    -- Forever, a hundred on Retail.
    CHEAP = 10000, CHEAP_RETAIL = 1000000,
    -- `made`: the keys of the recipes the account's profession windows showed, by what they make, as the store
    -- stood at `madeAt`.
    read = {}, uses = {}, made = nil, madeAt = nil,
}

local function callable(value) return type(value) == "function" end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

local function whole(value, low, high)
    value = tonumber(value)
    if value == nil or value ~= value or value < low or value > high or value ~= math.floor(value) then
        return nil
    end
    return value
end

-- ── The notes ───────────────────────────────────────────────────────────────
-- "1~<item>.<units>/<item>.<units>.<kin>" each, the items in order, `kin` the number the qualities of one
-- material share (BBB:NeedsWith).

function S.pack(short, kin)
    local ids, cells, bytes = {}, {}, #S.VERSION + 1
    for id, units in pairs(short) do
        if units > 0 then ids[#ids + 1] = id end
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local cell = ("%.0f.%.0f"):format(id, math.min(short[id], S.UNITS))
            .. (kin[id] and (".%.0f"):format(kin[id]) or "")
        bytes = bytes + #cell + 1
        if bytes > S.BYTES then break end
        cells[#cells + 1] = cell
    end
    return #cells > 0 and S.VERSION .. "~" .. table.concat(cells, "/") or nil
end

function S.unpack(text)
    local out, kin = {}, {}
    local body = type(text) == "string" and text:match("^" .. S.VERSION .. "~(.*)$") or ""
    for cell in body:gmatch("[^/]+") do
        local id, units, like = cell:match("^(%d+)%.(%d+)%.?(%d*)$")
        id, units = whole(id, 1, 2 ^ 31 - 1), whole(units, 1, S.UNITS)
        if id ~= nil and units ~= nil then out[id], kin[id] = units, whole(like, 1, 2 ^ 31 - 1) end
    end
    return out, kin
end

-- The units of each item in the rows of one of the snapshot's parts, on top of `out`.
function S.add(part, out)
    for _, row in ipairs(type(part) == "table" and part.rows or {}) do out[row[1]] = (out[row[1]] or 0) + row[2] end
    return out
end

-- What the character playing has of each item by its own readings, `{ [itemId] = units }`, and of that
-- what lies in its bank; nil where its bags would not read. Its mailbox and what it bought and has not
-- collected tell of the same letters, so the larger of the two counts.
function S.held()
    local parts = ask("DashboardOwnParts")
    if type(parts) ~= "table" or type(parts.bags) ~= "table" then return nil end
    local bank, mail = S.add(parts.bank, {}), S.add(parts.mail, {})
    local out = S.add(parts.bank, S.add(parts.bags, {}))
    for id, units in pairs(ask("BoughtComingItems") or {}) do mail[id] = math.max(mail[id] or 0, units) end
    for id, units in pairs(mail) do out[id] = (out[id] or 0) + units end
    return out, bank
end

-- How many of an item the client itself counts in this character's banks, one never opened and the account's
-- included; 0 where it does not say.
function S.banked(itemId)
    local count = type(_G.C_Item) == "table" and _G.C_Item.GetItemCount or nil
    if not callable(count) then return 0 end
    local okAll, all = pcall(count, itemId, true, false, true, true)
    local okBags, bags = pcall(count, itemId)
    all, bags = okAll and tonumber((BBB.PlainValue(all))), okBags and tonumber((BBB.PlainValue(bags)))
    return all and bags and math.max(0, all - bags) or 0
end

-- How many of the `units` lacking of a part cannot be made for want of its materials: `list` the slots of one
-- making, which gives `makes`, and `short` what is lacking of them, of a slot in the quality lacked least.
function S.unmade(units, list, makes, short)
    local crafts = 0
    for _, g in ipairs(list) do
        local least = math.huge
        S.eachFill(g, function(id, qty) least = math.min(least, math.ceil((short[id] or 0) / qty)) end)
        crafts = math.max(crafts, least)
    end
    return math.min(units, crafts * makes)
end

-- Make the qualities of a part's material (`g`, a slot of its recipe) one need, with one number in `kin`: what he
-- has of any (`held`) fills a slot, the part's or one of the queued recipes' own. BBB:NeedsWith counts so for the
-- queued recipes' alone. Left as they are where one of them is needed elsewhere too.
function S.tie(g, needs, held, short, kin)
    local per, slots, filled, lacked, alike = {}, nil, 0, math.huge, g.alternatives ~= nil
    S.eachFill(g, function(id, qty)
        local all = needs[id] or { need = 0, crafts = 0 }
        per[id] = g.tierQty and qty or 1
        slots = slots or all.crafts / per[id]
        alike = alike and kin[id] == kin[g.itemId] and all.crafts > 0 and all.crafts / per[id] == slots
        filled = filled + math.floor(math.max(0, (held[id] or 0) - (all.need - all.crafts)) / per[id])
        lacked = math.min(lacked, math.ceil((short[id] or 0) / per[id]))
    end)
    local open = math.max(0, math.min(lacked, slots - filled))
    for id, n in pairs(alike and per or {}) do
        short[id], kin[id] = math.min(short[id], open * n), kin[id] or g.itemId
    end
end

-- Take `n` of the units lacking of `id` off `short`, and as great a share of its other qualities (`kin`), since
-- any of them fills the same slot.
function S.had(short, kin, id, n)
    local lacked = short[id] or 0
    if n < 1 or lacked < 1 then return end
    for other, left in pairs(short) do
        if other == id or (kin[id] ~= nil and kin[other] == kin[id]) then
            short[other] = math.max(0, left - math.ceil(left * n / lacked))
        end
    end
end

-- `short` less the parts the character playing can make of materials it has (`held`). One whose materials are
-- not among its needs is a part it means to buy, and stays. A few rounds, for the parts of parts.
function S.lessMade(short, needs, held, kin)
    local memo = {}
    for _ = 1, 3 do
        for id, units in pairs(short) do
            for _, maker in ipairs(units > 0 and ask("CraftMakers", id, memo) or {}) do
                local counted = true
                for _, g in ipairs(maker.reagents) do
                    S.tie(g, needs, held, short, kin)
                    counted = counted and needs[g.itemId] ~= nil
                end
                local lacked = short[id]
                if counted then S.had(short, kin, id, lacked - S.unmade(lacked, maker.reagents, maker.makes, short)) end
            end
        end
    end
end

--- Whether every character buys `itemId` for itself, so that none is sent it and none counts another's: what
--- a merchant sells without limit and cheaply, but for a tool, which one character may lend.
function BBB:OwnBuysItself(itemId)
    if (BBB.BAG_SPACE_TOOL_IDS or {})[itemId] then return false end
    local price = ask("MerchantPriceFor", itemId)
    return price ~= nil and price <= (ask("GetGameVersion") == "forever" and S.CHEAP or S.CHEAP_RETAIL)
end

--- What the character playing lacks and what it needs, as the two notes Dashboard.lua keeps with its snapshot
--- as it leaves the world: nil for nothing. A count that could not be made leaves the last ones standing.
function BBB:OwnShortNote()
    local held, bank = S.held()
    local needs, uncounted, more = nil, nil, false
    if held ~= nil then needs, uncounted = ask("NeedsWith", held) end
    for id, entry in pairs(type(needs) == "table" and needs or {}) do
        local unseen = entry.short > 0 and S.banked(id) - (bank[id] or 0) or 0
        if unseen > 0 then held[id], more = (held[id] or 0) + unseen, true end
    end
    if more then needs, uncounted = ask("NeedsWith", held) end
    if type(needs) ~= "table" or uncounted then
        local key = ask("GetCharacterKey")
        return (ask("DashboardNote", key, S.NOTE)), (ask("DashboardNote", key, S.NEEDS))
    end
    -- No list of what to send offers a tool, and using one leaves it there to lend.
    local short, takes, kin, tools = {}, {}, {}, BBB.BAG_SPACE_TOOL_IDS or {}
    for id, entry in pairs(needs) do
        local counts = not (tools[id] or BBB:OwnBuysItself(id))
        short[id], takes[id], kin[id] = counts and entry.short or 0, counts and entry.need or 0, entry.kin
    end
    S.lessMade(short, needs, held, kin)
    return S.pack(short, kin), S.pack(takes, kin)
end

--- How many of the units `held[itemId]` the character stored under `key` has, last seen `seenAt`, its own crafts,
--- routes, quests and crates take, by the note it left: `{ [itemId] = units }`, of the qualities of one material no
--- more than fills its slots once. One unseen for thirty days needs nothing, as it is short of nothing.
function BBB:OwnKept(key, held, seenAt)
    local out, now = {}, ask("ServerNow")
    if now == nil or now - (tonumber(seenAt) or 0) > S.UNSEEN then return out end
    local takes, kin = S.unpack(ask("DashboardNote", key, S.NEEDS))
    local ids, open = {}, {}
    for id in pairs(takes) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        -- The share of the slots the qualities before this one leave open.
        local like = kin[id] or id
        local share = open[like] or 1
        out[id] = math.min(held[id] or 0, math.ceil(takes[id] * share - 1e-9))
        open[like] = math.max(0, share - out[id] / takes[id])
    end
    return out
end

-- ── What is made of what ────────────────────────────────────────────────────

-- The recipes that make `itemId`, `{ { key, reagents, makes } }`, none the shipped book gives a cooldown: the
-- book's, then those a profession window of any of the account's characters showed, all there is on Retail.
function S.making(itemId)
    local out, at = {}, ask("CraftSchematicsChangedAt")
    local function add(key, row)
        if row then out[#out + 1] = { key = key, reagents = row.reagents, makes = row.resultQty or 1 } end
    end
    for _, made in ipairs(ask("LevelingBookRecipesMaking", itemId) or {}) do
        local row = made.recipe.cooldown == nil and ask("LevelingBookRow", made.recipe.spell)
        add(row and row.key, row)
    end
    if S.made == nil or S.madeAt ~= at then
        S.made, S.madeAt = {}, at
        for key, row in pairs((ask("CraftSchematicStore") or {}).rows or {}) do
            local id = row.resultItemId
            if id ~= nil and #row.reagents > 0 then
                S.made[id] = S.made[id] or {}
                table.insert(S.made[id], key)
            end
        end
        for _, keys in pairs(S.made) do table.sort(keys) end
    end
    for _, key in ipairs(S.made[itemId] or {}) do
        add(key, (ask("CraftBookRecipe", key) or {}).cooldown == nil and ask("CraftSchematicFor", key))
    end
    return out
end

-- The first of those the character stored under `key` knows, or nil.
function S.recipeOf(key, itemId)
    local memo = S.read[key] and S.read[key].recipes or {}
    if memo[itemId] == nil then
        memo[itemId] = false
        for _, made in ipairs(S.making(itemId)) do
            if not memo[itemId] and ask("CraftKnownOf", key, nil, made.key) == true then memo[itemId] = made end
        end
    end
    return memo[itemId] or nil
end

-- `fn(itemId, qty)` for each item any one of which fills a slot of a recipe, by its own count.
function S.eachFill(g, fn)
    local own = g.tierQty or {}
    fn(g.itemId, own[g.itemId] or g.qty)
    for _, id in ipairs(g.alternatives or {}) do fn(id, own[id] or g.qty) end
end

--- Take `units` of `itemId`, sent to the character stored under `key`, off what it lacks (`short`,
--- `{ [itemId] = units }`, changed): the item itself, as great a share of its other qualities, the
--- materials it would have made those units of, and the parts it can now make, by the recipes it knows.
function BBB:OwnShortLess(key, short, itemId, units)
    local kin = S.read[key] and S.read[key].kin or {}
    units = math.min(units, short[itemId] or 0)
    if units < 1 then return end
    -- A recipe names one quality alone of what it makes.
    local recipe = S.recipeOf(key, itemId)
    for id in pairs(short) do
        if kin[id] ~= nil and kin[id] == kin[itemId] then recipe = recipe or S.recipeOf(key, id) end
    end
    S.had(short, kin, itemId, units)
    local crafts = recipe and math.floor(units / recipe.makes) or 0
    for _, g in ipairs(recipe and recipe.reagents or {}) do
        S.eachFill(g, function(id, qty)
            if short[id] ~= nil then short[id] = math.max(0, short[id] - crafts * qty) end
        end)
    end
    for id, lacked in pairs(short) do
        local part, takes = id ~= itemId and S.recipeOf(key, id) or nil, false
        for _, g in ipairs(part and part.reagents or {}) do
            S.eachFill(g, function(other) takes = takes or other == itemId end)
        end
        if takes then S.had(short, kin, id, lacked - S.unmade(lacked, part.reagents, part.makes, short)) end
    end
    for id, left in pairs(short) do
        if left < 1 then short[id] = nil end
    end
end

-- The items of `short`, each part ahead of what it is made of.
function S.order(key, short)
    local ids, out, placed, into = {}, {}, {}, {}
    for id in pairs(short) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local recipe = S.recipeOf(key, id)
        for _, g in ipairs(recipe and recipe.reagents or {}) do
            S.eachFill(g, function(item)
                if short[item] == nil then return end
                into[item] = into[item] or {}
                table.insert(into[item], id)
            end)
        end
    end
    local function place(id)
        if placed[id] then return end
        placed[id] = true
        for _, product in ipairs(into[id] or {}) do place(product) end
        out[#out + 1] = id
    end
    for _, id in ipairs(ids) do place(id) end
    return out
end

-- ── The others' ─────────────────────────────────────────────────────────────

-- The player's characters of this side in play, the one playing first, then the last seen.
function S.inPlay()
    local out, now = {}, ask("ServerNow")
    for _, c in ipairs(ask("OwnCharacters") or {}) do
        local seen = tonumber(c.seenAt)
        if c.self or (now ~= nil and seen ~= nil and now - seen <= S.UNSEEN) then out[#out + 1] = c end
    end
    return out
end

-- What the character stored under `key` lacks now, `{ short, order }`, worked out again only where its
-- note or the letters on their way there moved.
function S.of(key)
    local note, letters = ask("DashboardNote", key, S.NOTE), ask("DashboardNote", key, "onWay")
    local held = S.read[key]
    if held ~= nil and held.note == note and held.letters == letters then return held end
    held = { note = note, letters = letters, order = {}, recipes = {} }
    held.short, held.kin = S.unpack(note)
    S.read[key] = held
    if next(held.short) ~= nil then
        local coming = letters ~= nil and ask("MailOnWayCounts", key) or {}
        for _, id in ipairs(S.order(key, held.short)) do
            if coming[id] ~= nil then BBB:OwnShortLess(key, held.short, id, coming[id]) end
        end
        held.order = S.order(key, held.short)
    end
    return held
end

--- What the player's other characters of this side still lack, the last seen first: `{ { key, name, short =
--- { [itemId] = units }, order = { itemId } } }`, `order` with each part ahead of what it is made of. Only those
--- that lack something and were played in the last thirty days. Shared: read only.
function BBB:OwnShortages()
    local out = {}
    for _, c in ipairs(S.inPlay()) do
        local of = not c.self and S.of(c.key) or nil
        if of ~= nil and next(of.short) ~= nil then
            out[#out + 1] = { key = c.key, name = c.name, short = of.short, order = of.order }
        end
    end
    return out
end

-- ── Whose professions use a kind ────────────────────────────────────────────

-- Whether the client says what an item is, be it of no kind the caller names.
function S.filed(itemId)
    local read = type(_G.C_Item) == "table" and _G.C_Item.GetItemInfoInstant or nil
    local ok, _, _, _, _, _, class = pcall(read, itemId)
    return ok and BBB.PlainValue(class) ~= nil
end

-- How many of `recipes` take each kind of material, `{ [kind] = recipes }`, `kindOf(itemId)` the kind the game files
-- an item under. Goods every merchant sells without limit are left out: thread is cloth to the game.
function S.takenBy(recipes, kindOf)
    local taken = {}
    for _, recipe in ipairs(recipes) do
        local seen = {}
        for _, g in ipairs(recipe.reagents) do
            local kind = S.kinds[g.item]
            if kind == nil then
                kind = ask("MerchantPriceFor", g.item) == nil
                    and (kindOf(g.item) or not S.filed(g.item) and S.UNREAD)
                if kind ~= S.UNREAD then S.kinds[g.item] = kind end
            end
            if kind and not seen[kind] then seen[kind], taken[kind] = true, (taken[kind] or 0) + 1 end
        end
    end
    return taken
end

-- Whether the profession `lineId` uses `kind` by the shipped recipes, nil where goods the client does not know yet could
-- make up the number. The counts are kept once it knows all. The book has every profession of WoW Forever, the one client
-- it ships to: a skill it has not, as Riding, uses nothing.
function S.usesOf(lineId, kind, kindOf)
    local line = ask("LevelingBookLine", lineId)
    local recipes = type(line) == "table" and line.recipes or nil
    if type(recipes) ~= "table" then return false end
    local taken = S.uses[lineId] or S.takenBy(recipes, kindOf)
    local unread, least = taken[S.UNREAD] or 0, math.max(S.LEAST, S.SHARE * #recipes)
    if unread == 0 then S.uses[lineId] = taken end
    if kind == S.OTHER or (taken[kind] or 0) + unread < least then return false end
    return (taken[kind] or 0) >= least or nil
end

--- The one character of the player's in play whose professions use the kind of material `kind`, as
--- BBB:OwnCharacters answers it (the one playing too): nil where two do or none does, where nothing says
--- what one of them knows or uses, and without the shipped recipes (Retail).
function BBB:OwnKindUser(kind, kindOf)
    local found = nil
    for _, c in ipairs(S.inPlay()) do
        if type(c.skills) ~= "table" then return nil end
        local uses, unsure = false, false
        for lineId in pairs(c.skills) do
            local one = S.usesOf(lineId, kind, kindOf)
            uses, unsure = uses or one == true, unsure or one == nil
        end
        if uses and found ~= nil or unsure and not uses then return nil end
        found = uses and c or found
    end
    return found
end
