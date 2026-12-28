-- The half of crafting that makes the protected call. One click makes one batch: no timer, event or
-- OnUpdate may reach the call. Never write, hook or read through Blizzard's TradeSkillFrame or
-- CraftFrame, which would taint them.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local label = BBB.LocaleLabel
local ActionKit = BBB.ActionKit

-- ── The family, and the calls it can make ───────────────────────────────────

local FAMILY = "craft"

-- Spelled as the client's refusal event names each function, so `BBB:ArmWorkflowAction` can tell a
-- refusal of this call from one of another call in the same frame.
local WRITE_CALL = {
    modern = "C_TradeSkillUI.CraftRecipe",
    legacy = "DoTradeSkill",
    craft = "DoCraft",
}

-- ── The stops, and the local lane ───────────────────────────────────────────
--
-- Every check runs inside the click, because a hardware event does not survive a yield. A stop shows
-- what changed and never aims at another recipe. Its diff names the condition that failed: 1 to 4 ask
-- about the plan, the others about the craft. A craft from the crafting menu has no plan and asks
-- condition 0 instead: that the selected row still names this recipe in the client's list.

local MAX_LOCAL_REAGENTS = 12

local tryOffered

-- ── The refusal sentences this family owns ──────────────────────────────────
--
-- Words the shared set lacks, or whose shared sentence would be wrong for crafting.
local REFUSAL_TEXT = {
    on_cooldown = function()
        return label("CRAFT_BLOCKED_ON_COOLDOWN",
            "that recipe is still on cooldown.")
    end,
    recipe_unavailable = function()
        return label("CRAFT_BLOCKED_RECIPE_UNAVAILABLE",
            "this character no longer knows that recipe.")
    end,
    index_mismatch = function()
        return label("CRAFT_BLOCKED_INDEX_MISMATCH",
            "the profession list moved; reopen the window and try again.")
    end,
    insufficient_materials = function()
        return label("CRAFT_BLOCKED_INSUFFICIENT_MATERIALS",
            "you are not carrying every material this craft needs.")
    end,
    insufficient_bag_space = function()
        return label("CRAFT_BLOCKED_INSUFFICIENT_BAG_SPACE",
            "make a bag slot free first.")
    end,
    -- Used where the locked material's name is not known.
    player_locked = function()
        local words = label("ITEM_LOCK_REASON", "Locked")
        return type(BBB.ItemLockMark) == "function" and BBB.ItemLockMark(words) or words
    end,
    revalidation_diff = function()
        return label("CRAFT_BLOCKED_REVALIDATION_DIFF",
            "something about this craft moved; check the numbers and try again.")
    end,
    -- Either a batch is still running, which clears by itself, or the receipt queue is full, which
    -- a reload clears.
    throttled = function()
        return label("CRAFT_BLOCKED_THROTTLED",
            "wait for the last craft to finish, then press again; if this keeps"
            .. " showing, reload.")
    end,
    -- Said both for no window and for the wrong one.
    house_closed = function()
        return label("CRAFT_BLOCKED_HOUSE_CLOSED",
            "open the profession window this craft needs.")
    end,
    client_refused = function()
        return label("CRAFT_BLOCKED_CLIENT_REFUSED",
            "the game refused that craft call; nothing was made.")
    end,
    -- For UNIT_SPELLCAST_FAILED: the game took the call but stopped the cast. Its own error text
    -- gives the reason.
    unknown_failure = function()
        return label("CRAFT_BLOCKED_CAST_FAILED",
            "the game stopped that craft, so nothing was made; its own message says why.")
    end,
    -- Two causes: the game refused a craft call this session, or this client has no craft call the
    -- addon makes. Enable is named only while its button shows.
    adapter_unsupported = function()
        if BBB:CraftLatched() then
            if tryOffered ~= nil and tryOffered() then
                return label("CRAFT_BLOCKED_LATCHED",
                    "the game refused a craft call this session; press Enable on the bar to"
                        .. " try once more, or type /bbb craft reset.")
            end
            return label("CRAFT_BLOCKED_LATCHED_RELOAD",
                "the game refused a craft call this session; craft it in the profession"
                    .. " window, or type /bbb craft reset to let the addon try again.")
        end
        return label("CRAFT_UNSUPPORTED_CLIENT",
            "this version of WoW has no crafting call the addon can make; craft it in the"
            .. " profession window.")
    end,
}

--- The player's sentence for a refusal word; nil, never the raw word, where there is none.
function BBB:CraftRefusalText(code)
    if type(code) ~= "string" or code == "" then return nil end
    local entry = REFUSAL_TEXT[code]
    if entry then return entry() end
    if type(self.LogisticsBlockedText) == "function" then
        local ok, text = pcall(self.LogisticsBlockedText, self, code, FAMILY)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return nil
end

-- ── The stops that have a sentence of their own ─────────────────────────────
--
-- Keyed by condition, for stops whose refusal word is too general to act on.
local STOP_TEXT = {
    [0] = function()
        return label("CRAFT_BLOCKED_ROW_NOT_LISTED",
            "the profession window is not listing this recipe; clear its search or open"
                .. " its category.")
    end,
    [5] = function(diff)
        if diff.field ~= "foreign" then return nil end
        return label("CRAFT_BLOCKED_FOREIGN_BOOK",
            "this is another player's recipe book; open your own profession window.")
    end,
    -- The same sentence as Crafting.lua's `enchant`, so the row and the stop agree.
    [7] = function(diff)
        if diff.field ~= "requires_target" then return nil end
        return label("CRAFT_BLOCKED_ENCHANT_TARGET",
            "an enchant goes on an item you choose: cast it from the profession window,"
                .. " then click the item.")
    end,
    [8] = function(diff)
        if diff.field == "concentration" then
            return label("CRAFT_QUALITY_LOW", "Not enough Concentration.")
        end
        if diff.field == "allocation" then
            return label("CRAFT_QUALITY_CHANGED", "Check quality and materials again.")
        end
        return label("CRAFT_BLOCKED_UNPINNED_SLOT",
            "this recipe has a material choice (a quality or an optional material); craft"
                .. " it in the profession window.")
    end,
    [9] = function(diff)
        local itemId = tonumber(tostring(diff.field or ""):match("^i:(%d+)"))
        local name = nil
        if itemId ~= nil and type(BBB.CraftReagentName) == "function" then
            local ok, text = pcall(BBB.CraftReagentName, BBB, { itemId = itemId })
            if ok and type(text) == "string" and text ~= "" then name = text end
        end
        -- An item the client has not named yet keeps the general sentence.
        if name == label("CRAFT_ITEM_PENDING", "loading…") then name = nil end
        if name == nil or tonumber(diff.was) == nil or tonumber(diff.now) == nil then
            return nil
        end
        -- `now` already includes the stock in the banks.
        if diff.banks then
            return BBB.FormatLabel("CRAFT_BLOCKED_MATERIAL_SHORT_BANKS",
                "you have %d %s in your bags and banks; this craft needs %d.",
                tonumber(diff.now), name, tonumber(diff.was))
        end
        return BBB.FormatLabel("CRAFT_BLOCKED_MATERIAL_SHORT",
            "you carry %d %s; this craft needs %d.", tonumber(diff.now), name,
            tonumber(diff.was))
    end,
    -- Says how long, on Retail and WoW Forever.
    [10] = function(diff)
        local left = tonumber(diff.now)
        local span = BBB.FIRST_OPEN == true and left ~= nil and BBB.AgeSpanText(left, { units = 2 }) or nil
        return span ~= nil and BBB.FormatLabel("CRAFT_COOLDOWN_IN", "Ready in %s", span) or nil
    end,
    -- A missing station or tool, in the game's own words.
    ["10a"] = function(diff) return diff.now end,
    -- The client did not list the whole recipe, so what it would consume is unknown.
    ["9b"] = function(diff)
        if diff.field ~= "unread" then return nil end
        return label("CRAFT_BOM_MATS_UNREADABLE", "the game did not list what this takes.")
    end,
    ["9a"] = function(diff)
        local itemId = tonumber(tostring(diff.field or ""):match("^i:(%d+)"))
        local name = nil
        if itemId ~= nil and type(BBB.CraftReagentName) == "function" then
            local ok, text = pcall(BBB.CraftReagentName, BBB, { itemId = itemId })
            if ok and type(text) == "string" and text ~= "" then name = text end
        end
        if name == label("CRAFT_ITEM_PENDING", "loading…") then name = nil end
        local words = label("ITEM_LOCK_REASON", "Locked")
        if name ~= nil then
            words = BBB.FormatLabel("CRAFT_LOCKED_ITEM", "Locked: %s", name)
        end
        return type(BBB.ItemLockMark) == "function" and BBB.ItemLockMark(words) or words
    end,
}

-- The reason a refusal is sent under, where it is not the refusal's own word.
BBB.CRAFT_WIRE_REASONS = { player_locked = "locally_ignored" }

--- The condition's own sentence, else the refusal word's. `diff` is `{ condition, field, was, now
--- }` or nil.
function BBB:CraftStopText(reason, diff)
    local entry = type(diff) == "table" and STOP_TEXT[diff.condition] or nil
    if entry ~= nil then
        local ok, text = pcall(entry, diff)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return self:CraftRefusalText(reason)
end

-- ── Small guards ────────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function clientRead(fn, ...)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

local function guarded(fn, ...)
    if not callable(fn) then return false, nil end
    local ok, value = pcall(fn, ...)
    if not ok then return false, nil end
    return true, value
end

-- `tonumber` passes infinity and NaN through, and a `for` loop bounded by one never ends.
local function readCount(value)
    local n = tonumber(value)
    if not n or n ~= n or n < 0 or n >= math.huge or n ~= math.floor(n) then return nil end
    return n
end

local function positiveInt(value)
    local n = readCount(value)
    if not n or n < 1 then return nil end
    return n
end

-- A protected call is allowed only out of combat. A state that cannot be read counts as combat,
-- because the client refuses the call silently.
local inCombat = ActionKit.inCombat

local function frameClock()
    local ok, value = guarded(_G.GetTime)
    if ok and type(BBB.PlainValue(value)) == "number" then return value end
    return nil
end

-- ── Tunables, read at call time ─────────────────────────────────────────────

local function castCeiling()
    local n = positiveInt(BBB.CRAFT_MAX_CASTS_PER_CONFIRM)
    if not n then return 1 end
    return n
end

local function rescanWindow()
    return readCount(BBB.CRAFT_INDEX_RESCAN_WINDOW) or 0
end

local function observeTimeout()
    return positiveInt(BBB.CRAFT_OBSERVE_TIMEOUT) or 15
end

local function perCastSeconds()
    return positiveInt(BBB.CRAFT_OBSERVE_PER_CAST) or 5
end

-- ── The carried snapshot ────────────────────────────────────────────────────

-- One bag walk serves every condition of a click; each bag event drops it.
local bagGeneration = 0
local snapshot, snapshotGeneration = nil, -1

-- The snapshot starts the observer, because without its bag events the snapshot would go stale.
local ensureObserver

local function walkContainers()
    local out = { byId = {}, byKey = {}, free = 0, readable = false }
    local api = BBB.Containers.readApi()
    if api == nil then return out end
    out.readable = true
    out.modern = api.modern
    local bags = callable(BBB.CraftCarriedBags) and BBB:CraftCarriedBags() or { 0 }
    local scratch = {}
    for _, bag in ipairs(bags) do
        for slot = 1, BBB.Containers.slotCountOf(api, bag) do
            local held = BBB.Containers.readSlot(api, bag, slot, scratch)
            -- A slot whose item the client does not name counts as free.
            local id = held and held.itemId
            if id and held.count > 0 then
                out.byId[id] = (out.byId[id] or 0) + held.count
                if held.variant then
                    out.byKey[held.key] = (out.byKey[held.key] or 0) + held.count
                end
            else
                out.free = out.free + 1
            end
        end
    end
    return out
end

--- `i:2589` names an item in any version; `i:2564:12` names one version. So the snapshot counts
--- both by id and by full key.
function BBB:CraftContainerSnapshot()
    ensureObserver()
    if snapshot ~= nil and snapshotGeneration == bagGeneration then return snapshot end
    snapshot = walkContainers()
    snapshotGeneration = bagGeneration
    return snapshot
end

local function invalidateSnapshot()
    bagGeneration = bagGeneration + 1
end

local function carriedFor(shot, itemKey)
    if type(shot) ~= "table" or type(itemKey) ~= "string" then return 0 end
    if itemKey:match("^i:%d+:%d+$") then return shot.byKey[itemKey] or 0 end
    local id = tonumber(itemKey:match("^i:(%d+)$"))
    if not id then return 0 end
    return shot.byId[id] or 0
end

-- ── The WRITE verdict ───────────────────────────────────────────────────────

-- Decided apart from `CraftReadFamily`: MoP Classic may read through the modern namespace while
-- `DoTradeSkill` is the call that works. `craft`, the old enchanting API, is only named, never
-- called.
function BBB:CraftWriteFamily()
    local ns = rawget(_G, "C_TradeSkillUI")
    local detail = {
        modern = type(ns) == "table" and callable(ns.CraftRecipe) or false,
        legacy = callable(_G.DoTradeSkill),
        craft = callable(_G.DoCraft),
    }
    if detail.modern then return "modern", detail end
    if detail.legacy then return "legacy", detail end
    if detail.craft then return "craft", detail end
    return nil, detail
end

