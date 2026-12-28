-- The stacks the Destroy page lists (Disenchant on WoW Forever), the ones it holds back and why,
-- and what each way of selling or breaking one brings. Reads only. A client answer that cannot be
-- read never lists a stack: it leaves it out or holds it back.

local _, BBB = ...

if BBB.DESTROY_LOCAL_ENABLED == nil then BBB.DESTROY_LOCAL_ENABLED = true end
if BBB.DESTROY_LOCAL_METHODS == nil then
    BBB.DESTROY_LOCAL_METHODS = { disenchant = true, mill = true, prospect = true }
end

local D = {}
BBB.DestroyLocal = D

D.METHODS = {
    { method = "disenchant", spellId = 13262, minStack = 1 },
    { method = "prospect", spellId = 31252, minStack = 5 },
    { method = "mill", spellId = 51005, minStack = 5 },
}

D.WEAPON, D.ARMOR, D.FISHING_POLE, D.COSMETIC = 2, 4, 20, 5
-- Strange Dust: a bag that takes it takes everything a cast gives.
D.DUST = 10940
-- Enchanting's skill line.
D.ENCHANTING = 333
-- Caps `state.refused`, the stacks the game refused this session, by GUID.
D.MAX_GUIDS = 200
D.state = { refused = {}, refusedCount = 0 }

local function callable(value) return type(value) == "function" end

local function plain(value) return BBB.PlainValue(value) end

local function number(raw)
    local value = plain(raw)
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
        return nil
    end
    return value
end

local function fn(namespace, member)
    local ns = rawget(_G, namespace)
    local found = type(ns) == "table" and rawget(ns, member) or nil
    return callable(found) and found or nil
end

-- ── The rule ────────────────────────────────────────────────────────────────

local function underWorn(piece, wornLevel)
    local slots, level = piece.slots, piece.level
    if type(slots) ~= "table" or #slots == 0 then return false end
    if type(level) ~= "number" or level <= 0 then return false end
    if not callable(wornLevel) then return false end
    for i = 1, #slots do
        local ok, worn = pcall(wornLevel, slots[i])
        if not ok or type(worn) ~= "number" or worn <= level then return false end
    end
    return true
end

