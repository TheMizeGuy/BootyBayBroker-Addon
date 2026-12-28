-- Retail's auction house compares item levels in occupied slots. A price key gives no stat
-- amounts: only the link of that version can say what changes for the active specialization.
local _, BBB = ...
local U = {}
BBB.RetailUpgrades = U

local plain = BBB.PlainValue
local MAIN = { [1] = "ITEM_MOD_STRENGTH_SHORT", [2] = "ITEM_MOD_AGILITY_SHORT", [4] = "ITEM_MOD_INTELLECT_SHORT" }
local SLOTS = BBB.BoundGear.SLOTS
local RANGED = { INVTYPE_RANGED = true, INVTYPE_RANGEDRIGHT = true }
local MAIN_HAND = { 16 }
local SINGLE = { INVTYPE_WEAPON = true, INVTYPE_WEAPONMAINHAND = true, INVTYPE_WEAPONOFFHAND = true }

local function whole(value, low, high)
    value = plain(value)
    if type(value) == "number" and value >= low and value <= high and value == math.floor(value) then return value end
end

local function word(value)
    value = plain(value)
    if type(value) == "string" and value ~= "" then return value end
end

local function read(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, ...)
    if ok then return plain(value) end
end

local function item(fn, ...)
    local api = _G.C_Item
    if type(api) == "table" then return read(api[fn], ...) end
end

function U.available()
    local items, player = _G.C_Item, _G.C_PlayerInfo
    return type(BBB.RetailVariantItemIds) == "function" and type(BBB.RetailVariantKeys) == "function"
        and type(BBB.RetailVariantKey) == "function" and type(BBB.RetailVariantItemId) == "function"
        and type(items) == "table" and type(items.IsEquippableItem) == "function"
        and type(items.GetItemInfoInstant) == "function" and type(items.GetItemInfo) == "function"
        and type(items.GetDetailedItemLevelInfo) == "function" and type(_G.GetInventoryItemLink) == "function"
        and type(player) == "table" and type(player.CanUseItem) == "function"
end

local function profile()
    local level = whole(read(_G.UnitLevel, "player"), 1, 255)
    if not level then return nil end
    local me = { level = level, worn = {} }
    local specs = _G.C_SpecializationInfo
    if type(specs) == "table" then
        local spec = whole(read(specs.GetSpecialization), 1, 32)
        if spec then
            local ok, id, name, _, _, _, stat = pcall(specs.GetSpecializationInfo, spec)
            if ok then
                me.spec = whole(id, 1, 65535)
                if me.spec then me.name, me.stat = word(name), MAIN[plain(stat)] end
            end
        end
    end
    return me
end

local function piece(ref)
    local ok, id, _, _, loc, _, class, sub = pcall(_G.C_Item.GetItemInfoInstant, ref)
    if not ok then return nil end
    id, loc, class, sub = whole(id, 1, 4294967295), word(loc), plain(class), whole(sub, 0, 255)
    if not id or not sub or not (SLOTS[loc] or RANGED[loc]) then return nil end
    if class == 4 and sub ~= 5 or class == 2 and sub ~= 20 then
        return { id = id, loc = loc, class = class, sub = sub }
    end
end

local function worn(me, slot)
    if me.worn[slot] ~= nil then return me.worn[slot] or nil end
    me.worn[slot] = false
    local found, raw = pcall(_G.GetInventoryItemLink, "player", slot)
    local link = found and word(raw)
    local gear = link and piece(link)
    if not gear then
        if not found or type(raw) ~= "nil" then me.unread = true end
        return nil
    end
    local ok, level, preview = pcall(_G.C_Item.GetDetailedItemLevelInfo, link)
    if not ok or plain(preview) ~= false or not whole(level, 1, 65535) then
        me.unread = true
        return nil
    end
    gear.level, gear.link, gear.slot = plain(level), link, slot
    me.worn[slot] = gear
    return gear
end

-- Keep the same hand layout. A two-hander cannot be valued as a replacement for one of
-- two one-handers, and an empty off hand is no evidence that the character can dual wield.
local function fits(gear, was)
    if gear.class ~= was.class then return false end
    local loc, old = gear.loc, was.loc
    if SINGLE[loc] then return SINGLE[old] end
    if RANGED[loc] or RANGED[old] then return RANGED[loc] and RANGED[old] end
    if loc ~= old and SLOTS[loc][1] ~= SLOTS[old][1] then return false end
    if (loc == "INVTYPE_2HWEAPON") ~= (old == "INVTYPE_2HWEAPON") then return false end
    if loc == "INVTYPE_SHIELD" or loc == "INVTYPE_HOLDABLE" then return loc == old end
    if gear.class == 4 and gear.loc ~= "INVTYPE_CLOAK" then return gear.sub == was.sub end
    return true