-- ── Which profession window is open ─────────────────────────────────────────
--
-- The second answer is the expansion's child line, on Retail.
local function openProfession()
    local read = callable(BBB.CraftOpenLineNames) and BBB.CraftOpenLineNames
        or BBB.CraftOpenLine
    if not callable(read) then return nil end
    local ok, name, child = pcall(read, BBB)
    if not ok or type(name) ~= "string" or name == "" then return nil end
    if type(child) ~= "string" or child == "" then child = nil end
    return name, child
end

-- ── The plan side ───────────────────────────────────────────────────────────

local planState = ActionKit.planState

local taskRecord = ActionKit.taskRecord

-- The task's validated `action`, a fresh copy on every call.
local function actionFor(self, taskUid)
    if not callable(self.WorkflowActionTask) then return nil, "plan_stale" end
    local ok, action, reason = pcall(self.WorkflowActionTask, self, taskUid)
    if not ok then return nil, "validation_failed" end
    if type(action) ~= "table" then
        return nil, (type(reason) == "string" and reason) or "plan_stale"
    end
    return action, nil
end

-- ── The legacy index cache ──────────────────────────────────────────────────
--
-- `DoTradeSkill` takes a list index, and the client renumbers its list whenever the player filters
-- it or collapses a header.
local indexCache = {}

local function cacheKey(line, spellId, itemId)
    return ("%s/%s/%s"):format(tostring(line or ""), tostring(spellId or ""),
        tostring(itemId or ""))
end

-- The recipe link carries the spell id and the item link the result; either one identifies the row.
local function legacyRowIdentity(index)
    local link = clientRead(_G.GetTradeSkillRecipeLink, index)
    local spellId = nil
    if type(link) == "string" then
        spellId = tonumber(link:match("Henchant:(%d+)")) or tonumber(link:match("Hspell:(%d+)"))
    end
    local itemId = nil
    local itemLink = clientRead(_G.GetTradeSkillItemLink, index)
    local parse = BBB.Containers and BBB.Containers.ParseItemLink
    if type(itemLink) == "string" and callable(parse) then
        local ok, parsed = pcall(parse, itemLink)
        if ok then itemId = tonumber(parsed) end
    end
    return spellId, itemId
end

-- Whether the row at `index` is the recipe the two identities name, and whether it makes that
-- item. Two recipes may make one item, so a row told by its product alone is judged by its
-- materials: `takes(index)`, nil where they were not read.
local function legacyRowMatches(index, spellId, itemId, takes)
    local rowSpell, rowItem = legacyRowIdentity(index)
    local makes = itemId ~= nil and rowItem == itemId
    if spellId ~= nil and rowSpell ~= nil then return rowSpell == spellId, makes end
    if not makes then return false, false end
    return takes(index), true
end

-- ── The open list's seat map ────────────────────────────────────────────────
--
-- Which row holds each recipe, by spell and by item. Kept for one line and row count, since a
-- filtered list is another list.
local seats = { line = nil, count = nil, swept = false, bySpell = {}, byItem = {} }

local function resetSeats(line, count)
    seats.line, seats.count, seats.swept = line, count, false
    seats.bySpell, seats.byItem = {}, {}
    return seats
end

local function seatsFor(line, count)
    if seats.line ~= line or seats.count ~= count then
        return resetSeats(line, count)
    end
    return seats
end

