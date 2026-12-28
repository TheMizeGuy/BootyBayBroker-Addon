-- MailLocal.lua — the Mail page's own list on Retail and WoW Forever: the crafting materials this
-- character carries, by the kind the game files them under, which of the player's characters each
-- kind goes to, and the next mail of them. Retail and WoW Forever only: `_Mainline.toc` alone lists
-- this file.
--
-- It moves nothing and reads no price: MailAdapter.lua sends, in the player's own click, exactly
-- the stacks this list showed. A mail goes to one of the player's characters on this side or to a
-- name the player allowed (`/bbb logistics allow`), never to another. Left out: a stack the player
-- locked or the game has in use, a soulbound, quest or refundable one, a tool, goods with a use
-- (enchanting's join and split on theirs and raw fish can be eaten, and both are listed), what crafts,
-- routes and quests still need or a Warehouse rule keeps in the bags, and what the player skips in every
-- task. Goods on the Keep list stand in their kind unticked.
--
-- WHAT ANOTHER CHARACTER LACKS for its craft queue and routes (OwnNeeds.lua) comes first, one row for each
-- good and character: the fewest whole stacks that cover it, and none where all there is neither covers it
-- nor fills a stack. Where the bags have none that goes and this character's bank does, the row says so and no
-- press sends it. The player's own pick for a good takes its row away.
--
-- WHO A KIND GOES TO is the player's pick, kept for the side (`db.global.mailTo`), so every character
-- of it sends by the same picks. Before one it is the last of the player's own characters to get goods
-- of that kind in a letter the player wrote by hand; an allowed name is never more than offered. One item
-- may have a pick of its own. What goes to this very character stays (`here`). A tick is this character's:
-- goods without one stay here until it is set again (the character file's `mailTicks`).
--
-- BEFORE ANY SUCH LETTER a kind starts with the one character whose professions use it. That is a guess: goods
-- to auction are still the picked seller's, and it sends nothing of a kind another character lacks goods of, so
-- that the press sends what is lacked and the rest waits for a pick until the next mailbox. A good too few to send
-- to the one who lacks it stays here.
--
-- HOW MANY STACKS of a good go is all that may, or what the player typed on its row: as many units as
-- stayed then are kept back at every later visit (`mailTicks` too), save where a Warehouse rule says
-- what stays.
--
-- FOR AUCTION, once the player picked who sells: the carried stacks BBB:StackSellAdvice would list,
-- less what the kinds above already send or keep.
--
-- TO DISENCHANT, while one of the player's others can and this character cannot: the greens the
-- Destroy page would list that bring more broken down than a merchant pays, none of them one to
-- auction. The row waits for the player's tick, and keeps it.
--
-- In both rows a version of a green ("of the Bear") is an item of its own, with its own tick.
--
-- WHOM THE GAME REFUSED A MAIL goes behind the others until the next mailbox, so that every other mail
-- still leaves in one press each; the goods keep their ticks and are offered again last.
local _, BBB = ...

local L = {
    TRADE_GOODS = 7, GEM = 3, AUCTION = "a", DISENCHANT = "d", LACKED = "n", UNCOMMON = 2,
    -- The kinds whose goods are listed though they have a use: Cooking and Enchanting.
    USED = { ["7:8"] = true, ["7:12"] = true },
    -- The bind types of goods the game mails: none, and once equipped or used.
    FREE = { [0] = true, [2] = true, [3] = true },
    -- Stacks that hold twice what is lacked and more units than this beside it wait for the player's own tick.
    SPARE = 100,
    -- A tick given to goods while they stood on the Keep list.
    KEPT = "k",
    VERSION = "1",
    -- Past these a new choice is refused: what the player chose is never dropped to make room.
    MAX_PICKS = 200, MAX_TICKS = 400, MAX_SIDES = 12, MAX_BYTES = 8192,
    MAX_SLOTS = 400,
    reading = nil, watchers = {}, settled = {}, refused = {}, sent = nil,
    -- The kinds another character lacked goods of at this visit.
    asked = {},
    -- The characters the game refused a mail at this visit, by folded name: `{ n, at, words }`, the
    -- refusal's number, its time and the game's own words. `last` is the newest of them; `line` and
    -- `lineAt` are the last red line the game showed and when.
    turned = {}, turns = 0, last = nil, line = nil, lineAt = nil,
}
BBB.MailLocal = L

local function callable(value) return type(value) == "function" end

local function plain(value) return BBB.PlainValue(value) end

local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

local function number(raw)
    local value = tonumber((plain(raw)))
    if value == nil or value ~= value then return nil end
    return value
end

-- A call of the client's `C_Item`, or nil.
local function itemCall(name)
    local ns = rawget(_G, "C_Item")
    local found = type(ns) == "table" and rawget(ns, name)
    return callable(found) and found or nil
end

local function fold(name) return BBB.FoldCase(name) end

-- ── What the player chose ───────────────────────────────────────────────────
-- Both stores are one text each, `<key>=<value>` joined by ";": a pick's key is `k<kind>`, `i<item>`,
-- `a` (who sells) or `d` (who disenchants) and its value a name; a tick's key is `k<kind>`, `ka`, `kd`,
-- `i<item>` or `n<item>/<name>` (what that character lacks) and its value "1" for ticked, "0" for not, or
-- L.KEPT; beside the ticks `b<item>` holds the units of a good kept back.

local function escape(text)
    return (text:gsub("[%%;=~]", function(c) return ("%%%02X"):format(c:byte()) end))
end

local function unescape(text)
    return (text:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

function L.parse(text)
    local out, n = {}, 0
    local body = type(text) == "string" and text:match("^" .. L.VERSION .. "~(.*)$") or ""
    for key, value in body:gmatch("([^;=]+)=([^;=]*)") do
        if out[key] == nil then n = n + 1 end
        out[key] = unescape(value)
    end
    return out, n
end

function L.format(map)
    local cells = {}
    for key, value in pairs(map) do cells[#cells + 1] = key .. "=" .. escape(value) end
    if #cells == 0 then return nil end
    table.sort(cells)
    return L.VERSION .. "~" .. table.concat(cells, ";")
end

-- Picks are filed by the side this character's mail reaches. WoW Forever goes by region, ruleset
-- and faction, because the game changes its realm names.
function L.side()
    local key, faction = ask("GetCharacterKey"), ask("GetUploadFaction")
    if type(key) ~= "string" then return nil end
    local _, place = ask("CharacterSide", key, faction)
    if place ~= nil then return place end
    local realm = key:match("^([^/]+/[^/]+)/")
    return realm and (realm .. "-" .. tostring(faction)) or nil
end

local function account(create)
    local ok, global = pcall(function() return BBB.db.global end)
    if not ok or type(global) ~= "table" then return nil end
    local store = rawget(global, "mailTo")
    if type(store) ~= "table" and create then
        store = {}
        global.mailTo = store
    end
    return type(store) == "table" and store or nil
end

local function character(create)
    local db = rawget(_G, "BootyBayBrokerCharDB")
    if type(db) ~= "table" and create then
        db = {}
        _G.BootyBayBrokerCharDB = db
    end
    return type(db) == "table" and db or nil
end

function L.picks()
    local store, side = account(false), L.side()
    return L.parse(store and side and store[side])
end

function L.ticks()
    local db = character(false)
    return L.parse(db and db.mailTicks)
end

-- False past a cap, or where the side cannot be named.
function L.writePicks(change)
    local side, store = L.side(), account(true)
    if side == nil or store == nil then return false end
    local map = L.parse(store[side])
    change(map)
    local n, sides = 0, 0
    for _ in pairs(map) do n = n + 1 end
    for _ in pairs(store) do sides = sides + 1 end
    local text = L.format(map)
    if n > L.MAX_PICKS or (text and #text > L.MAX_BYTES)
        or (store[side] == nil and sides >= L.MAX_SIDES) then
        return false
    end
    store[side] = text
    if next(store) == nil then BBB.db.global.mailTo = nil end
    return true
end

function L.writeTicks(change)
    local db = character(true)
    local map = L.parse(db.mailTicks)
    change(map)
    local n = 0
    for _ in pairs(map) do n = n + 1 end
    local text = L.format(map)
    if n > L.MAX_TICKS or (text and #text > L.MAX_BYTES) then return false end
    db.mailTicks = text
    return true
end

-- ── Who a mail may go to ────────────────────────────────────────────────────

--- The characters a mail of the list may go to: the player's others of this side, the last seen
--- first, then the names the player allowed: `{ { name, called, class, own, disenchants } }`, `called` the
--- short name of one of the player's, the same by folded name, and this character, `{ name, called, class,
--- disenchants }`. A name two of the player's characters share is none of them, allowed or not.
function L.targets()
    local out, byName, shared = {}, {}, {}
    local mine, me = ask("OwnCharacters") or {}, { name = ask("GetPlayerName") }
    for _, c in ipairs(mine) do
        if type(c.name) == "string" then shared[fold(c.name)] = (shared[fold(c.name)] or 0) + 1 end
    end
    for _, c in ipairs(mine) do
        if c.self then
            me = { name = c.name, class = c.class, disenchants = c.canDisenchant }
        elseif type(c.name) == "string" and shared[fold(c.name)] == 1 then
            out[#out + 1] = { name = c.name, class = c.class, own = true, disenchants = c.canDisenchant }
            byName[fold(c.name)] = out[#out]
        end
    end
    local own = { me.name ~= nil and me or nil }
    for _, target in ipairs(out) do own[#own + 1] = target end
    ask("CallOwnCharacters", own)
    for _, name in ipairs(ask("MailRecipientAllowlist", true) or {}) do
        if type(name) == "string" and byName[fold(name)] == nil and shared[fold(name)] == nil
            and ask("OwnCharacterNamed", name) == nil then
            out[#out + 1] = { name = name, own = false }
            byName[fold(name)] = out[#out]
        end
    end
    return out, byName, me
end

function BBB:MailLocalOffered()
    return #(L.targets()) > 0
end

-- ── The kinds ───────────────────────────────────────────────────────────────

-- The game's own class for an item the list takes, or nil. One table for each kind.
function L.kindOf(itemId, memo)
    local held = memo.kinds[itemId]
    if held ~= nil then return held or nil end
    local kind = false
    local instant = itemCall("GetItemInfoInstant")
    local ok, _, _, _, _, _, classId, subclassId = pcall(instant or error, itemId)
    classId, subclassId = ok and number(classId) or nil, ok and number(subclassId) or nil
    if classId == L.GEM then subclassId = nil end
    if classId == L.GEM or (classId == L.TRADE_GOODS and subclassId ~= nil) then
        local id = subclassId and (classId .. ":" .. subclassId) or tostring(classId)
        kind = memo.byKind[id]
        if kind == nil then
            local read = itemCall(subclassId and "GetItemSubClassInfo" or "GetItemClassInfo")
            local named, name = pcall(read or error, classId, subclassId)
            name = named and plain(name) or nil
            kind = type(name) == "string" and name ~= "" and { id = id, name = name } or false
            memo.byKind[id] = kind
        end
    end
    memo.kinds[itemId] = kind
    return kind or nil
end

-- Who got goods of each kind in letters the player wrote by hand, newest first. A letter one of the
-- addon's lists made (`row.made`) says nothing about whom other goods are for.
function L.sentTo(memo)
    if L.sent ~= nil then return L.sent end
    local out = {}
    for _, row in ipairs(ask("MailHistoryRows", { kind = "sent" }) or {}) do
        for _, item in ipairs(row.party ~= "" and not row.made and row.items or {}) do
            local kind = L.kindOf(item.itemId, memo)
            if kind ~= nil then
                local list = out[kind.id] or {}
                out[kind.id] = list
                if list[row.party] == nil then
                    list[#list + 1] = row.party
                    list[row.party] = true
                end
            end
        end
    end
    L.sent = out
    return out
end

-- `parties` are addresses as the letters bore them.
function L.lastOwn(parties, who, memo)
    for _, party in ipairs(parties or {}) do
        local own = memo.own[party]
        if own == nil then
            local c = ask("OwnCharacterNamed", party)
            local target = type(c) == "table" and not c.self and who.byName[fold(c.name)] or nil
            own = target ~= nil and target.own and target or false
            memo.own[party] = own
        end
        if own then return own end
    end
    return nil
end

-- Whose professions use the kind (OwnNeeds.lua), as `whose` answers a pick: true for the one playing.
function L.userOf(kindId, who, memo)
    local c = ask("OwnKindUser", kindId, function(itemId)
        local kind = L.kindOf(itemId, memo)
        return kind and kind.id or nil
    end)
    if type(c) ~= "table" then return nil end
    local target = c.self or who.byName[fold(c.name)]
    return target == true and true or type(target) == "table" and target.own and target or nil
end

-- ── One stack ───────────────────────────────────────────────────────────────

-- Retail puts a quality mark inside a crafted reagent's name; strip it.
local function nameOf(link)
    local name = type(link) == "string" and link:match("|h%[(.-)%]|h") or nil
    if name == nil then return nil end
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", ""):match("^%s*(.-)%s*$")
    return name ~= "" and name or nil
end

-- Why the stack may not go, or nil. The game locks a stack while it is attached to a letter, and
-- one this page attached may still be sent. An unreadable answer holds the stack back.
local function heldBack(record, memo)
    local bound = plain(record.bound)
    if bound ~= false then return bound == true and "bound" or "unreadable" end
    if record.locked and not memo.attached[record.bag .. "." .. record.slot] then return "locked" end
    if not record.whole or record.count < 1 then return "unreadable" end
    if BBB.Containers.playerHeld(record.bag, record.slot) then return "player_locked" end
    local needed = memo.needed[record.bag]
    if type(needed) == "table" and needed[record.slot] ~= nil then return "route" end
    if (record.key ~= nil and ask("LogisticsIgnored", record.key) == true)
        or ask("LogisticsIgnored", "i:" .. record.itemId) == true then
        return "skipped"
    end
    return L.refused[record.stackKey] and "refused" or nil
end

-- Only a material's reason is counted; other goods never stood to go.
local function leave(kind, why, memo)
    if kind ~= nil then memo.out[why] = (memo.out[why] or 0) + 1 end
    return nil
end

-- The list and the send must name a stack the same way. `version` is nil for the plain item,
-- `whole` is false where part of the link could not be read.
local function nameVersion(record)
    local id, version, readable = BBB.Containers.LinkVersionText(record.link)
    record.version, record.whole = version, readable and id == record.itemId
    record.stackKey = "i:" .. record.itemId .. (version and ":" .. version or "")
end

-- Whether the stack is one to auction, by the one answer for it: asked only once a seller is picked.
local function sells(itemId, bag, slot) return ask("StackSellAdvice", itemId, bag, slot) == "auction" end

local function stackOf(record, more)
    local stack = { bag = record.bag, slot = record.slot, itemId = record.itemId, version = record.version,
        link = record.link, key = record.stackKey, count = record.count, quality = record.quality,
        name = nameOf(record.link) or tostring(record.itemId) }
    for key, value in pairs(more or {}) do stack[key] = value end
    return stack
end

-- The carried stack as the list takes it, or nil where it stays. `kind` is nil for goods only the
-- auction row may take.
function L.stack(api, bag, slot, memo)
    -- Quietly: a slot the game hides something of is left out alone.
    local record = BBB.Containers.readSlot(api, bag, slot, nil, true)
    if record == nil or record.itemId == nil then return nil end
    memo.carried[record.itemId] = (memo.carried[record.itemId] or 0) + record.count
    nameVersion(record)
    if memo.greens ~= nil and plain(record.quality) == L.UNCOMMON then memo.greens[#memo.greens + 1] = record end
    local kind = L.kindOf(record.itemId, memo)
    if kind == nil and not (memo.seller and sells(record.itemId, bag, slot)) then return nil end
    local why = heldBack(record, memo)
    if why ~= nil then return leave(kind, why, memo) end
    local piece = BBB.BoundGear.piece(record, memo.gear)
    if piece.quest == nil then memo.loading[record.itemId] = true end
    if piece.quest ~= false then return leave(kind, piece.quest and "quest" or "loading", memo) end
    if piece.tool ~= false then return leave(kind, "tool", memo) end
    if piece.inSet ~= false then return leave(kind, piece.inSet and "equipment_set" or "unreadable", memo) end
    local destroy = BBB.DestroyLocal
    local refund = nil
    if type(destroy) == "table" then refund = destroy.refundOpen(bag, slot) end
    if refund ~= false then return leave(kind, refund and "refundable" or "unreadable", memo) end
    local use = piece.use ~= false
    if use and kind ~= nil and not L.USED[kind.id] then
        if not (memo.seller and sells(record.itemId, bag, slot)) then return leave(kind, "use", memo) end
        kind = nil
    end
    return stackOf(record, { kind = kind, use = use, kept = piece.kept ~= false })
end

-- What the player's Warehouse rules keep in the bags stays: the largest stacks first, as few as
-- cover it. Asked once over all rows, because they share the items.
function L.pastRules(stacks, memo)
    local rules, left, ruled = memo.rules, {}, {}
    for i, stack in ipairs(stacks) do
        local id = stack.itemId
        if rules[id] ~= nil then
            left[id] = (left[id] or rules[id] - memo.carried[id]) + stack.count
            ruled[#ruled + 1] = { stack = stack, at = i }
        end
    end
    if #ruled == 0 then return stacks end
    table.sort(ruled, function(a, b)
        if a.stack.count ~= b.stack.count then return a.stack.count > b.stack.count end
        return a.at < b.at
    end)
    local stays, out = {}, {}
    for _, entry in ipairs(ruled) do
        local id = entry.stack.itemId
        if left[id] > 0 then left[id], stays[entry.stack] = left[id] - entry.stack.count, true end
    end
    for _, stack in ipairs(stacks) do
        out[#out + 1] = not stays[stack] and stack or leave(stack.kind, "route", memo)
    end
    return out
end

-- The stacks by size, the largest first, equal ones as they lie in the bags.
local function largestFirst(stacks)
    local out = {}
    for i, stack in ipairs(stacks) do out[i] = stack end
    table.sort(out, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        if a.bag ~= b.bag then return a.bag < b.bag end
        return a.slot < b.slot
    end)
    return out
end

-- The units of the good `key` the player keeps back (BBB:MailLocalAmount), 0 where a Warehouse rule of the
-- player's says what stays.
local function keptBack(key, itemId, memo)
    return memo.rules[itemId] == nil and number(memo.ticks["b" .. key]) or 0
end

-- The stacks of `item` that stay for what the player keeps back taken off those that go (`back`, `stays`
-- their units): the smallest that cover it, none of them for nothing, so the fullest go. `all` how many
-- stacks it has either way, nil for a good a Warehouse rule holds.
local function holdBack(item, memo)
    if memo.rules[item.itemId] ~= nil then return end
    local units, sorted, stays, kept = keptBack(item.key, item.itemId, memo), largestFirst(item.stacks), {}, 0
    item.all, item.stays, item.back = #sorted, 0, {}
    if units < 1 then return end
    for i = #sorted, 1, -1 do
        if kept < units then stays[sorted[i]], kept = true, kept + sorted[i].count end
    end
    for i = #sorted, 1, -1 do
        local stack = sorted[i]
        if stays[stack] and kept - stack.count >= units then stays[stack], kept = nil, kept - stack.count end
    end
    local goes = {}
    for _, stack in ipairs(item.stacks) do
        local into = stays[stack] and item.back or goes
        into[#into + 1] = stack
    end
    item.stacks, item.stays, item.count = goes, kept, item.count - kept
end

-- ── What another character lacks ────────────────────────────────────────────

-- The fewest of the stacks `free` that cover `units`, taking `most` units at most: the largest first, and in
-- the last one's place the smallest that still covers them. All that may go where they do not. And their units.
local function cover(free, units, most)
    local out, sum, sorted = {}, 0, largestFirst(free)
    for _, stack in ipairs(sorted) do
        if sum < units and sum + stack.count <= most then out[#out + 1], sum = stack, sum + stack.count end
    end
    local last = out[#out]
    for i = #sorted, 1, -1 do
        local rest = last and sum - last.count + sorted[i].count or 0
        if rest >= units and sorted[i].count < last.count then
            out[#out], sum = sorted[i], rest
            break
        end
    end
    return out, sum
end

-- An item's name, quality and bind type, nothing before the client has loaded it.
local function infoOf(itemId)
    local read = { pcall(itemCall("GetItemInfo") or error, itemId) }
    local name = read[1] and plain(read[2]) or nil
    if type(name) ~= "string" then return nil end
    return name, number(read[4]), number(read[15])
end

-- How many units of an item in this character's bank would go once they lie in the bags, by the client's own
-- count: none of goods L.stack leaves out for what they are or the player skips, and less what would then stay
-- for its own needs, a Warehouse rule or a number typed. `of`: the carried ones that may go.
local function spareInBank(itemId, of, memo)
    local name, _, bind = infoOf(itemId)
    if name == nil then memo.loading[itemId] = true end
    local used = BBB.BoundGear.piece({ itemId = itemId }, memo.gear).use ~= false
    if not L.FREE[bind] or (used and not L.USED[L.kindOf(itemId, memo).id])
        or ask("LogisticsIgnored", "i:" .. itemId) == true then
        return 0
    end
    local read = itemCall("GetItemCount") or error
    local okAll, all = pcall(read, itemId, true, false, true)
    local okBags, bags = pcall(read, itemId)
    all, bags = okAll and number(all) or 0, okBags and number(bags) or 0
    local stays = math.max(ask("NeedCount", itemId) or 0, memo.rules[itemId] or 0) - (memo.carried[itemId] or 0)
    local free = of and of.units or -keptBack(itemId, itemId, memo)
    return math.max(0, all - bags) - math.max(0, stays) + math.min(0, free)
end

-- How many units fill a stack of an item; no number does where the client does not say.
local function fullStack(itemId)
    local ok, full = pcall(itemCall("GetItemMaxStackSizeByID") or error, itemId)
    return ok and number(full) or math.huge
end

-- The stacks out of those that may go (`of`, which gives them up) for one who lacks `units`, and their units:
-- none where they neither cover that nor fill a stack.
local function stacksFor(units, full, of)
    local stacks, sum = cover(of.stacks, units, of.units)
    if sum < math.min(units, full) then return {}, 0 end
    local taken, left = {}, {}
    for _, stack in ipairs(stacks) do taken[stack] = true end
    for _, stack in ipairs(of.stacks) do
        if not taken[stack] then left[#left + 1] = stack end
    end
    of.stacks, of.units = left, of.units - sum
    return stacks, sum
end

-- ── The reading ─────────────────────────────────────────────────────────────

local function byName(a, b)
    if a.name ~= b.name then return a.name < b.name end
    return tostring(a.id) < tostring(b.id)
end

-- What tells an item of a group from the others: its id, and for goods of no kind the version beside it.
local function keyOf(stack)
    if stack.kind == nil and stack.version ~= nil then return stack.itemId .. ":" .. stack.version end
    return stack.itemId
end

local function fileItem(group, stack)
    local key = keyOf(stack)
    local item = group.byItem[key]
    if item == nil then
        -- `aside`: only the player's own press ticks these: kept goods and, for auction, usable
        -- ones such as potions.
        item = { key = key, id = "i" .. key, rowId = group.id .. "/i" .. key, itemId = stack.itemId,
            version = stack.version, name = stack.name, link = stack.link, quality = stack.quality,
            count = 0, stacks = {}, kept = stack.kept,
            aside = stack.kept or (group.key == L.AUCTION and stack.use) }
        group.byItem[key] = item
        group.items[#group.items + 1] = item
    end
    item.count = item.count + stack.count
    item.stacks[#item.stacks + 1] = stack
end

-- The character `pick` names, true for this one, nil where it names nobody offered.
local function whose(pick, who)
    local key = pick and fold(pick) or nil
    return key and (who.byName[key] or (key == who.me and true)) or nil
end

-- Whether a sale would take some of the item.
local function toSell(item)
    for _, stack in ipairs(item.stacks) do
        if not stack.kept and sells(stack.itemId, stack.bag, stack.slot) then return true end
    end
    return false
end

-- Whether another of the player's characters lacks the good and `own`, one of them too, does not.
local function lackedByOther(itemId, own, memo)
    local by = memo.lackers[itemId]
    return by ~= nil and own ~= true and not by[own]
end

-- Each item's tick and character, and the group's own words for both, by the goods that may go:
-- `ticked` "all", "some" or "none", an unticked `aside` item not counted (`part` says that one stays
-- beside goods that go); `count` the stacks that go, or all of them where none is ticked; `waits` where
-- none is and the player did not say so; `to` the one character its ticked goods go to, `several`
-- where they go to more than one; `here` where all of it is this character's own. A good wholly kept
-- back neither goes nor waits for a word.
local function settle(group, own, picks, who, memo)
    local on, off, aside, idle, waits = 0, 0, 0, 0, false
    local ticks = memo.ticks
    local chosen = ticks["k" .. group.key]
    local groupOff = chosen == "0" or (group.key == L.DISENCHANT and chosen ~= "1")
    local target, several, staying = nil, false, 0
    group.count = 0
    for _, item in ipairs(group.items) do
        -- A kept item goes only on a tick given while it was kept.
        local mark = ticks[item.id]
        item.mark = mark
        item.ticked = mark == L.KEPT or (mark == "1" and not item.kept)
            or (mark == nil and not groupOff and not item.aside)
        -- An item picked for somebody who is gone waits for a pick of its own, not the kind's; and who uses
        -- the kind (`guessed`) is a guess, which takes nothing from the one picked to sell, nor from one who
        -- lacks it: for that one it stays here.
        local pick, to = picks[item.id], own
        if pick ~= nil then
            to = whose(pick, who)
        elseif group.guessed and memo.anySeller and toSell(item) then
            to = nil
        elseif group.guessed and lackedByOther(item.itemId, own, memo) then
            to = true
        end
        item.here = to == true
        item.to = to ~= true and to or nil
        if not item.here then holdBack(item, memo) end
        if item.here then
            staying = staying + 1
        elseif #item.stacks == 0 then
            idle = idle + (item.ticked and 1 or 0)
        elseif item.ticked then
            if on > 0 and item.to ~= target then several = true end
            on, target = on + 1, item.to
            group.count = group.count + #item.stacks
        else
            if item.aside then aside = aside + 1 else off = off + 1 end
            waits = waits or (mark ~= "0" and chosen ~= "0")
        end
        group.stacks = group.stacks + #item.stacks
    end
    if on + idle == 0 then group.count = group.stacks end
    group.part, group.waits = on > 0 and aside > 0, on == 0 and waits
    several = several or (on > 0 and staying > 0)
    group.here = staying == #group.items
    group.ticked = on + idle == 0 and "none" or off > 0 and "some" or "all"
    if on > 0 and not several then
        group.to = target
    else
        group.to = own ~= true and own or nil
    end
    group.several, group.asideOnly = several, on == 0 and off == 0
end

local function newGroup(key, name)
    return { key = key, id = name and "k" .. key or key, name = name, items = {}, byItem = {}, stacks = 0 }
end

-- What the player's other characters lack, by the character last seen and then by name, or nil; and `loose`
-- without the stacks in those rows. Goods with a pick of their own and those on the Keep list are in none, no
-- stack is in two, and no good is in two rows for one character: the bags come first, and the bank's row stands
-- once their stacks are away. What goes to a character, or lies in the bank for it, it need not make, nor get in
-- another quality. Who lacks a good, in a row or not, is in `memo.lackers[itemId]`, by L.targets' entry.
local function lackedOf(loose, memo, picks, who)
    local group, free, kept, banks, gone = newGroup(L.LACKED, nil), {}, {}, {}, {}
    memo.lackers = {}
    local list, unread = ask("BagSpaceKept")
    -- A Keep list that cannot be read may name any good.
    if unread then return nil, loose end
    for _, id in ipairs(list or {}) do kept[id] = true end
    for _, stack in ipairs(loose) do
        if stack.kind ~= nil then
            local of = free[stack.itemId] or { stacks = {}, units = -keptBack(stack.itemId, stack.itemId, memo) }
            free[stack.itemId] = of
            of.stacks[#of.stacks + 1], of.units = stack, of.units + stack.count
        end
    end
    local function add(itemId, item, name)
        local head = item.stacks[1]
        if head ~= nil then
            item.name, item.link, item.quality = head.name, head.link, head.quality
        else
            item.name, item.quality = infoOf(itemId)
        end
        item.itemId, item.kind = itemId, L.kindOf(itemId, memo)
        item.aside = item.count > 2 * item.need and item.count - item.need > L.SPARE
        item.key = itemId .. "/" .. fold(name) .. (item.banked and "/bank" or "")
        item.id, item.rowId = L.LACKED .. item.key, group.id .. "/" .. item.key
        group.items[#group.items + 1], group.byItem[item.key] = item, item
        for _, stack in ipairs(item.stacks) do gone[stack] = true end
    end
    for at, one in ipairs(ask("OwnShortages") or {}) do
        local to, short, order, rowed = who.byName[fold(one.name)], {}, {}, {}
        for id, units in pairs(one.short) do
            short[id], memo.lackers[id] = units, memo.lackers[id] or {}
            memo.lackers[id][to or one.key] = true
        end
        for _, id in ipairs(to ~= nil and to.own and one.order or {}) do
            if picks["i" .. id] == nil and not kept[id] and L.kindOf(id, memo) ~= nil then order[#order + 1] = id end
        end
        for _, id in ipairs(order) do
            local units, of = short[id], free[id]
            if units ~= nil and of ~= nil then
                local stacks, sum = stacksFor(units, fullStack(id), of)
                if sum > 0 then
                    rowed[id] = true
                    add(id, { to = to, at = at, need = units, stacks = stacks, count = sum }, one.name)
                    ask("OwnShortLess", one.key, short, id, sum)
                end
            end
        end
        for _, id in ipairs(order) do
            local units = short[id]
            if units ~= nil then banks[id] = banks[id] or spareInBank(id, free[id], memo) end
            if units ~= nil and banks[id] >= math.min(units, fullStack(id)) then
                if not rowed[id] then
                    add(id, { to = to, at = at, need = units, stacks = {}, count = 0, banked = true }, one.name)
                end
                local covers = math.min(units, banks[id])
                banks[id] = banks[id] - covers
                ask("OwnShortLess", one.key, short, id, covers)
            end
        end
    end
    if #group.items == 0 then return nil, loose end
    table.sort(group.items, function(a, b)
        if a.at ~= b.at then return a.at < b.at end
        return byName(a, b)
    end)
    local rest = {}
    for _, stack in ipairs(loose) do
        if not gone[stack] then rest[#rest + 1] = stack end
    end
    return group, rest
end

-- The ticks of those rows: each by its own box, and before that by what the player said of the good, or of
-- its kind, in the list below. One with far more than is lacked in its stacks (`aside`) goes by its own box alone,
-- and a row with nothing to send has none.
local function settleLacked(group, ticks)
    local on, waits = 0, false
    group.count, group.several = 0, true
    for _, item in ipairs(group.items) do
        local own = ticks[item.id]
        local mark = own or ticks["i" .. item.itemId] or ticks["k" .. item.kind.id]
        item.ticked = #item.stacks > 0 and mark ~= "0" and (own ~= nil or not item.aside)
        waits = waits or (item.aside and mark == nil)
        if item.ticked then on, group.count = on + 1, group.count + #item.stacks end
        group.stacks = group.stacks + #item.stacks
    end
    group.ticked, group.waits = on > 0 and "all" or "none", on == 0 and waits
end

-- What `StackSellAdvice` would auction, less what the kinds already send or keep. A material counts
-- only where nobody is picked for it, and not where its whole kind is unticked.
local function forAuction(loose, kinds)
    local group = newGroup(L.AUCTION, nil)
    for _, stack in ipairs(loose) do
        local kind = stack.kind and kinds[stack.kind.id] or nil
        local item = kind and kind.byItem[stack.itemId] or nil
        if not stack.breaks and not stack.kept and (item == nil or (item.to == nil and not item.here
            and (item.ticked or item.mark == "0") and sells(stack.itemId, stack.bag, stack.slot))) then
            fileItem(group, stack)
        end
    end
    return #group.items > 0 and group or nil
end

-- The character picked to disenchant, else the last seen who can; nil unless this character is
-- known to be unable to.
local function breaker(targets, byTarget, me, picks)
    if me.disenchants ~= false or type(BBB.DestroyLocal) ~= "table" then return nil end
    local picked = picks[L.DISENCHANT] and byTarget[fold(picks[L.DISENCHANT])] or nil
    if picked ~= nil and picked.disenchants then return picked end
    for _, target in ipairs(targets) do
        if target.disenchants then return target end
    end
    return nil
end

-- By the Destroy page's own rule, less what is better sold at auction.
local function toBreak(api, memo)
    local out, D = {}, BBB.DestroyLocal
    local judging = D.newMemo({ D.METHODS[1] })
    for _, record in ipairs(memo.greens) do
        local ok, piece, wornLevel = pcall(D.piece, api, record.bag, record.slot, judging)
        if ok and piece ~= nil and heldBack(record, memo) == nil then
            piece.locked = false
            if D.judge(piece, wornLevel) == "listed"
                and ask("WorthDisenchanting", record.itemId, record.link, record.bag, record.slot) == true
                and ask("StackSellAdvice", record.itemId, record.bag, record.slot) ~= "auction" then
                out[#out + 1] = stackOf(record, { breaks = true })
            end
        end
    end
    return out
end

-- One group's stacks into the mails they make, in the list's order; a good wholly kept back makes none.
local function gather(out, group)
    for _, item in ipairs(group.items) do
        if item.ticked and item.to ~= nil and #item.stacks > 0 then
            local mail = out.byTo[item.to]
            if mail == nil then
                mail = { to = item.to, stacks = {} }
                out.byTo[item.to] = mail
                out.order[#out.order + 1] = mail
            end
            for _, stack in ipairs(item.stacks) do
                mail.stacks[#mail.stacks + 1] = { stack = stack, item = item, group = group }
            end
        end
    end
end

local function attachmentCap()
    local state = ask("MailSendState")
    return type(state) == "table" and tonumber(state.attachmentCap) or 12
end

-- Characters the game refused a mail at this visit come after the others, the latest refusal last.
-- So a refused mail holds up none of the rest and is offered again once only such mails are left.
local function refusedLast(order)
    for i, mail in ipairs(order) do
        mail.place = i + #order * (mail.to.turned and mail.to.turned.n or 0)
    end
    table.sort(order, function(a, b) return a.place < b.place end)
end

-- The next mail: the first character in the list and as many stacks as one mail holds, with the
-- subject the game's own window would write. `lit` names the rows it takes from.
local function nextOf(order, cap)
    local first = order[1]
    if first == nil then return nil end
    local mail = { recipient = first.to.name, stacks = {}, lit = {} }
    for i = 1, math.min(cap, #first.stacks) do
        local entry = first.stacks[i]
        mail.stacks[i] = entry.stack
        mail.lit[entry.item.rowId], mail.lit[entry.group.id] = true, true
    end
    local head = mail.stacks[1]
    mail.subject = head.count > 1 and ("%s (%d)"):format(head.name, head.count) or head.name
    return mail
end

--- The whole list as the bags stand now: first what the player's other characters lack (key "n"),
--- then each kind of material by name, the goods for auction ("a") and those to disenchant ("d").
--- `next` is the mail Send next makes and `mails` how many are ready. `seller` is true for this
--- character, nil where the pick names nobody. `out` counts the materials that stay, by reason, and
--- an item's `stays` the units kept back. `priced` says a row rests on prices; `loading` that the
--- client still owes an item.
function L.walk()
    local C, targets, byTarget, me = BBB.Containers, L.targets()
    for _, target in ipairs(targets) do target.turned = L.turned[fold(target.name)] end
    local out = { groups = {}, targets = targets, me = me, mails = 0, loading = false, out = {} }
    local who = { byName = byTarget, me = type(me.name) == "string" and fold(me.name) or nil }
    local api = type(C) == "table" and C.readApi() or nil
    if api == nil or type(BBB.BoundGear) ~= "table" then
        out.loading = true
        return out
    end
    local picks, ticks = L.picks(), L.ticks()
    out.seller = whose(picks[L.AUCTION], who)
    local seller = out.seller ~= true and out.seller or nil
    -- While what crafts, quests or Warehouse rules need cannot be read, nothing may go.
    -- `NeededStacks` answers nil where nothing is needed; the rules answer an empty table.
    local known, needs, rules = true, nil, {}
    if callable(BBB.NeededStacks) then known, needs = pcall(BBB.NeededStacks, BBB) end
    if callable(BBB.WarehouseKeepsInBags) then rules = ask("WarehouseKeepsInBags") end
    if not known or type(rules) ~= "table" or type(needs) == "table" and needs.unread == true then
        out.loading = true
        return out
    end
    local breaks = breaker(targets, byTarget, me, picks)
    out.priced = out.seller ~= nil or breaks ~= nil
    local memo = { greens = breaks and {} or nil, gear = BBB.BoundGear.newMemo(), kinds = {}, byKind = {},
        own = {}, loading = {}, carried = {}, out = out.out, seller = seller ~= nil,
        anySeller = out.seller ~= nil, rules = rules, ticks = ticks, attached = ask("MailLocalAttached") or {},
        needed = type(needs) == "table" and type(needs.kept) == "table" and needs.kept or {} }
    local kinds, loose = {}, {}
    for _, bag in ipairs(C.carriedBags()) do
        for slot = 1, C.slotCountOf(api, bag, L.MAX_SLOTS, true) do
            loose[#loose + 1] = L.stack(api, bag, slot, memo)
        end
    end
    for _, stack in ipairs(breaks and toBreak(api, memo) or {}) do loose[#loose + 1] = stack end
    local lacked
    lacked, loose = lackedOf(L.pastRules(loose, memo), memo, picks, who)
    for _, item in ipairs(lacked and lacked.items or {}) do L.asked[item.kind.id] = true end
    local breaking = newGroup(L.DISENCHANT, nil)
    for _, stack in ipairs(loose) do
        if stack.breaks then
            fileItem(breaking, stack)
        elseif stack.kind ~= nil then
            local group = kinds[stack.kind.id]
            if group == nil then
                group = newGroup(stack.kind.id, stack.kind.name)
                kinds[stack.kind.id] = group
                out.groups[#out.groups + 1] = group
            end
            fileItem(group, stack)
        end
    end
    local sent = L.sentTo(memo)
    for _, group in ipairs(out.groups) do
        table.sort(group.items, byName)
        local pick = picks[group.id]
        local own = whose(pick, who)
        if pick == nil then
            own = L.lastOwn(sent[group.key], who, memo)
            if own == nil then
                own = L.userOf(group.key, who, memo)
                -- With the one playing the rest stays, so nothing is sent that nobody lacks.
                if L.asked[group.key] and own ~= true then own = nil end
                group.guessed = own ~= nil
            end
        end
        settle(group, own, picks, who, memo)
    end
    table.sort(out.groups, byName)
    if lacked ~= nil then
        settleLacked(lacked, ticks)
        table.insert(out.groups, 1, lacked)
    end
    local selling = seller ~= nil and forAuction(loose, kinds) or nil
    if selling ~= nil then
        table.sort(selling.items, byName)
        settle(selling, seller, {}, who, memo)
        out.groups[#out.groups + 1] = selling
    end
    if #breaking.items > 0 then
        table.sort(breaking.items, byName)
        settle(breaking, breaks, {}, who, memo)
        out.groups[#out.groups + 1] = breaking
    end
    local mails = { byTo = {}, order = {} }
    for _, group in ipairs(out.groups) do gather(mails, group) end
    refusedLast(mails.order)
    local cap = attachmentCap()
    for _, mail in ipairs(mails.order) do out.mails = out.mails + math.ceil(#mail.stacks / cap) end
    out.next = nextOf(mails.order, cap)
    for itemId in pairs(memo.loading) do
        out.loading = true
        local request = itemCall("RequestLoadItemDataByID")
        if request ~= nil then pcall(request, itemId) end
    end
    return out
end

function BBB:MailLocalReading()
    if L.reading == nil then
        local ok, reading = pcall(L.walk)
        L.reading = ok and reading or { groups = {}, targets = {}, me = {}, mails = 0, loading = true, out = {} }
    end
    return L.reading
end

-- Reasons no mail can go at all until the player or an update changes them.
L.OFF = { adapter_disabled = true, adapter_unsupported = true }

--- How many mails stand ready, for the sidebar's count: 0 away from a mailbox, and where a press
--- could only refuse.
function BBB:MailLocalReady()
    if ask("MailboxOpen") ~= true or not self:MailLocalOffered() or L.OFF[ask("MailLocalHeld") or ""] then
        return 0
    end
    return self:MailLocalReading().mails
end

--- Read again for the click that sends, never from the last reading.
function BBB:MailLocalNext()
    L.reading = nil
    return self:MailLocalReading().next
end

-- ── The player's presses ────────────────────────────────────────────────────

function L.groupOf(id)
    for _, group in ipairs(BBB:MailLocalReading().groups) do
        if group.id == id then return group end
    end
    return nil
end

--- Pick who the kind `id` goes to, or its item `itemId` alone: a name the menu offers, the character
--- playing's own for goods that stay with it, nil to take the auction's row away. A group's pick is for
--- all of it, and takes away its items' own picks of anybody else. `empty` gives the name to every other
--- kind without one too, `sells` to the goods for auction. Answers whether it was kept.
function BBB:MailLocalPick(id, itemId, name, opts)
    local _, byTarget, me = L.targets()
    local group = L.groupOf(id)
    if group == nil then return false end
    local stays = group.name ~= nil or (group.key == L.LACKED and itemId ~= nil)
    if name ~= nil and byTarget[fold(name)] == nil
        and not (stays and me.name ~= nil and fold(me.name) == fold(name)) then
        return false
    end
    opts = type(opts) == "table" and opts or {}
    local reading = self:MailLocalReading()
    local kept = L.writePicks(function(map)
        if itemId ~= nil then
            map["i" .. itemId] = name
            return
        end
        map[id] = name
        for _, item in ipairs(id ~= L.AUCTION and group.items or {}) do
            -- One of the same name still says what the kind's does not: that nobody who lacks the good gets it.
            if map[item.id] ~= name then map[item.id] = nil end
        end
        for _, other in ipairs(opts.empty and reading.groups or {}) do
            if other.id ~= id and other.name ~= nil and other.to == nil and not other.here
                and not other.several then
                map[other.id] = name
            end
        end
        if opts.sells then map[L.AUCTION] = name end
    end)
    if kept then self:MailLocalChanged() end
    return kept
end

--- Toggle the group `id`, or its item `key` alone. Ticking a group leaves its `aside` goods as they
--- are, unless it holds nothing else. Answers whether it was stored.
function BBB:MailLocalTick(id, key)
    local group = L.groupOf(id)
    local lone = group ~= nil and group.key == L.LACKED and group.byItem[key or ""] or nil
    if group == nil or (group.key == L.LACKED and (lone == nil or #lone.stacks == 0)) then return false end
    local kept = L.writeTicks(function(map)
        if key ~= nil then
            local item = group.byItem[key]
            if item ~= nil then map[item.id] = item.ticked and "0" or (item.kept and L.KEPT or "1") end
            return
        end
        local on = group.ticked ~= "all"
        map["k" .. group.key] = not on and "0" or group.key == L.DISENCHANT and "1" or nil
        for _, item in ipairs(group.items) do
            if not on then
                map[item.id] = nil
            elseif not item.aside then
                map[item.id] = nil
            elseif group.asideOnly then
                map[item.id] = item.kept and L.KEPT or "1"
            end
        end
    end)
    if kept then self:MailLocalChanged() end
    return kept
end

--- Send `n` stacks of the item `key` of the group `id`, the fullest, more than it has for all of them: the
--- others stay, and as many units of the good are kept back from now on, on this character. A good the player
--- asks some of for is ticked. Answers whether it was kept, never for a good a Warehouse rule of the player's
--- holds, and what puts back what stood before.
function BBB:MailLocalAmount(id, key, n)
    local group = L.groupOf(id)
    local item = group and group.byItem[key] or nil
    n = number(n)
    if item == nil or item.all == nil or item.here or n == nil or n < 0 or n ~= math.floor(n) then return false end
    local stacks, units = {}, 0
    for _, list in ipairs({ item.stacks, item.back }) do
        for _, stack in ipairs(list) do stacks[#stacks + 1] = stack end
    end
    stacks = largestFirst(stacks)
    for i = n + 1, #stacks do units = units + stacks[i].count end
    local back, mark
    local kept = L.writeTicks(function(map)
        back, mark = map["b" .. key], map[item.id]
        map["b" .. key] = units > 0 and ("%.0f"):format(units) or nil
        if n > 0 and not item.ticked then map[item.id] = item.kept and L.KEPT or "1" end
    end)
    if kept then self:MailLocalChanged() end
    return kept, function()
        L.writeTicks(function(map) map["b" .. key], map[item.id] = back, mark end)
        self:MailLocalChanged()
    end
end

--- Stacks the game would not attach leave the list until the next mailbox.
function BBB:MailLocalNoteRefused(keys)
    for _, key in ipairs(type(keys) == "table" and keys or {}) do L.refused[key] = true end
    self:MailLocalChanged()
end

-- ── What moves the list ─────────────────────────────────────────────────────

--- Calls back on the frame after a change, so that a burst of them makes one call.
function L.watch(callback)
    if callable(callback) then L.watchers[#L.watchers + 1] = callback end
end

--- Calls back once the mail last sent was answered or given up on. An answer after that comes as
--- one more "confirmed" or "failed".
function L.onSettled(callback)
    if callable(callback) then L.settled[#L.settled + 1] = callback end
end

local function now() return number(BBB.ClientCall(rawget(_G, "GetTime"))) end

-- The game's own words for a refusal: the red line it showed in the same frame as its answer,
-- before or after it. Only the time tells which line that is, never the wording.
local function explain()
    local last = L.last
    if last ~= nil and last.words == nil and last.at ~= nil and last.at == L.lineAt then last.words = L.line end
end

--- What became of the mail to `name`, from MailAdapter.lua: `outcome` is a word of
--- BBB.MAIL_SEND_OUTCOMES.
function BBB:MailLocalSettled(outcome, name)
    local key = type(name) == "string" and fold(name) or nil
    if key ~= nil and outcome == "failed" then
        L.turns = L.turns + 1
        L.last = { n = L.turns, at = now() }
        L.turned[key] = L.last
        explain()
    elseif key ~= nil and outcome == "confirmed" then
        L.turned[key] = nil
    end
    for i = 1, #L.settled do pcall(L.settled[i], outcome) end
    self:MailLocalChanged()
end

function L.tell()
    L.due = nil
    for i = 1, #L.watchers do pcall(L.watchers[i]) end
end

function BBB:MailLocalChanged()
    L.reading = nil
    if L.due or #L.watchers == 0 then return end
    L.due = true
    if not BBB.ClientAfter(0, L.tell) then L.tell() end
end

-- A tick given to a kept item lasts only while it is kept: put back on the Keep list later, the
-- item stays again.
function L.keptMoved()
    local kept, db = {}, character(false)
    if db ~= nil and db.mailTicks ~= nil then
        for _, id in ipairs(ask("BagSpaceKept") or {}) do kept["i" .. id] = true end
        L.writeTicks(function(map)
            for key, mark in pairs(map) do
                if mark == L.KEPT and not kept[key] then map[key] = "1" end
            end
        end)
    end
    BBB:MailLocalChanged()
end

do
    local function changed() BBB:MailLocalChanged() end
    if type(BBB.Containers) == "table" and callable(BBB.Containers.onLockChange) then
        BBB.Containers.onLockChange(changed)
    end
    if type(BBB.BagSpace) == "table" and callable(BBB.BagSpace.onKeptChange) then
        BBB.BagSpace.onKeptChange(L.keptMoved)
    end
    ask("NeedsWatch", changed)
    local function repriced()
        if L.reading ~= nil and L.reading.priced then changed() end
    end
    ask("RegisterPriceSourcesListener", repriced)
    ask("RegisterScanSnapshotListener", repriced)
    ask("OnPreferenceChanged", repriced)
    local handlers = {
        BAG_UPDATE_DELAYED = changed, ITEM_LOCK_CHANGED = changed,
        PLAYER_ENTERING_WORLD = function(event)
            ask("MailLocalLate", event)
            L.keptMoved()
        end,
        MAIL_SHOW = function(event)
            L.refused, L.turned, L.asked, L.last = {}, {}, {}, nil
            ask("MailLocalLate", event)
            changed()
        end,
        MAIL_SEND_SUCCESS = function(event)
            L.sent = nil
            ask("MailLocalLate", event)
            changed()
        end,
        MAIL_FAILED = function(event) ask("MailLocalLate", event) end,
        UI_ERROR_MESSAGE = function(_, _, words)
            words = plain(words)
            if type(words) ~= "string" or words == "" then return end
            L.line, L.lineAt = words, now()
            explain()
        end,
        -- A refused one is no news, and reading the bags again would only ask for it again.
        GET_ITEM_INFO_RECEIVED = function(_, _, loaded)
            if loaded ~= false and L.reading ~= nil and L.reading.loading then changed() end
        end,
    }
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event, ...)
            local handler = handlers[event]
            if handler ~= nil then pcall(handler, event, ...) end
        end)
        for event in pairs(handlers) do pcall(frame.RegisterEvent, frame, event) end
    end
end
