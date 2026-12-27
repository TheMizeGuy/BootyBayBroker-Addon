-- WhoSells.lua — Retail and WoW Forever only: who sells an item and who teaches a recipe, of the
-- merchants and trainers the player's characters of this side have met, and where each stands
-- (`global.peopleMet`). VendorHistory.lua and LevelingObserve.lua hand over what an open window
-- shows; FerrymanLink.lua leads there, the Recipes tab, the Leveling page and Shopping name him, and
-- CraftQueue.lua prices a recipe by what he asks. It asks no merchant or trainer anything itself,
-- and nothing uploads, exports or shares what it keeps.
local _, BBB = ...

local PEOPLE_MET_MAX = 64
local PERSON_BYTES = 1500
local VERSION = 1
local NAME_BYTES, RANKS_MAX = 64, 8
-- A person's place is kept in ten-thousandths of the map.
local CELLS = 10000
local ID_MAX, ITEM_MAX, LINE_MAX, SKILL_MAX = 2147483647, 9999999, 99999, 999
local MONEY_MAX, FAVOR_MAX, EPOCH_MAX = 999999999, 999999, 2 ^ 40
-- The room a record's fields before and after its lists take at their widest.
local HEAD_BYTES = 60 + NAME_BYTES
-- A trainer read again within this many seconds with nothing new on his list is not written again.
local SAME_VISIT_SECONDS = 300
local SIDES = { Alliance = true, Horde = true }
-- Enum.ItemClass on every client: goods crafts take, and items that teach.
local CLASS_KIND = { [5] = "goods", [7] = "goods", [9] = "recipe" }

local function callable(value) return type(value) == "function" end

local function ask(fn, ...)
    if not callable(fn) then return nil end
    local ok, a, b, c, d, e, f = pcall(fn, ...)
    if not ok then return nil end
    return a, b, c, d, e, f
end

local function client(space, name)
    local ns = rawget(_G, space)
    return type(ns) == "table" and rawget(ns, name) or nil
end

-- A whole number from `low` to `high`, of a number or of its digits; nil for anything else.
local function whole(value, low, high)
    local n = tonumber(value)
    if n == nil or n ~= n or n % 1 ~= 0 or n < low or n > high then return nil end
    return n
end

local function cell(n) return ("%.0f"):format(n) end

-- ── Who and where, off an open window ───────────────────────────────────────

--- Whose window is open: his npc id and his name; nil where the client does not say both plainly.
function BBB.WindowNpc()
    local guid = BBB.PlainValue((ask(rawget(_G, "UnitGUID"), "npc")))
    if type(guid) ~= "string" then return nil end
    local id = whole(guid:match("^Creature%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)%-[^-]*$"), 1, ID_MAX)
    local name = BBB.PlainValue((ask(rawget(_G, "UnitName"), "npc")))
    if id == nil or type(name) ~= "string" or name == "" or #name > NAME_BYTES then return nil end
    return id, name
end

local function place(value)
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value or value < 0 or value > 1 then return nil end
    return math.floor(value * CELLS + 0.5)
end

--- Where the player stands: the map and the place on it in ten-thousandths, each nil where the client does
--- not say it plainly: inside a dungeon it gives no place, and on WoW Forever no map either. Its 0, 0 is its
--- answer where it has none.
function BBB.StandingAt()
    local map = BBB.PlainValue((ask(client("C_Map", "GetBestMapForUnit"), "player")))
    map = type(map) == "number" and whole(map, 1, ID_MAX) or nil
    if map == nil then return nil end
    local spot = BBB.PlainValue((ask(client("C_Map", "GetPlayerMapPosition"), map, "player")))
    if type(spot) ~= "table" then return map end
    local ok, x, y = pcall(function() return spot:GetXY() end)
    x, y = ok and place(x) or nil, ok and place(y) or nil
    if x == nil or y == nil or (x == 0 and y == 0) then return map end
    return map, x, y
end

-- ── The store ───────────────────────────────────────────────────────────────
--
-- One map a side, by the person: `t` (a trainer) or `s` (a seller) and his npc id. Each is one
-- string, `at:map:x:y:`, when and where he was last met (0 for a part the client did not give), then
-- a trainer's `line:listed:ranks:name` (recipes he would teach a character, the skills his ranks ask
-- for) or a seller's `recipes:goods:name` (recipe items, and craft goods he sells without limit), each
-- `item=copper`, or `item=f` and its Merchant's Favor; behind one he counts, `!` where he had a few and
-- `-` where he had none left.

