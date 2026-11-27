-- DestroyLocal.lua — the Destroy page's own list on Retail and WoW Forever: the carried
-- stacks this character can break down, the ones it holds back for the player's own add,
-- how many it leaves out and why, and what each stack brings at auction. Retail and WoW
-- Forever only: `_Mainline.toc` alone lists this file.
--
-- It moves nothing and saves nothing: Keep is Bag space's kept list, and an add is one
-- stack's GUID held in memory until that stack leaves the bags. It reads prices only
-- through BBB:StackSaleFigures. A read this file makes that is absent, raises, answers a
-- secret or names an item the client has not loaded leaves the piece out; BoundGear.lua's
-- facts keep their own meaning, where nil is each line's no.

local _, BBB = ...

if BBB.DESTROY_LOCAL_ENABLED == nil then BBB.DESTROY_LOCAL_ENABLED = true end
if BBB.DESTROY_LOCAL_METHODS == nil then
    BBB.DESTROY_LOCAL_METHODS = { disenchant = true, mill = true, prospect = true }
end

local D = {}
BBB.DestroyLocal = D

-- Why a piece is held back for the player's own add, in the order the page names them.
BBB.DESTROY_LOCAL_HELD = { "rare", "epic", "trinket", "use", "equip", "enchant", "item_set", "worn" }
-- Why a stack is left out.
BBB.DESTROY_LOCAL_OUT = { "player_locked", "unread", "locked", "quest", "equipment_set", "kept", "skipped", "tool",
    "cosmetic", "refundable", "refused", "short", "class", "quality", "count", "route" }

-- Each method, the spell that does it and the least stack it takes.
D.METHODS = {
    { method = "disenchant", spellId = 13262, minStack = 1 },
    { method = "prospect", spellId = 31252, minStack = 5 },
    { method = "mill", spellId = 51005, minStack = 5 },
}

D.WEAPON, D.ARMOR, D.FISHING_POLE, D.COSMETIC = 2, 4, 20, 5
-- How many stacks this session holds by GUID, added or refused.
D.MAX_GUIDS = 200

-- The session's own: the GUIDs the player added, the ones the game refused, and the ones
-- the last walk held back, which alone an add may name.
D.state = { added = {}, addedCount = 0, refused = {}, refusedCount = 0, held = {} }

local function callable(value) return type(value) == "function" end

local function plain(value) return BBB.PlainValue(value) end

-- A client answer as a finite number, or nil.
local function number(raw)
    local value = plain(raw)
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
        return nil
    end
    return value
end

local function fn(namespace, member, global)
    local ns = namespace and rawget(_G, namespace)
    if type(ns) == "table" then
        local found = rawget(ns, member)
        if callable(found) then return found end
    end
    local found = global and rawget(_G, global)
    if callable(found) then return found end
    return nil
end

-- ── The rule ────────────────────────────────────────────────────────────────

-- Whether a bound piece stands under the level worn in every slot it could go in.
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

-- Every line that holds a piece of gear back, in the page's order.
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

-- The method that would break this piece down, of those `piece.known` holds.
local function methodOf(piece)
    local known = type(piece.known) == "table" and piece.known or {}
    if known.mill and piece.millable == true then return "mill" end
    if known.prospect and piece.prospectable == true then return "prospect" end
    if known.disenchant then return "disenchant" end
    return nil
end

local function identityUnread(piece)
    return type(piece.link) ~= "string" or type(piece.guid) ~= "string"
        or type(piece.count) ~= "number" or type(piece.itemId) ~= "number"
end

--- The rule, pure: "listed"; "held" and every reason that holds the piece back; or "out" and
--- the first line that left it out. A held piece the player added this session
--- (`piece.added`) is listed, with its reasons. `piece` is BBB.DestroyLocal.piece's.
function D.judge(piece, wornLevel)
    if type(piece) ~= "table" or piece.raised then return "out", "unread" end
    if piece.playerHeld then return "out", "player_locked" end
    local method = methodOf(piece)
    if method == nil then return "out", "class" end
    if identityUnread(piece) then return "out", "unread" end
    if piece.route then return "out", "route" end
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
        if piece.count < 5 then return "out", "short" end
        return "listed"
    end
    -- A fact no read gave is a doubt, never a line's own word.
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
    if piece.added == true then return "listed", reasons end
    return "held", reasons
