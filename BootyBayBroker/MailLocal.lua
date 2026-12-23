-- MailLocal.lua — the Mail page's own list on Retail and WoW Forever: the crafting materials this
-- character carries, by the kind the game files them under, which of the player's characters each
-- kind goes to, and the next mail of them. Retail and WoW Forever only: `_Mainline.toc` alone lists
-- this file.
--
-- It moves nothing and reads no price: MailAdapter.lua sends, in the player's own click, exactly
-- the stacks this list showed. A mail goes to one of the player's characters on this side or to a
-- name the player allowed (`/bbb logistics allow`), never to another. Left out: a stack the player
-- locked or the game has in use, a soulbound, quest or refundable one, a tool, goods with a use
-- (enchanting's join and split on theirs, and stay), what crafts, routes and quests still need or a
-- Warehouse rule keeps in the bags, and what the player skips in every task. Goods on the Keep list
-- stand in their kind unticked.
--
-- WHO A KIND GOES TO is the player's pick, kept for the side (`db.global.mailTo`), so every character
-- of it sends by the same picks. Before one it is the last of the player's own characters to get goods
-- of that kind in a letter the player wrote by hand; an allowed name is never more than offered. One
-- item may have a pick of its own. What goes to this very character stays (`here`). A tick is this
-- character's: goods without one stay here until it is set again (the character file's `mailTicks`).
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
    TRADE_GOODS = 7, GEM = 3, ENCHANTING = 12, AUCTION = "a", DISENCHANT = "d", UNCOMMON = 2,
    -- A tick given to goods while they stood on the Keep list.
    KEPT = "k",
    VERSION = "1",
    -- Past these a choice is refused: what the player chose is never dropped to make room.
    MAX_PICKS = 200, MAX_TICKS = 400, MAX_SIDES = 12, MAX_BYTES = 8192,
    MAX_SLOTS = 400,
    reading = nil, watchers = {}, settled = {}, refused = {}, sent = nil,
    -- Whom the game refused a mail at this visit, by folded name: `{ n, at, words }`, `n` counting the
    -- refusals up, `words` the game's own. `last` the newest of them, `line` and `lineAt` the last red
    -- line the game put up and when.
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

local function fn(namespace, member, global)
    local ns = rawget(_G, namespace)
    local found = type(ns) == "table" and rawget(ns, member) or rawget(_G, global or member)
    return callable(found) and found or nil
end

local function fold(name) return BBB.FoldCase(name) end

-- ── What the player chose ───────────────────────────────────────────────────
-- Both stores are one text each, `<key>=<value>` joined by ";": a pick's key is `k<kind>`, `i<item>`,
-- `a` (who sells) or `d` (who disenchants) and its value a name; a tick's key is `k<kind>`, `ka`, `kd`
-- or `i<item>` and its value "1" for ticked, "0" for not, or L.KEPT.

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

-- The side this character's mail reaches, as its picks are filed: the region, ruleset and faction on
-- WoW Forever, whose realm names the game changes, else the realm and faction.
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