-- Each identity separately, since a task may name only one: the first row of a spell (the
-- earlier of a client duplicate is the row a player sees), and every row that makes an item.
local function rememberSeat(held, spellId, itemId, index)
    local spell = positiveInt(spellId)
    local item = positiveInt(itemId)
    if spell ~= nil and held.bySpell[spell] == nil then held.bySpell[spell] = index end
    if item == nil then return end
    local rows = held.byItem[item] or {}
    held.byItem[item] = rows
    for i = 1, #rows do
        if rows[i] == index then return end
    end
    rows[#rows + 1] = index
end

-- A mapped seat is a hypothesis: a filter can move rows without changing their count, so
-- each row is re-read before it is handed back. Answers the seat, a row that makes the item
-- but whose materials were not read, and a stale flag.
local function checkedSeat(held, spellId, itemId, count, takes)
    local seat = spellId ~= nil and held.bySpell[spellId] or nil
    local rows = seat ~= nil and { seat } or (itemId ~= nil and held.byItem[itemId]) or {}
    local unread = nil
    for i = 1, #rows do
        local same, makes = false, false
        if rows[i] <= count then
            same, makes = legacyRowMatches(rows[i], spellId, itemId, takes)
        end
        if same then return rows[i], nil, false end
        if seat ~= nil or not makes then return nil, nil, true end
        if same == nil and unread == nil then unread = rows[i] end
    end
    return nil, unread, false
end

-- Rows read in the one full walk of a list. A recipe not found by it is not in the list.
local COLD_SWEEP_MAX_ROWS = 1000

local function sweepSeats(held, count)
    held.swept = true
    local ceiling = count
    if ceiling > COLD_SWEEP_MAX_ROWS then ceiling = COLD_SWEEP_MAX_ROWS end
    for index = 1, ceiling do
        local rowSpell, rowItem = legacyRowIdentity(index)
        rememberSeat(held, rowSpell, rowItem, index)
    end
end

-- Resolve a legacy list index for the recipe the two identities and its materials (`takes`)
-- name, bounded: a seat already held is re-checked, then searched
-- `BBB.CRAFT_INDEX_RESCAN_WINDOW` rows each side, then refused (a re-filtered list is a
-- difference to show); a recipe with no seat is answered from the seat map, filled by one
-- sweep if needed. Answers the index or nil.
local function resolveLegacyIndex(cached, spellId, itemId, takes)
    if spellId == nil and itemId == nil then return nil end
    local count = readCount(clientRead(_G.GetNumTradeSkills))
    if not count or count < 1 then return nil end
    local first = positiveInt(cached)
    if first ~= nil and first <= count and legacyRowMatches(first, spellId, itemId, takes) then
        return first
    end
    local window = rescanWindow()
    local base = first or 1
    for offset = 1, window do
        local below = base - offset
        if below >= 1 and below <= count and legacyRowMatches(below, spellId, itemId, takes) then
            return below
        end
        local above = base + offset
        if above <= count and legacyRowMatches(above, spellId, itemId, takes) then
            return above
        end
    end
    local line = openProfession()
    local held = seatsFor(line, count)
    local seat, unread, stale = checkedSeat(held, spellId, itemId, count, takes)
    if stale then
        -- The player changed the list without changing its row count.
        held = resetSeats(line, count)
    end
    -- The sweep is for the COLD case only. A recipe that HAD a seat has already
    -- spent this list's whole re-resolution budget in the window above; a seat cached
    -- under the product alone may have been another recipe's.
    if seat == nil and (first == nil or spellId == nil) and not held.swept then
        sweepSeats(held, count)
        seat, unread = checkedSeat(held, spellId, itemId, count, takes)
    end
    -- An unread row is handed back last, for condition 9b to say it is unread.
    return seat or unread
end

--- CraftQueue.lua's walk reports each index it reads, so a click starts from it.
function BBB:CraftRememberIndex(spellId, itemId, index)
    local resolved = positiveInt(index)
    if resolved == nil then return false end
    local line = openProfession()
    indexCache[cacheKey(line, spellId, itemId)] = resolved
    rememberSeat(seatsFor(line, readCount(clientRead(_G.GetNumTradeSkills))),
        spellId, itemId, resolved)
    return true
end

-- ── The recipe's own live reads ─────────────────────────────────────────────

-- Modern clients only. The legacy list holds nothing but known recipes, so finding the row there is
-- enough.
local function modernRecipeInfo(spellId)
    local ns = rawget(_G, "C_TradeSkillUI")
    if type(ns) ~= "table" or not callable(ns.GetRecipeInfo) or spellId == nil then
        return nil
    end
    local info = clientRead(ns.GetRecipeInfo, spellId)
    if type(info) ~= "table" then return nil end
    return info
end

-- Whether the client flags `value` as secret: comparing one raises. Retail answers secrets in other
-- units' spellcast payloads and in restricted cooldown reads. A check that raises counts as secret.
local function secret(value)
    local predicate = rawget(_G, "issecretvalue")
    if not callable(predicate) then return false end
    local ok, flagged = pcall(predicate, value)
    return not ok or flagged == true
end

-- Nil for a secret value or anything that is no number.
local function readableNumber(value)
    if secret(value) then return nil end
    local n = tonumber(value)
    if n == nil or n ~= n then return nil end
    return n
end

-- Whether the craft call also takes materials from the banks, by the rule of Blizzard's
-- `ItemUtil.GetCraftingReagentCount`: the modern call does, unless `ReagentsFromBankAllowed` exists
-- and does not answer true. The legacy calls use the bags alone.
local function craftsFromBanks(writeFamily)
    if writeFamily ~= "modern" then return false end
    local allowed = rawget(_G, "ReagentsFromBankAllowed")
    if callable(allowed) then return clientRead(allowed) == true end
    return true
end

-- The client's count in bags and banks. Nil for a key that names one version, which no client count
-- can tell apart.
local function bankedCount(itemKey)
    local id = tonumber(itemKey:match("^i:(%d+)$"))
    if id == nil then return nil end
    local ns = rawget(_G, "C_Item")
    local count = type(ns) == "table" and ns.GetItemCount or rawget(_G, "GetItemCount")
    return readableNumber(clientRead(count, id, true, false, true, true))
end

--- How many of `itemKey` a craft can use, given `carried` in the bags. The rows and condition 9
--- both ask here, so a row and its button agree. The second answer is true when the first already
--- includes the banks.
function BBB:CraftMaterialCount(itemKey, carried)
    local have = tonumber(carried) or 0
    if type(itemKey) ~= "string" or not craftsFromBanks(self:CraftWriteFamily()) then
        return have, false
    end
    local counted = bankedCount(itemKey)
    if counted == nil then return have, false end
    if counted > have then return counted, true end
    return have, true
end

-- Item ids locked outside the bags, read once a frame; `fresh` reads them again for a press. When
-- that read fails, every id counts as locked.
local awayMemo = { at = nil, ids = nil, failed = false }

local function awayLocked(id, fresh)
    local read = BBB.Containers.playerHeldAwayIds
    if not callable(read) then return false end
    local now = frameClock()
    if fresh or awayMemo.ids == nil or now == nil or awayMemo.at ~= now then
        awayMemo.ids, awayMemo.failed = read()
        awayMemo.at = now
    end
    return awayMemo.failed == true or (type(awayMemo.ids) == "table" and awayMemo.ids[id] == true)
end

-- The game picks the stacks a craft uses, so any locked stack of the item stops it. Where the craft
-- also draws on the banks, a lock outside the bags stops it too.
local function lockStopId(id, writeFamily, fresh)
    if BBB.Containers.playerHeldKey("i:" .. id) then return true end
    return craftsFromBanks(writeFamily) and awayLocked(id, fresh) or false
end

function BBB:CraftLockStops(itemKey)
    local id = type(itemKey) == "string" and tonumber(itemKey:match("^i:(%d+)")) or nil
    if id == nil then return false end
    return lockStopId(id, self:CraftWriteFamily(), false) == true
end

-- Cast time in whole seconds; the client answers milliseconds.
local function castSeconds(spellId)
    if spellId == nil then return nil end
    local ns = rawget(_G, "C_Spell")
    local millis = nil
    if type(ns) == "table" and callable(ns.GetSpellInfo) then
        local info = clientRead(ns.GetSpellInfo, spellId)
        if type(info) == "table" then millis = info.castTime end
    elseif callable(_G.GetSpellInfo) then
        local ok, _, _, _, castTime = pcall(_G.GetSpellInfo, spellId)
        if ok then millis = castTime end
    end
    if secret(millis) then return nil end
    millis = tonumber(millis)
    if millis == nil or millis ~= millis or millis <= 0 or millis >= 600000 then return nil end
    return math.ceil(millis / 1000)
end

-- Seconds left, 0 for none, nil for no answer. Read through Professions.lua, which corrects
-- cooldowns the client reports 49 days too long after a computer restart.
local function cooldownSeconds(spellId, index)
    if not callable(BBB.ProfessionCooldownSeconds) then return nil end
    return clientRead(BBB.ProfessionCooldownSeconds, BBB, spellId, index)
end

-- A choice requires an explicit allocation. The second answer says whether the client answered.
local function unpinnedSlot(spellId)
    local ns = rawget(_G, "C_TradeSkillUI")
    if type(ns) ~= "table" or not callable(ns.GetRecipeSchematic) or spellId == nil then
        return nil, false
    end
    local schematic = clientRead(ns.GetRecipeSchematic, spellId, false)
    if type(schematic) ~= "table" then return nil, false end
    local slots = BBB.PlainValue(schematic.reagentSlotSchematics)
    if type(slots) ~= "table" then return nil, false end
    for index = 1, #slots do
        local slot = BBB.PlainValue(slots[index])
        local allowed = type(slot) == "table" and BBB.PlainValue(slot.reagents) or nil
        if type(allowed) ~= "table" or #allowed ~= 1 or BBB.PlainValue(slot.required) == false
            or (callable(BBB.CraftQualityRead) and (BBB.PlainValue(slot.dataSlotType) == 2
                or secret(slot.required) or secret(slot.dataSlotType))) then return index, true end
    end
    return nil, true
end

-- Kept for the session, because a recipe's slots do not change. Only answered reads are stored.
local slottedRecipes = {}

--- Lets the menu hold back a recipe that a click could only stop on.
function BBB:CraftUnpinnedSlot(spellId)
    local id = positiveInt(spellId)
    if id == nil then return nil end
    local held = slottedRecipes[id]
    if held == nil then
        local slot, answered = unpinnedSlot(id)
        if not answered then return nil end
        held = slot or false
        slottedRecipes[id] = held
    end
    return held or nil
end

-- Only answered reads are stored.
local targetRecipes = {}

local function liveTargetBound(self, key)
    if key == nil or not callable(self.CraftLiveRow) then return false end
    local ok, row = pcall(self.CraftLiveRow, self, key)
    return ok and type(row) == "table" and row.produces == "target"
end

--- Whether the recipe is cast on a target, such as an enchant. False where the client cannot say.
function BBB:CraftCastsOnTarget(spellId, outputItemId)
    local spell, item = positiveInt(spellId), positiveInt(outputItemId)
    local family = self:CraftWriteFamily()
    if family == "legacy" then
        return liveTargetBound(self, spell and ("s:%d"):format(spell))
            or liveTargetBound(self, item and ("i:%d"):format(item))
    end
    if family ~= "modern" or spell == nil or not callable(self.CraftTargetBound) then
        return false
    end
    local held = targetRecipes[spell]
    if held == nil then
        if modernRecipeInfo(spell) == nil then return false end
        local ok, bound = pcall(self.CraftTargetBound, self, "modern", spell)
        if not ok then return false end
        held = bound == true
        targetRecipes[spell] = held
    end
    return held
end

-- ── Progress, per task, kept across a reload ────────────────────────────────
--
-- Saved, because after a /reload the same plan returns and a finished batch would otherwise report
-- its task completed twice.
local function progressStore(create)
    return ActionKit.progressStore("craftProgress", create)
end

--- Crafts this character has recorded for the task. A new `revision` starts again at 0.
function BBB:CraftProgress(taskUid, revision)
    if type(taskUid) ~= "string" then return 0 end
    local store = progressStore(false)
    local entry = store and store[taskUid] or nil
    if type(entry) ~= "table" then return 0 end
    if revision ~= nil and entry.revision ~= revision then return 0 end
    return readCount(entry.qty) or 0
end

-- The crafts the server already has receipts for.
local function planProgress(self, taskUid)
    local record = taskRecord(self, taskUid)
    local progress = record and record.progress or nil
    if type(progress) ~= "table" then return 0 end
    return readCount(progress.qty) or 0
end

-- The larger of the plan's count and this character's own.
local function countedCrafts(self, taskUid, revision, planned)
    local done = self:CraftProgress(taskUid, revision)
    if planned > done then done = planned end
    return done
end

local function craftsDone(self, taskUid, revision)
    return countedCrafts(self, taskUid, revision, planProgress(self, taskUid))
end

--- Lets a surface show a finished task. It takes the task's record so that painting many rows does
--- not search the plan for each.
function BBB:CraftTaskProgress(task)
    if type(task) ~= "table" or type(task.taskUid) ~= "string" then return 0 end
    local progress = type(task.progress) == "table" and readCount(task.progress.qty) or nil
    return countedCrafts(self, task.taskUid, tonumber(task.revision), progress or 0)
end

-- Grows from `craftsDone`, so a lost record or another character's progress never reports less than
-- the server holds.
local function recordProgress(self, taskUid, revision, crafts)
    local store = progressStore(true)
    if store == nil then return crafts end
    local qty = craftsDone(self, taskUid, revision) + crafts
    store[taskUid] = { revision = revision, qty = qty }
    -- Prune only when the plan lists every task it holds: a task hidden for now must still read as
    -- done when it returns.
    if not callable(self.WorkflowTasks) then return qty end
    local ok, tasks, hidden = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" or hidden ~= 0 then return qty end
    local live = {}
    for index = 1, #tasks do
        local row = tasks[index]
        if type(row) == "table" and type(row.taskUid) == "string" then
            live[row.taskUid] = true
        end
    end
    for uid in pairs(store) do
        if uid ~= taskUid and not live[uid] then store[uid] = nil end
    end
    return qty
end

-- ── The session latch ───────────────────────────────────────────────────────
--
-- After the game refuses our call it refuses the next one too, so the family stays off until the
-- player lifts the latch.
local latched, latchReason = false, nil

function BBB:CraftLatched()
    return latched, latchReason
end

-- Only a player's decision may call this: `/bbb craft reset` or the Enable button. Answers whether
-- a latch stood, and its reason.
function BBB:CraftClearLatch()
    local was = latchReason
    local standing = latched
    latched, latchReason = false, nil
    return standing, was
end

local function latch(self, reason)
    latched, latchReason = true, reason
    ActionKit.degrade(self, FAMILY, reason)
end

-- ── Receipts and the ledger row ─────────────────────────────────────────────

local receipt = ActionKit.receipt

-- Sent only while a plan is active. The plan's stamps are read again where the caller holds only a
-- task id, because the server refuses a receipt without a sequence.
local function blockedReceipt(self, prepared, reason)
    if type(prepared) ~= "table" or type(prepared.taskUid) ~= "string" then
        return false
    end
    if planState(self) == nil then return false end
    local sequence, deviceRef = prepared.planSequence, prepared.deviceRef
    local revision = prepared.taskRevision
    if sequence == nil then
        local stamps = self:WorkflowReceiptStamps()
        if stamps == nil then return false end
        sequence, deviceRef = stamps.planSequence, stamps.deviceRef
    end
    if revision == nil then
        local record = taskRecord(self, prepared.taskUid)
        revision = record and tonumber(record.revision) or nil
    end
    return receipt(self, "task_blocked", {
        planSequence = sequence,
        deviceRef = deviceRef,
        taskUid = prepared.taskUid,
        taskRevision = revision,
        reasonCode = BBB.CRAFT_WIRE_REASONS[reason] or reason,
    })
end

-- Carries no task or plan id: the row records a craft, whichever lane made it.
local function ledgerRow(self, details)
    if not callable(self.RecordLedgerObservation) then return false, "no_lane" end
    local ok, stored, word = pcall(self.RecordLedgerObservation, self,
        "craft_observed", details)
    if not ok then return false, "raised" end
    return stored == true, word
end

-- The materials the client lists for the recipe, and whether it listed all of them. The game
-- consumes these, whatever the request says.
local function clientReagents(self, family, ref)
    if ref == nil or not callable(self.CraftReadRecipe) then return nil, false end
    local ok, record = pcall(self.CraftReadRecipe, self, family, ref)
    if not ok or type(record) ~= "table" or type(record.reagents) ~= "table" then
        return nil, false
    end
    local list = {}
    for _, entry in ipairs(record.reagents) do
        local id = type(entry) == "table" and positiveInt(entry.itemId) or nil
        if id ~= nil then
            list[#list + 1] = { id = id, qty = positiveInt(entry.qty),
                alternatives = entry.alternatives }
        end
    end
    return list, record.readable == true and #list == #record.reagents
end

-- Whether the request's required materials match the client's own, item for item.
local function sameMaterials(reagents, client)
    local left = {}
    for _, entry in ipairs(client) do
        if entry.qty == nil or entry.alternatives ~= nil then return false end
        left[entry.id] = (left[entry.id] or 0) + entry.qty
    end
    for i = 1, #reagents do
        local entry = reagents[i]
        if type(entry) == "table" and entry.o ~= true then
            local id = type(entry.k) == "string" and tonumber(entry.k:match("^i:(%d+)")) or nil
            local qty = positiveInt(entry.q)
            if id == nil or qty == nil then return false end
            left[id] = (left[id] or 0) - qty
        end
    end
    for _, count in pairs(left) do
        if count ~= 0 then return false end
    end
    return true
end

-- ── The plan lane's own conditions ──────────────────────────────────────────
--
-- Answers `inputs`, or nil with the refusal word and a `{ condition, field, was, now }` diff.
local function planInputs(self, request)
    if type(request.taskUid) ~= "string" then return nil, "validation_failed" end
    local uid = request.taskUid

    local state = planState(self)
    if state == nil then return nil, "plan_stale" end
    local action, reason = actionFor(self, uid)
    if action == nil then return nil, reason or "plan_stale" end

    local record = taskRecord(self, uid)
    if record == nil then return nil, "plan_stale" end

    -- The plan may have changed since the row was drawn.
    local shown = tonumber(request.taskRevision)
    local live = tonumber(record.revision)
    if shown ~= nil and live ~= nil and shown ~= live then
        return nil, "revalidation_diff",
            { condition = 2, field = "revision", was = shown, now = live }
    end

    -- Two characters on one realm can share a profession, so nothing else would catch this.
    if record.assignedCharacter ~= nil then
        local okName, name = guarded(self.GetPlayerName, self)
        if not okName then name = nil end
        if type(name) ~= "string" or name ~= record.assignedCharacter then
            return nil, "wrong_character",
                { condition = 3, field = "character",
                  was = record.assignedCharacter, now = name }
        end
    end

    -- `MatchesWorkflowScope` also decides whether the plan offers the task, so the two cannot
    -- disagree.
    local okScope, inScope, axis = false, nil, nil
    if callable(self.MatchesWorkflowScope) then
        okScope, inScope, axis = pcall(self.MatchesWorkflowScope, self,
            record.scopeKind, record.scopeValue, record.scopeGameVersion)
    end
    if not okScope or inScope ~= true then
        if okScope and axis == "character" then
            local _, key = guarded(self.GetPlayerRegionCharacterKey, self)
            return nil, "wrong_character",
                { condition = 4, field = "character", was = record.scopeValue, now = key }
        end
        if okScope and axis == "realm" then
            local now
            if record.scopeKind == "character" then
                local _, key = guarded(self.GetPlayerRegionCharacterKey, self)
                now = key
            else
                local _, marketKey = guarded(self.GetMarketKey, self)
                local _, realmKey = guarded(self.GetRealmKey, self)
                now = marketKey or realmKey
            end
            return nil, "wrong_realm",
                { condition = 4, field = "realm", was = record.scopeValue, now = now }
        end
        if okScope and axis == "game_version" then
            -- `was` is the version that disagreed: the task's own `scopeGameVersion`, else the
            -- scope's value.
            local _, version = guarded(self.WorkflowScopeGameVersion, self)
            local was = record.scopeValue
            if record.scopeGameVersion ~= nil and record.scopeGameVersion ~= version then
                was = record.scopeGameVersion
            end
            return nil, "wrong_realm",
                { condition = 4, field = "game_version", was = was, now = version }
        end
        return nil, "wrong_realm", { condition = 4, field = "realm" }
    end

    -- A broken cast limit stops the press. Read as no limit, it would craft more than the button
    -- said.
    if request.castLimit ~= nil and positiveInt(request.castLimit) == nil then
        return nil, "validation_failed"
    end
    local recipe = type(action.recipe) == "table" and action.recipe or nil
    local stamps = self:WorkflowReceiptStamps(uid, live or shown) or {}
    return {
        lane = "plan",
        action = action, allocation = request.allocation,
        taskUid = uid,
        taskRevision = live or shown,
        planSequence = stamps.planSequence,
        deviceRef = stamps.deviceRef,
        wantedProfession = recipe and recipe.profession or nil,
        recipeName = recipe and recipe.name or nil,
        spellId = positiveInt(recipe and recipe.spellId),
        outputItemId = tonumber(tostring(action.outputItemKey or ""):match("^i:(%d+)")),
        outputQtyPerCraft = positiveInt(action.outputQtyPerCraft) or 1,
        reagents = type(action.reagents) == "table" and action.reagents or {},
        requested = positiveInt(action.qty) or 1,
        castLimit = positiveInt(request.castLimit),
        applyConcentration = action.applyConcentration == true,
        itemTargetRule = action.itemTargetRule,
    }
end

-- ── The local lane's inputs ─────────────────────────────────────────────────
--
-- Reads no plan, so this lane works without the website or the desktop app. An unreadable material
-- list is refused.
local function localInputs(self, request)
    local key = type(request.key) == "string" and request.key or nil
    local spellId = positiveInt(request.spellId)
    if spellId == nil and key ~= nil then
        spellId = positiveInt(tonumber(key:match("^s:(%d+)$")))
    end
    local outputItemId = positiveInt(request.itemId)
    if outputItemId == nil and key ~= nil then
        outputItemId = positiveInt(tonumber(key:match("^i:(%d+)$")))
    end

    local list = type(request.reagents) == "table" and request.reagents or {}
    if #list == 0 or #list > MAX_LOCAL_REAGENTS then
        return nil, "validation_failed"
    end
    local reagents = {}
    for index = 1, #list do
        local entry = list[index]
        local itemKey = type(entry) == "table" and entry.k or nil
        local qty = type(entry) == "table" and positiveInt(entry.q) or nil
        if type(itemKey) ~= "string" or not itemKey:match("^i:%d+")
            or qty == nil then
            return nil, "validation_failed"
        end
        reagents[index] = { k = itemKey, q = qty, o = entry.o == true }
    end

    -- A broken quantity or cast limit stops the press, as in the plan lane.
    if (request.qty ~= nil and readCount(request.qty) == nil)
        or (request.castLimit ~= nil and positiveInt(request.castLimit) == nil) then
        return nil, "validation_failed"
    end

    -- Without `taskUid` and `planSequence`, no task receipt can be written for a local craft.
    local profession = request.profession
    return {
        lane = "local",
        -- Kept so the click checks the same row again.
        request = request,
        allocation = request.allocation, applyConcentration = request.applyConcentration == true,
        wantedProfession = type(profession) == "string" and profession or nil,
        recipeName = type(request.recipeName) == "string" and request.recipeName or nil,
        spellId = spellId,
        outputItemId = outputItemId,
        cachedIndex = positiveInt(request.index),
        outputQtyPerCraft = positiveInt(request.outputQtyPerCraft) or 1,
        reagents = reagents,
        -- A zero stays zero and condition 14 refuses it. Raising it to one would craft something
        -- nobody asked for.
        requested = readCount(request.qty) or 1,
        castLimit = positiveInt(request.castLimit),
    }
end

-- ── The conditions no window decides ────────────────────────────────────────

-- Answers the crafts for this click and the crafts still wanted. The caller's limit is an input,
-- because `commit` works the number out again; it can only lower it.
local function batchOf(self, inputs)
    local requested, done = inputs.requested, 0
    if inputs.taskUid ~= nil then
        done = craftsDone(self, inputs.taskUid, inputs.taskRevision)
    end
    local remaining = requested - done
    if remaining < 1 then
        return nil, "revalidation_diff",
            { condition = 14, field = "remaining", was = requested, now = done }
    end
    local casts = math.min(castCeiling(), remaining)
    local limit = positiveInt(inputs.castLimit)
    if limit ~= nil and limit < casts then casts = limit end
    return casts, remaining
end

-- Optional materials are not checked, because the craft call is never given them.
local function lockedStop(reagents, writeFamily)
    for i = 1, #reagents do
        local entry = reagents[i]
        if type(entry) == "table" and type(entry.k) == "string" and entry.o ~= true then
            local id = tonumber(entry.k:match("^i:(%d+)"))
            if id ~= nil and lockStopId(id, writeFamily, true) then
                return "player_locked", { condition = "9a", field = entry.k }
            end
        end
    end
    return nil
end

-- `carriedFor` matches the full key, version included. A plain key that falls short in the bags may
-- still be covered by the banks.
local function shortStop(self, reagents, casts, shot)
    for i = 1, #reagents do
        local entry = reagents[i]
        if type(entry) == "table" and type(entry.k) == "string" then
            local need = (positiveInt(entry.q) or 0) * casts
            local have, banks = carriedFor(shot, entry.k), false
            if entry.o ~= true and have < need then
                have, banks = self:CraftMaterialCount(entry.k, have)
            end
            if entry.o ~= true and have < need then
                return "insufficient_materials", { condition = 9, field = entry.k,
                    was = need, now = have, banks = banks == true or nil }
            end
        end
    end
    return nil
end

-- What would stop a local craft even with its window open. Asked first, so the button that opens
-- the window shows only where a craft can follow.
local function windowlessStop(self, inputs)
    if inputs.lane ~= "local" or not callable(self.ProfessionOpenPress) then return nil end
    local casts, reason, diff = batchOf(self, inputs)
    if casts == nil then return reason, diff end
    reason, diff = lockedStop(inputs.reagents, (self:CraftWriteFamily()))
    if reason ~= nil then return reason, diff end
    local shot = self:CraftContainerSnapshot()
    reason, diff = shortStop(self, inputs.reagents, casts, shot)
    if reason ~= nil then return reason, diff end
    -- The game's own read may answer nothing while the window is shut.
    local cooldown = cooldownSeconds(inputs.spellId, nil)
    if cooldown == nil or cooldown <= 0 then
        cooldown = clientRead(self.ProfessionOpenCooldown, self, inputs.spellId)
    end
    if cooldown ~= nil and cooldown > 0 then
        return "on_cooldown", { condition = 10, field = "cooldown", now = cooldown }
    end
    if shot.readable and shot.free < 1 then
        return "insufficient_bag_space", { condition = 11, field = "free", now = shot.free }
    end
    return nil
end

-- ── The conditions, in one function ─────────────────────────────────────────
--
-- Runs in `prepare` and again in `commit`, inside the click. Answers the resolved call, or nil, the
-- refusal word and a diff.
local function revalidate(self, request)
    local function stop(reason, diff)
        return nil, reason, diff
    end

    if type(request) ~= "table" then return stop("validation_failed") end

    local resolve = request.lane == "local" and localInputs or planInputs
    local inputs, reason, diff = resolve(self, request)
    if inputs == nil then return stop(reason or "validation_failed", diff) end

    -- A Retail window names its profession and its expansion's child line; either one matches.
    local open, openChild = openProfession()
    local wanted, shut = inputs.wantedProfession, nil
    if open == nil then
        shut = { condition = 5, field = "profession" }
    elseif type(wanted) == "string" and wanted ~= "" and wanted ~= open
        and wanted ~= openChild then
        shut = { condition = 5, field = "profession", was = wanted, now = openChild or open }
    end
    if shut ~= nil then
        reason, diff = windowlessStop(self, inputs)
        if reason ~= nil then return stop(reason, diff) end
        return stop("house_closed", shut)
    end
    -- A linked, guild or crafting order book opens in the same window under the same profession
    -- name.
    if callable(self.CraftForeignRead) then
        local ok, read = pcall(self.CraftForeignRead, self)
        if ok and type(read) == "string" then
            return stop("house_closed", { condition = 5, field = "foreign", now = read })
        end
    end

    local writeFamily = self:CraftWriteFamily()
    if writeFamily == nil or writeFamily == "craft" then
        -- `DoCraft` is never called: an enchant leaves no item, so its result could not be
        -- observed.
        return stop("adapter_unsupported", { condition = 7, field = "write_family" })
    end

    local spellId = inputs.spellId
    local outputItemId = inputs.outputItemId
    -- Whether the legacy row at `at` takes this request's materials, nil where it was not read
    -- whole. The wire's `reagentSignature` is made of the same list.
    local function takes(at)
        local list, read = clientReagents(self, "legacy", at)
        if not read then return nil end
        return sameMaterials(inputs.reagents, list)
    end

    -- The list can be read only with a window open, so this follows condition 5.
    if inputs.lane == "local" then
        local named = true
        if writeFamily == "modern" then
            named = spellId == nil or modernRecipeInfo(spellId) ~= nil
        elseif spellId ~= nil or outputItemId ~= nil then
            local key = cacheKey(open, spellId, outputItemId)
            local seat = resolveLegacyIndex(inputs.cachedIndex or indexCache[key],
                spellId, outputItemId, takes)
            named = seat ~= nil
            -- Saves condition 7 a second search.
            if seat ~= nil then indexCache[key] = seat end
        end
        if not named then
            return stop("revalidation_diff", { condition = 0, field = "row" })
        end
    end

    local info = modernRecipeInfo(spellId)
    if info ~= nil and BBB.PlainValue(info.learned) == false then
        return stop("recipe_unavailable", { condition = 6, field = "recipe" })
    end

    local index = nil
    if writeFamily == "modern" then
        if spellId == nil then
            return stop("index_mismatch", { condition = 7, field = "spellId" })
        end
        if info == nil then
            return stop("recipe_unavailable", { condition = 6, field = "recipe" })
        end
    else
        local key = cacheKey(open, spellId, outputItemId)
        index = resolveLegacyIndex(indexCache[key], spellId, outputItemId, takes)
        if index == nil then
            return stop("index_mismatch",
                { condition = 7, field = "index", was = indexCache[key] })
        end
        indexCache[key] = index
    end

    -- An enchant waits for the player to pick an item, so the call would only fill the cursor.
    if callable(self.CraftTargetBound) then
        local ref = writeFamily == "modern" and spellId or index
        local ok, bound = pcall(self.CraftTargetBound, self, writeFamily, ref)
        if ok and bound == true then
            return stop("adapter_unsupported",
                { condition = 7, field = "requires_target" })
        end
    end

    local allocation, slot = nil, unpinnedSlot(spellId)
    if inputs.allocation ~= nil then
        local why
        if writeFamily == "modern" and callable(self.CraftQualityValidate) then
            allocation, why = self:CraftQualityValidate(inputs)
        end
        if not allocation then
            return stop("revalidation_diff", { condition = 8, field = why or "allocation" })
        end
    elseif slot ~= nil or (writeFamily == "modern" and callable(self.CraftQualityRead)
        and (BBB.PlainValue(info.supportsQualities) == true or secret(info.supportsQualities))) then
        return stop("revalidation_diff", { condition = 8, field = "slot", now = slot })
    end

    if inputs.applyConcentration == true and not allocation then
        return stop("validation_failed",
            { condition = "8b", field = "applyConcentration", was = true })
    end
    local rule = inputs.itemTargetRule
    if rule ~= nil and rule ~= "none" then
        return stop("validation_failed",
            { condition = "8b", field = "itemTargetRule", was = rule })
    end

    -- The batch size comes first, because condition 9 multiplies by it.
    local requested = inputs.requested
    local casts, remaining, batchDiff = batchOf(self, inputs)
    if casts == nil then return stop(remaining, batchDiff) end

    local reagents, client, whole = inputs.reagents
    if allocation then
        if casts ~= 1 then return stop("validation_failed") end
        -- Selected finishing materials count too. Combine repeated items before checking stock.
        reagents, client, whole = {}, {}, true
        for i, part in ipairs(allocation.reagents) do
            reagents[i] = { k = "i:" .. part.itemId, q = part.qty }
            client[i] = { id = part.itemId, qty = part.qty }
        end
        if inputs.lane == "local" and not sameMaterials(inputs.reagents, client) then
            return stop("revalidation_diff", { condition = 8, field = "allocation" })
        end
    else
        client, whole = clientReagents(self, writeFamily, writeFamily == "modern" and spellId or index)
    end
    reason, diff = lockedStop(reagents, writeFamily)
    if reason ~= nil then return stop(reason, diff) end
    for _, entry in ipairs(client or {}) do
        local ids = { entry.id }
        for _, other in ipairs(type(entry.alternatives) == "table" and entry.alternatives or {}) do
            ids[#ids + 1] = positiveInt(other)
        end
        for _, id in ipairs(ids) do
            if lockStopId(id, writeFamily, true) then
                return stop("player_locked", { condition = "9a", field = "i:" .. id })
            end
        end
    end

    local shot = self:CraftContainerSnapshot()
    if allocation and not shot.readable then
        return stop("revalidation_diff", { condition = "9b", field = "unread" })
    end
    reason, diff = shortStop(self, reagents, casts, shot)
    if reason ~= nil then return stop(reason, diff) end

    -- No answer is not a stop: most Classic clients give none.
    local cooldown = cooldownSeconds(spellId, index)
    if cooldown ~= nil and cooldown > 0 then
        return stop("on_cooldown",
            { condition = 10, field = "cooldown", now = cooldown })
    end

    -- The rule by which the game greys its own Create button. No answer is not a stop.
    local key = spellId ~= nil and "s:" .. spellId or nil
    local needs = key ~= nil and callable(self.CraftNeedText) and self:CraftNeedText(key) or nil
    if needs ~= nil then
        return stop("revalidation_diff", { condition = "10a", field = "needs", now = needs, key = key })
    end

    if shot.readable and shot.free < 1 then
        return stop("insufficient_bag_space",
            { condition = 11, field = "free", now = shot.free })
    end

    -- A combat state that cannot be read counts as combat.
    if inCombat("closed") then return stop("in_combat", { condition = 12 }) end

    if latched then
        return stop("adapter_unsupported",
            { condition = 13, field = "latch", now = latchReason })
    end

    -- A slot the client did not list may take a locked stack, and a material list made for another
    -- recipe must not be crafted.
    if not whole then
        return stop("revalidation_diff", { condition = "9b", field = "unread" })
    end
    if not sameMaterials(reagents, client) then
        return stop("revalidation_diff", { condition = "9b", field = "reagents" })
    end

    return {
        lane = inputs.lane,
        request = inputs.request,
        taskUid = inputs.taskUid,
        taskRevision = inputs.taskRevision,
        planSequence = inputs.planSequence,
        deviceRef = inputs.deviceRef,
        writeFamily = writeFamily,
        call = WRITE_CALL[writeFamily],
        spellId = spellId,
        index = index,
        recipeName = inputs.recipeName,
        profession = open,
        outputItemId = outputItemId,
        outputQtyPerCraft = inputs.outputQtyPerCraft,
        requestedQty = requested,
        remaining = remaining,
        casts = casts,
        castLimit = inputs.castLimit,
        reagents = reagents,
        clientReagents = client,
        allocation = allocation and allocation.token, payload = allocation and allocation.payload,
        concentrate = allocation and allocation.apply,
        snapshot = shot,
        asOf = frameClock(),
    }, nil, nil
end

--- A copy without task fields, so a local craft can never reach the plan lane.
local function asLocal(request)
    if type(request) ~= "table" then return nil end
    local copy = {}
    for key, value in pairs(request) do copy[key] = value end
    copy.lane = "local"
    copy.taskUid, copy.taskRevision = nil, nil
    return copy
end

-- ── The observation window ──────────────────────────────────────────────────
--
-- The player's spellcast events say how the batch went.
local OBSERVE_EVENTS = {
    "UNIT_SPELLCAST_START",
    "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED",
    "UPDATE_TRADESKILL_CAST_STOPPED", "BAG_UPDATE", "BAG_UPDATE_DELAYED",
}

-- Events that can be registered for one unit alone.
local PLAYER_UNIT_EVENTS = {
    UNIT_SPELLCAST_START = true,
    UNIT_SPELLCAST_SUCCEEDED = true, UNIT_SPELLCAST_INTERRUPTED = true,
    UNIT_SPELLCAST_FAILED = true,
}

local observer = nil
local pending = nil

-- ── Every batch, numbered, and how it ended ─────────────────────────────────
--
-- Lets a surface read how the batch its own click opened ended.
local BATCH_OUTCOMES_KEPT = 8
local batchSerial = 0
local batchOutcomes = {}

--- The newest batch's number, 0 before the first.
function BBB:CraftBatchSerial()
    return batchSerial
end

--- The result, the reason and the crafts counted; nil while the batch still runs and for one too
--- old to be kept.
function BBB:CraftBatchOutcome(serial)
    local kept = type(serial) == "number" and batchOutcomes[serial] or nil
    if kept == nil then return nil end
    return kept.result, kept.reasonCode, kept.crafts
end

-- What the bags gained: at least what the crafts yield, since the last lot can trail another bag change,
-- and at most what the casts could.
local function observedOutput(row, after, crafts)
    local least, ceiling = crafts * row.outputQtyPerCraft, row.casts * row.outputQtyPerCraft
    if row.outputItemId ~= nil then
        local before = row.snapshot.byId[row.outputItemId] or 0
        local now = after.byId[row.outputItemId] or 0
        return math.max(least, math.min(now - before, ceiling))
    end
    return least
end

-- Safe to call twice: the deadline and the completion event may both reach it.
function BBB:CraftSettle()
    local row = pending
    if row == nil then return nil end
    pending = nil

    local after = self:CraftContainerSnapshot()
    local crafts = row.completed
    if crafts > row.casts then crafts = row.casts end
    if crafts < 0 then crafts = 0 end

    local result, reasonCode
    if row.refused ~= nil then
        -- Only for a refusal tied to our call, never for a deadline that passed.
        result, reasonCode = "failed", "client_error"
    elseif crafts > 0 then
        -- A batch cut short is still confirmed, with fewer crafts; "cancelled" would make the
        -- website queue the finished ones again.
        result, reasonCode = "confirmed", nil
    elseif row.interrupted then
        result, reasonCode = "cancelled", "interrupted"
    elseif row.failed then
        result, reasonCode = "failed", "unknown_failure"
    else
        -- No event came. The craft may only be slow, so this is not a failure.
        result, reasonCode = "unknown", nil
    end

    if row.serial ~= nil then
        batchOutcomes[row.serial] = { result = result, reasonCode = reasonCode,
            crafts = crafts }
        batchOutcomes[row.serial - BATCH_OUTCOMES_KEPT] = nil
    end
    local now = frameClock()
    if result ~= "cancelled" and now ~= nil and row.startedAt ~= nil and callable(self.CraftBatchEnded) then
        self:CraftBatchEnded(now - row.startedAt)
    end

    -- Recorded before the receipt, which must carry the task's running total: the server keeps the
    -- larger number. The cap is the server's integer limit.
    if crafts > 0 and row.taskUid ~= nil then
        recordProgress(self, row.taskUid, row.taskRevision, crafts)
    end
    local total = crafts
    if row.taskUid ~= nil then
        total = craftsDone(self, row.taskUid, row.taskRevision)
        if total > 2147483647 then total = 2147483647 end
    end

    if row.planSequence ~= nil then
        receipt(self, "action_result_observed", {
            planSequence = row.planSequence,
            deviceRef = row.deviceRef,
            taskUid = row.taskUid,
            taskRevision = row.taskRevision,
            payload = { result = result, progress = { qty = total } },
            reasonCode = reasonCode,
        })
    end

    if crafts > 0 and row.taskUid ~= nil and row.planSequence ~= nil
        and total >= row.requestedQty then
        receipt(self, "task_completed", {
            planSequence = row.planSequence,
            deviceRef = row.deviceRef,
            taskUid = row.taskUid,
            taskRevision = row.taskRevision,
        })
    end

    -- Nothing is written for a batch nobody observed, since the server would attach real material
    -- costs to it.
    if crafts > 0 then
        ledgerRow(self, {
            basis = "client_event",
            crafts = crafts,
            outputItemId = row.outputItemId,
            outputQty = observedOutput(row, after, crafts),
            recipeName = row.recipeName,
            recipeSpellId = row.spellId,
        })
    end
    return result, crafts
end

-- The player may cast other spells meanwhile, so the spell id must match. Where either id is
-- missing, the cast counts as ours.
local function castIsOurs(unit, spellId)
    -- A secret unit cannot be compared, so it does not count as the player.
    if secret(unit) or unit ~= "player" then return false end
    if pending == nil or pending.spellId == nil then return true end
    local reported = readableNumber(spellId)
    if reported == nil then return true end
    return reported == pending.spellId
end

-- Once our cast has started, a stop under another GUID is a second attempt the client refused, not
-- our cast ending. Before any start, it is our call failing.
local function stopIsOurs(unit, guid, spellId)
    if not castIsOurs(unit, spellId) then return false end
    local started = pending.castGUID
    if started == nil or guid == nil or secret(guid) then return true end
    return guid == started
end

-- How many of the product the bags gained; nil where that cannot be told.
local function productGained(row)
    if row.outputItemId == nil or type(row.snapshot) ~= "table" then return nil end
    local ok, after = pcall(BBB.CraftContainerSnapshot, BBB)
    if not ok or type(after) ~= "table" or type(after.byId) ~= "table" then return nil end
    local before = type(row.snapshot.byId) == "table" and row.snapshot.byId[row.outputItemId]
        or 0
    return (after.byId[row.outputItemId] or 0) - before
end

-- Whether the last cast's product is in the bags. With several casts, an earlier one's bag change
-- must not settle the batch one short.
local function lastLotLanded(row)
    if row.casts <= 1 then return row.sawBags == true end
    if (row.bagRounds or 0) >= row.casts then return true end
    local gained = productGained(row)
    return gained ~= nil and gained >= row.casts * (row.outputQtyPerCraft or 1)
end

-- How many crafts' worth of materials left the bags; nil where the materials disagree, for example
-- when one came from a bank.
local function materialCasts(row)
    local list = row.reagents
    if type(list) ~= "table" or type(row.snapshot) ~= "table" then return nil end
    local ok, after = pcall(BBB.CraftContainerSnapshot, BBB)
    if not ok or type(after) ~= "table" then return nil end
    local casts = nil
    for i = 1, #list do
        local entry = list[i]
        local qty = type(entry) == "table" and entry.o ~= true and positiveInt(entry.q) or nil
        if qty ~= nil then
            local gone = math.floor((carriedFor(row.snapshot, entry.k) - carriedFor(after, entry.k)) / qty)
            if casts == nil then casts = gone elseif gone ~= casts then return nil end
        end
    end
    return casts
end

-- Whether a batch the client stopped may settle. Where a cast has begun and not ended, or materials and
-- product both show more crafts than were reported, another report is still to come.
local function stoppedLanded(row)
    if row.castGUID ~= nil then return false end
    local made = materialCasts(row)
    local gained = made ~= nil and productGained(row) or nil
    if gained ~= nil then
        local lot = row.completed * (row.outputQtyPerCraft or 1)
        if made > row.completed and gained > lot then return false end
        if made == row.completed and gained == lot then return true end
    end
    return (row.bagRounds or 0) >= row.completed
end

-- Each cast extends the deadline, so a long batch does not settle while it still runs.
local function extendDeadline(row)
    local now = frameClock()
    if now == nil or row.deadline == nil then return end
    local left = row.casts - row.completed
    local wanted = now + observeTimeout() + (left > 0 and (row.perCast or 0) or 0)
    if wanted > row.deadline then row.deadline = wanted end
end

-- Recent casts of the plan lane, so CraftQueue.lua can tell them from the player's own. The two
-- files' frames hear one event in either order.
local PLAN_CASTS_KEPT = 8
local planCasts = {}
-- A plan cast with an unreadable GUID is known by its spell and the frame it was heard in.
local planCastUnnamed = { spell = nil, at = nil }

local function rememberPlanCast(guid, spellId)
    if pending == nil or pending.lane ~= "plan" then return end
    if guid == nil or secret(guid) then
        -- Without a readable spell the cast could not be recognised again.
        local spell = readableNumber(spellId)
        if spell ~= nil then planCastUnnamed.spell, planCastUnnamed.at = spell, frameClock() end
        return
    end
    planCasts[#planCasts + 1] = guid
    if #planCasts > PLAN_CASTS_KEPT then table.remove(planCasts, 1) end
end

-- A window past its deadline closes before it counts anything more: a later cast may be the
-- player's own.
local function windowLapsed()
    local now = frameClock()
    return now ~= nil and pending.deadline ~= nil and now >= pending.deadline
end

-- The recipe, queue and ledger listeners may hear the same successful cast in any order.
local landed = {}

if callable(BBB.CraftQualitySaved) then
    function BBB:CraftAllocationForCast(spell, guid)
        guid = BBB.PlainValue(guid)
        if landed.spell == spell and ((guid and guid == landed.guid)
            or (not guid and landed.at and landed.at == frameClock())) then
            return landed.token
        end
        if pending and pending.allocation and pending.spellId == spell and pending.completed == 0
            and not windowLapsed() and (not pending.castGUID or pending.castGUID == guid) then
            return pending.allocation
        end
    end
end

local followStopped

-- A cast the game stopped moves nothing in the bags, which is what a surface repaints on, and the
-- game can stop it inside the call, before the press waits for it. So the press hears a frame on.
local function settleStopped()
    BBB:CraftSettle()
    BBB.ClientAfter(0, followStopped)
end

-- Records and settles, and never starts a craft.
local function onObserveEvent(_, event, a1, a2, a3)
    if event == "BAG_UPDATE" or event == "BAG_UPDATE_DELAYED" then
        invalidateSnapshot()
        if pending == nil then return end
        if windowLapsed() then
            BBB:CraftSettle()
            return
        end
        pending.sawBags = true
        -- `DoTradeSkill` reports the cast inside the call, while the bags change later. BAG_UPDATE
        -- fires once per bag, so only BAG_UPDATE_DELAYED counts as a round.
        if event == "BAG_UPDATE_DELAYED" then
            pending.bagRounds = (pending.bagRounds or 0) + 1
            if pending.completed >= pending.casts
                or (pending.stopped and stoppedLanded(pending)) then
                BBB:CraftSettle()
            end
        end
        return
    end
    if pending == nil then return end
    if windowLapsed() then
        BBB:CraftSettle()
        return
    end
    if event == "UNIT_SPELLCAST_START" then
        -- Each cast of a batch has its own GUID; the latest is the one running.
        if castIsOurs(a1, a3) and pending.spellId ~= nil
            and readableNumber(a3) == pending.spellId
            and type(a2) == "string" and not secret(a2) then
            pending.castGUID = a2
        end
        return
    end
    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        if not castIsOurs(a1, a3) then return end
        if pending.allocation then
            if BBB.PlainValue(a3) ~= pending.spellId
                or (pending.castGUID and BBB.PlainValue(a2) ~= pending.castGUID) then return end
            landed = { spell = pending.spellId, token = pending.allocation,
                guid = BBB.PlainValue(a2), at = frameClock() }
        end
        pending.completed = pending.completed + 1
        -- A stop before the next START means the next cast failed to begin.
        pending.castGUID = nil
        rememberPlanCast(a2, a3)
        -- On clients that report the cast after the bags changed, the batch settles here.
        if (pending.completed >= pending.casts and lastLotLanded(pending))
            or (pending.stopped and stoppedLanded(pending)) then
            BBB:CraftSettle()
            return
        end
        extendDeadline(pending)
        return
    end
    if event == "UNIT_SPELLCAST_FAILED" then
        if not stopIsOurs(a1, a2, a3) then return end
        pending.failed = true
        settleStopped()
        return
    end
    if event == "UNIT_SPELLCAST_INTERRUPTED" then
        if not stopIsOurs(a1, a2, a3) then return end
        pending.interrupted = true
        settleStopped()
        return
    end
    if event == "UPDATE_TRADESKILL_CAST_STOPPED" then
        -- The client fires this at the end of every modern batch, before the last product reaches
        -- the bags. After a reported cast, or while one that began has not ended, it only marks the
        -- batch as ending; before any cast it means a cancelled batch.
        if pending.completed > 0 or pending.castGUID ~= nil then
            pending.stopped = true
            return
        end
        pending.interrupted = true
        settleStopped()
    end
end

-- Built on first use, so a player who never crafts pays for no frame.
ensureObserver = function()
    if observer ~= nil then return true end
    if not callable(_G.CreateFrame) then return false end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" then return false end
    observer = frame
    if callable(frame.SetScript) then
        pcall(frame.SetScript, frame, "OnEvent", onObserveEvent)
    end
    if callable(frame.RegisterEvent) then
        -- RegisterEvent raises on an unknown event, so each has its own pcall. The spellcast events
        -- are taken for the player alone, because Retail marks other units' payloads secret.
        for index = 1, #OBSERVE_EVENTS do
            local name = OBSERVE_EVENTS[index]
            if PLAYER_UNIT_EVENTS[name] and callable(frame.RegisterUnitEvent) then
                pcall(frame.RegisterUnitEvent, frame, name, "player")
            else
                pcall(frame.RegisterEvent, frame, name)
            end
        end
    end
    return true
end

-- Called just before a protected call, so no client gets the listener's frame at load.
local function armRefusalChannel(self)
    if callable(self.ArmProtectionListener) then
        pcall(self.ArmProtectionListener, self)
    end
end

function BBB:InitCraftAdapter()
    return self:CraftEnsureAdapter()
end

-- ── describe: capability only ───────────────────────────────────────────────

--- Only client reads, so an idle panel may call it at any time.
function BBB:CraftDescribe()
    self:CraftEnsureAdapter()
    if not callable(self.ActionFamilyEnabled) then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, FAMILY)
    if not ok or enabled ~= true then
        return { available = false, reason = "kill_switch_off", generation = "n/a" }
    end
    local writeFamily = self:CraftWriteFamily()
    if writeFamily == nil or writeFamily == "craft" then
        return { available = false, reason = "api_absent", generation = "n/a" }
    end
    if latched then
        return { available = false, reason = "unverified_client", generation = "n/a" }
    end
    if openProfession() == nil then
        return { available = false, reason = "frame_closed", generation = "n/a" }
    end
    return { available = true, reason = "ok", generation = "n/a" }
end

-- ── The plan lane's entry ───────────────────────────────────────────────────

-- Only reads. Answers whether the task could run, the refusal word, the resolved batch and the
-- diff.
function BBB:CraftTaskCanRun(task)
    local uid = type(task) == "table" and task.taskUid or task
    local revision = type(task) == "table" and task.taskRevision or nil
    -- The row's own limit, so the answer matches what the press will make.
    local limit = type(task) == "table" and task.castLimit or nil
    if type(uid) ~= "string" then return false, "validation_failed" end
    if not callable(self.ActionFamilyEnabled) then return false, "adapter_unsupported" end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, FAMILY)
    if not ok or enabled ~= true then return false, "adapter_disabled" end
    local resolved, reason, diff = revalidate(self, { taskUid = uid, taskRevision = revision,
        castLimit = limit, allocation = type(task) == "table" and task.allocation or nil })
    if resolved == nil then return false, reason, nil, diff end
    return true, nil, resolved
end

-- ── The local lane's named entry ────────────────────────────────────────────

-- Only reads; answers as `CraftTaskCanRun` does.
function BBB:CraftLocalCanRun(request)
    if type(request) ~= "table" then return false, "validation_failed" end
    if not callable(self.ActionFamilyEnabled) then return false, "adapter_unsupported" end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, FAMILY)
    if not ok or enabled ~= true then return false, "adapter_disabled" end
    local resolved, reason, diff = revalidate(self, asLocal(request))
    if resolved == nil then return false, reason, nil, diff end
    return true, nil, resolved