end

--- Whether a stack the rule left out still counts in the page's foot: gear of a quality the
--- page breaks down, or a stack the game calls millable or prospectable for a method known.
function D.candidate(piece)
    if type(piece) ~= "table" then return false end
    local known = type(piece.known) == "table" and piece.known or {}
    if known.mill and piece.millable == true then return true end
    if known.prospect and piece.prospectable == true then return true end
    if not known.disenchant then return false end
    local class, quality = piece.classId, piece.quality
    return (class == D.WEAPON or class == D.ARMOR) and (quality == 2 or quality == 3 or quality == 4)
end

-- ── The client reads ────────────────────────────────────────────────────────

-- Whether the spellbook holds `spellId` for the player: its own answer, never the globals.
local function spellKnown(spellId)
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

-- True, false, or nil where a read raised or answered a secret.
local function flag(raw)
    if rawequal(raw, nil) then return false end
    local value = plain(raw)
    if value == true or value == false then return value end
    return nil
end

-- Whether a refund is still open for the stack: nil where a read raised or answered a
-- secret; a client with neither read has no refunds.
local function refundOpen(bag, slot, location)
    local read = fn("C_Container", "GetContainerItemPurchaseInfo", "GetContainerItemPurchaseInfo")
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

-- Whether the item is cosmetic armor: nil where the client's read raised or answered a
-- secret.
local function cosmeticOf(itemId, classId, subclassId)
    if classId == D.ARMOR and subclassId == D.COSMETIC then return true end
    local read = fn("C_Item", "IsCosmeticItem")
    if read == nil then return false end
    local ok, raw = pcall(read, itemId)
    if not ok then return nil end
    return flag(raw)
end

-- The left text of every line of the slot's own tooltip data, or nil where the data is
-- absent, raises, answers a secret, is empty or has not loaded.
local function tooltipTexts(bag, slot)
    local tips = rawget(_G, "C_TooltipInfo")
    local read = type(tips) == "table" and rawget(tips, "GetBagItem") or nil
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
        if i == 1 and (type(text) ~= "string" or text == "" or text == loading) then return nil end
    end
    return texts
end

-- Whether `texts` holds a line that is the client's own string `global`, or nil where
-- either cannot be read.
local function hasLine(texts, global)
    local wanted = plain(rawget(_G, global))
    if texts == nil or type(wanted) ~= "string" or wanted == "" then return nil end
    for i = 1, #texts do
        if texts[i] == wanted then return true end
    end
    return false
end

-- Skipped in every task by the item key, or by the item id where no key names the version:
-- true, false, or nil where the skip list raised.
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

--- One walk's memo: the methods known, BoundGear.lua's own memo and the figures read.
function D.newMemo(methods)
    local known = {}
    for _, entry in ipairs(methods or {}) do known[entry.method] = entry end
    return { known = known, gear = BBB.BoundGear.newMemo(), figures = {} }
end

-- Whether a held leveling route keeps the stack (Leveling.lua, WoW Forever), read once a walk.
function D.routeKept(bag, slot, memo)
    if memo.keep == nil then
        local ok, walk = false, nil
        if callable(BBB.LevelingKeptStacks) then ok, walk = pcall(BBB.LevelingKeptStacks, BBB) end
        memo.keep = ok and type(walk) == "table" and type(walk.kept) == "table" and walk or false
    end
    local row = memo.keep and memo.keep.kept[bag]
    return type(row) == "table" and row[slot] ~= nil
end

