-- Warehouse.lua — the warehouse menu's own half: the player's rules about what lives in
-- the bags and what in the bank, the moves those rules want now, the Rules tab that edits
-- them, and the one press that works through a move list. MoveAdapter.lua performs each
-- move; Logistics.lua hosts the section and its Moves tab.
-- One governing rule per item (a character's own before an account-wide one), so a move
-- list is one-way; an in-game rule beats the plan's move for the same item. Rules live in
-- `db.profile.warehouse`, player-authored: a write past `BBB.WAREHOUSE_MAX_RULES` is
-- refused, never evicted. Prices (quote tier only, Rules tab) never feed the solver.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION: this file loads before the locale table exists, so every
-- sentence below resolves at CALL time.
local label = BBB.LocaleLabel
-- ── The vocabulary ──────────────────────────────────────────────────────────
-- keep_bags N: bags above N go to the bank; stock_bags N: bags filled to N from the bank;
-- exact_bags N: both; all_bank / all_bags: everything one way. Pulls leave `bankKeep`.
-- ── The vocabulary ──────────────────────────────────────────────────────────

local POLICIES = { "keep_bags", "stock_bags", "exact_bags", "all_bank", "all_bags" }
BBB.WAREHOUSE_POLICIES = POLICIES

local POLICY_SET = {}
for _, policy in ipairs(POLICIES) do POLICY_SET[policy] = true end

-- Which policies read a count, and which leave a floor in the bank.
local POLICY_COUNTED = { keep_bags = true, stock_bags = true, exact_bags = true }
local POLICY_PULLS = { stock_bags = true, exact_bags = true, all_bags = true }

-- The largest count a rule may name. Well above any stack a player carries, and a
-- bound the store's budget measurement already allows for (six digits).
local MAX_KEEP = 999999
-- The longest character key a rule may carry: Collectors.lua's own keys are
-- `<region>/<realm>/<name>`, and anything longer came from somewhere else.
local MAX_CHAR_BYTES = 128
local MAX_ITEM_ID = 9999999

-- The two places a rule moves between. The character bank on every client; the
-- reagent and warband banks are not rule endpoints in this build.
local BAGS, BANK = "bags", "bank"

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function ask(self, name, ...)
    local fn = self[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, self, ...)
    if not ok then return nil end
    return a, b, c
end

local function wholeNumber(value, low, high)
    local n = tonumber(value)
    if not n or n ~= n or n ~= math.floor(n) then return nil end
    if n < low or n > high then return nil end
    return n
end

-- This character's key for a "this character only" rule: Collectors.lua's key where the
-- client names its upload region, else realm and name, since a rule is a local preference
-- that must work with no upload lane at all. Retail and WoW Forever build it from the known
-- realm (IdentityRepair.lua), so a recalled realm keys a rule as a first-hand one does and
-- a client that knows none names no character rather than a placeholder.
local function characterKey(self)
    local known = callable(self.KnownCharacterKey)
    local key = ask(self, known and "KnownCharacterKey" or "GetCharacterKey")
    if type(key) == "string" and key ~= "" and #key <= MAX_CHAR_BYTES then return key end
    local name = ask(self, "GetPlayerName")
    local realm = ask(self, known and "GetKnownRealmName" or "GetRealmName")
    if type(name) ~= "string" or name == "" then return nil end
    if known and (type(realm) ~= "string" or realm == "") then return nil end
    key = "local/" .. (type(realm) == "string" and realm or "?") .. "/" .. name
    if #key > MAX_CHAR_BYTES then return nil end
    return key
end

-- The item's name, or nil while the client has not cached it.
local function itemName(itemId)
    local ns = _G.C_Item
    local getter = (type(ns) == "table" and callable(ns.GetItemInfo) and ns.GetItemInfo)
        or (callable(_G.GetItemInfo) and _G.GetItemInfo) or nil
    if getter == nil then return nil end
    local ok, name = pcall(getter, itemId)
    if ok and type(name) == "string" and name ~= "" then return name end
    return nil
end

local function itemTitle(itemId)
    return itemName(itemId) or BBB.FormatLabel("WAREHOUSE_ITEM_FALLBACK", "Item %d", itemId)
end

-- ── The store ───────────────────────────────────────────────────────────────

-- The section, READ ONLY: absent is the ordinary state and answers nil.
local function storeRead(self)
    if not callable(self.ProfileTable) then return nil end
    local ok, section = pcall(self.ProfileTable, self, "warehouse")
    if not ok or type(section) ~= "table" then return nil end
    if type(section.rules) ~= "table" then return nil end
    return section
end

-- Whether there is a store and it cannot be read: what it says is then not known, which is not "no
-- rules".
local function storeUnread(self)
    if storeRead(self) ~= nil then return false end
    local ok, raw = pcall(function() return self.db.profile.warehouse end)
    return not ok or raw ~= nil
end

-- Create on the first write, in one place, under pcall (`db.profile` can raise; Bridge.lua's
-- `ProfileTable`). An unreadable section is refused, never replaced: it is the player's.
local function storeWrite(self)
    local section = storeRead(self)
    if section ~= nil then return section end
    local existing = callable(self.ProfileTable) and select(2, pcall(self.ProfileTable, self,
        "warehouse")) or nil
    if type(existing) == "table" then return nil end
    local db = self.db
    if type(db) ~= "table" then return nil end
    local ok = pcall(function() db.profile.warehouse = { v = 1, seq = 0, rules = {} } end)
    if not ok then return nil end
    return storeRead(self)
end

-- One stored rule, read defensively into a fresh table, or nil for an entry this build
-- cannot read at all. `readable = false` marks a rule of a kind this build does not
-- match (a later selector) — it is kept and listed, never matched.
local function readRule(raw)
    if type(raw) ~= "table" then return nil end
    local id = wholeNumber(raw.id, 1, 2 ^ 31)
    if id == nil then return nil end
    local rule = {
        id = id,
        on = raw.on ~= false,
        k = raw.k,
        item = wholeNumber(raw.item, 1, MAX_ITEM_ID),
        pol = POLICY_SET[raw.pol] and raw.pol or nil,
        n = wholeNumber(raw.n, 0, MAX_KEEP) or 0,
        bankKeep = wholeNumber(raw.bankKeep, 0, MAX_KEEP) or 0,
        char = (type(raw.char) == "string" and raw.char ~= "" and #raw.char <= MAX_CHAR_BYTES)
            and raw.char or nil,
    }
    rule.readable = rule.k == "i" and rule.item ~= nil and rule.pol ~= nil
    return rule
end

local REFUSAL_TEXT = {
    store = function()
        return label("WAREHOUSE_REFUSE_STORE",
            "Your warehouse rules could not be read, so nothing was changed. Type"
                .. " /reload, then try again.")
    end,
    full = function()
        return BBB.FormatLabel("WAREHOUSE_REFUSE_FULL",
            "You have %d rules, the most the warehouse keeps. Remove one to add another.",
            math.floor(BBB.StoredBound(BBB.WAREHOUSE_MAX_RULES, 100)))
    end,
    item = function()
        return label("WAREHOUSE_REFUSE_ITEM", "Choose an item first.")
    end,
    policy = function()
        return label("WAREHOUSE_REFUSE_POLICY", "Choose what the rule does with the item.")
    end,
    count = function()
        return BBB.FormatLabel("WAREHOUSE_REFUSE_COUNT", "Enter a number from 0 to %d.",
            MAX_KEEP)
    end,
    duplicate = function()
        return label("WAREHOUSE_REFUSE_DUPLICATE",
            "You already have a rule for that item; it is selected so you can change it.")
    end,
    missing = function()
        return label("WAREHOUSE_REFUSE_MISSING", "That rule is not there any more.")
    end,
    character = function()
        return label("WAREHOUSE_REFUSE_CHARACTER",
            "This character cannot be named yet, so the rule cannot be limited to it.")
    end,
}

local function refuse(code, extra)
    local text = REFUSAL_TEXT[code]
    return nil, code, text and text() or nil, extra
end

-- Whether a rule is one this character follows.
local function appliesHere(rule, mine)
    return rule.char == nil or (mine ~= nil and rule.char == mine)
end

--- The rules, in the player's order, as fresh tables. Each carries `scope`
--- ("account" or "character"), `here` (whether this character follows it) and
--- `readable` (whether this build can match it).
function BBB:WarehouseRules()
    local out = {}
    local section = storeRead(self)
    if section == nil then return out end
    local mine = characterKey(self)
    for _, raw in ipairs(section.rules) do
        local rule = readRule(raw)
        if rule ~= nil then
            rule.scope = rule.char and "character" or "account"
            rule.here = appliesHere(rule, mine)
            out[#out + 1] = rule
        end
    end
    return out
end

--- One rule by id, or nil.
function BBB:WarehouseRule(id)
    for _, rule in ipairs(self:WarehouseRules()) do
        if rule.id == id then return rule end
    end
    return nil
end

-- The rule governing each item on this character: switched on, readable, followed
-- here, and a character's own rule before an account-wide one; the player's order
-- breaks a tie. ONE rule per item, which is what keeps a move list one-way.
local function governing(self)
    local byItem = {}
    for _, rule in ipairs(self:WarehouseRules()) do
        if rule.on and rule.readable and rule.here then
            local held = byItem[rule.item]
            if held == nil or (held.char == nil and rule.char ~= nil) then
                byItem[rule.item] = rule
            end
        end
    end
    return byItem
end

--- The rule this character follows for `itemId`, or nil.
function BBB:WarehouseRuleFor(itemId)
    local id = tonumber(itemId)
    if id == nil then return nil end
    return governing(self)[id]
end

--- How many units of each item this character's rules keep in its bags, as a fresh map
--- (math.huge where a rule brings all of them there, and where one cannot be read whole): what no list
--- may send away (MailLocal.lua). Nil where the rules cannot be read at all.
function BBB:WarehouseKeepsInBags()
    if storeUnread(self) then return nil end
    local out = {}
    for id, rule in pairs(governing(self)) do
        if rule.pol == "all_bags" then
            out[id] = math.huge
        elseif POLICY_COUNTED[rule.pol] and rule.n > 0 then
            out[id] = rule.n
        end
    end
    -- A rule of a kind this build does not know, or one character's while the game names nobody.
    local mine = characterKey(self)
    for _, rule in ipairs(self:WarehouseRules()) do
        local open = rule.char ~= nil and mine == nil
        if rule.on and rule.item ~= nil and (open or (rule.here and not rule.readable)) then
            out[rule.item] = math.huge
        end
    end
    return out
end

--- Whether any rule is one this character follows. Logistics.lua asks it to decide
--- whether the Moves tab has a local source at all.
function BBB:WarehouseHasRules()
    return next(governing(self)) ~= nil
end

--- The item ids a rule governs on this character, as a fresh set. A caller asking about
--- many items reads it once and hands it to `WarehouseGoverns`.
function BBB:WarehouseGovernedItems()
    local set = {}
    for id in pairs(governing(self)) do set[id] = true end
    return set
end

--- Whether an in-game rule governs `itemKey` here — the rule that beats the plan's own
--- move for that item. `governed` is an optional set from `WarehouseGovernedItems`,
--- read once by a caller walking many rows; without it the rules are read now.
function BBB:WarehouseGoverns(itemKey, governed)
    if type(itemKey) ~= "string" then return false end
    local id = tonumber(itemKey:match("^i:(%d+)"))
    if id == nil then return false end
    if type(governed) == "table" then return governed[id] == true end
    return governing(self)[id] ~= nil
end

-- Check a rule's fields as the player typed them. Answers the clean values or a code.
local function checkFields(fields, base)
    fields = type(fields) == "table" and fields or {}
    base = base or {}
    local item = fields.item
    if item == nil then item = base.item end
    item = wholeNumber(item, 1, MAX_ITEM_ID)
    if item == nil then return nil, "item" end
    local pol = fields.pol
    if pol == nil then pol = base.pol end
    if not POLICY_SET[pol] then return nil, "policy" end
    local n = fields.n
    if n == nil then n = base.n or 0 end
    n = wholeNumber(n, 0, MAX_KEEP)
    if n == nil then return nil, "count" end
    local bankKeep = fields.bankKeep
    if bankKeep == nil then bankKeep = base.bankKeep or 0 end
    bankKeep = wholeNumber(bankKeep, 0, MAX_KEEP)
    if bankKeep == nil then return nil, "count" end
    return { item = item, pol = pol, n = n, bankKeep = bankKeep }
end

-- The stored index of rule `id`, or nil. The id is read as readRule reads it, so a rule
-- whose id was stored as text is found by the number the list shows.
local function indexOf(section, id)
    for index, raw in ipairs(section.rules) do
        if type(raw) == "table" and wholeNumber(raw.id, 1, 2 ^ 31) == id then return index end
    end
    return nil
end

-- A rule already standing for the same item in the same scope, or nil.
local function sameScope(section, item, char, except)
    for _, raw in ipairs(section.rules) do
        local rule = readRule(raw)
        if rule ~= nil and rule.id ~= except and rule.item == item and rule.char == char then
            return rule
        end
    end
    return nil
end

--- Add a rule. `fields`: `item`, `pol` (one of `BBB.WAREHOUSE_POLICIES`), `n`, optional
--- `bankKeep` and `thisCharacter`. Answers the new id, or nil, the refusal code, its
--- sentence and, for `duplicate`, the standing rule's id. A full store refuses.
function BBB:WarehouseAddRule(fields)
    local clean, code = checkFields(fields)
    if clean == nil then return refuse(code) end
    local char = nil
    if type(fields) == "table" and fields.thisCharacter then
        char = characterKey(self)
        if char == nil then return refuse("character") end
    end
    local section = storeWrite(self)
    if section == nil then return refuse("store") end
    local standing = sameScope(section, clean.item, char, nil)
    if standing ~= nil then return refuse("duplicate", standing.id) end
    local cap = math.floor(BBB.StoredBound(BBB.WAREHOUSE_MAX_RULES, 100))
    if #section.rules >= cap then return refuse("full") end
    local seq = wholeNumber(section.seq, 0, 2 ^ 31) or 0
    -- The next id is past every id already stored, so an id is never reused even for
    -- a store whose counter was edited by hand.
    for _, raw in ipairs(section.rules) do
        local id = type(raw) == "table" and wholeNumber(raw.id, 1, 2 ^ 31) or nil
        if id ~= nil and id > seq then seq = id end
    end
    seq = seq + 1
    section.seq = seq
    local stored = { id = seq, on = true, k = "i", item = clean.item, pol = clean.pol,
        n = clean.n }
    if clean.bankKeep > 0 then stored.bankKeep = clean.bankKeep end
    if char ~= nil then stored.char = char end
    section.rules[#section.rules + 1] = stored
    return seq
end

--- Change a rule. `fields` may carry `on`, `pol`, `n`, `bankKeep` and `thisCharacter`;
--- the item stays the rule's own. Answers true, or nil and the refusal as
--- `WarehouseAddRule` does.
function BBB:WarehouseSetRule(id, fields)
    local section = storeRead(self)
    if section == nil then return refuse("store") end
    local index = indexOf(section, id)
    if index == nil then return refuse("missing") end
    local current = readRule(section.rules[index])
    if current == nil or not current.readable then return refuse("missing") end
    fields = type(fields) == "table" and fields or {}
    local clean, code = checkFields({ pol = fields.pol, n = fields.n,
        bankKeep = fields.bankKeep }, current)
    if clean == nil then return refuse(code) end
    local char = current.char
    if fields.thisCharacter ~= nil then
        if fields.thisCharacter then
            char = characterKey(self)
            if char == nil then return refuse("character") end
        else
            char = nil
        end
    end
    local standing = sameScope(section, current.item, char, current.id)
    if standing ~= nil then return refuse("duplicate", standing.id) end
    local stored = section.rules[index]
    stored.pol, stored.n = clean.pol, clean.n
    stored.bankKeep = clean.bankKeep > 0 and clean.bankKeep or nil
    stored.char = char
    if fields.on ~= nil then stored.on = fields.on and true or false end
    return true
end

-- The name a character key an earlier build wrote under the realm placeholder names:
-- "local/UnknownRealm/<Name>", "local/?/<Name>", or "<REGION>/UnknownRealm/<Name>" in
-- this region.
local function placeholderName(char, regionKey)
    if type(char) ~= "string" then return nil end
    local prefix, name = char:match("^([^/]+)/UnknownRealm/(.+)$")
    if prefix ~= nil then
        if prefix == "local" or prefix == regionKey then return name end
        return nil
    end
    return char:match("^local/%?/(.+)$")
end

--- IdentityRepair.lua's pass once the identity is established (`ctx` is its context): a
--- rule an earlier build limited to a placeholder character key naming this character is
--- this character's again where no character of this name stands anywhere else. Where this
--- character already has a rule for the item, the later of the two (the larger id: ids only
--- grow) stays, as the player's edit would have kept it, and the other goes; of two
--- placeholder rules for one item the later is kept. Answers how many rules it re-keyed or
--- dropped.
function BBB:WarehouseRepairRealmKey(ctx)
    if type(ctx) ~= "table" or ctx.legacy ~= true or type(ctx.name) ~= "string" then return 0 end
    local section = storeRead(self)
    local mine = section and characterKey(self)
    if mine == nil then return 0 end
    -- One walk: the placeholder rules naming this character, and this character's own rule
    -- for each item (the later where a hand-edited store holds two).
    local found, held = {}, {}
    for _, raw in ipairs(section.rules) do
        local rule = readRule(raw)
        if rule ~= nil and placeholderName(rule.char, ctx.regionKey) == ctx.name then
            found[#found + 1] = { raw = raw, rule = rule }
        elseif rule ~= nil and rule.char == mine and rule.item ~= nil
            and (held[rule.item] == nil or held[rule.item].rule.id < rule.id) then
            held[rule.item] = { raw = raw, rule = rule }
        end
    end
    if #found == 0 or not ctx.nameDecidable then return 0 end
    table.sort(found, function(a, b) return a.rule.id > b.rule.id end)
    local gone = {}
    for _, entry in ipairs(found) do
        local standing = entry.rule.item ~= nil and held[entry.rule.item] or nil
        if standing == nil or standing.rule.id < entry.rule.id then
            if standing ~= nil then gone[standing.raw] = true end
            entry.raw.char = mine
            if entry.rule.item ~= nil then held[entry.rule.item] = entry end
        else
            gone[entry.raw] = true
        end
    end
    if next(gone) ~= nil then
        local kept = {}
        for _, raw in ipairs(section.rules) do
            if not gone[raw] then kept[#kept + 1] = raw end
        end
        for index = #section.rules, 1, -1 do section.rules[index] = nil end
        for index, raw in ipairs(kept) do section.rules[index] = raw end
    end
    return #found
end

--- Remove a rule. Answers true, or nil and the refusal.
function BBB:WarehouseRemoveRule(id)
    local section = storeRead(self)
    if section == nil then return refuse("store") end
    local index = indexOf(section, id)
    if index == nil then return refuse("missing") end
    table.remove(section.rules, index)
    return true
end

--- Move a rule to `position` (1-based, clamped) in the player's order. The order
--- breaks a tie between two rules of one scope — which a build that refuses
--- duplicates never writes, but an edited store may hold.
function BBB:WarehouseMoveRule(id, position)
    local section = storeRead(self)
    if section == nil then return refuse("store") end
    local index = indexOf(section, id)
    if index == nil then return refuse("missing") end
    local to = math.floor(tonumber(position) or index)
    if to < 1 then to = 1 end
    if to > #section.rules then to = #section.rules end
    local entry = table.remove(section.rules, index)
    table.insert(section.rules, to, entry)
    return true
end

-- ── The policy sentence ─────────────────────────────────────────────────────

local POLICY_TEXT = {
    keep_bags = function(n)
        return BBB.FormatLabel("WAREHOUSE_POLICY_KEEP_BAGS_N", "keep %d in bags, rest to bank", n)
    end,
    stock_bags = function(n)
        return BBB.FormatLabel("WAREHOUSE_POLICY_STOCK_BAGS_N", "fill bags to %d from bank", n)
    end,
    exact_bags = function(n)
        return BBB.FormatLabel("WAREHOUSE_POLICY_EXACT_BAGS_N", "keep exactly %d in bags", n)
    end,
    all_bank = function()
        return label("WAREHOUSE_POLICY_ALL_BANK_TEXT", "all to bank")
    end,
    all_bags = function()
        return label("WAREHOUSE_POLICY_ALL_BAGS_TEXT", "all to bags")
    end,
}

--- The rule as one sentence ("keep 20 in bags, the rest to the bank"), or nil.
function BBB:WarehousePolicyText(rule)
    if type(rule) ~= "table" then return nil end
    local text = POLICY_TEXT[rule.pol]
    if text == nil then
        return label("WAREHOUSE_POLICY_UNREADABLE", "a rule this version cannot read")
    end
    local sentence = text(rule.n or 0)
    if (rule.bankKeep or 0) > 0 and POLICY_PULLS[rule.pol] then
        sentence = BBB.FormatLabel("WAREHOUSE_POLICY_BANK_FLOOR", "%s, leave %d in bank",
            sentence, rule.bankKeep)
    end
    return sentence
end

-- ── The solver ──────────────────────────────────────────────────────────────

local function stockOf(self, place)
    return ask(self, "MoveEndpointStock", place)
end

-- How many of item `id` the rule wants moved each way, from the two readings. `bank`
-- is nil while the bank is shut, and then only the bags' side can be worked out.
local function wants(rule, bagsTotal, bankTotal)
    local toBank, toBags = 0, 0
    local pol = rule.pol
    if pol == "keep_bags" or pol == "exact_bags" then
        toBank = math.max(0, bagsTotal - rule.n)
    elseif pol == "all_bank" then
        toBank = bagsTotal
    end
    if bankTotal ~= nil then
        local spare = math.max(0, bankTotal - (rule.bankKeep or 0))
        if pol == "stock_bags" or pol == "exact_bags" then
            toBags = math.min(math.max(0, rule.n - bagsTotal), spare)
        elseif pol == "all_bags" then
            toBags = spare
        end
    end
    return toBank, toBags
end

-- Share `total` across an item's keys in a stable order (the keys sorted, which
-- MoveEndpointStock already did): each key gives what it holds until the total is met.
-- Stable is the point — after one stack moves, the same arithmetic hands the same key
-- the rest, so a re-derived row agrees with the one the player reviewed.
local function share(stock, id, total)
    local out = {}
    local base = stock and stock.byId[id] or nil
    if base == nil or total <= 0 then return out end
    local left = total
    for _, key in ipairs(base.keys) do
        if left <= 0 then break end
        local held = stock.byKey[key]
        local take = math.min(left, held and held.total or 0)
        if take > 0 then
            out[#out + 1] = { key = key, qty = take, largest = held.largest }
            left = left - take
        end
    end
    return out
end

local function moveKey(ruleId, itemKey, from, to)
    return ("W:%.0f:%s:%s:%s"):format(ruleId, itemKey, from, to)
end

-- The routes a rule wants right now: { key, itemKey, qty, from, to, largest }.
local function routesFor(rule, bags, bank)
    local id = rule.item
    local bagsTotal = bags and bags.byId[id] and bags.byId[id].total or 0
    local bankTotal = bank and (bank.byId[id] and bank.byId[id].total or 0) or nil
    local toBank, toBags = wants(rule, bagsTotal, bankTotal)
    local routes = {}
    for _, part in ipairs(share(bags, id, toBank)) do
        routes[#routes + 1] = { key = moveKey(rule.id, part.key, BAGS, BANK),
            itemKey = part.key, qty = part.qty, from = BAGS, to = BANK,
            largest = part.largest }
    end
    for _, part in ipairs(share(bank, id, toBags)) do
        routes[#routes + 1] = { key = moveKey(rule.id, part.key, BANK, BAGS),
            itemKey = part.key, qty = part.qty, from = BANK, to = BAGS,
            largest = part.largest }
    end
    return routes, bagsTotal, bankTotal
end

--- The moves the rules want now, one row per item and route, recomputed from the live
--- containers on every call (nothing about inventory is saved). Rows carry `key`, `ruleId`,
--- `itemId`, `qty` (all stacks), `stacks`, `from`, `to`, `title`, and `blocked` with
--- `reason = "adapter_disabled"` (`family = "move"`) while the website has paused moves
--- for this addon release, else `"house_closed"` while the bank is shut. Second answer:
--- `{ bankOpen, rules, pullsWaiting, paused, lockHidden }`, `lockHidden` the rules whose move
--- to the bank only stacks the player locked could make, which no row offers.
function BBB:WarehouseLocalMoves()
    local rows = {}
    local rules = governing(self)
    local info = { bankOpen = false, rules = 0, pullsWaiting = 0, lockHidden = 0 }
    if next(rules) == nil then return rows, info end
    local bags = stockOf(self, BAGS)
    local bank = stockOf(self, BANK)
    info.bankOpen = bank ~= nil
    -- The plan's own rows read Paused under the switch; the player's rules do too, so
    -- no list offers a move the switch would refuse.
    info.paused = ask(self, "ActionFamilyReleaseOff", "move") == true
    local blockedBy = (info.paused and "adapter_disabled")
        or (bank == nil and "house_closed") or nil
    -- The player's order, so the list reads the way the Rules tab does.
    local ordered = {}
    for _, rule in pairs(rules) do ordered[#ordered + 1] = rule end
    table.sort(ordered, function(a, b) return a.id < b.id end)
    local order = {}
    for index, rule in ipairs(self:WarehouseRules()) do order[rule.id] = index end
    table.sort(ordered, function(a, b)
        return (order[a.id] or a.id) < (order[b.id] or b.id)
    end)
    for _, rule in ipairs(ordered) do
        info.rules = info.rules + 1
        if bank == nil and POLICY_PULLS[rule.pol] then info.pullsWaiting = info.pullsWaiting + 1 end
        local routes, bagsTotal, bankTotal = routesFor(rule, bags, bank)
        local base = bags and bags.byId[rule.item] or nil
        if base ~= nil and (base.heldStacks or 0) > 0 then
            local toBank, moved = wants(rule, bagsTotal, bankTotal), 0
            for _, route in ipairs(routes) do
                if route.from == BAGS then moved = moved + route.qty end
            end
            if toBank > moved then info.lockHidden = info.lockHidden + 1 end
        end
        for _, route in ipairs(routes) do
            local stacks = 1
            if (route.largest or 0) > 0 then
                stacks = math.max(1, math.ceil(route.qty / route.largest))
            end
            rows[#rows + 1] = {
                key = route.key, localKey = route.key, origin = "local",
                ruleId = rule.id, itemKey = route.itemKey, itemId = rule.item,
                qty = route.qty, stacks = stacks, from = route.from, to = route.to,
                title = itemTitle(rule.item),
                displayOrder = #rows + 1,
                blocked = blockedBy ~= nil or nil,
                reason = blockedBy,
                family = info.paused and "move" or nil,
            }
        end
    end
    return rows, info
end

--- Re-derive one move from the live containers (MoveAdapter.lua's prepare and click both
--- ask, so "the rule still wants this" is part of the final check): `{ itemKey, from, to,
--- qty, want, reservedQty = 0, localKey }`, or nil and `rule_gone`, `rule_satisfied` or
--- `house_closed`.
function BBB:WarehouseLocalAction(key)
    if type(key) ~= "string" then return nil, "rule_gone" end
    local ruleId, itemKey, from, to = key:match("^W:(%d+):(i:[%d:]+):(%a+):(%a+)$")
    ruleId = tonumber(ruleId)
    if ruleId == nil then return nil, "rule_gone" end
    local rule = nil
    for _, candidate in pairs(governing(self)) do
        if candidate.id == ruleId then rule = candidate end
    end
    if rule == nil then return nil, "rule_gone" end
    local bags, bagsWhy = stockOf(self, BAGS)
    if bags == nil then return nil, bagsWhy or "house_closed" end
    local bank, bankWhy = stockOf(self, BANK)
    if bank == nil then return nil, bankWhy or "house_closed" end
    local routes = routesFor(rule, bags, bank)
    for _, route in ipairs(routes) do
        if route.itemKey == itemKey and route.from == from and route.to == to then
            local source = (from == BAGS) and bags or bank
            local held = source.byKey[itemKey]
            local largest = held and held.largest or 0
            if largest <= 0 then return nil, "rule_satisfied" end
            return {
                itemKey = itemKey, from = from, to = to,
                qty = math.min(largest, route.qty), want = route.qty,
                reservedQty = 0, localKey = key,
            }
        end
    end
    return nil, "rule_satisfied"
end

--- What this character holds of `itemId`: in the bags, and in the bank while it is
--- open (nil while it is shut — never a remembered count).
function BBB:WarehouseHeld(itemId)
    local id = tonumber(itemId)
    if id == nil then return nil end
    local bags = stockOf(self, BAGS)
    local bank = stockOf(self, BANK)
    local inBags = bags and bags.byId[id] and bags.byId[id].total or 0
    local inBank = bank and (bank.byId[id] and bank.byId[id].total or 0) or nil
    return inBags, inBank
end

-- ── Prices: the quote tier, and only for what a rule governs ────────────────

-- The source-and-age sentence of ONE figure: the quote's leading figure, or its
-- market value's own provenance where the value rule fell back to the market value.
-- Nil where there is nothing to state, and then the figure is not shown at all.
local function figureAge(self, quote, basis)
    if not callable(self.PriceAgeText) or type(quote) ~= "table" then return nil end
    local ok, text = pcall(self.PriceAgeText, self, quote, basis == "market" and "market" or nil)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- What one of `itemId` is worth through `BBB:ItemUnitValue`: copper, its basis and its
-- quote; nil copper where nothing prices it or its source and age cannot be stated.
local function unitValue(self, itemId)
    if not callable(self.ItemUnitValue) then return nil end
    local copper, basis, quote = self:ItemUnitValue(itemId)
    if copper == nil or figureAge(self, quote, basis) == nil then return nil, nil, quote end
    return copper, basis, quote
end

-- ════════════════════════════════════════════════════════════════════════════
-- THE VIEW HALF — the Rules tab, the one press, and the bank's companion dock
-- ════════════════════════════════════════════════════════════════════════════
-- The Rules tab is built here because the values are, and this is the file the price
-- fence lets read them; every figure goes when the price window closes.

local function call(object, method, ...)
    if type(object) ~= "table" or not callable(object[method]) then return nil end
    local ok, a, b = pcall(object[method], object, ...)
    if not ok then return nil end
    return a, b
end

local function themeRow(token, fallback)
    local theme = UI.Theme
    if type(theme) == "table" and callable(theme.row) then
        local ok, value = pcall(theme.row, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

local function frameNow()
    if not callable(_G.GetTime) then return nil end
    local ok, value = pcall(_G.GetTime)
    if ok and type(value) == "number" then return value end
    return nil
end

local function widgetsReady()
    return callable(UI.Stack) and callable(UI.List) and callable(UI.Frame)
        and callable(UI.Label) and callable(UI.Button) and callable(UI.RowCache)
        and callable(UI.TextBlock)
end

-- A text block that says `text`, or nothing and takes no room.
local function say(block, text)
    if block == nil then return end
    if type(text) == "string" and text ~= "" then
        block:SetResolver(function() return text end)
        call(block, "Show")
    else
        -- Cleared, not only hidden: a figure left in a hidden block is still a
        -- figure this surface holds.
        if callable(block.Clear) then block:Clear() else block:SetResolver(nil) end
        call(block, "Hide")
    end
end

-- ── The words ───────────────────────────────────────────────────────────────

local TEXT = {
    tabRules = function() return label("WAREHOUSE_TAB_RULES", "Rules") end,
    tabMoves = function() return label("WAREHOUSE_TAB_MOVES", "Moves") end,
    addRule = function() return label("WAREHOUSE_ADD_RULE", "Add rule") end,
    saveRule = function() return label("WAREHOUSE_SAVE_RULE", "Save rule") end,
    -- The editor's heading while it holds no saved rule.
    newRule = function() return label("WAREHOUSE_NEW_RULE", "New rule") end,
    clearEditor = function() return label("WAREHOUSE_CLEAR_EDITOR", "Clear") end,
    remove = function() return label("WAREHOUSE_REMOVE_RULE", "Remove") end,
    up = function() return label("WAREHOUSE_RULE_UP", "Move up") end,
    down = function() return label("WAREHOUSE_RULE_DOWN", "Move down") end,
    turnOff = function() return label("WAREHOUSE_RULE_OFF", "Turn off") end,
    turnOn = function() return label("WAREHOUSE_RULE_ON", "Turn on") end,
    thisCharacter = function()
        return label("WAREHOUSE_THIS_CHARACTER", "This character only")
    end,
    count = function() return label("WAREHOUSE_COUNT", "Count") end,
    bankKeep = function() return label("WAREHOUSE_LEAVE_IN_BANK", "Leave in bank") end,
    moveAll = function() return label("WAREHOUSE_MOVE_ALL", "Move all") end,
    moveAllTip = function()
        return label("WAREHOUSE_MOVE_ALL_TIP",
            "Moves every stack on the list, each one after the last has landed. Any change to your bags or bank stops it.")
    end,
    stop = function() return label("WAREHOUSE_STOP", "Stop") end,
    colRule = function() return label("WAREHOUSE_COL_RULE", "Rule") end,
    colBags = function() return label("WAREHOUSE_COL_BAGS", "Bags") end,
    colBank = function() return label("WAREHOUSE_COL_BANK", "Bank") end,
    colValue = function() return label("WAREHOUSE_COL_VALUE", "Value") end,
    colScope = function() return label("WAREHOUSE_COL_SCOPE", "For") end,
    scopeAccount = function() return label("WAREHOUSE_SCOPE_ACCOUNT", "every character") end,
    scopeCharacter = function() return label("WAREHOUSE_SCOPE_CHARACTER", "this character") end,
    scopeOther = function() return label("WAREHOUSE_SCOPE_OTHER", "another character") end,
    emptyTitle = function() return label("WAREHOUSE_EMPTY_TITLE", "No rules yet") end,
    -- What a rule gets the player; the editor's box above says how to make one.
    emptyBecause = function()
        return label("WAREHOUSE_EMPTY_BECAUSE",
            "A rule keeps a set number of an item in your bags.")
    end,
    addFirstRule = function() return label("WAREHOUSE_ADD_FIRST_RULE", "Add a rule") end,
    orderTip = function()
        return label("WAREHOUSE_RULE_ORDER_TIP",
            "Moves the selected rule in this list. Move all makes your rules' moves in this order.")
    end,
    removeAgain = function() return label("WAREHOUSE_REMOVE_AGAIN", "Press again to remove") end,
    -- The item box where it finds an item by name (UI/WatchFinder.lua), and its hover.
    findPlaceholder = function()
        return label("WAREHOUSE_FIND_PLACEHOLDER", "Type a name or shift-click an item")
    end,
    findHint = function()
        return label("WAREHOUSE_FIND_HINT",
            "Type part of a name or an item number, or shift-click or drag an item here.")
    end,
    valuesClosed = function()
        local reason = ask(BBB, "NoFiguresReasonText")
        if type(reason) == "string" then return reason end
        return label("WAREHOUSE_VALUES_CLOSED",
            "No market prices here yet. Scan the auction house to see what these would fetch.")
    end,
    bankShut = function()
        return label("WAREHOUSE_BANK_SHUT", "Bank counts show while your bank is open.")
    end,
    dockTab = function() return label("WAREHOUSE_DOCK_TAB", "Warehouse") end,
    editRules = function() return label("WAREHOUSE_EDIT_RULES", "Edit rules") end,
    dockNoRules = function()
        return label("WAREHOUSE_DOCK_NO_RULES", "No rules yet.")
    end,
    dockNothing = function()
        return label("WAREHOUSE_DOCK_NOTHING", "Your bags and bank already match your rules.")
    end,
    -- The same, while the task list still has moves the dock does not run.
    dockRulesMet = function()
        return label("WAREHOUSE_DOCK_RULES_MET", "Nothing here to move for your rules.")
    end,
    nothingToMove = function()
        return label("WAREHOUSE_RUN_NOTHING", "nothing to move right now.")
    end,
}

-- The five choices, each a resolver holding its literal key and fallback, which is
-- the shape the locale scanner reads; the dropdown is handed the same pair.
local POLICY_CHOICE = {
    { id = "keep_bags", key = "WAREHOUSE_POLICY_KEEP_BAGS", text = function()
        return label("WAREHOUSE_POLICY_KEEP_BAGS", "Keep in bags, rest to bank") end },
    { id = "stock_bags", key = "WAREHOUSE_POLICY_STOCK_BAGS", text = function()
        return label("WAREHOUSE_POLICY_STOCK_BAGS", "Fill bags from bank") end },
    { id = "exact_bags", key = "WAREHOUSE_POLICY_EXACT_BAGS", text = function()
        return label("WAREHOUSE_POLICY_EXACT_BAGS", "Keep exactly in bags") end },
    { id = "all_bank", key = "WAREHOUSE_POLICY_ALL_BANK", text = function()
        return label("WAREHOUSE_POLICY_ALL_BANK", "All to bank") end },
    { id = "all_bags", key = "WAREHOUSE_POLICY_ALL_BAGS", text = function()
        return label("WAREHOUSE_POLICY_ALL_BAGS", "All to bags") end },
}

--- One of this file's words for the host (the tab captions): "tabRules", "tabMoves".
function BBB:WarehouseText(id)
    local text = TEXT[id]
    return text and text() or nil
end

-- ── The value line: one reading, or each source's oldest ────────────────────

--- The source-and-age words for the figures on screen (`figures`: `{ quote, basis }`):
--- `text, ticking, single`. One reading (same source and stamp) gives its sentence;
--- otherwise each source on screen names its oldest figure's age. Readings are told
--- apart by stamp, never by rendered words. `bare` (true) says each age still and without
--- its verb (BBB:PriceAgeText), for a line that names the prices itself; `ticking` then still
--- says whether it moves on by itself. Shared with VendorHistory.lua.
function BBB:FigureAgeSummary(figures, bare)
    local groups, order = {}, {}
    local firstStamp, single = nil, true
    for _, figure in ipairs(figures or {}) do
        local quote, market = figure.quote, figure.basis == "market"
        local source = type(quote) == "table"
            and (market and quote.marketSource or quote.source) or nil
        if source ~= nil then
            local kind = tostring(source) .. ((not market and quote.fromScan == true)
                and ":scan" or "")
            local asOf = tonumber(market and quote.marketAsOf or quote.asOf)
            local stamp = kind .. "@" .. tostring(asOf)
            if firstStamp == nil then
                firstStamp = stamp
            elseif stamp ~= firstStamp then
                single = false
            end
            local group = groups[kind]
            if group == nil then
                groups[kind] = { figure = figure, asOf = asOf }
                order[#order + 1] = kind
            elseif asOf ~= nil and (group.asOf == nil or asOf < group.asOf) then
                group.figure, group.asOf = figure, asOf
            end
        end
    end
    local parts, ticking = {}, false
    for _, kind in ipairs(order) do
        local figure = groups[kind].figure
        if callable(self.PriceAgeText) then
            local ok, text, tick = pcall(self.PriceAgeText, self, figure.quote,
                figure.basis == "market" and "market" or nil, bare, bare)
            if ok and type(text) == "string" and text ~= "" then
                parts[#parts + 1] = text
                if tick or bare and kind:find("^continuous") then ticking = true end
            end
        end
    end
    if #parts == 0 then return nil, false, single end
    return table.concat(parts, "; "), ticking, single
end

--- Re-say a counting age once a second while `frame` shows: one chain per frame, latched
--- by a generation; a hidden frame's chain ends and its OnShow repaint starts the next.
--- `paint` re-says words from figures already read and never re-reads a price. Shared
--- with VendorHistory.lua.
function BBB.TickFigureAges(frame, paint)
    frame._ageGeneration = (frame._ageGeneration or 0) + 1
    local generation = frame._ageGeneration
    local after = BBB.ClientAfter
    if not callable(after) then return false end
    local function tick()
        if frame._ageGeneration ~= generation then return end
        local ok, shown = pcall(frame.IsVisible, frame)
        if not (ok and shown) then return end
        local fine, again = pcall(paint)
        if fine and again then after(1, tick) end
    end
    return after(1, tick) and true or false
end

local function hook(frame, script, fn)
    if type(frame) ~= "table" then return end
    if callable(frame.HookScript) then
        pcall(frame.HookScript, frame, script, fn)
    else
        call(frame, "SetScript", script, fn)
    end
end

-- ── The Rules tab ───────────────────────────────────────────────────────────

-- The window a second Remove press counts in, as the vendor history's clear.
local REMOVE_CONFIRM_MIN_SECONDS, REMOVE_CONFIRM_MAX_SECONDS = 0.4, 10

-- The editor's built widths, each the floor its measured caption may widen.
local EDITOR_POLICY_WIDTH, EDITOR_NEW_WIDTH, EDITOR_SAVE_WIDTH = 200, 64, 100
local EDITOR_STEPPER_WIDTH, EDITOR_LABEL_GAP, EDITOR_PRESS_PAD = 104, 8, 12
-- The editor's panel: its padding, and its heading's line.
local EDITOR_PAD, EDITOR_HEAD = 6, 20

-- The widest of the three words the For column says, in the language on screen: an alt's
-- name longer than those is cut, rather than the column always standing at the width
-- its longest translation needs.
local function widestScopeWord(measure)
    local widest, word = -1, nil
    for _, text in ipairs({ TEXT.scopeAccount(), TEXT.scopeCharacter(), TEXT.scopeOther() }) do
        local width = measure(text)
        if width > widest then widest, word = width, text end
    end
    return word
end

-- The columns. Heads the shared catalog lacks are declared twice, as the ledger's are
-- (the (key, fallback) pair for the list, the TEXT resolver for the locale scanner).
-- The rule can give some room to a long translated scope before Value drops.
local RULE_COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 96, sortable = true },
    { key = "rule", titleKey = "WAREHOUSE_COL_RULE", titleFallback = "Rule", width = 236,
        minWidth = 224, cell = "text", priority = 2 },
    { key = "scope", titleKey = "WAREHOUSE_COL_SCOPE", titleFallback = "For", width = 64,
        sample = widestScopeWord, maxWidth = 132, cell = "text", priority = 5 },
    { key = "bags", titleKey = "WAREHOUSE_COL_BAGS", titleFallback = "Bags", width = 42,
        cell = "num", justify = "RIGHT", priority = 3 },
    { key = "bank", titleKey = "WAREHOUSE_COL_BANK", titleFallback = "Bank", width = 42,
        cell = "num", justify = "RIGHT", priority = 4 },
    { key = "value", titleKey = "WAREHOUSE_COL_VALUE", titleFallback = "Value",
        cell = "money", priority = 6 },
}

-- The same columns where no price source can ever open on this realm (Classic Era in
-- China): a Value column that could never fill is not drawn.
local RULE_COLUMNS_UNPRICED = {}
for _, column in ipairs(RULE_COLUMNS) do
    if column.key ~= "value" then RULE_COLUMNS_UNPRICED[#RULE_COLUMNS_UNPRICED + 1] = column end
end

-- Whether this realm has no price source at all, asked only once the client names its
-- region (an unresolved identity is not a realm without prices). An own-sweep market
-- (LocalSweepOnlyMarket) has no pool, but the player's scan prices it.
local function noPricePool(self)
    local region = ask(self, "GetUploadRegionKey")
    if region == nil or not callable(self.HasPricePool) then return false end
    local ok, pool = pcall(self.HasPricePool, self, region)
    if not (ok and pool == false) then return false end
    return ask(self, "LocalSweepOnlyMarket", region) ~= true
end

-- The name a "this character only" rule's character goes by: its key's last segment
-- (Collectors.lua's region/realm/name, or this file's local/realm/name).
local function ruleCharacterName(rule)
    local key = type(rule) == "table" and rule.char or nil
    local name = type(key) == "string" and key:match("([^/]+)$") or nil
    if name == nil or name == "" then return nil end
    return BBB.SafeEcho(name, 48)
end

local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key, type(value) == "string" and value or tostring(value))
end

-- The Rules list's provider: every display string memoized in `Fill`, and `bind`
-- only reading and writing, the contract UI/List.lua holds every provider to.
local function makeRulesProvider()
    local provider = { columns = RULE_COLUMNS, cache = UI.RowCache(RULE_COLUMNS),
        rows = {}, index = {} }
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        local record = id and self.rows[id] or nil
        if cells == nil or record == nil then return end
        local cache = self.cache
        if cells.item then cells.item:SetItem(record.item) end
        if cells.rule then cells.rule:SetUntrusted(cache:Get(id, "rule")) end
        if cells.bags then cells.bags:SetNumber(cache:Get(id, "bags")) end
        if cells.bank then cells.bank:SetNumber(cache:Get(id, "bank")) end
        if cells.value then cells.value:SetCopper(record.value) end
        if cells.scope then cells.scope:SetUntrusted(cache:Get(id, "scope")) end
        -- A rule switched off reads in the low ink beside its item's name: "(off)" alone
        -- left it looking like a rule at work. Every bind, since cells are pooled.
        local ink = record.on == false and "text.low" or "text.hi"
        call(cells.rule, "SetInk", ink)
        call(cells.scope, "SetInk", ink)
        call(cells.bags, "SetInk", ink)
        call(cells.bank, "SetInk", ink)
        call(cells.value, "SetInk", ink)
    end
    -- The item column is the rule's item name and the figures are the row's numbers:
    -- none of them is a cached string.
    local function rowValue(i, key)
        local row = provider.rows[i]
        if key == "item" then return row.name end
        return row[key]
    end
    function provider:sort(key, dir)
        local fromRow = key == "item" or key == "value" or key == "bags" or key == "bank"
        return self.cache:SortIndex(self.index, key, dir ~= "desc",
            fromRow and rowValue or nil)
    end
    function provider:setFilter(text)
        self.filter = text
        return self.cache:FilterIndex(self.index, #self.rows, "item", text, rowValue)
    end
    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        for i, row in ipairs(self.rows) do
            memo(self.cache, i, "rule", row.ruleText)
            memo(self.cache, i, "bags", row.bags)
            memo(self.cache, i, "bank", row.bank)
            memo(self.cache, i, "scope", row.scopeText)
        end
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        if self.filter ~= nil then self:setFilter(self.filter) end
        return #self.rows
    end
    function provider:RowAtOrdinal(ordinal) return self.rows[tonumber(ordinal) or 0] end
    function provider:OrdinalOf(id)
        for i, row in ipairs(self.rows) do if row.id == id then return i end end
        return nil
    end
    return provider
end

-- The rows the Rules tab lists: each rule, what this character holds of its item,
-- and what that is worth now (nil where no price source prices it).
local function ruleRows(self)
    local rows, quotes = {}, {}
    local bags = stockOf(self, BAGS)
    local bank = stockOf(self, BANK)
    for _, rule in ipairs(self:WarehouseRules()) do
        local row = { id = rule.id, item = rule.item, on = rule.on }
        row.name = rule.item and itemName(rule.item) or nil
        local text = self:WarehousePolicyText(rule) or ""
        if not rule.on then
            text = BBB.FormatLabel("WAREHOUSE_RULE_OFF_TEXT", "%s (off)", text)
        end
        row.ruleText = text
        if rule.char == nil then
            row.scopeText = TEXT.scopeAccount()
        elseif rule.here then
            row.scopeText = TEXT.scopeCharacter()
        else
            row.scopeText = ruleCharacterName(rule) or TEXT.scopeOther()
        end
        if rule.item ~= nil then
            row.bags = bags and bags.byId[rule.item] and bags.byId[rule.item].total or 0
            row.bank = bank and (bank.byId[rule.item] and bank.byId[rule.item].total or 0) or nil
            local held = (row.bags or 0) + (row.bank or 0)
            if held > 0 then
                local unit, basis, quote = unitValue(self, rule.item)
                if unit ~= nil then
                    row.value = unit * held
                    quotes[#quotes + 1] = { itemId = rule.item, quote = quote, basis = basis }
                end
            end
        end
        rows[#rows + 1] = row
    end
    return rows, quotes, bank ~= nil
end

--- Build the Rules tab into `parent` (the section's body, Logistics.lua). Answers the
--- pane: a UI.Stack anchored across `parent` whose `Refresh()` repaints it from the
--- store and the live containers. `opts.tabRow` is where its search box sits, and
--- `opts.onChange()` hears a rule change, so the Moves tab can follow it.
function BBB.WarehouseBuildRulesPane(owner, parent, opts)
    opts = type(opts) == "table" and opts or {}
    if type(parent) ~= "table" or not widgetsReady() then return nil end
    local pane = UI.Stack(parent, {
        gap = "sm",
        point = { { "TOPLEFT", parent, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0 } },
    })
    if pane == nil then return nil end
    local host = pane:Host()
    -- The window's press height, which every field on an editor row shares.
    local rowHeight = themeRow("bar", 24)
    local state = { item = nil, editing = nil, refusal = nil }
    pane.state = state

    local function changed()
        if callable(opts.onChange) then pcall(opts.onChange) end
    end

    -- ── The editor: an item, what to do with it, a count, and whose rule it is ──
    -- One group under its own heading: "New rule", or "Edit rule: <item>" while loaded.
    local editorPanel = callable(UI.Panel) and UI.Panel(host, {}) or UI.Frame(host, {})
    pane.editorPanel = editorPanel
    editorPanel.heading = UI.Label(editorPanel, {
        font = "head", color = "text.head",
        point = { { "TOPLEFT", editorPanel, "TOPLEFT", EDITOR_PAD, -EDITOR_PAD },
            { "TOPRIGHT", editorPanel, "TOPRIGHT", -EDITOR_PAD, -EDITOR_PAD } },
    })
    local editorTop = -(EDITOR_PAD + EDITOR_HEAD)
    local editor = UI.Frame(editorPanel, { height = 2 * rowHeight + 4,
        point = { { "TOPLEFT", editorPanel, "TOPLEFT", EDITOR_PAD, editorTop },
            { "TOPRIGHT", editorPanel, "TOPRIGHT", -EDITOR_PAD, editorTop } } })
    pane.editor = editor
    local items = {}
    for _, choice in ipairs(POLICY_CHOICE) do
        items[#items + 1] = { id = choice.id, key = choice.key, fallback = choice.text() }
    end
    editor.policy = callable(UI.Dropdown) and UI.Dropdown(editor, {
        width = EDITOR_POLICY_WIDTH, height = rowHeight, items = items, selected = "keep_bags",
        point = { "TOPRIGHT", editor, "TOPRIGHT", 0, 0 },
        onSelect = function() if pane.PaintEditor then pane:PaintEditor() end end,
    }) or nil
    -- The item field: where the client loaded the item finder, a box that also finds an
    -- item by name or number, its results standing in the list's place while they show
    -- (`pane:PlaceResults`); elsewhere the drop target alone. Either takes a drag, a
    -- shift-click and a pasted link. A rule names an item id, so gear is one row an item.
    if callable(UI.WatchFinder) then
        local ok, finder = pcall(UI.WatchFinder, editor, {
            height = rowHeight, listParent = host, hostPlaces = true,
            badges = false, byItem = true, releaseHidden = true,
            heldPrices = function() return ask(owner, "GetGameVersion") == "forever" end,
            placeholder = TEXT.findPlaceholder, hint = TEXT.findHint,
            onPick = function(itemId)
                pane:TakeItem(itemId)
                return true
            end,
            onChange = function() if pane.PlaceResults then pane:PlaceResults() end end,
        })
        if ok and type(finder) == "table" and type(finder.box) == "table" then
            editor.finder = finder
            call(finder.box, "SetPoint", "TOPLEFT", editor, "TOPLEFT", 0, 0)
            call(finder.box, "SetPoint", "TOPRIGHT", editor, "TOPRIGHT", -206, 0)
        end
    end
    editor.drop = editor.finder == nil and callable(UI.ItemDropTarget) and UI.ItemDropTarget(editor, {
        height = rowHeight,
        point = { { "TOPLEFT", editor, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", editor, "TOPRIGHT", -206, 0 } },
        onItem = function(itemId) pane:TakeItem(itemId) end,
    }) or nil
    editor.itemBox = editor.finder and editor.finder.box or editor.drop
    local second = -(rowHeight + 4)
    -- Labels and the check row stand on their row's middle, level with the field's text.
    local middle, boxDrop = rowHeight / 2, (rowHeight - 20) / 2
    editor.countLabel = UI.Label(editor, {
        font = "body", color = "text.mid",
        point = { "LEFT", editor, "TOPLEFT", 0, second - middle },
    })
    if editor.countLabel then editor.countLabel:SetResolver(TEXT.count) end
    editor.count = callable(UI.Stepper) and UI.Stepper(editor, {
        min = 0, max = MAX_KEEP, step = 1, value = 20, width = EDITOR_STEPPER_WIDTH,
        height = rowHeight,
        point = { "TOPLEFT", editor, "TOPLEFT", 46, second },
        onChange = function() if pane.PaintEditor then pane:PaintEditor() end end,
    }) or nil
    -- The box and its words as one press (the kit's check row), so a click on the words
    -- ticks the box.
    editor.mine = callable(UI.CheckBox) and UI.CheckBox(editor, {
        row = true, text = TEXT.thisCharacter, height = 20, fit = true,
        point = { "TOPLEFT", editor, "TOPLEFT", 160, second - boxDrop },
    }) or nil
    -- The row's words, by the name the editor's measurements read them under.
    editor.mineLabel = editor.mine and editor.mine.text or nil
    -- Clears the editor for a new rule; offered only while the editor holds something.
    editor.new = UI.Button(editor, {
        kind = "ghost", width = EDITOR_NEW_WIDTH, height = rowHeight,
        key = "WAREHOUSE_CLEAR_EDITOR", fallback = TEXT.clearEditor(),
        point = { "TOPRIGHT", editor, "TOPRIGHT", 0, second },
        onClick = function() pane:Edit(nil, true) end,
    })
    editor.save = UI.Button(editor, {
        kind = "primary", width = EDITOR_SAVE_WIDTH, height = rowHeight,
        key = "WAREHOUSE_ADD_RULE", fallback = TEXT.addRule(),
        point = { "TOPRIGHT", editor, "TOPRIGHT", -94, second },
        onClick = function() pane:Save() end,
    })
    -- The third row, only for a rule that brings items to the bags: how many to leave
    -- in the bank however many the bags want. Its stepper lines up with the count's,
    -- past the wider of the two labels (`layoutEditor`).
    local third = second - (rowHeight + 4)
    editor.bankKeepLabel = UI.Label(editor, {
        font = "body", color = "text.mid",
        point = { "LEFT", editor, "TOPLEFT", 0, third - middle },
    })
    if editor.bankKeepLabel then editor.bankKeepLabel:SetResolver(TEXT.bankKeep) end
    editor.bankKeep = callable(UI.Stepper) and UI.Stepper(editor, {
        min = 0, max = MAX_KEEP, step = 1, value = 0, width = EDITOR_STEPPER_WIDTH,
        height = rowHeight,
        point = { "LEFT", editor.bankKeepLabel or editor, editor.bankKeepLabel and "RIGHT"
            or "LEFT", 8, 0 },
        onChange = function() if pane.PaintEditor then pane:PaintEditor() end end,
    }) or nil
    local twoRows, threeRows = 2 * rowHeight + 4, 3 * rowHeight + 8
    -- The panel around the editor: its heading and its padding above and below.
    local chrome = 2 * EDITOR_PAD + EDITOR_HEAD
    pane.editorSpec = { height = twoRows + chrome }
    pane:Add(editorPanel, pane.editorSpec)
    -- Tab and Shift-Tab between the two number fields, in reading order (kit
    -- UI.ChainFocus); a field the chosen rule hides is skipped.
    if callable(UI.ChainFocus) then
        UI.ChainFocus({ editor.count and editor.count.box, editor.bankKeep and editor.bankKeep.box })
    end

    -- The editor measured in the language it speaks: the steppers line up past the wider
    -- of their two labels, and the dropdown and presses fit their widest caption. Re-run
    -- on every paint, since the save caption flips between Add rule and Save rule.
    local function need(region, floor)
        local w = math.ceil(UI.TextWidth(region, 0))
        if w <= 0 then return floor end
        return math.max(floor, w + 2 * EDITOR_PRESS_PAD)
    end
    local function place(frame, x, y)
        if frame == nil then return end
        call(frame, "ClearAllPoints")
        call(frame, "SetPoint", "TOPLEFT", editor, "TOPLEFT", x, y)
    end
    -- Answers whether the box took the row below the count's: at the window's 720-unit
    -- floor the grown presses leave the count's row too little room for the box's words.
    local function layoutEditor(pulls)
        local labels = math.max(UI.TextWidth(editor.countLabel, 0),
            UI.TextWidth(editor.bankKeepLabel, 0))
        local column = math.ceil(labels) + EDITOR_LABEL_GAP
        place(editor.count, column, second)
        place(editor.bankKeep, column, third)
        local boxX = column + EDITOR_STEPPER_WIDTH + 12
        local policy = editor.policy
        if policy ~= nil then
            local width = EDITOR_POLICY_WIDTH
            -- The widest choice is measured with the chevron's room beside it.
            local mark = policy.chevron and math.ceil(tonumber(call(policy.chevron, "GetWidth")) or 0)
                or 0
            for _, row in ipairs(policy.popup and policy.popup.rows or {}) do
                local each = need(row.caption, 0)
                if each > 0 then width = math.max(width, each + mark + EDITOR_LABEL_GAP) end
            end
            call(policy, "SetWidth", width)
            call(policy.popup, "SetWidth", width)
            for _, row in ipairs(policy.popup and policy.popup.rows or {}) do
                call(row, "SetWidth", width)
            end
            if editor.itemBox ~= nil then
                call(editor.itemBox, "ClearAllPoints")
                call(editor.itemBox, "SetPoint", "TOPLEFT", editor, "TOPLEFT", 0, 0)
                call(editor.itemBox, "SetPoint", "TOPRIGHT", editor, "TOPRIGHT", -(width + 6), 0)
            end
        end
        local newShown = editor.new ~= nil and call(editor.new, "IsShown") ~= false
        local newWidth = need(editor.new and editor.new.caption, EDITOR_NEW_WIDTH)
        local saveWidth = need(editor.save and editor.save.caption, EDITOR_SAVE_WIDTH)
        call(editor.new, "SetWidth", newWidth)
        call(editor.save, "SetWidth", saveWidth)
        -- The clear press takes its room only while it shows.
        local beside = newShown and (newWidth + 4) or 0
        if editor.save ~= nil then
            call(editor.save, "ClearAllPoints")
            call(editor.save, "SetPoint", "TOPRIGHT", editor, "TOPRIGHT", -beside, second)
        end
        -- The check row (its box, the gap and its words, measured in the language on
        -- screen), left of the save press by a label gap. An editor not laid out yet (no
        -- width) keeps the count's row.
        local width = callable(editor.GetWidth) and tonumber(editor:GetWidth()) or 0
        local rowWidth = 26 + math.ceil(UI.TextWidth(editor.mineLabel, 0))
        if editor.mine ~= nil and callable(editor.mine.Measure) then
            rowWidth = editor.mine:Measure()
            call(editor.mine, "SetWidth", rowWidth)
        end
        local room = width - beside - saveWidth - EDITOR_LABEL_GAP
        local below = width > 0 and boxX + rowWidth > room
        if below then
            place(editor.mine, pulls and boxX or 0, third - boxDrop)
        else
            place(editor.mine, boxX, second - boxDrop)
        end
        return below
    end

    -- The editor takes its third row while the chosen policy reads a bank floor, or
    -- while the box's words need a row of their own (`layoutEditor`).
    local function sizeEditor(pulls, boxBelow)
        call(editor.bankKeepLabel, pulls and "Show" or "Hide")
        call(editor.bankKeep, pulls and "Show" or "Hide")
        local height = (pulls or boxBelow) and threeRows or twoRows
        if pane.editorSpec.height ~= height + chrome then
            pane.editorSpec.height = height + chrome
            call(editor, "SetHeight", height)
            call(editorPanel, "SetHeight", height + chrome)
            return true
        end
        return false
    end

    -- The editor's one sentence: a refusal, or what the rule would move right now.
    pane.status = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    pane:Add(pane.status, { measure = true, gap = "md" })

    -- ── The list ────────────────────────────────────────────────────────────
    pane.list = UI.List(host, {
        -- The box's hint is the kit's own (UI.SearchBox): the shared sentence where it
        -- fits, one word with the sentence on its hover where it does not.
        search = opts.tabRow ~= nil, searchParent = opts.tabRow, searchWidth = 160,
        searchPoint = opts.tabRow and { "RIGHT", opts.tabRow, "RIGHT", 0, 0 } or nil,
        emptyState = { titleResolver = TEXT.emptyTitle, becauseResolver = TEXT.emptyBecause },
        -- A search that matched no rule says so and offers Clear search: "No rules
        -- yet" over rules the search hid was untrue.
        noMatchState = true, stateFill = true,
        onSelectionChanged = function(list)
            if pane.mirroring then return end
            local ok, ids = pcall(list.Selection, list)
            local record = ok and type(ids) == "table" and pane.provider:RowAtOrdinal(ids[1])
                or nil
            pane:Edit(record and record.id or nil)
        end,
    })
    pane.provider = makeRulesProvider()

    -- The value line above the list, beside the figures it qualifies: three lines, since
    -- the first folds to two in a translation and must not cut the bank's sentence.
    pane.values = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.low" })
    local valuesSpec = { measure = true }
    pane:Add(pane.values, valuesSpec)
    -- The list's well fills the pane, rows from its top, and the presses that act on its
    -- rows stand right under it at the pane's foot.
    local listSpec = { fill = true, min = 22 + 3 * 20 }
    if pane.list then pane:Add(pane.list, listSpec) end

    -- ── The presses under the list ──────────────────────────────────────────
    local buttons = UI.Frame(host, { height = rowHeight })
    pane.buttons = buttons
    -- Each press as wide as its own word (never under its built width), each after the
    -- last: "Move down" ran past its 84 units at 1.4x text.
    local last = nil
    -- `tip`: a body for the press's own hover, which also says why it is greyed.
    local function press(key, text, width, onClick, tip)
        local button = UI.Button(buttons, { kind = "secondary", width = width,
            fit = true, minWidth = width, height = rowHeight, key = key, fallback = text(),
            point = last and { "LEFT", last, "RIGHT", 4, 0 } or { "LEFT", buttons, "LEFT", 0, 0 },
            tooltipKey = tip and tip.key or nil, tooltipFallback = tip and tip.text() or nil,
            onClick = onClick })
        if button ~= nil then last = button end
        return button
    end
    local function selected() return state.editing and owner:WarehouseRule(state.editing) or nil end
    -- The rule in the editor is ANOTHER character's: limited to a character, and not
    -- this one. Its box is locked and names that, because the box can only say "this
    -- character" — saving it ticked would rewrite the alt's rule onto whoever edits it.
    local function editingOther()
        local rule = selected()
        return rule ~= nil and rule.char ~= nil and not rule.here
    end
    local function shift(delta)
        local rule = selected()
        if rule == nil then return end
        for index, candidate in ipairs(owner:WarehouseRules()) do
            if candidate.id == rule.id then owner:WarehouseMoveRule(rule.id, index + delta) end
        end
        pane:Refresh()
        changed()
    end
    -- Two presses remove a rule, as two clear the vendor history: the first arms and says
    -- so, the second removes. A double-click is one intent, a late press a new first one.
    local function clock()
        if not callable(_G.GetTime) then return nil end
        local ok, value = pcall(_G.GetTime)
        if ok and type(value) == "number" and value == value then return value end
        return nil
    end
    local function disarmRemove()
        if state.removeArmed == nil then return end
        state.removeArmed, state.removeArmedAt = nil, nil
        if buttons.remove then
            buttons.remove:SetKey("WAREHOUSE_REMOVE_RULE", TEXT.remove())
            call(buttons.remove, "SetKind", "secondary")
        end
    end
    pane.DisarmRemove = disarmRemove
    buttons.remove = press("WAREHOUSE_REMOVE_RULE", TEXT.remove, 84, function()
        local rule = selected()
        if rule == nil then return end
        local now = clock()
        local armed = state.removeArmed == rule.id
        local age = (armed and state.removeArmedAt and now) and (now - state.removeArmedAt) or nil
        if armed and age ~= nil and age < REMOVE_CONFIRM_MIN_SECONDS then return end
        if not armed or (age ~= nil and age > REMOVE_CONFIRM_MAX_SECONDS) then
            state.removeArmed, state.removeArmedAt = rule.id, now
            UI.ExpireConfirmation(state, REMOVE_CONFIRM_MAX_SECONDS, disarmRemove)
            buttons.remove:SetKey("WAREHOUSE_REMOVE_AGAIN", TEXT.removeAgain())
            call(buttons.remove, "SetKind", "danger")
            return
        end
        disarmRemove()
        owner:WarehouseRemoveRule(rule.id)
        pane:Edit(nil, true)
        pane:Refresh()
        changed()
    end)
    -- The order is the move list's: said on each press's own hover, beside the reason
    -- it is greyed (a second hover attached here would draw over that reason).
    local orderTip = { key = "WAREHOUSE_RULE_ORDER_TIP", text = TEXT.orderTip }
    buttons.up = press("WAREHOUSE_RULE_UP", TEXT.up, 84, function() shift(-1) end, orderTip)
    buttons.down = press("WAREHOUSE_RULE_DOWN", TEXT.down, 84, function() shift(1) end, orderTip)
    buttons.toggle = press("WAREHOUSE_RULE_OFF", TEXT.turnOff, 84, function()
        local rule = selected()
        if rule == nil then return end
        owner:WarehouseSetRule(rule.id, { on = not rule.on })
        pane:Refresh()
        changed()
    end)
    local buttonsSpec = { height = rowHeight, gap = "md" }
    pane:Add(buttons, buttonsSpec)

    --- The finder's results in the list's slot while they show, with the value line, the
    --- presses and the tab row's search box, which speak of the list's rows, out of sight;
    --- the list, the line, the presses and the box, its text kept, back once they go.
    function pane:PlaceResults()
        local results = editor.finder and editor.finder.list or nil
        if results == nil then return end
        local showing = editor.finder:Showing() == true
        if showing == (pane.resultsShown == true) then return end
        pane.resultsShown = showing
        for _, child in pairs({ pane.values, pane.list or false, buttons, results }) do
            pane:Remove(child)
        end
        if showing then
            pane:Add(results, listSpec)
            call(pane.values, "Hide")
            call(pane.list, "Hide")
            call(pane.list and pane.list.search, "Hide")
            call(buttons, "Hide")
            call(results, "Show")
        else
            call(results, "Hide")
            pane:Add(pane.values, valuesSpec)
            if pane.list then pane:Add(pane.list, listSpec) end
            pane:Add(buttons, buttonsSpec)
            call(pane.list, "Show")
            pane.valuesSaid = nil
            if pane.built then pane:Refresh() end
        end
        call(pane, "Reflow")
    end

    -- The editor's fields as the player set them. Whose rule it is travels only when
    -- the player changed the box: an untouched box keeps the rule's stored character,
    -- and another character's rule never takes the box's reading at all.
    local function fields()
        local policy = editor.policy and editor.policy:Selected() or "keep_bags"
        local mine = editor.mine and editor.mine:GetChecked() or false
        local thisCharacter = mine
        if state.editing ~= nil and (editingOther() or mine == state.loadedMine) then
            thisCharacter = nil
        end
        return {
            item = state.item, pol = policy,
            n = POLICY_COUNTED[policy] and (editor.count and editor.count:GetValue() or 0) or 0,
            bankKeep = POLICY_PULLS[policy]
                and (editor.bankKeep and editor.bankKeep:GetValue() or 0) or 0,
            thisCharacter = thisCharacter,
        }
    end

    -- The box for the rule in the editor: this character's own words and a click
    -- that works, or — for another character's rule — locked, ticked and saying so.
    local function paintMine()
        local other = editingOther()
        if editor.mine ~= nil and callable(editor.mine.SetWords) then
            local words = TEXT.thisCharacter
            if other then
                -- The alt's own name where its key holds one ("Bankalt only").
                local name = ruleCharacterName(selected())
                words = name and function()
                    return BBB.FormatLabel("WAREHOUSE_SCOPE_OTHER_ONLY", "%s only", name)
                end or TEXT.scopeOther
            end
            editor.mine:SetWords(words)
        end
        local box = editor.mine
        if other and box ~= nil and callable(box.SetReason) then
            -- The kit's greyed check row: the box greys with its words, keeps its edge,
            -- and the hover says why.
            box:SetReason("WAREHOUSE_SCOPE_LOCKED",
                "this rule is for another character; change who it is for while"
                .. " playing that character.")
            box:SetChecked(true)
        elseif state.mineLocked and box ~= nil then
            call(box, "SetReason", nil)
            -- Off the alt's rule and onto a new one: its tick was never this
            -- character's choice.
            if state.editing == nil then box:SetChecked(false) end
        end
        state.mineLocked = other
        return other
    end

    -- The value line's check after a layout pass (defined with the line below).
    local syncValueLine

    -- Each press greys with its reason: no rule picked, or a step past either end of the
    -- order (WarehouseMoveRule clamps, so that press would do nothing).
    local function paintPresses()
        local rule = selected()
        -- An arming stands down once another rule (or none) is selected.
        if state.removeArmed ~= nil and (rule == nil or rule.id ~= state.removeArmed) then
            disarmRemove()
        end
        local index, count = nil, 0
        if rule ~= nil then
            for i, candidate in ipairs(owner:WarehouseRules()) do
                count = i
                if candidate.id == rule.id then index = i end
            end
        end
        for _, name in ipairs({ "remove", "up", "down", "toggle" }) do
            local button = buttons[name]
            if button and callable(button.SetReason) then
                if rule == nil then
                    button:SetReason("WAREHOUSE_PICK_RULE", "pick a rule in the list first.")
                elseif name == "up" and index == 1 then
                    button:SetReason("WAREHOUSE_RULE_FIRST", "this rule is already first.")
                elseif name == "down" and index == count then
                    button:SetReason("WAREHOUSE_RULE_LAST", "this rule is already last.")
                else
                    button:SetReason(nil)
                end
            end
        end
        if buttons.toggle then
            if rule ~= nil and not rule.on then
                buttons.toggle:SetKey("WAREHOUSE_RULE_ON", TEXT.turnOn())
            else
                buttons.toggle:SetKey("WAREHOUSE_RULE_OFF", TEXT.turnOff())
            end
        end
    end

    -- The editor's name for an item. Beside the finder, whose box empties once it hands
    -- an item over, the heading names it, so a name the client has not loaded yet is
    -- waited for and the editor painted again when it comes.
    local function onName() if pane.PaintEditor then pane:PaintEditor() end end
    local function named(itemId)
        local name = editor.finder ~= nil and callable(UI.ItemName) and UI.ItemName(itemId, onName)
            or nil
        return name or itemTitle(itemId)
    end

    --- Paint the editor: the save press's caption, whether the count means anything
    --- for the chosen policy, and the sentence under it.
    function pane:PaintEditor()
        local f = fields()
        if editor.save then
            if state.editing then
                editor.save:SetKey("WAREHOUSE_SAVE_RULE", TEXT.saveRule())
            else
                editor.save:SetKey("WAREHOUSE_ADD_RULE", TEXT.addRule())
            end
        end
        -- The form's heading names what a save does: a new rule, or the rule loaded.
        if editorPanel.heading ~= nil then
            local heading = TEXT.newRule()
            if state.editing and state.item then
                heading = BBB.FormatLabel("WAREHOUSE_EDIT_RULE_HEADING", "Edit rule: %s",
                    BBB.SafeEcho(named(state.item), 64))
            elseif state.item and editor.finder ~= nil then
                heading = BBB.FormatLabel("WAREHOUSE_NEW_RULE_HEADING", "New rule: %s",
                    BBB.SafeEcho(named(state.item), 64))
            end
            editorPanel.heading:SetResolver(function() return heading end)
        end
        call(editor.new, (state.editing or state.item) and "Show" or "Hide")
        -- No item, no rule to add: the press greys and its hover says the one step.
        if editor.save and callable(editor.save.SetReason) then
            if f.item == nil then
                editor.save:SetReason("WAREHOUSE_ADD_NEEDS_ITEM", "Choose an item first.")
            else
                editor.save:SetReason(nil)
            end
        end
        local counted = POLICY_COUNTED[f.pol] and true or false
        call(editor.count, counted and "Show" or "Hide")
        call(editor.countLabel, counted and "Show" or "Hide")
        state.pulls = POLICY_PULLS[f.pol] and true or false
        local other = paintMine()
        if state.refusal ~= nil then
            say(pane.status, state.refusal)
        elseif f.item == nil then
            -- The box's own words say how an item goes in.
            say(pane.status, nil)
        else
            local preview = { pol = f.pol, n = f.n, bankKeep = f.bankKeep }
            local inBags, inBank = owner:WarehouseHeld(f.item)
            local name = BBB.SafeEcho(named(f.item), 64)
            local sentence
            local whose = other and ruleCharacterName(selected()) or nil
            if whose ~= nil then
                -- This character's bags and bank say nothing about what the rule
                -- moves for the character who follows it, named as the box names them.
                sentence = BBB.FormatLabel("WAREHOUSE_PREVIEW_OTHER_NAMED",
                    "%s: %s. This rule is for %s, so nothing moves here.",
                    name, owner:WarehousePolicyText(preview) or "", whose)
            elseif other then
                sentence = BBB.FormatLabel("WAREHOUSE_PREVIEW_OTHER",
                    "%s: %s. This rule is for another character, so nothing moves here.",
                    name, owner:WarehousePolicyText(preview) or "")
            elseif inBank == nil and POLICY_PULLS[f.pol] then
                sentence = BBB.FormatLabel("WAREHOUSE_PREVIEW_BANK_SHUT",
                    "%s: %s. Open your bank to see what that would bring to your bags.",
                    name, owner:WarehousePolicyText(preview) or "")
            else
                local toBank, toBags = wants(preview, inBags or 0, inBank)
                sentence = BBB.FormatLabel("WAREHOUSE_PREVIEW",
                    "%s: %s. As your bags and bank are now, that moves %d to the bank and %d to your bags.",
                    name, owner:WarehousePolicyText(preview) or "", toBank, toBags)
            end
            say(pane.status, sentence)
        end
        -- After the box's words and the save press's caption are this paint's own:
        -- where the box sits is measured from both.
        sizeEditor(state.pulls, layoutEditor(state.pulls))
        call(pane, "Reflow")
        if pane.built then syncValueLine() end
    end

    -- A resized window moves the room the count's row has, so the box's row is decided
    -- again at the new width; the paint's own words and caption stand. The list's
    -- columns follow the same width, and the value line follows them.
    hook(editor, "OnSizeChanged", function()
        if state.pulls == nil then return end
        if sizeEditor(state.pulls, layoutEditor(state.pulls)) then call(pane, "Reflow") end
        if pane.built then
            call(pane, "Reflow")
            syncValueLine()
        end
    end)

    --- An item handed to the editor (dropped, shift-clicked or found): the rule this character
    --- already follows for it is selected, or a new rule starts with it.
    function pane:TakeItem(itemId)
        state.refusal = nil
        local existing = owner:WarehouseRuleFor(itemId)
        if existing ~= nil then
            pane:Edit(existing.id)
            return
        end
        state.editing = nil
        state.item = itemId
        if editor.drop then call(editor.drop, "SetContents", itemTitle(itemId)) end
        pane:Refresh()
    end

    --- Load rule `id` into the editor, or clear it for a new rule (`clear` also forgets
    --- the item in the box).
    function pane:Edit(id, clear)
        state.refusal = nil
        local rule = id and owner:WarehouseRule(id) or nil
        state.editing = rule and rule.id or nil
        state.loadedMine = nil
        if rule ~= nil then
            state.item = rule.item
            if editor.policy and rule.pol then editor.policy:Select(rule.pol) end
            if editor.count then editor.count:SetValue(rule.n or 0, true) end
            if editor.bankKeep then editor.bankKeep:SetValue(rule.bankKeep or 0, true) end
            if editor.mine then editor.mine:SetChecked(rule.char ~= nil) end
            -- What the box said when the rule loaded: `fields` sends the rule's scope
            -- only once the player changes it.
            state.loadedMine = rule.char ~= nil
            if editor.drop and rule.item then
                call(editor.drop, "SetContents", itemTitle(rule.item))
            end
        elseif clear then
            state.item = nil
            if editor.drop then editor.drop:Clear() end
            if editor.finder and editor.finder:Typed() then editor.finder:Clear() end
            if editor.bankKeep then editor.bankKeep:SetValue(0, true) end
            if editor.mine then editor.mine:SetChecked(false) end
        end
        if pane.list and pane.provider and callable(pane.list.SetSelection) then
            local ordinal = state.editing and pane.provider:OrdinalOf(state.editing) or nil
            pane.mirroring = true
            pane.list:SetSelection(ordinal and { ordinal } or {})
            pane.mirroring = nil
        end
        paintPresses()
        pane:PaintEditor()
    end

    --- Save the editor: a new rule, or the changes to the one selected. A refusal
    --- stays in the sentence under the editor; a rule that already stands for the item
    --- is selected so the player can change it.
    function pane:Save()
        if editor.count then call(editor.count.box, "ClearFocus") end
        if editor.bankKeep then call(editor.bankKeep.box, "ClearFocus") end
        local f = fields()
        local ok, code, sentence, standing
        if state.editing then
            ok, code, sentence, standing = owner:WarehouseSetRule(state.editing, f)
        else
            ok, code, sentence, standing = owner:WarehouseAddRule(f)
        end
        if ok then
            if not state.editing then state.editing = ok end
            if f.thisCharacter ~= nil then state.loadedMine = f.thisCharacter end
            state.refusal = nil
            pane:Refresh()
            changed()
            return true
        end
        if code == "duplicate" and standing then pane:Edit(standing) end
        state.refusal = sentence
        pane:PaintEditor()
        return false
    end

    -- Whether the list draws the Value column now. It is the first to drop for width,
    -- and the line that names the values' source, or why there are none, goes with it.
    local function valueShown()
        if pane.provider.columns == RULE_COLUMNS_UNPRICED then return false end
        local list = pane.list
        if list == nil or not callable(list.ColumnShown) then return true end
        return list:ColumnShown("value")
    end

    -- The value line: the one reading every value came from, or each source's
    -- oldest; why there are no values; and the bank's state. Answers whether its age
    -- counts.
    local function paintValues()
        local rows, quotes = pane.rows or {}, pane.quotes or {}
        local lines, ticking = {}, false
        local shown = valueShown()
        pane.valueShown = shown
        if #rows > 0 then
            if shown and #quotes == 0 then
                if pane.closed then lines[#lines + 1] = TEXT.valuesClosed() end
            elseif shown then
                local text, tick, single = owner:FigureAgeSummary(quotes)
                ticking = tick
                if text ~= nil and single then
                    lines[#lines + 1] = BBB.FormatLabel("WAREHOUSE_VALUES_SOURCE",
                        "Value of what you hold: min buyout or market value · %s", text)
                elseif text ~= nil then
                    lines[#lines + 1] = BBB.FormatLabel("WAREHOUSE_VALUES_OLDEST",
                        "Value of what you hold: min buyout or market value · oldest price: %s",
                        text)
                end
            end
            if not pane.bankOpen then lines[#lines + 1] = TEXT.bankShut() end
        end
        -- One fact per line: the values' source and age, and the bank's state. The age
        -- tick asks every second; words that did not move are not said again.
        local text = #lines > 0 and table.concat(lines, "\n") or nil
        local moved = text ~= pane.valuesText or not pane.valuesSaid
        if moved then
            pane.valuesText, pane.valuesSaid = text, true
            -- Its figures are out of sight while the finder's results stand in their place.
            say(pane.values, not pane.resultsShown and text or nil)
        end
        return ticking, moved
    end

    -- The value line after a layout pass: the Value column comes and goes with the
    -- list's width, and the line follows it.
    syncValueLine = function()
        if valueShown() == pane.valueShown then return end
        local ticking = paintValues()
        call(pane, "Reflow")
        if ticking then BBB.TickFigureAges(pane, function() return pane:PaintAges() end) end
    end

    -- The tick's repaint: the value line said again from the figures already read. A
    -- source that closed since (the kill switch) repaints the whole tab instead.
    function pane:PaintAges()
        local first = pane.quotes and pane.quotes[1] or nil
        if first ~= nil and callable(owner.ItemPriceQuote)
            and owner:ItemPriceQuote(first.itemId) == nil then
            pane:Refresh()
            return false
        end
        local ticking, moved = paintValues()
        if moved then call(pane, "Reflow") end
        return ticking
    end

    --- Repaint from the store and the live containers. Figures are read now and go
    --- when the price window closes: the retraction is armed while one shows.
    function pane:Refresh()
        pane.built = true
        local rows, quotes, bankOpen = ruleRows(owner)
        pane.rows, pane.quotes, pane.bankOpen = rows, quotes, bankOpen
        pane.closed = #rows > 0 and #quotes == 0 and not (callable(owner.ItemPriceQuote)
            and rows[1].item ~= nil and owner:ItemPriceQuote(rows[1].item) ~= nil)
        pane.provider.columns = noPricePool(owner) and RULE_COLUMNS_UNPRICED or RULE_COLUMNS
        pane.provider:Fill(rows)
        if pane.list then pane.list:SetProvider(pane.provider) end
        -- SetProvider shows a filterable list's box; the finder's results still hold its place.
        if pane.resultsShown then call(pane.list and pane.list.search, "Hide") end
        if state.editing and pane.provider:OrdinalOf(state.editing) == nil then
            state.editing = nil
        end
        if pane.list and callable(pane.list.SetSelection) then
            local ordinal = state.editing and pane.provider:OrdinalOf(state.editing) or nil
            pane.mirroring = true
            pane.list:SetSelection(ordinal and { ordinal } or {})
            pane.mirroring = nil
        end
        local ticking = paintValues()
        -- Remove, Move up, Move down and Turn off act on a rule: with none they stand
        -- aside rather than wait greyed under "No rules yet".
        call(pane.buttons, (#rows > 0 and not pane.resultsShown) and "Show" or "Hide")
        if #quotes > 0 and callable(UI.ArmPriceRetraction) then
            UI.ArmPriceRetraction(pane, function() pane:Refresh() end, ticking)
        elseif callable(UI.StandDownPriceRetraction) then
            UI.StandDownPriceRetraction(pane)
        end
        if ticking then
            BBB.TickFigureAges(pane, function() return pane:PaintAges() end)
        else
            pane._ageGeneration = (pane._ageGeneration or 0) + 1
        end
        paintPresses()
        pane:PaintEditor()
        return #rows
    end

    --- The count the section's title row shows while this tab is up.
    function pane:MetaText()
        local count = #(pane.rows or {})
        if count == 1 then return BBB.FormatLabel("WAREHOUSE_RULES_ONE", "%d rule", count) end
        return BBB.FormatLabel("WAREHOUSE_RULES_MANY", "%d rules", count)
    end

    --- The pane's own search box, which the host shows only while this tab is up; none
    --- while the finder's results stand in the list's place.
    function pane:SearchBox()
        if pane.resultsShown then return nil end
        return pane.list and pane.list.search or nil
    end

    -- Every show re-reads: the retraction stands down while the tab is hidden, so a window
    -- that ended (or a kill switch thrown) meanwhile would otherwise show stale values.
    hook(pane, "OnShow", function()
        if pane.built then pane:Refresh() end
    end)
    -- An armed Remove does not outlive the tab: a stray press later would delete a rule.
    hook(pane, "OnHide", disarmRemove)

    paintPresses()
    pane:PaintEditor()
    return pane
end

-- ── The one press: the whole move list ──────────────────────────────────────

-- A step's identity for "did the list the player reviewed change": its route and how
-- many it moves.
local function stepSignature(steps)
    local parts = {}
    for i, step in ipairs(steps or {}) do
        parts[i] = ("%s|%s|%s|%s|%d"):format(tostring(step.key), tostring(step.itemKey),
            tostring(step.from), tostring(step.to), tonumber(step.qty) or 0)
    end
    return table.concat(parts, ";")
end

-- The identity a step's row is known by to the confirm kit (the task uid, or a rule's
-- move key), so a refusal recorded under it is said over that row and no other.
local function stepIdent(step)
    if type(step) ~= "table" then return nil end
    return step.taskUid or step.localKey
end

local function stepTotals(steps)
    local qty, stacks = 0, 0
    for _, step in ipairs(steps or {}) do
        qty = qty + (tonumber(step.qty) or 0)
        stacks = stacks + (tonumber(step.stacks) or 1)
    end
    return qty, stacks
end

-- What a plan row still wants moved (`BBB:MoveProgress`: its quantity less what landed)
-- and about how many stacks, read off the source's largest stack where it is open.
-- `largest` caches that read per place for one build.
local function planStepQty(self, row, largest)
    local qty = math.floor(tonumber(row.qty))
    local progress = ask(self, "MoveProgress", row.taskUid)
    if type(progress) == "table" then qty = qty - (tonumber(progress.qty) or 0) end
    if qty <= 0 then return 0, 1 end
    local place = row.from
    if largest[place] == nil then
        largest[place] = ask(self, "MoveEndpointStock", place) or false
    end
    local stock = largest[place]
    local held = stock and stock.byKey and stock.byKey[row.itemKey] or nil
    local size = held and tonumber(held.largest) or 0
    if size <= 0 then return qty, 1 end
    return qty, math.max(1, math.ceil(qty / size))
end

-- The steps a press can work out of `rows`, in order, leaving out rows waiting on the
-- bank, skipped, or finished. Each carries `title`, `itemId` and `ruleId` beside what the
-- run needs, so a surface lists exactly the steps its press runs.
local function stepsFrom(self, rows)
    local sequence = ask(self, "LogisticsPlanSequence")
    local steps, largest = {}, {}
    for _, row in ipairs(rows or {}) do
        local usable = type(row) == "table" and not row.blocked
            and type(row.itemKey) == "string" and (tonumber(row.qty) or 0) > 0
            and (type(row.localKey) == "string" or type(row.taskUid) == "string")
        -- A skip is about task list rows: a rule the player wrote still moves its item.
        if usable and row.origin ~= "local" and (ask(self, "LogisticsIgnored", row.itemKey)
            or ask(self, "LogisticsTaskSkipped", row.key, sequence)
            or ask(self, "LogisticsTicked", row.key, sequence)) then
            usable = false
        end
        local qty, stacks = nil, row.stacks or 1
        if usable then
            qty = math.floor(tonumber(row.qty))
            if type(row.localKey) ~= "string" then qty, stacks = planStepQty(self, row, largest) end
            usable = qty > 0
        end
        if usable then
            steps[#steps + 1] = {
                key = row.key, localKey = row.localKey,
                taskUid = row.localKey == nil and row.taskUid or nil,
                itemKey = row.itemKey, from = row.from, to = row.to,
                qty = qty, stacks = stacks,
                title = row.title, itemId = row.itemId, ruleId = row.ruleId,
            }
        end
    end
    return steps
end

--- The steps one press runs, from nil (the section's whole list, as the Moves tab lists
--- it), "local" (the rules' moves alone, as the bank dock lists; the second and third
--- answers are that read's `info` and rows) or a row list a paint already read. A surface
--- lists and runs the same source, so the player confirms exactly the moves made.
function BBB:WarehouseRunSteps(source)
    if source == "local" then
        local rows, info = self:WarehouseLocalMoves()
        return stepsFrom(self, rows), info, rows
    end
    if type(source) == "table" then return stepsFrom(self, source) end
    return stepsFrom(self, ask(self, "LogisticsRows", "warehouse") or {})
end

-- The sentence a finished or stopped run leaves on the bar.
local function runEndSentence(self, state)
    local reason = state.reason
    if state.status == "done" then
        if state.stacks == 1 then
            return BBB.FormatLabel("WAREHOUSE_RUN_DONE_ONE", "moved one stack of %d.",
                state.moved or 0)
        end
        return BBB.FormatLabel("WAREHOUSE_RUN_DONE", "moved %d items in %d stacks.",
            state.moved or 0, state.stacks or 0)
    end
    if reason == "player_stopped" then
        if state.stacks == 1 then
            return label("WAREHOUSE_RUN_STOPPED_ONE", "stopped as you asked, after one stack.")
        end
        return BBB.FormatLabel("WAREHOUSE_RUN_STOPPED",
            "stopped as you asked, after %d stacks.", state.stacks or 0)
    end
    -- A fight ends the run for good: nothing resumes it, so the line says the press.
    if reason == "in_combat" then
        local stacks = tonumber(state.stacks) or 0
        if stacks == 1 then
            return label("WAREHOUSE_RUN_COMBAT_ONE",
                "the move list stopped after one stack; press Move all once the fight ends.")
        elseif stacks > 1 then
            return BBB.FormatLabel("WAREHOUSE_RUN_COMBAT",
                "the move list stopped after %d stacks; press Move all once the fight ends.",
                stacks)
        end
        return label("WAREHOUSE_RUN_COMBAT_NONE",
            "the move list stopped before moving anything; press Move all once the fight ends.")
    end
    -- The same stop once the fight is over: it still stands until the next run.
    if reason == "combat_over" then
        local stacks = tonumber(state.stacks) or 0
        if stacks == 1 then
            return label("WAREHOUSE_RUN_COMBAT_OVER_ONE",
                "the move list stopped for the fight after one stack; press Move all to finish.")
        elseif stacks > 1 then
            return BBB.FormatLabel("WAREHOUSE_RUN_COMBAT_OVER",
                "the move list stopped for the fight after %d stacks; press Move all to finish.",
                stacks)
        end
        return label("WAREHOUSE_RUN_COMBAT_OVER_NONE",
            "the move list stopped for the fight before moving anything; press Move all to start.")
    end
    if reason == "revalidation_diff" and type(state.diff) == "table" then
        local field = type(state.diff.fields) == "table" and state.diff.fields[1] or nil
        -- The step the run stopped on names the item that moved, where the client has it.
        local step = type(state.steps) == "table" and state.steps[state.index] or nil
        local id = type(step) == "table" and type(step.itemKey) == "string"
            and tonumber(step.itemKey:match("^i:(%d+)")) or nil
        local name = id and itemName(id) or nil
        if field and field.key == "qty" and name ~= nil then
            return BBB.FormatLabel("WAREHOUSE_RUN_CHANGED_NAMED",
                "the amount of %s to move changed from %s to %s. Press Move all to continue.",
                BBB.SafeEcho(name, 64), tostring(field.was), tostring(field.now))
        end
        if field and field.key == "qty" then
            return BBB.FormatLabel("WAREHOUSE_RUN_CHANGED",
                "the amount to move changed from %s to %s. Press Move all to continue.",
                tostring(field.was), tostring(field.now))
        end
        return label("WAREHOUSE_RUN_CHANGED_ITEM",
            "your bags changed during the moves; press Move all to continue.")
    end
    if reason == "unknown" then
        return label("WAREHOUSE_RUN_UNKNOWN",
            "a stack did not land where it was sent, so the list stopped; check your bags and bank.")
    end
    local text = ask(self, "MoveRefusalText", reason)
    if type(text) == "string" then return text end
    return label("WAREHOUSE_RUN_UNKNOWN",
        "a stack did not land where it was sent, so the list stopped; check your bags and bank.")
end

-- The progress sentence while a run works.
local function runProgress(state)
    local _, stacks = stepTotals(state.steps)
    local total = math.max(stacks, state.stacks or 0)
    if total <= 1 then
        return label("WAREHOUSE_RUN_PROGRESS_ONE",
            "moving 1 stack.")
    end
    return BBB.FormatLabel("WAREHOUSE_RUN_PROGRESS",
        "%d of about %d stacks moved.",
        state.stacks or 0, total)
end

local function runSummary(steps)
    local qty, stacks = stepTotals(steps)
    if #steps == 1 and stacks <= 1 then
        return BBB.FormatLabel("WAREHOUSE_RUN_SUMMARY_ONE_STACK", "1 move, one stack of %d", qty)
    end
    if #steps == 1 then
        return BBB.FormatLabel("WAREHOUSE_RUN_SUMMARY_ONE", "1 move, %d items in about %d stacks",
            qty, stacks)
    end
    return BBB.FormatLabel("WAREHOUSE_RUN_SUMMARY_MANY", "%d moves, %d items in about %d stacks",
        #steps, qty, stacks)
end

local RUN_REFUSED = { action_forbidden = true, action_blocked = true }

-- The first move's refusals a second press would only meet again until the player
-- changes something (makes room, moves the item): the press greys under the sentence
-- until a paint finds the move can go. Any other refusal leaves it pressable.
local HELD_REFUSALS = {
    destination_full = true, destination_rejects_item = true,
    destination_unsupported = true, adapter_unsupported = true, plan_inconsistent = true,
}

--- The run press's caption, for a bar that sizes its primary's slot before the press exists.
function BBB.WarehouseRunCaption()
    return TEXT.moveAll()
end

--- The press that runs the whole move list, mounted on `bar`: a `UI.ConfirmButton` whose
--- click re-reads the list (`opts.steps()`, the list the host shows), stops on a
--- difference, then hands it to `BBB:MoveRunBindCommit`. `opts.onRefresh()` hears the run
--- move or end; `opts.note(resolver)` takes the summary. Answers `button`, `stop`, `Paint`.
function BBB.WarehouseRunPress(owner, bar, opts)
    opts = type(opts) == "table" and opts or {}
    if type(bar) ~= "table" or type(bar.slots) ~= "table" or not callable(UI.ConfirmButton) then
        return nil
    end
    local press = { bar = bar }
    local function currentSteps()
        if callable(opts.steps) then
            local ok, steps = pcall(opts.steps)
            return (ok and type(steps) == "table") and steps or {}
        end
        return owner:WarehouseRunSteps()
    end
    local function refresh()
        if callable(opts.onRefresh) then pcall(opts.onRefresh) end
    end
    -- The COMMIT SEAM: never shown, takes no mouse. The run's binder sets its click,
    -- and the press's perform presses it inside the player's own click.
    press.seam = UI.Button(bar, { width = 1, height = 1 })
    call(press.seam, "EnableMouse", false)
    call(press.seam, "Hide")

    -- A plan row's step is ONE task: once its stack landed it is ticked done for the
    -- session, exactly as the per-row press ticks it, so the plan's own row is not
    -- offered again before the next sync. A rule's route needs no tick — the next
    -- reading simply no longer wants it.
    local function tickPlanSteps(state)
        if type(state) ~= "table" or type(state.steps) ~= "table" then return end
        local sequence = ask(owner, "LogisticsPlanSequence")
        for _, step in ipairs(state.steps) do
            if step.origin == "plan" and step.remaining == 0 and step.key ~= nil then
                ask(owner, "SetLogisticsTick", step.key, true, sequence)
            end
        end
    end

    -- The list's context names one move: the confirm kit titles a refusal only over the
    -- identity its press was armed with. `localKey`, never `taskUid`, which the kit reads
    -- as a claim on that task; this press claims none.
    local function runContext(steps)
        return { steps = steps, asOf = frameNow(), localKey = stepIdent(steps and steps[1]) }
    end

    -- A refused run names the move it stopped ON, which is the first only when the
    -- click's own stack was the one refused: read off the run's snapshot and written
    -- into the press's live context before the kit records the refusal from it.
    local function nameRefusedStep(state)
        local ctx = call(press.button, "Context")
        if type(ctx) ~= "table" or type(state.steps) ~= "table" then return end
        local at = state.steps[tonumber(state.index) or 0]
        if type(at) ~= "table" then return end
        for _, step in ipairs(type(ctx.steps) == "table" and ctx.steps or {}) do
            if step.key == at.key then
                ctx.localKey = stepIdent(step) or ctx.localKey
                return
            end
        end
    end

    local function ended(state)
        tickPlanSteps(state)
        if RUN_REFUSED[state.reason] then nameRefusedStep(state) end
        local sentence = function() return runEndSentence(owner, state) end
        -- The register each ending speaks in: a run the bags changed under is a difference
        -- to read (warn), a fight is the fight's state, the rest stand down "Not done".
        local kind, title = "disarmed", nil
        if state.status == "done" then
            kind = "done"
        elseif RUN_REFUSED[state.reason] then
            kind = "refused"
        elseif state.reason == "revalidation_diff" then
            kind, title = "review", UI.DiffTitle
        elseif state.reason == "in_combat" then
            kind = "combat"
        end
        press.said = {
            kind = kind,
            title = title,
            reason = state.reason,
            because = sentence,
            stacks = state.stacks,
        }
        -- The host hears the end first, so the sentence can stand on whatever it
        -- paints next — the guided row, where the client refused the call.
        if callable(opts.onEnded) then pcall(opts.onEnded, state, sentence, press.said.kind) end
        if press.inClick then return end
        local button = press.button
        if button ~= nil then
            call(button, "Settle", state.status == "done" and "confirmed" or "failed",
                RUN_REFUSED[state.reason] and "refused_by_client" or nil)
        end
        refresh()
    end

    -- Whether any bank leg of `steps` reads shut, the way the move adapter reads it
    -- (`BBB:MoveEndpoint`'s own `house_closed`).
    local function bankLegShut(steps)
        for _, step in ipairs(steps or {}) do
            for _, place in ipairs({ step.from, step.to }) do
                if type(place) == "string" and place ~= BAGS then
                    local containers, why = ask(owner, "MoveEndpoint", place)
                    if containers == nil and why == "house_closed" then return true end
                end
            end
        end
        return false
    end

    -- A shut bank met at the click is a state to wait out, not a difference: the press
    -- stands down under the bank's own sentence.
    local function bankShutAtClick(ctx)
        -- Titled for the window, in the player's-move register the section's rows use for
        -- the same fact, never "Not done".
        press.said = { kind = "guided", reason = "house_closed", hold = true,
            because = function()
                return ask(owner, "MoveRefusalText", "house_closed") or TEXT.nothingToMove()
            end,
            title = function() return label("LOGISTICS_TITLE_BANK_CLOSED", "Bank closed") end }
        press.standDown = true
        return false, { reason = "revalidation_raised", fields = {}, context = ctx }
    end

    -- Greys the press under the move adapter's own sentence for `word`, the kit's way
    -- of holding a dead end (the key the sentence is read under, and the sentence).
    local function holdPress(word)
        local text = ask(owner, "MoveRefusalText", word) or TEXT.nothingToMove()
        call(press.button, "SetReason", "MOVE_REFUSAL_" .. tostring(word):upper(), text)
    end

    local function revalidate(ctx)
        press.standDown = nil
        press.ownReview = nil
        local fresh = currentSteps()
        if stepSignature(fresh) ~= stepSignature(ctx and ctx.steps) then
            -- The list emptied because the bank shut under it, not because the bags
            -- moved: its rows now wait on the bank.
            if bankLegShut(ctx and ctx.steps) then return bankShutAtClick(ctx) end
            local was = stepTotals(ctx and ctx.steps)
            local now = stepTotals(fresh)
            return false, { reason = "qty_changed",
                fields = { { key = "qty", was = was, now = now, kind = "count" } },
                context = runContext(fresh) }
        end
        local first = fresh[1]
        if first == nil then return false, { reason = "revalidation_raised", fields = {} } end
        local request = first.localKey and { localKey = first.localKey }
            or { taskUid = first.taskUid }
        local prepared, word = owner:MovePrepare(request)
        if prepared == nil then
            if word == "house_closed" then return bankShutAtClick(ctx) end
            -- The move's own refusal is the line, never "the re-check failed": a full
            -- bank is the commonest reason a list cannot go.
            local hold = HELD_REFUSALS[word] == true
            press.said = { kind = hold and "blocked" or "disarmed", reason = word,
                prepared = true, hold = hold, because = function()
                    return ask(owner, "MoveRefusalText", word) or TEXT.nothingToMove()
                end }
            press.standDown = true
            return false, { reason = "revalidation_raised", fields = {}, context = ctx }
        end
        local _, stacks = stepTotals(fresh)
        press.deadline = math.max(10, stacks * (math.floor(BBB.StoredBound(
            BBB.MOVE_SETTLE_SECONDS, 10)) + 2))
        local bound = owner:MoveRunBindCommit(press.seam, {
            steps = fresh,
            onResult = function(answer) press.answer = answer end,
            onStep = function(state)
                tickPlanSteps(state)
                refresh()
            end,
            onEnd = ended,
        })
        if not bound then return false, { reason = "revalidation_raised", fields = {} } end
        press.said = nil
        return true
    end

    local function perform()
        press.answer = nil
        local handler = call(press.seam, "GetScript", "OnClick")
        if not callable(handler) then return false, "no_perform" end
        press.inClick = true
        local ok = pcall(handler, press.seam, "LeftButton")
        press.inClick = nil
        local answer = press.answer
        if not ok or type(answer) ~= "table" then return false, "commit_failed" end
        if answer.ok ~= true then
            local word = type(answer.refusal) == "table" and answer.refusal.reason or nil
            if RUN_REFUSED[word] then return false, "refused_by_client" end
            return false, word or "commit_failed"
        end
        return true
    end

    press.button = UI.ConfirmButton(bar.slots.primary, {
        family = "move", mechanism = "insecure-call",
        key = "WAREHOUSE_MOVE_ALL", fallback = TEXT.moveAll(),
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        actionBar = bar,
        revalidate = revalidate,
        -- The click re-reads the whole list (`currentSteps`) and stops on any change,
        -- so the age of the arm proves nothing more.
        freshnessFromRevalidate = true,
        stages = { { perform = perform, deadlineFn = function()
            return press.deadline or 10
        end } },
        -- The widget has entered review by the time it reports `blocked`. A refusal the
        -- press met itself replaces the review's words with its own sentence: one a
        -- second press would only meet again (a shut bank, a full one) takes the review
        -- down and greys the press under it; any other leaves it pressable.
        outcome = function(_, result)
            if result ~= "blocked" or not press.standDown then return end
            press.standDown = nil
            local said = press.said
            if said == nil then return end
            if said.hold then
                call(press.button, "Disarm")
                holdPress(said.reason)
            else
                press.ownReview = true
            end
            bar:SetState(said.kind, { becauseResolver = said.because,
                titleResolver = said.title })
        end,
        onRefresh = refresh,
        onMechanismChanged = function()
            if callable(opts.onMechanismChanged) then pcall(opts.onMechanismChanged) end
            refresh()
        end,
    })
    if press.button == nil then return nil end
    -- What the press does, and — while nobody has confirmed the move on this version
    -- of WoW — what happens if the game refuses it: the one place that note is said.
    if callable(UI.AttachTooltip) then
        UI.AttachTooltip(press.button, {
            captionFn = TEXT.moveAll,
            -- The (key, fallback) pair the tooltip resolves at hover time, and the
            -- resolver in TEXT that declares it for the locale scanner.
            bodyKey = "WAREHOUSE_MOVE_ALL_TIP", bodyFallback = TEXT.moveAllTip(),
            -- This hover draws after the press's own, so a greyed press's reason is said
            -- here or nowhere.
            reasonFn = function()
                local why = call(press.button, "Reason")
                if type(why) == "string" and why ~= "" then return why end
                local verdict = ask(owner, "ActionEvidence", "move")
                if verdict == "available" or verdict == "harness_only" then return nil end
                return label("WAREHOUSE_MOVE_ALL_UNVERIFIED",
                    "Move all is untested on this version of WoW. If the game blocks a move, drag the stacks yourself.")
            end,
        })
    end
    press.stop = UI.Button(bar.slots.secondary, {
        kind = "secondary", width = 80, key = "WAREHOUSE_STOP", fallback = TEXT.stop(),
        onClick = function()
            owner:MoveRunStop()
            refresh()
        end,
    })
    call(press.stop, "Hide")

    -- What the press will move, said where the host wants it: the bar's context note, or
    -- the host's own block (the bank dock) handed the resolver, or nil to clear it.
    local function sayNote(resolver)
        if callable(opts.note) then
            pcall(opts.note, resolver)
        elseif resolver ~= nil then
            bar:SetContext({ noteResolver = resolver })
        else
            bar:ClearContext()
        end
    end

    -- A run that stood down on a shut bank says so only while it is shut, a finished run
    -- only over the list it emptied, and a first move the press could not prepare only
    -- while that move still answers the same; every other ending keeps its sentence
    -- until the next run. A fight's stop outlives the fight: once it is over the line
    -- keeps how far the run got and the press that finishes it, under the plain
    -- stand-down title, while there is a move left and a bank open for that press.
    local function saidStillHolds(said, steps)
        if said == nil then return false end
        if said.reason == "house_closed" then
            return bankLegShut(#steps > 0 and steps or { { from = BAGS, to = BANK } })
        end
        if said.kind == "done" then return #steps == 0 end
        if said.prepared then
            local first = steps[1]
            if first == nil then return false end
            local _, word = owner:MovePrepare(first.localKey and { localKey = first.localKey }
                or { taskUid = first.taskUid })
            return word == said.reason
        end
        if said.reason == "in_combat" and not BBB.ActionKit.inCombat("closed") then
            local over = { reason = "combat_over", stacks = said.stacks }
            said.reason, said.kind, said.title = "combat_over", "disarmed", nil
            said.because = function() return runEndSentence(owner, over) end
        end
        if said.reason == "combat_over" and (#steps == 0 or bankLegShut(steps)) then
            return false
        end
        return true
    end

    -- Whether the list this press runs has moves waiting on a shut bank: the rules'
    -- own (`WarehouseLocalMoves`), and — for the window's list, which carries the
    -- plan's moves too — any section row waiting on the bank.
    local function waitsOnBank()
        local rows, info = owner:WarehouseLocalMoves()
        if type(info) == "table" and not info.bankOpen and #rows > 0 then return true end
        if callable(opts.steps) then return false end
        for _, row in ipairs(ask(owner, "LogisticsRows", "warehouse") or {}) do
            if type(row) == "table" and row.blocked and row.reason == "house_closed" then
                return true
            end
        end
        return false
    end

    --- Paint the press for the list as it reads now: a working run keeps it pending with
    --- Stop; an empty list offers nothing; any other is armed with exactly the steps shown.
    --- `paintOpts.bannerSaysBank` / `listSaysEmpty`: the host already says it, so the bar
    --- stays quiet.
    function press:Paint(steps, paintOpts)
        local button = self.button
        local state = owner:MoveRunState()
        local working = type(state) == "table"
            and (state.status == "running" or state.status == "stopping")
        if working then
            if bar:Secondary() ~= self.stop then bar:SetSecondary(self.stop) end
            call(self.stop, "Show")
            sayNote(function() return runSummary(state.steps) end)
            bar:SetState("pending", { becauseResolver = function() return runProgress(state) end })
            -- The bar's progress strip (actionbar-11), moved only here: this paint runs
            -- on each stack's own settle (the run's onStep), never on a timer.
            if callable(bar.SetProgress) then
                local _, stacks = stepTotals(state.steps)
                bar:SetProgress(state.stacks or 0, math.max(stacks, state.stacks or 0, 1))
            end
            return
        end
        if callable(bar.SetProgress) then bar:SetProgress(nil) end
        if bar:Secondary() == self.stop then bar:SetSecondary(nil) end
        call(self.stop, "Hide")
        local phase = call(button, "Phase")
        if phase == "pending" or phase == "blizzard_confirm" then return end
        paintOpts = type(paintOpts) == "table" and paintOpts or {}
        -- Moves the website paused for this addon release: the press is drawn greyed under
        -- the switch's reason whatever the list holds, and the bar says the switch unless
        -- the host's banner already does.
        local off = ask(owner, "LogisticsReleaseOffText", "warehouse")
            or ask(owner, "ActionFamilyReleaseOffText", "move")
        if type(off) == "string" then
            self.ownReview = nil
            call(button, "Disarm")
            call(button, "SetReason", "RELEASE_OFF")
            sayNote(nil)
            if paintOpts.bannerSaysRelease then
                bar:SetState("idle")
            else
                bar:SetState("blocked", { becauseResolver = function() return off end })
            end
            return
        end
        if phase == "review" and stepSignature(steps) == self.reviewed then
            -- The kit's own stop (a difference) stands until the player acts on it; a
            -- refusal the press said over it stands while the move still answers it.
            if not self.ownReview or saidStillHolds(self.said, steps) then return end
            self.ownReview, self.said = nil, nil
            call(button, "Disarm")
        end
        if self.said ~= nil and not saidStillHolds(self.said, steps) then self.said = nil end
        if #steps == 0 then
            call(button, "Disarm")
            -- Greyed beside the bar's own line; a hold or a pause it carried is over.
            call(button, "SetReason", nil)
            call(button, "SetUIEnabled", false)
            sayNote(nil)
            local said = self.said
            local because = said and said.because or nil
            if because == nil and paintOpts.listSaysEmpty then
                -- The host's empty list already says why; the bar stays quiet.
                bar:SetState("idle")
                return
            end
            if because == nil then
                -- Moves waiting on a shut bank are not "nothing".
                if waitsOnBank() then
                    if paintOpts.bannerSaysBank then
                        bar:SetState("idle")
                        return
                    end
                    because = function()
                        return ask(owner, "MoveRefusalText", "house_closed") or TEXT.nothingToMove()
                    end
                end
            end
            bar:SetState(said and said.kind or "disarmed", {
                becauseResolver = because or TEXT.nothingToMove,
                titleResolver = said and said.title or nil })
            return
        end
        self.reviewed = stepSignature(steps)
        -- The arm gives the press back (its SetReason(nil)); a refused arm or a fight
        -- keeps it greyed under its own reason.
        call(button, "SetContext", runContext(steps))
        sayNote(function() return runSummary(steps) end)
        local said = self.said
        if said ~= nil then
            if said.hold then holdPress(said.reason) end
            -- A run a fight ended says that it stopped and what brings it back.
            bar:SetState(said.kind, { titleResolver = said.title,
                becauseResolver = said.because })
        end
    end

    return press
end

-- ── The bank's companion dock ───────────────────────────────────────────────
-- UI/AHDock.lua mounts this beside the bank window: the rules' move list, its one press
-- and the way to the Rules tab. No price: the values live on the Rules tab.

-- Item (icon and hover), both ends of the route, then the count, so a left-aligned word
-- never sits against a right-aligned number.
local DOCK_COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 100 },
    { key = "from", titleId = "FROM", width = 48, sample = function()
        return label("LOGISTICS_PLACE_BAGS", "bags") end, maxWidth = 80, cell = "text",
        priority = 3, dropOrder = 1 },
    { key = "to", titleId = "TO", width = 48, sample = function()
        return label("LOGISTICS_PLACE_BANK", "bank") end, maxWidth = 80, cell = "text" },
    { key = "qty", titleId = "QTY", width = 44, cell = "num", justify = "RIGHT" },
}

local PLACE_WORD = {
    bags = function() return label("LOGISTICS_PLACE_BAGS", "bags") end,
    bank = function() return label("LOGISTICS_PLACE_BANK", "bank") end,
}

local function makeDockProvider()
    local provider = { columns = DOCK_COLUMNS, cache = UI.RowCache(DOCK_COLUMNS),
        rows = {}, index = {} }
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local record = self.rows[id]
        if cells.item then
            cells.item:SetItem(record and tonumber(record.itemId) or nil, nil,
                self.cache:Get(id, "item"))
        end
        if cells.qty then cells.qty:SetNumber(self.cache:Get(id, "qty")) end
        if cells.from then cells.from:SetUntrusted(self.cache:Get(id, "from")) end
        if cells.to then cells.to:SetUntrusted(self.cache:Get(id, "to")) end
    end
    function provider:sort() return false end
    function provider:setFilter() return true end
    function provider:Fill(rows)
        self.rows = rows or {}
        self.cache:InvalidateAll()
        for i, row in ipairs(self.rows) do
            memo(self.cache, i, "item", row.title)
            memo(self.cache, i, "qty", row.qty)
            local from = PLACE_WORD[row.from]
            memo(self.cache, i, "from", from and from() or row.from)
            local word = PLACE_WORD[row.to]
            memo(self.cache, i, "to", word and word() or row.to)
        end
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        return #self.rows
    end
    return provider
end

local DOCK_EVENTS = { "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED",
    "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }

-- A hover over `region` naming how many moves the item lock left out (`count()`), in the words
-- the Destroy page's and Bag space's hovers use; it draws nothing while none is left out.
local function lockHover(parent, region, count)
    if parent == nil or region == nil or not callable(_G.CreateFrame) then return nil end
    local ok, tip = pcall(_G.CreateFrame, "Frame", nil, parent)
    if not ok or type(tip) ~= "table" then return nil end
    call(tip, "SetAllPoints", region)
    call(tip, callable(tip.SetMouseMotionEnabled) and "SetMouseMotionEnabled" or "EnableMouse", true)
    call(tip, "SetScript", "OnEnter", function(self)
        local n = tonumber(count()) or 0
        local gt = rawget(_G, "GameTooltip")
        if n <= 0 or type(gt) ~= "table" or not callable(UI.TooltipLine) then return end
        if not pcall(gt.SetOwner, gt, self, "ANCHOR_TOPLEFT") then return end
        local words = label("ITEM_LOCK_REASON", "Locked")
        if callable(BBB.ItemLockMark) then words = BBB.ItemLockMark(words) end
        UI.TooltipLine(gt, "pair", BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", words, n))
        call(gt, "Show")
    end)
    call(tip, "SetScript", "OnLeave", function(self)
        local gt = rawget(_G, "GameTooltip")
        if type(gt) == "table" and BBB.PlainValue(call(gt, "GetOwner")) == self then
            call(gt, "Hide")
        end
    end)
    call(tip, "Hide")
    return tip
end

local function openRulesTab()
    -- A Warehouse section the player hid is not opened (the press stands greyed, saying so).
    if callable(UI.SectionReachable) and not UI.SectionReachable("warehouse") then return end
    if callable(BBB.ShowUIWindow) and BBB:ShowUIWindow() and callable(UI.WindowFrame) then
        local win = UI.WindowFrame()
        if win and callable(win.Select) then pcall(win.Select, win, "warehouse") end
        if callable(BBB.SelectWarehouseTab) then pcall(BBB.SelectWarehouseTab, BBB, "rules") end
    end
end

local function buildDock(owner, container)
    if not widgetsReady() or not callable(UI.ActionBar) then return false end
    local stack = UI.Stack(container, {
        gap = "sm",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
    })
    if stack == nil then return false end
    container.stack = stack
    local host = stack:Host()
    container.head = UI.TextBlock(host, { maxLines = 2, font = "body", color = "text.mid" })
    stack:Add(container.head, { measure = true })
    -- The dock lists and runs the rules' moves only: its pointer at the task list's
    -- moves, which the Warehouse section lists and runs.
    container.tasks = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    stack:Add(container.tasks, { measure = true })
    -- The empty list says what the last paint found: moves waiting on an unreadable bank,
    -- bags and bank that already match, or rules met with the task list's moves left.
    -- With no rule it says nothing: the head above already says there is none.
    -- No title: the dock's tab says Warehouse. It stands centred in the well it fills.
    container.list = UI.List(host, {
        stateFill = true,
        emptyState = { becauseResolver = function()
            if container.waitsOnBank then
                return ask(owner, "MoveRefusalText", "house_closed") or TEXT.dockNothing()
            end
            if (container.rules or 0) == 0 then return nil end
            if (container.planWaiting or 0) > 0 then return TEXT.dockRulesMet() end
            return TEXT.dockNothing()
        end },
    })
    container.provider = makeDockProvider()
    if container.list then
        stack:Add(container.list, { fill = true, min = 22 + 2 * 20 })
    end
    -- What Move all will move, on two lines of its own: the bar's one-line note beside a
    -- 150-unit press is too narrow for several translations. It and the bar hold the
    -- dock's foot under the list's well.
    container.summary = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    stack:Add(container.summary, { measure = true, pin = "bottom" })
    container.bar = UI.ActionBar(host, { family = "move" })
    -- Pinned as well, for the paint whose summary says nothing and takes no room. A bar
    -- that tells its host its height (`bar:OnHeight`) has the list laid to its top in the
    -- same call; one without it re-flows this stack itself.
    if container.bar then
        stack:Add(container.bar, { measure = true, pin = "bottom" })
        local bar = container.bar
        if type(bar.OnHeight) == "function" then
            pcall(bar.OnHeight, bar, function()
                if stack._barFlowing then return end
                stack._barFlowing = true
                pcall(stack.Reflow, stack)
                stack._barFlowing = nil
            end)
        end
    end
    -- Edit rules sits in the bar's secondary slot beside Move all, so the two presses read
    -- as one control row; a run's Stop takes the slot while it works.
    local editParent = container.bar and container.bar.slots and container.bar.slots.secondary
        or host
    container.edit = UI.Button(editParent, {
        kind = "secondary", width = 110, fit = true, minWidth = 90,
        key = "WAREHOUSE_EDIT_RULES", fallback = TEXT.editRules(),
        onClick = openRulesTab,
    })
    local function offerEdit()
        local bar = container.bar
        if bar ~= nil and container.edit ~= nil and bar:Secondary() == nil then
            bar:SetSecondary(container.edit)
        end
    end

    -- The dock lists exactly what its press runs (`WarehouseRunSteps("local")`); the
    -- plan's moves are listed and run on the window's Moves tab.
    local function dockSteps()
        return (owner:WarehouseRunSteps("local"))
    end

    local function paint()
        local steps, info, rows = owner:WarehouseRunSteps("local")
        steps = type(steps) == "table" and steps or {}
        info = type(info) == "table" and info or { rules = 0, bankOpen = false }
        -- Moves the website paused stay listed, for the player to drag by hand: the bar
        -- says the pause (the dock has no banner) and offers no press.
        local listed = steps
        if info.paused and type(rows) == "table" then listed = rows end
        -- Moves the rules want, waiting on a bank this client cannot read yet, are not
        -- "already match": the empty list says what they wait on instead.
        container.waitsOnBank = #steps == 0 and not info.bankOpen
            and ((type(rows) == "table" and #rows > 0) or (info.pullsWaiting or 0) > 0)
        container.rules = info.rules
        if callable(UI.SectionPress) then UI.SectionPress(container.edit, "warehouse") end
        local planWaiting = ask(owner, "LogisticsTaskListWaiting", "warehouse") or 0
        container.planWaiting = planWaiting
        if planWaiting == 1 then
            say(container.tasks, label("WAREHOUSE_DOCK_TASKS_ONE",
                "Your task list has 1 more move, in the Warehouse section."))
        elseif planWaiting > 1 then
            say(container.tasks, BBB.FormatLabel("WAREHOUSE_DOCK_TASKS",
                "Your task list has %d more moves, in the Warehouse section.", planWaiting))
        else
            say(container.tasks, nil)
        end
        if (info.rules or 0) == 0 then
            say(container.head, TEXT.dockNoRules())
        elseif #listed == 0 then
            -- Nothing to move: the empty list says so, under no count of nothing.
            say(container.head, nil)
        elseif #listed == 1 then
            say(container.head, label("WAREHOUSE_DOCK_HEAD_ONE", "1 move to make at this bank."))
        else
            -- One rule can want several moves (one per stack variant, `share`), so the
            -- rules counted are the distinct ones behind the moves listed.
            local ruleSeen, ruleCount = {}, 0
            for _, step in ipairs(listed) do
                local id = step.ruleId
                if id ~= nil and not ruleSeen[id] then
                    ruleSeen[id] = true
                    ruleCount = ruleCount + 1
                end
            end
            if ruleCount <= 1 then
                say(container.head, BBB.FormatLabel("WAREHOUSE_DOCK_HEAD_ONE_RULE",
                    "%d moves to make at this bank, from 1 rule.", #listed))
            else
                say(container.head, BBB.FormatLabel("WAREHOUSE_DOCK_HEAD",
                    "%d moves to make at this bank, from %d rules.", #listed, ruleCount))
            end
        end
        container.provider:Fill(listed)
        if container.list then container.list:SetProvider(container.provider) end
        -- The rules' moves only locked stacks could make are no row: the count's hover, or the
        -- empty list's, says so.
        container.lockHidden = tonumber(info.lockHidden) or 0
        local lockedOut = container.lockHidden > 0
        if container.headTip == nil then
            container.headTip = lockHover(container.head, container.head,
                function() return container.lockHidden end)
        end
        call(container.headTip, (lockedOut and #listed > 0) and "Show" or "Hide")
        local view = container.list and container.list.stateView
        if container.emptyTip == nil and lockedOut and #listed == 0 and type(view) == "table"
            and view.because ~= nil then
            container.emptyTip = lockHover(view, view.because,
                function() return container.lockHidden end)
        end
        call(container.emptyTip, (lockedOut and #listed == 0) and "Show" or "Hide")
        if container.press == nil and container.bar ~= nil then
            container.press = owner:WarehouseRunPress(container.bar, {
                steps = dockSteps,
                onRefresh = function() container:Repaint() end,
                note = function(resolver)
                    say(container.summary, resolver and resolver() or nil)
                end,
            })
            if container.press ~= nil and container.press.button ~= nil then
                call(container.bar, "SetPrimaryFamily", { container.press.button })
            end
        end
        if container.press ~= nil then
            local mechanism = callable(UI.ConfirmMechanism) and UI.ConfirmMechanism("move")
                or "insecure-call"
            if mechanism == "player-executes" then
                -- The client refused the call: the move list is worked by hand in the
                -- window's Moves tab, which follows each drag.
                call(container.press.button, "Disarm")
                call(container.press.button, "SetUIEnabled", false)
                say(container.summary, nil)
                container.bar:SetState("guided", { becauseResolver = function()
                    return ask(owner, "MoveGuidedText")
                end })
            else
                if container.bar:Primary() ~= container.press.button then
                    container.bar:SetPrimary(container.press.button)
                end
                container.press:Paint(steps, { listSaysEmpty = true })
                -- Nothing to move offers no press (a greyed Move all beside "already
                -- match" read as broken); it comes back with the first move.
                if #steps == 0 and not (type(owner:MoveRunState()) == "table"
                    and owner:MoveRunState().status == "running") then
                    container.bar:SetPrimary(nil)
                end
            end
        end
        offerEdit()
        call(stack, "Reflow")
    end

    function container:Repaint()
        -- Any paint answers a bag event still waiting on the latch below.
        self.bagsDue = nil
        local ok, shown = pcall(self.IsVisible, self)
        if ok and shown == false then
            self.dirty = true
            return false
        end
        self.dirty = nil
        paint()
        return true
    end

    -- A bag event is answered once, on the next frame, unless a paint answers it first:
    -- at the bank during Move all the run repaints the dock on each stack's own settle,
    -- which is the same sweep's event.
    local function answerBags()
        container.bagsArmed = nil
        if container.bagsDue then container:Repaint() end
    end
    local function onDockEvent(_, event)
        if event ~= "BAG_UPDATE_DELAYED" then
            container:Repaint()
            return
        end
        container.bagsDue = true
        if container.bagsArmed then return end
        local after = BBB.ClientAfter
        if callable(after) and after(0, answerBags) then
            container.bagsArmed = true
        else
            container:Repaint()
        end
    end

    -- A lock pressed or released moves what the rules may move, with no bag event.
    if type(BBB.Containers) == "table" and callable(BBB.Containers.onLockChange) then
        BBB.Containers.onLockChange(function() onDockEvent(nil, "BAG_UPDATE_DELAYED") end)
    end
    -- Its own listener, looking only while the dock shows: the moves follow the bags.
    if callable(_G.CreateFrame) then
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if ok and type(frame) == "table" and callable(frame.SetScript) then
            frame:SetScript("OnEvent", onDockEvent)
            for _, event in ipairs(DOCK_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
            container.listener = frame
        end
    end
    call(container, "SetScript", "OnShow", function(self) self:Repaint() end)
    paint()
    return true
end

--- The bank dock's surface entry (UI/AHDock.lua's `Dock:AddSurface` contract).
function BBB:WarehouseDockSurface()
    return {
        tabKey = "WAREHOUSE_DOCK_TAB", tabFallback = TEXT.dockTab(),
        build = function(container) return buildDock(BBB, container) end,
        contentWidth = function() return UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end,
        contentHeight = function() return 300 end,
    }
end