end

-- ── commit: the one place a craft call is reachable ─────────────────────────

local function commitRefusal(self, prepared, reason, diff)
    blockedReceipt(self, prepared, reason)
    return ActionKit.commitRefusal(prepared, reason, diff, "casts", latched)
end

-- Only a refusal of our own call may set the latch.
local refusalVerdict = ActionKit.refusalVerdict

-- The only function here that makes a craft call. Answers whether the call raised or is missing.
local function performCraft(family, resolved)
    -- The item lock is checked once more right beside the call, so no change above can craft with a
    -- locked item. The second answer says it stopped here.
    local ids = {}
    for _, entry in ipairs(type(resolved.reagents) == "table" and resolved.reagents or {}) do
        local id = type(entry) == "table" and entry.o ~= true and type(entry.k) == "string"
            and tonumber(entry.k:match("^i:(%d+)")) or nil
        if id ~= nil then ids[#ids + 1] = id end
    end
    for _, entry in ipairs(type(resolved.clientReagents) == "table" and resolved.clientReagents
        or {}) do
        ids[#ids + 1] = entry.id
        for _, other in ipairs(type(entry.alternatives) == "table" and entry.alternatives or {}) do
            ids[#ids + 1] = positiveInt(other)
        end
    end
    for _, id in ipairs(ids) do
        if BBB.Containers.playerHeldKey("i:" .. id)
            or (craftsFromBanks(family) and awayLocked(id, true)) then
            return false, true
        end
    end
    if family == "modern" then
        local ns = rawget(_G, "C_TradeSkillUI")
        if type(ns) ~= "table" or not callable(ns.CraftRecipe) then return true end
        local args = { resolved.spellId, resolved.casts, resolved.payload, nil, nil, resolved.concentrate }
        return not pcall(ns.CraftRecipe, unpack(args, 1, resolved.allocation and 6 or 2))
    end
    return not (callable(_G.DoTradeSkill)
        and pcall(_G.DoTradeSkill, resolved.index, resolved.casts))
end

local function commit(self, prepared)
    if type(prepared) ~= "table" then
        return commitRefusal(self, nil, "validation_failed")
    end

    -- The kill switch may have been turned since the button was armed.
    local row = self:CraftDescribe()
    if not row.available then
        local reason = "adapter_unsupported"
        if row.reason == "kill_switch_off" then reason = "adapter_disabled" end
        if row.reason == "frame_closed" then reason = "house_closed" end
        return commitRefusal(self, prepared, reason)
    end

    -- With a full receipt queue the task's craft could not be reported, so it does not start. A local
    -- craft writes no receipt.
    if prepared.lane ~= "local" and callable(self.WorkflowReceiptCapacity) then
        local ok, capacity = pcall(self.WorkflowReceiptCapacity, self)
        if ok and type(capacity) == "table" and capacity.full == true then
            return commitRefusal(self, prepared, "throttled")
        end
    end

    -- Closes a window past its deadline first; otherwise a client that reports no bag change would
    -- block every later craft.
    if pending ~= nil then self:CraftObserve() end
    if pending ~= nil then
        return commitRefusal(self, prepared, "throttled")
    end

    -- Everything is checked again inside the click. The limit is passed on, because `revalidate`
    -- works out the casts anew.
    local resolved, reason, diff
    if prepared.lane == "local" then
        resolved, reason, diff = revalidate(self, prepared.request)
    else
        resolved, reason, diff = revalidate(self, {
            taskUid = prepared.taskUid, taskRevision = prepared.taskRevision,
            castLimit = prepared.castLimit, allocation = prepared.allocation,
        })
    end
    if resolved == nil then return commitRefusal(self, prepared, reason, diff) end

    if resolved.planSequence ~= nil then
        receipt(self, "action_attempted", {
            planSequence = resolved.planSequence,
            deviceRef = resolved.deviceRef,
            taskUid = resolved.taskUid,
            taskRevision = resolved.taskRevision,
        })
    end

    -- Before the call, because the client reports a refusal after it.
    armRefusalChannel(self)
    ensureObserver()
    if callable(self.AddEventListener) then
        pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnCraftLogout")
    end

    local token = nil
    if callable(self.ArmWorkflowAction) then
        local ok, armed = pcall(self.ArmWorkflowAction, self, resolved.taskUid,
            resolved.call)
        if ok then token = armed end
    end

    -- Opened before the call, because the client may report completion inside it.
    batchSerial = batchSerial + 1
    -- Where the client names no cast time, the wait for the result stands for the first cast too.
    local castTime = castSeconds(resolved.spellId)
    local casting = castTime ~= nil and resolved.casts * castTime
        or (resolved.casts - 1) * perCastSeconds()
    pending = {
        serial = batchSerial,
        -- Read by `CraftCastIsPlanLane`.
        lane = resolved.lane, allocation = resolved.allocation,
        perCast = castTime or perCastSeconds(),
        bagRounds = 0,
        taskUid = resolved.taskUid,
        taskRevision = resolved.taskRevision,
        planSequence = resolved.planSequence,
        deviceRef = resolved.deviceRef,
        casts = resolved.casts,
        requestedQty = resolved.requestedQty,
        outputItemId = resolved.outputItemId,
        outputQtyPerCraft = resolved.outputQtyPerCraft,
        recipeName = resolved.recipeName,
        spellId = resolved.spellId,
        snapshot = resolved.snapshot,
        -- `stoppedLanded` compares these with the bags.
        reagents = resolved.reagents,
        completed = 0,
        failed = false,
        interrupted = false,
        startedAt = frameClock(),
        deadline = (frameClock() or 0) + casting + observeTimeout(),
    }

    local raised, locked = performCraft(resolved.writeFamily, resolved)

    local refused = refusalVerdict(self, token)
    if callable(self.DisarmWorkflowAction) then
        pcall(self.DisarmWorkflowAction, self, token)
    end
    if locked then
        pending = nil
        return commitRefusal(self, resolved, "player_locked", { condition = "9a" })
    end

    if refused ~= nil or raised then
        if pending ~= nil then pending.refused = refused or "client_refused" end
        -- `commitRefusal` sends the click's one `task_blocked`; do not send another here.
        if refused ~= nil then latch(self, refused) end
        self:CraftSettle()
        return commitRefusal(self, resolved, refused or "client_refused")
    end
    return {
        ok = true,
        taskUid = resolved.taskUid,
        casts = resolved.casts,
        call = resolved.call,
    }
end

-- Performs one batch. Call it only from a real `OnClick`; the next craft needs the next click.
function BBB:CraftCommit(prepared)
    return commit(self, prepared)
end

--- Binds a button's click to the craft. `context.onResult`, when given, receives the answer.
function BBB:CraftBindCommit(button, context)
    if type(button) ~= "table" or not callable(button.SetScript) then return false end
    if type(context) ~= "table" then return false end
    button:SetScript("OnClick", function()
        local answer = BBB:CraftCommit(context.prepared)
        if callable(context.onResult) then pcall(context.onResult, answer) end
        return answer
    end)
    return true
end

-- ── observe ─────────────────────────────────────────────────────────────────

--- Closes the window once its deadline has passed.
function BBB:CraftObserve()
    if pending == nil then return nil end
    local now = frameClock()
    if now ~= nil and pending.deadline ~= nil and now >= pending.deadline then
        local result = self:CraftSettle()
        return result
    end
    return "pending"
end

--- A /reload fires PLAYER_LOGOUT too. The crafts reported so far were made, and so was one whose goods came
--- before its report: unbooked, the next session would ask for them again. Must run before the saved data is
--- trimmed.
function BBB:OnCraftLogout()
    if pending == nil then return end
    -- Only a cast that began can be the unreported one: other goods may be an earlier batch's, still coming.
    if pending.castGUID ~= nil then
        local made, gained = materialCasts(pending), productGained(pending)
        if made ~= nil and gained ~= nil and made > pending.completed
            and gained >= made * (pending.outputQtyPerCraft or 1) then
            pending.completed = pending.completed + 1
        end
    end
    if pending.completed > 0 then self:CraftSettle() end
end

--- Whether a cast belongs to a batch of the plan lane, so CraftQueue.lua does not also count it
--- against the player's own row for the same recipe.
function BBB:CraftCastIsPlanLane(spellId, castGUID)
    local id = readableNumber(spellId)
    local named = castGUID ~= nil and not secret(castGUID)
    if id == nil and not named then return false end
    if named then
        for index = 1, #planCasts do
            if planCasts[index] == castGUID then return true end
        end
    elseif planCastUnnamed.at ~= nil and planCastUnnamed.at == frameClock()
        and planCastUnnamed.spell ~= nil and id == planCastUnnamed.spell then
        return true
    end
    if pending == nil or pending.lane ~= "plan" or windowLapsed() then return false end
    return pending.spellId == nil or id == nil or id == pending.spellId
end

-- ── The registry entry ──────────────────────────────────────────────────────
--
-- Registered on first use, because `RegisterActionAdapter` accepts a family only once a session.
local registered = {}

function BBB:CraftEnsureAdapter()
    return ActionKit.ensureFamily(self, FAMILY, function()
        return {
            family = FAMILY,
            -- Turning the crafting surface off must also turn off its craft call.
            enabled = function() return BBB.CRAFTING_ENABLED ~= false end,
            describe = function() return BBB:CraftDescribe() end,
            -- The craft is an ordinary call from our own OnClick, so there is no secure button to
            -- configure.
            arm = function() return true end,
            commit = function(prepared) return BBB:CraftCommit(prepared) end,
        }
    end, registered)
end

-- ── The confirm button on the crafting pane ─────────────────────────────────
local confirm = { button = nil, reason = nil, batch = nil, panel = nil, prepared = nil,
    spec = nil, seam = nil }

-- One record per place a local craft can start. A shared one would let a press on one tab craft
-- what the other last resolved.
local DEFAULT_LOCAL_LANE = "recipes"
local localConfirms = {}
local withdrawOpen

local function localRecord(lane)
    if type(lane) ~= "string" or lane == "" then lane = DEFAULT_LOCAL_LANE end
    local record = localConfirms[lane]
    if record == nil then
        record = { button = nil, reason = nil, panel = nil, prepared = nil, spec = nil,
            seam = nil }
        localConfirms[lane] = record
    end
    return record
end

-- Asks the button itself, because the confirm widget decides when Enable shows.
tryOffered = function()
    local function shows(record)
        local try = type(record.button) == "table" and record.button.tryMechanism or nil
        if type(try) ~= "table" or not callable(try.IsShown) then return false end
        local ok, shown = pcall(try.IsShown, try)
        return ok and shown == true
    end
    if shows(confirm) then return true end
    for _, record in pairs(localConfirms) do
        if shows(record) then return true end
    end
    return false
end

local function setReasonText(record, text)
    local region = record.reason
    if region == nil or not callable(region.SetUntrusted) then return false end
    local ok = pcall(region.SetUntrusted, region, text)
    return ok
end

-- The number the press will really make. Answers false where the lane has no line for it, as on the
-- Recipes tab.
local function setBatchText(record, text)
    local region = record.batch
    if region == nil or not callable(region.SetUntrusted) then return false end
    local ok = pcall(region.SetUntrusted, region, text)
    return ok
end

local function batchLine(casts)
    local n = positiveInt(casts)
    if n == nil then return nil end
    return BBB.FormatLabel("CRAFT_BATCH_SIZE", "This press makes %d.", n)
end

-- ── The difference a stop draws ─────────────────────────────────────────────
--
-- The fields UI/Confirm.lua's diff panel can label; any other stop shows its sentence alone.
local DIFF_FIELD_FOR = {
    revision = { key = "planFreshness", kind = "count" },
}
local REAGENT_FIELD = { key = "qty", kind = "count" }

local function stopDiff(word, diff)
    local fields = {}
    if type(diff) == "table" then
        local field = diff.field
        local shape = DIFF_FIELD_FOR[field]
        if shape == nil and type(field) == "string" and field:match("^i:%d+") then
            shape = REAGENT_FIELD
        end
        if shape ~= nil and diff.was ~= nil and diff.now ~= nil and diff.was ~= diff.now then
            fields[1] = { key = shape.key, kind = shape.kind, was = diff.was, now = diff.now }
        end
    end
    return { reason = word, fields = fields }
end

-- ── The commit seam ─────────────────────────────────────────────────────────
--
-- The confirm widget owns its button's OnClick, so the craft is bound to a hidden button whose
-- handler runs inside the player's click.
local function pressSeam(record)
    local seam = record.seam
    if seam == nil then
        if not callable(UI.Button) or type(record.panel) ~= "table" then return nil end
        local ok, made = pcall(UI.Button, record.panel, { width = 1, height = 1 })
        if not ok or type(made) ~= "table" then return nil end
        if callable(made.EnableMouse) then pcall(made.EnableMouse, made, false) end
        if callable(made.Hide) then pcall(made.Hide, made) end
        record.seam = made
        seam = made
    end
    local answer = nil
    local bound = BBB:CraftBindCommit(seam, {
        prepared = record.prepared,
        onResult = function(result) answer = result end,
    })
    if not bound or not callable(seam.GetScript) then return nil end
    local handler = seam:GetScript("OnClick")
    if not callable(handler) then return nil end
    handler(seam, "LeftButton")
    return answer
end

local function pressWaits(record)
    local press = record.button
    if press == nil or not callable(press.Phase) then return false end
    local ok, phase = pcall(press.Phase, press)
    return ok and (phase == "pending" or phase == "blizzard_confirm")
end

-- Settles the press on the result of the batch its own click opened, so a long batch does not end
-- as "unknown". Answers whether it settled.
local function settleFollowed(record)
    local press, serial = record.button, record.serial
    if serial == nil or not pressWaits(record) or not callable(press.Settle) then return false end
    if pending ~= nil and pending.serial == serial then BBB:CraftObserve() end
    if pending ~= nil and pending.serial == serial then return false end
    record.serial = nil
    local kept = batchOutcomes[serial]
    local result = kept and kept.result or "unknown"
    local code = kept and kept.reasonCode or nil
    if result == "failed" then setReasonText(record, BBB:CraftRefusalText(code)) end
    pcall(press.Settle, press, result, code)
    local hooks = record.hooks
    if hooks ~= nil and callable(hooks.settled) then pcall(hooks.settled, result, code) end
    return true
end

-- The Crafting section settles its own presses in a repaint, which also says why the craft ended.
followStopped = function()
    local section, placed = pressWaits(confirm), {}
    for _, record in pairs(localConfirms) do
        if pressWaits(record) then
            if record.hooks == nil then section = true else placed[#placed + 1] = record end
        end
    end
    for _, record in ipairs(placed) do
        local changed = record.hooks.changed
        if settleFollowed(record) and callable(changed) then pcall(changed) end
    end
    if section and callable(BBB.RefreshCraftingSection) then pcall(BBB.RefreshCraftingSection, BBB) end
end

-- Whether the press has only just taken the place of the one that opens the window. A swap that
-- cannot be timed counts as recent.
local function swapSettling(record)
    local at, now = record.swapAt, frameClock()
    if at == nil then return false end
    if at == false or now == nil then return true end
    return now - at < (tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0)
end

-- What the click would craft, as one value. The widget lets the press act only once this has stood
-- unchanged on screen.
local function pressFigures(record, ctx)
    local request = record.hooks ~= nil and type(ctx) == "table" and ctx.request or nil
    if type(request) ~= "table" then return nil end
    return table.concat({ tostring(request.key), tostring(request.qty), tostring(request.castLimit),
        tostring(request.profession), tostring(request.allocation) }, "|")
end

local function followWatching(record)
    if record.serial == nil then return false end
    if pending ~= nil and pending.serial == record.serial and not windowLapsed() then
        return true
    end
    return settleFollowed(record)
end

-- The surface's last word inside the click, before anything is queued or made. False or an error
-- stops the press.
local function hooksHold(record)
    local hooks = record.hooks
    if hooks == nil or not callable(hooks.check) then return true end
    local ok, holds = pcall(hooks.check)
    return ok and holds ~= false
end

-- `refused_by_client` makes the widget rebuild the press as the guided row. Any other refusal is
-- shown on the reason line first.
local function performFor(record)
    local hooks = record.hooks
    if hooks ~= nil and callable(hooks.before) then pcall(hooks.before) end
    record.serial = nil
    local opened = batchSerial
    local result = pressSeam(record)
    if type(result) ~= "table" then return false, "no_perform" end
    if result.ok then
        if batchSerial > opened and (hooks ~= nil or BBB.FIRST_OPEN == true) then
            record.serial = batchSerial
        end
        if hooks ~= nil and batchSerial > opened and callable(hooks.after) then
            pcall(hooks.after, batchSerial, record.prepared)
        end
        setReasonText(record, nil)
        return true
    end
    local word = type(result.refusal) == "table" and result.refusal.reason or nil
    local diff = type(result.refusal) == "table" and result.refusal.diff or nil
    setReasonText(record, BBB:CraftStopText(word, diff))
    if word == "action_blocked" or word == "action_forbidden" then
        return false, "refused_by_client"
    end
    return false, word or "client_error"
end

-- "attempted" and "blocked" are already handled inside the click.
local function outcomeFor(record)
    return function(_ctx, result, code)
        if result == "attempted" or result == "blocked" then return end
        if result == "failed" then
            local text = BBB:CraftRefusalText(code)
            if text ~= nil then setReasonText(record, text) end
            return
        end
        setReasonText(record, nil)
    end
end

local remountConfirm

local function buildPress(record, panel, spec)
    local mechanism = "insecure-call"
    if callable(UI.ConfirmMechanism) then
        local ok, answer = pcall(UI.ConfirmMechanism, FAMILY)
        if ok and type(answer) == "string" then mechanism = answer end
    end
    local ok, button = pcall(UI.ConfirmButton, panel, {
        family = FAMILY,
        mechanism = mechanism,
        caption = spec.captionKey == nil and "CRAFT_NEXT" or nil,
        key = spec.captionKey, fallback = spec.captionFallback,
        width = spec.width or 150,
        point = spec.point,
        -- Required: where the player must craft in the game's own window, the widget refuses to
        -- build without a guided fallback.
        guided = { instructionId = "GENERIC" },
        -- The click reads everything again, and the section has no refresh to send an old press to.
        freshnessFromRevalidate = true,
        -- Only reads what the client already holds. Opening a window or walking a list must happen
        -- before the click.
        revalidate = function(ctx)
            local request = ctx and ctx.request or {}
            local resolved, reason, diff = revalidate(BBB, request)
            if resolved ~= nil and not hooksHold(record) then
                resolved, reason, diff = nil, "revalidation_diff", nil
            end
            if resolved ~= nil then
                record.prepared = resolved
                return true
            end
            setReasonText(record, BBB:CraftStopText(reason, diff))
            -- A refusal is reported only at the click. A local request has no task, so nothing is
            -- sent for it.
            blockedReceipt(BBB, request, reason)
            return false, stopDiff(reason, diff)
        end,
        perform = function() return performFor(record) end,
        outcome = outcomeFor(record),
        stillWatching = function() return followWatching(record) end,
        -- Drawn as not ready while it settles, so a second click does not land on it.
        drawSettle = function() return record.hooks ~= nil or swapSettling(record) end,
        figuresOf = function(ctx) return pressFigures(record, ctx) end,
        -- Called for the player's Enable, which lifts the latch, and for a refusal by the client,
        -- which does not.
        onMechanismChanged = function(_, moved)
            if moved ~= nil and moved ~= "player-executes" then BBB:CraftClearLatch() end
            remountConfirm(record)
        end,
    })
    if not ok or button == nil then return nil end
    return button
end

local function mountConfirm(record, panel, spec)
    if type(panel) ~= "table" then return false end
    if record.button ~= nil and record.panel == panel then return true end
    if not callable(UI.ConfirmButton) or not callable(UI.Label) then return false end
    record.panel, record.spec = panel, spec
    local button = buildPress(record, panel, spec)
    if button == nil then
        record.panel = nil
        return false
    end
    record.button = button
    panel[spec.buttonKey] = button
    local okReason, region = pcall(UI.Label, panel, {
        font = "small", color = "text.low", wrap = true,
        point = { "BOTTOMRIGHT", button, "BOTTOMLEFT", -8, 0 },
    })
    if okReason and region ~= nil then
        record.reason = region
        panel[spec.reasonKey] = region
    end
    -- Only the queue has a line for the batch size.
    if spec.batchKey ~= nil then
        local okBatch, batch = pcall(UI.Label, panel, {
            font = "small", color = "text.mid",
            point = { "BOTTOMRIGHT", button, "TOPRIGHT", 0, 4 },
        })
        if okBatch and batch ~= nil then
            record.batch = batch
            panel[spec.batchKey] = batch
        end
    end
    return true
end

-- A rebuilt press is a new frame, so the lines beside it need new anchors.
local function reanchor(region, point, press, relative, x, y)
    if region == nil or not callable(region.ClearAllPoints)
        or not callable(region.SetPoint) then
        return
    end
    pcall(region.ClearAllPoints, region)
    pcall(region.SetPoint, region, point, press, relative, x, y)
end

-- The widget reads its mechanism only when it is built, so a change of mechanism needs a new press
-- in the old one's place.
remountConfirm = function(record)
    local old, panel, spec = record.button, record.panel, record.spec
    if old == nil or type(panel) ~= "table" or type(spec) ~= "table" then return false end
    local fresh = buildPress(record, panel, spec)
    if fresh == nil then return false end
    local bar = nil
    if callable(old.ActionBar) then
        local ok, held = pcall(old.ActionBar, old)
        if ok and type(held) == "table" then bar = held end
    end
    if callable(old.Disarm) then pcall(old.Disarm, old) end
    if callable(old.Hide) then pcall(old.Hide, old) end
    record.button, record.prepared = fresh, nil
    panel[spec.buttonKey] = fresh
    reanchor(record.reason, "BOTTOMRIGHT", fresh, "BOTTOMLEFT", -8, 0)
    reanchor(record.batch, "BOTTOMRIGHT", fresh, "TOPRIGHT", 0, 4)
    local hooks = record.hooks
    if hooks ~= nil and callable(hooks.place) then
        if bar ~= nil and callable(fresh.AttachActionBar) then pcall(fresh.AttachActionBar, fresh, bar) end
        if not record.openShown then pcall(hooks.place, fresh) end
    elseif bar ~= nil and callable(bar.SetPrimary) then
        local slot = type(bar.slots) == "table" and bar.slots.primary or nil
        if slot ~= nil and callable(fresh.SetParent) then
            pcall(fresh.SetParent, fresh, slot)
        end
        if callable(bar.SetPrimaryFamily) then pcall(bar.SetPrimaryFamily, bar, { fresh }) end
        pcall(bar.SetPrimary, bar, fresh)
    end
    if callable(BBB.RefreshCraftingSection) then pcall(BBB.RefreshCraftingSection, BBB) end
    return true
end

function BBB:CraftMountConfirm(panel)
    return mountConfirm(confirm, panel, {
        point = { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", -8, 8 },
        buttonKey = "craftNext", reasonKey = "craftReason", batchKey = "craftBatch",
    })
end

--- `lane` is "queue" or the Recipes tab by default. The caller gives `point`, because its pane
--- already has a button in the default corner.
function BBB:CraftMountLocalConfirm(panel, point, lane)
    if type(panel) ~= "table" then return false end
    local recipes = lane ~= "queue"
    return mountConfirm(localRecord(lane), panel, {
        width = 120,
        point = point or { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", -8, 8 },
        buttonKey = "craftLocal", reasonKey = "craftLocalReason",
        batchKey = lane == "queue" and "craftBatch" or nil,
        -- The locale scanner does not read option fields, so the fallback goes through a `label`
        -- call.
        captionKey = recipes and "CRAFT_PRESS_CRAFT" or nil,
        captionFallback = recipes and label("CRAFT_PRESS_CRAFT", "Craft") or nil,
    })
end

--- Prepares the press for the row on screen; it never clicks.
function BBB:CraftArmConfirm(row)
    if confirm.button == nil then return false end
    if type(row) ~= "table" or type(row.taskUid) ~= "string" then
        return self:CraftDisarmConfirm()
    end
    confirm.prepared = nil
    -- The row's limit goes to both the batch line and the press, so they state one number.
    local limit = positiveInt(row.casts)
    local ok, reason, resolved, diff = self:CraftTaskCanRun({ taskUid = row.taskUid,
        taskRevision = row.revision, castLimit = limit, allocation = row.allocation and row.allocation.token })
    setReasonText(confirm, not ok and self:CraftStopText(reason, diff) or nil)
    setBatchText(confirm, ok and resolved and batchLine(resolved.casts) or nil)
    if not callable(confirm.button.SetContext) then return false end
    local armed = pcall(confirm.button.SetContext, confirm.button, {
        taskUid = row.taskUid,
        request = { taskUid = row.taskUid, taskRevision = row.revision,
            castLimit = limit, allocation = row.allocation and row.allocation.token },
    })
    return armed and true or false
end

--- Answers whether the press was armed, then the check's refusal word and diff, so the surface can
--- offer the window it waits on. No `taskUid`: the widget allows one armed press per task.
function BBB:CraftArmLocalConfirm(request, lane)
    local record = localRecord(lane)
    if record.button == nil then return false end
    if type(request) ~= "table" then return self:CraftDisarmLocalConfirm(lane) end
    record.prepared = nil
    local ok, reason, resolved, diff = self:CraftLocalCanRun(request)
    setReasonText(record, not ok and self:CraftStopText(reason, diff) or nil)
    setBatchText(record, ok and resolved and batchLine(resolved.casts) or nil)
    -- A check that already fails is said on the reason line and the press stays unarmed. The guided
    -- row is armed anyway: it has no click and follows the player's own craft.
    local guided = false
    if callable(record.button.Mechanism) then
        local okMechanism, mechanism = pcall(record.button.Mechanism, record.button)
        guided = okMechanism and mechanism == "player-executes"
    end
    if not ok and not guided then
        if callable(record.button.Disarm) then pcall(record.button.Disarm, record.button) end
        return false, reason, diff
    end
    -- The button that opens the window stays while the guided row still waits for that window;
    -- hiding and showing it at every paint would lose a click held down. Never over another
    -- player's book.
    local waits = reason == "house_closed" and record.openName == request.profession
        and not (type(diff) == "table" and diff.field == "foreign")
    if not waits then withdrawOpen(record) end
    if not callable(record.button.SetContext) then return false end
    local armed = pcall(record.button.SetContext, record.button, {
        request = asLocal(request),
        shownAt = swapSettling(record) and record.swapAt or nil,
    })
    return armed and true or false, reason, diff
end

--- So a press over a cleared pane cannot craft a row the player no longer sees.
function BBB:CraftDisarmLocalConfirm(lane)
    local record = localRecord(lane)
    record.prepared = nil
    setReasonText(record, nil)
    setBatchText(record, nil)
    withdrawOpen(record)
    if record.button == nil or not callable(record.button.Disarm) then
        return false
    end
    pcall(record.button.Disarm, record.button)
    return true
end

function BBB:CraftLocalConfirmButton(lane) return localRecord(lane).button end

--- After the press moved on screen it takes no click until it has stood in its new place for the
--- settle time. Answers whether it was held.
function BBB:CraftLocalPressMoved(lane)
    local press = localRecord(lane).button
    if press == nil or not callable(press.Dwell) then return false end
    local ok, held = pcall(press.Dwell, press)
    return ok and held == true
end

--- All optional: `check()` may stop the click; `before()` runs ahead of the craft; `after(serial,
--- prepared)` once the batch opened; `settled(result, code)` once it ended; `place(press)`
--- positions the press; `changed()` repaints when the button that opens the window changed or the
--- game stopped the craft.
function BBB:CraftLocalPressHooks(lane, hooks)
    localRecord(lane).hooks = type(hooks) == "table" and hooks or nil
    return true
end

--- Answers whether the press settled.
function BBB:CraftSettleLocalPress(lane)
    return settleFollowed(localRecord(lane))
end

-- ── The press that opens a profession's window ──────────────────────────────
--
-- Retail and WoW Forever only: it takes the craft press's place while only the window is missing.

local function showInPlace(record, press)
    local hooks = record.hooks
    if hooks ~= nil and callable(hooks.place) then
        pcall(hooks.place, press)
        return
    end
    local bar = record.bar
    if bar == nil or not callable(bar.SetPrimary) or bar:Primary() == press then return end
    if press ~= nil and callable(press.SetParent) and type(bar.slots) == "table" then
        pcall(press.SetParent, press, bar.slots.primary)
    end
    pcall(bar.SetPrimary, bar, press)
end

local function openMoved()
    if callable(BBB.RefreshCraftingSection) then pcall(BBB.RefreshCraftingSection, BBB) end
end

local function openPress(record)
    if record.open ~= nil then return record.open end
    if not callable(BBB.ProfessionOpenPress) then return nil end
    local craft, hooks = record.button, record.hooks
    local bar = record.bar
    if bar == nil and craft ~= nil and callable(craft.ActionBar) then
        local ok, held = pcall(craft.ActionBar, craft)
        if ok and type(held) == "table" then bar = held end
    end
    local parent = craft ~= nil and callable(craft.GetParent) and craft:GetParent() or nil
    -- A press that its surface places needs no action bar of its own.
    local placed = hooks ~= nil and callable(hooks.place) and parent ~= nil
    if type(bar) ~= "table" or type(bar.slots) ~= "table" then
        if not placed then return nil end
        bar = nil
    end
    local changed = openMoved
    if hooks ~= nil then changed = hooks.changed end
    local ok, press = pcall(BBB.ProfessionOpenPress, BBB, parent or bar.slots.primary,
        { width = (record.spec and record.spec.width) or 120, changed = changed })
    if not ok or type(press) ~= "table" then return nil end
    record.open, record.bar = press, bar
    -- Both presses share one slot, so it holds one width.
    if bar ~= nil and callable(bar.Primary) and bar:Primary() == craft
        and callable(bar.SetPrimaryFamily) then
        pcall(bar.SetPrimaryFamily, bar, { craft, press })
    end
    return press
end

withdrawOpen = function(record)
    if record.open == nil or not record.openShown then return false end
    record.openShown, record.openName = false, nil
    pcall(record.open.Withdraw, record.open)
    -- The craft press now stands where the player just clicked, so it takes no click until the
    -- settle time has passed.
    record.swapAt = frameClock() or false
    showInPlace(record, record.button)
    return true
end

--- Hidden until it is offered; nil on a build without it.
function BBB:CraftOpenPress(lane)
    return openPress(localRecord(lane))
end

--- Ask only when the craft waits on this window alone (`house_closed`). Answers whether the button
--- stands, and whether its last click opened no window.
function BBB:CraftOfferOpen(lane, name, lineId)
    local record = localRecord(lane)
    local press = type(name) == "string" and name ~= "" and openPress(record) or nil
    if press == nil then return false, false end
    local ok, stands, missed = pcall(press.Offer, press, name, positiveInt(lineId))
    if not ok or stands ~= true then
        withdrawOpen(record)
        return false, false
    end
    local bar = record.bar
    if record.openName ~= name or (bar ~= nil and bar:Primary() ~= press) then
        record.openName, record.openShown = name, true
        if bar ~= nil and callable(bar.SetPrimaryFamily) then
            pcall(bar.SetPrimaryFamily, bar, { record.button, press })
        end
        showInPlace(record, press)
    end
    -- The button itself says what is missing.
    setReasonText(record, nil)
    return true, missed == true
end

function BBB:CraftOpenButton(lane) return localRecord(lane).open end

-- ── The stop of a batch at its step's end ───────────────────────────────────
--
-- Only a batch that one of our own presses opened is stopped, never one the player started in the
-- game's window. After the game refuses a stop, none is tried again this session.

local stopRefused = false

local function stopCall()
    local ns = rawget(_G, "C_TradeSkillUI")
    if type(ns) == "table" and callable(ns.StopRecipeRepeat) then
        return ns.StopRecipeRepeat, "C_TradeSkillUI.StopRecipeRepeat"
    end
    return nil, nil
end

function BBB:CraftCanStopBatch()
    return not stopRefused and stopCall() ~= nil
end

--- Answers true, or false with `no_batch`, `adapter_unsupported` or `client_refused`.
function BBB:CraftStopBatch(serial, spellId)
    if pending == nil or serial == nil or pending.serial ~= serial or windowLapsed() then
        return false, "no_batch"
    end
    if spellId ~= nil and pending.spellId ~= spellId then return false, "no_batch" end
    local followed = false
    for _, record in pairs(localConfirms) do
        if record.hooks ~= nil and record.serial == serial then followed = true end
    end
    if not followed then return false, "no_batch" end
    local stop, name = stopCall()
    if stop == nil or stopRefused then return false, "adapter_unsupported" end
    local token = ActionKit.armCall(self, nil, name)
    local ok = pcall(stop)
    local refused = refusalVerdict(self, token)
    if callable(self.DisarmWorkflowAction) then pcall(self.DisarmWorkflowAction, self, token) end
    if not ok or refused ~= nil then
        stopRefused = true
        return false, "client_refused"
    end
    return true
end

--- So a press over a cleared pane cannot craft a row the player no longer sees.
function BBB:CraftDisarmConfirm()
    confirm.prepared = nil
    setReasonText(confirm, nil)
    setBatchText(confirm, nil)
    if confirm.button == nil or not callable(confirm.button.Disarm) then return false end
    pcall(confirm.button.Disarm, confirm.button)
    return true
end

function BBB:CraftConfirmButton() return confirm.button end

-- ── The slash readout (`/bbb craft`, `/bbb craft reset`) ────────────────────

-- The words accepted after `/bbb craft`, read by Core.lua.
BBB.CRAFT_SLASH_WORDS = {
    [""] = true,
    reset = true,
}

local LADDER_FAMILY = {
    read = {
        modern = function()
            return label("CMD_CRAFT_READS_MODERN", "Recipes are read from the Professions window.")
        end,
        legacy = function()
            return label("CMD_CRAFT_READS_LEGACY", "Recipes are read from the trade skill window.")
        end,
        craft = function()
            return label("CMD_CRAFT_READS_CRAFT", "Recipes are read from the enchanting window.")
        end,
    },
    write = {
        modern = function()
            return label("CMD_CRAFT_WRITES_MODERN",
                "Crafts are made through the Professions window.")
        end,
        legacy = function()
            return label("CMD_CRAFT_WRITES_LEGACY",
                "Crafts are made through the trade skill window.")
        end,
        craft = function()
            return label("CMD_CRAFT_WRITES_CRAFT", "Crafts are made through the enchanting window.")
        end,
    },
}

-- Nil for a shut window, the latch or a missing craft call, since each has a line of its own.
local function ladderStateWord(state)
    local level = type(state) == "table" and state.level or "declared"
    if level == "disabled" then
        if state.reason ~= "kill_switch_off" then return nil end
        return label("CMD_CRAFT_STATE_OFF", "Crafting from your list is switched off.")
    elseif level == "degraded" then
        return label("CMD_CRAFT_STATE_GUIDED",
            "Crafting from your list is off for this session. Craft in the profession"
                .. " window.")
    end
    return label("CMD_CRAFT_STATE_ON", "Crafting from your list is on.")
end

-- Prints the status, or lifts the latch; it never crafts.
function BBB:CraftSlashCommand(arg)
    if not callable(self.Print) then return false end
    if arg == "reset" then
        local standing = self:CraftClearLatch()
        if standing then
            -- Brings back the player's Enable button.
            if callable(UI.ForgetMechanismRefusal) then pcall(UI.ForgetMechanismRefusal, FAMILY) end
            if callable(UI.RepaintOpenSection) then pcall(UI.RepaintOpenSection) end
            self:Print(label("CRAFT_LATCH_CLEARED",
                "Crafting is allowed again; the game had refused a craft call"
                .. " this session."))
        else
            self:Print(label("CMD_CRAFT_LATCH_NONE",
                "Nothing to reset: the game has not refused a craft this session."))
        end
        return true
    end
    if arg ~= "" then return false end

    -- `ShowUIWindow` exists even when the window is switched off, and then answers false.
    if callable(self.ShowUIWindow) and callable(UI.WindowFrame) then
        local ok, shown = pcall(self.ShowUIWindow, self)
        if ok and shown then
            local win = UI.WindowFrame()
            if type(win) == "table" and callable(win.Select) then
                pcall(win.Select, win, BBB.CRAFTING_SECTION or "crafting")
            end
            return true
        end
    end

    local read = "none"
    if callable(self.CraftReadFamily) then
        local okRead, family = pcall(self.CraftReadFamily, self)
        if okRead and type(family) == "string" then read = family end
    end
    local write = self:CraftWriteFamily() or "none"
    local line = LADDER_FAMILY.read[read]
    if line ~= nil then self:Print(line()) end
    line = LADDER_FAMILY.write[write]
    if line ~= nil then self:Print(line()) end

    local open = openProfession()
    if open == nil then
        self:Print(label("CRAFT_PROFESSION_NOT_OPEN", "Open a profession window first."))
    end
    if write == "none" or write == "craft" then
        self:Print(label("CRAFT_UNSUPPORTED_CLIENT",
            "this version of WoW has no crafting call the addon can make; craft it in the"
            .. " profession window."))
    end

    -- The player's own rows and the plan's, else the plan's alone.
    local rows = nil
    if callable(self.CraftQueueViewRows) then
        local ok, all = pcall(self.CraftQueueViewRows, self)
        if ok and type(all) == "table" then rows = all end
    end
    if rows == nil and callable(self.CraftQueueRows) then rows = self:CraftQueueRows() end
    if callable(self.CraftFooterText) and callable(self.CraftQueueCounts) then
        self:Print(self:CraftFooterText(self:CraftQueueCounts(rows)))
    end

    -- Refreshed first, because the registry holds only the last description.
    if callable(self.DescribeAction) then pcall(self.DescribeAction, self, FAMILY) end
    local state = nil
    if callable(self.ActionState) then
        local okState, answer = pcall(self.ActionState, self, FAMILY)
        if okState and type(answer) == "table" then state = answer end
    end
    local stateLine = ladderStateWord(state)
    if stateLine ~= nil then self:Print(stateLine) end
    -- Nothing depends on this, so it is said only here.
    if callable(self.ActionEvidence) then
        local okVerdict, verdict = pcall(self.ActionEvidence, self, FAMILY)
        if okVerdict and verdict == "unverified_client" then
            self:Print(label("CRAFT_STATE_NOT_VERIFIED",
                "Crafting is not confirmed on this version of WoW yet."))
        end
    end
    -- Printed only where the window did not open, so there is no Enable button to name.
    if latched then
        self:Print(label("CRAFT_BLOCKED_LATCHED_RELOAD",
            "the game refused a craft call this session; craft it in the profession"
                .. " window, or type /bbb craft reset to let the addon try again."))
    end
    return true
end

if type(BBB.Containers) == "table" and callable(BBB.Containers.onLockChange) then
    BBB.Containers.onLockChange(function() awayMemo.ids = nil end)
end