-- In the order the page names them. Anything but a plain false holds the piece back, so a fact that
-- could not be read does too.
local function heldReasons(piece, wornLevel)
    local reasons = {}
    if piece.quality == 3 then
        reasons[#reasons + 1] = "rare"
    elseif piece.quality == 4 then
        reasons[#reasons + 1] = "epic"
    end
    if piece.trinket ~= false then reasons[#reasons + 1] = "trinket" end
    if piece.use ~= false then reasons[#reasons + 1] = "use" end
    if piece.equip ~= false then reasons[#reasons + 1] = "equip" end
    if piece.enchanted ~= false then reasons[#reasons + 1] = "enchant" end
    if piece.itemSet ~= false then reasons[#reasons + 1] = "item_set" end
    if piece.bound ~= false and not underWorn(piece, wornLevel) then
        reasons[#reasons + 1] = "worn"
    end
    return reasons
end

local function methodOf(piece)
    if piece.recipe then return piece.recipe.method end
    local known = type(piece.known) == "table" and piece.known or {}
    if known.mill and piece.millable == true then return "mill" end
    if known.prospect and piece.prospectable == true then return "prospect" end
    if known.disenchant then return "disenchant" end
    return nil
end

local function batchOf(piece, method)
    local recipe = piece.recipe or piece.known[method]
    if type(recipe) == "table" then return number(recipe.minStack) end
    for _, entry in ipairs(D.METHODS) do
        if entry.method == method then return entry.minStack end
    end
end

local function identityUnread(piece)
    return type(piece.link) ~= "string" or type(piece.guid) ~= "string"
        or type(piece.count) ~= "number" or type(piece.itemId) ~= "number"
end

--- Returns "listed", "held" with every reason, or "out" with the first reason.
function D.judge(piece, wornLevel)
    if type(piece) ~= "table" or piece.raised then return "out", "unread" end
    if piece.playerHeld then return "out", "player_locked" end
    if piece.recipeUnread then return "out", "unread" end
    local method = methodOf(piece)
    if method == nil then return "out", "class" end
    -- A nil `route` means the character's need for the stack could not be read.
    if identityUnread(piece) or piece.route == nil then return "out", "unread" end
    local batch = batchOf(piece, method)
    if not batch or batch < 1 or batch > 1000 or batch % 1 ~= 0 then return "out", "unread" end
    if piece.route and (method == "disenchant" or (number(piece.spare) or 0) < batch) then
        return "out", "route"
    end
    if method ~= "disenchant" then
        if piece.locked == nil or piece.quest == nil or piece.kept == nil or piece.skipped == nil
            or piece.refundable == nil then
            return "out", "unread"
        end
        if piece.locked ~= false then return "out", "locked" end
        if piece.quest ~= false then return "out", "quest" end
        if piece.kept ~= false then return "out", "kept" end
        if piece.skipped ~= false then return "out", "skipped" end
        if piece.refundable ~= false then return "out", "refundable" end
        if piece.refusedThisSession then return "out", "refused" end
        if piece.count < batch then return "out", "short" end
        return "listed"
    end
    -- A fact that could not be read leaves the piece out.
    if piece.cosmetic == nil or piece.refundable == nil or piece.refusedByGame == nil
        or piece.bound == nil or piece.locked == nil or piece.quest == nil or piece.inSet == nil
        or piece.kept == nil or piece.skipped == nil or piece.tool == nil then
        return "out", "unread"
    end
    if piece.locked ~= false then return "out", "locked" end
    if piece.count ~= 1 then return "out", "count" end
    local class, subclass = piece.classId, piece.subclassId
    if (class ~= D.WEAPON and class ~= D.ARMOR) or type(subclass) ~= "number" then
        return "out", "class"
    end
    if piece.cosmetic ~= false then return "out", "cosmetic" end
    if (class == D.WEAPON and subclass == D.FISHING_POLE) or piece.tool ~= false then
        return "out", "tool"
    end
    local quality = piece.quality
    if quality ~= 2 and quality ~= 3 and quality ~= 4 then return "out", "quality" end
    if piece.quest ~= false then return "out", "quest" end
    if piece.inSet ~= false then return "out", "equipment_set" end
    if piece.kept ~= false then return "out", "kept" end
    if piece.skipped ~= false then return "out", "skipped" end
    if piece.refundable ~= false then return "out", "refundable" end
    if piece.refusedByGame ~= false or piece.refusedThisSession then return "out", "refused" end
    local reasons = heldReasons(piece, wornLevel)
    if #reasons == 0 then return "listed" end
    return "held", reasons
end

--- Whether a stack the rule left out still counts in the line at the foot of the page.
function D.candidate(piece)
    if type(piece) ~= "table" then return false end
    if piece.recipe then return true end
    local known = type(piece.known) == "table" and piece.known or {}
    if known.mill and piece.millable == true then return true end
    if known.prospect and piece.prospectable == true then return true end
    if not known.disenchant then return false end
    local class, quality = piece.classId, piece.quality
    return (class == D.WEAPON or class == D.ARMOR) and (quality == 2 or quality == 3 or quality == 4)
end

-- ── The client reads ────────────────────────────────────────────────────────

-- On WoW Forever `BBB:CanDisenchant` answers for Disenchant, so the page and the word on a stack
-- agree.
local function spellKnown(spellId)
    if spellId == 13262 and callable(BBB.CanDisenchant) then return BBB:CanDisenchant() == true end
    local book = rawget(_G, "C_SpellBook")
    if type(book) ~= "table" then return false end
    local inBook = rawget(book, "IsSpellInSpellBook")
    if callable(inBook) then
        local enum = rawget(_G, "Enum")
        local banks = type(enum) == "table" and rawget(enum, "SpellBookSpellBank") or nil
        local player = type(banks) == "table" and plain(rawget(banks, "Player")) or nil
        if player == nil then return false end
        local ok, raw = pcall(inBook, spellId, player, false)
        return ok and plain(raw) == true
    end
    local known = rawget(book, "IsSpellKnown")
    if not callable(known) then return false end
    local ok, raw = pcall(known, spellId)
    return ok and plain(raw) == true
end

local function locationAt(bag, slot)
    local api = rawget(_G, "ItemLocation")
    if type(api) ~= "table" then return nil end
    local create = rawget(api, "CreateFromBagAndSlot")
    if not callable(create) then return nil end
    -- A static method defined with a colon: the table goes in as `self`.
    local ok, location = pcall(create, api, bag, slot)
    if ok and type(location) == "table" then return location end
    return nil
end

local function guidAt(location)
    local read = fn("C_Item", "GetItemGUID")
    if read == nil or location == nil then return nil end
    local ok, raw = pcall(read, location)
    local guid = ok and plain(raw) or nil
    if type(guid) ~= "string" or guid == "" then return nil end
    return guid
end

-- No answer means false; a secret gives nil.
local function flag(raw)
    if rawequal(raw, nil) then return false end
    local value = plain(raw)
    if value == true or value == false then return value end
    return nil
end

-- Whether a refund is still open: nil when unread. A client with neither read has no refunds.
local function refundOpen(bag, slot, location)
    local read = fn("C_Container", "GetContainerItemPurchaseInfo")
    if read ~= nil then
        local ok, info, _, seconds = pcall(read, bag, slot, false)
        if not ok then return nil end
        if not rawequal(info, nil) then
            local struct = plain(info)
            if struct == nil then return nil end
            if type(struct) == "table" then seconds = struct.refundSeconds end
        end
        if not rawequal(seconds, nil) then
            local left = number(seconds)
            if left == nil then return nil end
            if left > 0 then return true end
        end
    end
    local can = fn("C_Item", "CanBeRefunded")
    if can ~= nil and location ~= nil then
        local ok, raw = pcall(can, location)
        if not ok then return nil end
        local answer = flag(raw)
        if answer ~= false then return answer end
    end
    return false
end

function D.refundOpen(bag, slot) return refundOpen(bag, slot, locationAt(bag, slot)) end

local function readApi()
    local containers = BBB.Containers
    if type(containers) ~= "table" or not callable(containers.readApi) then return nil end
    local ok, api = pcall(containers.readApi)
    if ok and type(api) == "table" then return api end
    return nil
end

local function cosmeticOf(itemId, classId, subclassId)
    if classId == D.ARMOR and subclassId == D.COSMETIC then return true end
    local read = fn("C_Item", "IsCosmeticItem")
    if read == nil then return false end
    local ok, raw = pcall(read, itemId)
    if not ok then return nil end
    return flag(raw)
end

-- The left text of every tooltip line, or nil when it cannot be read. The second return is true
-- while the client still loads the item. With `reader` "GetHyperlink", `bag` is an item link.
local function tooltipTexts(bag, slot, reader)
    local tips = rawget(_G, "C_TooltipInfo")
    local read = type(tips) == "table" and rawget(tips, reader or "GetBagItem") or nil
    if not callable(read) then return nil end
    local ok, raw = pcall(read, bag, slot)
    local data = ok and plain(raw) or nil
    if type(data) ~= "table" then return nil end
    local lines = plain(data.lines)
    if type(lines) ~= "table" or #lines == 0 then return nil end
    local loading = plain(rawget(_G, "RETRIEVING_ITEM_INFO"))
    local texts = {}
    for i = 1, #lines do
        local line = plain(lines[i])
        if type(line) ~= "table" then return nil end
        local text = line.leftText
        if not rawequal(text, nil) then
            text = plain(text)
            if type(text) ~= "string" then return nil end
            texts[#texts + 1] = text
        end
        if i == 1 and (type(text) ~= "string" or text == "" or text == loading) then
            return nil, type(text) == "string" and text == loading
        end
    end
    return texts
end

-- Compares with the client's own localized string; nil when either cannot be read.
local function hasLine(texts, global)
    local wanted = plain(rawget(_G, global))
    if texts == nil or type(wanted) ~= "string" or wanted == "" then return nil end
    for i = 1, #texts do
        if texts[i] == wanted then return true end
    end
    return false
end

--- Whether the item's tooltip says the game refuses to disenchant it. When unread, nil and
--- "loading", or "absent" on a client without that line or tooltip.
function D.linkRefused(link)
    local tips = rawget(_G, "C_TooltipInfo")
    if rawequal(rawget(_G, "ITEM_DISENCHANT_NOT_DISENCHANTABLE"), nil) or type(tips) ~= "table"
        or rawequal(rawget(tips, "GetHyperlink"), nil) then
        return nil, "absent"
    end
    local texts, loading = tooltipTexts(link, nil, "GetHyperlink")
    return hasLine(texts, "ITEM_DISENCHANT_NOT_DISENCHANTABLE"), loading and "loading" or nil
end

function D.slotRefused(bag, slot)
    if hasLine(tooltipTexts(bag, slot), "ITEM_DISENCHANT_NOT_DISENCHANTABLE") then return true end
    local guid = guidAt(locationAt(bag, slot))
    return guid ~= nil and D.state.refused[guid] == true
end

-- A skip may be stored under the version's key or the plain item id. nil when the skip list raised.
local function skippedOf(key, itemId)
    if not callable(BBB.LogisticsIgnored) then return false end
    local answer = false
    for _, candidate in pairs({ key = key, id = itemId and ("i:" .. itemId) or nil }) do
        local ok, skipped = pcall(BBB.LogisticsIgnored, BBB, candidate)
        if not ok then
            answer = nil
        elseif skipped == true then
            return true
        end
    end
    return answer
end

local function nameOf(link)
    if type(link) ~= "string" then return nil end
    local name = link:match("|h%[(.-)%]|h")
    if name == nil or name == "" then return nil end
    return name
end

local function ask(name, ...)
    local read = BBB[name]
    if not callable(read) then return nil end
    local ok, a, b = pcall(read, BBB, ...)
    if not ok then return nil end
    return a, b
end

--- What one walk of the bags reads once. `oldest` and `newest` hold the price dates behind each
--- view.
function D.newMemo(methods)
    local known, modern = {}, {}
    for _, entry in ipairs(methods or {}) do
        if entry.inputs then
            for id in pairs(entry.inputs) do modern[id] = true end
        else
            known[entry.method] = entry
        end
    end
    return { known = known, gear = BBB.BoundGear.newMemo(), materials = {}, oldest = {}, newest = {},
        recipes = methods, modern = modern, estimates = ask("RetailDestroyAvailable") == true }
end

-- Whether the character still needs the stack (nil when unread), and how many units of that item
-- are carried past the need.
function D.routeKept(bag, slot, memo)
    if memo.keep == nil then
        local ok, walk = true, nil
        if callable(BBB.LevelingKeptStacks) then ok, walk = pcall(BBB.LevelingKeptStacks, BBB) end
        local read = ok and type(walk) == "table" and type(walk.kept) == "table"
        memo.keep = read and walk or false
        -- `LevelingKeptStacks` answers nil when nothing is needed. An answer that cannot be read,
        -- or that names a need it could not read, leaves every stack unknown.
        memo.needUnread = not read and not (ok and rawequal(walk, nil)) or read and walk.unread == true
    end
    if memo.needUnread then return nil end
    local row = memo.keep and memo.keep.kept[bag]
    local id = type(row) == "table" and row[slot] or nil
    if id == nil then return false end
    local surplus = memo.keep.surplus
    return true, type(surplus) == "table" and surplus[id] or nil
end

--- nil for an empty slot. The second return reads the worn item level, for `D.judge`.
function D.piece(api, bag, slot, memo)
    memo = memo or D.newMemo(BBB:DestroyLocalMethods())
    local okRead, record = pcall(BBB.Containers.readSlot, api, bag, slot)
    if not okRead then
        return { raised = true, bag = bag, slot = slot, known = memo.known }, memo.gear.wornLevel
    end
    if record == nil then return nil end
    local piece, wornLevel = BBB.BoundGear.piece(record, memo.gear)
    piece.bag, piece.slot, piece.known = bag, slot, memo.known
    -- `BoundGear.lua` reads a missing bound flag as unbound; here it must stay unread.
    piece.bound = flag(record.bound)
    if rawequal(record.bound, nil) then piece.bound = nil end
    piece.link = plain(record.link)
    if type(piece.link) ~= "string" then piece.link = nil end
    piece.key = plain(record.key)
    piece.itemId = number(record.itemId)
    piece.count = number(record.count)
    piece.locked = flag(record.locked)
    piece.playerHeld = BBB.Containers.playerHeld(bag, slot)
    piece.route, piece.spare = D.routeKept(bag, slot, memo)
    piece.name = nameOf(piece.link)
    local location = locationAt(bag, slot)
    piece.guid = guidAt(location)
    piece.cosmetic = cosmeticOf(piece.itemId, piece.classId, piece.subclassId)
    piece.refundable = refundOpen(bag, slot, location)
    local texts = tooltipTexts(bag, slot)
    piece.refusedByGame = hasLine(texts, "ITEM_DISENCHANT_NOT_DISENCHANTABLE")
    -- Items the game's own data keeps out of Disenchant, crafted wands among them (WoW Forever).
    local never = BBB.NoDisenchant
    if type(never) == "table" and never[piece.itemId or 0] then piece.refusedByGame = true end
    piece.millable = hasLine(texts, "ITEM_MILLABLE")
    piece.prospectable = hasLine(texts, "ITEM_PROSPECTABLE")
    if piece.classId ~= D.WEAPON and piece.classId ~= D.ARMOR then
        local unread = memo.recipes and memo.recipes.unread
        if memo.modern[piece.itemId] then
            piece.recipe = ask("RetailDestroyRecipe", piece, memo.recipes)
            piece.recipeUnread = piece.recipe == nil
        elseif unread and (unread == true or unread[piece.itemId]) then
            -- An unread recipe cannot fall back to the tooltip's five.
            piece.recipeUnread = true
        end
    end
    piece.skipped = skippedOf(piece.key, piece.itemId)
    local guid = piece.guid
    piece.refusedThisSession = guid ~= nil and D.state.refused[guid] == true
    return piece, wornLevel
end

-- ── What each way brings ────────────────────────────────────────────────────

--- Only WoW Forever ships tables of what a piece disenchants into.
function D.yields() return callable(BBB.DisenchantFigures) end

-- Returns the vendor figure, the auction figure after the cut (min buyout, else market value), its
-- quote, and "market" when the second one was used.
local function sale(itemId, link, count)
    local vendor, figures = ask("StackSaleFigures", itemId, link, count)
    if type(figures) ~= "table" then return vendor end
    if figures.buyoutNet ~= nil then return vendor, figures.buyoutNet, figures.quote end
    return vendor, figures.marketNet, figures.quote, "market"
end

-- Only an exact, still priced sample belongs beside this recipe. Its average never proves
-- that an item is worth breaking down or that the bags can hold every possible outcome.
local function estimate(row, memo)
    if not memo.estimates then return end
    local recipes = memo.recipes
    if memo.checking then recipes = nil end
    local measured = ask("RetailDestroyFigures", row, recipes)
    if type(measured) ~= "table" or measured.spellId ~= row.spellId
        or measured.inputQuantity ~= row.minStack then return end
    local now = ask("ServerNow")
    if not now or not measured.expiresAt or now >= measured.expiresAt then return end
    -- Prices can have more significant digits than tostring keeps. Preserve them all.
    local key = { ("%.0f"):format(measured.net), measured.cost and ("%.0f"):format(measured.cost) or "-",
        measured.variant or "-", measured.grade, measured.skillLineId, measured.skill, measured.toolId,
        measured.playerLevel, measured.expansion, measured.casts, measured.generated, measured.oldest,
        measured.newest, measured.expiresAt, measured.oldestSource, measured.newestSource }
    for _, part in ipairs(measured.materials) do
        key[#key + 1] = table.concat({ part.id, part.grade, part.hits, part.units }, ":")
    end
    row.estimateKey = table.concat(key, ",")
    row.estimate = measured
end

-- All figures compare the same units, after the auction cut.
local function weigh(row)
    if row.method ~= "disenchant" then
        local vendor, auction = sale(row.itemId, row.link, row.batch or row.count)
        row.vendor = type(vendor) == "number" and vendor > 0 and vendor or nil
        row.auction = row.bound == false and auction or nil
        local word = ask("StackSellAdvice", row.itemId, row.bag, row.slot)
        row.best = (word == "auction" or word == "vendor") and word or nil
        return
    end
    local out = ask("GearOutlets", row.itemId, row.link, row.bag, row.slot) or {}
    row.vendor, row.auction, row.disenchant = out.vendor, out.auction, out.disenchant
    row.best, row.why = out.best, out.why
    -- StackSaleFigures applies Retail's exact variant check.
    if row.auction == nil and row.bound == false and not D.yields()
        and ask("SlotNeverListable", row.bag, row.slot, row.itemId, false, {}) ~= true then
        row.auction = select(2, sale(row.itemId, row.link, row.count))
    end
    local made, loading = ask("DisenchantFigures", row.itemId, row.link)
    made = type(made) == "table" and made or nil
    row.loading = loading == true or nil
    row.unpriced = made ~= nil and made.net == nil or nil
    row.parts = made and made.parts
end

-- "best": its materials are the best way. "unpriced": they beat a vendor, but the piece has no
-- auction price. "rest": everything else, which the page never marks by itself.
local function groupOf(row)
    if row.gain == nil or row.gain <= 0 or row.why ~= nil then return "rest" end
    if row.best == "disenchant" then return "best" end
    if row.best == nil and row.bound == false and row.auction == nil then return "unpriced" end
    return "rest"
end

local PLACE = { best = 1, unpriced = 2, rest = 3 }

local function before(a, b)
    if a.group ~= b.group then return PLACE[a.group] < PLACE[b.group] end
    if a.gain ~= b.gain then
        if a.gain == nil or b.gain == nil then return b.gain == nil end
        return a.gain > b.gain
    end
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

local WAYS = { "disenchant", "auction", "vendor" }

-- The one way a held-back row shows. Never advises breaking a rare or an epic, nor any way out for
-- a piece that may be better than the worn one. Returns nil, true when a missing price leaves the
-- answer open.
local function wayOf(row)
    if row.why == "upgrade" or row.why == "unread" then return nil end
    for _, reason in ipairs(row.reasons) do
        if reason == "worn" then return nil end
    end
    if row.best ~= nil then return row[row.best] ~= nil and row.best or nil end
    local breaks = row.quality == 2
    if row.loading or (not breaks and row.why == "disenchant") then return nil end
    if (row.bound == false and row.auction == nil) or (breaks and row.unpriced) then return nil, true end
    local most = nil
    for _, way in ipairs(WAYS) do
        if row[way] ~= nil and (most == nil or row[way] > row[most]) then most = way end
    end
    if most == "disenchant" and not breaks then return nil end
    return most
end

-- A price with no readable date counts as older than any.
local function date(memo, view, quote, basis)
    local at = tonumber((ask("QuoteFigureStamp", quote, basis))) or 0
    local oldest, newest = memo.oldest[view], memo.newest[view]
    if oldest == nil or at < oldest.at then memo.oldest[view] = { at = at, quote = quote, basis = basis } end
    if newest == nil or at > newest.at then memo.newest[view] = { at = at, quote = quote, basis = basis } end
end

local function dateRow(memo, view, row)
    if row.estimate then
        local measured = row.estimate
        date(memo, view, { asOf = measured.oldest, source = measured.oldestSource })
        date(memo, view, { asOf = measured.newest, source = measured.newestSource })
        memo.expiresAt = math.min(memo.expiresAt or measured.expiresAt, measured.expiresAt)
    end
    local auction, disenchant = row.auction ~= nil, row.disenchant ~= nil
    if view == "held" then auction, disenchant = row.way == "auction", row.way == "disenchant" end
    if auction then
        local _, _, quote, basis = sale(row.itemId, row.link, row.batch or row.count)
        date(memo, view, quote, basis)
    end
    if not disenchant then return end
    for _, part in ipairs(row.parts or {}) do
        local material = memo.materials[part.itemId]
        if material == nil then
            material = {}
            _, _, material.quote, material.basis = sale(part.itemId, nil, 1)
            memo.materials[part.itemId] = material
        end
        date(memo, view, material.quote, material.basis)
    end
end

local function rowOf(piece, verdict, reasons, memo)
    local method = methodOf(piece)
    local entry = piece.recipe or memo.known[method] or {}
    local row = {
        guid = piece.guid, bag = piece.bag, slot = piece.slot, link = piece.link, key = piece.key,
        itemId = piece.itemId, name = piece.name, count = piece.count, quality = piece.quality,
        bound = piece.bound, method = method, spellId = entry.spellId, minStack = entry.minStack,
        reasons = reasons, recipe = piece.recipe and (entry.name or true),
        batch = method ~= "disenchant" and next(memo.modern) and entry.minStack or nil,
    }
    weigh(row)
    estimate(row, memo)
    if verdict == "held" then
        row.way, row.noPrice = wayOf(row)
    else
        if row.disenchant ~= nil then
            row.gain = row.disenchant - math.max(row.vendor or 0, row.auction or 0)
        end
        row.group = groupOf(row)
    end
    dateRow(memo, verdict, row)
    return row
end

-- ── Room for what a cast gives ──────────────────────────────────────────────

local function stackSize(itemId)
    local read, size = fn("C_Item", "GetItemMaxStackSizeByID"), nil
    if read ~= nil then
        local ok, raw = pcall(read, itemId)
        size = ok and number(raw) or nil
    end
    if size ~= nil then return size end
    local info = fn("C_Item", "GetItemInfo")
    if info == nil then return nil end
    local ok, _, _, _, _, _, _, _, raw = pcall(info, itemId)
    return ok and number(raw) or nil
end

-- By item id, the room in the one carried stack with the most, not the sum.
function D.stackRoom(api, parts)
    local sizes, room = {}, {}
    for _, part in ipairs(parts) do sizes[part.itemId] = stackSize(part.itemId) end
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag, BBB.DESTROY_MAX_SLOTS_SCANNED) do
            local held = BBB.Containers.readSlot(api, bag, slot)
            local size = held ~= nil and sizes[held.itemId] or nil
            if size ~= nil and held.locked == false then
                room[held.itemId] = math.max(room[held.itemId] or 0, size - held.count)
            end
        end
    end
    return room
end

-- Retail names no materials, so there a free slot in a bag that takes Strange Dust is asked for.
function D.room(row)
    local api, free, takes = readApi(), fn("C_Container", "GetContainerNumFreeSlots"),
        BBB.MoveBagTakes
    if api == nil or free == nil or not callable(takes) then return false end
    local parts = type(row.parts) == "table" and #row.parts > 0 and row.parts
        or { { itemId = D.DUST, max = math.huge } }
    local open, room = {}, nil
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        if (number((free(bag))) or 0) > 0 then open[#open + 1] = bag end
    end
    for _, part in ipairs(parts) do
        local placed = false
        for _, bag in ipairs(open) do placed = placed or takes(bag, part.itemId) end
        if not placed then
            room = room or D.stackRoom(api, parts)
            if (room[part.itemId] or 0) < part.max then return false end
        end
    end
    return true
end

--- The piece leaves the bags only once the loot window of its cast is shut, so its own slot does
--- not count as room. A window shut over loot that fits nowhere loses the piece and the loot.
function BBB:DestroyLocalRoom(row)
    if type(row) ~= "table" then return false end
    local ok, room = pcall(D.room, row)
    return ok and room == true
end

-- ── The page's reads ────────────────────────────────────────────────────────

-- True on any yes, false only when every answer is a plain no, else nil. A wrong no would hide the
-- page from an enchanter; a wrong yes costs one cast the game refuses.
function D.enchanter()
    local state, any = ask("DisenchantKnownState"), nil
    local read = fn("C_SpellBook", "ContainsAnyDisenchantSpell")
    if read ~= nil then
        local ok, raw = pcall(read)
        if ok then any = plain(raw) end
    end
    local me = (ask("OwnCharacters") or {})[1]
    local skills = type(me) == "table" and me.self == true and me.skills or nil
    if state == "known" or any == true or (skills ~= nil and skills[D.ENCHANTING] ~= nil) then return true end
    if state == "unlearned" and any == false and skills ~= nil then return false end
    return nil
end

function BBB:DestroyLocalMethods()
    local out = {}
    if BBB.DESTROY_LOCAL_ENABLED ~= true then return out end
    local on = BBB.DESTROY_LOCAL_METHODS
    if type(on) ~= "table" then return out end
    for _, entry in ipairs(D.METHODS) do
        if on[entry.method] == true and spellKnown(entry.spellId) then
            out[#out + 1] = { method = entry.method, spellId = entry.spellId, minStack = entry.minStack }
        end
    end
    if callable(BBB.RetailDestroyRecipes) and (on.mill == true or on.prospect == true) then
        local recipes = ask("RetailDestroyRecipes", true)
        if type(recipes) == "table" then
            out.unread = recipes.unread
            for _, entry in ipairs(recipes) do
                if (entry.method == "mill" or entry.method == "prospect") and on[entry.method] == true then
                    out[#out + 1] = entry
                end
            end
        else
            out.unread = true
        end
    end
    return out
end

-- ── Who the page is for (WoW Forever) ───────────────────────────────────────

function BBB:DestroyWhoCan()
    for _, character in ipairs(ask("OwnCharacters") or {}) do
        if not character.self and character.canDisenchant == true and type(character.name) == "string" then
            return character.name
        end
    end
    return nil
end

function BBB:DestroyPageWanted()
    if not D.yields() or D.enchanter() ~= false then return true end
    if self:DestroyWhoCan() ~= nil then return true end
    return #(ask("LogisticsRows", "destroy") or {}) > 0
end


--- `flown`, a row of an earlier reading, is the piece a cast is breaking down now: it keeps its row
--- while the bags hold it, whatever the client says of it meanwhile. `out` counts only stacks that
--- `D.candidate` accepts. `age` words the oldest price behind each view, and `ages` is true where
--- that view also has newer ones.
function BBB:DestroyLocalRows(flown)
    local result = { loading = false, listed = {}, held = {}, out = {}, short = {}, age = {}, ages = {} }
    result.priced = ask("HasPrices") ~= false
    result.methods = self:DestroyLocalMethods()
    if #result.methods == 0 then return result end
    local api = readApi()
    if api == nil then
        result.loading = true
        return result
    end
    local memo = D.newMemo(result.methods)
    if flown and flown.estimate then
        -- Keep the pending row's place, but never retain its estimate through a withdrawal.
        local pending = {}
        for key, value in pairs(flown) do pending[key] = value end
        pending.estimate, pending.estimateKey = nil, nil
        flown = pending
    end
    local ceiling = BBB.DESTROY_MAX_SLOTS_SCANNED
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag, ceiling) do
            local ok, piece, wornLevel = pcall(D.piece, api, bag, slot, memo)
            if ok and piece ~= nil and flown ~= nil and (piece.guid == flown.guid
                or (piece.guid == nil and bag == flown.bag and slot == flown.slot)) then
                local view = flown.reasons ~= nil and "held" or "listed"
                dateRow(memo, view, flown)
                result[view][#result[view] + 1] = flown
            elseif ok and piece ~= nil then
                local verdict, why = D.judge(piece, wornLevel)
                if verdict ~= "out" then
                    result[verdict][#result[verdict] + 1] = rowOf(piece, verdict, why, memo)
                elseif D.candidate(piece) then
                    result.out[why] = (result.out[why] or 0) + 1
                    if why == "short" then
                        local n = batchOf(piece, methodOf(piece))
                        result.short[n] = (result.short[n] or 0) + 1
                    end
                end
            end
        end
    end
    result.expiresAt = memo.expiresAt
    table.sort(result.listed, before)
    for view, oldest in pairs(memo.oldest) do
        local newest = memo.newest[view]
        result.age[view] = ask("PriceAgeText", oldest.quote, oldest.basis, true, true)
        result.ages[view] = ask("PriceAgeText", newest.quote, newest.basis, true, true) ~= result.age[view]
    end
    return result
end

function BBB:DestroyLocalNoteRefused(guid)
    guid = plain(guid)
    if type(guid) ~= "string" or guid == "" then return false end
    local state = D.state
    if state.refused[guid] then return true end
    if state.refusedCount >= D.MAX_GUIDS then return false end
    state.refused[guid] = true
    state.refusedCount = state.refusedCount + 1
    ask("RequestBagMarks")
    return true
end

local function sameReasons(was, now)
    return table.concat(was or {}, ",") == table.concat(now or {}, ",")
end

--- The last check inside the click: reads the stack, the rule, the figures and the bag room again,
--- and any change stops the press. Returns the fresh row, or nil, the word that stops it and `{
--- field, was, now }`.
function BBB:DestroyLocalCheck(target)
    if type(target) ~= "table" then return nil, "no_target" end
    local methods = self:DestroyLocalMethods()
    local entry = nil
    for _, known in ipairs(methods) do
        if known.method == target.method and known.spellId == target.spellId then entry = known end
    end
    if entry == nil then return nil, "spell_unknown", { field = "spell", was = target.method } end
    local api = readApi()
    if api == nil then return nil, "identity_unreadable", { field = "slot" } end
    local memo = D.newMemo(methods)
    memo.checking = true
    local ok, piece, wornLevel = pcall(D.piece, api, target.bag, target.slot, memo)
    if not ok or (piece ~= nil and piece.raised) then
        return nil, "identity_unreadable", { field = "slot" }
    end
    if piece == nil then return nil, "item_absent", { field = "slot", was = target.link } end
    if piece.link ~= target.link then
        return nil, "slot_changed", { field = "link", was = target.link, now = piece.link }
    end
    if piece.count ~= target.count then
        return nil, "count_changed", { field = "count", was = target.count, now = piece.count }
    end
    if piece.locked ~= false then return nil, "locked", { field = "locked" } end
    if piece.guid == nil then return nil, "identity_unreadable", { field = "guid" } end
    if piece.guid ~= target.guid then
        return nil, "slot_changed", { field = "guid", was = target.guid, now = piece.guid }
    end
    if piece.playerHeld then return nil, "player_locked" end
    local verdict, why = D.judge(piece, wornLevel)
    local shown = target.reasons ~= nil and "held" or "listed"
    if verdict ~= shown or methodOf(piece) ~= target.method or not sameReasons(target.reasons, why) then
        local reason = type(why) == "table" and why[1] or why
        return nil, "left_out", { field = "rule", reason = reason }
    end
    local fresh = rowOf(piece, verdict, why, memo)
    if fresh.spellId ~= target.spellId or fresh.minStack ~= target.minStack
        or fresh.batch ~= target.batch or fresh.recipe ~= target.recipe then
        return nil, "left_out", { field = "recipe" }
    end
    if target.estimateKey ~= fresh.estimateKey then
        return nil, "price_changed", { field = "estimate" }
    end
    for _, way in ipairs(WAYS) do
        if target[way] ~= fresh[way] then
            return nil, "price_changed", { field = way, was = target[way], now = fresh[way] }
        end
    end
    if target.best ~= fresh.best or target.why ~= fresh.why then
        return nil, "price_changed", { field = "best" }
    end
    if not self:DestroyLocalRoom(fresh) then return nil, "bags_full", { field = "room" } end
    fresh.shownAt = target.shownAt
    return fresh
end

-- A character that learns the spell gets the page's row at once.
if D.yields() and callable(rawget(_G, "CreateFrame")) then
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if ok and type(frame) == "table" then
        pcall(frame.SetScript, frame, "OnEvent", function()
            local ui = BBB.UI
            if type(ui) == "table" and callable(ui.SectionRowArrived) then pcall(ui.SectionRowArrived, "destroy") end
        end)
        pcall(frame.RegisterEvent, frame, "SPELLS_CHANGED")
        pcall(frame.RegisterEvent, frame, "SKILL_LINES_CHANGED")
    end
end
