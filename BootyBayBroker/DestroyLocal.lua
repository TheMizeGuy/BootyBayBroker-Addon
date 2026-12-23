-- DestroyLocal.lua — the own list of the Destroy page, which WoW Forever calls Disenchant: the
-- carried stacks this character can break down, the ones it holds back for the player's own
-- pick, how many it leaves out and why, and what each brings at a vendor, at auction and, on
-- WoW Forever, disenchanted. Retail and WoW Forever only: `_Mainline.toc` alone lists this file.
--
-- It moves nothing and saves nothing: Keep is Bag space's kept list. What a piece brings and
-- which way is best are BBB:GearOutlets' to say, and BBB:StackSaleFigures' for a stack to mill
-- or prospect; this file orders by them and dates them. A read this file makes that is absent,
-- raises, answers a secret or names an item the client has not loaded leaves the piece out;
-- BoundGear.lua's facts keep their own meaning, where nil is each line's no.

local _, BBB = ...

if BBB.DESTROY_LOCAL_ENABLED == nil then BBB.DESTROY_LOCAL_ENABLED = true end
if BBB.DESTROY_LOCAL_METHODS == nil then
    BBB.DESTROY_LOCAL_METHODS = { disenchant = true, mill = true, prospect = true }
end

local D = {}
BBB.DestroyLocal = D

-- Why a piece is held back for the player's own pick, in the order the page names them.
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
-- Strange Dust: a bag that takes it takes everything a cast gives.
D.DUST = 10940
-- Enchanting's skill line.
D.ENCHANTING = 333
-- How many stacks the game refused are held by GUID, for the session.
D.MAX_GUIDS = 200
D.state = { refused = {}, refusedCount = 0 }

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
--- the first line that left it out. `piece` is BBB.DestroyLocal.piece's.
function D.judge(piece, wornLevel)
    if type(piece) ~= "table" or piece.raised then return "out", "unread" end
    if piece.playerHeld then return "out", "player_locked" end
    local method = methodOf(piece)
    if method == nil then return "out", "class" end
    -- Neither a piece nobody can name nor one whose need could not be read is broken down.
    if identityUnread(piece) or piece.route == nil then return "out", "unread" end
    -- Milling and prospecting take five units a cast, so a stack the character needs part of stays
    -- while five past the need are carried.
    if piece.route and (method == "disenchant" or (tonumber(piece.spare) or 0) < 5) then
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

-- Whether the spellbook holds `spellId` for the player: its own answer, never the globals. On WoW
-- Forever the one answer on Disenchant (BBB:CanDisenchant), which the word on a stack follows too.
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

--- The same for the carried stack at (bag, slot), which the Mail page's list asks too.
function D.refundOpen(bag, slot) return refundOpen(bag, slot, locationAt(bag, slot)) end

local function readApi()
    local containers = BBB.Containers
    if type(containers) ~= "table" or not callable(containers.readApi) then return nil end
    local ok, api = pcall(containers.readApi)
    if ok and type(api) == "table" then return api end
    return nil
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

-- The left text of every line of the slot's own tooltip data (with `reader` GetHyperlink, of the
-- link's that stands in `bag`'s place), or nil where the data is absent, raises, answers a
-- secret, is empty or has not loaded: true beside nil for the last.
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

--- Whether the game itself refuses to disenchant the item `link` names, by the line on its
--- tooltip: nil where that cannot be read, and then "loading" while the client has yet to load the
--- tooltip, or "absent" on a client that has no such line or no such tooltip.
function D.linkRefused(link)
    local tips = rawget(_G, "C_TooltipInfo")
    if rawequal(rawget(_G, "ITEM_DISENCHANT_NOT_DISENCHANTABLE"), nil) or type(tips) ~= "table"
        or rawequal(rawget(tips, "GetHyperlink"), nil) then
        return nil, "absent"
    end
    local texts, loading = tooltipTexts(link, nil, "GetHyperlink")
    return hasLine(texts, "ITEM_DISENCHANT_NOT_DISENCHANTABLE"), loading and "loading" or nil
end

--- Whether it refuses the stack in (bag, slot), by that line or at a press this session.
function D.slotRefused(bag, slot)
    if hasLine(tooltipTexts(bag, slot), "ITEM_DISENCHANT_NOT_DISENCHANTABLE") then return true end
    local guid = guidAt(locationAt(bag, slot))
    return guid ~= nil and D.state.refused[guid] == true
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

