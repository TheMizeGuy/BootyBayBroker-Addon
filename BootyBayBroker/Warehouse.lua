-- Warehouse.lua — the warehouse menu's own half: the player's rules about what lives
-- in the bags and what lives in the bank, the moves those rules want right now, the
-- Rules tab that edits them, and the one press that works through a move list.
-- MoveAdapter.lua performs each move; Logistics.lua hosts the section and its Moves
-- tab. Owner, 2026-09-25: "warehouse also doesnt do shit" — before this file a move
-- existed only if the website's plan sent one, and with task sync off nothing ever
-- did.
--
-- ── THE RULES ───────────────────────────────────────────────────────────────
--
-- A rule is the player's sentence about one item — "keep 20 in bags, rest to bank" —
-- in five shapes (TSM's warehousing, which is what players who ask for this know):
--
--   keep_bags N    anything in the bags above N goes to the bank
--   stock_bags N   the bags are filled up to N from the bank
--   exact_bags N   both: N in the bags, whichever way that takes
--   all_bank       everything in the bags goes to the bank
--   all_bags       everything in the bank comes to the bags
--
-- `stock_bags`, `exact_bags` and `all_bags` leave at least `bankKeep` in the bank.
-- Rules are ACCOUNT-WIDE by default (the shared profile) and may be limited to "this
-- character only"; for one item a rule for this character beats an account-wide one,
-- so an alt can keep a different number than its main. An item is governed by ONE
-- rule, so it moves ONE way per reading: a rule set cannot move an item into the bank
-- and back out of it, which is why the plan's loop check has nothing to say about a
-- local move.
--
-- AN IN-GAME RULE BEATS THE PLAN for the same item (the accepted default): while task
-- sync is on, Logistics.lua drops the website's move rows for any item a rule here
-- governs (`BBB:WarehouseGoverns`) and says how many it covered.
--
-- ── THE MOVES ───────────────────────────────────────────────────────────────
--
-- `BBB:WarehouseLocalMoves()` reads the live bags and, while it is open, the live bank
-- (MoveAdapter.lua's `MoveEndpointStock`, the same slot reads a move is checked
-- against) and answers one row per item and route: what the rule wants moved, all
-- stacks together. Nothing about inventory is saved: the list is recomputed on every
-- paint, so a move that landed simply drops out of it. With the bank shut the bags'
-- side is still worked out — "these go to the bank" — and every such row waits on the
-- bank; what the bank would send back cannot be known until it opens.
--
-- `BBB:WarehouseLocalAction(key)` re-derives ONE row from the live containers: the
-- rule's live `want` and the next stack's size. MoveAdapter.lua calls it at prepare
-- and again inside the click, so "the rule still wants this" is part of the final
-- check every move passes.
--
-- ── ONE PRESS, THE WHOLE LIST ───────────────────────────────────────────────
--
-- The owner's rule (2026-09-25): at the bank ONE press runs the whole list, each
-- stack only after the previous one settled, never on a timer, stopping on any
-- change. `BBB:WarehouseRunPress` is that press, for the window's Moves tab and for
-- the bank's companion dock alike: a `UI.ConfirmButton` whose click re-reads the list,
-- stops and shows the difference if it moved, and otherwise hands the reviewed list
-- to `BBB:MoveRunBindCommit`, which commits the first stack inside the click and each
-- next one on the last one's settle. A client that refuses the call degrades the
-- family to guided manual (ADDON_ACTION_BLOCKED -> latch -> guided), and the Moves
-- tab then offers the per-row drag it always did.
--
-- ── THE STORE ───────────────────────────────────────────────────────────────
--
--   db.profile.warehouse = { v = 1, seq = <n>, rules = { { id, on, k = "i", item,
--       pol, n, bankKeep?, char? }, ... } }
--
-- Account-wide in the shared profile, billed in Collectors.lua's LOCAL-FIRST block
-- and never read by the helper. PLAYER-AUTHORED: created on the first write (never
-- through AceDB defaults, which the logout sweep strips), at most
-- `BBB.WAREHOUSE_MAX_RULES` rules, a write past that REFUSED with a sentence, and never
-- evicted by anything. `char` is the character key a rule was limited to. `k` is the
-- selector kind; this build writes and matches item rules only, and a rule of a kind
-- it does not know is kept, listed as unreadable, and never matched.
--
-- ── PRICES ──────────────────────────────────────────────────────────────────
--
-- tests/support/price_fence.lua allows THIS file to read prices at the QUOTE tier:
-- the Rules tab values what each rule governs through `BBB:ItemUnitValue` and names
-- the figure's source and age with `BBB:PriceAgeText`, and every figure is gone when
-- the price window closes (`UI.ArmPriceRetraction`) or the kill switch is off.
-- Prices never feed the solver: a window lapsing changes what a row is worth, never
-- what moves. Logistics.lua and the four adapters stay off the list.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION: this file loads before the locale table exists, so every
-- sentence below resolves at CALL time.
local label = BBB.LocaleLabel

-- ── The vocabulary ──────────────────────────────────────────────────────────

local POLICIES = { "keep_bags", "stock_bags", "exact_bags", "all_bank", "all_bags" }
BBB.WAREHOUSE_POLICIES = POLICIES

local POLICY_SET = {}
for _, policy in ipairs(POLICIES) do POLICY_SET[policy] = true end

-- Which policies read a count, and which leave a floor in the bank.
local POLICY_COUNTED = { keep_bags = true, stock_bags = true, exact_bags = true }
local POLICY_PULLS = { stock_bags = true, exact_bags = true, all_bags = true }
local POLICY_PUSHES = { keep_bags = true, exact_bags = true, all_bank = true }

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

-- This character's key for a "this character only" rule. Collectors.lua's own key
-- where the client can say where it is uploading from, and otherwise the realm and
-- name the client reports: a rule is a LOCAL preference and has to work on a client
-- with no upload lane at all (plain Classic Era, Hardcore, China).
local function characterKey(self)
    local key = ask(self, "GetCharacterKey")
    if type(key) == "string" and key ~= "" and #key <= MAX_CHAR_BYTES then return key end
    local name = ask(self, "GetPlayerName")
    local realm = ask(self, "GetRealmName")
    if type(name) ~= "string" or name == "" then return nil end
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

-- Create on the FIRST write, in one place and inside its own pcall: `db.profile` can
-- raise while it is being evaluated (Bridge.lua's `ProfileTable` says why). A section
-- that exists but is not readable is REFUSED rather than replaced: it is the player's
-- own writing, and replacing it would lose every rule in it.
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
            "Your warehouse rules could not be read, so nothing was changed.")
    end,
    full = function()
        return BBB.FormatLabel("WAREHOUSE_REFUSE_FULL",
            "You have %d rules, the most the warehouse keeps. Remove one to add another.",
            math.floor(BBB.StoredBound(BBB.WAREHOUSE_MAX_RULES, 100)))
    end,
    item = function()
        return label("WAREHOUSE_REFUSE_ITEM", "Drag or shift-click an item into the box first.")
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

--- The sentence for a refusal code this file answers, or nil.
function BBB:WarehouseRefusalText(code)
    local text = type(code) == "string" and REFUSAL_TEXT[code] or nil
    return text and text() or nil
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

--- Whether any rule is one this character follows. Logistics.lua asks it to decide
--- whether the Moves tab has a local source at all.
function BBB:WarehouseHasRules()
    return next(governing(self)) ~= nil
end

--- The item ids a rule governs on this character, as a fresh set (`[itemId] = true`).
--- Read ONCE by a caller that asks about many items: Logistics.lua's merge asks it per
--- paint and hands it back to `WarehouseGoverns` for every plan row, rather than every
--- row re-reading every rule.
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

-- The stored index of rule `id`, or nil.
local function indexOf(section, id)
    for index, raw in ipairs(section.rules) do
        if type(raw) == "table" and raw.id == id then return index end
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

--- Add a rule. `fields`: `item` (an item id), `pol` (one of `BBB.WAREHOUSE_POLICIES`),
--- `n` (the count the policy reads), `bankKeep` (optional floor left in the bank) and
--- `thisCharacter` (limit it to this character). Answers the new rule's id, or nil,
--- the refusal code, the sentence to show and — for `duplicate` — the id of the rule
--- already standing. A full store REFUSES; nothing is ever evicted to make room.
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
    return ("W:%d:%s:%s:%s"):format(ruleId, itemKey, from, to)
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

--- The moves the rules want right now, one row per item and route, recomputed from
--- the live containers on every call. Each row: `key` (also its `localKey`),
--- `origin = "local"`, `ruleId`, `itemKey`, `itemId`, `qty` (all stacks together),
--- `stacks` (how many moves that is, near enough to say), `from`, `to`, `title`, and
--- `blocked`/`reason = "house_closed"` while the bank is shut. The second answer:
--- `{ bankOpen, rules, pullsWaiting }` — `pullsWaiting` counts the rules that may want
--- something back from a bank nobody can read yet.
function BBB:WarehouseLocalMoves()
    local rows = {}
    local rules = governing(self)
    local info = { bankOpen = false, rules = 0, pullsWaiting = 0 }
    if next(rules) == nil then return rows, info end
    local bags = stockOf(self, BAGS)
    local bank = stockOf(self, BANK)
    info.bankOpen = bank ~= nil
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
        local routes = routesFor(rule, bags, bank)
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
                blocked = bank == nil or nil,
                reason = bank == nil and "house_closed" or nil,
            }
        end
    end
    return rows, info
