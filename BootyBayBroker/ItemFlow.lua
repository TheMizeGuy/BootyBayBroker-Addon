-- Watches where the character's items come from and where they go, and only where the player agreed to
-- `item_history`. It only reads, and never keeps another character's name.

local _, BBB = ...

local IF = {
    -- The player's own loot lines may arrive this long after the loot window opened.
    LOOT_ATTRIBUTION_SECONDS = 90,
    MAX_RECENT_SESSIONS = 4,
    -- How long after a turn-in its rewards and handed-in items still count as the quest's.
    QUEST_WINDOW_SECONDS = 10,
    -- How long a delete, a sent mail or a take waits for the bags to change.
    SETTLE_SECONDS = 10,
    -- How long after a cast a loot window or bag change may be that cast's.
    CAST_WINDOW_SECONDS = 10,
    MAX_SLOTS = 4096,
    MAX_LOOT_SLOTS = 64,
    MAX_TRADE_SLOTS = 6,
    MAX_SEND_ATTACHMENTS = 12,
    MAX_RECEIVE_ATTACHMENTS = 16,
    -- By spell id: Disenchant, Milling, Prospecting.
    SALVAGE_SPELLS = { [13262] = "disenchant", [51005] = "mill", [31252] = "prospect" },
    -- `Enum.LootSlotType.Item`.
    LOOT_SLOT_ITEM = 1,
    sessions = {},
    hooked = {},
    -- Windows open now (merchant, bank, mail, trade) where an item can leave the bags without being
    -- destroyed.
    away = {},
}

local function callable(value) return type(value) == "function" end

-- Nil for a secret value, which may not be compared or stored.
function IF.plain(value)
    local predicate = rawget(_G, "issecretvalue")
    if callable(predicate) then
        local ok, flagged = pcall(predicate, value)
        if not ok or flagged then return nil end
    end
    return value
end

local function pack(...) return { n = select("#", ...), ... } end

function IF.call(fn, ...)
    if not callable(fn) then return nil end
    local results = pack(pcall(fn, ...))
    if not results[1] then return nil end
    local out = { n = results.n - 1 }
    for i = 2, results.n do out[i - 1] = results[i] end
    return out
end

function IF.first(fn, ...)
    local results = IF.call(fn, ...)
    return results and results[1] or nil
end

function IF.count(value, ceiling)
    local n = tonumber(value)
    if not n or n ~= n or n < 1 or n > (ceiling or 1000000) then return nil end
    return math.floor(n)
end

function IF.now()
    local ok, seconds = pcall(BBB.ServerNow, BBB)
    if not ok or type(seconds) ~= "number" or seconds ~= seconds then return nil end
    return seconds
end

function IF.armed()
    local ok, armed = pcall(BBB.ItemFlowArmed, BBB)
    return ok and armed == true
end

function IF.record(kind, details)
    if not callable(BBB.RecordItemFlowObservation) then return false end
    local ok, stored = pcall(BBB.RecordItemFlowObservation, BBB, kind, details)
    return ok and stored == true
end

function IF.linkId(link)
    link = IF.plain(link)
    if type(link) ~= "string" then return nil end
    local parse = BBB.Containers and BBB.Containers.ParseItemLink
    if not callable(parse) then return nil end
    local ok, id = pcall(parse, link)
    if not ok then return nil end
    return IF.count(id, 2147483647)
end

-- Units in the bags of each id asked for, or nil where a slot would not answer: its item would
-- count as gone.
function IF.carried(ids)
    local counts = {}
    for id in pairs(ids) do counts[id] = 0 end
    local containers = BBB.Containers
    if type(containers) ~= "table" then return nil end
    local api = containers.readApi()
    if api == nil then return nil end
    local walked, record = 0, {}
    for _, bag in ipairs(containers.carriedBags()) do
        local slots = containers.slotCountOf(api, bag, IF.MAX_SLOTS)
        for slot = 1, slots do
            walked = walked + 1
            if walked > IF.MAX_SLOTS then return counts end
            local held, unreadable = containers.readSlot(api, bag, slot, record)
            if unreadable then return nil end
            if held and held.itemId and counts[held.itemId] ~= nil then
                counts[held.itemId] = counts[held.itemId] + held.count
            end
        end
    end
    return counts
end

-- Keeps only a creature's or object's id from a GUID, and nothing of a player's.
function IF.parseGuid(guid)
    guid = IF.plain(guid)
    if type(guid) ~= "string" then return nil end
    local kind, id = guid:match("^(%a+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)%-[^-]*$")
    if kind == "Creature" or kind == "Vehicle" then return "creature", tonumber(id) end
    if kind == "GameObject" then return "object", tonumber(id) end
    if guid:match("^Item%-") then return "item", nil end
    return nil
end

-- The roster spells realms without spaces, hyphens or dots.
function IF.realmKey(realm)
    if type(realm) ~= "string" then return nil end
    local key = BBB.FoldCase((realm:gsub("[%s%-%.]", "")))
    if key == "" then return nil end
    return key
end