-- Behind a seller's goods stands `r` where his whole list had no other recipe item, `g` where it had no other
-- goods but such as he counts. Only then is the record's silence a no: an older version wrote neither mark.

-- `seen` holds the records read, each until its string moves; `serial` counts the people written
-- and let go. For the session alone, by their keys: `bare` who was met and had nothing a record keeps, and
-- `refused` the goods a merchant would not sell this character.
local M = { seen = {}, kinds = {}, serial = 0, bare = {}, refused = {} }

-- This side's people, made only by a write; nil where the store holds a shape this build did not write.
local function peopleOf(create)
    local side = ask(BBB.GetUploadFaction, BBB)
    local g = BBB.db and BBB.db.global
    if not SIDES[side or ""] or type(g) ~= "table" then return nil end
    if g.peopleMet == nil and create then g.peopleMet = { v = VERSION } end
    local store = g.peopleMet
    if type(store) ~= "table" or store.v ~= VERSION then return nil end
    if store[side] == nil and create then store[side] = {} end
    return type(store[side]) == "table" and store[side] or nil
end

local function numbers(text, low, high)
    local list, set = {}, {}
    for token in text:gmatch("[^,]+") do
        local n = whole(token, low, high)
        if n ~= nil and not set[n] then list[#list + 1], set[n] = n, true end
    end
    return list, set
end

local function readPerson(key, text)
    if type(key) ~= "string" or type(text) ~= "string" or #text > PERSON_BYTES then return nil end
    local kind, id = key:match("^([ts])(%d+)$")
    local at, map, x, y, rest = text:match("^(%d+):(%d+):(%d+):(%d+):(.*)$")
    id, at, map = whole(id, 1, ID_MAX), whole(at, 1, EPOCH_MAX), whole(map, 0, ID_MAX)
    x, y = whole(x, 0, CELLS), whole(y, 0, CELLS)
    if id == nil or at == nil or map == nil or x == nil or y == nil then return nil end
    local who = { npcID = id, at = at }
    if map > 0 then who.uiMapID = map end
    if map > 0 and (x > 0 or y > 0) then who.x, who.y = x / CELLS, y / CELLS end
    if kind == "t" then
        local line, listed, ranks, name = rest:match("^(%d+):([%d,]*):([%d,]*):(.+)$")
        who.line, who.name = whole(line, 1, LINE_MAX), name
        if who.line == nil then return nil end
        who.order, who.listed = numbers(listed, 1, ITEM_MAX)
        who.ranks = numbers(ranks, 0, SKILL_MAX)
    else
        local recipes, goods, name = rest:match("^([^:]*):([^:]*):(.+)$")
        if name == nil then return nil end
        who.name, who.sells, who.recipes = name, {}, recipes ~= ""
        who.all = { recipe = goods:find("r", 1, true) ~= nil, goods = goods:find("g", 1, true) ~= nil }
        for item, asks in (recipes .. "," .. goods):gmatch("(%d+)=(f?%d+[!-]?)") do
            item = whole(item, 1, ITEM_MAX)
            if item ~= nil then who.sells[item] = asks end
        end
    end
    return who
end

-- One record read, nil for one this file did not write.
local function person(key, text)
    local held = M.seen[key]
    if held == nil or held.text ~= text then
        held = { text = text, who = readPerson(key, text) or false }
        M.seen[key] = held
    end
    return held.who or nil
end

-- Whether `a` goes before `b`: one who sells no recipe before anyone else, then who was met longest ago.
local function goesFirst(a, aKey, b, bKey)
    local aPlain, bPlain = a.recipes == false, b.recipes == false
    if aPlain ~= bPlain then return aPlain end
    if a.at ~= b.at then return a.at < b.at end
    return aKey < bKey
end

-- Past the cap somebody goes, never the one just written; only what this file wrote is counted.
local function evict(people, keep)
    while true do
        local count, out, outWho = 0, nil, nil
        for key, text in pairs(people) do
            local who = person(key, text)
            if who ~= nil then
                count = count + 1
                if key ~= keep and (out == nil or goesFirst(who, key, outWho, out)) then out, outWho = key, who end
            end
        end
        if count <= PEOPLE_MET_MAX or out == nil then return end
        people[out], M.seen[out] = nil, nil
    end
end

local function keep(people, key, at, body)
    people[key] = cell(at) .. ":" .. body
    M.serial = M.serial + 1
    evict(people, key)
end

-- ── What a window showed ────────────────────────────────────────────────────

-- "recipe" for an item that teaches, "goods" for one crafts take, else false.
local function kindOf(item)
    local kind = M.kinds[item]
    if kind ~= nil then return kind end
    local _, _, _, _, _, class = ask(client("C_Item", "GetItemInfoInstant"), item)
    class = BBB.PlainValue(class)
    kind = ask(BBB.LevelingBookRecipeOfItem, BBB, item) ~= nil and "recipe" or CLASS_KIND[class or 0]
        or (ask(BBB.LevelingBookReagent, BBB, item) == true and "goods") or false
    M.kinds[item] = kind
    return kind
end

-- What a row of a merchant's list says of an item this file keeps: `item, kind, offer`, the offer as the record
-- writes it, nil where it keeps none. Then true where the record's silence would be a wrong no: not of goods he
-- merely counts or a recipe that costs something besides gold, which the shared list says of them itself.
local function offerOf(row)
    local item = whole(row[1], 1, ITEM_MAX)
    local kind = item ~= nil and kindOf(item) or nil
    if not kind then return nil end
    local favor = whole(row.favor, 1, FAVOR_MAX)
    local copper = whole(row[2], 1, MONEY_MAX)
    local counted = type(row.held) == "number"
    -- Goods he counts, or will not sell this character, are no supply; an item that teaches is bought once.
    if kind == "goods" and (copper == nil or row.held ~= nil or row.refused) then
        return item, kind, nil, copper == nil or row.refused == true or not counted
    elseif copper == nil and favor == nil then
        return item, kind, nil, not row.other
    end
    local left = counted and (row.held > 0 and "!" or "-") or ""
    return item, kind, (favor ~= nil and "f" .. cell(favor) or cell(copper)) .. left
end

-- How well he can sell it by the mark behind an offer: not now, a few times, always.
local STOCK = { ["-"] = 0, ["!"] = 1 }
local function stockOf(asks) return STOCK[asks:sub(-1)] or 2 end

-- The items of one kind as a record writes them, at most `room` bytes of them, and the room left. `all[kind]`
-- goes where one does not fit.
local function written(sells, kind, room, all)
    local ids, parts = {}, {}
    for item in pairs(sells) do
        if kindOf(item) == kind then ids[#ids + 1] = item end
    end
    table.sort(ids)
    for _, item in ipairs(ids) do
        local part = cell(item) .. "=" .. sells[item]
        if #part + 1 > room then all[kind] = false break end
        parts[#parts + 1], room = part, room - #part - 1
    end
    return table.concat(parts, ","), room
end

local function marksOf(all) return (all.recipe and "r" or "") .. (all.goods and "g" or "") end

-- Whether the merchant `key` last listed `item` as one he will not sell this character.
local function refuses(key, item)
    local held = M.refused[key]
    return held ~= nil and held[item] == true
end

-- `refused` has every good he lists now, true for one he would not sell.
local function noteRefused(key, refused)
    for item, is in pairs(refused) do
        if refuses(key, item) ~= is then
            M.refused[key] = M.refused[key] or {}
            M.refused[key][item], M.serial = is, M.serial + 1
        end
    end
end

--- What the merchant whose window is open sells, as VendorHistory.lua and LevelingObserve.lua read his
--- list: `rows` each `{ item, copper, held, refused, other, favor }` for one of it (`copper` nil where its
--- reader has no price of it; `held` how many he has, false where the client will not say and nil for no
--- limit; `refused` where he will not sell it to this character; `other` where it costs something besides gold,
--- `favor` Merchant's Favor), `isWhole` true where every row was read. What a visit reads is joined, and takes
--- the place of what his last visit left once a read is whole, but for an item he still lists and nobody priced.
function BBB:SellerMet(rows, isWhole)
    if type(rows) ~= "table" then return end
    local id, name = BBB.WindowNpc()
    local people = id ~= nil and peopleOf(true) or nil
    local now = people ~= nil and whole(ask(self.ServerNow, self), 1, EPOCH_MAX) or nil
    if now == nil then return end
    local visit = M.visit
    if visit == nil or visit.id ~= id then
        visit = { id = id, sells = {}, unpriced = {}, gaps = {} }
        visit.map, visit.x, visit.y = BBB.StandingAt()
        M.visit = visit
    end
    local read, gaps, refused = {}, {}, {}
    for _, row in ipairs(rows) do
        visit.unpriced[row[1]] = row[2] == nil and row.favor == nil or nil
        local item, kind, asks, isGap = offerOf(row)
        -- Of two rows of one item, the one he has more of, and the one he would sell.
        if asks ~= nil and (read[item] == nil or stockOf(asks) > stockOf(read[item])) then read[item] = asks end
        if item ~= nil then gaps[item] = gaps[item] or isGap and kind or false end
        if kind == "goods" then refused[item] = row.refused == true and refused[item] ~= false end
    end
    for item, asks in pairs(read) do visit.sells[item] = asks end
    for item, kind in pairs(gaps) do visit.gaps[item] = kind or nil end
    visit.whole = visit.whole or isWhole == true
    local key = "s" .. cell(id)
    noteRefused(key, refused)
    local was = people[key] ~= nil and person(key, people[key]) or nil
    if people[key] ~= nil and was == nil then return end
    local sells, map, x, y = visit.sells, visit.map, visit.x, visit.y
    if was ~= nil then
        sells = {}
        for item, asks in pairs(was.sells) do
            if not visit.whole or visit.unpriced[item] then sells[item] = asks end
        end
        for item, asks in pairs(visit.sells) do sells[item] = asks end
    end
    if x == nil and was ~= nil and was.x ~= nil then map, x, y = was.uiMapID, place(was.x), place(was.y) end
    -- Whether that is all he lists of a kind.
    local all = { recipe = visit.whole or was ~= nil and was.all.recipe, goods = visit.whole or was ~= nil and was.all.goods }
    for item, kind in pairs(visit.gaps) do
        if sells[item] == nil then all[kind] = false end
    end
    if next(sells) == nil then
        if was ~= nil then people[key], M.seen[key], M.serial = nil, nil, M.serial + 1 end
        -- Nobody is kept for nothing, but the shared list may name him for what he did not have.
        if visit.whole and visit.bare ~= marksOf(all) and ask(self.SharedPeopleText, self) ~= nil then
            visit.bare, M.bare[key], M.serial = marksOf(all), { at = now, name = name, all = all }, M.serial + 1
        end
        return
    end
    M.bare[key] = nil
    local recipes, room = written(sells, "recipe", PERSON_BYTES - HEAD_BYTES, all)
    local goods = (written(sells, "goods", room, all))
    local body = table.concat({ cell(map or 0), cell(x or 0), cell(y or 0), recipes, goods .. marksOf(all), name }, ":")
    if visit.body == body then return end
    visit.body = body
    keep(people, key, now, body)
end

-- Somebody met as his record has him, or as he was met this session with nothing to keep, nil for one nobody met;
-- then his key.
local function personMet(kind, npcId)
    local id, people = whole(BBB.PlainValue(npcId), 1, ID_MAX), peopleOf(false)
    if id == nil then return nil end
    local key = kind .. cell(id)
    return people ~= nil and people[key] ~= nil and person(key, people[key]) or M.bare[key], key
end

--- When one of the player's characters of this side last met somebody, and his name: `kind` "s" for a
--- merchant, "t" for a trainer; nil for one nobody met.
function BBB:PersonMetAt(kind, npcId)
    local who = personMet(kind, npcId)
    if who == nil then return nil end
    return who.at, who.name
end

--- What meeting the merchant `npcId` says of `itemId`: true where he had it, false where he was out of it or his
--- record without it says that he does not sell it, `false, true` where he would not sell it to this character this
--- session, nil where nobody met him or nothing is said. A record that holds all he listed of a kind says no by its
--- silence: of an item that teaches whatever his stock, of goods where he never runs out (`few`: he counts them),
--- never of what costs something besides gold (`other`), which it keeps for Merchant's Favor alone.
function BBB:SellerSays(npcId, itemId, few, other)
    local item = whole(BBB.PlainValue(itemId), 1, ITEM_MAX)
    if item == nil then return nil end
    local who, key = personMet("s", npcId)
    if refuses(key, item) then return false, true end
    if who == nil then return nil end
    local asks = who.sells ~= nil and who.sells[item] or nil
    if asks ~= nil then return stockOf(asks) > 0 end
    local kind = not other and kindOf(item) or nil
    if kind and who.all[kind] and (kind == "recipe" or not few) then return false end
    return nil
end

--- Whether a trainer is kept as of just `at`, by the read made then: told off his record's first field.
function BBB:TrainerKept(npcId, at)
    local people = peopleOf(false)
    local id = people ~= nil and whole(npcId, 1, ID_MAX) or nil
    local text = id ~= nil and people["t" .. cell(id)] or nil
    return type(text) == "string" and tonumber(text:match("^(%d+):")) == at
end

--- A trainer as LevelingObserve.lua read his window: `read` is `{ at, map, x, y, line, listed, ranks,
--- name }`, the place in ten-thousandths, `listed` the recipes of `line` he would teach a character and
--- `ranks` the skills his ranks ask for. One character is shown what another is not, so his record
--- only gains by it.
function BBB:TrainerMet(npcId, read)
    local id, line = whole(npcId, 1, ID_MAX), whole(read.line, 1, LINE_MAX)
    local at, map = whole(read.at, 1, EPOCH_MAX), whole(read.map, 1, ID_MAX)
    local people = id ~= nil and line ~= nil and at ~= nil and map ~= nil and peopleOf(true) or nil
    if people == nil then return end
    local key = "t" .. cell(id)
    local was = people[key] ~= nil and person(key, people[key]) or nil
    if people[key] ~= nil and was == nil then return end
    if was ~= nil and was.line ~= line then was = nil end
    local x, y, name = read.x, read.y, read.name
    local newer, older = read, was ~= nil and { listed = was.order, ranks = was.ranks } or {}
    if was ~= nil and was.at > at and BBB:HasPassed(was.at) then
        at, map, x, y, name = was.at, was.uiMapID, place(was.x), place(was.y), was.name
        -- The older read takes no room from the newer, and handed over again it moves nothing.
        newer, older = older, newer
    end
    local function joined(first, second, low, high, most, room)
        local parts, seen = {}, {}
        for _, list in ipairs({ first or {}, second or {} }) do
            for _, value in ipairs(list) do
                local n = whole(value, low, high)
                local part = n ~= nil and cell(n) or nil
                if part ~= nil and not seen[n] and #parts < most and #part + 1 <= room then
                    seen[n], parts[#parts + 1], room = true, part, room - #part - 1
                end
            end
        end
        return table.concat(parts, ",")
    end
    local body = table.concat({ cell(map), cell(x), cell(y), cell(line),
        joined(newer.listed, older.listed, 1, ITEM_MAX, math.huge, PERSON_BYTES - HEAD_BYTES - 4 * RANKS_MAX),
        joined(newer.ranks, older.ranks, 0, SKILL_MAX, RANKS_MAX, 4 * RANKS_MAX), name }, ":")
    if was ~= nil and people[key]:match("^%d+:(.*)$") == body and at - was.at < SAME_VISIT_SECONDS then return end
    keep(people, key, at, body)
end

--- The trainer whose window is open is met also where it showed nothing this character lacks and so left no
--- record, or a page would lead back to him for good as one who might teach it. The shared list then says his
--- profession; one it does not know is met for the session.
function BBB:TrainerOpened()
    local id, name = BBB.WindowNpc()
    local people = id ~= nil and ask(self.SharedPeopleText, self) ~= nil and peopleOf(true) or nil
    local now = people ~= nil and whole(ask(self.ServerNow, self), 1, EPOCH_MAX) or nil
    local key = now ~= nil and "t" .. cell(id) or nil
    if key == nil or people[key] ~= nil or M.bare[key] ~= nil then return end
    local line, map, x, y = ask(self.SharedTrainerLine, self, id), BBB.StandingAt()
    if line ~= nil and x ~= nil then
        self:TrainerMet(id, { at = now, map = map, x = x, y = y, line = line, listed = {}, ranks = {}, name = name })
    else
        M.bare[key], M.serial = { at = now, name = name }, M.serial + 1
    end
end

-- ── The answers ─────────────────────────────────────────────────────────────

local NOBODY = {}

local function metLast(a, b)
    if a.at ~= b.at then return a.at > b.at end
    return a.npcID < b.npcID
end

-- This side's people by what they sell and teach, whoever was met last first; read again only once one
-- of them moved.
local function known()
    local people, held = peopleOf(false), M.held
    if held ~= nil and held.people == people and held.serial == M.serial then return held end
    held = { people = people, serial = M.serial, sellers = {}, trainers = {} }
    for key, text in pairs(people or NOBODY) do
        local who = person(key, text)
        if who ~= nil and who.line ~= nil then
            held.trainers[who.line] = held.trainers[who.line] or {}
            table.insert(held.trainers[who.line], who)
        elseif who ~= nil then
            for item in pairs(who.sells) do
                if not refuses(key, item) then
                    held.sellers[item] = held.sellers[item] or {}
                    table.insert(held.sellers[item], who)
                end
            end
        end
    end
    for _, by in ipairs({ held.sellers, held.trainers }) do
        for _, list in pairs(by) do table.sort(list, metLast) end
    end
    M.held = held
    return held
end

--- A number that moves with every person written or let go: what a surface holds of one is old once it has.
function BBB:PeopleMetSerial() return M.serial end

--- The merchants met who sell `itemId`, whoever was met last first: each `{ npcID, name, uiMapID, x, y,
--- at }`, x and y fractions of the map, nil with the map where the client gave no place, his price
--- BBB.SellerOffer's. Shared: read it, never change it.
function BBB:SellersMet(itemId)
    local id = whole(BBB.PlainValue(itemId), 1, ITEM_MAX)
    return id ~= nil and known().sellers[id] or NOBODY
end

--- What one of them asked for `itemId` when he was met: `copper, favor, few, gone`, one of the first two,
--- `few` true where he had only so many and `gone` true where he had none left: that is nobody's price.
function BBB.SellerOffer(seller, itemId)
    local asks = type(seller) == "table" and type(seller.sells) == "table" and seller.sells[tonumber(itemId)] or nil
    if asks == nil then return nil end
    local favor, n, left = asks:match("^(f?)(%d+)([!-]?)$")
    n = tonumber(n)
    if favor == "f" then return nil, n, left == "!", left == "-" end
    return n, nil, left == "!", left == "-"
end

--- The trainers met who teach profession `lineId` (a book line), whoever was met last first: each as a
--- merchant, with `listed` the recipes he would teach one of the characters as a set and `ranks` the
--- skills his ranks ask for. Shared: read it, never change it.
function BBB:TrainersMet(lineId)
    return known().trainers[tonumber(lineId) or 0] or NOBODY
end

--- What a merchant asks in gold for recipe item `itemId`, bought once, so of however few: this
--- character's own reading, else the highest one of the player's others was asked: `copper, at, nil,
--- other`, as MerchantPriceFor answers, `other` true for theirs; nil for any other item and for a
--- recipe no merchant met had. A paint asks it of every material.
function BBB:RecipeSellerAsks(itemId)
    local g = BBB.db and BBB.db.global
    if type(g) ~= "table" or g.peopleMet == nil then return nil end
    local id = whole(BBB.PlainValue(itemId), 1, ITEM_MAX)
    if id == nil or known().sellers[id] == nil or kindOf(id) ~= "recipe" then return nil end
    for _, name in ipairs({ "MerchantPriceFor", "VendorPriceFor" }) do
        local copper, at, _, other = ask(self[name], self, id)
        if copper ~= nil then return copper, at, nil, other end
    end
    local best, bestAt = nil, nil
    for _, seller in ipairs(self:SellersMet(id)) do
        local copper, _, _, gone = BBB.SellerOffer(seller, id)
        if copper ~= nil and not gone and (best == nil or copper > best) then best, bestAt = copper, seller.at end
    end
    return best, bestAt, nil, best ~= nil or nil
end

--- Who sells `itemId` and where, for a hover that states `copper` for one: "Kendor Kabonka, Stormwind
--- City", and when he was met. The one met last of those who asked just that, else of all; nil where
--- nobody met sells it.
function BBB:SellerSaid(itemId, copper)
    local sellers = self:SellersMet(itemId)
    local who = sellers[1]
    for index = #sellers, 1, -1 do
        local asked, _, _, gone = BBB.SellerOffer(sellers[index], itemId)
        if asked == copper and not gone then who = sellers[index] end
    end
    if who == nil then return nil end
    local info = BBB.PlainValue((ask(client("C_Map", "GetMapInfo"), who.uiMapID)))
    local zone = type(info) == "table" and BBB.PlainValue(info.name) or nil
    local name = BBB.SafeEcho(who.name, NAME_BYTES)
    if type(zone) == "string" and zone ~= "" then
        name = BBB.FormatLabel("TRAVEL_WHERE", "%s, %s", name, BBB.SafeEcho(zone, NAME_BYTES))
    end
    return name, who.at
end

-- A visit ends with its window, so the next one's list takes this one's place.
local create = rawget(_G, "CreateFrame")
local ok, frame = false, nil
if callable(create) then ok, frame = pcall(create, "Frame") end
if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
    frame:SetScript("OnEvent", function() M.visit = nil end)
    pcall(frame.RegisterEvent, frame, "MERCHANT_CLOSED")
end