end

--- Re-derive ONE move from the live containers: MoveAdapter.lua's prepare and its
--- click both ask this, so "the rule still wants this move" is part of the final
--- check. Answers `{ itemKey, from, to, qty, want, reservedQty = 0, localKey }` —
--- `want` is what the rule wants moved along this route now, `qty` the next stack's
--- share of it — or nil and `rule_gone`, `rule_satisfied` or `house_closed`.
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

--- What one of `itemId` is worth, through the owner's value rule
--- (`BBB:ItemUnitValue`: the cheapest current min buyout, else the market value).
--- Answers copper, the figure's basis and its quote; nil copper where no price source
--- is open, nothing prices the item, or the figure's source and age cannot be stated.
function BBB:WarehouseUnitValue(itemId)
    if not callable(self.ItemUnitValue) then return nil end
    local copper, basis, quote = self:ItemUnitValue(itemId)
    if copper == nil or figureAge(self, quote, basis) == nil then return nil, nil, quote end
    return copper, basis, quote
end

-- ════════════════════════════════════════════════════════════════════════════
-- THE VIEW HALF — the Rules tab, the one press, and the bank's companion dock
-- ════════════════════════════════════════════════════════════════════════════
--
-- Logistics.lua hosts the Warehouse section and its Moves tab; the Rules tab is built
-- here because it is where the values are, and this is the file the price fence lets
-- read them. Every string resolves at call time, every client call is feature-
-- detected, and every figure on screen goes when the price window closes.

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
    emptyBecause = function()
        return label("WAREHOUSE_EMPTY_BECAUSE",
            "Drag an item from your bags into the box above, choose how many to keep"
            .. " in your bags, and press Add rule.")
    end,
    pickItem = function()
        return label("WAREHOUSE_PICK_ITEM",
            "Drag or shift-click an item into the box, then choose what the rule does.")
    end,
    valuesClosed = function()
        return label("WAREHOUSE_VALUES_CLOSED",
            "No auction prices are open right now, so no values are shown.")
    end,
    bankShut = function()
        return label("WAREHOUSE_BANK_SHUT", "Bank counts show while your bank is open.")
    end,
    dockTab = function() return label("WAREHOUSE_DOCK_TAB", "Warehouse") end,
    editRules = function() return label("WAREHOUSE_EDIT_RULES", "Edit rules") end,
    dockNoRules = function()
        return label("WAREHOUSE_DOCK_NO_RULES",
            "No warehouse rules yet. Press Edit rules to say what to keep in your bags.")
    end,
    dockNothing = function()
        return label("WAREHOUSE_DOCK_NOTHING", "Your bags and bank already match your rules.")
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