--- One walk's memo: the methods known, BoundGear.lua's own memo, the materials whose price was
--- dated and the oldest and the newest price behind each view's figures.
function D.newMemo(methods)
    local known = {}
    for _, entry in ipairs(methods or {}) do known[entry.method] = entry end
    return { known = known, gear = BBB.BoundGear.newMemo(), materials = {}, oldest = {}, newest = {} }
end

-- Whether the character still needs the stack (Needs.lua, Retail and WoW Forever), nil where that could
-- not be read, and the units of its item carried past the need; read once a walk.
function D.routeKept(bag, slot, memo)
    if memo.keep == nil then
        local ok, walk = true, nil
        if callable(BBB.LevelingKeptStacks) then ok, walk = pcall(BBB.LevelingKeptStacks, BBB) end
        local read = ok and type(walk) == "table" and type(walk.kept) == "table"
        memo.keep = read and walk or false
        -- No walk at all says that nothing is needed; one that names a need it could not read holds all.
        memo.needUnread = not read and not (ok and rawequal(walk, nil)) or read and walk.unread == true
    end
    if memo.needUnread then return nil end
    local row = memo.keep and memo.keep.kept[bag]
    local id = type(row) == "table" and row[slot] or nil
    if id == nil then return false end
    local surplus = memo.keep.surplus
    return true, type(surplus) == "table" and surplus[id] or nil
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
    piece.route, piece.spare = D.routeKept(bag, slot, memo)
    piece.name = nameOf(piece.link)
    local location = locationAt(bag, slot)
    piece.guid = guidAt(location)
    piece.cosmetic = cosmeticOf(piece.itemId, piece.classId, piece.subclassId)
    piece.refundable = refundOpen(bag, slot, location)
    local texts = tooltipTexts(bag, slot)
    piece.refusedByGame = hasLine(texts, "ITEM_DISENCHANT_NOT_DISENCHANTABLE")
    -- What the game's own data keeps out of Disenchant, crafted wands among it (WoW Forever).
    local never = BBB.NoDisenchant
    if type(never) == "table" and never[piece.itemId or 0] then piece.refusedByGame = true end
    piece.millable = hasLine(texts, "ITEM_MILLABLE")
    piece.prospectable = hasLine(texts, "ITEM_PROSPECTABLE")
    piece.skipped = skippedOf(piece.key, piece.itemId)
    local guid = piece.guid
    piece.refusedThisSession = guid ~= nil and D.state.refused[guid] == true
    return piece, wornLevel
end

-- ── What each way brings ────────────────────────────────────────────────────

--- Whether this client's own tables say what a piece disenchants into (WoW Forever).
function D.yields() return callable(BBB.DisenchantFigures) end

local function ask(name, ...)
    local read = BBB[name]
    if not callable(read) then return nil end
    local ok, a, b = pcall(read, BBB, ...)
    if not ok then return nil end
    return a, b
end

-- What `count` of an item brings at auction after the cut, off the player's own sources, with the
-- quote it is read from and which of its figures it is: the min buyout's net where there is one,
-- else the market value's.
local function sale(itemId, link, count)
    local vendor, figures = ask("StackSaleFigures", itemId, link, count)
    if type(figures) ~= "table" then return vendor end
    if figures.buyoutNet ~= nil then return vendor, figures.buyoutNet, figures.quote end
    return vendor, figures.marketNet, figures.quote, "market"
end