--- The facts the rule judges for one carried slot, or nil for an empty slot; and the worn
--- read to judge it with.
function D.piece(api, bag, slot, memo)
    memo = memo or D.newMemo(BBB:DestroyLocalMethods())
    local okRead, record = pcall(BBB.Containers.readSlot, api, bag, slot)
    if not okRead then
        return { raised = true, bag = bag, slot = slot, known = memo.known }, memo.gear.wornLevel
    end
    if record == nil then return nil end
    local piece, wornLevel = BBB.BoundGear.piece(record, memo.gear)
    piece.bag, piece.slot, piece.known = bag, slot, memo.known
    -- The bound flag as the client gave it: an unread one is a doubt here, not unbound.
    piece.bound = flag(record.bound)
    if rawequal(record.bound, nil) then piece.bound = nil end
    piece.link = plain(record.link)
    if type(piece.link) ~= "string" then piece.link = nil end
    piece.key = plain(record.key)
    piece.itemId = number(record.itemId)
    piece.count = number(record.count)
    piece.locked = flag(record.locked)
    piece.playerHeld = BBB.Containers.playerHeld(bag, slot)
    piece.route = D.routeKept(bag, slot, memo)
    piece.name = nameOf(piece.link)
    local location = locationAt(bag, slot)
    piece.guid = guidAt(location)
    piece.cosmetic = cosmeticOf(piece.itemId, piece.classId, piece.subclassId)
    piece.refundable = refundOpen(bag, slot, location)
    local texts = tooltipTexts(bag, slot)
    piece.refusedByGame = hasLine(texts, "ITEM_DISENCHANT_NOT_DISENCHANTABLE")
    piece.millable = hasLine(texts, "ITEM_MILLABLE")
    piece.prospectable = hasLine(texts, "ITEM_PROSPECTABLE")
    piece.skipped = skippedOf(piece.key, piece.itemId)
    local guid = piece.guid
    piece.refusedThisSession = guid ~= nil and D.state.refused[guid] == true
    piece.added = guid ~= nil and D.state.added[guid] == true
    return piece, wornLevel
end

-- What the stack brings at auction after the cut, with its source and age, or nil: the
-- min buyout's net where there is one, else the market value's.
local function figureOf(piece, memo)
    if piece.bound ~= false or BBB.IN_GAME_PRICE_DELIVERY_ENABLED == false
        or not callable(BBB.StackSaleFigures) then
        return nil
    end
    local key = tostring(piece.link or piece.itemId) .. "#" .. tostring(piece.count)
    local held = memo.figures[key]
    if held ~= nil then return held or nil end
    local figure = nil
    local ok, _, figures = pcall(BBB.StackSaleFigures, BBB, piece.itemId, piece.link, piece.count)
    -- A WoW Forever version is priced by its own delivered row alone, never its siblings'.
    if ok and type(figures) == "table" and figures.exact ~= true
        and BBB.Containers.PriceVariantOf(piece.link) ~= nil then
        figures = nil
    end
    if ok and type(figures) == "table" then
        local copper, basis = tonumber(figures.buyoutNet), nil
        if copper == nil then copper, basis = tonumber(figures.marketNet), "market" end
        if copper ~= nil and copper > 0 then
            local okAge, age = pcall(BBB.PriceAgeText, BBB, figures.quote, basis, true, true)
            local okText, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
            if okAge and type(age) == "string" and age ~= "" and okText
                and type(text) == "string" and text ~= "" then
                figure = { copper = copper, text = text, age = age, basis = basis or "buyout" }
            end
        end
    end
    memo.figures[key] = figure or false
    return figure
end

local function rowOf(piece, verdict, reasons, memo)
    local method = methodOf(piece)
    local entry = memo.known[method] or {}
    return {
        guid = piece.guid, bag = piece.bag, slot = piece.slot, link = piece.link, key = piece.key,
        itemId = piece.itemId, name = piece.name, count = piece.count, quality = piece.quality,
        bound = piece.bound, method = method, spellId = entry.spellId, minStack = entry.minStack,
        added = verdict == "listed" and piece.added == true and reasons ~= nil or nil,
        reasons = reasons, figure = figureOf(piece, memo),
    }
end

-- ── The page's reads ────────────────────────────────────────────────────────

