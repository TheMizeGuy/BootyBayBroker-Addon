-- The Warehouse, Mail, Vendor and Destroy sections: their rows, their view and the session's ticks.
-- It acts only through each adapter's own click binder. The only money it shows is the selected
-- row's.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- A resolver, never a resolved string: this file loads before the locale table exists.
local label = BBB.LocaleLabel

-- ── The kill switch ─────────────────────────────────────────────────────────
--
-- `AppData.lua` loads last and can set this to false. A switched-off section still lists its tasks
-- and says why.
if BBB.LOGISTICS_ENABLED == nil then BBB.LOGISTICS_ENABLED = true end

-- ── The four sections ───────────────────────────────────────────────────────
--
-- The ids `UI/Window.lua` knows; it refuses any other.
local SECTIONS = { "warehouse", "mail", "vendor", "destroy" }

local SECTION_OF_KIND = {
    move = "warehouse", mail = "mail", vendor = "vendor", destroy = "destroy",
}
local KIND_OF_SECTION = {
    warehouse = "move", mail = "mail", vendor = "vendor", destroy = "destroy",
}
local SECTION_FAMILIES = {
    warehouse = { "move" },
    mail = { "mail" },
    vendor = { "vendor_sell", "vendor_buy" },
    destroy = { "destroy" },
    byFamily = { move = "warehouse", mail = "mail", vendor_sell = "vendor",
        vendor_buy = "vendor", destroy = "destroy" },
}

BBB.LOGISTICS_SECTIONS = SECTIONS

-- ── The states ──────────────────────────────────────────────────────────────
--
-- Those of `LogisticsState` that replace the list. The others keep it and speak through the banner.
local STATE_VARIANT = {
    empty = "empty",
    ["no-plan"] = "empty",
    ["no-sync-lane"] = "unsupported",
}

-- ── The refusal vocabulary ──────────────────────────────────────────────────
--
-- Must cover every code in `BBB.WORKFLOW_ACTION_BLOCK_REASONS` and
-- `BBB.WORKFLOW_RULE_BLOCK_REASONS`. Each key and fallback stay literals in one call, the only form
-- the locale test can read.
local BLOCKED_TEXT = {
    plan_stale = function()
        return label("LOGISTICS_BLOCKED_PLAN_STALE",
            "your task list is out of date; the next one from the desktop app can load on its own,"
            .. " or right away after a reload.")
    end,
    schema_unsupported = function()
        return label("LOGISTICS_BLOCKED_SCHEMA_UNSUPPORTED",
            "the addon does not understand that task yet; update the addon.")
    end,
    validation_failed = function()
        return label("LOGISTICS_BLOCKED_VALIDATION_FAILED",
            "that task failed the addon's checks, so it is not offered.")
    end,
    adapter_disabled = function()
        return label("LOGISTICS_BLOCKED_ADAPTER_DISABLED",
            "this action is switched off in the addon.")
    end,
    adapter_unsupported = function()
        return label("LOGISTICS_BLOCKED_ADAPTER_UNSUPPORTED",
            "this version of WoW does not offer what that action needs.")
    end,
    wrong_generation = function()
        return label("LOGISTICS_BLOCKED_WRONG_GENERATION",
            "this auction house is not the one that task was built for.")
    end,
    wrong_realm = function()
        return label("LOGISTICS_BLOCKED_WRONG_REALM",
            "that task belongs to another realm.")
    end,
    wrong_character = function()
        return label("LOGISTICS_BLOCKED_WRONG_CHARACTER",
            "that task belongs to another character.")
    end,
    house_closed = function()
        return label("LOGISTICS_BLOCKED_HOUSE_CLOSED",
            "the window that action needs is not open.")
    end,
    in_combat = function()
        return label("LOGISTICS_BLOCKED_IN_COMBAT", "not while you are in combat.")
    end,
    client_refused = function()
        return label("LOGISTICS_BLOCKED_CLIENT_REFUSED",
            "the game refused this, so do it yourself.")
    end,
    throttled = function()
        return label("LOGISTICS_BLOCKED_THROTTLED",
            "the auction house is busy with another sweep; try again shortly.")
    end,
    action_forbidden = function()
        return label("LOGISTICS_BLOCKED_ACTION_FORBIDDEN",
            "the game does not let addons do this; do it yourself and this list updates.")
    end,
    action_blocked = function()
        return label("LOGISTICS_BLOCKED_ACTION_BLOCKED",
            "the game blocked this; do it yourself and this list updates.")
    end,
}

--- Nil for a code this build has no sentence for: never show a player the raw code. `family` lets a
--- switched-off row name the website's pause.
function BBB:LogisticsBlockedText(code, family, character)
    local entry = type(code) == "string" and BLOCKED_TEXT[code] or nil
    if not entry then return nil end
    -- Name the other character only when the player's own name was read and differs: the check also
    -- refuses the player's own task when their name could not be read.
    if code == "wrong_character" and type(character) == "string" then
        local name = BBB.SafeEcho(character, 64)
        if name:find("%S") then
            local okName, player = pcall(self.GetPlayerName, self)
            local own = (name:match("^([^%-]+)%-") or name):match("^%s*(.-)%s*$")
            if not okName or type(player) ~= "string"
                or BBB.FoldCase(own) == BBB.FoldCase(player) then
                return label("UI_TASKS_BLOCKED_BECAUSE", "this task cannot run here.")
            end
            return BBB.FormatLabel("LOGISTICS_NAMED_WRONG_CHARACTER",
                "that task belongs to %s.", name)
        end
    end
    -- Where every family of the section is off, the banner already gives the reason, so the row
    -- only says it is paused.
    if code == "adapter_disabled" and family ~= nil
        and type(self.ActionFamilyReleaseOff) == "function" then
        local ok, off = pcall(self.ActionFamilyReleaseOff, self, family)
        if ok and off == true then
            local sectionId = SECTION_FAMILIES.byFamily[family]
            local whole = true
            if BBB.LOGISTICS_ENABLED ~= false and type(self.ActionFamilyEnabled) == "function" then
                for _, other in ipairs(SECTION_FAMILIES[sectionId] or {}) do
                    local fine, enabled = pcall(self.ActionFamilyEnabled, self, other)
                    if fine and enabled == true then whole = false end
                end
            end
            if whole or type(self.LogisticsReleaseOffText) ~= "function" then
                return label("LOGISTICS_PAUSED_ROW", "this is paused for now.")
            end
            return self:LogisticsReleaseOffText(sectionId)
        end
    end
    return entry()
end

-- ── The tick store ──────────────────────────────────────────────────────────
--
-- For this session and this task list only: a new plan sequence empties it. A move ticks under its
-- `moveUid` where it has one, else its `taskUid`.
local ticks = { sequence = nil, rows = {}, selected = {}, skipped = {} }

local function tickRows(sequence)
    if ticks.sequence ~= sequence then
        ticks.sequence = sequence
        ticks.rows = {}
        ticks.selected = {}
        ticks.skipped = {}
    end
    return ticks.rows
end

--- Skips that one task, never its item.
function BBB:LogisticsTaskSkipped(key, sequence)
    if type(key) ~= "string" then return false end
    tickRows(sequence)
    return ticks.skipped[key] == true
end

function BBB:SetLogisticsTaskSkipped(key, on, sequence)
    if type(key) ~= "string" then return false end
    tickRows(sequence)
    ticks.skipped[key] = on and true or nil
    return ticks.skipped[key] == true
end

function BBB:LogisticsTicked(key, sequence)
    if type(key) ~= "string" then return false end
    return tickRows(sequence)[key] == true
end

function BBB:SetLogisticsTick(key, on, sequence)
    if type(key) ~= "string" then return false end
    local rows = tickRows(sequence)
    rows[key] = on and true or nil
    return rows[key] == true
end

function BBB:LogisticsSelected(sectionId, sequence)
    tickRows(sequence)
    return ticks.selected[sectionId]
end

-- ── The player's "skip always" list ─────────────────────────────────────────
--
-- Kept per market in `db.profile`, outside the AceDB defaults, because the logout sweep strips a
-- value equal to its default. The markets of one side read as one list (`BBB:SideMarkets`). The
-- entries are the player's own choices, so a full list refuses a new one and never drops an old one.
-- Each stores the sequence number it was written at.
BBB.LOGISTICS_MAX_IGNORED = BBB.LOGISTICS_MAX_IGNORED or 200
BBB.LOGISTICS_MAX_IGNORED_MARKETS = BBB.LOGISTICS_MAX_IGNORED_MARKETS or 16

-- A longer key is refused, not truncated: a truncated key could name a different item.
local MAX_IGNORED_KEY_BYTES = 128

-- Nil on Retail and WoW Forever until the realm is known. A skip pressed before that is held in
-- `ignoredHeld` for the session and written once it is.
local function ignoredScope(self)
    local reader = type(self.KnownMarketKey) == "function" and self.KnownMarketKey
        or self.GetMarketKey
    if type(reader) ~= "function" then return nil end
    local ok, key = pcall(reader, self)
    if not ok or type(key) ~= "string" or key == "" then return nil end
    return key
end

local ignoredHeld = { keys = {}, order = {} }

function ignoredHeld.on(self)
    return type(self.KnownMarketKey) == "function"
end

function ignoredHeld.put(key, on)
    if on then
        if ignoredHeld.keys[key] then return end
        ignoredHeld.keys[key] = true
        ignoredHeld.order[#ignoredHeld.order + 1] = key
        return
    end
    ignoredHeld.keys[key] = nil
    for index = #ignoredHeld.order, 1, -1 do
        if ignoredHeld.order[index] == key then table.remove(ignoredHeld.order, index) end
    end
end

local function ignoredSection(self)
    if type(self.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(self.ProfileTable, self, "logistics")
    if not ok or type(section) ~= "table" then return nil end
    return section
end

-- `db.profile` can raise, and the callers are a click handler and a slash command.
local function ignoredSectionForWrite(self)
    local section = ignoredSection(self)
    if section == nil then
        local db = self.db
        if type(db) ~= "table" then return nil end
        local ok = pcall(function() db.profile.logistics = {} end)
        if not ok then return nil end
        section = ignoredSection(self)
        if section == nil then return nil end
    end
    if type(section.ignored) ~= "table" then
        local ok = pcall(function() section.ignored = {} end)
        if not ok then return nil end
    end
    if type(section.ignored) ~= "table" then return nil end
    return section, section.ignored
end

-- The rows of every market on the player's side, this one first, and the store with the markets'
-- keys. Anything unreadable on the path is left out, so the player sees the rows instead of losing
-- them silently.
local function ignoredRows(self)
    local section = ignoredSection(self)
    local store = section and section.ignored
    local out, markets = {}, {}
    if type(store) ~= "table" then return out, markets end
    for _, market in ipairs(self:SideMarkets(store)) do
        if type(store[market]) == "table" then
            out[#out + 1], markets[#markets + 1] = store[market], market
        end
    end
    return out, markets, store
end

local function ignoredKey(value)
    if type(value) ~= "string" then return nil end
    value = value:match("^%s*(.-)%s*$")
    if value == "" or #value > MAX_IGNORED_KEY_BYTES then return nil end
    return value
end

-- The write stamp, or nil for a value that marks no skip. An older build stored `true`, which
-- counts as older than any stamp.
local function stampOf(value)
    if value == true then return 0 end
    if type(value) == "number" and value >= 1 and value % 1 == 0 then return value end
    return nil
end

-- The newest stamp, 0 for none, -1 where the market is not a table.
local function marketStamp(rows)
    if type(rows) ~= "table" then return -1 end
    local newest = 0
    for _, value in pairs(rows) do
        local stamp = stampOf(value)
        if stamp ~= nil and stamp > newest then newest = stamp end
    end
    return newest
end

local function entryCount(map)
    local count = 0
    for _ in pairs(map) do count = count + 1 end
    return count
end

-- How many items the player's side skips, and those items as a set.
local function storedSkips(self)
    local count, set = 0, {}
    for _, rows in ipairs((ignoredRows(self))) do
        for key, value in pairs(rows) do
            if type(key) == "string" and stampOf(value) ~= nil and not set[key] then
                count, set[key] = count + 1, true
            end
        end
    end
    return count, set
end

function ignoredHeld.add(self, scope, key)
    local section, store = ignoredSectionForWrite(self)
    if store == nil then return false, "store_unreadable" end
    local skips, skipped = storedSkips(self)
    -- A key already skipped keeps its stamp.
    if skipped[key] then return true end
    local rows = store[scope]
    if type(rows) ~= "table" then
        local markets = math.max(1,
            math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED_MARKETS) or 16))
        if entryCount(store) >= markets then return false, "markets_full" end
        rows = {}
        store[scope] = rows
    end
    local cap = math.max(1, math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED) or 200))
    if skips >= cap then return false, "full" end
    local stamp = math.max(math.floor(tonumber(section.ignoredSeq) or 0),
        marketStamp(rows)) + 1
    rows[key] = stamp
    section.ignoredSeq = stamp
    return true
end

-- Writes the held skips in the order they were pressed. One the store refuses stays held and still
-- applies.
function ignoredHeld.land(self)
    if #ignoredHeld.order == 0 then return 0 end
    local scope = ignoredScope(self)
    if scope == nil then return 0 end
    local pressed, landed = {}, 0
    for index, key in ipairs(ignoredHeld.order) do pressed[index] = key end
    for _, key in ipairs(pressed) do
        if ignoredHeld.add(self, scope, key) then
            ignoredHeld.put(key, false)
            landed = landed + 1
        end
    end
    return landed
end

function BBB:LogisticsIgnored(itemKey)
    local key = ignoredKey(itemKey)
    if key == nil then return false end
    ignoredHeld.land(self)
    if ignoredHeld.keys[key] then return true end
    for _, rows in ipairs((ignoredRows(self))) do
        if stampOf(rows[key]) ~= nil then return true end
    end
    return false
end

function BBB:LogisticsIgnoredList()
    local out = {}
    ignoredHeld.land(self)
    for _, key in ipairs(ignoredHeld.order) do out[#out + 1] = key end
    local _, skipped = storedSkips(self)
    for key in pairs(skipped) do
        if not ignoredHeld.keys[key] then out[#out + 1] = key end
    end
    table.sort(out)
    return out
end

function ignoredHeld.set(self, itemKey, on)
    local key = ignoredKey(itemKey)
    if key == nil then return false, "invalid_key" end
    local scope = ignoredScope(self)
    if scope == nil then
        if not ignoredHeld.on(self) then return false, "no_scope" end
        if not on and not ignoredHeld.keys[key] then return false, "not_ignored" end
        ignoredHeld.put(key, on)
        if on then return true, "session" end
        return true
    end
    ignoredHeld.land(self)
    if not on then
        local gone = ignoredHeld.keys[key] == true
        ignoredHeld.put(key, false)
        local all, markets, store = ignoredRows(self)
        for index, rows in ipairs(all) do
            if rows[key] ~= nil then
                rows[key], gone = nil, true
                -- An emptied market is removed, so it takes no room in the saved file.
                if next(rows) == nil then store[markets[index]] = nil end
            end
        end
        if not gone then return false, "not_ignored" end
        return true
    end
    return ignoredHeld.add(self, scope, key)
end

-- No bag event follows a skip, so the bag marks, the To send list and the task pages are told here.
function ignoredHeld.changed(self)
    for _, name in ipairs({ "RequestBagMarks", "MailLocalChanged" }) do
        if type(self[name]) == "function" then pcall(self[name], self) end
    end
    for _, sectionId in ipairs(SECTIONS) do pcall(self.LogisticsSectionChanged, self, sectionId) end
end

--- Returns true, or false plus `invalid_key`, `no_scope`, `store_unreadable`, `not_ignored`, `full`
--- or `markets_full`. A skip held only for the session returns true and `session`.
function BBB:SetLogisticsIgnored(itemKey, on)
    local done, word = ignoredHeld.set(self, itemKey, on)
    if done then ignoredHeld.changed(self) end
    return done, word
end

--- Runs once `IdentityRepair.lua` knows the realm. Skips stored under the placeholder market move
--- to this one only where no other realm of the faction could have been meant; this market's own
--- entry wins, and what does not fit stays. Returns how many were settled.
function BBB:LogisticsRepairRealmKey(ctx)
    local count = ignoredHeld.land(self)
    if type(ctx) ~= "table" or ctx.legacy ~= true or type(ctx.market) ~= "string"
        or type(ctx.placeholderMarket) ~= "string" or ctx.placeholderMarket == ctx.market then
        return count
    end
    local section = ignoredSection(self)
    local store = section and section.ignored
    local from = type(store) == "table" and store[ctx.placeholderMarket] or nil
    if type(from) ~= "table" or not ctx.marketDecidable then return count end
    local to = store[ctx.market]
    if to == nil then
        store[ctx.market], store[ctx.placeholderMarket] = from, nil
        return count + entryCount(from)
    end
    if type(to) ~= "table" then return count end
    local skips = 0
    for _, value in pairs(to) do
        if stampOf(value) ~= nil then skips = skips + 1 end
    end
    local cap = math.max(1, math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED) or 200))
    for key, value in pairs(from) do
        local stamp, held = stampOf(value), stampOf(to[key])
        if stamp ~= nil and (held ~= nil or skips < cap) then
            if held == nil then
                skips = skips + 1
                to[key] = value
            end
            from[key] = nil
            count = count + 1
        end
    end
    if next(from) == nil then store[ctx.placeholderMarket] = nil end
    return count
end

--- `word` is an item key (with or without `i:`), an item link, or `all`. Returns how many skips
--- went, or false and a word, then the key it read. A row's own undo reaches only items the task
--- list still sends.
function BBB:UnskipLogistics(word)
    if type(word) ~= "string" then return false, "invalid_key" end
    if word == "all" then
        if ignoredScope(self) == nil and not ignoredHeld.on(self) then return false, "no_scope" end
        local count = #self:LogisticsIgnoredList()
        if count == 0 then return false, "not_ignored" end
        ignoredHeld.keys, ignoredHeld.order = {}, {}
        local _, markets, store = ignoredRows(self)
        for _, market in ipairs(markets) do store[market] = nil end
        ignoredHeld.changed(self)
        return count
    end
    local key = word
    local linked = key:match("item:(%d+)")
    if linked ~= nil then
        key = "i:" .. linked
    elseif key:match("^%d") then
        key = "i:" .. key
    end
    local ok, why = self:SetLogisticsIgnored(key, false)
    if not ok then return false, why, key end
    return 1, nil, key
end

--- Nil for a refusal that needs no sentence.
function BBB:LogisticsIgnoredRefusalText(word)
    if word == "full" then
        return BBB.FormatLabel("LOGISTICS_SKIP_FULL",
            "Your skip list is full (%d items). Type /bbb logistics unskip <item>.",
            math.max(1, math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED) or 200)))
    end
    if word == "markets_full" then
        return BBB.FormatLabel("LOGISTICS_SKIP_MARKETS_FULL",
            "All %d skip lists are in use. On a realm with one, type /bbb logistics unskip all.",
            math.max(1, math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED_MARKETS) or 16)))
    end
    return nil
end

-- ── The plan ────────────────────────────────────────────────────────────────
--
-- The only place this file reads the plan's state, so one expiry answer holds for every section.
-- Answers the snapshot, or nil and `none`, `expired` or `clockless`.
local function planSnapshot(self)
    local reader = self.WorkflowPlanState
    if type(reader) ~= "function" then return nil, "none" end
    local ok, state = pcall(reader, self)
    if not ok or type(state) ~= "table" then return nil, "none" end
    if state.status ~= "active" then return nil, state.status or "none" end
    return state
end

function BBB:LogisticsPlanSequence()
    local snapshot = planSnapshot(self)
    return snapshot and snapshot.planSequence or nil
end

-- ── Checking the `logistics` block ──────────────────────────────────────────
--
-- `WorkflowPlan.lua` checks only the block's envelope, to keep the login fast, so the fields are
-- checked here when they are read. A bad entry is dropped and counted.

-- Must match `WORKFLOW_PLAN_LOCATION_KINDS` in protocol.rs and packages/protocol. The solver uses
-- fewer endpoints, but repeating that limit here would silently drop entries.
local LOCATION_KINDS = {
    bags = true, equipped = true, bank = true, reagent_bank = true,
    warband_bank = true, mail = true, auctions = true, guild_bank = true,
    unknown = true,
}

-- Must match `WORKFLOW_PLAN_COVERAGE_VERDICTS`.
local COVERAGE_VERDICTS = {
    observed = true, partial = true, not_observed = true, unsupported = true,
    disabled = true,
}

local MAX_ENTRY_TEXT_BYTES = 128
-- The wire allows 64 UTF-16 units, and four UTF-8 bytes a unit is enough for any of them.
local MAX_CHARACTER_TEXT_BYTES = 256

local function textOk(value, bytes)
    return type(value) == "string" and #value > 0 and #value <= (bytes or MAX_ENTRY_TEXT_BYTES)
end

local function countOk(value)
    return type(value) == "number" and value >= 0 and value % 1 == 0
        and value <= 2147483647
end

-- Nil for a list holding a location this build does not know.
local function admitLocationList(raw)
    if type(raw) ~= "table" then return nil end
    local out = {}
    for index = 1, #raw do
        if not LOCATION_KINDS[raw[index]] then return nil end
        out[index] = raw[index]
    end
    return out
end

-- The field names must match what `render_workflow_logistics` in the desktop app writes.
local function admitCoverage(raw)
    if type(raw) ~= "table" then return nil end
    if not LOCATION_KINDS[raw.location] then return nil end
    if not COVERAGE_VERDICTS[raw.coverage] then return nil end
    if raw.observedAt ~= nil and not countOk(raw.observedAt) then return nil end
    return {
        location = raw.location,
        coverage = raw.coverage,
        observedAt = raw.observedAt,
    }
end

local function admitMove(raw)
    if type(raw) ~= "table" then return nil end
    if not textOk(raw.itemKey, 32) then return nil end
    if not countOk(raw.qty) or raw.qty < 1 then return nil end
    if not LOCATION_KINDS[raw.from] or not LOCATION_KINDS[raw.to] then return nil end
    if raw.from == raw.to then return nil end
    -- Absent for a shared endpoint (a warband or guild bank), written once per account.
    if raw.character ~= nil
        and not textOk(raw.character, MAX_CHARACTER_TEXT_BYTES) then return nil end
    if raw.moveUid ~= nil and not textOk(raw.moveUid, 26) then return nil end
    return {
        itemKey = raw.itemKey, qty = raw.qty, from = raw.from, to = raw.to,
        character = raw.character, moveUid = raw.moveUid,
    }
end

local function admitBlocked(raw)
    if type(raw) ~= "table" then return nil end
    if not textOk(raw.itemKey, 32) then return nil end
    -- Absent for a refusal that holds for every character.
    if raw.character ~= nil
        and not textOk(raw.character, MAX_CHARACTER_TEXT_BYTES) then return nil end
    if not LOCATION_KINDS[raw.to] then return nil end
    if not textOk(raw.reason, 64) then return nil end
    local missing
    if raw.missing ~= nil then
        missing = admitLocationList(raw.missing)
        if missing == nil then return nil end
    end
    local because
    if raw.because ~= nil then
        if type(raw.because) ~= "table" then return nil end
        if not countOk(raw.because.desiredQty) then return nil end
        if raw.because.observedQty ~= nil and not countOk(raw.because.observedQty) then
            return nil
        end
        because = {
            desiredQty = raw.because.desiredQty,
            observedQty = raw.because.observedQty,
        }
    end
    return {
        itemKey = raw.itemKey, character = raw.character, to = raw.to,
        reason = raw.reason, missing = missing, because = because,
    }
end

-- Bounds the walk however the arrays are nested.
local LOGISTICS_ENTRY_BUDGET = 2000