end

local function limit(ref)
    local readLimit = _G.C_Item.GetItemUniqueness
    if type(readLimit) ~= "function" then return nil end
    local ok, group, count = pcall(readLimit, ref)
    if not ok or type(group) ~= "nil" and plain(group) == nil then return false end
    return whole(group, 1, 4294967295), whole(count, 1, 255)
end

local function replacement(me, gear, ref)
    local slots = RANGED[gear.loc] and MAIN_HAND or SLOTS[gear.loc]
    local best, same
    for _, slot in ipairs(slots) do
        local was = worn(me, slot)
        if was and fits(gear, was) then
            -- Do not suggest keeping another copy in the paired slot.
            if was.id == gear.id then same = was end
            if not best or was.level < best.level then best = was end
        end
    end
    if not best or not ref then return best end
    local group, maximum = limit(ref)
    if group == false then return nil end
    if not group then return same or best end
    if not maximum then return nil end
    local match, held = nil, 0
    for slot = 1, 17 do
        local other = slot ~= 4 and worn(me, slot)
        if other then
            if other.group == nil then
                local part = limit(other.link)
                if part == false then return nil end
                other.group = part or false
            end
            if group == other.group then
                held = held + 1
                for _, place in ipairs(slots) do
                    if slot == place and fits(gear, other) and (not match or other.level < match.level) then
                        match = other
                    end
                end
            end
        end
    end
    -- A hidden piece can spend the last allowed copy even outside the candidate's slots.
    if me.unread then return nil end
    if held >= maximum then return match end
    return same or best
end

local function usable(me, gear, ref)
    local ok, name, link, _, _, minimum = pcall(_G.C_Item.GetItemInfo, ref)
    if not ok or not word(name) then return nil end
    minimum = whole(minimum, 0, 255)
    if not minimum or minimum > me.level or item("IsEquippableItem", ref) ~= true
        or item("IsCosmeticItem", ref) == true or read(_G.C_PlayerInfo.CanUseItem, gear.id) ~= true then return false end
    local specs = me.spec and item("GetItemSpecInfo", ref)
    if type(specs) == "table" and #specs > 0 then
        local matches = false
        for _, spec in ipairs(specs) do
            if plain(spec) == me.spec then matches = true break end
        end
        if not matches then return false end
    end
    return true, word(link)
end

-- An absent stat is unknown, never zero. A piece that names another primary stat alone
-- or gives less of this one is kept off the list when the item's exact link says so.
local function amounts(me, was, link, row)
    if not me.stat or not link then return true end
    local stats = item("GetItemStats", link)
    if type(stats) ~= "table" then return true end
    local amount = whole(stats[me.stat], 0, 2147483647)
    if not amount or amount == 0 then
        for _, tag in pairs(MAIN) do
            if tag ~= me.stat and whole(stats[tag], 1, 2147483647) then return false end
        end
    end
    if not amount then return true end
    local before = item("GetItemStats", was.link)
    before = type(before) == "table" and whole(before[me.stat], 0, 2147483647) or nil
    if before and amount < before then return false end
    row.stat, row.main, row.wornMain = word(rawget(_G, me.stat)), amount, before
    return true
end

local function levelOf(id, key)
    if type(key) ~= "string" or BBB.RetailVariantItemId(key) ~= id then return nil end
    return tonumber(key:match("^g:%d+:(%d+):"))
end

local function comparison(me, was, id, key, level, link, at)
    if not level or level <= was.level or not at then return nil end
    local quote = BBB:ItemPriceQuote(id, nil, key)
    if type(quote) ~= "table" or quote.variantExact ~= true or quote.fromPeer or quote.notListed
        or quote.ownBuyoutUnsupported or not whole(quote.ownBuyout, 1, 10 ^ 12)
        or not whole(quote.ownAsOf, 1, at) or at - quote.ownAsOf >= BBB.HELD_VERDICT_MAX_AGE_SECONDS then return nil end
    local row = { itemId = id, retailKey = key, link = link, slot = was.slot, itemLevel = level, wornLevel = was.level,
        worn = was.link, wornId = was.id, gain = level - was.level, buyout = quote.ownBuyout, at = quote.ownAsOf,
        ownAsOf = quote.ownAsOf, ownSource = quote.ownSource, ownFromScan = quote.ownFromScan == true }
    if amounts(me, was, link, row) then return row end
