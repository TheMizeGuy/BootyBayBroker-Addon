-- Logistics.lua — the plan-side core of the four logistics families (move, mail, vendor,
-- destroy), the four window sections they render into, and the local tick store. It
-- performs no client action: every press binds through its adapter's own click binder, so
-- the file that acts is the one reachable from the click; a section whose adapter is
-- absent lists its tasks, says why, and offers no press.
-- Invariants: no price read anywhere (only the selected task's own attributed money
-- leaves and the player's own money; a task list carries no money column or list-wide
-- aggregate, and the inbox's money is each mail's own, never a market figure);
-- `planSnapshot` is the one `WorkflowPlanState` call site; an unreadable row costs only its
-- own row; every client and sibling call is feature-detected and contained.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as FUNCTIONS, never as resolved strings: Constants.lua's own header
-- states the rule, and this file loads before the locale table exists.
local label = BBB.LocaleLabel

-- ── The kill switch ─────────────────────────────────────────────────────────
-- Spec 07 §9.8: this file's master under `BBB.ACTION_ADAPTERS_ENABLED`, fail-visible (a
-- switched-off surface still lists its tasks and says why), and in the stored idiom so
-- AppData.lua, which loads last, can turn it off.
if BBB.LOGISTICS_ENABLED == nil then BBB.LOGISTICS_ENABLED = true end

-- ── The four sections ───────────────────────────────────────────────────────
-- The shell's section ids (UI/Window.lua's nav rows); its registry refuses any other.
local SECTIONS = { "warehouse", "mail", "vendor", "destroy" }

-- One task kind per section; `vendor` routes per row to `vendor_sell` or `vendor_buy` by
-- the block's own `direction`.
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
    -- Each family's section, the other way round, kept here rather than as a new local.
    byFamily = { move = "warehouse", mail = "mail", vendor_sell = "vendor",
        vendor_buy = "vendor", destroy = "destroy" },
}

BBB.LOGISTICS_SECTIONS = SECTIONS

-- ── The nine states (spec 07 section 9.10) ──────────────────────────────────
-- Every section renders the same nine, none a blank well. The ninth carries
-- `tasks[].progress`: an in-flight row and an interrupted one are one row condition read
-- two ways.
local STATES = {
    "loading", "empty", "no-plan", "no-sync-lane", "adapter-off",
    "not-verified", "frame-not-open", "blocked", "in-flight",
}
BBB.LOGISTICS_STATES = STATES

-- The shell state variant for the four states that replace the list. The other five keep
-- the list and speak through the banner: a switched-off family still lists its tasks.
local STATE_VARIANT = {
    loading = "loading",
    empty = "empty",
    ["no-plan"] = "empty",
    ["no-sync-lane"] = "unsupported",
}

-- ── The refusal vocabulary ──────────────────────────────────────────────────
-- Every word this surface can render is a word of `BBB.WORKFLOW_ACTION_BLOCK_REASONS` or
-- `BBB.WORKFLOW_RULE_BLOCK_REASONS`; test_locales_logistics holds the two tables and this
-- one to each other in both directions, so a word added in Bridge.lua cannot land
-- without a sentence here.
-- One sentence per code, each a one-line function so the literal key sits beside
-- its literal fallback at a resolver call — the only shape test_locales' scanner
-- reads, and the reason the widget catalog's vocabularies are written this way.
local BLOCKED_TEXT = {
    plan_stale = function()
        return label("LOGISTICS_BLOCKED_PLAN_STALE",
            "your task list is out of date; once the desktop app fetches a new one, it can"
            .. " show by itself, and a reload loads it at once.")
    end,
    schema_unsupported = function()
        return label("LOGISTICS_BLOCKED_SCHEMA_UNSUPPORTED",
            "the addon does not understand that task yet; update the addon.")
    end,
    validation_failed = function()
        return label("LOGISTICS_BLOCKED_VALIDATION_FAILED",
            "that task did not survive checking and will not be offered.")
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
            "the game refused the call that action needs.")
    end,
    throttled = function()
        return label("LOGISTICS_BLOCKED_THROTTLED",
            "the auction house is busy with another sweep; try again shortly.")
    end,
    action_forbidden = function()
        return label("LOGISTICS_BLOCKED_ACTION_FORBIDDEN",
            "the game blocked that call from an addon; do it yourself and this list follows.")
    end,
    action_blocked = function()
        return label("LOGISTICS_BLOCKED_ACTION_BLOCKED",
            "the game blocked that call here; do it yourself and this list follows.")
    end,
}

--- The rendered sentence for a `task_blocked` code, or nil for one this build has
--- no sentence for. nil rather than the code itself, for the reason
--- `UI.ColumnLabel` gives: a row reading "wrong_generatoin" is a typo shipped to a
--- player, and one reading nothing is a typo caught in a test. `family`, where the
--- caller knows it, lets a switched-off row name the website's switch.
function BBB:LogisticsBlockedText(code, family, character)
    local entry = type(code) == "string" and BLOCKED_TEXT[code] or nil
    if not entry then return nil end
    -- Whose task it is, where the task list names them (the row's "For <name>"): the
    -- name as the list gives it, stripped of escapes.
    if code == "wrong_character" and type(character) == "string" then
        local name = BBB.SafeEcho(character, 64)
        if name:find("%S") then
            return BBB.FormatLabel("LOGISTICS_NAMED_WRONG_CHARACTER",
                "that task belongs to %s.", name)
        end
    end
    -- A family the website paused: the section's own sentence, or, where the section's
    -- banner already says it (every family off), only that it is paused.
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
-- Session-local, not SavedVariables (a tick is about the plan on screen, replaced every
-- sync), and keyed by the plan sequence, so a replaced plan sweeps it by construction. A
-- move row ticks under its `moveUid` where it has one, else its taskUid.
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

--- Whether the player skipped the task-list row `key` under the plan currently resident:
--- that task alone, never its item. Swept with the ticks.
function BBB:LogisticsTaskSkipped(key, sequence)
    if type(key) ~= "string" then return false end
    tickRows(sequence)
    return ticks.skipped[key] == true
end

--- Skip the task-list row `key`, or stop skipping it. Returns the value now held.
function BBB:SetLogisticsTaskSkipped(key, on, sequence)
    if type(key) ~= "string" then return false end
    tickRows(sequence)
    ticks.skipped[key] = on and true or nil
    return ticks.skipped[key] == true
end

--- Whether `key` is ticked under the plan currently resident. Answers false for a
--- key ticked against an older plan, which is the sweep.
function BBB:LogisticsTicked(key, sequence)
    if type(key) ~= "string" then return false end
    return tickRows(sequence)[key] == true
end

--- Tick or untick `key`. Returns the value now held.
function BBB:SetLogisticsTick(key, on, sequence)
    if type(key) ~= "string" then return false end
    local rows = tickRows(sequence)
    rows[key] = on and true or nil
    return rows[key] == true
end

--- The row a section has selected, or nil. Selection lives beside the ticks and
--- is swept with them, for the same reason: a uid selected under an older plan
--- names a row that is no longer on screen.
function BBB:LogisticsSelected(sectionId, sequence)
    tickRows(sequence)
    return ticks.selected[sectionId]
end

-- ── The persistent half: the player's own "skip always" list ────────────────
-- Spec 07 §5.5: "not ever, until I say otherwise", a preference that grants nothing.
-- Scoped by market key (`<Realm>-<Faction>` on every flavor; the data key drops the
-- faction on a modern client). In `db.profile`, outside the AceDB defaults (the logout
-- sweep strips a default-equal field) and created on the first write. Player-authored, so
-- a press past `LOGISTICS_MAX_IGNORED` per market or `LOGISTICS_MAX_IGNORED_MARKETS`
-- markets is refused with a sentence, never evicted. Rows store the `ignoredSeq` written at.
BBB.LOGISTICS_MAX_IGNORED = BBB.LOGISTICS_MAX_IGNORED or 200
BBB.LOGISTICS_MAX_IGNORED_MARKETS = BBB.LOGISTICS_MAX_IGNORED_MARKETS or 16

-- The longest item key this store will hold. A key is the wire's own `itemKey`
-- (spec 02), so a longer one came from somewhere else and is refused rather than
-- truncated: a truncated key matches a DIFFERENT item.
local MAX_IGNORED_KEY_BYTES = 128

local function ignoredScope(self)
    if type(self.GetMarketKey) ~= "function" then return nil end
    local ok, key = pcall(self.GetMarketKey, self)
    if not ok or type(key) ~= "string" or key == "" then return nil end
    return key
end

-- The profile section, READ ONLY: absent is the ordinary state and answers nil,
-- exactly as `ProfileTable` does for every other preference in this addon.
local function ignoredSection(self)
    if type(self.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(self.ProfileTable, self, "logistics")
    if not ok or type(section) ~= "table" then return nil end
    return section
end

-- Create on the first write, in one place, under pcall: `db.profile` can raise
-- (Bridge.lua's `ProfileTable`), and the callers are a click handler and the slash ladder.
-- Answers the section and its store, or nil.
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

-- The stored rows for this market, or nil. Every read tolerates a section written
-- by a newer build or by hand: a non-table anywhere on the path answers nil, which
-- reads as "nothing is skipped" — the direction that shows the player their rows
-- rather than silently hiding them.
local function ignoredRows(self)
    local section = ignoredSection(self)
    local store = section and section.ignored
    if type(store) ~= "table" then return nil end
    local scope = ignoredScope(self)
    if scope == nil then return nil end
    local rows = store[scope]
    return type(rows) == "table" and rows or nil
end

local function ignoredKey(value)
    if type(value) ~= "string" then return nil end
    value = value:match("^%s*(.-)%s*$")
    if value == "" or #value > MAX_IGNORED_KEY_BYTES then return nil end
    return value
end

-- A stored value's write stamp, or nil where the value is not a skip at all. This
-- build writes a positive whole number; a build before the bound wrote a bare
-- `true`, which still skips and, carrying no order, is older than any stamped row.
-- Anything else — a zero, a fraction, a string written by hand — skips nothing.
local function stampOf(value)
    if value == true then return 0 end
    if type(value) == "number" and value >= 1 and value % 1 == 0 then return value end
    return nil
end

-- The newest stamp a market's rows carry (0 for none, -1 for a market that is not a
-- table at all), so the next write's sequence is past every one already stored.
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

--- Whether the player asked this addon to skip `itemKey` on this market; the four
--- families read it through a feature detect.
function BBB:LogisticsIgnored(itemKey)
    local key = ignoredKey(itemKey)
    if key == nil then return false end
    local rows = ignoredRows(self)
    return rows ~= nil and stampOf(rows[key]) ~= nil
end

--- Every key skipped on this market, sorted. A FRESH array: a caller that sorts or
--- truncates what it is handed cannot rewrite the stored preference through it.
function BBB:LogisticsIgnoredList()
    local out = {}
    local rows = ignoredRows(self)
    if rows == nil then return out end
    for key, value in pairs(rows) do
        if type(key) == "string" and stampOf(value) ~= nil then out[#out + 1] = key end
    end
    table.sort(out)
    return out
end

--- Skip `itemKey` always, or stop skipping it. Returns true, or false plus a closed word
--- (`invalid_key`, `no_scope`, `store_unreadable`, `not_ignored`, `full`, `markets_full`),
--- the shape `BBB:AllowMailRecipient` answers in. A full store refuses; nothing is dropped.
function BBB:SetLogisticsIgnored(itemKey, on)
    local key = ignoredKey(itemKey)
    if key == nil then return false, "invalid_key" end
    local scope = ignoredScope(self)
    if scope == nil then return false, "no_scope" end
    if not on then
        local rows = ignoredRows(self)
        if rows == nil or rows[key] == nil then return false, "not_ignored" end
        rows[key] = nil
        -- An emptied market goes whole: kept, it would cost the saved file a table
        -- and a key for a setting that holds nothing.
        local section = ignoredSection(self)
        if next(rows) == nil and section ~= nil and type(section.ignored) == "table" then
            section.ignored[scope] = nil
        end
        return true
    end
    local section, store = ignoredSectionForWrite(self)
    if store == nil then return false, "store_unreadable" end
    local rows = store[scope]
    if type(rows) ~= "table" then
        -- A market the store does not hold yet takes one of its market slots.
        local markets = math.max(1,
            math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED_MARKETS) or 16))
        if entryCount(store) >= markets then return false, "markets_full" end
        rows = {}
        store[scope] = rows
    end
    -- A key already skipped keeps its stamp: pressing it again is not a newer choice
    -- about it.
    if stampOf(rows[key]) ~= nil then return true end
    -- What the market holds of the player's skips; a value that marks no skip holds
    -- no choice of theirs and takes no slot.
    local skips = 0
    for _, value in pairs(rows) do
        if stampOf(value) ~= nil then skips = skips + 1 end
    end
    local cap = math.max(1, math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED) or 200))
    if skips >= cap then return false, "full" end
    local stamp = math.max(math.floor(tonumber(section.ignoredSeq) or 0),
        marketStamp(rows)) + 1
    rows[key] = stamp
    section.ignoredSeq = stamp
    return true
end

--- Stop skipping what `/bbb logistics unskip` names on this market: an item key as the
--- list prints it (with or without `i:`), an item link (its base item), or `all`. The row's
--- own undo reaches only items the plan still sends, so this is the way to make room.
--- Answers how many skips went (or false and the closed word), then the key it read.
function BBB:UnskipLogistics(word)
    if type(word) ~= "string" then return false, "invalid_key" end
    if word == "all" then
        local scope = ignoredScope(self)
        if scope == nil then return false, "no_scope" end
        local count = #self:LogisticsIgnoredList()
        local section = ignoredSection(self)
        if count == 0 or section == nil or type(section.ignored) ~= "table" then
            return false, "not_ignored"
        end
        section.ignored[scope] = nil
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

--- The sentence for a refusal `SetLogisticsIgnored` answers when the player's own
--- press could not be kept, or nil for a word that needs none. Each names the command
--- that makes room, which needs no plan row. Resolved at call time
--- (`Locales\enUS.lua` loads after this file).
function BBB:LogisticsIgnoredRefusalText(word)
    if word == "full" then
        return BBB.FormatLabel("LOGISTICS_SKIP_FULL",
            "this market's skip list already holds %d items; stop skipping one first with /bbb logistics unskip.",
            math.max(1, math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED) or 200)))
    end
    if word == "markets_full" then
        return BBB.FormatLabel("LOGISTICS_SKIP_MARKETS_FULL",
            "skip lists are already kept for %d markets; clear one with /bbb logistics unskip all while playing on that market.",
            math.max(1, math.floor(tonumber(BBB.LOGISTICS_MAX_IGNORED_MARKETS) or 16)))
    end
    return nil
end

-- ── The plan choke (property 2) ─────────────────────────────────────────────
-- The only `WorkflowPlanState` call site in this file, so every section and accessor
-- inherits one read-time expiry answer: the snapshot, or nil and `none`, `expired` or
-- `clockless`. The accessor is read once into a local so the symbol occurs exactly once.
local function planSnapshot(self)
    local reader = self.WorkflowPlanState
    if type(reader) ~= "function" then return nil, "none" end
    local ok, state = pcall(reader, self)
    if not ok or type(state) ~= "table" then return nil, "none" end
    if state.status ~= "active" then return nil, state.status or "none" end
    return state
end

--- The resident plan's sequence, or nil where no plan is readable. Published so
--- the tick store's callers key against the same reading the sections do.
function BBB:LogisticsPlanSequence()
    local snapshot = planSnapshot(self)
    return snapshot and snapshot.planSequence or nil
end

-- ── Per-entry validation of the `logistics` block ───────────────────────────
-- Bridge.lua admits the block envelope-only (the login path must not walk 2,000 moves),
-- so field checks happen here at reach time. Each validator is total: a bad entry is
-- dropped and counted, and the walk continues.

-- The wire's closed location vocabulary (`WORKFLOW_PLAN_LOCATION_KINDS` in protocol.rs
-- and packages/protocol), one table for every location-typed field. The solver's narrower
-- endpoint set is the server's property; re-asserting it here would silently drop entries.
local LOCATION_KINDS = {
    bags = true, equipped = true, bank = true, reagent_bank = true,
    warband_bank = true, mail = true, auctions = true, guild_bank = true,
    unknown = true,
}

-- The five coverage verdicts, spelled as the wire does (`WORKFLOW_PLAN_COVERAGE_VERDICTS`):
-- an unknown verdict would claim something about the bank the server did not say.
local COVERAGE_VERDICTS = {
    observed = true, partial = true, not_observed = true, unsupported = true,
    disabled = true,
}

local MAX_ENTRY_TEXT_BYTES = 128
-- Bare character fields share the workflow wire's 64-UTF-16-unit contract. Four
-- bytes per unit admits every UTF-8 spelling without requiring a Lua-side encoder.
local MAX_CHARACTER_TEXT_BYTES = 256

local function textOk(value, bytes)
    return type(value) == "string" and #value > 0 and #value <= (bytes or MAX_ENTRY_TEXT_BYTES)
end

local function countOk(value)
    return type(value) == "number" and value >= 0 and value % 1 == 0
        and value <= 2147483647
end

-- A `missing[]` list: location names, `{}` where the solver named none, always a list.
-- nil for a shape no renderer can write.
local function admitLocationList(raw)
    if type(raw) ~= "table" then return nil end
    local out = {}
    for index = 1, #raw do
        if not LOCATION_KINDS[raw[index]] then return nil end
        out[index] = raw[index]
    end
    return out
end

-- Field names are the renderer's (savedvars.rs `render_workflow_logistics`:
-- `{coverage=…,location=…,observedAt=…}`); the section's character lives in `scope`.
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
    -- A move from a place to itself is not a move, and the solver never emits
    -- one; a plan that carries one is a plan whose solver disagreed with itself.
    if raw.from == raw.to then return nil end
    -- Optional, as on the wire: the renderer omits it for a shared endpoint (a warband or
    -- guild bank), written once per account rather than per alt.
    if raw.character ~= nil
        and not textOk(raw.character, MAX_CHARACTER_TEXT_BYTES) then return nil end
    if raw.moveUid ~= nil and not textOk(raw.moveUid, 26) then return nil end
    return {
        itemKey = raw.itemKey, qty = raw.qty, from = raw.from, to = raw.to,
        character = raw.character, moveUid = raw.moveUid,
    }
end

-- The ruled `blocked[]` shape: itemKey, character, to, reason, missing, because, and no
-- `ruleId` (the site names the rule from its own `refusals[]`).
local function admitBlocked(raw)
    if type(raw) ~= "table" then return nil end
    if not textOk(raw.itemKey, 32) then return nil end
    -- Optional for the same reason a move's is: a refusal about a destination
    -- every character in the scope reaches is reported ONCE, with no character.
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

-- The reach-time walk is bounded by the accept-time envelope ceiling, however the arrays
-- are nested.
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

--- Validate a raw `logistics` block into fresh, per-entry-checked sections. Returns the
--- sections and how many entries were dropped (partly unreadable is not empty).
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
            -- The section's character lives in `scope`, where the renderer puts it.
            local scope = section.scope
            if type(scope) == "table" and scope.character ~= nil
                and textOk(scope.character, MAX_CHARACTER_TEXT_BYTES) then
                record.character = scope.character
            end
            -- The rest of the scope: the site promises loop freedom only inside one scope,
            -- so MoveAdapter.lua's loop check reads only sections taking in this character.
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

--- The resident plan's validated logistics sections (through `BBB:WorkflowLogistics`,
--- feature-detected), or nil.
function BBB:LogisticsPlanSections()
    if planSnapshot(self) == nil then return nil end
    if type(self.WorkflowLogistics) ~= "function" then return nil end
    local ok, raw = pcall(self.WorkflowLogistics, self)
    if not ok then return nil end
    return self:LogisticsAdmitSections(raw)
end

-- ── Reading the plan's rows ─────────────────────────────────────────────────

--- Whether this client has a character sync lane at all: plain Era and Hardcore have none,
--- so no plan can be compiled for them and the section says so. Asked through the shipped
--- predicate, never a flavor table.
local function syncLaneAvailable(self)
    if type(self.IsCharacterUploadSupported) ~= "function" then return true end
    local ok, supported = pcall(self.IsCharacterUploadSupported, self)
    if not ok then return true end
    return supported and true or false
end

--- Whether every switch above `family` is on: spec 08's master, this file's own, and the
--- family's registry vote. This file's is off only when exactly `false`, the rule all four
--- adapters read it by.
local function familyEnabled(self, family)
    if BBB.LOGISTICS_ENABLED == false then return false end
    if type(self.ActionFamilyEnabled) ~= "function" then return false end
    local ok, enabled = pcall(self.ActionFamilyEnabled, self, family)
    return ok and enabled == true
end

--- The evidence verdict for a family on this client (spec 07 section 9.8's gate,
--- consumed from `BBB.ACTION_EVIDENCE` rather than re-declared). `nil` where the
--- registry cannot answer, which reads as unverified.
local function familyEvidence(self, family)
    if type(self.ActionEvidence) ~= "function" then return nil end
    local ok, verdict = pcall(self.ActionEvidence, self, family)
    if not ok then return nil end
    return verdict
end

-- The refusal word for a task the game will not let any press make, read off the
-- validated block when the list paints, or nil: a mail carrying gold or a charge (the
-- send lane never attaches either), a destroy whose spell no button can cast. A word,
-- never the money it was read from.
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

--- One row record for the section's list: identity, quantity and state, with NO
--- money key. Tier (i) of section 4 row 4 is a property of this table's SHAPE —
--- a queued row cannot render a figure it was never handed.
local function rowRecord(self, task)
    local action, reason, family = nil, nil, nil
    if type(self.WorkflowActionTask) == "function" then
        local ok, a, r, f = pcall(self.WorkflowActionTask, self, task.taskUid)
        if ok then action, reason, family = a, r, f end
    end
    local row = {
        taskUid = task.taskUid,
        revision = task.revision,
        title = task.title,
        kind = task.kind,
        displayOrder = task.displayOrder,
        family = family,
        reason = reason,
        progress = task.progress,
        blocked = action == nil,
        -- The character the task list assigned the task to, for the refusal that names
        -- them.
        assigned = type(task.assignedCharacter) == "string" and task.assignedCharacter or nil,
    }
    -- A row the choke refused still names an item, a quantity and a recipient: its
    -- identity comes from the plan's validated block (`WorkflowTaskIdentity`), which
    -- carries no money and arms nothing.
    if action == nil and type(self.WorkflowTaskIdentity) == "function" then
        local ok, identity = pcall(self.WorkflowTaskIdentity, self, task.taskUid)
        if ok and type(identity) == "table" then action = identity end
    end
    if not row.blocked then row.handOnly = handOnlyWord(self, family, action) end
    if action ~= nil then
        -- Identity and quantity only. `itemKey`, `qty`, the endpoints, the
        -- recipient, the method: all of them are what the row IS, and none of
        -- them is money.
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
                -- The item keys a mail carries: what the "skip always" list is
                -- read against, since a mail carrying ANY skipped item is refused
                -- whole — identity, never money.
                if type(entry) == "table" and type(entry.k) == "string" then
                    keys[#keys + 1] = entry.k
                end
            end
            row.qty = row.qty or total
            row.itemKeys = keys
            row.itemKey = row.itemKey or keys[1]
        end
    end
    row.key = row.moveUid or row.taskUid
    return row
end

-- ── The warehouse's own source: the player's rules (Warehouse.lua) ──────────
-- The Warehouse section also lists the moves the player's own rules want
-- (`BBB:WarehouseLocalMoves()`, `origin = "local"`, a `localKey` for a uid). They are not
-- tasks: no receipt, no tick. A rule beats the plan for its item; dropped plan rows are
-- counted for the note line.
local function warehouseAsk(self, name, ...)
    local fn = self[name]
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, self, ...)
    if not ok then return nil end
    return a, b
end

local function localWarehouseRows(self)
    local rows = warehouseAsk(self, "WarehouseLocalMoves")
    if type(rows) ~= "table" then return {} end
    return rows
end

local function hasLocalRules(self)
    return warehouseAsk(self, "WarehouseHasRules") == true
end

-- The items a rule governs, read once per merge so every plan row is a set lookup (the
-- merge repaints on each BAG_UPDATE_DELAYED at the bank).
local function governedItems(self)
    local set = warehouseAsk(self, "WarehouseGovernedItems")
    return type(set) == "table" and set or nil
end

local function coveredByRule(self, itemKey, governed)
    return warehouseAsk(self, "WarehouseGoverns", itemKey, governed) == true
end

-- The plan move rows the last warehouse read dropped for a rule: how many, and the item
-- of each, so the note line can name it. Rewritten on every read.
local coveredPlanMoves = { count = 0, itemIds = {} }

-- A plan move whose bank leg cannot be read waits on the bank, as a rule's move does. The
-- leg is read as the adapter reads it (`BBB:MoveEndpoint`): shut only on its own
-- `house_closed`, never on a frame a bag addon may hide. The row's key stays its moveUid.
-- `shut` memoizes one answer per endpoint for the read.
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