local function admitArray(raw, admit, budget, out, dropped)
    if type(raw) ~= "table" then return dropped end
    for index = 1, #raw do
        if budget.left <= 0 then return dropped end
        budget.left = budget.left - 1
        local entry = admit(raw[index])
        if entry ~= nil then
            out[#out + 1] = entry
        else
            dropped = dropped + 1
        end
    end
    return dropped
end

--- Returns the checked sections and how many entries were dropped.
function BBB:LogisticsAdmitSections(raw)
    if type(raw) ~= "table" then return nil, 0 end
    local sections = raw.sections
    if type(sections) ~= "table" then return nil, 0 end
    local budget = { left = LOGISTICS_ENTRY_BUDGET }
    local out, dropped = {}, 0
    for index = 1, #sections do
        local section = sections[index]
        if type(section) == "table" then
            local record = { coverage = {}, moves = {}, blocked = {} }
            local scope = section.scope
            if type(scope) == "table" and scope.character ~= nil
                and textOk(scope.character, MAX_CHARACTER_TEXT_BYTES) then
                record.character = scope.character
            end
            -- The site promises no loops only within one scope, so `MoveAdapter.lua`'s loop check
            -- reads only the sections that take in this character.
            if type(scope) == "table" then
                record.scope = {
                    gameVersion = textOk(scope.gameVersion, 32) and scope.gameVersion or nil,
                    region = textOk(scope.region, 8) and scope.region or nil,
                    realmFaction = textOk(scope.realmFaction, 96) and scope.realmFaction
                        or nil,
                    character = record.character,
                }
            end
            dropped = admitArray(section.coverage, admitCoverage, budget,
                record.coverage, dropped)
            dropped = admitArray(section.moves, admitMove, budget,
                record.moves, dropped)
            dropped = admitArray(section.blocked, admitBlocked, budget,
                record.blocked, dropped)
            out[#out + 1] = record
        else
            dropped = dropped + 1
        end
    end
    return out, dropped
end

function BBB:LogisticsPlanSections()
    if planSnapshot(self) == nil then return nil end
    if type(self.WorkflowLogistics) ~= "function" then return nil end
    local ok, raw = pcall(self.WorkflowLogistics, self)
    if not ok then return nil end
    return self:LogisticsAdmitSections(raw)
end

-- ── Reading the plan's rows ─────────────────────────────────────────────────

--- Plain Era and Hardcore have no character sync, so no task list can exist there.
local function syncLaneAvailable(self)
    if type(self.IsCharacterUploadSupported) ~= "function" then return true end
    local ok, supported = pcall(self.IsCharacterUploadSupported, self)
    if not ok then return true end
    return supported and true or false
end

--- `LOGISTICS_ENABLED` is off only when exactly `false`, as the four adapters read it.
local function familyEnabled(self, family)
    if BBB.LOGISTICS_ENABLED == false then return false end
    if type(self.ActionFamilyEnabled) ~= "function" then return false end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, family)
    return ok and enabled == true
end

--- Nil, where the registry cannot answer, counts as unverified.
local function familyEvidence(self, family)
    if type(self.ActionEvidence) ~= "function" then return nil end
    local ok, verdict = pcall(self.ActionEvidence, self, family)
    if not ok then return nil end
    return verdict
end

-- The refusal word for a task no press can make, or nil: the addon never attaches money or a charge
-- to a mail, and some destroys have a spell no button can cast.
local function handOnlyWord(self, family, action)
    if family == "mail" then
        for _, key in ipairs({ "attachMoneyCopper", "codCopper" }) do
            local leaf = action[key]
            if type(leaf) == "table" and (tonumber(leaf.copper) or 0) > 0 then
                return "money_unsupported"
            end
        end
    elseif family == "destroy" then
        local spellId = tonumber(action.spellId)
        if spellId == nil then return "mechanic_unavailable" end
        if type(self.DestroyMechanic) == "function" then
            local ok, mechanic = pcall(self.DestroyMechanic, self, spellId)
            if ok and mechanic == nil then return "mechanic_unavailable" end
        end
    end
    return nil
end

-- The refusal word where the task is another realm's or character's, else nil. A shut window, a
-- fight or a switched-off family is refused before that is looked at, and another character's task
-- must not read as waiting for a window this one could open.
local function elsewhereWord(self, task)
    if type(self.MatchesWorkflowScope) ~= "function" then return nil end
    local ok, inScope, axis = pcall(self.MatchesWorkflowScope, self, task.scopeKind,
        task.scopeValue, task.scopeGameVersion)
    if not ok then return nil end
    if inScope ~= true then return axis == "character" and "wrong_character" or "wrong_realm" end
    if task.assignedCharacter == nil then return nil end
    local named, name = pcall(self.GetPlayerName, self)
    return (not named or name ~= task.assignedCharacter) and "wrong_character" or nil
end

-- The adapters' own counts, kept over a reload.
local PROGRESS_METHOD = { move = "MoveProgress", mail = "MailSendProgress",
    vendor = "VendorBuyProgress", destroy = "DestroyProgress" }

-- How far the task is, and whether that is all of it. The list's figure stands still until the next
-- list, so this character's own count wins where it is larger.
local function progressOf(self, task, row)
    local plan, own = type(task.progress) == "table" and task.progress or {}, nil
    if row.direction == "sell" then
        -- VendorAdapter.lua keeps the sales, `{ revision, qty }` a task, and has no reader for them.
        local store = BBB.ActionKit.progressStore("vendorSellProgress", false)
        local held = store and store[task.taskUid]
        if type(held) == "table" and held.revision == task.revision then own = held end
    elseif type(self[PROGRESS_METHOD[task.kind]]) == "function" then
        local ok, count = pcall(self[PROGRESS_METHOD[task.kind]], self, task.taskUid)
        if ok and type(count) == "table" then own = count end
    end
    own = own or {}
    local done = math.max(tonumber(plan.qty) or 0, tonumber(own.qty) or 0)
    local want = tonumber(own.requestedQty) or 0
    if want <= 0 then want = tonumber(plan.requestedQty) or 0 end
    -- The list has no progress to show before the website has some on record.
    if want <= 0 then want = tonumber(row.qty) or 0 end
    return { qty = done, requestedQty = want, interrupted = plan.interrupted == true },
        want > 0 and done >= want
end

--- A row carries no money, so no list can show a price by accident.
local function rowRecord(self, task)
    local action, reason, family = nil, nil, nil
    if type(self.WorkflowActionTask) == "function" then
        local ok, a, r, f = pcall(self.WorkflowActionTask, self, task.taskUid)
        if ok then action, reason, family = a, r, f end
    end
    if action == nil then reason = elsewhereWord(self, task) or reason end
    local row = {
        taskUid = task.taskUid,
        revision = task.revision,
        title = task.title,
        kind = task.kind,
        displayOrder = task.displayOrder,
        family = family,
        reason = reason,
        blocked = action == nil,
        assigned = type(task.assignedCharacter) == "string" and task.assignedCharacter or nil,
    }
    -- A refused row still names its item, quantity and recipient. `WorkflowTaskIdentity` carries no
    -- money and arms nothing.
    if action == nil and type(self.WorkflowTaskIdentity) == "function" then
        local ok, identity = pcall(self.WorkflowTaskIdentity, self, task.taskUid)
        if ok and type(identity) == "table" then action = identity end
    end
    if not row.blocked then row.handOnly = handOnlyWord(self, family, action) end
    if action ~= nil then
        row.itemKey = action.itemKey
        row.qty = action.qty
        row.from = action.from
        row.to = action.to
        row.moveUid = action.moveUid
        row.recipient = action.recipient
        row.direction = action.direction
        row.method = action.method
        if type(action.items) == "table" then
            local total, keys = 0, {}
            for i = 1, #action.items do
                local entry = action.items[i]
                if type(entry) == "table" and type(entry.q) == "number" then
                    total = total + entry.q
                end
                -- A mail that carries any skipped item is skipped whole.
                if type(entry) == "table" and type(entry.k) == "string" then
                    keys[#keys + 1] = entry.k
                end
            end
            row.qty = row.qty or total
            row.itemKeys = keys
            row.itemKey = row.itemKey or keys[1]
        end
    end
    row.progress, row.done = progressOf(self, task, row)
    row.key = row.moveUid or row.taskUid
    return row
end

-- One table for the view's helpers: the main chunk is near Lua 5.1's limit of 200 locals.
local S = {}

-- "done" or "skipped" where nothing is left to do on the row, else nil. Skips are about the task
-- list: a rule the player wrote still moves its item.
function S.over(self, row, sequence)
    if row.origin ~= "local" then
        if self:LogisticsTaskSkipped(row.key, sequence) then return "skipped" end
        for _, key in ipairs(row.itemKeys or { row.itemKey }) do
            if self:LogisticsIgnored(key) then return "skipped" end
        end
    end
    if row.done or self:LogisticsTicked(row.key, sequence) then return "done" end
    return nil
end

-- ── The Warehouse's own source: the player's rules (Warehouse.lua) ──────────
--
-- The moves the player's own rules want are listed too (`origin = "local"`). They are not tasks, so
-- they send no receipt and take no tick. A rule beats the task list for its item.
local function warehouseAsk(self, name, ...)
    local fn = self[name]
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, self, ...)
    if not ok then return nil end
    return a, b
end

local function localWarehouseRows(self)
    local rows, info = warehouseAsk(self, "WarehouseLocalMoves")
    S.lockRules = type(info) == "table" and tonumber(info.lockHidden) or 0
    if type(rows) ~= "table" then return {} end
    return rows
end

local function hasLocalRules(self)
    return warehouseAsk(self, "WarehouseHasRules") == true
end

-- Read once per merge: the list repaints on every `BAG_UPDATE_DELAYED` at the bank.
local function governedItems(self)
    local set = warehouseAsk(self, "WarehouseGovernedItems")
    return type(set) == "table" and set or nil
end

local function coveredByRule(self, itemKey, governed)
    return warehouseAsk(self, "WarehouseGoverns", itemKey, governed) == true
end

-- The task list's moves that a rule replaced in the last read, for the note line.
local coveredPlanMoves = { count = 0, itemIds = {} }

-- ── The rows the item lock leaves out ───────────────────────────────────────
--
-- A task only locked stacks could fill is not listed. It is kept aside for the section's hover and
-- for receipts. The presses still refuse a locked stack themselves.
S.HELD_ONLY = { warehouse = "MoveHeldOnly", vendor = "VendorSellHeldOnly",
    mail = "MailHeldOnly", destroy = "DestroyHeldOnly" }
S.lockHidden = {}

-- A Warehouse move refused for anything but the shut bank is not a candidate: only then does the
-- adapter's answer rest on the bags alone.
function S.lockCandidate(sectionId, row)
    if type(row) ~= "table" or row.origin == "local" or type(row.taskUid) ~= "string" then
        return false
    end
    if row.blocked and ((sectionId == "warehouse" and row.reason ~= "house_closed")
        or row.reason == "wrong_realm" or row.reason == "wrong_character") then
        return false
    end
    if row.family == "vendor_buy" or row.direction == "buy" then return false end
    local keys = type(row.itemKeys) == "table" and #row.itemKeys > 0 and row.itemKeys
        or { row.itemKey }
    for _, key in ipairs(keys) do
        if type(key) == "string" and BBB.Containers.playerHeldKey(key) then return true end
    end
    return false
end

function S.leaveLockedOut(self, sectionId, rows)
    local hidden = {}
    S.lockHidden[sectionId] = hidden
    local method = S.HELD_ONLY[sectionId]
    if type(rows) ~= "table" or method == nil or type(self[method]) ~= "function" then
        return rows
    end
    local uids = {}
    for _, row in ipairs(rows) do
        if S.lockCandidate(sectionId, row) then uids[#uids + 1] = row.taskUid end
    end
    if #uids == 0 then return rows end
    local ok, refused = pcall(self[method], self, uids)
    if not ok or type(refused) ~= "table" then return rows end
    local kept = {}
    for _, row in ipairs(rows) do
        if type(row.taskUid) == "string" and refused[row.taskUid] == true
            and S.lockCandidate(sectionId, row) then
            hidden[#hidden + 1] = row
        else
            kept[#kept + 1] = row
        end
    end
    return kept
end

--- How many rows the last read of the section left out. On the Warehouse this includes the rules'
--- moves.
function BBB:LogisticsLockHidden(sectionId)
    local hidden = S.lockHidden[sectionId]
    local n = type(hidden) == "table" and #hidden or 0
    if sectionId == "warehouse" then n = n + (S.lockRules or 0) end
    return n
end

-- A bank counts as shut only on the endpoint's own `house_closed`, never on the bank frame, which a
-- bag addon may hide. `shut` keeps one answer per endpoint for this read.
local function bankLegShut(self, row, shut)
    for _, place in ipairs({ row.from, row.to }) do
        if type(place) == "string" and place ~= "bags" then
            if shut[place] == nil then
                local containers, why = warehouseAsk(self, "MoveEndpoint", place)
                shut[place] = containers == nil and why == "house_closed"
            end
            if shut[place] then return true end
        end
    end
    return false
end

--- The rows in display order, and how many tasks could not be read. A refused task is still a row
--- and carries its refusal word.
function BBB:LogisticsRows(sectionId)
    local wanted = KIND_OF_SECTION[sectionId]
    if wanted == nil then return nil, 0 end
    if sectionId == "warehouse" then
        local local_ = localWarehouseRows(self)
        local planRows, skipped = self:LogisticsPlanRows(sectionId)
        if planRows == nil then
            coveredPlanMoves = { count = 0, itemIds = {} }
            S.lockHidden[sectionId] = {}
            -- With rules and nothing to move the list is empty, not missing.
            if #local_ == 0 and not hasLocalRules(self) then return nil, 0 end
            return local_, 0
        end
        local merged, covered, shut, coveredIds = {}, 0, {}, {}
        for _, row in ipairs(local_) do merged[#merged + 1] = row end
        local governed = #planRows > 0 and governedItems(self) or nil
        for _, row in ipairs(planRows) do
            -- A move for another realm or character stays blocked under that reason: this player's
            -- rules do not replace it.
            local elsewhere = row.blocked
                and (row.reason == "wrong_realm" or row.reason == "wrong_character")
            if row.itemKey ~= nil and governed ~= nil and not elsewhere
                and coveredByRule(self, row.itemKey, governed) then
                covered = covered + 1
                coveredIds[#coveredIds + 1] = tonumber(row.itemId)
                    or tonumber(row.itemKey:match("^i:(%d+)")) or false
            else
                row.origin = "plan"
                if not row.blocked and not row.done and bankLegShut(self, row, shut) then
                    row.blocked, row.reason = true, "house_closed"
                end
                merged[#merged + 1] = row
            end
        end
        coveredPlanMoves = { count = covered, itemIds = coveredIds }
        return S.leaveLockedOut(self, sectionId, merged), skipped
    end
    local rows, skipped = self:LogisticsPlanRows(sectionId)
    return S.leaveLockedOut(self, sectionId, rows), skipped
end

--- The task list's rows alone, with no rules merged in.
function BBB:LogisticsPlanRows(sectionId)
    local wanted = KIND_OF_SECTION[sectionId]
    if wanted == nil then return nil, 0 end
    if planSnapshot(self) == nil then return nil, 0 end
    if type(self.WorkflowTasks) ~= "function" then return nil, 0 end
    local ok, tasks = pcall(self.WorkflowTasks, self)
    if not ok or type(tasks) ~= "table" then return nil, 0 end

    local rows, skipped = {}, 0
    for index = 1, #tasks do
        local task = tasks[index]
        if type(task) ~= "table" or type(task.taskUid) ~= "string" then
            skipped = skipped + 1
        elseif SECTION_OF_KIND[task.kind] == nil then
            skipped = skipped + 1
        elseif task.kind == wanted then
            rows[#rows + 1] = rowRecord(self, task)
        end
    end
    table.sort(rows, function(a, b)
        if a.displayOrder ~= b.displayOrder then
            return (a.displayOrder or 0) < (b.displayOrder or 0)
        end
        return a.taskUid < b.taskUid
    end)
    return rows, skipped
end

--- The order of the checks matters: `no-sync-lane` before `no-plan`, because a version of WoW
--- without character sync has no plan either, and a switched-off family before its rows. Pass
--- `rows` to save a second walk.
function BBB:LogisticsState(sectionId, rows)
    if KIND_OF_SECTION[sectionId] == nil then return nil end
    -- The player's own rules need no task list and no sync.
    local ruled = sectionId == "warehouse" and hasLocalRules(self)
    if not ruled and not syncLaneAvailable(self) then return "no-sync-lane" end

    local families = SECTION_FAMILIES[sectionId]
    local anyEnabled, anyVerified = false, false
    for i = 1, #families do
        if familyEnabled(self, families[i]) then
            anyEnabled = true
            local verdict = familyEvidence(self, families[i])
            if verdict == "available" or verdict == "harness_only" then
                anyVerified = true
            end
        end
    end
    if not anyEnabled then return "adapter-off" end

    local snapshot, status = planSnapshot(self)
    if snapshot == nil and not ruled then return "no-plan", status end

    if rows == nil then rows = self:LogisticsRows(sectionId) end
    if rows == nil or #rows == 0 then return "empty" end

    -- Only what this character still has to do counts (`S.due`), as in the sidebar's badge.
    local sequence = snapshot and snapshot.planSequence or nil
    local due, closed, begun = 0, 0, nil
    for i = 1, #rows do
        local row = rows[i]
        if S.due(self, row, sequence) then
            due = due + 1
            if row.blocked and row.reason == "house_closed" then closed = closed + 1 end
            local progress = row.progress
            if begun == nil and type(progress) == "table"
                and (progress.interrupted == true
                    or (progress.qty > 0 and progress.qty < progress.requestedQty)) then
                begun = row
            end
        end
    end
    -- "Open your mailbox" helps the player; "in progress" and "blocked" do not.
    if closed > 0 and closed == due then return "frame-not-open", closed end
    -- In progress comes before blocked. An interrupted task counts even with nothing done yet.
    if begun ~= nil then return "in-flight", begun end
    if not anyVerified then return "not-verified" end
    local refused = S.refusedRows(self, rows, sequence)
    if refused > 0 then return "blocked", refused, due end
    return "ready"
end

-- ── The words for each state ────────────────────────────────────────────────

function S.setSelected(sectionId, key, sequence)
    tickRows(sequence)
    ticks.selected[sectionId] = type(key) == "string" and key or nil
    return ticks.selected[sectionId]
end

-- On Mail, when the mailbox is open but its window is out of sight, the sentence names that window
-- instead.
local FRAME_TEXT = {
    warehouse = function()
        return label("LOGISTICS_FRAME_CLOSED_BANK",
            "Open your bank to work through this list.")
    end,
    mail = function()
        if S.mailWindowHidden() then
            local text, open = S.mailWindowText(), type(UI) == "table" and UI.OpenOnCapital
            if type(open) == "function" then text = open(text) or text end
            return text
        end
        return label("LOGISTICS_FRAME_CLOSED_MAILBOX",
            "Open a mailbox to work through this list.")
    end,
    vendor = function()
        return label("LOGISTICS_FRAME_CLOSED_MERCHANT",
            "Open a merchant to work through this list.")
    end,
    destroy = function()
        return label("LOGISTICS_FRAME_CLOSED_GENERIC",
            "The window this list needs is not open.")
    end,
}

-- Names the window: "Not done" would read as a fault.
S.closedTitle = {
    warehouse = function() return label("LOGISTICS_TITLE_BANK_CLOSED", "Bank closed") end,
    mail = function()
        if S.mailWindowHidden() then
            return label("LOGISTICS_TITLE_MAIL_WINDOW_HIDDEN", "Mail window hidden")
        end
        return label("LOGISTICS_TITLE_MAILBOX_CLOSED", "Mailbox closed")
    end,
    vendor = function() return label("LOGISTICS_TITLE_MERCHANT_CLOSED", "Merchant closed") end,
}

-- Another addon can keep the game's mail window out of sight while the player stands at an open
-- mailbox.
function S.mailWindowHidden()
    local fn = BBB.MailWindowHidden
    if type(fn) ~= "function" then return false end
    local ok, hidden = pcall(fn, BBB)
    return ok and hidden == true
end

function S.mailWindowText()
    return label("MAIL_SEND_BLOCK_WINDOW_HIDDEN", "the game's mail window is not on screen.")
end

-- True on an install the desktop app has never written to, which must not be told to sync.
function S.standalone(self)
    local fn = self.IsStandalone
    if type(fn) ~= "function" then return false end
    local ok, answer = pcall(fn, self)
    return ok and answer == true
end

local STATE_TEXT = {
    empty = function()
        return label("LOGISTICS_STATE_EMPTY", "Your task list has nothing for this section.")
    end,
    ["no-sync-lane"] = function()
        return label("LOGISTICS_NO_SYNC_LANE",
            "Task lists are not available on this version of WoW.")
    end,
    ["adapter-off"] = function()
        return label("LOGISTICS_ADAPTER_DISABLED", "This action is switched off in the addon.")
    end,
    -- The shipped default everywhere, so it is said on a hover (`S.notVerifiedHover`), never as the
    -- headline.
    ["not-verified"] = function()
        return label("LOGISTICS_NOT_VERIFIED_ON_THIS_CLIENT",
            "Nobody has confirmed this action on this version of WoW yet.")
    end,
    ready = function()
        return label("LOGISTICS_STATE_READY", "Ready.")
    end,
}

-- Without the desktop app nothing will be delivered, so the sentence does not ask for a sync.
-- Destroy has no list of the player's own, so its sentence says where one comes from.

function S.noPlanText(self, sectionId, status)
    local destroy = sectionId == "destroy"
    if S.standalone(self) then
        if destroy then
            return BBB.FormatLabel("LOGISTICS_DESTROY_STANDALONE",
                "Task lists from the desktop app fill this. On your own, cast from your spellbook.")
        end
        return label("LOGISTICS_STATE_NO_PLAN_THIS_COMPUTER",
            "No task list on this computer. Task lists come from the desktop app.")
    end
    if status == "expired" then
        return label("LOGISTICS_STATE_PLAN_EXPIRED",
            "Your task list has expired.")
    end
    if destroy then
        return BBB.FormatLabel("LOGISTICS_DESTROY_NO_PLAN",
            "A task list from the desktop app fills this.")
    end
    return label("LOGISTICS_STATE_NO_PLAN_NONE",
        "Rows from a task list appear here once the desktop app delivers one.")
end

--- `detail` is the state's second value: the count of blocked rows or of those that wait for the
--- window, the row in progress or the plan's status.
function BBB:LogisticsStateText(sectionId, state, detail, total)
    if state == "no-plan" then return S.noPlanText(self, sectionId, detail) end
    if state == "no-sync-lane" and sectionId == "destroy" then
        return label("LOGISTICS_DESTROY_NO_SYNC_LANE",
            "Task lists, which put stacks to destroy here, are not available on this version of WoW. Cast the spell from your spellbook instead.")
    end
    if state == "frame-not-open" then
        local entry = FRAME_TEXT[sectionId]
        return entry and entry() or nil
    end
    if state == "blocked" then
        return BBB.FormatLabel("LOGISTICS_STATE_BLOCKED",
            "%d of %d cannot start right now.",
            tonumber(detail) or 0, tonumber(total) or 0)
    end
    if state == "adapter-off" then
        local said = S.releaseOffText(self, sectionId)
        if said ~= nil then return said end
    end
    if state == "in-flight" then
        local progress = type(detail) == "table" and detail.progress or nil
        local done = type(progress) == "table" and progress.qty or 0
        local want = type(progress) == "table" and progress.requestedQty or 0
        if type(progress) == "table" and progress.interrupted then
            return BBB.FormatLabel("LOGISTICS_STATE_INTERRUPTED",
                "A task stopped at %d of %d items.", done, want)
        end
        return BBB.FormatLabel("LOGISTICS_STATE_IN_FLIGHT", "In progress: %d of %d.",
            done, want)
    end
    local entry = STATE_TEXT[state]
    return entry and entry(self) or nil
end

function S.familyPaused(self, family)
    local fn = self.ActionFamilyReleaseOff
    if type(fn) ~= "function" then return false end
    local ok, off = pcall(fn, self, family)
    return ok and off == true
end

-- The website can lift a pause without an addon update, so no sentence promises an update.
S.PAUSED_TEXT = {
    warehouse = function()
        return label("LOGISTICS_PAUSED_WAREHOUSE",
            "Moving stacks between your bags and bank is paused for now. Drag them yourself meanwhile.")
    end,
    mail = function()
        return label("LOGISTICS_PAUSED_MAIL",
            "Sending mail from this list is paused for now. Use the mailbox's own window meanwhile.")
    end,
    vendor = function()
        return label("LOGISTICS_PAUSED_VENDOR",
            "Selling and buying from this list is paused for now. Use the merchant's own window meanwhile.")
    end,
    vendor_sell = function()
        return label("LOGISTICS_PAUSED_VENDOR_SELL",
            "Selling from this list is paused for now. Use the merchant's own window meanwhile.")
    end,
    vendor_buy = function()
        return label("LOGISTICS_PAUSED_VENDOR_BUY",
            "Buying from this list is paused for now. Use the merchant's own window meanwhile.")
    end,
    destroy = function()
        return label("LOGISTICS_PAUSED_DESTROY",
            "Destroying from this list is paused for now. Cast the spell from your spellbook meanwhile.")
    end,
}

function S.releaseOffText(self, sectionId)
    local families = SECTION_FAMILIES[sectionId] or {}
    local paused = {}
    for _, family in ipairs(families) do
        if S.familyPaused(self, family) then paused[#paused + 1] = family end
    end
    if #paused == 0 then return nil end
    local entry = (#paused == 1 and #families > 1) and S.PAUSED_TEXT[paused[1]]
        or S.PAUSED_TEXT[sectionId]
    return entry and entry() or nil
end

function S.sectionOff(self, sectionId)
    for _, family in ipairs(SECTION_FAMILIES[sectionId] or {}) do
        if familyEnabled(self, family) then return false end
    end
    return true
end

--- For a surface without a section banner (the bank dock). Nil while nothing is paused.
function BBB:LogisticsReleaseOffText(sectionId)
    return S.releaseOffText(self, sectionId)
end

function S.destroyNone()
    return label("LOGISTICS_DESTROY_NONE_TITLE", "Nothing to destroy")
end

-- ── The count line ──────────────────────────────────────────────────────────
--
-- Counts only, never money. Key and fallback stay literals in each call, because the locale test
-- reads only that form.
local FOOTER = {
    warehouse = function(count)
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_MOVES_FOOTER_ONE", "%d move", count)
        end
        return BBB.FormatLabel("LOGISTICS_MOVES_FOOTER_MANY", "%d moves", count)
    end,
    mail = function(count)
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_MAIL_FOOTER_ONE", "%d to send", count)
        end
        return BBB.FormatLabel("LOGISTICS_MAIL_FOOTER_MANY", "%d to send", count)
    end,
    vendor = function(count)
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_VENDOR_FOOTER_ONE", "%d vendor task", count)
        end
        return BBB.FormatLabel("LOGISTICS_VENDOR_FOOTER_MANY", "%d vendor tasks", count)
    end,
    destroy = function(count)
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_DESTROY_FOOTER_ONE", "%d to destroy", count)
        end
        return BBB.FormatLabel("LOGISTICS_DESTROY_FOOTER_MANY", "%d to destroy", count)
    end,
}

function BBB:LogisticsFooterText(sectionId, count)
    local entry = FOOTER[sectionId]
    if entry == nil then return nil end
    return entry(tonumber(count) or 0)
end

-- ── The section headers ─────────────────────────────────────────────────────

local TAB_TEXT = {
    warehouse = function() return label("LOGISTICS_TAB_MOVES", "Warehouse") end,
    mail = function() return label("LOGISTICS_TAB_MAIL", "Mail") end,
    vendor = function() return label("LOGISTICS_TAB_VENDOR", "Vendor") end,
    destroy = function() return label("LOGISTICS_TAB_DESTROY", "Destroy") end,
}

-- ══ The view ════════════════════════════════════════════════════════════════
--
-- A press reaches the client only through the adapter's own binder, inside the player's click,
-- after a fresh reading that stops on any difference. Outcomes are observed and never start another
-- action.

-- ── The words a section's rows and bar show ─────────────────────────────────

local ROW_WORD = {
    working = function() return label("LOGISTICS_ROW_WORKING", "In progress") end,
    stopped = function() return label("LOGISTICS_ROW_STOPPED", "Stopped") end,
    paused = function() return label("LOGISTICS_ROW_PAUSED", "Paused") end,
}

local ROW_STATE = {
    ready = { status = "ready" },
    waiting = { status = "waiting" },
    blocked = { status = "blocked" },
    skipped = { status = "skipped" },
    done = { status = "done" },
    working = { tone = "info", key = "LOGISTICS_ROW_WORKING", fallback = "In progress",
        word = ROW_WORD.working },
    stopped = { tone = "warn", key = "LOGISTICS_ROW_STOPPED", fallback = "Stopped",
        word = ROW_WORD.stopped },
    -- Paused by the website for this addon release: nothing is wrong with the row.
    paused = { tone = "muted", key = "LOGISTICS_ROW_PAUSED", fallback = "Paused",
        word = ROW_WORD.paused },
    -- A task the player makes by hand.
    handOnly = { tone = "info", key = "UI_ACTION_TITLE_GUIDED", fallback = "Your move",
        word = function() return label("UI_ACTION_TITLE_GUIDED", "Your move") end },
}

-- Follows the row's status word, so it is lower case. One function per reason: the badge skips a
-- repaint when it is handed the same one.
S.rowReason = {
    bank = function() return label("LOGISTICS_REASON_BANK_CLOSED", "bank closed") end,
    mailbox = function() return label("LOGISTICS_REASON_MAILBOX_CLOSED", "mailbox closed") end,
    merchant = function()
        return label("LOGISTICS_REASON_MERCHANT_CLOSED", "merchant closed")
    end,
    wrong_realm = function() return label("LOGISTICS_REASON_OTHER_REALM", "another realm") end,
    wrong_character = function()
        return label("LOGISTICS_REASON_OTHER_CHARACTER", "another character")
    end,
    plan_stale = function() return label("LOGISTICS_REASON_OUT_OF_DATE", "out of date") end,
    adapter_disabled = function()
        return label("LOGISTICS_REASON_SWITCHED_OFF", "switched off")
    end,
    in_combat = function() return label("LOGISTICS_REASON_IN_COMBAT", "in combat") end,
    task_list = function() return label("LOGISTICS_REASON_TASK_LIST", "task list") end,
    -- The player has to combine stacks in the bags first.
    combine = function() return label("LOGISTICS_REASON_COMBINE", "combine stacks") end,
    player_locked = function() return label("LOGISTICS_REASON_LOCKED", "locked") end,
    mail_window = function()
        return label("LOGISTICS_REASON_MAIL_WINDOW_HIDDEN", "mail window hidden")
    end,
}

S.waitReason = { warehouse = "bank", mail = "mailbox", vendor = "merchant" }

function S.waitReasonFor(sectionId)
    if sectionId == "mail" and S.mailWindowHidden() then return "mail_window" end
    return S.waitReason[sectionId]
end

-- Refusals that only wait for a window to open.
S.waiting = { house_closed = true, mailbox_closed = true }

-- The places a move can name (`WORKFLOW_MOVE_ENDPOINTS`).
local PLACE_TEXT = {
    bags = function() return label("LOGISTICS_PLACE_BAGS", "bags") end,
    bank = function() return label("LOGISTICS_PLACE_BANK", "bank") end,
    reagent_bank = function()
        return label("LOGISTICS_PLACE_REAGENT_BANK", "reagent bank")
    end,
    warband_bank = function()
        return label("LOGISTICS_PLACE_WARBAND_BANK", "warband bank")
    end,
    guild_bank = function() return label("LOGISTICS_PLACE_GUILD_BANK", "guild bank") end,
}

local DIRECTION_TEXT = {
    sell = function() return label("LOGISTICS_DIRECTION_SELL", "sell") end,
    buy = function() return label("LOGISTICS_DIRECTION_BUY", "buy") end,
}

local METHOD_TEXT = {
    mill = function() return label("LOGISTICS_METHOD_MILL", "mill") end,
    prospect = function() return label("LOGISTICS_METHOD_PROSPECT", "prospect") end,
    disenchant = function() return label("LOGISTICS_METHOD_DISENCHANT", "disenchant") end,
}

local function wordFor(map, token)
    local entry = type(token) == "string" and map[token] or nil
    return entry and entry() or nil
end

local COVERAGE_TEXT = {
    observed = function() return label("LOGISTICS_COVERAGE_OBSERVED", "seen") end,
    partial = function() return label("LOGISTICS_COVERAGE_PARTIAL", "partly seen") end,
    not_observed = function()
        return label("LOGISTICS_COVERAGE_NOT_OBSERVED", "not seen yet")
    end,
    unsupported = function()
        return label("LOGISTICS_COVERAGE_UNSUPPORTED", "not readable in this version of WoW")
    end,
    disabled = function() return label("LOGISTICS_COVERAGE_DISABLED", "not collected") end,
}

local BAR_TEXT = {
    nothingSelected = function()
        return label("LOGISTICS_TITLE_NOTHING_SELECTED", "Nothing selected")
    end,
    pickRow = function()
        return label("LOGISTICS_PICK_A_ROW", "pick a row in the list to work it.")
    end,
    -- The Mail bar stands under the Opened and Sent lists, so the line says which list it means.
    pickMailRow = function()
        return label("LOGISTICS_PICK_A_MAIL_ROW",
            "pick a row in the task list above to send it.")
    end,
    moved = function() return label("LOGISTICS_OUTCOME_MOVED", "the stack landed.") end,
    bought = function()
        return label("LOGISTICS_OUTCOME_BOUGHT", "bought; it is in your bags.")
    end,
    boughtPart = function(left, want)
        return BBB.FormatLabel("LOGISTICS_OUTCOME_BOUGHT_PART",
            "bought; %d of %d still to buy.", left, want)
    end,
    notDestroyed = function()
        return label("LOGISTICS_OUTCOME_NOT_DESTROYED", "nothing was destroyed.")
    end,
    sold = function(count)
        return BBB.FormatLabel("LOGISTICS_OUTCOME_SOLD", "%d sold; this list moves on.",
            count)
    end,
    soldPart = function(left, want)
        return BBB.FormatLabel("LOGISTICS_OUTCOME_SOLD_PART",
            "sold; %d of %d still to sell.", left, want)
    end,
    notSold = function()
        return label("LOGISTICS_OUTCOME_NOT_SOLD",
            "nothing has left your bags yet; sell it at the merchant, then press again.")
    end,
    doneRow = function()
        return label("LOGISTICS_DONE_THIS_SESSION", "you finished this one; pick the next row.")
    end,
    markedDone = function()
        return label("LOGISTICS_MARKED_DONE",
            "you marked this task done; it is offered again after a reload or the next task list.")
    end,
    skippedTitle = function() return label("UI_STATUS_SKIPPED", "Skipped") end,
    skippedTask = function()
        return label("LOGISTICS_SKIPPED_TASK",
            "you skipped this task; it is offered again after a reload or the next task list.")
    end,
    mailSet = function(count)
        return BBB.FormatLabel("LOGISTICS_GUIDED_MAIL_SET",
            "open the mailbox, attach all %d items listed above and send it yourself.", count)
    end,
    -- The send is withheld while the card cannot show the whole mail.
    mailCut = function()
        return label("LOGISTICS_MAIL_CUT",
            "this window is too small to show the whole mail; make it taller to send from here.")
    end,
}

-- Called when the player presses try again: without it the adapter would go on refusing for the
-- session.
local LATCH_CLEAR = {
    move = "MoveClearLatch", vendor_buy = "VendorClearLatch", destroy = "DestroyClearLatch",
}

-- Names the field that changed where the adapter said only that something did.
local FIELD_REASON = {
    unitPrice = "price_changed", totalPrice = "price_changed", qty = "qty_changed",
    item = "item_changed", variant = "item_changed", funds = "funds_short",
    cap = "cap_exceeded",
}

local CONFIRM_CAPTION = {
    move = "MOVE_NEXT", mail = "SEND_NEXT", vendor_buy = "BUY_NEXT",
    destroy = "DESTROY_NEXT",
}

-- The bar's state for a refusal that is not a plain stand-down.
local REFUSAL_KIND = {
    house_closed = "guided", mailbox_closed = "guided", no_pending_cast = "guided",
    recipient_unverified = "guided", mail_window_hidden = "guided",
    -- `mechanic_unavailable` is left out: it is refused before anything is armed, so the row reads
    -- as blocked.
    in_combat = "combat",
    mail_cut = "guided", letter_unfinished = "guided",
    slot_locked = "pending", destroy_in_flight = "pending", send_in_flight = "pending",
    throttled = "pending",
    plan_stale = "stale",
    action_blocked = "refused", action_forbidden = "refused", client_refused = "refused",
}

-- Refusals that are a difference the player can read: the press stops in review and shows the
-- fields. Every other refusal stands the press down until the next paint finds it gone.
local DIFF_WORDS = {
    item_absent = "item_changed", variant_mismatch = "item_changed",
    variant_unresolved = "item_changed", qty_short = "qty_changed", reserve_short = "qty_changed",
    stack_unsplit = "qty_changed", min_stack_short = "qty_changed",
    destination_full = "qty_changed", vendor_value_changed = "price_changed",
    cap_exceeded = "cap_exceeded", insufficient_funds = "funds_short",
    quote_unavailable = "listing_gone", staging_mismatch = "item_changed",
    revalidation_diff = "revalidation_raised", plan_stale = "plan_stale",
    wrong_realm = "realm_changed", wrong_character = "realm_changed",
    recipient_incompatible = "realm_changed", negative_margin = "price_changed",
}

-- The adapters' field names in the diff panel's words. One missing here is not shown.
local DIFF_FIELD_KEY = {
    item = "item", qty = "qty", unit_price = "unitPrice", total_price = "totalPrice",
    funds = "funds", cap = "cap", variant = "variant",
}
local DIFF_FIELD_KIND = { qty = "count", item = "text", money = "money", text = "text" }

-- ── The detail panel's labels ───────────────────────────────────────────────
local FIELD_TEXT = {
    cod = function() return label("LOGISTICS_FIELD_COD", "Cash on delivery") end,
    attached = function() return label("LOGISTICS_FIELD_ATTACHED_MONEY", "Attached money") end,
    threshold = function() return label("LOGISTICS_FIELD_THRESHOLD", "Threshold") end,
    expected = function() return label("LOGISTICS_FIELD_EXPECTED_UNIT", "Expected each") end,
    maxUnit = function() return label("LOGISTICS_FIELD_MAX_UNIT", "Max price each") end,
    inputValue = function() return label("LOGISTICS_FIELD_INPUT_VALUE", "Value in") end,
    outputValue = function() return label("LOGISTICS_FIELD_OUTPUT_VALUE", "Value out") end,
    margin = function() return label("LOGISTICS_FIELD_MARGIN", "Margin") end,
}

-- In the panel's order. A money field not listed here is never shown.
local MONEY_FIELDS = {
    mail = { { key = "codCopper", label = "cod" },
        { key = "attachMoneyCopper", label = "attached" } },
    vendor = { { key = "expectedUnitCopper", label = "expected" },
        { key = "maxUnitCopper", label = "maxUnit" },
        { key = "thresholdCopper", label = "threshold" } },
    destroy = { { key = "inputValueCopper", label = "inputValue" },
        { key = "outputValueCopper", label = "outputValue" },
        { key = "marginCopper", label = "margin" } },
    -- A move carries no money on the wire.
    move = {},
}

local legendEntry = BBB.ActionKit.legendEntry

-- A figure from one of these was set by the task list. "Your price" would read as a price the
-- player set in the addon.
local TASK_SET_SOURCES = { literal = true, manual = true }

--- Returns the text and whether the source is a built-in one, or nil for a source that cannot be
--- named.
function BBB:TaskSourceText(name, asOf)
    if type(self.SourceAttributionText) ~= "function" then return nil end
    local text, builtIn = self:SourceAttributionText(name, asOf)
    if type(text) ~= "string" or text == "" then return nil end
    if type(name) == "string" and TASK_SET_SOURCES[name:lower()] then
        local age = (type(self.AgeSinceText) == "function" and self:AgeSinceText(asOf))
            or label("STATUS_AGE_UNKNOWN", "unknown")
        return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s",
            label("AUC_PLAN_TERMS", "set by your task list"), age), true
    end
    return text, builtIn
end

--- Returns the copper, its source and age as text, and whether the source is built in. Nil where
--- the source cannot be named: a figure is never shown without one.
function BBB:LogisticsMoneyLine(action, key)
    if type(action) ~= "table" or type(key) ~= "string" then return nil end
    local leaf = action[key]
    if type(leaf) ~= "table" then return nil end
    if type(leaf.copper) ~= "number" then return nil end
    local entry = legendEntry(action, leaf)
    if entry == nil then return nil end
    local ok, text, builtIn = pcall(self.TaskSourceText, self, entry.name, entry.asOf)
    if not ok or type(text) ~= "string" or text == "" then return nil end
    return leaf.copper, text, builtIn
end

-- ── The sections' frames ────────────────────────────────────────────────────
--
-- Frames are kept on the container under keys without a leading underscore, because the test that
-- looks for prices walks only those.
local views = {}

local function widgetsReady()
    return type(UI.List) == "function" and type(UI.Label) == "function"
        and type(UI.Frame) == "function" and type(UI.RowCache) == "function"
        and type(UI.Stack) == "function" and type(UI.ActionBar) == "function"
        and type(UI.TextBlock) == "function" and type(UI.Panel) == "function"
        and type(UI.SectionHeader) == "function"
end

local function call(object, method, ...)
    if type(object) ~= "table" or type(object[method]) ~= "function" then return nil end
    local ok, a, b, c = pcall(object[method], object, ...)
    if not ok then return nil end
    return a, b, c
end

-- An empty block is hidden, so the stack gives it no room, unless it holds its line (`S.holdLine`).
local function showIfSaid(block)
    if block == nil then return end
    local text = block:GetText()
    local said = type(text) == "string" and text ~= ""
    call(block, (said or block._holdsLine) and "Show" or "Hide")
end

function S.lineHeight(region, token)
    local height = call(region, "GetLineHeight")
    if type(height) == "number" and height > 0 then return height end
    local size = 12
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.fontSize) == "function" then
        local ok, answer = pcall(theme.fontSize, token)
        if ok and type(answer) == "number" then size = answer end
    end
    return size * 1.2
end

-- Keeps the first line's height when empty, so what stands below does not move. `_holdYields` gives
-- that line back.
function S.holdLine(block, token)
    if block == nil or type(block.ContentHeight) ~= "function" then return end
    block._holdsLine = true
    local measure = block.ContentHeight
    function block:ContentHeight()
        local h = measure(self)
        if self._holdYields then return h end
        local line = S.lineHeight(self.text, token)
        if h < line then return line end
        return h
    end
    call(block, "Fit")
end

-- Lays the list again in the same call in which the bar's height changes.
function S.followBar(bar, stack)
    if type(bar) ~= "table" or type(bar.OnHeight) ~= "function" or type(stack) ~= "table" then
        return false
    end
    return (pcall(bar.OnHeight, bar, function()
        if stack._barFlowing then return end
        stack._barFlowing = true
        call(stack, "Reflow")
        stack._barFlowing = nil
    end))
end

-- The client gives a child its size only on its next layout pass, so the pane is laid out at its
-- new size here.
function S.layPane(stack, pane)
    local inner = type(pane) == "table" and pane.stack or nil
    if type(inner) ~= "table" or type(inner.LayAt) ~= "function"
        or call(pane, "IsShown") == false then
        return
    end
    local height, width = tonumber(pane._stackHeight), tonumber(call(stack, "Width"))
    if height == nil or width == nil then return end
    pcall(inner.LayAt, inner, width - 2 * (tonumber(stack._padding) or 0), height)
end

-- Cleared through the setter, never `Clear()`, which leaves the setter's latch on the old text, so
-- the same sentence would be skipped next time.
local function say(block, text)
    if block == nil then return end
    if type(text) == "string" and text ~= "" then
        block:SetUntrusted(text)
    else
        block:SetUntrusted(nil)
    end
    showIfSaid(block)
end

-- Calls another file's method if it is loaded. Returns up to three values, or nil.
local function ask(self, name, ...)
    local fn = self[name]
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c = pcall(fn, self, ...)
    if not ok then return nil end
    return a, b, c
end

local function frameNow()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if ok and type(value) == "number" then return value end
    return nil
end

local TITLE_HEIGHT = 24
-- Between separate surfaces. The banner and the list stand closer (`S.TEXT_GAP`) to what they
-- belong to.
local SECTION_GAP = 8
S.TEXT_GAP = 4
local LIST_MIN = 22 + 3 * 20
-- The least heights that still fit the 720x440 minimum window: the header and one row.
local FIT_LIST_MIN = 22 + 1 * 20
local MAIL_LIST_MIN = 22 + 1 * 20
local MAIL_LIST_HEAD = 22
local SEARCH_WIDTH = 208
-- Same width as the local tabs' search boxes, which share its place.
S.TABBED_SEARCH_WIDTH = 160
-- Same geometry as `PANE` in Crafting.lua, with a shallower foot so that Mail fits the window's
-- least height.
local DETAIL = {
    INSET = 8, TOP = 8, FOOT = 4, TITLE = 20, LINE = 18, PITCH = 20, GAP = 8,
    NAME = 190, NAME_MAX = 290, NAME_MIN = 80, VALUE = 120,
}
local PRESS_WIDTH = { skip = 164, undo = 172 }

-- ── The sections with tabs ──────────────────────────────────────────────────
--
-- One tab for the task list, and a local tab built by another file because it shows prices and this
-- file must not. A tabbed section never uses the shell's state view, which would hide the tab bar.
local TAB_ROW_HEIGHT = 22
local TABBED = {
    warehouse = {
        order = { "moves", "rules" }, plan = "moves", localTab = "rules",
        keys = { moves = "WAREHOUSE_TAB_MOVES", rules = "WAREHOUSE_TAB_RULES" },
        captions = { moves = "tabMoves", rules = "tabRules" },
        textMethod = "WarehouseText", builder = "WarehouseBuildRulesPane",
    },
    vendor = {
        order = { "history", "plan" }, plan = "plan", localTab = "history",
        keys = { history = "VENDOR_TAB_HISTORY", plan = "VENDOR_TAB_TASKS" },
        captions = { history = "tabHistory", plan = "tabPlan" },
        textMethod = "VendorHistoryText", builder = "VendorHistoryBuildPane",
        countText = function(count)
            return BBB.FormatLabel("VENDOR_TAB_TASKS_COUNT", "Task list (%d)", count)
        end,
    },
    destroy = {
        order = { "bags", "plan" }, plan = "plan", localTab = "bags",
        keys = { bags = "DESTROY_TAB_BAGS", plan = "DESTROY_TAB_TASKS" },
        captions = { bags = "tabBags", plan = "tabPlan" },
        textMethod = "DestroyLocalText", builder = "DestroyLocalBuildPane",
        -- Both tabs show their own count, so the title does not.
        counts = true,
        countText = function(count)
            return BBB.FormatLabel("DESTROY_TAB_TASKS_COUNT", "Task list (%d)", count)
        end,
    },
}

-- Nil where the local tab's file did not load, as on the Classic editions for Destroy.
function S.tabbed(sectionId)
    local entry = TABBED[sectionId]
    if entry == nil or type(BBB[entry.builder]) ~= "function" then return nil end
    return entry
end

local function planTabOffered(self, sectionId, rows)
    if sectionId == "warehouse" then return true end
    if type(rows) == "table" and #rows > 0 then return true end
    -- An expired list keeps its tab, which says so and offers Reload.
    return sectionId == "destroy" and S.planLapsed(self)
end

-- The player's own choice while it is offered. The Warehouse starts on Rules for a player with no
-- rule and nothing to move. `pending` is the count for the Task list tab.
local function resolveTab(self, view, rows, pending)
    local tabbed = S.tabbed(view.sectionId)
    if tabbed == nil then return nil end
    local offered = planTabOffered(self, view.sectionId, rows)
    if view.sectionId == "warehouse" then
        if view.tab == nil then
            local ruled = hasLocalRules(self)
            view.tab = (ruled or (type(rows) == "table" and #rows > 0)) and tabbed.plan
                or tabbed.localTab
        end
    elseif view.tab == nil or not view.tabPicked then
        -- Opens on the local tab unless a task can be worked now.
        view.tab = (offered and S.workableNow(self, rows)) and tabbed.plan or tabbed.localTab
    end
    if view.tab == tabbed.plan and not offered then view.tab = tabbed.localTab end
    if tabbed.countText ~= nil and view.tabs ~= nil then
        local lapsed = offered and (type(rows) ~= "table" or #rows == 0)
        local count = lapsed and "lapsed" or (tonumber(pending) or 0)
        local buttons = view.tabs.tabs
        local button = type(buttons) == "table" and buttons[tabbed.plan] or nil
        if button ~= nil and view.planCount ~= count and type(button.SetWords) == "function" then
            view.planCount = count
            local countText = tabbed.countText
            if lapsed then
                button:SetWords(function() return ask(self, tabbed.textMethod, tabbed.captions.plan) end)
            else
                button:SetWords(function() return countText(count) end)
            end
            call(view.tabs, "Layout")
        end
    end
    -- A lone tab hides the bar. The row stays for the search box, and the local pane is told, so it
    -- can use the free space.
    if view.tabs ~= nil then
        if type(view.tabs.SetTabShown) == "function" then
            pcall(view.tabs.SetTabShown, view.tabs, tabbed.plan, offered)
        else
            local buttons = view.tabs.tabs
            local button = type(buttons) == "table" and buttons[tabbed.plan] or nil
            if button ~= nil then call(button, offered and "Show" or "Hide") end
        end
        call(view.tabs, offered and "Show" or "Hide")
    end
    if view.localPane ~= nil then call(view.localPane, "SetLoneTab", not offered) end
    return view.tab
end

-- Mirroring the tab onto the bar must not run the selection handler.
local function applyTab(view)
    local tabbed = S.tabbed(view.sectionId)
    if tabbed == nil then return end
    local onPlan = view.tab == tabbed.plan
    call(view.planStack, onPlan and "Show" or "Hide")
    call(view.localPane, onPlan and "Hide" or "Show")
    local list = view.list
    local planSearch = onPlan and STATE_VARIANT[view.state or ""] == nil
        and list ~= nil and list._filterable ~= false
    call(list and list.search or nil, planSearch and "Show" or "Hide")
    local localSearch = view.localPane ~= nil and call(view.localPane, "SearchBox") or nil
    call(localSearch, onPlan and "Hide" or "Show")
    if view.tabs ~= nil and type(view.tabs.Selected) == "function"
        and view.tabs:Selected() ~= view.tab then
        view.mirroringTab = true
        pcall(view.tabs.Select, view.tabs, view.tab)
        view.mirroringTab = nil
    end
end

-- Whether one press runs the whole list. Once the client has refused moves, each row is worked by
-- hand.
local function runMode()
    local mechanism = "player-executes"
    if type(UI.ConfirmMechanism) == "function" then
        local ok, answer = pcall(UI.ConfirmMechanism, "move")
        if ok and type(answer) == "string" then mechanism = answer end
    end
    return mechanism ~= "player-executes"
end

function S.inCombat()
    return BBB.ActionKit.inCombat("open")
end

-- `PLAYER_REGEN_DISABLED` fires before `InCombatLockdown` answers true.
S.fighting = false

function S.fightingNow()
    return S.fighting or S.inCombat()
end

function S.planLapsed(self)
    local snapshot, status = planSnapshot(self)
    return snapshot == nil and status == "expired" and not S.standalone(self)
end

-- Offers Reload where the desktop app delivers lists. A fight greys it.
function S.noPlanModel(self, sectionId, state, detail, total)
    local reloads = state == "no-plan" and (detail == "expired" or detail == "none")
        and not S.standalone(self)
    local model = { becauseResolver = function()
        local said = self:LogisticsStateText(sectionId, state, detail, total)
        if reloads and said ~= nil and S.fightingNow() then
            said = said .. " " .. label("LOGISTICS_RELOAD_AFTER_FIGHT",
                "In combat: reload once the fight ends.")
        end
        return said
    end }
    if sectionId == "destroy" then
        model.titleResolver = S.destroyNone
    end
    if reloads then
        model.action = {
            captionResolver = function() return label("LOGISTICS_RELOAD", "Reload") end,
            onClick = function()
                if S.fightingNow() then return end
                ask(self, "RequestSync")
            end,
            reason = S.fightingNow() and "IN_COMBAT" or nil,
        }
    end
    return model, reloads
end

-- `waiting` is how many moves wait for the bank. Nil keeps the state's own sentence; false says
-- nothing.
local function warehouseBanner(self, state, waiting, runSteps)
    if state == "frame-not-open" then
        if waiting == 1 then
            return label("LOGISTICS_WAREHOUSE_OPEN_BANK_ONE", "Open your bank to make this move.")
        end
        return BBB.FormatLabel("LOGISTICS_WAREHOUSE_OPEN_BANK_MOVES",
            "Open your bank to make these %d moves.", waiting)
    end
    do
        if (state == "ready" or state == "not-verified") and runMode() then
            -- The bar shows a run's progress; the banner says what Stop does.
            local run = ask(self, "MoveRunState")
            if type(run) == "table" and (run.status == "running" or run.status == "stopping") then
                return label("LOGISTICS_WAREHOUSE_RUNNING",
                    "Moving stacks. Stop ends it after the current stack.")
            end
            -- A fight greys the press and the bar says so.
            if S.inCombat() then return false end
            local steps = runSteps and runSteps() or ask(self, "WarehouseRunSteps")
            if type(steps) == "table" and #steps > 0 then return false end
        end
    end
    return nil
end

-- ── The task list pane's own state view ─────────────────────────────────────
S.PLAN_STATE_TITLE = {
    empty = function() return label("UI_TASKS_TITLE_EMPTY", "Your task list is empty") end,
    ["no-plan"] = function() return label("UI_TASKS_TITLE_NONE", "No task list yet") end,
    ["no-sync-lane"] = function()
        return label("UI_TASKS_TITLE_NO_LANE", "No task lists here")
    end,
}

function S.planStateModel(self, sectionId, state, detail, total)
    if sectionId == "warehouse" then
        local editRules = {
            captionResolver = function() return ask(self, "WarehouseText", "editRules") end,
            onClick = function() self:SelectLogisticsTab("warehouse", "rules") end,
        }
        if not hasLocalRules(self) then
            editRules.captionResolver = function()
                return ask(self, "WarehouseText", "addFirstRule")
            end
            return "empty", {
                titleResolver = function() return ask(self, "WarehouseText", "emptyTitle") end,
                becauseResolver = function()
                    return label("LOGISTICS_WAREHOUSE_NO_RULES",
                        "Tell the warehouse what to keep in your bags: open the Rules tab and add a rule.")
                end,
                action = editRules,
            }
        end
        local _, info = ask(self, "WarehouseLocalMoves")
        if type(info) == "table" and info.warbandUnread then
            return "empty", {
                titleResolver = function() return ask(self, "WarehouseText", "warband") end,
                becauseResolver = function() return ask(self, "WarehouseText", "openWarband") end,
                action = editRules,
            }
        end
        if type(info) == "table" and not info.bankOpen and (info.pullsWaiting or 0) > 0 then
            return "empty", {
                titleResolver = S.closedTitle.warehouse,
                becauseResolver = function()
                    return label("LOGISTICS_WAREHOUSE_OPEN_BANK",
                        "Nothing goes to the bank right now; open your bank to see what your rules would bring to your bags.")
                end,
                action = editRules,
            }
        end
        return "empty", {
            titleResolver = function()
                return label("UI_SECTION_EMPTY_TITLE_WAREHOUSE", "Nothing to move")
            end,
            becauseResolver = function()
                return ask(self, "WarehouseText", (tonumber(info and info.unmet) or 0) > 0 and "dockRulesMet"
                    or "dockNothing")
            end,
            action = editRules,
        }
    end
    if sectionId == "destroy" and state == "no-plan" then
        return STATE_VARIANT[state], S.noPlanModel(self, sectionId, state, detail, total)
    end
    local titleResolver = S.PLAN_STATE_TITLE[state]
    if state == "no-plan" and S.standalone(self) then
        titleResolver = function() return label("UI_TASKS_TITLE_STANDALONE", "No task list") end
    end
    return STATE_VARIANT[state] or "empty", {
        titleResolver = titleResolver,
        becauseResolver = function()
            return self:LogisticsStateText(sectionId, state, detail, total)
        end,
    }
end

function S.lockWords(n)
    local words = label("ITEM_LOCK_REASON", "Locked")
    if type(BBB.ItemLockMark) == "function" then words = BBB.ItemLockMark(words) end
    return BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", words, n)
end

function S.lockEnter(owner, sectionId)
    local n = BBB:LogisticsLockHidden(sectionId)
    local tip = rawget(_G, "GameTooltip")
    if n == 0 or type(tip) ~= "table" or type(UI.TooltipLine) ~= "function" then return end
    if not pcall(tip.SetOwner, tip, owner, "ANCHOR_TOPLEFT") then return end
    UI.TooltipLine(tip, "pair", S.lockWords(n))
    call(tip, "Show")
end

function S.lockLeave(owner)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) == "table" and owner ~= nil and BBB.PlainValue(call(tip, "GetOwner")) == owner then
        call(tip, "Hide")
    end
end

function S.lockTip(parent, region, sectionId)
    if parent == nil or region == nil or type(rawget(_G, "CreateFrame")) ~= "function" then
        return nil
    end
    local ok, tip = pcall(_G.CreateFrame, "Frame", nil, parent)
    if not ok or type(tip) ~= "table" then return nil end
    call(tip, "SetAllPoints", region)
    call(tip, type(tip.SetMouseMotionEnabled) == "function" and "SetMouseMotionEnabled"
        or "EnableMouse", true)
    call(tip, "SetScript", "OnEnter", function(self) S.lockEnter(self, sectionId) end)
    call(tip, "SetScript", "OnLeave", S.lockLeave)
    call(tip, "Hide")
    return tip
end

function S.showLockTips(view, tabbed)
    local any = BBB:LogisticsLockHidden(view.sectionId) > 0
    local planShown = not (tabbed and view.tab == tabbed.localTab)
    local counted = type(view.metaBase) == "string" and view.metaBase ~= ""
    call(view.metaTip, (any and planShown and counted) and "Show" or "Hide")
    local stated = view.planState ~= nil and call(view.planState, "IsShown") == true
    call(view.stateTip, (any and planShown and stated) and "Show" or "Hide")
end

function S.paintPlanState(self, view, state, detail, total)
    local pane = view.planState
    if pane == nil then return end
    view.planReloadPin = nil
    if state == nil then
        call(pane, "Hide")
        return
    end
    local variant, model, reloads = S.planStateModel(self, view.sectionId, state, detail, total)
    if reloads then view.planReloadPin = { variant = variant, model = model } end
    if pane:Set(variant, model) then call(pane, "Show") end
end

-- No money column in any of the four. Columns with a priority drop out as the window narrows; the
-- item column takes the rest.
local COLUMNS = {
    warehouse = {
        { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 140,
            sortable = true },
        { key = "from", titleId = "FROM", width = 88, cell = "text", sortable = true,
            priority = 3 },
        { key = "to", titleId = "TO", width = 88, cell = "text", sortable = true,
            priority = 3 },
        { key = "state", titleId = "STATE", width = 104, cell = "badge" },
        { key = "qty", titleId = "QTY", width = 50, cell = "num", justify = "RIGHT",
            priority = 2 },
    },
    mail = {
        { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 140,
            sortable = true },
        { key = "for", titleId = "FOR", width = 128, cell = "text", sortable = true,
            priority = 3 },
        { key = "state", titleId = "STATE", width = 104, cell = "badge" },
        { key = "qty", titleId = "QTY", width = 50, cell = "num", justify = "RIGHT",
            priority = 2 },
    },
    vendor = {
        { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 140,
            sortable = true },
        { key = "action", titleId = "ACTION", width = 72, cell = "text", sortable = true,
            priority = 3 },
        { key = "state", titleId = "STATE", width = 104, cell = "badge" },
        { key = "qty", titleId = "QTY", width = 50, cell = "num", justify = "RIGHT",
            priority = 2 },
    },
    destroy = {
        { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 140,
            sortable = true },
        { key = "kind", titleId = "KIND", width = 84, cell = "text", sortable = true,
            priority = 3 },
        { key = "progress", titleId = "PROGRESS", width = 72, cell = "text",
            priority = 3 },
        { key = "state", titleId = "STATE", width = 104, cell = "badge" },
        { key = "qty", titleId = "QTY", width = 50, cell = "num", justify = "RIGHT",
            priority = 2 },
    },
}

-- The State column fits its longest word and reason in the language on screen. List every pair
-- `rowStateOf` can return.
S.stateReasons = {
    waiting = { "bank", "mailbox", "merchant", "mail_window", "in_combat" },
    blocked = { "wrong_realm", "wrong_character", "plan_stale", "adapter_disabled",
        "in_combat", "player_locked" },
    ready = { "task_list" },
    handOnly = { "combine" },
}
S.STATE_ORDER = { "waiting", "blocked", "ready", "handOnly" }
S.probe = { text = "" }
function S.probe.read() return S.probe.text end

-- Measured on one hidden label through a shared resolver, so measuring builds no closure. Where
-- nothing can measure it, the answer is the text's length.
function S.textWidth(text)
    local probe = S.probe.label
    if probe == nil then
        local create = _G.CreateFrame
        local ok, host = false, nil
        if type(create) == "function" then ok, host = pcall(create, "Frame") end
        host = ok and host or nil
        if host ~= nil then call(host, "Hide") end
        probe = host ~= nil and UI.Label(host, { font = "body" }) or false
        S.probe.label = probe
    end
    if probe then
        S.probe.text = text
        probe:SetResolver(S.probe.read)
        S.probe.text = ""
        local width = UI.TextWidth(probe, 0)
        if width > 0 then return width end
    end
    return #text
end

-- `BBB:MailWindowHidden` answers only on Retail and WoW Forever.
function S.mailWindowMeasured()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

function S.stateSample()
    local best, widest = nil, -1
    local function consider(text)
        if type(text) ~= "string" or text == "" then return end
        local width = S.textWidth(text)
        if width > widest then best, widest = text, width end
    end
    for _, state in ipairs(S.STATE_ORDER) do
        for _, id in ipairs(S.stateReasons[state]) do
            if id ~= "mail_window" or S.mailWindowMeasured() then consider(S.stateText(state, id)) end
        end
    end
    consider(ROW_WORD.working())
    consider(ROW_WORD.stopped())
    consider(ROW_WORD.paused())
    return best
end

function S.stateText(state, why)
    local entry = ROW_STATE[state]
    if entry == nil then return nil end
    local word
    if entry.status ~= nil then
        word = type(UI.StatusWord) == "function" and UI.StatusWord(entry.status) or entry.status
    else
        word = entry.word()
    end
    local reason = S.rowReason[why]
    reason = reason ~= nil and reason() or nil
    if type(reason) == "string" and reason ~= "" then
        return BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s", word or "", reason)
    end
    return word
end

-- What the last fill wrote. Its widest text is the State column's floor, so that column shrinks
-- before another drops out.
S.written = {}
function S.writtenState(sectionId, measure)
    local best, widest = nil, -1
    for _, pair in ipairs(S.written[sectionId] or {}) do
        local text = S.stateText(pair[1], pair[2])
        if type(text) == "string" and text ~= "" then
            local width = type(measure) == "function" and measure(text) or #text
            if width > widest then best, widest = text, width end
        end
    end
    return best
end
-- The text as a cell draws it, or nil where the cell would draw nothing.
function S.drawn(value)
    local echo = BBB.SafeEcho
    if type(echo) ~= "function" or type(value) ~= "string" then return nil end
    local ok, text = pcall(echo, value, UI.UNTRUSTED_DEFAULT_BYTES)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The recipients the last fill drew; the widest is the For column's floor.
S.writtenFor = {}
function S.widestFor(measure)
    local best, widest = nil, -1
    for _, name in ipairs(S.writtenFor) do
        local width = type(measure) == "function" and measure(name) or #name
        if width > widest then best, widest = name, width end
    end
    return best
end
-- The item names the last fill drew; the widest is the Item column's floor.
S.writtenItems = {}
function S.widestItem(sectionId, measure)
    local best, widest = nil, -1
    for _, name in ipairs(S.writtenItems[sectionId] or {}) do
        local width = type(measure) == "function" and measure(name) or #name
        if width > widest then best, widest = name, width end
    end
    return best
end
for sectionId, columns in pairs(COLUMNS) do
    for _, column in ipairs(columns) do
        if column.key == "state" then
            column.sample, column.maxWidth = S.stateSample, 230
            column.floorSample = function(measure) return S.writtenState(sectionId, measure) end
        elseif column.key == "for" then
            column.floorSample = S.widestFor
        elseif column.key == "item" then
            column.floorSample = function(measure) return S.widestItem(sectionId, measure) end
        end
    end
end

-- Every column, plus the row's reason, its search words and its title.
local function cacheKeys(columns)
    local keys = {}
    for i = 1, #columns do keys[i] = { key = columns[i].key } end
    keys[#keys + 1] = { key = "why" }
    keys[#keys + 1] = { key = "find" }
    keys[#keys + 1] = { key = "title" }
    return keys
end

function S.itemNameOf(id)
    if type(id) ~= "number" then return nil end
    local c = _G.C_Item
    local fn = type(c) == "table" and c.GetItemNameByID or nil
    if type(fn) == "function" then
        local ok, name = pcall(fn, id)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    -- Some clients moved the item reader into `C_Item` and dropped the global.
    fn = type(c) == "table" and c.GetItemInfo or nil
    if type(fn) == "function" then
        local ok, name = pcall(fn, id)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    fn = _G.GetItemInfo
    if type(fn) == "function" then
        local ok, name = pcall(fn, id)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return nil
end

-- At file scope, so a refill builds no closure per row.
local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key,
        type(value) == "string" and value or tostring(value))
end

-- `SetState` resolves its word on every call, so it is skipped while the badge already shows that
-- state. The badge itself is asked, because the list may have blanked a pooled row.
local function bindBadge(cell, entry, reason)
    if cell == nil or entry == nil then return end
    -- `SetStatus` skips a repeat by itself.
    if entry.status ~= nil then
        if type(cell.SetStatus) == "function" then cell:SetStatus(entry.status, reason) end
        return
    end
    local text = cell.text
    if not (type(cell.StateKey) == "function" and cell:StateKey() == entry.tone
        and text ~= nil and type(text.GetText) == "function"
        and text:GetText() == entry.word()) then
        cell:SetState(entry.tone, entry.key, entry.fallback)
    end
    if type(cell.SetReason) == "function" then cell:SetReason(reason) end
end

--- Every string is built when the rows change, so scrolling only reads them. Rows are addressed by
--- their place in the unsorted, unfiltered set, which keeps the selection through a sort.
local function makeProvider(sectionId)
    local columns = COLUMNS[sectionId]
    local provider = {
        columns = columns,
        cache = UI.RowCache(cacheKeys(columns)),
        rows = {},
        index = {},
        itemIds = {},
        filter = nil,
        sectionId = sectionId,
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache = self.cache
        for c = 1, #columns do
            local column = columns[c]
            local cell = cells[column.key]
            if cell ~= nil then
                if column.cell == "num" then
                    cell:SetNumber(cache:Get(id, column.key))
                elseif column.cell == "item" then
                    local itemId = self.itemIds[id]
                    if itemId then
                        cell:SetItem(itemId)
                    else
                        -- Several items or none: the task list's own words, never looked up as an
                        -- item name.
                        cell:SetItem(nil, nil, cache:Get(id, "title"), true)
                    end
                elseif column.cell == "badge" then
                    bindBadge(cell, ROW_STATE[cache:Get(id, column.key)],
                        S.rowReason[cache:Get(id, "why")])
                else
                    cell:SetUntrusted(cache:Get(id, column.key))
                end
            end
        end
    end

    function provider:sort(key, dir)
        return self.cache:SortIndex(self.index, key, dir ~= "desc")
    end

    -- The search matches the task's sentence as well as the item's name.
    function provider:setFilter(text)
        self.filter = text
        return self.cache:FilterIndex(self.index, #self.rows, "find", text)
    end

    --- `stateOf` answers a row's state word and reason.
    function provider:Fill(rows, stateOf)
        self.rows = rows or {}
        local cache = self.cache
        cache:InvalidateAll()
        local written, seen, named, shown = {}, {}, {}, {}
        local itemIds = self.itemIds
        for i = #itemIds, #self.rows + 1, -1 do itemIds[i] = nil end
        for i = 1, #self.rows do
            local row = self.rows[i]
            -- A mail of several items has no item id, so its row shows the task's words.
            local several = type(row.itemKeys) == "table" and #row.itemKeys > 1
            local itemId = (not several) and (tonumber(row.itemId)
                or tonumber(type(row.itemKey) == "string" and row.itemKey:match("^i:(%d+)")
                    or nil)) or nil
            itemIds[i] = itemId or false
            local name = itemId and S.itemNameOf(itemId) or nil
            -- Sorted by what the cell shows.
            memo(cache, i, "item", name or row.title)
            shown[#shown + 1] = name or S.drawn(row.title)
            memo(cache, i, "title", row.title)
            local find = type(row.title) == "string" and row.title or ""
            if name ~= nil then find = find .. "\n" .. name end
            memo(cache, i, "find", find)
            memo(cache, i, "qty", row.qty)
            if sectionId == "warehouse" then
                local short = row.manual and label("WAREHOUSE_WARBAND_SHORT", "Warband")
                memo(cache, i, "from", row.from == "warband_bank" and short or wordFor(PLACE_TEXT, row.from))
                memo(cache, i, "to", row.to == "warband_bank" and short or wordFor(PLACE_TEXT, row.to))
            elseif sectionId == "mail" then
                memo(cache, i, "for", row.recipient)
                named[#named + 1] = S.drawn(row.recipient)
            elseif sectionId == "vendor" then
                memo(cache, i, "action", wordFor(DIRECTION_TEXT, row.direction))
            elseif sectionId == "destroy" then
                memo(cache, i, "kind", wordFor(METHOD_TEXT, row.method))
                local progress = row.progress
                if type(progress) == "table" then
                    memo(cache, i, "progress", tostring(progress.qty) .. "/"
                        .. tostring(progress.requestedQty))
                end
            end
            local state, why = stateOf(row)
            memo(cache, i, "state", state)
            memo(cache, i, "why", why)
            local pair = tostring(state) .. "\0" .. tostring(why)
            if not seen[pair] then
                seen[pair] = true
                written[#written + 1] = { state, why }
            end
        end
        S.written[sectionId] = written
        S.writtenItems[sectionId] = shown
        if sectionId == "mail" then S.writtenFor = named end
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        if self.filter ~= nil then self:setFilter(self.filter) end
        return #self.rows
    end

    function provider:RowAtOrdinal(ordinal)
        return self.rows[tonumber(ordinal) or 0]
    end

    function provider:RowFor(key)
        for i = 1, #self.rows do
            if self.rows[i].key == key then return self.rows[i], i end
        end
        return nil
    end

    return provider
end

-- ── The detail pane ─────────────────────────────────────────────────────────

-- Whether the list draws money in its narrow form, which every figure beside it follows. Nil where
-- the list cannot say.
function S.listTight(list)
    if type(list) ~= "table" or type(list.MoneyTight) ~= "function" then return nil end
    local ok, tight = pcall(list.MoneyTight, list)
    if not ok then return nil end
    return tight == true
end

-- Read at each use, because the player's text scale can raise the number face.
function S.detailValueWidth(tight)
    local width = DETAIL.VALUE
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, measured = pcall(UI.MoneyColumnWidth, tight == true or nil)
        if ok and type(measured) == "number" and measured + DETAIL.GAP > width then
            width = measured + DETAIL.GAP
        end
    end
    return width
end

-- The name column is as wide as its widest name, and narrower only where a source would otherwise
-- be cut.
function S.layDetail(panel)
    if type(panel) ~= "table" or panel.rows == nil then return end
    local tight = S.listTight(panel._list)
    if tight ~= nil then
        for i = 1, #panel.rows do call(panel.rows[i].value, "SetTight", tight) end
    else
        tight = panel._tight
    end
    panel._tight = tight
    local valueWidth = S.detailValueWidth(tight)
    local nameWidth, sourceNeed = DETAIL.NAME, 0
    for i = 1, panel._shownRows do
        local row = panel.rows[i]
        nameWidth = math.max(nameWidth, math.ceil(UI.TextWidth(row.name, 0)) + 4)
        sourceNeed = math.max(sourceNeed, math.ceil(UI.TextWidth(row.source, 0)) + 2)
    end
    if nameWidth > DETAIL.NAME_MAX then nameWidth = DETAIL.NAME_MAX end
    local width = tonumber((call(panel, "GetWidth")))
    if width ~= nil and width > 0 then
        local room = width - 2 * DETAIL.INSET - 2 * DETAIL.GAP - valueWidth - sourceNeed
        if room < nameWidth then nameWidth = math.max(DETAIL.NAME_MIN, math.floor(room)) end
    end
    if panel._nameWidth == nameWidth and panel._valueWidth == valueWidth then return end
    panel._nameWidth, panel._valueWidth = nameWidth, valueWidth
    local valueLeft = DETAIL.INSET + nameWidth + DETAIL.GAP
    local sourceLeft = valueLeft + valueWidth + DETAIL.GAP
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        local y = -(DETAIL.TOP + DETAIL.TITLE + i * DETAIL.PITCH - DETAIL.LINE / 2)
        call(row.name, "ClearAllPoints")
        call(row.name, "SetPoint", "LEFT", panel, "TOPLEFT", DETAIL.INSET, y)
        call(row.name, "SetWidth", nameWidth)
        call(row.value, "ClearAllPoints")
        call(row.value, "SetPoint", "LEFT", panel, "TOPLEFT", valueLeft, y)
        call(row.value, "SetWidth", valueWidth)
        call(row.source, "ClearAllPoints")
        call(row.source, "SetPoint", "LEFT", panel, "TOPLEFT", sourceLeft, y)
        call(row.source, "SetPoint", "RIGHT", panel, "TOPRIGHT", -DETAIL.INSET, y)
    end
end

-- ── The mail card: what the send carries ────────────────────────────────────
--
-- One press sends everything listed here, so the card lists every attachment, the subject and the
-- body, and the addon's own send is offered only while all of it is on screen (`S.mailWhole`).
S.MAIL_FACTS = { "items", "subject", "message" }
S.MAIL_FACT_NAME = {
    items = function() return label("MAIL_HISTORY_COL_ITEMS", "Items") end,
    subject = function() return label("DIFF_FIELD_SUBJECT", "Subject") end,
    message = function() return label("DIFF_FIELD_MESSAGE", "Message") end,
}
-- The bounds the task list is checked against, so no subject or body is cut here. `items` has room
-- for twelve of the client's longest names.
S.MAIL_FACT_BYTES = { items = 4096, subject = 256, message = 800 }
-- More lines than those bounds can fill in the narrowest card.
S.MAIL_FACT_LINES = 60
S.MAIL_ROW_GAP = 2

-- Said where the stop cannot show both sides whole; the card above is repainted from the new
-- reading.
function S.mailRowChanged()
    return label("LOGISTICS_MAIL_ROW_CHANGED",
        "Changed; the mail above now shows its current contents")
end

-- No second press gets past this stop: the player has to pick the row again.
function S.mailChangedText()
    return label("LOGISTICS_MAIL_CHANGED", "this mail changed since you read it; nothing was"
        .. " sent. Pick its row again to read it as it is now.")
end
S.MAIL_HOLD = { key = "LOGISTICS_MAIL_CHANGED", fallback = "this mail changed since you read"
    .. " it; nothing was sent. Pick its row again to read it as it is now." }

-- A version always shows its number, so two versions of one item never read alike.
function S.mailItemWords(entry)
    local name = entry.variant ~= nil and entry.name or nil
    if name == nil then
        name = type(UI.ItemName) == "function"
            and UI.ItemName(entry.itemId, S.mailNameArrived) or S.itemNameOf(entry.itemId)
    end
    if name == nil then
        name = BBB.FormatLabel("MAIL_HISTORY_ITEM_FALLBACK", "Item %d", entry.itemId)
    end
    if entry.variant ~= nil then
        name = BBB.FormatLabel("MAIL_ITEM_VERSION", "%s (version %d)", name, entry.variant)
    end
    return BBB.FormatLabel("MAIL_HISTORY_ITEM_QTY", "%s ×%d", name, entry.qty)
end

-- The client had not cached a name; one repaint on the next frame covers every name that arrived.
function S.mailNameArrived()
    local timer = _G.C_Timer
    if S.mailNamesDue or type(timer) ~= "table" or type(timer.After) ~= "function" then return end
    S.mailNamesDue = pcall(timer.After, 0, function()
        S.mailNamesDue = nil
        local view = views.mail
        if view ~= nil and view.mailShown ~= nil then BBB:RefreshLogisticsSection("mail") end
    end) or nil
end

function S.buildMailFacts(panel)
    local stack = UI.Stack(panel, { scroll = true, scrollBand = "auto", gap = S.MAIL_ROW_GAP })
    if stack == nil then return nil end
    for _, id in ipairs(S.MAIL_FACTS) do
        local row = UI.Frame(stack:Host(), {})
        if row == nil then return nil end
        row.name = UI.Label(row, { font = "body", color = "text.mid" })
        if row.name then row.name:SetResolver(S.MAIL_FACT_NAME[id]) end
        row.value = UI.TextBlock(row, { maxLines = S.MAIL_FACT_LINES, font = "body",
            color = "text.hi" })
        if row.value == nil then return nil end
        function row.SetTextWidth(frame, width)
            local w = tonumber(width)
            if w == nil then return false end
            return frame.value:SetTextWidth(math.max(1, w - (stack._valueLeft or 0)))
        end
        function row.ContentHeight(frame)
            local h = frame.value:ContentHeight()
            if h <= 0 then return 0 end
            return math.max(DETAIL.LINE, h + 4)
        end
        stack:Add(row, { measure = true })
        -- A key per row, so the test that walks frames for prices reaches it.
        stack[id .. "Row"] = row
        call(row, "Hide")
    end
    call(stack, "Hide")
    panel.mail = stack
    return stack
end

-- Lays the rows no taller than `panel._mailCap` (nil: whole). `_mailNeed` is the height the rows
-- need, `_mailHeight` the height they get.
function S.fitMail(panel)
    local stack = panel.mail
    if stack == nil then return end
    if not panel._mailShown then
        panel._mailNeed, panel._mailHeight = 0, 0
        return
    end
    local width = tonumber(panel._cardWidth) or tonumber((call(panel, "GetWidth"))) or 0
    width = width - 2 * DETAIL.INSET
    if width <= 0 then
        -- Not laid out yet, so nothing is known to be on screen.
        panel._mailNeed, panel._mailHeight = nil, nil
        return
    end
    -- The values line up with the card's figures where it shows any.
    local left = 0
    for _, id in ipairs(S.MAIL_FACTS) do
        local row = stack[id .. "Row"]
        if call(row, "IsShown") ~= false then
            left = math.max(left, math.ceil(UI.TextWidth(row.name, 0)) + DETAIL.GAP)
        end
    end
    if panel._shownRows > 0 and panel._nameWidth ~= nil then
        left = math.max(left, panel._nameWidth + DETAIL.GAP)
    end
    if stack._valueLeft ~= left then
        stack._valueLeft = left
        for _, id in ipairs(S.MAIL_FACTS) do
            local row = stack[id .. "Row"]
            call(row.name, "ClearAllPoints")
            call(row.name, "SetPoint", "TOPLEFT", row, "TOPLEFT", 0, -2)
            call(row.name, "SetWidth", math.max(1, left - DETAIL.GAP))
            call(row.value, "ClearAllPoints")
            call(row.value, "SetPoint", "TOPLEFT", row, "TOPLEFT", left, -2)
            call(row.value, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, -2)
        end
    end
    -- Measured twice: under a cap the scrollbar takes width, which wraps the rows again.
    local need = stack:LayAt(width, S.MAIL_FACT_LINES * 100)
    local height, cap = need, panel._mailCap
    if cap ~= nil and height > cap then height = cap end
    local stands = height >= 1
    if stands then need = stack:LayAt(width, height) else height = 0 end
    panel._mailNeed, panel._mailHeight = need, height
    call(stack, stands and "Show" or "Hide")
    local top = DETAIL.TOP + DETAIL.TITLE + panel._shownRows * DETAIL.PITCH + 2
    if stack._top ~= top then
        stack._top = top
        call(stack, "ClearAllPoints")
        call(stack, "SetPoint", "TOPLEFT", panel, "TOPLEFT", DETAIL.INSET, -top)
        call(stack, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", -DETAIL.INSET, -top)
    end
    if stands then call(stack, "SetHeight", height) end
end

-- `contents` comes from `BBB:MailSendContents`; nil clears the card.
function S.showMail(view, contents)
    local panel = view.detail
    local stack = panel and panel.mail or nil
    if stack == nil then return false end
    if type(contents) ~= "table" or type(contents.attachments) ~= "table" then contents = nil end
    view.mailShown = contents
    panel._mailShown = contents ~= nil
    local words = {}
    if contents ~= nil then
        local items = {}
        for index, entry in ipairs(contents.attachments) do
            items[index] = S.mailItemWords(entry)
        end
        words.items = table.concat(items, ", ")
        words.subject, words.message = contents.subject, contents.bodyText
    end
    for _, id in ipairs(S.MAIL_FACTS) do
        local row = stack[id .. "Row"]
        local text = words[id]
        -- Cleared through the setter, never `Clear()`, which leaves the setter's latch on the old
        -- text.
        row.value:SetUntrusted(text, S.MAIL_FACT_BYTES[id])
        -- Text with nothing left to draw is still sent, so its row shows the missing mark.
        local carried = type(text) == "string" and text ~= ""
        local said = row.value:GetText()
        if carried and (type(said) ~= "string" or not said:find("%S")) then
            row.value:SetUntrusted(UI.MONEY_MISSING)
        end
        call(row, carried and "Show" or "Hide")
    end
    if contents == nil then call(stack, "Hide") end
    S.fitMail(panel)
    return contents ~= nil
end

-- False for a card that shows no mail.
function S.mailWhole(view)
    local panel = view.detail
    local stack = panel and panel.mail or nil
    if stack == nil or view.mailShown == nil or not panel._mailShown then return false end
    if call(panel, "IsShown") == false then return false end
    local need, height = panel._mailNeed, panel._mailHeight
    if need == nil or height == nil or height <= 0 or need > height + 0.5 then return false end
    for _, id in ipairs(S.MAIL_FACTS) do
        local row = stack[id .. "Row"]
        if call(row, "IsShown") ~= false and row.value:IsTruncated() then return false end
    end
    return true
end

-- Makes the mail rows `short` units lower than whole (nil: whole again). Returns whether they gave
-- any height.
function S.capMail(view, short)
    local panel = view.detail
    if panel == nil or panel.mail == nil then return false end
    local width = tonumber((call(view.stack, "Width")))
    if width ~= nil then panel._cardWidth = width end
    if short == nil then
        panel._mailCap = nil
        S.fitMail(panel)
        return false
    end
    local whole = panel._mailHeight or 0
    if whole <= 0 then return false end
    panel._mailCap = math.max(0, whole - short)
    S.fitMail(panel)
    return true
end

-- The only place this file draws money for a task. Every row is cleared when the selection goes, so
-- no figure stands under another task.
local function buildDetail(parent, list, mail)
    local panel = UI.Panel(parent, {})
    if panel == nil then return nil end
    panel._list = list
    -- One line, whole on hover: the website's title can be 480 bytes long.
    local middle = -(DETAIL.TOP + DETAIL.TITLE / 2)
    panel.title = UI.TextBlock(panel, {
        maxLines = 1, font = "head", color = "text.head",
        point = { { "LEFT", panel, "TOPLEFT", DETAIL.INSET, middle },
            { "RIGHT", panel, "TOPRIGHT", -DETAIL.INSET, middle } },
    })
    panel.rows = {}
    for i = 1, 3 do
        local row = {}
        row.name = UI.Label(panel, { font = "body", color = "text.mid" })
        row.value = UI.MoneyText(panel, { mode = "table", justify = "RIGHT" })
        row.source = UI.Label(panel, { font = "small", color = "text.low" })
        panel.rows[i] = row
        -- On the panel as well, so the test that walks frames for prices reaches them.
        panel["value" .. i] = row.value
        panel["name" .. i] = row.name
        panel["source" .. i] = row.source
    end
    panel._shownRows = 0
    S.layDetail(panel)
    -- A new width can change the name column or the list's money form.
    call(panel, "HookScript", "OnSizeChanged", S.layDetail)
    if mail and S.buildMailFacts(panel) ~= nil then
        -- The stack calls this before it measures the card.
        function panel.SetTextWidth(frame, width)
            frame._cardWidth = tonumber(width) or frame._cardWidth
            S.fitMail(frame)
            return true
        end
    end

    function panel:ContentHeight()
        if type(self.IsShown) == "function" and not self:IsShown() then return 0 end
        local h = DETAIL.TOP + DETAIL.TITLE + self._shownRows * DETAIL.PITCH + DETAIL.FOOT
        if self._mailShown then h = h + 2 + (self._mailHeight or 0) end
        return h
    end
    return panel
end

local DETAIL_PARTS = { "name", "value", "source" }

local function clearDetail(view)
    local panel = view.detail
    if panel == nil then return end
    -- Through the setter, for the reason given at `say`.
    if panel.title then panel.title:SetUntrusted(nil) end
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        -- Cleared as well as hidden: the test that looks for prices reads hidden text too.
        for _, key in ipairs(DETAIL_PARTS) do
            local part = row[key]
            if part ~= nil then
                part:SetUntrusted(nil)
                call(part, "Hide")
            end
        end
    end
    panel._shownRows = 0
    S.showMail(view, nil)
    call(panel, "Hide")
end

-- The wire does not promise that the margin is output less input, so it is compared.
function S.marginWorkedOut(action)
    local function copperOf(key)
        local leaf = action[key]
        return type(leaf) == "table" and type(leaf.copper) == "number" and leaf.copper or nil
    end
    local input, output = copperOf("inputValueCopper"), copperOf("outputValueCopper")
    local margin = copperOf("marginCopper")
    return input ~= nil and output ~= nil and margin == output - input
end

--- Reads the task again rather than keeping it: each answer is a fresh copy, with no way back into
--- the plan.
local function paintDetail(self, view, row)
    local panel = view.detail
    if panel == nil then return false end
    clearDetail(view)
    if row == nil then return false end
    local action = ask(self, "WorkflowActionTask", row.taskUid)
    if type(action) ~= "table" then return false end
    if panel.title then panel.title:SetUntrusted(row.title) end
    local fields = MONEY_FIELDS[row.kind] or {}
    local slot = 0
    for i = 1, #fields do
        local copper, source = self:LogisticsMoneyLine(action, fields[i].key)
        if copper ~= nil and slot < #panel.rows and (row.kind ~= "mail" or copper > 0) then
            slot = slot + 1
            local target = panel.rows[slot]
            local text = FIELD_TEXT[fields[i].label]
            if target.name and text then target.name:SetUntrusted(text()) end
            if target.value then target.value:SetCopper(copper) end
            -- A margin worked out from the two figures above it names no source of its own.
            local workedOut = fields[i].key == "marginCopper" and S.marginWorkedOut(action)
            if target.source then target.source:SetUntrusted((not workedOut) and source or nil) end
            for _, key in ipairs(DETAIL_PARTS) do call(target[key], "Show") end
        end
    end
    panel._shownRows = slot
    S.layDetail(panel)
    call(panel, "Show")
    if row.kind == "mail" then S.showMail(view, ask(self, "MailSendContents", action)) end
    return true
end

-- ── "Try sending again" ─────────────────────────────────────────────────────
--
-- After the client refuses `SendMail`, `MailAdapter.lua` stores `guided_manual`, and this press is
-- the only way back. `UI.TryMechanismRow` does not fit: mail's mechanism in the registry stays
-- `insecure-call`. The press sends nothing; it only allows the next confirmed send to try.
local function paintSendRetry(self)
    local view = views.mail
    local press = view and view.sendRetry or nil
    if press == nil then return false end
    -- Ask the adapter only: it also answers no where the addon cannot read the attachments.
    local offered = ask(self, "MailSendTryAgainOffered") == true
    local bar = view.bar
    -- Mark as done holds this slot while its row is selected.
    local held = bar ~= nil and view.markDone ~= nil and bar:Secondary() == view.markDone
    if offered and not held then
        call(press, "Refresh")
        if bar ~= nil then
            bar:SetSecondary(press)
        else
            call(press, "Show")
        end
    else
        if bar ~= nil and bar:Secondary() == press then bar:SetSecondary(nil) end
        call(press, "Hide")
    end
    return offered
end

local function onScreen(frame)
    if type(frame) ~= "table" then return false end
    if type(frame.IsVisible) == "function" then
        local ok, visible = pcall(frame.IsVisible, frame)
        if ok then return visible and true or false end
    end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- ── Receipts ────────────────────────────────────────────────────────────────
--
-- `task_shown` goes out once per task and plan. A fact about a whole family carries `family`, so
-- the collector keeps one row for it; a refusal of one task leaves it out. A new sign-in is a new device
-- and numbers its lists from 1 again, so the number alone does not name a list.
local shownReceipts = { sequence = nil, device = nil, seen = {} }

local function emitReceipt(self, event, details)
    if type(self.StoreWorkflowReceipt) ~= "function" then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

local function recordShown(self, snapshot, rows)
    if type(snapshot) ~= "table" then return 0 end
    if shownReceipts.sequence ~= snapshot.planSequence or shownReceipts.device ~= snapshot.deviceRef then
        shownReceipts.sequence, shownReceipts.device = snapshot.planSequence, snapshot.deviceRef
        shownReceipts.seen = {}
    end
    local emitted = 0
    for i = 1, #rows do
        local row = rows[i]
        -- A rule's move is not a task, and receipts are about tasks.
        if type(row.taskUid) == "string" and not shownReceipts.seen[row.taskUid] then
            shownReceipts.seen[row.taskUid] = true
            if emitReceipt(self, "task_shown", {
                planSequence = snapshot.planSequence,
                deviceRef = snapshot.deviceRef,
                taskUid = row.taskUid,
                taskRevision = row.revision,
            }) then
                emitted = emitted + 1
            end
        end
    end
    return emitted
end

local function recordFamilyBlock(self, snapshot, sectionId, reason, rows)
    if type(snapshot) ~= "table" then return false end
    if type(rows) ~= "table" or #rows == 0 then return false end
    -- A rule's move ahead of it is not a task.
    local first = nil
    for i = 1, #rows do
        if type(rows[i].taskUid) == "string" then first = rows[i] break end
    end
    if first == nil then return false end
    return emitReceipt(self, "task_blocked", {
        planSequence = snapshot.planSequence,
        deviceRef = snapshot.deviceRef,
        taskUid = first.taskUid,
        taskRevision = first.revision,
        reasonCode = reason,
        family = SECTION_FAMILIES[sectionId][1],
    })
end

-- ── A row's family, item and words ──────────────────────────────────────────

-- A refused vendor row still gets the family its direction names, so the bar shows the right press
-- greyed.
local function familyOf(sectionId, row)
    if sectionId == "warehouse" then return "move" end
    if sectionId == "mail" then return "mail" end
    if sectionId == "destroy" then return "destroy" end
    if type(row) == "table" then
        if row.family == "vendor_sell" or row.family == "vendor_buy" then return row.family end
        if row.direction == "buy" then return "vendor_buy" end
    end
    return "vendor_sell"
end

-- From a key such as `i:2589`, which a version suffix may follow.
local function itemIdOf(itemKey)
    if type(itemKey) ~= "string" then return nil end
    return tonumber(itemKey:match("^i:(%d+)"))
end

-- Nil where a row carries several items: "skip always" names one item, and guessing would skip the
-- wrong one.
local function soleItem(row)
    if type(row) ~= "table" then return nil end
    if type(row.itemKeys) == "table" and #row.itemKeys > 1 then return nil end
    return row.itemKey
end

-- A rule's move has no `taskUid`, only a key.
local function rowIdent(row)
    if type(row) ~= "table" then return nil end
    return row.taskUid or row.key
end

-- Returns the state word and a reason (a key of `S.rowReason`, or nil). Pass `view` to include what
-- the bar's own check and a running Move all say.
local function rowStateOf(self, row, sequence, view)
    local over = S.over(self, row, sequence)
    -- The adapter counts a stack still on its way as moved.
    local running = view ~= nil and view.runKey ~= nil and row.key == view.runKey
    if over ~= nil and not (running and over == "done") then return over end
    if running then return "working" end
    if row.blocked then
        if S.waiting[row.reason] then
            return "waiting", view and S.waitReasonFor(view.sectionId) or nil
        end
        if row.reason == "in_combat" then return "waiting", "in_combat" end
        if row.reason == "adapter_disabled" and view ~= nil
            and S.familyPaused(self, familyOf(view.sectionId, row)) then
            return "paused"
        end
        return "blocked", S.rowReason[row.reason] and row.reason or nil
    end
    if row.manual or row.handOnly ~= nil then return "handOnly" end
    local refused = view and view.refused and view.refused[row.key] or nil
    if refused == "in_combat" then return "waiting", "in_combat" end
    -- Combining stacks in the bags is the player's move, not a fault.
    if refused == "combine" then return "handOnly", "combine" end
    if refused ~= nil then
        return "blocked", S.rowReason[refused] and refused or nil
    end
    local progress = row.progress
    if type(progress) == "table" then
        if progress.interrupted == true then return "stopped" end
        local done, want = tonumber(progress.qty) or 0, tonumber(progress.requestedQty) or 0
        if done > 0 and done < want then return "working" end
    end
    if view ~= nil and view.sectionId == "warehouse" and row.origin == "plan" then
        return "ready", "task_list"
    end
    -- The player sells by hand in the merchant's window, then presses Mark as sold.
    if view ~= nil and familyOf(view.sectionId, row) == "vendor_sell" then return "handOnly" end
    return "ready"
end

-- "Your move" has the same tone in the bar as in the list.
function S.toneFor(kind)
    if kind == "guided" then return "info" end
    return nil
end

-- How many rows are refused, and out of how many, for the "blocked" banner. Waiting on a window or
-- a fight is not a fault.
function S.refusedRows(self, rows, sequence)
    local refused, due = 0, 0
    for i = 1, #(rows or {}) do
        local row = rows[i]
        if S.due(self, row, sequence) then
            due = due + 1
            if row.blocked and not S.waiting[row.reason] and row.reason ~= "in_combat" then
                refused = refused + 1
            end
        end
    end
    return refused, due
end

-- Another character's or realm's task. No badge counts it, here or on Tasks.
function S.elsewhere(row)
    return row.blocked == true
        and (row.reason == "wrong_realm" or row.reason == "wrong_character")
end

-- What this character still has to do.
function S.due(self, row, sequence)
    return not S.elsewhere(row) and S.over(self, row, sequence) == nil
end

-- Returns the state, the blocked rows, the rows a press can work and the rows still to do, each
-- read as the list reads it. Nil in a state with nothing to work, such as a shut window. A
-- switched-off family's rows count as blocked and none as ready; a paused row counts in neither.
function S.badgeReading(self, sectionId)
    local rows = self:LogisticsRows(sectionId) or {}
    local state = self:LogisticsState(sectionId, rows)
    local off = state == "adapter-off"
    if state ~= "blocked" and state ~= "ready" and state ~= "in-flight"
        and state ~= "not-verified" and not off then
        return nil
    end
    local sequence = self:LogisticsPlanSequence()
    local view = views[sectionId]
    local blocked, ready, due = 0, 0, 0
    for i = 1, #rows do
        local word = rowStateOf(self, rows[i], sequence, view)
        local mine = S.due(self, rows[i], sequence)
        if mine then due = due + 1 end
        if word == "blocked" and mine then
            blocked = blocked + 1
        elseif not off and (word == "ready" or word == "working" or word == "stopped"
            or (word == "handOnly" and rows[i].handOnly == nil)) then
            -- A row worked by hand is as ready as one a press makes.
            ready = ready + 1
        end
    end
    return state, blocked, ready, due
end

function S.workableNow(self, rows)
    if type(rows) ~= "table" then return false end
    local sequence = self:LogisticsPlanSequence()
    for i = 1, #rows do
        local word = rowStateOf(self, rows[i], sequence)
        if word == "ready" or word == "handOnly" then return true end
    end
    return false
end

-- Rows still to do. One waiting for a window or a fight counts, so the number is not zero over a
-- list of waiting rows. So does one that is switched off, because the player can still do it in the
-- game's own window.
function S.pendingRows(self, rows, sequence)
    local count = 0
    for i = 1, #(rows or {}) do
        local row = rows[i]
        local word = rowStateOf(self, row, sequence)
        if word ~= "done" and word ~= "skipped"
            and (word ~= "blocked" or row.reason == "adapter_disabled") then
            count = count + 1
        end
    end
    return count
end

--- For a host window's dock, which lists only its own half and points at these.
function BBB:LogisticsTaskListWaiting(sectionId)
    -- A dock can ask before any section was opened this session.
    ask(self, "EnsureActionAdapters")
    local rows = self:LogisticsRows(sectionId)
    if type(rows) ~= "table" then return 0 end
    local sequence = self:LogisticsPlanSequence()
    local count = 0
    for i = 1, #rows do
        local row = rows[i]
        if row.origin ~= "local" then
            local word = rowStateOf(self, row, sequence)
            if word == "ready" or word == "handOnly" or word == "working" or word == "stopped" then
                count = count + 1
            end
        end
    end
    return count
end

-- `diff` belongs to the word: `min_stack_short` uses it to name the stacks to combine.
local REFUSAL_TEXT_METHOD = {
    move = "MoveRefusalText", mail = "MailSendRefusalText",
    vendor_buy = "VendorRefusalText", vendor_sell = "VendorRefusalText",
    destroy = "DestroyRefusalText",
}

local function refusalSentence(self, family, word, diff)
    if type(word) ~= "string" then return nil end
    -- A mail's refusal is a record with its own sentence. In a mail of several goods "that item"
    -- names none, so the one it is about goes first.
    if family == "mail" and type(diff) == "table" and type(diff.sentence) == "string" then
        local name = (tonumber(diff.goods) or 1) > 1 and S.itemNameOf(itemIdOf(diff.itemKey)) or nil
        return name ~= nil
            and BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s", BBB.SafeEcho(name, 160), diff.sentence)
            or diff.sentence
    end
    local text = ask(self, REFUSAL_TEXT_METHOD[family] or "", word, diff, family)
    if type(text) == "string" and text ~= "" then return text end
    -- The mail arm answers with the registry's own refusal words, and that has a sentence for any.
    return ask(self, "ActionArmRefusalText", word)
end

-- A purchase says how many are still to buy here, because the bar never drops the state line for
-- lack of room.
local function guidedSentence(self, family, prepared)
    if family == "move" then return ask(self, "MoveGuidedText") end
    if family == "vendor_buy" then
        return ask(self, "VendorGuidedText", "buy",
            type(prepared) == "table" and prepared.remaining or nil)
    end
    if family == "vendor_sell" then return ask(self, "VendorGuidedText", "sell") end
    if family == "destroy" then return ask(self, "DestroyGuidedText", prepared) end
    if family == "mail" then
        local contents = ask(self, "MailSendContents", prepared)
        local several = contents ~= nil and #contents.attachments or 0
        if several > 1 then return BAR_TEXT.mailSet(several) end
        return type(UI.GuidedText) == "function" and UI.GuidedText("MAIL_SEND") or nil
    end
    return nil
end

local function safe(value, bytes)
    local echo = BBB.SafeEcho
    if type(echo) ~= "function" or value == nil then return nil end
    local ok, text = pcall(echo, value, bytes or 128)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- Nil for a mail of one item.
function S.mailSeveral(row, contents)
    local count = 0
    if contents ~= nil then
        count = #contents.attachments
    elseif type(row.itemKeys) == "table" then
        local seen = {}
        for _, key in ipairs(row.itemKeys) do
            if not seen[key] then
                seen[key] = true
                count = count + 1
            end
        end
    end
    if count > 1 then return count end
    return nil
end

-- Words only, with two exceptions that name money: a destroy that needs its value confirmed, and a
-- purchase, with the merchant's price from the reading the click is checked against.
local function contextFor(self, view, row, prepared, family)
    local qty = tonumber(row.qty)
    local item = itemIdOf(row.itemKey)
    local unit, total = nil, nil
    if family == "vendor_buy" and type(prepared) == "table"
        and tonumber(prepared.buyQty) ~= nil then
        qty = tonumber(prepared.buyQty)
        unit, total = tonumber(prepared.unitCopper), tonumber(prepared.totalCopper)
    end
    local note = nil
    if view.sectionId == "warehouse" and type(prepared) == "table" then
        -- A row can stand for several stacks; the press moves only the next one.
        qty = tonumber(prepared.qty) or qty
    end
    if view.sectionId == "warehouse" then
        local from, to = wordFor(PLACE_TEXT, row.from), wordFor(PLACE_TEXT, row.to)
        if from ~= nil and to ~= nil then
            note = BBB.FormatLabel("LOGISTICS_NOTE_MOVE", "%s → %s",
                safe(from, 64) or "?", safe(to, 64) or "?")
        end
    elseif view.sectionId == "mail" then
        -- A mail of several items names none here: the card above lists them.
        local contents = ask(self, "MailSendContents", prepared)
        local several = S.mailSeveral(row, contents)
        if several ~= nil then
            item, qty = nil, nil
        elseif contents ~= nil and contents.attachments[1] ~= nil then
            item, qty = contents.attachments[1].itemId, contents.attachments[1].qty
        end
        local recipient = safe(contents ~= nil and contents.recipient or row.recipient, 128)
        if recipient ~= nil then
            note = BBB.FormatLabel("LOGISTICS_NOTE_MAIL", "to %s", recipient)
        end
        if several ~= nil then
            local count = BBB.FormatLabel("MAIL_HISTORY_ITEMS", "%d items", several)
            note = note ~= nil and BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s", count, note)
                or count
        end
    elseif view.sectionId == "vendor" then
        if family == "vendor_sell" then
            -- Sold before this reading, plus what has left the bags since.
            local sold = 0
            if type(prepared) == "table" then
                sold = math.max(0, math.floor(tonumber(prepared.done) or 0))
                local outcome, detail = ask(self, "VendorSellObserve", prepared)
                if outcome ~= nil and type(detail) == "table" then
                    sold = sold + math.max(0, math.floor(tonumber(detail.sold) or 0))
                end
            end
            note = BBB.FormatLabel("LOGISTICS_NOTE_SELL", "sell · %d of %d done",
                sold, qty or 0)
        elseif unit == nil then
            -- Beside the lot's figures there is no note: the state line says what is left to buy.
            local progress = ask(self, "VendorBuyProgress", row.taskUid)
            local want = type(progress) == "table" and tonumber(progress.requestedQty) or 0
            if want > 0 then
                local left = math.max(0, want - (tonumber(progress.qty) or 0))
                note = BBB.FormatLabel("LOGISTICS_NOTE_BUY", "buy · %d of %d still to buy",
                    left, want)
            else
                note = wordFor(DIRECTION_TEXT, "buy")
            end
        end
    elseif view.sectionId == "destroy" then
        local facts = type(prepared) == "table"
            and ask(self, "DestroyConfirmFacts", prepared) or nil
        if type(facts) == "table" and facts.needsValueConfirmation then
            -- A destroy cannot be undone, so its value and expected gain are shown before the
            -- click.
            note = ask(self, "DestroyConfirmText", prepared)
        else
            note = ask(self, "DestroyProgressText", row.taskUid)
        end
    end
    return {
        item = item,
        qtyResolver = qty and function()
            return BBB.FormatLabel("LOGISTICS_CONTEXT_QTY", "×%d", qty)
        end or nil,
        unit = unit,
        total = total,
        noteResolver = note and function() return note end or nil,
    }
end

-- ── The primary press ───────────────────────────────────────────────────────

-- The adapter's own click, or guided by hand. No secure button is built here: a source test forbids
-- it.
local function effectiveMechanism(family)
    local mechanism = "player-executes"
    if type(UI.ConfirmMechanism) == "function" then
        local ok, answer = pcall(UI.ConfirmMechanism, family)
        if ok and type(answer) == "string" then mechanism = answer end
    end
    return mechanism
end

-- Families whose guided rows are watched through the bags, against a reading taken while the row
-- was selected. `arm` asks the adapter whether the player's own action could have caused the
-- change, on every paint.
local GUIDED_OBSERVE = {
    move = { observe = "MoveObserve", settle = "MoveSettleOutcome" },
    destroy = { observe = "DestroyObserve", settle = "DestroySettleOutcome",
        arm = "DestroyGuidedArm" },
    vendor_buy = { observe = "VendorBuyObserve", settle = "VendorBuySettle",
        arm = "VendorBuyGuidedArm" },
    -- The player presses the game's own Send.
    mail = { observe = "MailSendGuidedObserve", settle = "MailSendGuidedSettle",
        arm = "MailSendGuidedArm" },
}

-- A hidden button that the adapters bind their click to. The confirm press runs its script inside
-- the player's click, so the commit happens on that hardware event and nowhere else.
local function ensureSeam(view)
    if view.seam ~= nil then return view.seam end
    local seam = UI.Button(view.bar or view.container, { width = 1, height = 1 })
    if seam == nil then return nil end
    call(seam, "EnableMouse", false)
    call(seam, "Hide")
    view.seam = seam
    return seam
end

-- `onResult` hands the answer back, because the client ignores what an OnClick returns. Returns
-- whether the binder took it.
local function bindSeam(self, view, family, prepared, token)
    local seam = ensureSeam(view)
    if seam == nil then return false end
    view.answer, view.armRefusal = nil, nil
    local function heard(answer, armRefusal)
        view.answer, view.armRefusal = answer, armRefusal
    end
    if family == "vendor_buy" then
        return ask(self, "VendorBuyBindCommit", seam,
            { prepared = prepared, onResult = heard }) == true
    elseif family == "destroy" then
        return ask(self, "DestroyBindCommit", seam,
            { prepared = prepared, onResult = heard }) == true
    elseif family == "mail" then
        return ask(self, "MailSendBindCommit", seam,
            { token = token, onResult = heard }) == true
    end
    return false
end

-- Writes what differs between two readings of one mail into `fields` and returns the stop's reason,
-- or nil. An attachment that came or went is a different mail, which no second press may send.
function S.mailMoved(was, now, fields)
    local a, b = ask(BBB, "MailSendContents", was), ask(BBB, "MailSendContents", now)
    if a == nil or b == nil then return "revalidation_raised" end
    local reason = nil
    local none = UI.MONEY_MISSING or "-"
    local function moved(key, before, after, why)
        if before == after then return end
        -- Long texts get their own rows, or a sentence that the card shows them as they read now
        -- (`wordsShape` in UI/Confirm.lua).
        local words = key ~= "recipient"
        fields[#fields + 1] = { key = key, was = before or none, now = after or none,
            kind = "text", bytes = S.MAIL_FACT_BYTES[key == "item" and "items" or key],
            changed = words and S.mailRowChanged or nil }
        if reason ~= "item_changed" and (reason == nil or why ~= "qty_changed") then
            reason = why
        end
    end
    local later, seen = {}, {}
    for _, entry in ipairs(b.attachments) do later[entry.key] = entry end
    for _, entry in ipairs(a.attachments) do
        seen[entry.key] = true
        local other = later[entry.key]
        if other == nil then
            moved("item", S.mailItemWords(entry), nil, "item_changed")
        elseif other.qty ~= entry.qty then
            moved("item", S.mailItemWords(entry), S.mailItemWords(other), "qty_changed")
        end
    end
    for _, entry in ipairs(b.attachments) do
        if not seen[entry.key] then
            moved("item", nil, S.mailItemWords(entry), "item_changed")
        end
    end
    moved("recipient", a.recipient, b.recipient, "plan_stale")
    moved("subject", a.subject, b.subject, "plan_stale")
    moved("message", a.bodyText, b.bodyText, "plan_stale")
    return reason
end

-- Compares what the player read with a fresh reading taken inside the click. Nil where nothing
-- changed.
local function factsDiff(family, was, now)
    if type(was) ~= "table" or type(now) ~= "table" then
        return { reason = "revalidation_raised", fields = {} }
    end
    local fields, reason = {}, nil
    local function moved(key, a, b, kind, why)
        if a ~= b then
            fields[#fields + 1] = { key = key, was = a, now = b, kind = kind }
            reason = reason or why
        end
    end
    if family == "mail" then
        reason = S.mailMoved(was, now, fields)
    else
        moved("item", was.itemKey, now.itemKey, "text", "item_changed")
        if family == "vendor_buy" then
            moved("unitPrice", was.unitCopper, now.unitCopper, "money", "price_changed")
            moved("totalPrice", was.totalCopper, now.totalCopper, "money", "price_changed")
            moved("qty", was.buyQty, now.buyQty, "count", "qty_changed")
        elseif family == "destroy" then
            moved("qty", was.remainingQty, now.remainingQty, "count", "qty_changed")
            if was.mechanic ~= now.mechanic then reason = reason or "revalidation_raised" end
        end
    end
    if reason == nil and #fields == 0 then return nil end
    return { reason = reason or "revalidation_raised", fields = fields }
end

local function uiFields(diff)
    local out = {}
    local fields = type(diff) == "table" and diff.fields or nil
    if type(fields) ~= "table" then return out end
    for _, field in ipairs(fields) do
        local key = type(field) == "table" and DIFF_FIELD_KEY[field.key] or nil
        if key ~= nil and field.was ~= field.now then
            out[#out + 1] = { key = key, was = field.was, now = field.now,
                kind = DIFF_FIELD_KIND[field.kind] or "text" }
        end
    end
    return out
end

-- Returns the prepared record, or nil, a refusal word and a diff, which for mail is the whole
-- refusal record.
local PREPARE_METHOD = {
    move = "MovePrepare", mail = "MailSendPrepare", vendor_buy = "VendorBuyPrepare",
    vendor_sell = "VendorSellPrepare", destroy = "DestroyPrepare",
}

local function prepareFor(self, family, taskUid, localKey)
    local method = PREPARE_METHOD[family]
    if method == nil or type(self[method]) ~= "function" then
        return nil, "adapter_unsupported"
    end
    -- A rule's move has a key and no task.
    local request = (family == "move" and type(localKey) == "string")
        and { localKey = localKey } or { taskUid = taskUid }
    local ok, prepared, reason, diff = pcall(self[method], self, request)
    if not ok then return nil, "adapter_unsupported" end
    if type(reason) == "table" then reason, diff = reason.reason, reason end
    return prepared, reason, diff
end

local function primaryPhase(primary)
    if type(primary) ~= "table" or type(primary.Phase) ~= "function" then return nil end
    local ok, phase = pcall(primary.Phase, primary)
    if ok then return phase end
    return nil
end

local function inFlight(primary)
    local phase = primaryPhase(primary)
    return phase == "pending" or phase == "blizzard_confirm"
end

-- A greyed press always says why.
local function standDown(view, primary, kind, sentenceFn, titleFn)
    if primary ~= nil then
        call(primary, "Disarm")
        call(primary, "SetUIEnabled", false)
        -- Its "try the button" row goes too: no button helps a row that cannot be worked.
        call(primary.tryMechanism, "Hide")
    end
    if view.bar ~= nil then
        -- The combat state has its own sentence; a second one would repeat it.
        if kind == "combat" then sentenceFn = nil end
        view.bar:SetState(kind or "disarmed",
            { becauseResolver = sentenceFn, titleResolver = titleFn, tone = S.toneFor(kind) })
    end
end

-- Nil keeps the state's own title.
function S.stoppedTitle(sectionId, word)
    if S.waiting[word] then return S.closedTitle[sectionId] end
    return nil
end

-- A row the list shows as blocked gets the same mark on the bar.
function S.stoppedKind(word, kind)
    if kind == "disarmed" and type(word) == "string" and not S.waiting[word] then
        return "blocked"
    end
    return kind
end

local refreshSection, scheduleObserve

-- Shows the mail as it reads now, so a later press sends what is on screen.
function S.mailStopped(self, view, fresh, reason)
    view.stop = { family = "mail", word = "revalidation_diff",
        sentence = reason == "item_changed" and S.mailChangedText or nil }
    S.showMail(view, ask(self, "MailSendContents", fresh))
    local row = view.provider ~= nil and view.armedKey ~= nil
        and view.provider:RowFor(view.armedKey) or nil
    if row ~= nil and view.bar ~= nil then
        view.bar:SetContext(contextFor(self, view, row, fresh, "mail"))
    end
    call(view.stack, "Reflow")
end

-- How many of each of a press's goods the bags hold, or nil where they cannot be read.
function S.goodsIn(self, prepared)
    local carried = ask(self, "CraftCarried")
    if type(carried) ~= "table" or carried.readable ~= true then return nil end
    local out = {}
    for _, item in ipairs(prepared.items or { prepared.source or prepared }) do
        if item.itemId == nil then return nil end
        out[item.itemId] = carried.byId[item.itemId] or 0
    end
    return out
end

-- Runs inside the click: prepares again, stops if anything the player read has changed, and binds
-- the fresh record. It reads only what the client already holds and sends no query.
local function revalidateFor(self, view, family, ctx)
    local uid = type(ctx) == "table" and ctx.taskUid or nil
    if family == "mail" then ask(self, "DescribeAction", "mail") end
    local fresh, word, diff = prepareFor(self, family, uid)
    if fresh == nil then
        view.stop = { family = family, word = word, diff = diff }
        local fields = uiFields(diff)
        local reason = DIFF_WORDS[word]
        if (reason == nil or reason == "revalidation_raised") and fields[1] ~= nil then
            reason = FIELD_REASON[fields[1].key] or reason
        end
        return false, {
            reason = reason or "revalidation_raised",
            fields = fields,
            context = ctx,
        }
    end
    local moved = factsDiff(family, ctx and ctx.prepared, fresh)
    -- The mail must also match what the card shows, whichever paint drew it.
    if moved == nil and family == "mail" and view.mailShown ~= nil then
        moved = factsDiff(family, view.mailShown, fresh)
    end
    if moved ~= nil then
        view.stop = nil
        if family == "mail" then
            if moved.reason == "item_changed" then moved.hold = S.MAIL_HOLD end
            S.mailStopped(self, view, fresh, moved.reason)
        end
        moved.context = { taskUid = uid, prepared = fresh, asOf = frameNow() }
        return false, moved
    end
    local token = nil
    if family == "mail" then
        -- One press sends everything on the card, so the card must show all of it.
        if view.mechanism == "insecure-call" and not S.mailWhole(view) then
            view.stop = { family = family, word = "mail_cut", sentence = BAR_TEXT.mailCut }
            return false, { reason = "revalidation_raised", fields = {}, context = ctx }
        end
        local armed, refusal = ask(self, "ArmAction", "mail", fresh)
        if not armed then
            view.stop = { family = family, word = refusal }
            return false, { reason = "revalidation_raised", fields = {}, context = ctx }
        end
        token = armed
    end
    if not bindSeam(self, view, family, fresh, token) then
        view.stop = { family = family, word = "adapter_unsupported" }
        return false, { reason = "revalidation_raised", fields = {}, context = ctx }
    end
    view.stop = nil
    view.pressed = { family = family, taskUid = uid, prepared = fresh,
        rowKey = view.armedKey, primary = view.primary, goods = S.goodsIn(self, fresh), heard = view.heard }
    return true
end

-- Runs the adapter's commit inside the player's click. True means the call is with the game and its
-- outcome is still to be observed; false comes with the word for the stop.
local function performFor(view, family, ctx)
    view.failWord, view.failDiff = nil, nil
    local seam = view.seam
    local handler = seam and call(seam, "GetScript", "OnClick") or nil
    if type(handler) ~= "function" then return false, "no_perform" end
    handler(seam, "LeftButton")
    local answer, armRefusal = view.answer, view.armRefusal
    local pressed = view.pressed
    if family == "mail" and answer == nil then
        view.failWord = armRefusal
        return false, armRefusal or "commit_failed"
    end
    if type(answer) ~= "table" then return false, "commit_failed" end
    if answer.ok ~= true then
        local word = type(answer.refusal) == "table" and answer.refusal.reason or nil
        view.failWord, view.failDiff = word, family == "mail" and answer.refusal or nil
        if word == "action_blocked" or word == "action_forbidden" then
            return false, "refused_by_client"
        end
        return false, word or "commit_failed"
    end
    view.failWord, view.pressed = nil, nil
    -- A late answer to an earlier purchase would claim this one's goods.
    view.late = nil
    view.flight = {
        family = family,
        primary = view.primary,
        taskUid = pressed and pressed.taskUid or (ctx and ctx.taskUid),
        prepared = pressed and pressed.prepared or nil,
        rowKey = pressed and pressed.rowKey or nil,
        goods = pressed and pressed.goods or nil,
        heard = pressed and pressed.heard or nil,
        -- The attachments are staged and the player presses the game's own Send, so the addon's
        -- part is over.
        handoff = family == "mail" and answer.mode == "guided_manual" or nil,
    }
    -- No client event follows a hand-off, so look one frame later. Only through a real timer: run
    -- at once, the look would settle the press before the click has finished arming its wait.
    local timer = _G.C_Timer
    if view.flight.handoff and type(timer) == "table" and type(timer.After) == "function" then
        scheduleObserve()
    end
    return true
end

-- Kept while its row stays selected, so a repaint does not erase what the player just did.
local function remember(view, taskUid, kind, sentenceFn)
    view.said = { taskUid = taskUid, kind = kind, because = sentenceFn }
    if view.bar ~= nil then view.bar:SetState(kind, { becauseResolver = sentenceFn }) end
end

-- "Mark as done" for a task no press can make. It only ticks the row for this session and sends no
-- receipt.
function S.mountMarkDone(self, view, row, sequence)
    local bar = view.bar
    if view.markDone == nil then
        view.markDone = UI.Button(bar.slots.secondary, {
            kind = "secondary", width = 120, fit = true, minWidth = 100,
            key = "LOGISTICS_MARK_DONE", fallback = "Mark as done",
            onClick = function()
                local key = view.markDoneKey
                if key == nil or S.shownAt(view, { key = key }) ~= nil then return end
                self:SetLogisticsTick(key, true, view.markDoneSequence)
                view.advanceFrom = key
                remember(view, view.markDoneUid, "done", BAR_TEXT.markedDone)
                refreshSection(self, view.sectionId)
            end,
        })
    end
    if view.markDone == nil then return nil end
    view.markDoneKey, view.markDoneUid = row.key, row.taskUid
    view.markDoneSequence = sequence
    S.shownAt(view, row)
    if bar:Primary() ~= nil then
        if view.primary ~= nil then call(view.primary, "Disarm") end
        bar:SetPrimary(nil)
    end
    if bar:Secondary() ~= view.markDone then bar:SetSecondary(view.markDone) end
    view.primary, view.mechanism = nil, "checklist"
    return view.markDone
end

function S.dropMarkDone(view)
    local bar = view.bar
    if bar ~= nil and view.markDone ~= nil and bar:Secondary() == view.markDone then
        bar:SetSecondary(nil)
    end
end

-- The button has already set the state's title; this adds the family's own sentence.
local function onOutcome(self, view, family, ctx, result, code)
    local uid = type(ctx) == "table" and ctx.taskUid or nil
    if result == "attempted" then
        -- A guided row reports "attempted" each time it is armed, which must not erase what the
        -- player did by hand.
        if view.mechanism ~= "player-executes" then view.said = nil end
        return
    end
    if result == "blocked" then
        local stop = view.stop
        view.stop = nil
        view.combineStop = nil
        if stop == nil or stop.word == nil then return end
        local word = stop.word
        local sentence = type(stop.sentence) == "function" and stop.sentence()
            or refusalSentence(self, stop.family, word, stop.diff)
        if DIFF_WORDS[word] ~= nil then
            if view.bar ~= nil and sentence ~= nil then
                view.bar:SetState("review", { becauseResolver = function() return sentence end })
            end
            -- The player combines the stacks in the bags, so the bag update clears this review, not
            -- a press.
            if stop.family == "destroy" and type(stop.diff) == "table"
                and type(stop.diff.combine) == "table" then
                view.combineStop = stop
            end
            return
        end
        -- A state, not a difference: the next paint arms the press again once it clears.
        standDown(view, view.primary, REFUSAL_KIND[word] or "disarmed",
            function() return sentence end, S.stoppedTitle(view.sectionId, word))
        return
    end
    if result == "failed" then
        local word, diff = view.failWord, view.failDiff
        view.failWord, view.failDiff = nil, nil
        local sentence = refusalSentence(self, family, word, diff)
        if sentence ~= nil then
            remember(view, uid, code == "refused_by_client" and "refused"
                or (REFUSAL_KIND[word] or "disarmed"), function() return sentence end)
        end
        -- A mail stopped at its click spent nothing, and what stopped it (a letter, another item on
        -- the Send tab) goes without an event, so the press stands ready again.
        if family == "mail" and word ~= nil and code ~= "refused_by_client" then
            refreshSection(self, view.sectionId)
        end
        return
    end
    if result ~= "unknown" then return end
    local flight, pressed = view.flight, view.pressed
    if flight ~= nil and not flight.done then
        -- When the button's own deadline decides `unknown`, the adapter must still settle, because
        -- that records the receipt.
        flight.done = true
        if flight.family == "vendor_buy" then ask(self, "VendorBuySettle", flight.prepared)
        elseif flight.family == "destroy" then ask(self, "DestroySettleOutcome", flight.prepared)
        end
        S.watchLate(view, flight)
    elseif pressed ~= nil and pressed.taskUid == uid then
        -- An error of ours ended it, after the game had its call or before. A call the adapter knows of
        -- settles as any press's.
        view.pressed = nil
        if pressed.prepared.attempted == true then view.flight = pressed end
        S.watchLate(view, pressed)
    end
end

-- Keeps a purchase or a mail the game never answered. What still comes, the goods or the mailbox's
-- word, is credited once, which also releases the press. Where nothing comes `S.letGo` releases it, but
-- for a cast the destroy adapter knows of, whose press that gives back itself.
function S.watchLate(view, flight)
    local prepared = flight.prepared
    if type(prepared) ~= "table" then return end
    if flight.family ~= "destroy" or prepared.attempted ~= true then
        view.held = view.held or {}
        view.held[flight.taskUid] = flight
    end
    if flight.family ~= "mail" and (flight.family ~= "vendor_buy" or prepared.settled ~= "unknown") then
        return
    end
    view.late = { family = flight.family, prepared = prepared, taskUid = flight.taskUid,
        rowKey = flight.rowKey }
end

-- What says that the game has had its turn after a press of the section: its window opened anew or, for
-- a destroy, which has none, a change in the bags.
S.HEARD = { MAIL_SHOW = "mail", MERCHANT_SHOW = "vendor", BAG_UPDATE_DELAYED = "destroy" }

-- Before arming: lifts the lock of a press nobody saw end, once its answer can no longer come and its
-- goods stand as the click found them, or once the task has a new revision, which counts from zero.
function S.letGo(self, view, row)
    local uid = row ~= nil and row.taskUid or nil
    local held = uid ~= nil and view.held ~= nil and view.held[uid] or nil
    if held == nil then return end
    if UI.IsUnknownLatched(uid) then
        local late, flight = view.late, view.flight
        if (late ~= nil and late.taskUid == uid)
            or (flight ~= nil and not flight.done and flight.taskUid == uid) then
            return
        end
        if held.prepared.taskRevision == row.revision then
            local now = held.heard ~= view.heard and held.goods ~= nil and S.goodsIn(self, held.prepared)
            if not now then return end
            for id, count in pairs(held.goods) do
                if now[id] ~= count then return end
            end
        end
        UI.ClearUnknownLatch(uid)
        if view.said ~= nil and view.said.taskUid == uid then view.said = nil end
        view.handOn = { key = row.key }
    end
    view.held[uid] = nil
end

-- Says "nobody has confirmed this yet" on the hover of the guided row's try press, while that is
-- so.
function S.notVerifiedHover(self, primary, family)
    local try = type(primary) == "table" and primary.tryMechanism or nil
    local press = type(try) == "table" and try.press or nil
    if press == nil or press._notVerifiedHover or type(UI.AttachTooltip) ~= "function" then
        return false
    end
    press._notVerifiedHover = true
    return (pcall(UI.AttachTooltip, press, {
        captionFn = function() return call(try, "Words") end,
        bodyFn = UI.TryWarningText,
        reasonFn = function()
            local verdict = familyEvidence(self, family)
            if verdict == "available" or verdict == "harness_only" then return nil end
            return STATE_TEXT["not-verified"]()
        end,
    }))
end

-- Every caption the section's primary press can carry, so the bar gives its slot one width.
S.PRIMARY_FAMILY = {
    warehouse = { "MOVE_NEXT", function() return ask(BBB, "WarehouseRunCaption") end },
    mail = { "SEND_NEXT" },
    destroy = { "DESTROY_NEXT" },
    vendor = { "BUY_NEXT", "MARK_SOLD" },
}

-- WoW frames cannot be destroyed, so each press is kept and mounted again.
local function mountPrimary(self, view, family)
    local bar = view.bar
    if bar == nil then return nil end
    if family == "vendor_sell" then
        if view.mark == nil then
            view.mark = UI.Button(bar.slots.primary, {
                kind = "primary", width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
                -- Records a sale the player made; it sells nothing.
                key = "UI_CONFIRM_MARK_SOLD", fallback = "Mark as sold",
            })
        end
        if bar:Primary() ~= view.mark then
            if view.primary ~= nil then call(view.primary, "Disarm") end
            bar:SetPrimary(view.mark)
        end
        view.primary, view.family, view.mechanism = view.mark, family, "checklist"
        return view.mark
    end
    local mechanism = effectiveMechanism(family)
    view.primaries = view.primaries or {}
    local key = family .. "/" .. mechanism
    local primary = view.primaries[key]
    if primary == nil then
        primary = UI.ConfirmButton(bar.slots.primary, {
            family = family,
            mechanism = mechanism,
            caption = CONFIRM_CAPTION[family],
            width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
            -- Set at build because the mechanism can change at runtime.
            guided = { instructionId = "GENERIC" },
            actionBar = bar,
            revalidate = function(ctx) return revalidateFor(self, view, family, ctx) end,
            freshnessFromRevalidate = true,
            perform = function(ctx) return performFor(view, family, ctx) end,
            outcome = function(ctx, result, code)
                onOutcome(self, view, family, ctx, result, code)
            end,
            onRefresh = function() refreshSection(self, view.sectionId) end,
            -- Called when the player tries the button again and when the client refuses it. Only
            -- the first lifts the adapter's latch.
            onMechanismChanged = function(_, moved)
                if moved ~= nil and moved ~= "player-executes"
                    and LATCH_CLEAR[family] ~= nil then
                    ask(self, LATCH_CLEAR[family])
                end
                refreshSection(self, view.sectionId)
            end,
        })
        if primary == nil then return nil end
        view.primaries[key] = primary
    end
    if bar:Primary() ~= primary then
        if view.primary ~= nil and view.primary ~= primary then
            call(view.primary, "Disarm")
        end
        bar:SetPrimary(primary)
    end
    S.notVerifiedHover(self, primary, family)
    view.primary, view.family, view.mechanism = primary, family, mechanism
    return primary
end

-- Measured on every paint, so a translated caption is not cut and a short one takes no room it does
-- not need.
local PRESS_MIN = 60

local function fitPress(press)
    if press == nil or press.caption == nil then return press end
    local width = press:FitWidth()
    local ceiling = UI.ACTION_BAR_TERTIARY_MAX or 200
    if width > ceiling then width = ceiling end
    call(press, "SetWidth", width)
    return press
end

-- A skip in force offers only its undo.
local function skipPresses(self, view, row)
    if row.origin == "local" then return {} end
    local item = soleItem(row)
    local presses = {}
    if self:LogisticsTaskSkipped(row.key, self:LogisticsPlanSequence()) then
        presses[1] = fitPress(view.unskipTask)
    elseif item ~= nil and self:LogisticsIgnored(item) then
        presses[1] = fitPress(view.unskip)
    else
        -- Mark as done already closes a row made by hand.
        if row.handOnly == nil or row.blocked then presses[1] = fitPress(view.skipTask) end
        if item ~= nil then presses[#presses + 1] = fitPress(view.skip) end
    end
    return presses
end

-- Keeps the bar's refusal for the selected row, so its badge says the same. Every other row's is
-- dropped; `row` nil drops them all.
function S.noteRefusal(self, view, row, word, sequence)
    local map = view.refused
    local key = type(row) == "table" and row.key or nil
    local touched = nil
    if map ~= nil then
        for other in pairs(map) do
            if other ~= key then
                touched = touched or {}
                touched[#touched + 1] = other
            end
        end
    end
    if touched == nil and (map and key and map[key] or nil) == word then return end
    if map == nil then
        map = {}
        view.refused = map
    end
    for i = 1, touched and #touched or 0 do map[touched[i]] = nil end
    if key ~= nil then
        map[key] = word
        touched = touched or {}
        touched[#touched + 1] = key
    end
    local provider, list = view.provider, view.list
    if provider == nil or list == nil then return end
    -- A state the last fill did not write can widen the State column, so the list lays its columns
    -- again.
    local written, grew = S.written[view.sectionId], false
    for i = 1, #touched do
        local shown, ordinal = provider:RowFor(touched[i])
        if ordinal ~= nil then
            local state, why = rowStateOf(self, shown, sequence, view)
            provider.cache:Set(ordinal, "state", state)
            provider.cache:Set(ordinal, "why", why or "")
            local known = written == nil
            for j = 1, written and #written or 0 do
                if written[j][1] == state and (written[j][2] or "") == (why or "") then
                    known = true
                    break
                end
            end
            if not known then
                written[#written + 1] = { state, why }
                grew = true
            end
        end
    end
    call(list, grew and "SetProvider" or "Refresh", grew and provider or nil)
    -- The sidebar counts rows as this list reads them.
    if S.announceBadge ~= nil then S.announceBadge(view.sectionId) end
end

-- States no press can clear. A window to open, a cast to make or a call with the game is not one.
S.faults = { disarmed = true, blocked = true, refused = true, stale = true }

-- A row that comes under the pointer after a click (the next task, or the rest of a purchase) must
-- not take a second quick click. The first call notes when it was shown and answers that time for
-- `UI.CONFIRM_SETTLE_SECONDS`. `UI.ConfirmButton` takes it from its context and ignores clicks so
-- long; Mark as done and Mark as sold ask here. The player's own pick ends the wait.
function S.shownAt(view, row)
    local handOn = view.handOn
    if handOn == nil then return nil end
    local now = frameNow()
    if row == nil or handOn.key ~= row.key or now == nil then
        view.handOn = nil
        return nil
    end
    if handOn.at == nil then handOn.at = now end
    if (now - handOn.at) >= (UI.CONFIRM_SETTLE_SECONDS or 0.4) then
        view.handOn = nil
        return nil
    end
    return handOn.at
end

local standDownRun

function S.paintBarNow(self, view, row, sequence)
    local bar = view.bar
    if bar == nil then return end
    S.holdSent(self, view)
    if view.sectionId == "warehouse" and standDownRun ~= nil then standDownRun(view) end
    -- A press with the game stays mounted whatever row is selected: a remount would disarm it
    -- before its answer comes.
    if inFlight(bar:Primary()) then return end
    S.letGo(self, view, row)
    local family = familyOf(view.sectionId, row)
    local primary = mountPrimary(self, view, family)
    S.dropMarkDone(view)
    if inFlight(primary) then return end
    local phase = primaryPhase(primary)
    if phase == "review" and row ~= nil and view.armedKey == row.key then
        -- A press locked on an unknown outcome stands in this phase too, with no difference to show.
        -- Once the lock is lifted it is armed again, and takes no click for a moment (`S.shownAt`).
        local panel = bar.diffPanel
        if panel == nil or panel:Diff() ~= nil or UI.IsUnknownLatched(row.taskUid) then return end
        view.handOn = { key = row.key }
    end
    -- A refusal left on another row's badge goes with the selection.
    S.noteRefusal(self, view, row, row and view.refused and view.refused[row.key] or nil,
        sequence)

    -- Drop the armed reading while the row cannot be worked, or it would count whatever happens in
    -- the meantime.
    local calls = GUIDED_OBSERVE[family]
    local function dropHandoff()
        if calls ~= nil and calls.arm ~= nil then view.baseline = nil end
    end

    if row == nil then
        view.baseline = nil
        view.armedKey = nil
        bar:ClearContext()
        bar:SetTertiary({})
        -- A prompt, not a fault, so it takes the neutral state.
        standDown(view, primary, "disarmed",
            view.sectionId == "mail" and BAR_TEXT.pickMailRow or BAR_TEXT.pickRow,
            BAR_TEXT.nothingSelected)
        -- Where the whole section is switched off, a hint to pick a row would promise a press.
        if S.sectionOff(self, view.sectionId) then bar:SetState("idle") end
        bar:SetPrimary(nil)
        return
    end
    local rowChanged = view.armedKey ~= row.key
    view.armedKey = row.key
    if rowChanged then
        -- When the list moves on, the last outcome stays under the addon's own press. A row worked
        -- by hand shows its own instruction instead.
        if view.carrySaid and view.said ~= nil and view.mechanism == "insecure-call" then
            view.said.taskUid = rowIdent(row)
        else
            view.said = nil
        end
        view.baseline = nil
    end
    view.carrySaid = nil
    bar:SetTertiary(skipPresses(self, view, row))

    -- The plan counts a finished task until the next sync, so without this check a press would buy
    -- or destroy the same again.
    if row.done or self:LogisticsTicked(row.key, sequence) then
        dropHandoff()
        bar:SetContext(contextFor(self, view, row, nil, family))
        local said = view.said
        if said ~= nil and said.taskUid == rowIdent(row) then
            standDown(view, primary, said.kind, said.because)
        else
            -- Only Mark as done ticks such a row.
            standDown(view, primary, "done", row.handOnly ~= nil and not row.done
                and BAR_TEXT.markedDone or BAR_TEXT.doneRow)
        end
        return
    end

    if row.origin ~= "local" and self:LogisticsTaskSkipped(row.key, sequence) then
        dropHandoff()
        bar:SetContext(contextFor(self, view, row, nil, family))
        standDown(view, primary, "disarmed", BAR_TEXT.skippedTask, BAR_TEXT.skippedTitle)
        return
    end

    if row.manual then
        dropHandoff()
        bar:SetContext(contextFor(self, view, row, nil, family))
        standDown(view, primary, "guided", function() return ask(self, "WarehouseText", "byHand") end)
        return
    end

    if row.handOnly ~= nil and not row.blocked then
        dropHandoff()
        bar:SetContext(contextFor(self, view, row, nil, family))
        local press = S.mountMarkDone(self, view, row, sequence)
        if S.fightingNow() then
            call(press, "SetReason", "IN_COMBAT")
            bar:SetState("combat", {})
            return
        end
        call(press, "SetReason", nil)
        local sentence = refusalSentence(self, family, row.handOnly)
        bar:SetState("guided", { becauseResolver = function() return sentence end,
            tone = S.toneFor("guided") })
        return
    end

    if row.blocked then
        dropHandoff()
        bar:SetContext(contextFor(self, view, row, nil, family))
        local kind = S.stoppedKind(row.reason, REFUSAL_KIND[row.reason] or "disarmed")
        standDown(view, primary, kind, function()
            return self:LogisticsBlockedText(row.reason, family, row.assigned)
        end, S.stoppedTitle(view.sectionId, row.reason))
        return
    end

    -- A send can still be open after its press has settled: waiting for the mailbox's Send, the
    -- game's transfer question or the server. Nothing may be pressed until it closes.
    if family == "mail" then
        local sending = ask(self, "MailSendState")
        if type(sending) == "table" and (sending.inFlight or view.sent ~= nil) then
            bar:SetContext(contextFor(self, view, row, nil, family))
            local said = view.said
            if said ~= nil and said.taskUid == row.taskUid then
                standDown(view, primary, said.kind, said.because)
            else
                standDown(view, primary, sending.secureConfirm and "blizzard_confirm"
                    or "pending", nil)
            end
            return
        end
    end

    -- Keep the reading from before the sale: a new one would see bags the sale already emptied. It
    -- is taken again only for another task, once it has been recorded, or when the adapter calls it
    -- stale. It waits while the item is skipped.
    local prepared, word, diff
    local skipped = self:LogisticsIgnored(row.itemKey)
    if family == "vendor_sell" then
        local held = view.sellHeld
        if skipped then
            prepared, word, diff = prepareFor(self, family, row.taskUid)
        elseif held == nil or held.taskUid ~= row.taskUid or held.recorded
            or ask(self, "VendorSellHeldStale", held) == true then
            view.sellHeld = nil
            prepared, word, diff = prepareFor(self, family, row.taskUid)
            if prepared ~= nil then view.sellHeld = prepared end
        else
            prepared = held
        end
    elseif family == "destroy" then
        -- Kept between repaints: one that comes between the player's own cast and its bag event would
        -- find the stack gone, and the row would lose the reading that cast is counted from.
        -- `destroyStale` says that the bags, a lock or a fight changed.
        local cached = view.destroyPrep
        if cached == nil or cached.taskUid ~= row.taskUid or cached.sequence ~= sequence
            or cached.skipped ~= skipped or view.destroyStale then
            if rowChanged then ask(self, "DestroySelectTask", row.taskUid) end
            prepared, word, diff = prepareFor(self, family, row.taskUid)
            view.destroyPrep = { taskUid = row.taskUid, sequence = sequence, skipped = skipped,
                prepared = prepared, word = word, diff = diff }
            view.destroyStale = nil
        else
            prepared, word, diff = cached.prepared, cached.word, cached.diff
        end
    else
        prepared, word, diff = prepareFor(self, family, row.taskUid, row.localKey)
    end
    bar:SetContext(contextFor(self, view, row, prepared, family))
    -- The card shows the reading the press is armed with.
    if family == "mail" and prepared ~= nil then
        S.showMail(view, ask(self, "MailSendContents", prepared))
    end

    if prepared == nil then
        dropHandoff()
        local sentence = refusalSentence(self, family, word, diff)
        -- Combining stacks is the player's move, not a fault.
        if word == "min_stack_short" and type(diff) == "table"
            and type(diff.combine) == "table" then
            S.noteRefusal(self, view, row, "combine", sequence)
            standDown(view, primary, "guided", function() return sentence end)
            return
        end
        local kind = S.stoppedKind(word, REFUSAL_KIND[word] or "disarmed")
        S.noteRefusal(self, view, row, S.faults[kind] and word or nil, sequence)
        standDown(view, primary, kind, function()
            return sentence
        end, S.stoppedTitle(view.sectionId, word))
        return
    end
    S.noteRefusal(self, view, row, nil, sequence)

    if family == "vendor_sell" then
        ask(self, "VendorSellBindMark", primary, {
            prepared = prepared,
            onResult = function(outcome, detail)
                -- A sale short of the task's quantity is progress: the row stays, and the next
                -- reading starts from the bags as they are then.
                local progress = type(prepared.progress) == "table" and prepared.progress
                    or nil
                local want = progress and tonumber(progress.requestedQty) or 0
                local total = progress and tonumber(progress.qty) or 0
                if outcome == "confirmed" and want > 0 and total < want then
                    view.handOn = { key = row.key }
                    remember(view, row.taskUid, "done", function()
                        return BAR_TEXT.soldPart(want - total, want)
                    end)
                elseif outcome == "confirmed" then
                    local sold = type(detail) == "table" and tonumber(detail.sold) or 0
                    self:SetLogisticsTick(row.key, true, sequence)
                    view.advanceFrom = row.key
                    remember(view, row.taskUid, "done", function()
                        return BAR_TEXT.sold(sold)
                    end)
                else
                    view.sellHeld = nil
                    remember(view, row.taskUid, "guided", BAR_TEXT.notSold)
                end
                refreshSection(self, view.sectionId)
            end,
        })
        S.shownAt(view, row)
        local mark = call(primary, "GetScript", "OnClick")
        call(primary, "SetScript", "OnClick", function(...)
            if mark ~= nil and S.shownAt(view, row) == nil then return mark(...) end
        end)
        call(primary, "SetUIEnabled", true)
        if view.said ~= nil and view.said.taskUid == rowIdent(row) then
            bar:SetState(view.said.kind, { becauseResolver = view.said.because })
        else
            bar:SetState("guided", { becauseResolver = function()
                return guidedSentence(self, family, prepared)
            end, tone = S.toneFor("guided") })
        end
        return
    end

    -- Figures that change under a resting pointer stand a moment before a click takes them, as a row
    -- that comes under it does.
    local drawn = view.drawnPress
    if drawn ~= nil and drawn.key == row.key and drawn.family == family
        and factsDiff(family, drawn.prepared, prepared) ~= nil then
        view.handOn = { key = row.key }
    end
    view.drawnPress = { key = row.key, family = family, prepared = prepared }

    local ctx = { taskUid = row.taskUid, localKey = row.localKey, prepared = prepared,
        asOf = frameNow(), shownAt = S.shownAt(view, row) }
    call(primary, "SetContext", ctx)
    if view.mechanism == "player-executes" then
        -- The family's own instruction is more exact than the generic one.
        bar:SetState("guided", { becauseResolver = function()
            return guidedSentence(self, family, prepared)
        end, tone = S.toneFor("guided") })
        -- The reading the player's own drag, cast or purchase is measured against. It is held until
        -- the bags show the change.
        if calls ~= nil then
            local held = view.baseline
            local standing = (held ~= nil and held.ident == rowIdent(row))
                and held.prepared or nil
            if calls.arm ~= nil then
                if ask(self, calls.arm, prepared, standing) then
                    view.baseline = { taskUid = row.taskUid, ident = rowIdent(row),
                        prepared = prepared, rowKey = row.key }
                else
                    view.baseline = nil
                end
            elseif standing == nil then
                view.baseline = { taskUid = row.taskUid, ident = rowIdent(row),
                    prepared = prepared, rowKey = row.key }
            end
        end
        if view.said ~= nil and view.said.taskUid == rowIdent(row) then
            bar:SetState(view.said.kind, { becauseResolver = view.said.because })
        end
        return
    end
    -- A reading left from the guided row would count this press's goods a second time.
    dropHandoff()
    -- The player casts the spell first; the press stays grey until the client reports it pending.
    if family == "destroy" and prepared.mechanic == "cast_then_use"
        and ask(self, "DestroyState") ~= "cast_pending" then
        call(primary, "SetUIEnabled", false)
        bar:SetState("guided", { becauseResolver = function()
            return ask(self, "DestroyCastFirstText", prepared)
        end, tone = S.toneFor("guided") })
        return
    end
    if view.said ~= nil and view.said.taskUid == rowIdent(row) then
        bar:SetState(view.said.kind, { becauseResolver = view.said.because })
    end
end

-- Holds the bar's layout, so one paint lays it out once.
local function paintBar(self, view, row, sequence)
    local bar = view.bar
    if bar == nil or type(bar.HoldLayout) ~= "function" then
        return S.paintBarNow(self, view, row, sequence)
    end
    bar:HoldLayout()
    local ok, err = pcall(S.paintBarNow, self, view, row, sequence)
    bar:ReleaseLayout()
    if not ok then error(err, 0) end
end

-- ── The Warehouse note ──────────────────────────────────────────────────────

local function coverageOf(sections, place)
    if type(sections) ~= "table" then return nil end
    for _, section in ipairs(sections) do
        for _, entry in ipairs(section.coverage or {}) do
            if entry.location == place then return entry.coverage end
        end
    end
    return nil
end

-- Names the item when every replaced move is of one item.
local function coveredNote()
    local count = coveredPlanMoves.count
    if count <= 0 then return nil end
    local ids, one = coveredPlanMoves.itemIds, nil
    for i = 1, #ids do
        if one == nil then one = ids[i] elseif ids[i] ~= one then one = false end
    end
    local name = one and #ids == count and safe(S.itemNameOf(one), 64) or nil
    if name ~= nil and count == 1 then
        return BBB.FormatLabel("LOGISTICS_NOTE_COVERED_ITEM_ONE",
            "The task list's move of %s is skipped: your own rule for it wins.", name)
    elseif name ~= nil then
        return BBB.FormatLabel("LOGISTICS_NOTE_COVERED_ITEM",
            "%d task-list moves of %s are skipped: your own rule for it wins.", count, name)
    elseif count == 1 then
        return BBB.FormatLabel("LOGISTICS_NOTE_COVERED_ONE",
            "%d task-list move is skipped: your own rule for that item wins.", count)
    end
    return BBB.FormatLabel("LOGISTICS_NOTE_COVERED_MANY",
        "%d task-list moves are skipped: your own rules for those items win.", count)
end

-- With no row selected: how many moves could not be worked out. Over a task's move: what the last
-- sync saw of its places, where this visit cannot read them. A rule's move goes by the bags and the
-- bank alone.
local function coverageNote(self, row)
    if row ~= nil and row.origin == "local" then return nil end
    local sections = self:LogisticsPlanSections()
    if type(sections) ~= "table" then return nil end
    -- Only sections for this character. One whose scope cannot be placed is kept, as the loop check
    -- keeps it.
    local own = {}
    for _, section in ipairs(sections) do
        if ask(self, "MoveSectionTakesUs", section.scope) ~= false then
            own[#own + 1] = section
        end
    end
    sections = own
    if row == nil then
        -- A section for a whole realm names the character of each.
        local unplanned, player = 0, safe(ask(self, "GetPlayerName"), 64)
        for _, section in ipairs(sections) do
            for _, move in ipairs(section.blocked or {}) do
                if move.character == nil or player == nil or move.character == player then
                    unplanned = unplanned + 1
                end
            end
        end
        if unplanned == 0 then return nil end
        if unplanned == 1 then
            return BBB.FormatLabel("LOGISTICS_NOTE_UNPLANNED_ONE",
                "%d move could not be worked out from what the last sync saw.", unplanned)
        end
        return BBB.FormatLabel("LOGISTICS_NOTE_UNPLANNED_MANY",
            "%d moves could not be worked out from what the last sync saw.", unplanned)
    end
    local parts, unseen = {}, false
    for _, place in ipairs({ row.from, row.to }) do
        local verdict = ask(self, "MoveEndpoint", place) and "observed" or coverageOf(sections, place)
        if verdict ~= nil then
            unseen = unseen or verdict ~= "observed"
            parts[#parts + 1] = BBB.FormatLabel("LOGISTICS_NOTE_PLACE", "%s: %s",
                safe(wordFor(PLACE_TEXT, place), 64) or "?", wordFor(COVERAGE_TEXT, verdict))
        end
    end
    if not unseen then return nil end
    return parts[2] == nil and parts[1]
        or BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s", parts[1], parts[2])
end

local function noteFor(self, row)
    local own, covered = coverageNote(self, row), coveredNote()
    if own ~= nil and covered ~= nil then
        return BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s", own, covered)
    end
    return own or covered
end

-- ── The Warehouse's one press ───────────────────────────────────────────────
--
-- `WarehouseRunPress` works the whole list, one stack after another, from the player's press. Once
-- the client has refused moves, each row is worked by hand.
function S.paintRunNow(self, view, row, runSteps)
    local bar = view.bar
    if bar == nil then return end
    if view.runPress == nil then
        view.runPress = ask(self, "WarehouseRunPress", bar, {
            onRefresh = function() refreshSection(self, "warehouse") end,
            -- After a refusal the next paint shows a guided row, and the sentence has to stand on
            -- it.
            onEnded = function(_, sentence, kind)
                if kind ~= "refused" then return end
                local selected = view.armedKey and view.provider
                    and view.provider:RowFor(view.armedKey) or nil
                view.said = { taskUid = rowIdent(selected) or view.armedKey, kind = kind,
                    because = sentence }
            end,
        })
        -- The press asks for no repaint when it holds a refusal, so the section repaints here.
        local made = view.runPress
        if made ~= nil and made.button ~= nil then
            call(made.button, "HookScript", "OnClick", function()
                local said = made.said
                if type(said) == "table" and said.hold then refreshSection(self, "warehouse") end
            end)
        end
    end
    local press = view.runPress
    if press == nil or press.button == nil then
        return paintBar(self, view, row, self:LogisticsPlanSequence())
    end
    if bar:Primary() ~= press.button then
        if view.primary ~= nil and view.primary ~= press.button then
            call(view.primary, "Disarm")
        end
        bar:SetPrimary(press.button)
    end
    view.primary, view.family, view.mechanism = press.button, "move", "insecure-call"
    view.armedKey = row and row.key or nil
    view.baseline = nil
    bar:SetTertiary(row and skipPresses(self, view, row) or {})
    press:Paint((runSteps and runSteps()) or ask(self, "WarehouseRunSteps") or {},
        { bannerSaysRelease = S.releaseOffText(self, "warehouse") ~= nil })
end

local function paintRun(self, view, row, runSteps)
    local bar = view.bar
    if bar == nil or type(bar.HoldLayout) ~= "function" then
        return S.paintRunNow(self, view, row, runSteps)
    end
    bar:HoldLayout()
    local ok, err = pcall(S.paintRunNow, self, view, row, runSteps)
    bar:ReleaseLayout()
    if not ok then error(err, 0) end
end

-- A first move only the player can clear (a full bank) holds the press. Call this after the press's
-- own paint, which asks for that move again.
function S.followRunHold(self, view, rows, sequence, runSteps)
    local said = view.runPress and view.runPress.said or nil
    local word = type(said) == "table" and said.hold and said.prepared and said.reason or nil
    local first = word ~= nil and runSteps ~= nil and runSteps()[1] or nil
    local row = type(first) == "table" and view.provider ~= nil
        and view.provider:RowFor(first.key) or nil
    S.noteRefusal(self, view, row, row ~= nil and word or nil, sequence)
    if row == nil then return end
    local refused, outOf = S.refusedRows(self, rows, sequence)
    say(view.banner, self:LogisticsStateText("warehouse", "blocked", refused + 1, outOf))
end

-- The run's Stop leaves when rows are worked by hand again.
standDownRun = function(view)
    local press = view.runPress
    if press == nil or view.bar == nil then return end
    if view.bar:Secondary() == press.stop then view.bar:SetSecondary(nil) end
    call(press.stop, "Hide")
end

-- ── Painting a section ──────────────────────────────────────────────────────

-- Must equal the inset in UI/List.lua's `placeStateView`.
S.STATE_PAD = 8
-- Room for the title of an empty Opened or Sent list: the header and two rows.
S.MAIL_STATE_TITLE_MIN = 22 + 2 * 20

-- A list that shows its own state (a search with no match, with its Clear search press) needs that
-- state's full height.
function S.listNeed(view, floor)
    local list = view.list
    local rowHeight = list and tonumber(list._rowHeight) or 20
    local headerHeight = list and tonumber(list._headerHeight) or 22
    local count = view.provider and view.provider:count() or 0
    local need = headerHeight + math.max(floor, count) * rowHeight + 2
    local said = list and list.stateView or nil
    if count == 0 and said ~= nil and call(said, "IsShown") ~= false
        and type(said.ContentHeight) == "function" then
        need = math.max(need, (tonumber(said:ContentHeight()) or 0) + 2 * S.STATE_PAD + 2)
    end
    return need
end

function S.titleRowHeight(view)
    local row = view.container and view.container.titleRow or nil
    local height = row ~= nil and tonumber(call(row, "Height")) or nil
    if height == nil or height <= 1 then height = tonumber(UI.SECTION_TITLE_ROW) or TITLE_HEIGHT end
    return height
end

function S.setMeta(view, text)
    if view.meta == nil then return end
    -- The band gives a width only to a line that has words.
    if type(text) == "string" and text ~= "" then view.meta:SetUntrusted(text) else view.meta:Clear() end
    call(view.container and view.container.titleRow, "Layout")
end

-- The height of everything but the lists, gaps included, and whether a card is shown.
function S.stackedAround(view)
    local used, carded = S.titleRowHeight(view), false
    for _, child in ipairs({ view.banner, view.detail, view.bar }) do
        if child ~= nil and call(child, "IsShown") ~= false then
            local h = type(child.ContentHeight) == "function" and child:ContentHeight() or 0
            if h > 0 then
                used = used + h + (child == view.banner and S.TEXT_GAP or SECTION_GAP)
                if child == view.detail then carded = true end
            end
        end
    end
    return used, carded
end

-- The task list takes what its rows need, at most 45% of the room; the Opened, Sent or To send list
-- takes the rest. Neither goes under one row.
local function mailSplit(view, height)
    local spec = view.planSpec
    if spec == nil or type(height) ~= "number" or height <= 0 then return end
    -- Measure the card whole before anything is laid out around it.
    S.capMail(view, nil)
    local pane, paneSpec = S.mailPane(view)
    if type(pane) ~= "table" or type(pane.FixedHeight) ~= "function" then pane = nil end
    local paneFixed = pane ~= nil and pane:FixedHeight("whole") or 0
    -- Work with the bar's height at rest, so the lists do not move when the bar gains or loses a
    -- line. `grown` is what its current state adds.
    local own = pane ~= nil and pane.bar or nil
    local bar = own ~= nil and call(own, "IsShown") ~= false and own or view.bar
    local barNow = bar ~= nil and call(bar, "IsShown") ~= false
        and tonumber(call(bar, "ContentHeight")) or 0
    local rest = UI.ActionBarRestHeight(tonumber(call(bar, "GetWidth")), 1)
    local grown = barNow > rest and barNow - rest or 0
    if own ~= nil and bar == own and barNow > 0 then grown = barNow - rest end
    local function listRoom()
        return height - S.stackedAround(view) - S.TEXT_GAP - SECTION_GAP - paneFixed + grown
    end
    local banner = view.banner
    if banner ~= nil then
        local said = banner:GetText()
        banner._holdYields = (said == nil or said == "") or nil
    end
    local lists = listRoom()
    -- Where there is still too little room, give way in this order: the lower list's note, its
    -- rows, then the card, which scrolls. The bar keeps the foot.
    local empty = pane ~= nil and call(pane, "IsEmpty") == true
    local floor = empty and S.MAIL_STATE_TITLE_MIN or MAIL_LIST_HEAD
    local short = FIT_LIST_MIN + floor - (lists - grown)
    local card = view.detail
    local folded = nil
    if short > 0 and pane ~= nil and card ~= nil and card._mailShown == true then
        folded, paneFixed = "note", pane:FixedHeight("note")
        lists = listRoom()
        short = FIT_LIST_MIN + floor - (lists - grown)
        if short > 0 then
            folded, paneFixed, floor = "list", pane:FixedHeight("list"), 0
            lists = listRoom()
            short = FIT_LIST_MIN - (lists - grown)
        end
    end
    if pane ~= nil then call(pane, "Fold", folded) end
    if short > 0 and S.capMail(view, short) then lists = listRoom() end
    local cap = (empty and folded ~= "list") and (lists - grown - S.MAIL_STATE_TITLE_MIN)
        or math.floor(lists * 0.45)
    local plan = math.min(S.listNeed(view, 1), cap)
    if plan < FIT_LIST_MIN then plan = FIT_LIST_MIN end
    if lists - plan < MAIL_LIST_MIN then plan = math.max(FIT_LIST_MIN, lists - MAIL_LIST_MIN) end
    -- A taller bar takes rows from the lower list first, and only then from the task list.
    if lists - grown - plan < floor then plan = math.max(FIT_LIST_MIN, lists - grown - floor) end
    local rows = folded == "list" and 0
        or math.max(floor, math.min(MAIL_LIST_MIN, lists - grown - plan))
    spec.height = plan
    if paneSpec ~= nil then paneSpec.min = paneFixed + rows end
    if pane ~= nil and type(pane.listSpec) == "table" then pane.listSpec.min = rows end
end

-- A card cut short greys the send and says why. Read after layout; `S.regateMail` repaints when a
-- resize changes the answer.
function S.gateMail(view)
    view.gateHeight = tonumber((call(view.stack, "Height")))
    view.gateCut = view.mailShown ~= nil and not S.mailWhole(view)
    local primary = view.primary
    if not view.gateCut or view.mechanism ~= "insecure-call"
        or primaryPhase(primary) ~= "armed" then
        return false
    end
    standDown(view, primary, "guided", BAR_TEXT.mailCut)
    call(view.stack, "Reflow")
    return true
end

function S.regateMail(view, height)
    if view.gateHeight == nil or view.gateHeight == height then return end
    view.gateHeight = height
    local cut = view.mailShown ~= nil and not S.mailWhole(view)
    local timer = _G.C_Timer
    if cut == view.gateCut or view.regateDue or type(timer) ~= "table"
        or type(timer.After) ~= "function" then
        return
    end
    view.regateDue = pcall(timer.After, 0, function()
        view.regateDue = nil
        BBB:RefreshLogisticsSection("mail")
    end) or nil
end

-- The list a mailbox visit landed on, then the player's pick, then To send while there is something
-- for another character, then Opened.
function S.mailListOf(view)
    local offered = view.mailSend ~= nil and ask(BBB, "MailLocalOffered") == true
    local picked = view.mailLanded or view.mailList
    if picked == "send" or picked == nil then
        if not offered then return "opened" end
        if picked == "send" then return picked end
        local reading = ask(BBB, "MailLocalReading")
        for _, group in ipairs(type(reading) == "table" and reading.groups or {}) do
            if not group.here then return "send" end
        end
        return "opened"
    end
    return picked
end

function S.mailPane(view)
    return view.mailShownList == "send" and view.mailSend or view.mailHistory, view.historySpec
end

-- The stack has one filling child, so the shown pane replaces the other.
function S.showMailList(view)
    local history, send = view.mailHistory, view.mailSend
    if history == nil then return end
    local list = S.mailListOf(view)
    view.mailShownList = list
    local pane, other = history, send
    if list == "send" then pane, other = send, history end
    call(other, "Hide")
    call(view.stack, "Replace", other, pane)
    call(pane, "Show")
    if list == "send" then
        call(send, "Refresh")
        return
    end
    history:SetKind(list)
    history:Refresh()
end

-- To send has its own bar, which gives way while the player works a task-list mail.
function S.oneMailBar(view, busy)
    if view.mailSend == nil then return end
    local planned = view.state ~= nil and STATE_VARIANT[view.state] == nil
    local send = view.mailShownList == "send"
    call(view.bar, planned and (busy or not send) and "Show" or "Hide")
    if send then call(view.mailSend, "SetBarShown", not (planned and busy)) end
end

-- With a mail ready at a mailbox, To send is shown whatever list was picked.
function S.enterMail(view)
    if view.container == nil then return end
    view.mailLanded = (ask(BBB, "MailLocalReady") or 0) > 0 and "send" or nil
    S.showMailList(view)
    if type(UI.SlideWindowOffMail) == "function" then UI.SlideWindowOffMail() end
end

local function reflow(view)
    local stack = view.stack
    if stack == nil then return end
    stack:Reflow()
    if view.planStack ~= nil then view.planStack:Reflow() end
    if view.localPane ~= nil then call(view.localPane, "Reflow") end
end

-- The next row in display order that a press can work.
local function nextRow(self, view, fromKey, sequence)
    local provider = view.provider
    if provider == nil then return nil end
    local after = false
    for _, row in ipairs(provider.rows) do
        if after then
            -- Read without `view`, so a stack a run is moving counts as workable.
            local state = rowStateOf(self, row, sequence)
            if state ~= "skipped" and state ~= "done" and state ~= "blocked"
                and state ~= "waiting" then
                return row
            end
        elseif row.key == fromKey then
            after = true
        end
    end
    return nil
end

-- The Opened and Sent lists have no search, so the box is shown only with the task list.
function S.placeMailSearch(view, shown)
    local list = view.list
    local search = list and list.search or nil
    if search == nil then return end
    shown = shown and type(list.IsFilterable) == "function" and list:IsFilterable() or false
    call(search, shown and "Show" or "Hide")
    local row = view.container and view.container.titleRow or nil
    if row == nil or view.metaToSearch == shown then return end
    view.metaToSearch = shown
    call(row, "Mount", "search", shown and search or nil, SEARCH_WIDTH)
end

BBB._seams.LogisticsRenderedState = function(sectionId)
    local view = views[sectionId]
    return view and view.state or nil
end

--- For a change no client event reports: a skip, a lock, a name allowed for mail.
function BBB:LogisticsSectionChanged(sectionId)
    local view = views[sectionId]
    if view ~= nil and view.container ~= nil then
        if onScreen(view.container) then
            self:RefreshLogisticsSection(sectionId)
        else
            view.dirty = true
        end
    end
    S.announceBadge(sectionId)
end

--- False for a section that has never been opened.
function BBB:RefreshLogisticsSection(sectionId)
    local view = views[sectionId]
    if view == nil or view.container == nil then return false end
    view.dirty = false

    -- The adapters register on first use; without this, a fresh session's rows would read
    -- `adapter_unsupported`.
    ask(self, "EnsureActionAdapters")

    -- Read the rows once per paint and share them: each read walks every task.
    local rows = self:LogisticsRows(sectionId) or {}
    local state, detail, total = self:LogisticsState(sectionId, rows)
    view.state = state
    local snapshot = planSnapshot(self)
    local sequence = snapshot and snapshot.planSequence or nil
    local pending = S.pendingRows(self, rows, sequence)
    local tabbed = S.tabbed(sectionId)
    if tabbed then
        resolveTab(self, view, rows, pending)
        applyTab(view)
    end

    -- Built once and shared by the banner and the press.
    local runSteps = nil
    if sectionId == "warehouse" then
        local built = nil
        runSteps = function()
            if built == nil then
                built = ask(self, "WarehouseRunSteps", rows)
                if type(built) ~= "table" then built = {} end
            end
            return built
        end
    end
    local text = self:LogisticsStateText(sectionId, state, detail, total)
    local own = nil
    if sectionId == "warehouse" then
        own = warehouseBanner(self, state, detail, runSteps)
        if not own and runSteps().manual then own = ask(self, "WarehouseText", "byHand") end
    end
    -- The lists below it show what there is.
    if sectionId == "mail" and STATE_VARIANT[state] ~= nil then
        own = false
    end
    -- A tabbed section says such a state in the pane, not in the banner.
    if tabbed and STATE_VARIANT[state] ~= nil then own = false end
    local quiet = state == "ready" or state == "not-verified"
    -- `not-verified` is the shipped default, so its blocked rows must still get their headline.
    if state == "not-verified" then
        local refused, outOf = S.refusedRows(self, rows, sequence)
        if refused > 0 then
            text = self:LogisticsStateText(sectionId, "blocked", refused, outOf)
            quiet = false
        end
    end
    if own ~= nil then
        say(view.banner, own or nil)
    else
        say(view.banner, (not quiet) and text or nil)
    end

    -- A refusal the bar read holds only for the task list it was read under.
    if view.refusedSequence ~= sequence then
        view.refused, view.refusedSequence = nil, sequence
    end
    view.runKey = nil
    if sectionId == "warehouse" then
        local run = ask(self, "MoveRunState")
        if type(run) == "table" and (run.status == "running" or run.status == "stopping")
            and type(run.steps) == "table" then
            local step = run.steps[tonumber(run.index) or 0]
            view.runKey = type(step) == "table" and step.key or nil
        end
    end
    if view.provider and view.list then
        view.provider:Fill(rows, function(row) return rowStateOf(self, row, sequence, view) end)
        view.list:SetProvider(view.provider)
    end
    if view.meta then
        -- A state that replaces the list has no rows to count.
        if tabbed and view.tab == tabbed.localTab and view.localPane ~= nil then
            view.metaBase = call(view.localPane, "MetaText")
        elseif tabbed and tabbed.counts then
            -- Only what no tab says.
            local hidden = STATE_VARIANT[state] == nil and self:LogisticsLockHidden(sectionId) or 0
            view.metaBase = hidden > 0 and BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d",
                label("ITEM_LOCK_REASON", "Locked"), hidden) or nil
        else
            view.metaBase = STATE_VARIANT[state] == nil
                and self:LogisticsFooterText(sectionId, pending) or nil
        end
        S.setMeta(view, view.metaBase)
    end

    if snapshot ~= nil then
        -- A row the lock hides is never drawn, so it sends no `task_shown`. A refusal of the whole
        -- family is still reported on it where no drawn row can carry it.
        recordShown(self, snapshot, rows)
        local blockable = rows
        local hidden = S.lockHidden[sectionId] or {}
        if #hidden > 0 then
            blockable = {}
            for _, row in ipairs(rows) do blockable[#blockable + 1] = row end
            for _, row in ipairs(hidden) do blockable[#blockable + 1] = row end
        end
        if state == "adapter-off" then
            recordFamilyBlock(self, snapshot, sectionId, "adapter_disabled", blockable)
        elseif state == "not-verified" then
            recordFamilyBlock(self, snapshot, sectionId, "adapter_unsupported", blockable)
        end
    end

    -- Mail hides only its task-list half, because its other lists work without a plan.
    local replaced = STATE_VARIANT[state] ~= nil
    local win = view.window
    view.reloadPin = nil
    if sectionId == "mail" or tabbed then
        for _, part in ipairs({ view.list, view.bar }) do
            call(part, replaced and "Hide" or "Show")
        end
        -- Must run after `SetProvider`, which shows the search box again.
        if sectionId == "mail" then S.placeMailSearch(view, not replaced) end
        if tabbed then S.paintPlanState(self, view, replaced and state or nil, detail, total) end
        if win ~= nil and type(win.ClearSectionState) == "function" then
            pcall(win.ClearSectionState, win, sectionId)
        end
    elseif win ~= nil then
        local variant = STATE_VARIANT[state]
        if variant ~= nil and type(win.SetSectionState) == "function" then
            -- A reload loads a delivered list at once, so the state offers it.
            local model, reloads = S.noPlanModel(self, sectionId, state, detail, total)
            if reloads then view.reloadPin = { variant = variant, model = model } end
            pcall(win.SetSectionState, win, sectionId, variant, model)
        elseif type(win.ClearSectionState) == "function" then
            pcall(win.ClearSectionState, win, sectionId)
        end
    end

    -- A selected task the plan no longer carries is dropped, and a finished one moves the selection
    -- on.
    local selected = self:LogisticsSelected(sectionId, sequence)
    local row, ordinal = nil, nil
    if selected ~= nil and view.provider then row, ordinal = view.provider:RowFor(selected) end
    if selected ~= nil and row == nil then
        S.setSelected(sectionId, nil, sequence)
    end
    if view.advanceFrom ~= nil then
        local from = view.advanceFrom
        view.advanceFrom = nil
        local nextOne = nextRow(self, view, from, sequence)
        if nextOne ~= nil then
            S.setSelected(sectionId, nextOne.key, sequence)
            row, ordinal = view.provider:RowFor(nextOne.key)
            view.carrySaid = true
            -- The list moved on, not the player (`S.shownAt`).
            view.handOn = { key = nextOne.key }
        end
    end
    if view.list ~= nil and type(view.list.SetSelection) == "function" then
        local current = view.list:Selection()
        if current[1] ~= ordinal then
            view.mirroring = true
            view.list:SetSelection(ordinal and { ordinal } or {})
            view.mirroring = nil
            if ordinal ~= nil then call(view.list, "ScrollToId", ordinal) end
        end
    end

    if replaced then row = nil end
    if sectionId == "mail" then
        local word = row ~= nil and rowStateOf(self, row, sequence, view) or nil
        view.mailBusy = word ~= nil and word ~= "done" and word ~= "skipped" and word ~= "blocked"
        S.oneMailBar(view, view.mailBusy)
    end
    if row == nil or row.blocked then
        clearDetail(view)
    else
        paintDetail(self, view, row)
    end
    if view.note ~= nil then
        local note = nil
        if not replaced then
            -- Under Move all the bar speaks for the whole list, so a selected row that cannot move
            -- says why here.
            if row ~= nil and row.blocked and not S.waiting[row.reason] and runMode() then
                local why = self:LogisticsBlockedText(row.reason, familyOf(sectionId, row),
                    row.assigned)
                note = why and BBB.FormatLabel("LOGISTICS_NOTE_BLOCKED",
                    "This move cannot be made: %s", why) or nil
            end
            note = note or noteFor(self, row)
        end
        say(view.note, note)
    end
    if not ((sectionId == "mail" or tabbed) and replaced) then
        if sectionId == "warehouse" and runMode() then
            paintRun(self, view, row, runSteps)
            S.followRunHold(self, view, rows, sequence, runSteps)
        else
            paintBar(self, view, row, sequence)
        end
    end

    -- The other tab repaints when the player turns to it.
    if tabbed and view.tab == tabbed.localTab and view.localPane ~= nil then
        call(view.localPane, "Refresh")
        -- Read after the repaint that counted it.
        if view.meta then
            view.metaBase = call(view.localPane, "MetaText")
            S.setMeta(view, view.metaBase)
        end
    end
    -- Applied again last: `SetProvider` shows the plan list's search box.
    if tabbed then applyTab(view) end

    if sectionId == "mail" then paintSendRetry(self) end
    S.showLockTips(view, tabbed)
    reflow(view)
    if sectionId == "mail" then S.gateMail(view) end
    return true
end

refreshSection = function(self, sectionId) return self:RefreshLogisticsSection(sectionId) end

--- The only way a price gets on screen here.
function BBB:SelectLogisticsRow(sectionId, key, reveal)
    if KIND_OF_SECTION[sectionId] == nil then return false end
    local sequence = self:LogisticsPlanSequence()
    S.setSelected(sectionId, key, sequence)
    local view = views[sectionId]
    if view ~= nil then
        view.handOn = nil
        S.repickMail(view, key)
    end
    self:RefreshLogisticsSection(sectionId)
    if reveal and key ~= nil and view and view.provider then
        local _, ordinal = view.provider:RowFor(key)
        if ordinal then call(view.list, "RevealId", ordinal, true) end
    end
    return true
end

-- Picking a stopped mail's row again reads the mail afresh and arms the press, after the settle
-- time.
function S.repickMail(view, key)
    if view.sectionId ~= "mail" or key == nil or view.armedKey ~= key then return false end
    if primaryPhase(view.primary) ~= "review" then return false end
    call(view.primary, "Disarm")
    view.handOn = { key = key }
    return true
end

-- A click on the selected row deselects it, except over a mail's stop, where it counts as picking
-- it again.
function S.repickClicked(self, view, list, ordinal)
    local row = ordinal ~= nil and view.provider and view.provider:RowAtOrdinal(ordinal) or nil
    if row == nil or view.sectionId ~= "mail" or row.key ~= view.armedKey then return false end
    if primaryPhase(view.primary) ~= "review" then return false end
    view.mirroring = true
    call(list, "SetSelection", { ordinal })
    view.mirroring = nil
    self:SelectLogisticsRow(view.sectionId, row.key)
    return true
end

--- Returns whether the tab exists. With `opts.hold` the tab lasts only until the section is left,
--- and then the earlier choice returns.
function BBB:SelectLogisticsTab(sectionId, tab, opts)
    local tabbed = S.tabbed(sectionId)
    local view = views[sectionId]
    if tabbed == nil or view == nil then return false end
    local known = false
    for _, id in ipairs(tabbed.order) do if id == tab then known = true end end
    if not known then return false end
    if type(opts) == "table" and opts.hold == true then
        view.tabHeld = view.tabHeld or { tab = view.tab, picked = view.tabPicked }
    else
        view.tabHeld = nil
    end
    view.tab, view.tabPicked = tab, true
    if view.container ~= nil then
        applyTab(view)
        self:RefreshLogisticsSection(sectionId)
    end
    return true
end

--- False for an unknown word or a list this build cannot show.
function BBB:SelectMailList(kind)
    if kind ~= "opened" and kind ~= "sent" and kind ~= "send" then return false end
    local view = views.mail
    if view == nil then return false end
    if view.container ~= nil and view.mailHistory == nil then return false end
    if kind == "send" and (ask(self, "MailLocalOffered") ~= true
        or (view.container ~= nil and view.mailSend == nil)) then
        return false
    end
    view.mailList, view.mailLanded = kind, nil
    if view.container ~= nil then
        S.showMailList(view)
        S.oneMailBar(view, view.mailBusy)
        reflow(view)
    end
    return true
end

function BBB:SelectWarehouseTab(tab)
    return self:SelectLogisticsTab("warehouse", tab)
end

-- ── Observation ─────────────────────────────────────────────────────────────
--
-- The adapters set flags on client events; this reads the outcome one frame later. No path leads
-- from an event to a commit: only a player's click acts.

local OBSERVED_EVENTS = {
    "BAG_UPDATE_DELAYED", "MERCHANT_SHOW", "MERCHANT_CLOSED", "MERCHANT_UPDATE",
    "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
    "MAIL_INBOX_UPDATE", "MAIL_SEND_SUCCESS", "MAIL_SUCCESS", "MAIL_FAILED", "CLOSE_INBOX_ITEM",
    "SECURE_TRANSFER_CONFIRM_SEND_MAIL", "SECURE_TRANSFER_CANCEL",
    "SECURE_TRANSFER_CONFIRM_TAKE_MAIL_MONEY",
    "CURRENT_SPELL_CAST_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
}

-- An event not listed here (the bags, combat) can change every section.
local EVENT_SECTION = {
    MERCHANT_SHOW = "vendor", MERCHANT_CLOSED = "vendor", MERCHANT_UPDATE = "vendor",
    BANKFRAME_OPENED = "warehouse", BANKFRAME_CLOSED = "warehouse",
    MAIL_SHOW = "mail", MAIL_CLOSED = "mail", MAIL_INBOX_UPDATE = "mail",
    MAIL_SEND_SUCCESS = "mail", MAIL_SUCCESS = "mail", MAIL_FAILED = "mail",
    CLOSE_INBOX_ITEM = "mail",
    SECURE_TRANSFER_CONFIRM_SEND_MAIL = "mail", SECURE_TRANSFER_CANCEL = "mail",
    SECURE_TRANSFER_CONFIRM_TAKE_MAIL_MONEY = "mail", CURRENT_SPELL_CAST_CHANGED = "destroy",
}

if BBB.Warband then
    for _, event in ipairs({ "BANK_TABS_CHANGED", "PLAYER_ACCOUNT_BANK_TAB_SLOTS_CHANGED" }) do
        OBSERVED_EVENTS[#OBSERVED_EVENTS + 1] = event
        EVENT_SECTION[event] = "warehouse"
    end
end

local observePending = false
local observeFn

local SETTLE_RESULT = {
    confirmed = "confirmed", failed = "failed", unknown = "unknown", cancelled = "cancelled",
}

-- A purchase is done when the task's running total is reached; one press buys one lot.
local function vendorBuyComplete(prepared)
    local progress = type(prepared) == "table" and prepared.progress or nil
    if type(progress) ~= "table" then return false end
    local want = tonumber(progress.requestedQty) or 0
    return want > 0 and (tonumber(progress.qty) or 0) >= want
end

-- A move task can take several stacks. A record without a total is one stack and complete.
local function moveComplete(prepared)
    if type(prepared) ~= "table" or type(prepared.progress) ~= "table" then return true end
    return vendorBuyComplete(prepared)
end

-- A task can take several casts. `requestedQty` is 0 once the list no longer names the task.
function S.destroyedAll(self, taskUid, prepared)
    local progress = ask(self, "DestroyProgress", taskUid)
    if type(progress) ~= "table" then return false end
    local want = progress.requestedQty > 0 and progress.requestedQty or tonumber(prepared.qty) or 0
    return want > 0 and progress.qty >= want
end

local function vendorBuySentence(prepared)
    local progress = type(prepared) == "table" and prepared.progress or nil
    if type(progress) ~= "table" or vendorBuyComplete(prepared) then return BAR_TEXT.bought end
    local want = tonumber(progress.requestedQty) or 0
    local left = math.max(0, want - (tonumber(progress.qty) or 0))
    return function() return BAR_TEXT.boughtPart(left, want) end
end

local function settleFlight(self, view)
    local flight = view.flight
    if flight == nil or flight.done then return false end
    -- Settle the press that was clicked: another may be on the bar by now.
    local primary = flight.primary or view.primary
    local outcome
    if flight.family == "vendor_buy" then
        outcome = ask(self, "VendorBuySettle", flight.prepared)
        if type(flight.prepared) ~= "table" or flight.prepared.settled == nil then
            return false
        end
    elseif flight.family == "destroy" then
        outcome = ask(self, "DestroySettleOutcome", flight.prepared)
        if ask(self, "DestroyPending") ~= nil then return false end
        view.destroyStale = true
    elseif flight.family == "mail" then
        local state = ask(self, "MailSendState")
        if type(state) ~= "table" then return false end
        if state.inFlight then
            -- The press is finished once the mail waits on the game's Send or its transfer
            -- question. The send's outcome comes later.
            if not flight.handed and (flight.handoff or state.secureConfirm) then
                flight.handed = true
                call(primary, "Settle", "confirmed")
                if state.secureConfirm then
                    remember(view, flight.taskUid, "blizzard_confirm", function()
                        return ask(self, "MailSendSecureConfirmText")
                    end)
                else
                    remember(view, flight.taskUid, "guided", function()
                        return ask(self, "MailSendGuidedText")
                    end)
                end
                -- Repaint although the send is still open.
                return true
            end
            return false
        end
        outcome = state.outcome
    end
    flight.done = true
    local result = SETTLE_RESULT[outcome] or "unknown"
    if not flight.handed then call(primary, "Settle", result, outcome == "failed" and "interrupted" or nil) end
    -- A press that an error of ours ended is locked by now.
    if result == "unknown" then S.watchLate(view, flight) else UI.ClearUnknownLatch(flight.taskUid) end
    local sentence, kind = nil, nil
    if outcome == "confirmed" then
        kind = "done"
        if flight.family == "vendor_buy" then
            sentence = vendorBuySentence(flight.prepared)
        elseif flight.family == "destroy" then
            sentence = function() return ask(self, "DestroyProgressText", flight.taskUid) end
        elseif flight.family == "mail" then
            sentence = function() return ask(self, "MailSendOutcomeText", "confirmed") end
        end
    elseif outcome == "failed" then
        kind = "disarmed"
        if flight.family == "vendor_buy" then
            local word = type(flight.prepared) == "table" and flight.prepared.refusal or nil
            sentence = function() return refusalSentence(self, "vendor_buy", word) end
        elseif flight.family == "destroy" then
            sentence = BAR_TEXT.notDestroyed
        elseif flight.family == "mail" then
            sentence = function() return ask(self, "MailSendOutcomeText", "failed") end
        end
    elseif outcome == "cancelled" then
        kind = "disarmed"
        sentence = function() return ask(self, "MailSendOutcomeText", "cancelled") end
    elseif flight.family == "mail" then
        kind = "unknown"
        sentence = function() return ask(self, "MailSendOutcomeText", "unknown") end
    end
    if kind ~= nil and sentence ~= nil then remember(view, flight.taskUid, kind, sentence) end
    if outcome == "confirmed" then
        local complete = true
        if flight.family == "destroy" then
            complete = S.destroyedAll(self, flight.taskUid, flight.prepared)
        elseif flight.family == "vendor_buy" then
            complete = vendorBuyComplete(flight.prepared)
        end
        if complete and flight.rowKey ~= nil then
            self:SetLogisticsTick(flight.rowKey, true, self:LogisticsPlanSequence())
            view.advanceFrom = flight.rowKey
        elseif flight.rowKey ~= nil then
            -- The next lot's press stands where this one did (`S.shownAt`).
            view.handOn = { key = flight.rowKey }
        end
    end
    return true
end

function S.settleGuided(self, view, baseline, family)
    local calls = GUIDED_OBSERVE[family]
    ask(self, calls.settle, baseline.prepared)
    local complete, sentence = true, BAR_TEXT.moved
    if family == "destroy" then
        complete = S.destroyedAll(self, baseline.taskUid, baseline.prepared)
        view.destroyStale = true
        sentence = function() return ask(self, "DestroyProgressText", baseline.taskUid) end
    elseif family == "vendor_buy" then
        complete = vendorBuyComplete(baseline.prepared)
        sentence = vendorBuySentence(baseline.prepared)
    elseif family == "move" then
        -- The dragged stack may be one of several.
        complete = moveComplete(baseline.prepared)
    elseif family == "mail" then
        sentence = function() return ask(self, "MailSendOutcomeText", "confirmed") end
    end
    -- Part of a task is still the player's move; only the last part says Done.
    local ident = baseline.ident or baseline.taskUid
    if complete then
        remember(view, ident, "done", sentence)
    elseif family == "vendor_buy" then
        remember(view, ident, "guided", sentence)
    else
        view.said = nil
    end
    -- A rule's move stays until the rule wants nothing more, so it is never ticked.
    local ruled = type(baseline.prepared) == "table" and baseline.prepared.origin == "local"
    if complete and not ruled then
        self:SetLogisticsTick(baseline.rowKey, true, self:LogisticsPlanSequence())
        view.advanceFrom = baseline.rowKey
    end
    return true
end

-- Only a confirmed change is recorded.
local function observeGuided(self, view)
    local baseline = view.baseline
    if baseline == nil then return false end
    -- The addon's own press counts for itself; this reading would count it twice.
    if view.mechanism ~= "player-executes" then
        view.baseline = nil
        return false
    end
    local family = view.family
    local calls = GUIDED_OBSERVE[family]
    if calls == nil then return false end
    local outcome, detail = ask(self, calls.observe, baseline.prepared)
    if outcome ~= "confirmed" then
        -- Something other than the player's action for this task moved the bags. Drop the reading;
        -- the repaint takes a fresh one.
        if calls.arm ~= nil and type(detail) == "table" and detail.discard == true then
            view.baseline = nil
            if family == "destroy" then view.destroyStale = true end
            return true
        end
        return false
    end
    view.baseline = nil
    return S.settleGuided(self, view, baseline, family)
end

-- Keeps the reading of a mail the player sent by hand until the mailbox answers. A repaint, another
-- row or a shut window would drop the baseline.
function S.holdSent(self, view)
    local held = view.baseline
    if view.sent ~= nil or held == nil or view.sectionId ~= "mail" then return end
    local outcome, detail = ask(self, "MailSendGuidedObserve", held.prepared)
    if outcome == "confirmed"
        or (type(detail) == "table" and (detail.pending == true or detail.late == true)) then
        view.sent = held
    end
end

-- Any other answer lets it go. Returns whether the section has news.
function S.lookSent(self, view)
    local sent = view.sent
    if sent == nil then return false end
    local outcome, detail = ask(self, "MailSendGuidedObserve", sent.prepared)
    if outcome ~= "confirmed" then
        if type(detail) == "table" and detail.pending == true then return false end
        view.sent = nil
        -- The visit ended on the press, whose answer may still come.
        if type(detail) == "table" and detail.late == true then
            view.late = { family = "mail", sent = sent }
        end
        return true
    end
    view.sent = nil
    if view.baseline ~= nil and view.baseline.prepared == sent.prepared then
        view.baseline = nil
    end
    return S.settleGuided(self, view, sent, "mail")
end

-- The adapter settles a mail as the mailbox answers. One the player sent by hand is then recorded as
-- its own reading would have been; one the press sent releases that press.
function S.lookLateMail(self, view, late)
    if late.sent ~= nil then
        local outcome, detail = ask(self, "MailSendGuidedObserve", late.sent.prepared)
        if type(detail) == "table" and detail.late == true then return false end
        view.late = nil
        return outcome == "confirmed" and S.settleGuided(self, view, late.sent, "mail")
    end
    local outcome = ask(self, "MailSendLateOutcome", late.taskUid)
    if outcome == "unknown" then return false end
    view.late = nil
    if outcome == nil then return false end
    if type(UI.ClearUnknownLatch) == "function" then pcall(UI.ClearUnknownLatch, late.taskUid) end
    local went = outcome == "confirmed"
    if went then self:SetLogisticsTick(late.rowKey, true, self:LogisticsPlanSequence()) end
    -- Another row the player reads now keeps its bar.
    if view.armedKey == late.rowKey then
        if primaryPhase(view.primary) == "review" then call(view.primary, "Disarm") end
        remember(view, late.taskUid, went and "done" or "disarmed", function()
            return ask(self, "MailSendOutcomeText", outcome)
        end)
        view.handOn = { key = late.rowKey }
        if went then view.advanceFrom = late.rowKey end
    end
    return true
end

-- The adapter credits what has arrived since, which also releases the press. A partial arrival is
-- read again. Runs even off screen, because it closes a call of ours.
function S.lookLate(self, view)
    local late = view.late
    if late == nil then return false end
    if late.family == "mail" then return S.lookLateMail(self, view, late) end
    local outcome = ask(self, "VendorBuyLateSettle", late.prepared)
    if outcome == "unknown" then return false end
    local prepared = late.prepared
    if outcome ~= "confirmed" or type(prepared) ~= "table"
        or (tonumber(prepared.lateBought) or 0) >= (tonumber(prepared.buyQty) or 0) then
        view.late = nil
    end
    if outcome ~= "confirmed" then return false end
    if type(UI.ClearUnknownLatch) == "function" then pcall(UI.ClearUnknownLatch, late.taskUid) end
    -- Only the purchase's own row changes; another row the player reads now keeps its bar.
    local complete = vendorBuyComplete(late.prepared)
    if view.armedKey == late.rowKey then
        if primaryPhase(view.primary) == "review" then call(view.primary, "Disarm") end
        remember(view, late.taskUid, complete and "done" or "guided",
            vendorBuySentence(late.prepared))
        if not complete then view.handOn = { key = late.rowKey } end
    end
    if complete and late.rowKey ~= nil then
        self:SetLogisticsTick(late.rowKey, true, self:LogisticsPlanSequence())
        view.advanceFrom = late.rowKey
    end
    return true
end

-- True where the player closed the window on a guided row to work in the game's own windows. Only a
-- family whose adapter arms its hand-off can tell the player's action from other bag changes, so a
-- drag does not count.
function S.shutOnRow(view)
    local calls = view.baseline ~= nil and GUIDED_OBSERVE[view.family] or nil
    if calls == nil or calls.arm == nil then return false end
    local win = view.window
    if type(win) ~= "table" or type(win.Section) ~= "function" then return false end
    local ok, section = pcall(win.Section, win)
    return ok and section == view.sectionId and not onScreen(win)
end

-- A badge follows the plan and the game's windows while the player looks at another section.
local function announceBadge(sectionId)
    if type(UI.RefreshSectionBadge) ~= "function" or type(UI.WindowFrame) ~= "function" then
        return
    end
    local ok, win = pcall(UI.WindowFrame)
    if ok and onScreen(win) then pcall(UI.RefreshSectionBadge, sectionId) end
end
-- For `S.noteRefusal`, defined above this point.
S.announceBadge = announceBadge

observeFn = function()
    observePending = false
    for _, sectionId in ipairs(SECTIONS) do
        local view = views[sectionId]
        -- Read before it is cleared: the badge follows the event even if the section was never
        -- built.
        local concerned = view ~= nil and view.looks
        if view ~= nil and view.container ~= nil then
            local settled = settleFlight(BBB, view)
            settled = S.lookLate(BBB, view) or settled
            S.holdSent(BBB, view)
            settled = S.lookSent(BBB, view) or settled
            local shown = onScreen(view.container)
            local observed = false
            if shown or S.shutOnRow(view) then
                observed = observeGuided(BBB, view)
            else
                -- Off screen, a guided row watches nothing (except for `S.shutOnRow`): the section
                -- takes a fresh reading when it shows.
                view.baseline = nil
            end
            local looks = view.looks or settled or observed
            view.looks = nil
            if looks then
                if shown then
                    BBB:RefreshLogisticsSection(sectionId)
                else
                    view.dirty = true
                end
            end
        end
        if concerned then
            view.looks = nil
            announceBadge(sectionId)
        end
    end
end

scheduleObserve = function()
    if observePending then return true end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function"
        or not pcall(timer.After, 0, observeFn) then
        observeFn()
        return true
    end
    observePending = true
    return true
end

local observeListener = nil

-- The combine changed the bags, so the review's sentence is no longer true.
function S.clearCombineStop(view)
    if view == nil or view.combineStop == nil then return false end
    view.combineStop = nil
    view.destroyStale = true
    if primaryPhase(view.primary) == "review" then call(view.primary, "Disarm") end
    return true
end

-- Done on the event itself: a hidden section would only be marked for a later repaint.
function S.syncReloadPins()
    local reason = S.fightingNow() and "IN_COMBAT" or nil
    for _, sectionId in ipairs(SECTIONS) do
        local view = views[sectionId]
        local pin = view and view.reloadPin or nil
        local win = view and view.window or nil
        if pin ~= nil and pin.model.action ~= nil and win ~= nil
            and type(win.SetSectionState) == "function" and pin.model.action.reason ~= reason then
            pin.model.action.reason = reason
            pcall(win.SetSectionState, win, sectionId, pin.variant, pin.model)
        end
        local planPin = view and view.planReloadPin or nil
        if planPin ~= nil and view.planState ~= nil and planPin.model.action.reason ~= reason then
            planPin.model.action.reason = reason
            if view.planState:Set(planPin.variant, planPin.model) then call(view.planState, "Show") end
        end
    end
end

local function ensureObserveListener()
    if observeListener ~= nil then return observeListener end
    if type(_G.CreateFrame) ~= "function" then return nil end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" then return nil end
    if type(frame.RegisterEvent) ~= "function" or type(frame.SetScript) ~= "function" then
        return nil
    end
    frame:SetScript("OnEvent", function(_, event)
        -- Only the bags and combat change what a destroy's check answers.
        if event == "BAG_UPDATE_DELAYED" or event == "PLAYER_REGEN_ENABLED"
            or event == "PLAYER_REGEN_DISABLED" then
            local destroy = views.destroy
            if destroy ~= nil then destroy.destroyStale = true end
            if event == "BAG_UPDATE_DELAYED" then S.clearCombineStop(destroy) end
        end
        -- This event comes before the combat lockdown (`S.fighting`).
        if event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
            S.fighting = event == "PLAYER_REGEN_DISABLED"
            S.syncReloadPins()
        end
        -- The game's mail window opens where ours stands, so ours moves beside it.
        if event == "MAIL_SHOW" and type(UI.SlideWindowOffMail) == "function" then
            BBB.ClientAfter(0, UI.SlideWindowOffMail)
        end
        local only = EVENT_SECTION[event]
        for _, sectionId in ipairs(SECTIONS) do
            local view = views[sectionId]
            if view ~= nil and (only == nil or only == sectionId) then view.looks = true end
        end
        local told = views[S.HEARD[event]]
        if told ~= nil then told.heard = (told.heard or 0) + 1 end
        -- Look one frame later, when every adapter's listener has set its flags.
        scheduleObserve()
    end)
    -- `RegisterEvent` raises on an event this client does not have, so each call has its own pcall.
    for _, event in ipairs(OBSERVED_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    observeListener = frame
    -- What To send holds changes with the bags and the player's picks. The badge counts it only at
    -- a mailbox.
    if type(BBB.MailLocal) == "table" and type(BBB.MailLocal.watch) == "function" then
        BBB.MailLocal.watch(function()
            if ask(BBB, "MailboxOpen") == true then announceBadge("mail") end
        end)
    end
    return frame
end

-- ── Building a section ──────────────────────────────────────────────────────

local function buildSection(self, sectionId, container, win)
    local view = views[sectionId]
    view.container, view.window, view.sectionId = container, win, sectionId
    if not widgetsReady() then return true end

    local stack = UI.Stack(container, {
        gap = "md",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
    })
    if stack == nil then return true end
    container.stack, view.stack = stack, stack
    call(stack, "SetScript", "OnShow", function()
        if view.dirty then BBB:RefreshLogisticsSection(sectionId) end
    end)

    local titleRow = UI.SectionHeader(stack, { titleResolver = TAB_TEXT[sectionId] })
    if titleRow == nil then return true end
    container.titleRow = titleRow
    container.heading, view.heading = titleRow.title, titleRow.title

    -- A tabbed section puts a tab row under the title. The task list's banner, list, detail and bar
    -- go in their own pane beside the local tab.
    local tabbed = S.tabbed(sectionId)
    local planParent = stack
    local searchSlot = titleRow.slots and titleRow.slots.search or titleRow
    local searchParent, searchPoint = searchSlot, { "LEFT", searchSlot, "LEFT", 0, 0 }
    if tabbed then
        local tabRow = UI.Frame(stack, { height = TAB_ROW_HEIGHT })
        container.tabRow, view.tabRow = tabRow, tabRow
        if type(UI.TabBar) == "function" then
            local tabs = {}
            for _, id in ipairs(tabbed.order) do
                local caption = ask(self, tabbed.textMethod, tabbed.captions[id])
                tabs[#tabs + 1] = { id = id, key = tabbed.keys[id], fallback = caption or id }
            end
            -- The bar selects a tab as it is built. That is not the player's choice, so it is
            -- ignored.
            view.mirroringTab = true
            container.tabs = UI.TabBar(tabRow, {
                tabs = tabs,
                selected = view.tab or (sectionId ~= "warehouse" and tabbed.localTab or nil),
                point = { "TOPLEFT", tabRow, "TOPLEFT", 0, 0 },
                onSelect = function(id)
                    if view.mirroringTab then return end
                    view.tab, view.tabPicked, view.tabHeld = id, true, nil
                    applyTab(view)
                    if view.planStack ~= nil then BBB:RefreshLogisticsSection(sectionId) end
                end,
            })
            view.mirroringTab = nil
            view.tabs = container.tabs
        end
        local body = UI.Frame(stack, {})
        container.body, view.body = body, body
        local plan = UI.Stack(body, {
            gap = "md",
            point = { { "TOPLEFT", body, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0 } },
        })
        container.planPane, view.planStack = plan, plan
        planParent = plan or body
        searchParent, searchPoint = tabRow, { "RIGHT", tabRow, "RIGHT", 0, 0 }
        -- On the pane but not in its stack, so it hides with the pane and takes no room from the
        -- rows.
        if plan ~= nil and type(UI.StateView) == "function" then
            container.planState = UI.StateView(plan, {
                placement = "center", well = true,
                point = { { "TOPLEFT", plan, "TOPLEFT", 0, 0 },
                    { "BOTTOMRIGHT", plan, "BOTTOMRIGHT", 0, 0 } },
            })
            view.planState = container.planState
            call(view.planState, "Hide")
        end
    end

    -- Keeps its first line when empty, so the list does not move.
    container.banner = UI.TextBlock(planParent, { maxLines = 2, font = "body",
        color = "text.mid" })
    view.banner = container.banner
    S.holdLine(container.banner, "body")

    -- On Mail `mailSplit` sets the list's height; elsewhere the list fills the stack.
    container.list = UI.List(planParent, {
        height = 160, sectionId = sectionId,
        -- The two tabs' search boxes share one place, so they share one width.
        search = true, searchParent = searchParent,
        searchWidth = tabbed and S.TABBED_SEARCH_WIDTH or SEARCH_WIDTH,
        searchPoint = searchPoint,
        -- A search with no match offers Clear search instead of the section's empty state.
        noMatchState = true,
        -- The list hands back itself, and its selection holds row numbers, not keys.
        onSelectionChanged = function(list)
            if view.mirroring then return end
            local ordinal
            if type(list) == "table" and type(list.Selection) == "function" then
                local ok, ids = pcall(list.Selection, list)
                if ok and type(ids) == "table" then ordinal = ids[1] end
            end
            local row = ordinal ~= nil and view.provider
                and view.provider:RowAtOrdinal(ordinal) or nil
            if row == nil and S.repickClicked(self, view, list, view.clicked) then return end
            self:SelectLogisticsRow(sectionId, row and row.key or nil)
        end,
    })
    view.list = container.list
    -- Remembers the clicked row, because a click on a selected row arrives as a deselection.
    local toggle = sectionId == "mail" and container.list ~= nil
        and container.list.ToggleSelection or nil
    if type(toggle) == "function" then
        function container.list.ToggleSelection(list, id)
            view.clicked = id
            local ok, answer = pcall(toggle, list, id)
            view.clicked = nil
            if not ok then error(answer, 0) end
            return answer
        end
    end
    -- A search changes how many rows there are, and with it the layout around the list.
    local planList = container.list
    if (sectionId == "mail" or sectionId == "destroy") and planList ~= nil
        and type(planList.SetFilter) == "function" then
        local setFilter = planList.SetFilter
        function planList.SetFilter(list, ...)
            local a, b = setFilter(list, ...)
            call(list, "Refresh")
            reflow(view)
            return a, b
        end
    end

    container.meta, view.meta = titleRow.meta, titleRow.meta
    -- Hovers that say how many rows the lock leaves out.
    container.metaTip = S.lockTip(titleRow, view.meta, sectionId)
    view.metaTip = container.metaTip
    if container.planState ~= nil then
        container.stateTip = S.lockTip(container.planState, container.planState.because, sectionId)
        view.stateTip = container.stateTip
    end
    local search = (not tabbed) and container.list and container.list.search or nil
    if search ~= nil then call(titleRow, "Mount", "search", search, SEARCH_WIDTH) end

    if sectionId ~= "warehouse" then
        container.detail = buildDetail(planParent, container.list, sectionId == "mail")
        view.detail = container.detail
        if view.detail then clearDetail(view) end
    else
        -- A move carries no money, so it has a note line instead of a detail pane.
        container.note = UI.TextBlock(planParent, { maxLines = 2, font = "small",
            color = "text.mid" })
        view.note = container.note
    end

    container.bar = UI.ActionBar(planParent, { family = familyOf(sectionId, nil),
        coinRoom = sectionId == "vendor" and BBB.FIRST_OPEN and UI.LIST_FIGURES_COIN_ROOM or nil })
    view.bar = container.bar
    if view.bar ~= nil then
        call(view.bar, "SetPrimaryFamily", S.PRIMARY_FAMILY[sectionId])
        local slots = view.bar.slots
        -- A repaint leaves a standing review alone and the click's check does not read task skips,
        -- so without this the next click would act on the task just skipped.
        local function dropReview()
            if primaryPhase(view.primary) == "review" then call(view.primary, "Disarm") end
        end
        local function pressTaskSkip(on)
            local row = view.provider and view.armedKey
                and view.provider:RowFor(view.armedKey) or nil
            if type(row) == "table" and row.origin ~= "local" then
                self:SetLogisticsTaskSkipped(row.key, on, self:LogisticsPlanSequence())
                if on then dropReview() end
            end
            self:RefreshLogisticsSection(sectionId)
        end
        view.skipTask = UI.Button(slots.tertiary, {
            kind = "ghost", width = PRESS_WIDTH.skip, minWidth = PRESS_MIN,
            key = "LOGISTICS_SKIP_TASK", fallback = "Skip this task",
            onClick = function() pressTaskSkip(true) end,
        })
        view.unskipTask = UI.Button(slots.tertiary, {
            kind = "ghost", width = PRESS_WIDTH.undo, minWidth = PRESS_MIN,
            key = "LOGISTICS_SKIP_TASK_UNDO", fallback = "Stop skipping this task",
            onClick = function() pressTaskSkip(false) end,
        })
        view.skip = UI.Button(slots.tertiary, {
            kind = "ghost", width = PRESS_WIDTH.skip, minWidth = PRESS_MIN,
            key = "LOGISTICS_SKIP_ALWAYS", fallback = "Skip this item in every task",
            onClick = function()
                local row = view.provider and view.armedKey
                    and view.provider:RowFor(view.armedKey) or nil
                local item = soleItem(row)
                if item ~= nil then
                    -- A refused skip leaves the row as it was, which would look like a press that
                    -- did nothing. So the chat says why, and says when a skip lasts only for the
                    -- session.
                    local ok, why = self:SetLogisticsIgnored(item, true)
                    local sentence
                    if not ok then
                        sentence = self:LogisticsIgnoredRefusalText(why)
                    elseif why == "session" then
                        sentence = label("LOGISTICS_SKIP_SESSION",
                            "Skipped for this session; it is saved once this realm can be read.")
                    end
                    if sentence ~= nil then ask(self, "Print", sentence) end
                    if ok then dropReview() end
                end
                self:RefreshLogisticsSection(sectionId)
            end,
        })
        view.unskip = UI.Button(slots.tertiary, {
            kind = "ghost", width = PRESS_WIDTH.undo, minWidth = PRESS_MIN,
            key = "LOGISTICS_SKIP_UNDO", fallback = "Stop skipping this item",
            onClick = function()
                local row = view.provider and view.armedKey
                    and view.provider:RowFor(view.armedKey) or nil
                local item = soleItem(row)
                if item ~= nil then self:SetLogisticsIgnored(item, false) end
                self:RefreshLogisticsSection(sectionId)
            end,
        })
        if view.skip ~= nil then
            UI.AttachTooltip(view.skip, {
                captionFn = function() return call(view.skip, "GetText") end,
                bodyFn = function()
                    return label("LOGISTICS_SKIP_ALWAYS_TIP",
                        "Skips it on this realm and faction until you press Stop skipping this item. Your own Warehouse rules still move it.")
                end,
            })
        end
        container.skip, container.unskip = view.skip, view.unskip
        container.skipTask, container.unskipTask = view.skipTask, view.unskipTask
        for _, press in ipairs({ view.skip, view.unskip, view.skipTask, view.unskipTask }) do
            call(press, "Hide")
        end
        if sectionId == "mail" then
            container.sendRetry = UI.Button(slots.secondary, {
                kind = "secondary", width = 160, fit = true, minWidth = 120,
                key = "MAIL_SEND_TRY_AGAIN",
                fallback = "Try sending again",
                onClick = function()
                    -- Asked again at the click: this press clears a saved mode, so it must do
                    -- nothing where the offer no longer stands.
                    if ask(self, "MailSendTryAgainOffered") ~= true then return end
                    ask(self, "MailSendClearGuided")
                    paintSendRetry(self)
                end,
            })
            view.sendRetry = container.sendRetry
            call(view.sendRetry, "Hide")
        end
    end

    -- The list fills what the rest leaves, and the bar stays at the foot.
    stack:Add(titleRow, { measure = true })
    stack:Add(container.banner, { measure = true, gap = "sm" })
    if sectionId == "mail" then
        view.planSpec = { height = FIT_LIST_MIN, gap = "sm" }
        stack:Add(container.list, view.planSpec)
        stack:Add(container.detail, { measure = true })
        container.mailHistory = ask(self, "MailHistoryBuildPane", stack, {
            onSelect = function(id) self:SelectMailList(id) end,
        })
        view.mailHistory = container.mailHistory
        -- Shares one place with the pane above (`S.showMailList`).
        container.mailSend = ask(self, "MailLocalBuildPane", stack, {
            onSelect = function(id) self:SelectMailList(id) end,
            onHeight = function() reflow(view) end,
        })
        view.mailSend = container.mailSend
        if view.mailHistory ~= nil then
            view.historySpec = { fill = true, min = MAIL_LIST_MIN }
            stack:Add(container.mailHistory, view.historySpec)
            S.showMailList(view)
        end
        local baseReflow = stack.Reflow
        -- Every reflow splits the height again, whatever caused it.
        stack.Reflow = function(frame)
            mailSplit(view, frame:Height())
            local answer = baseReflow(frame)
            -- Laid out in this call: the client reports the new size a frame later, and the list
            -- would stand over the bar until then.
            S.layPane(frame, (S.mailPane(view)))
            S.regateMail(view, frame:Height())
            return answer
        end
    elseif tabbed then
        stack:Remove(container.banner)
        stack:Add(container.tabRow, { height = TAB_ROW_HEIGHT, gap = "sm" })
        stack:Add(container.body, { fill = true, min = LIST_MIN + 2 * TITLE_HEIGHT, gap = "sm" })
        local plan = view.planStack
        if plan ~= nil then
            plan:Add(container.banner, { measure = true })
            plan:Add(container.list, { fill = true, min = FIT_LIST_MIN, gap = "sm" })
            if container.detail then plan:Add(container.detail, { measure = true }) end
            if container.note then plan:Add(container.note, { measure = true }) end
            if container.bar then
                plan:Add(container.bar, { measure = true })
                S.followBar(container.bar, plan)
            end
        end
        -- Nil in a build without the file that owns this tab.
        local pane = ask(self, tabbed.builder, container.body, {
            tabRow = container.tabRow, tabs = container.tabs,
            onChange = function() BBB:RefreshLogisticsSection(sectionId) end,
        })
        container.localPane, view.localPane = pane, pane
    else
        view.planSpec = { fill = true, min = FIT_LIST_MIN, gap = "sm" }
        stack:Add(container.list, view.planSpec)
        if container.detail then stack:Add(container.detail, { measure = true }) end
        if container.note then stack:Add(container.note, { measure = true }) end
    end
    if container.bar and not tabbed then
        stack:Add(container.bar, { measure = true })
        S.followBar(container.bar, stack)
    end
    -- A new text size can make the title taller, so it is measured before Mail's split.
    local reflowStack = stack.Reflow
    stack.Reflow = function(frame)
        titleRow:Layout()
        return reflowStack(frame)
    end

    view.provider = makeProvider(sectionId)
    ensureObserveListener()
    if sectionId == "mail" then paintSendRetry(self) end
    reflow(view)
    return true
end

for i = 1, #SECTIONS do
    local sectionId = SECTIONS[i]
    views[sectionId] = { sectionId = sectionId }
    local entry = {}
    entry.build = function(container, win)
        return buildSection(BBB, sectionId, container, win)
    end
    entry.activate = function()
        if sectionId == "mail" then S.enterMail(views.mail) end
        return BBB:RefreshLogisticsSection(sectionId)
    end
    -- New data: the player stays on the list they picked.
    entry.refresh = function() return BBB:RefreshLogisticsSection(sectionId) end
    entry.deactivate = function()
        -- A section opened again must not show a price from a plan that has been replaced.
        S.setSelected(sectionId, nil, BBB:LogisticsPlanSequence())
        local view = views[sectionId]
        if view ~= nil then
            -- A held tab gives way to the one before it.
            local held = view.tabHeld
            if held ~= nil then
                view.tab, view.tabPicked, view.tabHeld = held.tab, held.picked, nil
            end
            clearDetail(view)
            -- A window shut on a guided row keeps its reading (`S.shutOnRow`).
            S.holdSent(BBB, view)
            if not S.shutOnRow(view) then view.baseline = nil end
            -- Badges are read again after this, and a row nobody has selected must not carry the
            -- bar's refusal.
            view.refused = nil
        end
        return true
    end
    entry.badge = function()
        -- Started with the window's first badge, so a player who never opens the window has no
        -- listener.
        ensureObserveListener()
        local state, blocked, ready = S.badgeReading(BBB, sectionId)
        -- What UI/Window.lua expects: "warn" with the blocked and ready counts, or "ok" with the
        -- ready count, or nil.
        if state ~= nil and blocked > 0 then return "warn", blocked, ready end
        ready = state ~= nil and ready or 0
        if sectionId == "mail" then ready = ready + (ask(BBB, "MailLocalReady") or 0) end
        if ready > 0 then return "ok", ready end
        return nil
    end
    -- For a warn badge only; an ok badge keeps the shell's own words.
    entry.badgeText = function()
        local state, blocked, _, total = S.badgeReading(BBB, sectionId)
        if state == nil or blocked == 0 then return nil end
        if state == "adapter-off" then return BBB:LogisticsStateText(sectionId, state) end
        return BBB:LogisticsStateText(sectionId, "blocked", blocked, total)
    end
    -- Shown only where one of the player's characters could use it. Asked each time the window
    -- opens.
    if sectionId == "destroy" then
        entry.navLive = true
        entry.navShown = function() return ask(BBB, "DestroyPageWanted") ~= false end
    end
    -- At file scope: a registration made before the window opens is kept.
    if type(UI.RegisterSection) == "function" then
        pcall(UI.RegisterSection, sectionId, entry)
    end
end

-- Changing a lock sends no bag event, so the sections repaint from here. On the next frame, so that
-- a press on a row painted before the change is still refused as locked.
if type(BBB.Containers) == "table" and type(BBB.Containers.onLockChange) == "function" then
    BBB.Containers.onLockChange(function()
        if S.lockDue then return end
        S.lockDue = true
        local function paint()
            S.lockDue = nil
            -- The held reading was taken before the lock changed.
            if views.destroy ~= nil then views.destroy.destroyStale = true end
            for sectionId in pairs(KIND_OF_SECTION) do
                pcall(BBB.LogisticsSectionChanged, BBB, sectionId)
            end
        end
        if not (type(BBB.ClientAfter) == "function" and BBB.ClientAfter(0, paint)) then paint() end
    end)
end