-- Write a side's picks (`change(map)`), or false past a cap or where the side cannot be named.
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
--- first, then the names the player allowed: `{ { name, class, own, disenchants } }`, the same by
--- folded name, and this character, `{ name, class, disenchants }`. A name two of the player's
--- characters share is none of them, allowed or not.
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
    for _, name in ipairs(ask("MailRecipientAllowlist", true) or {}) do
        if type(name) == "string" and byName[fold(name)] == nil and shared[fold(name)] == nil
            and ask("OwnCharacterNamed", name) == nil then
            out[#out + 1] = { name = name, own = false }
            byName[fold(name)] = out[#out]
        end
    end
    return out, byName, me
end

--- Whether the page has anyone to send to.
function BBB:MailLocalOffered()
    return #(L.targets()) > 0
end

-- ── The kinds ───────────────────────────────────────────────────────────────

-- The kind the game files an item under where the list takes it: `{ id, name, classId, subclassId }`,
-- one table a kind, or nil.
function L.kindOf(itemId, memo)
    local held = memo.kinds[itemId]
    if held ~= nil then return held or nil end
    local kind = false
    local instant = fn("C_Item", "GetItemInfoInstant")
    local ok, _, _, _, _, _, classId, subclassId = pcall(instant or error, itemId)
    classId, subclassId = ok and number(classId) or nil, ok and number(subclassId) or nil
    if classId == L.GEM then subclassId = nil end
    if classId == L.GEM or (classId == L.TRADE_GOODS and subclassId ~= nil) then
        local id = subclassId and (classId .. ":" .. subclassId) or tostring(classId)
        kind = memo.byKind[id]
        if kind == nil then
            local read = subclassId and fn("C_Item", "GetItemSubClassInfo") or fn("C_Item", "GetItemClassInfo")
            local named, name = pcall(read or error, classId, subclassId)
            name = named and plain(name) or nil
            kind = type(name) == "string" and name ~= ""
                and { id = id, name = name, classId = classId, subclassId = subclassId } or false
            memo.byKind[id] = kind
        end
    end
    memo.kinds[itemId] = kind
    return kind or nil
end

-- Whom the letters with goods of a kind went to that the player wrote in the game's own window, newest
-- first, by kind: read once, and again after each letter sent. A letter one of the addon's lists made
-- says nothing of whom other goods are meant for.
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

-- The first of `parties`, addresses as the letters bore them, that is one of the player's own
-- characters the list may send to.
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

-- ── One stack ───────────────────────────────────────────────────────────────

-- The name a link bears, without the quality mark a crafted reagent's draws in it on Retail.
local function nameOf(link)
    local name = type(link) == "string" and link:match("|h%[(.-)%]|h") or nil
    if name == nil then return nil end
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", ""):match("^%s*(.-)%s*$")
    return name ~= "" and name or nil
end

-- What the player or the game holds the stack back by, as a word of `reading.out`, or nil: the game has a
-- stack in use while it is attached, and one this page attached is still its own to send. A read that
-- answers nothing it should have is a no.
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

-- A stack stays, for the reason `why`: a material is counted, other goods never stood to go.
local function leave(kind, why, memo)
    if kind ~= nil then memo.out[why] = (memo.out[why] or 0) + 1 end
    return nil
end

-- Which item and version the slot's link names, for the list and the send lane alike: `version` nil
-- for the plain item, `whole` where all of the link was read, `stackKey` the two as one key.
local function nameVersion(record)
    local id, version, readable = BBB.Containers.LinkVersionText(record.link)
    record.version, record.whole = version, readable and id == record.itemId
    record.stackKey = "i:" .. record.itemId .. (version and ":" .. version or "")
end

-- Whether the stack is one to auction, by the one answer for it, asked only once a seller is picked.
function L.sells(itemId, bag, slot, memo)
    return memo.seller and ask("StackSellAdvice", itemId, bag, slot) == "auction"
end

-- A slot's record as a stack of the list.
local function stackOf(record, more)
    local stack = { bag = record.bag, slot = record.slot, itemId = record.itemId, version = record.version,
        link = record.link, key = record.stackKey, count = record.count, quality = record.quality,
        name = nameOf(record.link) or tostring(record.itemId) }
    for key, value in pairs(more or {}) do stack[key] = value end
    return stack
end

-- The carried stack at (bag, slot) as the list takes it: `{ bag, slot, itemId, version, link, key,
-- count, quality, name, kind, use, kept }`; nil for an empty slot and a stack it leaves out. `kind` is
-- nil for goods of no kind listed, which only the auction's row may take.
function L.stack(api, bag, slot, memo)
    -- Quietly: a slot the game hides something of is left out alone.
    local record = BBB.Containers.readSlot(api, bag, slot, nil, true)
    if record == nil or record.itemId == nil then return nil end
    memo.carried[record.itemId] = (memo.carried[record.itemId] or 0) + record.count
    nameVersion(record)
    if memo.greens ~= nil and plain(record.quality) == L.UNCOMMON then memo.greens[#memo.greens + 1] = record end
    local kind = L.kindOf(record.itemId, memo)
    if kind == nil and not L.sells(record.itemId, bag, slot, memo) then return nil end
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
    if use and kind ~= nil and kind.subclassId ~= L.ENCHANTING then
        if not L.sells(record.itemId, bag, slot, memo) then return leave(kind, "use", memo) end
        kind = nil
    end
    return stackOf(record, { kind = kind, use = use, kept = piece.kept ~= false })
end

-- The stacks that may go once the player's Warehouse rules have what they keep in the bags (`memo.rules`):
-- of such an item the largest stay, as few as cover it with what stays for another reason, as needed
-- ones do (Needs.lua). Asked once over all that may go, whichever row it stands in.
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

-- ── The reading ─────────────────────────────────────────────────────────────

local function byName(a, b)
    if a.name ~= b.name then return a.name < b.name end
    return tostring(a.id) < tostring(b.id)
end

-- `key` what tells an item of a group from the others: its id, and for goods of no kind the version
-- beside it.
local function fileItem(group, stack)
    local key = stack.itemId
    if stack.kind == nil and stack.version ~= nil then key = key .. ":" .. stack.version end
    local item = group.byItem[key]
    if item == nil then
        -- `aside`: goods the player's own press alone ticks, the Keep list's and, for auction, what has
        -- a use (potions, food).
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

-- Whom `pick` names: one of the characters offered, or true for this one.
local function whose(pick, who)
    local key = pick and fold(pick) or nil
    return key and (who.byName[key] or (key == who.me and true)) or nil
end

-- Each item's tick and character, and the group's own words for both, by the goods that may go:
-- `ticked` "all", "some" or "none", an unticked `aside` item not counted (`part` says that one stays
-- beside goods that go); `count` the stacks that go, or all of them where none does; `waits` where none
-- is ticked and the player did not say so; `to` the one character its ticked goods go to, `several`
-- where they go to more than one; `here` where all of it is this character's own.
local function settle(group, own, ticks, picks, who)
    local on, off, aside, waits = 0, 0, 0, false
    local chosen = ticks["k" .. group.key]
    local groupOff = chosen == "0" or (group.key == L.DISENCHANT and chosen ~= "1")
    local target, several, staying = nil, false, 0
    group.count = 0
    for _, item in ipairs(group.items) do
        -- Only a tick given while it was kept sends a kept item.
        local mark = ticks[item.id]
        item.mark = mark
        item.ticked = mark == L.KEPT or (mark == "1" and not item.kept)
            or (mark == nil and not groupOff and not item.aside)
        -- An item picked for somebody who is gone waits for a pick of its own, not the kind's.
        local pick, to = picks[item.id], own
        if pick ~= nil then to = whose(pick, who) end
        item.here = to == true
        item.to = to ~= true and to or nil
        if item.here then
            staying = staying + 1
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
    if on == 0 then group.count = group.stacks end
    group.part, group.waits = on > 0 and aside > 0, on == 0 and waits
    several = several or (on > 0 and staying > 0)
    group.here = staying == #group.items
    group.ticked = on == 0 and "none" or off > 0 and "some" or "all"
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

-- The stacks a sale would take, by the one answer for a stack (BBB:StackSellAdvice), less the goods
-- the kinds send or keep here. A material with no character is among them, unticked by its own box too,
-- but not where its whole kind is.
local function forAuction(loose, kinds)
    local group = newGroup(L.AUCTION, nil)
    for _, stack in ipairs(loose) do
        local kind = stack.kind and kinds[stack.kind.id] or nil
        local item = kind and kind.byItem[stack.itemId] or nil
        if not stack.breaks and not stack.kept and (item == nil or (item.to == nil and not item.here
            and (item.ticked or item.mark == "0")
            and L.sells(stack.itemId, stack.bag, stack.slot, { seller = true }))) then
            fileItem(group, stack)
        end
    end
    return #group.items > 0 and group or nil
end

-- Who breaks the player's greens down: the one picked, else the last seen who can; nil while nobody
-- else is known to, or this character is not known to be unable to.
local function breaker(targets, byTarget, me, picks)
    if me.disenchants ~= false or type(BBB.DestroyLocal) ~= "table" then return nil end
    local picked = picks[L.DISENCHANT] and byTarget[fold(picks[L.DISENCHANT])] or nil
    if picked ~= nil and picked.disenchants then return picked end
    for _, target in ipairs(targets) do
        if target.disenchants then return target end
    end
    return nil
end

-- The greens for it, by the Destroy page's own rule for a character that can, as stacks of the list.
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

-- One group's stacks into the mails they make, in the list's order.
local function gather(out, group)
    for _, item in ipairs(group.items) do
        if item.ticked and item.to ~= nil then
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

-- Whom the game refused at this visit comes after the others, the one refused last at the end: a refused
-- mail holds up none of the rest, and is asked again once only such are left.
local function refusedLast(order)
    for i, mail in ipairs(order) do
        mail.place = i + #order * (mail.to.turned and mail.to.turned.n or 0)
    end
    table.sort(order, function(a, b) return a.place < b.place end)
end

-- The next mail: the first character the list names, and the first stacks for it up to a mail's
-- twelve, its subject the first stack's name as the game's own window writes one. `lit` the rows it
-- takes something from.
local function nextOf(order, cap)
    local first = order[1]
    if first == nil then return nil end
    local mail = { recipient = first.to.name, class = first.to.class, own = first.to.own, stacks = {}, lit = {} }
    for i = 1, math.min(cap, #first.stacks) do
        local entry = first.stacks[i]
        mail.stacks[i] = entry.stack
        mail.lit[entry.item.rowId], mail.lit[entry.group.id] = true, true
    end
    local head = mail.stacks[1]
    mail.subject = head.count > 1 and ("%s (%d)"):format(head.name, head.count) or head.name
    return mail
end

--- The list as the bags hold it now: `{ groups = { group }, next, mails, targets, me, seller, out, priced,
--- loading }`. A group is a kind of material, by name, then the goods for auction (`key` "a", `name` nil)
--- and those to disenchant ("d"): `{ id, key, name, items = { { id, key, rowId, itemId, version, name,
--- link, quality, count, stacks, ticked, to, here, aside } }, stacks, count, ticked, part, waits, to, here,
--- several }`. `next` is the mail Send next makes, `mails` how many are ready, `me` this character, `seller`
--- who sells (true for this one, nil where the pick names nobody any more), `out` the stacks of materials
--- that stay, by reason, `priced` true while a row rests on prices, `loading` true while the client still
--- owes an item.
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
    -- With what crafts and quests need unread, or what the player's rules keep, nothing may go. Where
    -- nothing is needed Needs.lua answers nil; where no rule keeps anything the rules are an empty map.
    local known, needs, rules = true, nil, {}
    if callable(BBB.NeededStacks) then known, needs = pcall(BBB.NeededStacks, BBB) end
    if callable(BBB.WarehouseKeepsInBags) then rules = ask("WarehouseKeepsInBags") end
    if not known or type(rules) ~= "table" or type(needs) == "table" and needs.unread == true then
        out.loading = true
        return out
    end
    local breaks = breaker(targets, byTarget, me, picks)
    out.priced = seller ~= nil or breaks ~= nil
    local memo = { greens = breaks and {} or nil, gear = BBB.BoundGear.newMemo(), kinds = {}, byKind = {},
        own = {}, loading = {}, carried = {}, out = out.out, seller = seller ~= nil, rules = rules,
        attached = ask("MailLocalAttached") or {},
        needed = type(needs) == "table" and type(needs.kept) == "table" and needs.kept or {} }
    local kinds, loose = {}, {}
    for _, bag in ipairs(C.carriedBags()) do
        for slot = 1, C.slotCountOf(api, bag, L.MAX_SLOTS, true) do
            loose[#loose + 1] = L.stack(api, bag, slot, memo)
        end
    end
    for _, stack in ipairs(breaks and toBreak(api, memo) or {}) do loose[#loose + 1] = stack end
    loose = L.pastRules(loose, memo)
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
        if pick == nil then own = L.lastOwn(sent[group.key], who, memo) end
        settle(group, own, ticks, picks, who)
    end
    table.sort(out.groups, byName)
    local selling = seller ~= nil and forAuction(loose, kinds) or nil
    if selling ~= nil then
        table.sort(selling.items, byName)
        settle(selling, seller, ticks, {}, who)
        out.groups[#out.groups + 1] = selling
    end
    if #breaking.items > 0 then
        table.sort(breaking.items, byName)
        settle(breaking, breaks, ticks, {}, who)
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
        local request = fn("C_Item", "RequestLoadItemDataByID")
        if request ~= nil then pcall(request, itemId) end
    end
    return out
end

--- The list, read once until something it rests on changes.
function BBB:MailLocalReading()
    if L.reading == nil then
        local ok, reading = pcall(L.walk)
        L.reading = ok and reading or { groups = {}, targets = {}, me = {}, mails = 0, loading = true, out = {} }
    end
    return L.reading
end

-- What stands in every mail's way until the player or an update changes it, where all else passes.
L.OFF = { adapter_disabled = true, adapter_unsupported = true }

--- How many mails of the list one press each would send now, for the sidebar's count and the page the
--- window opens on: 0 away from a mailbox, and where a press could only refuse.
function BBB:MailLocalReady()
    if ask("MailboxOpen") ~= true or not self:MailLocalOffered() or L.OFF[ask("MailLocalHeld") or ""] then
        return 0
    end
    return self:MailLocalReading().mails
end

--- The next mail read from the bags this moment, for the click that sends it.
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
--- all of it, its items' own picks included. `empty` gives the name to every other kind without one
--- too, `sells` to the goods for auction. Answers whether it was kept.
function BBB:MailLocalPick(id, itemId, name, opts)
    local _, byTarget, me = L.targets()
    local group = L.groupOf(id)
    if group == nil then return false end
    if name ~= nil and byTarget[fold(name)] == nil
        and not (group.name ~= nil and me.name ~= nil and fold(me.name) == fold(name)) then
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
        if id ~= L.AUCTION then
            for _, item in ipairs(group.items) do map[item.id] = nil end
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

--- Press the tick of the group `id`, or of its item `key` alone. A group that is not wholly ticked
--- is ticked, its `aside` goods left as they are unless it holds nothing else; one that is, unticked.
--- Answers whether it was kept.
function BBB:MailLocalTick(id, key)
    local group = L.groupOf(id)
    if group == nil then return false end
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

--- The stacks the game would not attach, by their keys: they leave the list until the next mailbox.
function BBB:MailLocalNoteRefused(keys)
    for _, key in ipairs(type(keys) == "table" and keys or {}) do L.refused[key] = true end
    self:MailLocalChanged()
end

-- ── What moves the list ─────────────────────────────────────────────────────

--- `fn()` on the frame after something the list rests on changed.
function L.watch(callback)
    if callable(callback) then L.watchers[#L.watchers + 1] = callback end
end

--- `fn(outcome)` once the game answered the mail the list last sent, or was given up on; an answer
--- after that comes as one more "confirmed" or "failed".
function L.onSettled(callback)
    if callable(callback) then L.settled[#L.settled + 1] = callback end
end

local function now() return number(BBB.ClientCall(rawget(_G, "GetTime"))) end

-- The game's own words for a refusal: the red line it put up in the frame of its answer, before that or
-- after. Its moment says which line that is, never its wording.
local function explain()
    local last = L.last
    if last ~= nil and last.words == nil and last.at ~= nil and last.at == L.lineAt then last.words = L.line end
end

--- What became of that mail, from the send lane (MailAdapter.lua): a word of BBB.MAIL_SEND_OUTCOMES, and
--- whom it was for.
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

--- Something the list rests on changed: it is read anew the next time it is asked for.
function BBB:MailLocalChanged()
    L.reading = nil
    if L.due or #L.watchers == 0 then return end
    L.due = true
    if not BBB.ClientAfter(0, L.tell) then L.tell() end
end

-- A tick given while its item was kept lasts as long as that: off the list and on it again, the item
-- stays once more.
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
    ask("OnPreferenceChanged", repriced)
    local handlers = {
        BAG_UPDATE_DELAYED = changed, ITEM_LOCK_CHANGED = changed,
        PLAYER_ENTERING_WORLD = function(event)
            ask("MailLocalLate", event)
            L.keptMoved()
        end,
        MAIL_SHOW = function(event)
            L.refused, L.turned, L.last = {}, {}, nil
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
        GET_ITEM_INFO_RECEIVED = function()
            if L.reading ~= nil and L.reading.loading then changed() end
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