-- The source-and-age words for the figures on screen (`figures` holds each one's
-- `{ quote, basis }`): `text, ticking, single`. VendorHistory.lua's rule, kept here
-- rather than borrowed so this tab never shows a value without it:
--
-- `single` is true where every figure came from ONE reading — the same source and the
-- same stamp — and `text` is that reading's sentence. Otherwise `text` names, for each
-- kind of source on screen, the age of its OLDEST figure, so every value shown is at
-- most that old and from a source the words name. Readings are told apart by their
-- stamps, never by comparing rendered words: a WoW Forever age counts seconds and
-- every item carries its own. `ticking` is true where any of the words counts.
local function ageSummary(self, figures)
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
                figure.basis == "market" and "market" or nil)
            if ok and type(text) == "string" and text ~= "" then
                parts[#parts + 1] = text
                if tick then ticking = true end
            end
        end
    end
    if #parts == 0 then return nil, false, single end
    return table.concat(parts, "; "), ticking, single
end

-- A counting age is said again once a second while the tab is on screen — the
-- tooltip's own updater. ONE chain per frame, latched by a generation: a repaint starts
-- a new chain, a hidden frame's chain ends, and the OnShow repaint starts the next.
-- `paint` re-says words from the figures already read; it never acts.
local function tickAges(frame, paint)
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

-- The editor's built widths, each the floor its measured caption may widen.
local EDITOR_POLICY_WIDTH, EDITOR_NEW_WIDTH, EDITOR_SAVE_WIDTH = 200, 64, 100
local EDITOR_STEPPER_WIDTH, EDITOR_LABEL_GAP, EDITOR_PRESS_PAD = 104, 8, 12
-- The editor's panel: its padding, and its heading's line.
local EDITOR_PAD, EDITOR_HEAD = 6, 20

-- The columns. Heads the shared catalog does not carry are declared twice, as the
-- ledger's are (UI/ViewLedger.lua says why): the (key, fallback) pair here for the
-- list, and the resolver in TEXT above for the locale scanner.
-- The words first and the figures last, so a left-aligned phrase never sits against
-- a right-aligned amount. Rule and For are as wide as the longest of their words the
-- shipped languages print for a plain rule (the French "fill bags to 40 from bank",
-- the Portuguese "every character"), so a rule's "(off)" is not the part cut; the
-- item, whose icon and hover name it, gives up the width (round-1 hunt LOGI-04 and
-- LOCALE-15).
local RULE_COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 100, sortable = true },
    { key = "rule", titleKey = "WAREHOUSE_COL_RULE", titleFallback = "Rule", width = 236,
        cell = "text", priority = 2 },
    { key = "scope", titleKey = "WAREHOUSE_COL_SCOPE", titleFallback = "For", width = 116,
        cell = "text", priority = 6 },
    { key = "bags", titleKey = "WAREHOUSE_COL_BAGS", titleFallback = "Bags", width = 44,
        cell = "num", justify = "RIGHT", priority = 3 },
    { key = "bank", titleKey = "WAREHOUSE_COL_BANK", titleFallback = "Bank", width = 44,
        cell = "num", justify = "RIGHT", priority = 4 },
    { key = "value", titleKey = "WAREHOUSE_COL_VALUE", titleFallback = "Value",
        cell = "money", priority = 5 },
}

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
    end
    function provider:sort(key, dir)
        local ascending = dir ~= "desc"
        local rows, cache = self.rows, self.cache
        table.sort(self.index, function(a, b)
            local av, bv
            if key == "value" or key == "bags" or key == "bank" then
                av, bv = rows[a][key], rows[b][key]
            elseif key == "item" then
                av, bv = rows[a].name, rows[b].name
            else
                av, bv = cache:Get(a, key), cache:Get(b, key)
            end
            if av == bv then return a < b end
            if av == nil then return false end
            if bv == nil then return true end
            if ascending then return av < bv end
            return av > bv
        end)
        return true
    end
    function provider:setFilter(text)
        local wanted = (type(text) == "string" and text ~= "") and text:lower() or nil
        self.filter = wanted
        local write = 0
        for i = 1, #self.rows do
            local keep = wanted == nil
            if not keep then
                local hay = self.rows[i].name
                keep = type(hay) == "string" and hay:lower():find(wanted, 1, true) ~= nil
            end
            if keep then
                write = write + 1
                self.index[write] = i
            end
        end
        for i = write + 1, #self.index do self.index[i] = nil end
        return true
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
            row.scopeText = TEXT.scopeOther()
        end
        if rule.item ~= nil then
            row.bags = bags and bags.byId[rule.item] and bags.byId[rule.item].total or 0
            row.bank = bank and (bank.byId[rule.item] and bank.byId[rule.item].total or 0) or nil
            local held = (row.bags or 0) + (row.bank or 0)
            if held > 0 then
                local unit, basis, quote = self:WarehouseUnitValue(rule.item)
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
function BBB:WarehouseBuildRulesPane(parent, opts)
    opts = type(opts) == "table" and opts or {}
    if type(parent) ~= "table" or not widgetsReady() then return nil end
    local pane = UI.Stack(parent, {
        gap = "sm",
        point = { { "TOPLEFT", parent, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0 } },
    })
    if pane == nil then return nil end
    local host = pane:Host()
    local rowHeight = themeRow("header", 22)
    local state = { item = nil, editing = nil, refusal = nil }
    pane.state = state
    local owner = self

    local function changed()
        if callable(opts.onChange) then pcall(opts.onChange) end
    end

    -- ── The editor: an item, what to do with it, a count, and whose rule it is ──
    --
    -- ONE GROUP UNDER ITS OWN HEADING (logistics-8): the drop box, the steppers and the
    -- presses stood loose over the list with nothing saying they were one form. The
    -- panel's heading says what the form does now: "New rule", or "Edit rule: <item>"
    -- while a rule is loaded.
    local editorPanel = callable(UI.Panel) and UI.Panel(host, {}) or UI.Frame(host, {})
    pane.editorPanel = editorPanel
    editorPanel.heading = UI.Label(editorPanel, {
        font = "body", color = "text.hi",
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
        width = EDITOR_POLICY_WIDTH, items = items, selected = "keep_bags",
        point = { "TOPRIGHT", editor, "TOPRIGHT", 0, 0 },
        onSelect = function() if pane.PaintEditor then pane:PaintEditor() end end,
    }) or nil
    editor.drop = callable(UI.ItemDropTarget) and UI.ItemDropTarget(editor, {
        height = rowHeight,
        point = { { "TOPLEFT", editor, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", editor, "TOPRIGHT", -206, 0 } },
        onItem = function(itemId) pane:TakeItem(itemId) end,
    }) or nil
    local second = -(rowHeight + 4)
    editor.countLabel = UI.Label(editor, {
        font = "body", color = "text.mid",
        point = { "TOPLEFT", editor, "TOPLEFT", 0, second - 4 },
    })
    if editor.countLabel then editor.countLabel:SetResolver(TEXT.count) end
    editor.count = callable(UI.Stepper) and UI.Stepper(editor, {
        min = 0, max = MAX_KEEP, step = 1, value = 20, width = EDITOR_STEPPER_WIDTH,
        height = rowHeight,
        point = { "TOPLEFT", editor, "TOPLEFT", 46, second },
        onChange = function() if pane.PaintEditor then pane:PaintEditor() end end,
    }) or nil
    -- The box and its words as ONE press (the kit's check row, kit-10): a click on the
    -- words ticks the box, which a label of the editor's own beside a bare box did not.
    editor.mine = callable(UI.CheckBox) and UI.CheckBox(editor, {
        row = true, text = TEXT.thisCharacter, height = 20, fit = true,
        point = { "TOPLEFT", editor, "TOPLEFT", 160, second - 1 },
    }) or nil
    -- The row's words, by the name the editor's measurements read them under.
    editor.mineLabel = editor.mine and editor.mine.text or nil
    -- Clears the editor for a new rule. Offered only while the editor holds something
    -- to clear: "Add rule" beside "New rule" was two creation verbs, and the second
    -- one only emptied the form (logistics-8).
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
        point = { "TOPLEFT", editor, "TOPLEFT", 0, third - 4 },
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

    -- The editor measured in the language it speaks (round-1 hunt LOGI-04): the two
    -- steppers line up one gap past the WIDER of their two labels, so a long "Count"
    -- never runs under the minus press; the box follows the count; and the dropdown
    -- and the two presses are as wide as their widest caption, never under the
    -- widths they were built with. Re-run on every paint, since the save press's
    -- caption changes between Add rule and Save rule.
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
    -- Answers whether the box took the row below the count's (RV-LOGI-01): at the
    -- window's 720-unit floor the presses grown to their captions leave the count's
    -- row too little room for the box's words in most languages, and "another
    -- character" — the one word that explains the lock — ran under the save press.
    -- Below, the box follows the bank floor's stepper where that row shows, and
    -- starts the row where it does not.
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
            -- The field's word shares it with the disclosure mark (the kit's chevron),
            -- so the widest choice is measured with that mark's room beside it: the
            -- German "In Taschen behalten, Rest zur Bank" was cut by 4 units.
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
            if editor.drop ~= nil then
                call(editor.drop, "ClearAllPoints")
                call(editor.drop, "SetPoint", "TOPLEFT", editor, "TOPLEFT", 0, 0)
                call(editor.drop, "SetPoint", "TOPRIGHT", editor, "TOPRIGHT", -(width + 6), 0)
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
            place(editor.mine, pulls and boxX or 0, third - 1)
        else
            place(editor.mine, boxX, second - 1)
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
    pane:Add(pane.status, { measure = true })

    -- ── The list ────────────────────────────────────────────────────────────
    pane.list = UI.List(host, {
        -- The box's hint is the kit's own (UI.SearchBox): the shared sentence where it
        -- fits, one word with the sentence on its hover where it does not.
        search = opts.tabRow ~= nil, searchParent = opts.tabRow, searchWidth = 160,
        searchPoint = opts.tabRow and { "RIGHT", opts.tabRow, "RIGHT", 0, 0 } or nil,
        emptyState = { titleResolver = TEXT.emptyTitle, becauseResolver = TEXT.emptyBecause },
        -- A search that matched no rule says so and offers Clear search: "No rules
        -- yet" over rules the search hid was untrue.
        noMatchState = true,
        onSelectionChanged = function(list)
            if pane.mirroring then return end
            local ok, ids = pcall(list.Selection, list)
            local record = ok and type(ids) == "table" and pane.provider:RowAtOrdinal(ids[1])
                or nil
            pane:Edit(record and record.id or nil)
        end,
    })
    pane.provider = makeRulesProvider()

    -- The value line: the source and age the figures share, and the bank's state.
    -- ABOVE the list, beside the figures it qualifies (logistics-8): under a list that
    -- fills the tab it stood hundreds of units below the last value, where the History
    -- tab says the same kind of line over its table. Three lines: one fact per line, and
    -- the first ("several readings (oldest: …)") folds to two in a translation or at a
    -- larger text size, which cut the bank's sentence, the one that explains the dashes
    -- in the Bank column (the final review's production-9).
    pane.values = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.low" })
    pane:Add(pane.values, { measure = true })
    if pane.list then pane:Add(pane.list, { fill = true, min = 22 + 3 * 20 }) end

    -- ── The presses under the list ──────────────────────────────────────────
    local buttons = UI.Frame(host, { height = rowHeight })
    pane.buttons = buttons
    -- Each press as wide as its own word (never under its built width), each after the
    -- last: "Move down" ran past its 84 units at 1.4x text.
    local last = nil
    local function press(key, text, width, onClick)
        local button = UI.Button(buttons, { kind = "secondary", width = width,
            fit = true, minWidth = width, height = rowHeight, key = key, fallback = text(),
            point = last and { "LEFT", last, "RIGHT", 4, 0 } or { "LEFT", buttons, "LEFT", 0, 0 },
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
    buttons.remove = press("WAREHOUSE_REMOVE_RULE", TEXT.remove, 84, function()
        local rule = selected()
        if rule == nil then return end
        owner:WarehouseRemoveRule(rule.id)
        pane:Edit(nil, true)
        pane:Refresh()
        changed()
    end)
    buttons.up = press("WAREHOUSE_RULE_UP", TEXT.up, 84, function() shift(-1) end)
    buttons.down = press("WAREHOUSE_RULE_DOWN", TEXT.down, 84, function() shift(1) end)
    buttons.toggle = press("WAREHOUSE_RULE_OFF", TEXT.turnOff, 84, function()
        local rule = selected()
        if rule == nil then return end
        owner:WarehouseSetRule(rule.id, { on = not rule.on })
        pane:Refresh()
        changed()
    end)
    pane:Add(buttons, { height = rowHeight })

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
            editor.mine:SetWords(other and TEXT.scopeOther or TEXT.thisCharacter)
        end
        call(editor.mine, "EnableMouse", not other)
        call(editor.mine, "SetAlpha", other and 0.5 or 1)
        if other and editor.mine then
            editor.mine:SetChecked(true)
        elseif state.mineLocked and state.editing == nil and editor.mine then
            -- Off the alt's rule and onto a new one: its tick was never this
            -- character's choice.
            editor.mine:SetChecked(false)
        end
        state.mineLocked = other
        return other
    end

    local function paintPresses()
        local rule = selected()
        for _, name in ipairs({ "remove", "up", "down", "toggle" }) do
            local button = buttons[name]
            if button and callable(button.SetUIEnabled) then button:SetUIEnabled(rule ~= nil) end
        end
        if buttons.toggle then
            if rule ~= nil and not rule.on then
                buttons.toggle:SetKey("WAREHOUSE_RULE_ON", TEXT.turnOn())
            else
                buttons.toggle:SetKey("WAREHOUSE_RULE_OFF", TEXT.turnOff())
            end
        end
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
                    BBB.SafeEcho(itemTitle(state.item), 64))
            end
            editorPanel.heading:SetResolver(function() return heading end)
        end
        call(editor.new, (state.editing or state.item) and "Show" or "Hide")
        local counted = POLICY_COUNTED[f.pol] and true or false
        call(editor.count, counted and "Show" or "Hide")
        call(editor.countLabel, counted and "Show" or "Hide")
        state.pulls = POLICY_PULLS[f.pol] and true or false
        local other = paintMine()
        if state.refusal ~= nil then
            say(pane.status, state.refusal)
        elseif f.item == nil then
            say(pane.status, TEXT.pickItem())
        else
            local preview = { pol = f.pol, n = f.n, bankKeep = f.bankKeep }
            local inBags, inBank = owner:WarehouseHeld(f.item)
            local name = BBB.SafeEcho(itemTitle(f.item), 64)
            local sentence
            if other then
                -- This character's bags and bank say nothing about what the rule
                -- moves for the character who follows it.
                sentence = BBB.FormatLabel("WAREHOUSE_PREVIEW_OTHER",
                    "%s: %s. Another character follows this rule, so it moves nothing here.",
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
    end

    -- A resized window moves the room the count's row has, so the box's row is decided
    -- again at the new width; the paint's own words and caption stand.
    hook(editor, "OnSizeChanged", function()
        if state.pulls == nil then return end
        if sizeEditor(state.pulls, layoutEditor(state.pulls)) then call(pane, "Reflow") end
    end)

    --- An item handed to the editor (dropped or shift-clicked): the rule this character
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
        local f = fields()
        local ok, code, sentence, standing
        if state.editing then
            ok, code, sentence, standing = owner:WarehouseSetRule(state.editing, f)
        else
            ok, code, sentence, standing = owner:WarehouseAddRule(f)
        end
        if ok then
            if not state.editing then state.editing = ok end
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

    -- The value line: the one reading every value came from, or each source's
    -- oldest; why there are no values; and the bank's state. Answers whether its age
    -- counts.
    local function paintValues()
        local rows, quotes = pane.rows or {}, pane.quotes or {}
        local lines, ticking = {}, false
        if #rows > 0 then
            if #quotes == 0 then
                if pane.closed then lines[#lines + 1] = TEXT.valuesClosed() end
            else
                local text, tick, single = ageSummary(owner, quotes)
                ticking = tick
                if text ~= nil and single then
                    lines[#lines + 1] = BBB.FormatLabel("WAREHOUSE_VALUES_SOURCE",
                        "Value: what you hold at min buyout, else market value · %s", text)
                elseif text ~= nil then
                    lines[#lines + 1] = BBB.FormatLabel("WAREHOUSE_VALUES_OLDEST",
                        "Value: what you hold at min buyout, else market value · several readings (oldest: %s)",
                        text)
                end
            end
            if not pane.bankOpen then lines[#lines + 1] = TEXT.bankShut() end
        end
        -- One fact per line: the values' source and age, and the bank's state.
        say(pane.values, #lines > 0 and table.concat(lines, "\n") or nil)
        return ticking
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
        local ticking = paintValues()
        call(pane, "Reflow")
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
        pane.provider:Fill(rows)
        if pane.list then pane.list:SetProvider(pane.provider) end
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
        -- aside rather than wait greyed under "No rules yet" (logistics-8).
        call(pane.buttons, #rows > 0 and "Show" or "Hide")
        if #quotes > 0 and callable(UI.ArmPriceRetraction) then
            UI.ArmPriceRetraction(pane, function() pane:Refresh() end)
        elseif callable(UI.StandDownPriceRetraction) then
            UI.StandDownPriceRetraction(pane)
        end
        if ticking then
            tickAges(pane, function() return pane:PaintAges() end)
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

    --- The pane's own search box, which the host shows only while this tab is up.
    function pane:SearchBox() return pane.list and pane.list.search or nil end

    -- EVERY SHOW RE-READS. The price window's retraction stands down while the tab is
    -- hidden (UI.ArmPriceRetraction), so a window that ended while the addon window
    -- was shut — or the kill switch thrown meanwhile — would otherwise bring the last
    -- values back with an age that stopped counting. The bags and the bank may have
    -- moved meanwhile too.
    hook(pane, "OnShow", function()
        if pane.built then pane:Refresh() end
    end)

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

-- The identity a step's own row is known by to the confirm kit: the task list's uid,
-- or a rule's move key. It is what the section's per-row press arms that row under
-- (Logistics.lua's row context), so a refusal recorded under it is said over that
-- row and no other.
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

-- What a plan row still wants moved and about how many stacks that is. The site sends
-- a plan task as ONE route over as many stacks as it takes, so its step is what the
-- task still wants (`BBB:MoveProgress`: its quantity less what has landed, a /reload
-- included) rather than its whole quantity, and its stack count is read off the
-- source's largest stack where the source is open. `largest` caches that read per
-- place for one build.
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

-- The steps a press can work out of `rows`, in their own order. A row waiting on the
-- bank, one the player skips, and a plan row finished (ticked this session, or moved
-- in full) are left out. A step carries what a list shows of it (`title`, `itemId`,
-- `ruleId`) beside what the run needs, so a surface can list exactly the steps its
-- press runs.
local function stepsFrom(self, rows)
    local sequence = ask(self, "LogisticsPlanSequence")
    local steps, largest = {}, {}
    for _, row in ipairs(rows or {}) do
        local usable = type(row) == "table" and not row.blocked
            and type(row.itemKey) == "string" and (tonumber(row.qty) or 0) > 0
            and (type(row.localKey) == "string" or type(row.taskUid) == "string")
        if usable and ask(self, "LogisticsIgnored", row.itemKey) then usable = false end
        if usable and row.origin ~= "local" and ask(self, "LogisticsTicked", row.key, sequence) then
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

--- The steps ONE press runs, from one of three sources:
---   * nil — the Warehouse section's whole move list, a rule's rows and the plan's
---     (`LogisticsRows("warehouse")`), which is what the window's Moves tab lists;
---   * "local" — the rules' own moves alone (`WarehouseLocalMoves`), which is what the
---     bank dock lists; the second and third answers are that read's `info` and rows;
---   * a row list — the rows a paint already read, so one paint builds its steps once.
--- A surface lists and runs ONE of these, and its press revalidates against the same
--- one: a list and a press on different sources would have the player confirm moves
--- that differ from the ones the press makes.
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
    if reason == "revalidation_diff" and type(state.diff) == "table" then
        local field = type(state.diff.fields) == "table" and state.diff.fields[1] or nil
        -- The step the run stopped on names the item that moved, where the client
        -- has its name: a list of several items otherwise leaves the player to guess
        -- which one to look at (round-1 hunt LOGI-12).
        local step = type(state.steps) == "table" and state.steps[state.index] or nil
        local id = type(step) == "table" and type(step.itemKey) == "string"
            and tonumber(step.itemKey:match("^i:(%d+)")) or nil
        local name = id and itemName(id) or nil
        if field and field.key == "qty" and name ~= nil then
            return BBB.FormatLabel("WAREHOUSE_RUN_CHANGED_NAMED",
                "your %s changed while the list worked (%s wanted, now %s); press Move all to go on.",
                BBB.SafeEcho(name, 64), tostring(field.was), tostring(field.now))
        end
        if field and field.key == "qty" then
            return BBB.FormatLabel("WAREHOUSE_RUN_CHANGED",
                "your bags changed while the list worked (%s wanted, now %s); press Move all to go on.",
                tostring(field.was), tostring(field.now))
        end
        return label("WAREHOUSE_RUN_CHANGED_ITEM",
            "your bags changed while the list worked; press Move all to go on.")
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
            "moving the one stack; the list ends when it lands.")
    end
    return BBB.FormatLabel("WAREHOUSE_RUN_PROGRESS",
        "moving: %d of about %d stacks done; each goes when the last one lands.",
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

--- The press that runs the whole move list, mounted on `bar` (a UI.ActionBar): a
--- `UI.ConfirmButton` whose click re-reads the list and stops on a difference, then
--- hands the reviewed list to `BBB:MoveRunBindCommit`. Shared by the window's Moves
--- tab and the bank's dock. `opts.onRefresh()` is told when the run moved on or ended.
--- `opts.steps()` answers the list the host SHOWS, re-read at the click — the whole
--- section's by default (`WarehouseRunSteps()`), the rules' alone for the dock — and
--- the host paints the press with that same list, so what the player reviewed is what
--- the click compares against and runs. `opts.note(resolver)`, where given, is where the
--- summary of that list is said instead of the bar's context note (nil clears it).
--- Answers the press: `button`, `stop`, and `Paint(steps)` for each repaint.
function BBB:WarehouseRunPress(bar, opts)
    opts = type(opts) == "table" and opts or {}
    if type(bar) ~= "table" or type(bar.slots) ~= "table" or not callable(UI.ConfirmButton) then
        return nil
    end
    local owner = self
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

    -- THE LIST'S CONTEXT NAMES ONE MOVE. The confirm kit records a refusal under the
    -- identity its press was armed with and titles "The game refused that" only over
    -- that identity; a context of `{ steps, asOf }` alone named none, so one refused
    -- Move all put that title over every row of the list the section then worked by
    -- hand, until a move was confirmed. `localKey`, never `taskUid`: the kit reads a
    -- task uid as a claim on that task (its single-flight arm and its unknown latch),
    -- and this press claims no one task. It starts as the move the run begins with.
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
        -- The register each ending speaks in (logistics-3): a run the bags changed
        -- under is a difference to read ("Something changed", warn), a fight is the
        -- fight's own state, and only the rest stand down as "Not done".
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

    -- A shut bank met at the click is a STATE to wait out, not a difference: the
    -- press stands down under the bank's own sentence (the outcome below) instead of
    -- a review of "that listing is no longer there", which is the auction house's
    -- word and names nothing a move had (round-1 hunt LOGI-02).
    local function bankShutAtClick(ctx)
        -- Titled for the window, in the player's-move register the section's rows use
        -- for the same fact (journey-5), never "Not done".
        press.said = { kind = "guided", reason = "house_closed", because = function()
            return ask(owner, "MoveRefusalText", "house_closed") or TEXT.nothingToMove()
        end, title = function() return label("LOGISTICS_TITLE_BANK_CLOSED", "Bank closed") end }
        press.standDown = true
        return false, { reason = "revalidation_raised", fields = {}, context = ctx }
    end

    local function revalidate(ctx)
        press.standDown = nil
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
            press.said = { kind = "disarmed", reason = word, because = function()
                return ask(owner, "MoveRefusalText", word) or TEXT.nothingToMove()
            end }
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
        stages = { { perform = perform, deadlineFn = function()
            return press.deadline or 10
        end } },
        -- The widget has entered review by the time it reports `blocked`; a shut bank
        -- takes that review back down under its own sentence.
        outcome = function(_, result)
            if result ~= "blocked" or not press.standDown then return end
            press.standDown = nil
            call(press.button, "Disarm")
            call(press.button, "SetUIEnabled", false)
            local said = press.said
            if said ~= nil then
                bar:SetState(said.kind, { becauseResolver = said.because,
                    titleResolver = said.title })
            end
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
            reasonFn = function()
                local verdict = ask(owner, "ActionEvidence", "move")
                if verdict == "available" or verdict == "harness_only" then return nil end
                return label("WAREHOUSE_MOVE_ALL_UNVERIFIED",
                    "Nobody has confirmed moves on this version of WoW yet. If the game refuses one, the list becomes moves you make by hand.")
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

    -- What the press will move, said where the host wants it: the bar's one-line
    -- context note by default, or — for a host whose bar leaves that note too little
    -- room (the bank dock, round-1 hunt LOGI-11) — the host's own block, handed the
    -- resolver, or nil to clear it.
    local function sayNote(resolver)
        if callable(opts.note) then
            pcall(opts.note, resolver)
        elseif resolver ~= nil then
            bar:SetContext({ noteResolver = resolver })
        else
            bar:ClearContext()
        end
    end

    -- A run that stood down on a STATE says so only while that state holds: a bank
    -- open again, or combat over, is a list to press again, and its sentence would
    -- otherwise stand under an armed press until the next run (round-1 hunt LOGI-05).
    -- Every other ending keeps its sentence until the next run says another.
    local function saidStillHolds(said, steps)
        if said == nil then return false end
        if said.reason == "house_closed" then
            return bankLegShut(#steps > 0 and steps or { { from = BAGS, to = BANK } })
        end
        if said.reason == "in_combat" then
            local fn = _G.InCombatLockdown
            if not callable(fn) then return true end
            local ok, fighting = pcall(fn)
            return not ok or fighting and true or false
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

    --- Paint the press for the list as it reads now: a run still working keeps its
    --- press pending and offers Stop; an empty list offers nothing and says so; any
    --- other list is armed with exactly the steps the player is looking at.
    --- `paintOpts.bannerSaysBank`: the host's banner already tells the player to open
    --- the bank, so a list waiting on it leaves the bar without a second sentence.
    --- `paintOpts.listSaysEmpty`: the host's empty list says why nothing is listed, so
    --- an empty list leaves the bar idle (a run's own ending still speaks).
    function press:Paint(steps, paintOpts)
        local bar = self.bar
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
        if phase == "review" and stepSignature(steps) == self.reviewed then return end
        if self.said ~= nil and not saidStillHolds(self.said, steps) then self.said = nil end
        if #steps == 0 then
            call(button, "Disarm")
            call(button, "SetUIEnabled", false)
            sayNote(nil)
            local said = self.said
            local because = said and said.because or nil
            if because == nil and type(paintOpts) == "table" and paintOpts.listSaysEmpty then
                -- The host's empty list already says why there is nothing to press (the
                -- bank dock's): the bar stays quiet rather than say it a second time
                -- (round-1 hunt LOGI-17).
                bar:SetState("idle")
                return
            end
            if because == nil then
                -- Moves waiting on a shut bank are not "nothing".
                if waitsOnBank() then
                    if type(paintOpts) == "table" and paintOpts.bannerSaysBank then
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
        -- The arm itself gives the press back (its SetReason(nil)); a press it refused
        -- (another surface holds the task) or a fight keeps greyed under its own
        -- reason, which a SetUIEnabled(true) here used to overrule.
        call(button, "SetContext", runContext(steps))
        sayNote(function() return runSummary(steps) end)
        local said = self.said
        if said ~= nil then
            -- A fight says its own line ("this comes back when the fight ends").
            bar:SetState(said.kind, { titleResolver = said.title,
                becauseResolver = said.kind ~= "combat" and said.because or nil })
        end
    end

    return press
end

-- ── The bank's companion dock ───────────────────────────────────────────────
--
-- UI/AHDock.lua mounts this beside the bank window: the move list the rules want
-- right now, the one press that works through it, and the way to the Rules tab. It
-- shows no price: the values live on the Rules tab, where they can say their source.

-- Where the stack goes beside its name, and the count last, so a left-aligned word
-- never sits against a right-aligned number.
-- The item with its icon and hover, and both ends of the route, as the window's Moves
-- tab lists them (logistics-12): a dock that said only where a stack went left the
-- player to work out where it came from.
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

local function openRulesTab()
    if callable(BBB.ShowUIWindow) and BBB:ShowUIWindow() and callable(UI.WindowFrame) then
        local win = UI.WindowFrame()
        if win and callable(win.Select) then pcall(win.Select, win, "warehouse") end
        if callable(BBB.SelectWarehouseTab) then pcall(BBB.SelectWarehouseTab, BBB, "rules") end
    end
end

local function buildDock(self, container)
    if not widgetsReady() or not callable(UI.ActionBar) then return false end
    local owner = self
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
    -- The empty list says what the last paint found: moves waiting on a bank this
    -- client cannot read yet, or bags and bank that already match the rules. No
    -- title: the dock's own tab already says Warehouse (round-1 hunt LOGI-17).
    container.list = UI.List(host, {
        emptyState = { becauseResolver = function()
            if container.waitsOnBank then
                return ask(owner, "MoveRefusalText", "house_closed") or TEXT.dockNothing()
            end
            return TEXT.dockNothing()
        end },
    })
    container.provider = makeDockProvider()
    if container.list then stack:Add(container.list, { fill = true, min = 22 + 2 * 20 }) end
    -- What Move all will move, on two lines of its own: the bar's context note is one
    -- line beside a 150-unit press, which the German, Spanish, Portuguese and Russian
    -- summaries run past (round-1 hunt LOGI-11).
    container.summary = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    stack:Add(container.summary, { measure = true })
    container.bar = UI.ActionBar(host, { family = "move" })
    if container.bar then stack:Add(container.bar, { measure = true }) end
    -- Edit rules beside Move all, on the bar's own row (logistics-12): on a foot row of
    -- its own under the bar the dock's two presses read as two separate controls. It is
    -- the bar's secondary, which sits against the primary on row 1 in the dock's 356
    -- units (a quiet press there gives way to a context line this dock never shows, and
    -- dropped to row 2). While a run works, its Stop takes the slot.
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

    -- THE DOCK LISTS EXACTLY WHAT ITS PRESS RUNS: the rules' own moves, as run steps
    -- (`WarehouseRunSteps("local")`), which the list shows, the press is painted with
    -- and the click revalidates against. The window's Moves tab is where the plan's
    -- moves are listed and run beside the rules'; a dock that showed the rules' list
    -- while its press ran the merged one had the player confirm moves it never showed.
    local function dockSteps()
        return (owner:WarehouseRunSteps("local"))
    end

    local function paint()
        local steps, info, rows = owner:WarehouseRunSteps("local")
        steps = type(steps) == "table" and steps or {}
        info = type(info) == "table" and info or { rules = 0, bankOpen = false }
        -- Moves the rules want, waiting on a bank this client cannot read yet, are not
        -- "already match": the empty list says what they wait on instead.
        container.waitsOnBank = #steps == 0 and not info.bankOpen
            and ((type(rows) == "table" and #rows > 0) or (info.pullsWaiting or 0) > 0)
        if (info.rules or 0) == 0 then
            say(container.head, TEXT.dockNoRules())
        elseif #steps == 0 then
            -- Nothing to move: the empty list says so, under no count of nothing.
            say(container.head, nil)
        elseif #steps == 1 then
            say(container.head, label("WAREHOUSE_DOCK_HEAD_ONE", "1 move to make at this bank."))
        else
            -- One rule can want several moves (one per stack variant, `share`), so the
            -- rules counted are the distinct ones behind the moves listed.
            local ruleSeen, ruleCount = {}, 0
            for _, step in ipairs(steps) do
                local id = step.ruleId
                if id ~= nil and not ruleSeen[id] then
                    ruleSeen[id] = true
                    ruleCount = ruleCount + 1
                end
            end
            if ruleCount <= 1 then
                say(container.head, BBB.FormatLabel("WAREHOUSE_DOCK_HEAD_ONE_RULE",
                    "%d moves to make at this bank, from 1 rule.", #steps))
            else
                say(container.head, BBB.FormatLabel("WAREHOUSE_DOCK_HEAD",
                    "%d moves to make at this bank, from %d rules.", #steps, ruleCount))
            end
        end
        container.provider:Fill(steps)
        if container.list then container.list:SetProvider(container.provider) end
        if container.press == nil and container.bar ~= nil then
            container.press = owner:WarehouseRunPress(container.bar, {
                steps = dockSteps,
                onRefresh = function() container:Repaint() end,
                note = function(resolver)
                    say(container.summary, resolver and resolver() or nil)
                end,
            })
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
                -- Nothing to move is no press to offer: a greyed gold Move all beside
                -- "your bags and bank already match" read as a control that broke. The
                -- press comes back with the first move to make.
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
        local ok, shown = pcall(self.IsVisible, self)
        if ok and shown == false then
            self.dirty = true
            return false
        end
        self.dirty = nil
        paint()
        return true
    end

    -- Its own listener, looking only while the dock shows: the moves follow the bags.
    if callable(_G.CreateFrame) then
        local ok, frame = pcall(_G.CreateFrame, "Frame")
        if ok and type(frame) == "table" and callable(frame.SetScript) then
            frame:SetScript("OnEvent", function() container:Repaint() end)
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