end

-- Inside the player's click too. The item level, spec, equipped slot and live version may
-- all have changed since the row appeared.
function U.live(row, link, houseKey)
    link = word(link)
    if not U.available() or not link or BBB.RetailVariantKey(link, houseKey) ~= row.retailKey then return nil end
    local me, gear = profile(), piece(link)
    if not me or not gear or gear.id ~= row.itemId or not usable(me, gear, link) then return nil end
    local was = replacement(me, gear, link)
    if not was then return nil end
    return comparison(me, was, gear.id, row.retailKey, levelOf(gear.id, row.retailKey), link, BBB:ServerNow())
end

-- Work a few milliseconds at a time, with a count limit where the client clock is absent.
local function step(job)
    job.steps = job.steps + 1
    local now = read(_G.debugprofilestop)
    if job.steps >= 80 or type(now) == "number" and type(job.start) == "number" and now - job.start >= 2 then
        coroutine.yield(0)
    end
end

local function consider(job, gear, keys)
    local ok, cached = usable(job.me, gear, gear.id)
    if ok == nil then job.list.unjudged = job.list.unjudged + 1 end
    if not ok then return end
    local was = replacement(job.me, gear, gear.id)
    if not was then return end
    local cachedKey = cached and BBB.RetailVariantKey(cached)
    for _, key in ipairs(keys) do
        step(job)
        local row = comparison(job.me, was, gear.id, key, levelOf(gear.id, key),
            key == cachedKey and cached or nil, job.now)
        if row then job.list.rows[#job.list.rows + 1] = row end
    end
end

-- Ask only for items with a higher-level version, in bounded batches.
local function collect(job)
    local ids, keys, waiting = {}, {}, {}
    local list = job.list
    local n = BBB:RetailVariantItemIds(ids)
    if not n or n == 0 then list.why = "prices" return end
    for i = 1, n do
        step(job)
        local id = ids[i]
        local gear = id ~= 82800 and piece(id)
        local was = gear and gear.id == id and replacement(job.me, gear)
        if was then
            local versions = {}
            local count = BBB:RetailVariantKeys(id, keys) or 0
            for j = 1, count do
                step(job)
                if (levelOf(id, keys[j]) or 0) > was.level then versions[#versions + 1] = keys[j] end
            end
            if #versions > 0 then
                if item("IsItemDataCachedByID", id) == false then
                    waiting[#waiting + 1] = { gear, versions }
                else
                    consider(job, gear, versions)
                end
            end
        end
    end
    local outstanding, stale = 0, 0
    while stale < 40 do
        if #waiting == 0 then return end
        local kept, asks = {}, 0
        for _, entry in ipairs(waiting) do
            step(job)
            local id = entry[1].id
            if item("IsItemDataCachedByID", id) == true then
                if entry.asked then outstanding = outstanding - 1 end
                consider(job, entry[1], entry[2])
            else
                if not entry.asked and asks < 24 and outstanding < 120 then
                    item("RequestLoadItemDataByID", id)
                    entry.asked, asks, outstanding = true, asks + 1, outstanding + 1
                end
                kept[#kept + 1] = entry
            end
        end
        stale = #kept < #waiting and 0 or stale + 1
        waiting = kept
        if #waiting > 0 then coroutine.yield(0.25) end
    end
    list.unjudged = list.unjudged + #waiting
end

local current

function U.cancel()
    if current then current.list.state, current = "stopped", nil end
end

function U.list(changed)
    U.cancel()
    local me = U.available() and profile()
    local list = { rows = {}, state = "done", unjudged = 0, spec = me and me.name }
    if not me then list.why = "unread" return list end
    local job = { me = me, list = list, now = BBB:ServerNow(), shown = 0 }
    local co = coroutine.create(function() collect(job) end)
    current, list.state = job, "reading"
    local function turn()
        if current ~= job then return end
        if BBB.ClientInCombat() then
            if BBB.ClientAfter(1, turn) then return end
        else
            job.start, job.steps = read(_G.debugprofilestop), 0
            local ok, delay = coroutine.resume(co)
            if not ok then
                BBB.ClientFault(delay)
                list.why, list.rows = "fault", {}
            elseif coroutine.status(co) ~= "dead" and BBB.ClientAfter(delay, turn) then
                if delay > 0 and changed and #list.rows > job.shown then
                    job.shown = #list.rows
                    changed(list)
                end
                return
            end
        end
        current, list.state = nil, "done"
        if me.unread and not list.why then list.why = "unread" end
        if changed then changed(list) end
    end
    turn()
    return list
end