--- The section's rows, in display order, plus the count this build could not read. A
--- task routed to another section is skipped per row; one the choke refuses is still a
--- row, carrying its refusal word.
function BBB:LogisticsRows(sectionId)
    local wanted = KIND_OF_SECTION[sectionId]
    if wanted == nil then return nil, 0 end
    if sectionId == "warehouse" then
        local local_ = localWarehouseRows(self)
        local planRows, skipped = self:LogisticsPlanRows(sectionId)
        if planRows == nil then
            coveredPlanMoves = { count = 0, itemIds = {} }
            -- No plan: the rules alone are the list, and a player with rules and
            -- nothing to move has an EMPTY list, not a missing one.
            if #local_ == 0 and not hasLocalRules(self) then return nil, 0 end
            return local_, 0
        end
        local merged, covered, shut, coveredIds = {}, 0, {}, {}
        for _, row in ipairs(local_) do merged[#merged + 1] = row end
        local governed = #planRows > 0 and governedItems(self) or nil
        for _, row in ipairs(planRows) do
            -- A move refused for another market or character is that one's task; it stays
            -- blocked, saying whose it is, never "left to your own rule".
            local elsewhere = row.blocked
                and (row.reason == "wrong_realm" or row.reason == "wrong_character")
            if row.itemKey ~= nil and governed ~= nil and not elsewhere
                and coveredByRule(self, row.itemKey, governed) then
                covered = covered + 1
                coveredIds[#coveredIds + 1] = tonumber(row.itemId)
                    or tonumber(row.itemKey:match("^i:(%d+)")) or false
            else
                row.origin = "plan"
                if not row.blocked and bankLegShut(self, row, shut) then
                    row.blocked, row.reason = true, "house_closed"
                end
                merged[#merged + 1] = row
            end
        end
        coveredPlanMoves = { count = covered, itemIds = coveredIds }
        return merged, skipped
    end
    return self:LogisticsPlanRows(sectionId)
end

--- The plan's own rows for a section, exactly as the plan choke answers them, with
--- no local source merged in. `LogisticsRows` is what the sections read; this is its
--- plan half, published for the Warehouse section's merge and its note.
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
            -- A kind this file does not route at all: not this section's row and
            -- not an error either. Counted so a surface can say the plan carried
            -- rows it is not showing.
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

--- The section's state, from the nine, plus the detail the sentence needs. Order is the
--- contract: no sync lane before "no plan" (only one is true on plain Era), a switched-off
--- family before the rows. `rows` is optional, so one paint costs one walk of the choke.
function BBB:LogisticsState(sectionId, rows)
    if KIND_OF_SECTION[sectionId] == nil then return nil end
    -- The player's own warehouse rules need no plan and no sync lane: while any rule
    -- is one this character follows, the Warehouse section's list is theirs, and the
    -- two plan-side states would only say something untrue about it.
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

    -- In flight beats blocked: a row the player started is what they most need reported.
    -- Interrupted counts even at zero done; the wire's flag says so, not the quantities.
    local blocked, closed, fight, theirs = 0, 0, 0, 0
    for i = 1, #rows do
        local row = rows[i]
        local progress = row.progress
        if type(progress) == "table"
            and (progress.interrupted == true
                or (progress.qty > 0 and progress.qty < progress.requestedQty)) then
            return "in-flight", row
        end
        if row.blocked then
            blocked = blocked + 1
            if row.reason == "house_closed" then closed = closed + 1 end
            if row.reason == "in_combat" then fight = fight + 1 end
            -- `S.elsewhere`'s rule, which is not in scope here.
            if row.reason == "wrong_realm" or row.reason == "wrong_character" then
                theirs = theirs + 1
            end
        end
    end
    -- A section whose rows are all waiting on one window names the WINDOW, not
    -- the refusal: "open your mailbox" is a fix and "blocked" is not.
    if closed == #rows then return "frame-not-open" end
    if not anyVerified then return "not-verified" end
    -- A row waiting on a shut window is not a fault (it reads "Waiting" in the list),
    -- so it is not counted as one: the banner's count is the rows something actually
    -- refused, out of this character's own, as the sidebar's badge counts them: another
    -- character's or realm's task is theirs. A fight is a wait as well: the bar says
    -- it, and no row is a fault for it.
    local refused = blocked - closed - fight - theirs
    if refused > 0 then return "blocked", refused, #rows - theirs end
    return "ready"
end

-- ── The rendered copy for each state ────────────────────────────────────────

-- The view's helpers and word tables, held in one file-level table: the main chunk is
-- near Lua 5.1's 200-local ceiling.
local S = {}

-- Set (or clear, with nil) the row a section has selected, swept with the ticks.
function S.setSelected(sectionId, key, sequence)
    tickRows(sequence)
    ticks.selected[sectionId] = type(key) == "string" and key or nil
    return ticks.selected[sectionId]
end

-- One wording per shut window, "Open <the window> to …", in the banner and the state view;
-- the bar's title (`S.closedTitle`) and a waiting row's reason (`S.waitReason`) name the
-- same window, never as a fault.
local FRAME_TEXT = {
    warehouse = function()
        return label("LOGISTICS_FRAME_CLOSED_BANK",
            "Open your bank to work through this list.")
    end,
    mail = function()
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

-- The bar's title over a press stood down for a shut window, per section: the
-- window's own name rather than "Not done", which read as a fault to fix.
S.closedTitle = {
    warehouse = function() return label("LOGISTICS_TITLE_BANK_CLOSED", "Bank closed") end,
    mail = function() return label("LOGISTICS_TITLE_MAILBOX_CLOSED", "Mailbox closed") end,
    vendor = function() return label("LOGISTICS_TITLE_MERCHANT_CLOSED", "Merchant closed") end,
}

-- Whether this install was never written by the desktop app (`BBB:IsStandalone`): it
-- waits on no delivery, so nothing here asks it to sync. Feature-detected and contained.
function S.standalone(self)
    local fn = self.IsStandalone
    if type(fn) ~= "function" then return false end
    local ok, answer = pcall(fn, self)
    return ok and answer == true
end

local STATE_TEXT = {
    -- The reason under the shell's own loading title ("Reading"), so it names what is
    -- read and never repeats the title's verb (the house style's loading rule).
    loading = function()
        return label("LOGISTICS_STATE_LOADING",
            "Your task list's rows for this section are still coming in.")
    end,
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
    -- A diagnostic, not a lock: the guided row attempts nothing until the player takes the
    -- try press. Said on the bar's hover (`S.notVerifiedHover`), never as the headline,
    -- since it is the shipped default everywhere.
    ["not-verified"] = function()
        return label("LOGISTICS_NOT_VERIFIED_ON_THIS_CLIENT",
            "Nobody has confirmed this action on this version of WoW yet.")
    end,
    ready = function()
        return label("LOGISTICS_STATE_READY", "Ready.")
    end,
}

-- No list on screen, by why: an install the desktop app never wrote waits on no
-- delivery and is asked to sync nothing; an expired list comes back with the app's next
-- fetch. Destroy has no list of the player's own, so its sentences say what the section
-- does, and where its Reload press stands, what a reload brings.
-- The ways this client destroys a stack, in words: only the methods its own spell data
-- holds (DestroyAdapter.lua `DestroyMethodsOffered`).
function S.destroyHow(self)
    local offered, methods = {}, nil
    if type(self.DestroyMethodsOffered) == "function" then
        local ok, answer = pcall(self.DestroyMethodsOffered, self)
        if ok and type(answer) == "table" then methods = answer end
    end
    -- A build without the adapter keeps every method, as the sentence always said.
    for _, method in ipairs(methods or { "disenchant", "prospect", "mill" }) do
        offered[method] = true
    end
    if offered.mill then
        return label("LOGISTICS_DESTROY_HOW_ALL", "disenchant, mill or prospect")
    elseif offered.prospect then
        return label("LOGISTICS_DESTROY_HOW_PROSPECT", "disenchant or prospect")
    end
    return label("LOGISTICS_DESTROY_HOW_DISENCHANT", "disenchant")
end

function S.noPlanText(self, sectionId, status)
    local destroy = sectionId == "destroy"
    if S.standalone(self) then
        if destroy then
            return BBB.FormatLabel("LOGISTICS_DESTROY_STANDALONE",
                "Task lists from the desktop app put stacks to %s here, one at a time. On your own, cast the spell from your spellbook.",
                S.destroyHow(self))
        end
        return label("LOGISTICS_STATE_NO_PLAN_THIS_COMPUTER",
            "No task list on this computer. Task lists come from the desktop app.")
    end
    if status == "expired" then
        return label("LOGISTICS_STATE_PLAN_EXPIRED",
            "Your task list has expired. Once the desktop app fetches a new one, it can show"
            .. " here by itself, and a reload loads it at once.")
    end
    if destroy and status == "none" then
        return BBB.FormatLabel("LOGISTICS_DESTROY_NO_PLAN_RELOAD",
            "Stacks to %s appear here, one at a time, once the desktop app delivers a task list; a reload loads it at once.",
            S.destroyHow(self))
    end
    if destroy then
        return BBB.FormatLabel("LOGISTICS_DESTROY_NO_PLAN",
            "Stacks a task list marks to %s appear here, one at a time, once the desktop app delivers one.",
            S.destroyHow(self))
    end
    return label("LOGISTICS_STATE_NO_PLAN_NONE",
        "Rows from a task list appear here once the desktop app delivers one.")
end

--- The sentence a section's banner shows for `state`. `detail` is the state's own
--- second value: the blocked count, the in-flight row, or the plan status.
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
                "This stopped part-done: %d of %d.", done, want)
        end
        return BBB.FormatLabel("LOGISTICS_STATE_IN_FLIGHT", "In progress: %d of %d.",
            done, want)
    end
    local entry = STATE_TEXT[state]
    return entry and entry(self) or nil
end

-- Whether the website paused `family` for this addon release (Actions.lua's switch).
function S.familyPaused(self, family)
    local fn = self.ActionFamilyReleaseOff
    if type(fn) ~= "function" then return false end
    local ok, off = pcall(fn, self, family)
    return ok and off == true
end

-- What each section's release switch pauses, and what the player uses meanwhile. The
-- website can lift it without an addon update, so no sentence promises one.
S.PAUSED_TEXT = {
    warehouse = function()
        return label("LOGISTICS_PAUSED_WAREHOUSE",
            "Moving stacks between your bags and bank is paused for now. Drag them yourself meanwhile.")
    end,
    mail = function()
        return label("LOGISTICS_PAUSED_MAIL",
            "Collecting and sending mail is paused for now. Use the mailbox's own window meanwhile.")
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

-- The section's own sentence for a family the website paused for this addon release,
-- said once in its banner, or nil.
function S.releaseOffText(self, sectionId)
    local families = SECTION_FAMILIES[sectionId] or {}
    local paused = {}
    for _, family in ipairs(families) do
        if S.familyPaused(self, family) then paused[#paused + 1] = family end
    end
    if #paused == 0 then return nil end
    -- One of the Vendor section's two arms names that arm alone.
    local entry = (#paused == 1 and #families > 1) and S.PAUSED_TEXT[paused[1]]
        or S.PAUSED_TEXT[sectionId]
    return entry and entry() or nil
end

-- Whether no family `sectionId` works is on (the website's pause or the addon's own
-- switch): the section's banner then says why, and no row there can be worked.
function S.sectionOff(self, sectionId)
    for _, family in ipairs(SECTION_FAMILIES[sectionId] or {}) do
        if familyEnabled(self, family) then return false end
    end
    return true
end

--- The paused sentence for `sectionId`, for a surface with no section banner (the bank
--- dock), or nil while nothing in it is paused.
function BBB:LogisticsReleaseOffText(sectionId)
    return S.releaseOffText(self, sectionId)
end

-- The Mail section's banner over its four replacing states: the inbox pane below works
-- with no task list, so the line says what is missing and points at what works. Where no
-- task list can ever arrive, the line says what the pane does instead of naming one.
function S.mailPlanNone(self, state)
    if state == "no-sync-lane" or (state == "no-plan" and S.standalone(self)) then
        -- The inbox is all the section works there, so a pause on mail is the line, never
        -- a pointer at the presses it greys.
        local paused = S.familyPaused(self, "mail") and S.PAUSED_TEXT.mail() or nil
        if paused ~= nil then return paused end
        return label("LOGISTICS_MAIL_LOCAL_ONLY",
            "Collect your mail below; send from the mailbox's own Send Mail tab.")
    end
    return label("LOGISTICS_MAIL_PLAN_NONE",
        "Nothing to send from a task list. Your mailbox below works on its own.")
end

-- The Destroy section's own title over a replacing state: what the section is for.
function S.destroyNone()
    return label("LOGISTICS_DESTROY_NONE_TITLE", "Nothing to destroy")
end

-- ── The count line: counts, never copper (tier (iii)) ───────────────────────
-- Four counts, each with singular and plural, in each section's title row. Each arm is its
-- own `BBB.FormatLabel` call with literal key and fallback, the shape the locale scanner
-- reads; a key parked in a table field would ship unchecked.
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

-- ════════════════════════════════════════════════════════════════════════════
-- THE VIEW HALF — the four sections, their action bars, and the Mail inbox pane
-- ════════════════════════════════════════════════════════════════════════════
-- Each section is a `UI.Stack`: title row, banner, the list (the one fill child), the
-- selected row's detail and the action bar; Mail adds its inbox pane, which never hides.
-- Every press reaches the client only through an adapter's own binder (`MoveBindCommit`,
-- `MailSendBindCommit`, `VendorBuyBindCommit`, `DestroyBindCommit`, `VendorSellBindMark`,
-- `MailCollectBindCommit`): a `UI.ConfirmButton` whose click re-runs the prepare, stops on
-- a difference, then presses a hidden commit seam in the same click. Outcomes arrive by
-- observation and never become a next action. Money stays with the selected row.

-- ── The Mail section's inbox collection lane ────────────────────────────────
-- The surface half of MailAdapter.lua's collection lane; the confirm control is bound
-- through `BBB:MailCollectBindCommit`. Each mail's Gold is the mail's own money, a charge
-- on delivery shown as one (minus), and the head line totals what the mails hold: the
-- player's own money, never a market figure. No timer advances anything: Collect next
-- takes one mail, and Collect all (`BBB:MailCollectRunBindCommit`) takes each next one
-- on the last one's settle, which the adapter hears.

local COLLECT_COLUMNS = {
    -- `WHAT` carries the subject: the shared catalog has no SUBJECT id and minting
    -- one belongs to the widget file, not to a section. Where the window is narrow the
    -- sender goes first, then the days left, before an auction house subject is cut:
    -- the column's floor is one, measured in the language and text size on screen.
    { key = "from", titleId = "FROM", width = 120, cell = "text", sortable = true,
        priority = 3 },
    { key = "what", titleId = "WHAT", cell = "text", flex = true, sortable = true,
        sample = function() return S.subjectSample() end },
    { key = "gold", titleKey = "LOGISTICS_COLLECT_COL_GOLD", titleFallback = "Gold",
        cell = "money", sortable = true },
    { key = "days", titleKey = "LOGISTICS_COLLECT_COL_DAYS", titleFallback = "Days left",
        cell = "num", sortable = true, priority = 2,
        sample = function(measure) return S.collectDaysSample(measure) end },
    -- Measured from the widest of its words in the language and text size on screen.
    { key = "state", titleId = "STATE", width = 96, cell = "badge", maxWidth = 220,
        sample = function(measure) return S.collectStateSample(measure) end },
}

-- The same list beside the mailbox itself (`BBB:MailDockSurface`), in the dock's 356
-- units: what the mail is and its gold always; who sent it, then its state word, only
-- where a language leaves them the room after an auction house subject whole. The
-- mailbox the dock stands beside names every sender, a charge reads as one in the Gold
-- column, and a take in flight says so on the result line.
S.COLLECT_DOCK_COLUMNS = {
    { key = "from", titleId = "FROM", width = 96, cell = "text", sortable = true,
        priority = 3, dropOrder = 1 },
    COLLECT_COLUMNS[2],
    COLLECT_COLUMNS[3],
    { key = "state", titleId = "STATE", width = 96, cell = "badge", maxWidth = 200,
        sample = COLLECT_COLUMNS[5].sample, dropOrder = 2 },
}

local COLLECT_TEXT = {
    heading = function() return label("LOGISTICS_COLLECT_HEADING", "Your mailbox") end,
    -- The inbox list's own state titles: the shut and the empty mailbox read
    -- differently to a player, and a list with nothing in it says which.
    shutTitle = function() return S.closedTitle.mail() end,
    emptyTitle = function() return label("LOGISTICS_COLLECT_EMPTY_TITLE", "Mailbox empty") end,
    -- Opened and not yet answered (`S.mailVisit`): never "empty" before the list came.
    readingTitle = function()
        return label("LOGISTICS_COLLECT_READING_TITLE", "Reading your mailbox")
    end,
    shut = function()
        return label("LOGISTICS_COLLECT_SHUT",
            "Open a mailbox to collect what is waiting in it.")
    end,
    empty = function()
        return label("LOGISTICS_COLLECT_EMPTY", "Your mailbox is empty.")
    end,
    -- Under the empty list's title: what the list is for, not the title again.
    emptyNext = function()
        return label("LOGISTICS_COLLECT_EMPTY_NEXT",
            "Mail that arrives while the mailbox is open shows here.")
    end,
    unsupported = function()
        return label("LOGISTICS_COLLECT_UNSUPPORTED",
            "The game will not let an addon empty a mailbox. Use the mailbox itself.")
    end,
    charge = function() return label("LOGISTICS_COLLECT_CHARGE", "You will pay") end,
    codRow = function() return label("LOGISTICS_COLLECT_ROW_COD", "On delivery") end,
    inMailboxRow = function()
        return label("LOGISTICS_COLLECT_ROW_IN_MAILBOX", "In mailbox")
    end,
    takingRow = function() return label("LOGISTICS_COLLECT_ROW_TAKING", "Collecting") end,
    -- The one collect press: which mail of how many free ones it takes next.
    nextOf = function(position, count)
        return BBB.FormatLabel("LOGISTICS_COLLECT_NEXT_OF", "Collect next · %d of %d",
            position, count)
    end,
    -- Every mail left carries a charge, and the press never walks onto one.
    onlyCod = function()
        return label("LOGISTICS_COLLECT_ONLY_COD",
            "Only mail with a charge is left. Select one to pay for it and collect it.")
    end,
    -- The pane's head line: how many mails the client lists, and the gold they hold.
    head = function(count, money)
        if money == nil then
            if count == 1 then return label("LOGISTICS_COLLECT_HEAD_ONE_NO_GOLD", "1 mail") end
            return BBB.FormatLabel("LOGISTICS_COLLECT_HEAD_NO_GOLD", "%d mails", count)
        end
        if count == 1 then
            return BBB.FormatLabel("LOGISTICS_COLLECT_HEAD_ONE", "1 mail · %s waiting", money)
        end
        return BBB.FormatLabel("LOGISTICS_COLLECT_HEAD", "%d mails · %s waiting", count, money)
    end,
    -- More mail than the client lists: the rest load as mail is taken, or on a reopen.
    overCap = function(more)
        if more == 1 then
            return label("LOGISTICS_COLLECT_OVER_CAP_ONE",
                "1 more waits; it loads as you make room, or reopen the mailbox.")
        end
        return BBB.FormatLabel("LOGISTICS_COLLECT_OVER_CAP",
            "%d more wait; they load as you make room, or reopen the mailbox.", more)
    end,
    -- What is left is mail with nothing to hand over (a letter read and emptied).
    nothingLeft = function()
        return label("LOGISTICS_COLLECT_NOTHING_LEFT",
            "Nothing is left to collect: the mail here carries no gold or items.")
    end,
    -- The press greyed by the lane's own refusal, which the line above it says.
    heldWhy = function()
        return label("LOGISTICS_COLLECT_HELD_WHY",
            "Nothing can be collected right now; the line above says why.")
    end,
}

-- An inbox row's state as a glyph and one word, in the inbox's own words rather than the
-- shared status vocabulary's (whose tones mean something else): "In mailbox" (muted),
-- "Collecting" while its take is with the server, and a cash-on-delivery mail says so in
-- warn.
local COLLECT_ROW_STATE = {
    cod = { tone = "warn", key = "LOGISTICS_COLLECT_ROW_COD", fallback = "On delivery",
        word = COLLECT_TEXT.codRow },
    inMailbox = { tone = "muted", key = "LOGISTICS_COLLECT_ROW_IN_MAILBOX",
        fallback = "In mailbox", word = COLLECT_TEXT.inMailboxRow },
    taking = { tone = "info", key = "LOGISTICS_COLLECT_ROW_TAKING",
        fallback = "Collecting", word = COLLECT_TEXT.takingRow },
}

-- An auction house subject of a common length, in the client's own words where it
-- publishes them: what the What column keeps room for before a column beside it drops.
-- Measured only, never shown.
function S.subjectSample()
    local form = _G.AUCTION_SOLD_MAIL_SUBJECT
    if type(form) ~= "string" or not form:find("%s", 1, true) then
        form = "Auction successful: %s"
    end
    return (form:gsub("%%s", "Netherweave Cloth", 1))
end

-- The Days left column is as wide as its title, which outruns any count of days.
function S.collectDaysSample()
    return label("LOGISTICS_COLLECT_COL_DAYS", "Days left")
end

-- A mail's days left as its cell shows them: whole days, and under one day "<1".
function S.collectDaysText(days)
    days = tonumber(days)
    if days == nil then return nil end
    if days < 1 then return "<1" end
    return ("%d"):format(math.floor(days))
end

-- A mail's Gold cell: its charge on delivery as a charge (minus), else the money it
-- carries; a mail of items alone shows the muted mark.
function S.bindMailGold(cell, mail)
    local cod = type(mail) == "table" and tonumber(mail.codCopper) or 0
    local money = type(mail) == "table" and tonumber(mail.moneyCopper) or 0
    if cod ~= nil and cod > 0 then return cell:SetSignedCopper(-cod) end
    if money ~= nil and money > 0 then return cell:SetCopper(money) end
    return cell:SetCopper(nil)
end

-- What the Gold and Days left columns sort by: the money a mail hands over less its
-- charge, and the days left.
function S.mailSortValue(mail, key)
    if type(mail) ~= "table" then return nil end
    if key == "days" then return tonumber(mail.daysLeft) end
    return (tonumber(mail.moneyCopper) or 0) - (tonumber(mail.codCopper) or 0)
end

-- The widest state word, for the column's measure.
function S.collectStateSample(measure)
    local widest, best = nil, -1
    for _, id in ipairs({ "inMailbox", "cod", "taking" }) do
        local word = COLLECT_ROW_STATE[id].word()
        local width = type(measure) == "function" and tonumber(measure(word)) or #word
        if width ~= nil and width > best then widest, best = word, width end
    end
    return widest
end

-- ── The words a section's rows and bar render ───────────────────────────────

-- A plan row's own state, in the precedence a player needs: skipped, finished, moving
-- now, cannot start, waiting on a shut window, stopped part-done, under way, ready. Shared
-- status words (UI.STATUS_IDS) through `Badge:SetStatus`, each with its reason after the
-- word ("Waiting · bank closed"); a shut window is waiting, never blocked.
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
    -- A family the website paused for this addon release: nothing about the row is
    -- wrong, as Auctioning's and Shopping's rows say it.
    paused = { tone = "muted", key = "LOGISTICS_ROW_PAUSED", fallback = "Paused",
        word = ROW_WORD.paused },
    -- A task the player makes by hand: neither ready for a press nor a fault.
    handOnly = { tone = "info", key = "UI_ACTION_TITLE_GUIDED", fallback = "Your move",
        word = function() return label("UI_ACTION_TITLE_GUIDED", "Your move") end },
}

-- The reason after a waiting or blocked row's word (a lower-case fragment). One resolver
-- per reason, so a rebound row hands the badge the same function and its latch holds.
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
    -- A Warehouse move from the task list, beside the player's own rules' moves.
    task_list = function() return label("LOGISTICS_REASON_TASK_LIST", "task list") end,
    -- A destroy row whose stacks the player combines in the bags first.
    combine = function() return label("LOGISTICS_REASON_COMBINE", "combine stacks") end,
}

-- The shut window each section's waiting rows name.
S.waitReason = { warehouse = "bank", mail = "mailbox", vendor = "merchant" }

-- The refusal words a row only WAITS on: a window to open, never a fault.
S.waiting = { house_closed = true, mailbox_closed = true }

-- The wire's location, direction and method tokens, in the player's words. A token
-- a newer wire adds is rendered as the data it is (sanitized by the cell) rather
-- than dropped.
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
    mail = function() return label("LOGISTICS_PLACE_MAIL", "mailbox") end,
    auctions = function() return label("LOGISTICS_PLACE_AUCTIONS", "auctions") end,
    equipped = function() return label("LOGISTICS_PLACE_EQUIPPED", "equipped") end,
    unknown = function() return label("LOGISTICS_PLACE_UNKNOWN", "unknown place") end,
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
    if entry ~= nil then return entry() end
    return token
end

-- The coverage verdicts the warehouse note names, in the player's words.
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
    -- A bar with no row under it: titled for what it is, never "Not done".
    nothingSelected = function()
        return label("LOGISTICS_TITLE_NOTHING_SELECTED", "Nothing selected")
    end,
    pickRow = function()
        return label("LOGISTICS_PICK_A_ROW", "pick a row in the list to work it.")
    end,
    -- The Mail bar sits under the inbox pane, so its line names the list it is about.
    pickMailRow = function()
        return label("LOGISTICS_PICK_A_MAIL_ROW",
            "pick a row in the task list above to send it.")
    end,
    moved = function() return label("LOGISTICS_OUTCOME_MOVED", "the stack landed.") end,
    notMoved = function()
        return label("LOGISTICS_OUTCOME_NOT_MOVED", "the stack did not move.")
    end,
    bought = function()
        return label("LOGISTICS_OUTCOME_BOUGHT", "bought; it is in your bags.")
    end,
    -- A lot short of its task: what is left, on the line the bar never drops.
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
    -- A sale short of its task: what is left, as a lot short of a purchase says it.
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
    -- Mark as done ticks the row for this session alone, so the sentence says it returns.
    markedDone = function()
        return label("LOGISTICS_MARKED_DONE",
            "you marked this task done; it is offered again after a reload or the next task list.")
    end,
    skippedTitle = function() return label("UI_STATUS_SKIPPED", "Skipped") end,
    skippedTask = function()
        return label("LOGISTICS_SKIPPED_TASK",
            "you skipped this task; it is offered again after a reload or the next task list.")
    end,
}

-- Each adapter's session-latch lift, taken when the player takes the try press: restoring
-- the mechanism over a latched family would arm a button the adapter always refuses.
local LATCH_CLEAR = {
    move = "MoveClearLatch", vendor_buy = "VendorClearLatch", destroy = "DestroyClearLatch",
}

-- A stopped action's reason, from the first moved field, where the adapter answered
-- only its generic "something changed" word: the player reads "the price changed",
-- not "the addon hit an error".
local FIELD_REASON = {
    unitPrice = "price_changed", totalPrice = "price_changed", qty = "qty_changed",
    item = "item_changed", variant = "item_changed", funds = "funds_short",
    cap = "cap_exceeded",
}

-- The per-family caption the primary press carries (the confirm catalog's ids).
local CONFIRM_CAPTION = {
    move = "MOVE_NEXT", mail = "SEND_NEXT", vendor_buy = "BUY_NEXT",
    destroy = "DESTROY_NEXT",
}

-- A refusal word's register on the bar's state line, for the words that are not a
-- plain stand-down: a window to open or a cast to make is the player's move, and a
-- call already with the game is a wait. Everything else stands down.
local REFUSAL_KIND = {
    house_closed = "guided", mailbox_closed = "guided", no_pending_cast = "guided",
    recipient_unverified = "guided",
    -- Not mechanic_unavailable: that is refused at the prepare, so nothing is armed and it
    -- stands down as a blocked row. A fight is its own state.
    in_combat = "combat",
    slot_locked = "pending", destroy_in_flight = "pending", send_in_flight = "pending",
    throttled = "pending", take_in_flight = "pending",
    plan_stale = "stale",
    action_blocked = "refused", action_forbidden = "refused", client_refused = "refused",
}

-- The refusal words that are a DIFFERENCE the player can read rather than a state
-- to wait out: a click that meets one stops in review, with the fields drawn. Every
-- other word stands the press down with its own sentence, so the next paint re-arms
-- it the moment the state clears.
local DIFF_WORDS = {
    item_absent = "item_changed", variant_mismatch = "item_changed",
    variant_unresolved = "item_changed", qty_short = "qty_changed",
    stack_unsplit = "qty_changed", min_stack_short = "qty_changed",
    destination_full = "qty_changed", vendor_value_changed = "price_changed",
    cap_exceeded = "cap_exceeded", insufficient_funds = "funds_short",
    quote_unavailable = "listing_gone", staging_mismatch = "item_changed",
    revalidation_diff = "revalidation_raised", plan_stale = "plan_stale",
    wrong_realm = "realm_changed", wrong_character = "realm_changed",
    recipient_incompatible = "realm_changed", negative_margin = "price_changed",
}

-- The adapters' own diff field keys, onto the diff panel's closed field set. A key
-- the panel cannot name is dropped rather than rendered as a token.
local DIFF_FIELD_KEY = {
    item = "item", qty = "qty", unit_price = "unitPrice", total_price = "totalPrice",
    funds = "funds", cap = "cap", variant = "variant",
}
local DIFF_FIELD_KIND = { qty = "count", item = "text", money = "money", text = "text" }

-- ── The detail panel's own labels ───────────────────────────────────────────
-- The money fields this surface can render and the legend line each carries. A leaf with
-- no resolvable legend entry renders nothing and blocks its task (spec 02 §5.4).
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

-- Which money leaves each kind may render, in the order the panel shows them.
-- A CLOSED list per kind: a leaf not named here has no row, so a wire field
-- added later cannot render itself into this panel without a decision.
local MONEY_FIELDS = {
    mail = { { key = "codCopper", label = "cod" },
        { key = "attachMoneyCopper", label = "attached" } },
    vendor = { { key = "expectedUnitCopper", label = "expected" },
        { key = "maxUnitCopper", label = "maxUnit" },
        { key = "thresholdCopper", label = "threshold" } },
    destroy = { { key = "inputValueCopper", label = "inputValue" },
        { key = "outputValueCopper", label = "outputValue" },
        { key = "marginCopper", label = "margin" } },
    -- `move` carries no money at all on the wire, and that is the honest reason
    -- the warehouse section shows no detail pane: not a policy, an absent field.
    move = {},
}

local legendEntry = BBB.ActionKit.legendEntry

-- The legend names a task list's own figure goes by: the protocol's compiled constant and
-- the site's hand-set price. On a task, "your price" read as a price the player set here.
local TASK_SET_SOURCES = { literal = true, manual = true }

--- A task figure's attribution: "set by your task list · <age>" for a figure the task list
--- itself set, else the shared "<source> · <age>" (`SourceAttributionText`). Answers the
--- text and whether the name was a built-in; nil for a name that cannot be said.
function BBB:TaskSourceText(name, asOf)
    -- The shared map answers first: a source it cannot name renders nothing here either.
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

--- One money row for the detail panel: the copper figure and the sentence naming
--- where it came from and how old that is. nil where the leaf carries an absence
--- code or its legend entry does not resolve — the task blocks and the panel
--- renders no figure, rather than a number with nothing behind it.
function BBB:LogisticsMoneyLine(action, key)
    if type(action) ~= "table" or type(key) ~= "string" then return nil end
    local leaf = action[key]
    if type(leaf) ~= "table" then return nil end
    if type(leaf.copper) ~= "number" then return nil end
    local entry = legendEntry(action, leaf)
    if entry == nil then return nil end
    -- Through the shared source map and age formatter (`SourceAttributionText`): a built-in
    -- source in the player's words, a custom one drawn sanitized. A source that cannot be
    -- named renders nothing, as an unresolved legend entry does.
    local ok, text, builtIn = pcall(self.TaskSourceText, self, entry.name, entry.asOf)
    if not ok or type(text) ~= "string" or text == "" then return nil end
    return leaf.copper, text, builtIn
end

-- ── The sections' frames ────────────────────────────────────────────────────
-- One entry per section; handles live on the container (non-underscore keys) so the price
-- fences' frame walk can see the section tree.
local views = {}

local function widgetsReady()
    return type(UI.List) == "function" and type(UI.Label) == "function"
        and type(UI.Frame) == "function" and type(UI.RowCache) == "function"
        and type(UI.Stack) == "function" and type(UI.ActionBar) == "function"
        and type(UI.TextBlock) == "function" and type(UI.Panel) == "function"
end

local function call(object, method, ...)
    if type(object) ~= "table" or type(object[method]) ~= "function" then return nil end
    local ok, a, b, c = pcall(object[method], object, ...)
    if not ok then return nil end
    return a, b, c
end

-- A text block with nothing to say takes no room AND no place: it is hidden, so the
-- stack skips it and nothing on screen is left standing without an anchor.
local function showIfSaid(block)
    if block == nil then return end
    local text = block:GetText()
    call(block, (type(text) == "string" and text ~= "") and "Show" or "Hide")
end

-- Write a sentence into a text block (sanitized), or clear it, showing it only while it
-- says something. Cleared through the same setter, never `Clear()`, which leaves the
-- label's latch on the old value so the same sentence handed back is skipped.
local function say(block, text)
    if block == nil then return end
    if type(text) == "string" and text ~= "" then
        block:SetUntrusted(text)
    else
        block:SetUntrusted(nil)
    end
    showIfSaid(block)
end

-- A sibling-file call, feature-detected and contained: the adapters may not be in
-- this build at all, and a section that raised on their absence would take itself
-- with it. Answers up to three values, or nil.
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

-- Geometry (spec section 1.3 and 3.7–3.10). Heights are the section stack's; every
-- list is its stack's one fill child and follows the window from there.
local TITLE_HEIGHT = 24
local SECTION_GAP = 4
local LIST_MIN = 22 + 3 * 20
-- A list that keeps to its rows is never under its header and one row, so what follows
-- it starts under its card; the Mail section's inbox is never under one row either,
-- which is what fits the 720x440 minimum.
local FIT_LIST_MIN = 22 + 1 * 20
local INBOX_LIST_MIN = 22 + 1 * 20
local COLLECT_PAD = 6
local COLLECT_ROW = 26
local CHARGE_LABEL_WIDTH = 90
local SEARCH_WIDTH = 208
-- The search box on a tabbed section's tab row: the width the local tabs build theirs.
S.TABBED_SEARCH_WIDTH = 160
-- The mailbox dock's content height: the merchant dock's own, which holds the lane's
-- lines, ten mails (eight under a charge and its sentence) and the collect foot.
S.MAIL_DOCK_HEIGHT = 320
-- The window inbox pane's heading row where it carries the Mailbox · Opened · Sent chips:
-- the history pane's own head row (MailHistory.lua).
S.MAIL_HEAD_HEIGHT = 22
local META_GAP = 8
local DETAIL_PAD = 4
local DETAIL_TITLE = 20
local DETAIL_ROW = 18
local DETAIL_VALUE_WIDTH = 120
local DETAIL_SOURCE_WIDTH = 150
local PRESS_WIDTH = { skip = 164, undo = 172 }

-- ── The two sections with a tab of their own ────────────────────────────────
-- Warehouse and Vendor work with no plan: each has a tab bar with the plan's list (the
-- Moves tab; the Task list tab while a plan carries vendor tasks) and a local tab that
-- Warehouse.lua / VendorHistory.lua build, since those show prices and this file shows
-- none. A tabbed section never pins the state view, which would hide the tab bar.
local TAB_ROW_HEIGHT = 22
local TABBED_TAB_WIDTH = 96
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
    },
}