--- The methods this character can use now, in the page's order: `{ method, spellId,
--- minStack }` for each the switches allow and the spellbook holds.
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
    return out
end

--- Whether this character can break anything down at all.
function BBB:DestroyLocalActive()
    return #self:DestroyLocalMethods() > 0
end

local function readApi()
    local containers = BBB.Containers
    if type(containers) ~= "table" or not callable(containers.readApi) then return nil end
    local ok, api = pcall(containers.readApi)
    if ok and type(api) == "table" then return api end
    return nil
end

--- The list as the bags hold it now: `{ loading, methods, listed = { row }, held = { row },
--- out = { [reason] = n } }`, rows in bag then slot order. A row is `{ guid, bag, slot, link,
--- key, itemId, name, count, quality, bound, method, spellId, minStack, added, reasons,
--- figure = { copper, text, age, basis } }`. `out` counts only the stacks the page could
--- break down by their kind and quality. `loading` while the client has no container read.
function BBB:DestroyLocalRows()
    local result = { loading = false, listed = {}, held = {}, out = {} }
    result.methods = self:DestroyLocalMethods()
    if #result.methods == 0 then return result end
    local api = readApi()
    if api == nil then
        result.loading = true
        return result
    end
    local memo = D.newMemo(result.methods)
    local seen, held = {}, {}
    local ceiling = BBB.DESTROY_MAX_SLOTS_SCANNED
    for _, bag in ipairs(BBB.Containers.carriedBags()) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag, ceiling) do
            local ok, piece, wornLevel = pcall(D.piece, api, bag, slot, memo)
            if ok and piece ~= nil then
                if piece.guid ~= nil then seen[piece.guid] = true end
                local verdict, why = D.judge(piece, wornLevel)
                if verdict == "listed" then
                    result.listed[#result.listed + 1] = rowOf(piece, verdict, why, memo)
                elseif verdict == "held" then
                    held[piece.guid] = true
                    result.held[#result.held + 1] = rowOf(piece, verdict, why, memo)
                elseif D.candidate(piece) then
                    result.out[why] = (result.out[why] or 0) + 1
                end
            end
        end
    end
    -- An add lasts while its stack stays in the bags.
    local state = D.state
    for guid in pairs(state.added) do
        if not seen[guid] then
            state.added[guid] = nil
            state.addedCount = state.addedCount - 1
        end
    end
    state.held = held
    return result
end

--- List one held-back stack, by its GUID, until it leaves the bags or the session ends.
--- Only a stack the last walk held back can be added. Answers true or false.
function BBB:DestroyLocalAdd(guid)
    guid = plain(guid)
    if type(guid) ~= "string" or guid == "" then return false end
    local state = D.state
    if state.added[guid] then return true end
    if not state.held[guid] or state.addedCount >= D.MAX_GUIDS then return false end
    state.added[guid] = true
    state.addedCount = state.addedCount + 1
    return true
end

--- The game refused to break this stack down: it leaves the list for the session.
function BBB:DestroyLocalNoteRefused(guid)
    guid = plain(guid)
    if type(guid) ~= "string" or guid == "" then return false end
    local state = D.state
    if state.refused[guid] then return true end
    if state.refusedCount >= D.MAX_GUIDS then return false end
    state.refused[guid] = true
    state.refusedCount = state.refusedCount + 1
    return true
end

--- The click's final live revalidation, reads only: `target` (a row) re-read in the world
--- as it stands. Answers the row as it reads now, or nil, the word that stops the press and
--- the difference `{ field, was, now }` (`reason` for a rule that no longer lists it).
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
    local ok, piece, wornLevel = pcall(D.piece, api, target.bag, target.slot, memo)
    if not ok or (piece ~= nil and piece.raised) then
        return nil, "identity_unreadable", { field = "slot" }
    end
    if piece == nil then return nil, "item_absent", { field = "slot", was = target.link } end
    if piece.link ~= target.link then
        return nil, "slot_changed", { field = "link", was = target.link, now = piece.link }
    end
    if piece.key ~= target.key then
        return nil, "slot_changed", { field = "key", was = target.key, now = piece.key }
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
    if verdict ~= "listed" or methodOf(piece) ~= target.method then
        local reason = type(why) == "table" and why[1] or why
        return nil, "left_out", { field = "rule", reason = reason }
    end
    local fresh = rowOf(piece, verdict, why, memo)
    local was = type(target.figure) == "table" and target.figure.copper or nil
    local now = fresh.figure and fresh.figure.copper or nil
    if was ~= now then
        return nil, "price_changed", { field = "price", was = was, now = now }
    end
    fresh.shownAt = target.shownAt
    return fresh
end