-- What the row's stack brings by each way, in copper after the cut and nil where nothing says:
-- `vendor`, `auction`, `disenchant`, and `best`, the one answer for that stack, or `why` it has none
-- (BBB:GearOutlets'). `unpriced` where a material has no price, `loading` while the client loads the
-- piece, `parts` its materials.
local function weigh(row)
    if row.method ~= "disenchant" then
        local vendor, auction = sale(row.itemId, row.link, row.count)
        row.vendor = type(vendor) == "number" and vendor > 0 and vendor or nil
        row.auction = row.bound == false and auction or nil
        local word = ask("StackSellAdvice", row.itemId, row.bag, row.slot)
        row.best = (word == "auction" or word == "vendor") and word or nil
        return
    end
    local out = ask("GearOutlets", row.itemId, row.link, row.bag, row.slot) or {}
    row.vendor, row.auction, row.disenchant = out.vendor, out.auction, out.disenchant
    row.best, row.why = out.best, out.why
    -- Retail prices no version apart: a link's bonus ids leave it its item's figure, as on the tooltip.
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

-- Where a listed row stands: "best", its materials are the best way and bring the most of the
-- figures drawn; "unpriced", they beat a vendor and nothing prices the piece at auction; "rest", which
-- the page never marks by itself, among them every piece the shared answer gives a reason for: one
-- better than the worn one, and one the answer failed for.
local function groupOf(row)
    if row.gain == nil or row.gain <= 0 or row.why ~= nil then return "rest" end
    if row.best == "disenchant" then return "best" end
    if row.best == nil and row.bound == false and row.auction == nil then return "unpriced" end
    return "rest"
end

local PLACE = { best = 1, unpriced = 2, rest = 3 }

-- The biggest gain first in each group, a row whose materials nothing prices last, then bag order.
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

-- The one way a held-back row draws: the best one, else the most of what its ways bring, and none
-- while one of them has no price (the second answer is true then), nor for a piece better than the
-- worn one, by the upgrade rule or by the hold-back line that says it may be, or one the shared answer
-- failed for. Nothing advises breaking a blue or an epic, so where that would bring the most none is
-- named either.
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

-- The oldest and the newest price behind the figures `view` draws: one with no readable stamp is
-- older than any.
local function date(memo, view, quote, basis)
    local at = tonumber((ask("QuoteFigureStamp", quote, basis))) or 0
    local oldest, newest = memo.oldest[view], memo.newest[view]
    if oldest == nil or at < oldest.at then memo.oldest[view] = { at = at, quote = quote, basis = basis } end
    if newest == nil or at > newest.at then memo.newest[view] = { at = at, quote = quote, basis = basis } end
end

local function dateRow(memo, view, row)
    local auction, disenchant = row.auction ~= nil, row.disenchant ~= nil
    if view == "held" then auction, disenchant = row.way == "auction", row.way == "disenchant" end
    if auction then
        local _, _, quote, basis = sale(row.itemId, row.link, row.count)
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
    local entry = memo.known[method] or {}
    local row = {
        guid = piece.guid, bag = piece.bag, slot = piece.slot, link = piece.link, key = piece.key,
        itemId = piece.itemId, name = piece.name, count = piece.count, quality = piece.quality,
        bound = piece.bound, method = method, spellId = entry.spellId, minStack = entry.minStack,
        reasons = reasons,
    }
    weigh(row)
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

-- The most of an item one stack holds, or nil where the client does not say.
local function stackSize(itemId)
    local read, size = fn("C_Item", "GetItemMaxStackSizeByID"), nil
    if read ~= nil then
        local ok, raw = pcall(read, itemId)
        size = ok and number(raw) or nil
    end
    if size ~= nil then return size end
    local info = fn("C_Item", "GetItemInfo", "GetItemInfo")
    if info == nil then return nil end
    local ok, _, _, _, _, _, _, _, raw = pcall(info, itemId)
    return ok and number(raw) or nil
end

-- How many more of each of `parts` its carried stack with the most room takes, by item id.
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

-- Whether each of `row`'s materials has a place in the bags. A piece whose materials nothing names
-- (Retail) asks for a free slot in a bag that takes such goods.
function D.room(row)
    local api, free, takes = readApi(), fn("C_Container", "GetContainerNumFreeSlots", "GetContainerNumFreeSlots"),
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

--- Whether the bags have a place for what breaking `row`'s piece down gives: a free slot in a bag that
--- takes it, else for each material it may give a carried stack with room for the most of it. The
--- piece leaves the bags only once the loot window of its cast shut, so its own slot is no place, and
--- a window shut over what fits nowhere loses both. False where a read cannot say.
function BBB:DestroyLocalRoom(row)
    if type(row) ~= "table" then return false end
    local ok, room = pcall(D.room, row)
    return ok and room == true
end

-- ── The page's reads ────────────────────────────────────────────────────────

-- Whether this character can disenchant, by every witness WoW Forever has: true on any yes, false
-- only where each of them says a plain no, nil otherwise. A wrong no would take the page from an
-- enchanter, a wrong yes costs one cast the game refuses.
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

--- The methods this character can use now, in the page's order: `{ method, spellId,
--- minStack }` for each the switches allow and the spellbook holds, Disenchant by
--- BBB:CanDisenchant's plain yes on WoW Forever.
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

-- ── Who the page is for (WoW Forever) ───────────────────────────────────────

--- The name of the player's other character on this side that can disenchant, the last seen first,
--- or nil where none is known to.
function BBB:DestroyWhoCan()
    for _, character in ipairs(ask("OwnCharacters") or {}) do
        if not character.self and character.canDisenchant == true and type(character.name) == "string" then
            return character.name
        end
    end
    return nil
end

--- Whether the page has its row in the sidebar. On WoW Forever it goes only where every witness
--- says plainly that this character cannot disenchant, no other character of the player's is known
--- to, and no task list asks for it.
function BBB:DestroyPageWanted()
    if not D.yields() or D.enchanter() ~= false then return true end
    if self:DestroyWhoCan() ~= nil then return true end
    return #(ask("LogisticsRows", "destroy") or {}) > 0
end


--- The list as the bags hold it now: `{ loading, methods, priced, listed = { row }, held = { row },
--- out = { [reason] = n }, age = { listed, held }, ages }`. A row is `{ guid, bag, slot, link, key,
--- itemId, name, count, quality, bound, method, spellId, minStack, reasons }` and what each way
--- brings, in copper after the auction house's cut: `vendor`, `auction`, `disenchant` (nil where
--- nothing says, `unpriced` where a material has no price), `best` the best of them
--- (BBB:StackSellAdvice's word), `why` its reason for having none, and `parts` its materials
--- (BBB:DisenchantFigures'). A listed row's `group` is "best", "unpriced" (no auction price,
--- its materials over the vendor) or "rest", and `gain` what its materials bring over every other
--- way; the rows stand in that order, the biggest gain first, and in bag order where nothing prices
--- them. A held row's `way` is the one it draws, with `noPrice` where a price missing leaves it none;
--- those stand in bag order. `age` words the oldest price behind each view's figures, with its
--- source, and `ages` says whether others there are newer. `out` counts only the stacks the page could
--- break down by their kind and quality. `loading` while the client has no container read. `flown`,
--- a row of an earlier reading, is the piece a cast is breaking down now: it stands in its view as it
--- was drawn for as long as the bags hold it, whatever the client says of it meanwhile. `priced` is
--- false where no price of this realm is held at all.
function BBB:DestroyLocalRows(flown)
    local result = { loading = false, listed = {}, held = {}, out = {}, age = {}, ages = {} }
    result.priced = ask("HasPrices") ~= false
    result.methods = self:DestroyLocalMethods()
    if #result.methods == 0 then return result end
    local api = readApi()
    if api == nil then
        result.loading = true
        return result
    end
    local memo = D.newMemo(result.methods)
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
                end
            end
        end
    end
    table.sort(result.listed, before)
    for view, oldest in pairs(memo.oldest) do
        local newest = memo.newest[view]
        result.age[view] = ask("PriceAgeText", oldest.quote, oldest.basis, true, true)
        result.ages[view] = ask("PriceAgeText", newest.quote, newest.basis, true, true) ~= result.age[view]
    end
    return result
end

--- The game refused to break this stack down: it leaves the list for the session, and what it is
--- worth another way is asked anew (the ring, the word on it).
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

-- Whether a held-back piece is held back for the very lines its row named.
local function sameReasons(was, now)
    return table.concat(was or {}, ",") == table.concat(now or {}, ",")
end

--- The click's final live revalidation, reads only: `target` (a row, listed or held back)
--- re-read in the world as it stands. Answers the row as it reads now, or nil, the word that
--- stops the press and the difference `{ field, was, now }` (`reason` for a rule that no longer
--- lists it): any of its three figures, or which of them is best, stops it too, and so do bags with
--- no place for what it gives.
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
    local shown = target.reasons ~= nil and "held" or "listed"
    if verdict ~= shown or methodOf(piece) ~= target.method or not sameReasons(target.reasons, why) then
        local reason = type(why) == "table" and why[1] or why
        return nil, "left_out", { field = "rule", reason = reason }
    end
    local fresh = rowOf(piece, verdict, why, memo)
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