-- Whether a tabbed section offers its plan tab: the Warehouse's Moves tab always
-- (the rules feed it), the Vendor's Task list only while the plan carries a row.
local function planTabOffered(sectionId, rows)
    if sectionId == "warehouse" then return true end
    return type(rows) == "table" and #rows > 0
end

-- Which tab a tabbed section shows: the player's own choice while it is offered, and
-- otherwise the section's own starting tab — the Warehouse's Rules tab for a player
-- with no rule and no move to make, which is where their first rule is made.
-- `pending` is the rows still to do (`S.pendingRows`), which the Task list tab counts.
local function resolveTab(self, view, rows, pending)
    local tabbed = TABBED[view.sectionId]
    if tabbed == nil then return nil end
    local offered = planTabOffered(view.sectionId, rows)
    if view.sectionId == "warehouse" then
        if view.tab == nil then
            local ruled = hasLocalRules(self)
            view.tab = (ruled or (type(rows) == "table" and #rows > 0)) and tabbed.plan
                or tabbed.localTab
        end
    elseif view.tab == nil or not view.tabPicked then
        -- The Vendor's History, unless a task-list row can be worked at the merchant open
        -- now and the player has not picked a tab themselves.
        view.tab = (offered and S.workableNow(self, rows)) and tabbed.plan or tabbed.localTab
    end
    if view.tab == tabbed.plan and not offered then view.tab = tabbed.localTab end
    -- The Vendor's Task list tab counts the rows still to do, never a done or skipped one.
    if view.sectionId == "vendor" and view.tabs ~= nil then
        local count = tonumber(pending) or 0
        local buttons = view.tabs.tabs
        local button = type(buttons) == "table" and buttons[tabbed.plan] or nil
        if button ~= nil and view.planCount ~= count and type(button.SetWords) == "function" then
            view.planCount = count
            button:SetWords(function()
                return BBB.FormatLabel("VENDOR_TAB_TASKS_COUNT", "Task list (%d)", count)
            end)
            call(view.tabs, "Layout")
        end
    end
    -- A lone tab is no tab bar: the bar steps aside, the row stays for the search box,
    -- and the local pane is told so it can use the row's left (VendorHistory.lua's chips).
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

-- Show the panes (and the search box) of the tab on screen, and mirror it onto the bar
-- without re-entering the selection handler. The plan's box shows only while its list does.
local function applyTab(view)
    local tabbed = TABBED[view.sectionId]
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

-- Whether the Warehouse's press is the one that runs the whole list: while the move
-- family is on its own click. A family the client refused is guided, and then each
-- row is worked by hand as it always was.
local function runMode()
    local mechanism = "player-executes"
    if type(UI.ConfirmMechanism) == "function" then
        local ok, answer = pcall(UI.ConfirmMechanism, "move")
        if ok and type(answer) == "string" then mechanism = answer end
    end
    return mechanism ~= "player-executes"
end

-- Whether the client says a fight is on: feature-detected, and no fight where it
-- cannot answer (the press itself greys on its own combat reading).
function S.inCombat()
    return BBB.ActionKit.inCombat("open")
end

-- The fight's own edge, for the Reload press a state view offers: PLAYER_REGEN_DISABLED
-- fires before InCombatLockdown answers true. Set on that event and cleared on
-- PLAYER_REGEN_ENABLED, as UI/Window.lua's `combat.fighting` does.
S.fighting = false

function S.fightingNow()
    return S.fighting or S.inCombat()
end

-- The Warehouse banner, where the rules say more than the plan's state: how many moves
-- are ready and the press that makes them, or the window they wait on. Nil leaves the
-- state's own sentence; false says nothing (a run is working). A replacing state is the
-- plan pane's own state view's to say.
local function warehouseBanner(self, state, rows, runSteps)
    -- A shut bank is said one way whether the moves are the rules' or the task
    -- list's: how many wait on it.
    if state == "frame-not-open" then
        local count = type(rows) == "table" and #rows or 0
        if count == 1 then
            return label("LOGISTICS_WAREHOUSE_OPEN_BANK_ONE", "Open your bank to make this move.")
        end
        return BBB.FormatLabel("LOGISTICS_WAREHOUSE_OPEN_BANK_MOVES",
            "Open your bank to make these %d moves.", count)
    end
    -- Whenever Move all is the press, whoever's moves it runs (the rules', the task
    -- list's or both), the banner says to press it; the header and the foot count them.
    do
        if (state == "ready" or state == "not-verified") and runMode() then
            -- While a run works the bar says how far it got; the banner keeps its line (so
            -- the list does not jump) and says what Stop does.
            local run = ask(self, "MoveRunState")
            if type(run) == "table" and (run.status == "running" or run.status == "stopping") then
                return label("LOGISTICS_WAREHOUSE_RUNNING",
                    "Move all is working through this list. Stop ends it after the stack in flight.")
            end
            -- A fight greys Move all and the bar says when it returns; quiet here.
            if S.inCombat() then return false end
            local steps = runSteps and runSteps() or ask(self, "WarehouseRunSteps")
            if type(steps) == "table" and #steps > 0 then
                return label("LOGISTICS_WAREHOUSE_READY_PRESS", "Ready. Press Move all.")
            end
        end
    end
    return nil
end

-- The plan pane's own state, standing where the list stood when a state replaces it (so a
-- met rule set is not a blank tab): what this is, why, and on the Warehouse the press to
-- the rules. The banner then says nothing.
S.PLAN_STATE_TITLE = {
    loading = function() return label("UI_STATE_LOADING_TITLE", "Reading") end,
    empty = function() return label("UI_TASKS_TITLE_EMPTY", "Your task list is empty") end,
    ["no-plan"] = function() return label("UI_TASKS_TITLE_NONE", "No task list yet") end,
    ["no-sync-lane"] = function()
        return label("UI_TASKS_TITLE_NO_LANE", "No task lists here")
    end,
}

-- The variant and model for `sectionId`'s plan pane in a state that replaces its list.
function S.planStateModel(self, sectionId, state, detail, total)
    if sectionId == "warehouse" and state ~= "loading" then
        -- The Moves tab's empty is the player's own: no rule yet, or rules that want
        -- nothing moved. The press goes where either is changed.
        local editRules = {
            captionResolver = function() return ask(self, "WarehouseText", "editRules") end,
            onClick = function() self:SelectLogisticsTab("warehouse", "rules") end,
        }
        if not hasLocalRules(self) then
            -- With no rule yet, the press says what it leads to.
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
        -- The bank dock's sentence for the same fact, under the section's own title.
        return "empty", {
            titleResolver = function()
                return label("UI_SECTION_EMPTY_TITLE_WAREHOUSE", "Nothing to move")
            end,
            becauseResolver = function() return ask(self, "WarehouseText", "dockNothing") end,
            action = editRules,
        }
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

-- Show the plan pane's state view for `state`, or hide it (`state` nil).
function S.paintPlanState(self, view, state, detail, total)
    local pane = view.planState
    if pane == nil then return end
    if state == nil then
        call(pane, "Hide")
        return
    end
    local variant, model = S.planStateModel(self, view.sectionId, state, detail, total)
    if pane:Set(variant, model) then call(pane, "Show") end
end

-- The columns each section's list carries, headed from `UI.ColumnLabel`'s shared
-- vocabulary. No money column in any of the four. The title column flexes; the others
-- drop by priority as the window narrows.
local COLUMNS = {
    -- Words first and the count last, so no left-aligned word sits against a
    -- right-aligned amount; rows carry the item's icon and hover.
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
    -- The other three the same way, each row carrying the task's item with icon and
    -- hover; a row whose item the client cannot name (a multi-item mail) shows the task
    -- sentence.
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

-- The State column is as wide as its longest word and reason in the language on screen,
-- within a ceiling, measured over every pair a row can show (`rowStateOf`) and again on a
-- scale change (UI/List.lua `column.sample`).
S.stateReasons = {
    waiting = { "bank", "mailbox", "merchant" },
    blocked = { "wrong_realm", "wrong_character", "plan_stale", "adapter_disabled",
        "in_combat" },
    ready = { "task_list" },
}
S.STATE_ORDER = { "waiting", "blocked", "ready" }
S.probe = { text = "" }
function S.probe.read() return S.probe.text end

-- How wide `text` draws in the row face: one hidden probe label, written through a
-- resolver that reads a slot on S, so measuring builds no closure. Its length where
-- no client measures it.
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

function S.stateSample()
    local best, widest = nil, -1
    local function consider(text)
        if type(text) ~= "string" or text == "" then return end
        local width = S.textWidth(text)
        if width > widest then best, widest = text, width end
    end
    for _, status in ipairs(S.STATE_ORDER) do
        local word = type(UI.StatusWord) == "function" and UI.StatusWord(status) or status
        for _, id in ipairs(S.stateReasons[status]) do
            consider(BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s", word or "",
                S.rowReason[id]()))
        end
    end
    consider(ROW_WORD.working())
    consider(ROW_WORD.stopped())
    consider(ROW_WORD.paused())
    return best
end
for _, columns in pairs(COLUMNS) do
    for _, column in ipairs(columns) do
        if column.key == "state" then
            column.sample, column.maxWidth = S.stateSample, 230
        end
    end
end