-- A character name has no hyphen but a realm name may, so split at the first. On WoW Forever one
-- side's characters stand under several realm names, so `BBB:IsOwnCharacter` is asked before the
-- roster.
function IF.ownCharacter(name)
    name = IF.plain(name)
    if type(name) ~= "string" or name == "" then return false end
    local lowered = BBB.FoldCase(name)
    local bare, suffix = lowered:match("^([^%-]+)%-(.*)$")
    bare = bare or lowered
    local here = IF.realmKey(IF.first(BBB.GetUploadRealmName, BBB))
    local realm = here
    if suffix then realm = IF.realmKey(suffix) end
    local player = BBB:GetPlayerName()
    if type(player) == "string" and BBB.FoldCase(player) == bare
        and (suffix == nil or (realm ~= nil and realm == here)) then
        return true
    end
    if type(BBB.IsOwnCharacter) == "function" and BBB:IsOwnCharacter(name) then return true end
    local db = BBB.db
    local roster = db and db.global and db.global.characters
    if type(roster) ~= "table" then return false end
    local region = IF.first(BBB.GetUploadRegionKey, BBB)
    if type(region) ~= "string" or realm == nil then return false end
    local prefix = BBB.FoldCase(region .. "/")
    for key in pairs(roster) do
        if type(key) == "string" then
            local lowkey = BBB.FoldCase(key)
            if lowkey:sub(1, #prefix) == prefix then
                local keyRealm, own = lowkey:sub(#prefix + 1):match("^([^/]*)/(.*)$")
                if own == bare and IF.realmKey(keyRealm) == realm then return true end
            end
        end
    end
    return false
end

-- ── The player's own loot lines ─────────────────────────────────────────────

-- Turns one of the client's own loot strings into a pattern, so it works in every language.
function IF.pattern(global)
    local template = rawget(_G, global)
    if type(template) ~= "string" or template == "" then return nil end
    local escaped = template:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    escaped = escaped:gsub("%%%%s", "(.+)"):gsub("%%%%d", "(%%d+)")
    return "^" .. escaped .. "$"
end

-- The strings with a count come first: the plain ones would take "x5" into the link.
function IF.parseSelfLoot(text)
    text = IF.plain(text)
    if type(text) ~= "string" then return nil end
    for _, pair in ipairs({
        { "LOOT_ITEM_SELF_MULTIPLE", true }, { "LOOT_ITEM_PUSHED_SELF_MULTIPLE", true },
        { "LOOT_ITEM_SELF", false }, { "LOOT_ITEM_PUSHED_SELF", false },
    }) do
        local pattern = IF.pattern(pair[1])
        if pattern then
            local link, qty = text:match(pattern)
            local id = IF.linkId(link)
            if id then
                return id, pair[2] and IF.count(qty) or 1
            end
        end
    end
    return nil
end

-- ── Loot windows ────────────────────────────────────────────────────────────

function IF.recentCast(now)
    local cast = IF.cast
    if cast == nil or now == nil or now - cast.at > IF.CAST_WINDOW_SECONDS then return nil end
    return cast
end

function IF.guidItemId(guid)
    local ns = rawget(_G, "C_Item")
    if type(ns) ~= "table" or not callable(ns.GetItemIDByGUID) then return nil end
    return IF.count(IF.plain(IF.first(ns.GetItemIDByGUID, guid)), 2147483647)
end

-- A salvaged item and an opened container both give a loot window whose source is an item: it is
-- the salvage's while a salvage cast has no yield yet. The input leaves the bags only as that
-- window closes, so the GUID names it first.
function IF.itemSource(guid, now)
    local cast = IF.recentCast(now)
    local closed = cast and (cast.yielded or cast.lineYield)
    if cast and cast.reason and not closed then
        IF.salvageInput(cast)
        if cast.inputId == nil then cast.inputId = IF.guidItemId(guid) end
        if not cast.inputBooked then cast.awaitingInput = true end
        return { kind = "salvage", id = cast.inputId, cast = cast }
    end
    local id = IF.guidItemId(guid)
    if (cast == nil or closed) and id ~= nil then IF.opened = { id = id, at = now } end
    return { kind = "item", id = id }
end

function IF.unitNameFor(guid)
    for _, unit in ipairs({ "mouseover", "target" }) do
        local seen = IF.plain(IF.first(rawget(_G, "UnitGUID"), unit))
        if seen ~= nil and seen == IF.plain(guid) then
            return IF.plain(IF.first(rawget(_G, "UnitName"), unit))
        end
    end
    return nil
end

function IF.readSource(guid, now, fishing)
    if fishing then return { kind = "fishing" } end
    local kind, id = IF.parseGuid(guid)
    if kind == "creature" then
        return { kind = "creature", id = id, name = IF.unitNameFor(guid) }
    elseif kind == "object" then
        -- The id alone: the name could only come from a cast's target text, which can be another
        -- player's name.
        return { kind = "object", id = id }
    elseif kind == "item" then
        return IF.itemSource(guid, now)
    end
    return { kind = "unknown" }
end

function IF.readLootSlots(session)
    local count = IF.count(IF.first(rawget(_G, "GetNumLootItems")), IF.MAX_LOOT_SLOTS) or 0
    for slot = 1, count do
        if session.slots[slot] == nil
            and IF.first(rawget(_G, "GetLootSlotType"), slot) == IF.LOOT_SLOT_ITEM then
            local id = IF.linkId(IF.first(rawget(_G, "GetLootSlotLink"), slot))
            local info = IF.call(rawget(_G, "GetLootSlotInfo"), slot)
            local qty = info and IF.count(info[3]) or nil
            if id and qty then
                local groups = {}
                local pairs_ = IF.call(rawget(_G, "GetLootSourceInfo"), slot) or { n = 0 }
                for i = 1, pairs_.n, 2 do
                    local source = IF.readSource(pairs_[i], session.at, session.fishing)
                    source.qty = IF.count(pairs_[i + 1])
                    if source.cast then session.salvage = source.cast end
                    groups[#groups + 1] = source
                end
                if session.fishing and #groups == 0 then groups[1] = { kind = "fishing" } end
                session.slots[slot] = { id = id, qty = qty, groups = groups }
                session.ids[id] = true
            end
        end
    end
end

-- One row per source where the sources' counts add up to the slot's, else an unknown source.
function IF.bookSlot(slot, qty, basis)
    if slot.booked or qty <= 0 then return end
    slot.booked = qty
    local groups = slot.groups
    local total = 0
    for _, group in ipairs(groups) do total = total + (group.qty or 0) end
    local split = #groups > 1 and total == qty
    if #groups == 1 or split then
        for _, group in ipairs(groups) do
            local share = split and group.qty or qty
            local row = { basis = basis, itemId = slot.id, qty = share,
                source = { kind = group.kind, id = group.id, name = group.name } }
            if group.cast then IF.salvageRow(group.cast, row) else IF.record("loot_observed", row) end
        end
        return
    end
    IF.record("loot_observed", { basis = basis, itemId = slot.id, qty = qty,
        source = { kind = "unknown" } })
end

function IF.onLootReady()
    local now = IF.now()
    local fishing = IF.first(rawget(_G, "IsFishingLoot")) == true
    local session = { at = now, slots = {}, ids = {}, fishing = fishing }
    IF.readLootSlots(session)
    session.before = IF.carried(session.ids)
    IF.loot = session
    table.insert(IF.sessions, 1, session)
    while #IF.sessions > IF.MAX_RECENT_SESSIONS do table.remove(IF.sessions) end
end

function IF.onLootOpened()
    if IF.loot == nil then return IF.onLootReady() end
    IF.readLootSlots(IF.loot)
end

function IF.onLootSlotCleared(slot)
    local session = IF.loot
    local held = session and session.slots[tonumber(slot) or 0]
    if held then held.cleared = true end
end

-- Closing the window ends the salvage's claim, so a container opened next is its own. Not sooner,
-- since one yield can fill several slots and `LOOT_READY` can repeat.
function IF.onLootClosed()
    local session = IF.loot
    IF.loot = nil
    if session then
        session.closedAt = IF.now() or session.at
        if session.salvage then session.salvage.yielded = true end
    end
    IF.lootClosed = session
end

-- Prefers a slot the player cleared, then one that held exactly this many.
function IF.lineSlot(session, id, qty)
    local best, bestScore = nil, -1
    for _, slot in pairs(session.slots) do
        if slot.id == id and not slot.booked then
            local score = (slot.cleared and 2 or 0) + (slot.qty == qty and 1 or 0)
            if score > bestScore then best, bestScore = slot, score end
        end
    end
    return best
end

-- Quest rewards come first: a loot slot another player took stays unbooked for a long time and
-- would claim a reward of the same item. A line nothing explains is left alone.
function IF.onLootLine(text)
    local id, qty = IF.parseSelfLoot(text)
    if id == nil then return end
    if IF.questReward(id, qty, "client_event") then return end
    local now = IF.now()
    for _, session in ipairs(IF.sessions) do
        if session.at and now and now - session.at <= IF.LOOT_ATTRIBUTION_SECONDS then
            local slot = IF.lineSlot(session, id, qty)
            if slot then
                IF.bookSlot(slot, math.min(qty, slot.qty), "client_event")
                return
            end
        end
    end
    local cast = IF.recentCast(now)
    if cast and cast.reason and not cast.yielded then
        -- A yield that came with no window, so a window opened later is not the salvage's.
        if IF.loot == nil and cast.succeeded then cast.lineYield = true end
        IF.salvageInput(cast)
        IF.salvageRow(cast, { basis = "client_event", itemId = id, qty = qty,
            source = { kind = "salvage" } })
    end
end

-- Books what left the window without a loot line, from what the bags gained and never more than the
-- slot held.
function IF.settleLoot()
    local session = IF.lootClosed
    if session == nil then return end
    IF.lootClosed = nil
    if session.before == nil then return end
    local after = IF.carried(session.ids)
    if after == nil then return end
    local gained = {}
    for id in pairs(session.ids) do gained[id] = (after[id] or 0) - (session.before[id] or 0) end
    -- What loot lines already booked is part of that gain.
    for _, slot in pairs(session.slots) do
        if slot.booked then gained[slot.id] = (gained[slot.id] or 0) - slot.booked end
    end
    for _, slot in pairs(session.slots) do
        if slot.cleared and not slot.booked then
            local gain = gained[slot.id] or 0
            if gain > 0 then
                local qty = math.min(gain, slot.qty)
                gained[slot.id] = gain - qty
                IF.bookSlot(slot, qty, "bag_diff")
            end
        end
    end
end

-- ── Casts: salvage inputs ───────────────────────────────────────────────────

-- A new cast can go out before the bags show the last salvage's input gone, so that one stays
-- pending on the new cast.
function IF.onCastSent(unit, _, castGUID, spellId)
    if unit ~= "player" then return end
    local now = IF.now()
    spellId = tonumber(IF.plain(spellId))
    local reason = spellId and IF.SALVAGE_SPELLS[spellId] or nil
    local last = IF.cast
    local pending = last and last.prior
    if last and last.reason and (last.yielded or last.lineYield) and last.awaitingInput then
        IF.salvageInput(last)
        if not last.inputBooked then
            IF.releaseHeld(pending)
            pending, last.prior = last, nil
        end
    end
    if pending ~= last then IF.releaseHeld(last) end
    IF.cast = { at = now, spellId = spellId, reason = reason, guid = IF.plain(castGUID),
        prior = pending }
    if reason then IF.cast.before = IF.carriedAll() end
end

function IF.onCastSucceeded(unit, _, spellId)
    if unit ~= "player" then return end
    local cast = IF.cast
    spellId = tonumber(IF.plain(spellId))
    if cast == nil or cast.spellId ~= spellId then return end
    cast.at = IF.now() or cast.at
    cast.succeeded = true
    cast.awaitingInput = cast.reason ~= nil
end

-- Matched by GUID, since a refused second press carries another one.
function IF.onCastStopped(unit, castGUID)
    if unit ~= "player" then return end
    local cast = IF.cast
    castGUID = IF.plain(castGUID)
    if cast == nil or cast.succeeded or cast.guid == nil or cast.guid ~= castGUID then return end
    IF.releaseHeld(cast)
    IF.cast = cast.prior
end

-- The same for every item in the bags.
function IF.carriedAll()
    local containers = BBB.Containers
    if type(containers) ~= "table" then return nil end
    local api = containers.readApi()
    if api == nil then return nil end
    local counts, walked, record = {}, 0, {}
    for _, bag in ipairs(containers.carriedBags()) do
        for slot = 1, containers.slotCountOf(api, bag, IF.MAX_SLOTS) do
            walked = walked + 1
            if walked > IF.MAX_SLOTS then return counts end
            local held, unreadable = containers.readSlot(api, bag, slot, record)
            if unreadable then return nil end
            if held and held.itemId then
                counts[held.itemId] = (counts[held.itemId] or 0) + held.count
            end
        end
    end
    return counts
end

-- The input is the one item whose count fell since the cast was sent.
function IF.salvageInput(cast)
    if cast.inputBooked or cast.before == nil then return end
    local after = IF.carriedAll()
    if after == nil then return end
    for id, before in pairs(cast.before) do
        local drop = before - (after[id] or 0)
        if drop > 0 then
            cast.inputBooked = true
            cast.inputId, cast.inputQty = id, drop
            IF.record("item_removed_observed", { basis = "bag_diff", itemId = id, qty = drop,
                reason = cast.reason })
            return
        end
    end
end

-- Held on the cast until the bags name the input.
function IF.salvageRow(cast, row)
    if cast.inputId == nil and cast.awaitingInput then
        cast.held = cast.held or {}
        cast.held[#cast.held + 1] = row
        return
    end
    row.source.id = cast.inputId
    IF.record("loot_observed", row)
end

function IF.releaseHeld(cast)
    local held = cast and cast.held
    if held == nil then return end
    cast.held = nil
    for _, row in ipairs(held) do
        row.source.id = cast.inputId
        IF.record("loot_observed", row)
    end
end

-- The input leaves the bags only after the yield's window closes.
function IF.settleSalvage()
    local cast = IF.cast
    if cast == nil then return end
    local prior = cast.prior
    if prior ~= nil then
        cast.prior = nil
        prior.awaitingInput = false
        IF.salvageInput(prior)
        IF.releaseHeld(prior)
        -- This cast's reading still counted that input.
        if prior.inputBooked and cast.before ~= nil then
            cast.before[prior.inputId] = (cast.before[prior.inputId] or 0) - prior.inputQty
        end
    end
    if not cast.awaitingInput then return end
    if IF.loot ~= nil and IF.loot.salvage == cast then return end
    cast.awaitingInput = false
    IF.salvageInput(cast)
    IF.releaseHeld(cast)
end

-- The opened container itself, once it is gone from the bags.
function IF.settleOpened()
    local opened = IF.opened
    if opened == nil or IF.loot ~= nil then return end
    IF.opened = nil
    local before = opened.before
    if before == nil then return end
    local after = IF.carried({ [opened.id] = true })
    local drop = after and before - (after[opened.id] or 0) or 0
    if drop > 0 then
        IF.record("item_removed_observed", { basis = "bag_diff", itemId = opened.id, qty = drop,
            reason = "open" })
    end
end

-- ── Quests ──────────────────────────────────────────────────────────────────

function IF.questItems(kind, countFn)
    local items = {}
    local n = IF.count(IF.first(rawget(_G, countFn)), 32) or 0
    for i = 1, n do
        local id = IF.linkId(IF.first(rawget(_G, "GetQuestItemLink"), kind, i))
        local info = IF.call(rawget(_G, "GetQuestItemInfo"), kind, i)
        local qty = info and IF.count(info[3]) or 1
        if id then items[id] = (items[id] or 0) + qty end
    end
    return items
end

function IF.onQuestProgress()
    local id = IF.count(IF.plain(IF.first(rawget(_G, "GetQuestID"))), 2147483647)
    IF.quest = { id = id, required = IF.questItems("required", "GetNumQuestItems") }
end

function IF.onQuestComplete()
    local id = IF.count(IF.plain(IF.first(rawget(_G, "GetQuestID"))), 2147483647)
    local quest = IF.quest
    if quest == nil or quest.id ~= id then quest = { id = id, required = {} } end
    quest.title = IF.plain(IF.first(rawget(_G, "GetTitleText")))
    if type(quest.title) ~= "string" then quest.title = nil end
    quest.rewards = IF.questItems("reward", "GetNumQuestRewards")
    quest.choices = IF.questItems("choice", "GetNumQuestChoices")
    local ids = {}
    for itemId in pairs(quest.required) do ids[itemId] = true end
    for itemId in pairs(quest.rewards) do ids[itemId] = true end
    for itemId in pairs(quest.choices) do ids[itemId] = true end
    quest.ids = ids
    quest.before = IF.carried(ids)
    quest.booked = {}
    IF.quest = quest
end

function IF.onQuestTurnedIn(questId)
    local quest = IF.quest
    questId = tonumber(IF.plain(questId))
    if quest == nil or questId == nil or quest.id ~= questId then return end
    quest.turnedInAt = IF.now()
end

function IF.questReward(id, qty, basis, questId)
    local quest = IF.quest
    if quest == nil or quest.turnedInAt == nil or quest.booked[id] then return false end
    if questId ~= nil and questId ~= quest.id then return false end
    local now = IF.now()
    if now and now - quest.turnedInAt > IF.QUEST_WINDOW_SECONDS then return false end
    if not (quest.rewards[id] or quest.choices[id]) and questId == nil then return false end
    quest.booked[id] = true
    IF.record("loot_observed", { basis = basis, itemId = id, qty = qty,
        source = { kind = "quest", id = quest.id, name = quest.title } })
    return true
end

function IF.onQuestLoot(questId, link, qty)
    local id = IF.linkId(link)
    qty = IF.count(IF.plain(qty)) or 1
    if id == nil then return end
    local quest = IF.quest
    questId = tonumber(IF.plain(questId))
    if quest == nil or quest.id ~= questId then return end
    IF.questReward(id, qty, "client_event", questId)
end

function IF.settleQuest()
    local quest = IF.quest
    if quest == nil or quest.turnedInAt == nil then return end
    IF.quest = nil
    -- Too late: the bags have changed for other reasons too.
    local now = IF.now()
    if now and now - quest.turnedInAt > IF.QUEST_WINDOW_SECONDS then return end
    if quest.before == nil then return end
    local after = IF.carried(quest.ids)
    if after == nil then return end
    for id, wanted in pairs(quest.required) do
        local drop = (quest.before[id] or 0) - (after[id] or 0)
        if drop > 0 then
            IF.record("item_removed_observed", { basis = "bag_diff", itemId = id,
                qty = math.min(drop, wanted), reason = "quest",
                quest = { id = quest.id, name = quest.title } })
        end
    end
    for _, list in ipairs({ quest.rewards, quest.choices }) do
        for id in pairs(list) do
            local gain = (after[id] or 0) - (quest.before[id] or 0)
            if gain > 0 and not quest.booked[id] then
                quest.booked[id] = true
                IF.record("loot_observed", { basis = "bag_diff", itemId = id, qty = gain,
                    source = { kind = "quest", id = quest.id, name = quest.title } })
            end
        end
    end
end

-- ── Trades ──────────────────────────────────────────────────────────────────

-- The last trade slot (enchanting) is never traded, so it is left out.
function IF.tradeSide(infoFn, linkFn)
    local slots = {}
    local last = tonumber(rawget(_G, "MAX_TRADABLE_ITEMS")) or IF.MAX_TRADE_SLOTS
    for i = 1, math.min(last, IF.MAX_TRADE_SLOTS) do
        local info = IF.call(rawget(_G, infoFn), i)
        if info and info[1] ~= nil then
            local id = IF.linkId(IF.first(rawget(_G, linkFn), i))
            if id == nil then
                id = IF.count(IF.plain(info[infoFn == "GetTradePlayerItemInfo" and 8 or 7]),
                    2147483647)
            end
            local qty = IF.count(IF.plain(info[3]))
            if id and qty then slots[#slots + 1] = { id = id, qty = qty } end
        end
    end
    return slots
end

function IF.readTrade()
    local trade = IF.trade
    if trade == nil then return end
    trade.player = IF.tradeSide("GetTradePlayerItemInfo", "GetTradePlayerItemLink")
    trade.target = IF.tradeSide("GetTradeTargetItemInfo", "GetTradeTargetItemLink")
    trade.playerMoney = tonumber(IF.plain(IF.first(rawget(_G, "GetPlayerTradeMoney")))) or 0
    trade.targetMoney = tonumber(IF.plain(IF.first(rawget(_G, "GetTargetTradeMoney")))) or 0
end

-- Taken at every accept, since the client may send none for the side that accepts last. Any change
-- to the window clears both accepts, so the last snapshot is what traded.
function IF.onTradeAccept(playerAccepted, targetAccepted)
    local trade = IF.trade
    if trade == nil then return end
    IF.readTrade()
    if playerAccepted == 1 or targetAccepted == 1 then
        local ids = {}
        for _, side in ipairs({ trade.player, trade.target }) do
            for _, slot in ipairs(side) do ids[slot.id] = true end
        end
        trade.final = {
            player = trade.player, target = trade.target,
            playerMoney = trade.playerMoney, targetMoney = trade.targetMoney,
            ids = ids, before = IF.carried(ids),
            money = tonumber(IF.first(rawget(_G, "GetMoney"))),
        }
    end
end

-- A price is known only where one stack went one way and money alone came back; 0 where nothing
-- came back.
function IF.tradeCopper(stacks, backStacks, backMoney)
    if #backStacks == 0 and backMoney == 0 then return 0 end
    if #stacks == 1 and #backStacks == 0 then return backMoney end
    return nil
end

function IF.bookTrade(final, basis)
    for _, slot in ipairs(final.target) do
        IF.record("item_received_observed", { basis = basis, itemId = slot.id, qty = slot.qty,
            via = "trade", from = "player",
            costCopper = IF.tradeCopper(final.target, final.player, final.playerMoney) })
    end
    for _, slot in ipairs(final.player) do
        IF.record("item_given_observed", { basis = basis, itemId = slot.id, qty = slot.qty,
            via = "trade", to = "player",
            proceedsCopper = IF.tradeCopper(final.player, final.target, final.targetMoney) })
    end
end

function IF.onInfoMessage(_, message)
    message = IF.plain(message)
    local trade = IF.trade
    if trade == nil or type(message) ~= "string" then return end
    if message == rawget(_G, "ERR_TRADE_COMPLETE") and trade.final then
        IF.trade = nil
        IF.bookTrade(trade.final, "client_event")
    elseif message == rawget(_G, "ERR_TRADE_CANCELLED") then
        IF.trade = nil
    end
end

-- A trade that closed without its completion message counts only where bags and gold moved by
-- exactly what the window showed.
function IF.settleTrade()
    local closed = IF.tradeClosed
    if closed == nil then return end
    IF.tradeClosed = nil
    local final = closed.final
    if final == nil or final.before == nil or final.money == nil then return end
    local after = IF.carried(final.ids)
    local money = tonumber(IF.first(rawget(_G, "GetMoney")))
    if after == nil or money == nil then return end
    local expected = {}
    for id in pairs(final.ids) do expected[id] = 0 end
    for _, slot in ipairs(final.target) do expected[slot.id] = expected[slot.id] + slot.qty end
    for _, slot in ipairs(final.player) do expected[slot.id] = expected[slot.id] - slot.qty end
    for id, delta in pairs(expected) do
        if (after[id] or 0) - (final.before[id] or 0) ~= delta then return end
    end
    if money - final.money ~= final.targetMoney - final.playerMoney then return end
    IF.bookTrade(final, "bag_diff")
end

-- ── Mail ────────────────────────────────────────────────────────────────────

function IF.stagedAttachments()
    local out = {}
    local most = tonumber(rawget(_G, "ATTACHMENTS_MAX_SEND")) or IF.MAX_SEND_ATTACHMENTS
    for i = 1, math.min(most, IF.MAX_SEND_ATTACHMENTS) do
        local info = IF.call(rawget(_G, "GetSendMailItem"), i)
        if info and info[1] ~= nil then
            local id = IF.linkId(IF.first(rawget(_G, "GetSendMailItemLink"), i))
                or IF.count(IF.plain(info[2]), 2147483647)
            local qty = IF.count(IF.plain(info[4])) or 1
            if id then out[#out + 1] = { id = id, qty = qty } end
        end
    end
    return out
end

-- Read at the press, since sending clears the attachments from the frame.
function IF.noteSendPress()
    IF.staged = { items = IF.stagedAttachments(), at = IF.now(),
        cod = tonumber(IF.first(rawget(_G, "GetSendMailCOD"))) or 0 }
end

-- The recipient is only checked against this account's own characters, never kept.
function IF.onSendMail(recipient)
    -- One letter waits at a time, so an answer from now on is not for the last.
    IF.sending = nil
    if not IF.armed() then return end
    local items = IF.stagedAttachments()
    local cod = tonumber(IF.first(rawget(_G, "GetSendMailCOD"))) or 0
    local staged = IF.staged
    if #items == 0 and staged and staged.at and IF.now()
        and IF.now() - staged.at <= IF.SETTLE_SECONDS then
        items, cod = staged.items, staged.cod
    end
    IF.staged = nil
    if #items == 0 then return end
    IF.sending = { items = items, own = IF.ownCharacter(recipient), cod = cod }
end

function IF.onSendSuccess()
    local sending = IF.sending
    IF.sending = nil
    if sending == nil then return end
    for _, item in ipairs(sending.items) do
        local proceeds = nil
        if not sending.own and sending.cod <= 0 then proceeds = 0 end
        IF.record("item_given_observed", { basis = "client_event", itemId = item.id,
            qty = item.qty, via = "mail", to = sending.own and "own_character" or "player",
            proceedsCopper = proceeds })
    end
end

-- Auction mail is recorded elsewhere, so it is not an item received here. A return has no invoice, and while the
-- client has not loaded its item the subject is the client's words for that, which none but the game's own
-- letters have.
function IF.auctionMail(index, subject, canReply)
    local invoice = IF.first(rawget(_G, "GetInboxInvoiceInfo"), index)
    if IF.plain(invoice) ~= nil then return true end
    subject = IF.plain(subject)
    if type(subject) ~= "string" then return false end
    if canReply == false and subject == IF.plain(rawget(_G, "RETRIEVING_DATA")) then return true end
    for _, global in ipairs({ "AUCTION_EXPIRED_MAIL_SUBJECT", "AUCTION_REMOVED_MAIL_SUBJECT",
        "AUCTION_WON_MAIL_SUBJECT", "AUCTION_SOLD_MAIL_SUBJECT", "AUCTION_OUTBID_MAIL_SUBJECT" }) do
        local pattern = IF.pattern(global)
        if pattern and subject:match(pattern) then return true end
    end
    return false
end

-- Read at the take, recorded once the server confirms it and the bags gained the stack.
function IF.onTake(index, attachment)
    if not IF.armed() then return end
    local header = IF.call(rawget(_G, "GetInboxHeaderInfo"), index)
    if header == nil then return end
    local sender, subject, cod = header[3], header[4], tonumber(IF.plain(header[6])) or 0
    local wasReturned, canReply = IF.plain(header[10]), IF.plain(header[12])
    if IF.auctionMail(index, subject, canReply) then return end
    local items = {}
    local first, last = 1, IF.MAX_RECEIVE_ATTACHMENTS
    if attachment ~= nil then first, last = attachment, attachment end
    for slot = first, last do
        local info = IF.call(rawget(_G, "GetInboxItem"), index, slot)
        if info and info[1] ~= nil and not IF.plain(info[7]) then
            local id = IF.linkId(IF.first(rawget(_G, "GetInboxItemLink"), index, slot))
                or IF.count(IF.plain(info[2]), 2147483647)
            local qty = IF.count(IF.plain(info[4])) or 1
            if id then items[#items + 1] = { id = id, qty = qty } end
        end
    end
    if #items == 0 then return end
    local from
    if wasReturned then
        from = "unknown"
    elseif IF.ownCharacter(sender) then
        from = "own_character"
    elseif canReply == false then
        from = "npc"
    elseif canReply == true then
        from = "player"
    else
        from = "unknown"
    end
    local cost = nil
    if from ~= "own_character" then
        if cod <= 0 then cost = 0 elseif #items == 1 then cost = cod end
    end
    local ids = {}
    for _, item in ipairs(items) do ids[item.id] = true end
    IF.taking = { items = items, from = from, cost = cost, ids = ids,
        before = IF.carried(ids), at = IF.now() }
end

function IF.onMailSuccess()
    if IF.taking then IF.taking.confirmed = true end
end

function IF.settleTake()
    local taking = IF.taking
    if taking == nil or not taking.confirmed then
        if taking and taking.at and IF.now() and IF.now() - taking.at > IF.SETTLE_SECONDS then
            IF.taking = nil
        end
        return
    end
    IF.taking = nil
    local after = taking.before and IF.carried(taking.ids) or nil
    if after == nil then return end
    for _, item in ipairs(taking.items) do
        local gain = (after[item.id] or 0) - (taking.before[item.id] or 0)
        if gain >= item.qty then
            taking.before[item.id] = (taking.before[item.id] or 0) + item.qty
            IF.record("item_received_observed", { basis = "client_event", itemId = item.id,
                qty = item.qty, via = "mail", from = taking.from, costCopper = taking.cost })
        end
    end
end

-- Hooked after the client's own functions, so other addons' hooks keep working.
function IF.hookMail()
    local hook = rawget(_G, "hooksecurefunc")
    if not callable(hook) then return end
    for name, handler in pairs({
        SendMail = function(recipient) pcall(IF.onSendMail, recipient) end,
        TakeInboxItem = function(index, slot) pcall(IF.onTake, index, slot) end,
        AutoLootMailItem = function(index) pcall(IF.onTake, index, nil) end,
    }) do
        if not IF.hooked[name] and callable(rawget(_G, name)) then
            if pcall(hook, name, handler) then IF.hooked[name] = true end
        end
    end
    local button = rawget(_G, "SendMailMailButton")
    if type(button) == "table" and callable(button.HookScript) and IF.hooked.press ~= button then
        if pcall(button.HookScript, button, "OnMouseDown", function() pcall(IF.noteSendPress) end) then
            IF.hooked.press = button
        end
    end
end

-- ── Destroys ────────────────────────────────────────────────────────────────

-- Only notes what a confirm would destroy; the bags show whether the player did.
function IF.onDeleteConfirm(...)
    if next(IF.away) ~= nil then return end
    local guid = select(5, ...)
    local cursor = IF.call(rawget(_G, "GetCursorInfo"))
    if cursor == nil or cursor[1] ~= "item" then return end
    local id = IF.count(IF.plain(cursor[2]), 2147483647)
    if id == nil then return end
    IF.deleting = { id = id, guid = IF.plain(guid), at = IF.now(),
        before = IF.carried({ [id] = true }) }
end

function IF.settleDelete()
    local deleting = IF.deleting
    if deleting == nil then return end
    local now = IF.now()
    if deleting.at and now and now - deleting.at > IF.SETTLE_SECONDS then
        IF.deleting = nil
        return
    end
    if IF.first(rawget(_G, "GetCursorInfo")) ~= nil then return end
    IF.deleting = nil
    -- The item may have been sold, banked, mailed or traded.
    if next(IF.away) ~= nil then return end
    local after = deleting.before and IF.carried({ [deleting.id] = true }) or nil
    if after == nil then return end
    local drop = (deleting.before[deleting.id] or 0) - (after[deleting.id] or 0)
    if drop <= 0 then return end
    local ns = rawget(_G, "C_Item")
    if deleting.guid and type(ns) == "table" and callable(ns.IsItemGUIDInInventory)
        and IF.first(ns.IsItemGUIDInInventory, deleting.guid) == true then
        return
    end
    IF.record("item_removed_observed", { basis = "bag_diff", itemId = deleting.id, qty = drop,
        reason = "destroy" })
end

-- ── The event frame ─────────────────────────────────────────────────────────
-- `client_event` marks a row that an event named, `bag_diff` a change in the bags that something
-- open at the time explains. A change nothing explains is not recorded.

function IF.onBagUpdate()
    IF.settleLoot()
    IF.settleSalvage()
    IF.settleOpened()
    IF.settleQuest()
    IF.settleTrade()
    IF.settleTake()
    IF.settleDelete()
end

IF.HANDLERS = {
    LOOT_READY = function() IF.onLootReady() end,
    LOOT_OPENED = function() IF.onLootOpened() end,
    LOOT_SLOT_CLEARED = function(slot) IF.onLootSlotCleared(slot) end,
    LOOT_CLOSED = function() IF.onLootClosed() end,
    CHAT_MSG_LOOT = function(text) IF.onLootLine(text) end,
    BAG_UPDATE_DELAYED = function() IF.onBagUpdate() end,
    QUEST_PROGRESS = function() IF.onQuestProgress() end,
    QUEST_COMPLETE = function() IF.onQuestComplete() end,
    QUEST_TURNED_IN = function(questId) IF.onQuestTurnedIn(questId) end,
    QUEST_LOOT_RECEIVED = function(questId, link, qty) IF.onQuestLoot(questId, link, qty) end,
    TRADE_SHOW = function()
        IF.trade = {}
        IF.away.trade = true
    end,
    TRADE_PLAYER_ITEM_CHANGED = function() IF.readTrade() end,
    TRADE_TARGET_ITEM_CHANGED = function() IF.readTrade() end,
    TRADE_MONEY_CHANGED = function() IF.readTrade() end,
    TRADE_ACCEPT_UPDATE = function(p, t) IF.onTradeAccept(p, t) end,
    TRADE_REQUEST_CANCEL = function() IF.trade = nil end,
    TRADE_CLOSED = function()
        if IF.trade and IF.trade.final then IF.tradeClosed = IF.trade end
        IF.trade = nil
        IF.away.trade = nil
    end,
    UI_INFO_MESSAGE = function(errorType, message) IF.onInfoMessage(errorType, message) end,
    MAIL_SHOW = function()
        IF.away.mail = true
        IF.hookMail()
    end,
    MAIL_CLOSED = function() IF.away.mail = nil end,
    MERCHANT_SHOW = function() IF.away.merchant = true end,
    MERCHANT_CLOSED = function() IF.away.merchant = nil end,
    BANKFRAME_OPENED = function() IF.away.bank = true end,
    BANKFRAME_CLOSED = function() IF.away.bank = nil end,
    GUILDBANKFRAME_OPENED = function() IF.away.guildBank = true end,
    GUILDBANKFRAME_CLOSED = function() IF.away.guildBank = nil end,
    MAIL_SEND_SUCCESS = function() IF.onSendSuccess() end,
    -- One that names an item is a refused take of it, and says nothing of a letter still waiting.
    MAIL_FAILED = function(itemID)
        if IF.count(IF.plain(itemID), 2147483647) ~= nil then return end
        -- It may be the answer to a take of gold.
        if type(BBB.MailTakeLately) == "function" and BBB:MailTakeLately() then return end
        IF.sending = nil
    end,
    MAIL_SUCCESS = function() IF.onMailSuccess() end,
    DELETE_ITEM_CONFIRM = function(...) IF.onDeleteConfirm(...) end,
    -- No window outlives a loading screen, and its own event may never say that it shut.
    PLAYER_ENTERING_WORLD = function() IF.deleting, IF.away = nil, {} end,
    UNIT_SPELLCAST_SENT = function(...) IF.onCastSent(...) end,
    UNIT_SPELLCAST_SUCCEEDED = function(...) IF.onCastSucceeded(...) end,
    UNIT_SPELLCAST_INTERRUPTED = function(unit, castGUID) IF.onCastStopped(unit, castGUID) end,
    UNIT_SPELLCAST_FAILED = function(unit, castGUID) IF.onCastStopped(unit, castGUID) end,
    UNIT_SPELLCAST_FAILED_QUIET = function(unit, castGUID) IF.onCastStopped(unit, castGUID) end,
}

-- Counted while the window is open, before the container leaves the bags.
function IF.noteContainerWindow()
    local opened = IF.opened
    if opened and opened.before == nil then
        local counts = IF.carried({ [opened.id] = true })
        opened.before = counts and counts[opened.id] or nil
    end
end

local frame = nil
local listening = false

function IF.dispatch(_, event, ...)
    if not IF.armed() then return end
    local handler = IF.HANDLERS[event]
    if handler == nil then return end
    local ok = pcall(handler, ...)
    if ok and (event == "LOOT_READY" or event == "LOOT_OPENED") then pcall(IF.noteContainerWindow) end
end

function IF.register(event)
    if event:find("^UNIT_SPELLCAST_") and callable(frame.RegisterUnitEvent) then
        pcall(frame.RegisterUnitEvent, frame, event, "player")
    else
        pcall(frame.RegisterEvent, frame, event)
    end
end

-- Events are registered only while the player's consent stands, so nobody else pays for them.
-- Withdrawing it forgets everything in progress.
function IF.sync()
    if frame == nil then return end
    local armed = IF.armed()
    if armed == listening then return end
    listening = armed
    for event in pairs(IF.HANDLERS) do
        if armed then IF.register(event) else pcall(frame.UnregisterEvent, frame, event) end
    end
    if not armed then
        IF.loot, IF.lootClosed, IF.sessions, IF.cast = nil, nil, {}, nil
        IF.opened, IF.quest, IF.trade, IF.tradeClosed = nil, nil, nil, nil
        IF.staged, IF.sending, IF.taking, IF.deleting = nil, nil, nil, nil
        IF.away = {}
    end
end

-- Its own frame, since AceEvent keeps one handler per event and `Inventory.lua` holds
-- `BAG_UPDATE_DELAYED`.
function IF.start()
    if frame ~= nil then return end
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return end
    local ok, made = pcall(create, "Frame")
    if not ok or type(made) ~= "table" then return end
    frame = made
    pcall(frame.SetScript, frame, "OnEvent", IF.dispatch)
    IF.sync()
end

function BBB:ItemFlowPolicyChanged()
    IF.sync()
end

IF.start()

BBB._seams.ItemFlowProducers = function()
    local hooks, registered = {}, {}
    for name in pairs(IF.hooked) do hooks[name] = true end
    if frame ~= nil and callable(frame.IsEventRegistered) then
        for event in pairs(IF.HANDLERS) do
            local ok, on = pcall(frame.IsEventRegistered, frame, event)
            if ok and on then registered[event] = true end
        end
    end
    return { hooks = hooks, started = frame ~= nil, listening = listening,
        registered = registered }
end