-- The row cache's key set: every column, plus the two keys a bind or a search reads
-- that no column shows: a row's reason, and the words its search matches.
local function cacheKeys(columns)
    local keys = {}
    for i = 1, #columns do keys[i] = { key = columns[i].key } end
    keys[#keys + 1] = { key = "why" }
    keys[#keys + 1] = { key = "find" }
    keys[#keys + 1] = { key = "title" }
    return keys
end

-- The client's name for an item id, or nil: names only, never a price (property 1).
function S.itemNameOf(id)
    if type(id) ~= "number" then return nil end
    local c = _G.C_Item
    local fn = type(c) == "table" and c.GetItemNameByID or nil
    if type(fn) == "function" then
        local ok, name = pcall(fn, id)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    -- A client that moved the item reader into C_Item and dropped the global.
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

-- One memoized cell, at file scope rather than a closure per row per refill.
local function memo(cache, index, key, value)
    if value == nil then return false end
    return cache:Set(index, key,
        type(value) == "string" and value or tostring(value))
end

-- A badge cell, latched on what is ON SCREEN: the badge re-resolves its word on
-- every `SetState`, so a bind that called it for a row showing the same state would
-- paint a string per row per scroll step for nothing. The latch reads the badge's
-- own state and its word as drawn, so a pooled row the list blanked is repainted.
local function bindBadge(cell, entry, reason)
    if cell == nil or entry == nil then return end
    -- A vocabulary status: the badge latches on (id, reason) itself.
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
    -- The free form's reason (a by-hand row's "combine stacks"); latched by the badge.
    if type(cell.SetReason) == "function" then cell:SetReason(reason) end
end

--- The provider a section's list is driven by: it owns the rows and memoizes every
--- display string when they change, so `bind` only reads and writes and a scroll tick
--- costs nothing. Rows are addressed by ordinal in the unsorted, unfiltered set
--- (`UI.RowCache:Set` takes `tonumber(index)`), which keeps selection across a sort.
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
    function provider:idIsStable() return true end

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
                        -- No one item to name: the task list's own words, drawn as a
                        -- label and never looked up as an item's name.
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

    -- The task list's words AND the item's name (`find`): the row shows the item, and
    -- its sentence is still a search.
    function provider:setFilter(text)
        self.filter = text
        return self.cache:FilterIndex(self.index, #self.rows, "find", text)
    end

    --- Refill from a fresh row set. EVERY string a bind will read is built here,
    --- once per data change, which is the half of the zero-allocation contract a
    --- structural counter cannot see. `stateOf` answers each row's state word.
    function provider:Fill(rows, stateOf)
        self.rows = rows or {}
        local cache = self.cache
        cache:InvalidateAll()
        local itemIds = self.itemIds
        for i = #itemIds, #self.rows + 1, -1 do itemIds[i] = nil end
        for i = 1, #self.rows do
            local row = self.rows[i]
            -- An item cell's id, read here once rather than parsed in `bind`. A mail of
            -- several items names none of them: its row shows the task list's words.
            local several = type(row.itemKeys) == "table" and #row.itemKeys > 1
            local itemId = (not several) and (tonumber(row.itemId)
                or tonumber(type(row.itemKey) == "string" and row.itemKey:match("^i:(%d+)")
                    or nil)) or nil
            itemIds[i] = itemId or false
            local name = itemId and S.itemNameOf(itemId) or nil
            -- Sorted by what the cell shows: the item's name, else the row's words.
            memo(cache, i, "item", name or row.title)
            memo(cache, i, "title", row.title)
            local find = type(row.title) == "string" and row.title or ""
            if name ~= nil then find = find .. "\n" .. name end
            memo(cache, i, "find", find)
            memo(cache, i, "qty", row.qty)
            if sectionId == "warehouse" then
                memo(cache, i, "from", wordFor(PLACE_TEXT, row.from))
                memo(cache, i, "to", wordFor(PLACE_TEXT, row.to))
            elseif sectionId == "mail" then
                memo(cache, i, "for", row.recipient)
            elseif sectionId == "vendor" then
                memo(cache, i, "action", wordFor(DIRECTION_TEXT, row.direction))
            elseif sectionId == "destroy" then
                memo(cache, i, "kind", wordFor(METHOD_TEXT, row.method))
                -- The running total the bar counts: the plan's own figure waits for the
                -- next sync.
                local progress = row.taskUid ~= nil and ask(BBB, "DestroyProgress", row.taskUid)
                    or nil
                if type(progress) ~= "table" or progress.requestedQty <= 0 then
                    progress = row.progress
                end
                if type(progress) == "table" then
                    memo(cache, i, "progress", tostring(progress.qty) .. "/"
                        .. tostring(progress.requestedQty))
                end
            end
            local state, why = stateOf(row)
            memo(cache, i, "state", state)
            memo(cache, i, "why", why)
        end
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        if self.filter ~= nil then self:setFilter(self.filter) end
        return #self.rows
    end

    --- The row at an ordinal the list handed back, or nil.
    function provider:RowAtOrdinal(ordinal)
        return self.rows[tonumber(ordinal) or 0]
    end

    --- The row carrying `key` (its moveUid, or its taskUid), and its ordinal.
    function provider:RowFor(key)
        for i = 1, #self.rows do
            if self.rows[i].key == key then return self.rows[i], i end
        end
        return nil
    end

    return provider
end

--- The inbox pane's own provider. The same shape the plan lists use — every display
--- string memoized once per data change, `bind` reading and writing only — over the
--- rows `BBB:MailCollectRows()` hands back. Each row's Gold is that mail's own money, and a
--- charge on delivery shows as a charge (see the pane's header).
local function makeCollectProvider(columns)
    columns = columns or COLLECT_COLUMNS
    local provider = {
        columns = columns,
        cache = UI.RowCache(cacheKeys(columns)),
        rows = {},
        index = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache = self.cache
        if cells.from then cells.from:SetUntrusted(cache:Get(id, "from")) end
        if cells.what then cells.what:SetUntrusted(cache:Get(id, "what")) end
        if cells.gold then S.bindMailGold(cells.gold, self.rows[id]) end
        if cells.days then
            local days = cache:Get(id, "days")
            if days == nil then cells.days:SetNumber(nil) else cells.days:SetRaw(days) end
        end
        if cells.state then bindBadge(cells.state, COLLECT_ROW_STATE[cache:Get(id, "state")]) end
    end

    function provider:sort(key, dir)
        local valueOf = nil
        if key == "gold" or key == "days" then
            local rows = self.rows
            valueOf = function(i, k) return S.mailSortValue(rows[i], k) end
        end
        return self.cache:SortIndex(self.index, key, dir ~= "desc", valueOf)
    end

    function provider:Fill(rows)
        self.rows = rows or {}
        local cache = self.cache
        cache:InvalidateAll()
        for i = 1, #self.rows do
            local row = self.rows[i]
            memo(cache, i, "from", row.sender)
            memo(cache, i, "what", row.subject)
            memo(cache, i, "days", S.collectDaysText(row.daysLeft))
            -- The state cell is a word, never a figure: a COD row says `on delivery`.
            local state = "inMailbox"
            if row.taking then
                state = "taking"
            elseif row.cod then
                state = "cod"
            end
            memo(cache, i, "state", state)
        end
        self.index = {}
        for i = 1, #self.rows do self.index[i] = i end
        return #self.rows
    end

    function provider:RowAtOrdinal(ordinal)
        return self.rows[tonumber(ordinal) or 0]
    end

    function provider:RowFor(id)
        for i = 1, #self.rows do
            if self.rows[i].id == id then return self.rows[i], i end
        end
        return nil
    end

    return provider
end

-- ── The detail pane ─────────────────────────────────────────────────────────

-- The figure column: the measured worst case (UI.MoneyColumnWidth), never under 120.
-- Read where used, since the legibility floor can raise the number face.
function S.detailValueWidth()
    local width = DETAIL_VALUE_WIDTH
    if type(UI.MoneyColumnWidth) == "function" then
        local ok, measured = pcall(UI.MoneyColumnWidth)
        if ok and type(measured) == "number" and measured > width then width = measured end
    end
    return width
end

-- The one place this file builds a money region for a plan row (tier (ii)). Every row is
-- cleared on deselection, since a stale figure under a new selection is a lie; its height
-- is the title plus the rows shown.
local function buildDetail(parent)
    local panel = UI.Panel(parent, {})
    if panel == nil then return nil end
    -- The website's own title, single-line and truncated with its whole self in a
    -- tooltip, so a 480-byte title cannot run past the pane.
    panel.title = UI.TextBlock(panel, {
        maxLines = 1, font = "head", color = "text.hi",
        point = { { "TOPLEFT", panel, "TOPLEFT", 8, -DETAIL_PAD },
            { "TOPRIGHT", panel, "TOPRIGHT", -8, -DETAIL_PAD } },
    })
    panel.rows = {}
    local valueWidth = S.detailValueWidth()
    panel._valueWidth = valueWidth
    for i = 1, 3 do
        local row = {}
        local top = -(DETAIL_PAD + DETAIL_TITLE + (i - 1) * DETAIL_ROW)
        row.source = UI.Label(panel, {
            font = "small", color = "text.low", justify = "RIGHT",
            width = DETAIL_SOURCE_WIDTH,
            point = { "TOPRIGHT", panel, "TOPRIGHT", -8, top - 2 },
        })
        -- Table money: the padded column form ("1g 00s 01c") so the coins line up.
        row.value = UI.MoneyText(panel, {
            mode = "table", width = valueWidth, justify = "RIGHT",
            point = { "TOPRIGHT", panel, "TOPRIGHT",
                -(8 + DETAIL_SOURCE_WIDTH + 8), top },
        })
        row.name = UI.Label(panel, {
            font = "body", color = "text.mid",
            point = { { "TOPLEFT", panel, "TOPLEFT", 8, top },
                { "TOPRIGHT", panel, "TOPRIGHT",
                    -(8 + DETAIL_SOURCE_WIDTH + 8 + valueWidth + 8), top } },
        })
        panel.rows[i] = row
        -- Handles on the panel too, so the derived frame walk reaches them: the
        -- fence follows non-underscore keys and an array under `rows` is one.
        panel["value" .. i] = row.value
        panel["name" .. i] = row.name
        panel["source" .. i] = row.source
    end
    panel._shownRows = 0

    -- What a UI.Stack measures: the title and the rows this paint filled.
    function panel:ContentHeight()
        if type(self.IsShown) == "function" and not self:IsShown() then return 0 end
        return 2 * DETAIL_PAD + DETAIL_TITLE + self._shownRows * DETAIL_ROW
    end
    return panel
end

-- The three regions of one detail row.
local DETAIL_PARTS = { "name", "value", "source" }

local function clearDetail(view)
    local panel = view.detail
    if panel == nil then return end
    -- Through its own setter, for `say`'s reason: a `Clear()` would leave the latch
    -- on the title and skip the same title on the paint after.
    if panel.title then panel.title:SetUntrusted(nil) end
    for i = 1, #panel.rows do
        local row = panel.rows[i]
        -- Cleared, not merely hidden: the price fences' frame walk reads hidden regions'
        -- text too. Hidden as well, since an unfilled row sits outside the measured panel.
        for _, key in ipairs(DETAIL_PARTS) do
            local part = row[key]
            if part ~= nil then
                part:SetUntrusted(nil)
                call(part, "Hide")
            end
        end
    end
    panel._shownRows = 0
    call(panel, "Hide")
end

-- Whether a destroy's margin is value out less value in, the one case where it names
-- no source of its own: the wire does not promise that difference.
function S.marginWorkedOut(action)
    local function copperOf(key)
        local leaf = action[key]
        return type(leaf) == "table" and type(leaf.copper) == "number" and leaf.copper or nil
    end
    local input, output = copperOf("inputValueCopper"), copperOf("outputValueCopper")
    local margin = copperOf("marginCopper")
    return input ~= nil and output ~= nil and margin == output - input
end

--- Paint the detail panel for the selected row. Reads the row's OWN action block
--- through the choke — a second call, deliberately: the block is a fresh per-call
--- copy and the surface holds no route back into the resident plan.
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
        -- A mail with nothing attached and no charge has no money line to show.
        if copper ~= nil and slot < #panel.rows and (row.kind ~= "mail" or copper > 0) then
            slot = slot + 1
            local target = panel.rows[slot]
            local text = FIELD_TEXT[fields[i].label]
            if target.name and text then target.name:SetUntrusted(text()) end
            if target.value then target.value:SetCopper(copper) end
            -- A margin that is the two figures above it subtracted names no source of
            -- its own.
            local workedOut = fields[i].key == "marginCopper" and S.marginWorkedOut(action)
            if target.source then target.source:SetUntrusted((not workedOut) and source or nil) end
            for _, key in ipairs(DETAIL_PARTS) do call(target[key], "Show") end
        end
    end
    -- The source column as wide as its widest attribution in the language and text size
    -- on screen (never under its built width); figures and labels move with it.
    local sourceWidth = DETAIL_SOURCE_WIDTH
    for i = 1, slot do
        local region = panel.rows[i].source
        if region ~= nil then
            sourceWidth = math.max(sourceWidth, math.ceil(UI.TextWidth(region, 0)) + 2)
        end
    end
    sourceWidth = math.min(sourceWidth, 2 * DETAIL_SOURCE_WIDTH)
    -- The figure column follows the money face too (a scale broadcast can widen it).
    local valueWidth = S.detailValueWidth()
    if panel._sourceWidth ~= sourceWidth or panel._valueWidth ~= valueWidth then
        panel._sourceWidth, panel._valueWidth = sourceWidth, valueWidth
        for i = 1, #panel.rows do
            local line = panel.rows[i]
            local top = -(DETAIL_PAD + DETAIL_TITLE + (i - 1) * DETAIL_ROW)
            call(line.source, "SetWidth", sourceWidth)
            call(line.value, "SetWidth", valueWidth)
            call(line.value, "ClearAllPoints")
            call(line.value, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", -(8 + sourceWidth + 8), top)
            call(line.name, "ClearAllPoints")
            call(line.name, "SetPoint", "TOPLEFT", panel, "TOPLEFT", 8, top)
            call(line.name, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT",
                -(8 + sourceWidth + 8 + valueWidth + 8), top)
        end
    end
    panel._shownRows = slot
    call(panel, "Show")
    return true
end

-- ── The inbox pane: building it, and repainting it ──────────────────────────
-- Mail section only. Every call out is feature-detected and contained: MailAdapter.lua
-- may be absent, and a raise would take the whole Mail section with it.

-- The measured money width (UI.MoneyColumnWidth), read where it is used.
local function chargeWidth()
    return UI.MoneyColumnWidth and UI.MoneyColumnWidth() or 116
end

-- The pane's charge row: "You will pay", the figure in table money, and the sentence
-- saying this press is the payment; shown only while the mail being confirmed carries a
-- charge. The sentence starts at the figure's right edge, so the two move together.
local function buildChargeRow(pane, parent)
    local row = UI.Frame(parent, { height = 18 })
    if row == nil then return nil end
    if pane.docked then
        -- The dock's charge line reads as a receipt's last line: the payee named on the
        -- left (`S.chargeWords`; an unnamed charge is how a scam mail gets paid), the
        -- figure at the right, and the payment sentence on two lines under it.
        pane.charge = UI.MoneyText(row, {
            mode = "table", width = chargeWidth(),
            point = { "RIGHT", row, "RIGHT", 0, 0 },
        })
        pane.chargeLabel = UI.Label(row, {
            font = "small", color = "text.mid",
            point = { { "LEFT", row, "LEFT", 0, 0 },
                { "RIGHT", pane.charge or row, pane.charge and "LEFT" or "RIGHT", -8, 0 } },
        })
        pane.pays = UI.TextBlock(parent, { maxLines = 2, font = "small", color = "text.mid" })
        call(pane.pays, "Hide")
        call(row, "Hide")
        return row
    end
    pane.chargeLabel = UI.Label(row, {
        font = "small", color = "text.mid", width = CHARGE_LABEL_WIDTH,
        point = { "LEFT", row, "LEFT", 0, 0 },
    })
    pane.charge = UI.MoneyText(row, {
        mode = "table", width = chargeWidth(),
        point = { "LEFT", row, "LEFT", CHARGE_LABEL_WIDTH + 4, 0 },
    })
    local left = pane.charge ~= nil and { "LEFT", pane.charge, "RIGHT", 8, 0 }
        or { "LEFT", row, "LEFT", CHARGE_LABEL_WIDTH + 4 + chargeWidth() + 8, 0 }
    -- Two lines where the window is too narrow for one: the row grows to hold them
    -- (`pane.chargeSpec`), so the sentence that this press pays is never cut.
    pane.pays = UI.TextBlock(row, {
        maxLines = 2, font = "small", color = "text.mid",
        point = { left, { "RIGHT", row, "RIGHT", 0, 0 } },
    })
    call(row, "Hide")
    return row
end

-- Clear every region the pane can leave a value in: cleared, not hidden, since the price
-- fences' frame walk reads hidden regions too.
local function clearCollectCharge(pane)
    if pane.chargeLabel then pane.chargeLabel:SetUntrusted(nil) end
    if pane.charge then pane.charge:SetUntrusted(nil) end
    if pane.pays then
        pane.pays:Clear()
        -- The dock's sentence is a stack child of its own: hidden, it takes no room.
        if pane.docked then call(pane.pays, "Hide") end
    end
    if pane.chargeSpec then pane.chargeSpec.height = 18 end
    if pane.chargeRow then call(pane.chargeRow, "Hide") end
end

-- The pane's leaving edge: the charge goes, and so does the payment the press was shown
-- for, so the same mail and charge shown again wait to be read again. Not in
-- `clearCollectCharge`, which every paint runs: a repaint is not a new showing.
function S.leaveCollect(pane)
    pane.focus = nil
    pane.runShown = nil
    pane.payKey, pane.payShownAt = nil, nil
    clearCollectCharge(pane)
    S.collectCaption(BBB, pane, nil)
end

-- The pane's result line: a state glyph and the sentence the last press earned, on its
-- own line because the banner is repainted on every inbox update.
local function setCollectResult(pane, tone, sentence)
    local line = pane.result
    if line == nil then return end
    if sentence == nil then
        if line.text then line.text:Clear() end
        if line.glyph then line.glyph:SetState("muted") end
        call(line, "Hide")
        return
    end
    if line.glyph then line.glyph:SetState(tone) end
    if line.text then line.text:SetResolver(function() return sentence end) end
    call(line, "Show")
end

-- What a press on the pane's confirm answered. The adapter's binder hands this the
-- commit's own table: a refusal says the lane's sentence for its word, an accepted
-- take says it is with the mailbox, and the take's own settle is drawn by the repaint
-- the client's inbox update drives.
local function renderCollectResult(self, pane, answer)
    if type(answer) ~= "table" then return false end
    if answer.ok == true then
        -- A press that began a run (every press does) is read off the run's own line
        -- from here on, which follows the mail through every part it has.
        if type(answer.run) == "table" then
            pane.runShown, pane.awaitingTake = true, nil
        else
            pane.awaitingTake = true
        end
        -- A paid mail's identical twin inherits its row id, so the selection would slide
        -- onto a charge the player never chose: the next payment needs its own.
        if answer.codCopper ~= nil then
            pane.focus = nil
            pane.payKey, pane.payShownAt = nil, nil
        end
        setCollectResult(pane, "info", ask(self, "MailCollectOutcomeText", "requested"))
        return true
    end
    local refusal = type(answer.refusal) == "table" and answer.refusal or {}
    local sentence = ask(self, "MailCollectRefusalText", refusal.reason) or refusal.sentence
    -- A stop over a mail that moved shows what moved, on its own line so the coins never
    -- fold away from their figures: the figure read and the one now.
    local moved = refusal.reason == "revalidation_diff" and S.collectMovedText(self, refusal)
        or nil
    if sentence ~= nil and moved ~= nil then sentence = sentence .. "\n" .. moved end
    setCollectResult(pane, "danger", sentence)
    return true
end

-- The difference a collect stop names, from the lane's `{ field, was, now }`: coins for
-- a charge or the gold on the mail, a count for its attachments; nil for anything else.
function S.collectMovedText(self, detail)
    local field = detail.field
    local was, now = tonumber(detail.was), tonumber(detail.now)
    if was == nil or now == nil or was == now then return nil end
    if field == "attachments" then
        return BBB.FormatLabel("LOGISTICS_COLLECT_MOVED_ITEMS",
            "It held %d attachments; it now holds %d.", was, now)
    end
    if field == "mails" then
        return BBB.FormatLabel("LOGISTICS_COLLECT_MOVED_COUNT",
            "Mails to collect: %d when read, %d now.", was, now)
    end
    if field ~= "codCopper" and field ~= "moneyCopper" then return nil end
    local read = ask(self, "FormatMoneyIcons", was) or tostring(was)
    local asked = ask(self, "FormatMoneyIcons", now) or tostring(now)
    if field == "codCopper" then
        return BBB.FormatLabel("LOGISTICS_COLLECT_MOVED_COD",
            "Its charge was %s; it is now %s.", read, asked)
    end
    return BBB.FormatLabel("LOGISTICS_COLLECT_MOVED_MONEY",
        "The gold on it was %s; it is now %s.", read, asked)
end

-- An inbox pane's collect foot: Collect all at the right and the one-mail press beside
-- it, each as wide as its words and never wider than the foot; where the two do not fit
-- on one line, the one-mail press goes under Collect all. Answers whether the foot's
-- height moved.
function S.layoutCollectFoot(pane)
    local row, press, all = pane.row, pane.confirm, pane.all
    if row == nil or press == nil then return false end
    local width = tonumber((call(row, "GetWidth"))) or 0
    if width <= 0 then width = UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end
    local function fitted(button)
        local own = tonumber((call(button, "GetWidth"))) or 0
        if own > width then
            call(button, "SetWidth", width)
            own = width
        end
        call(button, "ClearAllPoints")
        return own
    end
    local own = fitted(press)
    local height = COLLECT_ROW
    if all ~= nil then
        local lead = fitted(all)
        call(all, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, 0)
        if lead + COLLECT_PAD + own <= width then
            call(press, "SetPoint", "TOPRIGHT", all, "TOPLEFT", -COLLECT_PAD, 0)
        else
            call(press, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, -COLLECT_ROW)
            height = 2 * COLLECT_ROW
        end
    else
        call(press, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, 0)
    end
    local spec = pane.footSpec
    if spec == nil or spec.height == height then return false end
    spec.height = height
    call(row, "SetHeight", height)
    return true
end

-- `opts.dock`: the pane as the mailbox's companion dock hosts it (no card or heading, the
-- dock's width, the charge on its own line, the foot flowed by `S.layoutCollectFoot`).
-- The lane, the words and every press are the window pane's own.
local function buildCollect(self, parent, opts)
    local docked = type(opts) == "table" and opts.dock == true
    local pane
    if docked then
        pane = UI.Frame(parent, {
            point = { { "TOPLEFT", parent, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0 } },
        })
    else
        pane = UI.Panel(parent, {})
    end
    if pane == nil then return nil end
    pane.docked = docked
    pane.stack = UI.Stack(pane, {
        gap = docked and "sm" or "xs", padding = docked and 0 or COLLECT_PAD,
        point = { { "TOPLEFT", pane, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 } },
    })
    local host = pane.stack or pane
    -- One repaint per press, of every pane a player can see: the window's and the
    -- dock's are two views of one lane.
    local function repaint()
        if docked then return S.refreshMailDock(self) end
        return self:RefreshMailCollect()
    end
    pane.repaint = repaint

    if not docked then
        pane.heading = UI.Label(host, { font = "head", color = "text.hi" })
        if pane.heading then pane.heading:SetResolver(COLLECT_TEXT.heading) end
        -- The window's Mailbox · Opened · Sent chips (MailHistory.lua's lists), at the
        -- heading's end where the history pane carries its own.
        if pane.heading and type(BBB.MailHistoryChips) == "function" then
            pane.kinds = BBB.MailHistoryChips(host, {
                selected = "mailbox", height = S.MAIL_HEAD_HEIGHT,
                point = { "RIGHT", pane.heading, "RIGHT", 0, 0 },
                onSelect = function(id) self:SelectMailList(id) end,
            })
        end
    end

    -- The head line ("100 mails · 2,345g waiting") and, over the client's cap, how many
    -- more wait and how they arrive.
    pane.headLine = UI.TextBlock(host, { maxLines = 1, font = "body", color = "text.hi" })
    pane.overCap = UI.TextBlock(host, { maxLines = docked and 3 or 2, font = "small",
        color = "text.mid" })

    -- The cost sentence, always in the tree: one press takes one whole mail, which a
    -- player must know before the first press. The adapter's own sentence.
    pane.cost = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    if pane.cost then
        pane.cost:SetResolver(function() return ask(self, "MailCollectCostText") end)
    end

    -- The dock lists the inbox only: its pointer at the task list's mails to send, which
    -- the window's Mail section lists and works.
    if docked then
        pane.taskLine = UI.TextBlock(host, { maxLines = 2, font = "small", color = "text.mid" })
    end

    -- The lane's own state (the refusal a prepare answered, why the press has no mail). The
    -- dock is about half the window's width, so a sentence two lines there needs three.
    pane.banner = UI.TextBlock(host, { maxLines = docked and 3 or 2, font = "body",
        color = "text.mid" })

    -- The last press's own answer, glyph first: never hue alone. Measured by the stack,
    -- so a stop that names what moved wraps rather than losing the figures; one line
    -- sits centred in the glyph's row.
    pane.result = UI.Frame(host, { height = 16 })
    if pane.result then
        pane.result.glyph = UI.Badge(pane.result, { width = 16, state = "muted",
            point = { "TOPLEFT", pane.result, "TOPLEFT", 0, 0 } })
        pane.result.text = UI.TextBlock(pane.result, {
            maxLines = 3, font = "small", color = "text.hi",
            point = { { "LEFT", pane.result, "LEFT", 18, 0 },
                { "RIGHT", pane.result, "RIGHT", 0, 0 } },
        })
        function pane.result.SetTextWidth(frame, width)
            local text = frame.text
            if text == nil or tonumber(width) == nil then return false end
            return text:SetTextWidth(width - 18)
        end
        function pane.result.ContentHeight(frame)
            local text = frame.text
            local h = text ~= nil and text:ContentHeight() or 0
            return h > 16 and h or 16
        end
        call(pane.result, "Hide")
    end

    -- The pane's stack fills with this list and hands it its size.
    pane.list = UI.List(host, {
        height = INBOX_LIST_MIN,
        -- An empty mailbox says why inside the list's body (shut, empty, still being
        -- read, out of reach), from `pane.inboxState` set by `RefreshMailCollect`.
        emptyState = {
            titleResolver = function()
                local word = pane.inboxState
                if word == "shut" then return COLLECT_TEXT.shutTitle() end
                if word == "empty" then return COLLECT_TEXT.emptyTitle() end
                if word == "reading" then return COLLECT_TEXT.readingTitle() end
                return nil
            end,
            becauseResolver = function()
                local word = pane.inboxState
                if word == "shut" then return COLLECT_TEXT.shut() end
                if word == "empty" then return COLLECT_TEXT.emptyNext() end
                if word == "unsupported" then return COLLECT_TEXT.unsupported() end
                return nil
            end,
        },
        onSelectionChanged = function(list)
            if pane.mirroring then return end
            local ordinal
            if type(list) == "table" and type(list.Selection) == "function" then
                local ok, ids = pcall(list.Selection, list)
                if ok and type(ids) == "table" then ordinal = ids[1] end
            end
            local row = ordinal ~= nil and pane.provider
                and pane.provider:RowAtOrdinal(ordinal) or nil
            -- SELECTION IS A FOCUS, NEVER AN ARM. Clicking a row in a list is not a
            -- confirmation of anything, and a COD row that armed itself on a click
            -- would put a charge one press away from a player who was only reading.
            local focus = row and row.id or nil
            if focus == pane.focus then return end
            pane.focus = focus
            repaint()
        end,
    })
    pane.provider = makeCollectProvider(docked and S.COLLECT_DOCK_COLUMNS or nil)

    pane.chargeRow = buildChargeRow(pane, host)

    -- The collect row: the one press, at the right (`S.layoutCollectFoot`).
    local footHeight = COLLECT_ROW
    local row = UI.Frame(host, { height = footHeight })
    pane.row = row

    -- The one-mail press, with no OnClick of its own: `BBB:MailCollectBindCommit` sets it,
    -- re-bound on every repaint against the record `MailCollectPrepare` froze, so a press
    -- acts only on the facts on screen. It takes the next free mail, or the selected one;
    -- a selected mail with a charge makes it the payment. Nothing is queued first, and
    -- each press takes one mail: no timer or event takes the next.
    pane.confirm = UI.Button(row or pane, {
        kind = "secondary", width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        height = COLLECT_ROW - 2,
        key = "LOGISTICS_COLLECT_NEXT", fallback = "Collect next",
        point = { "RIGHT", row or pane, "RIGHT", 0, 0 },
    })
    -- Collect all, the leading press: `BBB:MailCollectRunBindCommit` sets its click over
    -- the mails the paint counted, and while its run goes it is the run's Stop.
    pane.all = UI.Button(row or pane, {
        kind = "primary", width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        height = COLLECT_ROW - 2,
        key = "LOGISTICS_COLLECT_ALL", fallback = "Collect all",
        point = { "RIGHT", row or pane, "RIGHT", 0, 0 },
    })
    if pane.all ~= nil and type(UI.AttachTooltip) == "function" then
        UI.AttachTooltip(pane.all, {
            captionFn = function() return pane.all:GetText() end,
            bodyFn = function() return S.collectAllTip(pane) end,
            reasonFn = function() return pane.all:Reason() end,
        })
    end

    if pane.stack then
        if pane.heading then
            pane.stack:Add(pane.heading, { height = pane.kinds and S.MAIL_HEAD_HEIGHT or 18 })
        end
        pane.stack:Add(pane.headLine, { measure = true })
        pane.stack:Add(pane.overCap, { measure = true })
        pane.stack:Add(pane.cost, { measure = true })
        if pane.taskLine then pane.stack:Add(pane.taskLine, { measure = true }) end
        pane.stack:Add(pane.banner, { measure = true })
        pane.stack:Add(pane.result, { measure = true })
        pane.stack:Add(pane.list, { fill = true,
            min = docked and (22 + 2 * 20) or INBOX_LIST_MIN })
        pane.chargeSpec = { height = 18 }
        pane.stack:Add(pane.chargeRow, pane.chargeSpec)
        if docked and pane.pays then pane.stack:Add(pane.pays, { measure = true }) end
        -- The foot's height is its own to state (`S.layoutCollectFoot`): the stack
        -- reads this table again on every reflow.
        pane.footSpec = { height = footHeight }
        pane.stack:Add(row, pane.footSpec)
    end
    if docked then
        S.layoutCollectFoot(pane)
        -- The presses are as wide as their words, so a new text size moves them.
        function pane.OnThemeChanged(frame, kind)
            if kind ~= nil and kind ~= "scale" then return end
            if S.layoutCollectFoot(frame) and frame.stack then frame.stack:Reflow() end
        end
        if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(pane) end
    end

    -- What the pane needs besides its list, for the section's split.
    function pane.FixedHeight(frame)
        local h, parts = 2 * COLLECT_PAD, 0
        for _, part in ipairs({ frame.heading, frame.headLine, frame.overCap, frame.cost,
            frame.banner, frame.result, frame.chargeRow, frame.row }) do
            if part ~= nil and call(part, "IsShown") ~= false then
                local height = 0
                if part == frame.heading then height = frame.kinds and S.MAIL_HEAD_HEIGHT or 18
                elseif part == frame.result then height = 16
                elseif part == frame.chargeRow then
                    height = frame.chargeSpec and frame.chargeSpec.height or 18
                elseif part == frame.row then
                    height = frame.footSpec and frame.footSpec.height or COLLECT_ROW
                elseif type(part.ContentHeight) == "function" then height = part:ContentHeight()
                end
                if height > 0 then
                    h = h + height
                    parts = parts + 1
                end
            end
        end
        return h + parts * 2
    end
    return pane
end

-- ── The SEND lane's try-again press ─────────────────────────────────────────
-- MailAdapter.lua persists `guided_manual` per flavor after a client refuses `SendMail`;
-- this is the only way back up. Not `UI.TryMechanismRow`, whose registry mechanism stays
-- `insecure-call` for mail (attaching and sending are different protection classes), and
-- not a confirmation: it records which call the next send may make, and that send is its
-- own confirmed press. Off the bar when there is nothing to retry.
local function paintSendRetry(self)
    local view = views.mail
    local press = view and view.sendRetry or nil
    if press == nil then return false end
    -- The ADAPTER's single answer to "is there anything to retry", never a
    -- condition spelled again here: it is false on a fresh client and false on a
    -- latched one, where the addon cannot read the attachments at all.
    local offered = ask(self, "MailSendTryAgainOffered") == true
    local bar = view.bar
    -- Mark as done holds the secondary over the hand-only row it closes; a send retry is
    -- about the rows a press sends, and comes back with them.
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

-- Is this frame on the player's screen: shown, with every ancestor shown.
local function onScreen(frame)
    if type(frame) ~= "table" then return false end
    if type(frame.IsVisible) == "function" then
        local ok, visible = pcall(frame.IsVisible, frame)
        if ok then return visible and true or false end
    end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- The words beside a charge: "You will pay", and in the dock, whose list has no room
-- for the From column, who is paid. The sender is the client's own string for the
-- mail, cut and stripped of escapes here and drawn sanitized by the label.
function S.chargeWords(pane, confirm)
    if pane.docked and type(confirm) == "table" and type(confirm.sender) == "string"
        and type(BBB.SafeEcho) == "function" then
        local sender = BBB.SafeEcho(confirm.sender, 64)
        if type(sender) == "string" and sender:find("%S") then
            return BBB.FormatLabel("LOGISTICS_COLLECT_CHARGE_TO", "You will pay %s", sender)
        end
    end
    return COLLECT_TEXT.charge()
end

-- The client's frame clock, or nil where it will not say.
function S.frameNow()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if not ok or type(value) ~= "number" then return nil end
    return value
end

-- The collect press's caption, as wide as its words: over a mail with a charge the
-- payment it makes ("Pay 1g 25s and collect"); over a free mail which of the free ones it
-- takes ("Collect next · 1 of 96"); else "Collect next".
function S.collectCaption(self, pane, cod, position, count)
    local press = pane.confirm
    if press == nil then return end
    if cod == nil and position == nil then
        if pane.counted then
            pane.counted = nil
            press:SetKey("LOGISTICS_COLLECT_NEXT", "Collect next")
            call(press, "SetWidth", UI.ACTION_BAR_PRIMARY_WIDTH or 150)
        end
        return
    end
    pane.counted = true
    if cod ~= nil then
        press:SetWords(function()
            local ok, money = pcall(self.FormatMoneyIcons, self, cod)
            return BBB.FormatLabel("LOGISTICS_COLLECT_PAY_NEXT", "Pay %s and collect",
                ok and money or "")
        end)
    else
        press:SetWords(function() return COLLECT_TEXT.nextOf(position, count) end)
    end
    call(press, "SetWidth", math.max(UI.ACTION_BAR_PRIMARY_WIDTH or 150, press:FitWidth()))
end

-- ONE reading of the collection lane, shared by every pane a repaint paints: the
-- window's pane and the mailbox dock's are two views of one lane, and each walk of
-- the inbox is up to a hundred header reads.
function S.collectReading(self)
    local rows = ask(self, "MailCollectRows")
    local capable = type(rows) == "table"
    return { rows = capable and rows or {}, state = ask(self, "MailCollectState"),
        capable = capable }
end

-- The mail the collect press takes: the selected one, a charge included; else the first
-- free mail in the order the list shows (never one with a charge, which only its own
-- selection reaches). `position` is its place among the free mails with something to hand
-- over, `count` how many there are, and `cod` whether any mail with a charge is listed.
-- With the bags full (`full`) a mail carrying items waits for room: the press takes the
-- gold-only mails, counted among themselves, and `needsRoom` marks a pick that still
-- carries items, so the pane holds it rather than offering a click that can only refuse.
function S.collectTarget(pane, rows, full)
    local provider = pane.provider
    local order = provider ~= nil and provider.index or nil
    if type(order) ~= "table" or #order ~= #rows then
        order = {}
        for i = 1, #rows do order[i] = i end
    end
    local function items(row) return (tonumber(row.attachments) or 0) > 0 end
    local function free(row)
        return not row.cod and ((tonumber(row.moneyCopper) or 0) > 0 or items(row))
    end
    -- Only where some gold-only mail is left: else every free mail counts, and the first
    -- one is held under the bags' own sentence.
    local roomOnly = false
    if full then
        for _, row in ipairs(rows) do
            if free(row) and not items(row) then roomOnly = true break end
        end
    end
    local out = { count = 0, cod = false }
    local first, focused = nil, nil
    for _, ordinal in ipairs(order) do
        local row = rows[ordinal]
        if row ~= nil then
            if row.cod then
                out.cod = true
                if row.id == pane.focus then focused = { id = row.id, items = items(row) } end
            elseif free(row) then
                local counted = not (roomOnly and items(row))
                if counted then out.count = out.count + 1 end
                local position = counted and out.count or nil
                if first == nil and counted then
                    first = { id = row.id, position = position, items = items(row) }
                end
                if row.id == pane.focus then
                    focused = { id = row.id, position = position, items = items(row) }
                end
            end
        end
    end
    local pick = focused or first
    if pick ~= nil then
        out.id, out.position = pick.id, pick.position
        out.needsRoom = full == true and pick.items == true
    end
    return out
end

-- The pane's head line over a listed inbox, its figure the money the mails carry (a
-- charge on delivery is a payment, not money waiting), and the line under it while the
-- character has more mail than the client lists. Through a resolver: the coins are
-- texture markup the untrusted sink would refuse.
function S.paintCollectHead(self, pane, rows)
    local line = pane.headLine
    if line ~= nil then
        if #rows > 0 then
            local count, copper = #rows, 0
            for _, row in ipairs(rows) do copper = copper + (tonumber(row.moneyCopper) or 0) end
            line:SetResolver(function()
                local money = copper > 0 and ask(self, "FormatMoneyIcons", copper) or nil
                return COLLECT_TEXT.head(count, money)
            end)
        else
            line:Clear()
        end
        showIfSaid(line)
    end
    local total = #rows > 0 and ask(self, "MailInboxTotal") or nil
    local more = type(total) == "number" and total - #rows or 0
    say(pane.overCap, more > 0 and COLLECT_TEXT.overCap(more) or nil)
end

-- A collect press greyed by a switch: the website's pause in the Mail banner's own
-- sentence, the addon's own switch in the shared reason.
function S.collectOffReason(button, offReason)
    if offReason == "RELEASE_OFF" then
        return button:SetReason("LOGISTICS_PAUSED_MAIL",
            "Collecting and sending mail is paused for now. Use the mailbox's own window meanwhile.")
    end
    return button:SetReason(offReason)
end

-- The Collect all press's hover: what it does and what it leaves, or, while its run
-- goes, what its Stop does.
function S.collectAllTip(pane)
    if pane.allRunning then
        return label("LOGISTICS_COLLECT_STOP_TIP",
            "The mail already asked for still arrives; nothing after it is taken.")
    end
    local lines = { label("LOGISTICS_COLLECT_ALL_TIP", "Takes every mail with no charge, one after"
        .. " another, each once the mailbox has handed over the one before. It stops on any"
        .. " change and says why.") }
    local plan = pane.allPlan
    if plan ~= nil and plan.cod > 0 then
        lines[#lines + 1] = BBB.FormatLabel("LOGISTICS_COLLECT_ALL_SKIPS_COD",
            "Leaves %d with a charge on delivery; select one to pay for it.", plan.cod)
    end
    if plan ~= nil and plan.room > 0 then
        lines[#lines + 1] = BBB.FormatLabel("LOGISTICS_COLLECT_ALL_SKIPS_ROOM",
            "Leaves %d with items until your bags have room.", plan.room)
    end
    if plan ~= nil and (plan.gm or 0) > 0 then
        lines[#lines + 1] = BBB.FormatLabel("LOGISTICS_COLLECT_ALL_SKIPS_GM",
            "Leaves %d from a Game Master; open them yourself.", plan.gm)
    end
    if plan ~= nil and (plan.refused or 0) > 0 then
        lines[#lines + 1] = BBB.FormatLabel("LOGISTICS_COLLECT_ALL_SKIPS_REFUSED",
            "Leaves %d the game refused this visit; open them yourself.", plan.refused)
    end
    return table.concat(lines, "\n")
end

-- Paint the Collect all press: the run's Stop while one goes, else the count it takes,
-- bound to exactly the mails counted, or greyed with why. `offReason` greys it under a
-- switch.
function S.paintCollectAll(self, pane, reading, offReason)
    local press = pane.all
    if press == nil then return end
    local rows, state = reading.rows, reading.state
    local run = ask(self, "MailCollectRunState")
    local live = type(run) == "table" and (run.status == "running" or run.status == "stopping")
    pane.allRunning = live
    local openAll = ask(self, "MailOpenAllState")
    if not live and type(openAll) == "table" and openAll.active then
        -- The game's own Open All is taking: two walkers on one inbox would take the same
        -- letter, so the press waits for it and says so.
        pane.allPlan, pane.roomHeld = nil, nil
        call(press, "SetScript", "OnClick", nil)
        press:SetKey("LOGISTICS_COLLECT_ALL", "Collect all")
        call(press, "SetWidth", math.max(UI.ACTION_BAR_PRIMARY_WIDTH or 150, press:FitWidth()))
        return press:SetReason("LOGISTICS_COLLECT_OPEN_ALL_RUNNING",
            "The game's own Open All is running; this press waits for it.")
    end
    if live then
        pane.allPlan, pane.roomHeld = nil, nil
        press:SetWords(function() return label("LOGISTICS_COLLECT_RUN_STOP", "Stop") end)
        call(press, "SetScript", "OnClick", function()
            -- The Stop takes the press's place under the cursor inside the press's own
            -- click: the second click of a double-click is not a Stop.
            local at = type(_G.GetTime) == "function" and _G.GetTime() or nil
            if at ~= nil and pane.runStartedAt ~= nil
                and at - pane.runStartedAt < (UI.CONFIRM_SETTLE_SECONDS or 0.4) then
                return
            end
            ask(self, "MailCollectRunStop")
            pane.repaint()
        end)
        if run.status == "stopping" then
            press:SetReason("LOGISTICS_COLLECT_STOP_TIP",
                "The mail already asked for still arrives; nothing after it is taken.")
        else
            press:SetReason(nil)
        end
        call(press, "SetWidth", math.max(UI.ACTION_BAR_PRIMARY_WIDTH or 150, press:FitWidth()))
        return
    end
    call(press, "SetScript", "OnClick", nil)
    -- What the press takes, by the adapter's own rule, over the rows this paint read.
    local full = type(state) == "table" and state.bagsFull == true
    local plan = reading.capable and ask(self, "MailCollectRunPlan", rows, full) or nil
    if type(plan) ~= "table" then plan = { ids = {}, cod = 0, room = 0 } end
    pane.allPlan = plan
    -- Bags that gain room free the mails held back for it: the dock looks again then.
    pane.roomHeld = plan.room > 0
    local count = #plan.ids
    if count > 0 then
        press:SetWords(function()
            return BBB.FormatLabel("LOGISTICS_COLLECT_ALL_OF", "Collect all · %d", count)
        end)
    else
        press:SetKey("LOGISTICS_COLLECT_ALL", "Collect all")
    end
    call(press, "SetWidth", math.max(UI.ACTION_BAR_PRIMARY_WIDTH or 150, press:FitWidth()))
    if offReason ~= nil then return S.collectOffReason(press, offReason) end
    if type(state) == "table" and (state.inFlight == true or state.commandPending == true) then
        return press:SetReason("LOGISTICS_COLLECT_TAKING_WHY",
            "The mailbox is still answering the last press; press again once it has.")
    end
    if count == 0 then
        if plan.room == 0 and plan.cod > 0 then
            return press:SetReason("LOGISTICS_COLLECT_ONLY_COD",
                "Only mail with a charge is left. Select one to pay for it and collect it.")
        elseif plan.room == 0 and ((plan.gm or 0) + (plan.refused or 0)) > 0 then
            return press:SetReason("LOGISTICS_COLLECT_ONLY_BY_HAND",
                "Only mail to open yourself is left: from a Game Master, or refused by the"
                    .. " game this visit.")
        elseif plan.room == 0 and #rows > 0 then
            return press:SetReason("LOGISTICS_COLLECT_NOTHING_LEFT",
                "Nothing is left to collect: the mail here carries no gold or items.")
        end
        return press:SetReason("LOGISTICS_COLLECT_HELD_WHY",
            "Nothing can be collected right now; the line above says why.")
    end
    local bound = ask(self, "MailCollectRunBindCommit", press, {
        ids = plan.ids,
        -- A run can move on an event this file does not hear (its take's gold landing).
        onStep = function() S.collectRunMoved() end,
        onEnd = function() S.collectRunMoved() end,
        onResult = function(answer)
            -- The lane's own press takes the line back from a finished Open All, whatever
            -- it answers: a refusal must not be painted over by that run's count.
            ask(self, "MailOpenAllForget")
            if type(answer) == "table" and type(answer.run) == "table" then
                pane.runShown, pane.awaitingTake = true, nil
                pane.runStartedAt = type(_G.GetTime) == "function" and _G.GetTime() or nil
            else
                pane.runShown = nil
                renderCollectResult(self, pane, answer)
            end
            pane.repaint()
        end,
    }) == true
    if bound then return press:SetReason(nil) end
    return press:SetReason("LOGISTICS_COLLECT_HELD_WHY",
        "Nothing can be collected right now; the line above says why.")
end

-- The stops nothing failed in: the player's own, the mailbox never answering, the cap,
-- the game's own confirmation lapsing.
local CALM_STOPS = {
    player_stopped = true, no_answer = true, confirm_lapsed = true,
    row_cap = true, unknown = true,
}

-- The result line over a one-mail press's run: the mail is one, so the line says what
-- the press says (collecting, collected, or why it stopped) rather than counting it.
function S.paintSingleRunLine(self, pane, state, run)
    if run.status == "running" or run.status == "stopping" then
        if type(state) == "table" and state.held == true then
            setCollectResult(pane, "info", ask(self, "MailCollectConfirmText"))
        else
            setCollectResult(pane, "info", ask(self, "MailCollectOutcomeText", "requested"))
        end
    elseif run.status == "done" then
        setCollectResult(pane, "ok", ask(self, "MailCollectOutcomeText", "taken"))
    else
        local said = run.sentence or ""
        local moved = run.reason == "revalidation_diff" and type(run.diff) == "table"
            and S.collectMovedText(self, run.diff) or nil
        if moved ~= nil then said = said .. "\n" .. moved end
        setCollectResult(pane, CALM_STOPS[run.reason] and "warn" or "danger", said)
    end
    return true
end

-- The result line over a Collect all run the pane's own press began: its progress while
-- it goes and once done, and where and why it stopped. Answers whether it painted.
function S.paintRunLine(self, pane, state)
    local run = ask(self, "MailCollectRunState")
    if type(run) ~= "table" then return false end
    if run.single then return S.paintSingleRunLine(self, pane, state, run) end
    local taken, planned = run.taken or 0, run.planned or 0
    if run.status == "running" or run.status == "stopping" then
        if type(state) == "table" and state.held == true then
            setCollectResult(pane, "info", ask(self, "MailCollectConfirmText"))
        else
            setCollectResult(pane, "info", BBB.FormatLabel("LOGISTICS_COLLECT_PROGRESS",
                "Collected %d of %d", taken, planned))
        end
    elseif run.status == "done" then
        setCollectResult(pane, "ok", BBB.FormatLabel("LOGISTICS_COLLECT_PROGRESS",
            "Collected %d of %d", taken, planned))
    else
        local said = BBB.FormatLabel("LOGISTICS_COLLECT_RUN_STOPPED", "Stopped at %d of %d: %s",
            taken, planned, run.sentence or "")
        local moved = run.reason == "revalidation_diff" and type(run.diff) == "table"
            and S.collectMovedText(self, run.diff) or nil
        if moved ~= nil then said = said .. "\n" .. moved end
        setCollectResult(pane, CALM_STOPS[run.reason] and "warn" or "danger", said)
    end
    return true
end

-- Whether the client's own mail window is on screen: the one reading of "at a mailbox"
-- this file makes, for the inbox list's state and for which list the Mail tab opens on.
local function mailboxOpen()
    local frame = _G.MailFrame
    if type(frame) ~= "table" or type(frame.IsShown) ~= "function" then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and true or false
end

-- Paint ONE inbox pane from `reading`. The pane's own focus, result line and charge
-- are its own; the lane is one, so two panes on screen show one inbox.
function S.paintCollect(self, pane, reading)
    local rows, state, capable = reading.rows, reading.state, reading.capable
    -- The dock's pointer at the task list's mails, on every path that paints the dock.
    if pane.taskLine ~= nil then say(pane.taskLine, S.dockTasksText(self, "mail")) end

    -- The focus survives only while its row does: a mail that was taken, returned or
    -- renumbered away is not a row this pane can act on.
    if pane.focus ~= nil then
        local held = nil
        for _, row in ipairs(rows) do
            if row.id == pane.focus then held = row break end
        end
        if held == nil then pane.focus = nil end
    end

    -- What the inbox list says when it lists nothing: the lane's `idle` covers both "shut"
    -- and "open and empty", which the client's own frame tells apart. Set before the list
    -- is handed its rows, since that paints its state.
    local inboxState = nil
    if not capable then
        inboxState = "unsupported"
    elseif #rows == 0 then
        local open = mailboxOpen()
        local idle = type(state) ~= "table" or state.state == "idle"
        if open and S.mailVisit == false then
            -- The mailbox has not answered yet: between MAIL_SHOW and the first
            -- MAIL_INBOX_UPDATE a full mailbox reads empty, so the list says it is reading.
            inboxState = "reading"
        else
            inboxState = (idle and not open) and "shut" or "empty"
        end
    end
    pane.inboxState = inboxState

    if pane.provider and pane.list then
        pane.provider:Fill(rows)
        pane.list:SetProvider(pane.provider)
        -- An empty mailbox is a designed state (UI.List centres it and hides the heads);
        -- the pane itself stays. The highlight follows the focus.
        local _, ordinal = pane.provider:RowFor(pane.focus)
        local current = type(pane.list.Selection) == "function" and pane.list:Selection() or {}
        if current[1] ~= ordinal then
            pane.mirroring = true
            pane.list:SetSelection(ordinal and { ordinal } or {})
            pane.mirroring = nil
        end
    end

    -- The confirmation's own facts, resolved BEFORE the banner: a refusal from the
    -- lane is the most specific thing this pane can say, so it outranks every state
    -- sentence below it. The press's mail is the selected one, else the first free mail
    -- in the order the list shows; selecting is never an arm, and the press puts its own
    -- mail into the lane only when it is pressed.
    local target = S.collectTarget(pane, rows, type(state) == "table" and state.bagsFull == true)
    local prepared, refusal = nil, nil
    -- A switched-off lane is said in the switch's own sentence below, never the refusal
    -- a prepare would answer for it.
    local off = type(state) == "table" and state.switchedOff == true
    if capable and target.id ~= nil and not off then
        -- A mail with items and no room for them is the take's own refusal, said before
        -- any click rather than after one; the press stays the player's once room frees.
        if target.needsRoom then
            refusal = "inventory_full"
        else
            prepared, refusal = ask(self, "MailCollectPrepare", target.id)
        end
    end
    -- The lane's OWN sentence for its own word, never the word itself: a surface
    -- that rendered `take_stalled` is a surface nobody proof-read. A token outside
    -- the closed set resolves to nil and the banner falls back to its state line.
    local refusalText = nil
    -- A take with the server is the pane's wait, not a refusal: the result line says it is
    -- collecting, and the press waits under its own caption until the mailbox answers.
    local taking = prepared == nil and refusal == "take_in_flight"
    if prepared == nil and refusal ~= nil and not taking then
        refusalText = ask(self, "MailCollectRefusalText", refusal)
    end
    -- A switched-off lane greys every press that would arm or take with the switch's
    -- own reason rather than answering a click with nothing. In the window the
    -- section's banner already says it; the mailbox dock has only this pane to say it.
    -- The website's pause is said in the Mail banner's own sentence everywhere.
    local offReason = nil
    if capable and type(state) == "table" and state.switchedOff == true then
        local paused = ask(self, "ActionFamilyReleaseOff", "mail") == true
        offReason = paused and "RELEASE_OFF" or "ADAPTER_OFF"
        if pane.docked then
            refusalText = refusalText or (paused and S.releaseOffText(self, "mail"))
                or ask(self, "MailCollectRefusalText", "adapter_disabled")
        end
    end

    -- Why the press has no mail to take, said where it can be read rather than on the
    -- press's hover alone.
    local noTarget = nil
    if capable and #rows > 0 and target.id == nil then
        noTarget = target.cod and COLLECT_TEXT.onlyCod or COLLECT_TEXT.nothingLeft
    end
    if pane.banner then
        -- A mailbox with nothing listed says so in its list, once. An update the running
        -- client has not fully loaded outranks every state sentence: the lane under this
        -- pane is then half the release, and only a restart mends it.
        local awaiting = type(BBB.UpdateAwaitingRestart) == "function"
            and BBB.UpdateAwaitingRestart() or nil
        local rest = refusalText or (noTarget and noTarget()) or nil
        if awaiting ~= nil then
            local notice = BBB.FormatLabel("UPDATE_RESTART_NEEDED", "Updated to %s while "
                .. "World of Warcraft was running. Restart the game to finish the update; "
                .. "/reload is not enough.", awaiting)
            say(pane.banner, rest ~= nil and (notice .. "\n" .. rest) or notice)
        else
            say(pane.banner, rest)
        end
    end
    -- The collect row stands only over mail it can act on; away from the mailbox its
    -- presses would only be grey. The pane itself never hides.
    if pane.row ~= nil then call(pane.row, (capable and #rows > 0) and "Show" or "Hide") end
    S.paintCollectHead(self, pane, capable and rows or {})
    -- The cost sentence is the adapter's, re-resolved on every paint; it is only ever
    -- missing where the lane itself is.
    if pane.cost then
        pane.cost:Refresh()
        showIfSaid(pane.cost)
    end

    -- The confirmation and the one figure this lane renders. The charge is cleared first,
    -- so a previous mail's figure never stands under a new one.
    clearCollectCharge(pane)
    if pane.confirm then
        local confirm = type(prepared) == "table" and prepared.confirm or nil
        local cod = type(confirm) == "table" and tonumber(confirm.codCopper) or nil
        if cod ~= nil and cod <= 0 then cod = nil end
        -- A press that pays acts only once it has stood on screen as a payment for THIS
        -- mail and charge (UI.CONFIRM_SETTLE_SECONDS); no timer acts in its place.
        local mailId = type(prepared) == "table" and type(prepared.entry) == "table"
            and prepared.entry.id or nil
        local payKey = cod ~= nil and (tostring(mailId) .. ":" .. cod) or nil
        if payKey ~= pane.payKey then
            pane.payKey, pane.payShownAt = payKey, payKey and S.frameNow() or nil
        end
        local openAll = ask(self, "MailOpenAllState")
        if type(openAll) == "table" and openAll.active then
            -- The game's own Open All is taking: the one-mail press waits for it too, with no
            -- click of its own left standing from an earlier paint.
            call(pane.confirm, "SetScript", "OnClick", nil)
            S.collectCaption(self, pane, nil, target.position, target.count)
            pane.confirm:SetReason("LOGISTICS_COLLECT_OPEN_ALL_RUNNING",
                "The game's own Open All is running; this press waits for it.")
        elseif type(prepared) == "table"
            and ask(self, "MailCollectBindCommit", pane.confirm, {
                prepared = prepared,
                held = function()
                    local shown, now = pane.payShownAt, S.frameNow()
                    return shown ~= nil and now ~= nil
                        and (now - shown) < (UI.CONFIRM_SETTLE_SECONDS or 0.4)
                end,
                onResult = function(answer)
                    ask(self, "MailOpenAllForget")
                    pane.runShown = nil
                    renderCollectResult(self, pane, answer)
                    pane.repaint()
                end,
                -- The press's run can settle on an event this file does not hear.
                onStep = function() S.collectRunMoved() end,
                onEnd = function() S.collectRunMoved() end,
            }) == true then
            pane.confirm:SetReason(nil)
            S.collectCaption(self, pane, cod, target.position, target.count)
            if cod ~= nil then
                if pane.chargeLabel then
                    pane.chargeLabel:SetUntrusted(S.chargeWords(pane, confirm))
                end
                if pane.charge then
                    call(pane.charge, "SetWidth", chargeWidth())
                    pane.charge:SetCopper(cod)
                end
                if pane.pays then
                    pane.pays:SetResolver(function() return ask(self, "MailCollectPaysText") end)
                    call(pane.pays, "Show")
                end
                call(pane.chargeRow, "Show")
                -- Room for the sentence's second line, which a narrow window needs; its
                -- wrap is not known until the row is laid out.
                if not pane.docked and pane.chargeSpec then pane.chargeSpec.height = 30 end
            end
        elseif offReason ~= nil then
            S.collectCaption(self, pane, nil)
            S.collectOffReason(pane.confirm, offReason)
        elseif taking then
            pane.counted = true
            pane.confirm:SetWords(function()
                return label("LOGISTICS_COLLECT_TAKING", "Collecting…")
            end)
            call(pane.confirm, "SetWidth",
                math.max(UI.ACTION_BAR_PRIMARY_WIDTH or 150, pane.confirm:FitWidth()))
            pane.confirm:SetReason("LOGISTICS_COLLECT_TAKING_WHY",
                "The mailbox is still answering the last press; press again once it has.")
        elseif noTarget ~= nil then
            S.collectCaption(self, pane, nil)
            if target.cod then
                pane.confirm:SetReason("LOGISTICS_COLLECT_ONLY_COD",
                    "Only mail with a charge is left. Select one to pay for it and collect it.")
            else
                pane.confirm:SetReason("LOGISTICS_COLLECT_NOTHING_LEFT",
                    "Nothing is left to collect: the mail here carries no gold or items.")
            end
        else
            -- The banner above carries the lane's own refusal sentence; the press says
            -- only that it waits on it.
            S.collectCaption(self, pane, nil, target.position, target.count)
            pane.confirm:SetReason("LOGISTICS_COLLECT_HELD_WHY",
                "Nothing can be collected right now; the line above says why.")
        end
    end

    S.paintCollectAll(self, pane, reading, offReason)

    -- A take the last press put with the mailbox, settled now: the lane's own
    -- outcome sentence replaces "collecting" on the pane's result line. One the game's
    -- take-money dialog holds is waiting on the player, and the line points there. A
    -- Collect all run this pane began says its own progress instead.
    -- A run the pane did not see begin (the dock shut and reopened mid-run) is painted
    -- from the lane's own record of it.
    local run = ask(self, "MailCollectRunState")
    if type(run) == "table" and (run.status == "running" or run.status == "stopping") then
        pane.runShown = true
    end
    local openAll = ask(self, "MailOpenAllState")
    if type(openAll) == "table" and pane.openAllSeen ~= openAll.id then
        -- Blizzard's own Open All began: its count takes the line from any earlier press.
        pane.openAllSeen = openAll.id
        pane.runShown, pane.awaitingTake = nil, nil
    end
    if pane.runShown and S.paintRunLine(self, pane, state) then
        pane.awaitingTake = nil
    elseif type(openAll) == "table" then
        -- Blizzard's own Open All, running or finished this visit: its count.
        S.paintOpenAllLine(pane, openAll)
    elseif pane.awaitingTake and type(state) == "table" and state.held == true then
        setCollectResult(pane, "info", ask(self, "MailCollectConfirmText"))
    elseif pane.awaitingTake and type(state) == "table" and state.inFlight ~= true
        and state.commandPending ~= true then
        pane.awaitingTake = nil
        local outcome = state.outcome
        local tone = (outcome == "taken" and "ok") or (outcome == "unknown" and "warn")
            or "danger"
        local because = ask(self, "MailCollectOutcomeText", outcome)
        if outcome == "failed" and state.lastRefusal ~= nil then
            because = ask(self, "MailCollectRefusalText", state.lastRefusal) or because
        end
        setCollectResult(pane, tone, because)
    end
    S.layoutCollectFoot(pane)
    return true
end

--- Repaint the Mail section's inbox pane from the lane as it reads RIGHT NOW, and
--- the mailbox dock's with it while that is on screen. Safe on any build: a section
--- never opened has no pane, and with no dock on screen either this answers false; a
--- build with no `MailAdapter.lua` paints the unsupported state and offers no control.
function BBB:RefreshMailCollect()
    local view = views.mail
    -- The SEND lane's press repaints with the section, ahead of the inbox pane's
    -- own early return: the two lanes share the Mail section but not a frame, and a
    -- build whose inbox pane failed to construct still has a send mode to restore.
    paintSendRetry(self)
    local pane = view and view.collect or nil
    local dock = S.mailDock
    -- A dock nobody can see reads no mailbox: it is marked, and repaints as it shows.
    if dock ~= nil and not onScreen(dock) then
        dock.dirty = true
        dock = nil
    end
    if pane == nil and dock == nil then return false end

    local reading = S.collectReading(self)
    if pane ~= nil then
        S.paintCollect(self, pane, reading)
        local rows, capable = reading.rows, reading.capable
        -- The section's meta line counts the inbox too, from this one walk — alone
        -- where the plan half has nothing to count.
        if view.meta ~= nil then
            local meta = view.metaBase
            if capable and #rows > 0 then
                -- The character's own count where the client holds fewer than it has.
                local total = ask(self, "MailInboxTotal")
                local inbox
                if type(total) == "number" and total > #rows then
                    inbox = BBB.FormatLabel("LOGISTICS_META_INBOX_OF",
                        "%d of %d in your mailbox", #rows, total)
                else
                    inbox = BBB.FormatLabel("LOGISTICS_META_INBOX", "%d in your mailbox",
                        #rows)
                end
                meta = meta ~= nil
                    and BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s", meta, inbox) or inbox
            end
            view.meta:SetUntrusted(meta)
        end
        if view.stack ~= nil then view.stack:Reflow() end
        if pane.stack then pane.stack:Reflow() end
    end
    if dock ~= nil then
        S.paintCollect(self, dock, reading)
        dock.dirty, dock.fresh = nil, true
        if dock.stack then dock.stack:Reflow() end
    end
    return true
end

-- ── The mailbox's companion dock ────────────────────────────────────────────
-- UI/AHDock.lua mounts the inbox pane beside the mailbox (`UI.MailDock`, a frame after
-- MAIL_SHOW, over a MailFrame the client has shown: `BBB:OnMailDockShow`):
-- the window pane's own build and paint over the same lane. It reads no price.

-- Repaint after a press in the dock, or a mailbox event while it shows: the dock's pane,
-- and the window's only while it is visible (off screen it is marked dirty).
function S.refreshMailDock(self)
    local dock = S.mailDock
    if dock == nil then return false end
    local view = views.mail
    if view ~= nil and view.collect ~= nil then
        if onScreen(view.container) then return self:RefreshMailCollect() end
        view.dirty = true
    end
    if not onScreen(dock) then
        dock.dirty = true
        return false
    end
    S.paintCollect(self, dock, S.collectReading(self))
    dock.dirty, dock.fresh = nil, true
    if dock.stack then dock.stack:Reflow() end
    return true
end

function S.buildMailDock(self, container)
    if type(container) ~= "table" or not widgetsReady() then return false end
    local pane = buildCollect(self, container, { dock = true })
    if pane == nil then return false end
    -- On the container under a plain key, where the frame walks every fence runs
    -- reach it (`views`' own rule).
    container.collect = pane
    S.mailDock = pane
    -- The host windows' events reach the dock through the sections' own listener:
    -- one look a frame, and never a path from an event to a press (`observeFn`).
    S.ensureObserveListener()
    call(container, "SetScript", "OnShow", function()
        if S.mailDock == pane then S.refreshMailDock(BBB) end
    end)
    -- The mailbox shut: the focus goes, and the charge and the last press's answer
    -- with it. A figure left standing in a dock nobody can see is a figure this
    -- surface still holds.
    call(container, "SetScript", "OnHide", function()
        pane.awaitingTake = nil
        S.leaveCollect(pane)
        setCollectResult(pane, nil, nil)
    end)
    S.refreshMailDock(self)
    return true
end

-- The result line over Blizzard's own Open All, as Mail.lua observed it
-- (`BBB:MailOpenAllState`): the letters that left since it began, of the letters listed
-- then; info while it runs, settled once it stops. Read here, never driven.
function S.paintOpenAllLine(pane, openAll)
    local started = tonumber(openAll.started) or 0
    local taken = math.min(math.max(tonumber(openAll.taken) or 0, 0), started)
    setCollectResult(pane, openAll.active and "info" or "ok",
        BBB.FormatLabel("LOGISTICS_COLLECT_PROGRESS", "Collected %d of %d", taken, started))
    return true
end

-- The visit's vouch: nil where no visit was seen, false between MAIL_SHOW and the first
-- MAIL_INBOX_UPDATE, true after. Armed when the dock surface is published, before the
-- dock wires its own MAIL_SHOW; it sets one flag and paints nothing. The same frame drives
-- Mail.lua's Open All observer (hook at each show, progress at each update, forgotten at
-- the close), ungated: `InitMail` runs only under a consent the observer must not need.
function S.watchMailVisit()
    if S.mailVisitFrame ~= nil or type(_G.CreateFrame) ~= "function" then return end
    local ok, frame = pcall(_G.CreateFrame, "Frame")
    if not ok or type(frame) ~= "table" or type(frame.RegisterEvent) ~= "function"
        or type(frame.SetScript) ~= "function" then
        return
    end
    frame:SetScript("OnEvent", function(_, event)
        if event == "MAIL_SHOW" then
            S.mailVisit = false
            ask(BBB, "MailOpenAllWatch")
        elseif event == "MAIL_CLOSED" then
            S.mailVisit = nil
            ask(BBB, "MailOpenAllForget")
        else
            ask(BBB, "MailOpenAllNote")
            if S.mailVisit == false then
                -- Only inside a visit: the update also fires for mail arriving far from
                -- any mailbox, where the inbox answers nothing.
                S.mailVisit = true
            end
        end
    end)
    for _, event in ipairs({ "MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_CLOSED" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    S.mailVisitFrame = frame
    ask(BBB, "MailOpenAllWatch")
end

--- The mailbox panel's paint state as tokens, for `/bbb mailtrace`: which pane is on
--- screen, what its result line holds and where it sits. Our own words and figures only.
function BBB:MailDockDiagnostic()
    local out = {}
    local function num(frame, method)
        local value = tonumber((call(frame, method)))
        return value ~= nil and ("%.0f"):format(value) or "nil"
    end
    local function shown(frame)
        if frame == nil then return "nil" end
        return tostring((call(frame, "IsShown")))
    end
    local function describe(name, pane)
        if type(pane) ~= "table" then
            out[#out + 1] = name .. ": none"
            return
        end
        local line = pane.result
        local text = line ~= nil and line.text ~= nil and call(line.text, "GetText") or nil
        local pressText = pane.all ~= nil and call(pane.all, "GetText") or nil
        local openAll = ask(BBB, "MailOpenAllState")
        out[#out + 1] = ("%s: visible=%s runShown=%s awaitingTake=%s openAll=%s pane.h=%s"
            .. " result.shown=%s result.h=%s result.top=%s result.bottom=%s result.text=%q"
            .. " press=%q"):format(name, tostring(onScreen(pane)), tostring(pane.runShown),
            tostring(pane.awaitingTake),
            openAll and (openAll.active and "active" or "ended") or "nil",
            num(pane, "GetHeight"), shown(line), line and num(line, "GetHeight") or "nil",
            line and num(line, "GetTop") or "nil", line and num(line, "GetBottom") or "nil",
            tostring(text), tostring(pressText))
    end
    describe("dock", S.mailDock)
    local view = views.mail
    describe("window", view and view.collect or nil)
    return out
end

--- The mailbox dock's surface entry (UI/AHDock.lua's `Dock:AddSurface` contract), shaped
--- as `BBB:VendorDockSurface` answers. nil under this file's kill switch.
function BBB:MailDockSurface()
    if BBB.LOGISTICS_ENABLED == false then return nil end
    S.watchMailVisit()
    return {
        tabKey = "LOGISTICS_TAB_MAIL", tabFallback = TAB_TEXT.mail(),
        build = function(container) return S.buildMailDock(BBB, container) end,
        contentWidth = function() return UI.DOCK_COMPACT_CONTENT_WIDTH or 356 end,
        contentHeight = function() return S.MAIL_DOCK_HEIGHT end,
    }
end

-- ── Receipts ────────────────────────────────────────────────────────────────
-- `task_shown` is this surface's obligation, deduped per plan. The family-wide facts
-- (`adapter_disabled`, `adapter_unsupported`) carry `family` so the collector folds them
-- to one row per generation; a per-task refusal omits it.
local shownReceipts = { sequence = nil, seen = {} }

local function emitReceipt(self, event, details)
    if type(self.StoreWorkflowReceipt) ~= "function" then return false end
    local ok, stored = pcall(self.StoreWorkflowReceipt, self, event, details)
    return ok and stored == true
end

local function recordShown(self, snapshot, rows)
    if type(snapshot) ~= "table" then return 0 end
    if shownReceipts.sequence ~= snapshot.planSequence then
        shownReceipts.sequence = snapshot.planSequence
        shownReceipts.seen = {}
    end
    local emitted = 0
    for i = 1, #rows do
        local row = rows[i]
        -- A rule's move is not a task, and the receipt lane is evidence about tasks.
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
    -- The first PLAN row: a rule's move ahead of it is not a task to speak about.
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

-- The family a row's primary press acts for. A vendor row names its own arm (the
-- choke answers it); a row the choke refused still names the arm its direction
-- points at, so the bar shows the right press greyed rather than nothing.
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

-- The numeric id of a wire item key (`i:2589`, optionally followed by a variant
-- suffix), which is what the item cell takes.
local function itemIdOf(itemKey)
    if type(itemKey) ~= "string" then return nil end
    return tonumber(itemKey:match("^i:(%d+)"))
end

-- The one item a row is about, or nil where it carries several (a multi-item mail):
-- the "skip always" press names ONE item, and guessing which of several would skip
-- the wrong one.
local function soleItem(row)
    if type(row) ~= "table" then return nil end
    if type(row.itemKeys) == "table" and #row.itemKeys > 1 then return nil end
    return row.itemKey
end

-- The identity a row's bar sentence and hand-off are kept under: the plan's task
-- uid, or a rule's move key (Warehouse.lua), which has no task.
local function rowIdent(row)
    if type(row) ~= "table" then return nil end
    return row.taskUid or row.key
end

-- The row's state word and reason (an `S.rowReason` id, or nil). With `view`, the stack a
-- Move all run is moving reads "In progress" and a selected row the bar's prepare refused
-- reads "Blocked"; no row is prepared for its badge.
local function rowStateOf(self, row, sequence, view)
    -- The item skip list and the task skip are about task-list rows: a rule the player
    -- wrote moves its item whatever a task list row was skipped for.
    if row.origin ~= "local" then
        local item = soleItem(row)
        local skipped = self:LogisticsTaskSkipped(row.key, sequence)
        if not skipped and type(row.itemKeys) == "table" then
            for i = 1, #row.itemKeys do
                if self:LogisticsIgnored(row.itemKeys[i]) then skipped = true break end
            end
        elseif not skipped and item ~= nil then
            skipped = self:LogisticsIgnored(item)
        end
        if skipped then return "skipped" end
    end
    if self:LogisticsTicked(row.key, sequence) then return "done" end
    if view ~= nil and view.runKey ~= nil and row.key == view.runKey then return "working" end
    if row.blocked then
        if S.waiting[row.reason] then
            return "waiting", view and S.waitReason[view.sectionId] or nil
        end
        if row.reason == "in_combat" then return "waiting", "in_combat" end
        if row.reason == "adapter_disabled" and view ~= nil
            and S.familyPaused(self, familyOf(view.sectionId, row)) then
            return "paused"
        end
        return "blocked", S.rowReason[row.reason] and row.reason or nil
    end
    if row.handOnly ~= nil then return "handOnly" end
    local refused = view and view.refused and view.refused[row.key] or nil
    if refused == "in_combat" then return "waiting", "in_combat" end
    -- One drag in the bags is the player's move, not a fault.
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
    -- A sale is made by hand in the merchant's window, closed with Mark as sold: the row
    -- reads as the bar over it does.
    if view ~= nil and familyOf(view.sectionId, row) == "vendor_sell" then return "handOnly" end
    return "ready"
end

-- The bar's tone for a stand-down kind: "Your move" wears the row's own info tone, so the
-- list and the bar say it with one glyph; every other kind keeps its register.
function S.toneFor(kind)
    if kind == "guided" then return "info" end
    return nil
end

-- The rows the task list refused for a reason other than a shut window, and the rows
-- that count is out of: the two the "blocked" state's banner says (`LogisticsState`),
-- with another character's or realm's task left out of both, as the badge leaves it.
function S.refusedRows(rows)
    local refused, theirs = 0, 0
    for i = 1, #(rows or {}) do
        local row = rows[i]
        if S.elsewhere(row) then
            theirs = theirs + 1
        elseif row.blocked and not S.waiting[row.reason] and row.reason ~= "in_combat" then
            refused = refused + 1
        end
    end
    return refused, #(rows or {}) - theirs
end

-- A task the choke refused as another character's or another realm's: theirs, so no
-- badge here counts it, as the Tasks badge does not (UI/ViewTasks.lua `verdict`).
function S.elsewhere(row)
    return row.blocked == true
        and (row.reason == "wrong_realm" or row.reason == "wrong_character")
end

-- What a section's nav badge counts, from one walk of its rows: the state, how many read
-- Blocked, how many a press can work now, and how many are this character's. nil state
-- outside the four that leave a workable list ("not-verified", the shipped default, is
-- one) and a switched-off family's, whose rows stay listed as Blocked and are counted
-- as the Tasks badge counts them, with nothing ready; a row the website's release switch
-- paused reads Paused and counts in no badge, as in Tasks and Auctioning. Each row is
-- read as the list reads it, the bar's refusal for the selected row included.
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
    local blocked, ready, theirs = 0, 0, 0
    for i = 1, #rows do
        local word = rowStateOf(self, rows[i], sequence, view)
        if word == "blocked" and S.elsewhere(rows[i]) then
            theirs = theirs + 1
        elseif word == "blocked" then
            blocked = blocked + 1
        elseif not off and (word == "ready" or word == "working" or word == "stopped"
            or (word == "handOnly" and rows[i].handOnly == nil)) then
            -- A row worked by hand is as ready as one a press makes.
            ready = ready + 1
        end
    end
    return state, blocked, ready, #rows - theirs
end

-- Whether any of `rows` can be worked now (ready, or the player's own move): a row
-- waiting on a shut window, refused, skipped or done is not.
function S.workableNow(self, rows)
    if type(rows) ~= "table" then return false end
    local sequence = self:LogisticsPlanSequence()
    for i = 1, #rows do
        local word = rowStateOf(self, rows[i], sequence)
        if word == "ready" or word == "handOnly" then return true end
    end
    return false
end

-- How many of `rows` are still to do, what a count beside the list says: a row done,
-- skipped or refused is not; one waiting on a shut window or a fight still is, so the
-- count away from that window is not a zero over a list of waiting rows, and so is one a
-- switch stood down, which the banner sends to the game's own window meanwhile.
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

--- How many of a section's task-list rows the player can work now (ready, or theirs to
--- make by hand): what a host window's dock, which lists only its own half, points at.
function BBB:LogisticsTaskListWaiting(sectionId)
    -- A dock can ask before any section was opened this session: the lazy families
    -- register first, so the rows read the adapters that ship.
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

-- The dock's pointer at the task-list rows its section lists and it does not, or nil.
S.DOCK_TASKS_TEXT = {
    mail = function(count)
        if count == 1 then
            return label("LOGISTICS_DOCK_TASKS_MAIL_ONE",
                "Your task list has 1 mail to send, in the Mail section.")
        end
        return BBB.FormatLabel("LOGISTICS_DOCK_TASKS_MAIL",
            "Your task list has %d mails to send, in the Mail section.", count)
    end,
}

function S.dockTasksText(self, sectionId)
    local entry = S.DOCK_TASKS_TEXT[sectionId]
    if entry == nil then return nil end
    local count = self:LogisticsTaskListWaiting(sectionId)
    if count <= 0 then return nil end
    return entry(count)
end

-- The adapter's own sentence for its own refusal word, never the word itself. The
-- refusal's diff goes with the word: a destroy's `min_stack_short` names its combine.
local REFUSAL_TEXT_METHOD = {
    move = "MoveRefusalText", mail = "MailSendRefusalText",
    vendor_buy = "VendorRefusalText", vendor_sell = "VendorRefusalText",
    destroy = "DestroyRefusalText",
}

local function refusalSentence(self, family, word, diff)
    if type(word) ~= "string" then return nil end
    local text = ask(self, REFUSAL_TEXT_METHOD[family] or "", word, diff, family)
    if type(text) == "string" and text ~= "" then return text end
    -- The registry's closed arm-refusal words (the mail arm answers in them).
    text = ask(self, "ActionArmRefusalText", word)
    if type(text) == "string" and text ~= "" then return text end
    return ask(self, "LogisticsBlockedText", word, family)
end

-- The guided instruction each family's state line carries on guided manual. A vendor
-- purchase names how many the task still wants: the state line is the one part of
-- the bar that is never dropped for room, so it is where that number stays on screen.
local function guidedSentence(self, family, prepared)
    if family == "move" then return ask(self, "MoveGuidedText") end
    if family == "vendor_buy" then
        return ask(self, "VendorGuidedText", "buy",
            type(prepared) == "table" and prepared.remaining or nil)
    end
    if family == "vendor_sell" then return ask(self, "VendorGuidedText", "sell") end
    if family == "destroy" then return ask(self, "DestroyGuidedText", prepared) end
    if family == "mail" then
        return type(UI.GuidedText) == "function" and UI.GuidedText("MAIL_SEND") or nil
    end
    return nil
end

-- A string off the plan, through the one sanitizer, or nil.
local function safe(value, bytes)
    local echo = BBB.SafeEcho
    if type(echo) ~= "function" or value == nil then return nil end
    local ok, text = pcall(echo, value, bytes or 128)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The bar's context line for a row: item, count and a words-only note. Two exceptions name
-- money from the row's own facts: a raised-confirm destroy names the stack's value and
-- expected gain, and a vendor purchase names the merchant's live price for one and the lot
-- (read by this paint's prepare, which the click revalidates against in `factsDiff`).
local function contextFor(self, view, row, prepared, family)
    local qty = tonumber(row.qty)
    local unit, total = nil, nil
    if family == "vendor_buy" and type(prepared) == "table"
        and tonumber(prepared.buyQty) ~= nil then
        qty = tonumber(prepared.buyQty)
        unit, total = tonumber(prepared.unitCopper), tonumber(prepared.totalCopper)
    end
    local note = nil
    if view.sectionId == "warehouse" and type(prepared) == "table" then
        -- A rule's row is every stack of its route, and so is a plan task's (the site
        -- sends one route over as many stacks as it takes); the press moves the next.
        qty = tonumber(prepared.qty) or qty
    end
    if view.sectionId == "warehouse" then
        local from, to = wordFor(PLACE_TEXT, row.from), wordFor(PLACE_TEXT, row.to)
        if from ~= nil and to ~= nil then
            note = BBB.FormatLabel("LOGISTICS_NOTE_MOVE", "%s → %s",
                safe(from, 64) or "?", safe(to, 64) or "?")
        end
    elseif view.sectionId == "mail" then
        local recipient = safe(row.recipient, 128)
        if recipient ~= nil then
            note = BBB.FormatLabel("LOGISTICS_NOTE_MAIL", "to %s", recipient)
        end
    elseif view.sectionId == "vendor" then
        if family == "vendor_sell" then
            -- The task's running total: what it had sold before this row's reading,
            -- and what has left the bags since.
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
        else
            -- With the lot's own figures on the line the note has no room left even in
            -- the default window, and the state line says what is still to buy
            -- instead; a row showing no figure — finished, or stopped by a refusal —
            -- has the room, and its note says it.
            local progress = unit == nil and ask(self, "VendorBuyProgress", row.taskUid) or nil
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
            -- A raised confirm class names its value and its expected gain BEFORE the
            -- click: the one family whose action cannot be undone.
            note = ask(self, "DestroyConfirmText", prepared)
        else
            -- The adapter's own progress sentence; the method is the row's Kind cell.
            note = ask(self, "DestroyProgressText", row.taskUid)
        end
    end
    return {
        item = itemIdOf(row.itemKey),
        qtyResolver = qty and function()
            return BBB.FormatLabel("LOGISTICS_CONTEXT_QTY", "×%d", qty)
        end or nil,
        unit = unit,
        total = total,
        noteResolver = note and function() return note end or nil,
    }
end

-- ── The primary press: mounting it, arming it, and what its click does ──────

-- The mechanism this surface builds for a family: the adapter's own click or guided
-- manual. No secure forward is ever built (the logistics source guards bar one, and no
-- family names one as its rung); a refusal degrades to guided manual.
local function effectiveMechanism(family)
    local mechanism = "player-executes"
    if type(UI.ConfirmMechanism) == "function" then
        local ok, answer = pcall(UI.ConfirmMechanism, family)
        if ok and type(answer) == "string" then mechanism = answer end
    end
    return mechanism
end

-- The guided families whose finish this surface observes by bag diff against a baseline
-- taken while the row was selected. `arm` is the family's guided hand-off, deciding what
-- the player's action for this task could have caused (a purchase at a merchant offering
-- the item, a destroy after the player's own cast); renewed every paint, never off screen.
local GUIDED_OBSERVE = {
    move = { observe = "MoveObserve", settle = "MoveSettleOutcome" },
    destroy = { observe = "DestroyObserve", settle = "DestroySettleOutcome",
        arm = "DestroyGuidedArm" },
    vendor_buy = { observe = "VendorBuyObserve", settle = "VendorBuySettle",
        arm = "VendorBuyGuidedArm" },
    -- The player's own Send of this task's mail: the adapter reads the press and the frame.
    mail = { observe = "MailSendGuidedObserve", settle = "MailSendGuidedSettle",
        arm = "MailSendGuidedArm" },
}

-- The COMMIT SEAM: a button that is never shown and takes no mouse, which the
-- adapters' binders bind their click onto. The confirm press's `perform` presses it
-- inside the player's own click, so the adapter's commit runs under that hardware
-- event and nowhere else.
local function ensureSeam(view)
    if view.seam ~= nil then return view.seam end
    local seam = UI.Button(view.bar or view.container, { width = 1, height = 1 })
    if seam == nil then return nil end
    call(seam, "EnableMouse", false)
    call(seam, "Hide")
    view.seam = seam
    return seam
end

-- Bind `prepared` onto the seam through the family's own binder. `onResult` hands
-- the click's answer back to the view, because a client ignores what an OnClick
-- returns. Answers whether the binder took it.
local function bindSeam(self, view, family, prepared, token)
    local seam = ensureSeam(view)
    if seam == nil then return false end
    view.answer, view.armRefusal = nil, nil
    local function heard(answer, armRefusal)
        view.answer, view.armRefusal = answer, armRefusal
    end
    if family == "move" then
        return ask(self, "MoveBindCommit", seam, { prepared = prepared, onResult = heard }) == true
    elseif family == "vendor_buy" then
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

-- The facts a confirmation showed, compared with a fresh prepare taken inside the
-- click. Answers nil where nothing the player read has moved, or the diff to draw.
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
        local wc, nc = was.confirm or {}, now.confirm or {}
        if wc.recipient ~= nc.recipient then reason = "plan_stale" end
        local function total(record)
            local sum = 0
            for _, item in ipairs(record.items or {}) do sum = sum + (tonumber(item.qty) or 0) end
            return sum
        end
        moved("qty", total(was), total(now), "count", "qty_changed")
    else
        moved("item", was.itemKey, now.itemKey, "text", "item_changed")
        if family == "vendor_buy" then
            moved("unitPrice", was.unitCopper, now.unitCopper, "money", "price_changed")
            moved("totalPrice", was.totalCopper, now.totalCopper, "money", "price_changed")
            moved("qty", was.buyQty, now.buyQty, "count", "qty_changed")
        elseif family == "destroy" then
            moved("qty", was.remainingQty, now.remainingQty, "count", "qty_changed")
            if was.mechanic ~= now.mechanic then reason = reason or "revalidation_raised" end
        else
            moved("qty", was.qty, now.qty, "count", "qty_changed")
            if was.from ~= now.from or was.to ~= now.to then
                reason = reason or "plan_stale"
            end
        end
    end
    if reason == nil and #fields == 0 then return nil end
    return { reason = reason or "revalidation_raised", fields = fields }
end

-- An adapter diff's fields, onto the panel's closed field set.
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

-- The family's own prepare, as `prepared, word, diff`. Mail's prepare answers a
-- refusal RECORD rather than a word; it is read down to the word here so every other
-- line reads one shape.
local PREPARE_METHOD = {
    move = "MovePrepare", mail = "MailSendPrepare", vendor_buy = "VendorBuyPrepare",
    vendor_sell = "VendorSellPrepare", destroy = "DestroyPrepare",
}

local function prepareFor(self, family, taskUid, localKey)
    local method = PREPARE_METHOD[family]
    if method == nil or type(self[method]) ~= "function" then
        return nil, "adapter_unsupported"
    end
    -- A rule's move (Warehouse.lua) is prepared by its own key; everything else by
    -- the plan task it is.
    local request = (family == "move" and type(localKey) == "string")
        and { localKey = localKey } or { taskUid = taskUid }
    local ok, prepared, reason, diff = pcall(self[method], self, request)
    if not ok then return nil, "adapter_unsupported" end
    if type(reason) == "table" then reason = reason.reason end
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

-- Stand the press down and say why on the state line, greyed: a control that greys
-- without saying why is the silence invariant 9 forbids.
local function standDown(view, primary, kind, sentenceFn, titleFn)
    if primary ~= nil then
        call(primary, "Disarm")
        call(primary, "SetUIEnabled", false)
        -- A guided row's "let the addon try the button" goes with it: no button fixes a
        -- row that cannot be worked at all. The next row the press arms shows it again.
        call(primary.tryMechanism, "Hide")
    end
    if view.bar ~= nil then
        -- A fight says its own sentence ("this comes back when the fight ends"): the
        -- refusal's "not while you are in combat" under "In combat" said it twice.
        if kind == "combat" then sentenceFn = nil end
        view.bar:SetState(kind or "disarmed",
            { becauseResolver = sentenceFn, titleResolver = titleFn, tone = S.toneFor(kind) })
    end
end

-- The title a stand-down for `word` wears on `sectionId`'s bar: the shut window's own
-- name for a window to open; else the kind's own (nil).
function S.stoppedTitle(sectionId, word)
    if S.waiting[word] then return S.closedTitle[sectionId] end
    return nil
end

-- The kind a stand-down for `word` takes on the bar: a plain stand-down over a row the
-- list reads as blocked takes the bar's "blocked" kind, so row and bar share one glyph and
-- hue. A window to open keeps its own kind.
function S.stoppedKind(word, kind)
    if kind == "disarmed" and type(word) == "string" and not S.waiting[word] then
        return "blocked"
    end
    return kind
end

local refreshSection, scheduleObserve

-- The click-time half, per family: re-prepare inside the click, stop on anything
-- the player read that moved, and bind the fresh record through the adapter's
-- binder. Cache-only reads: nothing here issues a query.
local function revalidateFor(self, view, family, ctx)
    local uid = type(ctx) == "table" and ctx.taskUid or nil
    local localKey = type(ctx) == "table" and ctx.localKey or nil
    if family == "mail" then ask(self, "DescribeAction", "mail") end
    local fresh, word, diff = prepareFor(self, family, uid, localKey)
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
    if moved ~= nil then
        view.stop = nil
        moved.context = { taskUid = uid, localKey = localKey, prepared = fresh,
            asOf = frameNow() }
        return false, moved
    end
    local token = nil
    if family == "mail" then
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
    view.pressed = { family = family, taskUid = uid or localKey, prepared = fresh,
        rowKey = view.armedKey }
    return true
end

-- The press, in the player's own click: the seam's bound OnClick, which is the
-- adapter's commit. Answers true when the call is with the game (the outcome is
-- observed), or false and the word to settle on.
local function performFor(view, family, ctx)
    -- Each press's own word, never the last one's.
    view.failWord = nil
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
        view.failWord = word
        if word == "action_blocked" or word == "action_forbidden" then
            return false, "refused_by_client"
        end
        return false, word or "commit_failed"
    end
    view.failWord = nil
    -- A new call of ours is what the bags answer from here: an earlier purchase's late
    -- reading would take this one's lot as its own.
    view.late = nil
    view.flight = {
        family = family,
        primary = view.primary,
        taskUid = pressed and pressed.taskUid or (ctx and ctx.taskUid),
        prepared = pressed and pressed.prepared or nil,
        rowKey = pressed and pressed.rowKey or nil,
        -- Mail's staged hand-off: the attachments are on the mail and the player
        -- clicks Blizzard's own Send. The press's part is done, and the send is
        -- observed by the adapter's own window.
        handoff = family == "mail" and answer.mode == "guided_manual" or nil,
    }
    -- A hand-off has no client event of its own to wake the observer, so it looks
    -- one frame later — AFTER this click has put the press in its pending state.
    -- Only through a real timer: run inline, the look would settle the press before
    -- the click had finished arming its wait.
    local timer = _G.C_Timer
    if view.flight.handoff and type(timer) == "table" and type(timer.After) == "function" then
        scheduleObserve()
    end
    return true
end

-- The last outcome this bar said, kept while its row stays selected, so a repaint
-- that re-arms the next press does not erase what the player just did.
local function remember(view, taskUid, kind, sentenceFn)
    view.said = { taskUid = taskUid, kind = kind, because = sentenceFn }
    if view.bar ~= nil then view.bar:SetState(kind, { becauseResolver = sentenceFn }) end
end

-- "Mark as done" over a task no press can make (`handOnlyWord`): the player's own press
-- that closes it for this session. It makes nothing and writes no receipt; it ticks the
-- row so the list moves on. A plain secondary, and the primary slot stays empty: no
-- press on this bar does the task.
function S.mountMarkDone(self, view, row, sequence)
    local bar = view.bar
    if view.markDone == nil then
        view.markDone = UI.Button(bar.slots.secondary, {
            kind = "secondary", width = 120, fit = true, minWidth = 100,
            key = "LOGISTICS_MARK_DONE", fallback = "Mark as done",
            onClick = function()
                local key = view.markDoneKey
                if key == nil then return end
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
    if bar:Primary() ~= nil then
        if view.primary ~= nil then call(view.primary, "Disarm") end
        bar:SetPrimary(nil)
    end
    if bar:Secondary() ~= view.markDone then bar:SetSecondary(view.markDone) end
    view.primary, view.mechanism = nil, "checklist"
    return view.markDone
end

-- Mark as done stands only over the hand-only row it closes.
function S.dropMarkDone(view)
    local bar = view.bar
    if bar ~= nil and view.markDone ~= nil and bar:Secondary() == view.markDone then
        bar:SetSecondary(nil)
    end
end

-- What the confirm press said, and what the surface adds to it. The widget has
-- already titled the state; this puts the family's own sentence under that title.
local function onOutcome(self, view, family, ctx, result, code)
    local uid = type(ctx) == "table" and ctx.taskUid or nil
    if result == "attempted" then
        -- A press that went to the game starts a new story on the state line. The
        -- guided row reports "attempted" on every arm (the checklist row IS its
        -- attempt), and that must not erase what the player just did by hand.
        if view.mechanism ~= "player-executes" then view.said = nil end
        return
    end
    if result == "blocked" then
        local stop = view.stop
        view.stop = nil
        view.combineStop = nil
        if stop == nil or stop.word == nil then return end
        local word = stop.word
        local sentence = refusalSentence(self, stop.family, word, stop.diff)
        if DIFF_WORDS[word] ~= nil then
            -- A difference: the review stands, under the adapter's own sentence.
            if view.bar ~= nil and sentence ~= nil then
                view.bar:SetState("review", { becauseResolver = function() return sentence end })
            end
            -- The combine step is taken in the bags, so the bag update that follows
            -- clears this review (`S.clearCombineStop`) rather than a press.
            if stop.family == "destroy" and type(stop.diff) == "table"
                and type(stop.diff.combine) == "table" then
                view.combineStop = stop
            end
            return
        end
        -- A state, not a difference: stand down so the next paint re-arms the
        -- moment it clears.
        standDown(view, view.primary, REFUSAL_KIND[word] or "disarmed",
            function() return sentence end, S.stoppedTitle(view.sectionId, word))
        return
    end
    if result == "failed" then
        local word = view.failWord
        view.failWord = nil
        local sentence = refusalSentence(self, family, word)
        if sentence ~= nil then
            remember(view, uid, code == "refused_by_client" and "refused"
                or (REFUSAL_KIND[word] or "disarmed"), function() return sentence end)
        end
        return
    end
    -- A settled outcome closes the flight the surface was watching. One the widget's
    -- own deadline decided (`unknown`) still owes the adapter its settle, which
    -- records the receipt; the adapter's window has timed out by then.
    local flight = view.flight
    if flight ~= nil and not flight.done and result == "unknown" then
        flight.done = true
        if flight.family == "move" then ask(self, "MoveSettleOutcome", flight.prepared)
        elseif flight.family == "vendor_buy" then
            ask(self, "VendorBuySettle", flight.prepared)
            S.watchLate(view, flight)
        elseif flight.family == "destroy" then ask(self, "DestroySettleOutcome", flight.prepared)
        end
    end
end

-- A purchase of ours the game never answered, kept for the bags to answer later: what
-- arrives in its own context is credited once (`VendorBuyLateSettle`), and that reading
-- is the observation that lifts the press's unknown latch.
function S.watchLate(view, flight)
    local prepared = flight.prepared
    if flight.family ~= "vendor_buy" or type(prepared) ~= "table"
        or prepared.settled ~= "unknown" then
        return
    end
    view.late = { prepared = prepared, taskUid = flight.taskUid, rowKey = flight.rowKey }
end

-- Where "nobody has confirmed this yet" is said: on the guided row's try press hover, with
-- the fact as its reason line, only while the family's evidence is not in. Runs after the
-- row's own hover hook; once per press.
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

-- Build (once per family and mechanism) and mount the press this row needs.
-- WoW frames cannot be destroyed, so each is kept and re-mounted rather than
-- rebuilt; the one it replaces is disarmed and hidden by the bar.
local function mountPrimary(self, view, family)
    local bar = view.bar
    if bar == nil then return nil end
    if family == "vendor_sell" then
        if view.mark == nil then
            view.mark = UI.Button(bar.slots.primary, {
                kind = "primary", width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
                -- The confirm catalog's own non-action verb: the press records the
                -- sale the player made; it makes none.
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
            -- THE GUIDED ARM, DECLARED AT BUILD: the mechanism is a runtime answer
            -- per family and flavor, and every family here ships guided manual. The
            -- state line then carries the family's own instruction (paintBar).
            guided = { instructionId = "GENERIC" },
            actionBar = bar,
            revalidate = function(ctx) return revalidateFor(self, view, family, ctx) end,
            perform = function(ctx) return performFor(view, family, ctx) end,
            outcome = function(ctx, result, code)
                onOutcome(self, view, family, ctx, result, code)
            end,
            onRefresh = function() refreshSection(self, view.sectionId) end,
            -- Heard twice over: the try press moving the family UP, and a client
            -- refusal moving it back DOWN. Only the first lifts the adapter's latch.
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

-- A tertiary press as wide as its own caption, re-measured on every paint: a fixed
-- width either spends the context line's room on nothing or cuts a translated caption
-- short. The bar reads the press's width when it lays row 1 out.
local PRESS_PAD, PRESS_MIN = 12, 60

local function fitPress(press)
    if press == nil or press.caption == nil then return press end
    local width = math.ceil(UI.TextWidth(press.caption, 0)) + 2 * PRESS_PAD
    if width < PRESS_MIN then width = PRESS_MIN end
    local ceiling = UI.ACTION_BAR_TERTIARY_MAX or 200
    if width > ceiling then width = ceiling end
    call(press, "SetWidth", width)
    return press
end

-- A task-list row's skips, on the bar's far left: "Skip this task" for that task alone,
-- then the item-wide skip, whose caption names its reach; a skip in force offers only
-- its undo. A rule the player wrote has neither.
local function skipPresses(self, view, row)
    if row.origin == "local" then return {} end
    local item = soleItem(row)
    local presses = {}
    if self:LogisticsTaskSkipped(row.key, self:LogisticsPlanSequence()) then
        presses[1] = fitPress(view.unskipTask)
    elseif item ~= nil and self:LogisticsIgnored(item) then
        presses[1] = fitPress(view.unskip)
    else
        -- A row the player makes by hand closes itself through Mark as done, so it takes
        -- no task skip beside that press.
        if row.handOnly == nil or row.blocked then presses[1] = fitPress(view.skipTask) end
        if item ~= nil then presses[#presses + 1] = fitPress(view.skip) end
    end
    return presses
end

-- What the bar's one prepare said about the selected row, kept for its badge, so a refusal
-- no press clears reads "Blocked" there. Only the selected row's: every other row's goes,
-- and `row` nil drops them all. The cell follows through one cache write and a rebind.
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
    for i = 1, #touched do
        local shown, ordinal = provider:RowFor(touched[i])
        if ordinal ~= nil then
            local state, why = rowStateOf(self, shown, sequence, view)
            provider.cache:Set(ordinal, "state", state)
            provider.cache:Set(ordinal, "why", why or "")
        end
    end
    call(list, "Refresh")
    -- The sidebar counts the rows as this list reads them, so a row that just turned
    -- Blocked (or back) moves the section's badge with it: one more walk of the rows,
    -- only on the paint where a refusal came or went.
    if S.announceBadge ~= nil then S.announceBadge(view.sectionId) end
end

-- The refusal words no press on the bar can clear: a row the bar stands down under
-- one of these is a blocked row, where a window to open, a cast to make or a call
-- with the game is not. `blocked` is `disarmed` as `S.stoppedKind` says it over a
-- refusal word, and the same fault.
S.faults = { disarmed = true, blocked = true, refused = true, stale = true }

-- Paint the bar for the selected row, from the lane as it reads right now. A press
-- with the game or a stop the player has not read is left exactly as it stands.
local standDownRun

function S.paintBarNow(self, view, row, sequence)
    local bar = view.bar
    if bar == nil then return end
    S.holdSent(self, view)
    if view.sectionId == "warehouse" and standDownRun ~= nil then standDownRun(view) end
    -- A press with the game stays mounted, whatever row the player looks at now: a
    -- remount would disarm it inside its own observation window (the pending buy a
    -- click on a sell row would otherwise stand down).
    if inFlight(bar:Primary()) then return end
    local family = familyOf(view.sectionId, row)
    local primary = mountPrimary(self, view, family)
    S.dropMarkDone(view)
    if inFlight(primary) then return end
    local phase = primaryPhase(primary)
    if phase == "review" and row ~= nil and view.armedKey == row.key then return end
    -- The refusal another row's prepare left on its badge goes with the selection.
    S.noteRefusal(self, view, row, row and view.refused and view.refused[row.key] or nil,
        sequence)

    -- A family whose hand-off its adapter arms holds none while its row cannot be
    -- worked: a reading kept through a refusal would count whatever happened
    -- meanwhile.
    local calls = GUIDED_OBSERVE[family]
    local function dropHandoff()
        if calls ~= nil and calls.arm ~= nil then view.baseline = nil end
    end

    if row == nil then
        -- Nothing selected is nothing handed over, so nothing is observed.
        view.baseline = nil
        view.armedKey = nil
        bar:ClearContext()
        bar:SetTertiary({})
        -- A prompt, not the player's move and not a stop: the neutral register (the
        -- muted mark), where the guided kind's amber '!' read as something to fix.
        standDown(view, primary, "disarmed",
            view.sectionId == "mail" and BAR_TEXT.pickMailRow or BAR_TEXT.pickRow,
            BAR_TEXT.nothingSelected)
        -- A section whose every family is switched off works no row: its banner's
        -- sentence is the one statement, and a hint to pick a row would promise a press.
        if S.sectionOff(self, view.sectionId) then bar:SetState("idle") end
        -- No row, no press: the guided row's "try the button" over nothing would be
        -- an affordance with no subject. The next selection mounts it again.
        bar:SetPrimary(nil)
        return
    end
    local rowChanged = view.armedKey ~= row.key
    view.armedKey = row.key
    if rowChanged then
        -- A row the list moved on to after the player finished the last one keeps
        -- the sentence that said so ("this list moves on") under the addon's own press,
        -- whose caption names the next action; a row the player works by hand shows its
        -- own instruction instead. Any other change of row starts clean.
        if view.carrySaid and view.said ~= nil and view.mechanism == "insecure-call" then
            view.said.taskUid = rowIdent(row)
        else
            view.said = nil
        end
        view.baseline = nil
    end
    view.carrySaid = nil
    bar:SetTertiary(skipPresses(self, view, row))

    -- A row finished this session is not offered again. The plan still counts it
    -- until the next sync, so its prepare would answer as if nothing had happened —
    -- and a press over it would buy the lot again, or destroy the next stack.
    if self:LogisticsTicked(row.key, sequence) then
        dropHandoff()
        bar:SetContext(contextFor(self, view, row, nil, family))
        local said = view.said
        if said ~= nil and said.taskUid == rowIdent(row) then
            standDown(view, primary, said.kind, said.because)
        else
            -- A row no press can make is ticked by Mark as done alone.
            standDown(view, primary, "done",
                row.handOnly ~= nil and BAR_TEXT.markedDone or BAR_TEXT.doneRow)
        end
        return
    end

    -- A task the player skipped is offered no press until they stop skipping it.
    if row.origin ~= "local" and self:LogisticsTaskSkipped(row.key, sequence) then
        dropHandoff()
        bar:SetContext(contextFor(self, view, row, nil, family))
        standDown(view, primary, "disarmed", BAR_TEXT.skippedTask, BAR_TEXT.skippedTitle)
        return
    end

    -- A task no press can make: the player's move, said with the game's reason, and
    -- "Mark as done" to close it once they have made it.
    if row.handOnly ~= nil and not row.blocked then
        dropHandoff()
        bar:SetContext(contextFor(self, view, row, nil, family))
        local press = S.mountMarkDone(self, view, row, sequence)
        -- A fight greys it, says so and hands it back, as every press on this bar.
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

    -- A send still open — staged and waiting on the mailbox's own Send, behind the
    -- game's transfer confirmation, or with the server, the player's own from the guided
    -- row included (`S.holdSent`) — leaves nothing to press until its window closes: the
    -- press that started it has settled, the send has not.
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

    -- The sell checklist's record is taken ONCE per selected row and held: it is the
    -- reading from BEFORE the sale, and a repaint after the player sold would read
    -- the bags the sale already emptied. A reading the bags or a buy-back have moved past
    -- is taken again, and the visit's sales since count toward it as prior sales.
    local prepared, word, diff
    if family == "vendor_sell" then
        local held = view.sellHeld
        if held == nil or held.taskUid ~= row.taskUid or held.recorded
            or ask(self, "VendorSellHeldStale", held) == true then
            view.sellHeld = nil
            prepared, word, diff = prepareFor(self, family, row.taskUid)
            if prepared ~= nil then view.sellHeld = prepared end
        else
            prepared = held
        end
    elseif family == "destroy" then
        -- The destroy prepare records its refusal as a receipt, so it runs when the
        -- row or the bags changed rather than on every paint.
        local cached = view.destroyPrep
        if cached == nil or cached.taskUid ~= row.taskUid or view.destroyStale then
            if rowChanged then ask(self, "DestroySelectTask", row.taskUid) end
            prepared, word, diff = prepareFor(self, family, row.taskUid)
            view.destroyPrep = { taskUid = row.taskUid, prepared = prepared, word = word,
                diff = diff }
            view.destroyStale = nil
        else
            prepared, word, diff = cached.prepared, cached.word, cached.diff
        end
    else
        prepared, word, diff = prepareFor(self, family, row.taskUid, row.localKey)
    end
    bar:SetContext(contextFor(self, view, row, prepared, family))

    if prepared == nil then
        dropHandoff()
        local sentence = refusalSentence(self, family, word, diff)
        -- Stacks that together fill one go: the combine is the player's move, said in
        -- the by-hand register rather than as a fault.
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
                -- The task's running total (`VendorSellRecord` leaves it on the
                -- record): the site sends a sell task's whole surplus as one quantity,
                -- and a sale short of it is progress. The row stays, and its next
                -- reading is taken over the bags as the sale left them.
                local progress = type(prepared.progress) == "table" and prepared.progress
                    or nil
                local want = progress and tonumber(progress.requestedQty) or 0
                local total = progress and tonumber(progress.qty) or 0
                if outcome == "confirmed" and want > 0 and total < want then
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

    local ctx = { taskUid = row.taskUid, localKey = row.localKey, prepared = prepared,
        asOf = frameNow() }
    call(primary, "SetContext", ctx)
    if view.mechanism == "player-executes" then
        -- The guided row names the generic instruction; the family's own is more
        -- exact (the slot, the spell, the mailbox), so it replaces it.
        bar:SetState("guided", { becauseResolver = function()
            return guidedSentence(self, family, prepared)
        end, tone = S.toneFor("guided") })
        -- The reading the player's own drag, cast or purchase is measured against, taken
        -- while the row is selected and held until the bags say it happened. A family
        -- with its own hand-off arms it here and renews it through the adapter every paint.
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
    -- The addon's own button: its call's flight is the observation, and a hand-off
    -- left standing from the guided row would count that call's lot a second time.
    dropHandoff()
    -- A cast-then-use destroy waits for the PLAYER's own cast: the press stays grey,
    -- with the spell to cast on the state line, until the client reports it pending.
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

-- One bar layout per paint: the mount, the presses, the context and the state each
-- re-lay the whole bar, so the paint holds the bar's layout and releases it once.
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

-- ── The warehouse note: what the last sync saw of a move's two ends ─────────

local function coverageOf(sections, place)
    if type(sections) ~= "table" then return nil end
    for _, section in ipairs(sections) do
        for _, entry in ipairs(section.coverage or {}) do
            if entry.location == place then return entry.coverage end
        end
    end
    return nil
end

-- Names the item where every covered move is of one item the client has a name for.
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
            "The task list's move of %s is left to your own rule for it.", name)
    elseif name ~= nil then
        return BBB.FormatLabel("LOGISTICS_NOTE_COVERED_ITEM",
            "%d task-list moves of %s are left to your own rule for it.", count, name)
    elseif count == 1 then
        return BBB.FormatLabel("LOGISTICS_NOTE_COVERED_ONE",
            "%d task-list move is left to your own rule for that item.", count)
    end
    return BBB.FormatLabel("LOGISTICS_NOTE_COVERED_MANY",
        "%d task-list moves are left to your own rules for those items.", count)
end

-- What the last sync saw of the selected move's two ends (or, with nothing selected,
-- how many moves it could not work out), from the plan's own coverage block.
local function coverageNote(self, row)
    local sections = self:LogisticsPlanSections()
    if type(sections) ~= "table" then return nil end
    -- Only the sections whose scope takes this character in, by the loop check's
    -- predicate (`MoveSectionTakesUs`); a section it cannot place is kept, as there.
    local own = {}
    for _, section in ipairs(sections) do
        if ask(self, "MoveSectionTakesUs", section.scope) ~= false then
            own[#own + 1] = section
        end
    end
    sections = own
    if row == nil then
        local unplanned = 0
        for _, section in ipairs(sections) do unplanned = unplanned + #(section.blocked or {}) end
        if unplanned == 0 then return nil end
        if unplanned == 1 then
            return BBB.FormatLabel("LOGISTICS_NOTE_UNPLANNED_ONE",
                "%d move could not be worked out from what the last sync saw.", unplanned)
        end
        return BBB.FormatLabel("LOGISTICS_NOTE_UNPLANNED_MANY",
            "%d moves could not be worked out from what the last sync saw.", unplanned)
    end
    local from, to = coverageOf(sections, row.from), coverageOf(sections, row.to)
    if (from == nil or from == "observed") and (to == nil or to == "observed") then
        return nil
    end
    local function part(place, verdict)
        return BBB.FormatLabel("LOGISTICS_NOTE_PLACE", "%s: %s",
            safe(wordFor(PLACE_TEXT, place), 64) or "?",
            wordFor(COVERAGE_TEXT, verdict or "not_observed"))
    end
    return BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s",
        part(row.from, from), part(row.to, to))
end

-- The note under the Warehouse list: the coverage the plan reports, and the plan moves
-- left to the player's own rules.
local function noteFor(self, row)
    local own, covered = coverageNote(self, row), coveredNote()
    if own ~= nil and covered ~= nil then
        return BBB.FormatLabel("LOGISTICS_META_JOIN", "%s · %s", own, covered)
    end
    return own or covered
end

-- ── The Warehouse's one press ───────────────────────────────────────────────
-- While the move family is on its own click, the Warehouse bar's primary is
-- `WarehouseRunPress` over the whole list; the selected row keeps its skip press. A
-- family the client refused falls back to guided rows.
function S.paintRunNow(self, view, row, runSteps)
    local bar = view.bar
    if bar == nil then return end
    if view.runPress == nil then
        view.runPress = ask(self, "WarehouseRunPress", bar, {
            onRefresh = function() refreshSection(self, "warehouse") end,
            -- A run the client refused leaves the family guided, and its sentence has
            -- to stand on the guided row the next paint mounts for the selected row —
            -- the same memory the per-row press keeps (`remember`).
            onEnded = function(_, sentence, kind)
                if kind ~= "refused" then return end
                local selected = view.armedKey and view.provider
                    and view.provider:RowFor(view.armedKey) or nil
                view.said = { taskUid = rowIdent(selected) or view.armedKey, kind = kind,
                    because = sentence }
            end,
        })
        -- The press holds a refusal inside its own click and asks for no repaint, so the
        -- section repaints once there for the row and the banner (`S.followRunHold`).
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
    -- The banner above the list says what a shut bank means for it, so the bar does
    -- not say it a second time.
    press:Paint((runSteps and runSteps()) or ask(self, "WarehouseRunSteps") or {},
        { bannerSaysBank = true,
            bannerSaysRelease = S.releaseOffText(self, "warehouse") ~= nil })
end

-- The run press, its skips and its note lay the bar out once, as paintBar does.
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

-- A first move Move all could not prepare and only the player can clear (a full bank)
-- holds the press greyed under its sentence. Read after the press's own paint, which
-- re-asks the move: while it stands, that move's row reads Blocked (the refusal memory
-- the per-row press keeps) and the banner no longer offers Move all.
function S.followRunHold(self, view, rows, sequence, runSteps)
    local said = view.runPress and view.runPress.said or nil
    local word = type(said) == "table" and said.hold and said.prepared and said.reason or nil
    local first = word ~= nil and runSteps ~= nil and runSteps()[1] or nil
    local row = type(first) == "table" and view.provider ~= nil
        and view.provider:RowFor(first.key) or nil
    S.noteRefusal(self, view, row, row ~= nil and word or nil, sequence)
    if row == nil then return end
    local refused, outOf = S.refusedRows(rows)
    say(view.banner, self:LogisticsStateText("warehouse", "blocked", refused + 1, outOf))
end

-- The run's own Stop steps aside when the family is guided again.
standDownRun = function(view)
    local press = view.runPress
    if press == nil or view.bar == nil then return end
    if view.bar:Secondary() == press.stop then view.bar:SetSecondary(nil) end
    call(press.stop, "Hide")
end

-- ── Painting a section ──────────────────────────────────────────────────────

-- The Mail section's split: the plan rows take what they need (never under one row,
-- never past 45% while the inbox lists mail), the selected row's card under the last of
-- them; the inbox pane takes the rest, its list never under one row (three while it
-- shows its empty state). An open mailbox with nothing in it is only as tall as that
-- state and follows the card, and the room left stands over the bar, which keeps the
-- foot.
S.INBOX_STATE_MIN = 22 + 3 * 20
-- The inset a list keeps around its state view (UI/List.lua `placeStateView`).
S.STATE_PAD = 8

-- What a plan list's rows need: the header, each row (never under `floor` rows) and the
-- card's edge. A list showing a state of its own (a search that matched nothing, with its
-- Clear search press) needs that state's whole height: a few rows' worth cut it.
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

-- The height the title, the banner, the card and the bar take, each with the gap before
-- it, and whether a row's card is among them.
function S.stackedAround(view)
    local used, carded = TITLE_HEIGHT, false
    for _, child in ipairs({ view.banner, view.detail, view.bar }) do
        if child ~= nil and call(child, "IsShown") ~= false then
            local h = type(child.ContentHeight) == "function" and child:ContentHeight() or 0
            if h > 0 then
                used = used + h + SECTION_GAP
                if child == view.detail then carded = true end
            end
        end
    end
    return used, carded
end

local function mailSplit(view, height)
    local spec = view.planSpec
    if spec == nil or type(height) ~= "number" or height <= 0 then return end
    -- The Opened or Sent list stands where the inbox pane does, and splits as a listing one.
    local listing = S.mailListing(view)
    local pane = listing or view.collect
    local paneFixed = pane ~= nil and type(pane.FixedHeight) == "function"
        and pane:FixedHeight() or 0
    local around = S.stackedAround(view)
    local room = listing == nil and pane ~= nil and pane.inboxState == "empty"
    -- The plan list and the pane, the gap before each, and the room's own while it stands.
    local rest = height - around - (room and 3 or 2) * SECTION_GAP
    local lists = rest - paneFixed
    local inboxEmpty = listing == nil and pane ~= nil and pane.inboxState ~= nil
    local inboxMin = inboxEmpty and S.INBOX_STATE_MIN or INBOX_LIST_MIN
    local cap = inboxEmpty and (lists - inboxMin) or math.floor(lists * 0.45)
    local plan = math.min(S.listNeed(view, 1), cap)
    if plan < FIT_LIST_MIN then plan = FIT_LIST_MIN end
    if lists - plan < INBOX_LIST_MIN then plan = math.max(FIT_LIST_MIN, lists - INBOX_LIST_MIN) end
    spec.height = plan
    -- One fill child at a time: the pane, or the room between an empty mailbox and the bar.
    local inbox = view.inboxSpec
    if inbox ~= nil and listing == nil then
        inbox.min = paneFixed + INBOX_LIST_MIN
        inbox.fill = (not room) or nil
        inbox.height = room and (paneFixed + inboxMin) or nil
    end
    if view.historySpec ~= nil then
        view.historySpec.min = paneFixed + INBOX_LIST_MIN
        view.historySpec.fill = listing ~= nil or nil
    end
    S.standRoom(view, room)
end

-- The Opened or Sent list where it stands in the inbox pane's place, else nil.
function S.mailListing(view)
    local kind = view.mailList
    if (kind == "opened" or kind == "sent") and view.mailHistory ~= nil then
        return view.mailHistory
    end
    return nil
end

-- Which list the Mail tab shows, read from the mailbox: away from one the inbox pane
-- has nothing to say, so the tab opens on the Opened list; at one, on the mailbox pane.
-- Re-read only when the mailbox opens or closes, so a chip picked by hand holds while its
-- state stands: the opening brings the mailbox pane whatever showed, the closing hands
-- only the mailbox pane back to Opened. Answers whether the list changed.
function S.deriveMailList(view)
    if view.mailHistory == nil then return false end
    local open = mailboxOpen()
    if view.mailboxWas == open then return false end
    local first = view.mailboxWas == nil
    view.mailboxWas = open
    local kind = view.mailList
    if open then
        kind = "mailbox"
    elseif first or view.mailList == "mailbox" or view.mailList == nil then
        kind = "opened"
    end
    if kind == view.mailList then return false end
    view.mailList = kind
    return true
end

-- Show the list `view.mailList` names in the inbox pane's place, the chips on both panes
-- saying which.
function S.showMailList(view)
    local listing = S.mailListing(view)
    call(view.collect, listing and "Hide" or "Show")
    if view.mailHistory ~= nil then
        call(view.mailHistory, listing and "Show" or "Hide")
        if listing then
            listing:SetKind(view.mailList)
            listing:Refresh()
        end
    end
    local kinds = view.collect and view.collect.kinds or nil
    if kinds ~= nil then kinds:Select(listing and view.mailList or "mailbox", true) end
end

-- The room an empty mailbox leaves over the bar: the stack's fill child while it stands,
-- and out of the stack's walk otherwise (a shown frame the stack never anchors).
function S.standRoom(view, on)
    if view.roomSpec ~= nil then view.roomSpec.fill = on or nil end
    call(view.room, on and "Show" or "Hide")
end

local function reflow(view)
    local stack = view.stack
    if stack == nil then return end
    stack:Reflow()
    if view.planStack ~= nil then view.planStack:Reflow() end
    if view.localPane ~= nil then call(view.localPane, "Reflow") end
    if view.collect ~= nil and view.collect.stack ~= nil then view.collect.stack:Reflow() end
end

-- The row a section should move on to once `fromKey` is done: the next one in
-- display order a press can work.
local function nextRow(self, view, fromKey, sequence)
    local provider = view.provider
    if provider == nil then return nil end
    local after = false
    for _, row in ipairs(provider.rows) do
        if after then
            -- The plain reading (no view): the list moves on to a row a press can
            -- work, and the stack a run is moving is one.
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

-- The Mail section's search box goes with its task list: shown only while that list is on
-- screen and filterable (the inbox list has no search); the count line runs to the box
-- while it stands and to the row's end otherwise.
function S.placeMailSearch(view, shown)
    local list = view.list
    local search = list and list.search or nil
    if search == nil then return end
    shown = shown and type(list.IsFilterable) == "function" and list:IsFilterable() or false
    call(search, shown and "Show" or "Hide")
    local meta = view.meta
    local row = view.container and view.container.titleRow or nil
    if meta == nil or row == nil or view.metaToSearch == shown then return end
    view.metaToSearch = shown
    local heading = view.heading
    call(meta, "ClearAllPoints")
    call(meta, "SetPoint", "LEFT", heading or row, heading and "RIGHT" or "LEFT", META_GAP, 0)
    if shown then
        call(meta, "SetPoint", "RIGHT", search, "LEFT", -META_GAP, 0)
    else
        call(meta, "SetPoint", "RIGHT", row, "RIGHT", 0, 0)
    end
end

-- The state a section's last paint drew, or nil where it has never been opened.
BBB._seams.LogisticsRenderedState = function(sectionId)
    local view = views[sectionId]
    return view and view.state or nil
end

--- A store a section reads changed with no client event to say so (a slash command):
--- the section repaints now while it is on screen, else the moment it shows.
function BBB:LogisticsSectionChanged(sectionId)
    local view = views[sectionId]
    if view == nil or view.container == nil then return false end
    if onScreen(view.container) then return self:RefreshLogisticsSection(sectionId) end
    view.dirty = true
    return false
end

--- Repaint one section from the plan as it reads RIGHT NOW. Safe to call on any
--- build: a section the player has never opened has no view and answers false.
function BBB:RefreshLogisticsSection(sectionId)
    local view = views[sectionId]
    if view == nil or view.container == nil then return false end
    view.dirty = false

    -- The lazy families knock on their registry doors first, so a fresh session's rows
    -- read the adapters that ship rather than `adapter_unsupported`.
    ask(self, "EnsureActionAdapters")

    -- ONE walk per paint: the rows are read once and handed to the state, to the
    -- provider, to the meta line and to the receipts. Reading a row calls the plan
    -- choke, so four readers would be four times the login paint's cost.
    local rows = self:LogisticsRows(sectionId) or {}
    local state, detail, total = self:LogisticsState(sectionId, rows)
    view.state = state
    local snapshot = planSnapshot(self)
    local sequence = snapshot and snapshot.planSequence or nil
    local pending = S.pendingRows(self, rows, sequence)
    local tabbed = TABBED[sectionId]
    if tabbed then
        resolveTab(self, view, rows, pending)
        applyTab(view)
    end

    -- A ready section says nothing, except the Warehouse's banner for a player with rules.
    -- The run steps are built once from this paint's rows and shared by banner and press.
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
    if sectionId == "warehouse" then own = warehouseBanner(self, state, rows, runSteps) end
    if sectionId == "mail" and STATE_VARIANT[state] ~= nil and state ~= "loading" then
        own = S.mailPlanNone(self, state)
    end
    -- A tabbed section says a state that replaces its list in the plan pane's own
    -- state view, where the list stood (`S.paintPlanState`), and nowhere else.
    if tabbed and STATE_VARIANT[state] ~= nil then own = false end
    -- The section's headline says what the player can act on. Two states have
    -- nothing to say there: a ready list, and the shipped default's "nobody has
    -- confirmed this yet", which is the bar's hover (`S.notVerifiedHover`) rather than
    -- a line over every list on every flavor.
    local quiet = state == "ready" or state == "not-verified"
    -- The shipped default (not-verified) still headlines its blocked rows: every evidence
    -- cell ships false. View-only; the state and its receipts stay as they are.
    if state == "not-verified" then
        local refused, outOf = S.refusedRows(rows)
        if refused > 0 then
            text = self:LogisticsStateText(sectionId, "blocked", refused, outOf)
            quiet = false
        end
    end
    if own ~= nil then
        -- false: the Warehouse has nothing to say right now, and neither does the state.
        say(view.banner, own or nil)
    else
        say(view.banner, (not quiet) and text or nil)
    end

    -- A refusal the bar read for a row belongs to the task list it was read under.
    if view.refusedSequence ~= sequence then
        view.refused, view.refusedSequence = nil, sequence
    end
    -- The stack a Move all run is moving now, marked on its row: read off the run's own
    -- snapshot, display only; each stack's settle repaints this.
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
        -- Counts, never copper (tier (iii)), of the rows still to do. The Mail
        -- section's inbox count joins it in `RefreshMailCollect`, from the one inbox
        -- walk that repaint makes. A state that replaces the list has no rows to count,
        -- and "0 to send" beside "no task list has arrived" would be a count of nothing.
        if tabbed and view.tab == tabbed.localTab and view.localPane ~= nil then
            view.metaBase = call(view.localPane, "MetaText")
        else
            view.metaBase = STATE_VARIANT[state] == nil
                and self:LogisticsFooterText(sectionId, pending) or nil
        end
        view.meta:SetUntrusted(view.metaBase)
    end

    if snapshot ~= nil then
        recordShown(self, snapshot, rows)
        if state == "adapter-off" then
            recordFamilyBlock(self, snapshot, sectionId, "adapter_disabled", rows)
        elseif state == "not-verified" then
            recordFamilyBlock(self, snapshot, sectionId, "adapter_unsupported", rows)
        end
    end

    -- The four states that replace the list. Three sections pin them through the
    -- shell's own state view; the Mail section says them in its banner instead and
    -- hides only its plan half, because its inbox pane works with no plan at all.
    local replaced = STATE_VARIANT[state] ~= nil
    local win = view.window
    -- The state pinned with a Reload press, re-pinned on the fight's edges (below).
    view.reloadPin = nil
    if sectionId == "mail" or tabbed then
        for _, part in ipairs({ view.list, view.bar }) do
            call(part, replaced and "Hide" or "Show")
        end
        -- After the provider above: a list shows its box again whenever it is handed
        -- a new one. A tabbed section's box is the tab's (`applyTab`).
        if sectionId == "mail" then S.placeMailSearch(view, not replaced) end
        if tabbed then S.paintPlanState(self, view, replaced and state or nil, detail, total) end
        if win ~= nil and type(win.ClearSectionState) == "function" then
            pcall(win.ClearSectionState, win, sectionId)
        end
    elseif win ~= nil then
        local variant = STATE_VARIANT[state]
        if variant ~= nil and type(win.SetSectionState) == "function" then
            -- A list the desktop app delivers loads at once with a reload, offered as a
            -- press (none on a standalone install, nor before the game's clock answers).
            -- In a fight it is greyed and the line under it says so, until the fight
            -- ends (`S.syncReloadPins`).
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
            if sectionId == "destroy" and state ~= "loading" then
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
                view.reloadPin = { variant = variant, model = model }
            end
            pcall(win.SetSectionState, win, sectionId, variant, model)
        elseif type(win.ClearSectionState) == "function" then
            pcall(win.ClearSectionState, win, sectionId)
        end
    end

    -- The selection: a key the plan no longer carries is dropped, a finished row
    -- moves on to the next one, and the list's highlight follows either way.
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
    if row == nil or row.blocked then
        clearDetail(view)
    else
        paintDetail(self, view, row)
    end
    if view.note ~= nil then
        local note = nil
        if not replaced then
            -- Under Move all the bar speaks for the whole list, so a selected row the list
            -- cannot move says why here: its badge names the reason, this line the sentence.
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

    -- The local tab repaints with its section while it is the one on screen; the
    -- other repaints when the player turns to it.
    if tabbed and view.tab == tabbed.localTab and view.localPane ~= nil then
        call(view.localPane, "Refresh")
        -- The tab's own count, read after the repaint that counted it.
        if view.meta then
            view.metaBase = call(view.localPane, "MetaText")
            view.meta:SetUntrusted(view.metaBase)
        end
    end
    -- A list shows its search box again whenever it is handed its provider, so the
    -- tab's panes are applied once more last: only the tab on screen keeps a box.
    if tabbed then applyTab(view) end

    -- The inbox pane repaints with its section, and only ever with its own section:
    -- it reads the client's mailbox rather than the plan, so a warehouse repaint has
    -- nothing to say about it. The mailbox opening or closing picks the tab's list first.
    if sectionId == "mail" and S.deriveMailList(view) then S.showMailList(view) end
    if view.collect ~= nil then self:RefreshMailCollect() end
    reflow(view)
    return true
end

refreshSection = function(self, sectionId) return self:RefreshLogisticsSection(sectionId) end

--- Select (or deselect, with nil) a row in a section, and repaint: the only path that
--- puts a money region on screen.
function BBB:SelectLogisticsRow(sectionId, key)
    if KIND_OF_SECTION[sectionId] == nil then return false end
    local sequence = self:LogisticsPlanSequence()
    S.setSelected(sectionId, key, sequence)
    self:RefreshLogisticsSection(sectionId)
    return true
end

--- Turn a tabbed section to one of its tabs ("moves"/"rules" on the Warehouse,
--- "history"/"plan" on the Vendor) and repaint it. The bank dock's "Edit rules" press
--- reaches the Rules tab through this. Answers whether the tab exists. `opts.hold`: the
--- tab holds only while the section stays on screen (the merchant dock's press), and
--- the section's own choice, or the player's own pick, is back once it is left.
function BBB:SelectLogisticsTab(sectionId, tab, opts)
    local tabbed = TABBED[sectionId]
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

--- Show the Mail section's inbox ("mailbox") or one of the character's own lists of mail
--- ("opened", "sent") in its place. Answers false for any other word, or for a list a
--- build without MailHistory.lua cannot show.
function BBB:SelectMailList(kind)
    if kind ~= "mailbox" and kind ~= "opened" and kind ~= "sent" then return false end
    local view = views.mail
    if view == nil then return false end
    if kind ~= "mailbox" and view.container ~= nil and view.mailHistory == nil then
        return false
    end
    view.mailList = kind
    if view.container ~= nil then
        S.showMailList(view)
        reflow(view)
        if kind == "mailbox" then self:RefreshMailCollect() end
    end
    return true
end

--- The Warehouse's own door onto its tabs (Warehouse.lua's dock calls it).
function BBB:SelectWarehouseTab(tab)
    return self:SelectLogisticsTab("warehouse", tab)
end

-- ── Observation: what the client did, one frame after it said so ────────────
-- The adapters' listeners set flags on the client's events; this reads the outcome one
-- frame later, settles the confirm press once, and repaints. One look per frame and only
-- at what is on screen (an off-screen section is marked dirty). No path leads from an
-- event to a commit: only a player's click reaches the controls' scripts.

local OBSERVED_EVENTS = {
    "BAG_UPDATE_DELAYED", "MERCHANT_SHOW", "MERCHANT_CLOSED", "MERCHANT_UPDATE",
    "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
    "MAIL_INBOX_UPDATE", "MAIL_SEND_SUCCESS", "MAIL_SUCCESS", "MAIL_FAILED", "CLOSE_INBOX_ITEM",
    "SECURE_TRANSFER_CONFIRM_SEND_MAIL", "SECURE_TRANSFER_CANCEL",
    "SECURE_TRANSFER_CONFIRM_TAKE_MAIL_MONEY",
    "CURRENT_SPELL_CAST_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
}

-- The one section an event can change, where it is one; an event absent here (the
-- bags, combat) can change all four. An inbox update storm repaints the Mail section
-- and nothing else.
local EVENT_SECTION = {
    MERCHANT_SHOW = "vendor", MERCHANT_CLOSED = "vendor", MERCHANT_UPDATE = "vendor",
    BANKFRAME_OPENED = "warehouse", BANKFRAME_CLOSED = "warehouse",
    MAIL_SHOW = "mail", MAIL_CLOSED = "mail", MAIL_INBOX_UPDATE = "mail",
    MAIL_SEND_SUCCESS = "mail", MAIL_SUCCESS = "mail", MAIL_FAILED = "mail",
    CLOSE_INBOX_ITEM = "mail",
    SECURE_TRANSFER_CONFIRM_SEND_MAIL = "mail", SECURE_TRANSFER_CANCEL = "mail",
    SECURE_TRANSFER_CONFIRM_TAKE_MAIL_MONEY = "mail", CURRENT_SPELL_CAST_CHANGED = "destroy",
}

local observePending = false
local observeFn

-- The mapped widget result for an adapter's outcome word.
local SETTLE_RESULT = {
    confirmed = "confirmed", failed = "failed", unknown = "unknown", cancelled = "cancelled",
}

-- Whether a settled vendor purchase finished its task: the adapter's own running
-- total (`VendorBuySettle` leaves it on the record) against the task's quantity. One
-- press's arrival is one lot, and a lot is the whole task only when the merchant's
-- ceiling let one purchase cover it.
local function vendorBuyComplete(prepared)
    local progress = type(prepared) == "table" and prepared.progress or nil
    if type(progress) ~= "table" then return false end
    local want = tonumber(progress.requestedQty) or 0
    return want > 0 and (tonumber(progress.qty) or 0) >= want
end

-- Whether a settled plan move finished its task, on the same measure: a plan task is
-- a route over as many stacks as it takes, and `MoveSettleOutcome` leaves the running
-- total on the record. A record without one (a rule's move, never ticked) is one
-- stack and complete.
local function moveComplete(prepared)
    if type(prepared) ~= "table" or type(prepared.progress) ~= "table" then return true end
    return vendorBuyComplete(prepared)
end

-- The sentence a settled vendor lot leaves on the state line: bought, and — where the
-- lot fell short of its task — how many are still to buy.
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
    -- The press that made THIS call: a remount since (a mechanism that moved) has put
    -- another one on the bar, and the outcome belongs to the one that was clicked.
    local primary = flight.primary or view.primary
    local outcome
    if flight.family == "move" then
        outcome = ask(self, "MoveSettleOutcome", flight.prepared)
        if ask(self, "MovePending") ~= nil then return false end
    elseif flight.family == "vendor_buy" then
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
            -- The press's part ends at the hand-off (staged on Blizzard's Send, or a
            -- transfer confirmation), so it settles here; the send's outcome is drawn when
            -- the adapter's window closes.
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
                -- News to the section, though the send itself is still open.
                return true
            end
            return false
        end
        outcome = state.outcome
    end
    flight.done = true
    local result = SETTLE_RESULT[outcome] or "unknown"
    if not flight.handed then call(primary, "Settle", result, outcome == "failed" and "interrupted" or nil) end
    if result == "unknown" then S.watchLate(view, flight) end
    -- The family's own sentence under the title the widget gave the outcome.
    local sentence, kind = nil, nil
    if outcome == "confirmed" then
        kind = "done"
        if flight.family == "move" then
            sentence = BAR_TEXT.moved
        elseif flight.family == "vendor_buy" then
            sentence = vendorBuySentence(flight.prepared)
        elseif flight.family == "destroy" then
            sentence = function() return ask(self, "DestroyProgressText", flight.taskUid) end
        elseif flight.family == "mail" then
            sentence = function() return ask(self, "MailSendOutcomeText", "confirmed") end
        end
    elseif outcome == "failed" then
        kind = "disarmed"
        if flight.family == "move" then
            sentence = BAR_TEXT.notMoved
        elseif flight.family == "vendor_buy" then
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
    -- A finished task is ticked for the session and the list moves on.
    if outcome == "confirmed" then
        local complete = true
        if flight.family == "destroy" then
            local progress = ask(self, "DestroyProgress", flight.taskUid)
            complete = type(progress) == "table" and progress.requestedQty > 0
                and progress.qty >= progress.requestedQty
        elseif flight.family == "vendor_buy" then
            complete = vendorBuyComplete(flight.prepared)
        elseif flight.family == "move" then
            complete = moveComplete(flight.prepared)
        end
        local ruled = type(flight.prepared) == "table" and flight.prepared.origin == "local"
        if complete and flight.rowKey ~= nil and not ruled then
            self:SetLogisticsTick(flight.rowKey, true, self:LogisticsPlanSequence())
            view.advanceFrom = flight.rowKey
        end
    end
    return true
end

-- A guided row's confirmed observation, recorded once: the family's settle, the bar's
-- sentence, and the tick that moves a finished plan task's list on.
function S.settleGuided(self, view, baseline, family)
    local calls = GUIDED_OBSERVE[family]
    ask(self, calls.settle, baseline.prepared)
    local complete, sentence = true, BAR_TEXT.moved
    if family == "destroy" then
        local progress = ask(self, "DestroyProgress", baseline.taskUid)
        complete = type(progress) == "table" and progress.requestedQty > 0
            and progress.qty >= progress.requestedQty
        view.destroyStale = true
        sentence = function() return ask(self, "DestroyProgressText", baseline.taskUid) end
    elseif family == "vendor_buy" then
        -- The attempted purchase's own measure (`settleFlight`): the task's running
        -- total against the quantity it asks for.
        complete = vendorBuyComplete(baseline.prepared)
        sentence = vendorBuySentence(baseline.prepared)
    elseif family == "move" then
        -- A plan task's route, on the same measure: the stack the player dragged may
        -- be one of several.
        complete = moveComplete(baseline.prepared)
    elseif family == "mail" then
        -- One mail is the whole task.
        sentence = function() return ask(self, "MailSendOutcomeText", "confirmed") end
    end
    -- Part of a task is still the player's move: a lot short of a purchase says what is
    -- left, and a destroy or a drag keeps its own instruction (the count is the row's
    -- context note). Only the go that finishes the task says Done.
    local ident = baseline.ident or baseline.taskUid
    if complete then
        remember(view, ident, "done", sentence)
    elseif family == "vendor_buy" then
        remember(view, ident, "guided", sentence)
    else
        view.said = nil
    end
    -- A rule's route stays on the list until the rule wants nothing more, which the
    -- next reading says by itself; only a plan task is ticked done for the session.
    local ruled = type(baseline.prepared) == "table" and baseline.prepared.origin == "local"
    if complete and not ruled then
        self:SetLogisticsTick(baseline.rowKey, true, self:LogisticsPlanSequence())
        view.advanceFrom = baseline.rowKey
    end
    return true
end

-- The guided rows the player works by hand: the family's bag diff says when the stack
-- landed, went or arrived, and the list moves on. Only a confirmed observation records.
local function observeGuided(self, view)
    local baseline = view.baseline
    if baseline == nil then return false end
    -- The addon's own button, not the guided row: a reading from the guided row would
    -- count its call's lot again.
    if view.mechanism ~= "player-executes" then
        view.baseline = nil
        return false
    end
    local family = view.family
    local calls = GUIDED_OBSERVE[family]
    if calls == nil then return false end
    local outcome, detail = ask(self, calls.observe, baseline.prepared)
    if outcome ~= "confirmed" then
        -- A reading the row cannot own — its context gone, its window past, the bags
        -- moved by something that was not the player's action for this task — is
        -- dropped rather than carried, and the repaint this answer asks for arms a
        -- fresh one over the bags as they now read.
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

-- A task-list mail the player sent from the guided row: from the press until the mailbox
-- answers it, the send is the row's whatever the player reads meanwhile. The row's reading
-- is held apart from the baseline (`S.lookSent`), which a repaint over the emptied bags, a
-- change of row or section, or a shut window would drop.
function S.holdSent(self, view)
    local held = view.baseline
    if view.sent ~= nil or held == nil or view.sectionId ~= "mail" then return end
    local outcome, detail = ask(self, "MailSendGuidedObserve", held.prepared)
    if outcome == "confirmed" or (type(detail) == "table" and detail.pending == true) then
        view.sent = held
    end
end

-- The held send, read again: the mailbox's confirmation settles the row once, and any
-- other answer (a refusal, another mail, the visit's end) lets it go. Answers whether the
-- section has news.
function S.lookSent(self, view)
    local sent = view.sent
    if sent == nil then return false end
    local outcome, detail = ask(self, "MailSendGuidedObserve", sent.prepared)
    if outcome ~= "confirmed" then
        if type(detail) == "table" and detail.pending == true then return false end
        view.sent = nil
        return true
    end
    view.sent = nil
    if view.baseline ~= nil and view.baseline.prepared == sent.prepared then
        view.baseline = nil
    end
    return S.settleGuided(self, view, sent, "mail")
end

-- A purchase the game never answered (`S.watchLate`), read again: the lot that has since
-- arrived is credited by the adapter, the press's unknown latch is lifted by that same
-- reading, and a finished task moves the list on. Wherever the section is: it closes a
-- call this addon made from the player's own press.
function S.lookLate(self, view)
    local late = view.late
    if late == nil then return false end
    local outcome = ask(self, "VendorBuyLateSettle", late.prepared)
    if outcome == "unknown" then return false end
    view.late = nil
    if outcome ~= "confirmed" then return false end
    if type(UI.ClearUnknownLatch) == "function" then pcall(UI.ClearUnknownLatch, late.taskUid) end
    -- Only the lot that finishes the task says Done; part of one says what is left. Said on
    -- the purchase's own row, whose press the latch held in review stands down so the
    -- repaint arms it afresh; another row the player reads since keeps its bar and review.
    local complete = vendorBuyComplete(late.prepared)
    if view.armedKey == late.rowKey then
        if primaryPhase(view.primary) == "review" then call(view.primary, "Disarm") end
        remember(view, late.taskUid, complete and "done" or "guided",
            vendorBuySentence(late.prepared))
    end
    if complete and late.rowKey ~= nil then
        self:SetLogisticsTick(late.rowKey, true, self:LogisticsPlanSequence())
        view.advanceFrom = late.rowKey
    end
    return true
end

-- Whether the window was shut on this section with a guided row's hand-off standing: the
-- player closed it to work in the game's own bags, merchant or mailbox, and the row they
-- were reading is still theirs. Only a family whose adapter arms its own hand-off (the
-- player's cast, a merchant offering the item, the press on Send) can tell its action
-- from anything else that moved the bags meanwhile; a drag cannot, and another section
-- chosen in an open window hands the row back.
function S.shutOnRow(view)
    local calls = view.baseline ~= nil and GUIDED_OBSERVE[view.family] or nil
    if calls == nil or calls.arm == nil then return false end
    local win = view.window
    if type(win) ~= "table" or type(win.Section) ~= "function" then return false end
    local ok, section = pcall(win.Section, win)
    return ok and section == view.sectionId and not onScreen(win)
end

-- The section's nav badge, re-read while the window is on screen: it reads the plan and
-- the host windows, so it moves while the player looks at another section.
local function announceBadge(sectionId)
    if type(UI.RefreshSectionBadge) ~= "function" or type(UI.WindowFrame) ~= "function" then
        return
    end
    local ok, win = pcall(UI.WindowFrame)
    if ok and onScreen(win) then pcall(UI.RefreshSectionBadge, sectionId) end
end
-- Published on S for the bar's refusal note, which is defined above this point.
S.announceBadge = announceBadge

observeFn = function()
    observePending = false
    -- The mailbox dock's look, taken with the sections': it is painted by the Mail
    -- section's own repaint where that runs in this pass (`fresh`), and on its own
    -- where the window is shut or showing another section.
    local dock = S.mailDock
    local dockLooks = dock ~= nil and dock.looks == true
    if dock ~= nil then dock.looks, dock.fresh = nil, nil end
    for _, sectionId in ipairs(SECTIONS) do
        local view = views[sectionId]
        -- Read before the section's own look clears it: the badge follows the event
        -- whether or not the section was ever built.
        local concerned = view ~= nil and view.looks
        if view ~= nil and view.container ~= nil then
            -- A settle or a player's own finished drag is news to its section
            -- whichever event carried it; otherwise only the sections an event
            -- concerned are looked at again.
            local settled = settleFlight(BBB, view)
            settled = S.lookLate(BBB, view) or settled
            S.holdSent(BBB, view)
            settled = S.lookSent(BBB, view) or settled
            local shown = onScreen(view.container)
            local observed = false
            if shown or S.shutOnRow(view) then
                observed = observeGuided(BBB, view)
            else
                -- OFF SCREEN, NOTHING IS OBSERVED: a guided row the player moved away
                -- from has handed nothing over, so its reading goes, and the section arms
                -- a fresh one when it shows (`S.shutOnRow` is the one exception). A settle
                -- is different — it closes a call this addon made from the player's own
                -- press — and runs wherever it is.
                view.baseline = nil
            end
            local looks = view.looks or settled or observed
            view.looks = nil
            if looks then
                -- The section on screen repaints from what the client now says; one
                -- off screen is marked, and repaints the moment it shows.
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
    if dockLooks and not dock.fresh then S.refreshMailDock(BBB) end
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

-- A Collect all run took or settled a mail: the inbox panes look again one frame later,
-- as on the mailbox's own events.
function S.collectRunMoved()
    local view = views.mail
    if view ~= nil then view.looks = true end
    if S.mailDock ~= nil then S.mailDock.looks = true end
    return scheduleObserve()
end

local observeListener = nil

-- A destroy press stopped in review under the combine step: the player's bag update
-- clears that review, so the next paint re-reads the stacks instead of holding a
-- sentence the combine made false. No client call; the next press is the player's.
function S.clearCombineStop(view)
    if view == nil or view.combineStop == nil then return false end
    view.combineStop = nil
    view.destroyStale = true
    if primaryPhase(view.primary) == "review" then call(view.primary, "Disarm") end
    return true
end

-- Every section whose pinned state offers the Reload press, re-pinned greyed for the
-- fight or handed back after it, on the edge itself: a hidden section's observe pass
-- would only mark it dirty.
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
        -- The destroy row's own reading is re-taken once the bags or the combat
        -- state moved; nothing else changes what its prepare would answer.
        if event == "BAG_UPDATE_DELAYED" or event == "PLAYER_REGEN_ENABLED"
            or event == "PLAYER_REGEN_DISABLED" then
            local destroy = views.destroy
            if destroy ~= nil then destroy.destroyStale = true end
            if event == "BAG_UPDATE_DELAYED" then S.clearCombineStop(destroy) end
        end
        -- The fight's own edge, ahead of the lockdown (`S.fighting`).
        if event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
            S.fighting = event == "PLAYER_REGEN_DISABLED"
            S.syncReloadPins()
        end
        local only = EVENT_SECTION[event]
        for _, sectionId in ipairs(SECTIONS) do
            local view = views[sectionId]
            if view ~= nil and (only == nil or only == sectionId) then view.looks = true end
        end
        -- The mailbox dock looks only on the mailbox's own events: the bags move with
        -- every mail collected, and the inbox update that follows is the one that
        -- changes what the dock lists.
        if only == "mail" and S.mailDock ~= nil then S.mailDock.looks = true end
        -- Except while mail waits for room in the bags: room is what frees it.
        if event == "BAG_UPDATE_DELAYED" and S.mailDock ~= nil and S.mailDock.roomHeld then
            S.mailDock.looks = true
        end
        -- A client event is a reason to LOOK, one frame later, when every adapter's
        -- own listener has set its flags; never a reason to act.
        scheduleObserve()
    end)
    -- Each registration is its own pcall: `RegisterEvent` RAISES on an event this
    -- client does not publish, and one protected block would lose the survivors.
    for _, event in ipairs(OBSERVED_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    observeListener = frame
    return frame
end
-- Published on S for the mailbox dock's build, which is defined above this point.
S.ensureObserveListener = ensureObserveListener

-- ── The registration seam ───────────────────────────────────────────────────

local function buildSection(self, sectionId, container, win)
    local view = views[sectionId]
    view.container, view.window, view.sectionId = container, win, sectionId
    if not widgetsReady() then return true end

    local stack = UI.Stack(container, {
        gap = "sm",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } },
    })
    if stack == nil then return true end
    container.stack, view.stack = stack, stack
    -- A section that went dirty while off screen repaints the moment it shows.
    call(stack, "SetScript", "OnShow", function()
        if view.dirty then BBB:RefreshLogisticsSection(sectionId) end
    end)

    -- The title row: the section's name (in the title face UI.SectionHeader uses), its
    -- counts, and the list's search box.
    local titleRow = UI.Frame(stack, { height = TITLE_HEIGHT })
    container.titleRow = titleRow
    container.heading = UI.Label(titleRow, {
        font = "title", color = "text.hi",
        point = { "LEFT", titleRow, "LEFT", 0, 0 },
    })
    if container.heading then
        local text = TAB_TEXT[sectionId]
        if text then container.heading:SetResolver(text) end
    end
    view.heading = container.heading

    -- A TABBED section (the Warehouse and the Vendor) puts a tab row under the title
    -- and a BODY that fills the rest; the plan's banner, list, detail and bar go in a
    -- pane of their own inside it, beside the local tab another file builds.
    local tabbed = TABBED[sectionId]
    local planParent = stack
    local searchParent, searchPoint = titleRow, { "RIGHT", titleRow, "RIGHT", 0, 0 }
    if tabbed then
        local tabRow = UI.Frame(stack, { height = TAB_ROW_HEIGHT })
        container.tabRow, view.tabRow = tabRow, tabRow
        if type(UI.TabBar) == "function" then
            local tabs = {}
            for _, id in ipairs(tabbed.order) do
                local caption = ask(self, tabbed.textMethod, tabbed.captions[id])
                tabs[#tabs + 1] = { id = id, key = tabbed.keys[id], fallback = caption or id }
            end
            -- The bar selects a tab as it is built, and that selection is not the
            -- player's: it is ignored, so `resolveTab` picks the section's own starting
            -- tab (the Warehouse's Rules tab for a player with no rule yet).
            view.mirroringTab = true
            container.tabs = UI.TabBar(tabRow, {
                tabs = tabs, tabWidth = TABBED_TAB_WIDTH, fit = true,
                width = #tabs * TABBED_TAB_WIDTH + (#tabs - 1) * 4,
                selected = view.tab or (sectionId == "vendor" and tabbed.localTab or nil),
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
            gap = "sm",
            point = { { "TOPLEFT", body, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0 } },
        })
        container.planPane, view.planStack = plan, plan
        planParent = plan or body
        searchParent, searchPoint = tabRow, { "RIGHT", tabRow, "RIGHT", 0, 0 }
        -- The plan pane's own state view (`S.paintPlanState`): over the whole pane,
        -- centred, while a state replaces the list, the bar and the banner's line. On
        -- the pane but not in its stack, so it goes with the pane when the other tab
        -- is chosen and takes no slot from the rows it stands in for.
        if plan ~= nil and type(UI.StateView) == "function" then
            container.planState = UI.StateView(plan, {
                placement = "center",
                point = { { "TOPLEFT", plan, "TOPLEFT", 0, 0 },
                    { "BOTTOMRIGHT", plan, "BOTTOMRIGHT", 0, 0 } },
            })
            view.planState = container.planState
            call(view.planState, "Hide")
        end
    end

    -- The banner: one state sentence (two lines at most), empty and taking no room
    -- while the section is ready. A block rather than a state view because five of
    -- the nine states leave the list on screen, and a state view would have hid it.
    container.banner = UI.TextBlock(planParent, { maxLines = 2, font = "body",
        color = "text.mid" })
    view.banner = container.banner

    -- Who sizes the list: in every section but Mail it is the stack's fitted fill child,
    -- sized via UI.List's SetListSize seam to its rows, at most the room; Mail's is a
    -- fixed-height child (`mailSplit`) that follows its frame.
    container.list = UI.List(planParent, {
        height = 160, sectionId = sectionId,
        -- A tabbed section's box is the width its local tab's is (Warehouse.lua's
        -- Rules, VendorHistory.lua's History): the two share one place on the tab row,
        -- and a box that changed width with the tab read as two controls.
        search = true, searchParent = searchParent,
        searchWidth = tabbed and S.TABBED_SEARCH_WIDTH or SEARCH_WIDTH,
        searchPoint = searchPoint,
        -- A search that matched nothing says so and offers Clear search, where the
        -- section's own "nothing here yet" over a filtered list was untrue.
        noMatchState = true,
        -- The list announces a selection by handing back ITSELF (UI/List.lua's
        -- `announceSelection`), so the ids are read off it rather than expected as
        -- an argument — and they are ORDINALS, which the provider maps back to the
        -- row's own key.
        onSelectionChanged = function(list)
            if view.mirroring then return end
            local ordinal
            if type(list) == "table" and type(list.Selection) == "function" then
                local ok, ids = pcall(list.Selection, list)
                if ok and type(ids) == "table" then ordinal = ids[1] end
            end
            local row = ordinal ~= nil and view.provider
                and view.provider:RowAtOrdinal(ordinal) or nil
            self:SelectLogisticsRow(sectionId, row and row.key or nil)
        end,
    })
    view.list = container.list
    -- The search hint is the kit's (UI.SearchBox). A search changes the Mail and Destroy
    -- sections' splits (each follows the row count), so the list paints now and the
    -- section re-flows over what it shows.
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

    -- The counts run to the search box where it shares the title row, and to the
    -- row's own end where a tab row carries it.
    local metaRight = (not tabbed) and container.list and container.list.search or nil
    container.meta = UI.Label(titleRow, {
        font = "small", color = "text.mid", justify = "RIGHT",
        point = { { "LEFT", container.heading or titleRow,
                container.heading and "RIGHT" or "LEFT", META_GAP, 0 },
            { "RIGHT", metaRight or titleRow, metaRight and "LEFT" or "RIGHT",
                metaRight and -META_GAP or 0, 0 } },
    })
    view.meta = container.meta

    if sectionId ~= "warehouse" then
        container.detail = buildDetail(planParent)
        view.detail = container.detail
        if view.detail then clearDetail(view) end
    else
        -- The warehouse carries no money on the wire, so its row has no detail pane;
        -- the note line says what the last sync saw of the move's two ends.
        container.note = UI.TextBlock(planParent, { maxLines = 2, font = "small",
            color = "text.mid" })
        view.note = container.note
    end

    -- The inbox pane, on the MAIL section alone: it is the only section with a
    -- mailbox, and building it on the other three would put three dead panes in the
    -- tree the price fence walks.
    if sectionId == "mail" then
        container.collect = buildCollect(self, stack)
        view.collect = container.collect
        if view.collect then clearCollectCharge(view.collect) end
    end

    -- The action bar, at the foot.
    container.bar = UI.ActionBar(planParent, { family = familyOf(sectionId, nil) })
    view.bar = container.bar
    if view.bar ~= nil then
        local slots = view.bar.slots
        -- A skip lets go of a review standing over the row it skips: the repaint leaves
        -- a standing review alone, and the click's re-check never reads a task skip, so
        -- that review's next click would act on the task just skipped.
        local function dropReview()
            if primaryPhase(view.primary) == "review" then call(view.primary, "Disarm") end
        end
        -- The task skip touches that task alone: the item stays on every other list.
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
            kind = "ghost", width = PRESS_WIDTH.skip,
            key = "LOGISTICS_SKIP_TASK", fallback = "Skip this task",
            onClick = function() pressTaskSkip(true) end,
        })
        view.unskipTask = UI.Button(slots.tertiary, {
            kind = "ghost", width = PRESS_WIDTH.undo,
            key = "LOGISTICS_SKIP_TASK_UNDO", fallback = "Stop skipping this task",
            onClick = function() pressTaskSkip(false) end,
        })
        view.skip = UI.Button(slots.tertiary, {
            kind = "ghost", width = PRESS_WIDTH.skip,
            key = "LOGISTICS_SKIP_ALWAYS", fallback = "Skip this item in every task",
            onClick = function()
                local row = view.provider and view.armedKey
                    and view.provider:RowFor(view.armedKey) or nil
                local item = soleItem(row)
                if item ~= nil then
                    -- A press past the list's bound is refused, and the player is told
                    -- so in the chat window, where the list itself reads out (`/bbb
                    -- logistics ignored`): the row stays unskipped, which alone would
                    -- look like a press that did nothing.
                    local ok, why = self:SetLogisticsIgnored(item, true)
                    local sentence = (not ok) and self:LogisticsIgnoredRefusalText(why) or nil
                    if sentence ~= nil then ask(self, "Print", sentence) end
                    if ok then dropReview() end
                end
                self:RefreshLogisticsSection(sectionId)
            end,
        })
        view.unskip = UI.Button(slots.tertiary, {
            kind = "ghost", width = PRESS_WIDTH.undo,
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
                        "Every task list row with this item is skipped on this market until you stop it. Your own Warehouse rules still move it.")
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
                    -- Re-asked at click time rather than trusted to the hide above:
                    -- this press clears a PERSISTED mode and the session latch with
                    -- it, so a click that arrived in a state the offer rule refuses
                    -- must do nothing at all.
                    if ask(self, "MailSendTryAgainOffered") ~= true then return end
                    ask(self, "MailSendClearGuided")
                    paintSendRetry(self)
                end,
            })
            view.sendRetry = container.sendRetry
            call(view.sendRetry, "Hide")
        end
    end

    -- The stack, top to bottom. A list keeps to its rows (the kit's fitted fill
    -- child), so the selected row's card, the note and the hint start under its card;
    -- the bar, whose presses move money, is pinned at the foot, so it holds its place
    -- while the list grows and shrinks. On Mail the inbox pane fills and the plan rows
    -- take a share; an empty mailbox's pane follows the card and the room left
    -- (`S.standRoom`) stands over the bar.
    stack:Add(titleRow, { height = TITLE_HEIGHT })
    stack:Add(container.banner, { measure = true })
    if sectionId == "mail" then
        container.room, view.roomSpec = UI.Frame(stack, {}), { min = 0 }
        view.room = container.room
        call(view.room, "Hide")
        view.planSpec = { height = FIT_LIST_MIN }
        stack:Add(container.list, view.planSpec)
        stack:Add(container.detail, { measure = true })
        view.inboxSpec = { fill = true, min = INBOX_LIST_MIN }
        stack:Add(container.collect, view.inboxSpec)
        -- The Opened and Sent lists (MailHistory.lua), in the inbox pane's place while a
        -- chip picks one. Added with no fill: the stack takes one fill child, and the split
        -- hands it over (`mailSplit`).
        container.mailHistory = ask(self, "MailHistoryBuildPane", stack, {
            onSelect = function(id) self:SelectMailList(id) end,
        })
        view.mailHistory = container.mailHistory
        if view.mailHistory ~= nil then
            view.historySpec = { min = INBOX_LIST_MIN }
            stack:Add(container.mailHistory, view.historySpec)
            S.deriveMailList(view)
            S.showMailList(view)
        end
        stack:Add(container.room, view.roomSpec)
        local baseReflow = stack.Reflow
        -- The 45/55 split is recomputed on every reflow, whatever asked for it — a
        -- resize, a diff growing the bar, a paint — so the plan rows and the inbox
        -- pane always share the height the stack has now.
        stack.Reflow = function(frame)
            mailSplit(view, frame:Height())
            return baseReflow(frame)
        end
    elseif tabbed then
        -- The title row and the tab row take their own heights; the body takes the
        -- rest, and inside it the plan pane stacks exactly as an untabbed section does.
        stack:Remove(container.banner)
        stack:Add(container.tabRow, { height = TAB_ROW_HEIGHT })
        stack:Add(container.body, { fill = true, min = LIST_MIN + 2 * TITLE_HEIGHT })
        local plan = view.planStack
        if plan ~= nil then
            plan:Add(container.banner, { measure = true })
            plan:Add(container.list, { fill = true, fit = true, min = FIT_LIST_MIN })
            if container.detail then plan:Add(container.detail, { measure = true }) end
            if container.note then plan:Add(container.note, { measure = true }) end
            if container.bar then plan:Add(container.bar, { measure = true, pin = "bottom" }) end
        end
        -- The local tab, built by the file that owns it. It reads the player's own
        -- store; a build without that file simply has no second tab to show.
        local pane = ask(self, tabbed.builder, container.body, {
            tabRow = container.tabRow,
            onChange = function() BBB:RefreshLogisticsSection(sectionId) end,
        })
        container.localPane, view.localPane = pane, pane
    else
        view.planSpec = { fill = true, fit = true, min = FIT_LIST_MIN }
        stack:Add(container.list, view.planSpec)
        if container.detail then stack:Add(container.detail, { measure = true }) end
        if container.note then stack:Add(container.note, { measure = true }) end
    end
    if container.bar and not tabbed then
        stack:Add(container.bar, { measure = true, pin = "bottom" })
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
        return BBB:RefreshLogisticsSection(sectionId)
    end
    entry.deactivate = function()
        -- Selection is dropped on the way out, so a section reopened later cannot
        -- come back with a money panel standing over a plan that has since been
        -- replaced.
        S.setSelected(sectionId, nil, BBB:LogisticsPlanSequence())
        local view = views[sectionId]
        if view ~= nil then
            -- A tab held for that showing gives way to the one it stood over.
            local held = view.tabHeld
            if held ~= nil then
                view.tab, view.tabPicked, view.tabHeld = held.tab, held.picked, nil
            end
            clearDetail(view)
            -- A section the player left observes nothing: its guided reading goes
            -- with the selection, and the next hand-off takes a fresh one. A window
            -- shut on a guided row its adapter arms keeps that reading (`S.shutOnRow`).
            S.holdSent(BBB, view)
            if not S.shutOnRow(view) then view.baseline = nil end
            -- The refusal the bar read for the selected row goes with the selection
            -- too: the shell re-reads every badge after this edge, and a row nobody
            -- has selected is counted on the task list's own reading.
            view.refused = nil
        end
        -- The inbox pane's own leaving edge, and the charge goes with it: a COD
        -- figure standing over a section the player walked away from is a figure
        -- this surface is still rendering.
        if view ~= nil and view.collect ~= nil then S.leaveCollect(view.collect) end
        return true
    end
    entry.badge = function()
        -- The first badge read is the window's first build: from then on the host
        -- windows' events re-read this badge (`observeFn`), so it follows a mailbox
        -- opening while the player looks at another section. A player who never
        -- opens the window arms no listener.
        ensureObserveListener()
        -- One walk here too, for the reason the refresh states: the badge is
        -- recomputed on every section selection and on every state pin.
        local state, blocked, ready = S.badgeReading(BBB, sectionId)
        -- The shell's contract (UI/Window.lua): warn with the blocked count while any row
        -- is blocked, else ok with the count a press can work, else nothing.
        if state == nil then return nil end
        if blocked > 0 then return "warn", blocked end
        if ready > 0 then return "ok", ready end
        return nil
    end
    -- The nav row's hover over a warn badge: the banner's own sentence, with the
    -- counts the badge shows ("1 of 3 cannot start right now."). An ok badge
    -- keeps the shell's "Ready: 2".
    entry.badgeText = function()
        local state, blocked, _, total = S.badgeReading(BBB, sectionId)
        if state == nil or blocked == 0 then return nil end
        -- A switched-off family's rows are blocked by the switch: its own sentence.
        if state == "adapter-off" then return BBB:LogisticsStateText(sectionId, state) end
        return BBB:LogisticsStateText(sectionId, "blocked", blocked, total)
    end
    -- File scope, as UI/ViewDashboard.lua registers: the seam holds a registration made
    -- before the window opens. Nil under the shell's kill switch, false on an unusable
    -- entry; neither raises.
    if type(UI.RegisterSection) == "function" then
        pcall(UI.RegisterSection, sectionId, entry)
    end
end
